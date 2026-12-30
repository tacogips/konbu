#+build darwin
package konbu_app

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import NS "core:sys/darwin/Foundation"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:imk"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:worker"

@(private = "file")
SOAK_CHECKPOINT_STEP :: 20_000

@(private = "file")
SOAK_MAX_FINAL_GROWTH_MB :: 8.0

@(private = "file")
SOAK_MAX_PEAK_GROWTH_MB :: 12.0

@(private = "file")
Soak_Checkpoint :: struct {
	keys:                 int,
	phys_footprint_bytes: u64,
	rss_bytes:            u64,
}

@(private = "file")
Soak_Expected_Row :: struct {
	full_reading:  string,
	part1_reading: string,
	part2_reading: string,
}

@(private = "file")
remaining_session_reading :: proc(s: ^engine.Session, out_buf: []u8) -> string {
	n := min(s.reading_bytes, len(out_buf))
	if n > 0 {
		copy(out_buf[:n], s.reading_buf[:n])
	}
	ks := s.kana_state
	if ks.pending_len > 0 && n < len(out_buf) {
		flen, _, fok := engine.kana_flush_state(s.kana_rules, s.kana_pool, &ks, out_buf[n:])
		if fok {
			n += flen
		}
	}
	return string(out_buf[:n])
}

// Compute the exact expected committed reading for `keys` both without focus interruption
// (full_reading) and with a mid-composition focus change right after `mid_idx`
// (part1_reading before deactivate, part2_reading after activate + Enter).
@(private = "file")
compute_expected_soak_row :: proc(eng: ^engine.Engine, keys: string, mid_idx: int) -> (Soak_Expected_Row, bool) {
	ref, err := engine.session_init(eng, live = true, model_off = true, staged_commits = false)
	if err != .None {
		return {}, false
	}
	defer engine.session_destroy(&ref)

	b_full: strings.Builder
	strings.builder_init(&b_full)
	defer strings.builder_destroy(&b_full)
	for bi in 0 ..< len(keys) {
		step, serr := engine.session_key(&ref, engine.Key{kind = .Char, r = rune(keys[bi])})
		if serr != .None do return {}, false
		if len(step.inserted_reading) > 0 {
			strings.write_string(&b_full, step.inserted_reading)
		}
	}
	step_enter, eerr := engine.session_key(&ref, engine.Key{kind = .Enter})
	if eerr != .None do return {}, false
	if len(step_enter.inserted_reading) > 0 {
		strings.write_string(&b_full, step_enter.inserted_reading)
	}

	engine.session_reset(&ref)
	b_p1: strings.Builder
	strings.builder_init(&b_p1)
	defer strings.builder_destroy(&b_p1)
	b_p2: strings.Builder
	strings.builder_init(&b_p2)
	defer strings.builder_destroy(&b_p2)

	if len(keys) >= 6 && mid_idx >= 0 && mid_idx + 1 < len(keys) {
		for bi in 0 ..= mid_idx {
			step, serr := engine.session_key(&ref, engine.Key{kind = .Char, r = rune(keys[bi])})
			if serr != .None do return {}, false
			if len(step.inserted_reading) > 0 {
				strings.write_string(&b_p1, step.inserted_reading)
			}
		}
		cstep, cerr := engine.session_key(&ref, engine.Key{kind = .Commit})
		if cerr != .None do return {}, false
		if len(cstep.inserted_reading) > 0 {
			strings.write_string(&b_p1, cstep.inserted_reading)
		}
		engine.session_clear_field_context(&ref)
		for bi in mid_idx + 1 ..< len(keys) {
			step, serr := engine.session_key(&ref, engine.Key{kind = .Char, r = rune(keys[bi])})
			if serr != .None do return {}, false
			if len(step.inserted_reading) > 0 {
				strings.write_string(&b_p2, step.inserted_reading)
			}
		}
		step_e2, e2err := engine.session_key(&ref, engine.Key{kind = .Enter})
		if e2err != .None do return {}, false
		if len(step_e2.inserted_reading) > 0 {
			strings.write_string(&b_p2, step_e2.inserted_reading)
		}
	}

	full_s, f1 := strings.clone(strings.to_string(b_full))
	p1_s, f2 := strings.clone(strings.to_string(b_p1))
	p2_s, f3 := strings.clone(strings.to_string(b_p2))
	if f1 != .None || f2 != .None || f3 != .None {
		delete(full_s); delete(p1_s); delete(p2_s)
		return {}, false
	}
	return Soak_Expected_Row{full_reading = full_s, part1_reading = p1_s, part2_reading = p2_s}, true
}

@(private = "file")
soak_infer_char_commit_reading :: proc(pre_read, post_read: string) -> string {
	if len(pre_read) == 0 {
		return ""
	}
	if len(post_read) == 0 {
		return pre_read
	}
	// On a 40-kana cap prefix trim, the kept suffix of `pre_read` is a prefix of `post_read`.
	for cut := 1; cut < len(pre_read); cut += 1 {
		if (pre_read[cut] & 0xC0) == 0x80 {
			continue
		}
		if strings.has_prefix(post_read, pre_read[cut:]) {
			return pre_read[:cut]
		}
	}
	// Otherwise the entire previous composition rolled over (e.g. sentence-end commit).
	return pre_read
}

// Verify the mid-composition focus-loss commit (Part 1) against the pre-sentence text
// and exact expected Part 1 reading.
@(private = "file")
soak_check_mid_focus_part1 :: proc(
	marked_len_u16: u32,
	before_snap: string,
	mid_text: string,
	pre_deact_inserts: int,
	post_deact_inserts: int,
	step_committed_reading: string,
	pending_deact_reading: string,
	expected_part1_reading: string,
) -> bool {
	if marked_len_u16 != 0 {
		return false
	}
	if !strings.has_prefix(mid_text, before_snap) {
		return false
	}
	if len(expected_part1_reading) > 0 && len(mid_text) <= len(before_snap) {
		return false
	}
	if len(pending_deact_reading) > 0 && post_deact_inserts <= pre_deact_inserts {
		return false
	}
	if len(step_committed_reading) + len(pending_deact_reading) != len(expected_part1_reading) {
		return false
	}
	if !strings.has_prefix(expected_part1_reading, step_committed_reading) {
		return false
	}
	if expected_part1_reading[len(step_committed_reading):] != pending_deact_reading {
		return false
	}
	return true
}

// Verify a post-commit state against the baseline snapshot (which for `mid_focus` is the
// text captured right after focus change, NOT before the sentence) and exact committed reading.
@(private = "file")
soak_check_post_commit :: proc(
	marked_len_u16: u32,
	base_snap: string,
	after_text: string,
	committed_reading: string,
	expected_reading: string,
) -> bool {
	if marked_len_u16 != 0 {
		return false
	}
	if !strings.has_prefix(after_text, base_snap) {
		return false
	}
	if len(expected_reading) > 0 && len(after_text) <= len(base_snap) {
		return false
	}
	if committed_reading != expected_reading {
		return false
	}
	return true
}

// Self-test (S13 low 2): verify that the soak commit checks compare against the text right
// after a mid-composition focus change, require exact committed reading equality, and catch
// a lost or truncated second half even though `len(after_text) > len(before_snap)`.
@(private = "package")
check_soak_lost_second_half_detection :: proc(eng: ^engine.Engine) -> bool {
	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		fmt.eprintln("self-test FAIL: soak-check runtime_init failed")
		return false
	}
	defer imk.runtime_destroy()

	keys := "kyouhaiitenkidesu."
	mid_idx := len(keys) / 2
	exp, eok := compute_expected_soak_row(eng, keys, mid_idx)
	if !eok {
		fmt.eprintln("self-test FAIL: soak-check compute_expected_soak_row failed")
		return false
	}
	defer {
		delete(exp.full_reading)
		delete(exp.part1_reading)
		delete(exp.part2_reading)
	}
	if len(exp.part1_reading) == 0 || len(exp.part2_reading) == 0 {
		fmt.eprintln("self-test FAIL: soak-check expected non-empty part1/part2 readings")
		return false
	}

	st := imk.runtime_table()

	// 1. Positive case: intact mid-focus sentence passes both Part 1 and Part 2 exact checks.
	{
		fc: imk.Fake_Client
		if !imk.fake_client_init(&fc, "前文:", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return false
		}
		defer imk.fake_client_destroy(&fc)
		c := imk.fake_client_table(&fc)
		ctrl := imk.create_controller_for_test()
		if ctrl == nil {
			return false
		}
		defer {
			imk.controller_will_close(ctrl)
			imk.release_controller(ctrl)
		}
		id := imk.controller_session_id(ctrl)
		_ = imk.session_set_client_override(st, id, &c)
		imk.controller_activate(ctrl)
		entry, found := imk.session_table_lookup(st, id)
		if !found {
			return false
		}

		before_snap := strings.clone(imk.fake_client_text(&fc))
		defer delete(before_snap)
		p1_read: strings.Builder
		strings.builder_init(&p1_read)
		defer strings.builder_destroy(&p1_read)
		pre_buf: [512]u8
		for bi in 0 ..= mid_idx {
			pre_n := min(entry.sess.reading_bytes, len(pre_buf))
			copy(pre_buf[:pre_n], entry.sess.reading_buf[:pre_n])
			pre_ins := fc.insert_text_calls
			_ = send_key_event(ctrl, engine.Key{kind = .Char, r = rune(keys[bi])})
			if fc.insert_text_calls > pre_ins {
				post_r := string(entry.sess.reading_buf[:entry.sess.reading_bytes])
				strings.write_string(&p1_read, soak_infer_char_commit_reading(string(pre_buf[:pre_n]), post_r))
			}
		}
		rem_buf: [512]u8
		rem_read := remaining_session_reading(&entry.sess, rem_buf[:])
		pre_deact_inserts := fc.insert_text_calls
		imk.controller_deactivate(ctrl)
		mid_snap := strings.clone(imk.fake_client_text(&fc))
		defer delete(mid_snap)
		if !soak_check_mid_focus_part1(fc.marked_len_u16, before_snap, mid_snap, pre_deact_inserts, fc.insert_text_calls, strings.to_string(p1_read), rem_read, exp.part1_reading) {
			fmt.eprintln("self-test FAIL: soak-check positive part1 unexpectedly failed")
			return false
		}

		imk.controller_activate(ctrl)
		p2_read: strings.Builder
		strings.builder_init(&p2_read)
		defer strings.builder_destroy(&p2_read)
		for bi in mid_idx + 1 ..< len(keys) {
			pre_n := min(entry.sess.reading_bytes, len(pre_buf))
			copy(pre_buf[:pre_n], entry.sess.reading_buf[:pre_n])
			pre_ins := fc.insert_text_calls
			_ = send_key_event(ctrl, engine.Key{kind = .Char, r = rune(keys[bi])})
			if fc.insert_text_calls > pre_ins {
				post_r := string(entry.sess.reading_buf[:entry.sess.reading_bytes])
				strings.write_string(&p2_read, soak_infer_char_commit_reading(string(pre_buf[:pre_n]), post_r))
			}
		}
		pre_enter_ins := fc.insert_text_calls
		_ = send_key_event(ctrl, engine.Key{kind = .Enter})
		if fc.insert_text_calls > pre_enter_ins {
			strings.write_string(&p2_read, strings.to_string(entry.sess.last_commit_reading))
		}
		after_text := imk.fake_client_text(&fc)
		if !soak_check_post_commit(fc.marked_len_u16, mid_snap, after_text, strings.to_string(p2_read), exp.part2_reading) {
			fmt.eprintln("self-test FAIL: soak-check positive part2 unexpectedly failed")
			return false
		}

		// 2. Negative subcases (must all be detected as lost text):
		// (a) Second half silently lost: after_text == mid_snap (still > before_snap!).
		if len(mid_snap) <= len(before_snap) {
			fmt.eprintln("self-test FAIL: soak-check mid_snap did not advance past before_snap")
			return false
		}
		if soak_check_post_commit(0, mid_snap, mid_snap, "", exp.part2_reading) {
			fmt.eprintln("self-test FAIL: soak-check failed to notice silently lost second half")
			return false
		}
		// (b) Second half truncated (longer than mid_snap, but committed reading is short).
		partial_after := strings.concatenate({mid_snap, "え"})
		defer delete(partial_after)
		if soak_check_post_commit(0, mid_snap, partial_after, "え", exp.part2_reading) {
			fmt.eprintln("self-test FAIL: soak-check failed to notice truncated second-half reading")
			return false
		}
		// (c) Post-focus prefix altered.
		if soak_check_post_commit(0, mid_snap, "別の文章です。", exp.part2_reading, exp.part2_reading) {
			fmt.eprintln("self-test FAIL: soak-check failed to notice altered post-focus text")
			return false
		}
	}

	// 3. End-to-end controller fault: client drops second-half insertText after focus change.
	{
		fc2: imk.Fake_Client
		if !imk.fake_client_init(&fc2, "前文:", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
			return false
		}
		defer imk.fake_client_destroy(&fc2)
		c2 := imk.fake_client_table(&fc2)
		ctrl2 := imk.create_controller_for_test()
		if ctrl2 == nil {
			return false
		}
		defer {
			imk.controller_will_close(ctrl2)
			imk.release_controller(ctrl2)
		}
		id2 := imk.controller_session_id(ctrl2)
		_ = imk.session_set_client_override(st, id2, &c2)
		imk.controller_activate(ctrl2)
		entry2, found2 := imk.session_table_lookup(st, id2)
		if !found2 {
			return false
		}

		before_len := len(imk.fake_client_text(&fc2))
		for bi in 0 ..= mid_idx {
			_ = send_key_event(ctrl2, engine.Key{kind = .Char, r = rune(keys[bi])})
		}
		imk.controller_deactivate(ctrl2)
		mid_snap := strings.clone(imk.fake_client_text(&fc2))
		defer delete(mid_snap)
		if len(mid_snap) <= before_len {
			fmt.eprintln("self-test FAIL: soak-check fault test part1 did not commit")
			return false
		}

		// Inject insert failure for the second half after focus returns.
		imk.controller_activate(ctrl2)
		fc2.config.throw_on_insert = true
		p2_read: strings.Builder
		strings.builder_init(&p2_read)
		defer strings.builder_destroy(&p2_read)
		pre_buf2: [512]u8
		for bi in mid_idx + 1 ..< len(keys) {
			pre_n := min(entry2.sess.reading_bytes, len(pre_buf2))
			copy(pre_buf2[:pre_n], entry2.sess.reading_buf[:pre_n])
			pre_ins := fc2.insert_text_calls
			_ = send_key_event(ctrl2, engine.Key{kind = .Char, r = rune(keys[bi])})
			if fc2.insert_text_calls > pre_ins {
				post_r := string(entry2.sess.reading_buf[:entry2.sess.reading_bytes])
				strings.write_string(&p2_read, soak_infer_char_commit_reading(string(pre_buf2[:pre_n]), post_r))
			}
		}
		pre_enter_ins2 := fc2.insert_text_calls
		_ = send_key_event(ctrl2, engine.Key{kind = .Enter})
		if fc2.insert_text_calls > pre_enter_ins2 {
			strings.write_string(&p2_read, strings.to_string(entry2.sess.last_commit_reading))
		}

		after_text := imk.fake_client_text(&fc2)
		// after_text is still longer than before_len, so the old check would have missed it,
		// while soak_check_post_commit catches the lost second half against mid_snap.
		if soak_check_post_commit(fc2.marked_len_u16, mid_snap, after_text, strings.to_string(p2_read), exp.part2_reading) {
			fmt.eprintln("self-test FAIL: soak-check failed to catch controller dropped second half")
			return false
		}
	}

	return true
}

@(private = "file")
reset_fake_client_if_large :: proc(fc: ^imk.Fake_Client, limit: int = 4096) {
	cur := imk.fake_client_text(fc)
	if len(cur) > limit {
		_ = imk.fake_client_replace_external_bytes(fc, 0, u32(len(cur)), "")
		imk.fake_client_set_cursor_byte(fc, 0)
	}
}

// Run the 200,000-key soak test (S13 acceptance #3):
// Types >= target_keys (default 200,000) through real KonbuInputController + Fake_Client
// with the real default model (genmai-90M), exercising undo, range checks, and focus changes,
// verifying zero text loss and non-growing ri_phys_footprint after the first 20,000 keys.
run_soak_test :: proc(
	dict_path: string,
	typing_path: string,
	model_dir: string,
	out_path: string,
	target_keys: int = 200_000,
) -> bool {
	ensure_self_test_app()
	t_start := time.tick_now()

	rows, raw_typing, tok := load_typing_rows(typing_path)
	if !tok || len(rows) == 0 {
		fmt.eprintf("soak FAIL: could not load %s\n", typing_path)
		return false
	}
	defer delete(rows)
	defer delete(raw_typing)

	wpath, wjerr := filepath.join({model_dir, "konbu.weights"}, context.allocator)
	if wjerr != .None {
		fmt.eprintln("soak FAIL: failed to build weights path")
		return false
	}
	defer delete(wpath)
	if !os.exists(wpath) {
		fmt.eprintf("soak FAIL: model weights not found at %s\n", wpath)
		return false
	}

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("soak FAIL: failed to open dictionary %s (%v: %s)\n", dict_path, derr, dictfile.error_message(derr))
		return false
	}
	defer dictfile.close(&df)

	eng, alloc_err := new(engine.Engine)
	if alloc_err != .None || eng == nil {
		fmt.eprintln("soak FAIL: engine allocation failed")
		return false
	}
	defer free(eng)

	init_eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintf("soak FAIL: engine.init failed (%v)\n", eerr)
		return false
	}
	eng^ = init_eng
	defer engine.destroy(eng)

	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		fmt.eprintln("soak FAIL: imk.runtime_init failed")
		return false
	}
	defer imk.runtime_destroy()

	base_name := filepath.base(strings.trim_right(model_dir, "/"))
	if len(base_name) == 0 {
		base_name = "genmai-90M"
	}
	if !imk.session_table_configure_model(imk.runtime_table(), imk.Model_Host_Config{
		enabled = true,
		initial_model = worker.Model_Config{
			adapter = gpt2_metal.adapter(),
			dir     = model_dir,
		},
		initial_model_name = base_name,
		use_context        = true,
	}) {
		fmt.eprintln("soak FAIL: session_table_configure_model failed")
		return false
	}

	fc_a: imk.Fake_Client
	fc_b: imk.Fake_Client
	if !imk.fake_client_init(&fc_a, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		fmt.eprintln("soak FAIL: fake_client_init A failed")
		return false
	}
	defer imk.fake_client_destroy(&fc_a)
	fc_a.first_rect = imk.Rect{200, 400, 10, 20}

	if !imk.fake_client_init(&fc_b, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		fmt.eprintln("soak FAIL: fake_client_init B failed")
		return false
	}
	defer imk.fake_client_destroy(&fc_b)
	fc_b.first_rect = imk.Rect{240, 400, 10, 20}

	c_a := imk.fake_client_table(&fc_a)
	c_b := imk.fake_client_table(&fc_b)

	ctrl_a := imk.create_controller_for_test()
	ctrl_b := imk.create_controller_for_test()
	if ctrl_a == nil || ctrl_b == nil {
		if ctrl_a != nil do imk.release_controller(ctrl_a)
		if ctrl_b != nil do imk.release_controller(ctrl_b)
		fmt.eprintln("soak FAIL: create_controller_for_test failed")
		return false
	}
	defer {
		if ctrl_a != nil {
			imk.controller_will_close(ctrl_a)
			imk.release_controller(ctrl_a)
		}
		if ctrl_b != nil {
			imk.controller_will_close(ctrl_b)
			imk.release_controller(ctrl_b)
		}
	}

	st := imk.runtime_table()
	id_a := imk.controller_session_id(ctrl_a)
	id_b := imk.controller_session_id(ctrl_b)
	_ = imk.session_set_client_override(st, id_a, &c_a)
	_ = imk.session_set_client_override(st, id_b, &c_b)
	imk.controller_activate(ctrl_a)

	w := imk.session_table_worker(st)
	if w == nil {
		fmt.eprintln("soak FAIL: worker nil after activate")
		return false
	}
	snap, rok := worker.wait_for_have(w, 1, 20 * time.Second)
	if !rok || snap.model_state != .Ready {
		fmt.eprintln("soak FAIL: default model failed to become Ready")
		return false
	}
	// Deliver the worker's Ready status callback to the main thread before typing begins.
	imk.pump_main_runloop(0.02)

	// Precompute exact expected committed readings for every typing.tsv row (full and mid-focus split).
	expected_rows := make([]Soak_Expected_Row, len(rows))
	defer {
		for er in expected_rows {
			delete(er.full_reading)
			delete(er.part1_reading)
			delete(er.part2_reading)
		}
		delete(expected_rows)
	}
	for row, ri in rows {
		er, er_ok := compute_expected_soak_row(eng, row.keys, len(row.keys) / 2)
		if !er_ok {
			fmt.eprintf("soak FAIL: failed computing expected reading for row %d\n", ri)
			return false
		}
		expected_rows[ri] = er
	}

	checkpoints := make([dynamic]Soak_Checkpoint, 0, 16)
	defer delete(checkpoints)

	part1_read: strings.Builder
	strings.builder_init(&part1_read)
	defer strings.builder_destroy(&part1_read)
	part2_read: strings.Builder
	strings.builder_init(&part2_read)
	defer strings.builder_destroy(&part2_read)

	next_checkpoint := SOAK_CHECKPOINT_STEP
	keys_typed := 0
	sentences_typed := 0
	undos_performed := 0
	checks_performed := 0
	checks_with_findings := 0
	focus_changes := 0
	controller_recycles := 0
	lost_text_events := 0
	active_is_a := true

	for keys_typed < target_keys {
		pool := NS.AutoreleasePool.alloc()->init()

		active_ctrl := ctrl_a if active_is_a else ctrl_b
		active_fc := &fc_a if active_is_a else &fc_b
		active_id := id_a if active_is_a else id_b
		active_entry, has_active_entry := imk.session_table_lookup(st, active_id)

		row_idx := sentences_typed % len(rows)
		row := rows[row_idx]
		exp := expected_rows[row_idx]
		sentences_typed += 1

		before_len := len(imk.fake_client_text(active_fc))
		before_snap, berr := strings.clone(imk.fake_client_text(active_fc))
		if berr != .None {
			pool->drain()
			fmt.eprintln("soak FAIL: OOM cloning before_snap")
			return false
		}

		// Type all romaji keys of this sentence; periodically test mid-composition focus change.
		mid_focus := (sentences_typed % 23) == 0 && len(row.keys) >= 6
		mid_idx := len(row.keys) / 2
		mid_snap := ""
		strings.builder_reset(&part1_read)
		strings.builder_reset(&part2_read)
		after_mid := false
		pre_key_buf: [512]u8
		for bi in 0 ..< len(row.keys) {
			pre_n := 0
			if has_active_entry {
				pre_n = min(active_entry.sess.reading_bytes, len(pre_key_buf))
				copy(pre_key_buf[:pre_n], active_entry.sess.reading_buf[:pre_n])
			}
			pre_ins := active_fc.insert_text_calls
			_ = send_key_event(active_ctrl, engine.Key{kind = .Char, r = rune(row.keys[bi])})
			keys_typed += 1
			if has_active_entry && active_fc.insert_text_calls > pre_ins {
				post_r := string(active_entry.sess.reading_buf[:active_entry.sess.reading_bytes])
				step_r := soak_infer_char_commit_reading(string(pre_key_buf[:pre_n]), post_r)
				if len(step_r) > 0 {
					if after_mid {
						strings.write_string(&part2_read, step_r)
					} else {
						strings.write_string(&part1_read, step_r)
					}
				}
			}

			if mid_focus && bi == mid_idx {
				rem_buf: [512]u8
				rem_read := remaining_session_reading(&active_entry.sess, rem_buf[:]) if has_active_entry else ""
				pre_deact_inserts := active_fc.insert_text_calls

				imk.controller_deactivate(active_ctrl)
				focus_changes += 1

				mid_text := imk.fake_client_text(active_fc)
				if !soak_check_mid_focus_part1(
					active_fc.marked_len_u16,
					before_snap,
					mid_text,
					pre_deact_inserts,
					active_fc.insert_text_calls,
					strings.to_string(part1_read),
					rem_read,
					exp.part1_reading,
				) {
					lost_text_events += 1
				}
				m_cl, merr := strings.clone(mid_text)
				if merr != .None {
					delete(before_snap)
					pool->drain()
					fmt.eprintln("soak FAIL: OOM cloning mid_snap")
					return false
				}
				mid_snap = m_cl
				after_mid = true
				imk.controller_activate(active_ctrl)
			}
		}

		// Periodically pump the run loop so real model scoring results arrive and apply.
		if (sentences_typed % 12) == 0 {
			imk.pump_main_runloop(0.005)
		}

		// Commit the sentence with Enter.
		pre_enter_ins := active_fc.insert_text_calls
		_ = send_key_event(active_ctrl, engine.Key{kind = .Enter})
		keys_typed += 1
		last_enter_buf: [512]u8
		last_enter_len := 0
		if has_active_entry && active_fc.insert_text_calls > pre_enter_ins {
			enter_r := strings.to_string(active_entry.sess.last_commit_reading)
			if len(enter_r) > 0 {
				if after_mid {
					strings.write_string(&part2_read, enter_r)
				} else {
					strings.write_string(&part1_read, enter_r)
				}
				last_enter_len = min(len(enter_r), len(last_enter_buf))
				copy(last_enter_buf[:last_enter_len], transmute([]u8)enter_r[:last_enter_len])
			}
		}
		last_enter_read := string(last_enter_buf[:last_enter_len])

		after_text := imk.fake_client_text(active_fc)
		if mid_focus {
			if !soak_check_post_commit(
				active_fc.marked_len_u16,
				mid_snap,
				after_text,
				strings.to_string(part2_read),
				exp.part2_reading,
			) {
				lost_text_events += 1
			}
		} else {
			if !soak_check_post_commit(
				active_fc.marked_len_u16,
				before_snap,
				after_text,
				strings.to_string(part1_read),
				exp.full_reading,
			) {
				lost_text_events += 1
			}
		}
		if len(mid_snap) > 0 {
			delete(mid_snap)
		}

		// Periodically test one-shot Control+Backspace undo + re-commit on full-sentence commits.
		if !mid_focus && (sentences_typed % 19) == 0 {
			_ = send_key_event(active_ctrl, engine.Key{kind = .Backspace, mods = {.Control}})
			keys_typed += 1
			// After undo, marked text must be restored over the committed span with exact reading intact.
			restored_read := string(active_entry.sess.reading_buf[:active_entry.sess.reading_bytes]) if has_active_entry else ""
			if active_fc.marked_len_u16 == 0 ||
			   !strings.has_prefix(imk.fake_client_text(active_fc), before_snap) ||
			   restored_read != last_enter_read {
				lost_text_events += 1
			} else {
				undos_performed += 1
			}
			pre_recommit_ins := active_fc.insert_text_calls
			_ = send_key_event(active_ctrl, engine.Key{kind = .Enter})
			keys_typed += 1
			after_recommit := imk.fake_client_text(active_fc)
			recommit_read := strings.to_string(active_entry.sess.last_commit_reading) if (has_active_entry && active_fc.insert_text_calls > pre_recommit_ins) else ""
			if active_fc.marked_len_u16 != 0 ||
			   len(after_recommit) <= before_len ||
			   !strings.has_prefix(after_recommit, before_snap) ||
			   recommit_read != last_enter_read {
				lost_text_events += 1
			}
		}

		delete(before_snap)

		// Periodically exercise range correction (`Check_Selection` -> pump -> apply/revert/Escape)
		// on a known sentence with planted homophones, verifying exact document restoration.
		if (sentences_typed % 300) == 0 {
			// Let any cancelled in-flight Rank GPU request finish before starting a range check
			// so the first cold check does not race a prior key's Metal command buffer.
			idle_dl := time.tick_add(time.tick_now(), 2 * time.Second)
			for worker.snapshot(w).running != 0 && time.tick_diff(time.tick_now(), idle_dl) > 0 {
				imk.pump_main_runloop(0.005)
			}
			check_sample := "白い防止をかぶって講演を歩いた。"
			saved_text, serr := strings.clone(imk.fake_client_text(active_fc))
			if serr == .None {
				_ = imk.fake_client_replace_external_bytes(active_fc, 0, u32(len(saved_text)), check_sample)
				imk.fake_client_set_selection_bytes(active_fc, 0, u32(len(check_sample)))
				if trigger_menu_tag(active_ctrl, .Check_Selection) {
					if entry, found := imk.session_table_lookup(st, active_id); found {
						dl := time.tick_add(time.tick_now(), 4 * time.Second)
						for entry.fix_state.sm.phase == .Checking && time.tick_diff(time.tick_now(), dl) > 0 {
							imk.pump_main_runloop(0.005)
						}
						checks_performed += 1
						if entry.fix_state.sm.phase == .Showing && entry.fix_state.sm.count > 0 {
							checks_with_findings += 1
							// Apply all eligible findings (`a`), then revert (`z`) and verify exact restoration.
							_ = send_key_event(active_ctrl, engine.Key{kind = .Char, r = 'a'})
							keys_typed += 1
							_ = send_key_event(active_ctrl, engine.Key{kind = .Char, r = 'z'})
							keys_typed += 1
							if imk.fake_client_text(active_fc) != check_sample {
								lost_text_events += 1
							}
						}
						_ = send_key_event(active_ctrl, engine.Key{kind = .Escape})
						keys_typed += 1
					}
				}
				// Restore clean buffer after check.
				cur_len := u32(len(imk.fake_client_text(active_fc)))
				_ = imk.fake_client_replace_external_bytes(active_fc, 0, cur_len, saved_text)
				imk.fake_client_set_cursor_byte(active_fc, u32(len(saved_text)))
				delete(saved_text)
			}
		}

		// Keep the fake client buffer bounded after verifying each sentence so test storage doesn't grow.
		reset_fake_client_if_large(active_fc, 4096)

		// Alternate focus between the two controllers every 11 sentences.
		if (sentences_typed % 11) == 0 {
			imk.controller_deactivate(active_ctrl)
			active_is_a = !active_is_a
			next_ctrl := ctrl_a if active_is_a else ctrl_b
			imk.controller_activate(next_ctrl)
			focus_changes += 1
		}

		pool->drain()

		// Sample footprint every 20,000 keys (and at final target).
		if keys_typed >= next_checkpoint || keys_typed >= target_keys {
			// Recycle inactive controller at each checkpoint to verify teardown leaks nothing.
			if active_is_a {
				imk.controller_will_close(ctrl_b)
				imk.release_controller(ctrl_b)
				ctrl_b = imk.create_controller_for_test()
				if ctrl_b == nil {
					fmt.eprintln("soak FAIL: controller recreate B failed")
					return false
				}
				id_b = imk.controller_session_id(ctrl_b)
				_ = imk.session_set_client_override(st, id_b, &c_b)
			} else {
				imk.controller_will_close(ctrl_a)
				imk.release_controller(ctrl_a)
				ctrl_a = imk.create_controller_for_test()
				if ctrl_a == nil {
					fmt.eprintln("soak FAIL: controller recreate A failed")
					return false
				}
				id_a = imk.controller_session_id(ctrl_a)
				_ = imk.session_set_client_override(st, id_a, &c_a)
			}
			controller_recycles += 1

			// Pump run loop briefly so in-flight worker results drain before sampling footprint.
			drain_pool := NS.AutoreleasePool.alloc()->init()
			imk.pump_main_runloop(0.025)
			drain_pool->drain()

			pm := read_proc_metrics()
			append(&checkpoints, Soak_Checkpoint{
				keys                 = keys_typed,
				phys_footprint_bytes = pm.phys_footprint_bytes,
				rss_bytes            = pm.rss_bytes,
			})
			fmt.printf(
				"soak checkpoint: keys=%d phys_footprint=%.2f MB rss=%.2f MB (undos=%d checks=%d focus=%d lost=%d)\n",
				keys_typed,
				f64(pm.phys_footprint_bytes) / 1e6,
				f64(pm.rss_bytes) / 1e6,
				undos_performed, checks_performed, focus_changes, lost_text_events,
			)
			for next_checkpoint <= keys_typed {
				next_checkpoint += SOAK_CHECKPOINT_STEP
			}
		}
	}

	elapsed_s := time.duration_seconds(time.tick_since(t_start))
	total_path_ok_fails := st.total_path_ok_failures
	final_metrics := read_proc_metrics()

	baseline_fp: u64 = 0
	final_fp: u64 = 0
	max_after_20k_fp: u64 = 0
	if len(checkpoints) > 0 {
		baseline_fp = checkpoints[0].phys_footprint_bytes
		final_fp = checkpoints[len(checkpoints) - 1].phys_footprint_bytes
		max_after_20k_fp = baseline_fp
		for ci in 1 ..< len(checkpoints) {
			if checkpoints[ci].phys_footprint_bytes > max_after_20k_fp {
				max_after_20k_fp = checkpoints[ci].phys_footprint_bytes
			}
		}
	}
	growth_final_mb := f64(i64(final_fp) - i64(baseline_fp)) / 1e6
	growth_peak_mb := f64(i64(max_after_20k_fp) - i64(baseline_fp)) / 1e6

	gate_keys := keys_typed >= target_keys
	gate_no_text_lost := lost_text_events == 0
	gate_zero_path_ok := total_path_ok_fails == 0
	gate_exercised := undos_performed > 0 && checks_performed > 0 && focus_changes > 0 && controller_recycles > 0
	gate_footprint_stable := len(checkpoints) >= 2 &&
		growth_final_mb <= SOAK_MAX_FINAL_GROWTH_MB &&
		growth_peak_mb <= SOAK_MAX_PEAK_GROWTH_MB &&
		final_fp <= u64(160_000_000)

	all_passed := gate_keys && gate_no_text_lost && gate_zero_path_ok && gate_exercised && gate_footprint_stable

	if len(out_path) > 0 {
		out_dir := filepath.dir(out_path)
		if out_dir != "" && out_dir != "." {
			_ = os.make_directory_all(out_dir)
		}
		jb: strings.Builder
		strings.builder_init(&jb)
		defer strings.builder_destroy(&jb)

		fmt.sbprintln(&jb, "{")
		fmt.sbprintf(&jb, "  \"target_keys\": %d,\n", target_keys)
		fmt.sbprintf(&jb, "  \"keys_typed\": %d,\n", keys_typed)
		fmt.sbprintf(&jb, "  \"sentences_typed\": %d,\n", sentences_typed)
		fmt.sbprintf(&jb, "  \"undos_performed\": %d,\n", undos_performed)
		fmt.sbprintf(&jb, "  \"checks_performed\": %d,\n", checks_performed)
		fmt.sbprintf(&jb, "  \"checks_with_findings\": %d,\n", checks_with_findings)
		fmt.sbprintf(&jb, "  \"focus_changes\": %d,\n", focus_changes)
		fmt.sbprintf(&jb, "  \"controller_recycles\": %d,\n", controller_recycles)
		fmt.sbprintf(&jb, "  \"lost_text_events\": %d,\n", lost_text_events)
		fmt.sbprintf(&jb, "  \"path_ok_failures\": %d,\n", total_path_ok_fails)
		fmt.sbprintf(&jb, "  \"elapsed_seconds\": %.2f,\n", elapsed_s)
		fmt.sbprintln(&jb, "  \"load\": {")
		fmt.sbprintf(&jb, "    \"load_avg_1m\": %.2f,\n", final_metrics.load_1m)
		fmt.sbprintf(&jb, "    \"load_avg_5m\": %.2f,\n", final_metrics.load_5m)
		fmt.sbprintf(&jb, "    \"load_avg_15m\": %.2f\n", final_metrics.load_15m)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"footprint\": {")
		fmt.sbprintf(&jb, "    \"baseline_20k_mb\": %.2f,\n", f64(baseline_fp) / 1e6)
		fmt.sbprintf(&jb, "    \"final_mb\": %.2f,\n", f64(final_fp) / 1e6)
		fmt.sbprintf(&jb, "    \"peak_after_20k_mb\": %.2f,\n", f64(max_after_20k_fp) / 1e6)
		fmt.sbprintf(&jb, "    \"growth_final_mb\": %.2f,\n", growth_final_mb)
		fmt.sbprintf(&jb, "    \"growth_peak_mb\": %.2f,\n", growth_peak_mb)
		fmt.sbprintf(&jb, "    \"final_rss_mb\": %.2f\n", f64(final_metrics.rss_bytes) / 1e6)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"checkpoints\": [")
		for cp, idx in checkpoints {
			comma := "," if idx + 1 < len(checkpoints) else ""
			fmt.sbprintf(&jb, "    {{\"keys\": %d, \"phys_footprint_bytes\": %d, \"phys_footprint_mb\": %.2f, \"rss_bytes\": %d, \"rss_mb\": %.2f}}%s\n",
				cp.keys, cp.phys_footprint_bytes, f64(cp.phys_footprint_bytes) / 1e6,
				cp.rss_bytes, f64(cp.rss_bytes) / 1e6, comma)
		}
		fmt.sbprintln(&jb, "  ],")
		fmt.sbprintln(&jb, "  \"gates\": {")
		fmt.sbprintf(&jb, "    \"keys_ge_target\": %v,\n", gate_keys)
		fmt.sbprintf(&jb, "    \"no_text_lost\": %v,\n", gate_no_text_lost)
		fmt.sbprintf(&jb, "    \"zero_path_ok_failures\": %v,\n", gate_zero_path_ok)
		fmt.sbprintf(&jb, "    \"all_features_exercised\": %v,\n", gate_exercised)
		fmt.sbprintf(&jb, "    \"footprint_stable_after_20k\": %v,\n", gate_footprint_stable)
		fmt.sbprintf(&jb, "    \"all_passed\": %v\n", all_passed)
		fmt.sbprintln(&jb, "  }")
		fmt.sbprintln(&jb, "}")

		json_str := strings.to_string(jb)
		if werr := os.write_entire_file(out_path, transmute([]u8)json_str); werr != nil {
			fmt.eprintf("soak FAIL: could not write %s (%v)\n", out_path, werr)
			return false
		}
	}

	fmt.printf(
		"soak %s: keys=%d/%d elapsed=%.2fs undos=%d checks=%d(findings=%d) focus=%d recycles=%d lost=%d path_ok_fail=%d footprint_20k=%.2fMB final=%.2fMB (delta=%+.2fMB peak=%+.2fMB) rss=%.2fMB load=%.2f/%.2f/%.2f\n",
		"PASS" if all_passed else "FAIL",
		keys_typed, target_keys, elapsed_s,
		undos_performed, checks_performed, checks_with_findings,
		focus_changes, controller_recycles,
		lost_text_events, total_path_ok_fails,
		f64(baseline_fp) / 1e6, f64(final_fp) / 1e6,
		growth_final_mb, growth_peak_mb,
		f64(final_metrics.rss_bytes) / 1e6,
		final_metrics.load_1m, final_metrics.load_5m, final_metrics.load_15m,
	)
	return all_passed
}

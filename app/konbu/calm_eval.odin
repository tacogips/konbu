#+build darwin
package konbu_app

import "base:runtime"
import "core:fmt"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/request"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:imk"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:worker"

// Natural-pace calm live conversion evaluation through the real KonbuInputController +
// Fake_Client + worker.Worker + real genmai-90M Metal model.
// Measures rewrites of already shown characters (last segment included), second changes
// within one key (excluding pause updates), replaced characters, and time from the last
// key to the final displayed text. Never logs or writes typed text.

@(private = "package")
Calm_Eval_Summary :: struct {
	loaded:                     bool,
	pace_ms:                    i64,
	pause_ms:                   i64,
	typing_rows:                int,
	long_rows:                  int,
	mozc_rows:                  int,
	total_keys:                 int,
	set_marked_calls:           int,
	rewrite_events:             int,
	rewrites_per_10_keys:       f64,
	replaced_chars:             int,
	replaced_per_10_keys:       f64,
	second_changes:             int,
	pause_updates:              int,
	last_key_to_final_mean_ms:  f64,
	last_key_to_final_p50_ms:   f64,
	last_key_to_final_p95_ms:   f64,
	last_key_to_final_max_ms:   f64,
}

@(private = "file")
Calm_Observer :: struct {
	base:                    imk.Client,
	fc:                      ^imk.Fake_Client,
	entry:                   ^imk.Session_Entry,
	in_key:                  bool,
	in_pause_track:          u64, // snapshot of pause_updates_drawn before callback
	prev_vis:                strings.Builder,
	has_prev_vis:            bool,
	last_full_doc:           strings.Builder,
	key_non_pause_rewrites:  int,
	key_non_pause_post_draw: int,
	set_marked_calls:        int,
	rewrite_events:          int,
	replaced_chars:          int,
	second_changes:          int,
	pause_updates:           int,
	after_last_key:          bool,
	last_change_tick:        time.Tick,
	had_post_last_change:    bool,
}

@(private = "file")
decode_utf8_runes_buf :: proc(s: string, buf: []rune) -> int {
	n := 0
	pos := 0
	for pos < len(s) && n < len(buf) {
		r, w := utf8.decode_rune_in_string(s[pos:])
		if w <= 0 {
			break
		}
		buf[n] = r
		n += 1
		pos += w
	}
	return n
}

@(private = "file")
compute_rewrite_delta :: proc(prev_vis, next_vis: string) -> (rewrote: bool, replaced: int) {
	if prev_vis == next_vis {
		return false, 0
	}
	if strings.has_prefix(next_vis, prev_vis) {
		return false, 0
	}
	pbuf: [512]rune
	nbuf: [512]rune
	plen := decode_utf8_runes_buf(prev_vis, pbuf[:])
	nlen := decode_utf8_runes_buf(next_vis, nbuf[:])
	rp := pbuf[:plen]
	rn := nbuf[:nlen]

	lcp := 0
	for lcp < plen && lcp < nlen && rp[lcp] == rn[lcp] {
		lcp += 1
	}
	suf := 0
	for suf < plen - lcp && suf < nlen - lcp && rp[plen - 1 - suf] == rn[nlen - 1 - suf] {
		suf += 1
	}
	rep := plen - lcp - suf
	if rep <= 0 {
		rep = 1
	}
	return true, rep
}

@(private = "file")
calm_observer_visible_text :: proc(obs: ^Calm_Observer, dst: ^strings.Builder) -> string {
	strings.builder_reset(dst)
	doc := imk.fake_client_text(obs.fc)
	// Strip trailing pending romaji letters when showing Japanese kana/kanji (not an English word),
	// so ordinary Romaji syllable completion (e.g. "k" -> "か") is not miscounted as a rewrite.
	if obs.entry != nil && obs.entry.has_sess && !obs.entry.calm.shown_english && obs.entry.sess.kana_state.pending_len > 0 {
		plen := int(obs.entry.sess.kana_state.pending_len)
		if plen <= len(obs.entry.sess.kana_state.pending) {
			pend := string(obs.entry.sess.kana_state.pending[:plen])
			if strings.has_suffix(doc, pend) {
				doc = doc[:len(doc) - len(pend)]
			}
		}
	}
	strings.write_string(dst, doc)
	return strings.to_string(dst^)
}

@(private = "file")
calm_observer_record_draw :: proc(obs: ^Calm_Observer, is_pause: bool) {
	full_doc := imk.fake_client_text(obs.fc)
	full_changed := full_doc != strings.to_string(obs.last_full_doc)
	if full_changed {
		strings.builder_reset(&obs.last_full_doc)
		strings.write_string(&obs.last_full_doc, full_doc)
		if obs.after_last_key {
			obs.last_change_tick = time.tick_now()
			obs.had_post_last_change = true
		}
	}

	cur_buf: strings.Builder
	strings.builder_init_len_cap(&cur_buf, 0, len(full_doc), context.allocator)
	defer strings.builder_destroy(&cur_buf)
	cur_vis := calm_observer_visible_text(obs, &cur_buf)

	if obs.has_prev_vis {
		rewrote, rep := compute_rewrite_delta(strings.to_string(obs.prev_vis), cur_vis)
		if rewrote {
			obs.rewrite_events += 1
			obs.replaced_chars += rep
			if !is_pause {
				obs.key_non_pause_rewrites += 1
			}
		}
	}
	strings.builder_reset(&obs.prev_vis)
	strings.write_string(&obs.prev_vis, cur_vis)
	obs.has_prev_vis = true

	if !obs.in_key {
		if is_pause {
			obs.pause_updates += 1
		} else if full_changed {
			obs.key_non_pause_post_draw += 1
		}
	}
}

@(private = "file")
calm_observer_finish_key :: proc(obs: ^Calm_Observer) {
	if obs.key_non_pause_rewrites >= 2 || obs.key_non_pause_post_draw >= 2 {
		obs.second_changes += 1
	}
	obs.key_non_pause_rewrites = 0
	obs.key_non_pause_post_draw = 0
}

@(private = "file")
calm_hook_set_marked :: proc(data: rawptr, text: string, sel: imk.UTF16_Range, rep: imk.UTF16_Range) -> bool {
	obs := (^Calm_Observer)(data)
	ok := obs.base.set_marked_text(obs.base.data, text, sel, rep)
	if ok {
		obs.set_marked_calls += 1
		is_pause := obs.entry != nil && obs.entry.calm.in_pause_update
		calm_observer_record_draw(obs, is_pause)
	}
	return ok
}

@(private = "file")
calm_hook_insert :: proc(data: rawptr, text: string, rep: imk.UTF16_Range) -> bool {
	obs := (^Calm_Observer)(data)
	ok := obs.base.insert_text(obs.base.data, text, rep)
	return ok
}

@(private = "file")
calm_hook_supports :: proc(data: rawptr, prop: u32) -> (bool, bool) {
	obs := (^Calm_Observer)(data)
	return obs.base.supports_property(obs.base.data, prop)
}
@(private = "file")
calm_hook_bundle :: proc(data: rawptr, alloc: runtime.Allocator) -> (string, bool) {
	obs := (^Calm_Observer)(data)
	return obs.base.bundle_identifier(obs.base.data, alloc)
}
@(private = "file")
calm_hook_selected :: proc(data: rawptr) -> (imk.UTF16_Range, bool) {
	obs := (^Calm_Observer)(data)
	return obs.base.selected_range(obs.base.data)
}
@(private = "file")
calm_hook_marked :: proc(data: rawptr) -> (imk.UTF16_Range, bool) {
	obs := (^Calm_Observer)(data)
	return obs.base.marked_range(obs.base.data)
}
@(private = "file")
calm_hook_length :: proc(data: rawptr) -> (u64, bool) {
	obs := (^Calm_Observer)(data)
	return obs.base.length(obs.base.data)
}
@(private = "file")
calm_hook_string_from :: proc(data: rawptr, req: imk.UTF16_Range, alloc: runtime.Allocator) -> (imk.String_Result, bool) {
	obs := (^Calm_Observer)(data)
	return obs.base.string_from_range(obs.base.data, req, alloc)
}
@(private = "file")
calm_hook_window_level :: proc(data: rawptr) -> (i32, bool) {
	obs := (^Calm_Observer)(data)
	return obs.base.window_level(obs.base.data)
}
@(private = "file")
calm_hook_first_rect :: proc(data: rawptr, req: imk.UTF16_Range) -> (imk.Rect, imk.UTF16_Range, bool) {
	obs := (^Calm_Observer)(data)
	return obs.base.first_rect(obs.base.data, req)
}

@(private = "file")
drive_calm_sentence :: proc(
	st: ^imk.Session_Table,
	ctrl: rawptr,
	entry: ^imk.Session_Entry,
	id: imk.Session_ID,
	keys_str: string,
	romaji_mode: bool,
	pace_ms: i64,
	total_keys: ^int,
	set_marked_calls: ^int,
	rewrite_events: ^int,
	replaced_chars: ^int,
	second_changes: ^int,
	pause_updates: ^int,
	last_key_ms: ^[dynamic]i64,
) {
	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, "", imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return
	}
	defer imk.fake_client_destroy(&fc)

	obs := Calm_Observer{
		base  = imk.fake_client_table(&fc),
		fc    = &fc,
		entry = entry,
	}
	strings.builder_init(&obs.prev_vis)
	strings.builder_init(&obs.last_full_doc)
	defer {
		strings.builder_destroy(&obs.prev_vis)
		strings.builder_destroy(&obs.last_full_doc)
	}

	hooked := imk.Client{
		data              = &obs,
		supports_property = calm_hook_supports,
		bundle_identifier = calm_hook_bundle,
		selected_range    = calm_hook_selected,
		marked_range      = calm_hook_marked,
		length            = calm_hook_length,
		string_from_range = calm_hook_string_from,
		insert_text       = calm_hook_insert,
		set_marked_text   = calm_hook_set_marked,
		window_level      = calm_hook_window_level,
		first_rect        = calm_hook_first_rect,
	}

	_ = imk.session_set_client_override(st, id, &hooked)
	imk.controller_deactivate(ctrl)
	imk.controller_activate(ctrl)
	entry.sess.comp.live = true

	pace_dur := time.Duration(pace_ms) * time.Millisecond
	in_roman := false
	pos := 0
	key_count := 0
	last_key_tick := time.tick_now()

	for pos < len(keys_str) {
		r, w := utf8.decode_rune_in_string(keys_str[pos:])
		if w <= 0 do break
		pos += w

		if !romaji_mode {
			needs_roman := (r >= 'a' && r <= 'z') || r == '-'
			if needs_roman {
				if !in_roman {
					imk.session_set_mode(st, id, imk.INPUT_MODE_ROMAN, &hooked)
					in_roman = true
				}
				if !imk.session_handle_key(st, id, &hooked, engine.Key{kind = .Char, r = r}) {
					b := [1]u8{u8(r)}
					_ = hooked.insert_text(hooked.data, string(b[:]), imk.NOT_FOUND_RANGE)
				}
				continue
			}
			if in_roman {
				imk.session_set_mode(st, id, imk.INPUT_MODE_JAPANESE, &hooked)
				in_roman = false
			}
		}

		if key_count > 0 {
			calm_observer_finish_key(&obs)
		}

		latin: u8 = 0
		if romaji_mode && ((r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z')) {
			latin = u8(r)
		}

		obs.in_key = true
		t0 := time.tick_now()
		_ = imk.session_handle_key(st, id, &hooked, engine.Key{kind = .Char, r = r, latin = latin})
		obs.in_key = false
		last_key_tick = t0
		key_count += 1
		total_keys^ += 1

		is_last := (pos >= len(keys_str))
		if !is_last {
			dl := time.tick_add(t0, pace_dur)
			for time.tick_diff(time.tick_now(), dl) > 0 {
				imk.pump_main_runloop(0.002)
			}
		}
	}
	if in_roman {
		imk.session_set_mode(st, id, imk.INPUT_MODE_JAPANESE, &hooked)
	}

	// Wait after the last key until worker and any calm pause timer finish.
	obs.after_last_key = true
	obs.had_post_last_change = false
	dl_end := time.tick_add(time.tick_now(), 2 * time.Second)
	for time.tick_diff(time.tick_now(), dl_end) > 0 {
		worker_idle := entry.sess.comp.mode == .Empty ||
			entry.sess.comp.reading < 2 ||
			(entry.sess.comp.refined == entry.sess.comp.gen && !entry.sess.comp.held && entry.active_ticket == 0)
		if worker_idle && !st.calm_timer_armed {
			break
		}
		imk.pump_main_runloop(0.002)
	}
	calm_observer_finish_key(&obs)

	final_ns: i64 = 0
	if obs.had_post_last_change {
		final_ns = time.duration_nanoseconds(time.tick_diff(last_key_tick, obs.last_change_tick))
		if final_ns < 0 do final_ns = 0
	}
	append(last_key_ms, final_ns)

	// Commit cleanly without counting Enter as a typing rewrite.
	obs.in_key = true
	_ = imk.session_handle_key(st, id, &hooked, engine.Key{kind = .Enter})
	obs.in_key = false

	set_marked_calls^ += obs.set_marked_calls
	rewrite_events^ += obs.rewrite_events
	replaced_chars^ += obs.replaced_chars
	second_changes^ += obs.second_changes
	pause_updates^ += obs.pause_updates
}

@(private = "package")
evaluate_calm_on_live_controller :: proc(
	st: ^imk.Session_Table,
	ctrl: rawptr,
	entry: ^imk.Session_Entry,
	id: imk.Session_ID,
	eval_dir: string,
	pace_ms: i64,
	pause_ms: i64,
	full_corpus: bool = false,
) -> Calm_Eval_Summary {
	sum := Calm_Eval_Summary{
		pace_ms  = pace_ms,
		pause_ms = pause_ms,
	}

	typing_path, _ := filepath.join({eval_dir, "typing.tsv"}, context.allocator)
	defer delete(typing_path)
	long_path, _ := filepath.join({eval_dir, "long.tsv"}, context.allocator)
	defer delete(long_path)
	mozc_path, _ := filepath.join({eval_dir, "mozc.tsv"}, context.allocator)
	defer delete(mozc_path)

	typing_rows, typing_raw, typing_ok := load_typing_rows(typing_path)
	if !typing_ok do return sum
	defer { delete(typing_rows); delete(typing_raw) }

	long_rows, long_raw, long_ok := load_long_rows(long_path)
	if !long_ok do return sum
	defer { delete(long_rows); delete(long_raw) }

	mozc_rows, mozc_raw, mozc_ok := load_mozc_rows(mozc_path)
	if !mozc_ok do return sum
	defer {
		for r in mozc_rows { delete(r.id) }
		delete(mozc_rows)
		delete(mozc_raw)
	}

	saved_pause_ns := st.calm_pause_ns
	if pause_ms > 0 {
		st.calm_pause_ns = pause_ms * 1_000_000
	}
	defer { st.calm_pause_ns = saved_pause_ns }

	sum.loaded = true
	last_key_ns := make([dynamic]i64, 0, 128)
	defer delete(last_key_ns)

	// Deterministic representative selection:
	// - Default (for --eval-app gate): 10 typing.tsv (every 5th), 2 long.tsv (l001, l005), 8 mozc.tsv (every 38th).
	// - Full corpus (for detailed report): all 50 typing.tsv, 4 long.tsv, 20 mozc.tsv.
	typing_step := 1 if full_corpus else 5
	for row, i in typing_rows {
		if i % typing_step != 0 do continue
		sum.typing_rows += 1
		drive_calm_sentence(
			st, ctrl, entry, id, row.keys, true, pace_ms,
			&sum.total_keys, &sum.set_marked_calls, &sum.rewrite_events,
			&sum.replaced_chars, &sum.second_changes, &sum.pause_updates, &last_key_ns,
		)
	}

	long_indices_full := [4]int{0, 4, 15, 27}
	long_indices_gate := [2]int{0, 4}
	long_sel := long_indices_full[:] if full_corpus else long_indices_gate[:]
	for idx in long_sel {
		if idx >= len(long_rows) do continue
		sum.long_rows += 1
		drive_calm_sentence(
			st, ctrl, entry, id, long_rows[idx].reading, false, pace_ms,
			&sum.total_keys, &sum.set_marked_calls, &sum.rewrite_events,
			&sum.replaced_chars, &sum.second_changes, &sum.pause_updates, &last_key_ns,
		)
	}

	mozc_step := 15 if full_corpus else 38
	mozc_cap := 20 if full_corpus else 8
	for row, i in mozc_rows {
		if i % mozc_step != 0 || sum.mozc_rows >= mozc_cap do continue
		sum.mozc_rows += 1
		drive_calm_sentence(
			st, ctrl, entry, id, row.reading, false, pace_ms,
			&sum.total_keys, &sum.set_marked_calls, &sum.rewrite_events,
			&sum.replaced_chars, &sum.second_changes, &sum.pause_updates, &last_key_ns,
		)
	}

	if sum.total_keys > 0 {
		sum.rewrites_per_10_keys = 10.0 * f64(sum.rewrite_events) / f64(sum.total_keys)
		sum.replaced_per_10_keys = 10.0 * f64(sum.replaced_chars) / f64(sum.total_keys)
	}
	if len(last_key_ns) > 0 {
		p50, p95, _, _ := percentiles_ms(last_key_ns[:])
		sum.last_key_to_final_p50_ms = p50
		sum.last_key_to_final_p95_ms = p95
		tot: i64 = 0
		mx_ns: i64 = 0
		for v in last_key_ns {
			tot += v
			if v > mx_ns { mx_ns = v }
		}
		sum.last_key_to_final_mean_ms = f64(tot) / f64(len(last_key_ns)) / 1e6
		sum.last_key_to_final_max_ms = f64(mx_ns) / 1e6
	}
	return sum
}

@(private = "package")
run_calm_eval :: proc(
	dict_path: string,
	eval_dir: string,
	model_dir: string,
	pace_ms: i64,
	pause_ms: i64,
	full_corpus: bool,
) -> bool {
	ensure_self_test_app()
	df, derr := dictfile.open(dict_path)
	if derr != .None do return false
	defer dictfile.close(&df)

	eng, aerr := new(engine.Engine)
	if aerr != .None || eng == nil do return false
	defer free(eng)
	init_eng, eerr := engine.init(df.v)
	if eerr != .None do return false
	eng^ = init_eng
	defer engine.destroy(eng)

	if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
		return false
	}
	defer imk.runtime_destroy()
	st := imk.runtime_table()
	if !imk.session_table_configure_model(st, imk.Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = gpt2_metal.adapter(), dir = model_dir},
		initial_model_name = "genmai-90M",
		use_context        = true,
		context_range      = model.default_context_range(),
	}) {
		return false
	}
	ctrl := imk.create_controller_for_test()
	if ctrl == nil do return false
	defer {
		imk.controller_will_close(ctrl)
		imk.release_controller(ctrl)
	}
	id := imk.controller_session_id(ctrl)
	imk.controller_activate(ctrl)
	entry, eok := imk.session_table_lookup(st, id)
	if !eok do return false

	w := imk.session_table_worker(st)
	snap, rok := worker.wait_for_have(w, 1, 20 * time.Second)
	if !rok || snap.model_state != request.Model.Ready do return false

	warm := drive_app_row(st, ctrl, entry, id, "", "", "きょうはいいてんき", true, false)
	delete(warm.surface)

	sum := evaluate_calm_on_live_controller(st, ctrl, entry, id, eval_dir, pace_ms, pause_ms, full_corpus)
	fmt.printf("eval:calm pace=%dms pause=%dms rows=(typing=%d long=%d mozc=%d) keys=%d set_marked=%d rewrites=%d (%.2f/10keys) replaced=%d (%.2f/10keys) second_changes=%d pause_updates=%d last_key_to_final=(mean=%.1fms p50=%.1fms p95=%.1fms max=%.1fms)\n",
		sum.pace_ms, sum.pause_ms, sum.typing_rows, sum.long_rows, sum.mozc_rows,
		sum.total_keys, sum.set_marked_calls, sum.rewrite_events, sum.rewrites_per_10_keys,
		sum.replaced_chars, sum.replaced_per_10_keys, sum.second_changes, sum.pause_updates,
		sum.last_key_to_final_mean_ms, sum.last_key_to_final_p50_ms, sum.last_key_to_final_p95_ms, sum.last_key_to_final_max_ms)
	return sum.loaded
}

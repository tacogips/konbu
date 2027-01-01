#+build darwin
package konbu_app

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/dict"
import "konbu:core/request"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:imk"
import "konbu:model"
import gpt2_metal "konbu:model/gpt2/metal"
import "konbu:worker"

// Row-by-row evaluation of the real `Konbu.app` path (`KonbuInputController` + `imk.Session_Table`
// + `worker.Worker` thread + real `genmai-90M` Metal model) compared against `engine.rank_two_round`
// / `engine.convert_and_rank` across `eval/mozc.tsv`, `eval/context.tsv`, and `eval/long.tsv`.

@(private = "package")
App_Mozc_Row :: struct {
	id:       string,
	reading:  string,
	expected: string,
	is_test:  bool,
}

@(private = "package")
App_Context_Row :: struct {
	pair_id:  string,
	is_right: bool,
	is_test:  bool,
	left:     string,
	reading:  string,
	right:    string,
	expected: string,
}

@(private = "package")
App_Long_Row :: struct {
	id:       string,
	reading:  string,
	expected: string,
	is_test:  bool,
}

@(private = "file")
App_Row_Outcome :: struct {
	surface:       string,
	settle_ns:     i64,
	had_settled:   bool,
	had_result:    bool,
	had_gen_cands: bool,
	reading_ok:    bool,
	prot_ok:       bool,
}

@(private = "file")
App_Diff_Entry :: struct {
	dataset:        string,
	mode:           string,
	row_id:         string,
	reading:        string,
	expected:       string,
	app_surface:    string,
	engine_surface: string,
	app_hit:        bool,
	engine_hit:     bool,
	reason:         string,
}

@(private = "package")
load_mozc_rows :: proc(path: string) -> ([dynamic]App_Mozc_Row, []u8, bool) {
	rows := make([dynamic]App_Mozc_Row)
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		delete(rows)
		return nil, nil, false
	}
	txt := string(data)
	idx := 0
	for raw_line in strings.split_lines_iterator(&txt) {
		line := strings.trim_right(raw_line, "\r\n")
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' do continue
		tab := strings.index_byte(line, '\t')
		if tab <= 0 || tab + 1 >= len(line) do continue
		rd := strings.trim_space(line[:tab])
		exp := strings.trim_space(line[tab + 1:])
		if len(rd) == 0 || len(exp) == 0 do continue
		idx += 1
		is_test := (dict.key_hash(transmute([]u8)rd) & 1) != 0
		append(&rows, App_Mozc_Row{
			id       = fmt.aprintf("m%03d", idx),
			reading  = rd,
			expected = exp,
			is_test  = is_test,
		})
	}
	return rows, data, len(rows) == 307
}

@(private = "package")
load_context_rows :: proc(path: string) -> ([dynamic]App_Context_Row, []u8, bool) {
	rows := make([dynamic]App_Context_Row)
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		delete(rows)
		return nil, nil, false
	}
	txt := string(data)
	for raw_line in strings.split_lines_iterator(&txt) {
		line := strings.trim_right(raw_line, "\r\n")
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' do continue
		parts: [6]string
		rest := line
		ok := true
		for pi in 0 ..< 5 {
			t := strings.index_byte(rest, '\t')
			if t < 0 {
				ok = false
				break
			}
			parts[pi] = rest[:t]
			rest = rest[t + 1:]
		}
		if !ok do continue
		parts[5] = rest
		pid := strings.trim_space(parts[0])
		side := strings.trim_space(parts[1])
		is_test := (dict.key_hash(transmute([]u8)pid) & 1) != 0
		append(&rows, App_Context_Row{
			pair_id  = pid,
			is_right = (side == "right"),
			is_test  = is_test,
			left     = parts[2],
			reading  = parts[3],
			right    = parts[4],
			expected = parts[5],
		})
	}
	return rows, data, len(rows) == 270
}

@(private = "package")
load_long_rows :: proc(path: string) -> ([dynamic]App_Long_Row, []u8, bool) {
	rows := make([dynamic]App_Long_Row)
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		delete(rows)
		return nil, nil, false
	}
	txt := string(data)
	for raw_line in strings.split_lines_iterator(&txt) {
		line := strings.trim_right(raw_line, "\r\n")
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' do continue
		t1 := strings.index_byte(line, '\t')
		if t1 <= 0 || t1 + 1 >= len(line) do continue
		rest := line[t1 + 1:]
		t2 := strings.index_byte(rest, '\t')
		if t2 <= 0 || t2 + 1 >= len(rest) do continue
		id := strings.trim_space(line[:t1])
		rd := strings.trim_space(rest[:t2])
		exp := strings.trim_space(rest[t2 + 1:])
		is_test := (dict.key_hash(transmute([]u8)id) & 1) != 0
		append(&rows, App_Long_Row{
			id       = id,
			reading  = rd,
			expected = exp,
			is_test  = is_test,
		})
	}
	return rows, data, len(rows) == 40
}

@(private = "package")
pump_until_settled :: proc(st: ^imk.Session_Table, entry: ^imk.Session_Entry, timeout: time.Duration) {
	dl := time.tick_add(time.tick_now(), timeout)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		done := entry.sess.comp.mode == .Empty ||
			(entry.sess.comp.reading < 2) ||
			(entry.sess.comp.refined == entry.sess.comp.gen && !entry.sess.comp.held && entry.active_ticket == 0)
		if done {
			break
		}
		imk.pump_main_runloop(0.001)
	}
	_ = st
}

// Wait for Round 1 to settle, fire calm pause (so any pause-gated ENGLISH_ROUND / pair decision
// launches once), and wait for any follow-up ENGLISH_ROUND / ENGLISH_BASE_ROUND to settle.
@(private = "package")
pump_until_pause_settled :: proc(st: ^imk.Session_Table, entry: ^imk.Session_Entry, id: imk.Session_ID, timeout: time.Duration) {
	pump_until_settled(st, entry, timeout)
	imk.session_fire_pause_now(st, id)
	dl := time.tick_add(time.tick_now(), timeout)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		done := entry.active_ticket == 0 && !entry.english_pending_valid && !entry.sess.comp.held
		if done {
			break
		}
		imk.pump_main_runloop(0.001)
	}
}

// Drive one reading through the real app path (`KonbuInputController` + `Fake_Client` + `worker.Worker`).
@(private = "package")
drive_app_row :: proc(
	st: ^imk.Session_Table,
	ctrl: rawptr,
	entry: ^imk.Session_Entry,
	id: imk.Session_ID,
	left: string,
	right: string,
	reading: string,
	live: bool,
	is_long: bool,
	key_lats_ns: ^[dynamic]i64 = nil,
) -> App_Row_Outcome {
	init_doc := strings.concatenate({left, right})
	defer delete(init_doc)

	fc: imk.Fake_Client
	if !imk.fake_client_init(&fc, init_doc, imk.Fake_Client_Config{bundle_id = "com.apple.TextEdit"}) {
		return {}
	}
	defer imk.fake_client_destroy(&fc)
	imk.fake_client_set_cursor_byte(&fc, u32(len(left)))
	c := imk.fake_client_table(&fc)

	_ = imk.session_set_client_override(st, id, &c)
	imk.controller_deactivate(ctrl)
	imk.controller_activate(ctrl)
	entry.sess.comp.live = live

	had_settled := false
	had_gen := false
	in_roman := false
	pos := 0
	rune_idx := 0
	for pos < len(reading) {
		r, w := utf8.decode_rune_in_string(reading[pos:])
		if w <= 0 do break
		pos += w
		rune_idx += 1

		// Pre-transcribed readings (e.g. `eval/long.tsv` l011 "macOS", "UTF-8") contain literal
		// lowercase ASCII or '-' that Romaji mode would transcribe ("ma"->"ま", "-"->"ー").
		// Switch to Roman mode for those runs, matching real user input (英数 -> ASCII -> かな).
		needs_roman := (r >= 'a' && r <= 'z') || r == '-'
		if needs_roman {
			if !in_roman {
				if entry.active_ticket != 0 {
					pump_until_settled(st, entry, 2 * time.Second)
				}
				imk.session_set_mode(st, id, imk.INPUT_MODE_ROMAN, &c)
				in_roman = true
			}
			// In Roman mode, Konbu passes the key through and the client inserts the ASCII byte directly.
			if !imk.session_handle_key(st, id, &c, engine.Key{kind = .Char, r = r}) {
				b := [1]u8{u8(r)}
				_ = c.insert_text(c.data, string(b[:]), imk.NOT_FOUND_RANGE)
			}
			continue
		}
		if in_roman {
			imk.session_set_mode(st, id, imk.INPUT_MODE_JAPANESE, &c)
			in_roman = false
		}

		// During live typing, let the worker keep up periodically (every 4 kana and before the
		// 40/48-kana cap trim) so `core/segs.settle` does not lock unrefined dictionary guesses
		// as if the user typed 15+ kana in 0.1 ms.
		if live && entry.active_ticket != 0 && ((is_long && (rune_idx % 4 == 0 || entry.sess.comp.reading >= 36)) || (!is_long && entry.sess.comp.reading >= 8 && (rune_idx % 4 == 0))) {
			pump_until_settled(st, entry, 2 * time.Second)
		}

		tk0 := time.tick_now()
		_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Char, r = r})
		if key_lats_ns != nil {
			append(key_lats_ns, time.duration_nanoseconds(time.tick_since(tk0)))
		}
		if entry.sess.settled_end > 0 {
			had_settled = true
		}
		if entry.sess.comp.gen_cands > 0 {
			had_gen = true
		}
	}
	if in_roman {
		imk.session_set_mode(st, id, imk.INPUT_MODE_JAPANESE, &c)
	}

	t_settle0 := time.tick_now()
	pump_until_settled(st, entry, 3 * time.Second)
	settle_ns := time.duration_nanoseconds(time.tick_since(t_settle0))

	had_result := entry.sess.comp.has_result || entry.sess.comp.reading < 2
	if entry.sess.comp.gen_cands > 0 {
		had_gen = true
	}

	if !live && entry.sess.comp.mode == .Edit {
		_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Space})
	}
	_ = imk.session_handle_key(st, id, &c, engine.Key{kind = .Enter})

	doc := imk.fake_client_text(&fc)
	surf := ""
	reading_ok := false
	if len(doc) >= len(left) + len(right) && strings.has_prefix(doc, left) && strings.has_suffix(doc, right) {
		mid := doc[len(left):len(doc) - len(right)]
		surf, _ = strings.clone(mid)
		if is_long {
			reading_ok = len(surf) > 0
		} else {
			reading_ok = engine.verify_reading(st.eng.dict, reading, surf) || surf == reading
		}
	}
	prot_ok := engine.verify_protected_spans(reading, surf)

	return App_Row_Outcome{
		surface       = surf,
		settle_ns     = settle_ns,
		had_settled   = had_settled,
		had_result    = had_result,
		had_gen_cands = had_gen,
		reading_ok    = reading_ok,
		prot_ok       = prot_ok,
	}
}

@(private = "file")
classify_diff_reason :: proc(
	is_long: bool,
	app_live_mode: bool,
	eng_live_mode: bool,
	app_out: App_Row_Outcome,
	eng_used_model: bool,
	eng_r2_changed: bool,
	eng_beam_changed: bool,
) -> string {
	if is_long {
		return "session_cap_trim_40_48_vs_segs_64_chunking"
	}
	if !app_out.had_result && eng_used_model {
		return "worker_deadline_200ms_expired"
	}
	if app_out.had_result && !eng_used_model {
		return "engine_deadline_200ms_expired"
	}
	if app_live_mode && app_out.had_settled {
		return "live_settled_prefix_constraint"
	}
	if app_live_mode && !eng_live_mode {
		if eng_r2_changed {
			return "live_skips_round2_vs_full_round2"
		}
		if eng_beam_changed {
			return "live_1beam_vs_full_5beam"
		}
		return "live_mode_vs_full_mode"
	}
	if !app_live_mode && !eng_live_mode {
		return "worker_generation_before_round2_or_deadline_timing"
	}
	return "other"
}

@(private = "package")
run_app_path_eval :: proc(
	dict_path: string,
	eval_dir: string,
	model_dir: string,
	out_path: string,
	context_range: model.Context_Range = {},
) -> bool {
	ctx_range := model.resolve_context_range(context_range)
	ensure_self_test_app()

	mozc_path, _ := filepath.join({eval_dir, "mozc.tsv"}, context.allocator)
	defer delete(mozc_path)
	ctx_path, _ := filepath.join({eval_dir, "context.tsv"}, context.allocator)
	defer delete(ctx_path)
	long_path, _ := filepath.join({eval_dir, "long.tsv"}, context.allocator)
	defer delete(long_path)

	mozc_rows, mozc_raw, mozc_ok := load_mozc_rows(mozc_path)
	if !mozc_ok {
		fmt.eprintf("eval:app FAIL: could not load canonical mozc.tsv from %s\n", mozc_path)
		return false
	}
	defer {
		for r in mozc_rows { delete(r.id) }
		delete(mozc_rows)
		delete(mozc_raw)
	}

	ctx_rows, ctx_raw, ctx_ok := load_context_rows(ctx_path)
	if !ctx_ok {
		fmt.eprintf("eval:app FAIL: could not load canonical context.tsv from %s\n", ctx_path)
		return false
	}
	defer {
		delete(ctx_rows)
		delete(ctx_raw)
	}

	long_rows, long_raw, long_ok := load_long_rows(long_path)
	if !long_ok {
		fmt.eprintf("eval:app FAIL: could not load canonical long.tsv from %s\n", long_path)
		return false
	}
	defer {
		delete(long_rows)
		delete(long_raw)
	}

	wpath, _ := filepath.join({model_dir, "konbu.weights"}, context.allocator)
	defer delete(wpath)
	if !os.exists(wpath) {
		fmt.eprintf("eval:app FAIL: model weights not found at %s\n", wpath)
		return false
	}

	df, derr := dictfile.open(dict_path)
	if derr != .None {
		fmt.eprintf("eval:app FAIL: failed to open dict %s (%v)\n", dict_path, derr)
		return false
	}
	defer dictfile.close(&df)

	eng, alloc_err := new(engine.Engine)
	if alloc_err != .None || eng == nil {
		fmt.eprintln("eval:app FAIL: engine allocation failed")
		return false
	}
	defer free(eng)
	init_eng, eerr := engine.init(df.v)
	if eerr != .None {
		fmt.eprintf("eval:app FAIL: engine.init failed (%v)\n", eerr)
		return false
	}
	eng^ = init_eng
	defer engine.destroy(eng)

	// Storage for Phase 1 (app path) outcomes.
	mozc_app_pause := make([]App_Row_Outcome, len(mozc_rows))
	mozc_app_live := make([]App_Row_Outcome, len(mozc_rows))
	ctx_app_pause := make([]App_Row_Outcome, len(ctx_rows))
	ctx_app_live := make([]App_Row_Outcome, len(ctx_rows))
	long_app_live := make([]App_Row_Outcome, len(long_rows))
	defer {
		for o in mozc_app_pause { delete(o.surface) }
		for o in mozc_app_live { delete(o.surface) }
		for o in ctx_app_pause { delete(o.surface) }
		for o in ctx_app_live { delete(o.surface) }
		for o in long_app_live { delete(o.surface) }
		delete(mozc_app_pause)
		delete(mozc_app_live)
		delete(ctx_app_pause)
		delete(ctx_app_live)
		delete(long_app_live)
	}

	app_key_lats := make([dynamic]i64, 0, 16384)
	app_live_lats := make([dynamic]i64, 0, len(mozc_rows) + len(ctx_rows))
	app_pause_lats := make([dynamic]i64, 0, len(mozc_rows) + len(ctx_rows))
	defer {
		delete(app_key_lats)
		delete(app_live_lats)
		delete(app_pause_lats)
	}

	app_path_ok_fails: u64 = 0
	app_gens_delivered: u64 = 0
	app_r2_published: u64 = 0
	app_peak_phys: u64 = 0
	app_peak_rss: u64 = 0
	app_steady_metrics := Proc_Metrics{}
	en_summary := App_English_Summary{}
	calm_summary := Calm_Eval_Summary{}

	// ---------------- Phase 1: Real App Path (Controller + Worker + Real genmai-90M) ----------------
	{
		if !imk.runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true) {
			fmt.eprintln("eval:app FAIL: imk.runtime_init failed")
			return false
		}
		defer imk.runtime_destroy()
		st := imk.runtime_table()

		if !imk.session_table_configure_model(st, imk.Model_Host_Config{
			enabled            = true,
			initial_model      = worker.Model_Config{adapter = gpt2_metal.adapter(), dir = model_dir},
			initial_model_name = "genmai-90M",
			use_context        = true,
			context_range      = ctx_range,
		}) {
			fmt.eprintln("eval:app FAIL: session_table_configure_model failed")
			return false
		}

		ctrl := imk.create_controller_for_test()
		if ctrl == nil {
			fmt.eprintln("eval:app FAIL: create_controller_for_test failed")
			return false
		}
		defer {
			imk.controller_will_close(ctrl)
			imk.release_controller(ctrl)
		}
		id := imk.controller_session_id(ctrl)
		imk.controller_activate(ctrl)
		entry, eok := imk.session_table_lookup(st, id)
		if !eok {
			fmt.eprintln("eval:app FAIL: session lookup failed")
			return false
		}

		w := imk.session_table_worker(st)
		snap, rok := worker.wait_for_have(w, 1, 20 * time.Second)
		if !rok || snap.model_state != request.Model.Ready {
			fmt.eprintln("eval:app FAIL: genmai-90M did not reach Ready on worker")
			return false
		}

		// Warmup one row so one-time shader init is excluded from timings.
		warm := drive_app_row(st, ctrl, entry, id, "", "", "きょうはいいてんき", true, false)
		delete(warm.surface)

		sample_mem :: proc(peak_phys, peak_rss: ^u64) {
			m := read_proc_metrics()
			if m.ok {
				if m.phys_footprint_bytes > peak_phys^ { peak_phys^ = m.phys_footprint_bytes }
				if m.rss_bytes > peak_rss^ { peak_rss^ = m.rss_bytes }
			}
		}

		// 1a. mozc.tsv (307 rows) — pause (classic) and live.
		for row, i in mozc_rows {
			op := drive_app_row(st, ctrl, entry, id, "", "", row.reading, false, false, &app_key_lats)
			mozc_app_pause[i] = op
			append(&app_pause_lats, op.settle_ns)

			ol := drive_app_row(st, ctrl, entry, id, "", "", row.reading, true, false, &app_key_lats)
			mozc_app_live[i] = ol
			append(&app_live_lats, ol.settle_ns)
			if (i % 64) == 63 { sample_mem(&app_peak_phys, &app_peak_rss) }
		}

		// 1b. context.tsv (270 rows) — pause (classic) and live.
		for row, i in ctx_rows {
			op := drive_app_row(st, ctrl, entry, id, row.left, row.right, row.reading, false, false, &app_key_lats)
			ctx_app_pause[i] = op
			append(&app_pause_lats, op.settle_ns)

			ol := drive_app_row(st, ctrl, entry, id, row.left, row.right, row.reading, true, false, &app_key_lats)
			ctx_app_live[i] = ol
			append(&app_live_lats, ol.settle_ns)
			if (i % 64) == 63 { sample_mem(&app_peak_phys, &app_peak_rss) }
		}

		// 1c. long.tsv (40 rows > 64 runes) — live mode.
		for row, i in long_rows {
			ol := drive_app_row(st, ctrl, entry, id, "", "", row.reading, true, true, &app_key_lats)
			long_app_live[i] = ol
			if (i % 10) == 9 { sample_mem(&app_peak_phys, &app_peak_rss) }
		}

		// 1d. english.tsv (50 rows, both sides / left only / no context) + Part A impact on mozc/context/long/typing.
		en_summary = evaluate_english_on_live_controller(st, ctrl, entry, id, eval_dir, mozc_rows[:], ctx_rows[:], long_rows[:])

		// 1e. Natural-pace calm live conversion measurement (90 ms key spacing, CALM_PAUSE_MS pause).
		calm_summary = evaluate_calm_on_live_controller(st, ctrl, entry, id, eval_dir, 90, imk.CALM_PAUSE_MS, false)

		sample_mem(&app_peak_phys, &app_peak_rss)
		app_steady_metrics = read_proc_metrics()
		app_path_ok_fails = st.total_path_ok_failures
		app_gens_delivered = st.model_generations_delivered
		app_r2_published = st.model_round2_published
	}

	// ---------------- Phase 2: Reference `engine.rank_two_round` / `engine.convert_and_rank` ----------------
	adp := gpt2_metal.adapter()
	handle, herr := adp.open(model_dir, context.allocator)
	if herr != .None || handle == nil {
		fmt.eprintf("eval:app FAIL: reference adapter open failed (%v)\n", herr)
		return false
	}
	defer adp.close(handle)

	params := engine.default_rank_params()
	dl_ms := adp.rank_deadline_ms // 200 ms

	diffs := make([dynamic]App_Diff_Entry, 0, 64)
	defer {
		for d in diffs {
			delete(d.app_surface)
			delete(d.engine_surface)
		}
		delete(diffs)
	}

	// Stats accumulators.
	mozc_dict_hits, mozc_eng_pause_hits, mozc_eng_live_hits, mozc_app_pause_hits, mozc_app_live_hits := 0, 0, 0, 0, 0
	mozc_pause_match, mozc_live_vs_pause_match, mozc_live_vs_live_match := 0, 0, 0

	ctx_dict_all, ctx_dict_test := 0, 0
	ctx_eng_pause_all, ctx_eng_pause_test := 0, 0
	ctx_eng_live_all, ctx_eng_live_test := 0, 0
	ctx_app_pause_all, ctx_app_pause_test := 0, 0
	ctx_app_live_all, ctx_app_live_test := 0, 0
	ctx_test_total := 0
	ctx_pause_match, ctx_live_vs_pause_match, ctx_live_vs_live_match := 0, 0, 0

	long_eng_pause_hits, long_eng_live_hits, long_app_live_hits := 0, 0, 0
	long_live_vs_pause_match, long_live_vs_live_match := 0, 0

	reading_errors := 0
	prot_errors := 0

	// 2a. mozc.tsv reference + comparison.
	for row, i in mozc_rows {
		engine.reset(eng)
		cres, cerr := engine.convert(eng, row.reading, nil, 0, engine.MAX_CANDIDATES, false)
		if cerr != .None || len(cres.candidates) == 0 {
			engine.free_convert_result(&cres)
			continue
		}
		defer engine.free_convert_result(&cres)

		if engine.eval_surfaces_width_equal(cres.candidates[0].surface, row.expected) { mozc_dict_hits += 1 }

		tr_p, _ := engine.rank_two_round(eng, adp, handle, "", "", row.reading, cres.candidates, nil, params, dl_ms, context.allocator, false, ctx_range)
		defer engine.free_two_round_result(&tr_p)
		eng_p := tr_p.chosen.surface if tr_p.has_chosen else cres.candidates[0].surface

		tr_l, _ := engine.rank_two_round(eng, adp, handle, "", "", row.reading, cres.candidates, nil, params, dl_ms, context.allocator, true, ctx_range)
		defer engine.free_two_round_result(&tr_l)
		eng_l := tr_l.chosen.surface if tr_l.has_chosen else cres.candidates[0].surface

		ap := mozc_app_pause[i]
		al := mozc_app_live[i]
		if !ap.reading_ok || !al.reading_ok { reading_errors += 1 }
		if !ap.prot_ok || !al.prot_ok { prot_errors += 1 }

		if engine.eval_surfaces_width_equal(eng_p, row.expected) { mozc_eng_pause_hits += 1 }
		if engine.eval_surfaces_width_equal(eng_l, row.expected) { mozc_eng_live_hits += 1 }
		if engine.eval_surfaces_width_equal(ap.surface, row.expected) { mozc_app_pause_hits += 1 }
		if engine.eval_surfaces_width_equal(al.surface, row.expected) { mozc_app_live_hits += 1 }

		if ap.surface == eng_p {
			mozc_pause_match += 1
		} else {
			as_c, _ := strings.clone(ap.surface)
			es_c, _ := strings.clone(eng_p)
			append(&diffs, App_Diff_Entry{
				dataset        = "mozc",
				mode           = "app_pause_vs_eng_pause",
				row_id         = row.id,
				reading        = row.reading,
				expected       = row.expected,
				app_surface    = as_c,
				engine_surface = es_c,
				app_hit        = engine.eval_surfaces_width_equal(ap.surface, row.expected),
				engine_hit     = engine.eval_surfaces_width_equal(eng_p, row.expected),
				reason         = classify_diff_reason(false, false, false, ap, tr_p.used_model, tr_p.round2_changed, tr_p.beam_changed),
			})
		}
		if al.surface == eng_p {
			mozc_live_vs_pause_match += 1
		} else {
			as_c, _ := strings.clone(al.surface)
			es_c, _ := strings.clone(eng_p)
			append(&diffs, App_Diff_Entry{
				dataset        = "mozc",
				mode           = "app_live_vs_eng_pause",
				row_id         = row.id,
				reading        = row.reading,
				expected       = row.expected,
				app_surface    = as_c,
				engine_surface = es_c,
				app_hit        = engine.eval_surfaces_width_equal(al.surface, row.expected),
				engine_hit     = engine.eval_surfaces_width_equal(eng_p, row.expected),
				reason         = classify_diff_reason(false, true, false, al, tr_p.used_model, tr_p.round2_changed, tr_p.beam_changed),
			})
		}
		if al.surface == eng_l { mozc_live_vs_live_match += 1 }
	}

	// 2b. context.tsv reference + comparison.
	for row, i in ctx_rows {
		if row.is_test { ctx_test_total += 1 }
		engine.reset(eng)
		cres, cerr := engine.convert(eng, row.reading, nil, 0, engine.MAX_CANDIDATES, false)
		if cerr != .None || len(cres.candidates) == 0 {
			engine.free_convert_result(&cres)
			continue
		}
		defer engine.free_convert_result(&cres)

		if engine.eval_surfaces_width_equal(cres.candidates[0].surface, row.expected) {
			ctx_dict_all += 1
			if row.is_test { ctx_dict_test += 1 }
		}

		tr_p, _ := engine.rank_two_round(eng, adp, handle, row.left, row.right, row.reading, cres.candidates, nil, params, dl_ms, context.allocator, false, ctx_range)
		defer engine.free_two_round_result(&tr_p)
		eng_p := tr_p.chosen.surface if tr_p.has_chosen else cres.candidates[0].surface

		tr_l, _ := engine.rank_two_round(eng, adp, handle, row.left, row.right, row.reading, cres.candidates, nil, params, dl_ms, context.allocator, true, ctx_range)
		defer engine.free_two_round_result(&tr_l)
		eng_l := tr_l.chosen.surface if tr_l.has_chosen else cres.candidates[0].surface

		ap := ctx_app_pause[i]
		al := ctx_app_live[i]
		if !ap.reading_ok || !al.reading_ok { reading_errors += 1 }
		if !ap.prot_ok || !al.prot_ok { prot_errors += 1 }

		if engine.eval_surfaces_width_equal(eng_p, row.expected) { ctx_eng_pause_all += 1; if row.is_test { ctx_eng_pause_test += 1 } }
		if engine.eval_surfaces_width_equal(eng_l, row.expected) { ctx_eng_live_all += 1; if row.is_test { ctx_eng_live_test += 1 } }
		if engine.eval_surfaces_width_equal(ap.surface, row.expected) { ctx_app_pause_all += 1; if row.is_test { ctx_app_pause_test += 1 } }
		if engine.eval_surfaces_width_equal(al.surface, row.expected) { ctx_app_live_all += 1; if row.is_test { ctx_app_live_test += 1 } }

		if ap.surface == eng_p {
			ctx_pause_match += 1
		} else {
			as_c, _ := strings.clone(ap.surface)
			es_c, _ := strings.clone(eng_p)
			append(&diffs, App_Diff_Entry{
				dataset        = "context",
				mode           = "app_pause_vs_eng_pause",
				row_id         = row.pair_id,
				reading        = row.reading,
				expected       = row.expected,
				app_surface    = as_c,
				engine_surface = es_c,
				app_hit        = engine.eval_surfaces_width_equal(ap.surface, row.expected),
				engine_hit     = engine.eval_surfaces_width_equal(eng_p, row.expected),
				reason         = classify_diff_reason(false, false, false, ap, tr_p.used_model, tr_p.round2_changed, tr_p.beam_changed),
			})
		}
		if al.surface == eng_p {
			ctx_live_vs_pause_match += 1
		} else {
			as_c, _ := strings.clone(al.surface)
			es_c, _ := strings.clone(eng_p)
			append(&diffs, App_Diff_Entry{
				dataset        = "context",
				mode           = "app_live_vs_eng_pause",
				row_id         = row.pair_id,
				reading        = row.reading,
				expected       = row.expected,
				app_surface    = as_c,
				engine_surface = es_c,
				app_hit        = engine.eval_surfaces_width_equal(al.surface, row.expected),
				engine_hit     = engine.eval_surfaces_width_equal(eng_p, row.expected),
				reason         = classify_diff_reason(false, true, false, al, tr_p.used_model, tr_p.round2_changed, tr_p.beam_changed),
			})
		}
		if al.surface == eng_l { ctx_live_vs_live_match += 1 }
	}

	// 2c. long.tsv reference + comparison.
	for row, i in long_rows {
		engine.reset(eng)
		rp, _ := engine.convert_and_rank(eng, adp, handle, "", "", row.reading, engine.MAX_CANDIDATES, params, 0, false, context.allocator, false, ctx_range)
		defer engine.free_convert_and_rank_result(&rp)
		eng_p := rp.candidates[0].surface if len(rp.candidates) > 0 else ""

		engine.reset(eng)
		rl, _ := engine.convert_and_rank(eng, adp, handle, "", "", row.reading, engine.MAX_CANDIDATES, params, 0, false, context.allocator, true, ctx_range)
		defer engine.free_convert_and_rank_result(&rl)
		eng_l := rl.candidates[0].surface if len(rl.candidates) > 0 else ""

		al := long_app_live[i]
		if !al.reading_ok { reading_errors += 1 }
		if !al.prot_ok { prot_errors += 1 }

		if engine.eval_surfaces_width_equal(eng_p, row.expected) { long_eng_pause_hits += 1 }
		if engine.eval_surfaces_width_equal(eng_l, row.expected) { long_eng_live_hits += 1 }
		if engine.eval_surfaces_width_equal(al.surface, row.expected) { long_app_live_hits += 1 }

		if al.surface == eng_p {
			long_live_vs_pause_match += 1
		} else {
			as_c, _ := strings.clone(al.surface)
			es_c, _ := strings.clone(eng_p)
			append(&diffs, App_Diff_Entry{
				dataset        = "long",
				mode           = "app_live_vs_eng_pause",
				row_id         = row.id,
				reading        = row.reading,
				expected       = row.expected,
				app_surface    = as_c,
				engine_surface = es_c,
				app_hit        = engine.eval_surfaces_width_equal(al.surface, row.expected),
				engine_hit     = engine.eval_surfaces_width_equal(eng_p, row.expected),
				reason         = classify_diff_reason(true, true, false, al, true, false, false),
			})
		}
		if al.surface == eng_l { long_live_vs_live_match += 1 }
	}

	mozc_app_pause_pct := 100.0 * f64(mozc_app_pause_hits) / f64(len(mozc_rows))
	mozc_app_live_pct := 100.0 * f64(mozc_app_live_hits) / f64(len(mozc_rows))
	mozc_eng_pause_pct := 100.0 * f64(mozc_eng_pause_hits) / f64(len(mozc_rows))
	mozc_eng_live_pct := 100.0 * f64(mozc_eng_live_hits) / f64(len(mozc_rows))
	mozc_dict_pct := 100.0 * f64(mozc_dict_hits) / f64(len(mozc_rows))

	ctx_dict_test_pct := 100.0 * f64(ctx_dict_test) / f64(ctx_test_total)
	ctx_app_pause_test_pct := 100.0 * f64(ctx_app_pause_test) / f64(ctx_test_total)
	ctx_app_live_test_pct := 100.0 * f64(ctx_app_live_test) / f64(ctx_test_total)
	ctx_eng_pause_test_pct := 100.0 * f64(ctx_eng_pause_test) / f64(ctx_test_total)
	ctx_eng_live_test_pct := 100.0 * f64(ctx_eng_live_test) / f64(ctx_test_total)
	ctx_app_pause_gain := ctx_app_pause_test_pct - ctx_dict_test_pct
	ctx_app_live_gain := ctx_app_live_test_pct - ctx_dict_test_pct

	key_p50, key_p95, key_p99, _ := percentiles_ms(app_key_lats[:])
	live_p50, live_p95, live_p99, _ := percentiles_ms(app_live_lats[:])
	pause_p50, pause_p95, pause_p99, _ := percentiles_ms(app_pause_lats[:])

	CALM_REWRITES_PER_10_KEYS_GATE :: 2.5

	gate_mozc_pause := mozc_app_pause_pct >= 79.0
	gate_mozc_live := mozc_app_live_pct >= 79.0
	gate_ctx_pause := ctx_app_pause_test_pct >= 60.0 && ctx_app_pause_gain >= 15.0
	gate_ctx_live := ctx_app_live_test_pct >= 60.0 && ctx_app_live_gain >= 15.0
	gate_invariants := reading_errors == 0 && prot_errors == 0 && app_path_ok_fails == 0
	gate_key_p99 := key_p99 <= 16.0
	gate_fp := app_steady_metrics.ok && app_steady_metrics.phys_footprint_bytes <= MODEL_FOOTPRINT_GATE_BYTES
	gate_english := en_summary.loaded && en_summary.no_ctx_stayed_jp == en_summary.total && en_summary.wrong_switches_en == 0
	gate_calm_second := calm_summary.loaded && calm_summary.second_changes == 0
	gate_calm_rewrites := calm_summary.loaded && calm_summary.rewrites_per_10_keys <= CALM_REWRITES_PER_10_KEYS_GATE
	all_passed := gate_mozc_pause && gate_mozc_live && gate_ctx_pause && gate_ctx_live && gate_invariants && gate_key_p99 && gate_fp && gate_english && gate_calm_second && gate_calm_rewrites

	// Write JSON report.
	if len(out_path) > 0 {
		out_dir := filepath.dir(out_path)
		if out_dir != "" && out_dir != "." {
			_ = os.make_directory_all(out_dir)
		}
		jb: strings.Builder
		strings.builder_init(&jb)
		defer strings.builder_destroy(&jb)

		fmt.sbprintln(&jb, "{")
		fmt.sbprintln(&jb, "  \"mozc\": {")
		fmt.sbprintf(&jb, "    \"total\": %d,\n", len(mozc_rows))
		fmt.sbprintf(&jb, "    \"dict_top1_pct\": %.2f,\n", mozc_dict_pct)
		fmt.sbprintf(&jb, "    \"engine_pause_hits\": %d, \"engine_pause_pct\": %.2f,\n", mozc_eng_pause_hits, mozc_eng_pause_pct)
		fmt.sbprintf(&jb, "    \"engine_live_hits\": %d, \"engine_live_pct\": %.2f,\n", mozc_eng_live_hits, mozc_eng_live_pct)
		fmt.sbprintf(&jb, "    \"app_pause_hits\": %d, \"app_pause_pct\": %.2f,\n", mozc_app_pause_hits, mozc_app_pause_pct)
		fmt.sbprintf(&jb, "    \"app_live_hits\": %d, \"app_live_pct\": %.2f,\n", mozc_app_live_hits, mozc_app_live_pct)
		fmt.sbprintf(&jb, "    \"app_pause_matches_engine_pause\": %d,\n", mozc_pause_match)
		fmt.sbprintf(&jb, "    \"app_live_matches_engine_pause\": %d,\n", mozc_live_vs_pause_match)
		fmt.sbprintf(&jb, "    \"app_live_matches_engine_live\": %d\n", mozc_live_vs_live_match)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"context\": {")
		fmt.sbprintf(&jb, "    \"total\": %d, \"test_total\": %d,\n", len(ctx_rows), ctx_test_total)
		fmt.sbprintf(&jb, "    \"dict_test_pct\": %.2f,\n", ctx_dict_test_pct)
		fmt.sbprintf(&jb, "    \"engine_pause_all_hits\": %d, \"engine_pause_test_pct\": %.2f,\n", ctx_eng_pause_all, ctx_eng_pause_test_pct)
		fmt.sbprintf(&jb, "    \"engine_live_all_hits\": %d, \"engine_live_test_pct\": %.2f,\n", ctx_eng_live_all, ctx_eng_live_test_pct)
		fmt.sbprintf(&jb, "    \"app_pause_all_hits\": %d, \"app_pause_test_pct\": %.2f, \"app_pause_test_gain\": %.2f,\n", ctx_app_pause_all, ctx_app_pause_test_pct, ctx_app_pause_gain)
		fmt.sbprintf(&jb, "    \"app_live_all_hits\": %d, \"app_live_test_pct\": %.2f, \"app_live_test_gain\": %.2f,\n", ctx_app_live_all, ctx_app_live_test_pct, ctx_app_live_gain)
		fmt.sbprintf(&jb, "    \"app_pause_matches_engine_pause\": %d,\n", ctx_pause_match)
		fmt.sbprintf(&jb, "    \"app_live_matches_engine_pause\": %d,\n", ctx_live_vs_pause_match)
		fmt.sbprintf(&jb, "    \"app_live_matches_engine_live\": %d\n", ctx_live_vs_live_match)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"long\": {")
		fmt.sbprintf(&jb, "    \"total\": %d,\n", len(long_rows))
		fmt.sbprintf(&jb, "    \"engine_pause_hits\": %d,\n", long_eng_pause_hits)
		fmt.sbprintf(&jb, "    \"engine_live_hits\": %d,\n", long_eng_live_hits)
		fmt.sbprintf(&jb, "    \"app_live_hits\": %d,\n", long_app_live_hits)
		fmt.sbprintf(&jb, "    \"app_live_matches_engine_pause\": %d,\n", long_live_vs_pause_match)
		fmt.sbprintf(&jb, "    \"app_live_matches_engine_live\": %d\n", long_live_vs_live_match)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"english\": {")
		fmt.sbprintf(&jb, "    \"total\": %d, \"want_jp\": %d, \"want_en\": %d,\n", en_summary.total, en_summary.want_jp, en_summary.want_en)
		fmt.sbprintf(&jb, "    \"both_hits\": %d, \"both_pct\": %.2f, \"both_jp_hits\": %d, \"both_en_hits\": %d, \"both_jp_exact\": %d,\n",
			en_summary.both_hits, 100.0 * f64(en_summary.both_hits) / f64(max(en_summary.total, 1)),
			en_summary.both_jp_hits, en_summary.both_en_hits, en_summary.both_jp_exact)
		fmt.sbprintf(&jb, "    \"both_mean_ms\": %.3f, \"both_p50_ms\": %.3f, \"both_p95_ms\": %.3f,\n",
			en_summary.both_mean_ms, en_summary.both_p50_ms, en_summary.both_p95_ms)
		fmt.sbprintf(&jb, "    \"left_only_hits\": %d, \"left_only_pct\": %.2f, \"left_only_jp_hits\": %d, \"left_only_en_hits\": %d,\n",
			en_summary.left_only_hits, 100.0 * f64(en_summary.left_only_hits) / f64(max(en_summary.total, 1)),
			en_summary.left_only_jp_hits, en_summary.left_only_en_hits)
		fmt.sbprintf(&jb, "    \"no_context_stayed_jp\": %d,\n", en_summary.no_ctx_stayed_jp)
		fmt.sbprintf(&jb, "    \"passing_switches\": {{\"both\": %d, \"left_only\": %d, \"no_context\": %d}},\n",
			en_summary.both_passing_en, en_summary.left_only_passing_en, en_summary.no_ctx_passing_en)
		fmt.sbprintf(&jb, "    \"changed_by_a\": {{\"mozc\": %d, \"context\": %d, \"long\": %d, \"typing\": %d, \"wrong_switches_to_english\": %d}}\n",
			en_summary.mozc_changed, en_summary.context_changed, en_summary.long_changed, en_summary.typing_changed, en_summary.wrong_switches_en)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"calm_live\": {")
		fmt.sbprintf(&jb, "    \"pace_ms\": %d, \"pause_ms\": %d,\n", calm_summary.pace_ms, calm_summary.pause_ms)
		fmt.sbprintf(&jb, "    \"typing_rows\": %d, \"long_rows\": %d, \"mozc_rows\": %d, \"total_keys\": %d,\n",
			calm_summary.typing_rows, calm_summary.long_rows, calm_summary.mozc_rows, calm_summary.total_keys)
		fmt.sbprintf(&jb, "    \"set_marked_calls\": %d, \"rewrite_events\": %d, \"rewrites_per_10_keys\": %.3f,\n",
			calm_summary.set_marked_calls, calm_summary.rewrite_events, calm_summary.rewrites_per_10_keys)
		fmt.sbprintf(&jb, "    \"replaced_chars\": %d, \"replaced_per_10_keys\": %.3f,\n",
			calm_summary.replaced_chars, calm_summary.replaced_per_10_keys)
		fmt.sbprintf(&jb, "    \"second_changes\": %d, \"pause_updates\": %d,\n",
			calm_summary.second_changes, calm_summary.pause_updates)
		fmt.sbprintf(&jb, "    \"last_key_to_final_mean_ms\": %.2f, \"last_key_to_final_p50_ms\": %.2f, \"last_key_to_final_p95_ms\": %.2f, \"last_key_to_final_max_ms\": %.2f\n",
			calm_summary.last_key_to_final_mean_ms, calm_summary.last_key_to_final_p50_ms,
			calm_summary.last_key_to_final_p95_ms, calm_summary.last_key_to_final_max_ms)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"app_path_timing\": {")
		fmt.sbprintf(&jb, "    \"keys_measured\": %d, \"key_p50_ms\": %.4f, \"key_p95_ms\": %.4f, \"key_p99_ms\": %.4f,\n", len(app_key_lats), key_p50, key_p95, key_p99)
		fmt.sbprintf(&jb, "    \"live_rows\": %d, \"live_p50_ms\": %.3f, \"live_p95_ms\": %.3f, \"live_p99_ms\": %.3f,\n", len(app_live_lats), live_p50, live_p95, live_p99)
		fmt.sbprintf(&jb, "    \"pause_rows\": %d, \"pause_p50_ms\": %.3f, \"pause_p95_ms\": %.3f, \"pause_p99_ms\": %.3f,\n", len(app_pause_lats), pause_p50, pause_p95, pause_p99)
		fmt.sbprintf(&jb, "    \"generations_delivered\": %d, \"round2_published\": %d\n", app_gens_delivered, app_r2_published)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"app_path_memory\": {")
		fmt.sbprintf(&jb, "    \"steady_phys_footprint_mb\": %.2f, \"peak_phys_footprint_mb\": %.2f, \"steady_rss_mb\": %.2f, \"peak_rss_mb\": %.2f\n",
			f64(app_steady_metrics.phys_footprint_bytes) / f64(DECIMAL_MB_BYTES),
			f64(app_peak_phys) / f64(DECIMAL_MB_BYTES),
			f64(app_steady_metrics.rss_bytes) / f64(DECIMAL_MB_BYTES),
			f64(app_peak_rss) / f64(DECIMAL_MB_BYTES))
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"load\": {")
		fmt.sbprintf(&jb, "    \"load_avg_1m\": %.2f, \"load_avg_5m\": %.2f, \"load_avg_15m\": %.2f\n",
			app_steady_metrics.load_1m, app_steady_metrics.load_5m, app_steady_metrics.load_15m)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintf(&jb, "  \"invariants\": {{\"reading_errors\": %d, \"protected_errors\": %d, \"path_ok_failures\": %d}},\n",
			reading_errors, prot_errors, app_path_ok_fails)
		fmt.sbprintln(&jb, "  \"gates\": {")
		fmt.sbprintf(&jb, "    \"mozc_app_pause_ge_79\": %v,\n", gate_mozc_pause)
		fmt.sbprintf(&jb, "    \"mozc_app_live_ge_79\": %v,\n", gate_mozc_live)
		fmt.sbprintf(&jb, "    \"context_test_app_pause_ge_60_and_gain_15\": %v,\n", gate_ctx_pause)
		fmt.sbprintf(&jb, "    \"context_test_app_live_ge_60_and_gain_15\": %v,\n", gate_ctx_live)
		fmt.sbprintf(&jb, "    \"zero_invariants\": %v,\n", gate_invariants)
		fmt.sbprintf(&jb, "    \"key_p99_le_16ms\": %v,\n", gate_key_p99)
		fmt.sbprintf(&jb, "    \"footprint_le_160mb\": %v,\n", gate_fp)
		fmt.sbprintf(&jb, "    \"english_no_context_all_jp_and_zero_wrong_switches\": %v,\n", gate_english)
		fmt.sbprintf(&jb, "    \"calm_zero_second_changes\": %v,\n", gate_calm_second)
		fmt.sbprintf(&jb, "    \"calm_rewrites_per_10_keys_le_2_5\": %v,\n", gate_calm_rewrites)
		fmt.sbprintf(&jb, "    \"all_passed\": %v\n", all_passed)
		fmt.sbprintln(&jb, "  },")
		fmt.sbprintln(&jb, "  \"differences\": [")
		for d, di in diffs {
			strings.write_string(&jb, "    {\"dataset\": ")
			write_json_escaped_string(&jb, d.dataset)
			strings.write_string(&jb, ", \"mode\": ")
			write_json_escaped_string(&jb, d.mode)
			strings.write_string(&jb, ", \"row_id\": ")
			write_json_escaped_string(&jb, d.row_id)
			strings.write_string(&jb, ", \"reading\": ")
			write_json_escaped_string(&jb, d.reading)
			strings.write_string(&jb, ", \"expected\": ")
			write_json_escaped_string(&jb, d.expected)
			strings.write_string(&jb, ", \"app_surface\": ")
			write_json_escaped_string(&jb, d.app_surface)
			strings.write_string(&jb, ", \"engine_surface\": ")
			write_json_escaped_string(&jb, d.engine_surface)
			fmt.sbprintf(&jb, ", \"app_hit\": %v, \"engine_hit\": %v, \"reason\": ", d.app_hit, d.engine_hit)
			write_json_escaped_string(&jb, d.reason)
			strings.write_string(&jb, "}")
			if di + 1 < len(diffs) { strings.write_string(&jb, ",") }
			strings.write_string(&jb, "\n")
		}
		fmt.sbprintln(&jb, "  ]")
		fmt.sbprintln(&jb, "}")

		_ = os.write_entire_file(out_path, transmute([]u8)strings.to_string(jb))
	}

	fmt.printf("eval:app %s (genmai-90M, real controller+worker vs engine.rank_two_round, load=%.2f/%.2f/%.2f):\n",
		"PASS" if all_passed else "FAIL",
		app_steady_metrics.load_1m, app_steady_metrics.load_5m, app_steady_metrics.load_15m)
	fmt.printf("  mozc (307):    dict=%.2f%% | engine(pause=%.2f%% live=%.2f%%) | app(pause=%.2f%% live=%.2f%%) | match(pause=%d/307 live_vs_pause=%d/307 live_vs_live=%d/307)\n",
		mozc_dict_pct, mozc_eng_pause_pct, mozc_eng_live_pct, mozc_app_pause_pct, mozc_app_live_pct,
		mozc_pause_match, mozc_live_vs_pause_match, mozc_live_vs_live_match)
	fmt.printf("  context (270): dict_test=%.2f%% | engine_test(pause=%.2f%% live=%.2f%%) | app_test(pause=%.2f%% [%+.2f] live=%.2f%% [%+.2f]) | match(pause=%d/270 live_vs_pause=%d/270 live_vs_live=%d/270)\n",
		ctx_dict_test_pct, ctx_eng_pause_test_pct, ctx_eng_live_test_pct,
		ctx_app_pause_test_pct, ctx_app_pause_gain, ctx_app_live_test_pct, ctx_app_live_gain,
		ctx_pause_match, ctx_live_vs_pause_match, ctx_live_vs_live_match)
	fmt.printf("  long (40):     engine(pause=%d/40 live=%d/40) | app(live=%d/40) | match(live_vs_pause=%d/40 live_vs_live=%d/40)\n",
		long_eng_pause_hits, long_eng_live_hits, long_app_live_hits, long_live_vs_pause_match, long_live_vs_live_match)
	fmt.printf("  english (%d):  both=%d/%d (%.2f%%, J=%d/%d exact=%d E=%d/%d, mean=%.2fms) | left_only=%d/%d (%.2f%%, J=%d/%d E=%d/%d) | no_ctx_jp=%d/%d | passing_en(both=%d left=%d none=%d) | changed_by_a(mozc=%d ctx=%d long=%d typing=%d wrong_en=%d)\n",
		en_summary.total, en_summary.both_hits, en_summary.total,
		100.0 * f64(en_summary.both_hits) / f64(max(en_summary.total, 1)),
		en_summary.both_jp_hits, en_summary.want_jp, en_summary.both_jp_exact, en_summary.both_en_hits, en_summary.want_en, en_summary.both_mean_ms,
		en_summary.left_only_hits, en_summary.total,
		100.0 * f64(en_summary.left_only_hits) / f64(max(en_summary.total, 1)),
		en_summary.left_only_jp_hits, en_summary.want_jp, en_summary.left_only_en_hits, en_summary.want_en,
		en_summary.no_ctx_stayed_jp, en_summary.total,
		en_summary.both_passing_en, en_summary.left_only_passing_en, en_summary.no_ctx_passing_en,
		en_summary.mozc_changed, en_summary.context_changed, en_summary.long_changed, en_summary.typing_changed, en_summary.wrong_switches_en)
	fmt.printf("  calm live:     pace=%dms pause=%dms keys=%d set_marked=%d rewrites=%d (%.2f/10keys) replaced=%d (%.2f/10keys) second_changes=%d pause_updates=%d last_key_to_final=(mean=%.1fms p50=%.1fms p95=%.1fms max=%.1fms)\n",
		calm_summary.pace_ms, calm_summary.pause_ms, calm_summary.total_keys, calm_summary.set_marked_calls,
		calm_summary.rewrite_events, calm_summary.rewrites_per_10_keys,
		calm_summary.replaced_chars, calm_summary.replaced_per_10_keys,
		calm_summary.second_changes, calm_summary.pause_updates,
		calm_summary.last_key_to_final_mean_ms, calm_summary.last_key_to_final_p50_ms,
		calm_summary.last_key_to_final_p95_ms, calm_summary.last_key_to_final_max_ms)
	fmt.printf("  app timing:    keys(%d) p50=%.4fms p99=%.4fms | live(%d) p50=%.2fms p95=%.2fms | pause(%d) p50=%.2fms p95=%.2fms | gens=%d r2=%d\n",
		len(app_key_lats), key_p50, key_p99, len(app_live_lats), live_p50, live_p95, len(app_pause_lats), pause_p50, pause_p95,
		app_gens_delivered, app_r2_published)
	fmt.printf("  app memory:    steady=%.2fMB peak=%.2fMB (rss steady=%.2fMB peak=%.2fMB)\n",
		f64(app_steady_metrics.phys_footprint_bytes) / f64(DECIMAL_MB_BYTES),
		f64(app_peak_phys) / f64(DECIMAL_MB_BYTES),
		f64(app_steady_metrics.rss_bytes) / f64(DECIMAL_MB_BYTES),
		f64(app_peak_rss) / f64(DECIMAL_MB_BYTES))
	fmt.printf("  invariants:    reading_err=%d prot_err=%d path_ok_fail=%d | total_diffs=%d\n",
		reading_errors, prot_errors, app_path_ok_fails, len(diffs))
	h_mozc_p, h_mozc_l := fnv1a_init(), fnv1a_init()
	for o in mozc_app_pause { h_mozc_p = fnv1a_feed(h_mozc_p, o.surface) }
	for o in mozc_app_live  { h_mozc_l = fnv1a_feed(h_mozc_l, o.surface) }
	h_ctx_p, h_ctx_l := fnv1a_init(), fnv1a_init()
	for o in ctx_app_pause  { h_ctx_p = fnv1a_feed(h_ctx_p, o.surface) }
	for o in ctx_app_live   { h_ctx_l = fnv1a_feed(h_ctx_l, o.surface) }
	h_long_l := fnv1a_init()
	for o in long_app_live  { h_long_l = fnv1a_feed(h_long_l, o.surface) }
	fmt.printf("  commit hashes: mozc_p=%016x mozc_l=%016x ctx_p=%016x ctx_l=%016x long_l=%016x typing=%016x en_both=%016x en_left=%016x en_none=%016x\n",
		h_mozc_p, h_mozc_l, h_ctx_p, h_ctx_l, h_long_l,
		en_summary.typing_commit_hash, en_summary.both_commit_hash, en_summary.left_commit_hash, en_summary.none_commit_hash)
	for d in diffs {
		fmt.printf("  diff [%s %s %s] reason=%s app=%q(hit=%v) eng=%q(hit=%v) exp=%q\n",
			d.dataset, d.mode, d.row_id, d.reason, d.app_surface, d.app_hit, d.engine_surface, d.engine_hit, d.expected)
	}
	return all_passed
}

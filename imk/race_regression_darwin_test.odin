#+test
package imk

import "base:runtime"
import "core:math/rand"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import "konbu:engine"
import "konbu:model"
import "konbu:worker"

@(private = "file")
Race_Queued_Delivery :: struct {
	res:      ^worker.Result,
	cb:       worker.Result_Proc,
	sink_ctx: rawptr,
}

@(private = "file")
g_race_hq_mu: sync.Mutex
@(private = "file")
g_race_hq: [dynamic]Race_Queued_Delivery
@(private = "file")
g_race_clock_ns: i64 = 10_000_000_000
@(private = "file")
g_race_open_delay_ms: int = 0
@(private = "file")
g_race_prefer_mixed: bool = true

@(private = "file")
race_clock_hook :: proc() -> i64 {
	return g_race_clock_ns
}

@(private = "file")
race_test_handoff :: proc(res: ^worker.Result, cb: worker.Result_Proc, sink_ctx: rawptr) {
	sync.mutex_lock(&g_race_hq_mu)
	append(&g_race_hq, Race_Queued_Delivery{res = res, cb = cb, sink_ctx = sink_ctx})
	sync.mutex_unlock(&g_race_hq_mu)
}

@(private = "file")
race_hq_len :: proc() -> int {
	sync.mutex_lock(&g_race_hq_mu)
	n := len(g_race_hq)
	sync.mutex_unlock(&g_race_hq_mu)
	return n
}

@(private = "file")
race_hq_pop :: proc(idx: int) -> (Race_Queued_Delivery, bool) {
	sync.mutex_lock(&g_race_hq_mu)
	defer sync.mutex_unlock(&g_race_hq_mu)
	if idx < 0 || idx >= len(g_race_hq) do return {}, false
	item := g_race_hq[idx]
	ordered_remove(&g_race_hq, idx)
	return item, true
}

@(private = "file")
race_hq_destroy :: proc() {
	sync.mutex_lock(&g_race_hq_mu)
	for it in g_race_hq {
		worker.free_result(it.res)
	}
	clear(&g_race_hq)
	delete(g_race_hq)
	g_race_hq = {}
	sync.mutex_unlock(&g_race_hq_mu)
}

@(private = "file")
race_hq_clear :: proc() {
	sync.mutex_lock(&g_race_hq_mu)
	for it in g_race_hq {
		worker.free_result(it.res)
	}
	clear(&g_race_hq)
	sync.mutex_unlock(&g_race_hq_mu)
}

@(private = "file")
race_wait_worker_idle :: proc(st: ^Session_Table, max_ms: int) {
	w := session_table_worker(st)
	if w == nil do return
	dl := time.tick_add(time.tick_now(), time.Duration(max_ms) * time.Millisecond)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		sn := worker.snapshot(w)
		if sn.waiting == 0 && sn.running == 0 do return
		time.sleep(200 * time.Microsecond)
	}
}

@(private = "file")
race_mock_open :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	_ = dir; _ = allocator
	sync.mutex_lock(&g_race_hq_mu)
	d := g_race_open_delay_ms
	sync.mutex_unlock(&g_race_hq_mu)
	if d > 0 do time.sleep(time.Duration(d) * time.Millisecond)
	return model.Handle(&g_race_hq_mu), .None
}

@(private = "file")
race_mock_close :: proc(h: model.Handle) {
	_ = h
}

@(private = "file")
race_mock_info :: proc(h: model.Handle) -> model.Info {
	_ = h
	return model.Info{name = "race-mock", backend = "mock", max_tokens = 256, rank_deadline_ms = 5000}
}

@(private = "file")
race_mock_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	_ = h; _ = cancel
	sync.mutex_lock(&g_race_hq_mu)
	pm := g_race_prefer_mixed
	sync.mutex_unlock(&g_race_hq_mu)
	if r.self_lm_only {
		out[0] = model.Score{log_prob = -10.0, kkc_log_prob = 0, has_kkc_log_prob = true}
		for i in 1 ..< len(r.candidates) {
			out[i] = model.Score{log_prob = -4.0 - f32(i) * 0.1 if pm else -15.0, kkc_log_prob = 0, has_kkc_log_prob = true}
		}
		return .Done
	}
	for i in 0 ..< len(r.candidates) {
		out[i] = model.Score{log_prob = -5.0 - f32(i) * 0.5, kkc_log_prob = -5.0 - f32(i) * 0.5, has_kkc_log_prob = true, diverge_at = -1}
	}
	return .Done
}

@(private = "file")
race_mock_generate :: proc(h: model.Handle, r: model.Generate_Request, cancel: ^u32, out: []model.Generated_Candidate, allocator: runtime.Allocator) -> (int, model.Status) {
	_ = h; _ = r; _ = cancel
	if len(out) > 0 {
		s, err := strings.clone("s゛を測る", allocator)
		if err != .None do return 0, .Done
		out[0] = model.Generated_Candidate{surface = s, log_prob = -0.05, exact_canonical_kkc = false}
		return 1, .Done
	}
	return 0, .Done
}

@(private = "file")
race_mock_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		open             = race_mock_open,
		close            = race_mock_close,
		info             = race_mock_info,
		score            = race_mock_score,
		generate         = race_mock_generate,
		rank_deadline_ms = 5000,
	}
}

@(private = "file")
build_race_test_dict :: proc() -> Test_Mock_Dict {
	extra_entries := [?]Test_Dict_Entry{
		{"そせな", "蘇せな", 3, 3, 3800},
		{"おんど", "温度", 3, 3, 1800},
		{"おん", "音", 3, 3, 2200},
		{"ど", "度", 3, 3, 2200},
		{"を", "を", 5, 5, 800},
		{"はかる", "測る", 3, 3, 1800},
		{"の", "の", 5, 5, 800},
		{"これ", "これ", 3, 3, 1500},
		{"は", "は", 5, 5, 800},
		{"で", "で", 5, 5, 800},
		{"かいせき", "解析", 3, 3, 1800},
		{"する", "する", 3, 3, 1500},
		{"てがみ", "手紙", 3, 3, 1800},
		{"かく", "書く", 3, 3, 1800},
	}
	extra_romaji := [?]Test_Romaji_Rule{
		{"ko", "こ", ""}, {"re", "れ", ""}, {"ha", "は", ""}, {"ho", "ほ", ""},
		{"no", "の", ""}, {"wo", "を", ""}, {"ka", "か", ""}, {"ru", "る", ""},
		{"do", "ど", ""}, {"to", "と", ""}, {"te", "て", ""}, {"de", "で", ""},
		{"ki", "き", ""}, {"se", "せ", ""}, {"su", "す", ""}, {"ku", "く", ""},
		{"ga", "が", ""}, {"mi", "み", ""}, {"o", "お", ""}, {"i", "い", ""},
		{"u", "う", ""}, {"e", "え", ""}, {"a", "あ", ""}, {"nn", "ん", ""},
	}
	return build_test_mock_dict(extra_entries[:], extra_romaji[:])
}

// Probe 1 regression: stale Round 1 and Round 2 results arriving when `entry.active_ticket == 0`
// or with mismatched `entry.active_round` must be ignored with zero state mutation.
@(test)
test_race_stale_round1_and_round2_rejected_when_active_ticket_zero :: proc(t: ^testing.T) {
	md := build_race_test_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_race_open_delay_ms = 0
	g_race_prefer_mixed = true
	defer race_hq_destroy()

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_race_clock_ns = 10_000_000_000
	st.now_mono_ns = race_clock_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = race_mock_adapter(), dir = "race-r1", rank_deadline_ms = 5000},
		initial_model_name = "race-r1",
		handoff            = race_test_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)

	controller_set_mode(ctl, INPUT_MODE_KANA)
	// Type "cpu" (c=0x08, p=0x23, u=0x20 on US keyboard -> そせな in JIS Kana).
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("c", 0x08, 0)))
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("p", 0x23, 0)))
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("u", 0x20, 0)))
	race_wait_worker_idle(st, 200)

	// Capture queued Round 1 result for the current generation.
	saved: Race_Queued_Delivery
	has_saved := false
	for race_hq_len() > 0 {
		it, _ := race_hq_pop(0)
		if it.res.meta.gen == entry.sess.comp.gen && it.res.meta.round == 1 {
			if has_saved do worker.free_result(saved.res)
			saved = it
			has_saved = true
		} else {
			worker.free_result(it.res)
		}
	}
	if !testing.expect(t, has_saved) do return

	// Case A: active_ticket cleared to 0 -> late Round 1 MUST be ignored (zero state mutation).
	entry.active_ticket = 0
	entry.active_round = 0
	applied_before := st.model_results_applied
	ignored_before := st.model_results_ignored
	refined_before := entry.sess.comp.refined
	saved.cb(saved.res, saved.sink_ctx)

	testing.expect_value(t, entry.sess.comp.refined, refined_before)
	testing.expect_value(t, st.model_results_applied, applied_before)
	testing.expect_value(t, st.model_results_ignored, ignored_before + 1)
	inv_ok, inv_err := session_entry_check_invariant(entry)
	testing.expect(t, inv_ok)
	testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)

	// Case B: direct synthetic Round 2 with active_ticket == 0 MUST also be ignored.
	r2_res := worker.Result{
		ticket   = 999,
		delivery = .Scores,
		status   = .Scores,
		meta     = worker.Job_Meta{
			session_id = u64(id),
			gen        = entry.sess.comp.gen,
			round      = 2,
		},
	}
	ignored_before = st.model_results_ignored
	model_host_on_result(&r2_res, rawptr(st))
	testing.expect_value(t, st.model_results_ignored, ignored_before + 1)
	testing.expect_value(t, entry.sess.comp.refined, refined_before)

	// Case C: synthetic Round 2 arriving while active_round == 1 (even with matching ticket) MUST be ignored.
	entry.active_ticket = 999
	entry.active_round = 1
	ignored_before = st.model_results_ignored
	model_host_on_result(&r2_res, rawptr(st))
	testing.expect_value(t, st.model_results_ignored, ignored_before + 1)
	entry.active_ticket = 0
	entry.active_round = 0

	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
}

// Probe 3a regression (Requirement 5b): if IMK invokes `inputControllerWillClose` mid-word without
// a preceding `commitComposition:`/`deactivateServer:`, Konbu MUST commit the open composition and
// clear `markedRange` so a successor controller never overwrites the typed prefix (which previously
// lost `cpuのおん` and committed only `s゛を測る`).
@(test)
test_race_will_close_mid_word_commits_without_losing_prefix :: proc(t: ^testing.T) {
	md := build_race_test_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	// JIS Kana keycodes for "cpuのおんどをはかる" (12 keys: c p u k 6 y s [ ) f t .).
	cpu_keys := [?]struct{ ch: string, kc: u16, flags: NS.UInteger }{
		{"c", 0x08, 0}, {"p", 0x23, 0}, {"u", 0x20, 0},
		{"k", 0x28, 0}, {"6", 0x16, 0}, {"y", 0x10, 0},
		{"s", 0x01, 0}, {"[", 0x21, 0}, {")", 0x1D, NSEVENT_MOD_SHIFT},
		{"f", 0x03, 0}, {"t", 0x11, 0}, {".", 0x2F, 0},
	}

	for ctrl2_starts_kana in ([2]bool{true, false}) {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl1 := create_controller_for_test()
		if !testing.expect(t, ctrl1 != nil) do return
		id1 := controller_session_id(ctrl1)
		testing.expect(t, session_set_client_override(st, id1, &c))
		controller_activate(ctrl1)
		controller_set_mode(ctrl1, INPUT_MODE_KANA)

		// Type first 6 keys ("cpuのおん" -> "そせなのおん").
		for ki in 0 ..< 6 {
			k := cpu_keys[ki]
			testing.expect(t, controller_send_key_event(ctrl1, make_raw_char_event(k.ch, k.kc, k.flags)))
		}
		testing.expect(t, fc.has_marked)

		// Close ctrl1 abruptly without commitComposition: / deactivateServer:.
		controller_will_close(ctrl1)
		release_controller(ctrl1)

		// Fix guarantee: markedRange MUST be cleared and the first 6 keys MUST be committed into fc.
		testing.expect(t, !fc.has_marked)
		prefix_committed := strings.clone(fake_client_text(&fc))
		defer delete(prefix_committed)
		testing.expect(t, len(prefix_committed) > 0)

		// Successor controller starts on the same client.
		ctrl2 := create_controller_for_test()
		if !testing.expect(t, ctrl2 != nil) do return
		id2 := controller_session_id(ctrl2)
		testing.expect(t, session_set_client_override(st, id2, &c))
		controller_activate(ctrl2)
		if ctrl2_starts_kana {
			controller_set_mode(ctrl2, INPUT_MODE_KANA)
		}

		// Type key 6 ('s' = 'と').
		k6 := cpu_keys[6]
		testing.expect(t, controller_send_key_event(ctrl2, make_raw_char_event(k6.ch, k6.kc, k6.flags)))
		if !ctrl2_starts_kana {
			// Mode switches to Kana right before '゛' (reproducing the exact `s゛` sequence).
			controller_set_mode(ctrl2, INPUT_MODE_KANA)
		}
		for ki in 7 ..< len(cpu_keys) {
			k := cpu_keys[ki]
			testing.expect(t, controller_send_key_event(ctrl2, make_raw_char_event(k.ch, k.kc, k.flags)))
		}
		testing.expect(t, send_key(ctrl2, engine.Key{kind = .Enter}))

		final_text := fake_client_text(&fc)
		testing.expect(t, strings.has_prefix(final_text, prefix_committed))
		testing.expect(t, len(final_text) > len(prefix_committed))
		testing.expect(t, final_text != "s゛を測る")

		_ = session_set_client_override(st, id2, nil)
		controller_will_close(ctrl2)
		release_controller(ctrl2)
	}

	// Also verify `imp_will_close` flushes an unconfirmed staged commit (`pending_insert > 0`)
	// when composition has already returned to `.Empty` with `pending_len == 0`.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctrl := create_controller_for_test()
		if !testing.expect(t, ctrl != nil) do return
		id := controller_session_id(ctrl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctrl)
		controller_set_mode(ctrl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_ascii_string(ctrl, "a"))
		fc.config.throw_on_insert_count = 1
		testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
		entry, ok := session_table_lookup(st, id)
		testing.expect(t, ok)
		testing.expect(t, entry.sess.comp.mode == .Empty && entry.sess.kana_state.pending_len == 0 && entry.sess.comp.pending_insert > 0)
		testing.expect(t, fc.has_marked)

		controller_will_close(ctrl)
		release_controller(ctrl)

		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あ")
	}
}

// Requirement 5a check: switching Romaji -> Kana mid-word commits active composition cleanly
// and loses zero keys.
@(test)
test_race_mode_switch_mid_word_preserves_all_keys :: proc(t: ^testing.T) {
	md := build_race_test_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)

	controller_activate(ctl)
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)

	// Type "tegami" in Romaji, switch to Kana mid-word without pressing Enter, then type "をかく" (Kana).
	testing.expect(t, send_ascii_string(ctl, "tegami"))
	testing.expect(t, fc.has_marked)
	controller_set_mode(ctl, INPUT_MODE_KANA)
	testing.expect(t, !fc.has_marked)
	committed_before := strings.clone(fake_client_text(&fc))
	defer delete(committed_before)
	testing.expect(t, len(committed_before) > 0)

	// Type を (')', 0x1D Shift), か ('t', 0x11), く ('h', 0x04), Enter.
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(")", 0x1D, NSEVENT_MOD_SHIFT)))
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("t", 0x11, 0)))
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("h", 0x04, 0)))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

	final_text := fake_client_text(&fc)
	testing.expect(t, strings.has_prefix(final_text, committed_before))
	testing.expect(t, len(final_text) > len(committed_before))
}

// Seeded async schedule regression: drives real KonbuInputController + engine + worker with
// custom handoff delivering Round 1, MIXED_ROUND, ENGLISH_ROUND, and pause timers early, late,
// out of order, dropped, after newer keys, after commit, and while loading across Kana & Romaji
// sentences, checking `session_entry_check_invariant` after every step and at commit.
@(test)
test_race_seeded_async_schedules_kana_romaji_and_loading :: proc(t: ^testing.T) {
	md := build_race_test_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_race_open_delay_ms = 25 // Exercise typing while model is still loading on schedule 0!
	g_race_prefer_mixed = true
	defer {
		g_race_open_delay_ms = 0
		race_hq_destroy()
	}

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_race_clock_ns = 10_000_000_000
	st.now_mono_ns = race_clock_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = race_mock_adapter(), dir = "race-sched", rank_deadline_ms = 5000},
		initial_model_name = "race-sched",
		handoff            = race_test_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return

	kana_cpu := [?]struct{ ch: string, kc: u16, flags: NS.UInteger }{
		{"c", 0x08, 0}, {"p", 0x23, 0}, {"u", 0x20, 0},
		{"k", 0x28, 0}, {"6", 0x16, 0}, {"y", 0x10, 0},
		{"s", 0x01, 0}, {"[", 0x21, 0}, {")", 0x1D, NSEVENT_MOD_SHIFT},
		{"f", 0x03, 0}, {"t", 0x11, 0}, {".", 0x2F, 0},
	}
	romaji_sents := [?]string{
		"korehapython",
		"korehatecp",
		"cpunoondowohakaru",
		"pythondekaisekisuru",
	}

	rng_st := rand.create(0x20270101_0000cafe)
	rng := rand.default_random_generator(&rng_st)

	// 40 deterministic schedules covering loading race (trial 0), Kana, Romaji, Backspace, Resize,
	// Space/Escape, calm timers, out-of-order / late / dropped / post-commit deliveries.
	for trial in 0 ..< 40 {
		if trial == 1 {
			// Ensure model finishes loading after trial 0 exercised the while-loading window.
			g_race_open_delay_ms = 0
			_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
			testing.expect(t, wok)
		}
		is_kana := (trial % 2) == 0
		g_race_prefer_mixed = (trial % 3) != 2

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		controller_deactivate(ctl)
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_KANA if is_kana else INPUT_MODE_JAPANESE)
		g_race_clock_ns = 10_000_000_000

		n_keys := len(kana_cpu) if is_kana else len(romaji_sents[(trial / 2) % len(romaji_sents)])
		rsent := romaji_sents[(trial / 2) % len(romaji_sents)]
		for ki in 0 ..< n_keys {
			if is_kana {
				k := kana_cpu[ki]
				testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(k.ch, k.kc, k.flags)))
			} else {
				ch := rune(rsent[ki])
				testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
			}
			inv_ok, inv_err := session_entry_check_invariant(entry)
			testing.expect(t, inv_ok)
			testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)

			op := int(rand.int_max(10, rng))
			switch op {
			case 0, 1:
				// Advance past calm pause (130 ms) and deliver a random queued result (early/late/OOO).
				g_race_clock_ns += 130_000_000
				session_calm_timer_poll(st)
				race_wait_worker_idle(st, 5)
				if race_hq_len() > 0 {
					it, _ := race_hq_pop(int(rand.int_max(race_hq_len(), rng)))
					it.cb(it.res, it.sink_ctx)
				}
			case 2:
				// Advance past fallback timer (85 ms) without pause.
				g_race_clock_ns += 85_000_000
				session_calm_timer_poll(st)
			case 3:
				// Drop a queued model result.
				if race_hq_len() > 0 {
					it, _ := race_hq_pop(0)
					worker.free_result(it.res)
				}
			case 4:
				// Backspace mid-word.
				_ = send_key(ctl, engine.Key{kind = .Backspace})
			case 5:
				// Shift+Left resize mid-word.
				_ = send_key(ctl, engine.Key{kind = .Left, mods = {.Shift}})
			case 6:
				// Space -> deliver queued -> Escape.
				_ = send_key(ctl, engine.Key{kind = .Space})
				if race_hq_len() > 0 {
					it, _ := race_hq_pop(0)
					it.cb(it.res, it.sink_ctx)
				}
				_ = send_key(ctl, engine.Key{kind = .Escape})
			}

			inv_ok, inv_err = session_entry_check_invariant(entry)
			testing.expect(t, inv_ok)
			testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)
		}

		// Commit via Enter, then deliver any remaining post-commit stale model answers.
		_ = send_key(ctl, engine.Key{kind = .Enter})
		inv_ok, inv_err := session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)
		testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)
		committed_after_enter := strings.clone(fake_client_text(&fc))
		for race_hq_len() > 0 {
			it, _ := race_hq_pop(0)
			it.cb(it.res, it.sink_ctx)
		}
		// Post-commit answers must never mutate committed text or dirty empty session state.
		testing.expect_value(t, fake_client_text(&fc), committed_after_enter)
		delete(committed_after_enter)
		inv_ok, inv_err = session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)
		testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)

		_ = session_set_client_override(st, id, nil)
		fake_client_destroy(&fc)
		race_hq_clear()
	}
}

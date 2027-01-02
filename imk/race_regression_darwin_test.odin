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
import "konbu:panel"
import "konbu:settings"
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
		{"かいせきご", "予測語テスト", 3, 3, 1600},
		{"てがみよ", "予測語テスト", 3, 3, 1600},
		{"おんどけい", "予測語テスト", 3, 3, 1600},
		{"そせなよ", "予測語テスト", 3, 3, 1600},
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
			testing.expectf(t, inv_ok, "trial=%d ki=%d after char: kind=%v eng=%v", trial, ki, inv_err.kind, inv_err.engine_err)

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

// Extended seeded schedule search covering instant user-dictionary predictions:
// Interleaves early, late, stale, out-of-order, and dropped Round 1 +
// MIXED_ROUND + ENGLISH_ROUND results with keys, Backspace, Escape, Return, Space, Tab,
// mode switches, focus loss, secure input, and closing sessions on both safe and fallback
// clients. Asserts `session_entry_check_invariant` at every step and proves no unaccepted
// prediction ("予測語テスト") is ever committed by Return, focus loss, mode switch, secure
// input, or closing a session.
@(test)
test_race_seeded_async_schedules_with_predictions :: proc(t: ^testing.T) {
	md := build_race_test_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_race_open_delay_ms = 0
	g_race_prefer_mixed = true
	defer race_hq_destroy()

	@(static) pred_race_secure: bool
	pred_race_secure = false
	sec_hook :: proc() -> bool { return pred_race_secure }

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_race_clock_ns = 10_000_000_000
	st.now_mono_ns = race_clock_hook
	st.is_secure_input = sec_hook

	// Inject invented user-dictionary entries (never reads the real user dictionary of this Mac).
	ud_entries := [?]engine.User_Dict_Input_Entry{
		{"かいせき", "予測語テスト"},
		{"てがみ", "予測語テスト"},
		{"おんど", "予測語テスト"},
		{"そせな", "予測語テスト"},
	}
	testing.expect(t, session_table_set_user_dict_entries(st, ud_entries[:]))

	// Exercise the unanswered-client timeout before worker delivery and randomized edits.
	saw_timeout_dismiss := false
	display_modes := [?]Predict_Display_Mode{.Inline, .Panel}
	for display_mode in display_modes {
		fc: Fake_Client
		if !testing.expect(t, fake_client_init(&fc, "前置。", Fake_Client_Config{
			bundle_id          = "com.apple.Terminal",
			no_document_access = true,
		})) {
			return
		}
		defer fake_client_destroy(&fc)
		// A zero-width caret falls back to the unattended panel.
		fc.first_rect = Rect{x = 100, y = 200, w = 10 if display_mode == .Inline else 0, h = 20}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		defer { controller_will_close(ctl); release_controller(ctl) }
		id := controller_session_id(ctl)
		if !testing.expect(t, session_set_client_override(st, id, &c)) do return
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, found := session_table_lookup(st, id)
		if !testing.expect(t, found) do return

		testing.expect(t, send_ascii_string(ctl, "kaiseki"))
		session_calm_timer_poll(st)
		if !testing.expect(t, entry.sess.predict.visible) do return
		testing.expect_value(t, entry.predict_display, display_mode)
		deadline := g_race_clock_ns + PREDICT_UNANSWERED_TIMEOUT_MS * 1_000_000
		testing.expect_value(t, entry.predict_dismiss_deadline_ns, deadline)
		g_race_clock_ns = deadline - 1
		session_calm_timer_poll(st)
		testing.expect(t, entry.sess.predict.visible)
		if display_mode == .Panel {
			testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
			testing.expect_value(t, st.panel_owner, entry.id)
			testing.expect(t, panel.is_open(&st.cand_panel))
		} else {
			testing.expect_value(t, st.inline_predict_owner, entry.id)
		}
		g_race_clock_ns = deadline
		session_calm_timer_poll(st)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect(t, !panel.is_open(&st.cand_panel))
		testing.expect(t, st.inline_predict_owner != entry.id)
		testing.expect(t, !strings.contains(fake_client_text(&fc), "予測語テスト"))
		saw_timeout_dismiss = !entry.sess.predict.visible
	}

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = race_mock_adapter(), dir = "race-pred", rank_deadline_ms = 5000},
		initial_model_name = "race-pred",
		handoff            = race_test_handoff,
		use_context        = true,
	}))

	// Trigger worker ready once.
	warm_ctl := create_controller_for_test()
	if !testing.expect(t, warm_ctl != nil) do return
	controller_activate(warm_ctl)
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)
	controller_will_close(warm_ctl)
	release_controller(warm_ctl)

	romaji_words := [?]string{
		"kaiseki",
		"tegami",
		"korehakaiseki",
		"ondowohakaru",
	}
	kana_keys := [?]struct{ ch: string, kc: u16, flags: NS.UInteger }{
		{"c", 0x08, 0}, {"p", 0x23, 0}, {"u", 0x20, 0},
		{"k", 0x28, 0}, {"6", 0x16, 0}, {"y", 0x10, 0},
		{"s", 0x01, 0}, {"[", 0x21, 0},
	}

	rng_st := rand.create(0x20270101_0000beef)
	rng := rand.default_random_generator(&rng_st)

	saw_visible_pred := false
	saw_accepted_pred := false
	saw_click_outside := false
	saw_click_inside := false
	saw_passed_tab := false

	for trial in 0 ..< 80 {
		pred_race_secure = false
		is_kana := (trial % 3) == 0
		no_doc_client := (trial % 5) == 0
		no_rect_client := (trial % 13) == 0
		classic_start := (trial % 7) == 0
		g_race_prefer_mixed = (trial % 2) == 0

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前置。", Fake_Client_Config{
			bundle_id           = "com.apple.Terminal" if (no_doc_client || no_rect_client) else "com.apple.TextEdit",
			no_document_access  = no_doc_client || no_rect_client,
			throw_on_first_rect = no_rect_client,
		}))
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_KANA if is_kana else INPUT_MODE_JAPANESE)
		entry, eok := session_table_lookup(st, id)
		if !testing.expect(t, eok) do return
		if classic_start && entry.sess.comp.live {
			session_toggle_live(st, id, &c)
		}
		g_race_clock_ns = 10_000_000_000

		took_prediction := false
		rsent := romaji_words[trial % len(romaji_words)]
		n_keys := len(kana_keys) if is_kana else len(rsent)

		for ki in 0 ..< n_keys {
			if is_kana {
				k := kana_keys[ki]
				_ = controller_send_key_event(ctl, make_raw_char_event(k.ch, k.kc, k.flags))
			} else {
				ch := rune(rsent[ki])
				_ = send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)})
			}
			inv_ok, inv_err := session_entry_check_invariant(entry)
			testing.expectf(t, inv_ok, "trial=%d ki=%d after char: kind=%v eng=%v", trial, ki, inv_err.kind, inv_err.engine_err)

			op := int(rand.int_max(14, rng))
			switch op {
			case 0, 1, 2:
				// Calm pause + deliver queued worker results (Round 1 / mixed / English) alongside instant predictions.
				race_wait_worker_idle(st, 5)
				for race_hq_len() > 0 {
					it, _ := race_hq_pop(int(rand.int_max(race_hq_len(), rng)))
					it.cb(it.res, it.sink_ctx)
				}
				g_race_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
				session_calm_timer_poll(st)
				race_wait_worker_idle(st, 10)
				for race_hq_len() > 0 {
					it, _ := race_hq_pop(int(rand.int_max(race_hq_len(), rng)))
					it.cb(it.res, it.sink_ctx)
				}
				if no_rect_client {
					testing.expect(t, !entry.sess.predict.visible)
					testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
				}
				if entry.sess.predict.visible {
					saw_visible_pred = true
					testing.expect(t, entry.predict_display != .None)
					// Marked text must NEVER contain the unaccepted prediction!
					testing.expect(t, !strings.contains(host_marked_text(&fc), "予測語テスト"))
				}
			case 3:
				// Late/stale delivery after extra key or drop.
				if race_hq_len() > 0 {
					it, _ := race_hq_pop(0)
					worker.free_result(it.res)
				}
			case 4:
				// Backspace while prediction may be visible.
				_ = send_key(ctl, engine.Key{kind = .Backspace})
				testing.expect(t, !entry.sess.predict.visible)
			case 5:
				// Escape while prediction may be visible.
				_ = send_key(ctl, engine.Key{kind = .Escape})
				testing.expect(t, !entry.sess.predict.visible)
			case 6:
				// Space -> Escape (verifying predictions never leak after Choose).
				_ = send_key(ctl, engine.Key{kind = .Space})
				testing.expect(t, !entry.sess.predict.visible)
				_ = send_key(ctl, engine.Key{kind = .Escape})
			case 8:
				// Toggle live/classic conversion while prediction may be visible.
				session_toggle_live(st, id, &c)
				testing.expect(t, !entry.sess.predict.visible)
				testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
			case 9:
				// Control+Backspace while composing must dismiss prediction cleanly and preserve invariants.
				_ = send_key(ctl, engine.Key{kind = .Backspace, mods = {.Control}})
				testing.expect(t, !entry.sess.predict.visible)
				testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
			case 11:
				// Pause so prediction window opens, then click inside marked text -> watch timer dismisses it!
				if !no_doc_client && !no_rect_client {
					race_wait_worker_idle(st, 50)
					for race_hq_len() > 0 {
						it, _ := race_hq_pop(0)
						it.cb(it.res, it.sink_ctx)
					}
					g_race_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
					session_calm_timer_poll(st)
					for _ in 0 ..< 4 {
						dl_q := time.tick_add(time.tick_now(), 100 * time.Millisecond)
						for entry.active_ticket != 0 && race_hq_len() == 0 && time.tick_diff(time.tick_now(), dl_q) > 0 {
							time.sleep(200 * time.Microsecond)
						}
						race_wait_worker_idle(st, 100)
						if race_hq_len() == 0 do break
						for race_hq_len() > 0 {
							it, _ := race_hq_pop(0)
							it.cb(it.res, it.sink_ctx)
						}
					}
					if fc.has_marked && entry.sess.predict.visible {
						saw_visible_pred = true
						fake_client_click_inside(&fc, fc.marked_start_u16)
						// On-demand verification on Tab detects selection change, dismisses prediction,
						// commits typed text, and passes Tab through without accepting "予測語テスト".
						testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
						testing.expect(t, !entry.sess.predict.visible)
						testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
						testing.expect_value(t, st.panel_mode, Panel_Mode.None)
						saw_click_inside = true
					}
				}
			case 12, 13:
				// Pause on a no_document_access client -> prediction opens, then vanishes after bounded timeout!
				if no_doc_client && !no_rect_client {
					race_wait_worker_idle(st, 50)
					for race_hq_len() > 0 {
						it, _ := race_hq_pop(0)
						it.cb(it.res, it.sink_ctx)
					}
					g_race_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
					session_calm_timer_poll(st)
					for _ in 0 ..< 4 {
						dl_q := time.tick_add(time.tick_now(), 100 * time.Millisecond)
						for entry.active_ticket != 0 && race_hq_len() == 0 && time.tick_diff(time.tick_now(), dl_q) > 0 {
							time.sleep(200 * time.Microsecond)
						}
						race_wait_worker_idle(st, 100)
						if race_hq_len() == 0 do break
						for race_hq_len() > 0 {
							it, _ := race_hq_pop(0)
							it.cb(it.res, it.sink_ctx)
						}
					}
					if entry.sess.predict.visible {
						saw_visible_pred = true
						g_race_clock_ns += (PREDICT_UNANSWERED_TIMEOUT_MS + 100) * 1_000_000
						session_calm_timer_poll(st)
						testing.expect(t, !entry.sess.predict.visible)
						testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
						testing.expect_value(t, st.panel_mode, Panel_Mode.None)
						saw_timeout_dismiss = saw_timeout_dismiss || !entry.sess.predict.visible
					}
				}
			case 7, 10:
				if (trial % 3) == 0 && op == 7 && !entry.sess.predict.visible {
					// Tab while no prediction is visible commits open composition first, then passes Tab
					// to the real fake client (so typed text is preserved before "\t", NEVER replaced!).
					testing.expect(t, !entry.sess.predict.visible)
					unmarked_len := len(fake_client_text(&fc)) - len(host_marked_text(&fc))
					had_mark_before := fc.has_marked && len(host_marked_text(&fc)) > 0
					testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
					testing.expect(t, !fc.has_marked)
					testing.expect(t, fake_client_apply_passed_key(&fc, "\t"))
					if had_mark_before {
						// Committed text (non-empty) + "\t" must follow the pre-existing unmarked prefix!
						testing.expect(t, len(fake_client_text(&fc)) > unmarked_len + 1)
						testing.expect(t, strings.has_suffix(fake_client_text(&fc), "\t"))
						saw_passed_tab = true
					}
					break
				}
				// Drain any in-flight Round 1 before calm pause, then advance past calm pause
				// and pump worker rounds deterministically.
				race_wait_worker_idle(st, 50)
				for race_hq_len() > 0 {
					it, _ := race_hq_pop(0)
					it.cb(it.res, it.sink_ctx)
				}
				g_race_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
				session_calm_timer_poll(st)
				for _ in 0 ..< 4 {
					dl_q := time.tick_add(time.tick_now(), 100 * time.Millisecond)
					for entry.active_ticket != 0 && race_hq_len() == 0 && time.tick_diff(time.tick_now(), dl_q) > 0 {
						time.sleep(200 * time.Microsecond)
					}
					race_wait_worker_idle(st, 100)
					if race_hq_len() == 0 do break
					for race_hq_len() > 0 {
						it, _ := race_hq_pop(0)
						it.cb(it.res, it.sink_ctx)
					}
				}
				if entry.sess.predict.visible {
					saw_visible_pred = true
					testing.expect(t, entry.predict_display != .None)
					testing.expect(t, !strings.contains(host_marked_text(&fc), "予測語テスト"))
					if (trial % 4) == 0 {
						// Shift+Tab must NEVER accept predictions; commits open composition and passes through.
						testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, NSEVENT_MOD_SHIFT)))
						testing.expect(t, !entry.sess.predict.visible)
						testing.expect(t, !fc.has_marked)
					} else {
						handled := controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0))
						testing.expect(t, handled)
						if handled {
							took_prediction = true
							saw_accepted_pred = true
						}
					}
				}
			}

			inv_ok, inv_err = session_entry_check_invariant(entry)
			testing.expect(t, inv_ok)
			testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)
		}

		// Trigger pause right before termination event so prediction window is frequently open at termination!
		race_wait_worker_idle(st, 50)
		for race_hq_len() > 0 {
			it, _ := race_hq_pop(0)
			it.cb(it.res, it.sink_ctx)
		}
		g_race_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		for _ in 0 ..< 4 {
			race_wait_worker_idle(st, 100)
			if race_hq_len() == 0 do break
			for race_hq_len() > 0 {
				it, _ := race_hq_pop(0)
				it.cb(it.res, it.sink_ctx)
			}
		}
		if entry.sess.predict.visible {
			saw_visible_pred = true
			testing.expect(t, entry.predict_display == .Inline || entry.predict_display == .Panel)
			testing.expect(t, !strings.contains(host_marked_text(&fc), "予測語テスト"))
		}

		// Terminate composition via one of 6 non-acceptance events (Return, focus loss, mode switch,
		// secure input, abrupt session close, or real click-outside keeping marked text + commitComposition):
		// NEVER may unaccepted "予測語テスト" be committed or left in the document!
		end_mode := trial % 6
		switch end_mode {
		case 0: // Return
			_ = send_key(ctl, engine.Key{kind = .Enter})
		case 1: // Focus loss
			controller_deactivate(ctl)
		case 2: // Mode switch
			controller_set_mode(ctl, INPUT_MODE_ROMAN if !is_kana else INPUT_MODE_JAPANESE)
		case 3: // Secure input
			pred_race_secure = true
			_ = controller_send_key_event(ctl, make_raw_char_event("a", settings.VK_A, 0))
		case 4: // Abrupt session close (inputControllerWillClose)
			controller_will_close(ctl)
		case 5: // Click outside: keeps marked text as plain document text, moves cursor to 1, calls commitComposition:
			pre_doc := strings.clone(fake_client_text(&fc))
			was_verified := entry.mark_range_verified
			race_click_commit :: proc(ctx: rawptr) { controller_commit(ctx) }
			fake_client_click_outside(&fc, 1, race_click_commit, ctl)
			// When this client reported the right markedRange during this composition,
			// commitComposition: drops cleanly without duplicating at cursor 1; otherwise it
			// commits as in 0.1.4 (preventing text loss on clients with broken markedRange).
			if was_verified {
				testing.expect_value(t, fake_client_text(&fc), pre_doc)
				saw_click_outside = true
			}
			delete(pre_doc)
		}

		if !took_prediction {
			testing.expect(t, !strings.contains(fake_client_text(&fc), "予測語テスト"))
		}
		testing.expect(t, !fc.has_marked)

		// Deliver any leftover post-termination stale results; committed text must stay untouched.
		saved_text := strings.clone(fake_client_text(&fc))
		for race_hq_len() > 0 {
			it, _ := race_hq_pop(0)
			it.cb(it.res, it.sink_ctx)
		}
		testing.expect_value(t, fake_client_text(&fc), saved_text)
		delete(saved_text)

		if end_mode != 4 {
			inv_ok, inv_err := session_entry_check_invariant(entry)
			testing.expectf(t, inv_ok, "trial=%d post-end: kind=%v eng=%v", trial, inv_err.kind, inv_err.engine_err)
			_ = session_set_client_override(st, id, nil)
			controller_will_close(ctl)
		}
		release_controller(ctl)
		fake_client_destroy(&fc)
		race_hq_clear()
	}

	testing.expect(t, saw_visible_pred)
	testing.expect(t, saw_accepted_pred)
	testing.expect(t, saw_click_outside)
	testing.expect(t, saw_click_inside)
	testing.expect(t, saw_timeout_dismiss)
	testing.expect(t, saw_passed_tab)
}

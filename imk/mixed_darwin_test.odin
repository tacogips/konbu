#+test
#+build darwin
package imk

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "konbu:engine"
import "konbu:model"
import "konbu:worker"

// Controlled mock model for MIXED_ROUND controller/worker/calm-pause integration tests.
@(private = "file")
Mixed_Mock_State :: struct {
	mu:                 sync.Mutex,
	mixed_score_calls:  int,
	prefer_jp_override: bool, // when true, pure JP beats mixed by +1.0 (> 0.5 revert threshold)
	prefer_jp_small:    bool, // when true, pure JP beats mixed by +0.3 (<= 0.5 stay threshold)
	prefer_particle:    bool, // when true, prefers `threadと...` over `threads...`
	prefer_chopsticks:  bool, // when true, prefers `箸` over `橋` in mixed sentences
	last_saw_eos:       bool,
	last_self_lm_only:  bool,
	last_kkc_reading:   [128]u8,
	last_kkc_read_len:  int,
}

@(private = "file")
g_mixed_mock: Mixed_Mock_State

@(private = "file")
mixed_mock_open :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	_ = dir; _ = allocator
	return model.Handle(&g_mixed_mock), .None
}

@(private = "file")
mixed_mock_close :: proc(h: model.Handle) {
	_ = h
}

@(private = "file")
mixed_mock_info :: proc(h: model.Handle) -> model.Info {
	_ = h
	return model.Info{name = "mixed-mock", backend = "mock", max_tokens = 256, rank_deadline_ms = 200}
}

@(private = "file")
mixed_mock_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	_ = h; _ = cancel
	st := &g_mixed_mock
	sync.mutex_lock(&st.mu)
	pref_jp := st.prefer_jp_override
	pref_jp_sm := st.prefer_jp_small
	pref_part := st.prefer_particle
	pref_chop := st.prefer_chopsticks
	if r.self_lm_only {
		st.mixed_score_calls += 1
		st.last_self_lm_only = true
		st.last_saw_eos = len(r.candidates) > 0 && strings.has_suffix(r.candidates[0], "。")
	} else {
		n := min(len(r.reading), len(st.last_kkc_reading))
		copy(st.last_kkc_reading[:n], transmute([]u8)r.reading[:n])
		st.last_kkc_read_len = n
	}
	sync.mutex_unlock(&st.mu)

	if !r.self_lm_only {
		// Standard Round 1 Japanese ranking: keep candidate 0 on top.
		for i in 0 ..< len(r.candidates) {
			out[i] = model.Score{
				log_prob         = -5.0 - f32(i),
				kkc_log_prob     = -5.0 - f32(i),
				has_kkc_log_prob = true,
			}
		}
		return .Done
	}

	// Self-LM-only MIXED_ROUND scoring:
	out[0] = model.Score{log_prob = -10.0, kkc_log_prob = 0, has_kkc_log_prob = true}
	for i in 1 ..< len(r.candidates) {
		c := r.candidates[i]
		lp := f32(-14.0)
		if pref_jp {
			lp = -11.0 // JP beats mixed by +1.0 (> 0.5)
		} else if pref_jp_sm {
			lp = -10.3 // JP beats mixed by +0.3 (<= 0.5 hysteresis -> stays!)
		} else if strings.contains(c, "橋server") || strings.contains(c, "橋python") || strings.contains(c, "router") {
			lp = -7.0 // mixed beats JP by +3.0 (> 0.5)
		} else if pref_chop && strings.contains(c, "serverの箸") {
			lp = -5.5 // strongly prefer `serverの箸` over `serverの橋` (-7.0)
		} else if pref_chop && strings.contains(c, "serverの") {
			lp = -6.5 // prefer `serverの...` over particle-swallowed `serverk...` (-7.0)
		} else if strings.contains(c, "server") && !strings.has_prefix(c, "hashi") {
			lp = -7.0 // mixed beats JP by +3.0 (> 0.5)
		} else if strings.contains(c, "threadと") {
			lp = -6.8 if pref_part else -7.5
		} else if strings.contains(c, "threads") {
			lp = -7.5 if pref_part else -6.8
		}
		out[i] = model.Score{log_prob = lp, kkc_log_prob = 0, has_kkc_log_prob = true}
	}
	return .Done
}

@(private = "file")
mixed_mock_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		open  = mixed_mock_open,
		close = mixed_mock_close,
		info  = mixed_mock_info,
		score = mixed_mock_score,
	}
}

@(private = "file")
send_mixed_kana_str :: proc(st: ^Session_Table, id: Session_ID, c: ^Client, text: string) -> bool {
	kana_key :: proc(r: rune) -> engine.Key {
		switch r {
		case 'こ': return engine.Key{kind = .Char, r = 'こ', latin = 'b', jis_kana = true}
		case 'れ': return engine.Key{kind = .Char, r = 'れ', latin = ';', jis_kana = true}
		case 'は': return engine.Key{kind = .Char, r = 'は', latin = 'f', jis_kana = true}
		case 'を': return engine.Key{kind = .Char, r = 'を', latin = ')', jis_kana = true}
		case 'に': return engine.Key{kind = .Char, r = 'に', latin = 'i', jis_kana = true}
		case 'の': return engine.Key{kind = .Char, r = 'の', latin = 'k', jis_kana = true}
		case 'と': return engine.Key{kind = .Char, r = 'と', latin = 's', jis_kana = true}
		case 'も': return engine.Key{kind = .Char, r = 'も', latin = 'm', jis_kana = true}
		case 'て': return engine.Key{kind = .Char, r = 'て', latin = 'w', jis_kana = true}
		case 'す': return engine.Key{kind = .Char, r = 'す', latin = 'r', jis_kana = true}
		case 'い': return engine.Key{kind = .Char, r = 'い', latin = 'e', jis_kana = true}
		case 'し': return engine.Key{kind = .Char, r = 'し', latin = 'd', jis_kana = true}
		case 'き': return engine.Key{kind = .Char, r = 'き', latin = 'g', jis_kana = true}
		case 'み': return engine.Key{kind = .Char, r = 'み', latin = 'n', jis_kana = true}
		case 'る': return engine.Key{kind = .Char, r = 'る', latin = '.', jis_kana = true}
		case 'a': return engine.Key{kind = .Char, r = 'ち', latin = 'a', jis_kana = true}
		case 'd': return engine.Key{kind = .Char, r = 'し', latin = 'd', jis_kana = true}
		case 'e': return engine.Key{kind = .Char, r = 'い', latin = 'e', jis_kana = true}
		case 'h': return engine.Key{kind = .Char, r = 'く', latin = 'h', jis_kana = true}
		case 'o': return engine.Key{kind = .Char, r = 'ら', latin = 'o', jis_kana = true}
		case 'r': return engine.Key{kind = .Char, r = 'す', latin = 'r', jis_kana = true}
		case 's': return engine.Key{kind = .Char, r = 'と', latin = 's', jis_kana = true}
		case 't': return engine.Key{kind = .Char, r = 'か', latin = 't', jis_kana = true}
		case 'u': return engine.Key{kind = .Char, r = 'な', latin = 'u', jis_kana = true}
		case 'v': return engine.Key{kind = .Char, r = 'ひ', latin = 'v', jis_kana = true}
		case '゛': return engine.Key{kind = .Char, r = '゛', latin = '[', jis_kana = true}
		}
		return engine.Key{kind = .Char, r = r, latin = u8(r), jis_kana = true}
	}
	for r in text {
		if r == 'で' {
			if !session_handle_key(st, id, c, kana_key('て')) do return false
			if !session_handle_key(st, id, c, kana_key('゛')) do return false
		} else {
			if !session_handle_key(st, id, c, kana_key(r)) do return false
		}
	}
	return true
}

@(test)
test_mixed_imk_pause_persistence_revert_redecide_and_skip_gate :: proc(t: ^testing.T) {
	md, init_eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer test_mock_dict_destroy(&md)
	eng, aerr := new(engine.Engine)
	if !testing.expect(t, aerr == .None && eng != nil) do return
	defer free(eng)
	eng^ = init_eng
	defer engine.destroy(eng)

	g_mixed_mock = {}

	if !testing.expect(t, runtime_init(eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true)) {
		return
	}
	defer runtime_destroy()

	st := runtime_table()
	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = mixed_mock_adapter(), dir = "mixed-mock", rank_deadline_ms = 200},
		initial_model_name = "mixed-mock",
		use_context        = true,
		context_range      = model.default_context_range(),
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
	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	controller_set_mode(ctl, INPUT_MODE_KANA)

	// 1. Calm pause fires at most ONE self_lm_only MIXED_ROUND request with EOS `。`,
	//    decides `server`, and persists across further typing unless JP beats it by > 0.5!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		testing.expect(t, send_mixed_kana_str(st, id, &c, "はしserver"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		// Before pause: zero MIXED_ROUND requests fired (calm display, no mid-word flicker!).
		testing.expect_value(t, entry.mixed_requested_count, u64(0))

		session_fire_pause_now(st, id)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, entry.mixed_requested_count, u64(1))
		testing.expect(t, g_mixed_mock.last_self_lm_only)
		testing.expect(t, g_mixed_mock.last_saw_eos)
		testing.expect(t, strings.contains(host_marked_text(&fc), "server"))
		testing.expect_value(t, entry.sess.decided_mixed_count, 1)

		// Type more (`は`): decided span stays while JP only beats it by 0.3 (<= 0.5 hysteresis)!
		sync.mutex_lock(&g_mixed_mock.mu)
		g_mixed_mock.prefer_jp_small = true
		sync.mutex_unlock(&g_mixed_mock.mu)

		testing.expect(t, send_mixed_kana_str(st, id, &c, "は"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		session_fire_pause_now(st, id)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, strings.contains(host_marked_text(&fc), "server"))
		testing.expect_value(t, entry.sess.decided_mixed_count, 1)

		// Now model strongly prefers JP by +1.0 (> 0.5): typing more (`し`) reverts cleanly to JP!
		sync.mutex_lock(&g_mixed_mock.mu)
		g_mixed_mock.prefer_jp_small = false
		g_mixed_mock.prefer_jp_override = true
		sync.mutex_unlock(&g_mixed_mock.mu)

		testing.expect(t, send_mixed_kana_str(st, id, &c, "し"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		session_fire_pause_now(st, id)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, !strings.contains(host_marked_text(&fc), "server"))
		testing.expect_value(t, entry.sess.decided_mixed_count, 0)

		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		sync.mutex_lock(&g_mixed_mock.mu)
		g_mixed_mock.prefer_jp_override = false
		sync.mutex_unlock(&g_mixed_mock.mu)
	}

	// 2. Skip gate spares pure Japanese (`はしはし`) with zero MIXED_ROUND model requests!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		req_before := entry.mixed_requested_count
		skip_before := entry.mixed_skipped_count
		testing.expect(t, send_mixed_kana_str(st, id, &c, "はしはし"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		session_fire_pause_now(st, id)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, entry.mixed_requested_count, req_before)
		testing.expect(t, entry.mixed_skipped_count > skip_before)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	}

	// 3. Re-deciding `threads` -> `threadと` when more is typed + place-2 alternate on Space (Point 4)!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		sync.mutex_lock(&g_mixed_mock.mu)
		g_mixed_mock.prefer_particle = false // first pause: `threads` wins
		sync.mutex_unlock(&g_mixed_mock.mu)

		testing.expect(t, send_mixed_kana_str(st, id, &c, "threadと"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		session_fire_pause_now(st, id)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "threads")

		// Press Space: place 2 (index 1) MUST be `threadと`!
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		cands, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect(t, len(cands) >= 2 && cands[0].surface == "threads" && cands[1].surface == "threadと")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// Now type more (`はし`) and model prefers `threadと...`: re-decides from `threads` to `threadと`!
		sync.mutex_lock(&g_mixed_mock.mu)
		g_mixed_mock.prefer_particle = true
		sync.mutex_unlock(&g_mixed_mock.mu)

		testing.expect(t, send_mixed_kana_str(st, id, &c, "はし"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		session_fire_pause_now(st, id)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, strings.has_prefix(host_marked_text(&fc), "threadと"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	}

	// 4. Preempting in-flight MIXED_ROUND clears entry.has_mixed_pending (no stale heap leak),
	//    word_selection handles mixed_span_preview, and request_word_scores skips multi-segment spans.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		sync.mutex_lock(&g_mixed_mock.mu)
		g_mixed_mock.prefer_particle = false
		sync.mutex_unlock(&g_mixed_mock.mu)

		testing.expect(t, send_mixed_kana_str(st, id, &c, "はしserver"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		// Trigger pause -> publishes MIXED_ROUND, then immediately send another key to preempt it!
		session_fire_pause_now(st, id)
		testing.expect(t, send_mixed_kana_str(st, id, &c, "は"))
		// Immediately after preempting keystroke, mixed_pending_set MUST be cleared (no stale leak).
		testing.expect(t, !entry.has_mixed_pending)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))

		// Verify word_selection returns {0, total} when mixed_span_preview is active.
		entry.sess.comp.mode = .Choose
		entry.sess.mixed_span_preview = true
		sel := word_selection(&entry.sess, 12)
		testing.expect_value(t, sel.location, u64(0))
		testing.expect_value(t, sel.length, u64(12))
		entry.sess.mixed_span_preview = false
		entry.sess.comp.mode = .Edit

		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	}

	// 5. Romaji calm live mode:
	//    (a) Backspace erasing a pending byte on a decided mixed sub-span (`pre_calm.shown_english == false`)
	//        immediately refreshes `entry.calm` so `host_marked_text` drops stale Latin and matches Enter.
	//    (b) Continuing to type `wo` after a decided trailing-pending Romaji span (`python`) keeps
	//        `host_marked_text` synced cleanly (`...pythonw` -> `...pythonを`) without `ん` corruption.
	wait_entry_tickets :: proc(entry: ^Session_Entry, timeout: time.Duration) -> bool {
		dl := time.tick_add(time.tick_now(), timeout)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			if entry.active_ticket == 0 && !entry.has_mixed_pending {
				return true
			}
			pump_main_runloop(0.005)
		}
		return false
	}

	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		for ch in string("hashihashiserver") {
			testing.expect(t, session_handle_key(st, id, &c, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
		}
		testing.expect(t, wait_entry_tickets(entry, 2 * time.Second))
		session_fire_pause_now(st, id)
		testing.expect(t, wait_entry_tickets(entry, 2 * time.Second))
		testing.expect(t, !entry.calm.shown_english)
		testing.expect_value(t, entry.sess.decided_mixed_count, 1)
		testing.expect(t, strings.contains(host_marked_text(&fc), "server"))

		// Press Backspace to erase pending `'r'`: stale Latin MUST vanish from `host_marked_text`
		// immediately and agree with what Enter commits!
		testing.expect(t, session_handle_key(st, id, &c, engine.Key{kind = .Backspace}))
		testing.expect_value(t, entry.sess.decided_mixed_count, 0)
		marked_after_bs, mcl_err := strings.clone(host_marked_text(&fc))
		testing.expect_value(t, mcl_err, runtime.Allocator_Error.None)
		defer delete(marked_after_bs)
		testing.expect(t, !strings.contains(marked_after_bs, "serve"))

		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), marked_after_bs)
		testing.expect(t, wait_entry_tickets(entry, 2 * time.Second))
		pump_main_runloop(0.05)
	}
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		for ch in string("hashihashipython") {
			testing.expect(t, session_handle_key(st, id, &c, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
		}
		testing.expect(t, wait_entry_tickets(entry, 2 * time.Second))
		session_fire_pause_now(st, id)
		testing.expect(t, wait_entry_tickets(entry, 2 * time.Second))
		testing.expect(t, !entry.calm.shown_english)
		testing.expect_value(t, entry.sess.decided_mixed_count, 1)
		testing.expect(t, strings.contains(host_marked_text(&fc), "python"))

		// Continue typing `ha` (`は`): display stays clean (`pythonh` -> `pythonは`, no `ん`),
		// and a later `k` + Backspace leaves `python` intact.
		testing.expect(t, session_handle_key(st, id, &c, engine.Key{kind = .Char, r = 'h', latin = 'h'}))
		testing.expect(t, strings.contains(host_marked_text(&fc), "pythonh"))
		testing.expect(t, !strings.contains(host_marked_text(&fc), "ん"))
		testing.expect(t, session_handle_key(st, id, &c, engine.Key{kind = .Char, r = 'a', latin = 'a'}))
		testing.expect(t, strings.contains(host_marked_text(&fc), "pythonは"))

		testing.expect(t, session_handle_key(st, id, &c, engine.Key{kind = .Char, r = 'k', latin = 'k'}))
		testing.expect(t, session_handle_key(st, id, &c, engine.Key{kind = .Backspace}))
		testing.expect_value(t, entry.sess.decided_mixed_count, 1)
		testing.expect(t, strings.contains(host_marked_text(&fc), "pythonは"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect(t, wait_entry_tickets(entry, 2 * time.Second))
		pump_main_runloop(0.05)
	}

	// 6. Part A regression: Pass D scores Japanese homophones next to a mixed Latin span in
	//    the same single MIXED_ROUND pass (`箸` over dict top-1 `橋`), and once a mixed span
	//    is decided, subsequent Round-1 KKC requests receive the substituted reading (`server...`).
	controller_set_mode(ctl, INPUT_MODE_KANA)
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		sync.mutex_lock(&g_mixed_mock.mu)
		g_mixed_mock.prefer_chopsticks = true
		g_mixed_mock.last_kkc_read_len = 0
		sync.mutex_unlock(&g_mixed_mock.mu)
		defer {
			sync.mutex_lock(&g_mixed_mock.mu)
			g_mixed_mock.prefer_chopsticks = false
			sync.mutex_unlock(&g_mixed_mock.mu)
		}

		// Pause after `serverの` so `server` is decided first, then type `はし`.
		testing.expect(t, send_mixed_kana_str(st, id, &c, "serverの"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		session_fire_pause_now(st, id)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, entry.sess.decided_mixed_count, 1)

		testing.expect(t, send_mixed_kana_str(st, id, &c, "はし"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))

		// Round-1 KKC request after `server` was decided MUST substitute `server` in `r.reading`.
		sync.mutex_lock(&g_mixed_mock.mu)
		kkc_rd := string(g_mixed_mock.last_kkc_reading[:g_mixed_mock.last_kkc_read_len])
		sync.mutex_unlock(&g_mixed_mock.mu)
		testing.expectf(t, strings.has_prefix(kkc_rd, "server"), "expected substituted KKC reading starting with server, got %q", kkc_rd)

		session_fire_pause_now(st, id)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "serverの箸")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "serverの箸")
	}
}

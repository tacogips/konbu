#+test
#+build darwin
package imk

import "base:runtime"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import "core:time"
import "konbu:core/compose"
import "konbu:engine"
import "konbu:model"
import "konbu:panel"
import "konbu:settings"
import "konbu:worker"

// Dedicated IMK tests for Word Prediction (candidate window only) and passed-key commit safety:
// - Predictions appear exclusively in the one-line candidate window (`Panel_Mode.Predict`)
//   beside the text with `Tab` as its hint. Marked text NEVER contains anything not typed.
// - Measured rules hold: k >= 2 complete kana (Kana & Romaji), certainty >= 0.60, zero
//   requests while keys arrive, at most one request per calm pause.
// - Prediction vanishes on every interrupting event (typing, Backspace, Escape, Return, Space,
//   focus loss, mode switch, commitComposition, session close, secure input, passthrough key,
//   toggle live, predict=false), on client selection or marked-range change, and after a
//   bounded time without the client answering.
// - Every key passed on while a composition is open first commits what is shown (as a Command
//   chord does), then goes to the client; idle, candidate-list, range-check, and notice
//   meanings are preserved with zero text loss.

@(private = "file")
Predict_Test_Model :: struct {
	mu:            sync.Mutex,
	prefer_surf:   string,
	high_cert:     bool,
	attach_ending: string,
	lm_calls:      int,
}

@(private = "file")
g_ptm: Predict_Test_Model
@(private = "file")
g_pred_clock_ns: i64 = 20_000_000_000
@(private = "file")
g_pred_secure: bool = false

@(private = "file")
pred_clock_hook :: proc() -> i64 {
	return g_pred_clock_ns
}

@(private = "file")
pred_secure_hook :: proc() -> bool {
	return g_pred_secure
}

@(private = "file")
ptm_open :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	_ = dir; _ = allocator
	return model.Handle(&g_ptm), .None
}

@(private = "file")
ptm_close :: proc(h: model.Handle) { _ = h }

@(private = "file")
ptm_info :: proc(h: model.Handle) -> model.Info {
	_ = h
	return model.Info{name = "predict-mock", backend = "mock", max_tokens = 256, rank_deadline_ms = 5000}
}

@(private = "file")
ptm_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	_ = h; _ = cancel
	for i in 0 ..< len(r.candidates) {
		out[i] = model.Score{log_prob = -4.0 - f32(i) * 0.5, kkc_log_prob = -4.0 - f32(i) * 0.5, has_kkc_log_prob = true, diverge_at = -1}
	}
	return .Done
}

@(private = "file")
ptm_score_lm :: proc(h: model.Handle, r: model.LM_Request, cancel: ^u32, out: []model.LM_Score) -> model.Status {
	_ = h; _ = cancel
	sync.mutex_lock(&g_ptm.mu)
	pref := g_ptm.prefer_surf
	high := g_ptm.high_cert
	g_ptm.lm_calls += 1
	sync.mutex_unlock(&g_ptm.mu)
	for cand, i in r.candidates {
		lp := f32(-6.5)
		if high && len(pref) > 0 && cand == pref {
			lp = -0.2
		} else if !high {
			lp = -5.0
		}
		out[i] = model.LM_Score{
			cand_log_prob  = lp,
			right_log_prob = 0,
			token_count    = 2,
		}
	}
	return .Done
}

@(private = "file")
ptm_continue_lm :: proc(
	h: model.Handle,
	r: model.Continue_Request,
	cancel: ^u32,
	out: ^model.Continue_Result,
	allocator: runtime.Allocator,
) -> model.Status {
	_ = h; _ = r; _ = cancel
	sync.mutex_lock(&g_ptm.mu)
	ending := g_ptm.attach_ending
	sync.mutex_unlock(&g_ptm.mu)
	out^ = {}
	if len(ending) == 0 {
		return .Done
	}
	ct := model.Continue_Token{log_prob = -0.05, len = u8(min(len(ending), len(model.Continue_Token{}.piece)))}
	copy(ct.piece[:ct.len], transmute([]u8)ending[:ct.len])
	out.tokens[0] = ct
	out.token_count = 1
	out.text, _ = strings.clone(ending, allocator)
	return .Done
}

@(private = "file")
ptm_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name             = "predict-mock",
		rank_deadline_ms = 5000,
		open             = ptm_open,
		close            = ptm_close,
		info             = ptm_info,
		score            = ptm_score,
		score_lm         = ptm_score_lm,
		continue_lm      = ptm_continue_lm,
	}
}

@(private = "file")
pred_sync_handoff :: proc(res: ^worker.Result, cb: worker.Result_Proc, sink_ctx: rawptr) {
	// Deliver via main dispatch so worker thread never touches main-thread Session_Table directly.
	worker.dispatch_to_main_queue(res, cb, sink_ctx)
}

@(private = "file")
build_predict_imk_dict :: proc() -> Test_Mock_Dict {
	entries := [?]Test_Dict_Entry{
		{"か", "蚊", 3, 3, 1800},
		{"かい", "貝", 3, 3, 2100},
		{"かい", "会", 3, 3, 2150},
		{"かいぎ", "会議", 3, 3, 1700},
		{"かいしゃ", "会社", 3, 3, 1750},
		{"かいせき", "解析", 3, 3, 1850},
		{"かいとう", "回答", 3, 3, 1900},
		{"かいぜん", "改善", 3, 3, 1950},
		{"かいはつ", "開発", 3, 3, 1980},
		{"にほん", "日本", 3, 3, 1600},
		{"にほん", "二本", 3, 3, 1680},
		{"にほんご", "日本語", 3, 3, 1650},
		{"でんしゃ", "電車", 3, 3, 1500},
		{"わたし", "私", 3, 3, 1500},
		{"は", "は", 5, 5, 800},
	}
	rom2 := [?]Test_Romaji_Rule{
		{"ka", "か", ""}, {"i", "い", ""}, {"gi", "ぎ", ""}, {"si", "し", ""}, {"sha", "しゃ", ""},
		{"ni", "に", ""}, {"ho", "ほ", ""}, {"nn", "ん", ""}, {"n", "ん", ""}, {"go", "ご", ""},
		{"de", "で", ""}, {"wa", "わ", ""}, {"ta", "た", ""}, {"ha", "は", ""}, {"a", "あ", ""},
	}
	return build_test_mock_dict(entries[:], rom2[:])
}

@(private = "file")
wait_predict_idle_and_pump :: proc(st: ^Session_Table, max_ms := 250) {
	w := session_table_worker(st)
	dl := time.tick_add(time.tick_now(), time.Duration(max_ms) * time.Millisecond)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		pump_main_runloop(0.002)
		if w == nil {
			return
		}
		sn := worker.snapshot(w)
		if sn.waiting == 0 && sn.running == 0 {
			pump_main_runloop(0.005)
			return
		}
		time.sleep(1 * time.Millisecond)
	}
	pump_main_runloop(0.01)
}

@(private = "file")
fire_pause_and_deliver :: proc(st: ^Session_Table) {
	// Wait for Round 1 to finish first if running, then advance past calm pause (130 ms) and drain PREDICT_ROUND.
	wait_predict_idle_and_pump(st)
	g_pred_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
	session_calm_timer_poll(st)
	wait_predict_idle_and_pump(st)
}

@(private = "file")
send_event_to_real_fake_client :: proc(ctl: rawptr, fc: ^Fake_Client, ev: rawptr, insert_text_if_passed := "") -> bool {
	handled := controller_send_key_event(ctl, ev)
	if !handled && len(insert_text_if_passed) > 0 {
		_ = fake_client_apply_passed_key(fc, insert_text_if_passed)
	}
	return handled
}

@(private = "file")
real_fake_commit_cb :: proc(ctx: rawptr) {
	controller_commit(ctx)
}

// Point 1: k >= 2 complete-kana gate (Kana & Romaji), no request while keys arrive,
// one request per calm pause, candidate-window-only display with Tab hint, marked text
// NEVER contains unaccepted predictions, and threshold 0.60 suppression.
@(test)
test_predict_k2_gate_kana_and_romaji_calm_pause_and_window_only :: proc(t: ^testing.T) {
	md := build_predict_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_ptm = Predict_Test_Model{prefer_surf = "日本語", high_cert = true, attach_ending = ""}
	g_pred_clock_ns = 20_000_000_000
	g_pred_secure = false

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pred_clock_hook
	st.is_secure_input = pred_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = ptm_adapter(), dir = "pred-k2", rank_deadline_ms = 5000},
		initial_model_name = "pred-k2",
		handoff            = pred_sync_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		wait_predict_idle_and_pump(st)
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
	fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
	c := fake_client_table(&fc)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)

	// 1. Romaji 1 complete kana ("ni") + pending consonant ("h"): still only 1 complete kana -> NO prediction!
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	testing.expect(t, send_ascii_string(ctl, "nih"))
	testing.expect_value(t, entry.sess.comp.reading, u16(1))
	testing.expect_value(t, st.predict_requests_published, u64(0))
	fire_pause_and_deliver(st)
	testing.expect_value(t, st.predict_requests_published, u64(0))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)

	// 2. Complete second kana ('o' -> "にほ", 2 complete kana): while keys arrive, ZERO prediction request!
	testing.expect(t, send_ascii_string(ctl, "o"))
	testing.expect_value(t, entry.sess.comp.reading, u16(2))
	testing.expect_value(t, st.predict_requests_published, u64(0))
	testing.expect(t, !entry.sess.predict.visible)

	// Advance to "にほん" ("nn"): still ZERO prediction request while keys arrive!
	testing.expect(t, send_ascii_string(ctl, "nn"))
	testing.expect_value(t, entry.sess.comp.reading, u16(3))
	testing.expect_value(t, st.predict_requests_published, u64(0))

	// Calm pause fires ONCE -> 1 prediction request -> 1-line candidate window with "日本語",
	// while marked text stays strictly "日本" (NEVER contains "日本語")!
	fire_pause_and_deliver(st)
	testing.expect_value(t, st.predict_requests_published, u64(1))
	testing.expect(t, entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)
	testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
	testing.expect_value(t, panel.row_count(&st.cand_panel), 1)
	testing.expect_value(t, host_marked_text(&fc), "日本")
	testing.expect_value(t, fake_client_text(&fc), "日本")
	testing.expect_value(t, fc.sel_start_u16, u32(2))
	testing.expect_value(t, fc.sel_len_u16, u32(0))
	inv_ok, inv_err := session_entry_check_invariant(entry)
	testing.expect(t, inv_ok)
	testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)

	// Polling again at same generation must NOT publish a second request or redraw marked text;
	// client answers unchanged marked/selected range so window stays open.
	marks_at_rest := fc.set_marked_calls
	g_pred_clock_ns += 500_000_000
	session_calm_timer_poll(st)
	wait_predict_idle_and_pump(st)
	testing.expect_value(t, st.predict_requests_published, u64(1))
	testing.expect_value(t, fc.set_marked_calls, marks_at_rest)
	testing.expect(t, entry.sess.predict.visible)

	// Clear via Escape -> Escape.
	_ = send_key(ctl, engine.Key{kind = .Escape})
	_ = send_key(ctl, engine.Key{kind = .Escape})

	// 3. Kana mode: 1 kana ('か' = key 't' 0x11) -> NO prediction; 2 kana ('かい' = 't' + 'e' 0x0E) -> prediction panel!
	g_ptm.prefer_surf = "会議"
	controller_set_mode(ctl, INPUT_MODE_KANA)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("t", settings.VK_T, 0))) // か
	fire_pause_and_deliver(st)
	testing.expect_value(t, st.predict_requests_published, u64(1))
	testing.expect(t, !entry.sess.predict.visible)

	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("e", settings.VK_E, 0))) // い -> かい
	fire_pause_and_deliver(st)
	testing.expect_value(t, st.predict_requests_published, u64(2))
	testing.expect(t, entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)
	testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
	testing.expect_value(t, host_marked_text(&fc), "貝") // marked text NEVER has "会議"!

	// 4. Low certainty (< 0.60): must NOT show prediction window!
	_ = send_key(ctl, engine.Key{kind = .Escape})
	_ = send_key(ctl, engine.Key{kind = .Escape})
	g_ptm.high_cert = false
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	testing.expect(t, send_ascii_string(ctl, "kai"))
	fire_pause_and_deliver(st)
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	testing.expect_value(t, host_marked_text(&fc), "貝")
}

// Point 1 & 2: Tab accepts visible prediction (with attached particle/ending), Tab without a
// visible prediction commits what is shown then passes Tab to client, Shift+Tab never accepts
// predictions (commits & passes through), and custom take_prediction chords work.
@(test)
test_predict_tab_accept_custom_chord_shift_tab_and_non_prediction_tab :: proc(t: ^testing.T) {
	md := build_predict_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_ptm = Predict_Test_Model{prefer_surf = "日本語", high_cert = true, attach_ending = "を"}
	g_pred_clock_ns = 20_000_000_000
	g_pred_secure = false

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pred_clock_hook
	st.is_secure_input = pred_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = ptm_adapter(), dir = "pred-tab", rank_deadline_ms = 5000},
		initial_model_name = "pred-tab",
		handoff            = pred_sync_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		wait_predict_idle_and_pump(st)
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
	fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
	c := fake_client_table(&fc)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)

	controller_set_mode(ctl, INPUT_MODE_JAPANESE)

	// 1. Idle: Tab passes through unchanged (false) -> client inserts "\t".
	testing.expect(t, !send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t"))
	testing.expect_value(t, fake_client_text(&fc), "\t")

	// 2. Composing before calm pause (no prediction visible): Tab commits "日本" first, then passes Tab -> "\t日本\t"!
	testing.expect(t, send_ascii_string(ctl, "nihonn"))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect(t, !send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t"))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "\t日本\t")

	// 3. After calm pause (prediction "日本語を" visible in window, marked text strictly "日本"):
	//    Shift+Tab is NEVER used -> dismisses window, commits "日本", and passes Shift+Tab through!
	testing.expect(t, send_ascii_string(ctl, "nihonn"))
	fire_pause_and_deliver(st)
	testing.expect(t, entry.sess.predict.visible)
	testing.expect_value(t, host_marked_text(&fc), "日本")
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, NSEVENT_MOD_SHIFT)))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "\t日本\t日本")

	// 4. Fresh word + calm pause -> plain Tab accepts and commits "日本語を"!
	testing.expect(t, send_ascii_string(ctl, "nihonn"))
	fire_pause_and_deliver(st)
	testing.expect(t, entry.sess.predict.visible)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
	testing.expect_value(t, fake_client_text(&fc), "\t日本\t日本日本語を")
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	testing.expect_value(t, st.predict_accepted_count, u64(1))
	// Base word "日本語" (without attached particle "を") is recorded in count-only learning!
	testing.expect_value(t, engine.predict_learning_word_count(&st.predict_learning, "にほんご", "日本語"), u32(1))
	inv_ok, inv_err := session_entry_check_invariant(entry)
	testing.expect(t, inv_ok)
	testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)

	// 5. Custom configured chord (ctrl+tab) works while plain Tab commits typed text + passes through.
	km := settings.default_keys()
	km[.Take_Prediction] = settings.Key_Binding{
		chords = {0 = {keycode = settings.VK_TAB, mods = {.Control}}},
		count  = 1,
	}
	st.keys = km
	entry.active_keys = km
	g_ptm.attach_ending = ""
	testing.expect(t, send_ascii_string(ctl, "nihonn"))
	fire_pause_and_deliver(st)
	testing.expect(t, entry.sess.predict.visible)
	// Plain Tab is no longer bound -> dismisses window, commits "日本", passes Tab -> client inserts "\t"!
	testing.expect(t, !send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t"))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, fake_client_text(&fc), "\t日本\t日本日本語を日本\t")
	// Re-type and accept via Ctrl+Tab.
	testing.expect(t, send_ascii_string(ctl, "nihonn"))
	fire_pause_and_deliver(st)
	testing.expect(t, entry.sess.predict.visible)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, NSEVENT_MOD_CONTROL)))
	testing.expect_value(t, fake_client_text(&fc), "\t日本\t日本日本語を日本\t日本語")
	testing.expect_value(t, st.predict_accepted_count, u64(2))
}

// Point 1 placement failure & no-document-access clients:
// When overlay placement fails, panel stays closed, predict.visible stays false, and Tab
// commits typed text + passes through (never committing an invisible prediction).
@(test)
test_predict_window_placement_and_no_doc_access :: proc(t: ^testing.T) {
	md := build_predict_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_ptm = Predict_Test_Model{prefer_surf = "日本語", high_cert = true, attach_ending = ""}
	g_pred_clock_ns = 20_000_000_000
	g_pred_secure = false

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pred_clock_hook
	st.is_secure_input = pred_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = ptm_adapter(), dir = "pred-place", rank_deadline_ms = 5000},
		initial_model_name = "pred-place",
		handoff            = pred_sync_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		wait_predict_idle_and_pump(st)
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	// Case A: Client with no document access (Terminal) still shows 1-line candidate window when
	// first_rect succeeds, never touches marked text, and Tab accepts "日本語".
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id          = "com.apple.Terminal",
			no_document_access = true,
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)

		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
		testing.expect_value(t, host_marked_text(&fc), "日本")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
		testing.expect_value(t, fake_client_text(&fc), "日本語")
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	}

	// Case B: Client with throw_on_first_rect -> overlay placement fails -> panel stays closed,
	// predict.visible stays false, and Tab commits "日本" + passes "\t" (NEVER commits "日本語").
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id           = "com.apple.Terminal",
			no_document_access  = true,
			throw_on_first_rect = true,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		testing.expect(t, st.panel_show_override == nil)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)

		testing.expect(t, !panel.is_open(&st.cand_panel))
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect_value(t, st.panel_owner, Session_ID(0))
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
		testing.expect(t, !entry.sess.predict.visible)
		inv_ok, inv_err := session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)
		testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)

		testing.expect(t, !send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t"))
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "日本\t")
	}
}

// Point 1 dismissal guards: Return, typing on, Backspace, Escape, focus loss, mode switch,
// commitComposition, click outside, session close, secure input, and passthrough keys dismiss
// the prediction window immediately and NEVER commit the unaccepted prediction!
@(test)
test_predict_dismissal_never_commits_unaccepted_prediction :: proc(t: ^testing.T) {
	md := build_predict_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_ptm = Predict_Test_Model{prefer_surf = "会議", high_cert = true, attach_ending = ""}
	g_pred_clock_ns = 20_000_000_000
	g_pred_secure = false

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pred_clock_hook
	st.is_secure_input = pred_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = ptm_adapter(), dir = "pred-dismiss", rank_deadline_ms = 5000},
		initial_model_name = "pred-dismiss",
		handoff            = pred_sync_handoff,
		use_context        = true,
	}))

	setup_with_panel :: proc(t: ^testing.T, st: ^Session_Table, ctl: rawptr, id: Session_ID, fc: ^Fake_Client) -> ^Session_Entry {
		entry, _ := session_table_lookup(st, id)
		clear(&fc.buf)
		fc.sel_start_u16 = 0
		fc.sel_len_u16 = 0
		fc.has_marked = false
		fc.marked_start_u16 = 0
		fc.marked_len_u16 = 0
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "kai"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
		testing.expect_value(t, host_marked_text(fc), "貝")
		return entry
	}

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	id := controller_session_id(ctl)
	controller_activate(ctl)
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
	c := fake_client_table(&fc)
	testing.expect(t, session_set_client_override(st, id, &c))

	// 1. Return commits ONLY "貝", NEVER "会議"!
	entry := setup_with_panel(t, st, ctl, id, &fc)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "貝")
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)

	// 2. Typing on dismisses panel immediately.
	entry = setup_with_panel(t, st, ctl, id, &fc)
	testing.expect(t, send_ascii_string(ctl, "a"))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	testing.expect(t, !strings.contains(host_marked_text(&fc), "会議"))
	_ = send_key(ctl, engine.Key{kind = .Escape})
	_ = send_key(ctl, engine.Key{kind = .Escape})

	// 3. Backspace dismisses panel immediately.
	entry = setup_with_panel(t, st, ctl, id, &fc)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	testing.expect_value(t, host_marked_text(&fc), "か")
	_ = send_key(ctl, engine.Key{kind = .Escape})

	// 4. Escape dismisses panel immediately.
	entry = setup_with_panel(t, st, ctl, id, &fc)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	testing.expect_value(t, host_marked_text(&fc), "かい")
	_ = send_key(ctl, engine.Key{kind = .Escape})

	// 5. Focus loss (deactivateServer:) commits ONLY "貝", NEVER "会議"!
	entry = setup_with_panel(t, st, ctl, id, &fc)
	controller_deactivate(ctl)
	testing.expect_value(t, fake_client_text(&fc), "貝")
	testing.expect(t, !fc.has_marked)
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)

	// 6. Mode switch (setValue:forTag:) commits ONLY "貝", NEVER "会議"!
	entry = setup_with_panel(t, st, ctl, id, &fc)
	controller_set_mode(ctl, INPUT_MODE_ROMAN)
	testing.expect_value(t, fake_client_text(&fc), "貝")
	testing.expect(t, !fc.has_marked)
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)

	// 7. Direct commitComposition: dismisses panel and commits ONLY "貝".
	entry = setup_with_panel(t, st, ctl, id, &fc)
	controller_commit(ctl)
	testing.expect_value(t, fake_client_text(&fc), "貝")
	testing.expect(t, !fc.has_marked)
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)

	// 8. Click outside (keeps marked text as document text and calls commitComposition:).
	entry = setup_with_panel(t, st, ctl, id, &fc)
	fake_client_click_outside(&fc, 0, real_fake_commit_cb, ctl)
	testing.expect_value(t, fake_client_text(&fc), "貝")
	testing.expect(t, !fc.has_marked)
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)

	// 9. Secure input dismisses panel and commits ONLY "貝", zero learning!
	entry = setup_with_panel(t, st, ctl, id, &fc)
	g_pred_secure = true
	_ = controller_send_key_event(ctl, make_raw_char_event("a", settings.VK_A, 0))
	testing.expect_value(t, fake_client_text(&fc), "貝")
	testing.expect(t, !fc.has_marked)
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	g_pred_secure = false

	// 10. Passthrough key (ForwardDelete) dismisses panel, commits "貝", and passes through.
	entry = setup_with_panel(t, st, ctl, id, &fc)
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\uF728", settings.VK_FORWARD_DELETE, 0)))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "貝")

	// 11. Session close (inputControllerWillClose) commits ONLY "貝", NEVER "会議"!
	_ = setup_with_panel(t, st, ctl, id, &fc)
	wait_predict_idle_and_pump(st)
	controller_will_close(ctl)
	release_controller(ctl)
	testing.expect_value(t, fake_client_text(&fc), "貝")
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
}

// Point 1 client-change & unanswered-timeout tests:
// - Prediction vanishes when the client changes selection (click inside marked text) or
//   marked range, both on the watch poll and immediately before Tab / panel click.
// - Prediction vanishes after a bounded time when the client does not answer (no document
//   access, excluded app, throwing marked_range, or client stops answering).
@(test)
test_predict_vanishes_on_selection_marked_range_change_and_timeout :: proc(t: ^testing.T) {
	md := build_predict_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_ptm = Predict_Test_Model{prefer_surf = "日本語", high_cert = true, attach_ending = ""}
	g_pred_clock_ns = 20_000_000_000
	g_pred_secure = false

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pred_clock_hook
	st.is_secure_input = pred_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = ptm_adapter(), dir = "pred-watch", rank_deadline_ms = 5000},
		initial_model_name = "pred-watch",
		handoff            = pred_sync_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		wait_predict_idle_and_pump(st)
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	// 1. Click inside marked text changes selection: NO periodic poll timer is armed while
	//    the prediction window is open (zero client calls while idle); pressing Tab or clicking
	//    the panel checks the client once, sees the changed selection, dismisses the window,
	//    commits typed text, and passes Tab through -> "前。日本\t"!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
		// Client answered both markedRange and selectedRange: NO periodic poll timer armed!
		testing.expect(t, !st.calm_timer_armed)

		calls_before_idle := fake_client_total_calls(&fc)
		g_pred_clock_ns += 1_000_000_000
		session_calm_timer_poll(st)
		testing.expect_value(t, fake_client_total_calls(&fc), calls_before_idle)

		// Click inside marked text (h14/h15 case 5): selection moves from {4, 0} to {3, 0}.
		fake_client_click_inside(&fc, 3)
		handled := send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t")
		testing.expect(t, !handled)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect(t, !st.calm_timer_armed)
		inv_ok, inv_err := session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)
		testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)
		testing.expect_value(t, fake_client_text(&fc), "前。日本\t")
	}

	// 2. Click inside marked text BEFORE any timer fires -> immediate Tab does NOT accept prediction;
	//    instead dismisses it, commits "日本", and passes Tab through -> "前。日本\t"!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)

		fake_client_click_inside(&fc, 3)
		// Press Tab immediately (no clock advance, no poll!).
		handled := send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t")
		testing.expect(t, !handled)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect_value(t, fake_client_text(&fc), "前。日本\t")
	}

	// 3. Client changes marked range externally (without commitComposition) -> Tab verifies client
	//    once, detects the changed marked range, dismisses prediction, commits "日本", passes Tab!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)

		// Client alters marked range (e.g. shrinks without calling commitComposition:).
		fc.marked_len_u16 = 1
		handled := send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t")
		testing.expect(t, !handled)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect(t, !st.calm_timer_armed)
	}

	// 4. Client does NOT answer selection (no_document_access / Terminal) -> stays visible
	//    briefly, then vanishes automatically after PREDICT_UNANSWERED_TIMEOUT_MS with ZERO
	//    extra client calls!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id          = "com.apple.Terminal",
			no_document_access = true,
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)

		calls_at_show := fake_client_total_calls(&fc)
		// Still visible after 500 ms (< 3000 ms) with zero client calls.
		g_pred_clock_ns += 500 * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
		testing.expect_value(t, fake_client_total_calls(&fc), calls_at_show)

		// Vanishes once bounded timeout elapses (total > 3000 ms) with zero client calls!
		g_pred_clock_ns += PREDICT_UNANSWERED_TIMEOUT_MS * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect(t, !st.calm_timer_armed)
		testing.expect_value(t, fake_client_total_calls(&fc), calls_at_show)
		_ = send_key(ctl, engine.Key{kind = .Escape})
		_ = send_key(ctl, engine.Key{kind = .Escape})
	}

	// 5. Client answers initially, then stops answering (throw_on_marked_range = true):
	//    after PREDICT_UNANSWERED_TIMEOUT_MS, Tab sees the elapsed timeout and dismisses
	//    without accepting the stale prediction.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)

		// Client stops answering markedRange and timeout elapses -> Tab dismisses & commits "日本".
		fc.config.throw_on_marked_range = true
		g_pred_clock_ns += (PREDICT_UNANSWERED_TIMEOUT_MS + 100) * 1_000_000
		handled := send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t")
		testing.expect(t, !handled)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect_value(t, fake_client_text(&fc), "日本\t")
		fc.config.throw_on_marked_range = false
	}

	// 6. Excluded app (Microsoft Word: document_selection returns false without querying selectedRange)
	//    also vanishes after PREDICT_UNANSWERED_TIMEOUT_MS.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.microsoft.Word"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, fc.selected_range_calls, 0) // Word exclusion preserved!

		g_pred_clock_ns += (PREDICT_UNANSWERED_TIMEOUT_MS + 100) * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect_value(t, fc.selected_range_calls, 0)
		_ = send_key(ctl, engine.Key{kind = .Escape})
		_ = send_key(ctl, engine.Key{kind = .Escape})
	}

	// 7. Clicking row 0 of the prediction window accepts "日本語" when client ranges are unchanged,
	//    and dismisses without committing when selection changed before the watch timer fired.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		lay := panel.current_layout(runtime_panel())
		cx := f64(lay.row_rects[0].left) + f64(lay.row_rects[0].width) * 0.5
		cy := f64(lay.row_rects[0].top) + f64(lay.row_rects[0].height) * 0.5
		// Selection changed by client -> panel click dismisses without accepting "日本語".
		fake_client_click_inside(&fc, 3)
		testing.expect(t, controller_click_panel(ctl, cx, cy))
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect(t, fc.has_marked)
		testing.expect_value(t, host_marked_text(&fc), "日本")
		_ = send_key(ctl, engine.Key{kind = .Escape})
		_ = send_key(ctl, engine.Key{kind = .Escape})

		// Unchanged client ranges -> panel click accepts and commits "日本語".
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		lay = panel.current_layout(runtime_panel())
		cx = f64(lay.row_rects[0].left) + f64(lay.row_rects[0].width) * 0.5
		cy = f64(lay.row_rects[0].top) + f64(lay.row_rects[0].height) * 0.5
		testing.expect(t, controller_click_panel(ctl, cx, cy))
		testing.expect_value(t, fake_client_text(&fc), "前。日本語")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	}
}

// Point 2: Every key passed on while a composition is open first commits what is shown
// (exactly as a Command chord does), then goes to the client. Idle, candidate-list,
// range-check, and notice meanings are preserved with zero text loss.
@(test)
test_passed_keys_commit_composition_and_keep_list_fix_idle_semantics :: proc(t: ^testing.T) {
	md := build_predict_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_pred_clock_ns = 20_000_000_000
	g_pred_secure = false

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pred_clock_hook
	st.is_secure_input = pred_secure_hook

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

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
	c := fake_client_table(&fc)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)

	// 1. Romaji "densha" + Tab (after pause and without pause) -> "電車\t" (never loses "電車"!).
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	testing.expect(t, send_ascii_string(ctl, "densha"))
	g_pred_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "電車")
	testing.expect(t, !send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t"))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "電車\t")

	// Tab without pause on "densha" -> commits "電車", then Tab -> "電車\t電車\t".
	testing.expect(t, send_ascii_string(ctl, "densha"))
	testing.expect(t, !send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t"))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "電車\t電車\t")

	// 2. Shift+Tab, ForwardDelete, Home, End, F5, Shift+Up, multi-scalar "abc": all commit first!
	keys_to_check := [?]struct{ ch: string, kc: u16, flags: NS.UInteger, insert: string }{
		{"\t", settings.VK_TAB, NSEVENT_MOD_SHIFT, ""},
		{"\uF728", settings.VK_FORWARD_DELETE, 0, ""},
		{"\uF729", settings.VK_HOME, 0, ""},
		{"\uF72B", settings.VK_END, 0, ""},
		{"\uF708", 0x60, 0, ""}, // F5
		{"\uF700", KEYCODE_UP, NSEVENT_MOD_SHIFT, ""},
		{"abc", 0, 0, "abc"},
	}
	for k in keys_to_check {
		clear(&fc.buf)
		fc.sel_start_u16 = 0
		fc.sel_len_u16 = 0
		fc.has_marked = false
		testing.expect(t, send_ascii_string(ctl, "densha"))
		testing.expect(t, !send_event_to_real_fake_client(ctl, &fc, make_raw_char_event(k.ch, k.kc, k.flags), k.insert))
		testing.expect(t, !fc.has_marked)
		want := "電車abc" if len(k.insert) > 0 else "電車"
		testing.expect_value(t, fake_client_text(&fc), want)
		inv_ok, inv_err := session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)
		testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)
	}

	// 3. Pending romaji only ("k") + Tab -> commits "k", then Tab -> "k\t"!
	clear(&fc.buf)
	fc.sel_start_u16 = 0
	fc.sel_len_u16 = 0
	testing.expect(t, send_ascii_string(ctl, "k"))
	testing.expect(t, fc.has_marked)
	testing.expect(t, !send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t"))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "k\t")

	// 4. While candidate list (.Choose) is open:
	//    Down/Up keep list navigation; unhandled Tab commits focused candidate, closes list, passes Tab!
	clear(&fc.buf)
	fc.sel_start_u16 = 0
	fc.sel_len_u16 = 0
	testing.expect(t, send_ascii_string(ctl, "nihonn"))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Down})) // focus 2nd candidate ("二本")
	shown_cand := strings.clone(host_marked_text(&fc))
	defer delete(shown_cand)
	testing.expect(t, len(shown_cand) > 0)
	testing.expect(t, !send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t"))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Empty)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	want_choose_tab := strings.concatenate({shown_cand, "\t"})
	defer delete(want_choose_tab)
	testing.expect_value(t, fake_client_text(&fc), want_choose_tab)

	// 5. Idle (without a composition): Tab / F5 pass through unchanged and keep Undo available!
	clear(&fc.buf)
	fc.sel_start_u16 = 0
	fc.sel_len_u16 = 0
	testing.expect(t, send_ascii_string(ctl, "densha"))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect(t, entry.undo_available)
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\uF708", 0x60, 0))) // F5 idle
	testing.expect(t, entry.undo_available)
	testing.expect_value(t, fake_client_text(&fc), "電車")

	// 6. Range-check notice open (no model configured -> Control+Shift+R opens notice):
	//    Escape/Return/a/z close notice and are consumed; unhandled Tab closes notice and passes through.
	fake_client_set_selection_bytes(&fc, 0, u32(len("電車")))
	testing.expect(t, send_key(ctl, CHECK_SHORTCUT_KEY))
	testing.expect(t, entry.fix_state.notice_open)
	// Return while notice is open closes notice and is consumed (does not overwrite "電車"!).
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect(t, !entry.fix_state.notice_open)
	testing.expect_value(t, fake_client_text(&fc), "電車")
	// Re-open notice, press Tab -> closes notice and passes through (client handles Tab as before).
	testing.expect(t, send_key(ctl, CHECK_SHORTCUT_KEY))
	testing.expect(t, entry.fix_state.notice_open)
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
	testing.expect(t, !entry.fix_state.notice_open)
}

// Point 1 Space list + `predict` setting toggle & persistent count-only learning privacy.
@(test)
test_predict_space_list_setting_toggle_and_learning_privacy :: proc(t: ^testing.T) {
	md := build_predict_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	tmp_dir, terr := os.make_directory_temp("", "konbu-imk-pred-learn-*", context.allocator)
	testing.expect(t, terr == nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	set_path, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer delete(set_path)
	learn_path, _ := filepath.join({tmp_dir, "predict_learning.bin"}, context.allocator)
	defer delete(learn_path)

	g_ptm = Predict_Test_Model{prefer_surf = "会社", high_cert = true, attach_ending = ""}
	g_pred_clock_ns = 20_000_000_000
	g_pred_secure = false

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pred_clock_hook
	st.is_secure_input = pred_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		settings_path      = set_path,
		learning_path      = learn_path,
		initial_model      = worker.Model_Config{adapter = ptm_adapter(), dir = "pred-sp", rank_deadline_ms = 5000},
		initial_model_name = "pred-sp",
		handoff            = pred_sync_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
	c := fake_client_table(&fc)
	testing.expect(t, session_set_client_override(st, id, &c))

	controller_set_mode(ctl, INPUT_MODE_JAPANESE)

	// 1. Space list shows conversions of "かい" first ("貝", "会", ...), then up to 5 marked "予測" rows!
	testing.expect(t, send_ascii_string(ctl, "kai"))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)
	cands, focused := engine.session_seg_candidates(&entry.sess)
	testing.expect_value(t, focused, 0)
	testing.expect_value(t, cands[0].surface, "貝")
	pred_n := 0
	first_pred := -1
	for cd, ci in cands {
		if cd.kind == .Prediction {
			if first_pred < 0 { first_pred = ci }
			pred_n += 1
			testing.expect_value(t, seg_cand_annotation(cd.kind), "予測")
		} else {
			testing.expect(t, first_pred < 0)
		}
	}
	testing.expect_value(t, pred_n, engine.MAX_PREDICT_LIST)

	// Choose the first prediction via arrow navigation + Return -> commits it & records in count-only learning!
	for _ in 0 ..< first_pred {
		testing.expect(t, send_key(ctl, engine.Key{kind = .Down}))
	}
	chosen_pred := strings.clone(cands[first_pred].surface)
	defer delete(chosen_pred)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), chosen_pred)

	// Type an unaccepted/cancelled sequence "nihonn" + Escape -> MUST NOT appear in persisted learning!
	testing.expect(t, send_ascii_string(ctl, "nihonn"))
	_ = send_key(ctl, engine.Key{kind = .Escape})
	_ = send_key(ctl, engine.Key{kind = .Escape})

	// Deactivate flushes dirty count-only learning file.
	controller_deactivate(ctl)
	testing.expect(t, os.exists(learn_path))
	raw, rerr := os.read_entire_file(learn_path, context.allocator)
	testing.expect(t, rerr == nil)
	defer delete(raw)
	testing.expect(t, strings.contains(string(raw), chosen_pred))
	testing.expect(t, !strings.contains(string(raw), "にほん"))
	testing.expect(t, !strings.contains(string(raw), "日本"))

	// 2. Setting "predict": false disables prediction window AND Space predictions on reload.
	testing.expect(t, os.write_entire_file(set_path, transmute([]u8)string(`{"live": true, "model": "genmai-90M", "predict": false}`)) == nil)
	controller_activate(ctl)
	testing.expect(t, !st.predict_enabled)
	testing.expect(t, send_ascii_string(ctl, "kai"))
	fire_pause_and_deliver(st)
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	cands_off, _ := engine.session_seg_candidates(&entry.sess)
	for cd in cands_off {
		testing.expect(t, cd.kind != .Prediction)
	}
	_ = send_key(ctl, engine.Key{kind = .Escape})
	_ = send_key(ctl, engine.Key{kind = .Escape})
	_ = send_key(ctl, engine.Key{kind = .Escape})

	wait_predict_idle_and_pump(st)
	_ = session_set_client_override(st, id, nil)
	controller_will_close(ctl)
	release_controller(ctl)
}

// Regression tests for session_toggle_live and Control+Backspace while prediction panel is open.
@(test)
test_predict_toggle_live_and_ctrl_backspace_dismiss_and_invariants :: proc(t: ^testing.T) {
	md := build_predict_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_ptm = Predict_Test_Model{prefer_surf = "日本語", high_cert = true, attach_ending = ""}
	g_pred_clock_ns = 20_000_000_000
	g_pred_secure = false

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pred_clock_hook
	st.is_secure_input = pred_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = ptm_adapter(), dir = "pred-toggle", rank_deadline_ms = 5000},
		initial_model_name = "pred-toggle",
		handoff            = pred_sync_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		wait_predict_idle_and_pump(st)
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	// 1. session_toggle_live while prediction window is open: hides panel, clears predict.visible,
	//    invariant holds, and Tab commits "にほん" + passes "\t".
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, entry.sess.comp.live)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)

		session_toggle_live(st, id, &c)
		testing.expect(t, !entry.sess.comp.live)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect(t, !panel.is_open(&st.cand_panel))
		testing.expect_value(t, host_marked_text(&fc), "にほん")
		inv_ok, inv_err := session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)
		testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)

		testing.expect(t, !send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t"))
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "にほん\t")
		session_toggle_live(st, id, &c)
		testing.expect(t, entry.sess.comp.live)
	}

	// 2. Control+Backspace while composing during visible prediction window preserves invariant
	//    and commits only typed text ("日本"), never "日本語".
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)

		_ = send_key(ctl, engine.Key{kind = .Backspace, mods = {.Control}})
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
		testing.expect(t, !panel.is_open(&st.cand_panel))
		testing.expect_value(t, fake_client_text(&fc), "日本")
		testing.expect(t, !strings.contains(fake_client_text(&fc), "日本語"))
		inv_ok, inv_err := session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)
		testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)
	}
}

// Classic mode (`live = false`) pause prediction displays in candidate window only, accepts
// on Tab, dismisses cleanly on Return/Escape/Space, and preserves invariants.
@(test)
test_predict_classic_mode_display_tab_accept_and_dismissal :: proc(t: ^testing.T) {
	md := build_predict_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_ptm = Predict_Test_Model{prefer_surf = "日本語", high_cert = true, attach_ending = ""}
	g_pred_clock_ns = 20_000_000_000
	g_pred_secure = false

	testing.expect(t, runtime_init(&eng, live_default = false, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pred_clock_hook
	st.is_secure_input = pred_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = ptm_adapter(), dir = "pred-classic", rank_deadline_ms = 5000},
		initial_model_name = "pred-classic",
		handoff            = pred_sync_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		wait_predict_idle_and_pump(st)
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	testing.expect(t, !entry.sess.comp.live)
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
	c := fake_client_table(&fc)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)

	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	testing.expect(t, send_ascii_string(ctl, "ni"))
	fire_pause_and_deliver(st)
	testing.expect(t, !entry.sess.predict.visible)

	testing.expect(t, send_ascii_string(ctl, "honn"))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, host_marked_text(&fc), "にほん")
	fire_pause_and_deliver(st)

	testing.expect(t, entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)
	testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
	testing.expect_value(t, host_marked_text(&fc), "にほん") // NEVER modified!
	testing.expect_value(t, fc.sel_start_u16, u32(3))
	inv_ok, inv_err := session_entry_check_invariant(entry)
	testing.expect(t, inv_ok)
	testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)

	// Tab accepts and commits "日本語", recording chosen word in learning.
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
	testing.expect_value(t, fake_client_text(&fc), "日本語")
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	testing.expect_value(t, engine.predict_learning_word_count(&st.predict_learning, "にほんご", "日本語"), u32(1))

	// Return commits ONLY raw hiragana "にほん", never "日本語"!
	testing.expect(t, send_ascii_string(ctl, "nihonn"))
	fire_pause_and_deliver(st)
	testing.expect(t, entry.sess.predict.visible)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "日本語にほん")
	testing.expect(t, !entry.sess.predict.visible)

	// Escape dismisses panel and clears classic composition cleanly.
	testing.expect(t, send_ascii_string(ctl, "nihonn"))
	fire_pause_and_deliver(st)
	testing.expect(t, entry.sess.predict.visible)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	testing.expect(t, !fc.has_marked)

	// Space converts classic Edit -> Convert and dismisses panel cleanly.
	testing.expect(t, send_ascii_string(ctl, "nihonn"))
	fire_pause_and_deliver(st)
	testing.expect(t, entry.sess.predict.visible)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
	testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Convert)
	_ = send_key(ctl, engine.Key{kind = .Escape})
	_ = send_key(ctl, engine.Key{kind = .Escape})
}

// Reproduces the three real NSTextView faults (A: marked text contains unaccepted prediction
// with ignored attributes; B: click outside keeps unaccepted prediction in document; C: passed
// Tab replaces marked text so typed word disappears and only "\t" remains).
// Failed on all 3 faults against 0.1.5 HEAD; passes completely now.
@(test)
test_real_client_faults_a_b_c :: proc(t: ^testing.T) {
	md := build_predict_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_ptm = Predict_Test_Model{prefer_surf = "日本語", high_cert = true, attach_ending = ""}
	g_pred_clock_ns = 20_000_000_000
	g_pred_secure = false

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pred_clock_hook
	st.is_secure_input = pred_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = ptm_adapter(), dir = "pred-real-abc", rank_deadline_ms = 5000},
		initial_model_name = "pred-real-abc",
		handoff            = pred_sync_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		wait_predict_idle_and_pump(st)
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	// Fault A & B: Marked text must NEVER contain unaccepted prediction ("日本語"), and clicking
	// outside must keep ONLY the typed text ("日本") in the document and dismiss the prediction.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "abcdef。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)

		// Fault A: marked text contains ONLY what was typed ("日本"), never "日本語"!
		testing.expect_value(t, host_marked_text(&fc), "日本")
		testing.expect_value(t, fake_client_text(&fc), "abcdef。日本")

		// Fault B: click outside at offset 1 keeps marked text as document text and calls commitComposition:.
		// Document stays "abcdef。日本" (neither "日本語" nor duplicated "日本" at offset 1)!
		fake_client_click_outside(&fc, 1, real_fake_commit_cb, ctl)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "abcdef。日本")
		testing.expect_value(t, fc.sel_start_u16, u32(1))
	}

	// Fault C: Tab passed on without a visible prediction first commits what is shown,
	// so "日本" + Tab gives "日本\t" instead of replacing "日本" with "\t".
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		testing.expect(t, !entry.sess.predict.visible)
		handled := send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t")
		testing.expect(t, !handled)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "日本\t")
	}
}

@(test)
test_predict_selection_allows_panel_rules :: proc(t: ^testing.T) {
	// Equal to expected selection or to marked range: show.
	testing.expect(t, predict_selection_allows_panel({0, 2}, {2, 0}, {2, 0}))
	testing.expect(t, predict_selection_allows_panel({0, 2}, {0, 2}, {2, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {8, 0}, {8, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {5, 3}, {8, 0}))

	// Empty {0, 0} with marked range starting at 0: show; other ranges inside {0, n}: refuse.
	testing.expect(t, predict_selection_allows_panel({0, 2}, {0, 0}, {2, 0}))
	testing.expect(t, predict_selection_allows_panel({0, 1}, {0, 0}, {1, 0}))
	testing.expect(t, !predict_selection_allows_panel({0, 2}, {1, 0}, {2, 0}))
	testing.expect(t, !predict_selection_allows_panel({0, 2}, {0, 1}, {2, 0}))
	testing.expect(t, !predict_selection_allows_panel({0, 2}, {1, 1}, {2, 0}))

	// Marked range starting above 0: any other selection inside (bounds included) refuses.
	testing.expect(t, !predict_selection_allows_panel({2, 2}, {2, 0}, {4, 0}))
	testing.expect(t, !predict_selection_allows_panel({2, 2}, {3, 0}, {4, 0}))
	testing.expect(t, !predict_selection_allows_panel({2, 2}, {2, 1}, {4, 0}))
	testing.expect(t, !predict_selection_allows_panel({2, 2}, {3, 1}, {4, 0}))

	// Wholly or partly outside marked range: show.
	testing.expect(t, predict_selection_allows_panel({0, 2}, {512, 20}, {2, 0}))
	testing.expect(t, predict_selection_allows_panel({0, 2}, {1, 2}, {2, 0}))
	testing.expect(t, predict_selection_allows_panel({0, 2}, {0, 3}, {2, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {0, 0}, {8, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {4, 2}, {8, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {7, 2}, {8, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {4, 6}, {8, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {512, 20}, {8, 0}))
}

// Clients that report a fixed selectedRange while composing (e.g. {0, 0} or mouse selection {512, 20})
// still show predictions in Romaji and Kana and accept on Tab; a selection moved inside marked text
// starting above 0 still refuses; a selection that changes between showing and Tab still dismisses.
@(test)
test_predict_fixed_selected_range_clients_and_cursor_move :: proc(t: ^testing.T) {
	md := build_predict_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_ptm = Predict_Test_Model{prefer_surf = "日本語", high_cert = true, attach_ending = ""}
	g_pred_clock_ns = 20_000_000_000
	g_pred_secure = false

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pred_clock_hook
	st.is_secure_input = pred_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = ptm_adapter(), dir = "pred-fixed-sel", rank_deadline_ms = 5000},
		initial_model_name = "pred-fixed-sel",
		handoff            = pred_sync_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		wait_predict_idle_and_pump(st)
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	// 1. Fixed {0, 0} selectedRange while composing: Romaji and Kana both show and Tab takes it.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id                         = "com.example.Terminal",
			fixed_selected_range_while_marked = true,
			fixed_selected_range              = UTF16_Range{location = 0, length = 0},
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		// Romaji
		g_ptm.prefer_surf = "日本語"
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
		testing.expect_value(t, entry.predict_expected_marked, UTF16_Range{location = 0, length = 2})
		testing.expect_value(t, entry.predict_expected_sel, UTF16_Range{location = 0, length = 0})
		testing.expect(t, !st.calm_timer_armed)
		testing.expect_value(t, host_marked_text(&fc), "日本")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
		testing.expect_value(t, fake_client_text(&fc), "日本語")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)

		// Kana (reset buffer so markedRange starts at 0 again)
		clear(&fc.buf)
		fc.sel_start_u16 = 0
		fc.sel_len_u16 = 0
		g_ptm.prefer_surf = "会議"
		controller_set_mode(ctl, INPUT_MODE_KANA)
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("t", settings.VK_T, 0))) // か
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("e", settings.VK_E, 0))) // い -> かい
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
		testing.expect_value(t, entry.predict_expected_marked, UTF16_Range{location = 0, length = 1})
		testing.expect_value(t, entry.predict_expected_sel, UTF16_Range{location = 0, length = 0})
		testing.expect(t, !st.calm_timer_armed)
		testing.expect_value(t, host_marked_text(&fc), "貝")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
		testing.expect_value(t, fake_client_text(&fc), "会議")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	}

	// 2. Fixed {512, 20} selectedRange while composing: Romaji and Kana both show and Tab takes it.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id                         = "com.example.Terminal",
			fixed_selected_range_while_marked = true,
			fixed_selected_range              = UTF16_Range{location = 512, length = 20},
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		// Romaji
		g_ptm.prefer_surf = "日本語"
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
		testing.expect_value(t, entry.predict_expected_marked, UTF16_Range{location = 0, length = 2})
		testing.expect_value(t, entry.predict_expected_sel, UTF16_Range{location = 512, length = 20})
		testing.expect(t, !st.calm_timer_armed)
		testing.expect_value(t, host_marked_text(&fc), "日本")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
		testing.expect_value(t, fake_client_text(&fc), "日本語")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)

		// Kana (reset buffer so markedRange starts at 0 again)
		clear(&fc.buf)
		fc.sel_start_u16 = 0
		fc.sel_len_u16 = 0
		g_ptm.prefer_surf = "会議"
		controller_set_mode(ctl, INPUT_MODE_KANA)
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("t", settings.VK_T, 0))) // か
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("e", settings.VK_E, 0))) // い -> かい
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
		testing.expect_value(t, entry.predict_expected_marked, UTF16_Range{location = 0, length = 1})
		testing.expect_value(t, entry.predict_expected_sel, UTF16_Range{location = 512, length = 20})
		testing.expect(t, !st.calm_timer_armed)
		testing.expect_value(t, host_marked_text(&fc), "貝")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
		testing.expect_value(t, fake_client_text(&fc), "会議")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
	}

	// 3. Selection moved inside marked text starting at a location above 0 still refuses to show.
	moved_offsets := [2]u32{2, 3}
	for moved_off in moved_offsets {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		g_ptm.prefer_surf = "日本語"
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))

		// Fire calm pause so marked text is drawn at {2, 2},
		// then move the cursor inside {2, 2} before pumping the main queue to deliver the result.
		wait_predict_idle_and_pump(st)
		pub_before := st.predict_requests_published
		shown_before := st.predict_panel_shown
		g_pred_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		testing.expect_value(t, fc.marked_start_u16, u32(2))
		testing.expect_value(t, fc.marked_len_u16, u32(2))
		fake_client_click_inside(&fc, moved_off)
		wait_predict_idle_and_pump(st)
		// The request was made (by the poll, or by the ranking result just delivered) and refused.
		testing.expect_value(t, st.predict_requests_published, pub_before + 1)

		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect_value(t, st.predict_panel_shown, shown_before)
		inv_ok, inv_err := session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)
		testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)

		// Tab commits typed "日本" and passes "\t", never accepting the refused prediction.
		handled := send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t")
		testing.expect(t, !handled)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "前。日本\t")
	}

	// 4. Selection changing between showing and Tab still dismisses (both {0, 0} -> {512, 20} and back).
	sel_changes := [2][2]UTF16_Range{
		{{location = 0, length = 0}, {location = 512, length = 20}},
		{{location = 512, length = 20}, {location = 0, length = 0}},
	}
	for pair in sel_changes {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id                         = "com.example.Terminal",
			fixed_selected_range_while_marked = true,
			fixed_selected_range              = pair[0],
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		g_ptm.prefer_surf = "日本語"
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fire_pause_and_deliver(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
		testing.expect_value(t, entry.predict_expected_sel, pair[0])

		fc.config.fixed_selected_range = pair[1]
		handled := send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t")
		testing.expect(t, !handled)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
		testing.expect_value(t, st.panel_mode, Panel_Mode.None)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "日本\t")
		inv_ok, inv_err := session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)
		testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)
	}
}

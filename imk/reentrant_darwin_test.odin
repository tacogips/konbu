#+test
#+build darwin
package imk

import "base:runtime"
import "core:math/rand"
import "core:os"
import "core:strings"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import "core:testing"
import "core:time"
import "core:unicode/utf8"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:model"
import "konbu:settings"
import "konbu:worker"

// Comprehensive regression suite for re-entrant key delivery during open IMK client calls:
// 1. Bounded FIFO key queue: strict ordering, 1-at-a-time and 2-at-a-time re-entrant delivery,
//    translation with state valid when dequeued, overflow, closing, focus loss, mode change,
//    and secure input clearing the queue.
// 2. Unconsumed queued keys: Return/Tab/Space/printable text inserted after commit; arrows,
//    chords, Shift+Tab, and function keys commit first and are counted; idle fast pass-through
//    when nothing is composed, queue is empty, and outer call cannot start a composition.
// 3. All other entry points: commitComposition:, activate/deactivate order, key during
//    activation (!entry.active while activating), controller not yet known (id == 0), menuAction:.
// 4. Client call counts & no periodic prediction polling.
// 5. session_commit_inner: drops only when this client reported the right markedRange during
//    this composition; commits as in 0.1.4 on clients that never answer markedRange properly.
// 6. Full eval/typing.tsv (50 rows) and seeded async schedule search in re-entrant mode vs
//    non-reentrant mode: document text must be byte-for-byte identical.

@(private = "file")
Reent_Script_Driver :: struct {
	ctl:           rawptr,
	keys:          string,
	pos:           int,
	send_enter:    bool,
	enter_sent:    bool,
	burst:         int, // keys to deliver re-entrantly per client call (1 or 2)
	reent_deliver: int,
	reent_passed:  int,
}

@(private = "file")
reent_send_one :: proc(d: ^Reent_Script_Driver, fc: ^Fake_Client, is_reent: bool) -> bool {
	if d.pos < len(d.keys) {
		ch := d.keys[d.pos]
		d.pos += 1
		if is_reent {
			d.reent_deliver += 1
		}
		ev := make_key_event(engine.Key{kind = .Char, r = rune(ch), latin = ch})
		handled := controller_send_key_event(d.ctl, ev)
		if !handled {
			if is_reent {
				d.reent_passed += 1
			}
			s_buf := [1]u8{ch}
			_ = fake_client_apply_passed_key(fc, string(s_buf[:]))
		}
		return true
	}
	if d.send_enter && !d.enter_sent {
		d.enter_sent = true
		if is_reent {
			d.reent_deliver += 1
		}
		ev := make_key_event(engine.Key{kind = .Enter})
		handled := controller_send_key_event(d.ctl, ev)
		if !handled {
			if is_reent {
				d.reent_passed += 1
			}
			_ = fake_client_apply_passed_key(fc, "\n")
		}
		return true
	}
	return false
}

@(private = "file")
reent_on_client_call :: proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
	_ = kind
	d := (^Reent_Script_Driver)(user)
	if d == nil {
		return
	}
	n := d.burst if d.burst > 0 else 1
	for _ in 0 ..< n {
		if !reent_send_one(d, fc, true) {
			break
		}
	}
}

@(private = "file")
Reent_Queued_Result :: struct {
	res:      ^worker.Result,
	cb:       worker.Result_Proc,
	sink_ctx: rawptr,
}

@(private = "file")
g_reent_hq_mu: sync.Mutex
@(private = "file")
g_reent_hq: [dynamic]Reent_Queued_Result
@(private = "file")
g_reent_clock_ns: i64 = 30_000_000_000
@(private = "file")
g_reent_secure: bool = false

@(private = "file")
reent_clock_hook :: proc() -> i64 {
	return g_reent_clock_ns
}

@(private = "file")
reent_secure_hook :: proc() -> bool {
	return g_reent_secure
}

@(private = "file")
reent_hq_handoff :: proc(res: ^worker.Result, cb: worker.Result_Proc, sink_ctx: rawptr) {
	sync.mutex_lock(&g_reent_hq_mu)
	append(&g_reent_hq, Reent_Queued_Result{res = res, cb = cb, sink_ctx = sink_ctx})
	sync.mutex_unlock(&g_reent_hq_mu)
}

@(private = "file")
reent_hq_len :: proc() -> int {
	sync.mutex_lock(&g_reent_hq_mu)
	n := len(g_reent_hq)
	sync.mutex_unlock(&g_reent_hq_mu)
	return n
}

@(private = "file")
reent_hq_pop :: proc(idx: int) -> (Reent_Queued_Result, bool) {
	sync.mutex_lock(&g_reent_hq_mu)
	defer sync.mutex_unlock(&g_reent_hq_mu)
	if idx < 0 || idx >= len(g_reent_hq) do return {}, false
	it := g_reent_hq[idx]
	ordered_remove(&g_reent_hq, idx)
	return it, true
}

@(private = "file")
reent_hq_clear :: proc() {
	sync.mutex_lock(&g_reent_hq_mu)
	for it in g_reent_hq {
		worker.free_result(it.res)
	}
	clear(&g_reent_hq)
	sync.mutex_unlock(&g_reent_hq_mu)
}

@(private = "file")
reent_hq_destroy :: proc() {
	sync.mutex_lock(&g_reent_hq_mu)
	for it in g_reent_hq {
		worker.free_result(it.res)
	}
	clear(&g_reent_hq)
	delete(g_reent_hq)
	g_reent_hq = {}
	sync.mutex_unlock(&g_reent_hq_mu)
}

@(private = "file")
reent_mock_open :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	_ = dir; _ = allocator
	return model.Handle(&g_reent_clock_ns), .None
}

@(private = "file")
reent_mock_close :: proc(h: model.Handle) { _ = h }

@(private = "file")
reent_mock_info :: proc(h: model.Handle) -> model.Info {
	_ = h
	return model.Info{name = "reent-mock", backend = "mock", max_tokens = 256, rank_deadline_ms = 5000}
}

@(private = "file")
reent_mock_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	_ = h; _ = cancel
	for i in 0 ..< len(r.candidates) {
		// Prefer candidate 1 when present so model answers visibly revise marked text!
		lp := f32(-2.0) if (len(r.candidates) > 1 && i == 1) else f32(-4.0 - f32(i) * 0.5)
		out[i] = model.Score{log_prob = lp, kkc_log_prob = lp, has_kkc_log_prob = true, diverge_at = -1}
	}
	return .Done
}

@(private = "file")
reent_mock_score_lm :: proc(h: model.Handle, r: model.LM_Request, cancel: ^u32, out: []model.LM_Score) -> model.Status {
	_ = h; _ = cancel
	for cand, i in r.candidates {
		lp := f32(-6.5)
		if cand == "日本語" || cand == "会議" {
			lp = -0.2
		}
		out[i] = model.LM_Score{cand_log_prob = lp, right_log_prob = 0, token_count = 2}
	}
	return .Done
}

@(private = "file")
reent_mock_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name             = "reent-mock",
		rank_deadline_ms = 5000,
		open             = reent_mock_open,
		close            = reent_mock_close,
		info             = reent_mock_info,
		score            = reent_mock_score,
		score_lm         = reent_mock_score_lm,
	}
}

@(private = "file")
reent_sync_handoff :: proc(res: ^worker.Result, cb: worker.Result_Proc, sink_ctx: rawptr) {
	worker.dispatch_to_main_queue(res, cb, sink_ctx)
}

@(private = "file")
reent_wait_idle_and_pump :: proc(st: ^Session_Table, max_ms := 250) {
	w := session_table_worker(st)
	dl := time.tick_add(time.tick_now(), time.Duration(max_ms) * time.Millisecond)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		pump_main_runloop(0.002)
		if w == nil do return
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
reent_wait_worker_idle :: proc(st: ^Session_Table, max_ms := 200) {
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
build_reent_mock_dict :: proc() -> Test_Mock_Dict {
	entries := [?]Test_Dict_Entry{
		{"か", "蚊", 3, 3, 1800},
		{"かい", "貝", 3, 3, 2100},
		{"かい", "会", 3, 3, 2150},
		{"かいぎ", "会議", 3, 3, 1700},
		{"にほん", "日本", 3, 3, 1600},
		{"にほん", "二本", 3, 3, 1680},
		{"にほんご", "日本語", 3, 3, 1650},
		{"でんしゃ", "電車", 3, 3, 1500},
		{"あした", "明日", 3, 3, 1500},
		{"きょう", "今日", 3, 3, 1500},
		{"てがみ", "手紙", 3, 3, 1500},
		{"は", "は", 5, 5, 800},
		{"の", "の", 5, 5, 800},
		{"あめ", "雨", 3, 3, 1600},
	}
	rom2 := [?]Test_Romaji_Rule{
		{"ka", "か", ""}, {"i", "い", ""}, {"gi", "ぎ", ""}, {"ki", "き", ""}, {"yo", "よ", ""}, {"kyo", "きょ", ""},
		{"ni", "に", ""}, {"ho", "ほ", ""}, {"nn", "ん", ""}, {"go", "ご", ""},
		{"de", "で", ""}, {"sha", "しゃ", ""}, {"shi", "し", ""}, {"si", "し", ""}, {"ta", "た", ""},
		{"te", "て", ""}, {"ga", "が", ""}, {"mi", "み", ""}, {"ha", "は", ""}, {"no", "の", ""},
		{"me", "め", ""}, {"a", "あ", ""}, {"u", "う", ""}, {"e", "え", ""}, {"o", "お", ""},
	}
	return build_test_mock_dict(entries[:], rom2[:])
}

// Item 4: Exact client call budgets & zero periodic prediction polling.
@(test)
test_item4_client_call_counts_and_no_periodic_poll :: proc(t: ^testing.T) {
	md := build_reent_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_reent_clock_ns = 30_000_000_000
	g_reent_secure = false
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = reent_clock_hook
	st.is_secure_input = reent_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = reent_mock_adapter(), dir = "item4-cnt", rank_deadline_ms = 5000},
		initial_model_name = "item4-cnt",
		handoff            = reent_sync_handoff,
		use_context        = true,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		reent_wait_idle_and_pump(st)
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	controller_activate(ctl)
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "前。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
	c := fake_client_table(&fc)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)

	controller_set_mode(ctl, INPUT_MODE_JAPANESE)

	// 1. First key of composition (reads context once + sets mark): 7 calls.
	fake_client_reset_call_counts(&fc)
	testing.expect(t, send_ascii_string(ctl, "n"))
	testing.expect_value(t, fake_client_total_calls(&fc), 7)
	testing.expect_value(t, fc.set_marked_calls, 1)

	// 2. Subsequent key (no prediction open): 1 call (set_marked_text only).
	fake_client_reset_call_counts(&fc)
	testing.expect(t, send_ascii_string(ctl, "i"))
	testing.expect_value(t, fake_client_total_calls(&fc), 1)
	testing.expect_value(t, fc.set_marked_calls, 1)

	// Finish "honn" -> "にほん" and let Round 1 finish.
	testing.expect(t, send_ascii_string(ctl, "honn"))
	reent_wait_idle_and_pump(st)

	// 3. Calm pause (updates last segment): at most 1 call (no pre-worker markedRange/selection queries).
	fake_client_reset_call_counts(&fc)
	g_reent_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
	session_calm_timer_poll(st)
	testing.expect(t, fake_client_total_calls(&fc) <= 1)
	testing.expect_value(t, fc.marked_range_calls, 0)
	testing.expect_value(t, fc.selected_range_calls, 0)

	// 4. Shown prediction (deliver PREDICT_ROUND -> show panel): exactly 6 calls (was 15).
	fake_client_reset_call_counts(&fc)
	reent_wait_idle_and_pump(st)
	entry, ok := session_table_lookup(st, id)
	testing.expect(t, ok && entry.sess.predict.visible)
	testing.expect_value(t, fake_client_total_calls(&fc), 6)
	testing.expect_value(t, fc.bundle_id_calls, 1)
	testing.expect_value(t, fc.supports_prop_calls, 1)
	testing.expect_value(t, fc.selected_range_calls, 1)
	testing.expect_value(t, fc.marked_range_calls, 1)
	testing.expect_value(t, fc.window_level_calls, 1)
	testing.expect_value(t, fc.first_rect_calls, 1)

	// 5. While prediction stays open for 3 seconds: ZERO periodic poll calls, timer disarmed!
	testing.expect(t, !st.calm_timer_armed)
	fake_client_reset_call_counts(&fc)
	for _ in 0 ..< 20 {
		g_reent_clock_ns += 160 * 1_000_000
		session_calm_timer_poll(st)
	}
	testing.expect_value(t, fake_client_total_calls(&fc), 0)

	// 6. Tab accepting shown prediction: exactly 6 calls (was 16).
	fake_client_reset_call_counts(&fc)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
	testing.expect_value(t, fake_client_total_calls(&fc), 6)
	testing.expect_value(t, fc.bundle_id_calls, 1)
	testing.expect_value(t, fc.supports_prop_calls, 1)
	testing.expect_value(t, fc.marked_range_calls, 1)
	testing.expect_value(t, fc.selected_range_calls, 2)
	testing.expect_value(t, fc.insert_text_calls, 1)

	// 7. Non-Tab key while prediction window is open: 1 call (was 5).
	testing.expect(t, send_ascii_string(ctl, "nihonn"))
	reent_wait_idle_and_pump(st)
	g_reent_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
	session_calm_timer_poll(st)
	reent_wait_idle_and_pump(st)
	testing.expect(t, entry.sess.predict.visible)
	fake_client_reset_call_counts(&fc)
	testing.expect(t, send_ascii_string(ctl, "a"))
	testing.expect_value(t, fake_client_total_calls(&fc), 1)
	testing.expect_value(t, fc.set_marked_calls, 1)

	// 8. Enter commit: 6 calls (was 8).
	fake_client_reset_call_counts(&fc)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_total_calls(&fc), 6)
	testing.expect_value(t, fc.bundle_id_calls, 1)
	testing.expect_value(t, fc.supports_prop_calls, 1)
	testing.expect_value(t, fc.marked_range_calls, 1)
	testing.expect_value(t, fc.selected_range_calls, 2)
	testing.expect_value(t, fc.insert_text_calls, 1)
}

// Item 5: session_commit_inner drops in .Active ONLY when this client reported the right
// markedRange during this very composition; otherwise commits as in 0.1.4. Tests BOTH kinds.
@(test)
test_item5_commit_inner_marked_range_both_client_kinds :: proc(t: ^testing.T) {
	md := build_reent_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_reent_clock_ns = 30_000_000_000
	g_reent_secure = false
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = reent_clock_hook
	st.is_secure_input = reent_secure_hook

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

	// Kind A: Well-behaved client reports exact markedRange during this composition (via Space
	// opening candidate list -> query_caret_cocoa_rect observes exact markedRange) ->
	// clicking outside drops cleanly without duplicating text at the new cursor!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前後", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect(t, entry.mark_range_verified)
		pre_doc := strings.clone(fake_client_text(&fc))
		defer delete(pre_doc)
		commit_cb :: proc(ctx: rawptr) { controller_commit(ctx) }
		fake_client_click_outside(&fc, 0, commit_cb, ctl)
		testing.expect_value(t, fake_client_text(&fc), pre_doc)
		testing.expect(t, !fc.has_marked)
		testing.expect(t, !entry.mark_range_verified)
	}

	// Kind B: Clients that NEVER answer markedRange properly (always NOT_FOUND, always {0, 0},
	// wrong length, or throwing) must NEVER lose text on commitComposition:, deactivateServer:,
	// or mode switch — they commit as in 0.1.4!
	broken_cfgs := [?]Fake_Client_Config{
		{bundle_id = "com.broken.EmptyMR", marked_range_always_empty = true},
		{bundle_id = "com.broken.ZeroMR", marked_range_always_zero = true},
		{bundle_id = "com.broken.WrongLenMR", marked_range_wrong_len = true},
		{bundle_id = "com.broken.ThrowMR", throw_on_marked_range = true},
	}
	for cfg in broken_cfgs {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", cfg))
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		// Broken client NEVER verified markedRange!
		testing.expect(t, !entry.mark_range_verified)
		// Clear mark on fake client only if we simulate commitComposition: directly while mark is active:
		controller_commit(ctl)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "日本")
		testing.expect(t, fc.insert_text_calls >= 1)

		// Also verify deactivateServer: commits and preserves text on broken client.
		testing.expect(t, send_ascii_string(ctl, "densha"))
		testing.expect(t, !entry.mark_range_verified)
		controller_deactivate(ctl)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "日本電車")

		_ = session_set_client_override(st, id, nil)
		fake_client_destroy(&fc)
	}
}

// Item 1 & 2: Queue edge cases — overflow, closing, focus loss, mode change, secure input,
// unconsumed queued keys (Return, Tab, Space, multi-scalar, arrows/chords/F-keys), and idle
// direct pass-through when nothing is composed and outer call cannot start a composition.
@(test)
test_item1_item2_queue_edge_cases_and_unconsumed_rules :: proc(t: ^testing.T) {
	md := build_reent_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_reent_clock_ns = 30_000_000_000
	g_reent_secure = false
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = reent_clock_hook
	st.is_secure_input = reent_secure_hook

	// Case 1: Mode switch interleaved with queued keys during set_marked_text:
	// [Key('i'), Set_Mode(Kana), Key('t' -> か), Set_Mode(Roman), Key('x'), Key('\t')]
	{
		Hook1 :: struct { ctl: rawptr, fired: bool, all_ok: bool }
		h := Hook1{all_ok = true}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^Hook1)(user)
				if kind != .Set_Marked_Text || h.fired do return
				h.fired = true
				h.all_ok = h.all_ok && controller_send_key_event(h.ctl, make_raw_char_event("i", 0x22, 0))
				controller_set_mode(h.ctl, INPUT_MODE_KANA)
				h.all_ok = h.all_ok && controller_send_key_event(h.ctl, make_raw_char_event("t", settings.VK_T, 0)) // か in Kana
				controller_set_mode(h.ctl, INPUT_MODE_ROMAN)
				h.all_ok = h.all_ok && controller_send_key_event(h.ctl, make_raw_char_event("x", 0x07, 0)) // 'x' in Roman
				h.all_ok = h.all_ok && controller_send_key_event(h.ctl, make_raw_char_event("\t", settings.VK_TAB, 0))
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_ascii_string(ctl, "k"))
		testing.expect(t, h.fired && h.all_ok)
		// 'k' + queued 'i' -> "き", Kana 't' -> "か", Roman 'x' + '\t' -> "x\t"
		testing.expect_value(t, fake_client_text(&fc), "きかx\t")
	}

	// Case 2: Unconsumed queued keys — Return, Tab, Space, multi-scalar, arrows, Cmd+C, Shift+Tab, F5.
	{
		Hook2 :: struct { ctl: rawptr, fired: bool }
		h := Hook2{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^Hook2)(user)
				if kind != .Set_Marked_Text || h.fired do return
				h.fired = true
				// Composition is currently "あ":
				// 1. Queued plain Tab (no prediction): commits "あ", inserts "\t"
				_ = controller_send_key_event(h.ctl, make_raw_char_event("\t", settings.VK_TAB, 0))
				// 2. Queued idle Return: inserts "\n"
				_ = controller_send_key_event(h.ctl, make_key_event(engine.Key{kind = .Enter}))
				// 3. Queued idle Space: inserts " "
				_ = controller_send_key_event(h.ctl, make_key_event(engine.Key{kind = .Space}))
				// 4. Queued 'i' + queued Cmd+C: starts "い", Cmd+C commits "い" and is counted (non-text)!
				_ = controller_send_key_event(h.ctl, make_raw_char_event("i", 0x22, 0))
				_ = controller_send_key_event(h.ctl, make_raw_char_event("c", 0x08, NSEVENT_MOD_COMMAND))
				// 5. Queued idle Left arrow, Shift+Tab, F5: all counted as non-text!
				_ = controller_send_key_event(h.ctl, make_key_event(engine.Key{kind = .Left}))
				_ = controller_send_key_event(h.ctl, make_raw_char_event("\t", settings.VK_TAB, NSEVENT_MOD_SHIFT))
				_ = controller_send_key_event(h.ctl, make_raw_char_event("\uF708", 0x60, 0))
				// 6. Queued multi-scalar "abc": inserted as "abc" (typed text never lost)!
				_ = controller_send_key_event(h.ctl, make_raw_char_event("abc", 0, 0))
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		entry, _ := session_table_lookup(st, id)
		testing.expect(t, send_ascii_string(ctl, "a"))
		testing.expect(t, h.fired)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あ\t\n いabc")
		testing.expect_value(t, entry.queued_unconsumed_text, u64(4))     // \t, \n, ' ', "abc"
		testing.expect_value(t, entry.queued_unconsumed_non_text, u64(4)) // Cmd+C, Left, Shift+Tab, F5
	}

	// Case 3: Overflow (> KEY_QUEUE_CAP keys during one call) preserves first 64 in order,
	// counts overflows, and still allows Commit/Deactivate in reserved lifecycle slots.
	{
		Hook3 :: struct { ctl: rawptr, fired: bool }
		h := Hook3{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^Hook3)(user)
				if kind != .Set_Marked_Text || h.fired do return
				h.fired = true
				for _ in 0 ..< KEY_QUEUE_CAP + 5 {
					_ = controller_send_key_event(h.ctl, make_raw_char_event("a", KEYCODE_A, 0))
				}
				controller_commit(h.ctl)
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		entry, _ := session_table_lookup(st, id)
		testing.expect(t, send_ascii_string(ctl, "a"))
		testing.expect(t, h.fired)
		testing.expect_value(t, entry.key_queue_overflows, u64(5))
		testing.expect(t, !fc.has_marked)
		// 1 outer 'a' + KEY_QUEUE_CAP queued 'a's, committed cleanly by queued Commit!
		testing.expect_value(t, strings.count(fake_client_text(&fc), "あ"), KEY_QUEUE_CAP + 1)
	}

	// Case 4: Secure input clears queued keys and never types/inserts them.
	{
		Hook4 :: struct { ctl: rawptr, fired: bool }
		h := Hook4{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^Hook4)(user)
				if kind != .Set_Marked_Text || h.fired do return
				h.fired = true
				_ = controller_send_key_event(h.ctl, make_raw_char_event("i", 0x22, 0))
				_ = controller_send_key_event(h.ctl, make_raw_char_event("u", 0x20, 0))
				// Secure input turns on before outer call returns!
				g_reent_secure = true
				// Key arriving under secure input clears the queue and passes through (returns false).
				_ = controller_send_key_event(h.ctl, make_raw_char_event("e", 0x0E, 0))
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		defer { g_reent_secure = false }
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		entry, _ := session_table_lookup(st, id)
		testing.expect(t, send_ascii_string(ctl, "a"))
		testing.expect(t, h.fired)
		testing.expect(t, !fc.has_marked)
		// Only the pre-secure outer 'あ' was committed; queued 'i','u' were cleared!
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect_value(t, entry.queued_keys_dropped_secure, u64(2))
		testing.expect_value(t, entry.deferred.len, 0)
		g_reent_secure = false
	}

	// Case 5: Closing (inputControllerWillClose) during client call with queued keys clears queue cleanly (ASan-safe).
	{
		Hook5 :: struct { ctl: rawptr, fired: bool }
		h := Hook5{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^Hook5)(user)
				if kind != .Set_Marked_Text || h.fired do return
				h.fired = true
				_ = controller_send_key_event(h.ctl, make_raw_char_event("i", 0x22, 0))
				_ = controller_send_key_event(h.ctl, make_raw_char_event("u", 0x20, 0))
				controller_will_close(h.ctl)
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		dropped_before := st.queued_keys_dropped_close
		_ = send_ascii_string(ctl, "a")
		release_controller(ctl)
		testing.expect(t, h.fired)
		testing.expect_value(t, st.queued_keys_dropped_close, dropped_before + 2)
	}

	// Case 6: Fast pass-through rule (Item 2):
	// When nothing is composed, queue is empty, and outer call CANNOT start a composition
	// (e.g. session_select_mode's select_input_mode callback while idle), idle non-composing keys
	// (Arrow, Cmd+C, Tab) pass directly (return false), whereas a composing key ('a') is queued!
	{
		Hook6 :: struct {
			ctl:          rawptr,
			fired:        bool,
			arrow_ret:    bool,
			cmd_ret:      bool,
			tab_ret:      bool,
			char_ret:     bool,
		}
		h := Hook6{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^Hook6)(user)
				if kind != .Select_Input_Mode || h.fired do return
				h.fired = true
				h.arrow_ret = controller_send_key_event(h.ctl, make_key_event(engine.Key{kind = .Left}))
				h.cmd_ret = controller_send_key_event(h.ctl, make_raw_char_event("c", 0x08, NSEVENT_MOD_COMMAND))
				h.tab_ret = controller_send_key_event(h.ctl, make_raw_char_event("\t", settings.VK_TAB, 0))
				h.char_ret = controller_send_key_event(h.ctl, make_raw_char_event("a", KEYCODE_A, 0))
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		entry, _ := session_table_lookup(st, id)
		session_select_mode(st, id, INPUT_MODE_JAPANESE, &c)
		testing.expect(t, h.fired)
		// Idle non-composing keys passed directly (false), NOT queued or counted!
		testing.expect(t, !h.arrow_ret)
		testing.expect(t, !h.cmd_ret)
		testing.expect(t, !h.tab_ret)
		testing.expect_value(t, entry.queued_unconsumed_non_text, u64(0))
		// Composing key 'a' WAS queued (true) and drained into "あ"!
		testing.expect(t, h.char_ret)
		testing.expect_value(t, host_marked_text(&fc), "あ")
		_ = send_key(ctl, engine.Key{kind = .Enter})
	}

	// Case 7: During read_context (composition still .Empty, queue empty, BUT outer call CAN start
	// a composition!), an arriving Tab/Return MUST be queued (NOT passed directly)!
	{
		Hook7 :: struct { ctl: rawptr, fired: bool, enter_ret: bool }
		h := Hook7{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^Hook7)(user)
				if kind != .String_From_Range || h.fired do return
				h.fired = true
				h.enter_ret = controller_send_key_event(h.ctl, make_key_event(engine.Key{kind = .Enter}))
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_ascii_string(ctl, "a"))
		testing.expect(t, h.fired)
		testing.expect(t, h.enter_ret) // Queued, not passed directly!
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "前あ")
	}
}

// Item 3: All other entry points — activate/deactivate order, key during activation
// (!entry.active while activating), key during commitComposition:, unknown controller (id == 0),
// and menuAction: during open call.
@(test)
test_item3_other_entry_points_and_activation_order :: proc(t: ^testing.T) {
	md := build_reent_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_reent_clock_ns = 30_000_000_000
	g_reent_secure = false
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = reent_clock_hook
	st.is_secure_input = reent_secure_hook

	// 1. Activate -> Deactivate order while in_flight > 0 MUST end inactive (fixed old boolean bug!).
	{
		HookA :: struct { ctl: rawptr, fired: bool }
		h := HookA{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^HookA)(user)
				if kind != .Set_Marked_Text || h.fired do return
				h.fired = true
				controller_activate(h.ctl)
				controller_deactivate(h.ctl)
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		entry, _ := session_table_lookup(st, id)
		testing.expect(t, send_ascii_string(ctl, "a"))
		testing.expect(t, h.fired)
		testing.expect(t, !entry.active)
		testing.expect(t, !entry.pending_active)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あ")
	}

	// 2. Deactivate -> Key('u') -> Activate -> Key('i') while in_flight > 0:
	//    'a' commits on Deactivate, 'u' is queued (never bypassing while marked text is active)
	//    and delivered as unconsumed text after Deactivate, session reactivates, THEN 'i' starts "い"!
	{
		HookB :: struct { ctl: rawptr, fired: bool, key_before_act: bool, key_after_act: bool }
		h := HookB{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				h := (^HookB)(user)
				if kind != .Set_Marked_Text || h.fired do return
				h.fired = true
				controller_deactivate(h.ctl)
				// Key after queued deactivate while marked text is open MUST be queued (true)
				// so it cannot overwrite marked text or jump ahead of queued events.
				h.key_before_act = controller_send_key_event(h.ctl, make_raw_char_event("u", 0x20, 0))
				if !h.key_before_act {
					_ = fake_client_apply_passed_key(fc, "u")
				}
				controller_activate(h.ctl)
				// Key after queued activate must be queued (true) and run strictly after activation!
				h.key_after_act = controller_send_key_event(h.ctl, make_raw_char_event("i", 0x22, 0))
				if !h.key_after_act {
					_ = fake_client_apply_passed_key(fc, "i")
				}
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		entry, _ := session_table_lookup(st, id)
		testing.expect(t, send_ascii_string(ctl, "a"))
		testing.expect(t, h.fired)
		testing.expect(t, h.key_before_act)
		testing.expect(t, h.key_after_act)
		testing.expect(t, entry.active)
		testing.expect(t, fc.has_marked)
		testing.expect_value(t, host_marked_text(&fc), "い")
		_ = send_key(ctl, engine.Key{kind = .Enter})
		testing.expect_value(t, fake_client_text(&fc), "あuい")
	}

	// 3. Key arriving DURING commitComposition:'s insert_text is queued and starts next composition!
	{
		HookC :: struct { ctl: rawptr, fired: bool, key_ret: bool }
		h := HookC{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^HookC)(user)
				if kind != .Insert_Text || h.fired do return
				h.fired = true
				h.key_ret = controller_send_key_event(h.ctl, make_raw_char_event("i", 0x22, 0))
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_ascii_string(ctl, "a"))
		controller_commit(ctl)
		testing.expect(t, h.fired)
		testing.expect(t, h.key_ret)
		testing.expect(t, fc.has_marked)
		testing.expect_value(t, host_marked_text(&fc), "い")
		_ = send_key(ctl, engine.Key{kind = .Enter})
		testing.expect_value(t, fake_client_text(&fc), "あい")
	}

	// 4. Key arriving while activation is in progress (`activating == true`, `!entry.active`):
	//    queued and worked off strictly AFTER activation finishes!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		entry, _ := session_table_lookup(st, id)
		testing.expect(t, !entry.active)

		// Simulate key arriving mid-activation (e.g. during [super activateServer:]):
		entry.activating = true
		entry.pending_active = true
		begin_entry_callback(entry)
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("a", KEYCODE_A, 0)))
		// Key MUST NOT have executed before activation completes!
		testing.expect_value(t, fc.set_marked_calls, 0)
		testing.expect_value(t, entry.deferred.len, 1)
		gc_buf: Client
		gc := guarded_client(entry, &c, &gc_buf)
		session_activate_inner(st, entry, gc)
		entry.activating = false
		finish_entry_callback(st, entry, gc)

		testing.expect(t, entry.active)
		testing.expect_value(t, entry.deferred.len, 0)
		testing.expect_value(t, host_marked_text(&fc), "あ")
		_ = send_key(ctl, engine.Key{kind = .Enter})
		testing.expect_value(t, fake_client_text(&fc), "あ")
	}

	// 5. Controller not yet known (id == 0): created while runtime table is not initialized,
	//    so initWithServer:delegate:client: succeeds cleanly with konbu_session_id == 0.
	//    Key returns false & increments unknown_controller_events; activateServer: lazily
	//    registers the never-closed controller, but NEVER resurrects a closed one!
	{
		runtime_destroy()
		unreg := create_controller_for_test()
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		st = runtime_table()
		st.now_mono_ns = reent_clock_hook
		st.is_secure_input = reent_secure_hook
		if testing.expect(t, unreg != nil) {
			defer release_controller(unreg)
			testing.expect_value(t, controller_session_id(unreg), Session_ID(0))
			unk_before := st.unknown_controller_events
			testing.expect(t, !controller_send_key_event(unreg, make_raw_char_event("a", KEYCODE_A, 0)))
			testing.expect_value(t, st.unknown_controller_events, unk_before + 1)

			// activateServer: lazily registers the never-closed controller!
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)
			st.default_client_override = &c
			defer { st.default_client_override = nil }
			controller_activate(unreg)
			new_id := controller_session_id(unreg)
			testing.expect(t, new_id != 0)
			testing.expect(t, send_ascii_string(unreg, "a"))
			testing.expect(t, send_key(unreg, engine.Key{kind = .Enter}))
			testing.expect_value(t, fake_client_text(&fc), "あ")

			// Once closed, activateServer: MUST NOT resurrect it!
			controller_will_close(unreg)
			testing.expect_value(t, controller_session_id(unreg), Session_ID(0))
			controller_activate(unreg)
			testing.expect_value(t, controller_session_id(unreg), Session_ID(0))
			testing.expect(t, !controller_send_key_event(unreg, make_raw_char_event("i", 0x22, 0)))
		}
	}
}

// Item 6a: Re-entrant key delivery specifically during pause timer, model answer, prediction
// display, and commit (both 1 key and 2 keys at once).
@(test)
test_item6_reentrant_during_pause_model_prediction_and_commit :: proc(t: ^testing.T) {
	md := build_reent_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_reent_clock_ns = 30_000_000_000
	g_reent_secure = false
	defer reent_hq_destroy()

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = reent_clock_hook
	st.is_secure_input = reent_secure_hook

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = reent_mock_adapter(), dir = "reent-async", rank_deadline_ms = 5000},
		initial_model_name = "reent-async",
		handoff            = reent_hq_handoff,
		use_context        = true,
	}))

	warm := create_controller_for_test()
	controller_activate(warm)
	_, wok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, wok)
	controller_will_close(warm)
	release_controller(warm)

	// 1. Two keys arriving re-entrantly during the pause timer's set_marked_text!
	{
		Hook :: struct { ctl: rawptr, fired: bool, all_ok: bool }
		h := Hook{all_ok = true}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		reent_wait_worker_idle(st)
		reent_hq_clear()

		// Arm hook right before pause timer fires set_marked_text ("にほん" -> "日本"):
		fc.config.on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
			_ = fc
			h := (^Hook)(user)
			if kind != .Set_Marked_Text || h.fired do return
			h.fired = true
			// Two keys at once during pause timer!
			h.all_ok = h.all_ok && controller_send_key_event(h.ctl, make_raw_char_event("g", 0x05, 0))
			h.all_ok = h.all_ok && controller_send_key_event(h.ctl, make_raw_char_event("o", 0x1F, 0))
		}
		fc.config.on_client_call_user = &h
		g_reent_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, h.fired && h.all_ok)
		fc.config.on_client_call = nil
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "日本語")
		reent_hq_clear()
	}

	// 2. Two keys arriving re-entrantly during a model answer (`model_host_on_result`)!
	{
		Hook :: struct { ctl: rawptr, fired: bool, all_ok: bool }
		h := Hook{all_ok = true}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		// Type "nihonnhaame" so Round 1 has 2 bunsetsu ("にほんは" + "あめ") and the model answer
		// immediately updates the non-final segment ("にほんは" -> "二本は") via set_marked_text!
		testing.expect(t, send_ascii_string(ctl, "nihonnhaame"))
		entry, _ := session_table_lookup(st, id)
		// Wait until worker delivers result for the active ticket!
		dl_w := time.tick_add(time.tick_now(), 500 * time.Millisecond)
		for time.tick_diff(time.tick_now(), dl_w) > 0 {
			reent_wait_worker_idle(st, 50)
			found_active := false
			sync.mutex_lock(&g_reent_hq_mu)
			for it in g_reent_hq {
				if it.res.ticket == entry.active_ticket {
					found_active = true
					break
				}
			}
			sync.mutex_unlock(&g_reent_hq_mu)
			if found_active do break
			time.sleep(1 * time.Millisecond)
		}

		fc.config.on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
			_ = fc
			h := (^Hook)(user)
			if kind != .Set_Marked_Text || h.fired do return
			h.fired = true
			h.all_ok = h.all_ok && controller_send_key_event(h.ctl, make_raw_char_event("a", KEYCODE_A, 0))
			h.all_ok = h.all_ok && controller_send_key_event(h.ctl, make_raw_char_event("i", 0x22, 0))
		}
		fc.config.on_client_call_user = &h
		for reent_hq_len() > 0 {
			it, _ := reent_hq_pop(0)
			it.cb(it.res, it.sink_ctx)
		}
		testing.expect(t, h.fired && h.all_ok)
		fc.config.on_client_call = nil
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		// Model picked "二本" (candidate 1) + "は" + queued "あい" (zero lost or raw ASCII keys!).
		testing.expect(t, strings.contains(fake_client_text(&fc), "二本"))
		testing.expect(t, strings.has_suffix(fake_client_text(&fc), "あい"))
		testing.expect(t, !strings.contains(fake_client_text(&fc), "a"))
		testing.expect(t, !strings.contains(fake_client_text(&fc), "i"))
		reent_hq_clear()
	}

	// 3. Key arriving re-entrantly during prediction window opening (`show_predict_panel` -> markedRange/firstRect)!
	{
		Hook :: struct { ctl: rawptr, fired: bool, all_ok: bool }
		h := Hook{all_ok = true}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		reent_wait_worker_idle(st)
		for reent_hq_len() > 0 {
			it, _ := reent_hq_pop(0)
			it.cb(it.res, it.sink_ctx)
		}
		g_reent_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		// Drain ENGLISH_ROUND (if any) to trigger PREDICT_ROUND
		for _ in 0 ..< 3 {
			reent_wait_worker_idle(st)
			if reent_hq_len() == 0 do break
			it, _ := reent_hq_pop(0)
			if it.res.meta.round == PREDICT_ROUND {
				// Arm hook right before delivering PREDICT_ROUND!
				fc.config.on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
					_ = fc
					h := (^Hook)(user)
					if h.fired do return
					h.fired = true
					h.all_ok = h.all_ok && controller_send_key_event(h.ctl, make_raw_char_event("g", 0x05, 0))
					h.all_ok = h.all_ok && controller_send_key_event(h.ctl, make_raw_char_event("o", 0x1F, 0))
				}
				fc.config.on_client_call_user = &h
			}
			it.cb(it.res, it.sink_ctx)
		}
		testing.expect(t, h.fired && h.all_ok)
		fc.config.on_client_call = nil
		entry, _ := session_table_lookup(st, id)
		// Prediction window must NOT stay open after queued keys arrived!
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "日本語")
		reent_hq_clear()
	}
}

// Item 6b: Run ALL 50 rows of eval/typing.tsv on real konbu.dict in normal mode vs
// re-entrant mode (1 key per client call AND 2 keys at once per client call):
// the resulting document MUST be byte-for-byte equal on every single row!
@(test)
test_item6_typing_tsv_reentrant_matches_normal :: proc(t: ^testing.T) {
	if !os.exists("../out/konbu.dict") || !os.exists("eval/typing.tsv") {
		return
	}
	df, derr := dictfile.open("../out/konbu.dict")
	if !testing.expect_value(t, derr, dictfile.Error.None) do return
	defer dictfile.close(&df)

	eng, eerr := engine.init(df.v)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	raw, rerr := os.read_entire_file("eval/typing.tsv", context.allocator)
	if !testing.expect(t, rerr == nil) do return
	defer delete(raw)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	lines := strings.split_lines(string(raw))
	defer delete(lines)

	rows_checked := 0
	total_reent_delivered := 0
	for line in lines {
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' do continue
		tab := strings.index_byte(trimmed, '\t')
		if tab <= 0 do continue
		keys := trimmed[:tab]
		rows_checked += 1

		// Reference run: no re-entrancy.
		fc_ref: Fake_Client
		testing.expect(t, fake_client_init(&fc_ref, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		c_ref := fake_client_table(&fc_ref)
		ctl_ref := create_controller_for_test()
		id_ref := controller_session_id(ctl_ref)
		testing.expect(t, session_set_client_override(st, id_ref, &c_ref))
		controller_activate(ctl_ref)
		testing.expect(t, send_ascii_string(ctl_ref, keys))
		testing.expect(t, send_key(ctl_ref, engine.Key{kind = .Enter}))
		ref_doc := strings.clone(fake_client_text(&fc_ref))
		testing.expect(t, !fc_ref.has_marked)
		_ = session_set_client_override(st, id_ref, nil)
		controller_will_close(ctl_ref)
		release_controller(ctl_ref)
		fake_client_destroy(&fc_ref)

		// Re-entrant runs: burst = 1 (1 key per client call) AND burst = 2 (2 keys at once!).
		for burst in ([2]int{1, 2}) {
			rctl := create_controller_for_test()
			rid := controller_session_id(rctl)
			drv := Reent_Script_Driver{ctl = rctl, keys = keys, send_enter = true, burst = burst}
			rfc: Fake_Client
			testing.expect(t, fake_client_init(&rfc, "", Fake_Client_Config{
				bundle_id           = "com.apple.TextEdit",
				on_client_call      = reent_on_client_call,
				on_client_call_user = &drv,
			}))
			rc := fake_client_table(&rfc)
			testing.expect(t, session_set_client_override(st, rid, &rc))
			controller_activate(rctl)
			for drv.pos < len(drv.keys) || !drv.enter_sent {
				if !reent_send_one(&drv, &rfc, false) do break
			}
			total_reent_delivered += drv.reent_deliver
			testing.expectf(t, fake_client_text(&rfc) == ref_doc && !rfc.has_marked,
				"row=%d burst=%d want=%q got=%q marked=%v", rows_checked, burst, ref_doc, fake_client_text(&rfc), rfc.has_marked)
			_ = session_set_client_override(st, rid, nil)
			controller_will_close(rctl)
			release_controller(rctl)
			fake_client_destroy(&rfc)
		}
		delete(ref_doc)
	}
	testing.expect_value(t, rows_checked, 50)
	testing.expect(t, total_reent_delivered > 1000)
	testing.expect_value(t, st.key_queue_overflows, u64(0))
}

// Item 6c: Seeded schedule search comparing normal vs re-entrant mode (1 and 2 keys at once,
// across Romaji, Kana, Backspace, Escape, Space, Tab, Enter, pauses, commits, and mode switches):
// every single trial MUST produce the EXACT same final document and hold all invariants!
@(test)
test_item6_seeded_schedule_reentrant_equals_normal :: proc(t: ^testing.T) {
	md := build_reent_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_reent_clock_ns = 30_000_000_000
	g_reent_secure = false
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = reent_clock_hook
	st.is_secure_input = reent_secure_hook

	Step_Kind :: enum u8 {
		Char_Romaji,
		Char_Kana,
		Backspace,
		Space,
		Escape,
		Tab,
		Enter,
	}
	Step :: struct {
		kind:  Step_Kind,
		ch:    string,
		kc:    u16,
		flags: NS.UInteger,
	}

	Sched_Driver :: struct {
		ctl:          rawptr,
		steps:        []Step,
		pos:          int,
		burst:        int,
		reent_count:  int,
	}

	send_sched_step :: proc(d: ^Sched_Driver, fc: ^Fake_Client, is_reent: bool) -> bool {
		if d.pos >= len(d.steps) do return false
		s := d.steps[d.pos]
		d.pos += 1
		if is_reent {
			d.reent_count += 1
		}
		ev: rawptr
		pass_txt := ""
		switch s.kind {
		case .Char_Romaji:
			ev = make_key_event(engine.Key{kind = .Char, r = rune(s.ch[0]), latin = s.ch[0]})
			pass_txt = s.ch
		case .Char_Kana:
			ev = make_raw_char_event(s.ch, s.kc, s.flags)
			pass_txt = s.ch
		case .Backspace:
			ev = make_key_event(engine.Key{kind = .Backspace})
		case .Space:
			ev = make_key_event(engine.Key{kind = .Space})
			pass_txt = " "
		case .Escape:
			ev = make_key_event(engine.Key{kind = .Escape})
		case .Tab:
			ev = make_raw_char_event("\t", settings.VK_TAB, 0)
			pass_txt = "\t"
		case .Enter:
			ev = make_key_event(engine.Key{kind = .Enter})
			pass_txt = "\n"
		}
		handled := controller_send_key_event(d.ctl, ev)
		if !handled && len(pass_txt) > 0 {
			_ = fake_client_apply_passed_key(fc, pass_txt)
		}
		return true
	}

	sched_on_call :: proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
		_ = kind
		d := (^Sched_Driver)(user)
		if d == nil do return
		n := d.burst if d.burst > 0 else 1
		for _ in 0 ..< n {
			if !send_sched_step(d, fc, true) do break
		}
	}

	romaji_pool := [?]string{"nihonn", "densha", "ashita", "kyou", "tegami", "kaigi", "ame"}
	kana_pool := [?]struct{ ch: string, kc: u16 }{
		{"t", settings.VK_T}, {"e", settings.VK_E}, {"f", 0x03}, {"h", 0x04}, {"g", 0x05}, {"s", 0x01},
	}

	rng_st := rand.create(0x20270101_0000feed)
	rng := rand.default_random_generator(&rng_st)

	total_reent := 0
	for trial in 0 ..< 60 {
		is_kana := (trial % 3) == 0
		burst := 1 + (trial % 2) // alternates 1 and 2 keys at once!

		// Generate deterministic key sequence for this trial.
		steps: [dynamic]Step
		defer delete(steps)
		n_words := 2 + int(rand.int_max(3, rng))
		for _ in 0 ..< n_words {
			if is_kana {
				wlen := 2 + int(rand.int_max(4, rng))
				for _ in 0 ..< wlen {
					kp := kana_pool[int(rand.int_max(len(kana_pool), rng))]
					append(&steps, Step{kind = .Char_Kana, ch = kp.ch, kc = kp.kc})
				}
			} else {
				w := romaji_pool[int(rand.int_max(len(romaji_pool), rng))]
				for ci in 0 ..< len(w) {
					append(&steps, Step{kind = .Char_Romaji, ch = w[ci:ci + 1]})
				}
			}
			// Interleave random edit/commit keys: Enter, Tab, Space+Enter, Backspace+Enter.
			act := int(rand.int_max(5, rng))
			switch act {
			case 0:
				append(&steps, Step{kind = .Enter})
			case 1:
				append(&steps, Step{kind = .Tab})
			case 2:
				append(&steps, Step{kind = .Space})
				append(&steps, Step{kind = .Enter})
			case 3:
				append(&steps, Step{kind = .Backspace})
				append(&steps, Step{kind = .Enter})
			case 4:
				append(&steps, Step{kind = .Escape})
				append(&steps, Step{kind = .Enter})
			}
		}

		// 1. Run WITHOUT re-entrancy.
		fc_ref: Fake_Client
		testing.expect(t, fake_client_init(&fc_ref, "頭。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		fc_ref.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c_ref := fake_client_table(&fc_ref)
		ctl_ref := create_controller_for_test()
		id_ref := controller_session_id(ctl_ref)
		testing.expect(t, session_set_client_override(st, id_ref, &c_ref))
		controller_activate(ctl_ref)
		controller_set_mode(ctl_ref, INPUT_MODE_KANA if is_kana else INPUT_MODE_JAPANESE)
		drv_ref := Sched_Driver{ctl = ctl_ref, steps = steps[:], burst = 0}
		for drv_ref.pos < len(steps) {
			_ = send_sched_step(&drv_ref, &fc_ref, false)
		}
		ref_doc := strings.clone(fake_client_text(&fc_ref))
		ref_marked := fc_ref.has_marked
		_ = session_set_client_override(st, id_ref, nil)
		controller_will_close(ctl_ref)
		release_controller(ctl_ref)
		fake_client_destroy(&fc_ref)

		// 2. Run WITH re-entrancy (burst = 1 or 2 on every client call!).
		ctl_r := create_controller_for_test()
		id_r := controller_session_id(ctl_r)
		drv_r := Sched_Driver{ctl = ctl_r, steps = steps[:], burst = burst}
		fc_r: Fake_Client
		testing.expect(t, fake_client_init(&fc_r, "頭。", Fake_Client_Config{
			bundle_id           = "com.apple.TextEdit",
			on_client_call      = sched_on_call,
			on_client_call_user = &drv_r,
		}))
		fc_r.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c_r := fake_client_table(&fc_r)
		testing.expect(t, session_set_client_override(st, id_r, &c_r))
		controller_activate(ctl_r)
		controller_set_mode(ctl_r, INPUT_MODE_KANA if is_kana else INPUT_MODE_JAPANESE)
		entry_r, _ := session_table_lookup(st, id_r)
		for drv_r.pos < len(steps) {
			_ = send_sched_step(&drv_r, &fc_r, false)
			inv_ok, inv_err := session_entry_check_invariant(entry_r)
			testing.expectf(t, inv_ok, "trial=%d inv=%v eng=%v", trial, inv_err.kind, inv_err.engine_err)
		}
		total_reent += drv_r.reent_count
		testing.expectf(t, fake_client_text(&fc_r) == ref_doc && fc_r.has_marked == ref_marked,
			"trial=%d kana=%v burst=%d want=%q (marked=%v) got=%q (marked=%v)",
			trial, is_kana, burst, ref_doc, ref_marked, fake_client_text(&fc_r), fc_r.has_marked)
		testing.expect_value(t, entry_r.deferred.len, 0)
		_ = session_set_client_override(st, id_r, nil)
		controller_will_close(ctl_r)
		release_controller(ctl_r)
		fake_client_destroy(&fc_r)
		delete(ref_doc)
	}
	testing.expect(t, total_reent > 200)
	testing.expect_value(t, st.key_queue_overflows, u64(0))
}

// Regression tests covering every review finding:
// 1. Outer unconsumed key (Tab / Shift+Tab) with re-entrant keys during commit (Repro A & A2).
// 2. Immediate & deferred deactivateServer: with re-entrant keys (Repro B & C).
// 3. Deferred Deactivate queued behind keys during read_context / apply_step_to_client (Repro F).
// 4. Resuming drain after MAX_DEFERRED_DRAIN_OPS without deadlocking (Repro E).
// 5. Key arriving during imp_will_close commit pre-insert calls & willClose with non-empty queue (Repro D).
// 6. reconcile_indeterminate_undo without markedRange keeps mark_range_verified == false.
// 7. Mixed probabilistic re-entrancy schedule with Tab, Commit, Roman mode, and Deactivate/Activate.
@(test)
test_review_findings_reentrancy_and_undo_regressions :: proc(t: ^testing.T) {
	md := build_reent_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_reent_clock_ns = 10_000_000_000
	g_reent_secure = false
	st.now_mono_ns = reent_clock_hook
	st.is_secure_input = reent_secure_hook

	// 1a. Repro A: outer Tab committing "あ", re-entrant 'i' + Return inside Insert_Text -> "あ\tい".
	{
		HookA :: struct { ctl: rawptr, fired: bool }
		h := HookA{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^HookA)(user)
				if kind != .Insert_Text || h.fired do return
				h.fired = true
				_ = controller_send_key_event(h.ctl, make_raw_char_event("i", 0x22, 0))
				_ = controller_send_key_event(h.ctl, make_key_event(engine.Key{kind = .Enter}))
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_ascii_string(ctl, "a"))
		ret_tab := controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0))
		if !ret_tab {
			_ = fake_client_apply_passed_key(&fc, "\t")
		}
		testing.expect(t, h.fired)
		testing.expect(t, ret_tab)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あ\tい")
	}

	// 1b. Repro A2: outer Tab committing "あ", re-entrant 'i' inside Insert_Text -> "あ\tい" (marked=true).
	{
		HookA2 :: struct { ctl: rawptr, fired: bool }
		h := HookA2{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^HookA2)(user)
				if kind != .Insert_Text || h.fired do return
				h.fired = true
				_ = controller_send_key_event(h.ctl, make_raw_char_event("i", 0x22, 0))
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_ascii_string(ctl, "a"))
		ret_tab := controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0))
		if !ret_tab {
			_ = fake_client_apply_passed_key(&fc, "\t")
		}
		testing.expect(t, h.fired)
		testing.expect(t, ret_tab)
		testing.expect(t, fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あ\tい")
		testing.expect_value(t, host_marked_text(&fc), "い")
	}

	// 2. Repro B: immediate deactivateServer: while composing "あ", re-entrant 'u' during Marked_Range -> "あu".
	{
		HookB :: struct { ctl: rawptr, arm: bool, fired: bool, ret_u: bool }
		h := HookB{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				h := (^HookB)(user)
				if !h.arm || h.fired || kind != .Marked_Range do return
				h.fired = true
				h.ret_u = controller_send_key_event(h.ctl, make_raw_char_event("u", 0x20, 0))
				if !h.ret_u {
					_ = fake_client_apply_passed_key(fc, "u")
				}
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_ascii_string(ctl, "a"))
		h.arm = true
		controller_deactivate(ctl)
		testing.expect(t, h.fired)
		testing.expect(t, h.ret_u)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あu")
		entry, _ := session_table_lookup(st, id)
		testing.expect(t, !entry.active)
	}

	// 3. Repro F: outer 'a', delivering [Key('i'), Deactivate] during String_From_Range -> "前。あい".
	{
		HookF :: struct { ctl: rawptr, fired: bool }
		h := HookF{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前。", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^HookF)(user)
				if kind != .String_From_Range || h.fired do return
				h.fired = true
				_ = controller_send_key_event(h.ctl, make_raw_char_event("i", 0x22, 0))
				controller_deactivate(h.ctl)
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		ret_a := controller_send_key_event(ctl, make_raw_char_event("a", KEYCODE_A, 0))
		if !ret_a {
			_ = fake_client_apply_passed_key(&fc, "a")
		}
		testing.expect(t, h.fired)
		testing.expect(t, ret_a)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "前。あい")
		entry, _ := session_table_lookup(st, id)
		testing.expect(t, !entry.active)
	}

	// 4. Repro E: hitting MAX_DEFERRED_DRAIN_OPS (512) resumes cleanly on next key / commit (never wedges).
	{
		HookE :: struct { ctl: rawptr, injected: int, target: int }
		h := HookE{target = MAX_DEFERRED_DRAIN_OPS + 3}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				_ = fc
				h := (^HookE)(user)
				if kind != .Set_Marked_Text || h.injected >= h.target do return
				// Keep 3+ items queued while injecting MAX_DEFERRED_DRAIN_OPS + 3 total keys.
				batch := 3 if h.injected == 0 else 1
				for _ in 0 ..< batch {
					if h.injected >= h.target do break
					h.injected += 1
					_ = controller_send_key_event(h.ctl, make_raw_char_event("a", KEYCODE_A, 0))
				}
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		entry, _ := session_table_lookup(st, id)
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("a", KEYCODE_A, 0)))
		testing.expect_value(t, entry.in_flight, 0)
		testing.expect(t, entry.key_queue_drain_limit_hits >= 1)
		testing.expect(t, entry.deferred.len > 0)

		// Next Enter MUST resume draining all remaining queued keys in FIFO order and commit!
		testing.expect(t, controller_send_key_event(ctl, make_key_event(engine.Key{kind = .Enter})))
		testing.expect_value(t, entry.in_flight, 0)
		testing.expect_value(t, entry.deferred.len, 0)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, utf8.rune_count_in_string(fake_client_text(&fc)), 1 + h.injected)
	}

	// 5. Repro D: key arriving during imp_will_close's pre-insert Marked_Range must NOT replace marked text.
	{
		HookD :: struct { ctl: rawptr, arm: bool, fired: bool, ret_x: bool }
		h := HookD{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				h := (^HookD)(user)
				if !h.arm || h.fired || kind != .Marked_Range do return
				h.fired = true
				h.ret_x = controller_send_key_event(h.ctl, make_raw_char_event("x", 0x07, 0))
				if !h.ret_x {
					_ = fake_client_apply_passed_key(fc, "x")
				}
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer release_controller(ctl)
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)

		testing.expect(t, send_ascii_string(ctl, "a"))
		dropped_before := st.queued_keys_dropped_close
		h.arm = true
		controller_will_close(ctl)
		testing.expect(t, h.fired)
		testing.expect(t, h.ret_x)
		testing.expect_value(t, st.queued_keys_dropped_close, dropped_before + 1)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あ")
	}

	// 6. Finding 6: reconcile_indeterminate_undo confirming via verify_exact without markedRange
	//    must leave mark_range_verified == false so a broken-markedRange client never loses text on commit.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "機会", Fake_Client_Config{
			bundle_id             = "com.apple.TextEdit",
			throw_on_marked_range = true,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		// Put restored text in the buffer while markedRange throws so verify_exact confirms restoration.
		_ = c.set_marked_text(c.data, "きかい", UTF16_Range{3, 0}, UTF16_Range{0, 2})
		rstat, mr_ver := reconcile_indeterminate_undo(
			&c,
			"機会",
			"きかい",
			UTF16_Range{0, 2},
			UTF16_Range{0, 3},
			context.allocator,
		)
		testing.expect_value(t, rstat, Undo_Reconcile_Status.Confirmed_Restored)
		testing.expect(t, !mr_ver)
	}

	// 7. Mixed probabilistic re-entrancy schedule (Tab + Commit + Roman mode + Deactivate/Activate):
	//    120 seeded trials must match sequential output byte-for-byte with zero failures.
	{
		Mix_Kind :: enum {
			Char,
			Enter,
			Tab,
			Space,
			Backspace,
			Commit,
			Deactivate,
			Activate,
			Mode_Toggle_Roman,
		}
		Mix_Step :: struct {
			kind: Mix_Kind,
			ch:   string,
		}
		Mix_Driver :: struct {
			ctl:          rawptr,
			steps:        []Mix_Step,
			pos:          int,
			in_roman:     bool,
			rng:          rand.Generator,
			prob_percent: int,
			max_burst:    int,
			reent_count:  int,
		}

		exec_mix_step :: proc(d: ^Mix_Driver, fc: ^Fake_Client, is_reent: bool) -> bool {
			if d.pos >= len(d.steps) do return false
			s := d.steps[d.pos]
			d.pos += 1
			if is_reent {
				d.reent_count += 1
			}
			switch s.kind {
			case .Char:
				ev := make_key_event(engine.Key{kind = .Char, r = rune(s.ch[0]), latin = s.ch[0]})
				if !controller_send_key_event(d.ctl, ev) {
					_ = fake_client_apply_passed_key(fc, s.ch)
				}
			case .Enter:
				if !controller_send_key_event(d.ctl, make_key_event(engine.Key{kind = .Enter})) {
					_ = fake_client_apply_passed_key(fc, "\n")
				}
			case .Tab:
				if !controller_send_key_event(d.ctl, make_raw_char_event("\t", settings.VK_TAB, 0)) {
					_ = fake_client_apply_passed_key(fc, "\t")
				}
			case .Space:
				if !controller_send_key_event(d.ctl, make_key_event(engine.Key{kind = .Space})) {
					_ = fake_client_apply_passed_key(fc, " ")
				}
			case .Backspace:
				_ = controller_send_key_event(d.ctl, make_key_event(engine.Key{kind = .Backspace}))
			case .Commit:
				controller_commit(d.ctl)
			case .Deactivate:
				controller_deactivate(d.ctl)
			case .Activate:
				controller_activate(d.ctl)
			case .Mode_Toggle_Roman:
				d.in_roman = !d.in_roman
				controller_set_mode(d.ctl, INPUT_MODE_ROMAN if d.in_roman else INPUT_MODE_JAPANESE)
			}
			return true
		}

		mix_on_call :: proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
			_ = kind
			d := (^Mix_Driver)(user)
			if d == nil || d.pos >= len(d.steps) do return
			if int(rand.int_max(100, d.rng)) >= d.prob_percent do return
			burst := 1 + int(rand.int_max(d.max_burst, d.rng))
			for _ in 0 ..< burst {
				if !exec_mix_step(d, fc, true) do break
			}
		}

		words := [?]string{"nihonn", "densha", "ashita", "kyou", "tenki", "gakusei", "ame"}
		rng_st := rand.create(0x20270101_0000cafe)
		rng := rand.default_random_generator(&rng_st)
		mix_reent := 0

		for trial in 0 ..< 120 {
			steps: [dynamic]Mix_Step
			defer delete(steps)
			n_words := 2 + int(rand.int_max(4, rng))
			for _ in 0 ..< n_words {
				w := words[int(rand.int_max(len(words), rng))]
				for ci in 0 ..< len(w) {
					append(&steps, Mix_Step{kind = .Char, ch = w[ci:ci + 1]})
				}
				switch int(rand.int_max(6, rng)) {
				case 0:
					append(&steps, Mix_Step{kind = .Enter})
				case 1:
					append(&steps, Mix_Step{kind = .Tab})
				case 2:
					append(&steps, Mix_Step{kind = .Commit})
				case 3:
					append(&steps, Mix_Step{kind = .Deactivate})
					append(&steps, Mix_Step{kind = .Char, ch = "x"})
					append(&steps, Mix_Step{kind = .Activate})
				case 4:
					append(&steps, Mix_Step{kind = .Mode_Toggle_Roman})
					append(&steps, Mix_Step{kind = .Char, ch = "a"})
					append(&steps, Mix_Step{kind = .Char, ch = "b"})
					append(&steps, Mix_Step{kind = .Mode_Toggle_Roman})
				case 5:
					append(&steps, Mix_Step{kind = .Space})
					append(&steps, Mix_Step{kind = .Enter})
				}
			}
			append(&steps, Mix_Step{kind = .Enter})

			// Sequential reference.
			fc_ref: Fake_Client
			testing.expect(t, fake_client_init(&fc_ref, "頭。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			fc_ref.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
			c_ref := fake_client_table(&fc_ref)
			ctl_ref := create_controller_for_test()
			id_ref := controller_session_id(ctl_ref)
			testing.expect(t, session_set_client_override(st, id_ref, &c_ref))
			controller_activate(ctl_ref)
			controller_set_mode(ctl_ref, INPUT_MODE_JAPANESE)
			drv_ref := Mix_Driver{ctl = ctl_ref, steps = steps[:]}
			for drv_ref.pos < len(steps) {
				_ = exec_mix_step(&drv_ref, &fc_ref, false)
			}
			ref_doc := strings.clone(fake_client_text(&fc_ref))
			ref_marked := fc_ref.has_marked
			_ = session_set_client_override(st, id_ref, nil)
			controller_will_close(ctl_ref)
			release_controller(ctl_ref)
			fake_client_destroy(&fc_ref)

			// Re-entrant run with probabilistic bursts so outer calls include Tab, Commit, Deactivate, etc.
			ctl_r := create_controller_for_test()
			id_r := controller_session_id(ctl_r)
			sub_rng_st := rand.create(u64(0x9900_0000 + trial))
			drv_r := Mix_Driver{
				ctl          = ctl_r,
				steps        = steps[:],
				rng          = rand.default_random_generator(&sub_rng_st),
				prob_percent = 35 if (trial % 2 == 0) else 100,
				max_burst    = 3 if (trial % 3 == 0) else 2,
			}
			fc_r: Fake_Client
			testing.expect(t, fake_client_init(&fc_r, "頭。", Fake_Client_Config{
				bundle_id           = "com.apple.TextEdit",
				on_client_call      = mix_on_call,
				on_client_call_user = &drv_r,
			}))
			fc_r.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
			c_r := fake_client_table(&fc_r)
			testing.expect(t, session_set_client_override(st, id_r, &c_r))
			controller_activate(ctl_r)
			controller_set_mode(ctl_r, INPUT_MODE_JAPANESE)
			entry_r, _ := session_table_lookup(st, id_r)
			for drv_r.pos < len(steps) {
				_ = exec_mix_step(&drv_r, &fc_r, false)
				inv_ok, inv_err := session_entry_check_invariant(entry_r)
				testing.expectf(t, inv_ok, "mix trial=%d inv=%v eng=%v", trial, inv_err.kind, inv_err.engine_err)
			}
			mix_reent += drv_r.reent_count
			testing.expectf(t, fake_client_text(&fc_r) == ref_doc && fc_r.has_marked == ref_marked,
				"mix trial=%d want=%q (marked=%v) got=%q (marked=%v)",
				trial, ref_doc, ref_marked, fake_client_text(&fc_r), fc_r.has_marked)
			testing.expect_value(t, entry_r.deferred.len, 0)
			_ = session_set_client_override(st, id_r, nil)
			controller_will_close(ctl_r)
			release_controller(ctl_r)
			fake_client_destroy(&fc_r)
			delete(ref_doc)
		}
		testing.expect(t, mix_reent > 500)
	}
}

// Round-2 review regressions:
// 1. Re-entrant key arriving during deactivateServer: (and imp_will_close) while
//    `entry.undo_indeterminate` is true must NOT return false and destroy live undo marked text.
// 2. `session_start_check` called while `entry.activating` or while a deferred `.Activate` is
//    queued (`entry.pending_active`) must defer cleanly instead of rejecting on `!entry.active`.
@(test)
test_review_r2_undo_indeterminate_deactivate_and_start_check_activation :: proc(t: ^testing.T) {
	md := build_reent_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_reent_clock_ns = 30_000_000_000
	g_reent_secure = false
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = reent_clock_hook
	st.is_secure_input = reent_secure_hook

	// 1. undo_indeterminate + deactivateServer: with re-entrant 'z' during Marked_Range.
	{
		HookU :: struct {
			ctl:           rawptr,
			arm_undo_fail: bool,
			arm_deact:     bool,
			fired:         bool,
			saw_mark:      bool,
			ret_z:         bool,
		}
		h := HookU{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前。", Fake_Client_Config{
			bundle_id = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				h := (^HookU)(user)
				if h.arm_undo_fail && kind == .Set_Marked_Text {
					h.arm_undo_fail = false
					fc.config.throw_on_marked_range = true
					return
				}
				if !h.arm_deact || h.fired || kind != .Marked_Range do return
				h.fired = true
				h.saw_mark = fc.has_marked
				h.ret_z = controller_send_key_event(h.ctl, make_raw_char_event("z", 0x06, 0))
				if !h.ret_z {
					_ = fake_client_apply_passed_key(fc, "z")
				}
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		testing.expect(t, send_ascii_string(ctl, "ai"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "前。あい")

		// Enter undo_indeterminate with "あい" live as marked text in the client:
		// post-setMarkedText markedRange fails while committed == reading ("あい" prefix_related).
		h.arm_undo_fail = true
		testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace, mods = {.Control}}))
		testing.expect(t, entry.undo_indeterminate)
		testing.expect(t, fc.has_marked)
		testing.expect(t, entry.sess.comp.mode == .Empty)
		fc.config.throw_on_marked_range = false

		// Deactivate while undo_indeterminate is true; deliver 'z' re-entrantly inside Marked_Range.
		h.arm_deact = true
		controller_deactivate(ctl)

		testing.expect(t, h.fired)
		testing.expect(t, h.saw_mark)
		testing.expect(t, h.ret_z)
		testing.expect(t, !fc.has_marked)
		testing.expect(t, !entry.undo_indeterminate)
		testing.expect_value(t, entry.deferred.len, 0)
		testing.expect_value(t, fake_client_text(&fc), "前。あいz")
	}

	// 2. undo_indeterminate + imp_will_close with re-entrant 'x' during Marked_Range.
	{
		HookUC :: struct {
			ctl:           rawptr,
			arm_undo_fail: bool,
			arm_close:     bool,
			fired:         bool,
			saw_mark:      bool,
			ret_x:         bool,
		}
		h := HookUC{}
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前。", Fake_Client_Config{
			bundle_id = "com.apple.TextEdit",
			on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
				h := (^HookUC)(user)
				if h.arm_undo_fail && kind == .Set_Marked_Text {
					h.arm_undo_fail = false
					fc.config.throw_on_marked_range = true
					return
				}
				if !h.arm_close || h.fired || kind != .Marked_Range do return
				h.fired = true
				h.saw_mark = fc.has_marked
				h.ret_x = controller_send_key_event(h.ctl, make_raw_char_event("x", 0x07, 0))
				if !h.ret_x {
					_ = fake_client_apply_passed_key(fc, "x")
				}
			},
			on_client_call_user = &h,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer release_controller(ctl)
		h.ctl = ctl
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		testing.expect(t, send_ascii_string(ctl, "ai"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		h.arm_undo_fail = true
		testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace, mods = {.Control}}))
		testing.expect(t, entry.undo_indeterminate)
		testing.expect(t, fc.has_marked)
		fc.config.throw_on_marked_range = false

		dropped_before := st.queued_keys_dropped_close
		h.arm_close = true
		controller_will_close(ctl)
		testing.expect(t, h.fired)
		testing.expect(t, h.saw_mark)
		testing.expect(t, h.ret_x)
		testing.expect_value(t, st.queued_keys_dropped_close, dropped_before + 1)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "前。あい")
	}

	// 3. session_start_check called while activating (and while a deferred .Activate is queued)
	//    must defer cleanly into entry.deferred instead of returning false on !entry.active.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.sel_start_u16 = 0
		fc.sel_len_u16 = 2
		fc.first_rect = Rect{x = 100, y = 200, w = 10, h = 20}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		defer { controller_will_close(ctl); release_controller(ctl) }
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		entry, _ := session_table_lookup(st, id)

		// 3a: While activating (active == false, activating == true).
		testing.expect(t, !entry.active)
		entry.activating = true
		entry.pending_active = true
		testing.expect(t, session_start_check(st, id, &c))
		testing.expect_value(t, entry.deferred.len, 1)
		testing.expect_value(t, entry.deferred.items[entry.deferred.head].kind, Deferred_Event_Kind.Start_Check)
		entry.activating = false
		_ = deferred_queue_clear(&entry.deferred)
		entry.pending_active = false

		// 3b: While in_flight > 0 with a deferred .Activate queued (active == false, pending_active == true).
		begin_entry_callback(entry)
		session_activate(st, id, &c)
		testing.expect(t, !entry.active)
		testing.expect(t, entry.pending_active)
		testing.expect(t, session_start_check(st, id, &c))
		testing.expect_value(t, entry.deferred.len, 2)
		gc_buf: Client
		gc := guarded_client(entry, &c, &gc_buf)
		finish_entry_callback(st, entry, gc)
		testing.expect(t, entry.active)
		testing.expect_value(t, entry.deferred.len, 0)
		// Start_Check ran after Activate: with no model configured, fix opened its notice cleanly.
		testing.expect(t, fix_is_open(entry))
		fix_end_session(st, entry)
	}
}

// Regression tests for core/keyqueue integration edge cases:
// 1. Secure input turning on while paused with only queued keys wipes keys, runs
//    enter_secure_if_needed_entry, and leaves entry.in_flight == 0.
// 2. Full lifecycle queue (DEFERRED_EVENT_CAP) does not mutate pending_active on rejected Deactivate.
@(test)
test_keyqueue_secure_after_pause_and_full_lifecycle_pending_active :: proc(t: ^testing.T) {
	md := build_reent_mock_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_reent_clock_ns = 10_000_000_000
	g_reent_secure = false
	st.now_mono_ns = reent_clock_hook
	st.is_secure_input = reent_secure_hook
	defer { g_reent_secure = false }

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer { controller_will_close(ctl); release_controller(ctl) }
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	controller_activate(ctl)
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return

	// Case 1: Paused queue containing only keys (in_flight == 0, len == 2) + secure input.
	deferred_queue_store_push(&entry.deferred, Deferred_Event{kind = .Key, raw_key = Raw_Key_Event{is_direct = true, direct_key = engine.Key{kind = .Char, r = 'a'}}})
	deferred_queue_store_push(&entry.deferred, Deferred_Event{kind = .Key, raw_key = Raw_Key_Event{is_direct = true, direct_key = engine.Key{kind = .Char, r = 'i'}}})
	g_reent_secure = true
	testing.expect(t, enter_secure_if_needed(st, id, &c))
	testing.expect_value(t, entry.in_flight, 0)
	testing.expect_value(t, entry.deferred.len, 0)
	testing.expect_value(t, entry.deferred.key_count, 0)
	testing.expect_value(t, entry.queued_keys_dropped_secure, u64(2))
	testing.expect(t, entry.sess.comp.secure)
	g_reent_secure = false
	testing.expect(t, !enter_secure_if_needed(st, id, &c))

	// Case 2: Total queue completely full (DEFERRED_EVENT_CAP) -> rejected Deactivate keeps pending_active == true.
	begin_entry_callback(entry)
	for _ in 0 ..< DEFERRED_EVENT_CAP {
		deferred_queue_store_push(&entry.deferred, Deferred_Event{kind = .Commit})
	}
	testing.expect_value(t, entry.deferred.len, DEFERRED_EVENT_CAP)
	testing.expect(t, entry.pending_active)
	session_deactivate(st, id, &c)
	testing.expect(t, entry.pending_active)
	_ = deferred_queue_clear(&entry.deferred)
	gc_buf: Client
	gc := guarded_client(entry, &c, &gc_buf)
	finish_entry_callback(st, entry, gc)
	testing.expect_value(t, entry.in_flight, 0)
}

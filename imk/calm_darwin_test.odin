#+test
#+build darwin
package imk

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import "konbu:engine"
import "konbu:worker"

// Shared test helper: advance any armed calm pause deadline on `st` to `now` and poll.
@(private = "package")
fire_calm_pause_for_test :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized {
		return
	}
	now := current_time_ns(st)
	for _, e in st.entries {
		if e != nil && !e.closed && e.calm.pause_deadline_ns > 0 {
			e.calm.pause_deadline_ns = now
		}
	}
	session_calm_timer_poll(st)
}

// Shared test helper: advance any armed calm fallback deadline on `st` to `now` and poll.
@(private = "package")
fire_calm_fallback_for_test :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized {
		return
	}
	now := current_time_ns(st)
	for _, e in st.entries {
		if e != nil && !e.closed && e.calm.fallback_deadline_ns > 0 {
			e.calm.fallback_deadline_ns = now
		}
	}
	session_calm_timer_poll(st)
}

@(private = "file")
g_calm_clock_ns: i64

@(private = "file")
calm_test_clock :: proc() -> i64 {
	return g_calm_clock_ns
}

// ---------------------------------------------------------------------------
// Test 1: Key only appends (Romaji & Kana), non-final updates once from model,
//         last segment waits for follow-up segment or pause, converted text
//         never falls back to kana when more is typed, and Point 7 skips equal calls.
// ---------------------------------------------------------------------------
@(test)
test_calm_append_nonfinal_pause_and_no_fallback_to_kana :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_calm_clock_ns = 10_000_000_000
	st.now_mono_ns = calm_test_clock

	ctrl_m := Host_Mock_Ctrl{
		id               = 71,
		mode             = .Prefer_Hashi_All,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl_m)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key},
		initial_model_name = "calm-mock",
		use_context        = true,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "食べる", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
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
	controller_activate(ctl)
	entry, found := session_table_lookup(st, id)
	if !testing.expect(t, found) do return

	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	// 1. Type "hashi" key by key: each key only appends; no dictionary flicker ("橋") on keystroke!
	testing.expect(t, send_ascii_string(ctl, "h"))
	testing.expect_value(t, host_marked_text(&fc), "h")
	testing.expect(t, !st.calm_timer_armed)

	testing.expect(t, send_ascii_string(ctl, "a"))
	testing.expect_value(t, host_marked_text(&fc), "は")
	testing.expect(t, !st.calm_timer_armed)

	testing.expect(t, send_ascii_string(ctl, "shi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, st.calm_timer_armed)
	marks_after_hashi := fc.set_marked_calls

	// Model arrives with "箸", but "はし" is still the single unfinished last segment:
	// display stays "はし" (zero client calls!) until a second segment follows or typing pauses.
	testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect_value(t, fc.set_marked_calls, marks_after_hashi)
	testing.expect(t, st.calm_timer_armed)

	// 2. Typing pauses (CALM_PAUSE_MS): pause update converts last segment ONCE directly to "箸"!
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "箸")
	testing.expect_value(t, fc.set_marked_calls, marks_after_hashi + 1)
	testing.expect_value(t, entry.calm.pause_updates_drawn, u64(1))
	// Nothing more waiting -> timer disarmed!
	testing.expect(t, !st.calm_timer_armed)

	// 3. Typing more after converted text ("はし"): "箸" stays converted (never falls back to "はし"!),
	//    new kana follow at once.
	testing.expect(t, send_ascii_string(ctl, "ha"))
	testing.expect_value(t, host_marked_text(&fc), "箸は")
	testing.expect(t, send_ascii_string(ctl, "shi"))
	testing.expect_value(t, host_marked_text(&fc), "箸はし")

	// Model arrives for "はしはし": non-final segment [0,2) "箸" did not change -> NOT touched (0 client calls)!
	marks_before_model2 := fc.set_marked_calls
	testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
	testing.expect_value(t, host_marked_text(&fc), "箸はし")
	testing.expect_value(t, fc.set_marked_calls, marks_before_model2)

	// Pause converts the new last segment to "箸" -> "箸箸" (or model best).
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect(t, strings.has_prefix(host_marked_text(&fc), "箸"))
	testing.expect(t, host_marked_text(&fc) != "箸はし")
	testing.expect(t, !st.calm_timer_armed)

	// Calling pause poll again draws nothing (Point 6 & 7).
	marks_at_rest := fc.set_marked_calls
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, fc.set_marked_calls, marks_at_rest)

	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, !st.calm_timer_armed)

	// 4. Multi-segment typing without pausing: when a second segment follows, the model updates
	//    the first segment ONCE directly to "箸" while the new last segment stays kana ("箸はし")!
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はしはし")
	marks_pre_nf := fc.set_marked_calls
	testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
	testing.expect_value(t, host_marked_text(&fc), "箸はし")
	testing.expect_value(t, fc.set_marked_calls, marks_pre_nf + 1)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "食べる箸箸")
	testing.expect(t, !st.calm_timer_armed)
}

// ---------------------------------------------------------------------------
// Test 2: Late, missing, and failed model results — at most one non-pause update
//         per key, dictionary fallback on timeout/failure, no second change.
// ---------------------------------------------------------------------------
@(test)
test_calm_late_missing_and_failed_model :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	// (A) Missing model (no worker configured): non-final updates from dictionary in the key draw
	//     itself (1 draw, 0 second changes); last segment stays kana until pause.
	{
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()
		g_calm_clock_ns = 20_000_000_000
		st.now_mono_ns = calm_test_clock

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)

		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect_value(t, host_marked_text(&fc), "はし") // single segment stays kana
		testing.expect(t, send_ascii_string(ctl, "hashi"))
		// Now 2 segments ([0,2) 橋 + [2,4) 橋): without a model, non-final updates to "橋はし" in 1 draw!
		testing.expect_value(t, host_marked_text(&fc), "橋はし")

		// Pause converts the last segment from dictionary -> "橋橋".
		g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
		session_calm_timer_poll(st)
		testing.expect_value(t, host_marked_text(&fc), "橋橋")
		testing.expect(t, !st.calm_timer_armed)

		controller_will_close(ctl)
		release_controller(ctl)
	}

	// (B) Late model (gated past CALM_MODEL_FALLBACK_MS) and failed model (Always_Fail):
	{
		defer pump_main_runloop(0.02)
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()
		g_calm_clock_ns = 30_000_000_000
		st.now_mono_ns = calm_test_clock

		ctrl_m := Host_Mock_Ctrl{
			id               = 72,
			mode             = .Prefer_Hashi_All,
			rank_deadline_ms = 500,
			score_gate       = true,
		}
		key, slot := host_mock_register(&ctrl_m)
		defer host_mock_unregister(slot)

		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled            = true,
			initial_model      = worker.Model_Config{adapter = host_mock_adapter(500), dir = key},
			initial_model_name = "late-mock",
			use_context        = true,
		}))

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "食べる", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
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
		controller_activate(ctl)
		entry, _ := session_table_lookup(st, id)
		_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, rok)

		// Type "hashihashi" while model is gated: screen shows "はしはし" (no dict flicker on key!).
		testing.expect(t, send_ascii_string(ctl, "hashihashi"))
		testing.expect_value(t, host_marked_text(&fc), "はしはし")
		testing.expect(t, host_wait_score_entered(&ctrl_m, 2 * time.Second))

		// Advance clock past CALM_MODEL_FALLBACK_MS (80 ms): dictionary fallback updates non-final ONCE -> "橋はし".
		marks_before_fb := fc.set_marked_calls
		g_calm_clock_ns += CALM_MODEL_FALLBACK_MS * 1_000_000
		session_calm_timer_poll(st)
		testing.expect_value(t, host_marked_text(&fc), "橋はし")
		testing.expect_value(t, fc.set_marked_calls, marks_before_fb + 1)
		testing.expect_value(t, entry.calm.fallback_updates_drawn, u64(1))

		// Now release the late model (which prefers "箸箸"): it updates internal entry.sess,
		// but MUST NOT draw a second non-pause change for this generation!
		marks_after_fb := fc.set_marked_calls
		sync.mutex_lock(&ctrl_m.mu)
		ctrl_m.score_gate = false
		ctrl_m.score_released = true
		sync.cond_broadcast(&ctrl_m.cond)
		sync.mutex_unlock(&ctrl_m.mu)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "橋はし")
		testing.expect_value(t, fc.set_marked_calls, marks_after_fb)

		// When pause fires (or Return is pressed), the real model result "箸箸" takes effect!
		g_calm_clock_ns += (CALM_PAUSE_MS - CALM_MODEL_FALLBACK_MS) * 1_000_000
		session_calm_timer_poll(st)
		testing.expect_value(t, host_marked_text(&fc), "箸箸")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

		// Failed model result (Always_Fail): triggers immediate single dictionary non-final update -> "橋はし".
		sync.mutex_lock(&ctrl_m.mu)
		ctrl_m.mode = .Always_Fail
		sync.mutex_unlock(&ctrl_m.mu)
		testing.expect(t, send_ascii_string(ctl, "hashihashi"))
		testing.expect_value(t, host_marked_text(&fc), "はしはし")
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "橋はし")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "食べる橋橋")
	}
}

// ---------------------------------------------------------------------------
// Test 3: Backspace in shown kana and in converted text; Return, Space, arrows,
//         function keys, focus change, commit, and undo before the pause ends.
// ---------------------------------------------------------------------------
@(test)
test_calm_backspace_commit_space_undo_and_cancellation :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_calm_clock_ns = 40_000_000_000
	st.now_mono_ns = calm_test_clock

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "前", Fake_Client_Config{bundle_id = "com.apple.TextEdit", imk_range_mode = true}))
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
	controller_activate(ctl)
	entry, _ := session_table_lookup(st, id)

	// 1. Backspace in shown kana keeps earlier converted segment intact; Backspace in converted text
	//    reverts only that segment to its remaining raw kana (no new kanji appears).
	testing.expect(t, send_ascii_string(ctl, "hashihashi"))
	testing.expect_value(t, host_marked_text(&fc), "橋はし")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
	testing.expect_value(t, host_marked_text(&fc), "橋は")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
	// Real display_segs reverted unfixed "橋" to "はし" when tail popped; calm agrees and
	// pause after Backspace does NOT make new kanji appear!
	testing.expect_value(t, host_marked_text(&fc), "はし")
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
	testing.expect(t, !fc.has_marked)

	// Type "hashi", pause -> "橋" (converted), then Backspace in converted text -> "は"!
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
	testing.expect_value(t, host_marked_text(&fc), "は")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
	testing.expect(t, !fc.has_marked)
	testing.expect(t, !st.calm_timer_armed)

	// 2. Return BEFORE pause ends commits the real conversion ("橋"), and Undo restores cleanly
	//    (including imk_range_mode marked offset!).
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, st.calm_timer_armed)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect(t, !st.calm_timer_armed)
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "前橋")

	// Control+Backspace undo right after pre-pause Return!
	testing.expect(t, send_key(ctl, engine.Key{kind = .Undo}))
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "前橋")

	// 3. Space BEFORE pause ends takes the real conversion and opens Choose.
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, st.calm_timer_armed)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect(t, !st.calm_timer_armed)
	testing.expect(t, entry.sess.comp.mode == .Choose)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect_value(t, fake_client_text(&fc), "前橋")

	// 4. Unhandled passed key (Tab) BEFORE pause ends commits real conversion, cancels pause timer,
	//    and then goes to the client (so real client inserts "\t" after "橋" instead of replacing it).
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, st.calm_timer_armed)
	testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\t", KEYCODE_TAB)))
	testing.expect(t, !st.calm_timer_armed)
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "前橋橋")
	testing.expect(t, fake_client_apply_passed_key(&fc, "\t"))
	testing.expect_value(t, fake_client_text(&fc), "前橋橋\t")

	// 5. Commit by client (commitComposition:) and focus change (deactivateServer:) cancel timer
	//    and commit real conversion.
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, st.calm_timer_armed)
	controller_commit(ctl)
	testing.expect(t, !st.calm_timer_armed)
	testing.expect_value(t, fake_client_text(&fc), "前橋橋\t橋")

	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, st.calm_timer_armed)
	controller_deactivate(ctl)
	testing.expect(t, !st.calm_timer_armed)
	testing.expect_value(t, fake_client_text(&fc), "前橋橋\t橋橋")
}

// ---------------------------------------------------------------------------
// Test 4: English previews (Point 5) — no short appearance of "maker" while
//         typing "makeru", pause shows "maker", appending "s" stays "makers",
//         and Return before pause commits "maker".
// ---------------------------------------------------------------------------
@(test)
test_calm_english_no_short_appearance_and_pause :: proc(t: ^testing.T) {
	eng, eerr := engine.init({})
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_calm_clock_ns = 50_000_000_000
	st.now_mono_ns = calm_test_clock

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
	controller_activate(ctl)

	// 1. Typing "makeru" continuously: "maker" NEVER appears in client marked text!
	saw_maker := false
	for ch in "makeru" {
		testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
		if host_marked_text(&fc) == "maker" {
			saw_maker = true
		}
		g_calm_clock_ns += 90 * 1_000_000
		session_calm_timer_poll(st)
		if host_marked_text(&fc) == "maker" {
			saw_maker = true
		}
	}
	testing.expect(t, !saw_maker, "unambiguous prefix 'maker' must not flash while typing 'makeru'")
	testing.expect_value(t, host_marked_text(&fc), "まける")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// 2. Typing "maker" and pausing shows "maker" ONCE; typing "s" keeps "makers"!
	for ch in "maker" {
		testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
	}
	testing.expect_value(t, host_marked_text(&fc), "まけr")
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "maker")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = 's', latin = 's'}))
	testing.expect_value(t, host_marked_text(&fc), "makers")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "makers ")

	// 3. Typing "maker" and pressing Return BEFORE pause commits "maker" immediately!
	for ch in "maker" {
		testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
	}
	testing.expect_value(t, host_marked_text(&fc), "まけr")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "makers maker ")
}

// ---------------------------------------------------------------------------
// Test 4b: Ambiguous English decision ("make" -> "makeru") with English context
//          and Ready model: neither "make" nor "maker" may flash while typing
//          "makeru" at 90 ms/key, while pausing on "make" shows "make" once and
//          Return before pause commits "make".
// ---------------------------------------------------------------------------
@(test)
test_calm_ambiguous_english_model_decision_no_flash :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"まけ", "負け", 3, 3, 2000},
		{"まけ", "負", 3, 3, 2600},
		{"まける", "負ける", 3, 3, 2000},
		{"まける", "巻ける", 3, 3, 2500},
		{"ま", "ま", 3, 3, 2500},
	}
	extra_romaji := [?]Test_Romaji_Rule{
		{"ma", "ま", ""},
		{"ke", "け", ""},
		{"ru", "る", ""},
	}
	md := build_test_mock_dict(extra_entries[:], extra_romaji[:])
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_calm_clock_ns = 55_000_000_000
	st.now_mono_ns = calm_test_clock

	ctrl_en := Host_Mock_Ctrl{
		id               = 74,
		mode             = .English_Context,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl_en)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key},
		initial_model_name = "calm-en-mock",
		use_context        = true,
	}))

	fc_en: Fake_Client
	testing.expect(t, fake_client_init(&fc_en, "I want to ", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc_en)
	c_en := fake_client_table(&fc_en)

	ctl_en := create_controller_for_test()
	if !testing.expect(t, ctl_en != nil) do return
	defer {
		controller_will_close(ctl_en)
		release_controller(ctl_en)
	}
	id_en := controller_session_id(ctl_en)
	testing.expect(t, session_set_client_override(st, id_en, &c_en))
	controller_activate(ctl_en)
	entry_en, _ := session_table_lookup(st, id_en)
	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	saw_en_flash := false
	for ch in "makeru" {
		testing.expect(t, send_key(ctl_en, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
		if host_marked_text(&fc_en) == "make" || host_marked_text(&fc_en) == "maker" {
			saw_en_flash = true
		}
		if entry_en.active_ticket != 0 || entry_en.english_pending_valid || entry_en.sess.comp.held {
			testing.expect(t, pump_entry_idle(entry_en, 2 * time.Second))
		} else {
			pump_main_runloop(0.002)
		}
		if host_marked_text(&fc_en) == "make" || host_marked_text(&fc_en) == "maker" {
			saw_en_flash = true
		}
		g_calm_clock_ns += 90 * 1_000_000
		session_calm_timer_poll(st)
		if host_marked_text(&fc_en) == "make" || host_marked_text(&fc_en) == "maker" {
			saw_en_flash = true
		}
	}
	// Point 6: while typing "makeru" at 90ms intervals (< CALM_PAUSE_MS), no pause fires so
	// zero ENGLISH_ROUND calls are wasted on intermediate prefixes and nothing flashes!
	testing.expect_value(t, ctrl_en.english_score_calls, 0)
	testing.expect(t, !saw_en_flash, "ambiguous 'make' or 'maker' must not flash while typing 'makeru'")
	testing.expect_value(t, host_marked_text(&fc_en), "まける")
	testing.expect(t, send_key(ctl_en, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl_en, engine.Key{kind = .Escape}))

	// Typing "make" + calm pause launches ENGLISH_ROUND once and shows "make" once; Enter commits "make".
	for ch in "make" {
		testing.expect(t, send_key(ctl_en, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
	}
	testing.expect(t, pump_entry_idle(entry_en, 2 * time.Second))
	testing.expect_value(t, host_marked_text(&fc_en), "まけ")
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect(t, pump_entry_idle(entry_en, 2 * time.Second))
	testing.expect(t, ctrl_en.english_score_calls >= 1, "model ENGLISH_ROUND must run at calm pause for 'make'")
	testing.expect_value(t, host_marked_text(&fc_en), "make")
	testing.expect(t, send_key(ctl_en, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc_en), "I want to make ")

	// Before calm pause, Return commits Japanese without waiting for an English decision.
	for ch in "make" {
		testing.expect(t, send_key(ctl_en, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
	}
	testing.expect(t, pump_entry_idle(entry_en, 2 * time.Second))
	testing.expect_value(t, host_marked_text(&fc_en), "まけ")
	testing.expect(t, send_key(ctl_en, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc_en), "I want to make 負け")
}

// ---------------------------------------------------------------------------
// Test 5: Dead session, secure input, client refusing updates, and real
//         wall-clock dispatch timer firing cleanly.
// ---------------------------------------------------------------------------
@(test)
test_calm_dead_session_secure_refusing_client_and_real_timer :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_calm_clock_ns = 60_000_000_000
	st.now_mono_ns = calm_test_clock

	// 1. Dead session: closing controller disarms timer and polling never touches freed session or client.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)

		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, st.calm_timer_armed)
		marks_before := fc.set_marked_calls

		controller_will_close(ctl)
		release_controller(ctl)
		testing.expect(t, !st.calm_timer_armed)

		g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000 * 2
		session_calm_timer_poll(st)
		testing.expect_value(t, fc.set_marked_calls, marks_before)
	}

	// 2. Client refusing pause update (`throw_on_set_marked = true`):
	//    must not advance calm state to refused text, must not crash, and recovers once client allows updates.
	{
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
		controller_activate(ctl)
		entry, _ := session_table_lookup(st, id)

		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect_value(t, host_marked_text(&fc), "はし")

		fc.config.throw_on_set_marked = true
		g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
		session_calm_timer_poll(st)
		// Client refused: still shows "はし", last_marked invalidated, calm did not pretend "橋" was drawn.
		testing.expect_value(t, host_marked_text(&fc), "はし")
		testing.expect(t, !entry.has_last_marked)
		testing.expect_value(t, entry.calm.pause_updates_drawn, u64(0))

		// Re-enable client updates -> Space still works cleanly and displays real conversion "橋".
		fc.config.throw_on_set_marked = false
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect_value(t, host_marked_text(&fc), "橋")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "橋")
	}

	// 3. Secure input cancels pause timer immediately and never fires afterwards.
	{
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
		controller_activate(ctl)

		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, st.calm_timer_armed)
		st.is_secure_input = proc() -> bool { return true }
		defer { st.is_secure_input = nil }
		testing.expect(t, !send_key(ctl, engine.Key{kind = .Char, r = 'a'}))
		testing.expect(t, !st.calm_timer_armed)
		testing.expect_value(t, fake_client_text(&fc), "橋")
	}

	// 4. Real wall-clock dispatch timer (`now_mono_ns == nil`, short 25 ms pause):
	//    verifies libdispatch main-queue timer actually fires without manual poll.
	{
		st.now_mono_ns = nil
		st.calm_pause_ns = 25 * 1_000_000
		defer { st.calm_pause_ns = CALM_PAUSE_MS * 1_000_000 }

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
		controller_activate(ctl)

		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect_value(t, host_marked_text(&fc), "はし")
		testing.expect(t, st.calm_timer_armed)

		dl := time.tick_add(time.tick_now(), 500 * time.Millisecond)
		for host_marked_text(&fc) != "橋" && time.tick_diff(time.tick_now(), dl) > 0 {
			pump_main_runloop(0.005)
		}
		testing.expect_value(t, host_marked_text(&fc), "橋")
		testing.expect(t, !st.calm_timer_armed)
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "橋")
	}
}

// ---------------------------------------------------------------------------
// Test 6: Kana mode + voicing, next-key timer cancellation, arrows/word columns
//         before pause, automatic long-text cap commit, Point 7 selection check,
//         ambiguous English prefix ("make" -> "makeru"), and classic mode quiet.
// ---------------------------------------------------------------------------
@(test)
test_calm_kana_voicing_arrows_cap_selection_and_classic :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_calm_clock_ns = 70_000_000_000
	st.now_mono_ns = calm_test_clock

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
	controller_activate(ctl)
	entry, _ := session_table_lookup(st, id)

	// 1. Next key cancels pause timer: advance 3/4 of the pause, press the next key,
	//    advance half of it -> the old deadline does NOT fire!
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, st.calm_timer_armed)
	g_calm_clock_ns += CALM_PAUSE_MS * 750_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, send_ascii_string(ctl, "h"))
	testing.expect_value(t, host_marked_text(&fc), "はしh")
	g_calm_clock_ns += CALM_PAUSE_MS * 500_000 // 5/4 of the pause since 'i', only 1/2 since 'h'
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "はしh")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// 2. Kana mode append + pause, arrows & word columns (Option+Space) before pause.
	controller_set_mode(ctl, INPUT_MODE_KANA)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("f", 0x03))) // は
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("d", 0x02))) // し
	testing.expect_value(t, host_marked_text(&fc), "はし")
	// Arrow Left before pause immediately syncs to real conversion ("橋") and disarms timer.
	testing.expect(t, send_key(ctl, engine.Key{kind = .Left}))
	testing.expect(t, !st.calm_timer_armed)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// Option+Space (word columns) before pause opens Choose on real conversion ("橋橋").
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	testing.expect(t, send_ascii_string(ctl, "hashihashi"))
	testing.expect_value(t, host_marked_text(&fc), "橋はし")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space, mods = {.Option}}))
	testing.expect(t, !st.calm_timer_armed)
	testing.expect(t, entry.sess.comp.mode == .Choose)
	testing.expect_value(t, host_marked_text(&fc), "橋橋")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// 3. Point 7: identical text + identical selection skips client call;
	//    identical text + different selection (Choose highlight) DOES call client!
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, host_marked_text(&fc), "はし")
	marks_before_esc := fc.set_marked_calls
	// First Escape in live Edit shows raw kana "はし", identical to what client already has!
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect_value(t, fc.set_marked_calls, marks_before_esc)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// Pause converts "はし" -> "橋" (caret sel {1,0}); Space enters Choose (same text "橋",
	// selection changes to focused segment {0,1}) -> MUST call client!
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	marks_before_space := fc.set_marked_calls
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect_value(t, fc.set_marked_calls, marks_before_space + 1)
	testing.expect_value(t, fc.sel_len_u16, u32(1))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// 4. Automatic commit of long text (> 40 kana cap): commits real conversion prefix and
	//    keeps remaining calm tail valid without losing or duplicating text.
	for _ in 0 ..< 22 {
		testing.expect(t, send_ascii_string(ctl, "hashi"))
	}
	testing.expect(t, fc.insert_text_calls >= 1)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	expected_long := strings.repeat("橋", 22)
	defer delete(expected_long)
	testing.expect_value(t, fake_client_text(&fc), expected_long)

	// 5. Classic mode stays unchanged: no calm timers armed, raw kana in Edit, Space converts immediately.
	session_toggle_live(st, id, &c)
	testing.expect(t, !entry.sess.comp.live)
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect(t, !st.calm_timer_armed)
	testing.expect_value(t, host_marked_text(&fc), "はし")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
}

// ---------------------------------------------------------------------------
// Test 7: Post-pause model results (Japanese and ambiguous English) arriving
//         after CALM_PAUSE_MS must update the client to the full real conversion
//         so the displayed text at rest always agrees with what Return commits.
// ---------------------------------------------------------------------------
@(test)
test_calm_post_pause_model_results_jp_and_english :: proc(t: ^testing.T) {
	// (A) Japanese model result arriving after CALM_PAUSE_MS:
	//     Pause draws dict conversion ("橋"); late model result arrives with "箸"
	//     and updates display immediately so Return commits the exact shown text.
	{
		md, eng, ok := build_hashi_test_engine()
		if !testing.expect(t, ok) do return
		defer {
			engine.destroy(&eng)
			test_mock_dict_destroy(&md)
		}

		defer pump_main_runloop(0.02)
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()
		g_calm_clock_ns = 80_000_000_000
		st.now_mono_ns = calm_test_clock

		ctrl_m := Host_Mock_Ctrl{
			id               = 75,
			mode             = .Prefer_Hashi_All,
			rank_deadline_ms = 500,
			score_gate       = true,
		}
		key, slot := host_mock_register(&ctrl_m)
		defer host_mock_unregister(slot)

		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled            = true,
			initial_model      = worker.Model_Config{adapter = host_mock_adapter(500), dir = key},
			initial_model_name = "post-pause-jp-mock",
			use_context        = true,
		}))

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "食べる", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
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
		controller_activate(ctl)
		entry, _ := session_table_lookup(st, id)
		_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, rok)

		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect_value(t, host_marked_text(&fc), "はし")
		testing.expect(t, host_wait_score_entered(&ctrl_m, 2 * time.Second))

		// Typing pause elapses before the model finishes -> pause draws dictionary "橋".
		g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
		session_calm_timer_poll(st)
		testing.expect_value(t, host_marked_text(&fc), "橋")
		testing.expect(t, !st.calm_timer_armed)
		revs_before := entry.model_revisions
		applied_before := st.model_results_applied

		// Release the model after CALM_PAUSE_MS: real conversion switches to "箸",
		// client display MUST update immediately to "箸" so Return commits what is shown.
		sync.mutex_lock(&ctrl_m.mu)
		ctrl_m.score_gate = false
		ctrl_m.score_released = true
		sync.cond_broadcast(&ctrl_m.cond)
		sync.mutex_unlock(&ctrl_m.mu)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "箸")
		testing.expect(t, !st.calm_timer_armed)
		testing.expect_value(t, entry.model_revisions, revs_before + 1)
		testing.expect_value(t, st.model_results_applied, applied_before + 1)

		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "食べる箸")
	}

	// (B) Ambiguous English decision arriving after CALM_PAUSE_MS:
	//     Pause draws Japanese dict conversion ("負け"); late ENGLISH_ROUND/ENGLISH_BASE_ROUND
	//     decides prefer_en == true and updates display immediately to "make".
	{
		extra_entries := [?]Test_Dict_Entry{
			{"まけ", "負け", 3, 3, 2000},
			{"まけ", "負", 3, 3, 2600},
			{"ま", "ま", 3, 3, 2500},
		}
		extra_romaji := [?]Test_Romaji_Rule{
			{"ma", "ま", ""},
			{"ke", "け", ""},
		}
		md := build_test_mock_dict(extra_entries[:], extra_romaji[:])
		defer test_mock_dict_destroy(&md)

		eng, eerr := engine.init(md.view)
		if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
		defer engine.destroy(&eng)

		defer pump_main_runloop(0.02)
		testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
		defer runtime_destroy()
		st := runtime_table()
		g_calm_clock_ns = 85_000_000_000
		st.now_mono_ns = calm_test_clock

		ctrl_en := Host_Mock_Ctrl{
			id               = 76,
			mode             = .English_Context,
			rank_deadline_ms = 500,
			score_gate       = true,
		}
		key, slot := host_mock_register(&ctrl_en)
		defer host_mock_unregister(slot)

		testing.expect(t, session_table_configure_model(st, Model_Host_Config{
			enabled            = true,
			initial_model      = worker.Model_Config{adapter = host_mock_adapter(500), dir = key},
			initial_model_name = "post-pause-en-mock",
			use_context        = true,
		}))

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "I want to ", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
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
		controller_activate(ctl)
		entry, _ := session_table_lookup(st, id)
		_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
		testing.expect(t, rok)

		for ch in "make" {
			testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
		}
		testing.expect_value(t, host_marked_text(&fc), "まけ")
		testing.expect(t, host_wait_score_entered(&ctrl_en, 2 * time.Second))

		// Pause elapses before English rounds finish -> pause draws Japanese dict "負け".
		g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
		session_calm_timer_poll(st)
		testing.expect_value(t, host_marked_text(&fc), "負け")
		testing.expect(t, !st.calm_timer_armed)
		revs_before := entry.model_revisions
		applied_before := st.model_results_applied

		// Release worker after CALM_PAUSE_MS: ENGLISH_ROUND/ENGLISH_BASE_ROUND picks "make"
		// and MUST update the client immediately to "make".
		sync.mutex_lock(&ctrl_en.mu)
		ctrl_en.score_gate = false
		ctrl_en.score_released = true
		sync.cond_broadcast(&ctrl_en.cond)
		sync.mutex_unlock(&ctrl_en.mu)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, ctrl_en.english_score_calls >= 1)
		testing.expect_value(t, host_marked_text(&fc), "make")
		testing.expect(t, entry.calm.shown_english)
		testing.expect(t, !st.calm_timer_armed)
		testing.expect_value(t, entry.model_revisions, revs_before + 1)
		testing.expect_value(t, st.model_results_applied, applied_before + 1)

		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "I want to make ")
	}
}

// ---------------------------------------------------------------------------
// Test 8: Failed insert_text (rem_pending > 0) during sentence-end rollover
//         and automatic long-text cap commit must keep entry.calm synchronized
//         so retry recovery never renders stale spans from prior compositions.
// ---------------------------------------------------------------------------
@(test)
test_calm_rem_pending_failed_insert_recovery :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"あ", "あ", 3, 3, 2500},
		{"り", "り", 3, 3, 2500},
		{"が", "が", 3, 3, 2500},
		{"と", "と", 3, 3, 2500},
	}
	extra_romaji := [?]Test_Romaji_Rule{
		{"a", "あ", ""},
		{"ri", "り", ""},
		{"ga", "が", ""},
		{"to", "と", ""},
	}
	md := build_test_mock_dict(extra_entries[:], extra_romaji[:])
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_calm_clock_ns = 90_000_000_000
	st.now_mono_ns = calm_test_clock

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
	controller_activate(ctl)
	entry, _ := session_table_lookup(st, id)

	// (A) Sentence-end rollover with repeated failed insert_text until new reading length
	//     matches prior stale calm end (3 kana: "橋。" vs "ありが"), then recovery on "to".
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, send_ascii_string(ctl, "."))
	testing.expect_value(t, host_marked_text(&fc), "橋。")

	fc.config.throw_on_insert = true
	// Typing "ariga" triggers sentence-end rollover on 'a' and fails insert_text on all 5 keys;
	// new composition reaches reading == 3 ("ありが"), colliding with old sentence length 3.
	testing.expect(t, send_ascii_string(ctl, "ariga"))
	testing.expect(t, entry.sess.comp.pending_insert > 0)
	testing.expect_value(t, entry.sess.comp.reading, u16(3))
	testing.expect_value(t, host_marked_text(&fc), "橋。ありが")

	// Allow insert_text retry to succeed on "to": must render "ありがと" (never stale "橋がと"!).
	fc.config.throw_on_insert = false
	testing.expect(t, send_ascii_string(ctl, "to"))
	testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
	testing.expect_value(t, host_marked_text(&fc), "ありがと")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "橋。ありがと")

	// (B) Explicit Enter with failed insert_text (rem_pending > 0 && reading == 0):
	//     entry.calm must be cleared immediately, and recovery after length-2 collision is clean.
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	fc.config.throw_on_insert = true
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect(t, entry.sess.comp.pending_insert > 0)
	testing.expect_value(t, entry.sess.comp.reading, u16(0))
	testing.expect_value(t, len(entry.calm.segs), 0)
	testing.expect(t, send_ascii_string(ctl, "ari"))
	testing.expect(t, entry.sess.comp.pending_insert > 0)
	fc.config.throw_on_insert = false
	testing.expect(t, send_ascii_string(ctl, "ga"))
	testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
	testing.expect_value(t, host_marked_text(&fc), "ありが")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "橋。ありがと橋ありが")

	// (C) Automatic long-text cap commit with failed insert_text followed by recovery:
	//     no stale calm spans, no lost or duplicated text.
	for _ in 0 ..< 20 {
		testing.expect(t, send_ascii_string(ctl, "hashi"))
	}
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)

	// Fail insert_text on the cap-triggering keystrokes, then recover and finish.
	fc.config.throw_on_insert = true
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect(t, entry.sess.comp.pending_insert > 0)
	fc.config.throw_on_insert = false
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect_value(t, entry.sess.comp.pending_insert, u16(0))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))

	expected_tail := strings.repeat("橋", 22)
	defer delete(expected_tail)
	expected_all := strings.concatenate({"橋。ありがと橋ありが", expected_tail})
	defer delete(expected_all)
	testing.expect_value(t, fake_client_text(&fc), expected_all)
}

// ---------------------------------------------------------------------------
// Test 9: Backspace when engine merges a previously converted calm segment
//         with appended kana and then reverts the merged tail to raw kana
//         must revert the overlapping calm spans immediately on Backspace.
// ---------------------------------------------------------------------------
@(test)
test_calm_backspace_reverts_merged_display_tail :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"はしらな", "走らな", 3, 3, 1500},
		{"らな", "らな", 3, 3, 2500},
		{"ら", "ら", 3, 3, 2500},
		{"な", "な", 3, 3, 2500},
	}
	extra_romaji := [?]Test_Romaji_Rule{
		{"ra", "ら", ""},
		{"na", "な", ""},
	}
	md := build_test_mock_dict(extra_entries[:], extra_romaji[:])
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_calm_clock_ns = 95_000_000_000
	st.now_mono_ns = calm_test_clock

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
	controller_activate(ctl)
	entry, _ := session_table_lookup(st, id)

	// (A) Single merged segment: "hashi" -> pause -> "橋", then "rana" -> real display_segs merges
	//     into [0,4)"走らな" while calm shows "橋らな". Backspace reverts real to [0,3)"はしら":
	//     calm MUST immediately show "はしら" (not "橋ら"), timer disarmed, and Return commits "はしら".
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "橋")

	testing.expect(t, send_ascii_string(ctl, "rana"))
	testing.expect_value(t, host_marked_text(&fc), "橋らな")
	testing.expect_value(t, len(entry.sess.display_segs), 1)
	testing.expect_value(t, entry.sess.display_segs[0].start, u16(0))
	testing.expect_value(t, entry.sess.display_segs[0].end, u16(4))

	testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
	testing.expect_value(t, host_marked_text(&fc), "はしら")
	testing.expect(t, !st.calm_timer_armed)

	// Waiting CALM_PAUSE_MS must not change or revert anything.
	marks_after_bs := fc.set_marked_calls
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "はしら")
	testing.expect_value(t, fc.set_marked_calls, marks_after_bs)

	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "はしら")

	// (B) Earlier non-overlapping converted segment stays intact while merged tail reverts:
	//     "kyou" + "hashi" -> pause -> "今日橋", then "rana" -> real [0,3)"今日" + [3,7)"走らな",
	//     Backspace -> "今日はしら" immediately, Return commits "今日はしら".
	testing.expect(t, send_ascii_string(ctl, "kyouhashi"))
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect_value(t, host_marked_text(&fc), "今日橋")

	testing.expect(t, send_ascii_string(ctl, "rana"))
	testing.expect_value(t, host_marked_text(&fc), "今日橋らな")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Backspace}))
	testing.expect_value(t, host_marked_text(&fc), "今日はしら")
	testing.expect(t, !st.calm_timer_armed)

	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "はしら今日はしら")
}

// Control+H erases one typed kana in converted text and in the open list, never commits, and passes
// through when nothing is composed. Other Control keys still commit first.
@(test)
test_control_editing_keys :: proc(t: ^testing.T) {
	md, eng, ok := build_hashi_test_engine()
	if !testing.expect(t, ok) do return
	defer {
		engine.destroy(&eng)
		test_mock_dict_destroy(&md)
	}

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_calm_clock_ns = 10_000_000_000
	st.now_mono_ns = calm_test_clock

	ctrl_m := Host_Mock_Ctrl{
		id               = 71,
		mode             = .Prefer_Hashi_All,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl_m)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key},
		initial_model_name = "calm-mock",
		use_context        = true,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "食べる", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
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
	controller_activate(ctl)
	entry, found := session_table_lookup(st, id)
	if !testing.expect(t, found) do return

	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	ctrl_h :: proc(ctl: rawptr) -> bool {
		return controller_send_key_event(ctl, make_raw_char_event("\b", KEYCODE_H, NSEVENT_MOD_CONTROL))
	}
	testing.expect(t, !ctrl_h(ctl))
	testing.expect_value(t, fake_client_text(&fc), "食べる")

	for open_list in ([?]bool{false, true}) {
		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
		session_calm_timer_poll(st)
		testing.expect_value(t, host_marked_text(&fc), "箸")
		if open_list {
			testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
			testing.expect(t, entry.sess.comp.mode == .Choose)
		}
		testing.expect(t, ctrl_h(ctl))
		testing.expect_value(t, host_marked_text(&fc), "は")
		testing.expect_value(t, fake_client_text(&fc), "食べるは")
		testing.expect(t, ctrl_h(ctl))
		testing.expect_value(t, host_marked_text(&fc), "")
		testing.expect_value(t, fake_client_text(&fc), "食べる")
	}

	// The other editing keys: with nothing composed they pass and change nothing; composing, they act
	// like the arrows and Escape and never commit.
	ctrl :: proc(ctl: rawptr, kc: u16) -> bool {
		return controller_send_key_event(ctl, make_raw_char_event("\x01", kc, NSEVENT_MOD_CONTROL))
	}
	for kc in ([?]u16{KEYCODE_N, KEYCODE_P, KEYCODE_F, KEYCODE_B, KEYCODE_J, KEYCODE_K, KEYCODE_G}) {
		testing.expect(t, !ctrl(ctl, kc))
		testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\n", kc, NSEVENT_MOD_CONTROL | NSEVENT_MOD_SHIFT)))
		testing.expect_value(t, fake_client_text(&fc), "食べる")
	}
	testing.expect(t, send_ascii_string(ctl, "hashi"))
	testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
	g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	first := entry.sess.focused_cand
	testing.expect(t, ctrl(ctl, KEYCODE_N))
	testing.expect_value(t, entry.sess.focused_cand, first + 1)
	testing.expect(t, ctrl(ctl, KEYCODE_P))
	testing.expect_value(t, entry.sess.focused_cand, first)
	// Control+B shrinks the word from はし to は, Control+F extends it again; nothing is committed.
	testing.expect_value(t, len(entry.sess.display_segs), 1)
	testing.expect(t, ctrl(ctl, KEYCODE_B))
	testing.expect_value(t, len(entry.sess.display_segs), 2)
	testing.expect_value(t, entry.sess.display_segs[0].end, 1)
	testing.expect(t, ctrl(ctl, KEYCODE_F))
	testing.expect_value(t, entry.sess.display_segs[0].end, 2)
	testing.expect_value(t, entry.sess.comp.reading, 2)
	testing.expect(t, ctrl(ctl, KEYCODE_K))
	testing.expect(t, ctrl(ctl, KEYCODE_J))
	testing.expect(t, ctrl(ctl, KEYCODE_G))
	testing.expect(t, entry.sess.comp.mode != .Empty)
	testing.expect(t, len(host_marked_text(&fc)) > 0)
	for i := 0; i < 3 && entry.sess.comp.mode != .Empty; i += 1 {
		testing.expect(t, ctrl(ctl, KEYCODE_G))
	}
	testing.expect_value(t, fake_client_text(&fc), "食べる")

	// Down and Control+N open the list like Space, first candidate focused; the next one moves on.
	for use_ctrl in ([?]bool{false, true}) {
		testing.expect(t, send_ascii_string(ctl, "hashi"))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		g_calm_clock_ns += CALM_PAUSE_MS * 1_000_000
		session_calm_timer_poll(st)
		for want in ([?]int{0, 1}) {
			testing.expect(t, ctrl(ctl, KEYCODE_N) if use_ctrl else send_key(ctl, engine.Key{kind = .Down}))
			testing.expect(t, entry.sess.comp.mode == .Choose)
			testing.expect_value(t, entry.sess.focused_cand, want)
		}
		for i := 0; i < 4 && entry.sess.comp.mode != .Empty; i += 1 {
			testing.expect(t, ctrl(ctl, KEYCODE_G))
		}
		testing.expect_value(t, fake_client_text(&fc), "食べる")
	}

	for kana in ([?]bool{false, true}) {
		for pair in ([?]struct {
			kc: u16,
			kind: engine.Key_Kind,
		}{{KEYCODE_N, .Down}, {KEYCODE_P, .Up}, {KEYCODE_F, .Right}, {KEYCODE_B, .Left}, {KEYCODE_K, .Right}, {KEYCODE_J, .Left}, {KEYCODE_G, .Escape}}) {
			got, got_ok := translate_nsevent(make_raw_char_event("\x01", pair.kc, NSEVENT_MOD_CONTROL), kana)
			testing.expect(t, got_ok && got.kind == pair.kind)
			testing.expect(t, got.mods == ({.Shift} if pair.kc == KEYCODE_F || pair.kc == KEYCODE_B else {}))
			shifted, sh_ok := translate_nsevent(make_raw_char_event("\x01", pair.kc, NSEVENT_MOD_CONTROL | NSEVENT_MOD_SHIFT), kana)
			testing.expect(t, sh_ok && shifted.kind == .Pass_Mod)
		}
		key_h, h_ok := translate_nsevent(make_raw_char_event("\b", KEYCODE_H, NSEVENT_MOD_CONTROL), kana)
		testing.expect(t, h_ok && key_h == engine.Key{kind = .Backspace})
		for extra in ([?]type_of(NSEVENT_MOD_SHIFT){NSEVENT_MOD_SHIFT, NSEVENT_MOD_OPTION, NSEVENT_MOD_COMMAND}) {
			other, o_ok := translate_nsevent(make_raw_char_event("\b", KEYCODE_H, NSEVENT_MOD_CONTROL | extra), kana)
			testing.expect(t, o_ok && other.kind == .Pass_Mod)
		}
	}
}

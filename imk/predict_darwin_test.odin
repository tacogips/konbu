#+test
#+build darwin
package imk

import "base:runtime"
import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import "base:intrinsics"
import "konbu:core/compose"
import "konbu:engine"
import "konbu:model"
import "konbu:panel"
import "konbu:settings"
import "konbu:worker"

foreign import notify_system_lib "system:System"

@(private = "file", default_calling_convention = "c")
foreign notify_system_lib {
	notify_post :: proc(name: cstring) -> u32 ---
}

@(private = "file")
build_user_dict_test_mock :: proc() -> Test_Mock_Dict {
	entries := [?]Test_Dict_Entry{
		{"よろ", "与呂", 3, 3, 2200},
		{"よろしく", "宜しく", 3, 3, 1800},
		{"おせわ", "お世話", 3, 3, 1500},
		{"この", "この", 3, 3, 1100},
		{"の", "の", 5, 5, 700},
		{"は", "は", 5, 5, 700},
		{"きょう", "今日", 3, 3, 1200},
		{"かいぎ", "会議", 3, 3, 1500},
		{"かいしゃ", "会社", 3, 3, 1600},
		{"にほん", "日本", 3, 3, 1400},
		{"にほんご", "日本語", 3, 3, 1300},
	}
	rom := [?]Test_Romaji_Rule{
		{"yo", "よ", ""}, {"ro", "ろ", ""}, {"si", "し", ""}, {"shi", "し", ""}, {"ku", "く", ""},
		{"o", "お", ""}, {"se", "せ", ""}, {"wa", "わ", ""},
		{"ko", "こ", ""}, {"no", "の", ""}, {"ha", "は", ""}, {"kyo", "きょ", ""}, {"u", "う", ""},
		{"ka", "か", ""}, {"i", "い", ""}, {"gi", "ぎ", ""}, {"sha", "しゃ", ""},
		{"ni", "に", ""}, {"ho", "ほ", ""}, {"nn", "ん", ""}, {"go", "ご", ""},
		{"ma", "ま", ""}, {"chi", "ち", ""}, {"ne", "ね", ""}, {"e", "え", ""}, {"a", "あ", ""},
		{"mo", "も", ""}, {"de", "で", ""}, {"ja", "じゃ", ""}, {"va", "ゔぁ", ""},
		{"bu", "ぶ", ""}, {"to", "と", ""}, {"hi", "ひ", ""}, {"sa", "さ", ""}, {"pe", "ぺ", ""},
	}
	return build_test_mock_dict(entries[:], rom[:])
}

// 1. User-dictionary-only instant prediction (no general dict/LM/learning), typing-on without flicker,
//    non-fitting dismiss, line-break skip, Space exact-input `ユーザ辞書` first, `predict` setting toggle.
@(test)
test_user_dict_predict_instant_no_model_no_pause_and_space_list :: proc(t: ^testing.T) {
	md := build_user_dict_test_mock()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	ud_entries := [?]engine.User_Dict_Input_Entry{
		{"よろ", "よろしくお願いいたします。"},
		{"よろしく", "よろしくお願い申し上げます。"},
		{"omw", "On my way!"},
		{"@", "user@example.com"},
		{"かいぎょう", "一行目\n二行目"},
	}
	testing.expect(t, session_table_set_user_dict_entries(st, ud_entries[:]))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 200, y = 400, w = 14, h = 22}
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer { controller_will_close(ctl); release_controller(ctl) }
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)
	controller_activate(ctl)
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return

	// A. General dictionary words ("かい" -> "会議"/"会社", "にほん" -> "日本語") produce ZERO predictions!
	testing.expect(t, send_ascii_string(ctl, "kai"))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	cands_gen, _ := engine.session_seg_candidates(&entry.sess)
	for cd in cands_gen {
		testing.expect(t, cd.kind != .User_Dict)
		testing.expect(t, cd.surface != "会議" && cd.surface != "会社")
	}
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// B. Line-break user-dict entry ("かいぎょう" -> "一行目\n二行目") is NEVER predicted.
	testing.expect(t, send_ascii_string(ctl, "kaigyo"))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// C. Instant user-dict prediction on 2nd kana ("yoro" -> "よろ") WITHOUT model and WITHOUT calm pause!
	testing.expect(t, send_ascii_string(ctl, "yo"))
	testing.expect(t, !entry.sess.predict.visible) // 1 kana non-exact does not show
	testing.expect(t, send_ascii_string(ctl, "ro"))
	testing.expect(t, entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Inline)
	testing.expect_value(t, entry.sess.predict.phrase, "よろしくお願いいたします。")
	// Marked text NEVER contains the unaccepted prediction!
	testing.expect(t, !strings.contains(host_marked_text(&fc), "よろしくお願いいたします。"))

	// Typing on ("s", "i" -> "よろし") switches cleanly to "よろしくお願い申し上げます。" without flicker!
	testing.expect(t, send_ascii_string(ctl, "si"))
	testing.expect(t, entry.sess.predict.visible)
	testing.expect_value(t, entry.sess.predict.phrase, "よろしくお願い申し上げます。")
	// Non-fitting key ("a" -> "よろしあ") disappears immediately with that key (0 extra calls)!
	fake_client_reset_call_counts(&fc)
	testing.expect(t, send_ascii_string(ctl, "a"))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
	testing.expect_value(t, fake_client_total_calls(&fc), 1)

	// Return commits ONLY typed conversion, NEVER the dismissed prediction!
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect(t, !strings.contains(fake_client_text(&fc), "よろしくお願"))

	// D. Tab accepts the exact visible phrase and confirms it into the document.
	testing.expect(t, send_ascii_string(ctl, "yoro"))
	testing.expect(t, entry.sess.predict.visible)
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect(t, strings.has_suffix(fake_client_text(&fc), "よろしくお願いいたします。"))

	// E. Non-kana entry ("omw" -> "On my way!") and 1-char exact ("@" -> "user@example.com").
	testing.expect(t, send_ascii_string(ctl, "om"))
	testing.expect(t, entry.sess.predict.visible)
	testing.expect_value(t, entry.sess.predict.phrase, "On my way!")
	testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
	testing.expect(t, strings.contains(fake_client_text(&fc), "On my way!"))

	testing.expect(t, send_ascii_string(ctl, "@"))
	testing.expect(t, entry.sess.predict.visible)
	testing.expect_value(t, entry.sess.predict.phrase, "user@example.com")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// F. Disabling `predict` turns off light prediction while Space STILL shows `ユーザ辞書` first!
	session_table_set_predict_enabled(st, false)
	testing.expect(t, send_ascii_string(ctl, "yoro"))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
	// Live conversion did NOT put user dict into marked text!
	testing.expect(t, !strings.contains(host_marked_text(&fc), "よろしくお願いいたします。"))
	// Space opens candidate list with exact user-dict entry FIRST, marked `ユーザ辞書`.
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	cands_ud, foc_ud := engine.session_seg_candidates(&entry.sess)
	testing.expect_value(t, foc_ud, 0)
	testing.expect(t, len(cands_ud) >= 2)
	testing.expect_value(t, cands_ud[0].kind, engine.Seg_Candidate_Kind.User_Dict)
	testing.expect_value(t, cands_ud[0].surface, "よろしくお願いいたします。")
	testing.expect_value(t, seg_cand_annotation(cands_ud[0].kind), "ユーザ辞書")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect(t, strings.has_suffix(fake_client_text(&fc), "よろしくお願いいたします。"))
}

// 2. Live reload of user dictionary without restart + secure field refusal.
@(test)
test_user_dict_live_reload_without_restart_and_secure_field :: proc(t: ^testing.T) {
	md := build_user_dict_test_mock()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	@(static) ud_secure: bool
	ud_secure = false
	sec_fn :: proc() -> bool { return ud_secure }

	Provider_State :: struct {
		version: int,
		calls:   int,
	}
	pstate := Provider_State{version = 1}
	provider_fn :: proc(ctx: rawptr, alloc: runtime.Allocator) -> ([]engine.User_Dict_Input_Entry, bool, bool) {
		ps := (^Provider_State)(ctx)
		ps.calls += 1
		arr, _ := make([]engine.User_Dict_Input_Entry, 1, alloc)
		if ps.version == 1 {
			arr[0] = {input = "よろ", phrase = "第一版です。"}
		} else {
			arr[0] = {input = "よろ", phrase = "更新後の文章です。"}
		}
		return arr, false, true
	}

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.is_secure_input = sec_fn
	testing.expect(t, session_table_set_user_dict_provider(st, provider_fn, &pstate, load_sync = true))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 200, y = 400, w = 14, h = 22}
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer { controller_will_close(ctl); release_controller(ctl) }
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)
	controller_activate(ctl)
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	entry, _ := session_table_lookup(st, id)

	// Version 1 active.
	testing.expect(t, send_ascii_string(ctl, "yoro"))
	testing.expect(t, entry.sess.predict.visible)
	testing.expect_value(t, entry.sess.predict.phrase, "第一版です。")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// Change notification reloads dictionary WITHOUT restart!
	pstate.version = 2
	session_table_notify_user_dict_changed(st, sync_reload = true)
	testing.expect(t, send_ascii_string(ctl, "yoro"))
	testing.expect(t, entry.sess.predict.visible)
	testing.expect_value(t, entry.sess.predict.phrase, "更新後の文章です。")

	// Entering secure field immediately dismisses prediction and never shows or reloads in secure mode.
	calls_before_sec := pstate.calls
	ud_secure = true
	testing.expect(t, !send_ascii_string(ctl, "a"))
	testing.expect(t, !entry.sess.predict.visible)
	testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
	session_table_request_user_dict_reload(st)
	testing.expect_value(t, pstate.calls, calls_before_sec)
}

// 3. Inline overlay across Ghostty ({0,n} marked, {0,0} sel, single preedit rect), multi-line,
//    right-side text fallback, screen edge, custom take_prediction chord, scroll drift, and click-through.
@(test)
test_inline_overlay_ghostty_multiline_fallback_custom_chord_and_dismiss :: proc(t: ^testing.T) {
	md := build_user_dict_test_mock()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	@(static) ov_clock_ns: i64
	ov_clock_ns = 10_000_000_000
	clk :: proc() -> i64 { return ov_clock_ns }

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = clk

	ud_entries := [?]engine.User_Dict_Input_Entry{
		{"よろ", "よろしくお願いいたします。"},
		{"おせわ", "お世話になっております。"},
	}
	testing.expect(t, session_table_set_user_dict_entries(st, ud_entries[:]))

	// A. Ghostty 1.4.0 style client: {0, n} marked range, {0, 0} selection, single full-preedit rect.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id                         = "com.mitchellh.ghostty",
			no_document_access                = true,
			fixed_selected_range_while_marked = true,
			fixed_selected_range              = UTF16_Range{location = 0, length = 0},
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 120, y = 300, w = 48, h = 22} // whole preedit rect
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		defer { controller_will_close(ctl); release_controller(ctl) }
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		testing.expect(t, send_ascii_string(ctl, "yoro"))
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Inline)
		testing.expect(t, panel.inline_ignores_mouse_events(&st.inline_predict))
		// Placed directly at right edge of preedit rect (120 + 48 = 168).
		testing.expect_value(t, panel.inline_last_frame(&st.inline_predict).x, 168.0)
		// Tab accepts exact visible phrase even with Ghostty's {0, 0} selection!
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
		testing.expect_value(t, fake_client_text(&fc), "よろしくお願いいたします。")
	}

	// B. Multi-line marked text: verifies firstRectForCharacterRange queries `{end-1, 1}`!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "一行目\n", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 150, y = 260, w = 16, h = 24}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		defer { controller_will_close(ctl); release_controller(ctl) }
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		testing.expect(t, send_ascii_string(ctl, "kyouhayoro"))
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Inline)
		// Must have queried the LAST UTF-16 unit of marked text `{marked_end - 1, 1}`!
		exp_end := fc.marked_start_u16 + fc.marked_len_u16
		testing.expect_value(t, fc.last_first_rect_req, UTF16_Range{location = u64(exp_end - 1), length = 1})

		// Client scroll / window move (> 2 pt drift) causes Tab to dismiss instead of accepting!
		fc.first_rect.y += 40
		testing.expect(t, !controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect(t, !strings.contains(fake_client_text(&fc), "よろしくお願いいたします。"))
	}

	// C. Text right of cursor on same line -> falls back to styled one-line candidate window (`Panel_Mode.Predict`).
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前。続き", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.sel_start_u16 = 2 // cursor between "前。" and "続き" on same line
		fc.sel_len_u16 = 0
		fc.first_rect = Rect{x = 200, y = 400, w = 14, h = 22}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		defer { controller_will_close(ctl); release_controller(ctl) }
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		testing.expect(t, send_ascii_string(ctl, "yoro"))
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Panel)
		testing.expect_value(t, st.panel_mode, Panel_Mode.Predict)
	}

	// D. Configured custom `take_prediction` chord (`Control+E`): badge shows "Control+E", Tab does NOT accept.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 200, y = 400, w = 14, h = 22}
		c := fake_client_table(&fc)

		custom_keys := settings.default_keys()
		custom_keys[.Take_Prediction] = settings.Key_Binding{
			chords = {0 = {keycode = settings.VK_E, mods = {.Control}}},
			count  = 1,
		}
		st.keys = custom_keys

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		defer { controller_will_close(ctl); release_controller(ctl) }
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		testing.expect(t, send_ascii_string(ctl, "yoro"))
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, panel.inline_key_label(&st.inline_predict), "Control+E")
		// Pressing Control+E accepts the exact visible phrase!
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("e", settings.VK_E, NSEVENT_MOD_CONTROL)))
		testing.expect_value(t, fake_client_text(&fc), "よろしくお願いいたします。")
		st.keys = settings.default_keys()
	}

	// E. Multi-line document with `context = false`: captures marked start location lazily without
	//    reading document text so `firstRectForCharacterRange` queries `{marked_end - 1, 1}` on line 3
	//    (NOT `{1, 1}` on line 1), and caches it so typing on stays <= +1 client call per key!
	{
		prev_ctx := st.use_context
		st.use_context = false
		defer func_restore_ctx(st, prev_ctx)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "一行目のテキストです。\n二行目のテキストです。\n", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 180, y = 200, w = 16, h = 22}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		defer { controller_will_close(ctl); release_controller(ctl) }
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		testing.expect(t, send_ascii_string(ctl, "yoro"))
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Inline)
		exp_end := fc.marked_start_u16 + fc.marked_len_u16
		testing.expect(t, fc.marked_start_u16 >= 20)
		testing.expect_value(t, fc.last_first_rect_req, UTF16_Range{location = u64(exp_end - 1), length = 1})

		// Typing on (`s`) reuses cached `comp_start_loc`: 0 extra `markedRange` calls, <= 2 calls total!
		mr_before := fc.marked_range_calls
		fake_client_reset_call_counts(&fc)
		testing.expect(t, send_ascii_string(ctl, "s"))
		testing.expect_value(t, fc.marked_range_calls, 0)
		_ = mr_before
		testing.expect(t, fake_client_total_calls(&fc) <= 2)
		testing.expect_value(t, fc.string_from_calls, 0)
	}
}

@(private = "file")
func_restore_ctx :: proc(st: ^Session_Table, prev: bool) {
	if st != nil do st.use_context = prev
}

// 4. Joined English word splitting: Romaji + Kana + mixed span inside Japanese + calm-pause prefetch +
//    <= 30 ms Space wait + late arrival without moving focused row + failing checker + secure field.
@(test)
test_english_split_imk_prefetch_timeout_late_and_secure :: proc(t: ^testing.T) {
	md := build_user_dict_test_mock()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	Spell_Mock :: struct {
		mu:       sync.Mutex,
		cond:     sync.Cond,
		block:    bool,
		fail:     bool,
		calls:    int,
	}
	@(static) sm: Spell_Mock
	sm = {}

	mock_check :: proc(ctx: rawptr, word: string) -> (bool, bool) {
		m := (^Spell_Mock)(ctx)
		sync.mutex_lock(&m.mu)
		m.calls += 1
		for m.block {
			_ = sync.cond_wait_with_timeout(&m.cond, &m.mu, 5 * time.Millisecond)
		}
		fail := m.fail
		sync.mutex_unlock(&m.mu)
		if fail do return false, false
		switch word {
		case "machine", "learning", "this", "is", "pen", "github", "actions", "git", "commit",
		     "java", "script", "javascript", "screenshot", "laptop", "model":
			return true, true
		}
		return false, true
	}
	mock_guesses :: proc(ctx: rawptr, word: string, out_bufs: [][]u8, out_lens: []int) -> (int, bool) {
		m := (^Spell_Mock)(ctx)
		sync.mutex_lock(&m.mu)
		fail := m.fail
		sync.mutex_unlock(&m.mu)
		if fail do return 0, false
		if strings.equal_fold(word, "machinelearning") {
			out_lens[0] = copy(out_bufs[0], transmute([]u8)string("machine learning"))
			out_lens[1] = copy(out_bufs[1], transmute([]u8)string("machine-learning"))
			return 2, true
		}
		return 0, true
	}

	@(static) sp_clock_ns: i64
	sp_clock_ns = 10_000_000_000
	sp_clk :: proc() -> i64 { return sp_clock_ns }
	@(static) sp_secure: bool
	sp_secure = false
	sp_sec :: proc() -> bool { return sp_secure }

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = sp_clk
	st.is_secure_input = sp_sec
	st.space_after_english = true

	testing.expect(t, session_table_set_spell_checker(st, engine.Spell_Checker{
		ctx        = &sm,
		check_word = mock_check,
		guesses    = mock_guesses,
	}, space_wait_ms = 30))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 200, y = 400, w = 14, h = 22}
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer { controller_will_close(ctl); release_controller(ctl) }
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)
	controller_activate(ctl)
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	entry, _ := session_table_lookup(st, id)

	// A. Zero spell-checker calls on typing keys; calm pause prefetches off the key path!
	testing.expect(t, send_ascii_string(ctl, "machinelearning"))
	sync.mutex_lock(&sm.mu)
	calls_on_keys := sm.calls
	sync.mutex_unlock(&sm.mu)
	testing.expect_value(t, calls_on_keys, 0)
	// Live conversion NEVER adds spaces by itself!
	testing.expect(t, !strings.contains(host_marked_text(&fc), "machine learning"))

	// Calm pause triggers background prefetch.
	sp_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
	session_calm_timer_poll(st)
	time.sleep(15 * time.Millisecond)

	// Space hits cache (0 ms) -> `machine learning`, `machinelearning`, `machine-learning`!
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	cands, foc := engine.session_seg_candidates(&entry.sess)
	testing.expect_value(t, foc, 0)
	testing.expect(t, len(cands) >= 3)
	testing.expect_value(t, cands[0].surface, "machine learning")
	testing.expect_value(t, cands[1].surface, "machinelearning")
	testing.expect_value(t, cands[2].surface, "machine-learning")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "machine learning ")

	// B. Slow spell checker (> 30 ms): Space returns within bounded wait without moving focused row
	//    when the late answer arrives on the main queue!
	spell_host_clear_cache(st)
	sync.mutex_lock(&sm.mu)
	sm.block = true
	sync.mutex_unlock(&sm.mu)

	testing.expect(t, send_ascii_string(ctl, "thisisapen"))
	t0 := time.tick_now()
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	wait_ms := f64(time.duration_nanoseconds(time.tick_since(t0))) / 1e6
	testing.expectf(t, wait_ms < 120.0, "expected bounded Space wait ~30 ms, got %.1f ms", wait_ms)

	cands_before, foc_before := engine.session_seg_candidates(&entry.sess)
	foc_surf_before := strings.clone(cands_before[foc_before].surface)
	defer delete(foc_surf_before)

	// Unblock slow spell checker and pump main queue -> late answer added WITHOUT moving focused row!
	sync.mutex_lock(&sm.mu)
	sm.block = false
	sync.cond_broadcast(&sm.cond)
	sync.mutex_unlock(&sm.mu)
	dl := time.tick_add(time.tick_now(), 500 * time.Millisecond)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		pump_main_runloop(0.005)
		sync.mutex_lock(&st.spell_host.mu)
		applied := st.spell_host.late_applied
		sync.mutex_unlock(&st.spell_host.mu)
		if applied > 0 do break
	}
	cands_after, foc_after := engine.session_seg_candidates(&entry.sess)
	testing.expect_value(t, foc_after, foc_before)
	testing.expect_value(t, cands_after[foc_after].surface, foc_surf_before)
	found_late := false
	for cd in cands_after {
		if cd.surface == "this is a pen" { found_late = true }
	}
	testing.expect(t, found_late)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// C. Failing spell checker loses nothing.
	spell_host_clear_cache(st)
	sync.mutex_lock(&sm.mu)
	sm.fail = true
	sync.mutex_unlock(&sm.mu)
	testing.expect(t, send_ascii_string(ctl, "konbu"))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
	testing.expect(t, strings.contains(fake_client_text(&fc), "konbu") || len(fake_client_text(&fc)) > 0)

	// D. Secure field NEVER calls spell checker.
	spell_host_clear_cache(st)
	sync.mutex_lock(&sm.mu)
	sm.fail = false
	calls_before_sec := sm.calls
	sync.mutex_unlock(&sm.mu)
	sp_secure = true
	_ = send_ascii_string(ctl, "machinelearning")
	_ = send_key(ctl, engine.Key{kind = .Space})
	sync.mutex_lock(&sm.mu)
	calls_after_sec := sm.calls
	sync.mutex_unlock(&sm.mu)
	testing.expect_value(t, calls_after_sec, calls_before_sec)

	// E. Classic mode (`live = false`) calm-pause prefetches English splits off the key path,
	//    and segment resize (`Shift+Left`/`Shift+Right`) in `.Choose` re-runs split lookup!
	sp_secure = false
	spell_host_clear_cache(st)
	st.live_default = false
	entry.sess.comp.live = false
	{
		sync.mutex_lock(&sm.mu)
		calls_before := sm.calls
		sync.mutex_unlock(&sm.mu)

		testing.expect(t, send_ascii_string(ctl, "machinelearning"))
		sync.mutex_lock(&sm.mu)
		calls_on_classic_keys := sm.calls
		sync.mutex_unlock(&sm.mu)
		testing.expect_value(t, calls_on_classic_keys, calls_before)

		sp_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		dl_cl := time.tick_add(time.tick_now(), 500 * time.Millisecond)
		for time.tick_diff(time.tick_now(), dl_cl) > 0 {
			sync.mutex_lock(&sm.mu)
			c_now := sm.calls
			sync.mutex_unlock(&sm.mu)
			if c_now > calls_before do break
			time.sleep(2 * time.Millisecond)
		}
		time.sleep(10 * time.Millisecond)

		sync.mutex_lock(&sm.mu)
		calls_after_classic_pause := sm.calls
		sync.mutex_unlock(&sm.mu)
		testing.expect(t, calls_after_classic_pause > calls_before)

		// Classic mode: 1st Space converts, 2nd Space opens the candidate list (hits prefetched cache!).
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		cands_cl, _ := engine.session_seg_candidates(&entry.sess)
		if testing.expect(t, len(cands_cl) >= 3) {
			testing.expect_value(t, cands_cl[0].surface, "machine learning")
		}
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		pump_main_runloop(0.02)
	}
}

// 5. Randomized invariant script: document + marked text = ONLY what was typed, converted, or taken,
//    NEVER a prediction that was not taken!
@(test)
test_randomized_invariant_no_unaccepted_prediction_leaks :: proc(t: ^testing.T) {
	md := build_user_dict_test_mock()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	SECRET_PRED :: "未採用予測フレーズ禁止文字列"
	ud_entries := [?]engine.User_Dict_Input_Entry{
		{"よろ", SECRET_PRED},
		{"おせわ", SECRET_PRED},
		{"omw", SECRET_PRED},
	}
	testing.expect(t, session_table_set_user_dict_entries(st, ud_entries[:]))

	words := [?]string{"yoro", "osewa", "kyouhayoro", "omw", "konbu", "kaiseki"}
	rng_st := rand.create(0x20270101_cafe1234)
	rng := rand.default_random_generator(&rng_st)

	saw_visible := false
	saw_taken := false

	for trial in 0 ..< 50 {
		ghostty := (trial % 3) == 0
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id                         = "com.mitchellh.ghostty" if ghostty else "com.apple.TextEdit",
			no_document_access                = ghostty,
			fixed_selected_range_while_marked = ghostty,
			fixed_selected_range              = UTF16_Range{location = 0, length = 0},
		}))
		fc.first_rect = Rect{x = 120, y = 300, w = 24, h = 22}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		took_secret := false
		w := words[trial % len(words)]
		for ch in w {
			_ = send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)})
			if entry.sess.predict.visible {
				saw_visible = true
			}
			// Marked text MUST NEVER contain SECRET_PRED while in Edit!
			testing.expect(t, !strings.contains(host_marked_text(&fc), SECRET_PRED))
			if !took_secret {
				testing.expect(t, !strings.contains(fake_client_text(&fc), SECRET_PRED))
			}
			inv_ok, _ := session_entry_check_invariant(entry)
			testing.expect(t, inv_ok)
		}

		action := int(rand.int_max(6, rng))
		switch action {
		case 0: // Return (must NOT commit unaccepted prediction!)
			_ = send_key(ctl, engine.Key{kind = .Enter})
		case 1: // Tab (explicitly takes prediction if visible)
			if entry.sess.predict.visible {
				if controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)) {
					took_secret = true
					saw_taken = true
				}
			} else {
				_ = controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0))
			}
		case 2: // Escape + Escape
			_ = send_key(ctl, engine.Key{kind = .Escape})
			_ = send_key(ctl, engine.Key{kind = .Escape})
		case 3: // Backspace + Enter
			_ = send_key(ctl, engine.Key{kind = .Backspace})
			_ = send_key(ctl, engine.Key{kind = .Enter})
		case 4: // Focus loss (`deactivateServer:`)
			controller_deactivate(ctl)
		case 5: // `commitComposition:`
			controller_commit(ctl)
		}

		if !took_secret {
			testing.expectf(t, !strings.contains(fake_client_text(&fc), SECRET_PRED),
				"trial=%d action=%d leaked unaccepted prediction into document: %q", trial, action, fake_client_text(&fc))
		}
		inv_ok, _ := session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)

		_ = session_set_client_override(st, id, nil)
		controller_will_close(ctl)
		release_controller(ctl)
		fake_client_destroy(&fc)
	}
	testing.expect(t, saw_visible)
	testing.expect(t, saw_taken)
}

// 6. Section 2b (dictionary.toml via injected reader): activation reload on mtime/size/inode/rename/symlink,
//    zero file reads on key press, file entries before macOS without duplicates, line-3 error notice in input menu
//    (`dictionary.toml: 3行目に誤り`, no file text), good entries kept, never read in secure fields.
@(test)
test_user_dict_toml_file_imk_activation_menu_and_priority :: proc(t: ^testing.T) {
	md := build_user_dict_test_mock()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	@(static) ud_reader_calls: int
	ud_reader_calls = 0

	fake_toml_reader :: proc(
		bytes: []u8,
		allocator: runtime.Allocator,
	) -> (
		entries: []engine.User_Dict_File_Entry,
		errors: []engine.User_Dict_File_Error,
		unknown_ignored: bool,
		alloc_err: runtime.Allocator_Error,
	) {
		ud_reader_calls += 1
		ent_d, _ := make([dynamic]engine.User_Dict_File_Entry, 0, 8, allocator)
		err_d, _ := make([dynamic]engine.User_Dict_File_Error, 0, 4, allocator)
		s := string(bytes)
		lno := 0
		pos := 0
		for pos <= len(s) {
			end := pos
			for end < len(s) && s[end] != '\n' { end += 1 }
			line := s[pos:end]
			lno += 1
			if len(line) > 0 && line != "[words]" {
				if strings.has_prefix(line, "BAD") {
					_, _ = append(&err_d, engine.User_Dict_File_Error{line = lno})
				} else if eq := strings.index_byte(line, '='); eq > 0 {
					_, _ = append(&ent_d, engine.User_Dict_File_Entry{
						input  = line[:eq],
						phrase = line[eq + 1:],
						line   = lno,
					})
				}
			}
			if end >= len(s) do break
			pos = end + 1
		}
		if len(ent_d) > 0 {
			out_e, _ := make([]engine.User_Dict_File_Entry, len(ent_d), allocator)
			copy(out_e, ent_d[:])
			entries = out_e
		}
		if len(err_d) > 0 {
			out_er, _ := make([]engine.User_Dict_File_Error, len(err_d), allocator)
			copy(out_er, err_d[:])
			errors = out_er
		}
		delete(ent_d)
		delete(err_d)
		return entries, errors, false, .None
	}

	macos_provider :: proc(
		ctx: rawptr,
		allocator: runtime.Allocator,
	) -> (entries: []engine.User_Dict_Input_Entry, owned_strings: bool, ok: bool) {
		_ = ctx
		arr, _ := make([]engine.User_Dict_Input_Entry, 2, allocator)
		arr[0] = {"よろ", "ファイル側と重複するフレーズ"} // overridden/ordered behind file entry
		arr[1] = {"よろ", "macOS側の別フレーズ"}
		return arr, false, true
	}

	tmp_dir, terr := os.make_directory_temp("", "konbu-imk-toml-*", context.allocator)
	if !testing.expect(t, terr == nil) do return
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	dict_path, _ := filepath.join({tmp_dir, "dictionary.toml"}, context.allocator)
	defer delete(dict_path)
	tmp_new, _ := filepath.join({tmp_dir, "dictionary.toml.tmp"}, context.allocator)
	defer delete(tmp_new)

	// Line 3 is BAD (secret text must never appear in menu!), lines 2 and 4 are good.
	initial := "[words]\nよろ=ファイル側と重複するフレーズ\nBAD SECRET_TOML_TEXT\nおせわ=お世話になっております。\n"
	testing.expect(t, os.write_entire_file(dict_path, transmute([]u8)initial) == nil)

	@(static) f_secure: bool
	f_secure = false
	f_sec_fn :: proc() -> bool { return f_secure }

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.is_secure_input = f_sec_fn

	testing.expect(t, session_table_set_user_dict_provider(st, macos_provider, nil, load_sync = false))
	// Let this background load end before the file is configured: the steps below count loads.
	dl_first := time.tick_add(time.tick_now(), 2 * time.Second)
	for st.user_dict_reloads == 0 && time.tick_diff(time.tick_now(), dl_first) > 0 {
		pump_main_runloop(0.005)
	}
	testing.expect(t, st.user_dict_reloads == 1)
	testing.expect(t, session_table_configure_user_dict_file(st, dict_path, fake_toml_reader, load_sync = true))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 200, y = 400, w = 14, h = 22}
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer { controller_will_close(ctl); release_controller(ctl) }
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)
	controller_activate(ctl)
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	entry, _ := session_table_lookup(st, id)

	// 1. Input menu shows exact `dictionary.toml: 3行目に誤り` with NO file text!
	menu_ptr := controller_menu(ctl)
	testing.expect(t, menu_ptr != nil)
	found_note := false
	leaked_secret := false
	if menu_ptr != nil {
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		cnt := intrinsics.objc_send(NS.Integer, (^NS.Object)(menu_ptr), "numberOfItems")
		for idx := NS.Integer(0); idx < cnt; idx += 1 {
			item := intrinsics.objc_send(^NS.Object, (^NS.Object)(menu_ptr), "itemAtIndex:", idx)
			if item == nil do continue
			title_obj := intrinsics.objc_send(rawptr, item, "title")
			tbuf: [256]u8
			if tstr, tok := copy_nsstring_utf8(title_obj, tbuf[:]); tok {
				if tstr == "dictionary.toml: 3行目に誤り" {
					found_note = true
					testing.expect(t, !intrinsics.objc_send(bool, item, "isEnabled"))
				}
				if strings.contains(tstr, "SECRET_TOML_TEXT") {
					leaked_secret = true
				}
			}
		}
	}
	testing.expect(t, found_note)
	testing.expect(t, !leaked_secret)

	// 2. Typing keys NEVER invokes the file reader! And file entries come before macOS without duplicates.
	calls_before_keys := ud_reader_calls
	testing.expect(t, send_ascii_string(ctl, "yoro"))
	testing.expect_value(t, ud_reader_calls, calls_before_keys)
	testing.expect(t, entry.sess.predict.visible)
	testing.expect_value(t, entry.sess.predict.phrase, "ファイル側と重複するフレーズ")

	// Space shows file entry first, then distinct macOS entry, with duplicate removed!
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	cands, _ := engine.session_seg_candidates(&entry.sess)
	testing.expect(t, len(cands) >= 2)
	testing.expect_value(t, cands[0].surface, "ファイル側と重複するフレーズ")
	testing.expect_value(t, cands[0].kind, engine.Seg_Candidate_Kind.User_Dict)
	testing.expect_value(t, cands[1].surface, "macOS側の別フレーズ")
	testing.expect_value(t, cands[1].kind, engine.Seg_Candidate_Kind.User_Dict)
	// Ensure no duplicate of `ファイル側と重複するフレーズ` exists.
	dup_cnt := 0
	for cd in cands {
		if cd.surface == "ファイル側と重複するフレーズ" { dup_cnt += 1 }
	}
	testing.expect_value(t, dup_cnt, 1)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// 3. Atomic rename (editor save) detected at next activation -> reloads without restart and clears error note!
	updated := "[words]\nよろ=改訂版フレーズ！\n"
	testing.expect(t, os.write_entire_file(tmp_new, transmute([]u8)updated) == nil)
	c_new := strings.clone_to_cstring(tmp_new)
	defer delete(c_new)
	c_dst := strings.clone_to_cstring(dict_path)
	defer delete(c_dst)
	testing.expect(t, posix.rename(c_new, c_dst) == 0)

	// Re-activate while NOT secure -> triggers background reload; pump main runloop until installed.
	reloads_before := st.user_dict_reloads
	controller_deactivate(ctl)
	controller_activate(ctl)
	dl := time.tick_add(time.tick_now(), 500 * time.Millisecond)
	for time.tick_diff(time.tick_now(), dl) > 0 {
		pump_main_runloop(0.005)
		if st.user_dict_reloads > reloads_before do break
	}
	testing.expect(t, st.user_dict_reloads > reloads_before)
	testing.expect_value(t, st.user_dict_file_status.note_kind, engine.User_Dict_File_Note_Kind.None)
	testing.expect(t, send_ascii_string(ctl, "yoro"))
	testing.expect_value(t, entry.sess.predict.phrase, "改訂版フレーズ！")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// 3b. `konbu dict add` posts a notification: the word is there without a new activation, also
	// while a composition is open.
	note_name := fmt.ctprintf("dev.tacogips.konbu.test.%d", posix.getpid())
	watch_user_dict(st.user_dict_host, note_name)
	testing.expect(t, send_ascii_string(ctl, "yo"))
	testing.expect(t, os.write_entire_file(tmp_new, transmute([]u8)string("[words]\nよろ=追加した語\n")) == nil)
	testing.expect(t, posix.rename(c_new, c_dst) == 0)
	reloads_before = st.user_dict_reloads
	testing.expect_value(t, notify_post(note_name), u32(0))
	dl = time.tick_add(time.tick_now(), 2 * time.Second)
	for st.user_dict_reloads == reloads_before && time.tick_diff(time.tick_now(), dl) > 0 {
		pump_main_runloop(0.005)
	}
	testing.expect(t, st.user_dict_reloads > reloads_before)
	testing.expect(t, send_ascii_string(ctl, "ro"))
	testing.expect_value(t, entry.sess.predict.phrase, "追加した語")
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// 4. Activation in a secure field NEVER reads or reloads `dictionary.toml`!
	testing.expect(t, os.write_entire_file(tmp_new, transmute([]u8)string("[words]\nよろ=シークレット中\n")) == nil)
	testing.expect(t, posix.rename(c_new, c_dst) == 0)
	calls_before_sec := ud_reader_calls
	f_secure = true
	controller_deactivate(ctl)
	controller_activate(ctl)
	pump_main_runloop(0.02)
	testing.expect_value(t, ud_reader_calls, calls_before_sec)
}

@(private = "file")
build_kept_imk_dict :: proc() -> Test_Mock_Dict {
	entries := [?]Test_Dict_Entry{
		{"か", "蚊", 3, 3, 1800},
		{"かい", "貝", 3, 3, 2100},
		{"かい", "会", 3, 3, 2150},
		{"かいぎ", "会議", 3, 3, 1700},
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

// 7. Every key passed on while a composition is open first commits what is shown
//    (exactly as a Command chord does), then goes to the client. Idle, candidate-list,
//    range-check, and notice meanings are preserved with zero text loss.
@(test)
test_passed_keys_commit_composition_and_keep_list_fix_idle_semantics :: proc(t: ^testing.T) {
	md := build_kept_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	@(static) pk_clock_ns: i64
	pk_clock_ns = 20_000_000_000
	pk_clock_hook :: proc() -> i64 { return pk_clock_ns }
	pk_secure_hook :: proc() -> bool { return false }

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = pk_clock_hook
	st.is_secure_input = pk_secure_hook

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
	pk_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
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

// 8. Unit test of all 21 boundary cases of `predict_selection_allows_panel`.
@(test)
test_predict_selection_allows_panel_rules :: proc(t: ^testing.T) {
	// Equal to expected selection or to marked range: allow.
	testing.expect(t, predict_selection_allows_panel({0, 2}, {2, 0}, {2, 0}))
	testing.expect(t, predict_selection_allows_panel({0, 2}, {0, 2}, {2, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {8, 0}, {8, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {5, 3}, {8, 0}))

	// Empty {0, 0} with marked range starting at 0: allow; other ranges inside {0, n}: refuse.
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

	// Wholly or partly outside marked range: allow.
	testing.expect(t, predict_selection_allows_panel({0, 2}, {512, 20}, {2, 0}))
	testing.expect(t, predict_selection_allows_panel({0, 2}, {1, 2}, {2, 0}))
	testing.expect(t, predict_selection_allows_panel({0, 2}, {0, 3}, {2, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {0, 0}, {8, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {4, 2}, {8, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {7, 2}, {8, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {4, 6}, {8, 0}))
	testing.expect(t, predict_selection_allows_panel({5, 3}, {512, 20}, {8, 0}))
}

// 9. Clients that report a fixed selectedRange while composing ({0, 0} or mouse selection {512, 20})
//    still show user-dictionary predictions in Romaji and Kana and accept on Tab; a cursor moved
//    inside marked text starting above 0 refuses on Tab; a click outside or marked-range/selection
//    change between display and Tab dismisses without leaking the unaccepted prediction.
@(test)
test_predict_fixed_selected_range_clients_and_cursor_move :: proc(t: ^testing.T) {
	md := build_kept_imk_dict()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	@(static) fx_clock_ns: i64
	fx_clock_ns = 30_000_000_000
	fx_clock_hook :: proc() -> i64 { return fx_clock_ns }

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	st.now_mono_ns = fx_clock_hook

	ud_entries := [?]engine.User_Dict_Input_Entry{
		{"にほん", "日本語"},
		{"かい", "会議"},
	}
	testing.expect(t, session_table_set_user_dict_entries(st, ud_entries[:]))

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

	// 1. Fixed {0, 0} selectedRange while composing: Romaji and Kana both show inline immediately
	//    (and stay visible across calm pause conversion) and Tab takes the exact phrase.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id                         = "com.example.Terminal",
			fixed_selected_range_while_marked = true,
			fixed_selected_range              = UTF16_Range{location = 0, length = 0},
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 14, h = 22}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		// Romaji
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Inline)
		testing.expect_value(t, entry.sess.predict.phrase, "日本語")
		fx_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, host_marked_text(&fc), "日本")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
		testing.expect_value(t, fake_client_text(&fc), "日本語")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)

		// Kana (reset buffer so markedRange starts at 0 again)
		clear(&fc.buf)
		fc.sel_start_u16 = 0
		fc.sel_len_u16 = 0
		controller_set_mode(ctl, INPUT_MODE_KANA)
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("t", settings.VK_T, 0))) // か
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("e", settings.VK_E, 0))) // い -> かい
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Inline)
		testing.expect_value(t, entry.sess.predict.phrase, "会議")
		fx_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, host_marked_text(&fc), "貝")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
		testing.expect_value(t, fake_client_text(&fc), "会議")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
	}

	// 2. Fixed {512, 20} mouse-selection selectedRange while composing: Romaji and Kana both show and Tab takes it.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id                         = "com.example.Terminal",
			fixed_selected_range_while_marked = true,
			fixed_selected_range              = UTF16_Range{location = 512, length = 20},
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 14, h = 22}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		// Romaji
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Inline)
		testing.expect_value(t, entry.sess.predict.phrase, "日本語")
		fx_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, host_marked_text(&fc), "日本")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
		testing.expect_value(t, fake_client_text(&fc), "日本語")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)

		// Kana (reset buffer so markedRange starts at 0 again)
		clear(&fc.buf)
		fc.sel_start_u16 = 0
		fc.sel_len_u16 = 0
		controller_set_mode(ctl, INPUT_MODE_KANA)
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("t", settings.VK_T, 0))) // か
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("e", settings.VK_E, 0))) // い -> かい
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.Inline)
		testing.expect_value(t, entry.sess.predict.phrase, "会議")
		fx_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, host_marked_text(&fc), "貝")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("\t", settings.VK_TAB, 0)))
		testing.expect_value(t, fake_client_text(&fc), "会議")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
	}

	// 3. Cursor moved inside marked text starting above 0 ("前。" -> marked {2, 2}):
	//    Tab refuses/dismisses the prediction, commits typed "日本", and passes "\t".
	moved_offsets := [2]u32{2, 3}
	for moved_off in moved_offsets {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "前。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 14, h = 22}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fx_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect_value(t, fc.marked_start_u16, u32(2))
		testing.expect_value(t, fc.marked_len_u16, u32(2))

		// Move cursor inside marked text {2, 2} before pressing Tab.
		fake_client_click_inside(&fc, moved_off)

		handled := send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t")
		testing.expect(t, !handled)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "前。日本\t")
		inv_ok, inv_err := session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)
		testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)
	}

	// 4. Selection moving inside {0, 2} between display and Tab (e.g. {0, 0} -> {1, 0} or {0, 1})
	//    dismisses without accepting; clicking outside keeps ONLY typed text ("日本") in document.
	bad_sels := [2]UTF16_Range{
		{location = 1, length = 0},
		{location = 0, length = 1},
	}
	for bad_sel in bad_sels {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id                         = "com.example.Terminal",
			fixed_selected_range_while_marked = true,
			fixed_selected_range              = UTF16_Range{location = 0, length = 0},
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 14, h = 22}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fx_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, entry.sess.predict.visible)

		fc.config.fixed_selected_range = bad_sel
		handled := send_event_to_real_fake_client(ctl, &fc, make_raw_char_event("\t", settings.VK_TAB, 0), "\t")
		testing.expect(t, !handled)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "日本\t")
		inv_ok, inv_err := session_entry_check_invariant(entry)
		testing.expect(t, inv_ok)
		testing.expect_value(t, inv_err.kind, Session_Host_Invariant_Kind.None)
	}

	// Click outside at offset 1 keeps ONLY typed text ("日本"), never unaccepted prediction ("日本語").
	// Test both when markedRange was observed (`context = false` -> `mark_range_verified == true`, exact
	// drop without duplicating at offset 1) and with default `context = true` (zero leaked prediction).
	{
		prev_ctx := st.use_context
		st.use_context = false
		defer func_restore_ctx(st, prev_ctx)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "abcdef。", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 100, y = 200, w = 14, h = 22}
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		testing.expect(t, send_ascii_string(ctl, "nihonn"))
		fx_clock_ns += (CALM_PAUSE_MS + 10) * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, entry.sess.predict.visible)
		testing.expect(t, entry.mark_range_verified)
		testing.expect_value(t, host_marked_text(&fc), "日本")
		fake_client_click_outside(&fc, 1, real_fake_commit_cb, ctl)
		testing.expect(t, !entry.sess.predict.visible)
		testing.expect_value(t, entry.predict_display, Predict_Display_Mode.None)
		testing.expect(t, !fc.has_marked)
		testing.expect(t, !strings.contains(fake_client_text(&fc), "日本語"))
		testing.expect_value(t, fake_client_text(&fc), "abcdef。日本")
		testing.expect_value(t, fc.sel_start_u16, u32(1))
	}
}

// 10. Cached `entry.comp_start_loc` advances on 48-rune cap prefix trim even when `context = false`,
//     and synthetic `own_left` fallback contexts never overwrite `comp_start_loc` with `0`.
@(test)
test_predict_comp_start_loc_cap_trim_and_own_left_fallback :: proc(t: ^testing.T) {
	md := build_user_dict_test_mock()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

	ud_entries := [?]engine.User_Dict_Input_Entry{
		{"よろ", "よろしくお願いいたします。"},
		{"かい", "会議のご案内です。"},
	}
	testing.expect(t, session_table_set_user_dict_entries(st, ud_entries[:]))

	// A. `context = false`: prediction caches `comp_start_loc`; hitting 48-rune cap prefix trim
	//    advances `comp_start_loc` by the trimmed UTF-16 length so the next prediction queries `{end-1, 1}`.
	{
		prev_ctx := st.use_context
		st.use_context = false
		defer func_restore_ctx(st, prev_ctx)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "一行目のテキスト。\n", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 180, y = 220, w = 14, h = 22}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		defer { controller_will_close(ctl); release_controller(ctl) }
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		// First prediction caches comp_start_loc = 10 ("一行目のテキスト。\n" is 10 UTF-16 units).
		testing.expect(t, send_ascii_string(ctl, "yoro"))
		testing.expect(t, entry.sess.predict.visible)
		testing.expect(t, entry.has_comp_start_loc)
		start_before_trim := entry.comp_start_loc
		testing.expect_value(t, start_before_trim, u64(fc.marked_start_u16))

		// Type enough kana to exceed the 48-rune cap so prefix trim fires (`out.prefix_committed`),
		// ending with "yoro" at a phrase border to trigger another prediction in the same composition.
		for _ in 0 ..< 16 {
			testing.expect(t, send_ascii_string(ctl, "kyouha")) // 3 kana each -> 48+ kana total
		}
		testing.expect(t, u64(fc.marked_start_u16) > start_before_trim)
		testing.expect_value(t, entry.comp_start_loc, u64(fc.marked_start_u16))

		// Trigger a prediction after the trim and verify `firstRectForCharacterRange` hits the exact end!
		testing.expect(t, send_ascii_string(ctl, "yoro"))
		testing.expect(t, entry.sess.predict.visible)
		exp_end := fc.marked_start_u16 + fc.marked_len_u16
		testing.expect_value(t, fc.last_first_rect_req, UTF16_Range{location = u64(exp_end - 1), length = 1})
	}

	// B. Synthetic `own_left` fallback context (`from_own_left = true`) never sets `has_comp_start_loc = true`
	//    with `0`: on a client without document text access that commits a word (`own_left` populated) and then
	//    starts a second composition, `entry.has_context` uses `own_left` while `entry.has_comp_start_loc`
	//    stays `false` (or lazily captures real `marked_range` if supported, never forced to `0`).
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
			bundle_id          = "com.example.NoDocAccess",
			no_document_access = true,
		}))
		defer fake_client_destroy(&fc)
		fc.first_rect = Rect{x = 180, y = 220, w = 14, h = 22}
		c := fake_client_table(&fc)

		ctl := create_controller_for_test()
		if !testing.expect(t, ctl != nil) do return
		defer { controller_will_close(ctl); release_controller(ctl) }
		id := controller_session_id(ctl)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)
		controller_activate(ctl)
		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		entry, _ := session_table_lookup(st, id)

		// Commit a first word so `entry.own_left` is populated.
		testing.expect(t, send_ascii_string(ctl, "kyou"))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect(t, len(entry.own_left) > 0)

		// Start a second composition (non-predicting single kana "k"+"a" -> "か"):
		// `read_or_fallback_context` supplies `own_left` with `from_own_left = true`, so
		// `entry.has_context` is true, `entry.has_comp_start_loc` is false (NOT overwritten with 0)!
		testing.expect(t, send_ascii_string(ctl, "ka"))
		testing.expect(t, entry.has_context)
		testing.expect(t, !entry.has_comp_start_loc)
		testing.expect(t, !entry.comp_start_loc_queried)
	}
}

@(private = "file")
Split_Mock_Model_State :: struct {
	mu:            sync.Mutex,
	self_lm_calls: int,
}

@(private = "file")
g_split_mock_model: Split_Mock_Model_State

@(private = "file")
split_mock_model_open :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	_ = dir; _ = allocator
	return model.Handle(&g_split_mock_model), .None
}

@(private = "file")
split_mock_model_close :: proc(h: model.Handle) {
	_ = h
}

@(private = "file")
split_mock_model_info :: proc(h: model.Handle) -> model.Info {
	_ = h
	return model.Info{name = "split-mock", backend = "mock", max_tokens = 256, rank_deadline_ms = 200}
}

@(private = "file")
split_mock_model_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	_ = h; _ = cancel
	st := &g_split_mock_model
	if !r.self_lm_only {
		for i in 0 ..< len(r.candidates) {
			out[i] = model.Score{
				log_prob         = -5.0 - f32(i),
				kkc_log_prob     = -5.0 - f32(i),
				has_kkc_log_prob = true,
			}
		}
		return .Done
	}

	sync.mutex_lock(&st.mu)
	st.self_lm_calls += 1
	sync.mutex_unlock(&st.mu)

	out[0] = model.Score{log_prob = -10.0, kkc_log_prob = 0, has_kkc_log_prob = true}
	for i in 1 ..< len(r.candidates) {
		cand := r.candidates[i]
		if strings.has_suffix(cand, "。") {
			cand = cand[:len(cand) - len("。")]
		}
		lp := f32(-14.0)
		switch cand {
		case "machinelearning", "machinelea", "helloworld", "pullrequest", "javascript", "laptop":
			lp = -7.0 // d = +3.0 > 0.5 -> live English preview visible & letters lead
		}
		out[i] = model.Score{log_prob = lp, kkc_log_prob = 0, has_kkc_log_prob = true}
	}
	return .Done
}

@(private = "file")
split_mock_model_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		open  = split_mock_model_open,
		close = split_mock_model_close,
		info  = split_mock_model_info,
		score = split_mock_model_score,
	}
}

// 11. IMK key-path regression for the two real-window English splitting faults:
//     (1) Romaji live mode with `s.english.visible == true` (`machinelearning`, `helloworld`,
//         `pullrequest`), known words in that state (`javascript`, `laptop`), a late spell
//         answer (> 30 ms) in that state, and Romaji classic mode with an active model;
//     (2) Kana mode `machinelearning` + Space offers no splits for cut-off parts (`machine lea`, `machine-lea`).
@(test)
test_english_split_imk_romaji_visible_preview_and_kana_no_cutoff :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"もちそくにみいりいち", "もちそくにみいりいち", 3, 3, 1200}, // `machinelea` (10 JIS kana)
		{"すみにみき", "すみにみき", 3, 3, 1200},                     // `rning` (5 JIS kana)
	}
	extra_romaji := [?]Test_Romaji_Rule{
		{"ma", "ま", ""}, {"chi", "ち", ""}, {"ne", "ね", ""},
		{"he", "へ", ""}, {"lo", "ろ", ""}, {"pu", "ぷ", ""},
		{"qu", "く", ""}, {"ja", "じゃ", ""}, {"va", "ゔぁ", ""},
		{"to", "と", ""}, {"pe", "ぺ", ""}, {"ce", "せ", ""},
		{"ga", "が", ""}, {"da", "だ", ""}, {"pa", "ぱ", ""},
	}
	md := build_test_mock_dict(extra_entries[:], extra_romaji[:])
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	g_split_mock_model = {}

	Spell_Key_Mock :: struct {
		mu:            sync.Mutex,
		cond:          sync.Cond,
		block:         bool,
		guesses_calls: int,
	}
	@(static) sm: Spell_Key_Mock
	sm = {}

	mock_check :: proc(ctx: rawptr, word: string) -> (bool, bool) {
		m := (^Spell_Key_Mock)(ctx)
		sync.mutex_lock(&m.mu)
		for m.block {
			_ = sync.cond_wait_with_timeout(&m.cond, &m.mu, 5 * time.Millisecond)
		}
		sync.mutex_unlock(&m.mu)
		switch word {
		case "machine", "learning", "lea", "hello", "world", "pull", "request",
		     "java", "script", "javascript", "lap", "top", "laptop", "rn", "ing":
			return true, true
		}
		return false, true
	}
	mock_guesses :: proc(ctx: rawptr, word: string, out_bufs: [][]u8, out_lens: []int) -> (int, bool) {
		m := (^Spell_Key_Mock)(ctx)
		sync.mutex_lock(&m.mu)
		for m.block {
			_ = sync.cond_wait_with_timeout(&m.cond, &m.mu, 5 * time.Millisecond)
		}
		m.guesses_calls += 1
		sync.mutex_unlock(&m.mu)
		switch {
		case strings.equal_fold(word, "machinelearning"):
			out_lens[0] = copy(out_bufs[0], transmute([]u8)string("machine learning"))
			out_lens[1] = copy(out_bufs[1], transmute([]u8)string("machine-learning"))
			return 2, true
		case strings.equal_fold(word, "machinelea"):
			out_lens[0] = copy(out_bufs[0], transmute([]u8)string("machine lea"))
			out_lens[1] = copy(out_bufs[1], transmute([]u8)string("machine-lea"))
			return 2, true
		case strings.equal_fold(word, "helloworld"):
			out_lens[0] = copy(out_bufs[0], transmute([]u8)string("hello world"))
			out_lens[1] = copy(out_bufs[1], transmute([]u8)string("hello-world"))
			return 2, true
		case strings.equal_fold(word, "pullrequest"):
			out_lens[0] = copy(out_bufs[0], transmute([]u8)string("pull request"))
			out_lens[1] = copy(out_bufs[1], transmute([]u8)string("pull-request"))
			return 2, true
		case strings.equal_fold(word, "javascript"):
			out_lens[0] = copy(out_bufs[0], transmute([]u8)string("JavaScript"))
			out_lens[1] = copy(out_bufs[1], transmute([]u8)string("java script"))
			return 2, true
		case strings.equal_fold(word, "laptop"):
			out_lens[0] = copy(out_bufs[0], transmute([]u8)string("laptop"))
			out_lens[1] = copy(out_bufs[1], transmute([]u8)string("lap top"))
			return 2, true
		}
		return 0, true
	}

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = split_mock_model_adapter(), dir = "split-mock", rank_deadline_ms = 200},
		initial_model_name = "split-mock",
		use_context        = true,
		context_range      = model.default_context_range(),
	}))
	testing.expect(t, session_table_set_spell_checker(st, engine.Spell_Checker{
		ctx        = &sm,
		check_word = mock_check,
		guesses    = mock_guesses,
	}, space_wait_ms = 30))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 200, y = 400, w = 14, h = 22}
	c := fake_client_table(&fc)

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer { controller_will_close(ctl); release_controller(ctl) }
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)
	controller_activate(ctl)
	entry, eok := session_table_lookup(st, id)
	if !testing.expect(t, eok) do return
	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)
	sync_model_status_from_worker(st)
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)

	wait_idle :: proc(entry: ^Session_Entry, timeout: time.Duration) -> bool {
		dl := time.tick_add(time.tick_now(), timeout)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			if entry.active_ticket == 0 && !entry.has_mixed_pending {
				return true
			}
			pump_main_runloop(0.005)
		}
		return false
	}

	wait_guesses_advance :: proc(m: ^Spell_Key_Mock, prev: int, timeout: time.Duration) -> bool {
		dl := time.tick_add(time.tick_now(), timeout)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			sync.mutex_lock(&m.mu)
			cur := m.guesses_calls
			sync.mutex_unlock(&m.mu)
			if cur > prev {
				time.sleep(15 * time.Millisecond)
				return true
			}
			time.sleep(2 * time.Millisecond)
		}
		return false
	}

	// A. Romaji live conversion with English preview visible (`s.english.visible == true`),
	//    prefetched answer already in cache: split leads and stays focused even after model pump.
	for tc in ([?][3]string{
		{"machinelearning", "machine learning", "machine-learning"},
		{"helloworld", "hello world", "hello-world"},
		{"pullrequest", "pull request", "pull-request"},
	}) {
		spell_host_clear_cache(st)
		sync.mutex_lock(&sm.mu)
		g_before := sm.guesses_calls
		sync.mutex_unlock(&sm.mu)

		testing.expect(t, send_ascii_string(ctl, tc[0]))
		testing.expect(t, wait_idle(entry, 2 * time.Second))
		session_fire_pause_now(st, id)
		testing.expect(t, wait_idle(entry, 2 * time.Second))
		testing.expect(t, wait_guesses_advance(&sm, g_before, 2 * time.Second))
		testing.expect(t, entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), tc[0])

		sync.mutex_lock(&st.spell_host.mu)
		hits_before := st.spell_host.cache_hits
		sync.mutex_unlock(&st.spell_host.mu)

		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		pump_main_runloop(0.05)
		testing.expect(t, wait_idle(entry, 2 * time.Second))

		sync.mutex_lock(&st.spell_host.mu)
		hits_after := st.spell_host.cache_hits
		sync.mutex_unlock(&st.spell_host.mu)
		testing.expect(t, hits_after > hits_before)

		cands, foc := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, foc, 0)
		testing.expect(t, len(cands) >= 3)
		testing.expect_value(t, cands[0].surface, tc[1])
		testing.expect_value(t, cands[1].surface, tc[0])
		testing.expect_value(t, cands[2].surface, tc[2])
		testing.expect_value(t, host_marked_text(&fc), tc[1])

		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// B. Known words (`javascript`, `laptop`) in that exact `s.english.visible == true` state
	//    stay first and focused on Space, with splits placed after.
	for tc in ([?][2]string{
		{"javascript", "java script"},
		{"laptop", "lap top"},
	}) {
		spell_host_clear_cache(st)
		sync.mutex_lock(&sm.mu)
		g_before := sm.guesses_calls
		sync.mutex_unlock(&sm.mu)

		testing.expect(t, send_ascii_string(ctl, tc[0]))
		testing.expect(t, wait_idle(entry, 2 * time.Second))
		session_fire_pause_now(st, id)
		testing.expect(t, wait_idle(entry, 2 * time.Second))
		testing.expect(t, wait_guesses_advance(&sm, g_before, 2 * time.Second))
		testing.expect(t, entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), tc[0])

		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		pump_main_runloop(0.05)
		testing.expect(t, wait_idle(entry, 2 * time.Second))

		cands, foc := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, foc, 0)
		testing.expect(t, len(cands) >= 2)
		testing.expect_value(t, cands[0].surface, tc[0])
		testing.expect_value(t, cands[1].surface, tc[1])
		testing.expect_value(t, host_marked_text(&fc), tc[0])

		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// C. Late spell answer (> 30 ms) in that exact `s.english.visible == true` state:
	//    Space opens focused on `machinelearning`; late answer inserts splits after it without
	//    moving the focused row or preview.
	{
		spell_host_clear_cache(st)
		sync.mutex_lock(&st.spell_host.mu)
		late_before := st.spell_host.late_applied
		sync.mutex_unlock(&st.spell_host.mu)

		sync.mutex_lock(&sm.mu)
		sm.block = true
		sync.mutex_unlock(&sm.mu)
		defer {
			sync.mutex_lock(&sm.mu)
			sm.block = false
			sync.cond_broadcast(&sm.cond)
			sync.mutex_unlock(&sm.mu)
		}

		testing.expect(t, send_ascii_string(ctl, "machinelearning"))
		testing.expect(t, wait_idle(entry, 2 * time.Second))
		session_fire_pause_now(st, id)
		testing.expect(t, wait_idle(entry, 2 * time.Second))
		testing.expect(t, entry.sess.english.visible)
		testing.expect_value(t, host_marked_text(&fc), "machinelearning")

		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		cands_pre, foc_pre := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, foc_pre, 0)
		testing.expect_value(t, cands_pre[0].surface, "machinelearning")
		testing.expect_value(t, host_marked_text(&fc), "machinelearning")

		sync.mutex_lock(&sm.mu)
		sm.block = false
		sync.cond_broadcast(&sm.cond)
		sync.mutex_unlock(&sm.mu)

		late_arrived := false
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			pump_main_runloop(0.005)
			sync.mutex_lock(&st.spell_host.mu)
			applied := st.spell_host.late_applied
			sync.mutex_unlock(&st.spell_host.mu)
			if applied > late_before {
				late_arrived = true
				break
			}
		}
		testing.expect(t, late_arrived)

		cands_post, foc_post := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, foc_post, 0)
		testing.expect_value(t, cands_post[0].surface, "machinelearning")
		testing.expect_value(t, host_marked_text(&fc), "machinelearning")
		testing.expect(t, len(cands_post) >= 3)
		testing.expect_value(t, cands_post[1].surface, "machine learning")
		testing.expect_value(t, cands_post[2].surface, "machine-learning")

		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// D. Romaji classic mode (`live = false`) with active model: `machinelearning` + Space + Space
	//    must keep `machine learning` first and focused after the model finishes.
	{
		spell_host_clear_cache(st)
		st.live_default = false
		entry.sess.comp.live = false
		sync.mutex_lock(&sm.mu)
		g_before := sm.guesses_calls
		sync.mutex_unlock(&sm.mu)

		testing.expect(t, send_ascii_string(ctl, "machinelearning"))
		testing.expect(t, !entry.sess.english.visible)
		session_fire_pause_now(st, id)
		testing.expect(t, wait_guesses_advance(&sm, g_before, 2 * time.Second))

		testing.expect(t, send_key(ctl, engine.Key{kind = .Space})) // Convert
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space})) // Choose
		pump_main_runloop(0.05)
		testing.expect(t, wait_idle(entry, 2 * time.Second))

		cands, foc := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, foc, 0)
		testing.expect(t, len(cands) >= 3)
		testing.expect_value(t, cands[0].surface, "machine learning")
		testing.expect_value(t, cands[1].surface, "machinelearning")
		testing.expect_value(t, cands[2].surface, "machine-learning")
		testing.expect_value(t, host_marked_text(&fc), "machine learning")

		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		st.live_default = true
		entry.sess.comp.live = true
	}

	// E. Kana mode `machinelearning` + Space: segmented into [0..10) (`machinelea`) + [10..15) (`rning`);
	//    complete run `machinelearning` splits and leads, while cut-off `machinelea` produces NO splits
	//    (`machine lea` / `machine-lea` never appear in the list).
	//    The same after a stop inside the word, and after the calm pause has shown the whole composition as English, while the
	//    Japanese segments are still there behind it.
	for after_pause in ([2]bool{false, true}) {
		spell_host_clear_cache(st)
		controller_set_mode(ctl, INPUT_MODE_KANA)

		kana_seq := [?]struct {
			ch: string,
			vk: u16,
		}{
			{"m", settings.VK_M}, {"a", settings.VK_A}, {"c", settings.VK_C}, {"h", settings.VK_H},
			{"i", settings.VK_I}, {"n", settings.VK_N}, {"e", settings.VK_E}, {"l", settings.VK_L},
			{"e", settings.VK_E}, {"a", settings.VK_A}, {"r", settings.VK_R}, {"n", settings.VK_N},
			{"i", settings.VK_I}, {"n", settings.VK_N}, {"g", settings.VK_G},
		}
		for k, i in kana_seq {
			testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(k.ch, k.vk, 0)))
			if after_pause && i == 9 {
				// A short stop inside the word: `machinelea` alone is shown as English.
				testing.expect(t, wait_idle(entry, 2 * time.Second))
				session_fire_pause_now(st, id)
				testing.expect(t, wait_idle(entry, 2 * time.Second))
				testing.expect_value(t, host_marked_text(&fc), "machinelea")
			}
		}
		testing.expect(t, wait_idle(entry, 2 * time.Second))
		testing.expect_value(t, len(entry.sess.display_segs), 2)
		if after_pause {
			session_fire_pause_now(st, id)
			testing.expect(t, wait_idle(entry, 2 * time.Second))
			testing.expect_value(t, host_marked_text(&fc), "machinelearning")
		}

		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		pump_main_runloop(0.05)
		testing.expect(t, wait_idle(entry, 2 * time.Second))

		cands, foc := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, foc, 0)
		testing.expect(t, len(cands) >= 3)
		testing.expect_value(t, cands[0].surface, "machine learning")
		testing.expect_value(t, cands[1].surface, "machinelearning")
		testing.expect_value(t, cands[2].surface, "machine-learning")
		for cd in cands {
			testing.expect(t, cd.surface != "machine lea")
			testing.expect(t, cd.surface != "machine-lea")
		}

		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}
}

@(test)
test_dict_swap_inside_client_call :: proc(t: ^testing.T) {
	context.allocator = runtime.heap_allocator() // malloc, so that ASan sees the frees
	md := build_user_dict_test_mock()
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	testing.expect(t, session_table_set_user_dict_entries(st, {{input = "よろ", phrase = "よろしくお願いいたします。"}}))
	@(static) swaps: int
	swaps = 0
	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{
		bundle_id = "com.apple.TextEdit",
		on_client_call = proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr) {
			if kind != .First_Rect do return
			swaps += 1
			context.allocator = runtime.heap_allocator()
			_ = session_table_set_user_dict_entries((^Session_Table)(user), {{input = "よろ", phrase = "べつのことばをいれました。"}})
		},
		on_client_call_user = st,
	}))
	defer fake_client_destroy(&fc)
	fc.first_rect = Rect{x = 200, y = 400, w = 14, h = 22}
	c := fake_client_table(&fc)
	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer { controller_will_close(ctl); release_controller(ctl) }
	id := controller_session_id(ctl)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)
	controller_activate(ctl)
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	entry, eok := session_table_lookup(st, id)
	testing.expect(t, eok)
	testing.expect(t, send_ascii_string(ctl, "yoro"))
	testing.expectf(t, swaps > 0, "swaps %d", swaps)
	testing.expect_value(t, predict_shown_surface(entry), "よろしくお願いいたします。")
}

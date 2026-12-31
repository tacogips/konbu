#+test
#+build darwin
package imk

import "base:runtime"
import "core:os"
import "core:path/filepath"
import "core:sync"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import "konbu:core/compose"
import "konbu:engine"
import "konbu:settings"
import "konbu:worker"

@(private = "file")
g_sym_clock_ns: i64

@(private = "file")
sym_test_clock :: proc() -> i64 {
	return g_sym_clock_ns
}

// Table-driven test for ALL 42 ASCII symbols (32) and digits (10) across:
//   (1) Karabiner US-as-JIS in Kana mode (`latin_keys = .US`)
//   (2) Plain US keyboard in Kana mode (`latin_keys = .Event` and `.US`)
//   (3) Romaji mode
// Verifies for EVERY character: what is shown, that the typed ASCII character is in the
// Space candidate list at index 1 (or index 0 when already shown, e.g. `"` or `?`), that
// half-width ALWAYS precedes full-width, and what Return after choosing it commits.
@(test)
test_all_42_symbols_and_digits_table_driven :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	Sym_Row :: struct {
		ch:           u8,     // target ASCII char (one of 32 symbols + 10 digits)
		us_kc:        u16,    // plain US virtual keycode
		us_flags:     NS.UInteger,
		us_ev_char:   string, // event character on plain US keyboard
		us_shown:     string, // expected shown text in plain US Kana mode
		kar_kc:       u16,    // Karabiner US-as-JIS virtual keycode
		kar_flags:    NS.UInteger,
		kar_ev_char:  string, // event character delivered by Karabiner
		kar_shown:    string, // expected shown text in Karabiner Kana mode
		rom_shown:    string, // expected shown text in Romaji mode
		fullwidth:    string, // expected full-width counterpart (must appear AFTER half-width)
	}

	SH :: NSEVENT_MOD_SHIFT
	OS :: NSEVENT_MOD_OPTION | NSEVENT_MOD_SHIFT

	rows := [42]Sym_Row{
		// Digits 0..9
		{'0', 0x1D, 0, "0", "わ", 0x1D, 0, "0", "わ", "0", "０"},
		{'1', 0x12, 0, "1", "ぬ", 0x12, 0, "1", "ぬ", "1", "１"},
		{'2', 0x13, 0, "2", "ふ", 0x13, 0, "2", "ふ", "2", "２"},
		{'3', 0x14, 0, "3", "あ", 0x14, 0, "3", "あ", "3", "３"},
		{'4', 0x15, 0, "4", "う", 0x15, 0, "4", "う", "4", "４"},
		{'5', 0x17, 0, "5", "え", 0x17, 0, "5", "え", "5", "５"},
		{'6', 0x16, 0, "6", "お", 0x16, 0, "6", "お", "6", "６"},
		{'7', 0x1A, 0, "7", "や", 0x1A, 0, "7", "や", "7", "７"},
		{'8', 0x1C, 0, "8", "ゆ", 0x1C, 0, "8", "ゆ", "8", "８"},
		{'9', 0x19, 0, "9", "よ", 0x19, 0, "9", "よ", "9", "９"},
		// All 32 ASCII symbols in ASCII order: ! " # $ % & ' ( ) * + , - . / : ; < = > ? @ [ \ ] ^ _ ` { | } ~
		{'!', 0x12, SH, "!", "ぬ", 0x12, SH, "!", "ぬ", "!", "！"},
		{'"', 0x27, SH, "\"", "\"", 0x27, OS, "Æ", "\"", "\"", "＂"},
		{'#', 0x14, SH, "#", "ぁ", 0x14, SH, "#", "ぁ", "#", "＃"},
		{'$', 0x15, SH, "$", "ぅ", 0x15, SH, "$", "ぅ", "$", "＄"},
		{'%', 0x17, SH, "%", "ぇ", 0x17, SH, "%", "ぇ", "%", "％"},
		{'&', 0x1A, SH, "&", "ゃ", 0x1A, SH, "'", "ゃ", "&", "＆"},
		{'\'', 0x27, 0, "'", "け", 0x27, 0, ":", "け", "'", "＇"},
		{'(', 0x19, SH, "(", "ょ", 0x19, SH, ")", "ょ", "(", "（"},
		{')', 0x1D, SH, ")", "を", 0x1D, SH, "0", "を", ")", "）"},
		{'*', 0x1C, SH, "*", "ゅ", 0x1C, SH, "(", "ゅ", "*", "＊"},
		{'+', 0x18, SH, "+", "ゑ", 0x2A, SH, "}", "」", "+", "＋"},
		{',', 0x2B, 0, ",", "ね", 0x2B, 0, ",", "ね", "、", "，"},
		{'-', 0x1B, 0, "-", "ほ", 0x1B, 0, "-", "ほ", "ー", "－"},
		{'.', 0x2F, 0, ".", "る", 0x2F, 0, ".", "る", "。", "．"},
		{'/', 0x2C, 0, "/", "め", 0x2C, 0, "/", "め", "/", "／"},
		{':', 0x29, SH, ":", "れ", 0x29, SH, "+", "れ", ":", "："},
		{';', 0x29, 0, ";", "れ", 0x29, 0, ";", "れ", ";", "；"},
		{'<', 0x2B, SH, "<", "、", 0x2B, SH, "<", "、", "<", "＜"},
		{'=', 0x18, 0, "=", "へ", 0x18, 0, "^", "へ", "=", "＝"},
		{'>', 0x2F, SH, ">", "。", 0x2F, SH, ">", "。", ">", "＞"},
		{'?', 0x2C, SH, "?", "・", 0x2C, OS, "¿", "?", "?", "？"},
		{'@', 0x13, SH, "@", "ふ", 0x13, SH, "\"", "ふ", "@", "＠"},
		{'[', 0x21, 0, "[", "゛", 0x21, 0, "@", "゛", "「", "［"},
		{'\\', 0x2A, 0, "\\", "む", 0x2A, 0, "]", "む", "\\", "￥"},
		{']', 0x1E, 0, "]", "゜", 0x1E, 0, "[", "゜", "」", "］"},
		{'^', 0x16, SH, "^", "ぉ", 0x16, SH, "&", "ぉ", "^", "＾"},
		{'_', 0x1B, SH, "_", "ー", 0x5D, 0, "\\", "ー", "_", "＿"},
		{'`', 0x32, 0, "`", "ろ", 0x5E, 0, "_", "ろ", "`", "｀"},
		{'{', 0x21, SH, "{", "゛", 0x21, SH, "`", "゛", "{", "｛"},
		{'|', 0x2A, SH, "|", "」", 0x21, OS, "«", "「", "|", "｜"},
		{'}', 0x1E, SH, "}", "「", 0x1E, SH, "{", "「", "}", "｝"},
		{'~', 0x32, SH, "~", "ろ", 0x27, SH, "*", "ヶ", "〜", "～"},
	}

	// Verify table contains all 42 distinct chars (10 digits + 32 symbols).
	seen: [128]bool
	for row in rows {
		testing.expect(t, row.ch >= 0x21 && row.ch <= 0x7E)
		testing.expect(t, !seen[row.ch])
		seen[row.ch] = true
	}

	extra_romaji := [?]Test_Romaji_Rule{
		{"-", "ー", ""},
		{"[", "「", ""},
		{"]", "」", ""},
		{"~", "〜", ""},
	}
	mock := build_test_mock_dict(nil, extra_romaji[:])
	defer test_mock_dict_destroy(&mock)
	eng, eerr := engine.init(mock.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()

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

	check_single_key :: proc(
		t: ^testing.T,
		st: ^Session_Table,
		ctl: rawptr,
		id: Session_ID,
		entry: ^Session_Entry,
		ev: rawptr,
		want_shown: string,
		want_ascii: u8,
		want_fw: string,
		label: string,
	) {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		testing.expect(t, controller_send_key_event(ctl, ev), label)
		testing.expect_value(t, host_marked_text(&fc), want_shown)

		// Open Space candidate list.
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}), label)
		cands, focused := engine.session_seg_candidates(&entry.sess)
		testing.expect_value(t, focused, 0)
		testing.expect(t, len(cands) >= 2, label)

		ascii_s := engine.ascii_byte_string(want_ascii)
		// A digit leads when its key is converted alone; a symbol follows the kana or mark shown.
		is_digit := want_ascii >= '0' && want_ascii <= '9'
		want_idx := 0 if (want_shown == ascii_s || is_digit) else 1
		testing.expect_value(t, cands[want_idx].surface, ascii_s)

		// Half-width ALWAYS comes before full-width!
		fw_idx := -1
		for cand, ci in cands {
			if cand.surface == want_fw {
				fw_idx = ci
				break
			}
		}
		testing.expect(t, fw_idx > want_idx, label)

		// Choose typed ASCII and press Return -> commits exact ASCII character!
		if want_idx == 1 {
			testing.expect(t, send_key(ctl, engine.Key{kind = .Down}), label)
		}
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}), label)
		testing.expect_value(t, fake_client_text(&fc), ascii_s)
	}

	// (1) Karabiner US-as-JIS in Kana mode (`latin_keys = .US`).
	st.latin_keys = .US
	controller_set_mode(ctl, INPUT_MODE_KANA)
	for row in rows {
		ev := make_raw_char_event(row.kar_ev_char, row.kar_kc, row.kar_flags)
		check_single_key(t, st, ctl, id, entry, ev, row.kar_shown, row.ch, row.fullwidth, "karabiner-us")
	}

	// (2) Plain US keyboard in Kana mode (`latin_keys = .Event` AND `.US`).
	for lk in ([2]settings.Latin_Keys{.Event, .US}) {
		st.latin_keys = lk
		controller_set_mode(ctl, INPUT_MODE_KANA)
		for row in rows {
			ev := make_raw_char_event(row.us_ev_char, row.us_kc, row.us_flags)
			check_single_key(t, st, ctl, id, entry, ev, row.us_shown, row.ch, row.fullwidth, "plain-us")
		}
	}

	// (3) Romaji mode: every symbol & digit reachable as itself or at index 1 in the list!
	st.latin_keys = .Event
	controller_set_mode(ctl, INPUT_MODE_JAPANESE)
	for row in rows {
		ev := make_raw_char_event(row.us_ev_char, row.us_kc, row.us_flags)
		check_single_key(t, st, ctl, id, entry, ev, row.rom_shown, row.ch, row.fullwidth, "romaji")
	}
}

// Named verification for all 10 small kana & を + Karabiner chords (`|`, `{`, `~`, `?`, `"`, `` ` ``, `_`, `+`).
@(test)
test_small_kana_wo_and_karabiner_chords_by_name :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	SH :: NSEVENT_MOD_SHIFT
	OS :: NSEVENT_MOD_OPTION | NSEVENT_MOD_SHIFT

	Named_Case :: struct {
		name:      string,
		kc:        u16,
		flags:     NS.UInteger,
		ev_char:   string,
		want_r:    rune,
		want_lat:  u8,
		us_setting: bool,
	}
	cases := [?]Named_Case{
		{"small_yo_lparen",   0x19, SH, "(", 'ょ', '(', false},
		{"small_ya_amp",      0x1A, SH, "&", 'ゃ', '&', false},
		{"small_yu_star",     0x1C, SH, "*", 'ゅ', '*', false},
		{"small_a_hash",      0x14, SH, "#", 'ぁ', '#', false},
		{"small_u_dollar",    0x15, SH, "$", 'ぅ', '$', false},
		{"small_e_percent",   0x17, SH, "%", 'ぇ', '%', false},
		{"small_o_caret",     0x16, SH, "^", 'ぉ', '^', false},
		{"wo_rparen",         0x1D, SH, ")", 'を', ')', false},
		{"touten_lt",         0x2B, SH, "<", '、', '<', false},
		{"kuten_gt",          0x2F, SH, ">", '。', '>', false},
		{"kar_opt_shift_21_pipe",   0x21, OS, "«", '「', '|', true},
		{"kar_shift_21_lbrace",     0x21, SH, "`", '゛', '{', true},
		{"kar_shift_27_tilde",      0x27, SH, "*", 'ヶ', '~', true},
		{"kar_opt_shift_2c_quest",  0x2C, OS, "¿", '?',  '?', true},
		{"kar_opt_shift_27_dquote", 0x27, OS, "Æ", '"',  '"', true},
		{"kar_5e_ro_backquote",     0x5E, 0,  "_", 'ろ', '`', true},
		{"kar_5d_bar_underscore",   0x5D, 0,  "\\", 'ー', '_', true},
		{"kar_shift_2a_plus",       0x2A, SH, "}", '」', '+', true},
	}

	for tc in cases {
		k, ok := translate_nsevent(make_raw_char_event(tc.ev_char, tc.kc, tc.flags), true, us_latin_keys = tc.us_setting)
		testing.expect(t, ok, tc.name)
		testing.expect_value(t, k.r, tc.want_r)
		testing.expect_value(t, k.latin, tc.want_lat)
	}
}

// Point 6: typing a long Japanese sentence at 90 ms spacing triggers 0 ENGLISH_ROUND requests
// while typing and at most 1 on calm pause; also verifies `latin_keys` hot-reload from settings.json
// and context-aware `"` corner-bracket direction from document + own_left context.
@(test)
test_pause_once_english_round_latin_keys_reload_and_kagi_context :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"はし", "橋", 3, 3, 1800},
		{"きょうは", "今日は", 3, 3, 1800},
		{"いいてんき", "いい天気", 3, 3, 1800},
		{"です", "です", 3, 3, 1800},
	}
	md := build_test_mock_dict(extra_entries[:])
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)

	tmp_dir, derr := os.make_directory_temp("", "konbu-imk-latinkeys-*", context.allocator)
	testing.expect_value(t, derr, nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	sf, _ := filepath.join({tmp_dir, "settings.json"}, context.allocator)
	defer delete(sf)
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)string(`{"live": true, "model": "none", "context": true, "latin_keys": "us"}`)) == nil)

	defer pump_main_runloop(0.02)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_sym_clock_ns = 10_000_000_000
	st.now_mono_ns = sym_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 89,
		mode             = .English_Context,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key},
		initial_model_name = "pause-once-mock",
		use_context        = true,
		settings_path      = sf,
	}))

	ctl := create_controller_for_test()
	if !testing.expect(t, ctl != nil) do return
	defer {
		controller_will_close(ctl)
		release_controller(ctl)
	}
	id := controller_session_id(ctl)
	controller_activate(ctl)
	// Settings hot-reload picked up latin_keys = .US!
	testing.expect_value(t, st.latin_keys, settings.Latin_Keys.US)

	// Switch settings.json back to "event" and re-activate -> hot-reloads to .Event!
	testing.expect(t, os.write_entire_file(sf, transmute([]u8)string(`{"live": true, "model": "none", "context": true, "latin_keys": "event"}`)) == nil)
	st.settings_has_mtime = false
	controller_activate(ctl)
	testing.expect_value(t, st.latin_keys, settings.Latin_Keys.Event)

	// Point 6: typing 17-key Japanese sentence at 90 ms spacing issues 0 ENGLISH_ROUND during typing
	// and at most 1 after calm pause!
	entry, _ := session_table_lookup(st, id)
	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "前の文", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)
	testing.expect(t, session_set_client_override(st, id, &c))
	defer _ = session_set_client_override(st, id, nil)

	en_before := ctrl.english_score_calls
	for ch in "kyouhaiitenkidesu" {
		testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
		g_sym_clock_ns += 90 * 1_000_000
		session_calm_timer_poll(st)
	}
	testing.expect_value(t, ctrl.english_score_calls, en_before)
	// Calm pause fires at most 1 ENGLISH_ROUND!
	g_sym_clock_ns += CALM_PAUSE_MS * 1_000_000
	session_calm_timer_poll(st)
	testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
	testing.expect(t, ctrl.english_score_calls - en_before <= 1)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))

	// Context-aware `"` corner-bracket direction from document left context ("彼は「と言った").
	fc_open: Fake_Client
	testing.expect(t, fake_client_init(&fc_open, "彼は「", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc_open)
	c_open := fake_client_table(&fc_open)
	testing.expect(t, session_set_client_override(st, id, &c_open))
	defer _ = session_set_client_override(st, id, nil)
	testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = '"', latin = '"'}))
	testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
	cands_q, _ := engine.session_seg_candidates(&entry.sess)
	close_i, open_i := -1, -1
	for cand, ci in cands_q {
		if cand.surface == "」" && close_i < 0 do close_i = ci
		if cand.surface == "「" && open_i < 0 do open_i = ci
	}
	testing.expect(t, close_i == 0 && open_i > close_i)
}

// Review Finding #3 & Finding #4C:
//  1. Romaji mode without context: calm pause followed by Space MUST still publish ENGLISH_ROUND
//     and apply the 95% list-leader rule (never blocked by stale `kana_english_attempt_gen`).
//  2. Romaji mode: Space pressed while Round 1 is still in flight cancels Round 1 and launches
//     ENGLISH_ROUND, reordering the list once when scores arrive.
//  3. Empty pair `ょを` -> `()` auto-switches on calm pause by the general word-initial-small-kana
//     rule, stands first in Space with `ょを` still in the list, and respects Undo.
@(test)
test_romaji_choose_english_round_and_empty_pair_calm_pause :: proc(t: ^testing.T) {
	extra_entries := [?]Test_Dict_Entry{
		{"こんぶ", "昆布", 3, 3, 1800},
		{"ょ", "ょ", 5, 5, 900},
		{"を", "を", 5, 5, 900},
	}
	extra_romaji := [?]Test_Romaji_Rule{
		{"ko", "こ", ""},
		{"bu", "ぶ", ""},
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
	g_sym_clock_ns = 20_000_000_000
	st.now_mono_ns = sym_test_clock

	ctrl := Host_Mock_Ctrl{
		id               = 90,
		mode             = .English_Context,
		rank_deadline_ms = 200,
	}
	key, slot := host_mock_register(&ctrl)
	defer host_mock_unregister(slot)

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled            = true,
		initial_model      = worker.Model_Config{adapter = host_mock_adapter(200), dir = key},
		initial_model_name = "romaji-choose-en-mock",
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
	entry, _ := session_table_lookup(st, id)
	_, rok := worker.wait_for_have(session_table_worker(st), 1, 2 * time.Second)
	testing.expect(t, rok)

	// 1. Romaji no-context `konbu`: calm pause (stays Japanese) -> Space MUST launch ENGLISH_ROUND!
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		for ch in "konbu" {
			testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
		}
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		// Calm pause with no context: Romaji complete-kana stays Japanese and does NOT publish ENGLISH_ROUND.
		en_before_pause := ctrl.english_score_calls
		g_sym_clock_ns += CALM_PAUSE_MS * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, ctrl.english_score_calls, en_before_pause)
		testing.expect_value(t, host_marked_text(&fc), "昆布")

		// Now press Space at the same generation: MUST launch ENGLISH_ROUND for the 95% list-leader rule!
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect(t, ctrl.english_score_calls > en_before_pause, "Space after Romaji no-context pause must run ENGLISH_ROUND")
		testing.expect(t, entry.sess.kana_list_decided)

		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// 2. Romaji Space while Round 1 is still in flight: cancels Round 1 and launches ENGLISH_ROUND!
	{
		sync.mutex_lock(&ctrl.mu)
		ctrl.score_gate = true
		ctrl.gate_english_only = false
		ctrl.score_entered = false
		ctrl.score_released = false
		sync.mutex_unlock(&ctrl.mu)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))

		controller_set_mode(ctl, INPUT_MODE_JAPANESE)
		for ch in "konbu" {
			testing.expect(t, send_key(ctl, engine.Key{kind = .Char, r = ch, latin = u8(ch)}))
		}
		// Round 1 is still gated; press Space -> Round 1 finishes and immediately launches ENGLISH_ROUND!
		testing.expect(t, host_wait_score_entered(&ctrl, 2 * time.Second))
		en_before_sp := ctrl.english_score_calls
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		testing.expect_value(t, entry.sess.comp.mode, compose.Mode.Choose)

		sync.mutex_lock(&ctrl.mu)
		ctrl.score_released = true
		ctrl.score_gate = false
		sync.cond_broadcast(&ctrl.cond)
		sync.mutex_unlock(&ctrl.mu)
		dl := time.tick_add(time.tick_now(), 2 * time.Second)
		for time.tick_diff(time.tick_now(), dl) > 0 {
			if entry.active_ticket == 0 && entry.sess.kana_list_decided do break
			pump_main_runloop(0.005)
		}
		testing.expect(t, ctrl.english_score_calls > en_before_sp, "Space during Round 1 in Romaji must run ENGLISH_ROUND")
		testing.expect(t, entry.sess.kana_list_decided)

		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
	}

	// 3. Empty pair `ょを` in Kana mode: shows `ょを` while typing, auto-switches to `()` on calm
	//    pause, commits `()`, Undo restores `ょを` without re-flipping, and Space has `()` first.
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, session_set_client_override(st, id, &c))
		defer _ = session_set_client_override(st, id, nil)

		controller_set_mode(ctl, INPUT_MODE_KANA)
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event("(", 0x19, NSEVENT_MOD_SHIFT)))
		testing.expect_value(t, host_marked_text(&fc), "ょ")
		testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(")", 0x1D, NSEVENT_MOD_SHIFT)))
		testing.expect_value(t, host_marked_text(&fc), "ょを")

		// Calm pause switches `ょを` -> `()` by the general word-initial-small-kana rule!
		g_sym_clock_ns += CALM_PAUSE_MS * 1_000_000
		session_calm_timer_poll(st)
		testing.expect(t, pump_entry_idle(entry, 2 * time.Second))
		testing.expect_value(t, host_marked_text(&fc), "()")

		// Space shows `()` first with `ょを` in the list, Escape restores `()`.
		testing.expect(t, send_key(ctl, engine.Key{kind = .Space}))
		cands_yo, _ := engine.session_seg_candidates(&entry.sess)
		testing.expect(t, len(cands_yo) >= 5)
		testing.expect_value(t, cands_yo[0].surface, "()")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Escape}))
		testing.expect_value(t, host_marked_text(&fc), "()")

		// Enter commits `()`, then Undo (Control+Backspace) restores `ょを` cleanly.
		testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}))
		testing.expect_value(t, fake_client_text(&fc), "()")
		testing.expect(t, send_key(ctl, engine.Key{kind = .Undo}))
		testing.expect_value(t, host_marked_text(&fc), "ょを")
		g_sym_clock_ns += CALM_PAUSE_MS * 1_000_000
		session_calm_timer_poll(st)
		testing.expect_value(t, host_marked_text(&fc), "ょを")
	}
}

// Converting a single key alone offers its letter first (`t` on か) and the Japanese next. Without
// Space nothing changes: Return commits the kana.
@(test)
test_every_single_letter_key_is_offered :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	mock := build_test_mock_dict(nil, nil)
	defer test_mock_dict_destroy(&mock)
	eng, eerr := engine.init(mock.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer engine.destroy(&eng)
	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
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
	controller_set_mode(ctl, INPUT_MODE_KANA)

	// Virtual key codes of a to z.
	codes := [26]u16{0x00, 0x0B, 0x08, 0x02, 0x0E, 0x03, 0x05, 0x04, 0x22, 0x26, 0x28, 0x25, 0x2E, 0x2D, 0x1F, 0x23, 0x0C, 0x0F, 0x01, 0x11, 0x20, 0x09, 0x0D, 0x07, 0x10, 0x06}
	for kc, i in codes {
		want := engine.ascii_byte_string(u8('a' + i))
		for convert in ([2]bool{true, false}) {
			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
			defer fake_client_destroy(&fc)
			c := fake_client_table(&fc)
			testing.expect(t, session_set_client_override(st, id, &c))
			defer _ = session_set_client_override(st, id, nil)
			testing.expect(t, controller_send_key_event(ctl, make_raw_char_event(want, kc, 0)), want)
			if convert {
				testing.expect(t, send_key(ctl, engine.Key{kind = .Space}), want)
				cands, focused := engine.session_seg_candidates(&entry.sess)
				if !testing.expect(t, len(cands) >= 2, want) do return
				testing.expect_value(t, focused, 0)
				testing.expect_value(t, cands[0].surface, want)
				testing.expect(t, cands[1].surface != want, want)
			}
			testing.expect(t, send_key(ctl, engine.Key{kind = .Enter}), want)
			testing.expect_value(t, fake_client_text(&fc) == want, convert)
		}
	}
}

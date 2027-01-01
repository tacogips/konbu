#+test
package engine

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"

@(test)
test_user_dict_validation_bounds_and_line_breaks :: proc(t: ^testing.T) {
	bad_utf8_bytes := [3]u8{0xFF, 0xFE, 0x80}
	bad_utf8 := string(bad_utf8_bytes[:])
	over_in := strings.repeat("あ", 70)
	defer delete(over_in)
	over_ph := strings.repeat("あ", 300)
	defer delete(over_ph)

	raw := [?]User_Dict_Input_Entry{
		{"", "空入力"},
		{"から", ""},
		{bad_utf8, "不正UTF8"},
		{"ふせい", bad_utf8},
		{"せい\x01ぎょ", "制御文字"},
		{"かいぎょう", "一行目\n二行目"},
		{"しーあーる", "一行目\r二行目"},
		{over_in, "入力長すぎ"},
		{"ながすぎ", over_ph},
		{"ヨロ", "よろしくお願いいたします。"}, // katakana input normalized to hiragana
		{"omw", "On my way!"},
		{"@", "user@example.com"},
	}

	ud, err := user_dict_build(raw[:])
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) do return
	defer user_dict_destroy(&ud)

	// Valid entries kept: かいぎょう, しーあーる (marked has_line_break), ヨロ->よろ, omw, @ = 5.
	testing.expect_value(t, len(ud.entries), 5)

	// Line-break phrases must NEVER be predicted.
	_, _, _, ok_lb1 := user_dict_find_best_prediction(&ud, .Kana, "かいぎ")
	testing.expect(t, !ok_lb1)
	_, _, _, ok_lb2 := user_dict_find_best_prediction(&ud, .Kana, "しーあ")
	testing.expect(t, !ok_lb2)

	// Katakana input normalized to hiragana matches hiragana prefix/exact.
	e_yoro, rem_y, ex_y, ok_y := user_dict_find_best_prediction(&ud, .Kana, "よろ")
	testing.expect(t, ok_y && ex_y && rem_y == 0)
	testing.expect_value(t, e_yoro.phrase, "よろしくお願いいたします。")

	// Non-kana prefix >= 2 letters matches; 1-letter non-exact does not; 1-char exact "@" does.
	_, _, _, ok_o1 := user_dict_find_best_prediction(&ud, .Other, "o")
	testing.expect(t, !ok_o1)
	e_om, rem_om, ex_om, ok_om := user_dict_find_best_prediction(&ud, .Other, "om")
	testing.expect(t, ok_om && !ex_om && rem_om == 1)
	testing.expect_value(t, e_om.phrase, "On my way!")
	e_at, rem_at, ex_at, ok_at := user_dict_find_best_prediction(&ud, .Other, "@")
	testing.expect(t, ok_at && ex_at && rem_at == 0)
	testing.expect_value(t, e_at.phrase, "user@example.com")
}

@(test)
test_user_dict_ranking_exact_shortest_dict_order :: proc(t: ^testing.T) {
	raw := [?]User_Dict_Input_Entry{
		{"よろしくおねがい", "長い方"},
		{"よろし", "一番目のよろし"},
		{"よろし", "二番目のよろし"},
		{"よろしく", "よろしくの方"},
		{"よろ", "完全一致のよろ"},
	}
	ud, err := user_dict_build(raw[:])
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) do return
	defer user_dict_destroy(&ud)

	// Exact input "よろ" beats all longer prefixes regardless of dict order.
	e1, rem1, ex1, ok1 := user_dict_find_best_prediction(&ud, .Kana, "よろ")
	testing.expect(t, ok1 && ex1 && rem1 == 0)
	testing.expect_value(t, e1.phrase, "完全一致のよろ")

	// When no exact match exists for "よろし" -> exact "よろし" beats "よろしく" and "よろしくおねがい",
	// and between two "よろし" entries, earlier dict_order wins.
	e2, rem2, ex2, ok2 := user_dict_find_best_prediction(&ud, .Kana, "よろし")
	testing.expect(t, ok2 && ex2 && rem2 == 0)
	testing.expect_value(t, e2.phrase, "一番目のよろし")

	// Test shortest remaining input when none is exact.
	raw2 := [?]User_Dict_Input_Entry{
		{"おせわになっております", "長い方"},
		{"おせわさ", "短い方A"},
		{"おせわし", "短い方B"},
	}
	ud2, err2 := user_dict_build(raw2[:])
	if !testing.expect_value(t, err2, runtime.Allocator_Error.None) do return
	defer user_dict_destroy(&ud2)

	e3, rem3, ex3, ok3 := user_dict_find_best_prediction(&ud2, .Kana, "おせわ")
	testing.expect(t, ok3 && !ex3 && rem3 == 1)
	testing.expect_value(t, e3.phrase, "短い方A")
}

@(test)
test_user_dict_borders_never_inside_longer_word :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"きょう", "今日", 3, 3, 1200},
		{"きょうと", "京都", 3, 3, 1200},
		{"は", "は", 5, 5, 700},
		{"よろ", "与呂", 3, 3, 2200},
		{"おせわ", "お世話", 3, 3, 1500},
	}
	rom := [?]Sess_Mock_Romaji{
		{"kyo", "きょ", ""}, {"u", "う", ""}, {"to", "と", ""}, {"ha", "は", ""},
		{"yo", "よ", ""}, {"ro", "ろ", ""}, {"o", "お", ""}, {"se", "せ", ""}, {"wa", "わ", ""},
		{"a", "あ", ""}, {"d", "っ", "d"},
	}
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	ud_raw := [?]User_Dict_Input_Entry{
		{"うと", "内側の誤一致"},      // inside "きょうと" -> must NOT match!
		{"せわ", "内側のせわ"},        // inside "おせわ" -> must NOT match!
		{"よろ", "よろしくお願いいたします。"},
		{"omw", "On my way!"},
	}
	ud, uerr := user_dict_build(ud_raw[:])
	if !testing.expect_value(t, uerr, runtime.Allocator_Error.None) do return
	defer user_dict_destroy(&ud)

	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	session_set_user_dict(&s, &ud)

	// 1. "きょうと" contains "うと" inside a single word -> must NOT match.
	for ch in string("kyouto") {
		_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
	}
	_, ok_inner := session_user_dict_lookup(&s, &ud)
	testing.expect(t, !ok_inner)

	// 2. "おせわ" contains "せわ" inside a single word -> must NOT match.
	session_reset(&s)
	for ch in string("osewa") {
		_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
	}
	_, ok_inner2 := session_user_dict_lookup(&s, &ud)
	testing.expect(t, !ok_inner2)

	// 3. "きょうはよろ" has phrase border before "よろ" -> MUST match.
	session_reset(&s)
	for ch in string("kyouhayoro") {
		_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
	}
	m_phrase, ok_phrase := session_user_dict_lookup(&s, &ud)
	testing.expect(t, ok_phrase)
	testing.expect_value(t, m_phrase.entry.phrase, "よろしくお願いいたします。")
	testing.expect(t, m_phrase.replace_start > 0)

	// 4. Script change border: "ABCよろ" -> kana "よろ" starts at letter->kana border.
	session_reset(&s)
	for ch in string("ABCyoro") {
		_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
	}
	m_sc, ok_sc := session_user_dict_lookup(&s, &ud)
	testing.expect(t, ok_sc)
	testing.expect_value(t, m_sc.replace_start, u16(3))
	testing.expect_value(t, m_sc.entry.phrase, "よろしくお願いいたします。")
	testing.expect(t, session_predict_set_match(&s, s.comp.gen, m_sc, true))
	out_sc, err_sc := session_key(&s, Key{kind = .Take_Prediction})
	testing.expect_value(t, err_sc, Error.None)
	testing.expect_value(t, out_sc.inserted, "ABCよろしくお願いいたします。")

	// 5. Non-kana entry after Japanese phrase: "きょうはom" -> matches "omw" -> "On my way!".
	for ch in string("kyouhaom") {
		_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
	}
	m_en, ok_en := session_user_dict_lookup(&s, &ud)
	testing.expect(t, ok_en)
	testing.expect_value(t, m_en.entry.phrase, "On my way!")
}

@(test)
test_user_dict_lookup_speed_2000_entries :: proc(t: ^testing.T) {
	raw := make([]User_Dict_Input_Entry, 2000)
	defer {
		for e in raw {
			delete(e.input)
			delete(e.phrase)
		}
		delete(raw)
	}
	for i in 0 ..< 1000 {
		raw[i] = User_Dict_Input_Entry{
			input  = fmt.aprintf("てすと%04d", i),
			phrase = fmt.aprintf("これはテスト文章の番号%04dでございます。", i),
		}
	}
	for i in 0 ..< 1000 {
		raw[1000 + i] = User_Dict_Input_Entry{
			input  = fmt.aprintf("key%04d", i),
			phrase = fmt.aprintf("Expanded phrase number %04d.", i),
		}
	}
	// Replace one with a pure-kana 2000-entry realistic target.
	delete(raw[500].input)
	raw[500].input = strings.clone("よろしくおねがいします")

	ud, err := user_dict_build(raw)
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) do return
	defer user_dict_destroy(&ud)
	testing.expect_value(t, len(ud.entries), 2000)

	// Measure 1,000 lookups and assert average < 0.1 ms (100 us) per lookup.
	N :: 1000
	t0 := time.tick_now()
	hits := 0
	for i in 0 ..< N {
		if (i & 1) == 0 {
			if _, _, _, ok := user_dict_find_best_prediction(&ud, .Kana, "よろし"); ok {
				hits += 1
			}
		} else {
			if _, _, _, ok := user_dict_find_best_prediction(&ud, .Other, "key050"); ok {
				hits += 1
			}
		}
	}
	dt_ns := time.duration_nanoseconds(time.tick_since(t0))
	avg_ms := (f64(dt_ns) / f64(N)) / 1e6
	testing.expect_value(t, hits, N)
	testing.expectf(t, avg_ms < 0.1, "expected user dict lookup < 0.1 ms with 2,000 entries, got %.6f ms", avg_ms)
}

@(test)
test_user_dict_single_n_geminate_and_multi_border_ranking :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"にほん", "日本", 3, 3, 1200},
		{"きょう", "今日", 3, 3, 1200},
		{"は", "は", 5, 5, 700},
		{"よろ", "与呂", 3, 3, 2200},
		{"かっ", "買っ", 3, 3, 1800},
	}
	rom := [?]Sess_Mock_Romaji{
		{"ni", "に", ""}, {"ho", "ほ", ""}, {"nn", "ん", ""}, {"ng", "ん", "g"}, {"ga", "が", ""},
		{"kyo", "きょ", ""}, {"u", "う", ""}, {"ha", "は", ""},
		{"yo", "よ", ""}, {"ro", "ろ", ""}, {"ka", "か", ""},
		{"tt", "っ", "t"}, {"ta", "た", ""},
	}
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	ud_raw := [?]User_Dict_Input_Entry{
		{"きょうはよろしくおねがいします", "今日はよろしくお願いいたします。"},
		{"よろ", "よろしくお願いいたします。"},
		{"gh", "https://github.com/"},
		{"tgh", "https://example.com/tgh"},
	}
	ud, uerr := user_dict_build(ud_raw[:])
	if !testing.expect_value(t, uerr, runtime.Allocator_Error.None) do return
	defer user_dict_destroy(&ud)

	s, serr := session_init(&eng, live = true, model_off = true)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	session_set_user_dict(&s, &ud)

	// 1. Single-n 'ん' flush followed by non-kana letters (`nihongh` -> `にほん` + `gh`):
	//    `g` advances reading to 3 with pending=1; border lookup must extract `"gh"` cleanly!
	for ch in string("nihongh") {
		_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
	}
	m_n, ok_n := session_user_dict_lookup(&s, &ud)
	if testing.expect(t, ok_n) {
		testing.expect_value(t, m_n.replace_start, u16(3))
		testing.expect_value(t, m_n.entry.phrase, "https://github.com/")
		testing.expect(t, session_predict_set_match(&s, s.comp.gen, m_n, true))
		out_n, err_n := session_key(&s, Key{kind = .Take_Prediction})
		testing.expect_value(t, err_n, Error.None)
		testing.expect_value(t, out_n.inserted, "日本https://github.com/")
	}

	// 2. Geminate 'っ' flush followed by pending letters (`kattgh` -> `かっ` + `tgh`).
	session_reset(&s)
	for ch in string("kattgh") {
		_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
	}
	m_tt, ok_tt := session_user_dict_lookup(&s, &ud)
	if testing.expect(t, ok_tt) {
		testing.expect_value(t, m_tt.replace_start, u16(2))
		testing.expect_value(t, m_tt.entry.phrase, "https://example.com/tgh")
	}

	// 3. Multi-border ranking: `きょうはよろ` matches both border 0 (`rem=9`, non-exact)
	//    and border 4 (`よろ`, exact, `rem=0`). Exact match MUST win over earlier border!
	session_reset(&s)
	for ch in string("kyouhayoro") {
		_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
	}
	m_two, ok_two := session_user_dict_lookup(&s, &ud)
	if testing.expect(t, ok_two) {
		testing.expect(t, m_two.is_exact)
		testing.expect_value(t, m_two.rem_runes, u16(0))
		testing.expect_value(t, m_two.entry.input, "よろ")
		testing.expect_value(t, m_two.entry.phrase, "よろしくお願いいたします。")
	}
}

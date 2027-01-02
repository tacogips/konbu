#+test
package engine

import "base:runtime"
import "core:strings"
import "core:testing"
import "konbu:core/segs"
import "konbu:model"

@(private = "file")
build_mixed_test_dict :: proc() -> Sess_Mock_Dict {
	entries := [?]Sess_Mock_Entry{
		// Natural Japanese words (Noun=3) & particles (Particle=5, attaches to Noun=3 in mock dict)
		{"これ", "これ", 3, 3, 900},
		{"は", "は", 5, 5, 600},
		{"が", "が", 5, 5, 600},
		{"を", "を", 5, 5, 600},
		{"に", "に", 5, 5, 600},
		{"の", "の", 5, 5, 600},
		{"と", "と", 5, 5, 600},
		{"も", "も", 5, 5, 600},
		{"で", "で", 5, 5, 600},
		{"へ", "へ", 5, 5, 600},
		{"です", "です", 5, 5, 800},
		{"みる", "見る", 3, 3, 1200},
		{"うごく", "動く", 3, 3, 1200},
		{"かえる", "変える", 3, 3, 1200},
		{"つかう", "使う", 3, 3, 1200},
		{"つかう", "つかう", 3, 3, 1250},
		{"つかう", "遣う", 3, 3, 1300},
		{"つかう", "仕う", 3, 3, 1350},
		{"この", "子の", 3, 3, 950},
		{"この", "此の", 3, 3, 1000},
		{"きょう", "今日", 3, 3, 1000},
		{"てんき", "天気", 3, 3, 1100},
		{"いい", "いい", 3, 3, 900},
		{"はし", "橋", 3, 3, 1200},
		{"はし", "箸", 3, 3, 1400},
		{"やま", "山", 3, 3, 1100},
		{"ちり", "地理", 3, 3, 1200},
		{"か", "か", 5, 5, 700},
		{"とは", "とは", 5, 5, 950},
		{"した", "した", 5, 5, 900},
		{"くる", "来る", 3, 3, 1200},
		{"かんせい", "完成", 3, 3, 800},
		// Deliberately fragmented/costly Kana-key equivalents for English words
		{"と", "戸", 1, 1, 4500},
		{"い", "胃", 1, 1, 4500},
		{"す", "酢", 1, 1, 4500},
		{"て", "手", 1, 1, 4500},
		{"ち", "血", 1, 1, 4500},
		{"み", "身", 1, 1, 4500},
		{"そ", "祖", 1, 1, 4500},
		{"ら", "等", 1, 1, 4500},
		{"り", "利", 1, 1, 4500},
		{"か", "蚊", 1, 1, 4500},
		{"く", "句", 1, 1, 4500},
		{"せ", "背", 1, 1, 4500},
		{"ん", "ん", 1, 1, 4500},
		{"し", "市", 1, 1, 4500},
		{"き", "木", 1, 1, 4500},
		{"な", "名", 1, 1, 4500},
		{"ほ", "穂", 1, 1, 4500},
		{"め", "目", 1, 1, 4500},
		{"ね", "根", 1, 1, 4500},
		{"る", "留", 1, 1, 4500},
		{"れ", "礼", 1, 1, 4500},
		{"こ", "子", 1, 1, 4500},
		{"さ", "差", 1, 1, 4500},
		{"ひ", "火", 1, 1, 4500},
		{"あ", "亜", 1, 1, 4500},
		{"う", "鵜", 1, 1, 4500},
		{"え", "絵", 1, 1, 4500},
		{"お", "尾", 1, 1, 4500},
	}
	rom := STANDARD_TEST_ROMAJI
	return build_sess_mock_dict(entries[:], rom[:])
}

@(private = "file")
us_kana_key_for_ascii :: proc(c: u8) -> Key {
	r: rune
	switch c {
	case 'a', 'A': r = 'ち'
	case 'b', 'B': r = 'こ'
	case 'c', 'C': r = 'そ'
	case 'd', 'D': r = 'し'
	case 'e', 'E': r = 'い'
	case 'f', 'F': r = 'は'
	case 'g', 'G': r = 'き'
	case 'h', 'H': r = 'く'
	case 'i', 'I': r = 'に'
	case 'j', 'J': r = 'ま'
	case 'k', 'K': r = 'の'
	case 'l', 'L': r = 'り'
	case 'm', 'M': r = 'も'
	case 'n', 'N': r = 'み'
	case 'o', 'O': r = 'ら'
	case 'p', 'P': r = 'せ'
	case 'q', 'Q': r = 'た'
	case 'r', 'R': r = 'す'
	case 's', 'S': r = 'と'
	case 't', 'T': r = 'か'
	case 'u', 'U': r = 'な'
	case 'v', 'V': r = 'ひ'
	case 'w', 'W': r = 'て'
	case 'x', 'X': r = 'さ'
	case 'y', 'Y': r = 'ん'
	case 'z', 'Z': r = 'つ'
	case '1': r = 'ぬ'
	case '2': r = 'ふ'
	case '3': r = 'あ'
	case '4': r = 'う'
	case '5': r = 'え'
	case '6': r = 'お'
	case '7': r = 'や'
	case '8': r = 'ゆ'
	case '9': r = 'よ'
	case '0': r = 'わ'
	case '-': r = 'ほ'
	case '_': r = 'ー'
	case '.': r = 'る'
	case '/': r = 'め'
	case ';': r = 'れ'
	case '[': r = '゛'
	case ')': r = 'を'
	case: r = rune(c)
	}
	return Key{kind = .Char, r = r, latin = c, jis_kana = true}
}

@(test)
test_bracket_readings_keep_typed_bodies_and_competing_closers :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"から", "から", 5, 5, 800}, {"かいぎ", "会議", 3, 3, 800},
		{"くも", "雲", 3, 3, 800}, {"のりこ", "のりこ", 3, 3, 800},
		{"なまえ", "名前", 3, 3, 800},
		{"さくら", "桜", 3, 3, 800}, {"がめん", "画面", 3, 3, 800},
		{"つかう", "使う", 3, 3, 800}, {"を", "を", 5, 5, 800},
		{"の", "の", 5, 5, 800}, {"と", "と", 5, 5, 800},
		{"です", "です", 5, 5, 800},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	cases := [?]struct {input, want: string}{
		{"(VPN)をつかう", "(VPN)を使う"},
		{"(VPN)をつかう", "(VPNを)使う"},
		{"(VPN)から(SQL)", "(VPN)から(SQL)"},
		{"(APIをつかう)", "(APIを使う)"},
		{"(linux)", "(linux)"},
		{"[42]", "[42]"},
		{"(PII)", "(PII)"},
		{"「Dell」のがめん", "「Dell」の画面"},
		{"(かいぎ)と(API)", "(会議)と(API)"},
		{"(さくら)です", "(桜)です"},
		{"(のりこ)", "(のりこ)"},
		{"(くも", "(雲"},
		{"[Osaka]でつかう", "[Osaka]で使う"},
		{"(Nagoya", "(Nagoya"},
		{"「Osaka」と「BGM」", "「Osaka」と「BGM」"},
	}
	variants := [?]bool{false, true}
	for tc, i in cases {
		for jis in variants {
			if jis && i == 1 do continue // Only US uses the same physical key for を and ).
			for live in variants {
				check_bracket_reading(t, &eng, tc.input, tc.want, jis, live)
			}
		}
	}

	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode = true
	type_bracket_test_keys(&s, "[uj5「", false) // ゛なまえ「
	set, err := build_mixed_candidates(&s, regular = false)
	if !testing.expect_value(t, err, Error.None) do return
	defer free_mixed_candidate_set(&set)
	for &cand in set.brackets[:set.bracket_count] {
		if len(cand.segs) > 1 && cand.segs[0].surface == "[" {
			testing.expect(t, cand.segs[1].is_typed_ascii, cand.surface)
		}
	}
}

@(test)
test_bracket_evidence_accounts_for_japanese_body :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"ふゆ", "冬", 3, 3, 800}, {"くち", "口", 3, 3, 800},
		{"あう", "合う", 3, 3, 800}, {"よ", "よ", 3, 3, 800},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	cases := [?]struct {input, typed: string}{
		{"(ふゆ)", "(28)"}, {"[ふゆ]", "[28]"}, {"「ふゆ」", "「28」"},
		{"(あうよ)", "(349)"}, {"[あうよ]", "[349]"}, {"「あうよ」", "「349」"},
		{"(うわあ)", "(403)"}, {"[えええ]", "[555]"},
		{"[くち]", "[ha]"}, {"[42]", "[42]"},
	}
	for jis in ([?]bool{false, true}) {
		for tc in cases {
			s, serr := session_init(&eng, live = true, model_off = false)
			if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
			defer session_destroy(&s)
			s.kana_mode = true
			type_bracket_test_keys(&s, tc.input, jis)
			set, err := build_mixed_candidates(&s, regular = false)
			if !testing.expect_value(t, err, Error.None) do return
			defer free_mixed_candidate_set(&set)
			found := false
			for &candidate, i in set.brackets[:set.bracket_count] {
				if candidate.surface != tc.typed do continue
				found = true
				base := model.Score{log_prob = -32, has_kkc_log_prob = true}
				scores := [?]model.Score{{log_prob = -30, has_kkc_log_prob = true}}
				reading := set.brackets[i:i + 1]
				winner := bracket_winner(base, scores[:], reading)
				testing.expectf(t, winner == -1, "%s against %s (JIS=%v)", tc.input, tc.typed, jis)
				scores[0].log_prob = -2
				testing.expect_value(t, bracket_winner(base, scores[:], reading), 0)
			}
			testing.expect(t, found, tc.typed)
		}
	}
}

@(test)
test_bracket_space_refresh_requires_word_choice :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{{"かい", "会", 3, 3, 800}}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode, s.word_navigation = true, true
	type_bracket_test_keys(&s, "(かい", false)
	set, err := build_mixed_candidates(&s, regular = false)
	if !testing.expect_value(t, err, Error.None) do return
	defer free_mixed_candidate_set(&set)
	if !testing.expect(t, set.bracket_count > 0) do return
	changed, apply_err := session_apply_mixed_sentence(&s, &set.brackets[0])
	if !testing.expect(t, changed && apply_err == .None && len(s.display_segs) > 1) do return
	if !testing.expect_value(t, open_seg_candidate_list(&s), Error.None) do return
	testing.expect(t, !s.words.refresh)
	if !testing.expect_value(t, pin_word(&s), Error.None) do return
	if !testing.expect_value(t, open_seg_candidate_list(&s), Error.None) do return
	testing.expect(t, s.words.refresh)
}

@(test)
test_bracket_list_yields_duplicate_to_focused_user_dictionary :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{{"ふゆ", "冬", 3, 3, 800}}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	ud, uerr := user_dict_build([]User_Dict_Input_Entry{{"ふゆ", "(28)"}}, 1, context.allocator)
	if !testing.expect_value(t, uerr, runtime.Allocator_Error.None) do return
	defer user_dict_destroy(&ud)
	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode = true
	session_set_user_dict(&s, &ud)
	type_bracket_test_keys(&s, "(ふゆ)", false)
	if !testing.expect_value(t, apply_paired_choice(&s, 0), Error.None) do return
	if !testing.expect(t, len(s.display_segs) > 1) do return
	s.focused_seg = 1
	if !testing.expect_value(t, s.display_segs[1].reading, "ふゆ") do return
	if !testing.expect_value(t, place_typed_candidate(&s, "(28)", 0, .None, true, cand_kind = .Symbol, bracket_reading = true), Error.None) do return
	if !testing.expect_value(t, prepend_user_dict_candidates(&s), Error.None) do return
	if !testing.expect_value(t, len(s.seg_cands), 1) do return
	testing.expect_value(t, s.seg_cands[0].kind, Seg_Candidate_Kind.User_Dict)
	testing.expect(t, !s.seg_cands[0].whole_comp)
}

@(test)
test_bracket_reading_rejects_overlapping_key_parts :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode = true
	type_bracket_test_keys(&s, "(a", false)

	path := Bracket_Path{count = 2}
	path.edges[0] = {0, 1, '(', false}
	path.edges[1] = path.edges[0]
	candidate, err := build_bracket_reading(&s, &path, context.allocator)
	defer free_single_mixed_cand(&candidate, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, candidate.surface, "")
	testing.expect_value(t, len(candidate.segs), 0)
}

@(test)
test_bracket_readings_offer_verified_body_beside_dictionary_conversion :: proc(t: ^testing.T) {
	entries := []Mock_Entry{
		{key = "くも", value = "雲", lid = 3, rid = 3, cost = 800},
		{key = "くも", value = "蜘蛛", lid = 3, rid = 3, cost = 1000},
		{key = "かいとかのののの", value = "試験", lid = 3, rid = 3, cost = 800},
		{key = "かいとかのののの", value = "検査", lid = 3, rid = 3, cost = 1000},
	}
	md := build_mock_dict(8, entries)
	defer mock_dict_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	cases := [?]struct {input, shown, ordinary, reused, whole: string}{
		{"(くも", "ョ蜘蛛", "(雲", "(蜘蛛", ""},
		{"(くも", "ュ蜘蛛", "(雲", "", ""},
		{"(くも", "ョ青", "(雲", "", ""},
		{"(くも", "ョクモ", "(雲", "", ""},
		// Three shorter typed prefixes outrank the whole run on key evidence.
		{"(testkkkk", "ョ検査", "(試験", "(検査", "(testkkkk"},
	}
	for tc in cases {
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = true
		type_bracket_test_keys(&s, tc.input, false)
		s.comp.has_result = true
		clear_session_segs(&s.display_segs, s.allocator)
		seg, cerr := clone_session_seg({
			start = 0, end = s.comp.reading, reading = active_reading(&s),
			surface = tc.shown, model_covered = true,
		}, s.allocator)
		if !testing.expect_value(t, cerr, runtime.Allocator_Error.None) do return
		if _, aerr := append(&s.display_segs, seg); aerr != .None {
			free_session_seg(&seg, s.allocator)
			testing.expect_value(t, aerr, runtime.Allocator_Error.None)
			return
		}
		set, err := build_mixed_candidates(&s, regular = false)
		if !testing.expect_value(t, err, Error.None) do return
		defer free_mixed_candidate_set(&set)
		ordinary, reused, whole := false, false, false
		for &candidate in set.brackets[:set.bracket_count] {
			testing.expect(t, display_segs_valid(&s, candidate.segs[:]), candidate.surface)
			whole = whole || candidate.surface == tc.whole
			if len(candidate.segs) != 2 || candidate.segs[1].is_typed_ascii do continue
			ordinary = ordinary || candidate.surface == tc.ordinary
			if candidate.surface != tc.ordinary {
				testing.expect_value(t, candidate.surface, tc.reused)
				reused = true
			}
		}
		testing.expect(t, ordinary, tc.shown)
		testing.expect_value(t, reused, tc.reused != "")
		if tc.whole != "" {
			testing.expect_value(t, set.bracket_count, MAX_BRACKET_CANDS)
			testing.expect(t, whole, tc.whole)
		}
	}
}

@(test)
test_bracket_reading_preserves_ordinary_mixed_span_while_typing :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	for close in ([?]bool{false, true}) {
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = true
		type_bracket_test_keys(&s, "(Osakaの", false)
		span := Mixed_Span{start = 1, end = 6, surf_len = 5, lid = eng.unknown_pos, rid = eng.unknown_pos}
		copy(span.surf_buf[:], "Osaka")
		ordinary, built, err := build_mixed_cand_from_spans(&s, {span}, 0, s.allocator)
		if !testing.expect(t, built && err == .None) do return
		defer free_single_mixed_cand(&ordinary, s.allocator)
		changed, apply_err := session_apply_mixed_sentence(&s, &ordinary)
		if !testing.expect(t, changed && apply_err == .None) do return
		// This models the pause selecting a reading with only a mark edge,
		// so the typed word will have to come from the live display.
		s.comp.has_result = true
		path := Bracket_Path{count = 1}
		path.edges[0] = {0, 1, '(', false}
		bracket, bracket_err := build_bracket_reading(&s, &path, s.allocator)
		defer free_single_mixed_cand(&bracket, s.allocator)
		if !testing.expect_value(t, bracket_err, Error.None) do return
		if !testing.expect_value(t, bracket.surface, "(Osakaの") do return
		testing.expect(t, !bracket.segs[1].is_typed_ascii)
		changed, apply_err = session_apply_mixed_sentence(&s, &bracket)
		if !testing.expect(t, changed && apply_err == .None) do return
		testing.expect_value(t, s.decided_mixed_count, 1)
		type_bracket_test_keys(&s, "みる)" if close else "みる", false)
		out, key_err := session_key(&s, {kind = .Enter})
		if !testing.expect_value(t, key_err, Error.None) do return
		testing.expect(t, strings.contains(out.inserted, "Osaka"), out.inserted)
	}
}

@(test)
test_bracket_candidates_keep_decided_word_across_two_pauses :: proc(t: ^testing.T) {
	md := build_mock_dict(8, []Mock_Entry{
		{key = "おなじ", value = "同じ", lid = 3, rid = 3, cost = 800},
	})
	defer mock_dict_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode = true
	type_bracket_test_keys(&s, "(Figma", false)
	path := Bracket_Path{count = 2}
	path.edges[0] = {0, 1, '(', false}
	path.edges[1] = {1, 6, 0, false}
	first, err := build_bracket_reading(&s, &path, s.allocator)
	if !testing.expect_value(t, err, Error.None) do return
	defer free_single_mixed_cand(&first, s.allocator)
	changed, apply_err := session_apply_mixed_sentence(&s, &first)
	if !testing.expect(t, changed && apply_err == .None) do return
	for part, i in ([?]string{"とお", "ud゛"}) {
		type_bracket_test_keys(&s, part, false)
		set, build_err := build_mixed_candidates(&s)
		if !testing.expect_value(t, build_err, Error.None) do return
		defer free_mixed_candidate_set(&set)
		want := "(Figmaとお" if i == 0 else "(Figmaと同じ"
		kept := -1
		extended := -1
		for &cand, j in set.brackets[:set.bracket_count] {
			if cand.surface == want do kept = j
			if cand.surface == "(Figmas6" do extended = j
		}
		if !testing.expect(t, kept >= 0, want) do return
		if i == 0 && testing.expect(t, extended >= 0) {
			score :: proc(lp: f32) -> model.Score { return {log_prob = lp, has_kkc_log_prob = true} }
			scores: [MAX_BRACKET_CANDS]model.Score
			set.brackets[kept].cheap_score = -BRACKET_OPEN_MARK_COST
			set.brackets[extended].cheap_score = 0
			n := set.bracket_count
			decided := s.decided_mixed[:s.decided_mixed_count]
			scores[kept], scores[extended] = score(-20.14), score(-20.18)
			testing.expect_value(t, bracket_winner(score(-30), scores[:n], set.brackets[:n], decided), kept)
			scores[extended] = score(-19.55)
			testing.expect_value(t, bracket_winner(score(-30), scores[:n], set.brackets[:n], decided), extended)
		}
		_, apply_err = session_apply_mixed_sentence(&s, &set.brackets[kept])
		if !testing.expect_value(t, apply_err, Error.None) do return
	}
	out, key_err := session_key(&s, {kind = .Enter})
	testing.expect_value(t, key_err, Error.None)
	testing.expect_value(t, out.inserted, "(Figmaと同じ")
}

@(test)
test_bracket_search_needs_a_model :: proc(t: ^testing.T) {
	md := build_mock_dict(8, []Mock_Entry{{key = "かい", value = "会", lid = 3, rid = 3, cost = 800}})
	defer mock_dict_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	for model_off in ([?]bool{false, true}) {
		s, serr := session_init(&eng, live = true, model_off = model_off)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = true
		type_bracket_test_keys(&s, "(API", false)
		testing.expect_value(t, session_may_have_bracket_span(&s), !model_off)
		set, err := build_mixed_candidates(&s)
		if !testing.expect_value(t, err, Error.None) do return
		defer free_mixed_candidate_set(&set)
		testing.expect_value(t, set.bracket_count > 0, !model_off)
	}
}

@(test)
test_bracket_ascii_closer_uses_paired_japanese_conversion :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"さとう", "砂糖", 3, 3, 800}, {"さとう", "佐藤", 3, 3, 1000}, {"です", "です", 5, 5, 800},
	}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode = true
	type_bracket_test_keys(&s, "[さとう]です", false)
	s.comp.has_result = true
	// A model result for the body can differ from the dictionary pair conversion.
	shown, cerr := clone_session_seg({start = 1, end = 4, reading = "さとう", surface = "佐藤", model_covered = true}, s.allocator)
	if !testing.expect_value(t, cerr, runtime.Allocator_Error.None) do return
	clear_session_segs(&s.display_segs, s.allocator)
	if _, aerr := append(&s.display_segs, shown); aerr != .None {
		free_session_seg(&shown, s.allocator)
		testing.expect_value(t, aerr, runtime.Allocator_Error.None)
		return
	}
	set, err := build_mixed_candidates(&s, regular = false)
	if !testing.expect_value(t, err, Error.None) do return
	defer free_mixed_candidate_set(&set)
	if testing.expect(t, set.bracket_count > 0) do testing.expect_value(t, set.brackets[0].surface, "[砂糖]です")
}

@(test)
test_bracket_space_list_keeps_one_entry_across_scopes :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)
	for late in ([?]bool{false, true}) {
		s, serr := session_init(&eng, live = false, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = true
		type_bracket_test_keys(&s, "(JTB)", false)
		_, _ = session_key(&s, {kind = .Space})
		if !testing.expect(t, len(s.display_segs) > 1) do return
		if late {
			_, _ = session_key(&s, {kind = .Space})
			session_set_kana_list_decision(&s, s.comp.gen, true)
			if !testing.expect(t, session_reorder_kana_letters_first(&s)) do return
			testing.expect_value(t, s.seg_cands[1].surface, "(JTBを")
			testing.expect_value(t, s.seg_cands[1].span_split, 4)
		} else {
			// The existing list can contain this text as a segment replacement.
			if !testing.expect_value(t, place_typed_candidate(&s, "(JTBを", 0, .None, false), Error.None) do return
			if !testing.expect_value(t, inject_typed_candidates(&s), Error.None) do return
		}
		candidates, _ := session_seg_candidates(&s)
		count := 0
		for cand in candidates do count += 1 if cand.surface == "(JTBを" else 0
		testing.expect_value(t, count, 1)
	}
}

@(test)
test_bracket_winner_requires_model_margin_after_weak_key_evidence :: proc(t: ^testing.T) {
	base := model.Score{log_prob = -2, has_kkc_log_prob = true}
	cases := [?]struct {lead, key_evidence: f32, winner: int}{
		{0.49, 0, -1},
		{0.50, 0, -1},
		{0.51, 0, 0},
		{0.49, 1, -1},
		{0.51, -0.02, -1},
		{0.54, -0.02, 0},
	}
	for tc in cases {
		scores := [?]model.Score{{log_prob = base.log_prob + tc.lead, has_kkc_log_prob = true}}
		cands := [?]Mixed_Sentence_Cand{{cheap_score = tc.key_evidence}}
		testing.expect_value(t, bracket_winner(base, scores[:], cands[:]), tc.winner)
	}
	// A stronger typed spelling must not outrank the better model reading.
	scores := [?]model.Score{
		{log_prob = -1, has_kkc_log_prob = true},
		{log_prob = -1.25, has_kkc_log_prob = true},
	}
	cands := [?]Mixed_Sentence_Cand{{}, {cheap_score = 1}}
	testing.expect_value(t, bracket_winner(base, scores[:], cands[:]), 0)
}

@(private = "file")
check_bracket_reading :: proc(t: ^testing.T, eng: ^Engine, input, want: string, jis, live: bool) {
	s, serr := session_init(eng, live = live, model_off = false)
	if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode = true
	type_bracket_test_keys(&s, input, jis)
	set, err := build_mixed_candidates(&s, regular = false)
	if !testing.expect_value(t, err, Error.None) do return
	defer free_mixed_candidate_set(&set)
	found := false
	for &candidate in set.brackets[:set.bracket_count] {
		found = found || candidate.surface == want
		testing.expect(t, display_segs_valid(&s, candidate.segs[:]), candidate.surface)
		for seg in candidate.segs {
			if !seg.is_typed_ascii do continue
			key_index := 0
			for key in s.typed.entries[:s.typed.count] {
				if u16(key.prev_reading) < seg.start || u16(key.reading) > seg.end do continue
				if testing.expect(t, key_index < len(seg.surface), candidate.surface) {
					testing.expect_value(t, seg.surface[key_index], key.latin)
				}
				key_index += 1
			}
			testing.expect_value(t, key_index, len(seg.surface))
		}
	}
	if !testing.expectf(t, found, "%s from %s (JIS=%v, live=%v)", want, input, jis, live) {
		for &candidate in set.brackets[:set.bracket_count] do testing.expectf(t, false, "offered %q", candidate.surface)
	}
}

@(private = "file")
type_bracket_test_keys :: proc(s: ^Session, input: string, jis: bool) {
	voice: u8 = '@' if jis else '['
	for r, offset in input {
		k := Key{kind = .Char, jis_kana = true}
		switch r {
		case '(': k.r, k.latin = ('ゅ' if jis else 'ょ'), '('
		case ')': k.r, k.latin = ('ょ' if jis else 'を'), ')'
		case 'を': k.r, k.latin = 'を', ('0' if jis else ')')
		case '[': k.r, k.latin = ('゜' if jis else '゛'), '['
		case ']': k.r, k.latin = ('む' if jis else '゜'), ']'
		case '「': k.r, k.latin = r, ('{' if jis else '}')
		case '」': k.r, k.latin = r, ('}' if jis else '+')
		case 'ら': k.r, k.latin = r, 'o'
		case 'さ': k.r, k.latin = r, 'x'
		case 'め': k.r, k.latin = r, '/'
		case 'ぎ', 'が', 'で':
			key := us_kana_key_for_ascii('g' if r == 'ぎ' else 't' if r == 'が' else 'w')
			_, _ = session_key(s, key)
			k.r, k.latin = '゛', voice
		case 'V': k.r, k.latin = 'ゐ', 'V'
		case:
			width := 1 if r < 128 else 3
			type_kana_mixed_str(s, input[offset:offset + width])
			continue
		}
		_, _ = session_key(s, k)
	}
}

@(private = "file")
type_kana_mixed_str :: proc(s: ^Session, text: string) {
	kana_to_lat :: proc(r: rune) -> (u8, bool) {
		switch r {
		case 'こ': return 'b', true
		case 'れ': return ';', true
		case 'は': return 'f', true
		case 'を': return ')', true
		case 'に': return 'i', true
		case 'の': return 'k', true
		case 'と': return 's', true
		case 'も': return 'm', true
		case 'て': return 'w', true
		case 'す': return 'r', true
		case 'み': return 'n', true
		case 'る': return '.', true
		case 'う': return '4', true
		case 'く': return 'h', true
		case 'か': return 't', true
		case 'え': return '5', true
		case 'つ': return 'z', true
		case 'あ': return '3', true
		case 'き': return 'g', true
		case 'ょ': return '(', true
		case 'い': return 'e', true
		case 'ん': return 'y', true
		case 'し': return 'd', true
		case 'た': return 'q', true
		case 'や': return '7', true
		case 'よ': return '9', true
		case 'ま': return 'j', true
		case 'ち': return 'a', true
		case 'り': return 'l', true
		case '゛': return '[', true
		case 'へ': return '=', true
		case 'ふ': return '2', true
		case 'ゆ': return '8', true
		case 'お': return '6', true
		case 'わ': return '0', true
		}
		return 0, false
	}
	for r in text {
		if r >= 0x21 && r <= 0x7E {
			_, _ = session_key(s, us_kana_key_for_ascii(u8(r)))
		} else if r == 'で' {
			_, _ = session_key(s, Key{kind = .Char, r = 'て', latin = 'w', jis_kana = true})
			_, _ = session_key(s, Key{kind = .Char, r = '゛', latin = '[', jis_kana = true})
		} else if r == 'が' {
			_, _ = session_key(s, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})
			_, _ = session_key(s, Key{kind = .Char, r = '゛', latin = '[', jis_kana = true})
		} else if r == 'ご' {
			_, _ = session_key(s, Key{kind = .Char, r = 'こ', latin = 'b', jis_kana = true})
			_, _ = session_key(s, Key{kind = .Char, r = '゛', latin = '[', jis_kana = true})
		} else if lat, ok := kana_to_lat(r); ok {
			_, _ = session_key(s, Key{kind = .Char, r = r, latin = lat, jis_kana = true})
		}
	}
}

@(test)
test_mixed_latin_ngram_model_compact_and_separates :: proc(t: ^testing.T) {
	// Point 2: compact <= 50 KB character n-gram model (not a word list).
	testing.expect(t, len(LATIN_TRIGRAM_NLL) <= 50 * 1024)
	testing.expect(t, len(LATIN_TRIGRAM_NLL) == 27 * 27 * 27)

	good_words := [?]string{"server", "config", "kernel", "parser", "docker", "implementation"}
	jp_keys := [?]string{"fdfd", "kbf;f", "g(4k", "q3w2", "zxcvq"}

	for w in good_words {
		nll, cnt := latin_word_nll(w)
		testing.expect(t, cnt >= 4)
		testing.expectf(t, nll < 3.2, "expected real word %s to have low NLL, got %.3f", w, nll)
	}
	for g in jp_keys {
		nll, cnt := latin_word_nll(g)
		if cnt >= 2 {
			testing.expectf(t, nll > 3.6, "expected Kana-key gibberish %s to have high NLL, got %.3f", g, nll)
		}
	}
}

@(test)
test_mixed_key_boundaries_voicing_and_romaji :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Kana mode: voiced particle (`が` = `か` + `゛`, `で` = `て` + `゛`) marks voiced_rune and ends typed run.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "serverがうごく")
		bm, ok := extract_key_boundaries(&s, 0)
		testing.expect(t, ok)
		testing.expect_value(t, bm.n_runes, u16(10)) // s,e,r,v,e,r,が,う,ご,く
		testing.expect(t, bm.voiced_rune[6])          // `が`
		testing.expect(t, !bm.voiced_rune[5])         // `r`

		// Extracting across `が` MUST flag `has_voicing = true` so voiced particles end the run!
		sbuf: [64]u8; fbuf: [64]u8
		_, _, hv, _, _ := extract_span_typed(&s, &bm, 0, 7, sbuf[:], fbuf[:], false)
		testing.expect(t, hv)

		ss, fs, hv2, _, ok2 := extract_span_typed(&s, &bm, 0, 6, sbuf[:], fbuf[:], false)
		testing.expect(t, ok2 && !hv2)
		testing.expect_value(t, ss, "server")
		testing.expect_value(t, fs, "server")
	}

	// 2. Romaji mode: carry/flush + trailing pending consonant (`server` ends in pending `r`).
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("korehaserver") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		bm, ok := extract_key_boundaries(&s, 0)
		testing.expect(t, ok)
		testing.expect(t, bm.trailing_pend_keys == 1) // trailing pending 'r'
		sbuf: [64]u8; fbuf: [64]u8
		// `これ` [0,2), `は` [2,3), `server` [3, n_runes) + trailing pending 'r'
		ss, fs, hv, ht, ok2 := extract_span_typed(&s, &bm, 3, bm.n_runes, sbuf[:], fbuf[:], true)
		testing.expect(t, ok2 && !hv && ht)
		testing.expect_value(t, ss, "serve")
		testing.expect_value(t, fs, "server")
	}
}

@(test)
test_mixed_skip_gate_lattice_long_spans_and_eos :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Pure natural Japanese with good cost everywhere is spared by the skip gate!
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "これはいいはしです")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, set.skipped)
		testing.expect_value(t, set.count, 0)
	}

	// 2. Mixed sentence (middle typed span): <= 6 candidates, left & right Japanese converted properly.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "これはserverです")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		testing.expect(t, set.count >= 1 && set.count <= MAX_MIXED_CANDS)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == "これはserverです" {
				found = true
				break
			}
		}
		testing.expect(t, found)

		// Point 4: EOS `。` appended ONLY when nothing lexical follows the composition.
		sc: [MAX_MIXED_CANDS + 1]string
		arena: [(MAX_MIXED_CANDS + 1) * (MAX_MIXED_SURF_BYTES + 8)]u8
		n1, eos1 := prepare_mixed_scoring_candidates(&set, "", {}, sc[:], arena[:])
		testing.expect(t, eos1 && n1 == set.count + 1)
		for i in 0 ..< n1 {
			testing.expect(t, strings.has_suffix(sc[i], "。"))
		}
		n2, eos2 := prepare_mixed_scoring_candidates(&set, "を確認する", model.default_context_range(), sc[:], arena[:])
		testing.expect(t, !eos2 && n2 == set.count + 1)
		for i in 0 ..< n2 {
			testing.expect(t, !strings.has_suffix(sc[i], "。"))
		}
	}

	// 3. Long typed span (> 9 keys, up to 24 keys): e.g. 14-char `implementation` in Kana mode.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "implementationをみる")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == "implementationを見る" {
				found = true
				break
			}
		}
		testing.expect(t, found)
	}

	// 4. Two separate typed spans inside one live composition (`PythonとRustをみる`).
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		// 4. Two separate typed spans inside one live composition (`PythonでRustをみる`).
		type_kana_mixed_str(&s, "PythonでRustをみる")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == "PythonでRustを見る" && set.cands[i].span_count == 2 {
				found = true
				break
			}
		}
		testing.expect(t, found)
	}
}

@(test)
test_mixed_decision_margins_keep_whole_particle_guard_and_persistence :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Keep-whole rule (within 0.5) WITH particle guard (never swallow a single trailing particle).
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "serverは")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)

		idx_part := -1
		idx_full := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "serverは" do idx_part = i
			if set.cands[i].surface == "serverf" do idx_full = i
		}
		testing.expect(t, idx_part >= 0 && idx_full >= 0)

		scores := make([]model.Score, set.count + 1)
		defer delete(scores)
		scores[0] = model.Score{log_prob = -10.0, kkc_log_prob = 0, has_kkc_log_prob = true}
		for i in 0 ..< set.count {
			scores[i + 1] = model.Score{log_prob = -12.0, kkc_log_prob = 0, has_kkc_log_prob = true}
		}
		// `serverは` beats JP by +3.0, `serverf` beats JP by +2.7 (within 0.5 of `serverは`).
		scores[idx_part + 1].log_prob = -7.0
		scores[idx_full + 1].log_prob = -7.3

		// With particle guard ON: `serverは` MUST stay winner (never swallow trailing `は`).
		dec_guard := decide_mixed_candidate(&s, &set, scores, "", "", {}, use_keep_whole = true, use_particle_guard = true)
		testing.expect(t, dec_guard.accept)
		testing.expect_value(t, dec_guard.winner_idx, idx_part)

		// Without particle guard (A/B counterfactual): keep-whole would swallow `は` into `serverf`!
		dec_no_guard := decide_mixed_candidate(&s, &set, scores, "", "", {}, use_keep_whole = true, use_particle_guard = false)
		testing.expect(t, dec_no_guard.accept)
		testing.expect_value(t, dec_no_guard.winner_idx, idx_full)
	}

	// 2. Keep-whole DOES keep a cut-inside word whole when extension is NOT a single trailing particle,
	//    AND DOES keep `canvasは` over `canvaとは` (because `は` follows `canvas`).
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "canvasは")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)

		// Synthesize a minimal 2-candidate comparison: `canvaとは` vs `canvasは`.
		sp_short := Mixed_Span{start = 0, end = 5, surf_len = 5, lid = eng.unknown_pos, rid = eng.unknown_pos}
		copy(sp_short.surf_buf[:5], transmute([]u8)string("canva"))
		sp_long := Mixed_Span{start = 0, end = 6, surf_len = 6, lid = eng.unknown_pos, rid = eng.unknown_pos}
		copy(sp_long.surf_buf[:6], transmute([]u8)string("canvas"))
		mc_short, ok1, _ := build_mixed_cand_from_spans(&s, {sp_short}, 0, context.allocator)
		mc_long, ok2, _ := build_mixed_cand_from_spans(&s, {sp_long}, 0, context.allocator)
		testing.expect(t, ok1 && ok2)
		defer {
			free_single_mixed_cand(&mc_short, context.allocator)
			free_single_mixed_cand(&mc_long, context.allocator)
		}
		fake_set := Mixed_Candidate_Set{count = 2}
		fake_set.cands[0] = mc_short
		fake_set.cands[1] = mc_long

		sc := [3]model.Score{
			{log_prob = -12.0, kkc_log_prob = 0, has_kkc_log_prob = true},
			{log_prob = -8.0, kkc_log_prob = 0, has_kkc_log_prob = true}, // canvaとは (+4.0)
			{log_prob = -8.3, kkc_log_prob = 0, has_kkc_log_prob = true}, // canvasは (+3.7, within 0.5!)
		}
		dec_kw := decide_mixed_candidate(&s, &fake_set, sc[:], "", "", {}, use_keep_whole = true, use_particle_guard = true)
		testing.expect(t, dec_kw.accept)
		testing.expect_value(t, dec_kw.winner_idx, 1) // kept `canvas` whole before `は`!
	}

	// 3. Decided-span persistence hysteresis (Point 5): stays while more is typed unless JP wins by > 0.5.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "これはserverです")
		set1, _ := build_mixed_candidates(&s, context.allocator)
		defer free_mixed_candidate_set(&set1)
		win_i := -1
		for i in 0 ..< set1.count {
			if set1.cands[i].surface == "これはserverです" {
				win_i = i
				break
			}
		}
		testing.expect(t, win_i >= 0)
		changed, aerr := session_apply_mixed_decision(&s, &set1, Mixed_Decision{accept = true, winner_idx = win_i})
		testing.expect_value(t, aerr, Error.None)
		testing.expect(t, changed)
		testing.expect_value(t, s.decided_mixed_count, 1)

		// Rebuild set with decided_mixed active: prev_decided_idx is guaranteed present!
		set2, _ := build_mixed_candidates(&s, context.allocator)
		defer free_mixed_candidate_set(&set2)
		testing.expect(t, set2.has_prev_decided && set2.prev_decided_idx >= 0)

		scores := make([]model.Score, set2.count + 1)
		defer delete(scores)
		// JP beats decided span by 0.3 (<= 0.5): decided span MUST stay!
		scores[0] = model.Score{log_prob = -10.0, kkc_log_prob = 0, has_kkc_log_prob = true}
		for i in 0 ..< set2.count {
			scores[i + 1] = model.Score{log_prob = -15.0, kkc_log_prob = 0, has_kkc_log_prob = true}
		}
		scores[set2.prev_decided_idx + 1].log_prob = -10.3
		dec_stay := decide_mixed_candidate(&s, &set2, scores, "", "")
		testing.expect(t, dec_stay.accept)
		testing.expect_value(t, dec_stay.winner_idx, set2.prev_decided_idx)
		testing.expect(t, !dec_stay.reverted_to_jp)

		// JP beats decided span by 0.8 (> 0.5): reverts cleanly to Japanese!
		scores[set2.prev_decided_idx + 1].log_prob = -10.8
		dec_rev := decide_mixed_candidate(&s, &set2, scores, "", "")
		testing.expect(t, !dec_rev.accept)
		testing.expect(t, dec_rev.reverted_to_jp)
		rev_changed, rerr := session_apply_mixed_decision(&s, &set2, dec_rev)
		testing.expect_value(t, rerr, Error.None)
		testing.expect(t, rev_changed)
		testing.expect_value(t, s.decided_mixed_count, 0)
	}
}

@(test)
test_mixed_candidate_list_unbroken_run_model_off_and_editing :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Unbroken run rule (Point 6): works with `model_off = true` and unknown/misspelt words (`これはarchtype`),
	//    offers `archtype` before `;farchtype` and before segment's own letters on every segment it touches;
	//    preview leaves display_segs intact (Escape restores cleanly); choosing merges and reconverts!
	{
		s, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true

		type_kana_mixed_str(&s, "これはarchtype")
		orig_marked := make([dynamic]u8)
		defer delete(orig_marked)
		for sg in s.display_segs {
			append(&orig_marked, ..transmute([]u8)sg.surface)
		}
		testing.expect(t, len(s.display_segs) >= 2)

		// Press Space, move Right onto the first segment inside `archtype`.
		_, _ = session_key(&s, Key{kind = .Space})
		_, _ = session_key(&s, Key{kind = .Right})
		cands, _ := session_seg_candidates(&s)
		idx_arch := -1
		idx_wider := -1
		for c, i in cands {
			if c.surface == "archtype" do idx_arch = i
			if strings.has_suffix(c.surface, "archtype") && len(c.surface) > len("archtype") && idx_wider < 0 do idx_wider = i
		}
		testing.expectf(t, idx_arch >= 1, "expected 'archtype' unbroken run in candidate list (got %d cands)", len(cands))
		if idx_wider >= 0 {
			testing.expect(t, idx_arch < idx_wider)
		}

		// Navigate Down to `archtype` -> previews `これはarchtype` without corrupting Escape!
		for _ in 0 ..< idx_arch {
			_, _ = session_key(&s, Key{kind = .Down})
		}
		testing.expect(t, s.mixed_span_preview)
		testing.expect_value(t, string(s.mixed_preview_buf[:s.mixed_preview_len]), "これはarchtype")

		// Escape restores original marked text without loss!
		oesc, _ := session_key(&s, Key{kind = .Escape})
		testing.expect(t, !s.mixed_span_preview)
		testing.expect_value(t, oesc.marked, string(orig_marked[:]))

		// Re-open Space -> Right -> select `archtype` -> Enter commits `これはarchtype`!
		_, _ = session_key(&s, Key{kind = .Space})
		_, _ = session_key(&s, Key{kind = .Right})
		cands2, _ := session_seg_candidates(&s)
		idx2 := -1
		for c, i in cands2 {
			if c.surface == "archtype" { idx2 = i; break }
		}
		testing.expect(t, idx2 >= 1)
		for _ in 0 ..< idx2 {
			_, _ = session_key(&s, Key{kind = .Down})
		}
		ocom, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, ocom.inserted, "これはarchtype")
	}

	// 2. Typed span as own segment: turn to Japanese reading and back, number key selection,
	//    and place-2 particle alternate (`serverは` <-> `serverf`).
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true

		type_kana_mixed_str(&s, "serverは")
		set, _ := build_mixed_candidates(&s, context.allocator)
		defer free_mixed_candidate_set(&set)
		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "serverは" { win_i = i; break }
		}
		testing.expect(t, win_i >= 0)
		_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
		testing.expect(t, len(s.display_segs) == 2 && s.display_segs[0].surface == "server" && s.display_segs[1].surface == "は")

		// Space on `server` segment: index 0 is `server`, place 2 (index 1) is `serverf`, and Japanese reading is in list!
		_, _ = session_key(&s, Key{kind = .Space})
		cands, f := session_seg_candidates(&s)
		testing.expect_value(t, f, 0)
		testing.expect(t, len(cands) >= 3)
		testing.expect_value(t, cands[0].surface, "server")
		testing.expect_value(t, cands[1].surface, "serverf")

		// Number key 2 selects `serverf` (place 2), then Enter commits `serverf`!
		onum, _ := session_key(&s, Key{kind = .Char, r = '2', latin = '2'})
		if len(onum.inserted) > 0 {
			testing.expect_value(t, onum.inserted, "serverf")
		} else {
			testing.expect_value(t, onum.marked, "serverf")
			ocom2, _ := session_key(&s, Key{kind = .Enter})
			testing.expect_value(t, ocom2.inserted, "serverf")
		}
	}

	// 3. Single-key Space STILL puts its letter/digit first (existing rule preserved).
	{
		s, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true
		_, _ = session_key(&s, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})
		_, _ = session_key(&s, Key{kind = .Space})
		cands, _ := session_seg_candidates(&s)
		testing.expect(t, len(cands) >= 2 && cands[0].surface == "t")
	}
}

@(test)
test_mixed_settle_cap40_and_prefix_trim_keep_decided_spans :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	s, serr := session_init(&eng, live = true, model_off = false)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&s)
	s.kana_mode = true

	// Install a decided span at [3, 9) (`server`), then settle past it and shift prefix!
	type_kana_mixed_str(&s, "これはserverです")
	set, _ := build_mixed_candidates(&s, context.allocator)
	defer free_mixed_candidate_set(&set)
	win_i := -1
	for i in 0 ..< set.count {
		if set.cands[i].surface == "これはserverです" { win_i = i; break }
	}
	testing.expect(t, win_i >= 0)
	_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
	testing.expect_value(t, s.decided_mixed_count, 1)
	testing.expect_value(t, s.decided_mixed[0].start, u16(3))
	testing.expect_value(t, s.decided_mixed[0].end, u16(9))

	// Shift prefix by 3 runes (simulating cap-40 trim of leading `これは`): span shifts to [0, 6)!
	decided_mixed_on_trim(&s, 3)
	testing.expect_value(t, s.decided_mixed_count, 1)
	testing.expect_value(t, s.decided_mixed[0].start, u16(0))
	testing.expect_value(t, s.decided_mixed[0].end, u16(6))

	// Shift prefix past the span (by 6): span is cleanly retired (count == 0, no underflow)!
	decided_mixed_on_trim(&s, 6)
	testing.expect_value(t, s.decided_mixed_count, 0)

	// Verify cap-40 live composition with a decided typed span does not crash or corrupt reading.
	_, _ = session_key(&s, Key{kind = .Escape})
	type_kana_mixed_str(&s, "これはserverです")
	set2, _ := build_mixed_candidates(&s, context.allocator)
	defer free_mixed_candidate_set(&set2)
	win2 := -1
	for i in 0 ..< set2.count {
		if set2.cands[i].surface == "これはserverです" { win2 = i; break }
	}
	if win2 >= 0 {
		_, _ = session_apply_mixed_decision(&s, &set2, Mixed_Decision{accept = true, winner_idx = win2})
	}
	// Type 36 more kana past the 40-kana cap to exercise rollover/trim!
	for _ in 0 ..< 9 {
		type_kana_mixed_str(&s, "はしです")
	}
	testing.expect(t, s.comp.reading <= u16(segs.MAX_SEGMENTS))
	ocom, _ := session_key(&s, Key{kind = .Enter})
	testing.expect(t, len(ocom.inserted) > 0)
}

@(test)
test_mixed_adjacent_span_coalescing_and_dedup :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Compound / consonant-cluster words stay a SINGLE coalesced span (never split across
	//    two adjacent segments) and keep the real trailing-particle alternate at index 1.
	for tc in ([?][3]string{
		{"benchmarkの", "benchmark", "benchmarkk"},
		{"timestampの", "timestamp", "timestampk"},
		{"namespaceに", "namespace", "namespacei"},
	}) {
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true

		type_kana_mixed_str(&s, tc[0])
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)

		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == tc[0] {
				win_i = i
				break
			}
		}
		testing.expectf(t, win_i >= 0, "expected %s in mixed candidates", tc[0])
		if win_i >= 0 {
			testing.expect_value(t, set.cands[win_i].span_count, 1)
			testing.expect_value(t, len(set.cands[win_i].segs), 2)
			testing.expect_value(t, set.cands[win_i].segs[0].surface, tc[1])

			_, aerr := session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
			testing.expect_value(t, aerr, Error.None)
			testing.expect_value(t, len(s.display_segs), 2)
			testing.expect_value(t, s.display_segs[0].surface, tc[1])

			_, _ = session_key(&s, Key{kind = .Space})
			cands, _ := session_seg_candidates(&s)
			testing.expect(t, len(cands) >= 2)
			testing.expect_value(t, cands[0].surface, tc[1])
			testing.expect_value(t, cands[1].surface, tc[2])
		}
	}

	// 2. append_mixed_cand_unique prefers strictly fewer spans on surface collision.
	{
		set := Mixed_Candidate_Set{allocator = context.allocator, prev_decided_idx = -1}
		defer free_mixed_candidate_set(&set)
		frag := Mixed_Sentence_Cand{
			surface     = strings.clone("benchmarkの"),
			span_count  = 2,
			cheap_score = 18.0,
		}
		idx1, add1 := append_mixed_cand_unique(&set, &frag)
		testing.expect(t, add1 && idx1 == 0)
		testing.expect_value(t, set.cands[0].span_count, 2)

		merged := Mixed_Sentence_Cand{
			surface     = strings.clone("benchmarkの"),
			span_count  = 1,
			cheap_score = 15.0,
		}
		idx2, add2 := append_mixed_cand_unique(&set, &merged)
		testing.expect(t, add2 && idx2 == 0)
		testing.expect_value(t, set.count, 1)
		testing.expect_value(t, set.cands[0].span_count, 1)
		testing.expect_value(t, set.cands[0].cheap_score, f32(18.0))
	}
}

@(test)
test_mixed_romaji_pending_backspace_flush_and_kana_voicing :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Romaji Backspace on pending byte invalidates trailing-pending decided_mixed and reconverts.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("korehaserver") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		testing.expect(t, s.kana_state.pending_len == 1)
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "これはserver" { win_i = i; break }
		}
		testing.expect(t, win_i >= 0)
		_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
		testing.expect_value(t, s.decided_mixed_count, 1)
		testing.expect(t, s.decided_mixed[0].has_trailing_pend)

		// Press Backspace on pending 'r': trailing-pending decided_mixed MUST be cleared!
		obs, berr := session_key(&s, Key{kind = .Backspace})
		testing.expect_value(t, berr, Error.None)
		testing.expect_value(t, s.kana_state.pending_len, u8(0))
		testing.expect_value(t, s.decided_mixed_count, 0)
		testing.expect(t, !strings.contains(obs.marked, "serve"))
	}

	// 2. Romaji flush on Space keeps trailing 'n' inside decided_mixed (never splits into `pytho` + `ん`)!
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("korehapython") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		testing.expect(t, s.kana_state.pending_len == 1 && s.kana_state.pending[0] == 'n')
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "これはpython" { win_i = i; break }
		}
		testing.expect(t, win_i >= 0)
		_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
		testing.expect_value(t, s.decided_mixed_count, 1)
		testing.expect(t, s.decided_mixed[0].has_trailing_pend)

		// Press Space -> flushes pending 'n': span MUST extend to "python" as ONE segment!
		osp, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)
		testing.expect_value(t, s.kana_state.pending_len, u8(0))
		testing.expect_value(t, s.decided_mixed_count, 1)
		testing.expect(t, !s.decided_mixed[0].has_trailing_pend)
		testing.expect_value(t, mixed_span_surface(&s.decided_mixed[0]), "python")
		testing.expect_value(t, osp.marked, "これはpython")
		found_python_seg := false
		for sg in s.display_segs {
			if sg.surface == "python" {
				found_python_seg = true
			}
			testing.expect(t, sg.surface != "ん")
		}
		testing.expect(t, found_python_seg)
	}

	// 3. Romaji flush on Space keeps trailing consonant ('r' in `server`) as ONE segment!
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("korehaserver") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, _ := build_mixed_candidates(&s, context.allocator)
		defer free_mixed_candidate_set(&set)
		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "これはserver" { win_i = i; break }
		}
		testing.expect(t, win_i >= 0)
		_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})

		osp, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)
		testing.expect_value(t, osp.marked, "これはserver")
		testing.expect_value(t, mixed_span_surface(&s.decided_mixed[0]), "server")
		testing.expect(t, !s.decided_mixed[0].has_trailing_pend)
	}

	// 4. Kana voicing (`゛`) on the final kana of a decided mixed span removes the overlapping
	//    decided_mixed span so the voiced kana is visibly applied (never swallowed by stale Latin).
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		// Type `これはcat` (`t` = `か`), decide `cat`, then press `゛` to voice `か` -> `が`.
		type_kana_mixed_str(&s, "これはcat")
		sp := Mixed_Span{start = 3, end = 6, surf_len = 3, lid = eng.unknown_pos, rid = eng.unknown_pos}
		copy(sp.surf_buf[:3], transmute([]u8)string("cat"))
		s.decided_mixed[0] = sp
		s.decided_mixed_count = 1
		_ = run_conversion(&s, false)
		testing.expect(t, len(s.display_segs) >= 2 && s.display_segs[len(s.display_segs) - 1].surface == "cat")

		ov, verr := session_key(&s, Key{kind = .Char, r = '゛', latin = '[', jis_kana = true})
		testing.expect_value(t, verr, Error.None)
		testing.expect_value(t, s.decided_mixed_count, 0)
		testing.expect(t, !strings.contains(ov.marked, "cat"))
		testing.expect(t, strings.contains(ov.marked, "が"))
	}
}

@(test)
test_mixed_uppercase_bounds_round2_constraints_words_and_romaji_n_particles :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Capitalized word followed by `へ` (`=`) does NOT swallow `=` over good Japanese.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "GitHubへくる")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found_clean := false
		for i in 0 ..< set.count {
			testing.expectf(t, !strings.contains(set.cands[i].surface, "="), "capitalized span swallowed '=': %s", set.cands[i].surface)
			if set.cands[i].surface == "GitHubへ来る" {
				found_clean = true
			}
		}
		testing.expect(t, found_clean)
	}

	// 2. Round 2 session_add_generated & session_scores validate against effective_session_constraints
	//    so pure-Japanese generated candidates cannot overwrite an active decided_mixed span.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "これはserverです")
		set, _ := build_mixed_candidates(&s, context.allocator)
		defer free_mixed_candidate_set(&set)
		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "これはserverです" { win_i = i; break }
		}
		testing.expect(t, win_i >= 0)
		_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
		_ = run_conversion(&s, false)
		gen := s.comp.gen

		// Synthesize a bogus pure-Japanese candidate covering the same reading with huge LM score.
		jp_surf := strings.clone("これは戸胃酢火胃酢です")
		jp_rd := strings.clone(active_reading(&s))
		jp_segs := make([]Segment_Output, 1)
		jp_segs[0] = Segment_Output{start = 0, end = s.comp.reading, reading = jp_rd, surface = jp_surf}
		bogus := Candidate_Output{surface = jp_surf, segs = jp_segs, cost = 1000}
		defer free_candidate_output(&bogus)

		// Deliver via session_add_generated and session_scores: MUST be rejected by effective_session_constraints!
		_, _ = session_add_generated(&s, gen, {bogus}, {50000})
		testing.expect(t, !s.has_pending_model)
		_, _ = session_scores(&s, gen, true, false, {50000}, {bogus})
		found_server := false
		for sg in s.display_segs {
			if sg.surface == "server" { found_server = true }
		}
		testing.expect(t, found_server)
	}

	// 3. apply_word_scores preserves span_end > span_start slots and pin_word removes overlapping decided_mixed.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true

		type_kana_mixed_str(&s, "これはserverは")
		set, _ := build_mixed_candidates(&s, context.allocator)
		defer free_mixed_candidate_set(&set)
		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "これはserverは" { win_i = i; break }
		}
		testing.expect(t, win_i >= 0)
		_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
		testing.expect_value(t, s.decided_mixed_count, 1)

		_, _ = session_key(&s, Key{kind = .Space})
		// Move Right onto segment 1 (`server`, sub-span [3, 9)) so place-2 (`serverf`) is a true
		// multi-segment span candidate (`span_end > span_start`, `whole_comp == false`).
		_, _ = session_key(&s, Key{kind = .Right})
		cands, _ := session_seg_candidates(&s)
		testing.expect(t, len(cands) >= 3)
		testing.expect_value(t, cands[0].surface, "server")
		testing.expect_value(t, cands[1].surface, "serverf")
		testing.expect(t, cands[1].span_end > cands[1].span_start)

		// Score only non-span candidates (as request_word_scores does): cands[1] (`serverf`) MUST stay at index 1!
		non_span_surfs := make([dynamic]string)
		non_span_scores := make([dynamic]i32)
		defer delete(non_span_surfs)
		defer delete(non_span_scores)
		for c, ci in cands {
			if c.span_end > c.span_start || c.whole_comp do continue
			append(&non_span_surfs, c.surface)
			// Give later Japanese candidate a higher score than earlier ones to trigger reordering.
			append(&non_span_scores, i32(ci * 100))
		}
		if len(non_span_surfs) >= 2 {
			_ = apply_word_scores(&s, s.focused_seg, non_span_surfs[:], non_span_scores[:])
			cands_after, _ := session_seg_candidates(&s)
			testing.expect_value(t, cands_after[1].surface, "serverf")
			testing.expect(t, cands_after[1].span_end > cands_after[1].span_start)
		}

		// Pinning a non-span Japanese reading via pin_word clears the overlapping decided_mixed!
		s.focused_cand = 2
		_ = preview_focused_candidate(&s)
		perr := pin_word(&s)
		testing.expect_value(t, perr, Error.None)
		testing.expect_value(t, s.decided_mixed_count, 0)
	}

	// 4. Romaji `<word ending in n> + ni/no` recovery (`pythonni` -> `pythonに`, `pythonno` -> `pythonの`).
	for tc in ([?][2]string{
		{"pythonni", "pythonに"},
		{"pythonno", "pythonの"},
	}) {
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in tc[0] {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == tc[1] {
				found = true
				break
			}
		}
		testing.expectf(t, found, "expected Romaji n-particle recovery %s from %s", tc[1], tc[0])
	}
}

@(test)
test_mixed_lowercase_multispan_symmetric_keep_whole_touching_and_romaji_continue :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Generalized Rule 1c: lowercase `<word1> + particle + <word2>` multi-span sentences
	//    must NOT collapse into one merged gibberish span.
	for tc in ([?][2]string{
		{"clientとserverをみる", "clientとserverを見る"},
		{"dockerとredisをみる", "dockerとredisを見る"},
		{"pythonとrustをみる", "pythonとrustを見る"},
		{"inputとoutputをみる", "inputとoutputを見る"},
		{"fileとpathをみる", "fileとpathを見る"},
		{"codeとdataをみる", "codeとdataを見る"},
		{"HTMLとCSSをみる", "HTMLとCSSを見る"},
	}) {
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, tc[0])
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == tc[1] && set.cands[i].span_count == 2 {
				found = true
				break
			}
		}
		testing.expectf(t, found, "expected 2-span candidate %s", tc[1])
	}

	// 2. Symmetric right-side keep-whole expansion: a cut-inside word (`arch` + `完成`) followed
	//    by `<particle> + <unvoiced Japanese verb>` (`にみる`) must stop before `に` and recover
	//    the full word `archtypeに見る` instead of overshooting into the verb.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "archtypeにみる")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == "archtypeに見る" && set.cands[i].span_count == 1 {
				found = true
				break
			}
		}
		testing.expect(t, found)
	}

	// 3. Touching adjacent ASCII spans (e.g., word with internal particle-key rune) are always
	//    coalesced into a single span (`span_count == 1`) in `build_mixed_cand_from_spans` and
	//    `build_mixed_candidates`.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		// `monitor` contains internal `m` (`も`) and `i` (`に`).
		type_kana_mixed_str(&s, "monitor")
		sp1 := Mixed_Span{start = 0, end = 4, surf_len = 4, lid = eng.unknown_pos, rid = eng.unknown_pos}
		copy(sp1.surf_buf[:4], transmute([]u8)string("moni"))
		sp2 := Mixed_Span{start = 4, end = 7, surf_len = 3, lid = eng.unknown_pos, rid = eng.unknown_pos}
		copy(sp2.surf_buf[:3], transmute([]u8)string("tor"))
		mc, mok, merr := build_mixed_cand_from_spans(&s, {sp1, sp2}, 10.0, context.allocator)
		testing.expect_value(t, merr, Error.None)
		testing.expect(t, mok)
		defer free_single_mixed_cand(&mc, context.allocator)
		testing.expect_value(t, mc.surface, "monitor")
		testing.expect_value(t, mc.span_count, 1)
		testing.expect_value(t, len(mc.segs), 1)

		set, serr2 := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, serr2, Error.None)
		defer free_mixed_candidate_set(&set)
		for i in 0 ..< set.count {
			if set.cands[i].surface == "monitor" {
				testing.expect_value(t, set.cands[i].span_count, 1)
				testing.expect_value(t, len(set.cands[i].segs), 1)
			}
		}
	}

	// 4. Continuing to type after a decided Romaji mixed span with `has_trailing_pend == true`:
	//    (a) Word ending in `'n'` (`korehapython`) + `wo` (`を`) -> extends to `"python"` as 1 segment
	//        (no `ん` corruption), clears `has_trailing_pend`, and later `k` + Backspace keeps `"python"` intact.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("korehapython") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, _ := build_mixed_candidates(&s, context.allocator)
		defer free_mixed_candidate_set(&set)
		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "これはpython" { win_i = i; break }
		}
		testing.expect(t, win_i >= 0)
		_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
		testing.expect(t, s.decided_mixed_count == 1 && s.decided_mixed[0].has_trailing_pend)

		ow, werr := session_key(&s, Key{kind = .Char, r = 'w', latin = 'w'})
		testing.expect_value(t, werr, Error.None)
		testing.expect_value(t, ow.marked, "これはpythonw")
		testing.expect_value(t, s.decided_mixed_count, 1)
		testing.expect(t, !s.decided_mixed[0].has_trailing_pend)
		testing.expect_value(t, mixed_span_surface(&s.decided_mixed[0]), "python")

		oo, oerr := session_key(&s, Key{kind = .Char, r = 'o', latin = 'o'})
		testing.expect_value(t, oerr, Error.None)
		testing.expect_value(t, oo.marked, "これはpythonを")
		testing.expect(t, !strings.contains(oo.marked, "ん"))
		found_py := false
		for sg in s.display_segs {
			if sg.surface == "python" { found_py = true }
		}
		testing.expect(t, found_py)

		// Later unrelated `k` + Backspace must NOT delete `"python"`!
		_, _ = session_key(&s, Key{kind = .Char, r = 'k', latin = 'k'})
		obs, bserr := session_key(&s, Key{kind = .Backspace})
		testing.expect_value(t, bserr, Error.None)
		testing.expect_value(t, s.decided_mixed_count, 1)
		testing.expect_value(t, obs.marked, "これはpythonを")
	}

	//    (b) Word ending in a consonant (`korehaserver`) + `wo` (`を`) -> extends to `"server"`
	//        as 1 segment (never split into `serve` + `rを`), clears `has_trailing_pend`, and later
	//        `k` + Backspace keeps `"server"` intact.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("korehaserver") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, _ := build_mixed_candidates(&s, context.allocator)
		defer free_mixed_candidate_set(&set)
		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "これはserver" { win_i = i; break }
		}
		testing.expect(t, win_i >= 0)
		_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
		testing.expect(t, s.decided_mixed_count == 1 && s.decided_mixed[0].has_trailing_pend)

		_, _ = session_key(&s, Key{kind = .Char, r = 'w', latin = 'w'})
		oo, oerr := session_key(&s, Key{kind = .Char, r = 'o', latin = 'o'})
		testing.expect_value(t, oerr, Error.None)
		testing.expect_value(t, oo.marked, "これはserverを")
		testing.expect_value(t, s.decided_mixed_count, 1)
		testing.expect(t, !s.decided_mixed[0].has_trailing_pend)
		found_srv := false
		for sg in s.display_segs {
			if sg.surface == "server" { found_srv = true }
		}
		testing.expect(t, found_srv)

		// Later unrelated `k` + Backspace must NOT delete `"server"`!
		_, _ = session_key(&s, Key{kind = .Char, r = 'k', latin = 'k'})
		obs, bserr := session_key(&s, Key{kind = .Backspace})
		testing.expect_value(t, bserr, Error.None)
		testing.expect_value(t, s.decided_mixed_count, 1)
		testing.expect_value(t, obs.marked, "これはserverを")
	}

	//    (c) Word ending in a consonant (`korehaserver`) + vowel `'a'` (`r`+`a` -> `ら`) ->
	//        invalidates trailing-pending decided_mixed cleanly with no dangling flag.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in string("korehaserver") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, _ := build_mixed_candidates(&s, context.allocator)
		defer free_mixed_candidate_set(&set)
		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "これはserver" { win_i = i; break }
		}
		testing.expect(t, win_i >= 0)
		_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
		testing.expect(t, s.decided_mixed_count == 1 && s.decided_mixed[0].has_trailing_pend)

		oa, aerr := session_key(&s, Key{kind = .Char, r = 'a', latin = 'a'})
		testing.expect_value(t, aerr, Error.None)
		testing.expect_value(t, s.decided_mixed_count, 0)
		testing.expect(t, !strings.contains(oa.marked, "serve"))
	}
}

@(test)
test_mixed_pass3_review_fixes :: proc(t: ^testing.T) {
	// Extended mock dict with clean Japanese words matching Kana prefixes/digit-dot keys and
	// Romaji `tha`/`dha`/`sha`/`cha`/`wha` particle-merge rules.
	entries := [?]Sess_Mock_Entry{
		{"これ", "これ", 3, 3, 900},
		{"は", "は", 5, 5, 600},
		{"が", "が", 5, 5, 600},
		{"を", "を", 5, 5, 600},
		{"に", "に", 5, 5, 600},
		{"の", "の", 5, 5, 600},
		{"と", "と", 5, 5, 600},
		{"も", "も", 5, 5, 600},
		{"で", "で", 5, 5, 600},
		{"へ", "へ", 5, 5, 600},
		{"です", "です", 5, 5, 800},
		{"みる", "見る", 3, 3, 1200},
		{"はやい", "速い", 3, 3, 1100},
		{"ふるい", "古い", 3, 3, 900},   // digit `2` (`ふ`) + dot `.` (`る`) + `e` (`い`)
		{"かんせい", "完成", 3, 3, 800}, // `type` prefix/suffix trap
		{"ちす", "地図", 3, 3, 950},     // `ar` prefix trap (`archに` -> `ちすそくに`)
		{"はら", "原", 3, 3, 950},       // `fo` prefix trap (`formats` -> `はらすも...`)
		{"あぷり", "アプリ", 3, 3, 900},
		{"さーば", "サーバ", 3, 3, 900},
		{"と", "戸", 1, 1, 4500},
		{"い", "胃", 1, 1, 4500},
		{"す", "酢", 1, 1, 4500},
		{"て", "手", 1, 1, 4500},
		{"ち", "血", 1, 1, 4500},
		{"み", "身", 1, 1, 4500},
		{"そ", "祖", 1, 1, 4500},
		{"ら", "等", 1, 1, 4500},
		{"り", "利", 1, 1, 4500},
		{"か", "蚊", 1, 1, 4500},
		{"く", "句", 1, 1, 4500},
		{"せ", "背", 1, 1, 4500},
		{"ん", "ん", 1, 1, 4500},
		{"し", "市", 1, 1, 4500},
		{"き", "木", 1, 1, 4500},
		{"な", "名", 1, 1, 4500},
		{"ほ", "穂", 1, 1, 4500},
		{"め", "目", 1, 1, 4500},
		{"ね", "根", 1, 1, 4500},
		{"る", "留", 1, 1, 4500},
		{"れ", "礼", 1, 1, 4500},
		{"こ", "子", 1, 1, 4500},
		{"さ", "差", 1, 1, 4500},
		{"ひ", "火", 1, 1, 4500},
		{"あ", "亜", 1, 1, 4500},
		{"う", "鵜", 1, 1, 4500},
		{"え", "絵", 1, 1, 4500},
		{"お", "尾", 1, 1, 4500},
		{"ふ", "負", 1, 1, 4500},
	}
	rom := make([dynamic]Sess_Mock_Romaji, 0, len(STANDARD_TEST_ROMAJI) + 4)
	defer delete(rom)
	for r in STANDARD_TEST_ROMAJI {
		append(&rom, r)
	}
	append(&rom, Sess_Mock_Romaji{"tha", "てゃ", ""})
	append(&rom, Sess_Mock_Romaji{"dha", "でゃ", ""})
	append(&rom, Sess_Mock_Romaji{"wha", "うぁ", ""})
	append(&rom, Sess_Mock_Romaji{"di", "でぃ", ""})

	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1a. Finding 1: Clean 7-letter lowercase word with internal `m` (`も`) and trailing `s` (`と`)
	//     (`formats`, `commits`) is never evicted by Rule 1c and keeps its trailing-particle
	//     alternate (`formatと`, `commitと`) at Space place 2.
	for tc in ([?][2]string{
		{"formats", "formatと"},
		{"commits", "commitと"},
	}) {
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, tc[0])
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)

		whole_idx := -1
		part_idx := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == tc[0] && set.cands[i].span_count == 1 {
				whole_idx = i
			}
			if set.cands[i].surface == tc[1] && set.cands[i].span_count == 1 {
				part_idx = i
			}
		}
		testing.expectf(t, whole_idx >= 0, "intact word %s must stay in set.cands", tc[0])
		testing.expectf(t, part_idx >= 0, "particle twin %s must stay in set.cands", tc[1])

		// Apply intact whole word and verify Space puts trailing-particle alternate at place 2.
		if whole_idx >= 0 {
			_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = whole_idx})
			_, _ = session_key(&s, Key{kind = .Space})
			cands, _ := session_seg_candidates(&s)
			testing.expect(t, len(cands) >= 2)
			if len(cands) >= 2 {
				testing.expect_value(t, cands[0].surface, tc[0])
				testing.expect_value(t, cands[1].surface, tc[1])
			}
		}
	}

	// 1b. Finding 1: Whole-composition P word whose prefix matches low-cost Japanese (`archに`
	//     where `ar`=`ちす`="地図") includes BOTH the whole word (`archi`) and `<stem> + particle`
	//     (`archに`) in `set.cands`.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "archに")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)

		has_whole := false
		has_part := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == "archi" && set.cands[i].span_count == 1 { has_whole = true }
			if set.cands[i].surface == "archに" && set.cands[i].span_count == 1 { has_part = true }
		}
		testing.expect(t, has_whole)
		testing.expect(t, has_part)
	}

	// 2a. Finding 2a: `<word1>と<s-word2>` (adjacent `とと`, e.g. `clientとserver`, `rustとswift`)
	//     and capitalized 2-span split (`PythonとRust`, `DockerとSwift`) enter `set.cands` as
	//     2-span candidates without colliding on single `best_mid` or being blocked by Pass B.
	for tc in ([?][2]string{
		{"clientとserverをみる", "clientとserverを見る"},
		{"rustとswiftをみる", "rustとswiftを見る"},
		{"PythonとRustをみる", "PythonとRustを見る"},
		{"DockerとSwiftをみる", "DockerとSwiftを見る"},
	}) {
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, tc[0])
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == tc[1] && set.cands[i].span_count == 2 {
				found = true
				break
			}
		}
		testing.expectf(t, found, "expected 2-span candidate %s", tc[1])
	}

	// 2b. Finding 2b: `candidate_keeps_word_whole` MUST NOT override `<word1>と<word2>` with
	//     merged `<word1>s<word2>` when `<word1>と<word2>` leads by <= 0.5, while still keeping
	//     a cut-inside single word (`archtype` over `arch完成`) whole.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "clientとserverをみる")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)

		split_idx := -1
		merged_idx := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "clientとserverを見る" && set.cands[i].span_count == 2 {
				split_idx = i
			}
			if set.cands[i].surface == "clientsserverを見る" && set.cands[i].span_count == 1 {
				merged_idx = i
			}
		}
		testing.expect(t, split_idx >= 0)
		if split_idx >= 0 && merged_idx >= 0 {
			testing.expect(t, !candidate_keeps_word_whole(&s, &set.cands[split_idx], &set.cands[merged_idx], true))
			scores := make([]model.Score, set.count + 1)
			defer delete(scores)
			scores[0] = model.Score{log_prob = -30.0, kkc_log_prob = 0, has_kkc_log_prob = true}
			for i in 0 ..< set.count {
				scores[i + 1] = model.Score{log_prob = -35.0, kkc_log_prob = 0, has_kkc_log_prob = true}
			}
			// Split leads merged by only 0.2 (<= 0.5): split MUST still win!
			scores[split_idx + 1] = model.Score{log_prob = -25.0, kkc_log_prob = 0, has_kkc_log_prob = true}
			scores[merged_idx + 1] = model.Score{log_prob = -25.2, kkc_log_prob = 0, has_kkc_log_prob = true}
			dec := decide_mixed_candidate(&s, &set, scores, "", "")
			testing.expect(t, dec.accept)
			testing.expect_value(t, dec.winner_idx, split_idx)
		}
	}

	// 2c. Finding 2c: Cut-inside word preceded by `<JP>の` (`これのarchtype` where `ar`=`ちす`="地図"
	//     and `type`=`かんせい`="完成") keeps `の` intact and recovers `これのarchtype` in `set.cands`.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "これのarchtype")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == "これのarchtype" && set.cands[i].span_count == 1 {
				found = true
				break
			}
		}
		testing.expect(t, found)
	}

	// 2d. Finding 2d: Clean Japanese adjective on digit/dot keys before an English word
	//     (`ふるいserver` = `2`+`.`+`e` + `server`) does NOT swallow `ふるい` into `2.eserver`.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana_mixed_str(&s, "ふるいserver")
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == "古いserver" && set.cands[i].span_count == 1 {
				found = true
				break
			}
		}
		testing.expect(t, found)
	}

	// 3. Finding 3: Romaji `<consonant> + ha` (`は`) particle recovery for `t/d/s/c/w` endings
	//    (`tha`/`dha`/`sha`/`cha`/`wha` -> stem + `は`), both standalone and in a sentence.
	for tc in ([?][2]string{
		{"rustha", "rustは"},
		{"threadha", "threadは"},
		{"redisha", "redisは"},
		{"speccha", "speccは"},
		{"macha", "macは"},
		{"viewha", "viewは"},
		{"rusthahayai", "rustは速い"},
		{"koreharusthahayai", "これはrustは速い"},
		{"pythontorustha", "pythonとrustは"},
	}) {
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in tc[0] {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == tc[1] {
				found = true
				break
			}
		}
		testing.expectf(t, found, "expected Romaji ha-particle recovery %s from %s", tc[1], tc[0])
		testing.expectf(t, !mixed_set_is_simple_whole_word(&s, &set), "synthetic particle set for %s must not bypass MIXED_ROUND", tc[0])
	}
}

@(test)
test_mixed_text_ending_in_a_word_gets_the_space :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// Romaji, last byte pending (`r`, `n`) at Return; on, off, and in front of closing punctuation.
	Row :: struct { keys, marked, want: string, on: bool }
	rows := [?]Row{
		{"korehaserver", "これはserver", "これはserver ", true},
		{"korehapython", "これはpython", "これはpython ", true},
		{"korehaserver", "これはserver", "これはserver", false},
	}
	for row in rows {
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		session_set_space_after_english(&s, row.on)
		for ch in row.keys {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		testing.expect_value(t, s.kana_state.pending_len, u8(1))
		set, _ := build_mixed_candidates(&s, context.allocator)
		defer free_mixed_candidate_set(&set)
		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == row.marked { win_i = i; break }
		}
		testing.expect(t, win_i >= 0)
		_, _ = session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
		out, err := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, out.inserted, row.want)
	}

	// Kana: an unbroken word chosen from the list, then Return.
	{
		s, serr := session_init(&eng, live = true, model_off = true)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true
		session_set_space_after_english(&s, true)
		type_kana_mixed_str(&s, "これはarchtype")
		_, _ = session_key(&s, Key{kind = .Space})
		_, _ = session_key(&s, Key{kind = .Right})
		cands, _ := session_seg_candidates(&s)
		idx := -1
		for c, i in cands {
			if c.surface == "archtype" { idx = i; break }
		}
		testing.expect(t, idx >= 1)
		for _ in 0 ..< idx {
			_, _ = session_key(&s, Key{kind = .Down})
		}
		testing.expect(t, s.mixed_span_preview)
		out, err := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, out.inserted, "これはarchtype ")
	}
}

@(test)
test_mixed_homophone_preservation_pass_d_and_model_reading :: proc(t: ^testing.T) {
	md := build_mixed_test_dict()
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	s, serr := session_init(&eng, live = true, model_off = false)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&s)
	s.kana_mode = true

	// Type `serverのはし` (mock dict has `はし` -> `橋` cost 1200 and `箸` cost 1400).
	type_kana_mixed_str(&s, "serverのはし")

	// Before any decided mixed span, `session_model_reading` returns the raw kana reading.
	rd_buf: [256]u8
	testing.expect_value(t, session_model_reading(&s, rd_buf[:]), session_reading(&s))

	// Pass D generates BOTH `serverの橋` AND `serverの箸` sharing the same mixed span in one set.
	set, merr := build_mixed_candidates(&s, context.allocator)
	testing.expect_value(t, merr, Error.None)
	defer free_mixed_candidate_set(&set)
	testing.expect(t, !set.skipped)
	testing.expect(t, set.count <= MAX_MIXED_CANDS)
	idx_hashi_bridge := -1
	idx_hashi_chop := -1
	for i in 0 ..< set.count {
		if set.cands[i].surface == "serverの橋" { idx_hashi_bridge = i }
		if set.cands[i].surface == "serverの箸" { idx_hashi_chop = i }
	}
	testing.expect(t, idx_hashi_bridge >= 0, "expected dict top-1 mixed candidate `serverの橋`")
	testing.expect(t, idx_hashi_chop >= 0, "expected Pass D homophone variant `serverの箸`")

	// Self-LM preferring `serverの箸` chooses it over `serverの橋` and pure Japanese.
	scores: [MAX_MIXED_CANDS + 1]model.Score
	scores[0] = model.Score{log_prob = -14.0, has_kkc_log_prob = true}
	for i in 0 ..< set.count {
		lp := f32(-15.0)
		if i == idx_hashi_bridge { lp = -10.0 }
		if i == idx_hashi_chop { lp = -7.0 }
		scores[i + 1] = model.Score{log_prob = lp, has_kkc_log_prob = true}
	}
	dec := decide_mixed_candidate(&s, &set, scores[:set.count + 1], "", "")
	testing.expect(t, dec.accept && dec.winner_idx == idx_hashi_chop)

	// Apply `serverの橋` first to simulate a previously decided span, then verify:
	// (a) `session_model_reading` substitutes `server` into the KKC reading (`serverのはし`).
	// (b) `decide_mixed_candidate` upgrades `prev_decided` (`serverの橋`) to `serverの箸` when
	//     both share the exact same mixed spans and `serverの箸` scores higher.
	_, aerr := session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = idx_hashi_bridge})
	testing.expect_value(t, aerr, Error.None)
	testing.expect_value(t, s.decided_mixed_count, 1)
	testing.expect_value(t, session_model_reading(&s, rd_buf[:]), "serverのはし")

	set2, merr2 := build_mixed_candidates(&s, context.allocator)
	testing.expect_value(t, merr2, Error.None)
	defer free_mixed_candidate_set(&set2)
	testing.expect(t, set2.has_prev_decided)
	idx2_bridge := -1
	idx2_chop := -1
	for i in 0 ..< set2.count {
		if set2.cands[i].surface == "serverの橋" { idx2_bridge = i }
		if set2.cands[i].surface == "serverの箸" { idx2_chop = i }
	}
	testing.expect(t, idx2_bridge >= 0 && idx2_chop >= 0)
	scores2: [MAX_MIXED_CANDS + 1]model.Score
	scores2[0] = model.Score{log_prob = -10.0, has_kkc_log_prob = true}
	for i in 0 ..< set2.count {
		lp := f32(-15.0)
		// Even when prev_decided (`bridge`) is slightly below JP (-10.2), the same-span
		// homophone variant (`chop` at -7.5) upgrades it cleanly!
		if i == idx2_bridge { lp = -10.2 }
		if i == idx2_chop { lp = -7.5 }
		scores2[i + 1] = model.Score{log_prob = lp, has_kkc_log_prob = true}
	}
	dec2 := decide_mixed_candidate(&s, &set2, scores2[:set2.count + 1], "", "")
	testing.expect(t, dec2.accept && dec2.winner_idx == idx2_chop)
}

@(test)
test_mixed_romaji_long_words_and_fused_particles :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		// Natural Japanese words & particles
		{"この", "この", 3, 3, 900},
		{"これ", "これ", 3, 3, 900},
		{"ともだち", "友達", 3, 3, 900},
		{"さだまさし", "貞昌氏", 3, 3, 800},
		{"さだまさし", "さだまさし", 3, 3, 1800},
		{"とも", "友", 3, 3, 1000},
		{"にとりんぐ", "ニトリング", 3, 3, 2500},
		{"は", "は", 5, 5, 600},
		{"が", "が", 5, 5, 600},
		{"を", "を", 5, 5, 600},
		{"に", "に", 5, 5, 600},
		{"の", "の", 5, 5, 600},
		{"と", "と", 5, 5, 600},
		{"も", "も", 5, 5, 600},
		{"で", "で", 5, 5, 600},
		{"つかう", "使う", 3, 3, 1200},
		{"つかう", "つかう", 3, 3, 1250},
		{"つかう", "遣う", 3, 3, 1300},
		{"つかう", "仕う", 3, 3, 1350},
		{"この", "子の", 3, 3, 950},
		{"この", "此の", 3, 3, 1000},
		{"みる", "見る", 3, 3, 1200},
		{"せつめい", "説明", 3, 3, 1200},
		{"おせつめい", "お説明", 3, 3, 1400},
		{"まとめる", "まとめる", 3, 3, 1100},
		{"はやい", "速い", 3, 3, 1200},
		{"です", "です", 5, 5, 800},
		// Single-node long Japanese word with poor-but-below-4200 per-rune cost (21000/6 = 3500 >= 3400, < 4200)
		// and English-like Romaji trigrams: must stay spared ONLY because `!is_single_jp_node`.
		{"もにたりんぐ", "モニタリング", 3, 3, 21000},
		// Multi-node moderate per-rune cost fragments (< MIXED_ROMAJI_JP_COST_BAD = 4200) for:
		// - `debugwo` (`でぶぐぉ`, L=7 < 8, stem_cnt=5 < 6, per-rune cost 5600/2 = 2800): tests strong-fused gate alone.
		{"でぶ", "デブ", 1, 1, 5600},
		{"ぐぉ", "ぐぉ", 1, 1, 5600},
		// - `seasonno` (`せあそんお` + `せつめい`, stem `season` has 6 letters so `seasonn` L=7 < 8
		//   misses longgate, and `おせつめい` clears `right_aligned` at `end` so ONLY weakfused passes):
		{"せあ", "セア", 1, 1, 5600},
		{"そん", "損", 1, 1, 5600},
		// - `recommendation` (`れこっめんだちおん`, per-rune cost 2800 < 4200): tests long-word
		//   multi-node gate (`recommendation`+`を`) and weak-fused gate (`recommendation`+`の`).
		{"れこ", "レコ", 1, 1, 5600},
		{"っ", "っ", 1, 1, 2800},
		{"めん", "麺", 1, 1, 5600},
		{"だち", "立ち", 1, 1, 5600},
		{"おん", "音", 1, 1, 5600},
		// - `ともだちとdatabase` (`と`+`だ` fused into 2-rune `戸田` so `node_bound` at `だ` is false;
		//   per-rune avg on `だたばせ` = (1200+3200+3200+3200)/4 = 2700 < 4200): tests `after_particle`.
		{"とだ", "戸田", 3, 3, 2400},
		{"たば", "束", 1, 1, 6400},
		{"せ", "背", 1, 1, 3200},
	}
	rom := make([dynamic]Sess_Mock_Romaji, 0, len(STANDARD_TEST_ROMAJI) + 18)
	defer delete(rom)
	for r in STANDARD_TEST_ROMAJI {
		append(&rom, r)
	}
	append(&rom, Sess_Mock_Romaji{"gwo", "ぐぉ", ""})
	append(&rom, Sess_Mock_Romaji{"two", "とぉ", ""})
	append(&rom, Sess_Mock_Romaji{"kwo", "くぉ", ""})
	append(&rom, Sess_Mock_Romaji{"ww", "っ", "w"})
	append(&rom, Sess_Mock_Romaji{"www", "w", "ww"})
	append(&rom, Sess_Mock_Romaji{"xn", "ん", ""})
	append(&rom, Sess_Mock_Romaji{"ltu", "っ", ""})
	append(&rom, Sess_Mock_Romaji{"xtu", "っ", ""})
	append(&rom, Sess_Mock_Romaji{"le", "ぇ", ""})
	append(&rom, Sess_Mock_Romaji{"zh", "←", ""})
	append(&rom, Sess_Mock_Romaji{"tha", "てゃ", ""})
	append(&rom, Sess_Mock_Romaji{"dha", "でゃ", ""})
	append(&rom, Sess_Mock_Romaji{"wha", "うぁ", ""})
	append(&rom, Sess_Mock_Romaji{"vi", "ゔぃ", ""})
	append(&rom, Sess_Mock_Romaji{"di", "でぃ", ""})
	append(&rom, Sess_Mock_Romaji{"-", "ー", ""})

	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. All Romaji consonant+particle fusions recover, apply cleanly through
	//    `session_apply_mixed_decision`, preserve `session_check_invariant`, keep working
	//    when typing continues, and prune cleanly on Backspace.
	for tc in ([?][3]string{
		{"konotrainingwotukau", "このtrainingを使う", "このtrainingをつかう"},
		{"konocodereviewwotukau", "このcodereviewを使う", "このcodereviewをつかう"},
		{"konoappendixnimatomeru", "このappendixにまとめる", "このappendixにまとめる"},
		{"konocheckboxnosetumei", "このcheckboxの説明", "このcheckboxのせつめい"},
		{"konographvizhahayai", "このgraphvizは速い", "このgraphvizははやい"},
		{"konoprotocoltomiru", "このprotocolと見る", "このprotocolとみる"},
		{"konocheckboxtomiru", "このcheckboxと見る", "このcheckboxとみる"},
		{"konorusthahayai", "このrustは速い", "このrustははやい"},
		{"konopythonnosetumei", "このpythonの説明", "このpythonのせつめい"},
	}) {
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false

		for ch in tc[0] {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expectf(t, !set.skipped, "must not skip %s", tc[0])

		win_i := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == tc[1] {
				win_i = i
				break
			}
		}
		testing.expectf(t, win_i >= 0, "expected %s in candidates for %s", tc[1], tc[0])
		if win_i >= 0 {
			changed, aerr := session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
			testing.expect_value(t, aerr, Error.None)
			testing.expectf(t, changed, "session_apply_mixed_decision must accept coupled pair for %s", tc[0])
			testing.expect_value(t, s.decided_mixed_count, 2)

			inv_ok, inv_err := session_check_invariant(&s)
			testing.expectf(t, inv_ok, "invariant failed after apply for %s: %v", tc[0], inv_err)

			rd_buf: [256]u8
			testing.expect_value(t, session_model_reading(&s, rd_buf[:]), tc[2])

			// Typing more Japanese after the coupled span preserves it and stays invariant-valid.
			for ch in string("desu") {
				_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
			}
			inv_ok2, inv_err2 := session_check_invariant(&s)
			testing.expectf(t, inv_ok2, "invariant failed after continuation for %s: %v", tc[0], inv_err2)
			testing.expect_value(t, s.decided_mixed_count, 2)

			// Backspacing all the way back past the recovered particle keeps invariant valid.
			for _ in 0 ..< 10 {
				_, _ = session_key(&s, Key{kind = .Backspace})
				inv_ok3, inv_err3 := session_check_invariant(&s)
				testing.expectf(t, inv_ok3, "invariant failed after backspace for %s: %v", tc[0], inv_err3)
			}
		}
	}

	// 2. Negative check: a forged ASCII stem paired with a synthetic particle MUST be rejected.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false
		for ch in string("konotrainingwotukau") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		bm, bm_ok := extract_key_boundaries(&s, s.settled_end)
		testing.expect(t, bm_ok)
		fake_stem := Mixed_Span{start = 2, end = 8, surf_len = 8}
		copy(fake_stem.surf_buf[:8], transmute([]u8)string("forgedxx"))
		part_wo := Mixed_Span{start = 8, end = 9, surf_len = u8(len("を"))}
		copy(part_wo.surf_buf[:len("を")], transmute([]u8)string("を"))
		pair := [2]Mixed_Span{fake_stem, part_wo}
		testing.expect(t, !session_mixed_span_matches_typed(&s, &bm, &pair[0], pair[:]))
	}

	// 3a. Strong fused-particle skip gate alone: `debugwo` (`でぶぐぉ`, L=7 < 8, stem_cnt=5 < 6,
	//     avg_jp_cost=2800 < 4200) can ONLY pass via the strong-fused gate. Because `でぶぐぉ`
	//     is complete-kana Romaji, Pass B2 preserves `romaji_complete = true` on both recovered
	//     spans so `decide_mixed_candidate` enforces `MIXED_ROMAJI_COMPLETE_MARGIN` (1.5).
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false
		for ch in string("konodebugwotukau") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found_idx := -1
		for i in 0 ..< set.count {
			if set.cands[i].surface == "このdebugを使う" {
				found_idx = i
				break
			}
		}
		testing.expect(t, found_idx >= 0)
		if found_idx >= 0 {
			testing.expect(t, set.cands[found_idx].romaji_complete)
			scores: [len(set.cands) + 1]model.Score
			scores[0] = model.Score{log_prob = -10.0, has_kkc_log_prob = true}
			for i in 0 ..< set.count {
				lp := f32(-20.0)
				if i == found_idx { lp = -9.0 } // +1.0 > INCOMP(0.5), <= COMPLETE(1.5)
				scores[i + 1] = model.Score{log_prob = lp, has_kkc_log_prob = true}
			}
			dec_low := decide_mixed_candidate(&s, &set, scores[:set.count + 1], "", "")
			testing.expect(t, !dec_low.accept)
			scores[found_idx + 1] = model.Score{log_prob = -8.0, has_kkc_log_prob = true} // +2.0 > 1.5
			dec_hi := decide_mixed_candidate(&s, &set, scores[:set.count + 1], "", "")
			testing.expect(t, dec_hi.accept && dec_hi.winner_idx == found_idx)
		}
	}

	// 3b. Weak fused-particle skip gate alone: `seasonnosetumei` (`せあそん` + `おせつめい`, where
	//     `seasonn` has L=7 < 8 so it misses the long-word gate, `おせつめい` clears `right_aligned`
	//     at `end` while `fused_right_ok` is true via `node_bound[end-1]`, and avg_jp_cost < 4200)
	//     can ONLY pass via the weak-fused gate.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false
		for ch in string("seasonnosetumei") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == "seasonの説明" {
				found = true
				break
			}
		}
		testing.expect(t, found)
	}

	// 3c. Long multi-node complete-kana skip gate alone: `recommendation`+`を` (no fusion,
	//     avg_jp_cost=2800 < 4200, L=14 >= 8) can ONLY pass via the long-word gate.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false
		for ch in string("konorecommendationwotukau") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == "このrecommendationを使う" {
				found = true
				break
			}
		}
		testing.expect(t, found)
	}

	// 3d. Single-node Japanese protection (`!is_single_jp_node`): `もにたりんぐ` (`モニタリング`)
	//     has L=11 >= 8, low English trigram NLL, and moderate cost 2800 >= 2600; it MUST stay
	//     spared solely because it is a single dictionary node.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false
		for ch in string("konomonitaringuwotukau") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, set.skipped)
	}

	// 4. `particle_pos_id` picks the noun-following particle POS minimizing `cost + edge_cost(unknown_pos, lid)`,
	//    even when a higher-connection-cost entry for the same particle appears earlier in the dictionary.
	{
		p_entries := [?]Sess_Mock_Entry{
			{"の", "の", 1, 1, 0},   // bad POS first (same cost=0, bad conn from unknown_pos=3)
			{"の", "の", 5, 5, 0},   // good particle POS second (low conn from unknown_pos=3)
		}
		pmd := build_sess_mock_dict(p_entries[:], rom[:])
		defer sess_mock_destroy(&pmd)
		pos_cnt := pmd.view.pos_count
		pmd.view.connections[u32(3) * pos_cnt + u32(1)] = 9000
		pmd.view.connections[u32(3) * pos_cnt + u32(5)] = 200
		peng, peerr := init(pmd.view)
		testing.expect_value(t, peerr, runtime.Allocator_Error.None)
		defer destroy(&peng)
		peng.unknown_pos = 3
		plid, prid := particle_pos_id(&peng, "の")
		testing.expect_value(t, plid, u16(5))
		testing.expect_value(t, prid, u16(5))
	}

	// 5. Model-chosen word before `と` + English stays pinned even when `と` was part of a
	//    straddled display segment (`とも` = `友` split by `monitoring`): `さだまさし` must not
	//    revert to dictionary top-1 `貞昌氏`.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false
		for ch in string("sadamasashitomonitaringuwomiru") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		s.comp.has_result = true
		clear_session_segs(&s.display_segs, s.allocator)
		mk_seg :: proc(a: runtime.Allocator, st, en: u16, rd, sf: string) -> Session_Segment {
			r, _ := strings.clone(rd, a)
			v, _ := strings.clone(sf, a)
			return Session_Segment{start = st, end = en, reading = r, surface = v, first_lid = 3, last_rid = 3}
		}
		// Reading: さだまさし[0,5) と[5,6) も[6,7) にたりんぐ[7,12) を[12,13) みる[13,15)
		append(&s.display_segs, mk_seg(s.allocator, 0, 5, "さだまさし", "さだまさし"))
		append(&s.display_segs, mk_seg(s.allocator, 5, 7, "とも", "友"))
		append(&s.display_segs, mk_seg(s.allocator, 7, 12, "にたりんぐ", "にたりんぐ"))
		append(&s.display_segs, mk_seg(s.allocator, 12, 13, "を", "を"))
		append(&s.display_segs, mk_seg(s.allocator, 13, 15, "みる", "見る"))

		sp_en := Mixed_Span{start = 6, end = 12, surf_len = 10, lid = eng.unknown_pos, rid = eng.unknown_pos}
		copy(sp_en.surf_buf[:10], transmute([]u8)string("monitoring"))
		mc, mok, merr := build_mixed_cand_from_spans(&s, {sp_en}, 17.1, context.allocator)
		testing.expect_value(t, merr, Error.None)
		testing.expect(t, mok)
		defer free_single_mixed_cand(&mc, context.allocator)
		testing.expect_value(t, mc.surface, "さだまさしとmonitoringを見る")
	}

	// 6. Fallback direct-synthesis score cap (`MIXED_DIRECT_SYNTH_MAX_SCORE`): when incomplete-Romaji
	//    fragments (`deeplearningwo`) have raw `ev.evidence > 17.1` and fill slots 2..5, capping
	//    them at 14.5 ensures Pass B2 (`17.1`) can still replace a slot to propose `このdeeplearningを使う`.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false
		for ch in string("konodeeplearningwotukau") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == "このdeeplearningを使う" {
				found = true
				break
			}
		}
		testing.expect(t, found)
	}

	// 7. Coupled stem lifecycle: dropping the synthetic particle partner via
	//    `decided_mixed_on_backspace`, `decided_mixed_remove_overlapping`, or pass 2 of
	//    `decided_mixed_prune_invalid` MUST also drop its coupled ASCII stem.
	{
		setup_coupled_training :: proc(t: ^testing.T, eng: ^Engine) -> Session {
			s, serr := session_init(eng, live = true, model_off = false)
			testing.expect_value(t, serr, runtime.Allocator_Error.None)
			s.kana_mode = false
			for ch in string("konotrainingwotukau") {
				_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
			}
			set, merr := build_mixed_candidates(&s, context.allocator)
			testing.expect_value(t, merr, Error.None)
			defer free_mixed_candidate_set(&set)
			win_i := -1
			for i in 0 ..< set.count {
				if set.cands[i].surface == "このtrainingを使う" {
					win_i = i
					break
				}
			}
			testing.expect(t, win_i >= 0)
			changed, aerr := session_apply_mixed_decision(&s, &set, Mixed_Decision{accept = true, winner_idx = win_i})
			testing.expect_value(t, aerr, Error.None)
			testing.expect(t, changed)
			testing.expect_value(t, s.decided_mixed_count, 2)
			return s
		}

		// 7a. Direct `decided_mixed_on_backspace` at `stem.end` drops both particle and stem.
		s1 := setup_coupled_training(t, &eng)
		defer session_destroy(&s1)
		stem_end := s1.decided_mixed[0].end
		decided_mixed_on_backspace(&s1, stem_end)
		testing.expect_value(t, s1.decided_mixed_count, 0)

		// 7b. Direct `decided_mixed_remove_overlapping` hitting only the particle drops stem too.
		s2 := setup_coupled_training(t, &eng)
		defer session_destroy(&s2)
		p_start := s2.decided_mixed[1].start
		p_end := s2.decided_mixed[1].end
		decided_mixed_remove_overlapping(&s2, p_start, p_end)
		testing.expect_value(t, s2.decided_mixed_count, 0)

		// 7c. Pass 2 of `decided_mixed_prune_invalid`: if an overlapping span drops the particle
		//     after pass 1 already accepted the stem against `orig`, pass 2 drops the orphaned stem.
		s3 := setup_coupled_training(t, &eng)
		defer session_destroy(&s3)
		part_sp := s3.decided_mixed[1]
		blocker := part_sp
		blocker.end = part_sp.end + 1 // overlaps `part_sp`, does not match `trainingwo`
		s3.decided_mixed[1] = blocker
		s3.decided_mixed[2] = part_sp
		s3.decided_mixed_count = 3
		pruned := decided_mixed_prune_invalid(&s3)
		testing.expect(t, pruned)
		testing.expect_value(t, s3.decided_mixed_count, 1)
		testing.expect_value(t, s3.decided_mixed[0].start, blocker.start)
		bm3, bm3_ok := extract_key_boundaries(&s3, s3.settled_end)
		testing.expect(t, bm3_ok)
		testing.expect(t, session_mixed_span_matches_typed(&s3, &bm3, &s3.decided_mixed[0], s3.decided_mixed[:s3.decided_mixed_count]))
	}

	// 8a. `after_particle` left alignment: when Mozc merges a preceding particle with the first
	//     kana of a complete-kana English word (`ともだち` + `とだ`=`戸田` + `たば` + `せ`),
	//     `database` still gets `left_aligned = true` and proposes `友達とdatabaseを使う`.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false
		for ch in string("tomodachitodatabasewotukau") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		set, merr := build_mixed_candidates(&s, context.allocator)
		testing.expect_value(t, merr, Error.None)
		defer free_mixed_candidate_set(&set)
		testing.expect(t, !set.skipped)
		found := false
		for i in 0 ..< set.count {
			if set.cands[i].surface == "友達とdatabaseを使う" {
				found = true
				break
			}
		}
		testing.expect(t, found)
	}

	// 8b. Leading-particle guard in `candidate_keeps_word_whole`: `todatabase` (`[4,9)`) must NOT
	//     override `と` + `database` (`[5,9)`) when the only extra rune is a leading particle.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)
		defer session_destroy(&s)
		s.kana_mode = false
		for ch in string("tomodachitodatabasewotukau") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		sp_short := Mixed_Span{start = 5, end = 9, surf_len = 8}
		copy(sp_short.surf_buf[:8], transmute([]u8)string("database"))
		sp_long := Mixed_Span{start = 4, end = 9, surf_len = 10}
		copy(sp_long.surf_buf[:10], transmute([]u8)string("todatabase"))
		cand_short := Mixed_Sentence_Cand{surface = "友達とdatabaseを使う", span_count = 1}
		cand_short.spans[0] = sp_short
		cand_long := Mixed_Sentence_Cand{surface = "友達todatabaseを使う", span_count = 1}
		cand_long.spans[0] = sp_long
		testing.expect(t, !candidate_keeps_word_whole(&s, &cand_short, &cand_long, true))
	}
}

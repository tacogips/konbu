#+test
package engine

import "base:runtime"
import "core:strings"
import "core:testing"

@(test)
test_eval_surfaces_width_equal :: proc(t: ^testing.T) {
	// Full-width ASCII (U+FF01..U+FF5E) and ￥ (U+FFE5) compare equal to half-width ASCII.
	testing.expect(t, eval_surfaces_width_equal("本当?", "本当？"))
	testing.expect(t, eval_surfaces_width_equal("本当!", "本当！"))
	testing.expect(t, eval_surfaces_width_equal("今日給料日!", "今日給料日！"))
	testing.expect(t, eval_surfaces_width_equal("5月1日", "５月１日"))
	testing.expect(t, eval_surfaces_width_equal("(仮)", "（仮）"))
	testing.expect(t, eval_surfaces_width_equal("\\100", "￥１００"))
	testing.expect(t, eval_surfaces_width_equal("ABC123", "ＡＢＣ１２３"))
	testing.expect(t, eval_surfaces_width_equal("a+b=c", "ａ＋ｂ＝ｃ"))

	// Real Japanese marks are NOT full-width ASCII forms and stay distinct!
	testing.expect(t, !eval_surfaces_width_equal(",", "、"))
	testing.expect(t, !eval_surfaces_width_equal(".", "。"))
	testing.expect(t, !eval_surfaces_width_equal("-", "ー"))
	testing.expect(t, !eval_surfaces_width_equal("~", "〜"))
	testing.expect(t, !eval_surfaces_width_equal("[", "「"))
	testing.expect(t, !eval_surfaces_width_equal("]", "」"))
	testing.expect(t, !eval_surfaces_width_equal("/", "・"))
	testing.expect(t, !eval_surfaces_width_equal("本当?", "本当!"))
}

@(test)
test_halfwidth_first_all_paths_and_user_choice :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"ほんとう", "本当", 3, 3, 1800},
		{"ほんとう？", "本当？", 3, 3, 1500},
		{"？", "？", 5, 5, 800},
		{"！", "！", 5, 5, 800},
		{"５", "５", 5, 5, 800},
		{"はし", "橋", 3, 3, 1800},
		{"、", "、", 5, 5, 700},
		{"。", "。", 5, 5, 700},
		{"「", "「", 5, 5, 700},
		{"」", "」", 5, 5, 700},
		{"・", "・", 5, 5, 700},
		{"ー", "ー", 5, 5, 700},
		{"〜", "〜", 5, 5, 700},
		{"ょ", "ょ", 5, 5, 700},
	}
	romaji := STANDARD_TEST_ROMAJI
	mock := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&mock)

	eng, err := init(mock.view)
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	// 1. Dictionary / sentence conversion never outputs full-width ？/！/５ before half-width.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		for r in "ほんとう？" {
			_, _ = session_key(&s, Key{kind = .Char, r = r})
		}
		out, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, out.inserted, "本当?")
	}

	// 2. Single ? in candidate list: half-width `?` is first, full-width `？` follows after it.
	//    User explicitly choosing `？` is respected ONLY where chosen.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		out, _ := session_key(&s, Key{kind = .Char, r = '?', latin = '?'})
		testing.expect_value(t, out.marked, "?")
		_, _ = session_key(&s, Key{kind = .Space})
		cands, _ := session_seg_candidates(&s)
		testing.expect(t, len(cands) >= 2)
		testing.expect_value(t, cands[0].surface, "?")
		testing.expect_value(t, cands[1].surface, "？")

		// Explicitly pick full-width `？` (index 1, digit '2') -> respected!
		out2, _ := session_key(&s, Key{kind = .Char, r = '2'})
		testing.expect_value(t, out2.marked, "？")
		fin, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, fin.inserted, "？")
	}

	// 3. Real Japanese marks stay as they are and first in the candidate list.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = true
		real_marks := [?]struct {
			r:     rune,
			want:  string,
			latin: u8,
		}{
			{'、', "、", '<'},
			{'。', "。", '>'},
			{'「', "「", '}'},
			{'」', "」", '+'},
			{'・', "・", '?'},
			{'ー', "ー", '_'},
			{'ょ', "ょ", '('},
		}
		for m in real_marks {
			out, _ := session_key(&s, Key{kind = .Char, r = m.r, latin = m.latin, jis_kana = true})
			testing.expect_value(t, out.marked, m.want)
			_, _ = session_key(&s, Key{kind = .Space})
			cands, _ := session_seg_candidates(&s)
			testing.expect(t, len(cands) >= 2)
			testing.expect_value(t, cands[0].surface, m.want)
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
		}
	}
}

@(test)
test_bidirectional_symbol_table_and_kagi_direction :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"はし", "橋", 3, 3, 1800},
		{"「", "「", 5, 5, 700},
		{"」", "」", 5, 5, 700},
		{"、", "、", 5, 5, 700},
		{"。", "。", 5, 5, 700},
		{"・", "・", 5, 5, 700},
		{"ー", "ー", 5, 5, 700},
		{"〜", "〜", 5, 5, 700},
		{"゛", "゛", 5, 5, 700},
		{"゜", "゜", 5, 5, 700},
		{"ぬ", "ぬ", 5, 5, 700},
	}
	romaji := STANDARD_TEST_ROMAJI
	mock := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&mock)

	eng, err := init(mock.view)
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	has_surf :: proc(list: []Seg_Candidate, surf: string) -> bool {
		for c in list {
			if c.surface == surf do return true
		}
		return false
	}
	index_of :: proc(list: []Seg_Candidate, surf: string) -> int {
		for c, i in list {
			if c.surface == surf do return i
		}
		return -1
	}

	// 1. Reverse direction: Japanese marks typed in Kana mode offer their English counterparts.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = true

		// 「 typed via `}` -> index 0 is 「, index 1 is `}`, followed by reverse counterparts `[` and `"`.
		_, _ = session_key(&s, Key{kind = .Char, r = '「', latin = '}', jis_kana = true})
		_, _ = session_key(&s, Key{kind = .Space})
		cands, _ := session_seg_candidates(&s)
		testing.expect(t, len(cands) >= 4)
		testing.expect_value(t, cands[0].surface, "「")
		testing.expect_value(t, cands[1].surface, "}")
		testing.expect(t, has_surf(cands, "["))
		testing.expect(t, has_surf(cands, "\""))
		// No duplicates!
		for a, i in cands {
			for b in cands[i + 1:] {
				testing.expect(t, a.surface != b.surface)
			}
		}
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// 。 -> offers `.`; 、 -> offers `,`; ・ -> offers `/`
		rev_cases := [?]struct {
			r:     rune,
			latin: u8,
			want:  string,
		}{
			{'。', '>', "."},
			{'、', '<', ","},
			{'・', '?', "/"},
			{'ー', '_', "-"},
		}
		for rc in rev_cases {
			_, _ = session_key(&s, Key{kind = .Char, r = rc.r, latin = rc.latin, jis_kana = true})
			_, _ = session_key(&s, Key{kind = .Space})
			lc, _ := session_seg_candidates(&s)
			testing.expect(t, has_surf(lc, rc.want))
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
		}
	}

	// 2. Context-aware `"` and `'` direction (`「` vs `」`):
	//    - No unclosed `「` -> `「` before `」`
	//    - Unclosed `「` in left context (same line) -> `」` before `「`
	//    - Newline resets depth -> `「` before `」`
	//    - Unclosed `「` in earlier segment of current composition -> `」` before `「`
	{
		testing.expect_value(t, kagi_depth_on_line("前「中"), u8(1))
		testing.expect_value(t, kagi_depth_on_line("前「中」後"), u8(0))
		testing.expect_value(t, kagi_depth_on_line("前「中\n新しい行"), u8(0))

		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)

		// Closed context -> `「` comes before `」` for `"`.
		session_set_left_kagi_depth(&s, 0)
		_, _ = session_key(&s, Key{kind = .Char, r = '"', latin = '"'})
		_, _ = session_key(&s, Key{kind = .Space})
		c0, _ := session_seg_candidates(&s)
		testing.expect_value(t, c0[0].surface, "\"")
		testing.expect(t, index_of(c0, "「") > 0 && index_of(c0, "「") < index_of(c0, "」"))
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// Open `「` on same line -> `」` comes before `「` for `"` and `'`.
		session_set_left_kagi_depth(&s, 1)
		for q in ([2]u8{'"', '\''}) {
			_, _ = session_key(&s, Key{kind = .Char, r = rune(q), latin = q})
			_, _ = session_key(&s, Key{kind = .Space})
			cq, _ := session_seg_candidates(&s)
			testing.expect(t, index_of(cq, "」") > 0 && index_of(cq, "」") < index_of(cq, "「"))
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
		}

		// Present composition has `「` in segment 0, focus moves to `"` in segment 1 -> `」` first!
		session_set_left_kagi_depth(&s, 0)
		_, _ = session_key(&s, Key{kind = .Char, r = '「', latin = '['})
		_, _ = session_key(&s, Key{kind = .Char, r = '"', latin = '"'})
		_, _ = session_key(&s, Key{kind = .Space})
		_, _ = session_key(&s, Key{kind = .Right})
		c_in, _ := session_seg_candidates(&s)
		testing.expect(t, index_of(c_in, "」") > 0 && index_of(c_in, "」") < index_of(c_in, "「"))
	}

	// 3. Standalone voicing keys `゛` / `゜` offer `[` / `]` (US) or `@` / `[` (JIS).
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = true

		_, _ = session_key(&s, Key{kind = .Char, r = '゛', latin = '[', jis_kana = true})
		_, _ = session_key(&s, Key{kind = .Space})
		cb, _ := session_seg_candidates(&s)
		testing.expect(t, len(cb) >= 4)
		testing.expect_value(t, cb[0].surface, "゛")
		testing.expect_value(t, cb[1].surface, "[")
		testing.expect_value(t, cb[2].surface, "［")
		testing.expect(t, has_surf(cb, "「"))
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		_, _ = session_key(&s, Key{kind = .Char, r = '゜', latin = ']', jis_kana = true})
		_, _ = session_key(&s, Key{kind = .Space})
		cp, _ := session_seg_candidates(&s)
		testing.expect_value(t, cp[0].surface, "゜")
		testing.expect_value(t, cp[1].surface, "]")
		testing.expect_value(t, cp[2].surface, "］")
		testing.expect(t, has_surf(cp, "」"))
	}
}

@(test)
test_enclosing_pairs_all_7_nested_prefix_variants_and_segments :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"いま", "今", 3, 3, 1800},
		{"かり", "仮", 3, 3, 1800},
		{"かり", "借り", 3, 3, 2100},
		{"これは", "これは", 3, 3, 1800},
		{"です", "です", 3, 3, 1800},
		{"じゅうよう", "重要", 3, 3, 1800},
		{"りょうかい", "了解", 3, 3, 1800},
		{"かくにん", "確認", 3, 3, 1800},
		{"かんりょう", "完了", 3, 3, 1800},
		{"なまえ", "名前", 3, 3, 1800},
		{"ちゅうい", "注意", 3, 3, 1800},
		{"てすと", "テスト", 3, 3, 1800},
		{"らの", "らの", 3, 3, 1800},
		{"ょ", "ょ", 5, 5, 900},
		{"を", "を", 5, 5, 900},
		{"゛", "゛", 5, 5, 900},
		{"゜", "゜", 5, 5, 900},
		{"「", "「", 5, 5, 900},
		{"、", "、", 5, 5, 900},
		{"。", "。", 5, 5, 900},
		{"け", "け", 5, 5, 900},
		{"ろ", "ろ", 5, 5, 900},
		{"(", "(", 5, 5, 900},
		{")", ")", 5, 5, 900},
	}
	romaji := STANDARD_TEST_ROMAJI
	mock := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&mock)

	eng, err := init(mock.view)
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	type_kana :: proc(s: ^Session, keys: []struct {r: rune, l: u8}) {
		for k in keys {
			_, _ = session_key(s, Key{kind = .Char, r = k.r, latin = k.l, jis_kana = (k.r != '"')})
		}
	}
	has_surf :: proc(list: []Seg_Candidate, surf: string) -> bool {
		for c in list {
			if c.surface == surf do return true
		}
		return false
	}

	// 1. All 7 pairs in Kana mode: (), [], {}, <>, "", '', ``.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = true

		// (仮) from `ょかりを` (`(tl)`): offers `(仮)`, `（仮）`, `「仮」`, `『仮』`, `【仮】`!
		// Choosing `(仮)` makes `(` and `)` fixed segments of their own so `仮` stays selectable (`借り`)!
		type_kana(&s, {{'ょ', '('}, {'か', 't'}, {'り', 'l'}, {'を', ')'}})
		_, _ = session_key(&s, Key{kind = .Space})
		cands, _ := session_seg_candidates(&s)
		testing.expect(t, len(cands) >= 6)
		testing.expect(t, has_surf(cands, "(仮)"))
		testing.expect(t, has_surf(cands, "（仮）"))
		testing.expect(t, has_surf(cands, "「仮」"))
		testing.expect(t, has_surf(cands, "『仮』"))
		testing.expect(t, has_surf(cands, "【仮】"))

		// Choose `(仮)` -> splits into 3 segments: fixed `(`, selectable `仮`, fixed `)`!
		pair_idx := -1
		for c, ci in cands {
			if c.surface == "(仮)" {
				pair_idx = ci
				break
			}
		}
		testing.expect(t, pair_idx >= 1)
		out_ch, _ := session_choose(&s, pair_idx)
		testing.expect_value(t, out_ch.marked, "(仮)")
		testing.expect_value(t, len(s.display_segs), 3)
		testing.expect(t, s.display_segs[0].fixed && s.display_segs[0].surface == "(")
		testing.expect(t, !s.display_segs[1].fixed && s.display_segs[1].surface == "仮")
		testing.expect(t, s.display_segs[2].fixed && s.display_segs[2].surface == ")")
		// Reopen list and move to inner segment -> `借り` is selectable!
		_, _ = session_key(&s, Key{kind = .Space})
		_, _ = session_key(&s, Key{kind = .Right})
		inner_cands, _ := session_seg_candidates(&s)
		testing.expect(t, has_surf(inner_cands, "借り"))
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// [重要] with internal voicing `[` (`[d[*494]` -> `゛じゅうよう゜`): voicing `[` does NOT shadow outer `[`!
		type_kana(&s, {{'゛', '['}, {'し', 'd'}, {'゛', '['}, {'ゅ', '*'}, {'う', '4'}, {'よ', '9'}, {'う', '4'}, {'゜', ']'}})
		pbuf: [288]u8
		ps, pok := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, pok)
		testing.expect_value(t, ps, "[重要]")
		_, _ = session_key(&s, Key{kind = .Space})
		bc, _ := session_seg_candidates(&s)
		testing.expect(t, has_surf(bc, "[重要]") && has_surf(bc, "「重要」") && has_surf(bc, "［重要］"))
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// (了解) with internal yoon `(` (`(l(4te)` -> `ょりょうかいを`): yoon `(` does NOT shadow outer `(`!
		type_kana(&s, {{'ょ', '('}, {'り', 'l'}, {'ょ', '('}, {'う', '4'}, {'か', 't'}, {'い', 'e'}, {'を', ')'}})
		ps2, pok2 := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, pok2)
		testing.expect_value(t, ps2, "(了解)")
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// Prefix and suffix: `これは(仮)です`
		type_kana(&s, {
			{'こ', 'b'}, {'れ', ';'}, {'は', 'f'},
			{'ょ', '('}, {'か', 't'}, {'り', 'l'}, {'を', ')'},
			{'て', 'w'}, {'゛', '['}, {'す', 'r'},
		})
		ps3, pok3 := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, pok3)
		testing.expect_value(t, ps3, "これは(仮)です")
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// Nested pairs `([重要])` & multiple pairs `(確認)(完了)`
		type_kana(&s, {
			{'ょ', '('}, {'゛', '['}, {'し', 'd'}, {'゛', '['}, {'ゅ', '*'}, {'う', '4'}, {'よ', '9'}, {'う', '4'}, {'゜', ']'}, {'を', ')'},
		})
		ps4, pok4 := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, pok4)
		testing.expect_value(t, ps4, "([重要])")
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		type_kana(&s, {
			{'ょ', '('}, {'か', 't'}, {'く', 'h'}, {'に', 'i'}, {'ん', 'y'}, {'を', ')'},
			{'ょ', '('}, {'か', 't'}, {'ん', 'y'}, {'り', 'l'}, {'ょ', '('}, {'う', '4'}, {'を', ')'},
		})
		ps5, pok5 := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, pok5)
		testing.expect_value(t, ps5, "(確認)(完了)")
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// Remaining 5 pair kinds: `{名前}`, `<注意>`, `"仮"`, `'仮'`, `` `テスト` ``
		type_kana(&s, {{'゛', '{'}, {'な', 'u'}, {'ま', 'j'}, {'え', '5'}, {'「', '}'}})
		ps6, pok6 := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, pok6 && ps6 == "{名前}")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		type_kana(&s, {{'、', '<'}, {'ち', 'a'}, {'ゅ', '*'}, {'う', '4'}, {'い', 'e'}, {'。', '>'}})
		ps7, pok7 := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, pok7 && ps7 == "<注意>")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		type_kana(&s, {{'"', '"'}, {'か', 't'}, {'り', 'l'}, {'"', '"'}})
		ps8, pok8 := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, pok8 && ps8 == "\"仮\"")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		type_kana(&s, {{'け', '\''}, {'か', 't'}, {'り', 'l'}, {'け', '\''}})
		ps9, pok9 := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, pok9 && ps9 == "'仮'")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		type_kana(&s, {{'ろ', '`'}, {'て', 'w'}, {'す', 'r'}, {'と', 's'}, {'ろ', '`'}})
		ps10, pok10 := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, pok10 && ps10 == "`テスト`")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		// Opening-only `(今` and closing-only `今)` offered after Japanese.
		type_kana(&s, {{'ょ', '('}, {'い', 'e'}, {'ま', 'j'}})
		_, _ = session_key(&s, Key{kind = .Space})
		open_c, _ := session_seg_candidates(&s)
		testing.expect(t, len(open_c) >= 2 && open_c[0].surface != "(今" && has_surf(open_c, "(今"))
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		type_kana(&s, {{'い', 'e'}, {'ま', 'j'}, {'を', ')'}})
		_, _ = session_key(&s, Key{kind = .Space})
		close_c, _ := session_seg_candidates(&s)
		testing.expect(t, len(close_c) >= 2 && close_c[0].surface != "今)" && has_surf(close_c, "今)"))
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})
	}

	// 2. Romaji mode: `(ima)` offers alt pair forms `（今）`, `「今」`, `『今』`, `【今】` (both sides together)!
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		ima_seq := "(ima)"
		for i in 0 ..< len(ima_seq) {
			c := ima_seq[i]
			_, _ = session_key(&s, Key{kind = .Char, r = rune(c), latin = c})
		}
		_, _ = session_key(&s, Key{kind = .Space})
		rc, _ := session_seg_candidates(&s)
		testing.expect(t, has_surf(rc, "（今）"))
		testing.expect(t, has_surf(rc, "「今」"))
		testing.expect(t, has_surf(rc, "『今』"))
		testing.expect(t, has_surf(rc, "【今】"))
	}
}

@(test)
test_voicing_keys_in_typed_log_and_romaji_unified_rules :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"が", "が", 3, 3, 1800},
		{"ぱ", "ぱ", 3, 3, 1800},
		{"まけ", "負け", 3, 3, 1800},
		{"ふぉおーば", "ふぉおーば", 3, 3, 1800},
		{"ので", "ので", 3, 3, 1800},
		{"。", "。", 5, 5, 700},
		{"ー", "ー", 5, 5, 700},
	}
	romaji := STANDARD_TEST_ROMAJI
	mock := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&mock)

	eng, err := init(mock.view)
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	// 1. Voicing key (`゛`/`゜`) modifies kana in place but logs 1 typed char (`[`/`]`), exact on BS & undo.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = true

		_, _ = session_key(&s, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})
		_, _ = session_key(&s, Key{kind = .Char, r = '゛', latin = '[', jis_kana = true})
		buf: [MAX_TYPED_KEYS]u8
		w, _, ok := typed_keys_whole_live(&s, buf[:])
		testing.expect(t, ok)
		testing.expect_value(t, w, "t[")

		// Backspace removes the voiced kana and clears both log entries cleanly.
		_, _ = session_key(&s, Key{kind = .Backspace})
		testing.expect_value(t, s.typed.count, 0)

		// Unknown key (latin == 0) prevents offering anything.
		_, _ = session_key(&s, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})
		_, _ = session_key(&s, Key{kind = .Char, r = '゛', latin = 0, jis_kana = true})
		_, _, ok_unk := typed_keys_whole_live(&s, buf[:])
		testing.expect(t, !ok_unk)
	}

	// 2. Romaji mode (Point 5): unfinished romaji (`k`, `ky`, `sh`) never flashes; complete vs incomplete kana;
	//    `-`/`,`/`.` stay `ー`/`、`/`。` while Japanese and become `-`/`,`/`.` when shown as typed.
	{
		s, _ := session_init(&eng, live = true, model_off = false)
		defer session_destroy(&s)

		for seq in ([?]string{"k", "ky", "sh"}) {
			for i in 0 ..< len(seq) {
				_, _ = session_key(&s, Key{kind = .Char, r = rune(seq[i]), latin = seq[i]})
			}
			testing.expect(t, s.english.unfinished && !s.english.visible && !s.english.kana_decide)
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
		}

		// Complete kana ("make"): romaji_complete == true.
		make_seq := "make"
		for i in 0 ..< len(make_seq) {
			c := make_seq[i]
			_, _ = session_key(&s, Key{kind = .Char, r = rune(c), latin = c})
		}
		testing.expect(t, s.english.kana_decide && s.english.romaji_complete)
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		// Incomplete kana (`git`, `tmux`, `foo-bar`, `v1.2`): romaji_complete == false, kana_decide == true.
		for seq in ([?]string{"git", "tmux", "foo-bar", "v1.2"}) {
			for i in 0 ..< len(seq) {
				c := seq[i]
				_, _ = session_key(&s, Key{kind = .Char, r = rune(c), latin = c})
			}
			testing.expect(t, s.english.kana_decide && !s.english.romaji_complete)
			testing.expect_value(t, typed_ascii_word(&s), seq)
			_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})
		}

		// `foo-bar`: shows `ー` while Japanese, becomes `foo-bar` when shown as typed.
		out_fb: Step_Output
		fb_seq := "foo-bar"
		for i in 0 ..< len(fb_seq) {
			c := fb_seq[i]
			out_fb, _ = session_key(&s, Key{kind = .Char, r = rune(c), latin = c})
		}
		testing.expect(t, strings.contains(out_fb.marked, "ー"))
		s.english.visible = true
		fin_fb, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, fin_fb.inserted, "foo-bar")

		// Review Finding #7: Romaji `node.js` and `main.odin` stay in one composition (no rollover
		// at `.`), and `romaji_forms_complete_kana` returns false for interior `.`.
		for dotted in ([?]string{"node.js", "main.odin"}) {
			for i in 0 ..< len(dotted) {
				c := dotted[i]
				out_d, _ := session_key(&s, Key{kind = .Char, r = rune(c), latin = c})
				testing.expect_value(t, out_d.inserted, "")
			}
			testing.expect(t, s.english.kana_decide && !s.english.romaji_complete)
			testing.expect_value(t, typed_ascii_word(&s), dotted)
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
		}
	}
}

// Review Findings #1, #2, #4, #5, #6:
//   - Romaji enclosing pairs after single pending 'n' (`ん`) or pending consonant without 'nn'
//   - Voicing key (`[`/`]`) used as enclosing mark keeping the preceding Japanese word intact
//   - Single-segment empty pair deduplication + owner's named `ゆわ` (`80`/`８０`) and `ょを` (`()`) rules
//   - Enclosing pairs with `(ok)`, Backspace, Undo, 40-kana cap prefix trims, and settled segments
//   - Half-width insertion before full-width dictionary/transliteration candidates and `apply_word_scores`
@(test)
test_review_fixes_pairs_digits_empty_pairs_and_halfwidth :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"ほん", "本", 3, 3, 1800},
		{"かくにん", "確認", 3, 3, 1800},
		{"あんぜん", "安全", 3, 3, 1800},
		{"ほんぶん", "本文", 3, 3, 1800},
		{"ほぞん", "保存", 3, 3, 1800},
		{"じかん", "時間", 3, 3, 1800},
		{"かり", "仮", 3, 3, 1800},
		{"いま", "今", 3, 3, 1800},
		{"こうもく", "項目", 3, 3, 1800},
		{"こうも", "光も", 3, 3, 2200},
		{"いちらん", "一覧", 3, 3, 1800},
		{"いちらん", "一蘭", 3, 3, 2200},
		{"ゆわ", "湯わ", 3, 3, 1800},
		{"ゆ", "湯", 3, 3, 1800},
		{"わ", "輪", 3, 3, 1800},
		{"ねこ", "猫", 3, 3, 1800},
		{"いぬ", "犬", 3, 3, 1800},
		{"やま", "山", 3, 3, 1800},
		{"かわ", "川", 3, 3, 1800},
		{"うみ", "海", 3, 3, 1800},
		{"そら", "空", 3, 3, 1800},
		{"はてな", "？", 5, 5, 900},
		{"はてな", "？？", 5, 5, 950},
		{"はてな", "？！", 5, 5, 980},
		{"びっくり", "！？", 5, 5, 900},
		{"びっくり", "！", 5, 5, 920},
		{"びっくり", "！！", 5, 5, 940},
		{"ほんとう？", "本当？", 3, 3, 1500},
		{"５がつ１にち", "５月１日", 3, 3, 1500},
		{"ょ", "ょ", 5, 5, 900},
		{"を", "を", 5, 5, 900},
		{"け", "け", 5, 5, 900},
		{"゛", "゛", 5, 5, 900},
		{"゜", "゜", 5, 5, 900},
		{"「", "「", 5, 5, 900},
		{"、", "、", 5, 5, 900},
		{"。", "。", 5, 5, 900},
	}
	romaji := [?]Sess_Mock_Romaji{
		{"a", "あ", ""}, {"i", "い", ""}, {"u", "う", ""}, {"e", "え", ""}, {"o", "お", ""},
		{"ka", "か", ""}, {"ki", "き", ""}, {"ku", "く", ""}, {"ke", "け", ""}, {"ko", "こ", ""},
		{"sa", "さ", ""}, {"si", "し", ""}, {"su", "す", ""}, {"se", "せ", ""}, {"so", "そ", ""},
		{"za", "ざ", ""}, {"zi", "じ", ""}, {"zu", "ず", ""}, {"ze", "ぜ", ""}, {"zo", "ぞ", ""},
		{"ja", "じゃ", ""}, {"ji", "じ", ""}, {"ju", "じゅ", ""}, {"jo", "じょ", ""},
		{"ta", "た", ""}, {"ti", "ち", ""}, {"tu", "つ", ""}, {"te", "て", ""}, {"to", "と", ""},
		{"na", "な", ""}, {"ni", "に", ""}, {"nu", "ぬ", ""}, {"ne", "ね", ""}, {"no", "の", ""},
		{"ha", "は", ""}, {"hi", "ひ", ""}, {"hu", "ふ", ""}, {"he", "へ", ""}, {"ho", "ほ", ""},
		{"ba", "ば", ""}, {"bi", "び", ""}, {"bu", "ぶ", ""}, {"be", "べ", ""}, {"bo", "ぼ", ""},
		{"ma", "ま", ""}, {"mi", "み", ""}, {"mu", "む", ""}, {"me", "め", ""}, {"mo", "も", ""},
		{"ya", "や", ""}, {"yu", "ゆ", ""}, {"yo", "よ", ""},
		{"ra", "ら", ""}, {"ri", "り", ""}, {"ru", "る", ""}, {"re", "れ", ""}, {"ro", "ろ", ""},
		{"wa", "わ", ""}, {"wo", "を", ""}, {"nn", "ん", ""},
		{"[", "「", ""}, {"]", "」", ""}, {"-", "ー", ""}, {",", "、", ""}, {".", "。", ""},
	}
	mock := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&mock)

	eng, err := init(mock.view)
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	has_surf :: proc(list: []Seg_Candidate, surf: string) -> bool {
		for c in list {
			if c.surface == surf do return true
		}
		return false
	}
	index_of :: proc(list: []Seg_Candidate, surf: string) -> int {
		for c, i in list {
			if c.surface == surf do return i
		}
		return -1
	}
	assert_no_dups :: proc(t: ^testing.T, list: []Seg_Candidate) {
		for a, i in list {
			for b in list[i + 1:] {
				if a.whole_comp == b.whole_comp {
					testing.expect(t, a.surface != b.surface)
				}
				testing.expect(t, a.surface != b.surface)
			}
		}
	}
	type_kana :: proc(s: ^Session, keys: []struct {r: rune, l: u8}) {
		for k in keys {
			_, _ = session_key(s, Key{kind = .Char, r = k.r, latin = k.l, jis_kana = (k.r != '"')})
		}
	}
	type_romaji :: proc(s: ^Session, seq: string) {
		for i in 0 ..< len(seq) {
			c := seq[i]
			_, _ = session_key(s, Key{kind = .Char, r = rune(c), latin = c})
		}
	}

	// 1. Finding #1: Romaji enclosing pairs after pending 'n' (`ん`) or pending consonant (no 'nn'!).
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)

		Rom_Pair_Case :: struct {
			keys:     string,
			want_p0:  string,
			want_alt: string,
		}
		cases := [?]Rom_Pair_Case{
			{"(hon)", "(本)", "（本）"},
			{"(kakunin)", "(確認)", "（確認）"},
			{"[anzen]", "[安全]", "「安全」"},
			{"<honbun>", "<本文>", "〈本文〉"},
			{"\"hozon\"", "\"保存\"", "「保存」"},
			{"(ok)", "(おk)", "（おk）"},
			{"jikan(kari)", "時間(仮)", "時間（仮）"},
		}
		for tc in cases {
			type_romaji(&s, tc.keys)
			plan, pok := analyze_enclosing_pairs(&s)
			testing.expect(t, pok && plan.matched_pairs >= 1, tc.keys)
			pbuf: [288]u8
			ps, sp_ok := session_paired_candidate(&s, pbuf[:])
			testing.expect(t, sp_ok, tc.keys)
			testing.expect_value(t, ps, tc.want_p0)
			_, _ = session_key(&s, Key{kind = .Space})
			cands, _ := session_seg_candidates(&s)
			testing.expect(t, has_surf(cands, tc.want_alt), tc.keys)
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
		}
	}

	// 2. Finding #2: Voicing key `[` as enclosing mark in `こうもぐいちらん゜` (`b4mh[eaoy]` -> `項目[一覧]`)
	//    unvoices `ぐ` -> `く` onto the preceding chunk so `項目` converts intact and `一覧` stays selectable!
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = true

		type_kana(&s, {
			{'こ', 'b'}, {'う', '4'}, {'も', 'm'}, {'く', 'h'},
			{'゛', '['},
			{'い', 'e'}, {'ち', 'a'}, {'ら', 'o'}, {'ん', 'y'},
			{'゜', ']'},
		})
		pbuf: [288]u8
		ps, pok := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, pok)
		testing.expect_value(t, ps, "項目[一覧]")

		_, _ = session_key(&s, Key{kind = .Space})
		cands, _ := session_seg_candidates(&s)
		pidx := index_of(cands, "項目[一覧]")
		testing.expect(t, pidx >= 1)
		out_ch, ch_err := session_choose(&s, pidx)
		testing.expect_value(t, ch_err, Error.None)
		testing.expect_value(t, out_ch.marked, "項目[一覧]")
		testing.expect(t, display_segs_valid(&s, s.display_segs[:]))
		// Inner `一覧` stays unfixed & selectable (`一蘭` available)!
		testing.expect_value(t, len(s.display_segs), 3)
		testing.expect(t, s.display_segs[0].fixed && s.display_segs[0].surface == "項目[")
		testing.expect(t, !s.display_segs[1].fixed && s.display_segs[1].surface == "一覧")
		testing.expect(t, s.display_segs[2].fixed && s.display_segs[2].surface == "]")
		_, _ = session_key(&s, Key{kind = .Space})
		_, _ = session_key(&s, Key{kind = .Right})
		inner_c, _ := session_seg_candidates(&s)
		testing.expect(t, has_surf(inner_c, "一蘭"))
	}

	// 3. Finding #4: Named tests for `ゆわ` (`80` + `８０`), digit+symbol runs, `ょを` (`()`), and no duplicates!
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = true

		// Named `ゆわ` (`80`): offers `80` at index 1 and full-width `８０` after it!
		type_kana(&s, {{'ゆ', '8'}, {'わ', '0'}})
		_, _ = session_key(&s, Key{kind = .Space})
		c80, _ := session_seg_candidates(&s)
		assert_no_dups(t, c80)
		i80 := index_of(c80, "80")
		ifw80 := index_of(c80, "８０")
		testing.expect_value(t, i80, 1)
		testing.expect(t, ifw80 > i80)
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		// Digit+symbol runs (`100`, `3.14`, `12:30`, `50%`, `-5`) offer half-width then full-width!
		Digit_Case :: struct {
			keys: []struct {r: rune, l: u8},
			hw:   string,
			fw:   string,
		}
		d100 := [?]struct {r: rune, l: u8}{{'ぬ', '1'}, {'わ', '0'}, {'わ', '0'}}
		d314 := [?]struct {r: rune, l: u8}{{'あ', '3'}, {'る', '.'}, {'ぬ', '1'}, {'う', '4'}}
		d1230 := [?]struct {r: rune, l: u8}{{'ぬ', '1'}, {'ふ', '2'}, {'れ', ':'}, {'あ', '3'}, {'わ', '0'}}
		d50p := [?]struct {r: rune, l: u8}{{'え', '5'}, {'わ', '0'}, {'ぇ', '%'}}
		dm5 := [?]struct {r: rune, l: u8}{{'ほ', '-'}, {'え', '5'}}
		dcases := [?]Digit_Case{
			{d100[:], "100", "１００"},
			{d314[:], "3.14", "３．１４"},
			{d1230[:], "12:30", "１２：３０"},
			{d50p[:], "50%", "５０％"},
			{dm5[:], "-5", "－５"},
		}
		for dc in dcases {
			type_kana(&s, dc.keys)
			_, _ = session_key(&s, Key{kind = .Space})
			cd, _ := session_seg_candidates(&s)
			assert_no_dups(t, cd)
			ihw := index_of(cd, dc.hw)
			ifw := index_of(cd, dc.fw)
			testing.expect(t, ihw >= 1, dc.hw)
			testing.expect(t, ifw > ihw, dc.fw)
			_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})
		}

		// Named `ょを` (`()`): general rule auto-empty-pair makes `()` lead with `（）`, `「」`, `『』`
		// following, `ょを` staying in the list, and ZERO duplicate `()` candidates!
		type_kana(&s, {{'ょ', '('}, {'を', ')'}})
		ebuf: [16]u8
		ep, eok := session_auto_empty_pair(&s, ebuf[:])
		testing.expect(t, eok && ep == "()")
		_, _ = session_key(&s, Key{kind = .Space})
		c_yo, _ := session_seg_candidates(&s)
		assert_no_dups(t, c_yo)
		testing.expect_value(t, c_yo[0].surface, "()")
		testing.expect(t, index_of(c_yo, "（）") > 0)
		testing.expect(t, index_of(c_yo, "「」") > 0)
		testing.expect(t, index_of(c_yo, "『』") > 0)
		testing.expect(t, has_surf(c_yo, "ょを") || has_surf(c_yo, "ょ"))
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		// Other empty pairs leaving no Japanese reading: `゛゜`->`[]`, `゛「`->`{}`, `、。`->`<>`, `けけ`->`''`
		type_kana(&s, {{'け', '\''}, {'け', '\''}})
		ep_sq, ok_sq := session_auto_empty_pair(&s, ebuf[:])
		testing.expect(t, ok_sq && ep_sq == "''")
		_, _ = session_key(&s, Key{kind = .Space})
		c_sq, _ := session_seg_candidates(&s)
		assert_no_dups(t, c_sq)
		testing.expect_value(t, c_sq[0].surface, "''")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		type_kana(&s, {{'゛', '['}, {'゜', ']'}})
		ep_br, ok_br := session_auto_empty_pair(&s, ebuf[:])
		testing.expect(t, ok_br && ep_br == "[]")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		type_kana(&s, {{'゛', '{'}, {'「', '}'}})
		ep_bc, ok_bc := session_auto_empty_pair(&s, ebuf[:])
		testing.expect(t, ok_bc && ep_bc == "{}")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		type_kana(&s, {{'、', '<'}, {'。', '>'}})
		ep_ag, ok_ag := session_auto_empty_pair(&s, ebuf[:])
		testing.expect(t, ok_ag && ep_ag == "<>")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})
	}

	// 4. Finding #5: Enclosing pairs edge cases — `(ok)` in Kana, Backspace, Undo, settled segments,
	//    and 40-kana cap prefix trims (in both Kana and Romaji modes)!
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = true

		// (a) English inside pair in Kana mode (`ょらのを` -> typed `(ok)`) + Backspace + retype + Undo
		type_kana(&s, {{'ょ', '('}, {'ら', 'o'}, {'の', 'k'}, {'を', ')'}})
		buf: [MAX_TYPED_KEYS]u8
		w_ok, _, ok_w := typed_keys_whole_live(&s, buf[:])
		testing.expect(t, ok_w && w_ok == "(ok)")
		// Backspace removes closing `)` -> pair no longer matched; retype `)` -> matched again!
		_, _ = session_key(&s, Key{kind = .Backspace})
		plan_bs, pok_bs := analyze_enclosing_pairs(&s)
		testing.expect(t, pok_bs && plan_bs.unmatched && plan_bs.matched_pairs == 0)
		_, _ = session_key(&s, Key{kind = .Char, r = 'を', latin = ')', jis_kana = true})
		plan_re, pok_re := analyze_enclosing_pairs(&s)
		testing.expect(t, pok_re && plan_re.matched_pairs == 1)
		// Commit `(仮)` via pair preview and Undo restores reading + typed log with suppress_auto!
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})
		type_kana(&s, {{'ょ', '('}, {'か', 't'}, {'り', 'l'}, {'を', ')'}})
		testing.expect(t, session_set_pair_preview(&s, "(仮)"))
		fin_p, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, fin_p.inserted, "(仮)")
		undo_p, _ := session_key(&s, Key{kind = .Undo})
		testing.expect_value(t, undo_p.reading, "ょかりを")
		testing.expect(t, s.english.suppress_auto)
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		// (b) Settled segments (`settled_end > 0`) + enclosing pair `(仮)` in unsettled tail!
		//     Type 26 kana (13 two-kana words -> settles prefix) then `(仮)`.
		words_k := [?]struct {r1: rune, l1: u8, r2: rune, l2: u8}{
			{'ね', ',', 'こ', 'b'}, {'い', 'e', 'ぬ', '1'}, {'や', '7', 'ま', 'j'},
			{'か', 't', 'わ', '0'}, {'う', '4', 'み', 'n'}, {'そ', 'c', 'ら', 'o'},
		}
		for i in 0 ..< 14 {
			wk := words_k[i % len(words_k)]
			type_kana(&s, {{wk.r1, wk.l1}, {wk.r2, wk.l2}})
		}
		testing.expect(t, s.settled_end > 0, "28 kana must settle leading segments")
		type_kana(&s, {{'ょ', '('}, {'か', 't'}, {'り', 'l'}, {'を', ')'}})
		settled_after_type := s.settled_end
		testing.expect(t, settled_after_type > 0 && settled_after_type <= s.comp.reading - 4)
		plan_set, pok_set := analyze_enclosing_pairs(&s)
		testing.expect(t, pok_set && plan_set.matched_pairs == 1 && plan_set.tail_start == settled_after_type)
		pbuf: [288]u8
		ps_set, ok_set := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, ok_set && strings.has_suffix(ps_set, "(仮)"))
		testing.expect_value(t, apply_paired_choice(&s, 0), Error.None)
		testing.expect_value(t, s.settled_end, settled_after_type)
		testing.expect(t, display_segs_valid(&s, s.display_segs[:]))
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		// (c) 40-kana cap prefix trim (`s.typed.prefix_trimmed == true`) + enclosing pair `(今)`!
		for i in 0 ..< 22 {
			wk := words_k[i % len(words_k)]
			type_kana(&s, {{wk.r1, wk.l1}, {wk.r2, wk.l2}})
		}
		testing.expect(t, s.typed.prefix_trimmed, "44 kana must trigger 40-kana cap trim")
		type_kana(&s, {{'ょ', '('}, {'い', 'e'}, {'ま', 'j'}, {'を', ')'}})
		plan_trim, pok_trim := analyze_enclosing_pairs(&s)
		testing.expect(t, pok_trim && plan_trim.matched_pairs == 1)
		ps_trim, ok_trim := session_paired_candidate(&s, pbuf[:])
		testing.expect(t, ok_trim && strings.has_suffix(ps_trim, "(今)"))
	}

	// 5. Finding #6: `segment_candidates` inserts half-width before every disallowed full-width
	//    dictionary/transliteration candidate, and `apply_word_scores` keeps half-width first.
	{
		check_hw_before_fw :: proc(t: ^testing.T, eng: ^Engine, rd: string, hw: string, fw: string) {
			cands, cerr := segment_candidates(eng, rd, context.allocator)
			testing.expect_value(t, cerr, Error.None)
			defer {
				for &c in cands { delete(c.surface) }
				delete(cands)
			}
			ihw := index_of(cands, hw)
			ifw := index_of(cands, fw)
			testing.expect(t, ihw >= 0 && ifw > ihw, rd)
		}
		check_hw_before_fw(t, &eng, "はてな", "?", "？")
		check_hw_before_fw(t, &eng, "はてな", "??", "？？")
		check_hw_before_fw(t, &eng, "はてな", "?!", "？！")
		check_hw_before_fw(t, &eng, "びっくり", "!?", "！？")
		check_hw_before_fw(t, &eng, "びっくり", "!", "！")
		check_hw_before_fw(t, &eng, "びっくり", "!!", "！！")
		check_hw_before_fw(t, &eng, "ほんとう？", "ホントウ?", "ホントウ？")
		check_hw_before_fw(t, &eng, "ほんとう？", "ﾎﾝﾄｳ?", "ﾎﾝﾄｳ？")
		check_hw_before_fw(t, &eng, "５がつ１にち", "5ガツ1ニチ", "５ガツ１ニチ")

		// `apply_word_scores` must never reorder full-width `？` ahead of half-width `?` on unfixed seg!
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.word_navigation = true
		for r in "はてな" {
			_, _ = session_key(&s, Key{kind = .Char, r = r})
		}
		_, _ = session_key(&s, Key{kind = .Space})
		list := word_candidates(&s, 0)
		if len(list) >= 2 {
			surfs := make([]string, len(list))
			defer delete(surfs)
			scores := make([]i32, len(list))
			defer delete(scores)
			for c, ci in list {
				surfs[ci] = c.surface
				// Deliberately give full-width `？` a much higher model score than half-width `?`!
				if c.surface == "？" {
					scores[ci] = 1000
				} else if c.surface == "?" {
					scores[ci] = -100
				} else {
					scores[ci] = -500
				}
			}
			_ = apply_word_scores(&s, 0, surfs, scores)
			list_after := word_candidates(&s, 0)
			testing.expect(t, index_of(list_after, "?") < index_of(list_after, "？"))
			testing.expect(t, s.display_segs[0].surface != "？")
		}
	}
}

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

	// 2. Context-aware `"` and `'` direction (`「` vs `」`, plus D.2/D.3/D.4):
	//    - No unclosed `「` -> `「` before `」`
	//    - Unclosed `「` in left context (same line) -> `」` displayed directly and first, `『` before `「`
	//    - Newline resets stack -> `「` before `」`
	//    - Unclosed `「` in earlier segment of current composition -> `」` displayed directly and first
	{
		testing.expect_value(t, bracket_stack_on_line("前「中").len, u8(1))
		testing.expect_value(t, bracket_stack_on_line("前「中」後").len, u8(0))
		testing.expect_value(t, bracket_stack_on_line("前「中\n新しい行").len, u8(0))

		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)

		// Closed context -> `「` comes before `」` for `"`.
		session_set_left_brackets(&s, {})
		_, _ = session_key(&s, Key{kind = .Char, r = '"', latin = '"'})
		_, _ = session_key(&s, Key{kind = .Space})
		c0, _ := session_seg_candidates(&s)
		testing.expect_value(t, c0[0].surface, "\"")
		testing.expect(t, index_of(c0, "「") > 0 && index_of(c0, "「") < index_of(c0, "」"))
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})
		_, _ = session_key(&s, Key{kind = .Escape})

		// Open `「` on same line -> `」` is displayed directly and FIRST for `"` and `'`, and `『` precedes `「`.
		session_set_left_brackets(&s, bracket_stack_on_line("前「中"))
		for q in ([2]u8{'"', '\''}) {
			out_q, _ := session_key(&s, Key{kind = .Char, r = rune(q), latin = q})
			testing.expect_value(t, out_q.marked, "」")
			_, _ = session_key(&s, Key{kind = .Space})
			cq, _ := session_seg_candidates(&s)
			testing.expect_value(t, index_of(cq, "」"), 0)
			testing.expect(t, index_of(cq, "『") > 0 && index_of(cq, "『") < index_of(cq, "「"))
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
			_, _ = session_key(&s, Key{kind = .Escape})
		}

		// Present composition has `「` in segment 0, typing `"` in segment 1 -> `」` displayed and first!
		session_set_left_brackets(&s, {})
		_, _ = session_key(&s, Key{kind = .Char, r = '「', latin = '['})
		out_in, _ := session_key(&s, Key{kind = .Char, r = '"', latin = '"'})
		testing.expect_value(t, out_in.marked, "「」")
		_, _ = session_key(&s, Key{kind = .Space})
		_, _ = session_key(&s, Key{kind = .Right})
		c_in, _ := session_seg_candidates(&s)
		testing.expect_value(t, index_of(c_in, "」"), 0)
		testing.expect(t, index_of(c_in, "」") < index_of(c_in, "「"))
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

// TASK.md Section D (D.1–D.8):
//   - Bounded open-bracket stack for all 19 openable kinds, straight quotes parity,
//     apostrophe-between-letters exclusion, mismatched close closes nothing, newline reset
//   - Closing mark puts innermost open bracket's closing form first (before half-width-first)
//     and displays directly without conversion in Romaji & unambiguous Kana mode
//   - Nested opening (`「` -> `『` before `「`, `"` still closes `」` first)
//   - Lifecycle: after commit, inside one composition, across line break, Backspace over open, undo
//   - Kana lone closing-mark keys (`を`, `゜`, `」`, `。`, `け`) put fitting closing mark first after Space
//   - Shared-table bracket readings `かっこ`, `かぎかっこ`, `とじかっこ`
//   - >= 24-row unit table for D.6
@(test)
test_section_d_closing_bracket_stack_and_table :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"かり", "仮", 3, 3, 1800},
		{"ほん", "本", 3, 3, 1800},
		{"かっこ", "括弧", 3, 3, 1500},
		{"かっこ", "格好", 3, 3, 1700},
		{"かぎかっこ", "鉤括弧", 3, 3, 1500},
		{"かぎかっこ", "かぎ括弧", 3, 3, 1700},
		{"とじかっこ", "閉じ括弧", 3, 3, 1500},
		{"を", "を", 5, 5, 900},
		{"ょ", "ょ", 5, 5, 900},
		{"は", "は", 5, 5, 900},
		{"ぱ", "ぱ", 5, 5, 900},
		{"゛", "゛", 5, 5, 900},
		{"゜", "゜", 5, 5, 900},
		{"「", "「", 5, 5, 900},
		{"」", "」", 5, 5, 900},
		{"、", "、", 5, 5, 900},
		{"。", "。", 5, 5, 900},
		{"け", "け", 5, 5, 900},
	}
	romaji := [?]Sess_Mock_Romaji{
		{"a", "あ", ""}, {"i", "い", ""}, {"u", "う", ""}, {"e", "え", ""}, {"o", "お", ""},
		{"ka", "か", ""}, {"ki", "き", ""}, {"ku", "く", ""}, {"ke", "け", ""}, {"ko", "こ", ""},
		{"gi", "ぎ", ""}, {"to", "と", ""}, {"ji", "じ", ""}, {"ri", "り", ""}, {"ho", "ほ", ""},
		{"wo", "を", ""}, {"nn", "ん", ""}, {"kk", "っ", "k"},
		{"[", "「", ""}, {"]", "」", ""}, {"-", "ー", ""}, {",", "、", ""}, {".", "。", ""},
	}
	mock := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&mock)

	eng, err := init(mock.view)
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	index_of :: proc(list: []Seg_Candidate, surf: string) -> int {
		for c, i in list {
			if c.surface == surf do return i
		}
		return -1
	}
	no_dups :: proc(t: ^testing.T, list: []Seg_Candidate, label: string) {
		for a, i in list {
			for b in list[i + 1:] {
				if a.whole_comp == b.whole_comp {
					testing.expect(t, a.surface != b.surface, label)
				}
			}
		}
	}

	// 1. D.1 stack unit tests: all 19 openable kinds, straight quotes, apostrophes, mismatch, newline, overflow.
	{
		for ent in BRACKET_TABLE {
			st := bracket_stack_on_line(ent.open)
			top, ok := bracket_stack_top(st)
			testing.expect(t, ok, ent.open)
			testing.expect_value(t, top, ent.kind)

			closed_str, _ := strings.concatenate({ent.open, "中身", ent.close}, context.allocator)
			defer delete(closed_str)
			st_closed := bracket_stack_on_line(closed_str)
			testing.expect_value(t, st_closed.len, u8(0))
		}
		// Apostrophe between letters is NOT a quote; quote before contraction stays open!
		testing.expect_value(t, bracket_stack_on_line("don't it's O'Brien").len, u8(0))
		st_q := bracket_stack_on_line("'it's ")
		top_q, ok_q := bracket_stack_top(st_q)
		testing.expect(t, ok_q && top_q == .Straight_SQuote)
		testing.expect_value(t, bracket_stack_on_line(`"odd`).len, u8(1))
		testing.expect_value(t, bracket_stack_on_line(`"even"`).len, u8(0))
		// Mismatched closing marks close nothing!
		st_mm1 := bracket_stack_on_line("（テスト]")
		top_mm1, ok_mm1 := bracket_stack_top(st_mm1)
		testing.expect(t, ok_mm1 && top_mm1 == .Full_Paren && st_mm1.len == 1)
		st_mm2 := bracket_stack_on_line("（テスト「中）")
		top_mm2, ok_mm2 := bracket_stack_top(st_mm2)
		testing.expect(t, ok_mm2 && top_mm2 == .Kagi && st_mm2.len == 2)
		testing.expect_value(t, bracket_stack_on_line("テスト）").len, u8(0))
		// Across line breaks (\n and \r): nothing open!
		testing.expect_value(t, bracket_stack_on_line("（テスト\n新しい行").len, u8(0))
		testing.expect_value(t, bracket_stack_on_line("『テスト\r新しい行").len, u8(0))
		// Fixed-size stack overflow keeps innermost brackets intact.
		deep: strings.Builder
		strings.builder_init(&deep)
		defer strings.builder_destroy(&deep)
		for _ in 0 ..< 40 {
			strings.write_string(&deep, "（")
		}
		strings.write_string(&deep, "【")
		st_deep := bracket_stack_on_line(strings.to_string(deep))
		testing.expect_value(t, st_deep.len, u8(MAX_OPEN_BRACKETS))
		top_deep, ok_deep := bracket_stack_top(st_deep)
		testing.expect(t, ok_deep && top_deep == .Sumi)
	}

	// 2. D.6 >= 24-row unit table covering every kind, nested, straight quotes, apostrophe,
	//    newline, mismatched close, Romaji & Kana modes, and Kana lone closing keys.
	Bracket_Row :: struct {
		label:       string,
		left:        string,
		kana_mode:   bool,
		key:         Key,
		want_direct: string, // expected marked text without conversion
		want_c0:     string, // expected cands[0] after Space
		want_c1:     string, // optional expected cands[1] ("" = skip check)
	}
	rows := [?]Bracket_Row{
		{"half_paren",       "a(",          false, Key{kind = .Char, r = ']', latin = ']'},  ")",  ")",  ""},
		{"half_bracket",     "a[",          false, Key{kind = .Char, r = ')', latin = ')'},  "]",  "]",  ""},
		{"half_brace",       "a{",          false, Key{kind = .Char, r = ')', latin = ')'},  "}",  "}",  ""},
		{"half_angle",       "a<",          false, Key{kind = .Char, r = ')', latin = ')'},  ">",  ">",  ""},
		{"full_paren",       "前（中",       false, Key{kind = .Char, r = ')', latin = ')'},  "）", "）", ")"},
		{"full_bracket",     "前［中",       false, Key{kind = .Char, r = ')', latin = ')'},  "］", "］", ")"},
		{"full_brace",       "前｛中",       false, Key{kind = .Char, r = ')', latin = ')'},  "｝", "｝", ")"},
		{"full_angle",       "前＜中",       false, Key{kind = .Char, r = ')', latin = ')'},  "＞", "＞", ")"},
		{"kagi",             "前「中",       false, Key{kind = .Char, r = ')', latin = ')'},  "」", "」", ")"},
		{"double_kagi",      "前『中",       false, Key{kind = .Char, r = ']', latin = ']'},  "』", "』", "]"},
		{"sumi",             "前【中",       false, Key{kind = .Char, r = ')', latin = ')'},  "】", "】", ")"},
		{"tortoise",         "前〔中",       false, Key{kind = .Char, r = ')', latin = ')'},  "〕", "〕", ")"},
		{"angle_ja",         "前〈中",       false, Key{kind = .Char, r = ')', latin = ')'},  "〉", "〉", ")"},
		{"double_angle",     "前《中",       false, Key{kind = .Char, r = ')', latin = ')'},  "》", "》", ")"},
		{"curly_dquote",     "前“中",       false, Key{kind = .Char, r = '"', latin = '"'},  "”",  "”",  "\""},
		{"curly_squote",     "前‘中",       false, Key{kind = .Char, r = '\'', latin = '\''}, "’", "’",  "'"},
		{"double_prime",     "前〝中",       false, Key{kind = .Char, r = '"', latin = '"'},  "〟", "〟", "\""},
		{"straight_dquote",  `say "hi`,     false, Key{kind = .Char, r = ')', latin = ')'},  `"`,  `"`,  ""},
		{"straight_squote",  "say 'it's",   false, Key{kind = .Char, r = ')', latin = ')'},  `'`,  `'`,  ""},
		{"nested_kagi_in_fp","（テスト「中", false, Key{kind = .Char, r = ')', latin = ')'},  "」", "」", "）"},
		{"newline_reset",    "（テスト\n次", false, Key{kind = .Char, r = ')', latin = ')'},  ")",  ")",  "）"},
		{"apostrophe_none",  "don't ",      false, Key{kind = .Char, r = ')', latin = ')'},  ")",  ")",  "）"},
		{"mismatch_keeps",   "【重要]",      false, Key{kind = .Char, r = ')', latin = ')'},  "】", "】", ")"},
		{"kana_kagi_close",  "前（中",       true,  Key{kind = .Char, r = '」', latin = '+', jis_kana = true}, "）", "）", ""},
		{"kana_lone_wo",     "前【中",       true,  Key{kind = .Char, r = 'を', latin = ')', jis_kana = true}, "を", "】", "を"},
		{"kana_lone_handak", "前『中",       true,  Key{kind = .Char, r = '゜', latin = ']', jis_kana = true}, "゜", "』", "゜"},
		{"kana_lone_kuten",  "前（中",       true,  Key{kind = .Char, r = '。', latin = '>', jis_kana = true}, "。", "）", "。"},
		{"kana_lone_wo_none","前なし",       true,  Key{kind = .Char, r = 'を', latin = ')', jis_kana = true}, "を", "を", ")"},
	}
	testing.expect(t, len(rows) >= 20)
	for row in rows {
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = row.kana_mode
		session_set_left_brackets(&s, bracket_stack_on_line(row.left))
		out, _ := session_key(&s, row.key)
		testing.expect_value(t, out.marked, row.want_direct)
		_, _ = session_key(&s, Key{kind = .Space})
		cands, _ := session_seg_candidates(&s)
		testing.expect(t, len(cands) >= 2, row.label)
		testing.expect_value(t, cands[0].surface, row.want_c0)
		if len(row.want_c1) > 0 {
			testing.expect_value(t, cands[1].surface, row.want_c1)
		}
		no_dups(t, cands, row.label)
	}

	// 3. D.3: Kana `を` inside a multi-kana composition (`ほんを`) and voicing `は゜` (`ぱ`)
	//    stay Japanese even while a bracket is open; on segment `を`, fitting mark leads among marks.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = true
		session_set_left_brackets(&s, bracket_stack_on_line("前（中"))

		// `は` + `゜` -> voices into `ぱ` (stays Japanese!)
		_, _ = session_key(&s, Key{kind = .Char, r = 'は', latin = 'f', jis_kana = true})
		out_v, _ := session_key(&s, Key{kind = .Char, r = '゜', latin = ']', jis_kana = true})
		testing.expect_value(t, out_v.marked, "ぱ")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		// `ほんを` -> `を` stays Japanese (`本を`); shrinking to segment `を` keeps `を` at 0 and puts fitting `）` first among marks!
		_, _ = session_key(&s, Key{kind = .Char, r = 'ほ', latin = '-', jis_kana = true})
		_, _ = session_key(&s, Key{kind = .Char, r = 'ん', latin = 'y', jis_kana = true})
		out_w, _ := session_key(&s, Key{kind = .Char, r = 'を', latin = ')', jis_kana = true})
		testing.expect_value(t, out_w.marked, "本を")
		_, _ = session_key(&s, Key{kind = .Left, mods = {.Shift}})
		_, _ = session_key(&s, Key{kind = .Right})
		_, _ = session_key(&s, Key{kind = .Space})
		cw, _ := session_seg_candidates(&s)
		testing.expect_value(t, cw[0].surface, "を")
		testing.expect_value(t, cw[1].surface, "）")
	}

	// 4. D.4: Opening nesting inside `「`: `[`, `「`, `"` offer `『` before `「` (`"` still offers `」` first).
	{
		for kana_m in ([2]bool{false, true}) {
			s, _ := session_init(&eng, live = true, model_off = true)
			defer session_destroy(&s)
			s.kana_mode = kana_m
			session_set_left_brackets(&s, bracket_stack_on_line("前「中"))

			if kana_m {
				_, _ = session_key(&s, Key{kind = .Char, r = '゛', latin = '[', jis_kana = true})
			} else {
				_, _ = session_key(&s, Key{kind = .Char, r = '[', latin = '['})
			}
			_, _ = session_key(&s, Key{kind = .Space})
			cb, _ := session_seg_candidates(&s)
			testing.expect(t, index_of(cb, "『") >= 0 && index_of(cb, "「") > index_of(cb, "『"))
			_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

			_, _ = session_key(&s, Key{kind = .Char, r = '"', latin = '"'})
			_, _ = session_key(&s, Key{kind = .Space})
			cq, _ := session_seg_candidates(&s)
			testing.expect_value(t, cq[0].surface, "」")
			testing.expect(t, index_of(cq, "『") > 0 && index_of(cq, "「") > index_of(cq, "『"))
		}
	}

	// 5. D.6 lifecycle: after commit, inside one composition, Backspace over open, undo, across newline.
	{
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)

		// After commit: commit `（`, then type `)` -> `）` directly!
		_, _ = session_key(&s, Key{kind = .Char, r = '(', latin = '('})
		_, _ = session_key(&s, Key{kind = .Space})
		idx_fp := -1
		c0, _ := session_seg_candidates(&s)
		for c, ci in c0 {
			if c.surface == "（" { idx_fp = ci; break }
		}
		testing.expect(t, idx_fp >= 0)
		_, _ = session_choose(&s, idx_fp)
		fin_open, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, fin_open.inserted, "（")

		out_cl, _ := session_key(&s, Key{kind = .Char, r = ')', latin = ')'})
		testing.expect_value(t, out_cl.marked, "）")
		fin_cl, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, fin_cl.inserted, "）")
		// Now closed: next `)` stays half-width `)`.
		out_hw, _ := session_key(&s, Key{kind = .Char, r = ')', latin = ')'})
		testing.expect_value(t, out_hw.marked, ")")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		// Commit `「`, then Undo -> restored to composition, Backspace removes it, then `)` stays half-width `)`!
		_, _ = session_key(&s, Key{kind = .Char, r = '[', latin = '['})
		fin_k, _ := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, fin_k.inserted, "「")
		_, _ = session_key(&s, Key{kind = .Undo})
		_, _ = session_key(&s, Key{kind = .Backspace})
		out_after_undo, _ := session_key(&s, Key{kind = .Char, r = ')', latin = ')'})
		testing.expect_value(t, out_after_undo.marked, ")")
		_, _ = session_key(&s, Key{kind = .Escape}); _, _ = session_key(&s, Key{kind = .Escape})

		// Inside one composition: `「` + `kari` + `)` -> `「仮」` without conversion!
		_, _ = session_key(&s, Key{kind = .Char, r = '[', latin = '['})
		for ch in "kari" {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		out_one, _ := session_key(&s, Key{kind = .Char, r = ')', latin = ')'})
		testing.expect_value(t, out_one.marked, "「仮」")
		// Backspace over `」`, `り`, `か`, `「`, then `)` -> half-width `)`.
		for _ in 0 ..< 4 {
			_, _ = session_key(&s, Key{kind = .Backspace})
		}
		out_after_bs, _ := session_key(&s, Key{kind = .Char, r = ')', latin = ')'})
		testing.expect_value(t, out_after_bs.marked, ")")
	}

	// 6. D.8 readings `かっこ`, `かぎかっこ`, `とじかっこ`: dictionary word first when nothing open,
	//    fitting closing mark first when a bracket is open, all 12 Japanese kinds from shared table.
	{
		Reading_Case :: struct {
			rd:        string,
			dict_top:  string,
			want_pair: bool,
			want_open: bool,
		}
		rcases := [?]Reading_Case{
			{"かっこ",     "括弧",     true,  true},
			{"かぎかっこ", "鉤括弧",   false, true},
			{"とじかっこ", "閉じ括弧", false, false},
		}
		for rc in rcases {
			// Nothing open: dictionary word keeps index 0, all 12 Japanese kinds reachable.
			s0, _ := session_init(&eng, live = true, model_off = true)
			defer session_destroy(&s0)
			for r in rc.rd {
				_, _ = session_key(&s0, Key{kind = .Char, r = r})
			}
			_, _ = session_key(&s0, Key{kind = .Space})
			c0, _ := session_seg_candidates(&s0)
			testing.expect(t, len(c0) > 12, rc.rd)
			testing.expect_value(t, c0[0].surface, rc.dict_top)
			no_dups(t, c0, rc.rd)
			for ent in BRACKET_TABLE {
				if !ent.jp_kind do continue
				testing.expect(t, index_of(c0, ent.close) >= 0, rc.rd)
				if rc.want_open {
					testing.expect(t, index_of(c0, ent.open) >= 0, rc.rd)
				}
				if rc.want_pair {
					testing.expect(t, index_of(c0, ent.pair) >= 0, rc.rd)
				}
			}

			// Bracket open (`【`): fitting closing mark `】` is FIRST (index 0, before dictionary word)!
			s1, _ := session_init(&eng, live = true, model_off = true)
			defer session_destroy(&s1)
			session_set_left_brackets(&s1, bracket_stack_on_line("前【中"))
			for r in rc.rd {
				_, _ = session_key(&s1, Key{kind = .Char, r = r})
			}
			_, _ = session_key(&s1, Key{kind = .Space})
			c1, _ := session_seg_candidates(&s1)
			testing.expect_value(t, c1[0].surface, "】")
			testing.expect(t, index_of(c1, rc.dict_top) > 0, rc.rd)
			no_dups(t, c1, rc.rd)
		}
	}
}

// TASK.md D.7: Every bracket key (`(`, `[`, `{`, `<`, `"`, `'`, closing keys, direct Japanese
// brackets, empty pairs, and pairs around text) offers EVERY ONE of the 12 Japanese bracket kinds
// (`（ 「 『 【 〔 ［ ｛ 〈 《 ＜ “ ‘`, closing and pairs in the same order, no duplicates) in
// BOTH Romaji and Kana modes.
@(test)
test_section_d7_every_key_against_every_japanese_bracket_kind :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"かり", "仮", 3, 3, 1800},
		{"ょ", "ょ", 5, 5, 900},
		{"を", "を", 5, 5, 900},
		{"゛", "゛", 5, 5, 900},
		{"゜", "゜", 5, 5, 900},
		{"「", "「", 5, 5, 900},
		{"」", "」", 5, 5, 900},
		{"、", "、", 5, 5, 900},
		{"。", "。", 5, 5, 900},
		{"け", "け", 5, 5, 900},
	}
	romaji := [?]Sess_Mock_Romaji{
		{"ka", "か", ""}, {"ri", "り", ""}, {"[", "「", ""}, {"]", "」", ""},
	}
	mock := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&mock)

	eng, err := init(mock.view)
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	has_cand :: proc(list: []Seg_Candidate, surf: string) -> bool {
		for c in list {
			if c.surface == surf do return true
		}
		return false
	}
	check_no_dups :: proc(t: ^testing.T, list: []Seg_Candidate, label: string) {
		for a, i in list {
			for b in list[i + 1:] {
				if a.whole_comp == b.whole_comp {
					testing.expect(t, a.surface != b.surface, label)
				}
			}
		}
	}

	// 1. Single keys (opening, closing, quotes, and direct Japanese brackets) in BOTH modes.
	Single_Case :: struct {
		label:     string,
		kana_mode: bool,
		key:       Key,
		want_open: bool,
		want_close: bool,
	}
	single_cases := [?]Single_Case{
		// Romaji single keys
		{"rom_(",  false, Key{kind = .Char, r = '(', latin = '('},   true,  false},
		{"rom_[",  false, Key{kind = .Char, r = '[', latin = '['},   true,  false},
		{"rom_{",  false, Key{kind = .Char, r = '{', latin = '{'},   true,  false},
		{"rom_<",  false, Key{kind = .Char, r = '<', latin = '<'},   true,  false},
		{"rom_)",  false, Key{kind = .Char, r = ')', latin = ')'},   false, true},
		{"rom_]",  false, Key{kind = .Char, r = ']', latin = ']'},   false, true},
		{"rom_}",  false, Key{kind = .Char, r = '}', latin = '}'},   false, true},
		{"rom_>",  false, Key{kind = .Char, r = '>', latin = '>'},   false, true},
		{"rom_dq", false, Key{kind = .Char, r = '"', latin = '"'},   true,  true},
		{"rom_sq", false, Key{kind = .Char, r = '\'', latin = '\''}, true,  true},
		// Kana single keys
		{"kana_(",  true, Key{kind = .Char, r = 'ょ', latin = '(', jis_kana = true},  true,  false},
		{"kana_[",  true, Key{kind = .Char, r = '゛', latin = '[', jis_kana = true},  true,  false},
		{"kana_{",  true, Key{kind = .Char, r = '゛', latin = '{', jis_kana = true},  true,  false},
		{"kana_<",  true, Key{kind = .Char, r = '、', latin = '<', jis_kana = true},  true,  false},
		{"kana_)",  true, Key{kind = .Char, r = 'を', latin = ')', jis_kana = true},  false, true},
		{"kana_]",  true, Key{kind = .Char, r = '゜', latin = ']', jis_kana = true},  false, true},
		{"kana_>",  true, Key{kind = .Char, r = '。', latin = '>', jis_kana = true},  false, true},
		{"kana_dq", true, Key{kind = .Char, r = '"',  latin = '"'},                   true,  true},
		{"kana_sq", true, Key{kind = .Char, r = 'け', latin = '\'', jis_kana = true}, true,  true},
		{"kana_「", true, Key{kind = .Char, r = '「', latin = '}', jis_kana = true},  true,  false},
		{"kana_」", true, Key{kind = .Char, r = '」', latin = '+', jis_kana = true},  false, true},
		// Direct Japanese brackets
		{"dir_（",  false, Key{kind = .Char, r = '（'}, true,  false},
		{"dir_『",  false, Key{kind = .Char, r = '『'}, true,  false},
		{"dir_【",  false, Key{kind = .Char, r = '【'}, true,  false},
		{"dir_）",  false, Key{kind = .Char, r = '）'}, false, true},
		{"dir_』",  false, Key{kind = .Char, r = '』'}, false, true},
		{"dir_】",  false, Key{kind = .Char, r = '】'}, false, true},
	}
	for sc in single_cases {
		s, _ := session_init(&eng, live = true, model_off = true)
		defer session_destroy(&s)
		s.kana_mode = sc.kana_mode
		_, _ = session_key(&s, sc.key)
		_, _ = session_key(&s, Key{kind = .Space})
		cands, _ := session_seg_candidates(&s)
		check_no_dups(t, cands, sc.label)
		for ent in BRACKET_TABLE {
			if !ent.jp_kind do continue
			if sc.want_open {
				testing.expect(t, has_cand(cands, ent.open), sc.label)
			}
			if sc.want_close {
				testing.expect(t, has_cand(cands, ent.close), sc.label)
			}
		}
	}

	// 2. Pairs `()` `[]` `{}` `<>` `""` `''` + direct `「」`, empty AND around text (`仮`), in BOTH modes!
	Pair_Case :: struct {
		label:     string,
		kana_mode: bool,
		open_key:  Key,
		close_key: Key,
	}
	pair_cases := [?]Pair_Case{
		{"rom_()",  false, Key{kind = .Char, r = '(', latin = '('},  Key{kind = .Char, r = ')', latin = ')'}},
		{"rom_[]",  false, Key{kind = .Char, r = '[', latin = '['},  Key{kind = .Char, r = ']', latin = ']'}},
		{"rom_{}",  false, Key{kind = .Char, r = '{', latin = '{'},  Key{kind = .Char, r = '}', latin = '}'}},
		{"rom_<>",  false, Key{kind = .Char, r = '<', latin = '<'},  Key{kind = .Char, r = '>', latin = '>'}},
		{"rom_dq",  false, Key{kind = .Char, r = '"', latin = '"'},  Key{kind = .Char, r = '"', latin = '"'}},
		{"rom_sq",  false, Key{kind = .Char, r = '\'', latin = '\''}, Key{kind = .Char, r = '\'', latin = '\''}},
		{"kana_()", true,  Key{kind = .Char, r = 'ょ', latin = '(', jis_kana = true},  Key{kind = .Char, r = 'を', latin = ')', jis_kana = true}},
		{"kana_[]", true,  Key{kind = .Char, r = '゛', latin = '[', jis_kana = true},  Key{kind = .Char, r = '゜', latin = ']', jis_kana = true}},
		{"kana_{}", true,  Key{kind = .Char, r = '゛', latin = '{', jis_kana = true},  Key{kind = .Char, r = '「', latin = '}', jis_kana = true}},
		{"kana_<>", true,  Key{kind = .Char, r = '、', latin = '<', jis_kana = true},  Key{kind = .Char, r = '。', latin = '>', jis_kana = true}},
		{"kana_dq", true,  Key{kind = .Char, r = '"',  latin = '"'},                   Key{kind = .Char, r = '"',  latin = '"'}},
		{"kana_sq", true,  Key{kind = .Char, r = 'け', latin = '\'', jis_kana = true}, Key{kind = .Char, r = 'け', latin = '\'', jis_kana = true}},
		{"kana_「」", true, Key{kind = .Char, r = '「', latin = '}', jis_kana = true},  Key{kind = .Char, r = '」', latin = '+', jis_kana = true}},
	}
	for pc in pair_cases {
		for around_text in ([2]bool{false, true}) {
			s, _ := session_init(&eng, live = true, model_off = true)
			defer session_destroy(&s)
			s.kana_mode = pc.kana_mode
			_, _ = session_key(&s, pc.open_key)
			if around_text {
				if pc.kana_mode {
					_, _ = session_key(&s, Key{kind = .Char, r = 'か', latin = 't', jis_kana = true})
					_, _ = session_key(&s, Key{kind = .Char, r = 'り', latin = 'l', jis_kana = true})
				} else {
					for ch in "kari" {
						_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
					}
				}
			}
			_, _ = session_key(&s, pc.close_key)
			_, _ = session_key(&s, Key{kind = .Space})
			cands, _ := session_seg_candidates(&s)
			check_no_dups(t, cands, pc.label)
			mid := "仮" if around_text else ""
			for ent in BRACKET_TABLE {
				if !ent.jp_kind do continue
				want, _ := strings.concatenate({ent.open, mid, ent.close}, context.allocator)
				defer delete(want)
				testing.expect(t, has_cand(cands, want), pc.label)
			}
		}
	}
}

// Regression test (TASK.md D.8 / REVIEW.md High #2): against the real Mozc dictionary,
// `とじかっこ` is NOT a single dictionary entry and Viterbi splits it into two segments
// (`とじ` -> `閉じ` + `かっこ` -> `括弧`). Verify both nothing-open (dictionary word stays
// first, all 12 Japanese closing brackets offered with `whole_comp = true`, choosing one
// replaces the entire `とじかっこ`) and open-bracket (`【` -> `】` at index 0 with
// `whole_comp = true` and `First_Whole`, previewed as `】`, Enter commits `】`; `（` -> `）`
// ahead of `)`; nested `（` + `「` -> `」` then `）`), in both Romaji and Kana modes.
@(test)
test_section_d8_multisegment_tojikakko :: proc(t: ^testing.T) {
	// Intentionally omit `"とじかっこ"` so Viterbi splits it into `"とじ"` + `"かっこ"`,
	// matching the real Mozc dictionary (`konbu.dict`).
	entries := [?]Sess_Mock_Entry{
		{"とじ",   "閉じ", 3, 3, 1200},
		{"とじ",   "綴じ", 3, 3, 1800},
		{"かっこ", "括弧", 3, 3, 1200},
		{"かっこ", "格好", 3, 3, 1800},
	}
	romaji := [?]Sess_Mock_Romaji{
		{"to", "と", ""},
		{"ji", "じ", ""},
		{"ka", "か", ""},
		{"ko", "こ", ""},
		{"kk", "っ", "k"},
	}
	mock := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&mock)

	eng, err := init(mock.view)
	if !testing.expect_value(t, err, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	type_tojikakko :: proc(s: ^Session, kana_mode: bool) {
		if kana_mode {
			// JIS Kana keys for `と`, `し`+`゛` (`じ`), `か`, `っ`, `こ`
			keys := [?]Key{
				{kind = .Char, r = 'と', latin = 's', jis_kana = true},
				{kind = .Char, r = 'し', latin = 'd', jis_kana = true},
				{kind = .Char, r = '゛', latin = '@', jis_kana = true},
				{kind = .Char, r = 'か', latin = 't', jis_kana = true},
				{kind = .Char, r = 'っ', latin = 'Z', jis_kana = true},
				{kind = .Char, r = 'こ', latin = 'b', jis_kana = true},
			}
			for k in keys {
				_, _ = session_key(s, k)
			}
		} else {
			for ch in "tojikakko" {
				_, _ = session_key(s, Key{kind = .Char, r = ch, latin = u8(ch)})
			}
		}
	}

	find_whole :: proc(list: []Seg_Candidate, surf: string) -> int {
		for c, i in list {
			if c.surface == surf && c.whole_comp {
				return i
			}
		}
		return -1
	}

	for kana_mode in ([2]bool{false, true}) {
		// 1. Nothing open: splits into 2 segments (`閉じ` + `括弧`); Space keeps `閉じ` at index 0,
		//    offers all 12 Japanese closing brackets with `whole_comp = true`, and committing one
		//    replaces the entire `とじかっこ`.
		{
			s, _ := session_init(&eng, live = true, model_off = true)
			defer session_destroy(&s)
			s.kana_mode = kana_mode
			type_tojikakko(&s, kana_mode)
			testing.expect_value(t, len(s.display_segs), 2)
			testing.expect_value(t, s.display_segs[0].reading, "とじ")
			testing.expect_value(t, s.display_segs[1].reading, "かっこ")

			_, _ = session_key(&s, Key{kind = .Space})
			cands, _ := session_seg_candidates(&s)
			testing.expect(t, len(cands) > 12)
			testing.expect_value(t, cands[0].surface, "閉じ")
			// No duplicates within the same replacement scope.
			for i in 0 ..< len(cands) {
				for j in i + 1 ..< len(cands) {
					if cands[i].whole_comp == cands[j].whole_comp {
						testing.expect(t, cands[i].surface != cands[j].surface)
					}
				}
			}
			for ent in BRACKET_TABLE {
				if !ent.jp_kind do continue
				testing.expect(t, find_whole(cands, ent.close) >= 0, ent.close)
			}
			// Navigate Down to `】` and commit via Enter -> replaces whole `とじかっこ` with `】`!
			sumi_idx := find_whole(cands, "】")
			testing.expect(t, sumi_idx > 0)
			for _ in 0 ..< sumi_idx {
				_, _ = session_key(&s, Key{kind = .Down})
			}
			fin, ferr := session_key(&s, Key{kind = .Enter})
			testing.expect_value(t, ferr, Error.None)
			testing.expect_value(t, fin.inserted, "】")
			testing.expect_value(t, fin.inserted_reading, "とじかっこ")
		}

		// 2. Bracket `【` open: Space puts `】` FIRST (index 0, `whole_comp = true`, `First_Whole`),
		//    previews `】` immediately, and Enter commits `】` replacing all of `とじかっこ`.
		{
			s, _ := session_init(&eng, live = true, model_off = true)
			defer session_destroy(&s)
			s.kana_mode = kana_mode
			session_set_left_brackets(&s, bracket_stack_on_line("前【中"))
			type_tojikakko(&s, kana_mode)
			testing.expect_value(t, len(s.display_segs), 2)

			sp_out, _ := session_key(&s, Key{kind = .Space})
			cands, _ := session_seg_candidates(&s)
			testing.expect(t, len(cands) > 12)
			testing.expect_value(t, cands[0].surface, "】")
			testing.expect_value(t, cands[0].whole_comp, true)
			testing.expect_value(t, cands[0].typed_slot, Typed_Slot.First_Whole)
			testing.expect_value(t, cands[1].surface, "閉じ")
			testing.expect_value(t, sp_out.marked, "】")

			fin, ferr := session_key(&s, Key{kind = .Enter})
			testing.expect_value(t, ferr, Error.None)
			testing.expect_value(t, fin.inserted, "】")
			testing.expect_value(t, fin.inserted_reading, "とじかっこ")
		}

		// 3. Full-width `（` open: fitting `）` stays at index 0 ahead of half-width `)`.
		{
			s, _ := session_init(&eng, live = true, model_off = true)
			defer session_destroy(&s)
			s.kana_mode = kana_mode
			session_set_left_brackets(&s, bracket_stack_on_line("前（中"))
			type_tojikakko(&s, kana_mode)

			sp_out, _ := session_key(&s, Key{kind = .Space})
			cands, _ := session_seg_candidates(&s)
			testing.expect_value(t, cands[0].surface, "）")
			testing.expect_value(t, cands[0].whole_comp, true)
			testing.expect_value(t, sp_out.marked, "）")
			testing.expect(t, find_whole(cands, ")") > 0)
		}

		// 4. Nested `（` + `「` open: innermost `」` at 0, outer `）` at 1, `閉じ` at 2.
		{
			s, _ := session_init(&eng, live = true, model_off = true)
			defer session_destroy(&s)
			s.kana_mode = kana_mode
			session_set_left_brackets(&s, bracket_stack_on_line("（テスト「中"))
			type_tojikakko(&s, kana_mode)

			sp_out, _ := session_key(&s, Key{kind = .Space})
			cands, _ := session_seg_candidates(&s)
			testing.expect_value(t, cands[0].surface, "」")
			testing.expect_value(t, cands[0].whole_comp, true)
			testing.expect_value(t, cands[1].surface, "）")
			testing.expect_value(t, cands[1].whole_comp, true)
			testing.expect_value(t, cands[2].surface, "閉じ")
			testing.expect_value(t, sp_out.marked, "」")
		}
	}
}

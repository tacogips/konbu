#+test
package engine

import "base:runtime"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "konbu:core/lattice"
import "konbu:dictfile"
import "konbu:model"

// Allocator wrapper that records every live allocation size and counts frees/resizes
// whose `old_size` does not match the allocated size (`.agents/odin-safety/GUIDE.md` §4).
@(private = "file")
Test_Size_Allocator :: struct {
	backing: mem.Allocator,
	sizes:   map[rawptr]int,
	wrong:   int,
	allocs:  int,
}

@(private = "file")
test_size_allocator_init :: proc(sa: ^Test_Size_Allocator, backing: mem.Allocator) {
	sa^ = Test_Size_Allocator{
		backing = backing,
		sizes   = make(map[rawptr]int, 256, backing),
	}
}

@(private = "file")
test_size_allocator_destroy :: proc(sa: ^Test_Size_Allocator) {
	delete(sa.sizes)
	sa^ = Test_Size_Allocator{}
}

@(private = "file")
test_size_allocator :: proc(sa: ^Test_Size_Allocator) -> mem.Allocator {
	return mem.Allocator{test_size_allocator_proc, sa}
}

@(private = "file")
test_size_allocator_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	sa := (^Test_Size_Allocator)(data)
	#partial switch mode {
	case .Free, .Resize, .Resize_Non_Zeroed:
		if old != nil {
			recorded, found := sa.sizes[old]
			if !found || recorded != old_size {
				sa.wrong += 1
			}
			delete_key(&sa.sizes, old)
		}
	}
	out, err := sa.backing.procedure(sa.backing.data, mode, size, alignment, old, old_size, loc)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if err == nil && len(out) > 0 {
			sa.allocs += 1
			sa.sizes[raw_data(out)] = size
		}
	}
	return out, err
}

// Failure-injection allocator that fails allocation number `fail_at` (0-indexed).
// Compose on top of `Test_Size_Allocator` to verify both exact-size frees and zero leaks on OOM.
@(private = "file")
Test_Fail_Allocator :: struct {
	backing: mem.Allocator,
	count:   int,
	fail_at: int,
}

@(private = "file")
test_fail_allocator :: proc(fa: ^Test_Fail_Allocator) -> mem.Allocator {
	return mem.Allocator{test_fail_allocator_proc, fa}
}

@(private = "file")
test_fail_allocator_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	fa := (^Test_Fail_Allocator)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		idx := fa.count
		fa.count += 1
		if idx == fa.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
test_ineligible_composition_skips_bracket_search_allocation :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{{"きょう", "今日", 3, 3, 800}}
	romaji := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], romaji[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, mem.Allocator_Error.None) do return
	defer destroy(&eng)
	s, serr := session_init(&eng, live = true, model_off = false)
	if !testing.expect_value(t, serr, mem.Allocator_Error.None) do return
	defer session_destroy(&s)
	s.kana_mode = true
	latin := "g(4f"
	for r, i in "きょうは" do _, _ = session_key(&s, {kind = .Char, r = r, latin = latin[i / 3], jis_kana = true})
	fa := Test_Fail_Allocator{backing = context.allocator, fail_at = 0}
	set: Mixed_Candidate_Set
	defer free_mixed_candidate_set(&set)
	testing.expect_value(t, append_bracket_readings(&s, &set, test_fail_allocator(&fa)), Error.None)
	testing.expect_value(t, fa.count, 0)
	testing.expect_value(t, set.bracket_count, 0)
}

@(private = "file")
slice_lies_within :: proc(owner: string, sub: string) -> bool {
	if len(sub) == 0 {
		return true
	}
	if len(owner) == 0 || len(sub) > len(owner) {
		return false
	}
	base := uintptr(raw_data(owner))
	end := base + uintptr(len(owner))
	s_base := uintptr(raw_data(sub))
	s_end := s_base + uintptr(len(sub))
	return s_base >= base && s_end <= end
}

@(private = "file")
load_typing_tsv_keys :: proc(t: ^testing.T) -> ([dynamic]string, []u8) {
	paths := [2]string{"eval/typing.tsv", "../eval/typing.tsv"}
	data: []u8
	loaded := false
	for p in paths {
		if d, err := os.read_entire_file(p, context.allocator); err == nil {
			data = d
			loaded = true
			break
		}
	}
	if !testing.expect(t, loaded) {
		return nil, nil
	}
	keys := make([dynamic]string)
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		trimmed := strings.trim_space(line)
		if len(trimmed) == 0 || trimmed[0] == '#' {
			continue
		}
		tab := strings.index_byte(trimmed, '\t')
		if tab <= 0 {
			continue
		}
		k := trimmed[:tab]
		if len(k) > 0 {
			append(&keys, k)
		}
	}
	return keys, data
}

// Rich synthetic dictionary covering words from `eval/typing.tsv` whose converted surfaces
// are shorter than their readings (the exact condition that triggered wrong-size frees in T1).
@(private = "file")
TYPING_OWNERSHIP_ENTRIES :: [?]Mock_Entry{
	{key = "きょう", value = "今日", lid = 3, rid = 3, cost = 600},
	{key = "きょう", value = "京", lid = 3, rid = 3, cost = 1500},
	{key = "あした", value = "明日", lid = 3, rid = 3, cost = 600},
	{key = "あめ", value = "雨", lid = 3, rid = 3, cost = 600},
	{key = "てんき", value = "天気", lid = 3, rid = 3, cost = 600},
	{key = "わたし", value = "私", lid = 3, rid = 3, cost = 600},
	{key = "にほん", value = "日本", lid = 3, rid = 3, cost = 600},
	{key = "にほんじん", value = "日本人", lid = 3, rid = 3, cost = 500},
	{key = "にほんご", value = "日本語", lid = 3, rid = 3, cost = 500},
	{key = "にほんご", value = "日本悟", lid = 3, rid = 3, cost = 1800},
	{key = "べんきょう", value = "勉強", lid = 3, rid = 3, cost = 600},
	{key = "とうきょう", value = "東京", lid = 3, rid = 3, cost = 500},
	{key = "えき", value = "駅", lid = 3, rid = 3, cost = 700},
	{key = "しんかんせん", value = "新幹線", lid = 3, rid = 3, cost = 500},
	{key = "まいにち", value = "毎日", lid = 3, rid = 3, cost = 600},
	{key = "としょかん", value = "図書館", lid = 3, rid = 3, cost = 500},
	{key = "ほん", value = "本", lid = 3, rid = 3, cost = 700},
	{key = "ともだち", value = "友達", lid = 3, rid = 3, cost = 600},
	{key = "こうえん", value = "公園", lid = 3, rid = 3, cost = 600},
	{key = "がっこう", value = "学校", lid = 3, rid = 3, cost = 600},
	{key = "じゅぎょう", value = "授業", lid = 3, rid = 3, cost = 600},
	{key = "きって", value = "切手", lid = 3, rid = 3, cost = 600},
	{key = "まっちゃ", value = "抹茶", lid = 3, rid = 3, cost = 600},
	{key = "しゅっぱつ", value = "出発", lid = 3, rid = 3, cost = 600},
	{key = "じかん", value = "時間", lid = 3, rid = 3, cost = 600},
	{key = "こんや", value = "今夜", lid = 3, rid = 3, cost = 600},
	{key = "かんたん", value = "簡単", lid = 3, rid = 3, cost = 600},
	{key = "もんだい", value = "問題", lid = 3, rid = 3, cost = 600},
	{key = "ほんとう", value = "本当", lid = 3, rid = 3, cost = 600},
	{key = "かいぎ", value = "会議", lid = 3, rid = 3, cost = 600},
	{key = "せってい", value = "設定", lid = 3, rid = 3, cost = 600},
	{key = "へんかん", value = "変換", lid = 3, rid = 3, cost = 600},
	{key = "にゅうりょく", value = "入力", lid = 3, rid = 3, cost = 600},
	{key = "ほっかいどう", value = "北海道", lid = 4, rid = 4, cost = 500},
	{key = "りょこう", value = "旅行", lid = 3, rid = 3, cost = 600},
	{key = "あたらしい", value = "新しい", lid = 3, rid = 3, cost = 600},
	{key = "でんわ", value = "電話", lid = 3, rid = 3, cost = 600},
	{key = "でんしゃ", value = "電車", lid = 3, rid = 3, cost = 600},
	{key = "やさい", value = "野菜", lid = 3, rid = 3, cost = 600},
	{key = "さかな", value = "魚", lid = 3, rid = 3, cost = 600},
	{key = "かいぎしつ", value = "会議室", lid = 3, rid = 3, cost = 500},
	{key = "しごと", value = "仕事", lid = 3, rid = 3, cost = 600},
	{key = "ふじさん", value = "富士山", lid = 4, rid = 4, cost = 500},
	{key = "さくら", value = "桜", lid = 3, rid = 3, cost = 600},
	{key = "こんぶ", value = "昆布", lid = 3, rid = 3, cost = 600},
	{key = "たなか", value = "田中", lid = 4, rid = 4, cost = 500},
	{key = "さとう", value = "佐藤", lid = 4, rid = 4, cost = 500},
	{key = "やまだ", value = "山田", lid = 4, rid = 4, cost = 500},
	{key = "ぎじゅつ", value = "技術", lid = 3, rid = 3, cost = 600},
	{key = "せかい", value = "世界", lid = 3, rid = 3, cost = 600},
	{key = "じしょ", value = "辞書", lid = 3, rid = 3, cost = 600},
	{key = "ぶんしょう", value = "文章", lid = 3, rid = 3, cost = 600},
	{key = "かくてい", value = "確定", lid = 3, rid = 3, cost = 600},
	{key = "もじ", value = "文字", lid = 3, rid = 3, cost = 600},
	{key = "しゅうまつ", value = "週末", lid = 3, rid = 3, cost = 600},
	{key = "おんせん", value = "温泉", lid = 3, rid = 3, cost = 600},
	{key = "よてい", value = "予定", lid = 3, rid = 3, cost = 600},
	{key = "さいご", value = "最後", lid = 3, rid = 3, cost = 600},
	{key = "はし", value = "橋", lid = 3, rid = 3, cost = 600},
	{key = "はし", value = "箸", lid = 3, rid = 3, cost = 900},
	{key = "は", value = "は", lid = 5, rid = 5, cost = 400},
	{key = "が", value = "が", lid = 5, rid = 5, cost = 400},
	{key = "を", value = "を", lid = 5, rid = 5, cost = 400},
	{key = "に", value = "に", lid = 5, rid = 5, cost = 400},
	{key = "の", value = "の", lid = 5, rid = 5, cost = 400},
	{key = "で", value = "で", lid = 5, rid = 5, cost = 400},
	{key = "と", value = "と", lid = 5, rid = 5, cost = 400},
	{key = "へ", value = "へ", lid = 5, rid = 5, cost = 400},
	{key = "です", value = "です", lid = 5, rid = 5, cost = 400},
	{key = "ます", value = "ます", lid = 5, rid = 5, cost = 400},
	{key = "。", value = "。", lid = 5, rid = 5, cost = 300},
	{key = "、", value = "、", lid = 5, rid = 5, cost = 300},
}

// Acceptance 1: With a size-checking allocator, all rows of `eval/typing.tsv`,
// `segment_candidates`, and every transliteration free every block with the exact size
// it was allocated with and leave zero outstanding pointers.
@(test)
test_size_allocator_typing_tsv_seg_cands_and_translit :: proc(t: ^testing.T) {
	rows, raw := load_typing_tsv_keys(t)
	defer delete(rows)
	defer delete(raw)
	if !testing.expect(t, len(rows) >= 50) {
		return
	}

	entries := TYPING_OWNERSHIP_ENTRIES
	symbols := [?]Mock_Extra{
		{key = "にほんご", items = {"🇯🇵", "※"}},
		{key = "まる", items = {"○", "●", "◎"}},
	}
	single_kanji := [?]Mock_Extra{
		{key = "あ", items = {"亜", "娃", "阿"}},
	}
	md := build_mock_dict(7, entries[:], symbols[:], single_kanji[:])
	defer mock_dict_destroy(&md)

	// 1. Replay all rows of eval/typing.tsv in live mode under Size_Allocator.
	{
		sa: Test_Size_Allocator
		test_size_allocator_init(&sa, context.allocator)
		defer test_size_allocator_destroy(&sa)
		a := test_size_allocator(&sa)

		eng, eerr := init(md.view, a)
		testing.expect_value(t, eerr, runtime.Allocator_Error.None)
		sess, serr := session_init(&eng, live = true, model_off = true, allocator = a)
		testing.expect_value(t, serr, runtime.Allocator_Error.None)

		total_keys := 0
		for keys in rows {
			session_reset(&sess)
			for r in keys {
				total_keys += 1
				st, kerr := session_key(&sess, Key{kind = .Char, r = r})
				testing.expect_value(t, kerr, Error.None)
				_ = st
				// Verify single-owner slicing on current candidates whenever populated.
				for cand in session_candidates(&sess) {
					for sg in cand.segs {
						testing.expect(t, slice_lies_within(cand.surface, sg.surface))
					}
				}
			}
			_, eerr2 := session_key(&sess, Key{kind = .Enter})
			testing.expect_value(t, eerr2, Error.None)
		}
		testing.expect(t, total_keys >= 1800)

		// Also exercise classic conversion, Choose, Resize, Undo, and clone_candidate_output under Size_Allocator.
		session_reset(&sess)
		_, _ = session_set_live(&sess, false)
		for r in "きょうはにほんご" {
			_, kerr := session_key(&sess, Key{kind = .Char, r = r})
			testing.expect_value(t, kerr, Error.None)
		}
		_, _ = session_key(&sess, Key{kind = .Space})
		_, _ = session_key(&sess, Key{kind = .Space})
		_, _ = session_key(&sess, Key{kind = .Down})
		_, _ = session_key(&sess, Key{kind = .Enter})
		_, _ = session_key(&sess, Key{kind = .Right, mods = {.Shift}})
		_, _ = session_key(&sess, Key{kind = .Enter})
		_, _ = session_key(&sess, Key{kind = .Undo})

		// Clone a multi-segment candidate and verify its segment surfaces slice into its own surface.
		conv_res, cerr := convert(&eng, "きょうはにほんご", nil, 0, MAX_CANDIDATES, false, a)
		testing.expect_value(t, cerr, Error.None)
		if len(conv_res.candidates) > 0 {
			cloned, clerr := clone_candidate_output(conv_res.candidates[0], a)
			testing.expect_value(t, clerr, runtime.Allocator_Error.None)
			testing.expect_value(t, cloned.surface, conv_res.candidates[0].surface)
			testing.expect_value(t, len(cloned.segs), len(conv_res.candidates[0].segs))
			for si in 0 ..< len(cloned.segs) {
				testing.expect_value(t, cloned.segs[si].surface, conv_res.candidates[0].segs[si].surface)
				testing.expect(t, slice_lies_within(cloned.surface, cloned.segs[si].surface))
			}
			free_candidate_output(&cloned, a)
		}
		free_convert_result(&conv_res, a)

		session_destroy(&sess)
		destroy(&eng)

		testing.expect_value(t, sa.wrong, 0)
		testing.expect_value(t, len(sa.sizes), 0)
		testing.expect(t, sa.allocs > 0)
	}

	// 2. segment_candidates under Size_Allocator (hiragana, single kanji, digits, ASCII, unloaded dict).
	{
		sa: Test_Size_Allocator
		test_size_allocator_init(&sa, context.allocator)
		defer test_size_allocator_destroy(&sa)
		a := test_size_allocator(&sa)

		eng, eerr := init(md.view, a)
		testing.expect_value(t, eerr, runtime.Allocator_Error.None)

		seg_inputs := [?]string{"にほんご", "まる", "あ", "123", "0", "2026", "Abc", "ＡＢＣ", "きょうは"}
		for inp in seg_inputs {
			sc, serr := segment_candidates(&eng, inp, a)
			testing.expect_value(t, serr, Error.None)
			testing.expect(t, len(sc) > 0)
			free_seg_candidates(sc, a)
		}
		destroy(&eng)

		// Unloaded dictionary fallback path for both convert and segment_candidates.
		eng_empty, uerr := init(dictfile.View{}, a)
		testing.expect_value(t, uerr, runtime.Allocator_Error.None)
		fb_res, ferr := convert(&eng_empty, "にほんご", nil, 0, MAX_CANDIDATES, false, a)
		testing.expect_value(t, ferr, Error.None)
		testing.expect(t, fb_res.reading_fallback)
		if len(fb_res.candidates) == 1 && len(fb_res.candidates[0].segs) == 1 {
			testing.expect(t, slice_lies_within(fb_res.candidates[0].surface, fb_res.candidates[0].segs[0].surface))
		}
		free_convert_result(&fb_res, a)

		fb_sc, fserr := segment_candidates(&eng_empty, "にほんご", a)
		testing.expect_value(t, fserr, Error.None)
		free_seg_candidates(fb_sc, a)
		destroy(&eng_empty)

		testing.expect_value(t, sa.wrong, 0)
		testing.expect_value(t, len(sa.sizes), 0)
		testing.expect(t, sa.allocs > 0)
	}

	// 3. All transliteration functions under Size_Allocator.
	{
		sa: Test_Size_Allocator
		test_size_allocator_init(&sa, context.allocator)
		defer test_size_allocator_destroy(&sa)
		a := test_size_allocator(&sa)

		translit_inputs := [?]string{
			"",
			"にほんご",
			"きょうー",
			"カタカナ",
			"がぎぐげごぱぴぷぺぽ。、「」・ー",
			"Abc 123!~",
			"Ａｂｃ　１２３！",
			"0",
			"0000",
			"2026",
			"1024",
			"1234567890123456",
			"１２３",
		}
		for s in translit_inputs {
			if out, err := to_fullwidth_katakana(s, a); err == .None {
				if out != "" do delete(out, a)
			} else {
				testing.fail(t)
			}
			if out, err := to_hiragana(s, a); err == .None {
				if out != "" do delete(out, a)
			} else {
				testing.fail(t)
			}
			if out, err := to_fullwidth_ascii(s, a); err == .None {
				if out != "" do delete(out, a)
			} else {
				testing.fail(t)
			}
			if out, err := to_halfwidth_ascii(s, a); err == .None {
				if out != "" do delete(out, a)
			} else {
				testing.fail(t)
			}
			if out, err := to_halfwidth_katakana(s, a); err == .None {
				if out != "" do delete(out, a)
			} else {
				testing.fail(t)
			}
			if out, ok, err := digits_to_kanji_positional(s, a); err == .None {
				if ok && out != "" do delete(out, a)
			} else {
				testing.fail(t)
			}
			if out, ok, err := digits_to_kanji_numeral(s, a); err == .None {
				if ok && out != "" do delete(out, a)
			} else {
				testing.fail(t)
			}
		}

		testing.expect_value(t, sa.wrong, 0)
		testing.expect_value(t, len(sa.sizes), 0)
		testing.expect(t, sa.allocs > 0)
	}
}

// T1 unit tests for `segment_surface_span` byte-offset calculations and defensive bounds checks.
@(test)
test_segment_surface_span_offsets_and_bounds :: proc(t: ^testing.T) {
	// Nodes:
	// 0: "今日" (6 bytes)  [0, 6)
	// 1: "は"   (3 bytes)  [6, 9)
	// 2: "2026" (4 bytes)  [9, 13)
	// 3: "𠀋"   (4 bytes)  [13, 17)
	// 4: ""     (0 bytes)  [17, 17)
	surf_offsets := [?]u32{0, 6, 9, 13, 17, 17}
	full := "今日は2026𠀋"
	path := [?]u32{0, 1, 2, 3, 4}

	// Segment 0 covers nodes [0, 2) = "今日は" (9 bytes).
	s0, p1, ok0 := segment_surface_span(full, path[:], surf_offsets[:], 0, 2, 0)
	testing.expect(t, ok0)
	testing.expect_value(t, s0, "今日は")
	testing.expect_value(t, p1, 9)
	testing.expect(t, slice_lies_within(full, s0))

	// Segment 1 covers nodes [2, 4) = "2026𠀋" (8 bytes).
	s1, p2, ok1 := segment_surface_span(full, path[:], surf_offsets[:], 2, 4, p1)
	testing.expect(t, ok1)
	testing.expect_value(t, s1, "2026𠀋")
	testing.expect_value(t, p2, len(full))
	testing.expect(t, slice_lies_within(full, s1))

	// Segment 2 covers zero-length node [4, 5) = "" (0 bytes).
	s2, p3, ok2 := segment_surface_span(full, path[:], surf_offsets[:], 4, 5, p2)
	testing.expect(t, ok2)
	testing.expect_value(t, s2, "")
	testing.expect_value(t, p3, len(full))

	// Error cases: negative surf_pos, surf_pos past end, inverted node range, node_end > len(path),
	// out-of-bounds node id, inverted surf_offsets, and length exceeding full_surface.
	_, _, bad1 := segment_surface_span(full, path[:], surf_offsets[:], 0, 1, -1)
	testing.expect(t, !bad1)
	_, _, bad2 := segment_surface_span(full, path[:], surf_offsets[:], 0, 1, len(full) + 1)
	testing.expect(t, !bad2)
	_, _, bad3 := segment_surface_span(full, path[:], surf_offsets[:], 3, 2, 0)
	testing.expect(t, !bad3)
	_, _, bad4 := segment_surface_span(full, path[:], surf_offsets[:], 0, 6, 0)
	testing.expect(t, !bad4)

	bad_path := [?]u32{99}
	_, _, bad5 := segment_surface_span(full, bad_path[:], surf_offsets[:], 0, 1, 0)
	testing.expect(t, !bad5)

	inv_offs := [?]u32{10, 4}
	one_path := [?]u32{0}
	_, _, bad6 := segment_surface_span(full, one_path[:], inv_offs[:], 0, 1, 0)
	testing.expect(t, !bad6)

	short_full := "今" // 3 bytes, node 0 wants 6 bytes
	_, _, bad7 := segment_surface_span(short_full, path[:], surf_offsets[:], 0, 1, 0)
	testing.expect(t, !bad7)
}

// Acceptance 1: A failed allocation at EVERY step leaks nothing and never frees with a wrong size.
@(test)
test_failed_allocation_at_every_step_leaks_nothing :: proc(t: ^testing.T) {
	entries := TYPING_OWNERSHIP_ENTRIES
	symbols := [?]Mock_Extra{
		{key = "にほんご", items = {"※", "○"}},
	}
	single_kanji := [?]Mock_Extra{
		{key = "にほんご", items = {"日", "本"}},
	}
	md := build_mock_dict(7, entries[:], symbols[:], single_kanji[:])
	defer mock_dict_destroy(&md)

	// 1. engine.init failure at every allocation step.
	{
		succeeded := false
		for fail_at in 0 ..< 32 {
			sa: Test_Size_Allocator
			test_size_allocator_init(&sa, context.allocator)
			fa := Test_Fail_Allocator{backing = test_size_allocator(&sa), fail_at = fail_at}
			a := test_fail_allocator(&fa)

			eng, err := init(md.view, a)
			if err == .None {
				destroy(&eng)
				succeeded = true
			}
			testing.expect_value(t, sa.wrong, 0)
			testing.expect_value(t, len(sa.sizes), 0)
			test_size_allocator_destroy(&sa)
			if succeeded do break
		}
		testing.expect(t, succeeded)
	}

	eng, eerr := init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 2. convert (round 1) failure at every allocation step (multi-segment reading).
	{
		succeeded := false
		for fail_at in 0 ..< 256 {
			reset(&eng)
			sa: Test_Size_Allocator
			test_size_allocator_init(&sa, context.allocator)
			fa := Test_Fail_Allocator{backing = test_size_allocator(&sa), fail_at = fail_at}
			a := test_fail_allocator(&fa)

			res, err := convert(&eng, "きょうはにほんご", nil, 0, MAX_CANDIDATES, false, a)
			if err == .None {
				free_convert_result(&res, a)
				succeeded = true
			} else {
				testing.expect_value(t, err, Error.Out_Of_Memory)
				testing.expect(t, res.candidates == nil)
			}
			testing.expect_value(t, sa.wrong, 0)
			testing.expect_value(t, len(sa.sizes), 0)
			test_size_allocator_destroy(&sa)
			if succeeded do break
		}
		testing.expect(t, succeeded)
	}

	// 3. convert reading-fallback (unloaded dict) failure at every allocation step.
	{
		eng_empty, _ := init(dictfile.View{})
		defer destroy(&eng_empty)

		succeeded := false
		for fail_at in 0 ..< 32 {
			sa: Test_Size_Allocator
			test_size_allocator_init(&sa, context.allocator)
			fa := Test_Fail_Allocator{backing = test_size_allocator(&sa), fail_at = fail_at}
			a := test_fail_allocator(&fa)

			res, err := convert(&eng_empty, "にほんご", nil, 0, MAX_CANDIDATES, false, a)
			if err == .None {
				free_convert_result(&res, a)
				succeeded = true
			} else {
				testing.expect_value(t, err, Error.Out_Of_Memory)
			}
			testing.expect_value(t, sa.wrong, 0)
			testing.expect_value(t, len(sa.sizes), 0)
			test_size_allocator_destroy(&sa)
			if succeeded do break
		}
		testing.expect(t, succeeded)
	}

	// 4. convert_with_prefix (round 2) failure at every allocation step.
	{
		succeeded := false
		for fail_at in 0 ..< 128 {
			reset(&eng)
			base, berr := convert(&eng, "きょうははし", nil, 0, 1, false)
			testing.expect_value(t, berr, Error.None)
			defer free_convert_result(&base)

			sa: Test_Size_Allocator
			test_size_allocator_init(&sa, context.allocator)
			fa := Test_Fail_Allocator{backing = test_size_allocator(&sa), fail_at = fail_at}
			a := test_fail_allocator(&fa)

			extra_res, err := convert_with_prefix(&eng, "今日は箸", 4, SECOND_ROUND_MAX_POPS, nil, a)
			if err == .None {
				free_prefix_result(&extra_res, a)
				succeeded = true
			} else {
				testing.expect_value(t, err, Error.Out_Of_Memory)
				testing.expect(t, extra_res.candidates == nil)
			}
			testing.expect_value(t, sa.wrong, 0)
			testing.expect_value(t, len(sa.sizes), 0)
			test_size_allocator_destroy(&sa)
			if succeeded do break
		}
		testing.expect(t, succeeded)
	}

	// 5. clone_candidate_output failure at every allocation step.
	{
		reset(&eng)
		base, berr := convert(&eng, "きょうはにほんご", nil, 0, 1, false)
		testing.expect_value(t, berr, Error.None)
		defer free_convert_result(&base)

		succeeded := false
		for fail_at in 0 ..< 32 {
			sa: Test_Size_Allocator
			test_size_allocator_init(&sa, context.allocator)
			fa := Test_Fail_Allocator{backing = test_size_allocator(&sa), fail_at = fail_at}
			a := test_fail_allocator(&fa)

			cl, err := clone_candidate_output(base.candidates[0], a)
			if err == .None {
				free_candidate_output(&cl, a)
				succeeded = true
			} else {
				testing.expect_value(t, err, runtime.Allocator_Error.Out_Of_Memory)
			}
			testing.expect_value(t, sa.wrong, 0)
			testing.expect_value(t, len(sa.sizes), 0)
			test_size_allocator_destroy(&sa)
			if succeeded do break
		}
		testing.expect(t, succeeded)
	}

	// 6. segment_candidates failure at every allocation step (both hiragana & digits).
	for seg_inp in ([2]string{"にほんご", "123"}) {
		succeeded := false
		for fail_at in 0 ..< 256 {
			sa: Test_Size_Allocator
			test_size_allocator_init(&sa, context.allocator)
			fa := Test_Fail_Allocator{backing = test_size_allocator(&sa), fail_at = fail_at}
			a := test_fail_allocator(&fa)

			sc, err := segment_candidates(&eng, seg_inp, a)
			if err == .None {
				free_seg_candidates(sc, a)
				succeeded = true
			} else {
				testing.expect_value(t, err, Error.Out_Of_Memory)
				testing.expect(t, sc == nil)
			}
			testing.expect_value(t, sa.wrong, 0)
			testing.expect_value(t, len(sa.sizes), 0)
			test_size_allocator_destroy(&sa)
			if succeeded do break
		}
		testing.expect(t, succeeded)
	}

	// 7. All 7 transliteration functions failure at allocation step 0.
	{
		sa: Test_Size_Allocator
		test_size_allocator_init(&sa, context.allocator)
		defer test_size_allocator_destroy(&sa)
		fa := Test_Fail_Allocator{backing = test_size_allocator(&sa), fail_at = 0}
		a := test_fail_allocator(&fa)

		fa.count = 0
		s1, e1 := to_fullwidth_katakana("にほんご", a)
		testing.expect_value(t, e1, runtime.Allocator_Error.Out_Of_Memory)
		testing.expect_value(t, s1, "")

		fa.count = 0
		s2, e2 := to_hiragana("ニホンゴ", a)
		testing.expect_value(t, e2, runtime.Allocator_Error.Out_Of_Memory)
		testing.expect_value(t, s2, "")

		fa.count = 0
		s3, e3 := to_fullwidth_ascii("abc", a)
		testing.expect_value(t, e3, runtime.Allocator_Error.Out_Of_Memory)
		testing.expect_value(t, s3, "")

		fa.count = 0
		s4, e4 := to_halfwidth_ascii("ＡＢＣ", a)
		testing.expect_value(t, e4, runtime.Allocator_Error.Out_Of_Memory)
		testing.expect_value(t, s4, "")

		fa.count = 0
		s5, e5 := to_halfwidth_katakana("がぎぐ", a)
		testing.expect_value(t, e5, runtime.Allocator_Error.Out_Of_Memory)
		testing.expect_value(t, s5, "")

		fa.count = 0
		s6, ok6, e6 := digits_to_kanji_positional("2026", a)
		testing.expect_value(t, e6, runtime.Allocator_Error.Out_Of_Memory)
		testing.expect(t, !ok6 && s6 == "")

		fa.count = 0
		s7, ok7, e7 := digits_to_kanji_numeral("1234", a)
		testing.expect_value(t, e7, runtime.Allocator_Error.Out_Of_Memory)
		testing.expect(t, !ok7 && s7 == "")

		fa.count = 0
		s8, ok8, e8 := digits_to_kanji_numeral("0", a)
		testing.expect_value(t, e8, runtime.Allocator_Error.Out_Of_Memory)
		testing.expect(t, !ok8 && s8 == "")

		testing.expect_value(t, sa.wrong, 0)
		testing.expect_value(t, len(sa.sizes), 0)
	}

	// 8. session_init and live typing session_key failure at every allocation step.
	{
		succeeded := false
		for fail_at in 0 ..< 2048 {
			reset(&eng)
			sa: Test_Size_Allocator
			test_size_allocator_init(&sa, context.allocator)
			fa := Test_Fail_Allocator{backing = test_size_allocator(&sa), fail_at = fail_at}
			a := test_fail_allocator(&fa)

			sess, serr := session_init(&eng, live = true, model_off = true, allocator = a)
			if serr == .None {
				all_ok := true
				for r in "kyouhanihongo" {
					_, kerr := session_key(&sess, Key{kind = .Char, r = r})
					if kerr != .None {
						testing.expect_value(t, kerr, Error.Out_Of_Memory)
						all_ok = false
						break
					}
				}
				if all_ok {
					_, sperr := session_key(&sess, Key{kind = .Space})
					if sperr != .None {
						testing.expect_value(t, sperr, Error.Out_Of_Memory)
						all_ok = false
					}
				}
				if all_ok {
					_, eerr2 := session_key(&sess, Key{kind = .Enter})
					if eerr2 != .None {
						testing.expect_value(t, eerr2, Error.Out_Of_Memory)
						all_ok = false
					}
				}
				session_destroy(&sess)
				if all_ok {
					succeeded = true
				}
			}
			testing.expect_value(t, sa.wrong, 0)
			testing.expect_value(t, len(sa.sizes), 0)
			test_size_allocator_destroy(&sa)
			if succeeded do break
		}
		testing.expect(t, succeeded)
	}

	// 9. rank_two_round (round 1 + round 2 prefix search + clone) failure at every allocation step.
	{
		R2_Fail_State :: struct {
			calls: int,
		}
		adp := model.Adapter{
			name = "r2-fail-test",
			score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
				_ = cancel
				st := (^R2_Fail_State)(h)
				st.calls += 1
				for cand, i in r.candidates {
					if strings.has_prefix(cand, "箸") {
						out[i] = model.Score{log_prob = -0.2, diverge_at = -1}
					} else {
						sc := model.Score{log_prob = -5.0, diverge_at = 0}
						w := "箸"
						copy(sc.wanted[:len(w)], transmute([]u8)w)
						sc.wanted_len = u8(len(w))
						out[i] = sc
					}
				}
				return .Done
			},
		}

		succeeded := false
		for fail_at in 0 ..< 128 {
			reset(&eng)
			base, berr := convert(&eng, "はし", nil, 0, 1, false)
			testing.expect_value(t, berr, Error.None)
			defer free_convert_result(&base)

			sa: Test_Size_Allocator
			test_size_allocator_init(&sa, context.allocator)
			fa := Test_Fail_Allocator{backing = test_size_allocator(&sa), fail_at = fail_at}
			a := test_fail_allocator(&fa)

			st := R2_Fail_State{}
			tr, rerr := rank_two_round(&eng, adp, model.Handle(&st), "", "", "はし", base.candidates, nil, default_rank_params(), 0, a)
			if rerr == .None {
				testing.expect(t, tr.round2_ran)
				testing.expect_value(t, tr.round2_path_ok_failures, u32(0))
				testing.expect(t, tr.has_chosen)
				testing.expect_value(t, tr.chosen.surface, "箸")
				free_two_round_result(&tr, a)
				succeeded = true
			} else {
				testing.expect_value(t, rerr, Error.Out_Of_Memory)
				testing.expect(t, !tr.has_chosen)
			}
			testing.expect_value(t, sa.wrong, 0)
			testing.expect_value(t, len(sa.sizes), 0)
			test_size_allocator_destroy(&sa)
			if succeeded do break
		}
		testing.expect(t, succeeded)
	}
}

// Acceptance 2 (T5): Both conversion rounds share `collect_candidates`, while preserving
// their distinct failure policies:
// - Round 1 (`convert`): on a failed `path_ok`, discard any already-collected candidates,
//   increment `path_ok_failures`, and return the reading fallback.
// - Round 2 (`convert_with_prefix`): on a failed `path_ok`, stop cleanly without a reading
//   fallback, preserving the round-1 result (and any already-validated extra candidates).
@(test)
test_collection_rounds_distinct_path_ok_failure_policies :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "は", value = "葉", lid = 3, rid = 3, cost = 500},
		{key = "は", value = "歯", lid = 3, rid = 3, cost = 900},
		{key = "し", value = "市", lid = 3, rid = 3, cost = 500},
		{key = "し", value = "詩", lid = 3, rid = 3, cost = 900},
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 600},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1000},
		{key = "はし", value = "端", lid = 3, rid = 3, cost = 1400},
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	sa: Test_Size_Allocator
	test_size_allocator_init(&sa, context.allocator)
	defer test_size_allocator_destroy(&sa)
	a := test_size_allocator(&sa)

	eng, eerr := init(md.view, a)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)

	// Case 1: Round 1 (`convert`) fails `path_ok` AFTER collecting a valid first candidate.
	// Build column 1 for "は", corrupt the second-best node at column 1 ("歯", cost 900) so its
	// `end` is invalid (99), then incrementally convert "はし".
	// Candidate 1 ("葉市", cost 1000) succeeds; candidate 2 ("橋", cost 600? Wait: "橋" is a 2-char
	// span at column 2 so let's make "葉市" cheapest or corrupt the higher-cost column-1 node so
	// at least one valid candidate is collected before the corrupted node is popped!).
	{
		reset(&eng)
		r1, err1 := convert(&eng, "は", nil, 0, 4, false, a)
		testing.expect_value(t, err1, Error.None)
		free_convert_result(&r1, a)

		// Find the column-1 node for "歯" (wcost == 900) and corrupt its `end` so `path_ok` rejects it,
		// while leaving the cheaper node "葉" (wcost == 500) valid so at least one candidate succeeds first.
		corrupted := false
		for nid := eng.end_offsets[1]; nid < eng.end_offsets[2]; nid += 1 {
			if eng.nodes[nid].wcost == 900 {
				eng.nodes[nid].end = 99
				corrupted = true
				break
			}
		}
		testing.expect(t, corrupted)

		// Incremental convert of "はし": keeps column-1 nodes (including corrupted "歯"), adds column 2.
		// Collects valid candidates first ("橋", "葉市", ...), then pops "歯市" whose path fails `path_ok`.
		// Round 1 MUST discard all collected candidates and fall back to the reading "はし".
		r2, err2 := convert(&eng, "はし", nil, 0, MAX_CANDIDATES, false, a)
		testing.expect_value(t, err2, Error.None)
		testing.expect(t, r2.used_incremental)
		testing.expect(t, r2.reading_fallback)
		testing.expect_value(t, r2.path_ok_failures, u32(1))
		testing.expect_value(t, len(r2.candidates), 1)
		testing.expect_value(t, r2.candidates[0].surface, "はし")
		testing.expect_value(t, len(r2.candidates[0].segs), 1)
		testing.expect_value(t, r2.candidates[0].segs[0].surface, "はし")
		testing.expect(t, slice_lies_within(r2.candidates[0].surface, r2.candidates[0].segs[0].surface))
		free_convert_result(&r2, a)
	}

	// Case 2: Round 2 (`convert_with_prefix`) fails `path_ok` on the first matching candidate.
	// Must return nil (NO reading fallback), and `rank_two_round` must preserve the round-1 winner.
	{
		reset(&eng)
		r1, err1 := convert(&eng, "はし", nil, 0, 1, false, a)
		testing.expect_value(t, err1, Error.None)
		testing.expect_value(t, len(r1.candidates), 1)
		r1_winner := r1.candidates[0].surface

		// Corrupt the node for "箸" (wcost == 1000, span [0,2)) so `path_ok` fails when round 2 pops it.
		corrupted := false
		for nid := eng.end_offsets[2]; nid < eng.end_offsets[3]; nid += 1 {
			if eng.nodes[nid].start == 0 && eng.nodes[nid].wcost == 1000 {
				eng.nodes[nid].end = 99
				corrupted = true
				break
			}
		}
		testing.expect(t, corrupted)

		extra_res, xerr := convert_with_prefix(&eng, "箸", 4, SECOND_ROUND_MAX_POPS, nil, a)
		testing.expect_value(t, xerr, Error.None)
		testing.expect_value(t, len(extra_res.candidates), 0)
		testing.expect(t, extra_res.candidates == nil)
		testing.expect(t, extra_res.path_ok_failed)
		testing.expect_value(t, extra_res.path_ok_failures, u32(1))

		// Also verify through `rank_two_round`: round 1 winner stays intact when round 2 fails `path_ok`.
		reset(&eng)
		r1b, err1b := convert(&eng, "はし", nil, 0, 1, false, a)
		testing.expect_value(t, err1b, Error.None)
		for nid := eng.end_offsets[2]; nid < eng.end_offsets[3]; nid += 1 {
			if eng.nodes[nid].start == 0 && eng.nodes[nid].wcost == 1000 {
				eng.nodes[nid].end = 99
				break
			}
		}

		Dummy_State :: struct {
			calls: int,
		}
		adp := model.Adapter{
			name = "path-ok-r2-test",
			score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
				_ = cancel
				st := (^Dummy_State)(h)
				st.calls += 1
				for i in 0 ..< len(r.candidates) {
					sc := model.Score{log_prob = -3.0, diverge_at = 0}
					w := "箸"
					copy(sc.wanted[:len(w)], transmute([]u8)w)
					sc.wanted_len = u8(len(w))
					out[i] = sc
				}
				return .Done
			},
		}
		ds := Dummy_State{}
		tr, trerr := rank_two_round(&eng, adp, model.Handle(&ds), "", "", "はし", r1b.candidates, nil, default_rank_params(), 0, a)
		testing.expect_value(t, trerr, Error.None)
		testing.expect(t, tr.used_model)
		testing.expect(t, tr.round2_wanted)
		testing.expect(t, tr.round2_no_cands)
		testing.expect(t, !tr.round2_ran)
		testing.expect_value(t, tr.round2_path_ok_failures, u32(1))
		testing.expect(t, tr.has_chosen)
		testing.expect_value(t, tr.chosen.surface, r1_winner)
		free_two_round_result(&tr, a)
		free_convert_result(&r1b, a)
		free_convert_result(&r1, a)
	}

	// Case 3: Round 2 (`convert_with_prefix`) fails `path_ok` AFTER collecting 1 valid extra candidate.
	// Must stop cleanly and keep the valid extra candidate (no reading fallback, no leak).
	{
		reset(&eng)
		r1, err1 := convert(&eng, "はし", nil, 0, 1, false, a)
		testing.expect_value(t, err1, Error.None)

		// Corrupt "端" (wcost == 1400) while keeping "箸" (wcost == 1000) valid; search with empty prefix
		// so "箸" is collected first and then a corrupted path fails `path_ok`.
		for nid := eng.end_offsets[2]; nid < eng.end_offsets[3]; nid += 1 {
			if eng.nodes[nid].start == 0 && eng.nodes[nid].wcost == 1400 {
				eng.nodes[nid].end = 99
				break
			}
		}

		extra_res, xerr := convert_with_prefix(&eng, "", 8, SECOND_ROUND_MAX_POPS, nil, a)
		testing.expect_value(t, xerr, Error.None)
		testing.expect(t, extra_res.path_ok_failed)
		testing.expect_value(t, extra_res.path_ok_failures, u32(1))
		testing.expect(t, len(extra_res.candidates) >= 1)
		for &c in extra_res.candidates {
			// Every returned extra candidate must be a real converted surface, not a fallback error.
			testing.expect(t, c.cost < lattice.INF_COST)
		}
		free_prefix_result(&extra_res, a)
		free_convert_result(&r1, a)
	}

	// Case 4: `collect_candidates` dynamic-buffer fallback when `max_cands > lattice.MAX_SEEN`.
	{
		reset(&eng)
		r1, err1 := convert(&eng, "はし", nil, 0, 1, false, a)
		testing.expect_value(t, err1, Error.None)
		extra_res, xerr := convert_with_prefix(&eng, "", lattice.MAX_SEEN + 4, SECOND_ROUND_MAX_POPS, nil, a)
		testing.expect_value(t, xerr, Error.None)
		testing.expect(t, len(extra_res.candidates) >= 1)
		free_prefix_result(&extra_res, a)
		free_convert_result(&r1, a)
	}

	destroy(&eng)
	testing.expect_value(t, sa.wrong, 0)
	testing.expect_value(t, len(sa.sizes), 0)
}

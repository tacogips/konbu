#+test
package engine

import "base:runtime"
import "core:strings"
import "core:testing"

@(private = "file")
Fake_Spell_State :: struct {
	known:       []string,
	guess_keys:  []string,
	guess_vals:  [][]string,
	fail_all:    bool,
	check_calls: int,
	guess_calls: int,
}

@(private = "file")
fake_spell_check :: proc(ctx: rawptr, word: string) -> (known: bool, ok: bool) {
	st := (^Fake_Spell_State)(ctx)
	st.check_calls += 1
	if st.fail_all {
		return false, false
	}
	for k in st.known {
		if k == word {
			return true, true
		}
	}
	return false, true
}

@(private = "file")
fake_spell_guesses :: proc(ctx: rawptr, word: string, out_bufs: [][]u8, out_lens: []int) -> (count: int, ok: bool) {
	st := (^Fake_Spell_State)(ctx)
	st.guess_calls += 1
	if st.fail_all {
		return 0, false
	}
	for k, i in st.guess_keys {
		if strings.equal_fold(k, word) {
			vals := st.guess_vals[i]
			n := min(len(vals), min(len(out_bufs), len(out_lens)))
			for j in 0 ..< n {
				l := copy(out_bufs[j], transmute([]u8)vals[j])
				out_lens[j] = l
			}
			return n, true
		}
	}
	return 0, true
}

@(test)
test_english_split_rules_ordering_and_bounds :: proc(t: ^testing.T) {
	known := [?]string{
		"machine", "learning", "this", "is", "pen", "am", "here",
		"github", "actions", "git", "commit", "screenshot", "laptop",
		"java", "script", "javascript", "open", "source", "hello", "world",
	}
	g_ml := [?]string{"machine learning", "machine-learning"}
	g_js := [?]string{"JavaScript", "java script"}
	g_bad := [?]string{"machine earning", "x machine learning"} // wrong letters -> must be rejected!
	g_keys := [?]string{"machinelearning", "javascript", "badguess"}
	g_vals := [?][]string{g_ml[:], g_js[:], g_bad[:]}

	st := Fake_Spell_State{
		known      = known[:],
		guess_keys = g_keys[:],
		guess_vals = g_vals[:],
	}
	sc := Spell_Checker{
		ctx             = &st,
		check_word      = fake_spell_check,
		guesses         = fake_spell_guesses,
		max_check_calls = 64,
	}

	// 1. Joined unknown 2-word term: split leads, hyphenated follows, exact case preserved.
	r_ml := split_english_word("machinelearning", &sc)
	testing.expect(t, r_ml.checker_ok)
	testing.expect(t, !r_ml.joined_is_known)
	testing.expect_value(t, r_ml.count, 2)
	testing.expect_value(t, english_split_cand(&r_ml, 0), "machine learning")
	testing.expect_value(t, english_split_cand(&r_ml, 1), "machine-learning")

	// 2. CamelCase preserves exact typed letters and case.
	r_ML := split_english_word("MachineLearning", &sc)
	testing.expect(t, !r_ML.joined_is_known)
	testing.expect_value(t, english_split_cand(&r_ML, 0), "Machine Learning")
	testing.expect_value(t, english_split_cand(&r_ML, 1), "Machine-Learning")

	// 3. 3+ word DP split when guesses return nothing: fewest words, allows `a` and `I`/`i`.
	r_pen := split_english_word("thisisapen", &sc)
	testing.expect(t, !r_pen.joined_is_known)
	testing.expect(t, r_pen.count >= 1)
	testing.expect_value(t, english_split_cand(&r_pen, 0), "this is a pen")

	r_iam := split_english_word("IAmHere", &sc)
	testing.expect(t, !r_iam.joined_is_known)
	testing.expect_value(t, english_split_cand(&r_iam, 0), "I Am Here")

	r_gha := split_english_word("githubactions", &sc)
	testing.expect(t, !r_gha.joined_is_known)
	testing.expect_value(t, english_split_cand(&r_gha, 0), "github actions")

	r_gc := split_english_word("gitcommit", &sc)
	testing.expect(t, !r_gc.joined_is_known)
	testing.expect_value(t, english_split_cand(&r_gc, 0), "git commit")

	// 4. Known single words (`javascript`, `screenshot`, `laptop`) keep joined_is_known = true!
	r_js := split_english_word("javascript", &sc)
	testing.expect(t, r_js.joined_is_known)
	testing.expect_value(t, english_split_cand(&r_js, 0), "java script")

	r_sc := split_english_word("screenshot", &sc)
	testing.expect(t, r_sc.joined_is_known)

	r_lp := split_english_word("laptop", &sc)
	testing.expect(t, r_lp.joined_is_known)

	// 5. Product names / unsplittable identifiers (`konbu`, `iPhone`) stay untouched!
	r_kb := split_english_word("konbu", &sc)
	testing.expect_value(t, r_kb.count, 0)

	r_ip := split_english_word("iPhone", &sc)
	testing.expect_value(t, r_ip.count, 0)

	// 6. Guesses altering letters are strictly rejected.
	r_bad := split_english_word("badguess", &sc)
	testing.expect_value(t, r_bad.count, 0)

	// 7. Length > 40 letters is rejected without calling the spell checker.
	before_calls := st.check_calls + st.guess_calls
	long_w := strings.repeat("a", 41)
	defer delete(long_w)
	r_long := split_english_word(long_w, &sc)
	testing.expect_value(t, r_long.count, 0)
	testing.expect_value(t, st.check_calls + st.guess_calls, before_calls)

	// 8. Spell checker failure degrades cleanly with 0 splits and checker_ok = false.
	st.fail_all = true
	r_fail := split_english_word("machinelearning", &sc)
	testing.expect(t, !r_fail.checker_ok)
	testing.expect_value(t, r_fail.count, 0)
}

@(test)
test_session_english_split_whole_and_late_no_focus_move :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"この", "この", 3, 3, 1200},
		{"の", "の", 5, 5, 700},
		{"まち", "町", 3, 3, 1800},
	}
	rom := [?]Sess_Mock_Romaji{
		{"ko", "こ", ""}, {"no", "の", ""}, {"ma", "ま", ""}, {"chi", "ち", ""},
		{"ne", "ね", ""}, {"e", "え", ""}, {"a", "あ", ""}, {"ni", "に", ""},
		{"mo", "も", ""}, {"de", "で", ""}, {"i", "い", ""}, {"u", "う", ""}, {"o", "お", ""},
	}
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	known := [?]string{"machine", "learning", "java", "script", "javascript"}
	st := Fake_Spell_State{known = known[:]}
	sc := Spell_Checker{ctx = &st, check_word = fake_spell_check, guesses = fake_spell_guesses}

	// 1. Whole composition `machinelearning` + Space -> `machine learning`, `machinelearning`, `machine-learning`.
	{
		s, serr := session_init(&eng, live = true, model_off = true)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.space_after_english = true

		for ch in string("machinelearning") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		_, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)

		r := split_english_word("machinelearning", &sc)
		ch, pch := session_apply_english_splits(&s, &r, allow_reorder = true)
		testing.expect(t, ch && pch)

		cands, focused := session_seg_candidates(&s)
		testing.expect_value(t, focused, 0)
		testing.expect(t, len(cands) >= 3)
		testing.expect_value(t, cands[0].surface, "machine learning")
		testing.expect_value(t, cands[1].surface, "machinelearning")
		testing.expect_value(t, cands[2].surface, "machine-learning")

		// Choosing it with Return commits with `space_after_english` behind the last word!
		out_ret, rerr := session_key(&s, Key{kind = .Enter})
		testing.expect_value(t, rerr, Error.None)
		testing.expect_value(t, out_ret.inserted, "machine learning ")
		testing.expect(t, out_ret.auto_space)
	}

	// 2. Known single word `javascript` stays FIRST; split follows.
	{
		s, serr := session_init(&eng, live = true, model_off = true)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		for ch in string("javascript") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		_, _ = session_key(&s, Key{kind = .Space})
		r := split_english_word("javascript", &sc)
		testing.expect(t, r.joined_is_known)
		_, _ = session_apply_english_splits(&s, &r, allow_reorder = true)
		cands, _ := session_seg_candidates(&s)
		js_idx, split_idx := -1, -1
		for c, i in cands {
			if c.surface == "javascript" && js_idx < 0 { js_idx = i }
			if c.surface == "java script" && split_idx < 0 { split_idx = i }
		}
		testing.expect(t, js_idx >= 0 && split_idx > js_idx)
	}

	// 3. Late arrival (`allow_reorder = false`) adds splits WITHOUT moving focused row!
	{
		s, serr := session_init(&eng, live = true, model_off = true)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		for ch in string("machinelearning") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		_, _ = session_key(&s, Key{kind = .Space})
		cands_before, foc_before := session_seg_candidates(&s)
		surf_before := strings.clone(cands_before[foc_before].surface)
		defer delete(surf_before)

		r := split_english_word("machinelearning", &sc)
		ch, pch := session_apply_english_splits(&s, &r, allow_reorder = false)
		testing.expect(t, ch && !pch)
		cands_after, foc_after := session_seg_candidates(&s)
		testing.expect_value(t, foc_after, foc_before)
		testing.expect_value(t, cands_after[foc_after].surface, surf_before)
		found_split := false
		for c in cands_after {
			if c.surface == "machine learning" { found_split = true }
		}
		testing.expect(t, found_split)
	}
}

@(test)
test_english_split_titlecase_product_names_and_mixed_spans_both_modes :: proc(t: ^testing.T) {
	// 1. TitleCase unknown product names stay first as typed ("if unsure, as typed first"),
	//    even when the spell checker suggests a 2-word split (Cloudflare, Homebrew, Raycast, Tailscale).
	known := [?]string{"cloud", "flare", "home", "brew", "ray", "cast", "tail", "scale", "machine", "learning", "model"}
	g_cf := [?]string{"Cloud flare", "Cloud-flare"}
	g_hb := [?]string{"Home brew", "Home-brew"}
	g_rc := [?]string{"Ray cast", "Ray-cast"}
	g_ts := [?]string{"Tail scale", "Tail-scale"}
	g_ml := [?]string{"machine learning", "machine-learning"}
	g_keys := [?]string{"Cloudflare", "Homebrew", "Raycast", "Tailscale", "machinelearning"}
	g_vals := [?][]string{g_cf[:], g_hb[:], g_rc[:], g_ts[:], g_ml[:]}
	st := Fake_Spell_State{known = known[:], guess_keys = g_keys[:], guess_vals = g_vals[:]}
	sc := Spell_Checker{ctx = &st, check_word = fake_spell_check, guesses = fake_spell_guesses}

	for name in ([?]string{"Cloudflare", "Homebrew", "Raycast", "Tailscale"}) {
		r := split_english_word(name, &sc)
		testing.expect(t, r.checker_ok)
		testing.expectf(t, r.joined_is_known, "TitleCase product name %q must stay first as typed", name)
		testing.expect(t, r.count >= 1)
	}

	// 2. Mixed English span inside Japanese (`このmachinelearningのmodel`) in BOTH Romaji and Kana modes
	//    when the decided English segment's seg_cands[0] has kind=.Homophone, typed_slot=.None, span=0..0.
	entries := [?]Sess_Mock_Entry{
		{"この", "この", 3, 3, 1100},
		{"の", "の", 5, 5, 700},
		{"まち", "町", 3, 3, 1800},
		{"もでる", "モデル", 3, 3, 1600},
	}
	rom := [?]Sess_Mock_Romaji{
		{"ko", "こ", ""}, {"no", "の", ""}, {"ma", "ま", ""}, {"chi", "ち", ""},
		{"ne", "ね", ""}, {"e", "え", ""}, {"a", "あ", ""}, {"ni", "に", ""},
		{"mo", "も", ""}, {"de", "で", ""}, {"ru", "る", ""}, {"i", "い", ""}, {"u", "う", ""}, {"o", "お", ""},
	}
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	for kana_mode in ([2]bool{false, true}) {
		s, serr := session_init(&eng, live = true, model_off = true)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = kana_mode

		if !kana_mode {
			for ch in string("konomachinelearningnomoderu") {
				_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
			}
		} else {
			_, _ = session_key(&s, Key{kind = .Char, r = 'こ', latin = 'b', jis_kana = true})
			_, _ = session_key(&s, Key{kind = .Char, r = 'の', latin = 'k', jis_kana = true})
			for ch in string("machinelearning") {
				_, _ = session_key(&s, Key{kind = .Char, r = 'あ', latin = u8(ch), jis_kana = true})
			}
			_, _ = session_key(&s, Key{kind = .Char, r = 'の', latin = 'k', jis_kana = true})
			for ch in string("model") {
				_, _ = session_key(&s, Key{kind = .Char, r = 'い', latin = u8(ch), jis_kana = true})
			}
		}

		// Press Space to enter Choose mode, then set the decided mixed segments
		// `この | machinelearning | の | model` on `display_segs` (as genmai-90M does)
		// and press Right to focus segment 1 (`machinelearning`), whose `seg_cands[0]`
		// is created with `kind = .Homophone`, `typed_slot = .None`, `span = 0..0`.
		_, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)

		for &sg in s.display_segs {
			if sg.surface != "" do delete(sg.surface, s.allocator)
			if sg.reading != "" do delete(sg.reading, s.allocator)
		}
		clear(&s.display_segs)
		n_r := s.comp.reading
		seg1_end := min(u16(10), n_r - 2)
		_, _ = append(&s.display_segs, Session_Segment{start = 0, end = 2, reading = strings.clone("この", s.allocator), surface = strings.clone("この", s.allocator)})
		_, _ = append(&s.display_segs, Session_Segment{start = 2, end = seg1_end, reading = strings.clone("まちねぇ", s.allocator), surface = strings.clone("machinelearning", s.allocator), is_typed_ascii = true})
		_, _ = append(&s.display_segs, Session_Segment{start = seg1_end, end = seg1_end + 1, reading = strings.clone("の", s.allocator), surface = strings.clone("の", s.allocator)})
		_, _ = append(&s.display_segs, Session_Segment{start = seg1_end + 1, end = n_r, reading = strings.clone("もでる", s.allocator), surface = strings.clone("model", s.allocator), is_typed_ascii = true})
		s.focused_seg = 0

		_, rerr := session_key(&s, Key{kind = .Right})
		testing.expect_value(t, rerr, Error.None)
		testing.expect_value(t, s.focused_seg, 1)

		// Verify seg_cands[0] is `"machinelearning"` with kind == .Homophone (the exact bug condition).
		cands_pre, _ := session_seg_candidates(&s)
		testing.expect(t, len(cands_pre) > 0)
		testing.expect_value(t, cands_pre[0].surface, "machinelearning")
		testing.expect_value(t, cands_pre[0].kind, Seg_Candidate_Kind.Homophone)

		bufs: [4][ENGLISH_SPLIT_MAX_LEN]u8
		lens: [4]int
		n_t := session_collect_split_targets(&s, bufs[:], lens[:])
		found_target := false
		for ti in 0 ..< n_t {
			if string(bufs[ti][:lens[ti]]) == "machinelearning" {
				found_target = true
			}
		}
		testing.expectf(t, found_target, "kana_mode=%v must collect decided mixed span 'machinelearning'", kana_mode)

		r_ml := split_english_word("machinelearning", &sc)
		ch, pch := session_apply_english_splits(&s, &r_ml, allow_reorder = true)
		testing.expectf(t, ch && pch, "kana_mode=%v must apply splits to decided mixed span", kana_mode)

		cands_post, foc_post := session_seg_candidates(&s)
		testing.expect_value(t, foc_post, 0)
		testing.expect(t, len(cands_post) >= 3)
		testing.expect_value(t, cands_post[0].surface, "machine learning")
		testing.expect_value(t, cands_post[1].surface, "machinelearning")
		testing.expect_value(t, cands_post[2].surface, "machine-learning")
		testing.expect_value(t, s.display_segs[1].surface, "machine learning")
	}
}

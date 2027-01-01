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

@(test)
test_english_split_romaji_visible_preview_reorder_known_and_late :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"この", "この", 3, 3, 1100},
		{"の", "の", 5, 5, 700},
		{"まち", "町", 3, 3, 1800},
	}
	rom := STANDARD_TEST_ROMAJI
	md := build_sess_mock_dict(entries[:], rom[:])
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	known := [?]string{
		"machine", "learning", "hello", "world", "pull", "request",
		"java", "script", "javascript", "lap", "top", "laptop",
	}
	g_ml := [?]string{"machine learning", "machine-learning"}
	g_hw := [?]string{"hello world", "hello-world"}
	g_pr := [?]string{"pull request", "pull-request"}
	g_js := [?]string{"JavaScript", "java script"}
	g_lp := [?]string{"laptop", "lap top"}
	g_keys := [?]string{"machinelearning", "helloworld", "pullrequest", "javascript", "laptop"}
	g_vals := [?][]string{g_ml[:], g_hw[:], g_pr[:], g_js[:], g_lp[:]}
	st := Fake_Spell_State{known = known[:], guess_keys = g_keys[:], guess_vals = g_vals[:]}
	sc := Spell_Checker{ctx = &st, check_word = fake_spell_check, guesses = fake_spell_guesses}

	install_visible_mixed_preview :: proc(s: ^Session, eng: ^Engine, word: string, with_decided_mixed: bool) {
		if with_decided_mixed {
			pend := int(s.kana_state.pending_len)
			seg_len := len(word) - pend
			sp := Mixed_Span{
				start             = 0,
				end               = s.comp.reading,
				surf_len          = u8(seg_len),
				lid               = eng.unknown_pos,
				rid               = eng.unknown_pos,
				has_trailing_pend = pend > 0,
			}
			copy(sp.surf_buf[:seg_len], transmute([]u8)word[:seg_len])
			s.decided_mixed = {}
			s.decided_mixed[0] = sp
			s.decided_mixed_count = 1
		}
		s.english.pair_visible = false
		s.english.visible = true
		session_set_kana_list_decision(s, s.comp.gen, true, false)
	}

	// 1. Romaji live mode with `s.english.visible == true` (after pause) and trailing pending
	//    consonant (`machinelearning`, `helloworld`, `pullrequest`): Space flushes pending while
	//    preserving `kana_list_gen`, applies splits with split at [0] focused, and a late
	//    `session_reorder_kana_letters_first` MUST NOT move the joined word back ahead of its split!
	for tc in ([?][3]string{
		{"machinelearning", "machine learning", "machine-learning"},
		{"helloworld", "hello world", "hello-world"},
		{"pullrequest", "pull request", "pull-request"},
	}) {
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)

		for ch in tc[0] {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		testing.expect_value(t, s.kana_state.pending_len, u8(1))
		install_visible_mixed_preview(&s, &eng, tc[0], with_decided_mixed = true)

		_, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)
		testing.expect_value(t, s.kana_list_gen, s.comp.gen)

		r := split_english_word(tc[0], &sc)
		ch, pch := session_apply_english_splits(&s, &r, allow_reorder = true)
		testing.expect(t, ch && pch)

		// Even if an ENGLISH_ROUND result arrives in Choose, reorder must never displace the split.
		testing.expect(t, !session_reorder_kana_letters_first(&s))

		cands, foc := session_seg_candidates(&s)
		testing.expect_value(t, foc, 0)
		testing.expect(t, len(cands) >= 3)
		testing.expect_value(t, cands[0].surface, tc[1])
		testing.expect_value(t, cands[1].surface, tc[0])
		testing.expect_value(t, cands[2].surface, tc[2])
	}

	// 2. Known words (`javascript` via MIXED_ROUND, `laptop` via ENGLISH_ROUND with decided_mixed=0)
	//    with `s.english.visible == true`: stay first and focused on Space, splits follow.
	for tc in ([?]struct {
		word:       string,
		split:      string,
		with_mixed: bool,
	}{
		{"javascript", "java script", true},
		{"laptop", "lap top", false},
	}) {
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)

		for ch in tc.word {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		testing.expect_value(t, s.kana_state.pending_len, u8(1))
		install_visible_mixed_preview(&s, &eng, tc.word, with_decided_mixed = tc.with_mixed)

		_, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)
		testing.expect_value(t, s.kana_list_gen, s.comp.gen)

		r := split_english_word(tc.word, &sc)
		testing.expect(t, r.joined_is_known)
		ch, pch := session_apply_english_splits(&s, &r, allow_reorder = true)
		testing.expect(t, ch && !pch)
		testing.expect(t, !session_reorder_kana_letters_first(&s))

		cands, foc := session_seg_candidates(&s)
		testing.expect_value(t, foc, 0)
		testing.expect(t, len(cands) >= 2)
		testing.expect_value(t, cands[0].surface, tc.word)
		testing.expect_value(t, cands[1].surface, tc.split)
	}

	// 3. Late answer (`allow_reorder = false`) with `s.english.visible == true`:
	//    does not move the focused row (`machinelearning` stays focused at 0; splits added after).
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)

		for ch in string("machinelearning") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		install_visible_mixed_preview(&s, &eng, "machinelearning", with_decided_mixed = true)
		_, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)

		cands_pre, foc_pre := session_seg_candidates(&s)
		testing.expect_value(t, foc_pre, 0)
		testing.expect_value(t, cands_pre[0].surface, "machinelearning")

		r := split_english_word("machinelearning", &sc)
		ch, pch := session_apply_english_splits(&s, &r, allow_reorder = false)
		testing.expect(t, ch && !pch)

		cands_post, foc_post := session_seg_candidates(&s)
		testing.expect_value(t, foc_post, 0)
		testing.expect_value(t, cands_post[0].surface, "machinelearning")
		testing.expect(t, len(cands_post) >= 3)
		testing.expect_value(t, cands_post[1].surface, "machine learning")
		testing.expect_value(t, cands_post[2].surface, "machine-learning")
	}

	// 4. Classic mode (`live = false`, active model): Space -> Space opens Choose, split leads,
	//    and a subsequent `session_reorder_kana_letters_first` must not move `machinelearning` back to 0.
	{
		s, serr := session_init(&eng, live = false, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)

		for ch in string("machinelearning") {
			_, _ = session_key(&s, Key{kind = .Char, r = ch, latin = u8(ch)})
		}
		testing.expect(t, !s.english.visible)
		_, _ = session_key(&s, Key{kind = .Space}) // Convert
		_, _ = session_key(&s, Key{kind = .Space}) // Choose

		r := split_english_word("machinelearning", &sc)
		ch, pch := session_apply_english_splits(&s, &r, allow_reorder = true)
		testing.expect(t, ch && pch)

		session_set_kana_list_decision(&s, s.comp.gen, true, false)
		testing.expect(t, !session_reorder_kana_letters_first(&s))

		cands, foc := session_seg_candidates(&s)
		testing.expect_value(t, foc, 0)
		testing.expect(t, len(cands) >= 3)
		testing.expect_value(t, cands[0].surface, "machine learning")
		testing.expect_value(t, cands[1].surface, "machinelearning")
		testing.expect_value(t, cands[2].surface, "machine-learning")
	}
}

@(test)
test_english_split_kana_no_cutoff_parts_complete_run_only :: proc(t: ^testing.T) {
	entries := [?]Sess_Mock_Entry{
		{"もちそくにみいりいち", "もちそくにみいりいち", 3, 3, 1200}, // `machinelea` (10 JIS kana)
		{"すみにみき", "すみにみき", 3, 3, 1200},                     // `rning` (5 JIS kana)
		{"の", "の", 5, 5, 700},
	}
	md := build_sess_mock_dict(entries[:], nil)
	defer sess_mock_destroy(&md)
	eng, eerr := init(md.view)
	if !testing.expect_value(t, eerr, runtime.Allocator_Error.None) do return
	defer destroy(&eng)

	known := [?]string{"machine", "learning", "lea", "rn", "ing"}
	g_ml := [?]string{"machine learning", "machine-learning"}
	g_mlea := [?]string{"machine lea", "machine-lea"}
	g_rn := [?]string{"rn ing", "rn-ing"}
	g_keys := [?]string{"machinelearning", "machinelea", "rning"}
	g_vals := [?][]string{g_ml[:], g_mlea[:], g_rn[:]}
	st := Fake_Spell_State{known = known[:], guess_keys = g_keys[:], guess_vals = g_vals[:]}
	sc := Spell_Checker{ctx = &st, check_word = fake_spell_check, guesses = fake_spell_guesses}

	kana_keys := [?]struct {
		r:   rune,
		lat: u8,
	}{
		{'も', 'm'}, {'ち', 'a'}, {'そ', 'c'}, {'く', 'h'}, {'に', 'i'},
		{'み', 'n'}, {'い', 'e'}, {'り', 'l'}, {'い', 'e'}, {'ち', 'a'},
		{'す', 'r'}, {'み', 'n'}, {'に', 'i'}, {'み', 'n'}, {'き', 'g'},
	}

	// 1. Kana mode `machinelearning` segmented into [0..10) (`machinelea`) + [10..15) (`rning`):
	//    Space must split ONLY the complete run `machinelearning`, never the cut-off `machinelea`
	//    or `rning`.
	{
		s, serr := session_init(&eng, live = true, model_off = true)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true

		for kk in kana_keys {
			_, _ = session_key(&s, Key{kind = .Char, r = kk.r, latin = kk.lat, jis_kana = true})
		}
		testing.expect_value(t, len(s.display_segs), 2)
		testing.expect_value(t, s.display_segs[0].start, u16(0))
		testing.expect_value(t, s.display_segs[0].end, u16(10))
		testing.expect_value(t, s.display_segs[1].start, u16(10))
		testing.expect_value(t, s.display_segs[1].end, u16(15))

		// Edit calm-pause target collection must NOT include cut-off segment spans `machinelea` / `rning`.
		edit_bufs: [4][ENGLISH_SPLIT_MAX_LEN]u8
		edit_lens: [4]int
		n_edit := session_collect_split_targets(&s, edit_bufs[:], edit_lens[:])
		testing.expect_value(t, n_edit, 1)
		testing.expect_value(t, string(edit_bufs[0][:edit_lens[0]]), "machinelearning")

		_, sperr := session_key(&s, Key{kind = .Space})
		testing.expect_value(t, sperr, Error.None)

		// Choose target collection must include ONLY `machinelearning`, NEVER `machinelea`!
		bufs: [4][ENGLISH_SPLIT_MAX_LEN]u8
		lens: [4]int
		n_t := session_collect_split_targets(&s, bufs[:], lens[:])
		found_full := false
		found_cut := false
		for ti in 0 ..< n_t {
			w := string(bufs[ti][:lens[ti]])
			if w == "machinelearning" { found_full = true }
			if w == "machinelea" || w == "rning" { found_cut = true }
		}
		testing.expect(t, found_full)
		testing.expect(t, !found_cut)

		// Complete run `machinelearning` splits and leads.
		r_full := split_english_word("machinelearning", &sc)
		ch_full, pch_full := session_apply_english_splits(&s, &r_full, allow_reorder = true)
		testing.expect(t, ch_full && pch_full)

		// Cut-off candidate `machinelea` must be refused even when applied directly.
		r_cut := split_english_word("machinelea", &sc)
		testing.expect(t, r_cut.count >= 2)
		ch_cut, pch_cut := session_apply_english_splits(&s, &r_cut, allow_reorder = true)
		testing.expect(t, !ch_cut && !pch_cut)

		cands, foc := session_seg_candidates(&s)
		testing.expect_value(t, foc, 0)
		testing.expect(t, len(cands) >= 3)
		testing.expect_value(t, cands[0].surface, "machine learning")
		testing.expect_value(t, cands[1].surface, "machinelearning")
		testing.expect_value(t, cands[2].surface, "machine-learning")
		for c in cands {
			testing.expect(t, c.surface != "machine lea")
			testing.expect(t, c.surface != "machine-lea")
		}

		// Moving Right to segment 1 (`rning`, [10..15)): cut-off `rning` must not split either.
		_, _ = session_key(&s, Key{kind = .Right})
		testing.expect_value(t, s.focused_seg, 1)
		n_t1 := session_collect_split_targets(&s, bufs[:], lens[:])
		for ti in 0 ..< n_t1 {
			testing.expect(t, string(bufs[ti][:lens[ti]]) != "rning")
		}
		r_rn := split_english_word("rning", &sc)
		ch_rn, pch_rn := session_apply_english_splits(&s, &r_rn, allow_reorder = true)
		testing.expect(t, !ch_rn && !pch_rn)
	}

	// 1b. Slow typing: a stop after `machinelea` has decided `machinelea | すみにみき`, then the whole
	//     composition is found to be English and leads. `machinelea` is a cut-off part all the same.
	{
		s, serr := session_init(&eng, live = true, model_off = false)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = true
		s.word_navigation = true
		for kk in kana_keys {
			_, _ = session_key(&s, Key{kind = .Char, r = kk.r, latin = kk.lat, jis_kana = true})
		}
		if !testing.expect_value(t, len(s.display_segs), 2) do return
		delete(s.display_segs[0].surface, s.allocator)
		s.display_segs[0].surface = strings.clone("machinelea", s.allocator)
		s.display_segs[0].is_typed_ascii = true
		session_set_kana_list_decision(&s, s.comp.gen, true)
		_, _ = session_key(&s, Key{kind = .Space})
		before, _ := session_seg_candidates(&s)
		testing.expect_value(t, before[0].surface, "machinelearning")

		r_full := split_english_word("machinelearning", &sc)
		_, _ = session_apply_english_splits(&s, &r_full, allow_reorder = true)
		r_cut := split_english_word("machinelea", &sc)
		ch_cut, pch_cut := session_apply_english_splits(&s, &r_cut, allow_reorder = true)
		testing.expect(t, !ch_cut && !pch_cut)
		cands, foc := session_seg_candidates(&s)
		testing.expect_value(t, foc, 0)
		testing.expect_value(t, cands[0].surface, "machine learning")
		for c in cands {
			testing.expect(t, c.surface != "machine lea")
			testing.expect(t, c.surface != "machine-lea")
		}
	}

	// 2. When `machinelea` IS a complete run bordered by composition start and Japanese `の`
	//    in the shown conversion (`machinelea | の`), it IS split cleanly.
	{
		s, serr := session_init(&eng, live = true, model_off = true)
		if !testing.expect_value(t, serr, runtime.Allocator_Error.None) do return
		defer session_destroy(&s)
		s.kana_mode = true

		for kk in kana_keys[:10] {
			_, _ = session_key(&s, Key{kind = .Char, r = kk.r, latin = kk.lat, jis_kana = true})
		}
		_, _ = session_key(&s, Key{kind = .Char, r = 'の', latin = 'k', jis_kana = true})
		// Show `machinelea | の` before the list opens, as the live conversion does.
		for &sg in s.display_segs {
			if sg.surface != "" do delete(sg.surface, s.allocator)
			if sg.reading != "" do delete(sg.reading, s.allocator)
		}
		clear(&s.display_segs)
		_, _ = append(&s.display_segs, Session_Segment{start = 0, end = 10, reading = strings.clone("もちそくにみいりいち", s.allocator), surface = strings.clone("machinelea", s.allocator), is_typed_ascii = true})
		_, _ = append(&s.display_segs, Session_Segment{start = 10, end = 11, reading = strings.clone("の", s.allocator), surface = strings.clone("の", s.allocator)})
		_, _ = session_key(&s, Key{kind = .Space})
		testing.expect_value(t, len(s.display_segs), 2)
		testing.expect_value(t, s.focused_seg, 0)

		r_mlea := split_english_word("machinelea", &sc)
		ch, pch := session_apply_english_splits(&s, &r_mlea, allow_reorder = true)
		testing.expect(t, ch && pch)
		cands, foc := session_seg_candidates(&s)
		testing.expect_value(t, foc, 0)
		testing.expect_value(t, cands[0].surface, "machine lea")
		testing.expect_value(t, cands[1].surface, "machinelea")
		testing.expect_value(t, cands[2].surface, "machine-lea")
	}
}

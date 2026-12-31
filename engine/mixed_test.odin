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
		case 'ま': return 'j', true
		case 'ち': return 'a', true
		case 'り': return 'l', true
		case '゛': return '[', true
		case 'へ': return '=', true
		case 'ふ': return '2', true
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

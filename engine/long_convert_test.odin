#+test
package engine

import "base:runtime"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/compose"
import "konbu:core/rank"
import "konbu:model"

@(private = "file")
build_long_mock_dict :: proc() -> Mock_Dict {
	entries := []Mock_Entry{
		{key = "きょう", value = "今日", lid = 3, rid = 3, cost = 800},
		{key = "は", value = "は", lid = 5, rid = 5, cost = 300},
		{key = "いい", value = "いい", lid = 3, rid = 3, cost = 500},
		{key = "てんき", value = "天気", lid = 3, rid = 3, cost = 900},
		{key = "です", value = "です", lid = 5, rid = 5, cost = 300},
		{key = "。", value = "。", lid = 5, rid = 5, cost = 100},
		{key = "、", value = "、", lid = 5, rid = 5, cost = 100},
		{key = "はし", value = "橋", lid = 3, rid = 3, cost = 900},
		{key = "はし", value = "箸", lid = 3, rid = 3, cost = 1100},
		{key = "を", value = "を", lid = 5, rid = 5, cost = 300},
		{key = "わたる", value = "渡る", lid = 3, rid = 3, cost = 800},
		{key = "つかう", value = "使う", lid = 3, rid = 3, cost = 800},
		{key = "きしゃ", value = "汽車", lid = 3, rid = 3, cost = 900},
		{key = "きしゃ", value = "記者", lid = 3, rid = 3, cost = 1000},
		{key = "の", value = "の", lid = 5, rid = 5, cost = 300},
		{key = "かんじ", value = "漢字", lid = 3, rid = 3, cost = 900},
		{key = "へんかん", value = "変換", lid = 3, rid = 3, cost = 900},
		{key = "に", value = "に", lid = 5, rid = 5, cost = 300},
		{key = "いく", value = "行く", lid = 3, rid = 3, cost = 800},
		{key = "ねん", value = "年", lid = 3, rid = 3, cost = 800},
	}
	return build_mock_dict(8, entries)
}

@(private = "file")
make_repeated_reading :: proc(target_runes: int, with_punct: bool) -> string {
	unit := "きょうはいいてんきです。" if with_punct else "きょうはいいてんきです"
	b: strings.Builder
	strings.builder_init(&b)
	n := 0
	for n < target_runes {
		for r in unit {
			if n >= target_runes do break
			strings.write_rune(&b, r)
			n += 1
		}
	}
	return strings.to_string(b)
}

// AC 2: Readings of 65, 129, 300, and 2,000 characters, with and without punctuation,
// convert with nothing refused, lost, or misread.
@(test)
test_g2_long_readings_65_129_300_2000_with_and_without_punct :: proc(t: ^testing.T) {
	md := build_long_mock_dict()
	defer mock_dict_destroy(&md)

	eng, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&eng)

	lengths := [?]int{65, 129, 300, 2000}
	for with_punct in ([?]bool{true, false}) {
		for target_len in lengths {
			rd := make_repeated_reading(target_len, with_punct)
			defer delete(rd)
			testing.expect_value(t, utf8.rune_count_in_string(rd), target_len)

			res, cerr := convert_and_rank(&eng, model.Adapter{}, nil, "", "", rd, MAX_CANDIDATES, default_rank_params(), 0, true)
			testing.expect_value(t, cerr, Error.None)
			defer free_convert_and_rank_result(&res)

			testing.expect(t, res.used_chunked)
			testing.expect(t, res.chunk_count >= 2)
			testing.expect_value(t, res.path_ok_failures, u32(0))
			testing.expect(t, len(res.candidates) >= 1)
			if len(res.candidates) > 0 {
				top := res.candidates[0]
				testing.expect(t, len(top.surface) > 0)
				testing.expect(t, segments_match_reading(rd, top.segs))
				testing.expect(t, verify_protected_spans(rd, top.surface))
			}
		}
	}

	// Protected ASCII run spanning across rune 64 must not be split or altered.
	prot_prefix := make_repeated_reading(58, false)
	defer delete(prot_prefix)
	prot_rd := strings.concatenate({prot_prefix, "ABC123456789きょうはいいてんきです"})
	defer delete(prot_rd)
	pres, perr := convert_and_rank(&eng, model.Adapter{}, nil, "", "", prot_rd)
	testing.expect_value(t, perr, Error.None)
	defer free_convert_and_rank_result(&pres)
	testing.expect(t, pres.used_chunked)
	testing.expect(t, len(pres.candidates) >= 1)
	if len(pres.candidates) > 0 {
		testing.expect(t, segments_match_reading(prot_rd, pres.candidates[0].segs))
		testing.expect(t, verify_protected_spans(prot_rd, pres.candidates[0].surface))
		testing.expect(t, strings.contains(pres.candidates[0].surface, "ABC123456789"))
	}
}

// AC 2: One shared time budget covers all parts of a chunked long conversion.
@(test)
test_g2_long_convert_single_shared_time_budget :: proc(t: ^testing.T) {
	md := build_long_mock_dict()
	defer mock_dict_destroy(&md)

	eng, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&eng)

	Budget_Mock :: struct {
		score_calls: int,
		sleep_ms:    int,
	}
	bm_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
		_ = cancel
		st := cast(^Budget_Mock)rawptr(h)
		st.score_calls += 1
		time.sleep(time.Duration(st.sleep_ms) * time.Millisecond)
		for i in 0 ..< len(out) {
			out[i] = model.Score{
				log_prob         = -0.5 - f32(i),
				kkc_log_prob     = -0.1 if i == 0 else -4.0,
				has_kkc_log_prob = true,
				diverge_at       = -1 if i == 0 else 0,
			}
		}
		if r.deadline._nsec != 0 && time.tick_diff(time.tick_now(), r.deadline) <= 0 {
			return .Deadline
		}
		return .Done
	}

	adp := model.Adapter{name = "budget-mock", score = bm_score}
	// 250 runes -> >= 4 chunks. Each score call sleeps 40ms; shared budget is 60ms ->
	// only 1-2 chunks may run before the shared budget expires, then remaining chunks fall back to dict.
	rd := make_repeated_reading(250, true)
	defer delete(rd)

	bm := Budget_Mock{sleep_ms = 40}
	t0 := time.tick_now()
	res, cerr := convert_and_rank(&eng, adp, model.Handle(&bm), "", "", rd, MAX_CANDIDATES, default_rank_params(), 60, false)
	elapsed_ms := time.duration_milliseconds(time.tick_since(t0))
	testing.expect_value(t, cerr, Error.None)
	defer free_convert_and_rank_result(&res)

	testing.expect(t, res.used_chunked)
	testing.expect(t, res.chunk_count >= 4)
	testing.expect(t, bm.score_calls >= 1 && bm.score_calls < res.chunk_count)
	testing.expect(t, elapsed_ms < 250.0)
	testing.expect(t, len(res.candidates) >= 1)
	if len(res.candidates) > 0 {
		testing.expect(t, segments_match_reading(rd, res.candidates[0].segs))
	}
}

// Settled chunk cache checks `next_protected` (rune 64) in both directions (Round 14 fix).
@(test)
test_g2_live_settled_chunk_cache_checks_next_protected :: proc(t: ^testing.T) {
	md := build_long_mock_dict()
	defer mock_dict_destroy(&md)

	eng_live, err1 := init(md.view)
	testing.expect_value(t, err1, runtime.Allocator_Error.None)
	defer destroy(&eng_live)

	eng_fresh, err2 := init(md.view)
	testing.expect_value(t, err2, runtime.Allocator_Error.None)
	defer destroy(&eng_fresh)

	base59 := make_repeated_reading(59, false)
	defer delete(base59)

	// 64-rune window ending in protected "1234," (59 + 5 = 64).
	rd_unprot := strings.concatenate({base59, "1234,きょうはいいてんきです"})
	defer delete(rd_unprot)
	rd_prot := strings.concatenate({base59, "1234,567きょうはいいてんきです"})
	defer delete(rd_prot)

	// 1. Live with non-protected rune 64 ('き'), then live with protected rune 64 ('5').
	r1, e1 := convert_and_rank(&eng_live, model.Adapter{}, nil, "", "", rd_unprot, MAX_CANDIDATES, default_rank_params(), 0, false, context.allocator, true)
	testing.expect_value(t, e1, Error.None)
	defer free_convert_and_rank_result(&r1)

	r2, e2 := convert_and_rank(&eng_live, model.Adapter{}, nil, "", "", rd_prot, MAX_CANDIDATES, default_rank_params(), 0, false, context.allocator, true)
	testing.expect_value(t, e2, Error.None)
	defer free_convert_and_rank_result(&r2)

	rf, ef := convert_and_rank(&eng_fresh, model.Adapter{}, nil, "", "", rd_prot, MAX_CANDIDATES, default_rank_params(), 0, false, context.allocator, true)
	testing.expect_value(t, ef, Error.None)
	defer free_convert_and_rank_result(&rf)

	testing.expect(t, len(r2.candidates) > 0 && len(rf.candidates) > 0)
	if len(r2.candidates) > 0 && len(rf.candidates) > 0 {
		testing.expect_value(t, r2.candidates[0].surface, rf.candidates[0].surface)
		testing.expect(t, strings.contains(r2.candidates[0].surface, "1234,567"))
		testing.expect(t, verify_protected_spans(rd_prot, r2.candidates[0].surface))
	}

	// 2. Flip back: protected -> non-protected at rune 64 must also match fresh.
	r3, e3 := convert_and_rank(&eng_live, model.Adapter{}, nil, "", "", rd_unprot, MAX_CANDIDATES, default_rank_params(), 0, false, context.allocator, true)
	testing.expect_value(t, e3, Error.None)
	defer free_convert_and_rank_result(&r3)
	testing.expect_value(t, r3.candidates[0].surface, r1.candidates[0].surface)
}

// AC 1 & AC 3: Engine uses G2a core/rank + core/verify + core/compose.add_generated end-to-end.
@(test)
test_g2_context_weight_beam_verify_and_session_add_generated :: proc(t: ^testing.T) {
	md := build_long_mock_dict()
	defer mock_dict_destroy(&md)

	eng, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&eng)

	// 1. Context-aware dict_weight uses tokenizer-aligned sanitization + core/rank.effective_dict_weight.
	dp := default_rank_params()
	testing.expect_value(t, effective_rank_params(dp, "", "").dict_weight, rank.DEFAULT_DICT_WEIGHT)
	testing.expect_value(t, effective_rank_params(dp, "前の段落です。\n", "").dict_weight, rank.DEFAULT_DICT_WEIGHT)
	testing.expect_value(t, effective_rank_params(dp, "、。", "").dict_weight, rank.DEFAULT_DICT_WEIGHT)
	testing.expect_value(t, effective_rank_params(dp, "豆をつかむ", "").dict_weight, rank.DEFAULT_CONTEXT_DICT_WEIGHT)
	testing.expect_value(t, effective_rank_params(dp, "", "を渡る").dict_weight, rank.DEFAULT_CONTEXT_DICT_WEIGHT)

	// 2. Beam generation accepts reading-verified novel surface and rejects bogus/hallucinated surface.
	Beam_Mock :: struct {
		gen_calls:          int,
		last_num_beams:     int,
		last_draft_len:     int,
		last_known_kkc_len: int,
		high_mass:          bool,
		exact_low_mass:     bool,
	}
	bm_score :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
		_ = cancel
		st := cast(^Beam_Mock)rawptr(h)
		st.last_known_kkc_len = len(r.known_kkc_log_probs)
		for cand, i in r.candidates {
			if cand == "36.5" {
				out[i] = model.Score{log_prob = -0.1, kkc_log_prob = -0.1, has_kkc_log_prob = true, diverge_at = -1}
			} else if st.high_mass && i == 0 {
				out[i] = model.Score{log_prob = -0.1, kkc_log_prob = -0.1, has_kkc_log_prob = true, diverge_at = -1}
			} else if st.exact_low_mass && i == 0 {
				out[i] = model.Score{log_prob = -0.6, kkc_log_prob = -0.6, has_kkc_log_prob = true, diverge_at = -1}
			} else {
				out[i] = model.Score{log_prob = -8.0 - f32(i), kkc_log_prob = -2.0 - f32(i), has_kkc_log_prob = true, diverge_at = 0}
			}
		}
		return .Done
	}
	bm_gen :: proc(h: model.Handle, r: model.Generate_Request, cancel: ^u32, out: []model.Generated_Candidate, allocator: runtime.Allocator) -> (int, model.Status) {
		_ = cancel
		st := cast(^Beam_Mock)rawptr(h)
		st.gen_calls += 1
		st.last_num_beams = r.num_beams
		st.last_draft_len = len(r.draft_surface)
		if len(out) < 2 do return 0, .Done
		s0, _ := strings.clone("36.5", allocator)   // valid reading of さんじゅうろくてんご!
		s1, _ := strings.clone("京都", allocator)   // bogus hallucination: wrong reading!
		out[0] = model.Generated_Candidate{surface = s0, log_prob = -0.1, exact_canonical_kkc = true}
		out[1] = model.Generated_Candidate{surface = s1, log_prob = -0.05, exact_canonical_kkc = true}
		return 2, .Done
	}

	adp := model.Adapter{name = "beam-mock", score = bm_score, generate = bm_gen}

	// (a) Full mode with low KKC mass -> runs 5-beam, forwards draft & known_kkc_log_probs, accepts "36.5", rejects "京都".
	bm := Beam_Mock{high_mass = false}
	conv_res, cerr := convert(&eng, "さんじゅうろくてんご")
	testing.expect_value(t, cerr, Error.None)
	defer free_convert_result(&conv_res)

	tr, rerr := rank_two_round(&eng, adp, model.Handle(&bm), "", "", "さんじゅうろくてんご", conv_res.candidates)
	testing.expect_value(t, rerr, Error.None)
	defer free_two_round_result(&tr)
	testing.expect_value(t, bm.gen_calls, 1)
	testing.expect_value(t, bm.last_num_beams, model.MAX_BEAMS)
	testing.expect(t, bm.last_draft_len > 0)
	testing.expect_value(t, bm.last_known_kkc_len, 1)
	testing.expect(t, tr.beam_ran)
	testing.expect_value(t, tr.beam_generated, u32(2))
	testing.expect_value(t, tr.beam_verified, u32(1))
	testing.expect(t, tr.has_chosen)
	testing.expect_value(t, tr.chosen.surface, "36.5")

	// (b) Live mode when !any_exact_argmax -> core/rank.should_run_live_generation runs 1-beam recovery.
	bm_live := Beam_Mock{high_mass = false}
	tr_live, lerr := rank_two_round(&eng, adp, model.Handle(&bm_live), "", "", "さんじゅうろくてんご", conv_res.candidates, nil, default_rank_params(), 0, context.allocator, true)
	testing.expect_value(t, lerr, Error.None)
	defer free_two_round_result(&tr_live)
	testing.expect_value(t, bm_live.gen_calls, 1)
	testing.expect_value(t, bm_live.last_num_beams, 1)
	testing.expect(t, tr_live.beam_ran)
	testing.expect_value(t, tr_live.chosen.surface, "36.5")

	// (c) Live mode when any_exact_argmax is true (even with low KKC mass < 80%) -> skips generation,
	//     while full mode still runs 5-beam generation.
	bm_live_ex := Beam_Mock{exact_low_mass = true}
	tr_live_ex, leerr := rank_two_round(&eng, adp, model.Handle(&bm_live_ex), "", "", "さんじゅうろくてんご", conv_res.candidates, nil, default_rank_params(), 0, context.allocator, true)
	testing.expect_value(t, leerr, Error.None)
	defer free_two_round_result(&tr_live_ex)
	testing.expect_value(t, bm_live_ex.gen_calls, 0)
	testing.expect(t, !tr_live_ex.beam_ran)

	bm_full_ex := Beam_Mock{exact_low_mass = true}
	tr_full_ex, feerr := rank_two_round(&eng, adp, model.Handle(&bm_full_ex), "", "", "さんじゅうろくてんご", conv_res.candidates)
	testing.expect_value(t, feerr, Error.None)
	defer free_two_round_result(&tr_full_ex)
	testing.expect_value(t, bm_full_ex.gen_calls, 1)
	testing.expect_value(t, bm_full_ex.last_num_beams, model.MAX_BEAMS)

	// (d) Full mode with exact argmax + >= 80% KKC mass -> core/rank.should_run_generation skips beam!
	bm_hi := Beam_Mock{high_mass = true}
	tr_hi, herr := rank_two_round(&eng, adp, model.Handle(&bm_hi), "", "", "さんじゅうろくてんご", conv_res.candidates)
	testing.expect_value(t, herr, Error.None)
	defer free_two_round_result(&tr_hi)
	testing.expect_value(t, bm_hi.gen_calls, 0)
	testing.expect(t, !tr_hi.beam_ran)

	// 3. Session path: generated candidates join via `compose.add_generated`, and Choose freezes list.
	sess, serr := session_init(&eng, live = false, model_off = false)
	testing.expect_value(t, serr, runtime.Allocator_Error.None)
	defer session_destroy(&sess)

	for r in "さんじゅうろくてんご" {
		_, kerr := session_key(&sess, Key{kind = .Char, r = r})
		testing.expect_value(t, kerr, Error.None)
	}
	bm_sess := Beam_Mock{high_mass = false}
	_, minfo, merr := session_score_sync(&sess, adp, model.Handle(&bm_sess), "", "", default_rank_params(), 0)
	testing.expect_value(t, merr, Error.None)
	testing.expect_value(t, minfo.beam_verified, u32(1))
	testing.expect_value(t, sess.comp.gen_cands, u8(1))

	// Pressing Space enters Convert showing the winning generated candidate "36.5".
	conv_step, sp1_err := session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, sp1_err, Error.None)
	testing.expect_value(t, sess.comp.mode, compose.Mode.Convert)
	testing.expect_value(t, conv_step.marked, "36.5")

	// Pressing Space again enters Choose and freezes further add_generated calls.
	_, sp_err := session_key(&sess, Key{kind = .Space})
	testing.expect_value(t, sp_err, Error.None)
	testing.expect_value(t, sess.comp.mode, compose.Mode.Choose)
	dummy_cands := [1]Candidate_Output{tr.chosen}
	dummy_lps := [1]i32{-10}
	ag_step, ag_err := session_add_generated(&sess, sess.comp.gen, dummy_cands[:], dummy_lps[:])
	testing.expect_value(t, ag_err, Error.None)
	testing.expect(t, !ag_step.effect.accepted)
}

#+test
package rank

import "core:testing"

@(test)
test_mix_and_gain :: proc(t: ^testing.T) {
	s1 := mix(-1000, 3000, DEFAULT_LM_WEIGHT, DEFAULT_DICT_WEIGHT)
	testing.expect_value(t, s1, i64(-31000))

	s2 := mix(-500, 3200, DEFAULT_LM_WEIGHT, DEFAULT_DICT_WEIGHT)
	testing.expect_value(t, s2, i64(-27400))

	testing.expect_value(t, gain(s2, s1), i64(3600))

	// Extreme i32 values must not overflow i64.
	extreme := mix(min(i32), max(i32), DEFAULT_LM_WEIGHT, DEFAULT_DICT_WEIGHT)
	expected := i64(10) * i64(min(i32)) - i64(7) * i64(max(i32))
	testing.expect_value(t, extreme, expected)
}

@(test)
test_admissible_protected_spans :: proc(t: ^testing.T) {
	base := transmute([]u8)string("2026年12月ABC")
	cand_ok := transmute([]u8)string("2026ねん12月ABC")
	cand_bad := transmute([]u8)string("2025年12月ABC")

	b_spans := [2]Span{
		{start = 0, len = 4}, // "2026"
		{start = u32(len("2026年12月")), len = 3}, // "ABC"
	}
	c_spans_ok := [2]Span{
		{start = 0, len = 4},
		{start = u32(len("2026ねん12月")), len = 3},
	}
	c_spans_bad := [2]Span{
		{start = 0, len = 4},
		{start = u32(len("2025年12月")), len = 3},
	}

	testing.expect(t, admissible(base, cand_ok, b_spans[:], c_spans_ok[:]))
	testing.expect(t, !admissible(base, cand_bad, b_spans[:], c_spans_bad[:]))
	testing.expect(t, !admissible(base, cand_ok, b_spans[:1], c_spans_ok[:]))
	// Out-of-bounds span must be rejected.
	oob := [1]Span{{start = 100, len = 2}}
	ok1 := [1]Span{{start = 0, len = 2}}
	testing.expect(t, !admissible(base, cand_ok, oob[:], ok1[:]))
	testing.expect(t, !admissible(base, cand_ok, ok1[:], oob[:]))
}

@(test)
test_choose_ordering_and_name_margin :: proc(t: ^testing.T) {
	items := [4]Candidate{
		{lp500 = -2000, dict_cost = 5000, admissible = true, replaces_name = false},  // -55000
		{lp500 = -1000, dict_cost = 5000, admissible = false, replaces_name = false}, // inadmissible
		{lp500 = -1200, dict_cost = 5000, admissible = true, replaces_name = true},   // -47000 - 15000 = -62000 (blocked by name margin)
		{lp500 = -2000, dict_cost = 5000, admissible = true, replaces_name = false},  // tie -> index 0 wins
	}
	c := choose(items[:], DEFAULT_LM_WEIGHT, DEFAULT_DICT_WEIGHT, DEFAULT_NAME_MARGIN)
	testing.expect(t, c.found)
	testing.expect_value(t, c.idx, u32(0))
	testing.expect_value(t, c.score, i64(-55000))

	// Strong enough to overcome the name margin.
	items[2].lp500 = -100 // -36000 - 15000 = -51000 > -55000
	c2 := choose(items[:], DEFAULT_LM_WEIGHT, DEFAULT_DICT_WEIGHT, DEFAULT_NAME_MARGIN)
	testing.expect(t, c2.found)
	testing.expect_value(t, c2.idx, u32(2))
	testing.expect_value(t, c2.score, i64(-51000))

	// No admissible candidate.
	none_adm := [2]Candidate{
		{lp500 = 0, dict_cost = 0, admissible = false, replaces_name = false},
		{lp500 = 0, dict_cost = 0, admissible = false, replaces_name = false},
	}
	c3 := choose(none_adm[:], DEFAULT_LM_WEIGHT, DEFAULT_DICT_WEIGHT, DEFAULT_NAME_MARGIN)
	testing.expect(t, !c3.found)
}

@(test)
test_effective_dict_weight_and_beam_cost :: proc(t: ^testing.T) {
	testing.expect_value(t, effective_dict_weight(DEFAULT_DICT_WEIGHT, DEFAULT_CONTEXT_DICT_WEIGHT, true, true), i32(0))
	testing.expect_value(t, effective_dict_weight(DEFAULT_DICT_WEIGHT, DEFAULT_CONTEXT_DICT_WEIGHT, true, false), i32(7))
	testing.expect_value(t, effective_dict_weight(DEFAULT_DICT_WEIGHT, DEFAULT_CONTEXT_DICT_WEIGHT, false, true), i32(7))
	testing.expect_value(t, effective_dict_weight(5, 2, true, true), i32(2))

	testing.expect_value(t, beam_candidate_cost(3000, DEFAULT_BEAM_DICT_PENALTY), i32(4500))
	testing.expect_value(t, beam_candidate_cost(3000, -500), i32(3000))
	testing.expect_value(t, beam_candidate_cost(max(i32), 1500), INF_DICT_COST)
	testing.expect_value(t, beam_candidate_cost(min(i32), 0), -INF_DICT_COST)
}

@(test)
test_generation_gating_live_and_full :: proc(t: ^testing.T) {
	high_exact := [2]Kkc_Score{
		{prob_ppm = 700000, exact_argmax = true, valid = true},
		{prob_ppm = 150000, exact_argmax = false, valid = true},
	}
	low_exact := [2]Kkc_Score{
		{prob_ppm = 500000, exact_argmax = true, valid = true},
		{prob_ppm = 200000, exact_argmax = false, valid = true},
	}
	high_non_exact := [2]Kkc_Score{
		{prob_ppm = 600000, exact_argmax = false, valid = true},
		{prob_ppm = 300000, exact_argmax = false, valid = true},
	}
	invalid_scores := [2]Kkc_Score{
		{prob_ppm = 900000, exact_argmax = true, valid = true},
		{prob_ppm = 0, exact_argmax = false, valid = false},
	}
	oob_scores := [1]Kkc_Score{
		{prob_ppm = PROB_SCALE + 1, exact_argmax = true, valid = true},
	}

	testing.expect(t, any_exact_argmax(high_exact[:]))
	testing.expect(t, !any_exact_argmax(high_non_exact[:]))
	testing.expect(t, !any_exact_argmax(invalid_scores[:]))
	testing.expect(t, !any_exact_argmax(oob_scores[:]))
	testing.expect(t, !any_exact_argmax(nil))

	// Live mode always defers generation even when mass is low.
	testing.expect(t, !should_run_generation(true, true, false, false, 0, low_exact[:], DEFAULT_BEAM_MASS_THRESHOLD_PPM))
	// Full mode skips when generator missing, constraints active, or deadline below 60 ms.
	testing.expect(t, !should_run_generation(false, false, false, false, 0, low_exact[:], DEFAULT_BEAM_MASS_THRESHOLD_PPM))
	testing.expect(t, !should_run_generation(false, true, true, false, 0, low_exact[:], DEFAULT_BEAM_MASS_THRESHOLD_PPM))
	testing.expect(t, !should_run_generation(false, true, false, true, BEAM_MIN_REMAINING_MS - 1, low_exact[:], DEFAULT_BEAM_MASS_THRESHOLD_PPM))
	// Full mode runs when budget >= 60 ms and mass < 0.80, or no exact argmax, or invalid/empty scores.
	testing.expect(t, should_run_generation(false, true, false, true, BEAM_MIN_REMAINING_MS, low_exact[:], DEFAULT_BEAM_MASS_THRESHOLD_PPM))
	testing.expect(t, !should_run_generation(false, true, false, true, BEAM_MIN_REMAINING_MS, high_exact[:], DEFAULT_BEAM_MASS_THRESHOLD_PPM))
	testing.expect(t, should_run_generation(false, true, false, false, 0, high_non_exact[:], DEFAULT_BEAM_MASS_THRESHOLD_PPM))
	testing.expect(t, should_run_generation(false, true, false, false, 0, invalid_scores[:], DEFAULT_BEAM_MASS_THRESHOLD_PPM))
	testing.expect(t, should_run_generation(false, true, false, false, 0, oob_scores[:], DEFAULT_BEAM_MASS_THRESHOLD_PPM))
	testing.expect(t, should_run_generation(false, true, false, false, 0, nil, DEFAULT_BEAM_MASS_THRESHOLD_PPM))

	// Live 1-beam recovery (Round 20): runs iff generator present, no constraints, budget ok, and !any_exact_argmax.
	testing.expect(t, !should_run_live_generation(false, false, false, 0, high_non_exact[:]))
	testing.expect(t, !should_run_live_generation(true, true, false, 0, high_non_exact[:]))
	testing.expect(t, !should_run_live_generation(true, false, true, BEAM_MIN_REMAINING_MS - 1, high_non_exact[:]))
	testing.expect(t, !should_run_live_generation(true, false, true, BEAM_MIN_REMAINING_MS, high_exact[:]))
	testing.expect(t, !should_run_live_generation(true, false, false, 0, low_exact[:]))
	testing.expect(t, should_run_live_generation(true, false, true, BEAM_MIN_REMAINING_MS, high_non_exact[:]))
	testing.expect(t, should_run_live_generation(true, false, false, 0, invalid_scores[:]))
	testing.expect(t, should_run_live_generation(true, false, false, 0, oob_scores[:]))
	testing.expect(t, should_run_live_generation(true, false, false, 0, nil))
}

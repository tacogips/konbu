package rank

import "raven:spec"

// Bounds established by the shell and `core/lattice` (design 5.4, 6).
MAX_CANDIDATES :: u32(16)
MAX_SPANS      :: u32(64)
MAX_TEXT_BYTES :: u32(1048576)

DEFAULT_LM_WEIGHT   :: i32(10)
DEFAULT_DICT_WEIGHT :: i32(7)
MAX_WEIGHT          :: i32(1000)

// Context-aware dictionary weight and generation-gating constants (from the
// genmai accuracy/speed work; Rounds 2, 7, 14).
// - DEFAULT_CONTEXT_DICT_WEIGHT = 0: Mozc dict_cost is a context-free prior;
//   when active sanitized surrounding context has lexical text, dropping it to 0
//   prevents it from overriding the context-conditioned LM (eval/context.tsv tune:
//   88.8% at 7 -> 92.2% at 0, monotonic across 7..0; isolated readings keep 7).
// - DEFAULT_BEAM_DICT_PENALTY = 1500: coarse penalty added to cands[0].cost for
//   novel reading-verified generated candidates (zero effect when context is
//   present because effective dict_weight is 0).
// - INF_DICT_COST = 1_000_000_000: matches core/lattice.INF_COST clamping bound.
// - ROUND2_MIN_REMAINING_MS = 25: design 5.3 minimum remaining deadline for Round 2.
// - BEAM_MIN_REMAINING_MS = 60: minimum remaining deadline to start 5-beam decode.
// - PROB_SCALE = 1_000_000: fixed-point parts-per-million scale for KKC probabilities.
// - DEFAULT_BEAM_MASS_THRESHOLD_PPM = 800_000 (0.80): when a lattice candidate is
//   already the exact greedy KKC argmax and distinct lattice candidates cover at
//   least 80% of KKC mass, every string outside the lattice has KKC probability at
//   most 20%, so 5-beam generation is skipped (flat plateau across 0.70..0.90 on
//   eval/ tune rows, skipping 92% of tune beams with 0 accuracy loss).
DEFAULT_CONTEXT_DICT_WEIGHT     :: i32(0)
DEFAULT_BEAM_DICT_PENALTY       :: i32(1500)
INF_DICT_COST                   :: i32(1000000000)
ROUND2_MIN_REMAINING_MS         :: u32(25)
BEAM_MIN_REMAINING_MS           :: u32(60)
PROB_SCALE                      :: u32(1000000)
DEFAULT_BEAM_MASS_THRESHOLD_PPM :: u32(800000)

DEFAULT_NAME_MARGIN :: i64(15000) // 1,500 cost units (3 nats) * 10
MAX_MARGIN          :: i64(1000000000)
MAX_GAIN_SCORE      :: i64(1000000000000000)

// Quantized KKC score summary for generation-gating decisions.
// `prob_ppm` is quantized exp(kkc_log_prob) in [0, PROB_SCALE]; `valid` is false
// when the adapter did not report a finite non-positive kkc_log_prob; `exact_argmax`
// is true iff the candidate matched the model's greedy KKC argmax at every token.
Kkc_Score :: struct {
	prob_ppm:     u32,
	exact_argmax: bool,
	valid:        bool,
}

// Half-open byte span [start, start + len) inside a UTF-8 surface.
Span :: struct {
	start: u32,
	len:   u32,
}

// One candidate input to ranking.
Candidate :: struct {
	lp500:         i32,
	dict_cost:     i32,
	admissible:    bool,
	replaces_name: bool,
}

// Output of candidate selection.
Choice :: struct {
	idx:   u32,
	score: i64,
	found: bool,
}

// Fixed-point mixing of quantized model log-probability and dictionary cost in i64 (design 6).
// Default weights are lm_weight = 10, dict_weight = 7 (lambda = 0.7 in Mozc cost scale).
@(raven_checked)
mix :: proc(lp500: i32, dict_cost: i32, lm_weight: i32, dict_weight: i32) -> i64 {
	lm_term := i64(lm_weight) * i64(lp500)
	dict_term := i64(dict_weight) * i64(dict_cost)
	return lm_term - dict_term
}

// True iff every protected or fixed span in `base` appears unchanged in `cand`.
@(raven_checked)
admissible :: proc(base: []u8, cand: []u8, base_spans: []Span, cand_spans: []Span) -> bool {
	n_base := u32(len(base))
	n_cand := u32(len(cand))
	n_spans := u32(len(base_spans))
	if n_spans != u32(len(cand_spans)) {
		return false
	}
	k: u32 = 0
	for k < n_spans {
		spec.decreases(n_spans - k)
		bs := base_spans[k]
		cs := cand_spans[k]
		if bs.len != cs.len {
			return false
		}
		if bs.start > n_base || bs.len > n_base - bs.start {
			return false
		}
		if cs.start > n_cand || cs.len > n_cand - cs.start {
			return false
		}
		i: u32 = 0
		for i < bs.len {
			spec.decreases(bs.len - i)
			if base[bs.start + i] != cand[cs.start + i] {
				return false
			}
			i += 1
		}
		k += 1
	}
	return true
}

// Choose the admissible candidate with the highest effective mixed score.
// A candidate with `replaces_name = true` must overcome `name_margin`.
// Ties keep the earlier (dictionary) order.
@(raven_checked)
choose :: proc(items: []Candidate, lm_weight: i32, dict_weight: i32, name_margin: i64) -> Choice {
	n := u32(len(items))
	best_idx: u32 = 0
	best_score: i64 = 0
	found := false
	i: u32 = 0
	for i < n {
		spec.decreases(n - i)
		item := items[i]
		if item.admissible {
			s := mix(item.lp500, item.dict_cost, lm_weight, dict_weight)
			if item.replaces_name {
				s -= name_margin
			}
			if !found || s > best_score {
				best_idx = i
				best_score = s
				found = true
			}
		}
		i += 1
	}
	return Choice{idx = best_idx, score = best_score, found = found}
}

// Score gain of a replacement candidate over the original candidate in the same request (design 10.2).
@(raven_checked)
gain :: proc(cand_score: i64, orig_score: i64) -> i64 {
	return cand_score - orig_score
}

// Resolve the effective dictionary weight for ranking.
// Uses `context_dict_weight` (default 0) when context-aware weighting is enabled
// and active sanitized surrounding text contains lexical characters (`has_context`);
// otherwise keeps `dict_weight` (default 7).
@(raven_checked)
effective_dict_weight :: proc(
	dict_weight: i32,
	context_dict_weight: i32,
	use_context_weight: bool,
	has_context: bool,
) -> i32 {
	if use_context_weight && has_context {
		return context_dict_weight
	}
	return dict_weight
}

// Compute the clamped synthetic dictionary cost for a novel reading-verified beam candidate.
// Negative penalties are clamped to 0, and the result is clamped to [-INF_DICT_COST, INF_DICT_COST].
@(raven_checked)
beam_candidate_cost :: proc(base_cost: i32, beam_penalty: i32) -> i32 {
	pen := beam_penalty
	if pen < 0 {
		pen = 0
	}
	sum := i64(base_cost) + i64(pen)
	if sum > i64(INF_DICT_COST) {
		return INF_DICT_COST
	}
	if sum < -i64(INF_DICT_COST) {
		return -INF_DICT_COST
	}
	return i32(sum)
}

// True iff every KKC score in `scores` is valid (finite, in [0, PROB_SCALE]) and
// at least one candidate matched the model's greedy KKC argmax (`exact_argmax`).
@(raven_checked)
any_exact_argmax :: proc(scores: []Kkc_Score) -> bool {
	n := u32(len(scores))
	if n == 0 {
		return false
	}
	found := false
	i: u32 = 0
	for i < n {
		spec.decreases(n - i)
		sc := scores[i]
		if !sc.valid || sc.prob_ppm > PROB_SCALE {
			return false
		}
		if sc.exact_argmax {
			found = true
		}
		i += 1
	}
	return found
}

// Decide whether 5-beam generation should run after Round 1 lattice scoring.
// - In `live` mode: always returns false (defers speculative generation to `full`
//   on pause or Space so typing stays calm and within live latency targets).
// - In `full` mode: requires an available generator, no user segment constraints,
//   and remaining deadline budget >= BEAM_MIN_REMAINING_MS (when a deadline is set).
//   Runs generation unless the lattice already contains an exact greedy KKC argmax
//   AND all scores are valid with total KKC probability mass >= `mass_threshold_ppm`.
@(raven_checked)
should_run_generation :: proc(
	live: bool,
	has_generator: bool,
	has_constraints: bool,
	has_deadline: bool,
	remaining_ms: u32,
	scores: []Kkc_Score,
	mass_threshold_ppm: u32,
) -> bool {
	if live || !has_generator || has_constraints {
		return false
	}
	if has_deadline && remaining_ms < BEAM_MIN_REMAINING_MS {
		return false
	}
	n := u32(len(scores))
	if n == 0 {
		return true
	}
	any_exact := false
	mass: u64 = 0
	i: u32 = 0
	for i < n {
		spec.decreases(n - i)
		sc := scores[i]
		if !sc.valid || sc.prob_ppm > PROB_SCALE {
			return true
		}
		if sc.exact_argmax {
			any_exact = true
		}
		mass += u64(sc.prob_ppm)
		i += 1
	}
	if !any_exact {
		return true
	}
	return mass < u64(mass_threshold_ppm)
}

// Decide whether calm speculative 1-beam (greedy) generation should run in `live` mode
// after Round 1 lattice scoring (Round 20 zero-constant rule).
// Requires an available generator, no user segment constraints, remaining deadline budget
// >= BEAM_MIN_REMAINING_MS (when a deadline is set), and `!any_exact_argmax(scores)`.
@(raven_checked)
should_run_live_generation :: proc(
	has_generator: bool,
	has_constraints: bool,
	has_deadline: bool,
	remaining_ms: u32,
	scores: []Kkc_Score,
) -> bool {
	if !has_generator || has_constraints {
		return false
	}
	if has_deadline && remaining_ms < BEAM_MIN_REMAINING_MS {
		return false
	}
	return !any_exact_argmax(scores)
}

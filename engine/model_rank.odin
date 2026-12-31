package engine

import "base:runtime"
import "core:math"
import "core:strings"
import "core:time"
import "core:unicode"
import "core:unicode/utf8"
import "konbu:core/lattice"
import "konbu:core/rank"
import "konbu:dictfile"
import "konbu:model"

// Design 5.3 / G2a constants exported directly from Lean-proved `core/rank`.
ROUND2_MIN_REMAINING_MS     :: int(rank.ROUND2_MIN_REMAINING_MS)
ROUND2_MAX_CANDS            :: u32(8)
BEAM_MIN_REMAINING_MS       :: int(rank.BEAM_MIN_REMAINING_MS)
DEFAULT_BEAM_MASS_THRESHOLD :: f32(rank.DEFAULT_BEAM_MASS_THRESHOLD_PPM) / f32(rank.PROB_SCALE)
DEFAULT_CONTEXT_DICT_WEIGHT :: rank.DEFAULT_CONTEXT_DICT_WEIGHT
// Out-of-dictionary beam candidate dictionary penalty (selected on the tune half via
// 5-fold CV as the minimum-perturbation point on the flat plateau across 2500..6000).
// Raising the penalty from rank.DEFAULT_BEAM_DICT_PENALTY (1500) to 2500 prevents
// low-margin hallucinated non-dictionary beam surfaces from undercutting real lattice
// entries on isolated readings, while preserving legitimate high-margin beam rescues and
// having zero effect when surrounding context is present (effective_dict_weight == 0).
// Passed into Lean-proved `core/rank.beam_candidate_cost`.
DEFAULT_BEAM_DICT_PENALTY   :: i32(2500)
MAX_PREFIX_BYTES            :: int(lattice.MAX_CAND_BYTES)

// Exported bounds matching `core/rank` no-fault preconditions (design 5.4, S08b L1).
MAX_RANK_WEIGHT :: rank.MAX_WEIGHT
MAX_RANK_MARGIN :: rank.MAX_MARGIN

// Fixed-point ranking parameters passed into `core/rank.choose` (design 6).
// When `use_context_weight` is true and the sanitized active surrounding context
// (`left` or `right`) contains lexical characters, `core/rank.effective_dict_weight`
// selects `context_dict_weight` so the context-free dictionary prior does not override the model.
Rank_Params :: struct {
	lm_weight:           i32,
	dict_weight:         i32,
	context_dict_weight: i32,
	use_context_weight:  bool,
	name_margin:         i64,
	beam_dict_penalty:   i32,
}

default_rank_params :: proc() -> Rank_Params {
	return Rank_Params{
		lm_weight           = rank.DEFAULT_LM_WEIGHT,
		dict_weight         = rank.DEFAULT_DICT_WEIGHT,
		context_dict_weight = rank.DEFAULT_CONTEXT_DICT_WEIGHT,
		use_context_weight  = true,
		name_margin         = rank.DEFAULT_NAME_MARGIN,
		beam_dict_penalty   = DEFAULT_BEAM_DICT_PENALTY,
	}
}

// True iff `p` satisfies `core/rank.mix` and `core/rank.choose` no-fault preconditions.
validate_rank_params :: proc(p: Rank_Params) -> bool {
	return p.lm_weight >= -rank.MAX_WEIGHT && p.lm_weight <= rank.MAX_WEIGHT &&
		p.dict_weight >= -rank.MAX_WEIGHT && p.dict_weight <= rank.MAX_WEIGHT &&
		p.context_dict_weight >= -rank.MAX_WEIGHT && p.context_dict_weight <= rank.MAX_WEIGHT &&
		p.name_margin >= -rank.MAX_MARGIN && p.name_margin <= rank.MAX_MARGIN
}

@(private = "file")
has_lexical_rune :: proc(runes: []rune) -> bool {
	for r in runes {
		if unicode.is_letter(r) || unicode.is_number(r) {
			return true
		}
	}
	return false
}

// True iff either left or right surrounding text retains at least one letter or number
// after applying the same active-paragraph, sentence-end/line-break, context_range, and PUA
// sanitization used by the model tokenizers (`model.sanitize_left` / `model.sanitize_right`).
has_context_text :: proc(left: string, right: string, cr: model.Context_Range = {}) -> bool {
	buf: [model.LINE_MAX_CONTEXT_RUNES]rune
	n_left := model.sanitize_left(left, buf[:], cr)
	if has_lexical_rune(buf[:n_left]) {
		return true
	}
	n_right := model.sanitize_right(right, buf[:], cr)
	return has_lexical_rune(buf[:n_right])
}

// Resolve effective ranking parameters for the given surrounding context using
// the Lean-proved `core/rank.effective_dict_weight`.
effective_rank_params :: proc(params: Rank_Params, left: string, right: string, cr: model.Context_Range = {}) -> Rank_Params {
	eff := params
	eff.dict_weight = rank.effective_dict_weight(
		params.dict_weight,
		params.context_dict_weight,
		params.use_context_weight,
		has_context_text(left, right, cr),
	)
	return eff
}

// Convert adapter `model.Score` entries into `core/rank.Kkc_Score` summaries for the
// Lean-proved `core/rank.any_exact_argmax` and `core/rank.should_run_generation`.
quantize_kkc_scores :: proc(scores: []model.Score, out: []rank.Kkc_Score) -> int {
	n := min(len(scores), min(len(out), int(rank.MAX_CANDIDATES)))
	for i in 0 ..< n {
		sc := scores[i]
		valid := sc.has_kkc_log_prob &&
			!math.is_nan(sc.kkc_log_prob) &&
			!math.is_inf(sc.kkc_log_prob, 0) &&
			sc.kkc_log_prob <= 0
		ppm: u32 = 0
		if valid {
			p := math.exp(f64(sc.kkc_log_prob)) * f64(rank.PROB_SCALE)
			if p <= 0 {
				ppm = 0
			} else if p >= f64(rank.PROB_SCALE) {
				ppm = rank.PROB_SCALE
			} else {
				ppm = u32(math.round(p))
			}
		}
		out[i] = rank.Kkc_Score{
			prob_ppm     = ppm,
			exact_argmax = sc.diverge_at < 0,
			valid        = valid,
		}
	}
	return n
}

// True iff any score in `scores` carries a valid KKC exact greedy argmax (delegates to Lean-proved core/rank).
scores_have_exact_argmax :: proc(scores: []model.Score) -> bool {
	kkc: [model.MAX_CANDIDATES]rank.Kkc_Score
	n := quantize_kkc_scores(scores, kkc[:])
	return rank.any_exact_argmax(kkc[:n])
}

// Choose the best speculative decoding draft surface from candidate surface strings:
// prefers the candidate with highest valid KKC log-probability (closest to the KKC
// generative distribution), falling back to `fallback` when raw KKC scores are absent.
best_kkc_draft_surface_strings :: proc(cand_surfaces: []string, scores: []model.Score, fallback: string) -> string {
	n := min(len(cand_surfaces), len(scores))
	best_idx := -1
	best_lp := f32(0)
	for i in 0 ..< n {
		sc := scores[i]
		if !sc.has_kkc_log_prob || math.is_nan(sc.kkc_log_prob) || math.is_inf(sc.kkc_log_prob, 0) || sc.kkc_log_prob > 0 {
			continue
		}
		if best_idx < 0 || sc.kkc_log_prob > best_lp {
			best_idx = i
			best_lp = sc.kkc_log_prob
		}
	}
	if best_idx >= 0 {
		return cand_surfaces[best_idx]
	}
	return fallback
}

// Choose the best speculative decoding draft surface from Round 1 lattice candidates:
// delegates to `best_kkc_draft_surface_strings`.
best_kkc_draft_surface :: proc(cands: []Candidate_Output, scores: []model.Score, fallback: string) -> string {
	surf_buf: [model.MAX_CANDIDATES]string
	n := min(len(cands), len(surf_buf))
	for i in 0 ..< n {
		surf_buf[i] = cands[i].surface
	}
	return best_kkc_draft_surface_strings(surf_buf[:n], scores, fallback)
}

// Shared Round 2 prefix-search decision (design 5.3, live/pause rule).
Round2_Decision :: struct {
	want:       bool,
	has_budget: bool,
	prefix:     string,
}

// Single shared implementation of the Round 2 live/pause gate:
// runs only when `!live` (pause/classic/full mode), no Pass-1 candidate is an exact
// greedy KKC argmax (`!scores_have_exact_argmax`), the winning candidate yields a valid
// divergence prefix, and >= ROUND2_MIN_REMAINING_MS remain on `deadline`.
decide_round2 :: proc(
	live: bool,
	scores1: []model.Score,
	best_surface: string,
	best_score: model.Score,
	deadline: time.Tick,
	pref_buf: []u8,
) -> Round2_Decision {
	if live || scores_have_exact_argmax(scores1) {
		return {}
	}
	prefix, want := build_round2_prefix(best_surface, best_score, pref_buf)
	if !want {
		return {}
	}
	return Round2_Decision{
		want       = true,
		has_budget = has_round2_budget(deadline),
		prefix     = prefix,
	}
}

// Shared candidate-generation gate and speculative draft selection (`core/rank`).
Generation_Decision :: struct {
	run:           bool,
	num_beams:     int,
	draft_surface: string,
}

// Single shared implementation of the candidate-generation gate and draft selection:
// - `live == true`: `core/rank.should_run_live_generation` with 1 beam.
// - `live == false`: `core/rank.should_run_generation(false, ...)` with MAX_BEAMS (5).
// Draft surface is chosen via `best_kkc_draft_surface_strings`.
decide_generation :: proc(
	live: bool,
	has_generator: bool,
	has_constraints: bool,
	deadline: time.Tick,
	cand_surfaces: []string,
	scores1: []model.Score,
	fallback_surface: string,
) -> Generation_Decision {
	kkc1: [model.MAX_CANDIDATES]rank.Kkc_Score
	kn1 := quantize_kkc_scores(scores1, kkc1[:])
	has_dl, rem_ms := deadline_remaining_ms(deadline)
	run_gen := false
	num_beams := model.MAX_BEAMS
	if live {
		run_gen = rank.should_run_live_generation(
			has_generator,
			has_constraints,
			has_dl,
			rem_ms,
			kkc1[:kn1],
		)
		num_beams = 1
	} else {
		run_gen = rank.should_run_generation(
			false,
			has_generator,
			has_constraints,
			has_dl,
			rem_ms,
			kkc1[:kn1],
			rank.DEFAULT_BEAM_MASS_THRESHOLD_PPM,
		)
		num_beams = model.MAX_BEAMS
	}
	if !run_gen {
		return {}
	}
	return Generation_Decision{
		run           = true,
		num_beams     = num_beams,
		draft_surface = best_kkc_draft_surface_strings(cand_surfaces, scores1, fallback_surface),
	}
}

// Single shared post-generation filter: keeps only non-empty generated candidates that
// are not duplicates of `existing_surfaces`, `extra_existing`, or earlier kept candidates,
// AND pass Lean-proved `verify_reading(v, reading, surface)`.
// Writes surviving indices into `gen_cands` into `out_indices` and returns the count.
filter_verified_generated :: proc(
	v: dictfile.View,
	reading: string,
	existing_surfaces: []string,
	extra_existing: string,
	gen_cands: []model.Generated_Candidate,
	out_indices: []int,
) -> int {
	kept := 0
	limit := min(len(out_indices), model.MAX_BEAMS)
	for gi in 0 ..< len(gen_cands) {
		if kept >= limit {
			break
		}
		surf := gen_cands[gi].surface
		if len(surf) == 0 {
			continue
		}
		// Half-width first: never allow a beam-generated candidate containing disallowed full-width ASCII.
		if contains_disallowed_fullwidth_ascii(reading, surf) {
			continue
		}
		dup := false
		for ex in existing_surfaces {
			if ex == surf {
				dup = true
				break
			}
		}
		if !dup && len(extra_existing) > 0 && extra_existing == surf {
			dup = true
		}
		if !dup {
			for ki in 0 ..< kept {
				if gen_cands[out_indices[ki]].surface == surf {
					dup = true
					break
				}
			}
		}
		if dup {
			continue
		}
		if !verify_reading(v, reading, surf) {
			continue
		}
		out_indices[kept] = gi
		kept += 1
	}
	return kept
}

// Quantize every model log-probability using `model.quantize` (design 6).
// Any NaN, infinity, positive value, or i32 overflow invalidates the whole response.
quantize_scores :: proc(scores: []model.Score, out_lp500: []i32) -> (int, bool) {
	if len(scores) > len(out_lp500) {
		return 0, false
	}
	for i in 0 ..< len(scores) {
		q, ok := model.quantize(scores[i].log_prob)
		if !ok {
			return 0, false
		}
		out_lp500[i] = q
	}
	return len(scores), true
}

// Construct a round-2 prefix filter from a winning candidate surface and its model divergence.
// Returns ("", false) when the model agreed (`diverge_at < 0`), when `wanted` is empty/special,
// or when `wanted` starts with a UTF-8 continuation byte from a mid-character split.
build_round2_prefix :: proc(surface: string, sc: model.Score, buf: []u8) -> (string, bool) {
	if sc.diverge_at < 0 || int(sc.diverge_at) > len(surface) {
		return "", false
	}
	wlen := int(sc.wanted_len)
	if wlen <= 0 || wlen > len(sc.wanted) {
		return "", false
	}
	if (sc.wanted[0] & 0xC0) == 0x80 {
		return "", false
	}
	div := int(sc.diverge_at)
	total := div + wlen
	if total == 0 || total > len(buf) || u32(total) > lattice.MAX_CAND_BYTES {
		return "", false
	}
	if div > 0 {
		copy(buf[:div], transmute([]u8)surface[:div])
	}
	wanted := sc.wanted
	copy(buf[div:total], wanted[:wlen])
	return string(buf[:total]), true
}

// Build a `model.Request` borrowing candidate surfaces into `surf_buf` (design 3, 8.2).
// Returned request slices remain valid as long as `cands` and `surf_buf` stay alive.
build_request :: proc(
	left: string,
	right: string,
	reading: string,
	cands: []Candidate_Output,
	deadline: time.Tick,
	surf_buf: []string,
	context_range: model.Context_Range = {},
	context_reserve_tokens: u16 = 0,
) -> (model.Request, bool) {
	n := min(len(cands), min(len(surf_buf), model.MAX_CANDIDATES))
	if n == 0 || len(reading) == 0 {
		return model.Request{}, false
	}
	for i in 0 ..< n {
		surf_buf[i] = cands[i].surface
	}
	return model.Request{
		left                   = left,
		right                  = right,
		reading                = reading,
		candidates             = surf_buf[:n],
		deadline               = deadline,
		context_range          = context_range,
		context_reserve_tokens = context_reserve_tokens,
	}, true
}

// Record of one dispatched `adapter.score` call (LE11).
Model_Request_Record :: struct {
	round:       u8,           // 1 or 2
	duration_ns: i64,          // wall-clock duration of this adapter.score call
	status:      model.Status, // effective outcome (.Done, .Deadline, .Cancelled, .Failed)
}

// Result of a two-round model ranking call (design 5.3, 6).
// When `has_chosen` is true, `chosen` is owned by the caller and freed via `free_two_round_result`.
Two_Round_Result :: struct {
	status:                  model.Status,
	round2_status:           model.Status,
	used_model:              bool,
	round2_wanted:           bool,
	round2_ran:              bool,
	round2_dropped_time:     bool,
	round2_no_cands:         bool,
	round2_changed:          bool,
	round2_path_ok_failures: u32,
	has_chosen:              bool,
	chosen:                  Candidate_Output,
	chosen_score:            i64,
	round1_idx:              u32,
	round1_score:            i64,
	round1_scores:           [model.MAX_CANDIDATES]i64,
	round1_admissible:       [model.MAX_CANDIDATES]bool,
	round1_count:            int,
	beam_ran:                bool,
	beam_generated:          u32,
	beam_verified:           u32,
	beam_cands:              [model.MAX_BEAMS]Candidate_Output,
	beam_scores:             [model.MAX_BEAMS]i64,
	beam_admissible:         [model.MAX_BEAMS]bool,
	beam_count:              int,
	beam_changed:            bool,
	total_latency_ns:        i64,
	requests:                [2]Model_Request_Record,
	request_count:           u8,
}

free_two_round_result :: proc(r: ^Two_Round_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	if r.has_chosen {
		free_candidate_output(&r.chosen, allocator)
		r.has_chosen = false
	}
	for i in 0 ..< r.beam_count {
		free_candidate_output(&r.beam_cands[i], allocator)
	}
	r.beam_count = 0
}

@(private = "package")
deadline_expired :: proc(deadline: time.Tick) -> bool {
	if deadline._nsec == 0 {
		return false
	}
	return time.tick_diff(time.tick_now(), deadline) <= 0
}

@(private = "file")
deadline_remaining_ms :: proc(deadline: time.Tick) -> (has_deadline: bool, rem_ms: u32) {
	if deadline._nsec == 0 {
		return false, 0
	}
	rem := time.tick_diff(time.tick_now(), deadline)
	if rem <= 0 {
		return true, 0
	}
	ms := time.duration_milliseconds(rem)
	if ms >= f64(max(u32)) {
		return true, max(u32)
	}
	return true, u32(ms)
}

@(private = "file")
has_round2_budget :: proc(deadline: time.Tick) -> bool {
	has_dl, rem_ms := deadline_remaining_ms(deadline)
	return !has_dl || rem_ms >= rank.ROUND2_MIN_REMAINING_MS
}

@(private = "file")
last_rune_of :: proc(s: string) -> (rune, bool) {
	if len(s) == 0 {
		return 0, false
	}
	r, w := utf8.decode_last_rune_in_string(s)
	if w <= 0 {
		return 0, false
	}
	return r, true
}

make_beam_candidate :: proc(
	reading: string,
	surface: string,
	base: ^Candidate_Output,
	beam_penalty: i32,
	allocator: runtime.Allocator,
) -> (Candidate_Output, runtime.Allocator_Error) {
	out := Candidate_Output{}
	ok := false
	defer if !ok {
		free_candidate_output(&out, allocator)
	}

	s_clone, serr := strings.clone(surface, allocator)
	if serr != .None {
		return Candidate_Output{}, serr
	}
	out.surface = s_clone

	base_cost := base.cost if base != nil else i32(0)
	out.cost = rank.beam_candidate_cost(base_cost, beam_penalty)
	out.path_len = 0

	seg_outs, aerr := make([]Segment_Output, 1, allocator)
	if aerr != .None {
		return Candidate_Output{}, aerr
	}
	out.segs = seg_outs

	r_clone, rerr := strings.clone(reading, allocator)
	if rerr != .None {
		return Candidate_Output{}, rerr
	}

	last_rid := u16(0)
	if base != nil && len(base.segs) > 0 {
		r1, ok1 := last_rune_of(base.surface)
		r2, ok2 := last_rune_of(surface)
		if ok1 && ok2 && r1 == r2 {
			last_rid = base.segs[len(base.segs) - 1].last_rid
		}
	}

	rc := utf8.rune_count_in_string(reading)
	end_u16 := u16(min(rc, int(max(u16))))
	out.segs[0] = Segment_Output{
		start    = 0,
		end      = end_u16,
		reading  = r_clone,
		surface  = out.surface, // borrows out.surface (matches free_candidate_output)
		last_rid = last_rid,
	}
	ok = true
	return out, .None
}

// Score `cands` with `adapter`/`handle`, run the optional round-2 prefix search of design 5.3,
// and run optional reading-verified 5-beam generation gated by Lean-proved `core/rank` and `core/verify`.
// Accepts a pre-computed absolute `deadline` (zero tick = no deadline) so multi-chunk callers share one budget.
@(private = "package")
rank_two_round_with_deadline :: proc(
	eng: ^Engine,
	adapter: model.Adapter,
	handle: model.Handle,
	left: string,
	right: string,
	reading: string,
	cands: []Candidate_Output,
	constraints: []Constraint,
	params: Rank_Params,
	deadline: time.Tick,
	allocator: runtime.Allocator,
	live: bool,
	context_range: model.Context_Range = {},
	context_reserve_tokens: u16 = 0,
) -> (Two_Round_Result, Error) {
	res := Two_Round_Result{}
	if len(cands) == 0 || handle == nil || adapter.score == nil {
		return res, .None
	}
	eff_params := effective_rank_params(params, left, right, context_range)

	t0 := time.tick_now()

	surf1: [model.MAX_CANDIDATES]string
	req1, rok1 := build_request(left, right, reading, cands, deadline, surf1[:], context_range, context_reserve_tokens)
	if !rok1 {
		return res, .None
	}
	// Opt in to constant-offset single-survivor Self-LM skip on Pass 1 only:
	// gpt2 skips only when every score reports valid kkc_log_prob with an exact greedy argmax
	// carrying >= 0.85 KKC mass (> DEFAULT_BEAM_MASS_THRESHOLD_PPM = 0.80), which guarantees
	// neither Round 2 (!any_exact_argmax) nor beam generation (should_run_generation) can follow.
	req1.allow_self_lm_skip = true
	n1 := len(req1.candidates)
	scores1: [model.MAX_CANDIDATES]model.Score
	t_r1 := time.tick_now()
	st1 := adapter.score(handle, req1, nil, scores1[:n1])
	r1_dur := time.duration_nanoseconds(time.tick_since(t_r1))
	if st1 == .Done && deadline_expired(deadline) {
		st1 = .Deadline
	}
	res.requests[0] = Model_Request_Record{round = 1, duration_ns = r1_dur, status = st1}
	res.request_count = 1
	res.status = st1
	if st1 != .Done {
		res.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
		return res, .None
	}

	lp1: [model.MAX_CANDIDATES]i32
	qn1, qok1 := quantize_scores(scores1[:n1], lp1[:])
	if !qok1 {
		res.status = .Failed
		res.requests[0].status = .Failed
		res.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
		return res, .None
	}

	r1_count, ch1 := score_candidates_round1(
		cands[:n1],
		lp1[:qn1],
		reading,
		constraints,
		eff_params.lm_weight,
		eff_params.dict_weight,
		eff_params.name_margin,
		res.round1_scores[:],
		res.round1_admissible[:],
	)
	res.round1_count = r1_count
	if !ch1.found || int(ch1.idx) >= n1 {
		res.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
		return res, .None
	}

	res.used_model = true
	res.round1_idx = ch1.idx
	res.round1_score = ch1.score
	res.chosen_score = ch1.score
	best1 := cands[ch1.idx]

	pref_buf: [lattice.MAX_CAND_BYTES]u8
	r2_dec := decide_round2(live, scores1[:n1], best1.surface, scores1[ch1.idx], deadline, pref_buf[:])
	if r2_dec.want {
		res.round2_wanted = true
		if !r2_dec.has_budget {
			res.round2_dropped_time = true
		} else {
			pref_res, cerr := convert_with_prefix(
				eng,
				r2_dec.prefix,
				ROUND2_MAX_CANDS,
				SECOND_ROUND_MAX_POPS,
				constraints,
				allocator,
			)
			if cerr != .None {
				return Two_Round_Result{}, cerr
			}
			defer free_prefix_result(&pref_res, allocator)
			res.round2_path_ok_failures += pref_res.path_ok_failures

			if pref_res.path_ok_failed || len(pref_res.candidates) == 0 {
				res.round2_no_cands = true
			} else {
				extra_cands := pref_res.candidates
				surf2: [model.MAX_CANDIDATES]string
				req2, rok2 := build_request(left, right, reading, extra_cands, deadline, surf2[:], context_range, context_reserve_tokens)
				if rok2 {
					n2 := len(req2.candidates)
					scores2: [model.MAX_CANDIDATES]model.Score
					res.round2_ran = true
					t_r2 := time.tick_now()
					st2 := adapter.score(handle, req2, nil, scores2[:n2])
					r2_dur := time.duration_nanoseconds(time.tick_since(t_r2))
					if st2 == .Done && deadline_expired(deadline) {
						st2 = .Deadline
					}
					res.requests[1] = Model_Request_Record{round = 2, duration_ns = r2_dur, status = st2}
					res.request_count = 2
					res.round2_status = st2
					if st2 == .Done {
						lp2: [model.MAX_CANDIDATES]i32
						qn2, qok2 := quantize_scores(scores2[:n2], lp2[:])
						if !qok2 {
							res.round2_status = .Failed
							res.requests[1].status = .Failed
						} else {
							ch2 := rerank_extra_candidates(
								extra_cands[:n2],
								lp2[:qn2],
								reading,
								&cands[0],
								constraints,
								eff_params.lm_weight,
								eff_params.dict_weight,
								eff_params.name_margin,
							)
							if ch2.found && int(ch2.idx) < n2 && ch2.score > ch1.score {
								cloned2, clerr := clone_candidate_output(extra_cands[ch2.idx], allocator)
								if clerr != .None {
									return Two_Round_Result{}, .Out_Of_Memory
								}
								res.chosen = cloned2
								res.has_chosen = true
								res.chosen_score = ch2.score
								res.round2_changed = (extra_cands[ch2.idx].surface != best1.surface)
							}
						}
					}
				}
			}
		}
	}

	// Optional candidate generation gated exclusively by Lean-proved `core/rank` via
	// the single shared `decide_generation`, with every novel surface strictly verified by
	// Lean-proved `core/verify.verify_reading` via `filter_verified_generated`.
	gen_dec := decide_generation(
		live,
		adapter.generate != nil,
		len(constraints) > 0,
		deadline,
		surf1[:n1],
		scores1[:n1],
		best1.surface,
	)
	if gen_dec.run {
		res.beam_ran = true
		gen_buf: [model.MAX_BEAMS]model.Generated_Candidate
		gen_req := model.Generate_Request{
			left                   = left,
			right                  = right,
			reading                = reading,
			num_beams              = gen_dec.num_beams,
			deadline               = deadline,
			draft_surface          = gen_dec.draft_surface,
			context_range          = context_range,
			context_reserve_tokens = context_reserve_tokens,
		}
		gen_n, gen_st := adapter.generate(handle, gen_req, nil, gen_buf[:], allocator)
		if gen_n < 0 {
			gen_n = 0
		} else if gen_n > len(gen_buf) {
			gen_n = len(gen_buf)
		}
		defer model.free_generated_candidates(gen_buf[:gen_n], allocator)
		if gen_st == .Done && deadline_expired(deadline) {
			gen_st = .Deadline
		}
		res.beam_generated = u32(gen_n)

		if gen_st == .Done && gen_n > 0 {
			keep_idx: [model.MAX_BEAMS]int
			extra_ex := res.chosen.surface if res.has_chosen else ""
			kept_n := filter_verified_generated(eng.dict, reading, surf1[:n1], extra_ex, gen_buf[:gen_n], keep_idx[:])

			novel: [model.MAX_BEAMS]Candidate_Output
			novel_kkc: [model.MAX_BEAMS]f32
			all_canonical_kkc := true
			novel_n := 0
			novel_owned := true
			defer if novel_owned {
				for ni in 0 ..< novel_n {
					free_candidate_output(&novel[ni], allocator)
				}
			}

			for ki in 0 ..< kept_n {
				gi := keep_idx[ki]
				bc, berr := make_beam_candidate(reading, gen_buf[gi].surface, &cands[0], eff_params.beam_dict_penalty, allocator)
				if berr != .None {
					free_two_round_result(&res, allocator)
					return Two_Round_Result{}, .Out_Of_Memory
				}
				novel[novel_n] = bc
				novel_kkc[novel_n] = gen_buf[gi].log_prob
				if !gen_buf[gi].exact_canonical_kkc {
					all_canonical_kkc = false
				}
				novel_n += 1
			}
			res.beam_verified = u32(novel_n)

			if novel_n > 0 && !deadline_expired(deadline) {
				surf_b: [model.MAX_BEAMS]string
				req_b, rok_b := build_request(left, right, reading, novel[:novel_n], deadline, surf_b[:], context_range, context_reserve_tokens)
				if rok_b {
					nb := len(req_b.candidates)
					if all_canonical_kkc {
						req_b.known_kkc_log_probs = novel_kkc[:nb]
					}
					scores_b: [model.MAX_BEAMS]model.Score
					st_b := adapter.score(handle, req_b, nil, scores_b[:nb])
					if st_b == .Done && deadline_expired(deadline) {
						st_b = .Deadline
					}
					if st_b == .Done {
						lp_b: [model.MAX_BEAMS]i32
						qn_b, qok_b := quantize_scores(scores_b[:nb], lp_b[:])
						if qok_b {
							b_cnt, ch_b := score_extra_candidates(
								novel[:nb],
								lp_b[:qn_b],
								reading,
								&cands[0],
								constraints,
								eff_params.lm_weight,
								eff_params.dict_weight,
								eff_params.name_margin,
								res.beam_scores[:],
								res.beam_admissible[:],
							)
							if ch_b.found && int(ch_b.idx) < b_cnt && ch_b.score > res.chosen_score {
								cloned_b, clerr := clone_candidate_output(novel[ch_b.idx], allocator)
								if clerr != .None {
									free_two_round_result(&res, allocator)
									return Two_Round_Result{}, .Out_Of_Memory
								}
								if res.has_chosen {
									free_candidate_output(&res.chosen, allocator)
								}
								res.chosen = cloned_b
								res.has_chosen = true
								res.chosen_score = ch_b.score
								res.beam_changed = (cloned_b.surface != best1.surface)
							}
							for ni in 0 ..< b_cnt {
								res.beam_cands[ni] = novel[ni]
								novel[ni] = Candidate_Output{}
							}
							res.beam_count = b_cnt
							for ni in b_cnt ..< novel_n {
								free_candidate_output(&novel[ni], allocator)
							}
							novel_owned = false
						}
					}
				}
			}
		}
	}

	if !res.has_chosen {
		cloned1, clerr := clone_candidate_output(best1, allocator)
		if clerr != .None {
			free_two_round_result(&res, allocator)
			return Two_Round_Result{}, .Out_Of_Memory
		}
		res.chosen = cloned1
		res.has_chosen = true
	}

	res.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
	return res, .None
}

// Score `cands` with `adapter`/`handle` and run the optional round-2 prefix search of design 5.3
// plus optional reading-verified 5-beam generation.
// Assumes `eng` still holds the lattice and A* heap from the `convert` call that produced `cands`.
// When `deadline_ms == 0`, no wall-clock deadline is enforced (useful for deterministic equivalence checks).
rank_two_round :: proc(
	eng: ^Engine,
	adapter: model.Adapter,
	handle: model.Handle,
	left: string,
	right: string,
	reading: string,
	cands: []Candidate_Output,
	constraints: []Constraint = nil,
	params := Rank_Params{
		lm_weight           = rank.DEFAULT_LM_WEIGHT,
		dict_weight         = rank.DEFAULT_DICT_WEIGHT,
		context_dict_weight = rank.DEFAULT_CONTEXT_DICT_WEIGHT,
		use_context_weight  = true,
		name_margin         = rank.DEFAULT_NAME_MARGIN,
		beam_dict_penalty   = DEFAULT_BEAM_DICT_PENALTY,
	},
	deadline_ms: u16 = 0,
	allocator := context.allocator,
	live: bool = false,
	context_range: model.Context_Range = {},
	context_reserve_tokens: u16 = 0,
) -> (Two_Round_Result, Error) {
	deadline := time.tick_add(time.tick_now(), time.Duration(deadline_ms) * time.Millisecond) if deadline_ms > 0 else time.Tick{}
	return rank_two_round_with_deadline(
		eng,
		adapter,
		handle,
		left,
		right,
		reading,
		cands,
		constraints,
		params,
		deadline,
		allocator,
		live,
		context_range,
		context_reserve_tokens,
	)
}

// Synchronously score and deliver model results for the current session generation through
// `session_scores` (and `session_add_generated` when reading-verified beam candidates join),
// executing the exact held round-1 / round-2 protocol of design 5.3 and 7.1.
session_score_sync :: proc(
	s: ^Session,
	adapter: model.Adapter,
	handle: model.Handle,
	left: string,
	right: string,
	params := Rank_Params{
		lm_weight           = rank.DEFAULT_LM_WEIGHT,
		dict_weight         = rank.DEFAULT_DICT_WEIGHT,
		context_dict_weight = rank.DEFAULT_CONTEXT_DICT_WEIGHT,
		use_context_weight  = true,
		name_margin         = rank.DEFAULT_NAME_MARGIN,
		beam_dict_penalty   = DEFAULT_BEAM_DICT_PENALTY,
	},
	deadline_ms: u16 = 0,
	live: bool = false,
	context_range: model.Context_Range = {},
	context_reserve_tokens: u16 = 0,
) -> (Step_Output, Two_Round_Result, Error) {
	info := Two_Round_Result{}
	gen := s.comp.gen
	cands := session_candidates(s)
	rd := active_reading(s)
	eff_params := effective_rank_params(params, left, right, context_range)
	if len(cands) == 0 || len(rd) == 0 || handle == nil || adapter.score == nil {
		st, err := session_scores(s, gen, false, false, nil, nil, params, left, right, context_range)
		return st, info, err
	}

	t0 := time.tick_now()
	deadline := time.tick_add(t0, time.Duration(deadline_ms) * time.Millisecond) if deadline_ms > 0 else time.Tick{}

	surf1: [model.MAX_CANDIDATES]string
	req1, rok1 := build_request(left, right, rd, cands, deadline, surf1[:], context_range, context_reserve_tokens)
	if !rok1 {
		st, err := session_scores(s, gen, false, false, nil, nil, params, left, right, context_range)
		return st, info, err
	}
	req1.allow_self_lm_skip = true
	n1 := len(req1.candidates)
	scores1: [model.MAX_CANDIDATES]model.Score
	t_r1 := time.tick_now()
	st1 := adapter.score(handle, req1, nil, scores1[:n1])
	r1_dur := time.duration_nanoseconds(time.tick_since(t_r1))
	if st1 == .Done && deadline_expired(deadline) {
		st1 = .Deadline
	}
	info.requests[0] = Model_Request_Record{round = 1, duration_ns = r1_dur, status = st1}
	info.request_count = 1
	info.status = st1
	if st1 != .Done {
		info.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
		step, err := session_scores(s, gen, false, false, nil, nil, params, left, right, context_range)
		return step, info, err
	}

	lp1: [model.MAX_CANDIDATES]i32
	qn1, qok1 := quantize_scores(scores1[:n1], lp1[:])
	if !qok1 {
		info.status = .Failed
		info.requests[0].status = .Failed
		info.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
		step, err := session_scores(s, gen, false, false, nil, nil, params, left, right, context_range)
		return step, info, err
	}

	ch1 := rerank_candidates(
		cands[:n1],
		lp1[:qn1],
		rd,
		s.constraints[:],
		eff_params.lm_weight,
		eff_params.dict_weight,
		eff_params.name_margin,
	)
	if !ch1.found || int(ch1.idx) >= n1 {
		info.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
		step, err := session_scores(s, gen, false, false, nil, nil, params, left, right, context_range)
		return step, info, err
	}

	info.used_model = true
	info.round1_idx = ch1.idx
	info.round1_score = ch1.score
	info.chosen_score = ch1.score
	best1_surf := cands[ch1.idx].surface

	// Optional reading-verified beam generation joining the candidate list via `core/compose.add_generated`,
	// using the single shared `decide_generation` and `filter_verified_generated` rules.
	gen_dec := decide_generation(
		live,
		adapter.generate != nil,
		len(s.constraints) > 0,
		deadline,
		surf1[:n1],
		scores1[:n1],
		best1_surf,
	)
	if gen_dec.run {
		info.beam_ran = true
		gen_buf: [model.MAX_BEAMS]model.Generated_Candidate
		gen_req := model.Generate_Request{
			left                   = left,
			right                  = right,
			reading                = rd,
			num_beams              = gen_dec.num_beams,
			deadline               = deadline,
			draft_surface          = gen_dec.draft_surface,
			context_range          = context_range,
			context_reserve_tokens = context_reserve_tokens,
		}
		gen_n, gen_st := adapter.generate(handle, gen_req, nil, gen_buf[:], s.allocator)
		if gen_n < 0 {
			gen_n = 0
		} else if gen_n > len(gen_buf) {
			gen_n = len(gen_buf)
		}
		defer model.free_generated_candidates(gen_buf[:gen_n], s.allocator)
		if gen_st == .Done && deadline_expired(deadline) {
			gen_st = .Deadline
		}
		info.beam_generated = u32(gen_n)
		if gen_st == .Done && gen_n > 0 {
			keep_idx: [model.MAX_BEAMS]int
			kept_n := filter_verified_generated(s.eng.dict, rd, surf1[:n1], "", gen_buf[:gen_n], keep_idx[:])

			novel: [model.MAX_BEAMS]Candidate_Output
			novel_kkc: [model.MAX_BEAMS]f32
			all_canonical_kkc := true
			novel_n := 0
			defer for ni in 0 ..< novel_n {
				free_candidate_output(&novel[ni], s.allocator)
			}
			for ki in 0 ..< kept_n {
				gi := keep_idx[ki]
				bc, berr := make_beam_candidate(rd, gen_buf[gi].surface, &cands[0], eff_params.beam_dict_penalty, s.allocator)
				if berr != .None {
					return Step_Output{}, info, .Out_Of_Memory
				}
				novel[novel_n] = bc
				novel_kkc[novel_n] = gen_buf[gi].log_prob
				if !gen_buf[gi].exact_canonical_kkc {
					all_canonical_kkc = false
				}
				novel_n += 1
			}
			info.beam_verified = u32(novel_n)
			if novel_n > 0 && !deadline_expired(deadline) {
				surf_b: [model.MAX_BEAMS]string
				req_b, rok_b := build_request(left, right, rd, novel[:novel_n], deadline, surf_b[:], context_range, context_reserve_tokens)
				if rok_b {
					nb := len(req_b.candidates)
					if all_canonical_kkc {
						req_b.known_kkc_log_probs = novel_kkc[:nb]
					}
					scores_b: [model.MAX_BEAMS]model.Score
					st_b := adapter.score(handle, req_b, nil, scores_b[:nb])
					if st_b == .Done && !deadline_expired(deadline) {
						lp_b: [model.MAX_BEAMS]i32
						qn_b, qok_b := quantize_scores(scores_b[:nb], lp_b[:])
						if qok_b && qn_b > 0 {
							_, gerr := session_add_generated(s, gen, novel[:qn_b], lp_b[:qn_b], params, left, right, context_range)
							if gerr != .None {
								return Step_Output{}, info, gerr
							}
						}
					}
				}
			}
		}
	}

	pref_buf: [lattice.MAX_CAND_BYTES]u8
	r2_dec := decide_round2(live, scores1[:n1], best1_surf, scores1[ch1.idx], deadline, pref_buf[:])
	if r2_dec.want {
		info.round2_wanted = true
		if !r2_dec.has_budget {
			info.round2_dropped_time = true
		} else if !session_lattice_matches(s, rd) && !lattice_matches(s.eng, rd, s.bos_rid, s.constraints[:]) {
			info.round2_no_cands = true
		} else {
			pref_res, cerr := convert_with_prefix(
				s.eng,
				r2_dec.prefix,
				ROUND2_MAX_CANDS,
				SECOND_ROUND_MAX_POPS,
				s.constraints[:],
				s.allocator,
			)
			if cerr != .None {
				return Step_Output{}, info, cerr
			}
			defer free_prefix_result(&pref_res, s.allocator)
			info.round2_path_ok_failures += pref_res.path_ok_failures

			if pref_res.path_ok_failed || len(pref_res.candidates) == 0 {
				info.round2_no_cands = true
			} else {
				extra_cands := pref_res.candidates
				hold_step, hold_err := session_scores(s, gen, true, true, lp1[:qn1], nil, params, left, right, context_range)
				if hold_err != .None {
					return Step_Output{}, info, hold_err
				}
				if hold_step.effect.second {
					surf2: [model.MAX_CANDIDATES]string
					req2, rok2 := build_request(left, right, rd, extra_cands, deadline, surf2[:], context_range, context_reserve_tokens)
					r2_ok := false
					lp2: [model.MAX_CANDIDATES]i32
					qn2 := 0
					if rok2 {
						n2 := len(req2.candidates)
						scores2: [model.MAX_CANDIDATES]model.Score
						info.round2_ran = true
						t_r2 := time.tick_now()
						st2 := adapter.score(handle, req2, nil, scores2[:n2])
						r2_dur := time.duration_nanoseconds(time.tick_since(t_r2))
						if st2 == .Done && deadline_expired(deadline) {
							st2 = .Deadline
						}
						info.requests[1] = Model_Request_Record{round = 2, duration_ns = r2_dur, status = st2}
						info.request_count = 2
						info.round2_status = st2
						if st2 == .Done {
							if qn, qok := quantize_scores(scores2[:n2], lp2[:]); !qok {
								info.round2_status = .Failed
								info.requests[1].status = .Failed
							} else {
								r2_ok = true
								qn2 = qn
								ch2 := rerank_extra_candidates(
									extra_cands[:n2],
									lp2[:qn2],
									rd,
									&cands[0],
									s.constraints[:],
									eff_params.lm_weight,
									eff_params.dict_weight,
									eff_params.name_margin,
								)
								if ch2.found && int(ch2.idx) < n2 && ch2.score > ch1.score {
									info.chosen_score = ch2.score
									info.round2_changed = (extra_cands[ch2.idx].surface != best1_surf)
								}
							}
						}
					}
					info.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
					step2, err2 := session_scores(
						s,
						gen,
						r2_ok,
						false,
						lp2[:qn2] if r2_ok else nil,
						extra_cands if r2_ok else nil,
						params,
						left,
						right,
						context_range,
					)
					step2.path_ok_failures += info.round2_path_ok_failures
					return step2, info, err2
				}
				info.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
				hold_step.path_ok_failures += info.round2_path_ok_failures
				return hold_step, info, nil
			}
		}
	}

	info.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
	step1, err1 := session_scores(s, gen, true, false, lp1[:qn1], nil, params, left, right, context_range)
	step1.path_ok_failures += info.round2_path_ok_failures
	return step1, info, err1
}

package engine

import "core:time"
import "konbu:core/lattice"
import "konbu:core/rank"
import "konbu:model"

// Design 5.3 second-search constants: require at least 25 ms remaining on the
// request deadline and score up to 8 new surfaces matching the divergence prefix.
ROUND2_MIN_REMAINING_MS :: 25
ROUND2_MAX_CANDS        :: u32(8)
MAX_PREFIX_BYTES        :: int(lattice.MAX_CAND_BYTES)

// Exported bounds matching `core/rank` no-fault preconditions (design 5.4, S08b L1).
MAX_RANK_WEIGHT :: rank.MAX_WEIGHT
MAX_RANK_MARGIN :: rank.MAX_MARGIN

// Fixed-point ranking parameters passed into `core/rank.choose` (design 6).
Rank_Params :: struct {
	lm_weight:   i32,
	dict_weight: i32,
	name_margin: i64,
}

default_rank_params :: proc() -> Rank_Params {
	return Rank_Params{
		lm_weight   = rank.DEFAULT_LM_WEIGHT,
		dict_weight = rank.DEFAULT_DICT_WEIGHT,
		name_margin = rank.DEFAULT_NAME_MARGIN,
	}
}

// True iff `p` satisfies `core/rank.mix` and `core/rank.choose` no-fault preconditions.
validate_rank_params :: proc(p: Rank_Params) -> bool {
	return p.lm_weight >= -rank.MAX_WEIGHT && p.lm_weight <= rank.MAX_WEIGHT &&
		p.dict_weight >= -rank.MAX_WEIGHT && p.dict_weight <= rank.MAX_WEIGHT &&
		p.name_margin >= -rank.MAX_MARGIN && p.name_margin <= rank.MAX_MARGIN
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
) -> (model.Request, bool) {
	n := min(len(cands), min(len(surf_buf), model.MAX_CANDIDATES))
	if n == 0 || len(reading) == 0 {
		return model.Request{}, false
	}
	for i in 0 ..< n {
		surf_buf[i] = cands[i].surface
	}
	return model.Request{
		left       = left,
		right      = right,
		reading    = reading,
		candidates = surf_buf[:n],
		deadline   = deadline,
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
}

@(private = "file")
deadline_expired :: proc(deadline: time.Tick) -> bool {
	if deadline._nsec == 0 {
		return false
	}
	return time.tick_diff(time.tick_now(), deadline) <= 0
}

@(private = "file")
has_round2_budget :: proc(deadline: time.Tick) -> bool {
	if deadline._nsec == 0 {
		return true
	}
	rem := time.tick_diff(time.tick_now(), deadline)
	return rem >= time.Duration(ROUND2_MIN_REMAINING_MS) * time.Millisecond
}

// Score `cands` with `adapter`/`handle` and run the optional round-2 prefix search of design 5.3.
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
		lm_weight   = rank.DEFAULT_LM_WEIGHT,
		dict_weight = rank.DEFAULT_DICT_WEIGHT,
		name_margin = rank.DEFAULT_NAME_MARGIN,
	},
	deadline_ms: u16 = 0,
	allocator := context.allocator,
) -> (Two_Round_Result, Error) {
	res := Two_Round_Result{}
	if len(cands) == 0 || handle == nil || adapter.score == nil {
		return res, .None
	}

	t0 := time.tick_now()
	deadline := time.tick_add(t0, time.Duration(deadline_ms) * time.Millisecond) if deadline_ms > 0 else time.Tick{}

	surf1: [model.MAX_CANDIDATES]string
	req1, rok1 := build_request(left, right, reading, cands, deadline, surf1[:])
	if !rok1 {
		return res, .None
	}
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

	ch1 := rerank_candidates(
		cands[:n1],
		lp1[:qn1],
		reading,
		constraints,
		params.lm_weight,
		params.dict_weight,
		params.name_margin,
	)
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
	if prefix, want_r2 := build_round2_prefix(best1.surface, scores1[ch1.idx], pref_buf[:]); want_r2 {
		res.round2_wanted = true
		if !has_round2_budget(deadline) {
			res.round2_dropped_time = true
		} else {
			pref_res, cerr := convert_with_prefix(
				eng,
				prefix,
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
				req2, rok2 := build_request(left, right, reading, extra_cands, deadline, surf2[:])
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
								params.lm_weight,
								params.dict_weight,
								params.name_margin,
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

	if !res.has_chosen {
		cloned1, clerr := clone_candidate_output(best1, allocator)
		if clerr != .None {
			return Two_Round_Result{}, .Out_Of_Memory
		}
		res.chosen = cloned1
		res.has_chosen = true
	}

	res.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
	return res, .None
}

// Synchronously score and deliver model results for the current session generation through
// `session_scores`, executing the exact held round-1 / round-2 protocol of design 5.3 and 7.1.
session_score_sync :: proc(
	s: ^Session,
	adapter: model.Adapter,
	handle: model.Handle,
	left: string,
	right: string,
	params := Rank_Params{
		lm_weight   = rank.DEFAULT_LM_WEIGHT,
		dict_weight = rank.DEFAULT_DICT_WEIGHT,
		name_margin = rank.DEFAULT_NAME_MARGIN,
	},
	deadline_ms: u16 = 0,
) -> (Step_Output, Two_Round_Result, Error) {
	info := Two_Round_Result{}
	gen := s.comp.gen
	cands := session_candidates(s)
	rd := active_reading(s)
	if len(cands) == 0 || len(rd) == 0 || handle == nil || adapter.score == nil {
		st, err := session_scores(s, gen, false, false, nil, nil, params)
		return st, info, err
	}

	t0 := time.tick_now()
	deadline := time.tick_add(t0, time.Duration(deadline_ms) * time.Millisecond) if deadline_ms > 0 else time.Tick{}

	surf1: [model.MAX_CANDIDATES]string
	req1, rok1 := build_request(left, right, rd, cands, deadline, surf1[:])
	if !rok1 {
		st, err := session_scores(s, gen, false, false, nil, nil, params)
		return st, info, err
	}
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
		step, err := session_scores(s, gen, false, false, nil, nil, params)
		return step, info, err
	}

	lp1: [model.MAX_CANDIDATES]i32
	qn1, qok1 := quantize_scores(scores1[:n1], lp1[:])
	if !qok1 {
		info.status = .Failed
		info.requests[0].status = .Failed
		info.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
		step, err := session_scores(s, gen, false, false, nil, nil, params)
		return step, info, err
	}

	ch1 := rerank_candidates(
		cands[:n1],
		lp1[:qn1],
		rd,
		s.constraints[:],
		params.lm_weight,
		params.dict_weight,
		params.name_margin,
	)
	if !ch1.found || int(ch1.idx) >= n1 {
		info.total_latency_ns = time.duration_nanoseconds(time.tick_since(t0))
		step, err := session_scores(s, gen, false, false, nil, nil, params)
		return step, info, err
	}

	info.used_model = true
	info.round1_idx = ch1.idx
	info.round1_score = ch1.score
	info.chosen_score = ch1.score
	best1_surf := cands[ch1.idx].surface

	pref_buf: [lattice.MAX_CAND_BYTES]u8
	if prefix, want_r2 := build_round2_prefix(best1_surf, scores1[ch1.idx], pref_buf[:]); want_r2 {
		info.round2_wanted = true
		if !has_round2_budget(deadline) {
			info.round2_dropped_time = true
		} else if !session_lattice_matches(s, rd) && !lattice_matches(s.eng, rd, s.bos_rid, s.constraints[:]) {
			info.round2_no_cands = true
		} else {
			pref_res, cerr := convert_with_prefix(
				s.eng,
				prefix,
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
				// Round 1 held: `compose.scores` sets `held = true, second = true` without touching display.
				hold_step, hold_err := session_scores(s, gen, true, true, lp1[:qn1], nil, params)
				if hold_err != .None {
					return Step_Output{}, info, hold_err
				}
				if hold_step.effect.second {
					surf2: [model.MAX_CANDIDATES]string
					req2, rok2 := build_request(left, right, rd, extra_cands, deadline, surf2[:])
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
									params.lm_weight,
									params.dict_weight,
									params.name_margin,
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
	step1, err1 := session_scores(s, gen, true, false, lp1[:qn1], nil, params)
	step1.path_ok_failures += info.round2_path_ok_failures
	return step1, info, err1
}

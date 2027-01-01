// Checks candidate admissibility and ranks the first and second rounds while preserving
// protected spans and proper nouns.
package engine

import "core:strings"
import "core:unicode/utf8"
import "konbu:core/rank"
import "konbu:core/segs"
import "konbu:core/verify"

// Score and rerank round-1 candidates using the verified `core/rank` mixer and selector,
// optionally recording each candidate's effective score and admissibility (design 6).
@(private = "package")
score_candidates_round1 :: proc(
	cands: []Candidate_Output,
	lp500s: []i32,
	reading: string,
	constraints: []Constraint,
	lm_weight: i32,
	dict_weight: i32,
	name_margin: i64,
	out_scores: []i64,
	out_admissible: []bool,
) -> (int, rank.Choice) {
	n := min(len(cands), len(lp500s))
	n = min(n, int(rank.MAX_CANDIDATES))
	if len(out_scores) > 0 {
		n = min(n, len(out_scores))
	}
	if len(out_admissible) > 0 {
		n = min(n, len(out_admissible))
	}
	if n == 0 {
		return 0, rank.Choice{}
	}
	clamped_lm := clamp(lm_weight, -rank.MAX_WEIGHT, rank.MAX_WEIGHT)
	clamped_dict := clamp(dict_weight, -rank.MAX_WEIGHT, rank.MAX_WEIGHT)
	clamped_margin := clamp(name_margin, -rank.MAX_MARGIN, rank.MAX_MARGIN)
	items: [rank.MAX_CANDIDATES]rank.Candidate
	for i in 0 ..< n {
		admis := candidate_is_admissible(reading, cands[i].surface, constraints, cands[i].segs)
		replaces_name := i > 0 && candidate_replaces_proper_noun(cands[0], cands[i])
		items[i] = rank.Candidate{
			lp500         = lp500s[i],
			dict_cost     = cands[i].cost,
			admissible    = admis,
			replaces_name = replaces_name,
		}
		if len(out_scores) > 0 {
			s := rank.mix(lp500s[i], cands[i].cost, clamped_lm, clamped_dict)
			if replaces_name {
				s -= clamped_margin
			}
			out_scores[i] = s
		}
		if len(out_admissible) > 0 {
			out_admissible[i] = admis
		}
	}
	return n, rank.choose(items[:n], clamped_lm, clamped_dict, clamped_margin)
}

// Rerank candidates using the verified `core/rank` mixer and selector (design 6).
rerank_candidates :: proc(
	cands: []Candidate_Output,
	lp500s: []i32,
	reading: string,
	constraints: []Constraint = nil,
	lm_weight := rank.DEFAULT_LM_WEIGHT,
	dict_weight := rank.DEFAULT_DICT_WEIGHT,
	name_margin := rank.DEFAULT_NAME_MARGIN,
) -> rank.Choice {
	_, ch := score_candidates_round1(
		cands,
		lp500s,
		reading,
		constraints,
		lm_weight,
		dict_weight,
		name_margin,
		nil,
		nil,
	)
	return ch
}

// Score and rerank an extra candidate batch against `base` (dictionary best from round 1),
// optionally recording each candidate's effective score and admissibility.
@(private = "package")
score_extra_candidates :: proc(
	cands: []Candidate_Output,
	lp500s: []i32,
	reading: string,
	base: ^Candidate_Output,
	constraints: []Constraint,
	lm_weight: i32,
	dict_weight: i32,
	name_margin: i64,
	out_scores: []i64,
	out_admissible: []bool,
) -> (int, rank.Choice) {
	n := min(len(cands), len(lp500s))
	n = min(n, int(rank.MAX_CANDIDATES))
	if len(out_scores) > 0 {
		n = min(n, len(out_scores))
	}
	if len(out_admissible) > 0 {
		n = min(n, len(out_admissible))
	}
	if n == 0 {
		return 0, rank.Choice{}
	}
	clamped_lm := clamp(lm_weight, -rank.MAX_WEIGHT, rank.MAX_WEIGHT)
	clamped_dict := clamp(dict_weight, -rank.MAX_WEIGHT, rank.MAX_WEIGHT)
	clamped_margin := clamp(name_margin, -rank.MAX_MARGIN, rank.MAX_MARGIN)
	items: [rank.MAX_CANDIDATES]rank.Candidate
	for i in 0 ..< n {
		admis := candidate_is_admissible(reading, cands[i].surface, constraints, cands[i].segs)
		replaces_name := base != nil && candidate_replaces_proper_noun(base^, cands[i])
		items[i] = rank.Candidate{
			lp500         = lp500s[i],
			dict_cost     = cands[i].cost,
			admissible    = admis,
			replaces_name = replaces_name,
		}
		if len(out_scores) > 0 {
			s := rank.mix(lp500s[i], cands[i].cost, clamped_lm, clamped_dict)
			if replaces_name {
				s -= clamped_margin
			}
			out_scores[i] = s
		}
		if len(out_admissible) > 0 {
			out_admissible[i] = admis
		}
	}
	return n, rank.choose(items[:n], clamped_lm, clamped_dict, clamped_margin)
}

// Rerank a round-2 candidate batch against `base` (dictionary best from round 1) for proper-noun margin checking (design 5.3, 6).
rerank_extra_candidates :: proc(
	cands: []Candidate_Output,
	lp500s: []i32,
	reading: string,
	base: ^Candidate_Output,
	constraints: []Constraint = nil,
	lm_weight := rank.DEFAULT_LM_WEIGHT,
	dict_weight := rank.DEFAULT_DICT_WEIGHT,
	name_margin := rank.DEFAULT_NAME_MARGIN,
) -> rank.Choice {
	_, ch := score_extra_candidates(
		cands,
		lp500s,
		reading,
		base,
		constraints,
		lm_weight,
		dict_weight,
		name_margin,
		nil,
		nil,
	)
	return ch
}

// Build an effective baseline from `reading` and fixed constraints, splitting unfixed protected
// runs at fixed boundaries, and check every remaining protected run and fixed surface with the
// verified `core/rank.admissible` procedure (design 6, LT10).
@(private = "package")
candidate_is_admissible :: proc(reading: string, cand_surface: string, constraints: []Constraint, cand_segs: []Segment_Output) -> bool {
	if len(cand_surface) > int(rank.MAX_TEXT_BYTES) {
		return false
	}

	// Collect and sort fixed constraints (c.value != "") by ascending start.
	fixed_cs: [rank.MAX_SPANS]Constraint
	n_fixed := 0
	for c in constraints {
		if c.value == "" do continue
		if c.start >= c.end || n_fixed >= int(rank.MAX_SPANS) {
			return false
		}
		pos := n_fixed
		for pos > 0 && fixed_cs[pos - 1].start > c.start {
			fixed_cs[pos] = fixed_cs[pos - 1]
			pos -= 1
		}
		fixed_cs[pos] = c
		n_fixed += 1
	}
	for k in 1 ..< n_fixed {
		if fixed_cs[k - 1].end > fixed_cs[k].start {
			return false
		}
	}

	// When cand_segs is provided, verify contiguous surface coverage and locate every fixed constraint's
	// exact byte offset inside cand_surface so forged segments cannot spoof admissibility.
	seg_byte_starts: [segs.MAX_SEGMENTS]int
	seg_byte_ends: [segs.MAX_SEGMENTS]int
	has_segs := len(cand_segs) > 0
	if has_segs {
		if len(cand_segs) > int(segs.MAX_SEGMENTS) {
			return false
		}
		off := 0
		for sg, si in cand_segs {
			if off + len(sg.surface) > len(cand_surface) {
				return false
			}
			if cand_surface[off:off + len(sg.surface)] != sg.surface {
				return false
			}
			seg_byte_starts[si] = off
			off += len(sg.surface)
			seg_byte_ends[si] = off
		}
		if off != len(cand_surface) {
			return false
		}
	}

	fc_cand_off: [rank.MAX_SPANS]int
	if has_segs {
		for fi in 0 ..< n_fixed {
			fc := fixed_cs[fi]
			matched := false
			for sg, si in cand_segs {
				if sg.start == fc.start && sg.end == fc.end && sg.surface == fc.value {
					fc_cand_off[fi] = seg_byte_starts[si]
					matched = true
					break
				}
			}
			if !matched {
				return false
			}
		}
	}

	base_buf: [2048]u8
	base_len := 0
	base_spans: [rank.MAX_SPANS]rank.Span
	cand_spans: [rank.MAX_SPANS]rank.Span
	n_spans := 0

	surf_pos := 0
	fi := 0
	r_idx: u16 = 0
	i := 0
	for i < len(reading) {
		if fi < n_fixed && r_idx == fixed_cs[fi].start {
			fc := fixed_cs[fi]
			for r_idx < fc.end {
				if i >= len(reading) {
					return false
				}
				_, w := utf8.decode_rune_in_string(reading[i:])
				if w <= 0 {
					return false
				}
				i += w
				r_idx += 1
			}
			vlen := len(fc.value)
			if base_len + vlen > len(base_buf) || n_spans >= int(rank.MAX_SPANS) {
				return false
			}
			b_start := base_len
			copy(base_buf[base_len:base_len + vlen], transmute([]u8)fc.value)
			base_len += vlen

			c_start := 0
			if has_segs {
				c_start = fc_cand_off[fi]
				if c_start < surf_pos || c_start + vlen > len(cand_surface) {
					return false
				}
			} else {
				idx := strings.index(cand_surface[surf_pos:], fc.value)
				if idx < 0 {
					return false
				}
				c_start = surf_pos + idx
			}
			base_spans[n_spans] = rank.Span{start = u32(b_start), len = u32(vlen)}
			cand_spans[n_spans] = rank.Span{start = u32(c_start), len = u32(vlen)}
			n_spans += 1
			surf_pos = c_start + vlen
			fi += 1
			continue
		}

		r, w := utf8.decode_rune_in_string(reading[i:])
		if w <= 0 {
			return false
		}
		if !is_protected_rune(r) {
			if base_len + w > len(base_buf) {
				return false
			}
			copy(base_buf[base_len:base_len + w], transmute([]u8)reading[i:i + w])
			base_len += w
			i += w
			r_idx += 1
			continue
		}

		// Maximal contiguous unfixed protected run, split at any fixed constraint boundary.
		run_b_start := i
		run_r_start := r_idx
		i += w
		r_idx += 1
		for i < len(reading) {
			if fi < n_fixed && r_idx >= fixed_cs[fi].start {
				break
			}
			r2, w2 := utf8.decode_rune_in_string(reading[i:])
			if w2 <= 0 || !is_protected_rune(r2) {
				break
			}
			i += w2
			r_idx += 1
		}
		run := reading[run_b_start:i]
		rlen := len(run)
		if base_len + rlen > len(base_buf) || n_spans >= int(rank.MAX_SPANS) {
			return false
		}
		b_start := base_len
		copy(base_buf[base_len:base_len + rlen], transmute([]u8)run)
		base_len += rlen

		search_lo := surf_pos
		search_hi := len(cand_surface)
		if has_segs {
			seg_lo := -1
			seg_hi := -1
			for sg, si in cand_segs {
				if sg.end > run_r_start && sg.start < r_idx {
					if seg_lo < 0 {
						seg_lo = seg_byte_starts[si]
					}
					seg_hi = seg_byte_ends[si]
				}
			}
			if seg_lo < 0 || seg_hi < seg_lo {
				return false
			}
			search_lo = max(surf_pos, seg_lo)
			search_hi = min(len(cand_surface), seg_hi)
		} else if fi < n_fixed {
			// Still keep in order before later matches via surf_pos.
		}
		if search_lo > search_hi {
			return false
		}
		idx := strings.index(cand_surface[search_lo:search_hi], run)
		if idx < 0 {
			return false
		}
		c_start := search_lo + idx
		if run_r_start == 0 && c_start != 0 {
			return false
		}
		if i == len(reading) && !strings.has_suffix(cand_surface, run) {
			return false
		}
		base_spans[n_spans] = rank.Span{start = u32(b_start), len = u32(rlen)}
		cand_spans[n_spans] = rank.Span{start = u32(c_start), len = u32(rlen)}
		n_spans += 1
		surf_pos = c_start + rlen
	}

	if fi != n_fixed {
		return false
	}

	return rank.admissible(base_buf[:base_len], transmute([]u8)cand_surface, base_spans[:n_spans], cand_spans[:n_spans])
}

// Verify that every maximal contiguous run of protected runes (ASCII digits, Latin, ASCII symbols)
// in `reading` appears verbatim, in order, in `surface`, delegating directly to the Lean-proved
// `core/verify.verify_protected_spans`.
verify_protected_spans :: proc(reading: string, surface: string) -> bool {
	if len(reading) == 0 {
		return true
	}
	r_stack: [256]u32
	s_stack: [256]u32
	r_dyn: [dynamic]u32
	s_dyn: [dynamic]u32
	defer delete(r_dyn)
	defer delete(s_dyn)

	r_slice: []u32
	r_cnt := 0
	use_r_dyn := false
	for i := 0; i < len(reading); {
		r, w := utf8.decode_rune_in_string(reading[i:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return false
		}
		if !use_r_dyn && r_cnt < len(r_stack) {
			r_stack[r_cnt] = u32(r)
			r_cnt += 1
		} else {
			if !use_r_dyn {
				if _, err := append(&r_dyn, ..r_stack[:r_cnt]); err != .None do return false
				use_r_dyn = true
			}
			if _, err := append(&r_dyn, u32(r)); err != .None do return false
		}
		i += w
	}
	r_slice = r_dyn[:] if use_r_dyn else r_stack[:r_cnt]

	s_slice: []u32
	s_cnt := 0
	use_s_dyn := false
	for i := 0; i < len(surface); {
		r, w := utf8.decode_rune_in_string(surface[i:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return false
		}
		if !use_s_dyn && s_cnt < len(s_stack) {
			s_stack[s_cnt] = u32(r)
			s_cnt += 1
		} else {
			if !use_s_dyn {
				if _, err := append(&s_dyn, ..s_stack[:s_cnt]); err != .None do return false
				use_s_dyn = true
			}
			if _, err := append(&s_dyn, u32(r)); err != .None do return false
		}
		i += w
	}
	s_slice = s_dyn[:] if use_s_dyn else s_stack[:s_cnt]

	return verify.verify_protected_spans(r_slice, s_slice)
}

@(private = "package")
candidate_replaces_proper_noun :: proc(best: Candidate_Output, cand: Candidate_Output) -> bool {
	if !best.has_proper_noun {
		return false
	}
	if len(best.segs) == 0 {
		return cand.surface != best.surface
	}
	for sg0 in best.segs {
		if !sg0.has_proper_noun {
			continue
		}
		kept := false
		for sg1 in cand.segs {
			if sg1.start == sg0.start && sg1.end == sg0.end && sg1.surface == sg0.surface {
				kept = true
				break
			}
		}
		if !kept {
			return true
		}
	}
	return false
}

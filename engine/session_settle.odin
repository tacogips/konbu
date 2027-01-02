package engine

import "konbu:core/lattice"
import "konbu:core/segs"
import "konbu:core/verify"

// A compound can delay settling only if an actual model candidate offers it.
// An isolated chain of lattice nodes is insufficient evidence.
@(private = "file")
compound_counter_reading_mask :: proc(e: ^Engine, display: []Session_Segment, cands: []Candidate_Output, settled: u16) -> (mask: u64) {
	if e.numeral_mask == 0 || e.counter_mask == 0 do return
	for &cand in cands {
		start: u16
		active, large, compound: bool
		for id in cand.path[:cand.path_len] {
			node := e.nodes[id]
			first := number_pos_classes(e, node.lid)
			last := number_pos_classes(e, node.rid)
			numeral := first & e.numeral_mask != 0
			if node.start < settled || node.flags & lattice.NODE_FLAG_FIXED != 0 {
				active, large, compound = false, false, false
				continue
			}
			if numeral {
				if !active {
					start, active = node.start, true
				}
				surface := string(e.surf_bytes[e.surf_offsets[id]:e.surf_offsets[id + 1]])
				for r in surface {
					if is_large_number_place(r) do large = true
					if large && is_small_number_place(r) do compound = true
				}
			}
			if compound && last & e.counter_mask != 0 &&
			   !display_has_compound(display, start, node.end) {
				mask |= reading_span_bits(start, node.end)
			}
			if !numeral || last & e.numeral_mask == 0 {
				active, large, compound = false, false, false
			}
		}
	}
	return
}

@(private = "file")
number_pos_classes :: proc(e: ^Engine, id: u16) -> u64 {
	pos := real_pos_of(e, id)
	return e.dict.pos_classes[pos] if int(pos) < len(e.dict.pos_classes) else 0
}

@(private = "file")
is_large_number_place :: proc(r: rune) -> bool {
	return r == '万' || r == '億' || r == '兆'
}

@(private = "file")
is_small_number_place :: proc(r: rune) -> bool {
	return r == '十' || r == '百' || r == '千'
}

// Preserve the ordinary schedule for a displayed large place followed by a
// smaller quantity. A digit before the large place alone is insufficient.
@(private = "file")
display_has_compound :: proc(display: []Session_Segment, first, last: u16) -> bool {
	large := false
	for sg in display {
		if sg.end <= first do continue
		if sg.start >= last do break
		for r in sg.surface {
			if is_large_number_place(r) {
				large = true
			} else if verify.digit_value(u32(r), false) != verify.INVALID_DIGIT || is_small_number_place(r) {
				if large do return true
			} else if verify.digit_value(u32(r), true) == verify.INVALID_DIGIT {
				large = false
			}
		}
	}
	return false
}

@(private = "file")
reading_span_bits :: proc(start, end: u16) -> u64 {
	if start >= end || end > segs.MAX_READING do return 0
	return (max(u64) << start) & (max(u64) >> (segs.MAX_READING - end))
}

@(private = "package")
session_settle_boundary :: proc(s: ^Session, display: []Session_Segment, cands: []Candidate_Output, lattice_epoch: u64) -> u16 {
	m := min(len(display), int(segs.MAX_SEGMENTS))
	core_arr: [segs.MAX_SEGMENTS]segs.Segment
	unchanged, covered, wait: u64
	for i in 0 ..< m {
		sg := display[i]
		core_arr[i] = segs.Segment{start = sg.start, end = sg.end}
		bit := u64(1) << u64(i)
		if sg.unchanged_count >= 1 do unchanged |= bit
		if sg.model_covered do covered |= bit
	}
	e := s.eng
	if !s.model_off && unchanged & ~covered != 0 && e.has_lattice &&
	   lattice_epoch != 0 && e.lattice_epoch == lattice_epoch && s.comp.reading == e.prev_rune_count {
		number_reading := compound_counter_reading_mask(e, display[:m], cands, s.settled_end)
		for i in 0 ..< m {
			sg := core_arr[i]
			if number_reading & reading_span_bits(sg.start, sg.end) != 0 do wait |= u64(1) << u64(i)
		}
	}
	return segs.settle(core_arr[:m], u32(m), s.comp.reading, s.settled_end, unchanged, covered, wait, s.model_off)
}

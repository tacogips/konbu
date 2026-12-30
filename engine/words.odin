package engine

import "core:strings"
import "konbu:core/lattice"
import "konbu:core/segs"

// Each inactive column owns its list. The active list moves into Session.seg_cands
// so paging, mouse selection and commit all use the same candidate indices.
Word_Lists :: struct {
	count: int,
	by_word: bool,
	other: [segs.MAX_SEGMENTS][]Seg_Candidate,
	preview: bool,
	refresh: bool,
}

word_candidates :: proc(s: ^Session, i: int) -> []Seg_Candidate {
	if i == s.focused_seg do return s.seg_cands
	if i < 0 || i >= s.words.count do return nil
	return s.words.other[i]
}

// Only use a path whose node surfaces reproduce this exact span. Generated
// text, resized spans and stale lattices must never be split by byte guesses.
@(private)
word_parts :: proc(s: ^Session, sg: Session_Segment, dst: []Session_Segment) -> int {
	if sg.end > s.settled_end {
		if sg.fixed do return 0
		for c in s.constraints {
			if c.start < sg.end && sg.start < c.end do return 0
		}
	}
	e := s.eng
	// Opening the other columns overwrites the shared lattice. Rebuild
	// just this reading, and borrow output slices from the display, never
	// from the short-lived lattice or the temporary conversion.
	res, err := convert(e, sg.reading, nil, 0, MAX_CANDIDATES, false, s.allocator)
	if err != .None do return 0
	defer free_convert_result(&res, s.allocator)
	for &cand in res.candidates {
		if cand.surface != sg.surface || cand.path_len < 2 || int(cand.path_len) > len(dst) do continue
		offset := 0
		pos := u16(0)
		for id,i in cand.path[:cand.path_len] {
			if id >= e.node_count do return 0
			nd := e.nodes[id]
			if nd.start != pos || nd.end <= pos || nd.end > sg.end-sg.start do return 0
			size := int(e.surf_offsets[id+1]-e.surf_offsets[id])
			if size == 0 || size > len(sg.surface)-offset do return 0
			dst[i] = Session_Segment{
				start = sg.start+pos, end = sg.start+nd.end, fixed = sg.fixed,
				surface = sg.surface[offset:offset+size],
				reading = sg.reading[e.rune_offs[pos]:e.rune_offs[nd.end]],
				first_lid = real_pos_of(e, nd.lid), last_rid = real_pos_of(e, nd.rid),
				has_proper_noun = nd.flags & lattice.NODE_FLAG_PROPER_NOUN != 0,
			}
			offset += size
			pos = nd.end
		}
		if offset == len(sg.surface) && pos == sg.end-sg.start do return int(cand.path_len)
	}
	return 0
}

@(private)
split_words :: proc(s: ^Session) -> Error {
	parts: [segs.MAX_SEGMENTS]Session_Segment
	n, focus := 0, 0
	for sg, i in s.display_segs {
		if n >= len(parts) do return .None
		if i == s.focused_seg do focus = n
		k := word_parts(s, sg, parts[n:])
		if k < 2 {
			parts[n] = sg
			k = 1
		}
		n += k
	}
	if n == len(s.display_segs) do return .None
	next, err := clone_segs_slice(parts[:n], s.allocator)
	if err != .None do return .Out_Of_Memory
	clear_session_segs(&s.display_segs, s.allocator)
	delete(s.display_segs)
	s.display_segs = next
	s.focused_seg = focus
	return .None
}

@(private)
promote_word :: proc(list: []Seg_Candidate, idx: int) {
	if idx <= 0 || idx >= len(list) do return
	item := list[idx]
	for j := idx; j > 0; j -= 1 { list[j] = list[j-1] }
	list[0] = item
}

@(private = "package")
open_seg_candidate_list :: proc(s: ^Session, by_word := false) -> Error {
	clear_seg_cands(s)
	if !s.word_navigation do return open_current_list(s)
	if by_word {
		if err := split_words(s); err != .None do return err
		s.words.by_word = true
	}
	count := len(s.display_segs)
	if count < 2 || count > len(s.words.other) do return open_current_list(s)
	focus := clamp(s.focused_seg, 0, count-1)
	s.words.count = count
	for sg in s.display_segs {
		if sg.fixed && sg.start >= s.settled_end do s.words.refresh = true
	}
	for j in 1 ..= count {
		i := (focus+j)%count
		s.focused_seg = i
		if err := open_current_list(s); err != .None {
			clear_seg_cands(s)
			s.focused_seg = focus
			return err
		}
		promote_word(s.seg_cands, s.focused_cand)
		s.focused_cand, s.cand_scroll = 0, 0
		if i != focus {
			s.words.other[i] = s.seg_cands
			s.seg_cands = nil
		}
	}
	return .None
}

@(private = "package")
pin_word :: proc(s: ^Session) -> Error {
	sg := &s.display_segs[s.focused_seg]
	if err := fix_display_word(s, sg); err != .None do return err
	sg.fixed = true
	promote_word(s.seg_cands, s.focused_cand)
	s.focused_cand, s.cand_scroll = 0, 0
	s.words.preview = false
	s.words.refresh = true
	s.seg_cands_gen += 1
	return .None
}

@(private = "package")
move_word :: proc(s: ^Session, target: int) -> Error {
	if s.words.preview {
		if err := pin_word(s); err != .None do return err
	} else if err := restore_pre_list_snapshot(s); err != .None do return err
	if err := capture_pre_list_snapshot(s, target); err != .None do return err
	s.words.other[s.focused_seg] = s.seg_cands
	s.seg_cands = s.words.other[target]
	s.words.other[target] = nil
	s.focused_seg = target
	s.focused_cand, s.cand_scroll = 0, 0
	s.seg_cands_gen += 1
	return .None
}

// Stable partial ordering. The worker scores a bounded prefix, and the tail
// (including transliterations) stays available in its original order.
apply_word_scores :: proc(s: ^Session, index: int, surfaces: []string, scores: []i32) -> bool {
	if s.comp.mode != .Choose || index < 0 || index >= s.words.count || index >= len(s.display_segs) do return false
	if index == s.focused_seg && (s.words.preview || s.focused_cand != 0 || s.cand_scroll != 0) do return false
	list := word_candidates(s, index)
	n := len(scores)
	if n < 2 || n > len(list) || n != len(surfaces) || n > int(MAX_CANDIDATES) do return false
	sg := &s.display_segs[index]
	if list[0].surface != sg.surface do return false
	order: [MAX_CANDIDATES]Seg_Candidate
	keys: [MAX_CANDIDATES]i32
	start := 1 if sg.fixed else 0
	for score,i in scores {
		if list[i].surface != surfaces[i] do return false
		j := i
		for j > start && keys[j-1] < score {
			order[j], keys[j] = order[j-1], keys[j-1]
			j -= 1
		}
		order[j], keys[j] = list[i], score
	}
	changed := false
	for item,i in order[:n] {
		if item.surface != list[i].surface {
			changed = true
			break
		}
	}
	if !changed do return false
	if order[0].surface != sg.surface {
		best := order[0]
		text, err := strings.clone(best.surface, s.allocator)
		if err != .None do return false
		if index == s.focused_seg {
			snap, serr := strings.clone(best.surface, s.allocator)
			if serr != .None {
				delete(text, s.allocator)
				return false
			}
			if s.pre_list_surface != "" do delete(s.pre_list_surface, s.allocator)
			s.pre_list_surface = snap
			s.pre_list_first_lid, s.pre_list_last_rid = best.first_lid, best.last_rid
			s.pre_list_has_proper_noun = best.has_proper_noun
		}
		if sg.surface != "" do delete(sg.surface, s.allocator)
		sg.surface = text
		sg.first_lid, sg.last_rid = best.first_lid, best.last_rid
		sg.has_proper_noun = best.has_proper_noun
	}
	copy(list[:n], order[:n])
	s.seg_cands_gen += 1
	return true
}

// A user can edit a word inside a previously settled segment. Keep the
// settled boundary and replace its entire snapshot atomically so an adjacent
// particle cannot disappear when the original constraint is replaced.
@(private)
fix_display_word :: proc(s: ^Session, sg: ^Session_Segment) -> Error {
	if sg.end > s.settled_end || !s.word_navigation {
		if err := upsert_constraint(s, sg.start, sg.end, sg.surface, sg.first_lid, sg.last_rid, sg.has_proper_noun); err != .None do return .Out_Of_Memory
		return .None
	}
	n := 0
	for part in s.display_segs {
		if part.end > s.settled_end do break
		n += 1
	}
	if n == 0 || s.display_segs[n-1].end != s.settled_end do return .Bad_Constraint
	next, err := clone_segs_slice(s.display_segs[:n], s.allocator)
	if err != .None do return .Out_Of_Memory
	tmp := Session{allocator = s.allocator}
	published := false
	defer if !published {
		clear_session_segs(&next, s.allocator)
		delete(next)
		clear_constraints(&tmp.constraints,s.allocator)
		delete(tmp.constraints)
	}
	tmp.constraints, err = make([dynamic]Constraint, 0, n+len(s.constraints), s.allocator)
	if err != .None do return .Out_Of_Memory
	for c in s.constraints {
		if c.start < s.settled_end do continue
		if upsert_constraint(&tmp,c.start,c.end,c.value,c.lid,c.rid,c.has_proper_noun) != .None do return .Out_Of_Memory
	}
	for &part in next {
		part.fixed = true
		if upsert_constraint(&tmp,part.start,part.end,part.surface,part.first_lid,part.last_rid,part.has_proper_noun) != .None do return .Out_Of_Memory
	}
	clear_constraints(&s.constraints,s.allocator)
	delete(s.constraints)
	clear_session_segs(&s.settled_segs,s.allocator)
	delete(s.settled_segs)
	s.constraints = tmp.constraints
	s.settled_segs = next
	published = true
	return .None
}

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
	// Fixed display segments also include marks rendered by mixed search.
	// Only a saved choice should take precedence over whole-reading scores.
	for sg in s.display_segs {
		if !sg.fixed || sg.start < s.settled_end do continue
		for c in s.constraints {
			if c.start == sg.start && c.end == sg.end && c.value != "" {
				s.words.refresh = true
				break
			}
		}
		if s.words.refresh do break
	}
	for j in 1 ..= count {
		i := (focus+j)%count
		s.focused_seg = i
		if err := open_current_list(s, inject_typed = false); err != .None {
			clear_seg_cands(s)
			s.focused_seg = focus
			return err
		}
		promote_word(s.seg_cands, s.focused_cand)
		s.focused_cand, s.cand_scroll = 0, 0
		if ierr := inject_typed_candidates(s); ierr != .None {
			clear_seg_cands(s)
			s.focused_seg = focus
			return ierr
		}
		sg_i := s.display_segs[i]
		enforce_halfwidth_before_fullwidth(s.seg_cands, sg_i.surface if sg_i.fixed else "", sg_i.reading, session_open_brackets_at_seg(s, i))
		if perr := prepend_user_dict_candidates(s); perr != .None {
			clear_seg_cands(s)
			s.focused_seg = focus
			return perr
		}
		if i != focus {
			s.words.other[i] = s.seg_cands
			s.seg_cands = nil
		}
	}
	if len(s.seg_cands) > 0 && s.focused_cand == 0 &&
	   (s.seg_cands[0].typed_slot == .First_Whole || s.seg_cands[0].typed_slot == .First_Seg || s.seg_cands[0].kind == .User_Dict) {
		if perr := preview_focused_candidate(s); perr != .None {
			clear_seg_cands(s)
			s.focused_seg = focus
			return perr
		}
	}
	return .None
}

@(private = "package")
pin_word :: proc(s: ^Session) -> Error {
	if s.focused_cand >= 0 && s.focused_cand < len(s.seg_cands) {
		own_choice_note(s, s.seg_cands[s.focused_cand])
	}
	sg := &s.display_segs[s.focused_seg]
	if err := fix_display_word(s, sg); err != .None do return err
	decided_mixed_remove_overlapping(s, sg.start, sg.end)
	sg.fixed = true
	promote_word(s.seg_cands, s.focused_cand)
	for &c in s.seg_cands {
		switch c.typed_slot {
		case .First_Whole:
			c.typed_slot = .Second_Whole
		case .First_Seg:
			c.typed_slot = .Second_Seg
		case .None, .Second_Whole, .Second_Seg, .Page1_Last:
		}
	}
	session_clear_kana_list_decision(s)
	s.focused_cand, s.cand_scroll = 0, 0
	s.words.preview = false
	s.words.refresh = true
	s.seg_cands_gen += 1
	return .None
}

@(private = "package")
move_word :: proc(s: ^Session, target: int) -> Error {
	if s.whole_comp_preview || s.mixed_span_preview {
		s.whole_comp_preview = false
		s.mixed_span_preview = false
		s.words.preview = false
		if err := restore_pre_list_snapshot(s); err != .None do return err
	} else if s.words.preview {
		if err := pin_word(s); err != .None do return err
	} else if err := restore_pre_list_snapshot(s); err != .None do return err
	if err := capture_pre_list_snapshot(s, target); err != .None do return err
	s.words.other[s.focused_seg] = s.seg_cands
	s.seg_cands = s.words.other[target]
	s.words.other[target] = nil
	s.focused_seg = target
	s.focused_cand, s.cand_scroll = 0, 0
	if target >= 0 && target < len(s.display_segs) && len(s.seg_cands) > 0 &&
	   (s.seg_cands[0].typed_slot == .First_Whole || s.seg_cands[0].typed_slot == .First_Seg) {
		want_surf := s.display_segs[target].surface
		for c, ci in s.seg_cands {
			if !c.whole_comp && c.surface == want_surf {
				s.focused_cand = ci
				break
			}
		}
		sync_cand_scroll_to_focus(s)
	}
	s.seg_cands_gen += 1
	return .None
}

// Stable partial ordering. The worker scores a bounded prefix, and the tail
// (including transliterations) stays available in its original order.
// Typed-letter candidates pinned to a required slot (`typed_slot != .None`) never
// move out of that slot and never displace the top Japanese candidate.
apply_word_scores :: proc(s: ^Session, index: int, surfaces: []string, scores: []i32, doc_context := false) -> bool {
	if s.comp.mode != .Choose || index < 0 || index >= s.words.count || index >= len(s.display_segs) do return false
	if index == s.focused_seg && (s.words.preview || s.focused_cand != 0 || s.cand_scroll != 0) do return false
	list := word_candidates(s, index)
	m := len(scores)
	if m < 2 || m > len(list) || m != len(surfaces) || m > int(MAX_CANDIDATES) do return false
	sg := &s.display_segs[index]
	has_leading_typed := list[0].typed_slot == .First_Whole || list[0].typed_slot == .First_Seg
	jp_slot := 1 if has_leading_typed else 0
	if jp_slot >= len(list) || list[jp_slot].surface != sg.surface do return false

	// Match `surfaces[:m]` against non-span (`span_end <= span_start`) items in `list`
	// (sent by `request_word_scores` so multi-segment span candidates are never scored inside
	// a single-segment prompt), or fall back to direct 1-to-1 matching while still pinning any
	// `span_end > span_start` slots in place.
	n := 0
	item_scores: [MAX_CANDIDATES]i32
	pinned_span: [MAX_CANDIDATES]bool
	matched_skip := false
	{
		si := 0
		for i := 0; i < len(list) && i < int(MAX_CANDIDATES) && si < m; i += 1 {
			if list[i].span_end > list[i].span_start || list[i].kind == .User_Dict {
				pinned_span[i] = true
				n = i + 1
				continue
			}
			if list[i].whole_comp {
				if list[i].typed_slot == .None {
					pinned_span[i] = true
				}
				n = i + 1
				continue
			}
			if list[i].surface != surfaces[si] {
				break
			}
			item_scores[i] = scores[si]
			si += 1
			n = i + 1
		}
		matched_skip = (si == m)
	}
	if !matched_skip {
		pinned_span = {}
		item_scores = {}
		for i in 0 ..< m {
			if list[i].surface != surfaces[i] do return false
			if list[i].span_end > list[i].span_start || list[i].kind == .User_Dict {
				pinned_span[i] = true
			}
			item_scores[i] = scores[i]
		}
		n = m
	}
	if jp_slot >= n || pinned_span[jp_slot] do return false

	sorted: [MAX_CANDIDATES]Seg_Candidate
	keys: [MAX_CANDIDATES]i32
	sorted_n := 0

	has_first := false
	first_item: Seg_Candidate
	has_whole := false
	whole_item: Seg_Candidate
	has_seg := false
	seg_item: Seg_Candidate
	has_page1 := false
	page1_item: Seg_Candidate

	for i in 0 ..< n {
		if pinned_span[i] {
			continue
		}
		if sg.fixed && i == jp_slot {
			continue
		}
		item := list[i]
		score := item_scores[i]
		switch item.typed_slot {
		case .First_Whole:
			if has_leading_typed && i == 0 && !has_first {
				has_first = true
				first_item = item
				continue
			}
			if !has_whole {
				item.typed_slot = .Second_Whole
				has_whole = true
				whole_item = item
				continue
			}
		case .First_Seg:
			if has_leading_typed && i == 0 && !has_first {
				has_first = true
				first_item = item
				continue
			}
			if !has_seg {
				item.typed_slot = .Second_Seg
				has_seg = true
				seg_item = item
				continue
			}
		case .Second_Whole:
			if !has_whole {
				has_whole = true
				whole_item = item
				continue
			}
		case .Second_Seg:
			if !has_seg {
				has_seg = true
				seg_item = item
				continue
			}
		case .Page1_Last:
			if !has_page1 {
				has_page1 = true
				page1_item = item
				continue
			}
		case .None:
		}
		j := sorted_n
		for j > 0 && keys[j - 1] < score {
			sorted[j], keys[j] = sorted[j - 1], keys[j - 1]
			j -= 1
		}
		sorted[j], keys[j] = item, score
		sorted_n += 1
	}

	own_choice_reorder_word_round(
		s,
		sg.reading,
		sorted[:sorted_n],
		keys[:sorted_n],
		sg.fixed,
		list[jp_slot],
		item_scores[jp_slot],
		doc_context,
	)

	order: [MAX_CANDIDATES]Seg_Candidate
	used: [MAX_CANDIDATES]bool
	for i in 0 ..< n {
		if pinned_span[i] {
			order[i] = list[i]
			used[i] = true
		}
	}
	if sg.fixed {
		order[jp_slot] = list[jp_slot]
		used[jp_slot] = true
	}
	if has_first {
		if !used[0] {
			order[0] = first_item
			used[0] = true
		} else {
			sorted[sorted_n] = first_item
			sorted_n += 1
		}
	}
	if has_whole {
		p := 1
		for p < n && pinned_span[p] {
			p += 1
		}
		if p < n && !used[p] {
			order[p] = whole_item
			used[p] = true
		} else {
			sorted[sorted_n] = whole_item
			sorted_n += 1
		}
	}
	if has_seg {
		p := 2 if (has_first || has_whole) else 1
		for p < n && pinned_span[p] {
			p += 1
		}
		if p < n && !used[p] {
			order[p] = seg_item
			used[p] = true
		} else {
			sorted[sorted_n] = seg_item
			sorted_n += 1
		}
	}
	if has_page1 {
		p := min(CAND_PAGE_SIZE - 1, n - 1)
		if p >= 1 && !used[p] {
			order[p] = page1_item
			used[p] = true
		} else {
			sorted[sorted_n] = page1_item
			sorted_n += 1
		}
	}
	si := 0
	for i in 0 ..< n {
		if !used[i] && si < sorted_n {
			order[i] = sorted[si]
			used[i] = true
			si += 1
		}
	}

	enforce_halfwidth_before_fullwidth(order[:n], sg.surface if sg.fixed else "", sg.reading, session_open_brackets_at_seg(s, index))

	changed := false
	for item, i in order[:n] {
		if item.surface != list[i].surface || item.whole_comp != list[i].whole_comp || item.typed_slot != list[i].typed_slot {
			changed = true
			break
		}
	}
	if !changed do return false
	if order[jp_slot].surface != sg.surface {
		best := order[jp_slot]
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
	sg.no_model_choice = false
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
		part.no_model_choice = false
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

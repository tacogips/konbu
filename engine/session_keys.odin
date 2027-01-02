package engine

import "base:runtime"
import "core:strings"
import "konbu:core/compose"
import "konbu:core/kana"
import "konbu:core/rank"
import "konbu:core/segs"
import "konbu:model"

@(private = "package")
apply_pending_model_to_display :: proc(s: ^Session) -> (applied: bool, err: Error) {
	if !s.has_pending_model {
		return false, .None
	}
	cand := own_choice_pick(s)
	m := min(len(cand.segs), int(segs.MAX_SEGMENTS))
	if m == 0 {
		clear_pending_model(s)
		return false, .None
	}

	// Verify candidate aligns cleanly with the segment-aligned settled boundary before replacing display_segs.
	prefix_src: []Session_Segment
	prefix_cnt := 0
	if s.settled_end > 0 {
		aligned := false
		for i in 0 ..< m {
			if cand.segs[i].end == s.settled_end {
				aligned = true
				break
			}
		}
		if !aligned {
			clear_pending_model(s)
			return false, .None
		}
		if cnt, ok := segs_cover_prefix(s, s.display_segs[:], s.settled_end); ok {
			prefix_src = s.display_segs[:cnt]
			prefix_cnt = cnt
		} else if cnt2, ok2 := segs_cover_prefix(s, s.settled_segs[:], s.settled_end); ok2 {
			prefix_src = s.settled_segs[:cnt2]
			prefix_cnt = cnt2
		} else {
			clear_pending_model(s)
			return false, .None
		}
	}

	next_disp, derr := make([dynamic]Session_Segment, 0, prefix_cnt + m, s.allocator)
	if derr != .None {
		return false, .Out_Of_Memory
	}
	ok := false
	defer if !ok {
		clear_session_segs(&next_disp, s.allocator)
		delete(next_disp)
	}

	// Keep settled prefix segments unchanged; apply model candidate segments to unsettled tail (design 7.2, LT1).
	for sg in prefix_src {
		cl, cerr := clone_session_seg(sg, s.allocator)
		if cerr != .None do return false, .Out_Of_Memory
		cl.model_covered = true
		cl.fixed = true
		if _, aerr := append(&next_disp, cl); aerr != .None {
			free_session_seg(&cl, s.allocator)
			return false, .Out_Of_Memory
		}
	}

	for i in 0 ..< m {
		csg := cand.segs[i]
		if csg.end <= s.settled_end {
			continue
		}
		unchanged: u8 = 0
		fixed := false
		search_mark := false
		for old_sg in s.display_segs {
			if old_sg.start == csg.start && old_sg.end == csg.end {
				fixed = old_sg.fixed
				if old_sg.surface == csg.surface {
					unchanged = old_sg.unchanged_count + 1 if old_sg.unchanged_count < 255 else 255
					search_mark = old_sg.search_mark && old_sg.reading == csg.reading
				}
				break
			}
		}
		rc, rerr := strings.clone(csg.reading, s.allocator)
		if rerr != .None do return false, .Out_Of_Memory
		sc, serr := strings.clone(csg.surface, s.allocator)
		if serr != .None {
			delete(rc, s.allocator)
			return false, .Out_Of_Memory
		}
		if _, aerr := append(&next_disp, Session_Segment{
			start           = csg.start,
			end             = csg.end,
			reading         = rc,
			surface         = sc,
			first_lid       = csg.first_lid,
			last_rid        = csg.last_rid,
			has_proper_noun = csg.has_proper_noun,
			fixed           = fixed,
			search_mark     = search_mark,
			model_covered   = true,
			unchanged_count = unchanged,
		}); aerr != .None {
			delete(rc, s.allocator)
			delete(sc, s.allocator)
			return false, .Out_Of_Memory
		}
	}

	preserve_fitting_closing_brackets_in_segs(s, next_disp[:])

	// Require contiguous coverage of [0, reading) and exact reading reconstruction before publishing (LT1).
	if !display_segs_valid(s, next_disp[:]) {
		clear_pending_model(s)
		return false, .None
	}

	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	if rerr := reserve(&s.out_marked.buf, display_segs_surface_bytes(next_disp[:]) + pend_n); rerr != .None {
		return false, .Out_Of_Memory
	}

	fpos, has_fpos := focused_reading_pos(s)

	clear_session_segs(&s.display_segs, s.allocator)
	delete(s.display_segs)
	s.display_segs = next_disp
	ok = true
	clear_pending_model(s)

	resolve_focused_seg(s, fpos, has_fpos)
	if serr := try_settle(s); serr != .None do return true, serr
	if s.comp.mode == .Edit && s.comp.live && !s.comp.escaped {
		if perr := sync_prev_segs_from_display(s); perr != .None do return true, .Out_Of_Memory
	}
	return true, .None
}

@(private = "package")
capture_pre_list_snapshot :: proc(s: ^Session, seg_idx: int) -> Error {
	clear_pre_list_snapshot(s)
	if seg_idx < 0 || seg_idx >= len(s.display_segs) {
		return .None
	}
	sg := s.display_segs[seg_idx]
	sc, serr := strings.clone(sg.surface, s.allocator)
	if serr != .None do return .Out_Of_Memory
	s.pre_list_valid = true
	s.pre_list_seg_idx = seg_idx
	s.pre_list_surface = sc
	s.pre_list_first_lid = sg.first_lid
	s.pre_list_last_rid = sg.last_rid
	s.pre_list_has_proper_noun = sg.has_proper_noun
	s.pre_list_is_typed_ascii = sg.is_typed_ascii
	return .None
}

@(private = "package")
restore_pre_list_snapshot :: proc(s: ^Session) -> Error {
	if !s.pre_list_valid {
		return .None
	}
	idx := s.pre_list_seg_idx
	if idx < 0 || idx >= len(s.display_segs) {
		clear_pre_list_snapshot(s)
		return .None
	}
	marked_bytes := display_segs_surface_bytes(s.display_segs[:]) - len(s.display_segs[idx].surface) + len(s.pre_list_surface) + int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	if rerr := reserve(&s.out_marked.buf, marked_bytes); rerr != .None {
		return .Out_Of_Memory
	}
	old_surf := s.display_segs[idx].surface
	s.display_segs[idx].surface = s.pre_list_surface
	s.display_segs[idx].first_lid = s.pre_list_first_lid
	s.display_segs[idx].last_rid = s.pre_list_last_rid
	s.display_segs[idx].has_proper_noun = s.pre_list_has_proper_noun
	s.display_segs[idx].is_typed_ascii = s.pre_list_is_typed_ascii
	s.pre_list_surface = ""
	s.pre_list_valid = false
	s.pre_list_seg_idx = -1
	s.pre_list_first_lid = 0
	s.pre_list_last_rid = 0
	s.pre_list_has_proper_noun = false
	s.pre_list_is_typed_ascii = false
	if old_surf != "" {
		delete(old_surf, s.allocator)
	}
	return .None
}

@(private = "package")
cand_compatible_with_other_constraints :: proc(cand: Candidate_Output, constraints: []Constraint, skip_start: u16, skip_end: u16) -> bool {
	for c in constraints {
		if c.value == "" do continue
		if c.start == skip_start && c.end == skip_end {
			continue
		}
		matched := false
		for sg in cand.segs {
			if sg.start == c.start && sg.end == c.end && sg.surface == c.value {
				matched = true
				break
			}
		}
		if !matched {
			return false
		}
	}
	return true
}

@(private = "file")
project_cand_onto_span :: proc(
	cand: Candidate_Output,
	span_start: u16,
	span_end: u16,
) -> (surface: string, first_lid: u16, last_rid: u16, has_proper_noun: bool, ok: bool) {
	a := -1
	b := -1
	byte_pos := 0
	byte_start := 0
	byte_end := 0
	for sg, i in cand.segs {
		if a < 0 {
			if sg.start == span_start {
				a = i
				byte_start = byte_pos
			}
		}
		byte_pos += len(sg.surface)
		if a >= 0 {
			if i > a && sg.start != cand.segs[i - 1].end {
				return "", 0, 0, false, false
			}
			if sg.end == span_end {
				b = i
				byte_end = byte_pos
				break
			}
			if sg.end > span_end {
				return "", 0, 0, false, false
			}
		}
	}
	if a < 0 || b < a || byte_end > len(cand.surface) || byte_end <= byte_start {
		return "", 0, 0, false, false
	}
	pn := false
	for k in a ..= b {
		if cand.segs[k].has_proper_noun {
			pn = true
			break
		}
	}
	return cand.surface[byte_start:byte_end], cand.segs[a].first_lid, cand.segs[b].last_rid, pn, true
}

// Open the frozen candidate list for `s.focused_seg` (design 7.3, LT7, LT9, LT11, LP15).
// When an accepted model result exists for the current generation, projects compatible scored
// candidates onto the focused span in descending score order, followed by unscored dictionary
// and transliteration choices in deterministic order. Snapshots the pre-list segment for Escape.
@(private = "package")
open_current_list :: proc(s: ^Session, inject_typed := true) -> Error {
	clear_current_list(s)
	if len(s.display_segs) == 0 {
		return .None
	}
	if s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		s.focused_seg = 0
	}
	if serr := capture_pre_list_snapshot(s, s.focused_seg); serr != .None {
		return serr
	}

	sg := s.display_segs[s.focused_seg]
	dict_cands, err := segment_candidates(s.eng, sg.reading, s.allocator, s.words.by_word)
	if err != .None {
		clear_pre_list_snapshot(s)
		return err
	}

	use_scored := len(s.scored_cands) > 0 &&
		s.scored_cands_gen == s.comp.gen &&
		s.scores_invalid_gen != s.comp.gen &&
		!s.comp.escaped &&
		s.comp.has_result

	if use_scored {
		out, oerr := make([dynamic]Seg_Candidate, 0, len(dict_cands) + len(s.scored_cands), s.allocator)
		if oerr != .None {
			free_seg_candidates(dict_cands, s.allocator)
			clear_pre_list_snapshot(s)
			return .Out_Of_Memory
		}
		ok := false
		defer if !ok {
			for &c in out {
				if c.surface != "" do delete(c.surface, s.allocator)
			}
			delete(out)
			free_seg_candidates(dict_cands, s.allocator)
			clear_pre_list_snapshot(s)
		}

		// 1. Project compatible scored candidates in descending model score order, deduplicated.
		for sc in s.scored_cands {
			if !cand_compatible_with_other_constraints(sc.cand, s.constraints[:], sg.start, sg.end) {
				continue
			}
			proj_surf, flid, lrid, pn, pok := project_cand_onto_span(sc.cand, sg.start, sg.end)
			if !pok || len(proj_surf) == 0 {
				continue
			}
			dup := false
			for existing in out {
				if existing.surface == proj_surf {
					dup = true
					break
				}
			}
			if dup {
				continue
			}
			kind := Seg_Candidate_Kind.Homophone
			cand_cost: i32 = 0
			cand_has_cost := false
			for dc in dict_cands {
				if dc.surface == proj_surf {
					kind = dc.kind
					cand_cost = dc.cost
					cand_has_cost = dc.has_cost
					break
				}
			}
			cloned, cerr := strings.clone(proj_surf, s.allocator)
			if cerr != .None do return .Out_Of_Memory
			if _, aerr := append(&out, Seg_Candidate{
				surface         = cloned,
				kind            = kind,
				first_lid       = flid,
				last_rid        = lrid,
				has_proper_noun = pn,
				cost            = cand_cost,
				has_cost        = cand_has_cost,
			}); aerr != .None {
				delete(cloned, s.allocator)
				return .Out_Of_Memory
			}
		}

		// 2. Append remaining unscored dictionary & transliteration candidates in deterministic order.
		for &dc in dict_cands {
			dup := false
			for existing in out {
				if existing.surface == dc.surface {
					dup = true
					break
				}
			}
			if dup {
				continue
			}
			moved := dc
			dc.surface = ""
			if _, aerr := append(&out, moved); aerr != .None {
				if moved.surface != "" do delete(moved.surface, s.allocator)
				return .Out_Of_Memory
			}
		}

		// 3. Ensure currently displayed surface is present.
		focus_idx := -1
		for c, i in out {
			if c.surface == sg.surface {
				focus_idx = i
				break
			}
		}
		if focus_idx < 0 && sg.surface != "" {
			cloned, cerr := strings.clone(sg.surface, s.allocator)
			if cerr != .None do return .Out_Of_Memory
			if _, aerr := append(&out, Seg_Candidate{
				surface         = cloned,
				kind            = .Homophone,
				first_lid       = sg.first_lid,
				last_rid        = sg.last_rid,
				has_proper_noun = sg.has_proper_noun,
			}); aerr != .None {
				delete(cloned, s.allocator)
				return .Out_Of_Memory
			}
			focus_idx = len(out) - 1
		}
		if focus_idx < 0 {
			focus_idx = 0
		}
		if own_choice_order_list_scored(s, out[:], sg.surface, sg.start, sg.end, sg.reading) {
			focus_idx = 0
		}

		final_slice, merr := make([]Seg_Candidate, len(out), s.allocator)
		if merr != .None do return .Out_Of_Memory
		copy(final_slice, out[:])
		delete(out)
		free_seg_candidates(dict_cands, s.allocator)
		ok = true

		s.seg_cands = final_slice
		s.focused_cand = focus_idx
		s.cand_scroll = 0
		pinned_surf := sg.surface if sg.fixed else ""
		open_at_focus := session_open_brackets_at_focus(s)
		enforce_halfwidth_before_fullwidth(s.seg_cands, pinned_surf, sg.reading, open_at_focus)
		for c, ci in s.seg_cands {
			if c.surface == sg.surface {
				s.focused_cand = ci
				break
			}
		}
		sync_cand_scroll_to_focus(s)
		if inject_typed {
			if ierr := inject_typed_candidates(s); ierr != .None {
				clear_current_list(s)
				return ierr
			}
			enforce_halfwidth_before_fullwidth(s.seg_cands, pinned_surf, sg.reading, open_at_focus)
			if perr := prepend_user_dict_candidates(s); perr != .None {
				clear_current_list(s)
				return perr
			}
			if len(s.seg_cands) > 0 && s.focused_cand == 0 &&
			   (s.seg_cands[0].typed_slot == .First_Whole || s.seg_cands[0].typed_slot == .First_Seg || s.seg_cands[0].kind == .User_Dict) {
				if perr := preview_focused_candidate(s); perr != .None {
					clear_current_list(s)
					return perr
				}
			}
		}
		s.seg_cands_gen += 1
		return .None
	}

	cands := dict_cands
	if len(cands) > 0 {
		found_idx := -1
		for i in 0 ..< len(cands) {
			if cands[i].surface == sg.surface {
				found_idx = i
				break
			}
		}
		if found_idx > 0 {
			tmp := cands[found_idx]
			for j := found_idx; j > 0; j -= 1 {
				cands[j] = cands[j - 1]
			}
			cands[0] = tmp
		} else if found_idx < 0 && sg.surface != "" {
			expanded, merr := make([]Seg_Candidate, len(cands) + 1, s.allocator)
			if merr != .None {
				free_seg_candidates(cands, s.allocator)
				clear_pre_list_snapshot(s)
				return .Out_Of_Memory
			}
			sc, serr := strings.clone(sg.surface, s.allocator)
			if serr != .None {
				delete(expanded, s.allocator)
				free_seg_candidates(cands, s.allocator)
				clear_pre_list_snapshot(s)
				return .Out_Of_Memory
			}
			expanded[0] = Seg_Candidate{
				surface         = sc,
				kind            = .Homophone,
				first_lid       = sg.first_lid,
				last_rid        = sg.last_rid,
				has_proper_noun = sg.has_proper_noun,
			}
			copy(expanded[1:], cands)
			delete(cands, s.allocator)
			cands = expanded
		}
		_ = own_choice_order_list_no_model(s, cands, sg.surface, sg.reading)
	}

	s.seg_cands = cands
	s.focused_cand = 0
	s.cand_scroll = 0
	pinned_surf2 := sg.surface if sg.fixed else ""
	open_at_focus2 := session_open_brackets_at_focus(s)
	enforce_halfwidth_before_fullwidth(s.seg_cands, pinned_surf2, sg.reading, open_at_focus2)
	if inject_typed {
		if ierr := inject_typed_candidates(s); ierr != .None {
			clear_current_list(s)
			return ierr
		}
		enforce_halfwidth_before_fullwidth(s.seg_cands, pinned_surf2, sg.reading, open_at_focus2)
		if perr := prepend_user_dict_candidates(s); perr != .None {
			clear_current_list(s)
			return perr
		}
		if len(s.seg_cands) > 0 && s.focused_cand == 0 &&
		   (s.seg_cands[0].typed_slot == .First_Whole || s.seg_cands[0].typed_slot == .First_Seg || s.seg_cands[0].kind == .User_Dict) {
			if perr := preview_focused_candidate(s); perr != .None {
				clear_current_list(s)
				return perr
			}
		}
	}
	s.seg_cands_gen += 1
	return .None
}

@(private = "package")
preview_focused_candidate :: proc(s: ^Session) -> Error {
	if s.comp.mode != .Choose || len(s.seg_cands) == 0 || s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return .None
	}
	if s.focused_cand < 0 || s.focused_cand >= len(s.seg_cands) {
		s.focused_cand = 0
	}
	cand := s.seg_cands[s.focused_cand]
	if cand.span_end > cand.span_start {
		s.whole_comp_preview = false
		return preview_typed_span_candidate(s, cand)
	}
	s.mixed_span_preview = false
	if cand.whole_comp {
		marked_bytes := len(cand.surface) + int(min(s.kana_state.pending_len, kana.MAX_PENDING))
		if rerr := reserve(&s.out_marked.buf, marked_bytes); rerr != .None do return .Out_Of_Memory
		s.whole_comp_preview = true
		return .None
	}
	s.whole_comp_preview = false
	marked_bytes := display_segs_surface_bytes(s.display_segs[:]) - len(s.display_segs[s.focused_seg].surface) + len(cand.surface) + int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	if rerr := reserve(&s.out_marked.buf, marked_bytes); rerr != .None do return .Out_Of_Memory
	sc, serr := strings.clone(cand.surface, s.allocator)
	if serr != .None do return .Out_Of_Memory
	if s.display_segs[s.focused_seg].surface != "" {
		delete(s.display_segs[s.focused_seg].surface, s.allocator)
	}
	s.display_segs[s.focused_seg].surface = sc
	s.display_segs[s.focused_seg].first_lid = cand.first_lid
	s.display_segs[s.focused_seg].last_rid = cand.last_rid
	s.display_segs[s.focused_seg].has_proper_noun = cand.has_proper_noun
	s.display_segs[s.focused_seg].is_typed_ascii = cand.pair_form == 0 && (cand.kind == .Halfwidth_Ascii || cand.typed_slot != .None)
	return .None
}

// Feed emitted UTF-8 runes (`n_runes > 0`) into `core/compose.type_kana` and update conversion/settling/cap.
// Follows T4: calls `compose.type_kana` on a local copy first and takes `eff.insert` from its result.
// Reserves output/tail display allocations before mutating composition state so OOM never loses text (LT2).
@(private = "file")
feed_kana_to_compose :: proc(
	s: ^Session,
	utf8_bytes: []u8,
	n_runes: int,
	agg_eff: ^compose.Effect,
	run_cap_trim := true,
	next_kana_state: ^kana.State = nil,
	prepared_raw_seg: ^Session_Segment = nil,
	allow_abort_on_oom := true,
	next_is_closing_punct := false,
) -> Error {
	if n_runes <= 0 {
		return .None
	}
	if n_runes > int(compose.MAX_READING) {
		return .Reading_Too_Long
	}
	n := u16(n_runes)
	next_comp := s.comp
	eff := compose.type_kana(&next_comp, n)

	if eff.pass || next_comp.gen == s.comp.gen {
		agg_eff.keep = eff.keep
		agg_eff.pass = eff.pass
		return .None
	}

	pend_n := int(min(next_kana_state.pending_len, kana.MAX_PENDING)) if next_kana_state != nil else int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	prev_reading := int(s.comp.reading)

	if eff.insert > 0 {
		if len(utf8_bytes) > len(s.reading_buf) {
			return .Reading_Too_Long
		}
		raw_seg, rerr := prepare_raw_kana_seg(s, string(utf8_bytes), n, pend_n)
		if rerr != .None {
			return .Out_Of_Memory
		}
		used_raw := false
		defer if !used_raw {
			free_session_seg(&raw_seg, s.allocator)
		}

		session_guard_before_commit(s)
		if s.comp.mode == .Choose && s.mixed_span_preview && s.mixed_preview_len > 0 {
			mixed := string(s.mixed_preview_buf[:s.mixed_preview_len])
			append_sp := commit_should_append_space(s, 0, mixed, true, !next_is_closing_punct)
			if _, _, serr := stage_prefix_text(s, 0, false, true, false, mixed, active_reading(s), append_sp); serr != .None {
				return .Out_Of_Memory
			}
		} else if s.comp.mode == .Choose && s.whole_comp_preview &&
		   s.focused_cand >= 0 && s.focused_cand < len(s.seg_cands) {
			wc := s.seg_cands[s.focused_cand]
			is_wt := wc.pair_form == 0 && (wc.kind == .Halfwidth_Ascii || wc.typed_slot != .None)
			append_sp := commit_should_append_space(s, 0, wc.surface, is_wt, !next_is_closing_punct)
			if _, _, serr := stage_prefix_text(s, 0, false, true, false, wc.surface, active_reading(s), append_sp); serr != .None {
				return .Out_Of_Memory
			}
		} else {
			allow_sp := s.comp.mode == .Choose && !next_is_closing_punct
			append_sp := commit_should_append_space(s, eff.insert, "", false, allow_sp)
			if _, _, serr := stage_prefix_text(s, eff.insert, false, true, false, "", "", append_sp); serr != .None {
				return .Out_Of_Memory
			}
		}

		agg_eff.insert += eff.insert
		agg_eff.keep = eff.keep
		agg_eff.convert = agg_eff.convert || eff.convert
		agg_eff.request = agg_eff.request || eff.request
		agg_eff.cancel = agg_eff.cancel || eff.cancel
		agg_eff.close_list = agg_eff.close_list || eff.close_list
		agg_eff.pass = eff.pass

		clear_active_composition_buffers(s)
		s.step_started_new_comp = true
		s.comp = next_comp
		if next_kana_state != nil {
			s.kana_state = next_kana_state^
		}
		if s.comp.undo == 0 && !s.comp.undoing {
			strings.builder_reset(&s.last_commit_reading)
			strings.builder_reset(&s.last_commit_surface)
			s.last_commit_keys = {}
		}
		if !s.staged_commits && s.comp.pending_insert > 0 {
			_ = session_commit_done(s, .Confirmed)
		}
		_ = append_reading_utf8(s, utf8_bytes, 0)
		install_prepared_raw_seg(s, raw_seg)
		used_raw = true
		clear_pending_model(s)
		clear_scored_cands(s)
		s.scores_invalid_gen = 0
		s.raw_last_seg = false

		// Old composition is already committed into out_inserted; display_segs already covers [0, n)
		// and fits in out_marked. Re-conversion and cap-trim are best-effort so committed text is never dropped.
		if eff.convert {
			if run_conversion(s, true) == .None {
				if try_settle(s) == .None {
					_ = sync_prev_segs_from_display(s)
				}
			}
		} else {
			clear_session_segs(&s.prev_segs, s.allocator)
			if eff.request && !s.comp.live {
				populate_classic_cands(s)
			}
		}
		if run_cap_trim {
			_ = try_cap_trim(s, agg_eff)
		}
		return .None
	}

	if s.reading_bytes + len(utf8_bytes) > len(s.reading_buf) {
		return .Reading_Too_Long
	}

	if !eff.convert {
		raw_seg: Session_Segment
		if prepared_raw_seg != nil && s.comp.reading == 0 && prepared_raw_seg.end == n {
			raw_seg = prepared_raw_seg^
			prepared_raw_seg^ = Session_Segment{}
		} else {
			tmp_rd: [int(compose.MAX_READING) * 4]u8
			copy(tmp_rd[:s.reading_bytes], s.reading_buf[:s.reading_bytes])
			copy(tmp_rd[s.reading_bytes:s.reading_bytes + len(utf8_bytes)], utf8_bytes)
			seg, rerr := prepare_raw_kana_seg(s, string(tmp_rd[:s.reading_bytes + len(utf8_bytes)]), next_comp.reading, pend_n)
			if rerr != .None {
				return .Out_Of_Memory
			}
			raw_seg = seg
		}

		agg_eff.keep = eff.keep
		agg_eff.convert = agg_eff.convert || eff.convert
		agg_eff.request = agg_eff.request || eff.request
		agg_eff.cancel = agg_eff.cancel || eff.cancel
		agg_eff.close_list = agg_eff.close_list || eff.close_list
		agg_eff.pass = eff.pass

		s.comp = next_comp
		if next_kana_state != nil {
			s.kana_state = next_kana_state^
		}
		if s.comp.undo == 0 && !s.comp.undoing {
			strings.builder_reset(&s.last_commit_reading)
			strings.builder_reset(&s.last_commit_surface)
			s.last_commit_keys = {}
		}
		_ = append_reading_utf8(s, utf8_bytes, prev_reading)
		install_prepared_raw_seg(s, raw_seg)
		clear_pending_model(s)
		clear_scored_cands(s)
		s.scores_invalid_gen = 0
		s.raw_last_seg = false
		clear_session_segs(&s.prev_segs, s.allocator)
		if eff.request && !s.comp.live {
			populate_classic_cands(s)
		}
	} else if prepared_raw_seg != nil && s.comp.reading == 0 && prepared_raw_seg.end == n {
		// Post-sentence-end commit: start new live composition with the pre-allocated raw segment
		// and run live conversion best-effort so the committed sentence is never lost on OOM.
		raw_seg := prepared_raw_seg^
		prepared_raw_seg^ = Session_Segment{}

		agg_eff.keep = eff.keep
		agg_eff.convert = agg_eff.convert || eff.convert
		agg_eff.request = agg_eff.request || eff.request
		agg_eff.cancel = agg_eff.cancel || eff.cancel
		agg_eff.close_list = agg_eff.close_list || eff.close_list
		agg_eff.pass = eff.pass

		s.comp = next_comp
		if next_kana_state != nil {
			s.kana_state = next_kana_state^
		}
		if s.comp.undo == 0 && !s.comp.undoing {
			strings.builder_reset(&s.last_commit_reading)
			strings.builder_reset(&s.last_commit_surface)
			s.last_commit_keys = {}
		}
		_ = append_reading_utf8(s, utf8_bytes, 0)
		install_prepared_raw_seg(s, raw_seg)
		clear_pending_model(s)
		clear_scored_cands(s)
		s.scores_invalid_gen = 0
		s.raw_last_seg = false
		if run_conversion(s, true) == .None {
			if try_settle(s) == .None {
				_ = sync_prev_segs_from_display(s)
			}
		}
	} else {
		old_comp := s.comp
		old_kana := s.kana_state
		old_reading_bytes := s.reading_bytes
		old_raw_last := s.raw_last_seg
		old_invalid_gen := s.scores_invalid_gen

		s.comp = next_comp
		if next_kana_state != nil {
			s.kana_state = next_kana_state^
		}
		_ = append_reading_utf8(s, utf8_bytes, prev_reading)

		if cerr := run_conversion(s, true); cerr != .None {
			s.comp = old_comp
			s.kana_state = old_kana
			s.reading_bytes = old_reading_bytes
			_ = rebuild_rune_offs(s)
			s.raw_last_seg = old_raw_last
			s.scores_invalid_gen = old_invalid_gen
			return cerr
		}

		agg_eff.keep = eff.keep
		agg_eff.convert = agg_eff.convert || eff.convert
		agg_eff.request = agg_eff.request || eff.request
		agg_eff.cancel = agg_eff.cancel || eff.cancel
		agg_eff.close_list = agg_eff.close_list || eff.close_list
		agg_eff.pass = eff.pass

		if s.comp.undo == 0 && !s.comp.undoing {
			strings.builder_reset(&s.last_commit_reading)
			strings.builder_reset(&s.last_commit_surface)
			s.last_commit_keys = {}
		}
		clear_pending_model(s)
		clear_scored_cands(s)
		s.scores_invalid_gen = 0
		s.raw_last_seg = false
		if try_settle(s) == .None {
			_ = sync_prev_segs_from_display(s)
		}
	}

	if run_cap_trim {
		if allow_abort_on_oom {
			if terr := try_cap_trim(s, agg_eff); terr != .None do return terr
		} else {
			_ = try_cap_trim(s, agg_eff)
		}
	}
	return .None
}

// Flush pending romaji bytes into `compose` before Space/Enter/Commit/Resize/Direct-Kana.
@(private = "file")
flush_pending_into_compose :: proc(s: ^Session, agg_eff: ^compose.Effect, run_cap_trim := true) -> Error {
	if s.kana_state.pending_len == 0 {
		return .None
	}
	old_reading := s.comp.reading
	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	pend_bytes: [kana.MAX_PENDING]u8
	copy(pend_bytes[:pend_n], s.kana_state.pending[:pend_n])

	probe_kana := s.kana_state
	buf: [MAX_KANA_EMIT_BYTES]u8
	out_len, n_runes, kana_ok := kana_flush_state(s.kana_rules, s.kana_pool, &probe_kana, buf[:])
	if !kana_ok {
		return .Bad_Romaji
	}
	if n_runes > 0 {
		if n_runes > int(compose.MAX_READING) {
			return .Reading_Too_Long
		}
		probe_comp := s.comp
		peff := compose.type_kana(&probe_comp, u16(n_runes))
		if peff.pass || probe_comp.gen == s.comp.gen {
			return .None
		}
		old_decided := s.decided_mixed
		old_decided_n := s.decided_mixed_count
		decided_mixed_on_flush_pending(s, old_reading, probe_comp.reading, pend_bytes[:pend_n])
		if ferr := feed_kana_to_compose(s, buf[:out_len], n_runes, agg_eff, false, &probe_kana); ferr != .None {
			s.decided_mixed = old_decided
			s.decided_mixed_count = old_decided_n
			return ferr
		}
		if !s.step_started_new_comp {
			typed_keys_on_flush(s)
		}
		if decided_mixed_prune_invalid(s) && s.comp.live && s.comp.mode == .Edit && !s.comp.escaped && s.comp.reading > 0 {
			if run_conversion(s, false) == .None {
				_ = sync_prev_segs_from_display(s)
			}
		}
		if run_cap_trim {
			if terr := try_cap_trim(s, agg_eff); terr != .None do return terr
		}
		return .None
	}
	decided_mixed_on_flush_pending(s, old_reading, old_reading, nil)
	s.kana_state = probe_kana
	return .None
}

@(private = "package")
build_step_output :: proc(
	s: ^Session,
	eff: compose.Effect,
	pass: bool,
	erased_kana: u16 = 0,
	erased_pending: u8 = 0,
	restored_kana: u16 = 0,
) -> (Step_Output, Error) {
	use_mixed_preview := s.comp.mode == .Choose && s.mixed_span_preview && s.mixed_preview_len > 0
	use_whole_preview := !use_mixed_preview && s.comp.mode == .Choose && s.whole_comp_preview &&
		s.focused_cand >= 0 && s.focused_cand < len(s.seg_cands)
	marked_bytes := s.mixed_preview_len if use_mixed_preview else (len(s.seg_cands[s.focused_cand].surface) if use_whole_preview else display_segs_surface_bytes(s.display_segs[:]))
	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	marked_bytes += pend_n

	if marked_bytes > 0 {
		if rerr := reserve(&s.out_marked.buf, marked_bytes); rerr != .None {
			return Step_Output{}, .Out_Of_Memory
		}
	}
	if pend_n > 0 {
		if rerr := reserve(&s.out_pending.buf, pend_n); rerr != .None {
			return Step_Output{}, .Out_Of_Memory
		}
	}

	strings.builder_reset(&s.out_marked)
	if use_mixed_preview {
		if !append_builder_exact(&s.out_marked, string(s.mixed_preview_buf[:s.mixed_preview_len])) {
			strings.builder_reset(&s.out_marked)
			return Step_Output{}, .Out_Of_Memory
		}
	} else if use_whole_preview {
		if !append_builder_exact(&s.out_marked, s.seg_cands[s.focused_cand].surface) {
			strings.builder_reset(&s.out_marked)
			return Step_Output{}, .Out_Of_Memory
		}
	} else {
		for sg in s.display_segs {
			if !append_builder_exact(&s.out_marked, sg.surface) {
				strings.builder_reset(&s.out_marked)
				return Step_Output{}, .Out_Of_Memory
			}
		}
	}
	strings.builder_reset(&s.out_pending)
	if pend_n > 0 {
		pend_str := string(s.kana_state.pending[:pend_n])
		if !append_builder_exact(&s.out_pending, pend_str) || !append_builder_exact(&s.out_marked, pend_str) {
			strings.builder_reset(&s.out_pending)
			strings.builder_reset(&s.out_marked)
			return Step_Output{}, .Out_Of_Memory
		}
	}
	return Step_Output{
		inserted                = strings.to_string(s.out_inserted),
		inserted_reading        = strings.to_string(s.out_inserted_read),
		marked                  = strings.to_string(s.out_marked),
		reading                 = active_reading(s),
		pending                 = strings.to_string(s.out_pending),
		effect                  = eff,
		mode                    = s.comp.mode,
		gen                     = s.comp.gen,
		pass                    = pass,
		started_new_composition = s.step_started_new_comp,
		prefix_committed        = s.step_prefix_committed,
		auto_space              = s.step_auto_space,
		erased_kana             = erased_kana,
		erased_pending          = erased_pending,
		restored_kana           = restored_kana,
		path_ok_failures        = s.last_path_ok_fails,
	}, .None
}

@(private = "file")
begin_step :: proc(s: ^Session) {
	strings.builder_reset(&s.out_inserted)
	strings.builder_reset(&s.out_inserted_read)
	s.last_path_ok_fails = 0
	s.step_started_new_comp = false
	s.step_prefix_committed = false
	s.step_auto_space = false
	s.step_trim_cut = 0
}

// Move candidate focus to `cand_idx` while remaining in `.Choose` and update marked-text preview
// (used when pointer hover moves focus in the candidate panel).
session_focus_candidate :: proc(s: ^Session, cand_idx: int) -> (Step_Output, Error) {
	begin_step(s)
	if s.comp.secure {
		return build_step_output(s, compose.Effect{pass = true}, true)
	}
	if s.comp.mode != .Choose || len(s.seg_cands) == 0 {
		return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
	}
	if cand_idx < 0 || cand_idx >= len(s.seg_cands) {
		return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
	}
	s.choose_touched = true
	s.focused_cand = cand_idx
	sync_cand_scroll_to_focus(s)
	if err := preview_focused_candidate(s); err != .None {
		return Step_Output{}, err
	}
	return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
}

// Confirm candidate `cand_idx` while in `.Choose` without committing (digit or click; design 7.3).
session_choose :: proc(s: ^Session, cand_idx: int) -> (Step_Output, Error) {
	begin_step(s)
	if s.comp.secure {
		eff := compose.choose(&s.comp)
		return build_step_output(s, eff, true)
	}
	if s.comp.mode != .Choose {
		eff := compose.choose(&s.comp)
		return build_step_output(s, eff, false)
	}
	s.choose_touched = true
	session_clear_kana_list_decision(s)
	if len(s.seg_cands) > 0 && s.focused_seg >= 0 && s.focused_seg < len(s.display_segs) {
		idx := cand_idx
		if idx < 0 || idx >= len(s.seg_cands) {
			idx = s.focused_cand
		}
		if idx < 0 || idx >= len(s.seg_cands) {
			idx = 0
		}
		s.focused_cand = idx
		chosen_cand := s.seg_cands[idx]
		if chosen_cand.pair_form > 0 {
			if err := apply_paired_choice(s, int(chosen_cand.pair_form - 1)); err != .None {
				return Step_Output{}, err
			}
			eff := compose.choose(&s.comp)
			clear_seg_cands(s)
			s.english = {}
			if s.comp.live && s.comp.mode == .Edit {
				if err := sync_prev_segs_from_display(s); err != .None {
					return Step_Output{}, .Out_Of_Memory
				}
			}
			return build_step_output(s, eff, eff.pass)
		}
		if chosen_cand.span_end > chosen_cand.span_start {
			if err := apply_typed_span_choice(s, chosen_cand); err != .None {
				return Step_Output{}, err
			}
			eff := compose.choose(&s.comp)
			clear_seg_cands(s)
			s.english = {}
			if s.comp.live && s.comp.mode == .Edit {
				if err := sync_prev_segs_from_display(s); err != .None {
					return Step_Output{}, .Out_Of_Memory
				}
			}
			return build_step_output(s, eff, eff.pass)
		}
		if chosen_cand.whole_comp {
			if err := apply_whole_comp_choice(s, chosen_cand); err != .None {
				return Step_Output{}, err
			}
			eff := compose.choose(&s.comp)
			clear_seg_cands(s)
			s.english = {}
			if s.comp.live && s.comp.mode == .Edit {
				if err := sync_prev_segs_from_display(s); err != .None {
					return Step_Output{}, .Out_Of_Memory
				}
			}
			return build_step_output(s, eff, eff.pass)
		}
		if err := preview_focused_candidate(s); err != .None {
			return Step_Output{}, err
		}
		if s.words.by_word && s.words.count > 1 && s.comp.pending_insert == 0 {
			if err := pin_word(s); err != .None do return Step_Output{}, err
			if err := capture_pre_list_snapshot(s, s.focused_seg); err != .None do return Step_Output{}, err
			return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
		}
		sg := &s.display_segs[s.focused_seg]
		own_choice_note(s, chosen_cand)
		decided_mixed_remove_overlapping(s, sg.start, sg.end)
		if err := fix_display_word(s, sg); err != .None do return Step_Output{}, err
		sg.fixed = true
	}
	eff := compose.choose(&s.comp)
	clear_seg_cands(s)
	s.english = {}
	if s.comp.live && s.comp.mode == .Edit {
		if err := sync_prev_segs_from_display(s); err != .None {
			return Step_Output{}, .Out_Of_Memory
		}
	}
	return build_step_output(s, eff, eff.pass)
}

@(private = "file")
handle_char_key :: proc(s: ^Session, key: Key) -> (Step_Output, Error) {
	if key.jis_kana && (key.r == rune(kana.KANA_DAKUTEN) || key.r == rune(kana.KANA_HANDAKUTEN)) {
		eff, applied, err := apply_kana_voicing(s, key.r)
		if err != .None do return Step_Output{}, err
		if applied do return build_step_output(s, eff, false)
	}

	if s.comp.mode == .Choose && key.r >= '1' && key.r <= '9' && len(s.seg_cands) > 0 {
		idx, ok := session_digit_candidate(s, int(key.r - '0'))
		if ok {
			return session_choose(s, idx)
		}
		return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
	}

	agg := compose.Effect{}
	pre_raw_seg: Session_Segment
	has_pre_raw := false
	defer if has_pre_raw {
		free_session_seg(&pre_raw_seg, s.allocator)
	}
	did_sentence_commit := false
	pre_ascii_probed := false
	pre_ascii_state := kana.State{}
	pre_ascii_buf: [MAX_KANA_EMIT_BYTES]u8
	pre_ascii_len := 0
	pre_ascii_runes := 0
	pre_non_ascii_buf: [4]u8
	pre_non_ascii_len := 0

	should_sentence_rollover :: proc(s: ^Session, key: Key) -> bool {
		if !s.comp.live || s.comp.mode != .Edit || s.comp.escaped || s.kana_state.pending_len != 0 || !ends_with_sentence_end(s) {
			return false
		}
		if !s.kana_mode && key.latin != 0 {
			// Keep ASCII tokens containing `.` / `!` / `?` (e.g. `v1.2`, `3.14`, `127.0.0.1`,
			// `README.md`, `./run`, `../out`, `*.txt`, `a!=b`, `user@example.com`, `node.js`,
			// `main.odin`) inside one composition instead of splitting at punctuation.
			if key.r >= 0x21 && key.r <= 0x7E && !(key.r >= 'a' && key.r <= 'z') {
				return false
			}
			if s.comp.reading >= 2 {
				comma_r, _ := punctuation_pair(s.punctuation)
				prefix_bytes := int(s.rune_offs[s.comp.reading - 1])
				has_non_ascii := false
				for bi in 0 ..< min(prefix_bytes, s.reading_bytes) {
					b := s.reading_buf[bi]
					if b >= 0x80 {
						has_non_ascii = true
					} else if !(comma_r == ',' && b == ',') {
						return false
					}
				}
				if !has_non_ascii {
					return false
				}
			}
			// With active model, keep short single-identifier ASCII prefixes followed by `.`
			// (e.g. `node.js`, `main.odin`, `foo.bar`, `konbu.dict`) in one composition so the
			// model can judge the whole dotted token; longer Japanese sentences (`kyouhaiitenkidesu.`)
			// and `!`/`?` still roll over immediately.
			if !s.model_off && !s.typed.overflowed && !s.typed.prefix_trimmed &&
			   s.comp.reading >= 2 && s.comp.reading <= 6 &&
			   s.typed.count >= 2 && s.typed.entries[s.typed.count - 1].latin == '.' {
				all_ident := true
				for ti in 0 ..< s.typed.count - 1 {
					c := s.typed.entries[ti].latin
					is_id := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
						(c >= '0' && c <= '9') || c == '_' || c == '-'
					if !is_id {
						all_ident = false
						break
					}
				}
				if all_ident {
					return false
				}
			}
		}
		return true
	}

	if should_sentence_rollover(s, key) {
		open_at_end := session_open_brackets_at_end(s)
		// Prepare the next composition's tail segment and output buffers BEFORE committing
		// the sentence-ended composition so OOM never discards the committed text (LT2).
		if key.r >= 0 && key.r < 0x80 {
			pre_ascii_probed = true
			pre_ascii_state = s.kana_state
			kana_ok: bool
			pre_ascii_len, pre_ascii_runes, kana_ok = kana_feed_byte(s.kana_rules, s.kana_pool, &pre_ascii_state, u8(key.r), pre_ascii_buf[:])
			if !kana_ok {
				return Step_Output{}, .Bad_Romaji
			}
			pre_ascii_len = apply_punctuation_to_emit(s.punctuation, pre_ascii_buf[:pre_ascii_len])
			pre_ascii_len = apply_fitting_closing_bracket_to_emit(open_at_end, key, s.kana_mode, pre_ascii_buf[:], pre_ascii_len)
			pend_n := int(min(pre_ascii_state.pending_len, kana.MAX_PENDING))
			if pre_ascii_runes > 0 {
				if pre_ascii_runes > int(compose.MAX_READING) || pre_ascii_len > len(s.reading_buf) {
					return Step_Output{}, .Reading_Too_Long
				}
				seg, perr := prepare_raw_kana_seg(s, string(pre_ascii_buf[:pre_ascii_len]), u16(pre_ascii_runes), pend_n)
				if perr != .None do return Step_Output{}, .Out_Of_Memory
				pre_raw_seg = seg
				has_pre_raw = true
			} else if pend_n > 0 {
				if rerr := reserve(&s.out_marked.buf, pend_n); rerr != .None do return Step_Output{}, .Out_Of_Memory
				if rerr := reserve(&s.out_pending.buf, pend_n); rerr != .None do return Step_Output{}, .Out_Of_Memory
			}
		} else {
			rbuf, rlen := encode_direct_char(key, s.punctuation)
			rlen = apply_fitting_closing_bracket_to_emit(open_at_end, key, s.kana_mode, rbuf[:], rlen)
			if rlen > 0 {
				copy(pre_non_ascii_buf[:rlen], rbuf[:rlen])
				pre_non_ascii_len = rlen
				seg, perr := prepare_raw_kana_seg(s, string(pre_non_ascii_buf[:rlen]), 1, 0)
				if perr != .None do return Step_Output{}, .Out_Of_Memory
				pre_raw_seg = seg
				has_pre_raw = true
			}
		}

		teff, terr := commit_prefix_boundary(s, s.comp.reading, true)
		if terr != .None do return Step_Output{}, terr
		agg.insert += teff.insert
		agg.cancel = agg.cancel || teff.cancel
		if teff.insert > 0 {
			s.step_started_new_comp = true
			did_sentence_commit = true
		}
	}

	if key.r >= 0 && key.r < 0x80 {
		b := u8(key.r)
		if s.comp.mode == .Convert || s.comp.mode == .Choose {
			probe_state := s.kana_state
			out_buf: [MAX_KANA_EMIT_BYTES]u8
			out_len, n_runes, kana_ok := kana_feed_byte(s.kana_rules, s.kana_pool, &probe_state, b, out_buf[:])
			if !kana_ok {
				return Step_Output{}, .Bad_Romaji
			}
			out_len = apply_punctuation_to_emit(s.punctuation, out_buf[:out_len])
			choose_open := session_open_brackets_at_end(s)
			if s.comp.mode == .Choose && s.whole_comp_preview &&
			   s.focused_cand >= 0 && s.focused_cand < len(s.seg_cands) {
				choose_open = bracket_stack_advance(s.left_brackets, s.seg_cands[s.focused_cand].surface)
			}
			out_len = apply_fitting_closing_bracket_to_emit(choose_open, key, s.kana_mode, out_buf[:], out_len)
			if n_runes > 0 {
				probe_comp := s.comp
				peff := compose.type_kana(&probe_comp, u16(n_runes))
				if !peff.pass && probe_comp.gen != s.comp.gen {
					if ferr := feed_kana_to_compose(s, out_buf[:out_len], n_runes, &agg, true, &probe_state, nil, true, is_closing_punct_rune(key.r)); ferr != .None {
						return Step_Output{}, ferr
					}
				} else {
					agg.keep = s.comp.reading
				}
			} else {
				next_comp := s.comp
				feff := compose.finish(&next_comp)
				if feff.insert > 0 {
					pend_n := int(min(probe_state.pending_len, kana.MAX_PENDING))
					if pend_n > 0 {
						if rerr := reserve(&s.out_marked.buf, pend_n); rerr != .None do return Step_Output{}, .Out_Of_Memory
						if rerr := reserve(&s.out_pending.buf, pend_n); rerr != .None do return Step_Output{}, .Out_Of_Memory
					}
					session_guard_before_commit(s)
					next_closing := is_closing_punct_rune(key.r)
					if s.comp.mode == .Choose && s.mixed_span_preview && s.mixed_preview_len > 0 {
						mixed := string(s.mixed_preview_buf[:s.mixed_preview_len])
						append_sp := commit_should_append_space(s, 0, mixed, true, !next_closing)
						if _, _, serr := stage_prefix_text(s, 0, false, true, false, mixed, active_reading(s), append_sp); serr != .None {
							return Step_Output{}, .Out_Of_Memory
						}
					} else if s.comp.mode == .Choose && s.whole_comp_preview &&
					   s.focused_cand >= 0 && s.focused_cand < len(s.seg_cands) {
						wc := s.seg_cands[s.focused_cand]
						is_wt := wc.pair_form == 0 && (wc.kind == .Halfwidth_Ascii || wc.typed_slot != .None)
						append_sp := commit_should_append_space(s, 0, wc.surface, is_wt, !next_closing)
						if _, _, serr := stage_prefix_text(s, 0, false, true, false, wc.surface, active_reading(s), append_sp); serr != .None {
							return Step_Output{}, .Out_Of_Memory
						}
					} else {
						append_sp := commit_should_append_space(s, feff.insert, "", false, !next_closing)
						if _, _, serr := stage_prefix_text(s, feff.insert, false, true, false, "", "", append_sp); serr != .None {
							return Step_Output{}, .Out_Of_Memory
						}
					}
					s.comp = next_comp
					s.kana_state = probe_state
					agg.insert += feff.insert
					agg.cancel = agg.cancel || feff.cancel
					agg.close_list = agg.close_list || feff.close_list
					clear_active_composition_buffers(s)
					s.step_started_new_comp = true
					if !s.staged_commits && s.comp.pending_insert > 0 {
						_ = session_commit_done(s, .Confirmed)
					}
				} else {
					agg.keep = s.comp.reading
				}
			}
			return build_step_output(s, agg, agg.pass)
		}

		out_buf: [MAX_KANA_EMIT_BYTES]u8
		probe_state: kana.State
		out_len: int
		n_runes: int
		if pre_ascii_probed {
			probe_state = pre_ascii_state
			out_len = pre_ascii_len
			n_runes = pre_ascii_runes
			copy(out_buf[:out_len], pre_ascii_buf[:out_len])
		} else {
			probe_state = s.kana_state
			kana_ok: bool
			out_len, n_runes, kana_ok = kana_feed_byte(s.kana_rules, s.kana_pool, &probe_state, b, out_buf[:])
			if !kana_ok {
				return Step_Output{}, .Bad_Romaji
			}
			out_len = apply_punctuation_to_emit(s.punctuation, out_buf[:out_len])
			out_len = apply_fitting_closing_bracket_to_emit(session_open_brackets_at_end(s), key, s.kana_mode, out_buf[:], out_len)
		}
		if n_runes > 0 {
			probe_comp := s.comp
			peff := compose.type_kana(&probe_comp, u16(n_runes))
			if !peff.pass && probe_comp.gen != s.comp.gen {
				had_trail_mixed := !did_sentence_commit && has_trailing_pending_mixed_span(s)
				old_decided := s.decided_mixed
				old_decided_n := s.decided_mixed_count
				if had_trail_mixed {
					old_reading := s.comp.reading
					pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
					pend_bytes: [kana.MAX_PENDING]u8
					copy(pend_bytes[:pend_n], s.kana_state.pending[:pend_n])
					if flushed_r, indep := trailing_pending_flushed_runes(s, b); indep && flushed_r > 0 {
						decided_mixed_on_flush_pending(s, old_reading, old_reading + flushed_r, pend_bytes[:pend_n])
					} else {
						_ = decided_mixed_drop_trailing_pending(s)
					}
					clear_last_cands(s)
					reset(s.eng)
				}
				prep_ptr: ^Session_Segment = &pre_raw_seg if (did_sentence_commit && has_pre_raw) else nil
				if ferr := feed_kana_to_compose(s, out_buf[:out_len], n_runes, &agg, true, &probe_state, prep_ptr, !did_sentence_commit); ferr != .None {
					if had_trail_mixed {
						s.decided_mixed = old_decided
						s.decided_mixed_count = old_decided_n
						reset(s.eng)
					}
					return Step_Output{}, ferr
				}
				if prep_ptr != nil && pre_raw_seg.reading == "" && pre_raw_seg.surface == "" {
					has_pre_raw = false
				}
			} else {
				agg.keep = s.comp.reading
			}
		} else {
			pend_n := int(min(probe_state.pending_len, kana.MAX_PENDING))
			if !did_sentence_commit {
				if rerr := reserve(&s.out_marked.buf, display_segs_surface_bytes(s.display_segs[:]) + pend_n); rerr != .None {
					return Step_Output{}, .Out_Of_Memory
				}
				if pend_n > 0 {
					if rerr := reserve(&s.out_pending.buf, pend_n); rerr != .None {
						return Step_Output{}, .Out_Of_Memory
					}
				}
			}
			if probe_state.pending_len > 0 || s.comp.undo > 0 || s.comp.undoing || s.comp.pending_undo {
				_ = compose.cancel_undo(&s.comp)
				strings.builder_reset(&s.last_commit_reading)
				strings.builder_reset(&s.last_commit_surface)
				s.last_commit_keys = {}
			}
			peff := compose.pending_edit(&s.comp)
			clear_pending_model(s)
			clear_scored_cands(s)
			s.kana_state = probe_state
			agg.keep = peff.keep
			agg.cancel = agg.cancel || peff.cancel
			agg.pass = peff.pass
		}
		return build_step_output(s, agg, agg.pass)
	}

	if did_sentence_commit {
		if pre_non_ascii_len > 0 {
			prep_ptr: ^Session_Segment = &pre_raw_seg if has_pre_raw else nil
			if ferr := feed_kana_to_compose(s, pre_non_ascii_buf[:pre_non_ascii_len], 1, &agg, true, nil, prep_ptr, false); ferr != .None {
				return Step_Output{}, ferr
			}
			if prep_ptr != nil && pre_raw_seg.reading == "" && pre_raw_seg.surface == "" {
				has_pre_raw = false
			}
		}
		return build_step_output(s, agg, agg.pass)
	}

	rbuf, rlen := encode_direct_char(key, s.punctuation)
	direct_open := session_open_brackets_at_end(s)
	if s.comp.mode == .Choose && s.whole_comp_preview &&
	   s.focused_cand >= 0 && s.focused_cand < len(s.seg_cands) {
		direct_open = bracket_stack_advance(s.left_brackets, s.seg_cands[s.focused_cand].surface)
	}
	rlen = apply_fitting_closing_bracket_to_emit(direct_open, key, s.kana_mode, rbuf[:], rlen)
	if s.kana_state.pending_len > 0 {
		had_trail_mixed := has_trailing_pending_mixed_span(s)
		old_reading := s.comp.reading
		pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
		pend_bytes: [kana.MAX_PENDING]u8
		copy(pend_bytes[:pend_n], s.kana_state.pending[:pend_n])

		probe_kana := s.kana_state
		fbuf: [MAX_KANA_EMIT_BYTES]u8
		flen, f_runes, kana_ok := kana_flush_state(s.kana_rules, s.kana_pool, &probe_kana, fbuf[:])
		if !kana_ok {
			return Step_Output{}, .Bad_Romaji
		}
		comb_buf: [MAX_KANA_EMIT_BYTES + 4]u8
		copy(comb_buf[:flen], fbuf[:flen])
		comb_len := flen
		comb_runes := f_runes
		if rlen > 0 {
			copy(comb_buf[comb_len:comb_len + rlen], rbuf[:rlen])
			comb_len += rlen
			comb_runes += 1
		}
		if comb_runes > 0 {
			old_decided := s.decided_mixed
			old_decided_n := s.decided_mixed_count
			if had_trail_mixed {
				if f_runes > 0 {
					decided_mixed_on_flush_pending(s, old_reading, old_reading + u16(f_runes), pend_bytes[:pend_n])
				} else {
					_ = decided_mixed_drop_trailing_pending(s)
				}
				clear_last_cands(s)
				reset(s.eng)
			}
			if ferr := feed_kana_to_compose(s, comb_buf[:comb_len], comb_runes, &agg, true, &probe_kana); ferr != .None {
				if had_trail_mixed {
					s.decided_mixed = old_decided
					s.decided_mixed_count = old_decided_n
					reset(s.eng)
				}
				return Step_Output{}, ferr
			}
		} else {
			if had_trail_mixed {
				_ = decided_mixed_drop_trailing_pending(s)
			}
			s.kana_state = probe_kana
		}
	} else if rlen > 0 {
		if ferr := feed_kana_to_compose(s, rbuf[:rlen], 1, &agg, true, nil, nil, true, is_closing_punct_rune(key.r)); ferr != .None {
			return Step_Output{}, ferr
		}
	}
	return build_step_output(s, agg, agg.pass)
}

@(private = "file")
handle_backspace_key :: proc(s: ^Session) -> (Step_Output, Error) {
	if s.kana_state.pending_len > 0 {
		old_kana := s.kana_state
		old_comp := s.comp
		old_decided := s.decided_mixed
		old_decided_n := s.decided_mixed_count

		er := kana.erase(s.kana_state)
		s.kana_state = er.next
		peff := compose.pending_edit(&s.comp)
		if decided_mixed_drop_trailing_pending(s) {
			clear_last_cands(s)
			reset(s.eng)
			s.scores_invalid_gen = 0
			if s.comp.reading > 0 {
				if !s.comp.live {
					if rerr := set_raw_kana_display(s); rerr != .None {
						s.kana_state = old_kana
						s.comp = old_comp
						s.decided_mixed = old_decided
						s.decided_mixed_count = old_decided_n
						return Step_Output{}, .Out_Of_Memory
					}
					clear_session_segs(&s.prev_segs, s.allocator)
				} else {
					if cerr := run_conversion(s, false); cerr != .None {
						s.kana_state = old_kana
						s.comp = old_comp
						s.decided_mixed = old_decided
						s.decided_mixed_count = old_decided_n
						return Step_Output{}, cerr
					}
					_ = sync_prev_segs_from_display(s)
				}
			}
		}
		clear_pending_model(s)
		clear_scored_cands(s)
		if s.comp.undo == 0 && !s.comp.undoing {
			strings.builder_reset(&s.last_commit_reading)
			strings.builder_reset(&s.last_commit_surface)
			s.last_commit_keys = {}
		}
		return build_step_output(s, peff, peff.pass, 0, 1)
	}
	if s.comp.mode == .Empty {
		eff := compose.erase(&s.comp)
		return build_step_output(s, eff, eff.pass)
	}
	eff := compose.erase(&s.comp)
	if eff.close_list {
		clear_seg_cands(s)
	}
	clear_pending_model(s)
	clear_scored_cands(s)
	clear_last_cands(s)
	s.scores_invalid_gen = 0

	new_len := s.comp.reading
	s.reading_bytes = int(s.rune_offs[new_len])
	choice_note_buf_truncate(&s.choice.notes, new_len)
	decided_mixed_on_backspace(s, new_len)
	reset(s.eng)

	if s.comp.mode == .Empty {
		clear_active_composition_buffers(s)
		return build_step_output(s, eff, false, 1, 0)
	}

	// Keep the settled boundary aligned to intact settled segment boundaries when backspacing shrinks a settled segment.
	if s.settled_end > new_len {
		rolled: u16 = 0
		keep_cnt := 0
		src := s.settled_segs[:] if len(s.settled_segs) > 0 else s.display_segs[:]
		for sg, idx in src {
			if sg.end <= new_len && sg.end <= s.settled_end {
				rolled = sg.end
				keep_cnt = idx + 1
			} else {
				break
			}
		}
		s.settled_end = rolled
		for len(s.settled_segs) > keep_cnt {
			last_i := len(s.settled_segs) - 1
			free_session_seg(&s.settled_segs[last_i], s.allocator)
			pop(&s.settled_segs)
		}
	}

	ci := 0
	for ci < len(s.constraints) {
		if s.constraints[ci].end > new_len {
			if s.constraints[ci].value != "" do delete(s.constraints[ci].value, s.allocator)
			ordered_remove(&s.constraints, ci)
		} else {
			ci += 1
		}
	}

	s.raw_last_seg = true
	if !s.comp.live {
		if rerr := set_raw_kana_display(s); rerr != .None do return Step_Output{}, .Out_Of_Memory
		clear_session_segs(&s.prev_segs, s.allocator)
	} else {
		if len(s.display_segs) > 0 {
			last_idx := len(s.display_segs) - 1
			if s.display_segs[last_idx].start >= new_len {
				free_session_seg(&s.display_segs[last_idx], s.allocator)
				pop(&s.display_segs)
			}
		}
		if len(s.display_segs) > 0 {
			last_idx := len(s.display_segs) - 1
			sg := &s.display_segs[last_idx]
			shrunk := sg.end != new_len
			sg.end = new_len
			seg_rd := string(s.reading_buf[s.rune_offs[sg.start]:s.rune_offs[sg.end]])
			rc, rerr := strings.clone(seg_rd, s.allocator)
			if rerr != .None do return Step_Output{}, .Out_Of_Memory
			if sg.reading != "" do delete(sg.reading, s.allocator)
			sg.reading = rc
			if shrunk || !sg.fixed {
				sc, serr := strings.clone(seg_rd, s.allocator)
				if serr != .None do return Step_Output{}, .Out_Of_Memory
				if sg.surface != "" do delete(sg.surface, s.allocator)
				sg.surface = sc
				sg.fixed = false
				sg.search_mark = false
				sg.model_covered = false
				sg.unchanged_count = 0
			}
		} else {
			if rerr := set_raw_kana_display(s); rerr != .None do return Step_Output{}, .Out_Of_Memory
		}
		clear_session_segs(&s.prev_segs, s.allocator)
		if len(s.display_segs) > 1 {
			for i in 0 ..< len(s.display_segs) - 1 {
				cl, err := clone_session_seg(s.display_segs[i], s.allocator)
				if err != .None do return Step_Output{}, .Out_Of_Memory
				if _, aerr := append(&s.prev_segs, cl); aerr != .None {
					free_session_seg(&cl, s.allocator)
					return Step_Output{}, .Out_Of_Memory
				}
			}
		}
	}
	if s.focused_seg >= len(s.display_segs) {
		s.focused_seg = max(0, len(s.display_segs) - 1)
	}
	return build_step_output(s, eff, false, 1, 0)
}

@(private = "file")
handle_space_key :: proc(s: ^Session, by_word := false) -> (Step_Output, Error) {
	agg := compose.Effect{}
	was_english_visible := s.english.visible
	was_pair_visible := s.english.pair_visible
	if s.english.visible {
		s.english.visible = false
		s.english.pair_visible = false
	}
	pre_flush_gen := s.comp.gen
	pre_flush_kana_decided := s.kana_list_decided && s.kana_list_gen == pre_flush_gen &&
		(was_english_visible || !(s.kana_state.pending_len == 1 && s.kana_state.pending[0] == 'n'))
	if s.kana_state.pending_len > 0 {
		if ferr := flush_pending_into_compose(s, &agg); ferr != .None do return Step_Output{}, ferr
		if s.english.count > 0 {
			s.english.reading[s.english.count - 1] = s.comp.reading
			s.english.pending[s.english.count - 1] = s.kana_state.pending_len
		}
		if agg.insert == 0 && pre_flush_kana_decided {
			s.kana_list_gen = s.comp.gen
		}
	}
	if s.comp.mode == .Empty {
		// If flushing pending romaji triggered a hard-cap commit that consumed the whole composition,
		// retain the aggregate commit effect and consume Space instead of passing it through (LT12).
		if agg.insert > 0 {
			return build_step_output(s, agg, false)
		}
		eff := compose.space(&s.comp)
		return build_step_output(s, eff, eff.pass)
	}
	already_committed := agg.insert > 0
	prev_mode := s.comp.mode
	was_escaped := s.comp.escaped
	fpos, has_fpos := focused_reading_pos(s)
	eff := compose.space(&s.comp)
	agg.keep = eff.keep
	agg.convert = agg.convert || eff.convert
	agg.apply = agg.apply || (eff.apply && s.has_pending_model)
	agg.cancel = agg.cancel || eff.cancel

	if prev_mode == .Edit && s.comp.live {
		applied := false
		if eff.apply && s.has_pending_model {
			aok, aerr := apply_pending_model_to_display(s)
			if aerr != .None {
				if !already_committed do return Step_Output{}, aerr
			} else {
				applied = aok
			}
		}
		if !applied && (len(s.display_segs) == 0 || s.raw_last_seg || s.comp.reading == 1 || was_escaped || !display_segs_valid(s, s.display_segs[:])) {
			s.raw_last_seg = false
			if cerr := run_conversion(s, false); cerr != .None {
				if !already_committed do return Step_Output{}, cerr
			}
		}
		s.english.restore_visible = was_english_visible
		s.english.restore_pair = was_pair_visible
		s.choose_touched = false
		s.kana_list_reordered = false
		resolve_focused_seg(s, fpos, has_fpos)
		if oerr := open_seg_candidate_list(s, by_word); oerr != .None {
			if !already_committed do return Step_Output{}, oerr
		}
	} else if prev_mode == .Edit && !s.comp.live {
		applied := false
		if eff.apply && s.has_pending_model {
			aok, aerr := apply_pending_model_to_display(s)
			if aerr != .None {
				if !already_committed do return Step_Output{}, aerr
			} else {
				applied = aok
			}
		}
		if !applied {
			if cerr := run_conversion(s, false); cerr != .None {
				if !already_committed do return Step_Output{}, cerr
			}
		}
		resolve_focused_seg(s, fpos, has_fpos)
	} else if prev_mode == .Convert {
		if eff.apply && s.has_pending_model {
			aok, aerr := apply_pending_model_to_display(s)
			if aerr != .None {
				if !already_committed do return Step_Output{}, aerr
			} else if !aok && !display_segs_valid(s, s.display_segs[:]) {
				if cerr := run_conversion(s, false); cerr != .None {
					if !already_committed do return Step_Output{}, cerr
				}
			}
		}
		s.choose_touched = false
		s.kana_list_reordered = false
		resolve_focused_seg(s, fpos, has_fpos)
		if oerr := open_seg_candidate_list(s, by_word); oerr != .None {
			if !already_committed do return Step_Output{}, oerr
		}
	} else if prev_mode == .Choose {
		if len(s.seg_cands) > 0 {
			s.choose_touched = true
			s.words.preview = true
			s.focused_cand = (s.focused_cand + 1) % len(s.seg_cands)
			sync_cand_scroll_to_focus(s)
			if perr := preview_focused_candidate(s); perr != .None {
				if !already_committed do return Step_Output{}, perr
			}
		}
	}
	return build_step_output(s, agg, false)
}

@(private = "file")
handle_escape_key :: proc(s: ^Session) -> (Step_Output, Error) {
	erased_pend := s.kana_state.pending_len
	s.kana_state = kana.State{}
	if s.comp.mode == .Empty {
		if erased_pend > 0 {
			s.typed = {}
			return build_step_output(s, compose.Effect{}, false, 0, erased_pend)
		}
		eff := compose.escape(&s.comp)
		return build_step_output(s, eff, eff.pass)
	}
	if erased_pend > 0 {
		typed_keys_drop_pending(s)
	}
	prev_mode := s.comp.mode
	prev_reading := s.comp.reading
	if prev_mode == .Choose {
		s.whole_comp_preview = false
		s.mixed_span_preview = false
		if rerr := restore_pre_list_snapshot(s); rerr != .None do return Step_Output{}, rerr
	}
	eff := compose.escape(&s.comp)
	if eff.close_list {
		clear_seg_cands(s)
	}
	if prev_mode == .Choose {
		s.choose_touched = false
		restore_en := (s.english.matched || s.english.kana_decide || s.english.restore_pair) && s.english.restore_visible
		restore_pr := restore_en && s.english.restore_pair
		s.english.restore_visible = false
		s.english.restore_pair = false
		s.english.visible = restore_en
		s.english.pair_visible = restore_pr
		out, oerr := build_step_output(s, eff, false, 0, erased_pend)
		if oerr == .None && s.english.visible {
			out.marked = english_word(s)
		}
		return out, oerr
	}
	s.english = {}
	session_clear_kana_list_decision(s)
	if s.comp.mode == .Empty {
		clear_active_composition_buffers(s)
		return build_step_output(s, eff, false, prev_reading, erased_pend)
	}
	clear_constraints(&s.constraints, s.allocator)
	decided_mixed_clear(s)
	own_choice_drop_notes(s)
	clear_pending_model(s)
	clear_scored_cands(s)
	clear_session_segs(&s.prev_segs, s.allocator)
	clear_session_segs(&s.settled_segs, s.allocator)
	s.settled_end = 0
	s.scores_invalid_gen = 0
	s.raw_last_seg = false
	if rerr := set_raw_kana_display(s); rerr != .None do return Step_Output{}, .Out_Of_Memory
	return build_step_output(s, eff, false, 0, erased_pend)
}

@(private = "file")
handle_horiz_key :: proc(s: ^Session, key: Key) -> (Step_Output, Error) {
	if s.comp.mode == .Empty && s.kana_state.pending_len == 0 {
		return build_step_output(s, compose.Effect{pass = true}, true)
	}
	agg := compose.Effect{keep = s.comp.reading}
	if s.comp.mode == .Choose {
		s.choose_touched = true
	}
	if .Shift in key.mods {
		// Disallow resize in raw-kana Edit (classic Edit or escaped live Edit) and when no composition exists.
		if s.comp.mode == .Empty || (s.comp.mode == .Edit && (!s.comp.live || s.comp.escaped)) {
			return build_step_output(s, agg, false)
		}
		if s.kana_state.pending_len > 0 {
			if ferr := flush_pending_into_compose(s, &agg); ferr != .None do return Step_Output{}, ferr
		}
		already_committed := agg.insert > 0
		if len(s.display_segs) == 0 {
			return build_step_output(s, agg, false)
		}
		if s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
			s.focused_seg = 0
		}
		old_start := s.display_segs[s.focused_seg].start
		old_end := s.display_segs[s.focused_seg].end
		// Disallow resizing inside or across the settled prefix.
		if old_start < s.settled_end || old_end <= s.settled_end {
			return build_step_output(s, agg, false)
		}
		m := min(len(s.display_segs), int(segs.MAX_SEGMENTS))
		core_arr: [segs.MAX_SEGMENTS]segs.Segment
		for i in 0 ..< m {
			core_arr[i] = segs.Segment{start = s.display_segs[i].start, end = s.display_segs[i].end}
		}
		delta := i16(-1) if key.kind == .Left else i16(1)
		rr := segs.resize(core_arr[:m], u32(m), u32(s.focused_seg), delta, s.comp.reading)
		if rr.ok && rr.start >= s.settled_end {
			// Reject expanding into a separately fixed segment to the right (LT6).
			if rr.new_end > old_end {
				for c in s.constraints {
					if c.value != "" && c.start >= old_end && c.start < rr.new_end {
						return build_step_output(s, agg, false)
					}
				}
			}
			clear_pending_model(s)
			clear_scored_cands(s)
			clear_pre_list_snapshot(s)
			session_clear_kana_list_decision(s)
			s.scores_invalid_gen = s.comp.gen
			agg.cancel = true
			agg.request = false
			// Remove only constraints invalidated by [rr.start, max(old_end, rr.new_end)),
			// preserving disjoint fixed surfaces and metadata to both the left and right (LT6).
			touch_end := max(old_end, rr.new_end)
			choice_note_buf_drop_overlapping(&s.choice.notes, rr.start, touch_end)
			decided_mixed_remove_overlapping(s, rr.start, touch_end)
			ci := 0
			for ci < len(s.constraints) {
				c := s.constraints[ci]
				if c.start < touch_end && rr.start < c.end {
					if c.value != "" do delete(c.value, s.allocator)
					ordered_remove(&s.constraints, ci)
				} else {
					ci += 1
				}
			}
			if uerr := upsert_constraint(s, rr.start, rr.new_end, ""); uerr != .None {
				if !already_committed do return Step_Output{}, .Out_Of_Memory
				return build_step_output(s, agg, false)
			}
			s.raw_last_seg = false
			if cerr := run_conversion(s, false); cerr != .None {
				if !already_committed do return Step_Output{}, cerr
				return build_step_output(s, agg, false)
			}
			for i in 0 ..< len(s.display_segs) {
				if s.display_segs[i].start == rr.start {
					s.focused_seg = i
					break
				}
			}
			if s.comp.mode == .Choose {
				s.whole_comp_preview = false
				s.mixed_span_preview = false
				if oerr := open_seg_candidate_list(s); oerr != .None {
					if !already_committed do return Step_Output{}, oerr
				}
			} else if s.comp.live && s.comp.mode == .Edit {
				if perr := sync_prev_segs_from_display(s); perr != .None {
					if !already_committed do return Step_Output{}, .Out_Of_Memory
				}
			}
		}
		return build_step_output(s, agg, false)
	}
	if len(s.display_segs) > 0 {
		if s.word_navigation && s.comp.mode == .Choose && .Option in key.mods && !s.words.by_word {
			if s.whole_comp_preview || s.mixed_span_preview {
				s.whole_comp_preview = false
				s.mixed_span_preview = false
				s.words.preview = false
				if err := restore_pre_list_snapshot(s); err != .None do return Step_Output{}, err
			} else if s.words.preview {
				if err := pin_word(s); err != .None do return Step_Output{}, err
			} else if err := restore_pre_list_snapshot(s); err != .None do return Step_Output{}, err
			if err := open_seg_candidate_list(s, true); err != .None do return Step_Output{}, err
		}
		new_seg := s.focused_seg
		if key.kind == .Left && s.focused_seg > 0 {
			new_seg = s.focused_seg - 1
		} else if key.kind == .Right && s.focused_seg + 1 < len(s.display_segs) {
			new_seg = s.focused_seg + 1
		}
		if new_seg != s.focused_seg {
			if s.comp.mode == .Choose && s.words.count > 1 {
				if err := move_word(s, new_seg); err != .None do return Step_Output{}, err
				return build_step_output(s, agg, false)
			}
			if s.comp.mode == .Choose {
				s.whole_comp_preview = false
				s.mixed_span_preview = false
				if rerr := restore_pre_list_snapshot(s); rerr != .None do return Step_Output{}, rerr
			}
			s.focused_seg = new_seg
			if s.comp.mode == .Choose {
				if oerr := open_seg_candidate_list(s); oerr != .None do return Step_Output{}, oerr
			}
		} else if s.comp.mode == .Choose && (s.whole_comp_preview || s.mixed_span_preview) {
			// Pressing Left at segment 0 while a whole-composition or span preview hides the Japanese
			// segments returns to the Japanese segments without loss, focusing segment 0's
			// best Japanese candidate.
			s.whole_comp_preview = false
			s.mixed_span_preview = false
			s.words.preview = false
			if rerr := restore_pre_list_snapshot(s); rerr != .None do return Step_Output{}, rerr
			if serr := capture_pre_list_snapshot(s, s.focused_seg); serr != .None do return Step_Output{}, serr
			for c, ci in s.seg_cands {
				if !c.whole_comp && c.span_end == c.span_start {
					s.focused_cand = ci
					break
				}
			}
			sync_cand_scroll_to_focus(s)
		}
	}
	return build_step_output(s, agg, false)
}

// Process one key event in the typing session (design 5.1, 7.1, 7.2, 7.3).
session_key :: proc(s: ^Session, key: Key) -> (Step_Output, Error) {
	begin_step(s)
	joiners := s.adjacent_kana_joiners
	if s.comp.mode == .Empty do s.adjacent_kana_joiners = {}

	if s.comp.secure {
		return build_step_output(s, compose.Effect{pass = true}, true)
	}

	if key.kind == .Pass_Mod || ((.Command in key.mods || .Control in key.mods) && key.kind != .Undo && key.kind != .Take_Prediction && !(key.kind == .Backspace && .Control in key.mods)) {
		session_predict_clear(s)
		agg := compose.Effect{}
		line_break := key.r == '\n' || key.r == '\r'
		if ferr := finalize_whole_commit(s, .Pass_Mod, &agg, line_break); ferr != .None do return Step_Output{}, ferr
		if line_break {
			s.left_brackets = {}
		}
		agg.pass = true
		return build_step_output(s, agg, true)
	}

	eff_kind := key.kind
	if key.kind == .Backspace && .Control in key.mods {
		eff_kind = .Undo
	}

	// Dismiss prediction state immediately on every key except Take_Prediction.
	// On Char in Edit, the host refreshes user-dictionary predictions synchronously right after `session_key`.
	if eff_kind != .Take_Prediction {
		session_predict_clear(s)
	}

	if eff_kind != .Char && eff_kind != .Backspace && eff_kind != .Enter && eff_kind != .Commit &&
	   eff_kind != .Space && eff_kind != .Escape && eff_kind != .Take_Prediction &&
	   !(s.comp.mode == .Choose && (eff_kind == .Up || eff_kind == .Down || eff_kind == .Page_Up || eff_kind == .Page_Down)) {
		was_en_vis := s.english.visible
		s.english = {}
		if was_en_vis && s.decided_mixed_count > 0 && s.comp.live && s.comp.mode == .Edit &&
		   !s.comp.escaped && s.comp.reading > 0 && !s.raw_last_seg {
			if run_conversion(s, false) == .None {
				_ = sync_prev_segs_from_display(s)
			}
		}
	}
	switch eff_kind {
	case .Char, .Backspace:
		fresh := s.comp.mode == .Empty && s.kana_state.pending_len == 0
		pre_mode := s.comp.mode
		pre_reading := s.comp.reading
		pre_pending := s.kana_state.pending_len
		pre_gen := s.comp.gen
		pre_pending_insert := s.comp.pending_insert
		pre_english_visible := s.english.visible
		out: Step_Output
		err: Error
		if eff_kind == .Char {
			if fresh && !s.comp.secure {
				own_choice_before_new_comp(s)
			}
			out, err = handle_char_key(s, key)
		} else {
			out, err = handle_backspace_key(s)
		}
		if err == .None && !(eff_kind == .Char && pre_mode == .Choose && !out.started_new_composition) {
			if s.comp.gen != pre_gen {
				session_clear_kana_list_decision(s)
			}
			if eff_kind == .Char {
				typed_keys_record_char(s, key, fresh, pre_reading, pre_pending, pre_gen, pre_pending_insert, joiners, &out)
			} else {
				typed_keys_on_backspace(s)
			}
			pruned_mixed := decided_mixed_prune_invalid(s)
			english_after_edit(s, key, fresh, &out)
			// When a whole-composition mixed decision (`english.visible`) drops back to normal Edit
			// without changing `comp.reading` (e.g. typing a pending consonant), resync `display_segs`
			// so `decided_mixed` and `display_segs` remain consistent.
			need_mixed_resync := (pruned_mixed || (pre_english_visible && !s.english.visible && s.decided_mixed_count > 0 && s.comp.reading == pre_reading && !s.raw_last_seg))
			if need_mixed_resync && s.comp.live && s.comp.mode == .Edit && !s.comp.escaped && s.comp.reading > 0 {
				if run_conversion(s, false) == .None {
					_ = sync_prev_segs_from_display(s)
				}
				if rebuilt, rerr := build_step_output(s, out.effect, out.pass, out.erased_kana, out.erased_pending, out.restored_kana); rerr == .None {
					out = rebuilt
				}
			}
		}
		return out, err
	case .Enter:
		if s.comp.mode == .Choose && s.comp.pending_insert == 0 {
			if perr := preview_focused_candidate(s); perr != .None {
				return Step_Output{}, perr
			}
		}
		agg := compose.Effect{}
		if ferr := finalize_whole_commit(s, .Enter, &agg); ferr != .None do return Step_Output{}, ferr
		if agg.pass && agg.insert == 0 {
			s.left_brackets = {}
			return build_step_output(s, agg, true)
		}
		return build_step_output(s, agg, false)
	case .Space:
		out, err := handle_space_key(s, .Option in key.mods)
		session_predict_clear(s)
		return out, err
	case .Escape:
		return handle_escape_key(s)
	case .Left, .Right:
		return handle_horiz_key(s, key)
	case .Up, .Down, .Page_Up, .Page_Down:
		if s.comp.mode != .Choose {
			pass := s.comp.mode == .Empty && s.kana_state.pending_len == 0
			return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = pass}, pass)
		}
		n := len(s.seg_cands)
		if n > 0 {
			switch eff_kind {
			case .Down:
				s.focused_cand = (s.focused_cand + 1) % n
				sync_cand_scroll_to_focus(s)
			case .Up:
				s.focused_cand = (s.focused_cand + n - 1) % n
				sync_cand_scroll_to_focus(s)
			case .Page_Down:
				if s.focused_cand < n - 1 {
					next_idx := s.focused_cand + CAND_PAGE_SIZE
					s.focused_cand = next_idx if next_idx < n else n - 1
					s.cand_scroll = clamp(s.cand_scroll + CAND_PAGE_SIZE, 0, max_cand_scroll(n))
					sync_cand_scroll_to_focus(s)
				}
			case .Page_Up:
				if s.focused_cand > 0 {
					s.focused_cand = max(0, s.focused_cand - CAND_PAGE_SIZE)
					s.cand_scroll = clamp(s.cand_scroll - CAND_PAGE_SIZE, 0, max_cand_scroll(n))
					sync_cand_scroll_to_focus(s)
				}
			case .Char, .Backspace, .Enter, .Space, .Escape, .Left, .Right, .Commit, .Undo, .Pass_Mod, .Take_Prediction:
			}
			s.choose_touched = true
			s.words.preview = true
			if perr := preview_focused_candidate(s); perr != .None do return Step_Output{}, perr
		}
		return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
	case .Commit:
		agg := compose.Effect{}
		if ferr := finalize_whole_commit(s, .Finish, &agg); ferr != .None do return Step_Output{}, ferr
		return build_step_output(s, agg, false)
	case .Undo:
		if s.comp.mode != .Empty || s.kana_state.pending_len > 0 || s.comp.undo == 0 {
			return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = true}, true)
		}
		_, _, beff := session_undo_begin(s)
		if !beff.accepted {
			return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = true}, true)
		}
		return session_undo_done(s, true)
	case .Pass_Mod:
		return build_step_output(s, compose.Effect{pass = true}, true)
	case .Take_Prediction:
		return handle_take_prediction_key(s)
	}

	return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
}

// Begin one-shot undo (Control + Backspace after Enter commit, design 7.1, 7.3).
// Returned strings are borrowed until `session_undo_done` or the next commit.
// Refuses whenever composition or pending romaji is active (`eff.accepted == false`, LT4).
session_undo_begin :: proc(s: ^Session) -> (surface: string, reading: string, eff: compose.Effect) {
	if s.kana_state.pending_len > 0 {
		return "", "", compose.Effect{keep = s.comp.reading}
	}
	eff = compose.undo_begin(&s.comp)
	if eff.pass || !eff.accepted || !s.comp.undoing {
		return "", "", eff
	}
	return strings.to_string(s.last_commit_surface), strings.to_string(s.last_commit_reading), eff
}

// Complete one-shot undo with whether the client verified and replaced the committed range.
// Refuses without mutating active composition, pending bytes, or saved commit unless a prior
// `session_undo_begin` was accepted (LT4).
session_undo_done :: proc(s: ^Session, ok: bool) -> (Step_Output, Error) {
	begin_step(s)
	if s.kana_state.pending_len > 0 {
		s.comp.undoing = false
		return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
	}
	was_undoing := s.comp.undoing
	eff := compose.undo_done(&s.comp, ok)
	if eff.pass {
		return build_step_output(s, eff, true)
	}
	if !was_undoing {
		return build_step_output(s, eff, false)
	}
	if !ok || !eff.accepted {
		strings.builder_reset(&s.last_commit_reading)
		strings.builder_reset(&s.last_commit_surface)
		s.last_commit_keys = {}
		return build_step_output(s, eff, false)
	}

	rd := strings.to_string(s.last_commit_reading)
	restored_keys := s.last_commit_keys
	s.left_brackets = s.last_commit_left_brackets
	own_choice_drop_held(s)
	clear_active_composition_buffers(s)
	if len(rd) <= len(s.reading_buf) {
		copy(s.reading_buf[:len(rd)], transmute([]u8)rd)
		s.reading_bytes = len(rd)
		_ = rebuild_rune_offs(s)
	}
	s.typed = restored_keys
	s.english.suppress_auto = true
	session_clear_kana_list_decision(s)
	strings.builder_reset(&s.last_commit_reading)
	strings.builder_reset(&s.last_commit_surface)
	s.last_commit_keys = {}

	if eff.convert {
		if cerr := run_conversion(s, false); cerr != .None do return Step_Output{}, cerr
		if perr := sync_prev_segs_from_display(s); perr != .None do return Step_Output{}, .Out_Of_Memory
	} else {
		if rerr := set_raw_kana_display(s); rerr != .None do return Step_Output{}, .Out_Of_Memory
		if eff.request && !s.comp.live {
			populate_classic_cands(s)
		}
	}
	return build_step_output(s, eff, false, 0, 0, eff.keep)
}

// Retain ordered, admissible scored alternatives for the current generation (LT11).
// When `merge_existing` is true (round 2), merges into round 1's entries, keeping the highest
// score per unique surface and breaking ties by original order.
@(private = "file")
record_scored_candidates :: proc(
	s: ^Session,
	cands: []Candidate_Output,
	lp500s: []i32,
	base: ^Candidate_Output,
	is_extra: bool,
	params: Rank_Params,
	merge_existing: bool,
	is_generated: bool,
	has_context: bool,
) -> Error {
	n := min(len(cands), len(lp500s))
	n = min(n, int(rank.MAX_CANDIDATES))
	if n == 0 {
		return .None
	}
	rd := active_reading(s)
	cs_buf: [segs.MAX_SEGMENTS]Constraint
	eff_cs := effective_session_constraints(s, cs_buf[:])
	next_list, derr := make([dynamic]Scored_Candidate, 0, len(s.scored_cands) + n, s.allocator)
	if derr != .None do return .Out_Of_Memory
	committed := false
	defer if !committed {
		for &sc in next_list {
			free_candidate_output(&sc.cand, s.allocator)
		}
		delete(next_list)
	}

	next_order: u32 = 0
	if merge_existing && s.scored_cands_gen == s.comp.gen {
		for existing in s.scored_cands {
			cl, cerr := clone_candidate_output(existing.cand, s.allocator)
			if cerr != .None do return .Out_Of_Memory
			if _, aerr := append(&next_list, Scored_Candidate{
				cand           = cl,
				score          = existing.score,
				mix_plain      = existing.mix_plain,
				lp500          = existing.lp500,
				orig_order     = existing.orig_order,
				generated      = existing.generated,
				admissible_now = existing.admissible_now,
			}); aerr != .None {
				free_candidate_output(&cl, s.allocator)
				return .Out_Of_Memory
			}
			if existing.orig_order + 1 > next_order {
				next_order = existing.orig_order + 1
			}
		}
	}

	clamped_lm := clamp(params.lm_weight, -rank.MAX_WEIGHT, rank.MAX_WEIGHT)
	clamped_dict := clamp(params.dict_weight, -rank.MAX_WEIGHT, rank.MAX_WEIGHT)
	clamped_margin := clamp(params.name_margin, -rank.MAX_MARGIN, rank.MAX_MARGIN)
	for i in 0 ..< n {
		if !candidate_is_admissible(rd, cands[i].surface, s.constraints[:], cands[i].segs) {
			continue
		}
		adm_now := candidate_is_admissible(rd, cands[i].surface, eff_cs, cands[i].segs)
		plain_score := rank.mix(lp500s[i], cands[i].cost, clamped_lm, clamped_dict)
		eff_score := plain_score
		replaces_name := false
		if is_extra {
			replaces_name = base != nil && candidate_replaces_proper_noun(base^, cands[i])
		} else {
			replaces_name = i > 0 && base != nil && candidate_replaces_proper_noun(base^, cands[i])
		}
		if replaces_name {
			eff_score -= clamped_margin
		}

		// Deduplicate identical whole-sentence surfaces, keeping the best score (and earlier order on tie).
		dup_idx := -1
		for existing, ei in next_list {
			if existing.cand.surface == cands[i].surface {
				dup_idx = ei
				break
			}
		}
		if dup_idx >= 0 {
			if eff_score > next_list[dup_idx].score {
				cl, cerr := clone_candidate_output(cands[i], s.allocator)
				if cerr != .None do return .Out_Of_Memory
				free_candidate_output(&next_list[dup_idx].cand, s.allocator)
				next_list[dup_idx].cand = cl
				next_list[dup_idx].score = eff_score
				next_list[dup_idx].mix_plain = plain_score
				next_list[dup_idx].lp500 = lp500s[i]
				next_list[dup_idx].generated = is_generated
				next_list[dup_idx].admissible_now = adm_now
			}
			continue
		}

		cl, cerr := clone_candidate_output(cands[i], s.allocator)
		if cerr != .None do return .Out_Of_Memory
		if _, aerr := append(&next_list, Scored_Candidate{
			cand           = cl,
			score          = eff_score,
			mix_plain      = plain_score,
			lp500          = lp500s[i],
			orig_order     = next_order,
			generated      = is_generated,
			admissible_now = adm_now,
		}); aerr != .None {
			free_candidate_output(&cl, s.allocator)
			return .Out_Of_Memory
		}
		next_order += 1
	}

	// Sort descending by score; ties keep earlier orig_order (dictionary order).
	for i in 1 ..< len(next_list) {
		key_item := next_list[i]
		j := i - 1
		for j >= 0 && (next_list[j].score < key_item.score || (next_list[j].score == key_item.score && next_list[j].orig_order > key_item.orig_order)) {
			next_list[j + 1] = next_list[j]
			j -= 1
		}
		next_list[j + 1] = key_item
	}

	clear_scored_cands(s)
	delete(s.scored_cands)
	s.scored_cands = next_list
	s.scored_cands_gen = s.comp.gen
	s.scored_has_context = has_context
	committed = true
	return .None
}

// Align a single-segment generated beam candidate against verified leading segment
// boundaries from `s.display_segs` (or `s.last_cands` when `display_segs` does not
// match). Each peeled prefix segment must match both reading and surface verbatim AND
// leave a non-empty tail that still passes Lean-proved `verify_reading`.
// Preserves `cand.surface` and `cand.cost` identically while keeping prior segment
// boundaries intact for `core/segs.keep_surface` and per-segment candidate lists.
@(private = "file")
align_beam_candidate_segments :: proc(
	s: ^Session,
	cand: Candidate_Output,
	allocator: runtime.Allocator,
) -> (Candidate_Output, runtime.Allocator_Error) {
	if s == nil || s.eng == nil || cand.path_len != 0 || len(cand.segs) != 1 {
		return clone_candidate_output(cand, allocator)
	}
	rd := active_reading(s)
	rc := cand.segs[0].end
	if len(rd) == 0 || rc <= 1 || len(cand.surface) == 0 {
		return clone_candidate_output(cand, allocator)
	}

	Seg_Ref :: struct {
		start:           u16,
		end:             u16,
		reading:         string,
		surface:         string,
		first_lid:       u16,
		last_rid:        u16,
		has_proper_noun: bool,
	}

	count_verified_prefix_session :: proc(
		s: ^Session,
		rd: string,
		rc: u16,
		surf: string,
		refs: []Session_Segment,
	) -> (k: int, end_rune: u16) {
		surf_pos := 0
		read_pos := 0
		rune_pos: u16 = 0
		for i := 0; i < len(refs); i += 1 {
			sg := refs[i]
			if sg.start != rune_pos || sg.end <= sg.start || sg.end >= rc {
				break
			}
			if len(sg.surface) == 0 || surf_pos + len(sg.surface) >= len(surf) {
				break
			}
			if surf[surf_pos:surf_pos + len(sg.surface)] != sg.surface {
				break
			}
			if len(sg.reading) == 0 || read_pos + len(sg.reading) >= len(rd) {
				break
			}
			if rd[read_pos:read_pos + len(sg.reading)] != sg.reading {
				break
			}
			next_surf := surf_pos + len(sg.surface)
			next_read := read_pos + len(sg.reading)
			if !verify_reading(s.eng.dict, rd[next_read:], surf[next_surf:]) {
				break
			}
			surf_pos = next_surf
			read_pos = next_read
			rune_pos = sg.end
			k += 1
		}
		return k, rune_pos
	}

	count_verified_prefix_cand :: proc(
		s: ^Session,
		rd: string,
		rc: u16,
		surf: string,
		refs: []Segment_Output,
	) -> (k: int, end_rune: u16) {
		surf_pos := 0
		read_pos := 0
		rune_pos: u16 = 0
		for i := 0; i < len(refs); i += 1 {
			sg := refs[i]
			if sg.start != rune_pos || sg.end <= sg.start || sg.end >= rc {
				break
			}
			if len(sg.surface) == 0 || surf_pos + len(sg.surface) >= len(surf) {
				break
			}
			if surf[surf_pos:surf_pos + len(sg.surface)] != sg.surface {
				break
			}
			if len(sg.reading) == 0 || read_pos + len(sg.reading) >= len(rd) {
				break
			}
			if rd[read_pos:read_pos + len(sg.reading)] != sg.reading {
				break
			}
			next_surf := surf_pos + len(sg.surface)
			next_read := read_pos + len(sg.reading)
			if !verify_reading(s.eng.dict, rd[next_read:], surf[next_surf:]) {
				break
			}
			surf_pos = next_surf
			read_pos = next_read
			rune_pos = sg.end
			k += 1
		}
		return k, rune_pos
	}

	best_from_disp := false
	best_cand_idx := -1
	best_k := 0
	best_end: u16 = 0

	if len(s.display_segs) > 1 {
		k, er := count_verified_prefix_session(s, rd, rc, cand.surface, s.display_segs[:])
		if k > 0 {
			best_from_disp = true
			best_k = k
			best_end = er
		}
	}
	for lc, ci in s.last_cands {
		if len(lc.segs) <= 1 {
			continue
		}
		if len(lc.segs[0].surface) == 0 || !strings.has_prefix(cand.surface, lc.segs[0].surface) {
			continue
		}
		k, er := count_verified_prefix_cand(s, rd, rc, cand.surface, lc.segs)
		if k > 0 && er > best_end {
			best_from_disp = false
			best_cand_idx = ci
			best_k = k
			best_end = er
		}
	}

	if best_k == 0 {
		return clone_candidate_output(cand, allocator)
	}

	out := Candidate_Output{
		cost     = cand.cost,
		path_len = 0,
	}
	ok := false
	defer if !ok {
		free_candidate_output(&out, allocator)
	}

	s_clone, serr := strings.clone(cand.surface, allocator)
	if serr != .None {
		return Candidate_Output{}, serr
	}
	out.surface = s_clone

	seg_outs, aerr := make([]Segment_Output, best_k + 1, allocator)
	if aerr != .None {
		return Candidate_Output{}, aerr
	}
	out.segs = seg_outs

	surf_pos := 0
	read_pos := 0
	rune_pos: u16 = 0
	for i in 0 ..< best_k {
		ref: Seg_Ref
		if best_from_disp {
			sg := s.display_segs[i]
			ref = Seg_Ref{sg.start, sg.end, sg.reading, sg.surface, sg.first_lid, sg.last_rid, sg.has_proper_noun}
		} else {
			sg := s.last_cands[best_cand_idx].segs[i]
			ref = Seg_Ref{sg.start, sg.end, sg.reading, sg.surface, sg.first_lid, sg.last_rid, sg.has_proper_noun}
		}
		rc_clone, rerr := strings.clone(ref.reading, allocator)
		if rerr != .None {
			return Candidate_Output{}, rerr
		}
		seg_outs[i] = Segment_Output{
			start           = ref.start,
			end             = ref.end,
			reading         = rc_clone,
			surface         = out.surface[surf_pos:surf_pos + len(ref.surface)],
			first_lid       = ref.first_lid,
			last_rid        = ref.last_rid,
			has_proper_noun = ref.has_proper_noun,
		}
		surf_pos += len(ref.surface)
		read_pos += len(ref.reading)
		rune_pos = ref.end
	}

	tail_rc, terr := strings.clone(rd[read_pos:], allocator)
	if terr != .None {
		return Candidate_Output{}, terr
	}
	seg_outs[best_k] = Segment_Output{
		start    = rune_pos,
		end      = rc,
		reading  = tail_rc,
		surface  = out.surface[surf_pos:],
		last_rid = cand.segs[0].last_rid,
	}
	ok = true
	return out, .None
}

// Deliver reading-verified generated candidates for generation `gen` through
// `core/compose.add_generated` and `core/rank`, merging them into `s.scored_cands`
// without mutating an open candidate list (`Choose`) or applying to display directly.
session_add_generated :: proc(
	s: ^Session,
	gen: u32,
	gen_cands: []Candidate_Output,
	lp500s: []i32,
	params := Rank_Params{
		lm_weight           = rank.DEFAULT_LM_WEIGHT,
		dict_weight         = rank.DEFAULT_DICT_WEIGHT,
		context_dict_weight = rank.DEFAULT_CONTEXT_DICT_WEIGHT,
		use_context_weight  = true,
		name_margin         = rank.DEFAULT_NAME_MARGIN,
		beam_dict_penalty   = DEFAULT_BEAM_DICT_PENALTY,
	},
	left := "",
	right := "",
	context_range: model.Context_Range = {},
) -> (Step_Output, Error) {
	begin_step(s)
	n := min(len(gen_cands), len(lp500s))
	n = min(n, int(compose.MAX_GEN_CANDS))
	if s.comp.secure {
		eff := compose.add_generated(&s.comp, gen, u8(n))
		return build_step_output(s, eff, true)
	}
	if s.scores_invalid_gen != 0 && s.scores_invalid_gen == s.comp.gen && gen == s.comp.gen {
		return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
	}
	if s.decided_mixed_count > 0 || len(s.constraints) > 0 {
		return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
	}
	next_comp := s.comp
	eff := compose.add_generated(&next_comp, gen, u8(n))
	if eff.pass || !eff.accepted {
		return build_step_output(s, eff, eff.pass)
	}

	rd := active_reading(s)
	aligned: [compose.MAX_GEN_CANDS]Candidate_Output
	aligned_lp: [compose.MAX_GEN_CANDS]i32
	aligned_n := 0
	defer for ai in 0 ..< aligned_n {
		free_candidate_output(&aligned[ai], s.allocator)
	}
	for i in 0 ..< n {
		if len(rd) > 0 && s.eng != nil && !verify_reading(s.eng.dict, rd, gen_cands[i].surface) {
			continue
		}
		ac, aerr := align_beam_candidate_segments(s, gen_cands[i], s.allocator)
		if aerr != .None {
			return Step_Output{}, .Out_Of_Memory
		}
		aligned[aligned_n] = ac
		aligned_lp[aligned_n] = lp500s[i]
		aligned_n += 1
	}
	if aligned_n == 0 {
		return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
	}

	eff_params := effective_rank_params(params, left, right, context_range)
	base: ^Candidate_Output = &s.last_cands[0] if len(s.last_cands) > 0 else nil
	cs_buf: [segs.MAX_SEGMENTS]Constraint
	eff_cs := effective_session_constraints(s, cs_buf[:])
	ch := rerank_extra_candidates(
		aligned[:aligned_n],
		aligned_lp[:aligned_n],
		rd,
		base,
		eff_cs,
		eff_params.lm_weight,
		eff_params.dict_weight,
		eff_params.name_margin,
	)
	if rerr := record_scored_candidates(s, aligned[:aligned_n], aligned_lp[:aligned_n], base, true, eff_params, true, true, has_context_text(left, right, context_range)); rerr != .None {
		return Step_Output{}, rerr
	}
	if ch.found && int(ch.idx) < aligned_n {
		if !s.has_pending_model || ch.score > s.pending_model_score {
			cloned, cerr := clone_candidate_output(aligned[ch.idx], s.allocator)
			if cerr != .None do return Step_Output{}, .Out_Of_Memory
			clear_pending_model(s)
			s.pending_model_cand = cloned
			s.pending_model_score = ch.score
			s.has_pending_model = true
		}
	}
	s.comp = next_comp
	return build_step_output(s, eff, false)
}

// Deliver model scores for generation `gen` through `core/compose.scores` and `core/rank` (design 5.3, 6, 7.1, 7.2).
// If `ok` is true and `lp500s` is provided, round 1 reranks `s.last_cands` and round 2 reranks `extra_cands`,
// keeping the best admissible score across both rounds and retaining ordered admissible alternatives (LT11).
session_scores :: proc(
	s: ^Session,
	gen: u32,
	ok: bool,
	again: bool,
	lp500s: []i32 = nil,
	extra_cands: []Candidate_Output = nil,
	params := Rank_Params{
		lm_weight           = rank.DEFAULT_LM_WEIGHT,
		dict_weight         = rank.DEFAULT_DICT_WEIGHT,
		context_dict_weight = rank.DEFAULT_CONTEXT_DICT_WEIGHT,
		use_context_weight  = true,
		name_margin         = rank.DEFAULT_NAME_MARGIN,
		beam_dict_penalty   = DEFAULT_BEAM_DICT_PENALTY,
	},
	left := "",
	right := "",
	context_range: model.Context_Range = {},
) -> (Step_Output, Error) {
	begin_step(s)
	if s.comp.secure {
		eff := compose.scores(&s.comp, gen, ok, again)
		return build_step_output(s, eff, true)
	}
	if s.scores_invalid_gen != 0 && s.scores_invalid_gen == s.comp.gen && gen == s.comp.gen {
		return build_step_output(s, compose.Effect{keep = s.comp.reading}, false)
	}
	was_held := s.comp.held
	had_gen := s.comp.gen_cands > 0
	eff := compose.scores(&s.comp, gen, ok, again)
	if eff.pass || !eff.accepted {
		return build_step_output(s, eff, eff.pass)
	}

	eff_params := effective_rank_params(params, left, right, context_range)
	if ok && len(lp500s) > 0 {
		cs_buf: [segs.MAX_SEGMENTS]Constraint
		eff_cs := effective_session_constraints(s, cs_buf[:])
		if len(extra_cands) > 0 {
			base: ^Candidate_Output = &s.last_cands[0] if len(s.last_cands) > 0 else nil
			ch := rerank_extra_candidates(
				extra_cands,
				lp500s,
				active_reading(s),
				base,
				eff_cs,
				eff_params.lm_weight,
				eff_params.dict_weight,
				eff_params.name_margin,
			)
			if rerr := record_scored_candidates(s, extra_cands, lp500s, base, true, eff_params, was_held || had_gen, false, has_context_text(left, right, context_range)); rerr != .None {
				return Step_Output{}, rerr
			}
			if ch.found && int(ch.idx) < len(extra_cands) {
				if !s.has_pending_model || ch.score > s.pending_model_score {
					cloned, cerr := clone_candidate_output(extra_cands[ch.idx], s.allocator)
					if cerr != .None do return Step_Output{}, .Out_Of_Memory
					clear_pending_model(s)
					s.pending_model_cand = cloned
					s.pending_model_score = ch.score
					s.has_pending_model = true
				}
			}
		} else if len(s.last_cands) > 0 {
			base: ^Candidate_Output = &s.last_cands[0]
			ch := rerank_candidates(
				s.last_cands,
				lp500s,
				active_reading(s),
				eff_cs,
				eff_params.lm_weight,
				eff_params.dict_weight,
				eff_params.name_margin,
			)
			if rerr := record_scored_candidates(s, s.last_cands, lp500s, base, false, eff_params, was_held || had_gen, false, has_context_text(left, right, context_range)); rerr != .None {
				return Step_Output{}, rerr
			}
			if ch.found && int(ch.idx) < len(s.last_cands) {
				if (!was_held && !had_gen) || !s.has_pending_model || ch.score > s.pending_model_score {
					cloned, cerr := clone_candidate_output(s.last_cands[ch.idx], s.allocator)
					if cerr != .None do return Step_Output{}, .Out_Of_Memory
					clear_pending_model(s)
					s.pending_model_cand = cloned
					s.pending_model_score = ch.score
					s.has_pending_model = true
				}
			}
		}
	}

	if eff.apply && s.has_pending_model {
		aok, aerr := apply_pending_model_to_display(s)
		if aerr != .None {
			return Step_Output{}, aerr
		}
		if !aok && !display_segs_valid(s, s.display_segs[:]) {
			if cerr := run_conversion(s, false); cerr != .None do return Step_Output{}, cerr
		}
	}

	return build_step_output(s, eff, false)
}

session_set_live :: proc(s: ^Session, on: bool) -> (Step_Output, Error) {
	begin_step(s)
	session_predict_clear(s)
	s.english = {}
	decided_mixed_clear(s)
	session_clear_kana_list_decision(s)
	eff := compose.set_live(&s.comp, on)
	if eff.pass {
		return build_step_output(s, eff, true)
	}
	if eff.show_raw {
		// Entering classic Edit: rebuild raw kana display while preserving pending romaji,
		// settled_segs, and fixed constraints (LP12, LT1).
		if rerr := set_raw_kana_display(s); rerr != .None do return Step_Output{}, .Out_Of_Memory
		clear_session_segs(&s.prev_segs, s.allocator)
		if s.comp.reading >= 2 && len(s.last_cands) == 0 {
			populate_classic_cands(s)
		}
	} else if eff.apply && s.has_pending_model {
		aok, aerr := apply_pending_model_to_display(s)
		if aerr != .None do return Step_Output{}, aerr
		if !aok && eff.convert && s.comp.reading >= 2 {
			if cerr := run_conversion(s, true); cerr != .None do return Step_Output{}, cerr
			if serr := try_settle(s); serr != .None do return Step_Output{}, serr
			if perr := sync_prev_segs_from_display(s); perr != .None do return Step_Output{}, .Out_Of_Memory
		}
	} else if eff.convert && s.comp.reading >= 2 {
		if cerr := run_conversion(s, true); cerr != .None do return Step_Output{}, cerr
		if serr := try_settle(s); serr != .None do return Step_Output{}, serr
		if perr := sync_prev_segs_from_display(s); perr != .None do return Step_Output{}, .Out_Of_Memory
	}
	return build_step_output(s, eff, false)
}

session_set_secure :: proc(s: ^Session, on: bool) -> (Step_Output, Error) {
	begin_step(s)
	if on {
		own_choice_drop_all(s)
		s.choice_store = nil
		s.left_brackets = {}
		agg := compose.Effect{}
		if ferr := finalize_whole_commit(s, .Secure, &agg); ferr != .None {
			return Step_Output{}, ferr
		}
		return build_step_output(s, agg, agg.pass)
	}
	eff := compose.set_secure(&s.comp, false)
	return build_step_output(s, eff, eff.pass)
}

// Discard an active composition whose initial mark was definitively refused by the client (LP2).
// Refuses to drop a staged pending commit (`pending_insert > 0`).
session_abort_mark :: proc(s: ^Session) -> compose.Effect {
	if s == nil {
		return compose.Effect{}
	}
	eff := compose.abort_mark(&s.comp)
	if eff.pass {
		return eff
	}
	if s.comp.pending_insert == 0 {
		s.kana_state = kana.State{}
		clear_active_composition_buffers(s)
		strings.builder_reset(&s.out_marked)
		strings.builder_reset(&s.out_pending)
	}
	return eff
}

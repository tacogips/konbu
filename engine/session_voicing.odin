package engine

import "core:strings"
import "core:unicode/utf8"
import "konbu:core/compose"
import "konbu:core/kana"
import "konbu:core/segs"

@(private = "package")
encode_direct_char :: proc(key: Key, style: Punctuation) -> ([4]u8, int) {
	buf, n := utf8.encode_rune(key.r)
	if key.jis_kana && n > 0 {
		n = apply_punctuation_to_emit(style, buf[:n])
	}
	return buf, n
}

@(private = "file")
Prepared_Settle :: struct {
	changed:     bool,
	new_settled: u16,
	settled:     [dynamic]Session_Segment,
	constraints: [dynamic]Constraint,
}

@(private = "file")
free_prepared_settle :: proc(ps: ^Prepared_Settle, allocator: ^Session) {
	if ps == nil || allocator == nil {
		return
	}
	clear_session_segs(&ps.settled, allocator.allocator)
	delete(ps.settled)
	clear_constraints(&ps.constraints, allocator.allocator)
	delete(ps.constraints)
	ps^ = {}
}

// Compute and allocate any new settled segments and constraints for `disp` without mutating `s`.
@(private = "file")
prepare_settle_for_display :: proc(s: ^Session, comp: compose.Compose, disp: []Session_Segment) -> (Prepared_Settle, Error) {
	if !can_settle_reading(comp, len(disp)) {
		return {}, .None
	}
	m := min(len(disp), int(segs.MAX_SEGMENTS))
	core_arr: [segs.MAX_SEGMENTS]segs.Segment
	unchanged_mask: u64 = 0
	model_cov_mask: u64 = 0
	for i in 0 ..< m {
		sg := disp[i]
		core_arr[i] = segs.Segment{start = sg.start, end = sg.end}
		if sg.unchanged_count >= 1 {
			unchanged_mask |= (u64(1) << u64(i))
		}
		if sg.model_covered {
			model_cov_mask |= (u64(1) << u64(i))
		}
	}
	new_settled := segs.settle(
		core_arr[:m],
		u32(m),
		comp.reading,
		s.settled_end,
		unchanged_mask,
		model_cov_mask,
		s.model_off,
	)
	if new_settled <= s.settled_end {
		return {}, .None
	}

	next_settled, serr := make([dynamic]Session_Segment, 0, len(disp), s.allocator)
	if serr != .None {
		return {}, .Out_Of_Memory
	}
	published := false
	defer if !published {
		clear_session_segs(&next_settled, s.allocator)
		delete(next_settled)
	}
	for sg in disp {
		if sg.end <= new_settled {
			cl, cerr := clone_session_seg(sg, s.allocator)
			if cerr != .None do return {}, .Out_Of_Memory
			cl.fixed = true
			if _, aerr := append(&next_settled, cl); aerr != .None {
				free_session_seg(&cl, s.allocator)
				return {}, .Out_Of_Memory
			}
		}
	}

	next_constraints, cerr := make([dynamic]Constraint, 0, len(s.constraints) + len(next_settled), s.allocator)
	if cerr != .None {
		return {}, .Out_Of_Memory
	}
	defer if !published {
		clear_constraints(&next_constraints, s.allocator)
		delete(next_constraints)
	}
	for c in s.constraints {
		if c.start < new_settled {
			continue
		}
		vc := ""
		if c.value != "" {
			var_c, verr := strings.clone(c.value, s.allocator)
			if verr != .None do return {}, .Out_Of_Memory
			vc = var_c
		}
		if _, aerr := append(&next_constraints, Constraint{
			start           = c.start,
			end             = c.end,
			value           = vc,
			lid             = c.lid,
			rid             = c.rid,
			has_proper_noun = c.has_proper_noun,
		}); aerr != .None {
			if vc != "" do delete(vc, s.allocator)
			return {}, .Out_Of_Memory
		}
	}
	for sg in next_settled {
		vc := ""
		if sg.surface != "" {
			var_c, verr := strings.clone(sg.surface, s.allocator)
			if verr != .None do return {}, .Out_Of_Memory
			vc = var_c
		}
		if _, aerr := append(&next_constraints, Constraint{
			start           = sg.start,
			end             = sg.end,
			value           = vc,
			lid             = sg.first_lid,
			rid             = sg.last_rid,
			has_proper_noun = sg.has_proper_noun,
		}); aerr != .None {
			if vc != "" do delete(vc, s.allocator)
			return {}, .Out_Of_Memory
		}
	}

	published = true
	return Prepared_Settle{
		changed     = true,
		new_settled = new_settled,
		settled     = next_settled,
		constraints = next_constraints,
	}, .None
}

// Apply a JIS voicing key (`゛` or `゜`) to the last editable kana via `core/kana.apply_voicing`
// and `core/compose.replace_last`. An inapplicable mark (at the start, outside Edit, after a
// settled/constrained kana, or after a base without a precomposed voiced form) returns
// `applied = false` so it falls through to the ordinary character path and remains visible as
// standalone `゛` or `゜`, matching macOS Japanese Kana input.
//
// Transactional OOM safety: every fallible allocation (candidates, display segments, settled
// segments/constraints, prev_segs clone, output buffers) completes before any field of `s` is
// mutated, so an allocation failure at any site rolls back all state cleanly.
@(private = "package")
apply_kana_voicing :: proc(s: ^Session, mark: rune) -> (compose.Effect, bool, Error) {
	if s.comp.mode != .Edit || s.comp.reading == 0 ||
		s.kana_state.pending_len > 0 || s.settled_end >= s.comp.reading {
		return {}, false, .None
	}
	for c in s.constraints {
		if c.end == s.comp.reading {
			return {}, false, .None
		}
	}

	off := int(s.rune_offs[s.comp.reading - 1])
	base, width := utf8.decode_rune_in_string(string(s.reading_buf[off:s.reading_bytes]))
	voiced_cp := kana.apply_voicing(u32(base), u32(mark))
	if voiced_cp == u32(base) {
		return {}, false, .None
	}

	// Proved by `Kana.apply_voicing_len_preserved`: base and voiced form always have equal UTF-8 length (3 bytes).
	buf, n := utf8.encode_rune(rune(voiced_cp))
	assert(n == width)

	next_comp := s.comp
	eff := compose.replace_last(&next_comp)
	if eff.pass || !eff.accepted {
		return {}, false, .None
	}

	// Non-live / 1-kana raw display path: allocate the raw segment (and classic candidates, if needed)
	// before mutating any session state.
	if !eff.convert {
		reading: [int(compose.MAX_READING) * 4]u8
		copy(reading[:s.reading_bytes], s.reading_buf[:s.reading_bytes])
		copy(reading[off:off + n], buf[:n])
		rd_str := string(reading[:s.reading_bytes])

		seg, perr := prepare_raw_kana_seg(s, rd_str, next_comp.reading)
		if perr != .None {
			return {}, true, .Out_Of_Memory
		}
		published_raw := false
		defer if !published_raw {
			free_session_seg(&seg, s.allocator)
		}

		if rerr := reserve(&s.display_segs, 1); rerr != .None {
			return {}, true, .Out_Of_Memory
		}

		classic_res: Convert_Result
		has_classic := false
		defer if has_classic {
			free_convert_result(&classic_res, s.allocator)
		}
		if eff.request && !s.comp.live && next_comp.reading > 0 {
			reset(s.eng)
			cres, cerr := convert(s.eng, rd_str, s.constraints[:], s.bos_rid, MAX_CANDIDATES, false, s.allocator)
			if cerr != .None {
				reset(s.eng)
				return {}, true, cerr
			}
			classic_res = cres
			has_classic = true
		}

		// Point of no return (zero allocations).
		s.comp = next_comp
		copy(s.reading_buf[off:off + n], buf[:n])
		decided_mixed_remove_overlapping(s, s.comp.reading - 1, s.comp.reading)
		if !has_classic {
			reset(s.eng)
		}
		install_prepared_raw_seg(s, seg)
		published_raw = true
		clear_session_segs(&s.prev_segs, s.allocator)
		clear_last_cands(s)
		if has_classic {
			s.last_lattice_epoch = s.eng.lattice_epoch
			s.last_path_ok_fails += classic_res.path_ok_failures
			s.last_cands = classic_res.candidates
			classic_res.candidates = nil
			has_classic = false
		}
		clear_pending_model(s)
		clear_scored_cands(s)
		s.scores_invalid_gen = 0
		s.raw_last_seg = false
		strings.builder_reset(&s.last_commit_reading)
		strings.builder_reset(&s.last_commit_surface)
		s.last_commit_keys = {}
		return eff, true, .None
	}

	// Live conversion path: temporarily expose voiced reading for conversion preparation,
	// allocate candidates, display segments, settled state, and prev_segs snapshot up front,
	// and roll back cleanly if ANY allocation fails.
	old_comp := s.comp
	old_bytes: [4]u8
	copy(old_bytes[:n], s.reading_buf[off:off + n])
	old_decided := s.decided_mixed
	old_decided_n := s.decided_mixed_count

	s.comp = next_comp
	copy(s.reading_buf[off:off + n], buf[:n])
	decided_mixed_remove_overlapping(s, s.comp.reading - 1, s.comp.reading)
	reset(s.eng)

	prep, cerr := prepare_conversion(s, true)
	if cerr != .None {
		s.comp = old_comp
		copy(s.reading_buf[off:off + n], old_bytes[:n])
		s.decided_mixed = old_decided
		s.decided_mixed_count = old_decided_n
		reset(s.eng)
		return {}, true, cerr
	}
	published := false
	defer if !published {
		free_prepared_conversion(&prep, s.allocator)
	}

	prep_settle, serr := prepare_settle_for_display(s, next_comp, prep.display_segs[:])
	if serr != .None {
		s.comp = old_comp
		copy(s.reading_buf[off:off + n], old_bytes[:n])
		s.decided_mixed = old_decided
		s.decided_mixed_count = old_decided_n
		reset(s.eng)
		return {}, true, serr
	}
	defer if !published {
		free_prepared_settle(&prep_settle, s)
	}

	// Mark settled segments fixed on the prepared display BEFORE cloning `next_prev`.
	if prep_settle.changed {
		for &sg in prep.display_segs {
			if sg.end <= prep_settle.new_settled {
				sg.fixed = true
			}
		}
	}

	next_prev, perr := clone_segs_slice(prep.display_segs[:], s.allocator)
	if perr != .None {
		s.comp = old_comp
		copy(s.reading_buf[off:off + n], old_bytes[:n])
		s.decided_mixed = old_decided
		s.decided_mixed_count = old_decided_n
		reset(s.eng)
		return {}, true, .Out_Of_Memory
	}

	// Point of no return (zero allocations): commit all prepared state atomically.
	commit_prepared_conversion(s, &prep)
	if prep_settle.changed {
		s.settled_end = prep_settle.new_settled
		decided_mixed_on_settle(s, prep_settle.new_settled)
		_ = compose.settle(&s.comp, prep_settle.new_settled)
		clear_session_segs(&s.settled_segs, s.allocator)
		delete(s.settled_segs)
		s.settled_segs = prep_settle.settled
		prep_settle.settled = nil
		clear_constraints(&s.constraints, s.allocator)
		delete(s.constraints)
		s.constraints = prep_settle.constraints
		prep_settle.constraints = nil
	}
	clear_session_segs(&s.prev_segs, s.allocator)
	delete(s.prev_segs)
	s.prev_segs = next_prev
	published = true

	clear_pending_model(s)
	clear_scored_cands(s)
	if s.comp.reading > 0 {
		choice_note_buf_drop_overlapping(&s.choice.notes, s.comp.reading - 1, s.comp.reading)
	}
	s.scores_invalid_gen = 0
	s.raw_last_seg = false
	strings.builder_reset(&s.last_commit_reading)
	strings.builder_reset(&s.last_commit_surface)
	s.last_commit_keys = {}
	return eff, true, .None
}

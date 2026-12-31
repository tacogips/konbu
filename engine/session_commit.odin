package engine

import "base:runtime"
import "core:strings"
import "konbu:core/compose"
import "konbu:core/kana"
import "konbu:core/segs"

@(private = "package")
Commit_Trigger :: enum u8 {
	Enter,
	Finish,
	Pass_Mod,
	Secure,
}

@(private = "package")
append_builder_exact :: proc(b: ^strings.Builder, str: string) -> bool {
	if len(str) == 0 {
		return true
	}
	n := strings.write_string(b, str)
	return n == len(str)
}

// Compute the exact surface and reading byte counts that staging `boundary` kana
// (plus optional flushed pending suffix) will append.
@(private = "package")
measure_prefix_text :: proc(
	s: ^Session,
	boundary: u16,
	extra_surf := "",
	extra_read := "",
) -> (surf_bytes: int, read_bytes: int) {
	if boundary > 0 && boundary <= s.comp.reading {
		covered: u16 = 0
		for sg in s.display_segs {
			if sg.end <= boundary {
				surf_bytes += len(sg.surface)
				read_bytes += len(sg.reading)
				covered = sg.end
			} else {
				break
			}
		}
		if covered < boundary {
			b0 := int(s.rune_offs[covered])
			b1 := int(s.rune_offs[boundary])
			part_len := b1 - b0
			surf_bytes += part_len
			read_bytes += part_len
		}
	}
	surf_bytes += len(extra_surf)
	read_bytes += len(extra_read)
	return surf_bytes, read_bytes
}

// Reserve every output, staged-commit, and undo buffer required for a commit BEFORE mutating
// composition state so an allocation failure leaves the composition intact and never truncates UTF-8 (LT2).
@(private = "package")
reserve_commit_buffers :: proc(
	s: ^Session,
	surf_bytes: int,
	read_bytes: int,
	stage_pending: bool,
	reserve_undo: bool,
) -> runtime.Allocator_Error {
	if surf_bytes > 0 {
		if err := reserve(&s.out_inserted.buf, len(s.out_inserted.buf) + surf_bytes); err != .None {
			return err
		}
		if stage_pending {
			if err := reserve(&s.pending_commit_surface.buf, surf_bytes); err != .None {
				return err
			}
		}
		if reserve_undo {
			if err := reserve(&s.last_commit_surface.buf, surf_bytes); err != .None {
				return err
			}
		}
	}
	if read_bytes > 0 {
		if err := reserve(&s.out_inserted_read.buf, len(s.out_inserted_read.buf) + read_bytes); err != .None {
			return err
		}
		if stage_pending {
			if err := reserve(&s.pending_commit_reading.buf, read_bytes); err != .None {
				return err
			}
		}
		if reserve_undo {
			if err := reserve(&s.last_commit_reading.buf, read_bytes); err != .None {
				return err
			}
		}
	}
	return .None
}

// Extract surface and reading for the leading `boundary` kana (plus optional flushed pending suffix)
// into output and optional pending storage after reserving all required capacity.
@(private = "package")
stage_prefix_text :: proc(
	s: ^Session,
	boundary: u16,
	reset_bos: bool,
	stage_pending: bool,
	reserve_undo := false,
	extra_surf := "",
	extra_read := "",
	append_space := false,
) -> (seg_cut: int, covered: u16, err: runtime.Allocator_Error) {
	surf_bytes, read_bytes := measure_prefix_text(s, boundary, extra_surf, extra_read)
	if append_space {
		surf_bytes += 1
	}
	if rerr := reserve_commit_buffers(s, surf_bytes, read_bytes, stage_pending, reserve_undo); rerr != .None {
		return 0, 0, rerr
	}

	if stage_pending {
		strings.builder_reset(&s.pending_commit_surface)
		strings.builder_reset(&s.pending_commit_reading)
		s.pending_commit_auto_space = false
		s.pending_commit_left_brackets = s.left_brackets
	}
	prev_inserted_len := len(s.out_inserted.buf)

	last_rid := s.bos_rid
	if boundary > 0 && boundary <= s.comp.reading {
		for i in 0 ..< len(s.display_segs) {
			sg := s.display_segs[i]
			if sg.end <= boundary {
				_ = append_builder_exact(&s.out_inserted, sg.surface)
				_ = append_builder_exact(&s.out_inserted_read, sg.reading)
				if stage_pending {
					_ = append_builder_exact(&s.pending_commit_surface, sg.surface)
					_ = append_builder_exact(&s.pending_commit_reading, sg.reading)
				}
				last_rid = sg.last_rid
				covered = sg.end
				seg_cut = i + 1
			} else {
				break
			}
		}
		if covered < boundary {
			b0 := int(s.rune_offs[covered])
			b1 := int(s.rune_offs[boundary])
			part := string(s.reading_buf[b0:b1])
			_ = append_builder_exact(&s.out_inserted, part)
			_ = append_builder_exact(&s.out_inserted_read, part)
			if stage_pending {
				_ = append_builder_exact(&s.pending_commit_surface, part)
				_ = append_builder_exact(&s.pending_commit_reading, part)
			}
			last_rid = 0
		}
	}

	if len(extra_surf) > 0 {
		_ = append_builder_exact(&s.out_inserted, extra_surf)
		if stage_pending {
			_ = append_builder_exact(&s.pending_commit_surface, extra_surf)
		}
		last_rid = 0
	}
	if len(extra_read) > 0 {
		_ = append_builder_exact(&s.out_inserted_read, extra_read)
		if stage_pending {
			_ = append_builder_exact(&s.pending_commit_reading, extra_read)
		}
	}

	if append_space {
		_ = append_builder_exact(&s.out_inserted, " ")
		if stage_pending {
			_ = append_builder_exact(&s.pending_commit_surface, " ")
			s.pending_commit_auto_space = true
		}
		s.step_auto_space = true
		last_rid = 0
	}

	if len(s.out_inserted.buf) > prev_inserted_len {
		s.left_brackets = bracket_stack_advance(s.left_brackets, string(s.out_inserted.buf[prev_inserted_len:]))
	}

	if reset_bos || len(extra_surf) > 0 || append_space || (boundary == s.comp.reading && ends_with_sentence_end(s)) {
		s.bos_rid = 0
	} else {
		s.bos_rid = last_rid
	}
	return seg_cut, covered, .None
}

// Commit the whole composition plus any pending romaji atomically without reconverting
// the already-displayed prefix (LT2 & LT3).
@(private = "package")
finalize_whole_commit :: proc(s: ^Session, trigger: Commit_Trigger, agg: ^compose.Effect, line_break_same_key := false) -> Error {
	probe_kana := s.kana_state
	buf: [MAX_KANA_EMIT_BYTES]u8
	out_len := 0
	n_runes := 0
	if s.kana_state.pending_len > 0 && !(trigger == .Secure && s.comp.pending_insert > 0) {
		kana_ok: bool
		out_len, n_runes, kana_ok = kana_flush_state(s.kana_rules, s.kana_pool, &probe_kana, buf[:])
		if !kana_ok {
			return .Bad_Romaji
		}
	}
	flushed_str := string(buf[:out_len])

	// Edge case: flushed pending bytes exceed remaining MAX_READING room or composition is in Convert/Choose.
	if n_runes > 0 && trigger != .Secure &&
		(s.comp.mode == .Convert || s.comp.mode == .Choose || u16(n_runes) > compose.MAX_READING - s.comp.reading) {
		if n_runes > int(compose.MAX_READING) || out_len > len(s.reading_buf) {
			return .Reading_Too_Long
		}
		next_comp := s.comp
		teff := compose.type_kana(&next_comp, u16(n_runes))
		if teff.pass || next_comp.gen == s.comp.gen {
			return .None
		}
		if teff.insert > 0 {
			session_guard_before_commit(s)
		}
		// Pre-reserve total combined output and pre-allocate the flushed tail segment before mutating anything (LT2).
		surf_bytes, read_bytes := measure_prefix_text(s, s.comp.reading, flushed_str, flushed_str)
		if rerr := reserve_commit_buffers(s, surf_bytes, read_bytes, true, trigger == .Enter); rerr != .None {
			return .Out_Of_Memory
		}
		tail_seg, terr := prepare_raw_kana_seg(s, flushed_str, u16(n_runes), 0)
		if terr != .None {
			return .Out_Of_Memory
		}
		used_tail := false
		defer if !used_tail {
			free_session_seg(&tail_seg, s.allocator)
		}

		if teff.insert > 0 {
			_, _, serr := stage_prefix_text(s, teff.insert, false, true, false)
			if serr != .None do return .Out_Of_Memory
			clear_active_composition_buffers(s)
		}
		s.comp = next_comp
		s.kana_state = probe_kana
		agg.insert += teff.insert
		agg.cancel = agg.cancel || teff.cancel
		agg.close_list = agg.close_list || teff.close_list
		if !s.staged_commits && s.comp.pending_insert > 0 {
			_ = session_commit_done(s, .Confirmed)
		}
		_ = append_reading_utf8(s, buf[:out_len], 0)
		install_prepared_raw_seg(s, tail_seg)
		used_tail = true
		// In headless mode (staged_commits == false), complete committing the flushed tail as well.
		// In staged mode, pending_insert already holds the prefix commit so the flushed raw tail stays intact.
		if !s.staged_commits {
			fin_comp := s.comp
			ceff: compose.Effect
			switch trigger {
			case .Enter:
				ceff = compose.enter(&fin_comp)
			case .Finish, .Pass_Mod:
				ceff = compose.finish(&fin_comp)
			case .Secure:
				ceff = compose.set_secure(&fin_comp, true)
			}
			if ceff.insert > 0 {
				_, _, serr := stage_prefix_text(s, ceff.insert, false, true, trigger == .Enter)
				if serr != .None do return .Out_Of_Memory
				s.comp = fin_comp
				agg.insert += ceff.insert
				agg.cancel = agg.cancel || ceff.cancel
				agg.close_list = agg.close_list || ceff.close_list
				clear_active_composition_buffers(s)
				_ = session_commit_done(s, .Confirmed)
			}
		} else {
			agg.keep = s.comp.reading
		}
		if trigger == .Finish {
			strings.builder_reset(&s.last_commit_reading)
			strings.builder_reset(&s.last_commit_surface)
			s.last_commit_keys = {}
		}
		return .None
	}

	next_comp := s.comp
	teff := compose.Effect{}
	ceff: compose.Effect
	if trigger == .Secure && s.comp.pending_insert == 0 && n_runes > 0 && u16(n_runes) > compose.MAX_READING - s.comp.reading {
		if n_runes > int(compose.MAX_READING) {
			return .Reading_Too_Long
		}
		teff = compose.type_kana(&next_comp, u16(n_runes))
		if teff.pass || next_comp.gen == s.comp.gen {
			return .None
		}
		_ = compose.commit_done(&next_comp, .Confirmed)
		ceff = compose.set_secure(&next_comp, true)
		ceff.insert += teff.insert
	} else {
		if n_runes > 0 {
			if n_runes > int(compose.MAX_READING) {
				return .Reading_Too_Long
			}
			teff = compose.type_kana(&next_comp, u16(n_runes))
			if teff.pass || next_comp.gen == s.comp.gen {
				return .None
			}
		}

		switch trigger {
		case .Enter:
			ceff = compose.enter(&next_comp)
		case .Finish, .Pass_Mod:
			ceff = compose.finish(&next_comp)
		case .Secure:
			ceff = compose.set_secure(&next_comp, true)
		}
	}

	if trigger == .Enter && ceff.pass && n_runes == 0 {
		s.comp = next_comp
		agg^ = ceff
		return .None
	}

	if ceff.insert > 0 {
		session_predict_clear(s)
		// Commit-time invariant guard: if the reading-coverage, overlay, or mixed-span invariant
		// fails before commit, replace the staged view with the plain conversion of the full reading
		// (or raw full reading on allocation failure) so typed text is never lost or corrupted.
		session_guard_before_commit(s)
		chosen_batch := capture_commit_chosen_words(s) if trigger == .Enter else Session_Chosen_Batch{}
		stage_pending := trigger != .Secure
		reserve_undo := trigger == .Enter
		// Stage exactly the visible word (or previewed whole-composition / mixed-span choice),
		// retaining its Japanese reading for undo. A zero boundary keeps Japanese segments out of the surface.
		boundary := s.comp.reading
		surface, reading := flushed_str, flushed_str
		is_whole_typed := false
		// The typed word that ends the composition in the bytes still pending (`このopen`).
		mixed_tail_buf: [int(MAX_TYPED_KEYS) + int(kana.MAX_PENDING)]u8
		mixed_tail_len := 0
		raw_pend_buf: [kana.MAX_PENDING]u8
		if has_trailing_pending_mixed_span(s) && s.kana_state.pending_len > 0 {
			pn := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
			copy(raw_pend_buf[:pn], s.kana_state.pending[:pn])
			surface = string(raw_pend_buf[:pn])
			if len(s.display_segs) > 0 {
				last := s.display_segs[len(s.display_segs) - 1].surface
				if len(last) <= MAX_TYPED_KEYS {
					mixed_tail_len = copy(mixed_tail_buf[:], last)
					mixed_tail_len += copy(mixed_tail_buf[mixed_tail_len:], surface)
				}
			}
		}
		word_reading: [int(compose.MAX_READING) * 4 + MAX_KANA_EMIT_BYTES]u8
		if s.english.visible {
			boundary = 0
			surface = english_word(s)
			is_whole_typed = !s.english.pair_visible
			copy(word_reading[:], s.reading_buf[:s.reading_bytes])
			copy(word_reading[s.reading_bytes:], buf[:out_len])
			reading = string(word_reading[:s.reading_bytes + out_len])
		} else if s.comp.mode == .Choose && s.mixed_span_preview && s.mixed_preview_len > 0 {
			boundary = 0
			surface = string(s.mixed_preview_buf[:s.mixed_preview_len])
			is_whole_typed = true
			copy(word_reading[:], s.reading_buf[:s.reading_bytes])
			copy(word_reading[s.reading_bytes:], buf[:out_len])
			reading = string(word_reading[:s.reading_bytes + out_len])
		} else if s.comp.mode == .Choose && s.whole_comp_preview &&
		          s.focused_cand >= 0 && s.focused_cand < len(s.seg_cands) {
			wc := s.seg_cands[s.focused_cand]
			boundary = 0
			surface = wc.surface
			is_whole_typed = wc.pair_form == 0 && (wc.kind == .Halfwidth_Ascii || wc.typed_slot != .None)
			copy(word_reading[:], s.reading_buf[:s.reading_bytes])
			copy(word_reading[s.reading_bytes:], buf[:out_len])
			reading = string(word_reading[:s.reading_bytes + out_len])
		}
		allow_space := trigger == .Enter && !line_break_same_key
		append_space := commit_should_append_space(s, boundary, surface, is_whole_typed, allow_space)
		if boundary > 0 && mixed_tail_len > 0 {
			append_space = commit_should_append_space(s, 0, string(mixed_tail_buf[:mixed_tail_len]), true, allow_space)
		}
		saved_keys: Typed_Keys
		if stage_pending && trigger == .Enter {
			saved_keys = s.typed
			if n_runes > 0 && !saved_keys.overflowed && saved_keys.count > 0 {
				saved_keys.entries[saved_keys.count - 1].reading = u8(s.comp.reading + u16(n_runes))
				saved_keys.entries[saved_keys.count - 1].pending = 0
			}
		}
		_, _, serr := stage_prefix_text(
			s, boundary, trigger == .Secure, stage_pending, reserve_undo, surface, reading, append_space,
		)
		if serr != .None do return .Out_Of_Memory
		s.kana_state = probe_kana
		s.comp = next_comp
		agg.insert += ceff.insert
		agg.cancel = agg.cancel || teff.cancel || ceff.cancel
		agg.close_list = agg.close_list || teff.close_list || ceff.close_list
		agg.pass = ceff.pass
		clear_active_composition_buffers(s)
		if trigger == .Secure {
			s.kana_state = kana.State{}
			s.pending_chosen_words = {}
			strings.builder_reset(&s.pending_commit_reading)
			strings.builder_reset(&s.pending_commit_surface)
			s.pending_commit_keys = {}
			strings.builder_reset(&s.last_commit_reading)
			strings.builder_reset(&s.last_commit_surface)
			s.last_commit_keys = {}
		} else {
			if stage_pending && trigger == .Enter {
				s.pending_commit_keys = saved_keys
				s.pending_chosen_words = chosen_batch
			} else {
				s.pending_commit_keys = {}
				s.pending_chosen_words = {}
			}
			if !s.staged_commits && s.comp.pending_insert > 0 {
				_ = session_commit_done(s, .Confirmed)
			}
			if trigger == .Finish || trigger == .Pass_Mod {
				strings.builder_reset(&s.last_commit_reading)
				strings.builder_reset(&s.last_commit_surface)
				s.last_commit_keys = {}
			}
		}
		return .None
	}

	// No insertion staged (e.g. already empty, blocked by an unconfirmed pending commit, or entering secure mode with pending).
	if trigger == .Secure {
		s.comp = next_comp
		s.kana_state = kana.State{}
		clear_active_composition_buffers(s)
		strings.builder_reset(&s.pending_commit_reading)
		strings.builder_reset(&s.pending_commit_surface)
		s.pending_commit_keys = {}
		strings.builder_reset(&s.last_commit_reading)
		strings.builder_reset(&s.last_commit_surface)
		s.last_commit_keys = {}
		agg.keep = ceff.keep
		agg.cancel = agg.cancel || teff.cancel || ceff.cancel
		agg.close_list = agg.close_list || teff.close_list || ceff.close_list
		agg.pass = ceff.pass
		return .None
	}

	if s.comp.pending_insert > 0 {
		// Blocked by an existing unconfirmed commit: preserve active composition & pending romaji;
		// finish/pass_mod still clear undo eligibility as compose.finish specifies.
		if trigger == .Finish || trigger == .Pass_Mod {
			_ = compose.finish(&s.comp)
			strings.builder_reset(&s.last_commit_reading)
			strings.builder_reset(&s.last_commit_surface)
			s.last_commit_keys = {}
		}
		agg.keep = s.comp.reading
		return .None
	}

	s.comp = next_comp
	agg.keep = ceff.keep
	if trigger == .Finish || trigger == .Pass_Mod {
		strings.builder_reset(&s.last_commit_reading)
		strings.builder_reset(&s.last_commit_surface)
		s.last_commit_keys = {}
	}
	return .None
}

// Commit leading `boundary` kana via `core/compose.trim` (cap at 40/48 or sentence end, design 7.3).
// Reserves all output/pending buffers before mutating composition state (LT2).
@(private = "package")
commit_prefix_boundary :: proc(s: ^Session, boundary: u16, reset_bos: bool) -> (compose.Effect, Error) {
	next_comp := s.comp
	eff := compose.trim(&next_comp, boundary)
	if eff.pass || eff.insert == 0 {
		s.comp = next_comp
		return eff, .None
	}
	session_guard_before_commit(s)

	cut_n := eff.insert
	rem_kana := next_comp.reading
	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))

	aligned_cut := 0
	aligned_cov: u16 = 0
	shifted_surf_bytes := 0
	for sg, i in s.display_segs {
		if sg.end <= cut_n {
			aligned_cov = sg.end
			aligned_cut = i + 1
		} else {
			shifted_surf_bytes += len(sg.surface)
		}
	}
	will_keep_shifted := rem_kana > 0 && eff.convert &&
		aligned_cut > 0 && aligned_cut <= len(s.display_segs) && aligned_cov == cut_n &&
		display_segs_valid(s, s.display_segs[:])

	fallback_raw_seg: Session_Segment
	has_fallback_raw := false
	used_fallback_raw := false
	defer if has_fallback_raw && !used_fallback_raw {
		free_session_seg(&fallback_raw_seg, s.allocator)
	}
	if rem_kana > 0 {
		if will_keep_shifted {
			if rerr := reserve(&s.out_marked.buf, shifted_surf_bytes + pend_n); rerr != .None {
				return compose.Effect{}, .Out_Of_Memory
			}
			if pend_n > 0 {
				if perr := reserve(&s.out_pending.buf, pend_n); perr != .None {
					return compose.Effect{}, .Out_Of_Memory
				}
			}
		} else {
			cut_byte := int(s.rune_offs[cut_n])
			rem_rd := string(s.reading_buf[cut_byte:s.reading_bytes])
			seg, ferr := prepare_raw_kana_seg(s, rem_rd, rem_kana, pend_n)
			if ferr != .None {
				return compose.Effect{}, .Out_Of_Memory
			}
			fallback_raw_seg = seg
			has_fallback_raw = true
		}
	} else if pend_n > 0 {
		if rerr := reserve(&s.out_marked.buf, pend_n); rerr != .None {
			return compose.Effect{}, .Out_Of_Memory
		}
		if perr := reserve(&s.out_pending.buf, pend_n); perr != .None {
			return compose.Effect{}, .Out_Of_Memory
		}
	}

	seg_cut, covered, serr := stage_prefix_text(s, cut_n, reset_bos, true, false)
	if serr != .None {
		return compose.Effect{}, .Out_Of_Memory
	}
	s.comp = next_comp
	s.pending_commit_keys = {}
	typed_keys_on_prefix_trim(s, cut_n)
	decided_mixed_on_trim(s, cut_n)
	s.step_trim_cut += cut_n
	if !s.staged_commits && s.comp.pending_insert > 0 {
		_ = session_commit_done(s, .Confirmed)
	}

	if s.settled_end > cut_n {
		s.settled_end -= cut_n
	} else {
		s.settled_end = 0
	}
	// Shift settled_segs identically to settled_end.
	si := 0
	for si < len(s.settled_segs) {
		if s.settled_segs[si].end <= cut_n {
			free_session_seg(&s.settled_segs[si], s.allocator)
			ordered_remove(&s.settled_segs, si)
		} else if s.settled_segs[si].start < cut_n {
			clear_session_segs(&s.settled_segs, s.allocator)
			s.settled_end = 0
			break
		} else {
			s.settled_segs[si].start -= cut_n
			s.settled_segs[si].end -= cut_n
			si += 1
		}
	}

	s.scores_invalid_gen = 0
	clear_pending_model(s)
	clear_scored_cands(s)
	clear_last_cands(s)
	clear_seg_cands(s)

	// Shift remaining reading bytes down to index 0.
	cut_byte := int(s.rune_offs[cut_n])
	rem_bytes := s.reading_bytes - cut_byte
	if rem_bytes > 0 {
		copy(s.reading_buf[:rem_bytes], s.reading_buf[cut_byte:s.reading_bytes])
	}
	s.reading_bytes = rem_bytes
	_ = rebuild_rune_offs(s)

	// Shift display_segs and prev_segs.
	if seg_cut > 0 && seg_cut <= len(s.display_segs) && covered == cut_n {
		for i in 0 ..< seg_cut {
			free_session_seg(&s.display_segs[i], s.allocator)
		}
		rem_segs := len(s.display_segs) - seg_cut
		for i in 0 ..< rem_segs {
			sg := s.display_segs[seg_cut + i]
			sg.start -= cut_n
			sg.end -= cut_n
			s.display_segs[i] = sg
		}
		resize(&s.display_segs, rem_segs)
	} else {
		clear_session_segs(&s.display_segs, s.allocator)
	}

	// Shift prev_segs similarly.
	pi := 0
	for pi < len(s.prev_segs) {
		if s.prev_segs[pi].start < cut_n {
			free_session_seg(&s.prev_segs[pi], s.allocator)
			ordered_remove(&s.prev_segs, pi)
		} else {
			s.prev_segs[pi].start -= cut_n
			s.prev_segs[pi].end -= cut_n
			pi += 1
		}
	}

	// Shift constraints.
	ci := 0
	for ci < len(s.constraints) {
		c := s.constraints[ci]
		if c.start < cut_n {
			if c.value != "" do delete(c.value, s.allocator)
			ordered_remove(&s.constraints, ci)
		} else {
			s.constraints[ci].start -= cut_n
			s.constraints[ci].end -= cut_n
			ci += 1
		}
	}

	reset(s.eng)

	if s.comp.reading == 0 {
		clear_session_segs(&s.display_segs, s.allocator)
		clear_session_segs(&s.prev_segs, s.allocator)
		clear_session_segs(&s.settled_segs, s.allocator)
		clear_constraints(&s.constraints, s.allocator)
		s.focused_seg = 0
		s.raw_last_seg = false
	} else if eff.convert {
		if !display_segs_valid(s, s.display_segs[:]) && has_fallback_raw {
			install_prepared_raw_seg(s, fallback_raw_seg)
			used_fallback_raw = true
		}
		if s.focused_seg >= len(s.display_segs) {
			s.focused_seg = max(0, len(s.display_segs) - 1)
		}
		// Post-trim re-conversion is best-effort once the prefix is committed: display_segs
		// already covers [0, s.comp.reading) and out_marked already has sufficient capacity (LT2).
		if sync_prev_segs_from_display(s) == .None {
			if run_conversion(s, true) == .None {
				if try_settle(s) == .None {
					_ = sync_prev_segs_from_display(s)
				}
			}
		}
	} else {
		if has_fallback_raw {
			install_prepared_raw_seg(s, fallback_raw_seg)
			used_fallback_raw = true
		}
		s.focused_seg = 0
		clear_session_segs(&s.prev_segs, s.allocator)
		if eff.request && !s.comp.live {
			populate_classic_cands(s)
		}
	}
	return eff, .None
}

// Enforce the 40/48 kana cap via `core/segs.commit_boundary` (design 7.3).
@(private = "package")
try_cap_trim :: proc(s: ^Session, agg_eff: ^compose.Effect) -> Error {
	if s.comp.mode != .Edit || s.comp.reading <= segs.CAP_SOFT || len(s.display_segs) == 0 {
		return .None
	}
	m := min(len(s.display_segs), int(segs.MAX_SEGMENTS))
	core_arr: [segs.MAX_SEGMENTS]segs.Segment
	for i in 0 ..< m {
		core_arr[i] = segs.Segment{start = s.display_segs[i].start, end = s.display_segs[i].end}
	}
	boundary := segs.commit_boundary(core_arr[:m], u32(m), s.comp.reading, s.settled_end)
	if boundary == 0 {
		return .None
	}
	teff, err := commit_prefix_boundary(s, boundary, false)
	if err != .None do return err
	if teff.insert > 0 && !s.step_started_new_comp {
		s.step_prefix_committed = true
	}
	agg_eff.insert += teff.insert
	agg_eff.keep = teff.keep
	agg_eff.cancel = agg_eff.cancel || teff.cancel
	agg_eff.request = teff.request
	agg_eff.convert = agg_eff.convert || teff.convert
	return .None
}

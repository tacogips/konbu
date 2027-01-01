package engine

import "core:strings"
import "konbu:core/compose"

// Reason returned by `session_check_invariant` when a session invariant fails.
Session_Invariant_Error :: enum u8 {
	None,
	Empty_Mode_Dirty,
	Reading_Bytes_Invalid,
	Display_Coverage_Invalid,
	Display_Empty_Surface,
	Decided_Mixed_Count_Invalid,
	Decided_Mixed_Out_Of_Bounds,
	Decided_Mixed_Overlap,
	Decided_Mixed_Key_Mismatch,
	Decided_Mixed_Display_Mismatch,
	English_Word_Mismatch,
	Preview_State_Invalid,
	Model_Reading_Empty,
	Predict_State_Invalid,
}

// True iff `sp` lies inside `[0, s.comp.reading)` and, when it is an ASCII mixed span,
// matches the exact typed printable ASCII keys at `[sp.start, sp.end)` without crossing a
// voicing key (or, in Romaji mode, forms a coupled `<stem> + <synthetic particle>` pair
// with an adjacent non-ASCII particle span in `siblings` whose combined `[sp.start, sp2.end)`
// matches `sp.surf + synthetic_particle_romaji(sp2.surf)`). Non-ASCII synthetic particle spans
// (`を`/`に`/`の`/`は`/`と`) require only valid bounds.
@(private = "package")
session_mixed_span_matches_typed :: proc(
	s: ^Session,
	bm: ^Key_Boundary_Map,
	sp: ^Mixed_Span,
	siblings: []Mixed_Span = nil,
) -> bool {
	if s == nil || sp == nil {
		return false
	}
	if sp.start >= sp.end || sp.end > s.comp.reading || sp.surf_len == 0 || int(sp.surf_len) > len(sp.surf_buf) {
		return false
	}
	if !is_ascii_mixed_span(sp) {
		return true
	}
	if bm == nil {
		return false
	}
	sbuf: [64]u8
	fbuf: [64]u8
	seg_surf, _, has_voicing, _, ok := extract_span_typed(
		s, bm, sp.start, sp.end, sbuf[:], fbuf[:], sp.has_trailing_pend,
	)
	if ok && !has_voicing && seg_surf == string(sp.surf_buf[:sp.surf_len]) {
		return true
	}
	if !s.kana_mode && !sp.has_trailing_pend && len(siblings) > 0 {
		sp_surf := string(sp.surf_buf[:sp.surf_len])
		for i in 0 ..< len(siblings) {
			sp2 := siblings[i]
			if sp2.start != sp.end || sp2.end <= sp2.start || sp2.end > s.comp.reading || is_ascii_mixed_span(&sp2) {
				continue
			}
			p_romaji, p_ok := synthetic_particle_romaji(string(sp2.surf_buf[:sp2.surf_len]))
			if !p_ok {
				continue
			}
			comb_surf, _, comb_hv, _, comb_ok := extract_span_typed(
				s, bm, sp.start, sp2.end, sbuf[:], fbuf[:], false,
			)
			if comb_ok && !comb_hv && len(comb_surf) == len(sp_surf) + len(p_romaji) &&
			   comb_surf[:len(sp_surf)] == sp_surf && comb_surf[len(sp_surf):] == p_romaji {
				return true
			}
		}
	}
	return false
}

// Remove any `s.decided_mixed` span that is out of bounds, overlaps an earlier kept span,
// or no longer matches the exact typed keys at its position. Returns true iff any span was removed.
@(private = "package")
decided_mixed_prune_invalid :: proc(s: ^Session) -> bool {
	if s == nil || s.decided_mixed_count == 0 {
		return false
	}
	if s.comp.reading == 0 {
		decided_mixed_clear(s)
		return true
	}
	bm, bm_ok := extract_key_boundaries(s, s.settled_end)
	bm_ptr: ^Key_Boundary_Map = &bm if bm_ok else nil

	n := min(s.decided_mixed_count, MAX_DECIDED_MIXED)
	orig := s.decided_mixed
	w := 0
	removed := (s.decided_mixed_count != n)
	for i in 0 ..< n {
		sp := orig[i]
		if !session_mixed_span_matches_typed(s, bm_ptr, &sp, orig[:n]) {
			removed = true
			continue
		}
		overlaps := false
		for j in 0 ..< w {
			if s.decided_mixed[j].start < sp.end && sp.start < s.decided_mixed[j].end {
				overlaps = true
				break
			}
		}
		if overlaps {
			removed = true
			continue
		}
		s.decided_mixed[w] = sp
		w += 1
	}
	// If any non-ASCII synthetic particle span was dropped due to overlap/bounds,
	// ensure no surviving coupled ASCII stem remains without its particle partner.
	if removed && w > 0 {
		w2 := 0
		kept := s.decided_mixed
		for i in 0 ..< w {
			sp := kept[i]
			if !session_mixed_span_matches_typed(s, bm_ptr, &sp, kept[:w]) {
				continue
			}
			s.decided_mixed[w2] = sp
			w2 += 1
		}
		w = w2
	}
	for i in w ..< min(s.decided_mixed_count, MAX_DECIDED_MIXED) {
		s.decided_mixed[i] = {}
	}
	s.decided_mixed_count = w
	return removed
}

// Check the session text-integrity invariant (zero heap allocations):
// 1. Empty mode (with no pending bytes) has zero reading, zero `reading_bytes`, zero `display_segs`,
//    zero `decided_mixed_count`, and no active English/preview overlays.
// 2. `reading_bytes` and `rune_offs[comp.reading]` are consistent, and `display_segs` contiguously
//    tiles `[0, comp.reading)` with exact reading reconstruction and non-empty surfaces.
// 3. Every mixed (Latin) span in `decided_mixed` is in bounds, non-overlapping, matches the exact
//    typed keys at `[start, end)` without crossing a voicing key, and matches `display_segs` during
//    live non-escaped non-English Edit.
// 4. Whenever `reading > 0 || pending_len > 0`, `english.visible` / `english.pair_visible` have valid
//    backing surfaces (`english_word(s) == typed_keys_whole_live(s)` when `!pair_visible`).
// 5. Choose-mode `mixed_span_preview` and `whole_comp_preview` are mutually exclusive, in bounds,
//    non-empty, and consistent with the focused candidate and typed keys; neither is set outside Choose.
// 6. For any non-empty reading, `session_model_reading` produces a non-empty string.
session_check_invariant :: proc(s: ^Session) -> (ok: bool, err: Session_Invariant_Error) {
	if s == nil {
		return false, .Empty_Mode_Dirty
	}
	n_runes := s.comp.reading
	if s.comp.mode == .Empty && s.kana_state.pending_len == 0 {
		if n_runes != 0 || s.reading_bytes != 0 || len(s.display_segs) != 0 ||
		   s.decided_mixed_count != 0 || s.english.visible || s.english.pair_visible ||
		   s.mixed_span_preview || s.whole_comp_preview ||
		   s.predict.visible || len(s.predict.phrase) != 0 {
			return false, .Empty_Mode_Dirty
		}
		return true, .None
	}
	if s.reading_bytes < 0 || s.reading_bytes > len(s.reading_buf) ||
	   int(n_runes) > int(compose.MAX_READING) ||
	   int(s.rune_offs[n_runes]) != s.reading_bytes {
		return false, .Reading_Bytes_Invalid
	}
	if n_runes == 0 {
		if len(s.display_segs) != 0 {
			return false, .Display_Coverage_Invalid
		}
	} else {
		if !display_segs_valid(s, s.display_segs[:]) {
			return false, .Display_Coverage_Invalid
		}
		for sg in s.display_segs {
			if len(sg.surface) == 0 {
				return false, .Display_Empty_Surface
			}
		}
	}

	if s.decided_mixed_count < 0 || s.decided_mixed_count > MAX_DECIDED_MIXED {
		return false, .Decided_Mixed_Count_Invalid
	}
	if s.decided_mixed_count > 0 {
		bm, bm_ok := extract_key_boundaries(s, s.settled_end)
		bm_ptr: ^Key_Boundary_Map = &bm if bm_ok else nil
		for i in 0 ..< s.decided_mixed_count {
			sp := s.decided_mixed[i]
			if sp.start >= sp.end || sp.end > n_runes || sp.surf_len == 0 || int(sp.surf_len) > len(sp.surf_buf) {
				return false, .Decided_Mixed_Out_Of_Bounds
			}
			for j in i + 1 ..< s.decided_mixed_count {
				sp2 := s.decided_mixed[j]
				if sp.start < sp2.end && sp2.start < sp.end {
					return false, .Decided_Mixed_Overlap
				}
			}
			if !session_mixed_span_matches_typed(s, bm_ptr, &sp, s.decided_mixed[:s.decided_mixed_count]) {
				return false, .Decided_Mixed_Key_Mismatch
			}
		}
		if s.comp.mode == .Edit && s.comp.live && !s.comp.escaped && !s.english.visible &&
		   n_runes > 0 && s.eng != nil && dict_loaded(s.eng.dict) {
			for i in 0 ..< s.decided_mixed_count {
				sp := s.decided_mixed[i]
				overlapped_by_constraint := false
				for c in s.constraints {
					if c.start < sp.end && sp.start < c.end {
						overlapped_by_constraint = true
						break
					}
				}
				if overlapped_by_constraint {
					continue
				}
				// Right after Backspace (`raw_last_seg`), the trailing segment is intentionally
				// shown as raw reading until the next edit or conversion.
				if s.raw_last_seg && len(s.display_segs) > 0 {
					last_sg := s.display_segs[len(s.display_segs) - 1]
					if last_sg.start < sp.end && sp.start < last_sg.end && last_sg.surface == last_sg.reading {
						continue
					}
				}
				sp_surf := string(sp.surf_buf[:sp.surf_len])
				matched_span := false
				sbuf: [MAX_MIXED_SURF_BYTES]u8
				pos := 0
				in_span := false
				for sg in s.display_segs {
					if !in_span {
						if sg.start == sp.start {
							in_span = true
						} else if sg.start > sp.start {
							break
						} else {
							continue
						}
					}
					if pos + len(sg.surface) > len(sbuf) {
						break
					}
					copy(sbuf[pos:pos + len(sg.surface)], transmute([]u8)sg.surface)
					pos += len(sg.surface)
					if sg.end == sp.end {
						matched_span = string(sbuf[:pos]) == sp_surf
						break
					} else if sg.end > sp.end {
						break
					}
				}
				if !matched_span {
					return false, .Decided_Mixed_Display_Mismatch
				}
			}
		}
	}

	if s.english.visible {
		if s.english.pair_visible {
			if n_runes == 0 || s.english.pair_len <= 0 || s.english.pair_len > len(s.english.pair_buf) {
				return false, .English_Word_Mismatch
			}
		} else {
			w := english_word(s)
			if len(w) == 0 {
				return false, .English_Word_Mismatch
			}
			tbuf: [MAX_TYPED_KEYS]u8
			tw, _, tok := typed_keys_whole_live(s, tbuf[:])
			if !tok || tw != w {
				return false, .English_Word_Mismatch
			}
		}
	} else if s.english.pair_visible {
		return false, .English_Word_Mismatch
	}

	if s.comp.mode == .Choose {
		if s.mixed_span_preview && s.whole_comp_preview {
			return false, .Preview_State_Invalid
		}
		if s.mixed_span_preview {
			if n_runes == 0 || s.mixed_preview_len <= 0 || s.mixed_preview_len > len(s.mixed_preview_buf) ||
			   s.focused_cand < 0 || s.focused_cand >= len(s.seg_cands) {
				return false, .Preview_State_Invalid
			}
			cand := s.seg_cands[s.focused_cand]
			if cand.span_end <= cand.span_start || cand.span_end > n_runes || len(cand.surface) == 0 {
				return false, .Preview_State_Invalid
			}
			fix_end := cand.span_split if (cand.span_split > cand.span_start && cand.span_split < cand.span_end) else cand.span_end
			bm, bm_ok := extract_key_boundaries(s, s.settled_end)
			if !bm_ok {
				return false, .Preview_State_Invalid
			}
			sbuf: [64]u8
			fbuf: [64]u8
			ps, _, _, _, pok := extract_span_typed(s, &bm, cand.span_start, fix_end, sbuf[:], fbuf[:], false)
			if !pok || len(ps) == 0 {
				return false, .Preview_State_Invalid
			}
			if cand.span_split == 0 && cand.surface != ps {
				return false, .Preview_State_Invalid
			}
			preview := string(s.mixed_preview_buf[:s.mixed_preview_len])
			if !strings.contains(preview, ps) {
				return false, .Preview_State_Invalid
			}
			if (cand.span_start > 0 || fix_end < n_runes) && len(preview) <= len(ps) {
				return false, .Preview_State_Invalid
			}
		}
		if s.whole_comp_preview {
			if n_runes == 0 || s.focused_cand < 0 || s.focused_cand >= len(s.seg_cands) {
				return false, .Preview_State_Invalid
			}
			wc := s.seg_cands[s.focused_cand]
			if !wc.whole_comp || len(wc.surface) == 0 {
				return false, .Preview_State_Invalid
			}
		}
	} else if s.mixed_span_preview || s.whole_comp_preview {
		return false, .Preview_State_Invalid
	}

	if s.predict.visible || len(s.predict.phrase) > 0 {
		if s.comp.mode != .Edit || s.comp.secure || s.comp.escaped || s.comp.pending_insert > 0 ||
		   s.predict.gen != s.comp.gen || len(s.predict.phrase) == 0 ||
		   s.predict.replace_start > n_runes {
			return false, .Predict_State_Invalid
		}
		if s.predict.visible && !s.predict.is_exact {
			if s.predict.kind == .Kana && (s.predict.replace_start >= n_runes || int(n_runes - s.predict.replace_start) < USER_DICT_MIN_PREFIX_RUNES) {
				return false, .Predict_State_Invalid
			}
			if s.predict.kind == .Other && int(s.predict.typed_letters_len) < USER_DICT_MIN_PREFIX_RUNES {
				return false, .Predict_State_Invalid
			}
		}
	}

	if n_runes > 0 {
		mrd_buf: [MAX_MIXED_SURF_BYTES]u8
		if len(session_model_reading(s, mrd_buf[:])) == 0 {
			return false, .Model_Reading_Empty
		}
	}
	return true, .None
}

// Commit-time invariant guard: run before staging any commit so that whenever the session
// invariant fails, broken overlays/segments are replaced with a plain unconstrained conversion
// of the full active reading (or cleared `display_segs` on allocation failure so
// `stage_prefix_text` deterministically emits raw `s.reading_buf` with zero extra allocation).
@(private = "package")
session_guard_before_commit :: proc(s: ^Session) {
	if s == nil || (s.comp.reading == 0 && s.kana_state.pending_len == 0) {
		return
	}
	// Never let an active prediction survive into any non-Take_Prediction commit path.
	session_predict_clear(s)
	if inv_ok, _ := session_check_invariant(s); inv_ok {
		return
	}
	if !session_plain_full_reading_conversion(s) {
		clear_session_segs(&s.display_segs, s.allocator)
	}
	s.invariant_commit_fallbacks += 1
}

// Recover `s.display_segs` to a plain unconstrained conversion of the full active reading
// (falling back to the raw full reading if conversion returns nothing or fails allocation).
// Used by the commit-time invariant guard so typed text is never lost or corrupted on commit.
@(private = "package")
session_plain_full_reading_conversion :: proc(s: ^Session) -> bool {
	if s == nil {
		return false
	}
	s.english.visible = false
	s.english.pair_visible = false
	s.mixed_span_preview = false
	s.mixed_preview_len = 0
	s.whole_comp_preview = false
	decided_mixed_clear(s)

	if s.comp.reading == 0 {
		clear_session_segs(&s.display_segs, s.allocator)
		return true
	}
	if s.reading_bytes >= 0 && s.reading_bytes <= len(s.reading_buf) &&
	   int(s.comp.reading) <= int(compose.MAX_READING) &&
	   int(s.rune_offs[s.comp.reading]) != s.reading_bytes {
		_ = rebuild_rune_offs(s)
	}

	rd := active_reading(s)
	if len(rd) == 0 {
		return false
	}
	if s.eng != nil && dict_loaded(s.eng.dict) {
		cres, cerr := convert(s.eng, rd, nil, s.bos_rid, 1, false, s.allocator)
		if cerr == .None {
			defer free_convert_result(&cres, s.allocator)
			if len(cres.candidates) > 0 && len(cres.candidates[0].segs) > 0 {
				top := cres.candidates[0]
				next_disp, derr := make([dynamic]Session_Segment, 0, len(top.segs), s.allocator)
				if derr == .None {
					built_ok := true
					for csg in top.segs {
						rc, rerr := strings.clone(csg.reading, s.allocator)
						if rerr != .None {
							built_ok = false
							break
						}
						sc, serr := strings.clone(csg.surface, s.allocator)
						if serr != .None {
							delete(rc, s.allocator)
							built_ok = false
							break
						}
						if _, aerr := append(&next_disp, Session_Segment{
							start           = csg.start,
							end             = csg.end,
							reading         = rc,
							surface         = sc,
							first_lid       = csg.first_lid,
							last_rid        = csg.last_rid,
							has_proper_noun = csg.has_proper_noun,
						}); aerr != .None {
							delete(rc, s.allocator)
							delete(sc, s.allocator)
							built_ok = false
							break
						}
					}
					if built_ok && display_segs_valid(s, next_disp[:]) {
						clear_session_segs(&s.display_segs, s.allocator)
						delete(s.display_segs)
						s.display_segs = next_disp
						return true
					}
					clear_session_segs(&next_disp, s.allocator)
					delete(next_disp)
				}
			}
		}
	}
	return set_raw_kana_display(s) == .None
}

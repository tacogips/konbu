package engine

import "core:unicode/utf8"
import "konbu:core/choice"
import "konbu:core/compose"

// Own-choice preference rule, lookup budget, note tracking, and Space-list ordering
// (design-docs/own-choices.md §1, §2, §7, §8; REVIEW findings L1, L2).
//
// Core invariant:
// - `core/rank` and its proofs/scores are untouched.
// - Pure threshold/selection/eviction math lives in Lean-proved `core/choice`.
// - Empty record (or nil/disabled store) produces identical results byte-for-byte.

CHOICE_MAX_LOOKUPS :: 64

@(private = "package")
Diff_Span :: struct {
	start:          u16,
	end:            u16,
	b_seg_start:    int,
	b_seg_end:      int,
	x_seg_start:    int,
	x_seg_end:      int,
	b_proper_noun:  bool,
	x_proper_noun:  bool,
}

@(private = "file")
Lookup_Cache_Entry :: struct {
	fp:     u64,
	weight: u32,
}

@(private = "package")
Lookup_Budget :: struct {
	store:   ^Choice_Store,
	entries: [CHOICE_MAX_LOOKUPS]Lookup_Cache_Entry,
	count:   int,
	exceeded: bool,
}

@(private = "package")
lookup_budget_get :: proc(lb: ^Lookup_Budget, reading: string, surface: string) -> (weight: u32, ok: bool) {
	if lb == nil || lb.store == nil || !lb.store.enabled || !lb.store.has_key || lb.exceeded {
		return 0, false
	}
	fp := choice_fingerprint(lb.store.key, reading, surface)
	for i in 0 ..< lb.count {
		if lb.entries[i].fp == fp {
			return lb.entries[i].weight, true
		}
	}
	if lb.count >= CHOICE_MAX_LOOKUPS {
		lb.exceeded = true
		return 0, false
	}
	w := choice_record_weight(&lb.store.record, fp)
	lb.entries[lb.count] = Lookup_Cache_Entry{fp = fp, weight = w}
	lb.count += 1
	return w, true
}

// ---------------------------------------------------------------------------
// K(s) non-kana subsequence & difference kind classification (design-docs/own-choices.md §1)
// ---------------------------------------------------------------------------

// Extract non-kana runes K(s) into `out`, returning count.
// Kana = U+3041–U+3096 and U+30A1–U+30FE (so ー is kana, 々 is not).
@(private = "file")
extract_non_kana :: proc "contextless" (s: string, out: []rune) -> int {
	n := 0
	pos := 0
	for pos < len(s) {
		r, w := utf8.decode_rune_in_string(s[pos:])
		if w <= 0 {
			break
		}
		pos += w
		if !choice_is_kana(r) {
			if n < len(out) {
				out[n] = r
			}
			n += 1
		}
	}
	return n
}

// True iff `a` is an ordered subsequence of `b`.
@(private = "file")
is_rune_subseq :: proc "contextless" (a: []rune, b: []rune) -> bool {
	if len(a) > len(b) {
		return false
	}
	j := 0
	for r in a {
		found := false
		for j < len(b) {
			if b[j] == r {
				j += 1
				found = true
				break
			}
			j += 1
		}
		if !found {
			return false
		}
	}
	return true
}

// Classify a single differing pair (b_surf, x_surf) with proper-noun flags (design-docs/own-choices.md §1).
choice_classify_pair :: proc "contextless" (
	b_surf: string,
	x_surf: string,
	b_is_name: bool,
	x_is_name: bool,
) -> u8 {
	if b_is_name && x_is_name {
		return choice.KIND_NAME
	}
	kb_buf: [128]rune
	kx_buf: [128]rune
	nb := extract_non_kana(b_surf, kb_buf[:])
	nx := extract_non_kana(x_surf, kx_buf[:])
	if nb > len(kb_buf) || nx > len(kx_buf) {
		return choice.KIND_OTHER
	}
	kb := kb_buf[:nb]
	kx := kx_buf[:nx]
	if is_rune_subseq(kx, kb) {
		return choice.KIND_FEWER_KANJI
	}
	if is_rune_subseq(kb, kx) {
		return choice.KIND_MORE_KANJI
	}
	return choice.KIND_OTHER
}

@(private = "file")
join_seg_reading :: proc "contextless" (segs: []Segment_Output, buf: []u8) -> (string, bool) {
	n := 0
	for sg in segs {
		if n + len(sg.reading) > len(buf) {
			return "", false
		}
		copy(buf[n : n + len(sg.reading)], sg.reading)
		n += len(sg.reading)
	}
	return string(buf[:n]), true
}

@(private = "file")
join_seg_surface :: proc "contextless" (segs: []Segment_Output, buf: []u8) -> (string, bool) {
	n := 0
	for sg in segs {
		if n + len(sg.surface) > len(buf) {
			return "", false
		}
		copy(buf[n : n + len(sg.surface)], sg.surface)
		n += len(sg.surface)
	}
	return string(buf[:n]), true
}

// Find minimal common-boundary spans where B and X differ in surface (design-docs/own-choices.md §1).
// Returns (span_count, ok). `ok == false` if segments don't align or overflow `out`.
@(private = "package")
find_diff_spans :: proc "contextless" (
	b_segs: []Segment_Output,
	x_segs: []Segment_Output,
	out: []Diff_Span,
) -> (int, bool) {
	if len(b_segs) == 0 || len(x_segs) == 0 {
		return 0, false
	}
	n_out := 0
	i := 0
	j := 0
	eb: u16 = 0
	ex: u16 = 0
	s0: u16 = 0
	b0 := 0
	x0 := 0
	sb_buf: [512]u8
	sx_buf: [512]u8

	for i < len(b_segs) || j < len(x_segs) {
		if eb <= ex {
			if i >= len(b_segs) {
				return 0, false
			}
			eb = b_segs[i].end
			i += 1
		} else {
			if j >= len(x_segs) {
				return 0, false
			}
			ex = x_segs[j].end
			j += 1
		}
		for ex < eb {
			if j >= len(x_segs) {
				return 0, false
			}
			ex = x_segs[j].end
			j += 1
		}
		for eb < ex {
			if i >= len(b_segs) {
				return 0, false
			}
			eb = b_segs[i].end
			i += 1
		}
		if eb == ex {
			sb, bok := join_seg_surface(b_segs[b0:i], sb_buf[:])
			sx, xok := join_seg_surface(x_segs[x0:j], sx_buf[:])
			if !bok || !xok {
				return 0, false
			}
			if sb != sx {
				if n_out >= len(out) {
					return 0, false
				}
				bpn := false
				for bi in b0 ..< i {
					if b_segs[bi].has_proper_noun {
						bpn = true
						break
					}
				}
				xpn := false
				for xi in x0 ..< j {
					if x_segs[xi].has_proper_noun {
						xpn = true
						break
					}
				}
				out[n_out] = Diff_Span{
					start         = s0,
					end           = eb,
					b_seg_start   = b0,
					b_seg_end     = i,
					x_seg_start   = x0,
					x_seg_end     = j,
					b_proper_noun = bpn,
					x_proper_noun = xpn,
				}
				n_out += 1
			}
			s0 = eb
			b0 = i
			x0 = j
		}
	}
	if eb != ex {
		return 0, false
	}
	return n_out, true
}

// Classify a multi-span candidate diff (design-docs/own-choices.md §1):
// - name: every span is proper noun in both
// - fewer kanji: every span has K(X) subseq K(B)
// - more kanji: every span has K(X) subseq K(B) or K(B) subseq K(X)
// - other word: otherwise
@(private = "package")
classify_spans :: proc "contextless" (
	b_segs: []Segment_Output,
	x_segs: []Segment_Output,
	spans: []Diff_Span,
) -> (kind: u8, all_x_name: bool, ok: bool) {
	if len(spans) == 0 {
		return choice.KIND_OTHER, false, false
	}
	all_both_name := true
	all_x_name = true
	sb_buf: [512]u8
	sx_buf: [512]u8
	for sp in spans {
		if !sp.x_proper_noun {
			all_x_name = false
		}
		if !(sp.b_proper_noun && sp.x_proper_noun) {
			all_both_name = false
		}
	}
	if all_both_name {
		return choice.KIND_NAME, true, true
	}
	res := choice.KIND_FEWER_KANJI
	for sp in spans {
		sb, bok := join_seg_surface(b_segs[sp.b_seg_start:sp.b_seg_end], sb_buf[:])
		sx, xok := join_seg_surface(x_segs[sp.x_seg_start:sp.x_seg_end], sx_buf[:])
		if !bok || !xok {
			return choice.KIND_OTHER, all_x_name, false
		}
		k := choice_classify_pair(sb, sx, false, false)
		if k == choice.KIND_OTHER {
			return choice.KIND_OTHER, all_x_name, true
		}
		if k == choice.KIND_MORE_KANJI {
			res = choice.KIND_MORE_KANJI
		}
	}
	return res, all_x_name, true
}

// ---------------------------------------------------------------------------
// Store binding & session lifecycle helpers (§6, §7)
// ---------------------------------------------------------------------------

// Bind or unbind the shared Choice_Store on `s`. Pass `nil` when disabled or secure.
session_set_choice_store :: proc(s: ^Session, store: ^Choice_Store) {
	if s == nil {
		return
	}
	if store == nil || !store.enabled || s.comp.secure {
		s.choice_store = nil
	} else {
		s.choice_store = store
	}
}

// Drop all in-flight notes, pending batch, and held batch on `s`.
own_choice_drop_all :: proc "contextless" (s: ^Session) {
	if s == nil {
		return
	}
	s.choice = {}
}

// Drop only composition-local notes (Escape in Edit/Convert, abort_mark, reset).
own_choice_drop_notes :: proc "contextless" (s: ^Session) {
	if s == nil {
		return
	}
	s.choice.notes = {}
}

// Drop held batch without enqueuing (undo succeeded, .Still_Unknown, secure field).
own_choice_drop_held :: proc "contextless" (s: ^Session) {
	if s == nil {
		return
	}
	s.choice.held_batch = {}
}

// Flush held batch into `s.choice_store`'s queue (clear_entry_undo when not indeterminate,
// .Char on empty session, newer Return, destroy_session_entry).
own_choice_flush_held :: proc(s: ^Session) -> bool {
	if s == nil || s.choice.held_batch.count == 0 {
		return false
	}
	if s.choice_store == nil || s.comp.secure {
		s.choice.held_batch = {}
		return false
	}
	return choice_store_enqueue_batch(s.choice_store, &s.choice.held_batch)
}

// Handle `.Char` key on an empty non-secure session before key processing (design-docs/own-choices.md §6 item 1):
// moves held batch to queue, then settles the store in memory (no file I/O).
@(private = "package")
own_choice_before_new_comp :: proc(s: ^Session) {
	if s == nil || s.comp.secure || s.choice_store == nil {
		return
	}
	if s.comp.mode != .Empty || s.kana_state.pending_len > 0 {
		return
	}
	_ = own_choice_flush_held(s)
	_ = choice_store_settle(s.choice_store)
}

// Consume and clear the flag reporting whether the last confirmed commit produced a choice batch.
own_choice_take_commit_queued :: proc(s: ^Session) -> bool {
	if s == nil {
		return false
	}
	v := s.choice.last_commit_queued
	s.choice.last_commit_queued = false
	return v
}

// Handle staged commit completion in `session_commit_done` (design-docs/own-choices.md §7).
@(private = "package")
own_choice_on_commit_done :: proc(s: ^Session, status: compose.Commit_Result) {
	if s == nil {
		return
	}
	s.choice.last_commit_queued = false
	switch status {
	case .Confirmed:
		if s.choice.pending_batch.count == 0 {
			return
		}
		if s.choice_store == nil || s.comp.secure {
			s.choice.pending_batch = {}
			return
		}
		if s.comp.undo > 0 {
			// Return commit with undo: flush any older held batch first, then hold this batch.
			_ = own_choice_flush_held(s)
			s.choice.held_batch = s.choice.pending_batch
			s.choice.pending_batch = {}
			s.choice.last_commit_queued = true
		} else {
			// Prefix, rollover, focus loss, modifier, typing on: to queue at once.
			if choice_store_enqueue_batch(s.choice_store, &s.choice.pending_batch) {
				s.choice.last_commit_queued = true
			}
		}
	case .Failed:
		// Keep pending_batch intact alongside pending_commit_surface for retry.
	case .Unknown:
		s.choice.pending_batch = {}
	}
}

// Handle unstaged immediate commit (when `staged_commits == false`):
// if `undo > 0` holds the batch, otherwise sends it to the queue at once.
@(private = "package")
own_choice_on_immediate_commit :: proc(s: ^Session) {
	if s == nil || s.choice.pending_batch.count == 0 {
		return
	}
	if s.choice_store == nil || s.comp.secure {
		s.choice.pending_batch = {}
		return
	}
	if s.comp.undo > 0 {
		_ = own_choice_flush_held(s)
		s.choice.held_batch = s.choice.pending_batch
		s.choice.pending_batch = {}
		s.choice.last_commit_queued = true
	} else {
		if choice_store_enqueue_batch(s.choice_store, &s.choice.pending_batch) {
			s.choice.last_commit_queued = true
		}
	}
}

// ---------------------------------------------------------------------------
// Step 4: Model-ranked own-choice pick (design-docs/own-choices.md §1, §2)
// ---------------------------------------------------------------------------

// Pick the winning candidate for `apply_pending_model_to_display` (design-docs/own-choices.md §2).
// Returns `s.pending_model_cand` or borrows one of `s.scored_cands[i].cand`.
// With an empty/nil/disabled record, always returns `s.pending_model_cand`.
@(private = "package")
own_choice_pick :: proc(s: ^Session) -> Candidate_Output {
	if s == nil {
		return {}
	}
	fallback := s.pending_model_cand
	st := s.choice_store
	if st == nil || !st.enabled || !st.has_key || st.record.count == 0 || s.comp.secure {
		return fallback
	}
	if s.scored_cands_gen != s.comp.gen {
		return fallback
	}
	n := len(s.scored_cands)
	if n == 0 || n > int(choice.MAX_ITEMS) {
		return fallback
	}

	// B is the entry of scored_cands whose surface equals pending_model_cand.surface.
	base_idx := -1
	for i in 0 ..< n {
		if s.scored_cands[i].cand.surface == fallback.surface {
			base_idx = i
			break
		}
	}
	if base_idx < 0 {
		return fallback
	}
	b := s.scored_cands[base_idx]
	if !b.admissible_now || b.generated || len(b.cand.segs) == 0 {
		return fallback
	}

	has_ctx := s.scored_has_context
	alone := !has_ctx && len(b.cand.segs) == 1

	items: [choice.MAX_ITEMS]choice.Item
	lb := Lookup_Budget{store = st}
	spans_buf: [64]Diff_Span
	rb_buf: [512]u8
	sb_buf: [512]u8
	sx_buf: [512]u8

	for i in 0 ..< n {
		if i == base_idx {
			continue
		}
		if lb.exceeded {
			break
		}
		x := s.scored_cands[i]
		if !x.admissible_now || x.generated || len(x.cand.segs) == 0 {
			continue
		}

		// Fast path: check spans and kind first, then cheap gap/shift limits BEFORE any store lookup.
		sp_n, sp_ok := find_diff_spans(b.cand.segs, x.cand.segs, spans_buf[:])
		if !sp_ok || sp_n == 0 {
			continue
		}
		spans := spans_buf[:sp_n]

		// Settled boundary and ASCII/fullwidth guards (design-docs/own-choices.md §1 rule 2).
		span_ok := true
		for sp in spans {
			if sp.start < s.settled_end {
				span_ok = false
				break
			}
		}
		if !span_ok {
			continue
		}

		kind, all_x_name, kind_ok := classify_spans(b.cand.segs, x.cand.segs, spans)
		if !kind_ok {
			continue
		}

		// Gap and shift (design-docs/own-choices.md §1 rules 4 & 5).
		gap := (b.mix_plain - x.mix_plain) if all_x_name else (b.score - x.score)
		if gap > choice.gap_limit(kind, has_ctx, false) {
			continue
		}
		shift := (i64(b.lp500) + i64(b.cand.cost)) - (i64(x.lp500) + i64(x.cand.cost))
		if shift > choice.shift_limit(kind, alone) {
			continue
		}

		// Check ASCII/fullwidth and compute weight gain across every span (design-docs/own-choices.md §1 rules 2 & 3).
		total_gain: i64 = 0
		all_pos := true
		for sp in spans {
			rb, rok := join_seg_reading(b.cand.segs[sp.b_seg_start:sp.b_seg_end], rb_buf[:])
			sb, bok := join_seg_surface(b.cand.segs[sp.b_seg_start:sp.b_seg_end], sb_buf[:])
			sx, xok := join_seg_surface(x.cand.segs[sp.x_seg_start:sp.x_seg_end], sx_buf[:])
			if !rok || !bok || !xok ||
			   choice_has_ascii_or_fullwidth(rb) ||
			   choice_has_ascii_or_fullwidth(sb) ||
			   choice_has_ascii_or_fullwidth(sx) {
				all_pos = false
				break
			}
			wx, x_ok := lookup_budget_get(&lb, rb, sx)
			if !x_ok || wx == 0 {
				all_pos = false
				break
			}
			wb, b_ok := lookup_budget_get(&lb, rb, sb)
			if !b_ok || wx <= wb {
				all_pos = false
				break
			}
			total_gain += i64(wx) - i64(wb)
		}
		if !all_pos || total_gain <= 0 {
			continue
		}

		items[i] = choice.Item{
			eligible = true,
			kind     = kind,
			gap      = gap,
			shift    = shift,
			gain     = total_gain,
		}
	}

	winner := int(choice.pick(items[:n], u32(base_idx), has_ctx, alone))
	if winner < 0 || winner >= n || winner == base_idx {
		return fallback
	}
	return s.scored_cands[winner].cand
}

// ---------------------------------------------------------------------------
// Step 5: Dictionary-only (no-model) own-choice pick (design-docs/own-choices.md §1, §2)
// ---------------------------------------------------------------------------

// Pick the winning candidate index in `cands` when `s.model_off` is true.
// Returns 0 when model is active, record is empty/off, or no candidate qualifies.
@(private = "package")
own_choice_pick_no_model :: proc(s: ^Session, cands: []Candidate_Output) -> int {
	if s == nil || !s.model_off || len(cands) <= 1 {
		return 0
	}
	st := s.choice_store
	if st == nil || !st.enabled || !st.has_key || st.record.count == 0 || s.comp.secure {
		return 0
	}
	n := len(cands)
	if n > int(choice.MAX_ITEMS) {
		return 0
	}
	b := cands[0]
	if len(b.segs) == 0 {
		return 0
	}
	one_seg := len(b.segs) == 1

	items: [choice.MAX_ITEMS]choice.Item
	lb := Lookup_Budget{store = st}
	spans_buf: [64]Diff_Span
	rb_buf: [512]u8
	sb_buf: [512]u8
	sx_buf: [512]u8

	for i in 1 ..< n {
		if lb.exceeded {
			break
		}
		x := cands[i]
		if len(x.segs) == 0 {
			continue
		}
		cost_diff := i64(x.cost) - i64(b.cost)
		if cost_diff > choice.NOMODEL_COST_LIMIT {
			continue
		}
		sp_n, sp_ok := find_diff_spans(b.segs, x.segs, spans_buf[:])
		if !sp_ok || sp_n == 0 {
			continue
		}
		spans := spans_buf[:sp_n]
		span_ok := true
		for sp in spans {
			if sp.start < s.settled_end {
				span_ok = false
				break
			}
		}
		if !span_ok {
			continue
		}
		kind, _, kind_ok := classify_spans(b.segs, x.segs, spans)
		if !kind_ok {
			continue
		}
		if !one_seg && kind == choice.KIND_OTHER {
			continue
		}

		total_gain: i64 = 0
		all_pos := true
		for sp in spans {
			rb, rok := join_seg_reading(b.segs[sp.b_seg_start:sp.b_seg_end], rb_buf[:])
			sb, bok := join_seg_surface(b.segs[sp.b_seg_start:sp.b_seg_end], sb_buf[:])
			sx, xok := join_seg_surface(x.segs[sp.x_seg_start:sp.x_seg_end], sx_buf[:])
			if !rok || !bok || !xok ||
			   choice_has_ascii_or_fullwidth(rb) ||
			   choice_has_ascii_or_fullwidth(sb) ||
			   choice_has_ascii_or_fullwidth(sx) {
				all_pos = false
				break
			}
			wx, x_ok := lookup_budget_get(&lb, rb, sx)
			if !x_ok || wx == 0 {
				all_pos = false
				break
			}
			wb, b_ok := lookup_budget_get(&lb, rb, sb)
			if !b_ok || wx <= wb {
				all_pos = false
				break
			}
			total_gain += i64(wx) - i64(wb)
		}
		if !all_pos || total_gain <= 0 {
			continue
		}

		items[i] = choice.Item{
			eligible = true,
			kind     = kind,
			gap      = cost_diff,
			shift    = 0,
			gain     = total_gain,
		}
	}

	winner := int(choice.pick_no_model(items[:n], 0, one_seg))
	if winner < 0 || winner >= n {
		return 0
	}
	return winner
}

// ---------------------------------------------------------------------------
// Step 6: Recording hand choices as session notes (design-docs/own-choices.md §7)
// ---------------------------------------------------------------------------

// Check if `cand` is a normal Japanese candidate eligible for own-choice recording (design-docs/own-choices.md §7).
@(private = "file")
is_normal_choice_cand :: proc "contextless" (cand: Seg_Candidate) -> bool {
	if cand.pair_form != 0 || cand.whole_comp || cand.span_end > cand.span_start ||
	   cand.typed_slot != .None || cand.kind == .User_Dict ||
	   cand.kind == .Halfwidth_Katakana || cand.kind == .Halfwidth_Ascii || cand.kind == .Fullwidth_Ascii {
		return false
	}
	if len(cand.surface) == 0 || choice_has_ascii_or_fullwidth(cand.surface) {
		return false
	}
	return true
}

// Single test for all hand-choice paths (design-docs/own-choices.md §7):
// records a fingerprint note for the currently focused segment when `cand` is normal,
// the store is enabled, not secure, and `cand.surface != s.pre_list_surface` with a distinct key.
@(private = "package")
own_choice_note :: proc(s: ^Session, cand: Seg_Candidate) {
	if s == nil || s.comp.secure {
		return
	}
	st := s.choice_store
	if st == nil || !st.enabled || !st.has_key {
		return
	}
	if !is_normal_choice_cand(cand) {
		return
	}
	if !s.pre_list_valid || s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return
	}
	sg := s.display_segs[s.focused_seg]
	if len(sg.reading) == 0 || choice_has_ascii_or_fullwidth(sg.reading) {
		return
	}
	proposal := s.pre_list_surface
	if len(proposal) == 0 || cand.surface == proposal {
		return
	}
	chosen_fp := choice_fingerprint(st.key, sg.reading, cand.surface)
	prop_fp := choice_fingerprint(st.key, sg.reading, proposal)
	if chosen_fp == prop_fp {
		return
	}

	note := Choice_Note{
		chosen = chosen_fp,
		start  = sg.start,
		end    = sg.end,
	}
	// Rivals: first the proposal, then up to 3 other listed normal words with largest weights.
	note.rivals[0] = prop_fp
	note.rival_count = 1

	// Gather up to 3 highest-weighted distinct rival fingerprints from the active candidate list.
	other_fps: [CHOICE_MAX_RIVALS - 1]u64
	other_ws: [CHOICE_MAX_RIVALS - 1]u32
	other_n := 0

	cands := word_candidates(s, s.focused_seg)
	for c in cands {
		if !is_normal_choice_cand(c) {
			continue
		}
		rfp := choice_fingerprint(st.key, sg.reading, c.surface)
		if rfp == chosen_fp || rfp == prop_fp {
			continue
		}
		dup := false
		for oi in 0 ..< other_n {
			if other_fps[oi] == rfp {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		w := choice_record_weight(&st.record, rfp)
		if w == 0 {
			continue
		}
		if other_n < len(other_fps) {
			other_fps[other_n] = rfp
			other_ws[other_n] = w
			other_n += 1
		} else {
			// Replace smallest if strictly larger.
			min_i := 0
			for oi in 1 ..< len(other_fps) {
				if other_ws[oi] < other_ws[min_i] {
					min_i = oi
				}
			}
			if w > other_ws[min_i] {
				other_fps[min_i] = rfp
				other_ws[min_i] = w
			}
		}
	}
	for oi in 0 ..< other_n {
		note.rivals[note.rival_count] = other_fps[oi]
		note.rival_count += 1
	}

	choice_note_buf_upsert(&s.choice.notes, note)
}

// Note the currently previewed candidate when committing directly out of `.Choose`
// (↑ ↓ Page Space or hover, then Return, focus loss, modifier key, or typing on — design-docs/own-choices.md §7).
@(private = "package")
own_choice_note_choose_preview :: proc(s: ^Session) {
	if s == nil || s.comp.mode != .Choose || s.comp.secure || s.choice_store == nil {
		return
	}
	if s.whole_comp_preview || s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return
	}
	cands := word_candidates(s, s.focused_seg)
	if s.focused_cand < 0 || s.focused_cand >= len(cands) {
		return
	}
	cand := cands[s.focused_cand]
	// Only when the focused candidate is actually shown in the display segment.
	if s.display_segs[s.focused_seg].surface != cand.surface {
		return
	}
	own_choice_note(s, cand)
}

// Move notes whose span has `end <= boundary` and whose fingerprint matches the displayed
// segment into `s.choice.pending_batch` (design-docs/own-choices.md §7 `stage_prefix_text`).
@(private = "package")
own_choice_stage_prefix :: proc(s: ^Session, boundary: u16) {
	if s == nil {
		return
	}
	s.choice.pending_batch = {}
	st := s.choice_store
	if st == nil || !st.enabled || !st.has_key || s.comp.secure || s.choice.notes.count == 0 {
		return
	}
	n := min(int(s.choice.notes.count), CHOICE_SESSION_NOTES)
	out_n: u8 = 0
	for i in 0 ..< n {
		note := s.choice.notes.items[i]
		if note.end > boundary {
			continue
		}
		// Match against the displayed segment covering [note.start, note.end).
		matched := false
		for sg in s.display_segs {
			if sg.start == note.start && sg.end == note.end {
				if choice_fingerprint(st.key, sg.reading, sg.surface) == note.chosen {
					matched = true
				}
				break
			}
		}
		if matched && int(out_n) < CHOICE_SESSION_NOTES {
			s.choice.pending_batch.items[out_n] = note
			out_n += 1
		}
	}
	s.choice.pending_batch.count = out_n
}

// ---------------------------------------------------------------------------
// Step 7: Space list ordering & WORD_ROUND ordering (design-docs/own-choices.md §8 + L1)
// ---------------------------------------------------------------------------

// Check if `cand` has identical text before and after focused span [fstart, fend) as `base`.
@(private = "file")
cand_matches_outside_span :: proc "contextless" (
	base: Candidate_Output,
	cand: Candidate_Output,
	fstart: u16,
	fend: u16,
) -> (b_span_surf: string, x_span_surf: string, b_pn: bool, x_pn: bool, ok: bool) {
	// Collect surfaces before fstart, inside [fstart, fend), and after fend on both candidates.
	// Use static stack comparison without allocation.
	b_pre_buf: [512]u8
	x_pre_buf: [512]u8
	b_post_buf: [512]u8
	x_post_buf: [512]u8
	b_pre, x_pre, b_post, x_post := 0, 0, 0, 0
	b_in_idx, x_in_idx := -1, -1

	for sg, si in base.segs {
		if sg.end <= fstart {
			if b_pre + len(sg.surface) > len(b_pre_buf) do return "", "", false, false, false
			copy(b_pre_buf[b_pre:], sg.surface)
			b_pre += len(sg.surface)
		} else if sg.start == fstart && sg.end == fend {
			b_in_idx = si
		} else if sg.start >= fend {
			if b_post + len(sg.surface) > len(b_post_buf) do return "", "", false, false, false
			copy(b_post_buf[b_post:], sg.surface)
			b_post += len(sg.surface)
		} else {
			return "", "", false, false, false
		}
	}
	for sg, si in cand.segs {
		if sg.end <= fstart {
			if x_pre + len(sg.surface) > len(x_pre_buf) do return "", "", false, false, false
			copy(x_pre_buf[x_pre:], sg.surface)
			x_pre += len(sg.surface)
		} else if sg.start == fstart && sg.end == fend {
			x_in_idx = si
		} else if sg.start >= fend {
			if x_post + len(sg.surface) > len(x_post_buf) do return "", "", false, false, false
			copy(x_post_buf[x_post:], sg.surface)
			x_post += len(sg.surface)
		} else {
			return "", "", false, false, false
		}
	}
	if b_in_idx < 0 || x_in_idx < 0 {
		return "", "", false, false, false
	}
	if string(b_pre_buf[:b_pre]) != string(x_pre_buf[:x_pre]) ||
	   string(b_post_buf[:b_post]) != string(x_post_buf[:x_post]) {
		return "", "", false, false, false
	}
	bsg := base.segs[b_in_idx]
	xsg := cand.segs[x_in_idx]
	return bsg.surface, xsg.surface, bsg.has_proper_noun, xsg.has_proper_noun, true
}

// Helper used by all list reorder paths: moves `shown_surface` to 0, then `qual_surfs[0..q_n)`
// to 1, 2, ..., keeping all remaining elements in their original relative order (in-place stable).
@(private = "file")
move_shown_and_quals_to_front :: proc(cands: []Seg_Candidate, shown_surface: string, qual_surfs: []string) {
	write_pos := 0
	for ci in 0 ..< len(cands) {
		if cands[ci].surface == shown_surface {
			if ci != write_pos {
				saved := cands[ci]
				for k := ci; k > write_pos; k -= 1 {
					cands[k] = cands[k - 1]
				}
				cands[write_pos] = saved
			}
			write_pos += 1
			break
		}
	}
	for qsurf in qual_surfs {
		if qsurf == shown_surface {
			continue
		}
		for ci in write_pos ..< len(cands) {
			if cands[ci].surface == qsurf {
				if ci != write_pos {
					saved := cands[ci]
					for k := ci; k > write_pos; k -= 1 {
						cands[k] = cands[k - 1]
					}
					cands[write_pos] = saved
				}
				write_pos += 1
				break
			}
		}
	}
}

@(private = "file")
cand_segment_on_span :: proc "contextless" (cand: Candidate_Output, fstart: u16, fend: u16) -> (Segment_Output, bool) {
	for sg in cand.segs {
		if sg.start == fstart && sg.end == fend {
			return sg, true
		}
	}
	return {}, false
}

// Reorder `cands` in place for `open_current_list` WITH model scores (design-docs/own-choices.md §8).
// Returns true iff at least one candidate qualified (shown word moved to 0, focus_idx becomes 0).
@(private = "package")
own_choice_order_list_scored :: proc(
	s: ^Session,
	cands: []Seg_Candidate,
	shown_surface: string,
	fstart: u16,
	fend: u16,
	seg_reading: string,
) -> bool {
	if s == nil || len(cands) <= 1 || s.comp.secure || choice_has_ascii_or_fullwidth(seg_reading) {
		return false
	}
	st := s.choice_store
	if st == nil || !st.enabled || !st.has_key || st.record.count == 0 {
		return false
	}
	if s.scored_cands_gen != s.comp.gen || len(s.scored_cands) == 0 || len(s.scored_cands) > int(choice.MAX_ITEMS) {
		return false
	}

	base_idx := -1
	base_surf := ""
	for sc, idx in s.scored_cands {
		if !cand_compatible_with_other_constraints(sc.cand, s.constraints[:], fstart, fend) {
			continue
		}
		seg_hit, hit_ok := cand_segment_on_span(sc.cand, fstart, fend)
		if !hit_ok || !sc.admissible_now {
			continue
		}
		base_idx = idx
		base_surf = seg_hit.surface
		break
	}
	if base_idx < 0 || s.scored_cands[base_idx].generated {
		return false
	}
	b := s.scored_cands[base_idx]
	has_ctx := s.scored_has_context
	alone := !has_ctx && len(b.cand.segs) == 1

	Qual_Surf :: struct {
		surf:  string,
		gain:  i64,
		gap:   i64,
		order: int,
	}
	quals: [choice.MAX_ITEMS]Qual_Surf
	q_n := 0
	lb := Lookup_Budget{store = st}
	wb, wb_ok := lookup_budget_get(&lb, seg_reading, base_surf)
	if !wb_ok {
		return false
	}

	for sc, idx in s.scored_cands {
		if idx == base_idx || lb.exceeded {
			continue
		}
		if !sc.admissible_now || sc.generated {
			continue
		}
		if !cand_compatible_with_other_constraints(sc.cand, s.constraints[:], fstart, fend) {
			continue
		}
		bs, xs, bpn, xpn, match_ok := cand_matches_outside_span(b.cand, sc.cand, fstart, fend)
		if !match_ok || bs == xs || choice_has_ascii_or_fullwidth(xs) || choice_has_ascii_or_fullwidth(bs) {
			continue
		}
		kind := choice_classify_pair(bs, xs, bpn, xpn)
		gap := (b.mix_plain - sc.mix_plain) if xpn else (b.score - sc.score)
		shift := (i64(b.lp500) + i64(b.cand.cost)) - (i64(sc.lp500) + i64(sc.cand.cost))
		if gap > choice.gap_limit(kind, has_ctx, true) || shift > choice.shift_limit(kind, alone) {
			continue
		}
		wx, x_ok := lookup_budget_get(&lb, seg_reading, xs)
		if !x_ok || wx <= wb {
			continue
		}
		gain := i64(wx) - i64(wb)
		it := choice.Item{eligible = true, kind = kind, gap = gap, shift = shift, gain = gain}
		if !choice.qualifies(it, has_ctx, alone, true) {
			continue
		}
		// Must exist as a normal candidate in `cands`.
		in_list := false
		for c in cands {
			if c.surface == xs && is_normal_choice_cand(c) {
				in_list = true
				break
			}
		}
		if !in_list {
			continue
		}
		dup := false
		for qi in 0 ..< q_n {
			if quals[qi].surf == xs {
				dup = true
				break
			}
		}
		if !dup && q_n < len(quals) {
			quals[q_n] = Qual_Surf{surf = xs, gain = gain, gap = gap, order = idx}
			q_n += 1
		}
	}

	if q_n == 0 {
		return false
	}

	for i in 1 ..< q_n {
		cur := quals[i]
		j := i - 1
		for j >= 0 {
			prev := quals[j]
			better := cur.gain > prev.gain ||
				(cur.gain == prev.gain && cur.gap < prev.gap) ||
				(cur.gain == prev.gain && cur.gap == prev.gap && cur.order < prev.order)
			if !better {
				break
			}
			quals[j + 1] = prev
			j -= 1
		}
		quals[j + 1] = cur
	}

	surfs: [choice.MAX_ITEMS]string
	for qi in 0 ..< q_n {
		surfs[qi] = quals[qi].surf
	}
	move_shown_and_quals_to_front(cands, shown_surface, surfs[:q_n])
	return true
}

// Reorder `cands` in place for `open_current_list` WITHOUT model scores (design-docs/own-choices.md §8):
// B is the shown word; cost(X) - cost(B) <= 1,500 on Seg_Candidate.cost, for every kind and any segment count.
@(private = "package")
own_choice_order_list_no_model :: proc(
	s: ^Session,
	cands: []Seg_Candidate,
	shown_surface: string,
	seg_reading: string,
) -> bool {
	if s == nil || len(cands) <= 1 || s.comp.secure || choice_has_ascii_or_fullwidth(seg_reading) {
		return false
	}
	st := s.choice_store
	if st == nil || !st.enabled || !st.has_key || st.record.count == 0 {
		return false
	}
	// Find B = shown word in cands.
	b_idx := -1
	for c, ci in cands {
		if c.surface == shown_surface {
			b_idx = ci
			break
		}
	}
	if b_idx < 0 || !cands[b_idx].has_cost || !is_normal_choice_cand(cands[b_idx]) {
		return false
	}
	b := cands[b_idx]

	Qual_Surf :: struct {
		surf:  string,
		gain:  i64,
		cost:  i64,
		order: int,
	}
	quals: [choice.MAX_ITEMS]Qual_Surf
	q_n := 0
	lb := Lookup_Budget{store = st}
	wb, wb_ok := lookup_budget_get(&lb, seg_reading, b.surface)
	if !wb_ok {
		return false
	}

	for c, ci in cands {
		if ci == b_idx || lb.exceeded {
			continue
		}
		if !c.has_cost || !is_normal_choice_cand(c) || c.surface == b.surface {
			continue
		}
		cost_diff := i64(c.cost) - i64(b.cost)
		if cost_diff > choice.NOMODEL_COST_LIMIT {
			continue
		}
		wx, x_ok := lookup_budget_get(&lb, seg_reading, c.surface)
		if !x_ok || wx <= wb {
			continue
		}
		gain := i64(wx) - i64(wb)
		kind := choice_classify_pair(b.surface, c.surface, b.has_proper_noun, c.has_proper_noun)
		it := choice.Item{eligible = true, kind = kind, gap = cost_diff, gain = gain}
		if !choice.qualifies_no_model(it, true, true) {
			continue
		}
		if q_n < len(quals) {
			quals[q_n] = Qual_Surf{surf = c.surface, gain = gain, cost = cost_diff, order = ci}
			q_n += 1
		}
	}

	if q_n == 0 {
		return false
	}
	for i in 1 ..< q_n {
		cur := quals[i]
		j := i - 1
		for j >= 0 {
			prev := quals[j]
			better := cur.gain > prev.gain ||
				(cur.gain == prev.gain && cur.cost < prev.cost) ||
				(cur.gain == prev.gain && cur.cost == prev.cost && cur.order < prev.order)
			if !better {
				break
			}
			quals[j + 1] = prev
			j -= 1
		}
		quals[j + 1] = cur
	}
	surfs: [choice.MAX_ITEMS]string
	for qi in 0 ..< q_n {
		surfs[qi] = quals[qi].surf
	}
	move_shown_and_quals_to_front(cands, shown_surface, surfs[:q_n])
	return true
}

// Reorder `sorted` in place for `apply_word_scores` (design-docs/own-choices.md §8 + REVIEW finding L1).
// Stable permutation of `sorted` by class:
//   0: winner of §1 (using gap = 10 * (lp500(B) - lp500(X)) per L1)
//   1: B (if B is in `sorted`)
//   2: other qualifying own choices under the wider list rule (for_list = true)
//   3: rest in original lp500 order
// Never inserts any entry (when `pinned_is_b`, B keeps its slot outside `sorted`).
@(private = "package")
own_choice_reorder_word_round :: proc(
	s: ^Session,
	seg_reading: string,
	sorted: []Seg_Candidate,
	sorted_lp500: []i32,
	has_pinned: bool,
	pinned_cand: Seg_Candidate,
	pinned_lp500: i32,
	doc_context: bool,
) {
	if s == nil || len(sorted) == 0 || len(sorted) != len(sorted_lp500) || s.comp.secure {
		return
	}
	st := s.choice_store
	if st == nil || !st.enabled || !st.has_key || st.record.count == 0 || choice_has_ascii_or_fullwidth(seg_reading) {
		return
	}
	if len(sorted) > int(choice.MAX_ITEMS) {
		return
	}

	// Step 1: identify B = scored entry with best lp500, pinned word included (tie -> pinned, else first in sorted).
	b_cand := sorted[0]
	b_lp := sorted_lp500[0]
	b_in_sorted := 0
	if has_pinned && pinned_lp500 >= b_lp {
		b_cand = pinned_cand
		b_lp = pinned_lp500
		b_in_sorted = -1
	}
	if !b_cand.has_cost || !is_normal_choice_cand(b_cand) {
		return
	}

	// Step 2: evaluate each entry in `sorted` against B using §1 and §8 list rules.
	// L1 fix: lp500 is 500/nat while core/choice gap_limit is 5,000/nat -> multiply by 10!
	lb := Lookup_Budget{store = st}
	wb, wb_ok := lookup_budget_get(&lb, seg_reading, b_cand.surface)
	if !wb_ok {
		return
	}

	n := len(sorted)
	items: [choice.MAX_ITEMS]choice.Item
	list_qual: [choice.MAX_ITEMS]bool

	for i in 0 ..< n {
		if i == b_in_sorted || lb.exceeded {
			continue
		}
		x := sorted[i]
		if !x.has_cost || !is_normal_choice_cand(x) || x.surface == b_cand.surface {
			continue
		}
		kind := choice_classify_pair(b_cand.surface, x.surface, b_cand.has_proper_noun, x.has_proper_noun)
		// REVIEW L1: scale lp500 difference by 10 to match 5,000/nat core/choice gap scale.
		gap := 10 * (i64(b_lp) - i64(sorted_lp500[i]))
		shift := (i64(b_lp) + i64(b_cand.cost)) - (i64(sorted_lp500[i]) + i64(x.cost))
		if gap > choice.gap_limit(kind, doc_context, true) || shift > choice.shift_limit(kind, false) {
			continue
		}
		wx, x_ok := lookup_budget_get(&lb, seg_reading, x.surface)
		if !x_ok || wx <= wb {
			continue
		}
		gain := i64(wx) - i64(wb)
		it := choice.Item{
			eligible = true,
			kind     = kind,
			gap      = gap,
			shift    = shift,
			gain     = gain,
		}
		items[i] = it
		list_qual[i] = choice.qualifies(it, doc_context, false, true)
	}

	// Pick §1 winner using core/choice.pick (with a virtual base index when B is pinned outside `sorted`).
	winner := -1
	if b_in_sorted >= 0 {
		w := int(choice.pick(items[:n], u32(b_in_sorted), doc_context, false))
		if w != b_in_sorted && w >= 0 && w < n {
			winner = w
		}
	} else {
		// B is pinned outside `sorted`: append a dummy B at index n if n < MAX_ITEMS, else pick manually.
		if n < int(choice.MAX_ITEMS) {
			items[n] = {}
			w := int(choice.pick(items[:n + 1], u32(n), doc_context, false))
			if w >= 0 && w < n {
				winner = w
			}
		}
	}

	// Check if anything actually needs reordering.
	any_list := winner >= 0
	if !any_list {
		for i in 0 ..< n {
			if list_qual[i] {
				any_list = true
				break
			}
		}
	}
	if !any_list {
		return
	}

	// Step 3: stable in-place reorder by class:
	//   class 0: winner of §1
	//   class 1: B (if in `sorted`)
	//   class 2: other own choices by wider list rule (ordered by §1: gain desc, gap asc, orig idx asc)
	//   class 3: rest in original order
	out_cands: [choice.MAX_ITEMS]Seg_Candidate
	out_lp: [choice.MAX_ITEMS]i32
	used: [choice.MAX_ITEMS]bool
	pos := 0

	if winner >= 0 {
		out_cands[pos] = sorted[winner]
		out_lp[pos] = sorted_lp500[winner]
		used[winner] = true
		pos += 1
	}
	if b_in_sorted >= 0 && !used[b_in_sorted] {
		out_cands[pos] = sorted[b_in_sorted]
		out_lp[pos] = sorted_lp500[b_in_sorted]
		used[b_in_sorted] = true
		pos += 1
	}

	// Collect remaining list-qualifying entries and sort by (gain desc, gap asc, orig idx asc).
	rem_idx: [choice.MAX_ITEMS]int
	rem_n := 0
	for i in 0 ..< n {
		if !used[i] && list_qual[i] {
			rem_idx[rem_n] = i
			rem_n += 1
		}
	}
	for i in 1 ..< rem_n {
		cur := rem_idx[i]
		j := i - 1
		for j >= 0 {
			prev := rem_idx[j]
			better := items[cur].gain > items[prev].gain ||
				(items[cur].gain == items[prev].gain && items[cur].gap < items[prev].gap) ||
				(items[cur].gain == items[prev].gain && items[cur].gap == items[prev].gap && cur < prev)
			if !better {
				break
			}
			rem_idx[j + 1] = prev
			j -= 1
		}
		rem_idx[j + 1] = cur
	}
	for ri in 0 ..< rem_n {
		idx := rem_idx[ri]
		out_cands[pos] = sorted[idx]
		out_lp[pos] = sorted_lp500[idx]
		used[idx] = true
		pos += 1
	}

	// Append the rest in original order.
	for i in 0 ..< n {
		if !used[i] {
			out_cands[pos] = sorted[i]
			out_lp[pos] = sorted_lp500[i]
			pos += 1
		}
	}

	for i in 0 ..< n {
		sorted[i] = out_cands[i]
		sorted_lp500[i] = out_lp[i]
	}
}

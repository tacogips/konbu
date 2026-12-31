package engine

import "core:strings"
import "core:unicode/utf8"
import "konbu:core/compose"
import "konbu:core/kana"

// Session-level word prediction state, span extraction, ghost-text computation,
// Tab acceptance (`Key_Kind.Take_Prediction`), Space candidate-list injection (up to 5 marked
// predictions after typed conversions), and confirmed chosen-word batching for own learning.

MAX_PREDICT_LIST            :: 5
MAX_CHOSEN_WORDS_PER_COMMIT :: 8

Session_Predict_Item :: struct {
	surface:      string, // owned (base_surface + suffix if ending attached)
	base_surface: string, // owned base predicted word (recorded in own learning when chosen)
	reading:      string, // owned full reading (or lowercase English key)
	suffix:       string, // owned attached particle/ending (empty if none)
	source:       Predict_Source,
	certainty:    f32,
}

Session_Predict :: struct {
	candidates:        []Session_Predict_Item, // owned, len <= MAX_PREDICT_LIST (5)
	gen:               u32,                    // exact comp.gen this prediction belongs to
	replace_start:     u16,                    // reading rune offset [replace_start, comp.reading)
	complete_kana:     u16,                    // complete kana count of active word prefix
	typed_letters_len: u16,                    // ASCII letter count for English own learning
	top1_certainty:    f32,
	show_top1:         bool,                   // true iff k >= 2 (or English >= 2) && certainty >= threshold
	visible:           bool,                   // true iff currently displayed (Tab takes top1)
}

// Single chosen word captured at commit staging (consumed ONLY after confirmed client insert).
Chosen_Word_Record :: struct {
	reading_buf: [256]u8,
	reading_len: u16,
	surface_buf: [256]u8,
	surface_len: u16,
	is_english:  bool,
}

Session_Chosen_Batch :: struct {
	items: [MAX_CHOSEN_WORDS_PER_COMMIT]Chosen_Word_Record,
	count: int,
}

chosen_word_reading :: proc "contextless" (r: ^Chosen_Word_Record) -> string {
	return string(r.reading_buf[:r.reading_len])
}

chosen_word_surface :: proc "contextless" (r: ^Chosen_Word_Record) -> string {
	return string(r.surface_buf[:r.surface_len])
}

@(private = "package")
chosen_batch_push :: proc(b: ^Session_Chosen_Batch, reading: string, surface: string, is_english: bool) {
	if b == nil || b.count >= MAX_CHOSEN_WORDS_PER_COMMIT {
		return
	}
	if len(surface) == 0 || len(surface) > len(Chosen_Word_Record{}.surface_buf) {
		return
	}
	if !is_english && (len(reading) == 0 || len(reading) > len(Chosen_Word_Record{}.reading_buf)) {
		return
	}
	rec := &b.items[b.count]
	rec^ = Chosen_Word_Record{is_english = is_english}
	if len(reading) > 0 && len(reading) <= len(rec.reading_buf) {
		rec.reading_len = u16(copy(rec.reading_buf[:], transmute([]u8)reading))
	}
	rec.surface_len = u16(copy(rec.surface_buf[:], transmute([]u8)surface))
	b.count += 1
}

// Extract and clear the confirmed chosen-word batch staged by the last commit.
session_take_chosen_words :: proc(s: ^Session) -> Session_Chosen_Batch {
	if s == nil {
		return {}
	}
	out := s.pending_chosen_words
	s.pending_chosen_words = {}
	return out
}

// Free and clear all session prediction state.
session_predict_clear :: proc(s: ^Session) {
	if s == nil {
		return
	}
	for &c in s.predict.candidates {
		if c.surface != "" do delete(c.surface, s.allocator)
		if c.base_surface != "" do delete(c.base_surface, s.allocator)
		if c.reading != "" do delete(c.reading, s.allocator)
		if c.suffix != "" do delete(c.suffix, s.allocator)
	}
	if s.predict.candidates != nil {
		delete(s.predict.candidates, s.allocator)
	}
	s.predict = {}
}

// Install up to MAX_PREDICT_LIST (5) prediction candidates for `gen` on `s`.
// Refuses stale generations, non-Edit modes, escaped/secure/pending-commit sessions, or
// out-of-bounds spans. Sets `visible = make_visible && show_top1`.
session_predict_set :: proc(
	s: ^Session,
	gen: u32,
	replace_start: u16,
	complete_kana: u16,
	typed_letters_len: u16,
	res: ^Predict_Result,
	make_visible: bool,
	params: Predict_Params = {},
) -> bool {
	if s == nil || res == nil {
		return false
	}
	if s.comp.mode != .Edit || s.comp.secure || s.comp.escaped || s.comp.pending_insert > 0 {
		return false
	}
	if gen == 0 || s.comp.gen != gen || replace_start > s.comp.reading {
		return false
	}
	n := min(len(res.candidates), MAX_PREDICT_LIST)
	if n == 0 {
		session_predict_clear(s)
		return false
	}
	eff_params := params
	if eff_params.certainty_threshold <= 0 {
		eff_params = default_predict_params()
	}

	items, ierr := make([]Session_Predict_Item, n, s.allocator)
	if ierr != .None {
		return false
	}
	built := 0
	published := false
	defer if !published {
		for i in 0 ..< built {
			if items[i].surface != "" do delete(items[i].surface, s.allocator)
			if items[i].base_surface != "" do delete(items[i].base_surface, s.allocator)
			if items[i].reading != "" do delete(items[i].reading, s.allocator)
			if items[i].suffix != "" do delete(items[i].suffix, s.allocator)
		}
		delete(items, s.allocator)
	}

	for i in 0 ..< n {
		src := res.candidates[i]
		if len(src.surface) == 0 {
			continue
		}
		sf, serr := strings.clone(src.surface, s.allocator)
		if serr != .None { return false }
		bs, berr := strings.clone(src.base_surface if len(src.base_surface) > 0 else src.surface, s.allocator)
		if berr != .None {
			delete(sf, s.allocator)
			return false
		}
		rd, rerr := strings.clone(src.reading, s.allocator)
		if rerr != .None {
			delete(sf, s.allocator)
			delete(bs, s.allocator)
			return false
		}
		suf := ""
		if len(src.suffix) > 0 {
			su, suerr := strings.clone(src.suffix, s.allocator)
			if suerr != .None {
				delete(sf, s.allocator)
				delete(bs, s.allocator)
				delete(rd, s.allocator)
				return false
			}
			suf = su
		}
		items[built] = Session_Predict_Item{
			surface      = sf,
			base_surface = bs,
			reading      = rd,
			suffix       = suf,
			source       = src.source,
			certainty    = src.certainty,
		}
		built += 1
	}
	if built == 0 {
		return false
	}
	// Trim slice to exact built count if any candidate was skipped.
	final_items := items
	if built < n {
		shrunk, serr := make([]Session_Predict_Item, built, s.allocator)
		if serr != .None {
			return false
		}
		copy(shrunk, items[:built])
		delete(items, s.allocator)
		final_items = shrunk
	}

	top := final_items[0]
	meets_k := predict_meets_display_prefix_gate(top.source, int(complete_kana), int(typed_letters_len), eff_params)
	// Enforce replacement span consistency with invariant.
	span_ok := (replace_start < s.comp.reading) || (top.source == .Learned_English && typed_letters_len >= 2)
	show := res.show_top1 && meets_k && span_ok && res.top1_certainty >= eff_params.certainty_threshold

	session_predict_clear(s)
	s.predict = Session_Predict{
		candidates        = final_items,
		gen               = gen,
		replace_start     = replace_start,
		complete_kana     = complete_kana,
		typed_letters_len = typed_letters_len,
		top1_certainty    = res.top1_certainty,
		show_top1         = show,
		visible           = make_visible && show,
	}
	published = true
	return true
}

// Mark whether the installed top-1 prediction is currently shown to the user.
session_predict_set_visible :: proc(s: ^Session, visible: bool) {
	if s == nil {
		return
	}
	if !visible {
		s.predict.visible = false
		return
	}
	if s.comp.mode == .Edit && !s.comp.secure && !s.comp.escaped && s.comp.pending_insert == 0 &&
	   s.predict.gen == s.comp.gen && s.predict.show_top1 && len(s.predict.candidates) > 0 {
		s.predict.visible = true
	}
}

@(private = "file")
is_predict_boundary_particle :: proc(sg: Session_Segment) -> bool {
	if sg.end - sg.start != 1 || sg.surface != sg.reading {
		return false
	}
	switch sg.reading {
	case "は", "が", "を", "に", "で", "と", "の", "へ", "も", "や", "か", "、", "。", "，", "．":
		return true
	}
	return false
}

// Extract the active word span `[replace_start, s.comp.reading)` for word prediction,
// along with its complete-kana reading prefix, pending romaji bytes, optional typed English
// letters, and prefix surfaces before `replace_start` (to append to left_context).
session_predict_extract_span :: proc(
	s: ^Session,
	idx: ^Predict_Index,
	learn: ^Predict_Learning,
	reading_buf: []u8,
	pending_buf: []u8,
	typed_buf: []u8,
	seg_left_buf: []u8,
) -> (
	replace_start: u16,
	reading_prefix: string,
	pending_romaji: string,
	typed_letters: string,
	seg_left: string,
	complete_kana: u16,
	ok: bool,
) {
	if s == nil || s.comp.secure || s.comp.escaped || s.comp.pending_insert > 0 {
		return 0, "", "", "", "", 0, false
	}
	if s.comp.mode == .Empty && s.kana_state.pending_len == 0 {
		return 0, "", "", "", "", 0, false
	}

	// Copy pending romaji bytes (never counted toward complete_kana).
	plen := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	if plen > 0 && plen <= len(pending_buf) {
		copy(pending_buf[:plen], s.kana_state.pending[:plen])
		pending_romaji = string(pending_buf[:plen])
	}

	// Determine active word start rune offset.
	if s.comp.reading > 0 && len(s.display_segs) > 0 {
		last_i := len(s.display_segs) - 1
		best_start := s.display_segs[last_i].start
		// If the trailing segment is short or unfixed, check up to 2 preceding unfixed/unsettled
		// non-particle segments (e.g. "こん"+"び" -> "こんび" for "コンビニ").
		if last_i > 0 && !s.display_segs[last_i].fixed && s.display_segs[last_i].start >= s.settled_end {
			min_back := max(0, last_i - 2)
			for back := last_i - 1; back >= min_back; back -= 1 {
				prev_sg := s.display_segs[back]
				if prev_sg.fixed || prev_sg.start < s.settled_end || prev_sg.is_typed_ascii || is_predict_boundary_particle(prev_sg) {
					break
				}
				cand_start := prev_sg.start
				if s.comp.reading - cand_start > 12 {
					break
				}
				// Do not absorb an already-converted multi-kana word when the last segment already has >= 2 kana.
				if s.comp.reading - best_start >= 2 && prev_sg.surface != prev_sg.reading && (prev_sg.end - prev_sg.start) >= 2 {
					break
				}
				b0 := int(s.rune_offs[cand_start])
				b1 := int(s.rune_offs[s.comp.reading])
				if b0 < 0 || b1 <= b0 || b1 > s.reading_bytes {
					break
				}
				cand_rd := string(s.reading_buf[b0:b1])
				has_hit := false
				if idx != nil {
					probe: [1]Predict_Index_Entry
					n_p, _ := predict_index_lookup(idx, cand_rd, nil, false, probe[:])
					has_hit = n_p > 0
				}
				if !has_hit && learn != nil {
					lprobe: [1]Learned_Hit
					has_hit = predict_learning_query_reading(learn, cand_rd, nil, false, lprobe[:]) > 0
				}
				if has_hit {
					best_start = cand_start
				}
			}
		}
		replace_start = best_start
		b0 := int(s.rune_offs[replace_start])
		b1 := int(s.rune_offs[s.comp.reading])
		if b0 >= 0 && b1 >= b0 && b1 <= s.reading_bytes && (b1 - b0) <= len(reading_buf) {
			copy(reading_buf[:b1 - b0], s.reading_buf[b0:b1])
			reading_prefix = string(reading_buf[:b1 - b0])
			complete_kana = s.comp.reading - replace_start
		}

		// Collect surfaces of segments strictly before `replace_start` for left context.
		lpos := 0
		for sg in s.display_segs {
			if sg.end <= replace_start {
				if lpos + len(sg.surface) <= len(seg_left_buf) {
					copy(seg_left_buf[lpos : lpos + len(sg.surface)], transmute([]u8)sg.surface)
					lpos += len(sg.surface)
				}
			} else {
				break
			}
		}
		seg_left = string(seg_left_buf[:lpos])
	}

	// Extract typed ASCII letters for own-learning English prediction when predicting the whole composition.
	if replace_start == 0 {
		tw := typed_ascii_word(s)
		if len(tw) >= 2 && len(tw) <= len(typed_buf) {
			copy(typed_buf[:len(tw)], transmute([]u8)tw)
			typed_letters = string(typed_buf[:len(tw)])
		}
	}

	if len(reading_prefix) == 0 && len(typed_letters) == 0 {
		return 0, "", "", "", "", 0, false
	}
	return replace_start, reading_prefix, pending_romaji, typed_letters, seg_left, complete_kana, true
}

@(private = "file")
has_ascii_prefix_ci :: proc "contextless" (s: string, pref: string) -> bool {
	if len(pref) == 0 || len(s) < len(pref) {
		return false
	}
	for i in 0 ..< len(pref) {
		a := s[i]
		b := pref[i]
		if a >= 'A' && a <= 'Z' { a += 'a' - 'A' }
		if b >= 'A' && b <= 'Z' { b += 'a' - 'A' }
		if a != b {
			return false
		}
	}
	return true
}

// Compute the ghost-text string to display after the cursor inside marked text for `s.predict.candidates[0]`.
// `word_display` is the currently visible text of the predicted word (`[replace_start, reading) + pending`).
// Returns `ok = false` when the predicted surface already equals `word_display` (nothing to suggest).
session_predict_ghost_text :: proc(s: ^Session, word_display: string, out_buf: []u8) -> (ghost: string, ok: bool) {
	if s == nil || !s.predict.show_top1 || len(s.predict.candidates) == 0 {
		return "", false
	}
	pred_surf := s.predict.candidates[0].surface
	if len(pred_surf) == 0 || pred_surf == word_display {
		return "", false
	}
	src := pred_surf
	if len(word_display) > 0 {
		if strings.has_prefix(pred_surf, word_display) {
			src = pred_surf[len(word_display):]
		} else if s.predict.candidates[0].source == .Learned_English && has_ascii_prefix_ci(pred_surf, word_display) {
			src = pred_surf[len(word_display):]
		}
	}
	if len(src) == 0 || len(src) > len(out_buf) {
		return "", false
	}
	copy(out_buf[:len(src)], transmute([]u8)src)
	return string(out_buf[:len(src)]), true
}

// Compute the currently displayed text for the predicted word span `[replace_start, comp.reading) + pending`
// from `s.display_segs` (or `english_word(s)` when English is visible).
session_predict_word_display :: proc(s: ^Session, replace_start: u16, out_buf: []u8) -> (string, bool) {
	if s == nil {
		return "", false
	}
	if s.english.visible {
		w := english_word(s)
		if len(w) > len(out_buf) {
			return "", false
		}
		copy(out_buf[:len(w)], transmute([]u8)w)
		return string(out_buf[:len(w)]), true
	}
	pos := 0
	for sg in s.display_segs {
		if sg.end <= replace_start {
			continue
		}
		if pos + len(sg.surface) > len(out_buf) {
			return "", false
		}
		copy(out_buf[pos : pos + len(sg.surface)], transmute([]u8)sg.surface)
		pos += len(sg.surface)
	}
	plen := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	if plen > 0 {
		if pos + plen > len(out_buf) {
			return "", false
		}
		copy(out_buf[pos : pos + plen], s.kana_state.pending[:plen])
		pos += plen
	}
	return string(out_buf[:pos]), true
}

// Append up to MAX_PREDICT_LIST (5) marked `.Prediction` candidates from `s.predict` to the end
// of `s.seg_cands` after all conversions of what was typed (TASK point 5).
@(private = "package")
append_space_predictions :: proc(s: ^Session) -> Error {
	if s == nil || len(s.predict.candidates) == 0 || s.predict.gen != s.comp.gen || s.comp.secure {
		return .None
	}
	if len(s.display_segs) == 0 || s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return .None
	}
	// Only attach predictions on the last segment (or single-segment composition).
	if s.focused_seg != len(s.display_segs) - 1 {
		return .None
	}
	sg := s.display_segs[s.focused_seg]
	// Only attach if replace_start matches the focused segment start OR covers the whole composition (0).
	whole := false
	if s.predict.replace_start == sg.start {
		whole = false
	} else if s.predict.replace_start == 0 {
		whole = true
	} else {
		return .None
	}

	params := default_predict_params()
	to_add: [MAX_PREDICT_LIST]Session_Predict_Item
	add_n := 0
	for item in s.predict.candidates {
		if add_n >= MAX_PREDICT_LIST {
			break
		}
		if len(item.surface) == 0 {
			continue
		}
		if !predict_meets_display_prefix_gate(item.source, int(s.predict.complete_kana), int(s.predict.typed_letters_len), params) {
			continue
		}
		// Skip duplicates already present in typed conversions.
		dup := false
		for existing in s.seg_cands {
			if existing.surface == item.surface {
				dup = true
				break
			}
		}
		if !dup {
			for k in 0 ..< add_n {
				if to_add[k].surface == item.surface {
					dup = true
					break
				}
			}
		}
		if dup {
			continue
		}
		to_add[add_n] = item
		add_n += 1
	}
	if add_n == 0 {
		return .None
	}

	old_n := len(s.seg_cands)
	expanded, merr := make([]Seg_Candidate, old_n + add_n, s.allocator)
	if merr != .None {
		return .Out_Of_Memory
	}
	built := 0
	published := false
	defer if !published {
		for k in 0 ..< built {
			c := &expanded[old_n + k]
			if c.surface != "" do delete(c.surface, s.allocator)
			if c.predict_reading != "" do delete(c.predict_reading, s.allocator)
			if c.predict_base != "" do delete(c.predict_base, s.allocator)
		}
		delete(expanded, s.allocator)
	}

	for k in 0 ..< add_n {
		it := to_add[k]
		sf, serr := strings.clone(it.surface, s.allocator)
		if serr != .None { return .Out_Of_Memory }
		pr, rerr := strings.clone(it.reading, s.allocator)
		if rerr != .None {
			delete(sf, s.allocator)
			return .Out_Of_Memory
		}
		pb, berr := strings.clone(it.base_surface, s.allocator)
		if berr != .None {
			delete(sf, s.allocator)
			delete(pr, s.allocator)
			return .Out_Of_Memory
		}
		expanded[old_n + k] = Seg_Candidate{
			surface         = sf,
			kind            = .Prediction,
			whole_comp      = whole,
			predict_reading = pr,
			predict_base    = pb,
			predict_source  = it.source,
		}
		built += 1
	}
	if old_n > 0 {
		copy(expanded[:old_n], s.seg_cands)
		delete(s.seg_cands, s.allocator)
	}
	s.seg_cands = expanded
	published = true
	return .None
}

// Accept and commit the top visible prediction (`Key_Kind.Take_Prediction`, TASK point 5).
// Does nothing (`pass = true`) whenever no prediction is visible.
@(private = "package")
handle_take_prediction_key :: proc(s: ^Session) -> (Step_Output, Error) {
	if s == nil || s.comp.mode != .Edit || s.comp.secure || s.comp.escaped || s.comp.pending_insert > 0 {
		return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = true}, true)
	}
	if !s.predict.visible || !s.predict.show_top1 || s.predict.gen != s.comp.gen || len(s.predict.candidates) == 0 {
		return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = true}, true)
	}
	if s.predict.replace_start > s.comp.reading {
		session_predict_clear(s)
		return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = true}, true)
	}

	pred := s.predict.candidates[0]
	if len(pred.surface) == 0 {
		session_predict_clear(s)
		return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = true}, true)
	}

	// Build committed surface: prefix before replace_start + predicted surface.
	surf_buf: [2048]u8
	spos := 0
	for sg in s.display_segs {
		if sg.end <= s.predict.replace_start {
			if spos + len(sg.surface) > len(surf_buf) {
				return Step_Output{}, .Out_Of_Memory
			}
			copy(surf_buf[spos : spos + len(sg.surface)], transmute([]u8)sg.surface)
			spos += len(sg.surface)
		} else {
			break
		}
	}
	if spos + len(pred.surface) > len(surf_buf) {
		return Step_Output{}, .Out_Of_Memory
	}
	copy(surf_buf[spos : spos + len(pred.surface)], transmute([]u8)pred.surface)
	spos += len(pred.surface)
	full_surf := string(surf_buf[:spos])

	// Flush pending romaji on a local copy to compute exact `core/compose` transition and undo reading.
	probe_kana := s.kana_state
	flush_buf: [MAX_KANA_EMIT_BYTES]u8
	flush_len := 0
	flush_runes := 0
	if s.kana_state.pending_len > 0 {
		kana_ok: bool
		flush_len, flush_runes, kana_ok = kana_flush_state(s.kana_rules, s.kana_pool, &probe_kana, flush_buf[:])
		if !kana_ok {
			return Step_Output{}, .Bad_Romaji
		}
	}
	read_buf: [int(compose.MAX_READING) * 4 + MAX_KANA_EMIT_BYTES]u8
	rpos := 0
	if s.reading_bytes > 0 {
		rpos = copy(read_buf[:], s.reading_buf[:s.reading_bytes])
	}
	if flush_len > 0 && rpos + flush_len <= len(read_buf) {
		copy(read_buf[rpos : rpos + flush_len], flush_buf[:flush_len])
		rpos += flush_len
	}
	full_read := string(read_buf[:rpos])

	next_comp := s.comp
	teff := compose.Effect{}
	if flush_runes > 0 {
		if u16(flush_runes) <= compose.MAX_READING - next_comp.reading {
			teff = compose.type_kana(&next_comp, u16(flush_runes))
			if teff.pass || next_comp.gen == s.comp.gen {
				return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = true}, true)
			}
		}
	}
	ceff := compose.enter(&next_comp)
	if ceff.pass && ceff.insert == 0 {
		return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = true}, true)
	}

	is_eng := pred.source == .Learned_English
	append_space := commit_should_append_space(s, 0, full_surf, is_eng, true)
	saved_keys := s.typed
	if flush_runes > 0 && !saved_keys.overflowed && saved_keys.count > 0 {
		saved_keys.entries[saved_keys.count - 1].reading = u8(min(int(s.comp.reading) + flush_runes, int(compose.MAX_READING)))
		saved_keys.entries[saved_keys.count - 1].pending = 0
	}

	// Capture chosen word for own learning (only applied by host after confirmed client insert).
	chosen := Session_Chosen_Batch{}
	chosen_batch_push(&chosen, pred.reading, pred.base_surface, is_eng)

	_, _, serr := stage_prefix_text(s, 0, true, true, true, full_surf, full_read, append_space)
	if serr != .None {
		return Step_Output{}, .Out_Of_Memory
	}

	s.kana_state = probe_kana
	s.comp = next_comp
	s.pending_chosen_words = chosen
	s.pending_commit_keys = saved_keys
	clear_active_composition_buffers(s)
	if !s.staged_commits && s.comp.pending_insert > 0 {
		_ = session_commit_done(s, .Confirmed)
	}
	agg := compose.Effect{
		insert     = ceff.insert,
		cancel     = teff.cancel || ceff.cancel,
		close_list = teff.close_list || ceff.close_list,
	}
	return build_step_output(s, agg, false)
}

// Capture chosen words from the current session before finalizing an Enter commit.
@(private = "package")
capture_commit_chosen_words :: proc(s: ^Session) -> Session_Chosen_Batch {
	batch: Session_Chosen_Batch
	if s == nil || s.comp.secure {
		return batch
	}
	if s.english.visible {
		if !s.english.pair_visible {
			w := english_word(s)
			if len(w) >= 2 {
				chosen_batch_push(&batch, "", w, true)
			}
		}
		return batch
	}
	if s.comp.mode == .Choose && s.focused_cand >= 0 && s.focused_cand < len(s.seg_cands) {
		fc := s.seg_cands[s.focused_cand]
		if fc.kind == .Prediction {
			chosen_batch_push(&batch, fc.predict_reading, fc.predict_base, fc.predict_source == .Learned_English)
			return batch
		}
		if s.whole_comp_preview && fc.pair_form == 0 && (fc.kind == .Halfwidth_Ascii || fc.typed_slot != .None) {
			chosen_batch_push(&batch, "", fc.surface, true)
			return batch
		}
	}
	for sg in s.display_segs {
		if sg.is_typed_ascii {
			chosen_batch_push(&batch, "", sg.surface, true)
		} else if utf8.rune_count_in_string(sg.reading) >= 2 && len(sg.surface) > 0 {
			chosen_batch_push(&batch, sg.reading, sg.surface, false)
		}
	}
	return batch
}

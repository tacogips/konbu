package engine

import "core:strings"
import "core:unicode/utf8"
import "konbu:core/compose"
import "konbu:core/kana"

// Session-level user-dictionary prediction state, word-start border matching,
// Tab acceptance (`Key_Kind.Take_Prediction`), and Space exact-input conversion candidates
// marked `ユーザ辞書` first in the candidate list.

Session_Predict :: struct {
	phrase:            string,         // owned predicted phrase from user dictionary
	input:             string,         // owned matched user-dictionary input
	kind:              User_Dict_Kind, // .Kana or .Other
	gen:               u32,            // exact comp.gen this prediction belongs to
	replace_start:     u16,            // reading rune offset [replace_start, comp.reading)
	complete_kana:     u16,            // complete kana count of active word
	typed_letters_len: u16,            // typed ASCII letter count of active word
	is_exact:          bool,           // true iff matched input == word (allows 1-char exact match)
	visible:           bool,           // true iff currently displayed (Tab takes phrase)
}

// Attach a non-owning immutable `User_Dict` snapshot to `s` (lifetime managed by host).
session_set_user_dict :: proc(s: ^Session, ud: ^User_Dict) {
	if s == nil {
		return
	}
	s.user_dict = ud
}

// Free and clear all session prediction state.
session_predict_clear :: proc(s: ^Session) {
	if s == nil {
		return
	}
	if s.predict.phrase != "" do delete(s.predict.phrase, s.allocator)
	if s.predict.input != "" do delete(s.predict.input, s.allocator)
	s.predict = {}
}

// Install a single matched user-dictionary prediction for `gen` on `s`.
session_predict_set_match :: proc(
	s: ^Session,
	gen: u32,
	m: User_Dict_Match,
	make_visible: bool,
) -> bool {
	if s == nil || m.entry == nil || len(m.entry.phrase) == 0 || m.entry.has_line_break {
		session_predict_clear(s)
		return false
	}
	if s.comp.mode != .Edit || s.comp.secure || s.comp.escaped || s.comp.pending_insert > 0 {
		session_predict_clear(s)
		return false
	}
	if gen == 0 || s.comp.gen != gen || m.replace_start > s.comp.reading {
		session_predict_clear(s)
		return false
	}
	// Verify prefix-length rule: >= 2 kana/letters, or exact match to a shorter input.
	if !m.is_exact {
		if m.entry.kind == .Kana && int(m.complete_kana) < USER_DICT_MIN_PREFIX_RUNES {
			session_predict_clear(s)
			return false
		}
		if m.entry.kind == .Other && int(m.typed_letters_len) < USER_DICT_MIN_PREFIX_RUNES {
			session_predict_clear(s)
			return false
		}
	}

	// Fast path when the same phrase/input/span already sits on `s.predict`: update in place (0 allocs).
	if s.predict.phrase == m.entry.phrase && s.predict.input == m.entry.input &&
	   s.predict.kind == m.entry.kind && s.predict.replace_start == m.replace_start {
		s.predict.gen = gen
		s.predict.complete_kana = m.complete_kana
		s.predict.typed_letters_len = m.typed_letters_len
		s.predict.is_exact = m.is_exact
		s.predict.visible = make_visible
		return true
	}

	ph, perr := strings.clone(m.entry.phrase, s.allocator)
	if perr != .None {
		return false
	}
	inp, ierr := strings.clone(m.entry.input, s.allocator)
	if ierr != .None {
		delete(ph, s.allocator)
		return false
	}
	session_predict_clear(s)
	s.predict = Session_Predict{
		phrase            = ph,
		input             = inp,
		kind              = m.entry.kind,
		gen               = gen,
		replace_start     = m.replace_start,
		complete_kana     = m.complete_kana,
		typed_letters_len = m.typed_letters_len,
		is_exact          = m.is_exact,
		visible           = make_visible,
	}
	return true
}

// Mark whether the installed user-dictionary prediction is currently shown to the user.
session_predict_set_visible :: proc(s: ^Session, visible: bool) {
	if s == nil {
		return
	}
	if !visible {
		s.predict.visible = false
		return
	}
	if s.comp.mode == .Edit && !s.comp.secure && !s.comp.escaped && s.comp.pending_insert == 0 &&
	   s.predict.gen == s.comp.gen && len(s.predict.phrase) > 0 {
		s.predict.visible = true
	}
}

@(private = "file")
rune_is_kana_script :: proc "contextless" (r: rune) -> bool {
	return (r >= 0x3041 && r <= 0x3096) || (r >= 0x30A1 && r <= 0x30FA) || r == 0x30FC
}

@(private = "file")
rune_is_ascii_letter_or_digit :: proc "contextless" (r: rune) -> bool {
	return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9')
}

// Extract the raw typed printable ASCII characters from reading rune offset `start` through
// the cursor (including any pending romaji keystrokes). Rejects spans containing JIS voicing keys.
// Uses `extract_key_boundaries` for `start > 0` so single-`n` `ん` and geminate `っ` flushes
// (which advance `reading` while leaving `pending > 0`) preserve the exact first ASCII letter.
@(private = "package")
typed_keys_from_to_cursor :: proc(s: ^Session, start: u16, buf: []u8) -> (string, bool) {
	if s == nil || s.typed.overflowed || s.typed.count == 0 || start > s.comp.reading {
		return "", false
	}
	k0 := 0
	if start > 0 {
		bm, bok := extract_key_boundaries(s, 0)
		if !bok {
			return "", false
		}
		k0 = int(bm.bound_key[start])
		if k0 < 0 || k0 >= s.typed.count {
			return "", false
		}
	} else if s.typed.prefix_trimmed {
		return "", false
	}
	n := s.typed.count - k0
	if n <= 0 || n > len(buf) {
		return "", false
	}
	for i in 0 ..< n {
		e := s.typed.entries[k0 + i]
		if e.is_voicing || !is_printable_ascii(e.latin) {
			return "", false
		}
		buf[i] = e.latin
	}
	return string(buf[:n]), true
}

// Collect sorted unique valid word-start borders `b` in `[s.settled_end, s.comp.reading]`:
// 1. Border of the composition (`0`, when `settled_end == 0`).
// 2. Phrase border of the conversion (`sg.start` for segments in `s.display_segs`).
// 3. Change between letters and kana (`reading[b-1]` vs `reading[b]`, or kana before pending Latin).
@(private = "file")
collect_word_start_borders :: proc(s: ^Session, out: []u16) -> int {
	n_runes := s.comp.reading
	min_b := s.settled_end
	seen: [int(compose.MAX_READING) + 1]bool

	// 1. Composition border.
	if min_b == 0 {
		seen[0] = true
	}

	// 2. Phrase borders of the conversion.
	for sg in s.display_segs {
		if sg.start >= min_b && sg.start <= n_runes && int(sg.start) < len(seen) {
			seen[sg.start] = true
		}
	}

	// 3. Script transitions between letters and kana in `reading_buf`.
	if n_runes >= 2 {
		prev_r: rune
		prev_ok := false
		for idx in u16(0) ..< n_runes {
			b0 := int(s.rune_offs[idx])
			b1 := int(s.rune_offs[idx + 1])
			if b0 < 0 || b1 <= b0 || b1 > s.reading_bytes {
				prev_ok = false
				continue
			}
			r, w := utf8.decode_rune_in_string(string(s.reading_buf[b0:b1]))
			if w <= 0 {
				prev_ok = false
				continue
			}
			if prev_ok && idx >= min_b {
				p_kana := rune_is_kana_script(prev_r)
				c_kana := rune_is_kana_script(r)
				p_let := rune_is_ascii_letter_or_digit(prev_r)
				c_let := rune_is_ascii_letter_or_digit(r)
				if (p_kana && c_let) || (p_let && c_kana) {
					seen[idx] = true
				}
			}
			prev_r = r
			prev_ok = true
		}
	}

	// Also allow pending ASCII right after kana (`きょうは` + pending `sh`).
	if s.kana_state.pending_len > 0 && n_runes > 0 && n_runes >= min_b && int(n_runes) < len(seen) {
		b0 := int(s.rune_offs[n_runes - 1])
		b1 := int(s.rune_offs[n_runes])
		if b0 >= 0 && b1 > b0 && b1 <= s.reading_bytes {
			last_r, w := utf8.decode_rune_in_string(string(s.reading_buf[b0:b1]))
			if w > 0 && rune_is_kana_script(last_r) {
				seen[n_runes] = true
			}
		}
	}

	cnt := 0
	for b in 0 ..= int(n_runes) {
		if seen[b] && cnt < len(out) {
			out[cnt] = u16(b)
			cnt += 1
		}
	}
	return cnt
}

// Synchronous, zero-allocation user-dictionary lookup for the active word being typed.
// Evaluates all valid word-start borders and selects the overall best entry by:
// exact input first, then shortest remaining input, then dictionary order.
session_user_dict_lookup :: proc(s: ^Session, ud: ^User_Dict) -> (match: User_Dict_Match, ok: bool) {
	if s == nil || ud == nil || len(ud.entries) == 0 {
		return {}, false
	}
	if s.comp.mode != .Edit || s.comp.secure || s.comp.escaped || s.comp.pending_insert > 0 || s.raw_last_seg {
		return {}, false
	}
	if s.comp.reading == 0 && s.kana_state.pending_len == 0 {
		return {}, false
	}

	borders: [int(compose.MAX_READING) + 1]u16
	n_borders := collect_word_start_borders(s, borders[:])
	if n_borders == 0 {
		return {}, false
	}

	is_better :: proc "contextless" (
		cand_exact: bool, cand_rem: u16, cand_order: u32,
		best_exact: bool, best_rem: u16, best_order: u32,
	) -> bool {
		if cand_exact != best_exact {
			return cand_exact
		}
		if cand_rem != best_rem {
			return cand_rem < best_rem
		}
		return cand_order < best_order
	}

	plen := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	pend := s.kana_state.pending[:plen]
	typed_buf: [MAX_TYPED_KEYS]u8

	best_e: ^User_Dict_Entry = nil
	best_b: u16 = 0
	best_rem: u16 = 0
	best_exact := false
	best_kana: u16 = 0
	best_typed: u16 = 0
	found := false

	for bi in 0 ..< n_borders {
		b := borders[bi]

		// 1. Kana entries against reading[b .. comp.reading) + pending romaji.
		if b < s.comp.reading && len(ud.kana_sorted) > 0 {
			b0 := int(s.rune_offs[b])
			b1 := int(s.rune_offs[s.comp.reading])
			if b0 >= 0 && b1 > b0 && b1 <= s.reading_bytes {
				rd_slice := string(s.reading_buf[b0:b1])
				ke, krem, kexact, kok := user_dict_find_best_prediction(
					ud, .Kana, rd_slice, pend, s.kana_rules, s.kana_pool,
				)
				if kok && (!found || is_better(kexact, krem, ke.dict_order, best_exact, best_rem, best_e.dict_order)) {
					best_e = ke
					best_b = b
					best_rem = krem
					best_exact = kexact
					best_kana = s.comp.reading - b
					best_typed = 0
					found = true
				}
			}
		}

		// 2. Non-kana entries against typed letters from `b` to cursor (including pending).
		if len(ud.other_sorted) > 0 {
			if tw, tok := typed_keys_from_to_cursor(s, b, typed_buf[:]); tok && len(tw) > 0 {
				oe, orem, oexact, ook := user_dict_find_best_prediction(ud, .Other, tw)
				if ook && (!found || is_better(oexact, orem, oe.dict_order, best_exact, best_rem, best_e.dict_order)) {
					best_e = oe
					best_b = b
					best_rem = orem
					best_exact = oexact
					best_kana = s.comp.reading - b
					best_typed = u16(len(tw))
					found = true
				}
			}
		}
	}

	if !found {
		return {}, false
	}
	return User_Dict_Match{
		entry             = best_e,
		replace_start     = best_b,
		complete_kana     = best_kana,
		typed_letters_len = best_typed,
		rem_runes         = best_rem,
		is_exact          = best_exact,
	}, true
}

// Compute the currently displayed text for the predicted word span `[replace_start, comp.reading) + pending`.
// Handles both segment boundaries and mid-segment script-change borders.
session_predict_word_display :: proc(s: ^Session, replace_start: u16, out_buf: []u8) -> (string, bool) {
	if s == nil {
		return "", false
	}
	if s.english.visible && replace_start == 0 {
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
		piece := sg.surface
		if sg.start < replace_start && replace_start < sg.end && sg.end <= s.comp.reading {
			// Mid-segment border (e.g. script change inside a raw/unconverted segment).
			b0 := int(s.rune_offs[replace_start])
			b1 := int(s.rune_offs[sg.end])
			if b0 >= 0 && b1 >= b0 && b1 <= s.reading_bytes {
				piece = string(s.reading_buf[b0:b1])
			}
		}
		if pos + len(piece) > len(out_buf) {
			return "", false
		}
		copy(out_buf[pos : pos + len(piece)], transmute([]u8)piece)
		pos += len(piece)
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

// Compute the displayed prefix BEFORE `replace_start` (used when committing a Tab prediction).
@(private = "file")
copy_display_prefix_before :: proc(s: ^Session, replace_start: u16, out_buf: []u8) -> (int, bool) {
	pos := 0
	for sg in s.display_segs {
		if sg.end <= replace_start {
			if pos + len(sg.surface) > len(out_buf) {
				return 0, false
			}
			copy(out_buf[pos : pos + len(sg.surface)], transmute([]u8)sg.surface)
			pos += len(sg.surface)
		} else if sg.start < replace_start && replace_start <= s.comp.reading {
			// Mid-segment script-change border: preserve the portion of `sg` before `replace_start`.
			b0 := int(s.rune_offs[sg.start])
			b1 := int(s.rune_offs[replace_start])
			if b0 >= 0 && b1 >= b0 && b1 <= s.reading_bytes {
				piece := string(s.reading_buf[b0:b1])
				if pos + len(piece) > len(out_buf) {
					return 0, false
				}
				copy(out_buf[pos : pos + len(piece)], transmute([]u8)piece)
				pos += len(piece)
			}
			break
		} else {
			break
		}
	}
	return pos, true
}

// Prepend exact-input user-dictionary conversion candidates (`Seg_Candidate_Kind.User_Dict`,
// marked `ユーザ辞書`) to the front of `s.seg_cands` when Space opens the candidate list.
// Live conversion never inserts user-dictionary phrases by itself.
@(private = "package")
prepend_user_dict_candidates :: proc(s: ^Session) -> Error {
	if s == nil || s.user_dict == nil || len(s.user_dict.entries) == 0 || s.comp.secure {
		return .None
	}
	if len(s.display_segs) == 0 || s.focused_seg < 0 || s.focused_seg >= len(s.display_segs) {
		return .None
	}
	ud := s.user_dict
	sg := s.display_segs[s.focused_seg]
	single_whole := len(s.display_segs) == 1 && sg.start == 0 && sg.end == s.comp.reading

	UD_Cand :: struct {
		phrase:     string,
		whole_comp: bool,
		dict_order: u32,
	}
	collected: [USER_DICT_MAX_EXACT_HITS * 2]UD_Cand
	coll_n := 0

	push_ud :: proc(arr: []UD_Cand, cnt: ^int, phrase: string, whole_comp: bool, order: u32) {
		if len(phrase) == 0 || cnt^ >= len(arr) {
			return
		}
		for i in 0 ..< cnt^ {
			if arr[i].phrase == phrase && arr[i].whole_comp == whole_comp {
				return
			}
		}
		arr[cnt^] = UD_Cand{phrase = phrase, whole_comp = whole_comp, dict_order = order}
		cnt^ += 1
	}

	hits: [USER_DICT_MAX_EXACT_HITS]^User_Dict_Entry
	typed_buf: [MAX_TYPED_KEYS]u8

	// 1. Whole-composition exact input (only when segment 0 is focused and nothing settled).
	if s.focused_seg == 0 && s.settled_end == 0 && s.comp.reading > 0 {
		whole_rd := active_reading(s)
		n_kh := user_dict_find_exact(ud, .Kana, whole_rd, hits[:])
		for i in 0 ..< n_kh {
			push_ud(collected[:], &coll_n, hits[i].phrase, !single_whole, hits[i].dict_order)
		}
		if tw, _, tok := typed_keys_span(s, 0, s.comp.reading, typed_buf[:], min_len = 1); tok && len(tw) > 0 {
			n_oh := user_dict_find_exact(ud, .Other, tw, hits[:])
			for i in 0 ..< n_oh {
				push_ud(collected[:], &coll_n, hits[i].phrase, !single_whole, hits[i].dict_order)
			}
		}
	}

	// 2. Focused-segment exact input (when multi-segment or not already covered above).
	if !single_whole || s.focused_seg != 0 || s.settled_end != 0 {
		if len(sg.reading) > 0 {
			n_kh := user_dict_find_exact(ud, .Kana, sg.reading, hits[:])
			for i in 0 ..< n_kh {
				push_ud(collected[:], &coll_n, hits[i].phrase, false, hits[i].dict_order)
			}
		}
		if tw, _, tok := typed_keys_span(s, sg.start, sg.end, typed_buf[:], min_len = 1); tok && len(tw) > 0 {
			n_oh := user_dict_find_exact(ud, .Other, tw, hits[:])
			for i in 0 ..< n_oh {
				push_ud(collected[:], &coll_n, hits[i].phrase, false, hits[i].dict_order)
			}
		}
	}

	if coll_n == 0 {
		return .None
	}

	// Keep dictionary order within whole-comp / segment groups.
	for i := 1; i < coll_n; i += 1 {
		cur := collected[i]
		j := i
		for j > 0 {
			prev := collected[j - 1]
			better := (cur.whole_comp && !prev.whole_comp) ||
				(cur.whole_comp == prev.whole_comp && cur.dict_order < prev.dict_order)
			if !better do break
			collected[j] = prev
			j -= 1
		}
		collected[j] = cur
	}

	// Count existing non-duplicate candidates to keep after user-dict entries.
	keep_n := 0
	for existing in s.seg_cands {
		dup := false
		for k in 0 ..< coll_n {
			if existing.surface == collected[k].phrase && (existing.whole_comp == collected[k].whole_comp || single_whole || existing.bracket_reading) {
				dup = true
				break
			}
		}
		if !dup {
			keep_n += 1
		}
	}

	expanded, merr := make([]Seg_Candidate, coll_n + keep_n, s.allocator)
	if merr != .None {
		return .Out_Of_Memory
	}
	built := 0
	published := false
	defer if !published {
		for k in 0 ..< built {
			if expanded[k].surface != "" do delete(expanded[k].surface, s.allocator)
		}
		delete(expanded, s.allocator)
	}

	for k in 0 ..< coll_n {
		sf, serr := strings.clone(collected[k].phrase, s.allocator)
		if serr != .None {
			return .Out_Of_Memory
		}
		p := translit_pos_id(s.eng, sf, .User_Dict) if s.eng != nil else u16(0)
		expanded[k] = Seg_Candidate{
			surface    = sf,
			kind       = .User_Dict,
			first_lid  = p,
			last_rid   = p,
			whole_comp = collected[k].whole_comp,
		}
		built += 1
	}

	dst := coll_n
	for &existing in s.seg_cands {
		dup := false
		for k in 0 ..< coll_n {
			if existing.surface == collected[k].phrase && (existing.whole_comp == collected[k].whole_comp || single_whole || existing.bracket_reading) {
				dup = true
				break
			}
		}
		if dup {
			if existing.surface != "" do delete(existing.surface, s.allocator)
		} else {
			expanded[dst] = existing
			dst += 1
		}
	}
	if s.seg_cands != nil {
		delete(s.seg_cands, s.allocator)
	}
	s.seg_cands = expanded
	s.focused_cand = 0
	s.cand_scroll = 0
	published = true
	return .None
}

// Accept and commit the visible user-dictionary prediction (`Key_Kind.Take_Prediction`).
// Does nothing (`pass = true`) whenever no prediction is visible.
@(private = "package")
handle_take_prediction_key :: proc(s: ^Session) -> (Step_Output, Error) {
	if s == nil || s.comp.mode != .Edit || s.comp.secure || s.comp.escaped || s.comp.pending_insert > 0 {
		return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = true}, true)
	}
	if !s.predict.visible || s.predict.gen != s.comp.gen || len(s.predict.phrase) == 0 {
		return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = true}, true)
	}
	if s.predict.replace_start > s.comp.reading {
		session_predict_clear(s)
		return build_step_output(s, compose.Effect{keep = s.comp.reading, pass = true}, true)
	}

	phrase := s.predict.phrase
	kind := s.predict.kind

	// Build committed surface: displayed text before replace_start + predicted phrase.
	surf_buf: [2048]u8
	spos, pok := copy_display_prefix_before(s, s.predict.replace_start, surf_buf[:])
	if !pok || spos + len(phrase) > len(surf_buf) {
		return Step_Output{}, .Out_Of_Memory
	}
	copy(surf_buf[spos : spos + len(phrase)], transmute([]u8)phrase)
	spos += len(phrase)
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

	is_eng := kind == .Other
	append_space := commit_should_append_space(s, 0, full_surf, is_eng, true)
	saved_keys := s.typed
	if flush_runes > 0 && !saved_keys.overflowed && saved_keys.count > 0 {
		saved_keys.entries[saved_keys.count - 1].reading = u8(min(int(s.comp.reading) + flush_runes, int(compose.MAX_READING)))
		saved_keys.entries[saved_keys.count - 1].pending = 0
	}

	_, _, serr := stage_prefix_text(s, 0, true, true, true, full_surf, full_read, append_space)
	if serr != .None {
		return Step_Output{}, .Out_Of_Memory
	}

	s.kana_state = probe_kana
	s.comp = next_comp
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

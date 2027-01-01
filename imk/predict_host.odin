package imk

import "core:strings"
import "core:unicode/utf8"
import "konbu:core/kana"
import "konbu:engine"
import "konbu:model"
import "konbu:panel"
import "konbu:settings"

// Host-side instant user-dictionary prediction lifecycle:
// - Synchronous, main-thread lookup from the immutable `engine.User_Dict` snapshot on every
//   `.Char` key press — zero model calls, zero calm pause, zero file I/O on the key path.
// - Displays at most one matching phrase in a transparent, click-through, non-activating inline
//   overlay directly right of the last marked character (`firstRectForCharacterRange` of
//   `{end-1, 1}`), in light grey with a dotted underline and a small mark showing the configured
//   `take_prediction` chord (default `Tab`).
// - Long phrases hitting the right edge of the screen are truncated with `…` in the inline
//   overlay; falls back to the styled one-line candidate window (`Panel_Mode.Predict`) when text
//   follows on the same line or no usable screen position / room exists.
// - Marked text and document NEVER contain anything that was not typed or taken.
// - Issues AT MOST ONE extra client call per key (`first_rect_char`) while a prediction is
//   visible, and ZERO extra client calls otherwise (0 calls while idle, no periodic polling).
// - Verifies marked range, selection, and position on demand when `Tab` is pressed or the
//   fallback prediction row is clicked; arms a single bounded one-shot dismiss timeout when
//   the client did not report document position at composition start.

// Bounded lifetime for prediction display when the client does not answer document-position
// queries (e.g. no document access, terminals, excluded apps, or unresponsive client).
// Fires once as a one-shot dismiss with zero client calls.
PREDICT_UNANSWERED_TIMEOUT_MS :: i64(3000)

// Position drift tolerance (points) for detecting client scroll/window move on verification.
PREDICT_RECT_DRIFT_PT :: f64(2.0)

Predict_Display_Mode :: enum u8 {
	None,
	Inline,
	Panel,
}

@(private = "package")
effective_predict_unanswered_timeout_ns :: proc(st: ^Session_Table) -> i64 {
	if st != nil && st.predict_timeout_ns > 0 {
		return st.predict_timeout_ns
	}
	return PREDICT_UNANSWERED_TIMEOUT_MS * 1_000_000
}

@(private = "package")
ensure_inline_predict :: proc(st: ^Session_Table) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	if st.inline_predict_initialized {
		return true
	}
	if err := panel.inline_init(&st.inline_predict, st.panel_unattended, st.allocator); err != .None {
		st.last_panel_err = err
		st.panel_draw_failures += 1
		return false
	}
	st.inline_predict_initialized = true
	return true
}

@(private = "package")
session_hide_inline_predict :: proc(st: ^Session_Table, id: Session_ID) {
	if st == nil {
		return
	}
	if id == 0 || st.inline_predict_owner == id {
		if st.inline_predict_initialized {
			panel.inline_hide(&st.inline_predict)
		}
		st.inline_predict_owner = 0
	}
}

// Enable or disable light inline prediction on `st` at runtime.
// Note: user dictionary exact matches remain ordinary conversion candidates when Space opens the list.
session_table_set_predict_enabled :: proc(st: ^Session_Table, enabled: bool) {
	if st == nil || !st.initialized {
		return
	}
	st.predict_enabled = enabled
	if !enabled {
		for _, entry in st.entries {
			if entry != nil && !entry.closed {
				dismiss_entry_prediction(st, entry, hide_panel = true)
			}
		}
	}
}

@(private = "package")
destroy_table_prediction_state :: proc(st: ^Session_Table) {
	if st == nil {
		return
	}
	if st.inline_predict_initialized {
		panel.inline_destroy(&st.inline_predict)
		st.inline_predict_initialized = false
	}
	st.inline_predict_owner = 0
	destroy_table_user_dict(st)
	destroy_table_spell_host(st)
}

@(private = "package")
predict_shown_surface :: proc(entry: ^Session_Entry) -> string {
	if entry == nil || entry.predict_shown_surf_len == 0 {
		return ""
	}
	n := min(int(entry.predict_shown_surf_len), len(entry.predict_shown_surf_buf))
	return string(entry.predict_shown_surf_buf[:n])
}

@(private = "file")
set_entry_predict_shown_surface :: proc(entry: ^Session_Entry, surf: string) {
	if entry == nil {
		return
	}
	n := min(len(surf), len(entry.predict_shown_surf_buf))
	if n > 0 {
		copy(entry.predict_shown_surf_buf[:n], transmute([]u8)surf[:n])
	}
	entry.predict_shown_surf_len = u16(n)
}

// Clear only the prediction display snapshot/timeout tracking fields on `entry`.
@(private = "package")
clear_entry_predict_watch :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	entry.predict_has_expected_marked = false
	entry.predict_expected_marked = NOT_FOUND_RANGE
	entry.predict_has_expected_sel = false
	entry.predict_expected_sel = NOT_FOUND_RANGE
	entry.predict_has_expected_rect = false
	entry.predict_expected_rect = {}
	entry.predict_shown_surf_len = 0
	entry.predict_shown_ns = 0
	entry.predict_dismiss_deadline_ns = 0
}

// Dismiss any active prediction display/state on `entry` with zero client calls.
@(private = "package")
dismiss_entry_prediction :: proc(st: ^Session_Table, entry: ^Session_Entry, hide_panel := true) {
	if entry == nil {
		return
	}
	had_deadline := entry.predict_dismiss_deadline_ns > 0
	entry.predict_display = .None
	clear_entry_predict_watch(entry)
	if entry.has_sess {
		engine.session_predict_clear(&entry.sess)
	}
	if hide_panel && st != nil {
		session_hide_inline_predict(st, entry.id)
		if st.panel_mode == .Predict && st.panel_owner == entry.id {
			session_hide_panel(st, entry.id)
		}
	}
	if had_deadline && st != nil && st.initialized {
		sync_calm_timer(st)
	}
}

// Format the configured `take_prediction` chord display string (e.g. "Tab", "Control+E").
// Returns "" if the user unbound every chord for `take_prediction`.
@(private = "package")
format_take_prediction_key_label :: proc(entry: ^Session_Entry, buf: []u8) -> string {
	if entry == nil {
		return panel.INLINE_TAB_TEXT
	}
	binding := entry.active_keys[.Take_Prediction]
	if binding.count == 0 {
		return ""
	}
	if lbl, ok := settings.format_chord_display(binding.chords[0], buf); ok && len(lbl) > 0 {
		return lbl
	}
	return panel.INLINE_TAB_TEXT
}

@(private = "file")
format_predict_panel_hint :: proc(key_label: string, buf: []u8) -> string {
	if len(key_label) == 0 {
		return "Space 候補"
	}
	suffix :: " 確定　Space 候補"
	if len(key_label) + len(suffix) > len(buf) {
		return "Tab 確定　Space 候補"
	}
	pos := copy(buf[:], transmute([]u8)key_label)
	pos += copy(buf[pos:], transmute([]u8)string(suffix))
	return string(buf[:pos])
}

// True iff the client reported text right of the cursor on the SAME line at composition start.
// When the client does not answer (e.g. terminals), `ctx_right` is empty and this returns false.
@(private = "package")
entry_has_right_text_same_line :: proc(st: ^Session_Table, entry: ^Session_Entry) -> bool {
	if st == nil || entry == nil || !st.use_context || !entry.has_context || len(entry.ctx_right) == 0 {
		return false
	}
	r, w := utf8.decode_rune_in_string(entry.ctx_right)
	if w <= 0 {
		return false
	}
	return !model.is_context_line_break(r)
}

// Compute the currently SHOWN text of the active word `[replace_start, comp.reading) + pending`
// (from `entry.calm` when in calm live Edit so prefix/proposal split always matches the client's screen).
@(private = "package")
capture_shown_word_display :: proc(entry: ^Session_Entry, replace_start: u16, buf: []u8) -> (string, bool) {
	if entry == nil || !entry.has_sess {
		return "", false
	}
	s := &entry.sess
	if entry_in_calm_live_edit(entry) {
		if entry.calm.shown_english && replace_start == 0 {
			w := engine.english_word(s)
			if len(w) > len(buf) {
				return "", false
			}
			copy(buf[:len(w)], transmute([]u8)w)
			return string(buf[:len(w)]), true
		}
		if len(entry.calm.segs) > 0 {
			pos := 0
			for sg in entry.calm.segs {
				if sg.end <= replace_start {
					continue
				}
				piece := sg.surface
				if sg.start < replace_start && replace_start < sg.end && sg.end <= s.comp.reading {
					b0 := int(s.rune_offs[replace_start])
					b1 := int(s.rune_offs[sg.end])
					if b0 >= 0 && b1 >= b0 && b1 <= s.reading_bytes {
						piece = string(s.reading_buf[b0:b1])
					}
				}
				if pos + len(piece) > len(buf) {
					return "", false
				}
				copy(buf[pos : pos + len(piece)], transmute([]u8)piece)
				pos += len(piece)
			}
			plen := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
			if plen > 0 {
				if pos + plen > len(buf) {
					return "", false
				}
				copy(buf[pos : pos + plen], s.kana_state.pending[:plen])
				pos += plen
			}
			return string(buf[:pos]), true
		}
	}
	return engine.session_predict_word_display(s, replace_start, buf)
}

@(private = "file")
last_marked_char_u16_len :: proc(entry: ^Session_Entry) -> u64 {
	if entry == nil || !entry.has_last_marked {
		return 1
	}
	txt := strings.to_string(entry.last_marked_text)
	if len(txt) == 0 {
		return 1
	}
	r, w := utf8.decode_last_rune_in_string(txt)
	if w > 0 && r > 0xFFFF {
		return 2
	}
	return 1
}

// Compute the UTF-16 range `{end - last_u16, last_u16}` of the last character of marked text.
@(private = "file")
last_char_range_from_marked :: proc(entry: ^Session_Entry, mr: UTF16_Range) -> (UTF16_Range, bool) {
	if !range_valid(mr) || mr.length == 0 {
		return NOT_FOUND_RANGE, false
	}
	last_u16 := min(last_marked_char_u16_len(entry), mr.length)
	return UTF16_Range{
		location = mr.location + mr.length - last_u16,
		length   = last_u16,
	}, true
}

// Lazily capture the marked-range start location once per composition when `context = false`
// or in apps excluded from context reading (reading NO document text). Cached on `entry` so
// subsequent keys while typing on make 0 extra `markedRange` calls (steady state <= +1 call/key).
@(private = "file")
ensure_comp_start_loc_for_predict :: proc(entry: ^Session_Entry, client: ^Client) {
	if entry == nil || entry.has_comp_start_loc || entry.comp_start_loc_queried {
		return
	}
	entry.comp_start_loc_queried = true
	if client == nil || client_aborted(client) || client.marked_range == nil {
		return
	}
	mr, mr_ok := client_marked_range(client)
	if entry.closed || client_aborted(client) {
		return
	}
	if mr_ok && range_valid(mr) && mr.length > 0 {
		entry.comp_start_loc = mr.location
		entry.has_comp_start_loc = true
	}
}

// Compute the known marked range without querying the client:
// uses `entry.comp_start_loc` (captured once at composition start or lazily on first prediction
// display when `context = false`) plus `entry.last_marked_len_u16` (known from `setMarkedText`).
@(private = "file")
known_marked_range_for_predict :: proc(entry: ^Session_Entry) -> (mr: UTF16_Range, has_doc_pos: bool) {
	if entry == nil || !entry.has_last_marked || entry.last_marked_len_u16 == 0 {
		return NOT_FOUND_RANGE, false
	}
	if entry.has_comp_start_loc {
		return UTF16_Range{
			location = entry.comp_start_loc,
			length   = entry.last_marked_len_u16,
		}, entry.has_context
	}
	return UTF16_Range{
		location = 0,
		length   = entry.last_marked_len_u16,
	}, false
}

// Query the screen rectangle (Cocoa coords) of the last character of marked text using
// `firstRectForCharacterRange` of `{end-1, 1}` (2 units for a trailing surrogate pair).
// Issues AT MOST ONE client call (`client_char_rect`); uses cached window level / fallback
// and known marked range so typing with a visible prediction adds at most 1 client call per key.
@(private = "package")
query_last_char_cocoa_rect_fast :: proc(
	entry: ^Session_Entry,
	client: ^Client,
) -> (rect: panel.Rect, level: i32, has_rect: bool) {
	level = entry.predict_last_level if (entry != nil && entry.predict_last_level != 0) else FALLBACK_WINDOW_LEVEL
	if client == nil || client_aborted(client) || (client.first_rect_char == nil && client.first_rect == nil) {
		return {}, level, false
	}
	mr, _ := known_marked_range_for_predict(entry)
	req := UTF16_Range{location = 0, length = 1}
	if lr, lok := last_char_range_from_marked(entry, mr); lok {
		req = lr
	}
	r, _, r_ok := client_char_rect(client, req)
	if client_aborted(client) || !r_ok {
		return {}, level, false
	}
	return panel.Rect{x = r.x, y = r.y, w = r.w, h = r.h}, level, true
}

// Decide whether the client's `selectedRange` (`sr`) allows keeping/taking the prediction
// for marked range `mr` and expected selection `exp_sel`.
// `sr` is evidence that the user moved the cursor only if it can belong to `mr`:
// - equal to `exp_sel` or to `mr`: allow;
// - inside `mr` (bounds included) but elsewhere: refuse, except the empty selection `{0, 0}`
//   when `mr` starts at 0 (clients such as Ghostty that do not track the composition cursor);
// - wholly or partly outside `mr`: the client does not report the composition cursor, so allow.
@(private = "package")
predict_selection_allows_panel :: proc(
	mr: UTF16_Range,
	sr: UTF16_Range,
	exp_sel: UTF16_Range,
) -> bool {
	if !range_valid(mr) || mr.length == 0 || !range_valid(sr) {
		return true
	}
	if sr == exp_sel || sr == mr {
		return true
	}
	mr_end := mr.location + mr.length
	sr_end := sr.location + sr.length
	if sr.location < mr.location || sr_end > mr_end {
		return true
	}
	if mr.location == 0 && sr.location == 0 && sr.length == 0 {
		return true
	}
	return false
}

// Verify on demand (ONLY when Tab is pressed or the fallback prediction panel row is clicked)
// that the client's marked range, selection, and last-character screen position (scroll/move)
// still match the snapshot taken when the prediction opened, and enforce the bounded timeout
// when the client does not answer. Returns `true` iff the prediction remains valid and visible.
@(private = "package")
predict_verify_client :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
) -> bool {
	if st == nil || entry == nil || entry.closed || !entry.has_sess ||
	   entry.predict_display == .None || !entry.sess.predict.visible {
		return false
	}
	if entry.predict_display == .Panel && (st.panel_mode != .Predict || st.panel_owner != entry.id) {
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return false
	}
	if entry.predict_display == .Inline && st.inline_predict_owner != entry.id {
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return false
	}
	// Ensure Tab takes ONLY the exact phrase currently shown on screen.
	if len(entry.sess.predict.phrase) == 0 ||
	   entry.sess.predict.phrase != predict_shown_surface(entry) {
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return false
	}
	now := current_time_ns(st)
	timeout_ns := effective_predict_unanswered_timeout_ns(st)

	// If a one-shot unanswered dismiss deadline has already elapsed, dismiss without calling client.
	if entry.predict_dismiss_deadline_ns > 0 && now >= entry.predict_dismiss_deadline_ns {
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return false
	}

	mr_answered := false
	cur_mr := NOT_FOUND_RANGE
	if gc != nil && !client_aborted(gc) && gc.marked_range != nil {
		mr, mr_ok := client_marked_range(gc)
		if entry.closed {
			return false
		}
		if mr_ok {
			if !range_valid(mr) || mr.length == 0 {
				dismiss_entry_prediction(st, entry, hide_panel = true)
				return false
			}
			if entry.predict_has_expected_marked && mr != entry.predict_expected_marked {
				dismiss_entry_prediction(st, entry, hide_panel = true)
				return false
			}
			if !entry.predict_has_expected_marked {
				entry.predict_has_expected_marked = true
				entry.predict_expected_marked = mr
			}
			cur_mr = mr
			mr_answered = true
		}
	}

	sr_answered := false
	if gc != nil && !client_aborted(gc) {
		sr, sr_ok := document_selection(gc, st.allocator)
		if entry.closed {
			return false
		}
		if sr_ok && range_valid(sr) {
			if entry.predict_has_expected_sel {
				if mr_answered && !predict_selection_allows_panel(cur_mr, sr, entry.predict_expected_sel) {
					dismiss_entry_prediction(st, entry, hide_panel = true)
					return false
				}
				if !mr_answered && sr != entry.predict_expected_sel {
					dismiss_entry_prediction(st, entry, hide_panel = true)
					return false
				}
			} else if mr_answered && entry.has_last_marked && entry.last_marked_len_u16 == cur_mr.length {
				exp_sel := UTF16_Range{
					location = cur_mr.location + entry.last_marked_sel.location,
					length   = entry.last_marked_sel.length,
				}
				if !predict_selection_allows_panel(cur_mr, sr, exp_sel) {
					dismiss_entry_prediction(st, entry, hide_panel = true)
					return false
				}
				entry.predict_has_expected_sel = true
				entry.predict_expected_sel = sr
			} else {
				entry.predict_has_expected_sel = true
				entry.predict_expected_sel = sr
			}
			sr_answered = true
		}
	}

	// Detect client scroll or window move on demand (no periodic polling).
	if entry.predict_has_expected_rect && gc != nil && !client_aborted(gc) &&
	   (gc.first_rect_char != nil || gc.first_rect != nil) {
		req := UTF16_Range{location = 0, length = 1}
		if mr_answered {
			if lr, lok := last_char_range_from_marked(entry, cur_mr); lok {
				req = lr
			}
		} else if entry.predict_has_expected_marked {
			if lr, lok := last_char_range_from_marked(entry, entry.predict_expected_marked); lok {
				req = lr
			}
		} else if entry.has_last_marked && entry.last_marked_len_u16 > 0 {
			if lr, lok := last_char_range_from_marked(entry, UTF16_Range{location = 0, length = entry.last_marked_len_u16}); lok {
				req = lr
			}
		}
		r, _, r_ok := client_char_rect(gc, req)
		if entry.closed {
			return false
		}
		if r_ok {
			exp := entry.predict_expected_rect
			if !(r.h > 0) || abs(r.x - exp.x) > PREDICT_RECT_DRIFT_PT || abs(r.y - exp.y) > PREDICT_RECT_DRIFT_PT {
				dismiss_entry_prediction(st, entry, hide_panel = true)
				return false
			}
		}
	}

	if mr_answered && sr_answered {
		if entry.predict_dismiss_deadline_ns != 0 {
			entry.predict_dismiss_deadline_ns = 0
			sync_calm_timer(st)
		}
		return true
	}

	// Client did not answer one or both queries: enforce bounded timeout since display opened.
	if entry.predict_shown_ns == 0 {
		entry.predict_shown_ns = now
	}
	if now - entry.predict_shown_ns >= timeout_ns {
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return false
	}
	if entry.predict_dismiss_deadline_ns == 0 {
		entry.predict_dismiss_deadline_ns = entry.predict_shown_ns + timeout_ns
		sync_calm_timer(st)
	}
	return true
}

// Show (or update in place without flicker) the single matched user-dictionary phrase:
// 1. Prefer the transparent, click-through inline overlay right of the last marked character
//    (truncating long phrases with `…` at the right screen edge when room exists).
// 2. Fall back to the styled one-line candidate window (`Panel_Mode.Predict`) when text follows
//    on the same line or the rect is missing, empty, off screen, or too close to the right edge.
// Issues AT MOST ONE client call (`first_rect_char`), and 0 calls when refreshing an already-open
// fallback panel in place. Never modifies marked text.
@(private = "file")
show_predict_display :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	word_disp: string,
	phrase: string,
	is_reposition := false,
) -> bool {
	if st == nil || entry == nil || entry.closed || !entry.has_sess || len(phrase) == 0 || fix_is_open(entry) {
		return false
	}
	if client == nil || client_aborted(client) {
		return false
	}

	split := panel.inline_predict_split(word_disp, phrase)
	if len(split.added) == 0 {
		return false
	}

	key_buf: [64]u8
	key_label := format_take_prediction_key_label(entry, key_buf[:])
	hint_buf: [128]u8
	panel_hint := format_predict_panel_hint(key_label, hint_buf[:])

	ensure_comp_start_loc_for_predict(entry, client)
	if entry.closed || client_aborted(client) || entry.deferred.len > 0 {
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return false
	}

	known_mr, has_doc_pos := known_marked_range_for_predict(entry)
	exp_sel := NOT_FOUND_RANGE
	if has_doc_pos && entry.has_last_marked {
		exp_sel = UTF16_Range{
			location = known_mr.location + entry.last_marked_sel.location,
			length   = entry.last_marked_sel.length,
		}
	}

	// Fast path when already showing the one-line fallback panel while typing on:
	// refresh in place with ZERO client calls!
	if is_reposition && entry.predict_display == .Panel && st.panel_mode == .Predict && st.panel_owner == entry.id {
		row := [1]panel.Row{{
			text           = phrase,
			annotation     = "ユーザ辞書",
			predict_styled = true,
			predict_prefix = len(split.prefix),
			show_whole     = true,
		}}
		if serr := panel.set_rows(&st.cand_panel, row[:], 0, "", panel_hint); serr != .None {
			dismiss_entry_prediction(st, entry, hide_panel = true)
			return false
		}
		st.panel_cands_gen = u64(entry.sess.comp.gen)
		rerr: panel.Error
		if st.panel_show_override != nil {
			rerr = st.panel_show_override(&st.cand_panel, panel.Rect{
				x = entry.predict_expected_rect.x,
				y = entry.predict_expected_rect.y,
				w = entry.predict_expected_rect.w,
				h = entry.predict_expected_rect.h,
			}, entry.predict_last_level)
		} else {
			rerr = panel.refresh(&st.cand_panel)
		}
		if rerr != .None {
			dismiss_entry_prediction(st, entry, hide_panel = true)
			return false
		}
		if has_doc_pos {
			entry.predict_has_expected_marked = true
			entry.predict_expected_marked = known_mr
			entry.predict_has_expected_sel = true
			entry.predict_expected_sel = exp_sel
		}
		set_entry_predict_shown_surface(entry, phrase)
		engine.session_predict_set_visible(&entry.sess, true)
		return true
	}

	// Query the last character screen rectangle ONCE (at most 1 client call per key!).
	has_right_same_line := entry_has_right_text_same_line(st, entry)
	char_rect, level, has_char_rect := query_last_char_cocoa_rect_fast(entry, client)
	if entry.closed || client_aborted(client) || entry.deferred.len > 0 {
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return false
	}

	// 1. Try transparent click-through inline overlay right of the last marked char
	//    unless text sits right of the cursor on the same line.
	if !has_right_same_line {
		rect_usable := has_char_rect &&
			char_rect.w > 0 &&
			char_rect.h >= panel.MIN_PLAUSIBLE_CHAR_HEIGHT &&
			char_rect.h <= panel.MAX_PLAUSIBLE_CHAR_HEIGHT

		if rect_usable && ensure_inline_predict(st) {
			if cerr := panel.inline_set_content(&st.inline_predict, word_disp, phrase, char_rect.h, key_label); cerr == .None {
				ierr: panel.Error
				if st.inline_predict_show_override != nil {
					ierr = st.inline_predict_show_override(&st.inline_predict, char_rect, level)
				} else {
					_, ierr = panel.inline_show_cocoa(&st.inline_predict, char_rect, level)
				}
				if ierr == .None {
					if st.panel_mode == .Predict && st.panel_owner == entry.id {
						session_hide_panel(st, entry.id)
					}
					st.last_panel_err = .None
					st.inline_predict_owner = entry.id
					entry.predict_display = .Inline
					entry.predict_has_expected_marked = has_doc_pos
					entry.predict_expected_marked = known_mr if has_doc_pos else NOT_FOUND_RANGE
					entry.predict_has_expected_sel = has_doc_pos
					entry.predict_expected_sel = exp_sel if has_doc_pos else NOT_FOUND_RANGE
					entry.predict_has_expected_rect = true
					entry.predict_expected_rect = Rect{x = char_rect.x, y = char_rect.y, w = char_rect.w, h = char_rect.h}
					entry.predict_last_level = level
					set_entry_predict_shown_surface(entry, phrase)
					now := current_time_ns(st)
					if !is_reposition {
						entry.predict_shown_ns = now
						if has_doc_pos {
							entry.predict_dismiss_deadline_ns = 0
						} else {
							entry.predict_dismiss_deadline_ns = now + effective_predict_unanswered_timeout_ns(st)
						}
						st.predict_inline_shown += 1
						st.predict_results_applied += 1
					}
					engine.session_predict_set_visible(&entry.sess, true)
					sync_calm_timer(st)
					return true
				}
			}
			// Inline failed (off screen or too close to right edge even with truncation): fall back to panel.
			session_hide_inline_predict(st, entry.id)
		}
	} else {
		session_hide_inline_predict(st, entry.id)
	}

	// 2. Fallback: styled one-line candidate window (`Panel_Mode.Predict`), reusing `char_rect`
	//    with ZERO extra client calls.
	if !ensure_session_panel(st) {
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return false
	}
	row := [1]panel.Row{{
		text           = phrase,
		annotation     = "ユーザ辞書",
		predict_styled = true,
		predict_prefix = len(split.prefix),
		show_whole     = true,
	}}
	if serr := panel.set_rows(&st.cand_panel, row[:], 0, "", panel_hint); serr != .None {
		st.last_panel_err = serr
		st.panel_draw_failures += 1
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return false
	}
	st.panel_owner = entry.id
	st.panel_mode = .Predict
	st.panel_cands_gen = u64(entry.sess.comp.gen)

	perr: panel.Error
	if st.panel_show_override != nil {
		perr = st.panel_show_override(&st.cand_panel, char_rect, level)
	} else if !has_char_rect {
		perr = .Placement_Failed
	} else {
		_, perr = panel.show_cocoa(&st.cand_panel, char_rect, level)
	}
	if perr != .None {
		panel.hide_overlay(&st.cand_panel, clear_placement = !has_char_rect || perr == .Placement_Failed)
		session_hide_panel(st, entry.id)
		st.last_panel_err = perr
		st.panel_draw_failures += 1
		entry.predict_display = .None
		clear_entry_predict_watch(entry)
		engine.session_predict_set_visible(&entry.sess, false)
		return false
	}
	st.last_panel_err = .None
	entry.predict_display = .Panel
	entry.predict_has_expected_marked = has_doc_pos
	entry.predict_expected_marked = known_mr if has_doc_pos else NOT_FOUND_RANGE
	entry.predict_has_expected_sel = has_doc_pos
	entry.predict_expected_sel = exp_sel if has_doc_pos else NOT_FOUND_RANGE
	if has_char_rect && char_rect.h > 0 {
		entry.predict_has_expected_rect = true
		entry.predict_expected_rect = Rect{x = char_rect.x, y = char_rect.y, w = char_rect.w, h = char_rect.h}
	} else {
		entry.predict_has_expected_rect = false
		entry.predict_expected_rect = {}
	}
	entry.predict_last_level = level
	set_entry_predict_shown_surface(entry, phrase)
	now := current_time_ns(st)
	if !is_reposition {
		entry.predict_shown_ns = now
		if has_doc_pos {
			entry.predict_dismiss_deadline_ns = 0
		} else {
			entry.predict_dismiss_deadline_ns = now + effective_predict_unanswered_timeout_ns(st)
		}
		st.predict_panel_shown += 1
		st.predict_results_applied += 1
	}
	engine.session_predict_set_visible(&entry.sess, true)
	sync_calm_timer(st)
	return true
}

// Instant synchronous user-dictionary prediction update right after a `.Char` key updated
// marked text (or after calm live conversion redrew marked text).
// - Zero model calls, zero calm pause, < 0.1 ms lookup for 2,000 entries.
// - At most 1 client call (`first_rect_char`) when a prediction is shown, 0 calls otherwise.
@(private = "package")
refresh_user_dict_prediction :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
) {
	if st == nil || entry == nil || entry.closed || !entry.has_sess {
		return
	}
	s := &entry.sess
	if !st.predict_enabled || st.user_dict == nil || len(st.user_dict.entries) == 0 ||
	   s.comp.mode != .Edit || s.comp.secure || s.comp.escaped || s.comp.pending_insert != 0 ||
	   s.raw_last_seg || entry.mark_state != .Active || fix_is_open(entry) || entry.deferred.len > 0 {
		if entry.predict_display != .None || s.predict.visible || len(s.predict.phrase) > 0 {
			dismiss_entry_prediction(st, entry, hide_panel = true)
		}
		return
	}

	m, ok := engine.session_user_dict_lookup(s, st.user_dict)
	if !ok || m.entry == nil || len(m.entry.phrase) == 0 {
		if entry.predict_display != .None || s.predict.visible || len(s.predict.phrase) > 0 {
			dismiss_entry_prediction(st, entry, hide_panel = true)
		}
		return
	}

	word_buf: [512]u8
	word_disp, wok := capture_shown_word_display(entry, m.replace_start, word_buf[:])
	if !wok || m.entry.phrase == word_disp {
		if entry.predict_display != .None || s.predict.visible || len(s.predict.phrase) > 0 {
			dismiss_entry_prediction(st, entry, hide_panel = true)
		}
		return
	}

	was_showing := entry.predict_display != .None && predict_shown_surface(entry) == m.entry.phrase
	if !engine.session_predict_set_match(s, s.comp.gen, m, make_visible = false) {
		dismiss_entry_prediction(st, entry, hide_panel = true)
		return
	}
	// A client call runs the run loop, where a reload can free the dictionary that `m` points into.
	phrase_buf: [engine.USER_DICT_MAX_PHRASE_BYTES]u8
	phrase := string(phrase_buf[:copy(phrase_buf[:], m.entry.phrase)])
	if !show_predict_display(st, entry, gc, word_disp, phrase, is_reposition = was_showing) {
		dismiss_entry_prediction(st, entry, hide_panel = true)
	}
}

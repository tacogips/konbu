// Applies an engine step to the client in insertion, marking, panel, and model-request order. It
// records the client mark and prepares the calm live display.
package imk

import "core:strings"
import "konbu:engine"
import "konbu:model"

// Tracks whether the client application actually owns a konbu composition mark (LP2).
Mark_State :: enum u8 {
	None,    // client definitely holds no active konbu mark
	Active,  // client accepted a non-empty konbu mark on mark_client
	Unknown, // a setMarkedText call failed and markedRange could not confirm state
}

@(private = "package")
Calm_Pre_Key :: struct {
	enabled:                 bool,
	key_kind:                engine.Key_Kind,
	key_latin:               u8,
	reading:                 u16,
	pending:                 u8,
	gen:                     u32,
	shown_english:           bool,
	decided_mixed_count:     int,
	had_trailing_pend_mixed: bool,
}

@(private = "package")
apply_step_to_client :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	out: engine.Step_Output,
	was_composing: bool,
	move_key: engine.Key_Kind = .Char,
	pre_calm: Calm_Pre_Key = {},
	replace_auto_space_range: UTF16_Range = NOT_FOUND_RANGE,
) {
	if entry == nil || entry.closed {
		return
	}
	// Fixed effect order (design 12): 1. insert, 2. marked text, 3. panel, 4. request.
	insert_ok := false
	_, _, pending_kana := engine.session_pending_commit(&entry.sess)
	if out.effect.insert > 0 && pending_kana > 0 {
		insert_ok = flush_pending_commit(st, entry, client, false) == .Confirmed
		if entry.closed {
			return
		}
	} else if pending_kana == 0 && len(out.inserted) > 0 && client != nil && client.insert_text != nil && !client_aborted(client) {
		// One-shot transition commit (e.g. entering secure input from active composition): never staged/retried.
		client_cache_invalidate_ranges(client)
		insert_ok = client.insert_text(client.data, out.inserted, NOT_FOUND_RANGE)
		if entry.closed {
			return
		}
		if insert_ok {
			clear_entry_mark(entry)
		} else {
			clear_entry_marked_offset(entry)
		}
	}

	// If a nested commit/deactivation arrived during insert_text, defer remaining mark/panel updates
	// so drain_deferred_callbacks commits any trailing active composition cleanly without a stale mark (LP6).
	if entry_has_deferred_stop(entry) {
		return
	}

	use_calm_step := false
	will_model_rank := false
	calm_buf: [2048]u8
	marked_to_draw := out.marked

	if client != nil && !client_aborted(client) {
		// Between a confirmed insertion (which cleared any old mark) and the new mark, refresh
		// surrounding context on rollover or advance cached left context on cap prefix trim (LP10).
		if insert_ok && out.started_new_composition && len(out.marked) > 0 {
			if st.use_context {
				ctx := read_or_fallback_context(st, entry, client)
				if entry.closed {
					destroy_context_result(&ctx, st.allocator)
					return
				}
				set_entry_context(st, entry, ctx, current_time_ns(st))
				entry.context_read_calls += 1
			} else {
				clear_entry_context(st, entry)
			}
		} else if insert_ok && out.prefix_committed && len(out.inserted) > 0 {
			if st.use_context && entry.has_context {
				advance_entry_left_context(st, entry, out.inserted, current_time_ns(st))
			} else {
				prev_has_loc := entry.has_comp_start_loc
				prev_loc := entry.comp_start_loc
				prev_queried := entry.comp_start_loc_queried
				if prev_has_loc {
					if u16_n, ok := utf16_len_of_utf8(out.inserted); ok {
						prev_loc += u64(u16_n)
					}
				}
				if st.use_context && len(entry.own_left) > 0 && same_own_left_client(entry, client) {
					max_chars := model.context_range_limit(st.context_range)
					if left_copy, lok := trim_left_context_tail(entry.own_left, max_chars, st.allocator); lok && len(left_copy) > 0 {
						set_entry_context(st, entry, Context_Result{left = left_copy, supported = true, from_own_left = true}, current_time_ns(st))
					}
				}
				if prev_has_loc {
					entry.comp_start_loc = prev_loc
					entry.has_comp_start_loc = true
					entry.comp_start_loc_queried = prev_queried
				}
			}
		}

		if entry_has_deferred_stop(entry) {
			return
		}

		_, _, rem_pending := engine.session_pending_commit(&entry.sess)
		if rem_pending > 0 {
			// Keep unconfirmed text intact on screen: render pending + active marked so neither a newly
			// trimmed prefix nor active composition text is overwritten or hidden, and keep entry.calm
			// aligned with the active composition so later retries never retain stale spans.
			calm_cancel_timers(entry)
			entry.calm.nonfinal_updated_gen = 0
			entry.calm.pause_applied_gen = 0
			if entry.sess.comp.reading > 0 {
				_ = calm_sync_from_real(st, entry)
			} else {
				calm_clear(st, entry)
			}
			_ = set_client_marked_combined(st, entry, client, out.marked)
			if entry.closed {
				return
			}
			sync_calm_timer(st)
		} else if len(out.marked) > 0 {
			calm_cancel_timers(entry)
			if pre_calm.enabled && !out.pass && entry_in_calm_live_edit(entry) {
				use_calm_step = true
				entry.calm.last_key_ns = current_time_ns(st)
				switch pre_calm.key_kind {
				case .Char:
					if out.started_new_composition {
						_ = calm_init_raw_from_session(st, entry)
					} else if out.prefix_committed && out.effect.insert > 0 {
						_ = calm_on_prefix_commit(st, entry, out.effect.insert)
					} else if entry.sess.comp.reading > pre_calm.reading {
						if pre_calm.shown_english {
							if entry.sess.english.visible && pre_calm.key_latin != 0 {
								entry.calm.shown_english = true
							} else if entry.sess.decided_mixed_count > 0 {
								entry.calm.shown_english = false
								_ = calm_on_append_kana(st, entry, pre_calm.reading)
							} else {
								_ = calm_init_raw_from_session(st, entry)
							}
						} else if pre_calm.had_trailing_pend_mixed {
							_ = calm_sync_from_real(st, entry)
						} else {
							_ = calm_on_append_kana(st, entry, pre_calm.reading)
						}
					} else if entry.sess.comp.reading == pre_calm.reading && entry.sess.comp.gen != pre_calm.gen {
						if entry.sess.kana_state.pending_len == 0 && pre_calm.pending == 0 {
							_ = calm_on_replace_last_kana(st, entry)
						} else if pre_calm.shown_english {
							if entry.sess.english.visible && pre_calm.key_latin != 0 {
								entry.calm.shown_english = true
							} else {
								_ = calm_init_raw_from_session(st, entry)
							}
						} else if !calm_segs_tile_reading(&entry.sess, entry.calm.segs[:]) {
							_ = calm_init_raw_from_session(st, entry)
						}
					}
				case .Backspace:
					if out.erased_pending > 0 {
						if pre_calm.shown_english {
							if entry.sess.english.visible {
								entry.calm.shown_english = true
							} else {
								_ = calm_init_raw_from_session(st, entry)
							}
						} else if entry.sess.decided_mixed_count < pre_calm.decided_mixed_count {
							_ = calm_sync_from_real(st, entry)
						}
					} else if out.erased_kana > 0 {
						_ = calm_on_backspace_kana(st, entry, pre_calm.shown_english)
					}
				case .Enter, .Space, .Escape, .Left, .Right, .Up, .Down, .Page_Up, .Page_Down, .Commit, .Undo, .Pass_Mod, .Take_Prediction:
				}

				// Without a usable Ready model, update segments before the last one from the
				// dictionary in the single keystroke draw (at most one change per key, zero extra draws).
				sync_model_status_from_worker(st)
				will_model_rank = out.effect.request &&
					!entry.sess.english.visible &&
					st.model_worker != nil &&
					st.model_state == .Ready &&
					!st.dict_error &&
					!entry.sess.comp.secure &&
					entry.sess.comp.pending_insert == 0 &&
					len(engine.session_candidates(&entry.sess)) > 0
				if !will_model_rank && pre_calm.key_kind == .Char && out.effect.convert &&
				   !entry.sess.english.visible && !entry.calm.shown_english {
					next_nf, built_nf, ok_nf := calm_prepare_nonfinal(st, entry)
					if ok_nf && built_nf {
						calm_commit_segs(st, entry, &next_nf, false)
					}
					entry.calm.nonfinal_updated_gen = entry.sess.comp.gen
				}
				if rendered, rok := calm_render_current(entry, calm_buf[:]); rok && len(rendered) > 0 {
					marked_to_draw = rendered
				}
			} else {
				_ = calm_sync_from_real(st, entry)
			}

			had_mark_before := entry.mark_state == .Active && same_mark_client(entry, client)
			replaced_auto_space := false
			mstat: Mark_Outcome
			if !had_mark_before && range_valid(replace_auto_space_range) && replace_auto_space_range.length == 1 {
				space_ctx: Context_Result
				space_ctx_ptr: ^Context_Result = &space_ctx if st.use_context else nil
				ur := undo_commit(client, " ", marked_to_draw, st.allocator, space_ctx_ptr, replace_auto_space_range, st.context_range)
				if entry.closed {
					destroy_context_result(&space_ctx, st.allocator)
					return
				}
				if ur.status == .Ok {
					replaced_auto_space = true
					mstat = .Applied
					set_entry_mark(entry, client, .Active)
					entry.mark_range_verified = true
					set_entry_marked_offset(entry, ur.marked_loc_offset)
					if u16_n, u_ok := utf16_len_of_utf8(marked_to_draw); u_ok {
						set_entry_last_marked(entry, marked_to_draw, word_selection(&entry.sess, u64(u16_n)))
					}
					correct_own_left_after_undo(st, entry, " ")
					if st.use_context {
						set_entry_context(st, entry, space_ctx, current_time_ns(st))
					} else {
						destroy_context_result(&space_ctx, st.allocator)
					}
				} else if ur.indeterminate {
					destroy_context_result(&space_ctx, st.allocator)
					replaced_auto_space = true
					mstat = .Unknown
					set_entry_mark(entry, client, .Unknown)
				} else {
					destroy_context_result(&space_ctx, st.allocator)
				}
			}
			if !replaced_auto_space {
				mstat = set_client_marked_combined(st, entry, client, marked_to_draw)
			}
			if entry.closed {
				return
			}
			if !had_mark_before && mstat == .Refused {
				// Client definitively refused the initial composition mark (LP2): discard the unbacked
				// composition so internal and visible state agree and selection stays untouched.
				_ = engine.session_abort_mark(&entry.sess)
				invalidate_entry_request(st, entry)
				calm_clear(st, entry)
				clear_entry_mark(entry)
				clear_entry_context(st, entry)
				session_hide_panel(st, entry.id)
				sync_calm_timer(st)
				return
			}
		} else if was_composing && len(out.inserted) == 0 && entry.mark_state != .None && client.set_marked_text != nil {
			cst := clear_marked_text_checked(client, entry.mark_state == .Active && same_mark_client(entry, client))
			if entry.closed {
				return
			}
			if cst == .Applied {
				clear_entry_mark(entry)
			} else if cst == .Unknown {
				set_entry_mark(entry, client, .Unknown)
			}
		}
		// Instant synchronous user-dictionary prediction on Char keys (zero model, zero pause,
		// <= 1 client call while visible, 0 otherwise).
		if !out.pass && move_key == .Char {
			refresh_user_dict_prediction(st, entry, client)
			if entry.closed {
				return
			}
		}
	}
	if entry.sess.comp.mode == .Empty && entry.sess.kana_state.pending_len == 0 && entry.sess.comp.pending_insert == 0 {
		clear_entry_marked_offset(entry)
		calm_clear(st, entry)
	}
	if entry.closed || entry_has_deferred_stop(entry) {
		return
	}
	sync_panel_for_session(st, entry, client, move_key)
	// Step 4: publish or cancel background model ranking request (design 9, 12).
	model_host_after_step(st, entry, out)
	if entry.closed || entry_has_deferred_stop(entry) {
		return
	}
	if use_calm_step {
		if entry.active_ticket != 0 && !entry.sess.english.visible {
			calm_arm_fallback(st, entry)
		} else if will_model_rank && entry.active_ticket == 0 {
			_, _ = calm_apply_nonfinal_to_client(st, entry, client, entry.sess.comp.gen, is_fallback = true)
			if entry.closed {
				return
			}
		}
		calm_sync_entry_pause(st, entry)
	} else if st.spell_host != nil && entry.has_sess && entry.sess.comp.mode == .Edit &&
	          !entry.sess.comp.secure && !entry.sess.comp.escaped && entry.sess.comp.pending_insert == 0 &&
	          entry.sess.typed.count >= engine.ENGLISH_SPLIT_MIN_LEN {
		entry.calm.last_key_ns = current_time_ns(st)
		calm_sync_entry_pause(st, entry)
	} else {
		sync_calm_timer(st)
	}
}

// Update the client's marked text (combining any staged pending commit surface with `marked`).
// Skips calling the client when marked text and selection already equal what the client holds (design 7.2).
// Returns:
// - `outcome`: .Applied / .Refused / .Unknown mark state
// - `accepted`: true iff the client accepted `target_text` (or already held identical text & selection)
// - `called`: true iff `client.set_marked_text` was actually invoked and returned true
@(private = "package")
set_client_marked_combined_ex :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	marked: string,
) -> (outcome: Mark_Outcome, accepted: bool, called: bool) {
	if client == nil || client.set_marked_text == nil || client_aborted(client) {
		return .Unknown, false, false
	}
	rem_surf, _, rem_pending := engine.session_pending_commit(&entry.sess)
	target_text := marked
	owned := false
	is_combined_pending := rem_pending > 0 && same_pending_client(entry, client)
	if is_combined_pending {
		target_text = rem_surf
		if len(marked) > 0 {
			joined, cerr := strings.concatenate({rem_surf, marked}, st.allocator)
			if cerr != .None {
				return .Unknown, false, false
			}
			target_text = joined
			owned = true
		}
	}
	defer if owned {
		delete(target_text, st.allocator)
	}
	if len(target_text) == 0 {
		return .Applied, true, false
	}
	m_u16, m_ok := utf16_len_of_utf8(target_text)
	if !m_ok {
		return .Applied, true, false
	}
	sel := UTF16_Range{location = u64(m_u16), length = 0} if is_combined_pending else word_selection(&entry.sess, u64(m_u16))

	// Point 7: do not call the client when marked text and selection equal what it already has.
	if entry.mark_state == .Active &&
	   same_mark_client(entry, client) &&
	   entry.has_last_marked &&
	   sel == entry.last_marked_sel &&
	   target_text == strings.to_string(entry.last_marked_text) {
		return .Applied, true, false
	}

	mstat, direct_ok := set_marked_text_checked_ex(client, target_text, sel, NOT_FOUND_RANGE)
	if !entry.closed {
		switch mstat {
		case .Applied:
			set_entry_mark(entry, client, .Active)
			if direct_ok {
				set_entry_last_marked(entry, target_text, sel)
			} else {
				clear_entry_last_marked(entry)
			}
		case .Refused:
			clear_entry_mark(entry)
		case .Unknown:
			set_entry_mark(entry, client, .Unknown)
		}
	}
	return mstat, direct_ok, direct_ok
}

@(private = "package")
set_client_marked_combined :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	marked: string,
) -> Mark_Outcome {
	outcome, _, _ := set_client_marked_combined_ex(st, entry, client, marked)
	return outcome
}

@(private = "package")
clear_entry_marked_offset :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	entry.marked_loc_offset = 0
	entry.has_marked_offset = false
}

@(private = "package")
set_entry_marked_offset :: proc(entry: ^Session_Entry, offset: i64) {
	if entry == nil {
		return
	}
	if offset == 0 {
		clear_entry_marked_offset(entry)
		return
	}
	entry.marked_loc_offset = offset
	entry.has_marked_offset = true
}

@(private = "package")
clear_entry_last_marked :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	strings.builder_reset(&entry.last_marked_text)
	entry.last_marked_sel = NOT_FOUND_RANGE
	entry.last_marked_len_u16 = 0
	entry.predict_expected_marked = NOT_FOUND_RANGE
	entry.predict_expected_sel = NOT_FOUND_RANGE
	entry.has_last_marked = false
}

@(private = "package")
set_entry_last_marked :: proc(entry: ^Session_Entry, text_utf8: string, sel: UTF16_Range) {
	if entry == nil {
		return
	}
	strings.builder_reset(&entry.last_marked_text)
	if len(text_utf8) > 0 {
		n := strings.write_string(&entry.last_marked_text, text_utf8)
		if n != len(text_utf8) {
			clear_entry_last_marked(entry)
			return
		}
	}
	u16_len, u_ok := utf16_len_of_utf8(text_utf8)
	entry.last_marked_len_u16 = u64(u16_len) if u_ok else 0
	entry.last_marked_sel = sel
	entry.has_last_marked = true
}

@(private = "package")
set_entry_mark :: proc(entry: ^Session_Entry, client: ^Client, state: Mark_State) {
	if entry == nil {
		return
	}
	if state == .None || client == nil {
		entry.mark_state = .None
		entry.mark_range_verified = false
		entry.mark_client_data = nil
		entry.mark_client_set_marked_fn = nil
		clear_entry_marked_offset(entry)
		clear_entry_last_marked(entry)
		return
	}
	if !same_mark_client(entry, client) {
		entry.mark_range_verified = false
		clear_entry_marked_offset(entry)
		clear_entry_last_marked(entry)
	} else if state != .Active {
		clear_entry_last_marked(entry)
	}
	entry.mark_state = state
	entry.mark_client_data = client.data
	entry.mark_client_set_marked_fn = client.set_marked_text
}

@(private = "package")
clear_entry_mark :: proc(entry: ^Session_Entry) {
	set_entry_mark(entry, nil, .None)
}

@(private = "package")
same_mark_client :: proc(entry: ^Session_Entry, client: ^Client) -> bool {
	if entry == nil || client == nil || client.set_marked_text == nil {
		return false
	}
	return entry.mark_client_data == client.data &&
		entry.mark_client_set_marked_fn == client.set_marked_text
}

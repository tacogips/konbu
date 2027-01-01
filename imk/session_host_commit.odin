// Stages and confirms client insertions and reconciles interrupted commits. It also records and
// applies the one-shot undo for a confirmed insertion.
package imk

import "core:strings"
import "konbu:engine"

@(private = "package")
session_commit_inner :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) {
	if entry == nil || entry.closed || !entry.has_sess {
		if entry != nil {
			fix_end_session(st, entry)
			session_hide_panel(st, entry.id)
		}
		return
	}
	fix_end_session(st, entry)
	dismiss_entry_prediction(st, entry, hide_panel = true)
	if enter_secure_if_needed_entry(st, entry, client) || entry.closed {
		return
	}
	if entry.undo_indeterminate {
		rstat := reconcile_entry_undo(st, entry, client, for_commit = true)
		if entry.closed {
			return
		}
		if rstat == .Still_Unknown {
			// Cannot prove mark state at focus loss/commit: drop indeterminate undo without a
			// destructive clear or speculative duplicate insertion.
			engine.own_choice_drop_held(&entry.sess)
			clear_entry_indeterminate_undo(st, entry)
			_, _ = engine.session_undo_done(&entry.sess, false)
			clear_entry_undo(entry)
			session_hide_panel(st, entry.id)
			clear_entry_privacy(st, entry)
			engine.session_scrub_buffers(&entry.sess)
			sync_privacy_timer_after_clear(st)
			return
		}
	}
	check_unmarked := entry.mark_state == .Unknown ||
		(entry.mark_state == .Active && entry.mark_range_verified && same_mark_client(entry, client))
	if check_unmarked && entry.sess.comp.pending_insert == 0 &&
		(entry.sess.comp.mode != .Empty || entry.sess.kana_state.pending_len > 0) {
		if client != nil && client.marked_range != nil && !client_aborted(client) {
			mr, mr_ok := client_marked_range(client)
			if entry.closed {
				return
			}
			if mr_ok && (!range_valid(mr) || mr.length == 0) {
				// Client either never acquired an initial mark (.Unknown), or reported the exact
				// markedRange during this composition and has now unmarked (e.g. click outside):
				// discard internal composition cleanly without inserting a duplicate at the new cursor.
				// Clients that never report markedRange properly keep `mark_range_verified == false`
				// and fall through to commit normally so typed text is never lost.
				dismiss_entry_prediction(st, entry, hide_panel = true)
				_ = engine.session_abort_mark(&entry.sess)
				invalidate_entry_request(st, entry)
				calm_clear(st, entry)
				clear_entry_mark(entry)
				session_hide_panel(st, entry.id)
				clear_entry_privacy(st, entry)
				engine.session_scrub_buffers(&entry.sess)
				sync_calm_timer(st)
				sync_privacy_timer_after_clear(st)
				return
			}
			if mr_ok && range_valid(mr) && mr.length > 0 {
				set_entry_mark(entry, client, .Active)
			}
		}
	}
	if entry.sess.comp.pending_insert > 0 {
		_ = flush_pending_commit(st, entry, client, true)
		if entry.closed {
			return
		}
		if entry.sess.comp.pending_insert > 0 {
			// Retry failed again on the same client: keep pending commit and active composition intact.
			session_hide_panel(st, entry.id)
			clear_entry_privacy(st, entry)
			sync_privacy_timer_after_clear(st)
			return
		}
	}
	was_composing := entry.sess.comp.mode != .Empty || entry.sess.kana_state.pending_len > 0
	out, err := engine.session_key(&entry.sess, engine.Key{kind = .Commit})
	if err == .None {
		entry.path_ok_failures += u64(out.path_ok_failures)
		st.total_path_ok_failures += u64(out.path_ok_failures)
		apply_step_to_client(st, entry, client, out, was_composing)
	}
	if entry.closed {
		return
	}
	if entry.sess.comp.mode == .Empty && entry.sess.kana_state.pending_len == 0 && entry.sess.comp.pending_insert == 0 {
		clear_entry_mark(entry)
	}
	session_hide_panel(st, entry.id)
	invalidate_entry_request(st, entry)
	calm_clear(st, entry)
	clear_entry_privacy(st, entry)
	engine.session_scrub_buffers(&entry.sess)
	sync_calm_timer(st)
	sync_privacy_timer_after_clear(st)
}

// Deliver `entry.sess`'s staged pending commit to `client` and report the outcome to `core/compose`.
// On retry (`is_retry = true`), refuses to write into a different client and resolves as .Unknown.
@(private = "package")
flush_pending_commit :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	is_retry: bool,
) -> Insert_Status {
	if entry == nil || entry.closed || !entry.has_sess {
		return .Confirmed
	}
	surf, _, pending_kana := engine.session_pending_commit(&entry.sess)
	if pending_kana == 0 {
		clear_pending_client(entry)
		return .Confirmed
	}
	if is_retry && !same_pending_client(entry, client) {
		_ = engine.session_commit_done(&entry.sess, .Unknown)
		engine.session_reset(&entry.sess)
		clear_pending_client(entry)
		calm_clear(st, entry)
		clear_entry_mark(entry)
		clear_entry_context(st, entry)
		session_hide_panel(st, entry.id)
		sync_entry_undo(st, entry)
		engine.session_scrub_buffers(&entry.sess)
		sync_calm_timer(st)
		sync_privacy_timer_after_clear(st)
		return .Unknown
	}
	if client == nil || client.insert_text == nil || client_aborted(client) {
		if is_retry {
			_ = engine.session_commit_done(&entry.sess, .Unknown)
			clear_pending_client(entry)
			clear_entry_marked_offset(entry)
			clear_entry_last_marked(entry)
			sync_entry_undo(st, entry)
			return .Unknown
		}
		_ = engine.session_commit_done(&entry.sess, .Failed)
		set_pending_client(entry, client)
		sync_entry_undo(st, entry)
		return .Failed
	}

	surf_copy, cerr := strings.clone(surf, st.allocator)
	if cerr != .None {
		_ = engine.session_commit_done(&entry.sess, .Failed)
		set_pending_client(entry, client)
		sync_entry_undo(st, entry)
		return .Failed
	}
	defer delete(surf_copy, st.allocator)

	was_auto_space := entry.sess.pending_commit_auto_space
	committed_range := NOT_FOUND_RANGE
	status := insert_text_checked(client, surf_copy, st.allocator, &committed_range)
	if entry.closed {
		return .Unknown
	}
	switch status {
	case .Confirmed:
		_ = engine.session_commit_done(&entry.sess, .Confirmed)
		clear_pending_client(entry)
		// Confirmed insertText: always clears the client's marked range before any new mark is set (LP2).
		clear_entry_mark(entry)
		now := current_time_ns(st)
		// Always record konbu's confirmed commit in own_left: clients that claim document access
		// (yielding a valid committed_range) can still fail every stringFromRange read; whenever
		// a client provides readable document context (or is truly empty at the cursor),
		// read_or_fallback_context discards own_left and real document context wins.
		append_entry_own_left(st, entry, client, surf_copy, now)
		if was_auto_space && !entry.sess.comp.secure {
			entry.auto_space_available = true
			entry.auto_space_commit_ns = now
			entry.auto_space_privacy_gen = next_privacy_token(st)
			entry.auto_space_client_data = client.data
			entry.auto_space_client_insert_fn = client.insert_text
			if range_valid(committed_range) && committed_range.length >= 1 {
				entry.auto_space_range = UTF16_Range{
					location = committed_range.location + committed_range.length - 1,
					length   = 1,
				}
				entry.has_auto_space_range = true
			} else {
				entry.auto_space_range = NOT_FOUND_RANGE
				entry.has_auto_space_range = false
			}
			schedule_privacy_timer(st, entry.id, entry.auto_space_privacy_gen)
		} else {
			clear_entry_auto_space(entry)
		}
	case .Failed:
		_ = engine.session_commit_done(&entry.sess, .Failed)
		set_pending_client(entry, client)
		clear_entry_auto_space(entry)
	case .Unknown:
		_ = engine.session_commit_done(&entry.sess, .Unknown)
		clear_pending_client(entry)
		clear_entry_marked_offset(entry)
		clear_entry_last_marked(entry)
		clear_entry_own_left(st, entry)
		clear_entry_auto_space(entry)
	}
	sync_entry_undo(st, entry, status == .Confirmed, committed_range)
	if status == .Confirmed && engine.own_choice_take_commit_queued(&entry.sess) {
		choice_arm(st)
	}
	return status
}

@(private = "package")
handle_session_undo :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) -> bool {
	clear_entry_auto_space(entry)
	if !entry.undo_available || entry.sess.comp.undo == 0 {
		return false
	}
	if !entry.has_undo_range || !range_valid(entry.undo_commit_range) {
		clear_entry_undo(entry)
		sync_privacy_timer_after_clear(st)
		return false
	}
	expected_range := entry.undo_commit_range
	saved_surf, saved_read, beff := engine.session_undo_begin(&entry.sess)
	if beff.pass || !beff.accepted || len(saved_surf) == 0 || len(saved_read) == 0 {
		clear_entry_undo(entry)
		return false
	}

	surf_copy, serr := strings.clone(saved_surf, st.allocator)
	if serr != .None {
		_, _ = engine.session_undo_done(&entry.sess, false)
		clear_entry_undo(entry)
		return true
	}
	defer delete(surf_copy, st.allocator)

	read_copy, rerr := strings.clone(saved_read, st.allocator)
	if rerr != .None {
		_, _ = engine.session_undo_done(&entry.sess, false)
		clear_entry_undo(entry)
		return true
	}
	defer delete(read_copy, st.allocator)

	undo_ctx: Context_Result
	undo_ctx_ptr: ^Context_Result = &undo_ctx if st.use_context else nil
	ur := undo_commit(client, surf_copy, read_copy, st.allocator, undo_ctx_ptr, expected_range, st.context_range)
	if entry.closed {
		destroy_context_result(&undo_ctx, st.allocator)
		return false
	}
	if ur.status != .Ok {
		if ur.indeterminate {
			// Retain indeterminate undo state (comp.undoing remains true, last_commit_* preserved)
			// for reconciliation before the next edit, Return, or focus loss (LP1).
			clear_entry_indeterminate_undo(st, entry)
			entry.undo_indeterminate = true
			entry.undo_target_range = ur.target_range
			entry.undo_expected_marked = ur.expected_marked
			entry.undo_len_before = ur.len_before
			entry.undo_has_len_before = ur.has_len_before
			entry.undo_pending_ctx = undo_ctx
			if client != nil {
				entry.undo_client_data = client.data
				entry.undo_client_set_marked_fn = client.set_marked_text
			}
			entry.undo_available = false
			entry.undo_commit_ns = 0
			entry.undo_privacy_gen = 0
			entry.undo_commit_range = NOT_FOUND_RANGE
			entry.has_undo_range = false
			sync_privacy_timer_after_clear(st)
			return true
		}
		destroy_context_result(&undo_ctx, st.allocator)
		_, _ = engine.session_undo_done(&entry.sess, false)
		clear_entry_undo(entry)
		sync_privacy_timer_after_clear(st)
		// Clean pre-mutation rejection (e.g. cursor moved away from committed range) passes through.
		return ur.status == .Ignored_Replacement_Range || ur.status == .Post_Read_Failed || ur.status == .Set_Marked_Failed
	}

	out, uerr := engine.session_undo_done(&entry.sess, true)
	clear_entry_undo(entry)
	if uerr != .None {
		destroy_context_result(&undo_ctx, st.allocator)
		engine.session_scrub_buffers(&entry.sess)
		sync_calm_timer(st)
		sync_privacy_timer_after_clear(st)
		return true
	}
	set_entry_mark(entry, client, .Active)
	entry.mark_range_verified = true
	clear_entry_last_marked(entry)
	set_entry_marked_offset(entry, ur.marked_loc_offset)
	correct_own_left_after_undo(st, entry, surf_copy)
	if st.use_context {
		set_entry_context(st, entry, undo_ctx, current_time_ns(st))
		entry.context_read_calls += 1
	} else {
		destroy_context_result(&undo_ctx, st.allocator)
		clear_entry_context(st, entry)
	}
	entry.path_ok_failures += u64(out.path_ok_failures)
	st.total_path_ok_failures += u64(out.path_ok_failures)
	calm_cancel_timers(entry)
	// Update marked text if live mode converted the restored reading into a different surface.
	// Sync calm state to converted text only if the client accepted it; otherwise keep raw reading.
	if len(out.marked) > 0 && out.marked != read_copy {
		if client != nil && client.set_marked_text != nil && !client_aborted(client) {
			mstat, accepted, _ := set_client_marked_combined_ex(st, entry, client, out.marked)
			if entry.closed {
				return false
			}
			if accepted && mstat != .Refused {
				_ = calm_sync_from_real(st, entry)
			} else {
				_ = calm_init_raw_from_session(st, entry)
			}
		} else {
			_ = calm_init_raw_from_session(st, entry)
		}
	} else {
		_ = calm_sync_from_real(st, entry)
	}
	model_host_after_step(st, entry, out)
	if !entry.closed {
		if entry_in_calm_live_edit(entry) && entry.active_ticket != 0 {
			entry.calm.last_key_ns = current_time_ns(st)
			calm_arm_fallback(st, entry)
			calm_sync_entry_pause(st, entry)
		} else {
			sync_calm_timer(st)
		}
	}
	engine.session_scrub_buffers(&entry.sess)
	return true
}

// Reconcile an earlier indeterminate undo on `entry` before the next key, Return, or focus loss (LP1).
@(private = "package")
reconcile_entry_undo :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	for_commit: bool,
) -> Undo_Reconcile_Status {
	if entry == nil || entry.closed || !entry.undo_indeterminate {
		return .Confirmed_Closed
	}
	if !entry.has_sess || client == nil || !same_undo_client(entry, client) {
		clear_entry_indeterminate_undo(st, entry)
		if entry.has_sess {
			_, _ = engine.session_undo_done(&entry.sess, false)
		}
		clear_entry_undo(entry)
		return .Confirmed_Closed
	}

	saved_surf := strings.to_string(entry.sess.last_commit_surface)
	saved_read := strings.to_string(entry.sess.last_commit_reading)
	if len(saved_surf) == 0 || len(saved_read) == 0 {
		clear_entry_indeterminate_undo(st, entry)
		_, _ = engine.session_undo_done(&entry.sess, false)
		clear_entry_undo(entry)
		return .Confirmed_Closed
	}

	surf_copy, serr := strings.clone(saved_surf, st.allocator)
	if serr != .None {
		return .Still_Unknown
	}
	defer delete(surf_copy, st.allocator)

	read_copy, rerr := strings.clone(saved_read, st.allocator)
	if rerr != .None {
		return .Still_Unknown
	}
	defer delete(read_copy, st.allocator)

	rec_offset: i64 = 0
	rstat, mr_verified := reconcile_indeterminate_undo(
		client,
		surf_copy,
		read_copy,
		entry.undo_target_range,
		entry.undo_expected_marked,
		st.allocator,
		entry.undo_len_before if entry.undo_has_len_before else NOT_FOUND,
		&rec_offset,
	)
	if entry.closed {
		return .Still_Unknown
	}

	switch rstat {
	case .Confirmed_Restored:
		captured_ctx := entry.undo_pending_ctx
		entry.undo_pending_ctx = Context_Result{}
		clear_entry_indeterminate_undo(st, entry)
		out, uerr := engine.session_undo_done(&entry.sess, true)
		clear_entry_undo(entry)
		if uerr != .None {
			destroy_context_result(&captured_ctx, st.allocator)
			engine.session_scrub_buffers(&entry.sess)
			sync_privacy_timer_after_clear(st)
			return .Confirmed_Closed
		}
		set_entry_mark(entry, client, .Active)
		entry.mark_range_verified = mr_verified
		clear_entry_last_marked(entry)
		set_entry_marked_offset(entry, rec_offset)
		correct_own_left_after_undo(st, entry, surf_copy)
		if st.use_context {
			set_entry_context(st, entry, captured_ctx, current_time_ns(st))
			entry.context_read_calls += 1
		} else {
			destroy_context_result(&captured_ctx, st.allocator)
			clear_entry_context(st, entry)
		}
		entry.path_ok_failures += u64(out.path_ok_failures)
		st.total_path_ok_failures += u64(out.path_ok_failures)
		calm_cancel_timers(entry)
		if !for_commit && len(out.marked) > 0 && out.marked != read_copy {
			mstat, accepted, _ := set_client_marked_combined_ex(st, entry, client, out.marked)
			if entry.closed {
				return .Confirmed_Restored
			}
			if accepted && mstat != .Refused {
				_ = calm_sync_from_real(st, entry)
			} else {
				_ = calm_init_raw_from_session(st, entry)
			}
		} else {
			_ = calm_sync_from_real(st, entry)
		}
		if !entry.closed {
			sync_calm_timer(st)
		}
		return .Confirmed_Restored
	case .Confirmed_Closed:
		clear_entry_indeterminate_undo(st, entry)
		_, _ = engine.session_undo_done(&entry.sess, false)
		clear_entry_undo(entry)
		clear_entry_mark(entry)
		engine.session_scrub_buffers(&entry.sess)
		sync_privacy_timer_after_clear(st)
		return .Confirmed_Closed
	case .Still_Unknown:
		return .Still_Unknown
	}
	return .Still_Unknown
}

@(private = "file")
sync_entry_undo :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	newly_confirmed := false,
	commit_range := NOT_FOUND_RANGE,
) {
	if entry == nil || entry.closed || !entry.has_sess {
		return
	}
	if entry.undo_indeterminate {
		return
	}
	if entry.sess.comp.undo > 0 && entry.sess.comp.pending_insert == 0 {
		if newly_confirmed {
			entry.undo_commit_range = commit_range
			entry.has_undo_range = range_valid(commit_range)
			set_entry_undo_window(st, entry, current_time_ns(st))
		} else if !entry.undo_available {
			set_entry_undo_window(st, entry, current_time_ns(st))
		}
	} else if entry.undo_available || entry.undo_privacy_gen != 0 || entry.has_undo_range {
		clear_entry_undo(entry)
		sync_privacy_timer_after_clear(st)
	}
}

@(private = "package")
same_pending_client :: proc(entry: ^Session_Entry, client: ^Client) -> bool {
	if entry == nil || client == nil || client.insert_text == nil {
		return false
	}
	return entry.pending_client_data == client.data &&
		entry.pending_client_insert_fn == client.insert_text
}

@(private = "file")
set_pending_client :: proc(entry: ^Session_Entry, client: ^Client) {
	if entry == nil {
		return
	}
	if client != nil {
		entry.pending_client_data = client.data
		entry.pending_client_insert_fn = client.insert_text
	} else {
		entry.pending_client_data = nil
		entry.pending_client_insert_fn = nil
	}
}

@(private = "package")
clear_pending_client :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	entry.pending_client_data = nil
	entry.pending_client_insert_fn = nil
}

@(private = "package")
clear_entry_undo :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	entry.undo_available = false
	entry.undo_commit_ns = 0
	entry.undo_privacy_gen = 0
	entry.undo_commit_range = NOT_FOUND_RANGE
	entry.has_undo_range = false
	if entry.has_sess && !entry.undo_indeterminate {
		_ = engine.own_choice_flush_held(&entry.sess)
		entry.sess.comp.undo = 0
		entry.sess.comp.undoing = false
		strings.builder_reset(&entry.sess.last_commit_reading)
		strings.builder_reset(&entry.sess.last_commit_surface)
		entry.sess.last_commit_keys = {}
		strings.builder_reset(&entry.sess.out_inserted)
		strings.builder_reset(&entry.sess.out_inserted_read)
	}
}

@(private = "package")
clear_entry_indeterminate_undo :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	destroy_context_result(&entry.undo_pending_ctx, st.allocator)
	entry.undo_indeterminate = false
	entry.undo_target_range = NOT_FOUND_RANGE
	entry.undo_expected_marked = NOT_FOUND_RANGE
	entry.undo_len_before = NOT_FOUND
	entry.undo_has_len_before = false
	entry.undo_client_data = nil
	entry.undo_client_set_marked_fn = nil
}

@(private = "file")
same_undo_client :: proc(entry: ^Session_Entry, client: ^Client) -> bool {
	if entry == nil || client == nil || client.set_marked_text == nil {
		return false
	}
	return entry.undo_client_data == client.data &&
		entry.undo_client_set_marked_fn == client.set_marked_text
}

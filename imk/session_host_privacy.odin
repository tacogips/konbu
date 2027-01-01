// Expires retained text and undo state, and switches sessions to secure input when the system
// requires it.
package imk

import "konbu:engine"

// Privacy timeout: undo state, cached context, and English baseline diffs expire after 60 s (design 13).
PRIVACY_EXPIRE_NS :: i64(60) * 1_000_000_000

// Check macOS secure input before any key, menu, mode change, or activation (design 13, LL4).
// When secure input is active, commits any clean open composition once, never writes an unconfirmed
// pending commit to the client, hides the panel, scrubs all engine buffers and privacy state, and
// returns true so the caller does not mark or read context.
enter_secure_if_needed :: proc(st: ^Session_Table, id: Session_ID, client: ^Client) -> bool {
	entry, ok := session_table_lookup(st, id)
	if !ok {
		secure_now := st != nil && st.is_secure_input != nil && st.is_secure_input()
		if secure_now {
			clear_english_base_cache(st)
			session_hide_panel(st, id)
			sync_privacy_timer_after_clear(st)
		}
		return secure_now
	}
	if entry.in_flight > 0 || entry.activating || entry.deferred.len > 0 {
		// Never reentrantly call client or mutate entry.sess while an outer callback is in flight (LP6).
		secure_now := st != nil && st.is_secure_input != nil && st.is_secure_input()
		if secure_now {
			drop_queued_keys_for_secure(st, entry)
			work_now, _ := entry_decide_event(st, entry, client, Deferred_Event{kind = .Secure_Check})
			if work_now {
				gc_buf: Client
				gc := guarded_client(entry, client, &gc_buf)
				defer finish_entry_callback(st, entry, gc)
				return enter_secure_if_needed_entry(st, entry, gc)
			}
		} else {
			resume_deferred_drain(st, entry, client)
		}
		return secure_now
	}
	work_now, _ := entry_decide_event(st, entry, client, Deferred_Event{kind = .Secure_Check})
	if !work_now {
		return false
	}
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	return enter_secure_if_needed_entry(st, entry, gc)
}

// Internal secure-input helper for callers that already hold `in_flight` and a guarded client.
@(private = "package")
enter_secure_if_needed_entry :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) -> bool {
	secure_now := st != nil && st.is_secure_input != nil && st.is_secure_input()
	if secure_now {
		clear_english_base_cache(st)
		spell_host_clear_cache(st)
		if entry != nil && !entry.closed {
			drop_queued_keys_for_secure(st, entry)
			fix_end_session(st, entry)
			dismiss_entry_prediction(st, entry, hide_panel = true)
			invalidate_entry_request(st, entry)
			calm_clear(st, entry)
		}
		if entry != nil && !entry.closed && entry.has_sess {
			engine.own_choice_drop_all(&entry.sess)
			engine.session_set_choice_store(&entry.sess, nil)
			if entry.undo_indeterminate {
				clear_entry_indeterminate_undo(st, entry)
				_, _ = engine.session_undo_done(&entry.sess, false)
			}
			had_pending := entry.sess.comp.pending_insert > 0
			was_comp := entry.sess.comp.mode != .Empty || entry.sess.kana_state.pending_len > 0
			had_mark := entry.mark_state != .None
			mark_known := entry.mark_state == .Active && same_mark_client(entry, client)
			if !entry.sess.comp.secure || was_comp || had_pending {
				out, err := engine.session_set_secure(&entry.sess, true)
				if err == .None {
					entry.path_ok_failures += u64(out.path_ok_failures)
					st.total_path_ok_failures += u64(out.path_ok_failures)
					if client != nil && !had_pending && !client_aborted(client) {
						if len(out.inserted) > 0 && client.insert_text != nil {
							client_cache_invalidate_ranges(client)
							_ = client.insert_text(client.data, out.inserted, NOT_FOUND_RANGE)
						} else if was_comp && had_mark && client.set_marked_text != nil {
							_ = clear_marked_text_checked(client, mark_known)
						}
					}
				}
			}
			if entry.closed {
				return true
			}
			clear_entry_mark(entry)
			clear_pending_client(entry)
			engine.session_scrub_buffers(&entry.sess)
		}
		if entry != nil {
			session_hide_panel(st, entry.id)
			if !entry.closed {
				clear_entry_privacy(st, entry)
			}
		}
		sync_calm_timer(st)
		sync_privacy_timer_after_clear(st)
		return true
	}
	if entry != nil && !entry.closed && entry.has_sess && entry.sess.comp.secure {
		_, _ = engine.session_set_secure(&entry.sess, false)
		engine.session_set_choice_store(&entry.sess, &st.choice_store if st.choice_store.enabled else nil)
	}
	return false
}

// Fire one generation-tagged privacy timer for session `id` (LL5).
// A stale timer carrying an older `gen` never clears a newer commit or newer context.
session_privacy_timer_fire :: proc(st: ^Session_Table, id: Session_ID, gen: u64) -> bool {
	if st == nil || !st.initialized || gen == 0 {
		return false
	}
	now := current_time_ns(st)
	expire_ns := effective_privacy_expire_ns(st)
	cleared := fire_english_base_privacy_gen(st, gen, now, expire_ns)
	if id == 0 {
		return cleared
	}
	entry, ok := session_table_lookup(st, id)
	if !ok {
		return cleared
	}
	if entry.undo_available && entry.undo_privacy_gen == gen && now - entry.undo_commit_ns >= expire_ns {
		clear_entry_undo(entry)
		cleared = true
	}
	if entry.has_context && entry.ctx_privacy_gen == gen && now - entry.context_read_ns >= expire_ns {
		clear_entry_context(st, entry)
		cleared = true
	}
	if len(entry.own_left) > 0 && entry.own_left_privacy_gen == gen && now - entry.own_left_ns >= expire_ns {
		clear_entry_own_left(st, entry)
		cleared = true
	}
	if entry.auto_space_available && entry.auto_space_privacy_gen == gen && now - entry.auto_space_commit_ns >= expire_ns {
		clear_entry_auto_space(entry)
		cleared = true
	}
	return cleared
}

// Sweep all sessions for expired undo/context privacy state and return the shortest remaining delay (LL5).
session_expire_all_privacy :: proc(st: ^Session_Table) -> (next_delay_ns: i64, has_pending: bool) {
	if st == nil || !st.initialized {
		return 0, false
	}
	now := current_time_ns(st)
	expire_ns := effective_privacy_expire_ns(st)
	min_rem, found_pending, _ := expire_english_base_cache(st, now, expire_ns)
	for _, entry in st.entries {
		expire_privacy_if_needed(st, entry)
		if entry.undo_available {
			rem := expire_ns - (now - entry.undo_commit_ns)
			if rem < 0 do rem = 0
			if !found_pending || rem < min_rem {
				min_rem = rem
				found_pending = true
			}
		}
		if entry.has_context {
			rem := expire_ns - (now - entry.context_read_ns)
			if rem < 0 do rem = 0
			if !found_pending || rem < min_rem {
				min_rem = rem
				found_pending = true
			}
		}
		if len(entry.own_left) > 0 {
			rem := expire_ns - (now - entry.own_left_ns)
			if rem < 0 do rem = 0
			if !found_pending || rem < min_rem {
				min_rem = rem
				found_pending = true
			}
		}
		if entry.auto_space_available {
			rem := expire_ns - (now - entry.auto_space_commit_ns)
			if rem < 0 do rem = 0
			if !found_pending || rem < min_rem {
				min_rem = rem
				found_pending = true
			}
		}
	}
	if choice_host_waits(st) {
		rem := st.choice_due_ns - now
		if rem < 0 do rem = 0
		if !found_pending || rem < min_rem {
			min_rem = rem
			found_pending = true
		}
	}
	return min_rem, found_pending
}

@(private = "package")
expire_privacy_if_needed :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	now := current_time_ns(st)
	expire_ns := effective_privacy_expire_ns(st)
	if entry.undo_available && now - entry.undo_commit_ns >= expire_ns {
		clear_entry_undo(entry)
	}
	// Context expires after 60 s even if a composition stays open (design 13, LL5).
	if entry.has_context && now - entry.context_read_ns >= expire_ns {
		clear_entry_context(st, entry)
	}
	if len(entry.own_left) > 0 && now - entry.own_left_ns >= expire_ns {
		clear_entry_own_left(st, entry)
	}
	if entry.auto_space_available && now - entry.auto_space_commit_ns >= expire_ns {
		clear_entry_auto_space(entry)
	}
}

@(private = "package")
schedule_privacy_timer :: proc(st: ^Session_Table, id: Session_ID, gen: u64) {
	if st == nil || !st.initialized {
		return
	}
	next_delay, has_pending := session_expire_all_privacy(st)
	if !has_pending {
		st.last_privacy_delay_ns = 0
		if st.on_schedule_privacy != nil {
			st.on_schedule_privacy(st, id, gen, 0)
		}
		return
	}
	st.last_privacy_delay_ns = next_delay
	if st.on_schedule_privacy != nil {
		st.on_schedule_privacy(st, id, gen, next_delay)
	}
}

@(private = "package")
sync_privacy_timer_after_clear :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized {
		return
	}
	if st.last_privacy_delay_ns == 0 && !has_any_pending_privacy(st) {
		return
	}
	schedule_privacy_timer(st, 0, 0)
}

@(private = "package")
clear_entry_privacy :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	clear_entry_context(st, entry)
	clear_entry_undo(entry)
	clear_entry_own_left(st, entry)
	clear_entry_auto_space(entry)
}

@(private = "package")
set_entry_undo_window :: proc(st: ^Session_Table, entry: ^Session_Entry, now: i64) {
	if entry == nil {
		return
	}
	entry.undo_available = true
	entry.undo_commit_ns = now
	entry.undo_privacy_gen = next_privacy_token(st)
	schedule_privacy_timer(st, entry.id, entry.undo_privacy_gen)
}

@(private = "package")
effective_privacy_expire_ns :: proc(st: ^Session_Table) -> i64 {
	if st != nil && st.privacy_expire_ns > 0 {
		return st.privacy_expire_ns
	}
	return PRIVACY_EXPIRE_NS
}

@(private = "package")
next_privacy_token :: proc(st: ^Session_Table) -> u64 {
	if st == nil {
		return 0
	}
	st.next_privacy_gen += 1
	return st.next_privacy_gen
}

@(private = "file")
has_any_pending_privacy :: proc(st: ^Session_Table) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	if st.english_base_count > 0 {
		return true
	}
	if choice_host_waits(st) {
		return true
	}
	for _, entry in st.entries {
		if entry.undo_available || entry.has_context || len(entry.own_left) > 0 || entry.auto_space_available {
			return true
		}
	}
	return false
}

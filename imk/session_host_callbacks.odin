// Serializes callbacks that reenter a session and drains deferred events in order. It supplies
// guarded client calls while a callback owns the session.
package imk

import kq "konbu:core/keyqueue"

@(private = "package")
begin_entry_callback :: proc(entry: ^Session_Entry, can_compose := false) {
	if entry == nil {
		return
	}
	s := entry_kq_state(entry)
	if kq.begin_callback(&s, can_compose) {
		entry_reset_callback_cache(entry)
		entry_apply_kq_state(entry, s)
	}
}

@(private = "package")
finish_entry_callback :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) {
	if entry == nil {
		return
	}
	s := entry_kq_state(entry)
	if kq.begin_drain(&s) {
		entry_apply_kq_state(entry, s)
		drain_deferred_callbacks(st, entry, client)
	}
	s = entry_kq_state(entry)
	dropped_to_zero := kq.end_callback(&s)
	entry_apply_kq_state(entry, s)
	if dropped_to_zero {
		entry.cb_cache = {}
		entry.cb_cache_client_data = nil
	}
	if dropped_to_zero && entry.closed {
		destroy_session_entry(st, entry)
	}
	if dropped_to_zero && st != nil && st.initialized && st.pending_model_activate {
		st.pending_model_activate = false
		model_host_on_activate(st)
	}
}

@(private = "package")
guarded_client :: proc(entry: ^Session_Entry, client: ^Client, storage: ^Client) -> ^Client {
	if client == nil {
		return nil
	}
	if entry != nil && entry.has_marked_offset && !same_mark_client(entry, client) {
		clear_entry_marked_offset(entry)
	}
	storage^ = client^
	storage.abort_ctx = rawptr(entry)
	storage.should_abort = entry_is_closed
	if entry != nil {
		storage.marked_offset_ctx = rawptr(entry)
		storage.get_marked_offset = entry_marked_offset
		if entry.cb_cache_client_data != client.data {
			entry.cb_cache = Client_Callback_Cache{
				mark_observe_ctx  = rawptr(entry),
				on_observe_marked = entry_observe_marked_range,
			}
			entry.cb_cache_client_data = client.data
		} else {
			entry.cb_cache.mark_observe_ctx = rawptr(entry)
			entry.cb_cache.on_observe_marked = entry_observe_marked_range
		}
		storage.cache = &entry.cb_cache
	}
	return storage
}

@(private = "package")
entry_has_deferred_stop :: proc(entry: ^Session_Entry) -> bool {
	if entry == nil {
		return false
	}
	return deferred_queue_has_stop(&entry.deferred)
}

@(private = "package")
entry_has_open_composition :: proc(entry: ^Session_Entry) -> bool {
	if entry == nil || !entry.has_sess {
		return false
	}
	return entry.sess.comp.mode != .Empty ||
		entry.sess.kana_state.pending_len > 0 ||
		entry.sess.comp.pending_insert > 0
}

@(private = "package")
entry_decide_event :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	ev: Deferred_Event,
) -> (work_now: bool, accepted: bool) {
	s := entry_kq_state(entry)
	res := kq.event_arrive(&s, deferred_event_kq_kind(ev.kind))
	switch res.decision {
	case .Ignore:
		return false, false
	case .Work_Now:
		entry_reset_callback_cache(entry)
		entry_apply_kq_state(entry, s)
		return true, true
	case .Enqueue:
		deferred_queue_store_push(&entry.deferred, ev)
		entry_apply_kq_state(entry, s)
		if res.resume_drain {
			resume_deferred_drain(st, entry, client)
		}
		return false, true
	case .Full:
		entry_apply_kq_state(entry, s)
		if res.resume_drain {
			resume_deferred_drain(st, entry, client)
		}
		return false, false
	}
	return false, false
}

@(private = "file")
drain_deferred_callbacks :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) {
	if st == nil || entry == nil || entry.closed {
		return
	}
	for {
		head_kind, has_head := deferred_queue_peek_kind(&entry.deferred)
		s := entry_kq_state(entry)
		pop_act := kq.pop(&s, head_kind if has_head else .Commit)
		entry_apply_kq_state(entry, s)
		switch pop_act {
		case .Empty:
			return
		case .Limit_Hit:
			entry.key_queue_drain_limit_hits += 1
			st.key_queue_drain_limit_hits += 1
			return
		case .Pop:
		}
		ev, ok := deferred_queue_store_pop(&entry.deferred)
		if !ok {
			return
		}
		client_cache_invalidate_ranges(client)
		switch ev.kind {
		case .Secure_Check:
			if enter_secure_if_needed_entry(st, entry, client) {
				drop_queued_keys_for_secure(st, entry)
			}
		case .Commit:
			session_commit_inner(st, entry, client)
		case .Deactivate:
			session_deactivate_inner(st, entry, client)
		case .Activate:
			session_activate_inner(st, entry, client)
		case .Set_Mode:
			apply_input_mode(st, entry, ev.mode, client, notify_client = ev.mode_notify_client)
		case .Toggle_Live:
			session_toggle_live_inner(st, entry, client)
		case .Start_Check:
			if !enter_secure_if_needed_entry(st, entry, client) && !entry.closed && entry.active {
				_ = start_check_inside_callback(st, entry, client)
			}
		case .Key:
			if enter_secure_if_needed_entry(st, entry, client) {
				entry.queued_keys_dropped_secure += 1
				st.queued_keys_dropped_secure += 1
				drop_queued_keys_for_secure(st, entry)
				continue
			}
			if entry.closed {
				return
			}
			if !entry.active || !entry.has_sess {
				entry.queued_keys_drained += 1
				st.queued_keys_drained += 1
				deliver_unconsumed_key(st, entry, client, &ev.raw_key)
				if entry.closed {
					return
				}
				continue
			}
			consumed := session_process_raw_key_inner(st, entry, client, &ev.raw_key)
			entry.queued_keys_drained += 1
			st.queued_keys_drained += 1
			if entry.closed {
				return
			}
			if !consumed && !entry.sess.comp.secure {
				deliver_unconsumed_key(st, entry, client, &ev.raw_key)
				if entry.closed {
					return
				}
			}
		}
	}
}

@(private = "package")
resume_deferred_drain :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) {
	if st == nil || entry == nil {
		return
	}
	s := entry_kq_state(entry)
	if !kq.resume(&s) {
		return
	}
	entry_reset_callback_cache(entry)
	entry_apply_kq_state(entry, s)
	c_val: Client
	use_client := client
	if use_client == nil {
		use_client = resolve_session_client(st, entry, &c_val)
	}
	gc_buf: Client
	gc := guarded_client(entry, use_client, &gc_buf)
	drain_deferred_callbacks(st, entry, gc)
	finish_entry_callback(st, entry, gc)
}

@(private = "package")
deliver_unconsumed_key :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client, raw: ^Raw_Key_Event) {
	if entry == nil || entry.closed || (entry.has_sess && entry.sess.comp.secure) {
		return
	}
	if entry_has_open_composition(entry) || entry.undo_indeterminate {
		session_commit_inner(st, entry, client)
		if entry.closed {
			return
		}
	}
	if client != nil && !client_aborted(client) {
		txt_buf: [64]u8
		if txt, is_txt := queued_unconsumed_text(raw, txt_buf[:]); is_txt && len(txt) > 0 && client.insert_text != nil {
			client_cache_invalidate_ranges(client)
			_ = client.insert_text(client.data, txt, NOT_FOUND_RANGE)
			entry.queued_unconsumed_text += 1
			st.queued_unconsumed_text += 1
			clear_entry_passthrough_state(st, entry)
			return
		}
	}
	entry.queued_unconsumed_non_text += 1
	st.queued_unconsumed_non_text += 1
}

@(private = "file")
entry_is_closed :: proc(ctx: rawptr) -> bool {
	entry := (^Session_Entry)(ctx)
	return entry == nil || entry.closed
}

@(private = "file")
entry_marked_offset :: proc(ctx: rawptr) -> i64 {
	entry := (^Session_Entry)(ctx)
	if entry == nil || entry.closed || !entry.has_marked_offset {
		return 0
	}
	return entry.marked_loc_offset
}

@(private = "file")
entry_observe_marked_range :: proc(ctx: rawptr, c: ^Client, mr: UTF16_Range, mr_ok: bool) {
	entry := (^Session_Entry)(ctx)
	if entry == nil || entry.closed || !mr_ok || !range_valid(mr) || mr.length == 0 {
		return
	}
	if entry.mark_state == .Active && same_mark_client(entry, c) &&
	   entry.has_last_marked && entry.last_marked_len_u16 > 0 &&
	   mr.length == entry.last_marked_len_u16 {
		entry.mark_range_verified = true
	}
}

@(private = "package")
entry_kq_state :: proc(entry: ^Session_Entry) -> kq.State {
	return kq.State{
		key_cap        = kq.DEFAULT_KEY_CAP,
		total_cap      = kq.DEFAULT_TOTAL_CAP,
		drain_limit    = kq.DEFAULT_DRAIN_LIMIT,
		len            = u16(entry.deferred.len),
		key_count      = u16(entry.deferred.key_count),
		active         = entry.active,
		pending_active = entry.pending_active,
		activating     = entry.activating,
		closing        = entry.closing,
		closed         = entry.closed,
		call_open      = entry.in_flight > 0,
		can_compose    = entry.in_flight_can_compose,
		draining       = entry.draining,
		drain_ops      = entry.drain_ops,
	}
}

@(private = "package")
entry_apply_kq_state :: proc(entry: ^Session_Entry, s: kq.State) {
	entry.active = s.active
	entry.pending_active = s.pending_active
	entry.activating = s.activating
	entry.closing = s.closing
	entry.closed = s.closed
	entry.in_flight = 1 if s.call_open else 0
	entry.in_flight_can_compose = s.can_compose
	entry.draining = s.draining
	entry.drain_ops = s.drain_ops
}

@(private = "package")
entry_reset_callback_cache :: proc(entry: ^Session_Entry) {
	entry.cb_cache = Client_Callback_Cache{
		mark_observe_ctx  = rawptr(entry),
		on_observe_marked = entry_observe_marked_range,
	}
	entry.cb_cache_client_data = nil
}

@(private = "package")
clear_entry_queue_for_close :: proc(st: ^Session_Table, entry: ^Session_Entry, mark_closed: bool) {
	if entry == nil {
		return
	}
	s := entry_kq_state(entry)
	dropped := kq.clear_for_close(&s, mark_closed)
	deferred_queue_store_clear(&entry.deferred)
	entry_apply_kq_state(entry, s)
	if dropped > 0 {
		entry.queued_keys_dropped_close += u64(dropped)
		if st != nil {
			st.queued_keys_dropped_close += u64(dropped)
		}
	}
}

@(private = "package")
drop_queued_keys_for_secure :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	s := entry_kq_state(entry)
	dropped := kq.drop_keys_secure(&s)
	if dropped > 0 {
		_ = deferred_queue_store_drop_keys(&entry.deferred)
		entry_apply_kq_state(entry, s)
		entry.queued_keys_dropped_secure += u64(dropped)
		if st != nil {
			st.queued_keys_dropped_secure += u64(dropped)
		}
	}
}

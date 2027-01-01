// Dispatches raw events and decoded keys through the session. It handles key-specific
// preparation, candidate digits, and pass-through bookkeeping.
package imk

import "core:unicode/utf8"
import kq "konbu:core/keyqueue"
import "konbu:engine"
import "konbu:panel"
import "konbu:settings"

// Drop fallback own-text left context when an unhandled keyDown passes through to the client
// (e.g. Tab, ForwardDelete, Home, End, function or multi-scalar keys).
@(private = "package")
session_note_passthrough_key :: proc(st: ^Session_Table, id: Session_ID) {
	entry, ok := session_table_lookup(st, id)
	if !ok || entry.in_flight > 0 {
		return
	}
	clear_entry_passthrough_state(st, entry)
}

// Translate and process one `Raw_Key_Event` inside an already-guarded callback (`in_flight >= 1`),
// using the exact session state valid RIGHT NOW.
@(private = "package")
session_process_raw_key_inner :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
	raw: ^Raw_Key_Event,
) -> bool {
	if entry == nil || entry.closed || !entry.active || !entry.has_sess || raw == nil {
		return false
	}
	if enter_secure_if_needed_entry(st, entry, gc) || entry.closed {
		return false
	}
	if raw.is_direct {
		return session_handle_key_inner(st, entry, gc, raw.direct_key, nil, from_event = false, predict_verified = false)
	}

	use_kana := entry.input_mode == .Kana
	us_latin := st.latin_keys == .US
	composing := entry.sess.comp.mode != .Empty || entry.sess.kana_state.pending_len > 0
	if !composing && entry.sess.comp.pending_insert == 0 {
		entry.active_keys = st.keys
		engine.session_set_space_after_english(&entry.sess, st.space_after_english)
	}
	list_open := entry.sess.comp.mode == .Choose
	choose_digits := list_open && !fix_is_open(entry)
	fix_keys := entry.fix_state.sm.phase == .Showing ||
		(entry.fix_state.sm.phase == .Idle && entry.fix_state.notice_open)
	prediction_visible := entry.sess.predict.visible &&
		entry.predict_display != .None && entry.sess.comp.mode == .Edit &&
		!entry.sess.comp.secure && !fix_is_open(entry)

	key, key_ok := translate_raw_key_event(
		raw,
		kana_mode = use_kana,
		choose_digits = choose_digits,
		fix_showing = fix_keys,
		us_latin_keys = us_latin,
		keys = &entry.active_keys,
		composing = composing,
		list_open = list_open,
		prediction_visible = prediction_visible,
	)

	// Verify client selection/markedRange/position on demand ONLY when the key would take a visible prediction.
	predict_verified := false
	if key_ok && key.kind == .Take_Prediction && entry.predict_display != .None {
		valid := predict_verify_client(st, entry, gc)
		if entry.closed {
			return false
		}
		if !valid {
			// Prediction was dismissed (selection/markedRange changed or timeout elapsed):
			// re-translate without prediction_visible so Tab commits open text and passes on.
			key, key_ok = translate_raw_key_event(
				raw,
				kana_mode = use_kana,
				choose_digits = choose_digits,
				fix_showing = fix_keys,
				us_latin_keys = us_latin,
				keys = &entry.active_keys,
				composing = composing,
				list_open = list_open,
				prediction_visible = false,
			)
		} else {
			predict_verified = true
		}
	}

	if !key_ok {
		// Unhandled keyDown events (Tab without visible prediction, Shift+Tab, ForwardDelete,
		// Home, End, JIS mode keys, function or multi-scalar keys) commit any open composition
		// first (exactly as a Command chord does) before passing on so the client never replaces
		// marked text.
		has_open_comp := composing || entry.sess.comp.pending_insert > 0 || entry.undo_indeterminate
		if has_open_comp {
			return session_handle_key_inner(st, entry, gc, engine.Key{kind = .Pass_Mod}, nil, from_event = true, predict_verified = true)
		}
		clear_entry_passthrough_state(st, entry)
		if fix_is_open(entry) {
			fix_end_session(st, entry)
		}
		return false
	}

	fb_key: engine.Key
	fb_ptr: ^engine.Key = nil
	if use_kana && fix_keys {
		if fk, fk_ok := translate_raw_key_event(
			raw,
			kana_mode = use_kana,
			choose_digits = choose_digits,
			fix_showing = false,
			us_latin_keys = us_latin,
			keys = &entry.active_keys,
			composing = composing,
			list_open = list_open,
			prediction_visible = prediction_visible,
		); fk_ok {
			fb_key = fk
			fb_ptr = &fb_key
		}
	}
	return session_handle_key_inner(st, entry, gc, key, fb_ptr, from_event = true, predict_verified = predict_verified)
}

@(private = "package")
session_handle_key_inner :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
	key: engine.Key,
	fix_fallthrough_key: ^engine.Key = nil,
	from_event := false,
	predict_verified := false,
) -> bool {
	id := entry.id
	expire_privacy_if_needed(st, entry)
	if len(entry.own_left) > 0 && !same_own_left_client(entry, gc) {
		clear_entry_own_left(st, entry)
		sync_privacy_timer_after_clear(st)
	}
	if entry.auto_space_available && !same_auto_space_client(entry, gc) {
		clear_entry_auto_space(entry)
		sync_privacy_timer_after_clear(st)
	}

	// Secure input check on every key (design 13, LL4): pass through, read no context, make no request.
	// Never write an already-pending failed commit under secure input.
	if enter_secure_if_needed_entry(st, entry, gc) || entry.closed {
		return false
	}

	key := key

	// Range-correction flow keys (Up/Down/Left/Right/Return/a/z/Escape); other keys end flow and fall through.
	if fix_is_open(entry) {
		fix_handled, fix_consumed := fix_handle_key(st, entry, gc, key)
		if entry.closed {
			return false
		}
		if fix_handled {
			return fix_consumed
		}
		if fix_fallthrough_key != nil {
			key = fix_fallthrough_key^
		}
	}

	// Reconcile any indeterminate post-undo state before processing another key (LP1).
	if entry.undo_indeterminate {
		for_commit := key.kind == .Enter || key.kind == .Commit
		rstat := reconcile_entry_undo(st, entry, gc, for_commit = for_commit)
		if entry.closed {
			return false
		}
		if rstat == .Still_Unknown {
			// Cannot confirm whether an unresolved mark exists: refuse to send a new mark that could
			// overwrite it. Keep indeterminate state so later recovery or focus loss can resolve it.
			return false
		}
	}

	// Reconcile an indeterminate mark state (initial/update mark failed and markedRange was unavailable)
	// before any further edit or Escape so an unacquired mark never overwrites an existing selection (LP2).
	if entry.mark_state == .Unknown && entry.sess.comp.pending_insert == 0 &&
		(entry.sess.comp.mode != .Empty || entry.sess.kana_state.pending_len > 0) &&
		gc != nil && gc.marked_range != nil && !client_aborted(gc) {
		mr, mr_ok := client_marked_range(gc)
		if entry.closed {
			return false
		}
		if mr_ok {
			if range_valid(mr) && mr.length > 0 {
				set_entry_mark(entry, gc, .Active)
			} else {
				dismiss_entry_prediction(st, entry, hide_panel = true)
				_ = engine.session_abort_mark(&entry.sess)
				invalidate_entry_request(st, entry)
				calm_clear(st, entry)
				clear_entry_mark(entry)
				clear_entry_context(st, entry)
				session_hide_panel(st, entry.id)
				sync_calm_timer(st)
				sync_privacy_timer_after_clear(st)
			}
		}
	}

	is_empty := entry.sess.comp.mode == .Empty && entry.sess.kana_state.pending_len == 0
	if is_empty && entry.sess.comp.pending_insert == 0 {
		entry.active_keys = st.keys
		engine.session_set_space_after_english(&entry.sess, st.space_after_english)
	}

	// Down (and Control + N) opens the candidates like Space while the list is closed
	// (when called directly without translate_nsevent and Down is bound to Open_Candidates).
	if !from_event && !is_empty && key.kind == .Down && key.mods == {} && entry.sess.comp.mode != .Choose &&
	   settings.action_has_chord(entry.active_keys[.Open_Candidates], settings.Key_Chord{keycode = settings.VK_DOWN}) {
		key = engine.Key{kind = .Space}
	}

	// Range-correction shortcut (Control + Shift + R) when idle and not in Roman mode (design 10, S10).
	if entry.input_mode != .Roman && is_empty && entry.sess.comp.pending_insert == 0 && is_check_shortcut(key) {
		return start_check_inside_callback(st, entry, gc)
	}

	// One-shot undo (Control + Backspace after a confirmed commit, design 7.3 & 10.4).
	// Never offer undo before insertion confirmation.
	is_undo := entry.input_mode != .Roman && (key.kind == .Undo || (key.kind == .Backspace && .Control in key.mods && !(.Command in key.mods)))
	if is_undo && is_empty {
		if entry.sess.comp.pending_insert > 0 {
			if !same_pending_client(entry, gc) {
				_ = flush_pending_commit(st, entry, gc, true)
			}
			if len(entry.own_left) > 0 {
				clear_entry_own_left(st, entry)
				sync_privacy_timer_after_clear(st)
			}
			return false
		}
		handled := handle_session_undo(st, entry, gc)
		if !handled && !entry.closed && len(entry.own_left) > 0 {
			clear_entry_own_left(st, entry)
			sync_privacy_timer_after_clear(st)
		}
		return handled
	}

	// Retry any unconfirmed staged commit on the same client before advancing or passing through.
	had_pending_for_client := entry.sess.comp.pending_insert > 0 && same_pending_client(entry, gc)
	if entry.sess.comp.pending_insert > 0 {
		_ = flush_pending_commit(st, entry, gc, true)
		if entry.closed {
			return false
		}
		is_empty = entry.sess.comp.mode == .Empty && entry.sess.kana_state.pending_len == 0
	}

	if entry.input_mode == .Roman {
		if entry.sess.comp.pending_insert == 0 &&
			(entry.sess.comp.mode != .Empty || entry.sess.kana_state.pending_len > 0) {
			session_commit_inner(st, entry, gc)
		}
		if !entry.closed && len(entry.own_left) > 0 {
			clear_entry_own_left(st, entry)
			sync_privacy_timer_after_clear(st)
		}
		return false
	}

	// If Return just resolved a pending commit with no active composition, consume Return.
	if had_pending_for_client && is_empty && key.kind == .Enter {
		if entry.sess.comp.pending_insert == 0 {
			clear_entry_marked_offset(entry)
		}
		engine.session_scrub_buffers(&entry.sess)
		return true
	}

	if is_undo {
		if is_empty {
			return false
		}
		// Control + Backspace while composing is not post-commit undo: treat as unused Control key.
		dismiss_entry_prediction(st, entry, hide_panel = true)
		pass_key := engine.Key{kind = .Pass_Mod, mods = key.mods}
		out, err := engine.session_key(&entry.sess, pass_key)
		if err != .None {
			return false
		}
		entry.path_ok_failures += u64(out.path_ok_failures)
		st.total_path_ok_failures += u64(out.path_ok_failures)
		apply_step_to_client(st, entry, gc, out, !is_empty)
		if entry.closed {
			return false
		}
		pass := out.pass
		clear_entry_privacy(st, entry)
		engine.session_scrub_buffers(&entry.sess)
		sync_privacy_timer_after_clear(st)
		return !pass
	}

	// LP2: If this key would clear the active composition to Empty with no commit, clear the client's
	// mark first (reconciling when mark state is Unknown) so a refused clear never leaves a stale
	// mark visible while internal state falsely becomes Empty, and never deletes an existing selection.
	if entry.sess.comp.pending_insert == 0 && key_would_clear_composition(entry, key) && gc != nil {
		if entry.mark_state == .Active || entry.mark_state == .Unknown {
			mark_known := entry.mark_state == .Active && same_mark_client(entry, gc)
			cst := clear_marked_text_checked(gc, mark_known)
			if entry.closed {
				return false
			}
			switch cst {
			case .Applied:
				clear_entry_mark(entry)
			case .Refused:
				// Mark is still visibly active on the client: keep engine composition in sync.
				set_entry_mark(entry, gc, .Active)
				dismiss_entry_prediction(st, entry, hide_panel = true)
				return true
			case .Unknown:
				set_entry_mark(entry, gc, .Unknown)
				dismiss_entry_prediction(st, entry, hide_panel = true)
				return true
			}
		}
	}

	// Capture one-shot automatic space removal target before clearing auto_space_available on this key (B.3).
	saved_auto_space_range := NOT_FOUND_RANGE
	if is_empty && entry.sess.comp.pending_insert == 0 && entry.auto_space_available &&
	   entry.has_auto_space_range && same_auto_space_client(entry, gc) &&
	   entry.input_mode != .Roman && key.kind == .Char &&
	   !(.Command in key.mods) && !(.Control in key.mods) {
		saved_auto_space_range = entry.auto_space_range
	}
	if entry.auto_space_available {
		clear_entry_auto_space(entry)
	}

	// Surrounding text is read once at the start of a composition, never while marked text exists (design 12).
	starts_composition := is_empty && entry.sess.comp.pending_insert == 0 && key.kind == .Char && !(.Command in key.mods) && !(.Control in key.mods)
	if starts_composition && gc != nil {
		if st.use_context {
			ctx := read_or_fallback_context(st, entry, gc)
			if entry.closed {
				destroy_context_result(&ctx, st.allocator)
				return false
			}
			set_entry_context(st, entry, ctx, current_time_ns(st))
			entry.context_read_calls += 1
		} else {
			clear_entry_context(st, entry)
		}
	}

	// Digits 1..9 in Choose map through the panel's visible viewport so paged or scrolled
	// rows always match the digits drawn on screen (including after a drawing failure).
	if entry.sess.comp.mode == .Choose &&
		key.kind == .Char &&
		key.r >= '1' && key.r <= '9' &&
		key.mods == {} &&
		st.panel_initialized &&
		st.panel_owner == id &&
		st.panel_cands_gen == entry.sess.seg_cands_gen &&
		panel.row_count(&st.cand_panel) > 0 {
		digit := int(key.r - '0')
		row_idx, found := panel.digit_row(&st.cand_panel, digit)
		if !found {
			return true
		}
		out, err := engine.session_choose(&entry.sess, row_idx)
		if err != .None {
			return false
		}
		entry.path_ok_failures += u64(out.path_ok_failures)
		st.total_path_ok_failures += u64(out.path_ok_failures)
		apply_step_to_client(st, entry, gc, out, !is_empty, key.kind)
		if entry.closed {
			return false
		}
		pass := out.pass
		if entry.sess.comp.undo == 0 {
			clear_entry_undo(entry)
		}
		engine.session_scrub_buffers(&entry.sess)
		sync_privacy_timer_after_clear(st)
		return !pass
	}

	return apply_composition_key(st, entry, gc, key, is_empty, predict_verified, saved_auto_space_range)
}

@(private = "file")
apply_composition_key :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	gc: ^Client,
	key: engine.Key,
	is_empty, predict_verified: bool,
	saved_auto_space_range: UTF16_Range,
) -> bool {
	if key.kind == .Take_Prediction {
		if entry.predict_display != .None && !predict_verified && !predict_verify_client(st, entry, gc) {
			if entry.closed {
				return false
			}
		} else {
			entry.predict_display = .None
			clear_entry_predict_watch(entry)
			session_hide_inline_predict(st, entry.id)
			if st.panel_mode == .Predict && st.panel_owner == entry.id {
				session_hide_panel(st, entry.id)
			}
		}
	} else if key.kind == .Char && entry.predict_display != .None && entry.sess.predict.visible && entry.sess.comp.mode == .Edit {
		// Keep a visible prediction across `.Char` so fitting continuations stay visible
		// without flicker; `refresh_user_dict_prediction` updates or dismisses right after marked text.
	} else {
		dismiss_entry_prediction(st, entry, hide_panel = true)
	}

	pre_calm := Calm_Pre_Key{
		enabled                 = (key.kind == .Char || key.kind == .Backspace) && entry.sess.comp.mode != .Choose && !(.Command in key.mods) && !(.Control in key.mods),
		key_kind                = key.kind,
		key_latin               = key.latin,
		reading                 = entry.sess.comp.reading,
		pending                 = entry.sess.kana_state.pending_len,
		gen                     = entry.sess.comp.gen,
		shown_english           = entry.calm.shown_english,
		decided_mixed_count     = entry.sess.decided_mixed_count,
		had_trailing_pend_mixed = engine.session_has_trailing_pending_mixed(&entry.sess),
	}
	calm_cancel_timers(entry)
	prev_mode := entry.sess.comp.mode
	prev_cands_gen := entry.sess.seg_cands_gen

	out, err := engine.session_key(&entry.sess, key)
	if err != .None {
		sync_calm_timer(st)
		return false
	}
	// One general rule: every key passed on while a composition is open first commits
	// what is shown, exactly as a Command chord does, then goes to the client.
	if out.pass && !entry.sess.comp.secure && entry.sess.comp.pending_insert == 0 &&
	   (entry.sess.comp.mode != .Empty || entry.sess.kana_state.pending_len > 0) {
		out, err = engine.session_key(&entry.sess, engine.Key{kind = .Pass_Mod})
		if err != .None {
			sync_calm_timer(st)
			return false
		}
	}
	if key.kind == .Take_Prediction && !out.pass {
		st.predict_accepted_count += 1
	}
	// English joined-word splitting on Space, segment navigation, or segment resize in Choose:
	// checks per-composition cache first (0 ms), or waits <= 30 ms off the run loop;
	// never runs on regular typing keys or in secure fields.
	split_marked_buf: [2048]u8
	if !out.pass && entry.sess.comp.mode == .Choose && !entry.sess.comp.secure &&
	   (prev_mode != .Choose || entry.sess.seg_cands_gen != prev_cands_gen) {
		_, preview_changed := spell_host_apply_for_choose(st, entry)
		if preview_changed {
			if mtxt, mok := capture_real_marked(entry, split_marked_buf[:]); mok {
				out.marked = mtxt
			}
		}
	}
	replace_auto_space_range := NOT_FOUND_RANGE
	if range_valid(saved_auto_space_range) {
		is_closing := (!entry.sess.kana_mode || key.jis_kana) && engine.is_closing_punct_rune(key.r)
		if !is_closing && len(out.marked) > 0 {
			first_rune, _ := utf8.decode_rune_in_string(out.marked)
			is_closing = engine.is_closing_punct_rune(first_rune) || first_rune == '，' || first_rune == '．'
		}
		if is_closing {
			replace_auto_space_range = saved_auto_space_range
		}
	}
	entry.path_ok_failures += u64(out.path_ok_failures)
	st.total_path_ok_failures += u64(out.path_ok_failures)

	apply_step_to_client(st, entry, gc, out, !is_empty, key.kind, pre_calm, replace_auto_space_range)
	if entry.closed {
		return false
	}

	pass := out.pass
	cleared_privacy := false
	if pass && len(entry.own_left) > 0 {
		clear_entry_own_left(st, entry)
		cleared_privacy = true
	}
	if entry.sess.comp.mode == .Empty && entry.sess.kana_state.pending_len == 0 {
		if entry.sess.comp.pending_insert == 0 {
			clear_entry_marked_offset(entry)
		}
		if entry.has_context {
			cleared_privacy = true
		}
		clear_entry_context(st, entry)
	}

	// Undo is only offered after confirmed insertion (handled in flush_pending_commit -> sync_entry_undo);
	// ensure undo state stays synchronized and is scrubbed immediately when invalidated.
	if entry.sess.comp.undo > 0 && entry.sess.comp.pending_insert == 0 {
		if !entry.undo_available {
			set_entry_undo_window(st, entry, current_time_ns(st))
		}
	} else if !entry.undo_indeterminate && (entry.undo_available || entry.undo_privacy_gen != 0 || entry.has_undo_range) {
		cleared_privacy = true
		clear_entry_undo(entry)
	}

	engine.session_scrub_buffers(&entry.sess)
	if cleared_privacy {
		sync_privacy_timer_after_clear(st)
	}

	return !pass
}

// Delegate key arrival (work now, enqueue, overflow, close drop, secure wipe, or pass through)
// to `konbu:core/keyqueue` and synchronize the ring buffer and observability counters.
@(private = "package")
begin_or_defer_key :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	raw: ^Raw_Key_Event,
) -> (work_now: bool, handled: bool) {
	secure_now := st != nil && st.is_secure_input != nil && st.is_secure_input()
	has_comp := entry_has_open_composition(entry) || entry.undo_indeterminate || fix_is_open(entry)
	idle_pt := false
	if entry.in_flight > 0 && entry.active && !entry.activating && !entry.in_flight_can_compose &&
	   entry.deferred.len == 0 && !has_comp && !secure_now && !entry.closing && !entry.closed {
		idle_pt = raw_key_is_idle_passthrough(raw, entry.input_mode, st.latin_keys == .US, &entry.active_keys)
	}
	s := entry_kq_state(entry)
	res := kq.key_arrive(&s, secure_now, has_comp, idle_pt)
	if res.drop_keys {
		_ = deferred_queue_store_drop_keys(&entry.deferred)
	}
	if res.dropped_keys > 0 {
		entry.queued_keys_dropped_secure += u64(res.dropped_keys)
		if st != nil {
			st.queued_keys_dropped_secure += u64(res.dropped_keys)
		}
	}
	if res.push_secure {
		deferred_queue_store_push(&entry.deferred, Deferred_Event{kind = .Secure_Check})
	}
	switch res.decision {
	case .Pass_Through:
		entry_apply_kq_state(entry, s)
		if res.resume_drain {
			resume_deferred_drain(st, entry, client)
		}
		return false, false
	case .Drop_Close:
		entry_apply_kq_state(entry, s)
		entry.queued_keys_dropped_close += 1
		if st != nil {
			st.queued_keys_dropped_close += 1
		}
		return false, true
	case .Work_Now:
		entry_reset_callback_cache(entry)
		entry_apply_kq_state(entry, s)
		return true, false
	case .Enqueue:
		deferred_queue_store_push(&entry.deferred, Deferred_Event{kind = .Key, raw_key = raw^})
		entry_apply_kq_state(entry, s)
		entry.queued_keys_enqueued += 1
		if st != nil {
			st.queued_keys_enqueued += 1
		}
		if res.resume_drain {
			resume_deferred_drain(st, entry, client)
		}
		return false, true
	case .Overflow:
		entry_apply_kq_state(entry, s)
		entry.key_queue_overflows += 1
		if st != nil {
			st.key_queue_overflows += 1
		}
		if res.resume_drain {
			resume_deferred_drain(st, entry, client)
		}
		return false, true
	}
	return false, false
}

// True iff `key` will clear the active composition to Empty without committing text (LP2).
@(private = "file")
key_would_clear_composition :: proc(entry: ^Session_Entry, key: engine.Key) -> bool {
	if entry == nil || !entry.has_sess || .Command in key.mods || .Control in key.mods {
		return false
	}
	switch key.kind {
	case .Backspace:
		if entry.sess.kana_state.pending_len > 0 {
			return entry.sess.kana_state.pending_len == 1 && entry.sess.comp.mode == .Empty
		}
		return entry.sess.comp.mode != .Empty && entry.sess.comp.reading == 1
	case .Escape:
		if entry.sess.comp.mode == .Empty {
			return entry.sess.kana_state.pending_len > 0
		}
		return entry.sess.comp.mode == .Edit && (!entry.sess.comp.live || entry.sess.comp.escaped)
	case .Char, .Enter, .Space, .Left, .Right, .Up, .Down, .Page_Up, .Page_Down, .Commit, .Undo, .Pass_Mod, .Take_Prediction:
		return false
	}
	return false
}

@(private = "package")
clear_entry_passthrough_state :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	cleared := false
	if len(entry.own_left) > 0 {
		clear_entry_own_left(st, entry)
		cleared = true
	}
	if entry.auto_space_available {
		clear_entry_auto_space(entry)
		cleared = true
	}
	if cleared {
		sync_privacy_timer_after_clear(st)
	}
}

@(private = "package")
clear_entry_auto_space :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	entry.auto_space_available = false
	entry.auto_space_commit_ns = 0
	entry.auto_space_privacy_gen = 0
	entry.auto_space_range = NOT_FOUND_RANGE
	entry.has_auto_space_range = false
	entry.auto_space_client_data = nil
	entry.auto_space_client_insert_fn = nil
}

@(private = "file")
same_auto_space_client :: proc(entry: ^Session_Entry, client: ^Client) -> bool {
	if entry == nil || client == nil || client.insert_text == nil {
		return false
	}
	return entry.auto_space_client_data == client.data &&
		entry.auto_space_client_insert_fn == client.insert_text
}

@(private = "package")
resolve_session_client :: proc(st: ^Session_Table, entry: ^Session_Entry, c_val: ^Client) -> ^Client {
	if entry.client_override != nil {
		return entry.client_override
	}
	if st.default_client_override != nil {
		return st.default_client_override
	}
	if st.resolve_client != nil {
		if resolved, rok := st.resolve_client(entry.id); rok {
			c_val^ = resolved
			return c_val
		}
	}
	return nil
}

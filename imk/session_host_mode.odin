// Applies input-source and live-conversion changes to a session and maintains the menu status
// shown by the controller.
package imk

import "core:strings"
import "konbu:engine"

// The default Japanese source transcribes romaji. Roman passes Latin text through.
Input_Mode :: enum u8 {
	Romaji,
	Kana,
	Roman,
}

// Menu item tags handled by KonbuInputController menuAction:.
Menu_Tag :: enum i32 {
	None               = 0,
	Toggle_Live        = 1,
	Mode_Japanese      = 2,
	Mode_Roman         = 3,
	Dict_Status        = 4,
	Model_Status       = 5,
	Commit_Composition = 6,
	Open_Settings      = 7,
	Settings_Broken    = 8,
	Open_Check         = 9,
	Check_Selection    = 10,
	Mode_Kana          = 11,
	User_Dict_Note     = 12,
}

// Current model state displayed in the input method menu (design 9.1, 14).
Model_Menu_State :: enum u8 {
	Off,
	Loading,
	Ready,
	Missing,
	Error,
}

// Exact input mode identifiers matching app/bundle/Info.plist (LP3) for released
// and development (`.dev`) bundles.
RELEASE_BUNDLE_ID       :: "dev.tacogips.inputmethod.konbu"

DEV_BUNDLE_ID           :: "dev.tacogips.inputmethod.konbu.dev"

INPUT_MODE_JAPANESE     :: "dev.tacogips.inputmethod.konbu.Japanese"

INPUT_MODE_KANA         :: "dev.tacogips.inputmethod.konbu.Kana"

INPUT_MODE_ROMAN        :: "dev.tacogips.inputmethod.konbu.Roman"

INPUT_MODE_DEV_JAPANESE :: "dev.tacogips.inputmethod.konbu.dev.Japanese"

INPUT_MODE_DEV_KANA     :: "dev.tacogips.inputmethod.konbu.dev.Kana"

INPUT_MODE_DEV_ROMAN    :: "dev.tacogips.inputmethod.konbu.dev.Roman"

// Update the model state and optional model name displayed in the input method menu.
session_table_set_model_status :: proc(st: ^Session_Table, state: Model_Menu_State, name := "") -> bool {
	if st == nil || !st.initialized {
		return false
	}
	next_name := ""
	if len(name) > 0 {
		cloned, err := strings.clone(name, st.allocator)
		if err != .None {
			return false
		}
		next_name = cloned
	}
	if len(st.model_name) > 0 {
		delete(st.model_name, st.allocator)
	}
	st.model_name = next_name
	st.model_state = state
	return true
}

// Configure whether this IMK server is running from a `.dev` development bundle.
session_table_set_bundle_id :: proc "contextless" (st: ^Session_Table, bundle_id: string) {
	if st == nil {
		return
	}
	st.is_dev_bundle = (bundle_id == DEV_BUNDLE_ID)
}

@(private = "file")
input_mode_from_id :: proc "contextless" (mode_id: string) -> (mode: Input_Mode, ok: bool) {
	switch mode_id {
	case INPUT_MODE_JAPANESE, INPUT_MODE_DEV_JAPANESE: return .Romaji, true
	case INPUT_MODE_KANA, INPUT_MODE_DEV_KANA:         return .Kana, true
	case INPUT_MODE_ROMAN, INPUT_MODE_DEV_ROMAN:       return .Roman, true
	}
	return .Romaji, false
}

input_mode_id_for_table :: proc "contextless" (st: ^Session_Table, mode: Input_Mode) -> string {
	if st != nil && st.is_dev_bundle {
		switch mode {
		case .Romaji: return INPUT_MODE_DEV_JAPANESE
		case .Kana:   return INPUT_MODE_DEV_KANA
		case .Roman:  return INPUT_MODE_DEV_ROMAN
		}
		return INPUT_MODE_DEV_JAPANESE
	}
	switch mode {
	case .Romaji: return INPUT_MODE_JAPANESE
	case .Kana:   return INPUT_MODE_KANA
	case .Roman:  return INPUT_MODE_ROMAN
	}
	return INPUT_MODE_JAPANESE
}

// Switch between romaji, direct kana, and Roman input modes (setValue:forTag:client:).
// Matches exact plist identifiers (LP3), checks secure input first (LL4), and commits once before switching.
session_set_mode :: proc(st: ^Session_Table, id: Session_ID, mode_id: string, client: ^Client) {
	entry, ok := session_table_lookup(st, id)
	if !ok {
		return
	}
	mode, valid := input_mode_from_id(mode_id)
	if !valid {
		return
	}
	work_now, _ := entry_decide_event(st, entry, client, Deferred_Event{
		kind               = .Set_Mode,
		mode               = mode,
		mode_notify_client = false,
	})
	if !work_now {
		return
	}
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	apply_input_mode(st, entry, mode, gc, notify_client = false)
}

// Select an input mode from Konbu's own menu (menuAction:).
// Commits any active composition once, updates the session immediately (so the session follows even
// if the client refuses selectInputMode: or never calls setValue:forTag:client: back), and asks
// the client via selectInputMode: so macOS shows the same mode (no double commit, no loop).
session_select_mode :: proc(st: ^Session_Table, id: Session_ID, mode_id: string, client: ^Client) {
	entry, ok := session_table_lookup(st, id)
	if !ok {
		return
	}
	mode, valid := input_mode_from_id(mode_id)
	if !valid {
		return
	}
	work_now, _ := entry_decide_event(st, entry, client, Deferred_Event{
		kind               = .Set_Mode,
		mode               = mode,
		mode_notify_client = true,
	})
	if !work_now {
		return
	}
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	apply_input_mode(st, entry, mode, gc, notify_client = true)
}

// Toggle live conversion on/off for a session (menuAction:).
// Under secure input, updates the setting after committing once and never touches the client (LL4).
session_toggle_live :: proc(st: ^Session_Table, id: Session_ID, client: ^Client) {
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.has_sess || st.dict_error {
		return
	}
	work_now, _ := entry_decide_event(st, entry, client, Deferred_Event{kind = .Toggle_Live})
	if !work_now {
		return
	}
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	session_toggle_live_inner(st, entry, gc)
}

// ---- Candidate panel integration (design 11.1, 12) -----------------------------------

// Adopt the currently selected macOS input source mode when it is one of Konbu's three
// and this controller has not yet received an explicit setValue:forTag:client: or menu choice.
@(private = "package")
sync_mode_from_input_source :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if st == nil || entry == nil || entry.closed || entry.mode_explicit || st.current_input_source == nil {
		return
	}
	if (st.is_secure_input != nil && st.is_secure_input()) || (entry.has_sess && entry.sess.comp.secure) {
		return
	}
	if entry.has_sess && (entry.sess.comp.mode != .Empty || entry.sess.kana_state.pending_len > 0 || entry.sess.comp.pending_insert > 0) {
		return
	}
	buf: [128]u8
	id_str, ok := st.current_input_source(buf[:])
	if !ok {
		return
	}
	if mode, valid := input_mode_from_id(id_str); valid {
		entry.input_mode = mode
		if entry.has_sess {
			entry.sess.kana_mode = (mode == .Kana)
		}
	}
}

@(private = "package")
apply_input_mode :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	mode: Input_Mode,
	client: ^Client,
	notify_client := false,
) {
	is_secure := enter_secure_if_needed_entry(st, entry, client)
	if !is_secure && !entry.closed {
		session_commit_inner(st, entry, client)
	}
	if entry.closed {
		return
	}
	entry.input_mode = mode
	entry.mode_explicit = true
	if entry.has_sess {
		entry.sess.kana_mode = (mode == .Kana)
	}
	if notify_client && !is_secure && client != nil && client.select_input_mode != nil && !client_aborted(client) {
		client_cache_invalidate_ranges(client)
		_ = client.select_input_mode(client.data, input_mode_id_for_table(st, mode))
	}
}

@(private = "package")
session_toggle_live_inner :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) {
	if entry == nil || entry.closed || !entry.has_sess || st.dict_error {
		return
	}
	dismiss_entry_prediction(st, entry, hide_panel = true)
	next_live := !entry.sess.comp.live
	if enter_secure_if_needed_entry(st, entry, client) {
		if !entry.closed {
			_, _ = engine.session_set_live(&entry.sess, next_live)
			engine.session_scrub_buffers(&entry.sess)
		}
		return
	}
	if entry.closed {
		return
	}
	if entry.sess.comp.pending_insert > 0 {
		_ = flush_pending_commit(st, entry, client, true)
		if entry.closed {
			return
		}
	}
	out, err := engine.session_set_live(&entry.sess, next_live)
	if err != .None {
		return
	}
	entry.path_ok_failures += u64(out.path_ok_failures)
	st.total_path_ok_failures += u64(out.path_ok_failures)
	calm_cancel_timers(entry)
	if entry_in_calm_live_edit(entry) {
		_ = calm_sync_from_real(st, entry)
	} else {
		calm_clear(st, entry)
	}
	if client != nil && len(out.marked) > 0 {
		_ = set_client_marked_combined(st, entry, client, out.marked)
		if entry.closed {
			return
		}
	}
	if !entry_has_deferred_stop(entry) {
		sync_panel_for_session(st, entry, client, .Char)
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
	}
}

// Owns the main-thread table of input sessions and their lifecycle. It connects each controller
// to its engine session and releases session resources when the controller closes.
package imk

import "base:runtime"
import "core:strings"
import "core:time"
import kq "konbu:core/keyqueue"
import "konbu:engine"
import "konbu:model"
import "konbu:panel"
import "konbu:settings"
import "konbu:worker"

// Process-wide session identifier stored in the single KonbuInputController ivar (design 12).
Session_ID :: distinct u64

// Per-controller session state owned by Session_Table (main thread only, design 12).
// `controller` is stored as an Objective-C weak reference when registered via Darwin hooks (LL3);
// client objects are never stored here.
Session_Entry :: struct {
	id:                 Session_ID,
	controller:         rawptr,
	has_controller:     bool,
	weak_registered:    bool,
	active:             bool,
	input_mode:         Input_Mode,
	mode_explicit:      bool, // true once setValue:forTag:client: or menu selection explicitly set input_mode
	sess:               engine.Session,
	has_sess:           bool,

	// Reentrancy, lifecycle serialization & bounded FIFO deferred event queue (LP6, LL2).
	in_flight:             int,
	in_flight_can_compose: bool,
	activating:            bool,
	closing:               bool,
	pending_active:        bool,
	closed:                bool,
	draining:              bool,
	drain_ops:             u16,
	deferred:              Deferred_Queue,
	cb_cache:              Client_Callback_Cache,
	cb_cache_client_data:  rawptr,

	// Surrounding text read once at the start of a composition, cleared on focus change or after 60 s.
	ctx_left:           string,
	ctx_right:          string,
	ctx_range:          model.Context_Range,
	has_context:        bool,
	comp_start_loc:         u64,  // real document UTF-16 offset captured at composition start or lazily on first prediction
	has_comp_start_loc:     bool,
	comp_start_loc_queried: bool,
	context_read_ns:    i64,
	ctx_privacy_gen:    u64,

	// Fallback left context accumulated from konbu's own confirmed commits in this session
	// when the client does not provide document access (design 10.4, 12).
	own_left:                 string,
	own_left_ns:              i64,
	own_left_privacy_gen:     u64,
	own_left_client_data:     rawptr,
	own_left_insert_fn:       proc(data: rawptr, text: string, replacement: UTF16_Range) -> (ok: bool),

	// One-shot undo validity window & confirmed document range (cleared on focus change or after 60 s; LP4).
	undo_available:           bool,
	undo_commit_ns:           i64,
	undo_privacy_gen:         u64,
	undo_commit_range:        UTF16_Range,
	has_undo_range:           bool,

	// Indeterminate undo state preserved for reconciliation before the next edit/commit (LP1, U4).
	undo_indeterminate:        bool,
	undo_target_range:         UTF16_Range,
	undo_expected_marked:      UTF16_Range,
	undo_len_before:           u64,
	undo_has_len_before:       bool,
	undo_pending_ctx:          Context_Result,
	undo_client_data:          rawptr,
	undo_client_set_marked_fn: proc(data: rawptr, text: string, selection: UTF16_Range, replacement: UTF16_Range) -> (ok: bool),

	// Tracked composition mark state on the target client (LP2) and last confirmed
	// marked text + selection so identical updates never call the client (design 7.2).
	// `mark_range_verified` is true iff this client reported the exact expected markedRange
	// during this very composition (prevents dropping text on clients whose markedRange is broken).
	mark_state:                Mark_State,
	mark_range_verified:       bool,
	mark_client_data:          rawptr,
	mark_client_set_marked_fn: proc(data: rawptr, text: string, selection: UTF16_Range, replacement: UTF16_Range) -> (ok: bool),
	last_marked_text:          strings.Builder,
	last_marked_sel:           UTF16_Range,
	last_marked_len_u16:       u64,
	has_last_marked:           bool,

	// Calm live-conversion presentation state and timers (design 7.2).
	calm:                      Calm_State,

	// User-dictionary prediction presentation and on-demand range/position verification.
	predict_display:             Predict_Display_Mode,
	predict_has_expected_marked: bool,
	predict_expected_marked:     UTF16_Range,
	predict_has_expected_sel:    bool,
	predict_expected_sel:        UTF16_Range,
	predict_has_expected_rect:   bool,
	predict_expected_rect:       Rect,
	predict_last_level:          i32,
	predict_shown_surf_buf:      [512]u8,
	predict_shown_surf_len:      u16,
	predict_shown_ns:            i64,
	predict_dismiss_deadline_ns: i64,

	// Active InputMethodKit markedRange offset (raw_mr.location - real_mr.location) after undo (U4).
	// Valid only for the active composition on `mark_client_*`; cleared on composition end, focus change, or new client.
	marked_loc_offset:         i64,
	has_marked_offset:         bool,

	// Target client identity for an unconfirmed staged commit (never write into another client).
	pending_client_data:      rawptr,
	pending_client_insert_fn: proc(data: rawptr, text: string, replacement: UTF16_Range) -> (ok: bool),

	// Test seam: overrides [controller client] in --self-test / unit tests where ObjC client is nil.
	client_override:    ^Client,

	// Observability counters (counts only; no text is ever logged).
	context_read_calls:         int,
	path_ok_failures:           u64,
	queued_keys_enqueued:       u64,
	queued_keys_drained:        u64,
	key_queue_overflows:        u64,
	queued_unconsumed_text:     u64,
	queued_unconsumed_non_text: u64,
	queued_keys_dropped_secure: u64,
	queued_keys_dropped_close:  u64,
	key_queue_drain_limit_hits: u64,

	// Background model request & round-2 tracking (design 5.3, 9.2).
	active_ticket:            u32,
	active_round:             u8,
	word_round_doc_context:   bool,
	rank_gen:                 u32,
	kana_english_attempt_gen: u32,
	last_failed_gen:          u32,
	rank_deadline:            time.Tick,
	round2_cands:       []engine.Candidate_Output,
	round2_gen:         u32,
	last_applied_gen:   u32,
	model_revisions:    u64,

	// Active ENGLISH_ROUND candidate metadata (2 or 3 candidates: [jp, ascii?, pair?]).
	english_req_has_ascii:       bool,
	english_req_has_pair:        bool,
	english_req_romaji_complete: bool,
	english_req_pair_buf:        [288]u8,
	english_req_pair_len:        u16,

	// Active MIXED_ROUND candidate set (at most 6 mixed whole-sentence candidates per pause).
	mixed_pending_set:     engine.Mixed_Candidate_Set,
	has_mixed_pending:     bool,
	mixed_attempt_gen:     u32,
	mixed_skipped_count:   u64,
	mixed_requested_count: u64,
	// Eval-only keep-whole A/B surfaces (populated only when `st.mixed_ab_capture` is true).
	mixed_ab_valid:        bool,
	mixed_ab_no_kw_buf:    [256]u8,
	mixed_ab_no_kw_len:    u16,
	mixed_ab_no_guard_buf: [256]u8,
	mixed_ab_no_guard_len: u16,

	// Pending left-only English decision awaiting empty-context baseline `b` (ENGLISH_BASE_ROUND).
	english_pending_valid:    bool,
	english_pending_gen:      u32,
	english_pending_jp_score: model.Score,
	english_pending_en_score: model.Score,
	english_pending_jp_buf:   [128]u8,
	english_pending_jp_len:   u8,
	english_pending_en_buf:   [256]u8,
	english_pending_en_len:   u16,
	english_pending_has_pair: bool,
	english_pending_pair_sc:  model.Score,

	// Active key map snapshotted when idle so changes take effect at the next composition.
	active_keys:               settings.Key_Map,

	// One-shot automatic space after English tracking (TASK.md Part B.3, cleared on focus/60s/next key).
	auto_space_available:      bool,
	auto_space_commit_ns:      i64,
	auto_space_privacy_gen:    u64,
	auto_space_range:          UTF16_Range,
	has_auto_space_range:      bool,
	auto_space_client_data:    rawptr,
	auto_space_client_insert_fn: proc(data: rawptr, text: string, replacement: UTF16_Range) -> (ok: bool),

	// Range correction flow state (design 10.1–10.4, 11.1).
	fix_state:          Fix_State,
}

// Main-thread table mapping Session_ID -> ^Session_Entry (design 12).
// Owns one shared candidate panel lazily initialized on first Choose open (design 11.1).
Session_Table :: struct {
	allocator:               runtime.Allocator,
	eng:                     ^engine.Engine,
	live_default:            bool,
	dict_error:              bool,
	is_dev_bundle:           bool,
	initialized:             bool,
	next_id:                 u64,
	entries:                 map[Session_ID]^Session_Entry,
	is_secure_input:         proc() -> bool,
	current_input_source:    proc(buf: []u8) -> (id: string, ok: bool),
	now_mono_ns:             proc() -> i64,
	default_client_override:    ^Client,
	total_path_ok_failures:     u64,
	queued_keys_enqueued:       u64,
	queued_keys_drained:        u64,
	key_queue_overflows:        u64,
	queued_unconsumed_text:     u64,
	queued_unconsumed_non_text: u64,
	queued_keys_dropped_secure: u64,
	queued_keys_dropped_close:  u64,
	key_queue_drain_limit_hits: u64,
	unknown_controller_events:  u64,

	// Privacy expiry timer configuration and hooks (design 13, LL5).
	privacy_expire_ns:       i64,
	privacy_timer_ns:        i64,
	last_privacy_delay_ns:   i64,
	next_privacy_gen:        u64,
	on_schedule_privacy:     proc(st: ^Session_Table, id: Session_ID, gen: u64, delay_ns: i64),
	on_disarm_privacy:       proc(st: ^Session_Table),

	// Calm live-conversion timer configuration and hooks (design 7.2).
	calm_pause_ns:           i64,
	calm_fallback_ns:        i64,
	calm_timer_armed:        bool,
	on_schedule_calm:        proc(st: ^Session_Table, delay_ns: i64),
	on_disarm_calm:          proc(st: ^Session_Table),

	// Menu state and optional command hook.
	model_state:                    Model_Menu_State,
	model_name:                     string,
	use_context:                    bool,
	context_range:                  model.Context_Range,
	punctuation_default:            engine.Punctuation,
	latin_keys:                     settings.Latin_Keys,
	space_after_english:            bool,
	predict_enabled:                bool,
	learn_choices:                  bool,
	keys:                           settings.Key_Map,
	settings_broken:                bool,
	settings_invalid_context_range: bool,
	settings_invalid_keys:          bool,
	settings_loaded:                bool,
	settings_cur:            settings.Settings,
	settings_mtime:          time.Time,
	settings_has_mtime:      bool,
	on_open_settings:        proc(user: rawptr, id: Session_ID),
	on_open_settings_user:   rawptr,
	on_open_check:           proc(user: rawptr, id: Session_ID),
	on_open_check_user:      rawptr,
	ui_launcher:             ^UI_Launcher,
	auto_dl:                 ^Auto_Download_Host,

	// Optional background worker and adapter resolver (design 9, 11.2, 12).
	model_host:                  Model_Host_Config,
	model_worker:                ^worker.Worker,
	worker_started:              bool,
	worker_start_attempted:      bool,
	pending_model_activate:      bool,
	configured_model_name:       string,
	active_model_cfg:            worker.Model_Config,
	watched_weights_stamp:       settings.File_Stamp,
	rank_params:                 engine.Rank_Params,
	model_requests_published:    u64,
	model_round2_published:      u64,
	model_generations_delivered: u64,
	model_results_received:      u64,
	model_results_applied:       u64,
	model_results_ignored:       u64,
	mixed_ab_capture:            bool,

	// Bounded cache of empty-context Self-LM baseline diffs `b` for left-only English choice.
	// Cleared on model change, secure input, context=false, and 60 s privacy expiry.
	english_base_cache:          [ENGLISH_BASE_CACHE_CAP]English_Base_Entry,
	english_base_count:          int,
	english_base_lru_seq:        u64,
	english_base_model_have:     u32,
	english_base_model_want:     u32,

	// Range correction deadlines and counters (counts only; no text logged).
	check_batch_deadline_ms:  u32,
	check_total_deadline_ms:  u32,
	check_batches_published:  u64,
	check_results_received:   u64,
	check_results_ignored:    u64,

	// Darwin weak-reference hooks for controller lifetime safety (LL3).
	on_init_controller_ref:    proc(slot: ^rawptr, ctrl: rawptr),
	on_destroy_controller_ref: proc(slot: ^rawptr),

	// User dictionary snapshot, macOS change observer, file status, unanswered timeout, and counters (counts only; no text logged).
	user_dict:                  ^engine.User_Dict,
	user_dict_host:             ^User_Dict_Host,
	user_dict_file_status:      engine.User_Dict_File_Status,
	user_dict_dirty:            bool,
	user_dict_reloads:          u64,
	spell_host:                 ^Spell_Host,
	predict_timeout_ns:         i64,
	predict_results_applied:    u64,
	predict_accepted_count:     u64,
	predict_inline_shown:       u64,
	predict_panel_shown:        u64,

	// Process-wide transparent click-through inline prediction overlay (lazy init).
	inline_predict:               panel.Inline_Predict,
	inline_predict_initialized:   bool,
	inline_predict_owner:         Session_ID,
	inline_predict_show_override: proc(p: ^panel.Inline_Predict, cocoa_char_rect: panel.Rect, level: i32) -> panel.Error,

	// Own-choice store (main thread only; design-docs/own-choices.md §5, §6).
	choice_store:               engine.Choice_Store,
	choice_key_path:            string,
	choice_file_path:           string,
	choice_due_ns:              i64,
	choice_save_err_logged:     bool,
	choice_io_ops:              u64,

	// Process-wide candidate & findings panel (one Metal pipeline / overlay per process, lazy init).
	cand_panel:              panel.Panel,
	panel_initialized:       bool,
	panel_unattended:        bool,
	panel_owner:             Session_ID,
	panel_mode:              Panel_Mode,
	panel_cands_gen:         u64,
	panel_draw_failures:     u64,
	last_panel_err:          panel.Error,
	resolve_client:          proc(id: Session_ID) -> (Client, bool),
	panel_show_override:           proc(p: ^panel.Panel, cocoa_anchor: panel.Rect, level: i32) -> panel.Error,
	panel_show_selection_override: proc(p: ^panel.Panel, cocoa_sel: panel.Selection_Placement, level: i32) -> panel.Error,
}

// Initialize a Session_Table borrowing `eng` (which must outlive the table).
session_table_init :: proc(
	st: ^Session_Table,
	eng: ^engine.Engine,
	live_default := true,
	dict_error := false,
	allocator := context.allocator,
	panel_unattended := false,
) -> bool {
	if st == nil {
		return false
	}
	entries, err := make(map[Session_ID]^Session_Entry, 16, allocator)
	if err != .None {
		return false
	}
	st^ = Session_Table{
		allocator         = allocator,
		eng               = eng,
		live_default      = live_default,
		dict_error        = dict_error,
		initialized       = true,
		entries           = entries,
		panel_unattended  = panel_unattended,
		privacy_expire_ns = PRIVACY_EXPIRE_NS,
		calm_pause_ns       = CALM_PAUSE_MS * 1_000_000,
		calm_fallback_ns    = CALM_MODEL_FALLBACK_MS * 1_000_000,
		predict_timeout_ns  = PREDICT_UNANSWERED_TIMEOUT_MS * 1_000_000,
		use_context         = true,
		context_range       = model.default_context_range(),
		space_after_english = true,
		predict_enabled     = true,
		learn_choices       = true,
		keys                = settings.default_keys(),
		rank_params         = engine.default_rank_params(),
	}
	choice_host_init(st)
	return true
}

// Destroy all remaining sessions, the shared panel, and free the table; safe on zero/destroyed tables.
session_table_destroy :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized {
		return
	}
	if st.on_disarm_privacy != nil {
		st.on_disarm_privacy(st)
	}
	if st.on_disarm_calm != nil {
		st.on_disarm_calm(st)
	}
	st.calm_timer_armed = false
	// Stop and join the worker BEFORE freeing entries or table state so queued
	// main-queue results see `stopping` on the delivery gate and never touch `st`.
	if st.model_worker != nil {
		worker.destroy(st.model_worker)
		st.model_worker = nil
	}
	st.worker_started = false
	st.worker_start_attempted = false
	destroy_table_prediction_state(st)
	clear_english_base_cache(st)
	free_model_host_config(st)
	if st.ui_launcher != nil {
		ui_launcher_destroy(st.ui_launcher)
		st.ui_launcher = nil
	}
	auto_download_destroy(st)
	if st.panel_initialized {
		panel.destroy(&st.cand_panel)
		st.panel_initialized = false
	}
	st.panel_owner = 0
	st.panel_mode = .None
	st.panel_cands_gen = 0
	if len(st.model_name) > 0 {
		delete(st.model_name, st.allocator)
		st.model_name = ""
	}
	choice_host_on_destroy(st)
	for _, entry in st.entries {
		destroy_session_entry(st, entry)
	}
	delete(st.entries)
	st^ = Session_Table{}
}

// Create a new session once for `controller`, returning its unique Session_ID.
session_table_create :: proc(st: ^Session_Table, controller: rawptr) -> (Session_ID, bool) {
	if st == nil || !st.initialized {
		return 0, false
	}
	if reserve_err := reserve(&st.entries, len(st.entries) + 1); reserve_err != .None {
		return 0, false
	}
	entry, alloc_err := new(Session_Entry, st.allocator)
	if alloc_err != .None || entry == nil {
		return 0, false
	}
	published := false
	defer if !published {
		destroy_session_entry(st, entry)
	}

	st.next_id += 1
	id := Session_ID(st.next_id)
	entry.id = id
	entry.active_keys = st.keys
	entry.auto_space_range = NOT_FOUND_RANGE
	entry.undo_commit_range = NOT_FOUND_RANGE
	entry.undo_target_range = NOT_FOUND_RANGE
	entry.undo_expected_marked = NOT_FOUND_RANGE
	entry.undo_len_before = NOT_FOUND
	entry.last_marked_sel = NOT_FOUND_RANGE
	entry.predict_expected_marked = NOT_FOUND_RANGE
	entry.predict_expected_sel = NOT_FOUND_RANGE
	if _, lerr := strings.builder_init_len_cap(&entry.last_marked_text, 0, 128, st.allocator); lerr != .None {
		return 0, false
	}
	if cs, cerr := make([dynamic]Calm_Seg, 0, 16, st.allocator); cerr == .None {
		entry.calm.segs = cs
	} else {
		return 0, false
	}
	if controller != nil {
		entry.has_controller = true
		if st.on_init_controller_ref != nil {
			st.on_init_controller_ref(&entry.controller, controller)
			entry.weak_registered = true
		} else {
			entry.controller = controller
		}
	}
	if st.eng != nil {
		live := st.live_default && !st.dict_error
		sess, serr := engine.session_init(
			st.eng,
			live = live,
			model_off = !model_is_active(st),
			allocator = st.allocator,
			staged_commits = true,
		)
		if serr != .None {
			return 0, false
		}
		entry.sess = sess
		entry.sess.word_navigation = true
		entry.sess.english_lookup = likely_english
		entry.sess.punctuation = st.punctuation_default
		entry.sess.space_after_english = st.space_after_english
		engine.session_set_user_dict(&entry.sess, st.user_dict)
		engine.session_set_choice_store(&entry.sess, &st.choice_store if st.choice_store.enabled else nil)
		entry.has_sess = true
	}

	st.entries[id] = entry
	sync_mode_from_input_source(st, entry)
	published = true
	return id, true
}

// Remove and destroy a session entry. Safe to call twice (e.g. inputControllerWillClose then dealloc).
// If callbacks on this entry are currently in flight (LL2), takes the entry out of the table and
// marks it closed immediately; the outermost callback frees it once in_flight drops to zero.
session_table_remove :: proc(st: ^Session_Table, id: Session_ID) -> bool {
	if st == nil || !st.initialized || id == 0 {
		return false
	}
	session_hide_panel(st, id)
	entry, ok := st.entries[id]
	if !ok {
		return false
	}
	delete_key(&st.entries, id)
	clear_entry_queue_for_close(st, entry, mark_closed = true)
	if entry.in_flight > 0 {
		// Defer freeing fx heap buffers to destroy_session_entry once in_flight drops to 0 (H1).
		fix_stop_active(st, entry)
	} else {
		fix_end_session(st, entry)
	}
	invalidate_entry_request(st, entry)
	calm_cancel_timers(entry)
	unregister_controller_weak(st, entry)
	if entry.in_flight == 0 {
		destroy_session_entry(st, entry)
	}
	sync_calm_timer(st)
	sync_privacy_timer_after_clear(st)
	return true
}

// Look up a live session entry by id. Returned pointer is borrowed until removal or table destroy.
session_table_lookup :: proc(st: ^Session_Table, id: Session_ID) -> (^Session_Entry, bool) {
	if st == nil || !st.initialized || id == 0 {
		return nil, false
	}
	entry, ok := st.entries[id]
	if !ok || entry == nil || entry.closed {
		return nil, false
	}
	return entry, true
}

// Attach a per-session Client override (used by --self-test and multi-session tests).
session_set_client_override :: proc(st: ^Session_Table, id: Session_ID, client: ^Client) -> bool {
	entry, ok := session_table_lookup(st, id)
	if !ok {
		return false
	}
	entry.client_override = client
	return true
}

// Mark session active without changing its Session_ID. Checks secure input and clears stale
// undo/context and cross-field linguistic state on focus entry (design 12, 13; LP7, LL4).
session_activate :: proc(st: ^Session_Table, id: Session_ID, client: ^Client = nil) {
	entry, ok := session_table_lookup(st, id)
	if !ok {
		return
	}
	work_now, _ := entry_decide_event(st, entry, client, Deferred_Event{kind = .Activate})
	if !work_now {
		return
	}
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	session_activate_inner(st, entry, gc)
	finish_entry_callback(st, entry, gc)
}

// Commit any active composition on focus loss (never drop text), clear privacy state and
// cross-field linguistic state (design 7.3, 13; LP7, LP6, LL2).
session_deactivate :: proc(st: ^Session_Table, id: Session_ID, client: ^Client) {
	entry, ok := session_table_lookup(st, id)
	if !ok {
		return
	}
	work_now, _ := entry_decide_event(st, entry, client, Deferred_Event{kind = .Deactivate})
	if !work_now {
		return
	}
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	session_deactivate_inner(st, entry, gc)
}

// Entry point for captured NSEvent keyDown events (`imp_handle_event`).
// Queues keys arriving during an open client call / activation / non-empty queue and drains them
// strictly in FIFO order using the session state valid when dequeued.
session_handle_raw_key :: proc(
	st: ^Session_Table,
	id: Session_ID,
	client: ^Client,
	raw: ^Raw_Key_Event,
) -> bool {
	if st == nil || raw == nil {
		return false
	}
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.has_sess {
		return false
	}
	work_now, handled := begin_or_defer_key(st, entry, client, raw)
	if !work_now {
		return handled
	}

	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)

	consumed := session_process_raw_key_inner(st, entry, gc, raw)
	return finish_key_delivery(st, entry, gc, raw, consumed)
}

// Translate one key event through the session state machine and apply its effect to `client`.
// Returns true iff konbu handled the event (false passes it through to the client application).
// When `fix_fallthrough_key != nil` and an open range-correction flow ends without consuming
// the event (e.g. external selection change in Kana mode for physical `a`/`z`), normal typing
// uses `fix_fallthrough_key^` instead of the findings-panel shortcut translation.
session_handle_key :: proc(
	st: ^Session_Table,
	id: Session_ID,
	client: ^Client,
	key: engine.Key,
	fix_fallthrough_key: ^engine.Key = nil,
	from_event := false,
) -> bool {
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.has_sess {
		return false
	}
	raw := Raw_Key_Event{is_direct = true, direct_key = key}
	work_now, handled := begin_or_defer_key(st, entry, client, &raw)
	if !work_now {
		return handled
	}

	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)

	consumed := session_handle_key_inner(st, entry, gc, key, fix_fallthrough_key, from_event, predict_verified = false)
	return finish_key_delivery(st, entry, gc, &raw, consumed)
}

// Commit active composition immediately (commitComposition:, focus loss, or mode switch).
session_commit :: proc(st: ^Session_Table, id: Session_ID, client: ^Client) {
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.has_sess {
		session_hide_panel(st, id)
		return
	}
	work_now, _ := entry_decide_event(st, entry, client, Deferred_Event{kind = .Commit})
	if !work_now {
		return
	}
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	session_commit_inner(st, entry, gc)
}

@(private = "file")
finish_key_delivery :: proc(st: ^Session_Table, entry: ^Session_Entry, gc: ^Client, raw: ^Raw_Key_Event, consumed: bool) -> bool {
	consumed := consumed
	queue_state := entry_kq_state(entry)
	if kq.deliver_unconsumed(&queue_state, consumed, !entry.has_sess || entry.sess.comp.secure) {
		if enter_secure_if_needed_entry(st, entry, gc) {
			drop_queued_keys_for_secure(st, entry)
		} else if !entry.closed && !entry.closing {
			deliver_unconsumed_key(st, entry, gc, raw)
			consumed = true
		}
	}
	finish_entry_callback(st, entry, gc)
	return consumed
}

@(private = "package")
session_activate_inner :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) {
	if entry == nil || entry.closed {
		return
	}
	is_secure := enter_secure_if_needed_entry(st, entry, client)
	if entry.closed {
		return
	}
	if !is_secure {
		sync_mode_from_input_source(st, entry)
		user_dict_check_file_on_activate(st)
		if st.user_dict_dirty {
			session_table_request_user_dict_reload(st)
		}
	}
	if !entry.active {
		clear_entry_marked_offset(entry)
		calm_clear(st, entry)
		clear_entry_privacy(st, entry)
		if entry.has_sess {
			engine.session_clear_field_context(&entry.sess)
		}
		sync_calm_timer(st)
		sync_privacy_timer_after_clear(st)
	}
	s := entry_kq_state(entry)
	kq.set_active(&s, true, deferred_queue_final_active(&entry.deferred, true))
	entry_apply_kq_state(entry, s)
	st.pending_model_activate = true
}

@(private = "package")
session_deactivate_inner :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) {
	if entry == nil || entry.closed {
		return
	}
	session_commit_inner(st, entry, client)
	if entry.closed {
		return
	}
	fix_end_session(st, entry)
	dismiss_entry_prediction(st, entry, hide_panel = true)
	invalidate_entry_request(st, entry)
	calm_clear(st, entry)
	s := entry_kq_state(entry)
	kq.set_active(&s, false, deferred_queue_final_active(&entry.deferred, false))
	entry_apply_kq_state(entry, s)
	clear_entry_marked_offset(entry)
	clear_entry_privacy(st, entry)
	if entry.has_sess {
		engine.session_clear_field_context(&entry.sess)
	}
	choice_host_on_deactivate(st)
	sync_calm_timer(st)
	sync_privacy_timer_after_clear(st)
}

@(private = "package")
destroy_session_entry :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	fix_end_session(st, entry)
	calm_destroy(st, entry)
	strings.builder_destroy(&entry.last_marked_text)
	unregister_controller_weak(st, entry)
	clear_entry_round2_cands(st, entry)
	clear_entry_english_pending(entry)
	clear_entry_mixed_pending(entry)
	entry.mixed_ab_valid = false
	entry.mixed_ab_no_kw_buf = {}
	entry.mixed_ab_no_kw_len = 0
	entry.mixed_ab_no_guard_buf = {}
	entry.mixed_ab_no_guard_len = 0
	clear_entry_context(st, entry)
	clear_entry_own_left(st, entry)
	clear_entry_indeterminate_undo(st, entry)
	if entry.has_sess {
		_ = engine.own_choice_flush_held(&entry.sess)
		engine.session_destroy(&entry.sess)
		entry.has_sess = false
	}
	free(entry, st.allocator)
}

@(private = "file")
unregister_controller_weak :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	if entry.weak_registered {
		if st != nil && st.on_destroy_controller_ref != nil {
			st.on_destroy_controller_ref(&entry.controller)
		} else {
			entry.controller = nil
		}
		entry.weak_registered = false
	} else {
		entry.controller = nil
	}
	entry.has_controller = false
}

@(private = "file")
default_mono_ns :: proc() -> i64 {
	return time.tick_now()._nsec
}

@(private = "package")
current_time_ns :: proc(st: ^Session_Table) -> i64 {
	if st != nil && st.now_mono_ns != nil {
		return st.now_mono_ns()
	}
	return default_mono_ns()
}

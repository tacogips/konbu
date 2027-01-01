package imk

import "base:runtime"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import kq "konbu:core/keyqueue"
import "konbu:engine"
import "konbu:model"
import "konbu:panel"
import "konbu:settings"
import "konbu:worker"

// Process-wide session identifier stored in the single KonbuInputController ivar (design 12).
Session_ID :: distinct u64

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

// The default Japanese source transcribes romaji. Roman passes Latin text through.
Input_Mode :: enum u8 {
	Romaji,
	Kana,
	Roman,
}

// Privacy timeout: undo state, cached context, and English baseline diffs expire after 60 s (design 13).
PRIVACY_EXPIRE_NS :: i64(60) * 1_000_000_000

// Bounded in-memory cache capacity for empty-context Self-LM baseline diffs
// `b = self_lm(en|empty) - self_lm(jp|empty)` used in left-only ambiguous English decisions.
ENGLISH_BASE_CACHE_CAP :: 64

English_Base_Entry :: struct {
	jp:          [128]u8,
	en:          [256]u8,
	jp_len:      u8,
	en_len:      u16,
	diff:        f32,
	used_ns:     i64,
	privacy_gen: u64,
	lru_seq:     u64,
	occupied:    bool,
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

// Tracks whether the client application actually owns a konbu composition mark (LP2).
Mark_State :: enum u8 {
	None,    // client definitely holds no active konbu mark
	Active,  // client accepted a non-empty konbu mark on mark_client
	Unknown, // a setMarkedText call failed and markedRange could not confirm state
}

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

@(private = "package")
clear_entry_context :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	if len(entry.ctx_left) > 0 {
		delete(entry.ctx_left, st.allocator)
	}
	if len(entry.ctx_right) > 0 {
		delete(entry.ctx_right, st.allocator)
	}
	entry.ctx_left = ""
	entry.ctx_right = ""
	entry.has_context = false
	entry.comp_start_loc = 0
	entry.has_comp_start_loc = false
	entry.comp_start_loc_queried = false
	entry.context_read_ns = 0
	entry.ctx_privacy_gen = 0
	if entry.has_sess {
		engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.own_left) if len(entry.own_left) > 0 else {})
		engine.session_set_right_blocks_space(&entry.sess, false)
	}
}

@(private = "package")
clear_entry_own_left :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	if len(entry.own_left) > 0 {
		delete(entry.own_left, st.allocator)
	}
	entry.own_left = ""
	entry.own_left_ns = 0
	entry.own_left_privacy_gen = 0
	entry.own_left_client_data = nil
	entry.own_left_insert_fn = nil
	if entry.has_sess && !entry.has_context {
		engine.session_set_left_brackets(&entry.sess, {})
	}
}

@(private = "file")
same_own_left_client :: proc(entry: ^Session_Entry, client: ^Client) -> bool {
	if entry == nil || client == nil || client.insert_text == nil {
		return false
	}
	return entry.own_left_client_data == client.data &&
		entry.own_left_insert_fn == client.insert_text
}

@(private = "file")
trim_left_context_tail :: proc(src: string, max_chars: int, allocator: runtime.Allocator) -> (string, bool) {
	if len(src) == 0 || max_chars <= 0 {
		return "", true
	}
	start_off := 0
	pos := len(src)
	for pos > 0 {
		r, w := utf8.decode_last_rune_in_string(src[:pos])
		if w <= 0 {
			break
		}
		if model.is_context_line_break(r) {
			start_off = pos
			break
		}
		pos -= w
	}
	active := src[start_off:]
	if len(active) == 0 {
		return "", true
	}
	n_runes := utf8.rune_count_in_string(active)
	off := start_off
	if n_runes > max_chars {
		skip := n_runes - max_chars
		for _ in 0 ..< skip {
			_, w := utf8.decode_rune_in_string(src[off:])
			if w <= 0 {
				break
			}
			off += w
		}
	}
	cloned, err := strings.clone(src[off:], allocator)
	if err != .None {
		return "", false
	}
	return cloned, true
}

@(private = "package")
append_entry_own_left :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client, inserted: string, now: i64) {
	if st == nil || entry == nil || !st.use_context || !entry.has_sess || entry.sess.comp.secure {
		return
	}
	if client == nil || client.insert_text == nil || len(inserted) == 0 {
		return
	}
	if len(entry.own_left) > 0 && !same_own_left_client(entry, client) {
		clear_entry_own_left(st, entry)
	}
	combined, cerr := strings.concatenate({entry.own_left, inserted}, st.allocator)
	if cerr != .None {
		return
	}
	defer delete(combined, st.allocator)
	max_chars := model.context_range_limit(st.context_range)
	next_left, ok := trim_left_context_tail(combined, max_chars, st.allocator)
	if !ok {
		return
	}
	if len(next_left) == 0 {
		clear_entry_own_left(st, entry)
		sync_privacy_timer_after_clear(st)
		return
	}
	if len(entry.own_left) > 0 {
		delete(entry.own_left, st.allocator)
	}
	entry.own_left = next_left
	entry.own_left_client_data = client.data
	entry.own_left_insert_fn = client.insert_text
	entry.own_left_ns = now
	entry.own_left_privacy_gen = next_privacy_token(st)
	if entry.has_sess && !entry.has_context {
		engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.own_left))
	}
	schedule_privacy_timer(st, entry.id, entry.own_left_privacy_gen)
}

@(private = "package")
trim_entry_own_left_to_range :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	if st == nil || entry == nil || len(entry.own_left) == 0 {
		return
	}
	max_chars := model.context_range_limit(st.context_range)
	trimmed, ok := trim_left_context_tail(entry.own_left, max_chars, st.allocator)
	if !ok {
		return
	}
	if len(trimmed) == 0 {
		clear_entry_own_left(st, entry)
		return
	}
	delete(entry.own_left, st.allocator)
	entry.own_left = trimmed
	if entry.has_sess && !entry.has_context {
		engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.own_left))
	}
}

@(private = "file")
correct_own_left_after_undo :: proc(st: ^Session_Table, entry: ^Session_Entry, undone_surface: string) {
	if st == nil || entry == nil || len(entry.own_left) == 0 || len(undone_surface) == 0 {
		return
	}
	if strings.has_suffix(entry.own_left, undone_surface) {
		rem := entry.own_left[:len(entry.own_left) - len(undone_surface)]
		if len(rem) == 0 {
			clear_entry_own_left(st, entry)
		} else if cloned, err := strings.clone(rem, st.allocator); err == .None {
			delete(entry.own_left, st.allocator)
			entry.own_left = cloned
			if entry.has_sess && !entry.has_context {
				engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.own_left))
			}
		} else {
			clear_entry_own_left(st, entry)
		}
	} else {
		clear_entry_own_left(st, entry)
	}
	sync_privacy_timer_after_clear(st)
}

@(private = "file")
read_or_fallback_context :: proc(st: ^Session_Table, entry: ^Session_Entry, client: ^Client) -> Context_Result {
	ctx := read_context(client, st.allocator, st.context_range)
	if entry.closed {
		destroy_context_result(&ctx, st.allocator)
		return Context_Result{}
	}
	if ctx.supported {
		any_read_ok := ctx.left_read_ok || ctx.right_read_ok || len(ctx.left) > 0 || len(ctx.right) > 0
		use_fallback := false
		if !any_read_ok && len(entry.own_left) > 0 {
			must_have_text := ctx.left_end > 0
			if !must_have_text && client != nil && client.length != nil && !client_aborted(client) {
				doc_len, len_ok := client.length(client.data)
				if entry.closed {
					destroy_context_result(&ctx, st.allocator)
					return Context_Result{}
				}
				if len_ok && doc_len != NOT_FOUND && doc_len > 0 && ctx.right_start < doc_len {
					must_have_text = true
				}
			}
			use_fallback = must_have_text
		}
		if !use_fallback {
			// Real document context (including a truly empty client at the cursor) always wins;
			// discard any fallback committed buffer.
			if len(entry.own_left) > 0 {
				clear_entry_own_left(st, entry)
				sync_privacy_timer_after_clear(st)
			}
			return ctx
		}
		destroy_context_result(&ctx, st.allocator)
		ctx = Context_Result{}
	}
	if len(entry.own_left) > 0 {
		if !same_own_left_client(entry, client) {
			clear_entry_own_left(st, entry)
			sync_privacy_timer_after_clear(st)
			return ctx
		}
		max_chars := model.context_range_limit(st.context_range)
		if left_copy, ok := trim_left_context_tail(entry.own_left, max_chars, st.allocator); ok && len(left_copy) > 0 {
			return Context_Result{
				left          = left_copy,
				right         = "",
				supported     = true,
				from_own_left = true,
			}
		}
	}
	return ctx
}

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
clear_entry_marked_offset :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	entry.marked_loc_offset = 0
	entry.has_marked_offset = false
}

@(private = "file")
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

@(private = "file")
clear_entry_mark :: proc(entry: ^Session_Entry) {
	set_entry_mark(entry, nil, .None)
}

@(private = "file")
same_mark_client :: proc(entry: ^Session_Entry, client: ^Client) -> bool {
	if entry == nil || client == nil || client.set_marked_text == nil {
		return false
	}
	return entry.mark_client_data == client.data &&
		entry.mark_client_set_marked_fn == client.set_marked_text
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
set_entry_context :: proc(st: ^Session_Table, entry: ^Session_Entry, ctx: Context_Result, now: i64) {
	clear_entry_context(st, entry)
	entry.ctx_left = ctx.left
	entry.ctx_right = ctx.right
	entry.ctx_range = model.resolve_context_range(st.context_range)
	entry.has_context = ctx.supported
	if ctx.supported && !ctx.from_own_left {
		entry.comp_start_loc = ctx.left_end
		entry.has_comp_start_loc = true
		entry.comp_start_loc_queried = true
	} else {
		entry.comp_start_loc = 0
		entry.has_comp_start_loc = false
		entry.comp_start_loc_queried = false
	}
	if entry.has_sess {
		if ctx.supported {
			engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.ctx_left))
			engine.session_set_right_blocks_space(&entry.sess, engine.right_context_blocks_auto_space(entry.ctx_right))
		} else {
			engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.own_left) if len(entry.own_left) > 0 else {})
			engine.session_set_right_blocks_space(&entry.sess, false)
		}
	}
	if ctx.supported {
		entry.context_read_ns = now
		entry.ctx_privacy_gen = next_privacy_token(st)
		schedule_privacy_timer(st, entry.id, entry.ctx_privacy_gen)
	}
}

@(private = "file")
advance_entry_left_context :: proc(st: ^Session_Table, entry: ^Session_Entry, inserted: string, now: i64) {
	if entry == nil || len(inserted) == 0 {
		return
	}
	if entry.has_comp_start_loc {
		if u16_n, ok := utf16_len_of_utf8(inserted); ok {
			entry.comp_start_loc += u64(u16_n)
		}
	}
	if !entry.has_context {
		return
	}
	combined, cerr := strings.concatenate({entry.ctx_left, inserted}, st.allocator)
	if cerr != .None {
		return
	}
	// Keep at most `limit` trailing Unicode characters (LP10 & LP11), stopping at any newline.
	max_chars := model.context_range_limit(entry.ctx_range)
	start_off := 0
	for i := len(combined) - 1; i >= 0; i -= 1 {
		if combined[i] == '\n' || combined[i] == '\r' {
			start_off = i + 1
			break
		}
	}
	active := combined[start_off:]
	n_runes := utf8.rune_count_in_string(active)
	next_left := combined
	if start_off > 0 || n_runes > max_chars {
		off := start_off
		if n_runes > max_chars {
			skip := n_runes - max_chars
			for _ in 0 ..< skip {
				_, w := utf8.decode_rune_in_string(combined[off:])
				if w <= 0 {
					break
				}
				off += w
			}
		}
		trimmed, terr := strings.clone(combined[off:], st.allocator)
		delete(combined, st.allocator)
		if terr != .None {
			return
		}
		next_left = trimmed
	}
	if len(entry.ctx_left) > 0 {
		delete(entry.ctx_left, st.allocator)
	}
	entry.ctx_left = next_left
	if entry.has_sess {
		engine.session_set_left_brackets(&entry.sess, engine.bracket_stack_on_line(entry.ctx_left))
	}
	entry.context_read_ns = now
	entry.ctx_privacy_gen = next_privacy_token(st)
	schedule_privacy_timer(st, entry.id, entry.ctx_privacy_gen)
}

@(private = "file")
set_entry_undo_window :: proc(st: ^Session_Table, entry: ^Session_Entry, now: i64) {
	if entry == nil {
		return
	}
	entry.undo_available = true
	entry.undo_commit_ns = now
	entry.undo_privacy_gen = next_privacy_token(st)
	schedule_privacy_timer(st, entry.id, entry.undo_privacy_gen)
}

@(private = "file")
clear_entry_privacy :: proc(st: ^Session_Table, entry: ^Session_Entry) {
	clear_entry_context(st, entry)
	clear_entry_undo(entry)
	clear_entry_own_left(st, entry)
	clear_entry_auto_space(entry)
}

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
clear_pending_client :: proc(entry: ^Session_Entry) {
	if entry == nil {
		return
	}
	entry.pending_client_data = nil
	entry.pending_client_insert_fn = nil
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

// Deliver `entry.sess`'s staged pending commit to `client` and report the outcome to `core/compose`.
// On retry (`is_retry = true`), refuses to write into a different client and resolves as .Unknown.
@(private = "file")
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

// Reconcile an earlier indeterminate undo on `entry` before the next key, Return, or focus loss (LP1).
@(private = "file")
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

// Adopt the currently selected macOS input source mode when it is one of Konbu's three
// and this controller has not yet received an explicit setValue:forTag:client: or menu choice.
@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

@(private = "package")
FALLBACK_WINDOW_LEVEL :: i32(101)

// Hide the shared candidate/findings panel when owned by `id` (or unconditionally when `id == 0`).
session_hide_panel :: proc(st: ^Session_Table, id: Session_ID) {
	if st == nil {
		return
	}
	if id == 0 || st.panel_owner == id {
		if st.panel_initialized {
			panel.hide(&st.cand_panel)
		}
		st.panel_owner = 0
		st.panel_mode = .None
		st.panel_cands_gen = 0
	}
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

@(private = "file")
panel_on_click :: proc(user: rawptr, row_idx: int) {
	st := (^Session_Table)(user)
	if st == nil || !st.initialized || st.panel_owner == 0 {
		return
	}
	id := st.panel_owner
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.active || !entry.has_sess {
		session_hide_panel(st, id)
		return
	}
	if entry.in_flight > 0 {
		return
	}
	c_val: Client
	client := resolve_session_client(st, entry, &c_val)
	begin_entry_callback(entry)
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	if enter_secure_if_needed_entry(st, entry, gc) || entry.closed {
		return
	}
	if st.panel_mode == .Fix {
		fix_panel_on_click(st, entry, gc, row_idx)
		return
	}
	if st.panel_mode == .Predict {
		if row_idx == 0 && entry.sess.predict.visible && entry.predict_display == .Panel &&
		   predict_verify_client(st, entry, gc) {
			entry.predict_display = .None
			clear_entry_predict_watch(entry)
			session_hide_panel(st, id)
			out, err := engine.session_key(&entry.sess, engine.Key{kind = .Take_Prediction})
			if err == .None && !out.pass {
				st.predict_accepted_count += 1
				entry.path_ok_failures += u64(out.path_ok_failures)
				st.total_path_ok_failures += u64(out.path_ok_failures)
				apply_step_to_client(st, entry, gc, out, true, .Take_Prediction)
				if !entry.closed {
					engine.session_scrub_buffers(&entry.sess)
				}
			} else {
				engine.session_predict_set_visible(&entry.sess, false)
			}
			sync_calm_timer(st)
		} else if !entry.closed {
			dismiss_entry_prediction(st, entry, hide_panel = true)
		}
		return
	}
	if entry.sess.comp.mode != .Choose || st.panel_cands_gen != entry.sess.seg_cands_gen {
		session_hide_panel(st, id)
		return
	}
	if entry.sess.comp.pending_insert > 0 && !same_pending_client(entry, gc) {
		session_hide_panel(st, id)
		return
	}
	out, err := engine.session_choose(&entry.sess, row_idx)
	if err != .None {
		return
	}
	entry.path_ok_failures += u64(out.path_ok_failures)
	st.total_path_ok_failures += u64(out.path_ok_failures)
	apply_step_to_client(st, entry, gc, out, true, .Char)
	if !entry.closed {
		engine.session_scrub_buffers(&entry.sess)
	}
}

@(private = "file")
panel_on_hover :: proc(user: rawptr, row_idx: int) {
	st := (^Session_Table)(user)
	if st == nil || !st.initialized || !st.panel_initialized || st.panel_owner == 0 {
		return
	}
	id := st.panel_owner
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.active || !entry.has_sess {
		session_hide_panel(st, id)
		return
	}
	if entry.in_flight > 0 {
		return
	}
	c_val: Client
	client := resolve_session_client(st, entry, &c_val)
	begin_entry_callback(entry)
	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)
	defer finish_entry_callback(st, entry, gc)
	if enter_secure_if_needed_entry(st, entry, gc) || entry.closed {
		return
	}
	if st.panel_mode == .Fix {
		fix_panel_on_hover(st, entry, row_idx)
		return
	}
	if entry.sess.comp.mode != .Choose {
		session_hide_panel(st, id)
		return
	}
	if st.panel_cands_gen != entry.sess.seg_cands_gen {
		return
	}
	if entry.sess.comp.pending_insert > 0 && !same_pending_client(entry, gc) {
		session_hide_panel(st, id)
		return
	}
	out, err := engine.session_focus_candidate(&entry.sess, row_idx)
	if err != .None {
		return
	}
	entry.path_ok_failures += u64(out.path_ok_failures)
	st.total_path_ok_failures += u64(out.path_ok_failures)
	apply_step_to_client(st, entry, gc, out, true, .Char)
	if !entry.closed {
		engine.session_scrub_buffers(&entry.sess)
	}
}

@(private = "package")
panel_on_scroll :: proc(user: rawptr, first_visible: int) {
	st := (^Session_Table)(user)
	if st == nil || !st.initialized || !st.panel_initialized || st.panel_owner == 0 {
		return
	}
	id := st.panel_owner
	entry, ok := session_table_lookup(st, id)
	if !ok || !entry.active || !entry.has_sess {
		return
	}
	if st.panel_mode == .Fix {
		return
	}
	if entry.sess.comp.mode != .Choose || st.panel_cands_gen != entry.sess.seg_cands_gen {
		return
	}
	engine.session_set_cand_scroll(&entry.sess, first_visible)
	engine.session_mark_choose_touched(&entry.sess)
	if entry.active_ticket != 0 && (entry.active_round == ENGLISH_ROUND || entry.active_round == ENGLISH_BASE_ROUND) {
		invalidate_entry_request(st, entry)
	}
}

@(private = "package")
ensure_session_panel :: proc(st: ^Session_Table) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	if st.panel_initialized {
		return true
	}
	cfg := panel.Config{
		unattended = st.panel_unattended,
		callbacks  = panel.Callbacks{
			user      = rawptr(st),
			on_click  = panel_on_click,
			on_hover  = panel_on_hover,
			on_scroll = panel_on_scroll,
		},
	}
	if err := panel.init(&st.cand_panel, cfg, st.allocator); err != .None {
		st.last_panel_err = err
		st.panel_draw_failures += 1
		return false
	}
	st.panel_initialized = true
	return true
}

@(private = "package")
query_caret_cocoa_rect :: proc(entry: ^Session_Entry, client: ^Client) -> (rect: panel.Rect, level: i32, has_rect: bool) {
	level = FALLBACK_WINDOW_LEVEL
	if client_aborted(client) {
		return {}, level, false
	}
	if client.window_level != nil {
		if lvl, ok := client.window_level(client.data); ok {
			level = lvl + 1 if lvl < max(i32) else max(i32)
		}
	}
	if client_aborted(client) || (client.first_rect == nil && client.first_rect_inline == nil) {
		return {}, level, false
	}
	req := UTF16_Range{location = 0, length = 0}
	if client.marked_range != nil {
		if mr, mr_ok := client_marked_range(client); !client_aborted(client) && mr_ok && range_valid(mr) {
			seg_u16: u64 = 0
			if entry != nil && !entry.closed && entry.has_sess {
				segs := engine.session_display_segs(&entry.sess)
				fseg := entry.sess.focused_seg
				if fseg > 0 && fseg < len(segs) {
					for i in 0 ..< fseg {
						if u16_n, u_ok := utf16_len_of_utf8(segs[i].surface); u_ok {
							seg_u16 += u64(u16_n)
						}
					}
				}
			}
			// Ask for the first line of the marked suffix at the focused segment.
			// A zero-length caret can have no line height in TextEdit.
			if seg_u16 <= mr.length {
				req = UTF16_Range{location = mr.location + seg_u16, length = mr.length - seg_u16}
			}
		}
	}
	if client_aborted(client) {
		return {}, level, false
	}
	r, _, r_ok := client_first_rect(client, req)
	if client_aborted(client) || !r_ok {
		return {}, level, false
	}
	return panel.Rect{x = r.x, y = r.y, w = r.w, h = r.h}, level, true
}

@(private = "package")
sync_panel_for_session :: proc(
	st: ^Session_Table,
	entry: ^Session_Entry,
	client: ^Client,
	move_key: engine.Key_Kind,
) {
	if st == nil || entry == nil || !entry.has_sess {
		return
	}
	if entry.sess.comp.mode != .Choose {
		if st.panel_mode != .Fix && !(st.panel_mode == .Predict && entry.predict_display == .Panel) {
			session_hide_panel(st, entry.id)
		}
		return
	}
	seg_cands, focused_cand := engine.session_seg_candidates(&entry.sess)
	if len(seg_cands) == 0 {
		if st.panel_mode != .Fix {
			session_hide_panel(st, entry.id)
		}
		return
	}
	if !ensure_session_panel(st) {
		return
	}

	need_reload := st.panel_owner != entry.id || st.panel_mode != .Candidates || st.panel_cands_gen != entry.sess.seg_cands_gen
	if need_reload {
		stack_rows: [64]panel.Row
		rows: []panel.Row
		heap_rows: []panel.Row
		if len(seg_cands) <= len(stack_rows) {
			rows = stack_rows[:len(seg_cands)]
		} else {
			alloc_rows, aerr := make([]panel.Row, len(seg_cands), st.allocator)
			if aerr != .None {
				session_hide_panel(st, entry.id)
				st.last_panel_err = .Out_Of_Memory
				st.panel_draw_failures += 1
				return
			}
			heap_rows = alloc_rows
			rows = alloc_rows
		}
		defer if heap_rows != nil {
			delete(heap_rows, st.allocator)
		}
		for c, i in seg_cands {
			rows[i] = panel.Row{
				text       = c.surface,
				annotation = seg_cand_annotation(c.kind),
				show_whole = c.kind == .User_Dict,
			}
		}
		status, hint := "", ""
		if entry.sess.words.count > 1 {
			status = entry.sess.display_segs[entry.sess.focused_seg].reading
			hint = "← → 文節　⌥← → 単語　↑ ↓ 候補　↩ 確定"
			if entry.sess.words.by_word do hint = "← → 単語　↑ ↓ 候補　↩ 確定"
		}
		if serr := panel.set_rows(&st.cand_panel, rows, focused_cand, status, hint); serr != .None {
			session_hide_panel(st, entry.id)
			st.last_panel_err = serr
			st.panel_draw_failures += 1
			return
		}
		st.panel_owner = entry.id
		st.panel_mode = .Candidates
		show_word_columns(&st.cand_panel, &entry.sess)
		st.panel_cands_gen = entry.sess.seg_cands_gen
		engine.session_set_cand_scroll(&entry.sess, panel.current_page(&st.cand_panel).first_visible)

		cocoa_rect, level, has_rect := query_caret_cocoa_rect(entry, client)
		perr: panel.Error
		if st.panel_show_override != nil {
			perr = st.panel_show_override(&st.cand_panel, cocoa_rect, level)
		} else if !has_rect {
			perr = .Placement_Failed
		} else {
			_, perr = panel.show_cocoa(&st.cand_panel, cocoa_rect, level)
		}
		if perr != .None {
			panel.hide_overlay(&st.cand_panel, clear_placement = !has_rect || perr == .Placement_Failed)
			st.last_panel_err = perr
			st.panel_draw_failures += 1
		} else {
			st.last_panel_err = .None
		}
		return
	}

	// Same candidate list: step popup.List in lockstep with engine.Session so paging and
	// visible digit mapping stay exact even if drawing fails.
	switch move_key {
	case .Down, .Space:
		_ = panel.move(&st.cand_panel, .Down)
	case .Up:
		_ = panel.move(&st.cand_panel, .Up)
	case .Page_Down:
		_ = panel.move(&st.cand_panel, .Page_Down)
	case .Page_Up:
		_ = panel.move(&st.cand_panel, .Page_Up)
	case .Char, .Backspace, .Enter, .Escape, .Left, .Right, .Commit, .Undo, .Pass_Mod, .Take_Prediction:
	}
	if panel.focused(&st.cand_panel) != focused_cand {
		_ = panel.select_index(&st.cand_panel, focused_cand)
	}
	engine.session_set_cand_scroll(&entry.sess, panel.current_page(&st.cand_panel).first_visible)

	rerr: panel.Error
	if st.panel_show_override != nil {
		cocoa_rect, level, _ := query_caret_cocoa_rect(entry, client)
		rerr = st.panel_show_override(&st.cand_panel, cocoa_rect, level)
	} else if panel.is_open(&st.cand_panel) {
		rerr = panel.refresh(&st.cand_panel)
	} else {
		rerr = .Placement_Failed
	}
	if rerr != .None {
		panel.hide_overlay(&st.cand_panel, clear_placement = rerr == .Placement_Failed)
		st.last_panel_err = rerr
		st.panel_draw_failures += 1
	} else {
		st.last_panel_err = .None
	}
}

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

// Delegate key arrival (work now, enqueue, overflow, close drop, secure wipe, or pass through)
// to `konbu:core/keyqueue` and synchronize the ring buffer and observability counters.
@(private = "file")
entry_decide_key :: proc(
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
	work_now, handled := entry_decide_key(st, entry, client, raw)
	if !work_now {
		return handled
	}

	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)

	consumed := session_process_raw_key_inner(st, entry, gc, raw)
	s_post := entry_kq_state(entry)
	if kq.deliver_unconsumed(&s_post, consumed, !entry.has_sess || entry.sess.comp.secure) {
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

// Translate and process one `Raw_Key_Event` inside an already-guarded callback (`in_flight >= 1`),
// using the exact session state valid RIGHT NOW.
@(private = "file")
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
	work_now, handled := entry_decide_key(st, entry, client, &raw)
	if !work_now {
		return handled
	}

	gc_buf: Client
	gc := guarded_client(entry, client, &gc_buf)

	consumed := session_handle_key_inner(st, entry, gc, key, fix_fallthrough_key, from_event, predict_verified = false)
	s_post := entry_kq_state(entry)
	if kq.deliver_unconsumed(&s_post, consumed, !entry.has_sess || entry.sess.comp.secure) {
		if enter_secure_if_needed_entry(st, entry, gc) {
			drop_queued_keys_for_secure(st, entry)
		} else if !entry.closed && !entry.closing {
			deliver_unconsumed_key(st, entry, gc, &raw)
			consumed = true
		}
	}
	finish_entry_callback(st, entry, gc)
	return consumed
}

@(private = "file")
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
		is_closing := false
		if entry.sess.kana_mode {
			if key.jis_kana && engine.is_closing_punct_rune(key.r) {
				is_closing = true
			}
			if !is_closing && len(out.marked) > 0 {
				first_r, _ := utf8.decode_rune_in_string(out.marked)
				is_closing = engine.is_closing_punct_rune(first_r) || first_r == '，' || first_r == '．'
			}
		} else {
			is_closing = engine.is_closing_punct_rune(key.r)
			if !is_closing && len(out.marked) > 0 {
				first_r, _ := utf8.decode_rune_in_string(out.marked)
				is_closing = engine.is_closing_punct_rune(first_r) || first_r == '，' || first_r == '．'
			}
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

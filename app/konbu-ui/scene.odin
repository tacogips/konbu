package konbu_ui

// App state, gekko scene orchestration, input routing, and settings/download actions.
// Contains zero direct Apple framework imports; page layouts live in `pages.odin`.

import "base:runtime"
import "core:fmt"
import "core:strings"

import paint "gekko:scene_paint"
import gtext "gekko:text"
import tf "gekko:text_field"
import ui "gekko:ui"
import window "gekko:window"

import "konbu:core/fix"
import "konbu:correct"
import "konbu:dictfile"
import "konbu:dicttoml"
import "konbu:engine"
import "konbu:model"
import model_fetch "konbu:model/fetch"
import "konbu:settings"
import "konbu:setup"

DEFAULT_WIDTH  :: 720.0
DEFAULT_HEIGHT :: 560.0
MIN_WIDTH      :: 320.0
MIN_HEIGHT     :: 240.0
TOP_BAR_HEIGHT :: 48.0

MAX_SCENE_QUADS  :: 2048
MAX_SCENE_LABELS :: 1024
MAX_MODELS       :: 8
MAX_CONTROLS     :: 512
MAX_UI_FONTS     :: 16

UI_Font_Slot :: struct {
	size_pt: f64,
	font:    gtext.Font,
}

Page :: enum u8 {
	Settings,
	Keys,
	Models,
	Check,
	Setup,
}

// Stable window-local control IDs for ui hit-testing and effect routing.
// Download and Cancel have distinct ID ranges so releasing Cancel can never start a download (LP13).
ID_TAB_SETTINGS         :: ui.ID(1)
ID_TAB_MODELS           :: ui.ID(2)
ID_TAB_CHECK            :: ui.ID(3)
ID_TAB_KEYS             :: ui.ID(4)
ID_TAB_SETUP            :: ui.ID(5)
ID_TOGGLE_LIVE          :: ui.ID(10)
ID_MODEL_GENMAI_90M     :: ui.ID(20)
ID_MODEL_GENMAI_310M    :: ui.ID(21)
ID_MODEL_NONE           :: ui.ID(22)
ID_TOGGLE_AUTO_DOWNLOAD :: ui.ID(23)
ID_TOGGLE_CONTEXT       :: ui.ID(30)
ID_CTX_RANGE_20         :: ui.ID(31)
ID_CTX_RANGE_40         :: ui.ID(32)
ID_CTX_RANGE_80         :: ui.ID(33)
ID_CTX_RANGE_200        :: ui.ID(34)
ID_CTX_RANGE_LINE       :: ui.ID(35)
ID_CTX_RANGE_DEC10      :: ui.ID(36)
ID_CTX_RANGE_DEC1       :: ui.ID(37)
ID_CTX_RANGE_INC1       :: ui.ID(38)
ID_CTX_RANGE_INC10      :: ui.ID(39)
ID_PUNCT_KUTEN_TOUTEN   :: ui.ID(40)
ID_PUNCT_COMMA_PERIOD   :: ui.ID(41)
ID_PUNCT_KUTEN_PERIOD   :: ui.ID(42)
ID_PUNCT_COMMA_TOUTEN   :: ui.ID(43)
ID_PUNCT_ASCII_COMMA_TOUTEN :: ui.ID(44)
ID_PUNCT_ASCII_COMMA_PERIOD :: ui.ID(45)
ID_PUNCT_KUTEN_ASCII_PERIOD :: ui.ID(46)
ID_PUNCT_COMMA_ASCII_PERIOD :: ui.ID(47)
ID_PUNCT_ASCII_COMMA_ASCII_PERIOD :: ui.ID(48)
ID_LATIN_KEYS_EVENT           :: ui.ID(50)
ID_LATIN_KEYS_US              :: ui.ID(51)
ID_TOGGLE_SPACE_AFTER_ENGLISH :: ui.ID(52)
ID_TOGGLE_PREDICT             :: ui.ID(53)
ID_REVEAL_USER_DICT_FILE      :: ui.ID(54)
ID_TOGGLE_LEARN_CHOICES       :: ui.ID(55)
ID_CHOICES_DELETE_ASK         :: ui.ID(56)
ID_CHOICES_DELETE_CONFIRM     :: ui.ID(57)
ID_CHOICES_DELETE_CANCEL      :: ui.ID(58)
ID_MODEL_ACTION_BASE          :: ui.ID(100) // Download / Re-download ONLY (100 .. 100+MAX_MODELS-1)
ID_MODEL_CANCEL_BASE    :: ui.ID(200) // Cancel ONLY (200 .. 200+MAX_MODELS-1)
ID_MODEL_DELETE_BASE    :: ui.ID(220) // Request delete of installed model i (220 .. 220+MAX_MODELS-1)
ID_MODEL_DELETE_CONFIRM :: ui.ID(250) // Confirm deletion of delete_confirm_idx
ID_MODEL_DELETE_CANCEL  :: ui.ID(251) // Cancel single-model deletion prompt
ID_MODEL_CLEAN_SCAN     :: ui.ID(260) // Scan & show unused model files (deletes nothing)
ID_MODEL_CLEAN_CONFIRM  :: ui.ID(261) // Confirm deletion of the shown cleanup list
ID_MODEL_CLEAN_CANCEL   :: ui.ID(262) // Dismiss cleanup preview without deleting
ID_SCROLLBAR_TRACK      :: ui.ID(300)
ID_SETUP_START_APP      :: ui.ID(310)
ID_SETUP_ADD_ROMAJI     :: ui.ID(311)
ID_SETUP_ADD_KANA       :: ui.ID(312)
ID_SETUP_OPEN_SETTINGS  :: ui.ID(313)
ID_CHECK_PASTE          :: ui.ID(400)
ID_CHECK_RUN            :: ui.ID(401)
ID_CHECK_CANCEL         :: ui.ID(402)
ID_CHECK_APPLY_ALL      :: ui.ID(403)
ID_CHECK_REVERT         :: ui.ID(404)
ID_CHECK_COPY           :: ui.ID(405)
ID_CHECK_CLEAR          :: ui.ID(406)
ID_CHECK_FIELD          :: ui.ID(407)
ID_CHECK_APPLY_ONE_BASE :: ui.ID(500) // Apply finding i (500 .. 531)
ID_CHECK_ALT_BASE       :: ui.ID(600) // Select alt k of finding i (600 + i*8 + k)
ID_CHECK_ROW_BASE       :: ui.ID(900)  // Focus finding i (900 .. 931)
ID_KEYS_RESET           :: ui.ID(1000) // Reset keys to defaults
ID_KEYS_RECORD_CANCEL   :: ui.ID(1001) // Cancel active key recording
ID_KEYS_ADD_BASE        :: ui.ID(1010) // Add chord to action a (1010 .. 1021)
ID_KEYS_CHANGE_BASE     :: ui.ID(1100) // Change chord (a, s) (1100 + a*8 + s)
ID_KEYS_REMOVE_BASE     :: ui.ID(1200) // Remove chord (a, s) (1200 + a*8 + s)

check_alt_control_id :: proc "contextless" (finding_idx, alt_idx: int) -> ui.ID {
	return ui.ID(u64(ID_CHECK_ALT_BASE) + u64(finding_idx) * 8 + u64(alt_idx))
}

check_apply_one_control_id :: proc "contextless" (finding_idx: int) -> ui.ID {
	return ui.ID(u64(ID_CHECK_APPLY_ONE_BASE) + u64(finding_idx))
}

Control_Entry :: struct {
	id:   ui.ID,
	rect: ui.Rect,
}

Model_View :: struct {
	entry:         model_fetch.Model_Entry,
	size:          u64,
	url:           string,
	install_state: model_fetch.Install_State,
	installed:     bool, // true iff install_state == .Installed
}

Clean_UI_Stage :: enum u8 {
	Idle,
	Preview,
	Done,
}

App_Config :: struct {
	initial_page:         Page,
	manifest_path:        string, // default "models/models.json"
	dict_path:            string, // optional override for Check page dictionary
	base_url:             string, // optional override (e.g. file:// in tests)
	unattended:           bool,
	smoke:                bool,
	config_override:      rawptr,
	progress_hook:        model_fetch.Progress_Proc,
	progress_user:        rawptr,
	unattended_step:      proc(app: ^App, w: ^window.Window),
	unattended_user:      rawptr,
	// Optional Check-page overrides for deterministic offline tests (never touch real pasteboard/downloads).
	has_clipboard:        bool,
	clipboard:            tf.Clipboard,
	has_dict_override:    bool,
	dict_view_override:   dictfile.View,
	has_check_adapter:    bool,
	check_adapter:        model.Adapter,
	check_model_dir:      string,
	has_check_thresholds:         bool,
	check_thresholds:             correct.Thresholds,
	// Optional macOS symbolic hotkeys override for deterministic offline tests (never reads real ~/Library).
	has_system_hotkeys_override:   bool,
	system_hotkeys_override:       [2]settings.System_Hotkey,
	system_hotkey_count_override:  int,
	// Optional user dictionary overrides for deterministic offline tests (never reads real macOS user dict or launches Finder).
	// `read_system_user_dict` must be explicitly opted into (interactive main.odin only).
	read_system_user_dict:         bool,
	has_user_dict_override:        bool,
	macos_user_dict_count_override: int,
	has_user_dict_reader_override: bool,
	user_dict_reader_override:     engine.User_Dict_TOML_Reader,
	reveal_in_finder_hook:         proc(path: string, user: rawptr) -> bool,
	reveal_in_finder_user:         rawptr,
	// macOS operations of the Setup page; fakes in tests. Borrowed until the process ends.
	has_setup_ops:                 bool,
	setup_ops:                     setup.Setup_Ops,
	setup_identity:                setup.Setup_Identity,
}

App :: struct {
	allocator:             runtime.Allocator,
	config:                App_Config,
	paths:                 settings.Paths,
	page:                  Page,
	cfg:                   settings.Settings,
	load_status:           settings.Load_Status,
	legacy_model:          settings.Legacy_Model,
	invalid_context_range: bool,
	invalid_keys:          bool,
	save_error:            settings.Error,
	status_msg:            string,
	// User dictionary source summary (macOS + dictionary.toml; counts and privacy-safe notes only)
	macos_user_dict_count: int,
	user_dict_file_status: engine.User_Dict_File_Status,
	// Keys page state (macOS input source conflicts & interactive chord recording)
	system_hotkeys:        [2]settings.System_Hotkey,
	system_hotkey_count:   int,
	keys_recording:        bool,
	keys_recording_action: settings.Key_Action,
	keys_recording_slot:   int,
	keys_recording_add:    bool,
	keys_msg:              string,
	keys_msg_is_error:     bool,
	manifest_error:     bool,
	models:             [MAX_MODELS]Model_View,
	model_count:        int,
	downloads:          Download_Manager,
	dl_snap:            Download_Snapshot,
	last_dl_version:    u64,
	ext_dl_was_active:  bool,
	ext_dl_last_pct:    int,
	ext_dl_last_stage:  model_fetch.Stage,
	ext_dl_last_model:  int,
	// Single-model deletion confirmation state
	delete_confirm_idx: int,
	// Own-choice record deletion confirmation state
	choices_delete_confirm: bool,
	// Models page cleanup state (S14-model-cleanup)
	clean_stage:        Clean_UI_Stage,
	clean_plan:         model_fetch.Clean_Plan,
	clean_has_plan:     bool,
	clean_msg:          string,
	clean_is_error:     bool,
	setup:              Setup_Page_State,
	// Check page state & gekko text_field
	check:              Check_State,
	check_clipboard:    tf.Clipboard,
	check_field:        tf.Field,
	check_field_ready:  bool,
	check_slot:         tf.Slot,
	check_slot_ready:   bool,
	check_field_rect:   ui.Rect,
	check_field_drag:   bool,
	native_view:        rawptr,
	// gekko scene & scroll state
	scene:              ui.Window,
	scene_ready:        bool,
	generation:         u64,
	width:              f64,
	height:             f64,
	scale:              f64,
	dirty:              bool,
	scroll_y:           [Page]f64,
	content_height:     [Page]f64,
	scrollbar_rect:     ui.Rect,
	scrollbar_dragging: bool,
	hover_id:           ui.ID,
	pressed_id:         ui.ID,
	pressed_dl_id:      u64,
	controls:           [MAX_CONTROLS]Control_Entry,
	control_count:      int,
	labels:             [dynamic]paint.Label,
	label_strings:      [dynamic]string,
	fonts:              [MAX_UI_FONTS]UI_Font_Slot,
	font_count:         int,
	// runtime window handles (non-owning; valid between init and close)
	win:                ^window.Window,
	waker:              window.Waker,
	waker_active:       bool,
	poll_timer:         window.Service_Timer,
	poll_timer_active:  bool,
	// observability counters for tests
	draws:              int,
	clicks_handled:     int,
	smoke_stage:        int,
}

@(private = "file")
set_status :: proc(app: ^App, msg: string) {
	if len(app.status_msg) > 0 {
		delete(app.status_msg, app.allocator)
		app.status_msg = ""
	}
	if len(msg) > 0 {
		if cloned, cerr := strings.clone(msg, app.allocator); cerr == nil {
			app.status_msg = cloned
		}
	}
}

@(private = "file")
set_clean_msg :: proc(app: ^App, msg: string, is_error := false) {
	if len(app.clean_msg) > 0 {
		delete(app.clean_msg, app.allocator)
		app.clean_msg = ""
	}
	app.clean_is_error = is_error
	if len(msg) > 0 {
		if cloned, cerr := strings.clone(msg, app.allocator); cerr == nil {
			app.clean_msg = cloned
		}
	}
}

@(private = "file")
reset_clean_preview :: proc(app: ^App, clear_msg := false) {
	if app.clean_has_plan {
		model_fetch.destroy_clean_plan(&app.clean_plan)
		app.clean_has_plan = false
	}
	app.clean_stage = .Idle
	if clear_msg {
		set_clean_msg(app, "", false)
	}
}

@(private = "file")
start_clean_preview :: proc(app: ^App) {
	if app.dl_snap.active {
		return
	}
	reset_clean_preview(app, clear_msg = true)
	plan := model_fetch.plan_clean(model_fetch.Clean_Options{
		models_dir    = app.paths.models_dir,
		manifest_path = app.config.manifest_path,
		chosen_model  = settings.model_name(app.cfg.model),
	}, app.allocator)
	if !plan.ok {
		err_txt := localize_clean_error(plan.err_msg, app.allocator)
		defer delete(err_txt, app.allocator)
		set_clean_msg(app, err_txt if len(err_txt) > 0 else TEXT_CLEAN_SCAN_ERR, is_error = true)
		model_fetch.destroy_clean_plan(&plan)
		app.clean_stage = .Done
		return
	}
	if len(plan.items) == 0 {
		if len(plan.skips) > 0 {
			msg := fmt.aprintf(
				TEXT_CLEAN_NONE_WITH_SKIP,
				plan.skips[0].model_name, localize_clean_skip_reason(plan.skips[0].reason),
				allocator = app.allocator,
			)
			set_clean_msg(app, msg, is_error = false)
			delete(msg, app.allocator)
		} else {
			set_clean_msg(app, TEXT_CLEAN_NONE, is_error = false)
		}
		model_fetch.destroy_clean_plan(&plan)
		app.clean_stage = .Done
		return
	}
	app.clean_plan = plan
	app.clean_has_plan = true
	app.clean_stage = .Preview
}

@(private = "file")
confirm_clean_delete :: proc(app: ^App) {
	if app.dl_snap.active || !app.clean_has_plan || app.clean_stage != .Preview {
		return
	}
	res := model_fetch.execute_clean(&app.clean_plan, app.allocator)
	defer model_fetch.destroy_clean_delete_result(&res)

	model_fetch.destroy_clean_plan(&app.clean_plan)
	app.clean_has_plan = false
	app.clean_stage = .Done
	refresh_installed_flags(app)

	del_h := model_fetch.format_clean_bytes(res.deleted_bytes, app.allocator)
	defer delete(del_h, app.allocator)
	if res.ok {
		msg := fmt.aprintf(TEXT_CLEAN_DELETED_FMT, res.deleted_count, del_h, allocator = app.allocator)
		set_clean_msg(app, msg, is_error = false)
		delete(msg, app.allocator)
	} else if len(res.failures) > 0 {
		fail_ja := localize_clean_error(res.failures[0].err_msg, app.allocator)
		defer delete(fail_ja, app.allocator)
		msg := fmt.aprintf(
			TEXT_CLEAN_PARTIAL_FAIL_FMT,
			res.deleted_count, del_h, len(res.failures),
			res.failures[0].rel_path, fail_ja,
			allocator = app.allocator,
		)
		set_clean_msg(app, msg, is_error = true)
		delete(msg, app.allocator)
	} else {
		set_clean_msg(app, TEXT_CLEAN_FAILED, is_error = true)
	}
}

@(private = "file")
clear_labels :: proc(app: ^App) {
	for s in app.label_strings {
		delete(s, app.allocator)
	}
	clear(&app.label_strings)
	clear(&app.labels)
}

@(private)
record_control :: proc(app: ^App, id: ui.ID, r: ui.Rect) {
	if app.control_count < MAX_CONTROLS {
		app.controls[app.control_count] = Control_Entry{id = id, rect = r}
		app.control_count += 1
	}
}

app_control_rect :: proc(app: ^App, id: ui.ID) -> (ui.Rect, bool) {
	if app == nil {
		return {}, false
	}
	for i in 0 ..< app.control_count {
		if app.controls[i].id == id {
			return app.controls[i].rect, true
		}
	}
	return {}, false
}

// app_has_label_containing reports whether the current committed scene contains a label
// matching `substr` (used by tests to verify licence, size, source, progress and error text).
app_has_label_containing :: proc(app: ^App, substr: string) -> bool {
	if app == nil || len(substr) == 0 {
		return false
	}
	for lbl in app.labels {
		if strings.contains(lbl.text, substr) {
			return true
		}
	}
	return false
}

// app_max_scroll returns the maximum vertical scroll offset for the active page at the current window height.
app_max_scroll :: proc(app: ^App) -> f64 {
	if app == nil {
		return 0.0
	}
	view_h := max(max(app.height, 1.0) - TOP_BAR_HEIGHT, 1.0)
	return max(0.0, app.content_height[app.page] - view_h)
}

// app_set_scroll sets the vertical scroll offset for the current page, clamped to [0, max_scroll].
app_set_scroll :: proc(app: ^App, y: f64) {
	if app == nil {
		return
	}
	clamped := clamp(y, 0.0, app_max_scroll(app))
	if clamped != app.scroll_y[app.page] {
		app.scroll_y[app.page] = clamped
		app.dirty = true
		_ = app_rebuild_scene(app)
		if app.win != nil {
			window.request_display(app.win)
		}
	}
}

@(private = "file")
refresh_installed_flags :: proc(app: ^App) {
	for i in 0 ..< app.model_count {
		mv := &app.models[i]
		st, _ := model_fetch.inspect_model(
			app.paths.models_dir,
			mv.entry.name,
			mv.entry.adapter,
			app.allocator,
		)
		mv.install_state = st
		mv.installed = (st == .Installed)
	}
}

@(private = "file")
on_check_field_changed :: proc(user: rawptr, c: tf.Change) {
	app := (^App)(user)
	if app == nil {
		return
	}
	if c.text_changed {
		check_reset_on_edit(app)
	}
	app.dirty = true
	if app.scene_ready {
		_ = app_rebuild_scene(app)
	}
	if app.win != nil {
		window.request_display(app.win)
	}
}

@(private)
sync_check_slot :: proc(app: ^App) {
	if app == nil || !app.check_slot_ready || !app.check_field_ready {
		return
	}
	if app.page == .Check {
		_, _ = tf.slot_show(&app.check_slot, &app.check_field)
	} else {
		_, _ = tf.slot_show(&app.check_slot, nil)
	}
}

app_init :: proc(app: ^App, cfg: App_Config, allocator := context.allocator) -> bool {
	if app == nil || allocator.procedure == nil {
		return false
	}
	app^ = {}
	app.allocator = allocator
	app.config = cfg
	if len(app.config.manifest_path) == 0 {
		app.config.manifest_path = "models/models.json"
	}
	app.page = cfg.initial_page
	app.width = DEFAULT_WIDTH
	app.height = DEFAULT_HEIGHT
	app.scale = 1.0
	app.delete_confirm_idx = -1
	app.ext_dl_last_pct = -1
	app.ext_dl_last_model = -1

	paths, perr := settings.resolve_paths(allocator)
	if perr != .None {
		return false
	}
	app.paths = paths

	published := false
	defer if !published {
		app_destroy(app)
	}

	if !download_init(&app.downloads, allocator) {
		return false
	}

	if !check_init(&app.check, allocator) {
		return false
	}

	if cfg.has_setup_ops && !setup_page_init(app, cfg.setup_ops, cfg.setup_identity) {
		return false
	}

	app.check_clipboard = cfg.clipboard if cfg.has_clipboard else tf.system_clipboard()
	tf_cfg := tf.Config{
		multiline   = true,
		limit       = tf.MAX_MULTI_BYTES,
		line_breaks = .Reject,
		undo_bytes  = 2 * tf.MAX_MULTI_BYTES,
		resolve     = .Commit,
		clipboard   = app.check_clipboard,
	}
	tf_hooks := tf.Hooks{
		user    = rawptr(app),
		changed = on_check_field_changed,
	}
	if tf.init(&app.check_field, tf_cfg, tf_hooks, "", allocator) != .None {
		return false
	}
	app.check_field_ready = true

	ui.window_init(&app.scene, allocator)
	app.scene_ready = true

	lerr, lserr: runtime.Allocator_Error
	app.labels, lerr = make([dynamic]paint.Label, 0, MAX_SCENE_LABELS, allocator)
	app.label_strings, lserr = make([dynamic]string, 0, MAX_SCENE_LABELS, allocator)
	if lerr != nil || lserr != nil {
		return false
	}

	// Load settings without overwriting broken, legacy-model, invalid-context_range, or invalid-keys files.
	lr := settings.load(app.paths.settings_file, allocator)
	app.cfg = lr.settings
	app.load_status = lr.status
	app.legacy_model = lr.legacy_model
	app.invalid_context_range = lr.invalid_context_range
	app.invalid_keys = lr.invalid_keys
	switch lr.status {
	case .Ok:
		if lr.legacy_model != .None && lr.invalid_context_range {
			set_status(app, TEXT_STATUS_LEGACY_AND_BAD)
		} else if lr.legacy_model != .None {
			set_status(app, TEXT_STATUS_LEGACY)
		} else if lr.invalid_context_range {
			set_status(app, TEXT_STATUS_BAD_CTX)
		} else if lr.invalid_keys {
			set_status(app, TEXT_STATUS_BAD_KEYS)
		} else {
			set_status(app, TEXT_STATUS_LOADED)
		}
	case .Not_Found:
		set_status(app, TEXT_STATUS_DEFAULTS)
	case .Broken:
		set_status(app, TEXT_STATUS_BROKEN)
	}

	if cfg.has_system_hotkeys_override {
		app.system_hotkeys = cfg.system_hotkeys_override
		app.system_hotkey_count = clamp(cfg.system_hotkey_count_override, 0, len(app.system_hotkeys))
	} else if !cfg.unattended {
		app.system_hotkeys, app.system_hotkey_count = load_macos_input_source_hotkeys(allocator)
	}

	// Inspect user dictionary sources (macOS user dictionary count + dictionary.toml status/count).
	// Never reads real macOS user dictionary in unattended/test mode (requires explicit interactive
	// opt-in `read_system_user_dict` AND `!ODIN_TEST`); never keeps or logs dictionary contents.
	macos_raw: []engine.User_Dict_Input_Entry = nil
	if !cfg.has_user_dict_override && !cfg.unattended && cfg.read_system_user_dict {
		macos_raw = read_macos_user_dict_entries(allocator)
	}
	defer free_macos_user_dict_entries(macos_raw, allocator)

	ud_reader: engine.User_Dict_TOML_Reader = dicttoml.read
	if cfg.has_user_dict_reader_override {
		ud_reader = cfg.user_dict_reader_override
	}
	ud_tmp, ud_fstatus, _, ud_err := engine.user_dict_load_combined(
		app.paths.dictionary_file,
		ud_reader,
		macos_raw,
		1,
		allocator,
	)
	if ud_err == .None {
		app.user_dict_file_status = ud_fstatus
		if cfg.has_user_dict_override {
			app.macos_user_dict_count = max(cfg.macos_user_dict_count_override, 0)
		} else {
			app.macos_user_dict_count = ud_tmp.macos_entry_count
		}
		engine.user_dict_destroy(&ud_tmp)
	} else if cfg.has_user_dict_override {
		app.macos_user_dict_count = max(cfg.macos_user_dict_count_override, 0)
	}

	// Load model catalogue from models.json, hiding retired legacy models from the Models page
	// while keeping synthetic test manifests intact.
	entries, mok := model_fetch.load_all_models(app.config.manifest_path, allocator)
	if mok {
		count := 0
		for i in 0 ..< len(entries) {
			if _, is_legacy := settings.parse_legacy_model(entries[i].name); is_legacy {
				model_fetch.destroy_model_entry(&entries[i], allocator)
				continue
			}
			if count < MAX_MODELS {
				app.models[count] = Model_View{
					entry = entries[i],
					size  = model_fetch.total_download_size(entries[i]),
					url   = model_fetch.source_url(entries[i], app.config.base_url, allocator),
				}
				count += 1
			} else {
				model_fetch.destroy_model_entry(&entries[i], allocator)
			}
		}
		delete(entries, allocator)
		app.model_count = count
		refresh_installed_flags(app)
	} else {
		app.manifest_error = true
	}

	_ = sync_external_download(app)

	app.dirty = true
	if !app_rebuild_scene(app) {
		return false
	}

	published = true
	return true
}

app_destroy :: proc(app: ^App) {
	if app == nil {
		return
	}
	download_set_waker(&app.downloads, nil)
	check_set_waker(&app.check, nil)
	if app.poll_timer_active {
		_ = window.timer_release(&app.poll_timer)
		app.poll_timer_active = false
	}
	if app.check_slot_ready {
		_, _ = tf.slot_show(&app.check_slot, nil)
		_ = tf.slot_destroy(&app.check_slot)
		app.check_slot_ready = false
	}
	check_destroy(&app.check)
	setup_page_destroy(app)
	if app.check_field_ready {
		_ = tf.destroy(&app.check_field)
		app.check_field_ready = false
	}
	download_shutdown(&app.downloads)
	if app.waker_active {
		_ = window.waker_release(&app.waker)
		app.waker_active = false
	}
	reset_clean_preview(app, clear_msg = true)
	clear_labels(app)
	delete(app.labels)
	delete(app.label_strings)
	for i in 0 ..< app.font_count {
		gtext.font_destroy(&app.fonts[i].font)
	}
	app.font_count = 0
	if app.scene_ready {
		ui.window_close(&app.scene)
		app.scene_ready = false
	}
	for i in 0 ..< app.model_count {
		model_fetch.destroy_model_entry(&app.models[i].entry, app.allocator)
		delete(app.models[i].url, app.allocator)
	}
	app.model_count = 0
	if len(app.status_msg) > 0 {
		delete(app.status_msg, app.allocator)
		app.status_msg = ""
	}
	if len(app.keys_msg) > 0 {
		delete(app.keys_msg, app.allocator)
		app.keys_msg = ""
	}
	settings.destroy_paths(&app.paths, app.allocator)
	app^ = {}
}

// Tabs of one width while they fit, otherwise as wide as their labels need. Returns the right edge.
@(private = "file")
draw_tabs :: proc(app: ^App, w: f32) -> f32 {
	Tab :: struct {
		id:    ui.ID,
		page:  Page,
		label: string,
	}
	tabs := [?]Tab{
		{ID_TAB_SETTINGS, .Settings, TEXT_TAB_SETTINGS},
		{ID_TAB_KEYS, .Keys, TEXT_TAB_KEYS},
		{ID_TAB_MODELS, .Models, TEXT_TAB_MODELS},
		{ID_TAB_CHECK, .Check, TEXT_TAB_CHECK},
		{ID_TAB_SETUP, .Setup, TEXT_TAB_SETUP},
	}
	n := f32(len(tabs))
	pad, gap, tab_w := f32(16), f32(8), f32(96)
	compact := pad * 2 + gap * (n - 1) + tab_w * n > w
	extra: f32
	if compact {
		pad, gap = 12, 6
		labels_w: f32
		for tab in tabs {
			labels_w += f32(measure_ui_text_width(app, tab.label, BAR_COMPACT_PT))
		}
		extra = max((w - pad * 2 - gap * (n - 1) - labels_w) / n, 11)
	}
	x := pad
	for tab in tabs {
		if compact {
			tab_w = f32(measure_ui_text_width(app, tab.label, BAR_COMPACT_PT)) + min(extra, 40)
		}
		draw_bar_button(app, tab.id, ui.Rect{x, 9, tab_w, 30}, tab.label, app.page == tab.page, compact)
		x += tab_w + gap
	}
	return x - gap
}

@(private = "file")
rebuild_scene_pass :: proc(app: ^App) -> (content_h: f64, ok: bool) {
	w := f32(max(app.width, 1.0))
	h := f32(max(app.height, 1.0))

	clear_labels(app)
	app.control_count = 0

	if ui.begin_frame(&app.scene, ui.Rect{0, 0, w, h}) != .None {
		return 0, false
	}

	_ = ui.add_decoration(&app.scene, ui.Rect{0, 0, w, h}, .Ordinary, COLOR_BG)

	scroll := f32(app.scroll_y[app.page])
	switch app.page {
	case .Settings:
		content_h = build_settings_page(app, w, h, scroll)
	case .Keys:
		content_h = build_keys_page(app, w, h, scroll)
	case .Models:
		content_h = build_models_page(app, w, h, scroll)
	case .Check:
		content_h = build_check_page(app, w, h, scroll)
	case .Setup:
		content_h = build_setup_page(app, w, h, scroll)
	}
	app.content_height[app.page] = content_h

	draw_scrollbar(app, w, h, content_h)

	// Top tab bar drawn last so it always stays crisply above scrolled content.
	_ = ui.add_decoration(&app.scene, ui.Rect{0, 0, w, f32(TOP_BAR_HEIGHT)}, .Ordinary, COLOR_BAR)
	_ = ui.add_decoration(&app.scene, ui.Rect{0, f32(TOP_BAR_HEIGHT) - 1, w, 1}, .Ordinary, COLOR_BORDER)

	tabs_right := draw_tabs(app, w)
	if app.dl_snap.active && w - 150 >= tabs_right + 12 {
		push_label(app, TEXT_TOP_DOWNLOADING, 11.5, COLOR_ACCENT, f64(w) - 150, 16, 138, 20)
	}

	_, cerr := ui.commit_frame(&app.scene)
	if cerr != .None {
		return 0, false
	}
	return content_h, true
}

app_rebuild_scene :: proc(app: ^App) -> bool {
	if app == nil || !app.scene_ready {
		return false
	}
	_, ok := rebuild_scene_pass(app)
	if !ok {
		return false
	}
	max_sc := app_max_scroll(app)
	clamped := clamp(app.scroll_y[app.page], 0.0, max_sc)
	if clamped != app.scroll_y[app.page] {
		app.scroll_y[app.page] = clamped
		if _, ok2 := rebuild_scene_pass(app); !ok2 {
			return false
		}
	}
	app.generation += 1
	app.dirty = false
	return true
}

@(private)
save_settings :: proc(app: ^App, want: settings.Settings, changed: settings.Fields) {
	merged, err := settings.save_fields(app.paths.settings_file, want, changed, app.allocator)
	app.save_error = err
	if err == .None {
		app.cfg = merged
		app.load_status = .Ok
		app.legacy_model = .None
		app.invalid_context_range = false
		if .Keys in changed {
			app.invalid_keys = false
		}
		set_status(app, TEXT_STATUS_SAVED)
	} else {
		set_status(app, TEXT_STATUS_SAVE_FAILED)
	}
}

@(private = "file")
is_cancel_id :: proc "contextless" (id: ui.ID, model_count: int) -> (int, bool) {
	raw_id := u64(id)
	base := u64(ID_MODEL_CANCEL_BASE)
	if raw_id >= base && raw_id < base + u64(model_count) {
		return int(raw_id - base), true
	}
	return -1, false
}

@(private = "file")
is_download_id :: proc "contextless" (id: ui.ID, model_count: int) -> (int, bool) {
	raw_id := u64(id)
	base := u64(ID_MODEL_ACTION_BASE)
	if raw_id >= base && raw_id < base + u64(model_count) {
		return int(raw_id - base), true
	}
	return -1, false
}

@(private = "file")
is_delete_model_id :: proc "contextless" (id: ui.ID, model_count: int) -> (int, bool) {
	raw_id := u64(id)
	base := u64(ID_MODEL_DELETE_BASE)
	if raw_id >= base && raw_id < base + u64(model_count) {
		return int(raw_id - base), true
	}
	return -1, false
}

@(private)
find_model_index_by_name :: proc(app: ^App, name: string) -> int {
	if app == nil || len(name) == 0 {
		return -1
	}
	for i in 0 ..< app.model_count {
		if app.models[i].entry.name == name {
			return i
		}
	}
	return -1
}

// Looks at the files and at downloads of other processes again.
@(private)
app_reread_models :: proc(app: ^App) {
	refresh_installed_flags(app)
	if !app.dl_snap.active || app.dl_snap.external {
		_ = sync_external_download(app)
	}
}

@(private = "file")
sync_external_download :: proc(app: ^App) -> bool {
	if app == nil {
		return false
	}
	ext := model_fetch.read_active_download(app.paths.models_dir, app.allocator)
	if !ext.active {
		if app.ext_dl_was_active {
			app.ext_dl_was_active = false
			app.ext_dl_last_pct = -1
			app.ext_dl_last_stage = .Idle
			app.ext_dl_last_model = -1
			if app.dl_snap.external {
				app.dl_snap.active = false
				app.dl_snap.external = false
				app.dl_snap.stage = .Idle
			}
			refresh_installed_flags(app)
			return true
		}
		return false
	}

	mname := model_fetch.active_download_model(&ext)
	idx := find_model_index_by_name(app, mname)
	if idx < 0 {
		return false
	}

	changed := !app.ext_dl_was_active ||
		ext.percent != app.ext_dl_last_pct ||
		ext.stage != app.ext_dl_last_stage ||
		idx != app.ext_dl_last_model

	app.ext_dl_was_active = true
	app.ext_dl_last_pct = ext.percent
	app.ext_dl_last_stage = ext.stage
	app.ext_dl_last_model = idx

	snap := Download_Snapshot{
		active             = true,
		external           = true,
		external_token_buf = ext.token_buf,
		external_token_len = ext.token_len,
		download_id        = 0,
		model_index        = idx,
		model_name_buf     = ext.model_buf,
		model_name_len     = ext.model_len,
		stage              = ext.stage,
		file_index         = ext.file_index,
		file_count         = ext.file_count,
		file_name_buf      = ext.file_name_buf,
		file_name_len      = ext.file_name_len,
		bytes_done         = ext.bytes_done,
		bytes_total        = ext.bytes_total,
		fraction           = ext.fraction,
		version            = app.last_dl_version,
	}
	app.dl_snap = snap
	return changed
}

@(private = "file")
confirm_model_delete :: proc(app: ^App) {
	if app == nil || app.dl_snap.active {
		return
	}
	idx := app.delete_confirm_idx
	app.delete_confirm_idx = -1
	if idx < 0 || idx >= app.model_count {
		return
	}
	mv := &app.models[idx]
	res := model_fetch.delete_installed_model(
		app.paths.models_dir,
		app.config.manifest_path,
		mv.entry.name,
		app.allocator,
	)
	defer model_fetch.destroy_clean_delete_result(&res)
	refresh_installed_flags(app)
	if res.ok {
		del_h := model_fetch.format_clean_bytes(res.deleted_bytes, app.allocator)
		defer delete(del_h, app.allocator)
		msg := fmt.aprintf(TEXT_MODEL_DELETED_FMT, mv.entry.name, del_h, allocator = app.allocator)
		set_clean_msg(app, msg, is_error = false)
		delete(msg, app.allocator)
	} else if len(res.failures) > 0 {
		fail_ja := localize_clean_error(res.failures[0].err_msg, app.allocator)
		defer delete(fail_ja, app.allocator)
		msg := fmt.aprintf(TEXT_MODEL_DELETE_FAIL_FMT, mv.entry.name, fail_ja, allocator = app.allocator)
		set_clean_msg(app, msg, is_error = true)
		delete(msg, app.allocator)
	} else {
		set_clean_msg(app, TEXT_CLEAN_FAILED, is_error = true)
	}
}

@(private = "file")
is_check_apply_one_id :: proc "contextless" (id: ui.ID, count: int) -> (int, bool) {
	raw_id := u64(id)
	base := u64(ID_CHECK_APPLY_ONE_BASE)
	if raw_id >= base && raw_id < base + u64(count) {
		return int(raw_id - base), true
	}
	return -1, false
}

@(private = "file")
is_check_alt_id :: proc "contextless" (id: ui.ID, count: int) -> (finding_idx: int, alt_idx: int, ok: bool) {
	raw_id := u64(id)
	base := u64(ID_CHECK_ALT_BASE)
	if raw_id >= base && raw_id < base + u64(count) * 8 {
		off := int(raw_id - base)
		return off / 8, off % 8, true
	}
	return -1, -1, false
}

@(private = "file")
is_check_row_id :: proc "contextless" (id: ui.ID, count: int) -> (int, bool) {
	raw_id := u64(id)
	base := u64(ID_CHECK_ROW_BASE)
	if raw_id >= base && raw_id < base + u64(count) {
		return int(raw_id - base), true
	}
	return -1, false
}

@(private = "file")
activate_control :: proc(app: ^App, id: ui.ID) {
	switch id {
	case ID_TAB_SETTINGS:
		keys_cancel_recording(app, show_note = false)
		app.delete_confirm_idx = -1
		app.page = .Settings
		sync_check_slot(app)
		app_sync_check_timer(app)
		app.dirty = true
	case ID_TAB_KEYS:
		app.delete_confirm_idx = -1
		app.page = .Keys
		sync_check_slot(app)
		app_sync_check_timer(app)
		app.dirty = true
	case ID_TAB_MODELS:
		keys_cancel_recording(app, show_note = false)
		app.page = .Models
		sync_check_slot(app)
		app_reread_models(app)
		app_sync_check_timer(app)
		app.dirty = true
	case ID_TAB_SETUP:
		keys_cancel_recording(app, show_note = false)
		app.delete_confirm_idx = -1
		app.page = .Setup
		sync_check_slot(app)
		app_setup_refresh(app)
		app_sync_check_timer(app)
	case ID_SETUP_START_APP:
		app_setup_begin(app, .Start_App)
	case ID_SETUP_ADD_ROMAJI:
		app_setup_begin(app, .Add_Romaji)
	case ID_SETUP_ADD_KANA:
		app_setup_begin(app, .Add_Kana)
	case ID_SETUP_OPEN_SETTINGS:
		app_setup_begin(app, .Open_Settings)
	case ID_TAB_CHECK:
		keys_cancel_recording(app, show_note = false)
		app.delete_confirm_idx = -1
		app.page = .Check
		sync_check_slot(app)
		check_sync_model(app)
		app_sync_check_timer(app)
		app.dirty = true
	case ID_TOGGLE_LIVE:
		want := app.cfg
		want.live = !want.live
		save_settings(app, want, {.Live})
		app.dirty = true
	case ID_TOGGLE_AUTO_DOWNLOAD:
		want := app.cfg
		want.auto_download_model = !want.auto_download_model
		save_settings(app, want, {.Auto_Download_Model})
		app.dirty = true
	case ID_MODEL_GENMAI_90M:
		want := app.cfg
		want.model = .Genmai_90M
		save_settings(app, want, {.Model})
		reset_clean_preview(app)
		check_sync_model(app)
		app.dirty = true
	case ID_MODEL_GENMAI_310M:
		want := app.cfg
		want.model = .Genmai_310M
		save_settings(app, want, {.Model})
		reset_clean_preview(app)
		check_sync_model(app)
		app.dirty = true
	case ID_MODEL_NONE:
		want := app.cfg
		want.model = .None
		save_settings(app, want, {.Model})
		reset_clean_preview(app)
		check_sync_model(app)
		app.dirty = true
	case ID_TOGGLE_CONTEXT:
		want := app.cfg
		want.use_context = !want.use_context
		save_settings(app, want, {.Context})
		app.dirty = true
	case ID_CTX_RANGE_20, ID_CTX_RANGE_40, ID_CTX_RANGE_80, ID_CTX_RANGE_200,
	     ID_CTX_RANGE_LINE, ID_CTX_RANGE_DEC10, ID_CTX_RANGE_DEC1, ID_CTX_RANGE_INC1, ID_CTX_RANGE_INC10:
		want := app.cfg
		want.context_range = next_context_range_for_control(app.cfg.context_range, id)
		save_settings(app, want, {.Context_Range})
		app.dirty = true
	case ID_PUNCT_KUTEN_TOUTEN,
	     ID_PUNCT_COMMA_PERIOD,
	     ID_PUNCT_KUTEN_PERIOD,
	     ID_PUNCT_COMMA_TOUTEN,
	     ID_PUNCT_ASCII_COMMA_TOUTEN,
	     ID_PUNCT_ASCII_COMMA_PERIOD,
	     ID_PUNCT_KUTEN_ASCII_PERIOD,
	     ID_PUNCT_COMMA_ASCII_PERIOD,
	     ID_PUNCT_ASCII_COMMA_ASCII_PERIOD:
		want := app.cfg
		want.punctuation = settings.Punctuation(id - ID_PUNCT_KUTEN_TOUTEN)
		save_settings(app, want, {.Punctuation})
		app.dirty = true
	case ID_LATIN_KEYS_EVENT:
		want := app.cfg
		want.latin_keys = .Event
		save_settings(app, want, {.Latin_Keys})
		app.dirty = true
	case ID_LATIN_KEYS_US:
		want := app.cfg
		want.latin_keys = .US
		save_settings(app, want, {.Latin_Keys})
		app.dirty = true
	case ID_TOGGLE_SPACE_AFTER_ENGLISH:
		want := app.cfg
		want.space_after_english = !want.space_after_english
		save_settings(app, want, {.Space_After_English})
		app.dirty = true
	case ID_TOGGLE_PREDICT:
		want := app.cfg
		want.predict = !want.predict
		save_settings(app, want, {.Predict})
		app.dirty = true
	case ID_REVEAL_USER_DICT_FILE:
		if app.user_dict_file_status.file_exists && len(app.paths.dictionary_file) > 0 {
			ok := false
			if app.config.reveal_in_finder_hook != nil {
				ok = app.config.reveal_in_finder_hook(app.paths.dictionary_file, app.config.reveal_in_finder_user)
			} else if !app.config.unattended {
				ok = reveal_file_in_finder(app.paths.dictionary_file)
			}
			if !ok {
				set_status(app, TEXT_STATUS_UD_REVEAL_FAILED)
			}
		}
		app.dirty = true
	case ID_TOGGLE_LEARN_CHOICES:
		want := app.cfg
		want.learn_choices = !want.learn_choices
		save_settings(app, want, {.Learn_Choices})
		app.dirty = true
	case ID_CHOICES_DELETE_ASK:
		app.choices_delete_confirm = true
		app.dirty = true
	case ID_CHOICES_DELETE_CANCEL:
		app.choices_delete_confirm = false
		app.dirty = true
	case ID_CHOICES_DELETE_CONFIRM:
		app.choices_delete_confirm = false
		derr := settings.delete_choice_record(app.paths.choices_key, app.paths.choices_file, app.allocator)
		app.save_error = derr
		if derr == .None {
			set_status(app, TEXT_SETTINGS_CHOICES_DELETED)
		} else {
			set_status(app, TEXT_SETTINGS_CHOICES_DELETE_FAILED)
		}
		app.dirty = true
	case ID_KEYS_RESET:
		keys_reset_defaults(app)
	case ID_KEYS_RECORD_CANCEL:
		keys_cancel_recording(app, show_note = true)
	case ID_MODEL_CLEAN_SCAN:
		start_clean_preview(app)
		app.dirty = true
	case ID_MODEL_CLEAN_CONFIRM:
		confirm_clean_delete(app)
		app.dirty = true
	case ID_MODEL_CLEAN_CANCEL:
		reset_clean_preview(app)
		set_clean_msg(app, TEXT_CLEAN_CANCELLED, is_error = false)
		app.dirty = true
	case ID_MODEL_DELETE_CONFIRM:
		confirm_model_delete(app)
		app.dirty = true
	case ID_MODEL_DELETE_CANCEL:
		app.delete_confirm_idx = -1
		app.dirty = true
	case ID_CHECK_PASTE:
		check_paste_from_clipboard(app)
		app.dirty = true
	case ID_CHECK_RUN:
		check_start_run(app)
		app.dirty = true
	case ID_CHECK_CANCEL:
		check_cancel_run(app)
		app.dirty = true
	case ID_CHECK_APPLY_ALL:
		_ = check_apply_all_eligible(app)
		app.dirty = true
	case ID_CHECK_REVERT:
		_ = check_revert_all(app)
		app.dirty = true
	case ID_CHECK_COPY:
		_ = check_copy_result(app)
		app.dirty = true
	case ID_CHECK_CLEAR:
		check_clear_text(app)
		app.dirty = true
	case ID_CHECK_FIELD:
		sync_check_slot(app)
		app.dirty = true
	case:
		// LP13: Cancel and Download are distinct control IDs. Cancel NEVER starts a download.
		if idx, is_cancel := is_cancel_id(id, app.model_count); is_cancel {
			if app.dl_snap.active && app.dl_snap.model_index == idx &&
			   (app.pressed_dl_id == 0 || app.dl_snap.download_id == app.pressed_dl_id) {
				// Persist auto_download_model = false BEFORE signalling cancel so when
				// konbu-model exits FETCH_EXIT_CANCELLED, konbu always reads false from disk
				// (even if in-memory app.cfg was stale relative to settings.json).
				want := app.cfg
				want.auto_download_model = false
				save_settings(app, want, {.Auto_Download_Model})

				if app.dl_snap.external {
					_ = model_fetch.request_cancel_active_download(
						app.paths.models_dir,
						snapshot_external_token(&app.dl_snap),
						app.allocator,
					)
				} else {
					download_cancel(&app.downloads)
				}
			}
			app.dirty = true
		} else if del_idx, is_del := is_delete_model_id(id, app.model_count); is_del {
			if !app.dl_snap.active {
				reset_clean_preview(app)
				app.delete_confirm_idx = del_idx
			}
			app.dirty = true
		} else if dl_idx, is_dl := is_download_id(id, app.model_count); is_dl {
			if !app.dl_snap.active {
				app.delete_confirm_idx = -1
				reset_clean_preview(app)
				mv := &app.models[dl_idx]
				_ = download_start(&app.downloads, Download_Request{
					model_index     = dl_idx,
					model_name      = mv.entry.name,
					out_dir         = app.paths.models_dir,
					manifest_path   = app.config.manifest_path,
					base_url        = app.config.base_url,
					config_override = app.config.config_override,
					progress_hook   = app.config.progress_hook,
					progress_user   = app.config.progress_user,
				})
				// S11a L1: poll regardless of started (captures start failure and fast completion).
				app.dl_snap = download_poll(&app.downloads)
				app.last_dl_version = app.dl_snap.version
				if app.dl_snap.just_finished {
					refresh_installed_flags(app)
				}
			}
			app.dirty = true
		} else if f_idx, is_apply := is_check_apply_one_id(id, len(app.check.findings)); is_apply {
			_ = check_apply_one(app, f_idx)
			app.dirty = true
		} else if fa_idx, alt_idx, is_alt := is_check_alt_id(id, len(app.check.findings)); is_alt {
			_ = check_select_alt(app, fa_idx, alt_idx)
			app.dirty = true
		} else if row_idx, is_row := is_check_row_id(id, len(app.check.findings)); is_row {
			if app.check.fix.phase == .Showing && row_idx >= 0 && row_idx < int(app.check.fix.count) {
				app.check.fix.cursor = u8(row_idx)
				app.dirty = true
			}
		} else if add_act, is_kadd := is_keys_add_id(id); is_kadd {
			keys_start_add(app, add_act)
		} else if chg_act, chg_slot, is_kchg := is_keys_change_id(id); is_kchg {
			keys_start_change(app, chg_act, chg_slot)
		} else if rem_act, rem_slot, is_krem := is_keys_remove_id(id); is_krem {
			keys_remove_chord(app, rem_act, rem_slot)
		}
	}
}

@(private = "file")
apply_scrollbar_y :: proc(app: ^App, py: f64) {
	tr := app.scrollbar_rect
	if tr.height <= 0 {
		return
	}
	max_sc := app_max_scroll(app)
	if max_sc <= 0 {
		return
	}
	frac := clamp((py - f64(tr.top)) / f64(tr.height), 0.0, 1.0)
	app.scroll_y[app.page] = frac * max_sc
	app.dirty = true
}

@(private = "file")
on_ui_effect :: proc(user: rawptr, w: ^ui.Window, e: ui.Effect) {
	app := (^App)(user)
	if app == nil {
		return
	}
	#partial switch e.kind {
	case .Move:
		if app.hover_id != e.id {
			app.hover_id = e.id
			app.dirty = true
		}
	case .Down:
		changed := app.pressed_id != e.id
		app.pressed_id = e.id
		if _, is_cancel := is_cancel_id(e.id, app.model_count); is_cancel {
			app.pressed_dl_id = app.dl_snap.download_id
		} else {
			app.pressed_dl_id = 0
		}
		if e.id == ID_SCROLLBAR_TRACK {
			app.scrollbar_dragging = true
			apply_scrollbar_y(app, f64(e.point.y))
			changed = true
		} else if e.id == ID_CHECK_FIELD && app.page == .Check && app.check_field_ready {
			sync_check_slot(app)
			app.check_field_drag = true
			_ = tf.press(&app.check_field, f64(e.point.x), f64(e.point.y), false)
			changed = true
		}
		if changed {
			app.dirty = true
		}
	case .Up:
		changed := app.scrollbar_dragging || app.check_field_drag || app.pressed_id != ui.NO_ID
		if app.scrollbar_dragging {
			app.scrollbar_dragging = false
		} else if app.check_field_drag {
			app.check_field_drag = false
			tf.release(&app.check_field)
		} else if app.pressed_id == e.id && e.id != ui.NO_ID {
			pick := ui.window_pick(w, e.point)
			if pick.kind == .Target && pick.id == e.id {
				app.clicks_handled += 1
				activate_control(app, e.id)
			}
		}
		app.pressed_id = ui.NO_ID
		app.pressed_dl_id = 0
		if changed {
			app.dirty = true
		}
	case .Cancel:
		changed := app.scrollbar_dragging || app.check_field_drag || app.pressed_id != ui.NO_ID
		app.scrollbar_dragging = false
		if app.check_field_drag {
			app.check_field_drag = false
			tf.release(&app.check_field)
		}
		app.pressed_id = ui.NO_ID
		app.pressed_dl_id = 0
		if changed {
			app.dirty = true
		}
	}
}

app_handle_pointer :: proc(app: ^App, e: window.Pointer) {
	if app == nil || !app.scene_ready {
		return
	}
	if e.kind == .Drag && app.scrollbar_dragging {
		apply_scrollbar_y(app, e.y)
		if app.dirty {
			_ = app_rebuild_scene(app)
			if app.win != nil {
				window.request_display(app.win)
			}
		}
		return
	}
	if e.kind == .Drag && app.check_field_drag && app.check_field_ready {
		if tf.drag(&app.check_field, e.x, e.y) {
			app.dirty = true
			_ = app_rebuild_scene(app)
			if app.win != nil {
				window.request_display(app.win)
			}
		}
		return
	}
	pt := ui.Point{f32(e.x), f32(e.y)}
	fx: ui.Effects
	deliver := true
	switch e.kind {
	case .Enter, .Move, .Drag:
		fx = ui.input_move(&app.scene, pt)
		if (e.kind == .Enter || e.kind == .Move) && app.hover_id != ui.NO_ID {
			if ui.window_pick(&app.scene, pt).kind != .Target {
				app.hover_id = ui.NO_ID
				app.dirty = true
			}
		}
	case .Leave:
		deliver = false
		if app.hover_id != ui.NO_ID {
			app.hover_id = ui.NO_ID
			app.dirty = true
		}
	case .Down:
		fx = ui.input_down(&app.scene, pt)
	case .Up:
		fx = ui.input_up(&app.scene, pt)
	}
	if deliver {
		ui.deliver(&app.scene, fx, on_ui_effect, app)
	}
	if app.dirty {
		_ = app_rebuild_scene(app)
		if app.win != nil {
			window.request_display(app.win)
		}
	}
}

app_handle_scroll :: proc(app: ^App, e: window.Scroll) {
	if app == nil || !app.scene_ready {
		return
	}
	max_sc := app_max_scroll(app)
	if max_sc <= 0 {
		return
	}
	// macOS scrollingDeltaY is negative when scrolling down toward later content.
	delta := -e.dy if e.precise else -e.dy * 24.0
	next := clamp(app.scroll_y[app.page] + delta, 0.0, max_sc)
	if next != app.scroll_y[app.page] {
		app.scroll_y[app.page] = next
		app.dirty = true
		_ = app_rebuild_scene(app)
		if app.win != nil {
			window.request_display(app.win)
		}
	}
}

app_handle_key :: proc(app: ^App, e: window.Key) -> bool {
	if app == nil || e.kind != .Down {
		return false
	}
	if app.page == .Keys && app.keys_recording {
		return keys_handle_key(app, e)
	}
	if .Command in e.modifiers && (e.key_code == window.KEY_W || e.key_code == window.KEY_Q) {
		if app.win != nil {
			window.request_close(app.win)
		}
		return true
	}
	view_h := max(app.height - TOP_BAR_HEIGHT, 80.0)
	max_sc := app_max_scroll(app)
	switch e.key_code {
	case window.KEY_1:
		activate_control(app, ID_TAB_SETTINGS)
	case window.KEY_2:
		activate_control(app, ID_TAB_KEYS)
	case window.KEY_3:
		activate_control(app, ID_TAB_MODELS)
	case window.KEY_4:
		activate_control(app, ID_TAB_CHECK)
	case window.KEY_5:
		activate_control(app, ID_TAB_SETUP)
	case window.KEY_DOWN:
		if app.page == .Check && app.check.fix.phase == .Showing && app.check.fix.count > 0 {
			_ = fix.move(&app.check.fix, .Next)
			app.dirty = true
		} else {
			app.scroll_y[app.page] = clamp(app.scroll_y[app.page] + 40.0, 0.0, max_sc)
			app.dirty = true
		}
	case window.KEY_UP:
		if app.page == .Check && app.check.fix.phase == .Showing && app.check.fix.count > 0 {
			_ = fix.move(&app.check.fix, .Prev)
			app.dirty = true
		} else {
			app.scroll_y[app.page] = clamp(app.scroll_y[app.page] - 40.0, 0.0, max_sc)
			app.dirty = true
		}
	case window.KEY_RIGHT:
		if app.page == .Check && app.check.fix.phase == .Showing && int(app.check.fix.cursor) < len(app.check.findings) {
			ci := int(app.check.fix.cursor)
			n_alts := len(app.check.findings[ci].finding.alternatives)
			if n_alts > 1 {
				next_alt := (app.check.findings[ci].chosen_alt + 1) % n_alts
				_ = check_select_alt(app, ci, next_alt)
				app.dirty = true
			}
		} else {
			return false
		}
	case window.KEY_LEFT:
		if app.page == .Check && app.check.fix.phase == .Showing && int(app.check.fix.cursor) < len(app.check.findings) {
			ci := int(app.check.fix.cursor)
			n_alts := len(app.check.findings[ci].finding.alternatives)
			if n_alts > 1 {
				prev_alt := (app.check.findings[ci].chosen_alt + n_alts - 1) % n_alts
				_ = check_select_alt(app, ci, prev_alt)
				app.dirty = true
			}
		} else {
			return false
		}
	case window.KEY_RETURN:
		if app.page == .Check && app.check.fix.phase == .Showing && app.check.fix.count > 0 {
			_ = check_apply_one(app, int(app.check.fix.cursor))
			app.dirty = true
		} else {
			return false
		}
	case window.KEY_ESCAPE:
		if app.page == .Check && app.check.fix.phase == .Checking {
			check_cancel_run(app)
			app.dirty = true
		} else {
			return false
		}
	case window.KEY_PAGE_DOWN:
		app.scroll_y[app.page] = clamp(app.scroll_y[app.page] + view_h * 0.85, 0.0, max_sc)
		app.dirty = true
	case window.KEY_PAGE_UP:
		app.scroll_y[app.page] = clamp(app.scroll_y[app.page] - view_h * 0.85, 0.0, max_sc)
		app.dirty = true
	case window.KEY_HOME:
		app.scroll_y[app.page] = 0.0
		app.dirty = true
	case window.KEY_END:
		app.scroll_y[app.page] = max_sc
		app.dirty = true
	case:
		return false
	}
	if app.dirty {
		_ = app_rebuild_scene(app)
		if app.win != nil {
			window.request_display(app.win)
		}
	}
	return true
}

// app_click_control simulates a pointer down+up at the center of `id` through the exact
// production pointer handler and gekko ui hit-test pipeline.
app_click_control :: proc(app: ^App, id: ui.ID) -> bool {
	r, ok := app_control_rect(app, id)
	if !ok {
		return false
	}
	cx := f64(r.left) + f64(r.width) * 0.5
	cy := f64(r.top) + f64(r.height) * 0.5
	app_handle_pointer(app, window.Pointer{kind = .Down, x = cx, y = cy, click_count = 1})
	app_handle_pointer(app, window.Pointer{kind = .Up, x = cx, y = cy, click_count = 1})
	return true
}

app_poll_download :: proc(app: ^App) -> bool {
	if app == nil {
		return false
	}
	snap := download_poll(&app.downloads)
	local_changed := snap.version != app.last_dl_version || snap.just_finished
	changed := local_changed
	if snap.active || snap.just_finished {
		app.dl_snap = snap
		app.ext_dl_was_active = false
	} else {
		ext_changed := sync_external_download(app)
		if !app.ext_dl_was_active && local_changed {
			app.dl_snap = snap
		}
		if ext_changed {
			changed = true
		}
	}
	if _, is_cancel := is_cancel_id(app.pressed_id, app.model_count); is_cancel {
		if !app.dl_snap.active || (app.pressed_dl_id != 0 && app.dl_snap.download_id != app.pressed_dl_id) {
			app.pressed_id = ui.NO_ID
			app.pressed_dl_id = 0
		}
	}
	if snap.just_finished {
		refresh_installed_flags(app)
	}
	if changed {
		app.last_dl_version = snap.version
		app.dirty = true
		_ = app_rebuild_scene(app)
		if app.win != nil {
			window.request_display(app.win)
		}
	}
	return changed
}

package imk

// Automatic background model download policy and state machine.
// Pure decision procedures (`decide_auto_download`, `auto_download_backoff_ns`,
// `parse_progress_line`) contain zero macOS calls and are table-tested directly.
// Platform calls sit behind `Auto_Download_Ops` so tests replace them cleanly.
// Zero logging (`core:fmt` / `core:log` are forbidden in `imk`, design 13).

import "base:runtime"
import "core:strings"
import "konbu:settings"

MIN_AUTO_DOWNLOAD_FREE_BYTES :: u64(2) * 1024 * 1024 * 1024 // 2 GiB

BACKOFF_STEP_1_NS   :: i64(1) * 60 * 1_000_000_000       // 1 minute
BACKOFF_STEP_2_NS   :: i64(5) * 60 * 1_000_000_000       // 5 minutes
BACKOFF_STEP_3_NS   :: i64(30) * 60 * 1_000_000_000      // 30 minutes
BACKOFF_STEP_MAX_NS :: i64(24) * 60 * 60 * 1_000_000_000 // 1 day
DISK_WAIT_RETRY_NS  :: i64(5) * 60 * 1_000_000_000       // 5 minutes
SWITCH_LOCK_WAIT_NS :: i64(500) * 1_000_000              // 500 ms while old stopped child releases lock

FETCH_EXIT_BUSY      :: i32(3)
FETCH_EXIT_CANCELLED :: i32(4)

Network_State :: enum u8 {
	Unknown,
	Ok,
	Offline,
	Expensive,
	Constrained,
}

Auto_Download_Phase :: enum u8 {
	Idle,
	Downloading,
	Waiting_Network,
	Waiting_Disk,
	Failed,
}

Download_Fail_Reason :: enum u8 {
	None,
	Network,
	Timeout,
	Verify,
	Disk,
	Convert,
	Not_Found,
	Spawn,
	Unknown,
}

Auto_Download_Decision :: enum u8 {
	Start,
	Skip_Disabled,
	Skip_Model_None,
	Skip_Settings_Broken,
	Skip_Already_Installed,
	Skip_User_Deleted,
	Skip_Already_Running,
	Skip_Other_Process,
	Wait_Network_Unknown,
	Wait_Network_Offline,
	Wait_Network_Expensive,
	Wait_Network_Constrained,
	Wait_Disk_Space,
	Wait_Backoff,
}

Auto_Download_Inputs :: struct {
	enabled:                   bool,
	auto_download_setting:     bool,
	settings_broken:           bool,
	model_choice:              settings.Model_Choice,
	weights_installed:         bool,
	user_deleted:              bool,
	child_running:             bool,
	other_process_downloading: bool,
	network:                   Network_State,
	has_free_disk:             bool,
	free_disk_bytes:           u64,
	min_free_bytes:            u64,
	now_ns:                    i64,
	next_retry_ns:             i64,
}

// Pure decision: should Konbu start an automatic background model download right now?
decide_auto_download :: proc "contextless" (inp: Auto_Download_Inputs) -> Auto_Download_Decision {
	if !inp.enabled {
		return .Skip_Disabled
	}
	if inp.settings_broken {
		return .Skip_Settings_Broken
	}
	if inp.model_choice == .None {
		return .Skip_Model_None
	}
	if !inp.auto_download_setting {
		return .Skip_Disabled
	}
	if inp.weights_installed {
		return .Skip_Already_Installed
	}
	if inp.user_deleted {
		return .Skip_User_Deleted
	}
	if inp.child_running {
		return .Skip_Already_Running
	}
	if inp.other_process_downloading {
		return .Skip_Other_Process
	}
	if inp.next_retry_ns > 0 && inp.now_ns < inp.next_retry_ns {
		return .Wait_Backoff
	}
	switch inp.network {
	case .Unknown:
		return .Wait_Network_Unknown
	case .Offline:
		return .Wait_Network_Offline
	case .Expensive:
		return .Wait_Network_Expensive
	case .Constrained:
		return .Wait_Network_Constrained
	case .Ok:
	}
	min_free := inp.min_free_bytes if inp.min_free_bytes > 0 else MIN_AUTO_DOWNLOAD_FREE_BYTES
	if inp.has_free_disk && inp.free_disk_bytes < min_free {
		return .Wait_Disk_Space
	}
	return .Start
}

// Pure backoff schedule after failures: 1 min, 5 min, 30 min, then once per day.
auto_download_backoff_ns :: proc "contextless" (failure_count: u32) -> i64 {
	switch failure_count {
	case 0:
		return 0
	case 1:
		return BACKOFF_STEP_1_NS
	case 2:
		return BACKOFF_STEP_2_NS
	case 3:
		return BACKOFF_STEP_3_NS
	case:
		return BACKOFF_STEP_MAX_NS
	}
}

Progress_Line_Kind :: enum u8 {
	Ignored,
	Progress,
	Done,
	Busy,
	Cancelled,
	Error,
}

Parsed_Progress_Line :: struct {
	kind:        Progress_Line_Kind,
	percent:     int,
	fail_reason: Download_Fail_Reason,
}

@(private = "file")
parse_uint_ascii :: proc "contextless" (s: string) -> (int, bool) {
	if len(s) == 0 {
		return 0, false
	}
	v := 0
	for i in 0 ..< len(s) {
		ch := s[i]
		if ch < '0' || ch > '9' {
			return 0, false
		}
		if v > 1_000_000 {
			return 1_000_000, true
		}
		v = v * 10 + int(ch - '0')
	}
	return v, true
}

@(private = "file")
next_space_token :: proc "contextless" (s: string, pos: ^int) -> (tok: string, ok: bool) {
	n := len(s)
	i := pos^
	for i < n && (s[i] == ' ' || s[i] == '\t') {
		i += 1
	}
	if i >= n {
		pos^ = n
		return "", false
	}
	start := i
	for i < n && s[i] != ' ' && s[i] != '\t' && s[i] != '\r' && s[i] != '\n' {
		i += 1
	}
	pos^ = i
	return s[start:i], true
}

parse_fail_reason_code :: proc "contextless" (code: string) -> Download_Fail_Reason {
	switch code {
	case "network":   return .Network
	case "timeout":   return .Timeout
	case "verify":    return .Verify
	case "disk":      return .Disk
	case "convert":   return .Convert
	case "not_found": return .Not_Found
	case "spawn":     return .Spawn
	}
	return .Unknown
}

// Pure parser for `konbu-model fetch --progress` stdout lines.
parse_progress_line :: proc "contextless" (line: string) -> Parsed_Progress_Line {
	trimmed := line
	for len(trimmed) > 0 && (trimmed[len(trimmed) - 1] == '\r' || trimmed[len(trimmed) - 1] == '\n') {
		trimmed = trimmed[:len(trimmed) - 1]
	}
	pos := 0
	head, ok := next_space_token(trimmed, &pos)
	if !ok {
		return {}
	}
	switch head {
	case "PROGRESS":
		// PROGRESS <stage> <pct> ...
		_, ok_st := next_space_token(trimmed, &pos)
		pct_tok, ok_pct := next_space_token(trimmed, &pos)
		if !ok_st || !ok_pct {
			return {}
		}
		pct, valid := parse_uint_ascii(pct_tok)
		if !valid {
			return {}
		}
		return Parsed_Progress_Line{
			kind    = .Progress,
			percent = clamp(pct, 0, 100),
		}
	case "DONE":
		return Parsed_Progress_Line{kind = .Done, percent = 100}
	case "BUSY":
		return Parsed_Progress_Line{kind = .Busy}
	case "CANCELLED":
		return Parsed_Progress_Line{kind = .Cancelled}
	case "ERROR":
		code_tok, ok_code := next_space_token(trimmed, &pos)
		reason := parse_fail_reason_code(code_tok) if ok_code else .Unknown
		return Parsed_Progress_Line{
			kind        = .Error,
			fail_reason = reason,
		}
	}
	return {}
}

// Replaceable OS hooks for automatic background model download.
// Nil entries fall back to the default macOS implementations in `auto_download_darwin.odin`.
Auto_Download_Ops :: struct {
	user: rawptr,

	start_net_monitor: proc(
		user: rawptr,
		host: ^Auto_Download_Host,
		cb: proc(host: ^Auto_Download_Host, state: Network_State),
	) -> rawptr,
	stop_net_monitor: proc(user: rawptr, handle: rawptr),

	free_disk_bytes: proc(user: rawptr, path: string) -> (u64, bool),

	spawn_fetch: proc(
		user: rawptr,
		host: ^Auto_Download_Host,
		exe_path: string,
		model_name: string,
		models_dir: string,
		manifest_path: string,
		on_line: proc(host: ^Auto_Download_Host, line: string),
		on_exit: proc(host: ^Auto_Download_Host, exit_code: i32),
	) -> (pid: i32, handle: rawptr, ok: bool),
	stop_fetch: proc(user: rawptr, handle: rawptr, pid: i32),

	arm_retry_timer: proc(
		user: rawptr,
		host: ^Auto_Download_Host,
		delay_ns: i64,
		cb: proc(host: ^Auto_Download_Host),
	),
	disarm_retry_timer: proc(user: rawptr, host: ^Auto_Download_Host),

	read_external_download: proc(
		user: rawptr,
		models_dir: string,
		model_buf: []u8,
	) -> (active: bool, model_name: string, percent: int),

	is_user_deleted: proc(user: rawptr, models_dir: string, model_name: string) -> bool,
	weights_exists:  proc(user: rawptr, model_dir: string) -> bool,
}

Auto_Download_Config :: struct {
	enabled:        bool,
	model_exe_path: string,
	manifest_path:  string,
	models_dir:     string,
	min_free_bytes: u64, // 0 -> MIN_AUTO_DOWNLOAD_FREE_BYTES (2 GiB)
	ops:            Auto_Download_Ops,
}

// Heap-allocated at a stable address for dispatch callbacks; owned by `Session_Table`.
Auto_Download_Host :: struct {
	allocator:      runtime.Allocator,
	table:          ^Session_Table,
	enabled:        bool,
	model_exe_path: string,
	manifest_path:  string,
	models_dir:     string,
	min_free_bytes: u64,
	ops:            Auto_Download_Ops,

	activated:      bool,
	net_handle:     rawptr,
	net_state:      Network_State,

	retry_timer:    rawptr,
	child_handle:   rawptr,
	child_pid:      i32,
	child_running:  bool,
	child_model:    settings.Model_Choice,

	// Current model tracked for backoff / status.
	tracked_model:    settings.Model_Choice,
	has_tracked:      bool,
	phase:            Auto_Download_Phase,
	percent:          int,
	fail_reason:      Download_Fail_Reason,
	last_error_seen:  Download_Fail_Reason,
	fail_count:       u32,
	next_retry_ns:    i64,

	// External download snapshot refreshed on menu/activate when not running our own child.
	ext_active:       bool,
	ext_model_buf:    [64]u8,
	ext_model_len:    int,
	ext_percent:      int,

	// Observability counters (counts only; zero text).
	spawn_attempts:   u64,
	spawns_ok:        u64,
	completions:      u64,
	failures:         u64,
	cancels:          u64,
	last_decision:    Auto_Download_Decision,
}

@(private = "file")
default_weights_exists :: proc(user: rawptr, model_dir: string) -> bool {
	_ = user
	if len(model_dir) == 0 {
		return false
	}
	trimmed := strings.trim_right(model_dir, "/")
	suffix :: "/konbu.weights"
	if len(trimmed) == 0 || len(trimmed) + len(suffix) >= 1024 {
		return false
	}
	buf: [1024]u8
	copy(buf[:len(trimmed)], transmute([]u8)trimmed)
	copy(buf[len(trimmed):len(trimmed) + len(suffix)], transmute([]u8)string(suffix))
	return settings.file_stamp(string(buf[:len(trimmed) + len(suffix)])).exists
}

@(private = "file")
default_is_user_deleted :: proc(user: rawptr, models_dir, model_name: string) -> bool {
	_ = user
	trimmed := strings.trim_right(models_dir, "/")
	marker :: "/.user_deleted"
	if len(trimmed) == 0 || len(model_name) == 0 {
		return false
	}
	total := len(trimmed) + 1 + len(model_name) + len(marker)
	if total >= 1024 {
		return false
	}
	buf: [1024]u8
	pos := 0
	copy(buf[pos:pos + len(trimmed)], transmute([]u8)trimmed)
	pos += len(trimmed)
	buf[pos] = '/'
	pos += 1
	copy(buf[pos:pos + len(model_name)], transmute([]u8)model_name)
	pos += len(model_name)
	copy(buf[pos:pos + len(marker)], transmute([]u8)string(marker))
	pos += len(marker)
	return settings.file_stamp(string(buf[:pos])).exists
}

@(private = "file")
format_model_dir_buf :: proc "contextless" (models_dir, model_name: string, buf: []u8) -> string {
	trimmed := models_dir
	for len(trimmed) > 0 && trimmed[len(trimmed) - 1] == '/' {
		trimmed = trimmed[:len(trimmed) - 1]
	}
	if len(trimmed) == 0 || len(model_name) == 0 {
		return ""
	}
	need := len(trimmed) + 1 + len(model_name)
	if need > len(buf) {
		return ""
	}
	copy(buf[:len(trimmed)], transmute([]u8)trimmed)
	buf[len(trimmed)] = '/'
	copy(buf[len(trimmed) + 1:need], transmute([]u8)model_name)
	return string(buf[:need])
}

@(private = "file")
resolve_ops :: proc(ops: Auto_Download_Ops) -> Auto_Download_Ops {
	out := ops
	if out.weights_exists == nil {
		out.weights_exists = default_weights_exists
	}
	if out.is_user_deleted == nil {
		out.is_user_deleted = default_is_user_deleted
	}
	when ODIN_OS == .Darwin {
		if out.start_net_monitor == nil {
			out.start_net_monitor = darwin_start_net_monitor
		}
		if out.stop_net_monitor == nil {
			out.stop_net_monitor = darwin_stop_net_monitor
		}
		if out.free_disk_bytes == nil {
			out.free_disk_bytes = darwin_free_disk_bytes
		}
		if out.spawn_fetch == nil {
			out.spawn_fetch = darwin_spawn_fetch
		}
		if out.stop_fetch == nil {
			out.stop_fetch = darwin_stop_fetch
		}
		if out.arm_retry_timer == nil {
			out.arm_retry_timer = darwin_arm_retry_timer
		}
		if out.disarm_retry_timer == nil {
			out.disarm_retry_timer = darwin_disarm_retry_timer
		}
		if out.read_external_download == nil {
			out.read_external_download = darwin_read_external_download
		}
	}
	return out
}

@(private = "file")
auto_download_stop_child :: proc(h: ^Auto_Download_Host) {
	if h == nil || !h.child_running {
		return
	}
	pid := h.child_pid
	ch := h.child_handle
	h.child_running = false
	h.child_pid = 0
	h.child_handle = nil
	h.child_model = .None
	if h.ops.stop_fetch != nil {
		h.ops.stop_fetch(h.ops.user, ch, pid)
	}
}

@(private = "package")
auto_download_destroy :: proc(st: ^Session_Table) {
	if st == nil || st.auto_dl == nil {
		return
	}
	h := st.auto_dl
	st.auto_dl = nil
	al := h.allocator

	auto_download_stop_child(h)
	if h.ops.disarm_retry_timer != nil {
		h.ops.disarm_retry_timer(h.ops.user, h)
	}
	if h.net_handle != nil && h.ops.stop_net_monitor != nil {
		h.ops.stop_net_monitor(h.ops.user, h.net_handle)
		h.net_handle = nil
	}
	if len(h.model_exe_path) > 0 {
		delete(h.model_exe_path, al)
	}
	if len(h.manifest_path) > 0 {
		delete(h.manifest_path, al)
	}
	if len(h.models_dir) > 0 {
		delete(h.models_dir, al)
	}
	h^ = {}
	free(h, al)
}

// Configure automatic background model download on `st`.
// Does NOT start monitoring or downloading until the first `activateServer:`.
session_table_configure_auto_download :: proc(st: ^Session_Table, cfg: Auto_Download_Config) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	auto_download_destroy(st)
	if !cfg.enabled {
		return true
	}
	if len(cfg.model_exe_path) == 0 || len(cfg.models_dir) == 0 {
		return false
	}
	h, err := new(Auto_Download_Host, st.allocator)
	if err != nil || h == nil {
		return false
	}
	h.allocator = st.allocator
	h.table = st
	h.enabled = true
	h.min_free_bytes = cfg.min_free_bytes if cfg.min_free_bytes > 0 else MIN_AUTO_DOWNLOAD_FREE_BYTES
	h.ops = resolve_ops(cfg.ops)

	ok := false
	defer if !ok {
		if len(h.model_exe_path) > 0 { delete(h.model_exe_path, st.allocator) }
		if len(h.manifest_path) > 0 { delete(h.manifest_path, st.allocator) }
		if len(h.models_dir) > 0 { delete(h.models_dir, st.allocator) }
		free(h, st.allocator)
	}

	e1, e2, e3: runtime.Allocator_Error
	h.model_exe_path, e1 = strings.clone(cfg.model_exe_path, st.allocator)
	if len(cfg.manifest_path) > 0 {
		h.manifest_path, e2 = strings.clone(cfg.manifest_path, st.allocator)
	}
	h.models_dir, e3 = strings.clone(cfg.models_dir, st.allocator)
	if e1 != nil || e2 != nil || e3 != nil {
		return false
	}

	st.auto_dl = h
	ok = true
	return true
}

@(private = "file")
any_entry_in_flight :: proc(st: ^Session_Table) -> bool {
	if st == nil {
		return false
	}
	for _, e in st.entries {
		if e != nil && e.in_flight > 0 {
			return true
		}
	}
	return false
}

@(private = "package")
auto_download_on_child_line :: proc(h: ^Auto_Download_Host, line: string) {
	if h == nil || !h.child_running {
		return
	}
	parsed := parse_progress_line(line)
	switch parsed.kind {
	case .Ignored:
	case .Progress:
		h.phase = .Downloading
		h.percent = parsed.percent
	case .Done:
		h.phase = .Downloading
		h.percent = 100
	case .Busy:
		h.phase = .Idle
	case .Cancelled:
		h.phase = .Idle
	case .Error:
		h.last_error_seen = parsed.fail_reason
	}
}

@(private = "package")
auto_download_on_child_exit :: proc(h: ^Auto_Download_Host, exit_code: i32) {
	if h == nil {
		return
	}
	h.child_running = false
	h.child_pid = 0
	h.child_handle = nil
	h.child_model = .None

	st := h.table
	if st == nil || !st.initialized {
		return
	}

	if exit_code == 0 {
		h.completions += 1
		h.phase = .Idle
		h.percent = 0
		h.fail_count = 0
		h.next_retry_ns = 0
		h.fail_reason = .None
		h.last_error_seen = .None
		if h.ops.disarm_retry_timer != nil {
			h.ops.disarm_retry_timer(h.ops.user, h)
		}
		// Trigger immediate non-blocking reload if safe (no entry in_flight);
		// otherwise the activateServer: weights stamp watcher catches it next.
		if !any_entry_in_flight(st) && st.model_worker != nil && st.active_model_cfg.adapter.open != nil && len(st.active_model_cfg.dir) > 0 {
			_ = session_table_reload_model(st, st.active_model_cfg, st.configured_model_name)
		}
		return
	}

	if exit_code == FETCH_EXIT_BUSY {
		// Another process already holds the download lock (or a just-stopped child
		// is still releasing it): not a failure; check again shortly once lock clears.
		h.phase = .Idle
		h.last_error_seen = .None
		if h.activated && h.ops.arm_retry_timer != nil {
			h.ops.arm_retry_timer(h.ops.user, h, SWITCH_LOCK_WAIT_NS, auto_download_on_retry_timer)
		}
		return
	}

	if exit_code == FETCH_EXIT_CANCELLED {
		// Cancelled (e.g. from Settings window): apply any settings changes (including
		// auto_download_model=false and any concurrent changes to live/model/context/keys)
		// without dropping them or scheduling retries.
		h.cancels += 1
		h.phase = .Idle
		h.percent = 0
		h.fail_reason = .None
		h.last_error_seen = .None
		if len(st.model_host.settings_path) > 0 {
			lr := settings.load(st.model_host.settings_path, st.allocator)
			if !any_entry_in_flight(st) {
				_ = apply_loaded_settings(st, lr, is_reload = true)
			} else {
				// Leave st.settings_mtime untouched so model_host_on_activate applies all
				// changes cleanly once the in-flight entry callback finishes.
				st.settings_cur.auto_download_model = lr.settings.auto_download_model
				st.settings_broken = (lr.status == .Broken)
				st.settings_loaded = true
			}
		}
		return
	}

	// Failure: record concise reason, increment failure count, arm backoff timer.
	h.failures += 1
	h.fail_count += 1
	reason := h.last_error_seen if h.last_error_seen != .None else .Network
	h.fail_reason = reason
	h.last_error_seen = .None
	h.phase = .Failed
	h.percent = 0
	delay := auto_download_backoff_ns(h.fail_count)
	now := current_time_ns(st)
	h.next_retry_ns = now + delay
	if h.ops.arm_retry_timer != nil && delay > 0 {
		h.ops.arm_retry_timer(h.ops.user, h, delay, auto_download_on_retry_timer)
	}
}

@(private = "package")
auto_download_on_network_change :: proc(h: ^Auto_Download_Host, state: Network_State) {
	if h == nil {
		return
	}
	h.net_state = state
	// If the network switches to expensive or constrained mid-download, stop cleanly
	// (model/fetch preserves verified sources and cleans staging on SIGTERM).
	if h.child_running && (state == .Expensive || state == .Constrained) {
		auto_download_stop_child(h)
		h.phase = .Waiting_Network
		return
	}
	if h.activated {
		auto_download_evaluate(h)
	}
}

@(private = "package")
auto_download_on_retry_timer :: proc(h: ^Auto_Download_Host) {
	if h == nil || !h.activated {
		return
	}
	auto_download_evaluate(h)
}

@(private = "file")
refresh_external_snapshot :: proc(h: ^Auto_Download_Host) {
	if h == nil {
		return
	}
	h.ext_active = false
	h.ext_model_len = 0
	h.ext_percent = 0
	if h.child_running || h.ops.read_external_download == nil || len(h.models_dir) == 0 {
		return
	}
	active, mname, pct := h.ops.read_external_download(h.ops.user, h.models_dir, h.ext_model_buf[:])
	if active {
		h.ext_active = true
		h.ext_model_len = min(len(mname), len(h.ext_model_buf))
		h.ext_percent = clamp(pct, 0, 100)
	}
}

@(private = "package")
auto_download_evaluate :: proc(h: ^Auto_Download_Host) {
	if h == nil || !h.enabled || h.table == nil || !h.table.initialized {
		return
	}
	st := h.table
	choice := st.settings_cur.model if st.settings_loaded else settings.defaults().model
	auto_on := st.settings_cur.auto_download_model if st.settings_loaded else settings.defaults().auto_download_model

	// If a child is downloading a different model than currently selected, stop it immediately
	// so user choice wins and the menu never displays a mismatched model name.
	if h.child_running && h.child_model != choice {
		auto_download_stop_child(h)
		h.phase = .Idle
		h.percent = 0
		h.fail_reason = .None
		h.last_error_seen = .None
	}

	// Switching to a different model resets prior model's backoff/error state.
	if !h.has_tracked || h.tracked_model != choice {
		h.tracked_model = choice
		h.has_tracked = true
		h.fail_count = 0
		h.next_retry_ns = 0
		h.fail_reason = .None
		h.last_error_seen = .None
		if !h.child_running {
			h.phase = .Idle
			h.percent = 0
		}
		if h.ops.disarm_retry_timer != nil {
			h.ops.disarm_retry_timer(h.ops.user, h)
		}
	}

	model_name := settings.model_name(choice) if choice != .None else ""
	mdir_buf: [1024]u8
	model_dir := format_model_dir_buf(h.models_dir, model_name, mdir_buf[:])
	weights_ok := false
	if choice != .None {
		if st.model_state == .Ready {
			weights_ok = true
		} else if h.ops.weights_exists != nil && len(model_dir) > 0 {
			weights_ok = h.ops.weights_exists(h.ops.user, model_dir)
		}
	}

	user_del := false
	if choice != .None && h.ops.is_user_deleted != nil {
		user_del = h.ops.is_user_deleted(h.ops.user, h.models_dir, model_name)
	}

	refresh_external_snapshot(h)

	free_bytes := u64(0)
	has_disk := false
	if h.ops.free_disk_bytes != nil && !weights_ok && choice != .None && auto_on && !user_del && !h.child_running && !h.ext_active {
		free_bytes, has_disk = h.ops.free_disk_bytes(h.ops.user, h.models_dir)
	}

	dec := decide_auto_download(Auto_Download_Inputs{
		enabled                   = h.enabled,
		auto_download_setting     = auto_on,
		settings_broken           = st.settings_broken,
		model_choice              = choice,
		weights_installed         = weights_ok,
		user_deleted              = user_del,
		child_running             = h.child_running,
		other_process_downloading = h.ext_active,
		network                   = h.net_state,
		has_free_disk             = has_disk,
		free_disk_bytes           = free_bytes,
		min_free_bytes            = h.min_free_bytes,
		now_ns                    = current_time_ns(st),
		next_retry_ns             = h.next_retry_ns,
	})
	h.last_decision = dec

	switch dec {
	case .Skip_Disabled, .Skip_Model_None, .Skip_Already_Installed, .Skip_User_Deleted:
		// User choice or install state wins: stop any running background child immediately.
		if h.child_running {
			auto_download_stop_child(h)
		}
		h.phase = .Idle
		h.percent = 0
		h.fail_reason = .None
		h.last_error_seen = .None
		if h.ops.disarm_retry_timer != nil {
			h.ops.disarm_retry_timer(h.ops.user, h)
		}
	case .Skip_Settings_Broken:
		if !h.child_running {
			h.phase = .Idle
			h.percent = 0
			h.fail_reason = .None
		}
		if h.ops.disarm_retry_timer != nil {
			h.ops.disarm_retry_timer(h.ops.user, h)
		}
	case .Skip_Already_Running:
		// Keep current downloading status.
	case .Skip_Other_Process:
		// If the lock is held for a different model (e.g. a just-stopped child still
		// cleaning up after a model switch), re-check shortly to start the new model.
		ext_name := string(h.ext_model_buf[:min(h.ext_model_len, len(h.ext_model_buf))])
		if h.ext_active && len(model_name) > 0 && len(ext_name) > 0 && ext_name != model_name {
			if h.ops.arm_retry_timer != nil {
				h.ops.arm_retry_timer(h.ops.user, h, SWITCH_LOCK_WAIT_NS, auto_download_on_retry_timer)
			}
		}
	case .Wait_Network_Unknown:
		// Waiting for initial NWPathMonitor callback; stay quiet until first path arrives.
	case .Wait_Network_Offline, .Wait_Network_Expensive, .Wait_Network_Constrained:
		h.phase = .Waiting_Network
	case .Wait_Disk_Space:
		h.phase = .Waiting_Disk
		if h.ops.arm_retry_timer != nil {
			h.ops.arm_retry_timer(h.ops.user, h, DISK_WAIT_RETRY_NS, auto_download_on_retry_timer)
		}
	case .Wait_Backoff:
		// Preserve .Failed state & reason until backoff expires.
	case .Start:
		if h.ops.spawn_fetch == nil {
			return
		}
		h.spawn_attempts += 1
		h.last_error_seen = .None
		pid, handle, spawned := h.ops.spawn_fetch(
			h.ops.user,
			h,
			h.model_exe_path,
			model_name,
			h.models_dir,
			h.manifest_path,
			auto_download_on_child_line,
			auto_download_on_child_exit,
		)
		if !spawned {
			h.failures += 1
			h.fail_count += 1
			h.fail_reason = .Spawn
			h.phase = .Failed
			delay := auto_download_backoff_ns(h.fail_count)
			h.next_retry_ns = current_time_ns(st) + delay
			if h.ops.arm_retry_timer != nil && delay > 0 {
				h.ops.arm_retry_timer(h.ops.user, h, delay, auto_download_on_retry_timer)
			}
			return
		}
		h.spawns_ok += 1
		h.child_pid = pid
		h.child_handle = handle
		h.child_running = true
		h.child_model = choice
		h.phase = .Downloading
		h.percent = 0
		h.fail_reason = .None
	}
}

// Called from `model_host_on_activate` on every `activateServer:` (first real use and later).
@(private = "package")
auto_download_on_activate :: proc(st: ^Session_Table) {
	if st == nil || st.auto_dl == nil || !st.auto_dl.enabled {
		return
	}
	h := st.auto_dl
	if !h.activated {
		h.activated = true
		if h.net_handle == nil && h.ops.start_net_monitor != nil {
			h.net_handle = h.ops.start_net_monitor(h.ops.user, h, auto_download_on_network_change)
		}
	}
	auto_download_evaluate(h)
}

// Called when building the input menu so external downloads (konbu-ui / konbu setup)
// are reflected live in the menu label.
@(private = "package")
auto_download_refresh_menu_state :: proc(st: ^Session_Table) {
	if st == nil || st.auto_dl == nil || !st.auto_dl.enabled {
		return
	}
	refresh_external_snapshot(st.auto_dl)
}

// Extract the current download display status for the input method menu.
@(private = "package")
auto_download_menu_info :: proc "contextless" (st: ^Session_Table) -> (phase: Auto_Download_Phase, percent: int, net: Network_State, fail_reason: Download_Fail_Reason) {
	if st == nil || st.auto_dl == nil || !st.auto_dl.enabled {
		return .Idle, 0, .Unknown, .None
	}
	h := st.auto_dl
	if h.child_running || h.phase == .Downloading {
		return .Downloading, clamp(h.percent, 0, 100), h.net_state, .None
	}
	if h.ext_active {
		ext_name := string(h.ext_model_buf[:min(h.ext_model_len, len(h.ext_model_buf))])
		if len(ext_name) == 0 || len(st.model_name) == 0 || ext_name == st.model_name {
			return .Downloading, clamp(h.ext_percent, 0, 100), h.net_state, .None
		}
	}
	return h.phase, clamp(h.percent, 0, 100), h.net_state, h.fail_reason
}

#+build darwin
package imk

// Non-blocking konbu-ui child process launcher (design 10.5, 11.2).
// Starts konbu-ui via posix_spawn, passes zero user/document text on the command line,
// brings an already-running child to the front instead of spawning another, and reaps
// exiting children on the main queue via DISPATCH_SOURCE_TYPE_PROC (NOTE_EXIT) + waitpid(WNOHANG).

import "base:runtime"
import "core:c"
import "core:strings"
import "core:sys/posix"

foreign import system_lib_launcher "system:System.framework"

@(private = "file", default_calling_convention = "c")
foreign system_lib_launcher {
	posix_spawn :: proc(
		pid: ^posix.pid_t,
		path: cstring,
		file_actions: rawptr,
		attrp: rawptr,
		argv: [^]cstring,
		envp: [^]cstring,
	) -> c.int ---
	_NSGetEnviron :: proc() -> ^[^]cstring ---
	@(link_name = "pthread_main_np")
	launcher_pthread_main_np :: proc() -> i32 ---
}

@(private = "file")
launcher_on_main :: proc "contextless" () -> bool {
	return launcher_pthread_main_np() == 1
}

@(private = "file", default_calling_convention = "c")
foreign {
	konbu_proc_watch_create :: proc(pid: i32, handler: proc "c" (pid: i32, ctx: rawptr), ctx: rawptr) -> rawptr ---
	konbu_proc_watch_destroy :: proc(watch: rawptr) ---
	konbu_activate_pid :: proc(pid: i32) -> bool ---
}

// Target page for konbu-ui. Structurally prevents passing any user text on argv.
UI_Page :: enum u8 {
	Settings,
	Models,
	Check,
}

UI_Launch_Result :: enum u8 {
	Failed,
	Spawned,
	Brought_To_Front,
}

UI_Launcher_Config :: struct {
	exe_path:          string,
	dict_path:         string,
	manifest_path:     string,
	extra_args:        []string,             // optional fixed flags (e.g. --unattended in tests); never user text
	activate_existing: proc(pid: i32) -> bool, // optional test hook; nil -> NSRunningApplication activation
}

// Heap-allocated launcher state at a stable address for the DISPATCH_SOURCE_TYPE_PROC callback.
UI_Launcher :: struct {
	allocator:         runtime.Allocator,
	exe_path:          string,
	dict_path:         string,
	manifest_path:     string,
	extra_args:        []string,
	activate_existing: proc(pid: i32) -> bool,

	child_pid:         i32,
	proc_watch:        rawptr,

	// Observability counters (counts and PIDs only; no text).
	spawn_count:       u64,
	activate_count:    u64,
	reaped_count:      u64,
	last_exit_pid:     i32,
	last_exit_status:  i32,
}

@(private = "file")
page_flag_value :: proc "contextless" (page: UI_Page) -> string {
	switch page {
	case .Settings: return "settings"
	case .Models:   return "models"
	case .Check:    return "check"
	}
	return "settings"
}

@(private = "file")
has_nul_byte :: proc "contextless" (s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == 0 {
			return true
		}
	}
	return false
}

@(private = "file")
clone_cstr :: proc(s: string, allocator: runtime.Allocator) -> (cstring, bool) {
	if has_nul_byte(s) {
		return nil, false
	}
	cs, err := strings.clone_to_cstring(s, allocator)
	if err != nil {
		return nil, false
	}
	return cs, true
}

@(private = "file")
disarm_proc_watch :: proc(l: ^UI_Launcher) {
	if l != nil && l.proc_watch != nil {
		konbu_proc_watch_destroy(l.proc_watch)
		l.proc_watch = nil
	}
}

@(private = "file")
reap_child_nonblocking :: proc(l: ^UI_Launcher) -> bool {
	if l == nil || l.child_pid <= 0 {
		return false
	}
	pid := posix.pid_t(l.child_pid)
	status: c.int = 0
	for {
		r := posix.waitpid(pid, &status, {.NOHANG})
		if r == pid {
			l.last_exit_pid = l.child_pid
			l.last_exit_status = i32(status)
			l.reaped_count += 1
			l.child_pid = 0
			disarm_proc_watch(l)
			return true
		}
		if r == 0 {
			return false
		}
		err := posix.errno()
		if err == .EINTR {
			continue
		}
		if err == .ECHILD {
			l.last_exit_pid = l.child_pid
			l.last_exit_status = 0
			l.reaped_count += 1
			l.child_pid = 0
			disarm_proc_watch(l)
			return true
		}
		return false
	}
}

@(private = "file")
proc_exit_cb :: proc "c" (pid: i32, ctx: rawptr) {
	if !launcher_on_main() {
		return
	}
	context = runtime.default_context()
	l := (^UI_Launcher)(ctx)
	if l == nil || l.child_pid != pid {
		return
	}
	_ = reap_child_nonblocking(l)
}

ui_launcher_ready :: proc(l: ^UI_Launcher) -> bool {
	return l != nil && len(l.exe_path) > 0
}

ui_launcher_child_pid :: proc(l: ^UI_Launcher) -> i32 {
	if l == nil {
		return 0
	}
	return l.child_pid
}

ui_launcher_create :: proc(cfg: UI_Launcher_Config, allocator := context.allocator) -> (^UI_Launcher, bool) {
	if len(cfg.exe_path) == 0 || has_nul_byte(cfg.exe_path) || has_nul_byte(cfg.dict_path) || has_nul_byte(cfg.manifest_path) {
		return nil, false
	}
	for a in cfg.extra_args {
		if has_nul_byte(a) {
			return nil, false
		}
	}
	l, lerr := new(UI_Launcher, allocator)
	if lerr != nil || l == nil {
		return nil, false
	}
	l.allocator = allocator
	l.activate_existing = cfg.activate_existing

	published := false
	defer if !published {
		ui_launcher_destroy(l)
	}

	e1: runtime.Allocator_Error
	l.exe_path, e1 = strings.clone(cfg.exe_path, allocator)
	if e1 != nil {
		return nil, false
	}
	if len(cfg.dict_path) > 0 {
		s, err := strings.clone(cfg.dict_path, allocator)
		if err != nil {
			return nil, false
		}
		l.dict_path = s
	}
	if len(cfg.manifest_path) > 0 {
		s, err := strings.clone(cfg.manifest_path, allocator)
		if err != nil {
			return nil, false
		}
		l.manifest_path = s
	}
	if len(cfg.extra_args) > 0 {
		arr, aerr := make([]string, len(cfg.extra_args), allocator)
		if aerr != nil {
			return nil, false
		}
		l.extra_args = arr
		for a, i in cfg.extra_args {
			s, serr := strings.clone(a, allocator)
			if serr != nil {
				return nil, false
			}
			l.extra_args[i] = s
		}
	}

	published = true
	return l, true
}

ui_launcher_destroy :: proc(l: ^UI_Launcher) {
	if l == nil {
		return
	}
	al := l.allocator
	_ = reap_child_nonblocking(l)
	disarm_proc_watch(l)
	if len(l.exe_path) > 0 {
		delete(l.exe_path, al)
	}
	if len(l.dict_path) > 0 {
		delete(l.dict_path, al)
	}
	if len(l.manifest_path) > 0 {
		delete(l.manifest_path, al)
	}
	for a in l.extra_args {
		if len(a) > 0 {
			delete(a, al)
		}
	}
	if l.extra_args != nil {
		delete(l.extra_args, al)
	}
	l^ = {}
	free(l, al)
}

// Launch konbu-ui for `page` via posix_spawn, or bring the running child to front.
// Never waits for the child; attaches a main-queue DISPATCH_SOURCE_TYPE_PROC (NOTE_EXIT)
// source that calls waitpid(..., WNOHANG).
ui_launcher_open :: proc(l: ^UI_Launcher, page: UI_Page) -> UI_Launch_Result {
	if !launcher_on_main() || !ui_launcher_ready(l) {
		return .Failed
	}

	// If a previous child exited just before NOTE_EXIT fired, reap it first.
	if l.child_pid > 0 {
		_ = reap_child_nonblocking(l)
	}
	if l.child_pid > 0 {
		if l.activate_existing != nil {
			_ = l.activate_existing(l.child_pid)
		} else {
			_ = konbu_activate_pid(l.child_pid)
		}
		l.activate_count += 1
		return .Brought_To_Front
	}

	al := l.allocator
	cstrs, cerr := make([dynamic]cstring, 0, 8 + len(l.extra_args), al)
	if cerr != nil {
		return .Failed
	}
	defer {
		for cs in cstrs {
			if cs != nil {
				delete(cs, al)
			}
		}
		delete(cstrs)
	}

	push_arg :: proc(list: ^[dynamic]cstring, s: string, al: runtime.Allocator) -> bool {
		cs, ok := clone_cstr(s, al)
		if !ok {
			return false
		}
		if _, aerr := append(list, cs); aerr != nil {
			delete(cs, al)
			return false
		}
		return true
	}

	if !push_arg(&cstrs, l.exe_path, al) { return .Failed }
	if !push_arg(&cstrs, "--page", al) { return .Failed }
	if !push_arg(&cstrs, page_flag_value(page), al) { return .Failed }
	if len(l.dict_path) > 0 {
		if !push_arg(&cstrs, "--dict", al) { return .Failed }
		if !push_arg(&cstrs, l.dict_path, al) { return .Failed }
	}
	if len(l.manifest_path) > 0 {
		if !push_arg(&cstrs, "--manifest", al) { return .Failed }
		if !push_arg(&cstrs, l.manifest_path, al) { return .Failed }
	}
	for a in l.extra_args {
		if !push_arg(&cstrs, a, al) { return .Failed }
	}
	if _, nerr := append(&cstrs, cstring(nil)); nerr != nil {
		return .Failed
	}

	envp := _NSGetEnviron()^
	pid: posix.pid_t = 0
	rc := posix_spawn(&pid, cstrs[0], nil, nil, raw_data(cstrs), envp)
	if rc != 0 || pid <= 0 {
		return .Failed
	}

	l.child_pid = i32(pid)
	l.spawn_count += 1
	l.proc_watch = konbu_proc_watch_create(l.child_pid, proc_exit_cb, rawptr(l))

	// Cover the fast-exit race if the child terminated before NOTE_EXIT was armed.
	_ = reap_child_nonblocking(l)
	return .Spawned
}

// Configure the non-blocking konbu-ui launcher on `st`. Replaces any prior launcher.
session_table_configure_ui_launcher :: proc(st: ^Session_Table, cfg: UI_Launcher_Config) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	next, ok := ui_launcher_create(cfg, st.allocator)
	if !ok {
		return false
	}
	if st.ui_launcher != nil {
		ui_launcher_destroy(st.ui_launcher)
	}
	st.ui_launcher = next
	return true
}

// Trigger opening konbu-ui on `page` through `st`'s configured launcher.
session_table_open_ui :: proc(st: ^Session_Table, page: UI_Page) -> UI_Launch_Result {
	if st == nil || !st.initialized || st.ui_launcher == nil {
		return .Failed
	}
	return ui_launcher_open(st.ui_launcher, page)
}

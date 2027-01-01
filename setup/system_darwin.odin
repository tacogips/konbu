#+build darwin
package setup

// Real macOS platform implementations for `Setup_Ops`:
//   - TISRegisterInputSource / TISCreateInputSourceList / TISEnableInputSource (never TISDisableInputSource / TISSelectInputSource!)
//   - NSWorkspace openURL for System Settings > Keyboard
//   - gpt2.inspect_weights for installed check
//   - Direct posix_spawn of sibling `konbu-model fetch ... --progress` (never via a shell)

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:fmt"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "core:sys/posix"
import "core:time"
import "konbu:model/gpt2"

foreign import carbon_setup "system:Carbon.framework"
foreign import setup_system_lib "system:System.framework"

@(private = "file")
TISInputSourceRef :: distinct rawptr

@(private = "file", default_calling_convention = "c")
foreign carbon_setup {
	kTISPropertyInputSourceID:        CF.StringRef
	kTISPropertyInputSourceIsEnabled: CF.StringRef
	TISRegisterInputSource :: proc(location: ^NS.URL) -> i32 ---
	TISCreateInputSourceList :: proc(properties: CF.DictionaryRef, includeAllInstalled: bool) -> CF.ArrayRef ---
	TISGetInputSourceProperty :: proc(inputSource: TISInputSourceRef, propertyKey: CF.StringRef) -> rawptr ---
	TISEnableInputSource :: proc(inputSource: TISInputSourceRef) -> i32 ---
}

@(private = "file")
setup_posix_spawn_file_actions_t :: distinct rawptr
@(private = "file")
setup_posix_spawnattr_t :: distinct rawptr
@(private = "file")
SETUP_POSIX_SPAWN_CLOEXEC_DEFAULT :: c.short(0x4000)
@(private = "file")
SETUP_POSIX_SPAWN_SETSID :: c.short(0x0400)

@(private = "file", default_calling_convention = "c")
foreign setup_system_lib {
	@(link_name = "posix_spawn")
	setup_posix_spawn :: proc(
		pid: ^posix.pid_t,
		path: cstring,
		file_actions: ^setup_posix_spawn_file_actions_t,
		attrp: ^setup_posix_spawnattr_t,
		argv: [^]cstring,
		envp: [^]cstring,
	) -> c.int ---
	@(link_name = "posix_spawn_file_actions_init")
	setup_fa_init :: proc(actions: ^setup_posix_spawn_file_actions_t) -> c.int ---
	@(link_name = "posix_spawn_file_actions_destroy")
	setup_fa_destroy :: proc(actions: ^setup_posix_spawn_file_actions_t) -> c.int ---
	@(link_name = "posix_spawn_file_actions_adddup2")
	setup_fa_adddup2 :: proc(actions: ^setup_posix_spawn_file_actions_t, fd: posix.FD, newfd: posix.FD) -> c.int ---
	@(link_name = "posix_spawn_file_actions_addopen")
	setup_fa_addopen :: proc(actions: ^setup_posix_spawn_file_actions_t, fd: posix.FD, path: cstring, oflag: c.int, mode: posix.mode_t) -> c.int ---
	@(link_name = "posix_spawnattr_init")
	setup_attr_init :: proc(attr: ^setup_posix_spawnattr_t) -> c.int ---
	@(link_name = "posix_spawnattr_destroy")
	setup_attr_destroy :: proc(attr: ^setup_posix_spawnattr_t) -> c.int ---
	@(link_name = "posix_spawnattr_setflags")
	setup_attr_setflags :: proc(attr: ^setup_posix_spawnattr_t, flags: c.short) -> c.int ---
	@(link_name = "_NSGetEnviron")
	setup_ns_get_environ :: proc() -> ^[^]cstring ---
}

Darwin_Setup_Ctx :: struct {
	model_exe_path: string,
	own_bundle_id:  string,
	// Program for the TIS calls of the settings window (tis_helper_darwin.odin).
	tis_helper:     string,
}

@(private = "file")
darwin_resolve_app_for_bundle_id :: proc(user: rawptr, bundle_id: string, allocator: runtime.Allocator) -> string {
	_ = user
	if len(bundle_id) == 0 {
		return ""
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ws_cls := Setup_ObjC_Id(ObjC.objc_lookUpClass("NSWorkspace"))
	if ws_cls == nil {
		return ""
	}
	ws := intrinsics.objc_send(Setup_ObjC_Id, ws_cls, "sharedWorkspace")
	if ws == nil {
		return ""
	}
	ns_id := NS.String.alloc()->initWithOdinString(bundle_id)
	if ns_id == nil {
		return ""
	}
	defer ns_id->release()
	ns_url := intrinsics.objc_send(Setup_ObjC_Id, ws, "URLForApplicationWithBundleIdentifier:", ns_id)
	if ns_url == nil {
		return ""
	}
	ns_path := intrinsics.objc_send(^NS.String, ns_url, "path")
	if ns_path == nil {
		return ""
	}
	raw := ns_path->odinString()
	if len(raw) == 0 {
		return ""
	}
	return canonicalize_path(raw, allocator)
}

@(private = "file")
darwin_is_app_running :: proc(user: rawptr, bundle_path: string, bundle_id: string) -> bool {
	_ = user
	input_method, _ := bundle_processes(bundle_path, bundle_id)
	return input_method
}

// Which programs of this bundle does macOS list as running applications? The settings window
// has the bundle ID of Konbu too, but it is not the input method. A caller that is itself
// the input method program does not count.
@(private = "file")
bundle_processes :: proc(bundle_path: string, bundle_id: string) -> (input_method, other: bool) {
	if len(bundle_id) == 0 {
		return
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ra_cls := Setup_ObjC_Id(ObjC.objc_lookUpClass("NSRunningApplication"))
	if ra_cls == nil {
		return
	}
	ns_id := NS.String.alloc()->initWithOdinString(bundle_id)
	if ns_id == nil {
		return
	}
	defer ns_id->release()
	arr := intrinsics.objc_send(Setup_ObjC_Id, ra_cls, "runningApplicationsWithBundleIdentifier:", ns_id)
	if arr == nil {
		return
	}

	want_path := canonicalize_path(bundle_path, context.allocator)
	defer if len(want_path) > 0 { delete(want_path) }
	want_norm := normalize_bundle_path(want_path)

	self_pid := i32(posix.getpid())
	count := intrinsics.objc_send(NS.UInteger, arr, "count")
	for i in 0 ..< count {
		app := intrinsics.objc_send(Setup_ObjC_Id, arr, "objectAtIndex:", i)
		if app == nil {
			continue
		}
		pid := intrinsics.objc_send(i32, app, "processIdentifier")
		if pid <= 0 {
			continue
		}
		if bool(intrinsics.objc_send(NS.BOOL, app, "isTerminated")) {
			continue
		}
		exe_path := ""
		if exe_url := intrinsics.objc_send(Setup_ObjC_Id, app, "executableURL"); exe_url != nil {
			if ep := intrinsics.objc_send(^NS.String, exe_url, "path"); ep != nil {
				exe_path = ep->odinString()
			}
		}
		is_main := is_input_method_program(exe_path)
		if is_main && pid == self_pid {
			continue
		}
		app_path_raw := ""
		app_url := intrinsics.objc_send(Setup_ObjC_Id, app, "bundleURL")
		if app_url != nil {
			if p := intrinsics.objc_send(^NS.String, app_url, "path"); p != nil {
				app_path_raw = p->odinString()
			}
		}
		if len(app_path_raw) == 0 {
			if root, ok := bundle_root_from_exe_path(exe_path); ok {
				app_path_raw = root
			}
		}
		if len(want_norm) > 0 {
			if len(app_path_raw) == 0 {
				continue
			}
			got_path := canonicalize_path(app_path_raw, context.allocator)
			matched := normalize_bundle_path(got_path) == want_norm
			delete(got_path)
			if !matched {
				continue
			}
		}
		if is_main {
			input_method = true
		} else {
			other = true
		}
	}
	return
}

// Starts `argv` (nil-terminated, full path first) without a shell. Standard input and error
// go to /dev/null, standard output to `stdout_fd`, or to /dev/null if that is negative. All
// other descriptors are closed in the child. `pid` is 0 on failure, with the errno in `err`.
@(private)
spawn_child :: proc(argv: []cstring, stdout_fd: posix.FD, new_session: bool) -> (pid: posix.pid_t, err: i32) {
	actions: setup_posix_spawn_file_actions_t
	if setup_fa_init(&actions) != 0 {
		return 0, -1
	}
	defer _ = setup_fa_destroy(&actions)
	out_ok: bool
	if stdout_fd >= 0 {
		out_ok = setup_fa_adddup2(&actions, stdout_fd, posix.STDOUT_FILENO) == 0
	} else {
		out_ok = setup_fa_addopen(&actions, posix.STDOUT_FILENO, "/dev/null", c.int(posix.O_WRONLY), {}) == 0
	}
	if !out_ok ||
	   setup_fa_addopen(&actions, posix.STDIN_FILENO, "/dev/null", c.int(posix.O_RDONLY), {}) != 0 ||
	   setup_fa_addopen(&actions, posix.STDERR_FILENO, "/dev/null", c.int(posix.O_WRONLY), {}) != 0 {
		return 0, -1
	}

	attr: setup_posix_spawnattr_t
	if setup_attr_init(&attr) != 0 {
		return 0, -1
	}
	defer _ = setup_attr_destroy(&attr)
	flags := SETUP_POSIX_SPAWN_CLOEXEC_DEFAULT
	if new_session {
		flags |= SETUP_POSIX_SPAWN_SETSID
	}
	if setup_attr_setflags(&attr, flags) != 0 {
		return 0, -1
	}
	child_pid: posix.pid_t = 0
	rc := setup_posix_spawn(&child_pid, argv[0], &actions, &attr, raw_data(argv), setup_ns_get_environ()^)
	if rc != 0 || child_pid <= 0 {
		return 0, i32(rc)
	}
	return child_pid, 0
}

@(private)
wait_child :: proc(pid: posix.pid_t) -> (code: i32, ok: bool) {
	status: c.int = 0
	for {
		r := posix.waitpid(pid, &status, {})
		if r == pid {
			break
		}
		if r < 0 && posix.errno() == .EINTR {
			continue
		}
		return 0, false
	}
	if posix.WIFEXITED(status) {
		return i32(posix.WEXITSTATUS(status)), true
	}
	if posix.WIFSIGNALED(status) {
		return 128 + i32(posix.WTERMSIG(status)), true
	}
	return 1, true
}

@(private = "file")
darwin_open_app :: proc(user: rawptr, bundle_path: string) -> (ok: bool, err_code: i32) {
	if len(bundle_path) == 0 || strings.index_byte(bundle_path, 0) >= 0 {
		return false, -1
	}
	cpath, cerr := strings.clone_to_cstring(bundle_path, context.allocator)
	if cerr != nil {
		return false, -1
	}
	defer delete(cpath)

	ctx := (^Darwin_Setup_Ctx)(user)
	bid := ctx.own_bundle_id if ctx != nil else KONBU_BUNDLE_ID

	// While the settings window is open, macOS sees an application with this bundle ID already
	// running, and a plain `open` would only bring the window to the front. `-n` starts the
	// input method itself; the caller has checked that it does not run.
	argv := [4]cstring{"/usr/bin/open", cpath, nil, nil}
	if _, window_open := bundle_processes(bundle_path, bid); window_open {
		argv = {"/usr/bin/open", "-n", cpath, nil}
	}
	pid, rc := spawn_child(argv[:], -1, false)
	if pid <= 0 {
		return false, rc
	}
	code, waited := wait_child(pid)
	if !waited {
		return false, -1
	}
	if code != 0 {
		return false, code
	}

	// Give macOS a brief window for Konbu.app to appear in NSRunningApplication after `open`.
	for attempt in 0 ..< 30 {
		if darwin_is_app_running(user, bundle_path, bid) {
			break
		}
		if attempt + 1 < 30 {
			time.sleep(100 * time.Millisecond)
		}
	}
	return true, 0
}

// Make macOS list the bundle that contains this program without a new login. It neither
// enables nor selects an input source. Main thread only.
register_own_bundle :: proc() -> (status: i32, has_bundle: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	bundle := resolved_ns_bundle()
	if bundle == nil || bundle->bundleIdentifier() == nil {
		return -1, false
	}
	url := bundle->bundleURL()
	if url == nil {
		return -1, false
	}
	return TISRegisterInputSource(url), true
}

@(private)
darwin_register_bundle :: proc(user: rawptr) -> (bool, i32) {
	_ = user
	status, _ := register_own_bundle()
	return status == 0, status
}

@(private = "file")
darwin_lookup_tis_source :: proc(source_id: string) -> TISInputSourceRef {
	cf_id := CF.StringCreateWithBytes(
		nil,
		raw_data(source_id),
		CF.Index(len(source_id)),
		CF.StringEncoding(0x08000100), // kCFStringEncodingUTF8
		false,
	)
	if cf_id == nil {
		return nil
	}
	defer CF.Release(CF.TypeRef(cf_id))

	keys := [1]rawptr{rawptr(kTISPropertyInputSourceID)}
	vals := [1]rawptr{rawptr(cf_id)}
	dict := CF.DictionaryCreate(
		nil,
		&keys[0],
		&vals[0],
		1,
		&CF.kTypeDictionaryKeyCallBacks,
		&CF.kTypeDictionaryValueCallBacks,
	)
	if dict == nil {
		return nil
	}
	defer CF.Release(CF.TypeRef(dict))

	arr := TISCreateInputSourceList(dict, true)
	if arr == nil {
		return nil
	}
	defer CF.Release(CF.TypeRef(arr))

	if CF.ArrayGetCount(arr) <= 0 {
		return nil
	}
	src := TISInputSourceRef(CF.ArrayGetValueAtIndex(arr, 0))
	if src == nil {
		return nil
	}
	_ = CF.Retain(CF.TypeRef(src))
	return src
}

@(private)
darwin_source_state_now :: proc(user: rawptr, source_id: string) -> TIS_Source_State {
	_ = user
	src := darwin_lookup_tis_source(source_id)
	if src == nil {
		return .Not_Listed
	}
	defer CF.Release(CF.TypeRef(src))
	is_en_raw := TISGetInputSourceProperty(src, kTISPropertyInputSourceIsEnabled)
	if is_en_raw != nil && CF.BooleanGetValue(CF.BooleanRef(is_en_raw)) {
		return .Enabled
	}
	return .Disabled
}

@(private)
darwin_source_state :: proc(user: rawptr, source_id: string) -> TIS_Source_State {
	// After TISRegisterInputSource, macOS may need a brief moment to list the new sources.
	for attempt in 0 ..< 6 {
		if st := darwin_source_state_now(user, source_id); st != .Not_Listed {
			return st
		}
		if attempt + 1 < 6 {
			time.sleep(100 * time.Millisecond)
		}
	}
	return .Not_Listed
}

@(private)
darwin_enable_source :: proc(user: rawptr, source_id: string) -> (bool, i32) {
	_ = user
	src := darwin_lookup_tis_source(source_id)
	if src == nil {
		return false, -1
	}
	defer CF.Release(CF.TypeRef(src))
	status := TISEnableInputSource(src)
	return status == 0, status
}

@(private = "file")
Setup_ObjC_Id :: ^NS.Object

@(private = "file")
darwin_open_input_sources_settings :: proc(user: rawptr) -> bool {
	_ = user
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ws_cls := Setup_ObjC_Id(ObjC.objc_lookUpClass("NSWorkspace"))
	url_cls := Setup_ObjC_Id(ObjC.objc_lookUpClass("NSURL"))
	if ws_cls == nil || url_cls == nil {
		return false
	}
	ws := intrinsics.objc_send(Setup_ObjC_Id, ws_cls, "sharedWorkspace")
	if ws == nil {
		return false
	}
	ns_str := NS.String.alloc()->initWithOdinString("x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
	if ns_str == nil {
		return false
	}
	defer ns_str->release()
	ns_url := intrinsics.objc_send(Setup_ObjC_Id, url_cls, "URLWithString:", ns_str)
	if ns_url == nil {
		return false
	}
	return bool(intrinsics.objc_send(NS.BOOL, ws, "openURL:", ns_url))
}

@(private = "file")
darwin_model_installed :: proc(user: rawptr, models_dir, model_name: string) -> bool {
	_ = user
	if len(models_dir) == 0 || len(model_name) == 0 {
		return false
	}
	dir, err := filepath.join({models_dir, model_name}, context.allocator)
	if err != nil {
		return false
	}
	defer delete(dir)
	return gpt2.inspect_weights(dir, context.allocator) == .None
}

darwin_fetch_model :: proc(
	user: rawptr,
	model_name: string,
	models_dir: string,
	manifest_path: string,
	on_progress: Setup_Progress_Proc,
	progress_user: rawptr,
) -> (exit_code: i32, err_msg: string) {
	ctx := (^Darwin_Setup_Ctx)(user)
	if ctx == nil || len(ctx.model_exe_path) == 0 {
		return 1, strings.clone("konbu-model executable not found")
	}

	cstrs := make([dynamic]cstring, 0, 10, context.allocator)
	defer {
		for cs in cstrs {
			if cs != nil { delete(cs) }
		}
		delete(cstrs)
	}
	push :: proc(list: ^[dynamic]cstring, s: string) -> bool {
		if strings.index_byte(s, 0) >= 0 {
			return false
		}
		cs, err := strings.clone_to_cstring(s, context.allocator)
		if err != nil {
			return false
		}
		_, aerr := append(list, cs)
		if aerr != nil {
			delete(cs)
			return false
		}
		return true
	}

	if !push(&cstrs, ctx.model_exe_path) ||
	   !push(&cstrs, "fetch") ||
	   !push(&cstrs, model_name) ||
	   !push(&cstrs, "--dir") ||
	   !push(&cstrs, models_dir) ||
	   (len(manifest_path) > 0 && (!push(&cstrs, "--manifest") || !push(&cstrs, manifest_path))) ||
	   !push(&cstrs, "--progress") {
		return 1, strings.clone("invalid konbu-model arguments")
	}
	_, _ = append(&cstrs, cstring(nil))

	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK {
		return 1, strings.clone("pipe failed")
	}
	read_fd := fds[0]
	write_fd := fds[1]

	actions: setup_posix_spawn_file_actions_t
	if setup_fa_init(&actions) != 0 {
		_ = posix.close(read_fd)
		_ = posix.close(write_fd)
		return 1, strings.clone("posix_spawn_file_actions_init failed")
	}
	defer _ = setup_fa_destroy(&actions)

	if setup_fa_addopen(&actions, posix.STDIN_FILENO, "/dev/null", c.int(posix.O_RDONLY), {}) != 0 ||
	   setup_fa_adddup2(&actions, write_fd, posix.STDOUT_FILENO) != 0 ||
	   setup_fa_addopen(&actions, posix.STDERR_FILENO, "/dev/null", c.int(posix.O_WRONLY), {}) != 0 {
		_ = posix.close(read_fd)
		_ = posix.close(write_fd)
		return 1, strings.clone("posix_spawn_file_actions failed")
	}

	attr: setup_posix_spawnattr_t
	if setup_attr_init(&attr) != 0 {
		_ = posix.close(read_fd)
		_ = posix.close(write_fd)
		return 1, strings.clone("posix_spawnattr_init failed")
	}
	defer _ = setup_attr_destroy(&attr)
	if setup_attr_setflags(&attr, SETUP_POSIX_SPAWN_CLOEXEC_DEFAULT) != 0 {
		_ = posix.close(read_fd)
		_ = posix.close(write_fd)
		return 1, strings.clone("posix_spawnattr_setflags failed")
	}

	envp := setup_ns_get_environ()^
	child_pid: posix.pid_t = 0
	rc := setup_posix_spawn(&child_pid, cstrs[0], &actions, &attr, raw_data(cstrs), envp)
	_ = posix.close(write_fd)
	if rc != 0 || child_pid <= 0 {
		_ = posix.close(read_fd)
		return 1, fmt.aprintf("failed to launch konbu-model (rc=%d)", rc)
	}

	last_error := strings.builder_make(0, 128, context.allocator)
	defer strings.builder_destroy(&last_error)

	line_buf: [512]u8
	line_len := 0
	tmp: [512]u8

	handle_line :: proc(line: string, on_progress: Setup_Progress_Proc, progress_user: rawptr, last_error: ^strings.Builder) {
		trimmed := strings.trim_right(line, "\r\n")
		if strings.has_prefix(trimmed, "PROGRESS ") {
			parts := strings.split(trimmed, " ", context.allocator)
			defer delete(parts)
			if len(parts) >= 3 && on_progress != nil {
				if pct, ok := strconv.parse_int(parts[2]); ok {
					on_progress(progress_user, parts[1], pct)
				}
			}
		} else if strings.has_prefix(trimmed, "ERROR ") {
			rest := trimmed[len("ERROR "):]
			if sp := strings.index_byte(rest, ' '); sp >= 0 && sp + 1 < len(rest) {
				rest = rest[sp + 1:]
			}
			strings.builder_reset(last_error)
			strings.write_string(last_error, rest)
		}
	}

	for {
		n := posix.read(read_fd, raw_data(tmp[:]), len(tmp))
		if n < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			break
		}
		if n == 0 {
			if line_len > 0 {
				handle_line(string(line_buf[:line_len]), on_progress, progress_user, &last_error)
				line_len = 0
			}
			break
		}
		for i in 0 ..< int(n) {
			b := tmp[i]
			if b == '\n' {
				handle_line(string(line_buf[:line_len]), on_progress, progress_user, &last_error)
				line_len = 0
			} else if line_len < len(line_buf) {
				line_buf[line_len] = b
				line_len += 1
			}
		}
	}
	_ = posix.close(read_fd)

	status: c.int = 0
	for {
		r := posix.waitpid(child_pid, &status, {})
		if r == child_pid {
			break
		}
		if r < 0 && posix.errno() == .EINTR {
			continue
		}
		return 1, strings.clone("waitpid failed")
	}

	code := i32(1)
	if posix.WIFEXITED(status) {
		code = i32(posix.WEXITSTATUS(status))
	} else if posix.WIFSIGNALED(status) {
		code = 128 + i32(posix.WTERMSIG(status))
	}
	if code == 0 {
		return 0, ""
	}
	msg := strings.to_string(last_error)
	return code, strings.clone(msg) if len(msg) > 0 else ""
}

// The macOS operations of `konbu setup`. All calls run on the main thread of that command.
// The caller adds the output procedures, and removes what it does not want.
darwin_setup_ops :: proc(ctx: ^Darwin_Setup_Ctx) -> Setup_Ops {
	return Setup_Ops{
		user                        = ctx,
		resolve_app_for_bundle_id   = darwin_resolve_app_for_bundle_id,
		is_app_running              = darwin_is_app_running,
		open_app                    = darwin_open_app,
		register_bundle             = darwin_register_bundle,
		source_state                = darwin_source_state,
		source_state_now            = darwin_source_state_now,
		enable_source               = darwin_enable_source,
		open_input_sources_settings = darwin_open_input_sources_settings,
		model_installed             = darwin_model_installed,
		fetch_model                 = darwin_fetch_model if len(ctx.model_exe_path) > 0 else nil,
	}
}

// Bring an application that is already running to the front.
activate_process :: proc(pid: i32) -> bool {
	if pid <= 0 {
		return false
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ra_cls := Setup_ObjC_Id(ObjC.objc_lookUpClass("NSRunningApplication"))
	if ra_cls == nil {
		return false
	}
	app := intrinsics.objc_send(Setup_ObjC_Id, ra_cls, "runningApplicationWithProcessIdentifier:", pid)
	if app == nil || bool(intrinsics.objc_send(NS.BOOL, app, "isTerminated")) {
		return false
	}
	// NSApplicationActivateAllWindows
	return bool(intrinsics.objc_send(NS.BOOL, app, "activateWithOptions:", NS.UInteger(1)))
}

// Starts the settings window in a session of its own, so that it outlives the terminal, and
// does not wait for it. `args` never holds text of the user.
start_settings_window :: proc(args: []string) -> bool {
	argv := make([]cstring, len(args) + 1)
	if argv == nil {
		return false
	}
	defer {
		for a in argv {
			delete(a)
		}
		delete(argv)
	}
	for a, i in args {
		if strings.index_byte(a, 0) >= 0 {
			return false
		}
		cs, err := strings.clone_to_cstring(a)
		if err != nil {
			return false
		}
		argv[i] = cs
	}
	pid, _ := spawn_child(argv, -1, true)
	return pid > 0
}

#+build darwin
package imk

// macOS platform implementations for `Auto_Download_Ops`:
//   - NWPathMonitor (Network.framework) for expensive/constrained/offline detection
//   - statvfs for free disk space (>= 2 GB)
//   - posix_spawn (direct, never via a shell) + DISPATCH_SOURCE_TYPE_READ + NOTE_EXIT
//   - non-blocking flock probe on `<models_dir>/.download.lock` + `.download.status`
// Zero logging (`core:fmt` / `core:log` forbidden in `imk`, design 13).

import "base:runtime"
import "core:c"
import "core:strings"
import "core:sys/posix"

foreign import autodl_system_lib "system:System.framework"
foreign import autodl_network_lib "system:Network.framework"

@(private = "file")
autodl_posix_spawn_file_actions_t :: distinct rawptr
@(private = "file")
autodl_posix_spawnattr_t :: distinct rawptr
@(private = "file")
AUTODL_POSIX_SPAWN_CLOEXEC_DEFAULT :: c.short(0x4000)
@(private = "file")
AUTODL_LOCK_EX :: c.int(0x02)
@(private = "file")
AUTODL_LOCK_NB :: c.int(0x04)
@(private = "file")
AUTODL_LOCK_UN :: c.int(0x08)

@(private = "file", default_calling_convention = "c")
foreign autodl_system_lib {
	@(link_name = "posix_spawn")
	autodl_posix_spawn :: proc(
		pid: ^posix.pid_t,
		path: cstring,
		file_actions: ^autodl_posix_spawn_file_actions_t,
		attrp: ^autodl_posix_spawnattr_t,
		argv: [^]cstring,
		envp: [^]cstring,
	) -> c.int ---
	@(link_name = "posix_spawn_file_actions_init")
	autodl_fa_init :: proc(actions: ^autodl_posix_spawn_file_actions_t) -> c.int ---
	@(link_name = "posix_spawn_file_actions_destroy")
	autodl_fa_destroy :: proc(actions: ^autodl_posix_spawn_file_actions_t) -> c.int ---
	@(link_name = "posix_spawn_file_actions_adddup2")
	autodl_fa_adddup2 :: proc(actions: ^autodl_posix_spawn_file_actions_t, fd: posix.FD, newfd: posix.FD) -> c.int ---
	@(link_name = "posix_spawn_file_actions_addopen")
	autodl_fa_addopen :: proc(actions: ^autodl_posix_spawn_file_actions_t, fd: posix.FD, path: cstring, oflag: c.int, mode: posix.mode_t) -> c.int ---
	@(link_name = "posix_spawnattr_init")
	autodl_attr_init :: proc(attr: ^autodl_posix_spawnattr_t) -> c.int ---
	@(link_name = "posix_spawnattr_destroy")
	autodl_attr_destroy :: proc(attr: ^autodl_posix_spawnattr_t) -> c.int ---
	@(link_name = "posix_spawnattr_setflags")
	autodl_attr_setflags :: proc(attr: ^autodl_posix_spawnattr_t, flags: c.short) -> c.int ---
	@(link_name = "_NSGetEnviron")
	autodl_ns_get_environ :: proc() -> ^[^]cstring ---
	@(link_name = "pthread_main_np")
	autodl_pthread_main_np :: proc() -> i32 ---
	@(link_name = "flock")
	autodl_flock :: proc(fd: posix.FD, op: c.int) -> c.int ---
}

@(private = "file", default_calling_convention = "c")
foreign autodl_network_lib {
	// Anchor Network.framework linkage for client_call.m NWPathMonitor calls.
	nw_path_monitor_create :: proc() -> rawptr ---
}

@(private = "file", default_calling_convention = "c")
foreign {
	konbu_net_monitor_create :: proc(handler: proc "c" (status: i32, ctx: rawptr), ctx: rawptr) -> rawptr ---
	konbu_net_monitor_destroy :: proc(handle: rawptr) ---
	konbu_free_disk_bytes :: proc(path: cstring, out_bytes: ^u64) -> bool ---
	konbu_fd_read_watch_create :: proc(fd: i32, handler: proc "c" (fd: i32, ctx: rawptr), ctx: rawptr) -> rawptr ---
	konbu_fd_read_watch_destroy :: proc(watch: rawptr) ---
	@(link_name = "konbu_proc_watch_create")
	autodl_proc_watch_create :: proc(pid: i32, handler: proc "c" (pid: i32, ctx: rawptr), ctx: rawptr) -> rawptr ---
	@(link_name = "konbu_proc_watch_destroy")
	autodl_proc_watch_destroy :: proc(watch: rawptr) ---
	@(link_name = "konbu_reap_pid_async")
	autodl_reap_pid_async :: proc(pid: i32) ---
	@(link_name = "konbu_privacy_timer_create")
	autodl_timer_create :: proc(handler: proc "c" (rawptr), ctx: rawptr) -> rawptr ---
	@(link_name = "konbu_privacy_timer_arm")
	autodl_timer_arm :: proc(timer: rawptr, delay_ns: i64, leeway_ns: u64) ---
	@(link_name = "konbu_privacy_timer_destroy")
	autodl_timer_destroy :: proc(timer: rawptr) ---
}

@(private = "file")
autodl_on_main :: proc "contextless" () -> bool {
	return autodl_pthread_main_np() == 1
}

@(private = "file")
Net_Mon_Box :: struct {
	allocator: runtime.Allocator,
	native:    rawptr,
	host:      ^Auto_Download_Host,
	cb:        proc(host: ^Auto_Download_Host, state: Network_State),
}

@(private = "file")
darwin_net_cb :: proc "c" (code: i32, ctx: rawptr) {
	if !autodl_on_main() {
		return
	}
	context = runtime.default_context()
	box := (^Net_Mon_Box)(ctx)
	if box == nil || box.cb == nil || box.host == nil {
		return
	}
	st: Network_State = .Offline
	switch code {
	case 0: st = .Ok
	case 1: st = .Offline
	case 2: st = .Expensive
	case 3: st = .Constrained
	}
	box.cb(box.host, st)
}

@(private = "package")
darwin_start_net_monitor :: proc(
	user: rawptr,
	host: ^Auto_Download_Host,
	cb: proc(host: ^Auto_Download_Host, state: Network_State),
) -> rawptr {
	_ = user
	_ = nw_path_monitor_create // anchor Network.framework symbol
	if host == nil || cb == nil || !autodl_on_main() {
		return nil
	}
	al := host.allocator
	box, err := new(Net_Mon_Box, al)
	if err != nil || box == nil {
		return nil
	}
	box.allocator = al
	box.host = host
	box.cb = cb
	box.native = konbu_net_monitor_create(darwin_net_cb, rawptr(box))
	if box.native == nil {
		free(box, al)
		return nil
	}
	return rawptr(box)
}

@(private = "package")
darwin_stop_net_monitor :: proc(user: rawptr, handle: rawptr) {
	_ = user
	if handle == nil {
		return
	}
	box := (^Net_Mon_Box)(handle)
	al := box.allocator
	if box.native != nil {
		konbu_net_monitor_destroy(box.native)
		box.native = nil
	}
	box^ = {}
	free(box, al)
}

@(private = "package")
darwin_free_disk_bytes :: proc(user: rawptr, path: string) -> (u64, bool) {
	_ = user
	if len(path) == 0 {
		return 0, false
	}
	// Walk up to the first existing parent directory if models_dir does not exist yet.
	cur := path
	buf: [1024]u8
	for len(cur) > 0 {
		if len(cur) < len(buf) {
			copy(buf[:len(cur)], transmute([]u8)cur)
			buf[len(cur)] = 0
			avail: u64 = 0
			if konbu_free_disk_bytes(cstring(&buf[0]), &avail) {
				return avail, true
			}
		}
		// Strip trailing slash then last component.
		trimmed := strings.trim_right(cur, "/")
		if len(trimmed) == 0 {
			break
		}
		slash := strings.last_index_byte(trimmed, '/')
		if slash < 0 {
			break
		}
		if slash == 0 {
			cur = "/"
		} else {
			cur = trimmed[:slash]
		}
		if cur == "/" {
			avail: u64 = 0
			if konbu_free_disk_bytes("/", &avail) {
				return avail, true
			}
			break
		}
	}
	return 0, false
}

@(private = "file")
Fetch_Child_Box :: struct {
	allocator:  runtime.Allocator,
	host:       ^Auto_Download_Host,
	pid:        i32,
	read_fd:    i32,
	read_watch: rawptr,
	proc_watch: rawptr,
	on_line:    proc(host: ^Auto_Download_Host, line: string),
	on_exit:    proc(host: ^Auto_Download_Host, exit_code: i32),
	line_buf:   [512]u8,
	line_len:   int,
	finished:   bool,
}

@(private = "file")
flush_child_lines :: proc(box: ^Fetch_Child_Box, fd: i32) {
	if box == nil || fd < 0 {
		return
	}
	tmp: [512]u8
	for {
		n := posix.read(posix.FD(fd), raw_data(tmp[:]), len(tmp))
		if n < 0 {
			e := posix.errno()
			if e == .EINTR {
				continue
			}
			// EAGAIN/EWOULDBLOCK or other error: done draining for now.
			break
		}
		if n == 0 {
			if box.line_len > 0 && box.on_line != nil {
				box.on_line(box.host, string(box.line_buf[:box.line_len]))
				box.line_len = 0
			}
			if box.read_watch != nil {
				konbu_fd_read_watch_destroy(box.read_watch)
				box.read_watch = nil
				box.read_fd = -1
			}
			break
		}
		for i in 0 ..< int(n) {
			b := tmp[i]
			if b == '\n' {
				if box.on_line != nil && box.line_len > 0 {
					box.on_line(box.host, string(box.line_buf[:box.line_len]))
				}
				box.line_len = 0
			} else if box.line_len < len(box.line_buf) {
				box.line_buf[box.line_len] = b
				box.line_len += 1
			}
		}
	}
}

@(private = "file")
darwin_fetch_read_cb :: proc "c" (fd: i32, ctx: rawptr) {
	if !autodl_on_main() {
		return
	}
	context = runtime.default_context()
	box := (^Fetch_Child_Box)(ctx)
	if box == nil || box.finished {
		return
	}
	flush_child_lines(box, fd)
}

@(private = "file")
darwin_fetch_exit_cb :: proc "c" (pid: i32, ctx: rawptr) {
	if !autodl_on_main() {
		return
	}
	context = runtime.default_context()
	box := (^Fetch_Child_Box)(ctx)
	if box == nil || box.finished || box.pid != pid {
		return
	}
	status: c.int = 0
	exit_code := i32(1)
	reaped := false
	// NOTE_EXIT is one-shot and on XNU can fire microseconds before p_stat reaches SZOMB;
	// try WNOHANG first, and if 0 fall back to blocking waitpid (process is already exiting).
	flags := posix.Wait_Flags{.NOHANG}
	for {
		r := posix.waitpid(posix.pid_t(pid), &status, flags)
		if r == posix.pid_t(pid) {
			if posix.WIFEXITED(status) {
				exit_code = i32(posix.WEXITSTATUS(status))
			} else if posix.WIFSIGNALED(status) {
				exit_code = 128 + i32(posix.WTERMSIG(status))
			}
			reaped = true
			break
		}
		if r == 0 && flags != {} {
			flags = {}
			continue
		}
		if r == 0 {
			return
		}
		e := posix.errno()
		if e == .EINTR {
			continue
		}
		reaped = true
		break
	}
	if !reaped {
		return
	}
	// Drain any buffered stdout lines (e.g. final ERROR line) before closing read_fd,
	// in case GCD delivered NOTE_EXIT before DISPATCH_SOURCE_TYPE_READ.
	if box.read_watch != nil && box.read_fd >= 0 {
		flush_child_lines(box, box.read_fd)
	}
	if box.line_len > 0 && box.on_line != nil {
		box.on_line(box.host, string(box.line_buf[:box.line_len]))
		box.line_len = 0
	}
	box.finished = true
	if box.read_watch != nil {
		konbu_fd_read_watch_destroy(box.read_watch)
		box.read_watch = nil
		box.read_fd = -1
	}
	if box.proc_watch != nil {
		autodl_proc_watch_destroy(box.proc_watch)
		box.proc_watch = nil
	}
	host := box.host
	cb := box.on_exit
	al := box.allocator
	free(box, al)
	if cb != nil {
		cb(host, exit_code)
	}
}

@(private = "file")
autodl_has_nul :: proc "contextless" (s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == 0 {
			return true
		}
	}
	return false
}

@(private = "package")
darwin_spawn_fetch :: proc(
	user: rawptr,
	host: ^Auto_Download_Host,
	exe_path: string,
	model_name: string,
	models_dir: string,
	manifest_path: string,
	on_line: proc(host: ^Auto_Download_Host, line: string),
	on_exit: proc(host: ^Auto_Download_Host, exit_code: i32),
) -> (pid: i32, handle: rawptr, ok: bool) {
	_ = user
	if host == nil || !autodl_on_main() || len(exe_path) == 0 || len(model_name) == 0 || len(models_dir) == 0 {
		return 0, nil, false
	}
	if autodl_has_nul(exe_path) || autodl_has_nul(model_name) || autodl_has_nul(models_dir) || autodl_has_nul(manifest_path) {
		return 0, nil, false
	}

	al := host.allocator
	cstrs, cerr := make([dynamic]cstring, 0, 10, al)
	if cerr != nil {
		return 0, nil, false
	}
	defer {
		for cs in cstrs {
			if cs != nil {
				delete(cs, al)
			}
		}
		delete(cstrs)
	}

	push :: proc(list: ^[dynamic]cstring, s: string, al: runtime.Allocator) -> bool {
		cs, err := strings.clone_to_cstring(s, al)
		if err != nil {
			return false
		}
		if _, aerr := append(list, cs); aerr != nil {
			delete(cs, al)
			return false
		}
		return true
	}

	if !push(&cstrs, exe_path, al) { return 0, nil, false }
	if !push(&cstrs, "fetch", al) { return 0, nil, false }
	if !push(&cstrs, model_name, al) { return 0, nil, false }
	if !push(&cstrs, "--dir", al) { return 0, nil, false }
	if !push(&cstrs, models_dir, al) { return 0, nil, false }
	if len(manifest_path) > 0 {
		if !push(&cstrs, "--manifest", al) { return 0, nil, false }
		if !push(&cstrs, manifest_path, al) { return 0, nil, false }
	}
	if !push(&cstrs, "--progress", al) { return 0, nil, false }
	if _, nerr := append(&cstrs, cstring(nil)); nerr != nil {
		return 0, nil, false
	}

	fds: [2]posix.FD
	if posix.pipe(&fds) != .OK {
		return 0, nil, false
	}
	read_fd := fds[0]
	write_fd := fds[1]

	// Make read_fd non-blocking so main-queue drain callbacks never stall typing.
	flags := posix.fcntl(read_fd, .GETFL)
	if flags >= 0 {
		_ = posix.fcntl(read_fd, .SETFL, flags | c.int(posix.O_NONBLOCK))
	}

	actions: autodl_posix_spawn_file_actions_t
	if autodl_fa_init(&actions) != 0 {
		_ = posix.close(read_fd)
		_ = posix.close(write_fd)
		return 0, nil, false
	}
	defer _ = autodl_fa_destroy(&actions)

	if autodl_fa_addopen(&actions, posix.STDIN_FILENO, "/dev/null", c.int(posix.O_RDONLY), {}) != 0 ||
	   autodl_fa_adddup2(&actions, write_fd, posix.STDOUT_FILENO) != 0 ||
	   autodl_fa_addopen(&actions, posix.STDERR_FILENO, "/dev/null", c.int(posix.O_WRONLY), {}) != 0 {
		_ = posix.close(read_fd)
		_ = posix.close(write_fd)
		return 0, nil, false
	}

	attr: autodl_posix_spawnattr_t
	if autodl_attr_init(&attr) != 0 {
		_ = posix.close(read_fd)
		_ = posix.close(write_fd)
		return 0, nil, false
	}
	defer _ = autodl_attr_destroy(&attr)

	if autodl_attr_setflags(&attr, AUTODL_POSIX_SPAWN_CLOEXEC_DEFAULT) != 0 {
		_ = posix.close(read_fd)
		_ = posix.close(write_fd)
		return 0, nil, false
	}

	envp := autodl_ns_get_environ()^
	child_pid: posix.pid_t = 0
	rc := autodl_posix_spawn(&child_pid, cstrs[0], &actions, &attr, raw_data(cstrs), envp)
	_ = posix.close(write_fd)
	if rc != 0 || child_pid <= 0 {
		_ = posix.close(read_fd)
		return 0, nil, false
	}

	box, berr := new(Fetch_Child_Box, al)
	if berr != nil || box == nil {
		_ = posix.kill(child_pid, .SIGTERM)
		_ = posix.close(read_fd)
		autodl_reap_pid_async(i32(child_pid))
		return 0, nil, false
	}
	box.allocator = al
	box.host = host
	box.pid = i32(child_pid)
	box.read_fd = -1
	box.on_line = on_line
	box.on_exit = on_exit
	box.read_watch = konbu_fd_read_watch_create(i32(read_fd), darwin_fetch_read_cb, rawptr(box))
	if box.read_watch != nil {
		box.read_fd = i32(read_fd)
	} else {
		_ = posix.close(read_fd)
	}
	box.proc_watch = autodl_proc_watch_create(box.pid, darwin_fetch_exit_cb, rawptr(box))
	if box.proc_watch == nil {
		box.finished = true
		if box.read_watch != nil {
			konbu_fd_read_watch_destroy(box.read_watch)
			box.read_watch = nil
			box.read_fd = -1
		}
		_ = posix.kill(child_pid, .SIGTERM)
		autodl_reap_pid_async(box.pid)
		free(box, al)
		return 0, nil, false
	}
	return box.pid, rawptr(box), true
}

@(private = "package")
darwin_stop_fetch :: proc(user: rawptr, handle: rawptr, pid: i32) {
	_ = user
	if pid > 0 {
		_ = posix.kill(posix.pid_t(pid), .SIGTERM)
	}
	if handle != nil {
		box := (^Fetch_Child_Box)(handle)
		box.finished = true
		if box.read_watch != nil {
			konbu_fd_read_watch_destroy(box.read_watch)
			box.read_watch = nil
			box.read_fd = -1
		}
		if box.proc_watch != nil {
			autodl_proc_watch_destroy(box.proc_watch)
			box.proc_watch = nil
		}
		al := box.allocator
		free(box, al)
	}
	if pid > 0 {
		// Hand off reaping to a detached NOTE_EXIT reaper owning only `pid` so the child
		// is never leaked as a zombie after its SIGTERM cleanup finishes.
		autodl_reap_pid_async(pid)
	}
}

@(private = "file")
Retry_Timer_Box :: struct {
	allocator: runtime.Allocator,
	native:    rawptr,
	host:      ^Auto_Download_Host,
	cb:        proc(host: ^Auto_Download_Host),
}

@(private = "file")
darwin_retry_timer_cb :: proc "c" (ctx: rawptr) {
	if !autodl_on_main() {
		return
	}
	context = runtime.default_context()
	box := (^Retry_Timer_Box)(ctx)
	if box == nil || box.cb == nil || box.host == nil {
		return
	}
	box.cb(box.host)
}

@(private = "package")
darwin_arm_retry_timer :: proc(
	user: rawptr,
	host: ^Auto_Download_Host,
	delay_ns: i64,
	cb: proc(host: ^Auto_Download_Host),
) {
	_ = user
	if host == nil || cb == nil || !autodl_on_main() {
		return
	}
	box := (^Retry_Timer_Box)(host.retry_timer)
	if box == nil {
		b, err := new(Retry_Timer_Box, host.allocator)
		if err != nil || b == nil {
			return
		}
		b.allocator = host.allocator
		b.host = host
		b.cb = cb
		b.native = autodl_timer_create(darwin_retry_timer_cb, rawptr(b))
		if b.native == nil {
			free(b, host.allocator)
			return
		}
		host.retry_timer = rawptr(b)
		box = b
	} else {
		box.cb = cb
	}
	d := delay_ns
	if d < 1_000_000 {
		d = 1_000_000
	}
	leeway := u64(min(d / 8, i64(1_000_000_000)))
	autodl_timer_arm(box.native, d, leeway)
}

@(private = "package")
darwin_disarm_retry_timer :: proc(user: rawptr, host: ^Auto_Download_Host) {
	_ = user
	if host == nil || host.retry_timer == nil {
		return
	}
	box := (^Retry_Timer_Box)(host.retry_timer)
	host.retry_timer = nil
	al := box.allocator
	if box.native != nil {
		autodl_timer_destroy(box.native)
		box.native = nil
	}
	free(box, al)
}

@(private = "file")
join_path_stack :: proc "contextless" (dir, leaf: string, buf: []u8) -> (cstring, bool) {
	trimmed := dir
	for len(trimmed) > 0 && trimmed[len(trimmed) - 1] == '/' {
		trimmed = trimmed[:len(trimmed) - 1]
	}
	need := len(trimmed) + 1 + len(leaf)
	if len(trimmed) == 0 || need + 1 > len(buf) {
		return nil, false
	}
	copy(buf[:len(trimmed)], transmute([]u8)trimmed)
	buf[len(trimmed)] = '/'
	copy(buf[len(trimmed) + 1:need], transmute([]u8)leaf)
	buf[need] = 0
	return cstring(&buf[0]), true
}

@(private = "file")
parse_int_ascii :: proc "contextless" (s: string) -> (int, bool) {
	if len(s) == 0 {
		return 0, false
	}
	v := 0
	for i in 0 ..< len(s) {
		ch := s[i]
		if ch < '0' || ch > '9' {
			return 0, false
		}
		if v > 10000 {
			return 10000, true
		}
		v = v * 10 + int(ch - '0')
	}
	return v, true
}

@(private = "package")
darwin_read_external_download :: proc(
	user: rawptr,
	models_dir: string,
	model_buf: []u8,
) -> (active: bool, model_name: string, percent: int) {
	_ = user
	if len(models_dir) == 0 {
		return false, "", 0
	}
	lock_buf: [1024]u8
	clock, ok1 := join_path_stack(models_dir, ".download.lock", lock_buf[:])
	if !ok1 {
		return false, "", 0
	}
	fd := posix.open(clock, {.RDWR, .NOFOLLOW, .CLOEXEC})
	if fd < 0 {
		return false, "", 0
	}
	if autodl_flock(fd, AUTODL_LOCK_EX | AUTODL_LOCK_NB) == 0 {
		_ = autodl_flock(fd, AUTODL_LOCK_UN)
		_ = posix.close(fd)
		return false, "", 0
	}
	e := posix.errno()
	_ = posix.close(fd)
	if e != .EWOULDBLOCK && e != .EAGAIN {
		return false, "", 0
	}

	// Lock is held by a live process; read .download.status for model & percent.
	status_buf: [1024]u8
	cstatus, ok2 := join_path_stack(models_dir, ".download.status", status_buf[:])
	if !ok2 {
		return true, "", 0
	}
	sfd := posix.open(cstatus, {.NOFOLLOW, .CLOEXEC})
	if sfd < 0 {
		return true, "", 0
	}
	defer _ = posix.close(sfd)

	raw: [1024]u8
	n := posix.read(sfd, raw_data(raw[:]), len(raw))
	if n <= 0 {
		return true, "", 0
	}
	text := string(raw[:int(n)])
	pct := 0
	mlen := 0
	rem := text
	for line in strings.split_lines_iterator(&rem) {
		eq := strings.index_byte(line, '=')
		if eq <= 0 {
			continue
		}
		k := line[:eq]
		v := line[eq + 1:]
		if k == "model" {
			mlen = min(len(v), len(model_buf))
			if mlen > 0 {
				copy(model_buf[:mlen], transmute([]u8)v[:mlen])
			}
		} else if k == "percent" {
			if p, pok := parse_int_ascii(v); pok {
				pct = clamp(p, 0, 100)
			}
		}
	}
	return true, string(model_buf[:mlen]), pct
}

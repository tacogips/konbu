package model_fetch

// flock-guarded staging directory management and parent-death-safe, size-bounded,
// stall-bounded curl download transport (LL1, LL6).

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:time"

when ODIN_OS == .Darwin {
	foreign import libc "system:System"
} else {
	foreign import libc "system:c"
}

@(private = "file", default_calling_convention = "c")
foreign libc {
	flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

when ODIN_OS == .Darwin {
	@(private = "file")
	posix_spawn_file_actions_t :: distinct rawptr
	@(private = "file")
	posix_spawnattr_t :: distinct rawptr
	@(private = "file")
	POSIX_SPAWN_CLOEXEC_DEFAULT :: c.short(0x4000)

	@(private = "file", default_calling_convention = "c")
	foreign libc {
		posix_spawn_file_actions_init    :: proc(actions: ^posix_spawn_file_actions_t) -> c.int ---
		posix_spawn_file_actions_destroy :: proc(actions: ^posix_spawn_file_actions_t) -> c.int ---
		posix_spawn_file_actions_adddup2 :: proc(actions: ^posix_spawn_file_actions_t, fd: posix.FD, newfd: posix.FD) -> c.int ---
		posix_spawnattr_init             :: proc(attr: ^posix_spawnattr_t) -> c.int ---
		posix_spawnattr_destroy          :: proc(attr: ^posix_spawnattr_t) -> c.int ---
		posix_spawnattr_setflags         :: proc(attr: ^posix_spawnattr_t, flags: c.short) -> c.int ---
	}
}

when ODIN_OS == .Darwin {
	@(private = "file")
	Curl_Proc :: struct {
		pid: posix.pid_t,
	}
} else {
	@(private = "file")
	Curl_Proc :: struct {
		handle: os.Process,
	}
}

@(private = "file")
start_curl_proc :: proc(
	cmd: []string,
	ctrl_r, stdout_w, stderr_w: ^os.File,
	allocator: runtime.Allocator,
) -> (Curl_Proc, string, bool) {
	when ODIN_OS == .Darwin {
		cargv, aerr := make([]cstring, len(cmd) + 1, allocator)
		if aerr != nil {
			return {}, strings.clone("out of memory", allocator), false
		}
		defer {
			for s in cargv {
				if s != nil {
					delete(s, allocator)
				}
			}
			delete(cargv, allocator)
		}
		for arg, i in cmd {
			cs, cerr := strings.clone_to_cstring(arg, allocator)
			if cerr != nil {
				return {}, strings.clone("out of memory", allocator), false
			}
			cargv[i] = cs
		}

		actions: posix_spawn_file_actions_t
		if posix_spawn_file_actions_init(&actions) != 0 {
			return {}, strings.clone("posix_spawn_file_actions_init failed", allocator), false
		}
		defer _ = posix_spawn_file_actions_destroy(&actions)

		if posix_spawn_file_actions_adddup2(&actions, posix.FD(os.fd(ctrl_r)), posix.STDIN_FILENO) != 0 ||
		   posix_spawn_file_actions_adddup2(&actions, posix.FD(os.fd(stdout_w)), posix.STDOUT_FILENO) != 0 ||
		   posix_spawn_file_actions_adddup2(&actions, posix.FD(os.fd(stderr_w)), posix.STDERR_FILENO) != 0 {
			return {}, strings.clone("posix_spawn_file_actions_adddup2 failed", allocator), false
		}

		attr: posix_spawnattr_t
		if posix_spawnattr_init(&attr) != 0 {
			return {}, strings.clone("posix_spawnattr_init failed", allocator), false
		}
		defer _ = posix_spawnattr_destroy(&attr)

		if posix_spawnattr_setflags(&attr, POSIX_SPAWN_CLOEXEC_DEFAULT) != 0 {
			return {}, strings.clone("posix_spawnattr_setflags failed", allocator), false
		}

		pid: posix.pid_t = 0
		rc := posix.posix_spawn(&pid, cargv[0], &actions, &attr, raw_data(cargv), posix.environ)
		if rc != .NONE || pid <= 0 {
			return {}, fmt.aprintf("curl start error: %v", rc, allocator = allocator), false
		}
		return Curl_Proc{pid = pid}, "", true
	} else {
		proc_handle, serr := os.process_start(os.Process_Desc{
			command = cmd,
			stdin   = ctrl_r,
			stdout  = stdout_w,
			stderr  = stderr_w,
		})
		if serr != nil {
			return {}, fmt.aprintf("curl start error: %v", serr, allocator = allocator), false
		}
		return Curl_Proc{handle = proc_handle}, "", true
	}
}

@(private = "file")
wait_curl_pid_blocking :: proc(pid: posix.pid_t) -> (status: c.int, ok: bool) {
	for {
		r := posix.waitpid(pid, &status, {})
		if r == pid {
			return status, true
		}
		if r < 0 && posix.errno() == .EINTR {
			continue
		}
		return 0, false
	}
}

@(private = "file")
stop_and_reap_curl_proc :: proc(ctrl_w: ^os.File, ctrl_closed: ^bool, proc_h: Curl_Proc) {
	if !ctrl_closed^ {
		os.close(ctrl_w)
		ctrl_closed^ = true
	}
	when ODIN_OS == .Darwin {
		deadline := time.tick_add(time.tick_now(), 1 * time.Second)
		status: c.int = 0
		for {
			r := posix.waitpid(proc_h.pid, &status, {.NOHANG})
			if r == proc_h.pid {
				return
			}
			if r < 0 {
				if posix.errno() == .EINTR {
					continue
				}
				return
			}
			if time.tick_diff(time.tick_now(), deadline) <= 0 {
				break
			}
			time.sleep(5 * time.Millisecond)
		}
		_ = posix.kill(proc_h.pid, .SIGKILL)
		_, _ = wait_curl_pid_blocking(proc_h.pid)
	} else {
		if _, werr := os.process_wait(proc_h.handle, 1 * time.Second); werr != nil {
			_ = os.process_kill(proc_h.handle)
			_, _ = os.process_wait(proc_h.handle)
		}
	}
}

@(private = "file")
wait_curl_proc :: proc(
	proc_h: Curl_Proc,
	allocator: runtime.Allocator,
) -> (exited: bool, exit_code: int, sig: int, err_msg: string, ok: bool) {
	when ODIN_OS == .Darwin {
		status, wok := wait_curl_pid_blocking(proc_h.pid)
		if !wok {
			return false, 0, 0, fmt.aprintf("curl wait error: %v", posix.errno(), allocator = allocator), false
		}
		if posix.WIFEXITED(status) {
			return true, int(posix.WEXITSTATUS(status)), 0, "", true
		}
		if posix.WIFSIGNALED(status) {
			s := int(posix.WTERMSIG(status))
			return false, s, s, "", true
		}
		return false, int(status), 0, "", true
	} else {
		state, werr := os.process_wait(proc_h.handle)
		if werr != nil {
			return false, 0, 0, fmt.aprintf("curl wait error: %v", werr, allocator = allocator), false
		}
		return state.exited, state.exit_code, state.signal, "", true
	}
}

@(private = "file")
LOCK_EX :: c.int(0x02)
@(private = "file")
LOCK_NB :: c.int(0x04)
@(private = "file")
LOCK_UN :: c.int(0x08)

@(private = "file")
write_all_fd :: proc(fd: posix.FD, bytes: []u8) -> bool {
	off := 0
	for off < len(bytes) {
		rem := len(bytes) - off
		n := posix.write(fd, raw_data(bytes[off:]), uint(rem))
		if n < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			return false
		}
		if n == 0 {
			return false
		}
		off += int(n)
	}
	return true
}

@(private = "file")
fd_matches_path :: proc(fd: posix.FD, path: cstring) -> bool {
	st_fd: posix.stat_t
	st_path: posix.stat_t
	if posix.fstat(fd, &st_fd) != .OK || posix.stat(path, &st_path) != .OK {
		return false
	}
	return st_fd.st_dev == st_path.st_dev && st_fd.st_ino == st_path.st_ino
}

@(private)
cleanup_stale_staging :: proc(model_dir: string, allocator: runtime.Allocator) {
	entries, derr := os.read_all_directory_by_path(model_dir, allocator)
	if derr != nil {
		return
	}
	defer os.file_info_slice_delete(entries, allocator)

	live_stems := make([dynamic]string, 0, 4, allocator)
	defer {
		for s in live_stems { delete(s, allocator) }
		delete(live_stems)
	}

	for ent in entries {
		if !strings.has_prefix(ent.name, ".staging-") || !strings.has_suffix(ent.name, ".lock") {
			continue
		}
		stem := ent.name[:len(ent.name) - len(".lock")]
		lock_path, lerr := filepath.join({model_dir, ent.name}, allocator)
		if lerr != nil {
			continue
		}
		clock, cerr := strings.clone_to_cstring(lock_path, allocator)
		delete(lock_path, allocator)
		if cerr != nil {
			continue
		}
		fd := posix.open(clock, {.RDWR, .CLOEXEC})
		if fd < 0 {
			delete(clock, allocator)
			continue
		}
		if flock(fd, LOCK_EX | LOCK_NB) != 0 {
			_ = posix.close(fd)
			delete(clock, allocator)
			if cloned, clerr := strings.clone(stem, allocator); clerr == nil {
				_, _ = append(&live_stems, cloned)
			}
			continue
		}
		if !fd_matches_path(fd, clock) {
			_ = posix.close(fd)
			delete(clock, allocator)
			continue
		}
		if dir_path, djerr := filepath.join({model_dir, stem}, allocator); djerr == nil {
			_ = os.remove_all(dir_path)
			delete(dir_path, allocator)
		}
		_ = posix.unlink(clock)
		_ = flock(fd, LOCK_UN)
		_ = posix.close(fd)
		delete(clock, allocator)
	}

	for ent in entries {
		if !strings.has_prefix(ent.name, ".staging-") || strings.has_suffix(ent.name, ".lock") {
			continue
		}
		is_live := false
		for s in live_stems {
			if s == ent.name {
				is_live = true
				break
			}
		}
		if is_live {
			continue
		}
		lock_name := fmt.aprintf("%s.lock", ent.name, allocator = allocator)
		lock_path, ljerr := filepath.join({model_dir, lock_name}, allocator)
		delete(lock_name, allocator)
		if ljerr != nil {
			continue
		}
		has_lock := os.exists(lock_path)
		delete(lock_path, allocator)
		if has_lock {
			continue
		}
		if dir_path, djerr := filepath.join({model_dir, ent.name}, allocator); djerr == nil {
			_ = os.remove_all(dir_path)
			delete(dir_path, allocator)
		}
	}
}

@(private)
Staging_Handle :: struct {
	allocator: runtime.Allocator,
	dir:       string,
	lock_path: string,
	lock_fd:   posix.FD,
}

@(private)
create_locked_staging :: proc(model_dir: string, allocator: runtime.Allocator) -> (Staging_Handle, bool) {
	pid := posix.getpid()
	tick := time.tick_now()._nsec
	for attempt in 0 ..< 16 {
		stem := fmt.aprintf(".staging-%d-%d-%d", pid, tick, attempt, allocator = allocator)
		lock_name := fmt.aprintf("%s.lock", stem, allocator = allocator)
		lock_path, ljerr := filepath.join({model_dir, lock_name}, allocator)
		dir_path, djerr := filepath.join({model_dir, stem}, allocator)
		delete(stem, allocator)
		delete(lock_name, allocator)
		if ljerr != nil || djerr != nil {
			delete(lock_path, allocator)
			delete(dir_path, allocator)
			return {}, false
		}
		clock, cerr := strings.clone_to_cstring(lock_path, allocator)
		if cerr != nil {
			delete(lock_path, allocator)
			delete(dir_path, allocator)
			return {}, false
		}

		fd := posix.open(clock, {.RDWR, .CREAT, .EXCL, .CLOEXEC}, {.IRUSR, .IWUSR})
		if fd < 0 {
			errno := posix.errno()
			delete(clock, allocator)
			delete(lock_path, allocator)
			delete(dir_path, allocator)
			if errno == .EEXIST {
				continue
			}
			return {}, false
		}
		if flock(fd, LOCK_EX | LOCK_NB) != 0 {
			_ = posix.close(fd)
			delete(clock, allocator)
			delete(lock_path, allocator)
			delete(dir_path, allocator)
			continue
		}
		if !fd_matches_path(fd, clock) {
			_ = posix.close(fd)
			delete(clock, allocator)
			delete(lock_path, allocator)
			delete(dir_path, allocator)
			continue
		}
		if !mkdir_p(dir_path) {
			_ = posix.unlink(clock)
			_ = posix.close(fd)
			delete(clock, allocator)
			delete(lock_path, allocator)
			delete(dir_path, allocator)
			return {}, false
		}
		delete(clock, allocator)
		return Staging_Handle{
			allocator = allocator,
			dir       = dir_path,
			lock_path = lock_path,
			lock_fd   = fd,
		}, true
	}
	return {}, false
}

@(private)
destroy_locked_staging :: proc(st: ^Staging_Handle) {
	if st == nil {
		return
	}
	if len(st.dir) > 0 {
		_ = os.remove_all(st.dir)
		delete(st.dir, st.allocator)
	}
	if len(st.lock_path) > 0 {
		if clock, cerr := strings.clone_to_cstring(st.lock_path, st.allocator); cerr == nil {
			_ = posix.unlink(clock)
			delete(clock, st.allocator)
		}
		delete(st.lock_path, st.allocator)
	}
	if st.lock_fd >= 0 {
		_ = flock(st.lock_fd, LOCK_UN) // also when a process forked meanwhile shares the open file
		_ = posix.close(st.lock_fd)
	}
	st^ = {lock_fd = -1}
}

// Runs /usr/bin/curl under a POSIX sh wrapper whose background watcher blocks on
// stdin (duped to fd 3). If the parent closes the control pipe, cancels, or crashes
// (even SIGKILL while curl is blocked on a FIFO/socket), the kernel closes fd 3,
// waking `read _ <&3` which immediately sends SIGKILL to curl.
@(private = "file")
CURL_WRAPPER_SCRIPT :: `exec 3<&0; /usr/bin/curl "$@" </dev/null 3<&- & p=$!; (read _ <&3; kill -KILL $p 2>/dev/null) >/dev/null 2>&1 & w=$!; wait $p; rc=$?; kill -KILL $w 2>/dev/null; wait $w 2>/dev/null; exit $rc`

@(private)
download_via_curl :: proc(
	url: string,
	dest_path: string,
	allow_file_proto: bool,
	opts: Fetch_Options,
	dl_lock: ^Download_Lock_Handle,
	file_idx: int,
	file_count: int,
	file_name: string,
	file_size: u64,
	base_bytes_done: u64,
	total_bytes: u64,
	allocator := context.allocator,
) -> (ok: bool, cancelled: bool, err_msg: string) {
	connect_secs := opts.connect_timeout_secs if opts.connect_timeout_secs > 0 else DEFAULT_CONNECT_TIMEOUT_SECS
	stall_ms := opts.stall_timeout_ms if opts.stall_timeout_ms > 0 else DEFAULT_STALL_TIMEOUT_MS
	speed_secs := max((stall_ms + 999) / 1000, 1)

	connect_str := fmt.aprintf("%d", connect_secs, allocator = allocator)
	speed_str := fmt.aprintf("%d", speed_secs, allocator = allocator)
	max_size_str := fmt.aprintf("%d", file_size, allocator = allocator)
	defer {
		delete(connect_str, allocator)
		delete(speed_str, allocator)
		delete(max_size_str, allocator)
	}

	proto := "=file" if allow_file_proto else "=https"
	cmd_list := make([dynamic]string, 0, 24, allocator)
	defer delete(cmd_list)
	_, _ = append(&cmd_list,
		"/bin/sh", "-c", CURL_WRAPPER_SCRIPT, "--",
		"--proto", proto,
		"--fail",
		"--location",
		"--silent",
		"--show-error",
		"--connect-timeout", connect_str,
		"--speed-limit", "1",
		"--speed-time", speed_str,
	)
	if !allow_file_proto {
		_, _ = append(&cmd_list, "--max-filesize", max_size_str)
	}
	_, _ = append(&cmd_list, "--output", "-", url)

	cdest, cderr := strings.clone_to_cstring(dest_path, allocator)
	if cderr != nil {
		return false, false, strings.clone("out of memory", allocator)
	}
	defer delete(cdest, allocator)

	dest_fd := posix.open(cdest, {.WRONLY, .CREAT, .TRUNC}, {.IRUSR, .IWUSR})
	if dest_fd < 0 {
		return false, false, fmt.aprintf("cannot create staging file %s", dest_path, allocator = allocator)
	}
	dest_closed := false
	dest_keep := false
	defer {
		if !dest_closed {
			_ = posix.close(dest_fd)
		}
		if !dest_keep {
			_ = posix.unlink(cdest)
		}
	}

	ctrl_r, ctrl_w, p1err := os.pipe()
	if p1err != nil {
		return false, false, fmt.aprintf("pipe error: %v", p1err, allocator = allocator)
	}
	stdout_r, stdout_w, p2err := os.pipe()
	if p2err != nil {
		os.close(ctrl_r)
		os.close(ctrl_w)
		return false, false, fmt.aprintf("pipe error: %v", p2err, allocator = allocator)
	}
	stderr_r, stderr_w, p3err := os.pipe()
	if p3err != nil {
		os.close(ctrl_r)
		os.close(ctrl_w)
		os.close(stdout_r)
		os.close(stdout_w)
		return false, false, fmt.aprintf("pipe error: %v", p3err, allocator = allocator)
	}

	proc_handle, start_err, start_ok := start_curl_proc(cmd_list[:], ctrl_r, stdout_w, stderr_w, allocator)
	os.close(ctrl_r)
	os.close(stdout_w)
	os.close(stderr_w)

	ctrl_closed := false
	defer {
		if !ctrl_closed {
			os.close(ctrl_w)
		}
		os.close(stdout_r)
		os.close(stderr_r)
	}
	if !start_ok {
		return false, false, start_err
	}

	stdout_fd := posix.FD(os.fd(stdout_r))
	stderr_fd := posix.FD(os.fd(stderr_r))

	read_buf, rberr := make([]u8, 65536, allocator)
	if rberr != nil {
		stop_and_reap_curl_proc(ctrl_w, &ctrl_closed, proc_handle)
		return false, false, strings.clone("out of memory", allocator)
	}
	defer delete(read_buf, allocator)

	stderr_buf := make([dynamic]u8, 0, 256, allocator)
	defer delete(stderr_buf)

	bytes_written := u64(0)
	stdout_eof := false
	stderr_eof := false
	last_progress := time.tick_now()

	for !stdout_eof || !stderr_eof {
		if is_cancelled(opts.cancel, dl_lock) {
			stop_and_reap_curl_proc(ctrl_w, &ctrl_closed, proc_handle)
			return false, true, strings.clone("cancelled", allocator)
		}

		elapsed_ms := time.duration_milliseconds(time.tick_since(last_progress))
		if elapsed_ms >= f64(stall_ms) {
			stop_and_reap_curl_proc(ctrl_w, &ctrl_closed, proc_handle)
			return false, false, fmt.aprintf("download stalled (no data for %d ms) for %s", stall_ms, file_name, allocator = allocator)
		}

		pfds: [2]posix.pollfd
		nfds := posix.nfds_t(0)
		out_idx := -1
		err_idx := -1
		if !stdout_eof {
			out_idx = int(nfds)
			pfds[nfds] = posix.pollfd{fd = stdout_fd, events = {.IN}}
			nfds += 1
		}
		if !stderr_eof {
			err_idx = int(nfds)
			pfds[nfds] = posix.pollfd{fd = stderr_fd, events = {.IN}}
			nfds += 1
		}

		pr := posix.poll(raw_data(pfds[:]), nfds, 10)
		if pr < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			stop_and_reap_curl_proc(ctrl_w, &ctrl_closed, proc_handle)
			return false, false, fmt.aprintf("poll error during download of %s", file_name, allocator = allocator)
		}
		if pr == 0 {
			continue
		}

		if out_idx >= 0 && pfds[out_idx].revents != {} {
			n := posix.read(stdout_fd, raw_data(read_buf), uint(len(read_buf)))
			if n < 0 {
				if posix.errno() != .EINTR {
					stop_and_reap_curl_proc(ctrl_w, &ctrl_closed, proc_handle)
					return false, false, fmt.aprintf("read error during download of %s", file_name, allocator = allocator)
				}
			} else if n == 0 {
				stdout_eof = true
			} else {
				chunk_len := u64(n)
				if bytes_written > file_size || chunk_len > file_size - bytes_written {
					stop_and_reap_curl_proc(ctrl_w, &ctrl_closed, proc_handle)
					return false, false, fmt.aprintf("download exceeded expected size (%d bytes) for %s", file_size, file_name, allocator = allocator)
				}
				if !write_all_fd(dest_fd, read_buf[:int(n)]) {
					stop_and_reap_curl_proc(ctrl_w, &ctrl_closed, proc_handle)
					return false, false, fmt.aprintf("disk write failed for %s", file_name, allocator = allocator)
				}
				bytes_written += chunk_len
				last_progress = time.tick_now()

				done_now := base_bytes_done + bytes_written
				frac := 0.0
				if total_bytes > 0 {
					frac = 0.85 * (f64(done_now) / f64(total_bytes))
				}
				emit_progress(opts, Progress{
					stage       = .Downloading,
					file_index  = file_idx,
					file_count  = file_count,
					file_name   = file_name,
					bytes_done  = done_now,
					bytes_total = total_bytes,
					fraction    = frac,
				}, dl_lock)
			}
		}

		if err_idx >= 0 && pfds[err_idx].revents != {} {
			tmp_err: [512]u8
			n := posix.read(stderr_fd, raw_data(tmp_err[:]), len(tmp_err))
			if n < 0 {
				if posix.errno() != .EINTR {
					stderr_eof = true
				}
			} else if n == 0 {
				stderr_eof = true
			} else {
				_, _ = append(&stderr_buf, ..tmp_err[:int(n)])
			}
		}
	}

	exited, exit_code, sig, wait_err, wait_ok := wait_curl_proc(proc_handle, allocator)
	if !ctrl_closed {
		os.close(ctrl_w)
		ctrl_closed = true
	}
	if !wait_ok {
		return false, false, wait_err
	}

	if !exited || exit_code != 0 || sig != 0 {
		msg := strings.trim_space(string(stderr_buf[:]))
		if sig != 0 {
			if len(msg) > 0 {
				return false, false, fmt.aprintf("curl killed by signal %d: %s", sig, msg, allocator = allocator)
			}
			return false, false, fmt.aprintf("curl killed by signal %d", sig, allocator = allocator)
		}
		if len(msg) > 0 {
			return false, false, fmt.aprintf("curl exit %d: %s", exit_code, msg, allocator = allocator)
		}
		return false, false, fmt.aprintf("curl exit %d", exit_code, allocator = allocator)
	}

	if posix.close(dest_fd) != .OK {
		dest_closed = true
		return false, false, fmt.aprintf("failed closing staged file %s", file_name, allocator = allocator)
	}
	dest_closed = true
	dest_keep = true
	return true, false, ""
}

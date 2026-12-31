package model_fetch

// Cross-process single-download flock coordinator, atomic progress status,
// token-matched cancellation, and user-deleted model marker helpers.
//
// Files inside `<models_dir>`:
//   - `.download.lock`   : flock(LOCK_EX | LOCK_NB) mutex held for the full fetch; never unlinked
//   - `.download.status` : atomically updated key=value progress snapshot (valid only while locked)
//   - `.download.cancel` : atomically written token requesting cancellation of that exact run
//
// File inside `<models_dir>/<model_name>`:
//   - `.user_deleted`    : 0-byte marker written when the user deletes a model in Settings so
//                          automatic background download will not fetch that model again.

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"

when ODIN_OS == .Darwin {
	foreign import lock_libc "system:System"
} else {
	foreign import lock_libc "system:c"
}

@(private = "file", default_calling_convention = "c")
foreign lock_libc {
	@(link_name = "flock")
	dl_flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

@(private = "file")
DL_LOCK_EX :: c.int(0x02)
@(private = "file")
DL_LOCK_NB :: c.int(0x04)
@(private = "file")
DL_LOCK_UN :: c.int(0x08)

// Unlock before closing: a process forked meanwhile may still share this open file, and close alone
// would leave the lock held until that process ends.
@(private = "file")
unlock_and_close :: proc(fd: posix.FD) {
	_ = dl_flock(fd, DL_LOCK_UN)
	_ = posix.close(fd)
}

DOWNLOAD_LOCK_FILE   :: ".download.lock"
DOWNLOAD_STATUS_FILE :: ".download.status"
DOWNLOAD_CANCEL_FILE :: ".download.cancel"
USER_DELETED_MARKER  :: ".user_deleted"

Active_Download_Info :: struct {
	active:        bool,
	pid:           i32,
	token_buf:     [64]u8,
	token_len:     int,
	model_buf:     [64]u8,
	model_len:     int,
	stage:         Stage,
	file_index:    int,
	file_count:    int,
	file_name_buf: [128]u8,
	file_name_len: int,
	bytes_done:    u64,
	bytes_total:   u64,
	percent:       int,
	fraction:      f64,
}

active_download_token :: proc "contextless" (info: ^Active_Download_Info) -> string {
	n := min(max(info.token_len, 0), len(info.token_buf))
	return string(info.token_buf[:n])
}

active_download_model :: proc "contextless" (info: ^Active_Download_Info) -> string {
	n := min(max(info.model_len, 0), len(info.model_buf))
	return string(info.model_buf[:n])
}

active_download_file_name :: proc "contextless" (info: ^Active_Download_Info) -> string {
	n := min(max(info.file_name_len, 0), len(info.file_name_buf))
	return string(info.file_name_buf[:n])
}

@(private = "file")
copy_str_buf :: proc "contextless" (dst: []u8, src: string) -> int {
	n := min(len(dst), len(src))
	if n > 0 {
		copy(dst[:n], src[:n])
	}
	return n
}

@(private = "file")
write_all_fd_lock :: proc(fd: posix.FD, bytes: []u8) -> bool {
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
write_atomic_small :: proc(dir, target_path: string, content: string, allocator: runtime.Allocator) -> bool {
	if len(dir) == 0 || len(target_path) == 0 || strings.index_byte(target_path, 0) >= 0 {
		return false
	}
	pid := posix.getpid()
	tick := time.tick_now()._nsec
	tmp_name := fmt.aprintf(".dl.tmp.%d.%d", pid, tick, allocator = allocator)
	defer delete(tmp_name, allocator)
	tmp_path, jerr := filepath.join({dir, tmp_name}, allocator)
	if jerr != nil {
		return false
	}
	defer delete(tmp_path, allocator)

	ctmp, cerr1 := strings.clone_to_cstring(tmp_path, allocator)
	if cerr1 != nil {
		return false
	}
	defer delete(ctmp, allocator)
	ctarget, cerr2 := strings.clone_to_cstring(target_path, allocator)
	if cerr2 != nil {
		return false
	}
	defer delete(ctarget, allocator)

	fd := posix.open(ctmp, {.WRONLY, .CREAT, .TRUNC, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 {
		return false
	}
	ok := write_all_fd_lock(fd, transmute([]u8)content)
	close_ok := posix.close(fd) == .OK
	if !ok || !close_ok {
		_ = posix.unlink(ctmp)
		return false
	}
	if posix.rename(ctmp, ctarget) != 0 {
		_ = posix.unlink(ctmp)
		return false
	}
	return true
}

@(private)
Download_Lock_Handle :: struct {
	allocator:       runtime.Allocator,
	models_dir:      string,
	status_path:     string,
	cancel_path:     string,
	token:           string,
	model_name:      string,
	lock_fd:         posix.FD,
	last_stage:      Stage,
	last_pct:        int,
	has_written:     bool,
	last_cancel_chk: time.Tick,
}

@(private)
try_acquire_download_mutex :: proc(
	models_dir: string,
	allocator := context.allocator,
) -> (
	fd: posix.FD,
	acquired: bool,
	busy: bool,
) {
	if len(models_dir) == 0 || strings.index_byte(models_dir, 0) >= 0 {
		return -1, false, false
	}
	lock_path, lerr := filepath.join({models_dir, DOWNLOAD_LOCK_FILE}, allocator)
	if lerr != nil {
		return -1, false, false
	}
	defer delete(lock_path, allocator)
	clock, cerr := strings.clone_to_cstring(lock_path, allocator)
	if cerr != nil {
		return -1, false, false
	}
	defer delete(clock, allocator)

	f := posix.open(clock, {.RDWR, .CREAT, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
	if f < 0 {
		return -1, false, false
	}
	if dl_flock(f, DL_LOCK_EX | DL_LOCK_NB) != 0 {
		e := posix.errno()
		_ = posix.close(f)
		if e == .EWOULDBLOCK || e == .EAGAIN {
			return -1, false, true
		}
		return -1, false, false
	}
	return f, true, false
}

@(private)
release_download_mutex :: proc(fd: ^posix.FD) {
	if fd != nil && fd^ >= 0 {
		unlock_and_close(fd^)
		fd^ = -1
	}
}

@(private)
acquire_download_lock :: proc(
	models_dir: string,
	model_name: string,
	allocator := context.allocator,
) -> (
	handle: Download_Lock_Handle,
	acquired: bool,
	busy: bool,
) {
	if len(models_dir) == 0 || strings.index_byte(models_dir, 0) >= 0 {
		return {lock_fd = -1}, false, false
	}
	if !mkdir_p(models_dir) {
		return {lock_fd = -1}, false, false
	}

	lock_path, lerr := filepath.join({models_dir, DOWNLOAD_LOCK_FILE}, allocator)
	if lerr != nil {
		return {lock_fd = -1}, false, false
	}
	defer delete(lock_path, allocator)
	clock, cerr := strings.clone_to_cstring(lock_path, allocator)
	if cerr != nil {
		return {lock_fd = -1}, false, false
	}
	defer delete(clock, allocator)

	fd := posix.open(clock, {.RDWR, .CREAT, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 {
		return {lock_fd = -1}, false, false
	}
	if dl_flock(fd, DL_LOCK_EX | DL_LOCK_NB) != 0 {
		e := posix.errno()
		_ = posix.close(fd)
		if e == .EWOULDBLOCK || e == .EAGAIN {
			return {lock_fd = -1}, false, true
		}
		return {lock_fd = -1}, false, false
	}

	md, e1 := strings.clone(models_dir, allocator)
	sp, e2 := filepath.join({models_dir, DOWNLOAD_STATUS_FILE}, allocator)
	cp, e3 := filepath.join({models_dir, DOWNLOAD_CANCEL_FILE}, allocator)
	mn, e4 := strings.clone(model_name, allocator)
	tok := fmt.aprintf("%d-%d", posix.getpid(), time.tick_now()._nsec, allocator = allocator)
	if e1 != nil || e2 != nil || e3 != nil || e4 != nil || len(tok) == 0 {
		delete(md, allocator)
		delete(sp, allocator)
		delete(cp, allocator)
		delete(mn, allocator)
		delete(tok, allocator)
		unlock_and_close(fd)
		return {lock_fd = -1}, false, false
	}

	// Clear any stale cancel marker from an earlier finished/crashed download.
	if ccp, ccerr := strings.clone_to_cstring(cp, allocator); ccerr == nil {
		_ = posix.unlink(ccp)
		delete(ccp, allocator)
	}

	h := Download_Lock_Handle{
		allocator       = allocator,
		models_dir      = md,
		status_path     = sp,
		cancel_path     = cp,
		token           = tok,
		model_name      = mn,
		lock_fd         = fd,
		last_stage      = .Idle,
		last_pct        = -1,
		last_cancel_chk = time.tick_now(),
	}
	update_download_lock_status(&h, Progress{stage = .Checking})
	return h, true, false
}

@(private)
update_download_lock_status :: proc(h: ^Download_Lock_Handle, p: Progress) {
	if h == nil || h.lock_fd < 0 {
		return
	}
	clamped := clamp(p.fraction, 0.0, 1.0)
	pct := int(clamped * 100.0 + 0.5)
	if h.has_written && p.stage == h.last_stage && pct == h.last_pct {
		return
	}
	bp := int(clamped * 10000.0 + 0.5)
	content := fmt.aprintf(
		"pid=%d\ntoken=%s\nmodel=%s\nstage=%d\nfile_index=%d\nfile_count=%d\nfile_name=%s\nbytes_done=%d\nbytes_total=%d\npercent=%d\nfraction_bp=%d\n",
		int(posix.getpid()),
		h.token,
		h.model_name,
		int(p.stage),
		p.file_index,
		p.file_count,
		p.file_name,
		p.bytes_done,
		p.bytes_total,
		pct,
		bp,
		allocator = h.allocator,
	)
	defer delete(content, h.allocator)
	if write_atomic_small(h.models_dir, h.status_path, content, h.allocator) {
		h.last_stage = p.stage
		h.last_pct = pct
		h.has_written = true
	}
}

@(private)
check_download_lock_cancel :: proc(h: ^Download_Lock_Handle, force := false) -> bool {
	if h == nil || h.lock_fd < 0 || len(h.cancel_path) == 0 || len(h.token) == 0 {
		return false
	}
	if !force {
		if time.duration_milliseconds(time.tick_since(h.last_cancel_chk)) < 40.0 {
			return false
		}
	}
	h.last_cancel_chk = time.tick_now()

	data, rerr := os.read_entire_file_from_path(h.cancel_path, h.allocator)
	if rerr != nil {
		return false
	}
	defer delete(data, h.allocator)
	got := strings.trim_space(string(data))
	return got == h.token
}

@(private)
release_download_lock :: proc(h: ^Download_Lock_Handle) {
	if h == nil {
		return
	}
	al := h.allocator
	if len(h.status_path) > 0 {
		if csp, cerr := strings.clone_to_cstring(h.status_path, al); cerr == nil {
			_ = posix.unlink(csp)
			delete(csp, al)
		}
	}
	if len(h.cancel_path) > 0 && check_download_lock_cancel(h, force = true) {
		if ccp, cerr := strings.clone_to_cstring(h.cancel_path, al); cerr == nil {
			_ = posix.unlink(ccp)
			delete(ccp, al)
		}
	}
	if h.lock_fd >= 0 {
		unlock_and_close(h.lock_fd)
	}
	if al.procedure != nil {
		delete(h.models_dir, al)
		delete(h.status_path, al)
		delete(h.cancel_path, al)
		delete(h.token, al)
		delete(h.model_name, al)
	}
	h^ = {lock_fd = -1}
}

@(private = "file")
parse_download_status_text :: proc(text: string, out: ^Active_Download_Info) {
	rem := text
	for line in strings.split_lines_iterator(&rem) {
		eq := strings.index_byte(line, '=')
		if eq <= 0 {
			continue
		}
		k := line[:eq]
		v := line[eq + 1:]
		switch k {
		case "pid":
			if n, ok := strconv.parse_int(v); ok && n > 0 {
				out.pid = i32(n)
			}
		case "token":
			out.token_len = copy_str_buf(out.token_buf[:], v)
		case "model":
			out.model_len = copy_str_buf(out.model_buf[:], v)
		case "stage":
			if n, ok := strconv.parse_int(v); ok && n >= int(Stage.Idle) && n <= int(Stage.Failed) {
				out.stage = Stage(n)
			}
		case "file_index":
			if n, ok := strconv.parse_int(v); ok && n >= 0 {
				out.file_index = n
			}
		case "file_count":
			if n, ok := strconv.parse_int(v); ok && n >= 0 {
				out.file_count = n
			}
		case "file_name":
			out.file_name_len = copy_str_buf(out.file_name_buf[:], v)
		case "bytes_done":
			if n, ok := strconv.parse_u64(v); ok {
				out.bytes_done = n
			}
		case "bytes_total":
			if n, ok := strconv.parse_u64(v); ok {
				out.bytes_total = n
			}
		case "percent":
			if n, ok := strconv.parse_int(v); ok {
				out.percent = clamp(n, 0, 100)
			}
		case "fraction_bp":
			if n, ok := strconv.parse_int(v); ok {
				out.fraction = clamp(f64(n) / 10000.0, 0.0, 1.0)
			}
		}
	}
}

// read_active_download probes `<models_dir>/.download.lock` with a non-blocking flock.
// Returns `active = true` with parsed progress iff another (or current) live process holds the lock.
// Safe if a previous process crashed with SIGKILL: the kernel releases flock automatically.
read_active_download :: proc(models_dir: string, allocator := context.allocator) -> Active_Download_Info {
	info: Active_Download_Info
	if len(models_dir) == 0 || strings.index_byte(models_dir, 0) >= 0 {
		return info
	}
	lock_path, lerr := filepath.join({models_dir, DOWNLOAD_LOCK_FILE}, allocator)
	if lerr != nil {
		return info
	}
	defer delete(lock_path, allocator)
	clock, cerr := strings.clone_to_cstring(lock_path, allocator)
	if cerr != nil {
		return info
	}
	defer delete(clock, allocator)

	fd := posix.open(clock, {.RDWR, .NOFOLLOW, .CLOEXEC})
	if fd < 0 {
		return info
	}
	if dl_flock(fd, DL_LOCK_EX | DL_LOCK_NB) == 0 {
		// Lock is not held by any live process.
		unlock_and_close(fd)
		return info
	}
	e := posix.errno()
	_ = posix.close(fd)
	if e != .EWOULDBLOCK && e != .EAGAIN {
		return info
	}

	info.active = true
	info.stage = .Checking

	status_path, serr := filepath.join({models_dir, DOWNLOAD_STATUS_FILE}, allocator)
	if serr != nil {
		return info
	}
	defer delete(status_path, allocator)
	data, rerr := os.read_entire_file_from_path(status_path, allocator)
	if rerr != nil {
		return info
	}
	defer delete(data, allocator)
	parse_download_status_text(string(data), &info)
	return info
}

// request_cancel_active_download atomically writes the active run's token into
// `<models_dir>/.download.cancel` so the owning `konbu-model` or `konbu-ui` process
// cancels cleanly without signaling any PID.
request_cancel_active_download :: proc(models_dir: string, token: string, allocator := context.allocator) -> bool {
	if len(models_dir) == 0 || len(token) == 0 || strings.index_byte(models_dir, 0) >= 0 {
		return false
	}
	cancel_path, jerr := filepath.join({models_dir, DOWNLOAD_CANCEL_FILE}, allocator)
	if jerr != nil {
		return false
	}
	defer delete(cancel_path, allocator)
	return write_atomic_small(models_dir, cancel_path, token, allocator)
}

@(private = "file")
safe_model_component :: proc "contextless" (name: string) -> bool {
	if len(name) == 0 || name == "." || name == ".." {
		return false
	}
	for i in 0 ..< len(name) {
		ch := name[i]
		if ch == '/' || ch == '\\' || ch == 0 {
			return false
		}
	}
	return true
}

// is_model_user_deleted reports whether the user explicitly deleted `model_name`
// in the settings window (so automatic background download must not re-fetch it).
is_model_user_deleted :: proc(models_dir, model_name: string, allocator := context.allocator) -> bool {
	if len(models_dir) == 0 || !safe_model_component(model_name) || strings.index_byte(models_dir, 0) >= 0 {
		return false
	}
	p, err := filepath.join({models_dir, model_name, USER_DELETED_MARKER}, allocator)
	if err != nil {
		return false
	}
	defer delete(p, allocator)
	return os.exists(p)
}

// mark_model_user_deleted writes `<models_dir>/<model_name>/.user_deleted` (refusing symlinks).
mark_model_user_deleted :: proc(models_dir, model_name: string, allocator := context.allocator) -> bool {
	if len(models_dir) == 0 || !safe_model_component(model_name) || strings.index_byte(models_dir, 0) >= 0 {
		return false
	}
	if !mkdir_p(models_dir) {
		return false
	}
	md_kind, _ := lstat_path(models_dir, allocator)
	if md_kind != .Directory {
		return false
	}
	model_dir, err1 := filepath.join({models_dir, model_name}, allocator)
	if err1 != nil {
		return false
	}
	defer delete(model_dir, allocator)
	if !mkdir_p(model_dir) {
		return false
	}
	mkind, _ := lstat_path(model_dir, allocator)
	if mkind != .Directory {
		return false
	}
	marker, err2 := filepath.join({model_dir, USER_DELETED_MARKER}, allocator)
	if err2 != nil {
		return false
	}
	defer delete(marker, allocator)
	cmarker, cerr := strings.clone_to_cstring(marker, allocator)
	if cerr != nil {
		return false
	}
	defer delete(cmarker, allocator)
	fd := posix.open(cmarker, {.WRONLY, .CREAT, .TRUNC, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
	if fd < 0 {
		return false
	}
	return posix.close(fd) == .OK
}

// clear_model_user_deleted removes `<models_dir>/<model_name>/.user_deleted` if present.
clear_model_user_deleted :: proc(models_dir, model_name: string, allocator := context.allocator) -> bool {
	if len(models_dir) == 0 || !safe_model_component(model_name) || strings.index_byte(models_dir, 0) >= 0 {
		return false
	}
	marker, err := filepath.join({models_dir, model_name, USER_DELETED_MARKER}, allocator)
	if err != nil {
		return false
	}
	defer delete(marker, allocator)
	cmarker, cerr := strings.clone_to_cstring(marker, allocator)
	if cerr != nil {
		return false
	}
	defer delete(cmarker, allocator)
	if posix.unlink(cmarker) != .OK {
		return posix.errno() == .ENOENT
	}
	return true
}

#+build darwin
package konbu_ui

// One settings window at a time, whoever started it: the input menu or `konbu settings`.
// The open window holds an flock on a small file in the data directory and writes its pid
// there. The system releases the lock when the process ends, also after a crash.

import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"

WINDOW_LOCK_NAME :: ".settings-window.lock"

Window_Lock :: struct {
	fd: posix.FD,
}

Window_Lock_Result :: enum u8 {
	Mine,
	Taken, // another process has the window; see the pid
	Unavailable, // no file or directory to lock: open the window anyway
}

foreign import lock_system_lib "system:System"

@(private = "file", default_calling_convention = "c")
foreign lock_system_lib {
	flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}
@(private = "file") LOCK_EX :: c.int(2)
@(private = "file") LOCK_NB :: c.int(4)

@(private)
window_lock_take :: proc(data_dir: string) -> (lock: Window_Lock, res: Window_Lock_Result, pid: i32) {
	lock.fd = -1
	if len(data_dir) == 0 {
		return lock, .Unavailable, 0
	}
	_ = os.make_directory_all(data_dir)
	path, jerr := filepath.join({data_dir, WINDOW_LOCK_NAME}, context.allocator)
	if jerr != nil {
		return lock, .Unavailable, 0
	}
	defer delete(path)
	cpath, cerr := strings.clone_to_cstring(path)
	if cerr != nil {
		return lock, .Unavailable, 0
	}
	defer delete(cpath)
	// CLOEXEC: a child that outlives the window must not keep the lock.
	fd := posix.open(cpath, {.RDWR, .CREAT, .CLOEXEC, .NOFOLLOW}, {.IRUSR, .IWUSR})
	if fd < 0 {
		return lock, .Unavailable, 0
	}
	if flock(fd, LOCK_EX | LOCK_NB) != 0 {
		busy := posix.errno() == .EWOULDBLOCK
		defer _ = posix.close(fd)
		if !busy {
			return lock, .Unavailable, 0
		}
		// The owner writes its pid right after it got the lock.
		for _ in 0 ..< 50 {
			buf: [32]u8
			n := posix.pread(fd, raw_data(buf[:]), len(buf), 0)
			if n > 0 && buf[n - 1] == '\n' {
				if v, ok := strconv.parse_int(string(buf[:n - 1]), 10); ok && v > 0 {
					return lock, .Taken, i32(v)
				}
			}
			time.sleep(10 * time.Millisecond)
		}
		return lock, .Taken, 0
	}
	buf: [32]u8
	line := fmt.bprintf(buf[:], "%d\n", posix.getpid())
	_ = posix.ftruncate(fd, 0)
	_ = posix.pwrite(fd, raw_data(line), len(line), 0)
	lock.fd = fd
	return lock, .Mine, 0
}

@(private)
window_lock_release :: proc(lock: ^Window_Lock) {
	if lock.fd >= 0 {
		_ = posix.ftruncate(lock.fd, 0)
		_ = posix.close(lock.fd)
	}
	lock.fd = -1
}

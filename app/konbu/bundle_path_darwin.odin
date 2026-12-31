#+build darwin
package konbu_app

// Symlink-resolving executable and NSBundle discovery for macOS.
// When Homebrew Cask links `/opt/homebrew/bin/konbu` -> `.../Konbu.app/Contents/MacOS/konbu`,
// `_NSGetExecutablePath` + `realpath` finds the real binary inside `Konbu.app` so both
// `resolve_bundle_file` and `NSBundle` resolve resources and the real bundle URL.

import "core:c"
import "core:os"
import "core:path/filepath"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import "core:sys/posix"

foreign import bundle_system_lib "system:System.framework"

@(private = "file", default_calling_convention = "c")
foreign bundle_system_lib {
	_NSGetExecutablePath :: proc(buf: [^]u8, bufsize: ^u32) -> c.int ---
	realpath :: proc(file_name: cstring, resolved_name: [^]u8) -> cstring ---
}

// Returns the physical, symlink-resolved path to the running `konbu` executable.
// Caller owns the returned string.
real_executable_path :: proc(allocator := context.allocator) -> (string, bool) {
	buf_size := u32(1024)
	raw_buf, merr := make([]u8, int(buf_size), allocator)
	if merr != nil {
		return "", false
	}
	rc := _NSGetExecutablePath(raw_data(raw_buf), &buf_size)
	if rc != 0 {
		delete(raw_buf, allocator)
		if buf_size == 0 || buf_size > 65536 {
			return "", false
		}
		raw_buf, merr = make([]u8, int(buf_size), allocator)
		if merr != nil {
			return "", false
		}
		rc = _NSGetExecutablePath(raw_data(raw_buf), &buf_size)
		if rc != 0 {
			delete(raw_buf, allocator)
			return "", false
		}
	}
	defer delete(raw_buf, allocator)

	raw_c := cstring(raw_data(raw_buf))
	resolved_buf: [4096]u8
	res_c := realpath(raw_c, &resolved_buf[0])
	if res_c != nil {
		s, serr := strings.clone(string(res_c), allocator)
		if serr == nil {
			return s, true
		}
	}
	s, serr := strings.clone(string(raw_c), allocator)
	if serr != nil {
		return "", false
	}
	return s, true
}

resolve_bundle_file :: proc(rel_parts: []string, fallback: string) -> (path: string, owned: bool) {
	if real_exe, ok := real_executable_path(context.allocator); ok {
		defer delete(real_exe)
		exe_dir := filepath.dir(real_exe)
		p, own := resolve_bundle_file_from_exe_dir(exe_dir, rel_parts, fallback, context.allocator)
		if own {
			return p, true
		}
	}
	if len(os.args) > 0 && len(os.args[0]) > 0 {
		exe_dir := filepath.dir(os.args[0])
		return resolve_bundle_file_from_exe_dir(exe_dir, rel_parts, fallback, context.allocator)
	}
	return fallback, false
}

// Find the real NSBundle for `Konbu.app`, following symlinks from `/opt/homebrew/bin/konbu`.
// Must be called inside an active NS.AutoreleasePool.
resolved_ns_bundle :: proc() -> ^NS.Bundle {
	if real_exe, ok := real_executable_path(context.allocator); ok {
		defer delete(real_exe)
		if bundle_dir, bok := bundle_root_from_exe_path(real_exe); bok {
			ns_path := NS.String.alloc()->initWithOdinString(bundle_dir)
			if ns_path != nil {
				defer ns_path->release()
				b := NS.Bundle.bundleWithPath(ns_path)
				if b != nil && b->bundleIdentifier() != nil {
					return b
				}
			}
		}
	}
	return NS.Bundle.mainBundle()
}

// Canonicalize `path` with `realpath` when present on disk, otherwise clone as-is.
// Caller owns the returned string.
canonicalize_path :: proc(path: string, allocator := context.allocator) -> string {
	if len(path) == 0 || strings.index_byte(path, 0) >= 0 {
		return ""
	}
	cpath, cerr := strings.clone_to_cstring(path, allocator)
	if cerr != nil {
		return ""
	}
	defer delete(cpath, allocator)
	resolved_buf: [4096]u8
	res_c := realpath(cpath, &resolved_buf[0])
	if res_c != nil {
		if s, serr := strings.clone(string(res_c), allocator); serr == nil {
			return s
		}
	}
	s, serr := strings.clone(path, allocator)
	if serr != nil {
		return ""
	}
	return s
}

// Returns the symlink-resolved `.app` bundle root path containing this executable.
// Caller owns the returned string when `ok` is true.
resolved_bundle_path :: proc(allocator := context.allocator) -> (string, bool) {
	real_exe, ok := real_executable_path(allocator)
	if !ok {
		return "", false
	}
	defer delete(real_exe, allocator)
	bundle_dir, bok := bundle_root_from_exe_path(real_exe)
	if !bok {
		return "", false
	}
	cloned, cerr := strings.clone(bundle_dir, allocator)
	if cerr != nil {
		return "", false
	}
	return cloned, true
}

@(private = "file")
resolved_info_string :: proc(key_name: string, fallback: string, allocator := context.allocator) -> string {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	b := resolved_ns_bundle()
	if b != nil {
		info := b->infoDictionary()
		if info != nil {
			key := NS.String.alloc()->initWithOdinString(key_name)
			if key != nil {
				defer key->release()
				val := info->objectForKey(key)
				if val != nil {
					ns_str := (^NS.String)(val)
					s := ns_str->odinString()
					if len(s) > 0 {
						if cloned, err := strings.clone(s, allocator); err == nil {
							return cloned
						}
					}
				}
			}
		}
	}
	return strings.clone(fallback, allocator)
}

// Read CFBundleShortVersionString from the resolved bundle (falling back to KONBU_VERSION).
resolved_version_string :: proc(allocator := context.allocator) -> string {
	return resolved_info_string("CFBundleShortVersionString", KONBU_VERSION, allocator)
}

// Read CFBundleIdentifier from the resolved bundle (falling back to KONBU_BUNDLE_ID).
resolved_bundle_id :: proc(allocator := context.allocator) -> string {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	b := resolved_ns_bundle()
	if b != nil {
		bid := b->bundleIdentifier()
		if bid != nil {
			s := bid->odinString()
			if len(s) > 0 {
				if cloned, err := strings.clone(s, allocator); err == nil {
					return cloned
				}
			}
		}
	}
	return strings.clone(KONBU_BUNDLE_ID, allocator)
}

// Read InputMethodConnectionName from the resolved bundle (falling back to CONNECTION_NAME).
resolved_connection_name :: proc(allocator := context.allocator) -> string {
	return resolved_info_string("InputMethodConnectionName", CONNECTION_NAME, allocator)
}

detect_cli_env :: proc() -> CLI_Env {
	is_tty := bool(posix.isatty(posix.STDIN_FILENO)) ||
		bool(posix.isatty(posix.STDOUT_FILENO)) ||
		bool(posix.isatty(posix.STDERR_FILENO))
	parent_is_launchd := (posix.getppid() == 1)
	return CLI_Env{
		is_tty            = is_tty,
		parent_is_launchd = parent_is_launchd,
	}
}

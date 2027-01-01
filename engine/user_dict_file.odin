package engine

import "base:runtime"
import "core:sys/posix"
import "core:unicode/utf8"

// Read-only loader and stat-based change detector for `~/.config/konbu/dictionary.toml`
// (TASK.md Section 2b).
//
// Rules enforced:
// - Konbu NEVER writes, creates, or deletes `dictionary.toml`.
// - Follows symbolic links to regular files via `stat(2)` + `open(O_RDONLY | O_NONBLOCK)` + `fstat(2)`.
// - Rejects non-regular files (directories, devices, FIFOs, sockets), files > 1 MiB,
//   unreadable files, dangling symlinks, and non-UTF-8 files with a privacy-safe note and 0 entries.
// - Without an injected `User_Dict_TOML_Reader`, the file counts as absent.
// - Keeps the single raw file byte buffer owned by `User_Dict` so entries returned by the
//   TOML reader are zero-copy slices into that buffer, freed only when replacing the whole set.
// - Note strings NEVER include any text from `dictionary.toml`.

USER_DICT_FILE_MAX_BYTES :: 1 * 1024 * 1024 // 1 MiB

User_Dict_File_Note_Kind :: enum u8 {
	None,
	Parse_Error,     // `dictionary.toml: %d行目に誤り`
	Unknown_Ignored, // `dictionary.toml: 未対応の項目を無視しました`
	Not_Regular,     // `dictionary.toml: 通常ファイルではないため読み込めません`
	Too_Large,       // `dictionary.toml: 1 MiB を超えるため読み込めません`
	Unreadable,      // `dictionary.toml: 読み込めません`
	Invalid_UTF8,    // `dictionary.toml: UTF-8 ではないため読み込めません`
}

// Stat fingerprint used at activation to detect edits, atomic renames, and symlink target updates
// without re-reading unchanged files or touching the filesystem on key presses.
User_Dict_File_Stat :: struct {
	exists:     bool,
	dev:        u64,
	ino:        u64,
	size:       i64,
	mtime_sec:  i64,
	mtime_nsec: i64,
	note_kind:  User_Dict_File_Note_Kind,
}

User_Dict_File_Status :: struct {
	file_exists:     bool, // true iff an existing file is present at `dictionary.toml` (controls Finder button)
	reader_present:  bool, // true iff a TOML reader procedure is connected
	note_kind:       User_Dict_File_Note_Kind,
	error_line:      int,  // 1-based first error line when `note_kind == .Parse_Error`
	error_count:     int,  // total skipped error entries
	unknown_ignored: bool, // true iff unknown tables/keys were ignored
	file_entries:    int,  // valid entries loaded from `dictionary.toml`
}

// Default TOML reader slot. `nil` until the external TOML library repository is merged.
// When `nil`, `dictionary.toml` counts as absent.
// Integration point: assign or return the external TOML adapter matching `User_Dict_TOML_Reader`.
default_user_dict_toml_reader :: proc "contextless" () -> User_Dict_TOML_Reader {
	return nil
}

@(private = "file")
path_to_cstr :: proc(path: string, buf: []u8) -> (cstring, bool) {
	if len(path) == 0 || len(path) >= len(buf) {
		return nil, false
	}
	for i in 0 ..< len(path) {
		if path[i] == 0 {
			return nil, false
		}
	}
	copy(buf[:len(path)], transmute([]u8)path)
	buf[len(path)] = 0
	return cstring(raw_data(buf)), true
}

// Inspect `path` without opening or modifying it. Follows symlinks to regular files.
// Detects missing files, dangling symlinks, directories/devices, and > 1 MiB files.
user_dict_file_stat :: proc(path: string) -> User_Dict_File_Stat {
	res := User_Dict_File_Stat{}
	if len(path) == 0 {
		return res
	}
	pbuf: [1024]u8
	cpath, ok := path_to_cstr(path, pbuf[:])
	if !ok {
		res.note_kind = .Unreadable
		return res
	}

	st: posix.stat_t
	if posix.stat(cpath, &st) != .OK {
		err := posix.errno()
		if err == .ENOENT || err == .ENOTDIR {
			// Check whether `path` is a dangling symlink (`lstat` succeeds as S_ISLNK).
			lst: posix.stat_t
			if posix.lstat(cpath, &lst) == .OK && posix.S_ISLNK(lst.st_mode) {
				res.exists = true
				res.dev = u64(lst.st_dev)
				res.ino = u64(lst.st_ino)
				res.size = i64(lst.st_size)
				res.mtime_sec = i64(lst.st_mtim.tv_sec)
				res.mtime_nsec = i64(lst.st_mtim.tv_nsec)
				res.note_kind = .Unreadable
			}
			return res
		}
		res.note_kind = .Unreadable
		return res
	}

	res.exists = true
	res.dev = u64(st.st_dev)
	res.ino = u64(st.st_ino)
	res.size = i64(st.st_size)
	res.mtime_sec = i64(st.st_mtim.tv_sec)
	res.mtime_nsec = i64(st.st_mtim.tv_nsec)

	if !posix.S_ISREG(st.st_mode) {
		res.note_kind = .Not_Regular
		return res
	}
	if i64(st.st_size) > USER_DICT_FILE_MAX_BYTES {
		res.note_kind = .Too_Large
		return res
	}
	return res
}

// Read `path` (bounded to 1 MiB, UTF-8 verified, regular file / symlink to regular file only).
// Never writes, creates, or deletes the file.
@(private = "file")
read_user_dict_file_bytes :: proc(
	path: string,
	allocator: runtime.Allocator,
) -> (buf: []u8, fstat: User_Dict_File_Stat, note: User_Dict_File_Note_Kind, alloc_err: runtime.Allocator_Error) {
	fstat = user_dict_file_stat(path)
	if !fstat.exists {
		return nil, fstat, fstat.note_kind, .None
	}
	if fstat.note_kind != .None {
		return nil, fstat, fstat.note_kind, .None
	}

	pbuf: [1024]u8
	cpath, ok := path_to_cstr(path, pbuf[:])
	if !ok {
		fstat.note_kind = .Unreadable
		return nil, fstat, .Unreadable, .None
	}

	fd := posix.open(cpath, {.NONBLOCK})
	if fd < 0 {
		fstat.note_kind = .Unreadable
		return nil, fstat, .Unreadable, .None
	}
	defer posix.close(fd)

	fst: posix.stat_t
	if posix.fstat(fd, &fst) != .OK {
		fstat.note_kind = .Unreadable
		return nil, fstat, .Unreadable, .None
	}
	fstat.dev = u64(fst.st_dev)
	fstat.ino = u64(fst.st_ino)
	fstat.size = i64(fst.st_size)
	fstat.mtime_sec = i64(fst.st_mtim.tv_sec)
	fstat.mtime_nsec = i64(fst.st_mtim.tv_nsec)

	if !posix.S_ISREG(fst.st_mode) {
		fstat.note_kind = .Not_Regular
		return nil, fstat, .Not_Regular, .None
	}
	if i64(fst.st_size) > USER_DICT_FILE_MAX_BYTES {
		fstat.note_kind = .Too_Large
		return nil, fstat, .Too_Large, .None
	}

	init_cap := max(int(fst.st_size), 0)
	data, merr := make([dynamic]u8, 0, min(init_cap, USER_DICT_FILE_MAX_BYTES), allocator)
	if merr != .None {
		return nil, fstat, .None, merr
	}
	keep := false
	defer if !keep {
		delete(data)
	}

	chunk: [4096]u8
	for {
		n := posix.read(fd, raw_data(chunk[:]), len(chunk))
		if n < 0 {
			err := posix.errno()
			if err == .EINTR {
				continue
			}
			fstat.note_kind = .Unreadable
			return nil, fstat, .Unreadable, .None
		}
		if n == 0 {
			break
		}
		if len(data) + int(n) > USER_DICT_FILE_MAX_BYTES {
			fstat.note_kind = .Too_Large
			return nil, fstat, .Too_Large, .None
		}
		if _, aerr := append(&data, ..chunk[:int(n)]); aerr != .None {
			return nil, fstat, .None, aerr
		}
	}

	if !utf8.valid_string(string(data[:])) {
		fstat.note_kind = .Invalid_UTF8
		return nil, fstat, .Invalid_UTF8, .None
	}

	if len(data) == 0 {
		return nil, fstat, .None, .None
	}
	out, oerr := make([]u8, len(data), allocator)
	if oerr != .None {
		return nil, fstat, .None, oerr
	}
	copy(out, data[:])
	return out, fstat, .None, .None
}

// Load `dictionary.toml` (via `reader`) and combine with `macos_raw` into one immutable `User_Dict`.
// - If `reader == nil`, `dictionary.toml` counts as absent (only `macos_raw` is loaded and
//   `status.file_exists` is `false`).
// - File entries come before macOS entries for the same input, without duplicates.
// - On parse errors, skips only the bad entries and keeps all good entries, reporting the first error line.
user_dict_load_combined :: proc(
	file_path: string,
	reader: User_Dict_TOML_Reader,
	macos_raw: []User_Dict_Input_Entry,
	version: u64 = 1,
	allocator := context.allocator,
) -> (ud: User_Dict, status: User_Dict_File_Status, fstat: User_Dict_File_Stat, alloc_err: runtime.Allocator_Error) {
	if reader == nil {
		status.reader_present = false
		status.file_exists = false
		ud_only, uerr := user_dict_build(macos_raw, version, allocator)
		return ud_only, status, fstat, uerr
	}

	status.reader_present = true
	file_buf: []u8 = nil
	file_note := User_Dict_File_Note_Kind.None
	if len(file_path) > 0 {
		buf, fst, note, rerr := read_user_dict_file_bytes(file_path, allocator)
		if rerr != .None {
			return User_Dict{}, status, fst, rerr
		}
		file_buf = buf
		fstat = fst
		file_note = note
		status.file_exists = fst.exists && note != .Not_Regular
	}

	file_entries: []User_Dict_File_Entry = nil
	parse_errors: []User_Dict_File_Error = nil
	unknown_ignored := false

	if file_note == .None && len(file_buf) > 0 {
		ents, errs, unk, perr := reader(file_buf, allocator)
		if perr != .None {
			delete(file_buf, allocator)
			return User_Dict{}, status, fstat, perr
		}
		file_entries = ents
		parse_errors = errs
		unknown_ignored = unk
	}
	defer {
		if file_entries != nil do delete(file_entries, allocator)
		if parse_errors != nil do delete(parse_errors, allocator)
	}

	built, skip_line, skip_cnt, berr := user_dict_build_combined(
		file_buf,
		file_entries,
		macos_raw,
		version,
		allocator,
	)
	if berr != .None {
		if file_buf != nil do delete(file_buf, allocator)
		return User_Dict{}, status, fstat, berr
	}

	status.file_entries = built.file_entry_count
	status.unknown_ignored = unknown_ignored

	first_err_line := skip_line
	total_errs := skip_cnt
	for pe in parse_errors {
		total_errs += 1
		if pe.line > 0 && (first_err_line == 0 || pe.line < first_err_line) {
			first_err_line = pe.line
		}
	}

	if file_note != .None {
		status.note_kind = file_note
	} else if total_errs > 0 {
		status.note_kind = .Parse_Error
		status.error_line = first_err_line
		status.error_count = total_errs
	} else if unknown_ignored {
		status.note_kind = .Unknown_Ignored
	}

	return built, status, fstat, .None
}

@(private = "file")
append_bytes :: proc "contextless" (dst: []u8, pos: ^int, s: string) {
	if pos^ >= len(dst) {
		return
	}
	n := copy(dst[pos^:], transmute([]u8)s)
	pos^ += n
}

@(private = "file")
append_int_dec :: proc "contextless" (dst: []u8, pos: ^int, v: int) {
	if v <= 0 {
		append_bytes(dst, pos, "0")
		return
	}
	tmp: [24]u8
	i := 0
	x := v
	for x > 0 && i < len(tmp) {
		tmp[i] = u8('0' + (x % 10))
		x /= 10
		i += 1
	}
	for j := i - 1; j >= 0; j -= 1 {
		if pos^ < len(dst) {
			dst[pos^] = tmp[j]
			pos^ += 1
		}
	}
}

// Privacy-safe Japanese status note for the input menu and Settings window.
// NEVER includes any key, phrase, or raw text from `dictionary.toml`.
format_user_dict_file_note :: proc "contextless" (st: User_Dict_File_Status, buf: []u8) -> string {
	if len(buf) == 0 {
		return ""
	}
	pos := 0
	switch st.note_kind {
	case .None:
		return ""
	case .Parse_Error:
		append_bytes(buf, &pos, "dictionary.toml: ")
		if st.error_line > 0 {
			append_int_dec(buf, &pos, st.error_line)
			append_bytes(buf, &pos, "行目に誤り")
		} else {
			append_bytes(buf, &pos, "誤り")
		}
	case .Unknown_Ignored:
		append_bytes(buf, &pos, "dictionary.toml: 未対応の項目を無視しました")
	case .Not_Regular:
		append_bytes(buf, &pos, "dictionary.toml: 通常ファイルではないため読み込めません")
	case .Too_Large:
		append_bytes(buf, &pos, "dictionary.toml: 1 MiB を超えるため読み込めません")
	case .Unreadable:
		append_bytes(buf, &pos, "dictionary.toml: 読み込めません")
	case .Invalid_UTF8:
		append_bytes(buf, &pos, "dictionary.toml: UTF-8 ではないため読み込めません")
	}
	return string(buf[:pos])
}

#+build darwin
package konbu_app

// `konbu dict add READING WORD`: writes the word to dictionary.toml and tells the running
// Konbu to read its dictionaries again. Only this command writes that file.

import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "core:unicode/utf8"
import "konbu:dicttoml"
import "konbu:engine"
import "konbu:imk"
import "konbu:settings"

foreign import dict_system_lib "system:System"

@(private, default_calling_convention = "c")
foreign dict_system_lib {
	flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
	notify_post :: proc(name: cstring) -> u32 ---
}
@(private = "file") LOCK_EX :: c.int(2)
@(private = "file") LOCK_NB :: c.int(4)
@(private = "file") LOCK_RETRY :: 20 * time.Millisecond
DICT_LOCK_WAIT :: 5 * time.Second

Dict_Save :: enum u8 {
	Saved,
	Not_Changed, // see the Add_Result
	Unreadable,
	Locked, // another `konbu dict add` kept the lock too long
	Changed_Meanwhile,
	Write_Failed,
}

// Adds the word to the file at `path`, which may be missing or a symbolic link to a file.
dict_file_add :: proc(path, input, phrase: string, lock_wait := DICT_LOCK_WAIT) -> (save: Dict_Save, res: dicttoml.Add_Result) {
	target := path
	target_owned := false
	defer if target_owned {
		delete(target)
	}
	before := engine.user_dict_file_stat(path)
	if before.note_kind != .None {
		return .Unreadable, .Cannot_Edit
	}
	if before.exists {
		// Replace the file a link leads to, not the link.
		cpath, cerr := strings.clone_to_cstring(path)
		if cerr != nil {
			return .Not_Changed, .Out_Of_Memory
		}
		defer delete(cpath)
		real := posix.realpath(cpath, nil)
		if real == nil {
			return .Unreadable, .Cannot_Edit
		}
		defer posix.free(rawptr(real))
		cloned, terr := strings.clone(string(real))
		if terr != nil {
			return .Not_Changed, .Out_Of_Memory
		}
		target, target_owned = cloned, true
	}

	dir := filepath.dir(target)
	// Another command may make the directory at the same moment, so only its absence counts.
	_ = os.make_directory_all(dir)
	if !os.exists(dir) {
		return .Write_Failed, .Cannot_Edit
	}
	cdir, derr := strings.clone_to_cstring(dir)
	if derr != nil {
		return .Not_Changed, .Out_Of_Memory
	}
	defer delete(cdir)
	// Two commands at the same time must not lose a word. The lock is on the directory, because
	// the file itself is replaced. Closing ends it, also when the program dies.
	dir_fd := posix.open(cdir, {.CLOEXEC})
	if dir_fd < 0 {
		return .Write_Failed, .Cannot_Edit
	}
	defer _ = posix.close(dir_fd)
	lock_from := time.tick_now()
	for flock(dir_fd, LOCK_EX | LOCK_NB) != 0 {
		#partial switch posix.errno() {
		case .EINTR:
		case .EWOULDBLOCK:
			if time.tick_since(lock_from) >= lock_wait {
				return .Locked, .Cannot_Edit
			}
			time.sleep(LOCK_RETRY)
		case:
			return .Write_Failed, .Cannot_Edit
		}
	}

	before = engine.user_dict_file_stat(target)
	if before.note_kind != .None {
		return .Unreadable, .Cannot_Edit
	}
	text: []u8
	defer delete(text)
	mode := posix.mode_t{.IRUSR, .IWUSR, .IRGRP, .IROTH}
	if before.exists {
		ctarget, cerr := strings.clone_to_cstring(target)
		if cerr != nil {
			return .Not_Changed, .Out_Of_Memory
		}
		defer delete(ctarget)
		st: posix.stat_t
		if posix.stat(ctarget, &st) != .OK {
			return .Unreadable, .Cannot_Edit
		}
		mode = st.st_mode & posix.mode_t{.IRUSR, .IWUSR, .IXUSR, .IRGRP, .IWGRP, .IXGRP, .IROTH, .IWOTH, .IXOTH}
		rerr: os.Error
		text, rerr = os.read_entire_file(target, context.allocator)
		if rerr != nil || !utf8.valid_string(string(text)) {
			return .Unreadable, .Cannot_Edit // Konbu would not read it either
		}
	}

	out: string
	out, res = dicttoml.add_word(string(text), input, phrase)
	defer delete(out)
	if res != .Added {
		return .Not_Changed, res
	}
	return replace_file(target, out, mode, before), res
}

// Writes a file beside `target` and renames it, unless `target` is no longer as in `before`.
@(private = "file")
replace_file :: proc(target, text: string, mode: posix.mode_t, before: engine.User_Dict_File_Stat) -> Dict_Save {
	tmp := fmt.aprintf("%s.konbu-%d", target, posix.getpid())
	defer delete(tmp)
	ctmp, e1 := strings.clone_to_cstring(tmp)
	defer delete(ctmp)
	ctarget, e2 := strings.clone_to_cstring(target)
	defer delete(ctarget)
	if e1 != nil || e2 != nil {
		return .Write_Failed
	}
	fd := posix.open(ctmp, {.WRONLY, .CREAT, .EXCL, .CLOEXEC, .NOFOLLOW}, {.IRUSR, .IWUSR})
	if fd < 0 {
		return .Write_Failed
	}
	ok := true
	rest := transmute([]u8)text
	for len(rest) > 0 {
		n := posix.write(fd, raw_data(rest), len(rest))
		if n < 0 && posix.errno() == .EINTR {
			continue
		}
		if n <= 0 {
			ok = false
			break
		}
		rest = rest[n:]
	}
	ok = ok && posix.fchmod(fd, mode) == .OK && posix.fsync(fd) == .OK
	ok = posix.close(fd) == .OK && ok
	res := Dict_Save.Saved
	if !ok {
		res = .Write_Failed
	} else if engine.user_dict_file_stat(target) != before {
		res = .Changed_Meanwhile
	} else if posix.rename(ctmp, ctarget) != 0 {
		res = .Write_Failed
	}
	if res != .Saved {
		_ = posix.unlink(ctmp)
	}
	return res
}

run_dict_add :: proc(input, phrase: string) -> int {
	paths, perr := settings.resolve_paths(context.allocator)
	if perr != .None {
		fmt.eprintln("konbu dict: HOME が取得できません")
		return 1
	}
	defer settings.destroy_paths(&paths, context.allocator)
	path := paths.dictionary_file

	save, res := dict_file_add(path, input, phrase)
	switch save {
	case .Saved:
		_ = notify_post(imk.DICTIONARY_CHANGED_NOTIFICATION)
		fmt.printfln("追加しました: %s → %s", input, phrase)
		return 0
	case .Unreadable:
		fmt.eprintfln("konbu dict: %s を読み込めません。1 MiB 以下の UTF-8 の通常ファイルか確認してください。", path)
	case .Locked:
		fmt.eprintln("konbu dict: ほかの konbu dict add が終わらないため、追加しませんでした。少し待ってもう一度実行してください。")
	case .Changed_Meanwhile:
		fmt.eprintln("konbu dict: ほかのプログラムが同時に dictionary.toml を変更したため、追加しませんでした。もう一度実行してください。")
	case .Write_Failed:
		fmt.eprintfln("konbu dict: %s に書き込めませんでした。フォルダの権限と空き容量を確認してください。", path)
	case .Not_Changed:
		switch res {
		case .Already_There:
			// The file may have been edited by hand since Konbu read it.
			_ = notify_post(imk.DICTIONARY_CHANGED_NOTIFICATION)
			fmt.printfln("すでに登録されています: %s → %s", input, phrase)
			return 0
		case .Invalid_Input:
			fmt.eprintfln("konbu dict: 読みは 1〜%d 文字（%d バイト以内）で、改行などの制御文字なしで指定してください。", engine.USER_DICT_MAX_INPUT_RUNES, engine.USER_DICT_MAX_INPUT_BYTES)
		case .Invalid_Phrase:
			fmt.eprintfln("konbu dict: 語は 1〜%d 文字（%d バイト以内）で、制御文字なしで指定してください。", engine.USER_DICT_MAX_PHRASE_RUNES, engine.USER_DICT_MAX_PHRASE_BYTES)
		case .Full:
			fmt.eprintfln("konbu dict: 上限（%d 語、1 MiB）に達しているため追加できません。", engine.USER_DICT_MAX_ENTRIES)
		case .Cannot_Edit:
			fmt.eprintfln("konbu dict: %s の書き方では自動で追加できません。[words] の下に手で追加してください。", path)
		case .Out_Of_Memory, .Added:
			fmt.eprintln("konbu dict: メモリが足りません")
		}
	}
	return 1
}

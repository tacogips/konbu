#+build darwin
package konbu_ui

import "base:intrinsics"
import "core:c"
import "core:strings"
import "core:sys/posix"
import "konbu:engine"

foreign import objc_lib "system:objc"

@(objc_class = "NSObject")
@(private = "file")
UD_ObjC_Object :: struct {
	using _: intrinsics.objc_object,
}

@(private = "file", default_calling_convention = "c")
foreign objc_lib {
	objc_autoreleasePoolPush :: proc() -> rawptr ---
	objc_autoreleasePoolPop  :: proc(pool: rawptr) ---
	objc_lookUpClass         :: proc(name: cstring) -> ^UD_ObjC_Object ---
}

// Read entries currently exposed by macOS `NSSpellChecker.userReplacementsDictionary`
// via the public API (never reads ~/Library files directly; NEVER runs in tests or unattended mode).
// Caller passes the returned slice to `engine.user_dict_load_combined` for consistent validation,
// bounds, and deduplication against `dictionary.toml`, then frees it immediately via
// `free_macos_user_dict_entries` so nothing of the user dictionary stays in memory or logs.
@(private)
read_macos_user_dict_entries :: proc(allocator := context.allocator) -> []engine.User_Dict_Input_Entry {
	when ODIN_TEST {
		return nil
	}
	pool := objc_autoreleasePoolPush()
	defer objc_autoreleasePoolPop(pool)

	sc_cls := objc_lookUpClass("NSSpellChecker")
	str_cls := objc_lookUpClass("NSString")
	if sc_cls == nil || str_cls == nil {
		return nil
	}
	sc := intrinsics.objc_send(^UD_ObjC_Object, sc_cls, "sharedSpellChecker")
	if sc == nil {
		return nil
	}
	dict := intrinsics.objc_send(^UD_ObjC_Object, sc, "userReplacementsDictionary")
	if dict == nil {
		return nil
	}
	keys := intrinsics.objc_send(^UD_ObjC_Object, dict, "allKeys")
	if keys == nil {
		return nil
	}
	n := int(intrinsics.objc_send(c.ulong, keys, "count"))
	if n <= 0 {
		return nil
	}
	// Bound extraction before engine validation/dedup to avoid unbounded work on huge dictionaries.
	cap_n := min(n, engine.USER_DICT_MAX_ENTRIES * 2)
	out, merr := make([dynamic]engine.User_Dict_Input_Entry, 0, cap_n, allocator)
	if merr != .None {
		return nil
	}
	for i in 0 ..< cap_n {
		k_obj := intrinsics.objc_send(^UD_ObjC_Object, keys, "objectAtIndex:", c.ulong(i))
		if k_obj == nil {
			continue
		}
		if !intrinsics.objc_send(bool, k_obj, "isKindOfClass:", str_cls) {
			continue
		}
		v_obj := intrinsics.objc_send(^UD_ObjC_Object, dict, "objectForKey:", k_obj)
		if v_obj == nil || !intrinsics.objc_send(bool, v_obj, "isKindOfClass:", str_cls) {
			continue
		}
		k_cstr := intrinsics.objc_send(cstring, k_obj, "UTF8String")
		v_cstr := intrinsics.objc_send(cstring, v_obj, "UTF8String")
		if k_cstr == nil || v_cstr == nil {
			continue
		}
		ks, kerr := strings.clone(string(k_cstr), allocator)
		if kerr != .None {
			break
		}
		vs, verr := strings.clone(string(v_cstr), allocator)
		if verr != .None {
			delete(ks, allocator)
			break
		}
		if _, aerr := append(&out, engine.User_Dict_Input_Entry{input = ks, phrase = vs}); aerr != .None {
			delete(ks, allocator)
			delete(vs, allocator)
			break
		}
	}
	if len(out) == 0 {
		delete(out)
		return nil
	}
	res, rerr := make([]engine.User_Dict_Input_Entry, len(out), allocator)
	if rerr != .None {
		for e in out {
			delete(e.input, allocator)
			delete(e.phrase, allocator)
		}
		delete(out)
		return nil
	}
	copy(res, out[:])
	delete(out)
	return res
}

@(private)
free_macos_user_dict_entries :: proc(entries: []engine.User_Dict_Input_Entry, allocator := context.allocator) {
	for e in entries {
		if len(e.input) > 0 do delete(e.input, allocator)
		if len(e.phrase) > 0 do delete(e.phrase, allocator)
	}
	if entries != nil {
		delete(entries, allocator)
	}
}

// Reveal an existing `dictionary.toml` file in Finder (`open -R <path>`).
// Never creates, writes, or deletes the file; never called in unattended/tests.
@(private)
reveal_file_in_finder :: proc(path: string) -> bool {
	if len(path) == 0 || len(path) >= 1024 {
		return false
	}
	for i in 0 ..< len(path) {
		if path[i] == 0 {
			return false
		}
	}
	pbuf: [1024]u8
	copy(pbuf[:len(path)], transmute([]u8)path)
	pbuf[len(path)] = 0

	cargv := [4]cstring{"/usr/bin/open", "-R", cstring(raw_data(pbuf[:])), nil}
	pid: posix.pid_t
	rc := posix.posix_spawn(&pid, cargv[0], nil, nil, raw_data(cargv[:]), posix.environ)
	if rc != .NONE {
		return false
	}
	status: c.int = 0
	_ = posix.waitpid(pid, &status, {})
	return status == 0
}

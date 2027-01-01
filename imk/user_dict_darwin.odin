#+build darwin
package imk

import "base:runtime"
import "core:c"
import "core:strings"
import "core:sync"
import "konbu:engine"

// Host-side macOS user dictionary integration:
// - Reads `NSSpellChecker.sharedSpellChecker.userReplacementsDictionary` ONLY outside the key
//   path (on background queue, then installs immutable `engine.User_Dict` snapshot on main thread).
// - Watches `NSSpellCheckerDidChangeAutomaticTextReplacementNotification` so edits in macOS
//   System Settings take effect without restarting Konbu.
// - Listens for `DICTIONARY_CHANGED_NOTIFICATION`, which `konbu dict add` posts after writing
//   `dictionary.toml`. It carries no text. Both use the same reload.
// - Never reads or exposes user dictionary in secure fields.
// - Disabled by default in tests/evals; tests inject invented entries via
//   `session_table_set_user_dict_entries` or `session_table_set_user_dict_provider`.
// - Never reads the real user dictionary of this Mac unless `session_table_enable_system_user_dict`
//   is explicitly called (production IMK server only).

// Darwin notification (notify(3)), posted without content.
DICTIONARY_CHANGED_NOTIFICATION :: "dev.tacogips.inputmethod.konbu.dictionary-changed"

@(private = "file")
User_Dict_Pair_C :: struct {
	input:      [^]u8,
	input_len:  c.size_t,
	phrase:     [^]u8,
	phrase_len: c.size_t,
}

@(private = "file", default_calling_convention = "c")
foreign {
	konbu_user_dict_copy_entries :: proc(
		out_pairs: ^[^]User_Dict_Pair_C,
		out_count: ^c.size_t,
		max_entries: c.size_t,
		max_input_bytes: c.size_t,
		max_phrase_bytes: c.size_t,
	) -> bool ---
	konbu_user_dict_free_pairs :: proc(pairs: [^]User_Dict_Pair_C, count: c.size_t) ---
	konbu_user_dict_watch_create :: proc(notification: cstring, handler: proc "c" (ctx: rawptr), ctx: rawptr) -> rawptr ---
	konbu_user_dict_watch_destroy :: proc(watch: rawptr) ---
	konbu_spell_dispatch_bg :: proc(fn: proc "c" (ctx: rawptr), ctx: rawptr) ---
	konbu_dispatch_main_f :: proc(fn: proc "c" (ctx: rawptr), ctx: rawptr) ---
}

// Injectable provider callback for tests (returns caller-allocated slice of raw entries,
// or borrowed entries valid only until the callback returns; `build_user_dict_from_provider`
// copies everything into an owned `engine.User_Dict`).
User_Dict_Provider_Proc :: proc(
	ctx: rawptr,
	allocator: runtime.Allocator,
) -> (entries: []engine.User_Dict_Input_Entry, owned_strings: bool, ok: bool)

// Ref-counted/cancellable gate shared between Session_Table and queued background/main reloads
// so destroying Session_Table never causes a use-after-free.
@(private = "package")
User_Dict_Host :: struct {
	allocator:        runtime.Allocator,
	mu:               sync.Mutex,
	refs:             u32,
	destroyed:        bool,
	st:               ^Session_Table,
	system_enabled:   bool,
	provider_fn:      User_Dict_Provider_Proc,
	provider_ctx:     rawptr,
	file_path:        string, // owned copy of ~/.config/konbu/dictionary.toml (or test path)
	toml_reader:      engine.User_Dict_TOML_Reader,
	last_file_stat:   engine.User_Dict_File_Stat,
	has_file_stat:    bool,
	watch:            rawptr,
	reload_in_flight: bool,
	reload_needed:    bool,
	version_seq:      u64,
}

@(private = "file")
User_Dict_Reload_Job :: struct {
	host:        ^User_Dict_Host,
	built:       ^engine.User_Dict,
	has_dict:    bool,
	file_status: engine.User_Dict_File_Status,
	file_stat:   engine.User_Dict_File_Stat,
	has_fstat:   bool,
}

@(private = "file")
user_dict_host_retain :: proc(h: ^User_Dict_Host) -> ^User_Dict_Host {
	if h == nil do return nil
	sync.atomic_add_explicit(&h.refs, 1, .Acq_Rel)
	return h
}

@(private = "file")
user_dict_host_release :: proc(h: ^User_Dict_Host) {
	if h == nil do return
	prev := sync.atomic_sub_explicit(&h.refs, 1, .Acq_Rel)
	if prev == 1 {
		alloc := h.allocator
		if len(h.file_path) > 0 {
			delete(h.file_path, alloc)
			h.file_path = ""
		}
		free(h, alloc)
	}
}

@(private = "package")
install_user_dict_on_table :: proc(st: ^Session_Table, next: ^engine.User_Dict) {
	if st == nil || !st.initialized {
		if next != nil {
			engine.user_dict_destroy(next)
			free(next, st.allocator if st != nil else context.allocator)
		}
		return
	}
	old := st.user_dict
	st.user_dict = next
	for _, entry in st.entries {
		if entry != nil && !entry.closed && entry.has_sess {
			engine.session_set_user_dict(&entry.sess, next)
		}
	}
	if old != nil {
		engine.user_dict_destroy(old)
		free(old, st.allocator)
	}
}

@(private = "file")
build_user_dict_combined_sources :: proc(
	file_path: string,
	toml_reader: engine.User_Dict_TOML_Reader,
	use_sys: bool,
	pfn: User_Dict_Provider_Proc,
	pctx: rawptr,
	version: u64,
	allocator: runtime.Allocator,
) -> (
	built: ^engine.User_Dict,
	file_status: engine.User_Dict_File_Status,
	fstat: engine.User_Dict_File_Stat,
	ok: bool,
) {
	pairs: [^]User_Dict_Pair_C = nil
	pair_count: c.size_t = 0
	macos_raw: []engine.User_Dict_Input_Entry = nil
	macos_owned_slice := false
	macos_owned_strs := false

	defer {
		if macos_owned_slice && macos_raw != nil {
			if macos_owned_strs {
				for e in macos_raw {
					if e.input != "" do delete(e.input, allocator)
					if e.phrase != "" do delete(e.phrase, allocator)
				}
			}
			delete(macos_raw, allocator)
		}
		if pairs != nil {
			konbu_user_dict_free_pairs(pairs, pair_count)
		}
	}

	if pfn != nil {
		entries, owned_strs, pok := pfn(pctx, allocator)
		if pok {
			macos_raw = entries
			macos_owned_slice = entries != nil
			macos_owned_strs = owned_strs
		}
	} else if use_sys {
		if konbu_user_dict_copy_entries(
			&pairs,
			&pair_count,
			c.size_t(engine.USER_DICT_MAX_ENTRIES),
			c.size_t(engine.USER_DICT_MAX_INPUT_BYTES),
			c.size_t(engine.USER_DICT_MAX_PHRASE_BYTES),
		) && pair_count > 0 {
			arr, aerr := make([]engine.User_Dict_Input_Entry, int(pair_count), allocator)
			if aerr != .None {
				return nil, {}, {}, false
			}
			for i in 0 ..< int(pair_count) {
				p := pairs[i]
				arr[i] = engine.User_Dict_Input_Entry{
					input  = string(p.input[:int(p.input_len)]),
					phrase = string(p.phrase[:int(p.phrase_len)]),
				}
			}
			macos_raw = arr
			macos_owned_slice = true
		}
	}

	ud, fstatus, fst, uerr := engine.user_dict_load_combined(
		file_path,
		toml_reader,
		macos_raw,
		version,
		allocator,
	)
	if uerr != .None {
		return nil, fstatus, fst, false
	}
	boxed, berr := new(engine.User_Dict, allocator)
	if berr != .None {
		engine.user_dict_destroy(&ud)
		return nil, fstatus, fst, false
	}
	boxed^ = ud
	return boxed, fstatus, fst, true
}

@(private = "file")
user_dict_apply_on_main :: proc "c" (raw_ctx: rawptr) {
	context = runtime.default_context()
	job := (^User_Dict_Reload_Job)(raw_ctx)
	if job == nil do return
	h := job.host
	alloc := h.allocator if h != nil else context.allocator
	built := job.built
	has_dict := job.has_dict
	fstatus := job.file_status
	fstat := job.file_stat
	has_fstat := job.has_fstat
	free(job, alloc)

	if h == nil {
		if built != nil {
			engine.user_dict_destroy(built)
			free(built, alloc)
		}
		return
	}
	defer user_dict_host_release(h)

	sync.mutex_lock(&h.mu)
	dead := h.destroyed
	st := h.st
	h.reload_in_flight = false
	if !dead && has_fstat {
		h.last_file_stat = fstat
		h.has_file_stat = true
	}
	need_again := !dead && h.reload_needed
	h.reload_needed = false
	sync.mutex_unlock(&h.mu)

	if dead || st == nil || !st.initialized {
		if built != nil {
			engine.user_dict_destroy(built)
			free(built, alloc)
		}
		return
	}
	if has_dict {
		install_user_dict_on_table(st, built)
		st.user_dict_file_status = fstatus
		st.user_dict_reloads += 1
	} else if built != nil {
		engine.user_dict_destroy(built)
		free(built, alloc)
	}

	if need_again {
		session_table_request_user_dict_reload(st)
	}
}

@(private = "file")
user_dict_bg_worker :: proc "c" (raw_ctx: rawptr) {
	context = runtime.default_context()
	h := (^User_Dict_Host)(raw_ctx)
	if h == nil do return

	sync.mutex_lock(&h.mu)
	dead := h.destroyed
	use_sys := h.system_enabled
	pfn := h.provider_fn
	pctx := h.provider_ctx
	reader := h.toml_reader
	h.version_seq += 1
	ver := h.version_seq
	alloc := h.allocator
	fpath_copy := ""
	if !dead && len(h.file_path) > 0 {
		if cl, cerr := strings.clone(h.file_path, alloc); cerr == .None {
			fpath_copy = cl
		}
	}
	sync.mutex_unlock(&h.mu)

	defer if len(fpath_copy) > 0 {
		delete(fpath_copy, alloc)
	}

	if dead {
		user_dict_host_release(h)
		return
	}

	built, fstatus, fstat, ok := build_user_dict_combined_sources(
		fpath_copy,
		reader,
		use_sys,
		pfn,
		pctx,
		ver,
		alloc,
	)

	job, jerr := new(User_Dict_Reload_Job, alloc)
	if jerr != .None {
		if built != nil {
			engine.user_dict_destroy(built)
			free(built, alloc)
		}
		sync.mutex_lock(&h.mu)
		h.reload_in_flight = false
		sync.mutex_unlock(&h.mu)
		user_dict_host_release(h)
		return
	}
	job^ = User_Dict_Reload_Job{
		host        = h, // transfer our ref to main callback
		built       = built,
		has_dict    = ok,
		file_status = fstatus,
		file_stat   = fstat,
		has_fstat   = reader != nil && len(fpath_copy) > 0,
	}
	konbu_dispatch_main_f(user_dict_apply_on_main, job)
}

@(private = "file")
user_dict_on_system_change :: proc "c" (raw_ctx: rawptr) {
	context = runtime.default_context()
	h := (^User_Dict_Host)(raw_ctx)
	if h == nil do return
	sync.mutex_lock(&h.mu)
	dead := h.destroyed
	st := h.st
	sync.mutex_unlock(&h.mu)
	if dead || st == nil || !st.initialized {
		return
	}
	if st.is_secure_input != nil && st.is_secure_input() {
		// Defer reading until leaving secure input.
		st.user_dict_dirty = true
		return
	}
	session_table_request_user_dict_reload(st)
}

@(private = "file")
ensure_user_dict_host :: proc(st: ^Session_Table) -> ^User_Dict_Host {
	if st == nil || !st.initialized {
		return nil
	}
	if st.user_dict_host != nil {
		return st.user_dict_host
	}
	h, err := new(User_Dict_Host, st.allocator)
	if err != .None {
		return nil
	}
	h.allocator = st.allocator
	sync.atomic_store_explicit(&h.refs, 1, .Release)
	h.st = st
	st.user_dict_host = h
	return h
}

@(private = "package")
watch_user_dict :: proc(h: ^User_Dict_Host, notification: cstring) {
	if h.watch == nil {
		h.watch = konbu_user_dict_watch_create(notification, user_dict_on_system_change, h)
	}
}

// Enable reading the macOS user dictionary (`NSSpellChecker.userReplacementsDictionary`)
// and observing `NSSpellCheckerDidChangeAutomaticTextReplacementNotification`.
// Called ONLY in production IMK server startup (never in tests or evals).
session_table_enable_system_user_dict :: proc(st: ^Session_Table) -> bool {
	h := ensure_user_dict_host(st)
	if h == nil {
		return false
	}
	sync.mutex_lock(&h.mu)
	h.system_enabled = true
	sync.mutex_unlock(&h.mu)
	watch_user_dict(h, DICTIONARY_CHANGED_NOTIFICATION)
	st.user_dict_dirty = true
	return true
}

// Configure `~/.config/konbu/dictionary.toml` path and optional TOML reader (TASK.md Section 2b).
// Without a reader (`reader == nil`), the file counts as absent.
// Never reads on key press; checked at activation via stat(2) (mtime/size/inode).
session_table_configure_user_dict_file :: proc(
	st: ^Session_Table,
	file_path: string,
	reader: engine.User_Dict_TOML_Reader,
	load_sync := false,
) -> bool {
	h := ensure_user_dict_host(st)
	if h == nil {
		return false
	}
	cloned := ""
	if len(file_path) > 0 {
		cl, cerr := strings.clone(file_path, h.allocator)
		if cerr != .None {
			return false
		}
		cloned = cl
	}
	sync.mutex_lock(&h.mu)
	old_path := h.file_path
	h.file_path = cloned
	h.toml_reader = reader
	h.last_file_stat = {}
	h.has_file_stat = false
	use_sys := h.system_enabled
	pfn := h.provider_fn
	pctx := h.provider_ctx
	h.version_seq += 1
	ver := h.version_seq
	sync.mutex_unlock(&h.mu)
	if len(old_path) > 0 {
		delete(old_path, h.allocator)
	}
	if reader == nil {
		st.user_dict_file_status = {}
		return true
	}
	if load_sync {
		built, fstatus, fstat, ok := build_user_dict_combined_sources(
			cloned,
			reader,
			use_sys,
			pfn,
			pctx,
			ver,
			st.allocator,
		)
		if !ok {
			return false
		}
		sync.mutex_lock(&h.mu)
		h.last_file_stat = fstat
		h.has_file_stat = true
		sync.mutex_unlock(&h.mu)
		install_user_dict_on_table(st, built)
		st.user_dict_file_status = fstatus
		st.user_dict_reloads += 1
		return true
	}
	st.user_dict_dirty = true
	return true
}

// Check `dictionary.toml` stat(2) (mtime, size, inode, symlink target, atomic rename) ONLY at
// session activation — NEVER on key press and NEVER in secure input.
@(private = "package")
user_dict_check_file_on_activate :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized || st.user_dict_host == nil {
		return
	}
	if st.is_secure_input != nil && st.is_secure_input() {
		return
	}
	h := st.user_dict_host
	sync.mutex_lock(&h.mu)
	dead := h.destroyed
	reader := h.toml_reader
	has_prev := h.has_file_stat
	prev := h.last_file_stat
	path_buf: [1024]u8
	path_len := 0
	if !dead && reader != nil && len(h.file_path) > 0 && len(h.file_path) < len(path_buf) {
		path_len = copy(path_buf[:], transmute([]u8)h.file_path)
	}
	sync.mutex_unlock(&h.mu)

	if dead || reader == nil || path_len == 0 {
		return
	}
	cur := engine.user_dict_file_stat(string(path_buf[:path_len]))
	if !has_prev || cur != prev {
		st.user_dict_dirty = true
	}
}

// Schedule an asynchronous reload of the user dictionary off the key path.
// Safe to call from `activateServer:` or change notification; no-op in secure input.
session_table_request_user_dict_reload :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized || st.user_dict_host == nil {
		return
	}
	if st.is_secure_input != nil && st.is_secure_input() {
		st.user_dict_dirty = true
		return
	}
	h := st.user_dict_host
	sync.mutex_lock(&h.mu)
	has_any_source := h.system_enabled || h.provider_fn != nil || (h.toml_reader != nil && len(h.file_path) > 0)
	if h.destroyed || !has_any_source {
		sync.mutex_unlock(&h.mu)
		return
	}
	if h.reload_in_flight {
		h.reload_needed = true
		sync.mutex_unlock(&h.mu)
		return
	}
	h.reload_in_flight = true
	h.reload_needed = false
	sync.mutex_unlock(&h.mu)
	st.user_dict_dirty = false

	user_dict_host_retain(h)
	konbu_spell_dispatch_bg(user_dict_bg_worker, h)
}

// Test / injected-provider API: replace `st`'s user dictionary synchronously from invented entries.
// Never touches macOS `NSSpellChecker.userReplacementsDictionary`.
session_table_set_user_dict_entries :: proc(
	st: ^Session_Table,
	raw: []engine.User_Dict_Input_Entry,
) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	ver := (st.user_dict.version + 1) if st.user_dict != nil else u64(1)
	ud, err := engine.user_dict_build(raw, ver, st.allocator)
	if err != .None {
		return false
	}
	boxed, berr := new(engine.User_Dict, st.allocator)
	if berr != .None {
		engine.user_dict_destroy(&ud)
		return false
	}
	boxed^ = ud
	install_user_dict_on_table(st, boxed)
	st.user_dict_reloads += 1
	return true
}

// Test / injected-provider API: register a provider callback and reload outside the key path.
session_table_set_user_dict_provider :: proc(
	st: ^Session_Table,
	fn: User_Dict_Provider_Proc,
	ctx: rawptr,
	load_sync := true,
) -> bool {
	h := ensure_user_dict_host(st)
	if h == nil {
		return false
	}
	sync.mutex_lock(&h.mu)
	h.provider_fn = fn
	h.provider_ctx = ctx
	h.system_enabled = false
	h.version_seq += 1
	ver := h.version_seq
	sync.mutex_unlock(&h.mu)

	if load_sync && fn != nil {
		entries, owned_strs, pok := fn(ctx, st.allocator)
		if !pok {
			return false
		}
		ud, uerr := engine.user_dict_build(entries, ver, st.allocator)
		if entries != nil {
			if owned_strs {
				for e in entries {
					if e.input != "" do delete(e.input, st.allocator)
					if e.phrase != "" do delete(e.phrase, st.allocator)
				}
			}
			delete(entries, st.allocator)
		}
		if uerr != .None {
			return false
		}
		boxed, berr := new(engine.User_Dict, st.allocator)
		if berr != .None {
			engine.user_dict_destroy(&ud)
			return false
		}
		boxed^ = ud
		install_user_dict_on_table(st, boxed)
		st.user_dict_reloads += 1
		return true
	}
	if !load_sync {
		session_table_request_user_dict_reload(st)
	}
	return true
}

// Simulate a change notification in tests (triggers provider reload off the key path or sync).
session_table_notify_user_dict_changed :: proc(st: ^Session_Table, sync_reload := false) {
	if st == nil || !st.initialized || st.user_dict_host == nil {
		return
	}
	if sync_reload {
		h := st.user_dict_host
		sync.mutex_lock(&h.mu)
		pfn := h.provider_fn
		pctx := h.provider_ctx
		sync.mutex_unlock(&h.mu)
		if pfn != nil {
			_ = session_table_set_user_dict_provider(st, pfn, pctx, load_sync = true)
		}
		return
	}
	session_table_request_user_dict_reload(st)
}

@(private = "package")
destroy_table_user_dict :: proc(st: ^Session_Table) {
	if st == nil {
		return
	}
	if st.user_dict_host != nil {
		h := st.user_dict_host
		st.user_dict_host = nil
		sync.mutex_lock(&h.mu)
		h.destroyed = true
		h.st = nil
		w := h.watch
		h.watch = nil
		sync.mutex_unlock(&h.mu)
		if w != nil {
			konbu_user_dict_watch_destroy(w)
		}
		user_dict_host_release(h)
	}
	if st.user_dict != nil {
		engine.user_dict_destroy(st.user_dict)
		free(st.user_dict, st.allocator)
		st.user_dict = nil
	}
}

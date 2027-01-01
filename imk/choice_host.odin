package imk

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "konbu:engine"
import "konbu:settings"

// Main-thread own-choice store host, file persistence, foreign-key/deletion reconciliation,
// and privacy-timer integration (design-docs/own-choices.md §5, §6, §9; REVIEW finding L3).
//
// Invariants:
// - Runs strictly on the main thread; worker threads never access `st.choice_store`.
// - No file I/O ever occurs inside key handling (`handle_key` / `session_expire_all_privacy`).
// - No word, fingerprint, weight, or count is ever written to logs.
// - File permissions are always 0600; reads require O_NOFOLLOW, regular file, and own uid.

@(private = "file")
CHOICE_TMP_KEY_PREFIX :: ".choices.key.tmp."
@(private = "file")
CHOICE_TMP_BIN_PREFIX :: ".choices.bin.tmp."

// ---------------------------------------------------------------------------
// Host callbacks wired into `st.choice_store`
// ---------------------------------------------------------------------------

@(private = "file")
choice_host_all_empty :: proc(ctx: rawptr) -> bool {
	st := (^Session_Table)(ctx)
	if st == nil || !st.initialized {
		return false
	}
	for _, entry in st.entries {
		if entry != nil && !entry.closed && entry_has_open_composition(entry) {
			return false
		}
	}
	return true
}

@(private = "file")
choice_host_on_exchange :: proc(ctx: rawptr, enabled: bool) {
	st := (^Session_Table)(ctx)
	if st == nil || !st.initialized {
		return
	}
	for _, entry in st.entries {
		if entry != nil && !entry.closed && entry.has_sess {
			engine.own_choice_drop_all(&entry.sess)
			engine.session_set_choice_store(&entry.sess, &st.choice_store if enabled else nil)
		}
	}
}

@(private = "package")
choice_host_init :: proc(st: ^Session_Table) {
	if st == nil {
		return
	}
	engine.choice_store_init(&st.choice_store, st.allocator, enabled = false)
	st.choice_store.all_empty_ctx = rawptr(st)
	st.choice_store.all_empty_fn = choice_host_all_empty
	st.choice_store.on_exchange_ctx = rawptr(st)
	st.choice_store.on_exchange_fn = choice_host_on_exchange
	st.choice_due_ns = 0
	st.choice_save_err_logged = false
	st.choice_io_ops = 0
}

// Configure explicit choices.key and choices.bin paths (used by model_host_configure and tests).
session_table_set_choice_paths :: proc(st: ^Session_Table, key_path: string, file_path: string) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	next_key := ""
	next_file := ""
	if len(key_path) > 0 {
		s, err := strings.clone(key_path, st.allocator)
		if err != .None {
			return false
		}
		next_key = s
	}
	if len(file_path) > 0 {
		s, err := strings.clone(file_path, st.allocator)
		if err != .None {
			if len(next_key) > 0 do delete(next_key, st.allocator)
			return false
		}
		next_file = s
	}
	if len(st.choice_key_path) > 0 {
		delete(st.choice_key_path, st.allocator)
	}
	if len(st.choice_file_path) > 0 {
		delete(st.choice_file_path, st.allocator)
	}
	st.choice_key_path = next_key
	st.choice_file_path = next_file
	return true
}

@(private = "package")
choice_host_set_paths_from_settings :: proc(st: ^Session_Table, settings_path: string) {
	if st == nil || len(settings_path) == 0 {
		return
	}
	dir := filepath.dir(settings_path)
	if len(dir) == 0 {
		return
	}
	paths, err := settings.paths_for_dir(dir, st.allocator)
	if err != .None {
		return
	}
	defer settings.destroy_paths(&paths, st.allocator)
	_ = session_table_set_choice_paths(st, paths.choices_key, paths.choices_file)
}

// ---------------------------------------------------------------------------
// Secure regular-file I/O with counting layer (design-docs/own-choices.md §6, §11)
// ---------------------------------------------------------------------------

@(private = "file")
choice_write_all_fd :: proc(fd: posix.FD, data: []u8) -> bool {
	off := 0
	for off < len(data) {
		rem := len(data) - off
		n := posix.write(fd, raw_data(data[off:]), uint(rem))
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

// Open and read a regular, own-uid, non-symlink file into `buf` up to `max_bytes`.
// Fails if the file is a symlink, not regular, owned by another uid, or larger than `max_bytes`.
@(private = "file")
choice_read_regular_own :: proc(st: ^Session_Table, path: string, buf: []u8, max_bytes: int) -> (n_read: int, ok: bool) {
	if st == nil || len(path) == 0 || strings.index_byte(path, 0) >= 0 || max_bytes > len(buf) {
		return 0, false
	}
	st.choice_io_ops += 1
	cpath, cerr := strings.clone_to_cstring(path, st.allocator)
	if cerr != nil {
		return 0, false
	}
	defer delete(cpath, st.allocator)

	fd: posix.FD = -1
	for {
		fd = posix.open(cpath, {.NOFOLLOW, .NONBLOCK, .CLOEXEC})
		if fd < 0 && posix.errno() == .EINTR {
			continue
		}
		break
	}
	if fd < 0 {
		return 0, false
	}
	defer _ = posix.close(fd)

	fi: posix.stat_t
	if posix.fstat(fd, &fi) != .OK {
		return 0, false
	}
	if !posix.S_ISREG(fi.st_mode) {
		return 0, false
	}
	if fi.st_uid != posix.geteuid() {
		return 0, false
	}
	if fi.st_size < 0 || int(fi.st_size) > max_bytes {
		return 0, false
	}

	total := 0
	for {
		// Read up to max_bytes + 1 using a 1-byte probe if full to catch concurrent growth.
		if total < max_bytes {
			n := posix.read(fd, raw_data(buf[total:]), uint(max_bytes - total))
			if n < 0 {
				if posix.errno() == .EINTR {
					continue
				}
				return 0, false
			}
			if n == 0 {
				break
			}
			total += int(n)
		} else {
			extra: [1]u8
			n := posix.read(fd, raw_data(extra[:]), 1)
			if n < 0 {
				if posix.errno() == .EINTR {
					continue
				}
				return 0, false
			}
			if n > 0 {
				return 0, false
			}
			break
		}
	}
	return total, true
}

@(private = "file")
choice_read_key_file :: proc(st: ^Session_Table) -> (key: [engine.CHOICE_KEY_BYTES]u8, valid: bool) {
	if st == nil || len(st.choice_key_path) == 0 {
		return {}, false
	}
	n, ok := choice_read_regular_own(st, st.choice_key_path, key[:], engine.CHOICE_KEY_BYTES)
	if !ok || n != engine.CHOICE_KEY_BYTES {
		return {}, false
	}
	return key, true
}

@(private = "file")
choice_read_record_file :: proc(st: ^Session_Table, key: [engine.CHOICE_KEY_BYTES]u8) -> (rec: engine.Choice_Record) {
	if st == nil || len(st.choice_file_path) == 0 {
		return {}
	}
	buf, aerr := make([]u8, engine.CHOICE_MAX_FILE_BYTES, st.allocator)
	if aerr != .None {
		return {}
	}
	defer delete(buf, st.allocator)
	n, ok := choice_read_regular_own(st, st.choice_file_path, buf, engine.CHOICE_MAX_FILE_BYTES)
	if !ok || n < engine.CHOICE_HEADER_BYTES {
		return {}
	}
	if !engine.choice_record_decode(buf[:n], key, &rec) {
		return {}
	}
	return rec
}

// Best-effort cleanup of leftover temp files from a prior crash (design-docs/own-choices.md §6).
@(private = "file")
choice_cleanup_leftover_temps :: proc(st: ^Session_Table, dir: string) {
	if st == nil || len(dir) == 0 || strings.index_byte(dir, 0) >= 0 {
		return
	}
	cdir, cerr := strings.clone_to_cstring(dir, st.allocator)
	if cerr != nil {
		return
	}
	defer delete(cdir, st.allocator)
	d := posix.opendir(cdir)
	if d == nil {
		return
	}
	defer _ = posix.closedir(d)
	for {
		ent := posix.readdir(d)
		if ent == nil {
			break
		}
		name := string(cstring(&ent.d_name[0]))
		if strings.has_prefix(name, CHOICE_TMP_KEY_PREFIX) || strings.has_prefix(name, CHOICE_TMP_BIN_PREFIX) {
			full, jerr := filepath.join({dir, name}, st.allocator)
			if jerr == .None {
				if cfull, fcerr := strings.clone_to_cstring(full, st.allocator); fcerr == nil {
					st.choice_io_ops += 1
					_ = posix.unlink(cfull)
					delete(cfull, st.allocator)
				}
				delete(full, st.allocator)
			}
		}
	}
}

@(private = "file")
choice_append_u64 :: proc(buf: []u8, pos: int, v: u64) -> int {
	tmp: [20]u8
	n := 0
	x := v
	if x == 0 {
		tmp[0] = '0'
		n = 1
	} else {
		for x > 0 {
			tmp[n] = u8('0' + (x % 10))
			x /= 10
			n += 1
		}
	}
	p := pos
	for i := n - 1; i >= 0; i -= 1 {
		if p < len(buf) {
			buf[p] = tmp[i]
			p += 1
		}
	}
	return p
}

@(private = "file")
choice_format_tmp_name :: proc(buf: []u8, prefix: string, pid: posix.pid_t, tick: i64, attempt: int) -> string {
	p := copy(buf, prefix)
	p = choice_append_u64(buf, p, u64(pid) if pid >= 0 else 0)
	if p < len(buf) { buf[p] = '.'; p += 1 }
	p = choice_append_u64(buf, p, u64(tick))
	if p < len(buf) { buf[p] = '.'; p += 1 }
	p = choice_append_u64(buf, p, u64(attempt) if attempt >= 0 else 0)
	return string(buf[:p])
}

@(private = "file")
choice_log_save_err_once :: proc(st: ^Session_Table) {
	if st == nil || st.choice_save_err_logged {
		return
	}
	st.choice_save_err_logged = true
	// Fixed text only — never logs any word, fingerprint, weight, or count (design-docs/own-choices.md §6).
	msg := "konbu: choice save failed\n"
	_ = posix.write(posix.STDERR_FILENO, raw_data(msg), uint(len(msg)))
}

// Reconcile on-disk choices.key against current memory state per the 4-row table in design-docs/own-choices.md §6.
// Returns `exchanged = true` if an exchange was staged (whether applied now or waiting).
@(private = "file")
choice_reconcile_disk_key :: proc(st: ^Session_Table, is_activate: bool) -> (exchanged: bool, applied_now: bool) {
	disk_key, disk_valid := choice_read_key_file(st)
	mem_has := st.choice_store.has_key && st.choice_store.enabled
	mem_key := st.choice_store.key
	mem_on_disk := st.choice_store.key_on_disk

	if disk_valid {
		if mem_has && mem_on_disk && disk_key == mem_key && st.choice_store.waiting == nil {
			return false, false
		}
		// Avoid re-staging an identical waiting exchange on repeated activations.
		if st.choice_store.waiting != nil && !st.choice_store.waiting.off &&
		   st.choice_store.waiting.key_on_disk && st.choice_store.waiting.key == disk_key {
			return true, false
		}
		rec := choice_read_record_file(st, disk_key)
		applied, _ := engine.choice_store_stage_exchange(&st.choice_store, false, disk_key, true, &rec)
		return true, applied
	}

	// Disk key is missing or invalid.
	if mem_has && mem_on_disk {
		// Was on disk, now deleted/corrupted -> new random key in memory, key_on_disk = false, empty record.
		new_key: [engine.CHOICE_KEY_BYTES]u8
		engine.choice_generate_key(&new_key)
		applied, _ := engine.choice_store_stage_exchange(&st.choice_store, false, new_key, false, nil)
		return true, applied
	}
	if !mem_has && is_activate {
		// First load with no key on disk -> new random key in memory, key_on_disk = false, empty record.
		if st.choice_store.waiting != nil && !st.choice_store.waiting.off && !st.choice_store.waiting.key_on_disk {
			return true, false
		}
		new_key: [engine.CHOICE_KEY_BYTES]u8
		engine.choice_generate_key(&new_key)
		applied, _ := engine.choice_store_stage_exchange(&st.choice_store, false, new_key, false, nil)
		return true, applied
	}
	// Missing/invalid on disk and key_on_disk == false -> go on with key in memory.
	return false, false
}

// ---------------------------------------------------------------------------
// Activation, timer, deactivate, destroy hooks (design-docs/own-choices.md §6 + REVIEW L3)
// ---------------------------------------------------------------------------

// True iff anything in the store or any session's held batch is waiting to settle/save.
@(private = "package")
choice_host_waits :: proc(st: ^Session_Table) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	if engine.choice_store_waits(&st.choice_store) {
		return true
	}
	for _, entry in st.entries {
		if entry != nil && !entry.closed && entry.has_sess && entry.sess.choice.held_batch.count > 0 {
			return true
		}
	}
	return false
}

// Arm the 60 s choice save timer (design-docs/own-choices.md §6 `choice_arm`). Never touches files.
@(private = "package")
choice_arm :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized {
		return
	}
	st.choice_due_ns = current_time_ns(st) + effective_privacy_expire_ns(st)
	schedule_privacy_timer(st, 0, 0)
}

// Called on all exit paths of `model_host_on_activate` after settings are loaded (design-docs/own-choices.md §6, REVIEW L3).
@(private = "package")
choice_host_on_activate :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized {
		return
	}
	if !st.learn_choices {
		// Off: no file opened; stage an off-exchange if currently enabled or waiting to enable.
		if st.choice_store.enabled || (st.choice_store.waiting != nil && !st.choice_store.waiting.off) {
			applied, _ := engine.choice_store_stage_exchange(&st.choice_store, true, {}, false, nil)
			if !applied {
				choice_arm(st)
			}
		}
		return
	}

	// Enabled: if an off-exchange was waiting while the store stayed enabled, drop it first
	// so unsaved records and active state are preserved (REVIEW finding L1).
	if st.choice_store.enabled && st.choice_store.waiting != nil && st.choice_store.waiting.off {
		_ = engine.choice_store_cancel_waiting_off(&st.choice_store)
	}

	if len(st.choice_key_path) == 0 || len(st.choice_file_path) == 0 {
		// Memory-only (no disk paths configured).
		if !st.choice_store.enabled && (st.choice_store.waiting == nil || st.choice_store.waiting.off) {
			new_key: [engine.CHOICE_KEY_BYTES]u8
			engine.choice_generate_key(&new_key)
			applied, _ := engine.choice_store_stage_exchange(&st.choice_store, false, new_key, false, nil)
			if !applied {
				choice_arm(st)
			}
		}
		return
	}

	exchanged, applied := choice_reconcile_disk_key(st, is_activate = true)
	if exchanged && !applied {
		choice_arm(st)
	}
}

// Save `st.choice_store` to disk if dirty (design-docs/own-choices.md §6).
// Only called from `choice_tick`, `session_deactivate_inner`, and `session_table_destroy` — NEVER on a key.
@(private = "package")
choice_host_save :: proc(st: ^Session_Table) -> bool {
	if st == nil || !st.initialized {
		return false
	}
	if !st.choice_store.enabled || !st.choice_store.has_key || !st.choice_store.dirty || st.choice_store.waiting != nil {
		return false
	}
	if len(st.choice_key_path) == 0 || len(st.choice_file_path) == 0 {
		return false
	}
	if strings.index_byte(st.choice_key_path, 0) >= 0 || strings.index_byte(st.choice_file_path, 0) >= 0 {
		return false
	}

	dir := filepath.dir(st.choice_file_path)
	if len(dir) > 0 && dir != "." {
		if merr := os.make_directory_all(dir); merr != nil && merr != os.General_Error.Exist {
			choice_log_save_err_once(st)
			return false
		}
		choice_cleanup_leftover_temps(st, dir)
	}

	// Step 1: check choices.key on disk before writing anything (design-docs/own-choices.md §6).
	exchanged, _ := choice_reconcile_disk_key(st, is_activate = false)
	if exchanged {
		// Foreign key or deletion detected: exchange staged/applied, write nothing now.
		return false
	}

	pid := posix.getpid()
	tick := time.tick_now()._nsec

	// Step 2: if key is not on disk yet, persist choices.key first using O_EXCL|O_NOFOLLOW + link/rename.
	if !st.choice_store.key_on_disk {
		ckey, kcerr := strings.clone_to_cstring(st.choice_key_path, st.allocator)
		if kcerr != nil {
			choice_log_save_err_once(st)
			return false
		}
		defer delete(ckey, st.allocator)

		key_dir := filepath.dir(st.choice_key_path)
		key_written := false
		for attempt in 0 ..< 32 {
			tmp_buf: [96]u8
			tmp_name := choice_format_tmp_name(tmp_buf[:], CHOICE_TMP_KEY_PREFIX, pid, tick, attempt)
			tmp_path, jerr := filepath.join({key_dir, tmp_name}, st.allocator)
			if jerr != nil {
				choice_log_save_err_once(st)
				return false
			}
			defer delete(tmp_path, st.allocator)
			ctmp, tcerr := strings.clone_to_cstring(tmp_path, st.allocator)
			if tcerr != nil {
				choice_log_save_err_once(st)
				return false
			}
			defer delete(ctmp, st.allocator)

			st.choice_io_ops += 1
			fd := posix.open(ctmp, {.WRONLY, .CREAT, .EXCL, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
			if fd < 0 {
				if posix.errno() == .EEXIST {
					continue
				}
				choice_log_save_err_once(st)
				return false
			}
			wok := choice_write_all_fd(fd, st.choice_store.key[:])
			sok := wok && (posix.fsync(fd) == .OK)
			cok := posix.close(fd) == .OK
			if !wok || !sok || !cok {
				_ = posix.unlink(ctmp)
				choice_log_save_err_once(st)
				return false
			}

			st.choice_io_ops += 1
			if posix.link(ctmp, ckey) == .OK {
				_ = posix.unlink(ctmp)
				st.choice_store.key_on_disk = true
				key_written = true
				break
			}
			link_err := posix.errno()
			if link_err == .EEXIST {
				// Re-check choices.key: valid -> foreign key appeared; invalid -> replace with rename.
				disk_key, disk_valid := choice_read_key_file(st)
				if disk_valid {
					_ = posix.unlink(ctmp)
					rec := choice_read_record_file(st, disk_key)
					_, _ = engine.choice_store_stage_exchange(&st.choice_store, false, disk_key, true, &rec)
					return false
				}
				st.choice_io_ops += 1
				if posix.rename(ctmp, ckey) == 0 {
					st.choice_store.key_on_disk = true
					key_written = true
					break
				}
			}
			_ = posix.unlink(ctmp)
			choice_log_save_err_once(st)
			return false
		}
		if !key_written {
			choice_log_save_err_once(st)
			return false
		}
	}

	// Step 3: encode and atomically replace choices.bin (0600, O_EXCL|O_NOFOLLOW, fsync, rename).
	buf, berr := make([]u8, engine.CHOICE_MAX_FILE_BYTES, st.allocator)
	if berr != .None {
		choice_log_save_err_once(st)
		return false
	}
	defer delete(buf, st.allocator)
	n_bytes, enc_ok := engine.choice_record_encode(&st.choice_store.record, st.choice_store.key, buf)
	if !enc_ok {
		choice_log_save_err_once(st)
		return false
	}

	cbin, bcerr := strings.clone_to_cstring(st.choice_file_path, st.allocator)
	if bcerr != nil {
		choice_log_save_err_once(st)
		return false
	}
	defer delete(cbin, st.allocator)

	for attempt in 0 ..< 32 {
		tmp_buf: [96]u8
		tmp_name := choice_format_tmp_name(tmp_buf[:], CHOICE_TMP_BIN_PREFIX, pid, tick, attempt)
		tmp_path, jerr := filepath.join({dir, tmp_name}, st.allocator)
		if jerr != nil {
			choice_log_save_err_once(st)
			return false
		}
		defer delete(tmp_path, st.allocator)
		ctmp, tcerr := strings.clone_to_cstring(tmp_path, st.allocator)
		if tcerr != nil {
			choice_log_save_err_once(st)
			return false
		}
		defer delete(ctmp, st.allocator)

		st.choice_io_ops += 1
		fd := posix.open(ctmp, {.WRONLY, .CREAT, .EXCL, .NOFOLLOW, .CLOEXEC}, {.IRUSR, .IWUSR})
		if fd < 0 {
			if posix.errno() == .EEXIST {
				continue
			}
			choice_log_save_err_once(st)
			return false
		}
		wok := choice_write_all_fd(fd, buf[:n_bytes])
		sok := wok && (posix.fsync(fd) == .OK)
		cok := posix.close(fd) == .OK
		if !wok || !sok || !cok {
			_ = posix.unlink(ctmp)
			choice_log_save_err_once(st)
			return false
		}
		st.choice_io_ops += 1
		if posix.rename(ctmp, cbin) != 0 {
			_ = posix.unlink(ctmp)
			choice_log_save_err_once(st)
			return false
		}
		st.choice_store.dirty = false
		st.choice_save_err_logged = false
		return true
	}
	choice_log_save_err_once(st)
	return false
}

// Timer tick for choices (design-docs/own-choices.md §6 `choice_tick`):
// if waiting and `now >= choice_due_ns`, settles and saves; if still waiting afterwards,
// pushes `choice_due_ns` out by 60 s so the timer never spins at 1 ms.
@(private = "package")
choice_tick :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized || !choice_host_waits(st) {
		return
	}
	now := current_time_ns(st)
	if now < st.choice_due_ns {
		return
	}
	if engine.choice_store_settle(&st.choice_store) {
		_ = choice_host_save(st)
	}
	if choice_host_waits(st) {
		st.choice_due_ns = now + effective_privacy_expire_ns(st)
	}
}

// Real privacy timer callback entry point (design-docs/own-choices.md §6):
// 1. sweep expired privacy state (expired undo flushes its held batch to the queue)
// 2. choice_tick (settle + save if due; back off 60 s if still waiting)
// 3. sweep again and return shortest remaining delay for re-arming.
session_privacy_timer_tick :: proc(st: ^Session_Table) -> (next_delay_ns: i64, has_pending: bool) {
	if st == nil || !st.initialized {
		return 0, false
	}
	_, _ = session_expire_all_privacy(st)
	choice_tick(st)
	return session_expire_all_privacy(st)
}

// Called from `session_deactivate_inner` after `clear_entry_privacy` and before `sync_privacy_timer_after_clear` (design-docs/own-choices.md §6 item 3).
@(private = "package")
choice_host_on_deactivate :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized {
		return
	}
	if engine.choice_store_settle(&st.choice_store) {
		_ = choice_host_save(st)
	}
	if choice_host_waits(st) {
		st.choice_due_ns = current_time_ns(st) + effective_privacy_expire_ns(st)
	}
}

// Called from `session_table_destroy` BEFORE entries are freed (design-docs/own-choices.md §6 item 4).
@(private = "package")
choice_host_on_destroy :: proc(st: ^Session_Table) {
	if st == nil || !st.initialized {
		return
	}
	for _, entry in st.entries {
		if entry != nil && entry.has_sess {
			_ = engine.own_choice_flush_held(&entry.sess)
		}
	}
	if engine.choice_store_settle_for_destroy(&st.choice_store) {
		_ = choice_host_save(st)
	}
	engine.choice_store_destroy(&st.choice_store)
	if len(st.choice_key_path) > 0 {
		delete(st.choice_key_path, st.allocator)
		st.choice_key_path = ""
	}
	if len(st.choice_file_path) > 0 {
		delete(st.choice_file_path, st.allocator)
		st.choice_file_path = ""
	}
}

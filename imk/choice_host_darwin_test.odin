#+test
#+build darwin
package imk

import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import "konbu:engine"
import "konbu:settings"

@(private = "file")
g_ch_test_clock_ns: i64

@(private = "file")
ch_test_clock :: proc() -> i64 {
	return g_ch_test_clock_ns
}

@(private = "file")
g_ch_test_secure: bool

@(private = "file")
ch_test_secure :: proc() -> bool {
	return g_ch_test_secure
}

@(private = "file")
ch_file_mode :: proc(path: string) -> (u32, bool) {
	cpath, err := strings.clone_to_cstring(path, context.allocator)
	if err != nil do return 0, false
	defer delete(cpath)
	st: posix.stat_t
	if posix.stat(cpath, &st) != .OK do return 0, false
	return u32(transmute(u16)st.st_mode) & 0o777, true
}

@(private = "file")
ch_chmod :: proc(path: string, mode: posix.mode_t) -> bool {
	cpath, err := strings.clone_to_cstring(path, context.allocator)
	if err != nil do return false
	defer delete(cpath)
	return posix.chmod(cpath, mode) == .OK
}

@(private = "file")
ch_symlink :: proc(target: string, link_path: string) -> bool {
	ct, e1 := strings.clone_to_cstring(target, context.allocator)
	if e1 != nil do return false
	defer delete(ct)
	cl, e2 := strings.clone_to_cstring(link_path, context.allocator)
	if e2 != nil do return false
	defer delete(cl)
	return posix.symlink(ct, cl) == .OK
}

@(private = "file")
ch_mkfifo :: proc(path: string) -> bool {
	cp, err := strings.clone_to_cstring(path, context.allocator)
	if err != nil do return false
	defer delete(cp)
	return posix.mkfifo(cp, {.IRUSR, .IWUSR}) == .OK
}

@(private = "file")
ch_pick_surface :: proc(t: ^testing.T, ctrl: rawptr, id: Session_ID, surf: string) -> bool {
	if !send_key(ctrl, engine.Key{kind = .Space}) do return false
	e, ok := session_table_lookup(runtime_table(), id)
	if !ok || !e.has_sess do return false
	cands, _ := engine.session_seg_candidates(&e.sess)
	target_idx := -1
	for c, ci in cands {
		if c.surface == surf {
			target_idx = ci
			break
		}
	}
	if target_idx < 0 do return false
	for _ in 0 ..< target_idx {
		if !send_key(ctrl, engine.Key{kind = .Down}) do return false
	}
	return send_key(ctrl, engine.Key{kind = .Enter})
}

// ---------------------------------------------------------------------------
// 1. Next composition, failed-commit retry, timer + real darwin_privacy_timer_cb,
//    0600 permissions, no plaintext words, undone choice writes nothing,
//    overdue sweep on key performs ZERO file I/O (design-docs/own-choices.md §6, §11, REVIEW L3).
// ---------------------------------------------------------------------------

@(test)
test_choice_host_next_comp_retry_timer_and_real_darwin_cb :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-choice-t1-*", context.allocator)
	if !testing.expect(t, terr == nil) do return
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	paths, perr := settings.paths_for_dir(tmp_dir, context.allocator)
	if !testing.expect(t, perr == .None) do return
	defer settings.destroy_paths(&paths, context.allocator)

	md := build_test_mock_dict(nil, nil)
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect(t, eerr == .None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_ch_test_clock_ns = 10_000_000_000
	st.now_mono_ns = ch_test_clock

	// Configure with model_host DISABLED (`enabled = false`) to verify REVIEW finding L3:
	// choice activation hook MUST still run on activation!
	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled       = false,
		settings_path = paths.settings_file,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	client := fake_client_table(&fc)

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ctrl := create_controller_for_test()
	if !testing.expect(t, ctrl != nil) do return
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(st, id, &client))

	controller_activate(ctrl)
	controller_set_mode(ctrl, INPUT_MODE_JAPANESE)
	// L3 verified: even with model_host disabled, activation enabled choice_store!
	testing.expect(t, st.choice_store.enabled && st.choice_store.has_key)

	// (a) Choose 箸 and confirm with Return -> works in the VERY NEXT composition!
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, ch_pick_surface(t, ctrl, id, "箸"))
	testing.expect_value(t, fake_client_text(&fc), "箸")

	// Very next composition immediately proposes 箸!
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "箸")
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	testing.expect_value(t, fake_client_text(&fc), "箸箸")

	// (b) 60s timer via real darwin_privacy_timer_cb saves choices.key & choices.bin (mode 0600, no plaintext).
	testing.expect(t, !os.exists(paths.choices_file), "not saved before 60s")
	g_ch_test_clock_ns += PRIVACY_EXPIRE_NS + 1_000_000_000
	darwin_privacy_timer_cb(rawptr(st))
	testing.expect(t, os.exists(paths.choices_key), "choices.key written by real darwin_privacy_timer_cb")
	testing.expect(t, os.exists(paths.choices_file), "choices.bin written by real darwin_privacy_timer_cb")

	kmode, kok := ch_file_mode(paths.choices_key)
	bmode, bok := ch_file_mode(paths.choices_file)
	testing.expect(t, kok && kmode == 0o600, "choices.key mode 0600")
	testing.expect(t, bok && bmode == 0o600, "choices.bin mode 0600")

	bin_bytes, berr := os.read_entire_file_from_path(paths.choices_file, context.allocator)
	testing.expect(t, berr == nil && len(bin_bytes) >= engine.CHOICE_HEADER_BYTES && len(bin_bytes) <= engine.CHOICE_MAX_FILE_BYTES)
	bin_str := string(bin_bytes)
	testing.expect(t, !strings.contains(bin_str, "はし") && !strings.contains(bin_str, "橋") && !strings.contains(bin_str, "箸"), "no plaintext words in choices.bin")
	delete(bin_bytes)

	// (c) Failed commit + retry -> still records choice (端) and works in next composition;
	//     second choice (picking 橋 when 端 is proposed) restarts the 60s pause!
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	fire_calm_pause_for_test(st)
	fc.config.throw_on_insert_count = 1
	testing.expect(t, ch_pick_surface(t, ctrl, id, "端"))
	// Retry Enter succeeds -> 端 (w=4) now beats 箸 (decayed 4->2)!
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Enter}))
	// Next composition immediately proposes 端!
	g_ch_test_clock_ns += 50 * 1_000_000_000
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "端")
	// Choice #2: pick 橋 (differs from proposal 端) -> restarts 60s pause!
	testing.expect(t, ch_pick_surface(t, ctrl, id, "橋"))
	// Start and cancel a composition so held_batch flushes into queue & settles -> dirty=true.
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc), "橋")
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))

	// 50s after 2nd choice: NOT saved yet (dirty still true); 15s later: saved!
	g_ch_test_clock_ns += 50 * 1_000_000_000
	session_privacy_timer_tick(st)
	testing.expect(t, st.choice_store.dirty, "2nd choice restarted 60s pause")
	g_ch_test_clock_ns += 15 * 1_000_000_000
	session_privacy_timer_tick(st)
	testing.expect(t, !st.choice_store.dirty, "saved after restarted 60s pause")

	// (d) Undone choice arms nothing and writes nothing!
	io_before_undo := st.choice_io_ops
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect(t, ch_pick_surface(t, ctrl, id, "箸"))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Undo}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
	g_ch_test_clock_ns += PRIVACY_EXPIRE_NS + 1_000_000_000
	session_privacy_timer_tick(st)
	testing.expect(t, !st.choice_store.dirty, "undone choice did not dirty store")
	testing.expect_value(t, st.choice_io_ops, io_before_undo)

	// (e) Overdue save found by a sweep during handle_key MUST do ZERO file I/O inside handle_key!
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect(t, ch_pick_surface(t, ctrl, id, "箸"))
	g_ch_test_clock_ns += PRIVACY_EXPIRE_NS + 10_000_000_000 // overdue!
	io_before_key := st.choice_io_ops
	testing.expect(t, send_ascii_string(ctrl, "a"))
	testing.expect_value(t, st.choice_io_ops, io_before_key)
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
}

// ---------------------------------------------------------------------------
// 2. No spin (read-only dir & open composition), symlink/bad-key/leftover-temp,
//    key appearing during save (design-docs/own-choices.md §6, §11).
// ---------------------------------------------------------------------------

@(test)
test_choice_host_no_spin_errors_and_file_safety :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-choice-t2-*", context.allocator)
	if !testing.expect(t, terr == nil) do return
	defer {
		_ = ch_chmod(tmp_dir, {.IRUSR, .IWUSR, .IXUSR})
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	paths, perr := settings.paths_for_dir(tmp_dir, context.allocator)
	if !testing.expect(t, perr == .None) do return
	defer settings.destroy_paths(&paths, context.allocator)

	md := build_test_mock_dict(nil, nil)
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect(t, eerr == .None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_ch_test_clock_ns = 10_000_000_000
	st.now_mono_ns = ch_test_clock

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled       = false,
		settings_path = paths.settings_file,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	client := fake_client_table(&fc)

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ctrl := create_controller_for_test()
	if !testing.expect(t, ctrl != nil) do return
	defer release_controller(ctrl)
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(st, id, &client))

	controller_activate(ctrl)
	controller_set_mode(ctrl, INPUT_MODE_JAPANESE)

	// (a) No spin when a composition is left open: next delay after tick is 60s, then succeeds once closed!
	testing.expect(t, send_ascii_string(ctrl, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect(t, ch_pick_surface(t, ctrl, id, "箸"))
	testing.expect(t, send_ascii_string(ctrl, "a")) // leave composition open!
	g_ch_test_clock_ns += PRIVACY_EXPIRE_NS + 1_000_000_000
	session_privacy_timer_tick(st)
	testing.expect_value(t, st.choice_due_ns, g_ch_test_clock_ns + PRIVACY_EXPIRE_NS)
	testing.expect(t, !os.exists(paths.choices_file), "not saved while composition open")

	// Close composition -> next tick saves!
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctrl, engine.Key{kind = .Escape}))

	// (b) Seed a leftover temp file (simulating crash between temp and rename) + make dir read-only ->
	//     no spin on read-only dir (60s backoff), then succeeds and cleans leftover temp once writable!
	tmp_leftover, _ := filepath.join({tmp_dir, ".choices.bin.tmp.99999.1.0"}, context.allocator)
	defer delete(tmp_leftover)
	testing.expect(t, os.write_entire_file(tmp_leftover, transmute([]u8)string("partial")) == nil)

	testing.expect(t, ch_chmod(tmp_dir, {.IRUSR, .IXUSR})) // read-only
	g_ch_test_clock_ns += PRIVACY_EXPIRE_NS + 1_000_000_000
	session_privacy_timer_tick(st)
	testing.expect_value(t, st.choice_due_ns, g_ch_test_clock_ns + PRIVACY_EXPIRE_NS)
	testing.expect(t, st.choice_store.dirty, "still dirty while read-only")

	testing.expect(t, ch_chmod(tmp_dir, {.IRUSR, .IWUSR, .IXUSR})) // writable again
	g_ch_test_clock_ns += PRIVACY_EXPIRE_NS + 1_000_000_000
	session_privacy_timer_tick(st)
	testing.expect(t, !st.choice_store.dirty, "saved once writable")
	testing.expect(t, os.exists(paths.choices_file))
	testing.expect(t, !os.exists(tmp_leftover), "leftover temp cleaned on save")

	// (c) Bad key lengths (0, 15, 17) and symlink key/bin are rejected cleanly.
	for bad_len in ([3]int{0, 15, 17}) {
		bad_buf := make([]u8, bad_len)
		defer delete(bad_buf)
		testing.expect(t, os.write_entire_file(paths.choices_key, bad_buf) == nil)
		controller_activate(ctrl)
		testing.expect(t, !st.choice_store.key_on_disk, "invalid key length not treated as valid disk key")
	}

	// Symlink choices.key rejected (O_NOFOLLOW).
	real_k, _ := filepath.join({tmp_dir, "real_key.dat"}, context.allocator)
	defer delete(real_k)
	k16 := [16]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}
	testing.expect(t, os.write_entire_file(real_k, k16[:]) == nil)
	_ = os.remove(paths.choices_key)
	testing.expect(t, ch_symlink(real_k, paths.choices_key))
	controller_activate(ctrl)
	testing.expect(t, !st.choice_store.key_on_disk, "symlink choices.key rejected")
	_ = os.remove(paths.choices_key)

	// (c2) REVIEW finding M1: FIFO in place of choices.key or choices.bin must never block
	//      (O_NONBLOCK|O_CLOEXEC + S_ISREG rejects it immediately, and save replaces it).
	testing.expect(t, ch_mkfifo(paths.choices_key))
	controller_activate(ctrl)
	testing.expect(t, st.choice_store.enabled && !st.choice_store.key_on_disk, "FIFO choices.key rejected without blocking")
	st.choice_store.dirty = true
	testing.expect(t, choice_host_save(st), "save replaces FIFO choices.key")
	testing.expect(t, st.choice_store.key_on_disk)

	_ = os.remove(paths.choices_file)
	testing.expect(t, ch_mkfifo(paths.choices_file))
	// Reset in-memory state so activation reads the valid key and attempts to read FIFO choices.bin.
	st.choice_store.record = {}
	st.choice_store.has_key = false
	st.choice_store.key_on_disk = false
	controller_activate(ctrl)
	testing.expect(t, st.choice_store.enabled && st.choice_store.key_on_disk && st.choice_store.record.count == 0,
		"FIFO choices.bin rejected without blocking and treated as empty")
	st.choice_store.dirty = true
	testing.expect(t, choice_host_save(st), "save replaces FIFO choices.bin")
	_ = os.remove(paths.choices_key)
	_ = os.remove(paths.choices_file)

	// (d) Foreign key appearing on disk right before first save -> adopted, not overwritten!
	foreign_key := [16]u8{0xde, 0xad, 0xbe, 0xef, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12}
	st.choice_store.key_on_disk = false
	st.choice_store.dirty = true
	testing.expect(t, os.write_entire_file(paths.choices_key, foreign_key[:]) == nil)
	_ = choice_host_save(st)
	testing.expect(t, st.choice_store.key_on_disk && st.choice_store.key == foreign_key, "foreign key adopted on save")
	disk_after, rerr := os.read_entire_file_from_path(paths.choices_key, context.allocator)
	testing.expect(t, rerr == nil && string(disk_after) == string(foreign_key[:]), "foreign key not overwritten")
	delete(disk_after)
}

// ---------------------------------------------------------------------------
// 3. Two sessions, secure field, deletion while dirty & before first save,
//    deferred exchange during open composition, setting off opens zero files
//    (design-docs/own-choices.md §6, §9, §11).
// ---------------------------------------------------------------------------

@(test)
test_choice_host_two_sessions_deletion_exchange_and_off :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-choice-t3-*", context.allocator)
	if !testing.expect(t, terr == nil) do return
	defer {
		_ = ch_chmod(tmp_dir, {.IRUSR, .IWUSR, .IXUSR})
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	paths, perr := settings.paths_for_dir(tmp_dir, context.allocator)
	if !testing.expect(t, perr == .None) do return
	defer settings.destroy_paths(&paths, context.allocator)

	md := build_test_mock_dict(nil, nil)
	defer test_mock_dict_destroy(&md)
	eng, eerr := engine.init(md.view)
	if !testing.expect(t, eerr == .None) do return
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()
	st := runtime_table()
	g_ch_test_clock_ns = 10_000_000_000
	st.now_mono_ns = ch_test_clock

	testing.expect(t, session_table_configure_model(st, Model_Host_Config{
		enabled       = false,
		settings_path = paths.settings_file,
	}))

	fc1, fc2: Fake_Client
	testing.expect(t, fake_client_init(&fc1, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc1)
	testing.expect(t, fake_client_init(&fc2, "", Fake_Client_Config{bundle_id = "com.apple.Notes"}))
	defer fake_client_destroy(&fc2)
	c1 := fake_client_table(&fc1)
	c2 := fake_client_table(&fc2)

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	ctrl1 := create_controller_for_test()
	ctrl2 := create_controller_for_test()
	if !testing.expect(t, ctrl1 != nil && ctrl2 != nil) do return
	defer release_controller(ctrl1)
	defer release_controller(ctrl2)
	id1 := controller_session_id(ctrl1)
	id2 := controller_session_id(ctrl2)
	testing.expect(t, session_set_client_override(st, id1, &c1))
	testing.expect(t, session_set_client_override(st, id2, &c2))

	controller_activate(ctrl1)
	controller_set_mode(ctrl1, INPUT_MODE_JAPANESE)
	controller_activate(ctrl2)
	controller_set_mode(ctrl2, INPUT_MODE_JAPANESE)

	// (a) Two sessions: open composition in ctrl2 stays untouched while ctrl1 commits & deactivates!
	testing.expect(t, send_ascii_string(ctrl2, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc2), "橋")

	// ctrl1 picks 箸 and commits, then deactivates while ctrl2 is STILL composing.
	testing.expect(t, send_ascii_string(ctrl1, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect(t, ch_pick_surface(t, ctrl1, id1, "箸"))
	controller_deactivate(ctrl1)
	// ctrl2's open composition is still "橋" (record did not settle while ctrl2 was open).
	testing.expect_value(t, host_marked_text(&fc2), "橋")
	testing.expect_value(t, st.choice_store.record.count, u32(0))

	// Close ctrl2's composition -> next composition in ctrl2 immediately sees 箸!
	testing.expect(t, send_key(ctrl2, engine.Key{kind = .Enter}))
	testing.expect(t, send_ascii_string(ctrl2, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc2), "箸")
	testing.expect(t, send_key(ctrl2, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctrl2, engine.Key{kind = .Escape}))

	// (b) Deletion while dirty and BEFORE first save -> next activation drops old record,
	//     new choice (端) is saved with the new key and survives a reload!
	testing.expect(t, !os.exists(paths.choices_file), "still before first save")
	testing.expect_value(t, settings.delete_choice_record(paths.choices_key, paths.choices_file, context.allocator), settings.Error.None)
	controller_activate(ctrl2)
	testing.expect_value(t, st.choice_store.record.count, u32(0))

	// Record 端 under the new key and save via timer.
	testing.expect(t, send_ascii_string(ctrl2, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect(t, ch_pick_surface(t, ctrl2, id2, "端"))
	g_ch_test_clock_ns += PRIVACY_EXPIRE_NS + 1_000_000_000
	session_privacy_timer_tick(st)
	testing.expect(t, os.exists(paths.choices_file) && !st.choice_store.dirty)

	// Simulate restart: reset store in memory and re-activate -> 端 is restored from disk!
	st.choice_store.record = {}
	st.choice_store.has_key = false
	st.choice_store.key_on_disk = false
	controller_activate(ctrl2)
	testing.expect_value(t, st.choice_store.record.count, u32(1))
	testing.expect(t, send_ascii_string(ctrl2, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc2), "端")

	// (c) Deletion during an OPEN composition -> waiting exchange, nothing changes until composition ends!
	testing.expect_value(t, settings.delete_choice_record(paths.choices_key, paths.choices_file, context.allocator), settings.Error.None)
	controller_activate(ctrl2)
	testing.expect(t, st.choice_store.waiting != nil, "exchange deferred while composition open")
	testing.expect_value(t, st.choice_store.record.count, u32(1))
	// End composition -> exchange applies, old notes dropped, record now empty!
	testing.expect(t, send_key(ctrl2, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctrl2, engine.Key{kind = .Escape}))
	g_ch_test_clock_ns += PRIVACY_EXPIRE_NS + 1_000_000_000
	session_privacy_timer_tick(st)
	testing.expect(t, st.choice_store.waiting == nil)
	testing.expect_value(t, st.choice_store.record.count, u32(0))

	// (d) Setting off (`learn_choices = false`) opens NO files even when choices.key/bin are unreadable (chmod 0000)!
	testing.expect(t, os.write_entire_file(paths.choices_key, transmute([]u8)string("0123456789abcdef")) == nil)
	testing.expect(t, os.write_entire_file(paths.choices_file, transmute([]u8)string("KOC1")) == nil)
	testing.expect(t, ch_chmod(paths.choices_key, {}))
	testing.expect(t, ch_chmod(paths.choices_file, {}))
	defer {
		_ = ch_chmod(paths.choices_key, {.IRUSR, .IWUSR})
		_ = ch_chmod(paths.choices_file, {.IRUSR, .IWUSR})
	}
	off_cfg := settings.defaults()
	off_cfg.learn_choices = false
	testing.expect_value(t, settings.save(paths.settings_file, off_cfg, context.allocator), settings.Error.None)
	io_before_off := st.choice_io_ops
	controller_activate(ctrl2)
	testing.expect(t, !st.choice_store.enabled)
	testing.expect_value(t, st.choice_io_ops, io_before_off)

	// (e) Secure input -> nothing recorded even when enabled.
	on_cfg := settings.defaults()
	on_cfg.learn_choices = true
	testing.expect_value(t, settings.save(paths.settings_file, on_cfg, context.allocator), settings.Error.None)
	_ = ch_chmod(paths.choices_key, {.IRUSR, .IWUSR})
	_ = ch_chmod(paths.choices_file, {.IRUSR, .IWUSR})
	_ = os.remove(paths.choices_file)
	controller_activate(ctrl2)
	prev_sec := st.is_secure_input
	st.is_secure_input = ch_test_secure
	g_ch_test_secure = true
	_ = send_ascii_string(ctrl2, "hashi")
	g_ch_test_secure = false
	st.is_secure_input = prev_sec
	testing.expect_value(t, st.choice_store.record.count, u32(0))

	// (f) REVIEW finding L1: toggling learn_choices off and back on during one open composition
	//     drops the waiting off-exchange and preserves the active enabled store and unsaved record,
	//     both when choices.key is not yet on disk and when no paths are configured.
	_ = os.remove(paths.choices_key)
	_ = os.remove(paths.choices_file)
	controller_activate(ctrl2)
	testing.expect(t, st.choice_store.enabled && !st.choice_store.key_on_disk)
	// Record an unsaved choice in memory before choices.key is written to disk.
	testing.expect(t, send_ascii_string(ctrl2, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect(t, ch_pick_surface(t, ctrl2, id2, "箸"))
	// Start an open composition so held_batch flushes and settles into unsaved in-memory record (count == 1).
	testing.expect(t, send_ascii_string(ctrl2, "hashi"))
	fire_calm_pause_for_test(st)
	testing.expect_value(t, host_marked_text(&fc2), "箸")
	testing.expect_value(t, st.choice_store.record.count, u32(1))
	testing.expect(t, !st.choice_store.key_on_disk)
	// Toggle OFF during the open composition -> stages waiting off-exchange.
	testing.expect_value(t, settings.save(paths.settings_file, off_cfg, context.allocator), settings.Error.None)
	controller_activate(ctrl2)
	testing.expect(t, st.choice_store.waiting != nil && st.choice_store.waiting.off)
	// Toggle ON again during the same open composition -> waiting off-exchange MUST be dropped!
	testing.expect_value(t, settings.save(paths.settings_file, on_cfg, context.allocator), settings.Error.None)
	controller_activate(ctrl2)
	testing.expect(t, st.choice_store.waiting == nil, "waiting off-exchange dropped when setting turned back on (key not on disk)")
	// End the open composition -> learning stays ON and unsaved record is preserved!
	testing.expect(t, send_key(ctrl2, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctrl2, engine.Key{kind = .Escape}))
	g_ch_test_clock_ns += PRIVACY_EXPIRE_NS + 1_000_000_000
	session_privacy_timer_tick(st)
	testing.expect(t, st.choice_store.enabled && st.choice_store.record.count == 1, "unsaved record preserved after off->on toggle")

	// Same off->on toggle during an open composition with NO disk paths configured (memory-only mode).
	testing.expect(t, session_table_set_choice_paths(st, "", ""))
	testing.expect(t, send_ascii_string(ctrl2, "a"))
	st.learn_choices = false
	choice_host_on_activate(st)
	testing.expect(t, st.choice_store.waiting != nil && st.choice_store.waiting.off)
	st.learn_choices = true
	choice_host_on_activate(st)
	testing.expect(t, st.choice_store.waiting == nil, "waiting off-exchange dropped when setting turned back on (no paths)")
	testing.expect(t, send_key(ctrl2, engine.Key{kind = .Escape}))
	testing.expect(t, send_key(ctrl2, engine.Key{kind = .Escape}))
	testing.expect(t, engine.choice_store_settle(&st.choice_store))
	testing.expect(t, st.choice_store.enabled && st.choice_store.record.count == 1)
}

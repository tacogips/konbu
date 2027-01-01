#+test
#+build darwin
package imk

// S11 integration tests:
//   1. All four settings (live, model, context, punctuation) saved to settings.json are
//      picked up and used by the input method on the next activateServer:.
//   2. Non-blocking konbu-ui launcher via posix_spawn + DISPATCH_SOURCE_TYPE_PROC (NOTE_EXIT)
//      + waitpid(WNOHANG): passes zero user text on argv, answers key events while child runs,
//      brings existing child to front instead of spawning another, and reaps with zero zombies.

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import "konbu:core/text"
import "konbu:engine"
import "konbu:model"
import "konbu:settings"
import "konbu:worker"

@(private = "file")
g_s11_activate_calls: int
@(private = "file")
g_s11_activated_pid: i32

@(private = "file")
s11_fake_activate_pid :: proc(pid: i32) -> bool {
	g_s11_activate_calls += 1
	g_s11_activated_pid = pid
	return true
}

@(private = "file")
s11_marked_text :: proc(fc: ^Fake_Client) -> string {
	if fc == nil || !fc.has_marked || fc.marked_len_u16 == 0 {
		return ""
	}
	txt := fake_client_text(fc)
	bytes := transmute([]u8)txt
	b0 := text.byte_of_utf16(bytes, fc.marked_start_u16)
	b1 := text.byte_of_utf16(bytes, fc.marked_start_u16 + fc.marked_len_u16)
	if b0 > b1 || int(b1) > len(txt) {
		return ""
	}
	return txt[b0:b1]
}

@(private = "file")
s11_bump_mtime :: proc(path: string) {
	cpath, err := strings.clone_to_cstring(path, context.allocator)
	if err != nil {
		return
	}
	defer delete(cpath)
	st: posix.stat_t
	if posix.stat(cpath, &st) != .OK {
		return
	}
	times := [2]posix.timespec{
		{tv_sec = st.st_mtim.tv_sec + 2, tv_nsec = st.st_mtim.tv_nsec},
		{tv_sec = st.st_mtim.tv_sec + 2, tv_nsec = st.st_mtim.tv_nsec},
	}
	_ = posix.utimensat(posix.AT_FDCWD, cpath, &times, {})
}

@(private = "file")
s11_test_resolver :: proc(
	user: rawptr,
	choice: settings.Model_Choice,
	models_dir: string,
	dir_buf: []u8,
) -> (cfg: worker.Model_Config, display_name: string) {
	_ = user
	_ = models_dir
	_ = dir_buf
	switch choice {
	case .None:
		return worker.Model_Config{}, ""
	case .Genmai_90M:
		return worker.Model_Config{
			adapter = model.fake_adapter(),
			dir     = models_dir,
		}, "genmai-90M"
	case .Genmai_310M:
		return worker.Model_Config{
			adapter = model.fake_adapter(),
			dir     = models_dir,
		}, "genmai-310M"
	}
	return worker.Model_Config{}, ""
}

// S11 Acceptance #1: changing live conversion, model, context, and punctuation in settings.json
// takes effect in the input method at the next activateServer:.
@(test)
test_s11_settings_all_four_fields_applied_on_next_activation :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	tmp, terr := os.make_directory_temp("", "konbu-s11-settings-*", context.allocator)
	testing.expect_value(t, terr, os.ERROR_NONE)
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}
	settings_path, jerr := filepath.join({tmp, "settings.json"}, context.allocator)
	testing.expect_value(t, jerr, runtime.Allocator_Error.None)
	defer delete(settings_path)
	weights_path, wjerr := filepath.join({tmp, "konbu.weights"}, context.allocator)
	testing.expect_value(t, wjerr, runtime.Allocator_Error.None)
	defer delete(weights_path)
	testing.expect(t, model.write_fake_weights(weights_path, model.FAKE_ADAPTER_NAME))

	// Start with defaults: live=true, model=genmai-90M, context=true, punctuation=kuten_touten (、。).
	init_cfg := settings.defaults()
	_, serr := settings.save_fields(settings_path, init_cfg, settings.ALL_FIELDS, context.allocator)
	testing.expect_value(t, serr, settings.Error.None)

	testing.expect(t, session_table_configure_model(runtime_table(), Model_Host_Config{
		enabled       = true,
		settings_path = settings_path,
		models_dir    = tmp,
		resolver      = s11_test_resolver,
		use_context   = true,
	}))

	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "前置テキスト", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer {
		controller_will_close(ctrl)
		release_controller(ctrl)
	}
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &c))

	// First activation loads defaults and starts worker with genmai-90M.
	controller_activate(ctrl)
	for _ in 0 ..< 40 {
		pump_main_runloop(0.01)
		w := session_table_worker(runtime_table())
		if w != nil && worker.snapshot(w).model_state == .Ready {
			break
		}
	}
	entry, ok := session_table_lookup(runtime_table(), id)
	testing.expect(t, ok)
	testing.expect(t, entry.sess.comp.live, "initial live=true")
	testing.expect(t, runtime_table().use_context, "initial context=true")
	testing.expect_value(t, entry.sess.punctuation, engine.Punctuation.Kuten_Touten)
	testing.expect_value(t, worker.snapshot(session_table_worker(runtime_table())).model_state, worker.Snapshot{model_state = .Ready}.model_state)

	// Type `,` and `.` -> emits `、` and `。`, and reads surrounding context.
	ctx_reads_before := entry.context_read_calls
	testing.expect(t, send_ascii_string(ctrl, "kyou,."))
	testing.expect(t, controller_send_key_event(ctrl, make_key_event(engine.Key{kind = .Enter})))
	testing.expect(t, entry.context_read_calls > ctx_reads_before, "context read when use_context=true")
	testing.expect(t, strings.contains(fake_client_text(&fc), "、。"), "default punctuation emits 、。")

	// Now change ALL fields in settings.json (as konbu-ui Settings page does).
	updated := settings.Settings{
		live          = false,
		model         = .None,
		use_context   = false,
		context_range = settings.context_range_line(),
		punctuation   = .Comma_Period,
	}
	_, serr2 := settings.save_fields(settings_path, updated, settings.ALL_FIELDS, context.allocator)
	testing.expect_value(t, serr2, settings.Error.None)
	s11_bump_mtime(settings_path)

	// Deactivate and re-activate controller: all four new values must apply at activation.
	controller_deactivate(ctrl)
	controller_activate(ctrl)
	for _ in 0 ..< 40 {
		pump_main_runloop(0.01)
		w := session_table_worker(runtime_table())
		if w != nil && worker.snapshot(w).model_state == .Off {
			break
		}
	}

	testing.expect(t, !entry.sess.comp.live, "reloaded live=false")
	testing.expect(t, !runtime_table().use_context, "reloaded context=false")
	testing.expect_value(t, runtime_table().context_range, model.context_range_line())
	testing.expect_value(t, entry.sess.punctuation, engine.Punctuation.Comma_Period)
	testing.expect_value(t, worker.snapshot(session_table_worker(runtime_table())).model_state, worker.Snapshot{model_state = .Off}.model_state)

	// Verify behavior on live typing: classic mode keeps hiragana, no context is read even with context_range="line",
	// and `,` / `.` produce `，` and `．`.
	ctx_reads_after := entry.context_read_calls
	testing.expect(t, send_ascii_string(ctrl, "kyou,."))
	testing.expect_value(t, entry.context_read_calls, ctx_reads_after)
	testing.expect_value(t, entry.ctx_left, "")
	testing.expect_value(t, entry.ctx_right, "")
	testing.expect_value(t, s11_marked_text(&fc), "きょう，．")
	testing.expect(t, controller_send_key_event(ctrl, make_key_event(engine.Key{kind = .Enter})))
	testing.expect(t, strings.has_suffix(fake_client_text(&fc), "きょう，．"), "updated punctuation emits ，．")

	// Re-enable context with context_range = 80 and verify hot-reload at next activation.
	updated_ctx := updated
	updated_ctx.use_context = true
	updated_ctx.context_range = settings.Context_Range{kind = .Chars, chars = 80}
	_, serr_ctx := settings.save_fields(settings_path, updated_ctx, {.Context, .Context_Range}, context.allocator)
	testing.expect_value(t, serr_ctx, settings.Error.None)
	s11_bump_mtime(settings_path)
	controller_deactivate(ctrl)
	controller_activate(ctrl)
	testing.expect(t, runtime_table().use_context, "reloaded context=true")
	testing.expect_value(t, runtime_table().context_range, model.Context_Range{kind = .Chars, chars = 80})
	testing.expect(t, !runtime_table().settings_invalid_context_range)

	// Explicit user-written 40 in settings.json is preserved without warning.
	explicit_40 := `{"live": false, "model": "none", "context": true, "context_range": 40, "punctuation": "comma_period"}`
	testing.expect(t, os.write_entire_file(settings_path, transmute([]u8)explicit_40) == nil)
	s11_bump_mtime(settings_path)
	controller_deactivate(ctrl)
	controller_activate(ctrl)
	testing.expect_value(t, runtime_table().context_range, model.Context_Range{kind = .Chars, chars = 40})
	testing.expect(t, !runtime_table().settings_invalid_context_range, "explicit 40 is valid")

	// Invalid context_range in settings.json falls back to 80 with a menu note without overwriting the file.
	bad_json := `{"live": false, "model": "none", "context": true, "context_range": 999, "punctuation": "comma_period"}`
	testing.expect(t, os.write_entire_file(settings_path, transmute([]u8)bad_json) == nil)
	s11_bump_mtime(settings_path)
	controller_deactivate(ctrl)
	controller_activate(ctrl)
	testing.expect_value(t, runtime_table().context_range, model.default_context_range())
	testing.expect(t, runtime_table().settings_invalid_context_range, "invalid context_range note set")
	testing.expect(t, !runtime_table().settings_broken, "other valid fields still loaded")
	raw_after_bad, rb_err := os.read_entire_file_from_path(settings_path, context.allocator)
	testing.expect(t, rb_err == nil)
	testing.expect_value(t, string(raw_after_bad), bad_json)
	delete(raw_after_bad)

	// Also verify Kuten_Period (`、．`) on another activation.
	updated2 := updated
	updated2.punctuation = .Kuten_Period
	_, serr3 := settings.save_fields(settings_path, updated2, {.Punctuation}, context.allocator)
	testing.expect_value(t, serr3, settings.Error.None)
	s11_bump_mtime(settings_path)
	controller_deactivate(ctrl)
	controller_activate(ctrl)
	testing.expect_value(t, entry.sess.punctuation, engine.Punctuation.Kuten_Period)
	testing.expect(t, send_ascii_string(ctrl, ",."))
	testing.expect_value(t, s11_marked_text(&fc), "、．")
	testing.expect(t, controller_send_key_event(ctrl, make_key_event(engine.Key{kind = .Enter})))
}

// S11 Acceptance #5:
//   - Starts konbu-ui via posix_spawn from the input method menu.
//   - Passes no user/selected text on the command line.
//   - Answers key events while the child runs without blocking.
//   - Brings an already-running child to front instead of spawning another.
//   - Reaps the exiting child via DISPATCH_SOURCE_TYPE_PROC (NOTE_EXIT) + waitpid(WNOHANG)
//     leaving zero zombies behind.
@(test)
test_s11_ui_launcher_spawns_no_text_answers_keys_and_reaps_without_zombie :: proc(t: ^testing.T) {
	md := build_test_mock_dict()
	defer test_mock_dict_destroy(&md)

	eng, eerr := engine.init(md.view)
	testing.expect_value(t, eerr, runtime.Allocator_Error.None)
	defer engine.destroy(&eng)

	testing.expect(t, runtime_init(&eng, live_default = true, dict_error = false, use_system_secure_input = false, panel_unattended = true))
	defer runtime_destroy()

	tmp, terr := os.make_directory_temp("", "konbu-s11-launch-*", context.allocator)
	testing.expect_value(t, terr, os.ERROR_NONE)
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	argv_file, _ := filepath.join({tmp, "argv.txt"}, context.allocator)
	defer delete(argv_file)
	gate_file, _ := filepath.join({tmp, "release.flag"}, context.allocator)
	defer delete(gate_file)
	script_file, _ := filepath.join({tmp, "fake_ui.sh"}, context.allocator)
	defer delete(script_file)

	// Executable helper mimicking konbu-ui: writes its exact argv, then waits for gate_file before exiting.
	script_body := fmt.aprintf(
		"#!/bin/sh\nprintf '%%s\\n' \"$@\" > '%s'\ni=0\nwhile [ ! -f '%s' ] && [ $i -lt 500 ]; do\n  sleep 0.01\n  i=$((i + 1))\ndone\nexit 0\n",
		argv_file, gate_file,
	)
	defer delete(script_body)
	testing.expect_value(t, os.write_entire_file_from_string(script_file, script_body), os.ERROR_NONE)
	script_c, _ := strings.clone_to_cstring(script_file, context.allocator)
	defer delete(script_c)
	testing.expect_value(t, posix.chmod(script_c, {.IRUSR, .IWUSR, .IXUSR}), posix.result.OK)

	g_s11_activate_calls = 0
	g_s11_activated_pid = 0
	testing.expect(t, session_table_configure_ui_launcher(runtime_table(), UI_Launcher_Config{
		exe_path          = script_file,
		manifest_path     = "models/models.json",
		activate_existing = s11_fake_activate_pid,
	}))

	// Fake client holds sensitive selected text that must NEVER appear on konbu-ui's command line.
	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "秘密の選択テキスト", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	fc.sel_start_u16 = 0
	fc.sel_len_u16 = 9
	cl := fake_client_table(&fc)

	ctrl := create_controller_for_test()
	testing.expect(t, ctrl != nil)
	defer {
		controller_will_close(ctrl)
		release_controller(ctrl)
	}
	id := controller_session_id(ctrl)
	testing.expect(t, session_set_client_override(runtime_table(), id, &cl))
	controller_activate(ctrl)

	// Menu must expose enabled "Check Text..." and "Settings..." items.
	pool := NS.AutoreleasePool.alloc()->init()
	menu_obj := controller_menu(ctrl)
	testing.expect(t, menu_obj != nil)
	check_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(Menu_Tag.Open_Check))
	settings_item := intrinsics.objc_send(rawptr, (^NS.Object)(menu_obj), "itemWithTag:", NS.Integer(Menu_Tag.Open_Settings))
	testing.expect(t, check_item != nil && intrinsics.objc_send(bool, (^NS.Object)(check_item), "isEnabled"))
	testing.expect(t, settings_item != nil && intrinsics.objc_send(bool, (^NS.Object)(settings_item), "isEnabled"))

	// Trigger "Check Text..." from menu -> posix_spawn returns immediately without blocking.
	controller_menu_action(ctrl, check_item)

	launcher := runtime_table().ui_launcher
	testing.expect(t, launcher != nil)
	child_pid := ui_launcher_child_pid(launcher)
	testing.expect(t, child_pid > 0, "child process spawned")
	testing.expect_value(t, launcher.spawn_count, u64(1))
	testing.expect_value(t, posix.kill(posix.pid_t(child_pid), posix.Signal(0)), posix.result.OK)

	// While child is still running, typing keys into the input method must work cleanly.
	fc.sel_start_u16 = 9
	fc.sel_len_u16 = 0
	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	testing.expect(t, controller_send_key_event(ctrl, make_key_event(engine.Key{kind = .Enter})))
	testing.expect(t, strings.has_suffix(fake_client_text(&fc), "今日"), "keys answered while konbu-ui child runs")

	// H1 regression: opening and hiding the candidate panel, invoking hidePalettes, and
	// deactivating/reactivating the controller while konbu-ui runs must NEVER destroy
	// st.ui_launcher, disable menu items, or disarm the NOTE_EXIT watcher.
	testing.expect(t, send_ascii_string(ctrl, "kyou"))
	testing.expect(t, controller_send_key_event(ctrl, make_key_event(engine.Key{kind = .Space})))
	testing.expect(t, runtime_table().panel_initialized, "candidate panel initialized while child runs")
	testing.expect_value(t, runtime_table().panel_owner, id)
	testing.expect(t, runtime_table().ui_launcher == launcher, "launcher survives ensure_session_panel")
	testing.expect_value(t, ui_launcher_child_pid(launcher), child_pid)

	controller_hide_palettes(ctrl)
	testing.expect(t, runtime_table().ui_launcher == launcher, "launcher survives hidePalettes")
	testing.expect_value(t, ui_launcher_child_pid(launcher), child_pid)

	testing.expect(t, controller_send_key_event(ctrl, make_key_event(engine.Key{kind = .Escape})))
	testing.expect(t, runtime_table().ui_launcher == launcher, "launcher survives Escape hide")

	controller_deactivate(ctrl)
	testing.expect(t, runtime_table().ui_launcher == launcher, "launcher survives deactivateServer:")
	testing.expect_value(t, ui_launcher_child_pid(launcher), child_pid)
	controller_activate(ctrl)

	menu_after := controller_menu(ctrl)
	testing.expect(t, menu_after != nil)
	check_item_after := intrinsics.objc_send(rawptr, (^NS.Object)(menu_after), "itemWithTag:", NS.Integer(Menu_Tag.Open_Check))
	settings_item_after := intrinsics.objc_send(rawptr, (^NS.Object)(menu_after), "itemWithTag:", NS.Integer(Menu_Tag.Open_Settings))
	testing.expect(t, check_item_after != nil && intrinsics.objc_send(bool, (^NS.Object)(check_item_after), "isEnabled"), "Check Text... remains enabled")
	testing.expect(t, settings_item_after != nil && intrinsics.objc_send(bool, (^NS.Object)(settings_item_after), "isEnabled"), "Settings... remains enabled")

	// Choosing Settings... while child is running brings existing child to front instead of spawning a second one.
	controller_menu_action(ctrl, settings_item_after)
	testing.expect_value(t, launcher.spawn_count, u64(1))
	testing.expect_value(t, launcher.activate_count, u64(1))
	testing.expect_value(t, g_s11_activate_calls, 1)
	testing.expect_value(t, g_s11_activated_pid, child_pid)
	testing.expect_value(t, ui_launcher_child_pid(launcher), child_pid)
	pool->drain()

	// Wait briefly until script wrote argv_file, then inspect command line arguments.
	argv_ok := false
	for _ in 0 ..< 100 {
		if os.exists(argv_file) {
			if raw, rerr := os.read_entire_file_from_path(argv_file, context.allocator); rerr == nil {
				txt := string(raw)
				if strings.contains(txt, "check") {
					testing.expect(t, strings.contains(txt, "--page"), "argv contains --page")
					testing.expect(t, !strings.contains(txt, "秘密"), "argv must never contain user text")
					testing.expect(t, !strings.contains(txt, "今日"), "argv must never contain typed text")
					argv_ok = true
				}
				delete(raw)
				if argv_ok {
					break
				}
			}
		}
		time.sleep(10 * time.Millisecond)
	}
	testing.expect(t, argv_ok, "child recorded its argv without user text")

	// Release child so it exits; pump main runloop so DISPATCH_SOURCE_TYPE_PROC (NOTE_EXIT) reaps via WNOHANG.
	testing.expect_value(t, os.write_entire_file_from_string(gate_file, "go\n"), os.ERROR_NONE)
	for _ in 0 ..< 100 {
		pump_main_runloop(0.01)
		if launcher.reaped_count >= 1 && ui_launcher_child_pid(launcher) == 0 {
			break
		}
	}
	testing.expect_value(t, launcher.reaped_count, u64(1))
	testing.expect_value(t, launcher.last_exit_pid, child_pid)
	testing.expect_value(t, ui_launcher_child_pid(launcher), i32(0))

	// Prove zero zombie remains: waitpid(WNOHANG) must fail with ECHILD and kill(pid, 0) with ESRCH.
	st: c.int = 0
	wr := posix.waitpid(posix.pid_t(child_pid), &st, {.NOHANG})
	testing.expect_value(t, wr, posix.pid_t(-1))
	testing.expect_value(t, posix.errno(), posix.Errno.ECHILD)
	testing.expect_value(t, posix.kill(posix.pid_t(child_pid), posix.Signal(0)), posix.result.FAIL)
	testing.expect_value(t, posix.errno(), posix.Errno.ESRCH)

	// Opening again after clean exit spawns a fresh process (`--page settings`) and reaps it cleanly.
	res2 := session_table_open_ui(runtime_table(), .Settings)
	testing.expect_value(t, res2, UI_Launch_Result.Spawned)
	testing.expect_value(t, launcher.spawn_count, u64(2))
	for _ in 0 ..< 100 {
		pump_main_runloop(0.01)
		if launcher.reaped_count >= 2 && ui_launcher_child_pid(launcher) == 0 {
			break
		}
	}
	testing.expect_value(t, launcher.reaped_count, u64(2))
}

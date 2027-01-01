#+test
#+build darwin
package konbu_ui

// セットアップ page with fake macOS operations: no test registers, enables, opens or downloads
// anything real.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

import paint "gekko:scene_paint"
import ui "gekko:ui"

import model_fetch "konbu:model/fetch"
import "konbu:settings"
import "konbu:setup"

@(private = "file")
FAKE_APP :: "/Users/alice/Library/Input Methods/Konbu.app"

// Shared with the worker of the page; every field is guarded by `mutex`.
@(private = "file")
Fake_Mac :: struct {
	mutex:         sync.Mutex,
	running:       bool,
	starts:        bool,
	open_ok:       bool,
	hold_open:     bool, // open_app waits until this is false
	in_open:       bool,
	register_ok:   bool,
	lists:         bool, // registration makes the sources appear
	parent:        setup.TIS_Source_State,
	sources:       [setup.Source_Kind]setup.TIS_Source_State,
	enable_works:  bool, // the state follows the request
	refuse:        bool,
	settings_ok:   bool,
	other_copy:    string,
	reads:         int,
	opens:         int,
	registers:     int,
	enables:       [setup.Source_Kind]int,
	settings_open: int,
}

@(private = "file")
fake_mac_ops :: proc(m: ^Fake_Mac) -> setup.Setup_Ops {
	return setup.Setup_Ops{
		user = m,
		resolve_app_for_bundle_id = proc(user: rawptr, bundle_id: string, allocator: runtime.Allocator) -> string {
			m := (^Fake_Mac)(user)
			sync.guard(&m.mutex)
			return strings.clone(m.other_copy, allocator)
		},
		is_app_running = proc(user: rawptr, bundle_path, bundle_id: string) -> bool {
			m := (^Fake_Mac)(user)
			sync.guard(&m.mutex)
			return m.running
		},
		open_app = proc(user: rawptr, bundle_path: string) -> (bool, i32) {
			m := (^Fake_Mac)(user)
			start := time.tick_now()
			sync.mutex_lock(&m.mutex)
			m.opens += 1
			m.in_open = true
			for m.hold_open && time.tick_since(start) < 5 * time.Second {
				sync.mutex_unlock(&m.mutex)
				time.sleep(time.Millisecond)
				sync.mutex_lock(&m.mutex)
			}
			defer sync.mutex_unlock(&m.mutex)
			m.in_open = false
			m.running = m.open_ok && m.starts
			return m.open_ok, 0 if m.open_ok else 1
		},
		register_bundle = proc(user: rawptr) -> (bool, i32) {
			m := (^Fake_Mac)(user)
			sync.guard(&m.mutex)
			m.registers += 1
			if m.register_ok && m.lists {
				m.parent = .Disabled
				m.sources = {.Romaji = .Disabled, .Kana = .Disabled}
			}
			return m.register_ok, 0 if m.register_ok else -50
		},
		source_state = proc(user: rawptr, id: string) -> setup.TIS_Source_State {
			m := (^Fake_Mac)(user)
			sync.guard(&m.mutex)
			m.reads += 1
			switch id {
			case setup.INPUT_MODE_JAPANESE: return m.sources[.Romaji]
			case setup.INPUT_MODE_KANA:     return m.sources[.Kana]
			}
			return m.parent
		},
		enable_source = proc(user: rawptr, id: string) -> (bool, i32) {
			m := (^Fake_Mac)(user)
			sync.guard(&m.mutex)
			if id == setup.KONBU_BUNDLE_ID {
				m.parent = .Enabled
				return true, 0
			}
			kind: setup.Source_Kind = .Romaji if id == setup.INPUT_MODE_JAPANESE else .Kana
			m.enables[kind] += 1
			if m.refuse {
				return false, -4
			}
			if m.enable_works {
				m.sources[kind] = .Enabled
			}
			return true, 0
		},
		open_input_sources_settings = proc(user: rawptr) -> bool {
			m := (^Fake_Mac)(user)
			sync.guard(&m.mutex)
			m.settings_open += 1
			return m.settings_ok
		},
	}
}

@(private = "file")
open_page :: proc(t: ^testing.T, app: ^App, m: ^Fake_Mac, bundle := FAKE_APP, manifest := "models/models.json", base_url := "") {
	ok := app_init(app, App_Config{
		initial_page           = .Settings,
		manifest_path          = manifest,
		base_url               = base_url,
		unattended             = true,
		has_user_dict_override = true,
		has_setup_ops          = true,
		setup_ops              = fake_mac_ops(m),
		setup_identity         = {bundle, setup.KONBU_BUNDLE_ID},
	})
	testing.expect(t, ok, "app_init")
	app.height = 1400 // everything visible
	_ = app_rebuild_scene(app)
	testing.expect_value(t, m.reads, 0) // nothing happens before the page is opened
	testing.expect(t, app_click_control(app, ID_TAB_SETUP), "setup tab")
	testing.expect(t, app_has_label_containing(app, TEXT_SETUP_READING), "drawn before the state is known")
	settle(t, app)
}

@(private = "file")
settle :: proc(t: ^testing.T, app: ^App) {
	start := time.tick_now()
	for app.setup.runner.worker != nil && time.tick_since(start) < 5 * time.Second {
		if !app_poll_setup(app) {
			time.sleep(time.Millisecond)
		}
	}
	testing.expect(t, app.setup.runner.worker == nil, "the worker ended")
}

@(private = "file")
press :: proc(t: ^testing.T, app: ^App, id: ui.ID) {
	testing.expectf(t, app_click_control(app, id), "no button %v", id)
	settle(t, app)
}

@(private = "file")
has_button :: proc(app: ^App, id: ui.ID) -> bool {
	_, ok := app_control_rect(app, id)
	return ok
}

@(private = "file")
expect_text :: proc(t: ^testing.T, app: ^App, text: string, loc := #caller_location) {
	testing.expectf(t, app_has_label_containing(app, text), "missing text %q", text, loc = loc)
}

@(private = "file")
Home :: struct {
	dir:   string,
	guard: Env_Guard,
}

@(private = "file")
home_make :: proc(t: ^testing.T, settings_json := "") -> Home {
	dir, err := os.make_directory_temp("", "konbu-setup-page-*", context.allocator)
	testing.expect(t, err == nil, "temp dir")
	if len(settings_json) > 0 {
		path, _ := filepath.join({dir, "settings.json"}, context.allocator)
		defer delete(path)
		testing.expect(t, os.write_entire_file(path, transmute([]u8)settings_json) == nil)
	}
	return {dir, set_temp_konbu_home(dir)}
}

@(private = "file")
home_remove :: proc(h: ^Home) {
	restore_konbu_home(&h.guard)
	_ = os.remove_all(h.dir)
	delete(h.dir)
}

@(test)
test_setup_page_shows_every_state_with_its_buttons :: proc(t: ^testing.T) {
	home := home_make(t, `{"model": "none"}`)
	defer home_remove(&home)
	State_Case :: struct {
		state: setup.TIS_Source_State,
		text:  string,
		add:   bool,
	}
	cases := [?]State_Case{
		{.Not_Listed, TEXT_SETUP_SOURCE_NOT_LISTED, true},
		{.Disabled, TEXT_SETUP_SOURCE_DISABLED, true},
		{.Enabled, TEXT_SETUP_SOURCE_ENABLED, false},
		{.Unknown, TEXT_SETUP_UNKNOWN, true},
	}
	for c in cases {
		for running in ([2]bool{false, true}) {
			// Kana is enabled in each case, so each line must show its own state.
			m := Fake_Mac{running = running, sources = {.Romaji = c.state, .Kana = .Enabled}}
			app: App
			open_page(t, &app, &m)
			defer app_destroy(&app)
			expect_text(t, &app, c.text)
			testing.expect_value(t, app_has_label_containing(&app, TEXT_SETUP_SOURCE_UNKNOWN_NEXT), c.state == .Unknown)
			testing.expect_value(t, has_button(&app, ID_SETUP_ADD_ROMAJI), c.add)
			testing.expect(t, !has_button(&app, ID_SETUP_ADD_KANA), "nothing left to do for kana")
			testing.expect_value(t, has_button(&app, ID_SETUP_START_APP), !running)
			expect_text(t, &app, TEXT_SETUP_APP_RUNNING if running else TEXT_SETUP_APP_STOPPED)
			testing.expect_value(t, app_has_label_containing(&app, "「開く」を選んで"), !running)
			testing.expect(t, has_button(&app, ID_SETUP_OPEN_SETTINGS), "always available")
			// Model なし is complete.
			expect_text(t, &app, TEXT_SETUP_MODEL_NONE_STATE)
			testing.expect(t, !has_button(&app, ID_MODEL_ACTION_BASE), "no download without a model")
			// Opening the page reads and changes nothing.
			testing.expect_value(t, m.opens + m.registers + m.enables[.Romaji] + m.enables[.Kana] + m.settings_open, 0)
		}
	}
}

@(test)
test_setup_page_start_button :: proc(t: ^testing.T) {
	home := home_make(t)
	defer home_remove(&home)
	{
		m := Fake_Mac{open_ok = true, starts = true}
		app: App
		open_page(t, &app, &m)
		defer app_destroy(&app)
		press(t, &app, ID_SETUP_START_APP)
		testing.expect_value(t, m.opens, 1)
		expect_text(t, &app, TEXT_SETUP_APP_RUNNING)
		testing.expect(t, !has_button(&app, ID_SETUP_START_APP))
		testing.expect_value(t, m.registers, 0)
	}
	{
		// `open` fails; then it works but the question of macOS waits; then it was answered.
		m := Fake_Mac{}
		app: App
		open_page(t, &app, &m)
		defer app_destroy(&app)
		press(t, &app, ID_SETUP_START_APP)
		expect_text(t, &app, "起動できませんでした（コード 1）")
		testing.expect(t, app.setup.message_error[.App] && has_button(&app, ID_SETUP_START_APP))
		m.open_ok = true
		press(t, &app, ID_SETUP_START_APP)
		expect_text(t, &app, "起動を確認できませんでした")
		m.running = true
		app_handle_focus(&app, true)
		settle(t, &app)
		expect_text(t, &app, TEXT_SETUP_APP_RUNNING)
		testing.expect(t, len(app.setup.message[.App]) == 0, "the message goes with the problem")
	}
}

@(test)
test_setup_page_add_buttons :: proc(t: ^testing.T) {
	home := home_make(t)
	defer home_remove(&home)
	{
		// Not registered: one button registers and enables its own source only.
		m := Fake_Mac{running = true, register_ok = true, lists = true, enable_works = true}
		app: App
		open_page(t, &app, &m)
		defer app_destroy(&app)
		press(t, &app, ID_SETUP_ADD_KANA)
		testing.expect_value(t, m.registers, 1)
		testing.expect_value(t, m.enables, [setup.Source_Kind]int{.Romaji = 0, .Kana = 1})
		expect_text(t, &app, TEXT_SETUP_SOURCE_ENABLED)
		expect_text(t, &app, TEXT_SETUP_SOURCE_DISABLED) // romaji: registered now, still off
		testing.expect(t, !has_button(&app, ID_SETUP_ADD_KANA))
		// The second needs no registration.
		press(t, &app, ID_SETUP_ADD_ROMAJI)
		testing.expect_value(t, m.registers, 1)
		testing.expect(t, !has_button(&app, ID_SETUP_ADD_ROMAJI))
		// "Enabled" is what macOS reports; the page explains what to do if the menu lacks it.
		expect_text(t, &app, "入力メニューに出ないことがあります")
	}
	Failure :: struct {
		mac:  Fake_Mac,
		text: string,
		err:  bool,
	}
	both_off := [setup.Source_Kind]setup.TIS_Source_State{.Romaji = .Disabled, .Kana = .Disabled}
	failures := [?]Failure{
		{{parent = .Enabled, sources = both_off, refuse = true}, "有効にすることを拒否しました（コード -4）", true},
		{{}, "登録できませんでした（コード -50）", true},
		{{register_ok = true}, "一覧にまだ出ていません", true},
		{{parent = .Enabled, sources = both_off}, "まだ有効になっていません", false}, // accepted, no effect
	}
	for &f in failures {
		app: App
		open_page(t, &app, &f.mac)
		defer app_destroy(&app)
		press(t, &app, ID_SETUP_ADD_ROMAJI)
		testing.expectf(t, strings.contains(app.setup.message[.Romaji], f.text), "got %q", app.setup.message[.Romaji])
		testing.expect_value(t, app.setup.message_error[.Romaji], f.err)
		testing.expect(t, has_button(&app, ID_SETUP_ADD_ROMAJI), "can be tried again")
		testing.expect_value(t, len(app.setup.message[.Kana]), 0)
		testing.expect_value(t, f.mac.enables[.Kana], 0)
	}
}

@(test)
test_setup_page_settings_button_missing_bundle_and_other_copy :: proc(t: ^testing.T) {
	home := home_make(t)
	defer home_remove(&home)
	m := Fake_Mac{running = true, other_copy = "/tmp/other/Konbu.app"}
	app: App
	open_page(t, &app, &m)
	defer app_destroy(&app)
	expect_text(t, &app, "別の場所にも Konbu.app があり")
	press(t, &app, ID_SETUP_OPEN_SETTINGS)
	testing.expect_value(t, m.settings_open, 1)
	expect_text(t, &app, "システム設定を開けませんでした")
	m.settings_ok = true
	press(t, &app, ID_SETUP_OPEN_SETTINGS)
	testing.expect_value(t, len(app.setup.message[.System_Settings]), 0)

	outside: App
	m2 := Fake_Mac{}
	open_page(t, &outside, &m2, bundle = "")
	defer app_destroy(&outside)
	expect_text(t, &outside, "Konbu.app の中から開かれていません")
	for id in ([?]ui.ID{ID_SETUP_START_APP, ID_SETUP_ADD_ROMAJI, ID_SETUP_ADD_KANA}) {
		testing.expect(t, !has_button(&outside, id), "nothing can be started or registered")
	}
}

@(test)
test_setup_page_stays_responsive_and_reads_again :: proc(t: ^testing.T) {
	home := home_make(t)
	defer home_remove(&home)
	m := Fake_Mac{open_ok = true, starts = true, hold_open = true}
	app: App
	open_page(t, &app, &m)
	defer app_destroy(&app)

	t0 := time.tick_now()
	testing.expect(t, app_click_control(&app, ID_SETUP_START_APP))
	testing.expect(t, time.tick_since(t0) < time.Second, "a press does not wait for `open`")
	testing.expect(t, app_rebuild_scene(&app), "draws while macOS waits for an answer")
	busy, adds := 0, 0
	for l in app.labels {
		busy += int(l.text == TEXT_BTN_BUSY)
		adds += int(l.text == TEXT_SETUP_ADD_BTN)
	}
	testing.expect_value(t, busy, 1) // only the pressed button; the others keep their names
	testing.expect_value(t, adds, 2)
	expect_text(t, &app, TEXT_SETUP_OPEN_BTN)
	for id in ([?]ui.ID{ID_SETUP_START_APP, ID_SETUP_ADD_ROMAJI, ID_SETUP_ADD_KANA, ID_SETUP_OPEN_SETTINGS}) {
		testing.expect(t, !has_button(&app, id), "off while an action runs")
	}
	// Another tab works meanwhile, and coming back queues one read.
	testing.expect(t, app_click_control(&app, ID_TAB_KEYS) && app.page == .Keys)
	testing.expect(t, app_click_control(&app, ID_TAB_SETUP))
	app_handle_focus(&app, true)
	testing.expect_value(t, app.setup.runner.pending, Setup_Action.Read)
	sync.mutex_lock(&m.mutex)
	m.hold_open = false
	sync.mutex_unlock(&m.mutex)
	settle(t, &app)
	testing.expect_value(t, m.opens, 1)
	expect_text(t, &app, TEXT_SETUP_APP_RUNNING)

	// Changed outside: read when the window comes to the front, only on this page.
	m.sources[.Romaji] = .Enabled
	before := m.reads
	app_handle_focus(&app, false)
	settle(t, &app)
	testing.expect_value(t, m.reads, before)
	app_handle_focus(&app, true)
	settle(t, &app)
	expect_text(t, &app, TEXT_SETUP_SOURCE_ENABLED)
	_ = app_click_control(&app, ID_TAB_KEYS)
	before = m.reads
	app_handle_focus(&app, true)
	settle(t, &app)
	testing.expect_value(t, m.reads, before)
}

@(test)
test_setup_page_press_during_a_read_follows_it :: proc(t: ^testing.T) {
	home := home_make(t)
	defer home_remove(&home)
	m := Fake_Mac{open_ok = true, starts = true}
	app: App
	open_page(t, &app, &m)
	defer app_destroy(&app)
	app_handle_focus(&app, true) // a read is under way, its result not yet taken
	testing.expect_value(t, app.setup.runner.running, Setup_Action.Read)
	press(t, &app, ID_SETUP_START_APP)
	testing.expect_value(t, m.opens, 1)
	expect_text(t, &app, TEXT_SETUP_APP_RUNNING)
}

// The default model with the tiny files of the download tests, under the name the page needs.
@(private = "file")
rename_manifest :: proc(t: ^testing.T, path: string) {
	raw, err := os.read_entire_file_from_path(path, context.allocator)
	testing.expect(t, err == nil)
	defer delete(raw)
	out, _ := strings.replace_all(string(raw), `"name":"tiny-gpt2"`, `"name":"genmai-90M"`, context.allocator)
	defer delete(out)
	testing.expect(t, os.write_entire_file(path, transmute([]u8)out) == nil)
}

@(private = "file")
settle_download :: proc(app: ^App) {
	start := time.tick_now()
	for app.dl_snap.active && time.tick_since(start) < 10 * time.Second {
		if !app_poll_download(app) {
			time.sleep(time.Millisecond)
		}
	}
}

@(test)
test_setup_page_downloads_with_the_model_page_code :: proc(t: ^testing.T) {
	fx := setup_tiny_fixture(t)
	defer teardown_tiny_fixture(&fx)
	guard := set_temp_konbu_home(fx.konbu_home)
	defer restore_konbu_home(&guard)
	rename_manifest(t, fx.manifest_ok)
	rename_manifest(t, fx.manifest_bad)

	{
		m := Fake_Mac{running = true}
		app: App
		open_page(t, &app, &m, manifest = fx.manifest_bad, base_url = fx.base_url)
		defer app_destroy(&app)
		expect_text(t, &app, TEXT_BADGE_MISSING)
		testing.expect(t, app_click_control(&app, ID_MODEL_ACTION_BASE), "download button")
		settle_download(&app)
		testing.expect_value(t, app.dl_snap.stage, model_fetch.Stage.Failed)
		expect_text(t, &app, "SHA-256 が一致しません")
		testing.expect(t, has_button(&app, ID_MODEL_ACTION_BASE), "can be tried again")
		expect_text(t, &app, "インターネット接続と空き容量を確認して") // the next step
		// The model is there and only downloading it again failed: complete, so no error here.
		app.models[0].installed, app.models[0].install_state = true, .Installed
		testing.expect(t, app_rebuild_scene(&app))
		testing.expect(t, !app_has_label_containing(&app, "SHA-256") && !app_has_label_containing(&app, "空き容量"))
	}
	testing.expect_value(t, setup_download_next_step_ja("download failed for a.json: curl exit 6"), TEXT_SETUP_DL_RETRY)
	testing.expect_value(t, setup_download_next_step_ja("another download is already in progress"), TEXT_SETUP_DL_WAIT)
	testing.expect_value(t, setup_download_next_step_ja("failed to start download thread"), TEXT_SETUP_NO_THREAD)
	testing.expect_value(t, setup_download_next_step_ja(`model "x" not found in models.json`), TEXT_SETUP_DL_REINSTALL)
	m := Fake_Mac{running = true}
	app: App
	open_page(t, &app, &m, manifest = fx.manifest_ok, base_url = fx.base_url)
	defer app_destroy(&app)
	testing.expect(t, app_click_control(&app, ID_MODEL_ACTION_BASE), "download button")
	settle_download(&app)
	testing.expect_value(t, app.dl_snap.stage, model_fetch.Stage.Done)
	expect_text(t, &app, TEXT_BADGE_INSTALLED)
	testing.expect(t, !has_button(&app, ID_MODEL_ACTION_BASE), "installed: nothing left to do")
}

@(test)
test_setup_page_model_states :: proc(t: ^testing.T) {
	home := home_make(t)
	defer home_remove(&home)
	m := Fake_Mac{running = true}
	app: App
	open_page(t, &app, &m)
	defer app_destroy(&app)
	expect_text(t, &app, "モデル: genmai-90M")
	testing.expect(t, has_button(&app, ID_MODEL_ACTION_BASE))

	// A download that already runs, here or in another process: progress and Cancel, no second one.
	app.dl_snap = {active = true, external = true, model_index = 0, stage = .Downloading, fraction = 0.43}
	testing.expect(t, app_rebuild_scene(&app))
	expect_text(t, &app, "43%")
	testing.expect(t, !has_button(&app, ID_MODEL_ACTION_BASE), "no second download")
	testing.expect(t, has_button(&app, ID_MODEL_CANCEL_BASE))

	// Another model is being downloaded.
	app.dl_snap.model_index = 1
	testing.expect(t, app_rebuild_scene(&app))
	expect_text(t, &app, TEXT_SETUP_MODEL_OTHER)
	testing.expect(t, !has_button(&app, ID_MODEL_ACTION_BASE) && !has_button(&app, ID_MODEL_CANCEL_BASE + 1))
	app.dl_snap = {}

	// Damaged files, then a choice without an entry in the model list.
	app.models[0].install_state = .Invalid
	testing.expect(t, app_rebuild_scene(&app))
	expect_text(t, &app, TEXT_BADGE_INVALID)
	testing.expect(t, has_button(&app, ID_MODEL_ACTION_BASE))
	count := app.model_count
	app.model_count = 0
	testing.expect(t, app_rebuild_scene(&app))
	expect_text(t, &app, "モデル一覧にありません")
	app.model_count = count

	// The choice of the 設定 tab is used.
	app.cfg.model = settings.Model_Choice.Genmai_310M
	testing.expect(t, app_rebuild_scene(&app))
	expect_text(t, &app, "モデル: genmai-310M")
	testing.expect(t, has_button(&app, ID_MODEL_ACTION_BASE + 1))
}

@(test)
test_setup_page_closing_does_not_wait_for_open :: proc(t: ^testing.T) {
	home := home_make(t)
	defer home_remove(&home)
	m := Fake_Mac{open_ok = true, hold_open = true}
	app: App
	open_page(t, &app, &m)
	_ = app_click_control(&app, ID_SETUP_START_APP)
	for { // the worker is inside `open`
		sync.mutex_lock(&m.mutex)
		inside := m.in_open
		sync.mutex_unlock(&m.mutex)
		if inside { break }
		time.sleep(time.Millisecond)
	}
	// The abandoned worker keeps these; in the app the process ends right after.
	shared, worker, allocator := app.setup.runner.shared, app.setup.runner.worker, app.allocator
	t0 := time.tick_now()
	app_destroy(&app)
	testing.expect(t, time.tick_since(t0) < 3 * time.Second, "closing does not wait for the answer")

	sync.mutex_lock(&m.mutex)
	m.hold_open = false
	sync.mutex_unlock(&m.mutex)
	thread.destroy(worker)
	free(shared, allocator)
}

@(test)
test_setup_page_fits_small_windows :: proc(t: ^testing.T) {
	home := home_make(t)
	defer home_remove(&home)
	m := Fake_Mac{parent = .Enabled, sources = {.Romaji = .Disabled, .Kana = .Not_Listed}, other_copy = "/tmp/other/place/Konbu.app"}
	app: App
	open_page(t, &app, &m)
	defer app_destroy(&app)
	press(t, &app, ID_SETUP_START_APP)
	press(t, &app, ID_SETUP_ADD_KANA)
	for w in ([?]f64{MIN_WIDTH, 400, 459, 460, 500, 543, 544, 600, 693, DEFAULT_WIDTH}) {
		app.width = w
		app.height = 480
		app.scroll_y[.Setup] = 0
		app.dl_snap = {active = true, model_index = 1, stage = .Checking}
		testing.expect(t, app_rebuild_scene(&app))
		for label in ([?]string{TEXT_TAB_SETTINGS, TEXT_TAB_KEYS, TEXT_TAB_MODELS, TEXT_TAB_CHECK, TEXT_TAB_SETUP}) {
			testing.expectf(t, app_has_label_containing(&app, label), "tab %s cut at %v", label, w)
		}
		for y := 0.0; ; y += 200 {
			app_set_scroll(&app, y)
			verify_scene_no_overlap_and_no_unellipsized_cut(t, &app, w, fmt.tprintf("Setup %v at %v", w, y))
			for l in app.labels {
				testing.expectf(t, !strings.has_suffix(l.text, "…") || l.text == TEXT_TOP_DOWNLOADING, "cut text %q at %v", l.text, w)
			}
			if y >= app_max_scroll(&app) { break }
		}
	}
}

@(test)
test_one_settings_window :: proc(t: ^testing.T) {
	home := home_make(t)
	defer home_remove(&home)
	first, r1, _ := window_lock_take(home.dir)
	testing.expect_value(t, r1, Window_Lock_Result.Mine)
	_, r2, pid := window_lock_take(home.dir)
	testing.expect_value(t, r2, Window_Lock_Result.Taken)
	testing.expect_value(t, pid, i32(os.get_pid()))
	window_lock_release(&first)
	again, r3, _ := window_lock_take(home.dir)
	testing.expect_value(t, r3, Window_Lock_Result.Mine)
	window_lock_release(&again)
	_, r4, _ := window_lock_take("/dev/null/no")
	testing.expect_value(t, r4, Window_Lock_Result.Unavailable)
}

// Draws the page offscreen. With KONBU_UI_PICTURES=DIR it also writes the pictures as PPM.
@(test)
test_setup_page_picture :: proc(t: ^testing.T) {
	home := home_make(t)
	defer home_remove(&home)
	m := Fake_Mac{parent = .Enabled, sources = {.Romaji = .Enabled, .Kana = .Disabled}}
	app: App
	open_page(t, &app, &m)
	defer app_destroy(&app)
	painter: paint.Painter
	testing.expect_value(t, paint.init(&painter, {max_quads = MAX_SCENE_QUADS, max_labels = MAX_SCENE_LABELS}), paint.Error.None)
	defer paint.destroy(&painter)

	Shot :: struct {
		name: string,
		w, h: f64,
	}
	for shot in ([?]Shot{{"setup-page", DEFAULT_WIDTH, 700}, {"setup-page-narrow", MIN_WIDTH, 960}}) {
		app.width, app.height, app.scale = shot.w, shot.h, 2
		testing.expect(t, app_rebuild_scene(&app))
		px, err := paint.capture(&painter, paint.Scene{
			scene = &app.scene, generation = app.generation, width = app.width, height = app.height,
			scale = 2, clear = {0.96, 0.96, 0.97, 1.0}, labels = app.labels[:],
		})
		testing.expect_value(t, err, paint.Error.None)
		defer paint.release(&px)
		testing.expect_value(t, px.width, int(shot.w * 2))

		dir, has := os.lookup_env("KONBU_UI_PICTURES", context.allocator)
		defer delete(dir)
		if !has { continue }
		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		fmt.sbprintf(&b, "P6\n%d %d\n255\n", px.width, px.height)
		for y in 0 ..< px.height {
			for x in 0 ..< px.width {
				p := px.data[y * px.stride + x * 4:]
				strings.write_bytes(&b, {p[2], p[1], p[0]})
			}
		}
		path := fmt.aprintf("%s/%s.ppm", dir, shot.name)
		defer delete(path)
		testing.expect(t, os.write_entire_file(path, b.buf[:]) == nil)
	}
}

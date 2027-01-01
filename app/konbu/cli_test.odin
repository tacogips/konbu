#+test
#+build darwin
package konbu_app

import "base:runtime"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"
import "core:testing"
import "konbu:imk"
import "konbu:settings"
import "konbu:setup"

@(test)
test_cli_argument_table :: proc(t: ^testing.T) {
	launchd_env  := CLI_Env{is_tty = false, parent_is_launchd = true}
	terminal_env := CLI_Env{is_tty = true, parent_is_launchd = false}
	pipe_env     := CLI_Env{is_tty = false, parent_is_launchd = false}

	Case :: struct {
		name:       string,
		args:       []string,
		env:        CLI_Env,
		want_mode:  CLI_Mode,
		want_setup: Setup_Options,
	}

	cases := [?]Case{
		{"launchd_no_args", {}, launchd_env, .Run_IMK_Server, {}},
		{"launchd_psn_arg", {"-psn_0_12345"}, launchd_env, .Run_IMK_Server, {}},
		{"terminal_no_args_refused", {}, terminal_env, .Refuse_Terminal, {}},
		{"pipe_non_launchd_refused", {}, pipe_env, .Refuse_Terminal, {}},
		{"help_long", {"--help"}, terminal_env, .Help, {}},
		{"help_short", {"-h"}, terminal_env, .Help, {}},
		{"version_long", {"--version"}, terminal_env, .Version, {}},
		{"version_short", {"-V"}, terminal_env, .Version, {}},
		{"register", {"--register"}, terminal_env, .Register, {}},
		{"register_extra_rejected", {"--register", "--extra"}, terminal_env, .Unknown_Arg, {}},
		{"server_check", {"--server-check"}, pipe_env, .Server_Check, {}},
		{"setup_default", {"setup"}, terminal_env, .Setup, {enable_romaji = true, enable_kana = true, download_model = true}},
		{"setup_romaji_only", {"setup", "--romaji"}, terminal_env, .Setup, {enable_romaji = true, enable_kana = false, download_model = true}},
		{"setup_kana_only", {"setup", "--kana"}, terminal_env, .Setup, {enable_romaji = false, enable_kana = true, download_model = true}},
		{"setup_both_no_model", {"setup", "--romaji", "--kana", "--no-model"}, terminal_env, .Setup, {enable_romaji = true, enable_kana = true, download_model = false}},
		{"setup_kana_no_model", {"setup", "--kana", "--no-model"}, terminal_env, .Setup, {enable_romaji = false, enable_kana = true, download_model = false}},
		{"setup_help", {"setup", "--help"}, terminal_env, .Help, {}},
		{"setup_unknown_flag", {"setup", "--bogus"}, terminal_env, .Unknown_Arg, {}},
		{"settings", {"settings"}, terminal_env, .Settings, {}},
		{"settings_no_terminal", {"settings"}, pipe_env, .Settings, {}},
		{"settings_setup", {"settings", "--setup"}, terminal_env, .Settings, {}},
		{"settings_help", {"settings", "--help"}, terminal_env, .Help, {}},
		{"settings_setup_help", {"settings", "--setup", "-h"}, terminal_env, .Help, {}},
		{"settings_unknown_flag", {"settings", "--kana"}, terminal_env, .Unknown_Arg, {}},
		{"settings_unknown_word", {"settings", "setup"}, terminal_env, .Unknown_Arg, {}},
		{"dict_add", {"dict", "add", "よろ", "よろしく"}, terminal_env, .Dict_Add, {}},
		{"dict_add_dash_word", {"dict", "add", "->", "→"}, pipe_env, .Dict_Add, {}},
		{"dict_help", {"dict", "--help"}, terminal_env, .Help, {}},
		{"dict_alone", {"dict"}, terminal_env, .Unknown_Arg, {}},
		{"dict_unknown", {"dict", "remove", "a"}, terminal_env, .Unknown_Arg, {}},
		{"dict_add_no_word", {"dict", "add", "よろ"}, terminal_env, .Unknown_Arg, {}},
		{"dict_add_too_many", {"dict", "add", "a", "b", "c"}, terminal_env, .Unknown_Arg, {}},
		{"unknown_top_level", {"--bogus"}, terminal_env, .Unknown_Arg, {}},
		{"unknown_word", {"hello"}, launchd_env, .Unknown_Arg, {}},
		{"self_test", {"--self-test"}, pipe_env, .Self_Test, {}},
		{"self_test_eval_app", {"--self-test", "--eval-app", "--dict", "d", "--out", "o"}, pipe_env, .Self_Test, {}},
		{"self_test_missing_val", {"--self-test", "--dict"}, pipe_env, .Unknown_Arg, {}},
		{"self_test_unknown_flag", {"--self-test", "--bogus"}, pipe_env, .Unknown_Arg, {}},
		{"eval_without_self_test_rejected", {"--bench"}, pipe_env, .Unknown_Arg, {}},
	}

	for c in cases {
		got := parse_cli(c.args, c.env)
		testing.expectf(t, got.mode == c.want_mode, "%s: got mode %v, want %v", c.name, got.mode, c.want_mode)
		if c.want_mode == .Setup {
			testing.expectf(t, got.setup == c.want_setup, "%s: got setup %v, want %v", c.name, got.setup, c.want_setup)
		}
	}
}

@(test)
test_cli_settings_page :: proc(t: ^testing.T) {
	env := CLI_Env{is_tty = true}
	testing.expect(t, !parse_cli({"settings"}, env).show_setup)
	testing.expect(t, parse_cli({"settings", "--setup"}, env).show_setup)
	testing.expect_value(t, parse_cli({"settings", "--kana"}, env).unknown_arg, "--kana")
	testing.expect(t, strings.contains(KONBU_HELP_TEXT, "settings [--setup]"))

	// Without the flag: the setup page only if something is missing. Nothing is changed.
	identity := setup.Setup_Identity{"/Users/alice/Library/Input Methods/Konbu.app", setup.KONBU_BUNDLE_ID}
	Case :: struct {
		name:       string,
		show_setup: bool,
		running:    bool,
		romaji:     setup.TIS_Source_State,
		installed:  bool,
		no_model:   bool,
		want:       string,
	}
	cases := [?]Case{
		{"complete with one source", false, true, .Enabled, true, false, "settings"},
		{"complete without a model", false, true, .Enabled, false, true, "settings"},
		{"asked for", true, true, .Enabled, true, false, "setup"},
		{"not running", false, false, .Enabled, true, false, "setup"},
		{"no source", false, true, .Disabled, true, false, "setup"},
		{"model missing", false, true, .Enabled, false, false, "setup"},
	}
	for c in cases {
		fake := Fake_Setup_Env{app_running = c.running, romaji_state = c.romaji, installed = c.installed}
		defer destroy_fake_setup(&fake)
		cfg := settings.defaults()
		if c.no_model {
			cfg.model = .None
		}
		got := settings_start_page(c.show_setup, make_fake_setup_ops(&fake), identity, cfg, "/fake/models")
		testing.expectf(t, got == c.want, "%s: got %s, want %s", c.name, got, c.want)
		testing.expect_value(t, fake.open_calls + fake.register_calls + len(fake.ops_log) + fake.fetch_calls + fake.open_settings_calls, 0)
	}
}

@(test)
test_bundle_root_and_symlink_resolution :: proc(t: ^testing.T) {
	// Pure bundle_root_from_exe_path table.
	Case :: struct {
		path: string,
		want: string,
		ok:   bool,
	}
	cases := [?]Case{
		{"/Users/alice/Library/Input Methods/Konbu.app/Contents/MacOS/konbu", "/Users/alice/Library/Input Methods/Konbu.app", true},
		{"/tmp/Konbu.app/Contents/MacOS/konbu", "/tmp/Konbu.app", true},
		{"/opt/homebrew/bin/konbu", "", false},
		{"/tmp/notbundle/Contents/MacOS/konbu", "", false},
		{"konbu", "", false},
	}
	for c in cases {
		got, ok := setup.bundle_root_from_exe_path(c.path)
		testing.expect_value(t, ok, c.ok)
		testing.expect_value(t, got, c.want)
	}

	// Real temp bundle layout + symlinked path resolution.
	tmp_dir, terr := os.make_directory_temp("", "konbu-bundle-sym-*", context.allocator)
	testing.expect(t, terr == nil)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	macos_dir, _ := filepath.join({tmp_dir, "Konbu.app", "Contents", "MacOS"}, context.allocator)
	res_dir, _ := filepath.join({tmp_dir, "Konbu.app", "Contents", "Resources"}, context.allocator)
	dict_file, _ := filepath.join({res_dir, "konbu.dict"}, context.allocator)
	model_exe, _ := filepath.join({macos_dir, "konbu-model"}, context.allocator)
	defer { delete(macos_dir); delete(res_dir); delete(dict_file); delete(model_exe) }
	testing.expect(t, os.make_directory_all(macos_dir) == nil)
	testing.expect(t, os.make_directory_all(res_dir) == nil)
	testing.expect(t, os.write_entire_file(dict_file, transmute([]u8)string("dict")) == nil)
	testing.expect(t, os.write_entire_file(model_exe, transmute([]u8)string("bin")) == nil)

	got_dict, own_d := setup.resolve_bundle_file_from_exe_dir(macos_dir, {"..", "Resources", "konbu.dict"}, "fallback", context.allocator)
	defer if own_d { delete(got_dict) }
	testing.expect(t, own_d)
	testing.expect_value(t, got_dict, dict_file)

	got_model, own_m := setup.resolve_bundle_file_from_exe_dir(macos_dir, {"konbu-model"}, "", context.allocator)
	defer if own_m { delete(got_model) }
	testing.expect(t, own_m)
	testing.expect_value(t, got_model, model_exe)
}

@(test)
test_source_setup_decision_table :: proc(t: ^testing.T) {
	Dec_Case :: struct {
		state: setup.TIS_Source_State,
		want:  setup.Source_Setup_Action,
	}
	dec_cases := [?]Dec_Case{
		{.Not_Listed, .Fail_Not_Listed},
		{.Disabled, .Request_Enable},
		{.Enabled, .Already_Listed_Enabled},
	}
	for c in dec_cases {
		testing.expect_value(t, setup.decide_source_setup(c.state), c.want)
	}

	Shadow_Case :: struct {
		own:      string,
		resolved: string,
		want:     setup.Bundle_Shadow_Status,
	}
	shadow_cases := [?]Shadow_Case{
		{"/Users/alice/Library/Input Methods/Konbu.app", "/Users/alice/Library/Input Methods/Konbu.app", .Match},
		{"/Users/alice/Library/Input Methods/Konbu.app/", "/Users/alice/Library/Input Methods/Konbu.app", .Match},
		{"/Users/alice/Library/Input Methods/Konbu.app", "/Users/alice/gits/konbu/bin/Konbu.app", .Shadowed},
		{"/Users/alice/Library/Input Methods/Konbu.app", "", .Unresolved},
		{"", "/Users/alice/Library/Input Methods/Konbu.app", .Unresolved},
	}
	for c in shadow_cases {
		testing.expect_value(t, setup.decide_bundle_shadow(c.own, c.resolved), c.want)
	}

	Launch_Case :: struct {
		bundle_path: string,
		is_running:  bool,
		want:        setup.App_Launch_Action,
	}
	launch_cases := [?]Launch_Case{
		{"", false, .No_Bundle},
		{"", true, .No_Bundle},
		{"/Users/alice/Library/Input Methods/Konbu.app", true, .Already_Running},
		{"/Users/alice/Library/Input Methods/Konbu.app", false, .Start_With_Open},
	}
	for c in launch_cases {
		testing.expect_value(t, setup.decide_app_launch(c.bundle_path, c.is_running), c.want)
	}

	p_rel, r_rel, k_rel := setup.setup_source_ids(setup.KONBU_BUNDLE_ID)
	testing.expect_value(t, p_rel, setup.KONBU_BUNDLE_ID)
	testing.expect_value(t, r_rel, imk.INPUT_MODE_JAPANESE)
	testing.expect_value(t, k_rel, imk.INPUT_MODE_KANA)

	p_dev, r_dev, k_dev := setup.setup_source_ids(setup.KONBU_DEV_BUNDLE_ID)
	testing.expect_value(t, p_dev, setup.KONBU_DEV_BUNDLE_ID)
	testing.expect_value(t, r_dev, imk.INPUT_MODE_DEV_JAPANESE)
	testing.expect_value(t, k_dev, imk.INPUT_MODE_DEV_KANA)
}

@(private = "file")
Fake_Setup_Env :: struct {
	resolved_release_path: string,
	app_running:           bool,
	app_starts_after_open: bool,
	open_ok:               bool,
	open_err:              i32,
	open_calls:            int,
	opened_path:           string,

	register_ok:           bool,
	register_err:          i32,
	register_calls:        int,

	parent_state:          setup.TIS_Source_State,
	romaji_state:          setup.TIS_Source_State,
	kana_state:            setup.TIS_Source_State,
	enable_fail_id:        string,
	tis_err:               i32,
	ops_log:               [dynamic]string,
	open_settings_calls:   int,

	installed:             bool,
	fetch_rc:              i32,
	fetch_err:             string,
	fetch_calls:           int,
	fetched_model:         string,

	out_buf:               strings.Builder,
	err_buf:               strings.Builder,
}

@(private = "file")
destroy_fake_setup :: proc(e: ^Fake_Setup_Env) {
	for s in e.ops_log {
		delete(s)
	}
	delete(e.ops_log)
	if len(e.opened_path) > 0 {
		delete(e.opened_path)
	}
	strings.builder_destroy(&e.out_buf)
	strings.builder_destroy(&e.err_buf)
}

@(private = "file")
make_fake_setup_ops :: proc(e: ^Fake_Setup_Env) -> setup.Setup_Ops {
	return setup.Setup_Ops{
		user = rawptr(e),
		resolve_app_for_bundle_id = proc(user: rawptr, bundle_id: string, allocator: runtime.Allocator) -> string {
			_ = bundle_id
			env := (^Fake_Setup_Env)(user)
			if len(env.resolved_release_path) == 0 {
				return ""
			}
			return strings.clone(env.resolved_release_path, allocator)
		},
		is_app_running = proc(user: rawptr, bundle_path, bundle_id: string) -> bool {
			_ = bundle_path; _ = bundle_id
			env := (^Fake_Setup_Env)(user)
			return env.app_running
		},
		open_app = proc(user: rawptr, bundle_path: string) -> (bool, i32) {
			env := (^Fake_Setup_Env)(user)
			env.open_calls += 1
			if len(env.opened_path) > 0 {
				delete(env.opened_path)
			}
			env.opened_path = strings.clone(bundle_path)
			if !env.open_ok {
				return false, env.open_err
			}
			if env.app_starts_after_open {
				env.app_running = true
			}
			return true, 0
		},
		register_bundle = proc(user: rawptr) -> (bool, i32) {
			env := (^Fake_Setup_Env)(user)
			env.register_calls += 1
			return env.register_ok, env.register_err
		},
		source_state = proc(user: rawptr, source_id: string) -> setup.TIS_Source_State {
			env := (^Fake_Setup_Env)(user)
			switch source_id {
			case setup.KONBU_BUNDLE_ID, setup.KONBU_DEV_BUNDLE_ID:
				return env.parent_state
			case imk.INPUT_MODE_JAPANESE, imk.INPUT_MODE_DEV_JAPANESE:
				return env.romaji_state
			case imk.INPUT_MODE_KANA, imk.INPUT_MODE_DEV_KANA:
				return env.kana_state
			}
			return .Not_Listed
		},
		enable_source = proc(user: rawptr, source_id: string) -> (bool, i32) {
			env := (^Fake_Setup_Env)(user)
			_, _ = append(&env.ops_log, strings.concatenate({"enable:", source_id}))
			if len(env.enable_fail_id) > 0 && source_id == env.enable_fail_id {
				return false, env.tis_err
			}
			return true, 0
		},
		open_input_sources_settings = proc(user: rawptr) -> bool {
			env := (^Fake_Setup_Env)(user)
			env.open_settings_calls += 1
			return true
		},
		model_installed = proc(user: rawptr, models_dir, model_name: string) -> bool {
			_ = models_dir; _ = model_name
			env := (^Fake_Setup_Env)(user)
			return env.installed
		},
		fetch_model = proc(
			user: rawptr,
			model_name, models_dir, manifest_path: string,
			on_progress: setup.Setup_Progress_Proc,
			progress_user: rawptr,
		) -> (i32, string) {
			_ = models_dir; _ = manifest_path
			env := (^Fake_Setup_Env)(user)
			env.fetch_calls += 1
			env.fetched_model = model_name
			if on_progress != nil && env.fetch_rc == 0 {
				on_progress(progress_user, "downloading", 43)
				on_progress(progress_user, "converting", 90)
			}
			return env.fetch_rc, strings.clone(env.fetch_err) if len(env.fetch_err) > 0 else ""
		},
		write_out = proc(user: rawptr, text: string) {
			env := (^Fake_Setup_Env)(user)
			strings.write_string(&env.out_buf, text)
		},
		write_err = proc(user: rawptr, text: string) {
			env := (^Fake_Setup_Env)(user)
			strings.write_string(&env.err_buf, text)
		},
		is_tty = false,
	}
}

@(test)
test_konbu_setup_scenarios :: proc(t: ^testing.T) {
	installed_id := setup.Setup_Identity{
		bundle_path = "/Users/alice/Library/Input Methods/Konbu.app",
		bundle_id   = setup.KONBU_BUNDLE_ID,
	}

	// 1. Fresh default setup when app is NOT running:
	// names the first-start dialog, starts Konbu.app with `open`, verifies it runs,
	// registers, requests enable on parent + romaji + kana, fetches genmai-90M,
	// does NOT claim TIS alone succeeded, always guides System Settings ("−" / "＋" + restart open apps).
	{
		env := Fake_Setup_Env{
			resolved_release_path = installed_id.bundle_path,
			app_running           = false,
			app_starts_after_open = true,
			open_ok               = true,
			register_ok           = true,
			parent_state          = .Disabled,
			romaji_state          = .Disabled,
			kana_state            = .Disabled,
			installed             = false,
			fetch_rc              = 0,
		}
		defer destroy_fake_setup(&env)
		opts := Setup_Options{enable_romaji = true, enable_kana = true, download_model = true}
		rc := run_setup(opts, settings.defaults(), "/fake/models", "/fake/models.json", installed_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 0)
		testing.expect_value(t, env.open_calls, 1)
		testing.expect_value(t, env.opened_path, installed_id.bundle_path)
		testing.expect_value(t, env.register_calls, 1)
		testing.expect_value(t, len(env.ops_log), 3)
		testing.expect_value(t, env.ops_log[0], "enable:" + setup.KONBU_BUNDLE_ID)
		testing.expect_value(t, env.ops_log[1], "enable:" + imk.INPUT_MODE_JAPANESE)
		testing.expect_value(t, env.ops_log[2], "enable:" + imk.INPUT_MODE_KANA)
		testing.expect_value(t, env.fetch_calls, 1)
		testing.expect_value(t, env.fetched_model, "genmai-90M")
		testing.expect_value(t, env.open_settings_calls, 1)
		out := strings.to_string(env.out_buf)
		err_out := strings.to_string(env.err_buf)
		testing.expect_value(t, err_out, "")
		testing.expect(t, strings.contains(out, "インターネットからダウンロードされたアプリケーションです"), "must name first-start dialog")
		testing.expect(t, strings.contains(out, "Konbu.app: 起動しました"))
		testing.expect(t, !strings.contains(out, "有効にしました"), "must not claim TIS return 0 succeeded")
		testing.expect(t, !strings.contains(out, "準備ができました"), "must not claim ready without System Settings step")
		testing.expect(t, strings.contains(out, "Konbu romaji"))
		testing.expect(t, strings.contains(out, "Konbu kana"))
		testing.expect(t, strings.contains(out, "システム設定"))
		testing.expect(t, strings.contains(out, "「−」で一度削除してから「＋」で追加し直してください"))
		testing.expect(t, strings.contains(out, "再起動"))
		testing.expect(t, strings.contains(out, "43%"))
		testing.expect(t, strings.contains(out, "モデル genmai-90M: 導入しました"))
	}

	// 2. Repeat setup when app is already running and sources are already reported enabled:
	// MUST NOT call open_app, MUST NOT disable or toggle off/on; installed model is not re-downloaded.
	{
		env := Fake_Setup_Env{
			resolved_release_path = installed_id.bundle_path,
			app_running           = true,
			register_ok           = true,
			parent_state          = .Enabled,
			romaji_state          = .Enabled,
			kana_state            = .Enabled,
			installed             = true,
		}
		defer destroy_fake_setup(&env)
		opts := Setup_Options{enable_romaji = true, enable_kana = true, download_model = true}
		rc := run_setup(opts, settings.defaults(), "/fake/models", "/fake/models.json", installed_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 0)
		testing.expect_value(t, env.open_calls, 0)
		testing.expect_value(t, env.fetch_calls, 0)
		testing.expect_value(t, len(env.ops_log), 0)
		testing.expect_value(t, env.open_settings_calls, 1)
		out := strings.to_string(env.out_buf)
		testing.expect(t, strings.contains(out, "Konbu.app: 起動済み"))
		testing.expect(t, strings.contains(out, "有効と報告されています"))
		testing.expect(t, strings.contains(out, "モデル genmai-90M: 導入済み"))
		testing.expect(t, strings.contains(out, "システム設定"))
	}

	// 3. --kana --no-model requests enable only for kana and skips download.
	{
		env := Fake_Setup_Env{
			resolved_release_path = installed_id.bundle_path,
			app_running           = true,
			register_ok           = true,
			parent_state          = .Enabled,
			kana_state            = .Disabled,
			installed             = false,
		}
		defer destroy_fake_setup(&env)
		opts := Setup_Options{enable_romaji = false, enable_kana = true, download_model = false}
		rc := run_setup(opts, settings.defaults(), "/fake/models", "/fake/models.json", installed_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 0)
		testing.expect_value(t, len(env.ops_log), 1)
		testing.expect_value(t, env.ops_log[0], "enable:" + imk.INPUT_MODE_KANA)
		testing.expect_value(t, env.fetch_calls, 0)
		out := strings.to_string(env.out_buf)
		testing.expect(t, strings.contains(out, "Konbu kana"))
		testing.expect(t, !strings.contains(out, "Konbu romaji"))
	}

	// 4. model = none skips download cleanly.
	{
		env := Fake_Setup_Env{
			resolved_release_path = installed_id.bundle_path,
			app_running           = true,
			register_ok           = true,
			parent_state          = .Enabled,
			romaji_state          = .Disabled,
		}
		defer destroy_fake_setup(&env)
		cfg := settings.defaults()
		cfg.model = .None
		opts := Setup_Options{enable_romaji = true, enable_kana = false, download_model = true}
		rc := run_setup(opts, cfg, "/fake/models", "/fake/models.json", installed_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 0)
		testing.expect_value(t, env.fetch_calls, 0)
		testing.expect(t, strings.contains(strings.to_string(env.out_buf), "スキップ"))
	}

	// 5. macOS does not list source -> prints System Settings step, exits 1.
	{
		env := Fake_Setup_Env{
			resolved_release_path = installed_id.bundle_path,
			app_running           = true,
			register_ok           = true,
			parent_state          = .Enabled,
			romaji_state          = .Not_Listed,
		}
		defer destroy_fake_setup(&env)
		opts := Setup_Options{enable_romaji = true, enable_kana = true, download_model = true}
		rc := run_setup(opts, settings.defaults(), "/fake/models", "/fake/models.json", installed_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 1)
		testing.expect_value(t, env.fetch_calls, 0)
		err_out := strings.to_string(env.err_buf)
		testing.expect(t, strings.contains(err_out, "システム設定"))
		testing.expect(t, strings.contains(err_out, "Konbu romaji"))
	}

	// 6. macOS refuses enabling source -> prints System Settings step, exits 1.
	{
		env := Fake_Setup_Env{
			resolved_release_path = installed_id.bundle_path,
			app_running           = true,
			register_ok           = true,
			parent_state          = .Enabled,
			romaji_state          = .Disabled,
			kana_state            = .Disabled,
			enable_fail_id        = imk.INPUT_MODE_KANA,
			tis_err               = -50,
		}
		defer destroy_fake_setup(&env)
		opts := Setup_Options{enable_romaji = true, enable_kana = true, download_model = true}
		rc := run_setup(opts, settings.defaults(), "/fake/models", "/fake/models.json", installed_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 1)
		err_out := strings.to_string(env.err_buf)
		testing.expect(t, strings.contains(err_out, "システム設定"))
		testing.expect(t, strings.contains(err_out, "Konbu kana"))
	}

	// 7. Bundle registration fails -> prints System Settings step, exits 1.
	{
		env := Fake_Setup_Env{
			resolved_release_path = installed_id.bundle_path,
			app_running           = true,
			register_ok           = false,
			register_err          = -50,
		}
		defer destroy_fake_setup(&env)
		opts := Setup_Options{enable_romaji = true, enable_kana = true, download_model = true}
		rc := run_setup(opts, settings.defaults(), "/fake/models", "/fake/models.json", installed_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 1)
		testing.expect(t, strings.contains(strings.to_string(env.err_buf), "システム設定"))
	}

	// 8. Download busy (another process holds lock) -> exits 1 with message.
	{
		env := Fake_Setup_Env{
			resolved_release_path = installed_id.bundle_path,
			app_running           = true,
			register_ok           = true,
			parent_state          = .Enabled,
			romaji_state          = .Enabled,
			kana_state            = .Enabled,
			installed             = false,
			fetch_rc              = imk.FETCH_EXIT_BUSY,
		}
		defer destroy_fake_setup(&env)
		opts := Setup_Options{enable_romaji = true, enable_kana = true, download_model = true}
		rc := run_setup(opts, settings.defaults(), "/fake/models", "/fake/models.json", installed_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 1)
		testing.expect(t, strings.contains(strings.to_string(env.err_buf), "別のプロセス"))
	}

	// 9. Released bundle ID resolves to another path in LaunchServices -> reports both paths.
	{
		stale_copy := "/Users/alice/gits/konbu-lanes/build/bin/Konbu.app"
		env := Fake_Setup_Env{
			resolved_release_path = stale_copy,
			app_running           = true,
			register_ok           = true,
			parent_state          = .Enabled,
			romaji_state          = .Enabled,
			kana_state            = .Enabled,
			installed             = true,
		}
		defer destroy_fake_setup(&env)
		opts := Setup_Options{enable_romaji = true, enable_kana = true, download_model = true}
		rc := run_setup(opts, settings.defaults(), "/fake/models", "/fake/models.json", installed_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 0)
		err_out := strings.to_string(env.err_buf)
		testing.expect(t, strings.contains(err_out, setup.KONBU_BUNDLE_ID), "warning must name released bundle id")
		testing.expect(t, strings.contains(err_out, stale_copy), "warning must name shadowed path")
		testing.expect(t, strings.contains(err_out, installed_id.bundle_path), "warning must name own bundle path")
	}

	// 10. `open` fails -> reports error naming `open` and first-start dialog, exits 1.
	{
		env := Fake_Setup_Env{
			resolved_release_path = installed_id.bundle_path,
			app_running           = false,
			open_ok               = false,
			open_err              = 1,
			register_ok           = true,
		}
		defer destroy_fake_setup(&env)
		opts := Setup_Options{enable_romaji = true, enable_kana = true, download_model = true}
		rc := run_setup(opts, settings.defaults(), "/fake/models", "/fake/models.json", installed_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 1)
		testing.expect_value(t, env.open_calls, 1)
		testing.expect_value(t, env.register_calls, 0)
		err_out := strings.to_string(env.err_buf)
		testing.expect(t, strings.contains(err_out, "open"))
		testing.expect(t, strings.contains(err_out, "インターネットからダウンロードされたアプリケーションです"))
	}

	// 11. `open` returns ok but app still is not running -> exits 1 naming dialog and `open`.
	{
		env := Fake_Setup_Env{
			resolved_release_path = installed_id.bundle_path,
			app_running           = false,
			app_starts_after_open = false,
			open_ok               = true,
			register_ok           = true,
		}
		defer destroy_fake_setup(&env)
		opts := Setup_Options{enable_romaji = true, enable_kana = true, download_model = true}
		rc := run_setup(opts, settings.defaults(), "/fake/models", "/fake/models.json", installed_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 1)
		testing.expect_value(t, env.open_calls, 1)
		testing.expect_value(t, env.register_calls, 0)
		err_out := strings.to_string(env.err_buf)
		testing.expect(t, strings.contains(err_out, "起動を確認できませんでした"))
		testing.expect(t, strings.contains(err_out, "インターネットからダウンロードされたアプリケーションです"))
	}

	// 12. `.dev` bundle identity targets `.dev` TIS IDs, not released ones.
	{
		dev_id := setup.Setup_Identity{
			bundle_path = "/Users/alice/gits/konbu/bin/Konbu.app",
			bundle_id   = setup.KONBU_DEV_BUNDLE_ID,
		}
		env := Fake_Setup_Env{
			resolved_release_path = installed_id.bundle_path,
			app_running           = true,
			register_ok           = true,
			parent_state          = .Disabled,
			romaji_state          = .Disabled,
			kana_state            = .Disabled,
			installed             = true,
		}
		defer destroy_fake_setup(&env)
		opts := Setup_Options{enable_romaji = true, enable_kana = true, download_model = false}
		rc := run_setup(opts, settings.defaults(), "/fake/models", "/fake/models.json", dev_id, make_fake_setup_ops(&env))
		testing.expect_value(t, rc, 0)
		testing.expect_value(t, len(env.ops_log), 3)
		testing.expect_value(t, env.ops_log[0], "enable:" + setup.KONBU_DEV_BUNDLE_ID)
		testing.expect_value(t, env.ops_log[1], "enable:" + imk.INPUT_MODE_DEV_JAPANESE)
		testing.expect_value(t, env.ops_log[2], "enable:" + imk.INPUT_MODE_DEV_KANA)
	}
}

@(test)
test_darwin_fetch_model_keeps_stdin_stderr_open :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-setup-fd-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	script_path, _ := filepath.join({tmp_dir, "check_fds.sh"}, context.allocator)
	defer delete(script_path)
	// Verify fd 0 (stdin) and fd 2 (stderr) are open in the spawned child despite POSIX_SPAWN_CLOEXEC_DEFAULT.
	script := "#!/bin/sh\nif (exec 3<&0 4>&2) 2>/dev/null; then\n  echo 'PROGRESS downloading 50 5 10 0 1'\n  echo 'DONE 10 1'\n  exit 0\nelse\n  echo 'ERROR spawn stdin_or_stderr_closed'\n  exit 1\nfi\n"
	testing.expect(t, os.write_entire_file(script_path, transmute([]u8)script) == nil)
	cscript, _ := strings.clone_to_cstring(script_path, context.allocator)
	defer delete(cscript)
	testing.expect(t, posix.chmod(cscript, {.IRUSR, .IWUSR, .IXUSR}) == .OK)

	ctx := setup.Darwin_Setup_Ctx{model_exe_path = script_path}
	saw_pct := 0
	rc, err_msg := setup.darwin_fetch_model(
		&ctx,
		"genmai-90M",
		tmp_dir,
		"",
		proc(user: rawptr, stage: string, pct: int) {
			_ = stage
			p := (^int)(user)
			p^ = pct
		},
		&saw_pct,
	)
	defer if len(err_msg) > 0 { delete(err_msg) }
	testing.expectf(t, rc == 0, "darwin_fetch_model child saw closed fd 0/2: rc=%d err=%s", rc, err_msg)
	testing.expect_value(t, saw_pct, 50)
}

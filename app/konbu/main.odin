#+build darwin
package konbu_app

import "core:fmt"
import "core:os"
import "core:strings"
import "konbu:dictfile"
import "konbu:dicttoml"
import "konbu:engine"
import "konbu:imk"
import "konbu:model"
import "konbu:settings"
import "konbu:setup"

// InputMethodKit connection name matching Info.plist InputMethodConnectionName (design 12).
CONNECTION_NAME :: "dev.tacogips.inputmethod.konbu_Connection"

@(private = "file")
resolve_dict_path :: proc(explicit: string) -> (path: string, owned: bool) {
	if len(explicit) > 0 {
		return explicit, false
	}
	return setup.resolve_bundle_file({"..", "Resources", "konbu.dict"}, ".raven/konbu.dict")
}

main :: proc() {
	parsed := parse_cli(os.args[1:], detect_cli_env())
	switch parsed.mode {
	case .Help:
		fmt.print(KONBU_HELP_TEXT)
		return
	case .Version:
		ver := resolved_version_string(context.allocator)
		defer delete(ver)
		fmt.printfln("konbu %s", ver)
		return
	case .Register:
		if !register_input_source() {
			os.exit(1)
		}
		return
	case .Dict_Add:
		if rc := run_dict_add(parsed.dict_input, parsed.dict_phrase); rc != 0 {
			os.exit(rc)
		}
		return
	case .Setup:
		rc := run_setup_darwin(parsed.setup)
		if rc != 0 {
			os.exit(rc)
		}
		return
	case .Settings:
		rc := run_settings_darwin(parsed.show_setup)
		if rc != 0 {
			os.exit(rc)
		}
		return
	case .Refuse_Terminal:
		fmt.eprint(KONBU_TERMINAL_HINT)
		os.exit(2)
	case .Unknown_Arg:
		if len(parsed.unknown_arg) > 0 {
			fmt.eprintfln("konbu: unknown argument: %s", parsed.unknown_arg)
		} else {
			fmt.eprintln("konbu: 'dict add' needs READING and WORD")
		}
		fmt.eprintln("Run 'konbu --help' for usage.")
		os.exit(2)
	case .Server_Check:
		// Create the real IMKServer under a name of its own, so that a running konbu is not disturbed.
		conn := resolved_connection_name(context.allocator)
		defer delete(conn)
		chk_conn := strings.concatenate({conn, "_Check"})
		defer delete(chk_conn)
		if !imk.run_imk_server(chk_conn, start_only = true) {
			fmt.eprintln("konbu --server-check FAIL")
			os.exit(1)
		}
		fmt.println("konbu --server-check PASS")
		return
	case .Self_Test:
		dict_path, dict_owned := resolve_dict_path(parsed.dict_arg)
		defer if dict_owned {
			delete(dict_path)
		}
		ctx_range := model.default_context_range()
		if len(parsed.context_range_arg) > 0 {
			cr, cr_ok := model.parse_context_range(parsed.context_range_arg)
			if !cr_ok {
				fmt.eprintfln("konbu: --context-range must be 1..200 or line, got %q", parsed.context_range_arg)
				os.exit(2)
			}
			ctx_range = cr
		}
		ok: bool
		if parsed.eval_app_mode {
			app_out := parsed.out_arg
			if app_out == ".raven/eval/keys.json" {
				app_out = ".raven/eval/app.json"
			}
			ok = run_app_path_eval(dict_path, parsed.eval_dir_arg, parsed.model_dir_arg, app_out, ctx_range)
		} else if parsed.eval_english_mode {
			en_out := parsed.out_arg
			if en_out == ".raven/eval/keys.json" {
				en_out = ".raven/eval/english.json"
			}
			ok = run_english_eval(dict_path, parsed.eval_dir_arg, parsed.model_dir_arg, en_out, parsed.english_file_arg)
		} else if parsed.eval_kana_letters_mode {
			kl_out := parsed.out_arg
			if kl_out == ".raven/eval/keys.json" {
				kl_out = ".raven/eval/kana_letters.json"
			}
			ok = run_kana_letters_eval(dict_path, parsed.eval_dir_arg, parsed.model_dir_arg, kl_out)
		} else if parsed.eval_kana_symbols_mode {
			ks_out := parsed.out_arg
			if ks_out == ".raven/eval/keys.json" {
				ks_out = ".raven/eval/kana_symbols.json"
			}
			ok = run_kana_symbols_eval(dict_path, parsed.eval_dir_arg, parsed.model_dir_arg, ks_out)
		} else if parsed.eval_mixed_mode {
			mx_out := parsed.out_arg
			if mx_out == ".raven/eval/keys.json" {
				mx_out = ".raven/eval/mixed.json"
			}
			ok = run_mixed_eval(dict_path, parsed.eval_dir_arg, parsed.model_dir_arg, mx_out, parsed.mixed_file_arg, parsed.split_arg)
		} else if len(parsed.eval_rows_arg) > 0 {
			ok = run_rows_eval(dict_path, parsed.eval_rows_arg, parsed.out_arg, parsed.model_dir_arg, parsed.with_model)
		} else if parsed.eval_calm_mode {
			ok = run_calm_eval(dict_path, parsed.eval_dir_arg, parsed.model_dir_arg, parsed.calm_pace_ms, parsed.calm_pause_ms, parsed.calm_full)
		} else if parsed.soak_mode {
			soak_out := parsed.out_arg
			if soak_out == ".raven/eval/keys.json" {
				soak_out = ".raven/eval/soak.json"
			}
			ok = run_soak_test(dict_path, parsed.typing_arg, parsed.model_dir_arg, soak_out, parsed.soak_keys)
		} else if parsed.bench_mode {
			ok = run_keys_bench(dict_path, parsed.typing_arg, parsed.model_dir_arg, parsed.out_arg, ctx_range)
		} else {
			ok = run_self_test(dict_path, parsed.typing_arg, parsed.model_dir_arg)
		}
		if !ok {
			os.exit(1)
		}
		return
	case .Run_IMK_Server:
	}

	dict_path, dict_owned := resolve_dict_path(parsed.dict_arg)
	defer if dict_owned {
		delete(dict_path)
	}

	// Production InputMethodKit server mode (design 9.2, 12 & 14).
	df: dictfile.File
	dict_error := false
	has_df := false
	opened, derr := dictfile.open(dict_path)
	if derr == .None {
		df = opened
		has_df = true
	} else {
		// Design 14: missing/bad dictionary falls back to kana mode and reports error in menu.
		fmt.eprintf("konbu: failed to open dictionary %s: %v (%s)\n", dict_path, derr, dictfile.error_message(derr))
		dict_error = true
	}
	defer if has_df {
		dictfile.close(&df)
	}

	view := df.v if has_df else dictfile.View{}
	eng, alloc_err := new(engine.Engine)
	if alloc_err != .None || eng == nil {
		fmt.eprintln("konbu: engine allocation failed")
		os.exit(1)
	}
	defer free(eng)

	init_eng, eerr := engine.init(view)
	if eerr != .None {
		fmt.eprintln("konbu: engine initialization failed")
		os.exit(1)
	}
	eng^ = init_eng
	defer engine.destroy(eng)

	if !imk.runtime_init(eng, live_default = true, dict_error = dict_error, use_system_secure_input = true) {
		fmt.eprintln("konbu: imk runtime initialization failed")
		os.exit(1)
	}
	defer imk.runtime_destroy()
	_ = imk.session_table_enable_system_user_dict(imk.runtime_table())
	_ = imk.session_table_enable_system_spell_checker(imk.runtime_table())

	ui_exe, ui_exe_owned := setup.resolve_bundle_file({"konbu-ui"}, "")
	defer if ui_exe_owned { delete(ui_exe) }
	model_exe, model_exe_owned := setup.resolve_bundle_file({"konbu-model"}, "")
	defer if model_exe_owned { delete(model_exe) }
	manifest_path, manifest_owned := setup.resolve_bundle_file({"..", "Resources", "models.json"}, "models/models.json")
	defer if manifest_owned { delete(manifest_path) }

	// Configure background model host and settings watching; worker and optional auto-download
	// start lazily at first activateServer: (design 9.2).
	if paths, perr := settings.resolve_paths(context.allocator); perr == .None {
		defer settings.destroy_paths(&paths, context.allocator)
		_ = imk.session_table_configure_user_dict_file(
			imk.runtime_table(),
			paths.dictionary_file,
			dicttoml.read,
		)
		_ = imk.session_table_configure_model(imk.runtime_table(), imk.Model_Host_Config{
			enabled       = !dict_error,
			settings_path = paths.settings_file,
			models_dir    = paths.models_dir,
			resolver      = resolve_model_config,
			use_context   = true,
		})
		if !dict_error && len(model_exe) > 0 {
			_ = imk.session_table_configure_auto_download(imk.runtime_table(), imk.Auto_Download_Config{
				enabled        = true,
				model_exe_path = model_exe,
				manifest_path  = manifest_path,
				models_dir     = paths.models_dir,
			})
		}
	}

	// Configure non-blocking konbu-ui launcher pointing at sibling Konbu.app/Contents/MacOS/konbu-ui (design 10.5, 11.2).
	if len(ui_exe) > 0 {
		_ = imk.session_table_configure_ui_launcher(imk.runtime_table(), imk.UI_Launcher_Config{
			exe_path      = ui_exe,
			dict_path     = dict_path,
			manifest_path = manifest_path,
		})
	}

	bundle_id := setup.resolved_bundle_id(context.allocator)
	defer delete(bundle_id)
	imk.session_table_set_bundle_id(imk.runtime_table(), bundle_id)

	conn := resolved_connection_name(context.allocator)
	defer delete(conn)
	if !imk.run_imk_server(conn) {
		fmt.eprintln("konbu: failed to start IMKServer")
		os.exit(1)
	}
}

#+build darwin
package konbu_app

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "konbu:dictfile"
import "konbu:engine"
import "konbu:imk"
import "konbu:settings"

// InputMethodKit connection name matching Info.plist InputMethodConnectionName (design 12).
CONNECTION_NAME :: "dev.tacogips.inputmethod.konbu_Connection"

@(private = "file")
resolve_bundle_file :: proc(rel_parts: []string, fallback: string) -> (path: string, owned: bool) {
	if len(os.args) > 0 && len(os.args[0]) > 0 {
		exe_dir := filepath.dir(os.args[0])
		parts := make([]string, len(rel_parts) + 1, context.allocator)
		if parts != nil {
			defer delete(parts)
			parts[0] = exe_dir
			copy(parts[1:], rel_parts)
			cand, join_err := filepath.join(parts, context.allocator)
			if join_err == .None {
				if os.exists(cand) {
					return cand, true
				}
				delete(cand)
			}
		}
	}
	return fallback, false
}

@(private = "file")
resolve_dict_path :: proc(explicit: string) -> (path: string, owned: bool) {
	if len(explicit) > 0 {
		return explicit, false
	}
	return resolve_bundle_file({"..", "Resources", "konbu.dict"}, ".raven/konbu.dict")
}

main :: proc() {
	args := os.args[1:]
	if len(args) == 1 && args[0] == "--register" {
		if !register_input_source() {
			os.exit(1)
		}
		return
	}
	self_test := false
	bench_mode := false
	soak_mode := false
	eval_app_mode := false
	eval_english_mode := false
	eval_kana_letters_mode := false
	eval_kana_symbols_mode := false
	eval_mixed_mode := false
	eval_calm_mode := false
	calm_pace_ms := i64(90)
	calm_pause_ms := i64(200)
	calm_full := false
	soak_keys := 200_000
	server_check := false
	dict_arg := ""
	typing_arg := "eval/typing.tsv"
	eval_dir_arg := "eval"
	english_file_arg := ""
	mixed_file_arg := ""
	split_arg := "all"
	model_dir_arg := ".raven/models/genmai-90M"
	out_arg := ".raven/eval/keys.json"

	i := 0
	for i < len(args) {
		a := args[i]
		if a == "--self-test" {
			self_test = true
			i += 1
		} else if a == "--server-check" {
			server_check = true
			i += 1
		} else if a == "--bench" {
			bench_mode = true
			i += 1
		} else if a == "--soak" {
			soak_mode = true
			i += 1
		} else if a == "--eval-app" {
			eval_app_mode = true
			i += 1
		} else if a == "--eval-english" {
			eval_english_mode = true
			i += 1
		} else if a == "--eval-kana-letters" {
			eval_kana_letters_mode = true
			i += 1
		} else if a == "--eval-kana-symbols" {
			eval_kana_symbols_mode = true
			i += 1
		} else if a == "--eval-mixed" {
			eval_mixed_mode = true
			i += 1
		} else if a == "--mixed-file" && i + 1 < len(args) {
			mixed_file_arg = args[i + 1]
			i += 2
		} else if a == "--split" && i + 1 < len(args) {
			split_arg = args[i + 1]
			i += 2
		} else if a == "--eval-calm" {
			eval_calm_mode = true
			i += 1
		} else if a == "--pace-ms" && i + 1 < len(args) {
			if v, ok := strconv.parse_i64(args[i + 1]); ok && v > 0 {
				calm_pace_ms = v
			}
			i += 2
		} else if a == "--pause-ms" && i + 1 < len(args) {
			if v, ok := strconv.parse_i64(args[i + 1]); ok && v > 0 {
				calm_pause_ms = v
			}
			i += 2
		} else if a == "--calm-full" {
			calm_full = true
			i += 1
		} else if a == "--soak-keys" && i + 1 < len(args) {
			if v, ok := strconv.parse_int(args[i + 1]); ok && v > 0 {
				soak_keys = v
			}
			i += 2
		} else if a == "--dict" && i + 1 < len(args) {
			dict_arg = args[i + 1]
			i += 2
		} else if a == "--typing" && i + 1 < len(args) {
			typing_arg = args[i + 1]
			i += 2
		} else if a == "--eval-dir" && i + 1 < len(args) {
			eval_dir_arg = args[i + 1]
			i += 2
		} else if a == "--english-file" && i + 1 < len(args) {
			english_file_arg = args[i + 1]
			i += 2
		} else if a == "--model-dir" && i + 1 < len(args) {
			model_dir_arg = args[i + 1]
			i += 2
		} else if a == "--out" && i + 1 < len(args) {
			out_arg = args[i + 1]
			i += 2
		} else {
			i += 1
		}
	}

	dict_path, dict_owned := resolve_dict_path(dict_arg)
	defer if dict_owned {
		delete(dict_path)
	}

	if self_test {
		ok: bool
		if eval_app_mode {
			app_out := out_arg
			if app_out == ".raven/eval/keys.json" {
				app_out = ".raven/eval/app.json"
			}
			ok = run_app_path_eval(dict_path, eval_dir_arg, model_dir_arg, app_out)
		} else if eval_english_mode {
			en_out := out_arg
			if en_out == ".raven/eval/keys.json" {
				en_out = ".raven/eval/english.json"
			}
			ok = run_english_eval(dict_path, eval_dir_arg, model_dir_arg, en_out, english_file_arg)
		} else if eval_kana_letters_mode {
			kl_out := out_arg
			if kl_out == ".raven/eval/keys.json" {
				kl_out = ".raven/eval/kana_letters.json"
			}
			ok = run_kana_letters_eval(dict_path, eval_dir_arg, model_dir_arg, kl_out)
		} else if eval_kana_symbols_mode {
			ks_out := out_arg
			if ks_out == ".raven/eval/keys.json" {
				ks_out = ".raven/eval/kana_symbols.json"
			}
			ok = run_kana_symbols_eval(dict_path, eval_dir_arg, model_dir_arg, ks_out)
		} else if eval_mixed_mode {
			mx_out := out_arg
			if mx_out == ".raven/eval/keys.json" {
				mx_out = ".raven/eval/mixed.json"
			}
			ok = run_mixed_eval(dict_path, eval_dir_arg, model_dir_arg, mx_out, mixed_file_arg, split_arg)
		} else if eval_calm_mode {
			ok = run_calm_eval(dict_path, eval_dir_arg, model_dir_arg, calm_pace_ms, calm_pause_ms, calm_full)
		} else if soak_mode {
			soak_out := out_arg
			if soak_out == ".raven/eval/keys.json" {
				soak_out = ".raven/eval/soak.json"
			}
			ok = run_soak_test(dict_path, typing_arg, model_dir_arg, soak_out, soak_keys)
		} else if bench_mode {
			ok = run_keys_bench(dict_path, typing_arg, model_dir_arg, out_arg)
		} else {
			ok = run_self_test(dict_path, typing_arg, model_dir_arg)
		}
		if !ok {
			os.exit(1)
		}
		return
	}

	// Create the real IMKServer under a name of its own, so that a running konbu is not disturbed.
	if server_check {
		if !imk.run_imk_server(CONNECTION_NAME + "_Check", start_only = true) {
			fmt.eprintln("konbu --server-check FAIL")
			os.exit(1)
		}
		fmt.println("konbu --server-check PASS")
		return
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

	// Configure background model host and settings watching; worker starts lazily at first activateServer: (design 9.2).
	if paths, perr := settings.resolve_paths(context.allocator); perr == .None {
		defer settings.destroy_paths(&paths, context.allocator)
		_ = imk.session_table_configure_model(imk.runtime_table(), imk.Model_Host_Config{
			enabled       = !dict_error,
			settings_path = paths.settings_file,
			models_dir    = paths.models_dir,
			resolver      = resolve_model_config,
			use_context   = true,
		})
	}

	// Configure non-blocking konbu-ui launcher pointing at sibling Konbu.app/Contents/MacOS/konbu-ui (design 10.5, 11.2).
	ui_exe, ui_exe_owned := resolve_bundle_file({"konbu-ui"}, "")
	defer if ui_exe_owned { delete(ui_exe) }
	manifest_path, manifest_owned := resolve_bundle_file({"..", "Resources", "models.json"}, "models/models.json")
	defer if manifest_owned { delete(manifest_path) }
	if len(ui_exe) > 0 {
		_ = imk.session_table_configure_ui_launcher(imk.runtime_table(), imk.UI_Launcher_Config{
			exe_path      = ui_exe,
			dict_path     = dict_path,
			manifest_path = manifest_path,
		})
	}

	if !imk.run_imk_server(CONNECTION_NAME) {
		fmt.eprintln("konbu: failed to start IMKServer")
		os.exit(1)
	}
}

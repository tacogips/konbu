#+build darwin
package konbu_app

// `konbu setup` and `konbu settings` with the real paths and macOS operations.

import "core:fmt"
import "core:sys/posix"
import "konbu:settings"
import "konbu:setup"

@(private = "file")
darwin_write_out :: proc(user: rawptr, text: string) {
	_ = user
	fmt.print(text)
}

@(private = "file")
darwin_write_err :: proc(user: rawptr, text: string) {
	_ = user
	fmt.eprint(text)
}

// Paths of the installed app. `destroy_installed` frees them.
@(private = "file")
Installed :: struct {
	model_exe, ui_exe, manifest_path, dict_path: string,
	model_exe_owned, ui_exe_owned, manifest_owned, dict_owned: bool,
	identity: setup.Setup_Identity,
}

@(private = "file")
find_installed :: proc() -> (ins: Installed) {
	ins.model_exe, ins.model_exe_owned = setup.resolve_bundle_file({"konbu-model"}, "")
	ins.ui_exe, ins.ui_exe_owned = setup.resolve_bundle_file({"konbu-ui"}, "")
	ins.manifest_path, ins.manifest_owned = setup.resolve_bundle_file({"..", "Resources", "models.json"}, "models/models.json")
	ins.dict_path, ins.dict_owned = setup.resolve_bundle_file({"..", "Resources", "konbu.dict"}, "")
	ins.identity = setup.own_identity(context.allocator)
	return ins
}

@(private = "file")
destroy_installed :: proc(ins: ^Installed) {
	if ins.model_exe_owned { delete(ins.model_exe) }
	if ins.ui_exe_owned { delete(ins.ui_exe) }
	if ins.manifest_owned { delete(ins.manifest_path) }
	if ins.dict_owned { delete(ins.dict_path) }
	delete(ins.identity.bundle_path)
	delete(ins.identity.bundle_id)
	ins^ = {}
}

run_setup_darwin :: proc(opts: Setup_Options) -> int {
	paths, perr := settings.resolve_paths(context.allocator)
	if perr != .None {
		fmt.eprintln("konbu setup: HOME が取得できません")
		return 1
	}
	defer settings.destroy_paths(&paths, context.allocator)

	lr := settings.load(paths.settings_file, context.allocator)
	ins := find_installed()
	defer destroy_installed(&ins)

	ctx := setup.Darwin_Setup_Ctx{
		model_exe_path = ins.model_exe,
		own_bundle_id  = ins.identity.bundle_id,
	}
	ops := setup.darwin_setup_ops(&ctx)
	ops.write_out = darwin_write_out
	ops.write_err = darwin_write_err
	ops.is_tty = bool(posix.isatty(posix.STDOUT_FILENO))
	if !ops.is_tty {
		ops.open_input_sources_settings = nil
	}
	return run_setup(opts, lr.settings, paths.models_dir, ins.manifest_path, ins.identity, ops)
}

// `konbu settings`: opens the settings window and returns at once. If a window is already
// open, the new process brings that one to the front and ends (app/konbu-ui/single_window.odin).
run_settings_darwin :: proc(show_setup: bool) -> int {
	paths, perr := settings.resolve_paths(context.allocator)
	if perr != .None {
		fmt.eprintln("konbu settings: HOME が取得できません")
		return 1
	}
	defer settings.destroy_paths(&paths, context.allocator)
	ins := find_installed()
	defer destroy_installed(&ins)
	if len(ins.ui_exe) == 0 {
		fmt.eprintln("konbu settings: 設定ウィンドウのプログラム（konbu-ui）が見つかりません。Konbu.app を入れ直してください。")
		return 1
	}

	page := "setup"
	if !show_setup {
		ctx := setup.Darwin_Setup_Ctx{own_bundle_id = ins.identity.bundle_id}
		cfg := settings.load(paths.settings_file, context.allocator).settings
		page = settings_start_page(false, setup.darwin_setup_ops(&ctx), ins.identity, cfg, paths.models_dir)
	}
	args := [7]string{ins.ui_exe, "--page", page, "--manifest", ins.manifest_path, "--dict", ins.dict_path}
	n := len(args) if len(ins.dict_path) > 0 else len(args) - 2
	if !setup.start_settings_window(args[:n]) {
		fmt.eprintln("konbu settings: 設定ウィンドウを起動できませんでした。Konbu.app を入れ直してください。")
		return 1
	}
	return 0
}

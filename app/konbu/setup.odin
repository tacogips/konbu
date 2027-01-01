#+build darwin
package konbu_app

// `konbu setup`: the texts and the order of the steps. Decisions, steps and macOS operations
// (`Setup_Ops`) are in the package `setup`, shared with the settings window.

import "core:fmt"
import "core:strings"
import "konbu:imk"
import "konbu:settings"
import "konbu:setup"

// The settings window cannot import `imk`, so `setup` has its own copy of these.
#assert(setup.KONBU_BUNDLE_ID == imk.RELEASE_BUNDLE_ID)
#assert(setup.KONBU_DEV_BUNDLE_ID == imk.DEV_BUNDLE_ID)
#assert(setup.INPUT_MODE_JAPANESE == imk.INPUT_MODE_JAPANESE)
#assert(setup.INPUT_MODE_KANA == imk.INPUT_MODE_KANA)
#assert(setup.INPUT_MODE_DEV_JAPANESE == imk.INPUT_MODE_DEV_JAPANESE)
#assert(setup.INPUT_MODE_DEV_KANA == imk.INPUT_MODE_DEV_KANA)

@(private = "file")
setup_out :: proc(ops: setup.Setup_Ops, text: string) {
	if ops.write_out != nil {
		ops.write_out(ops.user, text)
	}
}

@(private = "file")
setup_err :: proc(ops: setup.Setup_Ops, text: string) {
	if ops.write_err != nil {
		ops.write_err(ops.user, text)
	}
}

@(private = "file")
write_system_settings_guidance :: proc(ops: setup.Setup_Ops, source_label: string) {
	if len(source_label) > 0 {
		msg := fmt.aprintf(
			"システム設定 → キーボード → テキスト入力 → 入力ソース → 編集… → ＋ → 日本語 から「%s」を追加してください（すでにあるのにメニューへ出ない場合は「−」で一度削除してから「＋」で追加し直し、一覧に出ない場合はログアウトしてログインし直してください）。\n",
			source_label,
		)
		defer delete(msg)
		setup_err(ops, msg)
	} else {
		setup_err(
			ops,
			"システム設定 → キーボード → テキスト入力 → 入力ソース → 編集… → ＋ → 日本語 から Konbu を追加してください（すでにあるのにメニューへ出ない場合は「−」で一度削除してから「＋」で追加し直し、一覧に出ない場合はログアウトしてログインし直してください）。\n",
		)
	}
}

@(private = "file")
Setup_Progress_Ctx :: struct {
	ops:          setup.Setup_Ops,
	model_name:   string,
	last_pct:     int,
	printed_line: bool,
}

@(private = "file")
setup_stage_ja :: proc "contextless" (stage: string) -> string {
	switch stage {
	case "checking":    return "確認中"
	case "downloading": return "ダウンロード中"
	case "verifying":   return "検証中"
	case "converting":  return "変換中"
	case "installing":  return "配置中"
	}
	return "ダウンロード中"
}

@(private = "file")
on_setup_progress :: proc(user: rawptr, stage: string, percent: int) {
	ctx := (^Setup_Progress_Ctx)(user)
	if ctx == nil {
		return
	}
	pct := clamp(percent, 0, 100)
	if ctx.printed_line && pct == ctx.last_pct && stage == "downloading" {
		return
	}
	ctx.last_pct = pct
	ctx.printed_line = true
	st_ja := setup_stage_ja(stage)
	line: string
	if ctx.ops.is_tty {
		line = fmt.aprintf("\rモデル %s: %s %d%%   ", ctx.model_name, st_ja, pct)
	} else {
		line = fmt.aprintf("モデル %s: %s %d%%\n", ctx.model_name, st_ja, pct)
	}
	defer delete(line)
	setup_out(ctx.ops, line)
}

@(private = "file")
setup_closing_sentences :: proc "contextless" (opts: Setup_Options) -> string {
	if opts.enable_romaji && opts.enable_kana {
		return "システム設定 → キーボード → テキスト入力 → 入力ソース → 編集… から「Konbu romaji」「Konbu kana」を追加してください（すでにあるのにメニューへ出ない場合は「−」で一度削除してから「＋」で追加し直してください）。追加後、メニューバーの入力メニュー（または地球儀キー / Control+Space）から切り替えて使い始められます（再インストール前から開いていたアプリで入力できない場合は、そのアプリを再起動してください）。\n"
	}
	if opts.enable_kana {
		return "システム設定 → キーボード → テキスト入力 → 入力ソース → 編集… から「Konbu kana」を追加してください（すでにあるのにメニューへ出ない場合は「−」で一度削除してから「＋」で追加し直してください）。追加後、メニューバーの入力メニュー（または地球儀キー / Control+Space）から切り替えて使い始められます（再インストール前から開いていたアプリで入力できない場合は、そのアプリを再起動してください）。\n"
	}
	return "システム設定 → キーボード → テキスト入力 → 入力ソース → 編集… から「Konbu romaji」を追加してください（すでにあるのにメニューへ出ない場合は「−」で一度削除してから「＋」で追加し直してください）。追加後、メニューバーの入力メニュー（または地球儀キー / Control+Space）から切り替えて使い始められます（再インストール前から開いていたアプリで入力できない場合は、そのアプリを再起動してください）。\n"
}

// Execute `konbu setup`:
// 0. Report if LaunchServices resolves the released bundle ID to another copy.
// 1. Check whether this installed Konbu.app is running; if not, name the macOS
//    first-start dialog and start it with `open` (never stripping quarantine or
//    answering the dialog automatically), then confirm it is running.
// 2. Register Konbu.app bundle.
// 3. Request enabling parent/requested modes with TISEnableInputSource (never disables or
//    toggles off/on, never selects any source, and never claims success solely because TIS
//    returned 0).
// 4. Download chosen model in the foreground with progress unless --no-model or model=none.
// 5. Always instruct the user to add (or remove with "-" and re-add with "+") Konbu in
//    System Settings > Keyboard > Input Sources (optionally opening that pane via Setup_Ops)
//    and how to switch.
run_setup :: proc(
	opts: Setup_Options,
	cfg: settings.Settings,
	models_dir: string,
	manifest_path: string,
	identity: setup.Setup_Identity,
	ops: setup.Setup_Ops,
) -> int {
	_, romaji_id, kana_id := setup.setup_source_ids(identity.bundle_id)

	// Step 0: Check whether LaunchServices resolves the released bundle ID to another path.
	if other := setup.shadowing_copy(ops, identity, context.allocator); len(other) > 0 {
		defer delete(other)
		msg := fmt.aprintf(
			"警告: %s がこのバンドル（%s）ではなく別のパス（%s）を指しています。古いコピーやビルド出力が残っていると macOS が別の Konbu.app を起動することがあります。\n",
			setup.KONBU_BUNDLE_ID,
			setup.normalize_bundle_path(identity.bundle_path),
			setup.normalize_bundle_path(other),
		)
		defer delete(msg)
		setup_err(ops, msg)
	}

	// Step 1: Ensure the installed Konbu.app is running (start with `open` if not).
	switch setup.decide_app_launch(identity.bundle_path, setup.app_running(ops, identity)) {
	case .No_Bundle:
		// Step 2 (register_bundle) reports the missing bundle cleanly.
	case .Already_Running:
		setup_out(ops, "Konbu.app: 起動済み\n")
	case .Start_With_Open:
		setup_out(
			ops,
			"Konbu.app を起動します（初回は macOS の「Konbu はインターネットからダウンロードされたアプリケーションです」ダイアログが他のウィンドウの裏に出ることがあります。表示されたら「開く」を選んでください）…\n",
		)
		start, open_err := setup.open_and_confirm(ops, identity)
		#partial switch start {
		case .Unavailable:
			msg := fmt.aprintf(
				"konbu setup: Konbu.app を起動できませんでした。次を実行し、初回ダイアログが出たら「開く」を選んでください: open %q\n",
				identity.bundle_path,
			)
			defer delete(msg)
			setup_err(ops, msg)
			return 1
		case .Open_Failed:
			msg := fmt.aprintf(
				"konbu setup: open で Konbu.app を起動できませんでした（code=%d）。他のウィンドウの裏に macOS の「インターネットからダウンロードされたアプリケーションです」ダイアログが出ていないか確認し、次を実行してください: open %q\n",
				open_err,
				identity.bundle_path,
			)
			defer delete(msg)
			setup_err(ops, msg)
			return 1
		case .Not_Seen:
			msg := fmt.aprintf(
				"konbu setup: Konbu.app の起動を確認できませんでした。他のウィンドウの裏に macOS の「Konbu はインターネットからダウンロードされたアプリケーションです」ダイアログが表示されている場合は「開く」を選び、必要なら次を実行してください: open %q\n",
				identity.bundle_path,
			)
			defer delete(msg)
			setup_err(ops, msg)
			return 1
		}
		setup_out(ops, "Konbu.app: 起動しました\n")
	}

	// Step 2: Register bundle.
	if ops.register_bundle == nil {
		setup_err(ops, "konbu setup: bundle registration unavailable\n")
		write_system_settings_guidance(ops, "")
		return 1
	}
	reg_ok, reg_err := ops.register_bundle(ops.user)
	if !reg_ok {
		msg := fmt.aprintf("konbu setup: Konbu.app を登録できませんでした（code=%d）\n", reg_err)
		defer delete(msg)
		setup_err(ops, msg)
		write_system_settings_guidance(ops, "")
		return 1
	}

	// Step 3: Check parent bundle and requested modes (no off/on toggle, never select).
	if ok_p, err_p := setup.enable_parent(ops, identity); !ok_p {
		msg := fmt.aprintf("konbu setup: macOS が Konbu 本体の有効化を拒否しました（code=%d）。\n", err_p)
		defer delete(msg)
		setup_err(ops, msg)
		write_system_settings_guidance(ops, "")
		return 1
	}

	Target_Source :: struct {
		enabled: bool,
		id:      string,
		label:   string,
	}
	targets := [2]Target_Source{
		{opts.enable_romaji, romaji_id, "Konbu romaji"},
		{opts.enable_kana, kana_id, "Konbu kana"},
	}

	for tgt in targets {
		if !tgt.enabled {
			continue
		}
		res, err_code := setup.enable_source_id(ops, tgt.id)
		#partial switch res {
		case .Unavailable:
			setup_err(ops, "konbu setup: TIS enable unavailable\n")
			write_system_settings_guidance(ops, tgt.label)
			return 1
		case .Not_Listed:
			msg := fmt.aprintf("konbu setup: macOS の入力ソース一覧に「%s」が見つかりませんでした。\n", tgt.label)
			defer delete(msg)
			setup_err(ops, msg)
			write_system_settings_guidance(ops, tgt.label)
			return 1
		case .Refused:
			msg := fmt.aprintf("konbu setup: macOS が「%s」の有効化を拒否しました（code=%d）。\n", tgt.label, err_code)
			defer delete(msg)
			setup_err(ops, msg)
			write_system_settings_guidance(ops, tgt.label)
			return 1
		case .Requested:
			// Do not claim the menu updated solely because TISEnableInputSource returned 0.
			line := fmt.aprintf("%s: macOS に有効化を要求しました（メニューへ反映されない場合はシステム設定から追加してください）\n", tgt.label)
			defer delete(line)
			setup_out(ops, line)
		case .Already_Enabled:
			line := fmt.aprintf("%s: macOS 上では有効と報告されています（メニューに出ない場合はシステム設定で「−」で一度削除して「＋」で追加し直してください）\n", tgt.label)
			defer delete(line)
			setup_out(ops, line)
		}
	}

	// Step 3: Download chosen model in the foreground (unless --no-model or model=none).
	if !opts.download_model {
		setup_out(ops, "モデル: スキップ（--no-model）\n")
	} else if cfg.model == .None {
		setup_out(ops, "モデル: なし（設定によりスキップ）\n")
	} else {
		mname := settings.model_name(cfg.model)
		installed := ops.model_installed != nil && ops.model_installed(ops.user, models_dir, mname)
		if installed {
			line := fmt.aprintf("モデル %s: 導入済み\n", mname)
			defer delete(line)
			setup_out(ops, line)
		} else {
			if ops.fetch_model == nil {
				setup_err(ops, "konbu setup: モデル取得プログラム（konbu-model）が見つかりません。\n")
				return 1
			}
			pctx := Setup_Progress_Ctx{
				ops        = ops,
				model_name = mname,
				last_pct   = -1,
			}
			rc, err_msg := ops.fetch_model(
				ops.user,
				mname,
				models_dir,
				manifest_path,
				on_setup_progress,
				&pctx,
			)
			defer if len(err_msg) > 0 { delete(err_msg) }
			if pctx.printed_line && ops.is_tty {
				setup_out(ops, "\n")
			}
			if rc == 0 {
				line := fmt.aprintf("モデル %s: 導入しました\n", mname)
				defer delete(line)
				setup_out(ops, line)
			} else if rc == imk.FETCH_EXIT_BUSY {
				msg := fmt.aprintf("モデル %s: 別のプロセスがダウンロード中です。完了してから再度確認してください。\n", mname)
				defer delete(msg)
				setup_err(ops, msg)
				return 1
			} else if rc == imk.FETCH_EXIT_CANCELLED {
				setup_err(ops, "モデルのダウンロードをキャンセルしました。\n")
				return 1
			} else {
				trimmed := strings.trim_space(err_msg)
				if len(trimmed) > 0 {
					msg := fmt.aprintf("モデル %s のダウンロードに失敗しました: %s\n", mname, trimmed)
					defer delete(msg)
					setup_err(ops, msg)
				} else {
					msg := fmt.aprintf("モデル %s のダウンロードに失敗しました（exit=%d）。\n", mname, rc)
					defer delete(msg)
					setup_err(ops, msg)
				}
				return 1
			}
		}
	}

	// Step 4: Always instruct the user to add (or remove and re-add) Konbu in
	// System Settings > Keyboard > Input Sources and how to switch to Konbu.
	setup_out(ops, setup_closing_sentences(opts))
	if ops.open_input_sources_settings != nil {
		_ = ops.open_input_sources_settings(ops.user)
	}
	return 0
}

// The page `konbu settings` opens: the setup page on request or if something is missing.
// Reads only.
settings_start_page :: proc(
	show_setup: bool,
	ops: setup.Setup_Ops,
	identity: setup.Setup_Identity,
	cfg: settings.Settings,
	models_dir: string,
) -> string {
	if show_setup {
		return "setup"
	}
	st := setup.read_state(ops, identity, context.allocator)
	defer delete(st.shadow_path)
	model_missing := cfg.model != .None && ops.model_installed != nil &&
		!ops.model_installed(ops.user, models_dir, settings.model_name(cfg.model))
	return "setup" if setup.setup_incomplete(st, model_missing) else "settings"
}

#+build darwin
package konbu_app

// `konbu setup` orchestration with pure decision helpers and replaceable macOS
// operations (`Setup_Ops`) so tests exercise every path without touching real
// TIS input sources, System Settings, ~/Library, or the network.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "konbu:imk"
import "konbu:settings"

KONBU_BUNDLE_ID     :: imk.RELEASE_BUNDLE_ID
KONBU_DEV_BUNDLE_ID :: imk.DEV_BUNDLE_ID

Setup_Identity :: struct {
	bundle_path: string,
	bundle_id:   string,
}

Bundle_Shadow_Status :: enum u8 {
	Match,
	Unresolved,
	Shadowed,
}

App_Launch_Action :: enum u8 {
	No_Bundle,
	Already_Running,
	Start_With_Open,
}

// Pure path normalizer stripping trailing slashes (preserving "/").
normalize_bundle_path :: proc "contextless" (p: string) -> string {
	s := p
	for len(s) > 1 && s[len(s) - 1] == '/' {
		s = s[:len(s) - 1]
	}
	return s
}

// Pure decision: does LaunchServices resolve the released bundle ID to another copy?
decide_bundle_shadow :: proc "contextless" (own_bundle_path, resolved_release_path: string) -> Bundle_Shadow_Status {
	own := normalize_bundle_path(own_bundle_path)
	res := normalize_bundle_path(resolved_release_path)
	if len(own) == 0 || len(res) == 0 {
		return .Unresolved
	}
	if own == res {
		return .Match
	}
	return .Shadowed
}

// Pure decision: should `konbu setup` start the installed app via `open`?
decide_app_launch :: proc "contextless" (own_bundle_path: string, is_running: bool) -> App_Launch_Action {
	if len(normalize_bundle_path(own_bundle_path)) == 0 {
		return .No_Bundle
	}
	if is_running {
		return .Already_Running
	}
	return .Start_With_Open
}

// Pure helper returning parent and mode TIS source IDs matching `bundle_id`.
setup_source_ids :: proc "contextless" (bundle_id: string) -> (parent_id, romaji_id, kana_id: string) {
	if bundle_id == KONBU_DEV_BUNDLE_ID {
		return KONBU_DEV_BUNDLE_ID, imk.INPUT_MODE_DEV_JAPANESE, imk.INPUT_MODE_DEV_KANA
	}
	return KONBU_BUNDLE_ID, imk.INPUT_MODE_JAPANESE, imk.INPUT_MODE_KANA
}

TIS_Source_State :: enum u8 {
	Not_Listed,
	Disabled,
	Enabled,
}

Source_Setup_Action :: enum u8 {
	Fail_Not_Listed,
	Request_Enable,
	Already_Listed_Enabled,
}

// Pure decision: how should `konbu setup` handle one target input source?
// Never disables or toggles a source off/on: TISDisableInputSource + TISEnableInputSource
// does not persist to com.apple.inputsources or change macOS's input menu.
decide_source_setup :: proc "contextless" (state: TIS_Source_State) -> Source_Setup_Action {
	switch state {
	case .Not_Listed:
		return .Fail_Not_Listed
	case .Disabled:
		return .Request_Enable
	case .Enabled:
		return .Already_Listed_Enabled
	}
	return .Fail_Not_Listed
}

Setup_Progress_Proc :: #type proc(user: rawptr, stage: string, percent: int)

Setup_Ops :: struct {
	user: rawptr,

	resolve_app_for_bundle_id:   proc(user: rawptr, bundle_id: string, allocator: runtime.Allocator) -> string,
	is_app_running:              proc(user: rawptr, bundle_path: string, bundle_id: string) -> bool,
	open_app:                    proc(user: rawptr, bundle_path: string) -> (ok: bool, err_code: i32),
	register_bundle:             proc(user: rawptr) -> (ok: bool, err_code: i32),
	source_state:                proc(user: rawptr, source_id: string) -> TIS_Source_State,
	enable_source:               proc(user: rawptr, source_id: string) -> (ok: bool, err_code: i32),
	open_input_sources_settings: proc(user: rawptr) -> bool,
	model_installed:             proc(user: rawptr, models_dir: string, model_name: string) -> bool,
	fetch_model: proc(
		user: rawptr,
		model_name: string,
		models_dir: string,
		manifest_path: string,
		on_progress: Setup_Progress_Proc,
		progress_user: rawptr,
	) -> (exit_code: i32, err_msg: string),

	write_out: proc(user: rawptr, text: string),
	write_err: proc(user: rawptr, text: string),
	is_tty:    bool,
}

@(private = "file")
setup_out :: proc(ops: Setup_Ops, text: string) {
	if ops.write_out != nil {
		ops.write_out(ops.user, text)
	}
}

@(private = "file")
setup_err :: proc(ops: Setup_Ops, text: string) {
	if ops.write_err != nil {
		ops.write_err(ops.user, text)
	}
}

@(private = "file")
write_system_settings_guidance :: proc(ops: Setup_Ops, source_label: string) {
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
	ops:          Setup_Ops,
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
	identity: Setup_Identity,
	ops: Setup_Ops,
) -> int {
	parent_id, romaji_id, kana_id := setup_source_ids(identity.bundle_id)

	// Step 0: Check whether LaunchServices resolves the released bundle ID to another path.
	if ops.resolve_app_for_bundle_id != nil && len(normalize_bundle_path(identity.bundle_path)) > 0 {
		resolved_release := ops.resolve_app_for_bundle_id(ops.user, KONBU_BUNDLE_ID, context.allocator)
		defer if len(resolved_release) > 0 { delete(resolved_release) }
		if decide_bundle_shadow(identity.bundle_path, resolved_release) == .Shadowed {
			msg := fmt.aprintf(
				"警告: %s がこのバンドル（%s）ではなく別のパス（%s）を指しています。古いコピーやビルド出力が残っていると macOS が別の Konbu.app を起動することがあります。\n",
				KONBU_BUNDLE_ID,
				normalize_bundle_path(identity.bundle_path),
				normalize_bundle_path(resolved_release),
			)
			defer delete(msg)
			setup_err(ops, msg)
		}
	}

	// Step 1: Ensure the installed Konbu.app is running (start with `open` if not).
	app_running := ops.is_app_running != nil && ops.is_app_running(ops.user, identity.bundle_path, parent_id)
	switch decide_app_launch(identity.bundle_path, app_running) {
	case .No_Bundle:
		// Step 2 (register_bundle) reports the missing bundle cleanly.
	case .Already_Running:
		setup_out(ops, "Konbu.app: 起動済み\n")
	case .Start_With_Open:
		setup_out(
			ops,
			"Konbu.app を起動します（初回は macOS の「Konbu はインターネットからダウンロードされたアプリケーションです」ダイアログが他のウィンドウの裏に出ることがあります。表示されたら「開く」を選んでください）…\n",
		)
		if ops.open_app == nil {
			msg := fmt.aprintf(
				"konbu setup: Konbu.app を起動できませんでした。次を実行し、初回ダイアログが出たら「開く」を選んでください: open %q\n",
				identity.bundle_path,
			)
			defer delete(msg)
			setup_err(ops, msg)
			return 1
		}
		open_ok, open_err := ops.open_app(ops.user, identity.bundle_path)
		if !open_ok {
			msg := fmt.aprintf(
				"konbu setup: open で Konbu.app を起動できませんでした（code=%d）。他のウィンドウの裏に macOS の「インターネットからダウンロードされたアプリケーションです」ダイアログが出ていないか確認し、次を実行してください: open %q\n",
				open_err,
				identity.bundle_path,
			)
			defer delete(msg)
			setup_err(ops, msg)
			return 1
		}
		if ops.is_app_running != nil && !ops.is_app_running(ops.user, identity.bundle_path, parent_id) {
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
	if ops.source_state != nil && ops.enable_source != nil {
		if ops.source_state(ops.user, parent_id) == .Disabled {
			if ok_p, err_p := ops.enable_source(ops.user, parent_id); !ok_p {
				msg := fmt.aprintf("konbu setup: macOS が Konbu 本体の有効化を拒否しました（code=%d）。\n", err_p)
				defer delete(msg)
				setup_err(ops, msg)
				write_system_settings_guidance(ops, "")
				return 1
			}
		}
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
		if ops.source_state == nil || ops.enable_source == nil {
			setup_err(ops, "konbu setup: TIS enable unavailable\n")
			write_system_settings_guidance(ops, tgt.label)
			return 1
		}
		st := ops.source_state(ops.user, tgt.id)
		act := decide_source_setup(st)
		switch act {
		case .Fail_Not_Listed:
			msg := fmt.aprintf("konbu setup: macOS の入力ソース一覧に「%s」が見つかりませんでした。\n", tgt.label)
			defer delete(msg)
			setup_err(ops, msg)
			write_system_settings_guidance(ops, tgt.label)
			return 1
		case .Request_Enable:
			ok_en, err_code := ops.enable_source(ops.user, tgt.id)
			if !ok_en {
				msg := fmt.aprintf("konbu setup: macOS が「%s」の有効化を拒否しました（code=%d）。\n", tgt.label, err_code)
				defer delete(msg)
				setup_err(ops, msg)
				write_system_settings_guidance(ops, tgt.label)
				return 1
			}
			// Do not claim the menu updated solely because TISEnableInputSource returned 0.
			line := fmt.aprintf("%s: macOS に有効化を要求しました（メニューへ反映されない場合はシステム設定から追加してください）\n", tgt.label)
			defer delete(line)
			setup_out(ops, line)
		case .Already_Listed_Enabled:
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

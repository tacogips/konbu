package konbu_ui

// All user-facing Japanese UI texts for `konbu-ui` (Settings, Keys, Models, Check, and Setup pages).
// Terminal/CLI flags and diagnostics in `main.odin` stay English.
// Product names, model identifiers, licence names, units, and file paths stay as they are.

import "base:runtime"
import "core:fmt"
import "core:strings"

import "konbu:correct"
import "konbu:dictfile"
import model_fetch "konbu:model/fetch"
import "konbu:settings"
import "konbu:setup"

// ---- Window & top bar -----------------------------------------------------------------

TEXT_WINDOW_TITLE            :: "Konbu"
TEXT_TAB_SETTINGS            :: "設定"
TEXT_TAB_KEYS                :: "キー"
TEXT_TAB_MODELS              :: "モデル"
TEXT_TAB_CHECK               :: "チェック"
TEXT_TAB_SETUP               :: "セットアップ"
TEXT_TOP_DOWNLOADING         :: "ダウンロード中…"

// ---- Settings page --------------------------------------------------------------------

TEXT_SETTINGS_BROKEN_BANNER  :: "settings.json が破損しているため既定値を表示しています（変更を保存するまで上書きしません）。"
TEXT_SETTINGS_LEGACY_FMT     :: "旧モデル %s は廃止されたため genmai-90M として読み込みました（保存するまで上書きしません）。"
TEXT_SETTINGS_BAD_CTX_BANNER :: "settings.json の context_range が無効なため既定値 80 を使用しています（保存するまで上書きしません）。"
TEXT_SETTINGS_BAD_KEYS_BANNER :: "settings.json の keys に無効な指定があるため該当操作は既定値を使用しています（保存するまで上書きしません）。"

TEXT_SETTINGS_LIVE_TITLE     :: "ライブ変換"
TEXT_SETTINGS_LIVE_SUB       :: "入力中にひらがなを自動で変換します（既定: オン）"
TEXT_ON                      :: "オン"
TEXT_OFF                     :: "オフ"

TEXT_SETTINGS_MODEL_TITLE    :: "モデル"
TEXT_SETTINGS_MODEL_SUB      :: "genmai-90M（既定）／genmai-310M（高精度・メモリ増）／なし"
TEXT_MODEL_NONE_BTN          :: "なし"

TEXT_SETTINGS_AUTODL_TITLE   :: "モデルの自動ダウンロード"
TEXT_SETTINGS_AUTODL_SUB     :: "未導入の選択モデルを自動取得（既定: オン）"

TEXT_SETTINGS_CTX_TITLE      :: "文脈の利用"
TEXT_SETTINGS_CTX_SUB        :: "カーソル前後の文章を変換に利用します"

TEXT_SETTINGS_CTX_RNG_TITLE  :: "文脈の範囲"
TEXT_SETTINGS_CTX_RNG_SUB    :: "前後の文字数（1〜200、既定 80）または「行全体」。数値指定では前は段落内、後は文末まで参照します。「行全体」は画面の折り返しではなく改行まで参照します。"
TEXT_SETTINGS_CTX_RNG_LINE   :: "行全体"
TEXT_SETTINGS_CTX_RNG_FMT    :: "%d文字/側"

TEXT_SETTINGS_PUNCT_TITLE    :: "句読点"

TEXT_SETTINGS_SPACE_EN_TITLE :: "英語のあとに空白を入れる"
TEXT_SETTINGS_SPACE_EN_SUB   :: "英単語を確定した直後に半角空白を1つ入れます（既定: オン）。記号のみ・日本語・URL・パス・メールアドレスのあとには入れません。"

TEXT_SETTINGS_PREDICT_TITLE  :: "入力予測"
TEXT_SETTINGS_PREDICT_SUB    :: "ユーザ辞書に一致する候補を入力中に薄い文字で即時表示します（Tab で確定、既定: オン）。入力内容は記録・学習しません。"

TEXT_SETTINGS_UD_TITLE       :: "ユーザ辞書"
TEXT_SETTINGS_UD_MACOS_FMT   :: "macOS ユーザ辞書: %d件（入力メニュー「ユーザ辞書を編集…」）"
TEXT_SETTINGS_UD_FILE_FMT    :: "辞書ファイル: %d件"
TEXT_SETTINGS_UD_FILE_ABSENT :: "辞書ファイル: 未作成（0件）"
TEXT_SETTINGS_UD_PATH_FMT    :: "場所: %s"
TEXT_SETTINGS_UD_REVEAL_BTN  :: "Finder で表示"
TEXT_STATUS_UD_REVEAL_FAILED :: "Finder で辞書ファイルを表示できませんでした"

TEXT_SETTINGS_LATIN_TITLE    :: "かな入力の英数キー"
TEXT_SETTINGS_LATIN_SUB      :: "かな入力で記録する英数字・記号の文字（既定: イベントの文字／US 配列はキーコードと Shift から取得）"
TEXT_SETTINGS_LATIN_EVENT    :: "イベントの文字"
TEXT_SETTINGS_LATIN_US       :: "US 配列"

TEXT_SETTINGS_CHOICES_TITLE         :: "よく選ぶ変換を優先する"
TEXT_SETTINGS_CHOICES_SUB           :: "文脈で決まらない同音語や表記で、手動で選んだ変換を優先します（既定: オン）。単語は端末固有の鍵で指紋化し、文章や文脈は保存しません。"
TEXT_SETTINGS_CHOICES_DELETE_BTN    :: "記録を削除…"
TEXT_SETTINGS_CHOICES_CONFIRM_MSG   :: "よく選ぶ変換の記録をすべて削除しますか？"
TEXT_SETTINGS_CHOICES_CONFIRM_BTN   :: "記録を削除"
TEXT_SETTINGS_CHOICES_DELETED       :: "変換の記録を削除しました"
TEXT_SETTINGS_CHOICES_DELETE_FAILED :: "変換の記録の削除に失敗しました"

TEXT_STATUS_LOADED           :: "設定を読み込みました"
TEXT_STATUS_LEGACY_AND_BAD   :: "旧モデルを genmai-90M に置き換え、無効な context_range を 80 に戻しました（未保存）"
TEXT_STATUS_LEGACY           :: "旧モデルを genmai-90M に置き換えました（未保存）"
TEXT_STATUS_BAD_CTX          :: "無効な context_range のため既定値 80 を使用中（未保存）"
TEXT_STATUS_BAD_KEYS         :: "無効な keys の項目を既定値で読み込みました（未保存）"
TEXT_STATUS_DEFAULTS         :: "既定値を使用中"
TEXT_STATUS_BROKEN           :: "settings.json が破損: 既定値を使用中（未上書き）"
TEXT_STATUS_SAVED            :: "settings.json に保存しました"
TEXT_STATUS_SAVE_FAILED      :: "settings.json の保存に失敗しました"

// ---- Keys page ------------------------------------------------------------------------

TEXT_KEYS_RESET_BTN          :: "初期設定に戻す"
TEXT_KEYS_CHANGE_BTN         :: "変更"
TEXT_KEYS_ADD_BTN            :: "追加"
TEXT_KEYS_REMOVE_BTN         :: "削除"
TEXT_KEYS_CANCEL_REC_BTN     :: "キャンセル"
TEXT_KEYS_UNBOUND            :: "未割り当て"
TEXT_KEYS_RECORD_PROMPT_FMT  :: "「%s」に割り当てるキーを押してください（Esc でキャンセル）。"
TEXT_KEYS_RECORD_CANCELLED   :: "キーの変更をキャンセルしました。"
TEXT_KEYS_RESET_DONE         :: "キー設定を初期設定に戻しました。"
TEXT_KEYS_REMOVED            :: "キー割り当てを削除しました。"
TEXT_KEYS_DUP_KONBU_FMT      :: "「%s」はすでに Konbu 内の「%s」で使われています。"
TEXT_KEYS_ERR_PLAIN          :: "修飾キーなしの文字・数字・記号キーは割り当てられません（Control・Option・Command と組み合わせてください）。"
TEXT_KEYS_ERR_RESERVED       :: "Return・Space・Escape・Backspace・矢印キーの基本機能は他の操作に割り当てられません。"
TEXT_KEYS_ERR_UNSUPPORTED    :: "このキーは割り当てに対応していません。"
TEXT_KEYS_ERR_FULL           :: "この操作にはこれ以上キーを追加できません（最大8件）。"
TEXT_KEYS_SYS_CONFLICT_60    :: "macOS「前の入力ソースを選択」と競合"
TEXT_KEYS_SYS_CONFLICT_61    :: "macOS「入力メニューの次のソースを選択」と競合"
TEXT_KEYS_SYS_CONFLICT_SAVED_FMT :: "保存しました（注意: %s は %s しています）。"
TEXT_KEYS_NOTE_BASIC         :: "Return・Space・Escape・Backspace・矢印キーは常に基本機能を保ちます。未変換中のキーは「範囲チェック」「確定を元に戻す」を除きアプリにそのまま渡されます。"
TEXT_KEYS_NOTE_OTHER_APPS    :: "ウィンドウマネージャーや Karabiner などの他アプリが Konbu より先にキーを受け取る場合があります。この画面で記録できないキーは settings.json の keys に直接記述できます。"

// ---- Models page ----------------------------------------------------------------------

TEXT_MODELS_MANIFEST_ERR     :: "モデル一覧を読み込めませんでした。"

TEXT_CLEAN_HEADER            :: "未使用のモデルファイル"
TEXT_CLEAN_SCAN_BTN          :: "未使用ファイルを整理…"
TEXT_CLEAN_CONFIRM_FMT       :: "未使用ファイル %d件（%s）を削除しますか？"
TEXT_CLEAN_MORE_FMT          :: "…他 %d件"
TEXT_CLEAN_SKIP_FMT          :: "%s を除外: %s"
TEXT_CLEAN_DELETE_BTN        :: "一覧のファイルを削除"
TEXT_CANCEL_BTN              :: "キャンセル"
TEXT_CLEAN_SCAN_ERR          :: "モデルファイルの確認に失敗しました。"
TEXT_CLEAN_NONE              :: "未使用のモデルファイルはありません。"
TEXT_CLEAN_NONE_WITH_SKIP    :: "未使用ファイルはありません（%s を除外: %s）。"
TEXT_CLEAN_CANCELLED         :: "整理をキャンセルしました。"
TEXT_CLEAN_DELETED_FMT       :: "未使用ファイル %d件（%s）を削除しました。"
TEXT_CLEAN_PARTIAL_FAIL_FMT  :: "%d件（%s）を削除、%d件の削除に失敗（%s: %s）。"
TEXT_CLEAN_FAILED            :: "整理に失敗しました。"

TEXT_BADGE_INSTALLED         :: "導入済み"
TEXT_BADGE_INVALID           :: "ファイル破損"
TEXT_BADGE_MISSING           :: "未導入"

TEXT_MODEL_SIZE_COMP_FMT     :: "サイズ: %s ダウンロード（%dファイル）、導入後 %s"
TEXT_MODEL_SIZE_RAW_FMT      :: "サイズ: %s（%d B、%dファイル）"
TEXT_MODEL_BASE_FMT          :: "ベースモデル: %s"
TEXT_MODEL_LICENCE_FMT       :: "ライセンス: %s"
TEXT_MODEL_SOURCE_FMT        :: "取得元: %s"
TEXT_MODEL_REPO_FMT          :: "リポジトリ: %s @ %s"

TEXT_BTN_DOWNLOAD            :: "ダウンロード"
TEXT_BTN_REDOWNLOAD          :: "再ダウンロード"
TEXT_BTN_DELETE              :: "削除"
TEXT_BTN_DELETE_CONFIRM      :: "削除を実行"
TEXT_BTN_BUSY                :: "処理中"

TEXT_MODEL_DELETE_PROMPT_FMT :: "%s を削除しますか？（このモデルは自動で再ダウンロードされなくなります）"
TEXT_MODEL_DELETED_FMT       :: "%s を削除しました（%s）。"
TEXT_MODEL_DELETE_FAIL_FMT   :: "%s の削除に失敗しました（%s）。"
TEXT_MODEL_EXT_RUNNING       :: "バックグラウンドでダウンロード中"

TEXT_DL_DONE_FMT             :: "導入完了（%d B、%d テンソル）"
TEXT_DL_ERROR_FMT            :: "エラー: %s"
TEXT_DL_CANCELLED            :: "ダウンロードをキャンセルしました"
TEXT_DL_THREAD_FAILED        :: "ダウンロード用スレッドを開始できませんでした"

// ---- Check page -----------------------------------------------------------------------

TEXT_CHECK_PASTE_BTN         :: "貼り付け"
TEXT_CHECK_RUN_BTN           :: "チェック"
TEXT_CHECK_CANCEL_BTN        :: "中止"
TEXT_CHECK_APPLY_ALL_BTN     :: "自動適用"
TEXT_CHECK_REVERT_BTN        :: "元に戻す"
TEXT_CHECK_COPY_BTN          :: "結果をコピー"
TEXT_CHECK_CLEAR_BTN         :: "クリア"

TEXT_CHECK_PLACEHOLDER       :: "日本語の文章を貼り付けるか入力し、「チェック」を押してください。"
TEXT_CHECK_EDITED            :: "文章が変更されました。もう一度「チェック」を押してください。"
TEXT_CHECK_EMPTY_PROMPT      :: "チェックする日本語の文章を入力してください。"
TEXT_CHECK_NO_MODEL          :: "モデルが利用できないためチェックできません。モデルを選択またはダウンロードしてください。"
TEXT_CHECK_DICT_ERR_FMT      :: "辞書を利用できません: %s"
TEXT_CHECK_OOM_START         :: "メモリ不足のためチェックを開始できませんでした。"
TEXT_CHECK_TOO_LONG          :: "文章が2,000文字の上限を超えています。"
TEXT_CHECK_BAD_DICT          :: "辞書を利用できないためチェックできません。"
TEXT_CHECK_START_FAILED      :: "この文章のチェックを開始できませんでした。"
TEXT_CHECK_PROGRESS_FMT      :: "確認中…（%d/%d区間）"
TEXT_CHECK_OOM_FINALIZE      :: "チェック失敗: メモリ不足です。"
TEXT_CHECK_NO_FINDINGS       :: "修正候補はありません。"
TEXT_CHECK_READY             :: "修正候補を確認できます。"

TEXT_CHECK_APPLY_BAD_IDX     :: "置換を中止しました: 候補番号が無効です。"
TEXT_CHECK_VERIFY_FAILED     :: "確認に失敗しました: 対象箇所の文章が変更されています。"
TEXT_CHECK_OOM_APPLY         :: "置換の適用中にメモリが不足しました。"
TEXT_CHECK_POST_VERIFY_FAIL  :: "置換後の確認に失敗しました。"
TEXT_CHECK_APPLIED_ONE       :: "選択した候補を適用しました。"
TEXT_CHECK_APPLIED_ALL       :: "確度の高い候補をすべて適用しました。"
TEXT_CHECK_REVERTED          :: "適用した候補を元に戻しました。"

TEXT_CHECK_COPY_EMPTY        :: "コピーする文章がありません。"
TEXT_CHECK_CLIP_UNAVAIL      :: "クリップボードを利用できません。"
TEXT_CHECK_COPY_FAILED       :: "クリップボードへのコピーに失敗しました。"
TEXT_CHECK_COPIED            :: "結果をクリップボードにコピーしました。"
TEXT_CHECK_PASTE_FAILED      :: "クリップボードの読み取りに失敗しました。"
TEXT_CHECK_PASTE_EMPTY       :: "クリップボードは空です。"
TEXT_CHECK_PASTE_BAD         :: "貼り付けできませんでした（文字数上限超過または不正な UTF-8）。"

TEXT_CHECK_GAIN_HIGH         :: "確度 高"
TEXT_CHECK_GAIN_MEDIUM       :: "確度 中"
TEXT_CHECK_GAIN_LOW          :: "確度 低"
TEXT_CHECK_BADGE_APPLIED     :: "適用済み"
TEXT_CHECK_BADGE_SKIPPED     :: "スキップ"
TEXT_CHECK_BADGE_AUTO        :: "自動適用可"
TEXT_CHECK_BADGE_SUGGEST     :: "提案"
TEXT_CHECK_APPLY_BTN         :: "適用"
TEXT_CHECK_READING_FMT       :: "読み: %s"
TEXT_CHECK_FINDING_HDR_FMT   :: "#%d  %s → %s（%s, +%.2f nats, %s）"

// ---- Setup page -----------------------------------------------------------------------

TEXT_SETUP_READING           :: "確認中…"
TEXT_SETUP_UNKNOWN           :: "状態を確認できませんでした"
TEXT_SETUP_NO_THREAD         :: "処理を開始できませんでした。設定ウィンドウを閉じて、もう一度開いてください。"

TEXT_SETUP_APP_TITLE         :: "Konbu 本体"
TEXT_SETUP_APP_RUNNING       :: "起動しています"
TEXT_SETUP_APP_STOPPED       :: "起動していません"
TEXT_SETUP_APP_NO_BUNDLE     :: "この設定ウィンドウは Konbu.app の中から開かれていません。インストールした Konbu の「konbu settings」で開き直してください。"
TEXT_SETUP_START_BTN         :: "起動"
TEXT_SETUP_APP_NOTE          :: "初めて起動するとき、macOS が一度だけ確認することがあります。確認の画面はほかのウィンドウの裏に出ることもあります。「開く」を選んでください。"
TEXT_SETUP_SHADOW_FMT        :: "別の場所にも Konbu.app があり、macOS がそちらを起動することがあります: %s　使わないほうを削除してください。"

TEXT_SETUP_SOURCES_TITLE     :: "入力ソース"
TEXT_SETUP_SOURCES_SUB       :: "使うものだけ追加してください。片方だけで使えます。"
TEXT_SETUP_ROMAJI            :: "Konbu romaji（ローマ字入力）"
TEXT_SETUP_KANA              :: "Konbu kana（かな入力）"
TEXT_SETUP_SOURCE_NOT_LISTED :: "未登録"
TEXT_SETUP_SOURCE_DISABLED   :: "登録済み・無効"
TEXT_SETUP_SOURCE_ENABLED    :: "有効（macOS の報告）"
TEXT_SETUP_SOURCE_UNKNOWN_NEXT :: "設定ウィンドウを閉じて、もう一度開いてください。"
TEXT_SETUP_ADD_BTN           :: "追加"
TEXT_SETUP_MENU_NOTE         :: "「有効」でも、メニューバーの入力メニューに出ないことがあります。そのときは次の手順で追加してください。"
TEXT_SETUP_MENU_STEP_1       :: "1. システム設定 → キーボード → テキスト入力 → 入力ソースの「編集…」を開く"
TEXT_SETUP_MENU_STEP_2       :: "2.「＋」→ 日本語 から、使う Konbu を追加する"
TEXT_SETUP_MENU_STEP_3       :: "3. すでに一覧にあるときは「−」で削除してから「＋」で追加し直す。「＋」の一覧にないときは、ログアウトしてログインし直す"
TEXT_SETUP_OPEN_BTN          :: "システム設定を開く"
TEXT_SETUP_SETTINGS_FAILED   :: "システム設定を開けませんでした。アップルメニューの「システム設定…」から開いてください。"

TEXT_SETUP_MODEL_FMT         :: "モデル: %s"
TEXT_SETUP_MODEL_NOTE        :: "ダウンロードが終わるまでは辞書だけで変換します。ほかのモデルは「設定」タブで選べます。"
TEXT_SETUP_MODEL_OTHER       :: "別のモデルをダウンロードしています。終わってからもう一度押してください。"
TEXT_SETUP_MODEL_NONE        :: "モデル: なし"
TEXT_SETUP_MODEL_NONE_STATE  :: "このままで使えます（辞書だけで変換します）"
TEXT_SETUP_MODEL_UNKNOWN     :: "モデル一覧にありません。Konbu を入れ直すか、「設定」タブで別のモデルを選んでください。"

TEXT_SETUP_DL_RETRY          :: "インターネット接続と空き容量を確認して、もう一度「ダウンロード」を押してください。"
TEXT_SETUP_DL_WAIT           :: "そのダウンロードが終わるまで待ってください。終わっても未導入なら、もう一度「ダウンロード」を押してください。"
TEXT_SETUP_DL_REINSTALL      :: "Konbu を入れ直してから、もう一度「ダウンロード」を押してください。"

// What to do after a failed download. `err` is the text of `model_fetch`.
@(private)
setup_download_next_step_ja :: proc(err: string) -> string {
	if err == "another download is already in progress" {
		return TEXT_SETUP_DL_WAIT
	}
	if err == "failed to start download thread" {
		return TEXT_SETUP_NO_THREAD
	}
	// The model list of this Konbu does not fit its program.
	for prefix in ([?]string{"model ", "unsupported adapter ", "manifest missing required "}) {
		if strings.has_prefix(err, prefix) {
			return TEXT_SETUP_DL_REINSTALL
		}
	}
	return TEXT_SETUP_DL_RETRY
}

// Why 起動 did not work, and the next step. Caller owns the result.
@(private)
setup_start_error_ja :: proc(res: setup.Start_Result, code: i32, allocator: runtime.Allocator) -> string {
	switch res {
	case .Open_Failed:
		return fmt.aprintf("起動できませんでした（コード %d）。ほかのウィンドウの裏に macOS の確認が出ていないか見て、もう一度「起動」を押してください。", code, allocator = allocator)
	case .No_Bundle:
		return strings.clone(TEXT_SETUP_APP_NO_BUNDLE, allocator)
	case .Unavailable:
		return strings.clone("起動できませんでした。Finder で「ホーム → ライブラリ → Input Methods」の Konbu.app を開いてください。", allocator)
	case .Started, .Already_Running, .Not_Seen:
	}
	return strings.clone("起動を確認できませんでした。ほかのウィンドウの裏に macOS の確認が出ていたら「開く」を選び、もう一度「起動」を押してください。", allocator)
}

// Why an input source is not enabled after 追加, and the next step. Caller owns the result.
@(private)
setup_source_error_ja :: proc(res: setup.Source_Result, code: i32, allocator: runtime.Allocator) -> string {
	switch res {
	case .Register_Failed:
		return fmt.aprintf("macOS に登録できませんでした（コード %d）。Konbu.app が「ホーム → ライブラリ → Input Methods」にあるか確認し、ログインし直してからもう一度「追加」を押してください。", code, allocator = allocator)
	case .Not_Listed:
		return strings.clone("登録しましたが、macOS の一覧にまだ出ていません。ログアウトしてログインし直し、もう一度「追加」を押してください。", allocator)
	case .Parent_Refused, .Refused:
		return fmt.aprintf("macOS が有効にすることを拒否しました（コード %d）。下の手順でシステム設定から追加してください。", code, allocator = allocator)
	case .Unavailable:
		return strings.clone("追加できませんでした。下の手順でシステム設定から追加してください。", allocator)
	case .Requested, .Already_Enabled:
	}
	return strings.clone("macOS に頼みましたが、まだ有効になっていません。変わらなければ、下の手順でシステム設定から追加してください。", allocator)
}

@(private)
stage_label_ja :: proc "contextless" (st: model_fetch.Stage) -> string {
	switch st {
	case .Idle:        return "待機中"
	case .Checking:    return "確認中"
	case .Downloading: return "ダウンロード中"
	case .Verifying:   return "SHA-256 検証中"
	case .Converting:  return "重みを変換中"
	case .Installing:  return "配置中"
	case .Done:        return "完了"
	case .Cancelled:   return "キャンセル"
	case .Failed:      return "失敗"
	}
	return "待機中"
}

@(private)
gain_level_text_ja :: proc "contextless" (lvl: correct.Gain_Level) -> string {
	switch lvl {
	case .High:   return TEXT_CHECK_GAIN_HIGH
	case .Medium: return TEXT_CHECK_GAIN_MEDIUM
	case .Low:    return TEXT_CHECK_GAIN_LOW
	}
	return TEXT_CHECK_GAIN_LOW
}

@(private)
clean_reason_label_ja :: proc "contextless" (r: model_fetch.Clean_Reason) -> string {
	switch r {
	case .Verified_Model_Source:
		return "検証済みモデルの元ファイル"
	case .Stale_Download_Leftover:
		return "中断されたダウンロードの残り"
	case .Retired_Model_File:
		return "廃止モデルのファイル"
	case .Named_Unused_Model_File:
		return "指定された未使用モデル"
	}
	return "未使用のモデルファイル"
}

@(private)
localize_clean_skip_reason :: proc "contextless" (reason: string) -> string {
	switch reason {
	case "source directory is a symlink":
		return "source がシンボリックリンク"
	case "directory is a symlink":
		return "シンボリックリンク"
	case "download in progress":
		return "ダウンロード中"
	case "model is currently open":
		return "使用中のモデル"
	case "konbu.weights is a symlink; keeping sources":
		return "konbu.weights がシンボリックリンクのため元ファイルを保持"
	case "konbu.weights missing; keeping sources":
		return "konbu.weights 未配置のため元ファイルを保持"
	case "konbu.weights failed verification; keeping sources":
		return "konbu.weights 未検証のため元ファイルを保持"
	}
	return reason
}

@(private)
localize_clean_error :: proc(err: string, allocator: runtime.Allocator) -> string {
	switch err {
	case "":
		return strings.clone("", allocator)
	case "invalid models directory":
		return strings.clone("モデルディレクトリが無効です", allocator)
	case "out of memory":
		return strings.clone("メモリ不足です", allocator)
	case "path escapes models directory":
		return strings.clone("モデルディレクトリ外のパスです", allocator)
	case "invalid model name":
		return strings.clone("モデル名が無効です", allocator)
	case "models directory missing or symlink":
		return strings.clone("モデルディレクトリがないかシンボリックリンクです", allocator)
	case "model directory missing or symlink":
		return strings.clone("モデルディレクトリがないかシンボリックリンクです", allocator)
	case "parent directory missing or symlink":
		return strings.clone("親ディレクトリがないかシンボリックリンクです", allocator)
	case "download in progress":
		return strings.clone("ダウンロード中です", allocator)
	case "refusing to follow symlink":
		return strings.clone("シンボリックリンクは削除しません", allocator)
	case "file no longer exists":
		return strings.clone("ファイルが既に存在しません", allocator)
	case "expected directory":
		return strings.clone("ディレクトリではありません", allocator)
	case "not a regular file":
		return strings.clone("通常ファイルではありません", allocator)
	case "model is currently open":
		return strings.clone("使用中のモデルです", allocator)
	case "invalid clean plan":
		return strings.clone("整理計画が無効です", allocator)
	case "skipped because an earlier deletion for this model failed":
		return strings.clone("同一モデルの別ファイルの削除に失敗したため中断しました", allocator)
	}
	if strings.has_prefix(err, "cannot load model manifest ") {
		path := err[len("cannot load model manifest "):]
		return fmt.aprintf("モデル一覧を読み込めません: %s", path, allocator = allocator)
	}
	if strings.has_prefix(err, "refusing to follow symlinked models directory: ") {
		path := err[len("refusing to follow symlinked models directory: "):]
		return fmt.aprintf("モデルディレクトリがシンボリックリンクのため削除しません: %s", path, allocator = allocator)
	}
	if strings.has_prefix(err, "models path is not a directory: ") {
		path := err[len("models path is not a directory: "):]
		return fmt.aprintf("モデルパスがディレクトリではありません: %s", path, allocator = allocator)
	}
	if strings.has_prefix(err, "invalid model name ") {
		rest := err[len("invalid model name "):]
		return fmt.aprintf("モデル名が無効です: %s", rest, allocator = allocator)
	}
	if strings.has_prefix(err, "refusing to delete chosen model ") {
		rest := err[len("refusing to delete chosen model "):]
		name := strings.trim_suffix(rest, "; switch model in settings first")
		return fmt.aprintf("選択中のモデル %s は削除できません（先に設定で切り替えてください）", name, allocator = allocator)
	}
	if strings.has_prefix(err, "unknown model ") {
		rest := err[len("unknown model "):]
		name := strings.trim_suffix(rest, " (not in manifest or retired list)")
		return fmt.aprintf("不明なモデルです: %s", name, allocator = allocator)
	}
	if strings.has_prefix(err, "rmdir failed: ") {
		code := err[len("rmdir failed: "):]
		return fmt.aprintf("ディレクトリの削除に失敗しました（%s）", code, allocator = allocator)
	}
	if strings.has_prefix(err, "unlink failed: ") {
		code := err[len("unlink failed: "):]
		return fmt.aprintf("ファイルの削除に失敗しました（%s）", code, allocator = allocator)
	}
	if strings.has_prefix(err, "cannot open weights for lock check: ") {
		code := err[len("cannot open weights for lock check: "):]
		return fmt.aprintf("重みファイルのロック確認に失敗しました（%s）", code, allocator = allocator)
	}
	return strings.clone(err, allocator)
}

@(private = "file")
localize_staging_error :: proc(err: string, allocator: runtime.Allocator) -> string {
	switch err {
	case "out of memory":
		return strings.clone("メモリ不足です", allocator)
	case "posix_spawn_file_actions_init failed",
	     "posix_spawn_file_actions_adddup2 failed",
	     "posix_spawnattr_init failed",
	     "posix_spawnattr_setflags failed":
		return fmt.aprintf("ダウンロードプロセスの起動準備に失敗しました（%s）", err, allocator = allocator)
	}
	if strings.has_prefix(err, "curl start error: ") {
		code := err[len("curl start error: "):]
		return fmt.aprintf("curl を起動できませんでした（%s）", code, allocator = allocator)
	}
	if strings.has_prefix(err, "curl wait error: ") {
		code := err[len("curl wait error: "):]
		return fmt.aprintf("curl の待機に失敗しました（%s）", code, allocator = allocator)
	}
	if strings.has_prefix(err, "cannot create staging file ") {
		path := err[len("cannot create staging file "):]
		return fmt.aprintf("一時ファイルを作成できません: %s", path, allocator = allocator)
	}
	if strings.has_prefix(err, "pipe error: ") {
		code := err[len("pipe error: "):]
		return fmt.aprintf("パイプの作成に失敗しました（%s）", code, allocator = allocator)
	}
	if strings.has_prefix(err, "download stalled ") {
		rest := err[len("download stalled "):]
		return fmt.aprintf("ダウンロードがタイムアウトしました（通信停止: %s）", rest, allocator = allocator)
	}
	if strings.has_prefix(err, "poll error during download of ") {
		fname := err[len("poll error during download of "):]
		return fmt.aprintf("%s のダウンロード中に待機エラーが発生しました", fname, allocator = allocator)
	}
	if strings.has_prefix(err, "read error during download of ") {
		fname := err[len("read error during download of "):]
		return fmt.aprintf("%s のダウンロード中に読み取りエラーが発生しました", fname, allocator = allocator)
	}
	if strings.has_prefix(err, "download exceeded expected size ") {
		rest := err[len("download exceeded expected size "):]
		return fmt.aprintf("ダウンロードサイズが想定を超えました（%s）", rest, allocator = allocator)
	}
	if strings.has_prefix(err, "disk write failed for ") {
		fname := err[len("disk write failed for "):]
		return fmt.aprintf("ディスクへの書き込みに失敗しました（%s）", fname, allocator = allocator)
	}
	if strings.has_prefix(err, "curl killed by signal ") {
		rest := err[len("curl killed by signal "):]
		return fmt.aprintf("curl がシグナルで終了しました（signal %s）", rest, allocator = allocator)
	}
	if strings.has_prefix(err, "curl exit ") {
		rest := err[len("curl exit "):]
		return fmt.aprintf("curl がエラー終了しました（exit %s）", rest, allocator = allocator)
	}
	if strings.has_prefix(err, "failed closing staged file ") {
		fname := err[len("failed closing staged file "):]
		return fmt.aprintf("一時ファイル %s のクローズに失敗しました", fname, allocator = allocator)
	}
	return strings.clone(err, allocator)
}

@(private)
localize_download_error :: proc(err: string, allocator: runtime.Allocator) -> string {
	if len(err) == 0 {
		return strings.clone("不明なエラー", allocator)
	}
	if err == "cancelled" || err == "Download cancelled" {
		return strings.clone(TEXT_DL_CANCELLED, allocator)
	}
	if err == "failed to start download thread" {
		return strings.clone(TEXT_DL_THREAD_FAILED, allocator)
	}
	if err == "out of memory" || err == "out of memory allocating verified paths" {
		return strings.clone("メモリ不足です", allocator)
	}
	if err == "another download is already in progress" {
		return strings.clone("別のプロセスでダウンロードが進行中です", allocator)
	}
	if strings.has_prefix(err, "download failed for ") {
		rest := err[len("download failed for "):]
		if sep := strings.index(rest, ": "); sep > 0 {
			fname := rest[:sep]
			detail := rest[sep + 2:]
			detail_ja := localize_staging_error(detail, allocator)
			defer delete(detail_ja, allocator)
			return fmt.aprintf("%s のダウンロードに失敗しました（%s）", fname, detail_ja, allocator = allocator)
		}
		return fmt.aprintf("ダウンロードに失敗しました（%s）", rest, allocator = allocator)
	}
	if strings.has_prefix(err, "model ") {
		if sep := strings.index(err, " not found in "); sep > len("model ") {
			mname := err[len("model "):sep]
			mpath := err[sep + len(" not found in "):]
			return fmt.aprintf("モデル %s が %s に見つかりません", mname, mpath, allocator = allocator)
		}
	}
	if strings.has_prefix(err, "unsupported adapter ") {
		if sep := strings.index(err, " for "); sep > len("unsupported adapter ") {
			adp := err[len("unsupported adapter "):sep]
			mname := err[sep + len(" for "):]
			return fmt.aprintf("未対応のアダプター %s（%s）", adp, mname, allocator = allocator)
		}
	}
	if strings.has_prefix(err, "cannot create model directory ") {
		path := err[len("cannot create model directory "):]
		return fmt.aprintf("モデルディレクトリを作成できません: %s", path, allocator = allocator)
	}
	if strings.has_prefix(err, "cannot create staging dir in ") {
		path := err[len("cannot create staging dir in "):]
		return fmt.aprintf("一時作業ディレクトリを作成できません: %s", path, allocator = allocator)
	}
	if strings.has_prefix(err, "size or SHA-256 mismatch for ") {
		fname := err[len("size or SHA-256 mismatch for "):]
		return fmt.aprintf("%s のサイズまたは SHA-256 が一致しません", fname, allocator = allocator)
	}
	if strings.has_prefix(err, "failed moving verified source ") {
		rest := err[len("failed moving verified source "):]
		fname := strings.trim_suffix(rest, " into place")
		return fmt.aprintf("検証済みファイル %s の配置に失敗しました", fname, allocator = allocator)
	}
	if strings.has_prefix(err, "failed atomically renaming konbu.weights into ") {
		path := err[len("failed atomically renaming konbu.weights into "):]
		return fmt.aprintf("konbu.weights を %s に配置できませんでした", path, allocator = allocator)
	}
	if strings.has_prefix(err, "manifest missing required ") {
		rest := err[len("manifest missing required "):]
		return fmt.aprintf("モデル一覧に必要なファイルが不足しています（%s）", rest, allocator = allocator)
	}
	if strings.has_prefix(err, "cannot read config.json: ") {
		code := err[len("cannot read config.json: "):]
		return fmt.aprintf("config.json を読み込めません（%s）", code, allocator = allocator)
	}
	if err == "invalid gpt2 config.json" {
		return strings.clone("config.json の形式が不正です", allocator)
	}
	if strings.has_prefix(err, "cannot read tokenizer.json: ") {
		code := err[len("cannot read tokenizer.json: "):]
		return fmt.aprintf("tokenizer.json を読み込めません（%s）", code, allocator = allocator)
	}
	if err == "failed to compile tokenizer from tokenizer.json" {
		return strings.clone("tokenizer.json のコンパイルに失敗しました", allocator)
	}
	if strings.has_prefix(err, "converted gpt2 weights failed metadata inspection: ") {
		code := err[len("converted gpt2 weights failed metadata inspection: "):]
		return fmt.aprintf("変換後の重みファイルのメタデータ検証に失敗しました（%s）", code, allocator = allocator)
	}
	if strings.has_prefix(err, "converted gpt2 weights failed verification open: ") {
		code := err[len("converted gpt2 weights failed verification open: "):]
		return fmt.aprintf("変換後の重みファイルの検証オープンに失敗しました（%s）", code, allocator = allocator)
	}
	if strings.contains(err, "download stalled") {
		return strings.clone("ダウンロードがタイムアウトしました（通信停止）", allocator)
	}
	if strings.contains(err, "exceeded expected size") {
		return strings.clone("ダウンロードサイズが想定を超えました", allocator)
	}
	if strings.contains(err, "disk write failed") {
		return strings.clone("ディスクへの書き込みに失敗しました", allocator)
	}
	return localize_staging_error(err, allocator)
}

@(private)
dict_error_label_ja :: proc "contextless" (err: dictfile.Error) -> string {
	switch err {
	case .None:
		return "正常"
	case .Bad_Path:
		return "辞書パスが無効です"
	case .Open_Failed:
		return "辞書ファイルを開けません"
	case .Stat_Failed:
		return "辞書ファイル情報を取得できません"
	case .Map_Failed:
		return "辞書ファイルを読み込めません"
	case .Bad_Magic:
		return "konbu.dict 形式ではありません"
	case .Old_Version:
		return "旧形式（v1/v2）の辞書ファイルです。konbu.dict を再生成してください"
	case .Bad_Version:
		return "未対応の辞書バージョンです"
	case .Bad_Header:
		return "辞書ヘッダーが破損しています"
	case .Truncated:
		return "辞書ファイルが不完全です"
	case .Bad_Alignment:
		return "辞書セクションの配置が不正です"
	case .Bad_Section:
		return "辞書セクションが破損しています"
	case .Bad_Bounds:
		return "辞書データの範囲が不正です"
	}
	return "辞書ファイルエラー"
}

@(private)
key_action_label_ja :: proc "contextless" (act: settings.Key_Action) -> string {
	switch act {
	case .Next_Candidate:  return "次の候補"
	case .Prev_Candidate:  return "前の候補"
	case .Open_Candidates: return "候補を開く"
	case .Word_Left:       return "左の文節へ"
	case .Word_Right:      return "右の文節へ"
	case .Shrink_Word:     return "文節を縮める"
	case .Extend_Word:     return "文節を伸ばす"
	case .Erase:           return "1文字消す"
	case .Cancel:          return "取り消し"
	case .Take_Prediction: return "予測を採用"
	case .Range_Check:     return "範囲チェック"
	case .Undo:            return "確定を元に戻す"
	}
	return ""
}

@(private)
key_action_desc_ja :: proc "contextless" (act: settings.Key_Action) -> string {
	switch act {
	case .Take_Prediction: return "表示中の予測候補を採用して確定"
	case .Range_Check:     return "未変換中でも有効"
	case .Undo:            return "確定直後に未変換中でも有効"
	case .Next_Candidate, .Prev_Candidate, .Open_Candidates,
	     .Word_Left, .Word_Right, .Shrink_Word, .Extend_Word,
	     .Erase, .Cancel:
		return ""
	}
	return ""
}

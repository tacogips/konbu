package imk

// All user-facing Japanese UI texts for package `imk`:
// input method menu items, model status labels, candidate annotations,
// and range-correction panel notices, key hints, progress, and failure reasons.

import "core:strings"
import "konbu:correct"
import "konbu:engine"

// ---- Input method menu ----------------------------------------------------------------

TEXT_MENU_TITLE                :: "Konbu"
TEXT_MENU_DICT_UNAVAILABLE     :: "辞書を読み込めません（かな入力のみ）"
TEXT_MENU_SETTINGS_BROKEN      :: "設定ファイルが破損（既定値を使用）"
TEXT_MENU_SETTINGS_BAD_CTX_RNG :: "設定の context_range が無効（80を使用）"
TEXT_MENU_SETTINGS_BAD_KEYS    :: "設定の keys に無効な項目あり（該当操作は既定値）"
TEXT_MENU_MODE_ROMAJI          :: "日本語 – ローマ字"
TEXT_MENU_MODE_KANA            :: "日本語 – かな"
TEXT_MENU_MODE_ROMAN           :: "英数"
TEXT_MENU_LIVE_CONVERSION      :: "ライブ変換"
TEXT_MENU_COMMIT_COMPOSITION   :: "変換を確定"
TEXT_MENU_CHECK_SELECTION      :: "選択範囲をチェック"
TEXT_MENU_OPEN_CHECK           :: "文章をチェック…"
TEXT_MENU_OPEN_SETTINGS        :: "設定…"

TEXT_MODEL_OFF                 :: "モデル: オフ（辞書のみ）"
TEXT_MODEL_MISSING_UNNAMED     :: "モデル: 未導入（辞書のみ）"
TEXT_MODEL_ERROR_UNNAMED       :: "モデル: 利用不可（辞書のみ）"
TEXT_MODEL_LOADING_UNNAMED     :: "モデル: 読み込み中…"
TEXT_MODEL_READY_UNNAMED       :: "モデル: 準備完了"
TEXT_MODEL_PREFIX              :: "モデル: "
TEXT_MODEL_MISSING_SUFFIX      :: " 未導入（辞書のみ）"
TEXT_MODEL_ERROR_SUFFIX        :: " 利用不可（辞書のみ）"
TEXT_MODEL_LOADING_SUFFIX      :: "（読み込み中）"
TEXT_MODEL_READY_SUFFIX        :: "（準備完了）"
TEXT_MODEL_DOWNLOADING_MID     :: " ダウンロード中 "
TEXT_MODEL_WAIT_EXPENSIVE      :: " 回線待機中（従量制）"
TEXT_MODEL_WAIT_CONSTRAINED    :: " 回線待機中（省データ）"
TEXT_MODEL_WAIT_OFFLINE        :: " 回線待機中（オフライン）"
TEXT_MODEL_WAIT_DISK           :: " 空き容量不足（2 GB 以上必要）"
TEXT_MODEL_FAIL_MID            :: " ダウンロード失敗（"
TEXT_MODEL_FAIL_SUFFIX         :: "）"

// ---- Correction panel -----------------------------------------------------------------

TEXT_FIX_KEY_HINT              :: "Return:適用  a:自動適用  z:元に戻す  Esc:閉じる"
TEXT_FIX_KEY_HINT_CHECKING     :: "Esc: 中止"
TEXT_FIX_KEY_HINT_NOTICE       :: "Esc: 閉じる"

TEXT_FIX_GAIN_HIGH             :: "確度 高"
TEXT_FIX_GAIN_MEDIUM           :: "確度 中"
TEXT_FIX_GAIN_LOW              :: "確度 低"
TEXT_FIX_APPLIED               :: "適用済み"
TEXT_FIX_SKIPPED               :: "スキップ"

TEXT_FIX_CHECKING_PREFIX       :: "確認中 "
TEXT_FIX_CHECKING_SUFFIX       :: "区間…"

TEXT_FIX_NO_DICT               :: "辞書がないため確認できません"
TEXT_FIX_NO_DOC_ACCESS         :: "このアプリでは文書を読み取れません"
TEXT_FIX_READ_FAILED           :: "選択範囲を安全に読み取れませんでした"
TEXT_FIX_NO_MODEL              :: "モデルがないため確認できません"
TEXT_FIX_TOO_LONG              :: "選択範囲が2,000文字を超えています"
TEXT_FIX_START_FAILED          :: "確認を開始できませんでした"
TEXT_FIX_NO_FINDINGS_FALLBACK  :: "修正候補なし（0文字を除外）"
TEXT_FIX_NO_ELIGIBLE           :: "確度の高い候補がないため自動適用しません"
TEXT_FIX_ALL_ELIGIBLE_DONE     :: "未適用の自動適用候補はありません"

TEXT_FIX_FAIL_REPLACE_PREFIX   :: "候補"
TEXT_FIX_FAIL_REPLACE_MID      :: "の置換に失敗（"
TEXT_FIX_FAIL_REVERT_MID       :: "の復元に失敗（"
TEXT_FIX_FAIL_SUFFIX           :: "）"

TEXT_FIX_REASON_INVALID_INDEX  :: "候補番号が無効"
TEXT_FIX_REASON_READBACK       :: "文章が変更されたか読み取りに失敗"
TEXT_FIX_REASON_OOM            :: "メモリ不足"
TEXT_FIX_REASON_RANGE_SHIFT    :: "位置の更新に失敗"

@(private = "package")
seg_cand_annotation :: proc "contextless" (kind: engine.Seg_Candidate_Kind) -> string {
	switch kind {
	case .Homophone:
		return ""
	case .Hiragana:
		return "ひらがな"
	case .Fullwidth_Katakana:
		return "カタカナ"
	case .Halfwidth_Katakana:
		return "半角カナ"
	case .Fullwidth_Ascii:
		return "全角英数"
	case .Halfwidth_Ascii:
		return "半角英数"
	case .Kanji_Digits, .Kanji_Numeral:
		return "漢数字"
	case .Symbol:
		return "記号"
	case .Single_Kanji:
		return "単漢字"
	case .User_Dict:
		return "ユーザ辞書"
	}
	return ""
}

@(private = "package")
gain_level_label :: proc "contextless" (lvl: correct.Gain_Level) -> string {
	switch lvl {
	case .High:
		return TEXT_FIX_GAIN_HIGH
	case .Medium:
		return TEXT_FIX_GAIN_MEDIUM
	case .Low:
		return TEXT_FIX_GAIN_LOW
	}
	return TEXT_FIX_GAIN_LOW
}

@(private = "package")
replace_status_reason :: proc "contextless" (s: Replace_Status) -> string {
	switch s {
	case .Ok:
		return "完了"
	case .No_Document_Access:
		return "文書アクセス不可"
	case .Invalid_Range:
		return "範囲が無効"
	case .Pre_Read_Failed:
		return "置換前の読み取りに失敗"
	case .Pre_Text_Mismatch:
		return "元の文章が変更されました"
	case .Insert_Failed:
		return "挿入に失敗"
	case .Post_Read_Failed:
		return "置換後の確認に失敗"
	case .Post_Text_Mismatch:
		return "置換範囲が反映されませんでした"
	}
	return "置換に失敗"
}

@(private = "package")
download_fail_reason_ja :: proc "contextless" (r: Download_Fail_Reason) -> string {
	switch r {
	case .Network:   return "通信エラー"
	case .Timeout:   return "タイムアウト"
	case .Verify:    return "検証エラー"
	case .Disk:      return "容量不足"
	case .Convert:   return "変換エラー"
	case .Not_Found: return "モデル不明"
	case .Spawn:     return "起動失敗"
	case .None, .Unknown:
		return "エラー"
	}
	return "エラー"
}

@(private = "file")
append_bytes_buf :: proc "contextless" (dst: []u8, pos: ^int, src: string) {
	n := min(len(src), len(dst) - pos^)
	if n > 0 {
		copy(dst[pos^:pos^ + n], transmute([]u8)src[:n])
		pos^ += n
	}
}

@(private = "file")
append_uint_buf :: proc "contextless" (dst: []u8, pos: ^int, v: int) {
	val := max(v, 0)
	if val == 0 {
		append_bytes_buf(dst, pos, "0")
		return
	}
	tmp: [16]u8
	i := 0
	for val > 0 && i < len(tmp) {
		tmp[i] = u8('0' + (val % 10))
		val /= 10
		i += 1
	}
	for j := i - 1; j >= 0; j -= 1 {
		if pos^ < len(dst) {
			dst[pos^] = tmp[j]
			pos^ += 1
		}
	}
}

// Pure formatter for the input method menu's model status line (table-testable).
format_model_menu_label :: proc "contextless" (
	state: Model_Menu_State,
	model_name: string,
	dl_phase: Auto_Download_Phase,
	dl_percent: int,
	dl_net: Network_State,
	dl_fail: Download_Fail_Reason,
	buf: []u8,
) -> string {
	// Ready, Loading, and Off (model=none) always take precedence over download status.
	switch state {
	case .Off:
		if len(model_name) == 0 {
			return TEXT_MODEL_OFF
		}
	case .Loading:
		if len(model_name) == 0 {
			return TEXT_MODEL_LOADING_UNNAMED
		}
		pos := 0
		append_bytes_buf(buf, &pos, TEXT_MODEL_PREFIX)
		append_bytes_buf(buf, &pos, model_name)
		append_bytes_buf(buf, &pos, TEXT_MODEL_LOADING_SUFFIX)
		return string(buf[:pos])
	case .Ready:
		if len(model_name) == 0 {
			return TEXT_MODEL_READY_UNNAMED
		}
		pos := 0
		append_bytes_buf(buf, &pos, TEXT_MODEL_PREFIX)
		append_bytes_buf(buf, &pos, model_name)
		append_bytes_buf(buf, &pos, TEXT_MODEL_READY_SUFFIX)
		return string(buf[:pos])
	case .Missing, .Error:
	}

	// When a model is selected and not yet ready, show live auto-download state if active.
	if len(model_name) > 0 && dl_phase != .Idle {
		pos := 0
		append_bytes_buf(buf, &pos, TEXT_MODEL_PREFIX)
		append_bytes_buf(buf, &pos, model_name)
		switch dl_phase {
		case .Idle:
		case .Downloading:
			append_bytes_buf(buf, &pos, TEXT_MODEL_DOWNLOADING_MID)
			append_uint_buf(buf, &pos, clamp(dl_percent, 0, 100))
			append_bytes_buf(buf, &pos, "%")
		case .Waiting_Network:
			switch dl_net {
			case .Expensive:
				append_bytes_buf(buf, &pos, TEXT_MODEL_WAIT_EXPENSIVE)
			case .Constrained:
				append_bytes_buf(buf, &pos, TEXT_MODEL_WAIT_CONSTRAINED)
			case .Offline, .Unknown, .Ok:
				append_bytes_buf(buf, &pos, TEXT_MODEL_WAIT_OFFLINE)
			}
		case .Waiting_Disk:
			append_bytes_buf(buf, &pos, TEXT_MODEL_WAIT_DISK)
		case .Failed:
			append_bytes_buf(buf, &pos, TEXT_MODEL_FAIL_MID)
			append_bytes_buf(buf, &pos, download_fail_reason_ja(dl_fail))
			append_bytes_buf(buf, &pos, TEXT_MODEL_FAIL_SUFFIX)
		}
		return string(buf[:pos])
	}

	switch state {
	case .Off:
		return TEXT_MODEL_OFF
	case .Missing:
		if len(model_name) == 0 {
			return TEXT_MODEL_MISSING_UNNAMED
		}
		pos := 0
		append_bytes_buf(buf, &pos, TEXT_MODEL_PREFIX)
		append_bytes_buf(buf, &pos, model_name)
		append_bytes_buf(buf, &pos, TEXT_MODEL_MISSING_SUFFIX)
		return string(buf[:pos])
	case .Error:
		if len(model_name) == 0 {
			return TEXT_MODEL_ERROR_UNNAMED
		}
		pos := 0
		append_bytes_buf(buf, &pos, TEXT_MODEL_PREFIX)
		append_bytes_buf(buf, &pos, model_name)
		append_bytes_buf(buf, &pos, TEXT_MODEL_ERROR_SUFFIX)
		return string(buf[:pos])
	case .Loading, .Ready:
	}
	return TEXT_MODEL_OFF
}

@(private = "package")
format_model_status_label :: proc(st: ^Session_Table, buf: []u8) -> string {
	if st == nil {
		return TEXT_MODEL_OFF
	}
	dl_phase, dl_pct, dl_net, dl_fail := auto_download_menu_info(st)
	name := st.model_name if len(st.model_name) > 0 else st.configured_model_name
	return format_model_menu_label(st.model_state, name, dl_phase, dl_pct, dl_net, dl_fail, buf)
}

@(private = "package")
write_fix_progress_text :: proc(b: ^strings.Builder, done_parts, total_parts: u64) {
	strings.write_string(b, TEXT_FIX_CHECKING_PREFIX)
	write_u64_dec_text(b, done_parts)
	strings.write_byte(b, '/')
	write_u64_dec_text(b, total_parts)
	strings.write_string(b, TEXT_FIX_CHECKING_SUFFIX)
}

@(private = "package")
write_fix_failure_text :: proc(b: ^strings.Builder, idx: int, is_revert: bool, reason: string) {
	strings.write_string(b, TEXT_FIX_FAIL_REPLACE_PREFIX)
	write_u64_dec_text(b, u64(idx + 1))
	strings.write_string(b, TEXT_FIX_FAIL_REVERT_MID if is_revert else TEXT_FIX_FAIL_REPLACE_MID)
	strings.write_string(b, reason)
	strings.write_string(b, TEXT_FIX_FAIL_SUFFIX)
}

@(private = "file")
write_u64_dec_text :: proc(b: ^strings.Builder, v: u64) {
	if v == 0 {
		strings.write_byte(b, '0')
		return
	}
	buf: [24]u8
	n := v
	i := 0
	for n > 0 && i < len(buf) {
		buf[i] = u8('0' + (n % 10))
		n /= 10
		i += 1
	}
	for j := i - 1; j >= 0; j -= 1 {
		strings.write_byte(b, buf[j])
	}
}

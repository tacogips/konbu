package correct

// User-facing Japanese UI texts for range correction status summaries.
// Terminal/CLI output (`status_message` in `scored.odin`) stays English.

import "base:runtime"
import "core:strings"

TEXT_UI_NO_MODEL          :: "モデルがないため確認できません"
TEXT_UI_CUT_NO_FINDINGS   :: "確認を中断（"
TEXT_UI_CUT_WITH_FINDINGS :: "中断: "
TEXT_UI_INCOMPLETE_PREFIX :: "未完了: "
TEXT_UI_INCOMPLETE_NONE   :: "候補なし（"
TEXT_UI_NO_FINDINGS_HEAD  :: "修正候補なし（"
TEXT_UI_NO_FINDINGS_TAIL  :: "文字を除外）"
TEXT_UI_FINDINGS_SUFFIX   :: "件の候補（"
TEXT_UI_PARTS_CHECKED     :: "区間を確認"
TEXT_UI_DETAIL_PARTIAL    :: "区間一部"
TEXT_UI_DETAIL_FAILED     :: "件失敗"
TEXT_UI_DETAIL_OVER_LIMIT :: "区間上限超過"

@(private = "file")
write_int_ja :: proc(b: ^strings.Builder, v: int) {
	if v == 0 {
		strings.write_byte(b, '0')
		return
	}
	n := v
	if n < 0 {
		strings.write_byte(b, '-')
		n = -n
	}
	buf: [24]u8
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

@(private = "file")
append_incomplete_details_ja :: proc(b: ^strings.Builder, stats: Check_Stats) {
	if stats.parts_partial > 0 {
		strings.write_string(b, "、")
		write_int_ja(b, int(stats.parts_partial))
		strings.write_string(b, TEXT_UI_DETAIL_PARTIAL)
	}
	if stats.batches_failed > 0 {
		strings.write_string(b, "、")
		write_int_ja(b, int(stats.batches_failed))
		strings.write_string(b, TEXT_UI_DETAIL_FAILED)
	}
	if stats.parts_skipped_tokens > 0 {
		strings.write_string(b, "、")
		write_int_ja(b, int(stats.parts_skipped_tokens))
		strings.write_string(b, TEXT_UI_DETAIL_OVER_LIMIT)
	}
}

// Japanese UI status summary for the correction panel and konbu-ui Check page.
// Example: "1件の候補（2/2区間を確認）".
ui_status_message :: proc(stats: Check_Stats, finding_count: int, allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	if stats.no_model {
		return strings.clone(TEXT_UI_NO_MODEL, allocator)
	}
	b: strings.Builder
	if _, err := strings.builder_init(&b, allocator); err != nil {
		return "", err
	}
	defer strings.builder_destroy(&b)

	if stats.cut {
		if finding_count == 0 {
			strings.write_string(&b, TEXT_UI_CUT_NO_FINDINGS)
		} else {
			strings.write_string(&b, TEXT_UI_CUT_WITH_FINDINGS)
			write_int_ja(&b, finding_count)
			strings.write_string(&b, TEXT_UI_FINDINGS_SUFFIX)
		}
		write_int_ja(&b, int(stats.parts_checked))
		strings.write_byte(&b, '/')
		write_int_ja(&b, int(stats.parts_total))
		strings.write_string(&b, TEXT_UI_PARTS_CHECKED)
		append_incomplete_details_ja(&b, stats)
		strings.write_string(&b, "）")
	} else if check_is_incomplete(stats) {
		strings.write_string(&b, TEXT_UI_INCOMPLETE_PREFIX)
		if finding_count == 0 {
			strings.write_string(&b, TEXT_UI_INCOMPLETE_NONE)
		} else {
			write_int_ja(&b, finding_count)
			strings.write_string(&b, TEXT_UI_FINDINGS_SUFFIX)
		}
		write_int_ja(&b, int(stats.parts_checked))
		strings.write_byte(&b, '/')
		write_int_ja(&b, int(stats.parts_total))
		strings.write_string(&b, TEXT_UI_PARTS_CHECKED)
		append_incomplete_details_ja(&b, stats)
		strings.write_string(&b, "）")
	} else if finding_count == 0 {
		strings.write_string(&b, TEXT_UI_NO_FINDINGS_HEAD)
		write_int_ja(&b, int(stats.skipped_chars))
		strings.write_string(&b, TEXT_UI_NO_FINDINGS_TAIL)
	} else {
		write_int_ja(&b, finding_count)
		strings.write_string(&b, TEXT_UI_FINDINGS_SUFFIX)
		write_int_ja(&b, int(stats.parts_checked))
		strings.write_byte(&b, '/')
		write_int_ja(&b, int(stats.parts_total))
		strings.write_string(&b, TEXT_UI_PARTS_CHECKED)
		strings.write_string(&b, "）")
	}
	return strings.clone(strings.to_string(b), allocator)
}

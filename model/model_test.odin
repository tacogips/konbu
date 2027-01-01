#+test
package model

import "core:math"
import "core:os"
import "core:path/filepath"
import "core:testing"

@(test)
test_quantize :: proc(t: ^testing.T) {
	v, ok := quantize(0.0)
	testing.expect(t, ok && v == 0, "quantize(0.0)")

	v, ok = quantize(-0.0)
	testing.expect(t, ok && v == 0, "quantize(-0.0)")

	v, ok = quantize(-1.0)
	testing.expect(t, ok && v == -500, "quantize(-1.0)")

	v, ok = quantize(-2.345)
	testing.expect(t, ok && v == -1173, "quantize(-2.345)")

	_, ok = quantize(0.001)
	testing.expect(t, !ok, "positive lp must fail")

	_, ok = quantize(math.nan_f32())
	testing.expect(t, !ok, "NaN must fail")

	_, ok = quantize(math.inf_f32(1))
	testing.expect(t, !ok, "+Inf must fail")

	_, ok = quantize(math.inf_f32(-1))
	testing.expect(t, !ok, "-Inf must fail")

	_, ok = quantize(-1.0e10)
	testing.expect(t, !ok, "overflowing negative lp must fail")
}

@(test)
test_fake_conformance :: proc(t: ^testing.T) {
	tmp_dir, tmp_err := os.make_directory_temp("", "konbu-fake-*", context.allocator)
	testing.expect(t, tmp_err == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	valid_dir, _ := filepath.join({tmp_dir, "valid"}, context.allocator)
	missing_dir, _ := filepath.join({tmp_dir, "missing"}, context.allocator)
	trunc_dir, _ := filepath.join({tmp_dir, "trunc"}, context.allocator)
	wrong_dir, _ := filepath.join({tmp_dir, "wrong"}, context.allocator)
	defer {
		delete(valid_dir)
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
	}

	testing.expect(t, os.make_directory(valid_dir) == nil, "mkdir valid")
	testing.expect(t, os.make_directory(trunc_dir) == nil, "mkdir trunc")
	testing.expect(t, os.make_directory(wrong_dir) == nil, "mkdir wrong")

	valid_w, _ := filepath.join({valid_dir, "konbu.weights"}, context.allocator)
	trunc_w, _ := filepath.join({trunc_dir, "konbu.weights"}, context.allocator)
	wrong_w, _ := filepath.join({wrong_dir, "konbu.weights"}, context.allocator)
	defer {
		delete(valid_w)
		delete(trunc_w)
		delete(wrong_w)
	}

	testing.expect(t, write_fake_weights(valid_w, FAKE_ADAPTER_NAME), "write valid fake")
	testing.expect(t, os.write_entire_file(trunc_w, []u8{'K', 'N', 'B'}) == nil, "write trunc fake")
	testing.expect(t, write_fake_weights(wrong_w, "other-model"), "write wrong fake")

	ok, msg := run_conformance(
		fake_adapter(),
		Conformance_Config{
			valid_dir     = valid_dir,
			missing_dir   = missing_dir,
			truncated_dir = trunc_dir,
			wrong_dir     = wrong_dir,
		},
	)
	defer delete(msg)
	testing.expect(t, ok, msg)
}

@(test)
test_sanitize_context :: proc(t: ^testing.T) {
	buf: [LINE_MAX_CONTEXT_RUNES]rune

	// Paragraph boundaries discard previous/next lines (LF, CR, Unicode LS U+2028, PS U+2029).
	testing.expect_value(t, sanitize_left("前の段落です。\n", buf[:]), 0)
	testing.expect_value(t, sanitize_left("前の段落です。\r", buf[:]), 0)
	testing.expect_value(t, sanitize_left("前の段落です。\u2028", buf[:]), 0)
	testing.expect_value(t, sanitize_left("前の段落です。\u2029", buf[:]), 0)
	testing.expect_value(t, sanitize_right("\n次の段落です。", buf[:]), 0)
	testing.expect_value(t, sanitize_right("\r次の段落です。", buf[:]), 0)
	testing.expect_value(t, sanitize_right("\u2028次の段落です。", buf[:]), 0)
	testing.expect_value(t, sanitize_right("\u2029次の段落です。", buf[:]), 0)

	// PUA runes are stripped; spaces map to U+3000.
	testing.expect_value(t, sanitize_left("\uEE00\uE123\U000F0000", buf[:]), 0)
	testing.expect_value(t, sanitize_right("\uEE07\U00100000", buf[:]), 0)

	n_l := sanitize_left("前\n今 の\uEE00文", buf[:])
	testing.expect_value(t, n_l, 4)
	testing.expect_value(t, buf[0], rune('今'))
	testing.expect_value(t, buf[1], IDEOGRAPHIC_SPACE)
	testing.expect_value(t, buf[2], rune('の'))
	testing.expect_value(t, buf[3], rune('文'))

	// Right context stops after sentence-ending punctuation (including halfwidth U+FF61) in numeric mode.
	n_r := sanitize_right("。次の文", buf[:])
	testing.expect_value(t, n_r, 1)
	testing.expect_value(t, buf[0], rune('。'))

	n_rhw := sanitize_right("前の文｡後ろの文", buf[:])
	testing.expect_value(t, n_rhw, 4)
	testing.expect_value(t, buf[3], rune('｡'))

	// Default context range is 80; explicit 40 is distinguished as legacy 40.
	testing.expect_value(t, DEFAULT_CONTEXT_RANGE, 80)
	testing.expect_value(t, context_range_limit(Context_Range{}), 80)
	testing.expect_value(t, context_range_limit(default_context_range()), 80)
	testing.expect(t, !context_range_is_legacy_40(Context_Range{}), "default is 80, not legacy 40")
	testing.expect(t, !context_range_is_legacy_40(default_context_range()), "default 80 is not legacy 40")
	cr40, ok40 := context_range_chars(40)
	testing.expect(t, ok40 && context_range_is_legacy_40(cr40), "explicit 40 is legacy 40")
	testing.expect_value(t, context_range_limit(cr40), 40)

	// Numeric range honors explicit 1..200 limits on both sides.
	cr5, ok5 := context_range_chars(5)
	testing.expect(t, ok5)
	testing.expect_value(t, sanitize_left("あいうえおかきくけこ", buf[:], cr5), 5)
	testing.expect_value(t, buf[0], rune('か'))
	testing.expect_value(t, buf[4], rune('こ'))
	testing.expect_value(t, sanitize_right("あいうえおかきくけこ", buf[:], cr5), 5)
	testing.expect_value(t, buf[0], rune('あ'))
	testing.expect_value(t, buf[4], rune('お'))

	// "line" mode crosses sentence-ending punctuation up to '\n'/'\r' and is bounded by LINE_MAX_CONTEXT_RUNES.
	cr_line := context_range_line()
	n_line_r := sanitize_right("。次の文。さらに続く\n改行後", buf[:], cr_line)
	testing.expect_value(t, n_line_r, 10)
	testing.expect_value(t, buf[0], rune('。'))
	testing.expect_value(t, buf[9], rune('く'))
	testing.expect(t, has_lexical_right_context("。次の文", cr_line), "line mode sees lexical text after sentence end")
	testing.expect(t, !has_lexical_right_context("。次の文", default_context_range()), "numeric mode stops at sentence end")

	// Parsing context range strings.
	p_line, ok_pl := parse_context_range("line")
	testing.expect(t, ok_pl && p_line.kind == .Line)
	p_1, ok_p1 := parse_context_range("1")
	testing.expect(t, ok_p1 && p_1.kind == .Chars && p_1.chars == 1)
	p_200, ok_p200 := parse_context_range("200")
	testing.expect(t, ok_p200 && p_200.kind == .Chars && p_200.chars == 200)
	_, bad0 := parse_context_range("0")
	_, bad201 := parse_context_range("201")
	_, badlead := parse_context_range("040")
	_, badneg := parse_context_range("-5")
	_, badstr := parse_context_range("word")
	testing.expect(t, !bad0 && !bad201 && !badlead && !badneg && !badstr)

	// Lexical right context detection ignores newlines, PUA, spaces, and punctuation-only text.
	testing.expect(t, !has_lexical_right_context(""), "empty right")
	testing.expect(t, !has_lexical_right_context("\n次の段落"), "newline right")
	testing.expect(t, !has_lexical_right_context("。次の文"), "punct-only right before sentence end")
	testing.expect(t, !has_lexical_right_context("\uEE07  、"), "pua/space/punct right")
	testing.expect(t, has_lexical_right_context("を見る"), "lexical kana/kanji right")
	testing.expect(t, has_lexical_right_context(" 2026年"), "lexical digit right")
}

@(test)
test_trace_recording_and_cap :: proc(t: ^testing.T) {
	// Nil trace is a safe no-op.
	trace_record_pass(nil, "m", .GPT2_KKC, 100, 50, 40, 1, 5, 10, 4)

	tr: Trace
	tr.current_stage = .Score_R1
	trace_record_pass(&tr, "genmai-310M", .GPT2_KKC, 1_000, 800, 700, 1, 12, 20, 16)
	tr.current_stage = .Generate
	trace_record_pass(&tr, "genmai-90M", .GPT2_Beam_Decode, 2_000, 1_500, 1_100, 4, 0, 18, 5)

	testing.expect_value(t, tr.pass_count, 2)
	testing.expect_value(t, tr.dropped_passes, u32(0))
	testing.expect_value(t, tr.total_gpu_wait, i64(2_300))
	testing.expect_value(t, tr.total_gpu_exec, i64(1_800))
	testing.expect_value(t, tr.total_gpu_cbs, u32(5))
	testing.expect_value(t, pass_trace_model_name(&tr.passes[0]), "genmai-310M")
	testing.expect_value(t, trace_stage_name(tr.passes[0].stage), "r1")
	testing.expect_value(t, trace_pass_kind_name(tr.passes[0].kind), "kkc")
	testing.expect_value(t, pass_trace_model_name(&tr.passes[1]), "genmai-90M")
	testing.expect_value(t, trace_stage_name(tr.passes[1].stage), "gen")
	testing.expect_value(t, trace_pass_kind_name(tr.passes[1].kind), "beam_decode")

	// Exceeding MAX_TRACE_PASSES increments dropped_passes while still accumulating GPU totals.
	for _ in 0 ..< MAX_TRACE_PASSES {
		trace_record_pass(&tr, "genmai-90M", .GPT2_Self_LM, 100, 50, 25, 1, 3, 4, 2)
	}
	testing.expect_value(t, tr.pass_count, MAX_TRACE_PASSES)
	testing.expect_value(t, tr.dropped_passes, u32(2))
	testing.expect_value(t, tr.total_gpu_cbs, u32(5 + MAX_TRACE_PASSES))
	testing.expect_value(t, tr.total_gpu_wait, i64(2_300 + 50 * MAX_TRACE_PASSES))
	testing.expect_value(t, tr.total_gpu_exec, i64(1_800 + 25 * MAX_TRACE_PASSES))
}

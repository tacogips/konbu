package konbu_eval

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "konbu:correct"
import "konbu:model"

@(private)
write_check_report_json :: proc(
	out_path: string,
	dict_path: string,
	minfo: model.Info,
	thr: correct.Thresholds,
	sum: Check_Eval_Summary,
	metrics: Process_Metrics,
	canonical_corpus: bool = true,
) -> bool {
	if out_path == "" {
		return true
	}
	cs := sum.cs
	ps := sum.ps
	fp := evaluate_model_footprint(metrics)
	fa_all_per_1k := per_1k(cs.false_alarms, cs.chars)
	fa_tune_per_1k := per_1k(cs.tune_false_alarms, cs.tune_chars)
	fa_test_per_1k := per_1k(cs.test_false_alarms, cs.test_chars)
	planted_all_pct := pct(ps.suggested_hits, ps.errors)
	planted_tune_pct := pct(ps.tune_suggested, ps.tune_errors)
	planted_test_pct := pct(ps.test_suggested, ps.test_errors)

	out_dir := filepath.dir(out_path)
	if out_dir != "" && out_dir != "." {
		_ = os.make_directory_all(out_dir)
	}

	jb: strings.Builder
	strings.builder_init(&jb)
	defer strings.builder_destroy(&jb)

	dataset_mode := "canonical" if canonical_corpus else "experimental"
	cr_buf: [16]u8
	cr_label := format_context_range_label(sum.context_range, cr_buf[:])
	fmt.sbprintln(&jb, "{")
	fmt.sbprintf(&jb, "  \"dataset_mode\": \"%s\",\n", dataset_mode)
	fmt.sbprintf(&jb, "  \"dict_path\": \"%s\",\n", dict_path)
	fmt.sbprintf(&jb, "  \"model_name\": \"%s\",\n", minfo.name)
	fmt.sbprintf(&jb, "  \"model_backend\": \"%s\",\n", minfo.backend)
	fmt.sbprintf(&jb, "  \"context_range\": \"%s\",\n", cr_label)
	fmt.sbprintln(&jb, "  \"thresholds\": {")
	fmt.sbprintf(&jb, "    \"lm_weight\": %d,\n", thr.lm_weight)
	fmt.sbprintf(&jb, "    \"dict_weight\": %d,\n", thr.dict_weight)
	fmt.sbprintf(&jb, "    \"alt_cost_limit\": %d,\n", thr.alt_cost_limit)
	fmt.sbprintf(&jb, "    \"suggest_gain\": %d,\n", thr.suggest_gain)
	fmt.sbprintf(&jb, "    \"suggest_gain_nats\": %.2f,\n", correct.gain_nats(thr.suggest_gain, thr.lm_weight))
	fmt.sbprintf(&jb, "    \"auto_gain\": %d,\n", thr.auto_gain)
	fmt.sbprintf(&jb, "    \"auto_gain_nats\": %.2f,\n", correct.gain_nats(thr.auto_gain, thr.lm_weight))
	fmt.sbprintf(&jb, "    \"auto_dict_limit\": %d,\n", thr.auto_dict_limit)
	fmt.sbprintf(&jb, "    \"name_margin\": %d,\n", thr.name_margin)
	fmt.sbprintf(&jb, "    \"check_pure_hiragana\": %v\n", thr.check_pure_hiragana)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"correct\": {")
	fmt.sbprintf(&jb, "    \"rows\": %d,\n", cs.rows)
	fmt.sbprintf(&jb, "    \"expected_rows\": %d,\n", cs.expected_rows)
	fmt.sbprintf(&jb, "    \"row_errors\": %d,\n", cs.row_errors)
	fmt.sbprintf(&jb, "    \"rows_cut\": %d,\n", cs.rows_cut)
	fmt.sbprintf(&jb, "    \"rows_incomplete\": %d,\n", cs.rows_incomplete)
	fmt.sbprintf(&jb, "    \"chars\": %d,\n", cs.chars)
	fmt.sbprintf(&jb, "    \"false_alarms\": %d,\n", cs.false_alarms)
	fmt.sbprintf(&jb, "    \"false_alarms_per_1k\": %.3f,\n", fa_all_per_1k)
	fmt.sbprintf(&jb, "    \"auto_corrections\": %d,\n", cs.auto_corrections)
	fmt.sbprintf(&jb, "    \"tune_rows\": %d,\n", cs.tune_rows)
	fmt.sbprintf(&jb, "    \"tune_chars\": %d,\n", cs.tune_chars)
	fmt.sbprintf(&jb, "    \"tune_false_alarms\": %d,\n", cs.tune_false_alarms)
	fmt.sbprintf(&jb, "    \"tune_false_alarms_per_1k\": %.3f,\n", fa_tune_per_1k)
	fmt.sbprintf(&jb, "    \"tune_auto_corrections\": %d,\n", cs.tune_auto_corrections)
	fmt.sbprintf(&jb, "    \"test_rows\": %d,\n", cs.test_rows)
	fmt.sbprintf(&jb, "    \"test_chars\": %d,\n", cs.test_chars)
	fmt.sbprintf(&jb, "    \"test_false_alarms\": %d,\n", cs.test_false_alarms)
	fmt.sbprintf(&jb, "    \"test_false_alarms_per_1k\": %.3f,\n", fa_test_per_1k)
	fmt.sbprintf(&jb, "    \"test_auto_corrections\": %d,\n", cs.test_auto_corrections)
	fmt.sbprintf(&jb, "    \"parts_total\": %d,\n", cs.parts_total)
	fmt.sbprintf(&jb, "    \"parts_checked\": %d,\n", cs.parts_checked)
	fmt.sbprintf(&jb, "    \"parts_partial\": %d,\n", cs.parts_partial)
	fmt.sbprintf(&jb, "    \"parts_failed\": %d,\n", cs.parts_failed)
	fmt.sbprintf(&jb, "    \"parts_skipped_tokens\": %d,\n", cs.parts_skipped_tokens)
	fmt.sbprintf(&jb, "    \"batches_built\": %d,\n", cs.batches_built)
	fmt.sbprintf(&jb, "    \"batches_done\": %d,\n", cs.batches_done)
	fmt.sbprintf(&jb, "    \"batches_failed\": %d,\n", cs.batches_failed)
	fmt.sbprintf(&jb, "    \"alts_dropped_cap\": %d,\n", cs.alts_dropped_cap)
	fmt.sbprintf(&jb, "    \"complete\": %v\n", sum.gate_correct_complete)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"planted\": {")
	fmt.sbprintf(&jb, "    \"rows\": %d,\n", ps.rows)
	fmt.sbprintf(&jb, "    \"expected_rows\": %d,\n", ps.expected_rows)
	fmt.sbprintf(&jb, "    \"row_errors\": %d,\n", ps.row_errors)
	fmt.sbprintf(&jb, "    \"rows_cut\": %d,\n", ps.rows_cut)
	fmt.sbprintf(&jb, "    \"rows_incomplete\": %d,\n", ps.rows_incomplete)
	fmt.sbprintf(&jb, "    \"errors\": %d,\n", ps.errors)
	fmt.sbprintf(&jb, "    \"suggested_hits\": %d,\n", ps.suggested_hits)
	fmt.sbprintf(&jb, "    \"suggested_pct\": %.2f,\n", planted_all_pct)
	fmt.sbprintf(&jb, "    \"auto_hits\": %d,\n", ps.auto_hits)
	fmt.sbprintf(&jb, "    \"auto_pct\": %.2f,\n", pct(ps.auto_hits, ps.errors))
	fmt.sbprintf(&jb, "    \"alt_hits\": %d,\n", ps.alt_hits)
	fmt.sbprintf(&jb, "    \"extra_false_alarms\": %d,\n", ps.extra_false_alarms)
	fmt.sbprintf(&jb, "    \"multi_rows\": %d,\n", ps.multi_rows)
	fmt.sbprintf(&jb, "    \"multi_rows_any_hit\": %d,\n", ps.multi_rows_any_hit)
	fmt.sbprintf(&jb, "    \"multi_rows_all_hit\": %d,\n", ps.multi_rows_all_hit)
	fmt.sbprintf(&jb, "    \"tune_errors\": %d,\n", ps.tune_errors)
	fmt.sbprintf(&jb, "    \"tune_suggested\": %d,\n", ps.tune_suggested)
	fmt.sbprintf(&jb, "    \"tune_suggested_pct\": %.2f,\n", planted_tune_pct)
	fmt.sbprintf(&jb, "    \"tune_auto\": %d,\n", ps.tune_auto)
	fmt.sbprintf(&jb, "    \"test_errors\": %d,\n", ps.test_errors)
	fmt.sbprintf(&jb, "    \"test_suggested\": %d,\n", ps.test_suggested)
	fmt.sbprintf(&jb, "    \"test_suggested_pct\": %.2f,\n", planted_test_pct)
	fmt.sbprintf(&jb, "    \"test_auto\": %d,\n", ps.test_auto)
	fmt.sbprintf(&jb, "    \"parts_total\": %d,\n", ps.parts_total)
	fmt.sbprintf(&jb, "    \"parts_checked\": %d,\n", ps.parts_checked)
	fmt.sbprintf(&jb, "    \"parts_partial\": %d,\n", ps.parts_partial)
	fmt.sbprintf(&jb, "    \"parts_failed\": %d,\n", ps.parts_failed)
	fmt.sbprintf(&jb, "    \"parts_skipped_tokens\": %d,\n", ps.parts_skipped_tokens)
	fmt.sbprintf(&jb, "    \"batches_built\": %d,\n", ps.batches_built)
	fmt.sbprintf(&jb, "    \"batches_done\": %d,\n", ps.batches_done)
	fmt.sbprintf(&jb, "    \"batches_failed\": %d,\n", ps.batches_failed)
	fmt.sbprintf(&jb, "    \"alts_dropped_cap\": %d,\n", ps.alts_dropped_cap)
	fmt.sbprintf(&jb, "    \"complete\": %v\n", sum.gate_planted_complete)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"doc_2000\": {")
	fmt.sbprintf(&jb, "    \"chars\": %d,\n", sum.doc2k_runes)
	fmt.sbprintf(&jb, "    \"parts_total\": %d,\n", sum.doc2k_stats.parts_total)
	fmt.sbprintf(&jb, "    \"parts_checked\": %d,\n", sum.doc2k_stats.parts_checked)
	fmt.sbprintf(&jb, "    \"parts_partial\": %d,\n", sum.doc2k_stats.parts_partial)
	fmt.sbprintf(&jb, "    \"parts_failed\": %d,\n", sum.doc2k_stats.parts_failed)
	fmt.sbprintf(&jb, "    \"parts_skipped_tokens\": %d,\n", sum.doc2k_stats.parts_skipped_tokens)
	fmt.sbprintf(&jb, "    \"batches_built\": %d,\n", sum.doc2k_stats.batches_built)
	fmt.sbprintf(&jb, "    \"batches_done\": %d,\n", sum.doc2k_stats.batches_done)
	fmt.sbprintf(&jb, "    \"batches_failed\": %d,\n", sum.doc2k_stats.batches_failed)
	fmt.sbprintf(&jb, "    \"findings\": %d,\n", sum.doc2k_findings)
	fmt.sbprintf(&jb, "    \"elapsed_ms\": %.2f,\n", sum.doc2k_ms)
	fmt.sbprintf(&jb, "    \"ok\": %v\n", sum.doc2k_ok)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"scenarios\": {")
	fmt.sbprintf(&jb, "    \"no_model_ok\": %v,\n", sum.no_model_ok)
	fmt.sbprintf(&jb, "    \"over_token_limit_ok\": %v,\n", sum.over_token_ok)
	fmt.sbprintf(&jb, "    \"emoji_non_bmp_ok\": %v,\n", sum.emoji_ok)
	fmt.sbprintf(&jb, "    \"emoji_findings\": %d\n", sum.emoji_findings)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"timing\": {")
	fmt.sbprintf(&jb, "    \"requests_measured\": %d,\n", sum.requests_measured)
	fmt.sbprintf(&jb, "    \"p50_ms\": %.4f,\n", sum.req_p50_ms)
	fmt.sbprintf(&jb, "    \"p95_ms\": %.4f,\n", sum.req_p95_ms)
	fmt.sbprintf(&jb, "    \"p99_ms\": %.4f,\n", sum.req_p99_ms)
	fmt.sbprintf(&jb, "    \"mean_ms\": %.4f\n", sum.req_mean_ms)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"system\": {")
	fmt.sbprintf(&jb, "    \"load_avg_1m\": %.2f,\n", metrics.load_1m)
	fmt.sbprintf(&jb, "    \"load_avg_5m\": %.2f,\n", metrics.load_5m)
	fmt.sbprintf(&jb, "    \"load_avg_15m\": %.2f,\n", metrics.load_15m)
	fmt.sbprintf(&jb, "    \"memory_available\": %v,\n", fp.available)
	fmt.sbprintf(&jb, "    \"phys_footprint_bytes\": %d,\n", fp.phys_footprint_bytes)
	fmt.sbprintf(&jb, "    \"phys_footprint_mb\": %.2f,\n", fp.phys_footprint_mb)
	fmt.sbprintf(&jb, "    \"rss_bytes\": %d,\n", fp.rss_bytes)
	fmt.sbprintf(&jb, "    \"rss_mb\": %.2f\n", fp.rss_mb)
	fmt.sbprintln(&jb, "  },")
	fmt.sbprintln(&jb, "  \"gates\": {")
	fmt.sbprintf(&jb, "    \"correct_complete\": %v,\n", sum.gate_correct_complete)
	fmt.sbprintf(&jb, "    \"planted_complete\": %v,\n", sum.gate_planted_complete)
	fmt.sbprintf(&jb, "    \"completeness_ok\": %v,\n", sum.gate_completeness)
	fmt.sbprintf(&jb, "    \"false_alarms_test_le_2_per_1k\": %v,\n", sum.gate_fa_test)
	fmt.sbprintf(&jb, "    \"false_alarms_all_le_2_per_1k\": %v,\n", sum.gate_fa_all)
	fmt.sbprintf(&jb, "    \"false_alarms_test_target_1_per_1k\": \"%s\",\n", "met" if sum.target_fa_test else "missed")
	fmt.sbprintf(&jb, "    \"false_alarms_all_target_1_per_1k\": \"%s\",\n", "met" if sum.target_fa_all else "missed")
	fmt.sbprintf(&jb, "    \"auto_corrections_correct_zero\": %v,\n", sum.gate_auto_zero)
	fmt.sbprintf(&jb, "    \"planted_test_ge_40\": %v,\n", sum.gate_planted_test)
	fmt.sbprintf(&jb, "    \"planted_all_ge_40\": %v,\n", sum.gate_planted_all)
	fmt.sbprintf(&jb, "    \"planted_test_target_60\": \"%s\",\n", "met" if sum.target_planted_test else "missed")
	fmt.sbprintf(&jb, "    \"planted_all_target_60\": \"%s\",\n", "met" if sum.target_planted_all else "missed")
	fmt.sbprintf(&jb, "    \"doc_2000_target_5s\": \"%s\",\n", "met" if sum.target_2k_5s else "missed")
	fmt.sbprintf(&jb, "    \"scenarios_ok\": %v,\n", sum.doc2k_ok && sum.no_model_ok && sum.over_token_ok && sum.emoji_ok)
	fmt.sbprintf(&jb, "    \"all_passed\": %v\n", sum.all_gates_pass)
	fmt.sbprintln(&jb, "  }")
	fmt.sbprintln(&jb, "}")

	json_str := strings.to_string(jb)
	if werr := os.write_entire_file(out_path, transmute([]u8)json_str); werr != nil {
		fmt.eprintf("failed to write report %s: %v\n", out_path, werr)
		return false
	}
	return true
}

@(private)
print_check_summary :: proc(
	out_path: string,
	minfo: model.Info,
	thr: correct.Thresholds,
	sum: Check_Eval_Summary,
	metrics: Process_Metrics,
	canonical_corpus: bool = true,
) {
	cs := sum.cs
	ps := sum.ps
	fp := evaluate_model_footprint(metrics)
	fa_all_per_1k := per_1k(cs.false_alarms, cs.chars)
	fa_tune_per_1k := per_1k(cs.tune_false_alarms, cs.tune_chars)
	fa_test_per_1k := per_1k(cs.test_false_alarms, cs.test_chars)
	planted_all_pct := pct(ps.suggested_hits, ps.errors)
	planted_tune_pct := pct(ps.tune_suggested, ps.tune_errors)
	planted_test_pct := pct(ps.test_suggested, ps.test_errors)
	dataset_mode := "canonical" if canonical_corpus else "experimental"
	cr_buf: [16]u8
	cr_label := format_context_range_label(sum.context_range, cr_buf[:])

	fmt.printf("model: %s (%s, context_range=%s, max_tokens=%d, dataset_mode=%s)\n", minfo.name, minfo.backend, cr_label, minfo.max_tokens, dataset_mode)
	fmt.printf(
		"thresholds: lm=%d dict=%d suggest=%d (%.2f nats) auto=%d (%.2f nats) auto_dict=%d alt_limit=%d name_margin=%d pure_hira=%v\n",
		thr.lm_weight, thr.dict_weight,
		thr.suggest_gain, correct.gain_nats(thr.suggest_gain, thr.lm_weight),
		thr.auto_gain, correct.gain_nats(thr.auto_gain, thr.lm_weight),
		thr.auto_dict_limit, thr.alt_cost_limit, thr.name_margin, thr.check_pure_hiragana,
	)
	fmt.printf(
		"correct.tsv: all=%d/%d chars (%.3f/1k; gate<=2: %s; target<=1: %s) | tune=%d/%d (%.3f/1k) | test=%d/%d (%.3f/1k; gate<=2: %s; target<=1: %s) | auto=%d (gate==0: %s) | batches=%d/%d fail=%d complete=%v\n",
		cs.false_alarms, cs.chars, fa_all_per_1k,
		"PASS" if sum.gate_fa_all else "FAIL", "met" if sum.target_fa_all else "missed",
		cs.tune_false_alarms, cs.tune_chars, fa_tune_per_1k,
		cs.test_false_alarms, cs.test_chars, fa_test_per_1k,
		"PASS" if sum.gate_fa_test else "FAIL", "met" if sum.target_fa_test else "missed",
		cs.auto_corrections, "PASS" if sum.gate_auto_zero else "FAIL",
		cs.batches_done, cs.batches_built, cs.batches_failed, sum.gate_correct_complete,
	)
	fmt.printf(
		"planted.tsv: all=%d/%d (%.2f%%; gate>=40%%: %s; target>=60%%: %s; auto=%d; alt=%d) | tune=%d/%d (%.2f%%) | test=%d/%d (%.2f%%; gate>=40%%: %s; target>=60%%: %s) | multi_rows all=%d/%d any=%d/%d | batches=%d/%d fail=%d complete=%v\n",
		ps.suggested_hits, ps.errors, planted_all_pct,
		"PASS" if sum.gate_planted_all else "FAIL", "met" if sum.target_planted_all else "missed",
		ps.auto_hits, ps.alt_hits,
		ps.tune_suggested, ps.tune_errors, planted_tune_pct,
		ps.test_suggested, ps.test_errors, planted_test_pct,
		"PASS" if sum.gate_planted_test else "FAIL", "met" if sum.target_planted_test else "missed",
		ps.multi_rows_all_hit, ps.multi_rows, ps.multi_rows_any_hit, ps.multi_rows,
		ps.batches_done, ps.batches_built, ps.batches_failed, sum.gate_planted_complete,
	)
	fmt.printf(
		"doc_2000: %d chars, %d/%d parts, %d/%d batches (fail=%d), %.2f ms (target<=5000ms: %s), findings=%d, ok=%v\n",
		sum.doc2k_runes, sum.doc2k_stats.parts_checked, sum.doc2k_stats.parts_total,
		sum.doc2k_stats.batches_done, sum.doc2k_stats.batches_built, sum.doc2k_stats.batches_failed,
		sum.doc2k_ms, "met" if sum.target_2k_5s else "missed", sum.doc2k_findings, sum.doc2k_ok,
	)
	fmt.printf(
		"timing requests (%d reqs): p50=%.3f ms p95=%.3f ms p99=%.3f ms mean=%.3f ms\n",
		sum.requests_measured, sum.req_p50_ms, sum.req_p95_ms, sum.req_p99_ms, sum.req_mean_ms,
	)
	if fp.available {
		fmt.printf(
			"scenarios: no_model=%v over_token_limit=%v emoji_non_bmp=%v (findings=%d) | completeness=%v | load=%.2f/%.2f/%.2f | footprint=%.2f MB rss=%.2f MB\n",
			sum.no_model_ok, sum.over_token_ok, sum.emoji_ok, sum.emoji_findings, sum.gate_completeness,
			metrics.load_1m, metrics.load_5m, metrics.load_15m,
			fp.phys_footprint_mb, fp.rss_mb,
		)
	} else {
		fmt.printf(
			"scenarios: no_model=%v over_token_limit=%v emoji_non_bmp=%v (findings=%d) | completeness=%v | load=%.2f/%.2f/%.2f | footprint=unavailable rss=unavailable\n",
			sum.no_model_ok, sum.over_token_ok, sum.emoji_ok, sum.emoji_findings, sum.gate_completeness,
			metrics.load_1m, metrics.load_5m, metrics.load_15m,
		)
	}
	if out_path != "" {
		fmt.printf("report written: %s\n", out_path)
	}
}

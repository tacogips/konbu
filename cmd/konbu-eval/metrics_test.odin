#+test
package konbu_eval

import "core:math"
import "core:testing"
import "konbu:engine"
import "konbu:model"

// ---------------------------------------------------------------------------
// P4: Exact-byte decimal footprint gate & target helper tests
// ---------------------------------------------------------------------------

@(test)
test_p4_footprint_decimal_boundaries_and_missing_metric :: proc(t: ^testing.T) {
	// Dictionary limits: gate = 60,000,000 B (60 MB), target = 40,000,000 B (40 MB).
	{
		// Exact target boundary passes both target and gate.
		ev := evaluate_dict_footprint(Process_Metrics{
			phys_footprint_bytes = 40_000_000,
			rss_bytes            = 57_688_064,
			ok                   = true,
		})
		testing.expect(t, ev.available)
		testing.expect(t, ev.gate_passed)
		testing.expect(t, ev.target_met)
		testing.expect_value(t, footprint_gate_label(ev), "PASS")
		testing.expect_value(t, footprint_target_label(ev), "met")
		testing.expect(t, math.abs(ev.phys_footprint_mb - 40.0) < 1e-9)
		testing.expect(t, math.abs(ev.rss_mb - 57.688064) < 1e-6)

		// One byte above target fails target, still passes gate.
		ev_t1 := evaluate_dict_footprint(Process_Metrics{
			phys_footprint_bytes = 40_000_001,
			ok                   = true,
		})
		testing.expect(t, ev_t1.gate_passed)
		testing.expect(t, !ev_t1.target_met)
		testing.expect_value(t, footprint_target_label(ev_t1), "missed")

		// Exact gate boundary passes gate, misses target.
		ev_g := evaluate_dict_footprint(Process_Metrics{
			phys_footprint_bytes = 60_000_000,
			ok                   = true,
		})
		testing.expect(t, ev_g.gate_passed)
		testing.expect(t, !ev_g.target_met)
		testing.expect_value(t, footprint_gate_label(ev_g), "PASS")

		// One byte above gate fails gate!
		ev_g1 := evaluate_dict_footprint(Process_Metrics{
			phys_footprint_bytes = 60_000_001,
			ok                   = true,
		})
		testing.expect(t, !ev_g1.gate_passed)
		testing.expect(t, !ev_g1.target_met)
		testing.expect_value(t, footprint_gate_label(ev_g1), "FAIL")

		// Legacy binary 60 MiB (62,914,560 B) previously passed erroneously; must fail now.
		ev_mib := evaluate_dict_footprint(Process_Metrics{
			phys_footprint_bytes = 60 * 1024 * 1024,
			ok                   = true,
		})
		testing.expect(t, !ev_mib.gate_passed)
	}

	// Default model limits: gate = 160,000,000 B (160 MB), target = 110,000,000 B (110 MB).
	{
		ev := evaluate_model_footprint(Process_Metrics{
			phys_footprint_bytes = 110_000_000,
			rss_bytes            = 3_260_944,
			ok                   = true,
		})
		testing.expect(t, ev.available)
		testing.expect(t, ev.gate_passed)
		testing.expect(t, ev.target_met)
		testing.expect(t, math.abs(ev.phys_footprint_mb - 110.0) < 1e-9)
		testing.expect(t, math.abs(ev.rss_mb - 3.260944) < 1e-6)

		ev_t1 := evaluate_model_footprint(Process_Metrics{
			phys_footprint_bytes = 110_000_001,
			ok                   = true,
		})
		testing.expect(t, ev_t1.gate_passed)
		testing.expect(t, !ev_t1.target_met)

		ev_g := evaluate_model_footprint(Process_Metrics{
			phys_footprint_bytes = 160_000_000,
			ok                   = true,
		})
		testing.expect(t, ev_g.gate_passed)
		testing.expect(t, !ev_g.target_met)

		ev_g1 := evaluate_model_footprint(Process_Metrics{
			phys_footprint_bytes = 160_000_001,
			ok                   = true,
		})
		testing.expect(t, !ev_g1.gate_passed)
		testing.expect(t, !ev_g1.target_met)

		// Legacy binary 160 MiB (167,772,160 B) must fail.
		ev_mib := evaluate_model_footprint(Process_Metrics{
			phys_footprint_bytes = 160 * 1024 * 1024,
			ok                   = true,
		})
		testing.expect(t, !ev_mib.gate_passed)
	}

	// Missing measurement (`ok == false`) MUST be reported as unavailable and MUST NOT pass.
	{
		missing := Process_Metrics{phys_footprint_bytes = 0, rss_bytes = 0, ok = false}
		ev_d := evaluate_dict_footprint(missing)
		testing.expect(t, !ev_d.available)
		testing.expect(t, !ev_d.gate_passed)
		testing.expect(t, !ev_d.target_met)
		testing.expect_value(t, footprint_gate_label(ev_d), "UNAVAILABLE")
		testing.expect_value(t, footprint_target_label(ev_d), "unavailable")

		ev_m := evaluate_model_footprint(missing)
		testing.expect(t, !ev_m.available)
		testing.expect(t, !ev_m.gate_passed)
		testing.expect(t, !ev_m.target_met)
		testing.expect_value(t, footprint_gate_label(ev_m), "UNAVAILABLE")
		testing.expect_value(t, footprint_target_label(ev_m), "unavailable")
	}

	// Live Darwin process metrics must be available with positive footprint.
	when ODIN_OS == .Darwin {
		live := read_process_metrics()
		testing.expect(t, live.ok)
		testing.expect(t, live.phys_footprint_bytes > 0)
		testing.expect(t, live.rss_bytes > 0)
	}
}

// ---------------------------------------------------------------------------
// P7 & LE13: Shared character-based display-change Stability_Tracker tests
// ---------------------------------------------------------------------------

@(test)
test_p7_le13_merged_and_split_unchanged_segments_count_zero :: proc(t: ^testing.T) {
	// (a) LE13 exact reproducer: adjacent non-final segments [あ][い] followed by final [う],
	//     later merged into [あい] + [う]. Legacy counted 2 changed; new counts 0 changed!
	{
		tr: Stability_Tracker
		stability_tracker_init(&tr)
		defer stability_tracker_destroy(&tr)

		step_disp := []Display_Span{
			{abs_start = 0, abs_end = 1, surface = "あ"},
			{abs_start = 1, abs_end = 2, surface = "い"},
			{abs_start = 2, abs_end = 3, surface = "う"},
		}
		stability_tracker_sample_spans(&tr, step_disp, "", 1)

		final_disp := []Display_Span{
			{abs_start = 0, abs_end = 2, surface = "あい"},
			{abs_start = 2, abs_end = 3, surface = "う"},
		}
		stability_tracker_capture_pre_spans(&tr, final_disp)
		stability_tracker_record_commit(&tr, "あいう", "あいう")

		traces := make([dynamic]Sample_Diff_Trace)
		defer free_sample_diff_traces(&traces)
		counts, legacy := stability_tracker_diff_traces(&tr, &traces)
		testing.expect_value(t, counts.chars_shown, i64(2))
		testing.expect_value(t, counts.chars_changed, i64(0))
		testing.expect_value(t, counts.boundary_changes, i64(1))
		testing.expect_value(t, legacy, i64(2))
		testing.expect_value(t, len(traces), 1)
		testing.expect(t, traces[0].boundary_only)
	}

	// (b) Split unchanged segment: [あい] + [う] splits into [あ][い] + [う] -> 0 changed.
	{
		tr: Stability_Tracker
		stability_tracker_init(&tr)
		defer stability_tracker_destroy(&tr)

		step_disp := []Display_Span{
			{abs_start = 0, abs_end = 2, surface = "あい"},
			{abs_start = 2, abs_end = 3, surface = "う"},
		}
		stability_tracker_sample_spans(&tr, step_disp, "", 1)

		final_disp := []Display_Span{
			{abs_start = 0, abs_end = 1, surface = "あ"},
			{abs_start = 1, abs_end = 2, surface = "い"},
			{abs_start = 2, abs_end = 3, surface = "う"},
		}
		stability_tracker_capture_pre_spans(&tr, final_disp)
		stability_tracker_record_commit(&tr, "あいう", "あいう")

		counts := stability_tracker_finish(&tr)
		testing.expect_value(t, counts.chars_shown, i64(2))
		testing.expect_value(t, counts.chars_changed, i64(0))
		testing.expect_value(t, counts.boundary_changes, i64(1))
	}

	// (c) Re-segmented unchanged text across multiple segments:
	//     [漢字][変換] + [中] -> [漢][字変][換] + [中] -> 0 changed!
	{
		tr: Stability_Tracker
		stability_tracker_init(&tr)
		defer stability_tracker_destroy(&tr)

		step_disp := []Display_Span{
			{abs_start = 0, abs_end = 3, surface = "漢字"},
			{abs_start = 3, abs_end = 7, surface = "変換"},
			{abs_start = 7, abs_end = 9, surface = "中"},
		}
		stability_tracker_sample_spans(&tr, step_disp, "", 1)

		final_disp := []Display_Span{
			{abs_start = 0, abs_end = 2, surface = "漢"},
			{abs_start = 2, abs_end = 5, surface = "字変"},
			{abs_start = 5, abs_end = 7, surface = "換"},
			{abs_start = 7, abs_end = 9, surface = "中"},
		}
		stability_tracker_capture_pre_spans(&tr, final_disp)
		stability_tracker_record_commit(&tr, "漢字変換中", "かんじへんかんちゅう")

		counts := stability_tracker_finish(&tr)
		testing.expect_value(t, counts.chars_shown, i64(4))
		testing.expect_value(t, counts.chars_changed, i64(0))
		testing.expect_value(t, counts.boundary_changes, i64(1))
	}

	// (d) Non-final segment merged with the following final segment without changing text:
	//     [東京] + [と] -> single final segment [東京都] -> 0 changed!
	{
		tr: Stability_Tracker
		stability_tracker_init(&tr)
		defer stability_tracker_destroy(&tr)

		step_disp := []Display_Span{
			{abs_start = 0, abs_end = 4, surface = "東京"},
			{abs_start = 4, abs_end = 5, surface = "と"},
		}
		stability_tracker_sample_spans(&tr, step_disp, "", 1)

		final_disp := []Display_Span{
			{abs_start = 0, abs_end = 5, surface = "東京都"},
		}
		stability_tracker_capture_pre_spans(&tr, final_disp)
		stability_tracker_record_commit(&tr, "東京都", "とうきょうと")

		counts := stability_tracker_finish(&tr)
		testing.expect_value(t, counts.chars_shown, i64(2))
		testing.expect_value(t, counts.chars_changed, i64(0))
		testing.expect_value(t, counts.boundary_changes, i64(1))
	}
}

@(test)
test_p7_le13_single_char_change_prefix_commit_pending_and_final_return :: proc(t: ^testing.T) {
	// (a) Single changed character inside a 3-character segment counts 1 (not 3!).
	{
		tr: Stability_Tracker
		stability_tracker_init(&tr)
		defer stability_tracker_destroy(&tr)

		step_disp := []Display_Span{
			{abs_start = 0, abs_end = 5, surface = "東京都"},
			{abs_start = 5, abs_end = 6, surface = "に"},
		}
		stability_tracker_sample_spans(&tr, step_disp, "", 1)

		final_disp := []Display_Span{
			{abs_start = 0, abs_end = 5, surface = "東京駅"},
			{abs_start = 5, abs_end = 6, surface = "に"},
		}
		stability_tracker_capture_pre_spans(&tr, final_disp)
		stability_tracker_record_commit(&tr, "東京駅に", "とうきょうとに")

		traces := make([dynamic]Sample_Diff_Trace)
		defer free_sample_diff_traces(&traces)
		counts, legacy := stability_tracker_diff_traces(&tr, &traces)
		testing.expect_value(t, counts.chars_shown, i64(3))
		testing.expect_value(t, counts.chars_changed, i64(1))
		testing.expect_value(t, legacy, i64(3))
	}

	// (b) Pending input is excluded from sampling; prefix commit shifts absolute offsets;
	//     and the last Return commits remaining composition (preserving pre-Enter boundaries
	//     and also handling fallback when Return flushes pending kana and changes the surface).
	{
		tr: Stability_Tracker
		stability_tracker_init(&tr)
		defer stability_tracker_destroy(&tr)

		// Step 1: display [今日][の] with no pending -> samples "今日" at [0,3).
		d1 := []Display_Span{
			{abs_start = 0, abs_end = 3, surface = "今日"},
			{abs_start = 3, abs_end = 4, surface = "の"},
		}
		stability_tracker_sample_spans(&tr, d1, "", 1)

		// Step 2: pending consonant "k" -> MUST NOT be sampled!
		stability_tracker_sample_spans(&tr, d1, "k", 2)

		// Step 3: prefix commit of [今日] ("きょう", 3 runes) leaving [の][会議].
		stability_tracker_capture_pre_spans(&tr, d1)
		stability_tracker_record_commit(&tr, "今日", "きょう")
		testing.expect_value(t, tr.committed_runes, u32(3))

		// Step 4: after prefix commit, composition starts at relative 0 (absolute 3):
		//         [の][会議][です] -> samples [3,4):"の" and [4,7):"会議" (3 chars).
		d2 := []Display_Span{
			{abs_start = 0, abs_end = 1, surface = "の"},
			{abs_start = 1, abs_end = 4, surface = "会議"},
			{abs_start = 4, abs_end = 6, surface = "です"},
		}
		stability_tracker_sample_spans(&tr, d2, "", 4)

		// Step 5: pending "n" before Enter -> not sampled.
		stability_tracker_sample_spans(&tr, d2, "n", 5)

		// Step 6: Last Return changes "会議" -> "快議" (1 char changed: 会 -> 快) and commits.
		d_final := []Display_Span{
			{abs_start = 0, abs_end = 1, surface = "の"},
			{abs_start = 1, abs_end = 4, surface = "快議"},
			{abs_start = 4, abs_end = 6, surface = "です"},
		}
		stability_tracker_capture_pre_spans(&tr, d_final)
		stability_tracker_record_commit(&tr, "の快議です", "のかいぎです")
		testing.expect_value(t, tr.committed_runes, u32(9))

		counts := stability_tracker_finish(&tr)
		// Sample 1: "今日" (2 chars, unchanged after prefix commit).
		// Sample 2: pending="k" (skipped).
		// Sample 4: "の" (1, unchanged) + "会議" (2, 1 char changed: 会->快).
		// Sample 5: pending="n" (skipped).
		// Total: shown = 5, changed = 1!
		testing.expect_value(t, counts.chars_shown, i64(5))
		testing.expect_value(t, counts.chars_changed, i64(1))
	}

	// (c) Last Return with flushed pending `n` (ins_surf/ins_read longer than pre_segs):
	//     record_commit falls back to single final span covering committed text, and earlier
	//     non-final segments whose displayed characters match still count 0 changed!
	{
		tr: Stability_Tracker
		stability_tracker_init(&tr)
		defer stability_tracker_destroy(&tr)

		d1 := []Display_Span{
			{abs_start = 0, abs_end = 2, surface = "橋"},
			{abs_start = 2, abs_end = 3, surface = "を"},
			{abs_start = 3, abs_end = 4, surface = "み"},
		}
		stability_tracker_sample_spans(&tr, d1, "", 1)
		// Before Enter, pre_segs covers 4 runes ("橋をみ"), but Enter flushes pending 'n' -> 5 runes ("橋をみん").
		stability_tracker_capture_pre_spans(&tr, d1)
		stability_tracker_record_commit(&tr, "橋をみん", "はしをみん")

		counts := stability_tracker_finish(&tr)
		// Sample had non-final "橋を" at [0,3), final has single span "橋をみん" at [0,5).
		// Displayed prefix "橋を" is completely unchanged -> 0 changed!
		testing.expect_value(t, counts.chars_shown, i64(2))
		testing.expect_value(t, counts.chars_changed, i64(0))
		testing.expect_value(t, counts.boundary_changes, i64(1))
	}

	// (d) Identical inputs fed through engine.Display_Seg API and raw Display_Span API agree.
	{
		tr_eng: Stability_Tracker
		tr_raw: Stability_Tracker
		stability_tracker_init(&tr_eng)
		stability_tracker_init(&tr_raw)
		defer stability_tracker_destroy(&tr_eng)
		defer stability_tracker_destroy(&tr_raw)

		eng_segs := []engine.Session_Segment{
			{start = 0, end = 2, surface = "橋"},
			{start = 2, end = 3, surface = "を"},
			{start = 3, end = 6, surface = "渡る"},
		}
		raw_segs := []Display_Span{
			{abs_start = 0, abs_end = 2, surface = "橋"},
			{abs_start = 2, abs_end = 3, surface = "を"},
			{abs_start = 3, abs_end = 6, surface = "渡る"},
		}
		stability_tracker_sample(&tr_eng, eng_segs, "", 1)
		stability_tracker_sample_spans(&tr_raw, raw_segs, "", 1)

		eng_fin := []engine.Session_Segment{
			{start = 0, end = 2, surface = "箸"},
			{start = 2, end = 3, surface = "を"},
			{start = 3, end = 6, surface = "渡る"},
		}
		raw_fin := []Display_Span{
			{abs_start = 0, abs_end = 2, surface = "箸"},
			{abs_start = 2, abs_end = 3, surface = "を"},
			{abs_start = 3, abs_end = 6, surface = "渡る"},
		}
		stability_tracker_capture_pre(&tr_eng, eng_fin)
		stability_tracker_record_commit(&tr_eng, "箸を渡る", "はしをわたる")
		stability_tracker_capture_pre_spans(&tr_raw, raw_fin)
		stability_tracker_record_commit(&tr_raw, "箸を渡る", "はしをわたる")

		c_eng := stability_tracker_finish(&tr_eng)
		c_raw := stability_tracker_finish(&tr_raw)
		testing.expect_value(t, c_eng, c_raw)
		testing.expect_value(t, c_eng.chars_shown, i64(2))
		testing.expect_value(t, c_eng.chars_changed, i64(1))
	}

	// (e) Strict subsequence change over the same aligned reading span (e.g. "大い" -> "大きい")
	//     still counts as 1 changed character (never 0 when the displayed text differs).
	{
		tr: Stability_Tracker
		stability_tracker_init(&tr)
		defer stability_tracker_destroy(&tr)

		step_disp := []Display_Span{
			{abs_start = 0, abs_end = 4, surface = "大い"},
			{abs_start = 4, abs_end = 5, surface = "家"},
		}
		stability_tracker_sample_spans(&tr, step_disp, "", 1)

		final_disp := []Display_Span{
			{abs_start = 0, abs_end = 4, surface = "大きい"},
			{abs_start = 4, abs_end = 5, surface = "家"},
		}
		stability_tracker_capture_pre_spans(&tr, final_disp)
		stability_tracker_record_commit(&tr, "大きい家", "おおきいいえ")

		counts := stability_tracker_finish(&tr)
		testing.expect_value(t, counts.chars_shown, i64(2))
		testing.expect_value(t, counts.chars_changed, i64(1))
	}

	// (f) Partial kanji-to-kana / kana-to-kanji change inside an aligned span counts only the
	//     changed characters ("かえして" -> "返して" = 2, "機会が" -> "機械が" = 1).
	{
		tr: Stability_Tracker
		stability_tracker_init(&tr)
		defer stability_tracker_destroy(&tr)

		step_disp := []Display_Span{
			{abs_start = 0, abs_end = 4, surface = "機会が"},
			{abs_start = 4, abs_end = 8, surface = "かえして"},
			{abs_start = 8, abs_end = 10, surface = "来る"},
		}
		stability_tracker_sample_spans(&tr, step_disp, "", 1)

		final_disp := []Display_Span{
			{abs_start = 0, abs_end = 4, surface = "機械が"},
			{abs_start = 4, abs_end = 8, surface = "返して"},
			{abs_start = 8, abs_end = 10, surface = "来る"},
		}
		stability_tracker_capture_pre_spans(&tr, final_disp)
		stability_tracker_record_commit(&tr, "機械が返して来る", "きかいがかえしてくる")

		counts := stability_tracker_finish(&tr)
		// "機会が" (3) -> "機械が" (1 changed) + "かえして" (4) -> "返して" (2 changed) = 3/7.
		testing.expect_value(t, counts.chars_shown, i64(7))
		testing.expect_value(t, counts.chars_changed, i64(3))
	}
}

@(test)
test_p7_dict_and_model_typing_paths_agree_on_identical_input :: proc(t: ^testing.T) {
	md := build_eval_mock_dict()
	defer mock_dict_destroy(&md)
	// Mark bunsetsu boundaries after particles (rid=5 -> lid=3) and between nouns (rid=3 -> lid=3)
	// so live conversion produces multiple segments and exercises non-final sampling.
	pos_n := int(md.view.pos_count)
	for pair in ([2][2]int{{5, 3}, {3, 3}}) {
		bit := pair[0] * pos_n + pair[1]
		md.segmenter_bits[bit / 8] |= u8(1) << u32(bit % 8)
	}

	eng, err := engine.init(md.view)
	if !testing.expect(t, err == .None) {
		return
	}
	defer engine.destroy(&eng)

	// Deterministic no-op adapter that always prefers candidate 0 (dictionary top-1),
	// so live typing with model scoring produces the exact same display trace as dict-only typing.
	dummy: u8 = 0
	adp := model.Adapter{
		name = "noop-top0",
		info = proc(h: model.Handle) -> model.Info {
			_ = h
			return model.Info{name = "noop-top0", max_tokens = 256, backend = "fake", rank_deadline_ms = 60}
		},
		score = proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
			_ = h
			_ = cancel
			for i in 0 ..< len(r.candidates) {
				out[i] = model.Score{log_prob = -1.0 - f32(i) * 5.0, diverge_at = -1}
			}
			return .Done
		},
	}

	keys := "kyounokaigishiryou."
	rows := []Typing_Row{{keys = keys, expected = "今日の会議資料。"}}
	dict_st := evaluate_typing_set("test_dict", rows, &eng, false, false)

	// Run the exact same romaji input through the model-scoring session path with the shared tracker.
	sess, serr := engine.session_init(&eng, live = true, model_off = false)
	if !testing.expect(t, serr == .None) {
		return
	}
	defer engine.session_destroy(&sess)

	tracker: Stability_Tracker
	stability_tracker_init(&tracker)
	defer stability_tracker_destroy(&tracker)

	params := engine.default_rank_params()
	for bi in 0 ..< len(keys) {
		stability_tracker_capture_pre(&tracker, engine.session_display_segs(&sess))
		step, kerr := engine.session_key(&sess, engine.Key{kind = .Char, r = rune(keys[bi])})
		testing.expect_value(t, kerr, engine.Error.None)
		if step.inserted_reading != "" {
			stability_tracker_record_commit(&tracker, step.inserted, step.inserted_reading)
		}
		if step.effect.request {
			_, _, merr := engine.session_score_sync(&sess, adp, model.Handle(&dummy), "", "", params, 0)
			testing.expect_value(t, merr, engine.Error.None)
		}
		stability_tracker_sample(&tracker, engine.session_display_segs(&sess), step.pending, bi + 1)
	}
	stability_tracker_capture_pre(&tracker, engine.session_display_segs(&sess))
	fin, ferr := engine.session_key(&sess, engine.Key{kind = .Enter})
	testing.expect_value(t, ferr, engine.Error.None)
	if fin.inserted_reading != "" {
		stability_tracker_record_commit(&tracker, fin.inserted, fin.inserted_reading)
	}

	model_counts := stability_tracker_finish(&tracker)
	testing.expect(t, dict_st.non_final_chars_shown > 0)
	testing.expect_value(t, model_counts.chars_shown, dict_st.non_final_chars_shown)
	testing.expect_value(t, model_counts.chars_changed, dict_st.non_final_chars_changed)
	testing.expect_value(t, model_counts.boundary_changes, dict_st.boundary_only_changes)
}

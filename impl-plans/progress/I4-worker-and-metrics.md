# Progress: I4-worker-and-metrics

## Summary

Adopted M5 of `design-docs/reviews/astra-6.3/model.md`, P4 and P7 of `design-docs/reviews/astra-6.3/platform.md`, and LE13 of `design-docs/reviews/astra-6.3-logic/evidence.md`:

- **M5 (Certain worker result delivery without post-accept allocation)**: Pre-reserved `Result` storage inside `Job` (`job._result`) during `make_job`, before `publish` acquires `w.mu` or mutates `core/request.Slots`. If reservation fails, `make_job` cleans up all partial allocations and `publish` refuses the job cleanly (`(0, false)`). Replaced fallible `make_result` at all four delivery sites (`reload`, `handle_open`, `handle_score` completion, and `handle_score` third-failure waiting-job drop) with infallible, zero-allocation `prepare_result`. Added thread-safe failing-allocator tests covering reservation OOM, normal completion, reload (OOM rollback, waiting drop, and running cancel), failed open (explicit error, OOM open, and reload-to-none waiting drop), and the third consecutive failure with a waiting job — asserting exact single delivery per accepted job, zero duplicate deliveries, zero leaks, and clean ASan + TSan runs.
- **P4 (Single exact-byte decimal footprint helper)**: Centralized footprint evaluation in `cmd/konbu-eval/footprint.odin` (`evaluate_footprint`, `evaluate_dict_footprint`, `evaluate_model_footprint`). Compares raw integer `phys_footprint_bytes` directly against the exact decimal limits of design 16 (`60,000,000` / `40,000,000` B for dictionary; `160,000,000` / `110,000,000` B for default model), converts to decimal MB (`10^6` bytes) for display only across `main.odin`, `context.odin`, and `check_report.odin`, preserves raw byte fields in JSON, and reports missing measurements (`!metrics.ok`) as `unavailable` while failing the gate.
- **P7 & LE13 (Shared character-based display-change stability tracker)**: Extracted one shared `Stability_Tracker` in `cmd/konbu-eval/stability.odin` used by `eval:typing` (unified across JIS kana and romaji) and `eval:context` (keeping model-only flicker history and post-scoring sampling separate). The tracker aligns sampled non-final displays against committed final segments at common reading boundaries and counts changed displayed runes (with prefix-matched unaligned tails for non-final segments merged into a longer final segment) rather than penalizing unchanged text across segment merges or splits. Recorded old vs new counts across `eval/typing.tsv`, `eval/mozc.tsv`, and `eval:context` in `design-docs/measurements.md` with every character of difference explained by recorded display traces.

## What Was Built

1. **Pre-reserved `Result` ownership (`worker/job.odin`, `worker/worker.odin`)**
   - Added `_result: ^Result` to `Job`, allocated inside `make_job` (with `res._allocator = allocator`) under the existing rollback `defer if !published { free_job(building) }`.
   - Updated `free_job` to release `job._result` when still attached (covering refused publishes, superseded waiting jobs, invalidated waiting jobs, and `stop` cleanup).
   - Replaced `make_result` with infallible, allocation-free `prepare_result(job, delivery, status, scores)` that detaches `job._result`, initializes all `Result` fields, attaches `res.job = job`, and copies valid scores when `delivery == .Scores`.
   - Wired `prepare_result` into all four delivery sites in `worker/worker.odin` (`reload`, `handle_open`, `handle_score` for `run_job`, and `handle_score` for `dropped_job`), keeping all allocation and deallocation outside `w.mu` and preserving `core/request` unchanged.

2. **Failing-allocator worker tests (`worker/worker_test.odin`)**
   - Added thread-safe `Synced_Fail_Allocator` (`sync.Mutex`-protected arm/disarm/allow-N counter so it is race-free under TSan) and `assert_exact_single_deliveries`.
   - `test_m5_publish_refuses_on_reservation_oom_and_normal_completion`: exhaustively fails allocation `0..7` in `publish` (confirming all 8 allocations including `Result` reservation refuse cleanly with `waiting == 0` and zero leaks), verifies delivery of the accepted job while `fail_after_n == 0` (zero post-accept allocations), and verifies normal completion with `fail_all` armed while running.
   - `test_m5_reload_failed_open_and_third_failure_under_failing_allocator`: verifies reload OOM rollback (waiting job kept intact), reload waiting-job drop & running-job cancel under failing allocator, failed open (both `.Bad_Format` and OOM inside `mock_open`) + reload-to-`"none"` waiting-job drop under `fail_all`, and 3rd consecutive failure dropping a waiting job under `fail_all` with zero allocations and exact single delivery for every accepted ticket.

3. **Shared decimal footprint helper (`cmd/konbu-eval/footprint.odin`, `main.odin`, `context.odin`, `check_report.odin`)**
   - Added `DECIMAL_MB_BYTES :: 1_000_000`, exact design 16 byte constants (`DICT_FOOTPRINT_GATE_BYTES`, `DICT_FOOTPRINT_TARGET_BYTES`, `MODEL_FOOTPRINT_GATE_BYTES`, `MODEL_FOOTPRINT_TARGET_BYTES`), `Footprint_Eval`, `bytes_to_decimal_mb`, `evaluate_footprint`, `evaluate_dict_footprint`, `evaluate_model_footprint`, `footprint_gate_label`, and `footprint_target_label`.
   - Updated `main.odin`, `context.odin`, and `check_report.odin` to remove binary `1024 * 1024` divisions and `!metrics.ok || ...` pass-throughs, adding `"available"` to JSON memory output and reporting unavailable metrics cleanly in stdout and JSON.

4. **Shared character-level stability tracker (`cmd/konbu-eval/stability.odin`, `typing.odin`, `context.odin`)**
   - Implemented `Stability_Tracker` (`stability_tracker_init`, `reset`, `destroy`, `capture_pre`, `capture_pre_spans`, `record_commit`, `sample`, `sample_spans`, `finish`, `diff_traces`, `free_sample_diff_traces`) with flat `sample_segs` storage and stack-buffered rune-level LCS comparison.
   - Unified the duplicated JIS/romaji typing loop in `cmd/konbu-eval/typing.odin` and removed the duplicated `Model_Final_Seg` / `Model_Non_Final_Snap` / `capture_pre_m` / `record_commit_m` / inline matcher from `cmd/konbu-eval/context.odin`.
   - Added `--trace-stability` to `konbu-eval typing` (and trace output under `--verbose` in `konbu-eval context`) to dump every differing display between legacy segment matching and character-level tracking.

5. **Evaluator unit tests & measurements (`cmd/konbu-eval/metrics_test.odin`, `check_test.odin`, `design-docs/measurements.md`)**
   - `test_p4_footprint_decimal_boundaries_and_missing_metric`: tests all four exact boundaries (`40M`, `60M`, `110M`, `160M`), `+1` byte excesses, legacy binary MiB excesses (`60 MiB`, `160 MiB`), missing metrics (`ok == false` failing both dict and model gates and reporting `"UNAVAILABLE"` / `"unavailable"`), decimal MB formatting, and live Darwin metrics availability.
   - `test_p7_le13_merged_and_split_unchanged_segments_count_zero`: tests LE13's `[あ][い] -> [あい]` merge (`0` changed vs legacy `2`), split `[あい] -> [あ][い]` (`0`), multi-segment re-segmentation `[漢字][変換] -> [漢][字変][換]` (`0`), and non-final merged into final `[東京]+[と] -> [東京都]` (`0`).
   - `test_p7_le13_single_char_change_prefix_commit_pending_and_final_return`: tests single-char substitution (`東京都 -> 東京駅` = `1` vs legacy `3`), pending input exclusion, prefix-commit absolute offset shifting, last Return (both exact pre-Enter match and pending-`n` flush fallback), `engine.Session_Segment` vs raw span parity, strict-subsequence change (`大い -> 大きい` = `1`), and partial kanji/kana substitution (`機会が -> 機械が` = `1`, `かえして -> 返して` = `2`).
   - `test_p7_dict_and_model_typing_paths_agree_on_identical_input`: drives `evaluate_typing_set` and the model-scoring typing loop through `engine.Session` on identical romaji input with a deterministic top-0 adapter and asserts identical `chars_shown`, `chars_changed`, and `boundary_changes`.
   - Recorded old vs new stability counts with recorded display trace explanations and decimal footprint figures in `design-docs/measurements.md`.

## Commands Run and Results

| Command | Result | Key Metrics |
|---|---|---|
| `timeout -k 5 900 mise run dict:build` | PASS (exit 0) | `75,513,856` B deterministic, `verify` & `check-source` ok (`1,281,963` entries) |
| `timeout -k 5 900 mise run model:fetch` | PASS (exit 0) | `zenz-v3.5-xsmall` verified (`120,422,400` B, `178` tensors) |
| `timeout -k 5 900 mise run eval:dict` | PASS (exit 0) | `mozc` 218/307 (`71.01%`), `0` errors, p50 `0.0136 ms`, `phys_footprint = 3.10 MB` (`3,097,104 B`, `<= 60 MB` PASS, `<= 40 MB` met), `rss = 57.64 MB` (`57,638,912 B`), load `16.49/15.99/17.38` |
| `timeout -k 5 900 mise run eval:typing` | PASS (exit 0) | `323/323` romaji rules, `50/50` exact, `typing.tsv` non-final changed `30/7,026` (`0.43%`, was `287/7,026` = `4.08%`, gate `<= 10%` PASS, target `<= 5%` met), `mozc.tsv` `196/4,008` (`4.89%`, was `626/4,008` = `15.62%`), `fuzz_100k` passed |
| `timeout -k 5 900 mise run eval:context` | PASS (exit 0) | `mozc` `83.71%` (`257/307`), `context test` `74.56%` (`+29.82 pts`), `live_vs_classic` `230/230`, `typing_stability` `21/2,647` (`0.79%`, was `69/2,647` = `2.61%`, `0` flickers/bounces/settled changes), p50 `2.xx–3.92 ms`, `phys_footprint = 35.10 MB` (`35,095,272 B`, `<= 160 MB` PASS, `<= 110 MB` met), `rss = 67.45 MB`, load `17.84/16.46/17.50` |
| `timeout -k 5 900 mise run eval:check` | PASS (exit 0) | `correct` `0.703/1k` (`0` auto, `129/129` batches), `planted` `69.40%` (`121/121`), `doc_2000` `621.02 ms` (`62/62`), `footprint = 48.45 MB` decimal / `rss = 78.69 MB` |
| `timeout -k 5 900 mise run verify:safety` | PASS (exit 0) | `145` files, `0` findings, `6/6` checker tests, `7/7` safety example tests |
| `timeout -k 5 900 mise run verify:packages` | PASS (exit 0) | `106` production files, all package boundaries intact |
| `timeout -k 5 600 mise run test` | PASS (exit 0) | `180.71 s` total; `worker` `11/11` tests PASS in plain + ASan (`detect_stack_use_after_return=1`) + TSan; `cmd/konbu-eval` `6/6` tests PASS with `0B` leaked; all pooled & serial Odin groups, Python tests, and `coverage_negative.py` (`30/30`) PASS |

## Unverified

- Full `mise run coverage` was not run directly (per `.raven/workflow/current.json`, the workflow runs it immediately after this step; no files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified).
- Non-Darwin `!metrics.ok` build path (`cmd/konbu-eval/metrics_other.odin`) was not compiled on a non-Darwin OS, though `evaluate_footprint` with `Process_Metrics{ok = false}` is directly unit-tested in `test_p4_footprint_decimal_boundaries_and_missing_metric`.

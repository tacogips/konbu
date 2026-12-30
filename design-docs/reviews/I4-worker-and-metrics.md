# Independent Implementation Review: I4-worker-and-metrics

Date: 2026-12-28  
Slice: `I4-worker-and-metrics` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/I4-worker-and-metrics.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R6, R10), [design.md](../design.md) (Sections 9, 15, 16), [astra-6.3/model.md](astra-6.3/model.md) (M5), [astra-6.3/platform.md](astra-6.3/platform.md) (P4, P7), [astra-6.3-logic/evidence.md](astra-6.3-logic/evidence.md) (LE13), [measurements.md](../measurements.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **Once a job is accepted, its result needs no further allocation; `publish` refuses the job if the memory cannot be reserved. Tests with a failing allocator cover normal completion, reload, failed open and the third failure: no accepted job without its final notice, none with two, no leak, clean under both sanitizers (M5)**: **Met.**
   - **Pre-reserved `Result` ownership** ([worker/job.odin:41-55](../../worker/job.odin#L41-L55), [worker/job.odin:80-156](../../worker/job.odin#L80-L156), [worker/job.odin:158-240](../../worker/job.odin#L158-L240)):
     - `Job` carries `_result: ^Result`, allocated inside `make_job` (with `res._allocator = allocator`) before `publish` acquires `w.mu` or mutates `core/request.Slots`. Any OOM in `make_job` triggers the rollback `defer if !published { free_job(building) }`, freeing all partial allocations cleanly and causing `publish` to return `(0, false)`.
     - `free_job` frees `job._result` when still attached (refused `publish`, superseded waiting job, invalidated waiting job, and `stop` cleanup). `prepare_result` detaches `job._result` (`job._result = nil`), populates all `Result` fields in place (including copying scores into the fixed-size `res.scores` array when `delivery == .Scores`), attaches `res.job = job`, and never allocates. `free_result` calls `free_job(res.job)` (which sees `job._result == nil`) and then frees `res`, avoiding double-free.
   - **All four delivery sites allocation-free** ([worker/worker.odin:343-351](../../worker/worker.odin#L343-L351), [worker/worker.odin:601-608](../../worker/worker.odin#L601-L608), [worker/worker.odin:714-728](../../worker/worker.odin#L714-L728), [worker/dispatch_darwin.odin:39-49](../../worker/dispatch_darwin.odin#L39-L49)):
     - Fallible `make_result` is removed; all four delivery paths (`reload` synchronous waiting-job cancel, `handle_open` waiting-job drop on failed open or reload-to-none, `handle_score` running-job finish, and `handle_score` 3rd-failure waiting-job drop) call `prepare_result`, keeping all allocation and deallocation outside `w.mu`. `dispatch_to_main_queue` writes callback metadata into the pre-allocated `Result` and hands `rawptr(res)` directly to `dispatch_async_f` with no Odin heap allocation.
   - **Failing-allocator & sanitizer tests** ([worker/worker_test.odin:1605-2104](../../worker/worker_test.odin#L1605-L2104)):
     - `Synced_Fail_Allocator` (mutex-protected for TSan) and `assert_exact_single_deliveries` verify exact single delivery (`hits == 1`, `len(items) == freed == len(expected)`), zero post-accept allocations, and zero leaks across:
       - Exhaustive `publish` OOM (`0..7` = 8 allocations including `Result` reservation), plus normal completion under `fail_after_n == 0` and `fail_all` (`test_m5_publish_refuses_on_reservation_oom_and_normal_completion`).
       - Reload OOM rollback (waiting job intact), reload waiting-job drop + superseded running-job delivery and non-superseded running-job cancel under failing allocator, failed open (both explicit `.Bad_Format` and OOM inside `mock_open`) + reload-to-none waiting-job drop under `fail_all`, and 3rd consecutive failure dropping a waiting job under `fail_all` with `seen_f3 == 0` / `failed_f3 == 0` (`test_m5_reload_failed_open_and_third_failure_under_failing_allocator`).
     - Independently executed all 11 `worker` tests inline in plain, ASan (`detect_stack_use_after_return=1`), and TSan modes: all 11/11 passed in every mode with zero leaks and zero sanitizer findings.

2. **The footprint is compared in bytes with the decimal limits of design 16 by one helper. The exact limit passes, one byte more fails, and a missing measurement is reported and does not pass (P4)**: **Met.**
   - **Single exact-byte decimal helper** ([cmd/konbu-eval/footprint.odin:1-80](../../cmd/konbu-eval/footprint.odin#L1-L80)):
     - Defines `DECIMAL_MB_BYTES :: u64(1_000_000)` and exact design 16 byte limits (`60,000,000` / `40,000,000` B for dictionary; `160,000,000` / `110,000,000` B for default model).
     - `evaluate_footprint` compares `metrics.phys_footprint_bytes <= gate_limit_bytes` and `<= target_limit_bytes` directly in `u64` bytes, converts to decimal MB via `bytes_to_decimal_mb` for display only, and returns `available = false`, `gate_passed = false`, `target_met = false` (labels `"UNAVAILABLE"` / `"unavailable"`) when `!metrics.ok`.
   - **All evaluator callers updated** ([cmd/konbu-eval/main.odin:395-525](../../cmd/konbu-eval/main.odin#L395-L525), [cmd/konbu-eval/context.odin:1061-1308](../../cmd/konbu-eval/context.odin#L1061-L1308), [cmd/konbu-eval/check_report.odin:23-248](../../cmd/konbu-eval/check_report.odin#L23-L248)):
     - Confirmed zero remaining binary `1024 * 1024` conversions in production `cmd/konbu-eval/*.odin` files and zero `!metrics.ok || ...` gate bypasses.
     - JSON outputs preserve raw byte fields (`phys_footprint_bytes`, `rss_bytes`), add `"available"` / `"memory_available"`, report decimal MB, and fail `all_passed` when unavailable.
   - **Unit tests** ([cmd/konbu-eval/metrics_test.odin:13-133](../../cmd/konbu-eval/metrics_test.odin#L13-L133)):
     - `test_p4_footprint_decimal_boundaries_and_missing_metric` tests exact boundaries (`40M`, `60M`, `110M`, `160M`), `+1` byte excesses, legacy binary `60 MiB` / `160 MiB` rejections, `!ok` missing metrics failing both dict and model gates with `"UNAVAILABLE"` / `"unavailable"` labels, decimal MB conversion, and live Darwin metrics availability.

3. **Dictionary and model evaluation count display changes with one shared tracker, with its own tests for split and merged segments, prefix commits, pending input and the last Return. The tracker compares displayed characters, not segments (LE13): merging or splitting unchanged text counts zero, one changed character counts one. Old and new counts on the same input are reported, and every difference is explained by a recorded display (P7 + LE13)**: **Met.**
   - **Single shared tracker** ([cmd/konbu-eval/stability.odin:1-652](../../cmd/konbu-eval/stability.odin#L1-L652)):
     - `Stability_Tracker` owns `pre_segs`, `final_segs`, flat `sample_segs`, `samples`, and `committed_runes`.
     - `compare_sample_to_final` aligns sampled non-final spans against `final_segs` at common reading boundaries and delegates to `count_changed_displayed_runes`, which returns `0` for identical strings or unchanged prefixes of merged tails, computes rune-level `len(rs) - LCS(rs, target)` otherwise (clamping `target` to `len(rs)` when unaligned so trailing merged text cannot spuriously match), and guarantees at least `1` when an aligned span is a strict subsequence (`shown != final_s`).
     - Both dictionary evaluation ([cmd/konbu-eval/typing.odin:229-382](../../cmd/konbu-eval/typing.odin#L229-L382), unified across romaji and JIS kana) and model evaluation ([cmd/konbu-eval/context.odin:760-873](../../cmd/konbu-eval/context.odin#L760-L873), keeping model-only `observe_segs` flicker history and post-scoring sampling separate) use `Stability_Tracker`.
   - **Dedicated unit tests** ([cmd/konbu-eval/metrics_test.odin:139-540](../../cmd/konbu-eval/metrics_test.odin#L139-L540)):
     - `test_p7_le13_merged_and_split_unchanged_segments_count_zero` covers `[あ][い] -> [あい]` (0 vs legacy 2), split `[あい] -> [あ][い]` (0), multi-segment re-segmentation `[漢字][変換] -> [漢][字変][換]` (0), and non-final merged into final `[東京]+[と] -> [東京都]` (0).
     - `test_p7_le13_single_char_change_prefix_commit_pending_and_final_return` covers single-char substitution (`東京都 -> 東京駅` = 1 vs legacy 3), pending consonant exclusion, prefix commit offset shifting, last Return (exact pre-Enter match and pending-`n` flush fallback), `Session_Segment` vs `Display_Span` parity, strict-subsequence change (`大い -> 大きい` = 1), and partial substitution (`機会が -> 機械が` = 1, `かえして -> 返して` = 2).
     - `test_p7_dict_and_model_typing_paths_agree_on_identical_input` verifies identical `chars_shown`, `chars_changed`, and `boundary_changes` between `evaluate_typing_set` and the model-scoring `engine.Session` loop on identical romaji input with a top-0 adapter.
   - **Old vs new counts & recorded display explanations** ([design-docs/measurements.md:313-370](../../design-docs/measurements.md#L313-L370)):
     - Independently ran `.raven/konbu-eval typing --trace-stability` and `.raven/konbu-eval context --verbose` and audited every differing sample against the table in `design-docs/measurements.md`:
       - `eval/typing.tsv`: `7,026` shown, `287` (`4.08%`) old → `30` (`0.43%`) new (`−257` = `−241` across `85` boundary-only samples + `−16` across `8` partial samples; `0` anomalies).
       - `eval/mozc.tsv`: `4,008` shown, `626` (`15.62%`) old → `196` (`4.89%`) new (`−430` = `−359` across `150` boundary-only samples + `−71` across `43` partial samples; `0` anomalies).
       - `eval:context`: `2,647` shown, `69` (`2.61%`) old → `21` (`0.79%`) new (`−48` = `−25` across `11` boundary-only samples + `−23` across `9` partial samples; `0` anomalies).

4. **No theorem, invariant, witness, fault probe, test, threshold or gate is removed or weakened, and the coverage figures do not fall**: **Met.**
   - No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified by this slice; all thresholds in [coverage/thresholds.json](../../coverage/thresholds.json) and all evaluation gates in `cmd/konbu-eval` are preserved or tightened (footprint gates tightened from binary MiB to exact decimal MB and failing on unavailable metrics).

---

## Independent Verification Commands Run

- `python3 -B scripts/odin-build.py test cmd/konbu-eval $tflags -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`: PASS (exit 0; `6/6` tests passed, `0B` leaked across all tests).
- `python3 -B scripts/odin-build.py test worker $tflags -define:ODIN_TEST_INLINE=true` (plain, ASan with `ASAN_OPTIONS=detect_stack_use_after_return=1`, and TSan): PASS (exit 0; `11/11` tests passed in all three configurations, `0` leaks, `0` sanitizer findings).
- `.raven/konbu-eval typing --dict .raven/konbu.dict --eval-dir eval --out /dev/null --trace-stability` and `.raven/konbu-eval context --dict .raven/konbu.dict --model-dir .raven/models/zenz-v3.5-xsmall --eval-dir eval --out /dev/null --verbose`: PASS (exit 0); every single differing sample reconciled to the exact integer counts reported in [design-docs/measurements.md](../measurements.md#L325-L331) with `0` anomalies (`new > old`).
- `python3 -B .agents/odin-safety/check.py` and `python3 -B scripts/verify_packages.py`: PASS (exit 0; `145` files / `0` safety findings, `106` Darwin production files checked, all package boundaries intact).
- Verified `.raven/workflow/verify.log` (`mise run test`, `mise run coverage`, `mise run dict:build`, `mise run model:fetch`, `mise run eval:dict`, `mise run eval:typing`, `mise run eval:context`, `mise run verify:safety` all exited `0`, and all slice file timestamps `<= 22:12:12` predate `.raven/coverage/report.json` at `22:36:49` and `.raven/workflow/verify.log` at `22:37:41`), zero conflict markers, and zero `.main-version` files.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `elapsed_seconds = 121.32`):

- **Overall (9 `core/*` packages, 75 procedures)**:
  - `core_entries_pct`: `100.00%` (`75/75`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`75/75`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`92/92`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`75/75`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.08%` (`215/217` non-equivalent; `218` counted, `1` equivalent = `0.46%` `<= 10.0%`, threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (`75/75`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`33/33`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.96%` (`285/288`, threshold `>= 95.0%`)
  - `core_lines`: `2,549/38,099` (`6.69%`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 12`, `checked_declarations = 4,062`, `problems = []`
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), `6/6` extractions fresh, `6/6` compiled proofs verified (`reused` with always-on `CheckAll.lean` audit passing), `50/50` functional theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`dict` `21/22`, `kana` `15/15`, `lattice` `26/26`, `rank` `8/8`, `segs` `15/15`, `text` `21/21`).
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `37/37` procedures mapped (`0` exemptions), `3/3` extractions fresh, `7/7` Apalache checks passing (`compose_spec` depth `4`, `fix_check_spec` / `fix_reject_spec` / `fix_apply_spec`×3 depth `4`, `request_spec` depth `7`), `21/21` witnesses reached (`compose` `9/9`, `fix` `9/9`, `request` `3/3`), `37/37` fault probes passed, `33/33` actions reached (`100.0%`), `285/288` branches reached (`98.96%`: `compose` `115/118`, `fix` `120/120`, `request` `50/50`), `109/110` non-equivalent mutants killed (`compose` `44/45` with `1` justified equivalent in `compose.settle:322`, `fix` `44/45`, `request` `21/21`).
- **Assessment**: Coverage is intact and meets every threshold. `I4-worker-and-metrics` modifies no `core/*` packages (`core/request` remains `7/7` mapped, depth `7`, `7/7` actions, `50/50` branches, `21/21` mutants killed, `3/3` witnesses, `7/7` fault probes), introduces zero exemptions, weakens no proofs/invariants/thresholds, and closes the native post-accept allocation gap outside `core/request`.

---

## Findings

None.

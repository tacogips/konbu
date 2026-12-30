# L5-correction-bugs Progress

Date: 2026-12-28
Slice: `L5-correction-bugs` — The correction check reports what it really checked.

## Summary

Fixed all six findings in scope for `L5-correction-bugs` at their root causes:
- Typing review (`design-docs/reviews/astra-6.3-logic/typing.md`): **LT13**, **LT14**, **LT16**
- Model review (`design-docs/reviews/astra-6.3-logic/model.md`): **LM1**
- Evidence review (`design-docs/reviews/astra-6.3-logic/evidence.md`): **LE1**, **LE14**

Every finding was first reproduced by a test that failed on the unfixed code, then repaired and verified across unit tests, sanitizer builds (`worker` plain + ASan + TSan), `mise run verify:packages`, `mise run verify:safety`, `mise run model:conformance all` (`zenz-v3.5-xsmall` and `nagamochi-v1-stage2`), `mise run eval:check`, grouped `--tune-sweep`, real-model `konbu-cli check` (40 emoji, 70 `☃`, 70 `㍻`), and `mise run test`. No theorem, invariant, witness, fault probe, test, threshold, or gate was removed or weakened, and `core/` was not modified.

## Reproduction on Unfixed Code (Before Fix)

Each finding was reproduced with a dedicated test against the unfixed implementation:

| Finding | Reproduction Test | Failure on Old Code |
|---|---|---|
| **LT13** | `correct.test_lt13_failed_cancelled_late_batches_incomplete` | `expected res.stats.parts_checked to be 0, got 1` for `.Deadline`, `.Cancelled`, `.Failed`, and mixed-success 2-batch sentence; `status must report incomplete on failed/cancelled/deadline batch`; `failed check must not report clean No findings` |
| **LT14** | `correct.test_lt14_exact_token_budget_bmp_emoji_and_boundaries` | 70×`☃`+`機械`: `parts_skipped_tokens` 0 vs 1, `parts_checked` 1 vs 0, `batches_built` 1 vs 0, `batches_failed` 1 vs 0, `vtm.calls` 1 vs 0; 40×`😀`+`機械`: `parts_skipped_tokens` 1 vs 0, `parts_checked` 0 vs 1, `batches_done` 0 vs 1, `len(findings)` 0 vs 1 |
| **LT16** | `correct.test_lt16_linear_utf16_and_left_context_work` | Failed all four linear work and scaling assertions on 500/1,000/2,000 `。` parts (old code visited `24,000,000` UTF-16 bytes and `1,999,000` left-context runes for 2,000 parts, ~4× scaling from 1,000 to 2,000) |
| **LM1** | `worker.test_lm1_oversized_requests_leave_worker_ready` | `expected snap_after.model_state to be Ready, got Off`, `expected snap_after.fails to be 0, got 3`, `valid rank after 3 oversized sentences must be accepted` (3 oversized requests tripped the 3-failure rule and refused the subsequent valid `Rank`) |
| **LE1** | `konbu_eval.test_le1_failing_adapter_and_empty_emoji_fail_eval_check` | All-failing adapter passed `doc2k_ok` and `emoji_ok`; LE1 broken adapter (failing all `correct.tsv` batches and timing out `doc_2000`) passed `all_gates_pass` and `doc2k_ok`; 0-finding emoji adapter passed `emoji_ok` and `all_gates_pass` |
| **LE14** | `konbu_eval.test_le14_grouped_sweep_matches_and_counts_preparations` | `expected row_preps to be 6, got 48` (unfixed sweep prepared and scored every tune row 16 times across 16 points instead of once per distinct preparation group) |

## Root Causes & Fixes Implemented

1. **Exact tokenizer budget check (`model.Adapter.fits`) & worker non-failure oversized handling (LT14, LM1)**
   - `model/model.odin`: Added `fits: proc(h: Handle, r: Request) -> bool` to `model.Adapter` to check whether a request (reading, trimmed context, and every candidate) fits within the open model's exact token budget using its compiled tokenizer without running inference, mutating cached state, or submitting GPU work.
   - `model/zenz/tokenizer.odin`, `model/zenz/engine.odin`, `model/zenz/metal/metal_darwin.odin`, `model/zenz/metal/encode_darwin.odin`: Implemented `zenz.request_fits` over the exact `encode_candidate` and `build_prompt_tokens` logic, wired into `accelerate_adapter`, `plain_adapter`, and `zenz_metal.adapter` (with CPU fallback delegation). Added `zenz.test_fits_exact_255_256_257_boundaries`.
   - `model/rwkv/prompt.odin`, `model/rwkv/engine.odin`, `model/rwkv/metal/metal_darwin.odin`, `model/rwkv/metal/encode_darwin.odin`: Implemented `rwkv.request_fits` over `encode_candidate` and `build_prompt_tokens`, wired into `accelerate_adapter`, `plain_adapter`, and `rwkv_metal.adapter`. Added `rwkv.test_fits_exact_255_256_257_boundaries`.
   - `model/fake.odin` & `model/conformance.odin`: Implemented `fake_fits` matching `fake_score`, and extended `model.run_conformance` to verify `adapter.fits != nil`, `fits == true` on valid requests, and `fits == false` alongside `score == .Failed` on oversized requests (preserving conformance test 11).
   - `worker/job.odin` & `worker/worker.odin`: Added `Result_Status.Too_Long`. In `handle_score`, checks `active_adapter.fits(active_handle, mreq)` before invoking `score`; oversized requests skip `score`, finish `core/request` with non-failure `.Cancelled` (never incrementing `slots.fails`, keeping `core/request` unchanged), and report `.Too_Long` (unless superseded/reloaded). Three oversized requests leave the worker `Ready` with `fails == 0`.
   - `correct/correct.odin`: Added `fits_proc` / `fits_handle` preflight on `Checker` (wired automatically by `run_sync` and `run_sync_scored`), checking candidate 0 and all retained replacements up to the 32-batch cap before building batches. Removed the broken non-BMP 4× fallback penalty so 40 emoji are never falsely rejected before the tokenizer. Added `apply_batch_over_budget` for async callers receiving `worker.Result_Status.Too_Long`.

2. **Accurate part/batch completion tracking & incomplete status (LT13)**
   - `correct/correct.odin` & `correct/scored.odin`: Added `parts_partial` and `parts_failed` to `Check_Stats` and `check_is_incomplete(stats)`. `finish_active_part` increments `parts_checked` only when all batches of the part succeeded, `parts_partial` when some succeeded and some failed/missed, and `parts_failed` when all failed (or analysis failed), while preserving findings harvested from completed batches. Updated `status_message` to explicitly report `"Check incomplete"` with failed/partial/over-limit counts whenever `check_is_incomplete(stats)` is true.

3. **Linear-time UTF-16 offsets & backwards left-context scan (LT16)**
   - `correct/spans.odin` & `correct/recovery.odin`: Extracted span splitting and context trimming into `correct/spans.odin` (keeping all production files under 1,000 lines). Replaced repeated from-zero `text.utf16_of_byte` scans with a cumulative byte/UTF-16 cursor over disjoint spans in `split_sentences` and a cumulative segment cursor starting from `part.utf16_start` in `analyse_sentence` (retaining Lean-verified `core/text.utf16_of_byte`). Rewrote `build_trimmed_left_context` to decode backwards with `utf8.decode_last_rune_in_string` until the paragraph boundary or 40-rune limit. Added `Work_Counters` (`utf16_bytes_visited`, `left_ctx_runes_read`) on `Checker` and verified linear scaling (`12,000` UTF-16 byte visits and `79,180` left-context rune reads on 2,000 `。` parts vs `24,000,000` and `1,999,000` before) and exact offset/context parity on mixed BMP, emoji, CJK Ext B, whitespace, and newlines.

4. **`eval:check` completeness gates, deterministic emoji finding & grouped tune sweep (LE1, LE14)**
   - `correct/scored.odin`: Added `Scored_Check`, `run_sync_scored`, `rescore_findings`, and shared `select_top_findings` so raw quantized log-probabilities can be replayed through any post-scoring thresholds with bit-for-bit identical results to `run_sync`.
   - `cmd/konbu-eval/check.odin`, `cmd/konbu-eval/check_sweep.odin`, `cmd/konbu-eval/check_report.odin`:
     - Added independent completeness gates (`gate_correct_complete`, `gate_planted_complete`, `gate_completeness`, `doc2k_ok`) enforcing 0 row errors, 0 failed/missed/cut batches, 0 skipped/partial/failed parts, 0 capped alternatives, expected row/split counts, and canonical corpus minimums.
     - Required the emoji scenario (`"😀🎉貴重な機械を逃した𠀋。"`) to complete with 0 failed batches, `len(findings) >= 1`, exact UTF-16 offsets for every finding, and the deterministic target finding `機械 -> 機会` at `byte=[17,23)`, `u16=[7,9)`.
     - Grouped `--tune-sweep` by preparation settings `(alt_cost_limit, check_pure_hiragana)`, running `correct.run_sync_scored` once per group per tune row (`216` preparations for 16 points × 108 tune rows, down from `1,728`), replaying `rescore_findings` for every point, preserving tune/test isolation, and failing the sweep if any group is incomplete.
   - `scripts/packages.json` & `cmd/konbu-eval/check_test.odin`: Added pooled test group `"eval"` for `cmd/konbu-eval` with unit tests covering LE1 (all-failing adapter exiting non-zero, LE1 mixed adapter, 0-finding emoji, truncated canonical corpus, and passing control) and LE14 (16-point grouped vs direct cell-by-cell equivalence, 2-group prep count, tune/test isolation, and failed-group invalidation).

5. **Documentation & measurements**
   - `design-docs/design.md`: Updated §§8.2, 9.1, and 10.2 to document `Adapter.fits`, worker `.Too_Long` non-failure handling, and incomplete check status/part tracking.
   - `design-docs/measurements.md`: Recorded the post-fix `eval:check` verification figures, grouped tune-sweep row preparation count (`216`), and LT16 linear work counts.

## Changed Files

- `model/model.odin`
- `model/fake.odin`
- `model/conformance.odin`
- `model/zenz/tokenizer.odin`
- `model/zenz/engine.odin`
- `model/zenz/zenz_test.odin`
- `model/zenz/metal/metal_darwin.odin`
- `model/zenz/metal/encode_darwin.odin`
- `model/rwkv/prompt.odin`
- `model/rwkv/engine.odin`
- `model/rwkv/rwkv_test.odin`
- `model/rwkv/metal/metal_darwin.odin`
- `model/rwkv/metal/encode_darwin.odin`
- `worker/job.odin`
- `worker/worker.odin`
- `worker/worker_test.odin`
- `correct/spans.odin`
- `correct/recovery.odin`
- `correct/correct.odin`
- `correct/scored.odin`
- `correct/correct_test.odin`
- `cmd/konbu-eval/check.odin`
- `cmd/konbu-eval/check_sweep.odin`
- `cmd/konbu-eval/check_report.odin`
- `cmd/konbu-eval/check_test.odin`
- `scripts/packages.json`
- `design-docs/design.md`
- `design-docs/measurements.md`
- `impl-plans/progress/L5-correction-bugs.md`

## Commands Run & Results

All commands ran in the foreground from `/Users/taco/gits/tacogips/konbu-lanes/a/konbu`:

| Command | Result | Summary |
|---|---|---|
| `timeout -k 5 900 mise run verify:packages` | PASS (exit 0) | 104 production files checked; all package boundaries and `eval` test group verified |
| `timeout -k 5 900 mise run verify:safety` | PASS (exit 0) | `odin safety: 142 files, 0 findings`; 6 Python checker tests + 7 Odin safety tests + all strict `odin check`s passed |
| `timeout -k 5 900 mise run eval:check` | PASS (exit 0) | Includes `dict:build`, `model:fetch`, `build:eval`, `test_eval_check.py`. `correct.tsv` 129/129 batches complete (`0.703/1k` all, `0.000/1k` tune, `1.397/1k` test, `auto=0`); `planted.tsv` 121/121 complete (`69.40%` all, `71.88%` tune, `67.14%` test); `doc_2000` 58/58 parts, 62/62 batches, `383.14 ms` (`ok=true`); `no_model=true`, `over_token_limit=true`, `emoji_non_bmp=true (findings=1)`, `completeness=true`; load `35.11/28.82/30.04` |
| `.raven/konbu-eval check --dict .raven/konbu.dict --model-dir .raven/models/zenz-v3.5-xsmall --eval-dir eval --tune-sweep` | PASS (exit 0) | All 16 tune-sweep cells identical to prior published table; `sweep row preparations: 216 (complete=true)` |
| `.raven/konbu-cli check` on 40×`😀`+`貴重な機械を逃した。`, 70×`☃`+`機械`, 70×`㍻`+`橋を渡る。` | PASS (exit 0) | 40 emoji fit and found `機械 -> 機会` at `byte=[169,175)`, `u16=[83,85)` (`1 of 1 parts checked`); 70 `☃` and 70 `㍻` both skipped cleanly as `Check incomplete: no findings from checked batches (0 of 1 parts checked, 1 part over token limit)` |
| `timeout -k 5 900 mise run model:conformance all` | PASS (exit 0) | `zenz-v3.5-xsmall` (accelerate, plain, metal, cancel, parity, Accelerate p50 `10.974 ms <= 20 ms` at load `33.38`) and `nagamochi-v1-stage2` (rwkv accelerate, plain, metal) all passed including new `adapter.fits` conformance checks (an earlier run under load `52.04` passed all functional conformance checks and saw Accelerate p50 `24.730 ms`; re-run at load `33.38` passed at `10.974 ms`) |
| `timeout -k 5 600 mise run test` | PASS (exit 0) | Full offline suite passed (339.49s under load `51.55`): `verify:packages`, `verify:safety`, Python suites, pooled Odin groups (`cli`, `model`, `dict`, `eval`, `request`, `fix`, `odin-scan`, `settings`), `imk` debug+release, `worker` plain + ASan + TSan (9/9 each), `panel`, `konbu-ui`, `test_ui.py`, and `coverage_negative.py` (26/26) |

## Unverified / Deferred

- Full `mise run coverage` was intentionally not run inside this step per `.raven/workflow/current.json` (the workflow runs it after this step returns; no files under `core/`, `proofs/`, `specs/`, or `coverage/` were modified).
- End-to-end integration of `correct.Checker` with `core/fix`, `worker`, `panel`, and `imk` inside the installed macOS InputMethodKit bundle belongs to slice `S10` and manual owner verification.

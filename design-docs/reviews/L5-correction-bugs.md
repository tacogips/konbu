# Independent Implementation Review: L5-correction-bugs

Date: 2026-12-28  
Slice: `L5-correction-bugs` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/L5-correction-bugs.md))  
Reviewed against: [requirements.md](../requirements.md) (R5, R7, R10), [design.md](../design.md) (§§8.2, 8.3, 9.1, 10.1–10.3, 15, 16), [typing.md](astra-6.3-logic/typing.md) (LT13, LT14, LT16), [model.md](astra-6.3-logic/model.md) (LM1), [evidence.md](astra-6.3-logic/evidence.md) (LE1, LE14), [measurements.md](../measurements.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **Each finding is first reproduced by a test that fails on the old code. The progress file names test and result for every finding**: **Met.**
   - [impl-plans/progress/L5-correction-bugs.md](../../impl-plans/progress/L5-correction-bugs.md#L16-L25) records the dedicated reproduction test and concrete pre-fix failure for all six findings:
     - **LT13**: `correct.test_lt13_failed_cancelled_late_batches_incomplete` ([correct/correct_test.odin:711-795](../../correct/correct_test.odin#L711-L795))
     - **LT14**: `correct.test_lt14_exact_token_budget_bmp_emoji_and_boundaries` ([correct/correct_test.odin:797-952](../../correct/correct_test.odin#L797-L952))
     - **LT16**: `correct.test_lt16_linear_utf16_and_left_context_work` ([correct/correct_test.odin:954-1028](../../correct/correct_test.odin#L954-L1028))
     - **LM1**: `worker.test_lm1_oversized_requests_leave_worker_ready` ([worker/worker_test.odin:1525-1600](../../worker/worker_test.odin#L1525-L1600))
     - **LE1**: `konbu_eval.test_le1_failing_adapter_and_empty_emoji_fail_eval_check` ([cmd/konbu-eval/check_test.odin:329-400](../../cmd/konbu-eval/check_test.odin#L329-L400))
     - **LE14**: `konbu_eval.test_le14_grouped_sweep_matches_and_counts_preparations` ([cmd/konbu-eval/check_test.odin:402-472](../../cmd/konbu-eval/check_test.odin#L402-L472))
   - All six tests plus `zenz.test_fits_exact_255_256_257_boundaries`, `rwkv.test_fits_exact_255_256_257_boundaries`, and `correct.test_scored_check_rescore_matches_run_sync` run as part of `mise run test` (`cli`, `model`, `eval`, and `worker` groups).

2. **Text with a failed, cancelled or late batch is not reported as checked. The status says that the check is incomplete; findings of the other batches stay**: **Met.**
   - [correct/correct.odin:129-156](../../correct/correct.odin#L129-L156) extends `Check_Stats` with `parts_partial` and `parts_failed` and adds `check_is_incomplete(stats)`.
   - [correct/correct.odin:508-534](../../correct/correct.odin#L508-L534) (`finish_active_part`) harvests findings from succeeded batches before classifying the part: `parts_checked` is incremented only when `active_batches_failed == 0`; mixed-success parts increment `parts_partial` while keeping harvested findings; all-failed parts increment `parts_failed`.
   - [correct/scored.odin:465-520](../../correct/scored.odin#L465-L520) (`status_message`) reports `"Check incomplete: ..."` (or `"Check incomplete — stopped early ..."`) with partial/failed/over-limit counts whenever `check_is_incomplete(stats)` is true.
   - `correct.test_lt13_failed_cancelled_late_batches_incomplete` verifies `.Deadline`, `.Cancelled`, `.Failed`, and a 2-batch mixed-success sentence (`parts_checked == 0`, `parts_partial == 1`, findings preserved, incomplete status).

3. **Whether a sentence fits is decided with the tokenizer of the open model, exactly at 255, 256 and 257 tokens. Sentences that do not fit are counted as unchecked and never count as a failure of the model: three of them leave it Ready. Forty emoji fit**: **Met.**
   - [model/model.odin:49-59](../../model/model.odin#L49-L59) adds `Adapter.fits: proc(h: Handle, r: Request) -> bool`.
   - [model/zenz/tokenizer.odin:243-266](../../model/zenz/tokenizer.odin#L243-L266) and [model/rwkv/prompt.odin:265-288](../../model/rwkv/prompt.odin#L265-L288) implement `request_fits` over the exact `encode_candidate` + `build_prompt_tokens` logic used by `score_handle`, wired into `plain_adapter`, `accelerate_adapter`, `zenz_metal.adapter` ([model/zenz/metal/encode_darwin.odin:510-520](../../model/zenz/metal/encode_darwin.odin#L510-L520)), and `rwkv_metal.adapter` ([model/rwkv/metal/encode_darwin.odin:614-624](../../model/rwkv/metal/encode_darwin.odin#L614-L624)) without inference, state mutation, or GPU command buffers. `model.run_conformance` ([model/conformance.odin:84-86](../../model/conformance.odin#L84-L86), [model/conformance.odin:292-308](../../model/conformance.odin#L292-L308)) enforces `adapter.fits != nil` and agreement on valid vs oversized requests.
   - [model/zenz/zenz_test.odin:525-587](../../model/zenz/zenz_test.odin#L525-L587) and [model/rwkv/rwkv_test.odin:350-398](../../model/rwkv/rwkv_test.odin#L350-L398) verify exact 255/256/257 boundaries across both `adp.fits` and `adp.score`.
   - [correct/correct.odin:334-399](../../correct/correct.odin#L334-L399) (`sentence_fits_model`) preflights candidate 0 and all retained replacements up to the 32-batch cap with `adapter.fits` (wired automatically by `run_sync` and `run_sync_scored`), removes the broken non-BMP 4× fallback penalty, and adds `apply_batch_over_budget` ([correct/correct.odin:801-826](../../correct/correct.odin#L801-L826)) for async `worker.Result_Status.Too_Long` without double-counting `protected_runes`.
   - [worker/job.odin:18-27](../../worker/job.odin#L18-L27) and [worker/worker.odin:610-722](../../worker/worker.odin#L610-L722) add `Result_Status.Too_Long`. `handle_score` checks `active_adapter.fits` before calling `score`; oversized inputs skip `score`, finish `core/request` with non-failure `.Cancelled` (preserving `slots.fails` without modifying `core/request`), and deliver `.Too_Long` (unless superseded -> `.Stale` or reloaded -> `.Cancelled`). `worker.test_lm1_oversized_requests_leave_worker_ready` confirms three oversized requests leave the worker `Ready` with `fails == 0` and a subsequent `Rank` returns `.Scores` (passing plain, ASan, and TSan).
   - Independently verified with real `zenz-v3.5-xsmall` via `.raven/konbu-cli check`: 40×`😀` + `貴重な機械を逃した。` fits (`1 of 1 parts checked`, finds `機械 -> 機会` at `byte=[169,175)`, `u16=[83,85)`), while 70×`☃` + `機械` and 70×`㍻` + `橋を渡る。` are both skipped cleanly as `Check incomplete: no findings from checked batches (0 of 1 parts checked, 1 part over token limit)`.

4. **eval:check fails when an expected batch did not finish, a set is incomplete or the emoji case gives no finding. With an adapter that fails every batch it exits with an error; this is a test**: **Met.**
   - [cmd/konbu-eval/check.odin:160-228](../../cmd/konbu-eval/check.odin#L160-L228) and [cmd/konbu-eval/check.odin:552-662](../../cmd/konbu-eval/check.odin#L552-L662) enforce `correct_set_complete`, `planted_set_complete`, `doc2k_ok`, `over_token_ok`, `emoji_ok` (requiring `len(findings) >= 1`, exact `text.utf16_of_byte` agreement for every finding, and deterministic target `機械 -> 機会` at `byte=[17,23)`, `u16=[7,9)` in `"😀🎉貴重な機械を逃した𠀋。"`), and `gate_completeness`, exiting non-zero when `all_gates_pass` is false.
   - [cmd/konbu-eval/check_test.odin:329-400](../../cmd/konbu-eval/check_test.odin#L329-L400) (`test_le1_failing_adapter_and_empty_emoji_fail_eval_check`, wired into `mise run test` via the `eval` test group in [scripts/packages.json:33-37](../../scripts/packages.json#L33-L37)) tests an all-failing adapter exiting non-zero, the LE1 broken-correct/timed-out-doc2k adapter, a 0-finding emoji adapter, a truncated canonical corpus, and a passing control.

5. **The sweep prepares and scores each row once per group of equal settings with the same results as before. Finding offsets grows linearly with the length of the selection, shown by a count of work**: **Met.**
   - [correct/scored.odin:1-450](../../correct/scored.odin#L1-L450) adds `Scored_Check`, `run_sync_scored`, `rescore_findings`, and shared `select_top_findings` matching `harvest_active_part_findings` / `findings` bit-for-bit.
   - [cmd/konbu-eval/check_sweep.odin:267-391](../../cmd/konbu-eval/check_sweep.odin#L267-L391) (`run_sweep_eval`) groups sweep points by all preparation-affecting settings `(alt_cost_limit, check_pure_hiragana)`, prepares/scores each tune row once per group (never touching test rows), replays `rescore_findings`, and invalidates all dependent points on incomplete scoring. Independently re-run on real `zenz-v3.5-xsmall`: all 16 rows match the prior published table identically with `sweep row preparations: 216 (complete=true)` (down from 1,728).
   - [correct/spans.odin:25-208](../../correct/spans.odin#L25-L208) and [correct/recovery.odin:520-615](../../correct/recovery.odin#L520-L615) compute cumulative UTF-16 offsets over disjoint spans using Lean-verified `core/text.utf16_of_byte` and scan left context backwards up to `MAX_CONTEXT_RUNES` (40) or paragraph boundary. `correct.test_lt16_linear_utf16_and_left_context_work` verifies linear work counts on 500/1,000/2,000 `。` parts (`<= 2×` selection bytes, `<= 2.2×` scaling from 1,000 to 2,000) and exact offset/context parity on mixed BMP, emoji, CJK Ext B, whitespace, and newlines.

6. **eval:check passes its unchanged gates again, with the new figures in design-docs/measurements.md**: **Met.**
   - Verified in `.raven/workflow/verify.log` and `.raven/eval/check.json`: `correct.tsv` `0.703/1k` all / `0.000/1k` tune / `1.397/1k` test / `auto=0` (`129/129` batches complete); `planted.tsv` `69.40%` all / `71.88%` tune / `67.14%` test (`121/121` complete); `doc_2000` `58/58` parts, `62/62` batches, `329.23 ms`, `ok=true`; `no_model=true`, `over_token_limit=true`, `emoji_non_bmp=true (findings=1)`, `completeness=true`, `all_passed=true`.
   - [design-docs/measurements.md:208-229](../measurements.md#L208-L229) records the post-fix verification figures, grouped sweep work count (`216`), and LT16 work counts (`12,000` UTF-16 byte visits, `79,180` left-context rune reads).

7. **No theorem, invariant, witness, fault probe, test, threshold or gate is removed or weakened, and the coverage figures do not fall**: **Met.**
   - `core/`, `proofs/`, `specs/`, `replay/`, `coverage/map.json`, and `coverage/thresholds.json` were not modified.
   - All existing quality thresholds and gates are unchanged and strengthened by the completeness and deterministic emoji gates; `design-docs/design.md` (§§8.2, 9.1, 10.2) accurately documents the additions.

---

## Independent Verification Commands Run

- `python3 -B scripts/odin-build.py test correct $(python3 -B scripts/odin_flags.py test) -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`: PASS (`12/12` tests, `0B` leaked).
- `python3 -B scripts/odin-build.py test cmd/konbu-eval $(python3 -B scripts/odin_flags.py test) -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`: PASS (`2/2` tests, `0B` leaked).
- `python3 -B scripts/odin-build.py test worker $(python3 -B scripts/odin_flags.py test) -debug -sanitize:address -define:ODIN_TEST_INLINE=true` and `-sanitize:thread`: PASS (`9/9` tests each under ASan and TSan).
- Real-model `.raven/konbu-cli check` on 40×`😀`+`貴重な機械を逃した。`, 70×`☃`+`機械`, and 70×`㍻`+`橋を渡る。`: PASS (40 emoji fit and found `機械 -> 機会` at `byte=[169,175)`, `u16=[83,85)`; 70 `☃` and 70 `㍻` both skipped cleanly as over token limit).
- Real-model `.raven/konbu-eval check --dict .raven/konbu.dict --model-dir .raven/models/zenz-v3.5-xsmall --eval-dir eval --tune-sweep`: PASS (all 16 cells identical to prior published table, `sweep row preparations: 216 (complete=true)`).
- Timestamp, conflict-marker, and `.main-version` audit: PASS (0 conflict markers, 0 `.main-version` files; max code mtime `1798456084` predates `.raven/coverage/report.json` at `1798456697` and `.raven/workflow/verify.log` at `1798456735`; `core/`, `proofs/`, `specs/`, and `coverage/` untouched).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `elapsed_seconds = 135.23`, `failures = []`):

- **Overall (9 `core/*` packages, 74 procedures)**:
  - `core_entries_pct`: `100.00%` (`74/74`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`74/74`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`91/91`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`74/74`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.07%` (`213/215` counted, `0` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.00%` (threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`74/74`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`32/32`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `99.26%` (`270/272`, threshold `>= 95.0%`)
  - `core_lines`: `2,499/37,103` (`6.74%`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 12`, `checked_declarations = 4,062`, `problems = []`
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), `6/6` extractions fresh, `50/50` functional theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`0` equivalent; 1 pre-existing survivor in `dict.find_value`), `CheckAll.lean` axiom/`sorry`/attribute audit passed (`12` modules / `4,062` declarations).
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `36/36` procedures mapped (`0` exemptions), `3/3` extractions fresh and replayed, `7/7` Apalache model checks passed (`compose_spec` depth `4`, `fix_check_spec` / `fix_reject_spec` / `fix_apply_spec(init_low/init_high/init_single)` depth `4`, `request_spec` depth `7`), `19/19` witnesses reached, `36/36` fault probes passed, `32/32` model actions reached (`100.0%`), `270/272` branches reached (`99.26%`: `compose` `100/102`, `fix` `120/120`, `request` `50/50`), `107/108` mutants killed (`0` equivalent; 1 pre-existing survivor in `fix.revert`).
- **Assessment**: Coverage is unchanged from the pre-slice baseline and remains sound. No core procedures were added, altered, or unmapped, zero exemptions exist, and the new linear UTF-16 offset calculation in `correct/spans.odin` and `correct/recovery.odin` continues to use Lean-verified `core/text.utf16_of_byte` over disjoint UTF-8-validated spans while `worker/worker.odin` preserves the existing Quint-verified `core/request` state machine and invariants.

---

## Findings

None.

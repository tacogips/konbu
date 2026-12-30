# Progress: L9-true-evaluation

## Goal

Fix findings **LE3**, **LE5**, **LE6**, **LE11**, and **LE12** from [design-docs/reviews/astra-6.3-logic/evidence.md](../../design-docs/reviews/astra-6.3-logic/evidence.md) at their cause so evaluation gates cannot certify work that did not happen.

## 1. Reproduction on Unmodified Code (Before Fixes)

Before changing any production logic (only changing file-private visibility of `verify_live_vs_classic` and `load_typing_tsv` to package-private so tests in `cmd/konbu-eval` could call them directly), five reproduction tests in `cmd/konbu-eval/l9_eval_test.odin` were executed against the old code:

Command:
```sh
tflags=$(python -B scripts/odin_flags.py test)
timeout -k 5 300 python -B scripts/odin-build.py test cmd/konbu-eval ${=tflags} \
  -define:ODIN_TEST_NAMES=test_repro_le3_identical_fallback_should_not_match,test_repro_le5_swapped_top1_must_fail_certificate,test_repro_le6_round2_path_ok_failure_must_be_counted,test_repro_le11_round2_request_count_and_deadline_lost,test_repro_le12_malformed_and_empty_tsv_must_fail
```

Result on old code (exit code `1`; all 5 failed for the exact root causes):

| Finding | Reproduction test | Observed failure on old code |
|---|---|---|
| **LE3** | `konbu_eval.test_repro_le3_identical_fallback_should_not_match` | `expected lc.matched to be 0, got 2` (matching dictionary fallbacks passed live/classic equivalence with an always-failing adapter) |
| **LE5** | `konbu_eval.test_repro_le5_swapped_top1_must_fail_certificate` | `expected !old_cert_ok to be true` (`res.feasible_ok && check_feasible(&eng)` remained true after swapping `candidates[0]` and `candidates[1]`) |
| **LE6** | `konbu_eval.test_repro_le6_round2_path_ok_failure_must_be_counted` | `expected total_path_ok_fails to be 1, got 0` (corrupted round-2 continuation node silently dropped `path_ok` failure) |
| **LE11** | `konbu_eval.test_repro_le11_round2_request_count_and_deadline_lost` | `expected len(old_latencies) to be 2, got 1` and `expected old_deadlines + old_dropped_time to be 1, got 0` (2 dispatched calls recorded as 1 row latency and dispatched round-2 `.Deadline` vanished) |
| **LE12** | `konbu_eval.test_repro_le12_malformed_and_empty_tsv_must_fail` | `expected !ok1 to be true`, `!ok2`, `!tok1`, `!tok2` (`load_tsv` and `load_typing_tsv` returned `ok = true` on missing-tab and comment-only/empty files) |

## 2. What Was Built

- **LE5 — Top-1 optimality certificate** ([engine/engine.odin](../../engine/engine.odin), [engine/session.odin](../../engine/session.odin), [cmd/konbu-eval/main.odin](../../cmd/konbu-eval/main.odin), [cmd/konbu-eval/context.odin](../../cmd/konbu-eval/context.odin)):
  - Added fixed-size `path: [lattice.MAX_READING]u32` on `Candidate_Output` (zero extra heap allocations, copied in `build_candidate_from_path` and `clone_candidate_output`) and `optimal_certified: bool` on `Convert_Result`.
  - Added `Top1_Cert_Status` (`Certified`, `Reading_Fallback`, `No_Lattice`, `Empty_Candidates`, `Not_Feasible`, `Invalid_Path`, `Surface_Mismatch`, `Cost_Mismatch`, `Not_Optimal`) and `verify_top1_certificate(e, res)` which independently checks non-fallback, dual feasibility (`lattice.feasible`), path tiling (`lattice.path_ok`), byte-for-byte surface reconstruction from `path` via `surf_offsets`/`surf_bytes`, exact path cost via `lattice.path_cost`, `cand.cost == exact_cost`, and `exact_cost == e.last_best_cost`.
  - Wired `verify_top1_certificate` into `engine.convert` (when `check_feas == true`) and into full & incremental prefix evaluation in `cmd/konbu-eval/main.odin` and `cmd/konbu-eval/context.odin`, gating on `zero_optimal_cert_failures`.

- **LE6 — Round-2 continuation `path_ok` diagnostics** ([engine/engine.odin](../../engine/engine.odin), [engine/model_rank.odin](../../engine/model_rank.odin), [cmd/konbu-eval/main.odin](../../cmd/konbu-eval/main.odin), [cmd/konbu-eval/context.odin](../../cmd/konbu-eval/context.odin)):
  - Added `Prefix_Result` (`candidates`, `path_ok_failures`, `path_ok_failed`) and `free_prefix_result`, and changed `convert_with_prefix` to return `(Prefix_Result, Error)`.
  - Added `round2_path_ok_failures: u32` to `Two_Round_Result`; in both `rank_two_round` and `session_score_sync`, propagated `pref_res.path_ok_failures`, kept the safe round-1 result whenever `pref_res.path_ok_failed` (on either first or subsequent continuation path), and included `info.round2_path_ok_failures` in `session_score_sync`'s returned `Step_Output.path_ok_failures` so callers count each failed check exactly once.
  - Added `tr.round2_path_ok_failures` into `Mozc_Model_Stats` / `Context_Model_Stats` (`path_ok_failures` and `round2_path_ok_failures`), added `lc_st.path_ok_failures` to `total_path_ok_err`, and fixed prefix comparison in `cmd/konbu-eval/main.odin` to count both `r_inc.path_ok_failures` and `r_ful.path_ok_failures`.

- **LE11 — Per-request model telemetry & round-2 deadlines** ([engine/model_rank.odin](../../engine/model_rank.odin), [cmd/konbu-eval/context.odin](../../cmd/konbu-eval/context.odin)):
  - Added `Model_Request_Record{round, duration_ns, status}` and `requests: [2]Model_Request_Record`, `request_count: u8` on `Two_Round_Result`, populated around every dispatched `adapter.score` call in `rank_two_round` and `session_score_sync` (marking invalid quantization as `.Failed` on the request record and `round2_status`).
  - Added `Model_Timing_Collector` in `cmd/konbu-eval/context.odin` recording every dispatched request (`round`, `duration_ns`, `status`) separately from whole-ranking `ranking_op_ns`, applying design 16 request limits (`p50 <= 20 ms`, targets `p50 <= 8 ms` / `p95 <= 25 ms`) to individual requests (`604` reqs = `537` r1 + `67` r2) while keeping whole-ranking latency (`537` ops) next to it with its existing `<= 20 ms` gate (`ranking_op_p50_le_20ms`), and reporting dispatched `round2_deadline` and `round2_failed` separately from pre-dispatch `round2_dropped_time`.

- **LE3 — True live vs classic model equivalence** ([cmd/konbu-eval/context.odin](../../cmd/konbu-eval/context.odin)):
  - Expanded `Live_Classic_Stats` with `scored_both`, `incomplete`, `key_failures`, `space_failures`, `live_requests`, `live_scored_ok`, `live_scoring_failures`, `classic_requests`, `classic_scored_ok`, `classic_scoring_failures`, `final_gen_unscored`, and `path_ok_failures`, gated by `live_classic_gate_passed`.
  - `verify_live_vs_classic` records each requested generation and scoring outcome on both live and classic sides, requires zero key/Space/scoring failures and successful, `core/compose`-accepted final-generation model scoring (`merr == .None && info.status == .Done && info.used_model && (!info.round2_ran || info.round2_status == .Done) && mstep.effect.accepted && comp.refined == step.gen && comp.has_result`) on both sides before counting a row as matched.

- **LE12 — Strict TSV validation and canonical corpus counts** ([cmd/konbu-eval/main.odin](../../cmd/konbu-eval/main.odin), [cmd/konbu-eval/typing.odin](../../cmd/konbu-eval/typing.odin), [cmd/konbu-eval/context.odin](../../cmd/konbu-eval/context.odin), [cmd/konbu-eval/check.odin](../../cmd/konbu-eval/check.odin), [cmd/konbu-eval/check_report.odin](../../cmd/konbu-eval/check_report.odin)):
  - Added `Tsv_Load_Error_Kind`, `Tsv_Load_Diagnostic`, and canonical row-count constants (`mozc` 307, `names` 30, `mixed` 24, `short` 30, `typing` 50, `context` 230, `correct` 120, `planted` 100).
  - Made `load_tsv`, `load_typing_tsv`, `load_and_validate_context_tsv`, `load_correct_tsv`, and `load_planted_tsv` reject malformed rows (missing/extra tabs, empty columns), empty sets, and canonical row-count mismatches with `path:line` on stderr before evaluating or publishing reports.
  - Added explicit `--experimental` mode on `dict`, `typing`, `context`, and `check` that still rejects malformed or empty files and tags output JSON/stdout with `"dataset_mode": "experimental"` (vs `"canonical"`).

- **Regression tests & docs**:
  - [engine/model_rank_test.odin](../../engine/model_rank_test.odin): `test_le5_top1_certificate_detects_swap_forged_cost_surface_mismatch_and_fallback`, `test_le6_and_le11_round2_diagnostics_and_per_request_records`.
  - [engine/ownership_test.odin](../../engine/ownership_test.odin) and [engine/engine_test.odin](../../engine/engine_test.odin): updated `convert_with_prefix` callers and verified `path_ok_failures` under `Test_Size_Allocator` / `Test_Fail_Allocator`.
  - [cmd/konbu-eval/l9_eval_test.odin](../../cmd/konbu-eval/l9_eval_test.odin): `test_le3_live_vs_classic_rejects_fallback_asymmetric_and_failed_final_gen`, `test_le5_eval_certifies_optimal_top1_and_detects_forged_results`, `test_le6_round2_path_ok_failure_counted_once_and_round1_kept`, `test_le11_per_request_timing_and_outcome_counts`, `test_le12_strict_tsv_loading_rejects_malformed_empty_and_wrong_counts`.
  - Updated [design-docs/measurements.md](../../design-docs/measurements.md) with all four re-run evaluation figures and exact differences from earlier runs, and documented the stricter evidence rules in [design-docs/design.md](../../design-docs/design.md).

## 3. Verification Commands & Results

All commands ran in the foreground with timeouts; no processes left behind.

| Command | Result | Key Evidence |
|---|---|---|
| `python -B scripts/odin-build.py test engine ${=tflags}` | **PASS** (exit 0, 1.39 s) | `49/49` tests passed, `0` leaks, `0` wrong-size frees |
| `python -B scripts/odin-build.py test cmd/konbu-eval ${=tflags}` | **PASS** (exit 0, 0.07 s) | `11/11` tests passed, `0` leaks |
| `timeout -k 5 900 mise run verify:safety` | **PASS** (exit 0, 2.39 s) | `147 files, 0 findings`, `6/6` checker tests, `7/7` safety examples |
| `timeout -k 5 900 mise run verify:packages` | **PASS** (exit 0, 3.14 s) | `106` production files checked, all boundary rules passed |
| `timeout -k 5 600 mise run test` | **PASS** (exit 0, 169.83 s) | All pooled & serial Odin test groups (incl. worker ASan/TSan), Python tests, `test_ui.py`, and `30/30` `coverage_negative.py` passed |
| `timeout -k 5 900 mise run dict:build` | **PASS** (exit 0, 5.97 s) | Deterministic `.raven/konbu.dict` (`75.51 MB`), verified against 1,281,963 Mozc source entries |
| `timeout -k 5 900 mise run model:fetch` | **PASS** (exit 0, 4.72 s) | `zenz-v3.5-xsmall` verified (`120,422,400 B`, 178 tensors) |
| `timeout -k 5 900 mise run eval:dict` | **PASS** (exit 0, 7.05 s, load `8.95/8.15/9.01`) | `canonical`, `mozc` `218/307` (71.01%), `names` `29/30`, `mixed` `24/24`, `short` `29/30`, `0` reading/prot/`path_ok`/`feasible`/`optimal_cert`/inc errors across 2,890 prefixes, `p50=0.0094 ms`, `p99=0.0573 ms`, footprint `3.20 MB` |
| `timeout -k 5 900 mise run eval:typing` | **PASS** (exit 0, load ~`8`) | `canonical`, `323/323` romaji rules, `50/50` exact, `30/7,026` (0.43%) non-final changed, `mozc_live` `196/4,008` (4.89%), 100k fuzz passed |
| `timeout -k 5 900 mise run eval:context` | **PASS** (exit 0, 12.58 s, load `7.54/7.87/8.89`) | `canonical`, `mozc` `83.71%` (257/307), `context test` `74.56%` (+29.82 pts), `live_vs_classic` `230/230` (`scored_both=230`, `live_ok=518/518`, `classic_ok=518/518`), `0` reading/prot/`path_ok`/`feasible`/`optimal_cert` errors, `604` reqs (`537` r1 + `67` r2, `0` dl/`0` fail/`0` dropped_time) `p50=2.159 ms` / `p95=7.553 ms`, `537` ranking ops `p50=2.453 ms` / `p95=7.703 ms`, footprint `34.57 MB` |
| `timeout -k 5 900 mise run eval:check` | **PASS** (exit 0, 8.77 s, load `6.84/7.71/8.82`) | `canonical`, `correct` `3/4,268` (`0.703/1k`, `test 1.397/1k`, `0` auto), `planted` `93/134` (`69.40%`, `test 67.14%`), 100% batch completeness (`129/129`, `121/121`, `62/62`), `doc_2000` `428.75 ms`, footprint `48.63 MB` |
| CLI LE12 negative check on `.raven/konbu-eval dict` | **PASS** (exit 0) | Malformed row (`mozc.tsv:2:`) and truncated canonical corpus (`mozc.tsv:1: expected 307 rows, got 1`) exit nonzero without writing `--out`; `--experimental` accepts small valid sets and writes `"dataset_mode": "experimental"` |

## 4. Merge Resolution & Review L1 Follow-Up

- **Merge with `main`** ([engine/model_rank.odin](../../engine/model_rank.odin), [engine/model_rank_test.odin](../../engine/model_rank_test.odin)):
  - Preserved both `main`'s LM3 shared-deadline enforcement (`deadline_expired` and `test_lm3_late_round1_and_late_round2_enforce_shared_deadline`) and L9's LE6/LE11 changes (`Prefix_Result`/`free_prefix_result`, `Model_Request_Record` per-request telemetry, `test_le5_top1_certificate_detects_swap_forged_cost_surface_mismatch_and_fallback`, and `test_le6_and_le11_round2_diagnostics_and_per_request_records`).
  - Applied `deadline_expired(deadline)` before storing `Model_Request_Record.status` in all four `adapter.score` call sites (`rank_two_round` and `session_score_sync` rounds 1 & 2) so a late `.Done` response is classified as `.Deadline` in both `status`/`round2_status` and `requests[i].status`, and verified `request_count` / `requests[i].status` in `test_lm3_late_round1_and_late_round2_enforce_shared_deadline`. Removed the obsolete `free_candidate_slice` helper superseded by `free_prefix_result`.
- **Review low finding `L1`** ([cmd/konbu-eval/check.odin](../../cmd/konbu-eval/check.odin), [cmd/konbu-eval/check_report.odin](../../cmd/konbu-eval/check_report.odin), [cmd/konbu-eval/l9_eval_test.odin](../../cmd/konbu-eval/l9_eval_test.odin)):
  - Added `strings.trim_space` emptiness checks on columns in `load_correct_tsv` and `load_planted_tsv` with regression cases in `test_le12_strict_tsv_loading_rejects_malformed_empty_and_wrong_counts`.
  - Added `dataset_mode` output to `print_check_summary` (`model: ... dataset_mode=canonical|experimental`).

### Post-Merge Verification Commands & Results

| Command | Result | Key Evidence |
|---|---|---|
| `python3 -B scripts/odin-build.py test engine ${=tflags}` | **PASS** (exit 0, 4.89 s) | `60/60` tests passed (incl. LM3 + LE5/LE6/LE11), `0` leaks |
| `python3 -B scripts/odin-build.py test cmd/konbu-eval ${=tflags}` | **PASS** (exit 0, 94.96 ms) | `11/11` tests passed (incl. whitespace-only TSV cases), `0` leaks |
| `timeout -k 5 900 mise run verify:packages` | **PASS** (exit 0, 5.30 s) | `107` production files checked |
| `timeout -k 5 600 mise run test` | **PASS** (exit 0, 281.38 s, load `40.05/35.74/31.35`) | All Odin test groups, `test_ui.py`, and `30/30` `coverage_negative.py` passed |
| `timeout -k 5 900 mise run dict:build` | **PASS** (exit 0, 10.54 s) | Deterministic `.raven/konbu.dict` (`75.51 MB`), `1,281,963` entries verified |
| `timeout -k 5 900 mise run model:fetch` | **PASS** (exit 0, 7.15 s) | `zenz-v3.5-xsmall` verified (`120,422,400 B`, 178 tensors) |
| `timeout -k 5 900 mise run eval:dict` | **PASS** (exit 0, 13.13 s, load `37.79/39.95/34.61`) | `canonical`, `mozc` `218/307` (71.01%), `0` reading/prot/`path_ok`/`feasible`/`optimal_cert`/inc errors, `p50=0.0132 ms`, `p99=0.0772 ms`, footprint `3.24 MB` |
| `timeout -k 5 900 mise run eval:typing` | **PASS** (exit 0) | `canonical`, `323/323` romaji rules, `50/50` exact, `100k` fuzz passed |
| `timeout -k 5 900 mise run eval:context` | **PASS** (exit 0, 27.56 s, load `38.51/40.22/35.00`) | `canonical`, `live_vs_classic` `230/230` (`scored_both=230`, `live_ok=518/518`, `classic_ok=518/518`), `0` reading/prot/`path_ok`/`feasible`/`optimal_cert` errors, `604` reqs (`537` r1 + `67` r2, `0` dl/`0` fail/`0` dropped_time) `p50=2.955 ms` / `p95=7.237 ms`, `537` ops `p50=3.198 ms`, footprint `35.29 MB` |
| `timeout -k 5 900 mise run eval:check` | **PASS** (exit 0, 19.66 s, load `32.43/38.74/34.59`) | `canonical`, `correct` `3/4,268` (`0.703/1k`, `test 1.397/1k`, `0` auto), `planted` `93/134` (`69.40%`, `test 67.14%`), `doc_2000` `783.82 ms`, footprint `48.46 MB` |
| `timeout -k 5 900 mise run verify:safety` | **PASS** (exit 0, 4.98 s) | `148 files, 0 findings`, `6/6` checker tests, `7/7` safety examples |

## 5. What Remains Unverified

- Full `mise run coverage` was not run in this step per `.raven/workflow/current.json` (the workflow runs it immediately after this turn). No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified.

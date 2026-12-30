# Progress: L6-late-results

## Summary

Fixed LM2, LM3, and LM4 of `design-docs/reviews/astra-6.3-logic/model.md` at their root causes:

- **LM2 (Main-thread delivery boundary validation)**: Added `latest_invalidated` and `@(raven_checked) deliver` to `core/request`, verified by Apalache (depth 7, `NoError`), 4/4 witnesses, 8/8 fault probes, 250-trace native replay (8/8 actions, 66/66 = 100.00% branches), and 24/24 killed mutants. Added a ref-counted `Delivery_Gate` (lifetime independent of `Worker`) and `Result.model_version` in `worker/` so every queued result is re-checked through `core/request.deliver` on the main thread just before delivery: superseded or invalidated tickets become `.Drop`/`.Stale`, old-model results become `.Status`/`.Cancelled`, expired results become `.Status`/`.Deadline` (all with `score_count = 0`, preserving terminal notices so held round 1 resolves in `core/compose`), and results draining after `stop`/`destroy` are freed cleanly without dereferencing the worker or invoking the recipient callback.
- **LM3 (Post-work cancellation and deadline checks)**: Added post-work cancellation and absolute-deadline checks before returning `.Done` in every adapter (`model/fake.odin`, `model/zenz/engine.odin`, `model/zenz/metal/encode_darwin.odin`, `model/rwkv/engine.odin`, `model/rwkv/metal/encode_darwin.odin`) after completed cache/snapshot bookkeeping so handles remain reusable and match fresh handles. Also added post-call shared-deadline enforcement in synchronous callers (`engine/model_rank.odin` `rank_two_round` and `session_score_sync`, and `correct/correct.odin` `run_sync`) so a late round 2 leaves round 1 in place and a late correction batch is rejected.
- **LM4 (Immediate rank deadline adoption on model change)**: Added static `rank_deadline_ms: u16` to `model.Adapter` (populated by `fake`, `zenz`, `zenz_metal`, `rwkv`, and `rwkv_metal`, and cross-checked against `info(h).rank_deadline_ms` in `model.run_conformance`) and optional override `Model_Config.rank_deadline_ms` in `worker`. Kept desired (`want_rank_deadline_ms`) and loaded (`info_rank_deadline_ms`) budgets distinct in `Worker` and `Snapshot`, updating `want_rank_deadline_ms` under `w.mu` in `start` and `reload`, returning the desired budget immediately from `worker.rank_deadline_ms(w)` during `Loading`, and validating the opened adapter's reported `Info.rank_deadline_ms` in `handle_open` (closing and rejecting mismatches with `.Wrong_Model`).

## Reproduction Before Fix

Every finding was first reproduced by an automated test that failed on the unmodified code:

| Finding | Test | Failure Observed on Old Code |
|---|---|---|
| **LM2** | `worker.test_lm2_queued_results_rechecked_before_delivery` (`worker/dispatch_darwin_test.odin`) | Failed on all queued-delivery cases: supersession (`expected Drop/Stale/score_count=0, got Scores/Scores/2`), invalidation after enqueue (`expected Drop/Stale/score_count=0, got Scores/Scores/2`), deadline expiry in queue + held R1 fallback (`expected Status/Deadline/score_count=0/applied_r1=true, got Scores/Scores/2/false`), reload to `none` + held R1 fallback (`expected Status/Cancelled/score_count=0/applied_r1=true, got Scores/Scores/2/false`), reload to another Ready model (`expected Status/Cancelled/score_count=0, got Scores/Scores/2`), and shutdown with a queued result (`expected len(sink.records) 0, got 1`). |
| **LM3 (CPU)** | `zenz.test_lm3_cpu_last_level_deadline_and_cancel` (`model/zenz/zenz_test.odin`) | Failed: `expected st_dl to be Deadline, got Done`; `expected st_can to be Cancelled, got Done`. |
| **LM3 (Engine)** | `engine.test_lm3_late_round1_and_late_round2_enforce_shared_deadline` (`engine/model_rank_test.odin`) | Failed: `rank_two_round` round 1 `expected tr.status to be Deadline, got Done`; round 2 `expected tr.round2_status to be Deadline, got Done` and `expected tr.chosen.surface to be 橋, got 箸`; `session_score_sync` `expected info.round2_status to be Deadline, got Done` and `expected step.marked to be 橋, got 箸`. |
| **LM3 (Correct)** | `correct.test_lm3_run_sync_rejects_late_batch_returning_done` (`correct/correct_test.odin`) | Failed: `expected res.stats.batches_done to be 0, got 1`, `expected res.stats.batches_failed to be 1, got 0`, `expected len(res.findings) to be 0, got 1`. |
| **LM4** | `worker.test_lm4_model_change_updates_rank_deadline_immediately` (`worker/worker_test.odin`) | Failed: while switching 200 ms -> 60 ms model in `Loading`, `expected dl_ms to be 60, got 200`, and 80 ms-delayed request succeeded with `Scores/Scores/2` instead of `Status/Deadline/0`. |

Additional deterministic LM3 regression tests were also added for `model/zenz/metal` (`test_lm3_metal_post_gpu_deadline_and_cancel`), `model/rwkv` (`test_lm3_cpu_last_layer_deadline_and_cancel`), and `model/rwkv/metal` (`test_lm3_metal_post_gpu_deadline_and_cancel`), and LM4 was expanded to cover both switching directions, initial 200 ms startup, two rapid reloads in both directions, and mismatched budget rejection.

## What Was Built

1. **Formal Request Delivery Protocol (`core/request/request.odin`, `core/request/request_test.odin`, `specs/extracted/request.qnt`, `specs/request_spec.qnt`, `replay/request/*`, `coverage/map.json`)**
   - Added `Slots.latest_invalidated`, extended `invalidate` to mark an already-finished latest ticket invalidated once (returning `true` once and `false` thereafter), reset `latest_invalidated` on `publish`, and added `@(raven_checked) deliver(s, ticket, model_version, initial, expired) -> Delivery`.
   - Re-extracted `specs/extracted/request.qnt`, updated `specs/request_spec.qnt` with `do_deliver`, strengthened `latest_wins` and `reload_cancels` invariants over delivery outputs, added `deliver_downgraded_witness`, regenerated `replay/request/request_{types,adapter}.gen.odin`, updated `replay/request/main.odin`, and mapped `request.deliver` and `do_deliver` in `coverage/map.json`.
2. **Worker Delivery Gate & Immediate Desired Deadline (`worker/job.odin`, `worker/worker.odin`, `worker/dispatch_darwin_test.odin`, `worker/worker_test.odin`)**
   - Added ref-counted `Delivery_Gate` mirroring `Slots` under a strict `w.mu -> gate.mu` lock order; attached `model_version`, `_gate`, and `_user_on_result` to `Result` with zero post-accept allocations (preserving M5).
   - Routed handoffs through `gated_on_result`, which checks `slots.stopping` (discarding and freeing without calling `on_result` after `stop`/`destroy`) and calls `core/request.deliver` with the current wall-clock deadline check right before invoking the user callback.
   - Added `Model_Config.rank_deadline_ms`, `Snapshot.want_rank_deadline_ms`, `Worker.want_rank_deadline_ms`, and `Open_Spec.expected_rank_deadline_ms`; updated `worker.rank_deadline_ms(w)` to return the desired deadline immediately during `Loading` and validated opened `Info.rank_deadline_ms` in `handle_open`.
3. **Post-Work Deadline/Cancel Enforcement & Static Adapter Deadlines (`model/model.odin`, `model/fake.odin`, `model/conformance.odin`, `model/zenz/engine.odin`, `model/zenz/metal/*`, `model/rwkv/engine.odin`, `model/rwkv/metal/*`, `engine/model_rank.odin`, `correct/correct.odin`)**
   - Added `Adapter.rank_deadline_ms` on all adapters and validated equality with `info(h).rank_deadline_ms` in `model.run_conformance`.
   - Added post-work `check_stop` checks after prompt prefill, after the final CPU trie level / RWKV layer, after Metal GPU completion + cache/snapshot bookkeeping, and before returning `.Done` across all adapters, plus optional `on_gpu_complete` / `on_layer_done` hooks for deterministic testing.
   - Added post-call shared-deadline enforcement in `engine.rank_two_round`, `engine.session_score_sync`, and `correct.run_sync`.
4. **Design Documentation (`design-docs/design.md`)**
   - Updated sections 8.2, 9.1, and 9.2 for `Adapter.rank_deadline_ms`, post-work adapter deadline/cancel checks, `core/request.deliver`, and the ref-counted main-thread delivery gate.

## Commands Run and Results

| Command | Result | Key Details |
|---|---|---|
| `mise exec -- ./bin/raven-ir check-quint --fragment=advanced core/request specs/extracted/request.qnt` | PASS (exit 0) | Extraction fresh |
| `mise exec -- quint typecheck specs/request_spec.qnt` | PASS (exit 0) | Typechecks cleanly |
| `mise exec -- python3 -B quint-odin/codegen.py check replay/request/raven.model.json` | PASS (exit 0) | 2 generated files up to date |
| `quint run` witnesses (4/4: `reload_lands_witness`, `off_after_three_witness`, `scores_delivered_witness`, `deliver_downgraded_witness`) | PASS (all 4 violated) | `--max-samples=5000 --max-steps=40 --seed=42` |
| Focused `core/request` fault probes, 250-trace instrumented replay, and mutants (exact `coverage.py` routines) | PASS (exit 0) | `8/8` fault probes PASS; `8/8` actions reached; `66/66` (`100.00%`) branches reached (`0` missed); `24/24` (`100%`) mutants killed |
| `mise exec -- quint verify --main=request_spec --invariant=safe --max-steps=7 specs/request_spec.qnt` | PASS (exit 0) | `The outcome is: NoError`, `[ok] No violation found (84846ms)` (87s total) |
| `timeout -k 5 900 mise run verify:packages` | PASS (exit 0) | `106` production files, all package boundaries intact |
| `timeout -k 5 900 mise run verify:safety` | PASS (exit 0) | `145` files, `0` findings, `6/6` checker tests, `7/7` safety examples |
| `timeout -k 5 900 mise run model:fetch all` | PASS (exit 0) | `zenz-v3.5-xsmall` and `nagamochi-v1-stage2` verified |
| `timeout -k 5 900 mise run model:conformance all` | PASS (exit 0) | `zenz` (accelerate/plain/metal) and `rwkv` (accelerate/plain/metal) all PASS |
| `timeout -k 5 900 mise run dict:build` | PASS (exit 0) | `75,513,856 B` deterministic, `verify` & `check-source` ok |
| `timeout -k 5 900 mise run eval:context` | PASS (exit 0) | `mozc` `83.71%` (`257/307`), `context test` `74.56%` (`+29.82 pts`), `live_vs_classic` `230/230`, `typing_stability` `0.79%`, timing `p50=4.956 ms` (gate `<=20 ms` PASS, target `<=8 ms` met), `p95=11.605 ms` (target `<=25 ms` met), `p99=16.293 ms`, load `6.75/13.85/17.91`, `phys_footprint=34.19 MB` |
| `timeout -k 5 600 mise run test` | PASS (exit 0) | `218.80 s`; all pooled groups (`core/request` `3/3`, `model` `2/2`, `zenz` `9/9`, `zenz_metal` `4/4`, `rwkv` `5/5`, `rwkv_metal` `2/2`, `engine` `47/47`, `correct` `13/13`, etc.), serial groups (`worker` `13/13` in plain + ASan + TSan with `0` leaks/races, `imk`, `panel`, `konbu-ui`), Python tests, and `coverage_negative.py` (`30/30`) PASS |

## Unverified

- Full repository `mise run coverage` was not run directly (per `.raven/workflow/current.json`, the workflow runs it right after this step); every `core/request` coverage step (extraction freshness, typecheck, codegen, 4/4 witnesses, 8/8 fault probes, 250-trace instrumented replay with 8/8 actions and 66/66 = 100% branches, 24/24 killed mutants, and Apalache depth-7 `NoError`) was run and verified directly, and no other `core/*` package was modified.
- Non-Darwin (`!darwin`) files (`worker/dispatch_other.odin`, `model/*/metal/metal_other.odin`) were not compiled on a non-Darwin OS.

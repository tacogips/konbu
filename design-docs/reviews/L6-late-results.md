# Independent Implementation Review: L6-late-results

Date: 2026-12-28  
Slice: `L6-late-results` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/L6-late-results.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R6, R7), [design.md](../design.md) (Sections 8.2, 9.1, 9.2), [astra-6.3-logic/model.md](astra-6.3-logic/model.md) (LM2, LM3, LM4), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **Each finding is first reproduced by a test that fails on the old code. The progress file names test and result for every finding**: **Met.**
   - [impl-plans/progress/L6-late-results.md](../../impl-plans/progress/L6-late-results.md) documents exact failing pre-fix tests and failure outputs for LM2 (`worker.test_lm2_queued_results_rechecked_before_delivery`), LM3 CPU (`zenz.test_lm3_cpu_last_level_deadline_and_cancel`), LM3 engine (`engine.test_lm3_late_round1_and_late_round2_enforce_shared_deadline`), LM3 correct (`correct.test_lm3_run_sync_rejects_late_batch_returning_done`), and LM4 (`worker.test_lm4_model_change_updates_rank_deadline_immediately`), plus additional LM3 regression tests for `zenz_metal`, `rwkv`, and `rwkv_metal`.

2. **A result is checked again on the main thread just before delivery. Replaced, invalidated, old-model and late results give no scores and exactly one final notice; tests hold the result in the queue in each case, and at shutdown (LM2)**: **Met.**
   - **Protocol (`core/request`)** ([core/request/request.odin:54-68](../../core/request/request.odin#L54-L68), [core/request/request.odin:204-250](../../core/request/request.odin#L204-L250)):
     - `Slots.latest_invalidated` tracks invalidation of the latest ticket even after `finish` has completed and the result is waiting on the main queue; `publish` clears it on a new ticket, and `invalidate` sets it once (returning `true` once, `false` on repeat).
     - `@(raven_checked) deliver(s, ticket, model_version, initial, expired) -> Delivery` downgrades superseded or invalidated tickets (`ticket != s.latest || s.latest_invalidated`) to `.Drop`, and downgrades non-`.Scores`, stopping, expired, non-`Ready`, `have != want`, or mismatched `model_version != s.want` results to `.Status`.
   - **Worker delivery gate** ([worker/job.odin:57-105](../../worker/job.odin#L57-L105), [worker/worker.odin:508-568](../../worker/worker.odin#L508-L568)):
     - Ref-counted `Delivery_Gate` mirrors `Slots` under a strict `w.mu -> gate.mu` lock order (`sync_gate_locked`), with lifetime independent of `Worker`. `Result` carries `model_version`, `_gate`, and `_user_on_result` inside the pre-reserved `Result` (zero post-accept allocations preserved).
     - `gated_on_result` runs on the main thread via `dispatch_trampoline` right before `user_cb`: if `slots.stopping`, it releases `gate`, frees `res` and returns without touching `Worker` or `sink_ctx`; otherwise it checks wall-clock expiry and calls `request.deliver`. Every `.Drop` sets `delivery = .Drop`, `status = .Stale`, `score_count = 0`; every `.Status` clears `score_count = 0` and maps downgraded `.Scores` to `.Cancelled` (obsolete model) or `.Deadline` (expired), preserving terminal notices so held round 1 resolves in `core/compose`.
   - **Controlled main-queue tests** ([worker/dispatch_darwin_test.odin:122-600](../../worker/dispatch_darwin_test.odin#L122-L600)):
     - `test_lm2_queued_results_rechecked_before_delivery` uses real `dispatch_to_main_queue` (`dispatch_async_f`) and delays draining `CF.RunLoopRunInMode` across all six cases: supersession while queued, invalidation after enqueue, deadline expiry in queue (verifying `compose.scores` resolves held round 1), reload to `none` (`Off`) and reload to another `Ready` model (verifying held round 1 resolution and version check), controller closure while queued, and `destroy(w)` while queued (0 callbacks, 0 leaks, clean under ASan and TSan).

3. **Each adapter checks cancellation and deadline after the last work and before Done. Expiry during the last CPU level and during GPU work gives Deadline, the handle stays usable, and a late second round leaves the first in place (LM3)**: **Met.**
   - **All adapters re-check cancel and deadline after final work before returning `.Done`**:
     - `model/fake.odin` ([fake.odin:192-198](../../model/fake.odin#L192-L198))
     - `model/zenz/engine.odin` ([engine.odin:661-663](../../model/zenz/engine.odin#L661-L663), [engine.odin:763-766](../../model/zenz/engine.odin#L763-L766))
     - `model/zenz/metal/encode_darwin.odin` ([encode_darwin.odin:743-760](../../model/zenz/metal/encode_darwin.odin#L743-L760), [encode_darwin.odin:794-797](../../model/zenz/metal/encode_darwin.odin#L794-L797)): completes prompt KV/logits cache bookkeeping after `waitUntilCompleted` before checking stop, so reused handles stay consistent with fresh handles.
     - `model/rwkv/engine.odin` ([engine.odin:560-571](../../model/rwkv/engine.odin#L560-L571), [engine.odin:768-787](../../model/rwkv/engine.odin#L768-L787), [engine.odin:861-864](../../model/rwkv/engine.odin#L861-L864)): snapshots to be overwritten are invalidated up front and only marked valid once layer + head computation finishes, keeping interrupted handles consistent.
     - `model/rwkv/metal/encode_darwin.odin` ([encode_darwin.odin:840-862](../../model/rwkv/metal/encode_darwin.odin#L840-L862), [encode_darwin.odin:898-901](../../model/rwkv/metal/encode_darwin.odin#L898-L901)): completes snapshot metadata bookkeeping after `waitUntilCompleted` before checking stop.
   - **Synchronous callers enforce shared deadlines independently**:
     - `engine/model_rank.odin` ([model_rank.odin:186-190](../../engine/model_rank.odin#L186-L190), [model_rank.odin:253-257](../../engine/model_rank.odin#L253-L257), [model_rank.odin:334-338](../../engine/model_rank.odin#L334-L338), [model_rank.odin:410-414](../../engine/model_rank.odin#L410-L414)): both `rank_two_round` and `session_score_sync` re-check the shared `deadline` after round 1 and round 2; a late round 2 becomes `.Deadline` and keeps round 1 in place.
     - `correct/correct.odin` ([correct.odin:930-936](../../correct/correct.odin#L930-L936)): `run_sync` re-checks the batch/total deadline after `adapter.score`, converting a late `.Done` to `.Deadline` so the batch fails and emits no findings.
   - **Regression tests**: `zenz.test_lm3_cpu_last_level_deadline_and_cancel`, `zenz_metal.test_lm3_metal_post_gpu_deadline_and_cancel`, `rwkv.test_lm3_cpu_last_layer_deadline_and_cancel`, `rwkv_metal.test_lm3_metal_post_gpu_deadline_and_cancel`, `engine.test_lm3_late_round1_and_late_round2_enforce_shared_deadline`, and `correct.test_lm3_run_sync_rejects_late_batch_returning_done` all pass with zero memory leaks and verify fresh-vs-reused agreement `< 1e-4`.

4. **From the moment a model change is accepted, requests get the deadline of the new model, in both directions, at start and after two quick changes (LM4)**: **Met.**
   - Static `rank_deadline_ms: u16` added to `model.Adapter` ([model/model.odin:51-62](../../model/model.odin#L51-L62)), populated by all adapters (`fake`: 60, `zenz` accelerate/plain: 60, `zenz_metal`: 60, `rwkv` accelerate/plain: 200, `rwkv_metal`: 200), and cross-checked against `info(h).rank_deadline_ms` in `model.run_conformance` ([model/conformance.odin:87-94](../../model/conformance.odin#L87-L94)).
   - `Worker` and `Snapshot` keep `want_rank_deadline_ms` distinct from loaded `info_rank_deadline_ms` ([worker/worker.odin:39-44](../../worker/worker.odin#L39-L44), [worker/worker.odin:149-151](../../worker/worker.odin#L149-L151)). `start_with_spawner` and `reload` update `want_rank_deadline_ms` atomically with `request.Slots`; `worker.rank_deadline_ms(w)` immediately returns `want_rank_deadline_ms` while `Loading` or `want != have` ([worker/worker.odin:430-446](../../worker/worker.odin#L430-L446)); `handle_open` validates `new_info.rank_deadline_ms` against `spec.expected_rank_deadline_ms`, closing mismatched adapters and entering `.Off` with `.Wrong_Model` ([worker/worker.odin:584-592](../../worker/worker.odin#L584-L592)).
   - `worker.test_lm4_model_change_updates_rank_deadline_immediately` ([worker/worker_test.odin:2119-2379](../../worker/worker_test.odin#L2119-L2379)) verifies 200→60 ms, 60→200 ms, initial 200 ms startup, two rapid reloads in both directions, and budget-mismatch rejection.

5. **The latency gates of `eval:context` hold unchanged**: **Met.**
   - Verified in `.raven/workflow/verify.log` (`mise run eval:context`, exit 0): `timing (537 reqs): p50=1.929 ms (gate<=20ms: PASS; target<=8ms: met) p95=4.343 ms (target<=25ms: met) p99=5.792 ms`, `mozc 83.71%` (`>=79%` PASS), `context test 74.56%` (`+29.82 pts`, PASS), `live vs classic 230/230`, `typing stability 0.79%` (PASS), `phys_footprint 35.08 MB` (`<=160 MB` PASS).

6. **No theorem, invariant, witness, fault probe, test, threshold or gate is removed or weakened, and the coverage figures do not fall**: **Met.**
   - All thresholds in [coverage/thresholds.json](../../coverage/thresholds.json) are unchanged; `specs/request_spec.qnt` retains Apalache depth 7, strengthens `latest_wins` and `reload_cancels` over delivery outputs, adds `do_deliver` and `deliver_downgraded_witness`, and every coverage figure is maintained or improved.

---

## Independent Verification Commands Run

- `mise exec -- ./bin/raven-ir check-quint --fragment=advanced core/request specs/extracted/request.qnt` && `mise exec -- quint typecheck specs/request_spec.qnt` && `mise exec -- python3 -B vendor/raven/quint-odin/codegen.py check replay/request/raven.model.json`: PASS (exit 0; extraction fresh, spec typechecks, 2 generated replay files up to date).
- `python3 -B .agents/odin-safety/check.py` && `python3 -B scripts/verify_packages.py`: PASS (exit 0; 145 files / 0 safety findings, 106 Darwin production files checked, all package boundaries intact).
- Focused Odin tests via `scripts/odin-build.py test` with `scripts/odin_flags.py test` (`-o:none`):
  - `core/request`: 3/3 PASS (0B leaked).
  - `worker` inline on main thread — plain (13/13 PASS, 0B leaked), ASan (`ASAN_OPTIONS=detect_stack_use_after_return=1`, 13/13 PASS), TSan (13/13 PASS).
  - `model`: 2/2 PASS (0B leaked).
  - LM3 tests in `model/zenz`, `model/zenz/metal`, `model/rwkv`, `model/rwkv/metal`, `engine`, `correct`: all 6/6 PASS (0B leaked).
- Verified `.raven/workflow/verify.log` (`mise run test`, `mise run coverage`, `mise run model:fetch all`, `mise run model:conformance all`, `mise run dict:build`, `mise run eval:context`, `mise run verify:safety` all exited 0), zero `.main-version` files, and all modified files predate `.raven/coverage/report.json` (`23:37:01`) and `.raven/workflow/verify.log` (`23:37:41`).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `elapsed_seconds = 183.44`, `failures = []`):

- **Overall (9 `core/*` packages, 76 procedures)**:
  - `core_entries_pct`: `100.00%` (`76/76`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`76/76`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`93/93`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`76/76`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.09%` (`218/220` non-equivalent; `221` counted, `1` equivalent = `0.45%` `<= 10.0%`, threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (`76/76`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`34/34`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.99%` (`293/296`, threshold `>= 95.0%`)
  - `core_lines`: `2,576/38,365` (`6.71%`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 12`, `checked_declarations = 4,062`, `problems = []`
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), `6/6` extractions fresh, `6/6` compiled proofs verified (`reused`, always-on `CheckAll.lean` audit passed), `50/50` theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`dict` `21/22`, `kana` `15/15`, `lattice` `26/26`, `rank` `8/8`, `segs` `15/15`, `text` `21/21`). Unchanged by this slice.
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `38/38` procedures mapped (`0` exemptions), `3/3` extractions fresh, `7/7` Apalache checks passing, `22/22` witnesses reached (`compose` `9/9`, `fix` `9/9`, `request` `4/4`), `38/38` fault probes passed, `34/34` actions reached (`100.0%`), `293/296` branches reached (`98.99%`), `112/113` non-equivalent mutants killed (`compose` `44/45` with `1` justified equivalent in `compose.settle:322`, `fix` `44/45`, `request` `24/24`).
- **Slice-specific (`core/request`)**: New procedure `request.deliver` is mapped in [coverage/map.json](../../coverage/map.json), bringing `core/request` to `8/8` procedures mapped (`0` exemptions), `specs/extracted/request.qnt` fresh, Apalache `request_spec` (`inv=safe`, `depth=7`) freshly run and passing (`status=ran`, `61.96s`), `4/4` witnesses reached (new `deliver_downgraded_witness`), `8/8` fault probes passed, `8/8` actions reached (`100.00%`), `58/58` branches reached (`100.00%`, `0` missed; note the progress doc mentions `66/66` from an earlier draft, while `report.json` records `58/58`), and `24/24` mutants killed (`100.00%`, including `3/3` on `request.deliver` and `3/3` on `request.invalidate`).
- **Assessment**: Coverage is complete, non-vacuous, tied directly to production `core/request` via extraction and 250-trace native replay, and every metric met or improved over the pre-slice baseline.

---

## Findings

None.

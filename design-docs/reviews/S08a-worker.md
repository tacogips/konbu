# Independent Implementation Review: S08a-worker

Date: 2026-12-28  
Slice: `S08a-worker` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S08a-worker.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R3, R4, R6, R7, R10), [design.md](../design.md) (Sections 3, 6, 8.2, 9.1, 9.2, 15), `.agents/odin-safety/GUIDE.md`, `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved** — 0 high, 0 medium, 2 low findings.

---

## Acceptance Check

1. **Worker opens model on its own thread with no GPU work; `reload` returns at once (including while running or opening) and closes old adapter before opening new one; slow-open fake adapter tested**: Met.
   - `start` / `start_with_spawner` ([worker.odin](../../worker/worker.odin#L157-L207)) initializes `core/request.Slots` with `model = .Loading, want = 1, have = 0` when `initial.adapter.open != nil` and launches the resident thread via `thread.create_and_start_with_poly_data(w, worker_main)` checked for `nil`.
   - `worker_main` claims `.Open` and calls `handle_open` ([worker.odin](../../worker/worker.odin#L546-L609)) on the worker thread, invoking `close_active_adapter(w)` unconditionally before `spec.adapter.open(spec.dir, w.allocator)` and submitting no `score` or GPU work during open.
   - `reload` ([worker.odin](../../worker/worker.odin#L291-L334)) allocates the new `Open_Spec` outside `w.mu`, updates `w.want_spec` and `request.reload(&w.slots)` under `w.mu` (setting atomic `w.cancel` with `.Release` if running), frees any replaced unconsumed `Open_Spec`, signals `w.cond`, delivers any dropped waiting job synchronously on the calling thread as `.Status`/`.Cancelled`, and returns immediately without joining or waiting.
   - Model `"none"` (`adapter.open == nil`) executes as a close-only `Open` transitioning to `request.Model.Off`.
   - `test_open_on_worker_thread_with_fake_adapter` ([worker_test.odin](../../worker/worker_test.odin#L590-L678)) opens the real `model.fake_adapter()` on the worker thread (`open_tid != caller_tid`, `open_calls == 1`, `score_calls == 0` after open, `score_tid == open_tid`, `close_tid == open_tid`). `test_reload_while_opening_and_running_closes_old_first` ([worker_test.odin](../../worker/worker_test.odin#L684-L840)) and `test_double_reload_rank_over_check_third_fail_drop_and_oom` ([worker_test.odin](../../worker/worker_test.odin#L1347-L1410)) test gated slow opens, rapid double reloads skipping intermediate models, reload while running, reload to `"none"`, and strict `Close(old) < Open_Start(new)` ordering in the event log.

2. **Blocked adapter never blocks caller `publish`, `invalidate`, or `reload`**: Met.
   - `w.mu` is held strictly for `core/request` state transitions and pointer swaps; no allocation (`make_job`, `make_open_spec`, `make_result`), freeing, inference, or model I/O occurs under `w.mu`.
   - `test_blocked_adapter_never_blocks_caller` ([worker_test.odin](../../worker/worker_test.odin#L846-L951)) holds `mock_score` on a condvar (`Ignore_Cancel_Until_Release`) while running 50 `publish` calls, `invalidate`, a queued `publish`, and `reload` in `< 200 ms`, explicitly verifying the adapter is still blocked (`!ctrl.score_released`) after all calls return, then releasing and confirming clean transition and `Drop`/`Stale` completion for the superseded job.

3. **Stale, cancelled, late, and failed results reported with right status; each job freed exactly once; three consecutive failures switch model `Off` until `reload`**: Met.
   - `handle_score` ([worker.odin](../../worker/worker.odin#L612-L708)) checks atomic `w.cancel` (`.Acquire`) and pre-call deadline before invoking `adapter.score`, enforces post-call deadline and `model.quantize` validation on every returned `log_prob` (turning `NaN`, `±Inf`, positive values, overflow, or `.Invalid` into `.Failed`), and maps `core/request.finish` delivery + model status cleanly to `Result_Status` (`.Scores`, `.Stale`, `.Cancelled`, `.Deadline`, `.Failed`) with `score_count == 0` for every non-`.Scores` result.
   - Every `Job` ownership path (`publish` replacement, `invalidate` of waiting job, `reload` drop, `handle_open` failure/none drop, `handle_score` completion/OOM/3rd-failure drop, `stop` drop/`stopped_jobs`) frees each `Job` via `free_job` exactly once; verified by `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and ASan with zero leaks and zero bad frees.
   - `test_statuses_priority_and_three_failures` ([worker_test.odin](../../worker/worker_test.odin#L957-L1135)) and `test_double_reload_rank_over_check_third_fail_drop_and_oom` ([worker_test.odin](../../worker/worker_test.odin#L1412-L1486)) verify `Rank`-over-`Check` priority, invalidated/superseded (`Drop`/`Stale`), reload-cancelled (`Status`/`Cancelled`), pre-call and post-call `Deadline`, failure counter reset on success, 3 consecutive failures switching `model` to `.Off` (both with and without a waiting job), refusal of further `publish`, and recovery via `reload`.

4. **Results handed over with session id and generation only, never a controller pointer**: Met.
   - `Job_Meta` ([job.odin](../../worker/job.odin#L27-L32)) contains only `session_id: u64`, `gen: u32`, `round: u8`, `batch: u16`.
   - `dispatch_to_main_queue` ([dispatch_darwin.odin](../../worker/dispatch_darwin.odin#L38-L48)) dispatches `rawptr(res)` via `dispatch_async_f(&_dispatch_main_q, ...)` to `dispatch_trampoline :: proc "c"` which initializes `context = runtime.default_context()` before calling `res._on_result(res, res._sink_ctx)` and carries no pointer to `^Worker` or any controller.
   - `test_dispatch_main_queue_handoff_session_id_only` ([dispatch_darwin_test.odin](../../worker/dispatch_darwin_test.odin#L45-L113)) exercises real `dispatch_async_f` onto `dispatch_get_main_queue()` drained with `CFRunLoopRunInMode`, verifying `pthread_main_np() != 0`, live session delivery by `session_id`/`gen`/`round`, and clean freeing for a closed session.

5. **Sanitizers, start failure, stop while running, stop while waiting**: Met.
   - Independently re-run in all 3 configurations from `mise.toml`: plain + `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `-debug -sanitize:address` with `ASAN_OPTIONS=detect_stack_use_after_return=1`, and `-debug -sanitize:thread` (all with `-define:ODIN_TEST_INLINE=true`). All 8/8 tests passed in all 3 runs, and `otool -L` confirmed `libclang_rt.asan_osx_dynamic.dylib` and `libclang_rt.tsan_osx_dynamic.dylib` were linked into the respective test executables.
   - `test_start_failure_oom_and_open_failure` ([worker_test.odin](../../worker/worker_test.odin#L1146-L1231)) and `test_stop_while_running_waiting_opening_and_idle` ([worker_test.odin](../../worker/worker_test.odin#L1237-L1340)) verify thread start failure cleanup, `make_job` and `start_with_spawner` OOM rollback, open failure dropping waiting jobs, stop while running, stop while waiting (both queued during slow open and idle in `cond_wait`), and idempotent double `stop`.
   - `mise run verify:packages` (transitively `core/request`, `model`, `worker` only; 70 Darwin production files checked), `mise run verify:safety` (`odin safety: 94 files, 0 findings`, `-vet -vet-nil-deref -vet-uninitialized -vet-atomic-access`), and `python -B .agents/odin-safety/check.py --strict worker` (`7 files, 0 findings`) were independently re-run and passed.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **Overall**: `passed = true`; `core_entries_pct = 100.00%` (59/59), `core_mapped_pct = 100.00%` (59/59, 0 exemptions), `mapped_passed_pct = 100.00%` (71/71), `obligations_covered_pct = 100.00%` (59/59), `procs_with_killed_mutant_pct = 100.00%` (59/59), `mutants_killed_pct = 99.41%` (169/170 counted, 0 equivalent), `model_actions_reached_pct = 100.00%` (21/21), `quint_branches_reached_pct = 98.68%` (150/152), `core_lines = 2072/18985` (10.9%).
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: 38/38 procedures mapped (0 exemptions), all 6 extractions fresh, 50/50 theorems passed, 38/38 `no_fault` obligations covered, 106/107 mutants killed (0 equivalent, 1 survived in `dict.find_value`).
- **Quint (`core/request`, `core/compose`)**:
  - `core/request` (protocol state machine driven by `worker/`): 7/7 procedures mapped (0 exemptions), fresh extraction (`specs/extracted/request.qnt`), Apalache depth 7 (`apalache_ok = true`), 7/7 actions reached, 50/50 branches reached (100%, 0 missed), 7/7 fault probes passed, 3/3 witnesses reached (`reload_lands_witness`, `off_after_three_witness`, `scores_delivered_witness`), 21/21 mutants killed (0 equivalent, 0 survived). Native replay (`replay/request`) ties `specs/request_spec.qnt` to compiled `core/request` comparing every `Slots` field and return value.
  - `core/compose`: 14/14 procedures mapped (0 exemptions), fresh extraction, Apalache depth 4 (`apalache_ok = true`), 14/14 actions reached, 100/102 branches reached, 14/14 fault probes passed, 7/7 witnesses reached, 42/42 mutants killed (0 equivalent, 0 survived).
- **Assessment**: Intact with zero regressions. Per design 3, 9, and 15.3, `worker/` is a shell package outside `core/` (threads, mutexes, allocators, GCD dispatch) verified by unit tests, tracking allocator checks, ASan, and TSan while delegating all protocol transitions to the Quint-verified `core/request` state machine under `w.mu` and establishing its preconditions (`next_ticket < max(u32)`, `!stopping && want < MAX_WANT`, single-worker `take`/`opened`/`finish`). No core procedure was added without mapping, no exemption was added, and no test, threshold (`coverage/thresholds.json`), or proof was weakened.

---

## Findings

### Low Severity

#### L1 (Low) — In-flight deadline subtest does not assert that `adapter.score` ran
- **File and lines**: [worker/worker_test.odin](../../worker/worker_test.odin#L1052-L1071)
- **Evidence**: Subtest `(d)` sets a 10 ms deadline and `score_sleep = 30 ms` to test the post-call deadline check at [worker/worker.odin](../../worker/worker.odin#L631-L634), but never checks `ctrl.score_calls == calls_before + 1`. On a heavily loaded host (such as multi-lane runs at load 20–30), the 10 ms deadline can expire before the worker wakes and enters `adapter.score`, causing the test to pass via the pre-call deadline check ([worker/worker.odin](../../worker/worker.odin#L619-L620)) without actually exercising the post-call branch.
- **Required change**: Deterministically gate the in-flight deadline subtest (e.g., enter `mock_score`, wait until `deadline_passed`, then release) or assert `ctrl.score_calls == calls_before + 1` with a margin sufficient for the worker to enter `score`.

#### L2 (Low) — `result_scores` and `reload` OOM path are untested, and snapshot string accessors do not clamp length
- **File and lines**: [worker/job.odin](../../worker/job.odin#L187-L192), [worker/worker.odin](../../worker/worker.odin#L50-L65), [worker/worker_test.odin](../../worker/worker_test.odin#L1487-L1504)
- **Evidence**:
  1. `result_scores` is exported in [worker/job.odin](../../worker/job.odin#L187-L192) for callers to read scores from `^Result`, but no test calls it (tests inspect `res.scores` directly).
  2. `test_double_reload_rank_over_check_third_fail_drop_and_oom` comments `// (c) OOM in start_with_spawner and reload leaves zero leaks`, but only calls `start_with_spawner` under `Fail_Allocator`; `reload`'s OOM error return path (confirming waiting jobs and active `want` remain intact when `make_open_spec` fails) is not directly tested.
  3. Unlike `result_scores` (which guards `res.score_count > model.MAX_CANDIDATES`), `snapshot_model_name` and `snapshot_backend` do not clamp `s.model_name_len` / `s.backend_len` to the fixed buffer length if given a manually populated `Snapshot`.
- **Required change**: Add unit assertions for `result_scores` and for `reload` under `Fail_Allocator` OOM, and clamp `model_name_len` / `backend_len` to `len(s.model_name_buf)` / `len(s.backend_buf)` in `snapshot_model_name` and `snapshot_backend`.

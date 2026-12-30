# S08a-worker Progress

Date: 2026-12-28

## Built

1. **Model worker package over `core/request` and `model` (`worker/`)**
   - [worker/job.odin](../../worker/job.odin): defines `Error`, `Result_Status` (`Invalid`, `Scores`, `Stale`, `Cancelled`, `Deadline`, `Failed`), `Job_Meta` (`session_id`, `gen`, `round`, `batch` — no controller pointer), owned `Job` (`make_job` with OOM rollback, `free_job`), `Result` (`free_result`, `result_scores`), `Result_Proc`, and `Handoff_Proc`.
   - [worker/worker.odin](../../worker/worker.odin): implements the single resident model thread (`start`, `publish`, `invalidate`, `reload`, `stop`, `destroy`, `snapshot`, `rank_deadline_ms`, `wait_for_have`) strictly driving `core/request.Slots` under one mutex, with zero allocation, inference, or model I/O held under the mutex:
     - Launches the worker thread via `thread.create_and_start_with_poly_data` checked for `nil`, with heap-allocated stable `^Worker` ownership and clean teardown on start failure or OOM.
     - Opens models strictly on the worker thread as its first `Open` task (never submitting GPU or scoring work during open); closes any previously active adapter before opening a new one on `reload`; supports model `"none"` (`adapter.open == nil`) as a close-only `Open` transitioning to `Model.Off`.
     - Maintains a separate atomic `cancel: u32` updated with `.Release` under the mutex whenever a `core/request` transition sets `slots.cancel` and cleared when `take` claims `.Score`; read with `.Acquire` by the worker and by `adapter.score`.
     - Enforces absolute deadlines before and after `adapter.score`, validates every returned log-probability with `model.quantize` (rejecting NaN, infinity, positive values, or overflow as `.Failed`), handles 3 consecutive failures switching the model `Off` (including dropping and reporting any waiting job as `.Failed`), and immediately delivers waiting jobs dropped by `reload` as `.Cancelled` on the calling thread.
     - Executes shutdown in design 9.2 order (`stop` transition -> free waiting job -> wake -> join worker thread which closes the active adapter before exit -> free stopped jobs and unconsumed open spec -> free `Worker`).
   - [worker/dispatch_darwin.odin](../../worker/dispatch_darwin.odin) & [worker/dispatch_other.odin](../../worker/dispatch_other.odin): macOS GCD main-queue hand-off (`dispatch_async_f` on `&_dispatch_main_q`) passing only `^Result` (carrying `Job_Meta{session_id, gen, round, batch}`, never a pointer to `Worker` or a controller) and setting `context = runtime.default_context()` inside the `proc "c"` trampoline.

2. **Unit, concurrency, and sanitizer tests (`worker/`)**
   - [worker/worker_test.odin](../../worker/worker_test.odin): 7 tests covering opening the real `model.fake_adapter()` on the worker thread with zero score/GPU work during open; slow open + `reload` while opening and while running with strict close-before-open ordering and reload-to-`"none"`; rapid double reload while opening; an adapter that never returns until released verifying `publish`, `invalidate`, and `reload` return at once; stale (superseded & invalidated), cancelled, late (pre-call & in-flight deadline), failed (`.Failed`, `.Invalid`, NaN, positive log-prob), `Rank`-over-`Check` priority, and 3 consecutive failures switching the model `Off` (both with and without a waiting job) until `reload`; thread start failure and `Fail_Allocator` OOM cleanup across `make_job` and `start`; open failure dropping a waiting job; and `stop` while running, waiting, opening, and idle.
   - [worker/dispatch_darwin_test.odin](../../worker/dispatch_darwin_test.odin): tests real macOS `dispatch_async_f` delivery onto `dispatch_get_main_queue()` drained via `CFRunLoopRunInMode`, verifying main-thread execution (`pthread_main_np() != 0`), `session_id` + `gen` + `round` lookup for a live session, and clean freeing for a closed session.
   - [worker/asan_darwin_test.odin](../../worker/asan_darwin_test.odin): `#+test` `#+build darwin` ASan runtime symbol shim per `.agents/odin-safety/GUIDE.md`.

3. **Build, safety, package-boundary, and sanitizer task wiring**
   - [mise.toml](../../mise.toml): added `worker` to `verify:packages` (requiring `core/request` and `model`; forbidding concrete adapters, `core/*` except `core/request`, `dictfile`, `engine`, `vendor/raven/cli`, `quint-odin`, `vendor/gekko`, and test files), `verify:safety` (`odin check worker -no-entry-point` with `-vet-nil-deref -vet-uninitialized -vet-atomic-access`), and `test` (plain + fatal bad memory, Address Sanitizer with `ASAN_OPTIONS=detect_stack_use_after_return=1`, and Thread Sanitizer, all with `-define:ODIN_TEST_INLINE=true`).

## Commands Run and Results

| Command | Result | Details |
|---|---|---|
| `mise run verify:packages` | PASS (exit 0, 7.74s) | Darwin imports checked in 70 production files; `worker` transitive dependencies verified as strictly `core/request`, `model`, `worker` |
| `mise run verify:safety` | PASS (exit 0, 3.19s) | `odin safety: 94 files, 0 findings`; 6 checker tests + 7 Odin safety example tests passed; `odin check worker -no-entry-point` passed with `-vet -vet-nil-deref -vet-uninitialized -vet-atomic-access` |
| `python -B .agents/odin-safety/check.py --strict worker` | PASS (exit 0) | `odin safety: 7 files, 0 findings` (strict allocation and thread/defer checks) |
| `mise run test` | PASS (exit 0, 343.59s) | All offline Python, Odin, and coverage-negative (21/21) suites passed. `worker` passed all 8 tests in 3 configurations: plain + `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (77.65ms, 0 leaks/bad frees), ASan with `ASAN_OPTIONS=detect_stack_use_after_return=1` (79.377ms), and TSan with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (144.284ms) |
| `mise run coverage` | PASS (exit 0, 1722.71s) | All formal coverage gates OK (`core_entries=100.00%`, `core_mapped=100.00%`, `mapped_passed=100.00%`, `procs_with_killed_mutant=100.00%`, `mutants_killed=99.41%`, `equivalent_mutants=0.00%`, `obligations_covered=100.00%`, `model_actions_reached=100.00%`, `quint_branches_reached=98.68%`; `core/request`: 7/7 procs, depth 7, 7/7 actions, 50/50 branches, 7/7 fault probes, 21/21 mutants killed). Report at `.raven/coverage/report.json` |

## Unverified / Deferred to Later Slices

- Wiring `worker` into `engine`, `imk` controller sessions, `settings.json` reloads, and `app/konbu` (`eval:context`, `eval:keys` with 300-key blocked-adapter benchmark) belongs to `S08-context`.
- Connecting `worker` with real downloaded model weights (`zenz-v3.5-xsmall`, `nagamochi-v1-stage2`) and live `IMKServer` sessions belongs to `S08-context` / `S12-second-model` / owner manual check.
- `worker/` is a shell package (threads, mutexes, allocators, GCD dispatch) outside `core/`, so it is verified by unit tests, tracking allocator checks, ASan, and TSan while its protocol state machine `core/request` is verified by Quint and replay in `mise run coverage` (design 9, 15.3).

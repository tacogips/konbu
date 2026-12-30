# Progress: S08-context — Model ranking in live conversion

Date: 2026-12-29  
Slice: `S08-context` ([slices.json](../slices.json))

## What Was Built

### 1. Background worker, settings hot-reload, and async two-round ranking in `imk`
- Added [imk/model_host.odin](../../imk/model_host.odin) and integrated it into [imk/session_host.odin](../../imk/session_host.odin) and [imk/controller_darwin.odin](../../imk/controller_darwin.odin):
  - **Dependency boundary preserved**: `imk` imports only `konbu:worker`, `konbu:model`, and `konbu:settings` (never `model/zenz*` or `model/rwkv*`). Concrete adapter lookup is injected via `Model_Resolver` from `app/konbu`.
  - **Lazy worker startup at first `activateServer:`** (design 9.2): `session_table_configure_model` stores configuration without spawning a thread; the first `activateServer:` loads `settings.json` (if configured), starts the resident `worker.Worker` (opening the model on its own thread with zero GPU work), and returns immediately. Keys typed while loading are answered from the dictionary.
  - **Settings hot-reload**: Subsequent `activateServer:` checks `settings.file_mtime`; on change it reloads `live`, `context`, and `model`, calling non-blocking `worker.reload` on model change and surfacing a disabled `Settings_Broken` notice in the menu (without overwriting the file) if `settings.json` is invalid.
  - **Fixed effect order Step 4 (`model_host_after_step`)**: Cancels/invalidates stale tickets on `out.effect.cancel` (and on commit, deactivation, secure input, or session removal) and publishes round-1 `Rank` requests with the worker's `rank_deadline_ms` and surrounding left/right context (omitting context reads and sending empty `left`/`right` when `use_context == false`).
  - **Main-thread result delivery (`model_host_on_result`)**: Always frees every delivered `worker.Result` (including closed or inactive sessions), refreshes `Model_Menu_State` from `worker.snapshot` (so 3 consecutive failures immediately switch the model `Off` and update the menu), ignores stale/superseded/cancelled/late/failed round-1 results without touching the display, runs design 5.3's optional prefix-filtered round 2 with the same absolute deadline while holding round 1, falls back to held round 1 when round 2 fails/is late/is cancelled, revises the display at most once per key, keeps raw kana quiet in classic `Edit` until Space, revises `Convert` once if late, and keeps open `Choose` frozen.
  - **Dynamic `model_off`**: Sessions track `!model_is_active(st)` so settling waits for model coverage when the model is `Loading`/`Ready` and falls back to dictionary settling when `Off`.
  - Centralized `_dispatch_main_q` in [worker/dispatch_darwin.odin](../../worker/dispatch_darwin.odin) (`worker.dispatch_main_async`, plus fallback in [worker/dispatch_other.odin](../../worker/dispatch_other.odin)) to avoid duplicate foreign global symbol mangling in `-o:speed` builds, and removed the redundant ASan shim in [imk/asan_darwin_test.odin](../../imk/asan_darwin_test.odin) (already supplied by imported `worker/asan_darwin_test.odin`).

### 2. Host adapter table, production wiring, and `eval:keys` in `app/konbu`
- Added [app/konbu/adapters.odin](../../app/konbu/adapters.odin) mapping `settings.Model_Choice.Zenz_V3_5_XSmall` to `zenz_metal.adapter()` (and `.None` to close-only `Off`).
- Updated [app/konbu/main.odin](../../app/konbu/main.odin) to wire `settings.resolve_paths` and `imk.session_table_configure_model` in IMK server mode and to support `--self-test --bench [--dict PATH] [--typing PATH] [--model-dir PATH] [--out PATH]`.
- Added [app/konbu/bench.odin](../../app/konbu/bench.odin) implementing `konbu --self-test --bench`:
  - Runs 4 alternating pairs (after warmup) of 300 real `NSEvent` key events through `KonbuInputController` + `Fake_Client` comparing dictionary-only vs an adapter that blocks in `score` until explicitly released AFTER key 300 finishes.
  - Asserts all 300 keys finish while the adapter is still blocked, `p99 <= 16 ms`, `p50 <= max(1.25 * no_model_p50, no_model_p50 + 0.5 ms)`, exact dictionary text match, and `path_ok_failures == 0`.
  - Measures process `ri_phys_footprint` and `ri_resident_size` via `proc_pid_rusage` after > 1,000 keys both without a real model and with `zenz-v3.5-xsmall` active.
- Added `check_model_worker_integration` in [app/konbu/selftest.odin](../../app/konbu/selftest.odin) so `konbu --self-test` (`bundle:check`) also verifies lazy worker startup, short right-context homophone revision, `use_context = false`, and 3-failure `Off` menu state on the real dictionary.
- Added `eval:keys` task in [mise.toml](../../mise.toml) running `bin/Konbu.app/Contents/MacOS/konbu --self-test --bench` and atomically merging `.raven/eval/keys.json` into `.raven/eval/report.json` under `"keys"`.
- Updated [scripts/packages.json](../../scripts/packages.json) and [tests/test_packages.py](../../tests/test_packages.py) for `imk` (`worker`, `model`, `settings`) and `app/konbu` (`model/zenz`, `model/zenz/metal`), keeping `imk`, `worker`, `engine`, and `correct` strictly forbidding `model/zenz*` and `model/rwkv*`.

### 3. Review low findings fixed
- **S03 review low finding**: Already fixed and covered by `engine.test_convert_with_prefix_keeps_settled_constraints` in [engine/model_rank_test.odin](../../engine/model_rank_test.odin) (verified passing).
- **S08a-worker review low findings**:
  - **L1**: Updated subtest `(d)` in [worker/worker_test.odin](../../worker/worker_test.odin) to deterministically enter `mock_score`, wait past the deadline, release, and assert `ctrl.score_calls == calls_before_late + 1`.
  - **L2**: Clamped `model_name_len` and `backend_len` to buffer bounds in `snapshot_model_name` and `snapshot_backend` in [worker/worker.odin](../../worker/worker.odin), and added unit tests in [worker/worker_test.odin](../../worker/worker_test.odin) for `result_scores`, snapshot length clamping, and `reload` under `Fail_Allocator` OOM (verifying `Error.Memory`, zero leaks, and preserved `want`/waiting job).
- **S08b-context-eval review low findings**:
  - **L1**: Added `MAX_RANK_WEIGHT`, `MAX_RANK_MARGIN`, and `validate_rank_params` in [engine/model_rank.odin](../../engine/model_rank.odin), rejected out-of-range `--lm-weight`, `--dict-weight`, and `--name-margin` CLI flags in [cmd/konbu-eval/context.odin](../../cmd/konbu-eval/context.odin), and clamped weights/margins to `core/rank` `no_fault` bounds in `rerank_candidates`, `rerank_extra_candidates` ([engine/engine.odin](../../engine/engine.odin)), and `record_scored_candidates` ([engine/session_keys.odin](../../engine/session_keys.odin)).
  - **L2**: Initialized `Two_Round_Result{}` (leaving `status = .Invalid`) on early-exit paths in `rank_two_round` and `session_score_sync` in [engine/model_rank.odin](../../engine/model_rank.odin) so unexecuted scoring never reports `.Done`, covered by `test_s08b_early_exit_status_and_rank_param_bounds` in [engine/model_rank_test.odin](../../engine/model_rank_test.odin).

### 4. Controller integration tests
- Added [imk/model_host_darwin_test.odin](../../imk/model_host_darwin_test.odin) with 7 tests (run in debug, ASan, and release modes with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`):
  - `test_s08_lazy_start_slow_open_and_reload`
  - `test_s08_context_start_only_short_right_and_settings_toggle`
  - `test_s08_stale_late_failed_round2_closed_and_three_failures`
  - `test_s08_classic_mode_requests_and_space`
  - `test_s08_broken_settings_menu_note`
  - `test_s08_round2_skips_when_engine_lattice_overwritten_by_space_escape`
  - `test_s08_multisession_settings_reload_and_waiting_round2_cancel`

### 5. S08-context implementation review fixes
- **M1 (shared `st.eng` lattice guard for round 2)**: Added monotonic `Engine.lattice_epoch` and full constraint metadata/value hashes with `engine.lattice_matches` ([engine/engine.odin](../../engine/engine.odin)), tracked `Session.last_lattice_epoch` with `engine.session_lattice_matches` ([engine/session.odin](../../engine/session.odin)), and guarded `convert_with_prefix` in [imk/model_host.odin](../../imk/model_host.odin) and [engine/model_rank.odin](../../engine/model_rank.odin) so overwriting `st.eng` (e.g. `Space -> Escape` or another session) skips round 2 and applies round 1 cleanly; verified by `test_s08_round2_skips_when_engine_lattice_overwritten_by_space_escape`.
- **M2 (unavailable `--model-dir` footprint fails gate)**: Updated `run_keys_bench` and `measure_footprint_with_real_model` in [app/konbu/bench.odin](../../app/konbu/bench.odin) so any non-empty `--model-dir` requires `with_model_measured && mem_with_model.ok && mem_with_model.phys_footprint_bytes <= MODEL_FOOTPRINT_GATE_BYTES` for `footprint_with_model_le_160mb` and `all_passed`.
- **M3 (multi-session settings `live` propagation & synchronous `reload` cancellation)**: Updated `apply_loaded_settings` in [imk/model_host.odin](../../imk/model_host.odin) to propagate `live` changes across all idle sessions in `st.entries` (and sync privacy timers when `use_context` turns off), and deferred `model_host_on_activate(st)` to `finish_entry_callback` after `entry.in_flight` drops to `0` ([imk/session_host.odin](../../imk/session_host.odin)) so synchronous `.Cancelled` delivery from `worker.reload` resolves held round 1 instead of being dropped; verified by `test_s08_multisession_settings_reload_and_waiting_round2_cancel`.
- **M4 (stale-result and reload-cancelled display assertions)**: Strengthened subtest `(e)` of `test_s08_stale_late_failed_round2_closed_and_three_failures` with `"食べる"` context and same-reading supersession (`"橋"` vs `"箸"`) asserting unchanged `host_marked_text`, unchanged `set_marked_calls`, and incremented `model_results_ignored`; strengthened `test_s08_lazy_start_slow_open_and_reload` to assert reload-cancelled round 1 leaves `"橋"` and `set_marked_calls` unchanged; and asserted reload-cancelled waiting round 2 applies held round 1 in `test_s08_multisession_settings_reload_and_waiting_round2_cancel`.
- **L1 (`use_context == false` undo & `session_abort_mark` request invalidation)**: Guarded `undo_commit` context capture (`&undo_ctx if st.use_context else nil`) and `set_entry_context` in `handle_session_undo` and `reconcile_entry_undo`, and called `invalidate_entry_request` at all `engine.session_abort_mark` paths in [imk/session_host.odin](../../imk/session_host.odin); verified undo with `use_context == false` in `test_s08_context_start_only_short_right_and_settings_toggle`.
- **L2 (`keys.json` path escaping)**: Added `write_json_escaped_string` in [app/konbu/bench.odin](../../app/konbu/bench.odin) and escaped `dict_path`, `typing_path`, and `model_dir` in `keys.json`.

## Commands Run and Results

| Command | Result | Key Evidence |
|---|---|---|
| `timeout -k 5 600 mise run verify:safety` | PASS (exit 0) | `odin safety: 157 files, 0 findings`, 6/6 checker tests, 7/7 safety examples |
| `timeout -k 5 600 mise run verify:packages` | PASS (exit 0) | All package rules & Darwin imports verified across 115 production files |
| `timeout -k 5 600 mise run test` | PASS (exit 0) | All pooled Odin test groups PASS (`engine` 68/68), `imk` 51/51 (debug + ASan + release, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), `worker` 13/13 (plain + ASan + TSan), `panel` 6/6, `konbu-ui` 10/10, `tests/coverage_negative.py` 30/30 |
| `timeout -k 5 900 mise run bundle` | PASS (exit 0) | Built and ad-hoc signed `bin/Konbu.app` |
| `timeout -k 5 900 mise run bundle:check` | PASS (exit 0) | Info.plist, notices, ad-hoc signature, system-only linkage, `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=26/26 panel=3/3 path_ok_failures=0` |
| `timeout -k 5 900 mise run eval:keys` | PASS (exit 0) | `no_model` p50 `0.0042 ms` / p99 `0.0424 ms`; `blocked` p50 `0.0046 ms <= 0.5042 ms` / p99 `0.0502 ms`, `300/300` finished while blocked, `text_match=true`, `path_ok_fail=0`, footprint `8.27 MB` (no model) / `37.18 MB` (with `zenz-v3.5-xsmall`) (load 22.38/21.13/26.70); merged into `.raven/eval/report.json` |
| `timeout -k 5 900 mise run eval:context` | PASS (exit 0) | `mozc` 83.71% (≥79%), `context test` 74.56% (+29.82 pts), live=classic 230/230, stability 0.79%, req p50 2.356 ms, footprint 34.96 MB / RSS 67.40 MB (load 24.80/21.71/26.77) |
| `bin/Konbu.app/Contents/MacOS/konbu --self-test --bench --model-dir '/nonexistent/"bad\dir'` | PASS (exit 1) | Failed `footprint_with_model_le_160mb` & `all_passed` (M2) and produced valid JSON with escaped `model_dir` (L2) |

## Unverified

- Full `mise run coverage` was not run in this step per `.raven/workflow/current.json` (no `core/` packages were modified; the workflow runs `mise run coverage` after this step).
- Real macOS `IMKServer` registration and live behavior inside third-party macOS apps remain unverified until the owner installs `bin/Konbu.app` per `docs/install.md` and runs `docs/manual-check.md`.

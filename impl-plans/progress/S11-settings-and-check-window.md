# Progress: S11-settings-and-check-window

Slice: `S11-settings-and-check-window` — *`konbu-ui`: settings, model download, and check window*

## What Was Built

1. **Check page in `app/konbu-ui` (`app/konbu-ui/check.odin`, `app/konbu-ui/pages.odin`, `app/konbu-ui/scene.odin`, `app/konbu-ui/main.odin`):**
   - Added the third tab (**Check**, CLI `--page check`, optional `--dict` and `--model-dir`) drawn exclusively by gekko (`gekko:window`, `gekko:scene_paint`, `gekko:ui`, `gekko:text_field`), staying 100% portable (`--portable app/konbu-ui`, zero direct Apple framework imports).
   - Wired `gekko:text_field` (`window.Config{key_mode = .Text_Client, installer = tf.install_class}`, `tf.Slot`, `tf.Field` multiline editor with `tf.layout`, `tf.rows`, `tf.caret_rect`, `tf.span_rects`, pointer press/drag/release, and `tf.system_clipboard()` in production / injectable clipboard in tests).
   - Built asynchronous range-correction orchestration over `correct.Checker`, `worker.Worker`, `core/fix`, and `core/text.shift_range` using a mutex-protected main-thread result handoff (`Check_Handoff`) polled on the UI timer / unattended service tick:
     - **Paste & Check**: explicit user Paste action (`ID_CHECK_PASTE` or Cmd+V) never reads the pasteboard on startup; Check (`ID_CHECK_RUN`) runs sentence-at-a-time, batch-at-a-time scoring through `correct` + `core/fix.begin`/`batch_done`/`found` with 15 s total budget and Cancel (`ID_CHECK_CANCEL`).
     - **Choose another candidate per place**: each finding renders clickable candidate pills (`ID_CHECK_ALT_BASE + i*8 + k`) and keyboard Left/Right selection.
     - **Apply one by one**: per-finding Apply button (`ID_CHECK_APPLY_ONE_BASE + i`) drives `core/fix.apply_one` -> `verified` -> text replacement + `core/text.shift_range` on all other findings' byte & UTF-16 spans -> `replaced`.
     - **Apply all eligible together**: `ID_CHECK_APPLY_ALL` drives `core/fix.apply_all_eligible` across all pending eligible findings only (`only_eligible`), shifting ranges on each step.
     - **Revert & Copy Result**: `ID_CHECK_REVERT` drives `core/fix.revert` with read-back verification; `ID_CHECK_COPY` copies the current field text to the clipboard.
     - **No-model handling**: when `model == .None` or weights are missing/invalid, displays a clear message and offers 0 findings.
   - Updated `--smoke` to step across all three pages (Settings → Models → Check, `draws=3 gpu_completed=3`).

2. **All four settings applied on activation (`engine/session.odin`, `engine/session_keys.odin`, `imk/session_host.odin`, `imk/model_host.odin`):**
   - Added `engine.Punctuation` (`.Kuten_Touten` `、。`, `.Comma_Period` `，．`, `.Kuten_Period` `、．`, `.Comma_Touten` `，。`) and `session_set_punctuation` to `engine.Session`, rewriting emitted `,` (`、` / `，`) and `.` (`。` / `．`) in-place (preserving 3-byte single-rune UTF-8 lengths) and recognizing `．` for sentence-end rollover when period mode is active.
   - Propagated `settings.punctuation` alongside `live`, `model`, and `use_context` in `imk/model_host.odin` on initial load and `activateServer:` mtime hot-reload (including when `model_host.enabled == false`), and initialized new sessions from `st.punctuation_default`.

3. **Non-blocking `konbu-ui` launcher in the input method (`imk/ui_launcher_darwin.odin`, `imk/client_call.m`, `imk/session_host.odin`, `imk/controller_darwin.odin`, `app/konbu/main.odin`):**
   - Added `Menu_Tag.Open_Check` (`"Check Text..."`) alongside `"Settings..."` in `KonbuInputController`'s menu.
   - Implemented `UI_Launcher` using `posix_spawn` with strictly fixed flag arguments (`--page settings|models|check`, optional `--dict`, optional `--manifest`) — `UI_Page` enum structurally prevents passing any user or selected text on the command line.
   - Attached a main-queue `DISPATCH_SOURCE_TYPE_PROC` source with `NOTE_EXIT` (`_Static_assert(DISPATCH_PROC_EXIT == NOTE_EXIT)`) in `imk/client_call.m` (`konbu_proc_watch_create` / `konbu_proc_watch_destroy`) whose callback reaps exiting children via `waitpid(pid, &status, WNOHANG)` with zero zombies.
   - While a `konbu-ui` child is running, choosing Settings or Check brings the existing process to front via `konbu_activate_pid` (`NSRunningApplication`) instead of spawning a duplicate.
   - Wired `app/konbu/main.odin` to resolve sibling `Contents/MacOS/konbu-ui` and `Contents/Resources/models.json`.

4. **Bundle packaging and verification (`scripts/bundle.py`, `scripts/packages.json`, `docs/manual-check.md`):**
   - Updated `scripts/bundle.py` to build and bundle `konbu`, `konbu-ui`, `konbu-model`, `konbu.dict`, `models.json`, `konbu.icns`, and `licenses/` into ad-hoc signed `bin/Konbu.app`.
   - Extended `bundle:check` to verify all three executables exist, pass `codesign --verify --deep --strict`, link only system libraries via `otool -L`, and run bundled `konbu-ui --smoke` in an isolated temporary `HOME` and `KONBU_HOME` (asserting 0 writes under `HOME`).
   - Updated `scripts/packages.json` to add `app/konbu-ui`'s new check-page requirements (`core/fix`, `core/text`, `dictfile`, `correct`, `worker`, `vendor/gekko/text_field`) while preserving all legacy `forbid` assertions (`imk`, `model/zenz/metal`, `model/rwkv/metal`, `vendor/raven/cli`, `quint-odin`) and `--portable app/konbu-ui`.
   - Updated `docs/manual-check.md` with manual owner checks for `konbu-ui` and the menu launcher (marked UNVERIFIED).

5. **Fixed all three Low findings from `design-docs/reviews/S11a-settings-window.md`:**
   - **L1 (`app/konbu-ui/scene.odin`, `app/konbu-ui/download.odin`, `app/konbu-ui/check_test.odin`)**: `activate_control` now polls `download_poll` regardless of `started` and refreshes installed flags if `just_finished`; `on_fetch_progress` ignores terminal stages (`.Done`, `.Cancelled`, `.Failed`) so `download_worker_proc` publishes terminal state, `active = false`, `stats`, and `error_buf` atomically together; added `test_s11a_l1_fast_download_without_barrier_updates_installed`.
   - **L2 (`mise.toml`, `scripts/packages.json`, `scripts/run_tests.py`)**: ran `settings` tests with `-define:ODIN_TEST_THREADS=1` in both `mise run verify:ui` and `mise run test` (`run_tests.py` now supports `"threads"` on pooled test groups).
   - **L3 (`app/konbu-ui/scene.odin`, `app/konbu-ui/pages.odin`, `model/fetch/fetch.odin`, `app/konbu-ui/check_test.odin`)**: pointer `.Leave` and moving onto background now clear `hover_id`, rebuild the scene, and call `window.request_display`; checked all allocator error returns in `app/konbu-ui` and `model/fetch/fetch.odin` (`check.py --strict settings model/fetch app/konbu-ui` reports 0 findings); added `test_s11a_l3_pointer_leave_and_background_clears_hover_and_redraws`.

6. **New automated tests:**
   - `engine/session_test.odin`: `test_s11_punctuation_styles` (all 4 punctuation styles, `n,` / `n.`, sentence-end rollover after `．`).
   - `imk/s11_ui_launcher_darwin_test.odin`: `test_s11_settings_all_four_fields_applied_on_next_activation` (all 4 settings reloaded on activation) and `test_s11_ui_launcher_spawns_no_text_answers_keys_and_reaps_without_zombie` (`posix_spawn`, zero user text in argv, key handling while child runs, bring-to-front on second menu click, `NOTE_EXIT` + `WNOHANG` reaping verified with `ECHILD`/`ESRCH`).
   - `app/konbu-ui/check_test.odin`: `test_s11_check_page_four_actions_unattended` (Paste + Check, choose 2nd candidate, apply one by one with `core/text.shift_range` across length change, apply all eligible together, Copy Result, Revert), `test_s11_check_page_no_model_and_offscreen_capture` (no-model status + 1x/2x capture), plus S11a L1 and L3 regression tests.
   - `tests/test_ui.py`: added `--page check --smoke` verification with isolated `HOME` and `KONBU_HOME`.

7. **Retry fix — multithreaded `posix_spawn` for curl downloads and unique temp dirs in boundary tests (`model/fetch/staging.odin`, `model/zenz/zenz_test.odin`, `model/rwkv/rwkv_test.odin`):**
   - Root cause of `mise run test` failure (`konbu_model.test_fetch_rwkv_tokenizer_json: download failed for tokenizer.json: curl exit 9`): `model/fetch/staging.odin` spawned the `/bin/sh` curl wrapper via `os.process_start` (which calls `posix.fork()` + `posix.execve()`). In a multithreaded macOS process running Metal/Objective-C concurrently (`cmd/konbu-model` 12-thread test runner and `app/konbu-ui` Metal UI + download worker), `fork()` causes macOS to terminate the forked child with `SIGKILL` (signal 9) before `execve`, which `os.process_start` missed and `os.process_wait` reported as `exit_code = 9` with empty stderr (reproduced 3/60 times under 6-worker concurrent Metal+fetch stress).
   - Replaced `os.process_start` on Darwin in `model/fetch/staging.odin` with `posix.posix_spawn` + `posix_spawn_file_actions_adddup2` + `POSIX_SPAWN_CLOEXEC_DEFAULT` (closing all non-stdio descriptors atomically in the kernel and eliminating `fork()` completely), with `posix.waitpid` / `posix.kill` reaping and distinct signal reporting (`curl killed by signal %d`).
   - Replaced hardcoded `.raven/zenz_test_fits_boundary` and `.raven/rwkv_test_fits_boundary` paths in `model/zenz/zenz_test.odin` and `model/rwkv/rwkv_test.odin` with `os.make_directory_temp` so parallel `cli` and `model` test groups never race on the same directory.
   - Stress-verified 60/60 full `cmd/konbu-model` runs across 6 concurrent workers (0 failures).

8. **Review fix pass — resolved all 5 findings from `design-docs/reviews/S11-settings-and-check-window.md` (H1, H2, M1, M2, L1):**
   - **H1 (`imk/session_host.odin`, `imk/s11_ui_launcher_darwin_test.odin`)**: removed the two accidental `ui_launcher_destroy` blocks from `session_hide_panel` and `ensure_session_panel` (keeping teardown solely in `session_table_destroy` and replacement in `session_table_configure_ui_launcher`). Extended `test_s11_ui_launcher_spawns_no_text_answers_keys_and_reaps_without_zombie` (with `panel_unattended = true`) to open the candidate panel via Space, invoke `hidePalettes`, Escape, and `deactivateServer:`/`activateServer:` while `konbu-ui` runs, asserting `st.ui_launcher` and menu item enablement survive and the child is still reaped via `NOTE_EXIT` + `WNOHANG` with zero zombies (`ECHILD` / `ESRCH`).
   - **H2 (`app/konbu-ui/check.odin`, `app/konbu-ui/check_test.odin`)**: passed `zenz.ADAPTER_NAME` (`"zenz-hc4"`) and `rwkv.ADAPTER_NAME` (`"rwkv7"`) to `model_fetch.inspect_model` in `resolve_check_model_config` instead of `"zenz"` / `"rwkv"`. Added `test_s11_check_page_discovers_installed_zenz_without_overrides`, installing a tiny `zenz-v3.5-xsmall` model under `KONBU_HOME/models` via `model_fetch.fetch_model` and verifying Check discovers, opens (`model_state == .Ready`), and scores with it without `has_check_adapter` or `check_model_dir`.
   - **M1 (`app/konbu-ui/pages.odin`, `app/konbu-ui/check_test.odin`)**: precomputed candidate pill and per-finding Apply button rects in `build_check_page` so each finding card's `border_c` frame and `COLOR_CARD` fill are emitted BEFORE its buttons (matching `build_settings_page`). Added `test_s11_check_page_findings_offscreen_capture_buttons_visible`, capturing 1x/2x Check-page frames with findings shown and asserting sampled pixels on selected/unselected candidate pills (`COLOR_ACCENT` / `COLOR_BTN`), Apply button (`COLOR_ACCENT`), and card body (`COLOR_CARD`).
   - **M2 (`app/konbu-ui/check.odin`, `app/konbu-ui/check_test.odin`)**: updated `Check_Handoff` to enqueue `Check_Handoff_Item{res, on_result, sink_ctx}`, wired `worker.start` `on_result = check_on_worker_result`, invoked `item.on_result(item.res, item.sink_ctx)` on the main thread inside `app_poll_check` so `worker`'s `gated_on_result` (and formally verified `core/request.deliver`) runs before `handle_check_worker_result`, and ignored `.Drop` results immediately. Added `test_s11_check_page_handoff_runs_request_deliver_gate` proving an expired queued batch is converted to `.Deadline` (`batches_done == 0`, `batches_failed >= 1`, 0 findings).
   - **L1 (`imk/client_call.m`)**: allocated `konbu_proc_watch_t` via `calloc` BEFORE `dispatch_source_create`, freeing it if `dispatch_source_create` returns `NULL` so `-fobjc-arc` never releases a suspended dispatch source.
   - **Test hygiene (`app/konbu-ui/ui_test.odin`, `app/konbu-ui/check_test.odin`)**: guarded `delete(encoded_repo)` / `delete(zenz_manifest_str)` on `strings.replace_all`'s `was_allocation` return value, fixing a double-free caught under ThreadSanitizer (`17/17` tests pass under TSan with 0 races and 0 bad frees).

## Commands Run and Results

| Command | Result | Log / Details |
|---|---|---|
| `python3 -B .agents/odin-safety/check.py --strict imk/session_host.odin app/konbu-ui` | PASS (exit 0) | `odin safety: 8 files, 0 findings` |
| `timeout -k 5 900 mise run verify:packages` | PASS (exit 0, 7.83s) | `Darwin imports checked in 117 production files`; all package boundary rules satisfied (`task-88.log`) |
| `timeout -k 5 900 mise run verify:safety` | PASS (exit 0, 4.36s) | `odin safety: 161 files, 0 findings`; 6/6 checker tests; 7/7 safety example tests (`task-101.log`) |
| `timeout -k 5 900 mise run verify:ui` | PASS (exit 0, 6.42s) | `settings` 5/5 (1 thread), `model/fetch` 7/7, `app/konbu-ui` 17/17 inline (0 leaks), `test_ui.py` (`draws=3 gpu_completed=3 models=2`), `test_model_fetch_lifecycle.py` (`task-101.log`) |
| `odin test app/konbu-ui -debug -sanitize:thread -define:ODIN_TEST_INLINE=true ...` | PASS (exit 0, 1.21s) | 17/17 tests under ThreadSanitizer, 0 races, 0 leaks, 0 bad frees (`task-101.log`) |
| `timeout -k 5 900 mise run bundle` | PASS (exit 0, 82.22s) | Built and ad-hoc signed `bin/Konbu.app` with updated `konbu`, `konbu-ui`, `konbu-model`, `konbu.dict`, `models.json`, `konbu.icns`, and `licenses/` (`task-88.log`) |
| `timeout -k 5 900 mise run bundle:check` | PASS (exit 0, 1.54s) | Info.plist OK, notices match, `codesign --verify --deep --strict` valid on `konbu`, `konbu-ui`, `konbu-model`, `otool -L` system libraries only, `konbu --self-test PASS` (`selectors=12/12 typing=50/50 scenarios=26/26 panel=3/3 path_ok_failures=0`), bundled `konbu-ui --smoke` (`draws=3 gpu_completed=3 models=2`, 0 writes under `HOME`, `task-88.log`) |
| `timeout -k 5 600 mise run test` | PASS (exit 0, 367.46s) | Full offline suite including updated `imk` (debug+ASan+release with extended H1 launcher test), `app/konbu-ui` 17/17, `worker` ASan+TSan, `panel`, `settings`, `model/fetch`, `cmd/konbu-model`, and 30/30 `tests/coverage_negative.py` (`task-107.log`) |

## Unverified

- **Full `mise run coverage`**: not run locally per `.raven/workflow/current.json` ("Do not run the whole `mise run coverage` yourself: the workflow runs it right after you return"); no files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified.
- **Interactive on-screen `konbu-ui` & live `IMKServer` launch**: automated tests run `konbu-ui` in gekko unattended mode (`!visible && !key && !main`) and test the `posix_spawn` + `NOTE_EXIT` launcher with a synthetic executable child and fake activation hook; interactive window appearance, live system pasteboard Cmd+V/Cmd+C, real HTTPS Hugging Face downloads through the UI, and live macOS `IMKServer` menu launching await manual owner verification (recorded as UNVERIFIED in `docs/manual-check.md`).

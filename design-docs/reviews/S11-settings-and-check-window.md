# Independent Implementation Review: S11-settings-and-check-window

Date: 2026-12-29  
Slice: `S11-settings-and-check-window` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S11-settings-and-check-window.md))  
Reviewed against: [requirements.md](../requirements.md) (R5, R7, R8, R9), [design.md](../design.md) (Sections 4.3, 9, 10, 11.2, 12, 13, 14, 15), [S11a-settings-window.md](S11a-settings-window.md), `.agents/odin-safety/GUIDE.md`, `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved** — 0 high, 0 medium, 1 low finding (pre-existing test-hygiene issue in `model/fetch/fetch_test.odin`). All five prior findings (H1, H2, M1, M2, L1) from the previous S11 review round and all three low findings (L1, L2, L3) from `S11a-settings-window.md` have been resolved and verified.

---

## Resolution of Prior S11 Review Findings

- **H1 (Resolved)**: Removed the accidental `ui_launcher_destroy` blocks from `session_hide_panel` ([imk/session_host.odin:1549-1561](../../imk/session_host.odin#L1549-L1561)) and `ensure_session_panel` ([imk/session_host.odin:1686-1709](../../imk/session_host.odin#L1686-L1709)), keeping destruction solely in `session_table_destroy` ([imk/session_host.odin:254-257](../../imk/session_host.odin#L254-L257)) and replacement in `session_table_configure_ui_launcher` ([imk/ui_launcher_darwin.odin:360-362](../../imk/ui_launcher_darwin.odin#L360-L362)). `test_s11_ui_launcher_spawns_no_text_answers_keys_and_reaps_without_zombie` ([imk/s11_ui_launcher_darwin_test.odin:313-355](../../imk/s11_ui_launcher_darwin_test.odin#L313-L355)) now opens the candidate panel via Space (`panel_unattended = true`), calls `controller_hide_palettes`, Escape, `controller_deactivate`, and `controller_activate` while `konbu-ui` runs, proving `st.ui_launcher` and both menu items survive and the child is reaped via `NOTE_EXIT` + `WNOHANG` with zero zombies (`ECHILD` / `ESRCH`).
- **H2 (Resolved)**: `resolve_check_model_config` ([app/konbu-ui/check.odin:298-315](../../app/konbu-ui/check.odin#L298-L315)) now passes `zenz.ADAPTER_NAME` (`"zenz-hc4"`) and `rwkv.ADAPTER_NAME` (`"rwkv7"`) to `model_fetch.inspect_model`, matching [model/fetch/fetch.odin:372-375](../../model/fetch/fetch.odin#L372-L375). `test_s11_check_page_discovers_installed_zenz_without_overrides` ([app/konbu-ui/check_test.odin:706-785](../../app/konbu-ui/check_test.odin#L706-L785)) installs a tiny `zenz-v3.5-xsmall` model under `KONBU_HOME/models` and verifies the Check page discovers, opens (`model_state == .Ready`), and scores with it without `has_check_adapter` or `check_model_dir`.
- **M1 (Resolved)**: `build_check_page` ([app/konbu-ui/pages.odin:639-676](../../app/konbu-ui/pages.odin#L639-L676)) precomputes candidate pill and per-finding Apply rects and emits each finding card's border and `COLOR_CARD` background BEFORE its buttons. `test_s11_check_page_findings_offscreen_capture_buttons_visible` ([app/konbu-ui/check_test.odin:787-881](../../app/konbu-ui/check_test.odin#L787-L881)) captures 1x and 2x frames with findings displayed and asserts sampled BGRA pixels on selected/unselected candidate pills (`COLOR_ACCENT` / `COLOR_BTN`), the Apply button (`COLOR_ACCENT`), and the card body (`COLOR_CARD`).
- **M2 (Resolved)**: `Check_Handoff` ([app/konbu-ui/check.odin:33-47, 87-118](../../app/konbu-ui/check.odin#L33-L118)) now enqueues `Check_Handoff_Item{res, on_result, sink_ctx}`, wires `worker.start` with `on_result = check_on_worker_result`, and invokes `item.on_result(item.res, item.sink_ctx)` on the main thread inside `app_poll_check` ([app/konbu-ui/check.odin:625-660](../../app/konbu-ui/check.odin#L625-L660)) with the mutex unlocked so `worker`'s `gated_on_result` (and formally verified `core/request.deliver`) runs before `handle_check_worker_result` inspects scores (`worker.free_result` also releases `res._gate` cleanly on shutdown). `test_s11_check_page_handoff_runs_request_deliver_gate` ([app/konbu-ui/check_test.odin:883-955](../../app/konbu-ui/check_test.odin#L883-L955)) proves an expired queued batch is converted to `.Deadline` (`batches_done == 0`, `batches_failed >= 1`, 0 findings).
- **L1 (Resolved)**: `konbu_proc_watch_create` ([imk/client_call.m:354-379](../../imk/client_call.m#L354-L379)) now allocates `konbu_proc_watch_t` via `calloc` BEFORE `dispatch_source_create`, freeing `w` on failure so `-fobjc-arc` never releases a suspended dispatch source.

---

## Acceptance Check

1. **`konbu-ui` is in the bundle and is drawn by gekko only. Its settings page changes live conversion, model, context and punctuation, and the input method uses the new values at the next activation.** — **Met**
   - [scripts/bundle.py](../../scripts/bundle.py#L140-L370) builds, ad-hoc signs, and checks `bin/Konbu.app` containing `konbu`, `konbu-ui`, `konbu-model`, `konbu.dict`, `models.json`, `konbu.icns`, and `licenses/`. `mise run bundle:check` verifies `Info.plist`, notices parity, `codesign --verify --deep --strict`, system-only `otool -L` links on all three executables, `konbu --self-test PASS` (`selectors=12/12 typing=50/50 scenarios=26/26 panel=3/3 path_ok_failures=0`), and bundled `konbu-ui --smoke` (`draws=3 gpu_completed=3 models=2`, 0 writes under `HOME`).
   - `mise run verify:packages` enforces `--portable app/konbu-ui` (zero direct Apple framework imports) and forbids `imk`, `model/zenz/metal`, and `model/rwkv/metal` in `app/konbu-ui` ([scripts/packages.json](../../scripts/packages.json#L565-L598)).
   - [engine/session.odin](../../engine/session.odin#L1271-L1328), [engine/session_keys.odin](../../engine/session_keys.odin#L895-L1001), and [imk/model_host.odin](../../imk/model_host.odin#L283-L390) propagate and apply all four settings (`live`, `model`, `use_context`, `punctuation`) on initial load and mtime hot-reload at `activateServer:`, including sentence-end rollover on `．` when period style is active. Verified by `test_s11_punctuation_styles` ([engine/session_test.odin:5127-5185](../../engine/session_test.odin#L5127-L5185)) and `test_s11_settings_all_four_fields_applied_on_next_activation` ([imk/s11_ui_launcher_darwin_test.odin:103-228](../../imk/s11_ui_launcher_darwin_test.odin#L103-L228)).

2. **The model page shows licence, size and source before a download and runs the same code as `konbu-model fetch`, with progress and errors. Tests use a local file URL and a temporary `KONBU_HOME`.** — **Met**
   - Shared `model/fetch` package is invoked by both `cmd/konbu-model` and [app/konbu-ui/download.odin](../../app/konbu-ui/download.odin#L222).
   - [model/fetch/staging.odin](../../model/fetch/staging.odin#L27-L185) uses `posix.posix_spawn` + `posix_spawn_file_actions_adddup2` + `POSIX_SPAWN_CLOEXEC_DEFAULT` on Darwin, avoiding multithreaded `fork()` crashes while preserving parent-death-safe reaping and distinct signal reporting.

3. **The check page finds errors in pasted text, applies them one by one, lets the user choose another candidate for each place, applies all eligible ones together, and copies the result. A test covers each of these four actions.** — **Met**
   - [app/konbu-ui/check.odin](../../app/konbu-ui/check.odin) drives `correct.Checker`, `worker.Worker` (with main-thread `core/request.deliver` gating), `core/fix`, and `core/text.shift_range` over `gekko:text_field` (`multiline = true`, `line_breaks = .Reject` as required by `tf.config_valid`).
   - `test_s11_check_page_four_actions_unattended` ([app/konbu-ui/check_test.odin:386-523](../../app/konbu-ui/check_test.odin#L386-L523)) covers Paste, Check, selecting the 2nd alternative (`医師`), applying one by one with `core/text.shift_range`, applying all eligible together, Copy Result, and Revert in gekko unattended mode (`!visible && !key && !main`).
   - `test_s11_check_page_no_model_and_offscreen_capture`, `test_s11_check_page_discovers_installed_zenz_without_overrides`, `test_s11_check_page_findings_offscreen_capture_buttons_visible`, and `test_s11_check_page_handoff_runs_request_deliver_gate` cover no-model handling, real `zenz-v3.5-xsmall` discovery/scoring, visible button rendering at 1x/2x, and main-thread deadline gating.

4. **The settings file is replaced atomically, keeps unknown fields, and a broken file gives defaults without being overwritten.** — **Met**
   - Verified in `settings/settings.odin` and `settings/settings_test.odin` (5/5 tests pass under `-define:ODIN_TEST_THREADS=1`).

5. **The input method starts `konbu-ui`, passes no text on its command line and reaps it through a process event source and `WNOHANG`. A test shows that key events are answered while the child runs and that no zombie remains. `konbu-ui` is tested in gekko's unattended mode without showing a window.** — **Met**
   - [imk/ui_launcher_darwin.odin](../../imk/ui_launcher_darwin.odin) and [imk/client_call.m](../../imk/client_call.m#L329-L407) spawn `konbu-ui` via `posix_spawn` with enum-restricted `--page` flags (zero user text), bring an already-running child to front via `NSRunningApplication`, and reap via main-queue `DISPATCH_SOURCE_TYPE_PROC` (`NOTE_EXIT`) + `waitpid(..., WNOHANG)`.
   - `test_s11_ui_launcher_spawns_no_text_answers_keys_and_reaps_without_zombie` ([imk/s11_ui_launcher_darwin_test.odin:236-415](../../imk/s11_ui_launcher_darwin_test.odin#L236-L415)) verifies argv contains no user text, key events and candidate panel open/hide/deactivate work while the child runs, a second menu click activates the existing PID, and exit reaping leaves zero zombies (`ECHILD` / `ESRCH`).
   - `app/konbu-ui` tests and `tests/test_ui.py` run in gekko unattended mode without showing a window.

6. **No test writes to `~/Library`.** — **Met**
   - All tests isolate `KONBU_HOME`/`HOME` in temporary directories; `tests/test_ui.py` and `scripts/bundle.py check` assert zero created paths under fake `HOME`.

7. **The three low findings of `design-docs/reviews/S11a-settings-window.md` are fixed as their 'Required change' lines say.** — **Met**
   - **S11a L1**: [app/konbu-ui/scene.odin:761-766](../../app/konbu-ui/scene.odin#L761-L766) polls `download_poll` regardless of `download_start`'s return value and refreshes installed flags on `just_finished`; [app/konbu-ui/download.odin:186](../../app/konbu-ui/download.odin#L186) ignores terminal stages in `on_fetch_progress`; covered by `test_s11a_l1_fast_download_without_barrier_updates_installed`.
   - **S11a L2**: `mise.toml`, [scripts/packages.json:47](../../scripts/packages.json#L47), and `scripts/run_tests.py` run `settings` with `-define:ODIN_TEST_THREADS=1` in both `verify:ui` and `test`.
   - **S11a L3**: [app/konbu-ui/scene.odin:807-827](../../app/konbu-ui/scene.odin#L807-L827) clears `hover_id` on `.Leave` and background move, rebuilds the scene, and calls `window.request_display`; covered by `test_s11a_l3_pointer_leave_and_background_clears_hover_and_redraws`; `check.py --strict` passes with 0 findings.

---

## Independent Verification Evidence

- `.raven/workflow/verify.log` (finished `2026-12-29 05:38:44`, strictly after all source/test edits at `<= 05:20:32`) confirms exit `0` for:
  - `mise run test` (`verify:packages`, `verify:safety` `161 files, 0 findings`, `cli` 137/137, `model` 39/39, `dict` 5/5, `eval`, `request` 3/3, `fix` 5/5, `odin-scan` 3/3, `settings` 5/5 on 1 thread, `imk` 53/53 debug + ASan + release, `worker` 13/13 debug + ASan + TSan, `panel` 6/6, `konbu-ui` 17/17 inline, `test_ui.py` `draws=3 gpu_completed=3 models=2`, `test_model_fetch_lifecycle.py`, and 30/30 `tests/coverage_negative.py`)
  - `mise run coverage` (`passed = true`, `225.36s`)
  - `mise run dict:build`
  - `mise run model:fetch`
  - `mise run verify:ui`
  - `mise run bundle`
  - `mise run bundle:check`
- Independent foreground checks run during this review:
  - `python3 -B .agents/odin-safety/check.py --strict settings model/fetch app/konbu-ui imk/ui_launcher_darwin.odin imk/session_host.odin imk/model_host.odin engine/session.odin engine/session_keys.odin`: PASS (`18 files, 0 findings`).
  - `odin test app/konbu-ui -debug -sanitize:thread -define:ODIN_TEST_INLINE=true ...`: PASS (`17/17` tests in `1.371s`, 0 races, 0 leaks, 0 bad frees).
  - `odin test model/fetch -debug -sanitize:thread ...`: 0 TSan data races and 0 leaks in production code; surfaced pre-existing test-only bad free on `strings.replace_all` in `model/fetch/fetch_test.odin` when `TMPDIR` contains no spaces (recorded as L1 below).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `225.36s`, generated `2026-12-29 05:37:59`) and `.raven/workflow/verify.log`:

- **Overall**: `core_entries_pct = 100.00%` (`79/79`, threshold `>= 100.0%`), `core_mapped_pct = 100.00%` (`79/79`, `0` exemptions, threshold `>= 90.0%`), `mapped_passed_pct = 100.00%` (`96/96`, threshold `>= 100.0%`), `obligations_covered_pct = 100.00%` (`79/79`, threshold `>= 95.0%`), `procs_with_killed_mutant_pct = 100.00%` (`79/79`, threshold `>= 100.0%`), `mutants_killed_pct = 99.13%` (`227/230` counted, `1` equivalent = `0.43%`, threshold `>= 80.0%`), `model_actions_reached_pct = 100.00%` (`37/37`, threshold `>= 100.0%`), `quint_branches_reached_pct = 100.00%` (`310/310`, threshold `>= 95.0%`), `core_lines = 2634/47485` (`5.55%`), `lean_audit`: `ok = true` (`4062` declarations across `12` modules, `0` problems).
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), all 6 extractions fresh, `50/50` theorems passed (`dict` 13/13, `kana` 7/7, `lattice` 11/11, `rank` 5/5, `segs` 5/5, `text` 9/9), `38/38` `no_fault` obligations covered, `106/107` mutants killed (`0` equivalent, 1 pre-existing survivor in `dict.find_value`).
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `41/41` procedures mapped (`0` exemptions), all 3 extractions fresh, Apalache checks all `ok = true` (`compose` depth `4`, `fix` 5 checks depth `4`, `request` depth `7`), `37/37` actions reached (`100.0%`), `310/310` branches reached (`100.0%`: `compose` `132/132`, `fix` `120/120`, `request` `58/58`), `26/26` witnesses reached (`compose` 13/13, `fix` 9/9, `request` 4/4), `41/41` fault probes passed, `121/123` counted mutants killed (`compose` `53/54` with `1` equivalent, `fix` `44/45` with `1` survivor, `request` `24/24`).
- **Assessment**: Core coverage, thresholds (`coverage/thresholds.json`), Lean proofs, Quint models, replay bindings, and mutation killing are completely intact with zero regressions and zero exemptions. S11 adds UI/IMK/engine-shell code outside `core/` and properly routes Check-page state transitions through verified `core/fix`, range adjustments through verified `core/text.shift_range`, and main-thread result delivery through verified `core/request.deliver` (via `worker`'s `gated_on_result`).

---

## Findings

### Low Severity

#### L1 (Low) — Pre-existing unguarded `delete` of `strings.replace_all` return value in `model/fetch/fetch_test.odin`
- **File and lines**: [model/fetch/fetch_test.odin](../../model/fetch/fetch_test.odin#L193), [model/fetch/fetch_test.odin](../../model/fetch/fetch_test.odin#L546), [model/fetch/fetch_test.odin](../../model/fetch/fetch_test.odin#L611), [model/fetch/fetch_test.odin](../../model/fetch/fetch_test.odin#L659), [model/fetch/fetch_test.odin](../../model/fetch/fetch_test.odin#L724)
- **Evidence**: Five pre-existing tests in `model/fetch/fetch_test.odin` ignore the `was_allocation` boolean returned by `strings.replace_all(repo_dir, " ", "%20", context.allocator)` and unconditionally `delete(encoded_repo)` alongside `defer delete(repo_dir)`. When `TMPDIR` contains no spaces (e.g. default macOS `/var/folders/...`), `strings.replace_all` returns the input slice without allocating, causing a double-free detected by Odin's tracking allocator (`5 tests failed` with `1 bad free` each when run outside a space-containing `TMPDIR`). Production `model/fetch` code is unaffected and had 0 TSan races and 0 leaks.
- **Required change**: Capture `encoded_repo, was_alloc := strings.replace_all(...)` and guard `defer if was_alloc { delete(encoded_repo) }` at those five sites (matching the fix already applied in `app/konbu-ui/ui_test.odin` and `app/konbu-ui/check_test.odin`).

# Independent Implementation Review: S11a-settings-window

Date: 2026-12-28  
Slice: `S11a-settings-window` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S11a-settings-window.md))  
Reviewed against: [requirements.md](../requirements.md) (R7, R8), [design.md](../design.md) (Sections 3, 4.3, 8.1, 11.2, 14, 15, 17), `.agents/odin-safety/GUIDE.md`, `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved** — 0 high, 0 medium, 3 low findings.

---

## Acceptance Check

1. **Settings file is replaced atomically, keeps unknown fields, and a broken file gives defaults without being overwritten; holds live conversion, model, context, and punctuation**: Met.
   - [settings/settings.odin](../../settings/settings.odin#L387-L503) implements `save` with `write_atomic` (unique sibling `.settings.tmp.<pid>.<tick>.<attempt>` opened with `O_WRONLY | O_CREAT | O_EXCL`, `EINTR`-safe write loop, `posix.fsync`, `posix.close`, `posix.rename`, and `posix.unlink` on any failure). Unknown top-level JSON fields from any valid existing JSON object at `path` are preserved across saves while updating `live`, `model`, `context`, and `punctuation`.
   - `load` ([settings/settings.odin](../../settings/settings.odin#L285-L343)) returns `defaults()` with `.Not_Found` without creating the file when missing, and `defaults()` with `.Broken` without overwriting the file on directory/unreadable/syntax/non-object/wrong-type/invalid-enum inputs.
   - [settings/settings_test.odin](../../settings/settings_test.odin) verifies all 48 combinations of `(live, model, use_context, punctuation)`, zero leftover temporary files, unknown-field preservation (bool, int, Unicode string, nested object/array/null), 9 broken-file inputs left byte-identical on disk, and `KONBU_HOME` / `HOME` resolution.

2. **Settings page changes these four values; `konbu-ui` is drawn by gekko only and tested in gekko's unattended mode without showing a window, by `mise run verify:ui`**: Met.
   - [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin) and [app/konbu-ui/main.odin](../../app/konbu-ui/main.odin) build the Settings and Models pages exclusively on `gekko:ui`, `gekko:scene_paint`, and `gekko:window`. `mise run verify:packages` enforces `--portable app/konbu-ui` (zero direct Apple framework imports) and `deps.py` boundaries (`--require settings --require model/fetch --require vendor/gekko/ui --require vendor/gekko/window --require vendor/gekko/scene_paint --forbid imk`).
   - `test_settings_page_unattended_changes_all_four_fields` ([app/konbu-ui/ui_test.odin](../../app/konbu-ui/ui_test.odin#L261-L353)) clicks all four settings controls through `app_click_control` -> `app_handle_pointer` -> `gekko:ui` hit-testing in an unattended session, asserting `window.unattended_process_inert()`, `!visible && !key && !main`, real Metal frame completions (`gpu.completed >= 2 && gpu.failed == 0`), disk persistence via `settings.load`, and unknown-field preservation.
   - `test_broken_settings_file_not_overwritten_by_ui` ([app/konbu-ui/ui_test.odin](../../app/konbu-ui/ui_test.odin#L357-L407)) verifies the warning banner and defaults while leaving broken `settings.json` bytes untouched.
   - `test_offscreen_capture_settings_and_models_pages` ([app/konbu-ui/ui_test.odin](../../app/konbu-ui/ui_test.odin#L690-L755)) captures real BGRA8 pixels at 1× and 2× for both pages (using real `models/models.json`) and asserts distinct non-empty renderings.
   - [tests/test_ui.py](../../tests/test_ui.py) builds and runs the standalone `konbu-ui --smoke` executable in unattended mode, asserting exit 0 (`draws=2 gpu_completed=2 models=2`), exit 2 on unknown flags, and zero writes under `HOME`.
   - `mise run verify:ui` runs `settings`, `model/fetch`, `app/konbu-ui` (inline), and `tests/test_ui.py`; independently re-run in foreground (`Finished in 2.70s`, exit 0).

3. **Model page shows licence, size, and source before a download and runs the same code as `konbu-model fetch`, with progress and errors; window keeps answering during a download; tests use a local `file://` URL and a temporary `KONBU_HOME`**: Met.
   - [model/fetch/fetch.odin](../../model/fetch/fetch.odin) extracts the shared manifest loader, `/usr/bin/curl` downloader (`--proto =https` in production, `--proto =file` for local `file://` test URLs, no project/user metadata in requests), SHA-256 & size check, BPE compiler, safetensors converter (`zenz` and `rwkv`), and atomic staging/rename installer. Both [cmd/konbu-model/main.odin](../../cmd/konbu-model/main.odin#L46) and [app/konbu-ui/download.odin](../../app/konbu-ui/download.odin#L222) call `konbu:model/fetch.fetch_model` directly.
   - `build_models_page` ([app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L533-L553)) renders size (MB, bytes, file count), licence, source URL, and repository/revision before download, plus visual progress bar, stage/byte/percentage status, and error lines.
   - [app/konbu-ui/download.odin](../../app/konbu-ui/download.odin) runs `fetch_model` on a background thread (`thread.create_and_start_with_poly_data` with heap-owned `Download_Shared` and `Download_Job`, atomic `cancel`, mutex-guarded snapshots, and `thread.destroy` reaping).
   - `test_model_page_disclosure_download_and_responsiveness` ([app/konbu-ui/ui_test.odin](../../app/konbu-ui/ui_test.odin#L412-L545)) verifies pre-download disclosure, deterministically gates the worker inside `.Downloading`, exercises tab switches, Live toggle, atomic disk save, and Metal redraw while the download is active, then verifies installed `konbu.weights` opens cleanly via `zenz.open_weights`.
   - `test_model_page_error_and_cancel` ([app/konbu-ui/ui_test.odin](../../app/konbu-ui/ui_test.odin#L549-L687)) verifies bad SHA-256 error reporting and mid-download Cancel both leave no `konbu.weights` behind.

4. **No test writes to `~/Library`**: Met.
   - All tests in `settings/settings_test.odin`, `model/fetch/fetch_test.odin`, `cmd/konbu-model/fetch_test.odin`, and `app/konbu-ui/ui_test.odin` operate strictly on temporary directories and `KONBU_HOME` (and `test_resolve_paths_respects_konbu_home` redirects `HOME` to a temp directory and asserts `!os.exists(hp.data_dir)`).
   - `tests/test_ui.py` redirects both `HOME` and `KONBU_HOME` to temporary directories and asserts `list(fake_home.rglob("*")) == []`.

---

## Correctness, Safety & Verification Evidence

- **Independent checks run**:
  - `mise run verify:ui`: PASS (exit 0, `2.70s` — `settings` 4/4, `model/fetch` 2/2, `app/konbu-ui` 5/5 inline with fatal bad-memory checks and 0 leaks, `tests/test_ui.py` `konbu-ui smoke ok draws=2 gpu_completed=2 models=2`).
  - `app/konbu-ui` under ThreadSanitizer (`-debug -sanitize:thread -define:ODIN_TEST_INLINE=true`): PASS (5/5 tests in `595.171ms`, 0 races, 0 leaks).
  - `model/fetch` under ThreadSanitizer (`-debug -sanitize:thread`): PASS (2/2 tests in `79.038ms`, 0 races, 0 leaks).
  - `settings` under ThreadSanitizer (5 runs): PASS (4/4 tests per run, 0 leaks; see L2 regarding concurrent `setenv`/`getenv` in uninstrumented libSystem).
- **Verification logs**: `.raven/workflow/verify.log` (timestamped `2026-12-28 07:20:13`, after all edits) confirms exit `0` for `mise run test` (all offline tests including `settings`, `model/fetch`, `cmd/konbu-model`, `app/konbu-ui`, `tests/test_ui.py`, `worker` ASan/TSan, `panel`, and 21/21 `tests/coverage_negative.py`), `mise run coverage`, `mise run verify:ui`, `mise run verify:packages` (`87 production files` checked), and `mise run verify:safety` (`odin safety: 120 files, 0 findings`).
- **UTF-8 & label safety**: `sanitize_label_text` ([app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L139-L160)) strips invalid UTF-8 and all 7 Unicode hard breaks so bounded error/file strings cannot cause `scene_paint` label rejection.
- **Process cleanup**: `download_via_curl` ([model/fetch/fetch.odin](../../model/fetch/fetch.odin#L442-L484)) polls non-blockingly via `os.process_wait(proc_handle, 0)` and always kills and reaps `curl` on cancellation or wait error.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`2026-12-28 07:19:57`) and `.raven/workflow/verify.log`:

- **Overall**: `passed = true`; `core_entries_pct = 100.00%` (`59/59`, threshold `>= 100.0%`), `core_mapped_pct = 100.00%` (`59/59`, `0` exemptions, threshold `>= 90.0%`), `mapped_passed_pct = 100.00%` (`71/71`, threshold `>= 100.0%`), `obligations_covered_pct = 100.00%` (`59/59`, threshold `>= 95.0%`), `procs_with_killed_mutant_pct = 100.00%` (`59/59`, threshold `>= 100.0%`), `mutants_killed_pct = 99.41%` (`169/170` counted, `0` equivalent, threshold `>= 80.0%`), `model_actions_reached_pct = 100.00%` (`21/21`, threshold `>= 100.0%`), `quint_branches_reached_pct = 98.68%` (`150/152`, threshold `>= 95.0%`), `core_lines = 2072/28284` (`7.33%`).
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), all 6 extractions fresh, `50/50` theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`0` equivalent, 1 pre-existing survivor in `dict.find_value`).
- **Quint (`core/compose`, `core/request`)**: `21/21` procedures mapped (`0` exemptions), both extractions fresh, Apalache depth `4` (`compose`) and `7` (`request`) both `apalache_ok = true`, `21/21` actions reached (`100.0%`), `150/152` branches reached (`98.68%`; `compose` `100/102`, `request` `50/50`), `10/10` witnesses reached, `21/21` fault probes passed, `63/63` mutants killed (`42/42` in `compose`, `21/21` in `request`, `0` equivalent, `0` survived).
- **Assessment**: Intact with zero regressions. Per design 3 and 15.3, `settings/`, `model/fetch/`, and `app/konbu-ui/` are I/O and UI shell packages outside `core/` verified by unit tests, unattended gekko/Metal tests, and tracking allocator / sanitizer checks. No core procedure was left unmapped, no exemption was added, and no test, threshold (`coverage/thresholds.json`), or proof was weakened.

---

## Findings

### Low Severity

#### L1 (Low) — Fast-completion `just_finished` edge drop, missed start-failure poll, and brief terminal-stage tear in download state sync
- **File and lines**: [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L758-L763), [app/konbu-ui/download.odin](../../app/konbu-ui/download.odin#L176-L197)
- **Evidence**:
  1. In `activate_control` ([app/konbu-ui/scene.odin:759-762](../../app/konbu-ui/scene.odin#L759-L762)), after `download_start` succeeds, `app.dl_snap = download_poll(&app.downloads)` and `app.last_dl_version = app.dl_snap.version` are updated without checking `if app.dl_snap.just_finished { refresh_installed_flags(app) }`. Because `download_poll` clears `sh.finished = false` on read ([app/konbu-ui/download.odin:352-357](../../app/konbu-ui/download.odin#L352-L357)), if the worker completes before line 760 (possible on fast cached re-downloads or local `file://` fetches under load), `just_finished` is consumed and `app.models[idx].installed` remains `false` (showing `"Not installed"` / `"Download"` alongside `"Installed (...)"`) until the user switches tabs.
  2. If `download_start` returns `false` (e.g., thread creation failure writes `sh.stage = .Failed` and `sh.error_buf`), the `if started` guard skips polling `app.dl_snap`, hiding the failure message.
  3. `on_fetch_progress` ([app/konbu-ui/download.odin:176-197](../../app/konbu-ui/download.odin#L176-L197)) publishes terminal stages (`.Done`, `.Cancelled`, `.Failed`) from `fetch_model` before `download_worker_proc` locks `sh.mutex` to set `sh.active = false`, `sh.stats`, and `sh.error_buf`, allowing a concurrent poll in that window to observe a brief torn frame (e.g., `stage == .Failed` with empty error or `stage == .Done` with `0 bytes, 0 tensors` while `active == true`).
- **Required change**: In `activate_control`, poll `app.dl_snap` regardless of `started`, update `app.last_dl_version`, and call `refresh_installed_flags(app)` when `app.dl_snap.just_finished` is true; in `on_fetch_progress`, ignore terminal stages (`.Done`, `.Cancelled`, `.Failed`) so `download_worker_proc` publishes the terminal stage, `active = false`, `stats`, and `error_buf` atomically together. Add an unattended fast-download test without a progress barrier. (Can be folded into `S11-settings-and-check-window`.)

#### L2 (Low) — `settings` tests mutate process environment (`setenv`/`unsetenv`) under a 4-thread test runner
- **File and lines**: [settings/settings_test.odin](../../settings/settings_test.odin#L186-L235), [mise.toml](../../mise.toml#L154), [mise.toml](../../mise.toml#L604)
- **Evidence**: `mise run test` and `mise run verify:ui` execute `settings` with Odin's default 4-thread runner while `test_resolve_paths_respects_konbu_home` calls `os.set_env` / `os.unset_env` on `KONBU_HOME` and `HOME` concurrently with the other 3 tests calling `os.make_directory_temp("", ...)` (which reads `TMPDIR` via `posix.getenv`). Concurrent `setenv`/`unsetenv` and `getenv` is not thread-safe on POSIX/macOS.
- **Required change**: Run `settings` tests with `-define:ODIN_TEST_THREADS=1` (or `-define:ODIN_TEST_INLINE=true`) in `mise.toml` (`[tasks.test]` and `[tasks."verify:ui"]`). (Can be folded into `S11-settings-and-check-window`.)

#### L3 (Low) — Pointer `.Leave` skips hover redraw, and `check.py --strict` flags unchecked allocations in `scene.odin` and `model/fetch/fetch.odin`
- **File and lines**: [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L795-L800), [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L157), [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L572-L582), [model/fetch/fetch.odin](../../model/fetch/fetch.odin#L142-L166), [model/fetch/fetch.odin](../../model/fetch/fetch.odin#L573-L574)
- **Evidence**:
  1. `case .Leave:` in `app_handle_pointer` ([app/konbu-ui/scene.odin:795-800](../../app/konbu-ui/scene.odin#L795-L800)) sets `app.hover_id = ui.NO_ID` and `app.dirty = true` but returns immediately without rebuilding the scene or calling `window.request_display(app.win)`, leaving hover styling stuck until another event arrives.
  2. `python -B .agents/odin-safety/check.py --strict settings model/fetch app/konbu-ui` reports 12 `ALLOC` findings for unchecked `strings.clone` and `make` calls in `app/konbu-ui/scene.odin` (lines 157, 572, 582) and `model/fetch/fetch.odin` (lines 142–146, 164, 166, 573–574).
- **Required change**: Rebuild and request display on `.Leave` (and clear `hover_id` when pointer movement hits background), and check the allocator error returns on those `strings.clone` / `make` sites in `app/konbu-ui/scene.odin` and `model/fetch/fetch.odin`. (Can be folded into `S11-settings-and-check-window`.)

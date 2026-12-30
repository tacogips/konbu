# S11a-settings-window Progress

Date: 2026-12-28

## Built

1. **Settings package (`settings/`)**
   - [settings/settings.odin](../../settings/settings.odin): portable (`--portable settings`, zero Apple framework imports) JSON settings reader, atomic writer, and path resolver per `design-docs/design.md` §4.3.
     - Holds the four canonical fields: `live` (bool, default `true`), `model` (`zenz-v3.5-xsmall` default, `nagamochi-v1-stage2`, `none`), `use_context` (serialized as JSON key `"context"`, bool, default `true`), and `punctuation` (`kuten_touten` default `、。`, `comma_period` `，．`, `kuten_period` `、．`, `comma_touten` `，。`).
     - `resolve_paths` is the single path resolver: `KONBU_HOME` overrides `~/Library/Application Support/konbu` in tests (`settings.json` and `models/`).
     - `load` returns `defaults()` with `.Not_Found` when missing (creating nothing) and `defaults()` with `.Broken` when unreadable, syntactically invalid, non-object, or containing wrong known-field types/enum values, **without overwriting** the broken file.
     - `save` preserves any unknown top-level JSON fields already present in a valid object at `path`, writes formatted deterministic JSON to a unique temp file in the same directory (`O_CREAT | O_EXCL`), calls `fsync`, closes, and atomically replaces `path` via `rename` (unlinking the temp file on any error).
   - [settings/settings_test.odin](../../settings/settings_test.odin): 4 unit tests covering defaults and all 48 field-combination round-trips, unknown-field preservation (strings, ints, bools, nulls, Unicode, nested objects/arrays), broken-file non-overwrite semantics across 9 broken inputs, and `KONBU_HOME` / `HOME` path resolution without touching `~/Library`.

2. **Shared model fetch package (`model/fetch/`) and `cmd/konbu-model/` reuse**
   - [model/fetch/fetch.odin](../../model/fetch/fetch.odin): extracted the manifest loader, `/usr/bin/curl` downloader (`--proto =https` in production, `--proto =file` for local `file://` URLs in tests), SHA-256 & size verifier, BPE tokenizer compiler, safetensors converter (`zenz` and `rwkv`), and atomic staging/rename installer from `cmd/konbu-model/main.odin` into a portable shared package (`--portable model/fetch`) with live `Progress` callbacks (`Checking`, `Downloading`, `Verifying`, `Converting`, `Installing`, `Done`, `Cancelled`, `Failed`), byte-level download polling, and atomic `cancel` support (killing and reaping `curl` cleanly with zero zombies).
   - [model/fetch/fetch_test.odin](../../model/fetch/fetch_test.odin): 2 tests verifying `load_all_models` against `models/models.json`, pre-download size/URL metadata, pre-cancelled fetch behavior, and full stage progression through `Done`.
   - [cmd/konbu-model/main.odin](../../cmd/konbu-model/main.odin) and [cmd/konbu-model/fetch_test.odin](../../cmd/konbu-model/fetch_test.odin): updated to delegate directly to `konbu:model/fetch` so `konbu-model fetch` and `konbu-ui` execute the exact same download, verification, conversion, and atomic install code.

3. **Settings & Model window (`app/konbu-ui/`) on gekko**
   - [app/konbu-ui/download.odin](../../app/konbu-ui/download.odin): background download worker (`thread.create_and_start_with_poly_data` with heap-owned `Download_Job` and `Download_Shared`, atomic `cancel`, mutex-protected progress snapshots, clean `thread.destroy` reaping on completion and shutdown) so the gekko UI thread never blocks during downloads.
   - [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin): gekko-only (`gekko:ui`, `gekko:scene_paint`, `gekko:window`, enforced portable against direct Apple framework imports via `--portable app/konbu-ui`) Settings and Models pages:
     - **Settings page**: displays broken-file banner when `settings.load` returned `.Broken`, edits all four settings (`live`, `model`, `context`, `punctuation`), and saves atomically on each change.
     - **Models page**: loads `models/models.json` via `model_fetch.load_all_models` and displays each model's licence, total download size (MB, bytes, file count), source URL, repository/revision, and installed badge **before** downloading; provides `Download`/`Re-download`/`Cancel` actions, visual progress bar, stage/byte progress text, and error reporting.
   - [app/konbu-ui/main.odin](../../app/konbu-ui/main.odin): gekko `window.run` + `scene_paint.Host` host supporting both interactive mode (50 ms `window.Service_Timer` download progress polling) and gekko's unattended mode (`Config{unattended = true}`, `--unattended`, `--smoke`), plus `--page`, `--manifest`, and `--base-url`.
   - [app/konbu-ui/ui_test.odin](../../app/konbu-ui/ui_test.odin): 5 inline main-thread tests running real gekko unattended sessions (verifying `unattended_process_inert()` and `!visible && !key && !main`) with temporary `KONBU_HOME` and local `file://` URLs:
     - `test_settings_page_unattended_changes_all_four_fields`: exercises all four settings controls through pointer hit-testing, checks atomic disk persistence and unknown-field preservation, and checks Metal frame completion.
     - `test_broken_settings_file_not_overwritten_by_ui`: confirms defaults + warning banner are displayed while broken `settings.json` bytes stay untouched on disk.
     - `test_model_page_disclosure_download_and_responsiveness`: confirms licence, size, and source URL appear before download, starts a real `file://` download on the worker thread, proves the UI answers tab switches, settings toggles, disk saves, and redraws while downloading, and verifies converted `konbu.weights` opens via `zenz.open_weights`.
     - `test_model_page_error_and_cancel`: verifies bad SHA-256 displays an error without leaving `konbu.weights`, and mid-download Cancel stops cleanly without leaving `konbu.weights`.
     - `test_offscreen_capture_settings_and_models_pages`: renders both Settings and Models pages (loaded with real `models/models.json`) via `scene_paint.capture` at scales 1 and 2 and verifies distinct non-empty BGRA8 output.
   - [tests/test_ui.py](../../tests/test_ui.py): builds the standalone `app/konbu-ui` binary and runs `--smoke` with isolated temporary `HOME` and `KONBU_HOME`, asserting exit 0, Metal frame completion, exit 2 on unknown flags, and zero files created under `HOME` (confirming no test writes to `~/Library`).

4. **Task and boundary wiring (`mise.toml`)**
   - Added `mise run verify:ui` running `settings`, `model/fetch`, `app/konbu-ui` (inline unattended mode), and `tests/test_ui.py`.
   - Wired `settings`, `model/fetch`, `app/konbu-ui`, and `tests/test_ui.py` into `mise run test`, `mise run verify:safety` (strict `odin check`), and `mise run verify:packages` (`darwin_imports.py --portable` for `settings`, `model/fetch`, `app/konbu-ui`, plus `deps.py` boundary rules).

## Commands Run and Results

| Command | Result | Log | Details |
|---|---|---|---|
| `mise run verify:ui` | PASS (exit 0, 3.20s) | `.raven/s11a-logs/verify-ui.log` | `settings` (4 tests), `model/fetch` (2 tests), `app/konbu-ui` (5 unattended inline tests, 0 leaks), `tests/test_ui.py` (`konbu-ui smoke ok draws=2 gpu_completed=2 models=2`, 0 writes under `HOME`) |
| `mise run verify:packages` | PASS (exit 0, 7.23s) | `.raven/s11a-logs/verify-packages.log` | `darwin_imports.py` across 87 production files (`settings`, `model/fetch`, `app/konbu-ui` portable with zero Apple imports); `deps.py` boundary checks across all packages |
| `mise run verify:safety` | PASS (exit 0, 3.04s) | `.raven/s11a-logs/verify-safety.log` | `odin safety: 120 files, 0 findings`; 6 checker tests + 7 Odin safety tests; strict `odin check` on all packages including `settings`, `model/fetch`, `app/konbu-ui` |
| `app/konbu-ui` release test (`-o:speed`, 5 consecutive runs) | PASS (exit 0, 5/5 runs) | task-161 | 5/5 tests passed in 239–287 ms per run with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and 0 leaks |
| `mise run test` | PASS (exit 0, 303.15s) | `.raven/s11a-logs/test.log` | Full offline test suite including `settings`, `model/fetch`, `cmd/konbu-model`, `app/konbu-ui`, `tests/test_ui.py`, worker ASan/TSan, `panel`, and `tests/coverage_negative.py` (21/21 ok) |
| `mise run coverage` | PASS (exit 0, 495.26s) | `.raven/s11a-logs/coverage.log` | `passed=true`; `core_entries=100%`, `core_mapped=100%`, `mapped_passed=100%`, `obligations_covered=100%`, `procs_with_killed_mutant=100%`, `mutants_killed=99.41%`, `model_actions_reached=100%`, `quint_branches_reached=98.68%`; `core_lines=2072/28284` (7.3%); report at `.raven/coverage/report.json` |

## Unverified

- **Interactive on-screen window display and real HTTPS download from Hugging Face in `konbu-ui`**: automated tests run in gekko's unattended mode without showing a window (`!visible && !key && !main`) and download synthetic weights over local `file://` URLs into a temporary `KONBU_HOME`; interactive window appearance, live trackpad/keyboard feel, and real HTTPS Hugging Face downloads through the UI await manual owner verification and S11 bundle integration.
- **Check page, spawning `konbu-ui` from the input method (`posix_spawn` + `NOTE_EXIT` / `WNOHANG`), and bundling `konbu-ui` into `bin/Konbu.app`**: intentionally deferred to `S11-settings-and-check-window` per `impl-plans/slices.json`.
- **Thread/Address sanitizer run on `app/konbu-ui`**: `app/konbu-ui` tests ran with Odin's tracking allocator and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (both `-o:none` and `-o:speed`); full sanitizer hardening is scheduled in `S13`.

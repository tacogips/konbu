# Progress: S10-range-correction — Misconversion check of selected text

Date: 2026-12-29  
Slice: `S10-range-correction` ([slices.json](../slices.json))

## What Was Built

Builds directly on the approved foundations from `S10a-fix-core` (`core/fix`, `specs/fix_spec.qnt`, `replay/fix`), `S10b-correct-core` (`correct/`, `cmd/konbu-cli check`, `eval:check`), `L5-correction-bugs` (exact tokenizer budget, incomplete status reporting, linear UTF-16 offset work), and `S08-context` (`worker`, `imk/model_host.odin`).

### 1. Range-correction host flow in `imk`
- Added [imk/fix_host.odin](../../imk/fix_host.odin) integrating verified `core/fix`, `correct.Checker`, `worker.Worker` (`.Check` jobs), `panel.Panel`, and `imk/access.odin` (`document_selection`, `read_range_exact`, `verify_exact`, `replace_exact`, `shift_utf16_range` over Lean-verified `core/text.shift_range`):
  - **Entry triggers**: Menu item `"Check Selection"` (`Menu_Tag.Check_Selection = 9` in [imk/controller_darwin.odin](../../imk/controller_darwin.odin)) and shortcut `Control + Shift + R` (`KEYCODE_R` / `CHECK_SHORTCUT_KEY` in [imk/key_darwin.odin](../../imk/key_darwin.odin) and [imk/session_host.odin](../../imk/session_host.odin)).
  - **Async one-batch-at-a-time checking**: `session_start_check` validates document access (enforcing Word/Excel/PowerPoint exclusion before `selectedRange` is ever called), reads the selection under the exact rule (`read_range_exact`), checks model availability (showing `"No model available; check is not possible."` with 0 rows when no model is active), starts `core/fix.begin`, and publishes one `.Check` batch at a time via `worker.publish(.Check, ...)` with 500 ms per-batch and 15 s total deadlines.
  - **Main-thread result handling (`fix_host_on_result`)**: Routed from `model_host_on_result` in [imk/model_host.odin](../../imk/model_host.odin) (guaranteeing `worker.free_result` on every path). Handles `.Scores`, `.Failed`, `.Deadline`, `.Too_Long` (`correct.apply_batch_over_budget`), `.Cancelled`, stale/mismatched sessions/batches, 15 s total budget exhaustion, 3-failure model `Off`, and immediate stop on model reload (`fix_host_on_model_change` in `session_table_reload_model`), showing progress (`"Checking n of m parts..."`) while running and incomplete `"n of m parts checked"` status on early stop or failed/late batches.
  - **Findings panel & offers (a), (b), (c) + revert**: Displays each finding as `original → alternative  (…context…)` with 3-level gain (`High`/`Med`/`Low`), alternative index (`k/n`), and `Applied`/`Skipped` status. Handles `Up`/`Down`/`Page_Up`/`Page_Down` (`core/fix.move`), `Left`/`Right` (cycle alternatives), `Return` or panel click (`core/fix.apply_one` — offers (a) and (c)), `a` (`core/fix.apply_all_eligible` — offer (b), eligible only), `z` (`core/fix.revert`), and `Escape` (`core/fix.end`).
  - **Guarded replacements & shifting**: Every write verifies read-back first (`verify_exact` -> `core/fix.verified`), runs `replace_exact` (checking target, left/right neighbors, EOF, disjoint selection, and post-selection for ignored `replacementRange`), shifts all other finding ranges via `shift_utf16_range` (`core/text.shift_range`), and reports `core/fix.replaced`. Any failure stops the run without attempting repair and names the failing finding in the panel status.
  - **End conditions & privacy**: Any other typed key, focus loss (`deactivateServer:`), external selection change (`document_selection != expected_sel`), mode switch, `commitComposition:`, session close, or secure input ends the flow cleanly via `fix_end_session`, invalidates any in-flight check ticket, hides the panel, and frees all transient buffers.

### 2. Panel status accessor & package boundaries
- Added `panel.current_status(p: ^Panel) -> string` in [panel/panel_darwin.odin](../../panel/panel_darwin.odin) and added `test_s10_findings_progress_and_status_panel` in [panel/panel_test.odin](../../panel/panel_test.odin).
- Updated [scripts/packages.json](../../scripts/packages.json) so `imk` requires `core/fix` and `correct` (forbidding tests under `correct`) and `app/konbu` requires `correct` (still forbidding `model/zenz*` and `model/rwkv*` in `imk` and `correct`).

### 3. Tests and controller self-test
- Added [imk/fix_host_darwin_test.odin](../../imk/fix_host_darwin_test.odin) (10 integration & regression tests running in debug, ASan, and release modes with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`):
  - `test_s10_menu_and_shortcut_apply_choose_all_and_revert` (menu command, `Control+Shift+R` shortcut, `Right`/`Left` alternative selection, `Return` apply one, `a` apply all eligible leaving non-eligible untouched, `z` revert all, panel click apply, `Escape`)
  - `test_s10_2000_chars_batches_progress_and_p99_under_16ms` (2,000-char selection, >= 100 batches strictly 1 in flight at a time, progress text shown, top-32 cap, main-thread step p99 <= 16 ms, apply all + revert)
  - `test_s10_failed_late_budget_model_change_and_typed_key` (failed batch, late/deadline batch, 15 s budget cut, model reload cut, key typed during check ending check and composing `'あ'`)
  - `test_s10_focus_change_new_selection_no_model_and_secure_input` (no-model notice, focus loss, external selection change with 0 writes, secure input)
  - `test_s10_untrusted_clients_and_non_bmp_emoji` (`no_document_access`, Office bundle exclusions with 0 `selectedRange` calls, shorter range / unwritten `actualRange`, `ignore_replacement_range` stopping on finding 1, external mutation between findings & before revert, emoji + non-BMP CJK Ext B with length-changing replacement `"橋" -> "橋梁"` and exact revert)
  - `test_s10_h1_close_during_replace_exact_asan` (H1: ASan regression using `runtime.heap_allocator()` triggering reentrant `controller_will_close` inside `string_from_range` guard pre-read and `insert_text` during `replace_exact`, asserting 0 post-close client calls and 0 UAF/leaks)
  - `test_s10_m1_reentrant_deactivate_stops_apply_and_start` (M1: reentrant `controller_deactivate` during finding 1 of `apply_all_eligible` stops before finding 2 with `insert_text_calls == 1` and `phase == .Idle`, and during `read_range_exact` aborts starting the check)
  - `test_s10_m2_worker_adapter_fits_and_too_long` (M2: >150-rune single sentence accepted by `adapter.fits` is checked rather than pre-dropped by rune heuristic, and 3 `.Too_Long` sentences count `parts_skipped_tokens == 3` while leaving worker/menu model state `Ready`)
  - `test_s10_m3_unhandled_keydown_ends_checking_and_showing` (M3: raw `Tab` and `ForwardDelete` `keyDown` events end `.Checking` and `.Showing`, close the panel, return `false`, and ignore late batches)
  - `test_s10_l1_high_origin_shift_and_l2_applied_surface_display` (L1: selection-relative UTF-16 range shifting succeeds above `2 * text.MAX_TEXT_BYTES`; L2: cycling Right on an eligible finding then pressing `'a'` displays the actually applied alt 0 surface next to `"Applied"`)
- Added `check_range_correction` to [app/konbu/selftest.odin](../../app/konbu/selftest.odin) running inside `konbu --self-test` (`mise run bundle:check`) on the real Mozc dictionary (no-model notice, menu command apply one / choose alternative / apply all eligible / revert all, shortcut on emoji/non-BMP, and 2,000-character multi-batch check asserting `max_in_flight == 1` and main-thread step p99 <= 16 ms).

### 4. Independent Review Fixes (H1, M1, M2, M3, L1, L2)
- **H1** ([imk/session_host.odin](../../imk/session_host.odin), [imk/fix_host.odin](../../imk/fix_host.odin), [imk/access.odin](../../imk/access.odin)): Split `fix_stop_active` from `fix_clear_buffers` so `session_table_remove` ends `core/fix`, invalidates `active_ticket`, and hides the panel immediately while deferring `fx` buffer deallocation to `destroy_session_entry` whenever `entry.in_flight > 0`; cloned `expected_text` and `new_text` locally in `run_fix_apply_steps` before any client call; added `client_aborted(c)` checks before and after every client call in `verify_exact`, `replace_exact`, `capture_right_guard`, and `verify_right_guard`.
- **M1** ([imk/fix_host.odin](../../imk/fix_host.odin)): Added `fix_callback_aborted(st, entry)` and `fix_guarded_client(...)` checking `entry.closed || !entry.active || entry.deferred_deactivate || entry.deferred_commit || entry.deferred_secure_check || entry.deferred_mode_pending || is_secure_input()` across `run_fix_apply_steps`, `start_check_inside_callback`, `fix_open_notice`, `fix_handle_key`, and `fix_panel_on_click`.
- **M2** ([correct/correct.odin](../../correct/correct.odin), [imk/fix_host.odin](../../imk/fix_host.odin)): Added `defer_token_limit_to_worker` option to `correct.checker_init` (enabled by `imk/fix_host.odin`) so exact `adapter.fits` on the worker thread decides sentence token budgets without a main-thread rune-count pre-filter.
- **M3** ([imk/key_darwin.odin](../../imk/key_darwin.odin), [imk/controller_darwin.odin](../../imk/controller_darwin.odin)): Added `is_nsevent_key_down` and ended open range-correction sessions in `imp_handle_event` when `!key_ok` on an `NSEVENT_TYPE_KEY_DOWN` event before passing the event through (`false`).
- **L1** ([imk/fix_host.odin](../../imk/fix_host.odin)): Added `compute_shifted_fix_ranges` to shift all finding ranges via `shift_utf16_range` in selection-relative UTF-16 coordinates (`cur_range.location - fx.sel_origin_u16`) and pre-validate all shifts before calling `replace_exact`, reporting `"range shift failed"` without mutating the document if a shift fails.
- **L2** ([imk/fix_host.odin](../../imk/fix_host.odin)): Updated `fix_sync_findings_panel` to render `item.applied_surface` when `fix_has_bit(fx.sm.applied, i)` is true and updated `item.alt_choice = chosen_alt` upon apply.

### 5. Main-Thread Step Latency Fix (`bundle:check` retry)
- **Root cause**: `verify.log` failed `mise run bundle:check` with `S10 2000-char main-thread step p99=24.30 ms > 16 ms` (load 44.64; reproduced 12/15 times at 16.68–82.20 ms under load 38–44). `fix_update_progress_panel` called `fix_present_panel` (`panel.refresh` -> synchronous Metal `scene_paint.capture` + `overlay.present`) on every single completed sentence (69 synchronous GPU round-trips in ~100 ms), stalling the main thread under GPU/CPU contention.
- **Fix** ([imk/fix_host.odin](../../imk/fix_host.odin)): Added `FIX_PROGRESS_PRESENT_INTERVAL :: 100 * time.Millisecond` and `Fix_State.last_progress_present` so intermediate `.Checking` progress status updates `fx.status_msg` and `panel.set_rows` immediately on every part while throttling intermediate Metal GPU repaints to ~10 Hz (initial show and final findings presentation always draw immediately). Also checked `fix_callback_aborted` before falling through on `!fix_selection_unchanged` in `fix_handle_key`.
- **Result**: 15/15 consecutive runs of `bin/Konbu.app/Contents/MacOS/konbu --self-test` passed (`0/15` failures) at load average 39.30–34.18, and `mise run bundle:check` completed in 0.97–1.56 s even at load 53.

### 6. Merge with `main` (`S11-settings-and-check-window`)
- Resolved merge conflicts in [imk/session_host.odin](../../imk/session_host.odin) and [imk/controller_darwin.odin](../../imk/controller_darwin.odin) so both sides keep their full meaning:
  - Kept `Menu_Tag.Open_Check = 9` from `main` and assigned `Menu_Tag.Check_Selection = 10` in [imk/session_host.odin](../../imk/session_host.odin).
  - Kept both `"Check Selection"` (`Menu_Tag.Check_Selection`) and `"Check Text..."` (`Menu_Tag.Open_Check`) menu items in `imp_menu` ([imk/controller_darwin.odin](../../imk/controller_darwin.odin)), alongside `"Settings..."` (`Menu_Tag.Open_Settings`), with `imp_menu_action` dispatching all three tags.

## Commands Run and Results

| Command | Result | Key Evidence |
|---|---|---|
| `timeout -k 5 900 mise run verify:packages` | PASS (exit 0) | 118 production files checked; zero forbidden imports |
| `timeout -k 5 900 mise run verify:safety` | PASS (exit 0) | `odin safety: 163 files, 0 findings`, 6/6 checker tests, 7/7 safety examples |
| `timeout -k 5 600 mise run test` | PASS (exit 0) | All offline suites: `imk` 63/63 (debug + ASan + release, 0 leaks, 0 ASan errors, including S10 + S11 launcher tests), `panel` 7/7, `worker` 13/13 (plain + ASan + TSan), `konbu-ui` 17/17 + `test_ui.py` (`draws=3 gpu_completed=3 models=2`), `core/fix`, `correct`, `tests/test_packages.py` 6/6, `tests/coverage_negative.py` 30/30 |
| `timeout -k 5 900 mise run bundle` | PASS (exit 0) | Built and ad-hoc signed `bin/Konbu.app` (`konbu`, `konbu-ui`, `konbu-model`) |
| `timeout -k 5 900 mise run bundle:check` | PASS (exit 0) | Plist, notices, signature, system-only linkage, `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=27/27 panel=3/3 path_ok_failures=0`, `konbu-ui smoke ok draws=3 gpu_completed=3 models=2` |
| `timeout -k 5 900 mise run verify:gekko` | PASS (exit 0) | `overlay` 5/5, `native_menu` 3/3, `popup` 22/22, `consumer` ok, `Place.lean` audit ok |
| `timeout -k 5 900 mise run eval:check` | PASS (exit 0) | Includes `dict:build` & `model:fetch`; `correct.tsv` 0.703/1k all / 1.397/1k test (`<= 2/1k`), `auto = 0`; `planted.tsv` 69.40% all / 67.14% test (`>= 40%`); `doc_2000` 666.69 ms (`58/58` parts, `62/62` batches); `no_model`, `over_token_limit`, `emoji_non_bmp`, `completeness` all true (load 19.06/31.11/35.90) |
| `./bin/raven builds run -- konbu-cli check` | PASS (exit 0) | Real dict + `zenz-v3.5-xsmall`: 3 findings (`厚い -> 暑い`, `防止 -> 帽子`, `講演 -> 公園`) |
| `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-quint --fragment=advanced core/fix specs/extracted/fix.qnt` | PASS (exit 0) | `ok specs/extracted/fix.qnt is the extraction of core/fix` (unchanged `core/fix`) |
| `python3 -B quint-odin/codegen.py check replay/fix/raven.model.json` | PASS (exit 0) | `codegen: 2 files up to date` |
| `./bin/raven-quint check specs/fix_spec.qnt` | PASS (exit 0) | Typecheck clean |
| `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced core/text proofs/extracted/Text.lean` | PASS (exit 0) | `ok proofs/extracted/Text.lean is the Lean extraction of core/text` (unchanged `core/text`) |
| `RAVEN_LEAN_SRC=. RAVEN_LEAN_OLEAN=.raven/s10_check/olean ./bin/raven-lean olean proofs/TextProofs.lean` | PASS (exit 0) | `definition audit ok: ./proofs/TextProofs.lean (219 declarations, only propext/Classical.choice/Quot.sound)` |

## Unverified

- Full `mise run coverage` was not run in this step per `.raven/workflow/current.json` (no `core/` packages were modified; the workflow runs `mise run coverage` right after this step).
- Real macOS `IMKServer` registration and live behavior inside third-party macOS applications remain unverified until the owner installs `bin/Konbu.app` per `docs/install.md` and runs `docs/manual-check.md`.

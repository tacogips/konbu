# Progress: S06-panel

Slice: `S06-panel` — gekko overlay, candidate panel and menu  
Date: 2026-12-28  
Design reference: `design-docs/design.md` §3, §7.3, §11.1, §12, §14, §17  
Prerequisite slices already integrated: `S05-input-method`, `S06a-gekko-parts`, `S06b-panel-drawing`.

## What Was Built

### 1. Candidate panel & menu integration in `imk`
- **`imk/session_host.odin`**:
  - Added one shared process-wide `panel.Panel` (`cand_panel`) owned by `Session_Table`, lazily initialized on the first `.Choose` open so live conversion incurs zero panel/Metal allocation or drawing cost (`design 11.1`).
  - Wired panel synchronization into the fixed effect order (`insert -> marked text -> panel -> request`) in `apply_step_to_client`:
    - Opens/reloads the candidate panel when entering `.Choose` or when `engine.Session.seg_cands_gen` changes (segment focus switch via `Left`/`Right` or resize via `Shift+Left`/`Shift+Right`), populating rows with candidate surface and Japanese kind annotations (`ひらがな`, `カタカナ`, `半角カナ`, `全角英数`, `半角英数`, `漢数字`, `記号`, `単漢字`).
    - Queries the client's caret rectangle (`firstRectForCharacterRange:` at the focused segment's UTF-16 offset computed exclusively via `core/text` without calling `selectedRange`) and window level (`windowLevel + 1`, with fallback `101`), then presents via `panel.show_cocoa` (keeping the native `NSPanel` hidden when `panel_unattended = true`).
    - Keeps `popup.List` in lockstep on `Space`, `Down`, `Up`, `Page_Down`, and `Page_Up` so paging and visible digit `1..9` mapping (`panel.digit_row`) stay exact across pages and scroll positions, including after drawing failures.
    - Routes panel row clicks (`panel.Callbacks.on_click`) through `lookup_session_client` (never storing client pointers) to `engine.session_choose`, updating marked text and hiding the panel.
    - Hides the panel cleanly on `hidePalettes`, `Escape`, candidate confirmation, `commitComposition:`, deactivation, mode switch, secure input, and session removal; destroys the panel in `session_table_destroy`.
    - Records drawing/placement failures (`panel_draw_failures`, `last_panel_err`) without aborting `.Choose` so keyboard selection (arrows, Page Up/Down, digits, Return, Escape) and marked-text preview stay usable.
  - Added `Model_Menu_State`, `session_table_set_model_status`, `format_model_status_label` (no `core:fmt` import, upholding `imk` no-logging rules), expanded `Menu_Tag` (`Mode_Japanese`, `Mode_Roman`, `Model_Status`, `Dict_Status`, `Toggle_Live`, `Commit_Composition`, `Open_Settings`), and optional `on_open_settings` hook.
- **`imk/controller_darwin.odin`**:
  - Replaced raw `NSMenu` construction in `imp_menu` with `gekko:native_menu.build` + `native_menu.autorelease`, displaying dictionary error status (when `dict_error`), input mode (`Japanese` / `Roman` with checkmarks), model state (`Model: ...`), and commands (`Live Conversion`, `Commit Composition`, `Settings...`).
  - Extended `imp_menu_action` to guard `isEnabled` and dispatch `.Toggle_Live`, `.Mode_Japanese`, `.Mode_Roman`, `.Commit_Composition`, and `.Open_Settings` for both direct `NSMenuItem` (`performActionForItemAtIndex:`) and IMK's `NSDictionary` keyed by `kIMKCommandMenuItemName`.
  - Updated `imp_hide_palettes` to hide the session's candidate panel before calling `[super hidePalettes]`.
  - Added `panel_unattended` parameter to `runtime_init`, `runtime_panel()`, and `controller_click_panel()` (routing through `panel.click_at`).

### 2. Panel, Engine, and `vendor/gekko` refinements
- **`panel/layout.odin` & `panel/panel_darwin.odin`**:
  - Exported `Rect` and `Screen` type aliases (`overlay.Rect`, `overlay.Screen`) so `imk` depends on `panel` without directly importing `gekko:overlay`.
  - Added `show_cocoa` (converting Cocoa caret rect via `overlay.from_cocoa` with `NSScreen.screens[0]` height), `click_at` (shared by `overlay_pointer_down` and controller tests), `last_level`, and `last_draw_error`, with tests in `panel/panel_test.odin`.
- **`engine/session.odin` & `engine/session_keys.odin`**:
  - Added monotonic `seg_cands_gen` counter incremented in `open_seg_candidate_list` so `imk` detects segment/candidate-list reloads deterministically.
  - Restored candidate 0 (the pre-Choose surface) when pressing `Escape` in `.Choose` after previewing another candidate; added regression test `test_choose_escape_restores_preview_and_tracks_gen` in `engine/session_test.odin`.
- **`vendor/gekko/overlay/overlay_test.odin`**:
  - Verified all three low findings of `design-docs/reviews/S06a-gekko-parts.md` are fixed:
    - **L1**: `rect_valid(f)` check in the first containment loop of `vendor/gekko/overlay/coords.odin`.
    - **L2**: Augmented the `present` fault-injection test in `vendor/gekko/overlay/overlay_test.odin` to also read back `CGDataProviderCopyData` on `first_img` and assert every byte matches `px` unchanged after a failed padded-stride second `present`.
    - **L3**: `darwin_imports.py` runs on `vendor/gekko/popup --portable .`, `vendor/gekko/overlay`, and `vendor/gekko/native_menu` in `mise.toml` `[tasks."verify:gekko"]`.

### 3. Tests, Self-Test, Package Rules, and Docs
- **`imk/controller_darwin_test.odin`**:
  - Updated `test_controller_selectors_and_menu` and `test_controller_dict_error_kana_fallback` for the full `gekko:native_menu` menu (mode items, model state, dict error status, commands, both `performActionForItemAtIndex:` and `NSDictionary` dispatch).
  - Added `test_controller_candidate_panel_controls_and_draw_failure` covering live-mode zero-panel-init, classic two-Space open at `windowLevel + 1`, hidden unattended overlay, `Up`/`Down`/`Left`/`Right`, `Shift+Left`/`Shift+Right`, `Escape` preview restore, `hidePalettes`, `Page_Down`/`Page_Up`, paged digit selection, paged row click, and drawing-failure fallback.
- **`app/konbu/selftest.odin`**:
  - Added `ensure_self_test_app()` (`NSApplicationActivationPolicyProhibited`, no `IMKServer`, no Dock icon) and `check_panel_and_menu()` exercising Space, Up/Down/Left/Right, Shift+Left/Shift+Right, Page Up/Down, digits (page 1 & page 2), Return, Escape, row click, menu inspection & item dispatch, and drawing-failure fallback against `.raven/konbu.dict` and `Fake_Client`.
- **`mise.toml` & `scripts/packages.json`**:
  - Resolved the `mise.toml` merge conflict with `main` by keeping `verify:packages` delegated to `python -B scripts/verify_packages.py` and carrying `S06-panel`'s package boundary updates into `scripts/packages.json` for `imk` (`extra_collections: {"gekko": "vendor/gekko"}`, `require: ["core/text", "engine", "panel", "vendor/gekko/native_menu"]`, `forbid_tests_under: ["core", "engine", "panel", "imk"]`) and `app/konbu` (`extra_collections: {"gekko": "vendor/gekko"}`, `require: ["dictfile", "engine", "panel", "imk"]`, `forbid_tests_under: ["core", "dictfile", "engine", "panel", "imk", "app/konbu"]`).
- **`docs/manual-check.md`**:
  - Added manual owner checklist entries (marked `UNVERIFIED`) for the floating candidate panel and full input method menu.
- **`design-docs/measurements.md`**:
  - First and repeated drawing times at scales 1× and 2× were recorded in `design-docs/measurements.md` (Candidate Panel Drawing Latency section).

### 4. Review fixes (`design-docs/reviews/S06-panel.md`)
- **M1 (Hover focus/preview synchronization)**:
  - Added `engine.session_focus_candidate` (`engine/session_keys.odin`) to update `focused_cand` and preview marked text while staying in `.Choose`.
  - Added `panel.hover_at` (`panel/panel_darwin.odin`, shared by `overlay_pointer_move`) and `imk.controller_hover_panel` (`imk/controller_darwin.odin`).
  - Updated `panel_on_hover` (`imk/session_host.odin`) to resolve the transient client (sharing `resolve_session_client` with `panel_on_click`), call `engine.session_focus_candidate`, and apply the preview + panel refresh via `apply_step_to_client`.
  - Added regression tests in `engine/session_test.odin` (`test_session_focus_candidate_syncs_preview_return_arrows_and_escape`), `panel/panel_test.odin` (`hover_at`), and `imk/controller_darwin_test.odin` (`test_controller_panel_hover_and_stale_overlay_guards`) covering hover -> preview -> Down/Up -> Escape restore and hover -> Return confirm/commit.
- **L1 (Stale overlay hiding & reload/generation guards)**:
  - Added `panel.hide_overlay(p, clear_placement)` and `panel.is_overlay_presented(p)` (`panel/panel_darwin.odin`) and called `hide_overlay` on every `show*`, `refresh`, and `present_frame` failure (`clear_placement = true` on `.Empty`/`.Placement_Failed`) so stale native overlay pixels are never left visible or clickable while `panel.is_open` and keyboard cursor/paging/digits remain usable.
  - Updated `sync_panel_for_session` (`imk/session_host.odin`) to call `session_hide_panel` on `set_rows`/allocation failure and `panel.hide_overlay` on `!has_rect`/show/refresh failure, required `st.panel_cands_gen == entry.sess.seg_cands_gen` for digit routing in `session_handle_key` and click/hover callbacks, and added `throw_on_first_rect` to `Fake_Client_Config` (`imk/fake_client.odin`).
  - Added regression tests in `panel/panel_test.odin` and `imk/controller_darwin_test.odin` covering `!has_rect` on segment switch, follow-up `Down` keeping the overlay hidden, stale `panel_cands_gen` digit/click guards, and reload `set_rows` OOM calling `session_hide_panel`.
- **L2 (Strict safety allocator checks in `selftest.odin`)**:
  - Captured and checked the allocator error return on all 6 `strings.clone` calls in `check_panel_and_menu` (`app/konbu/selftest.odin`).

## Verification Commands and Results

Complete verification output logged at `.raven/workflow/s06-checks.log`:

| Command | Exit | Result |
|---|---:|---|
| `mise run verify:gekko` | `0` | `darwin_imports.py` (popup portable 5 files, overlay 2 files, native_menu 2 files), `deps.py`, safety 8 files / 0 findings, konbu-name guard, strict `odin check`, `Place.lean` audit (127 decls) + 1,440 oracle rows, `overlay` 5/5 (92.4 ms, 0 leaks), `native_menu` 3/3 (113.9 ms, 0 leaks), `popup` 22/22 (1.07 s, 0 leaks), `popup/consumer` `ok=1 depth=0 focus=7`. |
| `mise run bundle` | `0` | Built and ad-hoc signed `bin/Konbu.app` (`clang -O2` `imk/client_call.m`, `odin build app/konbu -o:speed`). |
| `mise run bundle:check` | `0` | `Info.plist` OK, notices byte-identical, ad-hoc codesign valid, system-only linked libraries verified, `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=21/21 panel=3/3 path_ok_failures=0`. |
| `mise run test` | `0` | `verify:packages` (96 files via `scripts/verify_packages.py` & `scripts/packages.json`), `verify:safety`, `tests/test_packages.py` (6/6), all unit test suites via `scripts/run_tests.py` including `engine`, `panel`, `tests/test_imk_client.py` (21/21 debug + 21/21 release + static no-log & single-`selectedRange` guards), `worker` (plain + ASan + TSan), `app/konbu-ui`, and `tests/coverage_negative.py` (23/23). |
| `mise run coverage` | `0` | `passed=true`: `core_entries=100%`, `core_mapped=100%` (0 exemptions), `mapped_passed=100%`, `obligations_covered=100%`, `procs_with_killed_mutant=100%`, `mutants_killed=99.41%`, `equivalent_mutants=0%`, `model_actions_reached=100%`, `quint_branches_reached=98.68%`, `core_lines=2072/34438 (6.0%)`. |
| `mise run verify:safety` | `0` | `odin safety: 131 files, 0 findings`, 6/6 checker tests, strict `odin check` on all packages, 7/7 safety example tests (0 leaks). |
| `python -B .agents/odin-safety/check.py --strict imk panel app/konbu` | `0` | `odin safety: 15 files, 0 findings`. |

## What Remains Unverified

- **Live macOS `IMKServer` / on-screen visual display**: Automated tests keep the overlay panel hidden (`unattended = true`, `is_overlay_visible == false`) and never install or register `Konbu.app` in `~/Library/Input Methods`. Real on-screen candidate panel display, physical multi-monitor Spaces and full-screen app behavior, live mouse hover/click/scroll on the visible panel, and live IMK menu presentation remain `UNVERIFIED` until manual owner testing (`docs/manual-check.md`).
- **gekko's own `mise run check` / `verify:popup` / `test:release` inside `vendor/gekko`**: Requires gekko's nested `vendor/raven` submodule and trusted `vendor/gekko/mise.toml`, which this checkout does not initialize (`design-docs/design.md` §17, `design-docs/gekko-changes.md`).

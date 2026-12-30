# Independent Implementation Review: S06-panel

Date: 2026-12-28  
Slice: `S06-panel` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S06-panel.md))  
Reviewed against: [requirements.md](../requirements.md) (R4, R8), [design.md](../design.md) (Sections 3, 7.3, 11.1, 12, 14, 15, 17), [gekko-changes.md](../gekko-changes.md), [measurements.md](../measurements.md), [S06a-gekko-parts review](S06a-gekko-parts.md), [S06b-panel-drawing review](S06b-panel-drawing.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Resolution of Prior Review Findings & Merge Verification

1. **Prior `S06-panel` findings (M1, L1, L2)**: All remain verified fixed in the current tree:
   - **M1 (Hover focus/preview sync)**: `engine.session_focus_candidate` ([engine/session_keys.odin:313-328](../../engine/session_keys.odin#L313-L328)), `panel.hover_at` ([panel/panel_darwin.odin:809-821](../../panel/panel_darwin.odin#L809-L821)), `imk.controller_hover_panel` ([imk/controller_darwin.odin:888-898](../../imk/controller_darwin.odin#L888-L898)), and `panel_on_hover` ([imk/session_host.odin:595-618](../../imk/session_host.odin#L595-L618)) keep `engine.Session.focused_cand`, marked-text preview, `panel.focused`, arrow stepping, Escape restoration, and Return confirmation synchronized.
   - **L1 (Stale overlay & generation guards)**: `panel.hide_overlay` / `panel.is_overlay_presented` ([panel/panel_darwin.odin:879-893](../../panel/panel_darwin.odin#L879-L893)) hide the native overlay on every `present_frame`, `show*`, and `refresh` failure (clearing saved placement on `.Empty` / `.Placement_Failed`), while `sync_panel_for_session` ([imk/session_host.odin:683-768](../../imk/session_host.odin#L683-L768)) and `session_handle_key` ([imk/session_host.odin:885-907](../../imk/session_host.odin#L885-L907)) guard reload OOM, `!has_rect`, and stale `panel_cands_gen` on digits, clicks, and hover.
   - **L2 (Strict allocation checks in `selftest.odin`)**: All `strings.clone` calls in `check_panel_and_menu` ([app/konbu/selftest.odin:633-965](../../app/konbu/selftest.odin#L633-L965)) check allocator errors; `odin-safety/check.py --strict imk panel app/konbu` reports `15 files, 0 findings`.
2. **Merge with `main` (`I3-fast-checks` package boundary & test runner refactor)**: **Clean.**
   - No `.main-version` files or conflict markers exist anywhere in the workspace.
   - [mise.toml:329-332](../../mise.toml#L329-L332) delegates `verify:packages` to `python -B scripts/verify_packages.py` while keeping `[tasks."verify:gekko"]` intact ([mise.toml:334-396](../../mise.toml#L334-L396)).
   - [scripts/packages.json:459-481](../../scripts/packages.json#L459-L481) carries `S06-panel`'s package boundary updates for `imk` (`extra_collections: {"gekko": "vendor/gekko"}`, `require: ["core/text", "engine", "panel", "vendor/gekko/native_menu"]`, `forbid_tests_under: ["core", "engine", "panel", "imk"]`) and `app/konbu` (`extra_collections: {"gekko": "vendor/gekko"}`, `require: ["dictfile", "engine", "panel", "imk"]`, `forbid_tests_under: ["core", "dictfile", "engine", "panel", "imk", "app/konbu"]`) while preserving all 32 legacy matrix assertions (`tests/test_packages.py`: 6/6 OK; `scripts/verify_packages.py`: 96 production files OK).

---

## Acceptance Check

1. **General `overlay`, `native_menu`, and `popup.List` paging packages in `vendor/gekko`, tests, design notes, no konbu names, and `design-docs/gekko-changes.md`**: **Met.**
   - `git -C vendor/gekko status --short -uall` reports 13 modified/untracked files (`overlay/`, `native_menu/`, `popup/`, `window/fake.odin`), all listed in [design-docs/gekko-changes.md](../gekko-changes.md) along with what ran (`verify:gekko`) and what was not run (standalone gekko repo checks and live on-screen display).
   - `verify:gekko` confirms zero occurrences of `konbu` across `vendor/gekko/overlay`, `vendor/gekko/native_menu`, and `vendor/gekko/popup`.

2. **Overlay properties (borderless, non-activating, cannot become key or main, takes level/frame/pixels, hidden-panel tests, object release)**: **Met.**
   - Verified in [vendor/gekko/overlay/overlay_darwin.odin](../../vendor/gekko/overlay/overlay_darwin.odin) and [vendor/gekko/overlay/overlay_test.odin](../../vendor/gekko/overlay/overlay_test.odin) (5/5 inline tests, 0 leaks, `acquired == released` and deallocation witnesses across normal lifecycle and fault-injection seams).

3. **`mise run verify:gekko` runs tests of new/changed packages and existing popup tests**: **Met.**
   - Verified in [mise.toml:334-396](../../mise.toml#L334-L396) and `.raven/workflow/verify.log` (exit 0: `darwin_imports.py` on `popup --portable .`, `overlay`, and `native_menu`; `deps.py`; `--strict` safety 8 files / 0 findings; konbu-name guard; strict `odin check`; `Place.lean` audit [127 decls, standard axioms only] + 1,440 oracle rows; `overlay` 5/5; `native_menu` 3/3; `popup` 22/22; `popup/consumer` `ok=1 depth=0 focus=7`).

4. **Space opens list; arrows, Shift+arrows, digits, Page Up/Down, Return, Escape, and click work through controller self-test with exact inserted text**: **Met.**
   - Verified in [imk/session_host.odin](../../imk/session_host.odin), [imk/controller_darwin.odin](../../imk/controller_darwin.odin), [imk/controller_darwin_test.odin:974-1404](../../imk/controller_darwin_test.odin#L974-L1404), and [app/konbu/selftest.odin:633-965](../../app/konbu/selftest.odin#L633-L965). Live typing never initializes or opens the panel; classic two-Space opens hidden in unattended mode at `windowLevel + 1`; Down/Up, Left/Right, Shift+Left/Shift+Right, Page Down/Page Up, paged digits via `panel.digit_row`, Escape candidate-0 restoration, Return confirm/commit, hover preview/focus sync, and click via `controller_click_panel` -> `panel.click_at` -> `panel_on_click` all produce the exact expected inserted text.

5. **Pixel tests at scale 1 and 2; placement near all four screen edges; Cocoa/top-left conversion with second screen above, below, and left of primary**: **Met.**
   - Verified in [panel/panel_test.odin](../../panel/panel_test.odin) (5/5 inline tests, 0 leaks) and [vendor/gekko/overlay/overlay_test.odin](../../vendor/gekko/overlay/overlay_test.odin).

6. **Menu shows mode, model state, and commands; chosen item reaches controller; drawing failure keeps keyboard selection usable**: **Met.**
   - [imk/controller_darwin.odin:456-591](../../imk/controller_darwin.odin#L456-L591) builds the menu via `gekko:native_menu.build` + `autorelease` with dictionary error status (when `dict_error`), Japanese/Roman mode checkmarks, disabled model status row (`format_model_status_label`, no `core:fmt`), Live Conversion, Commit Composition, and Settings...; `imp_menu_action` checks `isEnabled` and handles both direct `NSMenuItem` (`performActionForItemAtIndex:`) and IMK's `NSDictionary` (`kIMKCommandMenuItemName`).
   - Drawing/placement/allocation failures hide the native overlay cleanly while keeping arrows, Page Up/Down, digits, Return, Escape, and marked-text preview usable ([panel/panel_test.odin](../../panel/panel_test.odin), [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin), [app/konbu/selftest.odin](../../app/konbu/selftest.odin)).

7. **First and repeated drawing times recorded in `design-docs/measurements.md`**: **Met.**
   - Recorded in [design-docs/measurements.md:97-116](../measurements.md#L97-L116) for scales 1× and 2× (`panel.render` and hidden `panel.show_on_screen` / `refresh`) with machine, build flags, workload, and load average.

8. **Three low findings of `design-docs/reviews/S06a-gekko-parts.md` fixed**: **Met.**
   - **L1**: `if !rect_valid(f) { continue }` in the first loop of `screen_for_point` ([vendor/gekko/overlay/coords.odin:85-93](../../vendor/gekko/overlay/coords.odin#L85-L93)).
   - **L2**: `overlay_object_release_and_fault_injection` ([vendor/gekko/overlay/overlay_test.odin:295-344](../../vendor/gekko/overlay/overlay_test.odin#L295-L344)) verifies `st.image`, `layer.contents`, and every byte from `CGDataProviderCopyData` remain unchanged after a failed padded-stride second `present`.
   - **L3**: `[tasks."verify:gekko"]` ([mise.toml:344-346](../../mise.toml#L344-L346)) runs `darwin_imports.py` on `vendor/gekko/popup --portable .`, `vendor/gekko/overlay`, and `vendor/gekko/native_menu`.

---

## Correctness, Safety & Boundary Check

- **UTF-8 / UTF-16 & `selectedRange` rule**: `query_caret_cocoa_rect` ([imk/session_host.odin:639-672](../../imk/session_host.odin#L639-L672)) computes the focused segment's UTF-16 offset exclusively via `utf16_len_of_utf8` (`core/text.unit_count`), guards overflow against `NOT_FOUND - 1`, and never calls `selectedRange` (enforced by static single-`selectedRange`-caller and no-logging checks in `tests/test_imk_client.py`).
- **Coordinate conversion**: `panel.show_cocoa` ([panel/panel_darwin.odin:1017-1039](../../panel/panel_darwin.odin#L1017-L1039)) converts Cocoa caret rectangles through `overlay.from_cocoa` using `overlay.screen_at(0, 0)` (which deterministically selects `NSScreen.screens[0]`, whose top-left origin is `(0, 0)`), then dispatches through `panel.show` -> `overlay.screen_at`.
- **Client lifetime & foreign callbacks**: No client pointers are stored in `Session_Table` or `Session_Entry`. `panel_on_click` and `panel_on_hover` resolve a transient `Client` via `lookup_session_client` (checking `on_main()`, session presence, and `entry.active`). `GekkoOverlayView` clears its state ivar before releasing native objects in `cleanup_state`.
- **Memory & thread safety**: All AppKit/IMK entry points guard `on_main()`. All unit tests run with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and report 0 leaks. `mise run verify:safety` passes (`131 files, 0 findings`), and `odin-safety/check.py --strict` passes on `imk`, `panel`, `app/konbu` (`15 files, 0 findings`) and changed `vendor/gekko` packages (`8 files, 0 findings`).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`2026-12-28 13:30:26`, strictly newer than all source edits including the `12:32:59` merge edits) and `.raven/workflow/verify.log` (`2026-12-28 13:30:40`):

- **Overall (8 `core/*` packages, 59 procedures, 0 exemptions)**:
  - `passed`: `true` (`failures = []`)
  - `core_entries_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`59/59`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`71/71`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.41%` (`169/170` counted, `0` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.00%` (threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`59/59`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`21/21`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.68%` (`150/152`, threshold `>= 95.0%`)
  - `core_lines`: `2072/34438` (`6.02%`)
- **Lean (6 packages, 38/38 procedures mapped, 0 exemptions, all extractions `fresh = true`)**:
  - `core/dict`: `8` procs, `13/13` thms, `8/8` `no_fault`, `21/22` mutants (1 pre-existing survivor in `dict.find_value`)
  - `core/kana`: `5` procs, `7/7` thms, `5/5` `no_fault`, `15/15` mutants
  - `core/lattice`: `9` procs, `11/11` thms, `9/9` `no_fault`, `26/26` mutants
  - `core/rank`: `4` procs, `5/5` thms, `4/4` `no_fault`, `8/8` mutants
  - `core/segs`: `5` procs, `5/5` thms, `5/5` `no_fault`, `15/15` mutants
  - `core/text`: `7` procs, `9/9` thms, `7/7` `no_fault`, `21/21` mutants
  - Total: `50/50` theorems, `38/38` `no_fault` obligations, `106/107` mutants killed (`99.07%`). Additionally, `verify:gekko` audits `vendor/gekko/popup/Place.lean` (127 declarations, standard axioms only) and validates 1,440 placement oracle rows.
- **Quint (2 packages, 21/21 procedures mapped, 0 exemptions, all extractions `fresh = true`)**:
  - `core/compose`: `14` procs, Apalache depth `4` (`apalache_ok = true`), `14/14` actions, `100/102` branches (`98.04%`), `7/7` witnesses, `14/14` fault probes, `42/42` mutants
  - `core/request`: `7` procs, Apalache depth `7` (`apalache_ok = true`), `7/7` actions, `50/50` branches (`100.0%`), `3/3` witnesses, `7/7` fault probes, `21/21` mutants
  - Total: `21/21` actions (`100.0%`), `150/152` branches (`98.68%`), `10/10` witnesses, `21/21` fault probes, `63/63` mutants killed (`100.0%`).
- **Assessment**: No regressions, zero exemptions, and no weakened tests, thresholds ([coverage/thresholds.json](../../coverage/thresholds.json)), map ([coverage/map.json](../../coverage/map.json)), or proofs (`23/23` negative coverage tests pass in `tests/coverage_negative.py`). `S06-panel` changes shell/UI/build packages (`imk`, `panel`, `app/konbu`, `vendor/gekko`, `mise.toml`, `scripts/packages.json`) and small shell-level session bookkeeping (`engine/session_keys.odin`); no unmapped logic was added to `core/`.

---

## Findings

None.

---

## Independent Verification Run

- `python -B .agents/odin-safety/check.py --strict imk panel app/konbu`: exit `0` (`15 files, 0 findings`).
- `python -B scripts/verify_packages.py`: exit `0` (`Darwin imports checked in 96 production files`, all package boundary checks passed).
- `python -B tests/test_packages.py`: exit `0` (`6/6` tests passed in `0.625s`).
- `python -B tests/test_imk_client.py`: exit `0` (`imk` debug `21/21` in `933.211ms`, release `21/21` in `387.188ms`, 0 leaks, static no-logging and single-`selectedRange`-caller guards passed).
- `python -B scripts/odin-build.py test panel $(python -B scripts/odin_flags.py test) -define:ODIN_TEST_INLINE=true`: exit `0` (`5/5` in `349.15ms`, 0 leaks).
- `python -B scripts/bundle.py check --app bin/Konbu.app --typing eval/typing.tsv`: exit `0` (`Info.plist`, notices, ad-hoc codesign, system-only linked libraries via `otool -L`, and `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=21/21 panel=3/3 path_ok_failures=0`).
- Checked for `.main-version` files and conflict markers across the repository: none found.
- Only `design-docs/reviews/S06-panel.md` was modified during this review.

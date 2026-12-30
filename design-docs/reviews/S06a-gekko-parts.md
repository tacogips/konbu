# Independent Implementation Review: S06a-gekko-parts

Date: 2026-12-27  
Slice: `S06a-gekko-parts` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S06a-gekko-parts.md))  
Reviewed against: [requirements.md](../requirements.md) (R4, R8), [design.md](../design.md) (Sections 11.1, 15, 17), [gekko-changes.md](../gekko-changes.md), `vendor/gekko/AGENTS.md`, `vendor/gekko/ODIN-PACKAGES.md`, `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved** — 0 high, 0 medium, 3 low findings.

---

## Acceptance Check

1. **General `overlay`, `native_menu`, and `popup.List` paging packages, design notes, no product names, and `design-docs/gekko-changes.md`**: Met.
   - `vendor/gekko/overlay/` (`gekko_overlay`): implements `init`, `present`, `hide`, `destroy`, `screen_at`, `from_cocoa`, `to_cocoa`, `screen_from_cocoa`, and `screen_for_point` matching design 11.1 signatures, with `design.md` and `overlay_test.odin` (5 tests).
   - `vendor/gekko/native_menu/` (`gekko_native_menu`): implements `Row` (`title`, `tag`, `enabled`, `checked`, `separator`, `key_equivalent`), `build`, `native`, `autorelease`, and `destroy`, with `design.md` and `menu_test.odin` (3 tests).
   - `vendor/gekko/popup/`: adds `Page_Up` and `Page_Down` to `Move`, `list_page` and non-wrapping page stepping/viewport scrolling to `list_move` in `list.odin`, 2 new tests in `list_test.odin` (`list_page_moves`, `list_page_disabled_and_edges`), updates `TEST_COUNT = 22` in `check.py` (matching the 22 `@(test)` procedures across `list_test.odin` [6], `owner_test.odin` [11], and `place_test.odin` [5]), and adds `popup/design.md`.
   - `grep -rni "konbu"` across `vendor/gekko/overlay`, `vendor/gekko/native_menu`, and `vendor/gekko/popup` returned no matches.
   - All 12 added/modified files reported by `git status --short -uall` in `vendor/gekko` are listed in `design-docs/gekko-changes.md`, along with an honest record of what was run (`verify:gekko`) and what was not run (gekko's own `mise run check` / `verify:popup` / `test:release` requiring its nested `vendor/raven`, plus visual multi-monitor/full-screen display verification).

2. **Overlay properties, pixel copy, hidden-panel tests, and object release**: Met.
   - `GekkoOverlayPanel : NSPanel` overrides `canBecomeKeyWindow` and `canBecomeMainWindow` to `false`, overrides `constrainFrameRect:toScreen:` to pass frames through unchanged, and sets `NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel`, `releasedWhenClosed = false`, `hidesOnDeactivate = false`, `opaque = false`, clear background, `hasShadow = false`, `CanJoinAllSpaces | IgnoresCycle | FullScreenAuxiliary`, `ignoresMouseEvents = false`, `acceptsMouseMovedEvents = true`, and `worksWhenModal = true`. All AppKit/Foundation/dlfcn bit values were verified against the macOS SDK headers.
   - `GekkoOverlayView : NSView` is layer-backed, non-opaque, refuses first responder, accepts first mouse, installs an `NSTrackingArea` with `MouseMoved | ActiveAlways | InVisibleRect`, and forwards `mouseDown:`, `mouseMoved:`, and `scrollWheel:` in top-left local points with safe post-`destroy` ivar unbinding.
   - `present` validates `frame` and `image` (including overflow-safe stride and buffer bounds), copies premultiplied BGRA8 (`PremultipliedFirst | ByteOrder32Little`, matching `scene_paint.capture` `.BGRA8_Unorm`) into CoreFoundation-owned `CFData`/`CGImage`, and updates level/frame/layer contents inside a no-animation `CATransaction`.
   - `screen_at` reads `NSScreen.screens[0]` (never `mainScreen`) for `primary_height`. Multi-screen Cocoa round-trip tests cover primary, above, below, left, and above-left displays with negative coordinates.
   - Tests keep the panel hidden (`isVisible == false`), verify copied pixels by mutating the source buffer and reading back `CGDataProviderCopyData`, verify deallocation witnesses and acquired==released counts for all native objects across normal lifecycle and fault-injection seams (plus failing Odin allocator), and verify off-main-thread rejection.

3. **`mise run verify:gekko` and independent checks**: Met.
   - `verify.log` records `mise run verify:gekko` exiting `0` (`5.81s`), running boundary checks (`darwin_imports.py`, `deps.py`), static safety (`check.py --strict`, 8 files, 0 findings), konbu-name guard, strict `odin check` (`-vet -vet-nil-deref -vet-uninitialized -vet-atomic-access`), Lean `Place.lean` axiom audit (127 declarations) + 1,440 oracle rows, `overlay` (5 tests inline), `native_menu` (3 tests inline), `popup` (22 tests), and `popup/consumer` (`CONSUMER ok=1 depth=0 focus=7`), all with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and 0 memory leaks.
   - Independent review checks additionally confirmed:
     - `gekko_native_menu.menu_release_autorelease_and_fault_injection` passes in isolation without prior `ensure_test_app()` (1/1 passed, exit 0).
     - All three packages (`overlay` 5/5, `native_menu` 3/3, `popup` 22/22) pass under `-o:speed` with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (exit 0, 0 leaks).
     - `darwin_imports.py` passes on `vendor/gekko/overlay` and `vendor/gekko/native_menu` (2 production files each).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **Overall**: `core_entries_pct = 100.00%` (14/14), `core_mapped_pct = 100.00%` (14/14, 0 exemptions), `mapped_passed_pct = 100.00%` (16/16), `obligations_covered_pct = 100.00%` (14/14), `procs_with_killed_mutant_pct = 100.00%` (14/14), `mutants_killed_pct = 100.00%` (42/42 counted, 0 equivalent), `model_actions_reached_pct = 100.00%` (7/7), `quint_branches_reached_pct = 100.00%` (50/50), `core_lines = 328/4533` (7.24%).
- **Lean (`core/text`)**: 7/7 procedures mapped (0 exemptions), fresh extraction, 9/9 theorems passed, 7/7 `no_fault` obligations covered, 21/21 mutants killed (0 equivalent, 0 survived).
- **Quint (`core/request`)**: 7/7 procedures mapped (0 exemptions), fresh extraction, Apalache depth 7 (`apalache_ok = true`), 7/7 actions reached, 50/50 branches reached, 7/7 fault probes passed, 3/3 witnesses reached, 21/21 mutants killed (0 equivalent, 0 survived).
- **Assessment**: Intact at 100.00% across all metrics with 0 exemptions and no weakened tests, thresholds (`coverage/thresholds.json`), or proofs. `S06a-gekko-parts` adds no procedures under konbu's `core/`; its changes are general-purpose AppKit/UI packages inside `vendor/gekko/`. Within `vendor/gekko/popup`, the existing `Place.lean` proof (127 declarations, standard axioms only) and 1,440 oracle rows remain green under `mise run verify:gekko`.

---

## Findings

### Low Severity

#### L1 (Low) — `screen_for_point` containment loop does not check `rect_valid(f)`
- **File and lines**: `vendor/gekko/overlay/coords.odin:85-90`
- **Evidence**: The fallback nearest-screen loop (`coords.odin:93-97`) skips invalid rectangles with `if !rect_valid(f) { continue }`, whereas the first containment loop (`coords.odin:85-90`) tests `x >= f.x && x < f.x + f.w && y >= f.y && y < f.y + f.h` without checking `rect_valid(f)`. A caller supplying a malformed `Screen` with `f.w = +Inf` or `f.h = +Inf` could match in the first loop instead of being skipped. Not reachable via `NSScreen` in `screen_at`.
- **Required change**: Guard the first loop with `if !rect_valid(f) { continue }` so both passes enforce the same rectangle validity rule.

#### L2 (Low) — `present` fault-injection test does not verify preservation of a previously presented image
- **File and lines**: `vendor/gekko/overlay/overlay_test.odin:281-303`
- **Evidence**: `vendor/gekko/overlay/design.md:31` states that any failure during `present` leaves the previously presented image intact. While code inspection of `present` (`vendor/gekko/overlay/overlay_darwin.odin:809-852`) confirms `st.image`, `layer.contents`, `frame`, and `level` are untouched on failure, `overlay_object_release_and_fault_injection` only injects faults on an initial `present` when `st.image == nil` (and with tight stride only).
- **Required change**: Perform a valid `present` first, then inject faults on a second `present` (including a padded-stride image) and assert `st.image` and `layer.contents` still reference the first image with unchanged bytes.

#### L3 (Low) — `verify:gekko` does not run `darwin_imports.py` on `overlay` and `native_menu`
- **File and lines**: `mise.toml:230`
- **Evidence**: `verify:gekko` invokes `darwin_imports.py` on `vendor/gekko/popup --portable .`, but does not invoke it on `vendor/gekko/overlay` or `vendor/gekko/native_menu`. Both pass today (`Darwin imports checked in 2 production files` each), and checking them in `verify:gekko` would catch any accidental untagged Apple framework import added to `coords.odin` or `types.odin`.
- **Required change**: Add `darwin_imports.py vendor/gekko/overlay` and `darwin_imports.py vendor/gekko/native_menu` to `[tasks."verify:gekko"]` in `mise.toml`.

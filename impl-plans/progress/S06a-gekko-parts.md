# S06a-gekko-parts Progress

Date: 2026-12-27

## Built

1. **`vendor/gekko/overlay/` (`gekko_overlay`, new general-purpose package)**
   - [vendor/gekko/overlay/coords.odin](../../vendor/gekko/overlay/coords.odin): portable `Rect`, `Screen`, `Image`, `Hooks`, `Error`, `Overlay` handle, self-inverse `from_cocoa` / `to_cocoa` (`y = primary_height - (rect.y + rect.h)`), `screen_from_cocoa`, `screen_for_point` (containment with nearest-screen fallback), and frame/image validation (including stride and integer-overflow bounds).
   - [vendor/gekko/overlay/overlay_darwin.odin](../../vendor/gekko/overlay/overlay_darwin.odin): main-thread-only AppKit / CoreGraphics / QuartzCore implementation (`init`, `present`, `hide`, `destroy`, `screen_at`) working with or without a running `[NSApp run]` loop. Registers `GekkoOverlayPanel : NSPanel` (borderless + non-activating, `canBecomeKeyWindow = false`, `canBecomeMainWindow = false`, `constrainFrameRect:toScreen:` pass-through, `CanJoinAllSpaces | IgnoresCycle | FullScreenAuxiliary`, `hidesOnDeactivate = false`, clear non-opaque backing) and `GekkoOverlayView : NSView` (layer-backed, non-opaque, `acceptsFirstResponder = false`, `acceptsFirstMouse: = true`, `NSTrackingArea`, pointer down/move/scroll hooks in top-left local coordinates). `present` copies premultiplied BGRA8 pixels into CoreFoundation-owned `CFData`/`CGImage` (`PremultipliedFirst | ByteOrder32Little`), applies frame/level/layer contents inside a no-animation `CATransaction`, and releases previous `CGImage`. `screen_at` uses `NSScreen.screens[0]` (never `mainScreen`) for `primary_height`.
   - [vendor/gekko/overlay/overlay_test.odin](../../vendor/gekko/overlay/overlay_test.odin): 5 tests covering multi-screen Cocoa round-trips (primary, above, below, left, above-left with negative coordinates), hidden-panel properties (`isVisible == false`, styleMask, key/main refusal, collectionBehavior, level, frame including top-edge `y = 0`, copied pixel readback after mutating caller buffer), deallocation witnesses for every native object (`NSPanel`, `NSView`, `NSTrackingArea`, `CGImage`), fault injection across all `init`/`present` seams and failing Odin allocator, synthetic `mouseDown:`/`mouseMoved:`/`scrollWheel:` hook delivery and post-destroy unbinding, input validation, live `screen_at`, and off-main-thread rejection.
   - [vendor/gekko/overlay/design.md](../../vendor/gekko/overlay/design.md): general design notes (no konbu names).

2. **`vendor/gekko/native_menu/` (`gekko_native_menu`, new general-purpose package)**
   - [vendor/gekko/native_menu/types.odin](../../vendor/gekko/native_menu/types.odin): portable `Row` (`title`, `tag`, `enabled`, `checked`, `separator`, `key_equivalent`), `Error`, `Menu`, `native`, and selector NUL check.
   - [vendor/gekko/native_menu/menu_darwin.odin](../../vendor/gekko/native_menu/menu_darwin.odin): main-thread-only AppKit `NSMenu` builder (`build`, `destroy`, `autorelease`) with `autoenablesItems = false`, caller-supplied `target` (nullable for responder chain) and `selector`, explicit `+1` ownership, target/action disconnect on teardown, and witness/fault-injection seams.
   - [vendor/gekko/native_menu/menu_test.odin](../../vendor/gekko/native_menu/menu_test.odin): 3 tests covering row attributes (disabled, checked, tags, key equivalents, UTF-8, separators, nil target, empty menu), action dispatch via `performActionForItemAtIndex:` (ignoring disabled row, firing enabled row with exact sender and tag), `destroy` and `autorelease` deallocation witnesses, fault injection across build seams, selector validation, and off-main-thread rejection.
   - [vendor/gekko/native_menu/design.md](../../vendor/gekko/native_menu/design.md): general design notes (no konbu names).

3. **`vendor/gekko/popup/` (`Page_Up` and `Page_Down` moves in `popup.List`)**
   - [vendor/gekko/popup/list.odin](../../vendor/gekko/popup/list.odin): extended `Move` with `Page_Up` and `Page_Down`, added `list_page` helper and page-step + viewport scroll logic in `list_move` (clamped at ends regardless of `wrap`, skipping disabled rows).
   - [vendor/gekko/popup/list_test.odin](../../vendor/gekko/popup/list_test.odin): added `list_page_moves` and `list_page_disabled_and_edges`.
   - [vendor/gekko/popup/check.py](../../vendor/gekko/popup/check.py): updated `TEST_COUNT` from `20` to `22`.
   - [vendor/gekko/popup/design.md](../../vendor/gekko/popup/design.md): design notes for `Page_Up` / `Page_Down` semantics.

4. **Verification task and change log**
   - [mise.toml](../../mise.toml): added `[tasks."verify:gekko"]` running package boundary/portability checks, static safety checks, product-name guard, strict `odin check`, `Place.lean` axiom audit + oracle row generation, `odin test` for `overlay`, `native_menu`, and `popup` (all 22 tests), and `popup/consumer`.
   - [design-docs/gekko-changes.md](../../design-docs/gekko-changes.md): complete inventory of all changed/added files in `vendor/gekko` and what was and was not run.

## Commands Run and Results

| Command | Result | Log | Details |
|---|---|---|---|
| `mise run verify:gekko` | PASS (exit 0, 8.77s) | `.raven/s06a-logs/verify-gekko.log` | `darwin_imports` (5 files), `deps.py` (`popup`, `overlay`, `native_menu`), `odin-safety --strict` (8 files, 0 findings), no konbu names, strict `odin check` on all 3 packages, `Place.lean` audit (127 decls) + 1,440 oracle rows, `overlay` (5 tests inline), `native_menu` (3 tests inline), `popup` (22 tests), `popup/consumer` (`CONSUMER ok=1 depth=0 focus=7`), 0 memory leaks |
| `mise run verify:safety` | PASS (exit 0, 1.84s) | `.raven/s06a-logs/verify-safety.log` | `odin safety: 36 files, 0 findings`; 6 checker tests + 7 Odin safety example tests passed; strict `odin check` on all konbu packages passed |
| `mise run test` | PASS (exit 0, 379.76s) | `.raven/s06a-logs/test.log` | `verify:packages`, `verify:safety`, `build:ir`, `build_paths` (43), `test_harness_timeout` (2), `core/text` (4), `core/request` (2), `tools/odin_scan` (3), `model` (2), `model/bpe` (3), `model/zenz` (5), `cmd/konbu-model` (1), `tests/coverage_negative.py` (21) all passed with 0 leaks |
| `mise run coverage` | PASS (exit 0, 291.13s) | `.raven/s06a-logs/coverage.log` | All thresholds 100.00% OK (`core_entries=100%`, `core_mapped=100%`, `mapped_passed=100%`, `procs_with_killed_mutant=100%`, `mutants_killed=100%` 42/42, `obligations_covered=100%` 14/14, `model_actions_reached=100%` 7/7, `quint_branches_reached=100%` 50/50); report at `.raven/coverage/report.json` |

## Unverified

- **gekko's own `mise run check` / `mise run verify:popup` / `mise run test:release` inside `vendor/gekko`**: requires gekko's nested `vendor/raven` submodule, its own built `.raven/raven`, and a trusted `vendor/gekko/mise.toml`, which this checkout does not initialize (`design-docs/design.md` §17; recorded in `design-docs/gekko-changes.md`). The owner must run gekko's own check suite before publishing gekko changes upstream.
- **On-screen visual display of `overlay` across physical Spaces and full-screen apps**: automated tests keep the panel hidden (`isVisible == false`) per `design-docs/design.md` §11.1; live visual rendering and interaction across physical displays remain unverified until S06 integration and owner manual verification.
- **Konbu-specific `panel`, menu content, and IMK controller wiring**: intentionally deferred to `S06-panel` per `impl-plans/slices.json`.

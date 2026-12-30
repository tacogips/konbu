# Changes to `vendor/gekko`

All changes below live in the working tree of the `vendor/gekko` submodule, stay general-purpose (no konbu-specific names or logic), and follow `vendor/gekko/AGENTS.md` and `design-docs/design.md` §11.1.

## Changed and added files

### `vendor/gekko/overlay/` (new package `gekko_overlay`)

Borderless, non-activating `NSPanel` pixel overlay that works with or without a running `[NSApp run]` loop, plus primary-screen top-left coordinate conversion and display lookup.

- `vendor/gekko/overlay/coords.odin` — portable types (`Rect`, `Screen`, `Image`, `Hooks`, `Error`, `Overlay`), self-inverse `from_cocoa`/`to_cocoa`, `screen_from_cocoa`, `screen_for_point` (guarding rectangle validity in both passes), and frame/image validation.
- `vendor/gekko/overlay/overlay_darwin.odin` — AppKit/CoreGraphics/QuartzCore backend (`init`, `present`, `hide`, `destroy`, `screen_at`, `set_unattended`, `is_visible`), `GekkoOverlayPanel` (`canBecomeKeyWindow = false`, `canBecomeMainWindow = false`, `constrainFrameRect:toScreen:` pass-through) and `GekkoOverlayView` (layer-backed, non-opaque, `acceptsFirstResponder = false`, `acceptsFirstMouse: = true`, tracking area, pointer down/move/scroll hooks), premultiplied BGRA8 pixel copy into `CFData`/`CGImage`, and test observability/fault-injection seams.
- `vendor/gekko/overlay/overlay_test.odin` — hidden-panel tests covering multi-screen Cocoa round-trips (above, below, left, above-left), panel properties, level/frame/copied pixel readback, object release and deallocation witnesses, fault injection across `init`/`present` seams (preserving previously presented images on failure) and failing Odin allocator, unattended visibility checks, synthetic pointer/scroll hook delivery and post-destroy unbinding, validation, and off-main-thread rejection.
- `vendor/gekko/overlay/design.md` — package design notes.

### `vendor/gekko/native_menu/` (new package `gekko_native_menu`)

General `NSMenu` builder from plain row descriptors (`title`, `tag`, `enabled`, `checked`, `separator`, `key_equivalent`) with caller-supplied Objective-C target and selector.

- `vendor/gekko/native_menu/types.odin` — portable `Row`, `Error`, `Menu`, `native`, and selector NUL check.
- `vendor/gekko/native_menu/menu_darwin.odin` — AppKit builder (`build`, `destroy`, `autorelease`) with `autoenablesItems = false`, explicit `+1` ownership, item target/action disconnect on teardown, and test witness/fault-injection seams.
- `vendor/gekko/native_menu/menu_test.odin` — tests covering row properties (UTF-8, disabled, checked, tags, key equivalents, separators, nil target, empty menu), action dispatch via `performActionForItemAtIndex:`, explicit `destroy` and `autorelease` deallocation witnesses, fault injection across build seams, selector validation, and off-main-thread rejection.
- `vendor/gekko/native_menu/design.md` — package design notes.

### `vendor/gekko/popup/` (modified)

Added `Page_Up` and `Page_Down` moves to `popup.List`.

- `vendor/gekko/popup/list.odin` — extended `Move` with `Page_Up` and `Page_Down`, added `list_page` helper and page-step + viewport-scroll logic in `list_move` (clamped at ends, skipping disabled rows).
- `vendor/gekko/popup/list_test.odin` — added `list_page_moves` and `list_page_disabled_and_edges` tests.
- `vendor/gekko/popup/check.py` — updated `TEST_COUNT` from `20` to `22` to match the two added tests in `list_test.odin`.
- `vendor/gekko/popup/design.md` — design notes for `Page_Up` and `Page_Down` semantics.

### `vendor/gekko/window/` (modified)

- `vendor/gekko/window/fake.odin` — read `w.capture.phase` through `sync.atomic_load` in the fake `release` callback to match `window/capture.odin` and satisfy `-vet-atomic-access` for downstream packages that import `gekko:scene_paint`.
- `vendor/gekko/window/types.odin` — added optional `min_width` and `min_height` (logical points; `0` leaves an axis unconstrained) to `Config`.
- `vendor/gekko/window/session.odin` — validated `min_width` and `min_height` in `config_valid` (finite, non-negative, and `<= width` / `<= height`).
- `vendor/gekko/window/backend.odin` — applied `win->setContentMinSize(...)` during `.View` acquisition when `min_width > 0 || min_height > 0`.
- `vendor/gekko/window/appkit.odin` — added `content_min_size(w)` query returning the native `NSWindow`'s configured `contentMinSize`.
- `vendor/gekko/window/window_test.odin` — extended `config_validation` to test invalid and valid `min_width`/`min_height` configurations.

## What was run vs. what was not run

### Run in this checkout (`mise run verify:gekko` and focused `window` checks)

- Package import/boundary checks (`deps.py`, `darwin_imports.py`) and static safety check (`check.py --strict`) on `overlay`, `native_menu`, and `popup`.
- Strict `odin check -no-entry-point` with `-vet -vet-nil-deref -vet-uninitialized -vet-atomic-access` on `overlay`, `native_menu`, `popup`, and `window`.
- Static safety check (`check.py`) on the modified `window` files (`types.odin`, `session.odin`, `backend.odin`, `appkit.odin`, `window_test.odin`) with 0 findings.
- Lean axiom audit and oracle row generation for `vendor/gekko/popup/Place.lean` + `PlaceDriver.lean` (1,440 rows).
- Full `odin test` suites with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` for `vendor/gekko/overlay` (5 tests, inline on main thread), `vendor/gekko/native_menu` (3 tests, inline on main thread), `vendor/gekko/popup` (all 22 tests with `POPUP_PLACE_ORACLE`), `vendor/gekko/popup/consumer`, and `vendor/gekko/window` (335 tests, inline on main thread).

### Not run in this checkout

- **gekko's own `mise run check` / `mise run verify:popup` / `mise run test:release` inside `vendor/gekko`**: requires gekko's nested `vendor/raven` submodule, its own built `.raven/raven`, and a trusted `vendor/gekko/mise.toml`, which this konbu checkout does not initialize (`design-docs/design.md` §17). The owner must run gekko's full suite inside a standalone gekko checkout (including Quint replay and mutation controls in `popup/check.py`, `-o:speed` release checks, and `ODIN-PACKAGES.md` / `vendor/gekko/mise.toml` integration) before publishing these changes upstream.
- **On-screen visual display of `overlay`**: automated tests keep the panel hidden (`isVisible == false`) per `design-docs/design.md` §11.1 and do not pop windows onto the desktop; live visual appearance across physical multi-monitor Spaces and full-screen apps remains unverified until manual owner testing.

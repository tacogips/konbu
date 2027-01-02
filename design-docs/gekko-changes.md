# What Konbu added to Gekko

These parts are in Gekko's own main branch (the newest, click-through panels, since `983dc7c`). Konbu pins a revision of that branch and keeps no patch. Change them in
the Gekko repository, following its `AGENTS.md`, and then move the submodule. They are general and know nothing of Konbu.

`window.Config.utility_panel` and `status_item` are no substitutes: the first needs Gekko's own run loop, but in an input method
`[NSApp run]` belongs to InputMethodKit; the second builds its menu only for a menu bar item.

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

- `vendor/gekko/window/types.odin` — added optional `min_width` and `min_height` (logical points; `0` leaves an axis unconstrained) to `Config`.
- `vendor/gekko/window/session.odin` — validated `min_width` and `min_height` in `config_valid` (finite, non-negative, and `<= width` / `<= height`).
- `vendor/gekko/window/backend.odin` — applied `win->setContentMinSize(...)` during `.View` acquisition when `min_width > 0 || min_height > 0`.
- `vendor/gekko/window/appkit.odin` — added `content_min_size(w)` query returning the native `NSWindow`'s configured `contentMinSize`.
- `vendor/gekko/window/unattended_darwin.odin` — in `ak_unattended_start` `.Create`, accept an `NSApplication` that already starts with `UNATTENDED_POLICY_ACCESSORY` (e.g., an `LSUIElement = true` macOS `.app` bundle where AppKit returns `false` from a redundant `setActivationPolicy:Accessory` call) while still enforcing `unattended_created_ok(set_ok, facts)`.
- `vendor/gekko/window/window_test.odin` — extended `config_validation` to test invalid and valid `min_width`/`min_height` configurations.

## Checks

- In Gekko: `mise run test:overlay`, `test:native-menu`, `verify:popup`, `test:window` and `verify:unattended-window`. The last one also runs from an
  `LSUIElement` bundle, which starts as Accessory.
- In Konbu: `mise run verify:gekko`.
- Not covered by a test: the look of the panel on several displays, Spaces and full-screen apps.

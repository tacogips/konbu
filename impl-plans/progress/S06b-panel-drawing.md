# S06b-panel-drawing Progress

Date: 2026-12-28

## Built

1. **Candidate and findings `panel` package (`panel/`)**
   - [panel/layout.odin](../../panel/layout.odin): portable layout, sizing, pagination, and multi-screen placement built on `gekko:popup`, `gekko:overlay`, and `gekko:ui`.
     - Lays out up to 9 visible rows (`MAX_VISIBLE_ROWS :: 9`) with 1-based digit gutter, main candidate text, optional annotation column, focused row highlight rectangle, hairline divider, and footer bar with optional status text and page mark (`"p/n"` via zero-allocation `format_page_mark`).
     - `place_on_screen`, `place_among_screens`, and `place_from_cocoa` place panels via `popup.place` (preferring `.Below`, flipping `.Above` near the bottom edge, clamping inside `screen.visible`), using `overlay.screen_for_point` and `overlay.from_cocoa` across multi-monitor layouts including negative coordinates above, below, and to the left of the primary display.
   - [panel/panel_darwin.odin](../../panel/panel_darwin.odin): Darwin rendering and overlay presentation built on `gekko:scene_paint.capture`, `gekko:ui`, `gekko:popup.List`, and `gekko:overlay`.
     - `Panel` owns heap-allocated `State` at a stable address for `overlay.Hooks` callbacks (`on_click`, `on_hover`, scroll), cloned single-line row strings (with embedded hard-break sanitization), persistent `ui.Window`, and `scene_paint.Painter`.
     - Neither Metal pipelines nor native `NSPanel` objects are created during `init`; they initialize lazily on first `render`/`show` so live conversion pays zero UI cost.
     - `render` composes quads and clipped text labels (row digits `"1".."9"`, candidate text, annotations, status text, page mark) through `scene_paint.capture` at arbitrary backing scale (1×, 2×, etc.).
     - `show`, `show_on_screen`, `show_among_screens`, and `refresh` present pixels into `gekko:overlay` at caller-supplied window level (`client windowLevel + 1`) and propagate `Config.unattended` so tests keep the native panel hidden.
     - Drawing, placement, or overlay failures return a typed `Error` (`Render_Failed`, `Overlay_Failed`, `Placement_Failed`, `Invalid_Argument`) while keeping the logical list open and all cursor/paging/selection operations (`move`, `select_index`, `digit_row`, `select_digit`, `focused`, `focused_row`, `current_page`, `hover`, `scroll`, `row_at`) fully usable.
   - [panel/panel_test.odin](../../panel/panel_test.odin): 5 inline main-thread hidden-panel tests covering:
     - `test_pixels_focus_text_and_page_mark_scales_1_and_2`: real `scene_paint.capture` BGRA8 pixel checks at scale 1 and scale 2 for focused vs unfocused row fills, row numbers, Japanese text, annotations, focus movement, page mark `"1/2"` vs `"2/2"` pixel changes across `Page_Down`, unconditional text-replacement pixel diff isolation, and findings-style status rows with all seven Unicode hard breaks (`\n`, `\x0b`, `\x0c`, `\r`, `U+0085`, `U+2028`, `U+2029`) sanitized to spaces.
     - `test_placement_all_four_edges_and_multi_screen`: placement at center, all four edges, all four corners, and menu-bar overflow across a 5-screen topology (primary, above, below, left, above-left) plus `place_from_cocoa` checks, invalid `screen.scale` (`0.0`, `NaN`) sanitization on `Place_Result.screen`, and tiny-screen fallback.
     - `test_fractional_scroll_keeps_whole_rows_and_ink`: fractional trackpad/wheel deltas (`-24.0`, `-10.0`, `+24.0`, `+10.0`, `40.0`, `NaN`, `+Inf`) through `overlay_scroll` and `scroll` followed by `render` at scales 1 and 2, verifying whole-row snapping, zero bottom gap, accurate `1..9` digit mapping, and inked digits/text on all 9 visible rows.
     - `test_drawing_failure_keeps_cursor_and_paging_usable`: real invalid-UTF-8 `scene_paint` failure, invalid scale failure, injected `Render_Failed`, and injected `Overlay_Failed` verifying errors are returned, the panel stays hidden, every cursor/paging/digit/hover/scroll operation remains usable, and recovery via `refresh` succeeds.
     - `test_hidden_overlay_end_to_end_and_lifecycle`: unattended `show_among_screens`, `show`, `refresh` (including invalid `screen.scale` consistency and automatic re-placement when `set_rows` changes layout width/height), `hide`, `destroy`, click/hover callback routing, nil/uninitialized guards, and failing Odin allocator OOM rollback on `init` and `set_rows` with zero memory leaks.

2. **Review findings addressed (`design-docs/reviews/S06b-panel-drawing.md`)**
   - **M1**: Accumulated fractional scroll deltas in `State.scroll_accum` inside `panel.scroll` (and reset on `set_rows`/`move`/`select_index`/`hide`/direction reversal/boundary) so `st.list.scroll` always advances in whole `ROW_HEIGHT` steps, keeping all 9 visible rows whole with no bottom gap and unambiguous `1..9` digit mapping; also preserved unclipped `row_tops` in `Layout` for label baselines in `render`. Added `test_fractional_scroll_keeps_whole_rows_and_ink` covering `overlay_scroll` and `scroll` followed by `render` at scales 1 and 2.
   - **L1**: Factored `is_hard_break` in `panel/panel_darwin.odin` to sanitize all seven Unicode hard breaks including `\v` (`0x0B`) and `\f` (`0x0C`), with test assertions in `verify_pixels_at_scale`.
   - **L2**: Returned the sanitized `screen.scale` on `Place_Result.screen` in `place_on_screen` (`panel/layout.odin`), saved `last_anchor`/`last_placed_size` in `show_on_screen`/`show_among_screens`, and re-placed cleanly inside `refresh` whenever `set_rows` changes layout dimensions; tested both in `panel/panel_test.odin`.
   - **L3**: Replaced the guarding `if px_alt.width == px0.width && px_alt.height == px0.height` in `verify_pixels_at_scale` with unconditional `testing.expect_value` assertions before the row-local pixel diff checks.

3. **Drawing latency benchmark and measurements**
   - [tests/panel_bench/main.odin](../../tests/panel_bench/main.odin): standalone `-o:speed` benchmark measuring cold (first) and 50 repeated focus-move drawing times for `panel.render` and full `panel.show_on_screen` / `panel.refresh` with the overlay kept hidden (`unattended = true`) at scales 1 and 2.
   - [design-docs/measurements.md](../../design-docs/measurements.md): recorded first and repeated drawing times at scale 1 (44.38 ms / 31.28 ms cold, 0.48 ms / 0.54 ms repeat p50) and scale 2 (32.14 ms / 34.02 ms cold, 0.50 ms / 0.58 ms repeat p50) with machine, build flags, workload, and load average (`27.40 23.43 24.15`).

4. **Minimal general-purpose updates in `vendor/gekko/`** (recorded in [design-docs/gekko-changes.md](../../design-docs/gekko-changes.md))
   - [vendor/gekko/overlay/overlay_darwin.odin](../../vendor/gekko/overlay/overlay_darwin.odin) and [vendor/gekko/overlay/design.md](../../vendor/gekko/overlay/design.md): exposed general-purpose `set_unattended(o, bool)` and `is_visible(o)` so external consumers (`panel` tests and `konbu --self-test`) can exercise `overlay.present` while keeping the native panel ordered out.
   - [vendor/gekko/overlay/coords.odin](../../vendor/gekko/overlay/coords.odin): added `rect_valid(f)` guard to the containment loop in `screen_for_point` (addressing S06a review L1).
   - [vendor/gekko/overlay/overlay_test.odin](../../vendor/gekko/overlay/overlay_test.odin): added tests for `set_unattended`/`is_visible`, malformed screen skipping, and preserving previously presented images across `present` faults (addressing S06a review L2).
   - [vendor/gekko/window/fake.odin](../../vendor/gekko/window/fake.odin): read `w.capture.phase` with `sync.atomic_load` so downstream packages importing `gekko:scene_paint` pass strict `-vet-atomic-access`.

5. **Task wiring**
   - [mise.toml](../../mise.toml): wired `panel` into `test` (inline main-thread test with fatal bad-memory checks), `verify:safety` (strict `odin check` on `panel` and `tests/panel_bench`), and `verify:packages` (`deps.py panel` requiring `overlay`/`popup`/`scene_paint`/`ui` and forbidding `core`/`dictfile`/`engine`/`model`/`worker`/`vendor/raven`/`native_menu`); added `darwin_imports.py` on `vendor/gekko/overlay` and `vendor/gekko/native_menu` in `verify:gekko` (addressing S06a review L3).

## Commands Run and Results

| Command | Result | Log | Details |
|---|---|---|---|
| `panel` debug test (`-o:none`) | PASS (exit 0, 136.82ms) | `.raven/s06b-logs/panel-test-debug.log` | 5/5 tests passed inline with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and 0 leaks |
| `panel` release test (`-o:speed`) | PASS (exit 0, 157.68ms) | `.raven/s06b-logs/panel-test-release.log` | 5/5 tests passed inline with `-o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and 0 leaks |
| `mise run verify:gekko` | PASS (exit 0, 8.23s) | `.raven/s06b-logs/verify-gekko.log` | `darwin_imports` (`popup`, `overlay`, `native_menu`), `deps.py`, `odin-safety --strict`, no konbu names, strict `odin check`, `Place.lean` audit + 1,440 oracle rows, `overlay` (5 tests), `native_menu` (3 tests), `popup` (22 tests), `popup/consumer` |
| `mise run verify:packages` | PASS (exit 0, 6.11s) | `.raven/s06b-logs/verify-packages.log` | `darwin_imports.py` across all konbu production files including `panel/`; `deps.py` boundary enforcement across all packages including `panel` |
| `mise run verify:safety` | PASS (exit 0, 2.56s) | `.raven/s06b-logs/verify-safety.log` | `odin safety: 98 files, 0 findings`; 6 checker tests + 7 Odin safety example tests; strict `odin check` on all packages including `panel` and `tests/panel_bench` |
| `mise run test` | PASS (exit 0, 254.54s) | `.raven/s06b-logs/test.log` | All offline unit tests including `panel` (5 tests inline, 0 memory leaks), worker ASan/TSan suites, and `tests/coverage_negative.py` (21/21 ok) |
| `mise run coverage` | PASS (exit 0, 729.67s) | `.raven/s06b-logs/coverage.log` | `passed=true`; `core_entries=100%` (59/59), `core_mapped=100%` (59/59, 0 exempt), `mapped_passed=100%` (71/71), `obligations_covered=100%` (59/59), `procs_with_killed_mutant=100%` (59/59), `mutants_killed=99.41%` (169/170, 0 equivalent), `model_actions_reached=100%` (21/21), `quint_branches_reached=98.68%` (150/152), `core_lines=2072/20251` (10.2%); report at `.raven/coverage/report.json` |
| `tests/panel_bench` (`-o:speed`) | PASS (exit 0) | recorded in `design-docs/measurements.md` | Scale 1 (`220×282` px) and Scale 2 (`440×564` px) cold & 50-repeat timings recorded with load average `27.40 23.43 24.15` |

## Unverified

- **On-screen visual inspection of the candidate panel across physical displays, Spaces, and full-screen apps**: all automated tests and benchmarks run with `unattended = true` so the native panel remains hidden (`is_overlay_visible == false`); visual appearance on physical monitors awaits S06 controller integration and owner manual testing.
- **IMK controller wiring and native menu integration**: intentionally deferred to `S06-panel` per `impl-plans/slices.json`.
- **Sanitizer (`-sanitize:address`) run on `panel`**: planned for `S13` per `impl-plans/slices.json`; not run separately here (tests ran with Odin's tracking allocator and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`).
- **Low-load (< 2) benchmark confirmation**: drawing latency was measured on a busy shared machine (load average `27.40 23.43 24.15`); numbers are already well below budget (~31–44 ms cold, ~0.5 ms repeat p50) and can be re-measured on an idle host if needed.
- **gekko's own `mise run check` inside `vendor/gekko`**: requires gekko's nested `vendor/raven` submodule and trusted `vendor/gekko/mise.toml`, not initialized in this checkout (`design-docs/gekko-changes.md`).

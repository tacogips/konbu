# Independent Implementation Review: S06b-panel-drawing

Date: 2026-12-28  
Slice: `S06b-panel-drawing` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S06b-panel-drawing.md))  
Reviewed against: [requirements.md](../requirements.md) (R4, R8), [design.md](../design.md) (Sections 3, 11.1, 14, 15, 17), [gekko-changes.md](../gekko-changes.md), [measurements.md](../measurements.md), [S06a-gekko-parts review](S06a-gekko-parts.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved** — 0 high, 0 medium, 0 low findings.

---

## Resolution of Previous Review Findings

All four findings from the prior review were verified fixed with tests:

- **M1 (Fractional scroll baseline / bottom gap)**: Fixed in [panel/panel_darwin.odin](../../panel/panel_darwin.odin#L502-L541) and [panel/layout.odin](../../panel/layout.odin#L75). `panel.scroll` now accumulates fractional wheel deltas in `State.scroll_accum` (resetting on `set_rows`, `move`, `select_index`, `hide`, direction reversal, and top/bottom bounds) and steps `popup.list_scroll` only in exact whole `ROW_HEIGHT` increments, preserving whole rows, zero bottom gap, and unambiguous `1..9` digit mapping. `Layout.row_tops` also preserves unclipped row origins for text baselines in `render`. Verified by `test_fractional_scroll_keeps_whole_rows_and_ink` ([panel/panel_test.odin](../../panel/panel_test.odin#L317-L387)) at scales 1 and 2 across `overlay_scroll` and `scroll`.
- **L1 (`\v` / `\f` hard-break sanitization)**: Fixed via `is_hard_break` ([panel/panel_darwin.odin](../../panel/panel_darwin.odin#L168-L170)), matching all seven Unicode hard breaks rejected by `gekko:text.validate_line_text` (`\n`, `\v`, `\f`, `\r`, `U+0085`, `U+2028`, `U+2029`), and verified in `verify_pixels_at_scale` ([panel/panel_test.odin](../../panel/panel_test.odin#L194-L210)).
- **L2 (Invalid `screen.scale` propagation and `refresh` frame resizing)**: Fixed in `place_on_screen` ([panel/layout.odin](../../panel/layout.odin#L322-L353)), which now stores the sanitized `scale` on `Place_Result.screen`, and in `show_on_screen`/`show_among_screens`/`refresh` ([panel/panel_darwin.odin](../../panel/panel_darwin.odin#L877-L993)), which save `last_anchor`/`last_placed_size` and re-place via `place_on_screen` whenever `set_rows` changes layout dimensions. Verified in [panel/panel_test.odin](../../panel/panel_test.odin#L304-L314) and [panel/panel_test.odin](../../panel/panel_test.odin#L557-L586).
- **L3 (Guarded text-replacement pixel diff check)**: Fixed in [panel/panel_test.odin](../../panel/panel_test.odin#L189-L192) with unconditional `testing.expect_value` assertions on `px_alt.width` and `px_alt.height` before the row-local pixel diff checks.

---

## Acceptance Check

1. **Pixel tests check focused row, row text, and page mark at scale 1 and 2**: Met.
   - [panel/panel_test.odin](../../panel/panel_test.odin#L96-L218) renders real premultiplied `BGRA8_Unorm` pixels through `gekko:scene_paint.capture` at scale `1.0` (`220×282` px) and scale `2.0` (`440×564` px).
   - Verifies focused row 0 vs unfocused row 1 fills (`COLOR_FOCUS_BG` vs `COLOR_BG`), row digit / Japanese text / annotation ink in both focused and unfocused rows, page mark `"1/2"` ink in `page_mark_rect`, focus movement on `.Down`, page mark pixel diff between `"1/2"` and `"2/2"` across `.Page_Down`, unconditional row-local pixel diff on text replacement, findings status bar with all seven hard breaks sanitized, and whole-row fractional scroll ink on all 9 visible slots at scales 1 and 2 ([panel/panel_test.odin](../../panel/panel_test.odin#L317-L387)).
   - Independently ran `panel` tests in both debug (`-o:none`, 5/5 passed in `122.269ms`) and release (`-o:speed`, 5/5 passed in `149.409ms`) with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_INLINE=true` and zero memory leaks.

2. **Placement near all four screen edges stays inside the visible frame, also on a second screen above, below, and left of the primary one**: Met.
   - [panel/layout.odin](../../panel/layout.odin#L322-L379) implements `place_on_screen`, `place_among_screens`, and `place_from_cocoa` over `gekko:popup.place`, `gekko:overlay.screen_for_point`, and `gekko:overlay.from_cocoa`.
   - [panel/panel_test.odin](../../panel/panel_test.odin#L228-L315) tests 5 screens (primary, above with negative `y`, below with `y >= primary_h`, left with negative `x`, and above-left) across 10 anchors each (center, all four edges, all four corners, and inside menu bar), verifying containment in `screen.visible`, `.Below`/`.Preferred` at center, `.Above` flip near the bottom edge/corners, Cocoa round-trip placement (`place_from_cocoa`), invalid scale sanitization, and tiny-screen fallback.

3. **Drawing failure is returned to the caller and leaves cursor and paging usable**: Met.
   - [panel/panel_darwin.odin](../../panel/panel_darwin.odin#L653-L993) returns typed `Error` values (`.Render_Failed`, `.Overlay_Failed`, `.Placement_Failed`, `.Invalid_Argument`, `.Empty`) while keeping `st.visible = true` on `show*` and leaving `move`, `select_index`, `digit_row`, `select_digit`, `focused`, `focused_row`, `current_page`, `row_at`, `hover`, and `scroll` operational.
   - [panel/panel_test.odin](../../panel/panel_test.odin#L444-L500) exercises real invalid-UTF-8 `scene_paint` failure, invalid scale (`0.0`, `NaN`), injected `.Render_Failed`, injected `.Overlay_Failed`, and recovery via `refresh`.

4. **Tests keep the panel hidden; first and repeated drawing times recorded in `design-docs/measurements.md`**: Met.
   - All tests and [tests/panel_bench/main.odin](../../tests/panel_bench/main.odin) use `Config{unattended = true}` backed by `gekko:overlay.set_unattended` / `is_visible` and assert `!is_overlay_visible(&p)`.
   - [design-docs/measurements.md](../measurements.md#L97-L116) records `-o:speed` first and 50-repeat timings at scale 1 and scale 2 with machine, build flags, workload, and load average. Independent execution of `tests/panel_bench` at load `{ 5.32 6.37 7.43 }` reproduced the measurements (`render` scale 1: `26.339 ms` cold / `0.575 ms` p50; `show_hidden` scale 1: `33.656 ms` cold / `0.516 ms` p50; `render` scale 2: `25.457 ms` cold / `0.499 ms` p50; `show_hidden` scale 2: `27.486 ms` cold / `0.625 ms` p50).
   - All 13 modified/added files in `vendor/gekko/` are documented in [design-docs/gekko-changes.md](../gekko-changes.md), contain no product-specific names, and cleanly resolve all three low findings from [S06a-gekko-parts.md](S06a-gekko-parts.md).

---

## Correctness, Safety & Verification Evidence

- **Memory and callback safety**: `panel.init` allocates only CPU state (no Metal pipeline or `NSPanel` until first `render`/`show`), `set_rows` commits atomically with OOM rollback preserving previous rows/cursor (verified by gated allocator test with zero leaks), `overlay` callbacks do not touch `State` after user callback invocation, and `destroy` tears down overlay, painter, scene, and strings idempotently.
- **Verification logs**: `.raven/workflow/verify.log` (timestamped after all edits) confirms exit `0` for `mise run test` (all offline tests including `panel` 5/5 inline and 21/21 `coverage_negative.py`), `mise run coverage`, `mise run verify:gekko` (all boundary, safety, `Place.lean` audit, 1,440 oracle rows, `overlay` 5/5, `native_menu` 3/3, `popup` 22/22, `consumer`), `mise run verify:packages` (`panel` requires `overlay`/`popup`/`scene_paint`/`ui` and forbids `core`/`dictfile`/`engine`/`model`/`worker`/`vendor/raven`/`native_menu`), and `mise run verify:safety` (`98 files, 0 findings`).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **Overall**: `passed = true`; `core_entries_pct = 100.00%` (59/59), `core_mapped_pct = 100.00%` (59/59, 0 exemptions), `mapped_passed_pct = 100.00%` (71/71), `obligations_covered_pct = 100.00%` (59/59), `procs_with_killed_mutant_pct = 100.00%` (59/59), `mutants_killed_pct = 99.41%` (169/170 counted, 0 equivalent), `model_actions_reached_pct = 100.00%` (21/21), `quint_branches_reached_pct = 98.68%` (150/152), `core_lines = 2072/20251` (10.23%).
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: 38/38 procedures mapped (0 exemptions), all 6 extractions fresh, 50/50 theorems passed, 38/38 `no_fault` obligations covered, 106/107 mutants killed (0 equivalent, 1 pre-existing survivor in `dict.find_value`). Additionally, `verify:gekko` audits `vendor/gekko/popup/Place.lean` (127 declarations, standard axioms only) and verifies all 1,440 Lean placement oracle rows against `popup.place`.
- **Quint (`core/compose`, `core/request`)**: 21/21 procedures mapped (0 exemptions), both extractions fresh, Apalache depth 4 (`compose`) and 7 (`request`) both `apalache_ok = true`, 21/21 actions reached (100%), 150/152 branches reached (98.68%), 21/21 fault probes passed, 10/10 witnesses reached, 63/63 mutants killed (42/42 in `compose`, 21/21 in `request`, 0 equivalent, 0 survived).
- **Assessment**: Intact with zero regressions. Per design 3 and 11.1, `panel/` is a UI rendering/overlay shell package outside `core/` built on `gekko:popup` (whose `place` is Lean-verified), `gekko:scene_paint`, and `gekko:overlay`. No unmapped core procedures or exemptions were added, and no tests, thresholds (`coverage/thresholds.json`), or proofs were weakened.

---

## Findings

None.

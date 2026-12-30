# Progress: L4-candidate-bugs

## Summary

Fixed all seven findings assigned to `L4-candidate-bugs` at their causes without weakening any theorem, invariant, witness, fault probe, test, threshold, or gate, and without modifying `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/`:

- **LT6 (`engine/session_keys.odin`)**: Scoped resize constraint removal in `handle_horiz_key` to `[rr.start, max(old_end, rr.new_end))` so disjoint confirmed choices (and their metadata) to both the left and right survive every non-overlapping shrink/expand, subsequent conversion, and commit; rejected expansions that would overlap a separately fixed segment (`c.value != "" && c.start >= old_end && c.start < rr.new_end`).
- **LT7 (`engine/session.odin`, `engine/session_keys.odin`)**: Added an explicit pre-list segment snapshot (`pre_list_valid`, `pre_list_seg_idx`, `pre_list_surface`, `pre_list_first_lid`, `pre_list_last_rid`, `pre_list_has_proper_noun`) captured in `open_seg_candidate_list` and restored on `Escape` and when horizontal movement switches to a different segment without confirming. Guarded `Left`/`Right` in `handle_horiz_key` so a no-op edge move changes neither list order, numbers, `focused_cand`, `seg_cands_gen`, nor preview.
- **LT8 (`engine/session.odin`, `engine/session_keys.odin`)**: Replaced hardcoded `s.focused_seg = 0` in `handle_space_key` with reading-position focus preservation (`focused_reading_pos` / `resolve_focused_seg`) across `run_conversion`, `apply_pending_model_to_display`, and `handle_space_key`, so `Space` always opens the focused segment even after a late model resegmentation splits or merges earlier segments.
- **LT9 (`engine/engine.odin`, `engine/session.odin`, `engine/session_keys.odin`)**: Added `first_lid`, `last_rid`, and `has_proper_noun` to `Seg_Candidate` and `has_proper_noun` to `Constraint`. Populated exact dictionary token IDs, multi-token path endpoint IDs, and defined transliteration fallbacks (`kanji_number_pos`/`number_pos` for numerals/digits, `unknown_pos` otherwise) in `segment_candidates`, propagated them through `open_seg_candidate_list`, `preview_focused_candidate`, `session_choose`, `upsert_constraint`, `add_column_nodes`, and `try_settle`, and preserved `prev_sg`'s own `first_lid`/`last_rid`/`has_proper_noun` when `run_conversion` keeps a surface via `core/segs.keep_surface`.
- **LT10 (`engine/engine.odin`)**: Rewrote `candidate_is_admissible` to construct the effective baseline from `reading` plus sorted fixed constraints, splitting unfixed protected runs at fixed boundaries, checking contiguous `cand_segs` byte alignment and exact fixed-segment matches, and passing every remaining protected run and fixed surface through the verified `core/rank.admissible` (`Rank.admissible_protected`) procedure. Text after chosen replacements of digits or Latin letters (full-width digits, kanji numerals, full-width Latin) remains model-rankable in both rounds while forged changes to protected or fixed spans remain refused.
- **LT11 (`engine/session.odin`, `engine/session_keys.odin`)**: Retained ordered, deduplicated, admissible scored alternatives per generation (`s.scored_cands`, `s.scored_cands_gen`) using the exact `core/rank.mix` + `name_margin` score across round 1 and round 2 (preserving round 1 on failed round 2 and keeping open lists frozen on late scores). Projected compatible scored candidates onto the focused segment in descending score order in `open_seg_candidate_list`, followed by unscored dictionary and transliteration choices in fixed deterministic order.
- **LP15 (`engine/session.odin`, `engine/session_keys.odin`, `panel/layout.odin`, `panel/panel_darwin.odin`, `imk/session_host.odin`, `imk/controller_darwin_test.odin`)**: Unified candidate viewport tracking across `engine`, `panel`, and `imk` on one sliding 9-row viewport (`Session.cand_scroll`, `session_cand_viewport`, `session_digit_candidate`, `session_set_cand_scroll`, `panel.Callbacks.on_scroll`, and `panel_on_scroll` / `sync_panel_for_session` in `imk/session_host.odin`). Updated `panel.page_info` so `page` always reflects the visible viewport rows rather than an offscreen cursor, including partial final pages and wheel scrolling.

## Reproduction Before Fix

Every finding was first reproduced with a failing test against the unmodified production code (logged in `.raven/workflow/l4-repro-before.log` and direct `engine`/`imk` reproduction runs):

| Finding | Test Name | Result on Old Code |
|---|---|---|
| LT6 | `engine.test_l4_lt6_resize_preserves_disjoint_fixed_segments` | FAIL — `shrink of [0,4)->[0,3) lost disjoint fixed [4,6)='ねこ'; marked="私は猫です"`, and expanding into fixed `[4,6)` was not rejected (`expected sess.display_segs[0].end to be 4, got 5`) |
| LT7 | `engine.test_l4_lt7_escape_restores_pre_list_and_noop_horiz_preserves_list` | FAIL — no-op `Left` bumped `seg_cands_gen` (`2 -> 3`), reset `focused_cand` (`1 -> 0`), reordered `cand[0]/cand[1]` (`"猫"/"ねこ"`), broke `Escape` (`got 猫, want ねこ`), and `Right` after preview left seg 0 mutated (`got わたしは猫, want 私は猫`) |
| LT8 | `engine.test_l4_lt8_space_opens_focused_segment_and_preserves_across_resegmentation` | FAIL — `Space` reset `focused_seg` from `1` to `0`, and after late model resegmentation `[0..6) [6..8)`, `Space` opened `[0..6)` (`focused_seg == 0`) instead of `[6..8)` (`"です"`) |
| LT9 | `engine.test_l4_lt9_chosen_and_kept_surfaces_carry_own_pos_ids` | FAIL — choosing `"派し"` kept `first_lid=3, last_rid=3` instead of `6/6`, committed with `bos_rid=3` (`"た"` became `"他"` instead of `"た"`), and kept model surface `"派し"` in `run_conversion` lost its `6/6` IDs back to `3/3` |
| LT10 | `engine.test_l4_lt10_fixed_protected_replacement_allows_model_ranking_and_rejects_forgeries` | FAIL — `rerank_candidates` and `rerank_extra_candidates` returned `found = false` for `"１２３箸"` and `"百二十三abc箸"`, leaving display at `"１２３橋"` |
| LT11 | `engine.test_l4_lt11_candidate_list_follows_model_ranking_order` | FAIL — `seg_cands[1..4]` were in dictionary order (`橋, 派し, 端, 箸`) instead of model score order (`箸, 端, 橋, 派し`), digit `'2'` picked `"橋"` instead of `"箸"`, and round-2 merge had `sc2[1] == "派し"` instead of `"箸"` |
| LP15 (engine) | `engine.test_l4_lp15_engine_sliding_viewport_digit_selection` | FAIL — after 9 `Down` presses, digit `'1'` selected index 9 (`"好"`) instead of index 1 (`"校"`) |
| LP15 (panel) | `panel.test_l4_lp15_page_number_fits_visible_rows_after_scroll_and_moves` | FAIL — scrolling 18 rows to rows 10–18 (`cursor=0`) reported `page=1` instead of `2`; scrolling back to top (`cursor=17`) reported `page=2` instead of `1`; 9 `Down` presses (`first_visible=1`) reported `page=2` instead of `1` |
| LP15 (controller) | `imk.test_l4_lp15_panel_engine_digit_click_and_page_agreement` | FAIL — keyboard-only fallback digit `'1'` after wheel scroll selected `"橋脚"` instead of `"波止"` (`scrolled_first`) |

## What Was Built

- **`engine/engine.odin`**:
  - Added `has_proper_noun: bool` to `Constraint` and `first_lid, last_rid: u16; has_proper_noun: bool` to `Seg_Candidate`.
  - Propagated proper-noun flags on fixed nodes in `add_column_nodes`.
  - Added `is_all_digits_surface` and `translit_pos_id`; populated exact POS IDs and proper-noun metadata across all four candidate sources in `segment_candidates`.
  - Rewrote `candidate_is_admissible` to construct an effective baseline over `reading` and fixed constraints, split unfixed protected runs at fixed boundaries, verify `cand_segs` surface alignment and anchors, and verify every span with `core/rank.admissible`.
- **`engine/session.odin`**:
  - Added `CAND_PAGE_SIZE :: 9`, `Scored_Candidate`, `scored_cands` / `scored_cands_gen`, `cand_scroll`, and pre-list snapshot fields on `Session`, with full lifecycle cleanup in `session_init`, `session_destroy`, `session_reset`, and `clear_active_composition_buffers`.
  - Added `focused_reading_pos` / `resolve_focused_seg`, `sync_cand_scroll_to_focus`, `session_cand_viewport`, `session_digit_candidate`, and `session_set_cand_scroll`.
  - Updated `run_conversion` to preserve `prev_sg.first_lid`, `prev_sg.last_rid`, and `prev_sg.has_proper_noun` on kept surfaces and preserve focus by reading position across resegmentation.
  - Updated `upsert_constraint` and `try_settle` to preserve `has_proper_noun`.
- **`engine/session_keys.odin`**:
  - Updated `apply_pending_model_to_display` and `handle_space_key` to preserve focus by reading position instead of resetting `focused_seg = 0`.
  - Added `capture_pre_list_snapshot`, `restore_pre_list_snapshot`, `cand_compatible_with_other_constraints`, `project_cand_onto_span`, and `record_scored_candidates`.
  - Updated `open_seg_candidate_list` to snapshot the pre-list segment, project compatible scored candidates in descending score order when an accepted model result exists for the current generation, append unscored candidates deterministically, and initialize `cand_scroll`.
  - Updated `preview_focused_candidate` and `session_choose` to propagate `first_lid`, `last_rid`, and `has_proper_noun`; updated `handle_escape_key` and `handle_horiz_key` to restore pre-list state on Escape/segment change, ignore no-op edge horizontal moves, preserve disjoint fixed constraints on resize, and reject expansions overlapping a separately fixed segment.
  - Updated `Up`/`Down`/`Page_Up`/`Page_Down`/`Space` and digit `'1'..'9'` in `.Choose` to use the unified sliding viewport (`cand_scroll` / `session_digit_candidate`).
- **`engine/session_commit.odin`**:
  - Cleared `scored_cands` on prefix trim (`commit_prefix_boundary`).
- **`panel/layout.odin` & `panel/panel_darwin.odin`**:
  - Updated `page_info` to compute `page` from the displayed viewport (`first_visible`, `visible_count`, `n`) instead of an offscreen `cursor`.
  - Added `Callbacks.on_scroll` and notified it in `panel.scroll` when viewport scroll changes.
- **`imk/session_host.odin` & `imk/controller_darwin_test.odin`**:
  - Wired `panel_on_scroll` into `ensure_session_panel` and synchronized `engine.session_set_cand_scroll` on reload and move in `sync_panel_for_session`.
  - Updated the stale-generation unit test setup at `imk/controller_darwin_test.odin:2183` to reset `cand_scroll = 0` alongside `focused_cand = 0`.
- **Tests (`engine/session_test.odin`, `panel/panel_test.odin`, `imk/controller_darwin_test.odin`)**:
  - Added all 9 L4 reproduction/regression tests covering LT6, LT7, LT8, LT9, LT10, LT11, and LP15 (including edge cases: multi-token POS endpoints, transliteration POS fallbacks, split protected runs, full-width Latin, round-1+round-2 merge and failed round-2 fallback, late scores during open list, classic mode, disabled rows, partial final pages, wheel scroll, and rendering failure).

## Commands Run and Results

| Command | Result | Log / Key Metrics |
|---|---|---|
| `timeout -k 5 600 mise run test` | PASS (exit 0) | `.raven/workflow/l4-test.log` — `376.08 s`; `verify:packages` ok (107 prod files), `verify:safety` ok (147 files, 0 findings), `engine` 65/65 tests (all 7 new L4 tests + 100k fuzz + ownership/OOM), `imk` 44/44 debug+ASan+release, `worker` 13/13 plain+ASan+TSan, `panel` 6/6, `konbu-ui` 5/5 + smoke, `coverage_negative.py` 30/30 |
| `timeout -k 5 900 mise run dict:build` | PASS (exit 0) | `.raven/workflow/l4-dict-build.log` — `38.20 s`; `75,513,856` bytes deterministic, `verify` and `check-source` ok |
| `timeout -k 5 900 mise run eval:dict` | PASS (exit 0) | `.raven/workflow/l4-eval-dict.log` — `25.15 s`; `mozc` 218/307 (`71.01%`), `names` 29/30 (`96.67%`), `mixed` 24/24 (`100%`), `short` 29/30 (`96.67%`), `0` reading/protected/`path_ok`/`feasible`/incremental errors; `p50=0.0129 ms`, `p99=0.0766 ms`, `phys_footprint=3.18 MB` |
| `timeout -k 5 900 mise run eval:typing` | PASS (exit 0) | `.raven/workflow/l4-eval-typing.log` — `24.28 s`; `323/323` romaji rules, `50/50` exact on `eval/typing.tsv`, `30/7026` (`0.43%`) non-final changed, `100k` real-dict fuzz passed |
| `timeout -k 5 900 mise run verify:gekko` | PASS (exit 0) | `.raven/workflow/l4-verify-gekko.log` — `12.51 s`; `overlay` 5/5, `native_menu` 3/3, `popup` 22/22, `Place.lean` audit ok, `consumer` ok |
| `timeout -k 5 900 mise run verify:safety` | PASS (exit 0) | `.raven/workflow/l4-verify-safety.log` — `4.24 s`; `147` files, `0` findings, `6/6` checker tests, `7/7` safety example tests |
| `konbu-cli type --dict .raven/konbu.dict` (LT6, LT7, LT8 real-dict sequences) | PASS (exit 0) | LT6 -> `私はねこ`, LT7 Escape -> `ねこ`, LT7 Left-at-edge+2 -> `猫`, LT8 -> `私はねこ` |

## Unverified

- Full `mise run coverage` was not run directly (per `.raven/workflow/current.json`, the workflow runs it immediately after this step; no files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified).
- Real macOS IMK bundle installation, live `eval:context` / `eval:check` with neural weights, and interactive user testing against real desktop applications were not run in this slice.

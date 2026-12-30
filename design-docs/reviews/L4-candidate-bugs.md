# Independent Implementation Review: L4-candidate-bugs

Date: 2026-12-29  
Slice: `L4-candidate-bugs` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/L4-candidate-bugs.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R2, R3, R4, R9), [design.md](../design.md) (§§5.2, 5.3, 5.5, 6, 7.1, 7.2, 7.3, 11.1, 15), [typing.md](astra-6.3-logic/typing.md) (LT6, LT7, LT8, LT9, LT10, LT11), [platform.md](astra-6.3-logic/platform.md) (LP15), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

All seven targeted bugs (`LT6`, `LT7`, `LT8`, `LT9`, `LT10`, `LT11`, `LP15`) are fixed at their causes with real behaviour across `engine`, `panel`, and `imk`, with thorough unit and integration regression tests, real-dictionary CLI verification, zero memory leaks (including under ASan and OOM injection), zero static safety findings, and unchanged full formal coverage.

---

## Findings

None.

### Review Notes

- **Merge & log hygiene**: `0` `.main-version` files and `0` conflict markers across the repository. `.raven/coverage/report.json` (`2026-12-29 02:23:58`) and `.raven/workflow/verify.log` (`2026-12-29 02:24:53`) strictly postdate all modified source files (latest at `2026-12-29 02:11:14`).
- **Stale score & lifecycle safety**: `Session.scored_cands` and `pre_list_*` snapshots are cleanly owned and released across `session_init`, `session_destroy`, `session_reset`, `clear_active_composition_buffers`, `clear_seg_cands`, `commit_prefix_boundary`, `handle_backspace_key`, `handle_escape_key`, `handle_horiz_key` resize, and OOM rollback paths. `open_seg_candidate_list` gates model-ranked ordering on `s.scored_cands_gen == s.comp.gen && s.scores_invalid_gen != s.comp.gen && !s.comp.escaped && s.comp.has_result`, keeping open lists frozen on late arrivals and preventing stale pre-resize or pre-edit scores from leaking into candidate lists.
- **Admissibility preconditions (`LT10`)**: `candidate_is_admissible` in [engine/engine.odin](../../engine/engine.odin#L1507-L1665) constructs an effective baseline bounded by `2048 <= Rank.MAX_TEXT_BYTES` and `<= Rank.MAX_SPANS` spans, enforces contiguous `cand_segs` surface coverage and exact fixed-segment byte alignment, splits unfixed protected runs at fixed boundaries, and delegates final span equality verification to the Lean-verified `core/rank.admissible` (`Rank.admissible_protected`).
- **Panel / engine viewport parity (`LP15`)**: `engine` (`cand_scroll`, `sync_cand_scroll_to_focus`, `session_cand_viewport`, `session_digit_candidate`, `session_set_cand_scroll`), `panel` (`page_info`, `Callbacks.on_scroll`, `scroll`), and `imk` (`panel_on_scroll`, `sync_panel_for_session`) share one sliding 9-row viewport so drawn digits, pointer clicks, `panel.digit_row`, keyboard-only fallback digits, and the footer page indicator stay aligned across `Down`, `Up`, `Page_Down`, `Page_Up`, `Space`, wheel scrolling, partial final pages, disabled rows, and render failures. `panel_on_scroll` performs no client calls or allocations and validates active/session/generation state.
- **No weakened tests or gates**: No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were changed. The single update to an existing test at [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin#L2182-L2185) resets `entry.sess.cand_scroll = 0` alongside `entry.sess.focused_cand = 0` to match the new viewport field without weakening any assertion.

---

## Acceptance Check

1. **Each finding first reproduced by a test failing on the old code; progress file names test and result for every finding**: **Met.** [impl-plans/progress/L4-candidate-bugs.md](../../impl-plans/progress/L4-candidate-bugs.md#L18-L30) records exact failing tests and observed failures on the unmodified code for all seven findings (`LT6`, `LT7`, `LT8`, `LT9`, `LT10`, `LT11`, and `LP15` across `engine`, `panel`, and `imk`).
2. **Resizing a segment keeps chosen surfaces of segments it does not touch (`LT6`)**: **Met.** [engine/session_keys.odin](../../engine/session_keys.odin#L1357-L1383) scopes resize constraint removal to `[rr.start, max(old_end, rr.new_end))` and rejects expansions overlapping a separately fixed right-hand segment (`c.value != "" && c.start >= old_end && c.start < rr.new_end`). Verified by `engine.test_l4_lt6_resize_preserves_disjoint_fixed_segments` and real-dict `konbu-cli` (`わたしはねこ Space Right 2 Left Shift+Left Enter` → `私はねこ`).
3. **Escape in the list restores the surface from before the list, and a key that moves nothing changes neither order nor numbers of an open list (`LT7`)**: **Met.** [engine/session_keys.odin](../../engine/session_keys.odin#L138-L185), [engine/session_keys.odin](../../engine/session_keys.odin#L1306-L1314), and [engine/session_keys.odin](../../engine/session_keys.odin#L1406-L1424) snapshot and restore pre-list surface + POS/proper-noun metadata on `Escape` and segment switch, and skip rebuilding when horizontal movement is a no-op at either edge. Verified by `engine.test_l4_lt7_escape_restores_pre_list_and_noop_horiz_preserves_list` and real-dict `konbu-cli` (`ねこ Space 2 Space Down Escape Enter` → `ねこ`; `ねこ Space 2 Space Down Left 2 Enter` → `猫`).
4. **Space opens the focused segment, also after a new segmentation (`LT8`)**: **Met.** [engine/session.odin](../../engine/session.odin#L261-L290), [engine/session.odin](../../engine/session.odin#L878-L945), and [engine/session_keys.odin](../../engine/session_keys.odin#L121-L131) / [L1237-L1285](../../engine/session_keys.odin#L1237-L1285) track and resolve focus by reading position across `run_conversion`, `apply_pending_model_to_display`, and `handle_space_key`. Verified by `engine.test_l4_lt8_space_opens_focused_segment_and_preserves_across_resegmentation` (3 segments, late model resegmentation, classic mode) and real-dict `konbu-cli` (`わたしはねこ Right Space Down Enter Enter` → `私はねこ`).
5. **A chosen or kept surface carries its own part-of-speech IDs into the next conversion (`LT9`)**: **Met.** [engine/engine.odin](../../engine/engine.odin#L79-L86), [L430-L479](../../engine/engine.odin#L430-L479), [L1249-L1486](../../engine/engine.odin#L1249-L1486), [engine/session.odin](../../engine/session.odin#L902-L915), [L1032-L1060](../../engine/session.odin#L1032-L1060), and [engine/session_keys.odin](../../engine/session_keys.odin#L437-L441) / [L843-L853](../../engine/session_keys.odin#L843-L853) propagate `first_lid`, `last_rid`, and `has_proper_noun` through direct homophones, multi-token paths, transliteration fallbacks, preview, confirmation, constraints, settling, and `keep_surface` retention. Verified by `engine.test_l4_lt9_chosen_and_kept_surfaces_carry_own_pos_ids` and real-dict `konbu-cli` (`はし Space 2 Enter た Space` → `た`).
6. **Text after a chosen replacement of digits or Latin letters is still ranked by the model, and forged changes of protected or chosen text are still refused (`LT10`)**: **Met.** Verified in `candidate_is_admissible` ([engine/engine.odin](../../engine/engine.odin#L1507-L1665)) and `engine.test_l4_lt10_fixed_protected_replacement_allows_model_ranking_and_rejects_forgeries` across full-width digits, kanji numerals, full-width Latin, adjacent and split protected runs, round 1 and round 2, and forged mutations.
7. **If the model result is there, the list is in the order of its scores, followed by the unscored candidates in a fixed order (design 7.3) (`LT11`)**: **Met.** Verified in `record_scored_candidates`, `cand_compatible_with_other_constraints`, `project_cand_onto_span`, and `open_seg_candidate_list` ([engine/session_keys.odin](../../engine/session_keys.odin#L187-L380), [L1598-L1765](../../engine/session_keys.odin#L1598-L1765)) and `engine.test_l4_lt11_candidate_list_follows_model_ranking_order` (reverse-of-dict model ranking, round-1+round-2 merge with deduplication, failed round 2 retaining round 1, late score freeze, classic mode).
8. **The digit shown next to a candidate, a click on it and the digit key select the same candidate after every move, page change and scroll; the page number fits the visible rows (`LP15`)**: **Met.** Verified across [engine/session.odin](../../engine/session.odin#L247-L259), [L677-L704](../../engine/session.odin#L677-L704), [engine/session_keys.odin](../../engine/session_keys.odin#L866-L872), [L1463-L1486](../../engine/session_keys.odin#L1463-L1486), [panel/layout.odin](../../panel/layout.odin#L292-L319), [panel/panel_darwin.odin](../../panel/panel_darwin.odin#L31-L36), [L552-L558](../../panel/panel_darwin.odin#L552-L558), [imk/session_host.odin](../../imk/session_host.odin#L1600-L1615), [L1744-L1782](../../imk/session_host.odin#L1744-L1782), `engine.test_l4_lp15_engine_sliding_viewport_digit_selection`, `panel.test_l4_lp15_page_number_fits_visible_rows_after_scroll_and_moves`, `imk.test_l4_lp15_panel_engine_digit_click_and_page_agreement`, and real-dict `konbu-cli` (`こう Space Down*9 1 Enter` == `こう Space 2 Enter` == `高`).
9. **No theorem, invariant, witness, fault probe, test, threshold or gate removed or weakened; coverage figures do not fall**: **Met.** All existing proofs, specs, witnesses, fault probes, tests, thresholds, and gates are intact, with all coverage metrics at or above prior levels.

---

## Independent Verification Commands Run

- Conflict & timestamp hygiene check: `0` `.main-version` files, `0` conflict markers; `.raven/coverage/report.json` and `.raven/workflow/verify.log` strictly postdate all source modifications.
- Focused `engine` L4 tests (`-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`): PASS (`7/7`, `0B` leaked).
- Full `panel` inline test suite (`-define:ODIN_TEST_INLINE=true -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`): PASS (`6/6`, `0B` leaked).
- Full `imk` client layer suite (`python3 -B tests/test_imk_client.py` — debug + ASan + release + static guards): PASS (`44/44` in all 3 builds).
- Disposable `konbu-cli` build against `.raven/konbu.dict` (via `./bin/raven builds run`): PASS on `LT6` (`私はねこ`), `LT7` Escape (`ねこ`), `LT7` no-op Left (`猫`), `LT8` (`私はねこ`), `LT9` (`派し` → `た`), and `LP15` (`Down*9` + `1` == `2` == `高`).
- Full workflow verification log (`.raven/workflow/verify.log`, exit 0 on all steps): `mise run test` (`verify:packages`, `verify:safety` 147 files / 0 findings, `cli` 131/131, `model` 30/30, `dict` 5/5, `eval` 6/6, `request` 3/3, `fix` 5/5, `odin-scan` 3/3, `settings` 4/4, `imk` 44/44 debug+ASan+release, `worker` 13/13 plain+ASan+TSan, `panel` 6/6, `konbu-ui` 5/5 + smoke, `tests/coverage_negative.py` 30/30), `mise run coverage` (158.06s, all gates OK), `mise run dict:build` (deterministic 75.51 MB), `mise run eval:dict` (`mozc` top-1 `71.01%`, 0 reading/protected/`path_ok`/`feasible`/inc errors, `p50=0.0138 ms`, `phys_footprint=3.16 MB`), `mise run eval:typing` (`323/323` romaji rules, `50/50` exact, non-final changed `0.43%`, 100k real-dict fuzz `passed=true`), `mise run verify:gekko` (`overlay` 5/5, `native_menu` 3/3, `popup` 22/22, `Place.lean` audit ok, `consumer` ok), and `mise run verify:safety`.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `elapsed_seconds = 158.06`, `failures = []`) and `.raven/workflow/verify.log`:

- **Overall (9 `core/*` packages, 79 procedures, 0 exemptions)**:
  - `core_entries_pct`: `100.00%` (`79/79`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`79/79`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`96/96`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`79/79`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.13%` (`227/229` non-equivalent; `230` counted, `1` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.43%` (`1/230`, threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`79/79`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`37/37`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `100.00%` (`310/310`, threshold `>= 95.0%`)
  - `core_lines`: `2,634/41,189` (`6.39%`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 12`, `checked_declarations = 4,062`, `problems = []`
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), `6/6` extractions fresh, `50/50` functional theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`0` equivalent; 1 pre-existing survivor in `dict.find_value`). In particular, `core/rank` (`4/4` procs, `5/5` theorems including `Rank.admissible_protected`, `8/8` mutants killed) and `core/segs` (`5/5` procs, `5/5` theorems including `Segs.resize_bounds` and `Segs.keep_surface_reading`, `15/15` mutants killed) remain intact and are called directly by the repaired `engine` code.
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `41/41` procedures mapped (`0` exemptions), `3/3` extractions fresh and natively replayed against production Odin code, `7/7` Apalache model checks passed, `37/37` actions reached (`100.00%`), `310/310` branches reached (`100.00%`), `41/41` fault probes passed, `121/122` non-equivalent mutants killed (`121/123` counted, `1` genuine no-op equivalent in `compose.erase`, `1` pre-existing survivor in `fix.revert`).
- **Assessment**: No `core/` procedures were added, altered, or exempted in `L4-candidate-bugs`; all 79 core procedures remain 100% mapped with 0 exemptions, freshly extracted, tied to production code by extraction and native replay, backed by non-vacuous Lean theorems (`lean_audit` clean on 4,062 declarations) and Apalache-checked Quint invariants, with `99.13%` non-equivalent mutant kill rate and `100.00%` branch and action coverage.

# Independent Implementation Review: L1-composition-bugs

Date: 2026-12-29  
Slice: `L1-composition-bugs` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/L1-composition-bugs.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R3, R4, R6, R9), [design.md](../design.md) (§§7.1, 7.2, 7.3, 15), [typing.md](astra-6.3-logic/typing.md) (LT1, LT2, LT3, LT4, LT5, LT12), [platform.md](astra-6.3-logic/platform.md) (LP12), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

All seven targeted bugs (`LT1`, `LT2`, `LT3`, `LT4`, `LT5`, `LT12`, `LP12`), all prior review findings (`H1`, `M1`, `M2`, `L1`), and the subsequent merge with `main` (`L2-client-state-bugs`: `compose.cancel_undo`, `compose.abort_mark`, `LP4`, `MAX_KANA_EMIT_BYTES`, `Bad_Romaji`, `LE10` provenance trace tests) are cleanly resolved by real behaviour across `core/compose`, `specs/compose_spec.qnt`, `replay/compose`, `engine`, `cmd/konbu-cli`, and `imk`, with full formal coverage and zero regressions.

---

## Findings

None.

### Post-Merge Verification Notes

- **Merge hygiene**: `0` `.main-version` files and `0` conflict markers across the repository. `.raven/coverage/report.json` (`2026-12-29 01:28:27`) and `.raven/workflow/verify.log` (`2026-12-29 01:28:54`) strictly postdate all source modifications (latest at `2026-12-28 23:44:41`).
- **L1 + L2 interaction (`pending_edit` + `cancel_undo` + `abort_mark`)**: In [engine/session_keys.odin](../../engine/session_keys.odin#L755-L780), appending a pending romaji byte reserves `out_marked`/`out_pending` before mutation, invalidates saved/pending undo via `compose.cancel_undo` (`LP4`), and advances `gen` while clearing held/cached model results via `compose.pending_edit` (`LT5`). Erasing a pending byte in `handle_backspace_key` advances `gen` via `compose.pending_edit` without reviving cancelled undo. `specs/compose_spec.qnt`, `specs/extracted/compose.qnt`, `replay/compose/`, and `coverage/map.json` cleanly combine all 18 `core/compose` procedures, all 13 reachability witnesses, and both `LE10` provenance trace tests.
- **Prior review findings (`H1`, `M1`, `M2`, `L1`)**: Verified intact post-merge — atomic pre-reservation (`measure_prefix_text`, `reserve_commit_buffers`, `stage_prefix_text`, `prepare_raw_kana_seg`, checked `build_step_output`) across standalone commits, live/classic prefix cap-trims, `Convert`/`Choose`/sentence-end rollovers, `finalize_whole_commit` overflow, and 129-byte marked-text growth; secure-mode flush at `MAX_READING`; zero surviving mutants in `core/compose`.

---

## Acceptance Check

1. **Each finding first reproduced by a test failing on the old code; progress file names test and result for every finding**: **Met.** [impl-plans/progress/L1-composition-bugs.md](../../impl-plans/progress/L1-composition-bugs.md#L6-L19) records concrete pre-fix failures for all 7 findings (`LT1`, `LT2`, `LT3`, `LT4`, `LT5`, `LT12`, `LP12`).
2. **After every step displayed segments cover the whole reading from its start without a gap, including live toggles with settled text and scores in either order; random test checks this**: **Met.** `Session.settled_segs`, `segs_cover_prefix`, and `display_segs_valid` ([engine/session.odin](../../engine/session.odin#L906-L942)) enforce contiguous `[0, comp.reading)` coverage with exact reading reconstruction across `apply_pending_model_to_display`, `run_conversion`, `commit_prefix_boundary`, `session_set_live`, and all OOM rollback/fallback paths. Verified by `test_l1_lt1_settled_prefix_preserved_across_live_toggle`, `test_l1_lt2_oom_live_cap_trim_and_rollovers`, `test_l1_random_display_segments_cover_reading` (5,000 steps), and `test_random_100k_keys_reading_preservation` (100,000 keys).
3. **A commit prepares all its output before changing the composition; failure injected at each growth of output and undo buffers keeps composition complete with nothing partial inserted; 127/128/129 bytes tested**: **Met.** Verified in [engine/session_commit.odin](../../engine/session_commit.odin), [engine/session.odin](../../engine/session.odin#L714-L760), [engine/session_keys.odin](../../engine/session_keys.odin#L447-L497), `test_l1_lt2_failed_output_alloc_preserves_composition_and_utf8` (127/128/129B Enter/Commit, 48-rune cap-trim, 129B marked-text growth), and `test_l1_lt2_oom_live_cap_trim_and_rollovers` (live cap-trim headless/staged, `Convert` rollover, sentence-end rollover, `finalize_whole_commit` overflow).
4. **Return, focus loss, and unused modifier keys insert displayed text and only flush pending romaji (after Escape and Backspace with `k`, `ky`, `n`)**: **Met.** Verified in `finalize_whole_commit` ([engine/session_commit.odin](../../engine/session_commit.odin#L171-L361)), `test_l1_lt3_pending_flush_before_commit_preserves_display`, and real-dictionary `konbu-cli` runs (`ねこ Escape k FocusOut` → `ねこk`, `ねこた Backspace k Enter` → `ねこk`, `ねこ Escape n Enter` → `ねこん`, `ねこ Escape k y Cmd+c` → `ねこky`).
5. **Model results from before a pending key, pending Backspace, or reset never change the display; uninterrupted failed round 2 still applies round 1**: **Met.** Verified via `core/compose.pending_edit`, monotonic `gen` across `session_reset` ([engine/session.odin](../../engine/session.odin#L502-L508)), `specs/compose_spec.qnt` (`pending_invalidated_held_witness`, `round2_fail_applies_round1_witness`, `round2_fail_traceTest`), and `test_l1_lt5_stale_model_after_pending_edit_or_reset`.
6. **Refused undo changes neither document, composition, nor pending input in engine and CLI**: **Met.** Verified via `Effect.accepted` in `core/compose.undo_begin`/`undo_done`, [engine/session_keys.odin](../../engine/session_keys.odin#L1233-L1294), [cmd/konbu-cli/main.odin](../../cmd/konbu-cli/main.odin#L73-L100), [imk/session_host.odin](../../imk/session_host.odin#L1902-L1920), `test_l1_lt4_refused_undo_leaves_composition_and_pending_intact`, `test_l1_lt4_cli_undo_leaves_doc_composition_and_pending_intact`, and real-dictionary `konbu-cli` runs (`ね こ Enter い ぬ Undo Enter` → `猫犬`, `a Enter k Undo` → `doc=あ`, `marked=k`).
7. **Return or Space that commits at the length limit is consumed and reports its insertion**: **Met.** Verified in `handle_space_key` ([engine/session_keys.odin](../../engine/session_keys.odin#L920-L934)), `finalize_whole_commit`, `test_l1_lt12_cap_flush_consumes_enter_and_space`, and `imk.test_l1_lp12_controller_live_toggle_and_lt12_cap_flush`.
8. **Switching live conversion off while typing shows kana; behaviour with an open list is defined in design and tested**: **Met.** Documented in [design.md](../design.md#L317-L321), modelled via `Effect.show_raw` and `classic_quiet` / `classic_show_raw_witness` in `core/compose` and `specs/compose_spec.qnt`, wired through `session_set_live` and `imk.session_toggle_live`, and verified in `core/compose`, `engine`, and `imk`.
9. **No theorem, invariant, witness, fault probe, test, threshold or gate removed or weakened; coverage figures do not fall**: **Met.** All existing theorems, invariants, witnesses (now 13 compose witnesses + 2 `LE10` provenance trace tests), fault probes, tests, thresholds, and gates remain intact. `mutants_killed_pct` rose to `99.12%` and `quint_branches_reached_pct` is `100.00%`.

---

## Independent Verification Commands Run

- Conflict & hygiene check: `0` `.main-version` files, `0` merge conflict markers; `.raven/coverage/report.json` and `.raven/workflow/verify.log` strictly postdate all source files.
- `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-quint --fragment=advanced core/compose specs/extracted/compose.qnt`: PASS (`ok specs/extracted/compose.qnt is the extraction of core/compose`).
- `python3 -B vendor/raven/quint-odin/codegen.py check replay/compose/raven.model.json`: PASS (`codegen: 2 files up to date`).
- `mise exec -- quint test specs/compose_spec.qnt`: PASS (`2 passing`: `classic_after_space_traceTest`, `round2_fail_traceTest`).
- Focused Odin unit tests with `-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`:
  - `core/compose`: PASS (`4/4`, `0B` leaked).
  - `cmd/konbu-cli`: PASS (`3/3`, `0B` leaked).
  - `engine` (`test_l1_*` + `test_lp4_*`): PASS (`11/11`, `0B` leaked across 724,533 OOM-injection allocs).
- Disposable `konbu-cli` build against `.raven/konbu.dict` (via `./bin/raven builds run`): PASS on all LT3 (`FocusOut`, `Backspace+Enter`, `n+Enter`, `ky+Cmd+c`) and LT4 (`intervening`, `pending`) sequences.
- Full workflow verification log (`.raven/workflow/verify.log`, exit 0 on all steps): `mise run test` (including `verify:packages`, `verify:safety` 147 files / 0 findings, `imk` debug/ASan/release 43/43 each, `worker` normal/ASan/TSan 11/11 each, `panel` 5/5, `konbu-ui` 5/5 + smoke, `tests/coverage_negative.py` 30/30), `mise run coverage` (633.42s, all gates OK), `mise run dict:build` (deterministic 75.51 MB), `mise run eval:typing` (`323/323` romaji rules, `50/50` exact, non-final changed `0.43%`, real-dict 100k fuzz `passed=true`), and `mise run verify:safety`.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `elapsed_seconds = 633.42`, `failures = []`) and `.raven/workflow/verify.log`:

- **Overall (9 `core/*` packages, 78 procedures, 0 exemptions)**:
  - `core_entries_pct`: `100.00%` (`78/78`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`78/78`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`95/95`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`78/78`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.12%` (`224/226` non-equivalent; `227` counted, `1` equivalent, threshold `>= 80.0%`) — up from `99.08%` in `I1-commit-safety`
  - `equivalent_mutants_pct`: `0.44%` (`1/227`, threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`78/78`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`36/36`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `100.00%` (`302/302`, threshold `>= 95.0%`) — up from `99.31%`
  - `core_lines`: `2,607/40,170` (`6.49%`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 12`, `checked_declarations = 4,062`, `problems = []`
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), `6/6` extractions fresh, `50/50` functional theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`0` equivalent; 1 pre-existing survivor in `dict.find_value`).
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `40/40` procedures mapped (`0` exemptions), `3/3` extractions fresh and natively replayed, `7/7` Apalache model checks passed, `36/36` actions reached, `302/302` branches reached (`100.00%`), `40/40` fault probes passed, `118/119` non-equivalent mutants killed (`118/120` counted, `1` equivalent in `compose.erase`, `1` pre-existing survivor in `fix.revert`).
  - `core/compose` (modified & merged in this slice): `18/18` procedures mapped (`0` exemptions, including `compose.pending_edit -> do_pending_edit`, `compose.cancel_undo -> do_cancel_undo`, `compose.abort_mark -> do_abort_mark`), extraction fresh, Apalache depth `4` `safe` check `ok = true` (post-merge run cached at `2026-12-28T15:52:23Z`, `384.12s`), `13/13` reachability witnesses reached + `2/2` `LE10` provenance trace tests passing, `18/18` actions reached, `132/132` branches reached (`100.00%`), `18/18` fault probes passed, `53/54` mutants killed + `1` genuine no-op equivalent (`compose.erase` `> -> >=`, `0` survived), and 300-trace native replay passed against production Odin code.
- **Assessment**: Formal assurance is complete and stronger than before this slice. All new and merged `core/compose` transitions and effect fields (`pending_edit`, `Effect.show_raw`, `Effect.accepted` on `undo_begin`/`undo_done`, `cancel_undo`, `abort_mark`) are mapped with zero exemptions, freshly extracted, verified by Apalache against non-vacuous safety/contract invariants, witnessed, natively replayed against production code, 100% branch-covered, and kill every non-equivalent sampled mutant.

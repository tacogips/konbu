# Independent Implementation Review: S04-typing

Date: 2026-12-28  
Slice: `S04-typing` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S04-typing.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R4, R6, R9), [design.md](../design.md) (Sections 5.1, 5.3, 5.4, 6, 7.1, 7.2, 7.3, 15, 16), `.raven/workflow/verify.log`, `.raven/coverage/report.json`, `.raven/eval/typing.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Resolution of Previous Review Findings

All five findings from the previous review were independently re-tested and verified in code, unit tests, and live `konbu-cli type` runs:

1. **M1 (Resize guards, settled prefix protection, and pre-resize score invalidation)**: **Resolved.**
   - `handle_horiz_key` (`engine/session_keys.odin:585-645`) treats resize as a no-op when `s.comp.mode == .Empty`, in raw-kana `Edit` (`!s.comp.live || s.comp.escaped`), or when the focused segment lies inside/across `s.settled_end`. Verified live with `konbu-cli type --classic k y o u h a i i Shift+Left` (`mode=Edit marked=きょうはいい`) and `konbu-cli type k y o u h a i i Escape Shift+Left` (`mode=Edit marked=きょうはいい`).
   - On a valid resize, `clear_pending_model(s)` clears any held round-1 candidate, `agg.cancel = true`, `agg.request = false`, and `s.scores_invalid_gen = s.comp.gen` causes `session_scores` (`engine/session_keys.odin:839-841`) to ignore pre-resize scores arriving for that generation. Covered by `test_resize_guards_and_stale_scores` (`engine/session_test.odin:1562-1715`), and both 100k fuzz oracles (`engine/session_test.odin:1388`, `cmd/konbu-eval/typing.odin:775`) are synchronized.

2. **M2 (Round-2 `extra_cands` at 16 candidates & best-of-both-rounds comparison)**: **Resolved.**
   - Added `Session.pending_model_score: i64` (`engine/session.odin:100`) and `rerank_extra_candidates` (`engine/engine.odin:1426-1452`) using `&s.last_cands[0]` for proper-noun margin checking and `candidate_is_admissible` for protected/fixed spans.
   - `session_scores` (`engine/session_keys.odin:851-877`) reranks non-empty `extra_cands` directly against `lp500s` (never dropped when `len(s.last_cands) == 16`) and replaces `s.pending_model_cand` only when `!s.has_pending_model || ch.score > s.pending_model_score`. Covered by `test_round2_extra_cands_full_16_and_best_of_both_rounds` (`engine/session_test.odin:1719-1812`).

3. **M3 (Segment-aligned settled boundary after backspacing into a settled segment)**: **Resolved.**
   - Added `Session.settled_end: u16` (`engine/session.odin:106`), used consistently across `run_conversion`, `try_settle`, `commit_prefix_boundary`, `try_cap_trim`, `apply_pending_model_to_display`, `handle_backspace_key`, `handle_escape_key`, and `handle_horiz_key` (confirmed via repo-wide grep that no production code in `engine/` mixes `s.comp.settled` with `s.settled_end`).
   - `handle_backspace_key` (`engine/session_keys.odin:427-437`) rolls `s.settled_end` back to the last intact settled segment end when shrinking into a settled segment. Covered by `test_backspace_into_settled_then_type_and_score` (`engine/session_test.odin:1816-1944`) for both merged (`きょうい` -> `脅威` -> model `胸囲`) and split (`きょうか` -> unsettled, model `京か`) continuations.

4. **L1 (Preserve unshrunk user-chosen fixed segment on Backspace)**: **Resolved.**
   - `handle_backspace_key` (`engine/session_keys.odin:465-475`) reverts the trailing segment to raw kana only when `shrunk || !sg.fixed`. Verified live with `konbu-cli type h a s i Space 2 k i Backspace Enter` (`final: 派し`) and covered by `test_backspace_trailing_seg_preserves_chosen_fixed_seg` (`engine/session_test.odin:1947-1988`).

5. **L2 (`session_undo_done` in classic mode populates `s.last_cands`)**: **Resolved.**
   - Added `populate_classic_cands` (`engine/session.odin:850-859`), called from `session_undo_done` (`engine/session_keys.odin:807`), `feed_kana_to_compose` (`engine/session_keys.odin:235`), and `commit_prefix_boundary` (`engine/session.odin:841`). Covered by `test_classic_undo_populates_last_cands_for_scores` (`engine/session_test.odin:1992-2043`).

---

## Acceptance Check

1. **`konbu-cli type` prints marked text, inserted text, and final document after each key; live default needs no conversion key**: **Met.**
   - Directly verified `konbu-cli type k y o u h a i i t e n k i d e s u . Enter` -> `final: 今日はいい天気です。` with per-key `mode`, `marked`, `inserted`, and `doc` output, plus stdin streaming, `--classic`, and `Ctrl+Backspace` undo (`cmd/konbu-cli/main.odin:66-174`).

2. **All design 7.1 invariants hold on extracted transitions, all witnesses reachable, replay reaches every action and >= 95 % of branches**: **Met.**
   - Independently verified extraction and replay codegen freshness: `raven-ir check-lean --fragment=advanced core/kana proofs/extracted/Kana.lean`, `raven-ir check-quint --fragment=advanced core/compose specs/extracted/compose.qnt`, and `quint-odin/codegen.py check replay/compose/raven.model.json` all pass.
   - Inspected `specs/compose_spec.qnt` and `replay/compose/main.odin`: all 13 design 7.1 invariants + per-action `transition_contract` hold to Apalache depth 4, all `7/7` witnesses are reached, and the replay driver compares every field of `Compose` (12 fields) and `Effect` (9 fields), reaching `14/14` actions (`100.0%`) and `100/102` branches (`98.04%`).

3. **Randomised test of >= 100,000 keys proves reading conservation and prints seed**: **Met.**
   - Offline synthetic-dict test `test_random_100k_keys_reading_preservation` (`engine/session_test.odin:1145-1503`, `seed=0x5eedc0de20260004`) and real-dict evaluation fuzz `run_real_dict_100k_fuzz` (`cmd/konbu-eval/typing.odin:557-835`, `seed=0x5eedc0de20261004`) both pass 100,000 keys against independent reading oracles and print their seeds.

4. **Every rule of Mozc's romaji table produces its output; pending bytes, `n`, doubled consonants, and backspace within a syllable tested**: **Met.**
   - `verify_mozc_romaji_table` (`cmd/konbu-eval/typing.odin:98-252`) verifies all `323/323` rules compiled into `.raven/konbu.dict` plus multi-step edge cases and intra-syllable backspace (`ky`, `lts`). `cmd/konbu-dict/verify.odin:171-182` enforces `Kana.ValidRules` bounds (`len <= 4096`, `1 <= in_len <= 4`, `carry_len <= 4`). Offline tests in `engine/session_test.odin` and `core/kana/kana_test.odin` cover the same mechanics without downloads.

5. **Named tests for rules of design 7.2 and 7.3 (including live-off rules)**: **Met.**
   - All 30 tests in `engine` pass under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, including named tests for one-kana input, kept surfaces, settling, sentence end, 40/48-kana cap, Escape, Space & Choose, resize + guards/stale scores, classic mode (before/after Space + undo), backspace (within syllable, raw last segment, into settled segment, preserving chosen fixed segment), romaji edge cases, two-round scores (full 16 candidates + best of both rounds + stale/failed round 2), undo, focus loss, secure mode, and Command/Control pass-through.

6. **`mise run eval:typing` reports non-final displayed character changes and passes the 10 % gate**: **Met.**
   - `.raven/eval/typing.json` and `.raven/workflow/verify.log` report `eval/typing.tsv`: `50/50` exact, `1888` keys, `287/7026` non-final displayed characters changed (`4.08%`, gate `<= 10%`: PASS, target `<= 5%`: met), `0` reading mismatches, `0` protected span changes, `0` `path_ok` failures. Informational `eval/mozc.tsv` live stability (`15.62%`, `626/4008`) is reported honestly.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (generated `2026-12-28 05:01:43`, after all source edits) and `.raven/workflow/verify.log`:

- **Overall (all 8 `core/*` packages, `59` procedures, `0` exemptions)**:
  - `core_entries_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`59/59`, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`71/71`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.41%` (`169/170` counted, `0` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.00%` (threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`59/59`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`21/21`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.68%` (`150/152`, threshold `>= 95.0%`)
  - `core_lines`: `2072/23137` (`8.96%`)
- **Lean (`6` packages total: `38/38` procs, `50/50` theorems, `38/38` `no_fault`, `106/107` mutants killed `99.07%`)**:
  - S04-relevant packages: `core/kana` (`5/5` procs, `7/7` thms, `5/5` `no_fault`, `15/15` mutants, `fresh=true`), `core/segs` (`5/5` procs, `5/5` thms, `5/5` `no_fault`, `15/15` mutants, `fresh=true`), `core/text` (`7/7` procs, `9/9` thms, `7/7` `no_fault`, `21/21` mutants, `fresh=true`), `core/rank` (`4/4` procs, `5/5` thms, `4/4` `no_fault`, `8/8` mutants, `fresh=true`).
  - Baseline packages preserved: `core/lattice` (`9/9` procs, `11/11` thms, `9/9` `no_fault`, `26/26` mutants), `core/dict` (`8/8` procs, `13/13` thms, `8/8` `no_fault`, `21/22` mutants).
  - Audited `proofs/KanaProofs.lean`: theorems prove non-vacuous functional specs (`match_spec`, `step_single_spec`, `step_spec`, `step_progress`, `flush_spec`, `flush_empty`, `erase_spec`) and fault-freedom (`*_ok` with witnesses) over the extracted `Kana` definitions, with 100% mutant kill rate (`15/15`).
- **Quint (`2` packages total: `21/21` procs, `21/21` actions `100.0%`, `150/152` branches `98.68%`, `21/21` probes, `63/63` mutants killed `100.0%`)**:
  - S04-relevant package: `core/compose` (`14/14` procs, Apalache depth `4`, `apalache_ok=true`, `7/7` witnesses reached, `14/14` actions, `100/102` branches `98.04%` [missed: `choose` `compose.odin:197` `if_false`, `trim` `compose.odin:329` `if_true`], `14/14` fault probes passed, `42/42` mutants killed `100.0%`, `fresh=true`).
  - Baseline package preserved: `core/request` (`7/7` procs, depth `7`, `3/3` witnesses, `7/7` actions, `50/50` branches, `7/7` probes, `21/21` mutants).
- **Thresholds & Tooling**:
  - `coverage/thresholds.json` matches design 15.2 with no weakened thresholds.
  - `scripts/coverage.py` optimization (removing redundant second `audit_axioms.py axioms` after `raven-lean olean` already runs `-DwarningAsError=true` and `audit_axioms.py defs`, plus parallel compilation and 900s timeouts) does not weaken verification; all `21/21` negative tests in `tests/coverage_negative.py` pass in `.raven/workflow/verify.log`.

---

## Verification Hygiene & Safety Check

- `.raven/workflow/verify.log` (`2026-12-28 05:02:08`) records clean exit `0` for `mise run test`, `mise run coverage`, `mise run dict:build`, and `mise run eval:typing`, including `verify:packages` (Darwin imports checked in 77 production files), `verify:safety` (`odin safety: 105 files, 0 findings`), fatal bad-memory tracking across all Odin suites, and 21/21 `tests/coverage_negative.py` cases.
- All source edits predate `.raven/coverage/report.json` (`05:01:43`), `.raven/eval/typing.json` (`05:02:08`), and `.raven/workflow/verify.log` (`05:02:08`). No `.main-version` files remain.

---

## Findings

None.

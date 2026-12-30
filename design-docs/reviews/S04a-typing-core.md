# Independent Implementation Review: S04a-typing-core

Date: 2026-12-27  
Slice: `S04a-typing-core` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S04a-typing-core.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R4, R6, R9), [design.md](../design.md) (Sections 3, 5.1, 5.4, 7.1, 7.2, 7.3, 15), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved** — 0 high, 0 medium, 0 low findings.

---

## Resolution of Prior Review Findings

- **Prior M1 (`core/kana.step` prefix-rule carry and multi-byte backtrack)**: Fixed in `core/kana/kana.odin:189-274`, `core/kana/kana_test.odin:287-358`, `proofs/extracted/Kana.lean`, and `proofs/KanaProofs.lean`.
  - When `m.matched > 0` and `m.matched < buf_len` with `r.carry_len > 0` or `rem_prefix > 0`, `step` now concatenates `r.carry` and `buf[m.matched..<buf_len - 1]` into `raw[0..<out_len]`, matches `tbuf = raw[0..<out_len] ++ [b]` against `rules` (waiting when `tm.has_longer && tlen <= MAX_PENDING`, firing `second = .Rule` with `r2.carry` when `tm.matched == tlen`), and otherwise emits `second = .Raw(raw)` and processes `b` via `step_single(b, rules)` into `third` and `next` (with `Step_Result` extended to three `Emit` slots so no emission is dropped).
  - Unit tests in `core/kana/kana_test.odin` (`test_prefix_carry_and_multibyte_backtrack`) now verify `wwa` -> `っわ`, `wwwa` -> `wっわ`, `wwha` -> `っうぁ`, `wwka` -> `っwか`, `ww.` -> `っw。`, `nyka` -> `んyか`, `ny.` -> `んy。`, and `nyya` -> `んっや`.
  - `proofs/extracted/Kana.lean` and `proofs/KanaProofs.lean` (`specStepTail`, `step_tail_spec`, `step_prefix_rest_spec`, `step_spec`, `step_progress`, `step_ok`) were updated and pass both `mise run coverage` and independent axiom audit.
- **Prior L1 (`specs/compose_spec.qnt` `do_space` ghost flag)**: Fixed at `specs/compose_spec.qnt:219` (`applied_this_gen' = (applied_this_gen or (ok and r.ret.apply))`).

---

## Acceptance Check

1. **`core/compose` invariants, witnesses, and replay (design 7.1)**: **Met.**
   - All 14 transitions (`type_kana`, `erase`, `enter`, `space`, `choose`, `escape`, `finish`, `settle`, `trim`, `scores`, `undo_begin`, `undo_done`, `set_secure`, `set_live`) are implemented in `core/compose/compose.odin`, freshly extracted to `specs/extracted/compose.qnt` (independently verified via `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-quint --fragment=advanced core/compose specs/extracted/compose.qnt`), and checked in `specs/compose_spec.qnt`.
   - All 13 invariants of design 7.1 (`no_fault`, `no_text_lost`, `stale_ignored`, `revised_once`, `held_resolved`, `choice_frozen`, `classic_quiet`, `settled_prefix`, `empty_is_empty`, `secure_silent`, `request_current`, `undo_once`, `bounded`) plus independent per-action `transition_contract` hold under Apalache (depth 4 from 6 genuinely reachable initial states covering live/classic `Empty`, `MAX_GEN` wraparound, `undo`, and held round-1 states in classic `Edit` and `Convert`).
   - All 7 required reachability witnesses (`restored_commit_witness`, `stale_ignored_witness`, `trim_commit_witness`, `choice_witness`, `round2_fail_applies_round1_witness`, `classic_before_space_witness`, `classic_after_space_witness`) are reached.
   - Native replay in `replay/compose/` uses up-to-date generated decoders (independently verified via `./bin/raven-quint check-codegen replay/compose/raven.model.json`), runs compiled `konbu:core/compose`, compares all 12 `Compose` fields and all 9 `Effect` fields, reaches `14/14` actions (`100.0%`) and `100/102` branch outcomes (`98.04%`, threshold `>= 95.0%`).
   - Adding `settle(boundary)` to design 7.1 and `core/compose` allows `settled` to advance monotonically rather than remaining permanently 0.

2. **`core/kana` Lean theorems and no-fault theorems (design 5.4)**: **Met.**
   - `proofs/extracted/Kana.lean` is a fresh extraction of `core/kana` (independently verified via `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced core/kana proofs/extracted/Kana.lean`).
   - `proofs/KanaProofs.lean` proves `Kana.step_progress`, `Kana.flush_empty`, functional specs (`match_spec`, `step_single_spec`, `step_spec`, `flush_spec`, `erase_spec`), and all 5 `*_ok` no-fault theorems with matching precondition witnesses (`ValidState s`, `ValidRules rules`), matching all 5 procedures reported by `./bin/raven-ir obligations --fragment=advanced core/kana`.
   - Independent axiom audit (`LEAN_PATH=.raven/coverage/olean python3 -B lean-odin/audit_axioms.py axioms proofs/KanaProofs.lean`) passed: `270` declarations, `235` theorems, only `propext`/`Classical.choice`/`Quot.sound`, 0 `sorry`.

3. **Small-table unit tests for pending bytes, `n`, doubled consonants, and backspace within a syllable**: **Met.**
   - `core/kana/kana_test.odin` (6 tests, all passing in `.raven/workflow/verify.log`) exercises 1–4 byte pending rules (`ltsu`, `kya`, `shi`, `tsu`), syllabic `n` (`kantann`, `konya`, `kon'ya`, `hon`, `hon.`, `hon1`, `kaky`), doubled consonants (both explicit carry `tt` and built-in `kk`/`kkk`), `erase` within a syllable (`ky` -> `k` + `a`, `lts` -> `lt` + `u`, empty erase), longest-match precedence (`ab` vs `abc`), raw pass-through (`123A!`), and prefix-rule carry / multi-byte backtrack (`wwa`, `wwwa`, `wwha`, `wwka`, `ww.`, `nyka`, `ny.`, `nyya`). Full Mozc table testing stays in `S04-typing` per slice scope.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **Overall metrics (all 5 `core/*` packages)**:
  - `core_entries_pct`: `100.00%` (`41/41`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`41/41`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`50/50`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`41/41`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.17%` (`120/121` counted, `0` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.00%` (threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`41/41`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`21/21`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.68%` (`150/152`, threshold `>= 95.0%`)
  - `core_lines`: `1291/10823` (`11.93%`)
- **Lean (`core/kana`, added in S04a)**:
  - `5/5` procedures mapped (`match`, `step_single`, `step`, `flush`, `erase`), `0` exemptions, `fresh = true`.
  - `7/7` functional/design theorems passed; `5/5` `no_fault` obligations covered with matching precondition witnesses (`ValidState s`, `ValidRules rules`).
  - `15/15` counted mutants killed (`100.00%`, `0` survived, `0` equivalent).
- **Quint (`core/compose`, added in S04a)**:
  - `14/14` procedures mapped, `0` exemptions, `fresh = true`.
  - Apalache depth `4` (`apalache_ok = true`), `14/14` actions reached (`100.00%`), `100/102` branches reached (`98.04%`; missed: `choose` `compose.odin:197` `if_false`, `trim` `compose.odin:329` `if_true` — both exercised by unit tests), `7/7` witnesses reached, `14/14` fault probes passed, `42/42` mutants killed (`100.00%`, `0` survived, `0` equivalent).
- **Baselines preserved**: `core/text` (`7/7` procs, `9/9` thms, `7/7` `no_fault`, `21/21` mutants), `core/dict` (`8/8` procs, `13/13` thms, `8/8` `no_fault`, `21/22` mutants), `core/request` (`7/7` procs, depth `7`, `7/7` actions, `50/50` branches, `3/3` witnesses, `7/7` probes, `21/21` mutants).
- **Thresholds & tooling check**:
  - `coverage/thresholds.json` is unchanged and matches design 15.2.
  - `resolveProc` in `scripts/coverage.py:231-237` (falling back from `ns.proc` to `ns.u_proc` only when `ns.proc` is absent in the Lean environment, to handle Lean-keyword mangling of `kana.match` -> `Kana.u_match`) preserves all checks; all `21/21` negative tests in `tests/coverage_negative.py` pass in `.raven/workflow/verify.log`.
- **Assessment**: Coverage is complete (`100%` mapped, `0` exemptions, `100%` obligations), non-vacuous (`100%` mutants killed in both `core/kana` and `core/compose`), and freshly tied to production Odin via extraction and native replay.

---

## Correctness, Safety & Merge Hygiene Check

- **Verification gates**: `.raven/workflow/verify.log` shows `mise run test` (exit `0`), `mise run coverage` (exit `0`), `mise run verify:packages` (exit `0`, Darwin imports checked in 47 production files, all 5 `core/*` packages mutually isolated), and `mise run verify:safety` (exit `0`, `62 files, 0 findings`, `odin check -vet-nil-deref -vet-uninitialized -vet-atomic-access` clean).
- **Timestamps & merge hygiene**: No `.main-version` files exist; all source, spec, proof, and replay files predate `.raven/coverage/report.json` (`2026-12-27 23:50:48`) and `.raven/workflow/verify.log` (`2026-12-27 23:50:54`).
- **Correctness**: `core/kana` handles longest-match, carry/prefix backtracking without dropping emissions, doubled consonants, syllabic `n`, `flush`, and `erase` with no lost/duplicated bytes and pure value-type memory safety (zero allocations). `core/compose` enforces no lost text, stale/duplicate/late/failed score handling, two-round `held` fallback, classic pre-/post-Space application, two-step Escape, one-shot undo, `MAX_READING` clamping, `MAX_GEN` wraparound, and secure input.

---

## Findings

None.

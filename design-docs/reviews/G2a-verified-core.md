# Independent Implementation Review: G2a-verified-core

Date: 2026-12-29  
Slice: `G2a-verified-core` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/G2a-verified-core.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R3, R9, R10), [design.md](../design.md) (Sections 3, 5.1, 5.4, 5.5, 6, 15.1), `.raven/genmai-source/new/engine/{reading_verify,long_convert,model_rank,engine}.odin`, `.raven/genmai-source/{README,notes}.md`, `.raven/workflow/verify.log` (`2026-12-29 11:08:27`), `.raven/coverage/report.json` (`2026-12-29 11:08:17`).

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

Every acceptance criterion of `G2a-verified-core`, the formal verification and mutant-killing gates, the parity check against `.raven/genmai-source` (including the Round 8 `ぶんの` fraction repair), package boundary checks, and static safety checks are met by real behaviour and proved code.

---

## Code, Safety, and Proof Verification

- **`core/rank` ([core/rank/rank.odin](../../core/rank/rank.odin), [proofs/RankProofs.lean](../../proofs/RankProofs.lean))**:
  - Constants `DEFAULT_CONTEXT_DICT_WEIGHT = 0`, `DEFAULT_BEAM_DICT_PENALTY = 1500`, `INF_DICT_COST = 1_000_000_000` (matching `core/lattice.INF_COST`), `ROUND2_MIN_REMAINING_MS = 25`, `BEAM_MIN_REMAINING_MS = 60`, `PROB_SCALE = 1_000_000`, and `DEFAULT_BEAM_MASS_THRESHOLD_PPM = 800_000` match `.raven/genmai-source/new/engine/model_rank.odin` (Round 19) with inline rationale.
  - `effective_dict_weight`, `beam_candidate_cost`, `any_exact_argmax`, and `should_run_generation` are pure `@(raven_checked)` procedures with zero allocations and `u64` accumulation (`<= 16 * 10^6`) free of overflow.
  - `Rank.effective_dict_weight_spec`, `beam_candidate_cost_spec`, `any_exact_argmax_spec`, and `should_run_generation_spec` prove exact functional specs; all four `no_fault` theorems (and witnesses where conditional) hold cleanly.
- **`core/segs` ([core/segs/segs.odin](../../core/segs/segs.odin), [proofs/SegsProofs.lean](../../proofs/SegsProofs.lean))**:
  - `UNPUNCTUATED_LOOKAHEAD = 8`, `MAX_LONG_RUNES = 1_048_576`, and all 7 new `@(raven_checked)` procedures (`is_protected_codepoint`, `is_sentence_end_codepoint`, `is_closing_quote_codepoint`, `is_clause_punct_codepoint`, `is_safe_chunk_cut`, `find_punctuation_cut`, `choose_segment_cut`) match `.raven/genmai-source/new/engine/long_convert.odin` and `engine/translit.odin`'s `is_protected_rune` (`0x21..=0x7E`). All Unicode codepoint hex constants were independently verified exact.
  - `Segs.find_punctuation_cut_spec` and `Segs.choose_segment_cut_progress_safe` prove strict progress (`pos < cut <= min(len, pos + max_len)`) and protected-span safety (`specSafeCut`) whenever any safe cut exists in `(pos, pos + max_len]`, plus all `no_fault` theorems and witnesses.
- **`core/verify` ([core/verify/chars.odin](../../core/verify/chars.odin), [core/verify/numeral_tables.odin](../../core/verify/numeral_tables.odin), [core/verify/verify.odin](../../core/verify/verify.odin), [proofs/VerifyProofs.lean](../../proofs/VerifyProofs.lean))**:
  - 17 `@(raven_checked)` procedures with zero dictionary I/O (dictionary readings passed in as plain-data `dict_readings: []u32` and `dict_entries: []Dict_Entry`) and zero allocations.
  - Independently decoded all 77 `LIT_*` packed `u64` literals in `numeral_tables.odin` and checked every `advance_lit` call length and every Unicode codepoint table in `chars.odin` and `verify.odin`: `0` errors.
  - Confirmed 64-rune reading boundary (`Mask.lo` bits `0..63` plus `Mask.hi` for position `64`) and 128-rune surface boundary (`dp: [129]Mask`) have no off-by-one errors across `advance_lit`, `match_dict_entry`, `match_group_9999`, `match_japanese_integer`, and `verify_reading`.
  - Confirmed Round 8 fraction repair: `verify_reading` passes `dig_len = 0` to `match_japanese_integer` for both denominator and numerator in `ぶんの` fractions, proven by `Verify.match_japanese_integer_positional_only` and `ValidPart` in `VerifyProofs.lean`.
  - `Verify.verify_reading_spec` and `Verify.verify_reading_sound` prove that every accepted surface has valid codepoints (`specValidSurfaceCodepoint`), keeps every maximal protected ASCII span verbatim in order (`specProtectedSpans`), and decomposes inductively (`Decomp`) into `ValidPart`s whose readings cover `reading[0..m)`.
  - Audited `RankProofs.lean`, `SegsProofs.lean`, and `VerifyProofs.lean` for forbidden Lean constructs (`sorry`, `admit`, `axiom`, `unsafe`, `native_decide`, `partial`): none present.
- **Retry fix in [imk/model_host_darwin_test.odin](../../imk/model_host_darwin_test.odin)**:
  - Aligns `test_s08_stale_late_failed_round2_closed_and_three_failures` with the `1000 ms` mock deadline already used by the file's other `Round2_Succeeds` tests and distinguishes Round 2 by `"箸置"` candidate prefix instead of `call_num == 1`, fixing an under-load test race without weakening any assertion.
- **Package boundaries and safety**:
  - `core/verify` is registered as a portable core package with pooled test group `verify` in [scripts/packages.json](../../scripts/packages.json) and checked by `verify:safety` in [mise.toml](../../mise.toml).
  - `engine/`, `model/`, and `dictfile/` were left untouched as specified (wired in `G2-verified-conversion`).

---

## Acceptance Check

1. **Pure core reading verifier with Lean soundness, protected spans, no-fault proofs, plain-data dictionary readings, and Round 8 fraction repair**: **Met.**
   - Verified in `core/verify/{chars,numeral_tables,verify}.odin`, `proofs/VerifyProofs.lean`, `coverage/map.json`, and `core/verify/verify_test.odin` (`2/2` tests pass via `scripts/odin-build.py test core/verify`).
   - Verified extraction freshness: `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced core/verify proofs/extracted/Verify.lean` -> `ok`.
2. **Pure core long-text chunk boundary selection with progress, limit, and protected-span proofs**: **Met.**
   - Verified in `core/segs/segs.odin`, `proofs/SegsProofs.lean`, and `core/segs/segs_test.odin` (`5/5` tests pass via `scripts/odin-build.py test core/segs`).
   - Verified extraction freshness: `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced core/segs proofs/extracted/Segs.lean` -> `ok`.
3. **Pure core generation-gating and context-aware dictionary weight decision with proofs and documented source constants**: **Met.**
   - Verified in `core/rank/rank.odin`, `proofs/RankProofs.lean`, and `core/rank/rank_test.odin` (`5/5` tests pass via `scripts/odin-build.py test core/rank`).
   - Verified extraction freshness: `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced core/rank proofs/extracted/Rank.lean` -> `ok`.
4. **Parity against `.raven/genmai-source` on `eval/` rows and at least 200 generated right/wrong pairs**: **Met.**
   - `core/verify/verify_test.odin` exercises 220+ synthetic right and wrong pairs in `mise run test`.
   - Independently compiled and ran a scratch parity harness against `.raven/konbu.dict` comparing `core/verify.verify_reading` (fed via `dictfile.View` reverse lookup, `single_kanji`, `々`, and `symbols` extras) against `.raven/genmai-source/new/engine/reading_verify.odin` across all 1,242 eval pairs (621 rows of `eval/{mozc,context,mixed,names,short}.tsv` plus 621 wrong perturbations) and 84 synthetic edge-case pairs (including 64-rune reading boundary, rendaku, sokuonbin, `single_kanji`, `々`, `symbols`, numerals, dates, counters, decimals, fractions, kanji numerals, and protected spans):
     - `total=1326 (eval=1242, synth=84), agreed=1318 (true=673, false=645), r8_repaired=8, unexpected=0, max_entries=72/4096, max_readings=186/65536, overflow_e=0, overflow_r=0`.
     - Every difference (`8/8`) is the exact Round 8 `ぶんの` fraction repair (`genmai-source=true`, `core/verify=false`).
5. **No row, word, or constant from AJIMEE-Bench or AFH-400**: **Met.**
   - Verified zero references or leaked strings across `core/`, `proofs/`, `coverage/`, `scripts/packages.json`, and `mise.toml`.
6. **No theorem, invariant, witness, fault probe, test, threshold, or gate removed or weakened, and coverage figures do not fall**: **Met.**
   - `.raven/workflow/verify.log` (`2026-12-29 11:08:27`) and `.raven/coverage/report.json` (`2026-12-29 11:08:17`) are strictly newer than all modified files (`latest = 2026-12-29 10:01:19`), with all suites (`mise run test`, `mise run coverage`, `mise run verify:packages`, `mise run verify:safety`) exiting `0`.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`2026-12-29 11:08:17`, `passed = true`, `failures = []`):

- **Overall metrics (10 `core/*` packages, 107 procedures, +28 new procedures in G2a)**:
  - `core_entries_pct`: `100.00%` (`107/107`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`107/107`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`127/127`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`107/107`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.36%` (`310/312` non-equivalent, `313` counted, `1` equivalent = `0.32%`, up from `99.13%`; threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (`107/107`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`37/37`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `100.00%` (`310/310`, threshold `>= 95.0%`)
  - `lean_audit`: `ok = true` (`14` modules, `6446` declarations, `0` problems)
  - `core_lines`: `4085/52249` (`7.82%`, up from `5.34%`).
- **Lean (7 packages, 66/66 procs mapped, 0 exemptions, 81/81 functional theorems, 66/66 `no_fault` obligations, 189/190 mutants killed = 99.47%)**:
  - **`core/rank` (extended in G2a, +4 procs)**: `8/8` procs, `9/9` theorems, `8/8` `no_fault`, `19/19` mutants killed (`19` functional_killed, `0` equivalent, `0` survived), `fresh = true`.
  - **`core/segs` (extended in G2a, +7 procs)**: `12/12` procs, `13/13` theorems, `12/12` `no_fault`, `36/36` mutants killed (`36` functional_killed, `0` equivalent, `0` survived), `fresh = true`.
  - **`core/verify` (new in G2a, +17 procs)**: `17/17` procs, `19/19` theorems, `17/17` `no_fault`, `51/51` mutants killed (`51` functional_killed, `0` equivalent, `0` survived), `fresh = true`.
  - Unchanged Lean packages: `core/dict` (`8/8`, `13/13`, `21/22`), `core/kana` (`5/5`, `7/7`, `15/15`), `core/lattice` (`9/9`, `11/11`, `26/26`), `core/text` (`7/7`, `9/9`, `21/21`) — all `fresh = true`.
- **Quint (3 packages, unchanged in G2a)**: `41/41` procs mapped (`0` exemptions), `37/37` actions (`100%`), `310/310` branches (`100%`), `41/41` fault probes, `26/26` witnesses, `121/122` non-equivalent mutants killed (`1` equivalent in `compose.erase`), all Apalache checks OK and extractions fresh (`core/compose` depth 4, `core/fix` depth 4 across 5 modules/inits, `core/request` depth 7).
- **Assessment**: All 28 new core procedures are freshly extracted by `raven-ir`, mapped with `0` exemptions, backed by non-vacuous functional and `no_fault` theorems audited with zero custom axioms (`6446` declarations), and kill `100%` (`83/83`) of their deterministic mutations via functional theorems. No existing Lean or Quint coverage metric regressed.

---

## Findings

None.

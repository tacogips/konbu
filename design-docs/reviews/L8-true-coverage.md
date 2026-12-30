# Independent Implementation Review: L8-true-coverage

Date: 2026-12-28  
Slice: `L8-true-coverage` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/L8-true-coverage.md))  
Reviewed against: [requirements.md](../requirements.md) (R9, R10), [design.md](../design.md) (Sections 4.2, 5.1, 5.4, 7.1, 15), [evidence.md](astra-6.3-logic/evidence.md) (`LE2`, `LE4`, `LE7`, `LE8`, `LE9`, `LE10`), [typing.md](astra-6.3-logic/typing.md) (`LT15`), [measurements.md](../measurements.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 3 low findings.

---

## Acceptance Check

1. **Each finding is first reproduced by a test that fails on the old code; progress file names test and result for every finding**: **Met.**
   - [impl-plans/progress/L8-true-coverage.md](../../impl-plans/progress/L8-true-coverage.md#L7-L19) documents the pre-fix reproducing test and observed failure on unmodified code for all seven findings (`LE2`, `LE4`, `LE7`, `LE8`, `LE9`, `LE10`, `LT15`).

2. **Mutants count as killed only with an identified violation or real failure of the unchanged proof; signals, timeouts, and missing tools fail the run and are never cached; old cache ignored and fresh figures compared with `169 / 170` in `design-docs/measurements.md` (`LE2`)**: **Met.**
   - [scripts/coverage.py](../../scripts/coverage.py#L244-L341) adds `verify_apalache_mutant_result` and `verify_lean_mutant_result`. Quint simulation mutants require positive `verify_quint_invariant_violated` evidence (`[violation] Found an issue`, `error: Invariant violated`, and `❌ <invariant>`). Apalache fallback mutants require `[violation] Found an issue`, `error: found a counterexample`, and `❌ <invariant>` for `"killed"`, and `NoError` + `[ok] No violation found` for `"survived"`. Lean mutants require `<proof>.lean:<line>:<col>: error...` diagnostics in allowed proof files (rejecting crashes, timeouts, start failures, infrastructure/missing-import errors, and diagnostic-free exits as `"error"`).
   - [scripts/coverage.py](../../scripts/coverage.py#L1596-L1703) wraps `raven-ir`, `raven-lean`, `quint`, and `raven-quint` calls in `evaluate_mutant` with `run_cmd_safe`; [scripts/coverage.py](../../scripts/coverage.py#L2595-L2696) uses `MUTANT_CACHE_SCHEMA_VERSION = 2` (ignoring legacy flat caches), never caches `"error"` results, fails coverage on any tool error, and writes valid entries atomically. Confirmed `.raven/coverage/mutant_cache.json` has `schema_version = 2` with `0` error entries.
   - [design-docs/measurements.md](../../design-docs/measurements.md#L313-L332) records the fresh `schema_version = 2` run and explicitly compares against `169 / 170` (`169 / 170 = 99.41%` on the original 8 packages, `213 / 215` across 9 packages pre-`I1` merge; post-`I1` merge `.raven/coverage/report.json` shows `215 / 217 = 99.08%` non-equivalent with `1` equivalent mutant in `compose.settle`).
   - Independently verified via `test_26_le2_crashed_and_failed_mutant_checkers` in [tests/coverage_negative.py](../../tests/coverage_negative.py#L1083-L1217) (PASS).

3. **A mapped theorem holding for every implementation (e.g. `f x = f x`) is rejected even when a separate safety proof kills mutants; all mapped theorems of today are checked (`LE4`)**: **Met.**
   - [scripts/coverage.py](../../scripts/coverage.py#L955-L1007) adds `isTautologicalForTarget` to generated `CheckAll.lean`, replacing the extracted procedure constant with an opaque local `fAbs` and rejecting `True`, definitionally reflexive `Eq`/`Iff`/`HEq`, trivial `∃ y, f x = y`, and conclusions restating a hypothesis.
   - [scripts/coverage.py](../../scripts/coverage.py#L1052-L1093) exports `decl_ranges` and per-procedure `functional_cone` (transitive user-module dependencies of mapped functional theorems); `verify_lean_mutant_result` maps Lean error line numbers to enclosing declarations and Step 7 ([scripts/coverage.py](../../scripts/coverage.py#L2721-L2728)) requires at least one functional-cone kill (`proc_func_killed >= 1`) per Lean-mapped procedure while retaining independent safety-proof mutation results.
   - All `50 / 50` mapped Lean theorems across `38 / 38` Lean procedures pass; `.raven/coverage/report.json` confirms `106 / 106` Lean kills are `functional_killed = true`.
   - Independently verified via `test_27_le4_reflexive_theorem_with_valid_no_fault` in [tests/coverage_negative.py](../../tests/coverage_negative.py#L1219-L1294), which tests both reflexive `inc x = inc x := rfl` and non-`rfl` tautology `(inc x = .ok 0) ∨ (inc x ≠ .ok 0) := Classical.em _` alongside valid `inc_ok` + `inc_ok_witness` (PASS).

4. **Every production file below `core/` is in the inventory; nested, loose, or empty layouts fail (`LE7`)**: **Met.**
   - Step 1 ([scripts/coverage.py](../../scripts/coverage.py#L1732-L1793)) walks `core/` recursively, explicitly failing loose root-level production `.odin` files, nested packages (`core/a/b/...`, also enumerating unmapped procedures inside), empty package directories, and empty procedure inventories.
   - [tools/odin_scan/main.odin](../../tools/odin_scan/main.odin#L755-L838) reports `core_files` in `stats`, and [scripts/coverage.py](../../scripts/coverage.py#L2749-L2754) cross-checks `stats["core_files"]` against Step 1's inventoried files (`9` production files in `.raven/coverage/report.json`).
   - Independently verified via `test_28_le7_nested_loose_and_empty_core_layouts` in [tests/coverage_negative.py](../../tests/coverage_negative.py#L1296-L1343) (PASS).

5. **Parity refuses short, long, or missing records, on either side or on both (`LE9`)**: **Met.**
   - [scripts/parity.py](../../scripts/parity.py#L135-L256) hardens `load_eval_bin` (exact 8-byte header, non-empty in-range token sequence, in-range `argmax_id`, exact `4 * expected_vocab_size` logit bytes, non-empty record list, exact `expected_prompts`) and `compare_eval` (non-empty lists, exact record and logit vector counts against `expected_prompts` and `expected_vocab_size`, in-range `argmax_id`), wired with `expected_prompts=len(prompts)` and `expected_vocab_size=VOCAB_SIZE` in `run_model_parity` ([scripts/parity.py](../../scripts/parity.py#L444-L453)).
   - Independently verified via `tests/test_parity.py` (`7 / 7` OK), direct checks confirming extra trailing bytes, extra records, and over-length logit vectors are rejected, and `mise run model:parity all` in `.raven/workflow/verify.log` (`200 / 200` prompts, `0` mismatches for both `zenz-v3.5-xsmall` and `nagamochi-v1-stage2`).

6. **Witnesses for model result after Space and failed second round require normal start, issued request, Space / round-1, and matching result in order (`LE10`)**: **Met.**
   - [specs/compose_spec.qnt](../../specs/compose_spec.qnt#L76-L81) adds `normal_start` (`k in {0, 1}`), `req_issued_gen`, `space_converted_gen`, and `round2_requested_gen` while preserving all 6 initial states `Init(0..5)` for invariant verification.
   - `classic_post` ([specs/compose_spec.qnt](../../specs/compose_spec.qnt#L469)) requires `normal_start`, `g == st.gen != 0`, `req_issued_gen == g`, `space_converted_gen == g` (set only by `do_space` in classic `Mode_Edit` when `req_issued_gen == st.gen` and `not(r.ret.apply)`), and `r.ret.apply`.
   - `r2_fail_applied` ([specs/compose_spec.qnt](../../specs/compose_spec.qnt#L468)) requires `normal_start`, `st.held`, `not(ok_flag)`, `g == st.gen != 0`, `req_issued_gen == g`, `round2_requested_gen == g` (set only by round-1 `apply_scores` with `r.ret.second and r.st.held`), and `r.ret.apply`.
   - Deterministic runs `classic_after_space_traceTest` and `round2_fail_traceTest` pass in `quint test`; `replay/compose` codegen is up to date; `test_29_le10_compose_witness_provenance` confirms `do_scores`-only cannot violate either witness while full simulation reaches both (PASS).

7. **Dictionary build and verification refuse penalties > 32767 and over-limit romaji outputs; no accepted dictionary can swallow a key; pinned dictionary builds to identical bytes (`LE8`, `LT15`)**: **Met.**
   - [dictfile/format.odin](../../dictfile/format.odin#L17-L22) exports `MAX_PENALTY` (`32767`), `MAX_ROMAJI_RULES` (`4096`), `MAX_ROMAJI_IN_BYTES` (`4`), `MAX_ROMAJI_CARRY_BYTES` (`4`), `MAX_ROMAJI_OUT_BYTES` (`12`), and `MAX_KANA_EMIT_BYTES` (`32`), cross-checked via compile-time `#assert`s in [engine/engine.odin](../../engine/engine.odin#L21) and [engine/session.odin](../../engine/session.odin#L320-L324).
   - Exhaustive path audit of [core/kana/kana.odin](../../core/kana/kana.odin) confirms worst-case `kana.step` emission is `Rule(<=12) + Raw(carry<=4 + rem_prefix<=3) + Rule(<=12) = 31 <= 32` bytes (`kana.flush <= 16` bytes), so no verified dictionary can overflow `MAX_KANA_EMIT_BYTES` or swallow a key.
   - Both [cmd/konbu-dict/builder.odin](../../cmd/konbu-dict/builder.odin#L359) / [builder.odin](../../cmd/konbu-dict/builder.odin#L764-L772) and [cmd/konbu-dict/verify.odin](../../cmd/konbu-dict/verify.odin#L158-L201) independently enforce `penalty <= 32767` and romaji rule bounds (count, input/output/carry length, UTF-8 validity).
   - [engine/session.odin](../../engine/session.odin#L328-L399) and [engine/session_keys.odin](../../engine/session_keys.odin#L271-L275), [L424-L428](../../engine/session_keys.odin#L424-L428), [L462-L467](../../engine/session_keys.odin#L462-L467) report unpack failure via `Error.Bad_Romaji` without mutating `kana.State`.
   - Independently verified via `odin test cmd/konbu-dict` (`5 / 5` OK) and `odin test engine` (`test_kana_emit_overflow_not_swallowed_lt15` OK, `0B` leaked).
   - `.raven/konbu.dict` builds deterministically (`cmp` pass, `verify ok`, `check-source ok`) to `75,513,856` bytes, SHA-256 `f387926c82592ccedcad7caee58a9edc58aefe4f7ef2a3297bbd0068f6a88bca`, identical to the pinned dictionary.

8. **No theorem, invariant, witness, fault probe, test, threshold, or gate removed or weakened; coverage figures do not fall (or stricter-check changes are reported with thresholds intact)**: **Met.**
   - [coverage/thresholds.json](../../coverage/thresholds.json) is unchanged. No proofs, invariants, witnesses, fault probes, tests, or gates were weakened. The 1-branch simulation sampling difference in `core/compose` (`115 / 118` vs `116 / 118` in `I1`, `98.96%` vs `99.31%`, threshold `>= 95.0%`) stems from rebalancing `action step` for the stricter LE10 provenance witnesses and is transparently reported in `.raven/coverage/report.json` and `impl-plans/progress/L8-true-coverage.md` (noted as Low finding L1 below).

---

## Independent Verification Commands Run

- `python3 -B vendor/raven/quint-odin/codegen.py check replay/compose/raven.model.json && ./bin/raven-quint check specs/compose_spec.qnt && quint test --main compose_spec specs/compose_spec.qnt --backend rust --seed 42 && python3 -B tests/test_parity.py -v`: **PASS** (exit 0; codegen up to date, `2 passing` deterministic trace tests, `7 / 7` parity unit tests OK).
- `python3 -B -m unittest -v tests.coverage_negative.CoverageNegativeTests.test_26_le2_crashed_and_failed_mutant_checkers tests.coverage_negative.CoverageNegativeTests.test_27_le4_reflexive_theorem_with_valid_no_fault tests.coverage_negative.CoverageNegativeTests.test_28_le7_nested_loose_and_empty_core_layouts tests.coverage_negative.CoverageNegativeTests.test_29_le10_compose_witness_provenance`: **PASS** (exit 0; `Ran 4 tests in 137.741s`, `OK`).
- `odin test cmd/konbu-dict` + `odin test engine -define:ODIN_TEST_NAMES=test_kana_emit_overflow_not_swallowed_lt15`: **PASS** (exit 0; `5 / 5` dict tests + `1 / 1` engine test OK, `0B` leaked).
- All 9 core extraction freshness checks (`./bin/raven-ir check-lean` / `check-quint --fragment=advanced`), `python3 -B scripts/verify_packages.py`, and `python3 -B .agents/odin-safety/check.py`: **PASS** (exit 0; `9 / 9` extractions fresh, `104` production files checked, `142` files / `0` safety findings).
- Parity long-record checks (extra 4 bytes, extra record count, over-length logit vector), `.raven/konbu.dict` SHA-256 check (`75,513,856` bytes, `f387926c82592ccedcad7caee58a9edc58aefe4f7ef2a3297bbd0068f6a88bca`), `.raven/coverage/mutant_cache.json` schema v2 check (`647` entries, `0` errors), conflict-marker / `.main-version` scan (`0` / `0`), and timestamp check (all source edits precede `.raven/coverage/report.json` and `.raven/workflow/verify.log`): **PASS** (exit 0).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `failures = []`, `elapsed_seconds = 141.89`):

- **Overall (9 `core/*` packages, 75 procedures)**:
  - `core_entries_pct`: `100.00%` (`75 / 75`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`75 / 75`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`92 / 92`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`75 / 75`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.08%` (`215 / 217` non-equivalent; `218` counted with `1` equivalent = `0.46%`, thresholds `>= 80.0%` and `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`75 / 75`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`33 / 33`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.96%` (`285 / 288`, threshold `>= 95.0%`)
  - `core_lines`: `2,549 / 37,638` (`6.77%`, `9` inventoried files matching `odin_scan stats`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 12`, `checked_declarations = 4,062`, `problems = []`
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38 / 38` procedures mapped (`0` exemptions), `6 / 6` extractions fresh, `50 / 50` functional theorems passed (all checked by `isTautologicalForTarget` and axiom/sorry audit), `38 / 38` `no_fault` obligations covered, `106 / 107` mutants killed (`106 / 106` functional-cone kills, `0` equivalent; 1 pre-existing survivor in `dict.find_value:108`).
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `37 / 37` procedures mapped (`0` exemptions), `3 / 3` extractions fresh, `7 / 7` Apalache checks passed (`compose_spec` depth 4, `fix_*` 5 checks depth 4, `request_spec` depth 7), `21 / 21` witnesses reached (with provenance-hardened `compose_spec` witnesses), `37 / 37` fault probes passed, `33 / 33` actions reached (`100.0%`), `285 / 288` branches reached (`98.96%`: `compose` `115/118`, `fix` `120/120`, `request` `50/50`), `109 / 110` non-equivalent mutants killed (`1` pre-existing equivalent in `compose.settle:322`, `1` pre-existing survivor in `fix.revert:451`).
- **Assessment**: Coverage is substantially stronger than before `L8-true-coverage` — positive evidence is now enforced on all mutation checkers, reflexive/tautological Lean mappings and safety-only mutant credit are blocked, recursive `core/` layout and stats cross-checking prevent hidden core files, and `compose_spec` witnesses require genuine provenance from a normal start. All procedures remain mapped with zero exemptions and fresh extractions tied to production code via Lean extraction and native Quint replay.

---

## Findings

### L1 (Low): `compose_spec` `step` rebalancing misses `undo_done` line 459 (`if_false`) in 300-trace replay

- **File and lines**: [specs/compose_spec.qnt](../../specs/compose_spec.qnt#L715-L738)
- **Evidence**: `.raven/coverage/report.json` reports `compose` branches at `115 / 118` (`quint_branches_reached_pct = 98.96%` [285/288], vs `116 / 118` / `99.31%` in `I1-commit-safety`), adding `undo_done compose.odin:459 (if_false)` (`s.gen != MAX_GEN`) alongside the two pre-existing `trim` misses (`344`, `356`). Nesting `do_enter`/`do_commit_done` and `do_undo_begin`/`do_undo_done` inside sub-`any` groups to reach the stricter LE10 provenance witnesses lowered the sampling probability of a 5-step non-`MAX_GEN` commit-and-undo chain in simulation. `undo_done` remains exhaustively checked by Apalache (`transition_contract`), has `3 / 3` killed mutants, and passes `>= 95.0%` with margin.
- **Required change**: Optional (non-blocking); if desired, slightly rebalance `step` weights so normal non-`MAX_GEN` `undo_done` also triggers during the 300-trace replay without losing LE10 witness reachability.

### L2 (Low): Equivalent-mutant lookup in Step 7 does not guard `m["status"] == "survived"`

- **File and lines**: [scripts/coverage.py](../../scripts/coverage.py#L2714-L2718)
- **Evidence**: `elif (key, m["desc"]) in equiv_lookup:` runs for any non-`"killed"` counted mutant, including `"error"`. If a tool crash/timeout occurred on an equivalent-listed mutant, its status in `report["mutants"]` would be overwritten from `"error"` to `"equivalent"` (coverage still fails with exit 1 because `"mutant evaluation tool error"` is already appended to `failures`, and `"error"` entries are never cached).
- **Required change**: Optional (non-blocking); change the guard to `elif m["status"] == "survived" and (key, m["desc"]) in equiv_lookup:`.

### L3 (Low): Romaji rule validation checks UTF-8 on `output` but not ASCII/UTF-8 on `carry`

- **File and lines**: [cmd/konbu-dict/builder.odin](../../cmd/konbu-dict/builder.odin#L767-L771), [cmd/konbu-dict/verify.odin](../../cmd/konbu-dict/verify.odin#L194-L198)
- **Evidence**: Both `compile_romaji` and `verify_dictionary` check `!utf8.valid_string(out_str)` but do not validate that `carry` bytes are ASCII (`< 0x80`) or valid UTF-8, even though `core/kana.flush` emits pending `carry` bytes as `Emit.Raw`. Mozc's romaji table contains only ASCII inputs and carries, so no current input is affected.
- **Required change**: Optional (non-blocking); validate `inp` and `carry` bytes are ASCII (`< 0x80`) in `compile_romaji` and `verify_dictionary`.

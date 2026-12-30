# Independent Implementation Review: S01-coverage-foundation

Date: 2026-12-27  
Slice: `S01-coverage-foundation` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S01-coverage-foundation.md))  
Reviewed against: [requirements.md](../requirements.md) (R9), [design.md](../design.md) (Sections 3, 5.4, 9.1, 15), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved** — 0 high, 0 medium, 1 low finding.

---

## Resolution of Prior Review Findings

All five findings from attempt 1 were independently re-verified and are resolved:

- **H1 (UTF-8 byte offsets in mutation & fault probing) — Resolved**: `run_fault_probe` (`scripts/coverage.py:403-412`) and `evaluate_mutant` (`scripts/coverage.py:458-467`) now read and splice Odin sources as raw UTF-8 `bytes`, and `tool_version_fingerprint()` (`scripts/coverage.py:180`) hashes `scripts/coverage.py`. Direct verification of all 75 mutant sites in `text.sentence_end` against `core/text/text.odin` raw bytes confirmed every `[start:end]` span slices the exact intended token; `report.json` shows 0 invalid sites and 3/3 real mutants killed on `text.sentence_end` (21/21 across `core/text`). Two non-ASCII UTF-8 regression tests (`test_19`, `test_20`) pass in `tests/coverage_negative.py`.
- **M1 (`checkNoFault` non-`Prop` extra binders) — Resolved**: `checkNoFault` (`scripts/coverage.py:242-265`) partitions `xs` into the distinct conclusion-argument `fvarId`s and `extra` binders, checks all `extra` binders against the transitive forbidden closure (with `ravenClosure` traversing `.defnInfo`, `.opaqueInfo`, and `.inductInfo` constructors), rejects any non-`Prop` extra binder, and requires a matching existential witness whenever `extra.size > 0`. Both `Empty` (`test_17`) and `Subtype` (`test_18`) bypass attempts are rejected in `tests/coverage_negative.py`.
- **M2 (`core/request` 3-failure `Off` path) — Resolved**: `init` in `specs/request_spec.qnt:73-102` and `apply_init` in `replay/request/main.odin:84-119` cover valid `Loading (fails=0)`, `Ready (fails=0)`, and `Ready (fails=2)` initial states, while `off_after_three_witness` (`specs/request_spec.qnt:528-529`) requires `fail_transitions >= 3` (verified directly to violate at sample 3183/5000). Apalache depth 7 checks the 3-failure `Off` transition symbolically, replay reaches 50/50 branches (100.00%, including `request.odin:137`), and all 21/21 `core/request` mutants (including `request.odin:140` `0 -> 1`) are killed.
- **L1 (`raven-ir obligations` exit code) — Resolved**: `scripts/coverage.py:725-734` checks `r_ob.returncode != 0` and records a failure.
- **L2 (`running_ver` in `reload_cancels`) — Resolved**: `specs/request_spec.qnt:216,449` captures `last_fin_ver` from `running_ver` in `do_finish` and asserts `last_fin_ver == st.want` in `reload_cancels`.

---

## Acceptance Check

1. **`mise run coverage` pipeline, settings, report & thresholds**: Met. Executes Steps 1–7 of design 15.1 with the specified Raven/Lean/Odin settings (`RAVEN_SPEC_ROOT`, `RAVEN_LEAN_SRC`, `RAVEN_LEAN_OLEAN`, `LEAN_PATH`, `raven-lean olean`, `odin build` with `scripts/odin_flags.py`), prints the summary table and preconditions, writes `.raven/coverage/report.json`, and enforces `coverage/thresholds.json` whose values match design 15.2 exactly.
2. **Obligations & fault probes**: Met. Every Lean procedure with `P_no_fault` has a checked `no_fault` theorem and matching existential witness (or no preconditions for `lead_units_ok`), cross-checked against `raven-ir obligations` (verified directly). Every Quint procedure passes the fault probe (all 7 verified directly to trigger `error: Invariant violated`). Preconditions are listed in stdout and `report.json`.
3. **Scope discovery via `core:odin/parser`**: Met. `tools/odin_scan` enumerates public and private procedures across `core/`, rejects file-scope `when` and nested procedures, and unmapped private procedures fail `scripts/coverage.py`.
4. **Negative test suite in `mise run test`**: Met. `tests/coverage_negative.py` runs 21 tests (baseline + all 16 cases of design 15.2 + 2 non-`Prop` binder cases + 2 UTF-8 comment regression cases), verifying both non-zero exit status and specific failure reason.
5. **`core/text` and `core/request` extraction, proofs, invariants, replay**: Met.
   - `core/text` (7 procedures, 0 exemptions): fresh Lean extraction (`raven-ir check-lean` passed), substantive functional specifications (`lead_units_spec`, `unit_count_spec`, `utf16_of_byte_spec`, `byte_of_utf16_spec`, `utf16_roundtrip`, `range_ok_bounds`, `shift_range_disjoint`, `sentence_end_spec`) and 7 `*_ok` no-fault theorems in `proofs/TextProofs.lean`, 0 `sorry`, clean kernel replay and axiom audit. UTF-8/UTF-16 offsets, surrogate-pair snapping, range boundary validation, overflow-free range shifting, and sentence-end UTF-8 byte sequences are correct.
   - `core/request` (7 procedures, 0 exemptions): fresh Quint extraction (`raven-ir check-quint` passed), includes `reload`, `opened`, `invalidate`, and `stop`, all invariants of design 9.1 (`no_fault`, `one_running`, `latest_wins`, `finish_once`, `cancel_reaches`, `stop_drains`, `off_after_three`, `ready_is_wanted`, `reload_cancels`, `none_forgotten`) plus `transition_contract`, and 3 reachable witnesses (all 3 directly verified to violate). `replay/request/main.odin` passes `codegen.py check`, runs compiled `konbu:core/request`, and compares all 11 `Slots` fields and all 7 transition outputs.
6. **Non-destructive instrumentation under `.raven`**: Met. `odin_scan instrument` writes instrumented copies under `.raven/coverage/src` with runtime in `__cov`; tracked sources are untouched.
7. **Template cleanup & `mise.toml` tasks**: Met. All starter sample directories, proofs, specs, and Raven sample tests are removed; `lean-odin/` symlinks (`Audit.lean`, `audit_axioms.py`, `bindings.py`, `runtime.c`) and root symlinks (`ir`, `quint-odin`) remain intact; `scripts/raven-setup.py`, `mise run verify:packages`, `mise run verify:safety`, and `mise run test` pass without calling `raven verify`.
8. **Runtime budgets**: Met. Cached `mise run coverage` ran in 92.98s (<= 180s) in `.raven/workflow/verify.log`; uncached `mise run coverage:full` ran in 119.42s (<= 1200s) per progress log.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **Overall**: `core_entries_pct = 100.00%` (14/14), `core_mapped_pct = 100.00%` (14/14, 0 exemptions), `mapped_passed_pct = 100.00%` (16/16), `obligations_covered_pct = 100.00%` (14/14), `procs_with_killed_mutant_pct = 100.00%` (14/14), `mutants_killed_pct = 100.00%` (42/42 counted, 0 equivalent), `model_actions_reached_pct = 100.00%` (7/7), `quint_branches_reached_pct = 100.00%` (50/50), `core_lines = 328/328` (100.0%).
- **Lean (`core/text`)**: 7/7 procedures mapped (0 exemptions), fresh extraction, 9/9 theorem checks passed, 7/7 `no_fault` obligations covered with realistic shell-checkable preconditions (`text.size <= 1048576`; range endpoints and `new_len <= 2 * 1048576`), 21/21 mutants killed (0 invalid, 0 survived).
- **Quint (`core/request`)**: 7/7 procedures mapped (0 exemptions), fresh extraction, Apalache depth 7 (`apalache_ok = true`), 3/3 witnesses reached (all verified directly to violate), 7/7 fault probes passed (all verified directly to violate `safe`), 7/7 actions reached, 50/50 branches reached (0 missed), 21/21 mutants killed (0 survived).
- **Assessment**: Strong and non-vacuous. All thresholds in `coverage/thresholds.json` match design 15.2 and are satisfied at 100.00%. No test, threshold, or proof was weakened. Models are tied to production Odin code by fresh `raven-ir` extraction and compiled native replay. Mutated implementations across every procedure are caught by the unchanged proofs and invariants.

---

## Findings

### Low Severity

#### L1 (Low) — `scripts/coverage.py` treats any non-zero `quint run` exit as an invariant violation
- **File and lines**: `scripts/coverage.py:452-455` (`run_fault_probe`), `scripts/coverage.py:529-530` (`evaluate_mutant`), `scripts/coverage.py:881-885` (Step 5c witnesses).
- **Evidence**:
  - `quint run` exits with code `1` both when an invariant is violated (`error: Invariant violated`) and when an argument/name error occurs (verified directly: `quint run specs/request_spec.qnt --main request_spec --backend rust --invariant does_not_exist_witness ...` exits `1` with `error: [QNT404] Name 'does_not_exist_witness' not found` / `error: Argument error`).
  - Because Step 5c checks only `if r_w.returncode == 0: ... else: qstat["witnesses_reached"] += 1`, a misspelled witness name in `coverage/map.json` would be falsely reported as reached. Similarly, a tool or type error during `run_fault_probe` or Quint simulation mutation could be mistaken for a violation of `safe`.
  - Direct verification confirmed all 3 witnesses and all 7 fault probes in `S01-coverage-foundation` genuinely produce `error: Invariant violated`, so S01's coverage results are unaffected.
- **Required change**: In `scripts/coverage.py`, check `"Invariant violated" in (r.stdout + r.stderr)` (in addition to `r.returncode != 0`) for Quint witnesses, fault probes, and simulation mutant kills, reporting a failure (or invalid status for mutants) when `quint run` fails for any other reason.

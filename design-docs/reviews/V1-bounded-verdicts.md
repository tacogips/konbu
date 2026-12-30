# Independent Implementation Review: V1-bounded-verdicts

Date: 2026-12-30  
Slice: `V1-bounded-verdicts` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/V1-bounded-verdicts.md))  
Reviewed against: [requirements.md](../requirements.md) (R9, R10), [AGENTS.md](../../AGENTS.md), [konbu-integration-checks.md](../konbu-integration-checks.md), [raven-baseline.md](../raven-baseline.md), [raven-comparison.md](../raven-comparison.md), [verify.log](/Volumes/NVME%204TB/builds/raven/konbu-6fbe87a0da6a8715/workflow/verify.log).

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

All findings from the prior review pass (M1, L1, L2, L3) are resolved and verified.

---

## Acceptance Check

1. **`scripts/bounded_fallback.py` leaves a record beside the native evidence for a passed bounded check (`native_key`, `package`, `module`, `invariant`, `initializer`, `depth`, `options`, `result`, `date`, `log`, `log_hash`)**: **Met.**
   - [scripts/quint_search.py](../../scripts/quint_search.py#L26-L52) implements `native_record_path`, `bounded_record_path` (`<store>/quint/<native_key>.bounded.json`), atomic `write_bounded_record`, and `remove_bounded_record` under the native key lock, and guards `search` ([L55-L96](../../scripts/quint_search.py#L55-L96)) against non-object JSON and non-string `log` paths while preserving damaged-native-log detection (resolves L1).
   - [scripts/bounded_fallback.py](../../scripts/bounded_fallback.py#L14-L133) computes the exact same native key as `scripts/coverage.py`, guards `isinstance(prior, dict)` and non-empty string `log` before `Path(...)` (resolves L1), verifies native `result == "no verdict"`, intact `log_hash`, and genuine Veil `no verdict` 5-tuple payload (rejecting child crashes/setup errors, resolves L2), validates complete `NoError` via `verify_apalache_bounded_log` and `verify_apalache_succeeded`, atomically writes `<native_key>.bounded.json` with all required fields on pass, and removes any stale bounded record on failure or violation.

2. **`scripts/coverage.py` runs native Veil first; only on `no verdict` does it accept a matching intact bounded record (`NoError`); violations from either engine always fail; missing/stale/damaged/shorter records fail naming the exact `bounded_fallback.py` command**: **Met.**
   - [scripts/coverage.py](../../scripts/coverage.py#L315-L326) (`verify_apalache_bounded_log`), [L1542-L1657](../../scripts/coverage.py#L1542-L1657) (`validate_bounded_fallback`), and [L2696-L2818](../../scripts/coverage.py#L2696-L2818) (Step 5b) run native Veil first via `named_search`, fail immediately on any native violation regardless of any passing bounded record, and check `<native_key>.bounded.json` only when `verdict != "violated" and is_native_no_verdict(raw_ap)`.
   - `validate_bounded_fallback` verifies `native_key`, native record hash/status/log SHA-256/payload (including `is_native_no_verdict` and `not _is_native_tool_crash_or_setup_error`, resolves L2), bounded record `native_key`, `package`, `module`, `invariant`, `initializer`, exact integer `depth`, exact `options`, `result == "passed"`, non-empty `date`, Java log SHA-256, and strict `verify_apalache_bounded_log` (`NoError` + `[ok] No violation found`, rejecting any violation/error/deadlock marker).
   - Missing, stale, damaged, mismatched, or shorter bounded records fail with the exact `python3 -B scripts/bounded_fallback.py ...` command from `format_bounded_fallback_cmd` ([L1534-L1539](../../scripts/coverage.py#L1534-L1539)).

3. **Coverage never starts Java itself, Java is never default, and `--no-cache` repeats native checks under existing rules while using bounded records with their own date and not calling them cold results**: **Met.**
   - `QUINT_BACKEND = "veil"` ([scripts/coverage.py](../../scripts/coverage.py#L33)); static inspection confirms `scripts/coverage.py` never invokes Java, Apalache, or `bounded_fallback.py`.
   - Accepted bounded records are never stored in `CheckCacheStore` ([scripts/coverage.py](../../scripts/coverage.py#L2751) `continue`s before `check_store.put_quint`).
   - On `--no-cache`, `CheckCacheStore` is bypassed, native checks run via `quint_search.search(..., cold=True)` (retaining prior `no verdict` records per `AGENTS.md`), and accepted bounded records keep their original `date` with `cold: False`, `status: "recorded_bounded"`, stdout `cache=off (bounded fallback checks are recorded evidence, not cold results)`, and `recorded (not cold)`.

4. **`report.json` and printed summary give engine and scope for each invariant and list accepted bounded checks separately with `Veil: no verdict`; nothing calls them Veil passes or `all reachable states`**: **Met.**
   - Every check entry in `checks.quint_models` and every package in `packages.quint` reports explicit `engine` and `scope` (`up to N steps` for bounded Apalache checks, never `all reachable states` or `[veil reused=...]`).
   - Accepted bounded checks are listed separately in `checks.bounded_checks` ([scripts/coverage.py](../../scripts/coverage.py#L3380)) and printed under `Accepted bounded checks (Veil: no verdict):` ([L3500-L3510](../../scripts/coverage.py#L3500-L3510)).

5. **A mutant not refuted by the simulator for which Veil gives no verdict is reported as `not_decided`, counts as not killed, lets `coverage/thresholds.json` decide, and keeps tool crashes as errors**: **Met (resolves M1).**
   - `_is_native_tool_crash_or_setup_error` and `is_mutant_veil_no_verdict` ([scripts/coverage.py](../../scripts/coverage.py#L1435-L1516)) distinguish genuine Veil `no verdict` from `quint run` simulator failures/timeouts, child tool signal exits (`>= 126` or `< 0`), silent child exits (`ended with exit N and no message`), damaged prior logs, and Raven/Veil setup errors wrapped into exit `3` by `bin/raven-quint` (verified against `vendor/raven/cli/check.odin`, `veil.odin`, and `util.odin`).
   - On the default production `quint_bin == "quint"` (`bin/raven-quint refute`) path ([scripts/coverage.py](../../scripts/coverage.py#L1954-L1966)), `"not_decided"` is returned only when stderr confirms simulator non-refutation and Veil handoff (`checking every reachable state with veil` or `engine veil`) without a child crash or setup error.
   - `named_search`'s `classify` ([scripts/coverage.py](../../scripts/coverage.py#L1669-L1673)) uses `is_mutant_veil_no_verdict`, so tool crashes and setup errors are recorded as `"failed"` rather than `"no verdict"` in `quint_search`, and `Step 7` ([L3231-L3242](../../scripts/coverage.py#L3231-L3242)) never caches `"error"` results in `mutant_cache.json`.
   - Mutant tallying ([L3252-L3292](../../scripts/coverage.py#L3252-L3292)) keeps `not_decided` in `mutants_counted` and `effective_mutants`, never increments `mutants_killed` or `proc_killed`, and lets `coverage/thresholds.json` decide.

6. **`tests/coverage_negative.py` covers all ten bounded-verdict cases with fixtures/stubs and no long search**: **Met.**
   - `test_31_bounded_fallback_verdicts` ([tests/coverage_negative.py](../../tests/coverage_negative.py#L1478-L1925)): 11 subcases (`accepted_record` cached & `--no-cache`, `no_record`, `other_invariant`, `other_initializer`, `smaller_depth`, `changed_model`, `damaged_java_log`, `damaged_native_log`, `java_log_with_violation`, `mismatched_options_and_init_cmd`, `native_violation_with_passing_record`) using `quint_base` fixtures and stubs with no JVM started.
   - `test_32_quint_mutant_no_verdict_not_decided` ([tests/coverage_negative.py](../../tests/coverage_negative.py#L1927-L2247)): 6 subcases covering both `--quint-bin` and the default production `quint_bin == "quint"` (`bin/raven-quint refute`) path, including `RAVEN_TOOL_QUINT` SIGKILL during `quint run`, SIGKILL during `quint compile` after simulator handoff, genuine Veil `no verdict` after simulator non-refutation, 80% vs 90% threshold enforcement, all-`not_decided` threshold failure, and direct Veil SIGKILL staying an error.
   - [tests/test_verification.py](../../tests/test_verification.py#L133-L338) adds unit coverage for `bounded_fallback.run_fallback`, damaged non-object/non-string native records in `bounded_fallback` and `quint_search.search` (L1), bad native log payloads in `validate_bounded_fallback` (L2), and 14 cases of `is_mutant_veil_no_verdict`.

7. **`AGENTS.md` states the owner's decision and limits; `design-docs/konbu-integration-checks.md` explains how to run the ten checks; no theorem, invariant, witness, fault probe, test, threshold or gate removed or weakened**: **Met.**
   - [AGENTS.md](../../AGENTS.md#L70-L81) records the 2026-12-30 owner decision and limits concisely.
   - [design-docs/konbu-integration-checks.md](../../design-docs/konbu-integration-checks.md#L33-L95) documents all ten `mise exec -- python3 -B scripts/bounded_fallback.py ...` commands matching `coverage/map.json` (resolves L3) and final `mise run coverage:full` integration.
   - `coverage/thresholds.json`, `core/`, `proofs/`, `specs/`, and `replay/` were not modified by this slice; all 33 negative tests (`test_00`..`test_32`) and all 8 verification tests are intact.

---

## Evidence Audit

Checked all author evidence records and lane verification output against the synchronized lane workspace (Raven commit `d097364f9215b92769a6e1d103569eab4a623684`):

- **Author evidence `c2109f62575700be72013acad03ea88b13b2f9dfac366f3859f74f562cffec1c`** (`python3 -B tests/test_verification.py`):
  - Log: `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/c2109f62575700be72013acad03ea88b13b2f9dfac366f3859f74f562cffec1c-1798631316657530000.log`.
  - Verified: `result: passed`, `exit: 0`, Raven commit matches, log SHA-256 matches, 36/37 input hashes match current files (`coverage/map.json` changed on subsequent sync from main before `verify-a`), `Ran 8 tests in 0.305s, OK`.
- **Author evidence `f9e0437497b65ec06a473f49a360184eeec6f8b07c5a76f9bbbb479bd8741d20`** (`python3 -B tests/coverage_negative.py`, `--limit 600 --alone`):
  - Log: `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/f9e0437497b65ec06a473f49a360184eeec6f8b07c5a76f9bbbb479bd8741d20-1798631334874899000.log`.
  - Verified: `result: passed`, `exit: 0`, Raven commit matches, log SHA-256 matches, 42/43 input hashes match current files (`coverage/map.json` changed on subsequent sync from main before `verify-a`), `Ran 33 tests, 0 failed`.
- **Synchronized lane `verify.log`** (`/Volumes/NVME 4TB/builds/raven/konbu-6fbe87a0da6a8715/workflow/verify.log`, finished `2026-12-30T12:01:10Z`, newer than every modified file and after the main sync of `coverage/map.json`):
  - `mise run verify:packages`: exit `0` (`125` production files checked, `3.32s`).
  - `python3 -B tests/coverage_negative.py`: exit `0` (`Ran 33 tests, 0 failed`, including `test_30_invariant_parts_must_be_the_whole_invariant` `0.0s`, `test_31_bounded_fallback_verdicts` `72.0s`, `test_32_quint_mutant_no_verdict_not_decided` `30.9s`).
  - `python3 -B tests/test_verification.py`: exit `0` (`Ran 8 tests in 0.261s, OK`).
- **Workspace hygiene**: confirmed zero `.main-version` files and zero conflict markers. No full test suite was run during review.

---

## Formal Coverage Assessment

- **Lean**: Unchanged by this slice. No files under `core/`, `proofs/`, or `coverage/` were modified by V1; existing Lean proofs, extractions, and `no_fault` mappings remain intact and unweakened. Full Lean verification and coverage are deferred to Stage 4 integration (`mise run coverage:full`).
- **Quint**: Models (`specs/`, `replay/`), `coverage/map.json`, and `coverage/thresholds.json` were not modified or weakened by V1. `scripts/coverage.py` and `scripts/bounded_fallback.py` enforce strict native-key, metadata, log-hash, native-payload, and strict Apalache `NoError` validation before accepting a recorded bounded check on Veil `no verdict`, never start Java from coverage, report exact `engine` and bounded `scope` (`up to N steps`, never `all reachable states`), list accepted bounded checks separately with `Veil: no verdict`, classify non-refuted Veil `no verdict` mutants as `not_decided` (not killed), and keep simulator failures, child signal crashes, and Raven/Veil setup errors as uncached `"error"`s that fail coverage.
- **Deferred to Stage 4 integration**:
  - Generating the ten fresh bounded Apalache records via `mise exec -- python3 -B scripts/bounded_fallback.py ...` on the final merged tree.
  - Executing complete uncached `mise run coverage:full` and complete `mise run test` on the integrated tree.

---

## Findings

None.

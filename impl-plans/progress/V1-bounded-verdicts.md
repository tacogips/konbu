# Progress: V1-bounded-verdicts

## Summary

Implemented the 2026-12-30 owner decision allowing `scripts/coverage.py` to accept a recorded passing bounded Java (Apalache) check written beside native Veil `no verdict` evidence by `scripts/bounded_fallback.py`, with strict integrity and metadata validation, honest engine/scope reporting, and `not_decided` handling for Quint mutants where the simulator finds no refutation and Veil gives no verdict.

In the review-fix pass (addressing findings M1, L1, L2, L3 from `design-docs/reviews/V1-bounded-verdicts.md`), distinguished genuine Veil `no verdict` outcomes from child tool crashes, simulator failures/timeouts, and Raven/Veil setup errors wrapped into exit `3` by `bin/raven-quint`, added native-log payload verification in both `validate_bounded_fallback` and `bounded_fallback.py`, guarded damaged non-object/non-string native records before constructing `Path(...)`, documented running `scripts/bounded_fallback.py` inside the `mise` environment, and expanded both `tests/coverage_negative.py` and `tests/test_verification.py` to cover the default production `quint_bin == "quint"` (`bin/raven-quint refute`) path and all low findings.

## What Was Built

1. **Bounded record storage and evidence isolation (`scripts/quint_search.py`, `scripts/verification.py`)**:
   - Added `native_record_path`, `bounded_record_path` (`<store>/quint/<native_key>.bounded.json`), `write_bounded_record` (atomic replace under the native key's lock), and `remove_bounded_record` in `scripts/quint_search.py`, and hardened `quint_search.search` against unreadable, non-object, non-string-log, or corrupt native JSON records/logs while preserving damaged-native-log detection (L1).
   - Added optional `KONBU_EVIDENCE_DIR` override to `scripts/verification.py::evidence_store` so fixture tests isolate native and bounded evidence without modifying production evidence or rebuilding tools.
2. **Bounded fallback recorder (`scripts/bounded_fallback.py`)**:
   - Aligned native key computation with `scripts/coverage.py` (including resolved spec path, `resolve_tool_binary("raven-quint")`, and per-check/package Apalache options).
   - Guarded `isinstance(prior, dict)` and non-empty string `prior["log"]` before calling `Path(...)` (L1), and verified that the native evidence record exists, says `"no verdict"`, has an intact native log whose 5-tuple payload is a genuine Veil `no verdict` (not a tool crash or setup error) before invoking Java.
   - On a complete `NoError` pass (verified by `verify_apalache_bounded_log` and `verify_apalache_succeeded`), atomically writes `<native_key>.bounded.json` beside `<native_key>.json` containing `native_key`, `package`, `module`, `invariant`, `initializer`, `depth`, `options`, `result`, `engine`, `date` (UTC ISO-8601 from the run finish time), `log`, `log_hash`, `reason`, `raven`, and `apalache_version`.
   - On any failure or violation, removes any stale bounded record for that key and exits non-zero.
3. **Coverage validation, honest reporting, and undecided mutants (`scripts/coverage.py`)**:
   - Added `verify_apalache_bounded_log` (rejects any Apalache violation/error/deadlock marker and delegates to `verify_apalache_succeeded`), `is_native_no_verdict`, `_is_native_tool_crash_or_setup_error`, `is_mutant_veil_no_verdict`, `native_verify_key`, `format_bounded_fallback_cmd`, and `validate_bounded_fallback`.
   - `validate_bounded_fallback` verifies `native_key`, native record hash/status/log SHA-256/payload (including `is_native_no_verdict` and rejecting child crashes/setup errors, L2), bounded record metadata (`native_key`, `package`, `module`, `invariant`, `initializer`, exact integer `depth`, exact `options`, `result == "passed"`, non-empty `date`), Java log SHA-256, and strict `verify_apalache_bounded_log`.
   - Step 5b runs native Veil first as before; `QUINT_BACKEND` stays `"veil"` and coverage never starts Java. A violation from either engine always fails. Any missing, stale, damaged, mismatched, or shorter bounded record fails with a message naming the exact `python3 -B scripts/bounded_fallback.py ...` command.
   - Accepted bounded records are never stored in `CheckCacheStore` as Veil passes. On `--no-cache`, native checks run under existing `quint_search` rules and bounded records are re-validated with their own `date` and `cold: false`.
   - `report.json` and printed stdout give `engine` and `scope` (`all reachable states` vs `up to N steps`) for every invariant and package (never `"all reachable states"` or `[veil reused=...]` for bounded checks) and list accepted bounded checks separately under `checks.bounded_checks` and `Accepted bounded checks (Veil: no verdict):`.
   - Step 7 (`evaluate_mutant`, `named_search`, and mutant tallying, M1): `is_mutant_veil_no_verdict(result, refute=...)` distinguishes genuine Veil `no verdict` from simulator failures/timeouts, child tool signal exits (`>= 128`) or exec failures (`126`/`127`), silent child exits (`ended with exit N and no message`), and Raven/Veil setup errors wrapped into exit `3` by `raven-quint`. On the default `raven-quint refute` path (`quint_bin == "quint"`), `"not_decided"` is returned only when stderr confirms simulator completion and Veil handoff (`checking every reachable state with veil` or `engine veil`) without a child crash or setup error. All simulator failures, child crashes, and setup errors stay `"error"` (never cached in `mutant_cache.json` or as `"no verdict"` in `quint_search`, always failing coverage). Genuine Veil `no verdict` mutants after simulator non-refutation report `not_decided`, count as not killed, and let `coverage/thresholds.json` decide.
4. **Tests (`tests/coverage_negative.py`, `tests/test_verification.py`)**:
   - `test_31_bounded_fallback_verdicts` in `tests/coverage_negative.py`: 11 subcases using `quint_base` fixtures and stubs (no Java started, no long search).
   - `test_32_quint_mutant_no_verdict_not_decided` in `tests/coverage_negative.py`: 6 subcases covering both `--quint-bin` and the default production `quint_bin == "quint"` (`bin/raven-quint refute`) path, including `RAVEN_TOOL_QUINT` SIGKILL during `quint run` (stays error, 0 `not_decided`, not cached), `RAVEN_TOOL_QUINT` SIGKILL during `quint compile` after simulator handoff (stays error, 0 `not_decided`, not cached), genuine Veil `no verdict` after simulator non-refutation on the default path (4/5 killed + 1 `not_decided` passes 80% threshold), threshold enforcement at 90%, all-`not_decided` failing thresholds with 0 kills, and direct Veil SIGKILL staying an error (M1).
   - `tests/test_verification.py`: added L1 tests for damaged non-object JSON and non-string `log` in both `bounded_fallback.run_fallback` and `quint_search.search`, L2 tests for `validate_bounded_fallback` rejecting non-no-verdict and child-crash native logs, and unit tests for `is_mutant_veil_no_verdict` across 14 refute/verify crash, timeout, setup-error, and genuine Veil no-verdict cases.
5. **Documentation (`AGENTS.md`, `design-docs/konbu-integration-checks.md`)**:
   - Added the 2026-12-30 owner decision and its limits to `AGENTS.md`.
   - Documented how to run all ten `scripts/bounded_fallback.py` checks in the same `mise` environment (`mise exec -- python3 -B scripts/bounded_fallback.py ...`, L3) and re-verify with `mise run coverage:full` in `design-docs/konbu-integration-checks.md`.

## Verification Commands and Results

All checks ran in the foreground on 2026-12-30 against Raven commit `d097364f9215b92769a6e1d103569eab4a623684` (machine load averages `2.36 2.06 3.93` at start, `3.55 3.04 3.66` at end).

| Check | Result | Evidence Hash | Log Path |
|---|---|---|---|
| `mise run verify:packages` | PASS (3.51s, 122 production files, all package rules green) | — | foreground stdout |
| `python3 -B tests/test_verification.py` (via `scripts/verification.py`, 8/8 tests) | PASS (0.305s) | `c2109f62575700be72013acad03ea88b13b2f9dfac366f3859f74f562cffec1c` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/c2109f62575700be72013acad03ea88b13b2f9dfac366f3859f74f562cffec1c-1798631316657530000.log` |
| `python3 -B tests/coverage_negative.py` (via `scripts/verification.py --alone --limit 600`, 33/33 tests, 0 failed; `test_31` 71.9s, `test_32` 32.5s) | PASS (6m34s) | `f9e0437497b65ec06a473f49a360184eeec6f8b07c5a76f9bbbb479bd8741d20` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/f9e0437497b65ec06a473f49a360184eeec6f8b07c5a76f9bbbb479bd8741d20-1798631334874899000.log` |

## Formal Coverage Status

- No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified.
- No theorem, invariant, witness, fault probe, test, threshold, or gate was removed or weakened; existing Lean/Quint extraction and model evidence remains untouched.

## Deferred to Stage 4 Integration / Unverified

- Running the ten real Apalache `mise exec -- python3 -B scripts/bounded_fallback.py ...` commands against the final merged tree and executing full uncached `mise run coverage:full` on the integrated tree.
- Complete offline suite `mise run test` (which combines `test:product` and `test:coverage-tool`).

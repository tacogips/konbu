# Progress: I3-fast-checks

## Summary

Adopted findings **P2**, **P3**, **P5**, and **P6** from `design-docs/reviews/astra-6.3/platform.md` and **T2** from `design-docs/reviews/astra-6.3/typing.md` without weakening any theorem, invariant, witness, fault probe, test, threshold, or gate.

## What Was Built

1. **P2 — Concurrent Quint witnesses & fault probes with positive violation evidence (`scripts/coverage.py`, `tests/coverage_negative.py`)**
   - Kept Quint typechecking (step 5a) and Apalache verification (step 5b) serialized.
   - Collected all independent witness simulations (step 5c) and fault probes (step 5d) across Quint packages and executed them in a bounded `ThreadPoolExecutor` (`--quint-workers`, default `3`), preserving every seed (`42`), step count (`40` / replay steps), and sample count (`5000` / `300`), and aggregating counts and diagnostics in deterministic order on the coordinator.
   - Added `run_cmd_safe` and `verify_quint_invariant_violated`: witnesses and fault probes count only with positive evidence of violating the named invariant (`[violation] Found an issue`, `❌ <invariant>`, `error: Invariant violated`, and normal non-zero exit code). Tool crashes, timeouts (`--quint-timeout`), missing/misnamed invariants, and start failures (`OSError`) fail the coverage run cleanly instead of being miscounted as violations.
   - Added negative regression tests in `tests/coverage_negative.py`:
     - `test_21_quint_witness_requires_positive_violation_evidence` (missing witness invariant `[QNT404]` rejected with `witnesses_reached == 0`),
     - `test_22_quint_tool_crash_timeout_and_cannot_start` (simulated crash, 1 s timeout, and missing executable all fail with `witnesses_reached == 0` and `obligations_covered == 0`).
   - Recorded `timings.quint_witnesses_and_probes_seconds` and `timings.quint_workers` in `.raven/coverage/report.json`, and made `mutant_cache.json` writes atomic via temp file + `os.replace`.

2. **P3 — Isolated mutant cache for forced-uncached negative tests (`tests/coverage_negative.py`)**
   - Updated `run_cov` so forced-uncached cases (`no_cache=True`: `test_05`, `test_19`, `test_20`) and isolated tool-failure cases (`isolate_cache=True`: `test_22`) write to `work / "mutant_cache.json"` rather than overwriting the shared `.raven/neg_tests/mutant_cache.json`.
   - Production `--no-cache` (`mise run coverage:full`) behavior is unchanged.
   - Confirmed on a second unchanged run: `23/23` tests pass, `0` fresh baseline mutant jobs run (`lean_base`: `0` fresh / `6` cached; `quint_base`: `0` fresh / `5` cached), and all 3 forced-uncached tests still perform fresh mutations (`6`, `6`, `5` fresh / `0` cached).

3. **P5 — Shared atomic evaluator build (`scripts/build_eval.py`, `mise.toml`)**
   - Added `[tasks."build:eval"]` backed by `scripts/build_eval.py`, which builds `cmd/konbu-eval` with `scripts/odin_flags.py release` flags, exports compiler dependencies via `-export-dependencies:json`, atomically replaces `.raven/konbu-eval` via `os.replace`, and records a content stamp (compiler-reported source file hashes, package `.odin` listings, flags file hash, `odin version`, and binary SHA-256) so sequential `eval:*` tasks skip redundant rebuilds without ever serving a stale binary or caching evaluation scores.
   - Updated `eval:dict`, `eval:typing`, and `eval:context` in `mise.toml` to depend on `build:eval` and invoke `.raven/konbu-eval` directly.

4. **P6 — Single package inventory for `verify:packages` (`scripts/packages.json`, `scripts/verify_packages.py`, `tests/test_packages.py`, `mise.toml`)**
   - Consolidated all 32 legacy package boundary entries plus `tools/odin_scan` and `tests/panel_bench` (34 total) into one inventory (`scripts/packages.json`).
   - `scripts/verify_packages.py` discovers all Odin package directories in the repo (failing on any unlisted or missing package), dynamically derives all `core/*` sibling prohibitions from the directories under `core/` (including `forbid_other_core` rules for `dictfile`, `cmd/konbu-dict`, `replay/*`, and `worker`), drives `darwin_imports.py --portable` from the inventory, runs compiler-backed `deps.py` inspections in a bounded 3-worker pool, and prints outputs in deterministic inventory order.
   - Added `tests/test_packages.py` verifying 100% parity with all 32 legacy matrix rows (all 56 core sibling bans, all `--require`, `--forbid`, `--forbid-tests-under`, and `--portable` trees), acceptance of a clean fixture and rejection of a fixture with a forbidden derived core sibling import, and rejection of an unlisted Odin package.

5. **T2 — Grouped test builds with test-name parity and missing-group check (`scripts/run_tests.py`, `scripts/packages.json`, `tests/test_packages.py`, `mise.toml`)**
   - Grouped the 22 non-inline unit-test packages into 6 pooled groups (`cmd/konbu-cli -all-packages`, `cmd/konbu-model -all-packages`, `cmd/konbu-dict`, `core/request`, `tools/odin_scan`, `settings`) executed in a 3-worker pool with fatal memory checks (`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`) and `-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`.
   - Kept serialized groups (`imk` debug+release, `worker` normal+ASan+TSan inline, `panel` inline, `app/konbu-ui` inline) sequential.
   - Enforced both static test-group coverage (every directory with `*_test.odin` must belong to a declared `test_group` in `scripts/packages.json`; verified by negative fixture in `tests/test_packages.py`) and dynamic test-name completeness (every `@(test)` procedure in every member package of each pooled group must appear in the runner output).
   - Verified executed pooled test names match the 22-package baseline (`103/103`, zero missing, zero extra).

6. **Documentation (`design-docs/design.md`, `design-docs/measurements.md`)**
   - Documented the positive-evidence witness/probe rule, bounded concurrency, single package inventory, grouped test checks, and shared atomic `build:eval` in `design-docs/design.md`.
   - Recorded before/after timings and load averages in `design-docs/measurements.md`.

7. **Review Follow-up Fixes (`M1`, `L1`, `L2`)**
   - **M1 (`scripts/build_eval.py`, `tests/test_build_eval.py`, `mise.toml`)**: Added repo-local `load_files` from Odin's `-export-dependencies:json` into `stamp["files"]` alongside `source_files` (keeping `pkg_dirs` populated from `source_files` only) and bumped stamp metadata (`schema_version: 2`, `pkg`) so existing stamps lacking `#load` entries automatically rebuild. Added `tests/test_build_eval.py` (wired into `mise run test`) verifying `#load` tracking, skip-when-unchanged, atomic rebuild (`os.replace` inode replacement with no leftover temp files) on `#load` edits, and pre-v2 stamp invalidation. Confirmed `.raven/konbu-eval.stamp.json` now records `model/zenz/metal/shaders.metal` (42 tracked files total after merging `correct/`).
   - **L1 (`scripts/run_tests.py`, `scripts/packages.json`, `tests/test_packages.py`)**: Added `"entry": "imk"` to the `imk` serial runner group in `scripts/packages.json` and enforced in `check_test_group_coverage` that non-`all_packages` groups can only cover their declared entry package (and serial groups cannot set `all_packages: true`). Added `test_06_single_package_group_rejects_non_entry_or_multiple_packages` in `tests/test_packages.py`.
   - **L2 (`tests/coverage_negative.py`)**: Added a `signal_crash` subtest (`kill -9 $$`) to `test_22_quint_tool_crash_timeout_and_cannot_start` directly exercising the `rc < 0` signal-termination branch and asserting `"quint tool crashed"` in `report["failures"]` alongside the `no_evidence` (`exit 2`), `timeout`, and `cannot_start` subtests.

8. **Merge with `main` (`S10b-correct-core`)**
   - Resolved conflicts in `mise.toml` and `design-docs/measurements.md` keeping both sides: preserved `Range Correction (correct / eval:check, S10b-correct-core)` alongside `Verification Speedups (I3-fast-checks)` in `design-docs/measurements.md`, kept `python -B tests/test_eval_check.py` in `[tasks.test]` alongside the grouped test runner and new Python suites, and wired `[tasks."eval:check"]` to share `[tasks."build:eval"]` instead of rebuilding `.raven/konbu-eval` directly (documented in `design-docs/design.md`).
   - Added the newly merged `correct` package (portable, with its exact `require`/`forbid`/`forbid_tests_under` rules and `test_group: "cli"`) and updated `cmd/konbu-cli` and `cmd/konbu-eval` rules in `scripts/packages.json` and `tests/test_packages.py` (35 listed packages, 27 test packages across 10 groups).

## Commands Run and Results

| Command | Result | Key Metrics / Timing |
|---|---|---|
| Baseline 22 individual Odin test packages | PASS (exit 0) | 103/103 unique tests in `17.81 s` (load `12.01 → 14.66`) |
| Baseline `mise run verify:packages` | PASS (exit 0) | `10.07 s` (load `14.66 → 17.58`) |
| Baseline `mise run test` (`.raven/workflow/verify.log`, unchanged pre-slice tree) | PASS (exit 0) | `279.44 s` (load `17.88 / 21.52 / 24.69`; `coverage_negative.py` `238.57 s`) |
| Baseline `mise run coverage` (`.raven/workflow/verify.log`, warm 170/170 cached) | PASS (exit 0) | `518.63 s` (load `10.38 / 16.49 / 21.58`) |
| `python3 -B tests/test_build_eval.py` | PASS (exit 0) | 1/1 test in `1.478 s` (`#load` tracked in `files`, excluded from `packages`, skip unchanged, atomic rebuild on edit, legacy stamp invalidation) |
| `python3 -B tests/test_packages.py` | PASS (exit 0) | 6/6 tests in `0.720 s` (legacy matrix parity, forbidden sibling fixture, unlisted package, ungrouped test package, single-package/serial group alignment) |
| `python3 -B scripts/run_tests.py --check-only` | PASS (exit 0) | `26 test packages across 10 groups` |
| `python3 -B -m unittest -v tests.coverage_negative.CoverageNegativeTests.test_22_quint_tool_crash_timeout_and_cannot_start` | PASS (exit 0) | `1/1` test (`no_evidence`, `signal_crash` via `kill -9 $$`, `timeout`, `cannot_start`) in `55.538 s` |
| Pooled test groups vs baseline (`scripts/run_tests.py --mode pool`) | PASS (exit 0) | `103/103` exact test-name match in `6.89 s` (load `36.64 → 35.92`) |
| Alternating 1-worker vs 3-worker witness+probe benchmark (31 jobs) | PASS (exit 0) | `101.17 / 34.29 / 61.25 / 25.07 s` → mean `81.21 s` vs `29.68 s` (**−63.5%**, gate ≥ 25% PASS) |
| `tests/coverage_negative.py` (2nd unchanged run with `cached` tracking) | PASS (exit 0) | `23/23` tests in `133.27 s` (load `10.68 → 8.32`); `0` fresh baseline mutant jobs (`lean_base` 6 cached, `quint_base` 5 cached); all 3 forced-uncached runs fresh (`6`, `6`, `5`) |
| `mise run build:eval` + stamp check + repeat `mise run build:eval` | PASS (exit 0) | Rebuild `11.07 s`, `schema_version=2`, `39` tracked files incl. `model/zenz/metal/shaders.metal`; repeat skipped in `338.9 ms` (load `40.68 → 38.13`) |
| `mise run dict:build` (post-merge) | PASS (exit 0) | `35.82 s` (deterministic `75,513,856` B, `1,281,963` source entries verified) |
| `mise run eval:dict` (post-merge) | PASS (exit 0) | `52.98 s` (`build:eval` built `.raven/konbu-eval` with `schema_version=2`, `42` tracked files incl. `shaders.metal` and `correct/`; Mozc `218/307 = 71.01%`, all gates PASS) |
| `mise run eval:typing` (post-merge) | PASS (exit 0) | `build:eval` skipped in `82.5 ms`; `50/50` exact, `287/7026 = 4.08%`, `100,000` fuzz keys PASS |
| `mise run verify:packages` & `mise run verify:safety` (post-merge) | PASS (exit 0) | `verify:packages` `7.68 s` (`96` production files, `35` packages incl. `correct`); `verify:safety` `131` files, `0` findings; `scripts/run_tests.py --check-only`: `27 test packages across 10 groups` |
| `mise run test` (post-merge, incl. `verify:packages`, `verify:safety`, `test_eval_check.py`, `test_build_eval.py`, `test_packages.py`, `run_tests.py`, `coverage_negative.py`) | PASS (exit 0) | `495.12 s` (load `50.58–57.00 → 52.34/52.02/54.99`; `coverage_negative.py` 23/23 `426.577 s`) |
| `mise run coverage` (post-merge, warm 170/170 cached) | PASS (exit 0) | `1,092.45 s` (load `53.27/52.22/55.04 → 61.29/48.77/48.91`); `59/59` core mapped, `71/71` passed, `59/59` obligations, `169/170` mutants killed (`99.41%`), `21/21` actions, `150/152` branches (`98.68%`) |

## Unverified

- **Low-load (`load < 2.0`) wall-time comparison of full `mise run coverage`**: Shared-machine load remained between `7.5` and `61.3` throughout this run (and spiked to `46–61` during the warm post-change `mise run coverage`), so total Apalache-dominated wall time under idle conditions could not be measured. The witness/probe speedup was verified directly under matched load via alternating A/B/A/B runs (`−63.5%`).
- **`mise run eval:context` and `mise run eval:check` after the `build:eval` wiring**: Not run in this slice (not in `I3-fast-checks` checks; both use the exact same `build:eval` prerequisite and `.raven/konbu-eval` binary verified by `eval:dict` and `eval:typing`, and `tests/test_eval_check.py` ran and passed in `mise run test`).

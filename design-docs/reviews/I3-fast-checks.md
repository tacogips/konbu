# Independent Implementation Review: I3-fast-checks

Date: 2026-12-28  
Slice: `I3-fast-checks` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/I3-fast-checks.md))  
Reviewed against: [requirements.md](../requirements.md) (R9, R10), [design.md](../design.md) (Sections 3, 15, 16, 17), [platform.md](astra-6.3/platform.md) (P2, P3, P5, P6), [typing.md](astra-6.3/typing.md) (T2), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved** — 0 high, 0 medium, 0 low findings. Previous findings M1, L1, and L2 are resolved and verified, and the merge with `main` (`S10b-correct-core`) is clean with no remaining conflict markers or `.main-version` files.

---

## Resolution of Previous Review Findings

- **M1 (Resolved)**: [scripts/build_eval.py](../../scripts/build_eval.py#L148-L161) now hashes every repository-local path in `deps_data.get("load_files", [])` into `stamp["files"]` alongside `source_files` (keeping `pkg_dirs` populated from `source_files` only) and bumps `STAMP_SCHEMA_VERSION = 2` with `pkg` validation. Confirmed `.raven/konbu-eval.stamp.json` records `schema_version = 2` and 42 tracked files including `model/zenz/metal/shaders.metal`, `correct/correct.odin`, and `correct/recovery.odin`. [tests/test_build_eval.py](../../tests/test_build_eval.py) is wired into `mise run test` and independently passed (`1/1` in `1.711 s`), verifying `#load` tracking, skip-when-unchanged, atomic inode replacement on `#load` edits with no leftover temp files, and legacy pre-v2 stamp invalidation.
- **L1 (Resolved)**: [scripts/packages.json](../../scripts/packages.json#L45-L49) adds `"entry": "imk"` to the `imk` serial group, and [scripts/run_tests.py](../../scripts/run_tests.py#L121-L139) enforces in `check_test_group_coverage` that non-`all_packages` groups can cover only their declared `entry` package (and rejects `all_packages: true` on non-`pool` groups). Verified by `test_06_single_package_group_rejects_non_entry_or_multiple_packages` in [tests/test_packages.py](../../tests/test_packages.py#L406-L465).
- **L2 (Resolved)**: [tests/coverage_negative.py](../../tests/coverage_negative.py#L539-L558) adds a `signal_crash` subtest (`kill -9 $$`) to `test_22_quint_tool_crash_timeout_and_cannot_start` directly exercising the `rc < 0` signal-termination branch and asserting `"quint tool crashed"` in `report["failures"]`. Independently re-ran `test_22` and confirmed all 4 subtests (`no_evidence`, `signal_crash`, `timeout`, `cannot_start`) pass.

---

## Acceptance Check

1. **Witness runs and fault probes run in a bounded pool with the same seeds, depths and sample counts, and their results are reported in a fixed order; alternating runs take at least 25 % less time (P2)**: Met.
   - [scripts/coverage.py](../../scripts/coverage.py#L964-L1084) keeps step 5a (`raven-quint check`) and step 5b (`raven-quint verify` / Apalache) serialized, collects all witness simulations and fault probes across Quint packages in deterministic order, executes them in `ThreadPoolExecutor(max_workers=pool_size)` (default `--quint-workers 3`), and aggregates `wp_results` in index order on the coordinator thread.
   - Witness settings (`--max-samples 5000 --max-steps 40 --seed 42 --verbosity 1`) and fault-probe settings (`--max-samples 300`, per-package `replay.steps` and `replay.seed`, isolated per-procedure `work_dir/probe/<pkg>_<proc>` directory) are preserved unchanged ([scripts/coverage.py:471-579](../../scripts/coverage.py#L471-L579)).
   - [design-docs/measurements.md](../../design-docs/measurements.md#L244) records alternating 1-worker vs 3-worker runs over all 31 jobs (`101.17 / 34.29 / 61.25 / 25.07 s`, mean `81.21 s` vs `29.68 s`, `-63.5%`, exceeding the `>= 25%` gate).

2. **A witness or fault probe counts only with positive evidence that the named invariant was violated; tool crash, timeout or start failure fails the coverage run with tests in `tests/coverage_negative.py` (P2)**: Met.
   - `run_cmd_safe` and `verify_quint_invariant_violated` ([scripts/coverage.py:157-214](../../scripts/coverage.py#L157-L214)) require a positive non-zero exit code (rejecting `rc == 0`, `rc < 0` signal crashes, timeouts, and `OSError` start failures) plus ANSI-stripped `[violation] Found an issue`, `error: Invariant violated`, and `❌`/`X`/`[x]` followed by the exact `invariant_name`.
   - `evaluate_mutant` also routes Quint simulation through `verify_quint_invariant_violated` and records tool errors as failures without caching them ([scripts/coverage.py:660-687](../../scripts/coverage.py#L660-L687)).
   - [tests/coverage_negative.py](../../tests/coverage_negative.py#L502-L594) covers missing witness names (`test_21`) and `no_evidence`, `signal_crash`, `timeout`, and `cannot_start` (`test_22`). All `23/23` tests pass in `.raven/workflow/verify.log`, and `test_22` independently passed in `33.494 s`.

3. **Forced-uncached cases of `tests/coverage_negative.py` use their own cache file; a second unchanged run starts no fresh baseline mutant job, and all cases pass both times (P3)**: Met.
   - `run_cov` ([tests/coverage_negative.py:33-63](../../tests/coverage_negative.py#L33-L63)) routes `no_cache=True` (`test_05`, `test_19`, `test_20`) and `isolate_cache=True` (`test_22`) to `work / "mutant_cache.json"`, preserving `.raven/neg_tests/mutant_cache.json` for baseline and ordinary negative cases while leaving production `--no-cache` unchanged.
   - Independent check against `.raven/neg_tests/mutant_cache.json` confirmed `lean_base: rc=0 passed=True fresh=0 cached=6` and `quint_base: rc=0 passed=True fresh=0 cached=5`.

4. **Tests of `engine`, `dictfile`, `core`, `model` and CLI tools are built in groups; executed test names equal the pre-change list; a check fails if a package with tests belongs to no group; memory checks stay fatal (T2)**: Met.
   - [scripts/run_tests.py](../../scripts/run_tests.py) executes the 6 pooled groups (`cli`, `model`, `dict`, `request`, `odin-scan`, `settings`, covering 23 packages including merged `correct`) in a 3-worker pool with `odin_flags.test_flags(root)` (retaining `-o:none` and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`) plus `-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`, and runs the 4 serialized groups (`imk` debug+release, `worker` normal+ASan+TSan inline, `panel` inline, `konbu-ui` inline) sequentially.
   - `check_test_group_coverage` rejects unlisted test packages, ungrouped test packages, single-package groups covering non-entry packages, and serial groups with `all_packages: true` (verified by `test_04`, `test_05`, and `test_06` in [tests/test_packages.py](../../tests/test_packages.py#L371-L465)).
   - Independently ran `run_tests.py --mode pool` and confirmed `expected=112 ran=112 missing=[] extra=[]` across all 23 pooled test packages (the 103 pre-merge tests + 8 in `correct` + 1 in `cmd/konbu-cli`).

5. **The evaluator is built once for `eval:dict`, `eval:typing` and `eval:context` together, and the binary is replaced atomically (P5)**: Met.
   - [mise.toml](../../mise.toml#L78-L118) wires `eval:dict`, `eval:typing`, `eval:context`, and `eval:check` to depend on `build:eval` and run `.raven/konbu-eval` directly.
   - [scripts/build_eval.py](../../scripts/build_eval.py) builds with `odin_flags.base_flags(release=True)`, tracks all repo-local `source_files` and `load_files`, package file listings, flags, `odin_flags.py` SHA-256, Odin version, and output binary SHA-256 (`schema_version = 2`), and replaces both binary and stamp atomically via `os.replace`. Verified in `verify.log` (`konbu-eval up-to-date, skipping rebuild` on both `eval:dict` and `eval:typing`) and by `tests/test_build_eval.py`.

6. **`verify:packages` takes its rules from one package list; core sibling bans follow from directories; unlisted packages fail; every legacy assertion is preserved; forbidden import fixture is rejected (P6)**: Met.
   - [scripts/packages.json](../../scripts/packages.json) holds all 35 packages (including merged `correct`, `tools/odin_scan`, and `tests/panel_bench`).
   - [scripts/verify_packages.py](../../scripts/verify_packages.py) discovers all Odin packages on disk (failing on unlisted or missing packages), derives all `core/*` sibling bans (and `forbid_other_core` rules) from directories under `core/`, drives `darwin_imports.py --portable` from the inventory, and executes `deps.py` in a 3-worker pool with deterministic inventory-order output.
   - Independently ran `tests/test_packages.py` (`6/6` OK, verifying all 32+1 legacy/merged matrix rows, all 56 core sibling bans, forbidden sibling rejection, unlisted package rejection, ungrouped test rejection, and single-package/serial group checks) and `scripts/verify_packages.py` (exit 0, `Darwin imports checked in 96 production files`).

7. **Before/after times of `mise run test` and `mise run coverage` with load average are recorded in `design-docs/measurements.md`**: Met.
   - [design-docs/measurements.md](../../design-docs/measurements.md#L228-L248) records before/after timings and 1m/5m/15m load averages for `mise run test` (`279.44 s` → `166.71 s`) and `mise run coverage` (`518.63 s` warm at load 10–21 → `1,319.24 s` warm at load 46–53, plus `1,948.04 s` cold), alongside all four component comparisons, while preserving the merged `S10b-correct-core` measurements section.

8. **No theorem, invariant, witness, fault probe, test, threshold or gate is removed or weakened, and coverage figures do not fall**: Met.
   - `coverage/thresholds.json`, `coverage/map.json`, `core/*`, `proofs/*`, and `specs/*` are unchanged; all gates in `mise run test`, `mise run coverage`, `mise run verify:packages`, `mise run verify:safety`, `mise run dict:build`, `mise run eval:dict`, and `mise run eval:typing` passed in `.raven/workflow/verify.log`.

---

## Independent Verification Commands Run

- `python3 -B tests/test_build_eval.py && python3 -B tests/test_packages.py && python3 -B scripts/run_tests.py --check-only && python3 -B scripts/verify_packages.py`: PASS (exit 0; `1/1` in `1.711 s`, `6/6` in `0.655 s`, `27 test packages across 10 groups`, `Darwin imports checked in 96 production files`).
- `python3 -B scripts/build_eval.py` + pooled `run_tests.py --mode pool` parity check: PASS (exit 0; `konbu-eval up-to-date, skipping rebuild`, `expected=112 ran=112 missing=[] extra=[]`).
- Baseline cache-hit check + `python3 -B -m unittest -v tests.coverage_negative.CoverageNegativeTests.test_22_quint_tool_crash_timeout_and_cannot_start`: PASS (exit 0; `lean_base: rc=0 passed=True fresh=0 cached=6`, `quint_base: rc=0 passed=True fresh=0 cached=5`, `test_22` `1/1` OK in `33.494 s`).
- Conflict-marker and leftover `.main-version` scan across checkout: PASS (0 conflict markers, 0 `.main-version` files).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **Overall**: `passed = true`; `core_entries_pct = 100.00%` (`59/59`, threshold `>= 100.0%`), `core_mapped_pct = 100.00%` (`59/59`, `0` exemptions, threshold `>= 90.0%`), `mapped_passed_pct = 100.00%` (`71/71`, threshold `>= 100.0%`), `obligations_covered_pct = 100.00%` (`59/59`, threshold `>= 95.0%`), `procs_with_killed_mutant_pct = 100.00%` (`59/59`, threshold `>= 100.0%`), `mutants_killed_pct = 99.41%` (`169/170`, `0` equivalent, threshold `>= 80.0%`), `model_actions_reached_pct = 100.00%` (`21/21`, threshold `>= 100.0%`), `quint_branches_reached_pct = 98.68%` (`150/152`, threshold `>= 95.0%`), `core_lines = 2072/33561` (`6.17%`).
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), all 6 extractions fresh, `50/50` theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`0` equivalent; 1 pre-existing survivor in `dict.find_value`).
- **Quint (`core/compose`, `core/request`)**: `21/21` procedures mapped (`0` exemptions), both extractions fresh, Apalache depth `4` (`compose`) and `7` (`request`) both `apalache_ok = true`, `10/10` witnesses reached with positive violation evidence, `21/21` fault probes passed with positive violation evidence (`timings.quint_witnesses_and_probes_seconds = 62.86 s`, `quint_workers = 3`), `21/21` actions reached (`100.0%`), `150/152` branches reached (`98.68%`: `compose` `100/102`, `request` `50/50`), `63/63` mutants killed (`42/42` in `compose`, `21/21` in `request`, `0` equivalent).
- **Assessment**: Unchanged and strengthened. No core procedures were added or unmapped, no exemptions exist, no proofs/invariants/thresholds were weakened, and Quint witness, fault-probe, and mutant evaluations are now stricter because tool crashes (including signal termination), timeouts, start failures, and missing invariants are positively rejected rather than miscounted as violations.

---

## Findings

None.

# Progress: I7-check-reuse

## Summary

Implemented persistent, atomic, content-addressed reuse of completed Lean proof compilations and Quint Apalache model checks in `scripts/coverage.py`, with always-on Lean axiom/`sorry`/attribute/theorem/obligation verification, per-check reuse/timestamp reporting, per-phase timing breakdown, and full invalidation and corruption test coverage in `tests/coverage_negative.py`. Unchanged `mise run coverage` dropped from `1,101.13 s` (warm mutants only, pre-I7) / `1,570.97 s` (cold) to **`105.08 s`** at load `18.02–18.87` (well under the 5-minute / `300 s` gate at load `< 24`), with all coverage figures unchanged.

## What Was Built

1. **Content-addressed check reuse store (`scripts/coverage.py`)**
   - Added `CheckCacheStore` stored under `.raven/coverage/check_cache/` (`store.json` + SHA-256 content-addressed `blobs/` for Lean `.olean` artifacts, configurable via `--check-cache-dir`).
   - **Quint Apalache check key**: `schema_version`, spec path and SHA-256 of the spec plus every transitive imported `.qnt` file (`collect_quint_files`, parsing `import`/`export ... from "..."` after comment stripping), explicit `extracted` file hash, `module`, `init`, `invariant`, `depth`, canonical CLI options, and tool versions/hashes of `quint` (`--version`), Apalache (`requested_version`, `apalache-mc version`, `apalache.jar` manifest and SHA-256), `java` (`-version`), and `raven-quint` (binary SHA-256).
   - **Lean compiled proof key**: `schema_version`, proof path and SHA-256 of the proof plus every transitive local `.lean` import (`collect_lean_files`), all imported module names, Lean compile options (`["-DwarningAsError=true", "olean"]`), and tool versions/hashes of `lean` (`--version`), `raven-lean` (binary SHA-256), `lean-odin/audit_axioms.py`, and `lean-odin/Audit.lean`.
   - **Completion & failure safety**:
     - Added `verify_apalache_succeeded`, requiring `rc == 0`, no timeout/crash/start error, and both `The outcome is: NoError` and `[ok] No violation found` in output before a Quint Apalache check is accepted or stored.
     - Lean proofs compile into an isolated per-proof staging directory (`raven-lean olean`, which runs `-DwarningAsError=true` and `audit_axioms.py defs` with full kernel replay) before blobs are hashed and stored; failures, timeouts, crashes, and partial runs are never stored.
     - `store.json` and artifact blobs are written atomically (`tmp` + `fsync` + `os.replace`) under a lock immediately after each individual check completes, so an interrupted run resumes from completed checks.
     - On lookup, damaged `store.json`, malformed/incomplete entries, payload mismatches, missing blobs, or SHA-256 mismatches are ignored and the check runs fresh.
   - **Multi-file support in probes and mutants**: Updated `run_fault_probe`, `evaluate_mutant`, and mutant package hashing to copy and hash transitive local `.qnt` and `.lean` imports and honor per-package/per-entry `invariant` and `options`.

2. **Always-on Lean axiom, `sorry`, attribute, and mapped-theorem checks (`scripts/coverage.py`)**
   - Extended generated `CheckAll.lean` with `auditModules`, which runs on every `mise run coverage` invocation (both cache hits and misses) over all non-toolchain imported modules (verified by `realPath` against Lean's sysroot lib directory).
   - Audits every declaration (`12` modules, `4,062` declarations in konbu) using memoized transitive axiom collection (~`2 s` total) for `sorryAx`, custom axioms (`axiomInfo`), disallowed axioms (`Lean.ofReduceBool`, `Lean.trustCompiler`, etc.; only `propext`, `Classical.choice`, `Quot.sound` allowed), `unsafe` declarations (excluding compiler-generated `ctorIdx._impl`), `@[implemented_by]`, `@[extern]`, `@[csimp]`, and non-zero theorem counts per proof module, alongside every mapped theorem and `no_fault` obligation/witness check.

3. **Per-check reuse reporting, `--no-cache`, and per-phase timings (`scripts/coverage.py`, `mise.toml`)**
   - Added `checks.lean_proofs`, `checks.quint_models`, `checks.store_warnings`, `lean_audit`, per-package `proof_reused`/`proof_ran_at` and `apalache_reused`/`apalache_checks`, and `timings.phases` (10 phase timers covering Steps 1–7 and stats) to `.raven/coverage/report.json` and the printed summary table.
   - `--no-cache` (`mise run coverage:full`) bypasses both check reuse and mutant caches. Updated `coverage:full` description in `mise.toml`.

4. **Invalidation, corruption, and always-on audit tests (`tests/coverage_negative.py`)**
   - Updated `run_cov` to support `--check-cache-dir`, `--cache-file`, and `env_overrides`, and fixed `regen_quint_codegen` to resolve symlinked `.raven` paths before invoking `codegen.py`.
   - Added `test_23_check_reuse_quint_invalidation_and_broken_invariant`: verifies initial run, unchanged reuse preserving `ran_at`, `--no-cache`, phase timing keys, invalidation on spec edit, imported `.qnt` file edit, depth change, invariant name change, `init` change, and tool version changes (`quint`, `java`, `apalache`, `raven-quint`), plus catching a broken invariant with a filled store without storing the failure.
   - Added `test_24_check_reuse_lean_invalidation_and_always_audit`: verifies initial run, unchanged reuse preserving `ran_at` with `lean_audit.ran == True`, `--no-cache`, invalidation on proof edit, imported `.lean` file edit, `lean` version change, and `raven-lean` binary change, plus compiling a `sorry`-tainted `.olean` into a matching cache entry and proving the always-on `CheckAll.lean` audit still rejects `sorryAx` on a cache hit.
   - Added `test_25_check_reuse_damaged_store_and_failures_not_stored`: verifies truncated JSON `store.json`, damaged Quint entry (`complete: false`), corrupted Lean `.olean` blob (SHA-256 mismatch), incomplete exit-0 Apalache output, and timed-out Apalache (`--apalache-timeout 1`) are ignored or rejected and never stored.

5. **Documentation (`design-docs/design.md`, `design-docs/measurements.md`)**
   - Updated design §15.1 to document check reuse keys, always-on Lean axiom/`sorry`/theorem checks, atomic store persistence, per-phase timings, and `--no-cache`.
   - Recorded cold, unchanged (heavy load and load `< 24`), one-changed-Quint-model, and one-changed-Lean-proof timings with load averages in `design-docs/measurements.md`.

## Commands Run and Results

| Command | Result | Key Metrics / Timing |
|---|---|---|
| `python3 -B -m unittest -v tests.coverage_negative.CoverageNegativeTests.test_23_... test_24_... test_25_...` | PASS (exit 0) | All 3 new check-reuse suites passing (`test_23`: `99.42 s`; `test_24` & `test_25` verified) |
| `mise run verify:packages` | PASS (exit 0) | `5.04 s` (`100` production files, `35` packages) |
| `mise run verify:safety` | PASS (exit 0) | `3.96 s` (`136` files, `0` findings, `6/6` checker tests, `7/7` example tests) |
| `mise run test` | PASS (exit 0) | `647.19 s` (load `26.78 → 27.86`; `26/26` `tests/coverage_negative.py` passing) |
| `mise run coverage` (cold fill) | PASS (exit 0) | `1,570.97 s` (load `33.37 → 41.65`; `0/6` Lean, `0/7` Quint reused; `step3=272.31 s`, `step4=3.26 s`, `step5b=587.66 s`, `step7=589.70 s`) |
| `mise run coverage` (unchanged, heavy load) | PASS (exit 0) | `171.02 s` (load `39.39 → 23.07`; `6/6` Lean, `7/7` Quint reused; `step3=0.18 s`, `step4=3.54 s`, `step5b=0.80 s`) |
| `mise run coverage` (one changed Quint model: `specs/request_spec.qnt`, restored via `trap`) | PASS (exit 0) | `216.98 s` (load `22.32 → 15.63`; `6/6` Lean, `6/7` Quint reused; only `request_spec` ran in `106.41 s`) |
| `mise run coverage` (one changed Lean proof: `proofs/TextProofs.lean`, restored via `trap`) | PASS (exit 0) | `147.76 s` (load `14.31 → 19.59`; `5/6` Lean, `7/7` Quint reused; only `TextProofs.lean` compiled in `22.36 s`) |
| `mise run coverage` (unchanged, load `< 24`) | PASS (exit 0) | **`105.08 s`** (load `18.02/19.05/23.14 → 18.87/18.85/22.57`; gate ≤ `300 s` **PASS**; `6/6` Lean, `7/7` Quint reused; `lean_audit`: `12` modules / `4,062` decls ok; `74/74` core mapped, `91/91` passed, `74/74` obligations, `32/32` actions, `270/272` branches, `213/215` mutants killed) |

## Unverified

- Full repository `mise run coverage:full` (`--no-cache`) was not run separately after the cold-fill run (which ran all `6/6` Lean proofs, `7/7` Quint Apalache checks, and `215/215` mutants fresh from empty stores); `--no-cache` bypassing a populated check store was verified directly in `test_23` and `test_24` of `tests/coverage_negative.py`.
- Process kill (`SIGINT`/`SIGKILL`) mid-run resume of full repository `mise run coverage` was not executed directly; atomic per-check `store.json` flushing after every completed check and tolerance of damaged/partial stores are implemented in `CheckCacheStore` and verified on fixtures in `test_25`.

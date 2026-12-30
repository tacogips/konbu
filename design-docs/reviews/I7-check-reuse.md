# Independent Implementation Review: I7-check-reuse

Date: 2026-12-28  
Slice: `I7-check-reuse` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/I7-check-reuse.md))  
Reviewed against: [requirements.md](../requirements.md) (R9, R10), [design.md](../design.md) (Section 15), [measurements.md](../measurements.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **A model check is reused only if it ended successfully and completely, and only for the same content (spec + imports, extracted file, module, initial state, invariant, depth, options, and versions of `quint`, Apalache, Java, `raven-quint`); same for compiled Lean proofs with their imports, tool versions and options; checks for axioms, `sorry` and mapped theorems run every time**: **Met.**
   - **Quint Apalache reuse** ([scripts/coverage.py:257-644](../../scripts/coverage.py#L257-L644), [scripts/coverage.py:685-773](../../scripts/coverage.py#L685-L773), [scripts/coverage.py:1890-2006](../../scripts/coverage.py#L1890-L2006)):
     - `verify_apalache_succeeded` rejects timeouts, start failures, signal crashes (`rc < 0`), non-zero exits, and incomplete exit-0 runs unless both `"The outcome is: NoError"` and `"[ok] No violation found"` appear in ANSI-stripped output.
     - `collect_quint_files` hashes the spec, explicit `extracted` file, and every transitive local `import`/`export ... from "..."` file after stripping `//` and `/* */` comments; unresolved imports (`missing_imports`) disable reuse.
     - `payload` includes `schema_version`, `pkg`, `spec`, `extracted`, `files`, `missing_imports`, `module`, `init`, `invariant`, `depth`, canonical CLI `options`, and `tool_versions` from `probe_quint_verify_tools` (`quint --version`, Apalache `requested_version` / `apalache-mc version` / `apalache.jar` manifest version & SHA-256, `java -version`, and `raven-quint` binary SHA-256). `CheckCacheStore.lookup_quint` requires `schema_version`, `kind == "quint_apalache"`, `status == "ok"`, `complete is True`, matching key, and exact `payload == expected_payload`.
   - **Lean compiled proof reuse** ([scripts/coverage.py:509-550](../../scripts/coverage.py#L509-L550), [scripts/coverage.py:645-683](../../scripts/coverage.py#L645-L683), [scripts/coverage.py:775-855](../../scripts/coverage.py#L775-L855), [scripts/coverage.py:1621-1776](../../scripts/coverage.py#L1621-L1776)):
     - `collect_lean_files` hashes the proof file and every transitive local `.lean` import after stripping `--` and nested `/- ... -/` comments, plus all imported module names.
     - `payload` includes `schema_version`, `proof`, `files`, `imports`, `options` (`["-DwarningAsError=true", "olean"]`), and `tool_versions` (`lean --version`, `raven-lean` binary SHA-256, `lean-odin/audit_axioms.py` SHA-256, `lean-odin/Audit.lean` SHA-256).
     - `CheckCacheStore.lookup_lean` verifies `status == "ok"`, `complete is True`, exact `payload == expected_payload`, safe relative paths (rejecting `..`, leading `/`, `\`, and non-Lean suffixes via `_safe_lean_artifact_rel`), presence of the target `.olean`, and per-blob SHA-256 against `blobs/<sha256>`.
   - **Always-on Lean axiom, `sorry`, attribute, theorem, and obligation audit** ([scripts/coverage.py:1020-1122](../../scripts/coverage.py#L1020-L1122), [scripts/coverage.py:1778-1888](../../scripts/coverage.py#L1778-L1888)):
     - Generated `CheckAll.lean` executes on every run (both hits and misses), running `auditModules` across every non-toolchain imported module (resolved by `IO.FS.realPath` against Lean's sysroot `lib`) and `runChecks` over every mapped theorem and `no_fault` obligation/witness.
     - Audits `12` modules and `4,062` declarations in konbu (`lean_audit.ran = true`, `lean_audit.ok = true`, `problems = []` in `.raven/coverage/report.json`) for `sorryAx`, custom axioms, disallowed axioms (allowing only `propext`, `Classical.choice`, `Quot.sound`), `unsafe` declarations (excluding compiler-generated `ctorIdx._impl`), `@[implemented_by]`, `@[extern]`, `@[csimp]`, and non-zero theorems per proof module. Directly verified on a tampered cached `.olean` in `test_24h`.

2. **A failure, timeout, crash or partial run is never stored; the store is written atomically after each check, so a stopped run continues from there**: **Met.**
   - Failed, timed-out, crashed, or incomplete Lean compilations and Apalache checks return before `put_lean` / `put_quint` is called.
   - Lean proofs compile into isolated per-proof staging directories (`lean_stage`); `put_lean` writes content-addressed blobs via `atomic_write_bytes` (`.tmp.<pid>.<tid>` + `flush` + `os.fsync` + `os.replace`) before atomically updating `store.json` under `self.lock`.
   - `put_quint` atomically flushes `store.json` immediately after each individual Apalache check completes (including each of the 5 `verify_modules` entries of `specs/fix_spec.qnt`).

3. **Tests in `tests/coverage_negative.py` verify invalidation on spec, imported file, depth, invariant, and tool version changes, catching a broken invariant with a filled store, and ignoring a damaged store entry**: **Met.**
   - [tests/coverage_negative.py:619-1072](../../tests/coverage_negative.py#L619-L1072) adds `test_23` (Quint reuse, `ran_at`, `--no-cache`, phase timings, spec edit, imported `.qnt` edit, depth, invariant, `init`, `quint`/`java`/`apalache`/`raven-quint` version changes, broken invariant with filled store and unchanged `store.json`), `test_24` (Lean reuse, `ran_at`, `lean_audit`, `--no-cache`, proof edit, imported `.lean` edit, `lean`/`raven-lean` version changes, `sorryAx` caught on cache hit), and `test_25` (truncated `store.json`, `complete: false` entry, corrupted `.olean` blob SHA-256 mismatch, incomplete exit-0 Apalache output, and timed-out Apalache).
   - Independently executed `test_23`, `test_24`, and `test_25`: `Ran 3 tests in 270.248s — OK` (exit 0); all `26/26` negative tests also passed in `.raven/workflow/verify.log`.

4. **The report says for each check whether it ran or was reused and when it ran; `--no-cache` runs everything**: **Met.**
   - `.raven/coverage/report.json` reports `checks.lean_proofs` (6 entries), `checks.quint_models` (7 entries), `checks.store_warnings`, `lean_audit`, `no_cache`, and per-package `proof_reused`/`proof_ran_at` and `apalache_reused`/`apalache_checks`, each with `reused`, `status`, `ran_at`, `elapsed_seconds`, `original_elapsed_seconds`, and `cache_key`. The printed summary displays reuse status and `ran_at` for every check.
   - `--no-cache` ([mise.toml:47-50](../../mise.toml#L47-L50), `mise run coverage:full`) disables both check-reuse and mutant caches and is tested in `test_23c` and `test_24c`.

5. **Phase timings are in the report; unchanged, one-changed-Quint, and one-changed-Lean times with load averages are in `design-docs/measurements.md`; unchanged run takes <= 5 minutes at load < 24**: **Met.**
   - `timings.phases` records all 10 phases (`step1_enumerate_seconds` through `step7_mutants_seconds` and `stats_seconds`) in `.raven/coverage/report.json` and the printed summary.
   - [design-docs/measurements.md:250-263](../../design-docs/measurements.md#L250-L263) records cold fill (`1,570.97 s` at load `33.37 -> 41.65`), unchanged heavy load (`171.02 s` at load `39.39 -> 23.07`), unchanged load `< 24` (`105.08 s` at load `18.02 -> 18.87`, gate `<= 300 s` PASS), one changed Quint model (`specs/request_spec.qnt`, `216.98 s` at load `22.32 -> 15.63`, `6/6` Lean + `6/7` Quint reused), and one changed Lean proof (`proofs/TextProofs.lean`, `147.76 s` at load `14.31 -> 19.59`, `5/6` Lean + `7/7` Quint reused).
   - Independently corroborated by `.raven/workflow/verify.log` (`mise run coverage`: `109.42 s` / `109.79 s` wall at load `17.04 / 18.81 / 21.07` with `6/6` Lean and `7/7` Quint reused) and the `15` verified entries in `.raven/coverage/check_cache/store.json`.
   - Verified `specs/request_spec.qnt` and `proofs/TextProofs.lean` were restored byte-for-byte after the one-file-changed measurements.

6. **No theorem, invariant, witness, fault probe, depth, test, threshold or gate is removed or weakened, and the coverage figures do not fall**: **Met.**
   - [coverage/thresholds.json](../../coverage/thresholds.json), [coverage/map.json](../../coverage/map.json), `core/*`, `proofs/*`, and `specs/*` are unchanged, and every coverage figure matches the pre-I7 (`S10a-fix-core`) baseline identically.

---

## Independent Verification Commands Run

- `python3 -B -m unittest -v tests.coverage_negative.CoverageNegativeTests.test_23_check_reuse_quint_invalidation_and_broken_invariant tests.coverage_negative.CoverageNegativeTests.test_24_check_reuse_lean_invalidation_and_always_audit tests.coverage_negative.CoverageNegativeTests.test_25_check_reuse_damaged_store_and_failures_not_stored`: PASS (exit 0; `Ran 3 tests in 270.248s`, `OK`).
- Direct unit assertions on `scripts/coverage.py` (`parse_quint_import_paths`, `parse_lean_imports`, `verify_apalache_succeeded`, `_safe_lean_artifact_rel`, `collect_quint_files`, `collect_lean_files`) and integrity verification of `.raven/coverage/check_cache/store.json` + `blobs/`: PASS (exit 0; `15` entries, `14` Lean artifact blob references verified by SHA-256).
- Extraction and codegen freshness across all 9 `core/*` packages (`./bin/raven-ir check-lean`/`check-quint` and `quint-odin/codegen.py check`): PASS (exit 0; all 9 extractions and 3 replay codegens up to date).
- `python3 -B scripts/verify_packages.py && python3 -B .agents/odin-safety/check.py`, `python3 -B tests/test_packages.py && python3 -B .agents/odin-safety/test_check.py`, `python3 -B scripts/run_tests.py --check-only && python3 -B tests/test_build_eval.py`: PASS (exit 0; `100` production files checked, `136` files / `0` safety findings, `28` test packages across `11` groups).
- Conflict-marker, `.main-version`, and timestamp audit: PASS (0 conflict markers, 0 `.main-version` files; all slice edits `<= 17:02:48` predate `.raven/coverage/report.json` at `17:23:16` and `.raven/workflow/verify.log` at `17:23:23`).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `elapsed_seconds = 109.42`, load `17.04 / 18.81 / 21.07`):

- **Overall (9 `core/*` packages, 74 procedures)**:
  - `core_entries_pct`: `100.00%` (`74/74`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`74/74`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`91/91`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`74/74`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.07%` (`213/215` counted, `0` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.00%` (threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`74/74`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`32/32`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `99.26%` (`270/272`, threshold `>= 95.0%`)
  - `core_lines`: `2,499/34,865` (`7.17%`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 12`, `checked_declarations = 4,062`, `problems = []`
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), `6/6` extractions fresh, `6/6` compiled proofs reused with always-on `CheckAll.lean` audit passing (`12` modules / `4,062` declarations), `50/50` functional theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`0` equivalent; 1 pre-existing survivor in `dict.find_value`).
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `36/36` procedures mapped (`0` exemptions), `3/3` extractions fresh, `7/7` Apalache model checks reused (`compose_spec` depth `4`, `fix_check_spec` / `fix_reject_spec` / `fix_apply_spec(init_low/init_high/init_single)` depth `4`, `request_spec` depth `7`; all `apalache_ok = true`), `19/19` witnesses reached, `36/36` fault probes passed, `32/32` model actions reached (`100.0%`), `270/272` branches reached (`99.26%`: `compose` `100/102`, `fix` `120/120`, `request` `50/50`), `107/108` mutants killed (`0` equivalent; 1 pre-existing survivor in `fix.revert`).
- **Assessment**: Coverage is unchanged and sound. No core procedures were added or unmapped, zero exemptions exist, no proofs/invariants/thresholds/depths/witnesses were weakened, and Lean axiom/`sorry`/attribute/theorem/obligation checks, extraction freshness, Quint typechecking, witnesses, fault probes, and replay still execute on every invocation.

---

## Findings

None.

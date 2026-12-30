# L8-true-coverage Progress

Date: 2026-12-28
Slice: `L8-true-coverage` ("Proofs, coverage and parity count only what was shown")
Findings addressed: `LE2`, `LE4`, `LE7`, `LE8`, `LE9`, `LE10` (`design-docs/reviews/astra-6.3-logic/evidence.md`) and `LT15` (`design-docs/reviews/astra-6.3-logic/typing.md`).

## Pre-Fix Reproductions (All 7 Findings Failed on Unmodified Code)

Every finding was first reproduced by a test added to the repository's test suites and executed against the unmodified code before any production fix was made:

| Finding | Reproducing Test | Result on Unmodified Code |
|---|---|---|
| `LE2` | `tests/coverage_negative.py`: `test_26_le2_crashed_and_failed_mutant_checkers` (`lean_sigkill`, `lean_exit1_no_diag`, `apalache_exit1_no_diag`) | **FAILED as expected**: `rc = 0` on all three subtests; SIGKILL (`-9`) and diagnostic-free `exit 1` in `raven-lean` credited `6/6` kills, and diagnostic-free `exit 1` in `raven-quint verify` (Apalache) credited `5/5` kills (`AssertionError: 0 == 0`). |
| `LE4` | `tests/coverage_negative.py`: `test_27_le4_reflexive_theorem_with_valid_no_fault` (`Tiny.inc_refl : inc x = inc x := rfl` alongside valid `Tiny.inc_ok` + `Tiny.inc_ok_witness`) | **FAILED as expected**: `rc = 0`, `mapped_passed_pct = 100.00%`, `procs_with_killed_mutant_pct = 100.00%`, `mutants = 5/6` (`AssertionError: 0 == 0`). |
| `LE7` | `tests/coverage_negative.py`: `test_28_le7_nested_loose_and_empty_core_layouts` (`nested`, `loose`, `empty`) | **FAILED as expected**: `rc = 0` on all three subtests; `nested` (`core/tiny/sub/child.odin`) and `loose` (`core/loose.odin`) both reported `core_entries_pct = 100.00%` while inflating `Core lines` from `17/17` to `22/22`, and `empty` reported `100.00%` with `0/0` core lines. |
| `LE8` | `cmd/konbu-dict/dict_test.odin`: `test_boundary_penalty_limits_le8` | **FAILED as expected**: `build_dictionary` accepted boundary penalties `32768` and `65535`, and `verify_dictionary` accepted binary-corrupted penalty entries `32768` and `65535`. |
| `LE9` | `tests/test_parity.py`: `test_load_eval_bin_rejects_truncation_at_every_boundary`, `test_compare_eval_rejects_short_unequal_and_equally_truncated_sets` | **FAILED as expected**: `load_eval_bin` accepted empty files, 0/1/5999-logit truncated records, and out-of-range `argmax`; `compare_eval` silently accepted 0- and 1-logit candidate/reference vectors (`FAILED (failures=7, errors=1)`). |
| `LE10` | `tests/coverage_negative.py`: `test_29_le10_compose_witness_provenance` (`step_only_scores`) | **FAILED as expected**: `quint run specs/compose_spec.qnt --main compose_spec --backend rust --step do_scores --max-steps 1` violated both `classic_after_space_witness` and `round2_fail_applies_round1_witness` from seeded initial states without ever running `TypeKana` or `Space`. |
| `LT15` | `cmd/konbu-dict/dict_test.odin`: `test_romaji_output_limits_lt15`; `engine/session_test.odin`: `test_kana_emit_overflow_not_swallowed_lt15` | **FAILED as expected**: `build_dictionary` accepted 13-byte and 33-byte (`11 × あ`) romaji outputs, `verify_dictionary` accepted binary-corrupted `out_len = 13`, and `engine.session_key` silently swallowed the `u` key (`err == .None`, `st.marked == ""`). |

## What Was Built

1. **Positive-evidence mutation checking and v2 cache (`LE2`) — `scripts/coverage.py`**:
   - Added `verify_apalache_mutant_result` requiring positive Apalache counterexample evidence (`[violation] Found an issue`, `error: found a counterexample`, and `❌ <invariant>`) for kills and positive `NoError` + `[ok] No violation found` confirmation for survivors; signals, timeouts, start failures, incomplete `rc=0`, and diagnostic-free non-zero exits classify as `"error"` and fail coverage.
   - Added `verify_lean_mutant_result` requiring genuine Lean proof diagnostics (`<file>.lean:<line>:<col>: error...`) in the proof files (rejecting signal crashes, timeouts, start failures, missing imports / infrastructure errors, and diagnostic-free exits as `"error"`). Wrapped `raven-ir`, `raven-lean`, `quint`, and `raven-quint` calls in `evaluate_mutant` with `run_cmd_safe` and propagated `apalache_timeout`.
   - Upgraded mutant simulation to `--max-samples 2000` (so `compose.undo_done` is killed directly in simulation instead of hitting slow Apalache fallback).
   - Versioned the mutant cache (`MUTANT_CACHE_SCHEMA_VERSION = 2`, wrapper `{"schema_version": 2, "entries": {...}}`) so legacy caches are ignored and every mutant re-ran fresh; `"error"` results are never cached, and valid results flush atomically.
2. **Reflexive/tautological theorem rejection and functional-theorem mutation attribution (`LE4`) — `scripts/coverage.py`**:
   - Added `isTautologicalForTarget` in generated `CheckAll.lean`: replaces the extracted procedure constant with an opaque local variable `fAbs` and rejects theorems whose elaborated conclusion is `True`, definitionally reflexive `Eq`/`HEq`/`Iff`, trivial `∃ y, f x = y`, or restates a hypothesis.
   - Exported `decl_ranges` (via `Lean.findDeclarationRanges?`) and per-procedure `functional_cone` (transitive local proof dependencies of mapped functional theorems) from `CheckAll.lean`.
   - Attributed Lean mutant error lines to enclosing declarations and required every Lean-mapped procedure to have at least one mutant breaking a declaration in its functional theorem dependency cone (`functional_killed == true`), while preserving independent safety-proof kills in overall mutation metrics.
   - Verified all `50 / 50` existing mapped Lean theorems across all `38` Lean procedures pass both checks (`106 / 106` Lean kills are genuine functional kills).
3. **Recursive `core/` layout enforcement and stats cross-check (`LE7`) — `tools/odin_scan/main.odin`, `scripts/coverage.py`**:
   - Updated Step 1 in `scripts/coverage.py` to walk `core/` recursively, explicitly failing loose root-level production `.odin` files, nested packages (`core/a/b/...`, also reporting unmapped procedures inside), empty package directories, and empty procedure inventories.
   - Added `core_files` to `odin_scan stats` (`tools/odin_scan/main.odin`) and cross-checked `stats["core_files"]` against Step 1's enumerated production files on every run.
4. **Strict parity binary loading and comparison (`LE9`) — `scripts/parity.py`, `tests/test_parity.py`**:
   - Hardened `load_eval_bin` to require exact 8-byte headers, non-empty in-range token sequences, in-range `argmax_id`, exact `4 * expected_vocab_size` logit bytes per record, non-empty record lists, and exact `expected_prompts` counts.
   - Hardened `compare_eval` to reject empty record lists, mismatched or unexpected record counts (`expected_prompts`), unequal or unexpected logit vector lengths (`expected_vocab_size`), empty token/logit vectors, and out-of-range argmax indices. Wired `expected_prompts=len(prompts)` and `expected_vocab_size=VOCAB_SIZE` through `run_model_parity`.
5. **Witness provenance in `compose_spec` (`LE10`) — `specs/compose_spec.qnt`, `replay/compose/compose_types.gen.odin`, `replay/compose/compose_adapter.gen.odin`**:
   - Preserved all 6 initial states (`Init(0..5)`) for full invariant coverage, and added provenance ghost variables (`normal_start`, `req_issued_gen`, `space_converted_gen`, `round2_requested_gen`) requiring a normal initial state (`k in {0, 1}`), an observed issued request, and generation-matched `Space` / round-1 `Scores` transitions before `saw_classic_after_space` and `saw_round2_fail_applied` can fire.
   - Grouped `do_enter`/`do_escape` with `do_erase`/`do_choose`/`do_finish` in `step` (same 14 actions, zero duplicates) so `round2_fail_applies_round1_witness` is reliably reached in simulation (`791` samples, `0.99 s`), added deterministic `classic_after_space_traceTest` and `round2_fail_traceTest` runs, and regenerated `replay/compose` codegen.
6. **Dictionary penalty bounds, romaji rule bounds, and checked kana emission (`LE8`, `LT15`) — `dictfile/format.odin`, `cmd/konbu-dict/builder.odin`, `cmd/konbu-dict/verify.odin`, `engine/engine.odin`, `engine/session.odin`, `engine/session_keys.odin`, `cmd/konbu-eval/typing.odin`, `cmd/konbu-eval/context.odin`**:
   - Exported `dictfile.MAX_PENALTY` (`32767`), `MAX_ROMAJI_RULES` (`4096`), `MAX_ROMAJI_IN_BYTES` (`4`), `MAX_ROMAJI_CARRY_BYTES` (`4`), `MAX_ROMAJI_OUT_BYTES` (`12`), and `MAX_KANA_EMIT_BYTES` (`32`, bounding worst-case `Rule + Raw(<=8) + Rule`), with compile-time `#assert` parity checks against `core/lattice` and `core/kana` in `engine`.
   - Enforced `penalty <= MAX_PENALTY` and romaji rule input/output/carry/UTF-8 bounds in both `cmd/konbu-dict/builder.odin` and `cmd/konbu-dict/verify.odin`.
   - Updated `append_kana_emit`, `kana_feed_byte`, and `kana_flush_state` to report `ok: bool`, leave `kana.State` untouched on unpack failure, and return `engine.Error.Bad_Romaji` instead of silently swallowing keys.
   - Verified the pinned Mozc dictionary builds deterministically to the exact same bytes (`75,513,856` bytes, SHA-256 `f387926c82592ccedcad7caee58a9edc58aefe4f7ef2a3297bbd0068f6a88bca`).
7. **Documentation and measurements**:
   - Updated `design-docs/design.md` (Sections 4.2 and 15.1) and recorded the fresh mutation comparison against `169 / 170` in `design-docs/measurements.md`.

## Verification Commands and Results

- `timeout -k 5 900 mise run verify:packages`: **PASS** (`Darwin imports checked in 100 production files`, `5.55 s`).
- `timeout -k 5 900 mise run verify:safety`: **PASS** (`odin safety: 136 files, 0 findings`, 6 safety unit tests + 7 Odin example tests, `4.45 s`).
- `timeout -k 5 900 mise run dict:build`: **PASS** (`.raven/konbu.dict`: `75,513,856` bytes, SHA-256 `f387926c82592ccedcad7caee58a9edc58aefe4f7ef2a3297bbd0068f6a88bca`, deterministic `cmp`, `verify ok`, `check-source ok`, `16.39 s`).
- `timeout -k 5 900 mise run eval:dict`: **PASS** (`mozc top-1 = 71.01%`, `reading_err=0`, `prot_err=0`, `path_ok_err=0`, `feas_err=0`, `inc_err=0`, `p50=0.0213 ms`, `phys_footprint=3.14 MB`).
- `timeout -k 5 900 mise run model:fetch all`: **PASS** (`zenz-v3.5-xsmall` + `nagamochi-v1-stage2`, `10.83 s`).
- `timeout -k 5 900 mise run model:parity all`: **PASS** (all 10 logit/reuse/backend comparisons + `5,416` tokenizer chars with `0` mismatches for both `zenz-v3.5-xsmall` and `nagamochi-v1-stage2`, `347.55 s`).
- `./bin/raven-quint verify specs/compose_spec.qnt --main compose_spec --invariant safe --max-steps 4`: **PASS** (`The outcome is: NoError`, `[ok] No violation found`, `384.69 s` standalone; `271.57 s` cached in `check_cache/store.json`).
- `timeout -k 5 1200 mise run coverage` (all `215` mutants fresh under `schema_version = 2`, load `31.05 -> 28.61`): **PASS** (`1,181.99 s`, `passed = true`; `core_entries_pct = 100.00%`, `core_mapped_pct = 100.00%` [74/74], `mapped_passed_pct = 100.00%` [91/91], `procs_with_killed_mutant_pct = 100.00%` [74/74], `mutants_killed_pct = 99.07%` [213/215; 169/170 = 99.41% on original 8 packages; 106/106 Lean kills functional], `obligations_covered_pct = 100.00%` [74/74], `model_actions_reached_pct = 100.00%` [32/32], `quint_branches_reached_pct = 100.00%` [272/272]).
- `timeout -k 5 600 mise run test` (load `16.45 -> 47.40`): **PASS** (`480.32 s`; `verify:packages`, `verify:safety`, `build_paths.py`, `test_harness_timeout.py`, `test_fetch.py`, `test_parity.py` [7/7], `test_eval_context.py`, `test_eval_check.py`, `test_build_eval.py`, `test_packages.py`, all Odin test groups including `cmd/konbu-dict` [5/5] and `engine` with `test_kana_emit_overflow_not_swallowed_lt15`, `worker` ASan/TSan, `imk`, `panel`, `app/konbu-ui`, `test_ui.py`, and `tests/coverage_negative.py` [30/30 OK in `441.09 s`]).

### Post-Merge with `main` (`I2-engine-candidates` + `coverage_negative.py` runner)

Resolved merge conflicts in `design-docs/measurements.md` (kept both the `I2-engine-candidates` section from `main` and the `L8-true-coverage` fresh mutation verification section from this lane) and `tests/coverage_negative.py` (kept `main`'s isolated per-test subprocess runner `run_all()` with `KONBU_NEG_CACHE` and removed the redundant `_run_suite_parallel()`, keeping all 30 tests including `test_26`..`test_29`). Verified zero remaining conflict markers or `.main-version` files, and re-ran:
- `timeout -k 5 900 mise run verify:packages`: **PASS** (`4.89 s`, `Darwin imports checked in 100 production files`).
- `timeout -k 5 900 mise run verify:safety`: **PASS** (`4.02 s`, `odin safety: 137 files, 0 findings`).
- `timeout -k 5 900 mise run dict:build`: **PASS** (`19.11 s`, `.raven/konbu.dict` = `75,513,856` bytes, deterministic `cmp`, `verify ok`, `check-source ok`).
- `timeout -k 5 900 mise run eval:dict`: **PASS** (`17.15 s`, `mozc top-1 = 71.01%`, `reading_err=0`, `prot_err=0`, `path_ok_err=0`, `feas_err=0`, `inc_err=0`, `p50=0.0115 ms`, `phys_footprint=3.02 MB`).
- `timeout -k 5 600 mise run test`: **PASS** (`536.25 s`; all package/safety/Python/Odin/ASan/TSan/UI tests + `tests/coverage_negative.py` `Ran 30 tests, 0 failed`).

### Post-Merge with `main` (`I1-commit-safety`)

Resolved merge conflicts in all 6 listed files while preserving the full semantics of both `I1-commit-safety` and `L8-true-coverage` (zero remaining conflict markers or `.main-version` files):
- `engine/session_keys.odin`: kept `main`'s `probe_kana` / `probe_state` commit-safety probing in `flush_pending_into_compose` and `handle_char_key` while using `[MAX_KANA_EMIT_BYTES]u8` and returning `Error.Bad_Romaji` when `kana_flush_state` / `kana_feed_byte` report `!kana_ok`.
- `engine/session_test.odin`: kept both `test_kana_emit_overflow_not_swallowed_lt15` (with its closing `pending_len == 0` assertion) and `test_h1_40_settled_kana_plus_pending_n_atomic_commits`.
- `scripts/coverage.py`: kept `verify_apalache_mutant_result` with `timeout=apalache_timeout` (default `900` s) and incremental atomic writes of the `schema_version = 2` mutant cache wrapper.
- `specs/compose_spec.qnt`: kept `main`'s staged-commit ghost variables (`unknown_inserted`, `pending_enter`, `pending_failed_once`), `do_commit_done`, and witnesses (`commit_failed_then_confirmed_witness`, `commit_unknown_witness`) alongside `LE10`'s provenance ghost variables (`normal_start`, `req_issued_gen`, `space_converted_gen`, `round2_requested_gen`), `init_normal`, and deterministic trace tests (`classic_after_space_traceTest`, `round2_fail_traceTest`); updated `do_commit_done` with provenance tracking and `init_normal` with `I1`'s variables; balanced `step` grouping so all 9 witnesses trigger reliably.
- `replay/compose/compose_types.gen.odin` & `replay/compose/compose_adapter.gen.odin`: regenerated cleanly with `python3 -B vendor/raven/quint-odin/codegen.py generate replay/compose/raven.model.json` and verified up to date via `codegen.py check`.

Re-verified post-merge:
- `python3 -B vendor/raven/quint-odin/codegen.py check replay/compose/raven.model.json`: **PASS** (`codegen: 2 files up to date`).
- `./bin/raven-quint check specs/compose_spec.qnt` & `quint test --main compose_spec specs/compose_spec.qnt`: **PASS** (`2 passing`: `classic_after_space_traceTest`, `round2_fail_traceTest`).
- All 9 `compose_spec` reachability witnesses (`quint run --backend rust --max-steps 50 --max-samples 5000 --seed 42`): **PASS** (all 9 violated in `91–412 ms`).
- `./bin/raven-quint verify specs/compose_spec.qnt --main compose_spec --invariant safe --max-steps 4`: **PASS** (`The outcome is: NoError`, `[ok] No violation found`, `202.72 s`, 15 transitions / 28 VCs).
- `timeout -k 5 900 mise run verify:packages`: **PASS** (`3.73 s`, `Darwin imports checked in 100 production files`).
- `timeout -k 5 900 mise run verify:safety`: **PASS** (`3.12 s`, `odin safety: 137 files, 0 findings`).
- `timeout -k 5 900 mise run dict:build`: **PASS** (`18.82 s`, `.raven/konbu.dict` = `75,513,856` bytes, deterministic `cmp`, `verify ok`, `check-source ok`).
- `timeout -k 5 900 mise run eval:dict`: **PASS** (`18.73 s`, `mozc top-1 = 71.01%`, `reading_err=0`, `prot_err=0`, `path_ok_err=0`, `feas_err=0`, `inc_err=0`, `p50=0.0150 ms`, `phys_footprint=3.06 MB`).
- `timeout -k 5 600 mise run test`: **PASS** (`364.74 s`; all package/safety/Python/Odin/ASan/TSan/UI tests including `engine` `46/46` + `tests/coverage_negative.py` `Ran 30 tests, 0 failed`).
- `timeout -k 5 1200 mise run coverage`: **PASS** (`463.60 s`, `passed = true`; `core_entries_pct = 100.00%` [75/75], `core_mapped_pct = 100.00%` [75/75], `mapped_passed_pct = 100.00%` [92/92], `procs_with_killed_mutant_pct = 100.00%` [75/75], `mutants_killed_pct = 99.08%` [215/217 non-equivalent; 1 equivalent = `0.46%`], `obligations_covered_pct = 100.00%` [75/75], `model_actions_reached_pct = 100.00%` [33/33], `quint_branches_reached_pct = 98.96%` [285/288]).

## What Remains Unverified

- Nothing in scope of `L8-true-coverage`. (Real installed InputMethodKit behaviour remains owner-verified per `docs/manual-check.md`.)

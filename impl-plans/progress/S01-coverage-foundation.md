# S01-coverage-foundation Progress

Date: 2026-12-27

## Built

1. **Template cleanup & build configuration**
   - Removed starter sample directories and files: `counter/`, `examples/` (`gate_controller`, `fixed_arrays`, `kv_lease`, `counter_declarative`), `proofs/Verified.lean`, `specs/counter.qnt`, `specs/itf_showcase.qnt`, `specs/kv_lease.qnt`, `replay/main.odin`, `lean-odin/lean.odin`, `src/main.odin`, and Raven sample tests (`tests/negative.py`, `tests/stage2_itf.py`, `tests/stage3_quint_connect.py`, `tests/tamper_kv.py`, `tests/itf/`, `tests/codegen_negative/`, `tests/regression/`, `tests/parity_native/`).
   - Preserved `lean-odin/` symlinks (`Audit.lean`, `audit_axioms.py`, `bindings.py`, `runtime.c`) and root symlinks `ir` and `quint-odin`; verified `python -B scripts/raven-setup.py` succeeds.
   - Added [scripts/odin_flags.py](../../scripts/odin_flags.py) holding the canonical konbu compiler flags (`-collection:konbu=...`, `-collection:gekko=vendor/gekko`, `-collection:raven=vendor/raven/tests/parity_native`, `-custom-attribute:raven_checked,raven_wrap`, `-vet`, `-o:none` / `-o:speed`).
   - Updated [mise.toml](../../mise.toml) and [README.md](../../README.md): removed sample tasks (`build`, `run`, `verify`, `prove`, `replay`, `model`, `test:itf`, `test:quint`, `verify:lean`), added `coverage` and `coverage:full`, and updated `test`, `verify:packages`, and `verify:safety` for the konbu package layout.

2. **`core/text` (Lean-verified package)**
   - Implemented [core/text/text.odin](../../core/text/text.odin) with `lead_units` (private), `unit_count`, `utf16_of_byte`, `byte_of_utf16`, `range_ok`, `shift_range`, and `sentence_end`, plus unit tests in [core/text/text_test.odin](../../core/text/text_test.odin).
   - Extracted [proofs/extracted/Text.lean](../../proofs/extracted/Text.lean) via `raven-ir extract-lean --fragment=advanced`.
   - Proved functional contracts (`Text.lead_units_spec`, `Text.unit_count_spec`, `Text.utf16_of_byte_spec`, `Text.byte_of_utf16_spec`, `Text.utf16_roundtrip`, `Text.range_ok_bounds`, `Text.shift_range_disjoint`, `Text.sentence_end_spec`) and all 7 `*_no_fault` theorems with matching precondition witnesses in [proofs/TextProofs.lean](../../proofs/TextProofs.lean) (0 `sorry`, axiom audit clean).

3. **`core/request` (Quint-verified package + Replay)**
   - Implemented [core/request/request.odin](../../core/request/request.odin) with `publish`, `take`, `finish`, `reload`, `opened`, `invalidate`, and `stop` over `Slots`, plus unit tests in [core/request/request_test.odin](../../core/request/request_test.odin).
   - Extracted [specs/extracted/request.qnt](../../specs/extracted/request.qnt) via `raven-ir extract-quint --fragment=advanced`.
   - Wrote [specs/request_spec.qnt](../../specs/request_spec.qnt) with all invariants of design 9.1 (`no_fault`, `one_running`, `latest_wins`, `finish_once`, `cancel_reaches`, `stop_drains`, `off_after_three`, `ready_is_wanted`, `reload_cancels`, `none_forgotten`, and independent per-action transition contracts) and reachability witnesses (`reload_lands_witness`, `off_after_three_witness`, `scores_delivered_witness`).
   - Built typed replay driver in [replay/request/](../../replay/request/) (`raven.model.json`, generated decoders, `main.odin`) comparing every `Slots` field and transition output against compiled `core/request`.

4. **`tools/odin_scan/` & `scripts/coverage.py`**
   - Implemented [tools/odin_scan/main.odin](../../tools/odin_scan/main.odin) (with unit tests in [tools/odin_scan/scan_test.odin](../../tools/odin_scan/scan_test.odin)) using `core:odin/parser` for procedure enumeration (including private procedures, rejecting file-scope `when` and nested procedures), AST mutant site discovery, non-destructive branch/proc/case instrumentation into `.raven/coverage/src`, and product line/procedure statistics.
   - Implemented [scripts/coverage.py](../../scripts/coverage.py) executing Steps 1–7 of design 15.1, with [coverage/map.json](../../coverage/map.json) and [coverage/thresholds.json](../../coverage/thresholds.json), printing the summary table and no-fault preconditions and writing `.raven/coverage/report.json`.
   - Implemented [tests/coverage_negative.py](../../tests/coverage_negative.py) with minimal Lean and Quint fixtures under [tests/coverage/](../../tests/coverage/), verifying baseline passes, all 16 negative cases of design 15.2, non-`Prop` extra binder rejections (`Empty` and `Subtype`), and multi-byte UTF-8 comment regressions for Lean mutation testing and Quint fault probing/mutation testing (21 tests total, checking both exit status and failure reason).

5. **Review fixes (H1, M1, M2, L1, L2)**
   - **H1 (UTF-8 byte offsets)**: Switched `run_fault_probe` and `evaluate_mutant` in [scripts/coverage.py](../../scripts/coverage.py) to read and splice Odin sources as raw UTF-8 `bytes` (`read_bytes()` / `write_bytes()`), matching the UTF-8 byte offsets emitted by `tools/odin_scan`, and added `scripts/coverage.py`'s content hash to `tool_version_fingerprint()`. Verified `text.sentence_end` now has 0 invalid mutant sites, 3/3 real mutants killed (21/21 across `core/text`), and spot-checked line 142 (`- -> +`) as killed by Lean proof failure. Added non-ASCII UTF-8 comment regression tests (`test_19`, `test_20`) in [tests/coverage_negative.py](../../tests/coverage_negative.py).
   - **M1 (`checkNoFault` extra binders)**: Updated `checkNoFault` in [scripts/coverage.py](../../scripts/coverage.py) to partition binders into the distinct conclusion-argument fvars and all extra binders, check all extra binders for forbidden constants (extending `ravenClosure` to traverse `.inductInfo` constructors), reject any non-`Prop` extra binder, and require a matching existential witness whenever extra binders exist. Added negative tests (`test_17`, `test_18`) rejecting `(e : Empty)` and `(y : { v : UInt32 // inc x = .ok v })`.
   - **M2 (`core/request` 3-failure `Off` path)**: Updated `init` in [specs/request_spec.qnt](../../specs/request_spec.qnt) (and `apply_init` in [replay/request/main.odin](../../replay/request/main.odin) with regenerated decoders) to cover valid `Loading (fails=0)`, `Ready (fails=0)`, and `Ready (fails=2)` initial states, while strengthening `off_after_three_witness` to require `fail_transitions >= 3`. Apalache depth 7 now symbolically checks the 3-failure `Off` transition (verified to catch the `request.odin:140` `s.waiting = 0 -> 1` mutant at State 3), replay hits all 50/50 branches (100.00%, including `request.odin:137` `if_true`), and all 21/21 `core/request` mutants (including `request.odin:140`) are killed.
   - **L1 (`raven-ir obligations` exit status)**: Added explicit `r_ob.returncode != 0` failure handling in [scripts/coverage.py](../../scripts/coverage.py).
   - **L2 (`running_ver` in `reload_cancels`)**: Captured `last_fin_ver` from `running_ver` on `do_finish` in [specs/request_spec.qnt](../../specs/request_spec.qnt) and asserted `last_fin_ver == st.want` directly in `reload_cancels`.

## Commands Run and Results

| Command | Result | Details |
|---|---|---|
| `python -B scripts/raven-setup.py` | PASS (exit 0) | All Raven links intact after sample removal |
| `mise run verify:packages` | PASS (exit 0, 0.96s) | Darwin imports checked in 11 production files; `core/text` and `core/request` isolated from each other and from framework/shell packages |
| `mise run verify:safety` | PASS (exit 0, 0.83s) | `odin safety: 16 files, 0 findings`; 6 checker tests + 7 Odin safety example tests passed; `odin check` with `-vet-nil-deref -vet-uninitialized -vet-atomic-access` passed on `core/text`, `core/request`, `tools/odin_scan`, `replay/request` |
| `mise run test` | PASS (exit 0, 200.72s) | `verify:packages`, `verify:safety`, `tests/build_paths.py` (43 tests), `tests/test_harness_timeout.py` (2 tests), `core/text` (4 tests), `core/request` (2 tests), `tools/odin_scan` (3 tests), `tests/coverage_negative.py` (21 tests: baseline + 16 design 15.2 negative cases + 2 non-`Prop` binder cases + 2 UTF-8 offset regression cases) |
| `mise run coverage:full` (`--no-cache`) | PASS (exit 0, 119.42s) | <= 20 min budget; `core_entries=100%`, `core_mapped=100%`, `mapped_passed=100%`, `procs_with_killed_mutant=100%`, `mutants_killed=100.00%` (42/42: 21/21 Lean + 21/21 Quint, 0 invalid), `equivalent_mutants=0%`, `obligations_covered=100%` (14/14), `model_actions_reached=100%` (7/7), `quint_branches_reached=100.00%` (50/50); verified `core/text/text.odin` and `core/request/request.odin` SHA-256 unchanged |
| `mise run coverage` (cached) | PASS (exit 0, 98.12s) | <= 3 min budget; identical 100.00% passing metrics; report written to `.raven/coverage/report.json` |
| Spot checks (H1 & M2) | PASS (exit 0) | Verified `text.sentence_end` line 142 (`- -> +`) mutant killed by Lean proof failure, and verified Apalache depth 7 catches `core/request/request.odin:140` (`s.waiting = 0 -> 1`) at State 3 |

## Unverified / Trust Boundary

- Per design 15.3, Raven's translators (`raven-ir`), Odin compiler, Lean 4, Quint, Apalache, and the generated Lean meta-checker (`CheckAll.lean`) are trusted.
- Apalache verification of `specs/request_spec.qnt` covers bounded depth 7 across `Loading (fails=0)`, `Ready (fails=0)`, and `Ready (fails=2)` initial states (covering startup, reload-while-open, scoring, and 3-failure `Off` transitions); deeper interleavings are exercised by simulation and replay (250 traces × 45 steps, 50/50 branches reached).
- Establishing the Lean `no_fault` preconditions (`text.size ≤ 1048576` and range bounds) at shell boundaries will be verified in later slices when `engine`, `correct`, and `imk` call `core/text`.

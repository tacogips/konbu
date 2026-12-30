# S10a-fix-core Progress

Date: 2026-12-28

## Built

1. **`core/fix` (Quint-verified correction flow state machine, design 10.3)**
   - Implemented [core/fix/fix.odin](../../core/fix/fix.odin) with `Phase` (`Idle`, `Checking`, `Showing`, `Applying`), `Next` (`Ignore`, `Publish`, `Finished`), `Dir` (`Prev`, `Next`), `Apply_Mode` (`None`, `One`, `All_Eligible`, `Revert`), `Step` (`None`, `Verify`, `Replace`, `Done`, `Failed`), `Fix` (17 fields including helper fields `pending`, `apply_mode`, `ready`, and `target_eligible`), constants `MAX_FINDINGS = 32`, `MAX_BATCHES_PER_PART = 32`, `MAX_PARTS = 2000`, `MAX_SESSION = 0xFFFF_FFFF`.
   - Implemented 4 private `@(raven_checked)` bitmask helpers (`bit_of`, `has_bit`, `mask_low`, `first_bit`) using constant-divisor arithmetic so `raven-ir` emits linear-arithmetic Quint without variable shifts/divisors, and all 11 `@(raven_checked)` transitions of design 10.3 (`begin`, `batch_done`, `cut`, `found`, `move`, `apply_one`, `apply_all_eligible`, `verified`, `replaced`, `revert`, `end`). Included explicit `s.ready = false` in `revert` for defensive parity with `apply_one` and `apply_all_eligible` (review finding L1).
   - Added 5 unit tests in [core/fix/fix_test.odin](../../core/fix/fix_test.odin): `test_check_batches_and_part_cap`, `test_cut_and_session_wrap`, `test_apply_one_all_eligible_and_revert`, `test_high_bits_and_end_preserves_session` (including empty-mask `apply_all_eligible` and `revert` checks at `count == MAX_FINDINGS` per L1), and `test_phase_guards_single_finding_and_end_during_apply`.
   - Extracted [specs/extracted/fix.qnt](../../specs/extracted/fix.qnt) via `raven-ir extract-quint --fragment=advanced` and verified freshness with `raven-ir check-quint`.

2. **Quint specification and phase-split Apalache verification (`specs/fix_spec.qnt`)**
   - Wrote [specs/fix_spec.qnt](../../specs/fix_spec.qnt) verifying every invariant of design 10.3 (`batches_in_order`, `check_ends`, `verify_first`, `applied_once`, `only_eligible`, `edit_ends`, `progress`, plus `no_fault`, `well_formed`, `mask_sync`, and per-action `transition_contract`).
   - Split Apalache symbolic verification (depth 4) into five fast, sound checks (`fix_check_spec`, `fix_reject_spec`, `fix_apply_spec(init_low)`, `fix_apply_spec(init_high)`, `fix_apply_spec(init_single)`) alongside the unified `fix_spec` module used for all 9 reachability witnesses (`check_finishes_witness`, `part_cap_witness`, `cut_check_witness`, `stale_batch_ignored_witness`, `apply_one_done_witness`, `apply_all_eligible_multi_witness`, `apply_failed_skips_witness`, `revert_done_witness`, `end_cancels_witness`), all 15 fault probes, mutant killing, and native replay.
   - Addressed review findings M1 and L2 in [specs/fix_spec.qnt](../../specs/fix_spec.qnt) and [coverage/map.json](../../coverage/map.json):
     - Added `init_single` (`count = 32, cursor = 0, eligible = 65540 ({2, 16}), applied = 2147483648 ({31}), skipped = 65536 ({16}), pending = 4 ({2})`) to `fix_apply_spec` and `coverage/map.json` `verify_modules` so Apalache at depth 4 symbolically verifies `All_Eligible -> Step_Done`, `Revert -> Step_Done`, and `Revert` of a non-eligible finding (`target_eligible == false`) within 3 steps.
     - Restored `st.eligible == g_elig_pat` in `fix_apply_spec.safe_all` (with `g_elig_pat' = 0` in `do_end`) and `st.eligible == 0` in the `End` contract of both `fix_apply_spec` and `fix_reject_spec`.
     - Added `k = 10` (`Showing(count = 32, eligible = 0, pending = 0, applied = 0)`) to `fix_reject_spec.init_fix` so `Reject(apply_all_eligible)` and `Reject(revert)` verify the `first_bit(0) == 32 >= count` boundary.
     - Added `k = 5` (`Checking(in_part = 31, batch = 32, part = 0, parts = 2)`) to `fix_check_spec.init_fix` so both 32-batch part-cap exits (`Next_Finished` and `Next_Publish` to `part = 1`) are verified by Apalache at depth 4.
     - Added 3-slot overflow guards (`(add_app and a0 != -1 and a1 != -1 and a2 != -1)` and `(skip_it and s0 != -1 and s1 != -1 and s2 != -1)`) inside `bad_mask_op` in `fix_apply_spec.do_verified` and `fix_apply_spec.do_replaced`.

3. **Typed native replay (`replay/fix/`)**
   - Added [replay/fix/raven.model.json](../../replay/fix/raven.model.json), regenerated [replay/fix/fix_types.gen.odin](../../replay/fix/fix_types.gen.odin) and [replay/fix/fix_adapter.gen.odin](../../replay/fix/fix_adapter.gen.odin), and wrote [replay/fix/main.odin](../../replay/fix/main.odin) comparing all 17 fields of `Fix` plus `last_bool`, `last_next`, and `last_step` against compiled `konbu:core/fix` across 300 traces × 50 steps (`seed = 42`).

4. **Coverage mapping, harness support, and build tasks**
   - Mapped `fix` and all 15 procedures of `core/fix` (including the 4 private bitmask helpers) in [coverage/map.json](../../coverage/map.json) with `verify_modules` pointing to all 5 Apalache checks at depth 4.
   - Updated [scripts/coverage.py](../../scripts/coverage.py) to support per-package `verify_modules` in both Step 5b (serialized Apalache verify with `ap_budget = 900.0` untouched and `run_cmd_safe` error reporting) and Step 7 (Quint mutant Apalache fallback using `run_cmd_safe`).
   - Registered `core/fix` (with dedicated pooled `test_group: "fix"`), `replay/fix`, and explicit `core/fix` prohibitions on `engine`, `cmd/konbu-cli`, and `cmd/konbu-eval` in [scripts/packages.json](../../scripts/packages.json).
   - Verified `core/fix` and `replay/fix` are checked in `verify:safety` in [mise.toml](../../mise.toml).

## Split-Soundness Argument (also next to the modules in `specs/fix_spec.qnt`)

`core/fix` has 11 transitions partitioned into two control phases that meet only at `Showing` (after `found`) and `Idle` (after `end` or `found(0, _)`):
- **Check phase (`fix_check_spec`)**: `begin`, `batch_done`, `cut`, `found`, `end`.
- **Apply phase (`fix_apply_spec` + `fix_reject_spec`)**: `move`, `apply_one`, `apply_all_eligible`, `verified`, `replaced`, `revert`, `end`.

The split loses no reachable state, transition, invariant, branch, or witness:

1. **Exact Active / Reject partition (stuttering equivalence)**:
   - In `fix_check_spec`, all 5 check-phase transitions are unconditionally enabled at every step across all phases (`Idle`, `Checking`, `Showing(count=0)`, `Showing(count>0)`, and `Applying`), including both 32-batch part-cap exits (`parts = 1 -> Next_Finished` at `k = 2` and `parts = 2 -> Next_Publish` to `part = 1` at `k = 5`).
   - For the 6 apply-phase transitions (`move`, `apply_one`, `apply_all_eligible`, `verified`, `replaced`, `revert`), each transition's domain is partitioned into two exact logical complements:
     - `Active(f)` in `fix_apply_spec`:
       - `move`: `phase == Showing /\ count > 1`
       - `apply_one`: `phase == Showing /\ count > 0`
       - `apply_all_eligible`: `phase == Showing /\ count > 0 /\ pending != 0`
       - `revert`: `phase == Showing /\ count > 0 /\ applied != 0`
       - `verified`: `phase == Applying /\ !ready`
       - `replaced`: `phase == Applying /\ ready`
       - plus unconditional `end` in every phase (including `Idle`, so post-`end` states never deadlock).
     - `Reject(f) = ~Active(f)` in `fix_reject_spec`: the exact complementary guard for every one of the 6 transitions plus unconditional `end`, checked over all 11 reachable phase / `Apply_Mode` / `ready` shapes (`Idle`, `Checking`, `Showing(count=0)`, `Showing(count=1, elig=0)`, `Showing(count=3)`, `Showing(count=32, elig=0, pending=0, applied=0)`, and `Applying` across all `Apply_Mode × ready` combinations).
   - `fix_reject_spec` invokes the real extracted `m::f(st)` on every `s ∈ Reject(f)`, asserts `bad = r.fault ∨ r.st ≠ st ∨ r.ret ≠ expected_noop` (`false` / `Step_None`), and assigns `st' = st` with per-step `faulted' = bad`. By induction on step index, every rejected step never faults, returns a no-op, and stutters (`r.st == st`), so it introduces no new reachable states while proving all out-of-order rejection properties (`verify_first` on unverified `replaced` / double `verified`, `edit_ends` after `end`, and the `count == 32` empty-mask rejection boundary `first_bit(0) == 32 >= count`).
   - Per-step `faulted'` and `bad_mask_op'` latches are exact for safety invariants checked at every state `0..4`, and wrapping `safe = if (safe_all) true else false` is logically equivalent to `safe_all` while preventing Apalache's `VCGen` from splitting the invariant into ~20 redundant Z3 queries per transition.

2. **Complete handover coverage (Check -> Apply)**:
   - The check phase can hand over in four shapes:
     - (a) `Idle` (initial, after `end`, or after `found(0, _)`),
     - (b) `Checking` (mid-check, `batch >= 1`),
     - (c) `Showing` with `count == 0` (after `batch_done` `Finished` or `cut`, before `found`),
     - (d) `Showing` with `1 <= count <= 32`, `cursor = 0`, `applied = skipped = 0`, `pending = eligible = mask_low(elig, count)` (after `found(c, elig)`).
   - Shapes (a), (b), (c), single-finding non-eligible (d) (`count = 1, eligible = 0`, exercising `move` on `count == 1`), and max-count empty-mask (d) (`count = 32, eligible = pending = applied = 0`, exercising `apply_all_eligible` and `revert` at `first_bit(0) == 32 >= count`) are covered by `fix_reject_spec`.
   - Active apply behavior from shape (d) is covered by `fix_apply_spec`'s three concrete reachable initial states (whose disjunction equals `fix_apply_spec.init`):
     - `init_low` (`k = 0`): fresh post-`found(32, {16, 31})` handover (`count = 32, cursor = 0, eligible = pending = 2147549184, applied = skipped = 0`), exercising low non-eligible and high eligible bits, `move` wraparound (`0 -> 31`), `apply_one`, multi-step `apply_all_eligible` continuation (`{16, 31} -> Step_Verify`), `verified`, `replaced`, and `end`.
     - `init_high` (`k = 1`): mid-apply handover reachable from `found(32, {2, 16})` (`count = 32, cursor = 31, eligible = 65540 ({2, 16}), applied = 2147483652 ({2, 31}), skipped = 65536 ({16}), pending = 0`), exercising blocked `apply_one`, `move` wraparound (`31 -> 0`), multi-step `revert` continuation across an eligible low bit (`2`, restored to `pending`, `Step_Verify` -> bit `31`), `skipped` preservation, and `end`.
     - `init_single` (`k = 2`): single-pending / single-non-eligible-applied handover reachable from `found(32, {2, 16})` (`count = 32, cursor = 0, eligible = 65540 ({2, 16}), applied = 2147483648 ({31}), skipped = 65536 ({16}), pending = 4 ({2})`), symbolically verifying within 3 steps `All_Eligible -> Step_Done`, `Revert -> Step_Done`, and `Revert` of a non-eligible finding (`target_eligible == false`, confirming bit `31` is not added to `pending`).
   - Together `init_low ∨ init_high ∨ init_single` reaches every branch of `core/fix.replaced` and every contract arm of `Replaced(ok)` at depth 4.

3. **Complete reverse handover and cross-phase rejection (Apply -> Check)**:
   - The only transition from Apply back to Check is `end -> Idle` (preserving `session`), covered by `fix_check_spec`'s `Idle` initial states (`k = 0, 1`) and `do_end`.
   - `fix_check_spec` includes `Applying` (`k = 4`) and reaches `Showing(count > 0)` via `do_found`, proving that `begin`, `batch_done`, `cut`, and `found` are no-ops in Apply phases and `end` resets them to `Idle`.

4. **Complete invariant, branch, and witness coverage**:
   - `no_fault`, `batches_in_order`, `edit_ends`, `well_formed`, and per-action `transition_contract` hold across `fix_check_spec`, `fix_reject_spec`, and `fix_apply_spec`.
   - `check_ends` holds in `fix_check_spec`.
   - `verify_first`, `applied_once`, `only_eligible`, `progress`, and `mask_sync` (including `st.eligible == g_elig_pat` and `st.eligible == 0` on `End`) hold across `fix_reject_spec` and `fix_apply_spec` (`init_low`, `init_high`, `init_single`).
   - All 9 witnesses, all 15 fault probes, all 45 mutants (3 per procedure), and 300-trace native replay (11/11 actions, 120/120 branches = 100%) run on the unified `fix_spec` module.

## Apalache Verification Timings (depth 4, limit <= 600 s)

1. **Sequential 5-module benchmark** (`.raven/workflow/s10a-apalache-bench.log`, heavy concurrent load 29.8–74.8):

| Module / Init | Depth | Exit | Wall Time | Load Average Before -> After (1m / 5m / 15m) |
|---|---:|---:|---:|---|
| `fix_check_spec` | 4 | 0 | 172.31 s | 52.45/43.87/36.84 -> 74.82/54.86/42.47 |
| `fix_reject_spec` | 4 | 0 | 81.74 s | 74.82/54.86/42.47 -> 48.52/52.10/42.58 |
| `fix_apply_spec(init_low)` | 4 | 0 | 51.52 s | 48.52/52.10/42.58 -> 35.26/47.86/41.55 |
| `fix_apply_spec(init_high)` | 4 | 0 | 54.03 s | 35.26/47.86/41.55 -> 29.81/44.50/40.71 |
| `fix_apply_spec(init_single)` | 4 | 0 | 84.98 s | 29.81/44.50/40.71 -> 32.53/41.80/40.03 |
| **Total (sequential benchmark)** | **4** | **0** | **444.57 s** | **<= 600 s limit** |

2. **Inside full `mise run coverage`** (`.raven/coverage/report.json`, load 26.4–44.8):
   - `packages.quint.fix.apalache_ok`: `true`
   - `packages.quint.fix.apalache_depth`: `4`
   - `packages.quint.fix.apalache_seconds`: **`335.37 s`** (5m 35s <= 600 s limit; `ap_budget = 900.0 s` untouched).

## Commands Run and Results

| Command | Result | Details |
|---|---|---|
| `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir extract-quint --fragment=advanced core/fix -o specs/extracted/fix.qnt && RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-quint --fragment=advanced core/fix specs/extracted/fix.qnt` | PASS (exit 0) | `ok specs/extracted/fix.qnt is the extraction of core/fix` (also verified inside `mise run coverage`) |
| `./bin/raven-quint codegen replay/fix/raven.model.json && python3 -B quint-odin/codegen.py check replay/fix/raven.model.json && ./bin/raven-quint check specs/fix_spec.qnt` | PASS (exit 0) | `codegen: 2 files up to date`; `specs/fix_spec.qnt` typecheck ok |
| `odin test core/fix -o:none -custom-attribute:raven_checked` + sequential 5-module Apalache benchmark (`--max-steps 4`) | PASS (exit 0, 444.57 s) | 5/5 `core/fix` unit tests passed in 524 µs (0 B allocated); all 5 Apalache checks `NoError` at depth 4 under load 29.8–74.8; log: `.raven/workflow/s10a-apalache-bench.log` |
| `mise run verify:packages` | PASS (exit 0, 6.13 s) | Darwin imports checked in 100 production files; `core/fix` and `replay/fix` package boundaries clean; log: `.raven/workflow/s10a-r2-verify-packages.log` |
| `mise run verify:safety` | PASS (exit 0, 4.02 s) | `odin safety: 136 files, 0 findings`; 6 checker tests + 7 Odin safety example tests passed; log: `.raven/workflow/s10a-r2-verify-safety.log` |
| `mise run test` | PASS (exit 0, 250.29 s) | `verify:packages`, `verify:safety`, `build:ir`, `tests/build_paths.py` (43 tests), `tests/test_harness_timeout.py`, `tests/test_fetch.py`, `tests/test_parity.py`, `tests/test_eval_context.py`, `tests/test_eval_check.py`, `tests/test_build_eval.py`, `tests/test_packages.py` (6/6), `scripts/run_tests.py` (all pooled + serial groups including `core/fix` 5/5), `tests/test_ui.py`, and `tests/coverage_negative.py` (23/23 tests). Log: `.raven/workflow/s10a-r2-test.log` |
| `mise run coverage` | PASS (exit 0, 1629.20 s / 1628.77 s script time, load 26.4–44.8) | `passed=true`; `core_entries_pct=100.00%`, `core_mapped_pct=100.00%` (74/74, 0 exemptions), `mapped_passed_pct=100.00%` (91/91), `procs_with_killed_mutant_pct=100.00%` (74/74), `mutants_killed_pct=99.07%` (213/215, 0 equivalent), `obligations_covered_pct=100.00%` (74/74), `model_actions_reached_pct=100.00%` (32/32), `quint_branches_reached_pct=99.26%` (270/272), `quint_witnesses_and_probes_seconds=59.74 s` (`quint_workers=3`), `core_lines=2499/34865` (7.2%). For `core/fix`: `fresh=true`, `apalache_ok=true`, `apalache_depth=4`, `apalache_seconds=335.37`, `procedures=15`, `actions_reached=11/11` (100%), `branches_reached=120/120` (100%, 0 missed), `witnesses_reached=9/9`, `obligations_covered=15/15`, `mutants=44/45` killed (the 1 survived mutant is `fix.revert` line 451 `drop s.ready = false`, an equivalent mutant on reachable `.Showing` states where `s.ready` is already `false`; kept un-overridden with `equivalent_mutants: []`). Report: `.raven/coverage/report.json`; Log: `.raven/workflow/s10a-r2-coverage.log` |

## Unverified

- Integration of `core/fix` with the `correct` package, findings panel, `imk` controller, `Text.shift_range_disjoint` runtime range-shifting, and `mise run eval:check` is deferred to slice `S10-range-correction` (per `S10a-fix-core` scope).
- Apalache symbolic verification covers bounded depth 4 over the representative handover initial states in `fix_check_spec`, `fix_reject_spec`, `fix_apply_spec(init_low)`, `fix_apply_spec(init_high)`, and `fix_apply_spec(init_single)`; deeper cross-phase interleavings (up to 50 steps) are exercised by Rust simulation and native replay (300 traces × 50 steps, 11/11 actions, 120/120 branches reached).
- Low-load (< 2) wall times for Apalache and `mise run coverage` were not separately measured because other lanes were active on this shared machine (load averages 26.4–74.8).

# Independent Implementation Review: S10a-fix-core

Date: 2026-12-28  
Slice: `S10a-fix-core` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S10a-fix-core.md))  
Reviewed against: [requirements.md](../requirements.md) (R5, R8, R9, R10), [design.md](../design.md) (Sections 3, 10.3, 15), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **All invariants of design 10.3 hold on the extracted transitions and are replayed, among them `batches_in_order` and `check_ends`**: **Met.**
   - [core/fix/fix.odin](../../core/fix/fix.odin) implements all 11 transitions (`begin`, `batch_done`, `cut`, `found`, `move`, `apply_one`, `apply_all_eligible`, `verified`, `replaced`, `revert`, `end`) plus 4 private `@(raven_checked)` bitmask helpers (`bit_of`, `has_bit`, `mask_low`, `first_bit`) as pure value-type Odin with zero heap allocations and bounded `u8`/`u16`/`u32` arithmetic.
   - Fresh extraction ([specs/extracted/fix.qnt](../../specs/extracted/fix.qnt)), up-to-date replay codegen ([replay/fix/fix_types.gen.odin](../../replay/fix/fix_types.gen.odin), [replay/fix/fix_adapter.gen.odin](../../replay/fix/fix_adapter.gen.odin)), and Quint typechecking ([specs/fix_spec.qnt](../../specs/fix_spec.qnt)) were independently verified (`./bin/raven-ir check-quint --fragment=advanced core/fix specs/extracted/fix.qnt`, `python3 -B quint-odin/codegen.py check replay/fix/raven.model.json`, `./bin/raven-quint check specs/fix_spec.qnt`).
   - [replay/fix/main.odin](../../replay/fix/main.odin) executes compiled `konbu:core/fix` directly and compares all 17 fields of `Fix` plus `last_bool`, `last_next`, and `last_step` against `fix_spec` across 300 traces × 50 steps (`seed = 42`).
   - All prior review findings (M1, L1, L2) are resolved:
     - `fix_apply_spec` now includes `init_single` (`count = 32, cursor = 0, eligible = 65540 ({2, 16}), applied = 2147483648 ({31}), skipped = 65536 ({16}), pending = 4 ({2})`), registered in [coverage/map.json](../../coverage/map.json), which symbolically verifies `All_Eligible -> Step_Done`, `Revert -> Step_Done`, and `Revert` of a non-eligible finding (`target_eligible == false`) within 3 steps (depth 4).
     - `fix_apply_spec.safe_all` restores `st.eligible == g_elig_pat` (with `g_elig_pat' = 0` in `do_end`), and `End` contracts in both `fix_apply_spec` and `fix_reject_spec` assert `st.eligible == 0`.
     - `fix_reject_spec.init_fix` adds `k = 10` (`Showing(count = 32, eligible = 0, pending = 0, applied = 0)`), verifying the `first_bit(0) == 32 >= count` boundary for `apply_all_eligible` and `revert`; `core/fix/fix_test.odin` also unit-tests both empty-mask rejections at `count == 32`.
     - `fix_check_spec.init_fix` adds `k = 5` (`Checking(in_part = 31, batch = 32, part = 0, parts = 2)`), covering both 32-batch part-cap exits (`Next_Finished` at `k = 2` and `Next_Publish` to `part = 1` at `k = 5`).
     - `fix_apply_spec.do_verified` and `do_replaced` guard the 3-slot ghost arrays against silent overflow (`a0..a2`, `s0..s2` all non-empty on insertion), and `core/fix.revert` explicitly assigns `s.ready = false`.

2. **The replay reaches every action and at least 95 % of branch outcomes, and every procedure is mapped with a killed mutant**: **Met.**
   - `.raven/coverage/report.json` reports for `core/fix`: `15/15` procedures mapped (`0` exemptions), `11/11` model actions reached (`100.0%`), `120/120` instrumented branch outcomes reached (`100.0%`, `0` missed, threshold `>= 95.0%`), `9/9` reachability witnesses reached, `15/15` fault probes passed, `15/15` procedures with at least one killed mutant (`100.0%`), and `44/45` counted mutants killed (`97.78%`, `0` equivalent overrides).
   - The single survived mutant (`fix.revert` line 451 `drop s.ready = false`) is genuinely equivalent on all reachable `.Showing` states because `st.phase != .Applying implies not(st.ready)` already holds; `fix.revert` still has 2/3 killed mutants and `equivalent_mutants` remains `[]`.

3. **Whole Apalache check of `specs/fix_spec.qnt` to depth >= 4 ends within 10 minutes under load, without dropping an invariant, transition, branch or witness, nor raising the 900 s limit**: **Met.**
   - `.raven/coverage/report.json` (from `verify-c`) records `apalache_depth = 4`, `apalache_ok = true`, `apalache_seconds = 296.27` s (`4m 56s <= 600 s`) under concurrent load (~31–35).
   - [impl-plans/progress/S10a-fix-core.md](../../impl-plans/progress/S10a-fix-core.md) records both the sequential 5-module benchmark (`444.57` s total under load 29.8–74.8, `.raven/workflow/s10a-apalache-bench.log`) and the pre-verify `mise run coverage` Apalache time (`335.37` s under load 26.4–44.8).
   - The phase split (`fix_check_spec`, `fix_reject_spec`, `fix_apply_spec` with `init_low`, `init_high`, `init_single`) forms an exact `Active(f)` / `Reject(f)` stuttering-equivalent partition covering every branch of `core/fix/fix.odin`, every invariant of design 10.3, and all 9 witnesses without relaxing the 900 s budget (`ap_budget = 900.0` in [scripts/coverage.py](../../scripts/coverage.py#L1013) is untouched and shared across all 5 `verify_modules` entries).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (generated by `verify-c`, `passed = true`, `elapsed_seconds = 1101.13`, `quint_witnesses_and_probes_seconds = 95.54` with `quint_workers = 3`):

- **Overall metrics (9 `core/*` packages, 74 procedures)**:
  - `core_entries_pct`: `100.00%` (`74/74`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`74/74`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`91/91`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`74/74`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.07%` (`213/215` counted, `0` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.00%` (threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`74/74`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`32/32`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `99.26%` (`270/272`, threshold `>= 95.0%`)
  - `core_lines`: `2499/34865` (`7.17%`)
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text` — unchanged baseline)**:
  - `38/38` procedures mapped (`0` exemptions), all 6 extractions `fresh = true`, `50/50` theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`0` equivalent, `1` survived in `dict.find_value`).
- **Quint (`core/fix` added; `core/compose` and `core/request` preserved)**:
  - **`core/fix`**: `15/15` procedures mapped (`0` exemptions), `fresh = true`, Apalache depth `4` (`apalache_ok = true`, `apalache_seconds = 296.27`), `11/11` actions reached (`100%`), `120/120` branches reached (`100%`, `0` missed), `9/9` witnesses reached, `15/15` fault probes passed, `44/45` mutants killed (`97.78%`, `1` equivalent survivor at `fix.revert:451`, `0` equivalent overrides).
  - `core/compose`: `14/14` procs, `fresh = true`, depth `4`, `apalache_seconds = 227.90`, `14/14` actions, `100/102` branches, `7/7` witnesses, `14/14` probes, `42/42` mutants killed.
  - `core/request`: `7/7` procs, `fresh = true`, depth `7`, `apalache_seconds = 243.52`, `7/7` actions, `50/50` branches, `3/3` witnesses, `7/7` probes, `21/21` mutants killed.
- **Thresholds & tooling check**:
  - [coverage/thresholds.json](../../coverage/thresholds.json) is unchanged.
  - [scripts/coverage.py](../../scripts/coverage.py) preserves `ap_budget = 900.0` across all `verify_modules` entries, hashes `verify_modules` into the mutant cache key, uses `run_cmd_safe` for Apalache checks and mutant fallbacks, and passes all `23/23` tests in [tests/coverage_negative.py](../../tests/coverage_negative.py).
- **Assessment**: Coverage is complete and sound. Every `core/fix` procedure (including all 4 private bitmask helpers) is mapped with zero exemptions, fresh extraction, 100% action and branch replay coverage, 100% fault-probe coverage, 9/9 witnesses, per-procedure killed mutants, and a sound 5-module Apalache depth-4 proof completing in 296.27 s (< 600 s).

---

## Correctness, Safety & Merge Hygiene Check

- **Implementation (`core/fix/fix.odin`)**: Matches design 10.3. Arithmetic cannot overflow/underflow (`batch` and `missed` stay `<= 64000 <= 65535` at `MAX_PARTS = 2000` and `MAX_BATCHES_PER_PART = 32` because the 64,000th batch returns `.Finished` before `s.batch += 1`; `session` wraps `MAX_SESSION -> 1`; disjoint `applied`/`skipped` masks keep `s.applied + s.skipped <= 0xFFFF_FFFF`; `bit_of`, `has_bit`, `mask_low`, `first_bit` handle all bit positions `0..31` without variable shifts or overflow). Independent run of `odin test core/fix` with `-vet -vet-nil-deref -vet-uninitialized -vet-atomic-access -o:none -custom-attribute:raven_checked -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` passed 5/5 tests in 66 µs with `0 B` allocated.
- **Package boundaries & safety**: `mise run verify:packages` (exit `0`, 100 production files checked; `core/fix` isolated from sibling `core/*` packages and forbidden in `engine`, `cmd/konbu-cli`, `cmd/konbu-eval`) and `mise run verify:safety` (exit `0`, `136 files, 0 findings`; independent `python3 -B .agents/odin-safety/check.py --strict core/fix replay/fix` passed with `5 files, 0 findings`).
- **Merge hygiene & freshness**: No `.main-version` files exist. All slice files (`core/fix/*`, `specs/fix_spec.qnt`, `specs/extracted/fix.qnt`, `replay/fix/*`, `coverage/map.json`) predate `.raven/coverage/report.json` (`15:44:09`) and `.raven/workflow/verify.log` (`15:44:18`).

---

## Findings

None.

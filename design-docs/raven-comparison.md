# Konbu Raven comparison

Old baseline pin: `19636c27f9bd2b46968aaa96343ecbfe8efcdb2c` (Apalache 0.62.4 bounded checks; see [raven-baseline.md](raven-baseline.md)).
Intermediate pin: `d097364f9215b92769a6e1d103569eab4a623684` (Veil gave `no verdict` on all 10 invariants due to Lean `maxRecDepth` and multi-module sum-type collisions).
New pin: `9fb5bc05a5e8e5299daec843e15e59b1f72c0258` (Quint `0.35.0` Veil backend, Lean `4.36.0`, `bin/raven verify` with content-addressed reuse). The figures below were measured with it.
Current pin: `9c689bf12b316b184138447ec91661d797d20ef4` (Quint `0.35.1`): all parts of `bin/raven verify` pass again, with the same invariants and bounds.

## Invariants (all 10)

Every invariant was restructured in `specs/{request,compose,fix}_spec.qnt` (disjoint sum types, record-grouped state, witness-only bookkeeping kept in the simulation/replay module, and stated exact finite quotients over the unchanged generated `m::*` Odin transitions; see [raven-findings.md](raven-findings.md) for the two Quint 0.35.0 Veil translator defects reproduced in minimal files).

All 10 invariants now hold in **Veil over all reachable states** with **0 bounded Java fallbacks** and **0 unresolved checks**.

| Module | Initializer | Invariant | Old bounded result (Apalache 0.62.4) | Old s | New result (Veil) | Reachable states | New s |
|---|---|---|---:|---:|---|---:|---:|
| `request_check_spec` (was `request_spec`) | `init` | `safe` | passed (up to 7 steps) | 61.96 | holds (all reachable states) | 4,555 | 20.9 (16.3 solo) |
| `compose_check_spec` (was `compose_spec`) | `init` | `safe_text` | passed (up to 4 steps) | 268.19 | holds (all reachable states) | 2,868 | 34.2 combined (58.9 solo) |
| `compose_check_spec` (was `compose_spec`) | `init` | `safe_state` | passed (up to 4 steps) | 323.05 | holds (all reachable states) | 2,868 | (same Veil run) |
| `compose_check_spec` (was `compose_spec`) | `init` | `safe_scores` | passed (up to 4 steps) | 223.55 | holds (all reachable states) | 2,868 | (same Veil run) |
| `compose_check_spec` (was `compose_spec`) | `init` | `safe_contract` | passed (up to 4 steps) | 117.53 | holds (all reachable states) | 2,868 | (same Veil run) |
| `fix_check_spec` | `init` | `safe` | passed (up to 4 steps) | 43.89 | holds (all reachable states) | 64,219 | 40.3 solo (26.9–31.9 in `raven verify`) |
| `fix_reject_spec` | `init` | `safe` | passed (up to 4 steps) | 57.15 | holds (all reachable states) | 103 | 19.0 solo (26.9–31.9 in `raven verify`) |
| `fix_apply_spec` | `init_low` | `safe` | passed (up to 4 steps) | 36.56 | holds (all reachable states) | 56,426 | 17.6 solo (26.9–31.9 in `raven verify`) |
| `fix_apply_spec` | `init_high` | `safe` | passed (up to 4 steps) | 45.48 | holds (all reachable states) | 14,256 | 25.0 solo (26.9–31.9 in `raven verify`) |
| `fix_apply_spec` | `init_single` | `safe` | passed (up to 4 steps) | 73.92 | holds (all reachable states) | 14,288 | 22.5 solo (26.9–31.9 in `raven verify`) |

Notes:
- Total wall time for all 10 invariants dropped from **1,251.28 s** (sum of bounded Apalache checks) to **~167 s** wall in `raven verify --jobs 2` (**0.0 s** on warm reuse), while strengthening every verdict from bounded depth (4–7 steps) to **all reachable states**.
- For `compose_check_spec`, `raven verify` checks all four parts (`safe_text`, `safe_state`, `safe_scores`, `safe_contract`) in a single Veil pass, and `scripts/coverage.py` (`invariant_parts_problem`) verifies `val safe = and { safe_text, safe_state, safe_scores, safe_contract }` inside `module compose_check_spec`.
- All 324/324 Quint replay branches and 40/40 model actions are still reached (`100.00%`), all 44/44 fault probes are caught (`100.00%`), and Quint mutant kill rate is `131/131` non-equivalent (`100.00%`: `60/60` compose, `44/44` non-equivalent + `1` justified equivalent in `core/fix`, `27/27` request; `0 not_decided`).

## Lean proofs

All 7 Lean proof suites pass extraction freshness, vector checks, `warningAsError` compilation, Raven's compiled declaration audit, and `CheckAll.lean`'s theorem/obligation/axiom audit. `core/segs` adds `can_settle_reading` (`Segs.can_settle_reading_spec`, `Segs.can_settle_reading_ok`) and strengthens `Segs.settle_monotone` for the 24-kana threshold.

| Source | Old theorems | Old s | New theorems | New verdict | Notes |
|---|---:|---:|---:|---|---|
| `proofs/DictProofs.lean` | 33 | 176.76 | 33 | passed | All 20 `no_fault` obligations + 58/58 mutants killed |
| `proofs/KanaProofs.lean` | 16 | 62.03 | 16 | passed | All 8 `no_fault` obligations + 24/24 mutants killed |
| `proofs/LatticeProofs.lean` | 11 | 219.61 | 11 | passed | All 9 `no_fault` obligations + 26/26 mutants killed |
| `proofs/RankProofs.lean` | 9 | 81.36 | 10 | passed | All 9 `no_fault` obligations + 22/22 mutants killed |
| `proofs/SegsProofs.lean` | 13 | 187.86 | 14 | passed | `4.9 s` in `raven verify`; adds `can_settle_reading`; 13 `no_fault` + 37/37 mutants killed |
| `proofs/TextProofs.lean` | 9 | 24.95 | 9 | passed | All 7 `no_fault` obligations + 21/21 mutants killed |
| `proofs/VerifyProofs.lean` | 19 | 464.40 | 19 | passed | `29 s` in `raven verify` (16x faster); 17 `no_fault` + 51/51 mutants killed |

Combined `.olean` compilation for all 7 proofs in `coverage.py` Step 3 took **28.02 s** cold (**0.38 s** warm), and `CheckAll.lean` took **5.06 s** cold (**2.92 s** warm; was **14.37 s** in baseline).

## Witnesses (all 35)

All 35 witnesses (7 `request_spec`, 19 `compose_spec`, 9 `fix_spec`; up from 27 in the original baseline) are refuted via `bin/raven verify` (`raven quint refute`, Rust simulator first then Veil, seed 42). Every witness produces a named violation in **1.9 s – 12.8 s** (and **0.0 s** on warm reuse):

- `specs/request_spec.qnt` (7/7 violated, 1.9 s – 2.8 s each): `reload_lands_witness`, `off_after_three_witness`, `scores_delivered_witness`, `deliver_downgraded_witness`, `generate_done_witness`, `generate_cancelled_witness`, `generate_late_witness`.
- `specs/compose_spec.qnt` (19/19 violated, 5.4 s – 12.8 s each): `restored_commit_witness`, `stale_ignored_witness`, `trim_commit_witness`, `choice_witness`, `round2_fail_applies_round1_witness`, `classic_before_space_witness`, `classic_after_space_witness`, `commit_failed_then_confirmed_witness`, `commit_unknown_witness`, `pending_invalidated_held_witness`, `classic_show_raw_witness`, `cancel_undo_witness`, `abort_mark_witness`, `generated_joined_witness`, `generated_frozen_in_choose_witness`, `replace_last_witness`, `choose_enter_commit_witness`, `choose_enter_failed_witness`, `choose_enter_unknown_witness`.
- `specs/fix_spec.qnt` (9/9 violated, 3.3 s – 3.9 s each): `check_finishes_witness`, `part_cap_witness`, `cut_check_witness`, `stale_batch_ignored_witness`, `apply_one_done_witness`, `apply_all_eligible_multi_witness`, `apply_failed_skips_witness`, `revert_done_witness`, `end_cancels_witness`.

## Differences & findings

- **No regressions**: every verdict that passed under old bounded Apalache or old Lean still passes; all 10 Quint invariants upgraded from bounded depth (4–7 steps) to exhaustive Veil (`all reachable states`).
- **Two Quint 0.35.0 Veil translator defects** and one cosmetic `raven verify` stdout label overlap are documented with minimal reproductions in [raven-findings.md](raven-findings.md).
- **All 371 mutants decided (`0 not_decided`)**: `370/370` non-equivalent mutants killed (`100.00% >= 80.0%` threshold; `239/239` Lean + `131/131` Quint, `100%` of procedures have at least one killed mutant), plus `1` justified equivalent mutant (`fix.revert:451` `drop s.ready = false`, `1/371 = 0.27% <= 10.0%`), exhaustively decided by Veil across all 5 `core/fix` `verify_modules` checks (`s.phase == .Showing` already implies `!s.ready` in every reachable state).

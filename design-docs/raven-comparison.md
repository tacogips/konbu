# Konbu Raven comparison

Old pin `19636c27f9bd2b46968aaa96343ecbfe8efcdb2c`. New pin `d097364f9215b92769a6e1d103569eab4a623684` from origin/main. The [baseline](raven-baseline.md) includes the original durations and bounds.

## Invariants

Raven used Veil without --max-steps because that flag selects the Java backend. Each native search had 180 seconds. Veil failed while building the checker in every case. None reached a counterexample or a proof. No model or bound changed. No unresolved search was repeated.

| Module | Initializer | Invariant | Old bounded result | Veil | Seconds | Diagnostic |
|---|---|---|---|---|---:|---|
| request_spec | default | safe | passed at 7 steps | no verdict | 45.64 | maximum recursion depth |
| fix_check_spec | default | safe | passed at 4 steps | no verdict | 31.97 | Application type mismatch |
| fix_reject_spec | default | safe | passed at 4 steps | no verdict | 37.06 | Application type mismatch |
| fix_apply_spec | init_low | safe | passed at 4 steps | no verdict | 47.23 | Application type mismatch |
| fix_apply_spec | init_high | safe | passed at 4 steps | no verdict | 50.65 | Application type mismatch |
| fix_apply_spec | init_single | safe | passed at 4 steps | no verdict | 46.97 | Application type mismatch |
| compose_spec | default | safe_text | passed at 4 steps | no verdict | 85.52 | maximum recursion depth |
| compose_spec | default | safe_state | passed at 4 steps | no verdict | 86.47 | maximum recursion depth |
| compose_spec | default | safe_scores | passed at 4 steps | no verdict | 89.40 | maximum recursion depth |
| compose_spec | default | safe_contract | passed at 4 steps | no verdict | 89.74 | maximum recursion depth |

## Lean

The compilation and definition audit used raven-lean olean with warnings as errors. This comparison does not claim that the entire product coverage pipeline passed.

| Source | Old | New | New wall seconds including queue |
|---|---|---|---:|
| proofs/DictProofs.lean | passed | passed | 118.22 |
| proofs/KanaProofs.lean | passed | passed | 38.17 |
| proofs/LatticeProofs.lean | passed | passed | 213.20 |
| proofs/RankProofs.lean | passed | passed | 29.03 |
| proofs/SegsProofs.lean | passed | passed | 58.82 |
| proofs/TextProofs.lean | passed | passed | 19.12 |
| proofs/VerifyProofs.lean | passed | passed | 186.81 |

## Witnesses

Raven refute used the Rust simulator with 20,000 samples, 60 steps and seed 42. The old checks used 5,000 samples, 40 steps and seed 42. A named violation is the required outcome.

| Package | Witness | Old | New | Seconds |
|---|---|---|---|---:|
| request_spec.qnt | reload_lands_witness | violated | violated | 6.65 |
| request_spec.qnt | off_after_three_witness | violated | violated | 9.03 |
| request_spec.qnt | scores_delivered_witness | violated | violated | 6.69 |
| request_spec.qnt | deliver_downgraded_witness | violated | violated | 6.37 |
| compose_spec.qnt | restored_commit_witness | violated | violated | 21.25 |
| compose_spec.qnt | stale_ignored_witness | violated | violated | 20.56 |
| compose_spec.qnt | trim_commit_witness | violated | violated | 20.55 |
| compose_spec.qnt | choice_witness | violated | violated | 20.54 |
| compose_spec.qnt | round2_fail_applies_round1_witness | violated | violated | 20.67 |
| compose_spec.qnt | classic_before_space_witness | violated | violated | 21.54 |
| compose_spec.qnt | classic_after_space_witness | violated | violated | 19.47 |
| compose_spec.qnt | commit_failed_then_confirmed_witness | violated | violated | 19.70 |
| compose_spec.qnt | commit_unknown_witness | violated | violated | 21.29 |
| compose_spec.qnt | pending_invalidated_held_witness | violated | violated | 20.97 |
| compose_spec.qnt | classic_show_raw_witness | violated | violated | 21.38 |
| compose_spec.qnt | cancel_undo_witness | violated | violated | 21.05 |
| compose_spec.qnt | abort_mark_witness | violated | violated | 20.50 |
| compose_spec.qnt | replace_last_witness | violated | violated | 20.49 |
| fix_spec.qnt | check_finishes_witness | violated | violated | 22.45 |
| fix_spec.qnt | part_cap_witness | violated | violated | 23.30 |
| fix_spec.qnt | cut_check_witness | violated | violated | 24.67 |
| fix_spec.qnt | stale_batch_ignored_witness | violated | violated | 23.60 |
| fix_spec.qnt | apply_one_done_witness | violated | violated | 23.64 |
| fix_spec.qnt | apply_all_eligible_multi_witness | violated | violated | 23.67 |
| fix_spec.qnt | apply_failed_skips_witness | violated | violated | 23.04 |
| fix_spec.qnt | revert_done_witness | violated | violated | 22.21 |
| fix_spec.qnt | end_cancels_witness | violated | violated | 18.92 |

## Remaining bounded checks

The existing Apalache results remain evidence only for their original revision. The ten checks above still need a bounded fallback if fresh verification is required. No new JVM was started for this comparison. Run a single fallback in the mise environment with `python -B scripts/bounded_fallback.py PACKAGE MODULE INVARIANT [--init NAME] --reason TEXT`. The command requires matching native no-verdict evidence, reads the exact original options and depth from coverage/map.json, and runs the pinned JDK for that check only. It does not turn the native result into a pass.

## Local evidence

Run `bin/raven home` in the preparation checkout to locate these records. Keep the original inputs and logs available until the migration is resolved.

- `baseline/checks.json` and `baseline/report.json` record the old evidence. Reuse avoided seven Lean compilations and ten Apalache checks, 2,468.25 seconds of recorded individual durations. Parallel wall time would differ.
- `migration.json` lists 37 native results, durations, hashes and log paths. All 37 were retrieved successfully in a dry evidence lookup with solver execution disabled.
- `lean-compare.jsonl` records the seven new compilation checks. `freshness.log` covers ten extraction checks and three code generator comparisons.
- `workflow/evidence` contains the raw logs and input manifests. The full test is separate from the production model checks.

## Final test and review

The first integration attempt stopped at the IMK object path on a volume with spaces. The second failed the obsolete assumption that Veil accepts a fabricated Quint version. The final version passed `mise run test` on 2026-12-30 at 10:19 JST, including all 31 negative suite cases. The final log is under `workflow/evidence/4dcdf83ecb0f11cb6c78543c79be85ba8b18cab08bcdbf7ef4e8d14b44642939-1798592969522651000.log`. Review also covered output resolution, process cleanup, cache keys and clean checkout bootstrap.

This result covers the isolated snapshot. The ongoing main checkout changed during verification, including compose and request. Reconcile the new sources, stamped model build and long evaluation test before integration. The linked Gekko checkout retains its existing local changes. No upstream branch has been updated.

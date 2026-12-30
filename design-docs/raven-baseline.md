# Konbu verification baseline

Raven `19636c27f9bd2b46968aaa96343ecbfe8efcdb2c`. Fetched main `e934d31d1ad746b70c942df0417455a752454356` lacks `cli/veil.odin`. Native verdicts remain pending.

The passing coverage report from 2026-12-30 05:08 JST matches lane C byte for byte. The table uses original run times excluding cache lookup. Each legacy cache entry matches the current source and import hashes, predates no input, and identifies the Raven source from the lane build stamp. The evidence snapshot adds the checkout revision to those historical keys.

| Check | Engine | Bound | Old verdict | Seconds |
|---|---|---|---|---:|
| proofs/DictProofs.lean | Lean 4.36.0 | 33 theorems, unbounded | passed | 176.76 |
| proofs/KanaProofs.lean | Lean 4.36.0 | 16 theorems, unbounded | passed | 62.03 |
| proofs/LatticeProofs.lean | Lean 4.36.0 | 11 theorems, unbounded | passed | 219.61 |
| proofs/RankProofs.lean | Lean 4.36.0 | 9 theorems, unbounded | passed | 81.36 |
| proofs/SegsProofs.lean | Lean 4.36.0 | 13 theorems, unbounded | passed | 187.86 |
| proofs/TextProofs.lean | Lean 4.36.0 | 9 theorems, unbounded | passed | 24.95 |
| proofs/VerifyProofs.lean | Lean 4.36.0 | 19 theorems, unbounded | passed | 464.40 |
| compose_spec.safe_text | Apalache 0.62.4 | 4 steps | passed | 268.19 |
| compose_spec.safe_state | Apalache 0.62.4 | 4 steps | passed | 323.05 |
| compose_spec.safe_scores | Apalache 0.62.4 | 4 steps | passed | 223.55 |
| compose_spec.safe_contract | Apalache 0.62.4 | 4 steps | passed | 117.53 |
| fix_check_spec.safe | Apalache 0.62.4 | 4 steps | passed | 43.89 |
| fix_reject_spec.safe | Apalache 0.62.4 | 4 steps | passed | 57.15 |
| fix_apply_spec.safe / init_low | Apalache 0.62.4 | 4 steps | passed | 36.56 |
| fix_apply_spec.safe / init_high | Apalache 0.62.4 | 4 steps | passed | 45.48 |
| fix_apply_spec.safe / init_single | Apalache 0.62.4 | 4 steps | passed | 73.92 |
| request_spec.safe | Apalache 0.62.4 | 7 steps | passed | 61.96 |

Lean compiled with warningAsError and passed the declaration audit. Declared theorem hypotheses still apply. The combined obligation check took 14.37 s.

## Rust simulations and Odin replay

Witnesses use 5,000 samples, 40 steps and seed 42. Fault probes use 300 samples and the replay step bound, also with seed 42. Witnesses and probes took 303.15 s together. Replay took 138.52 s together. The log has no individual simulation durations.

### request

All 4 expected violations reached. 8 procedure probes. Replay passed with 250 traces, 45 steps and seed 42.

`reload_lands_witness`, `off_after_three_witness`, `scores_delivered_witness`, `deliver_downgraded_witness`

### compose

All 14 expected violations reached. 19 procedure probes. Replay passed with 300 traces, 50 steps and seed 42.

`restored_commit_witness`, `stale_ignored_witness`, `trim_commit_witness`, `choice_witness`, `round2_fail_applies_round1_witness`, `classic_before_space_witness`, `classic_after_space_witness`, `commit_failed_then_confirmed_witness`, `commit_unknown_witness`, `pending_invalidated_held_witness`, `classic_show_raw_witness`, `cancel_undo_witness`, `abort_mark_witness`, `replace_last_witness`

### fix

All 9 expected violations reached. 15 procedure probes. Replay passed with 300 traces, 50 steps and seed 42.

`check_finishes_witness`, `part_cap_witness`, `cut_check_witness`, `stale_batch_ignored_witness`, `apply_one_done_witness`, `apply_all_eligible_multi_witness`, `apply_failed_skips_witness`, `revert_done_witness`, `end_cancels_witness`

## Additional Lean dependency

Gekko popup Place.lean audit and PlaceDriver.lean oracle generation passed in verify:gekko. The S06a progress record reports 8.77 s for the whole task. No individual timing is available. S10 also reports a successful audit. Lane C contains the matching sources and later Place.olean and rows.txt artifacts.

## Evidence

The worktree stores the original report and selected cache entries under `.raven/baseline/report.json` and `.raven/baseline/checks.json`. The source report is `../konbu/.raven/coverage/report.json`. The matching check store is `../konbu-lanes/c/konbu/.raven/coverage/check_cache/store.json`. See also `impl-plans/progress/S06a-gekko-parts.md` and `impl-plans/progress/S10-range-correction.md`.

Report SHA-256 `d55129d5deef44ead49c4fe66dc211bde55c6c333e8cf39f3678685ce520d596`.

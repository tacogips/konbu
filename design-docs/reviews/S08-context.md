# Independent Implementation Review: S08-context

Date: 2026-12-29  
Slice: `S08-context` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S08-context.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R3, R4, R6, R7, R10), [design.md](../design.md) (Sections 3, 5.3, 6, 7.1–7.3, 8.2, 9.1–9.2, 10.4, 11.2, 12–16), [reviews/S03-conversion.md](S03-conversion.md), [reviews/S08a-worker.md](S08a-worker.md), [reviews/S08b-context-eval.md](S08b-context-eval.md), [measurements.md](../measurements.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`, `.raven/eval/context.json`, `.raven/eval/keys.json`, `.raven/eval/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

All four medium findings (M1–M4) and both low findings (L1–L2) from the prior review pass have been resolved with regression tests and verified against a fresh `verify.log` (`2026-12-29 03:45:13`), `.raven/coverage/report.json`, and focused checks.

---

## Acceptance Check

1. **`eval/context.tsv` has >= 200 paired cases, >= 40 needing right context, with pairing and tune/test split check**: Met.
   - `verify.log` confirms `eval/context.tsv ok: 230 cases (115 pairs; left=160, right=70; tune=58 pairs [36 right], test=57 pairs [34 right])`, enforced by `tests/test_eval_context.py` and `cmd/konbu-eval/context.odin`.
2. **`mise run eval:context` passes design 16 gates on the real model; constants tuned on tune half only and recorded**: Met.
   - `verify.log` and `.raven/eval/context.json` confirm `mozc` `83.71%` (dict `71.01%`, tune `83.55%`, test `83.87%`, gate `>= 79%` PASS, target `>= 82%` met), `context test` `74.56%` (`+29.82 pts` above dict `44.74%`, gates `>= 60%` and `>= +15 pts` PASS, targets `>= 70%` and `>= +25 pts` met), `0` reading/protected/`path_ok`/`feasible`/`optimal_cert` failures, request p50 `3.970 ms` (`<= 20 ms` gate, `<= 8 ms` target), footprint `35.37 MB` (`<= 160 MB` gate, `<= 110 MB` target). Tune-only sweep values, both halves, and broken-dict share are recorded in `design-docs/measurements.md`.
3. **Blocked adapter 300-key benchmark in fake client via `mise run eval:keys` (`konbu --self-test --bench`) merged into `.raven/eval/report.json`**: Met.
   - `verify.log`, `.raven/eval/keys.json`, and `.raven/eval/report.json` confirm: `no_model` p50 `0.0043 ms` / p99 `0.0427 ms`, `blocked_model` p50 `0.0047 ms <= 0.5043 ms` / p99 `0.0516 ms` (gates `<= 16 ms`, targets `<= 8 ms` met), `300/300` keys finished while the blocking adapter remained held in `score` across all 4 alternating pairs + warmup, `final_text_matches_dict = true`, `path_ok_failures = 0`, footprint `8.08 MB` (no model, gate `<= 60 MB`) / `37.05 MB` (with `zenz-v3.5-xsmall`, gate `<= 160 MB`), atomically merged into `.raven/eval/report.json` under `"keys"`.
   - Prior M2 & L2 resolved: `app/konbu/bench.odin` now requires `with_model_measured && mem_with_model.ok && mem_with_model.phys_footprint_bytes <= MODEL_FOOTPRINT_GATE_BYTES` whenever `len(model_dir) > 0` and escapes JSON string paths via `write_json_escaped_string`. Independently verified `bin/Konbu.app/Contents/MacOS/konbu --self-test --bench --model-dir '/nonexistent/"bad\dir'` exits `1`, emits valid JSON with properly escaped `model_dir`, and sets `footprint_with_model_le_160mb = false` and `all_passed = false`.
4. **Stale, cancelled, late, and failed results change nothing on screen except failed/late round 2 applies round 1; display revised at most once per key; closed session result freed; 3 failures switch model off and menu shows it**: Met.
   - Prior M1 resolved: `engine/engine.odin` tracks monotonic `Engine.lattice_epoch` and full constraint metadata/value hashes (`lattice_matches`), `engine/session.odin` tracks `Session.last_lattice_epoch` with `session_lattice_matches`, and both `imk/model_host.odin` and `engine/model_rank.odin` guard `convert_with_prefix` so overwriting the shared `Engine` (e.g., `Space -> Escape` or another session) skips round 2 and applies round 1 cleanly. Verified by `test_s08_round2_skips_when_engine_lattice_overwritten_by_space_escape`.
   - Prior M4 resolved: `test_s08_stale_late_failed_round2_closed_and_three_failures` subtest `(e)` now uses `"食べる"` context with same-reading supersession (`"橋"` vs `"箸"`), asserting unchanged `host_marked_text`, unchanged `set_marked_calls`, and incremented `model_results_ignored`; `test_s08_lazy_start_slow_open_and_reload` asserts reload-cancelled round 1 leaves `"橋"` and `set_marked_calls` unchanged; `test_s08_multisession_settings_reload_and_waiting_round2_cancel` asserts reload-cancelled waiting round 2 applies held round 1 immediately.
   - `model_host_on_result` unconditionally frees every delivered `worker.Result` via `defer worker.free_result(res)` (verified with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` across debug, ASan, and release), refreshes `Model_Menu_State` from `worker.snapshot` on every result so 3 failures switch the model `Off` (`"Model: Off (dictionary only)"`), and enforces at most one display revision per key.
5. **Classic mode (`live` off) sends requests while kana is shown, Space uses the result, and live/classic match on `eval/context.tsv`**: Met.
   - Verified in `test_s08_classic_mode_requests_and_space` (pre-Space quiet raw kana, Space uses arrived model result, late result revises `Convert` once, open `Choose` stays frozen) and `.raven/eval/context.json` (`live_vs_classic`: `230/230 matched`, `scored_both = 230`, `live_ok = 518/518`, `classic_ok = 518/518`, `final_gen_unscored = 0`).
6. **Worker starts lazily at first `activateServer:`, opens on worker thread with no GPU work, keys during load use dictionary, `reload` returns at once and closes old before opening new, slow-open fake adapter tested**: Met.
   - Verified by `test_s08_lazy_start_slow_open_and_reload`, `worker/worker_test.odin`, `zenz_metal.test_metal_no_gpu_on_open_and_quiet_after_burst`, and `app/konbu/selftest.odin` (`check_model_worker_integration`).
   - Prior M3 resolved: `apply_loaded_settings` in `imk/model_host.odin` propagates `live` across all idle sessions in `st.entries` (and syncs privacy timers when `use_context` turns off), and `imk/session_host.odin` runs `model_host_on_activate(st)` in `finish_entry_callback` after `entry.in_flight` drops to `0` so synchronous `.Cancelled` delivery from `worker.reload` resolves held round 1 instead of being dropped. Verified by `test_s08_multisession_settings_reload_and_waiting_round2_cancel`.
7. **Worker tests pass under TSan and ASan with start failure, stop while running, and stop while waiting**: Met.
   - `verify.log` confirms 13/13 `worker` tests pass plain + ASan + TSan, and 51/51 `imk` tests pass debug + ASan + release with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
8. **Whole-sentence real-model typing test shows no switching back and forth**: Met.
   - `.raven/eval/context.json` `typing_stability` (20 sentences, 797 keys, 422 model requests): `model_revisions = 11`, `model_dict_flickers = 0`, `model_bounces = 0`, `settled_changes = 0`, `non_final_changed_pct = 0.79%` (PASS, target `<= 5%` met).
9. **Left/right context read once at start of composition (including `< 40` chars right context); context off sends none**: Met.
   - Verified by `test_s08_context_start_only_short_right_and_settings_toggle` and `check_model_worker_integration`.
   - Prior L1 resolved: `handle_session_undo` passes `&undo_ctx if st.use_context else nil` and both `handle_session_undo` and `reconcile_entry_undo` guard `set_entry_context` behind `if st.use_context`; all three `engine.session_abort_mark` paths in `imk/session_host.odin` call `invalidate_entry_request(st, entry)`. Verified by the undo-with-`use_context = false` assertion in `test_s08_context_start_only_short_right_and_settings_toggle`.
10. **S03 review low finding fixed with test**: Met (`engine/engine.odin` + `engine.test_convert_with_prefix_keeps_settled_constraints`).
11. **S08a-worker review low findings fixed**: Met (`worker/worker.odin` length clamping + `worker/worker_test.odin` deterministic in-flight deadline `score_calls` check, `result_scores`, snapshot clamping, and `reload` OOM tests).
12. **S08b-context-eval review low findings fixed**: Met (`engine/model_rank.odin` `MAX_RANK_WEIGHT`/`MAX_RANK_MARGIN`/`validate_rank_params` and `.Invalid` early-exit initialization, `cmd/konbu-eval/context.odin` CLI range checks, clamping in `engine/engine.odin` and `engine/session_keys.odin`, and `engine.test_s08b_early_exit_status_and_rank_param_bounds`).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`2026-12-29 03:44:13`, strictly newer than all source files) and `.raven/workflow/verify.log`:

- **No `core/` package was modified in `S08-context`** (all `core/*/*.odin` mtimes precede S08-context; `coverage/thresholds.json` is unchanged from design 15.2).
- **Overall metrics (all passing)**:
  - `core_entries_pct`: `100.00%` (`79/79`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`79/79`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`96/96`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`79/79`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.13%` (`227/229` non-equivalent, `230` counted, `1` equivalent = `0.43%`, threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (`79/79`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`37/37`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `100.00%` (`310/310`, threshold `>= 95.0%`)
  - `lean_audit`: `ok = true` (`12` modules, `4062` declarations, `0` problems)
  - `core_lines`: `2634/45452` (`5.8%`). All new code in `S08-context` is IMK/shell integration, adapter binding, lattice-epoch guarding, and benchmarking; request lifecycle, composition transitions, and candidate ranking remain in verified `core/request`, `core/compose`, and `core/rank`.
- **Lean (6 packages)**: `38/38` procs mapped (`0` exemptions), `50/50` functional theorems, `38/38` `no_fault` obligations, `106/107` mutants killed (`99.07%`):
  - `core/dict`: `8/8` procs, `13/13` theorems, `8/8` `no_fault`, `21/22` mutants
  - `core/kana`: `5/5` procs, `7/7` theorems, `5/5` `no_fault`, `15/15` mutants
  - `core/lattice`: `9/9` procs, `11/11` theorems, `9/9` `no_fault`, `26/26` mutants
  - `core/rank`: `4/4` procs, `5/5` theorems, `4/4` `no_fault`, `8/8` mutants
  - `core/segs`: `5/5` procs, `5/5` theorems, `5/5` `no_fault`, `15/15` mutants
  - `core/text`: `7/7` procs, `9/9` theorems, `7/7` `no_fault`, `21/21` mutants
- **Quint (3 packages)**: `41/41` procs mapped (`0` exemptions), `37/37` actions (`100%`), `310/310` branches (`100%`), `41/41` fault probes, `121/122` non-equivalent mutants killed (`1` equivalent in `compose.erase`):
  - `core/compose`: `18/18` procs, depth `4`, Apalache OK, `18/18` actions, `132/132` branches, `13/13` witnesses, `18/18` probes, `53/54` mutants (`1` equivalent)
  - `core/fix`: `15/15` procs, depth `4`, Apalache OK (5 checks), `11/11` actions, `120/120` branches, `9/9` witnesses, `15/15` probes, `44/45` mutants
  - `core/request`: `8/8` procs, depth `7`, Apalache OK, `8/8` actions, `58/58` branches, `4/4` witnesses, `8/8` probes, `24/24` mutants
- **Assessment**: Formal coverage has zero regressions, zero exemptions, substantive non-vacuous proofs and models tied to production code via fresh extraction and native replay, and `99.13%` mutant kill rate across all 79 core procedures.

---

## Findings

None. All prior findings (M1, M2, M3, M4, L1, L2) are resolved and verified.

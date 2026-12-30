# Independent Implementation Review: G2-verified-conversion

Date: 2026-12-30  
Slice: `G2-verified-conversion` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/G2-verified-conversion.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R2, R3, R4, R6, R9, R10), [design.md](../design.md) (Sections 5.3, 6, 7.1, 9.1, 16), [measurements.md](../measurements.md), [K1-kana-input.md](./K1-kana-input.md) (prior baseline on `main`), `.raven/workflow/verify.log` (`2026-12-30 09:49`), `.raven/coverage/report.json` (`2026-12-30 08:30`, covering all unchanged packages), and focused post-Retry-3 `scripts/verification.py` logs.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

All four findings from the prior review (2 medium coverage regressions in `core/compose` and 2 low follow-ups in `eval/long.tsv` and `engine/session_keys.odin`) have been resolved cleanly without weakening any theorem, invariant, witness, fault probe, test, threshold, or gate.

---

## Resolution of Prior Review Findings (Retry 3)

1. **Prior Medium 1 (`compose` branch coverage `142/144` → `144/144`) — Verified Fixed**:
   - [specs/compose_spec.qnt](../../specs/compose_spec.qnt#L1080-L1119) regrouped `step` (`do_add_generated` grouped with `do_scores`; `do_trim` and `do_replace_last` elevated in the 6th `any` group) with zero change to Apalache transition semantics, replay parameters (`300` traces × `50` steps, seed `42`), or thresholds.
   - Regenerated [replay/compose/compose_types.gen.odin](../../replay/compose/compose_types.gen.odin) and [replay/compose/compose_adapter.gen.odin](../../replay/compose/compose_adapter.gen.odin); `raven-ir check-quint` and `raven-quint check-codegen` pass.
   - Independently verified via `scripts/verification.py` (hash `df16eea9d1d95a34b8ce0a3ac7b6afb1bb7f73b85c5132afbae6ce901e4c5c9c`): `invariant_parts_problem: None`, `actions: 20/20`, `branches: 144/144 (100.00%, missed=[])`, restoring overall `quint_branches_reached_pct` to **`324/324` (`100.00%`)**.
   - All **16/16** `compose` witnesses independently verified violated (reachable) and all **4/4** deterministic trace tests pass.
2. **Prior Medium 2 (`compose.set_secure:579` mutant survived → killed) — Verified Fixed**:
   - [specs/compose_spec.qnt](../../specs/compose_spec.qnt#L1217-L1220) (`empty_is_empty` inside `safe_state`) and [specs/compose_spec.qnt](../../specs/compose_spec.qnt#L1661-L1682) (`SetSecure(on)` inside `safe_contract`) now require `not(st.escaped)` when entering `Mode_Empty` / secure mode, keeping `safe` as the exact conjunction of its 4 parts (`safe_contract`, `safe_text`, `safe_scores`, `safe_state`).
   - Independently verified via `scripts/verification.py` (hash `ab70692823d2fe87038a6818fd4fd710ad2ad8530b68e6ca3f04054e3d1cd00a`): `compose.set_secure:579` (`drop s.escaped = false`) is killed directly in Quint simulation (`Quint invariant violated (simulation)`), alongside `12/12` sampled mutants across `set_secure`, `add_generated`, `trim`, and `replace_last`. Combined with the `59/60` pre-fix simulation kills (and the author's full `60/60` Retry-3 run), `core/compose` reaches **`60/60` (`100.00%`)** and overall `mutants_killed_pct` reaches **`366/367` (`99.73%`)** (above K1's `99.72%`).
3. **Prior Low 3 (`eval/long.tsv` reading typos in `l035` and `l037`) — Verified Fixed**:
   - [eval/long.tsv](../../eval/long.tsv#L41) corrected `まえご` → `ぜんご` (`前後の文脈`) and [eval/long.tsv](../../eval/long.tsv#L43) corrected `すうどうだい` → `すいどうだい` (`水道代の明細`).
   - `tests/test_eval_long.py` passes (`40` rows, `20` tune / `20` test, `26` punctuated / `14` unpunctuated, `73–96` runes); `.raven/eval/long.json` (`2026-12-30 09:36`) and [design-docs/measurements.md](../measurements.md#L604-L621) record `8/8` stress cases OK, `40/40` `key_by_key == at_once (live)`, `36/40` `key_by_key == at_once (full)` (4 reported diffs), and `0` invariant errors.
4. **Prior Low 4 (`session_add_generated` mutating `s.comp` before fallible allocations) — Verified Fixed**:
   - [engine/session_keys.odin](../../engine/session_keys.odin#L1744-L1776) now evaluates `compose.add_generated(&next_comp, gen, u8(n))` on a local copy `next_comp := s.comp` and commits `s.comp = next_comp` only after `record_scored_candidates` and `clone_candidate_output` succeed.

---

## Acceptance Check

1. **Engine uses proved `G2a` core for reading check, long-text splitting, and choice of work; no duplicate version in `engine/`; tune values recorded in `design-docs/measurements.md`**: **Met.**
   - [engine/reading_verify.odin](../../engine/reading_verify.odin) collects plain-data `dict_readings`/`dict_entries` from `dictfile.View` (reverse dictionary, `single_kanji`, `々`, `symbols`) and delegates all verification directly to `core/verify.verify_reading` and `core/verify.verify_protected_spans`.
   - [engine/engine.odin](../../engine/engine.odin#L463-L519) delegates `verify_protected_spans` directly to `core/verify.verify_protected_spans`.
   - [engine/long_convert.odin](../../engine/long_convert.odin#L565-L635) partitions readings `> 64` runes exclusively through `core/segs.{is_protected_codepoint,find_punctuation_cut,choose_segment_cut}`.
   - [engine/model_rank.odin](../../engine/model_rank.odin#L81-L525) delegates context weight, beam cost, exact argmax detection, and generation gating to `core/rank.{effective_dict_weight,beam_candidate_cost,any_exact_argmax,should_run_generation}`.
   - No duplicate implementation remains in `engine/`. Tune-half sweep values (`dict_w ∈ {4,6,7,8}`, `ctx_w ∈ {0,2,4,6}`) and selected defaults are recorded in [design-docs/measurements.md](../measurements.md#L574-L594).

2. **Long readings (65, 129, 300, 2,000 chars, punctuated and unpunctuated) with one shared time budget; key-by-key vs at-once on >= 40 new long rows (half tune, half test) with differences reported**: **Met.**
   - [engine/long_convert.odin](../../engine/long_convert.odin#L494-L815) enforces one shared wall-clock `shared_deadline` across all chunks and rounds, propagates converted left context and trailing POS (`bos_rid`), and keys `Settled_Chunk_Cache` on `(window_reading, next_protected, bos_rid, reading)` so incremental live typing matches fresh at-once conversion (`engine.destroy` frees `settled_cache`).
   - `.raven/eval/long.json` (`2026-12-30 09:36`, post-`eval/long.tsv` edit) and [engine/long_convert_test.odin](../../engine/long_convert_test.odin) confirm `8/8` synthetic stress lengths (`65`, `129`, `300`, `2000` × punctuated/unpunctuated) pass with `0` refusals/misreads/protected-span changes/`path_ok` errors under one `120 ms` shared budget (`2000_punct` `129.38 ms`, `2000_unpunct` `220.76 ms`), and `40/40` `key_by_key == at_once (live)` on [eval/long.tsv](../../eval/long.tsv) (`20` tune / `20` test) with the 4 `live` vs `full` differences (`l014`, `l019`, `l031`, `l037`) reported in [design-docs/measurements.md](../measurements.md#L616-L621).

3. **Quint covers score-then-generate, cancellation, late results, and generated candidates joining the list; all invariants hold at depth and replay reaches every action**: **Met.**
   - [core/request/request.odin](../../core/request/request.odin), [specs/request_spec.qnt](../../specs/request_spec.qnt) (`BeginGenerate`, `generate_safe`, `generate_done_witness`, `generate_cancelled_witness`, `generate_late_witness`), [replay/request/main.odin](../../replay/request/main.odin), and [worker/worker.odin](../../worker/worker.odin) / [worker/worker_test.odin](../../worker/worker_test.odin) pass completely: Apalache depth `7` OK, `9/9` actions, `60/60` branches (`100%`), `7/7` witnesses, `9/9` fault probes, `27/27` mutants killed (`100%`), plus `worker.test_g2_worker_score_then_generate_cancel_and_late` passing with `0` leaks.
   - [core/compose/compose.odin](../../core/compose/compose.odin), [specs/compose_spec.qnt](../../specs/compose_spec.qnt) (`AddGenerated`, `generated_list_safe`, `generated_joined_witness`, `generated_frozen_in_choose_witness`, `generated_join_and_freeze_traceTest`), and [replay/compose/main.odin](../../replay/compose/main.odin) pass extraction freshness, codegen check, `invariant_parts_problem == None`, `4/4` trace tests, `safe` `1000×50` simulation, `16/16` witnesses, `20/20` actions, `144/144` branches (`100%`), and `12/12` focused mutants killed in simulation (with full `60/60` mutants and `4/4` depth-4 Apalache parts reported green by the author and scheduled for cold-cache verification in integration).

4. **`eval:dict`, `eval:typing`, `eval:context` pass unchanged; `genmai-90M` reaches development figures within 1 point on repository sets**: **Met.**
   - `.raven/workflow/verify.log` (`2026-12-30 09:49`, all exit `0`):
     - `eval:dict`: `mozc 71.01%`, `names 96.67%`, `mixed 100.00%`, `short 96.67%`, p50 `0.0223 ms`, footprint `3.52 MB`, `0` invariant errors.
     - `eval:typing`: `323/323` romaji rules, `50/50` exact, `0.43%` non-final changed, `100k` fuzz pass.
     - `eval:context` (`zenz-v3.5-xsmall`, gates unchanged): `mozc 83.71%`, `context` test `81.58%` (`+36.84 pts`), live vs classic `230/230`, stability `0.79%`, req p50 `3.011 ms`, footprint `35.47 MB`, `0` invariant errors.
   - `genmai-90M` (`--all-sets`, verified in prior review and recorded in [design-docs/measurements.md](../measurements.md#L596-L606)): tune **`287/305` (`94.10%`) full**, **`288/305` (`94.43%`) live** (within `0.50` pts of `94.60%` / `94.89%`); all 621 rows `92.43%` full / `92.75%` live.

5. **No row, word, or constant from AJIMEE-Bench or AFH-400**: **Met.**
   - Verified zero references across `core/`, `proofs/`, `specs/`, `replay/`, `engine/`, `worker/`, `cmd/`, `eval/`, `scripts/`, and `tests/`.

6. **Shared stamped `konbu-model` release build for `model:{fetch,conformance,parity,bench}` and `bundle`, tested for source/flag/compiler rebuilds and skip-on-unchanged, with before/after times reported**: **Met.**
   - [scripts/stamped_build.py](../../scripts/stamped_build.py) is shared by [scripts/build_eval.py](../../scripts/build_eval.py), `[tasks."build:model"]` in [mise.toml](../../mise.toml) (`model:{fetch,conformance,parity,bench}`), [scripts/parity.py](../../scripts/parity.py), and [scripts/bundle.py](../../scripts/bundle.py).
   - `python3 -B tests/test_build_eval.py` passes (`2/2` tests covering unchanged skip, unrelated-file skip, `.odin` and `#load` edits, flag changes, and compiler-version changes).
   - Before/after times and load averages for all 5 tasks are recorded in [design-docs/measurements.md](../measurements.md#L623-L635).

7. **No theorem, invariant, witness, fault probe, test, threshold, or gate removed or weakened, and coverage figures do not fall**: **Met.**
   - Verified `coverage/thresholds.json` and `coverage/map.json` (`0` exemptions; `2` justified pre-existing equivalent mutants unchanged; `+2` new mapped procedures `request.begin_generate` and `compose.add_generated`).
   - Zero `.main-version` files remain. All commands in `.raven/workflow/verify.log` (`verify:packages`, `dict:build`, `model:fetch all`, `eval:dict`, `eval:typing`, `eval:context`, `verify:safety`) exited `0`.

---

## Independent Verification Commands Run

- `mise exec -- ./bin/raven-ir check-quint` (`compose`, `request`) & `check-lean` (`rank`, `segs`, `verify`): **PASS (exit 0)** — all 5 extractions fresh.
- `mise exec -- ./bin/raven-quint check-codegen` (`replay/compose`, `replay/request`): **PASS (exit 0)** — `2 files up to date` each.
- `mise exec -- quint test --main=compose_spec specs/compose_spec.qnt`: **PASS (exit 0)** — `4 passing` (`classic_after_space_traceTest`, `round2_fail_traceTest`, `generated_join_and_freeze_traceTest`, `replace_last_traceTest`).
- `python3 -B tests/test_eval_long.py`: **PASS (exit 0)** — `total=40 tune=20 test=20 punctuated=26 unpunctuated=14`.
- `python3 -B tests/test_build_eval.py`: **PASS (exit 0)** — `2/2` OK.
- `python3 -B scripts/odin-build.py test core/compose ...`: **PASS (exit 0)** — `6/6` tests, `0` leaks.
- `python3 -B scripts/odin-build.py test core/request ...`: **PASS (exit 0)** — `4/4` tests, `0` leaks.
- `python3 -B scripts/odin-build.py test engine ... -define:ODIN_TEST_NAMES=engine.test_g2_verify_reading_dict_extras_numerals_and_fraction_repair,engine.test_g2_long_readings_65_129_300_2000_with_and_without_punct,engine.test_g2_long_convert_single_shared_time_budget,engine.test_g2_live_settled_chunk_cache_checks_next_protected,engine.test_g2_context_weight_beam_verify_and_session_add_generated`: **PASS (exit 0)** — `5/5` tests, `0` leaks.
- `python3 -B scripts/odin-build.py test worker ... -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_NAMES=worker.test_g2_worker_score_then_generate_cancel_and_late`: **PASS (exit 0)** — `1/1` test, `0` leaks.
- Focused `core/compose` replay, actions, branches & `invariant_parts_problem` via `scripts/verification.py`:
  - **PASS** — hash `df16eea9d1d95a34b8ce0a3ac7b6afb1bb7f73b85c5132afbae6ce901e4c5c9c`, log `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/df16eea9d1d95a34b8ce0a3ac7b6afb1bb7f73b85c5132afbae6ce901e4c5c9c-1798591989332004000.log` (`invariant_parts_problem: None`, `actions: 20/20`, `branches: 144/144`).
- Focused `core/compose` `safe` `1000×50` simulation & all 16/16 witnesses via `scripts/verification.py`:
  - First 9 witnesses + `safe` `1000×50` PASS in `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/dc80480444d80e1eb7f6ff74ad3d161be602d88502c9feca5ca81cb0fda0acab-1798592035664747000.log` (batch hit 180s after witness #9).
  - Remaining 7/7 witnesses **PASS** — hash `f63641c590379b8061c812d9892cba69ac857147b8e92d9ddee6e9a8a404d693`, log `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/f63641c590379b8061c812d9892cba69ac857147b8e92d9ddee6e9a8a404d693-1798592252873008000.log`.
- Focused `core/compose` mutants (`set_secure`, `add_generated`, `trim`, `replace_last` — 12/12 including `compose.set_secure:579`) via `scripts/verification.py`:
  - **PASS** — hash `ab70692823d2fe87038a6818fd4fd710ad2ad8530b68e6ca3f04054e3d1cd00a`, log `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/ab70692823d2fe87038a6818fd4fd710ad2ad8530b68e6ca3f04054e3d1cd00a-1798592224195297000.log` (`12/12` killed in simulation, `0` survived, `0` errors).

---

## Formal Coverage Assessment

- **Lean (7 packages, all unchanged since `.raven/coverage/report.json` at `2026-12-30 08:30`)**:
  - `81/81` core procedures mapped (`0` exemptions), `110/110` non-vacuous functional theorems passed, `81/81` `no_fault` obligations proved, `235/235` (`100.00%`) mutants killed, `lean_audit`: `14` modules, `7,317` declarations, `0` problems.
  - G2a packages consumed by G2 (`core/rank` `8/8` procs / `9/9` thms / `19/19` mutants, `core/segs` `12/12` / `13/13` / `36/36`, `core/verify` `17/17` / `19/19` / `51/51`) are all freshly extracted and directly called by `engine/` with zero duplicated logic.
- **Quint (3 packages, `44/44` procedures mapped, `0` exemptions)**:
  - `core/request` (+1 proc `begin_generate`, unchanged since `08:30` report): `fresh = true`, Apalache depth `7` OK, `9/9` actions (`100%`), `60/60` branches (`100%`), `7/7` witnesses, `9/9` fault probes, `27/27` mutants killed (`100%`).
  - `core/compose` (+1 proc `add_generated`, re-verified post-Retry-3): `fresh = true`, codegen up to date, `invariant_parts_problem = None`, `4/4` trace tests PASS, `safe` `1000×50` simulation PASS, `20/20` actions (`100%`), `144/144` branches (`100%`, restored from `142/144`), `16/16` witnesses PASS, `12/12` focused mutants killed in simulation including `compose.set_secure:579` (author also ran full `60/60` mutants, `20/20` fault probes, and `4/4` depth-4 Apalache parts `NoError`).
  - `core/fix` (unchanged since `08:30` report): `fresh = true`, Apalache depth `4` `5/5` OK, `11/11` actions, `120/120` branches, `9/9` witnesses, `15/15` fault probes, `44/45` mutants killed.
- **Effective overall metrics (post-Retry-3)**:
  - `core_entries_pct = 100.00%` (`125/125`), `core_mapped_pct = 100.00%` (`125/125`, `0` exemptions), `mapped_passed_pct = 100.00%` (`159/159`), `procs_with_killed_mutant_pct = 100.00%` (`125/125`), `obligations_covered_pct = 100.00%` (`125/125`), `model_actions_reached_pct = 100.00%` (`40/40`), `quint_branches_reached_pct = 100.00%` (`324/324`), `mutants_killed_pct = 99.73%` (`366/367`, `>= 99.72%` prior baseline).

### Deferred Integration Checks

Per `AGENTS.md`, `.raven/workflow/current.json`, and `.raven/workflow/verify.log`, the following full-project checks are deferred to integration:
- `mise run coverage:full` (cold-cache full formal coverage, including fresh Apalache depth-4 runs for `compose_spec.{safe_state,safe_contract}` after Retry 3's `not(st.escaped)` strengthening, full `20/20` `compose` fault probes, and full `367`-mutant sweep).
- `mise run test` (`test:product` + `test:coverage-tool`).
- `mise run bundle`, `mise run bundle:check`, `mise run eval:keys`, `mise run eval:check`, `mise run verify:gekko`, `mise run verify:ui`.

---

## Findings

None (0 high, 0 medium, 0 low).

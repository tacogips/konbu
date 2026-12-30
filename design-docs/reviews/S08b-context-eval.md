# Independent Implementation Review: S08b-context-eval

Date: 2026-12-28  
Slice: `S08b-context-eval` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S08b-context-eval.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R3, R10), [design.md](../design.md) (Sections 3, 5.3, 5.4, 6, 7.1–7.3, 8.2, 8.6, 15, 16), [reviews/S03-conversion.md](S03-conversion.md), [measurements.md](../measurements.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`, `.raven/eval/context.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 2 low findings.

---

## Acceptance Check

1. **`eval/context.tsv` has >= 200 cases in pairs with same reading and different answers, >= 40 needing right context; check enforces pairing and tune/test split; natural Japanese written for konbu**: Met.
   - Inspected all 230 rows of `eval/context.tsv`: 115 pairs (`p001`–`p115`), comprising 80 left-context pairs (160 cases) and 35 right-context pairs (70 cases, `>= 40` required). Every reading is pure hiragana of length 2–6 kana (`max_left = 17`, `max_right = 20`, no `expected == reading`), and every sentence is natural, unambiguous Japanese written for konbu.
   - Dictionary-only top-1 on `eval/context.tsv` is `43.48%` (`100/230`, below the 50% ceiling for a context-blind converter), while dictionary top-16 covers `230/230`.
   - Enforced offline by `tests/test_eval_context.py` (run in both `mise run test` and `mise run eval:context`) and independently by `load_and_validate_context_tsv` in `cmd/konbu-eval/context.odin`. Deterministic pair-preserving split via `dict.key_hash(pair_id) & 1`: `tune = 58 pairs` (116 cases, 36 right), `test = 57 pairs` (114 cases, 34 right).
2. **`mise run eval:context` with the real default model passes design 16 gates using design 6 ranking and design 5.3 two-round search**: Met.
   - Uses real `zenz-v3.5-xsmall` via `zenz_metal.adapter()` (`metal`, `rank_deadline_ms = 60`), `model.quantize` (whole-response rejection on NaN, infinity, positive value, or overflow), verified `core/rank` (`mix`, `admissible`, `choose` with proper-noun margin), and `engine.rank_two_round` (16-candidate round 1 + optional up-to-8-candidate prefix-filtered round 2 requiring `>= 25 ms` remaining on the same absolute deadline, up to 5,000 pops).
   - Verified in `.raven/workflow/verify.log`, `.raven/eval/context.json`, and an independent foreground `--verbose` run in an isolated `raven builds run` directory:
     - `mozc` (307 rows): dict `71.01% (218/307)` -> model `83.71% (257/307)` (`tune = 83.55%`, `test = 83.87%`); gate `>= 79%` PASS, target `>= 82%` met.
     - `context` `test` half (114 cases; 80 left, 34 right): dict `44.74% (51/114)` -> model `74.56% (85/114)`, gain `+29.82 pts` (`left: 46.25% -> 75.00%`, `right: 41.18% -> 73.53%`); gates `>= 60%` and `>= +15 pts` PASS, targets `>= 70%` and `>= +25 pts` met.
     - Invariants: `0` reading mismatches, `0` protected span changes, `0` `path_ok` failures, `0` `feasible` failures.
     - Latency (537 requests): `p50 = 4.364 ms` (gate `<= 20 ms` PASS, target `<= 8 ms` met), `p95 = 10.508 ms` (target `<= 25 ms` met), `p99 = 19.419 ms` at load `12.47/18.23/21.60` (independent run: `p50 = 3.391 ms`, `p95 = 6.729 ms`, `p99 = 10.739 ms`).
     - Memory (read after >2,000 keys): `ri_phys_footprint = 33.20 MB` (gate `<= 160 MB` PASS, target `<= 110 MB` met), `rss = 63.88 MB`.
3. **Constants tuned on the tune half only; tried values, both halves, and broken dictionary-correct share recorded in `design-docs/measurements.md`**: Met.
   - Confirmed `cmd/konbu-eval/context.odin:1084-1109` (`--tune-sweep`) calls `evaluate_mozc_with_model` and `evaluate_context_with_model` with `only_tune = true`, skipping every `is_test` row.
   - `design-docs/measurements.md` records all 28 sweep points (`lm_weight = 10`, `dict_weight in {3,5,6,7,8,10,12}`, `name_margin in {0,10000,15000,20000}`), selecting `lm_weight = 10`, `dict_weight = 7`, `name_margin = 15,000` (unchanged from `core/rank` defaults), along with full results for both halves and broken dictionary-correct counts (`mozc`: `14/218 = 6.42%`, target `<= 3%` honestly reported as missed, vs `53` fixed; `context`: `1/100 = 1.00%`, vs `71` fixed).
4. **Live and classic mode of the engine session give the same first result on every row of `eval/context.tsv` when model results are awaited**: Met.
   - `verify_live_vs_classic` (`cmd/konbu-eval/context.odin:519-592`) types every row of `eval/context.tsv` through live and classic `engine.Session` instances via `session_key` and `session_score_sync` (using `core/compose.scores`'s held round-1 / round-2 protocol), achieving `230/230 matched (0 mismatches)`.
   - Offline unit test `test_session_score_sync_live_and_classic_match` (`engine/model_rank_test.odin:274-336`) also verifies classic mode keeps raw kana on screen during `Edit` until Space.
5. **Whole-sentence live typing test with the real model shows model-chosen surfaces do not switch back and forth while typing continues**: Met.
   - `verify_model_typing_stability` (`cmd/konbu-eval/context.odin:647-970`) types 20 whole natural Japanese sentences (797 keys, 422 real model requests) through `engine.Session`: `model_revisions = 11`, `model_dict_flickers = 0`, `model_bounces = 0`, `settled_changes = 0`, `non_final_changed_pct = 2.61%` (gate `<= 10%` PASS, target `<= 5%` met), `reading_mismatches = 0`, `path_ok_failures = 0`.
   - Independently verified with `--verbose`: the single `model_unsettled_revisits = 1` occurs on sentence 17 (`span = [12,16)` `"かえして"`) where the model revised dict `"返して" -> "かえして"` while unsettled mid-clause and then revised `"かえして" -> "返して"` once `"かえる"` completed, with zero dictionary flickers and no further changes — consistent with design 7.2 ("The model can still revise a kept surface that is not settled").
6. **S03 low finding fixed with a test: `convert_with_prefix` keeps active constraints of settled segments**: Met.
   - `Engine` caches active constraint spans `(start, end)` in `last_constraints` / `last_constraint_count` during `convert` (safely copying only span indices, never borrowing caller `value` slices; cleared on `reset`), and `convert_with_prefix` accepts `constraints: []Constraint = nil` and replays explicit or cached boundaries into `build_candidate_from_path`.
   - Covered by `test_convert_with_prefix_keeps_settled_constraints` (`engine/model_rank_test.odin:17-95`) for both omitted/replayed and explicit constraints across a POS pair `(3, 5)` where `dictfile.is_segment_boundary(3, 5) == false`.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **No `core/` package was modified in `S08b-context-eval`.** Independently verified `core/rank` extraction freshness (`RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced core/rank proofs/extracted/Rank.lean` -> `ok`) and inspected `proofs/RankProofs.lean`: independent specs (`specMixInt`, `specEffInt`, `specSpanMatch`, `specAdmissible`, `ChooseInv`) are substantive and non-vacuous, and all thresholds in `coverage/thresholds.json` are unchanged from design 15.2.
- **Overall metrics (all passing)**:
  - `core_entries_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`59/59`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`71/71`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.41%` (`169/170` counted, `0` equivalent, threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (`59/59`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`21/21`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.68%` (`150/152`, threshold `>= 95.0%`)
  - `core_lines`: `2072/26132` (`7.93%`). All new code in this slice is shell orchestration (`engine/model_rank.odin`, `engine/session_keys.odin`) and offline evaluation (`cmd/konbu-eval/context.odin`); mixing, admissibility, candidate selection, segment keeping/settling, and round-1/round-2 holding remain in verified `core/rank`, `core/segs`, `core/lattice`, and `core/compose`.
- **Lean totals across 6 packages**: `38/38` procs mapped, `0` exemptions, `50/50` functional theorems, `38/38` `no_fault` obligations, `106/107` mutants killed (`99.07%`), all extractions fresh:
  - `core/rank` (directly exercised by this slice): `4/4` procs, `5/5` theorems (`mix_exact`, `admissible_protected`, `choose_mem`, `choose_max`, `gain_spec`), `4/4` `no_fault`, `8/8` mutants killed.
  - `core/dict`: `8/8` procs, `13/13` theorems, `8/8` `no_fault`, `21/22` mutants killed.
  - `core/kana`: `5/5` procs, `7/7` theorems, `5/5` `no_fault`, `15/15` mutants killed.
  - `core/lattice`: `9/9` procs, `11/11` theorems, `9/9` `no_fault`, `26/26` mutants killed.
  - `core/segs`: `5/5` procs, `5/5` theorems, `5/5` `no_fault`, `15/15` mutants killed.
  - `core/text`: `7/7` procs, `9/9` theorems, `7/7` `no_fault`, `21/21` mutants killed.
- **Quint totals across 2 packages**: `21/21` procs mapped, `0` exemptions, `21/21` actions reached, `150/152` branches (`98.68%`), `21/21` fault probes, `63/63` mutants killed (`100%`), all extractions fresh:
  - `core/compose` (directly exercised by `session_score_sync` and `verify_live_vs_classic`): `14/14` procs, `depth = 4`, `apalache_ok = true`, `14/14` actions, `100/102` branches, `7/7` witnesses, `14/14` fault probes, `42/42` mutants killed.
  - `core/request`: `7/7` procs, `depth = 7`, `apalache_ok = true`, `7/7` actions, `50/50` branches, `3/3` witnesses, `7/7` fault probes, `21/21` mutants killed.

---

## Safety, Package Boundaries & Verification Hygiene

- `mise run verify:safety`: PASS (`112 files, 0 findings`, all strict `odin check`s, safety checker tests, and Odin safety examples passed).
- `mise run verify:packages`: PASS (`82` production files checked; `engine` imports `model` while forbidding `model/bpe`, `model/zenz*`, `model/rwkv*` and remains portable; `cmd/konbu-eval` imports `model/zenz/metal` while forbidding `imk`, `vendor/gekko`, `core/request`, `model/rwkv*`).
- `mise run test`: PASS (`engine`: 34/34 tests with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`; `tests/test_eval_context.py`; `worker` plain/ASan/TSan; 21/21 `tests/coverage_negative.py` cases).
- Timestamps & hygiene: `.raven/workflow/verify.log`, `.raven/coverage/report.json`, and `.raven/eval/context.json` all postdate every modified source file, and no `.main-version` files remain.

---

## Findings

### Low

1. **CLI ranking weight and margin flags are not bounds-checked against `core/rank` `no_fault` preconditions**
   - **File**: `cmd/konbu-eval/context.odin:1032-1047` (and `engine/engine.odin:1426-1482`)
   - **Evidence**: `core/rank.choose` and `core/rank.mix` prove fault-freedom under `|lm_weight| <= rank.MAX_WEIGHT (1000)`, `|dict_weight| <= rank.MAX_WEIGHT (1000)`, and `|name_margin| <= rank.MAX_MARGIN (10^9)`. Default parameters and `--tune-sweep` satisfy these bounds, but `--lm-weight`, `--dict-weight`, and `--name-margin` in `run_context_eval` accept arbitrary integers and forward them through `rerank_candidates` / `rerank_extra_candidates` without range checks, so out-of-range CLI values could wrap silently in compiled Odin.
   - **Required change**: Reject `--lm-weight`, `--dict-weight`, and `--name-margin` values outside `[-rank.MAX_WEIGHT, rank.MAX_WEIGHT]` and `[-rank.MAX_MARGIN, rank.MAX_MARGIN]` in `cmd/konbu-eval/context.odin` (or clamp them in `rerank_candidates` and `rerank_extra_candidates`).

2. **Early-exit paths in `rank_two_round` and `session_score_sync` report `status = .Done` when no scoring ran**
   - **File**: `engine/model_rank.odin:158-174, 319-334`
   - **Evidence**: Both procedures initialize their result struct with `status = .Done` before validating `len(cands) > 0`, `handle != nil`, `adapter.score != nil`, and `build_request(...)`. On those early returns, `status` is reported as `.Done` even though the adapter was never invoked (`used_model == false`), which violates design 8.2's convention that an unexecuted or invalid request should not look like `.Done`.
   - **Required change**: Initialize `res := Two_Round_Result{}` (leaving `status = .Invalid`) and only set `status` from `adapter.score(...)` (or `.Failed` on quantization rejection).

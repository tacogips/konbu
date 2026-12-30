# S08b-context-eval Progress

Date: 2026-12-28

## Built

1. **Context evaluation dataset and offline validator (`eval/context.tsv`, `eval/README.md`, `tests/test_eval_context.py`)**
   - [eval/context.tsv](../../eval/context.tsv): 230 natural Japanese homophone cases in 115 pairs (`p001`..`p115`), all authored for konbu before running any model on them and never modified after seeing model outputs.
     - 80 `left`-context pairs (160 cases): distinct `left`, empty `right`, same reading (`>= 2` kana), different expected conversions.
     - 35 `right`-context pairs (70 cases `>= 40` required): identical empty `left`, distinct non-empty `right`, same reading, different expected conversions.
     - Deterministic pair-level `tune`/`test` split via `core/dict.key_hash(pair_id) & 1`: `tune = 58 pairs` (116 cases, 36 right), `test = 57 pairs` (114 cases, 34 right).
   - [eval/README.md](../../eval/README.md): documents all `eval/` datasets, licences, `context.tsv` format, pair-level split rules, and authoring discipline.
   - [tests/test_eval_context.py](../../tests/test_eval_context.py): offline validator run in `mise run test` and `mise run eval:context` enforcing `>= 200` cases, exact pairing (`count == 2`, same reading, different answers), `>= 40` right-context cases with identical `left` and distinct `right`, no duplicate triples, and balanced pair-preserving `tune`/`test` split.

2. **Engine two-round model ranking and S03 review fix (`engine/engine.odin`, `engine/model_rank.odin`, `engine/session_keys.odin`, `engine/engine_test.odin`, `engine/model_rank_test.odin`)**
   - **S03 low finding fixed**: `Engine` caches the active constraint boundaries from the last `convert` call (`last_constraints`, `last_constraint_count`, cleared on `reset`), and `convert_with_prefix` accepts `constraints: []Constraint = nil` and replays explicit or cached active constraint boundaries into `build_candidate_from_path`, preserving settled segment boundaries even when `dictfile.is_segment_boundary` returns `false` between adjacent POS IDs.
   - [engine/model_rank.odin](../../engine/model_rank.odin): adds `Rank_Params`, `default_rank_params`, `quantize_scores` (design 6: rejects whole response on NaN, Inf, positive log-prob, or overflow), `build_round2_prefix` (design 5.3), `build_request`, `rank_two_round` (16-candidate round 1 + optional up-to-8-candidate prefix-filtered round 2 sharing the same absolute deadline with `>= 25 ms` remaining), and `session_score_sync` (driving `session_scores` through the exact held round-1 / round-2 `core/compose` protocol). `engine` imports only the abstract `konbu:model` interface (enforced by `verify:packages`).
   - [engine/session_keys.odin](../../engine/session_keys.odin): passes optional `Rank_Params` through `session_scores` into `rerank_candidates` and `rerank_extra_candidates`.
   - [engine/model_rank_test.odin](../../engine/model_rank_test.odin): adds offline unit tests covering `convert_with_prefix` preserving settled constraints across non-boundary POS pairs (both omitted/replayed and explicit constraints), `quantize_scores` and `build_round2_prefix`, two-round success/fallback/deadline-drop behavior, and live-vs-classic `session_score_sync` agreement.

3. **Context evaluation command, tune-half sweep, and measurements (`cmd/konbu-eval/context.odin`, `cmd/konbu-eval/main.odin`, `mise.toml`, `design-docs/measurements.md`)**
   - [cmd/konbu-eval/context.odin](../../cmd/konbu-eval/context.odin): implements `konbu-eval context` using `engine` + real `zenz_metal.adapter()` (Metal with CPU fallback per design 8.6):
     - `--tune-sweep` mode sweeps `(lm_weight, dict_weight, name_margin)` strictly on the `tune` halves of `mozc.tsv` and `context.tsv` without touching the `test` halves.
     - Full `context` mode validates `eval/context.tsv`, evaluates `eval/mozc.tsv` and `eval/context.tsv` with two-round ranking and the real 60 ms deadline, verifies live vs classic first-result equivalence on all 230 rows of `eval/context.tsv`, runs a 20-sentence whole-sentence live typing stability check with the real model (`model_revisions`, `model_dict_flickers`, `model_bounces`, `model_unsettled_revisits`, `settled_changes`, `non_final_changed_pct`), measures request latency and process footprint/RSS, writes `.raven/eval/context.json`, and enforces all design 16 gates.
   - [mise.toml](../../mise.toml): adds `eval:context` task, adds `tests/test_eval_context.py` to `test`, and updates `verify:packages` so `engine` requires `model` (while forbidding `model/bpe`, `model/zenz*`, `model/rwkv*`) and `cmd/konbu-eval` requires `model`, `model/zenz`, `model/zenz/metal` (while forbidding `imk`, `vendor/gekko`, `core/request`, `model/rwkv*`).
   - [design-docs/measurements.md](../../design-docs/measurements.md): records the full 28-point tune-half sweep table (confirming `lm_weight=10`, `dict_weight=7`, `name_margin=15000` — unchanged from `core/rank` defaults) and final evaluation results across both halves, broken dictionary-correct shares, round-2 stats, typing stability, latency, and footprint.

## Commands Run and Results

| Command | Result | Details |
|---|---|---|
| `python3 -B tests/test_eval_context.py` | PASS (exit 0) | `230 cases (115 pairs; left=160, right=70; tune=58 pairs [36 right], test=57 pairs [34 right])` |
| `.raven/konbu-eval context --tune-sweep` | PASS (exit 0, 46s) | Tune-only 28-point sweep; best on tune: `lm_w=10, dict_w=7, name_margin=15000` (`mozc_tune=83.55%`, `mozc_broken=5/108`, `ctx_tune=73.28%`, `ctx_tune_right=75.00%`, `ctx_broken=0/49`) |
| `mise run verify:packages` | PASS (exit 0, 8.68s) | Darwin imports checked in 82 production files; `engine` and `cmd/konbu-eval` boundaries verified |
| `mise run verify:safety` | PASS (exit 0, 2.93s) | `odin safety: 112 files, 0 findings`; 6 checker tests + 7 Odin safety examples + all strict `odin check`s passed |
| `mise run test` | PASS (exit 0, 271.26s) | All offline Python (`build_paths`, `test_harness_timeout`, `test_fetch`, `test_parity`, `test_eval_context`, `test_imk_client`, `coverage_negative` 21/21) and Odin suites passed (`engine`: 34/34 tests with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`; `worker` plain/ASan/TSan) |
| `mise run coverage` | PASS (exit 0, 1007.64s) | All formal coverage gates OK (`core_entries=100.0%`, `core_mapped=100.0%`, `mapped_passed=100.0%`, `obligations_covered=100.0%`, `procs_with_killed_mutant=100.0%`, `mutants_killed=99.41%`, `model_actions_reached=100.0%`, `quint_branches_reached=98.68%`). No `core/` code changed. Report at `.raven/coverage/report.json` |
| `mise run dict:build` | PASS (exit 0, 10.07s) | Deterministic `.raven/konbu.dict` (`75,513,856` bytes), `verify` and `check-source` passed |
| `mise run model:fetch` | PASS (exit 0, 7.86s) | Verified and converted `zenz-v3.5-xsmall` (`120,422,400` bytes, 178 tensors) |
| `mise run eval:typing` | PASS (exit 0, 15.86s) | `323/323` Mozc romaji rules, `50/50` exact `eval/typing.tsv`, non-final changed `4.08%` (`<= 10%` gate PASS, `<= 5%` target met), 100k real-dict fuzz passed |
| `mise run eval:context` | PASS (exit 0, 24.37s) | `mozc`: `71.01% -> 83.71%` (`tune=83.55%`, `test=83.87%`, gate `>= 79%` PASS, target `>= 82%` met; broken `14/218 = 6.42%`, target `<= 3%` missed); `context`: `43.48% -> 73.91%` (`tune=73.28%`, `test=74.56%`, gain `+29.82 pts`, test left `75.00%`, test right `73.53%`, broken `1/100 = 1.00%`, gates `>= 60%` & `>= +15 pts` PASS, targets `>= 70%` & `>= +25 pts` met); live vs classic `230/230` matched; typing stability `11` model revisions, `0` dict flickers, `0` bounces, `1` unsettled revisit, `0` settled changes, `2.61%` non-final changed; `0` reading/protected/`path_ok`/`feasible` failures; latency `p50=2.065 ms`, `p95=4.226 ms`, `p99=6.200 ms` (load `27.53/28.23/23.42`); `ri_phys_footprint=33.16 MB`, `rss=63.83 MB`. Report at `.raven/eval/context.json` |

## Unverified / Deferred to Later Slices

- Asynchronous worker integration with `imk` controller sessions, `settings.json` (`context` toggle and model reload), `eval:keys` (300-key blocked-adapter benchmark through `konbu --self-test --bench`), and macOS menu status belong to `S08-context`.
- Second-model (`nagamochi-v1-stage2`) evaluation (`eval:second`) belongs to `S12-second-model`.
- Target `mozc_broken_target_3` (`<= 3%` correct dictionary results broken by the default model) was missed at `6.42%` (`14/218`) while net accuracy rose by `+12.70` percentage points (`53` fixed vs `14` broken); this is a non-gating target reported honestly per design 16.
- Latency targets were met even under shared-machine load (`13.57`–`27.53`); unloaded (`load < 2`) target confirmation can be repeated when the machine is idle.

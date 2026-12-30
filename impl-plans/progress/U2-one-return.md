# Progress: U2-one-return

## Summary

Implemented one-Return commit from the candidate list (`Mode.Choose`): pressing Return while the candidate list is open takes the focused candidate, closes the list, and commits the whole composition in a single step, while keeping digits/click (choose without committing), Escape (restore without committing), typing a letter (commit first and start new composition), Return without a list, and Control+Backspace one-shot undo intact.

## What Was Built

1. **Formal specification first (`specs/compose_spec.qnt`, `coverage/map.json`, `replay/compose/compose_*.gen.odin`)**:
   - `core/compose.enter` already implemented the exact checked one-step commit transition from `Mode.Choose` (`close_list = s.mode == .Choose`, `insert = s.reading`, `pending_insert = s.reading`, `pending_undo = true`, `mode = .Empty`, `refined = s.gen`, `cancel = true`, refusing without loss if `pending_insert > 0`, and passing through in `secure` mode), so no duplicate procedure was added to `core/compose/compose.odin`.
   - Added the explicit invariant `choose_enter_commits` to `specs/compose_spec.qnt` and included it in `safe_state` (checked as part of `safe`).
   - Added ghost state `pending_from_choose` and three reachability witnesses in `specs/compose_spec.qnt` and `coverage/map.json`:
     - `choose_enter_commit_witness` (one-step commit from `Choose` confirmed),
     - `choose_enter_failed_witness` (one-step commit from `Choose` refused by client),
     - `choose_enter_unknown_witness` (one-step commit from `Choose` resolved as `Unknown`).
   - Added four deterministic Quint trace tests (`choose_enter_commit_and_undo_traceTest`, `choose_enter_classic_traceTest`, `choose_enter_failed_late_score_and_focus_traceTest`, `choose_enter_unknown_and_secure_traceTest`) covering live/classic one-Return commit, undo, late model scores, failed commit + focus change, unknown commit, and secure input.
   - Regenerated `replay/compose/compose_types.gen.odin` and `replay/compose/compose_adapter.gen.odin` via `bin/raven-quint codegen replay/compose/raven.model.json`.
2. **Engine (`engine/session_keys.odin`)**:
   - Updated `session_key` (`case .Enter:`) so Return in `Mode.Choose` ensures the focused candidate is applied via `preview_focused_candidate(s)` (when `pending_insert == 0`) and commits the whole composition in one step via `finalize_whole_commit(s, .Enter, &agg)` (which routes through `core/compose.enter`, sets `pending_undo = true`, closes the list, and updates `bos_rid`).
   - Preserved `session_choose` (using `core/compose.choose`) for digits `1`..`9` and panel clicks so they continue returning to `Edit` / `Convert` without committing.
   - `imk/session_host.odin` already drove insertion, panel hiding, model cancellation, failed/unknown commit staging, focus-loss retry, secure-input handling, and post-confirmation `Control+Backspace` undo directly from `core/compose.Effect` and `pending_insert`.
3. **Tests, evaluation, self-test, and documentation**:
   - `core/compose/compose_test.odin`: added `test_enter_in_choose_one_step_commit_and_edge_cases`.
   - `engine/session_test.odin`: updated 100k randomized reading-preservation oracle and existing two-Return assertions; added `test_u2_one_return_from_choose_and_edge_cases` (live, classic multi-segment, undo, digits/click/Escape/letter, staged `Failed`/`Unknown`/late scores).
   - `cmd/konbu-eval/typing.odin`: updated the 100k real-dictionary fuzz oracle for one-Return commit in `Mode.Choose`.
   - `imk/controller_darwin_test.odin` and `imk/model_host_darwin_test.odin`: updated prior two-Return expectations and added `test_u2_one_return_choose_commit_undo_and_faults` (real `KonbuInputController` + `Fake_Client` covering live one-Return + undo, digit without commit, client refusal `.Failed` + late model score + retry, indeterminate `.Unknown` without duplication, focus loss, and secure input).
   - `app/konbu/selftest.odin`: updated `kikai`, panel scenario `1n/1o`, and drawing-failure scenario `3h` to verify single-Return commit from `Choose`.
   - `design-docs/design.md` (§7.1, §7.3) and `docs/manual-check.md`: documented `choose_enter_commits`, the new witnesses, and single-Return candidate-list commit.

## Formal Verification Evidence

Raven revision: `d097364f9215b92769a6e1d103569eab4a623684`.
`bin/raven veil install --check`: `ready /Users/taco/.builds/veil/quint-0.35.0-darwin-arm64`.
Evidence store: `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence`.

### Extraction, Codegen, Simulation, Replay, Fault Probe, and Mutants

| Check | Options / Bounds | Result | Hash | Log |
|---|---|---|---|---|
| `core/compose` extraction freshness | `bin/raven-ir extract-quint --fragment=advanced core/compose` vs `specs/extracted/compose.qnt` | passed | `82459b3c5db6d8e13d24d446691b2103e91b62f74d1da2107075de9f890a2028` | `.../82459b3c5db6d8e13d24d446691b2103e91b62f74d1da2107075de9f890a2028-1798629378075526000.log` |
| Replay codegen freshness | `bin/raven-quint check-codegen replay/compose/raven.model.json` | passed | `356d4466b5611d7cd1b0c685d481f349e0bb61322c1ec1b69c53fd8add42d1d2` | `.../356d4466b5611d7cd1b0c685d481f349e0bb61322c1ec1b69c53fd8add42d1d2-1798629378269699000.log` |
| Quint typecheck + trace tests | `quint typecheck` + `quint test --main compose_spec` (8/8 passing) | passed | `4d4fb8eb755e7bcde59cbceddc51608f1d7259934c829c3f5d998bdb02e150f9` | `.../4d4fb8eb755e7bcde59cbceddc51608f1d7259934c829c3f5d998bdb02e150f9-1798629384005660000.log` |
| Quint simulation (`safe`) | `--backend rust --invariant safe --max-samples 5000 --max-steps 40 --seed 42` | passed | `916fe145bfe149446d2d9a179b67a645c906431f1d4c81b4899097800ba36917` | `.../916fe145bfe149446d2d9a179b67a645c906431f1d4c81b4899097800ba36917-1798629394905926000.log` |
| Native replay + coverage (`core/compose`) | 300 traces × 50 steps, seed 42, `safe`; plain + instrumented: `20/20` actions, `144/144` (`100.00%`) branches, `0` leaks/bad frees | passed | `0a7275506dd6c75e0a14605204feb8fafe48513a5e38ae2e9f8d6cf778a5db6c` | `.../0a7275506dd6c75e0a14605204feb8fafe48513a5e38ae2e9f8d6cf778a5db6c-1798629422400473000.log` |
| Fault probe + mutants (`compose.enter`) | `coverage.run_fault_probe` (violated `safe` in 7 states, seed 42) + 3/3 mutants killed | passed | `08901bd7e97298fa1d049f91b53e788e5cecbe9cb385b822e536540f57056af6` | `.../08901bd7e97298fa1d049f91b53e788e5cecbe9cb385b822e536540f57056af6-1798630672984201000.log` |

### All 19 `compose_spec` Witnesses (`bin/raven quint refute`, Rust simulator, seed 42)

| Witness | Result | Hash | Log |
|---|---|---|---|
| `choose_enter_commit_witness` (new) | passed (violated) | `15765fe1f1be4e334f2fdcc60f7e71ebdee7eefb4c70838c1c48dca9b4d0f17f` | `.../15765fe1f1be4e334f2fdcc60f7e71ebdee7eefb4c70838c1c48dca9b4d0f17f-1798628802329632000.log` |
| `choose_enter_failed_witness` (new) | passed (violated) | `3c6ae4a428fc95a97496ab35cd852b239a6a2d0aba085fe5fb09c50a78ccca21` | `.../3c6ae4a428fc95a97496ab35cd852b239a6a2d0aba085fe5fb09c50a78ccca21-1798628814735493000.log` |
| `choose_enter_unknown_witness` (new) | passed (violated) | `f730ca204c40cde151d4fe54eb3957980a5b2b4dde311bc5397f28d386894982` | `.../f730ca204c40cde151d4fe54eb3957980a5b2b4dde311bc5397f28d386894982-1798628827925105000.log` |
| `restored_commit_witness` | passed (violated) | `3ca6a77c0a17d14ca6b09afb61cf17cf300820986639949db2a74e1aa55c2440` | `.../3ca6a77c0a17d14ca6b09afb61cf17cf300820986639949db2a74e1aa55c2440-1798629136251952000.log` |
| `stale_ignored_witness` | passed (violated) | `22d0e17670af864beb183f375fff08a07a8bf7bb7ff141b00a1755b0eefb27bd` | `.../22d0e17670af864beb183f375fff08a07a8bf7bb7ff141b00a1755b0eefb27bd-1798629358999497000.log` |
| `trim_commit_witness` | passed (violated) | `2a63715948345c9cd80b640fb27ff702724f177824fdd18237ec8346f2589f0e` | `.../2a63715948345c9cd80b640fb27ff702724f177824fdd18237ec8346f2589f0e-1798629371102134000.log` |
| `choice_witness` | passed (violated) | `abe0fe4a98993585920062e800cd7612752107a24b155706ab47318ba8a6e4d3` | `.../abe0fe4a98993585920062e800cd7612752107a24b155706ab47318ba8a6e4d3-1798629383169515000.log` |
| `round2_fail_applies_round1_witness` | passed (violated) | `b6c0710bc33a48adaf4728c7dd6669284e41881dbefeb059dbc93d9b070897e0` | `.../b6c0710bc33a48adaf4728c7dd6669284e41881dbefeb059dbc93d9b070897e0-1798629396819911000.log` |
| `classic_before_space_witness` | passed (violated) | `e4cb86dafac11804724a0a9bfcc7f3439a4cf07dd892caa7a9da3865d0a68374` | `.../e4cb86dafac11804724a0a9bfcc7f3439a4cf07dd892caa7a9da3865d0a68374-1798629409325380000.log` |
| `classic_after_space_witness` | passed (violated) | `96904c90faff64886868db8bb26e53b9aeab8f432fd4e847d4cba875a6918ab8` | `.../96904c90faff64886868db8bb26e53b9aeab8f432fd4e847d4cba875a6918ab8-1798629421904705000.log` |
| `commit_failed_then_confirmed_witness` | passed (violated) | `40bccfc31d581413496f5da64ad18178654266e148671eb0ad78c184f4c27b5a` | `.../40bccfc31d581413496f5da64ad18178654266e148671eb0ad78c184f4c27b5a-1798629438002015000.log` |
| `commit_unknown_witness` | passed (violated) | `c7c6e6fbf33d83b8de6668177dc1376ab368b02209d05e61df81e9734ccb2ce8` | `.../c7c6e6fbf33d83b8de6668177dc1376ab368b02209d05e61df81e9734ccb2ce8-1798629911296136000.log` |
| `pending_invalidated_held_witness` | passed (violated) | `1bb2487ab7b10c93cce5c2846fb0aeb90d2926de76d14e235482810f0de2b288` | `.../1bb2487ab7b10c93cce5c2846fb0aeb90d2926de76d14e235482810f0de2b288-1798629924046772000.log` |
| `classic_show_raw_witness` | passed (violated) | `ea808fa8766e7b8f0527d0b04fd5d7e1fda9d44d044b8487b73df34be676e7f0` | `.../ea808fa8766e7b8f0527d0b04fd5d7e1fda9d44d044b8487b73df34be676e7f0-1798629940438456000.log` |
| `cancel_undo_witness` | passed (violated) | `e7c29d31ff1fba29bd771b3d24eb7cf6377c0b959d53a29e03925a44bd99b5a1` | `.../e7c29d31ff1fba29bd771b3d24eb7cf6377c0b959d53a29e03925a44bd99b5a1-1798629952992759000.log` |
| `abort_mark_witness` | passed (violated) | `455863215829c67f9d4935f3c7b4483b7cf44dd04571403a73c70d79a87f4647` | `.../455863215829c67f9d4935f3c7b4483b7cf44dd04571403a73c70d79a87f4647-1798629965572802000.log` |
| `generated_joined_witness` | passed (violated) | `b129074ea55774d690c8b36541c033607c47544df327dd7a1fe28c3d47fc201c` | `.../b129074ea55774d690c8b36541c033607c47544df327dd7a1fe28c3d47fc201c-1798629977305670000.log` |
| `generated_frozen_in_choose_witness` | passed (violated) | `c5994c3590fd8817aa138591e40de4fe3f6f0525a636936672bc8419cc9f4bcd` | `.../c5994c3590fd8817aa138591e40de4fe3f6f0525a636936672bc8419cc9f4bcd-1798629987245179000.log` |
| `replace_last_witness` | passed (violated) | `2a6611477316f6d914511cf8843f36792345ec6f6498e63fe78ebdf4d58ef480` | `.../2a6611477316f6d914511cf8843f36792345ec6f6498e63fe78ebdf4d58ef480-1798629997089008000.log` |

### Four `compose_spec` Invariants (Veil first, then `scripts/bounded_fallback.py` at depth 4)

Every Veil check ran at the default 180 s limit and returned `no verdict` (`rc=3`, Lean `maximum recursion depth has been reached`), matching `design-docs/raven-comparison.md`. Each bounded Apalache fallback ran at `--max-steps 4` with explicit `--limit` justified by the 118–323 s baseline in `design-docs/raven-baseline.md`.

| Invariant | Veil Key (`no verdict`, `rc=3`) | Bounded Fallback (`NoError`, depth 4) | Bounded Log |
|---|---|---|---|
| `compose_spec.safe_text` | `b7e344a3d0d0fc1241e7ef07d8bcf990c02c6febc0656735711db04c085829a7` (wrapper `670fe66e...`) | passed (`--limit 600`) | `.../c70a8f1da3afacb95fdd9f7db7e2e32ed41a4831cabab1b65bab27e534dedc56-1798630037412894000.log` |
| `compose_spec.safe_state` (incl. `choose_enter_commits`) | `1339da1e6414493c2a60229e5f7f9c1b3719938f006dbdd2dfb5687a2bf658f1` (wrapper `0ddabf09...`) | passed (`--limit 600`) | `.../54c0c7b112f792e53a00b10a03e5db10cf463d9f7e1ad3e01b749c4bb11335f2-1798630137374793000.log` |
| `compose_spec.safe_scores` | `914a3482b67ed4c7288770c48eadcf05b2dadf32e1d253afa1bd227526d7a55d` (wrapper `cd6b135c...`) | passed (`--limit 600`) | `.../54e6eb9159cc91d89aa0b06844844514e83a9d3ecec22bf051e0f4a75a6886d8-1798630154919059000.log` |
| `compose_spec.safe_contract` | `d76d97a57be0c9df94af250394a6a3092416ff2e95f74057c2969fe9b2a499f3` (wrapper `ca758353...`) | passed (`--limit 360`) | `.../98f28c20f7d16e2a91742ad6645635715bf7b87c9465adf884ee8daec0009f16-1798630233427008000.log` |

Unchanged Lean proofs (`Text`, `Dict`, `Rank`, `Segs`, `Lattice`, `Kana`, `Verify`) and unchanged Quint packages (`core/request`, `core/fix`) were not modified and reuse prior passing evidence.

## Unit, Package, Safety, and Slice Checks

| Command | Result |
|---|---|
| `odin test core/compose` (`-o:none`, fatal bad memory) | PASS (7/7 tests) |
| `odin test engine` (`-o:none`, fatal bad memory) | PASS (79/79 tests, incl. `random_100k_keys` seed `0x5eedc0de20260004` and `test_u2_one_return_from_choose_and_edge_cases`) |
| `odin check cmd/konbu-cli`, `odin check cmd/konbu-eval`, `odin test correct` (14/14), `odin test cmd/konbu-eval` (12/12) | PASS |
| `mise run verify:packages` | PASS (`Darwin imports checked in 122 production files`) |
| `mise run verify:safety` | PASS (`odin safety: 173 files, 0 findings`, 6 checker tests, 7 example tests) |
| `python3 -B tests/test_imk_client.py` | PASS (debug 69/69, ASan 69/69, release 69/69 + static guards) |
| `mise run eval:typing` | PASS (`50/50 exact`, non-final changed `30/7026 = 0.43%`, 100k real-dict fuzz `passed=true`) |
| `mise run bundle` | PASS (`bin/Konbu.app` built and ad-hoc signed) |
| `mise run bundle:check` | PASS (`selectors=12/12 lifecycle=OK typing=50/50 scenarios=28/28 panel=3/3 path_ok_failures=0 real_model=OK`, `konbu-ui --smoke` ok) |
| `mise run eval:keys` | PASS (`no_model p50=0.0078ms p99=0.1174ms`, `blocked p50=0.0081ms p99=0.1242ms finished=300/300 text_match=true`, `footprint_with_model=43.53MB`, `load=4.08/6.35/7.75`) |

## Deferred to Stage 4 Integration / Unverified

- Complete offline test suite `mise run test` (including `tests/coverage_negative.py` and `verify:sanitizers` across all packages).
- Uncached full coverage gate `mise run coverage:full` across all Lean and Quint packages (including full mutant sweep of all 19 other unchanged `compose` procedures).
- Full evaluation suite `mise run eval` (`eval:dict`, `eval:context`, `eval:check`, `eval:long`, `eval:second`) and `mise run soak`.
- Interactive verification of single-Return candidate commit and Control+Backspace undo in live macOS applications under a real `IMKServer` (tracked as unverified in `docs/manual-check.md`).

# Independent Implementation Review: U2-one-return

Date: 2026-12-30 (Attempt 2, post-sync with `U1-japanese-texts`)  
Slice: `U2-one-return` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/U2-one-return.md))  
Reviewed against: [requirements.md](../requirements.md) (`R3`, `R5`, `R10`), [design.md](../design.md) (§7.1, §7.3), [compose.odin](../../core/compose/compose.odin), [compose_spec.qnt](../../specs/compose_spec.qnt), [coverage/map.json](../../coverage/map.json), [coverage/thresholds.json](../../coverage/thresholds.json), [replay/compose/main.odin](../../replay/compose/main.odin), [engine/session_keys.odin](../../engine/session_keys.odin), [engine/session_commit.odin](../../engine/session_commit.odin), [imk/session_host.odin](../../imk/session_host.odin), [cmd/konbu-eval/typing.odin](../../cmd/konbu-eval/typing.odin), [app/konbu/selftest.odin](../../app/konbu/selftest.odin), [docs/manual-check.md](../../docs/manual-check.md), and `/Volumes/NVME 4TB/builds/raven/konbu-cb4c429d153b5016/workflow/verify.log`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **Design first: Quint model of `core/compose` and new invariant stated before Odin code; Return in the candidate list takes the focused candidate, closes the list, and commits the whole composition in one step**: **Met.**
   - [core/compose/compose.odin](../../core/compose/compose.odin#L140-L163) (`enter`) already implemented the checked one-step commit transition from `Mode.Choose` (`close_list = s.mode == .Choose`, `insert = s.reading`, `pending_insert = s.reading`, `pending_undo = true`, `mode = .Empty`, `refined = s.gen`, `cancel = true`, refusing without loss if `pending_insert > 0`, and passing through in `secure` mode), so no duplicate procedure was introduced.
   - [specs/compose_spec.qnt](../../specs/compose_spec.qnt#L1339-L1365) states the explicit invariant `choose_enter_commits` and includes it in `safe_state` ([L1939](../../specs/compose_spec.qnt#L1939)) / `safe` ([L1947](../../specs/compose_spec.qnt#L1947)), plus ghost state `pending_from_choose`, three new reachability witnesses, and four deterministic trace tests.
   - [engine/session_keys.odin](../../engine/session_keys.odin#L1475-L1486) updates `session_key` (`case .Enter:`) to apply `preview_focused_candidate(s)` when `s.comp.mode == .Choose && s.comp.pending_insert == 0` and commit the whole composition via `finalize_whole_commit(s, .Enter, &agg)` (which routes through `core/compose.enter`, stages all `display_segs`, updates `bos_rid`, clears active buffers, and enables undo upon confirmation). [imk/session_host.odin](../../imk/session_host.odin#L1861-L1962) drives client `insert_text_checked`, panel hiding (`sync_panel_for_session` when `mode != .Choose`), worker cancellation (`model_host_after_step`), and undo tracking directly from `core/compose.Effect` and `pending_insert`.

2. **All other keys keep their meaning (digits/click choose without commit; Escape closes without commit; Return without list commits as before; Control+Backspace restores after commit; letter in list commits first)**: **Met.**
   - Digits `1`..`9` and panel clicks still call `session_choose` ([engine/session_keys.odin:825-863](../../engine/session_keys.odin#L825-L863), [imk/session_host.odin:1587](../../imk/session_host.odin#L1587), [L2304](../../imk/session_host.odin#L2304)), routing through `core/compose.choose` to return to `Edit` (live) or `Convert` (classic) without committing.
   - Escape in `Choose` restores the pre-list snapshot and returns without committing ([engine/session_keys.odin:1286-1320](../../engine/session_keys.odin#L1286-L1320)).
   - Return outside `Choose` continues through `finalize_whole_commit(s, .Enter, &agg)`.
   - Control+Backspace after confirmed one-Return commit from `Choose` verifies the committed chosen candidate (`last_commit_surface` and confirmed UTF-16 `undo_commit_range`) and restores the composition identically to the previous two-Return flow (`test_u2_one_return_from_choose_and_edge_cases` in [engine/session_test.odin:5571-5751](../../engine/session_test.odin#L5571-L5751) and `test_u2_one_return_choose_commit_undo_and_faults` in [imk/controller_darwin_test.odin:5007-5251](../../imk/controller_darwin_test.odin#L5007-L5251)).
   - Typing a letter in `Choose` still commits first and starts a new composition (`handle_char_key` in [engine/session_keys.odin:947-995](../../engine/session_keys.odin#L947-L995)).

3. **No text lost or inserted twice on client refusal (`.Failed`), partial/indeterminate commit (`.Unknown`), late model results, focus change, and secure input; covered by model and replay against real Odin code**: **Met.**
   - **Model + replay**: `specs/compose_spec.qnt` covers all five cases in `safe` (`no_text_lost`, `pending_commit_safe`, `stale_ignored`, `revised_once`, `choice_frozen`, `secure_silent`, `choose_enter_commits`), the three new witnesses, and `choose_enter_failed_late_score_and_focus_traceTest` / `choose_enter_unknown_and_secure_traceTest` ([specs/compose_spec.qnt:2046-2087](../../specs/compose_spec.qnt#L2046-L2087)). Regenerated replay (`replay/compose`) verified 300 traces × 50 steps against real `core/compose` with 0 diffs, 0 leaks, 0 bad frees.
   - **Runtime (`core`, `engine`, `imk`)**: `test_enter_in_choose_one_step_commit_and_edge_cases` ([core/compose/compose_test.odin:430-518](../../core/compose/compose_test.odin#L430-L518)), `test_u2_one_return_from_choose_and_edge_cases` (§3), and `test_u2_one_return_choose_commit_undo_and_faults` (§2–§4) verify real `KonbuInputController` + `Fake_Client` behavior for `.Failed` + late model score + retry, `.Unknown` (`no_document_access` + `throw_after_insert`), focus loss (`controller_deactivate`), and secure input (`is_secure_input` dropping pending text without writing into the secure field).

4. **New witnesses reach one-step commit from list, failed, and unknown results; new branches covered; fault probes and mutants run**: **Met.**
   - `choose_enter_commit_witness`, `choose_enter_failed_witness`, and `choose_enter_unknown_witness` are added to [specs/compose_spec.qnt:1967-1969](../../specs/compose_spec.qnt#L1967-L1969) and [coverage/map.json:108-110](../../coverage/map.json#L108-L110), and all 19 `compose_spec` witnesses reached their expected violations under `bin/raven quint refute` (Rust simulator, seed 42).
   - Instrumented replay reached `20/20` actions and `144/144` (`100.00%`) branches in `core/compose`.
   - `compose.enter` passed fault probe (violated `safe` in 7 states, seed 42) and killed `3/3` mutants (`negate`, `|| -> &&`, `== -> !=`), matching `scripts/coverage.py`'s up-to-3-mutants-per-procedure rule.

5. **Extraction fresh, simulation and witnesses pass, replay passes with existing counts, four compose invariants checked Veil-first then `scripts/bounded_fallback.py` at existing depth**: **Met.**
   - Verified directly against current synchronized lane C sources and `vendor/raven` HEAD `d097364f9215b92769a6e1d103569eab4a623684`; every cited evidence record in `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence` matches current input hashes (`0` stale inputs, `0` log hash mismatches, `0` Raven commit mismatches).

6. **Typing scenarios, self-test, and documents describe one Return; no theorem, invariant, witness, fault probe, test, threshold, or gate removed or weakened**: **Met.**
   - Verified post-sync that all U2 updates remain intact alongside `U1-japanese-texts` in [cmd/konbu-eval/typing.odin](../../cmd/konbu-eval/typing.odin), [app/konbu/selftest.odin](../../app/konbu/selftest.odin) (`kikai`, panel `1n/1o`, draw-failure `3h`), [engine/session_test.odin](../../engine/session_test.odin), [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin), [imk/model_host_darwin_test.odin](../../imk/model_host_darwin_test.odin), [design-docs/design.md](../design.md) (§7.1, §7.3), and [docs/manual-check.md](../../docs/manual-check.md), with no leftover conflict markers or `.main-version` files.
   - Verified [coverage/thresholds.json](../../coverage/thresholds.json), `equivalent_mutants` in [coverage/map.json](../../coverage/map.json), and all prior invariants/witnesses/tests are intact and unweakened.

---

## Findings

None (0 high, 0 medium, 0 low).

---

## Evidence Audit & Independent Focused Verification

### Evidence Store Audit (`/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence`)

Audited against current synchronized lane C tree, `vendor/raven` HEAD `d097364f9215b92769a6e1d103569eab4a623684`, and `bin/raven veil install --check` (`ready /Users/taco/.builds/veil/quint-0.35.0-darwin-arm64`). All 33 cited formal checks and 4 Veil wrappers (37 records total) had intact JSON manifests, intact logs with matching `log_hash`, matching Raven commit, and `0` stale inputs:

- Extraction freshness (`core/compose` vs `specs/extracted/compose.qnt`): `passed`, hash `82459b3c5db6d8e13d24d446691b2103e91b62f74d1da2107075de9f890a2028`.
- Replay codegen freshness (`replay/compose/raven.model.json`): `passed` (`2 files up to date`), hash `356d4466b5611d7cd1b0c685d481f349e0bb61322c1ec1b69c53fd8add42d1d2`.
- Quint typecheck + trace tests (`compose_spec`): `passed` (`8 passing`), hash `4d4fb8eb755e7bcde59cbceddc51608f1d7259934c829c3f5d998bdb02e150f9`.
- Quint simulation (`safe`, Rust backend, 5,000 samples × 40 steps, seed 42): `passed`, hash `916fe145bfe149446d2d9a179b67a645c906431f1d4c81b4899097800ba36917`.
- Native replay + branch instrumentation (`replay/compose`, 300 traces × 50 steps, seed 42, `safe`): `passed` (`20/20` actions, `144/144 = 100.00%` branches, `leaks=0 bad_frees=0`), hash `0a7275506dd6c75e0a14605204feb8fafe48513a5e38ae2e9f8d6cf778a5db6c`.
- Fault probe + mutants (`compose.enter`): `passed` (fault probe violated `safe` in 7 states, seed 42; `3/3` mutants killed), hash `08901bd7e97298fa1d049f91b53e788e5cecbe9cb385b822e536540f57056af6`.
- All 19 `compose_spec` witnesses (`bin/raven quint refute`, Rust simulator, seed 42): all `19/19` `passed` (violated), including `choose_enter_commit_witness` (`15765fe1...`), `choose_enter_failed_witness` (`3c6ae4a4...`), and `choose_enter_unknown_witness` (`f730ca20...`).
- Four `compose_spec` invariants — Veil-first (`no verdict`, 180 s limit, `stale=[]` against current `specs/compose_spec.qnt` and `specs/extracted/compose.qnt`, verified under `evidence/quint/{b7e344a3...,1339da1e...,914a3482...,d76d97a5...}.json`) followed by `scripts/bounded_fallback.py` at depth 4 (`The outcome is: NoError` and `[ok] No violation found`):
  - `safe_text`: `passed` (`--limit 600`), hash `c70a8f1da3afacb95fdd9f7db7e2e32ed41a4831cabab1b65bab27e534dedc56`
  - `safe_state` (incl. `choose_enter_commits`): `passed` (`--limit 600`), hash `54c0c7b112f792e53a00b10a03e5db10cf463d9f7e1ad3e01b749c4bb11335f2`
  - `safe_scores`: `passed` (`--limit 600`), hash `54e6eb9159cc91d89aa0b06844844514e83a9d3ecec22bf051e0f4a75a6886d8`
  - `safe_contract`: `passed` (`--limit 360`), hash `98f28c20f7d16e2a91742ad6645635715bf7b87c9465adf884ee8daec0009f16`

### Gate Log (`/Volumes/NVME 4TB/builds/raven/konbu-cb4c429d153b5016/workflow/verify.log`, Dec 30 20:48 JST)

All 7 slice checks exited `0` after the 20:47:23 sync:
- `mise run verify:packages`: exit 0 (`Darwin imports checked in 125 production files`, load `0.83/1.79/4.01`)
- `mise run verify:safety`: exit 0 (`odin safety: 176 files, 0 findings`, 6 checker tests, 7 example tests, load `1.09/1.83/4.01`)
- `mise run eval:typing`: exit 0 (`323/323` romaji rules, `50/50` exact, non-final changed `30/7026 = 0.43%`, 100k real-dict fuzz `passed=true`, load `1.31/1.85/3.99`)
- `mise run eval:keys`: exit 0 (`no_model p50=0.0080ms p99=0.1166ms`, `blocked p50=0.0082ms<=0.5080ms p99=0.1278ms`, `finished=300/300 text_match=true`, `path_ok_fail=0`, `footprint_with_model=43.78MB`, `real_reqs(genmai-90M live=13.15/37.67ms pause=20.20/96.37ms)`, load `1.91/1.94/3.97`)
- `mise run bundle`: exit 0 (load `2.46/2.06/3.97`)
- `mise run bundle:check`: exit 0 (`selectors=12/12 lifecycle=OK typing=50/50 scenarios=28/28 panel=3/3 path_ok_failures=0 real_model=OK pause_changes=3/10`, `konbu-ui smoke ok`, load `2.42/2.06/3.95`)
- `python3 -B tests/test_imk_client.py`: exit 0 (debug `70/70`, ASan `70/70`, release `70/70` + static guards, load `2.22/2.04/3.90`)

### Independent Focused Checks Run in Review

Because `impl-plans/progress/U2-one-return.md` listed changed-package `odin test` results without log paths and they are outside the 7 `verify.log` gate commands, the reviewer ran focused unit tests for `core/compose`, `engine`, and their untested importers on the synchronized tree using `scripts/odin_flags.py test` (`-o:none`, `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`; complete `mise run test` was NOT run):
- `python3 -B scripts/odin-build.py test core/compose ...`: **PASS** (`7/7`, 0 bad memory)
- `python3 -B scripts/odin-build.py test engine ...`: **PASS** (`79/79`, incl. `random_100k_keys` seed `0x5eedc0de20260004` and `test_u2_one_return_from_choose_and_edge_cases`, 0 bad memory)
- `python3 -B scripts/odin-build.py test correct ...`: **PASS** (`15/15`, 0 bad memory)
- `python3 -B scripts/odin-build.py test cmd/konbu-eval ...`: **PASS** (`12/12`, 0 bad memory)
- `python3 -B scripts/odin-build.py test cmd/konbu-cli ...`: **PASS** (`3/3`, 0 bad memory)

---

## Formal Coverage Assessment

- **Lean**: Unchanged across all 7 Lean-verified core packages (`core/text`, `core/dict`, `core/rank`, `core/segs`, `core/lattice`, `core/kana`, `core/verify`); no Lean sources or extracted `.lean` files were modified, so prior passing uncached evidence remains reusable.
- **Quint & Replay**:
  - `core/compose`: all `20/20` procedures mapped in [coverage/map.json](../../coverage/map.json) with `0` exemptions; extraction and replay codegen fresh; `choose_enter_commits` is substantive, non-vacuous, and part of `safe_state` / `safe`; all `19/19` witnesses (including the 3 new `choose_enter_*` witnesses) reached their expected violations; all `4/4` invariants checked Veil-first then depth-4 Apalache (`NoError`); native replay covered `20/20` actions and `144/144` (`100.00%`) instrumented branches with `0` leaks/bad frees; `compose.enter` fault probe and `3/3` mutants killed.
  - `core/request` and `core/fix`: unchanged; prior passing evidence remains reusable.
- **Assessment**: Formal coverage is strictly strengthened (new `choose_enter_commits` invariant, 3 new witnesses, 4 new deterministic trace tests) with zero coverage regression and zero unjustified exemptions.

### Deferred Stage 4 Integration Checks

- Complete offline test suite `mise run test` (including `tests/coverage_negative.py` and `mise run verify:sanitizers` across all packages).
- Uncached full coverage run `mise run coverage:full` across all Lean and Quint packages (including full mutant sweep across all 20 `compose` procedures and updated `product_lines` / `core_share_pct`).
- Full evaluation suite `mise run eval` (`eval:dict`, `eval:context`, `eval:check`, `eval:long`, `eval:second`) and `mise run soak`.
- Interactive owner verification of one-Return candidate commit and Control+Backspace undo in live macOS apps under a real `IMKServer` ([docs/manual-check.md](../../docs/manual-check.md)).

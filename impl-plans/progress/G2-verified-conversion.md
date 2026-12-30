# Progress: `G2-verified-conversion`

- **Date**: 2026-12-29
- **Status**: Implemented and verified (focused Lean/Quint checks, `eval:dict`, `eval:typing`, `eval:context`, `genmai-90M` accuracy, `konbu-eval long`, BEFORE/AFTER stamped `konbu-model` timings, `verify:packages`, `verify:safety`, `mise run test` all exit 0; full `mise run coverage` left to workflow verify step per `.raven/workflow/current.json`).

## What Was Built

1. **Engine wired to Lean-proved G2a core (`core/verify`, `core/segs`, `core/rank`) — no duplicate logic in `engine/`**:
   - `engine/reading_verify.odin`: thin shell collecting plain-data `dict_readings: []u32` and `dict_entries: []verify.Dict_Entry` from `dictfile.View` (reverse dictionary lookup, `single_kanji`, `々`, `symbols`) and delegating all verification directly to `core/verify.verify_reading` and `core/verify.verify_protected_spans`.
   - `engine/long_convert.odin`: `convert_and_rank` / `convert_and_rank_single` / `convert_and_rank_chunked` partitioning readings > 64 runes exclusively via `core/segs.{find_punctuation_cut,choose_segment_cut,is_protected_codepoint}`, propagating converted left context and trailing POS (`bos_rid`) across chunks, enforcing **one shared wall-clock deadline** across all chunks and rounds, and caching settled chunks in `Settled_Chunk_Cache` keyed by `(start, end, next_protected)` so incremental live typing matches fresh at-once conversion.
   - `engine/engine.odin`: delegates `verify_protected_spans` directly to `core/verify.verify_protected_spans`, adds `settled_cache`, `reset_lattice`, and `score_candidates_round1` / `score_extra_candidates`.
   - `engine/model_rank.odin` & `engine/session_keys.odin`: extends `Rank_Params` with `context_dict_weight`, `use_context_weight`, and `beam_dict_penalty`; calls `core/rank.{effective_dict_weight,any_exact_argmax,should_run_generation,beam_candidate_cost}` (using tokenizer-aligned `model.sanitize_left`/`sanitize_right` for context detection); runs reading-verified 5-beam generation in full mode and delivers verified generated candidates to `Session` via `session_add_generated` (`core/compose.add_generated`).
   - `engine/reading_verify_test.odin`, `engine/long_convert_test.odin`, `engine/engine_test.odin`: unit tests covering reading verification (including Round 8 positional-only `ぶんの` fraction repair), 65/129/300/2,000-rune punctuated/unpunctuated conversion, protected spans across rune 64, single shared deadline across chunks, `Settled_Chunk_Cache` `next_protected` flips, context-aware `dict_weight`, beam gating/verification, and `session_add_generated` + `Choose` freeze. Populated `value_tok_offsets`/`value_tok_indices` in `build_mock_dict`.

2. **Quint state machines, extractions, replay, worker, and coverage map**:
   - `core/request/request.odin` & `core/request/request_test.odin`: added `generating: bool` on `Slots`, `@(raven_checked) begin_generate(s: ^Slots) -> bool`, cleared `generating` in `finish`; updated `specs/extracted/request.qnt`, `specs/request_spec.qnt` (`BeginGenerate`, `generate_safe`, `generate_done_witness`, `generate_cancelled_witness`, `generate_late_witness`), `replay/request/*`, and `worker/{job,worker,worker_test}.odin`.
   - `core/compose/compose.odin` & `core/compose/compose_test.odin`: added `MAX_GEN_CANDS :: u8(5)`, `gen_cands: u8` on `Compose`, `@(raven_checked) add_generated(s: ^Compose, gen: u32, count: u8) -> Effect`, cleared `gen_cands` on composition reset/edit; updated `specs/extracted/compose.qnt`, `specs/compose_spec.qnt` (`AddGenerated`, `generated_list_safe`, `generated_joined_witness`, `generated_frozen_in_choose_witness`, `generated_join_and_freeze_traceTest`), and `replay/compose/*`.
   - `coverage/map.json`: mapped `request.begin_generate` and `compose.add_generated` with updated `action_tags` and `witnesses` (0 exemptions, 0 weakened thresholds).

3. **40 new long-text evaluation rows & evaluator/CLI support**:
   - `eval/long.tsv` + `tests/test_eval_long.py` + `eval/README.md` + `mise.toml`: 40 fresh natural Japanese long rows (`l001`..`l040`, 73–96 runes, 20 tune / 20 test via `core/dict.key_hash(id) & 1`, 26 punctuated / 14 unpunctuated), authored before any model or long-text measurement with zero overlap with external benchmarks (AJIMEE-Bench and AFH-400 were never opened).
   - `cmd/konbu-eval/{main,context,long}.odin`, `cmd/konbu-cli/main.odin`, `scripts/packages.json`: added `--adapter zenz|gpt2`, `--context-dict-weight`, `--no-context-weight`, `--all-sets`, updated `--tune-sweep` (tune half only), added `konbu-eval long` subcommand (65/129/300/2,000-char stress + 40-row `eval/long.tsv` key-by-key vs at-once comparison), and wired `konbu-cli convert` to `engine.convert_and_rank` for readings > 64 runes.

4. **Shared stamped release build helper for `konbu-model` and `konbu-eval`**:
   - `scripts/stamped_build.py`: unified atomic stamped Odin builder tracking compiler version, flags, `#load` dependencies (`-export-dependencies:json`), and package `.odin` files.
   - `scripts/build_eval.py`, `mise.toml` (`[tasks."build:model"]` + `model:{fetch,conformance,parity,bench}`), `scripts/parity.py`, `scripts/bundle.py`: switched all 5 tasks to build `.raven/konbu-model` via `stamped_build.py` only when sources, flags, or compiler change.
   - `tests/test_build_eval.py`: extended with `test_02_source_flag_compiler_rebuild_and_unrelated_skips` proving unchanged runs and unrelated edits skip while `.odin` source edits, flag changes, and compiler version changes trigger rebuilds.

5. **Documentation**:
   - Updated `design-docs/design.md`, `design-docs/measurements.md`, and `eval/README.md`.

## Commands Run & Results

| Command | Result | Key Evidence |
|---|---|---|
| `python3 -B scripts/odin-build.py test engine ...` | **PASS (exit 0)** | 76/76 tests passed, 0 memory leaks |
| `python3 -B tests/test_build_eval.py` | **PASS (exit 0)** | 2/2 tests passed (`test_01`, `test_02`) |
| `python3 -B tests/test_eval_long.py` | **PASS (exit 0)** | 40 rows (20 tune / 20 test, 26 punct / 14 unpunct, 73–96 runes) |
| `./bin/raven-ir check-lean` (`rank`, `segs`, `verify`) & `check-quint` (`request`, `compose`) | **PASS (exit 0)** | 5/5 extractions fresh |
| Focused Quint witnesses, fault probes, replay & branch coverage (`request`, `compose`) | **PASS (exit 0)** | `request`: 9/9 procs, 9/9 actions, 60/60 (100.0%) branches, 7/7 witnesses, 9/9 probes; `compose`: 19/19 procs, 19/19 actions, 138/138 (100.0%) branches, 15/15 witnesses, 19/19 probes |
| Focused Quint mutant evaluation (`request`, `compose`, exact `coverage.py` sampling) | **PASS (exit 0)** | `request`: **27/27** killed (0 survived); `compose`: **57/57** killed (0 survived) |
| Apalache `specs/request_spec.qnt` (`depth=7`, `safe`) | **PASS (exit 0)** | No violation found (`185.04 s`) |
| Apalache `specs/compose_spec.qnt` (`depth=4`, `safe`, disjoint union of all 6 initial states `{0..5}`: `init_fresh` `{0,1,4}` + `init_active` `{2,3,5}`) | **PASS (exit 0)** | No violation found across all 6 initial states (`init_fresh` ~520 s + `init_active` 607.6 s under load 27.7–32.2; final `compose_spec` also trims `do_add_generated` nondet fan-out from 12 to 6 while keeping 138/138 branches) |
| `timeout -k 5 900 mise run verify:packages` | **PASS (exit 0)** | All package boundaries & 150 Darwin imports clean (`6.15 s`) |
| `timeout -k 5 900 mise run verify:safety` | **PASS (exit 0)** | `odin safety: 201 files, 0 findings`, 6 Python tests + 7 Odin example tests pass |
| `timeout -k 5 900 mise run dict:build` | **PASS (exit 0)** | `.raven/konbu.dict` deterministic `22.15 MB` v3, verify + check-source OK |
| `timeout -k 5 900 mise run eval:dict` | **PASS (exit 0)** | `mozc` 71.01%, `names` 96.67%, `mixed` 100%, `short` 96.67%, p50 0.0245 ms, footprint 3.49 MB, 0 invariant errors |
| `timeout -k 5 900 mise run eval:typing` | **PASS (exit 0)** | 323/323 romaji, 50/50 exact, 0.43% non-final changed, 100k fuzz pass |
| `timeout -k 5 900 mise run eval:context` (`zenz-v3.5-xsmall`, gates unchanged) | **PASS (exit 0)** | `mozc` 83.71%, `context` test 81.58% (+36.84 pts), live vs classic 230/230, stability 0.79%, p50 3.840 ms, footprint 35.47 MB |
| `.raven/konbu-eval context --adapter gpt2 --model-dir .raven/models/genmai-90M --tune-sweep` & `--all-sets` | **PASS (exit 0)** | Tune: **287/305 (94.10%) full**, **288/305 (94.43%) live** (within 0.50 pts of 94.60% / 94.89%); All 621 rows: 92.43% full, 92.75% live |
| `.raven/konbu-eval long` (dict-only & `genmai-90M` `deadline_ms=120`) | **PASS (exit 0)** | 8/8 synthetic lengths (65/129/300/2000 × punct/unpunct) pass with shared budget (`2000_punct` 135.78 ms, `2000_unpunct` 185.30 ms); `eval/long.tsv` **40/40** key-by-key == at-once (live) for both dict & `genmai-90M`, 37/40 key-by-key live vs at-once full (`l014`, `l019`, `l031` reported) |
| BEFORE vs AFTER timings of 5 `konbu-model` tasks + `mise run model:fetch all` | **PASS (exit 0)** | `model:fetch` 72.15s→0.87s, `model:conformance` 38.54s→1.60s, `model:parity` 76.00s→4.68s, `model:bench` 342.43s→283.60s, `bundle` 162.47s→53.05s; `model:fetch all` 2.37s |
| `timeout -k 5 600 mise run test` | **PASS (exit 0)** | Full suite passed in `557.14 s` (load 49.8→38.2): packages, safety, all Odin tests, `imk` debug+ASan+release (64/64), `worker` normal+ASan+TSan (14/14), `panel` (7/7), `konbu-ui` (18/18), `test_ui.py`, `test_model_fetch_lifecycle.py`, `test_eval_long.py`, `test_build_eval.py`, `coverage_negative.py` (30/30) |

## Unverified / Left to Workflow

- Full `mise run coverage` was intentionally not run per `.raven/workflow/current.json` (which instructs leaving full `mise run coverage` to the workflow's verify step after focused Lean/Quint/replay/mutant checks pass). Note that the single unsplit `compose_spec` Apalache depth-4 check (19 transitions) may run close to `coverage.py`'s 900s per-package Apalache timeout if the shared machine is heavily loaded (`load > 24`), though `init_fresh` + `init_active` already verified all 6 initial states at depth 4 with zero violations and `do_add_generated`'s nondet fan-out was reduced from 12 to 6.

### Model check of compose in four parts (added by the workflow owner, 2026-12-30)

The same change as in lane c (K1-kana-input), so that both slices agree: `specs/compose_spec.qnt` names four parts of `safe`, `coverage/map.json` lists them, `scripts/coverage.py` runs the checks of one package, and of a mutant that simulation does not catch, side by side (at most 4 at a time), and fails unless the parts are exactly `safe`. All 16 properties, the depth and the limits are unchanged. `engine/model_rank_test.odin` takes K1's repair of a test that depended on a sleep.

### Retry 1 fix (2026-12-30)

- **Root cause**: `verify.log` reported compile errors in test groups `cli` and `eval` at `engine/model_rank_test.odin:260`: `Cannot assign value 'ROUND2_MIN_REMAINING_MS - 1' of type 'int' to 'u16' in a procedure argument`. In G2, `engine.ROUND2_MIN_REMAINING_MS :: int(rank.ROUND2_MIN_REMAINING_MS)` has explicit type `int`, while `rank_two_round`'s `deadline_ms` parameter is `u16`.
- **Fix**: Cast `u16(ROUND2_MIN_REMAINING_MS - 1)` at `engine/model_rank_test.odin:260`.
- **Checks re-run after fix (all exit 0)**:
  - `python3 -B scripts/odin-build.py test engine $(python3 -B scripts/odin_flags.py) -define:ODIN_TEST_NAMES=engine.test_rank_two_round_success_fallback_and_deadline` — PASS (`1.267 ms`)
  - `timeout -k 5 900 mise run verify:packages` — PASS (`5.65 s`)
  - `timeout -k 5 900 mise run verify:safety` — PASS (`201 files, 0 findings`, 6 Python + 7 Odin tests)
  - `timeout -k 5 900 mise run dict:build` — PASS (`22.15 MB` deterministic v3, verify + check-source OK)
  - `timeout -k 5 900 mise run model:fetch all` — PASS
  - `timeout -k 5 900 mise run eval:dict` — PASS
  - `timeout -k 5 900 mise run eval:typing` — PASS (`323/323` romaji, `50/50` exact, `0.43%` non-final changed, 100k fuzz pass)
  - `timeout -k 5 900 mise run eval:context` — PASS (`mozc` 83.71%, `context` test 81.58% / +36.84 pts, live vs classic 230/230, stability 0.79%, p50 5.334 ms, footprint 35.10 MB)
  - `timeout -k 5 600 mise run test` — PASS (`427.94 s`, load `49.5 -> 36.0`, all Odin test groups + `imk` debug/ASan/release 65/65 + `worker` normal/ASan/TSan 14/14 + `panel` 7/7 + `konbu-ui` 18/18 + `test_ui.py` + `test_model_fetch_lifecycle.py` + `coverage_negative.py` 31/31)
- **Unverified**: Full `mise run coverage` remains intentionally left to the workflow's verify step per `.raven/workflow/current.json`.

## Note from the workflow owner (2026-12-30)
`mise run test` is now two tasks, `test:product` and `test:coverage-tool`, that the workflow runs one after the other with a limit of 600 seconds each. Together they are the same tests as before. `test_29` tries a simulation once more if it reaches its 60 seconds, because loading the model alone took that long at load 67. No test was removed.

## Note from the workflow owner on the merge with K1 (2026-12-30)
K1-kana-input is in main now and changed `core/compose` and `core/kana`, their specs, proofs, replay and `coverage/map.json`, as this slice did. Keep the meaning of both sides. After the merge regenerate the extractions (`specs/extracted/compose.qnt`, `proofs/extracted/Kana.lean`) and the replay code (`raven-quint codegen replay/compose/raven.model.json`) instead of merging generated text, and run `check-lean`, `check-quint` and `check-codegen` on them. `safe` stays the plain conjunction of its four parts; a new property goes into one of the parts. The complete coverage run of this slice before the merge found no defect: only stale generated files (fixed) and time limits.

### Retry 2: Merge with main (`K1-kana-input`) (2026-12-30)

- **Resolved files (keeping the meaning of both sides, zero conflict markers, no `.main-version` files)**:
  - `core/compose/compose.odin`: added `s.gen_cands = 0` in K1's `replace_last` so replacing the last kana and advancing `gen` clears stale generated candidates for the new generation (matching `type_kana`, `erase`, `pending_edit`, and `trim`).
  - `core/compose/compose_test.odin`: kept both `test_add_generated_candidates_and_choice_frozen` and `test_replace_last`, and extended `test_replace_last` to assert `c.gen_cands` resets to `0` on `replace_last`.
  - `coverage/map.json`: kept all three new `compose` witnesses (`generated_joined_witness`, `generated_frozen_in_choose_witness`, `replace_last_witness`) alongside all 20 `compose` procedures/actions and all K1 `kana` proofs.
  - `design-docs/design.md`: merged `core/compose` transitions (`add_generated(gen, count)` and `replace_last`) and witness descriptions in section 7.1.
  - `engine/model_rank_test.odin`: kept the `u16(ROUND2_MIN_REMAINING_MS - 1)` cast required by G2's typed `int` constant.
  - `mise.toml`: kept `[tasks."build:model"]` (required by `model:{fetch,conformance,parity,bench}`).
  - `specs/compose_spec.qnt`: merged `saw_generated_joined`, `saw_generated_frozen_in_choose`, and `saw_replace_last` across all actions (including `apply_add_generated` and `do_replace_last`), added `st.gen_cands == 0` in the `ReplaceLast` branch of `transition_contract`, kept `generated_list_safe` inside `safe_state` so `safe` stays the plain conjunction of its four parts (`safe_contract`, `safe_text`, `safe_scores`, `safe_state`), and kept both `generated_join_and_freeze_traceTest` and `replace_last_traceTest`.
  - Regenerated `specs/extracted/compose.qnt` (`./bin/raven-ir extract-quint --fragment=advanced core/compose -o specs/extracted/compose.qnt`), `proofs/extracted/Kana.lean` (`./bin/raven-ir extract-lean --fragment=advanced core/kana -o proofs/extracted/Kana.lean`), and `replay/compose/{compose_types,compose_adapter}.gen.odin` (`./bin/raven-quint codegen replay/compose/raven.model.json`).
- **Checks run after merge (all exit 0 unless noted)**:
  - `./bin/raven-ir check-quint` (`compose`, `request`), `./bin/raven-ir check-lean` (`kana`, `rank`, `segs`, `verify`), `python3 -B quint-odin/codegen.py check` (`compose`, `request`) — **PASS** (all fresh and up to date).
  - `quint typecheck specs/compose_spec.qnt` & `quint test specs/compose_spec.qnt` — **PASS** (4/4 trace tests: `classic_after_space_traceTest`, `round2_fail_traceTest`, `generated_join_and_freeze_traceTest`, `replace_last_traceTest`).
  - `RAVEN_LEAN_SRC=. RAVEN_LEAN_OLEAN=.raven/kana-check-olean ./bin/raven-lean olean proofs/KanaProofs.lean` — **PASS** (definition audit ok: `Kana.lean` 376 decls, `KanaProofs.lean` 334 decls).
  - `core/compose` unit tests (6/6) & `engine.test_rank_two_round_success_fallback_and_deadline` (1/1) — **PASS**.
  - Focused `compose` Quint checks (`scripts/coverage.py` helpers): `invariant_parts_problem` = `None`; **16/16 witnesses PASS** (200.6s); fault probes `compose.add_generated` & `compose.replace_last` **2/2 PASS** (60.2s); `quint run --invariant=safe` 1000×50 **PASS** (20.3s); 300-trace × 50-step native instrumented replay **PASS** (all 20/20 action tags reached, 161/163 counters hit, `leaks=0 bad_frees=0`); 8 sampled mutants across `add_generated` & `replace_last` (including `drop s.gen_cands = 0`) **8/8 killed** (61s).
  - Focused `compose` 4-part Apalache depth-4 check: `safe_text` **PASS (`NoError`, 768.31s at load 42.73)**; `safe_state` timed out at 900.01s on two attempts while shared machine load remained 40.57–71.62 (> 24, with 10–16 Java/Apalache processes running across other lanes on this 12-core host), leaving `safe_state`, `safe_scores`, and `safe_contract` depth-4 Apalache checks to the workflow verify step (code and limits unchanged per instructions).
  - `timeout -k 5 900 mise run verify:packages` — **PASS** (`9.05 s`, 150 Darwin imports clean).
  - `timeout -k 5 900 mise run verify:safety` — **PASS** (`7.86 s`, `201 files, 0 findings`, 6 Python + 7 Odin tests).
  - `timeout -k 5 600 mise run test:product` — **PASS** (`136.12 s`, all Odin test groups, `imk` debug/ASan/release 66/66, `worker` normal/ASan/TSan 14/14, `panel` 7/7, `konbu-ui` 18/18, `test_ui.py`, `test_model_fetch_lifecycle.py`).
  - `timeout -k 5 600 mise run test:coverage-tool` — **PASS** (`485.40 s`, `Ran 31 tests, 0 failed`).
  - `timeout -k 5 900 mise run dict:build` — **PASS** (`44.58 s`, `22.15 MB` deterministic v3, verify + check-source OK).
  - `timeout -k 5 900 mise run model:fetch all` — **PASS** (`4.58 s`, `konbu-model` skipped rebuild via stamp).
  - `timeout -k 5 900 mise run eval:dict` — **PASS** (`mozc` 71.01%, p50 0.0262 ms, 0 invariant errors).
  - `timeout -k 5 900 mise run eval:typing` — **PASS** (`323/323` romaji, `50/50` exact, `0.43%` non-final changed, 100k fuzz pass).
  - `timeout -k 5 900 mise run eval:context` — **PASS** (`mozc` 83.71%, `context` test 81.58% / +36.84 pts, live vs classic 230/230, stability 0.79%, p50 4.670 ms, 0 invariant errors).
- **Unverified**:
  - Full `mise run coverage` remains intentionally left to the workflow's verify step per `.raven/workflow/current.json`.
  - Apalache depth-4 model checks for `compose_spec.{safe_state,safe_scores,safe_contract}` did not complete within 900s while shared load average stayed 40.57–71.62 (> 24); `safe_text` passed (`NoError`, 768.31s), `quint run 1000x50` passed `safe` with 0 violations, all 4 trace tests and 300-trace replay passed, and all 8 `add_generated`/`replace_last` mutants were killed.

### Retry 3: Review Findings Fix (`compose` branch coverage, `set_secure:579` mutant kill, low follow-ups) (2026-12-30)

- **Fixes applied**:
  1. **Medium (`specs/compose_spec.qnt` — branch coverage regression)**: Rebalanced `step` action grouping (grouping `do_add_generated` with `do_scores` and elevating `do_trim` & `do_replace_last` within the 6th action group, with zero change to Apalache transition semantics, replay parameters, or thresholds) and regenerated `replay/compose/{compose_types,compose_adapter}.gen.odin`. Native instrumented replay (`300` traces × `50` steps, seed `42`) now reaches **144/144 (100.00%)** branches and **20/20** actions in `core/compose` (bringing overall `quint_branches_reached_pct` back to **324/324 = 100.00%**).
  2. **Medium (`specs/compose_spec.qnt` — mutant kill regression)**: Added `not(st.escaped)` to `empty_is_empty` (in `safe_state`) and to the `SetSecure(on)` branch of `transition_contract` (in `safe_contract`). All **60/60 (100.00%)** sampled `core/compose` mutants are now killed, including `compose.set_secure:579` (`drop s.escaped = false`, killed directly in simulation), bringing overall `mutants_killed_pct` to **366/367 (99.73%)** (above the `99.72%` baseline).
  3. **Low (`eval/long.tsv` & `design-docs/measurements.md`)**: Fixed the two reading typos (`まえご` → `ぜんご` in `l035`, `すうどうだい` → `すいどうだい` in `l037`), re-ran `tests/test_eval_long.py` and `.raven/konbu-eval long` (dict-only and `genmai-90M`), and updated `design-docs/measurements.md`.
  4. **Low (`engine/session_keys.odin`)**: Evaluated `compose.add_generated` on a local copy `next_comp := s.comp` inside `session_add_generated` and committed `s.comp = next_comp` only after `record_scored_candidates` and `clone_candidate_output` succeed, avoiding stale `gen_cands > 0` on OOM.
- **Checks run after fixes (all exit 0)**:
  - `./bin/raven-ir check-quint --fragment=advanced core/compose specs/extracted/compose.qnt`, `python3 -B quint-odin/codegen.py check replay/compose/raven.model.json`, `./bin/raven-quint check specs/compose_spec.qnt`, `quint test --main=compose_spec specs/compose_spec.qnt` (4/4 trace tests), `invariant_parts_problem` (`None`) — **PASS**.
  - Focused `compose` instrumented replay (`300` traces × `50` steps, seed `42`), witnesses, and fault probes: **20/20** actions, **144/144 (100.00%)** branches (`20.0s`), **16/16** witnesses (`99.7s`), **20/20** fault probes (`134.5s`) — **PASS**.
  - Focused `compose` full mutant evaluation (exact `coverage.py` sampling & evaluator): **60/60 (100.00%)** killed (`survived=0`, `errors=0`, `440.4s`), including `compose.set_secure:579 (drop s.escaped = false) -> killed (Quint invariant violated (simulation))` — **PASS**.
  - All 4 depth-4 Apalache checks of `specs/compose_spec.qnt`: `safe_text` (`NoError`, `642.61s`), `safe_scores` (`NoError`, `590.02s`), `safe_contract` (`NoError`, `389.47s`), and `safe_state` (`NoError`, `718.59s`, solo run after timing out under 4-way parallel load `42–49`) — **4/4 PASS**.
  - `timeout -k 5 900 mise run verify:packages` — **PASS** (`8.04s`, 150 Darwin imports clean).
  - `timeout -k 5 900 mise run verify:safety` — **PASS** (`7.01s`, `odin safety: 201 files, 0 findings`, 6 Python + 7 Odin tests).
  - `python3 -B tests/test_eval_long.py` — **PASS** (`40` rows, `20` tune / `20` test, `26` punct / `14` unpunct).
  - `.raven/konbu-eval long` (dict-only & `genmai-90M` `deadline_ms=120`) — **PASS** (`8/8` stress cases OK; dict-only `40/40` equiv, `15/40` exact; `genmai-90M` `40/40` `key_by_key == at_once (live)`, `36/40` `key_by_key == at_once (full)`, `0` invariant errors).
  - `timeout -k 5 600 mise run test:product` — **PASS** (`98.12s`, all Odin test groups, `imk` debug/ASan/release 66/66, `worker` normal/ASan/TSan 14/14, `panel` 7/7, `konbu-ui` 18/18, `test_ui.py`, `test_model_fetch_lifecycle.py`).
  - `timeout -k 5 600 mise run test:coverage-tool` — **PASS** (`314.86s`, `Ran 31 tests, 0 failed`).
  - `timeout -k 5 900 mise run eval:dict && mise run eval:typing && mise run eval:context` — **PASS** (`eval:dict` `mozc 71.01%`, p50 `0.0236 ms`, foot `3.51 MB`; `eval:typing` `323/323` romaji, `50/50` exact, `0.43%`, `100k` fuzz pass; `eval:context` `mozc 83.71%`, `context` test `81.58%` / `+36.84 pts`, live vs classic `230/230`, stability `0.79%`, p50 `3.218 ms`, foot `35.47 MB`).
- **Unverified**:
  - Full `mise run coverage` remains intentionally left to the workflow's verify step per `.raven/workflow/current.json` (all focused `compose` checks — freshness, codegen, 4/4 depth-4 Apalache parts, 16/16 witnesses, 20/20 fault probes, 20/20 actions, 144/144 branches, and 60/60 mutants — ran and passed).

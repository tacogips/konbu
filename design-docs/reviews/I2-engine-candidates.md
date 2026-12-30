# Independent Implementation Review: I2-engine-candidates

Date: 2026-12-28  
Slice: `I2-engine-candidates` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/I2-engine-candidates.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R10), [typing.md](astra-6.3/typing.md) (T1, T5), [measurements.md](../measurements.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **With an allocator that checks sizes, all rows of `eval/typing.tsv`, `segment_candidates` and the transliterations free every block with the size it was allocated with and leave nothing behind. This test is part of `mise run test`. A failed allocation at each step leaks nothing**: **Met.**
   - **Single-owner candidate surfaces (`T1`)**: [engine/engine.odin:40-59](../../engine/engine.odin#L40-L59), [engine/engine.odin:241-250](../../engine/engine.odin#L241-L250), [engine/engine.odin:672-858](../../engine/engine.odin#L672-L858), and [engine/session.odin:189-240](../../engine/session.odin#L189-L240) make `Candidate_Output.surface` the sole owner of the converted surface across `build_candidate_from_path`, `make_reading_fallback`, and `clone_candidate_output`, with every `Segment_Output.surface` borrowing a sub-slice of `Candidate_Output.surface`. `segment_surface_span` derives segment byte ranges from `path` and `surf_offsets` (guaranteed contiguous and non-truncated by `lattice.next_best` `fit` check and `Segs.split_partition`) with defensive bounds and overflow checks. Checked across the entire repository that no caller outside `engine/` deletes `Segment_Output.surface` independently; `Session_Segment` retains independent ownership where lifetimes differ.
   - **Exact-size transliterations**: [engine/translit.odin:81-360](../../engine/translit.odin#L81-L360) rewrites all seven allocating helpers (`to_fullwidth_katakana`, `to_hiragana`, `to_fullwidth_ascii`, `to_halfwidth_ascii`, `to_halfwidth_katakana`, `digits_to_kanji_positional`, `digits_to_kanji_numeral`) to compute exact UTF-8 byte lengths with integer-overflow guards (or build in a checked `[128]u8` stack buffer and clone once for up to 16-digit numerals, max 93 bytes).
   - **OOM safety**: Added checked `make([dynamic]...)` and OOM propagation in `segment_candidates`, `compile_kana_rules`, `run_conversion`, and `apply_pending_model_to_display`.
   - **Regression tests in `mise run test`**: [engine/ownership_test.odin](../../engine/ownership_test.odin) adds `test_size_allocator_typing_tsv_seg_cands_and_translit` (all 50 rows / 1,888+ keys of `eval/typing.tsv`, classic/Choose/Resize/Undo/`clone_candidate_output`, `segment_candidates` including symbols/single kanji/digits/ASCII/unloaded fallback, and all 7 transliterations under `Test_Size_Allocator`), `test_segment_surface_span_offsets_and_bounds` (multi-byte UTF-8, 4-byte non-BMP, empty node, and 7 invalid-input bounds cases), and `test_failed_allocation_at_every_step_leaks_nothing` (`Test_Fail_Allocator` over `Test_Size_Allocator` failing every allocation `0..N` across `init`, `convert`, fallback `convert`, `convert_with_prefix`, `clone_candidate_output`, `segment_candidates`, all 7 transliterations, `session_init` + `session_key` typing/Space/Enter, and `rank_two_round`). All 4 tests ran and passed in `mise run test` (`.raven/workflow/verify.log`, `cli` group) and in our independent `engine` test run (`42/42` passed, `0 B` leaked).
   - **Independent real-dictionary probe**: Re-ran `.raven/i2_bench/probe-before allocs` vs `.raven/i2_bench/probe-after allocs` against `.raven/konbu.dict` (75.51 MB): `eval/typing.tsv` wrong-size frees `33,142 -> 0`, outstanding `0`; `segment_candidates("にほんご")` wrong-size frees `7 -> 0`, outstanding `0`; all 7 transliterations wrong-size frees `4 -> 0`, outstanding `0`.

2. **Both conversion rounds use one private collection procedure, and their different rules for a failure stay as they are and are tested**: **Met.**
   - [engine/engine.odin:900-1033](../../engine/engine.odin#L900-L1033) extracts `@(private = "package") collect_candidates`, which is the sole production `lattice.next_best` loop in `engine/`. It avoids temporary heap allocation via a stack buffer when `max_cands <= lattice.MAX_SEEN` and falls back to a checked dynamic buffer otherwise, freeing all partial candidates cleanly on early exit or OOM.
   - Round 1 ([engine/engine.odin:1152-1182](../../engine/engine.odin#L1152-L1182)) passes `DEFAULT_MAX_POPS` (`2000`), `limit <= 16`, and `discard_on_path_fail = true`, discarding already-collected candidates and returning `make_reading_fallback` (`reading_fallback = true`) when `path_ok` fails or zero candidates are produced.
   - Round 2 ([engine/engine.odin:1188-1226](../../engine/engine.odin#L1188-L1226)) passes `extra_max_cands` (default `8`), `min(max_pops, lattice.MAX_POPS)` (default `SECOND_ROUND_MAX_POPS = 5000`), active/cached constraints, and `discard_on_path_fail = false`, stopping cleanly without a reading fallback so round-1 results (and any already-validated extra candidates) stay intact.
   - [engine/ownership_test.odin:836-1010](../../engine/ownership_test.odin#L836-L1010) (`test_collection_rounds_distinct_path_ok_failure_policies`) tests round-1 discard + reading fallback (`path_ok_failures == 1`), round-2 `nil` return + `rank_two_round` preservation of the round-1 winner, round-2 partial valid extra candidates preserved on subsequent `path_ok` failure, and `max_cands > lattice.MAX_SEEN`, all under `Test_Size_Allocator`.

3. **Results of `eval:dict` and `eval:typing` are identical to those before the change. Time per key is not higher in alternating runs, and allocations per key before and after are in `design-docs/measurements.md`**: **Met.**
   - Diffed `.raven/i2_bench/typing-before.json` against `.raven/eval/typing.json`: byte-for-byte identical (`323/323` romaji rules, `50/50` exact, `287/7,026 = 4.08%` non-final changed, 100k fuzz passed).
   - Diffed `.raven/i2_bench/dict-before.json` against `.raven/eval/report.json`: identical `sets` and `gates` (`mozc` 218/307 = 71.01%, `names` 29/30, `mixed` 24/24, `short` 29/30; 0 reading/protected/`path_ok`/`feasible`/incremental errors).
   - Verified alternating `dict-b-*.json` / `dict-a-*.json` JSONs match [design-docs/measurements.md:265-285](../measurements.md#L265-L285) (`0.0169 -> 0.0161 ms` mean p50, `-4.7%`; `0.2896 -> 0.2299 ms` mean p99, `-20.6%`), and re-ran `.raven/i2_bench/probe-before timing` vs `.raven/i2_bench/probe-after timing` (`p50 0.00921 -> 0.00883 ms`, `p99 0.13492 -> 0.11758 ms`).
   - [design-docs/measurements.md:265-285](../measurements.md#L265-L285) records before/after allocations per char key (`90.463 -> 57.681`, `-36.2%`), wrong-size frees, parity, and 3x alternating timing runs with load averages.

4. **No theorem, invariant, witness, fault probe, test, threshold or gate is removed or weakened, and the coverage figures do not fall**: **Met.**
   - `core/`, `proofs/`, `specs/`, `replay/`, `coverage/map.json`, and `coverage/thresholds.json` were not modified.
   - The retry fix in [worker/worker_test.odin:1280-1325](../../worker/worker_test.odin#L1280-L1325) replaces a load-sensitive `25 ms` `open_sleep` in subtest (b) of `test_stop_while_running_waiting_opening_and_idle` with deterministic `open_gate = true` synchronization (`wait_for_have` woken by `stop(w)` broadcasting `state_cond` before calling `ctrl_release_open`, joined via `thread.destroy` before assertions and `destroy(w)`). Reviewed the synchronization protocol against `worker/worker.odin` and confirmed it is deadlock-free, race-free, and preserves the exact test assertion (`open_calls == 1`, `close_calls == 1`, `score_calls == 0`).

---

## Independent Verification Commands Run

- `.raven/i2_bench/probe-before allocs && .raven/i2_bench/probe-after allocs && .raven/i2_bench/probe-before timing && .raven/i2_bench/probe-after timing`: PASS (exit 0; confirmed `33,142 -> 0`, `7 -> 0`, `4 -> 0` wrong-size frees, `90.463 -> 57.681` allocs+resizes/char key, `0` outstanding, typing p50 `0.00921 -> 0.00883 ms`, p99 `0.13492 -> 0.11758 ms`).
- `diff -u .raven/i2_bench/dict-before.json .raven/eval/report.json` and `diff -u .raven/i2_bench/typing-before.json .raven/eval/typing.json`: PASS (identical `sets`/`gates` in `eval:dict`; byte-for-byte identical `eval:typing`; verified all 6 alternating `dict-{b,a}-{1,2,3}.json` files).
- `python3 -B scripts/odin-build.py test engine $(python3 -B scripts/odin_flags.py test) -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`: PASS (exit 0; `42/42` tests passed, `0 B` leaked, including all 4 new tests in `engine/ownership_test.odin`).
- `python3 -B scripts/odin-build.py test worker $(python3 -B scripts/odin_flags.py test) -debug -sanitize:address -define:ODIN_TEST_INLINE=true`: PASS (exit 0; `8/8` tests passed in `51.44 ms`).
- `python3 -B scripts/verify_packages.py && python3 -B .agents/odin-safety/check.py && python3 -B scripts/run_tests.py --check-only`: PASS (exit 0; `100` production files checked, `137` files / `0` safety findings, `28` test packages across `11` groups).
- Audit of non-engine callers, single `lattice.next_best` site, conflict markers, `.main-version` files, and timestamps: PASS (0 conflict markers, 0 `.main-version` files; all slice edits `<= 19:28:01` predate `.raven/coverage/report.json` at `19:35:07` and `.raven/workflow/verify.log` at `19:35:50`).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `elapsed_seconds = 215.99`, `failures = []`):

- **Overall (9 `core/*` packages, 74 procedures)**:
  - `core_entries_pct`: `100.00%` (`74/74`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`74/74`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`91/91`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`74/74`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.07%` (`213/215` counted, `0` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.00%` (threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`74/74`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`32/32`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `99.26%` (`270/272`, threshold `>= 95.0%`)
  - `core_lines`: `2,499/35,850` (`6.97%`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 12`, `checked_declarations = 4,062`, `problems = []`
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), `6/6` extractions fresh, `50/50` functional theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`0` equivalent; 1 pre-existing survivor in `dict.find_value`), `CheckAll.lean` axiom/`sorry`/attribute audit passed (`12` modules / `4,062` declarations).
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `36/36` procedures mapped (`0` exemptions), `3/3` extractions fresh and replayed, `7/7` Apalache model checks passed (`compose_spec` depth `4`, `fix_check_spec` / `fix_reject_spec` / `fix_apply_spec(init_low/init_high/init_single)` depth `4`, `request_spec` depth `7`), `19/19` witnesses reached, `36/36` fault probes passed, `32/32` model actions reached (`100.0%`), `270/272` branches reached (`99.26%`: `compose` `100/102`, `fix` `120/120`, `request` `50/50`), `107/108` mutants killed (`0` equivalent; 1 pre-existing survivor in `fix.revert`).
- **Assessment**: Coverage is unchanged from the pre-slice baseline and remains sound. No core procedures were added or unmapped, zero exemptions exist, `engine` relies on the existing proven `Segs.split_partition` and `Lattice.next_best_sound`/`Lattice.path_ok_sound` contracts without weakening any theorem, invariant, witness, probe, depth, threshold, or test.

---

## Findings

None.

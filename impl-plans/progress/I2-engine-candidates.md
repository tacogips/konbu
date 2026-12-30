# Progress: I2-engine-candidates

## Summary

Adopted T1 and T5 from `design-docs/reviews/astra-6.3/typing.md`:

- **T1 (Single owner for candidate surfaces & exact-size transliterations)**: Made `Candidate_Output.surface` the sole owner of the complete converted surface across `build_candidate_from_path`, `make_reading_fallback`, and `clone_candidate_output`. Derived every `Segment_Output.surface` as a borrowed slice into `Candidate_Output.surface` via the verified node partition of `segs.split_path` and node byte lengths in `surf_offsets` (`segment_surface_span`), removing per-segment `strings.Builder` allocations and individual segment surface frees. Rewrote all seven allocating helpers in `engine/translit.odin` to compute exact UTF-8 byte lengths (or use a fixed stack buffer for `digits_to_kanji_numeral`) and allocate exact-sized strings with checked allocation/overflow handling. Added checked `make([dynamic]...)` and OOM propagation in `segment_candidates`, `compile_kana_rules`, `run_conversion`, and `apply_pending_model_to_display`.
- **T5 (Shared backward A* candidate collection procedure)**: Extracted one private `collect_candidates` procedure in `engine/engine.odin` shared by both round 1 (`convert`) and round 2 (`convert_with_prefix`), taking active constraints, prefix filter, candidate limit, pop budget (`2,000` / `5,000`), and `discard_on_path_fail` explicitly. Preserved both distinct failure policies (round 1 discards already-collected candidates and falls back to the reading on `path_ok` failure; round 2 stops cleanly without a reading fallback and preserves the round-1 result), using a stack array when `max_cands <= lattice.MAX_SEEN` to avoid temporary dynamic-array heap allocations on every conversion.
- **Verification & measurements**: Eliminated all `33,142` wrong-size frees in live typing (`eval/typing.tsv`), all `7` in `segment_candidates("にほんご")`, and all `4` in transliterations (`0` wrong-size frees, `0` outstanding pointers across all workloads), reduced live-typing allocations per character key from `90.463` to `57.681` (`−36.2%`), kept `eval:dict` and `eval:typing` outputs identical, and improved alternating per-key latency (`−5.6%` typing p50, `−4.7%` dict p50).

## What Was Built

1. **Candidate ownership & shared collection loop (`engine/engine.odin`, `engine/session.odin`, `engine/session_keys.odin`)**
   - Documented `Candidate_Output.surface` as the sole surface owner and `Segment_Output.surface` as a borrowed slice into it; removed per-segment `delete(seg.surface, allocator)` from `free_candidate_output`.
   - Added package-private `segment_surface_span` to slice segment surfaces directly out of `Candidate_Output.surface` from `path` and `surf_offsets` with defensive bounds/overflow checks.
   - Updated `build_candidate_from_path`, `make_reading_fallback`, and `clone_candidate_output` to follow the single-owner slice convention while keeping `Session_Segment` (`display_segs`, `prev_segs`) independently owned where lifetimes differ.
   - Added package-private `Collect_Result` and `collect_candidates` shared by `convert` (round 1, `DEFAULT_MAX_POPS = 2000`, `MAX_CANDIDATES = 16`, `discard_on_path_fail = true`) and `convert_with_prefix` (round 2, `SECOND_ROUND_MAX_POPS = 5000`, default `extra_max_cands = 8`, `discard_on_path_fail = false`).
   - Checked `make([dynamic]...)` errors in `segment_candidates`, `compile_kana_rules`, `run_conversion`, and `apply_pending_model_to_display`, and propagated `.Out_Of_Memory` from the internal `convert` call in `segment_candidates`.

2. **Exact-size transliterations (`engine/translit.odin`)**
   - Rewrote `to_fullwidth_katakana`, `to_hiragana`, `to_fullwidth_ascii`, `to_halfwidth_ascii` via `map_runes_exact` (two-pass exact UTF-8 byte count + single exact `make([]u8, total_bytes, allocator)` with overflow checks).
   - Rewrote `to_halfwidth_katakana` and `digits_to_kanji_positional` with two-pass exact byte counting and single exact-size allocations.
   - Rewrote `digits_to_kanji_numeral` to build into a `[128]u8` stack buffer with bounds checks and clone the exact result once.

3. **Size-allocator, failure-injection, byte-offset, and round-failure tests (`engine/ownership_test.odin`, `engine/engine_test.odin`)**
   - Made `Mock_Extra` package-private in `engine/engine_test.odin` so sibling tests in `engine` can construct mock dictionaries with symbols and single kanji.
   - Added `engine/ownership_test.odin` (automatically discovered and executed by `mise run test` via `scripts/run_tests.py`):
     - `test_size_allocator_typing_tsv_seg_cands_and_translit`: runs all 50 rows of `eval/typing.tsv` (1,888+ keys, live & classic/choose/resize/undo/clone), `segment_candidates` (hiragana, symbols, single kanji, digits, ASCII, unloaded fallback), and all 7 transliteration functions under `Test_Size_Allocator`, verifying `0` wrong-size frees, `0` outstanding pointers, and that every `seg.surface` slices inside its owning `Candidate_Output.surface`.
     - `test_segment_surface_span_offsets_and_bounds`: tests single-node, multi-node, multi-byte UTF-8 (ASCII, CJK, 4-byte non-BMP), empty node surfaces, and all out-of-bounds/inverted/overflow error conditions.
     - `test_failed_allocation_at_every_step_leaks_nothing`: composes `Test_Fail_Allocator` over `Test_Size_Allocator` and fails allocation `0, 1, ..., N` until completion across `engine.init`, `convert`, `convert` fallback, `convert_with_prefix`, `clone_candidate_output`, `segment_candidates`, all 7 transliterations, `session_init` + `session_key` (typing + Space + Enter), and `rank_two_round`, asserting `0` wrong-size frees and `0` outstanding pointers at every step.
     - `test_collection_rounds_distinct_path_ok_failure_policies`: tests round-1 `convert` discarding already-collected candidates and returning the reading fallback with `path_ok_failures == 1`, round-2 `convert_with_prefix` and `rank_two_round` preserving the round-1 winner without a reading fallback on `path_ok` failure, round-2 stopping cleanly after partial valid extra candidates, and the `max_cands > lattice.MAX_SEEN` dynamic-buffer path, all under `Test_Size_Allocator`.

4. **Measurements (`design-docs/measurements.md`)**
   - Recorded before/after allocation counts per key, wrong-size frees, `eval:dict` / `eval:typing` parity, and 3× alternating A/B timing runs with load averages in `design-docs/measurements.md`.

5. **Retry fix for `verify.log` failure (`worker/worker_test.odin`)**
   - Root cause: `verify-a` failed in `worker.test_stop_while_running_waiting_opening_and_idle` (`worker/worker_test.odin:1302`, `expected ctrl.score_calls to be 0, got 1`, load 36.39) because subtest (b) used a 25 ms `open_sleep` to keep `mock_open` in progress while the main thread called `publish` and `stop(w)`. Under heavy CPU load, main-thread preemption exceeded 25 ms, allowing `mock_open` to finish and the worker thread to take and execute `.Score` before `stop(w)` ran.
   - Fix: Replaced `open_sleep = 25 * time.Millisecond` in subtest (b) with deterministic `open_gate = true` synchronization: after `ctrl_wait_open_entered` and `publish`, a helper thread waits in `wait_for_have(w, 1, 5s)` (woken via `state_cond` when `stop(w)` sets `slots.stopping = true` and drops the waiting job) before calling `ctrl_release_open`, and is joined via `thread.destroy` before assertions and `destroy(w)`. Passes `.agents/odin-safety/check.py` and 10/10 repeated runs under both ASan and TSan.

## Commands Run and Results

| Command | Result | Log / Key Metrics |
|---|---|---|
| `timeout -k 5 600 mise run test` | PASS (exit 0) | `.raven/workflow/i2-retry-test.log` — `221.03 s` (load `24.95 → 32.04`); all test groups passed including all 4 new `engine` ownership/failure/T5 tests (`engine`: 42 tests, `cli` group: 98 tests, `coverage_negative.py`: 26/26, `imk`, `worker` plain/ASan/TSan, `panel`, `konbu-ui`) |
| `timeout -k 5 900 mise run verify:safety` | PASS (exit 0) | `.raven/workflow/i2-retry-safety.log` — `3.90 s` (`137` files, `0` findings, `6/6` checker tests, `7/7` safety example tests) |
| `timeout -k 5 900 mise run verify:packages` | PASS (exit 0) | `.raven/workflow/i2-retry-packages.log` — `4.96 s` (`100` production files, all package boundaries intact) |
| `timeout -k 5 900 mise run dict:build` | PASS (exit 0) | `.raven/workflow/i2-retry-dict-build.log` — `16.13 s` (`75,513,856` bytes deterministic, verify + check-source ok) |
| `timeout -k 5 900 mise run eval:dict` | PASS (exit 0) | `.raven/workflow/i2-retry-eval-dict.log` — `19.01 s`; `mozc` 218/307 (71.01%), `names` 29/30 (96.67%), `mixed` 24/24 (100%), `short` 29/30 (96.67%), `0` reading/protected/`path_ok`/`feasible`/incremental errors; identical to pre-change `.raven/i2_bench/dict-before.json` |
| `timeout -k 5 900 mise run eval:typing` | PASS (exit 0) | `.raven/workflow/i2-retry-eval-typing.log` — `16.60 s`; `323/323` romaji rules, `50/50` exact on `eval/typing.tsv`, `287/7,026` (4.08%) non-final changed, `fuzz_100k` passed; byte-for-byte identical to pre-change `.raven/i2_bench/typing-before.json` |
| `raven builds run` worker stress test (10× ASan + 10× TSan) | PASS (exit 0) | `worker.test_stop_while_running_waiting_opening_and_idle`: `10/10` ASan + `10/10` TSan passed under load > 30 |
| Alternating before/after probe & `konbu-eval dict` (3× A/B, release `-o:speed`) | PASS (exit 0) | Live typing: `90.463 → 57.681` allocs+resizes/char key (`−36.2%`), `33,142 → 0` wrong-size frees, `0` outstanding, mean p50 `0.01044 → 0.00986 ms` (`−5.6%`); `eval:dict` mean p50 `0.0169 → 0.0161 ms` (`−4.7%`), mean p99 `0.2896 → 0.2299 ms` (`−20.6%`) |

## Unverified

- Full `mise run coverage` was not run directly (per `.raven/workflow/current.json`, the workflow runs it right after this step; no files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified).
- Real macOS IMK bundle installation, physical keyboard typing, and live model ranking evaluation (`eval:context` / `eval:check`) were not re-run in this slice (outside `I2-engine-candidates` checks; `engine` two-round model ranking unit tests ran inside `mise run test`).

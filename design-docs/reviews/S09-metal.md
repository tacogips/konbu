# Independent Implementation Review: S09-metal

Date: 2026-12-27  
Slice: `S09-metal` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S09-metal.md))  
Reviewed against: [requirements.md](../requirements.md) (R6, R7), [design.md](../design.md) (Sections 3, 4.3, 8.2–8.8, 15, 16), [S07-default-model.md](S07-default-model.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`, `.raven/parity/report.json`, `.raven/bench/zenz-v3.5-xsmall.json`.

**Decision: Approved** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **Metal path (few CBs, fixed shapes, half floats, zero-copy f16 mmap, state reuse, conformance & parity with recorded tolerance)**: Met.
   - `model/zenz/metal/shaders.metal` implements the full `zenz-hc4` architecture (`embed_to_streams`, `stream_router_read`, `apply_engram`, `rms_norm_weighted`, tiled `simdgroup_float8x8` `linear_simdgroup_m8_f16` / `linear_simdgroup_f16`, unified prompt + flat tree-attention `rope_and_store_kv` and `attention_gqa`, `stream_router_write`, `swiglu_in_place`, `moe_router_argmax`, `moe_gate_up_swiglu`, `moe_down`, `final_mean_and_norm`, `logits_summary_and_gather`) reading `half` weights directly.
   - `model/zenz/weights_f16.odin` maps only `engram_f16`, `matrices_f16`, and `tokenizer` with 16 KB page-aligned region lengths, and `model/zenz/metal/metal_darwin.odin` wraps them with `MTLDevice.newBufferWithBytesNoCopy` (`weights_zero_copy = true`, 0 bytes copied), releasing all Metal buffers before `munmap` in `destroy_engine`.
   - `model/zenz/metal/encode_darwin.odin` scores an entire 16-candidate request (prompt prefill + full candidate trie via flat tree attention + head + log-sum-exp/argmax/gather) in **1 command buffer** (`commandBufferWithUnretainedReferences`), reuses cached prompt KV state and final logits across prefix extensions, exact hits, and shrinks, and invalidates `cached_prompt_len = 0` on command-buffer failure (`encode_darwin.odin:481,726`).
   - Conformance passes on tiny synthetic weights (`mise run test`, independently re-run with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`: 3/3 tests, 0 leaks) and real `zenz-v3.5-xsmall` weights (`mise run model:conformance`: `zero_copy=true, open_cbs=0, cbs=1`, `Metal vs Accelerate 16-cand max |log_prob diff| = 6.866e-05 <= 1e-3`, with NaN, tolerance, and `cbs == 1` enforced in `cmd/konbu-model/main.odin:673-686`).
   - Full-precision 200-prompt parity passes (`mise run model:parity`): 0 token/argmax/non-finite mismatches; `ref vs metal_fresh = 6.580e-05` and `ref vs metal_reuse = 6.580e-05 <= 1.320e-04`; `metal_fresh vs metal_reuse = 0.0 <= 1.000e-05`; tolerances in `tests/model/tolerances.json` follow the 2× first-run rule under the `0.05` cap, with all S07 tolerances unchanged. `otool -L` confirms 7 macOS system libraries only.
2. **`mise run model:bench` whole-request measurements**: Met.
   - `cmd/konbu-model/bench.odin` and `cmd/konbu-model/telemetry_darwin.odin` measure whole 16-candidate requests across `metal`, `metal+keep_awake`, `accelerate`, and `plain`: cold, warm, 2 s idle, 10 s idle, 60/120/200 ms spacings (with real 2 s idle pauses before every burst in the 120 ms decision run), CPU energy (`ri_energy_nj`), `task_gpu_utilisation`, Metal CB GPU time (`GPUEndTime - GPUStartTime`), footprint, and RSS, printing the unprivileged GPU energy caveat and writing `.raven/bench/zenz-v3.5-xsmall.json`.
3. **`design-docs/measurements.md`, Design 8.6 decision & CPU fallback linked**: Met.
   - `design-docs/measurements.md` records the numbers, machine (verified via `sw_vers`/`sysctl`: Apple M6, 32 GB, macOS 27.0 / 26A425), load averages, date (`2026-12-27`), zero-copy check, CB counts, and Design 8.6 decision: **Metal wins** (`7.75 ms` vs `22.38 ms` 120 ms p95; verifier rerun `8.20 ms` vs `33.56 ms`); **keep-awake not shipped** (`7.96 ms` vs `7.75 ms`; verifier rerun `17.36 ms` vs `8.20 ms`).
   - Decision constants are set in `model/zenz/matmul_darwin.odin` (`DEFAULT_ADAPTER_BACKEND :: "metal"`, `KEEP_AWAKE_DEFAULT :: false`) and `model/zenz/metal/metal_darwin.odin` (`SELECTED_DEFAULT_BACKEND :: "metal"`, `KEEP_AWAKE_SHIPPED :: false`). CPU path (`model/zenz`) stays linked and `mise run verify:packages` enforces `model/zenz/metal` requires `model/zenz` while `model/zenz` forbids `model/zenz/metal`.
4. **Prebuilt pipelines/buffers/weights, 0 GPU work on open and after burst**: Met.
   - All 15 compute pipelines, static RoPE tables, KV caches, and scratch buffers are allocated at `open()` with `0` CBs submitted.
   - `model/zenz/metal/metal_test.odin:test_metal_no_gpu_on_open_and_quiet_after_burst` counts command buffers and confirms 0 CBs on open/idle (even with keep-awake enabled) and 0 CBs after the 300 ms burst tail ends.
5. **Fallback to CPU on missing device or failed pipeline**: Met.
   - `open_with_options` validates weights first so file errors are not masked, then falls back to `zenz.open_with_backend(dir, .Accelerate, allocator)` on missing Metal device, unsupported config, failed command queue, failed library compilation, or nil pipeline state.
   - `model/zenz/metal/metal_test.odin:test_metal_fallback_on_missing_device_and_pipeline_failure` verifies both fallback paths against direct Accelerate (`< 1e-5` log-prob agreement).
6. **Four S07 low findings fixed with tests**: Met.
   - **NaN/Inf logits in `scripts/parity.py`**: `scripts/parity.py:161-166` rejects non-finite reference or test logits (`non_finite` counter and `local_max = math.inf`). Tested by 5 offline unit tests in `tests/test_parity.py` (`test_finite_within_tolerance_passes`, `test_nan_in_test_logits_fails`, `test_nan_in_ref_logits_fails`, `test_pos_and_neg_inf_logits_fail`, `test_diff_exceeding_tolerance_fails`), wired into `mise run test` and independently re-run (5/5 OK).
   - **Batch size below 16**: `model/zenz/engine.odin:274` allocates batch scratch for `max(max_seq, model.MAX_CANDIDATES)`. Tested by `model/zenz/zenz_test.odin:test_max_seq_below_16_scores_16_candidates` (`max_seq = 12 < 16` with 16 distinct candidates across both Plain and Accelerate).
   - **Offset/length overflow in `open_weights` and `open_f16_weights`**: `model/zenz/weights.odin:214-274,333` and `model/zenz/weights_f16.odin:123` validate `st.st_size >= PAGE_SIZE`, subtraction bounds before `align_up`, `sec.length <= max(u64) - PAGE_SIZE + 1`, and `numel <= (u64(r.len) - byte_off) / elem_bytes` before multiplying. Tested by `model/zenz/zenz_test.odin:test_weights_reject_overflow_offsets_and_lengths` covering crafted headers for both `open_weights` and `open_f16_weights` plus direct overflow unit checks on `slice_f32_checked`, `slice_f16_checked`, and `check_f16_offset`.
   - **Halfwidth full stop in tokenizer**: `model/zenz/tokenizer.odin:24` includes `｡` (`U+FF61`) in `is_sentence_end`, matching `core/text/text.odin`. Tested by `model/zenz/zenz_test.odin:test_prompt_sanitization`.

---

## Verification & Safety Checks

- Independently re-ran offline tests with memory-leak tracking enabled (`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`): `tests/test_parity.py` (5/5 OK), `model/zenz` (7/7 OK, 0 leaks), `model/zenz/metal` (3/3 OK, 0 leaks), `cmd/konbu-model` (1/1 OK, 0 leaks), and `.agents/odin-safety/check.py` (`55 files, 0 findings`).
- `.raven/workflow/verify.log` confirms clean exit 0 on `mise run test`, `mise run coverage`, `mise run model:fetch`, `mise run model:conformance`, `mise run model:parity`, and `mise run model:bench`.
- Thread and memory safety verified: `ka_thread` is joined via `thread.destroy` before releasing Metal objects; Metal weight buffers are released before `munmap`; atomic counters use `.Acq_Rel`/`.Acquire`; all Metal dispatches use a serial compute command encoder and 64-byte-aligned tensor offsets inside 16 KB page-aligned sections.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **Overall**: `core_entries_pct = 100.00%` (22/22), `core_mapped_pct = 100.00%` (22/22, 0 exemptions), `mapped_passed_pct = 100.00%` (29/29), `obligations_covered_pct = 100.00%` (22/22), `procs_with_killed_mutant_pct = 100.00%` (22/22), `mutants_killed_pct = 98.44%` (63/64 counted, 0 equivalent), `model_actions_reached_pct = 100.00%` (7/7), `quint_branches_reached_pct = 100.00%` (50/50), `core_lines = 472/10004` (4.7%).
- **Lean (`core/text`)**: 7/7 procedures mapped (0 exemptions), fresh extraction, 9/9 theorems passed, 7/7 `no_fault` obligations covered, 21/21 mutants killed (0 equivalent, 0 survived).
- **Lean (`core/dict`)**: 8/8 procedures mapped (0 exemptions), fresh extraction, 13/13 theorems passed, 8/8 `no_fault` obligations covered, 21/22 mutants killed (0 equivalent, 1 survived).
- **Quint (`core/request`)**: 7/7 procedures mapped (0 exemptions), fresh extraction, Apalache depth 7 (`apalache_ok = true`), 7/7 actions reached, 50/50 branches reached, 7/7 fault probes passed, 3/3 witnesses reached, 21/21 mutants killed (0 equivalent, 0 survived).
- **Assessment**: Intact and passing every threshold in `coverage/thresholds.json` with no weakened proofs, specs, or thresholds and 0 exemptions. Per design 3, 8.8, and 15.3, floating-point GPU inference (`model/zenz/metal`), weight mapping (`model/zenz/weights_f16.odin`), and benchmarking (`cmd/konbu-model`) intentionally live outside `core/` and are verified by full-precision parity, conformance, and unit tests.

---

## Findings

None. All findings from the previous review (`M1`, `L1`, `L2`, `L3`) have been resolved and verified.

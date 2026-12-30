# konbu Measurements

Measured numbers recorded per [design.md](design.md).

## zenz-v3.5-xsmall Whole-Request Backend Comparison (S09-metal)

- **Date**: 2026-12-27
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`)
- **Command**: `mise run model:bench` (`konbu-model bench zenz-v3.5-xsmall --dir .raven/models --out .raven/bench/zenz-v3.5-xsmall.json`)
- **Load average**: `23.03 30.87 31.07` at start, `25.65 28.60 30.10` at end (shared machine with concurrent lanes; CPU latencies carry scheduling noise while GPU execution is less affected)
- **Workload**: 27 realistic Japanese typing keys across 4 bursts, 16 candidates per key, prompt lengths 7–62 tokens (7 is the minimum non-empty `EE00 <1 kana> EE01` prompt in zenz's 3-byte-marker BPE). The 120 ms run includes real 2 s idle starts before every burst.
- **Zero-copy mmap check**: `MTLDevice.newBufferWithBytesNoCopy` succeeded directly on read-only `PROT_READ, MAP_PRIVATE` file mappings of `engram_f16` (33.55 MB) and `matrices_f16` (28.84 MB) with page-aligned lengths (`weights_zero_copy = true`, 0 bytes copied).
- **Command buffer counts**: `0` command buffers submitted on `open()` (pipelines, scratch buffers and weight buffers are created ahead of time with no GPU submission); `1` command buffer per whole 16-candidate request (unified single-pass prompt prefill + flat tree attention over all candidate trie nodes); `27` CBs in the 27-key 120 ms run without keep-awake vs `224` CBs with keep-awake; `0` CBs after a typing burst ends (verified in `model/zenz/metal/metal_test.odin`).
- **GPU energy note**: Per-process GPU energy is not available without administrator rights on macOS; GPU time stands for it per design 8.6. Both `TASK_POWER_INFO_V2.gpu_energy.task_gpu_utilisation` (reported `0.0 ms/1k` unprivileged on macOS 27) and summed Metal command-buffer GPU execution time (`GPUEndTime - GPUStartTime`) are reported below.

### Latency (ms, whole 16-candidate request)

| Backend | Cold p50 | Warm p50 / p95 | 2 s idle p50 | 10 s idle p50 | 60 ms spacing p50 / p95 | 120 ms spacing (idle starts incl.) p50 / p95 | 200 ms spacing p50 / p95 |
|---|---:|---:|---:|---:|---:|---:|---:|
| **Metal** | 13.52 | 4.77 / 15.57 | 7.11 | 7.47 | 5.45 / 10.11 | **5.45 / 7.75** | 5.41 / 5.88 |
| Metal + keep-awake | 12.52 | 5.06 / 11.42 | 6.97 | 9.08 | 5.87 / 14.43 | 5.40 / 7.96 | 5.37 / 9.19 |
| Accelerate | 14.75 | 42.35 / 152.94 | 25.90 | 8.73 | 12.82 / 20.16 | 14.07 / 22.38 | 14.19 / 21.79 |
| Plain Odin | 54.52 | 32.52 / 63.29 | 41.54 | 29.73 | 42.38 / 80.45 | 32.61 / 57.01 | 33.03 / 41.40 |

*(Note: In an independent earlier run at load average 37.00–30.47, Metal 120 ms p50/p95 was `5.45 / 9.16 ms` vs Metal+keep-awake `5.75 / 9.17 ms` vs Accelerate `13.92 / 25.65 ms` vs Plain `37.97 / 73.41 ms`, confirming the same ranking and margin.)*

### Resource Use per 1,000 Keys & Memory (from the 120 ms run)

| Backend | CPU energy (`ri_energy_nj`) | `task_gpu_utilisation` | Metal CB GPU time | `ri_phys_footprint` | `ri_resident_size` | CBs (27 keys) |
|---|---:|---:|---:|---:|---:|---:|
| **Metal** | 631.3 mJ / 1k | 0.0 ms / 1k | 4,690.1 ms / 1k | 33.8 MB | 15.8 MB | 27 |
| Metal + keep-awake | 805.4 mJ / 1k | 0.0 ms / 1k | 4,698.6 ms / 1k | 33.9 MB | 16.1 MB | 224 |
| Accelerate | 34,296.2 mJ / 1k | 0.0 ms / 1k | 0.0 ms / 1k | 17.7 MB | 103.8 MB | 0 |
| Plain Odin | 133,264.1 mJ / 1k | 0.0 ms / 1k | 0.0 ms / 1k | 17.8 MB | 103.9 MB | 0 |

### Full-Precision Reference Parity (200 prompts, `mise run model:parity`)

| Comparison | Max logit diff | Recorded tolerance | Cap | Token / Argmax / Non-finite mismatches |
|---|---:|---:|---:|---:|
| `ref vs metal_fresh` | `6.580e-05` | `1.320e-04` | `0.05` | `0 / 0 / 0` |
| `ref vs metal_reuse` | `6.580e-05` | `1.320e-04` | `0.05` | `0 / 0 / 0` |
| `metal_fresh vs metal_reuse` | `0.000e+00` | `1.000e-05` | `0.05` | `0 / 0 / 0` |
| `ref vs acc_fresh` | `1.077e-04` | `2.220e-04` | `0.05` | `0 / 0 / 0` |
| `ref vs plain_fresh` | `7.057e-05` | `1.420e-04` | `0.05` | `0 / 0 / 0` |

### Backend Decision (Rule of design 8.6)

- **Default backend for `zenz-v3.5-xsmall`: `metal`** (`DEFAULT_ADAPTER_BACKEND :: "metal"` in `model/zenz/matmul_darwin.odin` and `SELECTED_DEFAULT_BACKEND :: "metal"` in `model/zenz/metal/metal_darwin.odin`). Metal achieves `7.75 ms` p95 on the 120 ms spaced run (idle starts included) vs Accelerate's `22.38 ms` p95 (2.89× lower p95, far exceeding the 10% margin), with `54×` lower CPU energy (`631 mJ` vs `34.3 J` per 1,000 keys) and `4.69 ms` GPU time per request.
- **Keep-awake: NOT shipped** (`KEEP_AWAKE_DEFAULT :: false` / `KEEP_AWAKE_SHIPPED :: false`). Keep-awake gave `7.96 ms` p95 vs `7.75 ms` without keep-awake (no improvement, failing the `>= 20%` p95 reduction requirement) while adding 197 empty command buffers per 27 keys and increasing CPU energy by 28%. Keep-awake remains available as an option for the benchmark only.
- **CPU fallback**: `model/zenz` (Accelerate + plain Odin) remains linked in all builds (`verify:packages` enforces `model/zenz/metal` requires `model/zenz`), and `model/zenz/metal` automatically falls back to CPU Accelerate if no Metal device is present or if shader/pipeline creation fails. `konbu-model fetch` continues to write both `f16` and `f32` matrix sections by default so both Metal and CPU fallback work without copies.

## nagamochi-v1-stage2 Whole-Request Backend Comparison (S12a-second-engine)

- **Date**: 2026-12-27
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`)
- **Command**: `mise run model:bench all` (`konbu-model bench nagamochi-v1-stage2 --dir .raven/models --out .raven/bench/nagamochi-v1-stage2.json`)
- **Load average**: `25.34 27.86 27.86` at start, `24.87 27.14 27.61` at end (shared machine with concurrent lanes)
- **Workload**: 27 realistic Japanese typing keys across 4 bursts, 16 candidates per key, prompt lengths 7–62 tokens. The 120 ms run includes real 2 s idle starts before every burst.
- **Zero-copy mmap check**: `MTLDevice.newBufferWithBytesNoCopy` succeeded directly on the read-only `PROT_READ, MAP_PRIVATE` file mapping of `matrices_f16` (199.41 MB, page-aligned; `weights_zero_copy = true`, 0 bytes copied).
- **Command buffer counts**: `0` command buffers submitted on `open()` (pipelines, scratch buffers, 2.43 MB state snapshot buffers and weight buffer are created ahead of time with no GPU submission); `1` command buffer per whole 16-candidate request (layer-by-layer pass reading each weight matrix once across prompt + flat candidate trie, with ping-pong per-level WKV buffers); `27` CBs in the 27-key 120 ms run without keep-awake vs `219` CBs with keep-awake; `0` CBs after a typing burst ends (verified in `model/rwkv/metal/metal_test.odin`).
- **GPU energy note**: Per-process GPU energy is not available without administrator rights on macOS; GPU time stands for it per design 8.6. Both `TASK_POWER_INFO_V2.gpu_energy.task_gpu_utilisation` (reported `0.0 ms/1k` unprivileged on macOS 27) and summed Metal command-buffer GPU execution time (`GPUEndTime - GPUStartTime`) are reported below.

### Latency (ms, whole 16-candidate request)

| Backend | Cold p50 | Warm p50 / p95 | 2 s idle p50 | 10 s idle p50 | 60 ms spacing p50 / p95 | 120 ms spacing (idle starts incl.) p50 / p95 | 200 ms spacing p50 / p95 |
|---|---:|---:|---:|---:|---:|---:|---:|
| **Metal** | 34.57 | 13.07 / 19.20 | 23.92 | 25.16 | 15.20 / 32.14 | **20.64 / 28.41** | 32.76 / 43.10 |
| Metal + keep-awake | 38.81 | 14.36 / 24.41 | 26.29 | 26.76 | 16.28 / 28.37 | 20.70 / 28.47 | 21.00 / 26.44 |
| Accelerate | 86.15 | 61.07 / 107.10 | 52.96 | 64.19 | 76.29 / 168.81 | 82.13 / 152.22 | 62.93 / 106.49 |
| Plain Odin | 1,924.82 | 1,902.78 / 3,753.15 | 1,159.71 | 1,127.72 | 1,343.12 / 2,378.98 | 1,240.48 / 2,530.89 | 1,215.54 / 2,098.77 |

### Resource Use per 1,000 Keys & Memory (from the 120 ms run)

| Backend | CPU energy (`ri_energy_nj`) | `task_gpu_utilisation` | Metal CB GPU time | `ri_phys_footprint` | `ri_resident_size` | CBs (27 keys) |
|---|---:|---:|---:|---:|---:|---:|
| **Metal** | 2,054.1 mJ / 1k | 0.0 ms / 1k | 18,539.3 ms / 1k | 70.3 MB | 15.7 MB | 27 |
| Metal + keep-awake | 2,108.9 mJ / 1k | 0.0 ms / 1k | 18,407.2 ms / 1k | 71.0 MB | 16.6 MB | 219 |
| Accelerate | 222,599.3 mJ / 1k | 0.0 ms / 1k | 0.0 ms / 1k | 48.3 MB | 248.8 MB | 0 |
| Plain Odin | 4,129,644.8 mJ / 1k | 0.0 ms / 1k | 0.0 ms / 1k | 45.6 MB | 248.8 MB | 0 |

### Full-Precision Reference Parity (200 prompts, `mise run model:parity all`, against `modeling_rwkv7.py` + `tokenizer.json`)

| Comparison | Max logit diff | Recorded tolerance | Cap | Token / Argmax / Non-finite mismatches |
|---|---:|---:|---:|---:|
| `ref vs metal_fresh` | `6.390e-05` | `1.280e-04` | `0.05` | `0 / 0 / 0` |
| `ref vs metal_reuse` | `6.390e-05` | `1.280e-04` | `0.05` | `0 / 0 / 0` |
| `metal_fresh vs metal_reuse` | `0.000e+00` | `1.000e-05` | `0.05` | `0 / 0 / 0` |
| `ref vs acc_fresh` | `4.578e-05` | `9.200e-05` | `0.05` | `0 / 0 / 0` |
| `ref vs plain_fresh` | `2.766e-05` | `5.600e-05` | `0.05` | `0 / 0 / 0` |
| `tokenizer_chars` (5,398 vocab + 18 OOV) | — | — | — | `0` mismatches |

### Backend Decision (Rule of design 8.6)

- **Default backend for `nagamochi-v1-stage2`: `metal`** (`DEFAULT_ADAPTER_BACKEND :: "metal"` in `model/rwkv/matmul_darwin.odin` and `SELECTED_DEFAULT_BACKEND :: "metal"` in `model/rwkv/metal/metal_darwin.odin`). Metal achieves `28.41 ms` p95 on the 120 ms spaced run (idle starts included) vs Accelerate's `152.22 ms` p95 (5.36× lower p95, far exceeding the 10% margin), with `108×` lower CPU energy (`2.05 J` vs `222.6 J` per 1,000 keys) and `18.5 ms` GPU time per request.
- **Keep-awake: NOT shipped** (`KEEP_AWAKE_DEFAULT :: false` / `KEEP_AWAKE_SHIPPED :: false`). Keep-awake gave `28.47 ms` p95 vs `28.41 ms` without keep-awake (no improvement, failing the `>= 20%` p95 reduction rule) while adding 192 empty command buffers per 27 keys.
- **CPU fallback**: `model/rwkv` (Accelerate widening `f16` row blocks into a 1.5 MB scratch buffer + plain Odin) remains linked in all builds (`verify:packages` enforces `model/rwkv/metal` requires `model/rwkv`), and `model/rwkv/metal` automatically falls back to CPU Accelerate if no Metal device is present or if shader/pipeline creation fails. Share of requests finished before the 200 ms rank deadline in end-to-end typing evaluation is measured in S12.

## Candidate Panel Drawing Latency (S06b-panel-drawing)

- **Date**: 2026-12-28
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`)
- **Command**: `python -B scripts/odin-build.py build tests/panel_bench $(python -B scripts/odin_flags.py release)` then fresh-process runs of `panel_bench 1` and `panel_bench 2` (unattended hidden overlay, `is_overlay_visible == false`)
- **Load average**: `27.40 23.43 24.15` (shared machine with concurrent lanes)
- **Workload**: 16 Japanese candidates (9 visible rows with numbers `1..9`, Japanese text, annotations, focused row highlight, and page mark `"1/2"`), logical size `220×282` pt (`220×282` px at scale 1, `440×564` px at scale 2); 1 cold draw followed by 50 repeated focus-move redraws (`render` alone, and full `show_on_screen` / `refresh` through `overlay.present`).

| Path | Scale | Pixels | First draw | Repeat p50 | Repeat p95 | Repeat mean |
|---|---:|---:|---:|---:|---:|---:|
| `panel.render` (`scene_paint.capture`) | 1× | 220×282 | 44.38 ms | 0.48 ms | 0.84 ms | 0.52 ms |
| `panel.show_on_screen` / `refresh` (hidden overlay) | 1× | 220×282 | 31.28 ms | 0.54 ms | 1.00 ms | 0.62 ms |
| `panel.render` (`scene_paint.capture`) | 2× | 440×564 | 32.14 ms | 0.50 ms | 0.85 ms | 0.53 ms |
| `panel.show_on_screen` / `refresh` (hidden overlay) | 2× | 440×564 | 34.02 ms | 0.58 ms | 1.06 ms | 0.63 ms |

*(Note: The very first run before macOS Metal shader binary caching was warm measured `170.03 ms` on the initial scale-1 `render` at load `27.17–29.80`; subsequent fresh-process cold draws settled at `31–44 ms`, matching design 11.1's ~30 ms estimate, with sub-millisecond repeated redraws at both 1× and 2×.)*

## Default Model Context Ranking & Tune-Half Sweep (S08b-context-eval)

- **Date**: 2026-12-28
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`)
- **Model / Backend**: `zenz-v3.5-xsmall` via `zenz_metal` (`metal`, `rank_deadline_ms = 60`, two-round search of design 5.3)
- **Datasets**:
  - `eval/mozc.tsv`: 307 rows (`tune = 152`, `test = 155`, split by `dict.key_hash(reading) & 1`)
  - `eval/context.tsv`: 230 cases in 115 pairs (`left = 160`, `right = 70`; `tune = 58 pairs / 116 cases [36 right]`, `test = 57 pairs / 114 cases [34 right]`, split by `dict.key_hash(pair_id) & 1` keeping pairs together; authored before any model run and never modified after observing model outputs)

### Tune-Half Parameter Sweep (Tune Halves Only)

Command: `.raven/konbu-eval context --dict .raven/konbu.dict --model-dir .raven/models/zenz-v3.5-xsmall --eval-dir eval --tune-sweep` (never evaluates `test` halves).

| `lm_weight` | `dict_weight` (λ) | `name_margin` | Mozc `tune` top-1 | Mozc `tune` broken dict-correct | Context `tune` top-1 | Context `tune` right top-1 | Context `tune` broken dict-correct |
|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 | 3 (0.3) | 0 | 78.29% | 13 / 108 (12.04%) | 75.00% | 80.56% | 1 / 49 (2.04%) |
| 10 | 3 (0.3) | 10,000 | 78.95% | 11 / 108 (10.19%) | 75.00% | 80.56% | 1 / 49 (2.04%) |
| 10 | 3 (0.3) | 15,000 | 78.95% | 11 / 108 (10.19%) | 75.00% | 80.56% | 1 / 49 (2.04%) |
| 10 | 3 (0.3) | 20,000 | 78.95% | 11 / 108 (10.19%) | 75.00% | 80.56% | 1 / 49 (2.04%) |
| 10 | 5 (0.5) | 0 | 82.24% | 8 / 108 (7.41%) | 74.14% | 77.78% | 1 / 49 (2.04%) |
| 10 | 5 (0.5) | 10,000 / 15,000 / 20,000 | 82.24% | 7 / 108 (6.48%) | 74.14% | 77.78% | 1 / 49 (2.04%) |
| 10 | 6 (0.6) | 0 | 82.24% | 7 / 108 (6.48%) | 73.28% | 75.00% | 0 / 49 (0.00%) |
| 10 | 6 (0.6) | 10,000 / 15,000 / 20,000 | 82.24% | 6 / 108 (5.56%) | 73.28% | 75.00% | 0 / 49 (0.00%) |
| 10 | 7 (0.7) | 0 | 82.89% | 6 / 108 (5.56%) | 73.28% | 75.00% | 0 / 49 (0.00%) |
| **10** | **7 (0.7)** | **10,000 / 15,000 / 20,000** | **83.55%** | **5 / 108 (4.63%)** | **73.28%** | **75.00%** | **0 / 49 (0.00%)** |
| 10 | 8 (0.8) | 0 | 82.24% | 5 / 108 (4.63%) | 71.55% | 75.00% | 0 / 49 (0.00%) |
| 10 | 8 (0.8) | 10,000 / 15,000 / 20,000 | 82.89% | 4 / 108 (3.70%) | 71.55% | 75.00% | 0 / 49 (0.00%) |
| 10 | 10 (1.0) | 0 | 82.24% | 5 / 108 (4.63%) | 68.97% | 72.22% | 0 / 49 (0.00%) |
| 10 | 10 (1.0) | 10,000 / 15,000 / 20,000 | 82.89% | 4 / 108 (3.70%) | 68.97% | 72.22% | 0 / 49 (0.00%) |
| 10 | 12 (1.2) | 0 | 82.24% | 5 / 108 (4.63%) | 66.38% | 69.44% | 0 / 49 (0.00%) |
| 10 | 12 (1.2) | 10,000 / 15,000 / 20,000 | 82.89% | 4 / 108 (3.70%) | 66.38% | 69.44% | 0 / 49 (0.00%) |

**Selected constants**: `lm_weight = 10`, `dict_weight = 7` (λ = 0.7), `name_margin = 15,000` (matching `core/rank` defaults). This achieves the highest Mozc `tune` accuracy (`83.55%`), `0 / 49` broken context `tune` rows, and `73.28%` overall / `75.00%` right-context `tune` accuracy.

### Final Evaluation Results (`mise run eval:context`, Both Halves — Updated in `L9-true-evaluation`)

- **Date**: 2026-12-28 (re-run after `L9-true-evaluation` fixes LE3, LE5, LE6, LE11, LE12)
- **Load average**: `7.54 / 7.87 / 8.89` (earlier S08b run: `13.57 / 18.67 / 16.21`)
- **Report**: `.raven/eval/context.json` (`dataset_mode = "canonical"`)

| Measure | Dictionary only | With `zenz-v3.5-xsmall` | Diff vs earlier S08b/I4 | Gate | Target |
|---|---:|---:|---|---|---|
| Mozc all (307 rows) | 71.01% (218/307) | **83.71%** (257/307) | unchanged (`0.00 pts`) | ≥ 79% (**PASS**) | ≥ 82% (**met**) |
| Mozc `tune` (152) / `test` (155) | 71.05% / 70.97% | 83.55% / 83.87% | unchanged | — | — |
| Mozc correct dict results broken by model | — | 14 / 218 (**6.42%**; fixed 53) | unchanged | reported | ≤ 3% (missed) |
| Context all (230 cases, 115 pairs) | 43.48% (100/230) | **73.91%** (170/230) | unchanged (`0.00 pts`) | — | — |
| Context `tune` (116 cases; 36 right) | 42.24% | 73.28% (right: 75.00%) | unchanged | — | — |
| Context `test` (114 cases; 80 left, 34 right) | 44.74% (51/114) | **74.56%** (85/114; **+29.82 pts**) | unchanged (`0.00 pts`) | ≥ 60% & ≥ +15 pts (**PASS**) | ≥ 70% & ≥ +25 pts (**met**) |
| Context `test` left (80) / right (34) | 46.25% / 41.18% | 75.00% / 73.53% | unchanged | — | — |
| Context correct dict results broken by model | — | 1 / 100 (**1.00%**; fixed 71) | unchanged | reported | — |
| Round-1 / Round-2 outcomes (Mozc / Context) | — | r1 done 307/230 (0 dl, 0 fail); r2 wanted 70/23, ran 53/14, done 53/14, changed 1/0, dropped_time 0/0, r2_deadline 0/0, r2_failed 0/0, r2_path_ok_err 0/0 | previously r2 deadlines/failures/path_ok not reported | 0 `path_ok` failures (**PASS**) | — |
| Live vs classic first result (`eval/context.tsv`) | — | **230 / 230** matched (`scored_both=230`, `live_ok=518/518`, `classic_ok=518/518`, 0 incomplete/unscored) | now verifies actual model scoring on both sides (LE3) | all rows scored & matched (**PASS**) | same |
| Whole-sentence typing with real model (20 sentences, 797 keys, 422 model reqs) | — | 11 revisions, 0 dict flickers, 0 bounces, 0 settled changes, 1 unsettled revisit, **0.79%** (21/2,647) non-final changed | unchanged vs I4 (`0.79%`; earlier S08b legacy segment-level was `2.61%`) | no flicker / ≤ 10% (**PASS**) | ≤ 5% (**met**) |
| Reading / protected / `path_ok` / `feasible` / `optimal_cert` failures | 0 / 0 / 0 / 0 / 0 | 0 / 0 / 0 / 0 / 0 | adds `optimal_cert` (LE5) & round-2 `path_ok` (LE6) | 0 (**PASS**) | 0 |
| **Model request latency** (604 dispatched reqs = 537 r1 + 67 r2, Metal) | — | p50 **2.16 ms**, p95 **7.55 ms**, p99 12.33 ms, mean 3.03 ms | new per-request metric (LE11; previously 537 whole-op rows: 2.55 / 5.44 / 6.97 ms) | p50 ≤ 20 ms (**PASS**) | p50 ≤ 8 ms, p95 ≤ 25 ms (**met**) |
| **Whole-ranking operation latency** (537 rows, Metal) | — | p50 **2.45 ms**, p95 **7.70 ms**, p99 14.26 ms, mean 3.44 ms | vs earlier 537-row timing: p50 −0.10 ms, p95 +2.26 ms, p99 +7.29 ms | p50 ≤ 20 ms (**PASS**) | — |
| Process footprint / RSS (decimal MB) | — | **34.57 MB** (`34,570,960 B`) / 66.93 MB (`66,928,640 B`) | unchanged footprint vs I4 (`34.57 MB`; S08b binary MiB was `33.19 MiB`) | ≤ 160 MB (**PASS**) | ≤ 110 MB (**met**) |

## Range Correction (`correct` / `eval:check`, S10b-correct-core)

- **Date**: 2026-12-28
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`)
- **Model / Backend**: `zenz-v3.5-xsmall` via `zenz_metal` (`metal`, `max_tokens = 256`)
- **Datasets** (authored for konbu before any model run, frozen before tuning):
  - `eval/correct.tsv`: 120 rows, 4,268 chars (`tune = 59 rows / 2,120 chars`, `test = 61 rows / 2,148 chars`, split by `dict.key_hash(id) & 1`)
  - `eval/planted.tsv`: 100 rows, 134 planted homophone errors (`18` multi-error rows; `tune = 49 rows / 64 errors`, `test = 51 rows / 70 errors`, split by `dict.key_hash(id) & 1`)

### Tune-Half Threshold Sweep (Tune Halves Only)

Command: `.raven/konbu-eval check --dict .raven/konbu.dict --model-dir .raven/models/zenz-v3.5-xsmall --eval-dir eval --tune-sweep` (never evaluates `test` halves; `lm_weight = 10`, `alt_cost_limit = 3,000`).

| `dict_weight` | `check_pure_hiragana` | `suggest_gain` (nats) | `auto_gain` (nats) | `auto_dict_limit` | `name_margin` | Correct `tune` FA / 1k (count) | Correct `tune` auto FA | Planted `tune` suggested | Planted `tune` auto |
|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 7 | true | 10,000 (2.00) | 25,000 (5.00) | 1,000 | 0 | 0.94 (2/2,120) | 0 | 75.00% (48/64) | 56.25% (36/64) |
| 7 | false | 10,000 (2.00) | 25,000 (5.00) | 1,000 | 0 | 0.94 (2/2,120) | 0 | 75.00% (48/64) | 56.25% (36/64) |
| 7 | false | 15,000 (3.00) | 25,000 (5.00) | 1,000 | 0 | 0.47 (1/2,120) | 0 | 70.31% (45/64) | 56.25% (36/64) |
| 7 | false | 17,500 (3.50) | 30,000 (6.00) | 1,000 | 15,000 | 0.00 (0/2,120) | 0 | 67.19% (43/64) | 45.31% (29/64) |
| 3 | false | 10,000 (2.00) | 25,000 (5.00) | 1,000 | 15,000 | 0.47 (1/2,120) | 0 | 78.12% (50/64) | 51.56% (33/64) |
| 3 | false | 12,500 (2.50) | 25,000 (5.00) | 1,000 | 15,000 | 0.00 (0/2,120) | 0 | 75.00% (48/64) | 51.56% (33/64) |
| 3 | false | 15,000 (3.00) | 25,000 (5.00) | 1,000 | 15,000 | 0.00 (0/2,120) | 0 | 70.31% (45/64) | 51.56% (33/64) |
| 3 | false | 15,000 (3.00) | 30,000 (6.00) | 1,000 | 15,000 | 0.00 (0/2,120) | 0 | 70.31% (45/64) | 43.75% (28/64) |
| 2 | false | 10,000 (2.00) | 25,000 (5.00) | 1,000 | 15,000 | 0.47 (1/2,120) | 0 | 76.56% (49/64) | 50.00% (32/64) |
| 2 | false | 12,500 (2.50) | 25,000 (5.00) | 1,000 | 15,000 | 0.00 (0/2,120) | 0 | 75.00% (48/64) | 50.00% (32/64) |
| 2 | false | 15,000 (3.00) | 25,000 (5.00) | 1,000 | 15,000 | 0.00 (0/2,120) | 0 | 70.31% (45/64) | 50.00% (32/64) |
| 0 | false | 10,000 (2.00) | 25,000 (5.00) | 1,000 | 15,000 | 0.00 (0/2,120) | 0 | 76.56% (49/64) | 48.44% (31/64) |
| 0 | false | 12,500 (2.50) | 25,000 (5.00) | 1,000 | 15,000 | 0.00 (0/2,120) | 0 | 76.56% (49/64) | 48.44% (31/64) |
| 0 | false | 15,000 (3.00) | 25,000 (5.00) | 1,000 | 15,000 | 0.00 (0/2,120) | 0 | 71.88% (46/64) | 48.44% (31/64) |
| **0** | **false** | **15,000 (3.00)** | **30,000 (6.00)** | **1,000** | **15,000** | **0.00 (0/2,120)** | **0** | **71.88% (46/64)** | **43.75% (28/64)** |
| 0 | false | 17,500 (3.50) | 30,000 (6.00) | 1,000 | 15,000 | 0.00 (0/2,120) | 0 | 64.06% (41/64) | 43.75% (28/64) |

**Selected constants**: `lm_weight = 10`, `dict_weight = 0`, `alt_cost_limit = 3,000`, `suggest_gain = 15,000` (3.00 nats), `auto_gain = 30,000` (6.00 nats), `auto_dict_limit = 1,000`, `name_margin = 15,000` (3.00 nats), `check_pure_hiragana = false`. On `tune`, `dict_weight = 7` added unclipped frequency bonuses to replacing valid less-common words (`校正 -> 構成`, `延び -> 伸び`); setting `dict_weight = 0` lets contextual LM gain drive suggestions while `alt_cost_limit = 3,000` and `auto_dict_limit = 1,000` enforce dictionary compatibility, reaching `0.00` false alarms per 1,000 chars with a +1.0 nat safety margin above `2.00` nats (design 10.2: "The false-alarm rate counts first") and `71.88%` planted recall on `tune`.

### Final Evaluation Results (`mise run eval:check`, Both Halves)

- **Load average**: `34.81 33.46 25.58` (shared machine; earlier run at load `16.69 16.79 17.24` measured `350.63 ms` for the 2,000-character document)
- **Report**: `.raven/eval/check.json`

| Measure | Measured | Gate | Target |
|---|---:|---|---|
| Correct text false alarms, all (4,268 chars) | **0.703 / 1k** (3 / 4,268) | ≤ 2 / 1k (**PASS**) | ≤ 1 / 1k (**met**) |
| Correct text false alarms, `tune` (2,120) / `test` (2,148) | **0.000 / 1k** (0) / **1.397 / 1k** (3) | `test` ≤ 2 / 1k (**PASS**) | `test` ≤ 1 / 1k (missed) |
| Automatic corrections of correct text (all / `tune` / `test`) | **0** (0 / 0) | 0 (**PASS**) | 0 (**met**) |
| Planted errors suggested, all (134 errors) | **69.40%** (93 / 134; 54 auto, 95 in alts) | ≥ 40% (**PASS**) | ≥ 60% (**met**) |
| Planted errors suggested, `tune` (64) / `test` (70) | **71.88%** (46/64) / **67.14%** (47/70) | `test` ≥ 40% (**PASS**) | `test` ≥ 60% (**met**) |
| Multi-error rows (18 rows, 2–3 errors each) | **18 / 18** any hit, **7 / 18** all hit | reported | — |
| Check of 2,000-character document (58 parts, 62 batches, Metal) | **394.34 ms** | reported (**PASS**) | ≤ 5,000 ms (**met**) |
| Special checks (no-model, over 256-token limit, emoji/non-BMP) | all **PASS** | all PASS (**PASS**) | — |
| Process footprint / RSS | **46.41 MB** / 75.20 MB | — | — |

### Post-Fix Re-Verification (`L5-correction-bugs`: LT13, LT14, LT16, LM1, LE1, LE14)

- **Date**: 2026-12-28
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Load average**: `35.11 28.82 30.04` (shared machine)
- **Command**: `mise run eval:check` and `.raven/konbu-eval check --dict .raven/konbu.dict --model-dir .raven/models/zenz-v3.5-xsmall --eval-dir eval --tune-sweep`
- **Report**: `.raven/eval/check.json`

| Measure | Measured | Gate | Target |
|---|---:|---|---|
| Completeness (`correct` 129/129 batches, `planted` 121/121, `doc_2000` 62/62; 0 failed/cut/skipped/capped) | **100% complete** | all expected batches finished (**PASS**) | — |
| Correct text false alarms, all (4,268 chars) | **0.703 / 1k** (3 / 4,268) | ≤ 2 / 1k (**PASS**) | ≤ 1 / 1k (**met**) |
| Correct text false alarms, `tune` (2,120) / `test` (2,148) | **0.000 / 1k** (0) / **1.397 / 1k** (3) | `test` ≤ 2 / 1k (**PASS**) | `test` ≤ 1 / 1k (missed) |
| Automatic corrections of correct text (all / `tune` / `test`) | **0** (0 / 0) | 0 (**PASS**) | 0 (**met**) |
| Planted errors suggested, all (134 errors) | **69.40%** (93 / 134; 54 auto, 95 in alts) | ≥ 40% (**PASS**) | ≥ 60% (**met**) |
| Planted errors suggested, `tune` (64) / `test` (70) | **71.88%** (46/64) / **67.14%** (47/70) | `test` ≥ 40% (**PASS**) | `test` ≥ 60% (**met**) |
| Check of 2,000-character document (58/58 parts, 62/62 batches, 0 failed, Metal) | **383.14 ms** | complete (**PASS**) | ≤ 5,000 ms (**met**) |
| Special checks (no-model, over 256-token limit, emoji/non-BMP deterministic finding `機械 -> 機会` at `byte=[17,23)`, `u16=[7,9)`) | all **PASS** (`emoji_findings = 1`) | all PASS (**PASS**) | — |
| Tune-half sweep work count (16 points, 2 prep groups × 108 tune rows) | **216** row preparations (was 1,728; −87.5%) | identical cell results (**PASS**) | — |
| Linear offset & left-context work on 2,000 `。` parts (LT16) | **12,000** UTF-16 byte visits (was 24,000,000; −99.95%), **79,180** left-ctx rune reads (was 1,999,000; −96.0%) | linear scaling (**PASS**) | — |
| Process footprint / RSS | **47.05 MB** / 75.86 MB | — | — |

## Verification Speedups (`I3-fast-checks`: P2, P3, P5, P6, T2)

- **Date**: 2026-12-28
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Conditions**: Shared machine with concurrent lanes; one-minute / five-minute / fifteen-minute load averages are recorded for every run. Because shared-machine load varied between `7.5` and `52.8`, the witness/probe speedup (P2) was verified with alternating 1-worker / 3-worker runs.

### Full Commands: `mise run test` and `mise run coverage` (Before vs After)

| Command | Before | Before load (1m/5m/15m) | After | After load (start → end) | Notes |
|---|---:|---|---:|---|---|
| `mise run test` | **279.44 s** | `17.88 / 21.52 / 24.69` | **166.71 s** | `7.82/16.09/20.58` → `7.48/13.01/18.51` | **−40.3%** even with 7 new tests (`tests/test_packages.py` + `test_21`, `test_22`); `coverage_negative.py` fell from `238.57 s` (21 tests) to `133.27–144.29 s` (23 tests) with `0` fresh baseline mutant jobs on unchanged runs |
| `mise run coverage` (warm cache, 170/170 cached) | **518.63 s** | `10.38 / 16.49 / 21.58` | **1,319.24 s** | `46.13/49.44/44.88` → `52.76/51.73/49.79` | Unchanged metrics (`59/59` core mapped, `71/71` passed, `59/59` obligations, `169/170` mutants killed, `21/21` actions, `150/152` branches). Total wall time on the after run was dominated by serialized Apalache SMT solving under ~4.5× higher machine load; step 5c–5d took `99.95 s` even at load 46–53 |
| `mise run coverage` (cold cache after `scripts/coverage.py` edit) | — | — | **1,948.04 s** | `12.01/13.86/18.77` → `47.22/49.75/44.93` | Rebuilt all 170 mutants (`step 5c–5d` = `57.23 s` with 3 workers); identical coverage metrics |

### Component Comparisons

| Workload | Before | Before load | After | After load | Reduction / Parity |
|---|---:|---|---:|---|---|
| Quint witnesses & fault probes (P2, 31 jobs: 10 witnesses + 21 probes, alternating A/B/A/B) | `101.17 s` / `61.25 s` (mean **81.21 s**, 1 worker) | `31.92→18.62`, `20.05→12.75` | `34.29 s` / `25.07 s` (mean **29.68 s**, 3 workers) | `18.62→20.05`, `12.75→11.30` | **−63.5%** (gate ≥ 25% **PASS**); `31/31` positive violation checks |
| 22 Odin unit-test packages (T2, `core/*`, `dictfile`, `engine`, `model/*`, `cmd/*`, `tools/odin_scan`, `settings`) | **17.81 s** (22 serial builds) | `12.01 → 14.66` | **6.89 s** (6 pooled groups, 3 workers) | `36.64 → 35.92` | **−61.3%** at ~2.7× load; **103/103** test names identical |
| `mise run verify:packages` (P6, compiler-backed `deps.py` + `darwin_imports.py`) | **10.07 s** (32 serial calls) | `14.66 → 17.58` | **4.60–4.82 s** (34 pooled calls, 3 workers) | `34.69 → 36.64` / `43–52` | **−52% to −54%** at ~2.5× load; all 32 legacy matrix rows and 56 core sibling bans preserved |
| `mise run eval:dict ::: eval:typing` (P5, shared atomic `build:eval`) | 2 release builds | — | **22.28 s** (`build:eval` once: `13.48 s`; subsequent stamp skip: `70–285 ms`) | `36.84 → 35.30` | 1 evaluator compilation across `eval:dict`, `eval:typing`, `eval:context`, `eval:check`; atomic `os.replace` |

## Coverage Check Reuse (`I7-check-reuse`)

- **Date**: 2026-12-28
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Scope**: 9 core packages (`74/74` core procedures mapped, `0` exemptions, `91/91` mapped items passing, `74/74` obligations covered, `32/32` model actions, `270/272` = `99.26%` Quint branches, `19/19` witnesses, `213/215` = `99.07%` mutants killed, `74/74` procedures with a killed mutant; `6` Lean proof files and `7` Quint Apalache model checks: `request_spec`, `compose_spec`, `fix_check_spec`, `fix_reject_spec`, `fix_apply_spec(init_low/init_high/init_single)`).
- **Always-on checks**: Enumeration, extraction freshness, Lean axiom/`sorry`/attribute/theorem/obligation checks (`CheckAll.lean`, `12` modules / `4,062` declarations), Quint typechecking, witnesses (`19`), fault probes (`36`), and instrumented replay (`3` packages) run on every invocation.

| Scenario (`mise run coverage`) | Total | Load avg (1m/5m/15m, start → end) | Step 3 Lean compile | Step 4 Lean audit+thms | Step 5b Apalache | Step 5c–d witnesses+probes | Step 6 replay | Step 7 mutants | Reused checks |
|---|---:|---|---:|---:|---:|---:|---:|---:|---|
| Cold fill (empty check & mutant stores) | **1,570.97 s** | `33.37/30.22/28.95 → 41.65/30.79/28.31` | 272.31 s | 3.26 s | 587.66 s | 80.82 s | 27.02 s | 589.70 s | `0/6` Lean, `0/7` Quint |
| Nothing changed (heavy load) | **171.02 s** | `39.39/30.68/28.30 → 23.07/27.39/27.37` | 0.18 s | 3.54 s | 0.80 s | 115.21 s | 37.92 s | 0.41 s | `6/6` Lean, `7/7` Quint |
| **Nothing changed (load < 24 gate)** | **105.08 s** | `18.02/19.05/23.14 → 18.87/18.85/22.57` | **0.16 s** | **2.11 s** | **0.53 s** | **69.14 s** | **24.71 s** | **0.31 s** | **`6/6` Lean, `7/7` Quint** (gate ≤ 300 s **PASS**) |
| One changed Quint model (`specs/request_spec.qnt`) | **216.98 s** | `22.32/27.05/27.25 → 15.63/21.33/24.77` | 0.13 s | 1.98 s | 106.93 s | 62.22 s | 26.22 s | 11.70 s | `6/6` Lean, `6/7` Quint (`request_spec` ran in `106.41 s`) |
| One changed Lean proof (`proofs/TextProofs.lean`) | **147.76 s** | `14.31/20.86/24.56 → 19.59/19.38/23.31` | 22.36 s | 2.02 s | 0.49 s | 63.92 s | 23.06 s | 28.13 s | `5/6` Lean (`TextProofs.lean` ran), `7/7` Quint |

## Candidate Ownership & Collection (`I2-engine-candidates`: T1, T5)

- **Date**: 2026-12-28
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`), real `.raven/konbu.dict` (75.51 MB)
- **Parity**: `eval:dict` (`sets` & `gates`: `mozc` 218/307 = 71.01%, `names` 29/30, `mixed` 24/24, `short` 29/30; 0 reading/protected/`path_ok`/`feasible`/incremental mismatches) and `eval:typing` (`323/323` romaji rules, `50/50` exact rows, `287/7,026` = 4.08% non-final changed, `fuzz_100k` identical) are identical before and after.

### Allocations & Exact-Size Ownership (Size-Checking Allocator)

| Workload | Before allocs + resizes | Before / char key | Before wrong-size frees | After allocs + resizes | After / char key | After wrong-size frees | Outstanding |
|---|---:|---:|---:|---:|---:|---:|---:|
| `eval/typing.tsv` (50 rows, 1,888 char keys; key ops / total incl. setup) | `170,795` / `170,814` | **90.463** | 33,142 | `108,901` / `108,920` | **57.681** (**−36.2%**) | **0** | **0** |
| `segment_candidates("にほんご")` (10 candidates) | `61` | — | 7 | `46` (**−24.6%**) | — | **0** | **0** |
| Transliterations (all 7 helpers) | `7` | — | 4 | `7` | — | **0** | **0** |

### Alternating Timing Runs (3× A/B, Load Avg `22.76/33.05/34.66 → 21.82/32.68/34.52`)

| Benchmark | Round 1 (B → A) p50 | Round 2 (B → A) p50 | Round 3 (B → A) p50 | Mean p50 (B → A) | Mean p99 (B → A) |
|---|---:|---:|---:|---:|---:|
| Live typing replay (5× `eval/typing.tsv`, 9,440 keys/run) | `0.01054 → 0.00925 ms` | `0.00996 → 0.00887 ms` | `0.01083 → 0.01146 ms` | **0.01044 → 0.00986 ms** (**−5.6%**) | `0.11725 → 0.15775 ms` (mean/key `0.02514 → 0.02334 ms`, −7.2%) |
| `konbu-eval dict` (1,206 incremental keys/run) | `0.0181 → 0.0182 ms` | `0.0165 → 0.0150 ms` | `0.0160 → 0.0150 ms` | **0.0169 → 0.0161 ms** (**−4.7%**) | **0.2896 → 0.2299 ms** (**−20.6%**) |

## Fresh Mutation Verification (`L8-true-coverage`: LE2, LE4, LE7, LE10)

- **Date**: 2026-12-28
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Command**: `timeout -k 5 1200 mise run coverage` (legacy mutant cache ignored via `schema_version = 2`; all `215` counted mutants across all `9` core packages executed fresh with positive violation / proof-failure evidence and Lean functional-theorem dependency attribution)
- **Load average**: `31.05 / 38.80 / 36.65` at start → `28.61 / 38.43 / 40.41` at end (`1,181.99 s` total; Step 7 `1,031.26 s`; Step 4 Lean reflexivity & audit `5.71 s`)
- **Comparison with pre-S10a `169 / 170` baseline**:
  - Original 8 core packages (`dict`, `kana`, `lattice`, `rank`, `segs`, `text`, `compose`, `request`): **169 / 170** (`99.41%`, `0` equivalent) — identical to the earlier `169 / 170`, now established with positive evidence on every kill and zero crashed/false-kill credit. All `106 / 107` Lean kills directly break a declaration in the mapped functional theorem's transitive dependency cone (`functional_killed = true`), and all `50 / 50` mapped Lean theorems pass the elaborated tautology/reflexivity check.
  - All 9 core packages (including `core/fix`, added in `S10a-fix-core`): **213 / 215** (`99.07%`, `0` equivalent, `74 / 74` procedures with a killed mutant). The two survivors are `dict.find_value` (line 108, `0 -> 1`) and `fix.revert` (line 451, `drop s.ready = false`).
  - Quint branches reached in replay improved from `270 / 272` (`99.26%`) to **272 / 272 (`100.00%`)** (`compose` `102/102`, `fix` `120/120`, `request` `50/50`), with all `32 / 32` actions and `19 / 19` provenance-hardened witnesses passing.

| Package | Kind | Procs | Mapped Items | Obligations | Fresh Mutants Killed | Functional Kills (Lean) | Survivors |
|---|---|---:|---:|---:|---:|---:|---|
| `core/dict` | Lean | 8 | 13/13 | 8/8 | 21/22 | 21/21 | `dict.find_value:108` (`0 -> 1`) |
| `core/kana` | Lean | 5 | 7/7 | 5/5 | 15/15 | 15/15 | none |
| `core/lattice` | Lean | 9 | 11/11 | 9/9 | 26/26 | 26/26 | none |
| `core/rank` | Lean | 4 | 5/5 | 4/4 | 8/8 | 8/8 | none |
| `core/segs` | Lean | 5 | 5/5 | 5/5 | 15/15 | 15/15 | none |
| `core/text` | Lean | 7 | 9/9 | 7/7 | 21/21 | 21/21 | none |
| `core/compose` | Quint | 14 | 14/14 | 14/14 | 42/42 | — | none |
| `core/request` | Quint | 7 | 7/7 | 7/7 | 21/21 | — | none |
| **8-package subtotal** | — | **59** | **71/71** | **59/59** | **169/170 (99.41%)** | **106/106** | 1 (`dict.find_value`) |
| `core/fix` | Quint | 15 | 15/15 | 15/15 | 44/45 | — | `fix.revert:451` (`drop s.ready = false`) |
| **Total (9 packages)** | — | **74** | **91/91** | **74/74** | **213/215 (99.07%)** | **106/106** | 2 |

## Shared Display-Change Tracker & Decimal Footprint (`I4-worker-and-metrics`: M5, P4, P7, LE13)

- **Date**: 2026-12-28
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`), real `.raven/konbu.dict` (75.51 MB) and `zenz-v3.5-xsmall` (Metal)
- **Load average**: `14.01 / 13.47 / 17.04` (`eval:dict` & `eval:typing`), `13.88 / 13.47 / 17.00` (`eval:context`)
- **Commands**: `mise run eval:dict`, `mise run eval:typing`, `mise run eval:context`, plus `.raven/konbu-eval typing --trace-stability` and `.raven/konbu-eval context --verbose` to record every sample where the legacy segment-level count and the new character-level count differ.

### Display-Change Stability: Old (Segment-Level) vs New (Character-Level, P7 + LE13)

All three evaluations now share one tracker (`cmd/konbu-eval/stability.odin`) that compares displayed characters over spans aligned at common reading boundaries (and prefix-matches unaligned tails where a non-final segment later merged with the following segment) instead of requiring every earlier segment boundary to survive unchanged. The denominator (`non_final_chars_shown`) is unchanged on every corpus.

| Corpus | Shown chars | Old changed (legacy segment-level) | New changed (character-level) | Delta | Explained by boundary-only merges/splits (0 chars changed) | Explained by partial-segment changes (subset of chars changed) |
|---|---:|---:|---:|---:|---:|---:|
| `eval/typing.tsv` (50 rows, 1,888 keys, dict live) | 7,026 | **287** (4.08%) | **30** (0.43%) | −257 | **−241** (85 samples, 241 → 0) | **−16** (8 samples, 26 → 10) |
| `eval/mozc.tsv` (307 rows, 2,503 keys, dict live JIS, info) | 4,008 | **626** (15.62%) | **196** (4.89%) | −430 | **−359** (150 samples, 359 → 0) | **−71** (43 samples, 121 → 50) |
| `eval:context` model stability (20 sentences, 797 keys, 422 model reqs) | 2,647 | **69** (2.61%) | **21** (0.79%) | −48 | **−25** (11 samples, 25 → 0) | **−23** (9 samples, 34 → 11) |

Every single character of difference (`−257`, `−430`, `−48`) is accounted for by recorded display traces:

- **Boundary-only merges/splits (zero displayed character changes)**: The legacy matcher charged every character of a non-final segment whenever it later merged with a following particle/auxiliary/compound without changing any displayed character, e.g.:
  - `eval/typing.tsv`: `shown=[明日]` → `final=[明日は]` (old `2` → new `0`); `shown=[本当に|ありがとう]` & `shown=[本当に|ありがとうござい]` → `final=[本当に|ありがとうございます]` (old `5+8=13` → new `0`); `shown=[入力していると|、|途中から|自動的に|確定されていき]` → `final=[...|確定されていきますので]` (old `7` → new `0`).
  - `eval/mozc.tsv`: `shown=[ダックス]` & `shown=[ダックスフント]` → `final=[ダックスフントは]` (old `4+4+7=15` → new `0`); `shown=[それは|気に]` & `shown=[それは|気にしない]` → `final=[それは|気にしないほうが]` (old `2+5+5=12` → new `0`).
  - `eval:context`: `shown=[丁寧に|手紙を|書く]` → `final=[丁寧に|手紙を|書くことが]` (old `2` → new `0`); `shown=[体温]` → `final=[体温計で]` (old `2` → new `0`); `shown=[...|確定され]` → `final=[...|確定されます]` (old `4` → new `0`).
- **Partial-segment character changes (only the changed runes are counted)**: When only 1–2 characters of a multi-character segment changed, the legacy matcher charged the whole segment length, e.g.:
  - `eval/typing.tsv`: `shown=[...|9|時からは]` → `final=[...|9|時から|始まります]` (old `4` → new `1`, only `は` changed); `shown=[OSで|動くに]` → `final=[OSで|動く|日本語]` (old `3` → new `1`, only `に` changed); `shown=[...|発表|勝ち]` → `final=[...|発表が|近づき]` (old `4` → new `2`, `発表` unchanged).
  - `eval/mozc.tsv`: `shown=[わかり]` → `final=[分かりづらく]` (old `3` → new `1`, `かり` unchanged); `shown=[素材が|プラス値]` → `final=[素材が|プラスチックなので]` (old `4` → new `1`, `プラス` unchanged); `shown=[議論に|何色を]` → `final=[議論に|難色を示す]` (old `3` → new `1`, `色を` unchanged).
  - `eval:context`: `shown=[皮が]` → `final=[川が]` (old `2` → new `1`, `が` unchanged); `shown=[機会が]` → `final=[機械が]` (old `3` → new `1`, `機` and `が` unchanged); `shown=[週末に|高い山への]` → `final=[週末に|高い山へ|登る]` (old `5` → new `1`, `高い山へ` unchanged); `shown=[...|かえして]` → `final=[...|返して]` (old `4` → new `2`, `して` unchanged); `shown=[...|入力しているとと]` → `final=[...|入力していると|途中から]` (old `8` → new `1`, `入力していると` unchanged).

### Decimal Footprint Comparison (P4)

Footprint gates and targets in `cmd/konbu-eval/footprint.odin` now compare integer bytes directly against exact decimal limits (`60,000,000` / `40,000,000` B for dictionary; `160,000,000` / `110,000,000` B for default model), convert to decimal MB (`10^6` bytes) for display only, and fail the gate on unavailable metrics.

| Evaluation | Raw `ri_phys_footprint` / RSS | Old display (binary MiB) | New display (decimal MB) | Gate / Target |
|---|---:|---:|---:|---|
| `eval:dict` | `3,195,432 B` / `57,720,832 B` | `3.05 MB` / `55.05 MB` | **3.20 MB** / **57.72 MB** | `<= 60,000,000 B` (**PASS**) / `<= 40,000,000 B` (**met**) |
| `eval:context` | `34,570,960 B` / `66,895,872 B` | `32.97 MB` / `63.80 MB` | **34.57 MB** / **66.90 MB** | `<= 160,000,000 B` (**PASS**) / `<= 110,000,000 B` (**met**) |

## True Evaluation Re-Run (`L9-true-evaluation`: LE3, LE5, LE6, LE11, LE12)

- **Date**: 2026-12-28
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`), real `.raven/konbu.dict` (75.51 MB) and `zenz-v3.5-xsmall` (Metal)
- **Load average**: `8.95/8.15/9.01` (`eval:dict`), `7.54/7.87/8.89` (`eval:context`), `6.84/7.71/8.82` (`eval:check`)
- **Commands**: `mise run eval:dict`, `mise run eval:typing`, `mise run eval:context`, `mise run eval:check` (all `dataset_mode = "canonical"`, all `all_passed = true`)

| Evaluation & Metric | Earlier Recorded | `L9-true-evaluation` | Difference | Gate / Status |
|---|---:|---:|---|---|
| `eval:dict` accuracy (`mozc` / `names` / `mixed` / `short`) | `218/307` (71.01%) / `29/30` / `24/24` / `29/30` | **`218/307` (71.01%) / `29/30` / `24/24` / `29/30`** | unchanged (`0` diffs; strict canonical counts 307/30/24/30 enforced) | ≥ 70% (**PASS**) |
| `eval:dict` invariants (`reading` / `prot` / `path_ok` / `feasible` / `optimal_cert` / `inc`, 2,890 prefixes) | `0 / 0 / 0 / 0 / n/a / 0` | **`0 / 0 / 0 / 0 / 0 / 0`** | adds independent `optimal_cert` (LE5) & `r_ful.path_ok_failures` (LE6) on full + incremental | 0 (**PASS**) |
| `eval:dict` latency (1,206 keys) & `dictfile.open` | p50 `0.0161 ms`, p99 `0.2299 ms` (I2 at load `22–34`) | p50 **`0.0094 ms`**, p95 `0.0305 ms`, p99 **`0.0573 ms`**, open `0.310 ms` (load `8.95`) | −0.0067 ms p50, −0.1726 ms p99 (calmer machine; `Candidate_Output.path` adds negligible overhead) | p50 ≤ 0.5 ms (**PASS**); targets met |
| `eval:dict` footprint / RSS | `3.20 MB` (`3,195,432 B`) / `57.72 MB` | **`3.20 MB`** (`3,195,408 B`) / **`57.75 MB`** | −24 B footprint, +0.03 MB RSS | ≤ 60 MB (**PASS**); target met |
| `eval:typing` romaji / exact / stability / fuzz | `323/323`, `50/50`, `30/7,026` (0.43%), `mozc_live` `196/4,008` (4.89%), 100k fuzz PASS | **`323/323`**, **`50/50`**, **`30/7,026` (0.43%)**, **`196/4,008` (4.89%)**, 100k fuzz PASS | unchanged (`0` diffs; strict canonical counts 50/307 enforced) | ≤ 10% (**PASS**); target ≤ 5% met |
| `eval:context` accuracy (`mozc` / `context test` / gain / `broken`) | `83.71%` / `74.56%` / `+29.82 pts` / `6.42%` | **`83.71%`** / **`74.56%`** / **`+29.82 pts`** / **`6.42%`** | unchanged (`0.00 pts`; strict canonical counts 307/230 enforced) | all quality gates **PASS** |
| `eval:context` live vs classic (`eval/context.tsv`) | `230/230` (model scoring unchecked) | **`230/230` matched** (`scored_both=230`, `live_ok=518/518`, `classic_ok=518/518`, `incomplete=0`, `final_unscored=0`) | now requires real final-gen model scoring on both sides (LE3) | all rows (**PASS**) |
| `eval:context` model request latency (LE11) | `537` whole-op rows (`p50 2.55 ms`, `p95 5.44 ms`, `p99 6.97 ms`) | **`604` dispatched reqs** (`537` r1 + `67` r2; `0` dl / `0` fail / `0` dropped): **p50 `2.16 ms`**, **p95 `7.55 ms`**, p99 `12.33 ms`, mean `3.03 ms` | `+67` true round-2 requests now counted individually (`604` vs `537`); p50 −0.39 ms, p95 +2.11 ms | p50 ≤ 20 ms (**PASS**); targets met |
| `eval:context` whole-ranking op latency (LE11) | `537` rows (`p50 2.55 ms`, `p95 5.44 ms`, `p99 6.97 ms`) | **`537` ops**: **p50 `2.45 ms`**, **p95 `7.70 ms`**, p99 `14.26 ms`, mean `3.44 ms` | p50 −0.10 ms, p95 +2.26 ms, p99 +7.29 ms (reported separately with its own `<= 20 ms` gate) | p50 ≤ 20 ms (**PASS**) |
| `eval:context` footprint / RSS | `34.57 MB` (`34,570,960 B`) / `66.90 MB` | **`34.57 MB`** (`34,570,960 B`) / **`66.93 MB`** | `0 B` footprint, +0.03 MB RSS | ≤ 160 MB (**PASS**); target met |
| `eval:check` quality & completeness (`correct` 120 / `planted` 100) | FA `0.703/1k` (`test 1.397/1k`), `0` auto, planted `69.40%` (`test 67.14%`), 100% complete | FA **`0.703/1k`** (`test 1.397/1k`), **`0` auto**, planted **`69.40%`** (`test 67.14%`), 100% complete (`129/129`, `121/121`, `62/62`) | unchanged (`0` diffs; strict canonical counts 120/100 enforced) | all gates **PASS** |
| `eval:check` `doc_2000` & footprint / RSS | `383.14 ms`, `47.05 MB` / `75.86 MB` (L5 at load `35.11`) | **`428.75 ms`**, **`48.63 MB`** / **`78.86 MB`** (load `6.84`) | +45.61 ms (well below 5,000 ms target), +1.58 MB footprint | target ≤ 5,000 ms (**met**) |

## Controller Key-Event Benchmark & Model Worker Integration (`S08-context`)

- **Date**: 2026-12-29
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`bin/Konbu.app/Contents/MacOS/konbu --self-test --bench`, `mise run eval:keys` & `mise run eval:context`), real `.raven/konbu.dict` (75.51 MB) and `zenz-v3.5-xsmall` (Metal)
- **Load average**: `22.39/26.24/28.93` (`eval:keys`), `19.29/25.27/28.50` (`eval:context`)
- **Report paths**: `.raven/eval/keys.json` (merged into `.raven/eval/report.json` under `"keys"`), `.raven/eval/context.json`

| Metric | Measured | Gate | Target | Status |
|---|---:|---|---|---|
| Fake-client key event without model (4 × 300 = 1,200 keys) | p50 `0.0053 ms`, p95 `0.0325 ms`, p99 **`0.0454 ms`** | p99 ≤ 16 ms | p99 ≤ 8 ms | **PASS** (target **met**) |
| Fake-client key event with blocked model adapter (4 × 300 = 1,200 keys, alternating runs) | p50 **`0.0055 ms`**, p95 `0.0390 ms`, p99 **`0.0543 ms`** | p99 ≤ 16 ms; p50 ≤ `max(1.25×, +0.5 ms)` = `0.5053 ms` | p99 ≤ 8 ms | **PASS** (target **met**) |
| Keys finished while adapter remained blocked (released only after key 300) | **`300/300`** on every run | all 300 | all 300 | **PASS** |
| Final document text vs dictionary-only & `path_ok` failures | exact match, **`0`** failures | exact match, 0 | exact match, 0 | **PASS** |
| Controller process footprint / RSS without model (after > 1,000 keys) | **`8.27 MB`** (`8,274,664 B`) / `66.67 MB` (`66,666,496 B`) | ≤ 60 MB | ≤ 40 MB | **PASS** (target **met**) |
| Controller process footprint / RSS with `zenz-v3.5-xsmall` (after > 1,000 keys) | **`37.72 MB`** (`37,716,832 B`) / `70.84 MB` (`70,844,416 B`) | ≤ 160 MB | ≤ 110 MB | **PASS** (target **met**) |
| `eval:context` (`mozc` / `context test` / gain / live=classic / stability) | `83.71%` / `74.56%` / `+29.82 pts` / `230/230` / `0.79%` | ≥ 79% / ≥ 60% / ≥ +15 pts / all / ≤ 10% | ≥ 82% / ≥ 70% / ≥ +25 pts / all / ≤ 5% | **PASS** (targets **met**; `mozc` broken `6.42%` vs ≤ 3% target missed) |
| `eval:context` request latency (604 reqs) & footprint / RSS | p50 `2.404 ms`, p95 `5.586 ms`; `35.54 MB` / `67.98 MB` | p50 ≤ 20 ms; ≤ 160 MB | p50 ≤ 8 ms, p95 ≤ 25 ms; ≤ 110 MB | **PASS** (targets **met**) |

## Alternating Dual-Workload Model Benchmark (`I5-model-tools`: M1, M3, M4)

- **Date**: 2026-12-29
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`), checked backend open rejecting any silent fallback (`M1`)
- **Command**: `mise run model:bench all` (`konbu-model bench` over all models from `models/models.json`, alternating order `metal -> metal+keep_awake -> accelerate -> accelerate -> metal+keep_awake -> metal -> plain` across 2 alternating repetitions per workload)
- **Workloads (identical shape verified on both `zenz-v3.5-xsmall` and `nagamochi-v1-stage2`)**:
  - **`legacy_27`** (retained original 27 requests, 4 bursts, 16 candidates/key): `prompt_tokens` min/p50/p95/max = `7 / 37 / 61 / 62`, `eval_prompt_rows` = `4 / 4 / 39 / 53`, `trie_nodes` = `46 / 49 / 55 / 55`, `trie_depth` = `6 / 7 / 9 / 9`.
  - **`typing_replay`** (fixed 28-request real first-round workload from `eval/typing.tsv` + `.raven/konbu.dict` in `models/bench_typing_workload.json`, 4 consecutive bursts, 16 candidates/key): `prompt_tokens` min/p50/p95/max = `9 / 18 / 57 / 58`, `eval_prompt_rows` = `4 / 4 / 21 / 50`, `trie_nodes` = `28 / 73 / 136 / 137` (`>= 91`), `trie_depth` = `3 / 11 / 29 / 30` (`>= 24`).
- **GPU energy note**: Per-process GPU energy is unavailable without administrator rights; `task_gpu_utilisation` (`0.0 ms/1k` unprivileged) and Metal command-buffer GPU time (`cbGPU`) stand for it per design 8.6.
- **Load average**: Run A (`25.30/26.61/30.37` → `47.55/32.80/31.19` for `zenz`, `47.55/32.80/31.19` → `36.73/31.80/31.28` for `nagamochi`); Run B (`21.27/28.36/30.03` → `32.23/28.29/29.27` for `zenz`, `32.23/28.29/29.27` → `46.23/39.14/34.31` for `nagamochi`, total `786.31 s`).

### `zenz-v3.5-xsmall` (`typing_replay` vs `legacy_27`, alternating 2 reps)

| Workload & Run | Backend | Cold p50 | Warm p50 / p95 | 2 s / 10 s idle | 60 ms p50 / p95 | 120 ms (idle incl.) p50 / p95 | 200 ms p50 / p95 | CPU energy (mJ/1k) | Metal CB GPU (ms/1k) | Foot (MB) | CBs (120ms) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `legacy_27` (Run B) | **Metal** | 12.85 | 4.59 / 6.66 | 7.79 / 8.78 | 5.59 / 13.21 | **5.58 / 9.21** | 5.39 / 9.86 | 692.3 | 4,837.7 | 49.5 | 54 |
| `legacy_27` (Run B) | Metal + keep-awake | 19.60 | 3.87 / 5.99 | 4.83 / 8.13 | 4.07 / 7.35 | 5.28 / 8.79 | 5.39 / 7.06 | 1,000.9 | 4,678.6 | 47.3 | 457 |
| `legacy_27` (Run B) | Accelerate | 24.16 | 12.85 / 46.59 | 6.25 / 9.07 | 13.95 / 22.79 | 15.27 / 27.07 | 15.91 / 22.40 | 32,630.6 | 0.0 | 21.3 | 0 |
| `legacy_27` (Run B) | Plain Odin | 68.36 | 28.98 / 43.41 | 20.53 / 17.73 | 29.06 / 55.40 | 34.77 / 57.38 | 43.12 / 68.99 | 143,850.3 | 0.0 | 19.2 | 0 |
| `typing_replay` (Run A) | **Metal** | 13.22 | 5.05 / 7.57 | 6.28 / 5.92 | 6.91 / 12.13 | **7.07 / 10.73** | 6.02 / 20.28 | 799.4 | 5,892.6 | 35.0 | 56 |
| `typing_replay` (Run A) | Metal + keep-awake | 12.89 | 4.79 / 7.15 | 6.19 / 5.96 | 6.10 / 10.53 | 7.28 / 12.00 | 6.49 / 15.47 | 1,241.5 | 5,862.3 | 41.0 | 466 |
| `typing_replay` (Run A) | Accelerate | 18.74 | 17.69 / 177.79 | 6.27 / 5.24 | 22.48 / 62.80 | 26.95 / 52.73 | 19.56 / 32.75 | 39,080.4 | 0.0 | 18.4 | 0 |
| `typing_replay` (Run A) | Plain Odin | 48.03 | 78.26 / 351.87 | 17.68 / 14.39 | 104.71 / 244.18 | 84.42 / 398.22 | 150.69 / 414.35 | 184,587.9 | 0.0 | 18.4 | 0 |
| `typing_replay` (Run B) | **Metal** | 12.85 | 3.27 / 8.83 | 7.79 / 8.78 | 7.14 / 20.10 | **7.01 / 15.04** | 5.96 / 9.11 | 881.5 | 5,791.3 | 46.2 | 56 |
| `typing_replay` (Run B) | Metal + keep-awake | 19.60 | 4.75 / 8.72 | 4.83 / 8.13 | 5.74 / 11.13 | 7.28 / 11.19 | 5.74 / 13.43 | 1,159.5 | 6,017.6 | 50.5 | 478 |
| `typing_replay` (Run B) | Accelerate | 24.16 | 25.09 / 257.30 | 6.25 / 9.07 | 21.60 / 123.95 | 25.74 / 107.61 | 14.99 / 29.72 | 39,868.5 | 0.0 | 23.7 | 0 |
| `typing_replay` (Run B) | Plain Odin | 68.36 | 117.11 / 360.89 | 20.53 / 17.73 | 142.44 / 340.56 | 70.04 / 211.04 | 48.18 / 105.88 | 203,829.6 | 0.0 | 10.3 | 0 |

### `nagamochi-v1-stage2` (`typing_replay` vs `legacy_27`, alternating 2 reps)

| Workload & Run | Backend | Cold p50 | Warm p50 / p95 | 2 s / 10 s idle | 60 ms p50 / p95 | 120 ms (idle incl.) p50 / p95 | 200 ms p50 / p95 | CPU energy (mJ/1k) | Metal CB GPU (ms/1k) | Foot (MB) | CBs (120ms) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `legacy_27` (Run B) | **Metal** | 51.70 | 14.09 / 17.23 | 17.64 / 25.25 | 17.79 / 26.56 | **20.51 / 30.03** | 21.73 / 34.40 | 1,850.3 | 18,434.5 | 116.8 | 54 |
| `legacy_27` (Run B) | Metal + keep-awake | 40.13 | 13.85 / 17.24 | 25.74 / 28.43 | 15.79 / 24.37 | 21.25 / 34.85 | 21.60 / 33.93 | 2,013.6 | 20,020.1 | 116.9 | 471 |
| `legacy_27` (Run B) | Accelerate | 141.79 | 101.42 / 227.65 | 59.04 / 55.07 | 193.18 / 353.17 | 191.82 / 369.97 | 238.33 / 373.41 | 216,688.8 | 0.0 | 58.6 | 0 |
| `legacy_27` (Run B) | Plain Odin | 1,895.76 | 1,793.63 / 2,063.69 | 2,688.98 / 2,092.24 | 2,563.38 / 4,122.74 | 3,304.70 / 8,520.08 | 4,640.18 / 5,412.44 | 4,495,451.9 | 0.0 | 36.7 | 0 |
| `typing_replay` (Run A) | **Metal** | 47.06 | 16.89 / 27.35 | 23.92 / 24.78 | 19.66 / 34.27 | **24.63 / 41.23** | 21.72 / 33.26 | 2,102.3 | 24,436.0 | 96.4 | 56 |
| `typing_replay` (Run A) | Metal + keep-awake | 40.51 | 15.21 / 25.49 | 23.75 / 24.27 | 19.94 / 37.08 | 25.12 / 42.10 | 22.42 / 56.73 | 2,131.3 | 24,221.3 | 108.1 | 473 |
| `typing_replay` (Run A) | Accelerate | 385.08 | 86.90 / 262.80 | 31.00 / 51.66 | 113.67 / 238.57 | 93.69 / 384.70 | 66.91 / 229.72 | 326,255.8 | 0.0 | 44.3 | 0 |
| `typing_replay` (Run A) | Plain Odin | 2,029.88 | 2,191.05 / 8,862.64 | 969.48 / 3,323.35 | 1,648.45 / 5,253.89 | 2,466.69 / 7,106.00 | 1,466.95 / 2,420.73 | 5,587,674.6 | 0.0 | 36.4 | 0 |
| `typing_replay` (Run B) | **Metal** | 51.70 | 17.74 / 29.76 | 17.64 / 25.25 | 19.25 / 38.13 | **24.28 / 42.07** | 21.58 / 37.01 | 1,963.7 | 23,197.5 | 111.5 | 56 |
| `typing_replay` (Run B) | Metal + keep-awake | 40.13 | 15.96 / 28.86 | 25.74 / 28.43 | 17.57 / 34.95 | 26.36 / 42.83 | 21.84 / 48.56 | 2,477.3 | 24,660.7 | 111.5 | 464 |
| `typing_replay` (Run B) | Accelerate | 141.79 | 173.12 / 370.77 | 59.04 / 55.07 | 83.36 / 150.93 | 151.34 / 656.04 | 206.67 / 351.05 | 302,639.3 | 0.0 | 47.7 | 0 |
| `typing_replay` (Run B) | Plain Odin | 1,895.76 | 2,477.44 / 11,080.70 | 2,688.98 / 2,092.24 | 3,346.67 / 11,603.07 | 5,372.57 / 17,882.70 | 3,184.32 / 6,105.77 | 5,932,584.1 | 0.0 | 44.0 | 0 |

### Backend Decisions Under Representative Typing Tries (Design 8.6)

- **`zenz-v3.5-xsmall`: UNCHANGED — `metal`, `keep_awake_ship = false`.** On the deeper `typing_replay` workload (p95 depth 29, max depth 30, max 137 trie nodes), Metal widens its lead over Accelerate to **4.9×–9.6× lower 120 ms p95** (`10.73–15.04 ms` vs `52.73–107.61 ms`) with **45×–49× lower CPU energy** (`799–882 mJ/1k` vs `39.1–39.9 J/1k`), `weights_zero_copy = true`, `open_cbs = 0`, and `1` CB per request. Keep-awake does not reproducibly improve p95 by ≥ 20%: Run A on `typing_replay` was worse with keep-awake (`12.00 ms` vs `10.73 ms`, `+11.8%`), `legacy_27` in Run B showed only `-4.6%` (`8.79 ms` vs `9.21 ms`), and while Run B's `typing_replay` hit a load-32 tail spike on Metal (`15.04 ms` vs `11.19 ms`), Metal's median p50 (`7.01–7.07 ms` vs `7.28 ms`) and Metal CB GPU time (`5,791–5,893 ms/1k` vs `5,862–6,018 ms/1k`) were faster without keep-awake while avoiding ~415 extra empty CBs and +32–55% CPU energy.
- **`nagamochi-v1-stage2`: UNCHANGED — `metal`, `keep_awake_ship = false`.** Even with deeper real tries (24–30 depth = 288–360 WKV dispatches per single command buffer), Metal achieves **9.3×–15.6× lower 120 ms p95** than Accelerate (`41.23–42.07 ms` vs `384.70–656.04 ms`) with **154×–155× lower CPU energy** (`1.96–2.10 J/1k` vs `302.6–326.3 J/1k`), `weights_zero_copy = true`, `open_cbs = 0`, and `1` CB per request. Keep-awake was slightly worse on every `typing_replay` and `legacy_27` run (`42.10–42.83 ms` vs `41.23–42.07 ms`) while adding ~410 extra empty CBs per 56 keys.

## Packed Dictionary File v3 (`G4a-packed-dictionary`)

- **Date**: 2026-12-29
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`)
- **File size (`konbu.dict`)**:
  - Before (v1): **`75,513,856` bytes** (`75.51 MB` / `72.02 MiB`)
  - After (v3): **`22,151,168` bytes** (`22.15 MB` / `21.12 MiB`, **−70.7%** / **−53.36 MB**), deterministic across repeated builds (`konbu.dict == konbu.dict.check`), `konbu-dict verify` & `check-source` ok (all `1,281,963` entries, `2,672 × 2,672` connections & segmenter, `323` romaji rules).
- **Exact lossless parity**: `0` diffs across all `8,510` candidate/cost/segment output lines covering all `506` unique readings in `eval/` (`mozc.tsv`, `names.tsv`, `mixed.tsv`, `short.tsv`, `context.tsv`), identical `eval:dict` sets (`mozc` `218/307 = 71.01%`, `names` `29/30`, `mixed` `24/24`, `short` `29/30`, `0` invariant errors), identical `eval:typing` (`323/323` romaji rules, `50/50` exact, `30/7,026 = 0.43%`, `fuzz 100k` passed), identical `eval:context` (`83.71%` mozc, `74.56%` context test, `230/230` live vs classic, `0.79%` stability), and identical `eval:check` (`0.703/1k` FA, `0` auto, `69.40%` planted, `100%` complete).

### Alternating Before vs After Dictionary Timing & Memory (`konbu-eval dict`, 4× A/B)

- **Load average**: `36.80 / 41.79 / 46.40` (shared machine with concurrent lanes)
- **Workload**: 1,206 incremental keys across `eval/` per run (`before` = v1 `konbu-eval` + v1 `konbu.dict`; `after` = v3 `konbu-eval` + v3 `konbu.dict`)

| Round | v1 `open` | v3 `open` | v1 p50 / p95 / p99 (ms) | v3 p50 / p95 / p99 (ms) | v1 Footprint / RSS | v3 Footprint / RSS |
|---|---:|---:|---:|---:|---:|---:|
| 1 | 0.365 ms | 1.558 ms | 0.0209 / 0.0622 / 0.1008 | 0.0246 / 0.0702 / 0.1326 | 3.26 MB / 57.80 MB | 3.52 MB / 25.67 MB |
| 2 | 0.346 ms | 0.722 ms | 0.0152 / 0.0647 / 0.1279 | 0.0232 / 0.0570 / 0.1026 | 3.24 MB / 57.80 MB | 3.54 MB / 25.69 MB |
| 3 | 0.397 ms | 1.330 ms | 0.0135 / 0.0390 / 0.0767 | 0.0341 / 0.0928 / 0.1602 | 3.21 MB / 57.77 MB | 3.52 MB / 25.67 MB |
| 4 | 0.400 ms | 0.767 ms | 0.0147 / 0.0433 / 0.0805 | 0.0222 / 0.0604 / 0.1071 | 3.21 MB / 57.77 MB | 3.51 MB / 25.66 MB |
| **Mean** | **0.377 ms** | **1.094 ms** | **0.0161 / 0.0523 / 0.0965** | **0.0260 / 0.0701 / 0.1256** | **3.23 MB / 57.79 MB** | **3.52 MB / 25.67 MB** |
| **Median** | **0.381 ms** | **1.048 ms** | **0.0149 / 0.0527 / 0.0907** | **0.0239 / 0.0653 / 0.1198** | **3.23 MB / 57.79 MB** | **3.52 MB / 25.67 MB** |

### End-to-End Evaluation & Controller Memory Impact (v3 `konbu.dict`, Load `39.0–46.8`)

| Command | Latency / Quality Summary | Footprint (`ri_phys_footprint`) | Resident Size (`rss`) vs v1 | Status |
|---|---|---:|---:|---|
| `mise run eval:dict` | `mozc 71.01%`, p50 `0.0235 ms`, p95 `0.0560 ms`, p99 `0.0994 ms`, open `1.108 ms` | **3.51 MB** (`3,506,680 B`) | **25.66 MB** (was `57.80 MB`, **−55.6%**) | **PASS** (all targets met) |
| `mise run eval:typing` | `323/323` romaji, `50/50` exact, `30/7,026` (`0.43%`), `100k` fuzz passed | — | — | **PASS** (identical) |
| `mise run eval:context` | `mozc 83.71%`, `context test 74.56%`, `230/230` live=classic, req p50 `3.282 ms` / p95 `5.692 ms` | **35.37 MB** (`35,373,776 B`) | **35.14 MB** (was `66.93 MB`, **−47.5%**) | **PASS** |
| `mise run eval:check` | FA `0.703/1k`, `0` auto, planted `69.40%`, `doc_2000 417.55 ms`, 100% complete | **49.14 MB** | **37.90 MB** (was `78.86 MB`, **−51.9%**) | **PASS** |
| `mise run eval:keys` | no-model p50 `0.0088 ms` / p99 `0.1207 ms`; blocked p50 `0.0089 ms` / p99 `0.1266 ms`; `300/300` | **8.34 MB** (no model) / **37.68 MB** (with zenz) | **47.53 MB** / **51.64 MB** (was `66.67` / `70.84 MB`, **−28.7% / −27.1%**) | **PASS** (all targets met) |

## `genmai-90M` & `genmai-310M` Whole-Request Backend Comparison & Parity (`G1-genmai-engine`)

- **Date**: 2026-12-29
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`), checked backend open rejecting silent fallback (`M1`)
- **Engine**: Unified GPT-2 engine (`model/gpt2` + `model/gpt2/metal`) running both `genmai-90M` (12 layers, 768 dim, 12 heads, `konbu.weights` 101.61 MB `Q8_G64`) and `genmai-310M` (24 layers, 1,024 dim, 16 heads, `konbu.weights` 336.23 MB `Q8_G64`)
- **Workloads**: Same dual workloads (`legacy_27` 27 requests, 4 bursts; `typing_replay` 28 requests, 4 bursts, 16 candidates/key) through the I5 adapter table (`konbu-model bench`):
  - `legacy_27` shape: `prompt_tokens` `8 / 28 / 44 / 45`, `eval_prompt_rows` `4 / 4 / 24 / 35`, `trie_nodes` `46 / 49 / 55 / 55`, `trie_depth` `6 / 7 / 9 / 9`.
  - `typing_replay` shape: `prompt_tokens` `10 / 19 / 58 / 59`, `eval_prompt_rows` `4 / 4 / 21 / 50`, `trie_nodes` `28 / 73 / 136 / 137` (`>= 91`), `trie_depth` `3 / 11 / 29 / 30` (`>= 24`).
- **Zero-copy mmap & command buffers**: `MTLDevice.newBufferWithBytesNoCopy` succeeded directly on read-only `PROT_READ, MAP_PRIVATE` file mappings for both `genmai-90M` and `genmai-310M` (`weights_zero_copy = true`, `open_cbs = 0`, `2` CBs per whole request: KKC + causal Bayes Self-LM).
- **Load average**: `genmai-90M` (`43.23/49.29/48.88` → `53.98/45.38/46.23`, 600.18 s); `genmai-310M` (`49.28/41.79/43.57` → `37.55/36.66/38.15`, 800.88 s). Shared-machine CPU contention inflates Accelerate/Plain latencies more than Metal.
- **GPU energy note**: Per-process GPU energy is unavailable without administrator rights; `task_gpu_utilisation` (`0.0 ms/1k` unprivileged) and Metal command-buffer GPU time (`cbGPU`) stand for it per design 8.6.

### `genmai-90M` Whole-Request Latency & Resource Use (`.raven/bench/genmai-90M.json`)

| Workload | Backend | Cold p50 | Warm p50 / p95 | 2 s / 10 s idle | 60 ms p50 / p95 | 120 ms (idle incl.) p50 / p95 | 200 ms p50 / p95 | CPU energy (mJ/1k) | Metal CB GPU (ms/1k) | Foot (MB) | CBs (120ms) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `legacy_27` | **Metal** | 34.38 | 20.68 / 29.80 | 21.72 / 27.94 | 20.60 / 31.45 | **28.82 / 45.74** | 20.81 / 36.81 | 1,539.7 | 26,869.9 | 116.8 | 108 |
| `legacy_27` | Metal + keep-awake | 41.39 | 20.30 / 25.56 | 15.63 / 33.31 | 22.41 / 31.63 | 28.12 / 47.44 | 21.89 / 39.11 | 1,889.1 | 26,771.2 | 116.7 | 513 |
| `legacy_27` | Accelerate | 761.98 | 522.54 / 945.66 | 109.85 / 321.25 | 514.18 / 943.53 | 501.31 / 972.69 | 153.15 / 369.91 | 573,147.9 | 0.0 | 80.2 | 0 |
| `legacy_27` | Plain Odin | 4,139.59 | 4,406.48 / 9,837.52 | 2,184.87 / 3,202.71 | 6,532.75 / 8,021.96 | 7,084.57 / 10,533.12 | 1,366.58 / 4,284.64 | 10,182,581.7 | 0.0 | 71.1 | 0 |
| `typing_replay` | **Metal** | 34.38 | 12.47 / 26.03 | 21.72 / 27.94 | 15.15 / 33.55 | **19.76 / 28.53** | 20.29 / 27.71 | 1,079.9 | 18,249.0 | 109.8 | 112 |
| `typing_replay` | Metal + keep-awake | 41.39 | 15.54 / 29.53 | 15.63 / 33.31 | 14.87 / 25.21 | 16.50 / 28.12 | 20.89 / 35.34 | 1,537.9 | 16,875.4 | 109.9 | 536 |
| `typing_replay` | Accelerate | 761.98 | 133.57 / 288.54 | 109.85 / 321.25 | 104.32 / 208.99 | 187.80 / 686.44 | 158.12 / 237.73 | 279,335.2 | 0.0 | 57.0 | 0 |
| `typing_replay` | Plain Odin | 4,139.59 | 4,893.23 / 12,133.59 | 2,184.87 / 3,202.71 | 3,122.53 / 5,385.23 | 3,027.35 / 12,460.09 | 2,148.77 / 3,107.76 | 4,349,640.7 | 0.0 | 48.3 | 0 |

### `genmai-310M` Whole-Request Latency & Resource Use (`.raven/bench/genmai-310M.json`)

| Workload | Backend | Cold p50 | Warm p50 / p95 | 2 s / 10 s idle | 60 ms p50 / p95 | 120 ms (idle incl.) p50 / p95 | 200 ms p50 / p95 | CPU energy (mJ/1k) | Metal CB GPU (ms/1k) | Foot (MB) | CBs (120ms) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `legacy_27` | **Metal** | 81.28 | 61.65 / 78.95 | 35.21 / 28.74 | 62.09 / 78.96 | **62.42 / 93.28** | 53.22 / 73.77 | 3,415.7 | 55,701.6 | 194.1 | 108 |
| `legacy_27` | Metal + keep-awake | 68.55 | 61.19 / 79.86 | 30.72 / 30.85 | 63.34 / 83.70 | 61.76 / 93.79 | 52.00 / 67.36 | 3,665.2 | 56,201.8 | 194.2 | 509 |
| `legacy_27` | Accelerate | 914.30 | 829.02 / 1,644.71 | 248.49 / 256.80 | 1,205.51 / 2,102.18 | 844.55 / 1,917.89 | 498.74 / 1,110.81 | 2,270,670.9 | 0.0 | 103.6 | 0 |
| `legacy_27` | Plain Odin | 1,917.95 | 2,218.75 / 19,388.34 | 10,181.32 / 4,349.18 | 2,672.56 / 17,263.88 | 9,473.83 / 19,771.39 | 2,456.88 / 7,397.80 | 41,143,323.2 | 0.0 | 134.5 | 0 |
| `typing_replay` | **Metal** | 81.28 | 34.16 / 51.38 | 35.21 / 28.74 | 35.64 / 60.21 | **40.65 / 71.79** | 37.02 / 81.90 | 3,082.4 | 39,188.2 | 177.8 | 112 |
| `typing_replay` | Metal + keep-awake | 68.55 | 35.59 / 55.07 | 30.72 / 30.85 | 37.54 / 56.14 | 42.38 / 64.73 | 37.29 / 76.79 | 4,123.9 | 39,632.5 | 193.8 | 529 |
| `typing_replay` | Accelerate | 914.30 | 707.08 / 1,991.56 | 248.49 / 256.80 | 763.50 / 2,347.38 | 964.83 / 2,949.28 | 1,181.41 / 2,073.01 | 1,505,406.9 | 0.0 | 113.3 | 0 |
| `typing_replay` | Plain Odin | 1,917.95 | 2,187.18 / 15,528.58 | 10,181.32 / 4,349.18 | 2,826.36 / 12,489.61 | 10,806.44 / 18,699.28 | 3,369.24 / 3,374.93 | 27,745,205.5 | 0.0 | 70.6 | 0 |

### Full-Precision Reference Parity (200 prompts, `mise run model:parity all`, against `scripts/gpt2_ref.py` + `tokenizer.json`)

| Model | Comparison | Max logit diff | Recorded tolerance | Cap | Token / Argmax / Non-finite mismatches |
|---|---|---:|---:|---:|---:|
| `genmai-90M` (FP32 → local `Q8_G64`) | `ref vs acc_fresh` / `acc_reuse` | `1.664e-01` | `3.330e-01` | `0.35` | `0 / 0 / 0` |
| `genmai-90M` | `ref vs plain_fresh` / `plain_reuse` | `1.664e-01` | `3.330e-01` | `0.35` | `0 / 0 / 0` |
| `genmai-90M` | `ref vs metal_fresh` / `metal_reuse` | `1.664e-01` | `3.330e-01` | `0.35` | `0 / 0 / 0` |
| `genmai-90M` | `acc_fresh vs plain_fresh` | `3.395e-04` | `6.800e-04` | `0.35` | `0 / 0 / 0` |
| `genmai-90M` | `acc_fresh vs metal_fresh` | `3.886e-04` | `7.800e-04` | `0.35` | `0 / 0 / 0` |
| `genmai-90M` | `acc_fresh vs acc_reuse` / `metal_fresh vs reuse` | `6.509e-05` / `2.243e-04` | `1.310e-04` / `4.500e-04` | `0.35` | `0 / 0 / 0` |
| `genmai-90M` | `tokenizer_chars` (5,398 vocab + 18 OOV) | — | — | — | `0` mismatches |
| `genmai-310M` (published `Q8_G64`) | `ref vs acc_fresh` / `acc_reuse` | `4.416e-04` / `4.141e-04` | `8.840e-04` | `0.05` | `0 / 0 / 0` |
| `genmai-310M` | `ref vs plain_fresh` / `plain_reuse` | `5.007e-04` | `1.002e-03` | `0.05` | `0 / 0 / 0` |
| `genmai-310M` | `ref vs metal_fresh` / `metal_reuse` | `4.139e-04` / `4.411e-04` | `8.830e-04` | `0.05` | `0 / 0 / 0` |
| `genmai-310M` | `acc_fresh vs plain_fresh` | `3.090e-04` | `6.180e-04` | `0.05` | `0 / 0 / 0` |
| `genmai-310M` | `acc_fresh vs metal_fresh` | `3.116e-04` | `6.240e-04` | `0.05` | `0 / 0 / 0` |
| `genmai-310M` | `acc_fresh vs acc_reuse` / `metal_fresh vs reuse` | `6.485e-05` / `1.923e-04` | `1.300e-04` / `3.850e-04` | `0.05` | `0 / 0 / 0` |
| `genmai-310M` | `tokenizer_chars` (5,398 vocab + 18 OOV) | — | — | — | `0` mismatches |

Additionally verified in `mise run model:conformance all`:
- `genmai-90M`: 16-candidate Plain vs Accelerate `1.45e-4`, Metal vs Accelerate `2.75e-4` (`cbs=2`), right-context Metal vs CPU `2.10e-5`, 5-beam generation Metal vs CPU identical 5/5 surfaces (`top1="京都で働く"`, `beam_diff=9.54e-5`).
- `genmai-310M`: 16-candidate Plain vs Accelerate `2.52e-4`, Metal vs Accelerate `5.87e-4` (`cbs=2`), right-context Metal vs CPU `1.81e-5`, 5-beam generation Metal vs CPU identical 5/5 surfaces (`top1="京都で働く"`, `beam_diff=8.11e-5`).
- `zenz-v3.5-xsmall` and `nagamochi-v1-stage2`: all parity max diffs unchanged (`zenz` CPU `1.108e-4`, Metal `6.580e-5`; `nagamochi` CPU `4.578e-5`, Metal `6.390e-5`, `0` mismatches).

### Backend Decision for `model/gpt2` (Rule of design 8.6)

- **Default backend for `genmai-90M` and `genmai-310M`: `metal`** (`DEFAULT_ADAPTER_BACKEND :: "metal"` in `model/gpt2/matmul_darwin.odin`, `SELECTED_DEFAULT_BACKEND :: "metal"` in `model/gpt2/metal/metal_darwin.odin`). On `typing_replay` 120 ms p95, Metal achieves **24.1× lower p95** than Accelerate on `genmai-90M` (`28.53 ms` vs `686.44 ms`, 259× lower CPU energy) and **41.1× lower p95** on `genmai-310M` (`71.79 ms` vs `2,949.28 ms`, 488× lower CPU energy), with `weights_zero_copy = true`, `open_cbs = 0`, and `2` CBs per request.
- **Keep-awake: NOT shipped** (`KEEP_AWAKE_DEFAULT :: false`, `KEEP_AWAKE_SHIPPED :: false`). Keep-awake improved `typing_replay` 120 ms p95 by only `1.4%` on `genmai-90M` (`28.12 ms` vs `28.53 ms`) and `9.8%` on `genmai-310M` (`64.73 ms` vs `71.79 ms`), was worse on both `legacy_27` runs (`47.44` vs `45.74 ms`; `93.79` vs `93.28 ms`), and failed the `>= 20%` p95 improvement rule while adding ~415 empty CBs and +34–42% CPU energy.
- **CPU fallback**: `model/gpt2` (Accelerate + plain Odin) stays linked in all builds (`verify:packages` enforces `model/gpt2/metal` requires `model/gpt2`), and `model/gpt2/metal` automatically falls back to CPU Accelerate if no Metal device is present or if shader/pipeline creation fails.

## Verified Conversion, Long-Text Equivalence & Stamped `konbu-model` Build (`G2-verified-conversion`)

- **Date**: 2026-12-29
- **Machine**: Apple M6 (arm64, 32 GB unified memory, 12-core GPU), macOS 27.0 (26A425)
- **Build**: `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`), real `.raven/konbu.dict` (22.15 MB v3)
- **No external benchmark data**: No row, word, or constant was taken from or chosen by AJIMEE-Bench or AFH-400; neither was opened.

### Tune-Half Sweep (`genmai-90M`, Tune Halves Only, `lm_weight = 10`, `beam_dict_penalty = 1500`)

Command: `.raven/konbu-eval context --dict .raven/konbu.dict --model-dir .raven/models/genmai-90M --adapter gpt2 --eval-dir eval --tune-sweep`

| `lm_w` | `dict_w` | `ctx_w` | `beam_p` | `mozc` tune (152) | `context` tune (116) | `context` tune right (36) | `mozc` broken | `context` broken |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 10 | 4 | 0 | 1500 | 89.47% | 97.41% | 100.00% | 6/108 | 0/49 |
| 10 | 4 | 2 | 1500 | 89.47% | 94.83% | 100.00% | 6/108 | 0/49 |
| 10 | 4 | 4 | 1500 | 89.47% | 92.24% | 97.22% | 6/108 | 0/49 |
| 10 | 6 | 0 | 1500 | 90.79% | 97.41% | 100.00% | 4/108 | 0/49 |
| 10 | 6 | 2 | 1500 | 90.79% | 94.83% | 100.00% | 4/108 | 0/49 |
| 10 | 6 | 4 | 1500 | 90.79% | 92.24% | 97.22% | 4/108 | 0/49 |
| 10 | 6 | 6 | 1500 | 90.79% | 90.52% | 94.44% | 4/108 | 0/49 |
| **10** | **7** (default) | **0** (default) | **1500** | **90.79%** | **97.41%** | **100.00%** | **4/108** | **0/49** |
| 10 | 8 | 0 | 1500 | 90.13% | 97.41% | 100.00% | 4/108 | 0/49 |
| 10 | 8 | 2 | 1500 | 90.13% | 94.83% | 100.00% | 4/108 | 0/49 |
| 10 | 8 | 4 | 1500 | 90.13% | 92.24% | 97.22% | 4/108 | 0/49 |
| 10 | 8 | 6 | 1500 | 90.13% | 90.52% | 94.44% | 4/108 | 0/49 |

**Selected constants** (`core/rank`): `DEFAULT_LM_WEIGHT = 10`, `DEFAULT_DICT_WEIGHT = 7`, `DEFAULT_CONTEXT_DICT_WEIGHT = 0` (`use_context_weight = true`), `DEFAULT_NAME_MARGIN = 15,000`, `DEFAULT_BEAM_DICT_PENALTY = 1,500`, `DEFAULT_BEAM_MASS_THRESHOLD_PPM = 800,000` (0.80). Setting `context_dict_weight = 0` when non-empty sanitized surrounding context is present gains +6.89 pts on `context` tune (`90.52% → 97.41%`, `100.00%` on right-context tune, `0/49` broken) while keeping `mozc` tune at `90.79%` and keeping default `zenz-v3.5-xsmall` passing every unchanged `eval:context` gate (`mozc` 83.71%, `context` test 81.58% / +36.84 pts, live vs classic 230/230, stability 0.79%, p50 3.84 ms, footprint 35.47 MB).

### `genmai-90M` Development Accuracy on Repository Sets (`--all-sets`, `dict_w = 7`, `ctx_w = 0`, `use_ctx = true`)

| Set | Full all | Full tune | Full test | Live all | Live tune | Live test |
|---|---:|---:|---:|---:|---:|---:|
| `mozc` (307) | 275/307 (89.58%) | 138/152 (90.79%) | 137/155 (88.39%) | 277/307 (90.23%) | 139/152 (91.45%) | 138/155 (89.03%) |
| `context` (230) | 217/230 (94.35%) | 113/116 (97.41%) | 104/114 (91.23%) | 217/230 (94.35%) | 113/116 (97.41%) | 104/114 (91.23%) |
| `names` (30) | 29/30 (96.67%) | 8/8 (100.00%) | 21/22 (95.45%) | 29/30 (96.67%) | 8/8 (100.00%) | 21/22 (95.45%) |
| `mixed` (24) | 24/24 (100.00%) | 15/15 (100.00%) | 9/9 (100.00%) | 24/24 (100.00%) | 15/15 (100.00%) | 9/9 (100.00%) |
| `short` (30) | 29/30 (96.67%) | 13/14 (92.86%) | 16/16 (100.00%) | 29/30 (96.67%) | 13/14 (92.86%) | 16/16 (100.00%) |
| **TOTAL (621)** | **574/621 (92.43%)** | **287/305 (94.10%)** | **287/316 (90.82%)** | **576/621 (92.75%)** | **288/305 (94.43%)** | **288/316 (91.14%)** |

Both tune figures (`94.10%` full, `94.43%` live) are within `0.50` percentage points of the accuracy work's development figures (`94.60%` full, `94.89%` live).

### Long-Text Conversion & Key-by-Key vs At-Once Equivalence (`konbu-eval long`)

- **Synthetic stress cases** (65, 129, 300, and 2,000 characters, both punctuated and unpunctuated): **8/8 PASS** for both dict-only and `genmai-90M` (`deadline_ms = 120`), with `0` refusals, `0` reading mismatches, `0` protected-span changes, and `0` `path_ok` failures.
  - Dict-only timings: `65_punct` 1.66 ms, `65_unpunct` 1.86 ms, `129_punct` 2.34 ms, `129_unpunct` 7.62 ms, `300_punct` 4.84 ms, `300_unpunct` 15.92 ms, `2000_punct` 10.38 ms, `2000_unpunct` 242.90 ms.
  - `genmai-90M` (single shared `120 ms` budget across all chunks): `65_punct` 51.18 ms, `65_unpunct` 35.80 ms, `129_punct` 78.46 ms, `129_unpunct` 135.66 ms, `300_punct` 142.76 ms, `300_unpunct` 126.95 ms, `2000_punct` 135.78 ms, `2000_unpunct` 185.30 ms (shared budget prevents per-chunk multiplication on 2,000-character inputs).
- **`eval/long.tsv` (40 new rows written before measurement: 20 tune / 20 test, 73–96 runes, 26 punctuated / 14 unpunctuated; typos `まえご` → `ぜんご` in `l035` and `すうどうだい` → `すいどうだい` in `l037` corrected after review)**:
  - **Dict-only**: `key_by_key == at_once (live)` = **40/40**, `key_by_key == at_once (full)` = **40/40** (`0` diffs, `0` invariant errors; exact vs expected: 15/40).
  - **`genmai-90M` (`deadline_ms = 120`)**: `key_by_key == at_once (live)` = **40/40** (`0` diffs), `key_by_key (live) == at_once (full)` = **36/40** (identical to `at_once (live) == at_once (full)` = 36/40; exact vs expected: full 26/40 [tune 50.00%, test 80.00%], live 25/40 [tune 50.00%, test 75.00%], `0` invariant errors).
  - **Reported 4 `live` vs `full` differences** (all caused by full mode running round-2 / 5-beam generation where live mode defers generation):
    - `l014` (`tune`): `ほっと` (live/key-by-key) vs `ホッと` (full at-once)
    - `l019` (`test`): `豆をひいて` (live/key-by-key) vs `豆を挽いて` (full at-once)
    - `l031` (`test`): `目が離せない` (live/key-by-key) vs `目が話せない` (full at-once)
    - `l037` (`test`): `一目でわかり` (live/key-by-key) vs `ひと目でわかり` (full at-once)

### Stamped `konbu-model` Release Build (`scripts/stamped_build.py`, Before vs After)

Shared stamp helper `scripts/stamped_build.py` (used by `scripts/build_eval.py`, `[tasks."build:model"]`, `scripts/parity.py`, and `scripts/bundle.py`; verified by `tests/test_build_eval.py` for unchanged skip, unrelated-file skip, `.odin`/`#load` edit rebuild, flag change rebuild, and compiler-version rebuild).

| Task | Before (unconditional build) | Before load (1m start → end) | After (warm stamped `.raven/konbu-model`) | After load (1m start → end) | Savings |
|---|---:|---|---:|---|---:|
| `mise run model:fetch` | `72.15 s` | `70.13 → 83.35` | **`0.87 s`** | `27.86 → 27.86` | **−71.28 s (82.9×)** |
| `mise run model:conformance` | `38.54 s` | `83.35 → 73.16` | **`1.60 s`** | `27.86 → 27.79` | **−36.94 s (24.1×)** |
| `mise run model:parity` | `76.00 s` | `73.16 → 61.01` | **`4.68 s`** | `27.79 → 27.79` | **−71.32 s (16.2×)** |
| `mise run model:bench` | `342.43 s` | `61.01 → 47.13` | **`283.60 s`** | `27.79 → 23.67` | **−58.83 s** |
| `mise run bundle` | `162.47 s` | `47.13 → 48.13` | **`53.05 s`** | `23.67 → 24.15` | **−109.42 s (3.1×)** |
| `mise run model:fetch all` | — | — | **`2.37 s`** | `24.15 → 24.15` | 4 models verified |

## G3-genmai-default: `genmai-90M` Default & `genmai-310M` Opt-In in Product (2026-12-30)

- **Machine / build**: Apple Silicon macOS (`arm64`), Metal backend, 8-bit `Q8_G64` weights (`.raven/models/genmai-90M/konbu.weights` 101.6 MB, `.raven/models/genmai-310M/konbu.weights` 336.2 MB), `.raven/konbu.dict` 22.15 MB.
- **`mise run eval:context`** (`genmai-90M`, Metal, `load 28.20 / 29.62 / 31.27`): **PASS (`all_passed = true`)**
  - `mozc` (307): **89.58%** (275/307; tune 90.79%, test 88.39%; gate >= 79% PASS, target >= 82% met); broken dict-correct 11/218 (**5.05%**, target <= 3% missed).
  - `context` (230): all **94.35%** (217/230), test **91.23%** (104/114, **+46.49 pts** over dict 44.74%; left 91.25%, right 91.18%; gate >= 60% / +15 pts PASS, target >= 70% / +25 pts met).
  - `live_vs_classic`: **230/230 matched**, 0 mismatches, 0 failures.
  - `typing_stability` (20 sentences, 797 keys): **0 dict flickers, 0 bounces, 0 settled changes**, 0.76% non-final changed, 0 reading mismatches, 0 `path_ok` failures.
  - Timing: req **p50 9.24 ms** (gate <= 20 ms PASS, target <= 8 ms missed), **p95 21.57 ms** (target <= 25 ms met), **p99 36.62 ms**; ranking_op **p50 9.90 ms**, **p95 31.80 ms**.
  - Memory: `ri_phys_footprint` **61.34 MB** (gate <= 160 MB PASS, target <= 110 MB met), RSS **39.08 MB**.
- **`mise run eval:check`** (`genmai-90M`, Metal, unchanged thresholds and gates, `load 25.56 / 28.91 / 30.95`): **PASS (`all_passed = true`)**
  - `correct.tsv` (120 rows, 4,268 chars): **0 false alarms** (**0.000/1k**; tune 0, test 0; gate <= 2/1k PASS, target <= 1/1k met), **0 auto-corrections** of correct text.
  - `planted.tsv` (100 rows, 134 errors): **88.06%** suggested (118/134; tune 90.62%, test **85.71%**; gate >= 40% PASS, target >= 60% met), **71.64%** auto-corrected (96/134), multi-error rows 18/18 any hit, 12/18 all hit.
  - `doc_2000`: 2,000 chars, 58/58 parts, 62/62 batches, **2,447.51 ms** (target <= 5,000 ms met), 0 findings.
  - Scenarios: `no_model`, `over_token_limit`, `emoji_non_bmp` (1 finding) all passed; `ri_phys_footprint` **50.56 MB**, RSS **38.55 MB**.
- **`mise run eval:keys` & `Konbu.app` whole-request + memory benchmark** (`-o:speed` release bundle built by `scripts/bundle.py`, Metal):
  - **`genmai-90M`** (`load 27.27 / 25.17 / 25.62`, **PASS**):
    - Key latency without model: p50 `0.0092 ms`, p99 `0.1329 ms` (gate <= 16 ms PASS, target <= 8 ms met).
    - Key latency with blocked adapter: p50 `0.0103 ms` (`<= 0.5092 ms`), p99 `0.1398 ms`, **300/300 keys finished while blocked**, final text matches dictionary.
    - Memory: without model `ri_phys_footprint = 8.57 MB` (RSS `48.04 MB`); with `genmai-90M` steady `44.57 MB`, **peak `72.30 MB`** (RSS `51.90 MB`, peak `56.64 MB`; gate <= 160 MB PASS, target <= 110 MB met).
    - Whole-request times (16 texts, 10–80 kana): typed keys (`live=true`, 138 reqs) **p50 12.27 ms** (target <= 20 ms: met), **p95 31.65 ms** (target <= 60 ms: met), **p99 43.20 ms**; pause (`live=false`, 16 reqs) **p50 21.27 ms** (target <= 50 ms: met), **p95 123.68 ms** (target <= 150 ms: met).
  - **`genmai-310M`** (`load 27.17 / 25.18 / 25.62`, **PASS**):
    - Key latency without model: p50 `0.0095 ms`, p99 `0.1426 ms`; blocked adapter: p50 `0.0099 ms`, p99 `0.1561 ms`, **300/300** finished while blocked.
    - Memory: without model `ri_phys_footprint = 8.21 MB` (RSS `47.68 MB`); with `genmai-310M` steady `70.91 MB`, **peak `130.24 MB`** (RSS `51.77 MB`, peak `56.38 MB`).
    - Whole-request times (16 texts, 10–80 kana): typed keys (`live=true`, 138 reqs) **p50 36.75 ms** (missed), **p95 97.59 ms** (missed), **p99 136.30 ms**; pause (`live=false`, 16 reqs) **p50 64.09 ms** (missed), **p95 311.27 ms** (missed).
- **`Konbu.app --self-test` real-model settling & in-process reload** (`bundle:check`, `genmai-90M` + `genmai-310M`):
  - `real_model=OK`: missing-model menu names missing model (`Model: genmai-90M not installed (dictionary only)`), reload after earlier failure succeeds without blocking keys, in-process reload `genmai-90M → genmai-310M → none` releases old model footprint, 10-sentence real-model live settling applies real model revisions (awaiting Round 2 while `comp.held` is true) with **0 flickers, 0 bounces, 0 settled changes**, and pause text changed on **`3/10`** sentences (`pause_changes=3/10`).

## G5-remove-old-models: Removal of `zenz-v3.5-xsmall` & `nagamochi-v1-stage2` and Shipped-Backends-Only `model:bench` (2026-12-30)

Historical measurements for `zenz-v3.5-xsmall` and `nagamochi-v1-stage2` earlier in this document and in `design-docs/model-baseline.md` are retained unchanged as history.

### Codebase, Bundle Size, and Test Suite Time (Before vs After)

| Metric | Before G5 | After G5 | Delta |
|---|---:|---:|---:|
| Total source lines (`.odin`, `.metal`, `.py`, `.m`, `.h`, `.c`, `.lean`, `.qnt`; excl. `vendor/`, `.raven/`, `bin/`) | `173,936` | `158,565` | **−15,371 (−8.84%)** |
| `.odin` / `.metal` / `.py` lines | `118,704` / `3,169` / `11,191` | `105,443` / `1,372` / `10,878` | **−13,261 / −1,797 (−56.7%) / −313** |
| `model/` lines | `29,408` | `15,495` | **−13,913 (−47.3%)** |
| `bin/Konbu.app` total file bytes (`du -sk`) | `26,568,116 B` (`25,988 KB`) | `26,172,967 B` (`25,600 KB`) | **−395,149 B (−1.49%, −388 KB)** |
| `Contents/MacOS/konbu-model` | `1,193,136 B` (1.19 MB) | `885,984 B` (0.89 MB) | **−307,152 B (−25.7%)** |
| `Contents/MacOS/konbu-ui` | `1,527,760 B` (1.53 MB) | `1,443,072 B` (1.44 MB) | **−84,688 B (−5.5%)** |
| `Contents/MacOS/konbu` / `konbu.dict` | `1,647,760 B` / `22,151,168 B` | `1,647,760 B` / `22,151,168 B` | `0 B` / `0 B` |
| `test:product` wall time (excl. pre-existing `tests/test_verification.py`; `model` group tests) | `~74 s` (load `35.4 → 35.2`; 65 model tests in `5.13 s`) | **`48.70 s`** (load `9.0 → 9.6`; 45 model tests in `2.53 s`) | **−25.3 s** (lower 1m load also contributed) |

### Shipped-Backends-Only `model:bench` (`metal`, `metal+keep_awake`, `accelerate`; `--include-plain` opt-in)

Default `mise run model:bench` now measures only shipped backends (`metal`, `metal+keep_awake`, `accelerate`); the slow plain CPU reference backend (`.Plain`) runs only when `--include-plain` is passed.

| Model | Workload | G1 Metal 120ms p50 / p95 (ms) | G5 Metal 120ms p50 / p95 (ms) | G5 Accelerate 120ms p50 / p95 (ms) | G5 Winner / Keep-Awake | G1 Bench Wall Time | G5 Bench Wall Time (load start → end) |
|---|---|---:|---:|---:|---|---:|---:|
| `genmai-90M` | `legacy_27` | `28.82 / 45.74` | **`25.11 / 34.96`** | `209.18 / 332.63` | `metal` / `false` | `600.18 s` | **`276.17 s`** (`28.91 → 24.21`; `253.03 s` at load `8.85 → 15.96`, **−54% / 2.17× faster**) |
| `genmai-90M` | `typing_replay` | `19.76 / 28.53` | **`20.14 / 36.66`** (`19.90 / 28.53` at lower load) | `189.36 / 507.33` | `metal` / `false` | — | — |
| `genmai-310M` | `legacy_27` | `62.42 / 93.28` | **`60.58 / 87.27`** | `558.15 / 955.94` | `metal` / `false` | `800.88 s` | **`393.19 s`** (`24.21 → 7.70`, **−51% / 2.04× faster**) |
| `genmai-310M` | `typing_replay` | `40.65 / 71.79` | **`35.44 / 58.87`** | `401.25 / 726.92` | `metal` / `false` | — | — |

- Both models keep `weights_zero_copy = true`, `open_cbs = 0`, `2` CBs/request (`metal`: 108/112 CBs in 120ms runs), CPU energy `955.9–1,225.7 mJ/1k` (`genmai-90M`) and `3,234.7–3,324.4 mJ/1k` (`genmai-310M`), footprint `84.3–111.1 MB` (`genmai-90M`) and `162.1–187.6 MB` (`genmai-310M`), and Metal beats Accelerate by `851%–1,284%` on 120ms p95 while keep-awake fails the `>= 20%` p95 improvement threshold.
- `mise run model:parity all` passed in `203.67 s` for both `genmai-90M` and `genmai-310M` against `scripts/gpt2_ref.py` with `0` token, argmax, or non-finite mismatches and unchanged `tests/model/tolerances.json` limits.

## G4-speed-and-memory: Phase 2 Speed & Memory Optimizations in Product (2026-12-30)

- **Machine / build**: Apple Silicon macOS (`arm64`), `-o:speed` release bundle `bin/Konbu.app` (`scripts/bundle.py`), Metal backend, `.raven/konbu.dict` v3 (`22,151,168 B` / `21.12 MiB`), `.raven/models/genmai-90M/konbu.weights` (`76,054,528 B` / `72.53 MiB`, `Q6_G64` layers + `Q8_G64` `wte`), `.raven/models/genmai-310M/konbu.weights` (`336,232,448 B` / `320.66 MiB`, `Q8_G64`).
- **Alternating ABBA `Konbu.app` benchmark (`--self-test --bench`, `genmai-90M`, load `6.15–6.54 / 9.75–9.94 / 10.63–10.71`)**:
  - `A1` (pre-G4 Q8): `live = 13.03 / 30.33 ms` (no live 1-beam), `pause = 20.02 / 107.98 ms`, `footprint = 44.91 MB` steady / `72.57 MB` peak (`rss = 50.17 MB`), total upper bound `168.64 MB` steady / `196.30 MB` peak.
  - `B1` (G4 Q6+wteQ8): `live = 13.00 / 37.11 ms` (with live 1-beam), `pause = 20.83 / 98.08 ms`, `footprint = 43.57 MB` steady / `53.08 MB` peak (`rss = 52.12 MB`), total upper bound `141.77 MB` steady / `151.28 MB` peak.
  - `B2` (G4 Q6+wteQ8): `live = 12.96 / 37.19 ms` (with live 1-beam), `pause = 20.40 / 97.37 ms`, `footprint = 46.04 MB` steady / `53.00 MB` peak (`rss = 52.08 MB`), total upper bound `144.24 MB` steady / `151.20 MB` peak.
  - `A2` (pre-G4 Q8): `live = 11.78 / 30.12 ms` (no live 1-beam), `pause = 20.08 / 108.47 ms`, `footprint = 44.73 MB` steady / `72.52 MB` peak (`rss = 49.97 MB`), total upper bound `168.46 MB` steady / `196.25 MB` peak.
  - **Mean delta (`A` → `B`)**: pause p95 `108.23 → 97.73 ms` (**−9.7%**), peak `ri_phys_footprint` `72.55 → 53.04 MB` (**−19.51 MB / −26.9%**), weights file `101.58 → 76.05 MB` (**−25.53 MB / −25.1%**), total upper bound `168.55 / 196.28 → 143.01 / 151.24 MB` (**−25.54 MB steady / −45.04 MB peak**). `SHRINK_TRIE_TRIGGER = 64` showed zero pause p95 churn under load `6.4–6.5 / 9.9 / 10.7` (`97.37–98.08 ms`).
  - **`Konbu.app` private memory breakdown**: `footprint_no_model = 8.36–8.45 MB` (IMK/AppKit/Metal/panel/worker host vs `~3 MB` bare CLI `konbu-acc`); adding `genmai-90M` adds `+35.1–37.6 MB` steady (`+44.6 MB` peak) for Metal prompt KV caches (`U16`), scratch buffers, and compiled dtype-gated PSOs (`43.4–46.0 MB` steady / `52.9–53.1 MB` peak).
  - **`genmai-310M` in `Konbu.app`** (`keys-310M.json`, load `6.15 / 9.75 / 10.63`): `live = 37.34 / 111.49 ms`, `pause = 63.13 / 270.37 ms` (down from G3 `311.27 ms`), `footprint = 63.60 MB` steady / `81.69 MB` peak (down from G3 `130.24 MB`, **−37.3% peak**).
- **`mise run eval:keys`** (`genmai-90M`, `load 6.98 / 10.20 / 10.81`): **PASS (`all_passed = true`)** — `no_model` `p50 = 0.0077 ms` / `p99 = 0.1168 ms`, `blocked` `p50 = 0.0079 ms` / `p99 = 0.1255 ms` (`300/300` finished, `text_match = true`, `path_ok_fail = 0`), `footprint_with_model = 43.42 MB` (`peak = 52.94 MB`, `rss = 51.97 MB`), `live = 12.96 / 37.26 ms`, `pause = 20.34 / 97.49 ms`.
- **`mise run eval:context`** (`genmai-90M`, `load 8.60 / 10.89 / 11.07`): **PASS (`all_passed = true`)**
  - `mozc` (307): `88.93%` (273/307; tune `90.13%`, test `87.74%`; gate >= 79% PASS, target >= 82% met); `context` (230): `93.91%` (tune `96.55%`, test **`91.23%`**, `+46.49 pts` over dict; left `91.25%`, right `91.18%`).
  - `live_vs_classic`: `230/230` matched; `typing_stability` (20 sentences, 797 keys): **0 dict flickers, 0 bounces, 0 settled changes**, `0.76%` non-final changed.
  - Timing: req `p50 = 8.61 ms`, `p95 = 19.46 ms`, `p99 = 21.18 ms`; ranking_op `p50 = 8.83 ms`, `p95 = 21.51 ms` (down from G3 `31.80 ms`); `phys_footprint = 43.89 MB` (down from G3 `61.34 MB`).
- **`mise run eval:check`** (`genmai-90M`, `load 7.95 / 10.64 / 10.98`): **PASS (`all_passed = true`)** — `correct.tsv` `0/4268` (`0.000/1k`, 0 auto), `planted.tsv` `118/134` (`88.06%`, test `85.71%`, 96 auto), `doc_2000` `2,211.41 ms`, `phys_footprint = 43.07 MB`.
- **`konbu-eval long` (`eval/long.tsv`, 40 rows, `deadline_ms = 0`)**:
  - **`genmai-90M`**: `full = 28/40` (`tune 60.0%`, `test 80.0%`), **`live = 28/40`** (`tune 60.0%`, `test 80.0%`), `key_by_key == at_once(live): 40/40`, `key_by_key == at_once(full): 39/40`, `at_once(live) == at_once(full): 39/40` (up from `36/40` before live 1-beam recovery), 0 invariant errors; stress `2000_punct = 721.90 ms`, `2000_unpunct = 1,011.59 ms`.
  - **`genmai-310M`**: `full = 27/40` (`test 75.0%`), `live = 26/40` (`test 75.0%`), `key_by_key == at_once(live): 40/40`, `at_once(live) == at_once(full): 38/40`, 0 invariant errors.
- **`mise run model:parity all`** (200 prompts + 5,416 vocab/OOV chars, both `genmai-90M` and `genmai-310M`): **PASS** (`0` token, argmax, or non-finite mismatches).
  - `genmai-90M` (`Q6_G64` layers + `Q8_G64` `wte` vs FP32 reference): `ref_vs_{acc,plain,metal} = 0.73747 / 0.73740 / 0.73745` (deterministic 6-bit quantization delta, `0/200` argmax mismatches; `tolerances.json` `ref_vs_* = 1.475`, `cap = 1.5`), while cross-backend and reuse diffs remain well below existing tight caps (`acc_vs_plain = 3.97e-4 <= 6.8e-4`, `acc_vs_metal = 2.62e-4 <= 7.8e-4`, `acc_fresh_vs_reuse = 5.34e-5 <= 1.31e-4`, `metal_fresh_vs_reuse = 2.31e-4 <= 4.5e-4`).
  - `genmai-310M` (`Q8_G64`, unchanged `cap = 0.05`): **PASS** across all backends and cache reuse.

## Configurable Context Range (`S08c-context-range`, 2026-12-30)

- **Machine / build**: Apple Silicon macOS (`arm64`), Metal backend (`genmai-90M`, `Q8_G64`, `.raven/models/genmai-90M/konbu.weights`, `.raven/konbu.dict` 22.15 MB), release flags `-o:speed` with bounds checks enabled (`scripts/odin_flags.py release`).
- **Unchanged-corpus parity at default `40`** (run before adding beyond-40-character rows; `load 14.74 / 12.16 / 11.51` and `12.93 / 11.86 / 11.41`):
  - `eval:context` (307 `mozc`, 230 `context`): `mozc` **275/307 (89.58%)** (tune 90.79%, test 88.39%, broken 11/218), `context` **217/230 (94.35%)** (tune 97.41%, test **104/114 91.23%**, +46.49 pts, left 91.25%, right 91.18%), `live_vs_classic` **230/230**, `typing_stability` **0.76%** (12 revisions, 0 flickers/bounces/settled changes) — **bit-identical** to `G3-genmai-default`. Per-request latency: p50 `8.79 ms`, p95 `19.31 ms`, p99 `21.03 ms`.
  - `eval:check` (120 `correct`, 100 `planted`): `correct` **0/4,268 (0.000/1k)** (0 auto), `planted` **118/134 (88.06%)** (tune 58/64 90.62%, test 60/70 85.71%, auto 96/134, multi 12/18 all / 18/18 any), `doc_2000` 0 findings (`2,347.97 ms`), per-request p50 `20.44 ms`, p95 `36.23 ms` — **bit-identical** to `G3-genmai-default`.
- **New beyond-40-character rows** (authored as natural Japanese before any model run, never modified after observing model output):
  - `eval/context.tsv`: `+40` rows (`+20` pairs `p116`–`p135`: 10 left pairs with 47–87 chars of neutral filler before the clue, 5 same-sentence long right pairs with 44–46 chars of neutral filler before the clue, and 5 cross-sentence same-line right pairs where the clue follows `。` on the same line; 10 tune pairs / 10 test pairs) → **270 cases (135 pairs; 68 tune pairs / 67 test pairs)**.
  - `eval/correct.tsv`: `+16` multi-sentence single-line rows beyond 40 characters (`c121`–`c136`; 9 tune / 7 test) → **136 rows (5,553 chars; tune 68 rows / 2,843 chars, test 68 rows / 2,710 chars)**.
  - `eval/planted.tsv`: `+16` multi-sentence single-line rows disambiguated > 40 characters away on the same line (`e101`–`e116`; 8 left > 45 chars back, 8 cross-sentence same-line right; 9 tune / 7 test) → **116 rows (150 errors; tune 58 rows / 73 errors, test 58 rows / 77 errors)**.

### Tune-Half Context-Range Comparison (`20`, `40`, `80`, `"line"`, Tune Halves Only)

Commands: `.raven/konbu-eval context --dict .raven/konbu.dict --model-dir .raven/models/genmai-90M --adapter gpt2 --eval-dir eval --context-range <V> --tune-only` and `.raven/konbu-eval check ... --context-range <V> --tune-only` (test halves untouched).

#### `eval:context` (Tune Half: 152 `mozc` + 136 `context` [46 right], 293 model requests)

| `context_range` | `mozc` tune | `context` tune | `context` tune right | `context` broken | Req p50 | Req p95 | Req p99 | Req mean | Load (1m/5m/15m) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `20` | 138/152 (90.79%) | 122/136 (89.71%) | 41/46 (89.13%) | 4 | 15.33 ms | 30.51 ms | 33.79 ms | 16.57 ms | 5.88 / 9.34 / 10.45 |
| **`40` (default)** | **138/152 (90.79%)** | **122/136 (89.71%)** | **41/46 (89.13%)** | **4** | **14.31 ms** | **29.53 ms** | **42.04 ms** | **16.35 ms** | **5.65 / 9.23 / 10.40** |
| `80` | 138/152 (90.79%) | 125/136 (91.91%) | 41/46 (89.13%) | 1 | 15.68 ms | 34.11 ms | 80.29 ms | 18.19 ms | 5.68 / 9.18 / 10.38 |
| `"line"` | 138/152 (90.79%) | **127/136 (93.38%)** | **43/46 (93.48%)** | **1** | 15.43 ms | 34.69 ms | 90.63 ms | 18.34 ms | 5.27 / 8.97 / 10.29 |

#### `eval:check` (Tune Half: 68 `correct` [2,843 chars] + 58 `planted` [73 errors], 180 model requests)

| `context_range` | `correct` tune FA / 1k | `correct` auto FA | `planted` tune suggested | `planted` tune auto | Req p50 | Req p95 | Req p99 | Req mean | Load (1m/5m/15m) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| `20` | 0.352 (1/2,843) | 0 | 63/73 (86.30%) | 51/73 | 32.16 ms | 58.33 ms | 67.15 ms | 33.35 ms | 7.33 / 9.34 / 10.41 |
| **`40` (default)** | **0.352 (1/2,843)** | **0** | **63/73 (86.30%)** | **51/73** | **30.73 ms** | **57.00 ms** | **68.83 ms** | **32.45 ms** | **6.99 / 9.23 / 10.37** |
| `80` | 0.352 (1/2,843) | 0 | 64/73 (87.67%) | 52/73 | 31.56 ms | 64.15 ms | 104.29 ms | 34.37 ms | 6.75 / 9.15 / 10.33 |
| `"line"` | 0.352 (1/2,843) | 0 | **65/73 (89.04%)** | **52/73** | 33.25 ms | 74.44 ms | 105.53 ms | 37.55 ms | 6.90 / 9.09 / 10.30 |

- **Owner report & default decision**: Default stays **`40`**. On the tune halves, **`"line"`** achieves the highest quality on both benchmarks (`+3.67 pts` on `context` tune [`93.38%` vs `89.71%`], `+4.35 pts` on `context` right tune, and `+2.74 pts` on `planted` tune [`89.04%` vs `86.30%`] with zero additional false alarms), and `80` captures `+2.20 pts` on `context` tune and `+1.37 pts` on `planted` tune. However, wider context increases tail latency on long single-line prompts (`"line"` increases `eval:context` p95 by `+17.4%` and p99 by `+115.6%`, and `eval:check` p95 by `+30.6%` and p99 by `+53.3%`). The latency cost of `"line"` is documented next to the setting in [docs/settings.md](../docs/settings.md).

### Full Canonical Evaluation at Default `40` (Updated Corpora: 270 `context`, 136 `correct`, 116 `planted`)

- **`mise run eval:context`** (`genmai-90M`, Metal, `context_range = 40`, `load 4.26 / 8.21 / 9.83`): **PASS (`all_passed = true`)**
  - `mozc` (307): **89.58%** (`275/307`; tune 90.79%, test 88.39%; gate ≥ 79% PASS, target ≥ 82% met); broken 11/218 (5.05%).
  - `context` (270): all **86.30%** (`233/270`), tune `89.71%`, test **82.84%** (`+38.81 pts` over dict `44.03%`; left `85.56%`, right `77.27%`; gate ≥ 60% / +15 pts PASS, target ≥ 70% / +25 pts met).
  - `live_vs_classic`: **270/270 matched**, 0 failures; `typing_stability`: **0.76%**, 0 flickers/bounces/settled changes; invariants 0/0/0/0/0.
  - Timing: req **p50 17.00 ms** (gate ≤ 20 ms **PASS**), p95 `40.52 ms`, p99 `57.27 ms`; ranking_op **p50 18.57 ms** (gate ≤ 20 ms **PASS**); `ri_phys_footprint` **60.97 MB** (gate ≤ 160 MB **PASS**, target ≤ 110 MB met), RSS `38.88 MB`.
- **`mise run eval:check`** (`genmai-90M`, Metal, `context_range = 40`, standalone run `load 4.02 / 6.98 / 9.14`): **PASS (`all_passed = true`)**
  - `correct.tsv` (136 rows, 5,553 chars): **3/5,553 (`0.540/1k`)** (tune `1/2,843 0.352/1k`, test `2/2,710 0.738/1k`; gate ≤ 2/1k **PASS**, target ≤ 1/1k **met**), **0** auto-corrections (`gate == 0` **PASS**).
  - `planted.tsv` (116 rows, 150 errors): **129/150 (`86.00%`)** (tune `63/73 86.30%`, test `66/77 85.71%`; gate ≥ 40% **PASS**, target ≥ 60% **met**), `102/150` auto-corrected, multi-error rows 18/18 any / 12/18 all.
  - `doc_2000`: 2,000 chars, 58/58 parts, 62/62 batches, **3,966.95 ms** (target ≤ 5,000 ms **met**), 0 findings; per-request timing (351 reqs): p50 `35.66 ms`, p95 `65.07 ms`, p99 `93.75 ms`, mean `38.74 ms`; `ri_phys_footprint` **59.26 MB**, RSS `37.68 MB`.

### Bounded `"line"` Read Latency on a 100,000-Character Single-Line Document (`imk`)

- **Test**: `imk.test_s08c_bounded_context_range_line_long_doc_and_rules` (`python3 -B tests/test_imk_client.py`, 200 iterations on an O(1) 100,000-UTF-16-unit single-line document, cursor at unit 50,000, `LINE_MAX_CONTEXT_RUNES = 256` per side, zero `length` calls, `2` `stringFromRange` calls per read with `max_req_u16 = 256`):
  - **Release (`-o:speed`)**: **p50 `2.62 µs`**, **p95 `2.75 µs`** (`0.00275 ms`).
  - **ASan (`-sanitize:address`)**: p50 `47.50 µs`, p95 `47.88 µs`.
  - **Debug (`-o:none`)**: p50 `70.79 µs`, p95 `74.46 µs`.
- **Composition KV-cache prefix reuse on a long line**: verified in `model/gpt2.test_s08c_256_token_budget_farthest_trim_and_long_line_cache_reuse` and `model/gpt2/metal.test_s08c_metal_long_line_prompt_cache_reuse_and_parity` (200-char left + 200-char right, 8–10 growing keystrokes): key 1 computes `>= 60` prompt tokens, while keys `2..N` compute `<= 4` prompt tokens for KKC (only the newly typed reading tail) and **`0` prompt tokens** for Self-LM (100% left-context KV-cache hit).

---

## Final Integrated Evaluation, Soak Test, External Benchmarks, and Uncached Coverage (`2026-12-30`–`2026-12-31`)

Release build (`-o:speed` with bounds checks enabled) built via `mise run bundle`, verified via `mise run bundle:check`, and measured on macOS Apple Silicon (`konbu.dict` v3 `22,151,168` B / `22.15 MB`, `genmai-90M` `76,054,528` B, `genmai-310M` `336,232,448` B).

### 1. Full Design 16 Evaluation (`mise run eval` → `.raven/eval/report.json`)

- **Integrated baseline (`final-eval.log`)**: `2026-12-31 00:12:36 JST`, load `1.60 / 3.03 / 3.96` (`22/22` gates PASS; `23/26` targets met; `3` missed: `mozc_dict_top1` `71.01%` vs `>= 73%`, `default_model_broken_dict` `5.50%` vs `<= 3%`, `default_model_req_p50` `8.203 ms` vs `<= 8 ms`; `eval:keys` `blocked p50 = 0.0082 ms <= 0.5076 ms`, `p99 = 0.1248 ms`, `footprint = 9.83 MB` no model / `44.96 MB` steady `62.37 MB` peak with `genmai-90M`; `eval:check` `doc_2000 = 2,324.34 ms`).
- **Path provenance**: `eval:dict`, `eval:typing`, `eval:context`, `eval:second`, `eval:long`, and `eval:check` measure the **engine path** (`cmd/konbu-eval` calling `engine.rank_two_round` / `engine.convert_and_rank` / `correct.analyse_sentence`). `eval:keys` (`konbu --self-test --bench`), `eval:app` (`konbu --self-test --eval-app`), and `soak` (`konbu --self-test --soak`) measure the **real app path** (`KonbuInputController` + `imk/model_host.odin` + `worker` thread + real `genmai-90M` Metal).
- **Pre-`final-fixes-1` integrated numbers (`final-eval.log` `2026-12-31 00:12:36 JST`, load `1.60 / 3.03 / 3.96`)**:

| Measure (Design 16) | Path | Gate | Target | Measured | Target Status |
|---|---|---:|---:|---|---|
| Reading mismatches / protected changed / `path_ok` / `feasible` / `optimal_cert` failures | Engine & App | 0 | 0 | **0** across all sets & models | **met** |
| Mozc rows (307), dictionary only | Engine | >= 70% | >= 73% | `71.01%` (`218/307`; top-16 `97.72%`; `names` `96.67%`, `mixed` `100.00%`, `short` `96.67%`) | missed |
| Mozc rows (307), default model (`genmai-90M`, Metal) | Engine | >= 79% | >= 82% | **`88.93%`** (`273/307`; tune `90.13%`, test `87.74%`; `names` `96.67%`, `mixed` `100.00%`, `short` `96.67%`) | **met** |
| Correct dictionary results broken by default model | Engine | reported | <= 3% | `5.50%` (`12/218`; fixed `67`) | missed |
| Context pairs (`test`, 134), default model (`genmai-90M`) | Engine | >= 60% & >= +15 pts | >= 70% & >= +25 pts | **`82.84%`** (`+38.81 pts` over dict `44.03%`; all `85.93%`, tune `88.97%`, test left `85.56%`, test right `77.27%`) | **met** |
| Mozc rows (307), second model (`genmai-310M`, Metal) | Engine | >= 85% | >= 87% | **`90.23%`** (`277/307`; tune `91.45%`, test `89.03%`; context test `83.58%` / `+39.55 pts`; `names` `96.67%`, `mixed` `100.00%`, `short` `93.33%`) | **met** |
| Live: displayed characters changed later (outside last segment) | Engine | <= 10% | <= 5% | **`0.43%`** (`typing.tsv` 50/50 exact, `323/323` romaji rules, 100k fuzz PASS; model stability `0.69%` after `final-fixes-1`, 0 flickers, 0 bounces, 0 settled changes) | **met** |
| Check: false alarms per 1,000 correct chars (`correct.tsv`, 136 rows / 5,553 chars) | Engine | <= 2 | <= 1 | **`0.540/1k`** all (`3/5,553`), **`0.738/1k`** test (`2/2,710`), `0.352/1k` tune (`1/2,843`) | **met** |
| Automatic corrections of correct text | Engine | 0 | 0 | **`0`** | **met** |
| Planted errors suggested (`planted.tsv`, 116 rows / 150 errors) | Engine | >= 40% | >= 60% | **`86.00%`** all (`129/150`, `102` auto), **`85.71%`** test (`66/77`), `86.30%` tune (`63/73`) | **met** |
| Engine per key, p50 / p99 (`1,206` keys) | Engine | <= 0.5 ms / reported | <= 0.1 ms / <= 1 ms | **`0.0163 ms`** / **`0.0724 ms`** | **met** / **met** |
| Key event in fake client (no model, `1,200` keys), p99 | App (`eval:keys`) | <= 16 ms | <= 8 ms | **`0.1196 ms`** (`final-fixes-1`, load `1.89`; `final-eval.log` `0.1248 ms` blocked) | **met** |
| Default model (`genmai-90M`) request, p50 / p95 | Engine (`eval:context`) | <= 20 ms / reported | <= 8 ms / <= 25 ms | `8.203 ms` / **`19.679 ms`** (`final-eval.log`, load `1.60`; `final-fixes-1` `8.810 ms` / `20.873 ms`, load `1.19`; `genmai-310M` `23.465 / 61.437 ms`) | missed / **met** |
| Key event while model never returns (300 keys × 4 alternating runs) | App (`eval:keys`) | p99 <= 16 ms; p50 <= max(1.25×, +0.5 ms) | p99 <= 8 ms | **`p99 = 0.1222 ms`**, `p50 = 0.0083 ms <= 0.5077 ms` (`final-fixes-1`; `final-eval.log` `0.1248 ms` / `0.0082 ms`) | **met** |
| Keys finished while adapter is blocked | App (`eval:keys`) | 300/300 | 300/300 | **`300/300`** (text matches dictionary identically) | **met** |
| Requests finished before deadline (`200 ms`) at `120 ms` key spacing | Engine | reported | >= 95% | `genmai-90M`: **`100.00%`** (`30/30`); `genmai-310M`: **`100.00%`** (`30/30`) | **met** / **met** |
| Live and classic equivalence on `eval/context.tsv` | Engine & App | all rows | all rows | Engine `genmai-90M` **`270/270`**, `genmai-310M` **`270/270`**; App `genmai-90M` **`270/270`** | **met** |
| Check of 2,000 characters, default model | Engine (`eval:check`) | reported | <= 5,000 ms | **`2,324.34 ms`** (`58/58` parts, `62/62` batches, 0 findings; `final-eval.log`) | **met** |
| Long readings (`eval/long.tsv`, 40 rows > 64 runes), `genmai-90M` | Engine (`eval:long`) | 0 err & key-by-key == at-once live | same | **`40/40`** key-by-key == at-once live (`39/40` vs full; `28/40` exact: `12/20` tune, `16/20` test) | **met** |
| Dictionary file size; `dictfile.open` | Engine | <= 80 MB; reported | <= 80 MB; <= 5 ms | **`22.15 MB`** (`22,151,168` B); **`0.741 ms`** | **met** / **met** |
| Footprint (`ri_phys_footprint`) & RSS without model | App (`eval:keys`) | <= 60 MB | <= 40 MB | **`ri_phys_footprint = 9.85 MB`** (`final-fixes-1`; `final-eval.log` `9.83 MB`) \| **RSS = `48.04 MB`** | **met** |
| Footprint (`ri_phys_footprint`) & RSS with `genmai-90M` | App (`eval:keys`) | <= 160 MB | <= 110 MB | **`ri_phys_footprint = 45.11 MB`** steady (`63.01 MB` peak; `final-eval.log` `44.96 MB` / `62.37 MB`) \| **RSS = `52.28 MB`** | **met** |

### 2. 200,000-Key Controller Soak Test (App Path, `mise run soak` → `.raven/eval/soak.json`)

- **Integrated `final-eval.log` (`2026-12-31 00:13:06 JST`, load `1.66 / 2.91 / 3.88`)**: `200,016` keys, `5,147` sentences, `30.37 s`, `259` undos, `17/17` checks, `690` focus changes, `10` recycles, `lost = 0`, `path_ok_fail = 0`, `ri_phys_footprint` `112.13 MB` (20k) → `96.90 MB` (200k, `-15.24 MB`, peak `+0.00 MB`, RSS `82.51 MB`).
- **Post-`final-fixes-1` run (`2026-12-31 01:04 JST`, load `1.87 / 1.73 / 1.77`, hash `2c99b88db207`)**: `200,016` keys across `5,147` sentences in **`10.57 s`** with real `genmai-90M` Metal worker + live generation active: `259` undos, `17/17` checks with findings, `690` focus changes, `10` controller recycles, `lost_text_events = 0`, `path_ok_failures = 0`, baseline at `20,020` keys = `112.30 MB` (RSS `82.53 MB`), final at `200,016` keys = **`86.25 MB`** (`-26.05 MB` delta, **`0.00 MB` peak growth above 20k**, final RSS `82.87 MB`).

| Keys (`final-fixes-1` soak) | `ri_phys_footprint` (MB) | RSS (MB) |
|---:|---:|---:|
| 20,020 | 112.30 | 82.53 |
| 40,003 | 109.15 | 82.69 |
| 60,004 | 106.15 | 82.71 |
| 80,010 | 102.96 | 82.79 |
| 100,031 | 100.93 | 82.85 |
| 120,017 | 98.81 | 82.85 |
| 140,023 | 96.73 | 82.87 |
| 160,033 | 94.65 | 82.89 |
| 180,021 | 94.62 | 82.85 |
| 200,016 | **86.25** | **82.87** |

### 3. External Benchmarks (`mise run eval:external` → `.raven/eval/external/report.json`)

**Reporting only**: fetched under `.raven/downloads/external/` via `data/external_benchmarks.json` with pinned URL, revision, size, SHA-256, and licence verified. No constant or threshold in konbu is chosen from these benchmarks. Refused rows count as wrong.

- **Date (UTC)**: `2026-12-30T04:35:27Z`, **Load**: `9.90 / 8.18 / 8.47`
- **Provenance**:
  - **AJIMEE-Bench (200 rows)**: `https://github.com/azooKey/AJIMEE-Bench`, rev `401666cd56d1a570c2021798b64b6da4396bfd45`, `JWTD_v2/v1/evaluation_items.json` (`132,231` B, SHA-256 `e9eb668fd6aa14b1e26436f429b5550108af0a1dfd443b8cea0bcb3ab3028fca`), licence **CC-BY-SA 3.0** (data derived from JWTD v2) / CC0 1.0 (helper code).
  - **KanaKanji-HardBench AFH-400 v3.3 (400 rows)**: `https://github.com/fangquinlan/KanaKanji-HardBench`, rev `efc8e5e6497c5e28f151a8373b0fe5944432ee91`, `data/questions.jsonl` (`54,690` B, SHA-256 `d1a16c3584ba5d5ddebd95f6f86070b59dcc51457983fe47445de92ef579ed48`), `data/answer_key.jsonl` (`34,320` B, SHA-256 `ef313e41f3911b2f250b5c1051400739a6ca8c7e4d759169f63ad6cb8d6a1abc`), `methodology/release_manifest.json` (`15,981` B, SHA-256 `000095ea9839cff5d37542ae9419d3e94c65c16e15e35f54dcc62249c839567c`), licence: no explicit `LICENSE` file in upstream repo at pinned revision (fetched under `.raven` for local reporting only, not redistributed).

| Benchmark | Engine | Exact Top-1 | 16-Best | Refused | p50 (ms) | p95 (ms) | Mean (ms) |
|---|---|---:|---:|---:|---:|---:|---:|
| **AJIMEE-Bench (200)** | Dictionary (`none`) | `107/200` (`53.50%`) | `170/200` (`85.00%`) | `0` | `0.35` | `1.34` | `0.50` |
| **AJIMEE-Bench (200)** | **`genmai-90M` (Metal)** | **`187/200` (`93.50%`)** | `193/200` (`96.50%`) | `0` | `22.38` | `126.72` | `38.14` |
| **AJIMEE-Bench (200)** | `genmai-310M` (Metal) | `186/200` (`93.00%`) | `191/200` (`95.50%`) | `0` | `58.56` | `203.97` | `85.87` |
| **AFH-400 v3.3 (400)** | Dictionary (`none`) | `100/400` (`25.00%`) | `366/400` (`91.50%`) | `0` | `0.06` | `0.11` | `0.06` |
| **AFH-400 v3.3 (400)** | **`genmai-90M` (Metal)** | **`251/400` (`62.75%`)** | `378/400` (`94.50%`) | `0` | `8.21` | `26.78` | `11.44` |
| **AFH-400 v3.3 (400)** | `genmai-310M` (Metal) | **`268/400` (`67.00%`)** | `377/400` (`94.25%`) | `0` | `23.94` | `68.95` | `30.26` |

(Historical 2026-12-28 pre-chunking comparison via `rank_two_round`, dictionary / `zenz` / `nagamochi`: AJIMEE `96 / 139 / 155` of 200 with 20 refused as `Reading_Too_Long`; AFH-400 `100 / 111 / 203` of 400 with 366 in 16-best.)

### 4. Uncached Full Coverage (`mise run coverage:full` / `--no-cache` → `.raven/coverage/report.json`)

- **Integrated run (`integration.log`)**: `2026-12-31`, `core/`, `proofs/`, `specs/`, and `replay/` unchanged since this run
- **Verification record**: `scripts/verification.py --alone`, result **`passed`**, hash `16af9154de6eea05f1a14fd0d793235e934b72dcba024d1daeb12eac5f9fd6a0`, log `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/16af9154de6eea05f1a14fd0d793235e934b72dcba024d1daeb12eac5f9fd6a0-1798640961149419000.log`
- **Elapsed time (`--no-cache`)**: **`2,338.56 s`** (`38m 58.6s` across all 10 core packages & 370 mutants)
- **Summary metrics**:
  - `passed = true` (`no_cache = true`), `core_procedures = 126/126` (`100.0%` mapped, `0` exemptions)
  - `mapped_items_passed = 160/160` (`100.0%`)
  - `obligations_covered = 126/126` (`100.0%`, `0` uncovered)
  - `lean_audit`: `ok = true` (**14 modules, 7,327 declarations, 0 problems**)
  - `model_actions_reached = 40/40` (`100.0%`), `quint_branches_reached = 324/324` (`100.0%`)
  - `procs_with_killed_mutant = 126/126` (`100.0%`), `mutants_killed = 369/370` (**`99.73%`**, `0.0%` equivalent, **`1` `not_decided`** in `core/fix.revert` where Veil gave no verdict — counted as not killed per Owner decision)
- **Accepted bounded Quint checks (not Veil passes and not cold results; `Veil: no verdict`, recorded Apalache `NoError` evidence per 2026-12-30 Owner decision)**:
  - `core/compose` `compose_spec` (`init`): `safe_text`, `safe_state`, `safe_scores`, `safe_contract` — `engine=apalache`, bounded scope `up to 4 steps` (`Veil: no verdict`).
  - `core/fix` `fix_check_spec` (`init`), `fix_reject_spec` (`init`), `fix_apply_spec` (`init_low`, `init_high`, `init_single`): `safe` — `engine=apalache`, bounded scope `up to 4 steps` (`Veil: no verdict`).
  - `core/request` `request_spec` (`init`): `safe` — `engine=apalache`, bounded scope `up to 7 steps` (`Veil: no verdict`).
- **Share of core lines**: **`4,489 / 62,106` (`7.2%`)**

| Package | Kind | Procedures | Theorems / Bounded Scope & Witnesses | Actions / Branches | Obligations | Mutants Killed |
|---|---|---:|---|---|---:|---:|
| `core/dict` | Lean 4 | 20 | `33/33` theorems | – | `20/20` | `58/58` |
| `core/kana` | Lean 4 | 8 | `16/16` theorems | – | `8/8` | `24/24` |
| `core/lattice` | Lean 4 | 9 | `11/11` theorems | – | `9/9` | `26/26` |
| `core/rank` | Lean 4 | 9 | `10/10` theorems | – | `9/9` | `22/22` |
| `core/segs` | Lean 4 | 12 | `13/13` theorems | – | `12/12` | `36/36` |
| `core/text` | Lean 4 | 7 | `9/9` theorems | – | `7/7` | `21/21` |
| `core/verify` | Lean 4 | 17 | `19/19` theorems | – | `17/17` | `51/51` |
| `core/compose` | Quint | 20 | `Veil: no verdict`; recorded Apalache `NoError` `up to 4 steps`, `16/16` witnesses | `20/20` / `144/144` | `20/20` | `60/60` |
| `core/fix` | Quint | 15 | `Veil: no verdict`; recorded Apalache `NoError` `up to 4 steps`, `9/9` witnesses | `11/11` / `120/120` | `15/15` | `44/45` (`1 not_decided`) |
| `core/request` | Quint | 9 | `Veil: no verdict`; recorded Apalache `NoError` `up to 7 steps`, `7/7` witnesses | `9/9` / `60/60` | `9/9` | `27/27` |

- **10 largest procedures outside `core/`** (from `coverage:full`):
  1. `767` lines — `model/gpt2.convert_safetensors` (`model/gpt2/convert.odin:220`)
  2. `754` lines — `cmd/konbu-eval.run_context_eval` (`cmd/konbu-eval/context.odin:1325`)
  3. `698` lines — `cmd/konbu-dict.build_dictionary` (`cmd/konbu-dict/builder.odin:1078`)
  4. `530` lines — `correct.analyse_sentence` (`correct/recovery.odin:213`)
  5. `473` lines — `engine.convert_and_rank_chunked` (`engine/long_convert.odin:474`)
  6. `470` lines — `app/konbu.check_fake_client_scenarios` (`app/konbu/selftest.odin:264`)
  7. `420` lines — `app/konbu.run_soak_test` (`app/konbu/soak.odin:45`)
  8. `415` lines — `cmd/konbu-dict.check_against_source` (`cmd/konbu-dict/verify.odin:407`)
  9. `404` lines — `app/konbu.check_range_correction` (`app/konbu/selftest.odin:1317`)
  10. `366` lines — `model/gpt2/metal.score_trie_pass` (`model/gpt2/metal/encode_darwin.odin:527`)

## Long-Text 2,000-Character Budget Comparison (`U3-review-remarks`, 2026-12-30)

`konbu-eval long` (`mise run eval:long`) now measures and reports the 2,000-character stress cases under **both** the `120 ms` product budget (`budget_120ms`) and without a deadline limit (`unlimited`, `deadline_ms = 0`) in every run (`long.json` `stress_2000_comparison` and stdout), making the G2 (`120 ms` budget) and G4 (unlimited) timings directly comparable on the same build (`genmai-90M`, `Q6_G64` layers + `Q8_G64` `wte`, Metal):

| Run / Slice | Budget Mode | `2000_punct` (ms) | `2000_unpunct` (ms) | `eval/long.tsv` (40 rows) | Invariant Errors |
|---|---|---:|---:|---|---:|
| G2 (`genmai-90M` Q8) | `budget_120ms` (`120 ms`) | `135.78` | `185.30` | `full=26/40`, `live=25/40`, `inc==live 40/40` | `0` |
| G4 (`genmai-90M` Q6+wteQ8) | `unlimited` (`0 ms`) | `721.90` | `1,011.59` | `full=28/40`, `live=28/40`, `inc==live 40/40` | `0` |
| **U3 (`genmai-90M` Q6+wteQ8)** | **`budget_120ms` (`120 ms` product budget)** | **`138.30`** | **`174.04`** | `full=28/40`, `live=28/40`, `inc==live 40/40`, `inc==full 39/40` | **`0`** |
| **U3 (`genmai-90M` Q6+wteQ8)** | **`unlimited` (no deadline limit)** | **`706.54`** | **`972.98`** | (same run) | **`0`** |

- **U3 `mise run eval:long` evidence**: hash `311f357386eb67ee00d8d20ada9fc26ad4cf280a13451ba5cde6c37c0eff6db4`, log `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/311f357386eb67ee00d8d20ada9fc26ad4cf280a13451ba5cde6c37c0eff6db4-1798633024852563000.log` (`stress 8/8` + `stress_2000_comparison 4/4` PASS, `0` reading/protected/`path_ok` errors).
- **U3 `mise run soak` (200,016 keys with exact committed reading & post-focus verification)**: `elapsed = 10.47 s`, `undos = 259`, `checks = 17` (`17/17` with findings), `focus = 690`, `recycles = 10`, `lost = 0`, `path_ok_fail = 0`, `ri_phys_footprint = 101.32 MB -> 91.01 MB` (`delta = -10.31 MB`, `peak = +0.20 MB`), `RSS = 82.80 MB`, load `1.11 / 1.40 / 1.82` (hash `b0f05bf7fd9e0b09af8d37bac72c9dc57408f2be8381a03f0be4ab89fd7fb6ab`).

---

## App-Path Parity, Latency, and Memory (`final-fixes-1`, `2026-12-31`)

After wiring reading-verified beam generation and `!live` Round 2 through ONE shared implementation (`engine.decide_generation`, `engine.filter_verified_generated`, `engine.make_beam_candidate`, `engine.decide_round2`) across `engine/model_rank.odin`, `worker/worker.odin`, and `imk/model_host.odin`, `mise run eval:app` (`konbu --self-test --eval-app` → `.raven/eval/app.json`) drove every row of `eval/mozc.tsv` (`307`), `eval/context.tsv` (`270`), and `eval/long.tsv` (`40`) through the **real `Konbu.app` path** (`KonbuInputController` + fake client + `worker` thread + real `genmai-90M` Metal) and compared settled outputs row by row against the **engine path** (`engine.rank_two_round` / `engine.convert_and_rank`). No ranking or generation constant was tuned on any row.

### 1. Accuracy: Engine Path vs Real App Path (`genmai-90M`, Metal, `context_range = 40`, load `1.96 / 1.87 / 1.84`, hash `b9c8249f114b`)

| Dataset | Rows | Dict Top-1 | Engine Pause (`rank_two_round` / `convert_and_rank`) | Engine Live (`live = true`) | **App Pause** (`KonbuInputController` classic + worker) | **App Live** (`KonbuInputController` live + worker) | Row Match (App Pause vs Eng Pause / App Live vs Eng Live / App Live vs Eng Pause) | App Gate |
|---|---:|---:|---:|---:|---:|---:|---|---|
| `eval/mozc.tsv` | 307 | `71.01%` | `88.93%` (`273/307`) | `88.93%` (`273/307`) | **`88.93%`** (`273/307`) | **`87.95%`** (`270/307`) | `306/307` / `303/307` / `300/307` | **PASS** (`>= 79%`; target `>= 82%` **met**) |
| `eval/context.tsv` (test `134`) | 270 | `44.03%` | `82.84%` (`+38.81`; all `232/270`) | `82.84%` (`+38.81`; all `232/270`) | **`82.84%`** (`+38.81`; all `232/270`) | **`82.84%`** (`+38.81`; all `232/270`) | **`270/270`** / **`270/270`** / **`270/270`** | **PASS** (`>= 60%` & `+15`; target `>= 70%` & `+25` **met**) |
| `eval/long.tsv` | 40 | – | `28/40` | `28/40` | – | **`25/40`** | `–` / `33/40` / `32/40` | **PASS** (`0` reading/protected/`path_ok` errors) |

- **App-path diagnostics (`eval:app`)**: `reading_errors = 0`, `protected_errors = 0`, `path_ok_failures = 0`, `generations_delivered = 198`, `round2_published = 14`.
- **All 16 row-by-row differences (`app.json` `differences`, 0 in `context.tsv`) explained**:
  - `mozc` `app_pause` vs `engine_pause` (**1 row**: `m089` `あかつきにふねをいだす` → app `暁に船を射出す` vs engine `暁に船をいだす`, neither exact `暁に船を出だす`): `worker_generation_before_round2_or_deadline_timing` — in the async worker, verified generated candidate `暁に船を射出す` joins the candidate pool before Round 2 prefix check decides whether a Round 2 split is needed.
  - `mozc` `app_live` vs `engine_pause` (**7 rows**):
    - **4 rows** (`m052`, `m057`, `m186`, `m280`): `live_settled_prefix_constraint` — real live key-by-key typing settles prefix segments once `>= 4` kana follow (`core/segs`), locking them as fixed values before the tail finishes (whereas whole-reading `engine.rank_two_round` sees the full reading before locking any prefix).
    - **2 rows** (`m158` `もくさじんじゃ`, `m168` `かじょうわん`, neither exact): `live_1beam_vs_full_5beam` — live `Edit` runs calm 1-beam generation (`should_run_live_generation`) while pause/classic runs 5-beam (`should_run_generation`).
    - **1 row** (`m089`): `live_skips_round2_vs_full_round2` — live mode skips Round 2 (`decide_round2` enforces `!live`).
  - `long` `app_live` vs `engine_pause` (**8 rows**: `l005`, `l007`, `l008`, `l012`, `l022`, `l028`, `l036` [app exact, engine wrong], `l037`): `session_cap_trim_40_48_vs_segs_64_chunking` — interactive `KonbuInputController` sessions commit settled segments incrementally at the `40`/`48`-kana session cap (`core/compose.trim`), whereas offline `engine.convert_and_rank` chunks readings `> 64` runes via `core/segs` at clause/64-rune boundaries.

### 2. App-Path Latency and Memory (`final-fixes-1`, `genmai-90M`, Metal)

| Check | Scope / Path | Load (`1m/5m/15m`) | Key Event p50 / p99 | Request Latency (p50 / p95 / p99) | `ri_phys_footprint` (Steady / Peak) | RSS | Gate & Target Status |
|---|---|---|---:|---|---:|---:|---|
| `eval:app` | **App path** (`9,920` keys; `577` live + `577` pause rows across `mozc`+`context`+`long`) | `1.96 / 1.87 / 1.84` | **`0.0301 ms` / `0.3856 ms`** | Live `11.51 / 22.60 / 31.02 ms`; Pause `13.40 / 29.01 / 36.34 ms` | **`56.36 MB` / `62.08 MB`** | `62.98 MB` | All gates **PASS**; key p99 `<= 8 ms`, live `<= 20/60 ms`, pause `<= 50/150 ms`, footprint `<= 110 MB` **met** |
| `eval:keys` (no model / blocked) | **App path** (`1,200` keys × 2, `300/300` while worker blocked) | `1.89 / 1.82 / 1.83` | No model `0.0077 / 0.1196 ms`; Blocked **`0.0083 / 0.1222 ms`** | – | No model **`9.85 MB`**; Model **`45.11 MB` / `63.01 MB`** | `48.04 MB` / `52.28 MB` | All gates **PASS**; all targets **met** |
| `eval:keys` (`app_path_requests` / `real_model_requests`) | **App path** (`16` live / `12` pause) vs **Engine path** (`138` live / `16` pause) | `1.89 / 1.82 / 1.83` | – | App: Live **`17.09 / 28.93 ms`**, Pause **`19.21 / 114.48 ms`**; Engine: Live `12.75 / 36.89 ms`, Pause `19.90 / 94.48 ms` | (same run) | (same run) | All live (`<= 20/60 ms`) & pause (`<= 50/150 ms`) targets **met** |
| `eval:context` | **Engine path** (`mozc` `307` + `context` `270`, `591` reqs) | `1.19 / 1.68 / 1.77` | – | Req `8.810 / 20.873 / 30.582 ms` (op `9.816 / 24.068 ms`) | `51.74 MB` | `39.31 MB` | All gates **PASS**; `mozc_broken_dict` (`5.50%` vs `<= 3%`) & `req_p50` (`8.810 ms` vs `<= 8 ms`) **missed** (reported honestly) |
| `eval:long` | **Engine path** (`40` rows + `2000_punct`/`2000_unpunct`) | – | – | `budget_120ms`: `133.89 / 170.34 ms`; `unlimited`: `700.54 / 974.71 ms` | – | – | All gates **PASS** (`40/40` inc==live, `28/40` exact, `0` errors) |
| `soak` | **App path** (`200,016` keys, `10.57 s`, live `genmai-90M`) | `1.87 / 1.73 / 1.77` | – | – | `112.30 MB` (20k) → **`86.25 MB`** (`-26.05 MB`, peak `+0.00 MB`) | `82.87 MB` | All gates **PASS** (`lost = 0`, `path_ok_fail = 0`) |

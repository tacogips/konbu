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

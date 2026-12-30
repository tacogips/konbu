# Independent Implementation Review: S12a-second-engine

Date: 2026-12-28  
Slice: `S12a-second-engine` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S12a-second-engine.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R7, R10), [design.md](../design.md) (Sections 3, 4.3, 8.1–8.8, 15, 16), `.raven/workflow/verify.log`, `.raven/coverage/report.json`, `.raven/parity/nagamochi-v1-stage2/report.json`, `.raven/bench/nagamochi-v1-stage2.json`.

**Decision: Approved** — 0 high, 0 medium, 2 low findings.

---

## Acceptance Check

1. **Metal compute shaders, 1 CB per request, state snapshots, and CPU reference/fallback (`model/rwkv/`, `model/rwkv/metal/`)**: **Met.**
   - `model/rwkv/metal/shaders.metal` implements 15 Metal compute kernels for RWKV-7 (`embed_tokens`, `layer_norm_f16`, `token_shift_att`, `token_shift_ffn`, `save_shifts`, `linear_simdgroup_m8_f16`, `linear_simdgroup_f16`, `elem_act_f16bias`, `apply_v_first`, `prepare_kk_and_scale_k`, `wkv_prompt_chain`, `wkv_trie_level`, `group_norm_bonus_gate`, `add_inplace`, `logits_summary_and_gather`), reading `half` weights directly with identical K-blocking across `M <= 8` and `M >= 9` so cached reuse matches fresh bit-for-bit (`0.0` diff).
   - `model/rwkv/weights.odin` maps the 16 KB page-aligned `SECTION_MATRICES_F16` (199.41 MB) and `SECTION_TOKENIZER` without copying; `model/rwkv/metal/metal_darwin.odin` wraps `matrices_f16_map` via `MTLDevice.newBufferWithBytesNoCopy` (`weights_zero_copy = true`, 0 bytes copied), prebuilds all 15 pipelines and buffers on `open` with `0` CBs submitted, and releases all Metal buffers before `munmap` in `destroy_engine`.
   - `model/rwkv/metal/encode_darwin.odin` encodes a whole 16-candidate request (prompt prefill + candidate prefix trie + final head + summary/gather) in **1 command buffer** (`cbs = 1`, `27` CBs for 27 keys in the 120 ms run), reuses 3 × 2.43 MB state snapshots (`SNAP_CONTEXT`, `SNAP_READING`, `SNAP_PROMPT`), and invalidates snapshot validity flags on command-buffer failure.
   - `model/rwkv/` provides both `Plain` Odin and macOS `Accelerate` (`cblas_sgemm` widening 128-row f16 blocks into scratch with no persistent f32 weight copy) CPU paths. `model/rwkv/metal/metal_darwin.odin` automatically falls back to CPU Accelerate on missing Metal device, unsupported `head_dim > 64`, or pipeline creation failure (verified in `model/rwkv/metal/metal_test.odin`).
   - `RANK_DEADLINE_MS :: 200` matches design 8.2.

2. **`tokenizer.json` conversion, conformance (tiny & real), and full-precision parity against pinned `modeling_rwkv7.py` in hash-pinned `.raven/tools` venv**: **Met.**
   - `model/bpe/bpe.odin:parse_tokenizer_json` parses HuggingFace `tokenizer.json` (both 2-element array merges and space-separated string merges), validates special token IDs in `model.vocab` and `added_tokens`, respects `model.unk_token: null`, and compiles into the exact same `KNBBPE01` `bpe.Table` binary format as `zenz` (byte-for-byte identity tested in `model/bpe/bpe_test.odin:test_parse_tokenizer_json_equivalence` and `cmd/konbu-model/fetch_test.odin:test_fetch_rwkv_tokenizer_json`).
   - Conformance passes on tiny synthetic weights for Plain, Accelerate, and Metal (`model/rwkv/rwkv_test.odin`, `model/rwkv/metal/metal_test.odin`, independently re-run with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`: 0 leaks) and on real `nagamochi-v1-stage2` weights in `mise run model:conformance all` (`zero_copy=true, open_cbs=0`, 16-candidate Plain vs Accelerate max `|log_prob diff| = 1.62e-5`, Metal vs Accelerate `3.43e-5`, `cbs=1`).
   - `models/models.json` pins `Miwa-Keita/nagamochi-v1-stage2` at revision `bb607baf138d1994462077910f8c1e029ec6a74d` with verified sizes and SHA-256 digests for all 7 files (`model.safetensors`, `tokenizer.json`, `config.json`, `tokenizer_config.json`, `modeling_rwkv7.py`, `configuration_rwkv7.py`, `LICENSE`); independently checked against `.raven/models/nagamochi-v1-stage2/source/*`.
   - `tests/model/parity-requirements.txt` pins all 42 packages with 794 `--hash=sha256:...` entries (0 unpinned); `scripts/parity.py:ensure_parity_venv` installs into `.raven/tools/parity-venv` via `uv pip sync --require-hashes`, and `.lock.sha256` matches the checked-in lockfile.
   - `mise run model:parity all` passes all 10 comparisons + 5,416 tokenizer characters (5,398 vocab + 18 OOV, 0 mismatches) for both `zenz-v3.5-xsmall` (existing tolerances untouched) and `nagamochi-v1-stage2` (`ref vs metal` `6.390e-05 <= 1.280e-04`, `ref vs acc` `4.578e-05 <= 9.200e-05`, `ref vs plain` `2.766e-05 <= 5.600e-05`, `metal_fresh vs metal_reuse` `0.0 <= 1.000e-05`, 0 token/argmax/non-finite mismatches; tolerances in `tests/model/tolerances.json` follow the 2× first-run rule under the `0.05` cap).
   - Independent live spot-check running `.raven/tools/parity-venv/bin/python` directly on `modeling_rwkv7.py` for prompts 0, 25, and 190 matched `.raven/parity/nagamochi-v1-stage2/ref.bin` bit-for-bit (`0.000000e+00`) and reproduced `6.389618e-05` max diff against `metal_fresh.bin` on prompt 25.
   - `otool -L` on `konbu-model` confirms only 7 macOS system libraries are linked (no llama.cpp, ggml, torch, or tokenizers).

3. **Package isolation (`verify:packages`)**: **Met.**
   - `mise.toml` `verify:packages` enforces `--forbid model/rwkv --forbid model/rwkv/metal` on `model/zenz` and `model/zenz/metal`, and `--forbid model/zenz --forbid model/zenz/metal` on `model/rwkv` and `model/rwkv/metal`.
   - Independently re-ran `mise run verify:packages` (exit 0, 57 production files checked) and `mise run verify:safety` (exit 0, 74 files, 0 findings).

4. **`mise run model:bench` and Design 8.6 backend choice**: **Met.**
   - `cmd/konbu-model/bench.odin` and `mise.toml` cover `nagamochi-v1-stage2` (via `mise run model:bench all` or `mise run model:bench nagamochi-v1-stage2`), measuring cold, warm, 2 s / 10 s idle, 60 / 120 / 200 ms key spacings (with 2 s idle starts included in the 120 ms run), CPU energy, GPU time, footprint, RSS, and CB counts across Metal, Metal+keep_awake, Accelerate, and Plain.
   - `design-docs/measurements.md` records the numbers, machine, date, load averages, and Design 8.6 decision: **`metal` wins** (`28.41 ms` p95 vs Accelerate `152.22 ms` p95; verifier rerun `26.77 ms` vs `139.30 ms`), **`keep_awake` not shipped** (`28.47 ms` vs `28.41 ms`; verifier rerun `26.68 ms` vs `26.77 ms`, failing the `>= 20%` reduction rule). Decision constants match in `model/rwkv/matmul_darwin.odin` (`DEFAULT_ADAPTER_BACKEND :: "metal"`, `KEEP_AWAKE_DEFAULT :: false`) and `model/rwkv/metal/metal_darwin.odin` (`SELECTED_DEFAULT_BACKEND :: "metal"`, `KEEP_AWAKE_SHIPPED :: false`). Share of requests finished before the 200 ms deadline is deferred to S12 per slice scope.

---

## Verification & Safety Checks

- Independently re-ran offline unit tests with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`: `tests/test_parity.py` (5/5 OK), `model/bpe` (4/4 OK, 0 leaks), `model/rwkv` (3/3 OK, 0 leaks), `model/rwkv/metal` (1/1 OK, 0 leaks), `cmd/konbu-model` (2/2 OK, 0 leaks), plus `mise run verify:packages` (exit 0) and `mise run verify:safety` (exit 0).
- `.raven/workflow/verify.log` confirms clean exit 0 on `mise run test`, `mise run coverage`, `mise run model:fetch all`, `mise run model:conformance all`, `mise run model:parity all`, and `mise run model:bench all`.
- Thread and memory safety verified: `ka_thread` is stopped and joined via `thread.destroy` before releasing Metal objects; `matrices_buf` (NoCopy over `mmap`) is released before `munmap`; `wkv_prompt_chain` and `save_shifts` are safe even when `base_snap` equals a snapshot saved in the same pass (each thread reads its own `(h, i, j)` element into registers before writing, and `token_shift_att` / `save_shifts` are serialized on the single compute encoder); all timestamps predate `.raven/workflow/verify.log` with no `.main-version` files left behind.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **Overall (all 5 `core/` packages)**:
  - `core_entries_pct`: `100.00%` (`41/41`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`41/41`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`50/50`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`41/41`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.17%` (`120/121` counted, `0` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.00%` (threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`41/41`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`21/21`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.68%` (`150/152`, threshold `>= 95.0%`)
  - `core_lines`: `1291/15116` (`8.5%`)
- **Lean (`core/text`, `core/dict`, `core/kana`)**: `20/20` procedures mapped (`0` exemptions), all fresh extractions, `29/29` theorems passed, `20/20` `no_fault` obligations covered, `57/58` mutants killed (`98.28%`, `0` equivalent; `core/text` 21/21, `core/dict` 21/22, `core/kana` 15/15).
- **Quint (`core/request`, `core/compose`)**: `21/21` procedures mapped (`0` exemptions), all fresh extractions, Apalache depths `7` and `4` (`apalache_ok = true`), `21/21` actions reached (`100.0%`), `150/152` branches reached (`98.68%`; `core/request` 50/50, `core/compose` 100/102), `10/10` witnesses reached, `21/21` fault probes passed, `63/63` mutants killed (`100.0%`, `0` equivalent).
- **Assessment**: All formal coverage gates pass with `0` exemptions and no weakened proofs, specs, or thresholds (`coverage/thresholds.json` unchanged). Per design 3, 8.8, and 15.3, floating-point RWKV-7 inference (`model/rwkv`, `model/rwkv/metal`), BPE JSON compilation (`model/bpe`), and CLI/benchmark code (`cmd/konbu-model`) intentionally live outside `core/` and are verified by full-precision parity, conformance, and unit tests.

---

## Findings

### Low

- **L1 — Unbounded `head_dim` and potential `u32` overflow in `rwkv.validate_config`**
  - **Location**: `model/rwkv/weights.odin:270-285` and `model/rwkv/layers.odin:218-235`
  - **Evidence**: `wkv_step_one` allocates fixed stack arrays `decay: [128]f32` and `b_vec: [128]f32` indexed by `0 ..< N` (`head_dim`), and `open_with_backend` / `alloc_snapshot` compute `int(cfg.num_heads * cfg.head_dim * cfg.head_dim)` in `u32`. `validate_config` checks `c.head_dim == 0` and `c.num_heads * c.head_dim != c.hidden_size` in `u32`, without bounding `c.head_dim <= 128` or checking multiplication overflow in `u64` (nor checking `norm_eps > 0` and finite). A crafted `konbu.weights` with `head_dim > 128` would bypass Metal (`head_dim <= 64`), fall back to CPU, and trigger a bounds panic in `wkv_step_one`.
  - **Required change**: In `validate_config`, enforce `c.head_dim <= 128`, check `u64(c.num_heads) * u64(c.head_dim) == u64(c.hidden_size)`, guard `wkv_layer` against overflow, and verify `c.norm_eps > 0 && !math.is_nan(c.norm_eps) && !math.is_inf(c.norm_eps, 0)`. (Can be folded into S12.)

- **L2 — Cached RWKV `ref.bin` skips regeneration without freshness check or atomic write**
  - **Location**: `scripts/parity.py:369-370` and `scripts/rwkv_ref.py:82`
  - **Evidence**: `scripts/parity.py` skips running `scripts/rwkv_ref.py eval` whenever `.raven/parity/nagamochi-v1-stage2/ref.bin` already exists, without checking whether `tests/model/parity_prompts.txt`, `scripts/rwkv_ref.py`, or `source/model.safetensors` changed, and `scripts/rwkv_ref.py` writes directly to `out_path` rather than writing to a temporary file and renaming atomically. An interrupted first run would leave a truncated `ref.bin` that causes subsequent runs to fail until manually removed.
  - **Required change**: Write to a temporary sibling file and atomically rename in `scripts/rwkv_ref.py`, and validate a sidecar hash/stamp (over `parity_prompts.txt`, `rwkv_ref.py`, and `model.safetensors`) before reusing `ref.bin` in `scripts/parity.py`. (Can be folded into S12.)

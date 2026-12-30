# Slice G5-remove-old-models Progress

## Summary

Per the owner's 2026-12-29 decision, removed `zenz-v3.5-xsmall` and `nagamochi-v1-stage2` from the product so only `genmai-90M` (default) and `genmai-310M` (opt-in) are built, downloaded, verified, and maintained, while keeping the `model.Adapter` interface small, documented, and proven extensible:

1. **Removed old engines, Metal shaders, converters, CLI adapters, reference scripts, manifest entries, notices, and tasks**:
   - Deleted `model/zenz/` (including `model/zenz/metal/`), `model/rwkv/` (including `model/rwkv/metal/`), `model/fetch/convert_zenz.odin`, `model/fetch/convert_rwkv.odin`, `cmd/konbu-model/adapter_zenz.odin`, `cmd/konbu-model/adapter_rwkv.odin`, `scripts/rwkv_ref.py`, `tests/model/llama_ref.cpp`, and `tests/model/llama-build-requirements.txt`.
   - Removed `zenz-v3.5-xsmall` and `nagamochi-v1-stage2` from `models/models.json`, `tests/model/tolerances.json`, `licenses/MODELS.md`, `licenses/README.md`, `scripts/packages.json`, `scripts/parity.py`, `cmd/konbu-eval/`, and `mise.toml` (`verify:safety`). Retained legally required CC BY-SA 4.0 upstream base-model attributions (`Miwa-Keita/zenz-v3.2-small-gguf`, `Miwa-Keita/zenz-v2.5-medium`) for `genmai-90M` and `genmai-310M`.
   - Retained historical measurements in `design-docs/measurements.md` and `design-docs/model-baseline.md`.
   - Retained legacy settings migration (`settings/settings.odin`, `settings/settings_test.odin`, `app/konbu-ui/scene.odin`, `app/konbu-ui/pages.odin`, `app/konbu-ui/ui_test.odin`) so existing `settings.json` files naming `zenz-v3.5-xsmall` or `nagamochi-v1-stage2` continue loading as `genmai-90M` with a banner note without overwriting until saved, and left existing old model files under `.raven/models/` untouched (verified while `.raven/models/zenz-v3.5-xsmall` and `.raven/models/nagamochi-v1-stage2` remain on disk).
2. **Removed dead shared code used only by old models**:
   - Removed `model/bpe.parse_gpt2_files` (`vocab.json` + `merges.txt` parser used only by zenz; 135 lines).
   - Removed `model.Trace_Pass_Kind.RWKV_Score` from `model/model.odin`.
   - Removed `model/fetch.Convert_Stats.rounded_engram` from `model/fetch/` and `cmd/konbu-model/main.odin`.
   - Removed llama.cpp reference provisioning/build helpers and RWKV reference dispatch from `scripts/parity.py`.
   - Kept shared `model/context.odin`, `model/conformance.odin`, `model/bpe`, `model/fetch`, and `cmd/konbu-model/registry.odin` in one place.
3. **Hardened `model/gpt2` LM3 post-layer/post-GPU cancellation & deadline handling and migrated shared-behaviour tests**:
   - Added post-layer-loop `check_stop` (and `on_layer_done` test hook) in `model/gpt2/engine.odin` and post-GPU-wait `check_stop` (and `on_gpu_complete` test hook) in `model/gpt2/metal/encode_darwin.odin` + `metal_darwin.odin` so cancellation/deadlines asserted during the final CPU layer or GPU pass return `.Cancelled`/`.Deadline` instead of `.Done`.
   - Migrated all shared-behaviour tests from `model/zenz`, `model/rwkv`, `model/fetch`, `cmd/konbu-model`, `app/konbu-ui`, and `tests/test_model_fetch_lifecycle.py` to `model/gpt2` / `model/gpt2/metal` / `model` / `mock-third` (complete inventory below).
4. **Kept the adapter interface small, documented, and proven extensible**:
   - Added one-page guide [docs/adapters.md](../../docs/adapters.md) covering `model.Adapter`, invariants, `konbu.weights` common header, package boundaries, registration tables, and verification commands; linked from `README.md` and `design-docs/design.md`.
   - `test_m4_registry_unknown_adapter_and_third_binding` (`cmd/konbu-model/model_tools_test.odin`) binds the fake `mock-third` adapter through `Adapter_Binding` without changing shared code and exercises fetch, conformance, tokenize, parity-eval, and dual-workload bench.
5. **Shipped-backends-only `model:bench` with opt-in `--include-plain`**:
   - Updated `cmd/konbu-model/bench.odin` and `mise.toml` so `model:bench` measures only shipped backends (`metal`, `metal+keep_awake`, `accelerate`) by default; the slow plain CPU reference (`.Plain`) runs only when `--include-plain` is passed.
   - Tested both `include_plain = false` (3 backends, 6 alternating entries) and `include_plain = true` (4 backends, 7 entries ending in `"plain"`) in `cmd/konbu-model/model_tools_test.odin`.

## Before vs After Metrics

| Metric | Before G5 | After G5 | Delta |
|---|---:|---:|---:|
| Total source lines (`.odin`, `.metal`, `.py`, `.m`, `.h`, `.c`, `.lean`, `.qnt`; excl. `vendor/`, `.raven/`, `bin/`) | `173,936` | `158,565` | **−15,371 (−8.84%)** |
| `.odin` / `.metal` / `.py` lines | `118,704` / `3,169` / `11,191` | `105,443` / `1,372` / `10,878` | **−13,261 / −1,797 (−56.7%) / −313** |
| `model/` lines | `29,408` | `15,495` | **−13,913 (−47.3%)** |
| `cmd/` / `scripts/` / `tests/` / `app/` lines | `17,327` / `6,335` / `5,157` / `9,209` | `16,228` / `6,082` / `5,097` / `9,163` | **−1,099 / −253 / −60 / −46** |
| `bin/Konbu.app` total bytes (`du -sk`) | `26,568,116 B` (`25,988 KB`) | `26,172,967 B` (`25,600 KB`) | **−395,149 B (−1.49%, −388 KB)** |
| `Contents/MacOS/konbu-model` | `1,193,136 B` (1.19 MB) | `885,984 B` (0.89 MB) | **−307,152 B (−25.7%)** |
| `Contents/MacOS/konbu-ui` | `1,527,760 B` (1.53 MB) | `1,443,072 B` (1.44 MB) | **−84,688 B (−5.5%)** |
| `Contents/MacOS/konbu` / `konbu.dict` | `1,647,760 B` / `22,151,168 B` | `1,647,760 B` / `22,151,168 B` | `0 B` / `0 B` |
| `test:product` wall time (excl. pre-existing `tests/test_verification.py`) | `~74 s` (load `35.4 → 35.2`) | **`48.70 s`** (load `9.0 → 9.6`) | **−25.3 s** (`cli` 173 tests in `2.52 s`, `model` 45 tests in `2.53 s` vs 65 in `5.13 s`) |
| `mise run model:bench genmai-90M` wall time | `600.18 s` (G1, with plain) | **`276.17 s`** (load `28.9 → 24.2`; `253.03 s` at load `8.9 → 16.0`) | **−324 s (2.17× faster)**; Metal 120ms p95 `34.96` / `36.66 ms` (`28.53 ms` at lower load, comparable to G1 `45.74` / `28.53 ms`) |
| `mise run model:bench genmai-310M` wall time | `800.88 s` (G1, with plain; >15 min under load) | **`393.19 s`** (load `24.2 → 7.7`) | **−408 s (2.04× faster)**; Metal 120ms p95 `87.27` / `58.87 ms` (comparable to G1 `93.28` / `71.79 ms`) |

## Removed Tests Inventory

Every test removed with `zenz-v3.5-xsmall` and `nagamochi-v1-stage2` is accounted for below:

| Removed Test | Original Location | Replacement / Reason |
|---|---|---|
| `test_bf16_and_f16_conversions` | `model/zenz/zenz_test.odin` | Covered by `model/gpt2/gpt2_test.odin::test_gpt2_q8_g64_convert_config_conformance_and_parity` (`f32_to_f16` / `f16_to_f32` / `bf16` conversion). |
| `test_engram_hash` | `model/zenz/zenz_test.odin` | Zenz-specific n-gram memory hashing; no replacement because zenz engram tables were removed from the product. |
| `test_prompt_sanitization` | `model/zenz/zenz_test.odin` | Migrated to `model/model_test.odin::test_sanitize_context` (incl. `｡` `U+FF61` halfwidth stop) and `model/gpt2/gpt2_test.odin::test_gpt2_fits_exact_max_seq_boundaries` (`sanitize_reading`). |
| `test_zenz_tiny_conformance_and_backend_parity` | `model/zenz/zenz_test.odin` | Covered by `model/gpt2/gpt2_test.odin::test_gpt2_convert_conformance_and_backends` (conformance + plain/accelerate parity). |
| `test_cancel_within_one_trie_level` | `model/zenz/zenz_test.odin` | Migrated to `model/gpt2/gpt2_test.odin::test_gpt2_lm3_cpu_last_layer_deadline_and_cancel` (layer-level cancellation & deadline). |
| `test_lm3_cpu_last_level_deadline_and_cancel` | `model/zenz/zenz_test.odin` | Migrated to `model/gpt2/gpt2_test.odin::test_gpt2_lm3_cpu_last_layer_deadline_and_cancel`. |
| `test_max_seq_below_16_scores_16_candidates` | `model/zenz/zenz_test.odin` | Zenz-specific scratch-buffer regression; 16-candidate & wide-trie batching in `gpt2` is covered by `model/gpt2/metal/metal_test.odin::test_gpt2_metal_all_batch_regimes_parity` and `test_gpt2_metal_chunked_head_boundaries`. |
| `test_weights_reject_overflow_offsets_and_lengths` | `model/zenz/zenz_test.odin` | Covered by `model/gpt2/gpt2_test.odin::test_gpt2_inspect_weights_and_damaged_files` (overflowing offsets/lengths, truncated headers, wrong magic/adapter). |
| `test_fits_exact_255_256_257_boundaries` | `model/zenz/zenz_test.odin` | Migrated to `model/gpt2/gpt2_test.odin::test_gpt2_fits_exact_max_seq_boundaries` (`max_seq-1`, `max_seq`, `max_seq+1`). |
| `test_metal_conformance_and_cpu_parity` | `model/zenz/metal/metal_test.odin` | Covered by `model/gpt2/metal/metal_test.odin::test_gpt2_metal_parity_conformance_and_fallback`. |
| `test_metal_no_gpu_on_open_and_quiet_after_burst` | `model/zenz/metal/metal_test.odin` | Migrated to `model/gpt2/metal/metal_test.odin::test_gpt2_metal_no_gpu_on_open_and_quiet_after_burst`. |
| `test_metal_fallback_on_missing_device_and_pipeline_failure` | `model/zenz/metal/metal_test.odin` | Covered by `model/gpt2/metal/metal_test.odin::test_gpt2_metal_parity_conformance_and_fallback` and `cmd/konbu-model/model_tools_test.odin::test_m1_rejects_simulated_metal_fallback`. |
| `test_lm3_metal_post_gpu_deadline_and_cancel` | `model/zenz/metal/metal_test.odin` | Migrated to `model/gpt2/metal/metal_test.odin::test_gpt2_metal_lm3_post_gpu_deadline_and_cancel`. |
| `test_ll8_oob_token_ids_refused_by_all_zenz_backends` | `model/zenz/metal/metal_test.odin` | Migrated to `model/gpt2/metal/metal_test.odin::test_gpt2_metal_ll8_oob_token_ids_refused_by_all_backends`. |
| `test_rwkv_conformance_plain_and_accelerate` | `model/rwkv/rwkv_test.odin` | Covered by `model/gpt2/gpt2_test.odin::test_gpt2_convert_conformance_and_backends`. |
| `test_open_weights_rejects_overflowing_headers` | `model/rwkv/rwkv_test.odin` | Covered by `model/gpt2/gpt2_test.odin::test_gpt2_inspect_weights_and_damaged_files`. |
| `test_prompt_sanitization_halfwidth_stop` | `model/rwkv/rwkv_test.odin` | Migrated to `model/model_test.odin::test_sanitize_context`. |
| `test_fits_exact_255_256_257_boundaries` | `model/rwkv/rwkv_test.odin` | Migrated to `model/gpt2/gpt2_test.odin::test_gpt2_fits_exact_max_seq_boundaries`. |
| `test_lm3_cpu_last_layer_deadline_and_cancel` | `model/rwkv/rwkv_test.odin` | Migrated to `model/gpt2/gpt2_test.odin::test_gpt2_lm3_cpu_last_layer_deadline_and_cancel`. |
| `test_rwkv_metal_conformance_parity_and_fallback` | `model/rwkv/metal/metal_test.odin` | Covered by `model/gpt2/metal/metal_test.odin::test_gpt2_metal_parity_conformance_and_fallback`. |
| `test_lm3_metal_post_gpu_deadline_and_cancel` | `model/rwkv/metal/metal_test.odin` | Migrated to `model/gpt2/metal/metal_test.odin::test_gpt2_metal_lm3_post_gpu_deadline_and_cancel`. |
| `test_ll8_oob_token_ids_refused_by_all_rwkv_backends` | `model/rwkv/metal/metal_test.odin` | Migrated to `model/gpt2/metal/metal_test.odin::test_gpt2_metal_ll8_oob_token_ids_refused_by_all_backends`. |
| `test_parse_gpt2_files` | `model/bpe/bpe_test.odin` | Removed with dead zenz-only `vocab.json` + `merges.txt` parser (`bpe.parse_gpt2_files`); `tokenizer.json` parsing is covered by `model/bpe/bpe_test.odin::test_parse_tokenizer_json_equivalence`. |
| `test_fetch_rwkv_tokenizer_json` & `test_ll8b_fetched_zenz_opens_default_metal_and_no_f16_rejected` | `cmd/konbu-model/fetch_test.odin` | Consolidated into `cmd/konbu-model/fetch_test.odin::test_fetch_atomic_and_error_cases` (on `tiny-gpt2`, covering `tokenizer.json` + Metal open + atomic install/failure rollback) and `tests/test_model_fetch_lifecycle.py` (refusal of `--no-f16-matrices`). |
| `test_ensure_llama_build_tools_provisions_pinned_venv_when_cmake_missing` | `tests/test_parity.py` | Removed with zenz-only llama.cpp parity reference builder (`ensure_llama_build_tools`). |

Additionally, all 9 shared fetch/cancel/stall/oversized/live-staging tests in `model/fetch/fetch_test.odin`, all 19 UI/model tests in `app/konbu-ui/ui_test.odin`, and `tests/test_model_fetch_lifecycle.py` were migrated from `tiny-zenz` to `tiny-gpt2` without dropping any test case.

## Verification Evidence

All G5 checks ran via `python3 -B scripts/verification.py` with full input closures:

| Check | Result | Hash | Log |
|---|---|---|---|
| `mise run verify:packages` | PASS | `870981d29b2e41652876dc9e9df06f6dcdd09b1da5ac52dcd3fbdf4fa1270449` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/870981d29b2e41652876dc9e9df06f6dcdd09b1da5ac52dcd3fbdf4fa1270449-1798596619431401000.log` |
| `mise run verify:safety` | PASS (166 files, 0 findings) | `3082eb4526e9b8a97c88ca6322ad376e1031af12764cae1797ce551cd7533d50` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/3082eb4526e9b8a97c88ca6322ad376e1031af12764cae1797ce551cd7533d50-1798596625243301000.log` |
| `mise run dict:build` | PASS | `1807b7a8ac8b632dc07e7847e511c5905c1d253a45e3ccbdc912619d5dcf73b7` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/1807b7a8ac8b632dc07e7847e511c5905c1d253a45e3ccbdc912619d5dcf73b7-1798596619412312000.log` |
| `mise run model:fetch all` | PASS (`genmai-90M`, `genmai-310M`) | `d29407e8136a8e835751b8c9d9b39b75cc5a07b3c1ada058834722a7c88a3960` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/d29407e8136a8e835751b8c9d9b39b75cc5a07b3c1ada058834722a7c88a3960-1798596638202352000.log` |
| `mise run model:conformance all` | PASS (`genmai-90M`, `genmai-310M`) | `08e0295a6d3469501d365c1e2e1116c738081363381e7d2e00a57512a14b5d64` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/08e0295a6d3469501d365c1e2e1116c738081363381e7d2e00a57512a14b5d64-1798596649964970000.log` |
| `mise run model:parity all` (`--alone --limit 900`) | PASS (`203.67 s`, 0 mismatches) | `6fac2f31a111335fb8c82202e1f9f5bf1b6e162eabad9084ec533446f6f4f774` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/6fac2f31a111335fb8c82202e1f9f5bf1b6e162eabad9084ec533446f6f4f774-1798597491217642000.log` |
| `mise run model:bench genmai-90M` (`--alone --limit 420`) | PASS (`276.17 s`, shipped backends only) | `2740b97214a37d2a8e3d0c500905b38f70792c114d2b36d628b6e75643bcc24a` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/2740b97214a37d2a8e3d0c500905b38f70792c114d2b36d628b6e75643bcc24a-1798597703847333000.log` |
| `mise run model:bench genmai-310M` (`--alone --limit 600`) | PASS (`393.19 s`, shipped backends only) | `84d26731ede6b3bc140dbdf5f79411541ead17cd2ebbb4466bca1121ef14ce82` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/84d26731ede6b3bc140dbdf5f79411541ead17cd2ebbb4466bca1121ef14ce82-1798597980188744000.log` |
| `mise run eval:context` | PASS (`all_passed=true`) | `3525bf6a7c7f0ac1569bd794bed4aa1fbd50ce5014af293e971133347f9b4071` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/3525bf6a7c7f0ac1569bd794bed4aa1fbd50ce5014af293e971133347f9b4071-1798596744492574000.log` |
| `mise run eval:check` | PASS (`all_passed=true`) | `ed17c04c95df44cab9db9b3908996ed80a80f50084ad20d641f6cb4473cd1a9a` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/ed17c04c95df44cab9db9b3908996ed80a80f50084ad20d641f6cb4473cd1a9a-1798596779668833000.log` |
| `mise run bundle` | PASS | `6b7224f94efd59a4610c9c0a2848a32d1ded146add1ab4ef2ec2e66ec1fc802b` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/6b7224f94efd59a4610c9c0a2848a32d1ded146add1ab4ef2ec2e66ec1fc802b-1798596744500686000.log` |
| `mise run bundle:check` | PASS | `ac9b912b6da4ab8bed265f358a2958770ed4009ac59f48a977a4a338a375dbf5` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/ac9b912b6da4ab8bed265f358a2958770ed4009ac59f48a977a4a338a375dbf5-1798596765881693000.log` |
| `mise run eval:keys` | PASS (`all_passed=true`) | `29d1c21003b170832047394af63034aeb1ea64a3e21a35cff148a202a126824a` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/29d1c21003b170832047394af63034aeb1ea64a3e21a35cff148a202a126824a-1798596770361791000.log` |
| `mise run verify:ui` | PASS | `ca9744d9c8cd218f1095bba56317008014c9b6bdb61054531e79d06981b360f1` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/ca9744d9c8cd218f1095bba56317008014c9b6bdb61054531e79d06981b360f1-1798596796827265000.log` |
| Post-G5 `test:product` (excl. pre-existing `tests/test_verification.py`) | PASS (`48.70 s`) | `9efd2033f62bdca195284680e3ae5ae8869389821848774f66277a2c4684b4c8` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/9efd2033f62bdca195284680e3ae5ae8869389821848774f66277a2c4684b4c8-1798596814736611000.log` |

Note: An earlier combined `model:bench` wrapper running both models inside one 600 s limit (`a99fb5bc0f8b72edfd06299d1aafa6ffc4648f068b3a3649033ecfe4d9b367c9`) completed `genmai-90M` in `253.03 s` and hit the 600 s cap on the final repetition of `genmai-310M` (`no verdict`). Each model was subsequently run as its own `mise run model:bench <model>` invocation with explicit limits above and both passed cleanly.

## Formal Coverage

No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified. All 125/125 core procedures (81 Lean, 44 Quint), 0 exemptions, theorems, invariants, witnesses, fault probes, and thresholds remain unchanged from `.raven/coverage/report.json` and the G2-verified-conversion Retry-3 logs.

## Unverified / Deferred to Stage 4 Integration

- `mise run coverage:full` (cold-cache formal coverage), `mise run test:coverage-tool`, `mise run verify:gekko`, `mise run eval:dict`, `mise run eval:typing`, and release soak remain deferred to Stage 4 integration per `AGENTS.md`.
- Pre-existing failure outside G5 scope: `tests/test_verification.py` fails on both before-G5 and after-G5 trees with `AttributeError: module 'ime_gate' has no attribute 'slice_commands'` at `tests/test_verification.py:83` because `.riela/workflows/konbu-ime/gate.py` (outside lane write scope) no longer defines `slice_commands`. Baseline log: `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/9cb6da1655cbe7ac3578dac1f680e0867f56257c9e600be5e7287e97346c2699-1798595319464242000.log`.
- Live macOS input-method installation and interactive checks remain `UNVERIFIED` in `docs/manual-check.md` (no installation into `~/Library` or system input-source changes performed).

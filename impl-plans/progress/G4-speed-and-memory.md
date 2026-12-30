# Progress: G4-speed-and-memory

## Summary

Brought all remaining accepted Phase 2 speed and memory optimizations (Rounds 11–22 from `.raven/genmai-source/round22/plan.md`) into the product for `genmai-90M` (default) and `genmai-310M` (more accurate opt-in), closing every gap and nit marked "in G4", adding Lean proofs and coverage for the new core gating procedure, and verifying accuracy, latency, and memory in alternating `Konbu.app` runs.

### Key Changes Built

1. **Lean-proved live 1-beam gate (`core/rank/`, `proofs/extracted/Rank.lean`, `proofs/RankProofs.lean`, `coverage/map.json`)**:
   - Added `@(raven_checked) should_run_live_generation` to `core/rank/rank.odin` with unit tests in `core/rank/rank_test.odin`.
   - Extracted via `raven-ir extract-lean --fragment=advanced` into `proofs/extracted/Rank.lean`, proved `should_run_live_generation_spec`, `should_run_live_generation_ok`, and `should_run_live_generation_ok_witness` in `proofs/RankProofs.lean`, and mapped `rank.should_run_live_generation` in `coverage/map.json` (9/9 `core/rank` procedures mapped, 0 exemptions, 5/5 mutants functionally killed).
2. **`Q6_G64` layers + `Q8_G64` `wte` weights, speculative beam decoding, and `known_kkc_log_probs` reuse (`model/model.odin`, `model/gpt2/`)**:
   - Added `Request.known_kkc_log_probs`, `Generate_Request.draft_surface`, and `Generated_Candidate.exact_canonical_kkc` to `model/model.odin`.
   - Added `Storage_Dtype.Q6_G64 = 2` (`ql[32] + qh[16]` 48-byte group-64 layout, `pack_q6_group`/`unpack_q6_val`), `Quant_Mode`, and `Mapped_Weights.wte_mat: Matrix_Weight` (`.F16`/`.Q8_G64`/`.Q6_G64`) across `weights.odin`, `inspect.odin` (with overflow-safe bounds checks), `convert.odin` (supporting float → `Q6_G64`+`wte Q8_G64` and `is_q8_format` → `Q6_G64` re-quantization), `matmul.odin`, `matmul_darwin.odin`, `matmul_other.odin`, `engine.odin`, and `score_generate.odin`.
   - Brought Round 20 exact level-major speculative beam decoding (`Beam_TopK_Row`, `Spec_Draft_Batch`, `find_draft_anchor`, `speculative_lookahead_depth`, `next_spec_max_extra`, `build_speculative_draft_batch`, `verify_speculative_beam_levels`, canonical `exact_canonical_kkc`) into `beam.odin` and `score_generate.odin`, and closed the G4 nit by setting `out[i].diverge_at = 0` under `use_known_kkc` (never claiming exact greedy argmax when KKC scoring was skipped).
3. **Metal kernels, dtype-gated PSOs, single-layer trie KV, `normed_buf` aliasing, and GPU `beam_topk_and_lse` (`model/gpt2/metal/`)**:
   - Added `embed_tokens_pos_{q8,q6}`, `unpack_q6_{4,2}`, `linear_simdgroup_{m8,m16,simd,m64}_q6`, and `beam_topk_and_lse` to `shaders.metal`.
   - Added dtype-gated PSO compilation, split `trie_kv_cap`/`trie_meta_cap` with sequential single-layer trie KV reuse in `score_trie_pass`, removed `attn_out_buf` (aliasing `normed_buf`) and `beam_logits_buf` (replacing with 3 KB `beam_topk_buf`), updated shrink caps (`SHRINK_BATCH_CAP = 128`, `SHRINK_TRIE_CAP = 64`, `SHRINK_TRIE_TRIGGER = 64`, `SHRINK_TRIE_META_CAP = 256`), and preserved all G1/G5 hardening (`keep_awake`, `fits_handle`, fault injection hooks, `on_gpu_complete`, checked trie allocation, nil-buffer guards after `ensure_*`, and `diverge_at = 0` under `use_known_kkc`).
4. **Engine wiring, fetch/manifest/UI/notices, and G4 nits (`engine/`, `correct/`, `model/fetch/`, `models/`, `app/konbu-ui/`, `licenses/`, `cmd/konbu-eval/`)**:
   - Wired `rank.should_run_live_generation` (`num_beams = 1`), `best_kkc_draft_surface`, and `known_kkc_log_probs` in `engine/model_rank.odin` (`rank_two_round_with_deadline`), while keeping interactive live `Session` (`session_score_sync` when `live == true`) on `rank.should_run_generation` so unsegmented 1-segment beam outputs never erase `display_segs`/`prev_segs` boundaries and cause dict flickers/bounces during live typing (caught and verified by `eval:context` typing stability).
   - Exported `engine.DEFAULT_BEAM_MASS_THRESHOLD` and added cross-package test `test_g4_self_lm_skip_threshold_exceeds_beam_mass_threshold` in `cmd/konbu-eval/l9_eval_test.odin`.
   - Cleaned up stale `borrowed from dict.key_bytes` comment in `correct/recovery.odin`.
   - Updated `model/fetch/convert_gpt2.odin` to convert float `model.safetensors` (`genmai-90M`) locally to `.Q6_G64` layers + `.Q8_G64` `wte` (`76,054,528` B / `72.53 MiB`) while preserving pre-quantized `model-8bit.safetensors` (`genmai-310M`, `336,232,448` B / `320.66 MiB`) as `.Q8_G64`.
   - Added optional `compiled_bytes` to `models/models.json` and `model/fetch/fetch.odin`, updated pre-download disclosure in `app/konbu-ui/pages.odin` to display both download size and installed on-disk size before the Download button, updated `licenses/MODELS.md`, and updated `tests/model/tolerances.json` + `design-docs/design.md` Section 8.8 for `genmai-90M` Q6 vs FP32 reference delta (`0.7375`, `0/200` argmax mismatches) while keeping all cross-backend/reuse tolerances (`<= 0.00078`) and `genmai-310M` (`cap = 0.05`) unchanged.

---

## Reconciliation of `round22/plan.md` Section 1.1 (31 Files)

| # | File | Section | Status | Notes / Reason |
|---|---|---|---|---|
| 1 | `dictfile/encode.odin` | A (Dict v3) | **already there** | Brought by `G4a-packed-dictionary` with Lean-proved `core/dict` value codec (`22,151,168 B` / `21.12 MiB`). |
| 2 | `dictfile/compact.odin` | A (Dict v3) | **already there** | Brought by `G4a-packed-dictionary` with Lean-proved `core/dict` compact connections & segmenter lookups. |
| 3 | `dictfile/format.odin` | A (Dict v3) | **already there** | Brought by `G4a-packed-dictionary` (`VERSION_V3 :: 3`, v1/v2/v3 compatibility & strict bounds checks). |
| 4 | `dictfile/dictfile_test.odin` | A (Dict v3) | **already there** | Brought by `G4a-packed-dictionary`. |
| 5 | `cmd/konbu-dict/builder.odin` | A (Dict v3) | **already there** | Brought by `G4a-packed-dictionary` (`konbu.dict` v3 deterministic compiler). |
| 6 | `cmd/konbu-dict/verify.odin` | A (Dict v3) | **already there** | Brought by `G4a-packed-dictionary` (exhaustive v3 `verify` and `check-source`). |
| 7 | `cmd/konbu-dict/dict_test.odin` | A (Dict v3) | **already there** | Brought by `G4a-packed-dictionary`. |
| 8 | `correct/recovery.odin` | B (Engine/Dict) | **brought (nit closed)** | Unified `dictfile` accessors were already brought by `G4a`; removed the stale `borrowed from dict.key_bytes` comment on unused `Recovered_Segment.enc_key:31`. |
| 9 | `engine/engine.odin` | B (Engine/Dict) | **already there** | Active-lattice local POS remapping (`pos_to_local`/`local_conns`), unified `dictfile` accessors, and `Settled_Chunk_Cache` lifecycle were already brought by `G2`/`G4a`. |
| 10 | `engine/engine_test.odin` | B (Engine/Dict) | **already there** | `test_compact_connections_local_pos_remap_parity` and `test_local_conns_grows_past_initial_stride_and_handles_oom` (stride growth past `INITIAL_LOCAL_POS_STRIDE = 128`) were already brought by `G4a`. |
| 11 | `engine/reading_verify.odin` | B (Engine/Dict) | **already there** | Pure reading verification moved to Lean-proved `core/verify/` in `G2` (fixing the `ぶんの` fraction nit) and migrated to unified `dictfile` accessors in `G4a`. |
| 12 | `engine/model_rank.odin` | B (Engine/Dict) | **brought** | Added `DEFAULT_BEAM_MASS_THRESHOLD`, `best_kkc_draft_surface`, Lean-proved `rank.should_run_live_generation` (`num_beams = 1`) in `rank_two_round_with_deadline`, and `known_kkc_log_probs` reuse (keeping `session_score_sync` live mode on `rank.should_run_generation` to preserve interactive segment stability). |
| 13 | `engine/model_rank_test.odin` | B (Engine/Dict) | **brought (split across `engine/long_convert_test.odin` & `cmd/konbu-eval/l9_eval_test.odin`)** | Round 11–18 tests were already in `engine/model_rank_test.odin` & `core/rank/rank_test.odin`; added Round 20 live 1-beam, `draft_surface`, and `known_kkc_log_probs` tests in `engine/long_convert_test.odin` + `core/rank/rank_test.odin`, and the cross-package `exp(SELF_LM_SKIP_MIN_KKC_LP) >= DEFAULT_BEAM_MASS_THRESHOLD` test in `cmd/konbu-eval/l9_eval_test.odin` (since `scripts/packages.json` forbids `engine` importing `model/gpt2`). |
| 14 | `engine/long_convert.odin` | B (Engine/Dict) | **already there** | `Settled_Chunk_Cache` keyed with `next_protected`, `live: bool` propagation, single shared total deadline across chunks, and consistent cross-chunk gap scale were already brought by `G2`. |
| 15 | `engine/long_convert_test.odin` | B (Engine/Dict) | **brought** | Settled-chunk `next_protected` tests were already in `G2`; updated `test_g2_context_weight_beam_verify_and_session_add_generated` to cover Round 20 live 1-beam (`!any_exact_argmax`), live skip (`any_exact_argmax` even at `< 80%` mass), `draft_surface`, and `known_kkc_log_probs`. |
| 16 | `model/model.odin` | C (Model/GPT-2) | **brought** | `Trace`, `allow_self_lm_skip`, and `kkc_log_prob` were already in `G1`; added `Request.known_kkc_log_probs`, `Generate_Request.draft_surface`, and `Generated_Candidate.exact_canonical_kkc`. |
| 17 | `model/model_test.odin` | C (Model/GPT-2) | **already there** | `Trace` tests were already in `G1`; ensemble tests intentionally left out because `model/ensemble.odin` is excluded per Section 1.3. |
| 18 | `model/ensemble.odin` | C (Model/GPT-2) | **left out** | Excluded per `round22/plan.md` Section 1.3 & owner's single-model decision (`genmai-90M` default, `genmai-310M` opt-in); unused in product. |
| 19 | `model/gpt2/weights.odin` | C (Model/GPT-2) | **brought** | Added `Storage_Dtype.Q6_G64`, `Quant_Mode`, `pack_q6_group`/`unpack_q6_val`, `wte_mat: Matrix_Weight` (`.F16`/`.Q8_G64`/`.Q6_G64`), and overflow-safe Q6 checks (split across product's `weights.odin`, `inspect.odin`, `convert.odin`). |
| 20 | `model/gpt2/matmul.odin` | C (Model/GPT-2) | **brought** | Added `linear_matrix` and `linear_q6_plain` (`f64` 4-row tiled SIMD + fallback), preserving existing `#simd[2]f64` `linear_q8_plain`. |
| 21 | `model/gpt2/matmul_darwin.odin` | C (Model/GPT-2) | **brought** | Added `linear_q6_accelerate` (`cblas_sgemm`). |
| 22 | `model/gpt2/matmul_other.odin` | C (Model/GPT-2) | **brought** | Added non-darwin `linear_q6_accelerate` fallback. |
| 23 | `model/gpt2/prompt.odin` | C (Model/GPT-2) | **already there** | Permutation-invariant Self-LM pruning (`select_self_lm_candidates`, `apply_self_lm_scores`, `SELF_LM_SKIP_MIN_KKC_LP`) was already brought in `G1`. |
| 24 | `model/gpt2/beam.odin` | C (Model/GPT-2) | **brought** | Added `Beam_TopK_Row`, `Spec_Draft_Batch`, `compute_beam_topk_row`, `beam_expand_candidates_from_topk`, speculative draft/verification helpers, and canonical `exact_canonical_kkc` verification. |
| 25 | `model/gpt2/engine.odin` | C (Model/GPT-2) | **brought** | Per-head `U16` KV cache and Self-LM pruning were already in `G1`; added `wte_mat` (`.F16`/`.Q8_G64`/`.Q6_G64`) embedding/head dispatch, `known_kkc_log_probs` reuse (closing G4 nit: `diverge_at = 0` under `use_known_kkc`), and speculative beam decoding across product's `engine.odin` & `score_generate.odin`. |
| 26 | `model/gpt2/gpt2_test.odin` | C (Model/GPT-2) | **brought** | Added `test_speculative_beam_helpers_and_cpu_draft_parity` (including `diverge_at == 0` under `use_known_kkc`) and `test_q6_pack_unpack_and_linear_parity` (`C=64`/`128`, truncated Q6 bounds in both `open_weights` & `inspect_weights`, `is_q8_format -> Q6_G64` re-quantization). |
| 27 | `model/gpt2/metal/shaders.metal` | C (Model/GPT-2) | **brought** | Round 12 GEMMs & U16 KV were already in `G1`; added `embed_tokens_pos_{q8,q6}`, `unpack_q6_{4,2}`, `linear_simdgroup_{m8,m16,simd,m64}_q6`, and `beam_topk_and_lse`. |
| 28 | `model/gpt2/metal/metal_darwin.odin` | C (Model/GPT-2) | **brought** | Added dtype-gated PSO compilation, split `trie_kv_cap`/`trie_meta_cap`, `ensure_trie_buffers_single_layer`, removed `attn_out_buf` and `beam_logits_buf` (replaced with 3 KB `beam_topk_buf`), updated shrink caps (`SHRINK_TRIE_TRIGGER = 64` verified free of `full_p95` churn under load `6.4–6.5 / 9.9 / 10.7`), while preserving G1/G5 hardening. |
| 29 | `model/gpt2/metal/encode_darwin.odin` | C (Model/GPT-2) | **brought** | Added `.Q6_G64` & `wte_mat` dispatch, `normed_buf` aliasing for `attention_mha`, `single_layer_trie` sequential KV reuse, `known_kkc_log_probs` reuse (with G4 nit closed: `diverge_at = 0` and nil-buffer guards), and speculative beam + `pso_beam_topk` in product's split `beam_darwin.odin`. |
| 30 | `model/gpt2/metal/metal_test.odin` | C (Model/GPT-2) | **brought** | Updated split `trie_kv_cap`/`trie_meta_cap` assertions and added `test_gpt2_metal_speculative_beam_parity_and_known_kkc_reuse` (including `diverge_at == 0`) and `test_gpt2_metal_q6_and_wte_q8_parity` (including dtype-gated PSO checks). |
| 31 | `cmd/konbu-model/main.odin` | C (Model/GPT-2) | **left out (wired via `model/fetch/convert_gpt2.odin`)** | Product `cmd/konbu-model` has no standalone `convert-gpt2` subcommand; `konbu-model fetch` converts via `model/fetch/convert_gpt2.odin`, which now applies `.Q6_G64` + `quantize_wte_q8 = true` to float `genmai-90M` and `.Q8_G64` to `genmai-310M`. |

---

## Alternating ABBA Benchmark & Target Comparison (`Konbu.app`)

Alternating runs in `bin/Konbu.app/Contents/MacOS/konbu --self-test --bench` (`-o:speed` release bundle, Metal, 16 readings 10–80 kana, load `6.15–6.54 / 9.75–9.94 / 10.63–10.71`):

| Metric (`genmai-90M` default) | Pre-G4 (`A1`, `A2` mean) | G4 (`B1`, `B2` mean) | Round 22 Reference | Product Target | Status |
|---|---:|---:|---:|---:|---|
| Pause (`live=false`) p50 / p95 | `20.05 / 108.23 ms` | **`20.62 / 97.73 ms`** (−9.7% p95) | `32.3 / 127.3 ms` | `<= 50 / 150 ms` | **Met** (beats R22 & target) |
| Live (`live=true`) p50 / p95 | `12.41 / 30.23 ms` *(no live 1-beam)* | **`12.98 / 37.15 ms`** *(with live 1-beam)* | `11.7 / 29.2 ms` | `<= 20 / 60 ms` | **Met** (well under target; closed `eval/long.tsv` live gap `25/40 → 28/40`) |
| `ri_phys_footprint` steady / peak | `44.82 / 72.55 MB` | **`44.81 / 53.04 MB`** (−26.9% peak) | `49 MB` peak (CLI) | `<= 110 MB` (gate `160 MB`) | **Met** |
| Mapped weights + dict | `101.58 + 22.15 = 123.73 MB` | **`76.05 + 22.15 = 98.20 MB`** | `76.05 + 22.15 = 98.20 MB` | — | **Matches R22** |
| Total upper bound steady / peak | `168.55 / 196.28 MB` | **`143.01 / 151.24 MB`** (`136.4 / 144.2 MiB`) | `143 MB` | `<= 150 MB` (hard limit `300 MB`) | **Steady met (`143.0 MB`, `eval:keys` `141.6 MB`); peak `+1.2 MB` decimal (`144.2 MiB` binary)** |

**Honest breakdown of the `+4.0 MB` `Konbu.app` peak private overhead vs bare CLI Round 22 (`53.0 MB` vs `49 MB`)**:
- `Konbu.app` without any model (`footprint_no_model`) uses **`8.36–8.45 MB`** private `ri_phys_footprint` (IMK server/session table, AppKit/CoreGraphics/CoreText runtime, candidate panel overlay, worker thread, and dictionary engine buffers) vs `~3 MB` for the bare CLI harness `konbu-acc` (`+5.4 MB` host baseline).
- Loading and running `genmai-90M` (`Q6_G64` + `Q8_G64 wte`) adds `+35.1–37.6 MB` steady (`+44.6 MB` peak) for Metal `U16` prompt KV caches, single-layer trie/batch scratch, and dtype-gated PSOs.

---

## Verification Evidence (`scripts/verification.py`)

| Check | Verdict | Hash | Log Path |
|---|---|---|---|
| `raven-ir check-lean --fragment=advanced core/rank proofs/extracted/Rank.lean` | **passed** | `6fec978e8520274d84020500db85e001ff7e6cd839108684478ff87296cc634f` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/6fec978e8520274d84020500db85e001ff7e6cd839108684478ff87296cc634f-1798601199559624000.log` |
| `raven-lean olean proofs/RankProofs.lean` | **passed** | `039243c352067436594145e291741f77691ceb96f79220ff674703f06cd177b0` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/039243c352067436594145e291741f77691ceb96f79220ff674703f06cd177b0-1798601199902527000.log` |
| Focused `core/rank` Lean audit (9/9 procs, 10 theorems, 564 decls, 0 problems) + 5/5 `should_run_live_generation` functional mutant kills | **passed** | `7521702748754be81b72865778bf82395588e400b27b50a63fdc54b980af8264` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/7521702748754be81b72865778bf82395588e400b27b50a63fdc54b980af8264-1798602069088143000.log` |
| `mise run verify:packages` | **passed** | `69f76f186ee6fe056762b881fcdcc364a9b1294bc9ddf2ed240b0067f2d71345` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/69f76f186ee6fe056762b881fcdcc364a9b1294bc9ddf2ed240b0067f2d71345-1798601227003797000.log` |
| `mise run verify:safety` | **passed** | `d15b228ca2f0696e780e7e7a60586772bcc9169fed36ebefa06d8909ceca195d` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/d15b228ca2f0696e780e7e7a60586772bcc9169fed36ebefa06d8909ceca195d-1798601293810592000.log` |
| `mise run verify:ui` | **passed** | `4b066330df5b2df2f44ebfbb889d526ef4f798f188481265f8ec433409b36118` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/4b066330df5b2df2f44ebfbb889d526ef4f798f188481265f8ec433409b36118-1798601661126147000.log` |
| `python3 -B scripts/run_tests.py` (all Odin unit tests including `imk` and `worker` ASan/TSan) | **passed** | `821b6161c86562875027e2c790ff4402ca8989546451c599ed3c8686063625bf` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/821b6161c86562875027e2c790ff4402ca8989546451c599ed3c8686063625bf-1798601668228288000.log` |
| Python offline harness tests (`test_parity`, `test_eval_context`, `test_eval_check`, `test_eval_long`, `test_packages`, `test_build_eval`) | **passed** | `2ba1d2803fdfaf6a1dedba3c7bf3842fd0a3cf7f63c5d7a4f35e09540b5b77d4` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/2ba1d2803fdfaf6a1dedba3c7bf3842fd0a3cf7f63c5d7a4f35e09540b5b77d4-1798601822803903000.log` |
| `mise run model:fetch all` (`genmai-90M` 76,054,528 B; `genmai-310M` 336,232,448 B) | **passed** | `3313c39485e829f6b50c8cc066a11bf272d7ae1c2e5662a63b4ea1846d299d9e` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/3313c39485e829f6b50c8cc066a11bf272d7ae1c2e5662a63b4ea1846d299d9e-1798600145109407000.log` |
| `mise run model:conformance all` | **passed** | `013ee0d5d48fb770fb171549f521ecae09049fe8ae96079abdc9b1bcd7a9b7f4` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/013ee0d5d48fb770fb171549f521ecae09049fe8ae96079abdc9b1bcd7a9b7f4-1798600153998162000.log` |
| `mise run model:parity all` (`genmai-90M` Q6+wteQ8 & `genmai-310M` Q8, 200 prompts + 5,416 chars, 0 argmax/token/non-finite mismatches) | **passed** | `cfeceb29648f380e7982ba6416fec25d4583d62f3eb8fc57be18bcbabc143886` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/cfeceb29648f380e7982ba6416fec25d4583d62f3eb8fc57be18bcbabc143886-1798600332613197000.log` |
| `mise run bundle` | **passed** | `edf08872b6e37e50e4a56bc821cf443c2466b697274699f61523ed846ab2f5c9` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/edf08872b6e37e50e4a56bc821cf443c2466b697274699f61523ed846ab2f5c9-1798600689143085000.log` |
| `mise run bundle:check` | **passed** | `bb7118588f882254dbf0694931d9e5cbfb0013486da91e8d1d2f2bd26ec0d545` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/bb7118588f882254dbf0694931d9e5cbfb0013486da91e8d1d2f2bd26ec0d545-1798600707970567000.log` |
| `mise run eval:context` (also ran `dict:build` + `model:fetch`) | **passed** | `320ecc752416b6b099a7f1b36d16a9265e2038b6725b8a729c24d2e99532aeee` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/320ecc752416b6b099a7f1b36d16a9265e2038b6725b8a729c24d2e99532aeee-1798600711458641000.log` |
| `mise run eval:check` | **passed** | `c9d0c3c31c83449896204219a6bd478772b5452ad3b88fe8d6a528060851077b` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/c9d0c3c31c83449896204219a6bd478772b5452ad3b88fe8d6a528060851077b-1798600743278067000.log` |
| `mise run eval:keys` | **passed** | `20dc61994f0da9a7e6d457ede88e88e1b418229e0f7f1cd51eaf5f0dd152539f` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/20dc61994f0da9a7e6d457ede88e88e1b418229e0f7f1cd51eaf5f0dd152539f-1798600760506998000.log` |

- Note on attempted cached `mise run coverage`: exited with `no verdict` (timeout at 300s, hash `576b52d4b94f66222579eebcc3ffc07557e95aaad020b151be2d1f4f514af5e6`) because this lane's cold cache triggered full Quint/Lean runs across all 10 packages; replaced per `AGENTS.md` with the focused `core/rank` Lean audit + 5/5 mutant kill check above (`75217027...`), leaving full cold-cache `mise run coverage:full` to Stage 4 integration.

---

## Deferred / Unverified (Stage 4 Integration & Owner Manual Checks)

- `mise run coverage:full` (cold-cache full 10-package Lean + Quint formal coverage, replay, and mutant suite; deferred to Stage 4 integration per `AGENTS.md`; all unchanged Quint/Lean packages remain untouched since prior passing runs and modified `core/rank` passed focused audit + 5/5 functional mutant kills).
- Complete `mise run test` (`test:product` + `test:coverage-tool`) and `mise run verify:gekko` (deferred to Stage 4 integration).
- `mise run model:bench all` whole-request energy/latency comparison across Metal vs Accelerate (deferred to Stage 4 integration).
- Sealed development/sealed/AJIMEE-Bench/AFH-400 datasets (not opened or tuned on per slice rule #5).
- Live macOS input-method installation and interactive third-party app checks in `docs/manual-check.md` (owner-only manual verification; bundle was never installed to `~/Library`).

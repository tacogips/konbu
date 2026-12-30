# S07-default-model Progress

Date: 2026-12-27

## Built

1. **Adapter interface, quantizer, fake adapter and conformance suite (`model/`)**
   - [model/model.odin](../../model/model.odin): defines `MAX_CANDIDATES`, `Status`, `Error`, `Info`, `Request`, `Score`, `Handle`, `Adapter`, and `quantize(lp: f32) -> (i32, bool)` rejecting NaN, infinity, positive log-probabilities, and `i32` overflow.
   - [model/fake.odin](../../model/fake.odin): deterministic fake adapter implementing the full contract (missing/truncated/wrong-model error codes, atomic acquire cancel, deadline expiry, context truncation, over-long reading rejection).
   - [model/conformance.odin](../../model/conformance.odin): single `run_conformance` suite verifying bad-file errors, `Info`, repeated-call agreement, candidate-order invariance, reused-state vs fresh-handle agreement (including prefix extension and shrinkage), `Cancelled` and `Deadline` recovery, empty context, 16 candidates, over-long context truncation, and over-long reading rejection.
   - [model/model_test.odin](../../model/model_test.odin): unit tests for `quantize` and `run_conformance(fake_adapter())`.

2. **Shared compiled BPE tokenizer (`model/bpe/`)**
   - [model/bpe/bpe.odin](../../model/bpe/bpe.odin): zero-allocation binary BPE table reader (`open_from_bytes`), single-character byte-level BPE encoder (`encode`, `encode_with_offsets`), raw token piece lookup (`token_piece`), GPT-2 byte-to-unicode conversion, binary table compiler (`compile_to_bytes`), and HuggingFace `vocab.json` + `merges.txt` compiler (`parse_gpt2_files`).
   - [model/bpe/bpe_test.odin](../../model/bpe/bpe_test.odin): unit tests covering GPT-2 byte mapping roundtrip, merge compilation/encoding with byte offsets and missing-byte `[UNK]` handling, malformed table rejection, and GPT-2 file parsing.

3. **Specialised `zenz-hc4` inference engine (`model/zenz/`)**
   - [model/zenz/weights.odin](../../model/zenz/weights.odin): `KNBWGHT1` page-aligned (16 KB) weight format with 4 sections (`engram_f16`, `matrices_f16`, `matrices_f32`, `tokenizer`), zero-copy `mmap` loader mapping only CPU-used sections (`engram_f16`, `matrices_f32`, `tokenizer`), and safetensors BF16/F32 converter checking finite/f16-range bounds and counting BF16->F16 rounded values.
   - [model/zenz/tokenizer.odin](../../model/zenz/tokenizer.odin): prompt sanitization per design 8.3 (40-rune paragraph left context, 40-rune sentence-bounded right context, PUA removal, space -> U+3000, newline drop, hiragana -> katakana, 256-token budget trimming left-from-start then right-from-end) and candidate prefix trie builder.
   - [model/zenz/matmul.odin](../../model/zenz/matmul.odin), [model/zenz/matmul_darwin.odin](../../model/zenz/matmul_darwin.odin), [model/zenz/matmul_other.odin](../../model/zenz/matmul_other.odin): plain Odin 4-wide SIMD GEMM and macOS Accelerate `cblas_sgemm` (`#+build darwin`), both reading mapped `f32` matrices directly without copies.
   - [model/zenz/router.odin](../../model/zenz/router.odin), [model/zenz/engram.odin](../../model/zenz/engram.odin), [model/zenz/attention.odin](../../model/zenz/attention.odin), [model/zenz/ffn.odin](../../model/zenz/ffn.odin), [model/zenz/head.odin](../../model/zenz/head.odin), [model/zenz/engine.odin](../../model/zenz/engine.odin): complete 4-stream HC4 decoder with StreamRouters, layer-1 hashed n-gram memory (skipping the U+EE01 marker `[203, 120, 172]`), GQA (8/2) with half-split RoPE and prompt KV cache prefix reuse, dense & batched Top-1 MoE SwiGLU FFNs, tied LM head, level-by-level candidate trie scoring with divergence tracking, and cancellation/deadline checks between every trie level.
   - [model/zenz/zenz_test.odin](../../model/zenz/zenz_test.odin): offline unit tests with synthetic safetensors weights running `model.run_conformance` on both Plain and Accelerate backends, Plain vs Accelerate parity, trie vs sequential `forward_raw_tokens` parity, cancel-within-one-trie-level check, engram hash marker-skip test, BF16/F16 conversion checks, and prompt sanitization checks.

4. **Model registry, `konbu-model` CLI, full-precision parity & build tasks**
   - [models/models.json](../../models/models.json): pinned `zenz-v3.5-xsmall` manifest (`Miwa-Keita/zenz-v3.5-xsmall` rev `d67a9356f6c6fa87c3968598f361ef5b57c585a5`) with sizes, SHA-256 hashes, and published licence metadata.
   - [cmd/konbu-model/main.odin](../../cmd/konbu-model/main.odin) & [cmd/konbu-model/fetch_test.odin](../../cmd/konbu-model/fetch_test.odin): `fetch` (uses `/usr/bin/curl --proto =https`, staging directory, SHA-256 & size verification, BF16->F16 rounding count reporting, verification open, atomic `rename` leaving no half-made model and preserving existing models on failure), `conformance` (real weights conformance on Plain & Accelerate, cancel-within-one-level check, Plain vs Accelerate 16-cand diff, Accelerate 16-cand wall-time p50 <= 20 ms gate with load average), `parity-eval`, and `tokenize`.
   - [scripts/parity.py](../../scripts/parity.py), [tests/model/llama_ref.cpp](../../tests/model/llama_ref.cpp), [tests/model/parity_prompts.txt](../../tests/model/parity_prompts.txt) (200 prompts), [tests/model/tolerances.json](../../tests/model/tolerances.json): full-precision parity against F32 GGUF converted by pinned `llama.cpp-azookey` (`convert_hf_to_gguf.py --outtype f32`, F32 KV cache), verifying linked libraries (`otool -L`), 200 prompts (Accelerate & Plain, fresh & reused), and all 5,398 single-character vocabulary tokens + 18 out-of-vocabulary characters.
   - [scripts/build_ir_worker.py](../../scripts/build_ir_worker.py) & [mise.toml](../../mise.toml): added `model:fetch`, `model:conformance`, `model:parity`, wired new packages into `test`, `verify:packages`, and `verify:safety`, and fixed `build:ir` to compile `vendor/raven/ir/cmd` cleanly on fresh checkouts where `examples/gate_controller` was removed in S01.

## Commands Run and Results

| Command | Result | Details |
|---|---|---|
| `mise run verify:packages` | PASS (exit 0, 2.07s) | Darwin imports checked in 27 production files; `model`, `model/bpe`, `model/zenz`, `cmd/konbu-model` import boundaries verified |
| `mise run verify:safety` | PASS (exit 0, 1.39s) | `odin safety: 36 files, 0 findings`; 6 checker tests + 7 Odin safety example tests passed; `odin check` with `-vet-nil-deref -vet-uninitialized -vet-atomic-access` passed on all packages |
| `mise run model:fetch` | PASS (exit 0, 4.54s) | Verified all 5 pinned file hashes/sizes; converted `zenz-v3.5-xsmall` to `.raven/models/zenz-v3.5-xsmall/konbu.weights` (`120,422,400` bytes, 178 tensors); rounded BF16->F16 values: `1695` total (`engram=1231`, `matrices=464`) |
| `mise run model:conformance` | PASS (exit 0, 5.15s) | Accelerate & Plain conformance PASS on real weights; cancel returns within 1 trie level (`levels=1`); Plain vs Accelerate 16-cand max `|log_prob diff| = 4.577637e-05`; 16-candidate Accelerate wall time (25 iters): `p50=9.410 ms`, `p95=10.853 ms`, `min=7.968 ms`, `max=11.100 ms` (loadavg `13.35 16.04 15.29`), passing `<= 20 ms` gate |
| `mise run model:parity` | PASS (exit 0, 12.00s) | `otool -L`: 3 system libraries only (`Accelerate`, `Foundation`, `libSystem.B.dylib`); 200/200 prompts: 0 token mismatches, 0 argmax mismatches; largest reference logit diff = `1.108050e-04` (`ref vs acc_fresh=1.077056e-04`, `ref vs acc_reuse=1.108050e-04` <= `2.22e-4`; `ref vs plain_fresh=7.057190e-05`, `ref vs plain_reuse=7.057190e-05` <= `1.42e-4`; `acc_fresh vs acc_reuse=3.409386e-05` <= `6.82e-5`; `plain_fresh vs plain_reuse=0.000000e+00`; `acc_fresh vs plain_fresh=8.249283e-05` <= `1.65e-4`); tokenizer parity: 5,398 vocab chars + 18 OOV chars = 5,416/5,416 matched (`0` mismatches). Report at `.raven/parity/report.json` |
| `mise run test` | PASS (exit 0, 308.33s) | Offline (no downloads); `verify:packages`, `verify:safety`, `build:ir`, `build_paths` (43), `test_harness_timeout` (2), `core/text` (4), `core/request` (2), `tools/odin_scan` (3), `model` (2), `model/bpe` (3), `model/zenz` (5), `cmd/konbu-model` (1), `tests/coverage_negative.py` (21) all passed with 0 memory leaks |
| `mise run coverage` | PASS (exit 0, 221.38s) | All thresholds 100.00% OK (`core_entries=100%`, `core_mapped=100%`, `mapped_passed=100%`, `procs_with_killed_mutant=100%`, `mutants_killed=100%` 42/42, `obligations_covered=100%` 14/14, `model_actions_reached=100%` 7/7, `quint_branches_reached=100%` 50/50) |

## Unverified / Deferred to Later Slices

- Metal backend (`model/zenz/metal`) and whole-request GPU/CPU idle/keep-awake energy benchmarking belong to `S09-metal` (the `f16` matrices section is already generated and verified in `konbu.weights` for S09).
- End-to-end conversion quality (`eval:context`, `eval:keys`) with worker integration belongs to `S08-context`.
- Floating-point inference and file I/O are intentionally outside Lean/Quint scope per design 8.8 and 15.3, verified instead by full-precision parity, conformance, and unit tests.

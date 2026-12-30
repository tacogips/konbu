# Independent Implementation Review: S07-default-model

Date: 2026-12-27  
Slice: `S07-default-model` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S07-default-model.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R7), [design.md](../design.md) (Sections 3, 4.3, 6, 8, 15), `.raven/workflow/verify.log`, `.raven/coverage/report.json`, `.raven/parity/report.json`.

**Decision: Approved** — 0 high, 0 medium, 4 low findings.

---

## Acceptance Check

1. **`mise run model:fetch`, hashes, sections, rounding count & atomic replacement**: Met.
   - `mise.toml` invokes `konbu-model fetch zenz-v3.5-xsmall --dir .raven/models`.
   - `models/models.json` pins `Miwa-Keita/zenz-v3.5-xsmall` rev `d67a9356f6c6fa87c3968598f361ef5b57c585a5` with exact size (`62,409,640`) and SHA-256 (`63e6a354f3b51808221ab8165417f9d8800810c6c75c1cef922ba3aea80a43e9`) matching design 8.1, plus sizes/SHA-256 for `vocab.json`, `merges.txt`, `config.json`, `tokenizer_config.json`, and published licence metadata.
   - Direct inspection of `.raven/models/zenz-v3.5-xsmall/konbu.weights` (`120,422,400` bytes, 178 tensors) confirmed magic `KNBWGHT1`, adapter `zenz-hc4`, source SHA-256, and all four 16 KB page-aligned sections per design 4.3: `engram_f16` (33.55 MB), `matrices_f16` (28.84 MB), `matrices_f32` (57.67 MB), `tokenizer` (0.30 MB).
   - Independent NumPy verification on `model.safetensors` matched the printed rounding count exactly: `1695` total (`engram=1231`, `matrices=464`).
   - `fetch_model` (`cmd/konbu-model/main.odin:212-369`) downloads via `/usr/bin/curl --proto =https` into an isolated `.staging-<pid>-<nsec>` directory on the same filesystem, verifies size & SHA-256 on all files, converts, runs a verification `open_weights`, and publishes via atomic `posix.rename`. `cmd/konbu-model/fetch_test.odin` verifies wrong-hash, cut-file, valid fetch, and failed re-fetch preserving the existing usable model.
2. **Full-precision parity on 200 prompts & reused-vs-fresh agreement**: Met.
   - `mise run model:parity` converts the pinned safetensors to F32 GGUF via pinned `llama.cpp-azookey/convert_hf_to_gguf.py --outtype f32` and evaluates with F32 KV cache (`GGML_TYPE_F32`, `flash_attn = false`, CPU) on 200 unique prompts in `tests/model/parity_prompts.txt` (194/199 consecutive pairs sharing prefixes, 62 extensions, 1 shrink).
   - Results from `.raven/parity/report.json` and `verify.log`: 0 token mismatches, 0 argmax mismatches, and all 7 comparisons within tolerances fixed at ~2× first-run max diff in `tests/model/tolerances.json` (well below the 0.05 cap): `ref_vs_acc_fresh=1.077e-4`, `ref_vs_acc_reuse=1.108e-4` (<= `2.22e-4`), `ref_vs_plain_fresh=7.057e-5`, `ref_vs_plain_reuse=7.057e-5` (<= `1.42e-4`), `acc_fresh_vs_reuse=3.409e-5`, `plain_fresh_vs_reuse=0.0` (<= `6.82e-5`), `acc_vs_plain=8.249e-5` (<= `1.65e-4`). Direct check confirmed 0 NaN/Inf values across all 6,000,000 logits in `.raven/parity/*.bin`.
   - The log prints `Largest reference logit difference: 1.108050e-04`.
3. **Conformance suite (fake, tiny synthetic zenz, real zenz)**: Met.
   - `model/conformance.odin` checks bad-file errors (missing, truncated, wrong-model), `Info`, repeated calls, candidate-order invariance, reused-vs-fresh agreement (extending and shrinking prefixes), `Cancelled` and `Deadline` recovery, empty context, 16 candidates, over-long context truncation, and over-long reading rejection.
   - Passes on `fake_adapter()` (`model/model_test.odin`), on `plain_adapter()` and `accelerate_adapter()` with tiny synthetic weights (`model/zenz/zenz_test.odin`, which also verifies trie log-prob matches step-by-step `forward_raw_tokens`), and on both backends with real weights in `mise run model:conformance`.
4. **Zero-copy mapped f32 matrices, Plain vs Accelerate agreement & linked library check**: Met.
   - `model/zenz/weights.odin:354-365` mmaps only `engram_f16`, `matrices_f32`, and `tokenizer` (~91.52 MB mapped; `matrices_f16` not mapped on CPU), and both `linear_plain` and `linear_accelerate` (`cblas_sgemm` in `matmul_darwin.odin`) read directly from the mapped `f32` slices without copying.
   - Plain vs Accelerate agrees within recorded tolerance (`8.249e-5 <= 1.65e-4` on 200 prompts; `4.578e-5` on 16-candidate log-probs).
   - `scripts/parity.py:check_linked_libraries` inspects `konbu-model` with `/usr/bin/otool -L` and confirms only 3 macOS system libraries (`Accelerate`, `Foundation`, `libSystem.B.dylib`), with no `llama.cpp`, `ggml`, or other runtime.
5. **Vocabulary & OOV tokenizer parity**: Met.
   - Direct inspection of `vocab.json` confirmed 6,000 entries = 4 special tokens + 5,398 single-character tokens + 598 partial-UTF-8 tokens (0 multi-character tokens, 0 cross-character merges in `merges.txt`).
   - All 5,398 single-character vocabulary tokens plus 18 OOV characters (including space, PUA markers, rare/plane-2 kanji, emojis, and non-Japanese scripts) matched `llama_ref` with 0 mismatches (`5416/5416`).
6. **16-candidate Accelerate latency & cancel bound**: Met.
   - `mise run model:conformance` measured 16 real candidates across 25 iterations (varying reading each iteration) on Accelerate at `p50=10.404 ms` (`<= 20 ms`) with `loadavg=41.65 37.23 31.37`.
   - Cancel-within-one-trie-level (`levels=1`) is verified on both tiny synthetic weights (`model/zenz/zenz_test.odin`) and real weights (`cmd/konbu-model/main.odin`).
7. **Offline `mise run test` & safety**: Met.
   - All S07 unit tests (`model`, `model/bpe`, `model/zenz`, `cmd/konbu-model`) were independently re-run offline with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and passed (11/11 tests, 0 leaks, 0 bad frees).
   - `verify:packages` and `verify:safety` (`odin safety: 36 files, 0 findings`, `-vet-nil-deref -vet-uninitialized -vet-atomic-access`) pass; no global mutable state in engine/adapter; `cancel` read with `.Acquire`; UTF-8 character boundaries preserved in `diverge_at` byte offsets; `logits_summary` computes log-sum-exp in `f64` guaranteeing `log_prob <= 0`.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **Overall**: `core_entries_pct = 100.00%` (14/14), `core_mapped_pct = 100.00%` (14/14, 0 exemptions), `mapped_passed_pct = 100.00%` (16/16), `obligations_covered_pct = 100.00%` (14/14), `procs_with_killed_mutant_pct = 100.00%` (14/14), `mutants_killed_pct = 100.00%` (42/42 counted, 0 equivalent), `model_actions_reached_pct = 100.00%` (7/7), `quint_branches_reached_pct = 100.00%` (50/50), `core_lines = 328/4533` (7.2%).
- **Lean (`core/text`)**: 7/7 procedures mapped (0 exemptions), fresh extraction, 9/9 theorems passed, 7/7 `no_fault` obligations covered, 21/21 mutants killed (0 equivalent, 0 survived).
- **Quint (`core/request`)**: 7/7 procedures mapped (0 exemptions), fresh extraction, Apalache depth 7 (`apalache_ok = true`), 7/7 actions reached, 50/50 branches reached, 7/7 fault probes passed, 3/3 witnesses reached, 21/21 mutants killed (0 equivalent, 0 survived).
- **Assessment**: Unchanged and intact at 100.00% across all metrics. Per design 3, 8.8, and 15.3, floating-point inference (`model/zenz`), compiled BPE runtime (`model/bpe`), the adapter interface (`model`), and weight fetch/conversion (`cmd/konbu-model`) intentionally reside outside `core/` and are verified by full-precision reference parity, conformance, and unit tests. No core procedure was added without mapping, no exemption was added, and no test, threshold (`coverage/thresholds.json`), or proof was weakened.

---

## Findings

### Low Severity

#### L1 (Low) — `compare_eval` in `scripts/parity.py` does not reject `NaN` logits
- **File and lines**: `scripts/parity.py:157-170`
- **Evidence**: In `compare_eval`, `d = abs(vr - vt)` followed by `if d > local_max:` evaluates to `False` when either `vr` or `vt` is `NaN`. If a non-argmax logit became `NaN`, `max_diff` would remain finite and `<= tol` could still pass. Direct inspection confirmed 0 non-finite values across all 6,000,000 logits in `.raven/parity/*.bin` for this slice.
- **Required change**: Check `not (math.isfinite(vr) and math.isfinite(vt))` inside `compare_eval` and immediately record a failure (e.g., set `max_diff = math.inf` or count non-finite logits and require `non_finite == 0`).

#### L2 (Low) — `open_with_backend` sizes `batch_cap` to `max_seq` rather than `max(max_seq, model.MAX_CANDIDATES)`
- **File and lines**: `model/zenz/engine.odin:253`
- **Evidence**: `validate_config` (`model/zenz/weights.odin:267`) accepts `max_seq` down to `1`, whereas `run_trie_level` processes up to `B = model.MAX_CANDIDATES` (16) trie nodes in one batch. For any synthetic model with `max_seq < 16` receiving 16 candidates, slicing `eng.residual[:B * S * H]` would panic on bounds. Not reachable for `zenz-v3.5-xsmall` or the test fixtures (`max_seq = 256`).
- **Required change**: Pass `max(max_seq, model.MAX_CANDIDATES)` to `alloc_batch_scratch` (or enforce `c.max_seq >= model.MAX_CANDIDATES` in `validate_config`).

#### L3 (Low) — Unchecked `u64` addition on untrusted header offsets in `open_weights`
- **File and lines**: `model/zenz/weights.odin:217,239,252`
- **Evidence**: `mmap_section` checks `sec.offset + sec.length > file_size` and `slice_f32_checked`/`slice_f16_checked` check `byte_off + byte_len > u64(r.len)`. On a malformed header with offsets near `max(u64)`, unsigned addition can wrap.
- **Required change**: Check `sec.offset > file_size || sec.length > file_size - sec.offset` (and similarly `byte_off > u64(r.len) || byte_len > u64(r.len) - byte_off`).

#### L4 (Low) — `is_sentence_end` in `model/zenz/tokenizer.odin` omits halfwidth `｡` (U+FF61)
- **File and lines**: `model/zenz/tokenizer.odin:23-25`
- **Evidence**: `core/text/text.odin:149-151` treats `｡` (U+FF61) as sentence-ending punctuation alongside `。`, `？`, `！`, `?`, `!`, whereas `model/zenz/tokenizer.odin:24` omits U+FF61.
- **Required change**: Add `r == '｡'` (`0xFF61`) to `is_sentence_end` so right-context sentence trimming matches `core/text.sentence_end`.

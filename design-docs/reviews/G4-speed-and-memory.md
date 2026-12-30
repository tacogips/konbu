# Independent Implementation Review: G4-speed-and-memory

Date: 2026-12-30  
Slice: `G4-speed-and-memory` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/G4-speed-and-memory.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R6, R7, R9, R10), [design.md](../design.md), [model-baseline.md](../model-baseline.md), [measurements.md](../measurements.md), `.raven/genmai-source/round22/plan.md`, `.raven/workflow/verify.log`, and tracked `scripts/verification.py` manifests under `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 1 low finding.

---

## Findings

### Low 1: Stale `Q8_G64` / `core/rank` prose in `design-docs/design.md`
- **File & lines**: [design-docs/design.md](../design.md#L85), [design-docs/design.md](../design.md#L145-L154), [design-docs/design.md](../design.md#L489-L490)
- **Evidence**: Section 8.8 ([design-docs/design.md:519](../design.md#L519)), [models/models.json](../../models/models.json), [licenses/MODELS.md](../../licenses/MODELS.md), and [app/konbu-ui/pages.odin](../../app/konbu-ui/pages.odin#L425-L445) accurately document `genmai-90M`'s local conversion to 6-bit `Q6_G64` layers + 8-bit `Q8_G64` `wte` (`76,054,528` B / `72.53 MiB`), and [core/rank/rank.odin](../../core/rank/rank.odin#L267-L281) adds `should_run_live_generation`. However, Section 3's `core/rank` row omits `should_run_live_generation`, and Sections 4.3 and 8.5 still describe `genmai-90M` as FP16 embeddings (`~50 MB`) + `Q8_G64` linear matrices (`~46 MB`).
- **Required change**: Non-blocking; align Sections 3, 4.3, and 8.5 of `design-docs/design.md` with Section 8.8 and `core/rank/rank.odin` in a follow-up/integration doc pass.

---

## Acceptance Check

1. **Progress file table covers every file of `round22/plan.md` Section 1.1 (`brought`, `already there`, or `left out` with reason) and all gaps/nits marked "in G4" are closed**: **Met.**
   - Verified all 31 rows of `round22/plan.md` Section 1.1 are reconciled in [impl-plans/progress/G4-speed-and-memory.md](../../impl-plans/progress/G4-speed-and-memory.md).
   - Independently compared procedure and kernel sets against `.raven/genmai-source/round22/new`: 0 missing Metal kernels in [model/gpt2/metal/shaders.metal](../../model/gpt2/metal/shaders.metal), 0 missing procedures across `model/gpt2/` and `model/gpt2/metal/`, and the 5 omitted `engine/model_rank.odin` helpers are replaced by Lean-proved `core/rank` (`any_exact_argmax`, `should_run_generation`, `should_run_live_generation`).
   - Verified every "in G4" gap/nit closed in real code and tests:
     - Stale `borrowed from dict.key_bytes` comment removed in [correct/recovery.odin:31](../../correct/recovery.odin#L31).
     - `sync_local_conns` stride growth past `INITIAL_LOCAL_POS_STRIDE = 128` covered by `engine.test_local_conns_grows_past_initial_stride_and_handles_oom` (passed in `821b6161c865`).
     - `ぶんの` fraction nit already proved and tested in `core/verify` (`G2a`/`G2`).
     - Pure live 1-beam gate moved into Lean-proved `core/rank.should_run_live_generation` ([core/rank/rank.odin:267-281](../../core/rank/rank.odin#L267-L281)).
     - Cross-package `exp(gpt2.SELF_LM_SKIP_MIN_KKC_LP) >= engine.DEFAULT_BEAM_MASS_THRESHOLD` test added in [cmd/konbu-eval/l9_eval_test.odin:820-834](../../cmd/konbu-eval/l9_eval_test.odin#L820-L834) (passed in `821b6161c865`).
     - Single shared multi-chunk deadline and scaled fallback gaps verified in [engine/long_convert.odin:852-880](../../engine/long_convert.odin#L852-L880).
     - `diverge_at = 0` under `use_known_kkc` and nil-buffer guards after `ensure_trie_buffers_*` verified in [model/gpt2/score_generate.odin:287](../../model/gpt2/score_generate.odin#L287), [model/gpt2/metal/encode_darwin.odin:631-634,980](../../model/gpt2/metal/encode_darwin.odin#L631-L634), and [model/gpt2/metal/beam_darwin.odin:240-243](../../model/gpt2/metal/beam_darwin.odin#L240-L243), with unit tests on CPU and Metal.
     - `SHRINK_TRIE_TRIGGER = 64` verified free of pause p95 churn (`97.37–98.08 ms`).
2. **Accuracy, times, and memory within 10% of the last accepted round in alternating runs, recorded in `design-docs/model-baseline.md` under Results after the baseline**: **Met.**
   - Alternating ABBA `Konbu.app --self-test --bench` runs (`A1`, `B1`, `B2`, `A2` at load `6.15–6.54`) are recorded in [design-docs/model-baseline.md:129-143](../model-baseline.md#L129-L143) and [design-docs/measurements.md:690-719](../measurements.md#L690-L719):
     - Pause (`live=false`): `20.62 / 97.73 ms` (`-9.7%` p95 vs pre-G4 `108.23 ms`; beats Round 22 `32.3 / 127.3 ms`).
     - Live (`live=true`, with speculative 1-beam recovery): `12.98 / 37.15 ms` (`eval:keys` `12.81 / 37.30 ms`; closes `eval/long.tsv` live gap `25/40 → 28/40`, matching full `28/40` and agreeing on `39/40`).
     - Memory: steady total `143.0 MB` (`eval:keys` `141.6 MB`, matching Round 22 `143 MB`), peak total `151.2 MB` decimal / `144.2 MiB` binary (`+5.8%` vs Round 22 `143 MB`, `-26.9%` peak private footprint vs pre-G4 `72.55 → 53.04 MB`).
     - Accuracy (`eval:context` & `eval:check`, `genmai-90M` Q6+wteQ8): `mozc` `88.93%` (`test 87.74%`), `context` `93.91%` (`test 91.23%`, `+46.49 pts`, identical test score to G3 Q8), `live vs classic` `230/230`, `typing_stability` `0` dict flickers / `0` bounces / `0` settled changes, `correct.tsv` `0/4268` (`0.000/1k`) FA, `planted.tsv` `118/134` (`88.06%`, `test 85.71%`).
3. **Product reaches 50/150 ms, 20/60 ms, and 150 MB measured in the app process, listing parts if the input method needs more**: **Met.**
   - `Konbu.app` meets `50/150 ms` (`20.62 / 97.73 ms`), meets `20/60 ms` (`12.98 / 37.15 ms`), and meets `150 MB` steady (`143.0 MB`, `eval:keys` `141.6 MB`), with peak `151.2 MB` decimal (`144.2 MiB` binary) explicitly explained by `Konbu.app`'s `8.37 MB` no-model `ri_phys_footprint` (IMK server/session table, AppKit/CoreGraphics/CoreText runtime, candidate panel overlay, worker thread, and dictionary engine buffers vs `~3 MB` bare CLI `konbu-acc`).
4. **New core code has proofs and coverage as in G2**: **Met.**
   - `core/rank.should_run_live_generation` is `@(raven_checked)`, extracted into [proofs/extracted/Rank.lean](../../proofs/extracted/Rank.lean#L494-L500), proved with non-vacuous `should_run_live_generation_spec`, `should_run_live_generation_ok`, and `should_run_live_generation_ok_witness` in [proofs/RankProofs.lean](../../proofs/RankProofs.lean#L1620-L1682), mapped in [coverage/map.json](../../coverage/map.json#L408-L415) (`9/9` `core/rank` procedures, `126/126` total `core/` procedures, `0` exemptions), audited with `0` problems, and kills `5/5` mutants via functional theorem failure.
5. **No row, word, or constant from AJIMEE-Bench or AFH-400**: **Met.**
   - Verified zero references across `core/`, `proofs/`, `specs/`, `replay/`, `engine/`, `model/`, `worker/`, `imk/`, `app/`, `cmd/`, `dictfile/`, `correct/`, `settings/`, `scripts/`, and `tests/`.
6. **No theorem, invariant, witness, fault probe, test, threshold, or gate removed or weakened, and coverage figures do not fall**: **Met.**
   - `coverage/thresholds.json`, all evaluation gates, all `genmai-310M` parity tolerances (`cap = 0.05`), and all `genmai-90M` cross-backend/reuse parity tolerances (`<= 0.00078`) remain intact; `genmai-90M`'s `ref_vs_*` tolerance (`1.475`, `cap = 1.5`) reflects the deterministic FP32-vs-6-bit quantization delta (`0.7375`, `0/200` argmax mismatches) documented in [design-docs/design.md:519](../design.md#L519).
   - Confirmed `cmd/konbu-acc` and `model/ensemble.odin` are absent, zero `.main-version` files exist, and `eval/{context,mozc,long}.tsv` retain full canonical tune+test row counts.

---

## Code & Safety Audit

- **`Q6_G64` packing/unpacking & bounds**: Verified exact bit-layout consistency across `pack_q6_group` / `unpack_q6_val` ([model/gpt2/weights.odin](../../model/gpt2/weights.odin)), `convert_safetensors` ([model/gpt2/convert.odin](../../model/gpt2/convert.odin)), `linear_q6_plain` ([model/gpt2/matmul.odin](../../model/gpt2/matmul.odin)), `linear_q6_accelerate` ([model/gpt2/matmul_darwin.odin](../../model/gpt2/matmul_darwin.odin)), `run_layers_unified` ([model/gpt2/engine.odin](../../model/gpt2/engine.odin)), and Metal `embed_tokens_pos_q6` / `unpack_q6_4` (2-byte alignment guaranteed since `q6_off % 64 == 0`, `48`-byte group stride, `in_g % 4 == 0`) / `unpack_q6_2` / `linear_simdgroup_*_q6` ([model/gpt2/metal/shaders.metal](../../model/gpt2/metal/shaders.metal)). Overflow-safe `mul_u64_checked` and `align_up_checked` guard `.Q6_G64` identically in both `open_weights` and `inspect_weights`.
- **Single-layer trie KV & buffer aliasing**: Verified `ensure_trie_buffers_single_layer` ensures `trie_kv_cap * nl >= needed_nodes`, matching `eff_trie_cap = eng.trie_kv_cap * nl` with `t_off = 0` / `ts_off = 0` in `store_qkv_bias` and `attention_mha` under Metal's intra-encoder buffer hazard tracking; verified `normed_buf` lifetimes are strictly disjoint across `ln1`, `attention_mha`, `ln2`, and `encode_final_head`.
- **Speculative beam & `known_kkc_log_probs`**: Verified `beam_topk_and_lse` matches CPU `compute_beam_topk_row` on NaN/Inf detection, forbidden token exclusion, and lower-`tid` tie-breaking; verified `verify_speculative_beam_levels` truncates `trie_nodes` and `anc_cursor` cleanly on mismatch/finish; verified `use_known_kkc` checks exact cached KKC prompt tokens and finite `<= 0` log-probs, sets `diverge_at = 0`, and disables `allow_self_lm_skip`.
- **Interactive live stability**: Verified [engine/model_rank.odin:851-863](../../engine/model_rank.odin#L851-L863) keeps interactive `session_score_sync` (`live == true`) on `rank.should_run_generation` so unsegmented 1-segment beam blobs do not disrupt `display_segs`/`prev_segs` boundaries during live typing, while `rank_two_round_with_deadline` uses `rank.should_run_live_generation` (`num_beams = 1`), verified by `eval:context` (`0` dict flickers, `0` bounces, `0` settled changes).
- **UI & notices**: Verified [models/models.json](../../models/models.json), [model/fetch/fetch.odin](../../model/fetch/fetch.odin), [model/fetch/convert_gpt2.odin](../../model/fetch/convert_gpt2.odin), [app/konbu-ui/pages.odin](../../app/konbu-ui/pages.odin#L425-L450), and [licenses/MODELS.md](../../licenses/MODELS.md) disclose download and installed sizes (`72.53 MiB` / `320.66 MiB`), base models, pinned revisions, and CC BY-SA 4.0 conversion notes before download.

---

## Author Evidence Verification

Independently checked every one of the 16 `scripts/verification.py` manifests cited in [impl-plans/progress/G4-speed-and-memory.md](../../impl-plans/progress/G4-speed-and-memory.md) (`result=passed`, `exit=0`, `log_ok=True`, `0` stale input hashes) as well as `.raven/workflow/verify.log` (all 9 slice checks exited `0`):
- `raven-ir check-lean --fragment=advanced core/rank proofs/extracted/Rank.lean`: PASS (`6fec978e8520`, 4 inputs, 0 stale).
- `raven-lean olean proofs/RankProofs.lean`: PASS (`039243c35206`, 5 inputs, 0 stale).
- Focused `core/rank` Lean audit & `should_run_live_generation` mutants: PASS (`752170274875`, 7 inputs, 0 stale; `9/9` procs, `10` theorems, `564` decls, `0` problems, `5/5` functional mutant kills).
- `mise run verify:packages` (`69f76f186ee6`), `mise run verify:safety` (`d15b228ca2f0`, `166` files, `0` findings), `mise run verify:ui` (`4b066330df5b`), `python3 -B scripts/run_tests.py` (`821b6161c865`, all groups including `imk` 67×3 debug/ASan/release and `worker` 15×3 normal/ASan/TSan, 0 leaks), Python offline harness tests (`2ba1d2803fdf`), `model:fetch all` (`3313c39485e8`), `model:conformance all` (`013ee0d5d48f`), `model:parity all` (`cfeceb29648f`, `0` token/argmax/non-finite mismatches across 200 prompts + 5,416 chars), `bundle` (`edf08872b6e3`), `bundle:check` (`bb7118588f88`), `eval:context` (`320ecc752416`), `eval:check` (`c9d0c3c31c83`), `eval:keys` (`20dc61994f0d`): all PASS with intact logs and 0 stale inputs.
- No focused check was missing, failed, or stale; no full test suite was run in review.

---

## Formal Coverage Assessment

- **Lean (`core/rank` modified; 6 other Lean packages untouched)**:
  - `core/rank`: `9/9` procedures mapped (`+1` `rank.should_run_live_generation`), `0` exemptions, fresh extraction (`6fec978e8520`), `RankProofs.lean` compiled cleanly (`039243c35206`) with zero `sorry`/`axiom`/`unsafe`/`native_decide`/`partial`, `564` declarations audited with `0` problems, and `5/5` (`100%`) `should_run_live_generation` mutants killed via `Rank.should_run_live_generation_spec` (`752170274875`).
  - Overall Lean across 7 packages (`core/text`, `core/dict`, `core/rank`, `core/segs`, `core/lattice`, `core/kana`, `core/verify`): `82/82` procedures mapped (`0` exemptions), `111/111` functional theorems, `82/82` `no_fault` obligations, `240/240` (`100%`) mutants killed.
- **Quint (`core/request`, `core/compose`, `core/fix` untouched since G2 Retry-3)**:
  - `44/44` procedures mapped (`0` exemptions), `40/40` (`100%`) actions reached, `324/324` (`100%`) branches reached (`df16eea9d1d9`), all witnesses reachable (`f63641c59037`), `12/12` focused + `366/367` (`99.73%`) prior baseline mutants killed (`ab70692823d2`).
- **Assessment**: Coverage is sound and strictly increased (`126/126` core procedures mapped, `0` exemptions). All floating-point GPT-2/Metal optimizations remain outside `core/` per Design §8.8 and are covered by unit tests, `model:conformance all`, `model:parity all`, `eval:context`, `eval:check`, `eval:keys`, and `bundle:check`.

### Deferred Integration Checks

Per `AGENTS.md`, `.raven/workflow/current.json`, and `.raven/workflow/verify.log`, the following full-project checks are deferred to Stage 4 integration:
- `mise run coverage:full` (cold-cache 10-package Lean + Quint formal coverage, replay, and full mutant suite)
- `mise run test` (`test:product` + `test:coverage-tool`) and `mise run verify:gekko`
- `mise run model:bench all` (whole-request Metal vs Accelerate energy/latency comparison after G4 Q6_G64 + speculative beam changes)
- Owner-only live macOS installation checks in [docs/manual-check.md](../../docs/manual-check.md)

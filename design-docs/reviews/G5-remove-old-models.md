# Independent Implementation Review: G5-remove-old-models

Date: 2026-12-30  
Slice: `G5-remove-old-models` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/G5-remove-old-models.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R7, R10), [design.md](../design.md), [model-baseline.md](../model-baseline.md), [measurements.md](../measurements.md), [docs/adapters.md](../../docs/adapters.md), `.raven/workflow/verify.log` (`2026-12-30 11:47`), tracked `scripts/verification.py` evidence records (all 15 hashes verified against the current tree), `.raven/eval/{context,check,keys}.json`, `.raven/bench/{genmai-90M,genmai-310M}.json`, and `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Findings

None.

---

## Acceptance Check

1. **`model/zenz`, `model/rwkv`, Metal parts, converters, reference scripts, manifest entries, and tasks are gone; no code, test, task, notice, or active document refers to them as something konbu can run; historical measurements stay in `measurements.md` and `model-baseline.md`**: **Met.**
   - Confirmed deletion of `model/zenz/`, `model/rwkv/` (and their `metal/` subpackages), `model/fetch/convert_zenz.odin`, `model/fetch/convert_rwkv.odin`, `cmd/konbu-model/adapter_zenz.odin`, `cmd/konbu-model/adapter_rwkv.odin`, `scripts/rwkv_ref.py`, `tests/model/llama_ref.cpp`, and `tests/model/llama-build-requirements.txt`.
   - Full repository search confirmed zero remaining code, tests, tasks, notices, or active documentation treating `zenz-v3.5-xsmall` or `nagamochi-v1-stage2` as runnable models. Retained references are exclusively:
     - Legally required CC BY-SA 4.0 upstream base-model attributions (`Miwa-Keita/zenz-v3.2-small-gguf` for `genmai-90M`, `Miwa-Keita/zenz-v2.5-medium` for `genmai-310M`) in [models/models.json](../../models/models.json), [licenses/MODELS.md](../../licenses/MODELS.md), [scripts/bundle.py](../../scripts/bundle.py#L369-L370), [model/fetch/fetch_test.odin](../../model/fetch/fetch_test.odin#L754-L761), and [app/konbu-ui/ui_test.odin](../../app/konbu-ui/ui_test.odin#L1250-L1254).
     - Legacy settings migration (`settings/settings.odin`, `settings/settings_test.odin`, `app/konbu-ui/ui_test.odin`) explicitly required by acceptance #5.
     - Forbidden-runtime linkage guard `"llama"` in [scripts/parity.py](../../scripts/parity.py#L99).
     - Historical measurements and design records in [design-docs/measurements.md](../measurements.md), [design-docs/model-baseline.md](../model-baseline.md), and the historical design/probe tables of [design-docs/design.md](../design.md).
2. **Dead shared code used only by old models removed; shared code used by genmai stays in one place; LOC, bundle size, and `mise run test` time before/after reported**: **Met.**
   - Removed `bpe.parse_gpt2_files` from [model/bpe/bpe.odin](../../model/bpe/bpe.odin), `Trace_Pass_Kind.RWKV_Score` from [model/model.odin](../../model/model.odin), `Convert_Stats.rounded_engram` from [model/fetch/fetch.odin](../../model/fetch/fetch.odin) and [cmd/konbu-model/main.odin](../../cmd/konbu-model/main.odin), and llama.cpp/RWKV parity helpers from [scripts/parity.py](../../scripts/parity.py).
   - Shared `model/context.odin`, `model/conformance.odin`, `model/bpe`, `model/fetch`, and `cmd/konbu-model/registry.odin` remain single-source.
   - Independently verified after-G5 metrics against the tree and `bin/Konbu.app`: exact match on `model/` (`15,495`), `cmd/` (`16,228`), `scripts/` (`6,082`), `tests/` (`5,097`), `app/` (`9,163`), and `bin/Konbu.app` total bytes (`26,172,967 B`, `konbu-model` `885,984 B`, `konbu-ui` `1,443,072 B`, `konbu` `1,647,760 B`, `konbu.dict` `22,151,168 B`), plus before/after `test:product` timing (`~74 s` -> `48.70 s`, with load averages and pre-existing `tests/test_verification.py` failure honestly noted) in [impl-plans/progress/G5-remove-old-models.md](../../impl-plans/progress/G5-remove-old-models.md) and [design-docs/measurements.md](../measurements.md).
3. **Adapter interface stays small and documented; fake third adapter bound through the same table without shared-code edits; `docs/` has a one-page adapter guide**: **Met.**
   - [docs/adapters.md](../../docs/adapters.md) concisely documents `model.Adapter`, invariants, `konbu.weights` common header, package boundaries, registration points, and verification commands (66 lines), linked from [README.md](../../README.md) and [design-docs/design.md](../design.md).
   - `test_m4_registry_unknown_adapter_and_third_binding` ([cmd/konbu-model/model_tools_test.odin](../../cmd/konbu-model/model_tools_test.odin#L571-L734)) binds `mock-third` through `Adapter_Binding` without editing shared code and exercises fetch, conformance, tokenize, parity-eval (including simulated Metal fallback rejection), and dual-workload bench (both shipped-only and `--include-plain`).
4. **Checks/gates run with `genmai-90M` at unchanged thresholds; shared-behaviour tests migrated rather than dropped; progress file inventories every removed test**: **Met.**
   - `eval:context`, `eval:check`, `eval:keys`, `model:fetch all`, `model:conformance all`, `model:parity all`, `verify:ui`, `bundle`, `bundle:check`, `verify:packages`, and `verify:safety` all pass with `genmai-90M` (and `genmai-310M` for `model:*`) and unchanged gates/thresholds (verified in `.raven/eval/{context,check,keys}.json`, `tests/model/tolerances.json`, and `.raven/workflow/verify.log`).
   - Hardened `model/gpt2/engine.odin` (`run_layers_unified` post-layer `check_stop` + `on_layer_done`) and `model/gpt2/metal/encode_darwin.odin` (`score_trie_pass` post-GPU `check_stop` + `on_gpu_complete`) so cancellation/deadlines asserted during the final CPU layer or GPU pass never return `.Done` while leaving valid caches usable.
   - Verified all migrated tests in [model/model_test.odin](../../model/model_test.odin), [model/gpt2/gpt2_test.odin](../../model/gpt2/gpt2_test.odin#L1459-L1632), [model/gpt2/metal/metal_test.odin](../../model/gpt2/metal/metal_test.odin#L1590-L1859), [model/fetch/fetch_test.odin](../../model/fetch/fetch_test.odin), [cmd/konbu-model/fetch_test.odin](../../cmd/konbu-model/fetch_test.odin), [app/konbu-ui/ui_test.odin](../../app/konbu-ui/ui_test.odin), and [tests/test_model_fetch_lifecycle.py](../../tests/test_model_fetch_lifecycle.py), and verified the complete removed-test inventory in [impl-plans/progress/G5-remove-old-models.md](../../impl-plans/progress/G5-remove-old-models.md).
5. **Old settings files and old model files on disk do no harm**: **Met.**
   - [settings/settings.odin](../../settings/settings.odin) and [app/konbu-ui/ui_test.odin](../../app/konbu-ui/ui_test.odin#L1201-L1269) preserve G3 legacy settings migration (`zenz-v3.5-xsmall` and `nagamochi-v1-stage2` load as `genmai-90M` with a Settings note without overwriting `settings.json` until save).
   - Verified `.raven/models/` retains `zenz-v3.5-xsmall`, `nagamochi-v1-stage2`, and earlier model directories untouched while all `model:*`, `eval:*`, and `bundle:check` commands succeed.
6. **`model:bench` measures shipped backends by default, plain CPU only behind its own flag, with comparable shipped-backend figures**: **Met.**
   - [cmd/konbu-model/bench.odin](../../cmd/konbu-model/bench.odin) and [mise.toml](../../mise.toml#L244-L266) default `include_plain = false` (`metal`, `metal+keep_awake`, `accelerate`) and add `--include-plain` for `.Plain`, tested for both modes in [cmd/konbu-model/model_tools_test.odin](../../cmd/konbu-model/model_tools_test.odin#L664-L734).
   - Verified `.raven/bench/genmai-90M.json` (`276.17 s` vs G1 `600.18 s`, Metal 120ms p95 `34.96` / `36.66 ms` vs G1 `45.74` / `28.53 ms`, 3 backends, `include_plain: false`) and `.raven/bench/genmai-310M.json` (`393.19 s` vs G1 `800.88 s`, Metal 120ms p95 `87.27` / `58.87 ms` vs G1 `93.28` / `71.79 ms`, 3 backends, `include_plain: false`).
7. **No theorem, invariant, witness, fault probe, threshold, or gate weakened, and coverage figures do not fall**: **Met.**
   - Verified zero files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified during `G5-remove-old-models`.

---

## Author Evidence & Correctness Review

- Verified `.raven/workflow/verify.log` exited `0` on all 12 listed slice checks: `verify:packages` (`119` production files), `dict:build`, `model:fetch all`, `model:conformance all`, `model:parity all` (`0` mismatches on both `genmai-90M` and `genmai-310M`), `eval:context`, `eval:check`, `eval:keys`, `verify:ui`, `bundle`, `bundle:check`, and `verify:safety` (`166` files, `0` findings).
- Independently re-verified SHA-256 hashes of every recorded input file in all 15 `scripts/verification.py` evidence records cited in [impl-plans/progress/G5-remove-old-models.md](../../impl-plans/progress/G5-remove-old-models.md): every manifest has `result == "passed"`, matching hash, intact log file, intact outputs, and `0` modified/deleted inputs (`changed=[]`). No focused repeat was required.
- Reviewed memory/thread safety and error paths in `model/gpt2/engine.odin`, `model/gpt2/score_generate.odin`, `model/gpt2/metal/encode_darwin.odin`, `model/gpt2/metal/metal_darwin.odin`, `model/gpt2/metal/beam_darwin.odin`, `model/bpe/bpe.odin`, `model/fetch/`, and `cmd/konbu-model/`: clean cancellation/deadline propagation across all scoring and beam paths, zero-copy weights preserved, `open_cbs == 0`, no memory leaks under fatal bad-memory tracking, and no foreign-callback regressions.
- Noted pre-existing out-of-scope issue honestly documented by author: `tests/test_verification.py:83` fails with `AttributeError: module 'ime_gate' has no attribute 'slice_commands'` because `.riela/workflows/konbu-ime/gate.py` (outside lane write scope) no longer defines `slice_commands`; confirmed present before G5 (`9cb6da1655cb`).

---

## Formal Coverage Assessment

- **Scope impact**: `G5-remove-old-models` touched no files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` (confirmed by mtime audit against prior slice completion).
- **Lean (unchanged; `.raven/coverage/report.json`, `passed: true`)**: 7 packages (`core/text`, `core/dict`, `core/rank`, `core/segs`, `core/lattice`, `core/kana`, `core/verify`), `81/81` core procedures mapped (`0` exemptions), `81/81` `no_fault` obligations proved, functional theorems intact, `0` audit issues.
- **Quint (unchanged; `.raven/coverage/report.json` & G2 Retry-3 logs)**: 3 packages (`core/request`, `core/compose`, `core/fix`), `44/44` core procedures mapped (`0` exemptions), `40/40` actions reached, `322/324` (`99.38%`, `324/324` in G2 Retry-3 `df16eea9d1d9`) branches reached, `365/367` (`125/125` procedures with killed mutant) mutants killed, all invariants/witnesses/fault probes unchanged.

### Deferred Integration Checks

Per `AGENTS.md`, `.raven/workflow/current.json`, and `.raven/workflow/verify.log`, the following remain deferred to Stage 4 integration:
- `mise run coverage:full` (cold-cache formal coverage over all 10 `core/` packages)
- `mise run test` (`test:product` including fixing/reconciling `tests/test_verification.py` against `.riela/workflows/konbu-ime/gate.py`, plus `test:coverage-tool`)
- `mise run verify:gekko`, `mise run eval:dict`, `mise run eval:typing`, and release soak
- Owner-only live macOS installation checks documented as `UNVERIFIED` in [docs/manual-check.md](../../docs/manual-check.md)

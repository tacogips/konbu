# Independent Implementation Review: G1-genmai-engine

Date: 2026-12-29  
Slice: `G1-genmai-engine` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/G1-genmai-engine.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R6, R7, R10), [model-baseline.md](../model-baseline.md), [design.md](../design.md) (Sections 3, 8.1–8.8), [measurements.md](../measurements.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **`model/gpt2` and `model/gpt2/metal` run `genmai-90M` and `genmai-310M` with 8-bit weights: scoring of candidates, scoring with text on the right, and generation. The CPU path stays as reference and fallback. One engine serves both sizes; combining two models is not part of the product and `model/ensemble.odin` is not taken over**: **Met.**
   - One parameterised GPT-2 engine ([model/gpt2/engine.odin](../../model/gpt2/engine.odin), [model/gpt2/score_generate.odin](../../model/gpt2/score_generate.odin), [model/gpt2/beam.odin](../../model/gpt2/beam.odin), [model/gpt2/metal/metal_darwin.odin](../../model/gpt2/metal/metal_darwin.odin), [model/gpt2/metal/encode_darwin.odin](../../model/gpt2/metal/encode_darwin.odin), [model/gpt2/metal/beam_darwin.odin](../../model/gpt2/metal/beam_darwin.odin)) runs both 12-layer/768-dim (`genmai-90M`, `101.61 MB` `Q8_G64`) and 24-layer/1,024-dim (`genmai-310M`, `336.23 MB` `Q8_G64`) weights for candidate scoring, causal Bayes Self-LM right-context scoring, and 5-beam generation.
   - CPU Accelerate and Plain Odin paths stay always linked (`scripts/verify_packages.py` enforces `model/gpt2/metal` requires `model/gpt2`, with full cross-family isolation from `model/zenz` and `model/rwkv`). `model/ensemble.odin` is absent.

2. **`models/models.json` pins both models with repository, revision, sizes, SHA-256, licence CC BY-SA 4.0 and the base models. `model:fetch` downloads, checks and converts them atomically, with progress and cancellation. Nothing but the published files is downloaded**: **Met.**
   - [models/models.json](../../models/models.json) pins `genmai-90M` (`subdiox/genmai-90M`, rev `a82a1eccd66094a394c1922de76df33de2130b8a`, base `Miwa-Keita/zenz-v3.2-small-gguf (Apache-2.0)`) and `genmai-310M` (`subdiox/genmai-310M`, rev `4faabbb5329b66eeb527a4f475e82847fddbf584`, base `Miwa-Keita/zenz-v2.5-medium (CC BY-SA 4.0)`) with exact byte sizes, SHA-256 digests, CC BY-SA 4.0 licence fields, and only the 4 published files per model.
   - [model/fetch/convert_gpt2.odin](../../model/fetch/convert_gpt2.odin) and [model/fetch/fetch.odin](../../model/fetch/fetch.odin) download, verify, convert to `Q8_G64` `konbu.weights`, validate via both `inspect_weights` and `open_weights`, and atomically rename into place with progress and cancellation.

3. **`model:conformance`, `model:parity` and `model:bench` run for both through the adapter table of I5, without a branch on a family in shared code. Parity against the published weights, run by a reference in an isolated environment under `.raven`, covers at least 200 prompts and the whole vocabulary; scores and generated texts of Metal and CPU agree within a recorded tolerance**: **Met.**
   - [cmd/konbu-model/adapter_gpt2.odin](../../cmd/konbu-model/adapter_gpt2.odin) binds `"gpt2"` into `default_adapters()` in [cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin); shared files `cmd/konbu-model/main.odin`, `cmd/konbu-model/bench.odin`, `cmd/konbu-model/registry.odin`, and `model/fetch/fetch.odin` have zero family branches.
   - [scripts/gpt2_ref.py](../../scripts/gpt2_ref.py) runs in hash-pinned `.raven/tools/parity-venv` across 200 prompts and 5,416 chars (`5,398` vocab + `18` OOV) with `0` token, `0` argmax, and `0` non-finite mismatches for both `genmai-90M` (`ref` max diff `1.664e-1` from FP32 → local `Q8_G64` quantization under documented `0.35` cap; `acc_vs_metal = 3.886e-4`, `metal_fresh_vs_reuse = 2.243e-4`) and `genmai-310M` (`ref` max diff `5.007e-4` under `0.05` cap; `acc_vs_metal = 3.116e-4`, `metal_fresh_vs_reuse = 1.923e-4`). The sharded plain-CPU evaluation in [scripts/parity.py](../../scripts/parity.py) preserves exact prompt order and 1-prompt reuse overlap for `gpt2`, deletes stale shard outputs before running, validates exact record counts in `load_eval_bin`, and is covered by [tests/test_parity.py](../../tests/test_parity.py).
   - `model:conformance all` in `.raven/workflow/verify.log` passes all 3 backends plus `gpt2_extra_conformance` for both models (`genmai-90M`: 16-cand Metal vs Acc `2.75e-4`, right-ctx `2.10e-5`, 5-beam identical 5/5 surfaces `beam_diff = 9.54e-5`; `genmai-310M`: 16-cand `5.87e-4`, right-ctx `1.81e-5`, 5-beam identical 5/5 surfaces `beam_diff = 8.11e-5`).
   - `model:bench` measurements and Design 8.6 backend decisions (`metal`, `keep_awake_ship = false`) for both `genmai-90M` and `genmai-310M` are recorded in [design-docs/measurements.md](../measurements.md) and backed by `.raven/bench/genmai-90M.json` and `.raven/bench/genmai-310M.json` (with `model:bench genmai-90M` re-run and passing in `.raven/workflow/verify.log`).

4. **Cancellation, a deadline, a GPU error, a failed allocation and a damaged weights file leave no stale state: tests inject each of them. Opening submits no GPU work**: **Met.**
   - All four prior review findings have been verified fixed:
     - Dynamic-array allocations in `open_with_backend` ([model/gpt2/engine.odin:222-235](../../model/gpt2/engine.odin#L222-L235)), `open_with_options` ([model/gpt2/metal/metal_darwin.odin:663-667](../../model/gpt2/metal/metal_darwin.odin#L663-L667)), and `build_candidate_trie` ([model/gpt2/prompt.odin:363-395](../../model/gpt2/prompt.odin#L363-L395)) check `runtime.Allocator_Error` and propagate `.Memory`/`.Failed` cleanly without mutating caches or panicking out of bounds. Both CPU (`Accelerate` and `Plain`) and Metal open OOM tests iterate to convergence (`>= 20` and `>= 5` steps respectively) with `0B` leaked, and runtime trie-growth OOM tests verify intact caches and clean recovery.
     - `validate_config` ([model/gpt2/weights.odin:270](../../model/gpt2/weights.odin#L270)) checks `u64(cfg.num_heads) * u64(cfg.head_dim) != u64(cfg.hidden_size)`, `slice_matrix_checked` and `matrix_fits` ([model/gpt2/weights.odin:157-250](../../model/gpt2/weights.odin#L157-L250), [model/gpt2/inspect.odin:63-91](../../model/gpt2/inspect.odin#L63-L91)) guard `rows * cols`, `n_groups * 2`, and `align_up(..., 64)` with `mul_u64_checked`/`align_up_checked`, and `convert_safetensors` ([model/gpt2/convert.odin:235](../../model/gpt2/convert.odin#L235)) uses `hdr_len > u64(len(sf_data)) - 8`. All damaged-file and overflow cases are covered in [model/gpt2/gpt2_test.odin:1182-1244](../../model/gpt2/gpt2_test.odin#L1182-L1244).
     - `simulate_pipeline_fail = true` fallback is tested in [model/gpt2/metal/metal_test.odin:267-276](../../model/gpt2/metal/metal_test.odin#L267-L276), and `gpt2` is included alongside `zenz-hc4` and `rwkv7` in `test_m1_rejects_simulated_metal_fallback_both_engines` ([cmd/konbu-model/model_tools_test.odin:166-288](../../cmd/konbu-model/model_tools_test.odin#L166-L288)).
     - `detect_weights_adapter` comment ([model/fetch/fetch.odin:400](../../model/fetch/fetch.odin#L400)) documents `"gpt2"`.
   - Cancellation, expired deadlines, GPU command-buffer error injection (score, raw forward, beam decode), zero GPU work on `open()` / `fits()`, and keep-awake lifecycle pass with `0B` leaked and 0 TSan warnings.

5. **The licence text, attribution and the note on the local conversion to 8 bit are in `licenses/` and in the bundle, checked by `bundle:check`**: **Met.**
   - [licenses/CC-BY-SA-4.0.txt](../../licenses/CC-BY-SA-4.0.txt), [licenses/MODELS.md](../../licenses/MODELS.md), and [licenses/README.md](../../licenses/README.md) are present, bundled by [scripts/bundle.py](../../scripts/bundle.py), and verified byte-for-byte with required attribution and `Q8_G64` conversion strings in `bundle:check`.

6. **The rules for cleaning the text around the cursor exist once and are used by every adapter; the answers of zenz and nagamochi do not change**: **Met.**
   - [model/context.odin](../../model/context.odin) owns `MAX_CONTEXT_RUNES`, `IDEOGRAPHIC_SPACE`, `is_context_pua`, `is_context_sentence_end`, `sanitize_left`, `sanitize_right`, and `has_lexical_right_context`; `model/zenz/tokenizer.odin`, `model/rwkv/prompt.odin`, and `model/gpt2/prompt.odin` all delegate to it. `zenz-v3.5-xsmall` and `nagamochi-v1-stage2` pass full conformance and parity with unchanged diffs.

7. **zenz and nagamochi keep working. The default in the settings does not change yet**: **Met.**
   - Both pass `model:fetch all`, `model:conformance all`, and `model:parity` in `.raven/workflow/verify.log`; [settings/settings.odin](../../settings/settings.odin) retains `Zenz_V3_5_XSmall` (`"zenz-v3.5-xsmall"`) as default and [models/models.json](../../models/models.json) keeps `zenz-v3.5-xsmall` first.

8. **No theorem, invariant, witness, fault probe, test, threshold or gate is removed or weakened, and the coverage figures do not fall**: **Met.**
   - No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified; existing `zenz`/`nagamochi` tolerances in `tests/model/tolerances.json` are untouched; all coverage thresholds pass at `100%` mapped (`0` exemptions).

---

## Independent Verification Commands Run

- `python3 -B .agents/odin-safety/check.py`: **PASS (exit 0)** — `odin safety: 194 files, 0 findings`.
- `python3 -B scripts/verify_packages.py`: **PASS (exit 0)** — `Darwin imports checked in 145 production files`, full cross-family isolation verified.
- `python3 -B tests/test_parity.py`: **PASS (exit 0)** — `10/10` tests OK (including prompt-shard ordering, reuse overlap, and missing-shard checks).
- `python3 -B scripts/odin-build.py test model -collection:konbu=. -o:none -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`: **PASS (exit 0)** — `4/4` tests passed, `0B` leaked.
- `python3 -B scripts/odin-build.py test model/gpt2 -collection:konbu=. -o:none -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`: **PASS (exit 0)** — `8/8` tests passed, `0B` leaked.
- `python3 -B scripts/odin-build.py test model/gpt2/metal -collection:konbu=. -o:none -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`: **PASS (exit 0)** — `11/11` tests passed, `0B` leaked.
- `python3 -B scripts/odin-build.py test model/fetch -collection:konbu=. -o:none -define:ODIN_TEST_NAMES=model_fetch.test_gpt2_manifest_and_fetch_convert_inspect -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`: **PASS (exit 0)** — `1/1` test passed, `0B` leaked.
- `python3 -B scripts/odin-build.py test cmd/konbu-model -collection:konbu=. -o:none -define:ODIN_TEST_NAMES=konbu_model.test_m1_rejects_simulated_metal_fallback_both_engines -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`: **PASS (exit 0)** — `1/1` test passed (all 3 families: `zenz-hc4`, `rwkv7`, `gpt2`), `0B` leaked.
- `python3 -B scripts/odin-build.py test model/gpt2/metal -collection:konbu=. -o:none -debug -sanitize:thread -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=gpt2_metal.test_gpt2_metal_fault_injection_gpu_alloc_and_keep_awake`: **PASS (exit 0)** — `1/1` test passed, 0 TSan warnings.
- Verified file mtimes against `.raven/coverage/report.json` (`18:37:27`) and `.raven/workflow/verify.log` (`20:06:22`), zero `.main-version` files, absence of `model/ensemble.odin`, `.raven/parity/genmai-*/report.json`, and terminal exit `0` for every check in `.raven/workflow/verify.log` (`test`, `coverage`, `verify:packages`, `model:fetch all`, `model:conformance all`, `model:parity genmai-90M`, `model:parity genmai-310M`, `model:parity zenz-v3.5-xsmall`, `model:parity nagamochi-v1-stage2`, `model:bench genmai-90M`, `bundle`, `bundle:check`, `verify:safety`).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `elapsed_seconds = 509.5`, `failures = []`):

- **Overall (10 `core/*` packages, 119 procedures)**:
  - `core_entries_pct`: `100.00%` (`119/119`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`119/119`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`147/147`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`119/119`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.71%` (`347/348` non-equivalent; `349` counted, `1` equivalent = `0.29%` `<= 10.0%`, threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (`119/119`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`37/37`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `100.00%` (`310/310`, threshold `>= 95.0%`)
  - `core_lines`: `4,324/60,540` (`7.14%`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 14`, `checked_declarations = 7,242`, `problems = []`
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`, `core/verify`)**: `78/78` procedures mapped (`0` exemptions), `7/7` proof modules verified (`reused`, always-on Lean audit passed), `101/101` functional theorems passed, `78/78` `no_fault` obligations covered, `226/226` mutants killed (`dict` `58/58`, `kana` `15/15`, `lattice` `26/26`, `rank` `19/19`, `segs` `36/36`, `text` `21/21`, `verify` `51/51`).
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `41/41` procedures mapped (`0` exemptions), `7/7` Apalache checks passed (`compose_spec` depth `4`, `fix_check_spec` / `fix_reject_spec` / `fix_apply_spec`×3 depth `4`, `request_spec` depth `7`; all `reused`), `37/37` model actions reached (`100.0%`), `310/310` branches reached (`100.0%`), `41/41` fault probes passed, `121/122` non-equivalent mutants killed (`compose` `53/54` + `1` justified equivalent in `compose.erase:111`, `fix` `44/45`, `request` `24/24`).
- **Assessment**: Coverage is sound and unchanged. `G1-genmai-engine` adds floating-point model inference and tooling outside `core/` (covered by parity, conformance, and unit tests per design §8.8), adds zero exemptions, and does not touch or weaken any `core/` procedure, Lean proof, Quint spec, replay harness, or threshold.

---

## Findings

None. All 4 findings from the prior review (unchecked dynamic-array OOM handling and open-OOM test convergence, `u32`/`u64` header/matrix validation wraps, `simulate_pipeline_fail` and `gpt2` M1 fallback-rejection test coverage, and `convert_safetensors` header-length wrap / `detect_weights_adapter` doc comment) have been resolved and independently verified.

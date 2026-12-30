# Independent Implementation Review: I5-model-tools

Date: 2026-12-29  
Slice: `I5-model-tools` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/I5-model-tools.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R7, R10), [design.md](../design.md) (Sections 8.1–8.8), [astra-6.3/model.md](astra-6.3/model.md) (M1, M3, M4), [measurements.md](../measurements.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 1 low finding.

---

## Acceptance Check

1. **Benchmark and parity stop with a message if the adapter opened another backend than the one asked for. Tests simulate a missing device and a failed pipeline for both engines. The product keeps its fallback (M1)**: **Met.**
   - [cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin#L164-L240) implements `open_checked_backend` and `open_checked_parity`, comparing `opened_ad.info(opened_h).backend` / `s.backend` against `expected_backend_name(kind)` (`"metal"` for both `.Metal` and `.Metal_Keep_Awake`, `"accelerate"` for `.Accelerate`, `"plain"` for `.Plain`), closing the handle/session and returning a diagnostic naming adapter, requested backend, and actual opened backend on mismatch.
   - Every backend open in [cmd/konbu-model/bench.odin](../../cmd/konbu-model/bench.odin#L580-L664), [cmd/konbu-model/main.odin](../../cmd/konbu-model/main.odin#L296-L545), and [cmd/konbu-model/adapter_zenz.odin](../../cmd/konbu-model/adapter_zenz.odin#L246) uses these checked helpers, rejecting mismatches before any parity or benchmark output file is created.
   - [cmd/konbu-model/model_tools_test.odin](../../cmd/konbu-model/model_tools_test.odin#L165-L274) (`test_m1_rejects_simulated_metal_fallback_both_engines`) exercises all four simulated failure combinations (`simulate_missing_device` and `simulate_pipeline_fail` across `zenz-hc4` and `rwkv7`) on `open_checked_backend` (`.Metal` and `.Metal_Keep_Awake`), `open_checked_parity`, `run_parity_eval_with_bindings`, and `run_bench_with_bindings`, verifying non-zero exit, `"backend mismatch"` diagnostic, zero output files written, zero leaks, and unchanged product CPU fallback in `zenz_metal.open_with_options` / `rwkv_metal.open_with_options`.

2. **Adapters are bound in one table inside `cmd/konbu-model`, with one file per family. Shared code for fetch, conformance, parity and benchmark has no branch on a family, an unknown adapter is refused, and a third binding in a test needs no change of shared code. The names behind `all` come from `models/models.json` (M4)**: **Met.**
   - [cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin#L108-L163) defines `Adapter_Binding` and the single thread-safe CLI registry table `default_adapters()` (initialized via `sync.once_do`), with one file per family: [cmd/konbu-model/adapter_zenz.odin](../../cmd/konbu-model/adapter_zenz.odin) and [cmd/konbu-model/adapter_rwkv.odin](../../cmd/konbu-model/adapter_rwkv.odin).
   - Shared files [cmd/konbu-model/main.odin](../../cmd/konbu-model/main.odin), [cmd/konbu-model/bench.odin](../../cmd/konbu-model/bench.odin), [cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin), and [model/fetch/fetch.odin](../../model/fetch/fetch.odin) have zero `zenz`/`rwkv` imports and zero family branches. Family converters and inspectors live in [model/fetch/convert_zenz.odin](../../model/fetch/convert_zenz.odin), [model/fetch/convert_rwkv.odin](../../model/fetch/convert_rwkv.odin), and [model/fetch/converters.odin](../../model/fetch/converters.odin).
   - Unknown adapters are explicitly refused across `model_fetch.fetch_model` (`fetch.odin:569`), `model_fetch.inspect_model` (`fetch.odin:495,514`), `cmd/konbu-model` (`main.odin:255,529,673`; `bench.odin:1027`), and [scripts/parity.py](../../scripts/parity.py#L96-L106) (`get_reference_handler`).
   - `test_m4_registry_unknown_adapter_and_third_binding` ([cmd/konbu-model/model_tools_test.odin](../../cmd/konbu-model/model_tools_test.odin#L649-L778)), `test_unknown_adapter_and_custom_converter` ([model/fetch/fetch_test.odin](../../model/fetch/fetch_test.odin#L250-L355)), and `test_manifest_all_and_unknown_adapter_rejected` ([tests/test_parity.py](../../tests/test_parity.py#L165-L194)) verify unknown-adapter rejection and run a test-only `"mock-third"` binding through shared fetch, conformance, tokenize, parity-eval, and alternating dual-workload benchmark without touching shared code.
   - Model names behind `all` are derived strictly from `models/models.json` via `resolve_target_models` / `konbu-model list --manifest models/models.json` ([cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin#L268-L295), [cmd/konbu-model/main.odin](../../cmd/konbu-model/main.odin#L80-L106)), [mise.toml](../../mise.toml#L186-L246), and [scripts/parity.py](../../scripts/parity.py#L34-L52).
   - Clean `.raven/tools/` parity provisioning ([scripts/parity.py](../../scripts/parity.py#L156-L238), [tests/model/llama-build-requirements.txt](../../tests/model/llama-build-requirements.txt), [tests/test_parity.py](../../tests/test_parity.py#L196-L237)) pins `cmake==4.5.2` and `ninja==1.13.2` with SHA-256 hashes, verifies all 5 static `llama.cpp` archives before skipping CMake, and links `llama-ref-eval` atomically via `.tmp` + `replace`.

3. **The settings window still uses the same fetch code**: **Met.**
   - [app/konbu-ui/download.odin](../../app/konbu-ui/download.odin#L219-L230) runs `model_fetch.fetch_model` on its background download thread, and [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L252-L265) uses `model_fetch.inspect_model` and `model_fetch.load_all_models` with neutral `Convert_Stats` and `config_override: rawptr` and zero family imports across `download.odin`, `scene.odin`, `pages.odin`, and `main.odin`.
   - Merge resolutions with `L7-settings-bugs`, `S08-context`, and `S11-settings-and-check-window` preserve all Check-page fields (`app/konbu-ui/scene.odin`, `app/konbu-ui/check_test.odin`) and all `L7` staging/curl/lifecycle protections with zero conflict markers or `.main-version` files.

4. **`model:bench` keeps its 27 requests and adds a fixed workload from `eval/typing.tsv` with real first-round candidates, with tries at least 24 deep and with at least 91 nodes, run in alternating order. The rule of design 8.6 is applied to the new numbers, and the decision is recorded for both models even if it changes (M3)**: **Met.**
   - [cmd/konbu-model/bench.odin](../../cmd/konbu-model/bench.odin#L215-L293) retains `legacy_27` (27 requests, 4 bursts, 16 candidates/key).
   - [models/bench_typing_workload.json](../../models/bench_typing_workload.json) adds `typing_replay`: 28 real first-round 16-candidate requests across 4 consecutive bursts verified against `eval/typing.tsv` rows `1`, `0`, `46`, and `45`.
   - Both `zenz-v3.5-xsmall` and `nagamochi-v1-stage2` in `.raven/workflow/verify.log` and `.raven/bench/*.json` report identical workload shapes: `prompt_tokens = 9/18/57/58`, `eval_prompt_rows = 4/4/21/50`, `trie_nodes = 28/73/136/137` (`>= 91`), `trie_depth = 3/11/29/30` (`>= 24`), enforced in `bench_workload_alternating`.
   - Decision backends run in alternating order across 2 repetitions (`metal -> metal+keep_awake -> accelerate -> accelerate -> metal+keep_awake -> metal -> plain`), applying Design 8.6 spacing, idle starts, energy/GPU-time reporting, and the 10%/20% decision rules (`decide_design_8_6`).
   - [design-docs/measurements.md](../../design-docs/measurements.md#L406-L465) records date, machine, build flags, load averages, both workload shapes, two full alternating runs for both models, and the Design 8.6 decisions: `zenz-v3.5-xsmall` (`metal`, `keep_awake_ship = false`) and `nagamochi-v1-stage2` (`metal`, `keep_awake_ship = false`), which also match the latest verifier run in `.raven/workflow/verify.log`.

5. **No theorem, invariant, witness, fault probe, test, threshold or gate is removed or weakened, and the coverage figures do not fall**: **Met.**
   - No files under `core/`, `proofs/`, `specs/`, `replay/`, `coverage/`, or `tests/model/tolerances.json` were modified or weakened. All coverage metrics meet or exceed thresholds at `100%` mapped (`0` exemptions).

---

## Independent Verification Commands Run

- `python3 -B .agents/odin-safety/check.py`: **PASS (exit 0)** — `odin safety: 168 files, 0 findings`.
- `python3 -B scripts/verify_packages.py`: **PASS (exit 0)** — `Darwin imports checked in 123 production files`, all dependency rules pass.
- `python3 -B tests/test_parity.py`: **PASS (exit 0)** — `9/9` tests OK (including `test_ensure_llama_build_tools_provisions_pinned_venv_when_cmake_missing`).
- `python3 -B tests/test_model_fetch_lifecycle.py`: **PASS (exit 0)** — `SIGTERM`, `SIGINT`, `SIGKILL`, stale cleanup, and `--no-f16-matrices` refusal OK.
- `python3 -B scripts/odin-build.py test model/fetch $(scripts/odin_flags.py test) -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`: **PASS (exit 0)** — `8/8` tests passed, `0B` leaked.
- `python3 -B scripts/odin-build.py test cmd/konbu-model $(scripts/odin_flags.py test) -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`: **PASS (exit 0)** — `6/6` tests passed, `0B` leaked.
- `python3 -B scripts/odin-build.py test cmd/konbu-model $(scripts/odin_flags.py test) -debug -sanitize:thread -define:ODIN_TEST_THREADS=4 -define:ODIN_TEST_NAMES=konbu_model.test_m1_rejects_simulated_metal_fallback_both_engines,konbu_model.test_m4_registry_unknown_adapter_and_third_binding`: **PASS (exit 0)** — `2/2` tests passed, 0 TSan warnings.
- `python3 -B scripts/odin-build.py test app/konbu-ui $(scripts/odin_flags.py test) -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true && python3 -B tests/test_ui.py`: **PASS (exit 0)** — `17/17` UI tests (`0B` leaked) + `konbu-ui smoke ok draws=3 gpu_completed=3 models=2`.
- Verified [models/bench_typing_workload.json](../../models/bench_typing_workload.json) against [eval/typing.tsv](../../eval/typing.tsv) (rows `1`, `0`, `46`, `45`), verified `.raven/bench/*.json` and `.raven/parity/*/report.json`, verified zero `.main-version` files and zero conflict markers, and verified all slice file timestamps (`<= 2026-12-29 05:48:10`) predate `.raven/coverage/report.json` (`06:02:15`) and `.raven/workflow/verify.log` (`06:17:56`, where `test`, `coverage`, `dict:build`, `model:fetch all`, `model:conformance all`, `model:parity all`, `model:bench all`, `verify:ui`, and `verify:packages` all exited `0`).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `elapsed_seconds = 246.13`, `failures = []`):

- **Overall (9 `core/*` packages, 79 procedures)**:
  - `core_entries_pct`: `100.00%` (`79/79`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`79/79`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`96/96`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`79/79`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.13%` (`227/229` non-equivalent; `230` counted, `1` equivalent = `0.43%` `<= 10.0%`, threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (`79/79`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`37/37`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `100.00%` (`310/310`, threshold `>= 95.0%`)
  - `core_lines`: `2,634/48,928` (`5.38%`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 12`, `checked_declarations = 4,062`, `problems = []`
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), `6/6` extractions fresh, `6/6` proof modules verified (`reused`, always-on `CheckAll.lean` audit passed), `50/50` functional theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`dict` `21/22`, `kana` `15/15`, `lattice` `26/26`, `rank` `8/8`, `segs` `15/15`, `text` `21/21`).
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `41/41` procedures mapped (`0` exemptions), `3/3` extractions fresh and replayed, `7/7` Apalache model checks passing (`compose_spec` depth `4`, `fix_check_spec` / `fix_reject_spec` / `fix_apply_spec`×3 depth `4`, `request_spec` depth `7`; all `reused`), `26/26` witnesses reached, `41/41` fault probes passed, `37/37` model actions reached (`100.0%`), `310/310` branches reached (`100.0%`), `121/122` non-equivalent mutants killed (`compose` `53/54` with `1` justified equivalent in `compose.erase:111`, `fix` `44/45`, `request` `24/24`).
- **Assessment**: Coverage is sound and unchanged from baseline. `I5-model-tools` does not add or modify any `core/*` procedures, adds zero exemptions, and weakens no theorem, invariant, witness, fault probe, threshold, or test.

---

## Resolution of Prior Review Low Findings

All three low findings from the prior review pass are resolved:
1. `default_adapters()` ([cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin#L108-L124)) is now guarded by `sync.once_do(&g_default_adapters_once, init_default_adapters)`.
2. `build_converter_entries` ([cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin#L144-L163)) allocates an exact-length slice, and `collect_burst_endpoints` / `collect_sampled_indices` ([cmd/konbu-model/bench.odin](../../cmd/konbu-model/bench.odin#L526-L566)) return `[dynamic]int` directly.
3. `open_checked_parity` ([cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin#L226-L237)) formats the mismatch diagnostic before calling `s.close(&s)`.

---

## Findings

### 1. [Low] `actual` backend string formatted after `opened_ad.close(opened_h)` in `open_checked_backend`
- **Location**: [cmd/konbu-model/registry.odin:190-199](../../cmd/konbu-model/registry.odin#L190-L199)
- **Evidence**: On backend mismatch, `actual := opened_ad.info(opened_h).backend` is formatted with `fmt.aprintf` after `opened_ad.close(opened_h)`. All current adapters (`zenz-hc4`, `rwkv7`, and `mock-third`) return static string literals so this does not dangle today, but a future third adapter returning a backend string owned by its handle would become use-after-free (the symmetric case in `open_checked_parity` was already fixed).
- **Required change**: Format the error message before calling `opened_ad.close(opened_h)`.

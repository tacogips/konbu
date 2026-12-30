# Progress: I5-model-tools — Model tools that are honest and open to a third adapter

Date: 2026-12-29
Lane: a

## Summary of What Was Built

Adopted findings **M1**, **M3**, and **M4** of `design-docs/reviews/astra-6.3/model.md` while keeping the shared fetch path with `app/konbu-ui` and keeping all product fallbacks and formal-assurance gates unchanged.

### M1: Checked Backend & Parity Opens (No Silent Fallback in Measurement Mode)
- Added `open_checked_backend` and `open_checked_parity` in [cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin). Every open in `bench`, `conformance`, and `parity-eval` checks `ad.info(h).backend` against the requested backend (`"metal"` for both `metal` and `metal+keep_awake`, `"accelerate"`, `"plain"`), closes the handle, and stops with a diagnostic naming requested vs actual backend on mismatch.
- Preserved automatic CPU fallback in product adapters (`model/zenz/metal`, `model/rwkv/metal`).
- Added unit test `test_m1_rejects_simulated_metal_fallback_both_engines` in [cmd/konbu-model/model_tools_test.odin](../../cmd/konbu-model/model_tools_test.odin) exercising all 4 simulated failure combinations (`simulate_missing_device` and `simulate_pipeline_fail` across both `zenz-hc4` and `rwkv7`) on `open_checked_backend` (`.Metal` and `.Metal_Keep_Awake`), `open_checked_parity`, `run_parity_eval_with_bindings`, and `run_bench_with_bindings`, verifying diagnostic rejection, zero output files written, zero memory leaks, and unchanged product fallback.

### M4: Single Adapter Registry, One File per Family, Manifest-Driven `all`
- Refactored `model/fetch/` so [model/fetch/fetch.odin](../../model/fetch/fetch.odin) has zero family imports or branches, defines a neutral `Convert_Stats` and `Converter_Entry` table, and refuses unknown adapters explicitly. Extracted per-family converters into [model/fetch/convert_zenz.odin](../../model/fetch/convert_zenz.odin), [model/fetch/convert_rwkv.odin](../../model/fetch/convert_rwkv.odin), and [model/fetch/converters.odin](../../model/fetch/converters.odin).
- Updated [app/konbu-ui/download.odin](../../app/konbu-ui/download.odin), [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin), and [app/konbu-ui/ui_test.odin](../../app/konbu-ui/ui_test.odin) to use neutral `model_fetch.Convert_Stats` and `config_override: rawptr`, continuing to run the exact same `model_fetch.fetch_model` code as `cmd/konbu-model` while removing `zenz`/`rwkv` imports from production UI files.
- Built the CLI adapter registry in [cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin) (`default_adapters`, `find_adapter`, `Parity_Session`, `Tokenizer_Session`) with one file per family: [cmd/konbu-model/adapter_zenz.odin](../../cmd/konbu-model/adapter_zenz.odin) and [cmd/konbu-model/adapter_rwkv.odin](../../cmd/konbu-model/adapter_rwkv.odin).
- Refactored [cmd/konbu-model/main.odin](../../cmd/konbu-model/main.odin) and [cmd/konbu-model/bench.odin](../../cmd/konbu-model/bench.odin) to have zero family imports or branches (`fetch`, `conformance`, `parity-eval`, `tokenize`, `bench`, plus `list`).
- Derived the model names behind `all` strictly from `models/models.json` in `cmd/konbu-model` (`konbu-model list` / `resolve_target_models`), [mise.toml](../../mise.toml) (`model:fetch`, `model:conformance`, `model:bench`), and [scripts/parity.py](../../scripts/parity.py) (which also dispatches reference parity handlers via an adapter table keyed from `models/models.json` and rejects unknown adapters explicitly).
- Added unit tests `test_m4_registry_unknown_adapter_and_third_binding` ([cmd/konbu-model/model_tools_test.odin](../../cmd/konbu-model/model_tools_test.odin)), `test_unknown_adapter_and_custom_converter` ([model/fetch/fetch_test.odin](../../model/fetch/fetch_test.odin)), and `test_manifest_all_and_unknown_adapter_rejected` ([tests/test_parity.py](../../tests/test_parity.py)) demonstrating explicit rejection of unknown adapters and a complete test-only third binding (`"mock-third"`) running through shared fetch, conformance, parity-eval, tokenize, and alternating dual-workload benchmark without changing any shared code.

### M3: Representative Typing-Replay Benchmark Workload & Alternating Order
- Generated and checked in [models/bench_typing_workload.json](../../models/bench_typing_workload.json): 28 real first-round 16-candidate typing requests across 4 consecutive typing bursts replayed from `eval/typing.tsv` through `.raven/konbu.dict` and `engine.Session` (`prompt_tokens` min/p50/p95/max = `9 / 18 / 57 / 58`, `eval_prompt_rows` = `4 / 4 / 21 / 50`, `trie_nodes` = `28 / 73 / 136 / 137`, `trie_depth` = `3 / 11 / 29 / 30` — identical on both `zenz-v3.5-xsmall` and `nagamochi-v1-stage2`, satisfying depth ≥ 24 and nodes ≥ 91).
- Retained the original 27-request workload (`legacy_27`) alongside `typing_replay` in [cmd/konbu-model/bench.odin](../../cmd/konbu-model/bench.odin). Both workloads record `prompt_tokens`, `eval_prompt_rows`, `trie_nodes`, and `trie_depth` distributions alongside latency, run decision backends (`metal`, `metal+keep_awake`, `accelerate`) in alternating order across 2 repetitions (`metal -> metal+keep_awake -> accelerate -> accelerate -> metal+keep_awake -> metal -> plain`), preserve Design 8.6 spacing/idle/energy metrics, and apply the Design 8.6 decision rules to both workloads.
- Recorded full measurements and Design 8.6 decisions for both models in [design-docs/measurements.md](../../design-docs/measurements.md):
  - `zenz-v3.5-xsmall`: **UNCHANGED — `metal`, `keep_awake_ship = false`** (4.9×–9.6× lower 120 ms p95 vs Accelerate on `typing_replay`, 45×–49× lower CPU energy).
  - `nagamochi-v1-stage2`: **UNCHANGED — `metal`, `keep_awake_ship = false`** (9.3×–15.6× lower 120 ms p95 vs Accelerate on `typing_replay`, 154×–155× lower CPU energy).

## Merge Resolution with `main` (`L7-settings-bugs`)

Resolved the five merge-conflict files (`app/konbu-ui/download.odin`, `app/konbu-ui/scene.odin`, `cmd/konbu-model/main.odin`, `model/fetch/fetch.odin`, `model/fetch/fetch_test.odin`) and aligned supporting files (`model/fetch/convert_zenz.odin`, `model/fetch/convert_rwkv.odin`, `model/fetch/converters.odin`, `app/konbu-ui/ui_test.odin`, `cmd/konbu-model/model_tools_test.odin`) so both `I5-model-tools` and `L7-settings-bugs` keep their full behavior:
- Kept `model/fetch/fetch.odin` and `app/konbu-ui/{download,scene}.odin` free of model-family imports and branches (`config_override: rawptr`, converter/inspector registry table `Converter_Entry` with both `convert` and `inspect` procedures).
- Preserved `L7-settings-bugs` LL1/LL6/LL7/LL8/LP13/LP14/LP16/LP17 fixes: `flock`-guarded staging directories, parent-death-safe/size-bounded/stall-bounded curl transport (`connect_timeout_secs`, `stall_timeout_ms`), immediate verified source caching, `SIGINT`/`SIGTERM` cancellation in `cmd/konbu-model`, removal of `--no-f16-matrices` / `include_f16_matrices`, always-on zenz f16 matrix generation + CPU/f16 verification open in `convert_zenz.odin`, and metadata-only `inspect_model`/`Install_State` dispatched through `Converter_Entry.inspect`.
- Retained all tests from both sides (`model/fetch`: 8/8, `app/konbu-ui`: 10/10, `cmd/konbu-model`: 6/6, `tests/test_model_fetch_lifecycle.py`).

## Merge Resolution with `main` (`S08-context`) and Review Low Findings

- Resolved the merge conflict in [design-docs/measurements.md](../../design-docs/measurements.md), keeping both the `S08-context` controller key-event benchmark section from `main` and the `I5-model-tools` alternating dual-workload benchmark section from this lane, and verified zero remaining conflict markers or `.main-version` files.
- Fixed all three low findings from [design-docs/reviews/I5-model-tools.md](../../design-docs/reviews/I5-model-tools.md):
  1. Replaced unsynchronized lazy initialization in `default_adapters()` ([cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin)) with `sync.once_do(&g_default_adapters_once, init_default_adapters)`.
  2. Fixed exact-size ownership in `build_converter_entries` ([cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin), exact-length slice allocation) and `collect_burst_endpoints` / `collect_sampled_indices` ([cmd/konbu-model/bench.odin](../../cmd/konbu-model/bench.odin), returning `[dynamic]int` directly so callers free with capacity).
  3. Formatted the backend-mismatch error message in `open_checked_parity` ([cmd/konbu-model/registry.odin](../../cmd/konbu-model/registry.odin)) before calling `s.close(&s)` so `s.backend` is never read after close.

## Fix for Clean `.raven/tools` Parity Failure (`FileNotFoundError: 'cmake'`)

- In `.raven/workflow/verify.log`, `mise run model:parity all` failed on `zenz-v3.5-xsmall` with `FileNotFoundError: [Errno 2] No such file or directory: 'cmake'` whenever `.raven/tools/` was absent on a host without system `cmake`, because `ensure_llama_reference` in [scripts/parity.py](../../scripts/parity.py) checked a legacy `.raven/tools/venv/bin/cmake` path that nothing provisioned.
- Added hash-pinned [tests/model/llama-build-requirements.txt](../../tests/model/llama-build-requirements.txt) (`cmake==4.5.2`, `ninja==1.13.2`, generated with `uv pip compile --generate-hashes --python-version 3.13`).
- Added `ensure_llama_build_tools` in [scripts/parity.py](../../scripts/parity.py) to reuse a stamped `.raven/tools/llama-build-venv` or `PATH` `cmake`, and otherwise provision `.raven/tools/llama-build-venv` via `uv venv` + `uv pip sync --require-hashes`. Also ensured parent directory creation in `ensure_parity_venv` and `ensure_llama_reference`, checked all 5 `llama.cpp` static libraries before skipping the CMake build, and linked `llama-ref-eval` atomically via `.tmp` + `replace`.
- Added offline regression test `test_ensure_llama_build_tools_provisions_pinned_venv_when_cmake_missing` in [tests/test_parity.py](../../tests/test_parity.py) verifying the hash-pinned lockfile, `uv` provisioning arguments, stamp creation, and stamped reuse.

## Merge Resolution with `main` (`S11-settings-and-check-window`)

- Resolved the two merge-conflict hunks in [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin) (`App_Config` and `download_start` in `activate_control`), preserving all `S11` Check-page configuration fields (`dict_path`, `has_clipboard`, `clipboard`, `has_dict_override`, `dict_view_override`, `has_check_adapter`, `check_adapter`, `check_model_dir`, `has_check_thresholds`, `check_thresholds`) while keeping `I5-model-tools`'s neutral `config_override: rawptr` (zero model-family imports in `scene.odin` and `download.odin`).
- Updated [app/konbu-ui/check_test.odin](../../app/konbu-ui/check_test.odin) (`zenz_config_override` -> `config_override`) so all `S11` Check-page tests compile and pass with the unified `App_Config`.
- Verified zero remaining conflict markers or `.main-version` files in the tree.

## Commands Run and Results (Post-`S11` Merge Resolution)

| Command | Result | Notes |
|---|---|---|
| `timeout -k 5 600 mise run verify:packages` | PASS (0, 5.37s) | Darwin imports checked in 123 production files; all package dependency rules pass |
| `timeout -k 5 600 mise run verify:safety` | PASS (0, 4.15s) | `odin safety: 168 files, 0 findings`, 6 Python tests + 7 Odin safety tests pass |
| `timeout -k 5 600 mise run verify:ui` | PASS (0, 5.87s) | `settings` (5/5), `model/fetch` (8/8), `app/konbu-ui` (17/17 including `check_test.odin`), `test_ui.py` smoke ok, `test_model_fetch_lifecycle.py` ok |
| `timeout -k 5 600 mise run test` | PASS (0, 277.09s) | Full suite passed completely: `verify:packages`, `verify:safety`, `test_parity.py` (9/9), all Odin test groups, ASan/TSan `worker` (13/13), `panel` (6/6), `app/konbu-ui` (17/17), `test_ui.py`, `test_model_fetch_lifecycle.py`, and all 30/30 `coverage_negative.py` cases |

## Previously Verified in Prior Attempt (Unchanged Files)

| Command | Result | Notes |
|---|---|---|
| `python -B tests/test_parity.py` | PASS (0, 0.024s) | 9/9 tests OK (re-run in `mise run test` above) |
| `timeout -k 5 900 mise run model:parity all` | PASS (0, 829.24s) | Verified from clean `.raven/tools/` on both `zenz-v3.5-xsmall` and `nagamochi-v1-stage2`, 0 mismatches; no `cmd/konbu-model/`, `model/`, `scripts/parity.py`, or `models/` files changed since |
| `timeout -k 5 900 mise run dict:build` | PASS (0, 44.88s) | `.raven/konbu.dict` 75.51 MB deterministic, verified against 1,281,963 source entries; no dict files changed since |
| `timeout -k 5 900 mise run model:fetch all` | PASS (0, 48.66s) | Both `zenz-v3.5-xsmall` (178 tensors) and `nagamochi-v1-stage2` (399 tensors) resolved from `models/models.json`; no fetch files changed since |
| `timeout -k 5 900 mise run model:conformance all` | PASS (0, 26.70s) | `p50=9.921 ms <= 20 ms`, all 6 real backends + cancel-within-one-level pass; no model files changed since |

## Unverified / Not Run

- Full `mise run coverage` was not run directly per `.raven/workflow/current.json` (run by the workflow verifier right after this step). No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified.
- `mise run dict:build`, `mise run model:fetch all`, `mise run model:conformance all`, `mise run model:parity all`, and `mise run model:bench all` were not re-run in this merge-only retry because only `app/konbu-ui/scene.odin` and `app/konbu-ui/check_test.odin` changed (all five previously passed after the last change to their covered code).
- Non-macOS (`!darwin`) compilation was not executed on this macOS arm64 host (Darwin import placement and portable package checks passed via `verify:packages`).

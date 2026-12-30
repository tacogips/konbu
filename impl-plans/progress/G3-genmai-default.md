# Slice Progress: G3-genmai-default

## Summary of Changes

Switched the product input method (`app/konbu`, `imk`), range correction (`app/konbu-ui`, `cmd/konbu-cli`, `cmd/konbu-eval`), settings (`settings/`, `app/konbu-ui`), bundle localization (`app/bundle/`, `scripts/bundle.py`), and documentation to **`genmai-90M`** (default) and **`genmai-310M`** (opt-in, more accuracy, more memory) per the owner's 2026-12-29 decision, while retaining `model/zenz`, `model/rwkv`, and their `models/models.json` entries until `G5-remove-old-models`.

### Code & Bundle Changes
- **Settings & legacy migration** (`settings/settings.odin`, `settings/settings_test.odin`):
  - Replaced `Model_Choice` values with `.Genmai_90M` (default), `.Genmai_310M`, and `.None`.
  - Added `Legacy_Model` (`Zenz_V3_5_XSmall`, `Nagamochi_V1_Stage2`) on `Load_Result` so existing files naming retired models load as `.Genmai_90M` (`status = .Ok`), preserve all other and unknown JSON fields, and are never overwritten until the user saves.
- **Engine, worker & live IMK host** (`engine/model_rank.odin`, `worker/job.odin`, `worker/worker.odin`, `worker/worker_test.odin`, `imk/model_host.odin`, `imk/session_host.odin`, `imk/*_darwin_test.odin`):
  - Added `engine.scores_have_exact_argmax` delegating to Lean-proved `core/rank.any_exact_argmax`.
  - Added `allow_self_lm_skip: bool` to `worker.Job`, copied `req.allow_self_lm_skip` in `worker.make_job`, forwarded `allow_self_lm_skip` into `model.Request` in `worker.handle_score`, and added `test_g3_worker_forwards_allow_self_lm_skip` verifying both `true` and `false` values reach `adapter.score`.
  - Wired `allow_self_lm_skip = true`, exact-argmax Round-2 gating, and context-aware `effective_rank_params` / `session_scores` into `imk/model_host.odin`.
  - Updated `imk/session_host.odin` so missing/unavailable models explicitly name the missing model in the menu (`Model: genmai-90M not installed (dictionary only)`).
  - Added tests covering missing-model menu naming and in-process `reload` after an earlier failure releasing the old adapter without blocking keys (`test_g3_missing_model_and_reload_after_failure_releases_old_adapter`).
- **Bundled `Konbu.app` & self-test/benchmark** (`app/konbu/adapters.odin`, `app/konbu/main.odin`, `app/konbu/selftest.odin`, `app/konbu/bench.odin`):
  - Switched `app/konbu` adapter resolution to `gpt2_metal.adapter()` for `.Genmai_90M` and `.Genmai_310M` and defaulted `--model-dir` to `.raven/models/genmai-90M`.
  - Added `check_real_model_settling_and_reload` in `app/konbu/selftest.odin`: verifies missing-model menu naming, in-process reload after earlier failure without blocking keys, `genmai-90M → genmai-310M → none` reload releasing old model memory, 10-sentence real-model live settling with non-vacuous model revision assertions (`st.model_requests_published > base_reqs && st.model_results_applied > base_applied`, awaiting Round 2 while `entry.sess.comp.held` is true, `0` flickers, `0` bounces, `0` settled changes), and reports `pause_changes=X/Y` (`3/10`).
  - Extended `app/konbu/bench.odin` to measure whole-request typed-key (`check_feas = false, live = true`) and pause (`check_feas = false, live = false`) latencies (calling `engine.reset(eng)` before each pause call and each reading's prefix sweep) plus peak/steady `ri_phys_footprint` and RSS for the configured model while keeping all `eval:keys` blocked-adapter and footprint gates unchanged.
- **Localized readable input mode names** (`app/bundle/Info.plist`, `app/bundle/en.lproj/InfoPlist.strings`, `app/bundle/ja.lproj/InfoPlist.strings`, `scripts/bundle.py`):
  - Added `CFBundleLocalizations` (`en`, `ja`) and localized `InfoPlist.strings` for all three modes:
    - `en.lproj`: `Konbu`, `Konbu Kana`, `Konbu Roman`
    - `ja.lproj`: `Konbu（ローマ字）`, `Konbu（かな）`, `Konbu（英数）`
  - Updated `scripts/bundle.py` to copy and validate `InfoPlist.strings` (`plutil -lint`, distinct non-identifier names for all 3 modes, Japanese labels in `ja.lproj`) while preserving `--server-check`, `--self-test` (`real_model=OK`, `pause_changes=`), and `konbu-ui --smoke`.
- **Settings, Models & Check UI** (`app/konbu-ui/scene.odin`, `app/konbu-ui/pages.odin`, `app/konbu-ui/check.odin`, `app/konbu-ui/ui_test.odin`, `app/konbu-ui/check_test.odin`):
  - Settings page offers `genmai-90M`, `genmai-310M`, and `none`, and displays a non-destructive banner when a retired model was loaded (cleared once saved).
  - Models page filters retired models from the catalogue and displays **Size**, **Base model**, **Licence**, and **Source** for both `genmai-90M` and `genmai-310M` before the Download button.
  - Check page uses `gpt2` + `gpt2_metal.adapter()` for `.Genmai_90M` and `.Genmai_310M`.
- **CLI, Evaluator, Package Rules & Tasks** (`cmd/konbu-cli/main.odin`, `cmd/konbu-eval/context.odin`, `cmd/konbu-eval/check.odin`, `cmd/konbu-eval/main.odin`, `scripts/packages.json`, `tests/test_packages.py`, `scripts/parity.py`, `tests/test_parity.py`, `mise.toml`):
  - Switched defaults from `zenz-v3.5-xsmall` to `genmai-90M` (`gpt2` adapter) across `konbu-cli check`, `konbu-eval context`, `konbu-eval check`, `scripts/parity.py` (including `default_manifest_model_name` preferring `"genmai-90M"` over `all_manifest_names[0]` so `.raven/parity/report.json` is written on `mise run model:parity`), and `mise.toml`.
  - Fixed `verify_model_typing_stability` in `cmd/konbu-eval/context.odin` to pass `live = true` to `engine.session_score_sync` so live typing stability matches production live typing semantics (`0` dict flickers, `0` bounces, `0` settled changes).
  - Updated `scripts/packages.json` so `cmd/konbu-cli` and `app/konbu` link `model/gpt2` + `model/gpt2/metal` and forbid `zenz`/`rwkv`.
- **Documentation & Measurements** (`design-docs/design.md`, `design-docs/model-baseline.md`, `design-docs/measurements.md`, `docs/install.md`, `docs/manual-check.md`, `README.md`):
  - Updated all default-model and input-mode statements; appended `-o:speed` `Konbu.app` whole-request (`live=true` and `live=false`) and footprint measurements for both `genmai-90M` and `genmai-310M` under `Results after the baseline` in `design-docs/model-baseline.md` (without modifying baseline figures) and recorded full G3 results in `design-docs/measurements.md`.

## Verification Commands & Results

No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified; all existing Lean proofs, Quint models, replay coverage (`100%` actions/branches), and evaluation thresholds/gates remain unchanged. `cmd/konbu-acc` is absent from the product tree.

### Tracked Evidence (`scripts/verification.py`)

| Check | Result | Hash | Evidence Log | Key Metrics |
|---|---|---|---|---|
| `mise run dict:build` | **PASS** | `42060b147fd95e3e0a1be2d7e7b6ea211d140c91d1681a0848ee27de97896318` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/42060b147fd95e3e0a1be2d7e7b6ea211d140c91d1681a0848ee27de97896318-1798593651998185000.log` | `.raven/konbu.dict` built & verified |
| `mise run model:fetch all` | **PASS** | `5b363c9476be6113c003400edb9e3edfe055ac3c9c5972077dd16ded00e5a469` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/5b363c9476be6113c003400edb9e3edfe055ac3c9c5972077dd16ded00e5a469-1798593668843764000.log` | All 4 manifest models verified |
| `mise run eval:context` | **PASS** | `896dc7665631eb192b8554662c82b0cbce03ba39a3618ba2e7ddbfaeaf2afd1c` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/896dc7665631eb192b8554662c82b0cbce03ba39a3618ba2e7ddbfaeaf2afd1c-1798593431879609000.log` | `genmai-90M` Metal, load `28.20/29.62/31.27`: mozc **89.58%**, context test **91.23%** (+46.49 pts), live=classic 230/230, stability 0 flickers/0 bounces/0 settled changes (0.76%), req p50 **9.24 ms** / p95 **21.57 ms**, footprint **61.34 MB** (RSS 39.08 MB) |
| `mise run eval:check` | **PASS** | `4bc4e72deaa3df7cf8a5f37d052a7af19ad87c152039faea522360c3a1c98735` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/4bc4e72deaa3df7cf8a5f37d052a7af19ad87c152039faea522360c3a1c98735-1798593488523244000.log` | `genmai-90M` Metal, load `25.56/28.91/30.95`: correct FA **0.000/1k** (0 auto), planted **88.06%** (test **85.71%**, auto 71.64%), doc_2000 **2,447.51 ms**, footprint **50.56 MB** (RSS 38.55 MB) |
| `worker` unit tests (normal + ASan + TSan) | **PASS** | `f49b7df0643d9dcb22555827f1a9bf46a7e64bafc2316668188fa872a8e04e12` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/f49b7df0643d9dcb22555827f1a9bf46a7e64bafc2316668188fa872a8e04e12-1798594558807757000.log` | Normal, ASan (`detect_stack_use_after_return=1`), and TSan all passed including `test_g3_worker_forwards_allow_self_lm_skip` |
| `python3 -B tests/test_imk_client.py` | **PASS** | `b1f4a76e5f5a57cf25dc7a5b55b985b46d54994b091a1c74fd95336970c68ae2` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/b1f4a76e5f5a57cf25dc7a5b55b985b46d54994b091a1c74fd95336970c68ae2-1798594564591465000.log` | `imk` 67/67 debug + 67/67 ASan + 67/67 release + static guards |
| `mise run verify:ui` | **PASS** | `55a02463c49900b48d5c02b8f4f3d91bad22ccffce6b6b3678889e8edb718439` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/55a02463c49900b48d5c02b8f4f3d91bad22ccffce6b6b3678889e8edb718439-1798594599677435000.log` | `settings` 6/6, `model/fetch` 9/9, `app/konbu-ui` 19/19 (0 leaks), `test_ui.py` `models=2`, `test_model_fetch_lifecycle.py` |
| `mise run bundle` | **PASS** | `91cc551b02efca89e5018e46b0bfb5a2d9467c9d088f0d0e22f31285f9a45fbd` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/91cc551b02efca89e5018e46b0bfb5a2d9467c9d088f0d0e22f31285f9a45fbd-1798594614857479000.log` | Built ad-hoc signed `-o:speed` `bin/Konbu.app` with `{en,ja}.lproj/InfoPlist.strings` |
| `mise run bundle:check` | **PASS** | `8ef2db24bf11234321c4ce2d24ef36a30c15f03a622395eb6fec0c4e7f6901b2` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/8ef2db24bf11234321c4ce2d24ef36a30c15f03a622395eb6fec0c4e7f6901b2-1798594654796091000.log` | `Info.plist` + `{en,ja}.lproj/InfoPlist.strings` OK, codesign OK, `--self-test` `real_model=OK pause_changes=3/10`, `--server-check` OK, `konbu-ui --smoke` OK |
| `mise run eval:keys` | **PASS** | `19ecbe0a47ab9759fd60175abad2d7b0a570776ce0d31d5b562621e8477caee3` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/19ecbe0a47ab9759fd60175abad2d7b0a570776ce0d31d5b562621e8477caee3-1798594659856615000.log` | `genmai-90M` (`-o:speed`), load `27.27/25.17/25.62`: blocked p50 `0.0103 ms` / p99 `0.1398 ms` (300/300 finished), peak footprint **72.30 MB** (steady 44.57 MB, RSS 51.90 MB), live (`live=true`) req p50/p95 **12.27 / 31.65 ms** (met/met), pause p50/p95 **21.27 / 123.68 ms** (met/met) |
| `konbu --self-test --bench` (`genmai-310M`) | **PASS** | `eae68ea288c4fc0ef64c45083e3f08cd4e68bf3820dcbc9f53d8a1422a960cb4` | `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/eae68ea288c4fc0ef64c45083e3f08cd4e68bf3820dcbc9f53d8a1422a960cb4-1798594706432962000.log` | `genmai-310M` (`-o:speed`), load `27.17/25.18/25.62`: blocked p50 `0.0099 ms` / p99 `0.1561 ms` (300/300 finished), peak footprint **130.24 MB** (steady 70.91 MB, RSS 51.77 MB), live (`live=true`) req p50/p95 **36.75 / 97.59 ms** (missed), pause p50/p95 **64.09 / 311.27 ms** (missed) |

### Additional Checks Run

- `mise run verify:packages`: **PASS** (150 production files checked, 0 boundary violations).
- `mise run verify:safety`: **PASS** (201 files, 0 findings, 6 Python + 7 Odin safety tests).
- `odin check worker -no-entry-point`, `odin check imk -no-entry-point`, `odin check app/konbu`: **PASS** (with `-vet -vet-nil-deref -vet-uninitialized -vet-atomic-access`).
- `python3 -B tests/test_packages.py`: **PASS** (6/6 OK).
- Unit tests via `scripts/odin-build.py test`: `engine` (78/78), `cmd/konbu-cli` (3/3), `cmd/konbu-eval` (11/11) — all **PASS** with 0 memory leaks.
- Python harness tests: `tests/test_parity.py` (10/10 OK including `default_manifest_model_name`), `tests/test_build_eval.py` (2/2 OK), `tests/test_eval_context.py` (OK), `tests/test_eval_check.py` (OK).

## Deferred / Unverified Items

- **Deferred to integration (Stage 4)**:
  - Complete `mise run test` across all unchanged packages.
  - Complete `mise run coverage:full` (unchanged `core/`, `proofs/`, `specs/`, `replay/`, `coverage/map.json`).
  - `mise run verify:gekko`, `mise run model:conformance all`, `mise run model:parity all`, `mise run model:bench all`, and release `-o:speed` `eval` / `soak`.
- **Unverified (requires owner installation)**:
  - Live macOS System Settings / Input Menu rendering of localized `InfoPlist.strings` mode names (`Konbu`, `Konbu Kana`, `Konbu Roman` / Japanese equivalents) and real-application typing under an installed `~/Library/Input Methods/Konbu.app` (`docs/manual-check.md`).
- **Missed speed/memory targets recorded honestly**:
  - In the `-o:speed` release `Konbu.app` bundle (prior to `G4-speed-and-memory`), `genmai-90M` meets all live (`12.27 / 31.65 ms <= 20 / 60 ms`), pause (`21.27 / 123.68 ms <= 50 / 150 ms`), and process footprint (`72.30 MB <= 110 MB`) targets, while its conservative upper bound (`peak + weights + dict = 196.1 MB`) misses the `150 MB` target (cap `300 MB` met). `genmai-310M` misses live (`36.75 / 97.59 ms`), pause (`64.09 / 311.27 ms`), and peak footprint (`130.24 MB > 110 MB`, steady `70.91 MB <= 110 MB`) targets. `eval:context` `genmai-90M` req p50 target (`<= 8 ms`) is missed at `9.24 ms` (gate `<= 20 ms` passes), and `mozc` broken dict-correct target (`<= 3%`) is missed at `5.05%`.

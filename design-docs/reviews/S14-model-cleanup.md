# Independent Implementation Review: S14-model-cleanup

Date: 2026-12-30  
Slice: `S14-model-cleanup` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S14-model-cleanup.md))  
Reviewed against: [requirements.md](../requirements.md) (`R7`, `R8`, `R9`), [design.md](../design.md) (§8.1, §11.2), [models.json](../../models/models.json), [docs/install.md](../../docs/install.md), [docs/settings.md](../../docs/settings.md), [docs/manual-check.md](../../docs/manual-check.md), [scripts/bundle.py](../../scripts/bundle.py), `.raven/workflow/verify.log`, and `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 2 low findings.

---

## Acceptance Check

1. **`konbu-model clean` lists what could go (path, size, reason) and deletes nothing; `konbu-model clean --delete` deletes exactly that list; Models page has one action showing the same list and asking before deleting**: **Met.**
   - [model/fetch/clean.odin](../../model/fetch/clean.odin) implements shared `plan_clean` and `execute_clean` used by both [cmd/konbu-model/main.odin](../../cmd/konbu-model/main.odin#L774-L977) (`cmd_clean` / `run_clean`) and [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L252-L320) + [app/konbu-ui/pages.odin](../../app/konbu-ui/pages.odin#L382-L442).
   - Dry-run prints each item's `rel_path`, byte + human size, and `clean_reason_label`, deletes nothing, and exits `0`. `--delete` executes `execute_clean(&plan)` against that exact plan and exits non-zero on any failure.
   - The Models page adds one action (**Clean unused files…**, `ID_MODEL_CLEAN_SCAN`) that previews the `plan_clean` items with path, size, reason, total, and skips, and requires explicit confirmation (**Delete listed files** `ID_MODEL_CLEAN_CONFIRM` / **Cancel** `ID_MODEL_CLEAN_CANCEL`) before calling `execute_clean`. Preview state resets on model change or download start and is freed in `app_destroy`.
   - Verified [scripts/bundle.py](../../scripts/bundle.py#L186-L220) ships `Konbu.app/Contents/MacOS/konbu-model` and `Konbu.app/Contents/Resources/models.json`, matching the documented command in [docs/install.md](../../docs/install.md#L46-L65) and `resolve_clean_defaults` in [cmd/konbu-model/main.odin](../../cmd/konbu-model/main.odin#L828-L912).

2. **List holds only certainly unused files (verified model sources and stale download leftovers); chosen weights, CPU fallback parts, licence/notice texts, settings, and non-konbu files are never listed**: **Met.**
   - Manifest model source files are listed (`Verified_Model_Source`) only when `inspect_model` returns `.Installed` (full header, magic, version, adapter, config, section bounds, tensor layout, and compiled BPE tokenizer check in [model/gpt2/inspect.odin](../../model/gpt2/inspect.odin)) **and** `verify_weights_source_sha` ([model/fetch/clean.odin:381-443](../../model/fetch/clean.odin#L381-L443)) confirms `hdr.source_sha256` (bytes `112..144`) matches the manifest `.safetensors` SHA-256.
   - Stale download leftovers (`Stale_Download_Leftover`) include only `.staging-*` regular files, empty nested `.staging-*` dirs, and unlocked `.staging-*.lock` files.
   - `konbu.weights` holds both Metal and CPU fallback (Accelerate/Plain) sections; general cleanup never lists `konbu.weights` for any current manifest model, and named cleanup refuses the chosen model (including retired-model fallback to `genmai-90M`).
   - Explicit allowlist plus `is_protected_filename` ([model/fetch/clean.odin:259-275](../../model/fetch/clean.odin#L259-L275)) ensures `settings.json`, licence/notice texts (`LICENSE`, `NOTICE`, `COPYING`, `CC-BY*`), and files/directories konbu did not create (e.g., `ref-f32.gguf`, `__pycache__`, third-party GGUF directories) are never listed.

3. **Files of `zenz-v3.5-xsmall` and `nagamochi-v1-stage2` are on the list**: **Met.**
   - `retired_models()` ([model/fetch/clean.odin:171-208](../../model/fetch/clean.odin#L171-L208)) and `collect_retired_model` ([model/fetch/clean.odin:631-670](../../model/fetch/clean.odin#L631-L670)) list konbu-created `konbu.weights`, allowlisted source files, and stale staging leftovers for both retired models as `Retired_Model_File`, while preserving licence/notice texts and user files inside those directories.
   - Confirmed by live read-only dry-run of `.raven/konbu-model clean --dir .raven/models --manifest models/models.json`: listed 21 items (`1,280,812,890` B / `1.28 GB`: 8 verified sources + 13 retired konbu files) while preserving `genmai-90M/konbu.weights`, `genmai-310M/konbu.weights`, `nagamochi-v1-stage2/source/LICENSE`, `nagamochi-v1-stage2/source/__pycache__`, `zenz-v3.5-xsmall/ref-f32.gguf`, and all 6 non-konbu GGUF directories.

4. **Another installed non-chosen model is deleted only when explicitly named, never by general clean**: **Met.**
   - General cleanup (`named_model == ""`) never lists any current manifest model's `konbu.weights`.
   - Named cleanup (`named_model != ""`) validates `is_safe_component`, refuses the chosen model (`chosen != "none" && named_model == chosen`) and unknown names, and lists weights, sources, and stale staging only for the explicitly named model (`Named_Unused_Model_File`).

5. **Nothing outside konbu's model directory touched, symlinks not followed, running download / open model left alone, mid-run failure leaves every installed model usable and is reported**: **Met.**
   - `path_strictly_inside` ([model/fetch/clean.odin:933-951](../../model/fetch/clean.odin#L933-L951)) enforces strict containment under `plan.models_dir` with no `..` components; `lstat_path` and `O_NOFOLLOW` prevent following symlinks on `models_dir`, model directories, `source/`, `.staging-*`, `konbu.weights`, and leaf files.
   - `has_active_download_lock` checks `flock(LOCK_EX | LOCK_NB)` on `.staging-*.lock` during planning and before every unlink.
   - [model/gpt2/weights.odin](../../model/gpt2/weights.odin#L436-L520) opens `konbu.weights` with `O_CLOEXEC` and holds advisory `flock(LOCK_SH | LOCK_NB)` in `Mapped_Weights.lock_fd` until `close_weights` (used by both CPU `engine.odin` and Metal `metal_darwin.odin`). `plan_clean` skips open models when deleting weights, and `delete_one_item` holds `flock(LOCK_EX | LOCK_NB)` across `unlink` of `konbu.weights`.
   - `execute_clean` unlinks non-weights before weights, skips a model's weights if any earlier deletion for that model failed, prunes only now-empty konbu-owned directories via `rmdir`, and reports all failures in `Clean_Delete_Result.failures`. (See Low Findings 1 and 2 for minor TOCTOU hardening.)

6. **Temp-dir tests cover every rule, including damaged weights keeping sources, unchanged genmai scores after clean, working re-download, and zero automatic deletion**: **Met.**
   - [model/fetch/clean_test.odin](../../model/fetch/clean_test.odin) (7 tests): verified sources + Accelerate/Plain score parity + re-download; damaged weights (truncated, bad magic, mismatched `source_sha256`, missing); retired/protected/non-konbu files; named unused model + chosen refusal + path traversal + open-model planning & TOCTOU guards; active download lock vs stale `.staging-*`; symlinks never followed (`zenz-v3.5-xsmall`, `source/`, `konbu.weights`, `.staging-*`, and `models_dir` itself); mid-run `chmod 0500` partial failure leaving installed model usable; and `read_chosen_model_from_settings`.
   - [cmd/konbu-model/clean_test.odin](../../cmd/konbu-model/clean_test.odin): CLI dry-run, chosen refusal, `--delete`, Accelerate + Metal score parity before/after clean, and `KONBU_HOME` default resolution.
   - [app/konbu-ui/ui_test.odin:1401-1540](../../app/konbu-ui/ui_test.odin#L1401-L1540): unattended gekko UI test verifying zero automatic deletion, exact plan parity with `model_fetch.plan_clean`, Cancel leaving files intact, Confirm deleting exact listed items, and installed model staying usable.
   - [tests/test_model_fetch_lifecycle.py:173-345](../../tests/test_model_fetch_lifecycle.py#L173-L345): end-to-end `konbu-model clean` / `--delete` CLI test including a live FIFO download left untouched while running.

7. **No theorem, invariant, witness, fault probe, test, threshold or gate removed or weakened, and coverage figures do not fall**: **Met.**
   - Zero files under `core/`, `proofs/`, `specs/`, `replay/`, `coverage/`, `scripts/`, or `mise.toml` changed. Changes to `model/fetch/fetch_test.odin` and `cmd/konbu-model/model_tools_test.odin` only widened fixture helper visibility from `@(private = "file")` to `@(private)` for reuse by `clean_test.odin`.

---

## Findings

No high or medium findings. Two low (non-blocking) findings are recorded below:

### Low 1 — Intermediate directory symlinks are not re-checked in `delete_one_item`
- **Severity**: Low
- **Location**: [model/fetch/clean.odin:977-1011](../../model/fetch/clean.odin#L977-L1011)
- **Evidence**: `plan_clean` validates `models_dir`, `model_dir`, `source/`, every `.staging-*` directory, and every leaf path with `lstat_path`, and `delete_one_item` re-checks `lstat_path(model_dir)` and `lstat_path(item.abs_path)` immediately before unlinking. However, `delete_one_item` does not re-check `lstat_path(plan.models_dir)` or intermediate directories between `model_dir` and `item.abs_path` (such as `<model_dir>/source` or `<model_dir>/.staging-*/sub`). Because `konbu-ui` holds `Clean_Plan` while waiting for the user to click **Delete listed files**, replacing `source/` with a symlink between preview and confirmation would bypass the leaf `lstat_path` check.
- **Suggested Change**: In `delete_one_item`, walk each directory component from `plan.models_dir` down to `filepath.dir(item.abs_path)` verifying `lstat_path(...) == .Directory` (or use `openat(..., O_NOFOLLOW | O_DIRECTORY)` + `unlinkat`).

### Low 2 — Open-model TOCTOU during named cleanup unlinks `source/*` before refusing `konbu.weights`
- **Severity**: Low
- **Location**: [model/fetch/clean.odin:1032-1055](../../model/fetch/clean.odin#L1032-L1055), [model/fetch/clean.odin:1098-1135](../../model/fetch/clean.odin#L1098-L1135)
- **Evidence**: For a named unused model (e.g., `genmai-310M`), `plan_clean` checks `is_model_weights_open(model_dir, allocator)` before adding any files. If another process opens `konbu.weights` *after* `plan_clean` and *before* `execute_clean`, Pass 1 of `execute_clean` unlinks `source/*` without checking `is_model_weights_open`, and only Pass 2 rejects `konbu.weights` on `LOCK_EX | LOCK_NB` contention. The open model remains usable (it only needs `konbu.weights`) and `execute_clean` reports failure, so no installed model is broken, but the directory is not left completely untouched on that narrow race.
- **Suggested Change**: In `delete_one_item`, when `item.reason == .Named_Unused_Model_File || item.reason == .Retired_Model_File` and `!item.is_weights`, also re-check `is_model_weights_open(model_dir, al)` before unlinking.

---

## Author Logs & Independent Focused Verification

- **Author `.raven/workflow/verify.log`** (`2026-12-30`): all 5 slice gate commands exited `0`:
  - `mise run model:fetch all` (`1.66 s`, `genmai-90M` 76,054,528 B / 148 tensors, `genmai-310M` 336,232,448 B / 292 tensors)
  - `mise run model:conformance all` (`91.37 s`, Accelerate, Plain, and Metal `zero_copy=true open_cbs=0` conformance + cross-backend diff `<= 5.87e-4` + right-context & 5-beam parity for both models)
  - `mise run verify:ui` (`4.82 s`, `settings` 7/7, `model/fetch` 17/17, `app/konbu-ui` 21/21, `test_ui.py` PASS, `test_model_fetch_lifecycle.py` PASS)
  - `mise run verify:packages` (`4.03 s`, Darwin imports checked in 122 production files)
  - `mise run verify:safety` (`3.09 s`, 173 files, 0 findings, 6 safety checker tests, 7 safety example tests)
- **Independent focused checks run in review** (covering shared `model/gpt2` change, importers omitted from `verify.log`, read-only real-models dry-run, and coverage freshness; full `mise run test` was NOT run):
  - `python3 -B scripts/odin-build.py test model/gpt2 $(python3 -B scripts/odin_flags.py test)`: **PASS** (`13/13` tests, 0 memory errors)
  - `python3 -B scripts/odin-build.py test model/gpt2/metal $(python3 -B scripts/odin_flags.py test)`: **PASS** (`17/17` tests, 0 memory errors)
  - `python3 -B scripts/odin-build.py test cmd/konbu-model $(python3 -B scripts/odin_flags.py test)`: **PASS** (`5/5` tests including `test_s14_cli_clean_dry_run_delete_and_metal_scores_unchanged`, 0 memory errors)
  - `.raven/konbu-model clean --dir .raven/models --manifest models/models.json` (read-only dry-run): **PASS** (exit `0`, 21 items / 1.28 GB listed, zero protected/non-konbu/weights files listed)
  - `python3 -B tests/test_packages.py`: **PASS** (`6/6`)
  - Formal coverage freshness check: `.raven/coverage/report.json` SHA-256 `aed318e8f6c34de009abae505dfb9c693b6c46dbd638fc006f0593571aeedf2c`, `0` files under `core/`, `proofs/`, `specs/`, `replay/`, `coverage/` newer than `report.json`.

---

## Formal Coverage Assessment

- **Scope impact**: `S14-model-cleanup` touches only `model/gpt2/weights.odin`, `model/fetch/`, `cmd/konbu-model/`, `app/konbu-ui/`, `tests/`, `docs/`, and `design-docs/design.md`. No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified, and no new core procedures or exemptions were introduced.
- **Lean** (reusable uncached `mise run coverage:full` evidence from S13, log `/Volumes/NVME 4TB/builds/raven/konbu-6fbe87a0da6a8715/coverage/formal-runs.jsonl`, `.raven/coverage/report.json` SHA-256 `aed318e8f6c34de009abae505dfb9c693b6c46dbd638fc006f0593571aeedf2c`):
  - All 7 Lean-verified core packages (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`, `core/verify`): `82/82` procedures mapped (`0` exemptions), `111/111` functional theorems passed, `82/82` `no_fault` obligations proved, `lean_audit` ok (`14` modules, `7,327` declarations, `0` problems), `238/238` (`100%`) mutants killed.
- **Quint & Native Replay** (same uncached `coverage:full` evidence):
  - All 3 Quint-verified core packages (`core/compose`, `core/fix`, `core/request`): `44/44` procedures mapped (`0` exemptions), `40/40` (`100%`) actions reached, `324/324` (`100%`) instrumented branches reached in native replay (`replay/{compose,fix,request}`), `32/32` witnesses and `44/44` fault probes verified, `131/132` mutants killed (`100%` of procedures with at least one killed mutant).
- **Overall assessment**: Formal coverage is intact and unchanged (`126/126` core procedures mapped, `0` exemptions, `160/160` mapped items passed, `126/126` obligations, `369/370 = 99.73%` mutants killed, `no_cache: true`, `passed: true`).

### Deferred Integration Checks

Per `AGENTS.md`, `.raven/workflow/current.json`, and `.raven/workflow/verify.log`, the following remain deferred to Stage 4 integration / owner confirmation:
- Complete offline suite `mise run test` (including `tests/coverage_negative.py` and `mise run verify:sanitizers`).
- Uncached full formal coverage `mise run coverage:full` (to refresh `product_lines` / `core_share_pct` after S14 additions in final integration).
- Full release bundle rebuild and check (`mise run bundle`, `mise run bundle:check`) so the bundled `Konbu.app/Contents/MacOS/konbu-model` and `konbu-ui` include the S14 cleanup feature.
- Full evaluation (`mise run eval`, `mise run model:parity all`, `mise run model:bench all`) and soak test (`mise run soak`).
- Owner-only on-screen verification of the **Clean unused files…** preview and confirmation flow in live `konbu-ui` ([docs/manual-check.md](../../docs/manual-check.md)).

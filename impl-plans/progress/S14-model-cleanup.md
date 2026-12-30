# Progress: S14-model-cleanup

## Summary

Implemented safe, opt-in cleanup of certainly unused model files shared between `cmd/konbu-model clean` and the `app/konbu-ui` Models page, with open-model advisory locking in `model/gpt2`.

## What Was Built

1. **Open-model detection (`model/gpt2/weights.odin`)**:
   - `gpt2.open_weights` opens `konbu.weights` with `O_CLOEXEC`, acquires an advisory shared lock (`flock(LOCK_SH | LOCK_NB)`), and holds `lock_fd` on `Mapped_Weights` (guarded by `has_lock_fd`) until `close_weights` closes it. Multiple concurrent readers share `LOCK_SH`, child processes never inherit the descriptor, and OS crash cleanup releases it automatically.
2. **Shared cleanup planner and executor (`model/fetch/clean.odin`)**:
   - `plan_clean` builds a deterministic, sorted list (`Clean_Plan`) of certainly unused files inside `models_dir` with relative path, exact byte size, and reason (`Clean_Reason`), without deleting anything:
     - Downloaded source files of a manifest model whose `konbu.weights` passes full metadata, tokenizer, and `source_sha256` verification (`Verified_Model_Source`).
     - Stale leftovers of downloads that no longer run (`.staging-*` files/empty dirs and unlocked `.staging-*.lock`, `Stale_Download_Leftover`).
     - Konbu-created files of retired models `zenz-v3.5-xsmall` and `nagamochi-v1-stage2` (`Retired_Model_File`).
     - Explicitly named non-chosen installed manifest models (`Named_Unused_Model_File`) only when named by the user, never by the general action.
   - Explicit allowlist + safety guards:
     - Chosen model weights (which hold both Metal and CPU fallback sections), licence/notice texts (`LICENSE`, `NOTICE`, `COPYING`, `CC-BY*`, etc.), `settings.json`, and files/directories konbu did not create are never listed.
     - Symlinks (`models_dir` itself, model dirs, `source/`, `.staging-*`, `konbu.weights`, and individual files) are checked via `lstat` / `O_NOFOLLOW` and never followed, listed, or deleted; path traversal in `named_model` is rejected.
     - Running downloads (active `flock` on `.staging-*.lock`) and open models (`flock(LOCK_EX | LOCK_NB)` contending with `LOCK_SH` on `konbu.weights`) are skipped during planning and re-checked immediately before each unlink (holding `LOCK_EX` across `konbu.weights` unlink to eliminate TOCTOU races).
     - `execute_clean` deletes non-weights files before weights, skips a model's weights if an earlier deletion for that model failed, reports every failure in `Clean_Delete_Result.failures`, leaves every installed model usable on partial failure, and prunes only now-empty konbu-owned directories via `rmdir`.
   - `read_chosen_model_from_settings` reads `settings.json` without mutating it, migrating retired model names and falling back safely to `genmai-90M` on missing or broken files.
3. **CLI command (`cmd/konbu-model/main.odin`)**:
   - Added `konbu-model clean [NAME] [--dir DIR] [--manifest PATH] [--settings PATH] [--delete]` (also accepting `--model NAME`).
   - Dry-run lists every item with path, byte/human size, and reason and deletes nothing; `--delete` deletes that exact list and exits non-zero if any deletion fails or if the target is invalid/chosen.
4. **Models page UI action (`app/konbu-ui/scene.odin`, `app/konbu-ui/pages.odin`)**:
   - Added one **Clean unused files...** action (`ID_MODEL_CLEAN_SCAN`) at the top of the Models page backed by `model_fetch.plan_clean` / `execute_clean`.
   - Clicking it shows the exact same list (paths, sizes, reasons, total, and skips) and asks for explicit confirmation (**Delete listed files** `ID_MODEL_CLEAN_CONFIRM` / **Cancel** `ID_MODEL_CLEAN_CANCEL`) before deleting anything. Nothing is deleted automatically, and previews reset on model switch or download start.
5. **Tests & documentation**:
   - `model/fetch/clean_test.odin`: 7 unit tests covering verified sources + identical Accelerate/Plain CPU fallback scores + re-download; damaged/truncated/bad-magic/mismatched-SHA/missing weights keeping sources; retired `zenz-v3.5-xsmall` & `nagamochi-v1-stage2` cleanup preserving `LICENSE`, `NOTICE.txt`, `settings.json`, and user/non-konbu files; named unused model deletion, chosen-model refusal, path-traversal refusal, and open-model planning + TOCTOU guards; active download lock vs stale `.staging-*` leftovers; symlinks (model dir, `source`, weights, staging, and `models_dir` itself) never followed; partial failure (`chmod 0500`) reporting errors while keeping installed models usable; and `read_chosen_model_from_settings`.
   - `cmd/konbu-model/clean_test.odin`: CLI dry-run, chosen refusal, `--delete`, Metal + Accelerate score preservation, and `KONBU_HOME` default resolution.
   - `app/konbu-ui/ui_test.odin`: unattended gekko test (`test_s14_models_page_clean_preview_cancel_and_delete`) verifying zero automatic deletion, exact plan parity between UI preview and `plan_clean`, Cancel preserving all files, Confirm deleting only listed files, and installed model remaining openable.
   - `tests/test_model_fetch_lifecycle.py`: end-to-end `konbu-model clean` / `--delete` CLI test including a live FIFO download left untouched while running.
   - Updated `design-docs/design.md` (§8.1, §11.2), `docs/install.md`, `docs/settings.md`, and `docs/manual-check.md`.

## Verification Commands and Results

All checks ran in the foreground on 2026-12-30.

| Command | Result |
|---|---|
| `mise run verify:packages` | PASS (`Darwin imports checked in 122 production files`, all package boundary rules green) |
| `mise run verify:safety` | PASS (`odin safety: 173 files, 0 findings`, 6 safety checker tests, `odin check` on all 35 packages, 7 safety example tests) |
| `mise run verify:ui` | PASS (`settings` 7/7, `model/fetch` 17/17, `app/konbu-ui` 21/21, `test_ui.py` smoke ok, `test_model_fetch_lifecycle.py` PASS including clean CLI & live FIFO download guard) |
| `mise run model:fetch all` | PASS (`genmai-90M` 76,054,528 B / 148 tensors, `genmai-310M` 336,232,448 B / 292 tensors) |
| `mise run model:conformance all` | PASS (`genmai-90M` & `genmai-310M`: accelerate, plain, metal `zero_copy=true open_cbs=0`, 16-cand cross-backend diff `<= 5.87e-4`, right-context & 5-beam parity) |
| `odin test cmd/konbu-model -all-packages` (test flags, fatal bad memory) | PASS (60/60 tests across `model`, `model/bpe`, `model/gpt2`, `model/gpt2/metal`, `model/fetch`, `cmd/konbu-model`) |
| `odin test cmd/konbu-cli` & `odin test cmd/konbu-eval` (importers of `model/gpt2`) | PASS (`cmd/konbu-cli` 3/3, `cmd/konbu-eval` 12/12) |
| `python3 -B tests/test_packages.py` | PASS (6/6 package boundary and test-group coverage tests) |
| Real-model APFS clone check in `./bin/raven builds run` | PASS (`konbu-model clean` listed 21 items / 1.28 GB on real `.raven/models` clone; `--delete` removed verified sources & retired konbu files while preserving `genmai-90M/konbu.weights`, `genmai-310M/konbu.weights`, `nagamochi-v1-stage2/source/LICENSE`, and non-konbu dirs; real `genmai-90M` & `genmai-310M` Metal `parity-eval` logits byte-for-byte identical before and after via `cmp`) |

## Formal Coverage Status

- No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified.
- Zero core procedures, theorems, invariants, witnesses, fault probes, thresholds, or gates were added, removed, or weakened; prior formal coverage evidence in `.raven/coverage/report.json` remains intact and reusable.

## Deferred to Stage 4 Integration / Unverified

- Full offline suite `mise run test` (including `tests/coverage_negative.py` and `verify:sanitizers`).
- Uncached formal coverage `mise run coverage:full`.
- Full release bundle rebuild and check (`mise run bundle`, `mise run bundle:check`), full evaluation (`mise run eval`, `mise run model:parity all`, `mise run model:bench all`), and soak test (`mise run soak`).
- Interactive on-screen inspection of the **Clean unused files…** preview/confirmation flow in a live macOS `konbu-ui` window (recorded as unverified in `docs/manual-check.md`).

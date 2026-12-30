# Independent Implementation Review: L7-settings-bugs

Date: 2026-12-29  
Slice: `L7-settings-bugs` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/L7-settings-bugs.md))  
Reviewed against: [requirements.md](../requirements.md) (R2, R8, R9), [design.md](../design.md) (Sections 4.3, 11.2, 14), [gekko-changes.md](../gekko-changes.md), [astra-6.3-logic/platform.md](astra-6.3-logic/platform.md) (LP13, LP14, LP16, LP17), [astra-6.3-logic/model.md](astra-6.3-logic/model.md) (LM6), [astra-6.3-logic/lifetime.md](astra-6.3-logic/lifetime.md) (LL1, LL6, LL7, LL8), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings. All three findings from the prior review have been resolved and independently verified.

---

## Acceptance Check

1. **Each finding is first reproduced by a test that fails on the old code. The progress file names test and result for every finding**: **Met.**
   - [impl-plans/progress/L7-settings-bugs.md](../../impl-plans/progress/L7-settings-bugs.md) documents pre-fix failing reproductions and post-fix passing results for all eight findings (`LP13`, `LP14`, `LP16/LM6`, `LP17`, `LL1`, `LL6`, `LL7`, `LL8`) plus the follow-up regression tests added for prior review findings.

2. **A press on Cancel never starts a download, whatever happens between press and release (LP13)**: **Met.**
   - [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L37-L48) separates Download (`ID_MODEL_ACTION_BASE = 100`) from Cancel (`ID_MODEL_CANCEL_BASE = 200`), tracks monotonic `download_id` on `Download_Manager`/`Download_Snapshot` and `pressed_dl_id` on `App`, clears `pressed_id`/`pressed_dl_id` in `app_poll_download` on terminal transition or `download_id` change, and ensures the Cancel branch in `activate_control` only calls `download_cancel` and never starts a download.
   - Verified by `konbu_ui.test_lp13_cancel_release_never_starts_download` across `.Failed`, `.Done`, `.Cancelled`, and unpolled stale-scene releases.

3. **Saving changes only the fields the user changed and keeps what another writer stored. A file that cannot be read is not overwritten, and unknown values, also large numbers, are kept exactly (LP14)**: **Met.**
   - [settings/json_raw.odin](../../settings/json_raw.odin) implements a strict RFC 8259 top-level JSON object scanner that preserves unknown top-level values as exact raw JSON lexemes (`18446744073709551615`, arbitrary-precision integers, high-precision decimals, scientific notation, UTF-8 strings, arrays, nested objects) while rejecting malformed and concatenated JSON.
   - [settings/settings.odin](../../settings/settings.odin#L313-L368) distinguishes `ENOENT` (`.Not_Found`) from unreadable files and directories (`.IO_Error`) in `read_file_strict`, refuses to overwrite unreadable files in `save_fields`/`save`, merges only requested `Fields` onto the latest readable document on disk, and writes via sibling temp file + `fsync` + `close` + atomic `rename`.
   - [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L351-L426) saves only the single field changed by each control and refreshes `app.cfg` from the merged result.
   - Verified by `settings.test_lp14_unreadable_file_and_large_unknown_numbers` and `konbu_ui.test_lp14_ui_save_preserves_concurrent_writer`.

4. **Installed is shown only for a file that the adapter would open, tested for both models with missing, 47 and 48 byte, cut, foreign and intact files. The check does not load the weights and does not block the window (LP16 / LM6)**: **Met.**
   - [model/zenz/inspect.odin](../../model/zenz/inspect.odin) and [model/rwkv/inspect.odin](../../model/rwkv/inspect.odin) read only the 16 KB header and small compiled tokenizer section via `pread` (never mapping or loading weight matrices) and validate magic, version, adapter name, config, section bounds (including `SECTION_MATRICES_F16` for zenz), tensor layout, and compiled BPE table, matching `open_weights`/`open_f16_weights` tensor-for-tensor.
   - [model/bpe/bpe.odin](../../model/bpe/bpe.odin#L50-L108) now rejects `hdr.vocab_size == NO_TOKEN` (`0xFFFFFFFF`) and computes `offsets_count := u64(hdr.vocab_size) + 1` and `offsets_bytes` in `u64` with explicit `max(int)` guards before slicing, eliminating the prior `u32` wraparound panic on corrupted BPE headers.
   - Verified across missing, 47B, 48B, header-only, mid-section cut, wrong-version, corrupted BPE `vocab_size = 0xFFFFFFFF`, foreign, no-f16, and intact fixtures for both `zenz-hc4` and `rwkv7` (`model_fetch.test_lp16_lm6_model_installed_rejects_truncated_and_foreign`, `konbu_ui.test_lp16_ui_model_page_states_missing_invalid_installed`).

5. **At every size the window allows, all controls, messages and the licence, size and source of each model can be reached (LP17)**: **Met.**
   - [vendor/gekko/window/types.odin](../../vendor/gekko/window/types.odin#L64-L67), [vendor/gekko/window/session.odin](../../vendor/gekko/window/session.odin#L27-L32), [vendor/gekko/window/backend.odin](../../vendor/gekko/window/backend.odin#L320-L322), and [vendor/gekko/window/appkit.odin](../../vendor/gekko/window/appkit.odin#L148-L154) add general-purpose `Config.min_width`/`min_height` wired to `setContentMinSize:`, validated in `config_valid`, exposed via `content_min_size`, tested in `vendor/gekko/window/window_test.odin`, and documented in [design-docs/gekko-changes.md](../gekko-changes.md).
   - [app/konbu-ui/main.odin](../../app/konbu-ui/main.odin#L219-L220) sets `MIN_WIDTH` (`320.0`) × `MIN_HEIGHT` (`240.0`) on the `NSWindow`, and [app/konbu-ui/scene.odin](../../app/konbu-ui/scene.odin#L159-L165) / [scene.odin](../../app/konbu-ui/scene.odin#L291-L345) / [pages.odin](../../app/konbu-ui/pages.odin) align `app_max_scroll`, `rebuild_scene_pass`, `app_rebuild_scene`, and `draw_scrollbar` on actual window dimensions with zero mismatch.
   - Pre-download disclosures (Size, Licence, Source, Repository) precede each model's action button; vertical scrolling works via wheel/trackpad, keyboard (`Up`/`Down`/`PageUp`/`PageDown`/`Home`/`End`), and scrollbar; narrow/short layouts wrap cleanly.
   - Verified by `konbu_ui.test_lp17_small_window_controls_and_disclosure_reachable` (asserting `window.content_min_size(w) == (320, 240)` on a live unattended `NSWindow`, reachability at `320×240`, `420×260`, `720×320`, `720×560`, and exact scroll/bounds alignment even at sub-minimum synthetic sizes `720×120` and `200×320`).

6. **Interrupting a download, by a signal, by quitting or by a crash, leaves no transfer running, and the next download removes what is left without touching one that still runs (LL1)**: **Met.**
   - [model/fetch/staging.odin](../../model/fetch/staging.odin) wraps `/usr/bin/curl` in a POSIX `/bin/sh` parent-death watcher (`exec 3<&0`, sending `SIGKILL` to `curl` on pipe EOF), guards every staging directory with an `flock(LOCK_EX | LOCK_NB)` lock file, and verifies `fstat(fd)` against `stat(lock_path)` on `(st_dev, st_ino)` (`fd_matches_path`) after `flock` in both `create_locked_staging` and `cleanup_stale_staging` (closing the prior TOCTOU window).
   - [cmd/konbu-model/main.odin](../../cmd/konbu-model/main.odin#L59-L108) installs async-signal-safe `SIGINT`/`SIGTERM` handlers wired to `opts.cancel`.
   - [app/konbu-ui/main.odin](../../app/konbu-ui/main.odin#L80-L93) installs `hooks.close_request` calling `download_cancel_and_join(&app.downloads)` before allowing close or application termination (Dock quit / logout).
   - Verified by `tests/test_model_fetch_lifecycle.py` (`SIGTERM`, `SIGINT`, `SIGKILL`, stale cleanup), `model_fetch.test_ll1_live_staging_protected_and_ll7_cancel_during_convert`, and `konbu_ui.test_ll1_ui_quit_cancels_and_joins_active_download`.

7. **A download that stalls ends with a clear message, one that is longer than the manifest says is stopped near the expected size, and files that passed their check are not downloaded again after a later file failed (LL6, LL7)**: **Met.**
   - [model/fetch/staging.odin](../../model/fetch/staging.odin#L244-L480) configures `--connect-timeout 30`, `--speed-limit 1`, `--speed-time`, `--max-filesize` (for `https`), enforces an explicit `stall_timeout_ms` (default 60,000 ms) in the 10 ms `poll` loop, and aborts immediately before writing when `bytes_written + chunk_len > file_size`.
   - [model/fetch/fetch.odin](../../model/fetch/fetch.odin#L555-L558) atomically moves each verified file into `source/` immediately after its size and SHA-256 pass so later file failures or cancel during conversion reuse cached verified files.
   - Verified by `model_fetch.test_ll6_oversized_download_stopped_near_expected_size`, `model_fetch.test_ll6_stalled_fifo_times_out_with_clear_message`, `model_fetch.test_ll1_stale_staging_cleanup_and_ll7_verified_files_kept`, and `model_fetch.test_ll1_live_staging_protected_and_ll7_cancel_during_convert`.

8. **A weights file with a token number outside the vocabulary is refused at opening by every backend, and a file that fetch installs opens with the default backend (LL8)**: **Met.**
   - [model/bpe/bpe.odin](../../model/bpe/bpe.odin#L50-L108) rejects out-of-range `byte_to_token`, special IDs, and populated merge `left`/`right`/`merged` entries as well as `vocab_size == 0` / `0xFFFFFFFF` / overflowing sizes.
   - `--no-f16-matrices` and `include_f16_matrices` were removed; `fetch_model` always converts zenz with f16 matrices and verifies both `zenz.open_weights` and `zenz.open_f16_weights` before publishing `konbu.weights`.
   - Verified across all 6 backends (`zenz` plain/accelerate/metal, `rwkv` plain/accelerate/metal) in `bpe.test_ll8_oob_token_ids_rejected`, `zenz_metal.test_ll8_oob_token_ids_refused_by_all_zenz_backends`, `rwkv_metal.test_ll8_oob_token_ids_refused_by_all_rwkv_backends`, `konbu_model.test_ll8b_fetched_zenz_opens_default_metal_and_no_f16_rejected`, and `tests/test_model_fetch_lifecycle.py`.

9. **No theorem, invariant, witness, fault probe, test, threshold or gate is removed or weakened, and the coverage figures do not fall**: **Met.**
   - No files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified by this slice; all thresholds in [coverage/thresholds.json](../../coverage/thresholds.json) are unchanged and all coverage metrics pass at or above baseline.

---

## Independent Verification Commands Run

- `python3 -B .agents/odin-safety/check.py` && `(cd vendor/gekko && python3 -B ../../.agents/odin-safety/check.py window/types.odin window/session.odin window/backend.odin window/appkit.odin window/window_test.odin)` && `python3 -B scripts/verify_packages.py`: **PASS (exit 0)** — `152 files, 0 findings` (konbu), `5 files, 0 findings` (`vendor/gekko/window`), zero `konbu` references in `vendor/gekko/window`, `Darwin imports checked in 112 production files`.
- `odin check vendor/gekko/window -no-entry-point $(scripts/odin_flags.py check)` && `python3 -B scripts/odin-build.py test vendor/gekko/window $(scripts/odin_flags.py test) -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1`: **PASS (exit 0)** — `335/335` tests passed (`0B` leaked).
- Focused slice Odin tests (`scripts/odin_flags.py test`, `-o:none`, fatal bad-memory checks enabled):
  - `settings`: `5/5` PASS (`0B` leaked)
  - `model/bpe`: `5/5` PASS (`0B` leaked)
  - `model/fetch`: `7/7` PASS (`0B` leaked)
  - `model/zenz/metal` (`test_ll8_oob_token_ids_refused_by_all_zenz_backends`): `1/1` PASS (`0B` leaked)
  - `model/rwkv/metal` (`test_ll8_oob_token_ids_refused_by_all_rwkv_backends`): `1/1` PASS (`0B` leaked)
  - `cmd/konbu-model`: `3/3` PASS (`0B` leaked)
  - `app/konbu-ui` (inline on main thread): `10/10` PASS (`0B` leaked)
- Python integration suites:
  - `python3 -B tests/test_ui.py`: **PASS** (`konbu-ui smoke ok draws=2 gpu_completed=2 models=2`)
  - `python3 -B tests/test_model_fetch_lifecycle.py`: **PASS** (`SIGTERM, SIGINT, SIGKILL, stale cleanup, and --no-f16-matrices refusal`)
- Verified `.raven/workflow/verify.log` (`mise run test`, `mise run coverage`, `mise run verify:ui`, `mise run verify:packages`, `mise run verify:safety` all exited `0`) and zero `.main-version` files.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `elapsed_seconds = 173.12`, `failures = []`):

- **Overall (9 `core/*` packages, 79 procedures)**:
  - `core_entries_pct`: `100.00%` (`79/79`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`79/79`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`96/96`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`79/79`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.13%` (`227/229` non-equivalent; `230` counted, `1` equivalent = `0.43%` `<= 10.0%`, threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (`79/79`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`37/37`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `100.00%` (`310/310`, threshold `>= 95.0%`)
  - `core_lines`: `2,634/42,362` (`6.22%`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 12`, `checked_declarations = 4,062`, `problems = []`
- **Lean (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`)**: `38/38` procedures mapped (`0` exemptions), `6/6` extractions fresh, `6/6` proofs verified (`reused`, always-on `CheckAll.lean` audit passed), `50/50` theorems passed, `38/38` `no_fault` obligations covered, `106/107` mutants killed (`dict` `21/22`, `kana` `15/15`, `lattice` `26/26`, `rank` `8/8`, `segs` `15/15`, `text` `21/21`).
- **Quint (`core/compose`, `core/fix`, `core/request`)**: `41/41` procedures mapped (`0` exemptions), `3/3` extractions fresh, `7/7` Apalache checks passing (`reused`), `26/26` witnesses reached (`compose` `13/13`, `fix` `9/9`, `request` `4/4`), `41/41` fault probes passed, `37/37` actions reached (`100.0%`), `310/310` branches reached (`100.0%`), `121/122` non-equivalent mutants killed (`compose` `53/54` with `1` justified equivalent in `compose.erase:111`, `fix` `44/45`, `request` `24/24`).
- **Assessment**: No `core/` procedures were added or modified by `L7-settings-bugs` (changes are in `settings/`, `app/konbu-ui/`, `model/`, `cmd/konbu-model/`, `tests/`, `vendor/gekko/window/`, `design-docs/design.md`, and `design-docs/gekko-changes.md`). All formal coverage metrics pass with zero exemptions and zero regressions.

---

## Findings

None.

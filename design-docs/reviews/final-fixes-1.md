# Implementation Review: final-fixes-1

- **Date**: 2026-12-31 01:15 JST
- **Decision**: **Approved (`approved: true`)** — 0 High, 0 Medium, 2 Low observations.
- **Scope**: Independent review of slice `final-fixes-1` against `impl-plans/slices.json`, [design-docs/reviews/final.md](final.md), [design-docs/requirements.md](../requirements.md) (`R2`, `R3`, `R7`, `R10`), [design-docs/design.md](../design.md), [impl-plans/progress/final-fixes-1.md](../../impl-plans/progress/final-fixes-1.md), `.raven/workflow/verify.log`, and the exact lane checkout (`vendor/raven` `d097364f9215b92769a6e1d103569eab4a623684`).

---

## 1. Evidence & Input Audit

Audited all 18 author verification manifests in `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence` (linked by `.raven/workflow/evidence-root`) plus the baseline uncached `coverage:full` record (`16af9154de6e`) and the lane's `.raven/workflow/verify.log`:

- **Synchronized inputs & integrity**: Every one of the 18 author evidence records (`verify:packages`, `verify:safety`, `run_tests.py --check-only`, `settings` test, `worker` normal/ASan/TSan, `engine` normal/ASan, `tests/test_imk_client.py` debug/ASan/release, `bundle`, `bundle:check`, `eval:typing`, `eval:keys`, `eval:app`, `eval:context`, `eval:long`, `soak`) has `result = "passed"`, intact log SHA-256 (`log_hash` verified), Raven commit `d097364f9215b92769a6e1d103569eab4a623684`, and **`0` stale / `0` missing inputs across all `1,947` tracked files**.
- **Exact changed file set** (diffed against `coverage:full` baseline `16af9154de6e` + mtime scan): 1 added file (`app/konbu/app_eval.odin`), 18 modified tracked inputs (`app/konbu/{bench,main,selftest}.odin`, `docs/requirements-status.md`, `engine/{model_rank,session_keys}.odin`, `eval/README.md`, `imk/{controller_darwin_test,model_host,model_host_darwin_test,session_host}.odin`, `mise.toml`, `scripts/eval_all.py`, `settings/{settings,settings_test}.odin`, `worker/{job,worker,worker_test}.odin`), plus docs (`design-docs/{design,measurements}.md`, `impl-plans/progress/final-fixes-1.md`).
- **Unchanged protected trees**: Zero files under `core/`, `proofs/`, `specs/`, `replay/`, `coverage/`, `model/`, `vendor/gekko/`, `vendor/raven/`, or `design-docs/model-baseline.md` (untouched at `2026-12-30 12:43:28`, `12,224` B) were modified.
- **Lane `verify.log`**: All 10 slice checks (`verify:packages`, `verify:safety`, `eval:typing`, `eval:keys`, `bundle`, `bundle:check`, `eval:context`, `eval:long`, `soak`, `tests/test_imk_client.py`) passed with `exit 0` at load `1.22`–`2.10`. No missing, failed, or stale check required re-running.

---

## 2. Acceptance Criteria & Correctness Audit

1. **High 1 — Activation-time `konbu.weights` watching (`settings/`, `imk/`, `app/konbu/selftest.odin`)**: **Met.**
   - `settings.file_stamp` (`settings/settings.odin:292-329`) uses `posix.stat` (following symlinks, requiring `S_ISREG`) with a stack path buffer to capture `{exists, size, mtime_sec, mtime_nsec, dev, ino}`.
   - `imk/model_host.odin` (`weights_file_stamp`, `set_active_model_cfg`, `apply_loaded_settings`, `model_host_on_activate`) snapshots `<dir>/konbu.weights` at worker startup and on reload (handling self-aliasing safely on `active_model_cfg.dir` and `configured_model_name`), reloads on any stamp change at `activateServer:` (missing -> half-written -> valid -> replaced/repaired -> removed, and after 3-failure `.Off`), and retries on `settings.json` re-save when unready.
   - Verified via grep and inspection that no file check or model load occurs in any key event; unchanged loaded weights are never reloaded.
   - End-to-end tests go through `controller_activate` (`activateServer:`) without direct reload calls in both `imk/model_host_darwin_test.odin` (`test_final_fixes_high1_model_arrives_half_written_and_replaced_on_activate`) and `app/konbu/selftest.odin` (`check_real_model_settling_and_reload` with real `genmai-90M` and production `resolve_model_config`).
2. **Medium 2 — Shared generation & Round 2 pipeline (`engine/`, `worker/`, `imk/`)**: **Met.**
   - **One shared implementation per rule (zero second copies)**:
     - `engine.decide_generation` (`engine/model_rank.odin:210-252`: `core/rank.should_run_live_generation` 1-beam live / `should_run_generation` 5-beam pause + `best_kkc_draft_surface_strings`) is called by `rank_two_round_with_deadline`, `session_score_sync`, and `imk_generate_gate` via `worker.Options.generate_gate`.
     - `core/request.begin_generate` is called under `w.mu` in `worker/worker.odin:859` before `adapter.generate`.
     - `engine.filter_verified_generated` (`engine/model_rank.odin:259-304`: deduplication + Lean-proved `engine.verify_reading`) is called by `rank_two_round_with_deadline`, `session_score_sync`, and `imk_verify_generated` via `worker.Options.verify_generated` over immutable `st.eng.dict` (worker thread is joined in `session_table_destroy` before teardown).
     - Surviving novel verified candidates are scored in `worker/worker.odin:942-984` reusing Pass-1 KKC log-probs (`known_kkc_log_probs`), respecting `&w.cancel`, deadline, and `model.quantize`, with clean ownership transfer and zero leaks verified under normal/ASan/TSan (`16/16`).
     - `imk/model_host.odin:854-892` wraps verified generated surfaces via `engine.make_beam_candidate` and delivers them through `engine.session_add_generated` (`core/compose.add_generated`, prefix-segment alignment via `align_beam_candidate_segments` in `engine/session_keys.odin:1728-1889` preserving UTF-8 boundaries and `free_candidate_output` ownership).
     - `engine.decide_round2` (`engine/model_rank.odin:175-196`, enforcing `!live`) is shared by `rank_two_round_with_deadline`, `session_score_sync`, and `imk/model_host.odin:918`.
   - Cancellation, non-blocking keys, frozen `Choose` list, untouched chosen candidate, and late `.Deadline` rejection (matching `specs/request_spec.qnt` `saw_generate_late` / `deliver`) are all verified in `worker/worker_test.odin` and `imk/model_host_darwin_test.odin`.
3. **App-path evaluation & measurements (`app/konbu/app_eval.odin`, `app/konbu/bench.odin`, `mise.toml`, `scripts/eval_all.py`)**: **Met.**
   - `mise run eval:app` (hash `b9c8249f114b`, merged into `scripts/eval_all.py`) drives all `307` `mozc.tsv`, `270` `context.tsv`, and `40` `long.tsv` rows through `KonbuInputController` + `Fake_Client` + `worker.Worker` + real `genmai-90M` Metal and compares row by row against `engine.rank_two_round` / `engine.convert_and_rank`:
     - `mozc` (307): dict `71.01%` | engine `88.93%` | app pause `88.93%` (`306/307`), app live `87.95%` (`303/307` vs engine live, `300/307` vs engine pause).
     - `context` test (134/270): dict `44.03%` | engine `82.84%` | app pause/live `82.84% (+38.81)`, `270/270` exact match across all comparisons.
     - `long` (40): engine `28/40` | app live `25/40` (`33/40` vs engine live, `32/40` vs engine pause).
     - Timing & footprint: `keys` `0.0301 / 0.3856 ms`, `live` `11.51 / 22.60 ms`, `pause` `13.40 / 29.01 ms`, `footprint` `56.36 / 62.08 MB`, `0` invariant errors, `198` generations delivered, `14` Round-2 published; all `16` differences listed and explained.
   - `eval:keys` extended with `app_path_requests` (`live 17.58/28.91 ms`, `pause 18.38/140.03 ms` in `verify.log`), blocked-model key p99 `0.1215 ms`, `300/300` finished, footprint `9.77 MB` / `44.94 MB` (`62.33 MB` peak). No deadlines, thresholds, or gates were raised or weakened; missed targets are reported honestly.
4. **Low 3 — Documentation & measurements**: **Met.** `eval/README.md`, `design-docs/design.md`, `docs/requirements-status.md`, and `design-docs/measurements.md` reflect the final logs and distinguish app-path vs engine-path figures; `design-docs/model-baseline.md` is untouched.

---

## 3. Formal Coverage Assessment

- **Lean 4 & Quint (`mise run coverage:full`, baseline hash `16af9154de6e`, `2,338.56 s`, Raven `d097364f9215b92769a6e1d103569eab4a623684`)**:
  - Zero files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were changed by `final-fixes-1`; all existing Lean proofs (`7` packages, `14` modules, `7,327` declarations, `0` problems) and Quint bounded checks (`3` packages: `core/compose` & `core/fix` `up to 4 steps`, `core/request` `up to 7 steps`, all recorded Apalache `NoError` evidence where `Veil: no verdict`, plus `40/40` actions and `324/324` branches reached in native replay, `126/126` procedures mapped with `0` exemptions, `369/370 = 99.73%` mutants killed with `1 not_decided` in `core/fix.revert`) remain intact and reusable.
  - No new `core/` procedures or state-machine transitions were needed: `worker` and `imk` now exercise the already-proved `core/rank.should_run_live_generation`, `core/rank.should_run_generation`, `core/rank.beam_candidate_cost`, `core/verify.verify_reading`, `core/request.begin_generate`, and `core/compose.add_generated` bridges end to end.
- **Deferred to Stage 4 Integration**:
  - Complete offline `mise run test` (including `tests/coverage_negative.py`, `panel` ASan, `app/konbu-ui` tests, `test_model_fetch_lifecycle.py`).
  - Complete uncached `mise run coverage:full`.
  - Full merged `mise run eval` (producing merged `.raven/eval/report.json` with `app_path` alongside `dict`, `typing`, `context`, `check`, `second`, `long`, and `keys`).
  - `mise run eval:external`, `mise run model:parity all`, `mise run verify:gekko`, `mise run verify:ui`, and owner-only live macOS manual checks (`docs/manual-check.md`).

---

## 4. Findings (Non-Blocking Low Observations)

1. **Low — `eval:app` checks `len(surf) > 0` for `reading_ok` on `long.tsv` instead of verifying chunked readings**
   - **Location**: [app/konbu/app_eval.odin:290-294](../../app/konbu/app_eval.odin#L290-L294)
   - **Evidence**: Because `core/verify.verify_reading` caps at `MAX_READING_RUNES = 64`, `drive_app_row` falls back to `if is_long { reading_ok = len(surf) > 0 }` rather than verifying each committed chunk's reading (e.g., via `verify_reading` per committed prefix or accumulated `inserted_reading` as in `app/konbu/soak.odin`). All 40 current `long.tsv` outputs were audited (`32/40` match `engine` verbatim and all `8` differing rows preserve exact readings, with `verify_protected_spans` and `path_ok_failures == 0` enforced), so no bug is present today.
   - **Suggested follow-up**: In a future cleanup, verify committed chunk readings during `drive_app_row` when `is_long == true` so a silent truncation on long inputs cannot pass `reading_ok`.

2. **Low — `eval:app` `gates` JSON omits explicit `<= 20 ms` request-p50 gate field, and `measurements.md` `m089` prose slightly overstates `decide_round2` coupling**
   - **Locations**: [app/konbu/app_eval.odin:798-805](../../app/konbu/app_eval.odin#L798-L805), [design-docs/measurements.md:911](../../design-docs/measurements.md#L911)
   - **Evidence**: `app_eval.odin` prints and records `live_p50_ms` (`11.51 ms <= 20 ms`) and `pause_p50_ms` (`13.40 ms <= 20 ms`), both comfortably passing the Design 16 `<= 20 ms` request p50 limit, without adding a boolean gate key for them in `app.json`. Separately, `measurements.md:911` says generated `暁に船を射出す` joins "before Round 2 prefix check decides whether a Round 2 split is needed", whereas `imk/model_host.odin:918` passes only Pass-1 scores to `decide_round2` (the `m089` difference is due to worker generation running/consuming deadline budget before Round 2 rather than changing `decide_round2`'s inputs).
   - **Suggested follow-up**: Optionally add `app_live_p50_le_20ms` / `app_pause_p50_le_20ms` to `app.json` gates and tighten the one-sentence `m089` prose in `measurements.md`.

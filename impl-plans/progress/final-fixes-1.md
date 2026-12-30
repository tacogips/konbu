# Progress: final-fixes-1

## Summary

Resolved all three findings from `design-docs/reviews/final.md` (High 1, Medium 2, Low 3) at their causes without weakening any test, theorem, invariant, threshold, or gate:

1. **High 1 (`R7`)**: `Konbu.app` now watches `<dir>/konbu.weights` via `settings.File_Stamp` at `activateServer:` (never during key events), so starting without the default model (`genmai-90M`) and later placing, finishing, replacing, or repairing `konbu.weights` loads and uses the model on the next activation without restarting and without changing `settings.json`. Unchanged loaded weights are never reloaded.
2. **Medium 2 (`R2`, `R3`, `R10`)**: Wired reading-verified beam generation (1-beam live / 5-beam pause), `draft_surface`, `core/request.begin_generate`, `engine.verify_reading`, novel-candidate scoring (reusing Pass-1 KKC log-probs), `core/compose.add_generated`, and `!live` Round 2 gating into `worker` and `imk/model_host.odin` through **ONE shared implementation** in `engine/model_rank.odin` (no second copy).
3. **App-Path Evaluation & Measurements (`R2`, `R3`, `R10`)**: Added `konbu --self-test --eval-app` (`mise run eval:app`, merged into `scripts/eval_all.py`) driving all 307 `mozc`, 270 `context`, and 40 `long` rows through the real `Konbu.app` path (`KonbuInputController` + worker + real `genmai-90M`) and comparing row by row against `engine.rank_two_round` / `engine.convert_and_rank`, plus extended `eval:keys` with `app_path_requests`.
4. **Low 3**: Updated `eval/README.md`, `design-docs/design.md`, `docs/requirements-status.md`, and `design-docs/measurements.md` to reflect the final logs and distinguish app-path vs engine-path figures while leaving `design-docs/model-baseline.md` untouched.

Zero files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified.

## What Was Built

### 1. High 1 — Activation-Time `konbu.weights` Stamp Watching (`settings/`, `imk/`, `app/konbu/selftest.odin`)

- **`settings/settings.odin`, `settings/settings_test.odin`**:
  - Added `File_Stamp` (`exists`, `size`, `mtime_sec`, `mtime_nsec`, `dev`, `ino`) and stack-buffered `file_stamp(path)` (`posix.stat` checking `S_ISREG`).
  - Added `test_file_stamp_detects_create_grow_replace_and_remove` (8/8 `settings` tests pass).
- **`imk/session_host.odin`, `imk/model_host.odin`**:
  - Added `active_model_cfg`, `watched_weights_stamp`, and `model_generations_delivered` to `Session_Table`.
  - `model_host_on_activate` snapshots `<dir>/konbu.weights` at worker startup and on reload. On subsequent activations, it re-checks `settings.file_stamp` for the active non-`.None` model and calls `session_table_reload_model` whenever the stamp changes (file appears, grows after a half-written failure, is replaced/repaired, or is removed).
  - `apply_loaded_settings` also reloads if `settings.json` is re-saved while `model_state` is `.Missing`/`.Error`/`.Off` for a non-`.None` model.
  - No file stat or loading runs inside key events; unchanged loaded weights are never reloaded.
- **End-to-end `activateServer:` tests**:
  - `imk/model_host_darwin_test.odin` (`test_final_fixes_high1_model_arrives_half_written_and_replaced_on_activate`): starts with default `genmai-90M` missing -> half-written truncated file (error, not opened for good) -> valid weights written -> `activateServer:` loads `.Ready` and ranks without changing `settings.json` -> unchanged `activateServer:` does NOT reload -> in-place replacement reloads -> runtime `.Error` recovers when weights are repaired.
  - `app/konbu/selftest.odin` (`check_real_model_settling_and_reload`): tests missing -> half-written -> symlinked real `genmai-90M` weights -> unchanged no-reload purely through `resolve_model_config` + `activateServer:`.

### 2. Medium 2 — Shared Generation & Round-2 Pipeline in `engine`, `worker`, and `imk`

- **`engine/model_rank.odin`, `engine/session_keys.odin`**:
  - Exported the single canonical implementations: `Round2_Decision` + `decide_round2`, `Generation_Decision` + `decide_generation`, `best_kkc_draft_surface_strings`, `filter_verified_generated`, and `make_beam_candidate`.
  - Unified `rank_two_round_with_deadline` and `session_score_sync` onto these exact helpers.
  - Added `align_beam_candidate_segments` in `engine/session_keys.odin` (called inside `session_add_generated`) so single-span verified live beam candidates peel reading-verified leading segments matching `display_segs`/`last_cands`, preserving prior prefix segment boundaries for `core/segs.keep_surface` and preventing live-typing bounces (`eval:context` stability: `0.69%`, `0` dict flickers, `0` bounces, `0` settled changes).
- **`worker/job.odin`, `worker/worker.odin`, `worker/worker_test.odin`**:
  - Extended `Job_Meta` with `live` and `has_constraints`; extended `Result` with `generated_scores` and `generated_scored` (`result_generated_scores`).
  - Added pure thread-safe `Generate_Gate_Proc` and `Verify_Generated_Proc` hooks to `worker.Options` / `Worker` (preserving `scripts/packages.json`: `worker` imports only `core/request` and `model`).
  - In `handle_score`: executes `generate_gate` (`decide_generation`), calls `core/request.begin_generate`, passes `draft_surface` and `num_beams` (`1` live / `5` pause) to `adapter.generate`, verifies readings via `verify_generated` (`filter_verified_generated`, freeing dropped surfaces), scores surviving novel verified surfaces via `adapter.score` reusing Pass-1 KKC log-probs, checks `&w.cancel` and deadline, and quantizes with `model.quantize`. `gated_on_result` clears `generated_scored` on `.Drop`/`.Status`.
  - Added `test_final_fixes_worker_gated_verified_scored_generation` (16/16 `worker` tests pass under normal, ASan, and TSan).
- **`imk/model_host.odin`, `imk/controller_darwin_test.odin`, `imk/model_host_darwin_test.odin`**:
  - Wired `imk_generate_gate` (`engine.decide_generation`) and `imk_verify_generated` (`engine.filter_verified_generated` over immutable `st.eng.dict`) into `worker.start`.
  - `model_host_after_step` sets `allow_generate = true`, `live = (comp.live && comp.mode == .Edit)`, `has_constraints = len(constraints) > 0`.
  - `model_host_on_result` integrates verified scored generated candidates via `engine.make_beam_candidate` + `engine.session_add_generated` (`core/compose.add_generated`) and gates Round 2 via shared `engine.decide_round2` (`!live`).
  - Populated reverse-lookup tables (`value_tok_offsets`/`value_tok_indices`) in `build_test_mock_dict` (`imk/controller_darwin_test.odin`) and added `test_final_fixes_medium2_generation_live_list_cancel_and_frozen_choose` verifying live 1-beam, list, classic 5-beam, exact-argmax skip, immediate cancellation on a newer key, frozen `Choose` list, untouched chosen candidate, and late-result rejection. Updated the two S08 Round-2 tests to exercise Round 2 in classic (`!live`) mode and assert live `Edit` skips Round 2.

### 3. App-Path Evaluation & Measurements (`app/konbu/app_eval.odin`, `app/konbu/bench.odin`, `app/konbu/main.odin`, `mise.toml`, `scripts/eval_all.py`)

- Added `app/konbu/app_eval.odin` (`konbu --self-test --eval-app`, `mise run eval:app`, merged into `scripts/eval_all.py` → `.raven/eval/app.json` and `.raven/eval/report.json`).
- Drives every row of `eval/mozc.tsv` (`307`), `eval/context.tsv` (`270`), and `eval/long.tsv` (`40`) through `KonbuInputController` + fake client + `worker` thread + real `genmai-90M` Metal and compares settled results row by row against `engine.rank_two_round` / `engine.convert_and_rank`, listing and explaining all 16 differences:
  - `mozc` (307): dict `71.01%` | engine `pause 88.93%` / `live 88.93%` | **app `pause 88.93%` (`306/307` match)** / **`live 87.95%` (`303/307` vs engine live, `300/307` vs engine pause)** — 1 `app_pause` diff (`m089`: `worker_generation_before_round2_or_deadline_timing`), 7 `app_live` diffs (4 `live_settled_prefix_constraint`: `m052, m057, m186, m280`; 2 `live_1beam_vs_full_5beam`: `m158, m168`; 1 `live_skips_round2_vs_full_round2`: `m089`).
  - `context` (270; 134 test): dict test `44.03%` | engine test `82.84%` | **app test `pause 82.84% (+38.81)` / `live 82.84% (+38.81)`** — **`270/270` exact match across all three comparisons (`0` diffs)**.
  - `long` (40): engine `28/40` | **app live `25/40`** (`33/40` vs engine live, `32/40` vs engine pause) — 8 diffs (`l005, l007, l008, l012, l022, l028, l036` [app hit / engine miss], `l037`), all `session_cap_trim_40_48_vs_segs_64_chunking`.
  - Invariants: `0` reading errors, `0` protected errors, `0` `path_ok` failures (`198` generations delivered, `14` Round-2 published).
- Extended `app/konbu/bench.odin` (`eval:keys`) with `app_path_requests` measuring live & pause request latencies directly through `KonbuInputController` + worker.

### 4. Low 3 — Documentation & Measurements Updates

- `eval/README.md`: fixed `licenses/mozc-LICENSE` → `licenses/MOZC.txt`; documented `eval:app`.
- `design-docs/design.md`: fixed canonical row counts `(context 270, correct 136, planted 116)` at line 882; documented activation-time weights watching (§9.1, §11.2), shared generation/Round-2 rules (§9.1), and `eval:app` (§16, §17).
- `docs/requirements-status.md`: updated `R2`, `R3`, `R7`, `R9`, and `R10` with final `coverage:full` (`16af9154de6e`, `2,338.56 s`, `4,489/62,106 = 7.2%`, `Veil: no verdict` + 10 recorded bounded Apalache checks `up to 4/7 steps`, `1 not_decided` in `core/fix.revert`), High 1, Medium 2, and `eval:app`.
- `design-docs/measurements.md`: updated §1, §2, §4 to final logs (`final-eval.log` `2026-12-31 00:12–00:13 JST`, `coverage:full` `16af9154de6e`) and added the `final-fixes-1` App-Path Parity, Latency, and Memory section distinguishing engine-path vs app-path figures and honestly reporting missed targets.
- `design-docs/model-baseline.md`: **untouched**.

## Verification Commands and Results

- **Raven revision**: `d097364f9215b92769a6e1d103569eab4a623684`
- **Load average at completion**: `1.65 / 1.68 / 1.76` (all eval runs executed with 1m load `< 2.0`: `1.19`–`1.96`)

| Command | Result | Hash & Log Path |
|---|---|---|
| `mise run verify:packages` (`126` production files) | PASS | `5e2a7414b8848a9b17dede2fb3d97086e9565b6712047e775aed04922d9a0484`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/5e2a7414b8848a9b17dede2fb3d97086e9565b6712047e775aed04922d9a0484-1798646272856950000.log` |
| `mise run verify:safety` (`177` files, `0` findings, 6 Python + 7 Odin tests) | PASS | `069bb2dd827a2d651554ca94ca175c8a4882b85f3d9f79e9371fa3b7ee9ff1a9`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/069bb2dd827a2d651554ca94ca175c8a4882b85f3d9f79e9371fa3b7ee9ff1a9-1798646276678644000.log` |
| `python3 -B scripts/run_tests.py --check-only` (`28` test packages across `13` groups) | PASS | `bb1c7483191a5fe04fc7fb6f07e7386c339df828d5b7d1faa16ddab796ef17b4`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/bb1c7483191a5fe04fc7fb6f07e7386c339df828d5b7d1faa16ddab796ef17b4-1798646279249880000.log` |
| `odin-build.py test settings -o:none -vet-unused -vet-shadowing` (`8/8`) | PASS | `09affe290e6c95aad62e99cf65a3b650b3bdeb3fc62a1d8c68612268e06c9c82`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/09affe290e6c95aad62e99cf65a3b650b3bdeb3fc62a1d8c68612268e06c9c82-1798646279595119000.log` |
| `odin-build.py test worker` normal (`16/16`, `ODIN_TEST_THREADS=1`) | PASS | `55c8e2b3cd0e9a553e434f9e5c4e25fc170f9c9dcd86e0f8bfc9578df411a7d6`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/55c8e2b3cd0e9a553e434f9e5c4e25fc170f9c9dcd86e0f8bfc9578df411a7d6-1798646333891920000.log` |
| `odin-build.py test worker` ASan (`16/16`, `ODIN_TEST_THREADS=1`) | PASS | `9fb56076e835141ccd97508e614bfa0e06f6feea85086a77e5dd8d746a8636bc`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/9fb56076e835141ccd97508e614bfa0e06f6feea85086a77e5dd8d746a8636bc-1798646334975294000.log` |
| `odin-build.py test worker` TSan (`16/16`, `ODIN_TEST_THREADS=1`) | PASS | `0a1533d40a5dcc946b189ae6836ea5f7ad6f5665d8645a188e61327fa297da10`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/0a1533d40a5dcc946b189ae6836ea5f7ad6f5665d8645a188e61327fa297da10-1798646336142194000.log` |
| `odin-build.py test engine` normal (`79/79`, `odin_flags.py test`) | PASS | `8914e87a4148cd6075f9b4fab2f1cf6cb336929886a55e4f88d11cd025d05c66`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/8914e87a4148cd6075f9b4fab2f1cf6cb336929886a55e4f88d11cd025d05c66-1798646364516210000.log` |
| `odin-build.py test engine` ASan (`79/79`) | PASS | `9cc131b62ff8fffdd97958ca7f0ccd9fe81cdf2f36d665913ebc6165fc234ecd`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/9cc131b62ff8fffdd97958ca7f0ccd9fe81cdf2f36d665913ebc6165fc234ecd-1798646366870381000.log` |
| `python3 -B tests/test_imk_client.py` (`79/79` × debug, ASan, release + ObjC warnings + guards) | PASS | `5dc05a9cbd059d2015d1c010417ae207d5ffe48231514661ad30d62df8043c4b`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/5dc05a9cbd059d2015d1c010417ae207d5ffe48231514661ad30d62df8043c4b-1798646370092843000.log` |
| `mise run bundle` (release `-o:speed`, ad-hoc signed `bin/Konbu.app`) | PASS | `6680a19ab8e9b7d5cd64fd94f0b5b14c91ce0ebdfee22e0a741e3eaaf4faef15`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/6680a19ab8e9b7d5cd64fd94f0b5b14c91ce0ebdfee22e0a741e3eaaf4faef15-1798646399125967000.log` |
| `mise run bundle:check` (`selectors=12/12`, `typing=50/50`, `scenarios=34/34`, `panel=5/5`, `path_ok_failures=0`, `real_model=OK`, `konbu-ui --smoke` ok) | PASS | `fe901c06169ab26b33219792255214e28105cbbb7965374b6df0a6f94d5eaae0`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/fe901c06169ab26b33219792255214e28105cbbb7965374b6df0a6f94d5eaae0-1798646418721255000.log` |
| `mise run eval:typing` (`323/323` romaji, `50/50` exact, `0.43%` changed, 100k fuzz pass) | PASS | `9d3d305a1618f33f876ceeb8b6f918a1bda80695c0aaa34f21750cf9710bf736`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/9d3d305a1618f33f876ceeb8b6f918a1bda80695c0aaa34f21750cf9710bf736-1798646422711008000.log` |
| `mise run eval:keys` (`no_model 0.0077/0.1196ms`, `blocked 0.0083<=0.5077/0.1222ms 300/300`, `footprint 9.85MB / 45.11MB steady 63.01MB peak`, `app_reqs live 17.09/28.93ms pause 19.21/114.48ms`, load `1.89/1.82/1.83`) | PASS | `3d5f346ad9f94175bd05e97e3c7ec167036a14911c7ab7bec6c4032918310308`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/3d5f346ad9f94175bd05e97e3c7ec167036a14911c7ab7bec6c4032918310308-1798646431623118000.log` |
| `mise run eval:app` (`mozc 88.93%/87.95%`, `context 82.84% 270/270`, `long 25/40`, `key 0.0301/0.3856ms`, `live 11.51/22.60ms`, `pause 13.40/29.01ms`, `footprint 56.36/62.08MB`, `diffs=16`, `0` inv err, load `1.96/1.87/1.84`) | PASS | `b9c8249f114b36513ab0f37f15fa616c94b0c4aeca8588c918b826117cb1d6f3`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/b9c8249f114b36513ab0f37f15fa616c94b0c4aeca8588c918b826117cb1d6f3-1798646457814434000.log` |
| `mise run eval:context` (`mozc 88.93%`, `context test 82.84% (+38.81)`, `270/270` live==classic, `0.69%` stability `0` bounces, `req p50=8.810ms` missed target / `p95=20.873ms` met, `51.74MB`, load `1.19/1.68/1.77`) | PASS | `e0a6875332a397776e16b25122768f3078702ac2db62048b0bf2cea0122d35fb`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/e0a6875332a397776e16b25122768f3078702ac2db62048b0bf2cea0122d35fb-1798646532291019000.log` |
| `mise run eval:long` (`40/40` inc==live, `39/40` vs full, `28/40` exact, `budget_120ms 133.89/170.34ms`, `unlimited 700.54/974.71ms`, `0` errors) | PASS | `6e8b3b11124475cbf0aded854377052bfd00c3d856363ec07517bdc63b44e161`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/6e8b3b11124475cbf0aded854377052bfd00c3d856363ec07517bdc63b44e161-1798646566932018000.log` |
| `mise run soak` (`200,016` keys, `10.57 s`, `259` undos, `17/17` checks, `690` focus, `10` recycles, `lost=0`, `path_ok_fail=0`, `112.30 -> 86.25 MB`, delta `-26.05 MB`, peak `+0.00 MB`, RSS `82.87 MB`, load `1.87/1.73/1.77`) | PASS | `2c99b88db207cd1a93c944da17fb113ea503dfd6987870ba21ee680c7b24cc49`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/2c99b88db207cd1a93c944da17fb113ea503dfd6987870ba21ee680c7b24cc49-1798646645577341000.log` |

## Formal Coverage Status

- Zero files under `core/`, `specs/`, `proofs/`, `replay/`, or `coverage/` were modified.
- Prior uncached `mise run coverage:full` evidence (`16af9154de6eea05f1a14fd0d793235e934b72dcba024d1daeb12eac5f9fd6a0`, `2,338.56 s`, Raven `d097364f9215b92769a6e1d103569eab4a623684`, `126/126` mapped, `160/160` passed, `126/126` obligations, `40/40` actions, `324/324` branches, `369/370 = 99.73%` mutants killed with `1 not_decided` in `core/fix.revert`, `14` Lean modules / `7,327` declarations / `0` problems, 10 recorded bounded Apalache `NoError` checks `up to 4`/`7` steps where `Veil: no verdict`) remains intact and reusable for unchanged core/proof/spec/replay files.

## Deferred to Stage 4 Integration / Unverified

- Complete offline test suite `mise run test` (including `tests/coverage_negative.py`, `panel` ASan, `app/konbu-ui` tests, and `test_model_fetch_lifecycle.py`).
- Complete uncached formal coverage `mise run coverage:full`.
- Full merged `mise run eval` (including `eval:dict`, `eval:check`, `eval:second` with `genmai-310M`, and final merged `.raven/eval/report.json` with `app.json`).
- `mise run eval:external`, `mise run model:parity all`, `mise run verify:gekko`, and `mise run verify:ui` (none of `model/`, `vendor/gekko/`, `correct/`, `panel/`, or `app/konbu-ui/` were modified in this slice).
- Owner-only live macOS verification checklist in `docs/manual-check.md` (installing `bin/Konbu.app` to `~/Library/Input Methods/`, Safari, Terminal, full-screen, second display, secure fields, input menu, live `konbu-ui` download & activation reload, and standalone `vendor/gekko` `mise run check`).

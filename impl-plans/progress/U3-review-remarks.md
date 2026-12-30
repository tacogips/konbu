# Progress: U3-review-remarks

## Summary

Closed all remaining open low findings from the reviews of `G4-speed-and-memory`, `S13-evaluation-and-release-build`, `S14-model-cleanup`, and `U1-japanese-texts`, added dual-budget 2,000-character timing reporting (`120 ms` product budget + `unlimited`) to `konbu-eval long` with a G2/G4/U3 comparison table in `design-docs/measurements.md`, and confirmed that `V1-bounded-verdicts` and `U2-one-return` reviews had zero remaining open low findings.

## What Was Built

1. **S14 low 1 & 2 (`model/fetch/clean.odin`, `model/fetch/clean_test.odin`)**:
   - Added `verify_parent_directories` in `model/fetch/clean.odin` and called it right before every deletion in `delete_one_item` (and before empty-directory pruning in `try_rmdir_if_empty_real_dir`), walking `lstat` on `plan.models_dir` and every intermediate folder between `plan.models_dir` and the target file (`model_dir`, `source/`, `.staging-*/sub/`, etc.) to refuse symlinks introduced after `plan_clean`.
   - Added `plan_removes_model_weights` and re-checked `is_model_weights_open(model_dir, al)` in `delete_one_item` before deleting any non-weights file belonging to a named or retired model removal (or any model whose weights are planned), leaving every file (`source/*`, `.staging-*`, `konbu.weights`) untouched when a model is opened between `plan_clean` and `execute_clean`.
   - Strengthened `test_clean_named_unused_model_and_guards` (`deleted_count == 0`, sources preserved) and added `test_clean_toctou_symlink_intermediate_folders_and_open_model` covering: replacing `source/` and nested `.staging-dead/sub/` with symlinks between plan and execution, replacing `models_dir` with a symlink between plan and execution, and opening `genmai-310M` between plan and execution (verifying `deleted_count == 0` and all 5 planned files survive).
2. **S13 low 1 (`cmd/konbu-eval/context.odin`, `cmd/konbu-eval/l9_eval_test.odin`)**:
   - Added `format_context_summary_labels` in `cmd/konbu-eval/context.odin` so `konbu-eval context --second-model` prints the second model's gates and targets (`[gate >=85%: PASS/FAIL; target >=87%: met/missed]`) and labels timing and memory as `(second model: reported)` instead of default-model `FAIL` labels, while preserving default-model output and all JSON keys.
   - Added `test_u3_second_model_summary_labels` in `cmd/konbu-eval/l9_eval_test.odin`.
3. **S13 low 2 (`app/konbu/soak.odin`, `app/konbu/selftest.odin`)**:
   - Precomputed exact expected committed readings (`compute_expected_soak_row`) for every `eval/typing.tsv` row (full sentence and mid-focus Part 1 / Part 2 split).
   - Added `soak_check_mid_focus_part1`, `soak_check_post_commit`, and `soak_infer_char_commit_reading` in `app/konbu/soak.odin` so mid-focus iterations compare post-`Enter` text against the snapshot captured right after focus change (`mid_snap` / `mid_len`), verify exact committed readings for Part 1, Part 2, regular sentences, and undo/re-commit, and drain any in-flight cancelled Rank GPU request before range checks so Check #1 deterministically completes with findings before the 20k-key baseline (`17/17` checks with findings).
   - Added `check_soak_lost_second_half_detection` in `app/konbu/soak.odin` and wired it into `run_self_test` in `app/konbu/selftest.odin` (exercised by `konbu --self-test` / `mise run bundle:check`), verifying positive detection and catching a silently lost second half, a truncated second-half reading, an altered post-focus prefix, and an end-to-end controller `throw_on_insert` second-half drop where `len(after_text) > len(before_snap)`.
4. **G4 low 1 (`design-docs/design.md`)**:
   - Aligned Section 3 (`core/rank` row now lists `should_run_live_generation`) and Sections 4.3 & 8.5 (`genmai-90M` 6-bit `Q6_G64` layers + 8-bit `Q8_G64` `wte`, `76,054,528` B / `72.53 MiB`; `genmai-310M` 8-bit `Q8_G64` layers + FP16 embeddings, `336,232,448` B / `320.66 MiB`; and `should_run_live_generation` calm 1-beam gating) with Section 8.8, `models/models.json`, `licenses/MODELS.md`, and `core/rank/rank.odin`.
5. **Long-text 2,000-character budget comparison (`cmd/konbu-eval/long.odin`, `cmd/konbu-eval/l9_eval_test.odin`, `design-docs/measurements.md`)**:
   - Updated `cmd/konbu-eval/long.odin` to always measure and report the 2,000-character stress cases (`2000_punct`, `2000_unpunct`) under both `budget_120ms` (`120 ms` product budget) and `unlimited` (`0 ms`, no deadline limit) in JSON (`stress_2000_comparison`) and stdout, validating every entry against `stress_all_ok`.
   - Added `test_u3_long_2000_comparison_reporting` in `cmd/konbu-eval/l9_eval_test.odin` and recorded the side-by-side G2 / G4 / U3 comparison table in `design-docs/measurements.md`.
6. **U1 low 1 & 2 (`app/konbu-ui/texts.odin`, `app/konbu-ui/scene.odin`, `app/konbu-ui/ui_test.odin`, `panel/panel_test.odin`, `imk/fix_host_darwin_test.odin`)**:
   - Extended `localize_clean_error(err, allocator)` and `localize_download_error(err, allocator)` (with `localize_staging_error`) in `app/konbu-ui/texts.odin` to localize every remaining dynamically formatted `model/fetch` error family (`clean.odin`, `fetch.odin`, `staging.odin`, `convert_gpt2.odin`) into Japanese while preserving paths, filenames, model names, and system error codes.
   - Added `test_u3_localize_all_model_fetch_errors_and_glyphs` in `app/konbu-ui/ui_test.odin` verifying all 24 clean error cases and 31 download/staging/conversion error cases preserve paths/codes and render with zero `.notdef` glyphs.
   - Expanded CoreText glyph-presence tests to sample every UI text constant and helper output: all `TEXT_*` constants and enum/helper outputs in `app/konbu-ui/texts.odin` (`ui_test.odin`), all remaining `imk`/`correct` texts in `panel/panel_test.odin`, and a direct identifier-referenced test `test_u3_all_imk_and_correct_ui_texts_glyphs_present` in `imk/fix_host_darwin_test.odin` covering every constant and formatter in `imk/texts.odin` and `correct/texts.odin`.
7. **V1 & U2 reviews**:
   - Checked `design-docs/reviews/V1-bounded-verdicts.md` (0 high, 0 medium, 0 low findings; prior L1–L3 already closed in V1 Attempt 2) and `design-docs/reviews/U2-one-return.md` (0 high, 0 medium, 0 low findings).

## Verification Commands and Results

Raven revision: `d097364f9215b92769a6e1d103569eab4a623684`. Load average at completion: `3.07 / 1.91 / 1.99`.

| Command | Result | Hash & Log Path |
|---|---|---|
| `mise run verify:packages` | PASS | `7eeb1419c755fe67b5eb049e36f1d68ed458e665e94132b8104a76e01c1de43a`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/7eeb1419c755fe67b5eb049e36f1d68ed458e665e94132b8104a76e01c1de43a-1798633529639838000.log` |
| `mise run verify:safety` | PASS | `623c92c151fbce8576ca31804b7922ce4b5b00dca0e7af9a8ba7027afede41bb`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/623c92c151fbce8576ca31804b7922ce4b5b00dca0e7af9a8ba7027afede41bb-1798633533186677000.log` |
| `mise run model:fetch all` | PASS | `2ecf96093c6cd82bf41dc5732f881f8929425a46e537cc23b24e7e8bf6a6ca50`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/2ecf96093c6cd82bf41dc5732f881f8929425a46e537cc23b24e7e8bf6a6ca50-1798633017170761000.log` |
| `mise run verify:ui` (`settings`, `model/fetch` 18/18, `app/konbu-ui` 23/23, `test_ui.py`, `test_model_fetch_lifecycle.py`) | PASS | `3099057e5a89d90a6286ea9fa5eb2e23a2a906694aaad366255fd97cba969bfd`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/3099057e5a89d90a6286ea9fa5eb2e23a2a906694aaad366255fd97cba969bfd-1798633104639193000.log` |
| `mise run eval:long` (`budget_120ms`: `138.30`/`174.04 ms`, `unlimited`: `706.54`/`972.98 ms`, `long.tsv` `inc==live 40/40`, `0` invariant errors) | PASS | `311f357386eb67ee00d8d20ada9fc26ad4cf280a13451ba5cde6c37c0eff6db4`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/311f357386eb67ee00d8d20ada9fc26ad4cf280a13451ba5cde6c37c0eff6db4-1798633024852563000.log` |
| `mise run bundle` | PASS | `da78e00362215ad91bcf9d4077114ada69dff70351a25df2cab61899a06980f6`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/da78e00362215ad91bcf9d4077114ada69dff70351a25df2cab61899a06980f6-1798633464657465000.log` |
| `mise run bundle:check` (`konbu --self-test PASS: selectors=12/12 typing=50/50 scenarios=29/29 panel=3/3 path_ok_failures=0 real_model=OK`) | PASS | `c3dff5a674a9f09b56abab459d3c487ba8f916663d504852be7de2a5dcf0bd93`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/c3dff5a674a9f09b56abab459d3c487ba8f916663d504852be7de2a5dcf0bd93-1798633483505249000.log` |
| `mise run soak` (`keys=200016`, `undos=259`, `checks=17(findings=17)`, `focus=690`, `lost=0`, `path_ok_fail=0`, `101.32 -> 91.01 MB`, `delta=-10.31 MB`, `peak=+0.20 MB`, `load=1.11/1.40/1.82`) | PASS | `b0f05bf7fd9e0b09af8d37bac72c9dc57408f2be8381a03f0be4ab89fd7fb6ab`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/b0f05bf7fd9e0b09af8d37bac72c9dc57408f2be8381a03f0be4ab89fd7fb6ab-1798633487233266000.log` |
| `odin test cmd/konbu-model` (importer of `model/fetch`) | PASS | `4e1e01982c6697852e3b5fbb49703feb0c5cdfcff2d3d04b3bed990e3373e9aa`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/4e1e01982c6697852e3b5fbb49703feb0c5cdfcff2d3d04b3bed990e3373e9aa-1798633535581750000.log` |
| `odin test cmd/konbu-eval` (14/14 tests) | PASS | `b9f0ff1e91035038a494831b76873f8c91c074980a8edd17e93527161fb0305d`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/b9f0ff1e91035038a494831b76873f8c91c074980a8edd17e93527161fb0305d-1798633536312508000.log` |
| `odin test panel` (normal + ASan, 8/8 tests each) | PASS | `6148da9499e0c91147070f6d63c801a9c778ac5e3cae8a8a1a1f60f7b84907df`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/6148da9499e0c91147070f6d63c801a9c778ac5e3cae8a8a1a1f60f7b84907df-1798633537115235000.log` |
| `python3 -B tests/test_imk_client.py` (debug + ASan + release, 71/71 tests each + static guards) | PASS | `5e4c7a3473e1bdaf89ee21429d82a9faf34493c3d3cc088c9916075087682a29`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/5e4c7a3473e1bdaf89ee21429d82a9faf34493c3d3cc088c9916075087682a29-1798633539180757000.log` |
| `python3 -B scripts/run_tests.py --check-only` | PASS | `test group coverage OK: 28 test packages across 13 groups` |

## Formal Coverage Status

- Zero files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified.
- No theorem, invariant, witness, fault probe, test, threshold, or gate was removed or weakened; prior formal coverage evidence remains intact and reusable.

## Deferred to Stage 4 Integration / Unverified

- Complete offline suite `mise run test` (including `tests/coverage_negative.py` and full `verify:sanitizers`).
- Complete uncached formal coverage `mise run coverage:full` and the ten bounded Apalache fallback records on the final integrated tree.
- Full `mise run eval` (including live `mise run eval:second` run on `genmai-310M`; second-model stdout label logic was verified by unit test `test_u3_second_model_summary_labels`).
- Owner-only live macOS installation and interactive verification in `docs/manual-check.md`.

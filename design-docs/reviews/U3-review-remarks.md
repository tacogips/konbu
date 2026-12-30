# Independent Implementation Review: U3-review-remarks

Date: 2026-12-30  
Slice: `U3-review-remarks` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/U3-review-remarks.md))  
Reviewed against: [requirements.md](../requirements.md) (`R7`, `R8`, `R9`), [design.md](../design.md) (§3, §4.3, §8.5, §8.8), [measurements.md](../measurements.md), [S14-model-cleanup.md](S14-model-cleanup.md), [S13-evaluation-and-release-build.md](S13-evaluation-and-release-build.md), [G4-speed-and-memory.md](G4-speed-and-memory.md), [U1-japanese-texts.md](U1-japanese-texts.md), [U2-one-return.md](U2-one-return.md), [V1-bounded-verdicts.md](V1-bounded-verdicts.md), `/Volumes/NVME 4TB/builds/raven/konbu-6fbe87a0da6a8715/workflow/verify.log`, `/Volumes/NVME 4TB/builds/raven/konbu-6fbe87a0da6a8715/eval/{long,soak}.json`, and the shared workflow evidence store under `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **S14 low 1 and 2: cleanup re-checks every folder between `models_dir` and the target file right before each deletion and re-checks that a model is not open before deleting any of its files; tests replace a folder with a symlink and open a model between plan and execution**: **Met.**
   - [model/fetch/clean.odin:967-1025](../../model/fetch/clean.odin#L967-L1025) adds `verify_parent_directories` and invokes it before every deletion in `delete_one_item` ([L1055](../../model/fetch/clean.odin#L1055)) and before empty-directory pruning in `try_rmdir_if_empty_real_dir` ([L1018](../../model/fetch/clean.odin#L1018)), verifying `lstat_path` on `plan.models_dir` and every intermediate folder (`model_dir`, `source/`, nested `.staging-*/sub/`, etc.) with double-slash/escape guards.
   - [model/fetch/clean.odin:1002-1011](../../model/fetch/clean.odin#L1002-L1011) and [L1067-L1073](../../model/fetch/clean.odin#L1067-L1073) add `plan_removes_model_weights` and re-check `is_model_weights_open(model_dir, al)` before deleting any non-weights file belonging to a named unused model, retired model, or model whose weights are planned (while `item.is_weights` still holds `flock(LOCK_EX | LOCK_NB)` across `unlink` and general cleanup still permits cleaning verified sources of the running chosen model whose weights are not listed).
   - [model/fetch/clean_test.odin:427-441](../../model/fetch/clean_test.odin#L427-L441) and `test_clean_toctou_symlink_intermediate_folders_and_open_model` ([L735-L861](../../model/fetch/clean_test.odin#L735-L861)) cover replacing `source/`, nested `.staging-dead/sub/`, and `models_dir` itself with symlinks between `plan_clean` and `execute_clean` (verifying symlink refusals and untouched outside files) and opening `genmai-310M` between `plan_clean` and `execute_clean` (verifying `deleted_count == 0`, all 5 planned files survive, and all 5 failures are reported).

2. **S13 low 2: soak test compares with the text right after the focus change and checks the exact committed reading; a test shows it notices a lost second half**: **Met.**
   - [app/konbu/soak.odin:55-190](../../app/konbu/soak.odin#L55-L190) and [L589-L780](../../app/konbu/soak.odin#L589-L780) precompute exact expected committed readings (`compute_expected_soak_row`) for every `eval/typing.tsv` row (full sentence and mid-focus Part 1 / Part 2 split), verify Part 1 via `soak_check_mid_focus_part1`, snapshot `mid_snap` immediately after `controller_deactivate`, and verify post-`Enter` against `mid_snap` and exact `exp.part2_reading` via `soak_check_post_commit` (plus exact `exp.full_reading` for normal sentences and exact `last_enter_read` across `Control+Backspace` undo and re-commit). Draining any cancelled in-flight Rank GPU request before range checks also makes all `17/17` checks complete with findings.
   - `check_soak_lost_second_half_detection` ([app/konbu/soak.odin:196-376](../../app/konbu/soak.odin#L196-L376)), wired into `run_self_test` ([app/konbu/selftest.odin:2253-2257](../../app/konbu/selftest.odin#L2253-L2257), bumping `konbu --self-test` to `scenarios=29/29`), verifies both positive detection and four negative cases: silently lost second half (`after_text == mid_snap`, still `> before_snap`), truncated second-half reading, altered post-focus prefix, and end-to-end controller `throw_on_insert` dropping the second half after focus return.

3. **S13 low 1: `konbu-eval context --second-model` prints the gates and targets of the second model**: **Met.**
   - [cmd/konbu-eval/context.odin:1326-1425](../../cmd/konbu-eval/context.odin#L1326-L1425) (`format_context_summary_labels`) branches on `second_model` so `--second-model` prints `[gate >=85%: PASS/FAIL; target >=87%: met/missed]` and labels request latency, ranking-op latency, and memory as `(second model: reported)` without default-model `FAIL` labels, while preserving default-model output and all JSON keys.
   - Verified by `test_u3_second_model_summary_labels` in [cmd/konbu-eval/l9_eval_test.odin:841-903](../../cmd/konbu-eval/l9_eval_test.odin#L841-L903).

4. **G4 low 1: sections 3, 4.3, and 8.5 of `design-docs/design.md` agree with section 8.8 and `core/rank`**: **Met.**
   - Section 3 ([design-docs/design.md:85](../design.md#L85)) lists `should_run_live_generation` in the `core/rank` row.
   - Section 4.3 ([design-docs/design.md:145-156](../design.md#L145-L156)) and Section 8.5 ([design-docs/design.md:491-492](../design.md#L491-L492)) match Section 8.8 (`genmai-90M` 6-bit `Q6_G64` layers + 8-bit `Q8_G64` `wte`, `76,054,528` B / `72.53 MiB`; `genmai-310M` 8-bit `Q8_G64` layers + FP16 `wte`, `336,232,448` B / `320.66 MiB`; and `core/rank.should_run_live_generation` calm speculative 1-beam live gating).

5. **Long-text evaluation reports 2,000-character times under both the 120 ms product budget and unlimited, with both named, enabling G2/G4 comparison in `design-docs/measurements.md`**: **Met.**
   - [cmd/konbu-eval/long.odin:111-189](../../cmd/konbu-eval/long.odin#L111-L189) and [L312-L353](../../cmd/konbu-eval/long.odin#L312-L353) measure and report both `budget_120ms` (`120 ms product budget`) and `unlimited` (`no deadline limit`, `0 ms`) for `2000_punct` and `2000_unpunct` in `long.json` (`stress_2000_comparison`) and stdout, reusing the already-measured stress pair when `deadline_ms` is `0` or `120`, validating all 4 entries in `stress_all_ok`, and freeing all owned names cleanly.
   - Verified by `test_u3_long_2000_comparison_reporting` ([cmd/konbu-eval/l9_eval_test.odin:907-956](../../cmd/konbu-eval/l9_eval_test.odin#L907-L956)), valid `.raven/eval/long.json` output, `scripts/eval_all.py` compatibility, and the side-by-side G2 (`135.78 / 185.30 ms`) / G4 (`721.90 / 1,011.59 ms`) / U3 (`138.30 / 174.04 ms` at `120 ms`, `706.54 / 972.98 ms` unlimited) table in [design-docs/measurements.md:892-904](../measurements.md#L892-L904).

6. **U1 low 1 and 2 (`model/fetch` errors localized in `konbu-ui` with paths/codes preserved; glyph tests sample all texts) and zero open low findings in V1 and U2 reviews**: **Met.**
   - Audited every error string formatted across `model/fetch/{clean,fetch,staging,convert_gpt2}.odin` against `localize_clean_error`, `localize_staging_error`, and `localize_download_error` in [app/konbu-ui/texts.odin:210-446](../../app/konbu-ui/texts.odin#L210-L446): all error families localize into Japanese while preserving paths, filenames, model names, and OS/error codes, with proper `defer delete` cleanup in [app/konbu-ui/scene.odin:253-254,301-302](../../app/konbu-ui/scene.odin#L253-L254). Verified across 24 clean error cases and 31 download/staging/conversion error cases (including zero `.notdef` glyphs) in `test_u3_localize_all_model_fetch_errors_and_glyphs` ([app/konbu-ui/ui_test.odin:1849-1935](../../app/konbu-ui/ui_test.odin#L1849-L1935)).
   - Audited every `TEXT_*` constant across all three UI text files: `105/105` constants in `app/konbu-ui/texts.odin` are referenced in [app/konbu-ui/ui_test.odin:1780-1844](../../app/konbu-ui/ui_test.odin#L1780-L1844), `49/49` in `imk/texts.odin` and `12/12` in `correct/texts.odin` are directly referenced in `test_u3_all_imk_and_correct_ui_texts_glyphs_present` ([imk/fix_host_darwin_test.odin:2143-2282](../../imk/fix_host_darwin_test.odin#L2143-L2282)), plus all enum/formatter helpers and expanded samples in [panel/panel_test.odin:1049-1100](../../panel/panel_test.odin#L1049-L1100).
   - Confirmed [design-docs/reviews/V1-bounded-verdicts.md](V1-bounded-verdicts.md) (0 high, 0 medium, 0 low) and [design-docs/reviews/U2-one-return.md](U2-one-return.md) (0 high, 0 medium, 0 low) have zero remaining open low findings.

7. **No theorem, invariant, witness, fault probe, test, threshold, or gate removed or weakened, and coverage figures do not fall**: **Met.**
   - Confirmed zero files under `core/`, `proofs/`, `specs/`, `replay/`, `coverage/`, `scripts/`, or `mise.toml` were modified. Test counts increased across every touched suite (`model/fetch` `17 -> 18`, `app/konbu-ui` `22 -> 23`, `cmd/konbu-eval` `12 -> 14`, `imk` `70 -> 71`, `konbu --self-test` scenarios `28 -> 29`) with zero skipped assertions or weakened thresholds.

---

## Findings

None (0 high, 0 medium, 0 low).

---

## Author Logs & Evidence Audit

Audited all 12 `scripts/verification.py` records cited in [impl-plans/progress/U3-review-remarks.md](../../impl-plans/progress/U3-review-remarks.md) and the lane gate log `/Volumes/NVME 4TB/builds/raven/konbu-6fbe87a0da6a8715/workflow/verify.log` against the current synchronized workspace and `vendor/raven` HEAD `d097364f9215b92769a6e1d103569eab4a623684`:

- **Shared evidence store (`/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence`)**: all 12 records (`verify:packages` `7eeb1419...`, `verify:safety` `623c92c1...`, `model:fetch all` `2ecf9609...`, `verify:ui` `3099057e...`, `eval:long` `311f3573...`, `bundle` `da78e003...`, `bundle:check` `c3dff5a6...`, `soak` `b0f05bf7...`, `odin test cmd/konbu-model` `4e1e0198...`, `odin test cmd/konbu-eval` `b9f0ff1e...`, `odin test panel` `6148da94...`, `test_imk_client.py` `5e4c7a34...`) verified `result = passed`, `exit = 0`, matching Raven commit, matching log SHA-256, and `0` stale inputs across all declared files.
- **Lane `verify.log`** (ran after the final edits): all 8 slice checks exited `0`:
  - `mise run model:fetch all` (`genmai-90M` `76,054,528` B, `genmai-310M` `336,232,448` B)
  - `mise run verify:packages` (`125` production files)
  - `mise run verify:safety` (`176` files, `0` findings, 6 Python + 7 Odin safety tests)
  - `mise run verify:ui` (`settings` 7/7, `model/fetch` 18/18, `app/konbu-ui` 23/23, `test_ui.py`, `test_model_fetch_lifecycle.py`)
  - `mise run eval:long` (`budget_120ms`: `139.19 / 170.40 ms`, `unlimited`: `703.64 / 967.56 ms`, `long.tsv` `inc==live 40/40`, `0` invariant errors; valid `long.json`)
  - `mise run bundle` (`Konbu.app` release `-o:speed` signed)
  - `mise run soak` (`keys=200016`, `undos=259`, `checks=17(findings=17)`, `focus=690`, `recycles=10`, `lost=0`, `path_ok_fail=0`, `109.69 -> 91.08 MB`, `delta=-18.61 MB`, `peak=+0.00 MB`, `rss=82.89 MB`; valid `soak.json`)
  - `mise run bundle:check` (`selectors=12/12`, `typing=50/50`, `scenarios=29/29`, `panel=3/3`, `path_ok_failures=0`, `real_model=OK`, `konbu-ui --smoke` PASS)
- **Workspace hygiene**: `0` `.main-version` files, `0` missing or stale required checks, and no full test suite was run during review.

---

## Formal Coverage Assessment

- **Scope impact**: `U3-review-remarks` modifies only `model/fetch/{clean,clean_test}.odin`, `cmd/konbu-eval/{context,long,l9_eval_test}.odin`, `app/konbu/{soak,selftest}.odin`, `app/konbu-ui/{texts,scene,ui_test}.odin`, `panel/panel_test.odin`, `imk/fix_host_darwin_test.odin`, `design-docs/{design,measurements}.md`, and `impl-plans/progress/U3-review-remarks.md`. Zero files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified, and no new core procedures or exemptions were introduced.
- **Lean**: Unchanged across all 7 Lean-verified core packages (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`, `core/verify`; `82/82` procedures mapped, `0` exemptions, `111/111` theorems, `82/82` `no_fault` obligations, `238/238` mutants killed in cold S13 evidence `4faa3e442f2e3e8fd580d604dff4840eb68ee4eb93b62bafa36ff6b5132b6ae2` at the same Raven commit `d097364f9215b92769a6e1d103569eab4a623684`).
- **Quint & Native Replay**: Unchanged across all 3 Quint-verified core packages (`core/compose`, `core/fix`, `core/request`; `44/44` procedures mapped, `0` exemptions, including U2's `choose_enter_commits` invariant, 19/19 `compose` witnesses, 300×50 replay covering `20/20` actions and `144/144` branches, and V1's bounded-verdict enforcement in `scripts/coverage.py` and `scripts/bounded_fallback.py`).
- **Assessment**: Formal coverage is intact and unweakened (`126/126` core procedures mapped, `0` exemptions).

### Deferred Integration Checks

Per `AGENTS.md`, `.raven/workflow/current.json`, and `.raven/workflow/verify.log`, the following remain deferred to Stage 4 integration / owner confirmation:
- Complete offline test suite `mise run test` (including `tests/coverage_negative.py` and full `mise run verify:sanitizers`).
- Complete uncached formal coverage `mise run coverage:full` and the ten bounded Apalache fallback records on the final integrated tree.
- Complete evaluation suite `mise run eval` (including live `mise run eval:second` on `genmai-310M` to confirm the second-model stdout labels end-to-end).
- Owner-only live macOS installation and interactive verification in [docs/manual-check.md](../../docs/manual-check.md).

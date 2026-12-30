# Independent Implementation Review: G3-genmai-default

Date: 2026-12-30  
Slice: `G3-genmai-default` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/G3-genmai-default.md))  
Reviewed against: [requirements.md](../requirements.md) (R1–R8, R10), [design.md](../design.md), [model-baseline.md](../model-baseline.md), [measurements.md](../measurements.md), `.raven/workflow/verify.log` (`2026-12-30 10:43:12`), tracked `scripts/verification.py` evidence under `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/`, `.raven/eval/{context,check,keys,keys-310M}.json`, and `.raven/coverage/report.json` (`2026-12-30 08:30:39`).

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Resolution of Previous Review Findings

All four findings from the prior review pass were verified in source, tests, and fresh post-edit evidence logs:

1. **Medium 1 (`app/konbu/bench.odin` positional `check_feas`/`live` & `-o:speed` reporting) — Resolved.**
   - [app/konbu/bench.odin](../../app/konbu/bench.odin#L501-L568) now passes `check_feas = false, live = true` by name for warmup (`L510-L511`) and incremental typed-key prefixes (`L562-L563`), passes `check_feas = false, live = false` for pause requests (`L535-L536`), and calls `engine.reset(eng)` before warmup (`L501`), before each pause call (`L525`), and before each reading's prefix loop (`L545`).
   - Rebuilt `-o:speed` `bin/Konbu.app` (`91cc551b02ef`, `10:37:34`) and re-measured both `genmai-90M` (`19ecbe0a47ab`, `10:38:26`: live `12.27 / 31.65 ms`, pause `21.27 / 123.68 ms`, peak `ri_phys_footprint` `72.30 MB`) and `genmai-310M` (`eae68ea288c4`, `10:38:35`: live `36.75 / 97.59 ms`, pause `64.09 / 311.26 ms`, peak `ri_phys_footprint` `130.24 MB`).
   - [design-docs/model-baseline.md](../model-baseline.md#L115-L127), [design-docs/measurements.md](../measurements.md#L649-L664), and [impl-plans/progress/G3-genmai-default.md](../../impl-plans/progress/G3-genmai-default.md) accurately document `-o:speed`, load averages, real `live=true` timings, and missed targets. (Note: the subsequent gate run in `.raven/workflow/verify.log` at higher host load `29.65/27.65/26.53` recorded `genmai-90M` live `13.21 / 33.27 ms` [met/met], pause `20.31 / 215.29 ms` [met/missed on the 16-sample tail], peak `72.40 MB`.)
2. **Medium 2 (`worker` dropping `model.Request.allow_self_lm_skip`) — Resolved.**
   - Added `allow_self_lm_skip: bool` to `worker.Job` ([worker/job.odin](../../worker/job.odin#L59)), copied `req.allow_self_lm_skip` in `worker.make_job` ([worker/job.odin](../../worker/job.odin#L153)), and forwarded `allow_self_lm_skip = run_job.allow_self_lm_skip` in `worker.handle_score` ([worker/worker.odin](../../worker/worker.odin#L762)), matching Pass-1-only opt-in in [engine/model_rank.odin](../../engine/model_rank.odin#L387) and [imk/model_host.odin](../../imk/model_host.odin#L469,L728).
   - Verified by `test_g3_worker_forwards_allow_self_lm_skip` ([worker/worker_test.odin](../../worker/worker_test.odin#L2731-L2787)) in tracked run `f49b7df0643d` (`10:36:04`, 15/15 PASS under normal, ASan `detect_stack_use_after_return=1`, and TSan) and `tests/test_imk_client.py` (`b1f4a76e5f5a`, `10:36:39`, 67/67 debug + ASan + release + static guards PASS).
3. **Low 3 (`app/konbu/selftest.odin` non-vacuous model revision check & Round-2 pump loop) — Resolved.**
   - [app/konbu/selftest.odin](../../app/konbu/selftest.odin#L1933-L2015) records `base_reqs` / `base_applied`, keeps pumping while `st.model_results_received <= prev_res || entry.sess.comp.held` within the bounded deadline, and fails if `st.model_requests_published <= base_reqs || st.model_results_applied <= base_applied`.
   - Verified in `bundle:check` (`8ef2db24bf11` and `.raven/workflow/verify.log`): `real_model=OK pause_changes=3/10` with `0` flickers, `0` bounces, `0` settled changes.
4. **Low 4 (`scripts/parity.py` `default_manifest_model_name`) — Resolved.**
   - [scripts/parity.py](../../scripts/parity.py#L747-L750,L777) prefers `"genmai-90M"` when present in `all_manifest_names` (falling back to `all_manifest_names[0]`). Independently verified via `python3 -B tests/test_parity.py` (`10/10 OK`, `0.042s`).

---

## Findings

None.

---

## Acceptance Check

1. **Settings offer `genmai-90M` (default), `genmai-310M`, and `none`; retired names (`zenz-v3.5-xsmall`, `nagamochi-v1-stage2`) load as `genmai-90M` with a window note, are not overwritten until save, keep other/unknown fields; missing model converts with dictionary and names missing model; statements naming another default corrected**: **Met.**
   - [settings/settings.odin](../../settings/settings.odin) defaults to `.Genmai_90M`, maps legacy model names to `.Genmai_90M` with `Legacy_Model != .None` without writing on load, and preserves unrelated and unknown top-level JSON fields losslessly on save (`settings` 6/6 PASS in `verify:ui`).
   - [app/konbu-ui/pages.odin](../../app/konbu-ui/pages.odin#L266-L315) renders the non-destructive legacy-model banner and `genmai-90M` / `genmai-310M` / `none` controls (`app/konbu-ui` 19/19 PASS in `verify:ui`).
   - [imk/session_host.odin](../../imk/session_host.odin#L319-L355) and [app/konbu/selftest.odin](../../app/konbu/selftest.odin#L1795-L1819) verify dictionary conversion while missing and menu label `Model: genmai-90M not installed (dictionary only)`.
   - Checked `design-docs/design.md`, `docs/`, `README.md`, `mise.toml`, `settings/`, `app/`, and `cmd/konbu-cli/main.odin`: all default-model statements name `genmai-90M`.
2. **Model change via reload without reinstall or blocking keys, returning old model memory, tested in one process including earlier failure**: **Met.**
   - Verified in `tests/test_imk_client.py` (`b1f4a76e5f5a`, 67/67 debug/ASan/release) and in-process real-weights reload in [app/konbu/selftest.odin](../../app/konbu/selftest.odin#L1770-L2066) (missing-model failure -> non-blocking reload to `genmai-90M` -> `genmai-310M` -> `none` verifying `phys_footprint_bytes` decreases).
3. **Typing never waits for model (`eval:keys` unchanged with blocked adapter); whole-request times for typed keys and pause + peak footprint of `Konbu.app` measured with both models and recorded next to `model-baseline.md`, missed targets reported**: **Met.**
   - `eval:keys` blocked-adapter check passes unchanged in `.raven/workflow/verify.log` (`p50=0.0085 ms <= 0.5082 ms`, `p99=0.1262 ms`, `300/300` finished while blocked, `text_match=true`, `path_ok_fail=0`).
   - Whole-request `live=true` / `live=false` timings and peak/steady `ri_phys_footprint` for both `genmai-90M` and `genmai-310M` are measured in `-o:speed` `bin/Konbu.app` (`19ecbe0a47ab`, `eae68ea288c4`) and recorded under `Results after the baseline` in [design-docs/model-baseline.md](../model-baseline.md#L115-L127) with missed targets honestly flagged.
4. **In self-test, whole sentences typed with real model settle without switching back and forth and pause-change rate is reported**: **Met.**
   - [app/konbu/selftest.odin](../../app/konbu/selftest.odin#L1905-L2080) types 10 full sentences with real `genmai-90M` through `KonbuInputController`, asserts non-vacuous model revision application while awaiting Round 2 (`entry.sess.comp.held`), checks `0` flickers / `0` bounces / `0` settled changes, and reports `pause_changes=3/10` in `bundle:check`.
5. **Check of selected text uses the same model and passes `eval:check` with gates unchanged**: **Met.**
   - [app/konbu-ui/check.odin](../../app/konbu-ui/check.odin#L298-L335), [cmd/konbu-cli/main.odin](../../cmd/konbu-cli/main.odin#L205), and `cmd/konbu-eval` use `genmai-90M` (`gpt2_metal.adapter()`).
   - `mise run eval:check` passes in `.raven/workflow/verify.log` with gates unchanged: `correct.tsv` `0/4268` (`0.000/1k`, `0` auto), `planted.tsv` `118/134` (`88.06%`, test `85.71%`, auto `96/134`), `doc_2000` `2479.26 ms`, scenarios `no_model`/`over_token_limit`/`emoji_non_bmp` OK.
6. **Model page shows licence, base model, size, and source of both models before download**: **Met.**
   - [app/konbu-ui/pages.odin](../../app/konbu-ui/pages.odin#L425-L458) renders Size, Base model, Licence, Source, and Repository above the Download button for both `genmai-90M` and `genmai-310M`, verified in `verify:ui` (`models=2`).
7. **`cmd/konbu-acc` is not part of the product**: **Met.**
   - Confirmed `cmd/` contains only `konbu-cli`, `konbu-dict`, `konbu-eval`, `konbu-model`.
8. **Readable input mode names in `InfoPlist.strings` for all three modes (romaji, kana, Roman) in English and Japanese; `bundle:check` verifies names and keeps `--server-check`**: **Met (AC #8 & #10).**
   - [app/bundle/Info.plist](../../app/bundle/Info.plist), [app/bundle/en.lproj/InfoPlist.strings](../../app/bundle/en.lproj/InfoPlist.strings) (`Konbu`, `Konbu Kana`, `Konbu Roman`), [app/bundle/ja.lproj/InfoPlist.strings](../../app/bundle/ja.lproj/InfoPlist.strings) (`Konbu（ローマ字）`, `Konbu（かな）`, `Konbu（英数）`), bundled copies in `bin/Konbu.app/Contents/Resources/{en,ja}.lproj/InfoPlist.strings`, and [scripts/bundle.py](../../scripts/bundle.py#L317-L348) (`plutil -lint`, distinct non-identifier names, Japanese characters, `--self-test`, `--server-check`, `konbu-ui --smoke`) all pass in `.raven/workflow/verify.log`.
9. **No theorem, invariant, witness, fault probe, test, threshold, or gate removed or weakened, and coverage figures do not fall**: **Met.**
   - Verified zero files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified during `G3-genmai-default` (all mtimes precede G3 start at `09:45`). All Lean proofs, Quint specs, coverage thresholds, and evaluation gates remain intact.

---

## Author Evidence & Focused Review Checks

- Verified `.raven/workflow/verify.log` (`2026-12-30 10:43:12`, newer than every modified file) exited `0` on all 10 slice checks: `verify:packages`, `dict:build`, `model:fetch all`, `eval:context`, `eval:check`, `eval:keys`, `verify:ui`, `bundle`, `bundle:check`, `verify:safety` (`201` files, `0` findings).
- Verified all 11 tracked `scripts/verification.py` manifests under `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/` exist with `exit: 0`, `result: "passed"`, matching hashes, and post-edit timestamps for all code modified in attempt 2 (`f49b7df0643d`, `b1f4a76e5f5a`, `55a02463c499`, `91cc551b02ef`, `8ef2db24bf11`, `19ecbe0a47ab`, `eae68ea288c4`).
- Independently executed focused unit check not covered by the 10 gate tasks:
  - `python3 -B tests/test_parity.py`: **PASS (10/10 OK, 0.042s)**.

---

## Formal Coverage Assessment

- **Scope impact**: `G3-genmai-default` modified no files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/`. The new helper `engine.scores_have_exact_argmax` ([engine/model_rank.odin](../../engine/model_rank.odin#L121-L125)) delegates directly to Lean-proved `core/rank.any_exact_argmax`, and [imk/model_host.odin](../../imk/model_host.odin#L555,L626) delegates directly to Lean-proved `core/rank.effective_dict_weight` and `core/rank.any_exact_argmax`.
- **Lean (unchanged since `.raven/coverage/report.json`, `2026-12-30 08:30:39`)**: 7 packages (`core/text`, `core/dict`, `core/rank`, `core/segs`, `core/lattice`, `core/kana`, `core/verify`), `81/81` core procedures mapped (`0` exemptions), `110/110` non-vacuous functional theorems passed, `81/81` `no_fault` obligations proved, `235/235` (`100.00%`) mutants killed, `0` audit problems across `7,317` declarations / `14` modules.
- **Quint (unchanged since G2 Retry-3 verification logs)**: 3 packages (`core/request`, `core/compose`, `core/fix`), `44/44` core procedures mapped (`0` exemptions), `40/40` (`100.00%`) actions reached, `324/324` (`100.00%`) branches reached (`df16eea9d1d95a34b8ce0a3ac7b6afb1bb7f73b85c5132afbae6ce901e4c5c9c`), all witnesses reachable (`f63641c590379b8061c812d9892cba69ac857147b8e92d9ddee6e9a8a404d693`), and `366/367` (`99.73%`) overall mutants killed (`ab70692823d2fe87038a6818fd4fd710ad2ad8530b68e6ca3f04054e3d1cd00a`, no regression from baseline).

### Deferred Integration Checks

Per `AGENTS.md`, `.raven/workflow/current.json`, and `.raven/workflow/verify.log`, the following remain deferred to Stage 4 integration:
- `mise run coverage:full` (cold-cache formal coverage over all 10 `core/` packages)
- `mise run test` (full product and coverage-tool test suites across all unchanged packages)
- `mise run verify:gekko`, `mise run model:conformance all`, `mise run model:parity all`, `mise run model:bench all`, and release `eval` / `soak`
- Owner-only live macOS installation checks documented as UNVERIFIED in [docs/manual-check.md](../../docs/manual-check.md)

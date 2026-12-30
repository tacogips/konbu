# Independent Implementation Review: S10b-correct-core

Date: 2026-12-28  
Slice: `S10b-correct-core` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S10b-correct-core.md))  
Reviewed against: [requirements.md](../requirements.md) (R5, R9, R10), [design.md](../design.md) (Sections 3, 5.4, 6, 10.1–10.2, 14, 15, 16), [measurements.md](../measurements.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`, `.raven/eval/check.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **From a text with several planted errors, `konbu-cli check` lists each place with original, proposal, gain and alternatives, using the real dictionary and model**: Met.
   - Built `cmd/konbu-cli` in an isolated `./bin/raven builds run` directory with release flags and ran it against `.raven/konbu.dict` and `.raven/models/zenz-v3.5-xsmall`:
     - Multi-error sentence (`"夏の日差しが厚い中、白い防止をかぶって講演の芝生を歩いた。"`): listed all 3 planted errors with byte/UTF-16 spans, recovered reading, gain in nats and fixed-point units, dictionary cost delta, auto-eligibility, and all scored alternatives:
       - `byte=[18,24) u16=[6,8) 厚い -> 暑い reading=あつい gain=4.74 nats (23680) dict_delta=-730 auto=no alts=[暑い(+4.74), 熱い(+2.15), あつい(+0.17), アツい(-2.12)]`
       - `byte=[36,42) u16=[12,14) 防止 -> 帽子 reading=ぼうし gain=5.75 nats (28760) dict_delta=+248 auto=no alts=[帽子(+5.75), ぼうし(-0.65), 紡糸(-2.88), 某氏(-4.25)]`
       - `byte=[57,63) u16=[19,21) 講演 -> 公園 reading=こうえん gain=6.71 nats (33530) dict_delta=-544 auto=yes alts=[公園(+6.71), 公演(-0.92), 後援(-2.89), 好演(-4.17)]`
     - Stdin with emoji & non-BMP CJK (`"😀🎉貴重な機械を逃した𠀋。"`): `byte=[17,23) u16=[7,9) 機械 -> 機会 reading=きかい gain=3.75 nats (18740)`.
     - Correct sentence (`"今朝は早く起きて、公園を三十分ほど散歩してから朝食をとった。"`): `No findings (15 skipped characters)`.
2. **`mise run eval:check` passes design 16 gates; thresholds tuned on the tune half only and tried values recorded**: Met.
   - Verified in `.raven/workflow/verify.log` and `.raven/eval/check.json`:
     - `eval/correct.tsv` false alarms: all `3/4,268 = 0.703/1k` (gate `<= 2/1k` PASS, target `<= 1/1k` met), `tune = 0/2,120 (0.000/1k)`, `test = 3/2,148 (1.397/1k)` (gate `<= 2/1k` PASS; `test`-half target `<= 1/1k` honestly reported as `missed`).
     - Automatic corrections of correct text: `0` across `all`, `tune`, and `test` (gate `== 0` PASS).
     - `eval/planted.tsv` suggested: all `93/134 = 69.40%` (`54` auto, `95` in alternatives), `tune = 46/64 (71.88%)`, `test = 47/70 (67.14%)` (gate `>= 40%` PASS, target `>= 60%` met; multi-error rows: `18/18` any hit, `7/18` all hit).
     - `row_errors == 0` for both sets (`120/120` correct rows, `100/100` planted rows, `0` failed batches) and enforced in `all_gates_pass` (`cmd/konbu-eval/check.odin:749`).
     - Confirmed `cmd/konbu-eval/check.odin:631-675` (`--tune-sweep`) passes `only_tune = true` to both `evaluate_correct_set` and `evaluate_planted_set`, never reading `test` rows. All 16 sweep points and final results for both halves are recorded in `design-docs/measurements.md`.
     - Design 16 gates in `cmd/konbu-eval/check.odin:739-755` were not weakened and enforce both `test` and `all` halves.
3. **Sentences of `eval/correct.tsv` and `eval/planted.tsv` are written for konbu or have a permissive licence with source named**: Met.
   - Inspected all 120 rows of `eval/correct.tsv` (`4,268` chars: `tune = 59 rows / 2,120 chars`, `test = 61 rows / 2,148 chars`) and all 100 rows of `eval/planted.tsv` (`134` planted homophone errors across ~40 realistic homophone sets, `18` multi-error rows `e083`–`e100`, `tune = 49 rows / 64 errors`, `test = 51 rows / 70 errors`).
   - All sentences are natural Japanese prose written for konbu; both file headers and `eval/README.md` record the source ("Written for konbu") and licence ("konbu project (same as repository)"). File timestamps (`07:16`–`07:17`) predate `correct/` and `cmd/konbu-eval/check.odin`.
   - Independently ran `python -B tests/test_eval_check.py`: passed (`eval/correct.tsv ok`, `eval/planted.tsv ok`).
4. **Batches built one sentence at a time and drivable one at a time; tests cover failed batch, over token limit, >32 batches, emoji/non-BMP, and 2,000-char text with recorded check time**: Met.
   - `checker_init`, `next_batch`, `batch_request`, `apply_batch_result`, `cut`, and `findings` lazily analyse one sentence at a time and expose one batch at a time (`!chk.has_active_part` after `checker_init`, `chk.next_part_idx == 1` while part 0 is in flight).
   - Independently ran `correct` (8/8 tests) and `cmd/konbu-cli` (2/2 tests) under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`: all passed with zero leaks or bad memory. Covered scenarios include lazy stepping, multiple findings/alternatives, no-model and empty-dict guards, failed & NaN batches (`model.quantize` whole-batch rejection), sentences over token limit (`parts_skipped_tokens`, accounting for prompt marker/EOS and non-BMP byte-fallback expansion), >32 batches capped at 32 (`alts_dropped_cap`), emoji/non-BMP UTF-16 offsets via `core/text.utf16_of_byte`, exact 2,000-char selection with top-32 cap & 2,001-char rejection (`.Text_Too_Long`), `cut` partial results, `auto_dict_limit`, and `name_margin`.
   - Real-model `eval:check` measures a 2,000-character document (`58/58` parts, `62/62` batches, `406.42 ms` in `.raven/eval/check.json` at load `21.20/27.21/34.89`; `394.34 ms` / `350.63 ms` recorded in `design-docs/measurements.md`; target `<= 5,000 ms` met) plus no-model, over-token-limit, and emoji/non-BMP scenarios (`scenarios_ok: true`).
5. **Without a model, check says no check is possible and offers nothing**: Met.
   - Verified in `correct/correct.odin` (`checker_init` and `run_sync` return `.No_Model`, set `stats.no_model = true`, build 0 batches, return 0 findings, and `status_message` returns `"No model available; check is not possible."`), in `test_no_model_and_empty_dict`, in `eval:check` (`no_model_ok: true`), and via `konbu-cli check --no-model` and a nonexistent `--model-dir`.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **No `core/` package, `coverage/map.json`, or `coverage/thresholds.json` was modified or weakened in `S10b-correct-core`.** (`core/fix` belongs to `S10a-fix-core`.) Independently verified Lean extraction freshness via `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced` for all three `core/` packages imported by `correct/` (`core/dict`, `core/rank`, `core/text` — all `ok`) and verified `proofs/RankProofs.lean`, `proofs/DictProofs.lean`, and `proofs/TextProofs.lean` contain substantive, non-vacuous specifications and `no_fault` proofs with witnesses.
- **Overall metrics (all passing; `coverage/thresholds.json` unchanged from design 15.2)**:
  - `core_entries_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`59/59`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`71/71`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.41%` (`169/170` counted, `0` equivalent, threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (`59/59`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`21/21`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.68%` (`150/152`, threshold `>= 95.0%`)
  - `core_lines`: `2,072/33,561` (`6.17%`). `correct.analyse_sentence` (499 lines) and `cmd/konbu-eval.run_check_eval` (423 lines) appear in `largest_non_core`. `correct/` is an explicit shell package per design 3 and delegates sentence splitting (`core/text.sentence_end`), UTF-16 offset conversion (`core/text.utf16_of_byte`), dictionary lookup/edge costs (`core/dict.find_value`, `token_span`, `unpack_token`, `edge_cost`), and fixed-point score mixing/gain (`core/rank.mix`, `gain`) to verified `core/` procedures while establishing all `no_fault` preconditions at the shell boundary (including `len(v.key_tokens) <= dict.MAX_ENTRIES + 1` and `len(v.value_offsets) <= dict.MAX_ENTRIES + 1` in `dict_view_usable`). Surface Viterbi in `correct/recovery.odin` handles up to 2,000-rune sentences (exceeding `core/lattice.MAX_READING = 64`), so keeping it in `correct/` is justified.
- **Lean totals across 6 packages**: `38/38` procs mapped, `0` exemptions, `50/50` functional theorems, `38/38` `no_fault` obligations, `106/107` mutants killed (`99.07%`), all extractions fresh:
  - `core/dict` (used by `correct`): `8/8` procs, `13/13` theorems, `8/8` `no_fault`, `21/22` mutants killed.
  - `core/rank` (used by `correct`): `4/4` procs, `5/5` theorems, `4/4` `no_fault`, `8/8` mutants killed.
  - `core/text` (used by `correct`): `7/7` procs, `9/9` theorems, `7/7` `no_fault`, `21/21` mutants killed.
  - `core/kana`: `5/5` procs, `7/7` theorems, `5/5` `no_fault`, `15/15` mutants killed.
  - `core/lattice`: `9/9` procs, `11/11` theorems, `9/9` `no_fault`, `26/26` mutants killed.
  - `core/segs`: `5/5` procs, `5/5` theorems, `5/5` `no_fault`, `15/15` mutants killed.
- **Quint totals across 2 packages**: `21/21` procs mapped, `0` exemptions, `21/21` actions reached, `150/152` branches (`98.68%`), `21/21` fault probes, `10/10` witnesses, `63/63` mutants killed (`100%`), all extractions fresh:
  - `core/compose`: `14/14` procs, `depth = 4`, `apalache_ok = true`, `14/14` actions, `100/102` branches, `7/7` witnesses, `14/14` fault probes, `42/42` mutants killed.
  - `core/request`: `7/7` procs, `depth = 7`, `apalache_ok = true`, `7/7` actions, `50/50` branches, `3/3` witnesses, `7/7` fault probes, `21/21` mutants killed.

---

## Safety, Package Boundaries & Correctness Audit

- `mise run verify:safety`: PASS (`131 files, 0 findings`, 6/6 checker tests, 7/7 safety example tests, strict `odin check` on all packages including `correct`, `cmd/konbu-cli`, `cmd/konbu-eval`).
- `mise run verify:packages`: PASS (`96` production files checked; `correct` is portable under `darwin_imports.py` alongside `settings`, `model/fetch`, and `app/konbu-ui`, requires `core/dict`, `core/rank`, `core/text`, `dictfile`, `model`, and forbids `core/request`, `core/compose`, `core/kana`, `imk`, `worker`, `panel`, `model/bpe`, `model/zenz*`, `model/rwkv*`, `vendor/raven/cli`, `quint-odin`, `vendor/gekko`).
- `mise run test`: PASS (all offline suites including `correct` 8/8, `cmd/konbu-cli` 2/2, `tests/test_eval_check.py`, `worker` plain/ASan/TSan, `tests/coverage_negative.py` 21/21).
- Correctness & memory safety:
  - No threads, globals, or foreign callbacks in `correct/`.
  - All OOM / error paths in `split_sentences`, `analyse_sentence`, `harvest_active_part_findings`, `next_batch`, and `findings` unwind without leaks or double frees.
  - All `core/*` `no_fault` preconditions (`text.MAX_TEXT_BYTES`, `dict.MAX_POS_COUNT`/`MAX_SLOTS`/`MAX_POOL_BYTES`/`MAX_ENTRIES`, `rank.MAX_WEIGHT`/`MAX_MARGIN`/`MAX_GAIN_SCORE`) are validated before calls; Viterbi and local dictionary cost arithmetic stays well within `i32` without overflow.
  - `apply_batch_result` ignores late/spurious calls when `!c.in_flight` and rejects an entire batch on any `model.quantize` failure; `run_sync` enforces both per-batch and 15 s total deadlines correctly (`time.tick_diff(start, end) = end - start`).
  - All 3 low findings from the previous review pass (`sentence_exceeds_token_limit` marker + non-BMP overhead, `row_errors == 0` gating in `cmd/konbu-eval/check.odin`, and `dict.MAX_ENTRIES + 1` bounds in `dict_view_usable`) have been resolved and verified.
- Timestamps & merge hygiene: `.raven/coverage/report.json` (`09:35`), `.raven/eval/check.json` (`09:36`), and `.raven/workflow/verify.log` (`09:36`) all postdate every modified source file (`<= 08:22`), and no `.main-version` files remain.

---

## Findings

None.

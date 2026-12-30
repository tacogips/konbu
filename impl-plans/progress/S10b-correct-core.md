# Slice Progress: S10b-correct-core

Date: 2026-12-28
Slice: `S10b-correct-core` — Finding misconversions in a text, without the input method.

## What Was Built

1. **`correct/` package** (`correct/recovery.odin`, `correct/correct.odin`, `correct/correct_test.odin`):
   - **Reading recovery (design 10.1)**: splits selections up to 2,000 characters (`MAX_SELECTION_RUNES`) using `core/text.sentence_end`, computes UTF-16 ranges via `core/text.utf16_of_byte`, trims 40-character left/right context per sentence, and runs a surface Viterbi over `dict.find_value`, `dict.unpack_token`, `dict.edge_cost`, `dictfile.key_of_token`, and `dictfile.decode_key`. Contiguous runs without dictionary entries (including emoji and non-BMP characters) and non-convertible symbols/punctuation are marked protected and counted in `skipped_chars`.
   - **Alternatives and single-sentence batching (design 10.2)**: for each unprotected segment, looks up same-reading alternatives via `dict.find_key` / `dict.token_span` within `alt_cost_limit` (`3,000`) of the original with neighbours fixed, keeping the best 4 per segment. Builds batches lazily one sentence at a time (`checker_init`, `next_batch`, `batch_request`, `apply_batch_result`, `cut`, `findings`, `run_sync`), with candidate 0 as the original sentence and up to 15 replacements per batch, capped at 32 batches per sentence (`alts_dropped_cap` counts excess alternatives). Sentences exceeding the model token limit are skipped and counted (`parts_skipped_tokens`).
   - **Scoring and findings**: validates every batch with `model.quantize` and computes gain via `core/rank.mix` and `core/rank.gain` (validating weights against `core/rank` `no_fault` bounds). Keeps at most 32 findings (highest gain first, sorted in ascending text order) with `original`, `reading`, `proposal`, `gain`, `dict_cost_delta`, `eligible`, and all scored `alternatives`. Without a model, returns `.No_Model`, produces 0 batches/findings, and reports `"No model available; check is not possible."`.
   - **Unit tests (`correct/correct_test.odin`)**: 8 offline tests under `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` covering lazy sentence-by-sentence stepping, multiple findings and alternatives, no-model and empty-dict guards, failed and NaN batches, sentences over the token limit, >32 batches capped at 32, emoji/non-BMP UTF-16 offsets, 2,000-character selections + top-32 cap + 2,001-char rejection, `cut` partial results, auto-eligibility cost limit, and proper-noun margin.
2. **`cmd/konbu-cli check`** (`cmd/konbu-cli/main.odin`, `cmd/konbu-cli/cli_test.odin`):
   - Added `konbu-cli check [--dict PATH] [--model-dir DIR] [--no-model] [--left TEXT] [--right TEXT] [TEXT]` listing each finding with byte/UTF-16 span, `original -> proposal`, recovered reading, gain in nats and fixed-point units, dictionary cost delta, auto-eligibility, and all alternatives, using `.raven/konbu.dict` and `zenz-v3.5-xsmall` (or reporting no check possible without a model).
3. **Evaluation datasets & validator** (`eval/correct.tsv`, `eval/planted.tsv`, `eval/README.md`, `tests/test_eval_check.py`):
   - Authored 120 natural correct Japanese sentences (`4,268` chars: `tune = 2,120`, `test = 2,148`) and 100 natural sentences with 134 planted homophone errors (`18` multi-error rows; `tune = 64` errors, `test = 70` errors), written specifically for konbu before any model run and split deterministically by `dict.key_hash(id) & 1`.
   - Added `tests/test_eval_check.py` (wired into `mise run test` and `mise run eval:check`) enforcing column counts, exact planted error spans, non-overlap, multi-error coverage, and split balance.
4. **`cmd/konbu-eval check` & `mise.toml`** (`cmd/konbu-eval/check.odin`, `cmd/konbu-eval/main.odin`, `mise.toml`):
   - Added `konbu-eval check` (including `--tune-sweep` strictly over `tune` halves only) and `mise run eval:check`.
   - Updated `mise.toml` `verify:packages` (enforcing `correct` is portable and cannot reach concrete model adapters, `imk`, `worker`, `panel`, or `vendor/gekko`), `verify:safety`, and `test`.
5. **Tune-half threshold tuning & measurements** (`design-docs/measurements.md`):
   - Swept 16 threshold combinations on `tune` halves only (`--tune-sweep`). Setting `dict_weight = 0` (contextual LM gain in `core/rank.mix`, with dictionary compatibility enforced by `alt_cost_limit = 3,000` and `auto_dict_limit = 1,000`), `suggest_gain = 15,000` (`3.00 nats`), `auto_gain = 30,000` (`6.00 nats`), `name_margin = 15,000`, `check_pure_hiragana = false` achieved `0.00 / 1k` false alarms (`0 / 2,120`) and `71.88%` (`46 / 64`) planted recall on `tune`.

## Commands Run & Results

| Command | Result | Summary |
|---|---|---|
| `mise run verify:packages` | PASS (exit 0) | 96 production files checked; `correct` portable and isolated from concrete adapters/UI alongside merged `settings`, `model/fetch`, `app/konbu-ui` |
| `mise run verify:safety` | PASS (exit 0) | 131 files, 0 findings; 6 Python checker tests + 7 Odin safety example tests passed; all strict `odin check`s passed |
| `mise run test` | PASS (exit 0) | All offline suites passed, including `correct` (8/8), `cmd/konbu-cli` (2/2), `tests/test_eval_check.py`, `settings`, `model/fetch`, `app/konbu-ui`, `tests/test_ui.py`, `worker` ASan/TSan, and `tests/coverage_negative.py` (21/21) |
| `mise run dict:build` | PASS (exit 0) | `.raven/konbu.dict` 75.51 MB deterministic, verified, 1,281,963 entries matched source |
| `mise run model:fetch` | PASS (exit 0) | `zenz-v3.5-xsmall` verified and converted (`120,422,400` bytes) |
| `mise run eval:check` | PASS (exit 0) | `.raven/eval/check.json`: correct FA `0.703/1k` all (`0.000/1k` tune, `1.397/1k` test; gate `<= 2/1k` PASS), auto on correct `0` (PASS), `row_errors = 0`, planted suggested `69.40%` all (`71.88%` tune, `67.14%` test; gate `>= 40%` PASS, target `>= 60%` met), 2,000-char doc `367.60 ms` at load `17.24` (target `<= 5,000 ms` met), no-model / over-token-limit / emoji-non-BMP scenarios all PASS |
| `.raven/konbu-cli check "夏の日差しが厚い中、白い防止をかぶって講演の芝生を歩いた。"` | PASS (exit 0) | Listed all 3 planted errors (`厚い -> 暑い`, `防止 -> 帽子`, `講演 -> 公園`) with spans, readings, gains, auto-eligibility, and alternatives |
| `.raven/konbu-cli check --no-model "夏の日差しが厚い中、白い防止をかぶって講演の芝生を歩いた。"` | PASS (exit 0) | Printed `"No model available; check is not possible."` and offered 0 findings |
| `mise run coverage` | PASS (exit 0) | `core_entries=100%` (59/59), `core_mapped=100%`, `mapped_passed=100%`, `procs_with_killed_mutant=100%`, `mutants_killed=99.41%`, `obligations_covered=100%`, `model_actions=100%`, `quint_branches=98.68%` |

## Merge Resolution & Review Follow-Up

- Resolved the `mise.toml` merge conflict in `[tasks."verify:packages"]` by keeping `--portable correct` alongside main's `--portable settings --portable model/fetch --portable app/konbu-ui` in the `darwin_imports.py` check.
- Addressed the 3 low findings from `design-docs/reviews/S10b-correct-core.md`:
  1. `correct/correct.odin`: updated `sentence_exceeds_token_limit` to account for 6-token prompt markers + EOS (`+ 7`) and non-BMP byte-fallback expansion (`+ 3` per rune `> 0xFFFF`).
  2. `cmd/konbu-eval/check.odin`: tracked `row_errors` in `evaluate_correct_set` and `evaluate_planted_set`, emitted them in `.raven/eval/check.json`, and required `row_errors == 0` in `all_gates_pass`.
  3. `correct/recovery.odin`: bounded `len(v.key_tokens)` and `len(v.value_offsets)` by `int(dict.MAX_ENTRIES) + 1` in `dict_view_usable`.

## Unverified / Out of Scope for This Slice

- Integration with `core/fix`, `worker`, `panel`, `imk`, and live macOS document text replacement/reversion is out of scope for `S10b-correct-core` and belongs to `S10`.
- `eval/correct.tsv` `test`-half false-alarm rate (`1.397 / 1k`, 3/2,148 chars) passed the `<= 2 / 1k` gate (and overall `0.703 / 1k` met the `<= 1 / 1k` target), while the `test`-half alone missed the `<= 1 / 1k` target.
- Evaluation with the second model (`nagamochi-v1-stage2`) is not part of `S10b-correct-core`.

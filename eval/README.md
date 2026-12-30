# Evaluation Datasets

All evaluation sets live in `eval/` and are consumed by `cmd/konbu-eval` (design 16); `mozc.tsv`, `context.tsv`, and `long.tsv` are also driven through the real `Konbu.app` path (`KonbuInputController` + worker + `genmai-90M`) by `konbu --self-test --eval-app` (`mise run eval:app`).

## Files

| File | Rows | Source & Licence | Purpose |
|---|---:|---|---|
| `mozc.tsv` | 307 | Mozc `src/data/dictionary_oss/evaluation.tsv` (`Conversion Expected`, rev `83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb`), BSD-3-Clause (`licenses/MOZC.txt`) | Whole-sentence conversion accuracy (dictionary baseline and model ranking) |
| `names.tsv` | 30 | Written for konbu | Proper nouns and personal/place names |
| `mixed.tsv` | 24 | Written for konbu | Protected spans (digits, Latin, symbols) |
| `short.tsv` | 30 | Written for konbu | Single-kana particles and short expressions |
| `typing.tsv` | 50 | Written for konbu | Romaji sequences for live-conversion typing stability and exact output |
| `context.tsv` | 270 (135 pairs) | Written for konbu | Homophone disambiguation pairs (180 left-context cases, 90 right-context cases, including 20 beyond-40-character and cross-sentence same-line pairs) |
| `correct.tsv` | 136 | Written for konbu | Correct Japanese sentences for range-correction false-alarm and automatic-correction gates (including 16 multi-sentence single-line rows beyond 40 characters) |
| `planted.tsv` | 116 | Written for konbu | Japanese sentences with 1–3 planted homophone errors and their positions for range-correction recall (including 16 multi-sentence single-line rows disambiguated beyond 40 characters) |
| `long.tsv` | 40 | Written for konbu | Long Japanese readings (> 64 characters; punctuated and unpunctuated) for chunked long-text conversion and key-by-key vs at-once equivalence |

## `context.tsv` Format and Split Rules

Each non-comment line in `context.tsv` has 6 tab-separated columns:

```text
pair_id	context_side	left	reading	right	expected
```

- `pair_id`: Unique pair identifier (`p001`..`p135`). Every `pair_id` appears exactly twice. Pairs `p116`..`p135` place disambiguating context beyond 40 characters (left, same-sentence right, and cross-sentence same-line right).
- `context_side`: `left` (disambiguated by `left` with identical `right`) or `right` (disambiguated by `right` with identical `left`).
- Both rows of a pair share the exact same `reading` (at least 2 kana) and have different `expected` conversions.
- **Tune / Test split**: Assigned deterministically by `dict.key_hash(pair_id) & 1` (`0` = `tune`, `1` = `test`), so pairs always stay together in the same split. Ranking constants are tuned on the `tune` half only and evaluated untouched on the `test` half.
- **Authoring discipline**: All sentences in `context.tsv` were written for konbu as natural Japanese before running any model on them, and were not selected or edited after observing model outputs.

## `correct.tsv` and `planted.tsv` Format and Split Rules

- `correct.tsv` has 2 tab-separated columns: `id<TAB>text`. Every row is a natural, grammatically correct Japanese sentence written for konbu before running any model.
- `planted.tsv` has 3 tab-separated columns: `id<TAB>text<TAB>errors`, where `errors` is a `;`-separated list of `<rune_start>:<original>-><expected>` entries giving exact character offsets and expected replacements for planted homophone errors. Rows `e083`–`e100` contain multiple planted errors per text.
- **Tune / Test split**: Assigned deterministically by `dict.key_hash(id) & 1` (`0` = `tune`, `1` = `test`). Correction thresholds are tuned on the `tune` half only and evaluated untouched on the `test` half.
- **Authoring discipline**: All sentences in `correct.tsv` and `planted.tsv` were written for konbu before running any model or correction code on them, and were not selected or edited after observing model outputs.

## `long.tsv` Format and Split Rules

- `long.tsv` has 3 tab-separated columns: `id<TAB>reading<TAB>expected`.
- Every `reading` is strictly longer than 64 characters (spanning multi-chunk punctuated and unpunctuated prose, including protected ASCII/digit spans) so every row exercises `core/segs` chunking.
- **Tune / Test split**: Assigned deterministically by `core/dict.key_hash(id) & 1` (`0` = `tune`, `1` = `test`), balanced 20 tune / 20 test.
- **Authoring discipline**: All 40 rows were written for konbu before running any model or long-text measurement on them, with zero overlap with external benchmarks.

# Evaluation Datasets

All evaluation sets live in `eval/` and are consumed by `cmd/konbu-eval` (design 16).

## Files

| File | Rows | Source & Licence | Purpose |
|---|---:|---|---|
| `mozc.tsv` | 307 | Mozc `src/data/dictionary_oss/evaluation.tsv` (`Conversion Expected`, rev `83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb`), BSD-3-Clause (`licenses/mozc-LICENSE`) | Whole-sentence conversion accuracy (dictionary baseline and model ranking) |
| `names.tsv` | 30 | Written for konbu | Proper nouns and personal/place names |
| `mixed.tsv` | 24 | Written for konbu | Protected spans (digits, Latin, symbols) |
| `short.tsv` | 30 | Written for konbu | Single-kana particles and short expressions |
| `typing.tsv` | 50 | Written for konbu | Romaji sequences for live-conversion typing stability and exact output |
| `context.tsv` | 230 (115 pairs) | Written for konbu | Homophone disambiguation pairs (160 left-context cases, 70 right-context cases) |
| `correct.tsv` | 120 | Written for konbu | Correct Japanese sentences for range-correction false-alarm and automatic-correction gates |
| `planted.tsv` | 100 | Written for konbu | Japanese sentences with 1–3 planted homophone errors and their positions for range-correction recall |

## `context.tsv` Format and Split Rules

Each non-comment line in `context.tsv` has 6 tab-separated columns:

```text
pair_id	context_side	left	reading	right	expected
```

- `pair_id`: Unique pair identifier (`p001`..`p115`). Every `pair_id` appears exactly twice.
- `context_side`: `left` (disambiguated by `left` with identical `right`) or `right` (disambiguated by `right` with identical `left`).
- Both rows of a pair share the exact same `reading` (at least 2 kana) and have different `expected` conversions.
- **Tune / Test split**: Assigned deterministically by `dict.key_hash(pair_id) & 1` (`0` = `tune`, `1` = `test`), so pairs always stay together in the same split. Ranking constants are tuned on the `tune` half only and evaluated untouched on the `test` half.
- **Authoring discipline**: All sentences in `context.tsv` were written for konbu as natural Japanese before running any model on them, and were not selected or edited after observing model outputs.

## `correct.tsv` and `planted.tsv` Format and Split Rules

- `correct.tsv` has 2 tab-separated columns: `id<TAB>text`. Every row is a natural, grammatically correct Japanese sentence written for konbu before running any model.
- `planted.tsv` has 3 tab-separated columns: `id<TAB>text<TAB>errors`, where `errors` is a `;`-separated list of `<rune_start>:<original>-><expected>` entries giving exact character offsets and expected replacements for planted homophone errors. Rows `e083`–`e100` contain multiple planted errors per text.
- **Tune / Test split**: Assigned deterministically by `dict.key_hash(id) & 1` (`0` = `tune`, `1` = `test`). Correction thresholds are tuned on the `tune` half only and evaluated untouched on the `test` half.
- **Authoring discipline**: All sentences in `correct.tsv` and `planted.tsv` were written for konbu before running any model or correction code on them, and were not selected or edited after observing model outputs.

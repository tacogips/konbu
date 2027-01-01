# Evaluation Datasets

All evaluation sets live in `eval/` and are consumed by `cmd/konbu-eval` (design 16); `mozc.tsv`, `context.tsv`, `long.tsv`, and `english.tsv` are also driven through the real `Konbu.app` path (`KonbuInputController` + worker + `genmai-90M`) by `konbu --self-test --eval-app` (`mise run eval:app`) and `konbu --self-test --eval-english`, and `--eval-app` additionally runs the natural-pace calm live conversion gate across `typing.tsv` and samples of `long.tsv` and `mozc.tsv` (also runnable standalone via `--eval-calm --pace-ms N --pause-ms M`).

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
| `english.tsv` | 50 | Written for konbu | Ambiguous words (`make`, `you`, `name`, `mouse`, `data`, `time`, etc.) evaluated through the app path with both-sides, left-only, and no context |
| `kana_letters.tsv` | 100 | Written for konbu | Kana-mode letters-only evaluation (50 Japanese words typed with letter keys only + 50 English words, names, commands, abbreviations; half with context, half without) evaluated through the real controller in Kana mode |
| `mixed_typing.tsv` | 565 | Written for konbu | English-inside-Japanese evaluation in both Kana and Romaji modes: 130 mixed sentences (`M`), 150 pure Japanese sentences (`J`, including rare literary kanji), 245 word+particle rows (`P`, 35 each of `に/の/と/も/は/を/で` including multi-morpheme compounds), and 40 words ending in `i/k/s/m/f` (`W`), split 50/50 by FNV-1a hash into tune/test. (`mixed.tsv` remains the canonical 24-row protected-span set for `cmd/konbu-eval`.) |
| `mixed_long.tsv` | 326 | Written for konbu | Long English words (8–20 letters, single and two-word joined terms) inside Japanese (`M`: 256 rows covering all 21 consonant endings, all 8 particles `を/は/に/の/で/と/も/が`, start/middle/end positions, and 32 noun+particle `に/を/と/で` rows before the word) plus 70 pure Japanese control sentences (`J`: long katakana words and rare/technical Japanese words), split 50/50 by `core/dict.key_hash(id) & 1` into tune/test. |
| `homophones_context.tsv` | 176 (88 pairs) | Written for konbu | Context- and mixed-span homophone disambiguation in Romaji and Kana modes: 44 rows (22 pairs) each for `(a)` previous line has the other homophone, `(b)` previous line has the same homophone and is needed, `(c)` no previous line, and `(d)` mixed Latin span in the same sentence; deterministic 50/50 tune/test split by `dict.key_hash(pair_id) & 1` (22 tune / 22 test per group). |
| `english_split.tsv` | 140 | Written for konbu | Joined English word splitting evaluation: 50 two-word joined terms (`joined_2`), 25 three-word joined terms (`joined_3`), 40 known single words (`single_word`), and 25 names/identifiers (`name_id`) that must stay first as typed. |
| `own_choice.tsv` | 317 | Written for konbu | Hand-authored own-choice preference evaluation across 16 invented users and 146 word groups: 145 `open` (habit should win), 132 `clear` (context must beat opposite habit), and 40 `change` (1-choice and 2-choice habit switches), split deterministically by `dict.key_hash(group) & 1` (164 tune / 153 test). Evaluated through the real `Session` by `konbu-eval own`. |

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

## `english.tsv` Format

- `english.tsv` has 6 tab-separated columns: `want<TAB>left<TAB>right<TAB>reading<TAB>japanese<TAB>typed`, where `want` is `J` (Japanese) or `E` (English).
- Evaluated through the real `Konbu.app` controller + worker + `genmai-90M` path by `konbu --self-test --eval-english` (and included in `konbu --self-test --eval-app`), scoring the settled final `english.visible` state for both sides, left context only, and without context (where all ambiguous rows must stay Japanese), counting passing mid-sequence switches to English separately as information, and reporting the count of `mozc`, `context`, `long`, and `typing` rows changed by context-aware English selection (checking English prefixes both at composition start and after sentence ends, with `0` wrong switches to English). Pass `--english-file <path>` to `konbu --self-test --eval-english` to evaluate a custom TSV file with any positive number of rows.

## `kana_letters.tsv` Format

- `kana_letters.tsv` uses the same 6 tab-separated columns (`want<TAB>left<TAB>right<TAB>reading<TAB>japanese<TAB>typed`), with 50 `J` rows (Japanese words whose JIS kana are all on Latin letter keys) and 50 `E` rows (English words, names, commands, and abbreviations), split evenly between with-context and no-context rows.
- Evaluated through the real `Konbu.app` controller + worker + `genmai-90M` path in Kana mode by `konbu --self-test --eval-kana-letters`, which also drives letters-only Japanese rows of `mozc.tsv`, `context.tsv`, `long.tsv`, and `typing.tsv` (plus `english.tsv`) in Kana mode, verifies `>= 97%` pre-Space Japanese retention on letters-only Japanese rows, and reports how often letters vs Japanese lead the Space candidate list on `kana_letters.tsv` (with and without context, gating `>= 95%` Japanese-first on Japanese rows with context).

## `mixed_typing.tsv` Format and Split Rules

- `mixed_typing.tsv` has 5 tab-separated columns: `id<TAB>kind<TAB>input<TAB>expected<TAB>alt_expected`, where `kind` is `M` (130 mixed sentences with 1–2 ASCII spans at start/middle/end, including digits, symbols, capitals, and spans up to 14+ keys), `J` (150 pure Japanese sentences including rare literary kanji), `P` (245 word + trailing particle rows, 35 each of `に`, `の`, `と`, `も`, `は`, `を`, `で`, including multi-morpheme/compound words), or `W` (40 English words ending in Kana particle keys `i`, `k`, `s`, `m`, `f`).
- **Tune / Test split**: Assigned deterministically by `core/dict.key_hash(id) & 1` (`0` = `tune`, `1` = `test`). Thresholds were tuned on the `tune` half only and confirmed on the untouched `test` half.
- **Authoring discipline**: All rows were written for konbu before running evaluation on them. `eval/mixed.tsv` is kept unchanged as the canonical 24-row protected-span corpus asserted by `cmd/konbu-eval`.
- Evaluated through the real `Konbu.app` controller + worker + `genmai-90M` path in both Kana and Romaji modes by `konbu --self-test --eval-mixed [--split tune|test|all] [--mixed-file <path>]`, reporting candidate recall separately from exact model accuracy, pure-Japanese change and skip-gate sparing rates, keep-whole A/B with and without the trailing-particle guard, place-2 alternate verification on all `P` and `W` rows, and pause (overall and `M`-only) / key latencies.

## `mixed_long.tsv` Format and Split Rules

- `mixed_long.tsv` uses the same 5 tab-separated columns (`id<TAB>kind<TAB>input<TAB>expected<TAB>alt_expected`) as `mixed_typing.tsv`, with 256 `M` rows (112 single words `ms001`–`ms112`, 112 two-word joined terms `mj001`–`mj112`, and 32 noun+`に/を/と/で`-before-word rows `mp001`–`mp032`, each 8–20 ASCII letters, covering every consonant ending `b`–`z`, all 8 particles `を/は/に/の/で/と/も/が`, and start/middle/end positions) and 70 pure Japanese `J` control rows (`jp001`–`jp070`, long katakana words and rare/technical Japanese words in the same sentence frames).
- **Tune / Test split**: Assigned deterministically by `core/dict.key_hash(id) & 1` (`0` = `tune`, `1` = `test`), balanced at 127 tune / 129 test `M` rows and 36 tune / 34 test `J` rows.
- **Authoring discipline**: The original 294 rows (`ms001`–`ms112`, `mj001`–`mj112`, `jp001`–`jp070`) were written for konbu before any engine changes, with zero overlap with `measured.tsv`, and the `test` half was evaluated untouched for the first report. The 32 `mp001`–`mp032` rows were added after the first review to cover noun+particle-before-word cases, after which both splits were re-evaluated.
- Evaluated through the real `Konbu.app` path via `konbu --self-test --eval-mixed --mixed-file eval/mixed_long.tsv --split tune|test|all`.

## `homophones_context.tsv` Format and Split Rules

- `homophones_context.tsv` has 5 tab-separated columns: `pair_id<TAB>group<TAB>doc_before<TAB>input<TAB>expected` (line breaks in `doc_before` are escaped as `\n`).
- Four balanced groups of 44 rows (22 pairs) each: `(a)` previous line separated by `\n` contains the competing homophone while the typed sentence itself is self-contained; `(b)` previous line contains the same homophone and is needed to disambiguate an otherwise ambiguous sentence; `(c)` empty `doc_before` (separate self-contained sentences without a preceding line); and `(d)` a mixed Latin span in the same sentence followed by a Japanese homophone.
- **Tune / Test split**: Assigned deterministically by `core/dict.key_hash(pair_id) & 1` (`0` = `tune`, `1` = `test`), balanced at exactly 22 tune / 22 test rows in every group (`a`, `b`, `c`, `d`).
- **Authoring discipline**: All 176 rows were written for konbu before changing any ranking or mixed-span code, and exclude the two observed regression sentences from `TASK.md` (which are tested separately).

## `english_split.tsv` Format

- `english_split.tsv` has 3 tab-separated columns: `group<TAB>input<TAB>expected`, where `group` is `joined_2` (50 rows), `joined_3` (25 rows), `single_word` (40 rows), or `name_id` (25 rows).
- Written before tuning `engine/english_split.odin`. Gates: single words and names stay first in >= 98% of rows; joined terms place the expected split within the first two candidates in >= 80% of rows.

## `own_choice.tsv` Format and Split Rules

- `own_choice.tsv` has 8 tab-separated columns: `user<TAB>group<TAB>kind<TAB>history<TAB>left<TAB>reading<TAB>right<TAB>expected`.
- `kind` is `open` (user habit should win), `clear` (sentence/document context must beat the opposite habit), or `change` (`expected` gives `after_1|after_2`, testing habit switching after 1 and 2 choices).
- `history` is a semicolon-separated list of `reading/surface*count` entries (oldest first) replayed for that user alone, including required hard cases (`箸`, `端`, `陰`, `停める`, `下さい`, `出来た`).
- **Tune / Test split**: Assigned deterministically by `core/dict.key_hash(group) & 1` (`0` = `tune`, `1` = `test`), keeping every word group in a single half (164 tune / 153 test; zero test-group overlap with design prototypes).
- Evaluated through the real `engine.Session` (`session_key`, `session_score_sync`) by `konbu-eval own`, covering open/clear/change accuracy (text and Space list), empty-record parity, full 2,048-entry hostile + all-histories + per-user gates on `mozc.tsv` and `context.tsv`, pairwise opposite-habit checks on `context.tsv`, `homophones_context.tsv` reporting, timing, and size bounds.

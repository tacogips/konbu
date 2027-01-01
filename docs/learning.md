# Own-choice preference (`learn_choices`)

When `learn_choices` is enabled (the default), words the user picks by hand from
the candidate list or word columns win in later compositions whenever the
surrounding context does not clearly decide otherwise. When context does decide,
context wins.

Pure thresholds, selection, weight updates, clock packing, and eviction live in
the Lean-verified package `core/choice` (`proofs/ChoiceProofs.lean`). Model
scoring (`core/rank`, `worker/`) and range correction (`correct/`,
`imk/fix_host.odin`) are untouched.

## 1. Selection rule

Let **B** be the best candidate of the base ranking and **X** another candidate.
A **span** is the smallest run of segments on boundaries common to B and X where
their surfaces differ. In integer units: `1 nat = 500 lp500 = 500 dict_cost = 5,000 rank.mix`.

With a model active, **X** replaces **B** only if all five conditions hold:

1. Both B and X are admissible under current constraints (including protected
   mixed spans) and neither is a generated candidate.
2. Every differing span starts at or after `settled_end`, and its reading and
   surfaces contain no ASCII, digits, or full-width ASCII (`U+FF01`–`U+FF5E`).
3. In every differing span, the user weight satisfies `w(X) > w(B)` (strictly
   greater; ties keep B).
4. **gap <= limit**, where `gap = mix(B) - mix(X)` (or `mix_plain(B) - mix_plain(X)`
   without the name margin on both sides when every span of X is a proper noun).
5. **shift <= limit**, where `shift = (lp500(B) + cost(B)) - (lp500(X) + cost(X))`.

Among qualifying candidates, the winner maximizes total `w(X) - w(B)`, breaking
ties by smallest `gap` and then lowest candidate index.

### Difference kinds and limits

Let `K(s)` be the ordered sequence of non-kana characters in `s`, where kana are
`U+3041`–`U+3096` and `U+30A1`–`U+30FE` (`ー` is kana; `々` is not):

| Kind (first that fits) | Examples | `gap <=` | `shift <=` |
|---|---|---:|---:|
| **name** (every span proper noun in both) | 高橋 / 髙橋 | 6 nats | 4 nats |
| **fewer kanji** (`K(X)` subsequence of `K(B)` in every span) | 出来る → できる, 子供 → 子ども | 6 nats | 1 nat |
| **more kanji** (one of `K(X), K(B)` subsequence of the other) | ください → 下さい, 体 → 身体 | 3 nats | 1 nat |
| **other word** (everything else) | 橋 / 箸, 影 / 陰, 止める / 停める | 6 nats (**1 nat** with document context) | 1 nat |

For a single-segment composition without document context, the `shift` limit is
`4 nats` for every kind. At most `64` unique `(reading, surface)` lookups run
per decision.

### Measured threshold curves (tuning half, `genmai-90M` + `konbu.dict`)

Each row asks every question with a habit for the competing word using the real
key reduction and record:

| Changed limit | Word alone (78) | Sentence (49+24) | In context (66) | Clear turned (42+31) | Context pairwise (124) | Full hostile (`mozc`, `context`) |
|---|---:|---:|---:|---:|---:|---:|
| **chosen** | **59** | **27 + 16** | **35** | **1 + 1** | **0** | **0, 0** |
| single gap 6 for all kinds | 61 | 32 + 16 | 45 | 1 + 1 | 3 | 4, 2 |
| other word in context: gap 0.5 | 59 | 27 + 16 | 35 | 1 + 1 | 0 | 0, 0 |
| other word in context: gap 1.5 | 59 | 27 + 16 | 36 | 1 + 1 | 0 | 0, 1 |
| other word in context: gap 2 | 59 | 27 + 16 | 37 | 1 + 1 | 1 | 0, 1 |
| other word in context: gap 3 | 59 | 27 + 16 | 41 | 1 + 1 | 3 | 0, 2 |
| more kanji: gap 2 | 57 | 26 + 16 | 31 | 1 + 1 | 0 | 0, 0 |
| more kanji: gap 4 | 61 | 29 + 16 | 36 | 1 + 1 | 0 | 1, 0 |
| more kanji: gap 6 | 61 | 32 + 16 | 37 | 1 + 1 | 0 | 4, 0 |
| gap 6 changed to 4 | 48 | 21 + 12 | 30 | 0 + 1 | 0 | 0, 0 |
| gap 6 changed to 5 | 52 | 24 + 13 | 32 | 0 + 1 | 0 | 0, 0 |
| gap 6 changed to 7 | 61 | 28 + 17 | 35 | 1 + 1 | 0 | 0, 0 |
| gap 6 changed to 8 | 66 | 28 + 17 | 35 | 1 + 1 | 0 | 1, 0 |
| shift 1 changed to 0 | 59 | 21 + 10 | 29 | 0 + 1 | 0 | 0, 0 |
| shift 1 changed to 0.5 | 59 | 25 + 12 | 33 | 0 + 1 | 0 | 0, 0 |
| shift 1 changed to 1.5 | 59 | 27 + 16 | 36 | 1 + 1 | 2 | 0, 0 |
| shift 1 changed to 2 | 59 | 30 + 16 | 40 | 1 + 1 | 2 | 1, 0 |
| wide shift 4 changed to 2 | 51 | 24 + 15 | 31 | 1 + 1 | 0 | 0, 0 |
| wide shift 4 changed to 3 | 55 | 26 + 16 | 33 | 1 + 1 | 0 | 0, 0 |
| wide shift 4 changed to 5 | 62 | 27 + 16 | 35 | 1 + 1 | 0 | 0, 0 |

### Without a model (`model: "none"`)

When no language model is active, conditions 1–3 stay and conditions 4–5 become
`cost(X) - cost(B) <= 1,500`, applied whenever the composition is a single
segment **or** the difference kind is not *other word* (names and spelling
variants still apply in sentences; other words in multi-segment sentences are
offered in the Space list instead):

| `cost <=` | Word alone (78) | `context` turned (58) | Sentence names (13) | Sentence spelling (26) | Sentence other open (30) | Sentence other clear turned (38) |
|---:|---:|---:|---:|---:|---:|---:|
| 500 | 24 | 18 | 5 | 10 | 1 | 10 |
| 1,000 | 48 | 33 | 12 | 15 | 12 | 20 |
| **1,500** | **64** | **44** | **13** | **20** | **22** | **25** |
| 2,500 | 76 | 56 | 13 | 24 | 29 | 33 |

## 2. Space list and word-column scoring

- In the Space candidate list (`open_current_list`), the currently shown word
  stays at index 0 with focus, followed by close own choices (with the gap limit
  for *other word* widened to 6 nats even with document context), followed by
  the rest in base order. Pinned words and typed-letter slots keep their places.
- During background word-round scoring (`apply_word_scores`), `lp500` differences
  are scaled by `10` to match the `5,000/nat` `core/choice` gap scale and the
  scored slice is stably reordered in place without inserting duplicates.
- With an empty record, conversion, candidate lists, and focus are byte-for-byte
  identical to baseline.

## 3. Recording, weights, and persistence

- **Only hand picks count**: choosing a candidate that differs from the shown
  proposal records a 48-byte fingerprint note. Confirmed text without a manual
  pick is never counted. Undoing a commit (`Control+Backspace`), escaping, or
  typing in a secure field discards the notes.
- **Weight update**: `w = min(16, w + 4)` for the chosen word and `w = w / 2`
  for up to 4 rivals (removing entries that reach 0). One choice beats an
  unrecorded word; one opposite choice beats one prior choice; two opposite
  choices overturn any prior habit up to weight 16.
- **Key & privacy**: Each `(reading, surface)` pair is reduced to a canonical
  stem (stripping trailing particles and shared okurigana/honorifics) and hashed
  with SipHash-2-4 under a per-installation 16-byte random key (`choices.key`,
  mode `0600`). `choices.bin` (mode `0600`, magic `KOC1`, at most `2,048`
  entries, `<= 24,600 B`) holds only sorted 64-bit fingerprints, packed 8-bit
  weights (`1..16`) + 24-bit logical stamps (no wall-clock timestamps), and a 64-bit
  SipHash MAC tag. No plaintext word, sentence, or context is ever written to
  disk or logged.
- **Timing & deletion**: Confirmed picks settle between compositions so open
  compositions never flicker, and are written atomically (`O_EXCL|O_NOFOLLOW`,
  `fsync`, `rename`) after a 60-second pause, on deactivate, or on shutdown —
  never inside key handling. **設定… → 記録を削除…** atomically replaces
  `choices.key` with a fresh random key and unlinks `choices.bin`; the input
  method adopts the change once no composition is open.

## 4. End-to-end evaluation (`konbu-eval own`, `genmai-90M` + `konbu.dict`)

Measured through the real `engine.Session` on `eval/own_choice.tsv` (317 rows,
16 users, 146 groups, 50/50 FNV-1a split by `group`; the hidden test half
was run again after the review, without a change of any limit):

| Metric | Tune (164 rows) | Test (153 rows, hidden) |
|---|---|---|
| Open accuracy (text) | `12/77` → `50/77` (`64.9%`) | `6/68` → `44/68` (`64.7%`) |
| Open accuracy (Space list top-2) | `64/77` (`83.1%`) | `58/68` (`85.3%`) |
| Clear kept | `59/67` → `59/67` (0 broken) | `61/65` → `61/65` (0 broken) |
| Change (after 1 / 2 choices) | `19/20` / `20/20` | `17/20` / `18/20` |
| Empty-record parity diffs | `0` | `0` |
| Full hostile + all habits (`mozc` / `context` broken) | `0` / `0` | `0` / `0` |
| Hostile + each user alone max (`mozc` / `context` broken) | `0` / `0` | `0` / `1` |
| Pairwise opposite-habit `context` turned | `0/124` | `3/115` |
| `homophones_context` turned (full record) | `3/47` | `0/51` |

Timing & memory: 64-lookup full-record microbenchmark `4.71 us` (`< 5 us`),
per-key `21.6 us` empty / `24.1 us` full, ranking p50 `10.25 ms` empty /
`10.16 ms` full, disk max `24,600 B`, memory (64 sessions) `99,848 B`
(`124,432 B` with a waiting exchange, `< 128 KiB`).

Empty-record parity in `konbu-eval own` compares a disabled (`nil`) store
against an enabled empty `Choice_Store` in the same build across `own_choice.tsv`,
`mozc.tsv`, `context.tsv`, `typing.tsv`, `long.tsv`, and `english.tsv` (range
correction in `correct/` and `imk/fix_host.odin` never accesses `Session` or the
choice record, enforced statically by `scripts/packages.json` and
`tests/test_imk_client.py`).

## 5. Known limits

- Secure input is known only if the application reports it to macOS. Standard
  password fields, `type=password` in WebKit and a hidden prompt in Ghostty do;
  a password made visible, fields which only look hidden, one-time codes, raw
  prompts and prompts over SSH may not. There, a word is still recorded only if
  another Japanese candidate is picked by hand; letters and digits never are.
- If the model has not answered for the last three keys, an own choice shown
  before can stay in the sentence until the next answer.
- Without a model the context is not seen, and kana against kanji counts as a
  spelling: if the dictionary leaves a word in kana, a habit can put in the
  kanji of another word (木の枝をおる → 木の枝を織る).

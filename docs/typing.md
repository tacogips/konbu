# How Konbu types

Konbu provides three localized input sources in System Settings and the macOS input menu:

- **Konbu romaji** (`dev.tacogips.inputmethod.konbu.Japanese`) — romaji-to-kana typing with live conversion by default (classic Space conversion available)
- **Konbu kana** (`dev.tacogips.inputmethod.konbu.Kana`) — direct JIS kana typing with dakuten/handakuten voicing (`゛`/`゜`) and ANSI-keyboard fallback keys
- **Konbu alphanumeric** (`dev.tacogips.inputmethod.konbu.Roman`) — direct Latin typing

### Calm live conversion & English preview

In live conversion mode (Romaji or Kana), typing stays calm without mid-word flicker:
- Every key keeps the text already shown and appends the new kana (and pending romaji) immediately without waiting.
- Segments before the unfinished last segment update at most once per key — directly from the language model when it arrives, or from the dictionary when no usable model is ready or after a short limit — without touching unchanged spans.
- The unfinished last segment converts when a following segment starts or after a short typing pause (`120 ms`), and once shown converted it never falls back to kana when more is typed.
- Pressing Return, Space, arrows, digits, Escape, function keys, changing focus, or triggering automatic long-text commits immediately takes the real current conversion, so committed text, candidates, and undo always match. Classic Space conversion is unchanged.

With the language model enabled, live conversion can leave compound numbers such as 三万二千冊 open to revision while the model considers the existing candidates.

For English words, digits, symbols, and enclosing marks in both Japanese modes (Kana and Romaji):
- **All 94 printable ASCII keys (`0x21`–`0x7E`) belong to the typed-key log**,
  including all 32 symbols, digits `0`–`9`, voicing keys (`゛`/`゜` logged as
  `[`/`]` on US or `@`/`[` on JIS), small kana (`ょ`=`(`, `ゃ`=`&`, `ゅ`=`*`,
  `ぁ`=`#`, `ぅ`=`$`, `ぇ`=`%`, `ぉ`=`^`), `を` (`)`), `、` (`<`), and `。` (`>`).
  Examples such as `mp3`, `foo-bar`, `node.js`, `README.md`, `c++`, `a/b`,
  `user@host`, `v1.2`, `~/tmp`, `--help`, `(ok)`, and `100` are judged and
  offered just like letter words.
- **Half-width first**: full-width ASCII (`U+FF01`–`U+FF5E`, `￥`) is never
  shown or committed by itself and never precedes its half-width form in either
  mode (for example `Option+Shift+/` shows `?`, not `？`, and dictionary/model
  outputs use half-width ASCII such as `本当?`). Full-width forms remain in the
  candidate list after their half-width counterparts, and an explicit user
  choice of a full-width form is respected only where chosen. Real Japanese
  marks (`、 。 「 」 『 』 ・ ー 〜` and small kana) stay as they are and first.
- **Single symbols, digits, voicing keys, bidirectional counterparts, and closing bracket that fits first**:
  typing one symbol, digit, or standalone/unapplicable voicing key keeps the
  kana or mark first (or the symbol itself when shown, such as `"` or `?`) and
  offers the typed half-width character second (first when already shown),
  followed by its full-width form and related Japanese/typographic forms from
  one shared table (`SYMBOL_EQUIV_TABLE` / `BRACKET_TABLE`). Every bracket key
  (`(`, `[`, `{`, `<`, `"`, `'`, closing keys, direct Japanese brackets, and
  pairs `()` `[]` `{}` `<>` `""` `''` empty or around text) offers all 12
  Japanese bracket kinds (`（ 「 『 【 〔 ［ ｛ 〈 《 ＜ “ ‘`, closing and pairs
  in the same order, no duplicates) in both modes. A fixed-size open-bracket
  stack (no text stored) tracks all 19 openable bracket kinds on the current
  line across left context, own committed text, and earlier segments (ignoring
  apostrophes between letters and mismatched closing marks, resetting at line
  breaks): when a closing mark is typed while a bracket is open, the closing
  form of the innermost open bracket comes first (before half-width-first) and
  is shown immediately without conversion in Romaji mode and for unambiguous
  Kana mark keys (`」`, `"`); nested opening marks inside `「` offer `『` before
  `「`; in Kana mode a lone closing-mark key (`を`, `゜`, `」`, `。`, `け`)
  with an open bracket puts the fitting closing mark first after Space; and the
  readings `かっこ`, `かぎかっこ`, and `とじかっこ` draw all kinds from the same
  table (putting the fitting closing mark first while a bracket is open, and
  keeping dictionary words first when nothing is open). No automatic switch
  happens for a single key.
- **Enclosing marks around Japanese**: matched pairs from one 7-pair table
  (`( )`, `[ ]`, `{ }`, `< >`, `" "`, `' '`, `` ` ` ``) — including nested/multiple
  pairs and prefix/suffix text such as `これは(仮)です` — convert the Japanese
  between them and offer both marks together (with alternative pair forms
  changed on both sides together, half-width first). Choosing a paired
  candidate turns each mark into its own fixed segment so inner Japanese words
  remain selectable. Unmatched opening-only (`(今`) and closing-only (`今)`)
  forms are offered after Japanese.
- **Active-model judgement at calm pause (both modes)**: with a model active,
  every 2+ ASCII composition is judged via Self-LM at most once per calm pause
  (keys never wait, and unfinished romaji like `k`, `ky`, `sh` never flashes):
  - In **Kana mode** and for **Romaji incomplete-kana** (`git`, `tmux`, `mp3`,
    `foo-bar`), raw Self-LM margin `d > 0.5` applies (also without context).
  - In **Romaji complete-kana** (`make`, `konbu`, `you`, `name`), context
    margins stay: `d > 0.0` with lexical right context, `d - b > 0.5` with
    left context only, and Japanese without context. `-`, `,`, and `.` stay
    `ー`, `、`, and `。` while Japanese and become `-`, `,`, `.` when shown as
    typed. Without a model, the existing spelling lookup rule stays.
- **Candidate list (Space, unified across Kana and Romaji)**: typed ASCII is
  offered at index 0 unless Japanese is at least 95% certain (`d <= -0.5 * ln(19)`),
  in which case Japanese stays first and typed ASCII is second (replacing the
  older Romaji last-of-page-1 slot).
- **Splitting joined English words (`Space`, both modes)**: when converting a
  joined English word (`machinelearning`, `MachineLearning`, or an English span
  inside Japanese such as `このmachinelearningのmodel`), Space offers up to 3
  space- or hyphen-separated candidates preserving the exact typed letters and
  case (`machine learning`, `machinelearning`, `machine-learning`). Known single
  words (`javascript`, `screenshot`, `laptop`) and unsplittable names (`konbu`)
  keep their as-typed form first. Live conversion never adds spaces by itself;
  lookups run off the key path via macOS `NSSpellChecker` (prefetched during
  calm pauses, cached per composition, bounded to 30 ms on Space without
  re-entering the run loop, and skipped in secure fields).
- **Setting `space_after_english`**: `true` (default) or `false` in `settings.json` and Settings (`英語のあとに空白を入れる`). When enabled, committing text whose last character is an ASCII letter or a digit of a typed English word containing at least one ASCII letter (`konbu`, `mp3`, `foo-bar`, Romaji or Kana) appends one half-width space in the same insertion (never after any ASCII symbol such as `c++`, `foo-`, `C#`, `foo_`, `ok!`, `(ok)`, and skipped for digits/symbols only, URLs/paths/mail with `/` or `@`, Japanese, full-width letters, secure fields, same-key line breaks, or when space/closing punctuation already follows). Typing closing punctuation (`, . ; : ! ? ) ] }` or `、 。 」`) right after removes that space safely where the client supports document replacement; Undo removes word and space together.
- **Setting `latin_keys`**: `"event"` (default) or `"us"` in `settings.json`
  and Settings (`かな入力の英数キー`). With `"us"`, Karabiner US-as-JIS chords
  stay kana while logging the physical US character (`0x5E` ろ → `` ` ``,
  `0x5D` ー → `_`, `Shift+0x2A` 」 → `+`, `Option+Shift+0x21` 「 → `|`,
  `Shift+0x21` → `{`, `Shift+0x27` ヶ → `~`, `Option+Shift+0x2C` → `?`,
  `Option+Shift+0x27` → `"`). For arbitrary English text, use Roman mode.

When an application does not expose document text to the input method (such as
many Electron apps and terminals), konbu keeps text it just confirmed-committed
in the same session as temporary left context (bounded by `context_range`,
respecting `context: false`, secure input, focus/client changes, pass-through
keys, undo, and the 60-second privacy timer). Real document context always
takes precedence. Short compositions (up to 24 kana) remain unsettled until
longer input arrives so later words can still revise earlier phrases while
explicit user choices stay fixed.

### Editing individual words

Open the candidate panel with Space (twice in classic mode). Left and Right
move between phrases. Press Option+Left or Option+Right to split the current
composition into words and navigate them with plain Left and Right. Only
dictionary paths that reproduce the displayed text exactly are split.
The active range is selected and marked with a thick underline where the
client supports attributed text. Up to seven columns follow the focus.

Use Up, Down or Space to preview a candidate. Moving to another column pins
the preview. In word mode a digit or click in the active column pins that
candidate without closing the multiword panel. While composing, Control with H, N, P and G works
like Backspace, Down, Up and Escape; Down and Control+N also open the candidates like Space.
Control+J and Control+K go to the word on the left and right, Control+B and Control+F shrink and
extend the chosen word. Escape cancels the current
preview. Return commits the composition. All 12 editing, candidate, range-check, and undo bindings can be customized in **設定… → キー** (`konbu-ui`) or `settings.json` (`keys`), with Return, Space, Escape, Backspace, and arrows always keeping their basic functions (see [docs/settings.md](settings.md)).

When a model is available, pinning starts background scoring of each column
against the surrounding text. The top 16 candidates participate. Pinned and
already settled surfaces keep their first place, and their alternatives can
change order. Editing a candidate prevents a late score from replacing the
preview. The remaining candidates stay available in their original order.

### Kana brackets

On US and JIS layouts, a calm pause can compare complete readings of an
eligible opening mark and its contents. The model can choose `(APIを使う)`
or `「Dell」の画面` using the same keys as the Japanese reading. The current
reading keeps priority within the usual score margin. A reading can include
several bracketed spans, and an ambiguous key can compete as either a closer
or kana. The model can compare a whole typed run with readings that split it
into letters and Japanese. After a pause decides a typed word, the next pause
can keep it while converting the new kana. Replacing the decided word
requires the usual model score margin over the reading that keeps it.
A typed form needs a stronger model lead when the same keys also
spell a Japanese dictionary word or when the same digit keys can be read
as kana. Numbers remain available in the Space list.
Kana that continues a reading across a commit keeps priority over an
ambiguous opening.
Space offers the alternatives after the existing choices in live and classic
modes. When you type a closer and press Space after pausing inside the pair,
the model compares the completed pair against the kana behind marks supplied
by the pause preview. An explicitly pinned word keeps its normal candidate
refresh. The additional readings require an active model. A Latin word after
Japanese inside the same pair can still convert as kana, as with `NASA` in
`(せかいのNASA)`. An ambiguous opening key in the middle of an existing
composition can remain kana, as in `きょうは(USB)をみる`.

### Preferring your own choices

When `learn_choices` is enabled (the default; toggled via **よく選ぶ変換を優先する**
in **設定…**), words you choose by hand from the candidate list or word columns
are preferred in later compositions whenever the context does not clearly decide
otherwise (see [docs/learning.md](learning.md) for the exact gap and shift rules):
- Only explicit hand picks count (confirmed proposals without a manual pick do not).
  Undoing a commit (`Control+Backspace`) or typing in a secure field discards the notes.
- A confirmed hand pick takes effect in the very next composition without changing
  any open composition, and is saved after a 60-second quiet pause (never on a keystroke).
- In the Space candidate list (and after background word-round scoring), the shown word
  stays first with focus, followed by close own choices in priority order, then the rest.
- Without a model (`model: "none"`), own choices apply to single-segment words of any kind
  and to names and kanji/kana spelling variants in multi-segment sentences, never overriding
  other words inside a multi-segment sentence.
- The record (`choices.bin` + `choices.key`, mode `0600`) stores only 64-bit keyed
  fingerprints (at most 2,048 entries, <= 24.6 KB) and can be cleared at any time via
  **設定… → 記録を削除…**.

Language models are never bundled in `Konbu.app` and are downloaded explicitly by the user from Settings (`konbu-ui`) or `mise run model:fetch`:

- **`genmai-90M`** (default) — `subdiox/genmai-90M` (`gpt2` Metal engine with Accelerate/plain CPU fallback; locally converted to 6-bit `Q6_G64` linear layers + 8-bit `Q8_G64` token embeddings, ~76 MB on disk; CC BY-SA 4.0)
- **`genmai-310M`** (opt-in for higher accuracy, higher memory) — `subdiox/genmai-310M` (`gpt2` Metal engine; published 8-bit `Q8_G64` weights, ~336 MB on disk; CC BY-SA 4.0)
- **`none`** — dictionary-only conversion (Mozc v3 packed dictionary, ~22.15 MB)

- **English inside Japanese (mixed spans, both modes)**: you can type one or
  more ASCII spans (words, digits, symbols, up to 24 keys) at the start, middle,
  or end of one live Japanese composition without committing or switching modes.
  At calm pause, cheap evidence (Japanese dictionary path cost, incomplete
  romaji, capitals, digits/symbols, and a compact 19 KB character trigram model)
  spares pure Japanese sentences and selects at most 6 span sets (plus close
  Japanese homophone variants within the top span sets, up to 10 whole-sentence
  candidates total) for a single Self-LM pass, preserving model-ranked Japanese
  segments and scoring homophones conditioned on the resolved Latin span(s) in
  one pass. Once a mixed span is decided, further typing substitutes it into the
  KKC reading so Japanese typed afterward is scored with the Latin prefix rather
  than garbled kana. Each typed span becomes its own segment in the candidate
  list (with Japanese readings and place-2 particle alternates for ambiguous
  trailing keys `に/の/と/も/は/を/で`), and pressing Space on any segment inside
  a misconverted ASCII run offers the longest unbroken typed run (even with the
  model off or for unknown/misspelt words) to merge and reconvert around it.

### Range check panel placement

When checking a selected range (Control+Shift+R or **選択範囲をチェック**), the
findings panel avoids covering the selected text:
- It opens below the last line of the selection aligned to the selection's left
  edge, or above the first line when there is not enough room below.
- For a long selection where neither below nor above fits, it uses the side with
  the most room, or the bottom edge of the screen shifted away from the focused
  finding so the focused finding stays visible whenever possible.
- Moving focus between findings keeps the panel steady at its current position
  unless it would cover the newly focused finding.
- If an application returns empty or implausible character rectangles, konbu
  falls back cleanly to single-anchor placement. Candidate lists while composing
  keep their normal caret placement.

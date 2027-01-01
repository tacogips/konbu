# User-Dictionary Prediction and English Word Splitting

Konbu predicts only from the user's own dictionaries—never from the general dictionary, the language model, or own learning—and shows the matching continuation in light grey with a dotted underline directly right of the marked text as you type. Konbu also splits joined English words (such as `machinelearning` → `machine learning`) when opening the candidate list with `Space`.

## 1. User Dictionary Sources

- **macOS user dictionary** (`imk/user_dict_darwin.odin`, `imk/client_call.m`):
  - Read via the public `NSSpellChecker.sharedSpellChecker.userReplacementsDictionary` API off the key path, and reloaded without a restart on `NSSpellCheckerDidChangeAutomaticTextReplacementNotification`.
  - Never reads macOS plist files directly; never read or shown in secure fields; never read in tests or evaluations (tests inject entries via `session_table_set_user_dict_entries` / `session_table_set_user_dict_provider`).
- **TOML user dictionary file** (`~/.config/konbu/dictionary.toml`, `engine/user_dict_file.odin`):
  - File for dotfiles (symlinks to regular files are followed; only `konbu dict add` writes it; bounded to 1 MiB, UTF-8 required).
  - Parsed by [odin-toml](https://github.com/tacogips/odin-toml) in `dicttoml`, the only package that knows TOML, and connected through the single `engine.User_Dict_TOML_Reader` procedure type (raw bytes in; zero-copy `(input, phrase, line)` slices and `(line)` errors out; without a reader the file counts as absent). The store keeps the single raw file buffer and frees it only when replacing the whole set.
  - Read again at once after `konbu dict add` (a macOS notification without text); otherwise checked at activation (`activateServer:`) via `stat(2)` (mtime, size, inode—covering edits, atomic renames, and symlink target changes), never on a key press and never in secure fields.
  - Parse errors skip only the bad entry and show a privacy-safe note (`dictionary.toml: 3行目に誤り`, with no text of the file) in the input menu and Settings window while keeping valid entries.
- **Combined ordering & bounds** (`engine/user_dict.odin`):
  - Same input: `dictionary.toml` entries first in file order, then macOS entries, without duplicates.
  - Bounded in entry count (`<= 2,048`) and input/phrase length (`<= 128` / `<= 512` bytes). Katakana in kana inputs is normalized to hiragana; non-kana inputs match typed ASCII letters/characters. Phrases with line breaks are never predicted.
  - Predictions no longer learn; any existing `predict_learning.bin` is left untouched (neither read, changed, nor deleted).

## 2. Matching, Ranking, and Conversion Candidates

- **Word-start border rule** (`engine/session_predict.odin`):
  - A match starts only at a composition border, a conversion phrase border, or a transition between ASCII letters and kana—never inside a longer word.
  - Requires at least 2 kana or 2 letters for prefix matches, or an exact match to a shorter input (e.g. `@`).
- **Ranking**: exact input first, then shortest remaining input, then dictionary order (`dictionary.toml` before macOS). Only one prediction is shown.
- **Instant lookup**: `O(log N)` binary search over pre-sorted index arrays on the main thread, with no model call and no calm pause (< 0.1 ms with 2,000 entries). Typing on keeps a still-fitting prediction without flicker and removes one that no longer fits on that key.
- **Conversion candidates**: exact-input user-dictionary entries also appear first in the `Space` candidate list marked `ユーザ辞書` (`Seg_Candidate_Kind.User_Dict`). Live conversion never inserts them by itself.

## 3. Inline Overlay Display and Fallback

- **Marked text purity**: marked text and the document never contain unaccepted prediction text.
- **Transparent overlay** (`panel/inline_predict.odin`, `panel/inline_predict_darwin.odin`, `imk/predict_host.odin`):
  - Rendered in a transparent, click-through (`ignoresMouseEvents`), non-activating `gekko:overlay` window placed directly at the right edge of the last marked character (`firstRectForCharacterRange:{end-1, 1}`), matching line height and font size. Works with NSTextView, WebKit/Chromium, Electron, and terminals including Ghostty 1.4.0 (`{0, n}` marked range, `{0, 0}` selection, single full-preedit rect).
  - If the displayed word is a prefix of the phrase, only the suffix is drawn; otherwise the whole phrase is drawn set apart as a proposal, followed by a light key mark (`Tab` or the configured `keys.take_prediction` chord).
  - Drawn in light grey with a dotted underline over a faint contrast-safe backing (verified >= 4.5:1 contrast on white, black, and mid-grey). Long phrases truncate with `…` at the screen edge while the `Space` candidate list widens to show them whole.
- **Fallback**: when text follows right of the cursor on the same line or no usable rectangle/room is available, Konbu falls back to the one-line candidate panel (`Panel_Mode.Predict`) with the predicted suffix styled in light grey with a dotted underline.
- **Client call budget**: zero periodic polling; at most 1 extra client call (`firstRectForCharacterRange`) per key while a prediction is visible and 0 otherwise. Client selection/marked range and rect drift are verified on demand when `Tab` is pressed.
- **Acceptance & dismissal**: `Tab` (or configured `take_prediction` chord, never `Shift+Tab`) inserts and confirms the exact visible phrase. When no prediction is visible, `Tab` behaves as before (commits an open composition before passing through, or passes through unchanged when idle). Setting `predict` toggles inline prediction.

## 4. Joined English Word Splitting

- **Behaviour** (`engine/english_split.odin`, `imk/spell_host.odin`):
  - When opening the candidate list with `Space` in either Kana or Romaji mode, joined English words—whether a whole composition (`machinelearning`) or an English span inside Japanese (`このmachinelearningのmodel`)—offer up to 3 split candidates preserving exact typed letters, order, and case (`MachineLearning` → `Machine Learning`), with only spaces or hyphens added.
  - Live conversion never inserts spaces by itself; splits appear only in the candidate list and work normally with Return, number keys `1`–`9`, undo, and `space_after_english`.
- **Algorithm**:
  - Backed by macOS `NSSpellChecker` (`guessesForWordRange:` for fast 2-word splits + a bounded DP search over `checkSpellingOfString:` for 3+ words and tech terms: fewest words first, no 1-letter part except `a`/`I`, length <= 40, bounded calls).
  - Known single words (`javascript`, `screenshot`, `laptop`) and unsplittable names/identifiers (`konbu`, `macOS`, `iPhone`) keep their as-typed form first; unknown joined words put the best split first (`machine learning`, `machinelearning`, `machine-learning`).
- **Timing & privacy**:
  - Zero work on key presses. Prefetched during the calm pause on a dedicated serial background queue and cached per composition (64-entry LRU).
  - `Space` waits at most 30 ms without re-entering the main run loop; if a slow spell checker replies later, the split candidates are inserted on the main queue without moving the focused row.
  - Never runs in secure fields; typed words are never added to the spell checker or logged.
  - Evaluated on `eval/english_split.tsv` (140 rows); normal unit tests use an injected `engine.Spell_Checker`.

# Konbu Settings Reference

Settings are stored in `~/Library/Application Support/konbu/settings.json` (or `$KONBU_HOME/settings.json` in tests) and edited from **設定…** in the Konbu input menu (`konbu-ui`). Changes take effect in the input method at the next activation (`activateServer:`).

## Keys in `settings.json`

| Key | Allowed values | Default | Meaning |
|---|---|---|---|
| `live` | `true`, `false` | `true` | Convert hiragana automatically while typing (calm live conversion: keys append without mid-word flicker, segments before the last update at most once per key, and the unfinished last segment converts when another segment follows or after a 120 ms pause; `false` uses classic Space conversion). |
| `model` | `"genmai-90M"`, `"genmai-310M"`, `"none"` | `"genmai-90M"` | Language model for ranking and range correction. Retired model names load as `"genmai-90M"` with a note and are not overwritten until saved. |
| `auto_download_model` | `true`, `false` | `true` | Automatically fetch the chosen model in the background via the bundled `konbu-model` child process starting at the first real use (`activateServer:`) when it is not yet installed. Never downloads when `model` is `"none"`, on an expensive or constrained network (`NWPathMonitor`), with less than 2 GB free disk space, or for a model deleted in **設定… → モデル**. Cancelling an in-progress download in Settings switches this key to `false`. |
| `context` | `true`, `false` | `true` | Read surrounding text before and after the cursor when the app supports document access (never read under secure input or in Microsoft Word / Excel / PowerPoint). In apps without document access (such as many Electron apps and terminals), falls back to text konbu itself just confirmed-committed in the same session (trimmed to `context_range`, dropped on focus/client change, 60 s privacy timeout, any pass-through key, or secure input; real document context always wins). When `false`, no surrounding text is read, retained, or sent regardless of `context_range`. |
| `context_range` | integer `1..=200` or `"line"` | `80` | Amount of surrounding text per side passed to the model and range correction check. See details and latency cost below. |
| `punctuation` | `"kuten_touten"`, `"comma_period"`, `"kuten_period"`, `"comma_touten"`, `"ascii_comma_touten"`, `"ascii_comma_period"`, `"kuten_ascii_period"`, `"comma_ascii_period"`, `"ascii_comma_ascii_period"` | `"kuten_touten"` | Punctuation style (`、。`, `，．`, `、．`, `，。`, `,。`, `,．`, `、.`, `，.`, `,.`). |
| `space_after_english` | `true`, `false` | `true` | Append one half-width space in the same insertion when a commit ends with an ASCII letter or a digit of a typed English word containing at least one ASCII letter (`konbu`, `mp3`, `foo-bar`, Romaji and Kana alike). No space after any ASCII symbol (`c++`, `foo-`, `C#`, `foo_`, `ok!`, `(ok)`), for digits/symbols only (`80`, `()`, `+`), URLs/paths/mail (`/` or `@` or `://`), Japanese, full-width letters, secure fields, same-key line breaks, or when a space or closing punctuation already follows the cursor. |
| `predict` | `true`, `false` | `true` | Show instant inline predictions from the user dictionary (macOS user dictionary and `~/.config/konbu/dictionary.toml`) directly right of the marked text in light grey with a dotted underline (never inside marked text, no model call, no pause, no learning). Exact-input user-dictionary entries also appear first in the `Space` candidate list marked `ユーザ辞書`. `Tab` (or `keys.take_prediction`) accepts and commits the visible phrase; when no prediction is visible, any passed key commits an open composition first before going to the app (without a composition it passes through unchanged). |
| `latin_keys` | `"event"`, `"us"` | `"event"` | How Kana mode logs the typed ASCII character for each keystroke: `"event"` reads the event's character; `"us"` reads the physical key code and Shift as a US keyboard while keeping Karabiner US-as-JIS kana chords (`0x5E` ろ → `` ` ``, `0x5D` ー → `_`, `Shift+0x2A` 」 → `+`, `Option+Shift+0x21` 「 → `|`, `Option+Shift+0x2C` → `?`, `Option+Shift+0x27` → `"`). |
| `learn_choices` | `true`, `false` | `true` | Prefer words the user chose by hand when context does not decide (both with a model and without, and in the Space candidate list). Stores only 64-bit keyed fingerprints of reduced `(reading, surface)` pairs in `choices.bin` with a 16-byte random key in `choices.key` (both mode `0600`, <= 24,600 B, max 2,048 entries); never writes plain words, sentences, context, or timestamps. When `false`, no choice files are opened or updated. **設定… → 記録を削除…** atomically replaces `choices.key` with a new random key and removes `choices.bin`. See [docs/learning.md](learning.md). |
| `keys` | object mapping action name to list of chords (strings) | see table below | Custom key bindings for Konbu actions. Only actions that differ from their defaults need to be written. Changes take effect at the next composition without restarting. |

Missing keys fall back to their defaults. An invalid `context_range` value (outside `1..=200`, non-integer, or string other than `"line"`) falls back to `80` with a note in Settings and the input menu without overwriting `settings.json` until you save a change. Unknown keys are preserved when saving.

## Key Configuration (`keys`)

All configurable actions live in one table (`settings/keys.odin`) and can be edited from **設定… → キー** (`konbu-ui`) or directly in `settings.json`:

| Action | Default chords | Notes |
|---|---|---|
| `next_candidate` | `["down", "ctrl+n"]` | Next candidate while the list is open |
| `prev_candidate` | `["up", "ctrl+p"]` | Previous candidate while the list is open |
| `open_candidates` | `["space", "down", "ctrl+n"]` | Open candidate list while composing |
| `word_left` | `["left", "ctrl+j"]` | Previous phrase / word |
| `word_right` | `["right", "ctrl+k"]` | Next phrase / word |
| `shrink_word` | `["shift+left", "ctrl+b"]` | Shrink focused phrase |
| `extend_word` | `["shift+right", "ctrl+f"]` | Extend focused phrase |
| `erase` | `["backspace", "ctrl+h"]` | Delete one character or pending romaji byte |
| `cancel` | `["escape", "ctrl+g"]` | Close candidate list / revert to kana / clear |
| `take_prediction` | `["tab"]` | Accept and commit the top visible prediction (`Shift+Tab` is never used; when no prediction is visible, commits an open composition first before passing on, or passes through untouched when idle) |
| `range_check` | `["ctrl+shift+r"]` | Start range check (active even when idle) |
| `undo` | `["ctrl+backspace"]` | Undo last confirmed commit (active when idle) |

- **Chord syntax**: optional modifiers (`ctrl+`, `opt+`, `shift+`, `cmd+`) followed by a key name (`a`–`z`, `0`–`9`, `space`, `return`, `escape`, `backspace`, `tab`, `left`, `right`, `up`, `down`, `page_up`, `page_down`, `home`, `end`, `delete`, `f1`–`f12`, `-`, `=`, `[`, `]`, `\`, `;`, `'`, `,`, `.`, `/`, `` ` ``). Up to 8 chords per action.
- **Validation & safety**: unknown action names, unreadable chords, duplicate chords across actions (other than `open_candidates` and `next_candidate` sharing a chord such as `down` / `ctrl+n`), plain typing keys (letters, digits, or symbols without Control, Option, or Command), and assigning reserved basic keys to unrelated actions are refused with a note in Settings and the input menu; refused actions stay on their defaults and `settings.json` is never overwritten.
- **Basic keys always work**: unmodified Return, Space, Escape, Backspace, and arrow keys always keep their basic function so you cannot lock yourself out. With nothing composed, every chord passes to the application unchanged except `range_check` and `undo`.
- **External conflicts**: **キー** checks macOS input source switch shortcuts (`com.apple.symbolichotkeys` 60 and 61, read-only) and warns plainly when a chord overlaps. Other programs (such as window managers or Karabiner) may still intercept a chord before Konbu receives it; any chord that cannot be recorded in the window can be written directly under `keys` in `settings.json`.

## Space After English (`space_after_english`)

- When `space_after_english` is `true` (default, toggled via **英語のあとに空白を入れる** in Settings), committing text whose last character is an ASCII letter or a digit of a typed English word containing at least one ASCII letter (`konbu`, `mp3`, `foo-bar`, whether chosen from candidates or decided by Konbu, in Romaji or Kana mode) inserts the text and one half-width space in a single insertion. A single letter gets none.
- No space is appended after any ASCII symbol (`c++`, `foo-`, `C#`, `foo_`, `ok!`, `(ok)`), for digits or symbols only (`80`, `()`, `+`), URLs, paths, or mail addresses (anything containing `/` or `@` or `://`), Japanese text, full-width letters, English in the middle of a longer composition (`これはkonbuです`), secure fields, when a line break is inserted by the same key, or when the character immediately after the cursor is already a space or closing punctuation.
- If the very next key after such an automatic space is closing punctuation (`, . ; : ! ? ) ] }` or `、 。 」`), Konbu removes the automatic space using the same verified safe-replacement check as Undo when the client supports document access and replacement ranges; otherwise the space stays cleanly. Plain Backspace directly after commit passes through to remove only the space; Undo (`Control+Backspace` or the configured `undo` chord) removes both the word and the space together and restores composition.

## `context_range` Behavior and Cost of `"line"`

- **Numeric (`1..=200`, default `80`)**:
  - Reads up to `N` characters before the cursor within the current paragraph (stopping at a line break `\n` / `\r`).
  - Reads up to `N` characters after the cursor up to the end of the current sentence (`。`, `！`, `？`, `!`, `?`, `\n`, `\r`).
- **Whole line (`"line"`, shown as `行全体` under `文脈の範囲` in Settings)**:
  - Reads up to the line break (`\n` / `\r`) on **both** sides of the cursor, including across sentence-ending punctuation (`。`, `！`, `？`) on the same line.
  - **Line break, not window wrap**: `"line"` stops at an actual newline character, not at where the application window visually wraps text.
  - **Bounded read & 256-token budget**: Reading from the host app is strictly bounded to at most 256 characters per side in a single read at composition start without calling `length`, so very long single-line documents do not block keystrokes. The model takes at most 256 tokens total; if a long line exceeds the token budget, characters farthest from the cursor are dropped first on both sides while keeping the reading and candidates intact, and the kept prefix is held stable across keystrokes of a composition so the prompt KV cache is reused.
- **Measured latency cost of `"line"` vs `40` (prior default) and `80` (default)** (`genmai-90M`, Metal, Apple Silicon, tune halves — see [measurements.md](../design-docs/measurements.md)):
  - **Conversion (`eval:context`, tune half)**: `"line"` improves context accuracy from `89.71%` (`40`) to `93.38%` (`+3.67 pts`, right context `89.13%` → `93.48%`) at a cost of higher per-request latency on long lines: p50 `14.31 ms` → `15.43 ms` (`+7.8%`), p95 `29.53 ms` → `34.69 ms` (`+17.4%`), and p99 `42.04 ms` → `90.63 ms` (`+115.6%`). Using `80` reaches `91.91%` (`+2.20 pts`) with p50 `15.68 ms` / p95 `34.11 ms` / p99 `80.29 ms`.
  - **Range correction (`eval:check`, tune half)**: `"line"` improves planted-error recall from `86.30%` (`40`) to `89.04%` (`+2.74 pts`, unchanged `0.352/1k` false alarms and `0` auto false alarms) while increasing per-request p50 from `30.73 ms` → `33.25 ms` (`+8.2%`), p95 from `57.00 ms` → `74.44 ms` (`+30.6%`), and p99 from `68.83 ms` → `105.53 ms` (`+53.3%`).
  - Because `"line"` adds noticeable tail latency on long single-line paragraphs (`p95`/`p99`), the default is `80` (changed from `40` on 2027-01-01 after measuring higher context accuracy with unchanged median latency); set `"context_range": 40` in `settings.json` if you prefer lower p99 latency on very long right contexts, or `"line"` if you often write long single-line paragraphs across multiple sentences.

## Automatic Model Download (`auto_download_model`)

- When `auto_download_model` is `true` (default, toggled via **モデルの自動ダウンロード** in **設定…**) and `model` is not `"none"`, Konbu checks at the first real activation (`activateServer:`) whether the chosen model's `konbu.weights` is installed. If missing, it spawns the bundled `konbu-model` program directly (never inside the input method process and never through a shell) to download, SHA-256 verify, convert, and atomically install the weights while typing continues with the built-in dictionary.
- **One download across all processes**: `model/fetch` coordinates all downloads (`konbu` background fetch, `konbu setup`, and `konbu-ui`) through an `flock` lock at `models/.download.lock` and an atomic status file `models/.download.status`. Opening **設定… → モデル** shows an already-running download and lets you cancel it; cancelling sets `auto_download_model` to `false` so it does not restart by itself.
- **Deleted models stay deleted**: Deleting an installed model in **設定… → モデル** removes its weights and allowlisted source files and writes a `.user_deleted` marker inside that model's directory so automatic download does not re-fetch it (a manual download or `konbu setup` clears the marker).
- **Network, disk, and back-off guards**: Automatic download never runs on an expensive or constrained network (`NWPathMonitor` `isExpensive` / `isConstrained`) or when free disk space is below 2 GB; it waits and retries later when conditions improve. After a failure it waits 1 minute, 5 minutes, 30 minutes, and then once per day with no busy loop and no focus-stealing error window. Progress (`モデル: genmai-90M ダウンロード中 43%`), network/disk wait state, and concise failure reasons appear in the Konbu input menu.

## User Dictionary File (`~/.config/konbu/dictionary.toml`)

In addition to the macOS user dictionary (入力メニュー「ユーザ辞書を編集…」), Konbu reads entries from `~/.config/konbu/dictionary.toml` (or `$KONBU_HOME/dictionary.toml` when `KONBU_HOME` is set). Symbolic links to regular files are followed for reading so the file can live in a dotfiles repository.

```toml
[words]
"よろ" = "よろしくお願いいたします。"
"じゅうしょ" = ["東京都...", "大阪府..."]
```

- **Format**: one table `[words]`, where each key is the input reading/letters and each value is a string or an array of strings. Unknown tables and keys are ignored with a note.
- **Combined order**: for the same input, entries from `dictionary.toml` come first in file order, followed by entries from the macOS user dictionary, without duplicates. Both sources share the same bounds (up to 2,048 entries total; input <= 128 bytes; phrase <= 512 bytes; phrases with line breaks are not predicted).
- **Adding a word**: `konbu dict add READING WORD` adds one word and creates the file if it is missing. It inserts the word and leaves comments, order and all other text as they are; a second word for a reading turns its value into an array. A lock on the directory keeps words that are added at the same time, the file is replaced in one step, and a symbolic link stays a link. A file written in a form the command cannot extend (an inline `words = { … }` table or dotted keys) is left alone with a message. Exit code `0`: added or already there, `1`: not added, `2`: wrong usage.
- **Written only on request & bounded**: apart from `konbu dict add`, Konbu never writes, creates, or deletes `dictionary.toml` (it is also kept across `brew uninstall` and `brew uninstall --zap`). Maximum file size is 1 MiB. Directories, devices, unreadable files, dangling symlinks, and non-UTF-8 files produce a note and zero entries.
- **Reload timing**: at once after `konbu dict add`, which posts the macOS notification `dev.tacogips.inputmethod.konbu.dictionary-changed` (it carries no text); in a secure field the reload waits until the field is left. Edits by hand are checked only at activation (`activateServer:`) via `stat(2)` (modification time, size, and inode—catching edits, atomic renames by editors, and changes through a symlink), never on a key press and never in secure fields.
- **Errors & privacy**: an invalid entry skips only that entry while keeping all valid entries; the input menu and Settings window show `dictionary.toml: <N>行目に誤り` with no text from the file. Settings displays both sources, their entry counts, the file path, and a **Finder で表示** button when the file exists (no built-in editor).

## Unused Model Cleanup

In **設定… → モデル**, **未使用ファイルを整理…** runs the same planner as `konbu-model clean`: it previews downloaded source files of models whose `konbu.weights` passed full verification, stale download leftovers, and retired prototype models (`zenz-v3.5-xsmall`, `nagamochi-v1-stage2`), and asks for confirmation (**一覧のファイルを削除** / **キャンセル**) before deleting. Another installed model that is not chosen is never removed by the general action (only when explicitly named via `konbu-model clean <name> --delete` while not chosen or open). Chosen model weights, licence/notice texts, `settings.json`, and files Konbu did not create are never listed.

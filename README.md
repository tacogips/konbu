# konbu

A macOS Japanese input method (`InputMethodKit` bundle) written in Odin, featuring live conversion by default, direct JIS kana and romaji input, context-aware language-model ranking with konbu's own Metal/CPU inference engine, range misconversion correction, a UI built on `tacogips/gekko`, and machine-checked formal assurance in Lean 4 and Quint.

See:
- [design-docs/requirements.md](design-docs/requirements.md) — product and assurance requirements (`R1`–`R10`)
- [design-docs/design.md](design-docs/design.md) — architecture, state machines, theorems, and evaluation gates
- [docs/requirements-status.md](docs/requirements-status.md) — status of every requirement (`R1`–`R10`), proving commands, and owner-only checks
- [docs/install.md](docs/install.md) — owner commands to install, update, and remove `Konbu.app`
- [docs/manual-check.md](docs/manual-check.md) — live macOS verification checklist for the owner
- [docs/settings.md](docs/settings.md) — `settings.json` options (including `context_range` and `"line"` trade-offs)
- [docs/adapters.md](docs/adapters.md) — model adapter contract for adding a new model family
- [design-docs/measurements.md](design-docs/measurements.md) — recorded quality, latency, memory, soak, and coverage measurements
- [design-docs/gekko-changes.md](design-docs/gekko-changes.md) — what Konbu added to Gekko

## Quick start

For a fresh checkout, fetch the pinned [Gekko](https://github.com/tacogips/gekko) once:

```sh
git submodule update --init -- vendor/gekko
```

Run from the repository root in a trusted `mise` checkout:

```sh
mise trust
mise install
mise run raven:checkout
mise run build:cli
mise run test
mise run coverage
```

To build the release bundle (`bin/Konbu.app`, ad-hoc signed, never installed or registered automatically):

```sh
mise run dict:build
mise run bundle
mise run bundle:check
```

See [docs/install.md](docs/install.md) for the owner-run commands to copy `bin/Konbu.app` into `~/Library/Input Methods/` and enable Konbu in System Settings.

## Japanese input styles & models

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
preview. Return commits the composition. All 12 editing, candidate, range-check, and undo bindings can be customized in **設定… → キー** (`konbu-ui`) or `settings.json` (`keys`), with Return, Space, Escape, Backspace, and arrows always keeping their basic functions (see [docs/settings.md](docs/settings.md)).

When a model is available, pinning starts background scoring of each column
against the surrounding text. The top 16 candidates participate. Pinned and
already settled surfaces keep their first place, and their alternatives can
change order. Editing a candidate prevents a late score from replacing the
preview. The remaining candidates stay available in their original order.

Language models are never bundled in `Konbu.app` and are downloaded explicitly by the user from Settings (`konbu-ui`) or `mise run model:fetch`:

- **`genmai-90M`** (default) — `subdiox/genmai-90M` (`gpt2` Metal engine with Accelerate/plain CPU fallback; locally converted to 6-bit `Q6_G64` linear layers + 8-bit `Q8_G64` token embeddings, ~76 MB on disk; CC BY-SA 4.0)
- **`genmai-310M`** (opt-in for higher accuracy, higher memory) — `subdiox/genmai-310M` (`gpt2` Metal engine; published 8-bit `Q8_G64` weights, ~336 MB on disk; CC BY-SA 4.0)
- **`none`** — dictionary-only conversion (Mozc v3 packed dictionary, ~22.15 MB)

## Key commands

### Offline checks (no downloads)

- `mise run test` — package boundary checks (`verify:packages`), static safety & vetting (`verify:safety`), build path and harness tests, all Odin unit tests with fatal bad-memory tracking, `konbu-ui` unattended tests, and the coverage negative suite (`tests/coverage_negative.py`).
- `mise run verify:packages` — enforces package dependency boundaries from `scripts/packages.json` (`core/*` imports only `raven:spec`, no concrete model engine imports in `engine`/`correct`/`worker`/`imk`, portable Darwin import placement).
- `mise run verify:safety` — runs static memory/thread safety checks and strict `odin check` across all packages.
- `mise run verify:sanitizers` — runs sanitizer test suites across `worker` (ASan + TSan), `engine` (ASan), `imk` (debug + ASan + release), and `panel` (ASan).
- `mise run verify:gekko` — tests the Gekko packages Konbu relies on most (`overlay`, `native_menu`, `popup`, `window`) at the pinned revision.
- `mise run verify:ui` — tests `settings`, `model/fetch`, and `app/konbu-ui` (Settings, Keys, Models, Check pages) in gekko unattended mode without showing a window or writing to `~/Library`.
- `mise run coverage` / `mise run coverage:full` — runs `bin/raven verify` (extractions, Lean proofs, Quint models, exhaustive Veil checks for all 10 invariants, all 35 witnesses, vectors, and replay) and adds core mapping, Lean theorem/obligation audits, fault probes, branch-instrumented replay, and mutants (`scripts/coverage.py`; `coverage:full` passes `--no-cache` and `raven verify --fresh`), writing `coverage/report.json` in the Raven output directory.
- `bin/raven verify` — runs the project's formal verification plan from `raven.json` directly with content-addressed reuse.

### Data, models, release bundle, and evaluation

- `mise run data:fetch` / `mise run dict:build` — fetches pinned Mozc data under `.raven/downloads/mozc`, verifies SHA-256, deterministically builds `.raven/konbu.dict` (v3, ~22.15 MB), and verifies preconditions and source parity against all 1,281,963 entries and 2,672×2,672 connection/segmenter tables.
- `mise run model:fetch [genmai-90M|genmai-310M|all]` — downloads pinned Hugging Face weights under `.raven/models`, verifies SHA-256, and converts them atomically to `konbu.weights`.
- `mise run model:conformance [model|all]` / `mise run model:parity [model|all]` / `mise run model:bench [model|all]` — runs adapter conformance, full-precision PyTorch reference logit parity (200 prompts + full vocabulary), and whole-request Metal vs Accelerate latency/energy benchmarks.
- `mise run bundle` / `mise run bundle:check` — builds and ad-hoc signs `bin/Konbu.app` (`-o:speed` with bounds checks on), then verifies `Info.plist`, localized `InfoPlist.strings`, notices, signature, system-only linked libraries, controller selectors, `konbu --self-test`, `konbu --server-check`, and `konbu-ui --smoke`.
- `mise run eval` — runs all Design 16 evaluations (`dict`, `typing`, `context` on `genmai-90M`, `check`, `second` on `genmai-310M`, `long`, and `konbu --self-test --bench`), merges them into `.raven/eval/report.json`, enforces every gate, and reports every target with load average, date, `ri_phys_footprint`, and RSS.
- `mise run eval:external` — fetches AJIMEE-Bench (200 rows) and KanaKanji-HardBench AFH-400 v3.3 (400 rows) under `.raven/downloads/external` with SHA-256 verification and reports exact top-1, 16-best, and latency for dictionary, `genmai-90M`, and `genmai-310M` (reporting only; no constant is chosen from them).
- `mise run soak` — types 200,000 keys through `konbu --self-test --soak` with `genmai-90M`, undo, range checks, and focus changes, verifying zero text loss and stable `ri_phys_footprint` after the first 20,000 keys.

## Core packages and verification

All pure decision logic lives under `core/`, verified directly from Odin source via `raven-ir` with 100% procedure mapping and 0 exemptions:

- **Lean 4 proofs** (`proofs/*.lean` over `proofs/extracted/*.lean`, axiom-audited, with machine-checked `no_fault` theorems and witnesses):
  - `core/text` (`proofs/TextProofs.lean`) — UTF-8/UTF-16 offsets, range validation, range shifting, sentence-end detection
  - `core/dict` (`proofs/DictProofs.lean`) — dictionary hashing, binary/block search, v3 packed tokens/POS pairs/reverse index, compact connection lookup (`popcount64` / `edge_cost_compact`)
  - `core/kana` (`proofs/KanaProofs.lean`) — romaji automaton, JIS X 6002 / macOS kana table, number-key lookup, and dakuten/handakuten voicing
  - `core/lattice` (`proofs/LatticeProofs.lean`) — lattice construction, Viterbi relaxation, dual feasibility certificate (`feasible`), `path_ok`, `path_cost`, heap, N-best
  - `core/segs` (`proofs/SegsProofs.lean`) — segment splitting, sticky surfaces, 24-kana settling threshold (`can_settle_reading`), monotonic settling, commit boundaries, resizing, long-text chunk cuts
  - `core/rank` (`proofs/RankProofs.lean`) — fixed-point score mixing, admissibility, selection, effective dictionary weight, 5-beam generation gating
  - `core/verify` (`proofs/VerifyProofs.lean`) — reading verifier for generated candidates (kana, dictionary readings, rendaku/sokuonbin, protected ASCII spans, numbers/dates/counters/fractions)
- **Quint models + native branch-instrumented replay** (`specs/*_spec.qnt`, `specs/extracted/*.qnt`, `replay/*`):
  - `core/compose` (`specs/compose_spec.qnt`, `replay/compose`) — live & classic composition, settling, commit confirmation, undo, secure input, generated candidate joins, in-place voicing replacement
  - `core/request` (`specs/request_spec.qnt`, `replay/request`) — worker slot protocol, latest-wins cancellation, generation gating, failure shutoff, reload, clean shutdown
  - `core/fix` (`specs/fix_spec.qnt`, `replay/fix`) — batched range-correction check, verified replacement, apply-all-eligible, and revert flow

## Build outputs

All scratch files, downloads, model weights, verification traces, evaluation reports, and coverage artifacts live outside the tracked tree under `$(bin/raven home --create)` (existing .raven links are supported), `bin/Konbu.app` (gitignored), and `~/.builds/odin/` (via `scripts/odin-build.py`).

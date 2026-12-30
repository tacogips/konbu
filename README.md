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
- [design-docs/gekko-changes.md](design-docs/gekko-changes.md) — general-purpose additions to `vendor/gekko`

## Quick start

For a fresh checkout, initialize the pinned Gekko dependency and apply the
[UI extensions](design-docs/gekko-changes.md) once. Skip these two commands
if the checkout already contains those extensions.

```sh
git submodule update --init -- vendor/gekko
git -C vendor/gekko apply ../../patches/gekko.patch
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

- **Konbu Japanese (Romaji)** (`Konbu（ローマ字）`, `dev.tacogips.inputmethod.konbu.Japanese`) — romaji-to-kana typing with live conversion by default (classic Space conversion available)
- **Konbu Japanese (Kana)** (`Konbu（かな）`, `dev.tacogips.inputmethod.konbu.Kana`) — direct JIS kana typing with dakuten/handakuten voicing (`゛`/`゜`) and ANSI-keyboard fallback keys
- **Konbu Alphanumeric** (`Konbu（英数）`, `dev.tacogips.inputmethod.konbu.Roman`) — direct Latin typing

### English preview

With live conversion on, start a new composition and type an English word
such as `Hello` or `keyboard` using the letter keys in either Japanese mode.
A likely match appears as editable English with the original capitalization.
Return commits it. Space restores Japanese and another Space uses the usual
candidate list. The lookup covers one uninterrupted word of 3–48 ASCII
letters. It uses a built-in list and the local macOS dictionary when available.
Ambiguous words may stay Japanese. For arbitrary English text, use Roman mode.

### Editing individual words

Open the candidate panel with Space (twice in classic mode). Left and Right
move between phrases. Press Option+Left or Option+Right to split the current
composition into words and navigate them with plain Left and Right. Only
dictionary paths that reproduce the displayed text exactly are split.
The active range is selected and marked with a thick underline where the
client supports attributed text. Up to seven columns follow the focus.

Use Up, Down or Space to preview a candidate. Moving to another column pins
the preview. In word mode a digit or click in the active column pins that
candidate without closing the multiword panel. Escape cancels the current
preview. Return commits the composition.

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
- `mise run verify:gekko` — verifies the general `vendor/gekko` additions (`overlay`, `native_menu`, `popup`).
- `mise run verify:ui` — tests `settings`, `model/fetch`, and `app/konbu-ui` (Settings, Models, Check pages) in gekko unattended mode without showing a window or writing to `~/Library`.
- `mise run coverage` / `mise run coverage:full` — runs the 7-step formal assurance pipeline (`scripts/coverage.py`; `coverage:full` disables all check/mutant caches with `--no-cache`) and writes `coverage/report.json` in the Raven output directory.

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
  - `core/segs` (`proofs/SegsProofs.lean`) — segment splitting, sticky surfaces, monotonic settling, commit boundaries, resizing, long-text chunk cuts
  - `core/rank` (`proofs/RankProofs.lean`) — fixed-point score mixing, admissibility, selection, effective dictionary weight, 5-beam generation gating
  - `core/verify` (`proofs/VerifyProofs.lean`) — reading verifier for generated candidates (kana, dictionary readings, rendaku/sokuonbin, protected ASCII spans, numbers/dates/counters/fractions)
- **Quint models + native branch-instrumented replay** (`specs/*_spec.qnt`, `specs/extracted/*.qnt`, `replay/*`):
  - `core/compose` (`specs/compose_spec.qnt`, `replay/compose`) — live & classic composition, settling, commit confirmation, undo, secure input, generated candidate joins, in-place voicing replacement
  - `core/request` (`specs/request_spec.qnt`, `replay/request`) — worker slot protocol, latest-wins cancellation, generation gating, failure shutoff, reload, clean shutdown
  - `core/fix` (`specs/fix_spec.qnt`, `replay/fix`) — batched range-correction check, verified replacement, apply-all-eligible, and revert flow

## Build outputs

All scratch files, downloads, model weights, verification traces, evaluation reports, and coverage artifacts live outside the tracked tree under `$(bin/raven home --create)` (existing .raven links are supported), `bin/Konbu.app` (gitignored), and `~/.builds/odin/` (via `scripts/odin-build.py`).

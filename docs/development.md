# Developing Konbu

## Quick start

For a fresh checkout, fetch the pinned [Gekko](https://github.com/tacogips/gekko) and [odin-toml](https://github.com/tacogips/odin-toml) once:

```sh
git submodule update --init -- vendor/gekko vendor/odin-toml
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

See [docs/install.md](install.md) for the owner-run commands to copy `bin/Konbu.app` into `~/Library/Input Methods/` and enable Konbu in System Settings.

## Key commands

### Offline checks (no downloads)

- `mise run test` — package boundary checks (`verify:packages`), static safety & vetting (`verify:safety`), build path and harness tests, all Odin unit tests with fatal bad-memory tracking, `konbu-ui` unattended tests, and the coverage negative suite (`tests/coverage_negative.py`).
- `mise run verify:packages` — enforces package dependency boundaries from `scripts/packages.json` (`core/*` imports only `raven:spec`, no concrete model engine imports in `engine`/`correct`/`worker`/`imk`, portable Darwin import placement).
- `mise run verify:safety` — runs static memory/thread safety checks and strict `odin check` across all packages.
- `mise run verify:sanitizers` — runs sanitizer test suites across `worker` (ASan + TSan), `engine` (ASan), `imk` (debug + ASan + release), and `panel` (ASan).
- `mise run verify:gekko` — tests the Gekko packages Konbu relies on most (`overlay`, `native_menu`, `popup`, `window`) at the pinned revision.
- `mise run verify:ui` — tests `settings`, `model/fetch`, and `app/konbu-ui` (Settings, Keys, Models, Check, Setup pages) in gekko unattended mode without showing a window or writing to `~/Library`.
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

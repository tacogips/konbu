# konbu

A macOS Japanese input method (InputMethodKit bundle) written in Odin, with live conversion by default, context-aware language model ranking, range misconversion correction, and machine-checked assurance via Lean 4 and Quint.

See [design-docs/requirements.md](design-docs/requirements.md) and [design-docs/design.md](design-docs/design.md) for architecture and assurance details.

## Quick start

Run from the repository root in a trusted mise checkout:

```text
mise trust
mise install
mise run raven:checkout
mise run build:cli
mise run test
mise run coverage
```

## Japanese input styles

Add the Konbu Japanese source (`dev.tacogips.inputmethod.konbu.Japanese`) for
romaji-to-kana typing, or the Konbu Kana source
(`dev.tacogips.inputmethod.konbu.Kana`) for direct JIS kana typing. The Konbu
input menu also offers **Japanese – Romaji** and **Japanese – Kana**.
Konbu Roman remains available for direct Latin typing.

## Key commands

- `mise run test`: offline checks — package boundaries (`verify:packages`), safety checks (`verify:safety`), build path and harness timeout tests, Odin unit tests with fatal bad-memory tracking, and the coverage negative suite (`tests/coverage_negative.py`).
- `mise run coverage`: runs the 7-step core assurance pipeline (`scripts/coverage.py`), prints the summary table and no-fault preconditions, and writes `coverage/report.json` in the Raven output directory.
- `mise run coverage:full`: runs `scripts/coverage.py --no-cache` with mutant caching disabled.
- `mise run verify:packages`: enforces package dependency boundaries (`core/*` imports only `raven:spec`, no Apple framework imports under `core/`).
- `mise run verify:safety`: runs memory/thread safety checks and Odin vetting across konbu packages.

## Core packages and verification

All pure decision logic lives under `core/`, verified directly from Odin source via `raven-ir`:

- `core/text`: UTF-8 / UTF-16 offset conversion, range validation, range shifting, and sentence-end detection. Verified in Lean 4 (`proofs/TextProofs.lean`) over `proofs/extracted/Text.lean`.
- `core/request`: worker request and model-loading protocol state machine. Checked with Quint and Veil (`specs/request_spec.qnt`) over `specs/extracted/request.qnt` and replayed natively with branch instrumentation (`replay/request`).

## Build outputs

All scratch files, verification outputs, traces, and coverage reports live outside the tracked tree under `$(bin/raven home --create)` (existing .raven links are supported) and `~/.builds/odin/` (via `scripts/odin-build.py`).

# Progress: `S13-evaluation-and-release-build`

Date: `2026-12-30` (lane `a`)

## What Was Built

1. **Full Design 16 Evaluation (`mise run eval`, `mise run eval:second`, `mise run eval:long`)**:
   - Extended `cmd/konbu-eval/context.odin` with:
     - `--second-model` mode evaluating `genmai-310M` against Design 16's second-model gates (`mozc >= 85%` gate, `>= 87%` target, context pairs, live vs classic equivalence, typing stability, zero invariant failures) while reporting latency and memory without applying default-model-only caps.
     - `--include-extra-sets` evaluating `names.tsv`, `mixed.tsv`, and `short.tsv` with the model and folding their invariant counts into the zero-failure gates.
     - `--measure-120ms` running 30 realistic live-typing requests from `eval/typing.tsv` paced at `120 ms` wall-clock intervals under the adapter's real `rank_deadline_ms` (`200 ms`) to measure Design 16's `>= 95%` deadline target for both models.
     - Fixed a false-positive dictionary-flicker bug in `observe_segs` (`cmd/konbu-eval/context.odin`) uncovered when running `genmai-310M`: `observe_segs` previously skipped doubled-consonant `っ` steps where `pending == "t"` (missing a model-driven boundary split `[11,15) -> [11,12)|[12,15)`) and did not check whether a span was present in the immediately preceding display (`prev_spans`), contrary to `design.md` §7.2 ("Only the last segment and changed boundaries take the dictionary's text").
   - Added `scripts/eval_all.py` and wired `[tasks.eval]`, `[tasks."eval:second"]`, and `[tasks."eval:long"]` in `mise.toml`: runs `dict`, `typing`, `context` (`genmai-90M` + extra sets + 120 ms spacing), `check` (`genmai-90M`), `second` (`genmai-310M` + extra sets + 120 ms spacing), `long` (`genmai-90M`), and `bin/Konbu.app/Contents/MacOS/konbu --self-test --bench`, merges every sub-report atomically into `.raven/eval/report.json`, enforces all 22 Design 16 gates, and lists all 26 targets as `met` or `missed` with date, load average, `ri_phys_footprint`, and RSS side-by-side.

2. **External Benchmarks Task (`mise run eval:external`)**:
   - Added pinned manifest `data/external_benchmarks.json` recording URL, revision, byte size, SHA-256, and licence for:
     - **AJIMEE-Bench** (`azooKey/AJIMEE-Bench`, rev `401666cd56d1a570c2021798b64b6da4396bfd45`, 200 rows, CC-BY-SA 3.0).
     - **KanaKanji-HardBench AFH-400 v3.3** (`fangquinlan/KanaKanji-HardBench`, rev `efc8e5e6497c5e28f151a8373b0fe5944432ee91`, 400 rows; no explicit `LICENSE` file in upstream repo at pinned revision, downloaded under `.raven` for local reporting only and never redistributed).
   - Added `cmd/konbu-eval/external.odin` (`konbu-eval external`) and `scripts/eval_external.py`: fetches missing files under `.raven/downloads/external/` via `/usr/bin/curl --proto =https -A curl/8`, checks size and SHA-256 on every run, scores exact NFC-normalized top-1 and 16-best for dictionary, `genmai-90M`, and `genmai-310M` (counting refused rows as wrong), and writes `.raven/eval/external/report.json`. Reporting only; no constant was chosen from these benchmarks.
   - Added offline unit tests in `tests/test_eval_external.py` and wired them into `test:product` in `mise.toml`.

3. **200,000-Key Controller Soak Test (`mise run soak`)**:
   - Added `app/konbu/soak.odin` and `--soak` / `--soak-keys` flags in `app/konbu/main.odin` (making `trigger_menu_tag` package-private in `app/konbu/selftest.odin`).
   - Exercises real `KonbuInputController` + `Fake_Client` + live `genmai-90M` Metal worker across `>= 200,000` keys with `Control+Backspace` undo + re-commit, real range checks (`Check_Selection` -> apply/revert/verify), mid-composition and inter-controller focus changes, and controller teardown/recreate cycles, verifying 0 lost text, 0 `path_ok` failures, and stable `ri_phys_footprint` across `20k..200k` checkpoints (`.raven/eval/soak.json`).

4. **Sanitizer Coverage & Release Build Guard (`mise run verify:sanitizers`)**:
   - Added `engine/asan_darwin_test.odin` and `panel/asan_darwin_test.odin` (gated by `#config(KONBU_ASAN_SHIM, false)` so importing packages such as `imk` do not collide with `worker/asan_darwin_test.odin`), enabled `"sanitizers": ["address"]` on `panel` in `scripts/packages.json` / `scripts/run_tests.py`, and added `[tasks."verify:sanitizers"]` in `mise.toml` covering `worker` (ASan + TSan), `engine` (ASan), `panel` (ASan), and `imk` (debug + ASan + release).
   - Added an explicit release-flag assertion in `scripts/bundle.py` guaranteeing `-o:speed` with bounds checks enabled (`-no-bounds-check` forbidden).

5. **Owner Documentation, Notices, and Measurements**:
   - Updated `README.md` with complete product overview, all 3 input styles, both `genmai` models (accurate Q6/Q8 note), all `mise` commands, doc links, and all 10 verified `core/` packages.
   - Updated `licenses/README.md` (matching `licenses/MODELS.md`'s local quantization/conversion notes) and `docs/install.md` (cross-referencing `docs/manual-check.md` and `docs/requirements-status.md`). Verified `docs/manual-check.md`, `licenses/MODELS.md`, and `design-docs/gekko-changes.md` match the code (`vendor/gekko` `git status` matches every documented file).
   - Created `docs/requirements-status.md` with a row for every requirement `R1`–`R10`, its proving commands, measured status, and what remains for the owner to confirm.
   - Appended full S13 results (`eval`, `soak`, `eval:external`, and uncached `coverage:full` with core line share `4,489/58,323 = 7.7%` and 10 largest non-core procedures) to `design-docs/measurements.md`.

## Commands Run and Results

| Command | Result | Key Figures / Evidence |
|---|---|---|
| `python3 -B tests/test_eval_external.py` | **PASS** | `3/3` offline unit tests passed (`0.001 s`) |
| `mise run verify:packages` | **PASS** | All package boundaries & 121 Darwin-import checks passed |
| `mise run verify:safety` | **PASS** | `170` files, `0` findings; strict `odin check` on all packages; safety examples `7/7` passed |
| `mise run verify:sanitizers` | **PASS** | `worker` ASan `15/15` + TSan `15/15`; `engine` ASan `78/78`; `panel` ASan `7/7`; `imk` debug/ASan/release `68/68` |
| `mise run verify:gekko` | **PASS** | `overlay`, `native_menu`, `popup` boundary/safety/oracle/unit tests passed |
| `mise run verify:ui` | **PASS** | `settings`, `model/fetch`, `app/konbu-ui` (`20/20`), `test_ui.py`, `test_model_fetch_lifecycle.py` passed |
| `mise run dict:build` | **PASS** | `.raven/konbu.dict` `22,151,168` B (`22.15 MB`), deterministic twice, `verify` & `check-source` (`1,281,963` entries, `2,672×2,672`) passed |
| `mise run model:fetch all` | **PASS** | `genmai-90M` `76,054,528` B (`148` tensors) and `genmai-310M` `336,232,448` B (`292` tensors) verified |
| `mise run bundle` && `mise run bundle:check` | **PASS** | `-o:speed` with bounds checks on, ad-hoc signed `bin/Konbu.app`; plist, localized `en`/`ja` `InfoPlist.strings`, notices, `codesign`, system-only `otool -L`, `konbu --self-test` (`selectors=12/12`, `typing=50/50`, `scenarios=28/28`, `panel=3/3`, `real_model=OK`), `--server-check PASS`, `konbu-ui --smoke` ok |
| `mise run eval` | **PASS** | All `22/22` Design 16 gates passed, `23/26` targets met (`.raven/eval/report.json`, load `11.52/7.69/8.36`): `mozc` dict `71.01%` / `90M` `88.93%` / `310M` `90.23%`; `context` test `90M` `82.84%` (`+38.81 pts`) / `310M` `83.58%` (`+39.55 pts`); `check` FA `0.540/1k` (`0` auto), planted `86.00%`, `2000` chars `2,328.15 ms`; `120 ms` spacing `100.00%` (`90M` & `310M`); `keys` blocked `300/300` (`p99 = 0.1445 ms`); `ri_phys_footprint` `8.55 MB` (`RSS 48.25 MB`) without model / `53.76 MB` (`peak 60.80 MB`, `RSS 52.43 MB`) with `90M` |
| `mise run soak` | **PASS** | `200,016` keys in `13.66 s` (`.raven/eval/soak.json`, load `11.66/8.07/8.46`), `259` undos, `17` checks (`17/17` findings), `690` focus changes, `10` controller recycles, `0` lost text, `0` `path_ok` failures; `ri_phys_footprint` `107.97 MB` at `20k` → `89.13 MB` at `200k` (`-18.84 MB`, `0.00 MB` peak growth above `20k`, RSS `83.20 MB`) |
| `mise run eval:external` | **PASS** | `.raven/eval/external/report.json` (load `9.90/8.18/8.47`, 0 refused): AJIMEE (200) top-1 dict `53.50%` / `90M` `93.50%` / `310M` `93.00%` (16-best `85.00%` / `96.50%` / `95.50%`); AFH-400 v3.3 (400) top-1 dict `25.00%` / `90M` `62.75%` / `310M` `67.00%` (16-best `91.50%` / `94.50%` / `94.25%`) |
| `python3 -B scripts/verification.py --alone --limit 3000 --reason "..." --input . --output .raven/coverage/report.json -- env PYTHONUNBUFFERED=1 mise run coverage:full` | **PASS** | **Hash**: `4faa3e442f2e3e8fd580d604dff4840eb68ee4eb93b62bafa36ff6b5132b6ae2`; **Log**: `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/4faa3e442f2e3e8fd580d604dff4840eb68ee4eb93b62bafa36ff6b5132b6ae2-1798606582632469000.log`; cold `--no-cache` finished in `2,459.20 s` (`40m 59.2s`, load `6.32/6.98/6.88`): `126/126` procedures (`100%` mapped, `0` exemptions), `160/160` items passed, `126/126` obligations, `lean_audit` ok (`14` modules, `7,327` decls, `0` problems), `40/40` actions, `324/324` branches, `369/370` mutants killed (`99.73%`), core line share `4,489/58,323` (`7.7%`). Note: an earlier `--limit 1200` attempt (`7c82024aa9f63dbbe7c37c9e14a1873b2b09912c702a4570a8062f07d27ec64a`) reached `no verdict` at `1200 s` during Step 7 (93/349 mutants done at `HEAVY_WORKERS=2`), supplying the empirical basis for `--limit 3000`. |

## Unverified / Deferred

- **Stage 4 integration**: full offline `mise run test` (specifically `tests/coverage_negative.py` and the full pooled unit-test sweep across unchanged packages; all changed packages `cmd/konbu-eval`, `app/konbu`, `engine`, `panel`, `worker`, `imk`, `app/konbu-ui`, `tests/test_eval_external.py`, `verify:packages`, `verify:safety`, `verify:sanitizers`, `verify:gekko`, `verify:ui`, `bundle:check`, `eval`, `soak`, `eval:external`, and uncached `coverage:full` were run in this slice). `model:parity all`, `model:conformance all`, and `model:bench all` were not re-run in S13 because model engine code and weights did not change.
- **Owner-only live macOS verification** (`docs/manual-check.md`): installing `bin/Konbu.app` into `~/Library/Input Methods/`, verifying ad-hoc signing and `IMKServer` activation after login, localized input source names in System Settings, live typing/undo/range-correction/panel overlay/secondary display/full-screen Spaces/secure input across TextEdit, Safari, Terminal, Password fields, and Word/Excel/PowerPoint, physical JIS/ANSI keyboard verification, and live HTTPS model downloads in `konbu-ui`.
- **Standalone `vendor/gekko` suite** (`design-docs/gekko-changes.md`): gekko's own `mise run check` / `verify:popup` / `test:release` inside a full gekko checkout with its nested Raven submodule before upstreaming.
- **Low-load target confirmation**: `default_model_req_p50` measured `8.220 ms` (target `<= 8.0 ms`) under machine load `11.52 / 7.69 / 8.36`; `design.md` §16 specifies judging targets under load `< 2`.

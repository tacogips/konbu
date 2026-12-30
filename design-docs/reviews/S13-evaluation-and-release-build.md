# Independent Implementation Review: S13-evaluation-and-release-build

Date: 2026-12-30  
Slice: `S13-evaluation-and-release-build` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S13-evaluation-and-release-build.md))  
Reviewed against: [requirements.md](../requirements.md) (`R1`–`R10`), [design.md](../design.md) (Sections 7.2, 11, 12, 15, 16, 17, 18, 19), [measurements.md](../measurements.md), [README.md](../../README.md), [docs/install.md](../../docs/install.md), [docs/manual-check.md](../../docs/manual-check.md), [docs/requirements-status.md](../../docs/requirements-status.md), [docs/settings.md](../../docs/settings.md), [docs/adapters.md](../../docs/adapters.md), [licenses/README.md](../../licenses/README.md), [licenses/MODELS.md](../../licenses/MODELS.md), [design-docs/gekko-changes.md](../gekko-changes.md), `.raven/workflow/verify.log`, `.raven/eval/{report,soak}.json`, `.raven/eval/external/report.json`, `.raven/coverage/report.json`, and the `scripts/verification.py` evidence record under `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 2 low findings.

---

## Acceptance Check

1. **`mise run eval` runs all sets for dictionary, default model, second model, and `konbu --self-test --bench`, merges into `.raven/eval/report.json`, passes every Design 16 gate, lists every target as `met`/`missed` with load average and date, and prints `ri_phys_footprint` next to RSS**: **Met.**
   - [scripts/eval_all.py](../../scripts/eval_all.py) and `[tasks.eval]` in [mise.toml](../../mise.toml#L162-L168) run all 7 real evaluation steps (`dict`, `typing`, `context` on `genmai-90M` with `--include-extra-sets --measure-120ms`, `check` on `genmai-90M`, `context --second-model` on `genmai-310M` with `--include-extra-sets --measure-120ms`, `long` on `genmai-90M`, and `bin/Konbu.app/Contents/MacOS/konbu --self-test --bench`), merge them atomically into `.raven/eval/report.json`, enforce all 22 Design 16 gates (`all_passed: true`), and report all 26 targets as `met` or `missed` alongside date (local + UTC), load average, `ri_phys_footprint`, and RSS.
   - Verified in `.raven/workflow/verify.log` (exit `0`, `22/22` gates PASS, `23/26` targets met, `3` missed honestly reported: `mozc_dict_top1 = 71.01%`, `default_model_broken_dict = 5.50%`, `default_model_req_p50 = 8.082 ms` under load `2.34/3.62/5.26`).
   - Audited the `observe_segs` fix in [cmd/konbu-eval/context.odin:955-1091](../../cmd/konbu-eval/context.odin#L955-L1091): calling `observe_segs` on `step.pending == "" || step.effect.convert` observes *more* steps (catching doubled-consonant `っ` segment splits), and checking `in_prev_disp` before flagging a dictionary flicker enforces [design.md](../design.md) §7.2 ("Only the last segment and changed boundaries take the dictionary's text") without weakening `model_bounces` or `settled_changes`.

2. **`mise run coverage:full` runs without cache and passes; report with share of core lines copied to `design-docs/measurements.md` (also satisfies Acceptance #7)**: **Met.**
   - Verified `.raven/coverage/report.json` (`no_cache: true`, `passed: true`, `failures: []`, `0` reused entries anywhere in `report.json`, `elapsed_seconds: 2459.2`, `core_lines: 4489`, `product_lines: 58323`, `core_share_pct: 7.7%`) and verified the `scripts/verification.py` evidence record (`hash = 4faa3e442f2e3e8fd580d604dff4840eb68ee4eb93b62bafa36ff6b5132b6ae2`, `exit = 0`, log `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/4faa3e442f2e3e8fd580d604dff4840eb68ee4eb93b62bafa36ff6b5132b6ae2-1798606582632469000.log`).
   - Fingerprint check confirms `.raven/coverage/report.json` matches the recorded output SHA-256 (`aed318e8f6c34de009abae505dfb9c693b6c46dbd638fc006f0593571aeedf2c`) and the only file changed after the run is prose ([docs/requirements-status.md](../../docs/requirements-status.md)); zero Odin sources, Lean proofs, Quint specs, replay runners, or coverage configs changed afterward (per `AGENTS.md`, prose-only edits require no repeat).
   - Confirmed [design-docs/measurements.md](../measurements.md#L857-L890) accurately records the uncached runtime (`2,459.20 s`), phase breakdown, summary counts, per-package table, core line share (`4,489 / 58,323 = 7.7%`), and all 10 largest non-core procedures matching `.raven/coverage/report.json`.

3. **200,000-key soak test with model, undo, checks, and focus changes in `--self-test`; footprint does not grow after first 20,000 keys and no text is lost**: **Met.**
   - [app/konbu/soak.odin](../../app/konbu/soak.odin) and [app/konbu/main.odin](../../app/konbu/main.odin) implement `--self-test --soak --soak-keys 200000` wired via `[tasks.soak]` in [mise.toml](../../mise.toml#L178-L189).
   - Exercises real `KonbuInputController` + `Fake_Client` + live `genmai-90M` Metal worker across `200,016` keys (`5,147` sentences), `259` `Control+Backspace` undos + re-commits, `17` range checks (`17/17` with findings, apply `'a'`, revert `'z'`, exact document restoration check), `690` focus changes (mid-composition and between two controllers), and `10` controller teardown/recreate cycles, with `0` `path_ok` failures and `0` `lost_text_events`.
   - Verified `.raven/workflow/verify.log` and `.raven/eval/soak.json`: `ri_phys_footprint` drops from `99.83 MB` at `20,020` keys to `89.75 MB` at `200,016` keys (`-10.08 MB`, peak `+2.51 MB`, steady RSS `81.74 MB`). Memory cleanup in `soak.odin` (autorelease pools per sentence/checkpoint, cloned snapshot frees, controller teardown) has no leaks or dangling references. (See Low Finding #2 regarding strengthening the mid-focus/commit lost-text check.)

4. **Sanitizer runs cover `worker`, `engine`, `imk`, and `panel`; release build uses `-o:speed` with bounds checks on and passes `bundle:check`**: **Met.**
   - Added [engine/asan_darwin_test.odin](../../engine/asan_darwin_test.odin) and [panel/asan_darwin_test.odin](../../panel/asan_darwin_test.odin) gated by `#config(KONBU_ASAN_SHIM, false)` so importing packages (`imk`) do not collide with [worker/asan_darwin_test.odin](../../worker/asan_darwin_test.odin), enabled `"sanitizers": ["address"]` on `panel` in [scripts/packages.json](../../scripts/packages.json#L68-L73) / [scripts/run_tests.py](../../scripts/run_tests.py#L214-L217), and added `[tasks."verify:sanitizers"]` in [mise.toml](../../mise.toml#L191-L216).
   - Independently executed `mise run verify:sanitizers` during this review: `worker` ASan (`15/15`), `worker` TSan (`15/15`), `engine` ASan (`78/78`, including `random_100k_keys`), `panel` ASan (`7/7`), and `imk` debug + ASan + release (`68/68` each) all passed.
   - [scripts/bundle.py:165-167](../../scripts/bundle.py#L165-L167) explicitly enforces `"-o:speed" in flags` and `"-no-bounds-check" not in flags` on `odin_flags.base_flags(release=True)`. `mise run bundle` and `mise run bundle:check` passed in `.raven/workflow/verify.log`.

5. **`README.md` describes konbu (not starter); `docs/install.md`, `docs/manual-check.md`, notices, and `design-docs/gekko-changes.md` match the code**: **Met.**
   - Audited [README.md](../../README.md), [docs/install.md](../../docs/install.md), [docs/manual-check.md](../../docs/manual-check.md), [licenses/README.md](../../licenses/README.md), [licenses/MODELS.md](../../licenses/MODELS.md), and [design-docs/gekko-changes.md](../gekko-changes.md).
   - Confirmed `git -C vendor/gekko status --porcelain` matches every file listed in [design-docs/gekko-changes.md](../gekko-changes.md) 1-for-1 (`overlay/`, `native_menu/`, `popup/{list.odin,list_test.odin,check.py,design.md}`, `window/{appkit,backend,fake,session,types,window_test}.odin`), and `licenses/MODELS.md` / `licenses/README.md` match `scripts/bundle.py` and `models/models.json`.

6. **Every requirement `R1`–`R10` has a line in `docs/requirements-status.md` with proving commands and owner-confirmation items**: **Met.**
   - [docs/requirements-status.md](../../docs/requirements-status.md) has a dedicated row for each of `R1` through `R10` with concrete `mise` proving commands, automated status, and explicit owner-only checks referencing `docs/manual-check.md`.

7. **Complete uncached `mise run coverage --no-cache` passes on final state with time and figures in `design-docs/measurements.md`**: **Met** (verified under Acceptance #2 above).

8. **External benchmarks task fetches AJIMEE-Bench (200) and KanaKanji-HardBench AFH-400 v3.3 (400) under `.raven` with URL, revision, SHA-256, and licence, reports exact top-1, 16-best, and latency for dictionary, `genmai-90M`, and `genmai-310M`, counts refused rows as wrong, and chooses no constant from them**: **Met.**
   - Verified [data/external_benchmarks.json](../../data/external_benchmarks.json), [scripts/eval_external.py](../../scripts/eval_external.py), [cmd/konbu-eval/external.odin](../../cmd/konbu-eval/external.odin), [tests/test_eval_external.py](../../tests/test_eval_external.py), `[tasks."eval:external"]` in [mise.toml](../../mise.toml#L170-L176), `.raven/eval/external/report.json`, and [design-docs/measurements.md](../measurements.md#L834-L855).
   - Downloads use `/usr/bin/curl --proto =https -A curl/8` (no user/project detail) into `.raven/downloads/external/`, check size and SHA-256 on every run (re-verified via `python3 -B scripts/eval_external.py --fetch-only`), score NFC-normalized top-1 and 16-best while counting refused rows as wrong (`3/3` unit tests passed in `tests/test_eval_external.py`), and tune zero constants from these datasets.

---

## Findings

No high or medium findings. Two low (non-blocking) findings are recorded below:

### Low 1 — `--second-model` stdout summary prints default-model gate/target labels
- **Severity**: Low
- **Location**: [cmd/konbu-eval/context.odin:2033](../../cmd/konbu-eval/context.odin#L2033), [cmd/konbu-eval/context.odin:2063-2070](../../cmd/konbu-eval/context.odin#L2063-L2070)
- **Evidence**: When running `konbu-eval context --second-model` (`genmai-310M`), `.raven/workflow/verify.log:127-135` prints:
  - `mozc (307 rows): ... [gate >=79%: PASS; target >=82%: met]` (instead of `>=85%` / `>=87%`), and
  - `timing requests ... (gate<=20ms: FAIL; target<=8ms: missed)` and `timing ranking_ops ... (gate<=20ms: FAIL)` even though `all_gates_pass` is `true` and the JSON report (`second.json`) + `scripts/eval_all.py` correctly apply the Design 16 second-model gates (`mozc_second_top1_ge_85` / `>= 87%`, without default-model latency caps).
- **Required / Suggested Change**: Branch the stdout format strings on `second_model` so `--second-model` prints `gate >=85%` / `target >=87%` and prints latency/footprint as reported-only (without `FAIL` labels) to match the JSON gates.

### Low 2 — Soak test lost-text assertion after `mid_focus` compares against pre-sentence length
- **Severity**: Low
- **Location**: [app/konbu/soak.odin:206-244](../../app/konbu/soak.odin#L206-L244)
- **Evidence**: On `mid_focus` iterations (`sentences_typed % 23 == 0`), `controller_deactivate` commits the first half and checks `len(imk.fake_client_text(active_fc)) <= before_len`. After `controller_activate` and typing the second half + `Enter`, line 221 again checks `len(after_text) <= before_len || !strings.has_prefix(after_text, before_snap)` rather than checking against the post-`deactivate` length (`mid_len`). If the second half after `activate` were dropped, `len(after_text) > before_len` would still hold. Likewise, regular and undo re-commit assertions check `marked_len_u16 == 0`, `before_snap` prefix preservation, `len > before_len`, and `total_path_ok_failures == 0` rather than exact committed reading/character completeness. (Exact per-key reading and sentence preservation remain verified by `eval:typing`'s 100k fuzz and `konbu --self-test`'s `50/50` `typing.tsv` + `28/28` scenarios.)
- **Required / Suggested Change**: Capture `mid_len` (and snapshot) right after `mid_focus` `deactivate` so the post-`Enter` check requires `len(after_text) > mid_len`, and verify non-`mid_focus` commits preserve expected sentence-end / reading length.

---

## Author Logs & Independent Focused Verification

- **Author `.raven/workflow/verify.log`** (`2026-12-30 14:39–14:44 JST`): all 8 gate commands exited `0`:
  - `mise run dict:build` (`8.34 s`, `22,151,168 B`, deterministic twice, `verify` & `check-source` ok)
  - `mise run model:fetch all` (`995.9 ms`, `genmai-90M` & `genmai-310M` verified)
  - `mise run eval` (`217.24 s`, `22/22` gates PASS, `23/26` targets met, `.raven/eval/report.json`)
  - `mise run soak` (`30.70 s`, `200,016` keys, `0` lost, `0` `path_ok` failures, `99.83 MB -> 89.75 MB`, `.raven/eval/soak.json`)
  - `mise run verify:gekko` (`3.04 s`, all checks & `overlay`/`native_menu`/`popup`/`consumer` tests PASS)
  - `mise run verify:ui` (`4.08 s`, `settings`, `model/fetch`, `app/konbu-ui` `20/20`, `test_ui.py`, `test_model_fetch_lifecycle.py` PASS)
  - `mise run bundle` (`17.52 s`) & `mise run bundle:check` (`3.41 s`, `selectors=12/12`, `typing=50/50`, `scenarios=28/28`, `panel=3/3`, `real_model=OK`, `--server-check`, `konbu-ui --smoke` PASS)
- **Author uncached `coverage:full` evidence**:
  - Hash `4faa3e442f2e3e8fd580d604dff4840eb68ee4eb93b62bafa36ff6b5132b6ae2`, log `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/4faa3e442f2e3e8fd580d604dff4840eb68ee4eb93b62bafa36ff6b5132b6ae2-1798606582632469000.log`, `result = passed`, `exit = 0`, `2,459.48 s`, output `.raven/coverage/report.json` SHA-256 intact, only prose `docs/requirements-status.md` modified afterward.
- **Independent focused checks run in review** (covering S13 changes and checks omitted from `verify.log`; full `mise run test` was NOT run):
  - `python3 -B tests/test_eval_external.py`: **PASS** (`3/3`)
  - `python3 -B scripts/eval_external.py --fetch-only`: **PASS** (all 6 pinned files verified against SHA-256)
  - `mise run verify:packages`: **PASS** (`121` production files)
  - `mise run verify:safety`: **PASS** (`170` files, `0` findings; strict `odin check` on all packages; safety examples `7/7`)
  - `mise run verify:sanitizers`: **PASS** (`worker` ASan `15/15` + TSan `15/15`, `engine` ASan `78/78`, `panel` ASan `7/7`, `imk` debug/ASan/release `68/68`)
  - `python3 -B scripts/run_tests.py --check-only`: **PASS** (`28` test packages across `13` groups)
  - `python3 -B scripts/odin-build.py test cmd/konbu-eval $(python3 -B scripts/odin_flags.py test)`: **PASS** (`12/12` tests, `0` memory errors)

---

## Formal Coverage Assessment

- **Scope impact**: `S13-evaluation-and-release-build` did not modify any files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` (`coverage/thresholds.json` and `coverage/map.json` untouched; no new core procedures or exemptions added).
- **Lean** (cold uncached `mise run coverage:full`, log `4faa3e442f2e3e8fd580d604dff4840eb68ee4eb93b62bafa36ff6b5132b6ae2-1798606582632469000.log`, `.raven/coverage/report.json`):
  - All 7 Lean-verified core packages (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`, `core/verify`): `82/82` procedures mapped (`0` exemptions), `111/111` functional theorems passed, `82/82` `no_fault` obligations proved with witnesses, `lean_audit` ok (`14` modules, `7,327` declarations, `0` problems), `238/238` (`100%`) mutants killed, `0` cached/reused entries.
- **Quint & Native Replay** (same uncached `coverage:full` run):
  - All 3 Quint-verified core packages (`core/compose`, `core/fix`, `core/request`): `44/44` procedures mapped (`0` exemptions), `40/40` (`100%`) model actions reached, `324/324` (`100%`) instrumented branches reached in native Odin replay (`replay/{compose,fix,request}`), `32/32` witnesses violated as expected, `44/44` fault probes violated `safe`, `131/132` mutants killed (`1` survivor in `core/fix`, `100%` of procedures with at least one killed mutant), `0` cached/reused entries.
- **Overall assessment**: Uncached full coverage passed cleanly (`126/126` core procedures mapped, `0` exemptions, `160/160` mapped items passed, `126/126` obligations, `369/370 = 99.73%` mutants killed, core line share `4,489 / 58,323 = 7.7%`). Extraction freshness, non-vacuous theorems/invariants, native replay, and mutation killing are intact with zero weakened thresholds.

### Deferred Integration Checks

Per `AGENTS.md`, `.raven/workflow/current.json`, and `.raven/workflow/verify.log`, the following remain deferred to Stage 4 integration / owner confirmation:
- Full offline `mise run test` (complete pooled unit-test sweep across unchanged packages and the 16-case `tests/coverage_negative.py` suite; all changed packages and sanitizers were verified directly in S13/review).
- `mise run model:parity all`, `mise run model:conformance all`, and `mise run model:bench all` (unchanged model engine and weights since G4/S08c).
- Standalone `vendor/gekko` suite (`mise run check` / `verify:popup` / `test:release` in a full gekko checkout with its nested Raven submodule before upstreaming).
- Low-load target re-measurement (`load < 2` per `design.md` §16) for `default_model_req_p50` (`8.082 ms` at load `2.34` vs `<= 8.0 ms` target).
- Owner-only live macOS verification checklist in [docs/manual-check.md](../../docs/manual-check.md).

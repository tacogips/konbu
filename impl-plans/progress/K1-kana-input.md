# Progress: K1-kana-input — Direct kana typing (JIS) next to romaji, proved in core

Date: 2026-12-29  
Slice: `K1-kana-input` ([slices.json](../slices.json))

## What Was Built

Reviewed the existing unreviewed kana typing code (`imk/kana_key_darwin.odin`, `engine/session_voicing.odin`, `imk/key_darwin.odin`, `imk/controller_darwin.odin`, `app/bundle/Info.plist`), moved its pure decisions into `core/kana` and `core/compose` with Lean 4 proofs, Quint model checking, native replay, and coverage mapping, added an exhaustive verification over the shipped Mozc romaji rule table, and repaired state-handling bugs across `engine` and `imk`.

### 1. Pure JIS key table and voicing in `core/kana` + Lean 4 proofs
- Added [core/kana/jis.odin](../../core/kana/jis.odin) with three `@(raven_checked)` procedures and deleted `imk/kana_key_darwin.odin`:
  - `jis_kana_lookup(key_code: u16, shifted: bool) -> u32`: bounds-checked `[96]u32` tables (`JIS_KEY_TABLE_LEN :: 96`, `0x00..=0x5F`) matching JIS X 6002:1980 and Mozc `src/data/preedit/mac-kana.tsv` (rev `83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb`), adding 6 bindings missing from the prior `imk` table (`0x32` Grave → `ろ`, `Shift+0x1B` Minus → `ー`, `Shift+0x18` Equal → `ゑ`, `Shift+0x27` Quote → `ヶ`, `Shift+0x09` V → `ゐ`, `0x5F` JIS KeypadComma → `、`) so ordinary Japanese is fully typeable on both JIS and ANSI keyboards.
  - `jis_number_key(key_code: u16) -> u8`: maps macOS number-row `1`..`9` (`0x12..0x19`) to `1..9` and everything else to `0`.
  - `apply_voicing(base: u32, mark: u32) -> u32`: maps exactly the 21 dakuten hiragana bases (`う`, `か..こ`, `さ..そ`, `た..と`, `は..ほ`) with `KANA_DAKUTEN` (`゛`) and the 5 handakuten bases (`は..ほ`) with `KANA_HANDAKUTEN` (`゜`) to their precomposed codepoints, leaving all other codepoints unchanged.
- Regenerated [proofs/extracted/Kana.lean](../../proofs/extracted/Kana.lean) via `raven-ir extract-lean --fragment=advanced core/kana`.
- Extended [proofs/KanaProofs.lean](../../proofs/KanaProofs.lean) with independent specifications and proofs:
  - `jis_kana_lookup_spec`, `jis_kana_lookup_ok` (unconditional fault freedom), `jis_kana_ordinary_japanese_typeable`, `jis_kana_ansi_typeable` (without `0x5D`/`0x5E`/`0x5F`), `jis_kana_voiced_typeable`.
  - `jis_number_key_spec`, `jis_number_key_ok`.
  - `apply_voicing_spec`, `apply_voicing_ok` (unconditional fault freedom), `apply_voicing_len_preserved` (UTF-8 byte length and UTF-16 code-unit length invariant), `apply_voicing_exact_domain`.
- Added exhaustive unit tests in [core/kana/kana_test.odin](../../core/kana/kana_test.odin): `test_jis_kana_table_against_mozc_mac_kana` (all 128 key codes shifted/unshifted against Mozc `mac-kana.tsv` and ANSI fallback) and `test_apply_voicing_exhaustive` (all 65,536 BMP codepoints × `゛`/`゜`/non-mark).

### 2. Verified `replace_last` transition in `core/compose` + Quint model & replay
- Added `@(raven_checked) replace_last(s: ^Compose) -> Effect` in [core/compose/compose.odin](../../core/compose/compose.odin): replaces the last editable unsettled kana in place in `.Edit` (`s.settled < s.reading`), advancing `gen` (wrapping `MAX_GEN` → `1`), clearing `escaped`/`refined`/`held`/`has_result`, returning `Effect{keep = s.reading, convert = s.live && s.reading >= 2, request = s.reading >= 2, accepted = true, cancel = true}`, and passing through in secure mode.
- Added unit test `test_replace_last` in [core/compose/compose_test.odin](../../core/compose/compose_test.odin).
- Regenerated [specs/extracted/compose.qnt](../../specs/extracted/compose.qnt) and extended [specs/compose_spec.qnt](../../specs/compose_spec.qnt) with `ReplaceLast`, `do_replace_last`, `classic_quiet` and `transition_contract` clauses, `replace_last_witness`, and `replace_last_traceTest`.
- Updated [replay/compose/main.odin](../../replay/compose/main.odin) and regenerated [replay/compose/compose_types.gen.odin](../../replay/compose/compose_types.gen.odin) and [replay/compose/compose_adapter.gen.odin](../../replay/compose/compose_adapter.gen.odin).
- Mapped `kana.jis_kana_lookup`, `kana.jis_number_key`, `kana.apply_voicing`, `compose.replace_last`, `do_replace_last`, and `replace_last_witness` in [coverage/map.json](../../coverage/map.json).

### 3. Exhaustive shipped romaji rule table verification
- Added `verify_romaji_table(rules: []kana.Rule, pool: []u8) -> (ok: bool, reason: string)` in [engine/fallback_romaji.odin](../../engine/fallback_romaji.odin) verifying every precondition assumed by `proofs/KanaProofs.lean` (`ValidRules`, byte ranges, UTF-8 validity, output bounds, no conflicting duplicate inputs, every rule reachable via `kana.step`/`kana.flush`, and complete typeability of all 46 gojuon, 21 voiced, 5 half-voiced, small kana, 33 contracted youon forms, and punctuation/marks).
- Added `test_k1_shipped_romaji_table_exhaustive` in [engine/session_test.odin](../../engine/session_test.odin) (running in `mise run test`) covering both the shipped 323-rule Mozc table and 8 intentional rule-breakage mutations that must fail.
- Wired `engine.verify_romaji_table` into [cmd/konbu-eval/typing.odin](../../cmd/konbu-eval/typing.odin) (`mise run eval:typing`).

### 4. Engine and IMK repairs for Kana mode
- Repaired [engine/session_voicing.odin](../../engine/session_voicing.odin):
  - Routes voicing through `kana.apply_voicing` and `compose.replace_last` (replacing the unmodeled `erase` + `type_kana` + manual `eff.cancel` sequence).
  - Resets the incremental lattice (`reset(s.eng)`) after mutating `s.reading_buf` in place so stale lattice columns are never reused.
  - Preserves `prev_segs` and `settled_segs` in live mode and adds full state rollback on OOM (`run_conversion` failure or raw/classic allocation failure).
  - Standalone/inapplicable `゛`/`゜` (empty, non-`Edit`, after settled kana, or after non-voicable base) falls through as literal `゛`/`゜`.
- Repaired [engine/session_keys.odin](../../engine/session_keys.odin): direct non-ASCII `、` and `。` now honor `s.punctuation` (`apply_punctuation_to_emit`) identically to romaji output.
- Repaired [imk/key_darwin.odin](../../imk/key_darwin.odin) and [imk/controller_darwin.odin](../../imk/controller_darwin.odin):
  - Uses `core/kana.jis_kana_lookup` and `core/kana.jis_number_key` (adding `"core/kana"` to `imk`'s `require` list in [scripts/packages.json](../../scripts/packages.json)).
  - While in `Choose` mode, unshifted number-row keys `1`..`9` continue selecting candidates `1`..`9` instead of typing `ぬ`..`よ` (while Shift+key and other kana keys commit and begin a new composition).
  - While the range-correction findings panel is `Showing`, unshifted `a` and `z` keep their apply-all and revert shortcuts in Kana mode.
  - Preserves `Command`/`Control` commit-and-pass, `Option` JIS bypass (with dead keys passing through), and `Caps Lock` compatibility.
- Added comprehensive tests:
  - `test_k1_direct_kana_voicing_and_punctuation` in [engine/session_test.odin](../../engine/session_test.odin) (live on/off, late/stale model scores, settled prefix, punctuation styles, reading cap 48, OOM rollback, standalone voicing, learning-free commit reading `が` not `か゛`).
  - `test_k1_kana_mode_full_matrix` in [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin) (candidate digit selection vs Shift+3, ANSI `0x32`/`Shift+0x1B`, Caps Lock/Command/Control/Option, voiced undo restoring precomposed `が`, mid-composition Romaji↔Kana↔Roman switches, secure input, range-correction `a`/`z` shortcuts).

### 5. Documentation
- Updated [design-docs/design.md](../../design-docs/design.md) (sections 3, 5.1, 5.4, 7.1, 12, 15.4) documenting JIS direct kana mode, ANSI fallback, voicing and standalone mark semantics, candidate/range-check/modifier handling, and plainly separating what is proved in Lean 4, model checked in Quint, exhaustively checked in tests, tested only, and assumed.
- Updated [docs/manual-check.md](../../docs/manual-check.md) with manual verification steps for Direct Kana Typing (JIS).

## Commands Run and Results

| Command | Result | Key Evidence |
|---|---|---|
| `mise exec -- ./bin/raven-ir check-lean --fragment=advanced core/kana proofs/extracted/Kana.lean` | PASS (exit 0) | `ok proofs/extracted/Kana.lean is the Lean extraction of core/kana` |
| `RAVEN_LEAN_SRC=. RAVEN_LEAN_OLEAN=.raven/k1_lean mise exec -- ./bin/raven-lean olean proofs/KanaProofs.lean` | PASS (exit 0) | `definition audit ok: ./proofs/extracted/Kana.lean (376 decls)` and `./proofs/KanaProofs.lean (334 decls)`, only `propext`/`Classical.choice`/`Quot.sound` |
| Focused Lean theorem + axiom + `no_fault` check (`scripts/coverage.py` `generate_lean_checker` on `proofs.KanaProofs`) | PASS (exit 0) | 8/8 `core/kana` procs, 16/16 theorems OK, 8/8 `no_fault` obligations OK, 0 audit problems (710 declarations) |
| `mise exec -- ./bin/raven-ir check-quint --fragment=advanced core/compose specs/extracted/compose.qnt` | PASS (exit 0) | `ok specs/extracted/compose.qnt is the extraction of core/compose` |
| `mise exec -- ./bin/raven-quint check specs/compose_spec.qnt` | PASS (exit 0) | Typecheck clean |
| `mise exec -- ./bin/raven-quint check-codegen replay/compose/raven.model.json` | PASS (exit 0) | `codegen: 2 files up to date` |
| `mise exec -- quint test --main=compose_spec specs/compose_spec.qnt` | PASS (exit 0) | 3/3 traceTests passing (`classic_after_space`, `round2_fail`, `replace_last`) |
| Focused `core/compose` 300-trace instrumented replay + all 14 witnesses + `replace_last` fault probe | PASS (exit 0) | Replayed 300 traces (0 leaks/bad frees), 19/19 actions (100%), 138/138 branches (100%), all 14/14 witnesses violated/reached, `replace_last` fault probe violated `safe` |
| `timeout -k 5 900 mise exec -- ./bin/raven-quint verify specs/compose_spec.qnt --main compose_spec --invariant safe --max-steps 4` | PASS (exit 0, 852.60s under load 20.0–46.7) | Apalache depth 4 (`NoError`, `[ok] No violation found`, 19 transitions, 28 VCs) |
| `timeout -k 5 900 mise run verify:packages` | PASS (exit 0) | 130 Darwin production files checked, 0 forbidden imports |
| `timeout -k 5 900 mise run verify:safety` | PASS (exit 0) | `odin safety: 177 files, 0 findings`, 6/6 checker tests, 7/7 safety examples |
| `timeout -k 5 900 mise run eval:typing` | PASS (exit 0) | `romaji table: 323/323 rules passed, edge_cases=true`, `eval/typing.tsv: 50/50 exact`, `fuzz 100k passed=true` |
| `timeout -k 5 900 mise run bundle` | PASS (exit 0) | Built & ad-hoc signed `bin/Konbu.app` (`konbu`, `konbu-ui`, `konbu-model`) |
| `timeout -k 5 900 mise run bundle:check` | PASS (exit 0) | Plist (all 3 input modes), notices, signature, system-only linkage, `konbu --self-test PASS`, `konbu-ui smoke ok` |
| `timeout -k 5 600 mise run test` | PASS (exit 0, 549.82s) | All offline suites: `core/kana` 8/8, `core/compose` 5/5, `engine` (incl. `test_k1_shipped_romaji_table_exhaustive` + `test_k1_direct_kana_voicing_and_punctuation`), `imk` 65/65 (debug + ASan + release, 0 leaks, 0 ASan errors), `worker` 13/13 (plain + ASan + TSan), `panel` 7/7, `konbu-ui` 18/18, `test_ui.py`, `test_packages.py` 6/6, `test_model_fetch_lifecycle.py`, `coverage_negative.py` 30/30 |

## Unverified

- Full `mise run coverage` was not run in this step per `.raven/workflow/current.json` (the workflow runs it immediately after this step; changed packages `core/kana` and `core/compose` were verified directly with focused Lean, Quint, Apalache, replay, branch, witness, and fault-probe checks).
- Live macOS `IMKServer` registration, hardware JIS/ANSI keyboard delivery, and third-party macOS application behavior remain unverified until the owner installs `bin/Konbu.app` per `docs/install.md` and completes `docs/manual-check.md`.

### Time of the compose model check (changed by the workflow owner, 2026-12-29)

- With `ReplaceLast` the Apalache check of `safe` took 852 s, close to its 900 s limit, and `mise run coverage` hit 1200 s. `specs/compose_spec.qnt` now names four parts of `safe` (`safe_contract`, `safe_text`, `safe_scores`, `safe_state`), `coverage/map.json` lists them, and `scripts/coverage.py` runs the checks of one package side by side (at most 4). The 15 properties, the depth and the limits are unchanged.
- `invariant_parts_problem` fails the run unless `safe` is exactly the conjunction of the listed parts, for each module and initial state (`test_30` in `tests/coverage_negative.py`; a failing check beside a good one is covered in `test_23`).
- A mutant that simulation does not catch goes through the same four checks. They ran one after another there (over 14 min for the equivalent mutant `compose.erase:111`, so it never finished within 1200 s); they now run side by side, with at most 4 checks at a time over all mutants.

## Retry 1 Fixes & Verification (2026-12-29)

### Root causes fixed
1. **`engine.test_rank_two_round_success_fallback_and_deadline` failure under heavy load ([verify.log](../../.raven/workflow/verify.log))**: case 3 tested dropping round 2 when `< 25 ms` remained after round 1 (`ROUND2_MIN_REMAINING_MS = 25`), but set `sleep_round1_ms = 5` with `deadline_ms = 20`. Under machine load average 76, `time.sleep(5ms)` voluntarily yielded and woke up past the 20 ms total deadline, causing `rank_two_round` to classify round 1 itself as `.Deadline`. Removed the unnecessary round-1 sleep in case 3 of [engine/model_rank_test.odin](../../engine/model_rank_test.odin) and set `deadline_ms = ROUND2_MIN_REMAINING_MS - 1` (24 ms), exercising the exact `< 25 ms` boundary with every assertion unchanged.
2. **Stale `replay/compose` generated files after `specs/compose_spec.qnt` split**: the workflow owner's split of `safe` in `specs/compose_spec.qnt` made `replay/compose/compose_types.gen.odin` and `replay/compose/compose_adapter.gen.odin` fail `raven-quint check-codegen`. Regenerated both files with `mise exec -- ./bin/raven-quint codegen replay/compose/raven.model.json` and verified `check-codegen`, `odin check replay/compose`, and `quint test`.

### Retry 1 commands run and results

| Command | Result | Key Evidence |
|---|---|---|
| `mise exec -- ./bin/raven-ir check-lean --fragment=advanced core/kana proofs/extracted/Kana.lean` | PASS (exit 0) | `ok proofs/extracted/Kana.lean is the Lean extraction of core/kana` |
| `mise exec -- ./bin/raven-ir check-quint --fragment=advanced core/compose specs/extracted/compose.qnt` | PASS (exit 0) | `ok specs/extracted/compose.qnt is the extraction of core/compose` |
| `mise exec -- ./bin/raven-quint check specs/compose_spec.qnt` | PASS (exit 0) | Clean typecheck |
| `mise exec -- ./bin/raven-quint check-codegen replay/compose/raven.model.json` | PASS (exit 0) | `codegen: 2 files up to date` after regenerating `compose_types.gen.odin` and `compose_adapter.gen.odin` |
| `mise exec -- quint test --main=compose_spec specs/compose_spec.qnt` | PASS (exit 0) | 3/3 traceTests passing (`classic_after_space`, `round2_fail`, `replace_last`) |
| `odin check replay/compose` (with `scripts/odin_flags.py check`) | PASS (exit 0) | Clean check on regenerated replay adapter |
| `timeout -k 5 900 mise run bundle` | PASS (exit 0, 331.75s) | Built & ad-hoc signed `bin/Konbu.app` (`konbu`, `konbu-ui`, `konbu-model`) |
| `timeout -k 5 900 mise run bundle:check` | PASS (exit 0, 3.47s) | Plist (all 3 input modes), notices, signature, system-only linkage, `konbu --self-test PASS`, `konbu-ui smoke ok` |
| `timeout -k 5 600 mise run test` (log: `.raven/workflow/k1-retry-test.log`) | PASS (exit 0, 435.25s) | `verify:packages` (147 Darwin files), `verify:safety` (196 files, 0 findings), all pooled/serial Odin groups (incl. `engine` 156/156, `imk` 65/65 debug+asan+release, `worker` 13/13 plain+asan+tsan, `panel` 7/7, `konbu-ui` 18/18), `test_ui.py`, `test_model_fetch_lifecycle.py`, `coverage_negative.py` 31/31 (0 failed) |

## Retry 2 Merge Resolution & Verification (2026-12-30)

### Merge conflicts resolved (keeping the meaning of both sides)
Resolved all four merge-conflicted files listed in `.raven/workflow/verify.log` (no `.main-version` files were present; all conflict markers removed):
1. **[engine/session_voicing.odin](../../engine/session_voicing.odin)**: kept `main`'s `encode_direct_char` (applying `s.punctuation` only when `key.jis_kana` is true, guarding `n > 0`) together with the lane's proved `apply_kana_voicing` (`core/kana.apply_voicing` + `core/compose.replace_last`, lattice reset, OOM rollback).
2. **[engine/session_keys.odin](../../engine/session_keys.odin)**: guarded JIS voicing with `key.jis_kana && (key.r == rune(kana.KANA_DAKUTEN) || key.r == rune(kana.KANA_HANDAKUTEN))`, used `encode_direct_char(key, s.punctuation)` on both direct-character paths, and removed the duplicate unconditional `apply_punctuation_to_emit` call left in the sentence-end commit branch.
3. **[imk/controller_darwin.odin](../../imk/controller_darwin.odin)**: switched from the removed `current.kana_mode` boolean to `main`'s `current.input_mode == .Kana` enum while preserving both `choose_digits` (`current.has_sess && current.sess.comp.mode == .Choose && !fix_is_open(current)`) and `fix_showing` (`current.fix_state.sm.phase == .Showing`) so `a`/`z` keep their findings shortcuts while other keys dismissing a findings/notice panel still translate as JIS kana.
4. **[imk/key_darwin.odin](../../imk/key_darwin.odin)**: kept `main`'s event-boundary validation (`characters` / NFC check before physical JIS lookup so multi-scalar events pass through and precomposed client kana is not overwritten) and `jis_kana = true` tagging on physical JIS keys, while routing JIS lookup and candidate digit keys through the proved `core/kana.jis_kana_lookup` and `core/kana.jis_number_key` procedures and preserving `fix_showing` `a`/`z` shortcuts.
5. **[engine/session_test.odin](../../engine/session_test.odin)**: updated `test_k1_direct_kana_voicing_and_punctuation` to set `jis_kana = true` on simulated physical JIS keys and added assertions confirming non-JIS literal `゛` and `、` stay literal.

### Retry 2 commands run and results

| Command | Result | Key Evidence |
|---|---|---|
| `timeout -k 5 900 mise run verify:packages` | PASS (exit 0, 5.22s) | 147 Darwin production files checked, 0 forbidden imports |
| `timeout -k 5 900 mise run verify:safety` | PASS (exit 0, 4.14s) | `odin safety: 196 files, 0 findings`, 6/6 checker tests, 7/7 safety examples |
| `mise exec -- ./bin/raven-ir check-lean --fragment=advanced core/kana proofs/extracted/Kana.lean` | PASS (exit 0) | `ok proofs/extracted/Kana.lean is the Lean extraction of core/kana` |
| `mise exec -- ./bin/raven-ir check-quint --fragment=advanced core/compose specs/extracted/compose.qnt` | PASS (exit 0) | `ok specs/extracted/compose.qnt is the extraction of core/compose` |
| `mise exec -- ./bin/raven-quint check specs/compose_spec.qnt` | PASS (exit 0) | Clean typecheck |
| `mise exec -- ./bin/raven-quint check-codegen replay/compose/raven.model.json` | PASS (exit 0) | `codegen: 2 files up to date` |
| `mise exec -- quint test --main=compose_spec specs/compose_spec.qnt` | PASS (exit 0) | 3/3 traceTests passing (`classic_after_space`, `round2_fail`, `replace_last`) |
| `timeout -k 5 900 mise run bundle` (log: `.raven/workflow/k1-retry2-bundle.log`) | PASS (exit 0, 158.75s) | Built & ad-hoc signed `bin/Konbu.app` (`konbu`, `konbu-ui`, `konbu-model`) |
| `timeout -k 5 900 mise run bundle:check` (log: `.raven/workflow/k1-retry2-bundle.log`) | PASS (exit 0, 3.56s) | Plist (all 3 input modes), notices, signature, system-only linkage, `konbu --self-test PASS` (12/12 selectors, 50/50 typing, 27/27 scenarios, 3/3 panel, 0 path_ok failures), `konbu-ui smoke ok` |
| `timeout -k 5 600 mise run test` (log: `.raven/workflow/k1-retry2-test.log`) | PASS (exit 0, 548.57s) | `verify:packages`, `verify:safety`, `tests/build_paths.py` 43/43, all pooled/serial Odin groups (`engine` 156/156, `imk` 66/66 debug+asan+release incl. `test_jis_kana_and_romaji_input_modes`, `test_kana_event_boundaries`, `test_k1_kana_mode_full_matrix`, `worker` 13/13 plain+asan+tsan, `panel` 7/7, `konbu-ui` 18/18), `test_ui.py`, `test_model_fetch_lifecycle.py`, `coverage_negative.py` 31/31 (0 failed) |

## Note from the workflow owner (2026-12-30)
`mise run test` is now two tasks, `test:product` and `test:coverage-tool`, that the workflow runs one after the other with a limit of 600 seconds each. Together they are the same tests as before. `test_29` tries a simulation once more if it reaches its 60 seconds, because loading the model alone took that long at load 67. No test was removed.

# Independent Implementation Review: S05-input-method

Date: 2026-12-28  
Slice: `S05-input-method` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S05-input-method.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R4, R6), [design.md](../design.md) (Sections 3, 3.1, 7.1, 7.2, 7.3, 10.4, 12, 13, 14, 15, 18), [research.md](../research.md) (Section 8), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings. All previous review findings (H1, L1, L2) have been resolved and independently verified.

---

## Acceptance Check

1. **`mise run bundle` builds `bin/Konbu.app` with binary, dictionary, `Info.plist`, icon, and notices, signed ad hoc; no task copies it elsewhere or registers it**: **Met.**
   - [scripts/bundle.py](../../scripts/bundle.py) compiles [imk/client_call.m](../../imk/client_call.m) (`-O2 -fobjc-arc -fobjc-arc-exceptions -Wall -Wextra -Werror`), builds [app/konbu](../../app/konbu) in release mode, generates a multi-size PNG-backed `konbu.icns` (2,300 bytes), packages `konbu`, `konbu.dict` (75,513,856 bytes), `Info.plist`, `PkgInfo`, and all 5 licence files from `licenses/`, refuses any output path outside the repository (`bundle.py:110-112`), and signs ad hoc (`codesign --force --deep --sign -`).
   - Verified no task in [mise.toml](../../mise.toml) or scripts/tests copies to `~/Library/Input Methods` or calls TIS registration APIs.

2. **`mise run bundle:check` verifies plist keys, signature, notices, system-only linked libraries, and all 12 design-12 selectors with exact type encodings**: **Met.**
   - Independently ran `python -B scripts/bundle.py check --app bin/Konbu.app --typing eval/typing.tsv` (exit 0) and `otool -L bin/Konbu.app/Contents/MacOS/konbu`.
   - Verified `Info.plist` syntax and required keys/modes (`Japanese` and `Roman`), byte-for-byte notices parity (`ICOT.txt`, `IPADIC.txt`, `MOZC.txt`, `OKINAWA.txt`, `README.md`), `codesign --verify --deep --strict` (`Signature=adhoc`), system-only linkage (8 system libraries: `libobjc`, `Foundation`, `libSystem`, `AppKit`, `Carbon`, `InputMethodKit`, `CoreFoundation`, `CoreGraphics`), and all 12 selectors and encodings in [imk/controller_darwin.odin:71-84](../../imk/controller_darwin.odin#L71-L84).

3. **`konbu --self-test` creates real controllers with `server=nil, client=nil`, runs `eval/typing.tsv` against `Fake_Client`, creates no `IMKServer`**: **Met.**
   - [app/konbu/selftest.odin](../../app/konbu/selftest.odin) creates real `KonbuInputController` instances via `alloc` + `initWithServer:nil delegate:nil client:nil`, dispatches real `NSEvent`s created by `make_key_event` against `Fake_Client`, passes all `50/50` rows of [eval/typing.tsv](../../eval/typing.tsv) and `18/18` scenarios with `path_ok_failures=0`, and creates no `IMKServer`.

4. **Session id assigned once, preserved across repeated `activateServer:`, removed on `inputControllerWillClose` and `dealloc`, main-queue callback finds no client after removal**: **Met.**
   - Verified in [imk/controller_darwin.odin](../../imk/controller_darwin.odin), [imk/session_host.odin](../../imk/session_host.odin), [imk/controller_darwin_test.odin:508-590](../../imk/controller_darwin_test.odin#L508-L590), and [app/konbu/selftest.odin:94-174](../../app/konbu/selftest.odin#L94-L174). `lookup_session_client` checks main thread, live table membership, and `active`, and queries `[controller client]` transiently without storing client pointers.

5. **Fake-client scenarios cover all listed failure modes without losing or duplicating text**: **Met.**
   - Covers no document access, ignored replacement range, shorter returned range, past-end range (both clamped and raising an exception), unwritten `actualRange`, surrogate pairs at both 40-unit context limits (`.Expand`, `.Shrink`, `.Broken_Half`), text changed between calls (both pre-call and mid-call), secure input, focus loss while composing, and two concurrent sessions.
   - Previous low finding **L1** is resolved: both [app/konbu/selftest.odin:371-428](../../app/konbu/selftest.odin#L371-L428) and [imk/controller_darwin_test.odin:771-843](../../imk/controller_darwin_test.odin#L771-L843) now place `"😀"` across `cursor - 40` (`"a😀" + 39*'a'`, cursor at UTF-16 offset 42) and `cursor + 40` (`39*'c' + "😀z"`), asserting valid UTF-8 and exact `entry.ctx_left` / `entry.ctx_right` strings before commit.

6. **`imk/client_call.m` catches `NSException` in debug and release; context/exact rules of design 10.4; Word/Excel/PowerPoint never call `selectedRange`**: **Met.**
   - Independently ran `python -B tests/test_imk_client.py` (exit 0: `19/19` tests passed in both debug `-O0 -g`/`-o:none` and release `-O2`/`-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and 0 leaks, plus static single-`selected_range`-caller and no-logging checks).
   - Verified `selected_range_calls == 0` under `com.microsoft.Word`, `com.microsoft.Excel`, and `com.microsoft.Powerpoint`, including at composition start and undo.

7. **Undo works only with document access and unchanged text, and removes marked text if `replacementRange` is ignored**: **Met.**
   - Verified in [imk/access.odin:297-409](../../imk/access.odin#L297-L409), [imk/session_host.odin:380-427](../../imk/session_host.odin#L380-L427), [imk/controller_darwin_test.odin:619-667](../../imk/controller_darwin_test.odin#L619-L667), and [app/konbu/selftest.odin:250-355](../../app/konbu/selftest.odin#L250-L355).

8. **Under secure input no context is read and keys pass through; nothing logs text**: **Met.**
   - Verified in [imk/session_host.odin:442-458](../../imk/session_host.odin#L442-L458), [imk/controller_darwin_test.odin:669-699](../../imk/controller_darwin_test.odin#L669-L699), and [app/konbu/selftest.odin:446-468](../../app/konbu/selftest.odin#L446-L468). Zero logging in `imk/` production files and no user text logged in `app/konbu/`.

9. **`docs/install.md` and `docs/manual-check.md`**: **Met.**
   - [docs/install.md](../../docs/install.md) documents owner-only install, update, and removal commands matching design 18.
   - [docs/manual-check.md](../../docs/manual-check.md) lists all live-system/IMKServer/app checks explicitly marked `UNVERIFIED`.

10. **Fix of `S05a-client-layer` low finding L1 (`undo_commit` prefix-related committed/restored text in both directions)**: **Met.**
    - [imk/access.odin:367-409](../../imk/access.odin#L367-L409) guards both fallback branches with `prefix_related` and complementary `verify_exact` checks, tested in both directions (`"おつ"` vs `"おつかれ"` and `"おつかれ"` vs `"おつ"`) in [imk/access_test.odin:965-1102](../../imk/access_test.odin#L965-L1102).

11. **Error path — missing or bad dictionary (design 14) and previous review fixes (H1, L2)**: **Met.**
    - **H1 resolved**: [engine/engine.odin:822-857](../../engine/engine.odin#L822-L857) adds `engine.dict_loaded` verifying `Lattice.BoundedLattice` table dimensions (`pos_count > 0 && pos_count <= MAX_POS_COUNT && len(connections) == pc*pc && len(penalties) == pc*2`) and guards `convert`, `convert_with_prefix`, `segment_candidates`, and `check_feasible`, returning reading fallback cleanly without violating `core/lattice.forward`'s `no_fault` preconditions.
    - [engine/fallback_romaji.odin](../../engine/fallback_romaji.odin) and [engine/session.odin:379-392](../../engine/session.odin#L379-L392) compile a built-in fallback romaji-to-hiragana rule table satisfying `Kana.ValidRules` (`in_len` in `1..4`, `carry_len` in `0..2`, count `< MAX_RULES`), with owned output byte pool freed in `session_destroy`.
    - Verified by offline tests in [engine/engine_test.odin:1118-1153](../../engine/engine_test.odin#L1118-L1153), [engine/session_test.odin:2045-2095](../../engine/session_test.odin#L2045-L2095), [imk/controller_darwin_test.odin:416-505](../../imk/controller_darwin_test.odin#L416-L505) (`test_controller_dict_error_kana_fallback`), and [app/konbu/selftest.odin:559-626](../../app/konbu/selftest.odin#L559-L626) (`check_dict_error_fallback`): multi-character romaji produces hiragana, stays kana across Space presses, commits as kana, keeps Live Conversion disabled, and names the dictionary problem in the menu.
    - **L2 resolved**: [imk/controller_darwin.odin:151-154](../../imk/controller_darwin.odin#L151-L154) and [imk/controller_darwin_test.odin:380-413](../../imk/controller_darwin_test.odin#L380-L413) verify `menuAction:` with IMK's real `NSDictionary` sender keyed by `kIMKCommandMenuItemName` as well as safely ignoring unrelated dictionary keys.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`2026-12-28 07:07:32`, strictly newer than all source edits `06:25-06:38`) and `.raven/workflow/verify.log` (`2026-12-28 07:07:48`):

- **Overall (all 8 `core/*` packages, `59` procedures, `0` exemptions)**:
  - `passed`: `true`
  - `core_entries_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`59/59`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`71/71`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.41%` (`169/170` counted, `0` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.00%` (threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`59/59`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`21/21`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.68%` (`150/152`, threshold `>= 95.0%`)
  - `core_lines`: `2072/28705` (`7.22%`)
- **Lean (`6` packages, `38` procedures, `50/50` theorems, `38/38` `no_fault` obligations, `106/107` mutants killed `99.07%`, all `fresh = true`)**:
  - `core/dict`: `8/8` procs, `13/13` thms, `8/8` `no_fault`, `21/22` mutants
  - `core/kana`: `5/5` procs, `7/7` thms, `5/5` `no_fault`, `15/15` mutants
  - `core/lattice`: `9/9` procs, `11/11` thms, `9/9` `no_fault`, `26/26` mutants
  - `core/rank`: `4/4` procs, `5/5` thms, `4/4` `no_fault`, `8/8` mutants
  - `core/segs`: `5/5` procs, `5/5` thms, `5/5` `no_fault`, `15/15` mutants
  - `core/text`: `7/7` procs, `9/9` thms, `7/7` `no_fault`, `21/21` mutants
- **Quint (`2` packages, `21` procedures, `21/21` actions `100.0%`, `150/152` branches `98.68%`, `21/21` probes, `63/63` mutants killed `100.0%`, all `fresh = true`)**:
  - `core/compose`: `14/14` procs, Apalache depth `4`, `apalache_ok = true`, `14/14` actions, `100/102` branches (`98.04%`), `7/7` witnesses, `14/14` probes, `42/42` mutants
  - `core/request`: `7/7` procs, Apalache depth `7`, `apalache_ok = true`, `7/7` actions, `50/50` branches (`100.0%`), `3/3` witnesses, `7/7` probes, `21/21` mutants
- **Assessment**:
  - `S05-input-method` adds no new `core/*` packages (`imk` and `app/konbu` are shell/Darwin integration packages per design 3; `engine` changes are shell-level dictionary guards and fallback romaji compilation).
  - Coverage metrics, thresholds ([coverage/thresholds.json](../../coverage/thresholds.json)), map ([coverage/map.json](../../coverage/map.json)), and all `21/21` negative coverage tests in `tests/coverage_negative.py` remain unweakened and passing.
  - Shell boundaries uphold `core/text` (`MAX_TEXT_BYTES`, `2 * MAX_TEXT_BYTES`), `core/kana` (`Kana.ValidRules`), and `core/lattice` (`Lattice.BoundedLattice`, including on the unloaded/corrupt dictionary fallback path).

---

## Findings

None (0 high, 0 medium, 0 low).

---

## Verification & Hygiene Check

- `.raven/workflow/verify.log` (`2026-12-28 07:07:48`): `mise run test` (exit 0), `mise run coverage` (exit 0), `mise run dict:build` (exit 0), `mise run bundle` (exit 0), `mise run bundle:check` (exit 0).
- Independent foreground checks:
  - `python -B .agents/odin-safety/check.py --strict imk app/konbu engine/fallback_romaji.odin engine/engine.odin engine/session.odin`: `15 files, 0 findings` (exit 0).
  - `python -B tests/test_imk_client.py`: `19/19` tests passed in debug and release builds with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and 0 leaks, plus static guards (exit 0).
  - `python -B scripts/bundle.py check --app bin/Konbu.app --typing eval/typing.tsv`: `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=18/18 path_ok_failures=0` (exit 0).
  - `python -B scripts/odin-build.py test engine ...`: `36/36` tests passed with 0 leaks (exit 0).
- No `.main-version` files or merge conflict markers exist; only `design-docs/reviews/S05-input-method.md` was modified during review.

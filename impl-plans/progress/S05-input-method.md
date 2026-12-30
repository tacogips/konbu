# S05-input-method Progress

Date: 2026-12-28

## Built

1. **Resolution of `S05a-client-layer` low finding L1 (`imk/access.odin`, `imk/access_test.odin`)**
   - [imk/access.odin](../../imk/access.odin): guarded `undo_commit`'s post-call `marked_range` failure / `mr.length == 0` fallback branches with `prefix_related := strings.has_prefix(restored_marked_text, committed_text) || strings.has_prefix(committed_text, restored_marked_text)` plus complementary `verify_exact` checks so `undo_commit` neither clears nor overwrites text when `committed_text` and `restored_marked_text` are prefixes of each other.
   - [imk/access_test.odin](../../imk/access_test.odin): added both-direction prefix regression subtests (9: `"おつ"` vs `"おつかれ"` on post-read failure and `NOT_FOUND_RANGE`; 10: `"おつかれ"` vs `"おつ"` on `mr = {target.location, 0}` and post-read failure).

2. **Session host and privacy/event rules (`imk/session_host.odin`)**
   - Main-thread `Session_Table` mapping `Session_ID` -> heap-allocated `Session_Entry` (borrowing unretained controller pointer and `engine.Session`, never retaining or storing `IMKTextInput` client objects).
   - Fixed effect order (`insert`, then `marked text`, then panel/request hooks) converting UTF-8 lengths exclusively through `core/text` (`utf16_len_of_utf8`).
   - Surrounding text read once at composition start via `read_context` (never while marked text exists; Word/Excel/PowerPoint excluded before `selectedRange`), cleared on focus change and after 60 s (`PRIVACY_EXPIRE_NS`).
   - One-shot undo (`Control + Backspace`) gated by `undo_commit`, cleared on focus change and after 60 s, rolling back stray marked text if the client ignores `replacementRange`.
   - Secure input checked on every key (pass through, zero context reads, commits active composition if enabled mid-composition); focus loss (`deactivateServer:`) and mode changes (`setValue:forTag:client:`) commit displayed text so nothing is dropped.
   - Zero logging in all `imk/` production files (`tests/test_imk_client.py` static guard passes).

3. **AppKit key translation and runtime `KonbuInputController` (`imk/key_darwin.odin`, `imk/controller_darwin.odin`)**
   - [imk/key_darwin.odin](../../imk/key_darwin.odin): translates real `NSEvent` keyDown events to `engine.Key` (copying `NSString` bytes before use; mapping Return, Backspace, Escape, Space, Arrows, Page Up/Down, Control+Backspace undo, Command/Control pass-through) and provides `make_key_event` for `--self-test` and Darwin tests.
   - [imk/controller_darwin.odin](../../imk/controller_darwin.odin): dynamically registers `KonbuInputController` subclassing `IMKInputController` with a single `konbu_session_id` (`u64`) ivar and all 12 design-12 selectors with verified Objective-C type encodings: `initWithServer:delegate:client:` (`@@:@@@`), `handleEvent:client:` (`B@:@@`), `recognizedEvents:` (`Q@:@`), `activateServer:` (`v@:@`), `deactivateServer:` (`v@:@`), `commitComposition:` (`v@:@`), `setValue:forTag:client:` (`v@:@q@`), `menu` (`@@:`), `menuAction:` (`v@:@`), `hidePalettes` (`v@:`), `inputControllerWillClose` (`v@:`), and `dealloc` (`v@:`).
   - Calls `super` via `objc_msgSendSuper` in `initWithServer:delegate:client:`, `activateServer:`, `deactivateServer:`, `setValue:forTag:client:`, `hidePalettes`, `inputControllerWillClose`, and `dealloc`; sets `context`, opens an autorelease pool, and checks the main thread on callbacks; provides `lookup_session_client` and `dispatch_main_async` for main-queue lookup without storing client pointers.

4. **Controller and scenario tests (`imk/controller_darwin_test.odin`)**
   - Offline Darwin tests (debug `-o:none` and release `-o:speed`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`) covering all 12 selector encodings, menu actions, session id persistence across repeated `activateServer:`, session removal in both `inputControllerWillClose` and `dealloc`, `dispatch_main_async` lookup returning no client after removal, live typing + single composition-start context read + undo + 60 s expiry, all fake-client fault modes, secure input, focus loss while composing, two concurrent sessions, Roman mode, Cmd+key commit-and-pass, and zero `selectedRange` calls for Microsoft Word/Excel/PowerPoint.

5. **Input method application and `--self-test` (`app/konbu/main.odin`, `app/konbu/selftest.odin`)**
   - [app/konbu/main.odin](../../app/konbu/main.odin): production entry point resolving `Contents/Resources/konbu.dict` (with kana fallback and menu status note if missing/corrupt per design 14), initializing `imk` runtime with system `IsSecureEventInputEnabled()`, and starting the single `IMKServer` (`dev.tacogips.inputmethod.konbu_Connection`).
   - [app/konbu/selftest.odin](../../app/konbu/selftest.odin): `konbu --self-test` creates no `IMKServer`; verifies all 12 selectors and encodings, session lifecycle and main-queue callback lookup on removed sessions, all 50/50 rows of `eval/typing.tsv` through real `KonbuInputController` instances (`initWithServer:delegate:client:` with `nil` server/client) + real `NSEvent`s + `Fake_Client`, 17 fake-client scenarios (including mid-call mutation, secure input, focus loss, two sessions, and Word/Excel/PowerPoint), and `path_ok_failures == 0`.

6. **Bundle build, verification, tasks, and documentation**
   - [app/bundle/Info.plist](../../app/bundle/Info.plist): InputMethodKit metadata (`dev.tacogips.inputmethod.konbu`, `dev.tacogips.inputmethod.konbu_Connection`, `KonbuInputController`, `LSUIElement`, `LSBackgroundOnly`, `NSPrincipalClass=NSApplication`, `TISIntendedLanguage=ja`, Japanese and Roman modes in `ComponentInputModeDict`).
   - [scripts/bundle.py](../../scripts/bundle.py): `build` compiles `imk/client_call.m` (`-O2 -fobjc-arc -fobjc-arc-exceptions`), builds `app/konbu` (`-o:speed`), generates a multi-size PNG-backed `konbu.icns`, bundles `konbu`, `konbu.dict`, `Info.plist`, `PkgInfo`, `konbu.icns`, and `licenses/*`, and ad-hoc signs `bin/Konbu.app` (refusing any output outside the repository); `check` verifies `plutil -lint` and required plist keys/modes, notices byte-for-byte, ad-hoc codesign, system-only linked libraries (`otool -L`), and bundled `konbu --self-test`.
   - [mise.toml](../../mise.toml): added `bundle` and `bundle:check` tasks, added `app/konbu` to `verify:safety` and `verify:packages`, and added `--require engine` to `imk` in `verify:packages`.
   - [docs/install.md](../../docs/install.md) and [docs/manual-check.md](../../docs/manual-check.md): owner-only install/update/removal instructions and manual verification sheet with all live-system items explicitly marked `UNVERIFIED`.

7. **Review finding fixes (H1, L1, L2 from `design-docs/reviews/S05-input-method.md`)**
   - **H1 (`engine/engine.odin`, `engine/fallback_romaji.odin`, `engine/session.odin`, `engine/engine_test.odin`, `engine/session_test.odin`, `imk/controller_darwin_test.odin`, `app/konbu/selftest.odin`)**:
     - Added `engine.dict_loaded` verifying `pos_count > 0 && pos_count <= lattice.MAX_POS_COUNT && len(connections) == pos_count * pos_count && len(penalties) == pos_count * 2` and guarded `engine.convert`, `engine.convert_with_prefix`, `engine.segment_candidates`, and `engine.check_feasible` so `core/lattice.forward` / `next_best` are never called without establishing `Lattice.BoundedLattice` (returning reading fallback cleanly instead). Also guarded `v.pos_classes[tok.lid]` indexing against `len(v.pos_classes)`.
     - Added built-in fallback romaji-to-hiragana rule table ([engine/fallback_romaji.odin](../../engine/fallback_romaji.odin)) compiled in `engine.session_init` when `len(eng.dict.romaji.entries) == 0` (with owned output byte pool freed in `engine.session_destroy`) so missing/corrupt dictionary fallback (`dict_error = true`) performs full romaji-to-hiragana input, stays kana across Space presses, commits as kana, keeps Live Conversion disabled, and names the error in the menu per design 14.
     - Added offline unit tests in `engine/engine_test.odin`, `engine/session_test.odin`, `imk/controller_darwin_test.odin` (`test_controller_dict_error_kana_fallback`), and `app/konbu/selftest.odin` (`check_dict_error_fallback`).
   - **L1 (`app/konbu/selftest.odin`, `imk/controller_darwin_test.odin`)**:
     - Placed the left-side emoji across `cursor - 40` (`"a😀" + 39*'a'`, cursor at UTF-16 offset 42 so `[2, 42)` splits `"😀"` at `[1, 3)`) alongside the right-side limit split (`39*'c' + "😀z"`, `[42, 82)` splitting `"😀"` at `[81, 83)`), and asserted valid UTF-8 and exact `entry.ctx_left` / `entry.ctx_right` strings for `.Expand`, `.Shrink`, and `.Broken_Half` before commit.
   - **L2 (`imk/controller_darwin.odin`, `imk/controller_darwin_test.odin`)**:
     - Exposed package-private `command_menu_item_key()` returning `kIMKCommandMenuItemName` and extended `test_controller_selectors_and_menu` to invoke `controller_menu_action` with an `NSDictionary` keyed by `kIMKCommandMenuItemName` (verifying `.Toggle_Live` toggles `entry.sess.comp.live`) as well as an unrelated-key dictionary (safely ignored).

8. **Merge resolution with `main` (`mise.toml`)**
   - Resolved the merge conflict in [mise.toml](../../mise.toml) by retaining both `[tasks."eval:context"]` (from `main`) and `[tasks.bundle]` / `[tasks."bundle:check"]` (from `S05-input-method`), verified valid TOML syntax, and re-ran the full verification suite.

## Commands Run and Results

| Command | Result | Log | Details |
|---|---|---|---|
| `mise run verify:packages` | PASS (exit 0, 7.20s) | `.raven/workflow/s05-merge-checks.log` | Darwin imports checked in 88 production files; all package dependency boundaries enforced |
| `mise run verify:safety` | PASS (exit 0, 2.85s) | `.raven/workflow/s05-merge-checks.log` | `odin safety: 119 files, 0 findings`; 6/6 checker tests + 7/7 Odin safety examples + strict `odin check` on all packages including `engine`, `imk`, and `app/konbu` passed |
| `mise run dict:build` | PASS (exit 0, 11.02s) | `.raven/workflow/s05-merge-checks.log` | Built `.raven/konbu.dict` twice with identical bytes (75,513,856 bytes <= 80 MB); `verify` and `check-source` passed |
| `mise run bundle` | PASS (exit 0, 5.17s) | `.raven/workflow/s05-merge-checks.log` | Built and ad-hoc signed `bin/Konbu.app` with `konbu`, `konbu.dict`, `Info.plist`, `konbu.icns`, and `licenses/` |
| `mise run bundle:check` | PASS (exit 0, 946.0ms) | `.raven/workflow/s05-merge-checks.log` | `Info.plist` OK, notices OK, ad-hoc `codesign --verify --deep --strict` OK, `otool -L` system-only, `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=18/18 path_ok_failures=0` |
| `mise run test` | PASS (exit 0, 244.07s) | `.raven/workflow/s05-merge-checks.log` | Includes `verify:packages`, `verify:safety`, `build:ir`, `test_eval_context.py`, `test_imk_client.py` (debug + release, 0 leaks), all core/dictfile/engine/model/worker (normal/ASAN/TSAN)/panel tests, `coverage_negative.py` (21/21) |
| `mise run coverage` | PASS (exit 0, 568.92s) | `.raven/workflow/s05-merge-checks.log` | All thresholds OK (`core_entries=100%`, `core_mapped=100%`, `mapped_passed=100%`, `procs_with_killed_mutant=100%`, `mutants_killed=99.41%`, `equivalent_mutants=0%`, `obligations_covered=100%`, `model_actions_reached=100%`, `quint_branches_reached=98.68%`); `.raven/coverage/report.json` written |

## Unverified

- **Live installation and real `IMKServer` behaviour** (ad-hoc signing under LaunchServices/IMKServer, runtime `KonbuInputController` instantiated by `IMKServer`, live typing/undo/focus/secure-input in TextEdit, Safari, Terminal, password fields, full-screen windows, secondary displays, and Microsoft Word/Excel/PowerPoint): requires installing `bin/Konbu.app` into `~/Library/Input Methods` and logging out/in, which only the owner may perform. All such checks are listed and marked `UNVERIFIED` in [docs/manual-check.md](../../docs/manual-check.md).

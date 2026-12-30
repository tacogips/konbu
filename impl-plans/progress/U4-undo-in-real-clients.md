# Progress: U4-undo-in-real-clients

## Summary

Fixed post-commit `Control+Backspace` undo in real macOS InputMethodKit clients (`NSTextView`), where InputMethodKit reports a shifted `markedRange` (`cursor_before + new_len`) for the remainder of the inline composition even though the client replaced the target range cleanly. Kept a single `setMarkedText` call with `replacementRange`, decided the post-call outcome from the document (target text, `selectedRange`, and document `length` before and after), tracked and applied the signed `raw - real` offset across commit ranges, reconciliation, candidate anchor placement (`imk/client_call.m` `konbu_client_first_rect`), and context reading until the composition, focus, or client ends, added InputMethodKit range reporting mode (`imk_range_mode`) to `Fake_Client` with full scenario coverage in both unit tests and `--self-test`, and made unmodified `a`, `z`, and `Return` close and consume notice-only range-correction panels without overwriting selected text.

The `core/compose` state machine model remains completely sound for real clients; zero files under `core/`, `specs/`, `proofs/`, `replay/`, or `coverage/` were modified.

## What Was Built

1. **Client length and offset-aware `konbu_client_first_rect` (`imk/client_call.m`, `imk/client.odin`, `imk/client_darwin.odin`)**:
   - Added guarded `konbu_client_length` (`[client length]` inside `@try`, normalizing negative / `>= NSNotFound` to `NSNotFound`) and exposed `Client.length` (`objc_length` and `fake_length`). `read_context` still never calls `length` (design 10.4); `length` is queried only in `undo_commit` and indeterminate-undo reconciliation after document access and Microsoft Office exclusions pass.
   - Updated `konbu_client_first_rect` to take `int64_t marked_offset` (`raw_marked.location - real_marked.location`), adjusting raw `[input markedRange]` before computing the inline character index for `attributesForCharacterIndex:lineHeightRectangle:` while passing the true document range to `firstRectForCharacterRange:actualRange:` on fallback.
   - Added `client_marked_offset`, `adjust_marked_range`, `client_marked_range`, and `client_first_rect` helpers on `Client` (with dynamic `get_marked_offset` callback support so offset changes mid-callback take effect immediately).
2. **Document-based undo verification and offset lifecycle (`imk/access.odin`, `imk/session_host.odin`)**:
   - Kept the single `c.set_marked_text(c.data, restored_marked_text, sel_in_marked, target)` call in `undo_commit` (never calling `insertText("", replacementRange)`).
   - Captured `len_before` prior to `set_marked_text` and evaluated post-call `target` text (`verify_exact`), `selectedRange` (accepting both `{T, M}` as in macOS 27 `NSTextView` and `{T + M, 0}` as in `Fake_Client` / `sel_in_marked`), and `len_after` against `len_before - C + M` vs `len_before + M` — cleanly separating replaced vs ignored ranges even when committed and restored texts are equal or prefixes of each other.
   - When the document proves replacement at `expected_marked`, `undo_commit` succeeds regardless of the reported `markedRange.location` and returns `marked_loc_offset = i64(mr.location) - i64(expected_marked.location)`.
   - When the document proves a stray/ignored disjoint mark (`mr` disjoint from `target`, `verify_exact(mr, restored)`, selection confirms `mr`, and length does not match a target replacement), the stray mark is cleared to preserve the exact original document.
   - When the document cannot prove either outcome, committed text is never cleared: `undo_commit` returns `indeterminate = true` preserving `len_before`, and `reconcile_indeterminate_undo` applies the same document-based proof (recovering `.Confirmed_Restored` with `out_offset` or `.Confirmed_Closed`, or staying `.Still_Unknown`).
   - Tracked `marked_loc_offset` on `Session_Entry` for the active composition on the same client, wired through `guarded_client` so `insert_text_checked` (commit ranges and post-exception verification), `reconcile_indeterminate_undo`, `mark_state == .Unknown` reconciliation, `query_caret_cocoa_rect` + `konbu_client_first_rect`, `read_context`, and `fix_host` all see true document ranges. Cleared the offset on `insertText`, empty mark (`Escape` twice / `Backspace` all), `abort_mark`, focus change (`activateServer:` / `deactivateServer:`), and client change.
3. **Notice-only range-correction panel keys (`imk/fix_host.odin`, `imk/controller_darwin.odin`)**:
   - In `fix_handle_key` (`fx.sm.phase == .Idle && fx.notice_open`), unmodified `a`/`A`, `z`/`Z`, and `Return` (`key.mods == {}`) close the notice and return `(true, true)` (consumed), so selected text is never overwritten by a letter or line break. `Escape` closes and is consumed as before; modified `a`/`z`/`Return` and all other keys close the notice and pass on as before. `TEXT_FIX_KEY_HINT_NOTICE` (`"Esc: 閉じる"`) stays unchanged.
   - In `imp_handle_event` (`imk/controller_darwin.odin`), extended physical `a`/`z` Kana-mode shortcut translation (`fix_keys`) to notice-only panels as well as `Showing`, so unshifted `a`/`z` in Kana mode close and consume the notice instead of typing `ち`/`つ` over selected text.
4. **`Fake_Client` IMK mode, tests, self-test, and docs (`imk/fake_client.odin`, `imk/*_test.odin`, `app/konbu/selftest.odin`, `design-docs/design.md`, `docs/manual-check.md`)**:
   - Added `imk_range_mode` and `throw_on_length` to `Fake_Client_Config`, plus `imk_marked_offset`, `length_calls`, and `last_first_rect_req` to `Fake_Client`, faithfully reproducing the measured macOS 27 `NSTextView` + InputMethodKit `markedRange` / `selectedRange` / `length` behavior and its persistence across subsequent `setMarkedText` calls until `insertText` or an empty mark.
   - Added tests in `imk/client_darwin_test.odin` (`test_client_call_length_and_first_rect_shifted_marked_range`), `imk/access_test.odin` (`test_u4_undo_imk_range_mode_document_proof_and_offset`), `imk/controller_darwin_test.odin` (`test_u4_undo_in_imk_range_mode_all_scenarios`: undo+Return, undo twice, undo+type+commit, undo+Escape twice, undo of list choice, undo in Kana mode with voiced kana, middle & start of text, equal texts, prefix texts in both directions, non-BMP characters, multi-segment candidate anchor after undo, offset clearing on composition end/focus/client switch, and indeterminate reconciliation in IMK mode), `imk/fix_host_darwin_test.odin` (notice-only panel keys in Romaji & Kana modes + hint line), and `app/konbu/selftest.odin` (dual-mode old + IMK undo and post-undo candidate-anchor scenarios against the real dictionary).
   - Updated `design-docs/design.md` (§7.3, §10.4, §11.1, §12) and `docs/manual-check.md`.

## Verification Commands and Results

Raven revision: `d097364f9215b92769a6e1d103569eab4a623684`.
Load average at completion: `1.64 / 1.66 / 2.59`.

| Command | Result | Hash & Log Path |
|---|---|---|
| `python3 -B tests/test_imk_client.py` (debug 75/75 + ASan 75/75 + release 75/75 + `clang -Wall -Wextra -Werror` + static guards) | PASS | `75818994865159612d841e10fa594b4bcf7c667f623f25cddd441f3e46f439ce`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/75818994865159612d841e10fa594b4bcf7c667f623f25cddd441f3e46f439ce-1798638989387334000.log` |
| `mise run verify:packages` (`Darwin imports checked in 125 production files`) | PASS | `4076ff7844f68bffaf1f85a9a2e1e5e0dd2441313eebc1bb4f329d699c7bc38f`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/4076ff7844f68bffaf1f85a9a2e1e5e0dd2441313eebc1bb4f329d699c7bc38f-1798639268588621000.log` |
| `mise run verify:safety` (`odin safety: 176 files, 0 findings`, 6 checker tests, 7 example tests) | PASS | `2783b8cb1a40ba4b9b67dfae3e82f539d9d14289697395572489f477e7b56633`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/2783b8cb1a40ba4b9b67dfae3e82f539d9d14289697395572489f477e7b56633-1798639255727821000.log` |
| `mise run bundle` (`bin/Konbu.app` built and ad-hoc signed) | PASS | `d3c326533bb314871c633c1f0b404422b3f6f3f44fd0006f3f4932e3045123bf`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/d3c326533bb314871c633c1f0b404422b3f6f3f44fd0006f3f4932e3045123bf-1798639201755937000.log` |
| `mise run bundle:check` (`konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=34/34 panel=5/5 path_ok_failures=0 real_model=OK pause_changes=3/10`, `konbu --server-check`, `konbu-ui --smoke` ok) | PASS | `e3bf18007e20370852596e2ef67c7e01f298c7d690c9d245f152b8374e3724a4`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/e3bf18007e20370852596e2ef67c7e01f298c7d690c9d245f152b8374e3724a4-1798639220432320000.log` |
| `mise run eval:typing` (`50/50 exact`, non-final changed `30/7026 = 0.43%`, 100k real-dict fuzz `passed=true`) | PASS | `64b176cf0bd04e246fbf148a228df15ef12e7c07a63d4d33f0769fcece3c0391`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/64b176cf0bd04e246fbf148a228df15ef12e7c07a63d4d33f0769fcece3c0391-1798639224332618000.log` |
| `mise run eval:keys` (`no_model p50=0.0076ms p99=0.1144ms`, `blocked p50=0.0081ms p99=0.1217ms finished=300/300 text_match=true`, `path_ok_fail=0`, `footprint_no_model=8.44MB`, `footprint_with_model=43.68MB`, `load=1.89/1.70/2.62`) | PASS | `8755472ed3c81adff209cb3065ad61185ecd5d6fd9eda60029bbdef4e96be89c`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/8755472ed3c81adff209cb3065ad61185ecd5d6fd9eda60029bbdef4e96be89c-1798639232992334000.log` |
| `python3 -B scripts/run_tests.py --check-only` | PASS | `test group coverage OK: 28 test packages across 13 groups` |

## Formal Coverage Status

- Zero files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified.
- `core/compose` matches real-client undo behavior cleanly; no model change was needed and all prior Lean proofs, Quint models, bounded verdicts, witnesses, fault probes, and replay evidence remain intact and reusable.

## Deferred to Stage 4 Integration / Unverified

- Complete offline test suite `mise run test` (including `tests/coverage_negative.py` and full `verify:sanitizers`).
- Complete uncached formal coverage `mise run coverage:full`.
- Full evaluation suite `mise run eval` (`eval:dict`, `eval:context`, `eval:check`, `eval:long`, `eval:second`) and `mise run soak`.
- Owner-only interactive verification in live macOS applications (TextEdit, Safari, Terminal, Office, etc.) under a real `IMKServer`, tracked as unverified in `docs/manual-check.md`.

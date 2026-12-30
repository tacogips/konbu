# Independent Implementation Review: U4-undo-in-real-clients

Date: 2026-12-30  
Slice: `U4-undo-in-real-clients` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/U4-undo-in-real-clients.md))  
Reviewed against: [requirements.md](../requirements.md) (`R3`, `R4`, `R5`, `R10`), [design.md](../design.md) (§7.3, §10.4, §11.1, §12), [manual-check.md](../../docs/manual-check.md), `/Volumes/NVME 4TB/builds/raven/konbu-6fbe87a0da6a8715/workflow/verify.log`, and the shared workflow evidence store under `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 2 low findings.

---

## Acceptance Check

1. **Measured macOS 27 `NSTextView` + InputMethodKit facts reproduced and handled (`{5,2}` cursor 7 -> `setMarkedText("きかい", {5,2})` -> raw `markedRange` `{7,3}`, `selectedRange` `{5,3}`, `length` 8, `stringFromRange({5,3}) = "きかい"`, offset persists until `insertText` or empty mark)**: **Met.**
   - [imk/fake_client.odin:313-336](../../imk/fake_client.odin#L313-L336) and [L564-627](../../imk/fake_client.odin#L564-L627) model `imk_range_mode` (raw shifted `markedRange` retained across subsequent `setMarkedText` calls until `insertText` or an empty mark, full-mark `selectedRange` on replacing `setMarkedText`, and `length`).
   - [imk/access_test.odin:1932-1992](../../imk/access_test.odin#L1932-L1992) and [imk/controller_darwin_test.odin:5302-5358](../../imk/controller_darwin_test.odin#L5302-L5358) directly verify the exact `{5,2}` / `{7,3}` / `{5,3}` / length `8` scenario and offset persistence across subsequent `setMarkedText` updates and `insert_text_checked`.

2. **No `insertText("", replacementRange)`; single `setMarkedText` call with `replacementRange` preserved**: **Met.**
   - [imk/access.odin:828](../../imk/access.odin#L828) keeps the single `c.set_marked_text(c.data, restored_marked_text, sel_in_marked, target)` call; no `insertText("", replacementRange)` appears anywhere in `imk/`.

3. **Outcome decided by the document (target text, selection, document length before and after), including equal and prefix texts in both directions; offset applied to commit ranges, reconciliation, candidate anchor, and context reading; offset ends with composition, focus change, or new client**: **Met (with Low 1 on the `Insert_Status.Unknown` error path).**
   - [imk/client_call.m:115-134](../../imk/client_call.m#L115-L134) adds `@try`-guarded `konbu_client_length` (normalizing `< 0` and `>= NSNotFound` to `NSNotFound`), wired through [imk/client_darwin.odin:157-166](../../imk/client_darwin.odin#L157-L166) and [imk/access.odin:704-714](../../imk/access.odin#L704-L714) (`client_doc_length`), called only inside `undo_commit` and `reconcile_indeterminate_undo` after `document_selection` (preserving Office exclusions and keeping `read_context` free of `length` calls, verified at [imk/access_test.odin:1947-1950](../../imk/access_test.odin#L1947-L1950)).
   - [imk/access.odin:854-963](../../imk/access.odin#L854-L963) checks `target_restored` (`verify_exact`), `sel_replaced` (`sel_matches_marked` accepting both `{T, M}` and `{T+M, 0}`), and `len_matches_replaced` (`len_after == (len_before - C) + M`) vs `len_matches_ignored` (`len_after == len_before + M`), cleanly separating honored replacements from ignored ones even for equal texts and prefix-related pairs in both directions, and returning `marked_loc_offset = i64(mr.location) - i64(expected_marked.location)` without integer overflow (`mr.location`, `expected_marked.location < NOT_FOUND`).
   - [imk/client.odin:61-115](../../imk/client.odin#L61-L115) (`client_marked_offset`, `adjust_marked_range`, `client_marked_range`, `client_first_rect`) and [imk/session_host.odin:518-612](../../imk/session_host.odin#L518-L612) wire `entry.marked_loc_offset` via `guarded_client` across every marked-range consumer (`insert_text_checked`, `set_marked_text_checked`, `clear_marked_text_checked`, `read_context`, `start_check_inside_callback`, `query_caret_cocoa_rect`, and `.Unknown` mark reconciliation) and clear it on confirmed `insertText`, empty mark (`Escape` twice / `Backspace` all), `abort_mark`, focus change (`activateServer:` / `deactivateServer:`), and client change.

4. **Indeterminate state never clears committed text; ignored replacement still restores the original document**: **Met.**
   - [imk/access.odin:947-963](../../imk/access.odin#L947-L963) returns `.Post_Read_Failed` with `indeterminate = true` without calling `set_marked_text("")` whenever the document cannot prove either outcome, preserving `len_before` on `Session_Entry` so [imk/access.odin:1084-1133](../../imk/access.odin#L1084-L1133) (`reconcile_indeterminate_undo`) can later recover `.Confirmed_Restored` with `out_offset` or `.Confirmed_Closed`, or stay `.Still_Unknown`. Verified in [imk/access_test.odin:2064-2093](../../imk/access_test.odin#L2064-L2093) and [imk/controller_darwin_test.odin:5657-5696](../../imk/controller_darwin_test.odin#L5657-L5696).
   - [imk/access.odin:913-945](../../imk/access.odin#L913-L945) clears only a proven disjoint stray mark (requiring `mr_has_restored && sel_at_mr && !sel_replaced` and length not matching replacement), preserving the exact original document across normal, equal, prefix (both directions), start-of-document, and non-BMP cases in both old and IMK modes ([imk/access_test.odin:2038-2061](../../imk/access_test.odin#L2038-L2061), [app/konbu/selftest.odin:290-311](../../app/konbu/selftest.odin#L290-L311)).

5. **`Fake_Client` IMK range mode covers all required scenarios with exact document text checked; existing tests pass in old mode and self-test undo scenarios run in both**: **Met (with Low 2 in `Fake_Client`).**
   - [imk/controller_darwin_test.odin:5288-5697](../../imk/controller_darwin_test.odin#L5288-L5697) tests every required scenario in both `imk_range_mode = false` and `true` with exact document assertions: undo+Return, undo twice (re-commit+undo and immediate second Control+Backspace), undo+type+commit, undo+Escape twice, undo of candidate-list choice (plus multi-segment candidate anchor), undo in Kana mode with voiced kana (`か`+`゛`+`っ`+`こ`+`う` -> `学校` -> `がっこう`), middle and start of longer text, equal texts (`いい`/`いい`), prefix texts in both directions (`おつ`/`おつかれ`, `かめら`/`かめ`), non-BMP (`😀前後🎉`), offset clearing on focus/client switch, and indeterminate reconciliation.
   - All 75/75 `imk` tests pass in debug, ASan, and release builds (`tests/test_imk_client.py`), and [app/konbu/selftest.odin:290-457](../../app/konbu/selftest.odin#L290-L457) and [L1278-1335](../../app/konbu/selftest.odin#L1278-L1335) run the self-test undo and post-undo anchor scenarios in both old and IMK modes (`scenarios=34/34`, `panel=5/5`).

6. **Notice-only check panel closes and consumes unmodified `a`, `z`, and `Return` (and `Escape` as before); all other keys close and pass on; hint line stays right**: **Met.**
   - [imk/fix_host.odin:1239-1255](../../imk/fix_host.odin#L1239-L1255) closes the notice (`fx.sm.phase == .Idle && fx.notice_open`) and returns `(true, true)` for `Escape` (not Command/Control) and unmodified (`key.mods == {}`) `.Enter` or `'a'`/`'A'`/`'z'`/`'Z'`, while returning `(false, false)` for modified or other keys.
   - [imk/controller_darwin.odin:447-468](../../imk/controller_darwin.odin#L447-L468) extends Kana-mode physical `a`/`z` shortcut translation (`fix_keys`) to notice-only panels so unshifted `a`/`z` in Kana mode close and consume the notice instead of overwriting selected text with `ち`/`つ`.
   - `TEXT_FIX_KEY_HINT_NOTICE` (`"Esc: 閉じる"`, [imk/texts.odin:41](../../imk/texts.odin#L41)) is unchanged. Verified in both Romaji and Kana modes in [imk/fix_host_darwin_test.odin:1105-1188](../../imk/fix_host_darwin_test.odin#L1105-L1188).

7. **`imk/client_call.m` `konbu_client_first_rect` adjusts raw IMK `markedRange` by the active offset so the candidate panel stands below the focused segment after undo**: **Met.**
   - [imk/client_call.m:281-354](../../imk/client_call.m#L281-L354) subtracts signed `marked_offset` (`raw - real`) from `[input markedRange].location` with unsigned underflow/overflow guards (including `INT64_MIN`) before calling `attributesForCharacterIndex:lineHeightRectangle:` and passes the true document range `{loc, len}` to `firstRectForCharacterRange:actualRange:` on fallback.
   - Verified against a live Objective-C mock client (`KonbuMockIMKClient`) in [imk/client_darwin_test.odin:435-512](../../imk/client_darwin_test.odin#L435-L512) (segment 0 -> index 0, segment 1 -> index 2, fallback true range `{5,3}`, and `len == 0` selection bypass) as well as end-to-end multi-segment anchor assertions in [imk/controller_darwin_test.odin:5595-5635](../../imk/controller_darwin_test.odin#L5595-L5635).

8. **No theorem, invariant, witness, fault probe, test, threshold, or gate removed or weakened; `core/` and `specs/` unchanged**: **Met.**
   - Confirmed zero files under `core/`, `proofs/`, `specs/`, `replay/`, `coverage/`, `scripts/`, or `mise.toml` were modified. `imk` tests increased to `75/75` and `konbu --self-test` increased to `scenarios=34/34`, `panel=5/5`.

---

## Findings

### Low 1 — `marked_loc_offset` is not cleared when `flush_pending_commit` resolves as `Insert_Status.Unknown`

- **Severity**: Low
- **Location**: [imk/session_host.odin:1178-1180](../../imk/session_host.odin#L1178-L1180), [imk/session_host.odin:2403-2408](../../imk/session_host.odin#L2403-L2408)
- **Evidence**: When committing a post-undo composition (with `entry.has_marked_offset == true` and `entry.marked_loc_offset != 0`) via `Enter`, rollover typing, or cap-trim in `session_handle_key`, if `insert_text_checked` returns `Insert_Status.Unknown` (an Objective-C exception in `insertText` whose post-call state cannot be proven `.Failed` or `.Confirmed`), `flush_pending_commit` calls `engine.session_commit_done(&entry.sess, .Unknown)` (ending the composition / clearing `pending_insert`) and `clear_pending_client(entry)`, but leaves `entry.mark_state == .Active` and `entry.marked_loc_offset != 0`. Neither `apply_step_to_client` nor the `.Empty` cleanup at [imk/session_host.odin:2403-2408](../../imk/session_host.odin#L2403-L2408) clears `marked_loc_offset`. When a new composition subsequently starts on the same client without a focus change, `set_entry_mark` sees `same_mark_client(entry, client) == true` and retains the stale offset from the ended composition, shifting `client_marked_range` and `konbu_client_first_rect` in the new composition (or causing `adjust_marked_range` to fail if the new composition starts at UTF-16 offset `< stale_offset`).
- **Required Change**: Call `clear_entry_marked_offset(entry)` in `flush_pending_commit`'s `case .Unknown:` branch (and whenever `entry.sess.comp.mode == .Empty && entry.sess.kana_state.pending_len == 0 && entry.sess.comp.pending_insert == 0` at the end of `session_handle_key`), and add a unit test confirming that an `.Unknown` commit after undo clears `entry.has_marked_offset` before the next composition.

### Low 2 — `Fake_Client` in `imk_range_mode` sets a non-zero `imk_marked_offset` when starting a normal composition over a non-empty selection

- **Severity**: Low
- **Location**: [imk/fake_client.odin:595-604](../../imk/fake_client.odin#L595-L604)
- **Evidence**: Inside `fake_set_marked_text` with `imk_range_mode = true`, `if !had_marked_before { fc.imk_marked_offset = i64(pre_cursor_u16) - i64(target_start) }` runs unconditionally even when `use_rep == false` (`replacement == NOT_FOUND_RANGE`). If a test starts a normal composition over a non-empty selection (where `pre_cursor_u16 == sel_start + sel_len > target_start`), `Fake_Client` spuriously sets `imk_marked_offset = +sel_len` despite no replacing `replacementRange` being used, contradicting the comment on lines 596–598 and [design-docs/design.md:723](../design.md#L723).
- **Required Change**: Gate the offset calculation on `use_rep`: set `fc.imk_marked_offset = i64(pre_cursor_u16) - i64(target_start)` when `use_rep` is true, and `fc.imk_marked_offset = 0` when `!had_marked_before && !use_rep`.

---

## Author Logs & Evidence Audit

Audited all 7 `scripts/verification.py` records cited in [impl-plans/progress/U4-undo-in-real-clients.md](../../impl-plans/progress/U4-undo-in-real-clients.md) and the lane gate log `/Volumes/NVME 4TB/builds/raven/konbu-6fbe87a0da6a8715/workflow/verify.log` against the synchronized lane workspace and `vendor/raven` HEAD `d097364f9215b92769a6e1d103569eab4a623684`:

- **Shared evidence store (`/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence`)**: all 7 records (`test_imk_client.py` `758189948651...`, `verify:packages` `4076ff7844f6...`, `verify:safety` `2783b8cb1a40...`, `bundle` `d3c326533bb3...`, `bundle:check` `e3bf18007e20...`, `eval:typing` `64b176cf0bd0...`, `eval:keys` `8755472ed3c8...`) verified `result = passed`, `exit = 0`, matching Raven commit `d097364f9215b92769a6e1d103569eab4a623684`, matching `log_hash` SHA-256, and `0` stale inputs across all declared files.
- **Lane `verify.log`** (mtime `2026-12-30 23:03:19`, after the latest source edit `app/konbu/selftest.odin` at `23:00:01` and progress edit at `23:01:42`): all 7 slice checks exited `0`:
  - `mise run verify:packages` (`Darwin imports checked in 125 production files`)
  - `mise run verify:safety` (`odin safety: 176 files, 0 findings`, 6 Python + 7 Odin tests)
  - `mise run eval:typing` (`50/50 exact`, non-final changed `30/7026 = 0.43%`, 100k real-dict fuzz `passed=true`)
  - `mise run eval:keys` (`no_model p50=0.0080ms p99=0.1187ms`, `blocked p50=0.0080ms<=0.5080ms p99=0.1211ms finished=300/300 text_match=true`, `path_ok_fail=0`, `footprint_no_model=8.50MB`, `footprint_with_model=43.62MB`)
  - `mise run bundle` (`Konbu.app` release `-o:speed` ad-hoc signed)
  - `mise run bundle:check` (`selectors=12/12`, `lifecycle=OK`, `typing=50/50`, `scenarios=34/34`, `panel=5/5`, `path_ok_failures=0`, `real_model=OK`, `konbu --server-check`, `konbu-ui --smoke` ok)
  - `python3 -B tests/test_imk_client.py` (debug `75/75`, ASan `75/75`, release `75/75`, `clang -Wall -Wextra -Werror`, static no-logging and single-`selected_range` guards)
- **Workspace hygiene**: `0` `.main-version` files, `0` missing or stale required checks, and no full test suite was run during review.

---

## Formal Coverage Assessment

- **Scope impact**: `U4-undo-in-real-clients` modifies only `imk/{access,access_test,client,client_call.m,client_darwin,client_darwin_test,controller_darwin,controller_darwin_test,fake_client,fix_host,fix_host_darwin_test,session_host}.*`, `app/konbu/selftest.odin`, `design-docs/design.md`, `docs/manual-check.md`, and `impl-plans/progress/U4-undo-in-real-clients.md`. Zero files under `core/`, `proofs/`, `specs/`, `replay/`, or `coverage/` were modified, and no new core procedures or exemptions were introduced.
- **Lean**: Unchanged across all 7 Lean-verified core packages (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`, `core/verify`; `82/82` procedures mapped in `coverage/map.json`, `0` exemptions; prior passing cold S13 evidence at Raven commit `d097364f9215b92769a6e1d103569eab4a623684` remains intact and reusable).
- **Quint & Native Replay**: Unchanged across all 3 Quint-verified core packages (`core/compose`, `core/fix`, `core/request`; `44/44` procedures mapped in `coverage/map.json`, `0` exemptions). The `core/compose` undo state machine (`undo_begin` / `undo_done`) accurately models real-client undo once `imk` decides replacement from the document and adjusts shifted `markedRange` coordinates; no model change was required and all prior Quint/replay/bounded-verdict evidence remains intact and reusable.
- **Assessment**: Formal coverage is intact and unweakened (`126/126` core procedures mapped, `0` exemptions).

### Deferred Integration Checks

Per `AGENTS.md`, `.raven/workflow/current.json`, and `.raven/workflow/verify.log`, the following remain deferred to Stage 4 integration / owner confirmation:
- Complete offline test suite `mise run test` (including `tests/coverage_negative.py` and full `mise run verify:sanitizers`).
- Complete uncached formal coverage `mise run coverage:full` (and bounded Apalache fallback records on the final integrated tree).
- Complete evaluation suite `mise run eval` (`eval:dict`, `eval:context`, `eval:check`, `eval:long`, `eval:second`) and `mise run soak`.
- Owner-only live macOS installation and interactive verification in [docs/manual-check.md](../../docs/manual-check.md) (including real `NSTextView` / TextEdit / Safari `Control+Backspace` undo and notice-only check panel keys).

# L2-client-state-bugs Progress

Date: 2026-12-28  
Slice: `L2-client-state-bugs` — Marks, undo and callbacks stay in step with the application (`LP1`, `LP2`, `LP4`, `LP6`, `LP8` of `design-docs/reviews/astra-6.3-logic/platform.md`; `LL2`, `LL3` of `design-docs/reviews/astra-6.3-logic/lifetime.md`)

## Reproduction Before Fixes

Every finding was first reproduced as a failing test in [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin) against the unfixed code before applying any production fix:

| Finding | Reproducing Test | Result on Unfixed Code |
|---|---|---|
| `LP1` | `imk.test_lp1_indeterminate_undo_reconciliation` | FAIL (exit 1): equal-string undo with post-`setMarkedText` `markedRange` failing once left `"あ"` marked while engine became `Empty`; next `'i'` + Return overwrote `"あ"` (`expected 愛, got い`), direct Return and focus loss left `fc.has_marked == true`, prefix dir 1 (`"おつ"`/`"おつかれ"`) lost `"おつ"` (`got 今日はあ`), and persistent `markedRange` failure overwrote `"あ"` with `"い"` |
| `LP2` | `imk.test_lp2_mark_tracking_refused_initial_and_failed_clear` | FAIL (exit 1): after refused initial `setMarkedText` on selected `"既存"` (`{0, 2}`), engine entered `Edit` instead of `Empty`, Backspace deleted `"既存"` (`got ""`, `sel_len_u16 == 0`), Escape and focus loss overwrote `"既存"` with `"あ"`; failed clear left `fc.has_marked == true` while `mode == Empty` |
| `LP4` | `imk.test_lp4_undo_requires_commit_range_and_invalidates_on_pending_romaji` | FAIL (exit 1): moving cursor left twice in `"あいあ"` allowed `Control+Backspace` to mark `"あ"` at offset 0 (`fc.has_marked == true`), and typing pending `'k'` + Backspace left prior undo available |
| `LP6` | `imk.test_lp6_nested_callbacks_serialized_no_duplicate_or_stale_mark` | FAIL (exit 1): nested `commitComposition:` and nested `deactivateServer:` during `setMarkedText("あ")` produced `"ああ"` with `fc.has_marked == true` |
| `LP8` | `imk.test_lp8_inactive_session_passes_keys_through` | FAIL (exit 1): keys sent before initial `activateServer:` and after `deactivateServer:` were consumed (`used == true`), called `selectedRange` and `setMarkedText`, and mutated the field (`前あ後` / `前あ今日ああ後`) |
| `LL2` | `imk.test_ll2_close_during_client_calls_asan` (with `-sanitize:address` and `runtime.heap_allocator()`) | FAIL (exit 250): `AddressSanitizer: heap-use-after-free` in `imk::clear_entry_context` (`session_host.odin:250`) after `imp_will_close` freed `Session_Entry` during `selectedRange`, plus 3–5 further client calls after close (`calls_after_trigger == 3` and `5`) and a 6 B leak |
| `LL3` | `imk.test_ll3_dealloc_off_main_thread_cleans_table_and_safe_lookup` (with `-sanitize:address`) | FAIL (exit 250): `AddressSanitizer: SEGV on unknown address ... in objc_msgSend+0x20` when `lookup_session_client` messaged the freed controller left in `Session_Table` after off-main-thread `release_controller` |

## Built

1. **Core state machine, Quint specification, replay, and coverage mapping (`LP4`, `LP2`)**
   - Updated [core/compose/compose.odin](../../core/compose/compose.odin):
     - Added `@(raven_checked)` `cancel_undo(s: ^Compose) -> Effect` to invalidate saved undo (`undo = 0`, `undoing = false`, `pending_undo = false`) on the first new input including pending romaji bytes (`LP4`).
     - Added `@(raven_checked)` `abort_mark(s: ^Compose) -> Effect` to discard an active composition whose initial client mark was definitively refused (`LP2`), refusing while `pending_insert > 0`.
   - Added unit tests in [core/compose/compose_test.odin](../../core/compose/compose_test.odin) (`test_cancel_undo_and_abort_mark`).
   - Re-extracted [specs/extracted/compose.qnt](../../specs/extracted/compose.qnt) with `raven-ir extract-quint --fragment=advanced`.
   - Updated [specs/compose_spec.qnt](../../specs/compose_spec.qnt) with `CancelUndo` / `AbortMark` actions, independent accounting (`erased'`, `undo_available'`, `pending_enter'`), `settled_prefix`, `transition_contract`, and reachability witnesses `cancel_undo_witness` and `abort_mark_witness` (keeping all 9 existing witnesses and all existing invariants intact).
   - Regenerated [replay/compose/compose_types.gen.odin](../../replay/compose/compose_types.gen.odin) and [replay/compose/compose_adapter.gen.odin](../../replay/compose/compose_adapter.gen.odin) and updated [replay/compose/main.odin](../../replay/compose/main.odin).
   - Updated [coverage/map.json](../../coverage/map.json) with `compose.cancel_undo -> do_cancel_undo`, `compose.abort_mark -> do_abort_mark`, their action tags, and both new witnesses.

2. **Engine undo invalidation and refused-mark abort (`LP4`, `LP2`)**
   - Updated [engine/session_keys.odin](../../engine/session_keys.odin):
     - `handle_char_key` now calls `compose.cancel_undo(&s.comp)` and clears `last_commit_reading`/`last_commit_surface` on the first pending romaji byte (as well as any non-kana input that starts a new composition).
     - Added `session_abort_mark(s: ^Session) -> compose.Effect` routing through `compose.abort_mark` and clearing active composition/pending-romaji buffers when `pending_insert == 0`.
   - Added `test_lp4_pending_romaji_invalidates_undo_and_abort_mark` in [engine/session_test.odin](../../engine/session_test.odin).

3. **Guarded client abort checks, confirmed commit ranges, indeterminate undo reconciliation, and mark state tracking (`LP1`, `LP2`, `LP4`, `LL2`)**
   - Updated [imk/client.odin](../../imk/client.odin) with optional `abort_ctx`/`should_abort` on `Client` and `client_aborted(c)`.
   - Updated [imk/access.odin](../../imk/access.odin):
     - Added `client_aborted(c)` guards before and after client calls in `document_selection`, `read_context`, `read_context_around`, `read_context_side_chars`, `read_context_side_once`, `has_straddling_surrogate_pair`, `read_range_exact`, `undo_commit`, `reconcile_indeterminate_undo`, `set_marked_text_checked`, `clear_marked_text_checked`, and `insert_text_checked` (keeping `document_selection` as the single `Client.selected_range` call site).
     - Extended `insert_text_checked` with `out_range: ^UTF16_Range = nil` to record the confirmed UTF-16 span of an insertion when document access verifies the post-insert cursor endpoint (`LP4`).
     - Extended `undo_commit` with `expected_range: UTF16_Range = NOT_FOUND_RANGE` (enforcing exact range match before touching the client, `LP4`) and `Undo_Result.{target_range, expected_marked, indeterminate}` (`LP1`), preserving `out_ctx` on indeterminate outcomes while keeping the existing prohibition against blind prefix recovery.
     - Added `reconcile_indeterminate_undo`, `set_marked_text_checked`, and `clear_marked_text_checked`.

4. **Per-controller callback serialization, active-session gate, deferred destruction, and weak controller references (`LP1`, `LP2`, `LP4`, `LP6`, `LP8`, `LL2`, `LL3`)**
   - Updated [imk/session_host.odin](../../imk/session_host.odin):
     - Added `Mark_State` (`.None`, `.Active`, `.Unknown`), `in_flight` callback counter, `closed` flag, deferred callback flags (`deferred_commit`, `deferred_deactivate`, `deferred_activate`, `deferred_mode_pending`/`deferred_mode_roman`, `deferred_live_toggles`), `undo_commit_range`/`has_undo_range`, and indeterminate undo state (`undo_indeterminate`, `undo_target_range`, `undo_expected_marked`, `undo_pending_ctx`, client identity).
     - `session_handle_key`, `panel_on_click`, and `panel_on_hover` require `entry.active && !entry.closed` (`LP8`) and refuse nested re-entry while `in_flight > 0` (`LP6`).
     - Nested `session_commit`, `session_deactivate`, `session_activate`, `session_set_mode`, and `session_toggle_live` record deferred work when `in_flight > 0` and drain in order when the outermost callback finishes (`LP6`).
     - `session_table_remove` immediately removes the entry from `st.entries`, marks `entry.closed = true`, unregisters its weak reference, and defers `destroy_session_entry` until `entry.in_flight` drops to `0` (`LL2`). All client calls run through `guarded_client`, immediately stopping further client calls once closed.
     - Indeterminate undo is reconciled before the next key, Return, or focus loss (`reconcile_entry_undo`, `LP1`): resumes if confirmed, closes if commit is confirmed intact, and never lets a new mark overwrite an unresolved one.
     - Definitively refused initial marks call `engine.session_abort_mark`; indeterminate mark states reconcile via `markedRange` before destructive cleanup or Escape/commit; clearing a mark verifies/performs `clear_marked_text_checked` before advancing the engine to `Empty` so visible and internal state stay aligned (`LP2`).
   - Updated [imk/controller_darwin.odin](../../imk/controller_darwin.odin):
     - Bound `objc_initWeak`, `objc_destroyWeak`, `objc_loadWeakRetained`, and `objc_release` and wired them into `Session_Table` (`LL3`).
     - `lookup_session_client` loads the controller via `objc_loadWeakRetained` before using it or test overrides, returning `false` immediately if the controller is gone (`LL3`).
     - `imp_dealloc` off the main thread packs `(g_table_epoch, id)` (with atomic epoch reads/writes) and dispatches `darwin_remove_session_cb` to the main queue without sending `self` (`LL3`).
     - `imp_handle_event` rejects inactive or in-flight sessions before touching `client` or calling `enter_secure_if_needed` (`LP8`, `LP6`).

5. **Tests, ASan integration in `mise run test`, self-test, and design documentation**
   - Added [imk/asan_darwin_test.odin](../../imk/asan_darwin_test.odin) for macOS ASan linkage and updated [tests/test_imk_client.py](../../tests/test_imk_client.py) to compile `imk/client_call.m` with `-fsanitize=address` and run `odin test imk -debug -sanitize:address` with `ASAN_OPTIONS=detect_stack_use_after_return=1` inside `mise run test`.
   - Added comprehensive regression tests `test_lp1_indeterminate_undo_reconciliation`, `test_lp2_mark_tracking_refused_initial_and_failed_clear`, `test_lp4_undo_requires_commit_range_and_invalidates_on_pending_romaji`, `test_lp6_nested_callbacks_serialized_no_duplicate_or_stale_mark`, `test_lp8_inactive_session_passes_keys_through`, `test_ll2_close_during_client_calls_asan` (using `runtime.heap_allocator()` under ASan across all 6 close-during-call cases), and `test_ll3_dealloc_off_main_thread_cleans_table_and_safe_lookup` in [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin). Updated part 1 of `test_ll5_privacy_timer_staggered_deadlines` so it no longer relies on the old `LP4` bug (pending `'k'` keeping prior undo alive) while preserving all `LL5` privacy timer assertions.
   - Added Scenario 12 in [app/konbu/selftest.odin](../../app/konbu/selftest.odin) (`konbu --self-test` now runs `25/25` scenarios).
   - Updated [design-docs/design.md](../../design-docs/design.md) sections 7.1, 7.3, and 12.

6. **Review Fixes (`H1`, `M1`, `M2`, `L1` from `design-docs/reviews/L2-client-state-bugs.md`)**
   - **`H1`**:
     - Updated `imp_menu` ([imk/controller_darwin.odin](../../imk/controller_darwin.odin)) to re-lookup `entry` via `session_table_lookup(&g_session_table, id)` after `enter_secure_if_needed`, returning `nil` if the controller closed during a secure-input `insert_text` (preventing UAF on freed `entry`), and added ASan Case 6 in `test_ll2_close_during_client_calls_asan`.
     - Guarded `enter_secure_if_needed` ([imk/session_host.odin](../../imk/session_host.odin)) and its ObjC callers (`imp_set_value_for_tag`, `imp_menu`, `imp_menu_action` in [imk/controller_darwin.odin](../../imk/controller_darwin.odin)) when `entry.in_flight > 0` so nested callbacks never reentrantly touch `client` or mutate `entry.sess`; added `Session_Entry.deferred_secure_check` drained first in `drain_deferred_callbacks`, and added Case 5 in `test_lp6_nested_callbacks_serialized_no_duplicate_or_stale_mark`.
   - **`M1`**:
     - Updated `flush_pending_commit` (`.Confirmed` branch) and the one-shot insert branch of `apply_step_to_client` in [imk/session_host.odin](../../imk/session_host.odin) to call `clear_entry_mark(entry)` unconditionally on confirmed `insertText:`, so `had_mark_before` is accurately `false` for the new mark after a rollover or prefix-trim commit. Added Part 5 in `test_lp2_mark_tracking_refused_initial_and_failed_clear` covering classic Convert and live sentence-end rollover commits followed by a refused initial mark.
   - **`M2`**:
     - Removed unused `session_table_active_controller`, `Session_Table.on_is_controller_alive`, and `darwin_is_controller_alive` from [imk/session_host.odin](../../imk/session_host.odin) and [imk/controller_darwin.odin](../../imk/controller_darwin.odin) so no raw read of a weak ObjC slot or unretained controller pointer return exists.
   - **`L1`**:
     - Added strict prefix-direction-2 dictionary entry `{"かめ", "かめら", 3, 3, 2000}` in `build_test_mock_dict` and updated Part 3 of `test_lp1_indeterminate_undo_reconciliation` to exercise both mark-created and no-op outcomes for `"かめ"` / `"かめら"` across typing, Return, and focus loss.

7. **Merge Resolution with `main` (`L8-true-coverage` `LE10` provenance tracking)**
   - Resolved merge conflicts in [specs/compose_spec.qnt](../../specs/compose_spec.qnt) preserving both `L2-client-state-bugs` (`CancelUndo`, `AbortMark`, `saw_cancel_undo`, `saw_abort_mark`, `cancel_undo_witness`, `abort_mark_witness`) and `main`'s `LE10` provenance tracking (`normal_start`, `req_issued_gen`, `space_converted_gen`, `round2_requested_gen`, `init_normal`, `classic_after_space_traceTest`, `round2_fail_traceTest`).
   - Added provenance ghost-state updates to `do_cancel_undo` and `do_abort_mark`, and added `saw_cancel_undo' = false` and `saw_abort_mark' = false` to `init_normal`.
   - Regenerated [replay/compose/compose_types.gen.odin](../../replay/compose/compose_types.gen.odin) and [replay/compose/compose_adapter.gen.odin](../../replay/compose/compose_adapter.gen.odin) via `python3 -B vendor/raven/quint-odin/codegen.py generate replay/compose/raven.model.json`.

## Commands Run and Results

| Command | Result | Details |
|---|---|---|
| `python3 -B vendor/raven/quint-odin/codegen.py check replay/compose/raven.model.json` | PASS (exit 0) | `codegen: 2 files up to date` after regeneration |
| `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native bin/raven-ir check-quint --fragment=advanced core/compose specs/extracted/compose.qnt` | PASS (exit 0) | `ok specs/extracted/compose.qnt is the extraction of core/compose` |
| `quint typecheck specs/compose_spec.qnt && quint test specs/compose_spec.qnt --main compose_spec --backend rust --seed 42` | PASS (exit 0, 192 ms) | `2 passing`: `classic_after_space_traceTest`, `round2_fail_traceTest` |
| `python3 -B -m unittest tests.coverage_negative.CoverageNegativeTests.test_29_le10_compose_witness_provenance` | PASS (exit 0, 6.98 s) | Confirmed LE10 provenance guard and deterministic traces on merged `compose_spec.qnt` |
| Focused `compose_spec` witness check (all 11 witnesses via `scripts/coverage.py` `run_witness`, `--max-samples 5000 --max-steps 40 --seed 42`) | PASS (exit 0, 11 s) | All 11/11 witnesses violated/reached, including `cancel_undo_witness`, `abort_mark_witness`, `classic_after_space_witness`, and `round2_fail_applies_round1_witness` |
| Focused `core/compose` replay, branch coverage, and fault probes (`300` traces, `50` steps, `seed 42`) | PASS (exit 0) | `17/17` action tags reached; `Replayed 300 traces (compose) leaks=0 bad_frees=0`; `124/124` (`100.00%`) branches reached (`0` missed); `cancel_undo` and `abort_mark` fault probes passed |
| `timeout -k 5 900 mise exec -- quint verify specs/compose_spec.qnt --main compose_spec --invariant safe --max-steps 4` | PASS (exit 0, 255.8 s) | Apalache depth-4 proof of `safe` (28 VCs, 17 transitions): `[ok] No violation found` |
| `timeout -k 5 600 mise run verify:packages` | PASS (exit 0, 3.27 s) | Darwin imports checked in 104 production files; all package boundaries OK |
| `timeout -k 5 600 mise run verify:safety` | PASS (exit 0, 2.58 s) | `odin safety: 143 files, 0 findings`; 6/6 checker tests, 7/7 safety example tests |
| `timeout -k 5 900 mise run dict:build` | PASS (exit 0, 7.24 s) | Deterministic `.raven/konbu.dict` (`75.51 MB`), verified against all 1,281,963 source entries |
| `timeout -k 5 900 mise run bundle` | PASS (exit 0, 4.15 s) | Built and ad-hoc signed `bin/Konbu.app` |
| `timeout -k 5 900 mise run bundle:check` | PASS (exit 0, 0.98 s) | Plist, notices, codesign, system-only linkage, and `konbu --self-test` (`selectors=12/12 lifecycle=OK typing=50/50 scenarios=25/25 panel=3/3 path_ok_failures=0`) |
| `timeout -k 5 600 mise run test` | PASS (exit 0, 228.22 s) | Full offline suite: `verify:packages`, `verify:safety`, `build:ir`, all Python suites, all pooled Odin groups (`core/compose`, `engine`), serialized `imk` (debug + ASan + release, 42/42 each), `worker` (normal + ASan + TSan, 9/9 each), `panel` (5/5), `konbu-ui` (5/5 + smoke), and `tests/coverage_negative.py` (30/30 including `test_29_le10_compose_witness_provenance`) |
| `mise run coverage` | Not run (per `.raven/workflow/current.json`) | Full cross-package `mise run coverage` is deferred to the workflow verification step immediately following this turn |

## Unverified

- Full `mise run coverage` across all 9 `core/` packages was not run in this turn per `.raven/workflow/current.json` (run by the workflow next).
- Live macOS application behavior under a real `IMKServer` (actual third-party app reentrant callbacks, real off-main-thread controller deallocation, or real client `NSException`s during `setMarkedText`/`markedRange`) cannot be verified without installing and registering `Konbu.app` (deferred to owner manual check per `docs/manual-check.md`).

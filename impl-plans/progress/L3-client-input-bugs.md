# L3-client-input-bugs Progress

## Summary

Fixed all eight findings in scope for `L3-client-input-bugs`:
- Platform logic findings: **LP3**, **LP5**, **LP7**, **LP9**, **LP10**, **LP11** (`design-docs/reviews/astra-6.3-logic/platform.md`)
- Lifetime & privacy findings: **LL4**, **LL5** (`design-docs/reviews/astra-6.3-logic/lifetime.md`)

Every finding was first reproduced with a failing test against the unfixed code, then fixed at its root cause and verified across debug and release `imk` suites, `konbu --self-test` on the real Mozc dictionary, `mise run verify:safety`, `mise run verify:packages`, `mise run bundle`, `mise run bundle:check`, `mise run test`, and `mise run coverage`.

## Reproduction on Unfixed Code (Before Fix)

Running `python -B tests/test_imk_client.py` with the 8 new regression tests against the unfixed code produced 8/8 expected failures (all 21 existing tests passed):

| Finding | Reproduction Test | Failure on Old Code |
|---|---|---|
| **LP3** | `imk.test_lp3_sdk_input_mode_property_tag` | `expected entry.roman_mode to be true`, `expected !fc.has_marked to be true`, `expected fc.insert_text_calls to be 1, got 0`, `expected fake_client_text(&fc) to be あい, got あいい` (SDK tag `'imim'` ignored because implementation checked `'immd'`) |
| **LP5** | `imk.test_lp5_replace_exact_ignored_range_guards` | `expected rep1.status != .Ok to be true` across all 5 cases (`取扱いです` cursor-at-end, `取扱いです` whole-selection, `です取扱い` EOF, `あああ` identical neighbors, `😀取扱いです🎉` emoji) |
| **LP7** | `imk.test_lp7_field_switch_clears_bos_state` | `expected entry.sess.bos_rid to be 0, got 3`, `expected fake_client_text(&fc_b) to be 橋, got 箸` |
| **LP9** | `imk.test_lp9_multichar_key_events` | `expected fake_client_text(&fc) to be が, got か` (decomposed `か\u3099` dropped combining mark); `expected !used to be true` on `"abc"`, `"👨‍👩‍👧‍👦"`, and 80-byte `"a"*80` (prefix consumed, suffix discarded) |
| **LP10** | `imk.test_lp10_context_rollover_prefix_and_undo` | Classic rollover `got 左😀` (expected `左😀あ`, `context_read_calls` 1 vs 2); sentence rollover `got 左😀` (expected `左😀あ。`, `context_read_calls` 1 vs 2); cap trim `len(entry.ctx_left) > 0` failed; undo `entry.has_context` false (`ctx_left=""`, `ctx_right=""`) |
| **LP11** | `imk.test_lp11_context_adjacency_and_40_chars` | Left gap `expected ctx.left to be "", got 甲乙`; mirrored right gap `expected ctx.right to be "", got 丁戊`; `"文脈"+20*"😀"` truncated to `20*"😀"`; `20*"😀"+"文脈"` truncated to `20*"😀"`; `40*"😀"` / `40*"🎉"` truncated to 20 each |
| **LL4** | `imk.test_ll4_secure_input_all_entry_points` | `expected entry.sess.comp.secure to be true`, `expected !fc.has_marked to be true`, `expected fc.insert_text_calls to be 1, got 0`, `expected fc.set_marked_calls to be 4, got 5` (Tab ignored secure input; menu toggle still called `setMarkedText`) |
| **LL5** | `imk.test_ll5_privacy_timer_without_key` | `expected !entry.undo_available to be true`, `last_commit_surface` stayed `"今日"`, `last_commit_reading` stayed `"きょう"`; open-composition `entry.has_context` stayed true with `ctx_left="左右秘密今日"` after 61 s and run-loop pump |

## Root Causes & Fixes Implemented

1. **LP3 — SDK input mode property tag & exact plist mode matching**
   - `imk/client_call.m`: Added compile-time `_Static_assert` checks against `<Carbon/Carbon.h>` for `kTextServiceInputModePropertyTag == 0x696D696D` (`'imim'`) and `kTSMDocumentSupportDocumentAccessPropertyTag == 0x64617079` (`'dapy'`), plus exported `konbu_sdk_input_mode_property_tag()`.
   - `imk/client_darwin.odin`: Exposed `sdk_input_mode_property_tag()` binding `konbu_sdk_input_mode_property_tag`.
   - `imk/controller_darwin.odin`: Fixed `TEXT_SERVICE_INPUT_MODE_TAG` from `0x696D6D64` (`'immd'`) to `0x696D696D` (`'imim'`).
   - `imk/session_host.odin`: Defined `INPUT_MODE_JAPANESE` and `INPUT_MODE_ROMAN` matching `app/bundle/Info.plist`, and restricted `session_set_mode` to exact matches (ignoring unrelated tags/mode strings).

2. **LP5 — Strengthened replacement confirmation guard**
   - `imk/access.odin`: Extended `replace_exact` to capture before `insert_text` and confirm after `insert_text`:
     - Exact replacement text at `after = {target.location, new_u16}`.
     - Bounded left neighbor ending at `target.location` (`REPLACE_GUARD_UNITS = 16`).
     - Bounded right neighbor starting at `target.location + target.length` (including EOF detection under both clamping and `throw_past_end` clients via binary-search fallback), verified at `after.location + after.length`.
     - Bounded guard for any disjoint pre-existing selection (clamped before `target.location` when preceding `target`), verified at its UTF-16-shifted location.
     - Post-write `document_selection` sanity check rejecting the ignored-range signature (`post_sel == {sel.location + new_u16, 0}` when `sel.location != target.location`).
   - `design-docs/design.md`: Documented the strengthened replacement guard in §10.4.

3. **LP7 — Clear cross-field linguistic state on focus transitions**
   - `engine/session.odin`: Added `session_clear_field_context` to clear `bos_rid` and reset the engine lattice cache when empty without disturbing session ID, mode settings, or generation monotonicity.
   - `imk/session_host.odin`: Called `engine.session_clear_field_context` in both `session_deactivate` (after resolving focus commit) and `session_activate` (when transitioning from inactive to active).
   - `app/konbu/selftest.odin`: Added real-dictionary Scenario 9 verifying `kyou` in field A -> deactivate -> empty field B -> `hashi` yields identical output to a fresh controller (`橋`).

4. **LP9 — Complete handling or complete pass-through for multi-character key events**
   - `imk/key_darwin.odin`: Fixed `copy_nsstring_utf8` to pass `&remaining` to `getBytes:maxLength:usedLength:encoding:options:range:remainingRange:` and require `remaining.length == 0` so strings exceeding the local buffer are never silently truncated.
   - `imk/key_darwin.odin`: Updated `translate_nsevent` to inspect the full event string; when multi-scalar, it canonically normalizes via `[NSString precomposedStringWithCanonicalMapping]` (so decomposed kana such as `か\u3099` and `は\u309A` compose cleanly to `が` and `ぱ`) and passes through untouched (`ok = false`) whenever the normalized string is still multi-scalar (e.g. `"abc"`, emoji ZWJ sequences) or exceeds the buffer.

5. **LP10 — Context tracking across rollover commits, prefix commits, and undo**
   - `engine/session.odin` & `engine/session_keys.odin`: Made composition-boundary transitions explicit on `Step_Output` (`started_new_composition`, `prefix_committed`) for classic/choose rollovers (both kana and pending ASCII), sentence-end rollovers, max-reading rollovers, and cap prefix trims.
   - `imk/session_host.odin`: In `apply_step_to_client`, refreshes context via `read_context` between a confirmed rollover `insert_text` (which clears the old mark) and the new `set_marked_text`, and advances cached `ctx_left` (clamped to 40 trailing Unicode characters) on confirmed cap prefix commits without reading the document while text is marked.
   - `imk/access.odin` & `imk/session_host.odin`: Extended `undo_commit` with optional `out_ctx: ^Context_Result` to read surrounding context around the verified commit `target` strictly *before* calling `set_marked_text`, installing it on `Session_Entry` only when undo returns `.Ok`.

6. **LP11 — Strict cursor adjacency and up to 40 Unicode characters per context side**
   - `imk/client.odin` & `imk/access.odin`: Added `CONTEXT_MAX_CHARS = 40` and `CONTEXT_MAX_UTF16_UNITS = 80`.
   - `imk/access.odin`: Replaced blanket `within_one` tolerance with surrogate-demonstrated cursor tolerance: `actual_end == req_end + 1` (left) or `actual_start == req_start - 1` (right) requires the returned boundary units to form a surrogate pair; `actual_end == req_end - 1` or `actual_start == req_start + 1` requires probing `{boundary - 1, 2}` to demonstrate a straddling surrogate pair, rejecting BMP gaps on both sides.
   - `imk/access.odin`: When the initial 40-unit read contains supplementary characters (`surrogate_pairs > 0`) and yields fewer than 40 scalars with more units available, performs one bounded wider read up to 80 UTF-16 units (falling back to pass 1 on `throw_past_end`) and trims from the far end to at most 40 Unicode scalars.
   - `design-docs/design.md`: Updated §10.4 context rule table to reflect demonstrated surrogate tolerance and up to 40 Unicode characters (up to 80 UTF-16 units).

7. **LL4 — Unified secure-input guard across all entry points and buffer scrubbing**
   - `engine/session.odin`: Added `session_scrub_buffers` to clear `out_inserted`, `out_inserted_read`, and inactive `out_marked`, `out_pending`, `reading_buf`, `last_commit_surface`, `last_commit_reading`.
   - `imk/session_host.odin`: Added `enter_secure_if_needed` (commits open composition once, scrubs engine buffers, hides panel, clears privacy state) and called it in `session_handle_key`, `session_activate`, `session_set_mode`, `session_toggle_live`, `panel_on_click`, and `panel_on_hover`. Under secure input, mode and live-toggle update settings without touching the client.
   - `imk/controller_darwin.odin`: Called `enter_secure_if_needed` at the start of `imp_handle_event` (before `translate_nsevent`, covering Tab, F5/function keys, and multi-char events), `imp_menu`, `imp_set_value_for_tag`, and `imp_activate_server`.

8. **LL5 — Main-queue 60-second privacy timer without further keys & stale-timer generation guard**
   - `imk/client_call.m` & `imk/controller_darwin.odin`: Added ARC-safe libdispatch main-queue timer wrappers (`konbu_privacy_timer_create`, `konbu_privacy_timer_arm`, `konbu_privacy_timer_disarm`, `konbu_privacy_timer_destroy`) wired to `Session_Table` on `runtime_init` / `runtime_destroy` (zero heap allocations on timer context).
   - `imk/session_host.odin`: Added monotonic per-store privacy generations (`undo_privacy_gen`, `ctx_privacy_gen`), `session_privacy_timer_fire(st, id, gen)` (stale older timer generations clear nothing newer), and `session_expire_all_privacy(st)`. Cleared open-composition context after 60 s alongside undo (keeping the open composition itself intact) so design §13 holds without exception.
   - `design-docs/design.md`: Updated §13 to record the unified secure-input entry points, buffer scrubbing, and 60-second main-queue privacy timer.

## Review Fixes Addressed (`design-docs/reviews/L3-client-input-bugs.md`)

1. **M1 — Shared privacy timer earliest-deadline scheduling (LL5)**
   - `imk/session_host.odin` (`schedule_privacy_timer`, `sync_privacy_timer_after_clear`, `has_any_pending_privacy`) and `imk/controller_darwin.odin` (`darwin_arm_privacy_timer`, `darwin_schedule_privacy_timer`, `darwin_privacy_timer_cb`): Compute the earliest remaining deadline across all pending undo and context items in `Session_Table` via `session_expire_all_privacy(st)` before arming `g_privacy_timer`, disarming immediately whenever nothing remains pending. Moved the 10 ms synthetic-clock clamp into `darwin_arm_privacy_timer` so `on_schedule_privacy` and `Session_Table.last_privacy_delay_ns` always reflect the exact earliest remaining deadline.
   - `imk/controller_darwin_test.odin` (`test_ll5_privacy_timer_staggered_deadlines`): Added regression tests for staggered single-session deadlines (Enter commit at t=0 s, pending consonant `'k'` at t=50 s, Backspace at t=51 s) and staggered two-session deadlines (Session A at t=0 s, Session B at t=50 s), verifying the scheduled delay preserves the earlier 10 s / 9 s remaining deadline rather than resetting to 60 s, expires Session A at t=61 s while re-arming 49 s for Session B, and disarms after Session B expires.

2. **M2 — Scrub invalidated undo buffers and consumed `out_inserted` / `out_inserted_read` (LL5)**
   - `engine/session_keys.odin` (`feed_kana_to_compose`): Reset `last_commit_reading` and `last_commit_surface` as soon as `compose.type_kana` clears `comp.undo = 0`.
   - `imk/session_host.odin` (`session_handle_key`, `handle_session_undo`, `session_commit`, `panel_on_click`, `panel_on_hover`): Clear empty-composition context before updating undo state, call `clear_entry_undo(entry)` whenever `entry.sess.comp.undo == 0`, call `engine.session_scrub_buffers(&entry.sess)` after `apply_step_to_client` consumes `out`, and call `sync_privacy_timer_after_clear(st)` so invalidated undo buffers and already-inserted output strings never persist in memory.
   - `imk/controller_darwin_test.odin` (`test_ll5_invalidated_undo_and_inserted_buffers_scrubbed`): Added regression tests covering Enter commit `"今日"` -> type `'a'` -> cancel via Backspace and Escape/Escape (verifying `last_commit_surface`, `last_commit_reading`, `out_inserted`, `out_inserted_read`, `out_marked`, `out_pending`, and `reading_bytes` are empty and timer disarmed), plus classic rollover and cap-prefix commits leaving `out_inserted` / `out_inserted_read` empty.

3. **L1 — Secure input check at the start of `imp_menu_action` (LL4)**
   - `imk/controller_darwin.odin` (`imp_menu_action`): Resolved the transient client and called `enter_secure_if_needed(&g_session_table, id, client)` before dispatching any menu tag (including `.Commit_Composition` and `.Open_Settings`), skipping redundant `session_commit` when `enter_secure_if_needed` already committed and scrubbed under secure input.
   - `imk/controller_darwin_test.odin` (`test_ll4_secure_input_all_entry_points`): Extended the entry-point loop with cases 4 (`.Commit_Composition`) and 5 (`.Open_Settings`) where the menu is built before secure input activates and invoked after secure input activates, verifying single commit, `comp.secure == true`, and scrubbed buffers.

## Changed Files

- `engine/session.odin`
- `engine/session_keys.odin`
- `imk/client.odin`
- `imk/client_call.m`
- `imk/client_darwin.odin`
- `imk/access.odin`
- `imk/access_test.odin`
- `imk/key_darwin.odin`
- `imk/session_host.odin`
- `imk/controller_darwin.odin`
- `imk/controller_darwin_test.odin`
- `app/konbu/selftest.odin`
- `design-docs/design.md`
- `impl-plans/progress/L3-client-input-bugs.md`

## Verification Commands & Results

All commands were run in the foreground from the lane checkout root (`/Users/taco/gits/tacogips/konbu-lanes/a/konbu`):

1. `python3 -B tests/test_imk_client.py` (post review-fix): **PASS** (exit 0)
   - Static guards (`check_no_logging`, `check_single_selected_range_caller`): PASS
   - `[imk debug]` (`clang -O0 -g -Wall -Wextra -Werror` + `odin test imk -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_INLINE=true`): **31/31 tests passed**, 0 bad memory/leaks
   - `[imk release]` (`clang -O2 -Wall -Wextra -Werror` + release `odin test imk`): **31/31 tests passed**, 0 bad memory/leaks
2. `python3 -B .agents/odin-safety/check.py --strict imk/controller_darwin.odin imk/session_host.odin engine/session_keys.odin`: **PASS** (exit 0) — `3 files, 0 findings`
3. `mise run verify:safety`: **PASS** (exit 0; log: `.raven/workflow/l3-review-fix.log`) — `131 files, 0 findings`, 6 Python tests + 7 Odin safety tests OK
4. `mise run verify:packages`: **PASS** (exit 0; log: `.raven/workflow/l3-review-fix.log`) — `Darwin imports checked in 96 production files`, all dependency rules passed
5. `mise run bundle`: **PASS** (exit 0; log: `.raven/workflow/l3-review-fix.log`) — built & ad-hoc signed `bin/Konbu.app`
6. `mise run bundle:check`: **PASS** (exit 0; log: `.raven/workflow/l3-review-fix.log`) — plist, notices, codesign, system-only linked libraries, and bundled `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=23/23 panel=3/3 path_ok_failures=0`
7. `mise run test`: **PASS** (exit 0; log: `.raven/workflow/l3-review-fix.log`) — all offline suites, pooled & serialized Odin test groups (including `imk` 31/31 debug+release, `worker` ASan+TSan, `panel`, `konbu-ui`), and 23/23 `coverage_negative.py` tests passed
8. `mise run coverage`: **PASS** (exit 0; log: `.raven/workflow/l3-review-fix.log`, report: `.raven/coverage/report.json`) — `passed=true`, `failures=[]`, `core_entries_pct=100.0`, `core_mapped_pct=100.0`, `mapped_passed_pct=100.0`, `obligations_covered_pct=100.0`, `procs_with_killed_mutant_pct=100.0`, `mutants_killed_pct=99.41`, `equivalent_mutants_pct=0.0`, `model_actions_reached_pct=100.0`, `quint_branches_reached_pct=98.68`, `Core lines: 2072/35306 (5.9%)`

## Unverified / Out of Scope for Automated Lane Checks

- Live installation into `~/Library/Input Methods`, macOS input-source registration, running an active `IMKServer`, and interactive testing inside real macOS applications (e.g. TextEdit, Safari, Microsoft Office, real macOS password fields with OS-managed `IsSecureEventInputEnabled`), which are forbidden during automated runs by repository rules and require manual owner verification per `docs/manual-check.md`.
- Real 60-second wall-clock idle expiry without clock override (the main-queue `dispatch_source_t` timer path was verified live on the macOS main run loop with the injected monotonic test clock and short timer interval).

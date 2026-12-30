# Independent Implementation Review: L3-client-input-bugs

Date: 2026-12-28  
Slice: `L3-client-input-bugs` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/L3-client-input-bugs.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R2, R4, R5, R9), [design.md](../design.md) (Sections 7.3, 10.4, 12, 13, 15), [platform.md](astra-6.3-logic/platform.md) (LP3, LP5, LP7, LP9, LP10, LP11), [lifetime.md](astra-6.3-logic/lifetime.md) (LL4, LL5), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

All eight findings in scope (LP3, LP5, LP7, LP9, LP10, LP11, LL4, LL5) and all three items from the prior review (M1 staggered shared-timer deadlines, M2 invalidated undo and consumed insert buffer scrubbing, L1 `imp_menu_action` secure-input check) are resolved at their root causes, covered by deterministic regression tests with zero memory leaks, and backed by fresh passing verification and coverage runs.

---

## Findings

None.

### Resolution of Prior Review Findings

- **M1 (Resolved)**: `schedule_privacy_timer`, `sync_privacy_timer_after_clear`, `darwin_arm_privacy_timer`, `darwin_schedule_privacy_timer`, and `darwin_privacy_timer_cb` ([imk/session_host.odin:245-275,553-582](../../imk/session_host.odin#L245-L275), [imk/controller_darwin.odin:103-163](../../imk/controller_darwin.odin#L103-L163)) compute the earliest remaining deadline across all pending undo and context items in `Session_Table` via `session_expire_all_privacy` before arming `g_privacy_timer`, and disarm when nothing remains pending. The 10 ms synthetic-clock clamp now lives strictly inside `darwin_arm_privacy_timer`, so `Session_Table.last_privacy_delay_ns` and `on_schedule_privacy` observe the exact earliest deadline. Verified by `test_ll5_privacy_timer_staggered_deadlines` ([imk/controller_darwin_test.odin:2063-2195](../../imk/controller_darwin_test.odin#L2063-L2195)) covering both single-session staggered deadlines (Enter commit at t=0 s, pending `'k'` at t=50 s, Backspace at t=51 s) and two-session staggered deadlines (Session A at t=0 s, Session B at t=50 s).
- **M2 (Resolved)**: `feed_kana_to_compose` ([engine/session_keys.odin:211-214](../../engine/session_keys.odin#L211-L214)) resets `last_commit_reading` and `last_commit_surface` as soon as `compose.type_kana` clears `comp.undo == 0`. `session_handle_key`, `session_commit`, `panel_on_click`, and `panel_on_hover` ([imk/session_host.odin:684-690,790-838,1138-1189](../../imk/session_host.odin#L1138-L1189)) clear empty-composition context before updating undo state, call `clear_entry_undo` whenever `comp.undo == 0`, call `engine.session_scrub_buffers` immediately after `apply_step_to_client` consumes `out`, and resync the privacy timer when privacy state clears. Verified by `test_ll5_invalidated_undo_and_inserted_buffers_scrubbed` ([imk/controller_darwin_test.odin:2198-2305](../../imk/controller_darwin_test.odin#L2198-L2305)) covering Enter -> `'a'` -> Backspace / Escape-Escape, classic rollover, and cap-prefix commits.
- **L1 (Resolved)**: `imp_menu_action` ([imk/controller_darwin.odin:704-740](../../imk/controller_darwin.odin#L704-L740)) resolves the transient client and calls `enter_secure_if_needed(&g_session_table, id, client)` before dispatching any menu tag, skipping a redundant `session_commit` on `.Commit_Composition` when secure input already committed and scrubbed. Verified by cases 4 (`.Commit_Composition`) and 5 (`.Open_Settings`) in `test_ll4_secure_input_all_entry_points` ([imk/controller_darwin_test.odin:1872-1940](../../imk/controller_darwin_test.odin#L1872-L1940)).

---

## Acceptance Check

1. **Each finding reproduced on old code and recorded in progress file**: **Met.** [impl-plans/progress/L3-client-input-bugs.md](../../impl-plans/progress/L3-client-input-bugs.md) records the pre-fix failure output for all 8 regression tests.
2. **LP3 — SDK input mode property tag & exact plist mode matching**: **Met.** `_Static_assert` in [imk/client_call.m:11](../../imk/client_call.m#L11) verifies `kTextServiceInputModePropertyTag == 0x696D696D` (`'imim'`) and exports `konbu_sdk_input_mode_property_tag()`; [imk/session_host.odin:14-15,693-712](../../imk/session_host.odin#L14-L15) matches `app/bundle/Info.plist` identifiers verbatim; `test_lp3_sdk_input_mode_property_tag` sends the SDK constant via Objective-C and verifies commit-once, Roman pass-through, unrelated tag/mode ignore, and switch-back; Scenario 10 in [app/konbu/selftest.odin:605-635](../../app/konbu/selftest.odin#L605-L635) verifies the bundled path.
3. **LP5 — Strengthened replacement confirmation guard**: **Met.** `replace_exact` ([imk/access.odin:400-544](../../imk/access.odin#L400-L544)) captures and confirms exact replaced text, bounded left/right neighbors (including EOF under clamping and `throw_past_end`), disjoint selection snapshots, and post-write selection. All 8 cases in `test_lp5_replace_exact_ignored_range_guards` pass without weakening cooperating-client behavior.
4. **LP7 — Cross-field linguistic state cleared on focus transitions**: **Met.** `engine.session_clear_field_context` ([engine/session.odin:452-458](../../engine/session.odin#L452-L458)) clears `bos_rid` and resets the engine lattice cache on `session_deactivate` and `session_activate` while preserving session ID and generation monotonicity. Verified by `test_lp7_field_switch_clears_bos_state` and real-dictionary Scenario 9 in [app/konbu/selftest.odin:558-603](../../app/konbu/selftest.odin#L558-L603).
5. **LP9 — Complete handling or complete pass-through for multi-character key events**: **Met.** `copy_nsstring_utf8` checks `remaining.length == 0` ([imk/key_darwin.odin:49-65](../../imk/key_darwin.odin#L49-L65)), and `translate_nsevent` canonically normalizes multi-scalar strings via `precomposedStringWithCanonicalMapping` ([imk/key_darwin.odin:166-184](../../imk/key_darwin.odin#L166-L184)), consuming only single composed scalars (`か\u3099` -> `が`, `は\u309A` -> `ぱ`) and passing `"abc"`, ZWJ emoji, and >64-byte strings through untouched (`test_lp9_multichar_key_events`).
6. **LP10 & LP11 — Context rollover/prefix/undo, strict cursor adjacency, and 40 chars with emoji**: **Met.** `Step_Output.started_new_composition` and `prefix_committed` make boundaries explicit; `apply_step_to_client` refreshes context between confirmed rollover `insert_text` and `set_marked_text` and advances `ctx_left` (clamped to 40 Unicode scalars) on cap prefix trim without reading the document while marked; `undo_commit` captures context around `target` strictly before `set_marked_text` and populates `out_ctx` only on `.Ok`; `read_context_side_once` requires demonstrated surrogate pairs for `±1` cursor adjustment and rejects BMP gaps on both sides; `read_context_side_chars` performs a bounded 80-unit pass when supplementary pairs appear and trims from the far end to 40 scalars (`test_lp10_context_rollover_prefix_and_undo`, `test_lp11_context_adjacency_and_40_chars`).
7. **LL4 — Unified secure-input guard & buffer scrubbing**: **Met.** `enter_secure_if_needed` runs before event translation (`imp_handle_event`), menu build (`imp_menu`), menu action (`imp_menu_action`), mode change (`imp_set_value_for_tag`), activation (`imp_activate_server`), keys, live toggle, and panel hover/click; commits once, hides panel, clears privacy state, and scrubs engine buffers (`test_ll4_secure_input_all_entry_points`).
8. **LL5 — 60-second privacy timer without further keys & stale timer guard**: **Met.** ARC-safe main-queue `dispatch_source_t` timer ([imk/client_call.m:287-323](../../imk/client_call.m#L287-L323)) schedules the earliest pending deadline across all sessions and items, expires undo and open-composition context after 60 s without further keys, disarms when empty, scrubs invalidated undo and consumed insert buffers immediately, and rejects stale timer generations (`test_ll5_privacy_timer_without_key`, `test_ll5_privacy_timer_staggered_deadlines`, `test_ll5_invalidated_undo_and_inserted_buffers_scrubbed`). [design-docs/design.md](../design.md) §13 documents the exact 60 s rule for both undo and open-composition context.
9. **No weakened tests, thresholds, or proofs, and no coverage regression**: **Met.** See Formal Coverage Assessment below.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`2026-12-28 16:00:58`, strictly newer than all source edits) and `.raven/workflow/verify.log` (`2026-12-28 16:01:18`):

- **Overall (8 `core/*` packages, 59 procedures, 0 exemptions)**:
  - `passed`: `true` (`failures = []`)
  - `core_entries_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`59/59`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`71/71`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.41%` (`169/170`, `0` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.00%` (threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`59/59`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`21/21`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.68%` (`150/152`, threshold `>= 95.0%`)
  - `core_lines`: `2072/35306` (`5.87%`)
- **Lean (6 packages, 38/38 procedures mapped, 0 exemptions, all extractions fresh)**:
  - `core/dict`: `8` procs, `13/13` thms, `8/8` `no_fault`, `21/22` mutants (1 pre-existing survivor in `dict.find_value`)
  - `core/kana`: `5` procs, `7/7` thms, `5/5` `no_fault`, `15/15` mutants
  - `core/lattice`: `9` procs, `11/11` thms, `9/9` `no_fault`, `26/26` mutants
  - `core/rank`: `4` procs, `5/5` thms, `4/4` `no_fault`, `8/8` mutants
  - `core/segs`: `5` procs, `5/5` thms, `5/5` `no_fault`, `15/15` mutants
  - `core/text`: `7` procs, `9/9` thms, `7/7` `no_fault`, `21/21` mutants
  - Total: `50/50` theorems, `38/38` `no_fault` obligations, `106/107` mutants killed (`99.07%`).
- **Quint (2 packages, 21/21 procedures mapped, 0 exemptions, all extractions fresh)**:
  - `core/compose`: `14` procs, Apalache depth `4` (`apalache_ok = true`), `14/14` actions, `100/102` branches (`98.04%`), `7/7` witnesses, `14/14` fault probes, `42/42` mutants
  - `core/request`: `7` procs, Apalache depth `7` (`apalache_ok = true`), `7/7` actions, `50/50` branches (`100.0%`), `3/3` witnesses, `7/7` fault probes, `21/21` mutants
  - Total: `21/21` actions (`100.0%`), `150/152` branches (`98.68%`), `10/10` witnesses, `21/21` fault probes, `63/63` mutants killed (`100.0%`).
- **Assessment**: No coverage regression, zero exemptions, and no weakened theorems, invariants, witnesses, fault probes, thresholds ([coverage/thresholds.json](../../coverage/thresholds.json)), or map entries ([coverage/map.json](../../coverage/map.json)); `23/23` negative coverage tests pass in `verify.log`. All changes in this slice reside outside `core/` (`imk/`, `engine/`, `app/konbu/`, `design-docs/design.md`).

---

## Independent Verification Run

- `python3 -B tests/test_imk_client.py`: exit `0` (static no-logging & single-`selectedRange`-caller guards PASS; `imk` debug `31/31` in `655.395 ms` and release `31/31` in `782.634 ms`, 0 bad memory/leaks).
- `python3 -B scripts/bundle.py check --app bin/Konbu.app --typing eval/typing.tsv`: exit `0` (`Info.plist`, notices, ad-hoc codesign, system-only linked libraries, and `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=23/23 panel=3/3 path_ok_failures=0`).
- `python3 -B .agents/odin-safety/check.py --strict imk/access.odin imk/client.odin imk/client_darwin.odin imk/controller_darwin.odin imk/key_darwin.odin imk/session_host.odin engine/session.odin engine/session_keys.odin app/konbu/selftest.odin`: exit `0` (`9 files, 0 findings`).
- `python3 -B scripts/verify_packages.py`: exit `0` (`Darwin imports checked in 96 production files`).
- Checked for `.main-version` files and conflict markers across the checkout: none found.
- Only `design-docs/reviews/L3-client-input-bugs.md` was written during this review.

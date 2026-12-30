# I1-commit-safety Progress

Date: 2026-12-28  
Slice: `I1-commit-safety` — No lost text when an application refuses an insertion (P1 of `design-docs/reviews/astra-6.3/platform.md`, T4 of `design-docs/reviews/astra-6.3/typing.md`)

## Built

1. **Staged commit & score acceptance rules in `core/compose` (P1 + T4)**
   - Updated [core/compose/compose.odin](../../core/compose/compose.odin):
     - Added `Commit_Result` (`Confirmed`, `Failed`, `Unknown`), `Compose.pending_insert` (`0..=64`), `Compose.pending_undo`, and `Effect.accepted`.
     - Added `@(raven_checked)` transition `commit_done(s, status)`:
       - `.Confirmed` clears `pending_insert` and offers `undo` iff `pending_undo` was set (from an `enter` commit with no intervening edit/finish/secure).
       - `.Failed` keeps `pending_insert` and `pending_undo` intact for retry and offers no undo.
       - `.Unknown` clears `pending_insert` and `pending_undo` without offering undo and without blind retry.
     - Updated commit-producing transitions (`enter`, `finish`, `trim`, commit-first `type_kana`) to stage `pending_insert` without setting `undo` until `commit_done(.Confirmed)`, and to keep active text intact without starting a second overlapping commit while `pending_insert > 0`.
     - Updated `set_secure(true)` to clear any unconfirmed `pending_insert` without emitting `eff.insert` (preventing any write under secure input) while preserving the single non-staged flush when transitioning from a clean non-secure composition.
     - Updated `scores` to report `eff.accepted = true` whenever a score result is accepted and `false` otherwise, so the shell never reimplements score acceptance.
     - Removed redundant dead checks/writes in `type_kana`, `enter`, `trim`, and `undo_done` and matched `settle`'s guard style to the rest of the package.
   - Re-extracted [specs/extracted/compose.qnt](../../specs/extracted/compose.qnt) via `raven-ir extract-quint --fragment=advanced`.
   - Updated [specs/compose_spec.qnt](../../specs/compose_spec.qnt):
     - Added `CommitDone(m::Commit_Result)` / `do_commit_done`, independent ghost counters `unknown_inserted`, `pending_enter`, `pending_failed_once`, and invariants `pending_commit_safe`, strengthened `no_text_lost` (`typed + restored == inserted + unknown_inserted + erased + st.reading + st.pending_insert`), `undo_once`, `empty_is_empty`, `secure_silent`, `bounded`, and `transition_contract`.
     - Added reachability witnesses `commit_failed_then_confirmed_witness` and `commit_unknown_witness` alongside all 7 existing witnesses.
     - Adjusted `init_compose(4)` to `undo: 2` (matching `replay/compose/main.odin`) and balanced `step` sampling weights so `do_commit_done`, `do_undo_begin`, and `do_undo_done` are well-exercised in simulation and replay.
   - Updated [replay/compose/main.odin](../../replay/compose/main.odin) and regenerated [replay/compose/compose_types.gen.odin](../../replay/compose/compose_types.gen.odin) and [replay/compose/compose_adapter.gen.odin](../../replay/compose/compose_adapter.gen.odin) via `raven-quint codegen`.
   - Updated [coverage/map.json](../../coverage/map.json) with `compose.commit_done -> do_commit_done`, both new witnesses, and the documented equivalent mutant for `compose.settle` (`> -> >=`: assigning `s.settled = boundary` when `boundary == s.settled` is an identical no-op).
   - Fixed a missing `timeout=900` on the Quint mutant Apalache fallback call in [scripts/coverage.py](../../scripts/coverage.py) (line 674) so it matches Step 5b (`timeout=900`, line 1013) and Lean mutants (`timeout=900`, line 611) instead of timing out at 300 s under concurrent lane load.
   - Extended [core/compose/compose_test.odin](../../core/compose/compose_test.odin) to cover staged commits, `commit_done` outcomes, undo gating, secure-mode pending cleanup, and `Effect.accepted`.

2. **Engine shell follows `core/compose` transitions directly & owns staged commit storage (T4 + P1)**
   - Updated [engine/session.odin](../../engine/session.odin) and [engine/session_keys.odin](../../engine/session_keys.odin):
     - Added session-owned `pending_commit_surface` and `pending_commit_reading` builders synchronized with `comp.pending_insert`, `staged_commits` option on `session_init` (default `false` for headless CLI/eval, `true` for IMK hosts), `session_pending_commit`, and `session_commit_done`.
     - Removed duplicated `commit_first` logic from `feed_kana_to_compose` and `commit_prefix_boundary`, and removed duplicated score-acceptance checks from `session_scores`: all commit paths (`type_kana`, `enter`, `finish`, `trim`, `set_secure`) evaluate `core/compose` on a local state copy first and take the committed reading count from `eff.insert`, and `session_scores` takes acceptance directly from `eff.accepted`.
     - Added `test_t4_shell_follows_compose_transitions_and_scores` (covering all four modes `Empty`/`Edit`/`Convert`/`Choose`, length limit, stale and repeated scores, and held round 1 resolution) and `test_staged_commits_and_pending_safety` in [engine/session_test.odin](../../engine/session_test.odin).

3. **Guarded client insertion & session-host commit recovery in `imk` and `--self-test` (P1)**
   - Updated [imk/access.odin](../../imk/access.odin):
     - Added `Insert_Status` (`Confirmed`, `Failed`, `Unknown`) and `insert_text_checked` using only guarded client calls (and `document_selection` so Microsoft Word/Excel/PowerPoint never receive `selectedRange`).
     - Classifies normal return as `.Confirmed`, pre-mutation exception (unchanged `markedRange` or unchanged selection with no marked text) as `.Failed`, post-mutation exception with exact read-back and cursor verification as `.Confirmed`, and any indeterminate outcome as `.Unknown`.
   - Updated [imk/session_host.odin](../../imk/session_host.odin):
     - Enabled `staged_commits = true` on `engine.session_init`.
     - Tracks pending target client identity (`pending_client_data`, `pending_client_insert_fn`) on `Session_Entry`.
     - Routes Return, `commitComposition:`, mode switch (`session_set_mode`), focus loss (`session_deactivate`), and length-limit prefix commits through one unified `flush_pending_commit` / `apply_step_to_client` path.
     - Retries `.Failed` staged commits on the same non-secure client before subsequent edits or Roman pass-through; renders `pending + marked` while unconfirmed so marked-text updates never overwrite uncommitted text; never offers undo before `.Confirmed`; never retries `.Unknown` blindly; never writes pending text into another client or under secure input.
   - Updated [imk/fake_client.odin](../../imk/fake_client.odin) with `throw_on_insert_count`, `throw_after_insert`, and `throw_after_insert_count` switches for deterministic pre- and post-mutation failure testing.
   - Added [imk/access_test.odin](../../imk/access_test.odin) (`test_insert_text_checked_outcomes_and_office_exclusion`), [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin) (`test_controller_commit_safety_all_triggers_and_failure_modes`, covering Return, `commitComposition:`, mode switch, focus loss, 40-kana settled and 48-kana classic length-limit prefix commits, pre- and post-mutation failures with and without document access, unknown failure, client switch, secure input, persistent failure, and undo gating), and scenario 9 in [app/konbu/selftest.odin](../../app/konbu/selftest.odin).

4. **Design documentation**
   - Updated [design-docs/design.md](../../design-docs/design.md) sections 7.1 and 14 to match the staged-commit transitions, `Effect.accepted`, new `compose` invariants/witnesses, and guarded insertion outcomes.

5. **Merge resolution with `main` (`S06-panel`)**
   - Resolved merge conflicts in [engine/session_test.odin](../../engine/session_test.odin), [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin), and [imk/session_host.odin](../../imk/session_host.odin), preserving all tests and behavior from both sides:
     - Kept `test_t4_shell_follows_compose_transitions_and_scores` and `test_staged_commits_and_pending_safety` alongside `test_choose_escape_restores_preview_and_tracks_gen` and `test_session_focus_candidate_syncs_preview_return_arrows_and_escape`.
     - Kept `test_controller_commit_safety_all_triggers_and_failure_modes` (with `panel_unattended = true`) alongside `test_controller_candidate_panel_controls_and_draw_failure` and `test_controller_panel_hover_and_stale_overlay_guards`.
     - Combined staged commit flushing/combined marked text (`flush_pending_commit`, `set_client_marked_combined`, `sync_entry_undo`) with candidate panel synchronization (`sync_panel_for_session` in `apply_step_to_client`, passing `key.kind`, and hiding the panel on failed retry inside `session_commit`).

6. **Review fixes (H1, H2, H3, M1 from [design-docs/reviews/I1-commit-safety.md](../../design-docs/reviews/I1-commit-safety.md))**
   - **H1**: Added `run_cap_trim := true` to `feed_kana_to_compose` and `flush_pending_into_compose` in [engine/session_keys.odin](../../engine/session_keys.odin), passing `run_cap_trim = false` before whole-composition commits (`Pass_Mod`, `Enter`, `Commit`, and `session_set_secure(true)`) so flushing pending romaji on 40 settled kana commits all 41 kana atomically instead of staging a prefix trim and stranding or losing the tail. Added `test_h1_40_settled_kana_plus_pending_n_atomic_commits` in [engine/session_test.odin](../../engine/session_test.odin) and controller-level tests across all 5 triggers in `test_controller_commit_safety_h1_h2_h3_m1_regressions` in [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin).
   - **H2**: Updated `apply_step_to_client` in [imk/session_host.odin](../../imk/session_host.odin) to call `flush_pending_commit(st, entry, client, false)` only when the step staged a new commit (`out.effect.insert > 0 && pending_kana > 0`), guarded `set_client_marked_combined` with `same_pending_client(entry, client)`, and guarded `panel_on_click`/`panel_on_hover` so panel callbacks never call `insert_text` or write to a different client while `pending_insert > 0`. Strengthened subtest 9 in [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin) to assert `pending_insert == 1` and `insert_text_calls == 2` after `'i'` with `throw_on_insert_count = 2`, and added same-client and cross-client panel hover/click tests.
   - **H3**: Updated `session_handle_key` in [imk/session_host.odin](../../imk/session_host.odin) under `entry.roman_mode` to commit any remaining active composition via `session_commit` once `flush_pending_commit` clears `pending_insert`, and updated `flush_pending_commit` on cross-client retry mismatch to reset stale composition state and hide the panel so the old client's active tail can never leak into a new client. Added regression test in [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin) for a failed 40-kana prefix commit followed by Roman mode switch and Roman keystrokes.
   - **M1**: Added `enter_secure_if_active` in [imk/session_host.odin](../../imk/session_host.odin) and called it at entry to `session_commit`, `session_toggle_live`, `panel_on_click`, and `panel_on_hover` so entering secure input transitions `entry.sess` via `engine.session_set_secure(&entry.sess, true)`, clears `pending_client`, hides the panel, clears privacy state, and returns with zero client writes. Added regression tests in [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin) covering `controller_commit`, `controller_set_mode`, `session_toggle_live`, and panel hover/click with `g_test_secure = true` and a pending commit.

7. **Merge resolution with `main` (`S10a-fix-core`)**
   - Resolved the merge conflict in [scripts/coverage.py](../../scripts/coverage.py) (`run_single_mutant`), keeping `main`'s `verify_modules` loop, `--init` support, and signal-crash check (`rc_ver is None or rc_ver < 0`) together with the lane's `timeout=900` on each Quint mutant Apalache fallback call.

8. **Merge resolution with `main` (check reuse & `vopts` in `scripts/coverage.py`)**
   - Resolved the merge conflict in [scripts/coverage.py](../../scripts/coverage.py) (`evaluate_mutant`, Quint mutant Apalache fallback), preserving `main`'s `vcmd.extend(vopts)` together with the lane's `timeout=900` on `run_cmd_safe(vcmd, timeout=900)`.

9. **Merge resolution with `main` (`L3-client-input-bugs`)**
   - Resolved all 6 conflicted files listed in `.raven/workflow/verify.log`, keeping both sides' full semantics with no conflict markers or `.main-version` files remaining:
     - [app/konbu/selftest.odin](../../app/konbu/selftest.odin): kept `main`'s LP7 field-switch isolation (scenario 9) and LP3 SDK input mode tag switch (scenario 10) alongside `I1`'s commit-safety pre/post-mutation failure check (scenario 11); `konbu --self-test` now passes `24/24` scenarios.
     - [engine/session.odin](../../engine/session.odin): kept `staged_commits` together with `step_started_new_comp` and `step_prefix_committed`, reset both step flags in `session_reset`, scrubbed `pending_commit_*` in `session_scrub_buffers` whenever `pending_insert == 0`, and gated `step_prefix_committed` on `teff.insert > 0`.
     - [engine/session_keys.odin](../../engine/session_keys.odin): kept `I1`'s T4 `compose.type_kana` / `compose.finish` local-copy evaluation and staged commit handling while setting `s.step_started_new_comp = true` whenever `eff.insert > 0` (rollover in `feed_kana_to_compose`, sentence-end trim, and pending-consonant finish in `handle_char_key`).
     - [imk/access.odin](../../imk/access.odin) and [imk/access_test.odin](../../imk/access_test.odin): kept `insert_text_checked` and `test_insert_text_checked_outcomes_and_office_exclusion` alongside `main`'s `has_straddling_surrogate_pair`, `test_lp5_replace_exact_ignored_range_guards`, and `test_lp11_context_adjacency_and_40_chars`.
     - [imk/session_host.odin](../../imk/session_host.odin): kept `undo_privacy_gen` and `pending_client_*` on `Session_Entry`; unified `enter_secure_if_needed` (replacing the duplicate `enter_secure_if_active`) so LL4's one-shot commit/scrub applies to clean compositions across all entry points while `had_pending` (`pending_insert > 0`) still guarantees zero client writes and clears `pending_client`; updated `sync_entry_undo` and `session_handle_key` to arm/clear LL5's `set_entry_undo_window` / `clear_entry_undo` / `sync_privacy_timer_after_clear` only after confirmed commits; and combined `apply_step_to_client` so LP10's rollover context refresh and cap-prefix `advance_entry_left_context` run strictly after confirmed insertions (`insert_ok == true`) while unconfirmed staged commits still render combined marked text.

10. **Independent review fix (H1 from [design-docs/reviews/I1-commit-safety.md](../../design-docs/reviews/I1-commit-safety.md))**
    - **H1**: Fixed stale `is_empty` and cached cross-client context after a cross-client `flush_pending_commit` reset in [imk/session_host.odin](../../imk/session_host.odin):
      - Inside `flush_pending_commit`'s `is_retry && !same_pending_client(entry, client)` branch, now also calls `clear_entry_context(st, entry)`, `engine.session_scrub_buffers(&entry.sess)`, and `sync_privacy_timer_after_clear(st)` so Client A's cached `ctx_left`/`ctx_right` and transient buffers are cleared even if `deactivateServer:` did not run.
      - In `session_handle_key`, recomputes `is_empty = entry.sess.comp.mode == .Empty && entry.sess.kana_state.pending_len == 0` immediately after `flush_pending_commit` so pass-through keys (`Cmd+C`/`Pass_Mod`, `Escape`, `Backspace`, `Enter`, `Space`, arrows, `Control+Backspace`) never call `set_marked_text("")` on Client B (preserving selected text) and normal character keys (`'i'`) trigger `starts_composition` and freshly read Client B's surrounding context.
      - Handles `is_undo` (`Control+Backspace` / `.Undo`) cleanly after a cross-client reset (`if is_empty { return false }`) and resets cross-client pending state without touching Client B when `is_undo && is_empty && entry.sess.comp.pending_insert > 0 && !same_pending_client(entry, client)`.
    - Added `test_controller_cross_client_pending_tail_reset_and_context` in [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin) covering failed 40-kana prefix commit + active tail on Client A (both with failed `deactivateServer:` retry and without `deactivateServer:`), switching to Client B with selected text `"選択中"` (`{0, 3}`) and sending `Cmd+C`, `Escape`, `Control+Backspace`, `Backspace`, `Enter`, `Space`, and `Left` (asserting 0 `insert_text` calls, 0 `set_marked_text` calls, intact selection, and cleared cached context), and typing `'i'` in Client B (both empty and with surrounding text `"Ｂ前｜後"`, asserting `"い"` / `"Ｂ前い｜後"` and fresh context read on Client B).

## Commands Run and Results

| Command | Result | Details |
|---|---|---|
| `timeout -k 5 900 mise run verify:safety` | PASS (exit 0, 3.98 s) | `odin safety: 136 files, 0 findings`; 6/6 checker tests, 7/7 safety example tests |
| `timeout -k 5 900 mise run verify:packages` | PASS (exit 0, 5.80 s) | Darwin imports checked in 100 production files, all package closures OK |
| `timeout -k 5 600 mise run test` | PASS (exit 0, 210.95 s, load avg ~20–30) | Full offline suite including `verify:packages`, `verify:safety`, `build:ir`, `tests/build_paths.py` (43/43), Python test suites, pooled Odin tests (97/97 including `engine.test_random_100k_keys_reading_preservation`), serialized `imk` debug+release (35/35 each, including new `test_controller_cross_client_pending_tail_reset_and_context` and all I1/L3 regressions), `worker` normal+ASan+TSan (8/8 each), `panel` (5/5), `konbu-ui` (5/5 + smoke), and `tests/coverage_negative.py` (26/26) |
| `timeout -k 5 900 mise run bundle` | PASS (exit 0, 7.46 s) | Built and ad-hoc signed `bin/Konbu.app` |
| `timeout -k 5 900 mise run bundle:check` | PASS (exit 0, 1.07 s) | Info.plist, notices, codesign, system-only linkage, and `konbu --self-test` (`selectors=12/12`, `lifecycle=OK`, `typing=50/50`, `scenarios=24/24`, `panel=3/3`, `path_ok_failures=0`) |
| `timeout -k 5 900 mise run eval:typing` | PASS (exit 0, 12.76 s including `dict:build`) | `dict:build` deterministic `.raven/konbu.dict` (75.51 MB, `1281963` entries, `323` romaji rules); `eval:typing` `323/323` romaji rules, `50/50` exact on `eval/typing.tsv`, non-final changed `287/7026` (`4.08%`, gate `<= 10%` PASS, target `<= 5%` met), real-dict 100,000-key fuzz `seed=0x5eedc0de20261004` `passed=true` |
| `mise run coverage` | Not run in this turn (previously PASS, exit 0) | Per `.raven/workflow/current.json`, full `mise run coverage` is deferred to the workflow's verification step immediately following this turn; no `core/` package changed in this H1 fix (`imk/` only) |

## Unverified

- Full `mise run coverage` after the H1 fix in `imk/` was not run in this turn per `.raven/workflow/current.json` (run by the workflow next; `core/` packages were untouched in this fix).
- Live macOS application behavior under a real `IMKServer` (e.g. real AppKit/NSTextView or third-party editor raising `NSException` before or after mutating text inside `insertText:replacementRange:`) cannot be verified without installing and registering `Konbu.app` (deferred to owner manual check per `docs/manual-check.md`).
- Low-load (`load < 2`) wall-time measurement of `mise run coverage` was not taken because other lanes kept system load elevated throughout verification.

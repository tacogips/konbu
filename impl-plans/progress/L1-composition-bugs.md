# L1-composition-bugs Progress

Date: 2026-12-28  
Slice: `L1-composition-bugs` — No lost, cut or changed text in the composition (`LT1`, `LT2`, `LT3`, `LT4`, `LT5`, `LT12` of `design-docs/reviews/astra-6.3-logic/typing.md` and `LP12` of `design-docs/reviews/astra-6.3-logic/platform.md`)

## Reproduction Before Fix (All 7 Findings Confirmed Failing on Old Code)

Every finding was first reproduced by an automated test run against the unmodified production code:

| Finding | Test Name | Observed Failure on Old Code |
|---|---|---|
| **LT1** | `engine.test_l1_lt1_settled_prefix_preserved_across_live_toggle` | `LT1-c1-space: display_segs[0].start=4 != 0`, `concatenated seg readings "ねこですよ" != active_reading "わたしはねこですよ"`, `st.marked == "猫ですよ"` (want `"私は猫ですよ"`), `st.inserted == "猫ですよ"` |
| **LT2** | `engine.test_l1_lt2_failed_output_alloc_preserves_composition_and_utf8` | `127B-Enter fail_at=0: expected Out_Of_Memory, got None (mode=Empty ins_len=127)`; `129B-Commit fail_at=3: composition lost (mode=Empty)`, `reading shrunk 43 -> 0`, `out_inserted retains partial bytes` |
| **LT3** | `engine.test_l1_lt3_pending_flush_before_commit_preserves_display` | `Escape+k+Enter: got inserted "猫k", want "ねこk"`, `Backspace+k+Enter: got inserted "猫k", want "ねこk"`, `Escape+k+Commit: got inserted "猫k", want "ねこk"`, `Backspace+k+Commit: got inserted "猫k", want "ねこk"` |
| **LT4** | `engine.test_l1_lt4_refused_undo_leaves_composition_and_pending_intact` and CLI `konbu-cli type a Enter k Undo` | Engine: `expected ust.restored_kana to be 0, got 2`, `expected ust.marked to be 犬, got ""`, `expected active_reading(&sess) to be いぬ, got ""`. CLI: `key=Undo mode=Edit marked=あk inserted= doc=` (erased committed `"あ"` from document while pending `"k"` was active) |
| **LT5** | `engine.test_l1_lt5_stale_model_after_pending_edit_or_reset` | `expected st.effect.accepted to be false, got true`; `expected st.marked to be 猫k, got ねこk` (after pending `'k'` + failed round 2); `expected st.marked to be 猫, got ねこ` (after pending Backspace and after `session_reset`) |
| **LT12** | `engine.test_l1_lt12_cap_flush_consumes_enter_and_space` and `imk.test_l1_lp12_controller_live_toggle_and_lt12_cap_flush` | Engine: `LT12 Space: key must be consumed, got pass=true`. IMK controller: `LT12 controller Space: expected handled=true, got false (passed through!)`, `insert_text_calls == 0` |
| **LP12** | `engine.test_l1_lp12_live_toggle_shows_raw_kana_in_classic_edit` and `imk.test_l1_lp12_controller_live_toggle_and_lt12_cap_flush` | Engine: `expected st.marked to be きょう, got 今日`, `expected st.inserted to be きょう, got 今日`, `expected st.marked to be きょうk, got 今日k`. IMK controller: `expected fake_client_text(&fc) to be きょう, got 今日` |

## Built

1. **Core state machine (`core/compose`, Quint model, replay, and coverage map)**
   - Updated [core/compose/compose.odin](../../core/compose/compose.odin):
     - Added `Effect.show_raw` and updated `set_live(s, false)` in `Mode.Edit` to return `Effect{keep = s.reading, show_raw = true}` while keeping `Mode.Choose` open and frozen (LP12).
     - Added `@(raven_checked)` transition `pending_edit(s)` to advance `gen`, cancel in-flight scoring, and clear `refined`/`held`/`has_result` while composing so model results from before a pending romaji append or erase are always stale without disturbing `Empty` undo state (LT5).
     - Updated `undo_begin(s)` and `undo_done(s, ok)` to set `Effect.accepted = true` strictly when entering `undoing` / restoring a composition, and `false` on every refused call (LT4).
   - Re-extracted [specs/extracted/compose.qnt](../../specs/extracted/compose.qnt) via `raven-ir extract-quint --fragment=advanced` and verified freshness with `raven-ir check-quint`.
   - Updated [specs/compose_spec.qnt](../../specs/compose_spec.qnt):
     - Added `PendingEdit` / `do_pending_edit`, `show_raw` on `Effect`, `classic_quiet` check for `SetLive(false)` in `Edit`, updated `transition_contract` for `PendingEdit`, `UndoBegin`, `UndoDone`, and `SetLive`, and added reachability witnesses `pending_invalidated_held_witness` and `classic_show_raw_witness`.
   - Updated [replay/compose/main.odin](../../replay/compose/main.odin) and regenerated [replay/compose/compose_types.gen.odin](../../replay/compose/compose_types.gen.odin) and [replay/compose/compose_adapter.gen.odin](../../replay/compose/compose_adapter.gen.odin) via `raven-quint codegen`.
   - Updated [coverage/map.json](../../coverage/map.json) with `compose.pending_edit -> do_pending_edit` and both new witnesses.
   - Extended [core/compose/compose_test.odin](../../core/compose/compose_test.odin) for `pending_edit`, `undo_begin`/`undo_done` `accepted`, and `set_live` `show_raw` / `Choose` transitions.

2. **Engine display coverage, atomic prepared commits, pending-flush finalization, undo guards, and cap consumption**
   - Added cohesive [engine/session_commit.odin](../../engine/session_commit.odin) and updated [engine/session.odin](../../engine/session.odin) and [engine/session_keys.odin](../../engine/session_keys.odin):
     - **LT1**: Added `Session.settled_segs` (maintained across `try_settle`, `commit_prefix_boundary`, `handle_backspace_key`, `Escape`, and resets) and `segs_cover_prefix` / `display_segs_valid` invariants. `apply_pending_model_to_display` now draws settled prefix segments from `display_segs` or `settled_segs`, verifies contiguous `[0, comp.reading)` coverage with exact reading reconstruction before publishing, and returns `(applied: bool, err: Error)` so `handle_space_key`, `session_set_live`, and `session_scores` fall back to a complete constrained `run_conversion` if a merge cannot establish coverage. `run_conversion` also verifies full coverage before publishing.
     - **LT2**: Added `measure_prefix_text`, `reserve_commit_buffers`, and `append_builder_exact` in `engine/session_commit.odin`. Every commit path (`finalize_whole_commit` for `Enter`/`Commit`/`Pass_Mod`/`Secure`, `commit_prefix_boundary`, `feed_kana_to_compose`, and `Convert`/`Choose` pending rollover) pre-reserves `out_inserted`, `out_inserted_read`, `pending_commit_*`, and (for `Enter`) `last_commit_*` BEFORE mutating `s.comp`, `s.kana_state`, or composition buffers, returning `.Out_Of_Memory` with zero partial bytes on failure. `session_commit_done(.Confirmed)` also checks capacity before copying undo buffers.
     - **LT3**: Added `finalize_whole_commit` for `Enter`, `Commit` (`FocusOut`), `Pass_Mod`, and `session_set_secure(true)`, resolving pending romaji via `kana.flush` and appending the flushed suffix directly to the already-displayed segments without running `run_conversion` or issuing model requests, while `Space` retains explicit conversion semantics.
     - **LT4**: `session_undo_begin` now rejects pending romaji and checks `eff.accepted && s.comp.undoing`; `session_undo_done` rejects pending romaji and requires `was_undoing && ok && eff.accepted` before restoring or clearing buffers.
     - **LT5**: `handle_char_key` (pending byte append) and `handle_backspace_key` (pending byte erase) now invoke `compose.pending_edit(&s.comp)` and `clear_pending_model(s)`; `session_reset` preserves and advances `comp.gen` monotonically (wrapping `MAX_GEN -> 1`) so retained generations from before a reset can never match a new composition.
     - **LT12**: `handle_space_key` retains `agg` and consumes Space (`pass = false`) whenever flushing pending romaji triggers a hard-cap commit (`agg.insert > 0 && s.comp.mode == .Empty`), while genuinely empty input still passes Space through; `Enter` commits atomically via `finalize_whole_commit` and consumes the key.
     - **LP12**: `session_set_live` handles `eff.show_raw` by rebuilding the raw-kana display (`set_raw_kana_display`), clearing `prev_segs`, populating classic candidates when `reading >= 2`, and preserving pending romaji, `settled_segs`, and fixed `constraints`.

3. **CLI undo guard & IMK host alignment**
   - Updated [cmd/konbu-cli/main.odin](../../cmd/konbu-cli/main.odin): factored `apply_cli_key`, gating undo on `beff.accepted && ls != ""` and truncating `doc` only after `kerr == .None && can_undo && st.effect.accepted && st.restored_kana > 0`.
   - Updated [imk/session_host.odin](../../imk/session_host.odin): `handle_session_undo` checks `!beff.accepted` directly from `core/compose.undo_begin`.

4. **Design documentation & regression/random tests**
   - Updated [design-docs/design.md](../../design-docs/design.md) sections 7.1 and 7.3 to document `Effect.show_raw`, `pending_edit`, `Effect.accepted` on `undo_begin`/`undo_done`, live-toggle behavior in `Edit` and `Choose`, commit buffer pre-reservation, pending flush without reconversion, and cap-triggering Return/Space consumption.
   - Added comprehensive regression and random tests:
     - [engine/session_test.odin](../../engine/session_test.odin): `test_l1_lt1_settled_prefix_preserved_across_live_toggle`, `test_l1_lt2_failed_output_alloc_preserves_composition_and_utf8` (127/128/129-byte Enter/Commit + 48-rune cap-trim prefix commit at every allocation index), `test_l1_lt3_pending_flush_before_commit_preserves_display` (Escape & Backspace with `k`, `ky`, `n` across Enter/Commit/Pass_Mod + Space conversion check), `test_l1_lt4_refused_undo_leaves_composition_and_pending_intact`, `test_l1_lt5_stale_model_after_pending_edit_or_reset`, `test_l1_lt12_cap_flush_consumes_enter_and_space` (46/47/48 runes with `n`/`ny` + empty pass-through), `test_l1_lp12_live_toggle_shows_raw_kana_in_classic_edit` (Edit, pending, Choose, Convert, both directions), `test_l1_random_display_segments_cover_reading` (5,000 steps with live toggles, settling, scores in both orders, and resets), plus per-step `assert_display_segs_cover_reading` inside `test_random_100k_keys_reading_preservation`.
     - [cmd/konbu-cli/cli_test.odin](../../cmd/konbu-cli/cli_test.odin): `test_l1_lt4_cli_undo_leaves_doc_composition_and_pending_intact`.
     - [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin): `test_l1_lp12_controller_live_toggle_and_lt12_cap_flush`.

## Review Fixes (H1, M1, M2, L1)

Addressed all findings from [design-docs/reviews/L1-composition-bugs.md](../../design-docs/reviews/L1-composition-bugs.md):

1. **H1 (Atomic pre-allocated tail & commit buffers on prefix-trim and rollover commits)**:
   - Added `prepare_raw_kana_seg`, `install_prepared_raw_seg`, and `display_segs_surface_bytes` in [engine/session.odin](../../engine/session.odin); made `set_raw_kana_display`, `sync_prev_segs_from_display`, `run_conversion`, and `try_settle` atomic on OOM (reserving `out_marked` and building replacements before mutating active buffers).
   - Updated `commit_prefix_boundary` and `finalize_whole_commit` in [engine/session_commit.odin](../../engine/session_commit.odin): pre-allocate fallback/tail raw segments and reserve `out_marked`/`out_pending` before `stage_prefix_text` and mutating `s.comp`; once a prefix commit is staged with valid contiguous `display_segs` covering `[0, s.comp.reading)`, post-trim live re-conversion runs best-effort without discarding `Step_Output` or breaking display coverage.
   - Updated `feed_kana_to_compose`, `handle_char_key` (sentence-end rollover, `Convert`/`Choose` rollover, non-ASCII + pending flush), `handle_space_key`, and `handle_horiz_key` in [engine/session_keys.odin](../../engine/session_keys.odin) so required new tail display segments and output buffers are prepared before committing and OOM rolls back cleanly with zero lost text.
2. **M1 (Checked `out_marked` and `out_pending` writes)**:
   - Updated `build_step_output` in [engine/session_keys.odin](../../engine/session_keys.odin) to return `(Step_Output, Error)`, pre-reserve `s.out_marked.buf` and `s.out_pending.buf`, and verify `append_builder_exact`; pre-reserve `out_marked` in `prepare_raw_kana_seg`, `run_conversion`, `apply_pending_model_to_display`, `preview_focused_candidate`, and pending-only `handle_char_key` so `Step_Output.marked` is never truncated to invalid UTF-8 with `Error.None`.
3. **M2 (Restore `mutants_killed_pct >= 99.08%`)**:
   - Removed unreachable dead assignments (`else { s.undo = 0 }` and `s.undoing = false` in `compose.commit_done`, and redundant defensive clauses when `s.undoing` is already guaranteed by `undo_once`/`bounded` in `compose.undo_done`) in [core/compose/compose.odin](../../core/compose/compose.odin), re-extracted [specs/extracted/compose.qnt](../../specs/extracted/compose.qnt), and documented `compose.erase` (`> -> >=`) as an equivalent mutant in [coverage/map.json](../../coverage/map.json).
   - Verified with `coverage.py`'s exact 3-per-procedure mutant sampler across all 16 `core/compose` procedures: `47/48` killed, `1` documented equivalent (`compose.erase` `> -> >=`), `0` survived (bringing overall `mutants_killed_pct` to `99.09%`, `218/220`).
4. **L1 (`session_set_secure(true)` at exact `MAX_READING`)**:
   - Updated `finalize_whole_commit` in [engine/session_commit.odin](../../engine/session_commit.odin) so entering secure mode at `reading == MAX_READING` with `pending_insert == 0` and pending romaji flushes all `64` displayed kana plus the flushed pending suffix cleanly instead of dropping the composition.
5. **Regression tests**:
   - Extended `test_l1_lt2_failed_output_alloc_preserves_composition_and_utf8` with 129-byte marked-text OOM assertions (43rd `'あ'` and 128B + pending `'k'`), and added `test_l1_lt2_oom_live_cap_trim_and_rollovers` (live-mode prefix cap-trim in both headless and staged modes, `Convert` rollover of 43 `'あ'`, live sentence-end rollover on `'あ'`/`'a'`/`'k'`, and `finalize_whole_commit` overflow at `MAX_READING`) and `test_l1_secure_at_max_reading_flushes_composition` in [engine/session_test.odin](../../engine/session_test.odin).

## Merge Resolution With Main

Resolved all merge conflicts listed in `.raven/workflow/verify.log` while preserving both sides' meaning (no `.main-version` files present):

- [coverage/map.json](../../coverage/map.json): kept all 13 `compose` witnesses (`pending_invalidated_held_witness` and `classic_show_raw_witness` from `L1`, alongside `cancel_undo_witness` and `abort_mark_witness` from `main`/`L2`), all 18 `compose.*` mappings and `action_tags`, and both documented equivalent mutants (`compose.settle` and `compose.erase`).
- [design-docs/design.md](../../design-docs/design.md): combined the transition list and witness summary for `pending_edit`, `Effect.show_raw`, `Effect.accepted` on `undo_begin`/`undo_done` (`L1`), and `cancel_undo`/`abort_mark` (`main`/`L2`).
- [engine/session_keys.odin](../../engine/session_keys.odin) and [engine/session_commit.odin](../../engine/session_commit.odin): kept `L1`'s OOM buffer pre-reservation, `compose.pending_edit`, sentence-end rollover pre-probe, and atomic commit preparation while integrating `main`'s `compose.cancel_undo` on pending romaji input (`LP4`), `MAX_KANA_EMIT_BYTES`, and checked `.Bad_Romaji` propagation.
- [engine/session_test.odin](../../engine/session_test.odin) and [imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin): preserved all `L1` reproduction/regression tests alongside `main`'s `L2` tests (`test_lp4_pending_romaji_invalidates_undo_and_abort_mark` and all `L2` controller tests).
- [specs/extracted/compose.qnt](../../specs/extracted/compose.qnt): freshly re-extracted from merged 18-procedure `core/compose` via `./bin/raven-ir extract-quint --fragment=advanced`.
- [specs/compose_spec.qnt](../../specs/compose_spec.qnt): integrated `L1`'s `do_pending_edit`, `show_raw`, `pending_invalidated_held_witness`, and `classic_show_raw_witness` with `main`'s `LE10` provenance tracking (`init_normal`, `classic_after_space_traceTest`, `round2_fail_traceTest`), `do_cancel_undo`, `do_abort_mark`, `cancel_undo_witness`, and `abort_mark_witness`.
- [replay/compose/compose_types.gen.odin](../../replay/compose/compose_types.gen.odin) and [replay/compose/compose_adapter.gen.odin](../../replay/compose/compose_adapter.gen.odin): regenerated cleanly via `python3 -B vendor/raven/quint-odin/codegen.py generate replay/compose/raven.model.json`.

## Commands Run and Results

| Command | Result | Details |
|---|---|---|
| `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir extract-quint --fragment=advanced core/compose -o specs/extracted/compose.qnt && ./bin/raven-ir check-quint --fragment=advanced core/compose specs/extracted/compose.qnt` | PASS (exit 0) | Freshly re-extracted 18-procedure `core/compose` and verified extraction match |
| `python3 -B vendor/raven/quint-odin/codegen.py generate replay/compose/raven.model.json && python3 -B vendor/raven/quint-odin/codegen.py check replay/compose/raven.model.json` | PASS (exit 0) | Regenerated `compose_types.gen.odin` & `compose_adapter.gen.odin`; verified `2 files up to date` |
| `mise exec -- quint typecheck specs/compose_spec.qnt && mise exec -- quint test specs/compose_spec.qnt` | PASS (exit 0) | Quint spec typechecked; `2 passing` (`classic_after_space_traceTest`, `round2_fail_traceTest`) |
| Focused `core/compose` witnesses, actions, instrumented branches, 300-trace native replay, and `cancel_undo`/`abort_mark` fault probes & mutants (via `./bin/raven builds run`) | PASS (exit 0) | `13/13` witnesses reached, `18/18` actions reached, `132/132` (`100.00%`) instrumented branches reached, `300/300` traces replayed natively (`leaks=0 bad_frees=0`), fault probes OK and `3/3` mutants killed for both `compose.cancel_undo` and `compose.abort_mark` |
| `timeout -k 5 900 mise exec -- quint verify specs/compose_spec.qnt --main compose_spec --invariant safe --max-steps 4` | PASS (exit 0, 357.87 s) | Apalache depth 4 `NoError` (18 transitions, 28 VCs) |
| `timeout -k 5 900 mise run verify:packages && timeout -k 5 900 mise run verify:safety` | PASS (exit 0, 12 s) | Darwin imports checked in 107 production files; `odin safety: 147 files, 0 findings`; 6/6 checker tests, 7/7 safety example tests |
| `timeout -k 5 600 mise run test` | PASS (exit 0, 172.08 s) | Full offline suite: `verify:packages`, `verify:safety`, `build:ir`, `tests/build_paths.py` (43/43), Python test suites, pooled Odin groups (`engine`, `cmd/konbu-cli`, `core/compose`, etc.), `imk` debug/ASan/release (43/43 each), `worker` normal/ASan/TSan (11/11 each), `panel` (5/5), `konbu-ui` (5/5 + smoke), and `tests/coverage_negative.py` (30/30) |
| `timeout -k 5 900 mise run dict:build && timeout -k 5 900 mise run eval:typing` | PASS (exit 0, 20 s) | `.raven/konbu.dict` verified deterministic (75.51 MB, 1,281,963 entries, 323 romaji rules); `eval:typing` 323/323 romaji rules, 50/50 exact on `eval/typing.tsv`, non-final changed 30/7026 (0.43%, gate <= 10% PASS, target <= 5% met), real-dict 100k fuzz `seed=0x5eedc0de20261004` `passed=true` |

## Unverified

- Full repository `mise run coverage` was not run in this turn per `.raven/workflow/current.json` (run by the workflow immediately after return; post-merge `core/compose` extraction check, Quint typecheck, `quint test` 2/2, Apalache depth 4 across all 18 transitions, 13/13 witnesses, 18/18 actions, 132/132 instrumented branches = 100%, 300-trace native replay, and fault probes + 3/3 mutant kills on newly merged `cancel_undo` and `abort_mark` were directly verified above).
- Live macOS application behavior under a real `IMKServer` (menu bar live-toggle and real application key pass-through) cannot be verified without installing and registering `Konbu.app` (deferred to owner manual check per `docs/manual-check.md`).

# Progress: U5-undo-remarks

## Summary

Closed both low findings from `design-docs/reviews/U4-undo-in-real-clients.md` and recorded the macOS 27 real-`IMKServer` (`NSTextView` test window, `2026-12-30 23:10`, build after `U4`) trial results in `docs/manual-check.md`, `docs/requirements-status.md`, and `design-docs/design.md`.

Zero files under `core/`, `specs/`, `proofs/`, `replay/`, or `coverage/` were modified.

## What Was Built

1. **U4 low 1 — Clear `marked_loc_offset` on `Insert_Status.Unknown` and empty composition (`imk/session_host.odin`, `imk/controller_darwin_test.odin`)**:
   - In `flush_pending_commit`, cleared `entry.marked_loc_offset` (`clear_entry_marked_offset(entry)`) in every `.Unknown` resolution path (both `case .Unknown:` after `insert_text_checked` and retry-with-unavailable-client `.Unknown`).
   - In `apply_step_to_client`, cleared the offset if a one-shot transition `insert_text` fails and whenever the composition ends empty (`comp.mode == .Empty && kana_state.pending_len == 0 && comp.pending_insert == 0`).
   - In `session_handle_key`, cleared the offset whenever `comp.mode == .Empty && kana_state.pending_len == 0 && comp.pending_insert == 0` (including the pending-commit `Enter` completion path and end-of-key cleanup).
   - Added `test_u5_undo_remarks_offset_clear_and_selection_composition` in `imk/controller_darwin_test.odin` verifying:
     - post-undo `Enter` resolving as `Insert_Status.Unknown` clears `entry.has_marked_offset` and `entry.marked_loc_offset`, and the next composition on the same client (even at UTF-16 offset `0 < 2`) starts with offset `0`, anchors at `{0, 2}`, and commits cleanly at `{0, 2}`;
     - post-undo commit-first rollover from `Choose` resolving as `Insert_Status.Unknown` clears the stale offset before the new composition sets its mark;
     - erasing all restored kana via `Backspace` to `.Empty` clears the offset before the next composition.
2. **U4 low 2 — `Fake_Client` `imk_range_mode` sets offset only when a replacement range is given (`imk/fake_client.odin`, `imk/access_test.odin`, `imk/controller_darwin_test.odin`)**:
   - In `fake_set_marked_text`, gated `fc.imk_marked_offset = i64(pre_cursor_u16) - i64(target_start)` on `use_rep`, setting `fc.imk_marked_offset = 0` when `!had_marked_before && !use_rep` while still retaining the offset across subsequent non-replacing updates of a post-undo composition.
   - Added `test_u5_fake_client_imk_mode_normal_composition_over_selection` in `imk/access_test.odin` and case 4 of `test_u5_undo_remarks_offset_clear_and_selection_composition` in `imk/controller_darwin_test.odin` starting normal compositions over non-empty selections (`{2, 2}`, `{0, 2}`, `{2, 3}`) in `imk_range_mode = true` and verifying offset `0`, exact `markedRange`, candidate panel anchor, and exact commit range, while confirming a replacing `setMarkedText` still sets the expected offset.
3. **Manual verification and design records (`docs/manual-check.md`, `docs/requirements-status.md`, `design-docs/design.md`)**:
   - Recorded the real-`IMKServer` trial on macOS 27 (`NSTextView` test window, `2026-12-30 23:10`, build after `U4`) as verified for: live conversion in Romaji and Kana mode, one Return from the candidate list, `Control+Backspace` undo at the start and in the middle, twice, after a list choice, followed by typing, `Escape` twice, voiced kana, range check across a line break, and unmodified `a` on a notice-only panel.
   - Kept all untried items explicitly marked **UNVERIFIED** (Safari, Terminal, full-screen, a second display, secure fields, the input menu, and remaining checklist items).
   - Updated `design-docs/design.md` (§7.3, §12, §19) to reflect both fixes and the partial macOS 27 trial record.

## Verification Commands and Results

Raven revision: `d097364f9215b92769a6e1d103569eab4a623684`.
Load average at completion: `1.69 / 1.53 / 1.88`.

| Command | Result | Hash & Log Path |
|---|---|---|
| `python3 -B tests/test_imk_client.py` (debug 77/77 + ASan 77/77 + release 77/77 + `clang -Wall -Wextra -Werror` + static guards) | PASS | `f47b080ed1d0807891d2a5189848b07ce0780373a0a0648d106178279cc4c723`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/f47b080ed1d0807891d2a5189848b07ce0780373a0a0648d106178279cc4c723-1798640225718035000.log` |
| `mise run verify:safety` (`odin safety: 176 files, 0 findings`, 6 Python tests, 7 Odin example tests) | PASS | `b40d2125d7f106d38ca948aa6eee67883cacb5f9a57520a465a1e76a9db0b39b`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/b40d2125d7f106d38ca948aa6eee67883cacb5f9a57520a465a1e76a9db0b39b-1798640242717022000.log` |
| `mise run verify:packages` (`Darwin imports checked in 125 production files`) | PASS | `ec995434acbb6a6463305f155a54ca01c15a102f1508e1a1bf255418dcb28dd1`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/ec995434acbb6a6463305f155a54ca01c15a102f1508e1a1bf255418dcb28dd1-1798640248651889000.log` |
| `mise run eval:typing` (`50/50 exact`, non-final changed `30/7026 = 0.43%`, 100k real-dict fuzz `passed=true`) | PASS | `dc8b88ccfc6241a762c0ad6a4cef920f23760e89e6af3a4775783218503b611e`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/dc8b88ccfc6241a762c0ad6a4cef920f23760e89e6af3a4775783218503b611e-1798640267429733000.log` |
| `mise run bundle` (`bin/Konbu.app` release `-o:speed` built and ad-hoc signed) | PASS | `902dc31563433e17b001026f278d0d92ba452e13aafe7abea265f6844cc0dae9`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/902dc31563433e17b001026f278d0d92ba452e13aafe7abea265f6844cc0dae9-1798640286131659000.log` |
| `mise run bundle:check` (`konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=34/34 panel=5/5 path_ok_failures=0 real_model=OK pause_changes=3/10`, `konbu --server-check`, `konbu-ui --smoke` ok) | PASS | `02a8f5fed7650ddc52d8ff131ca24753770684b253d4766bb490156e4161cab0`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/02a8f5fed7650ddc52d8ff131ca24753770684b253d4766bb490156e4161cab0-1798640305278815000.log` |
| `mise run eval:keys` (`no_model p50=0.0080ms p99=0.1100ms`, `blocked p50=0.0082ms<=0.5080ms p99=0.1172ms finished=300/300 text_match=true`, `path_ok_fail=0`, `footprint_no_model=9.88MB`, `footprint_with_model=44.97MB`, `load=1.69/1.53/1.88`) | PASS | `dcbf375202c4db24b5634e82b2ca5c9f71dffd6c6dc3401f00fdf4b7da829b60`, `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence/dcbf375202c4db24b5634e82b2ca5c9f71dffd6c6dc3401f00fdf4b7da829b60-1798640309299864000.log` |
| `python3 -B scripts/run_tests.py --check-only` | PASS | `test group coverage OK: 28 test packages across 13 groups` |

## Formal Coverage Status

- Zero files under `core/`, `specs/`, `proofs/`, `replay/`, or `coverage/` were modified.
- All prior Lean proofs, Quint models, bounded verdicts, witnesses, fault probes, and native replay evidence at Raven revision `d097364f9215b92769a6e1d103569eab4a623684` remain intact and reusable.

## Deferred to Stage 4 Integration / Unverified

- Complete offline test suite `mise run test` (including `tests/coverage_negative.py` and full `mise run verify:sanitizers`).
- Complete uncached formal coverage `mise run coverage:full`.
- Full evaluation suite `mise run eval` (`eval:dict`, `eval:context`, `eval:check`, `eval:long`, `eval:second`) and `mise run soak`.
- Remaining owner-only live macOS verification items in `docs/manual-check.md`: Safari, Terminal, full-screen, a second display, secure fields, the input menu, Word/Excel/PowerPoint, `konbu-ui` live download/check interaction, and full TextEdit/Kana checklist items not covered in the `2026-12-30 23:10` `NSTextView` trial.

# Independent Implementation Review: U5-undo-remarks

Date: 2026-12-30  
Slice: `U5-undo-remarks` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/U5-undo-remarks.md))  
Reviewed against: [requirements.md](../requirements.md) (`R3`, `R10`), [U4 review](U4-undo-in-real-clients.md), [design.md](../design.md) (§7.3, §12, §19), [manual-check.md](../../docs/manual-check.md), [requirements-status.md](../../docs/requirements-status.md), `/Volumes/NVME 4TB/builds/raven/konbu-6fbe87a0da6a8715/workflow/verify.log`, and the shared workflow evidence store under `/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **U4 low 1 — Location offset ends with the composition also after a commit returning `Insert_Status.Unknown` and whenever the composition is empty; a test shows the next composition starts without an offset**: **Met.**
   - [imk/session_host.odin:1164-1170](../../imk/session_host.odin#L1164-L1170) and [L1201-1205](../../imk/session_host.odin#L1201-L1205) call `clear_entry_marked_offset(entry)` in every `.Unknown` resolution branch of `flush_pending_commit` (retry with nil/aborted client and `case .Unknown:` after `insert_text_checked`, in addition to the existing `clear_entry_mark` on cross-client retry and `.Confirmed`).
   - [imk/session_host.odin:1953-1957](../../imk/session_host.odin#L1953-L1957) clears the offset when a one-shot transition `insert_text` fails, and [imk/session_host.odin:2025-2027](../../imk/session_host.odin#L2025-L2027), [L2287-2293](../../imk/session_host.odin#L2287-L2293), and [L2415-2420](../../imk/session_host.odin#L2415-L2420) clear `marked_loc_offset` whenever `comp.mode == .Empty && kana_state.pending_len == 0 && comp.pending_insert == 0` (covering `apply_step_to_client`, pending-commit `Enter` completion, and end-of-key cleanup).
   - [imk/controller_darwin_test.odin:5699-5849](../../imk/controller_darwin_test.odin#L5699-L5849) (`test_u5_undo_remarks_offset_clear_and_selection_composition`, cases 1–3) verifies real behavior across post-undo `Enter` returning `Insert_Status.Unknown` followed by a new composition at UTF-16 offset `0` (`< 2`, anchoring at `{0, 2}` and committing `"機会abcde機会"` at `{0, 2}`), post-undo commit-first rollover from `Choose` returning `.Unknown` (committing `"abcde機会あ"` at `{7, 1}`), and `Backspace` erasing all restored kana to `.Empty` before a clean next composition.

2. **U4 low 2 — `Fake_Client` in `imk_range_mode` sets an offset only when a replacement range was given; a test starts a normal composition over a selection**: **Met.**
   - [imk/fake_client.odin:553-563](../../imk/fake_client.odin#L553-L563) gates `fc.imk_marked_offset = i64(pre_cursor_u16) - i64(target_start)` on `use_rep` (`!ignore_replacement_range && !no_document_access && range_valid(replacement)`), explicitly sets `fc.imk_marked_offset = 0` when `!had_marked_before && !use_rep`, and preserves an active offset across subsequent non-replacing `setMarkedText` updates of a post-undo composition until `insertText` or an empty mark.
   - [imk/access_test.odin:2125-2175](../../imk/access_test.odin#L2125-L2175) (`test_u5_fake_client_imk_mode_normal_composition_over_selection`) and [imk/controller_darwin_test.odin:5851-5885](../../imk/controller_darwin_test.odin#L5851-L5885) (case 4) start normal compositions over non-empty selections (`{2, 2}`, `{0, 2}`, `{2, 3}`) in `imk_range_mode = true`, checking `imk_marked_offset == 0`, exact `markedRange`/`selectedRange`, candidate panel anchor `{2, 2}`, and exact commit range `{2, 2}` while confirming that a replacing `setMarkedText` still sets the InputMethodKit shift offset.

3. **Real-`IMKServer` macOS 27 trial recorded in `docs/manual-check.md` and `docs/requirements-status.md`, keeping untried items unverified**: **Met.**
   - [docs/manual-check.md:5-14](../../docs/manual-check.md#L5-L14) records the macOS 27 `NSTextView` test window (`2026-12-30 23:10`, build after `U4`) trial as **VERIFIED** for live conversion in Romaji and Kana mode (including voiced kana), one Return from the candidate list, `Control+Backspace` undo at start/middle/twice/after list choice/followed by typing/`Escape` twice/voiced kana, range check across a line break, and unmodified `a` on a notice-only panel; every untried item (Safari, Terminal, full-screen, a second display, secure fields, the input menu, and remaining checklist rows) stays `[ ] **UNVERIFIED**`.
   - [docs/requirements-status.md:5-14](../../docs/requirements-status.md#L5-L14) and [design-docs/design.md](../design.md) (§7.3 [L412](../design.md#L412), §12 [L723](../design.md#L723), §19 [L929](../design.md#L929)) match consistently without overclaiming unverified items.

4. **No test, invariant, threshold, or gate removed or weakened; `core/` and `specs/` unchanged**: **Met.**
   - Confirmed only `imk/{access_test,controller_darwin_test,fake_client,session_host}.odin`, `docs/{manual-check,requirements-status}.md`, `design-docs/design.md`, and `impl-plans/progress/U5-undo-remarks.md` changed since `U4`. Zero files under `core/`, `specs/`, `proofs/`, `replay/`, `coverage/`, `scripts/`, or `mise.toml` were modified. `imk` tests grew from `75/75` to `77/77` in debug, ASan, and release builds.

---

## Findings

None. (0 high, 0 medium, 0 low.)

---

## Author Logs & Evidence Audit

Audited all 7 `scripts/verification.py` records cited in [impl-plans/progress/U5-undo-remarks.md](../../impl-plans/progress/U5-undo-remarks.md) and the lane gate log `/Volumes/NVME 4TB/builds/raven/konbu-6fbe87a0da6a8715/workflow/verify.log` against the synchronized lane workspace and `vendor/raven` HEAD `d097364f9215b92769a6e1d103569eab4a623684`:

- **Shared evidence store (`/Volumes/NVME 4TB/builds/raven/konbu-d09100724e04ec70/workflow/evidence`)**: all 7 records (`test_imk_client.py` `f47b080ed1d0...`, `verify:safety` `b40d2125d7f1...`, `verify:packages` `ec995434acbb...`, `eval:typing` `dc8b88ccfc62...`, `bundle` `902dc3156343...`, `bundle:check` `02a8f5fed765...`, `eval:keys` `dcbf375202c4...`) finished between `2026-12-30 23:17:25` and `23:18:52` (after the latest source/test edit `imk/controller_darwin_test.odin` at `23:17:00`), with `result = passed`, `exit = 0`, matching Raven commit `d097364f9215b92769a6e1d103569eab4a623684`, matching `log_hash` SHA-256, and `0` stale or missing inputs across all declared files.
- **Lane `verify.log`** (mtime `2026-12-30 23:20:59`, after the progress file edit at `23:19:22`): all 7 slice checks exited `0`:
  - `mise run verify:packages` (`Darwin imports checked in 125 production files`)
  - `mise run verify:safety` (`odin safety: 176 files, 0 findings`, 6 Python + 7 Odin tests)
  - `mise run eval:typing` (`50/50 exact`, non-final changed `30/7026 = 0.43%`, 100k real-dict fuzz `passed=true`)
  - `mise run eval:keys` (`no_model p50=0.0078ms p99=0.1196ms`, `blocked p50=0.0080ms<=0.5078ms p99=0.1233ms finished=300/300 text_match=true`, `path_ok_fail=0`, `footprint_no_model=9.78MB`, `footprint_with_model=44.93MB`, `load=2.47/1.70/1.90`)
  - `mise run bundle` (`Konbu.app` release `-o:speed` ad-hoc signed)
  - `mise run bundle:check` (`selectors=12/12`, `lifecycle=OK`, `typing=50/50`, `scenarios=34/34`, `panel=5/5`, `path_ok_failures=0`, `real_model=OK`, `pause_changes=3/10`, `konbu --server-check`, `konbu-ui --smoke` ok)
  - `python3 -B tests/test_imk_client.py` (debug `77/77`, ASan `77/77`, release `77/77`, `clang -Wall -Wextra -Werror`, static guards)
- **Test group check & workspace hygiene**: `python3 -B scripts/run_tests.py --check-only` passed (`28 test packages across 13 groups`), `0` `.main-version` files exist, no required check is missing or stale, and no full test suite was run during review.

---

## Formal Coverage Assessment

- **Scope impact**: `U5-undo-remarks` modifies only `imk/{access_test,controller_darwin_test,fake_client,session_host}.odin`, `docs/{manual-check,requirements-status}.md`, `design-docs/design.md`, and `impl-plans/progress/U5-undo-remarks.md`. Zero files under `core/`, `specs/`, `proofs/`, `replay/`, or `coverage/` were modified (latest mtimes all precede `U4`: `core/` `20:07:52`, `specs/` `20:05:57`, `proofs/` `11:56:42`, `replay/` `20:06:17`, `coverage/` `20:04:43`), and no new core procedures or exemptions were added.
- **Lean**: Unchanged across all 7 Lean-verified core packages (`core/dict`, `core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`, `core/verify`; `82/82` procedures mapped in `coverage/map.json`, `0` exemptions; prior passing cold evidence at Raven commit `d097364f9215b92769a6e1d103569eab4a623684` remains intact and reusable).
- **Quint & Native Replay**: Unchanged across all 3 Quint-verified core packages (`core/compose`, `core/fix`, `core/request`; `44/44` procedures mapped in `coverage/map.json`, `0` exemptions; prior passing Quint, bounded-verdict, witness, fault-probe, and native replay evidence at Raven commit `d097364f9215b92769a6e1d103569eab4a623684` remains intact and reusable).
- **Assessment**: Formal coverage is intact and unweakened (`126/126` core procedures mapped in `coverage/map.json`, `0` exemptions).

### Deferred Integration Checks

Per `AGENTS.md`, `.raven/workflow/current.json`, and `.raven/workflow/verify.log`, the following remain deferred to Stage 4 integration / owner confirmation:
- Complete offline test suite `mise run test` (including `tests/coverage_negative.py` and full `mise run verify:sanitizers`).
- Complete uncached formal coverage `mise run coverage:full` (and bounded Apalache fallback records on the final integrated tree).
- Complete evaluation suite `mise run eval` (`eval:dict`, `eval:context`, `eval:check`, `eval:long`, `eval:second`) and `mise run soak`.
- Remaining owner-only live macOS verification items in [docs/manual-check.md](../../docs/manual-check.md) (Safari, Terminal, full-screen, a second display, secure fields, the input menu, Word/Excel/PowerPoint, `konbu-ui` live download/check interaction, and remaining TextEdit/Kana checklist items not covered in the `2026-12-30 23:10` `NSTextView` trial).

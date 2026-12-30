# Independent Implementation Review: S10-range-correction

Date: 2026-12-29  
Slice: `S10-range-correction` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S10-range-correction.md))  
Reviewed against: [requirements.md](../requirements.md) (R5, R8, R9, R10), [design.md](../design.md) (Sections 3, 5.4, 9.1–9.2, 10.1–10.4, 11.1, 12–16), `.raven/workflow/verify.log` (`2026-12-29 06:27:52`), `.raven/coverage/report.json` (`2026-12-29 06:26:39`), `.raven/eval/check.json` (`2026-12-29 06:27:07`).

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

Every acceptance criterion of `S10-range-correction`, all prior review fixes (H1, M1, M2, M3, L1, L2, and the main-thread step p99 latency fix), the merge resolution with `main` (`S11-settings-and-check-window`), the formal coverage gates, and the evaluation gates are satisfied by real behaviour.

---

## Code, Safety, and Merge Verification

- **Reentrant close / lifecycle safety (H1)**:
  - `session_table_remove` ([imk/session_host.odin:756-787](../../imk/session_host.odin#L756-L787)) calls `fix_stop_active` when `entry.in_flight > 0` (ending `core/fix`, invalidating `active_ticket`, and hiding the panel immediately) while deferring `fix_clear_buffers` to `destroy_session_entry` once `in_flight` drops to 0.
  - `run_fix_apply_steps` ([imk/fix_host.odin:980-1010](../../imk/fix_host.odin#L980-L1010)) clones `expected_text` and `new_text` to locally owned buffers (`defer delete`) before any client call.
  - `verify_exact`, `replace_exact`, `capture_right_guard`, and `verify_right_guard` ([imk/access.odin:292-640](../../imk/access.odin#L292-L640)) check `client_aborted(c)` before and after every client call.
  - Verified by `test_s10_h1_close_during_replace_exact_asan` ([imk/fix_host_darwin_test.odin:1519-1652](../../imk/fix_host_darwin_test.odin#L1519-L1652)) passing under debug, ASan (`runtime.heap_allocator()`), and release with 0 post-close client calls and 0 leaks.
- **Reentrant focus loss / commit / mode / secure-input abort (M1)**:
  - `fix_callback_aborted` and `fix_guarded_client` ([imk/fix_host.odin:171-214](../../imk/fix_host.odin#L171-L214)) guard all client calls across `run_fix_apply_steps`, `start_check_inside_callback`, `fix_open_notice`, `fix_handle_key`, and `fix_panel_on_click`.
  - Verified by `test_s10_m1_reentrant_deactivate_stops_apply_and_start` ([imk/fix_host_darwin_test.odin:1657-1767](../../imk/fix_host_darwin_test.odin#L1657-L1767)).
- **Exact worker `adapter.fits` token budget (M2)**:
  - `correct.checker_init` ([correct/correct.odin:287-402](../../correct/correct.odin#L287-L402)) supports `defer_token_limit_to_worker = true`, used by `start_check_inside_callback` ([imk/fix_host.odin:838](../../imk/fix_host.odin#L838)), so exact `adapter.fits` on the worker thread gates sentences (`.Too_Long` -> `correct.apply_batch_over_budget`) without counting toward the 3-failure model `Off` rule ([worker/worker.odin:747-752, 824-825](../../worker/worker.odin#L747-L752)).
  - Verified by `test_s10_m2_worker_adapter_fits_and_too_long` ([imk/fix_host_darwin_test.odin:1772-1878](../../imk/fix_host_darwin_test.odin#L1772-L1878)).
- **Unhandled `keyDown` events end active flow (M3)**:
  - `is_nsevent_key_down` ([imk/key_darwin.odin:94-100](../../imk/key_darwin.odin#L94-L100)) and `imp_handle_event` ([imk/controller_darwin.odin:507-516](../../imk/controller_darwin.odin#L507-L516)) end open range-correction flows on unhandled `NSEventTypeKeyDown` events before returning `false`.
  - Verified by `test_s10_m3_unhandled_keydown_ends_checking_and_showing` ([imk/fix_host_darwin_test.odin:1882-1981](../../imk/fix_host_darwin_test.odin#L1882-L1981)).
- **Selection-relative UTF-16 range shifting & applied-surface display (L1, L2)**:
  - `compute_shifted_fix_ranges` ([imk/fix_host.odin:907-953](../../imk/fix_host.odin#L907-L953)) shifts all finding ranges in selection-relative UTF-16 coordinates through Lean-verified `core/text.shift_range` (`shift_utf16_range`) and validates all shifts before calling `replace_exact`.
  - `fix_sync_findings_panel` renders `item.applied_surface` when applied ([imk/fix_host.odin:419-421, 1055-1062](../../imk/fix_host.odin#L419-L421)).
  - Verified by `test_s10_l1_high_origin_shift_and_l2_applied_surface_display` ([imk/fix_host_darwin_test.odin:1987-2070](../../imk/fix_host_darwin_test.odin#L1987-L2070)).
- **Main-thread step latency (`FIX_PROGRESS_PRESENT_INTERVAL`)**:
  - Intermediate `.Checking` progress updates `fx.status_msg` and `panel.set_rows` on every part while throttling intermediate synchronous Metal GPU repaints to `100 ms` (~10 Hz); initial open and final findings always paint immediately ([imk/fix_host.odin:38-39, 473-482](../../imk/fix_host.odin#L473-L482)). Both `imk` tests and `konbu --self-test` enforce the unchanged `<= 16.0 ms` p99 gate.
- **Merge with `main` (`S11-settings-and-check-window`)**:
  - `Menu_Tag` ([imk/session_host.odin:23-35](../../imk/session_host.odin#L23-L35)) keeps `Open_Check = 9` and assigns `Check_Selection = 10` with zero conflicting tag uses across `imk/`, `app/`, and `tests/`.
  - `imp_menu` and `imp_menu_action` ([imk/controller_darwin.odin:678-842](../../imk/controller_darwin.odin#L678-L842)) expose and dispatch `"Check Selection"`, `"Check Text..."`, and `"Settings..."` (max 14 rows in a 16-row stack array).
  - No conflict markers or `.main-version` files remain. All 63 `imk` tests (S10 + S11 launcher tests in debug, ASan, and release), 17 `konbu-ui` tests, `test_ui.py`, and `bundle:check` (`konbu --self-test` + `konbu-ui --smoke`) pass in `.raven/workflow/verify.log`.

---

## Acceptance Check

1. **From a selection with several planted errors, `konbu-cli check` lists each place with original, proposal, gain and alternatives, using the real dictionary and model**: **Met.**
   - Built `cmd/konbu-cli` with release flags in a disposable `./bin/raven builds run` directory and ran against `.raven/konbu.dict` and `.raven/models/zenz-v3.5-xsmall`:
     - Input `"夏の日差しが厚い中、白い防止をかぶって講演の芝生を歩いた。"` produced `3 findings (1 of 1 parts checked)`: `厚い -> 暑い` (`+4.74 nats`, 4 alts), `防止 -> 帽子` (`+5.75 nats`, 4 alts), `講演 -> 公園` (`+6.71 nats`, `auto=yes`, 4 alts).
     - `--no-model` printed `"No model available; check is not possible."`.
2. **In the controller self-test the menu command and the shortcut open the findings panel; applying one suggestion, choosing another candidate, applying all eligible ones and reverting all give the exact expected document**: **Met.**
   - Ran `bin/Konbu.app/Contents/MacOS/konbu --self-test --dict .raven/konbu.dict --typing eval/typing.tsv`: `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=27/27 panel=3/3 path_ok_failures=0`.
   - `check_range_correction` ([app/konbu/selftest.odin:1311-1715](../../app/konbu/selftest.odin#L1311-L1715)) exercises real `KonbuInputController` on the real Mozc dictionary across `Menu_Tag.Check_Selection`, `Control+Shift+R`, `Enter`, `Right` + `Enter`, `'a'`, `'z'`, emoji/non-BMP, no-model notice, and 1,982-rune multi-batch checking (`max_in_flight == 1`, `p99 <= 16.0 ms`).
3. **All invariants of design 10.3 hold on the extracted transitions and are replayed, among them `batches_in_order` and `check_ends`; `Text.shift_range_disjoint` is proved**: **Met.**
   - Ran `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-quint --fragment=advanced core/fix specs/extracted/fix.qnt` (`ok`), `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced core/text proofs/extracted/Text.lean` (`ok`), `python3 -B quint-odin/codegen.py check replay/fix/raven.model.json` (`2 files up to date`), and `./bin/raven-quint check specs/fix_spec.qnt` (exit `0`).
   - Verified `Text.shift_range_disjoint` and `Text.shift_range_ok` in [proofs/TextProofs.lean:679-767](../../proofs/TextProofs.lean#L679-L767) and all design 10.3 invariants in [specs/fix_spec.qnt](../../specs/fix_spec.qnt) and `.raven/coverage/report.json`.
4. **Selection of 2,000 characters checked in many batches one at a time; tests cover failed batch, late batch, end of time budget, model change, and key typed during check; progress and early-stop counts shown; main-thread step p99 <= 16 ms**: **Met.**
   - Covered in `imk/fix_host_darwin_test.odin`, `panel/panel_test.odin`, and `app/konbu/selftest.odin`, all passing in `.raven/workflow/verify.log` (debug, ASan, release, and bundled `konbu --self-test`).
5. **Untrusted clients (ignores range, no document access, returns other text, changes text between calls) lose, duplicate, or replace no text outside a finding; emoji and non-BMP tested**: **Met.**
   - Covered in `test_s10_untrusted_clients_and_non_bmp_emoji`, `test_s10_h1_close_during_replace_exact_asan`, and `test_s10_m1_reentrant_deactivate_stops_apply_and_start` ([imk/fix_host_darwin_test.odin](../../imk/fix_host_darwin_test.odin)).
6. **`mise run eval:check` passes the gates of design 16**: **Met.**
   - Verified in `.raven/workflow/verify.log` and `.raven/eval/check.json` (`2026-12-29 06:27:07`, strictly newer than all source files): `correct.tsv` `0.703/1k` all / `1.397/1k` test (`<= 2/1k` PASS), `auto = 0` (`== 0` PASS); `planted.tsv` `69.40%` all / `67.14%` test (`>= 40%` PASS, target `>= 60%` met); `doc_2000` `58/58` parts / `62/62` batches in `324.66 ms` (`<= 5000 ms` target met); `no_model_ok`, `over_token_limit_ok`, `emoji_non_bmp_ok`, `completeness_ok`, and `all_passed` all `true`.
7. **Typing, focus change or a new selection ends the flow; without a model the panel says no check is possible**: **Met.**
   - Verified across normal typed keys, unhandled `keyDown` events (`Tab`, `ForwardDelete`), `deactivateServer:` (including reentrant), external selection change, secure input, and no-model notice (`"No model available; check is not possible."` with 0 rows).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`2026-12-29 06:26:39`, `passed = true`, `failures = []`, strictly newer than all source files):

- **No `core/` package, `proofs/`, `specs/`, `coverage/map.json`, or `coverage/thresholds.json` was modified or weakened.**
- **Overall metrics (9 `core/*` packages, 79 procedures)**:
  - `core_entries_pct`: `100.00%` (`79/79`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`79/79`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`96/96`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`79/79`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.13%` (`227/229` non-equivalent, `230` counted, `1` equivalent = `0.43%`, threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (`79/79`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`37/37`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `100.00%` (`310/310`, threshold `>= 95.0%`)
  - `lean_audit`: `ok = true` (`12` modules, `4062` declarations, `0` problems)
  - `core_lines`: `2634/49329` (`5.34%`).
- **Lean (6 packages)**: `38/38` procs mapped (`0` exemptions), `50/50` functional theorems, `38/38` `no_fault` obligations, `106/107` mutants killed (`99.07%`), all extractions fresh:
  - **`core/text`** (used directly via `shift_utf16_range`, `utf16_len_of_utf8`, `split_sentences`): `7/7` procs, `9/9` theorems (including `Text.shift_range_disjoint`), `7/7` `no_fault`, `21/21` mutants killed, `fresh = true`.
  - **`core/dict`** (used by `correct`): `8/8` procs, `13/13` theorems, `8/8` `no_fault`, `21/22` mutants killed, `fresh = true`.
  - **`core/rank`** (used by `correct`): `4/4` procs, `5/5` theorems, `4/4` `no_fault`, `8/8` mutants killed, `fresh = true`.
  - `core/kana`: `5/5` procs, `7/7` theorems, `5/5` `no_fault`, `15/15` mutants killed.
  - `core/lattice`: `9/9` procs, `11/11` theorems, `9/9` `no_fault`, `26/26` mutants killed.
  - `core/segs`: `5/5` procs, `5/5` theorems, `5/5` `no_fault`, `15/15` mutants killed.
- **Quint (3 packages)**: `41/41` procs mapped (`0` exemptions), `37/37` actions (`100%`), `310/310` branches (`100%`), `41/41` fault probes, `26/26` witnesses, `121/122` non-equivalent mutants killed (`1` equivalent in `compose.erase`), all extractions fresh:
  - **`core/fix`** (used directly by `imk/fix_host.odin`): `15/15` procs, depth `4`, Apalache OK (5/5 checks: `fix_check_spec`, `fix_reject_spec`, `fix_apply_spec` `init_low`/`init_high`/`init_single`), `11/11` actions, `120/120` branches, `9/9` witnesses, `15/15` fault probes, `44/45` mutants killed (`0` equivalent overrides), `fresh = true`.
  - **`core/request`** (used via `worker`): `8/8` procs, depth `7`, Apalache OK, `8/8` actions, `58/58` branches, `4/4` witnesses, `8/8` fault probes, `24/24` mutants killed, `fresh = true`.
  - `core/compose`: `18/18` procs, depth `4`, Apalache OK, `18/18` actions, `132/132` branches, `13/13` witnesses, `18/18` fault probes, `53/54` mutants (`1` equivalent).
- **Assessment**: Formal coverage is complete, non-vacuous, freshly extracted, and tied to production code by Lean extraction/audit and Quint native replay with zero regressions and zero exemptions. All new S10 code is shell/IMK integration over verified `core/fix`, `core/text`, and `core/request`.

---

## Findings

None.

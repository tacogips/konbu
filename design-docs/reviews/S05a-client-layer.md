# Independent Implementation Review: S05a-client-layer

Date: 2026-12-28  
Slice: `S05a-client-layer` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S05a-client-layer.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R4, R6), [design.md](../design.md) (Sections 3, 3.1, 7.3, 8.7, 10.4, 12, 13, 14, 15), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved** — 0 high, 0 medium, 1 low finding.

---

## Resolution of Previous Review Findings

All findings from the previous review pass have been verified as resolved:

- **Previous H1 (Fixed)**: `undo_commit` ([imk/access.odin](../../imk/access.odin#L297-L401)) now fails closed with `.Pre_Read_Failed` when pre-call `marked_range` fails (`!existing_ok`), and on post-call `marked_range` failure, invalid range (`NOT_FOUND_RANGE`), or same-location length mismatch (`mr.location == target.location && mr.length != expected_marked.length`) never wipes overwritten committed text to `""`; it restores `committed_text` over the active marked range / `expected_marked` when overwritten, or clears marked text only when `committed_text` is confirmed untouched at `target`. Covered by 8 sub-scenarios in `test_marked_range_failures_and_same_location_mismatch` ([imk/access_test.odin](../../imk/access_test.odin#L755-L961)).
- **Previous M1 (Fixed)**: `shift_utf16_range` ([imk/access.odin](../../imk/access.odin#L125-L147)) now enforces `r_end <= 2 * u64(text.MAX_TEXT_BYTES)`, `edit_end <= 2 * u64(text.MAX_TEXT_BYTES)`, and `u64(new_u16) <= 2 * u64(text.MAX_TEXT_BYTES)` before invoking `core/text.shift_range`, establishing all three hypotheses of `Text.shift_range_ok` / `Text.shift_range_disjoint` ([proofs/TextProofs.lean](../../proofs/TextProofs.lean#L725-L729)) and eliminating `u32` wraparound. Covered in `test_shift_utf16_range_domain_and_replace_exact_empty` ([imk/access_test.odin](../../imk/access_test.odin#L964-L1011)).
- **Previous L1 (Fixed)**: `read_context` ([imk/access.odin](../../imk/access.odin#L152-L161)) now fails closed (`supported = false`) when `c.marked_range == nil` or `c.marked_range` returns `!mr_ok`. Covered in `test_marked_range_failures_and_same_location_mismatch` ([imk/access_test.odin](../../imk/access_test.odin#L757-L785)).
- **Previous L2 (Fixed)**: `replace_exact` ([imk/access.odin](../../imk/access.odin#L254-L259)) now rejects `exp_u16 == 0 || new_u16 == 0` with `.Invalid_Range`. Covered in `test_shift_utf16_range_domain_and_replace_exact_empty` ([imk/access_test.odin](../../imk/access_test.odin#L1013-L1039)).

---

## Acceptance Check

1. **`imk/client_call.m` catches raised `NSException`s in debug and release builds**: **Met.**
   - All 9 methods (`konbu_client_supports_property`, `konbu_client_bundle_identifier`, `konbu_client_selected_range`, `konbu_client_marked_range`, `konbu_client_string_from_range`, `konbu_client_insert_text`, `konbu_client_set_marked_text`, `konbu_client_window_level`, `konbu_client_first_rect`) wrap one `IMKTextInput` message send in `@autoreleasepool { @try { ... } @catch (id e) { ... return false; } }`, preset `actualRange` to `NSMakeRange(NSNotFound, NSNotFound)`, free any temporary `malloc` buffer on unwind, and contain no logic or logging.
   - Signatures match macOS SDK `HIToolbox/IMKInputSession.h` and `TextServices.h` (`_Static_assert((uint64_t)NSNotFound == 0x7FFFFFFFFFFFFFFFULL)`, `kTSMDocumentSupportDocumentAccessPropertyTag == 'dapy'` = `0x64617079`). `nm -u` on `.raven/imk/client_call_{debug,release}.o` confirms only Foundation/ObjC runtime/`malloc`/`free` symbols are referenced.
   - Compiled with `-fobjc-arc -fobjc-arc-exceptions -Wall -Wextra -Werror` in both debug (`clang -O0 -g` + Odin `-o:none`) and release (`clang -O2` + Odin `-o:speed`) modes via [tests/test_imk_client.py](../../tests/test_imk_client.py), and verified against a dynamically registered `KonbuMockIMKClient` class raising `NSRangeException` across all 9 methods in [imk/client_darwin_test.odin](../../imk/client_darwin_test.odin). Independently re-run: 15/15 tests passed in both modes with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and 0 leaks.

2. **Context rule, exact replacement and undo rules of design 10.4, offsets converted only through `core/text`**: **Met.**
   - `read_context` and `read_context_side` ([imk/access.odin](../../imk/access.odin#L152-L184), [L412-L484](../../imk/access.odin#L412-L484)) enforce document access support, refuse when `marked_range` fails or active marked text exists, read up to 40 UTF-16 units independently on left and right, enforce cursor-side `±1` split-surrogate tolerance and far-end `±1` expansion bound, require `len(units) == actual.length`, cut off broken half surrogate pairs at either end, and reject interior lone surrogates.
   - `read_range_exact`, `verify_exact`, `replace_exact`, `undo_commit`, and `shift_utf16_range` enforce exact `actualRange` equality, strict UTF-16 decoding, non-empty replacement/undo text, exact pre-read before writing, and exact post-read / `markedRange` verification after writing.
   - All UTF-8 <-> UTF-16 length/offset conversions and range shifts in `imk/access.odin` and `imk/fake_client.odin` go exclusively through `konbu:core/text` (`unit_count`, `utf16_of_byte`, `byte_of_utf16`, `range_ok`, `shift_range`), establishing `core/text`'s Lean `no_fault` preconditions (`MAX_TEXT_BYTES` and `2 * MAX_TEXT_BYTES`) at the shell boundary per design 3.1.

3. **Fake-client scenarios and no lost or duplicated text**: **Met.**
   - [imk/fake_client.odin](../../imk/fake_client.odin) and [imk/access_test.odin](../../imk/access_test.odin) cover all required scenarios: no document access (`no_document_access` and `selected_range_not_found`), ignored replacement range (undo rollback and replacement stop), shorter returned range (cursor-adjacent and non-adjacent), range past end (clamped and throwing), unwritten `actualRange` (both, left-only, right-only), surrogate pairs at both context limits (`Expand`, `Shrink`, `Broken_Half`), text changed between calls (pre-replace, pre-undo, mid-replace, mid-undo), plus `throw_on_marked_range`, post-`set_marked_text` `marked_range` failures/mismatches, and domain/empty-text boundaries. No tested scenario loses or duplicates text.

4. **Word, Excel and PowerPoint never call `selectedRange`**: **Met.**
   - `is_excluded_bundle_id` excludes `com.microsoft.Word`, `com.microsoft.Excel`, and `com.microsoft.Powerpoint` (case-insensitive) inside `document_selection` ([imk/access.odin](../../imk/access.odin#L65-L95)) before `c.selected_range` is invoked.
   - `tests/test_imk_client.py:check_single_selected_range_caller` and direct grep across all `imk/` production files confirm [imk/access.odin:92](../../imk/access.odin#L92) is the sole `Client.selected_range` call site in `imk/`. Both [imk/access_test.odin](../../imk/access_test.odin#L92-L135) and [imk/client_darwin_test.odin](../../imk/client_darwin_test.odin#L377-L387) assert `selected_range_calls == 0` under all three bundle IDs and when `bundleIdentifier` fails.

5. **Nothing logs text**: **Met.**
   - Static checks (`tests/test_imk_client.py:check_no_logging`) and direct grep/inspection of all production files under `imk/` confirm zero logging imports or calls (`core:fmt`, `core:log`, `NSLog`, `printf`, `os_log`, `os.write`, `stdout`/`stderr`).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log` (all timestamps strictly after source and `mise.toml` edits):

- **Overall metrics (all 8 `core/*` packages)**:
  - `passed`: `true`
  - `core_entries_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`59/59`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`71/71`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`59/59`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.41%` (`169/170` counted, `0` equivalent, threshold `>= 80.0%`)
  - `equivalent_mutants_pct`: `0.00%` (threshold `<= 10.0%`)
  - `obligations_covered_pct`: `100.00%` (`59/59`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`21/21`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.68%` (`150/152`, threshold `>= 95.0%`)
  - `core_lines`: `2072/20319` (`10.20%`)
- **Lean (`6` packages, `38` procedures, `50/50` theorems, `38/38` `no_fault` obligations, `106/107` mutants killed)**:
  - `core/text` (consumed by `imk`): `7/7` procedures mapped, `0` exemptions, `fresh = true` (`proofs/extracted/Text.lean`), `9/9` theorems passed, `7/7` `no_fault` obligations covered, `21/21` mutants killed (`100.0%`).
  - Other Lean packages intact: `core/dict` (`8/8` procs, `13/13` thms, `8/8` `no_fault`, `21/22` mutants), `core/kana` (`5/5`, `7/7`, `5/5`, `15/15`), `core/lattice` (`9/9`, `11/11`, `9/9`, `26/26`), `core/rank` (`4/4`, `5/5`, `4/4`, `8/8`), `core/segs` (`5/5`, `5/5`, `5/5`, `15/15`).
- **Quint (`2` packages, `21` procedures, `21/21` actions, `150/152` branches, `21/21` probes, `63/63` mutants killed)**:
  - `core/compose`: `14/14` procs, depth `4`, `apalache_ok = true`, `14/14` actions, `100/102` branches (`98.04%`), `7/7` witnesses, `14/14` probes, `42/42` mutants killed.
  - `core/request`: `7/7` procs, depth `7`, `apalache_ok = true`, `7/7` actions, `50/50` branches (`100.0%`), `3/3` witnesses, `7/7` probes, `21/21` mutants killed.
- **Assessment**:
  - `S05a-client-layer` introduces no new `core/*` packages (`imk` is a Darwin/shell integration package per design 3). Coverage did not drop, `coverage/thresholds.json` and `coverage/map.json` were not weakened, all 21/21 negative coverage tests in `tests/coverage_negative.py` pass, `core/text` extractions/proofs remain fresh with 100% mutants killed, and `imk` establishes `core/text`'s `no_fault` preconditions (`MAX_TEXT_BYTES` and `2 * MAX_TEXT_BYTES`) at the shell boundary per design 3.1.

---

## Findings

### Low Severity

#### L1 (Low) — `undo_commit` post-call `marked_range` failure / `mr.length == 0` fallback does not disambiguate strict-prefix commits
- **File and lines**: [imk/access.odin](../../imk/access.odin#L384-L400)
- **Evidence**:
  - When `committed_text` is a strict prefix of `restored_marked_text` (for example, abbreviated surface `"おつ"` committed from reading `"おつかれ"`), if pre-call `marked_range` succeeds, `set_marked_text` honors `replacementRange` (buffer becomes `"今日はおつかれ"` with marked `[3, 7)`), and post-call `marked_range` then fails (`!mr_ok`) or returns `NOT_FOUND_RANGE` while `string_from_range` still succeeds, line 394 evaluates `committed_text != restored_marked_text && verify_exact(c, target, committed_text, allocator) == .Ok`. Because `[3, 5)` of `"今日はおつかれ"` starts with `"おつ"`, `verify_exact` returns `.Ok` and line 395 calls `set_marked_text("", {0, 0}, NOT_FOUND_RANGE)`, deleting the active marked range (`"おつかれ"`) instead of restoring `"おつ"`.
  - Symmetrically, at line 384 (`mr.location == target.location && mr.length == 0`), if `restored_marked_text` is a strict prefix of `committed_text` and the client left `committed_text` untouched at `target`, checking `verify_exact(c, expected_marked, restored_marked_text, allocator) == .Ok` without confirming `verify_exact(c, target, committed_text, allocator) != .Ok` could overwrite the prefix of `committed_text`.
- **Required change**: Guard the clear branch at [imk/access.odin:394](../../imk/access.odin#L394) so it does not clear when `strings.has_prefix(restored_marked_text, committed_text)` (or confirm `verify_exact(c, expected_marked, restored_marked_text, allocator) != .Ok` before clearing), and guard the `mr.length == 0` restore branch at [imk/access.odin:384](../../imk/access.odin#L384) with `verify_exact(c, target, committed_text, allocator) != .Ok` and `!strings.has_prefix(committed_text, restored_marked_text)`. Add unit tests covering both prefix directions.

---

## Verification & Hygiene Check

- `.raven/workflow/verify.log` (finished `2026-12-28 04:37:23`, after all edits): `mise run test` (exit 0), `mise run coverage` (exit 0), `mise run verify:packages` (exit 0, `imk` closure `core/text`, `imk`, `vendor/raven/tests/parity_native/spec`), `mise run verify:safety` (exit 0, `100 files, 0 findings`, `odin check imk -no-entry-point` clean).
- Independent foreground checks: `python -B tests/test_imk_client.py` (exit 0, 15/15 tests in debug + release, 0 leaks) and `python -B .agents/odin-safety/check.py --strict imk` (exit 0, `6 files, 0 findings`).
- No `.main-version` files or merge conflict markers remain; `mise.toml` cleanly retains both `imk` and `worker` tasks.
- `imk/client_darwin.odin` and `imk/client_call.m` free every C allocation via `konbu_client_free` / `@autoreleasepool` / `-fobjc-arc-exceptions`, and every `proc "c"` callback in `imk/client_darwin_test.odin` sets `context = runtime.default_context()`.

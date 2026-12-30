# Independent Implementation Review: K1-kana-input

Date: 2026-12-30  
Slice: `K1-kana-input` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/K1-kana-input.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R3, R9, R10), [design.md](../design.md) (Sections 3, 5.1, 5.4, 7.1, 12, 15.4), [manual-check.md](../../docs/manual-check.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 2 low findings.

---

## Acceptance Check

1. **Pure core JIS key table, test comparison against a cited public source, and Lean proofs of totality, bounds safety, and ordinary Japanese reachability**: **Met.**
   - [core/kana/jis.odin](../../core/kana/jis.odin) implements `@(raven_checked)` `jis_kana_lookup(key_code: u16, shifted: bool) -> u32` and `jis_number_key(key_code: u16) -> u8` over bounds-checked `[96]u32` tables (`0x00..=0x5F`) following JIS X 6002:1980 and Google Mozc `src/data/preedit/mac-kana.tsv` (rev `83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb`), including ANSI fallback bindings (`0x32` → `ろ`, `Shift+0x1B` → `ー`) and JIS-only keys (`0x5D` → `ー`, `0x5E` → `ろ`, `0x5F` → `、`). The unreviewed `imk/kana_key_darwin.odin` file is deleted.
   - Independently cross-checked all 96 entries of both shifted and unshifted tables against macOS SDK HIToolbox `Events.h` virtual key codes and JIS X 6002:1980.
   - [core/kana/kana_test.odin](../../core/kana/kana_test.odin) (`test_jis_kana_table_against_mozc_mac_kana`) exhaustively verifies key codes `0..127` (shifted and unshifted) plus out-of-range key codes (`96`, `0x00FF`, `0xFFFF`) and `jis_number_key`.
   - [proofs/KanaProofs.lean](../../proofs/KanaProofs.lean) proves `jis_kana_lookup_spec`, unconditional fault freedom `jis_kana_lookup_ok`, `jis_kana_ordinary_japanese_typeable` (all 63 distinct codepoints: 46 gojuon, 9 small kana `ぁぃぅぇぉゃゅょっ`, `ー`, `゛゜`, `、。「」・`), `jis_kana_ansi_typeable` (same 63 codepoints without `0x5D`/`0x5E`/`0x5F`), `jis_kana_voiced_typeable`, `jis_number_key_spec`, and unconditional `jis_number_key_ok`.

2. **Pure core `゛`/`゜` voicing with Lean proofs and Quint-covered composition transition + replay**: **Met.**
   - [core/kana/jis.odin](../../core/kana/jis.odin) implements `@(raven_checked)` `apply_voicing(base: u32, mark: u32) -> u32`.
   - [proofs/KanaProofs.lean](../../proofs/KanaProofs.lean) proves against an independent association-list spec (`dakutenPairs`, `handakutenPairs`, no offset arithmetic): `apply_voicing_spec`, unconditional `apply_voicing_ok`, `apply_voicing_exact_domain` (iff characterization of the exact 21 dakuten and 5 handakuten bases), and `apply_voicing_len_preserved` (both UTF-8 byte length and UTF-16 code-unit length invariant for all `u32`). [core/kana/kana_test.odin](../../core/kana/kana_test.odin) (`test_apply_voicing_exhaustive`) checks all 65,536 BMP codepoints plus supplementary and `u32` boundary values.
   - [core/compose/compose.odin](../../core/compose/compose.odin) adds `@(raven_checked)` `replace_last(s: ^Compose) -> Effect`, modeled in [specs/compose_spec.qnt](../../specs/compose_spec.qnt) (`ReplaceLast`, `do_replace_last`, `transition_contract`, `classic_quiet`, `replace_last_witness`, `replace_last_traceTest`) and replayed natively via [replay/compose/main.odin](../../replay/compose/main.odin).
   - [engine/session_voicing.odin](../../engine/session_voicing.odin) routes voicing through `kana.apply_voicing` and `compose.replace_last`, resets the incremental lattice on in-place reading mutation, preserves settled prefixes and constraints, and rolls back state on OOM.

3. **Exhaustive check over the shipped romaji rule table running in `mise run test` and failing on intentional rule breakage**: **Met.**
   - [engine/fallback_romaji.odin](../../engine/fallback_romaji.odin) implements `verify_romaji_table(rules, pool)` checking well-formedness (`ValidRules`, printable ASCII inputs/carries, zero-padded unused slots, valid UTF-8 outputs in bounds, no conflicting duplicates), reachability of every rule via `core/kana.step`/`flush`, and typeability of all 126 distinct required outputs (all 46 gojuon, 21 voiced, 5 half-voiced, 12 small kana, all 36 standard contracted youon forms, and `ー、。「」・`).
   - Independently verified `FALLBACK_ROMAJI_RULES` matches `.raven/downloads/mozc/src/data/preedit/romanji-hiragana.tsv` (`323/323` rules exact).
   - `test_k1_shipped_romaji_table_exhaustive` in [engine/session_test.odin](../../engine/session_test.odin#L5191-L5306) runs in `mise run test` and verifies both the shipped 323-rule table and 8 intentional breakage classes (empty table, bad `in_len`/`carry_len`/`out_len`/OOB, invalid UTF-8, conflicting duplicate, deleted required rules, corrupted output). [cmd/konbu-eval/typing.odin](../../cmd/konbu-eval/typing.odin#L272) also invokes `engine.verify_romaji_table` on the dictionary's compiled romaji table.

4. **Behavioral parity with romaji across all states, modifiers, keyboards, limits, OOM, mode switches, and inapplicable voicing marks**: **Met.**
   - Verified in [engine/session_voicing.odin](../../engine/session_voicing.odin), [engine/session_keys.odin](../../engine/session_keys.odin), [imk/key_darwin.odin](../../imk/key_darwin.odin), [imk/controller_darwin.odin](../../imk/controller_darwin.odin), [imk/session_host.odin](../../imk/session_host.odin), and covered by `test_k1_direct_kana_voicing_and_punctuation` ([engine/session_test.odin](../../engine/session_test.odin#L5312-L5514)), `test_jis_kana_and_romaji_input_modes`, `test_kana_event_boundaries`, and `test_k1_kana_mode_full_matrix` ([imk/controller_darwin_test.odin](../../imk/controller_darwin_test.odin#L4713-L4943)):
     - Live on/off, candidate selection (`1`..`9` select candidates via `jis_number_key`; `Shift` + key / other kana keys commit and begin a new composition), pending/stale model score invalidation, settled prefix preservation, secure input, `Command`/`Control`/`Option`/`Caps Lock`, ANSI keyboard fallback (`0x32`/`Shift+0x1B`), cap/reading boundary (47/48), OOM rollback, mid-composition Romaji ↔ Kana ↔ Roman switches (flushing pending romaji before switching), direct JIS punctuation styles, and standalone `゛`/`゜` fallback when inapplicable.

5. **Undo, range check, and learning-free commit data hold the final precomposed reading (e.g. `が`, not `か゛`)**: **Met.**
   - In-place replacement in `s.reading_buf` followed by segment/conversion rebuild guarantees `display_segs[i].reading`, `out_inserted_read`, `pending_commit_reading`, `last_commit_reading`, and committed document text all hold precomposed `が` (verified in both engine and IMK tests).

6. **Documentation in `design-docs/design.md` and `docs/manual-check.md`**: **Met.**
   - [design-docs/design.md](../design.md#L186-L194) describes direct JIS kana mode, ANSI fallback, voicing, candidate/range-check/modifier handling, and explicitly separates what is proved in Lean 4, model checked in Quint, exhaustively checked in tests, tested only, and assumed.
   - [docs/manual-check.md](../../docs/manual-check.md#L25-L33) adds the `Direct Kana Typing (JIS)` manual verification section.

7. **`bundle:check` passes with all three input modes; no installation/registration**: **Met.**
   - [app/bundle/Info.plist](../../app/bundle/Info.plist) declares `Japanese`, `Kana`, and `Roman` in both `tsInputModeListKey` and `tsVisibleInputModeOrderedArrayKey`; [scripts/bundle.py](../../scripts/bundle.py#L29-L33) validates all three modes and `bundle:check` passes.

8. **No theorem, invariant, witness, fault probe, test, threshold, or gate removed or weakened; coverage figures do not fall**: **Met.**
   - Verified [engine/model_rank_test.odin](../../engine/model_rank_test.odin#L250-L270): Retry 1 removed only an unnecessary `5 ms` sleep while keeping `ROUND2_MIN_REMAINING_MS - 1` (`24 ms < 25 ms`) and all assertions intact.
   - Verified `specs/compose_spec.qnt` split of `safe` into `safe_text`, `safe_state`, `safe_scores`, `safe_contract` preserves all 15 properties at depth 4 and is enforced exact by `invariant_parts_problem` (`test_30` in `tests/coverage_negative.py`).
   - All coverage metrics held at `100%` or improved (`mutants_killed_pct` `99.71%` → `99.72%`, `core_lines` `7.14%` → `7.27%`).

---

## Independent Verification Commands Run

- `python3 -B .agents/odin-safety/check.py`: **PASS (exit 0)** — `odin safety: 196 files, 0 findings`.
- `python3 -B scripts/verify_packages.py`: **PASS (exit 0)** — `Darwin imports checked in 147 production files`, `imk` → `core/kana` boundary clean.
- `mise exec -- ./bin/raven-ir check-lean --fragment=advanced core/kana proofs/extracted/Kana.lean`: **PASS (exit 0)**.
- `mise exec -- ./bin/raven-ir check-quint --fragment=advanced core/compose specs/extracted/compose.qnt`: **PASS (exit 0)**.
- `mise exec -- ./bin/raven-quint check-codegen replay/compose/raven.model.json`: **PASS (exit 0)** — `codegen: 2 files up to date`.
- `mise exec -- quint test --main=compose_spec specs/compose_spec.qnt`: **PASS (exit 0)** — `3 passing` (`classic_after_space_traceTest`, `round2_fail_traceTest`, `replace_last_traceTest`).
- `python3 -B scripts/odin-build.py test core/kana ...`: **PASS (exit 0)** — `8/8` tests passed, `0B` leaked.
- `python3 -B scripts/odin-build.py test core/compose ...`: **PASS (exit 0)** — `5/5` tests passed, `0B` leaked.
- `python3 -B scripts/odin-build.py test engine ... -define:ODIN_TEST_NAMES=engine.test_k1_shipped_romaji_table_exhaustive,engine.test_k1_direct_kana_voicing_and_punctuation,engine.test_rank_two_round_success_fallback_and_deadline`: **PASS (exit 0)** — `3/3` tests passed, `0B` leaked.
- `python3 -B scripts/odin-build.py test imk ... -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_NAMES=imk.test_jis_kana_and_romaji_input_modes,imk.test_kana_event_boundaries,imk.test_k1_kana_mode_full_matrix`: **PASS (exit 0)** — `3/3` tests passed, `0B` leaked.
- `python3 -B scripts/bundle.py check --app bin/Konbu.app --typing eval/typing.tsv`: **PASS (exit 0)** — plist, notices, ad-hoc codesign, system-only linkage, `konbu --self-test PASS: selectors=12/12 lifecycle=OK typing=50/50 scenarios=27/27 panel=3/3 path_ok_failures=0`, real `IMKServer`, `konbu-ui smoke ok`.
- Verified file mtimes are all older than `.raven/coverage/report.json` and `.raven/workflow/verify.log`, zero `.main-version` files remain, and every command in `.raven/workflow/verify.log` (`test:product`, `test:coverage-tool`, `coverage`, `verify:packages`, `verify:safety`, `bundle`, `bundle:check`) ended with exit `0`.

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` (`passed = true`, `elapsed_seconds = 503.63`, `failures = []`):

- **Overall (10 `core/*` packages, 123 procedures, +4 over prior baseline)**:
  - `core_entries_pct`: `100.00%` (`123/123`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`123/123`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`157/157`, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`123/123`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.72%` (`359/360` non-equivalent; `361` counted, `1` equivalent = `0.28%` `<= 10.0%`, threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (`123/123`, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (`38/38`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `100.00%` (`316/316`, threshold `>= 95.0%`)
  - `core_lines`: `4,432/60,954` (`7.27%`)
  - `lean_audit`: `ran = true`, `ok = true`, `checked_modules = 14`, `checked_declarations = 7,317`, `problems = []`
- **Lean (`core/kana` for this slice; all 7 Lean packages `81/81` procs, `0` exemptions)**:
  - `core/kana`: `fresh = true`, `8/8` procedures mapped (`+3`: `jis_kana_lookup`, `jis_number_key`, `apply_voicing`), `16/16` functional theorems passed (`+9`), `8/8` `no_fault` obligations covered (all 3 new procedures unconditional), `24/24` mutants killed functionally (`jis_kana_lookup` `3/3` + 1 invalid compile/extract mutant, `jis_number_key` `3/3`, `apply_voicing` `3/3`, `0` survived, `0` equivalent).
- **Quint (`core/compose` for this slice; all 3 Quint packages `42/42` procs, `0` exemptions)**:
  - `core/compose`: `fresh = true`, `19/19` procedures mapped (`+1`: `replace_last`), Apalache depth `4` `4/4` parts passed (`safe_text`, `safe_state`, `safe_scores`, `safe_contract`), `19/19` actions reached (`100%`), `138/138` branches reached (`100%`), `14/14` witnesses reached (`+1`: `replace_last_witness`), `19/19` fault probes passed, `56/56` non-equivalent mutants killed (`57` counted, `1` justified equivalent in `compose.erase:111`, `compose.replace_last` `3/3` killed).
- **Assessment**: Formal coverage is strong, non-vacuous, fresh, and directly tied to production Odin code via `raven-ir` extraction and native `replay/compose` execution. All new core procedures are mapped with zero exemptions and 100% mutant kill rates.

---

## Findings

1. **Low — External selection change while findings panel is `Showing` in Kana mode leaks ASCII `'a'`/`'z'` into romaji typing**
   - **Location**: [imk/controller_darwin.odin:487](../../imk/controller_darwin.odin#L487), [imk/key_darwin.odin:231-238](../../imk/key_darwin.odin#L231-L238), [imk/fix_host.odin:1317-1324](../../imk/fix_host.odin#L1317-L1324)
   - **Evidence**: When `fix_state.sm.phase == .Showing` in Kana mode, `imp_handle_event` passes `fix_showing = true` to `translate_nsevent`, mapping unshifted `KEYCODE_A` (`0x00`) / `KEYCODE_Z` (`0x06`) to ASCII `'a'`/`'z'` instead of JIS kana `'ち'`/`'つ'`. If the user externally moved the selection before pressing `a` or `z`, `fix_handle_key` detects `!sel_same`, ends the findings flow, and returns `(false, false)`, causing `session_handle_key` to feed ASCII `'a'`/`'z'` into `engine.session_key` (emitting romaji `あ` or pending romaji `'z'`) rather than JIS `ち`/`つ`.
   - **Required change (optional follow-up)**: When `fix_handle_key` ends the flow on external selection change and falls through to normal typing in Kana mode, re-translate (or carry the physical JIS kana rune) so `0x00`/`0x06` type `ち`/`つ`.

2. **Low — Mid-`run_conversion` OOM during live voicing leaves `s.last_cands` overwritten and OOM test probes only `fail_at = 0`**
   - **Location**: [engine/session_voicing.odin:96-103](../../engine/session_voicing.odin#L96-L103), [engine/session.odin:921-923](../../engine/session.odin#L921-L923), [engine/session_test.odin:5469-5485](../../engine/session_test.odin#L5469-L5485)
   - **Evidence**: If `run_conversion(s, true)` succeeds in `convert(...)` (replacing `s.last_cands` with candidates for the new voiced reading) and then fails a later allocation (`next_disp` / `strings.clone` / `reserve(&s.out_marked.buf)`), `apply_kana_voicing` rolls back `s.comp` and `s.reading_buf` to the old unvoiced reading while `s.last_cands` remains for the aborted reading (`display_segs_valid` still prevents display corruption). `test_k1_direct_kana_voicing_and_punctuation` subtest 5 only injects `fail_at = 0` rather than sweeping all allocation indices.
   - **Required change (optional follow-up)**: Clear `s.last_cands` on `apply_kana_voicing` rollback (or delay swapping `s.last_cands` in `run_conversion` until display assembly succeeds) and iterate `fail_at` across all allocation sites of voicing in `test_k1_direct_kana_voicing_and_punctuation`.

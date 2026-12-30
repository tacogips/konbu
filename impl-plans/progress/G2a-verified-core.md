# G2a-verified-core Progress

Date: 2026-12-29

## Built

1. **`core/rank` — context-aware dictionary weight and 5-beam generation gating (design 6)**
   - Extended [core/rank/rank.odin](../../core/rank/rank.odin) with documented source constants (`DEFAULT_CONTEXT_DICT_WEIGHT = 0`, `DEFAULT_BEAM_DICT_PENALTY = 1500`, `INF_DICT_COST = 1_000_000_000`, `ROUND2_MIN_REMAINING_MS = 25`, `BEAM_MIN_REMAINING_MS = 60`, `PROB_SCALE = 1_000_000`, `DEFAULT_BEAM_MASS_THRESHOLD_PPM = 800_000`), `Kkc_Score` struct, and four `@(raven_checked)` procedures:
     - `effective_dict_weight`: selects `context_dict_weight` when context-aware weighting is enabled and active sanitized surrounding text contains lexical characters (`has_context`), else `dict_weight`.
     - `beam_candidate_cost`: adds clamped non-negative `beam_penalty` to `base_cost` in `i64` with saturation to `[-INF_DICT_COST, INF_DICT_COST]`.
     - `any_exact_argmax`: returns true iff every score in `scores` is valid (`valid && prob_ppm <= PROB_SCALE`) and at least one matched the greedy KKC argmax.
     - `should_run_generation`: returns false in `live` mode, when no generator is available, when user segment constraints exist, or when a deadline has `< BEAM_MIN_REMAINING_MS` remaining; in `full` mode runs 5-beam generation unless an exact argmax is already in the lattice and all scores are valid with summed mass `>= mass_threshold_ppm`.
   - Added unit tests `test_effective_dict_weight_and_beam_cost` and `test_generation_gating_live_and_full` in [core/rank/rank_test.odin](../../core/rank/rank_test.odin) (5/5 tests pass).
   - Regenerated [proofs/extracted/Rank.lean](../../proofs/extracted/Rank.lean) via `raven-ir extract-lean --fragment=advanced` and proved `effective_dict_weight_spec`/`_ok`, `beam_candidate_cost_spec`/`_ok`, `any_exact_argmax_spec`/`_ok`/`_ok_witness`, and `should_run_generation_spec`/`_ok`/`_ok_witness` in [proofs/RankProofs.lean](../../proofs/RankProofs.lean).

2. **`core/segs` — pure long-text chunk boundary selection (design 5.1, 5.4)**
   - Extended [core/segs/segs.odin](../../core/segs/segs.odin) with documented source constants (`UNPUNCTUATED_LOOKAHEAD = 8`, `MAX_LONG_RUNES = 1_048_576`), `Chunk_Cut` struct, and seven `@(raven_checked)` procedures:
     - `is_protected_codepoint` (`0x21..=0x7E`), `is_sentence_end_codepoint`, `is_closing_quote_codepoint`, `is_clause_punct_codepoint`, `is_safe_chunk_cut`.
     - `find_punctuation_cut`: Priority-1 sentence-ending punctuation (keeping immediate closing quotes/brackets attached while `<= pos + max_len`) then Priority-2 clause punctuation/whitespace, requiring `is_safe_chunk_cut`.
     - `choose_segment_cut`: Priority-3 unpunctuated chunk boundary selection (safe bunsetsu cut with intact lookahead -> any safe bunsetsu cut `< max_len` -> any safe cut `<= max_len` -> fallback `pos + max_len` only when the entire window is one contiguous protected run).
   - Added `test_chunk_boundary_selection` in [core/segs/segs_test.odin](../../core/segs/segs_test.odin) (5/5 tests pass).
   - Regenerated [proofs/extracted/Segs.lean](../../proofs/extracted/Segs.lean) and proved exact functional specs, `Segs.choose_segment_cut_progress_safe` (every cut strictly advances within `min(len, pos + max_len)` and never splits a protected ASCII span when any safe cut exists in `(pos, pos + max_len]`), plus all `no_fault` theorems and witnesses in [proofs/SegsProofs.lean](../../proofs/SegsProofs.lean).

3. **`core/verify` — pure reading verifier for generated text (design 5.4, 5.5)**
   - Implemented [core/verify/chars.odin](../../core/verify/chars.odin), [core/verify/numeral_tables.odin](../../core/verify/numeral_tables.odin), and [core/verify/verify.odin](../../core/verify/verify.odin) (17 `@(raven_checked)` procedures, zero dictionary I/O — dictionary readings are passed as plain-data `dict_readings: []u32` and `dict_entries: []Dict_Entry`):
     - Surface validity (`is_valid_surface_codepoint`), kana/katakana/space equivalence (`runes_kana_equivalent`), compact hiragana encoding (`hira_enc_codepoint`), voiceless obstruent check (`is_voiceless_obstruent`), rendaku unvoicing (`rendaku_unvoice`), and Arabic/full-width/kanji digit decoding (`digit_value`).
     - Bitmask literal matcher (`advance_lit`) and Japanese numeral/date/counter matchers (`match_single_digit`, `match_place_digit`, `match_group_9999`, `match_special_counter`, `match_japanese_integer`, `parse_arabic_int`, `parse_kanji_numeral`).
     - Protected ASCII span verifier (`verify_protected_spans`), dictionary entry matcher with initial rendaku and final sokuonbin (`match_dict_entry`), and full DP reading verifier (`verify_reading`: kana, dictionary readings, unit symbols `%`/`％`/`℃`/`°`/`・`, Arabic & kanji numerals, dates, special counters, decimals, and fractions).
     - **Round 8 `ぶんの` fraction repair**: `verify_reading` passes `dig_len = 0` to `match_japanese_integer` for both denominator and numerator in `ぶんの` fractions, accepting only standard positional Japanese integers and rejecting digit-by-digit fraction readings (e.g., `"いちにぶんのさんよん"` vs `"34/12"`, `"いちぜろぶんのさん"` vs `"3/10"`).
   - Added unit tests in [core/verify/verify_test.odin](../../core/verify/verify_test.odin): `test_verify_general_rules_and_fraction_repair` and `test_verify_220_synthetic_pairs` (220+ synthetic right and wrong pairs including all Round 8 fraction repairs; 2/2 tests pass).
   - Extracted [proofs/extracted/Verify.lean](../../proofs/extracted/Verify.lean) via `raven-ir extract-lean --fragment=advanced` and proved all 17 procedures in [proofs/VerifyProofs.lean](../../proofs/VerifyProofs.lean): exact functional specs for all 17 procedures, `Verify.match_japanese_integer_positional_only` (proving `dig_len = 0` matches positional integers only), `Verify.verify_reading_spec` and `Verify.verify_reading_sound` (proving any accepted surface has valid codepoints, keeps all protected ASCII spans in order, and decomposes via `Decomp` into valid parts whose readings cover the input), plus all 17 `no_fault` theorems and witnesses.

4. **Coverage mapping, package policy, build checks, and design doc**
   - Mapped all 4 new `core/rank` procedures, 7 new `core/segs` procedures, and 17 `core/verify` procedures (0 exemptions) in [coverage/map.json](../../coverage/map.json).
   - Registered `core/verify` (portable core package with dedicated pooled `test_group: "verify"`) in [scripts/packages.json](../../scripts/packages.json) and added `odin check core/verify -no-entry-point` to `verify:safety` in [mise.toml](../../mise.toml).
   - Updated [design-docs/design.md](../../design-docs/design.md) package table, theorem table, and `no_fault` precondition table.
   - Left `engine/`, `model/`, and `dictfile/` untouched (wired in slice `G2-verified-conversion`).
   - Did not open or reference AJIMEE-Bench or AFH-400.

## Verification

1. **Extraction freshness & `raven-ir obligations`** (all exited 0):
   - `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced core/rank proofs/extracted/Rank.lean` -> `ok`
   - `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced core/segs proofs/extracted/Segs.lean` -> `ok`
   - `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced core/verify proofs/extracted/Verify.lean` -> `ok`
   - `raven-ir obligations --fragment=advanced`: `core/rank` (7 obligations, 8 mapped `no_fault`), `core/segs` (8 obligations, 12 mapped `no_fault`), `core/verify` (13 obligations, 17 mapped `no_fault`) — 100% covered.

2. **Lean compilation, `-DwarningAsError=true`, axiom/definition audit, and mapped theorem/obligation checker**:
   - `RAVEN_LEAN_SRC=. RAVEN_LEAN_OLEAN=.raven/g2a-olean ./bin/raven-lean olean proofs/RankProofs.lean`:
     - `definition audit ok: ./proofs/extracted/Rank.lean (267 declarations, only propext/Classical.choice/Quot.sound)`
     - `definition audit ok: ./proofs/RankProofs.lean (287 declarations, only propext/Classical.choice/Quot.sound)`
   - `RAVEN_LEAN_SRC=. RAVEN_LEAN_OLEAN=.raven/g2a-olean ./bin/raven-lean olean proofs/SegsProofs.lean`:
     - `definition audit ok: ./proofs/extracted/Segs.lean (309 declarations, only propext/Classical.choice/Quot.sound)`
     - `definition audit ok: ./proofs/SegsProofs.lean (614 declarations, only propext/Classical.choice/Quot.sound)`
   - `RAVEN_LEAN_SRC=. RAVEN_LEAN_OLEAN=.raven/g2a-olean ./bin/raven-lean olean proofs/VerifyProofs.lean`:
     - `definition audit ok: ./proofs/extracted/Verify.lean (500 declarations, only propext/Classical.choice/Quot.sound)`
     - `definition audit ok: ./proofs/VerifyProofs.lean (1314 declarations, only propext/Classical.choice/Quot.sound)` (exit 0; 186.94s user under heavy concurrent load ~47–58).
   - Focused Lean coverage checker (`scripts/coverage.py` `generate_lean_checker` + `lean --run` over `proofs.RankProofs`, `proofs.SegsProofs`, `proofs.VerifyProofs`):
     - `rc = 0`, `audit: {'problems': [], 'checked_modules': 6, 'checked_declarations': 3291}`
     - `core/rank`: `procs=8 thms=9/9 no_fault=8/8`
     - `core/segs`: `procs=12 thms=13/13 no_fault=12/12`
     - `core/verify`: `procs=17 thms=19/19 no_fault=17/17`

3. **Focused mutant killing on new procedures**:
   - `core/rank` (4 new procs, 11 deterministic mutants via `scripts/coverage.py` `evaluate_mutant`): `11/11` killed (`100%`, all `11/11` `func_killed=True`).
   - `core/segs` (7 new procs, 21 deterministic mutants via `scripts/coverage.py` `evaluate_mutant`): `21/21` killed (`100%`, all `21/21` `func_killed=True`).

4. **Parity against `.raven/genmai-source/new/engine/reading_verify.odin`**:
   - Ran a temporary parity harness against `.raven/konbu.dict` over every row of `eval/{mozc,context,mixed,names,short}.tsv` (plus one wrong perturbation per row) and 251 synthetic pairs (right and wrong):
     - `total=1493` (`eval_pairs=1242`, `synth_pairs=251`), `agreed=1483` (`true=789`, `false=694`), `round8_repaired=10`, `unexpected=0`.
     - Every difference (`10/10`) is the exact Round 8 `ぶんの` fraction repair (`genmai-source=true`, `core/verify=false`).

5. **Package boundaries, static safety, and full offline test suite**:
   - `timeout -k 5 900 mise run verify:packages`: exit 0 (`Darwin imports checked in 127 production files`, 9.20s).
   - `timeout -k 5 900 mise run verify:safety`: exit 0 (`odin safety: 174 files, 0 findings`, 6 Python tests + 7 Odin safety tests OK, 7.92s).
   - `timeout -k 5 600 mise run test`: exit 0 (478.30s; load 40.06; all Python test suites, all pooled Odin groups including `core/rank` 5/5, `core/segs` 5/5, `core/verify` 2/2, all serial groups including `imk` debug/ASan/release 63/63, `worker` normal/ASan/TSan 13/13, `panel` 7/7, `konbu-ui` 17/17, `test_ui.py`, `test_model_fetch_lifecycle.py`, and `coverage_negative.py` 30/30 passed).

## Retry Fix (`verify.log` failure in `mise run test`)

- **Root cause**: `imk.test_s08_stale_late_failed_round2_closed_and_three_failures` failed in `imk release` under load ~40–48 at line 872 (`strings.has_prefix(host_marked_text(&fc), "箸置")` while `model_round2_published`, `model_revisions`, and `set_marked_calls` all passed):
  1. The mock adapter in that test used `rank_deadline_ms = 200` (unlike later async tests in the same file which use `1000`), so under heavy concurrent lane load Round 2 expired against the 200 ms wall-clock deadline and fell back to held Round 1.
  2. `host_mock_score` distinguished Round 1 vs Round 2 via `call_num == 1`, which could race if a stale earlier key entered `host_mock_score` after `ctrl.score_calls` was reset.
- **Fix**: Updated [imk/model_host_darwin_test.odin](../../imk/model_host_darwin_test.odin) to distinguish Round 1 vs Round 2 by candidate prefix (`"箸置"`) and bumped `rank_deadline_ms` to `1000` (initial + reload) in `test_s08_stale_late_failed_round2_closed_and_three_failures`. Also tightened two `core/rank` summary/precondition descriptions in [design-docs/design.md](../../design-docs/design.md) to match the proved Lean statements (`use_context_weight && has_context`, `MAX_CANDIDATES` = 16).
- **Re-verified**: `python3 -B tests/test_imk_client.py` (debug/ASan/release 63/63 each), `mise run verify:packages`, `mise run verify:safety`, `raven-ir check-lean` on `core/{rank,segs,verify}`, and full `timeout -k 5 600 mise run test` (exit 0, 478.30s).

## Unverified

- Full `mise run coverage` (including all 51 `core/verify` mutant evaluations and unchanged Lean/Quint packages) was not run directly per `.raven/workflow/current.json` and is left to the workflow's verification step.

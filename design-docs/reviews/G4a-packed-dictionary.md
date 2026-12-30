# Independent Implementation Review: G4a-packed-dictionary

Date: 2026-12-29  
Slice: `G4a-packed-dictionary` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/G4a-packed-dictionary.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R2, R7, R9, R10), [design.md](../design.md) (Sections 3, 4.2, 5.2, 5.4), [measurements.md](../measurements.md), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 0 low findings.

All prior review findings (**M1**, **M2**, **L1**, **L2**) have been cleanly resolved and independently verified against the source code, tests, Lean proofs, coverage report, and `verify.log`.

---

## Resolution of Prior Findings

- **M1 (Resolved)**: `find_in_compact_blocks`, `read_from_compact_blocks`, `find_key_span`, `token_span_of` ([dictfile/compact.odin](../../dictfile/compact.odin)), and `key_of_token` ([dictfile/format.odin](../../dictfile/format.odin)) now bound decoded `tok_count` against `dir[blk + 1].aux_base - tok_cur` and `v.tok_count_v2` (preventing `u32` wraparound and unbounded spans on damaged `Key_Blocks` streams). Defense-in-depth `dictfile.token_count(v)` bounds are also enforced in [engine/engine.odin:629-635](../../engine/engine.odin#L629-L635), [686-698](../../engine/engine.odin#L686-L698), [1709-1718](../../engine/engine.odin#L1709-L1718) and [correct/recovery.odin:625-646](../../correct/recovery.odin#L625-L646). Verified by `test_compact_blocks_reject_corrupt_tok_count` ([dictfile/dictfile_test.odin:564-644](../../dictfile/dictfile_test.odin#L564-L644)) covering `33`, `0x7FFFFFFF`, `0xFFFFFFFE`, and `0xFFFFFFFF`.
- **M2 (Resolved)**: `validate_block_dir` ([dictfile/format.odin:502-549](../../dictfile/format.odin#L502-L549)) enforces strict lexicographic block-leader ordering via verified `dict.bytes_cmp(blocks, prev_off, prev_end, blocks[ls.off:ls.end]) >= 0`, establishing `Dict.find_compact_block_ok`'s `hmono` precondition at `dictfile.open` time. Verified by swapped and duplicate `Key_Blocks` / `Val_Blocks` leader cases in `test_v3_open_rejects_every_corrupt_section_offset_and_length` ([dictfile/dictfile_test.odin:490-530](../../dictfile/dictfile_test.odin#L490-L530)).
- **L1 (Resolved)**: [design-docs/design.md](../design.md#L138-L149) and [Section 5.4](../design.md#L239-L258) match the implemented `(value_idx:20, pair_id:14, cost_lo:14)` 6-byte token layout, row-mode + 64-bit bitmask + chunk-rank compact connections, strict leader monotonicity validation at open, and exact mapped Lean theorem names.
- **L2 (Resolved)**: `ensure_check_dict` / `check_start_run` ([app/konbu-ui/check.odin:287-297](../../app/konbu-ui/check.odin#L287-L297), [528-534](../../app/konbu-ui/check.odin#L528-L534)) surface `dictfile.error_message(derr)` in the Check page status, verified by `test_g4a_check_page_reports_old_dictionary_error_message` ([app/konbu-ui/check_test.odin:960-1010](../../app/konbu-ui/check_test.odin#L960-L1010)). Non-multiple-of-64 (`pos_count = 300`, bits 44 and 63) trailing-mask-bit rejection is verified in `test_v3_open_rejects_every_corrupt_section_offset_and_length` ([dictfile/dictfile_test.odin:531-562](../../dictfile/dictfile_test.odin#L531-L562)).

---

## Acceptance Criteria Checklist

1. **Lossless parity (`konbu-dict verify`, `check-source`, and identical `eval/` candidates/costs/order)**: **PASS**.
   - `.raven/konbu.dict` (`22,151,168` bytes / `22.15 MB` / `21.12 MiB`, magic `KNBDICT1`, version `3`, 15 sections, `pos=2672`) is byte-identical across repeated builds (`cmp` passed in `mise run dict:build`).
   - `konbu-dict verify` and `konbu-dict check-source` pass on all `1,281,963` entries, all `2,672 × 2,672` connections and segmenter pairs, penalties, symbols, single kanji, and `323` romaji rules.
   - `eval:dict` (`mozc 71.01%`, `names 29/30`, `mixed 24/24`, `short 29/30`, `0` invariant errors), `eval:typing` (`323/323` romaji, `50/50` exact, `0.43%`, `100k` fuzz), `eval:context` (`mozc 83.71%`, `context test 74.56%`, `230/230` live=classic, `0.79%` stability), and `eval:check` (`0.703/1k` FA, `0` auto, `69.40%` planted, `100%` complete) all pass in `.raven/workflow/verify.log`.
2. **Damaged/cut/foreign files and every length/offset refused at open; decoded word length checked on build and read; `core/dict` proofs speak about running code**: **PASS**.
   - `dictfile.parse_view` ([dictfile/format.odin:354-783](../../dictfile/format.odin#L354-L783)) validates magic, version, header fields, overflow-safe section alignment/bounds/non-overlap, `Key_Block_Dir`/`Val_Block_Dir` entries, leader spans, strict leader monotonicity (`hmono`), `parse_conn_compact` (all `VerifiedCompactConns` conjuncts including `row_bases`, `chunk_ranks` via `dict.popcount64`, and trailing mask bits), and `parse_seg_compact` (`row_map` bounds).
   - Decoded UTF-8 length (`<= MAX_COMPACT_STR_BYTES = 512`) and valid UTF-8 escapes are enforced at build ([cmd/konbu-dict/builder.odin:1265-1280, 1304-1330](../../cmd/konbu-dict/builder.odin#L1265-L1280), tested in `test_builder_checks_decoded_word_length`) and read ([dictfile/encode.odin:65-86, 221-267](../../dictfile/encode.odin#L65-L86), [dictfile/compact.odin:465-499](../../dictfile/compact.odin#L465-L499), tested in `test_read_rejects_overlong_decoded_word`).
   - All 12 new `@(raven_checked)` `core/dict` procedures are called directly by production v3 code in `dictfile/`, `engine/`, and `cmd/konbu-dict/`.
3. **Alternating before/after dictionary timing, `eval:keys` and `eval:typing` pass unchanged, file size & memory recorded in `design-docs/measurements.md`**: **PASS**.
   - 4× alternating A/B runs (`v1` mean open `0.377 ms`, p50 `0.0161 ms`, RSS `57.79 MB` vs `v3` mean open `1.094 ms`, p50 `0.0260 ms`, RSS `25.67 MB`, −55.6%), file size (`75.51 MB` -> `22.15 MB`, −70.7%), and end-to-end memory figures are documented in [design-docs/measurements.md](../measurements.md#L468-L500).
   - `eval:keys` (`no_model p50=0.0084ms p99=0.1171ms`, `blocked p50=0.0093ms p99=0.1281ms`, `300/300`, `text_match=true`, `path_ok_fail=0`) and `eval:typing` pass in `.raven/workflow/verify.log`.
4. **Old-format dictionary gives clear message or is rebuilt; never read wrongly**: **PASS**.
   - `dictfile.parse_view` rejects v1/v2 with `Error.Old_Version` and actionable rebuild guidance via `dictfile.error_message` across `cmd/konbu-cli`, `cmd/konbu-eval`, `cmd/konbu-dict`, `app/konbu`, and `app/konbu-ui` Check page.
   - `mise.toml` `[tasks.bundle]` checks `.raven/konbu.dict` magic `KNBDICT1` and version `3` and automatically runs `mise run dict:build` if absent or stale.
5. **Engine local connection table grows past initial size, with test**: **PASS**.
   - `sync_local_conns` ([engine/engine.odin:354-398](../../engine/engine.odin#L354-L398)) grows from `INITIAL_LOCAL_POS_STRIDE = 128` in 64-entry steps up to `pos_count` on both incremental append and full rebuild, and preserves buffer/stride invariants on OOM (`reset(e)`).
   - Verified by `test_local_conns_grows_past_initial_stride_and_handles_oom` and `test_compact_connections_local_pos_remap_parity` ([engine/engine_test.odin:1207-1504](../../engine/engine_test.odin#L1207-L1504)).
6. **No theorem, invariant, witness, fault probe, test, threshold or gate removed or weakened; coverage does not fall**: **PASS**.
   - All 8 original `core/dict` procedures/theorems and all other Lean/Quint specs, tests, and thresholds remain intact; `mutants_killed_pct` rose from `99.13%` to `99.62%`.

---

## Formal Coverage Assessment

From `.raven/coverage/report.json` (`passed: true`, `failures: []`, `elapsed_seconds: 214.94`):

- **Overall metrics**:
  - `core_entries_pct`: `100.00%` (`91/91`, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (`91/91`, `0` exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (`116/116`, threshold `>= 100.0%`)
  - `obligations_covered_pct`: `100.00%` (`91/91`, `0` uncovered, threshold `>= 95.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (`91/91`, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.62%` (`264/265` non-equivalent; `266` counted, `1` equivalent = `0.38% <= 10.0%`, threshold `>= 80.0%`)
  - `model_actions_reached_pct`: `100.00%` (`37/37`, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `100.00%` (`310/310`, threshold `>= 95.0%`)
  - `lean_audit`: `ok = true`, `4,858` declarations across `12` modules, `0` problems.
- **Lean (`core/dict`, changed in this slice)**:
  - `20/20` procedures mapped (8 existing + 12 new v3 primitives), `33/33` functional theorems passed, `20/20` `no_fault` obligations + witnesses passed, `58/58` mutants killed (`58/58` `functional_killed = true`, including `36/36` on the 12 new procedures), `0` exemptions, fresh extraction (`fresh: true`).
  - Every `no_fault` precondition (`VerifiedBlockDir`, `hmono`, `VerifiedTokenDir`, `VerifiedCompactConns`, pool/pair bounds) is now established at `dictfile.open` time (`parse_view`, `validate_block_dir`, `parse_conn_compact`) and every new `core/dict` procedure is directly invoked by production v3 code.
  - All other Lean packages (`core/kana`, `core/lattice`, `core/rank`, `core/segs`, `core/text`) remain fresh and passing (`30/30` procs, `37/37` theorems, `30/30` `no_fault`, `85/85` mutants killed).
- **Quint (`core/compose`, `core/fix`, `core/request`)**:
  - Unchanged in this slice; all 3 models pass (`41/41` procs, `37/37` actions, `310/310` branches, `26/26` witnesses, `7/7` Apalache checks ok, `121/122` non-equivalent mutants killed with `1` justified equivalent mutant).

---

## Verification Evidence

All commands in `.raven/workflow/verify.log` exited `0`:
- `mise run test` (146 CLI/core/dictfile/engine/correct/zenz tests, model tests, `imk`, `worker`, `panel`, `konbu-ui` 18/18, `test_ui.py`, `test_model_fetch_lifecycle.py`, `coverage_negative.py` 30/30)
- `mise run coverage` (`passed: true`, 0 failures)
- `mise run dict:build` (`22,151,168 B`, deterministic, `verify ok`, `check-source ok`)
- `mise run eval:dict`, `mise run eval:typing`, `mise run eval:context`, `mise run eval:check`, `mise run eval:keys`
- `mise run bundle` and `mise run bundle:check`
- `mise run verify:packages` (`125` production files) and `mise run verify:safety` (`171` files, `0` findings)

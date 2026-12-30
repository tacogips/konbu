# Independent Implementation Review: S03-conversion

Date: 2026-12-28  
Slice: `S03-conversion` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S03-conversion.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R6, R9, R10), [design.md](../design.md) (Sections 3, 5, 6, 7.2, 7.3, 15, 16), `.raven/workflow/verify.log`, `.raven/coverage/report.json`, `.raven/eval/report.json`.

**Decision: Approved (`approved: true`)** — 0 high, 0 medium, 1 low finding.

---

## Resolution of Prior Review Findings

All 6 findings from the previous review pass (2 medium, 4 low) were verified as fixed in code, tests, and verification logs:

1. **Prior Finding 1 (Medium — corrupt JSON in `.raven/eval/report.json`)**: Fixed.
   - `cmd/konbu-eval/main.odin:415` escapes `{` as `{{`, and `mise.toml` `eval:dict` validates `.raven/eval/report.json` with `json.load` and `assert r['gates']['all_passed']`.
   - Independently verified `.raven/eval/report.json` parses cleanly and reports `"all_passed": true`.
2. **Prior Finding 2 (Medium — resize growth split at internal segmenter boundaries)**: Fixed.
   - `engine/engine.odin:692-702` suppresses internal segmenter breaks strictly inside `[c.start, c.end)` while forcing breaks at `c.start` and `c.end`.
   - Verified by `test_resize_grow_across_segmenter_boundary` (`engine/engine_test.odin:963-1020`) covering both `[0, 6)` and `[3, 9)` growth across segmenter boundaries.
3. **Prior Finding 3 (Low — `rerank_candidates` proper-noun margin granularity)**: Fixed.
   - `candidate_replaces_proper_noun` (`engine/engine.odin:1366-1388`) checks per-segment proper-noun preservation and is covered by `test_rerank_name_margin_only_when_name_replaced` (`engine/engine_test.odin:1022-1071`).
4. **Prior Finding 4 (Low — `verify_protected_spans` checked only on top-1)**: Fixed.
   - `evaluate_set` (`cmd/konbu-eval/main.odin:128-135`) checks both `segments_match_reading` and `verify_protected_spans` across every candidate in `res.candidates`.
5. **Prior Finding 5 (Low — unreachable `'ー'` check in `rune_class`)**: Fixed.
   - Dead branch removed in `engine/translit.odin:26-31`, and `add_column_nodes` (`engine/engine.odin:534-559`) handles katakana runs containing `'ー'` while trimming leading `'ー'` and maintaining prefix consistency. Verified by `test_katakana_prolonged_mark_run` and `test_incremental_append_equals_full_rebuild` (`"コーヒーへんかん"`, `"らーめん"`).
6. **Prior Finding 6 (Low — surface byte pool fallback reservation)**: Fixed.
   - `FALLBACK_SURF_RESERVE :: int(lattice.MAX_READING) * 4` (256 bytes) reserved for fallback nodes in `push_lattice_node` (`engine/engine.odin:19, 388-394`), verified by `test_surface_pool_reserves_fallback_bytes`.

---

## Acceptance Check

1. **`konbu-cli` converts a reading and prints 16 best surfaces with costs and segments on the real dictionary**: Met.
   - Built `cmd/konbu-cli` in an isolated `raven builds run` directory and ran against `.raven/konbu.dict`:
     - `convert きょうはいいてんき` prints 16 distinct ranked candidates (`cost=11978..15517`) with `|`-separated `reading:surface` segments.
     - `segments まる` prints 24 candidates covering homophones, half-width katakana, symbols, and single kanji; `segments 123` prints half-width, full-width, positional kanji digits, and traditional kanji numeral.
2. **`mise run eval:dict` >= 70% top-1 on 307 Mozc rows, 73% reported, 0 reading/protected/`path_ok` failures**: Met.
   - Independently confirmed `eval/mozc.tsv` matches all 307 `Conversion Expected` rows of `.raven/downloads/mozc/src/data/dictionary_oss/evaluation.tsv` exactly, with BSD-3-Clause attribution in header.
   - `verify.log` and `.raven/eval/report.json` report:
     - `mozc`: top-1 `218/307` (`71.01%`, `tune=71.05%`, `test=70.97%`; gate `>= 70%` PASS; target `>= 73%` missed), top-16 `300/307` (`97.72%`).
     - `names`: `29/30` (`96.67%`), top-16 `30/30` (`100.00%`).
     - `mixed`: `24/24` (`100.00%`), top-16 `24/24` (`100.00%`).
     - `short`: `29/30` (`96.67%`), top-16 `30/30` (`100.00%`).
     - 0 reading mismatches, 0 protected span changes (checked across all candidates), 0 `path_ok` failures, 0 `feasible` failures, and 0 incremental mismatches across all 2,890 prefixes.
3. **All theorems and no-fault theorems of design 5.4 for `Lattice`, `Segs`, and `Rank` proved on extraction; `feasible` accepts every evaluation lattice**: Met.
   - Independently ran `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native ./bin/raven-ir check-lean --fragment=advanced` on `core/rank`, `core/segs`, and `core/lattice`: all three extractions (`proofs/extracted/{Rank,Segs,Lattice}.lean`) are fresh (`ok`).
   - All 21 functional theorems and 18 `no_fault` theorems (with inhabitance witnesses for all non-empty preconditions) in `RankProofs.lean`, `SegsProofs.lean`, and `LatticeProofs.lean` pass under `mise run coverage` without `sorry`, custom axioms, or warnings. Independent specifications (`Tiles`, `specPathCost`, `FeasibleSpec`, `HeapOrd`, `countIn`, `AstarInv`, `specPartition`, `specSettleFrom`, `specCommitBoundary`, `specMixInt`, `specAdmissible`) are substantive and non-vacuous.
   - `feasible` ran on every full and prefix lattice in `eval:dict` with `0` failures.
4. **Generated lattices <= 12 nodes match full enumeration; incremental append equals full rebuild for every prefix of every row**: Met.
   - `test_differential_12_node_enumeration` (`engine/engine_test.odin:354-563`) verifies 16-best agreement against exhaustive DFS enumeration across 20 randomized lattices of up to 12 nodes.
   - `cmd/konbu-eval/main.odin` checks every prefix of every row across all four sets (`2503 + 135 + 169 + 83 = 2890` prefixes) with 0 incremental mismatches.
5. **Engine time per key <= 0.5 ms at p50, with p99, load average, and footprint in report; full-capacity lattice returns a path**: Met.
   - `verify.log` and `.raven/eval/report.json` report (over 1,206 incremental keys at load `13.63/14.53/17.95`): `p50=0.0209 ms` (gate `<= 0.5 ms` PASS, target `<= 0.1 ms` met), `p95=0.0622 ms`, `p99=0.1272 ms` (target `<= 1.0 ms` met), `ri_phys_footprint=2.55 MB` (gate `<= 60 MB` PASS, target `<= 40 MB` met), `rss=50.84 MB`, `dictfile.open=0.411 ms`.
   - `test_full_capacity_4096_fallback` and `test_surface_pool_reserves_fallback_bytes` confirm full-capacity fallback succeeds and yields a valid path accepted by `feasible` and `path_ok`.
6. **Segment candidates include homophones, transliterations, symbols, and single kanji; resizing and fixed values act as constraints**: Met.
   - `engine.segment_candidates` covers homophones (direct + multi-morpheme), hiragana, full/half-width katakana, full/half-width ASCII, positional kanji digits, traditional kanji numerals, symbols, and single kanji (`test_segment_candidates_complete`, `konbu-cli segments`).
   - Shrinking resize, growing resize across internal segmenter boundaries, and fixed-value constraints are enforced and tested (`test_constraints_resize_and_fixed`, `test_resize_grow_across_segmenter_boundary`).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **Overall metrics (all passing against `coverage/thresholds.json`, unchanged from design 15.2)**:
  - `core_entries_pct`: `100.00%` (59/59, threshold `>= 100.0%`)
  - `core_mapped_pct`: `100.00%` (59/59, 0 exemptions, threshold `>= 90.0%`)
  - `mapped_passed_pct`: `100.00%` (71/71, threshold `>= 100.0%`)
  - `procs_with_killed_mutant_pct`: `100.00%` (59/59, threshold `>= 100.0%`)
  - `mutants_killed_pct`: `99.41%` (169/170 counted, 0 equivalent declared, threshold `>= 80.0%`)
  - `obligations_covered_pct`: `100.00%` (59/59, threshold `>= 95.0%`)
  - `model_actions_reached_pct`: `100.00%` (21/21, threshold `>= 100.0%`)
  - `quint_branches_reached_pct`: `98.68%` (150/152, threshold `>= 95.0%`)
  - `core_lines`: `2072/18097` (`11.45%`). The largest procedures outside `core/` are offline dictionary builders/verifiers, model loaders/Metal encoders, and conformance runners; all lattice DP/A*, segment partitioning/settling/resizing, and fixed-point ranking logic lives in `core/`.
- **Lean (added in S03)**:
  - `core/lattice`: `9/9` procs, `0` exemptions, `fresh=true`, `11/11` theorems passed (`add_node_spec`, `relax_least`, `forward_feasible`, `feasible_iff`, `feasible_optimal`, `path_ok_sound`, `path_ok_complete`, `path_cost_exact`, `heap_push_perm`, `heap_pop_min`, `next_best_sound`), `9/9` `no_fault` obligations covered, `26/26` mutants killed (`100%`).
  - `core/segs`: `5/5` procs, `0` exemptions, `fresh=true`, `5/5` theorems passed (`split_partition`, `keep_surface_reading`, `settle_monotone`, `commit_boundary_settled`, `resize_bounds`), `5/5` `no_fault` obligations covered, `15/15` mutants killed (`100%`).
  - `core/rank`: `4/4` procs, `0` exemptions, `fresh=true`, `5/5` theorems passed (`mix_exact`, `admissible_protected`, `choose_mem`, `choose_max`, `gain_spec`), `4/4` `no_fault` obligations covered, `8/8` mutants killed (`100%`).
  - Combined S03 Lean: `18/18` procs mapped, `21/21` functional theorems, `18/18` `no_fault` obligations, `49/49` mutants killed (`100%`).
- **Lean (other packages in tree)**:
  - `core/dict`: `8/8` procs, `13/13` theorems, `8/8` `no_fault`, `21/22` mutants killed.
  - `core/kana`: `5/5` procs, `7/7` theorems, `5/5` `no_fault`, `15/15` mutants killed.
  - `core/text`: `7/7` procs, `9/9` theorems, `7/7` `no_fault`, `21/21` mutants killed.
- **Quint (other packages in tree; no Quint package added in S03)**:
  - `core/compose`: `14/14` procs, `depth=4`, `apalache_ok=true`, `14/14` actions, `100/102` branches, `7/7` witnesses, `14/14` fault probes, `42/42` mutants killed.
  - `core/request`: `7/7` procs, `depth=7`, `apalache_ok=true`, `7/7` actions, `50/50` branches, `3/3` witnesses, `7/7` fault probes, `21/21` mutants killed.
- **Preconditions audit**: All preconditions emitted for `lattice.*`, `segs.*`, and `rank.*` match design 5.4 and are established by `konbu-dict verify` + `engine` bounds (`MAX_READING=64`, `MAX_NODES=4096`, `MAX_POS_COUNT=2672`, `MAX_WORD_COST=32767`, `DEFAULT_HEAP_CAP=32768 <= MAX_HEAP`, `MAX_STATES=8192`, `DEFAULT_SURF_CAP=262144 <= MAX_SURF_BYTES`, `MAX_CAND_BYTES=1024`).
- **Assessment**: Formal coverage is complete, non-vacuous, tied to production Odin sources via fresh `raven-ir` extraction, and kills 100% of mutants across all three new core packages. No test, threshold, or proof was weakened.

---

## Safety & Merge Hygiene

- `mise run verify:safety`: PASS (`87 files, 0 findings`, all strict `odin check`s, Python safety tests, and Odin safety examples passed).
- `mise run verify:packages`: PASS (Darwin imports verified in 66 production files; all package boundaries enforced cleanly after merge with `main`).
- `mise run test`: PASS (all Odin packages including `core/rank`, `core/segs`, `core/lattice`, and `engine` pass under `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, plus all 21 `tests/coverage_negative.py` cases).
- Merge hygiene: No `.main-version` files or conflict markers remain, and all S03 source/proof/config files predate `.raven/workflow/verify.log`, `.raven/coverage/report.json`, and `.raven/eval/report.json`.

---

## Findings

### Low

1. **`convert_with_prefix` does not accept or replay active constraints when building segments**
   - **File**: `engine/engine.odin:1012-1086` (specifically line `1068`)
   - **Evidence**: `convert_with_prefix` calls `build_candidate_from_path(e, reading, path_slice, surf_slice, nb.total_cost, nil, allocator)`, passing `nil` for `constraints`. If round 1 ran with fixed-value constraints (such as settled live-conversion segments in S08), a round-2 candidate returned by `convert_with_prefix` could merge a settled fixed-value node with an adjacent unsettled node when `dictfile.is_segment_boundary` returns `false` between their POS IDs.
   - **Required change**: Pass `constraints: []Constraint = nil` (or reuse the active constraint boundaries from the last `convert` call) into `build_candidate_from_path` when S08 wires second-round prefix search with settled segments.

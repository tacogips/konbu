# S03-conversion: Conversion engine and dictionary evaluation

## What was built

### Verified core packages (`core/` + Lean 4 proofs)
- **`core/rank/`** ([rank.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/core/rank/rank.odin), [rank_test.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/core/rank/rank_test.odin)):
  - Verified procedures: `mix`, `admissible`, `choose`, `gain`.
  - Fresh `raven-ir` extraction: [proofs/extracted/Rank.lean](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/proofs/extracted/Rank.lean).
  - Lean proofs ([proofs/RankProofs.lean](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/proofs/RankProofs.lean)): `mix_exact`, `admissible_protected`, `choose_mem`, `choose_max`, `gain_spec`, plus all `*_ok` no-fault theorems and `*_ok_witness` inhabitance witnesses.
- **`core/segs/`** ([segs.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/core/segs/segs.odin), [segs_test.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/core/segs/segs_test.odin)):
  - Verified procedures: `split_path`, `keep_surface`, `settle`, `commit_boundary`, `resize`.
  - Fresh `raven-ir` extraction: [proofs/extracted/Segs.lean](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/proofs/extracted/Segs.lean).
  - Lean proofs ([proofs/SegsProofs.lean](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/proofs/SegsProofs.lean)): `split_partition`, `keep_surface_reading`, `settle_monotone`, `commit_boundary_settled`, `resize_bounds`, plus all `*_ok` no-fault theorems and `*_ok_witness` witnesses.
- **`core/lattice/`** ([lattice.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/core/lattice/lattice.odin), [lattice_test.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/core/lattice/lattice_test.odin)):
  - Verified procedures: `add_node`, `relax`, `forward`, `feasible`, `path_ok`, `path_cost`, `heap_push`, `heap_pop`, `next_best`.
  - Fresh `raven-ir` extraction: [proofs/extracted/Lattice.lean](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/proofs/extracted/Lattice.lean).
  - Lean proofs ([proofs/LatticeProofs.lean](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/proofs/LatticeProofs.lean)): `add_node_spec`, `relax_least`, `path_ok_sound`, `path_ok_complete`, `path_cost_exact`, `feasible_iff`, `feasible_optimal`, `heap_push_perm`, `heap_pop_min`, `forward_feasible`, `next_best_sound`, plus all `*_ok` no-fault theorems and `*_ok_witness` witnesses.

### Conversion engine, CLI, and evaluation harness
- **`engine/`** ([engine/translit.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/engine/translit.odin), [engine/engine.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/engine/engine.odin), [engine/engine_test.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/engine/engine_test.odin)):
  - Portable lattice builder over `dictfile.View` with pre-allocated reusable lattice/DP/A* buffers, cached POS rule IDs/masks (`Unknown`, `Number`, `KanjiNumber`, `FirstName`/`LastName`/`UniqueNoun`, `SuggestOnlyWord`, `IsolatedWord`), protected-span preservation, column-independent incremental append, second-round prefix-filtered A* continuation (`convert_with_prefix`), `lattice.path_ok` guarding with reading fallback, `lattice.feasible` certificate checking, segment splitting via `segs.split_path` + `dictfile.is_segment_boundary`, resizing and fixed-value constraints, `rank`-based candidate reranking, and full segment candidates (`segment_candidates`: homophones, hiragana, full/half-width katakana, full/half-width ASCII/digits, positional and traditional kanji numerals, symbols, and single kanji).
  - Offline tests covering differential 12-node exhaustive DFS enumeration vs 16-best A*, incremental append vs full rebuild equivalence across prefixes, full-capacity 4,096-node fallback (64 reserved slots), segment candidates, resize/fixed constraints, second-round prefix filtering, and transliteration/protected-span helpers.
- **`cmd/konbu-cli/`** ([cmd/konbu-cli/main.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/cmd/konbu-cli/main.odin)):
  - `konbu-cli convert [--dict PATH] [--limit N] READING` prints up to 16 best candidates with costs and `|`-separated segments.
  - `konbu-cli segments [--dict PATH] READING` prints segment candidates with kind tags.
- **`cmd/konbu-eval/`** ([cmd/konbu-eval/main.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/cmd/konbu-eval/main.odin), [cmd/konbu-eval/metrics_darwin.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/cmd/konbu-eval/metrics_darwin.odin), [cmd/konbu-eval/metrics_other.odin](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/cmd/konbu-eval/metrics_other.odin)):
  - Evaluates `mozc.tsv`, `names.tsv`, `mixed.tsv`, and `short.tsv` with deterministic hash-based `tune`/`test` split, verifies `path_ok`, `feasible`, reading preservation, protected spans, and prefix-by-prefix incremental append vs full rebuild equivalence on every prefix of every row, measures `dictfile.open`, per-key p50/p95/p99 latency over 1,206 incremental keys, `getloadavg`, and macOS `proc_pid_rusage` (`ri_phys_footprint` and `ri_resident_size`), and writes `.raven/eval/report.json`.
- **Evaluation datasets**:
  - [eval/mozc.tsv](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/eval/mozc.tsv): 307 exact `Conversion Expected` rows from Mozc `evaluation.tsv` (BSD-3-Clause notice recorded in header).
  - [eval/names.tsv](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/eval/names.tsv): 30 synthetic proper-noun rows.
  - [eval/mixed.tsv](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/eval/mixed.tsv): 24 synthetic mixed ASCII digit/Latin/symbol rows.
  - [eval/short.tsv](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/eval/short.tsv): 30 synthetic short/particle/greeting rows.
- **Shared configuration updates**:
  - [coverage/map.json](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/coverage/map.json): registered `rank` (4 procs), `segs` (5 procs), and `lattice` (9 procs).
  - [mise.toml](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/mise.toml): added `eval:dict` task and registered `core/rank`, `core/segs`, `core/lattice`, `engine`, `cmd/konbu-cli`, and `cmd/konbu-eval` in `test`, `verify:safety`, and `verify:packages`.

## Review fixes addressed (retry)

- **Finding 1 (Medium — corrupt JSON in `.raven/eval/report.json`)**: Escaped `{` as `{{` in `fmt.sbprintf(&jb, "    \"%s\": {{\n", st.name)` in `cmd/konbu-eval/main.odin` and added a `python -B -c "import json; r = json.load(open('.raven/eval/report.json')); assert r['gates']['all_passed'], r['gates']"` check to the `eval:dict` task in `mise.toml`.
- **Finding 2 (Medium — resize growth split at internal segmenter boundaries)**: Updated `build_candidate_from_path` in `engine/engine.odin` to suppress internal breaks (`brk = false`) strictly inside any constraint span `(c.start, c.end)` while keeping forced breaks at `c.start` and `c.end`. Added `test_resize_grow_across_segmenter_boundary` in `engine/engine_test.odin`.
- **Finding 3 (Low — `rerank_candidates` proper-noun margin granularity)**: Added `candidate_replaces_proper_noun` in `engine/engine.odin` so `replaces_name` is set only when a proper-noun segment of `cands[0]` is actually absent/changed in `cands[i]`. Added `test_rerank_name_margin_only_when_name_replaced` in `engine/engine_test.odin`.
- **Finding 4 (Low — `verify_protected_spans` only on top-1)**: Updated `evaluate_set` in `cmd/konbu-eval/main.odin` to verify protected spans across every `cand in res.candidates`.
- **Finding 5 (Low — unreachable `'ー'` check in `rune_class`)**: Removed the unreachable `|| r == 0x30FC` branch in `engine/translit.odin` and updated `add_column_nodes` in `engine/engine.odin` so `'ー'` continues katakana runs (while trimming leading `'ー'` and remaining prefix-consistent). Added `test_katakana_prolonged_mark_run` and extended `test_incremental_append_equals_full_rebuild` with `"コーヒーへんかん"` and `"らーめん"`.
- **Finding 6 (Low — surface byte pool fallback reservation)**: Added `FALLBACK_SURF_RESERVE :: int(lattice.MAX_READING) * 4` (256 bytes) in `engine/engine.odin` so regular `push_lattice_node` reserves tail bytes for fallback nodes. Added `test_surface_pool_reserves_fallback_bytes` in `engine/engine_test.odin`.

## Merge resolution with main

- Resolved merge conflicts in [coverage/map.json](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/coverage/map.json) and [mise.toml](file:///Users/taco/gits/tacogips/konbu-lanes/a/konbu/mise.toml), keeping both S03 (`core/rank`, `core/segs`, `core/lattice`, `engine`, `cmd/konbu-cli`, `cmd/konbu-eval`, `eval:dict`) and main (`core/kana`, `core/compose`, `replay/compose`, `model/*`, `verify:gekko`) entries intact, and harmonizing cross-package `--forbid` rules in `verify:packages`. No `.main-version` files or conflict markers remain.

## Commands run and results

1. **`mise run verify:packages`** — PASS (7.18s; Darwin imports checked in 56 production files; all core/engine/model/CLI/replay package boundaries verified).
2. **`mise run verify:safety`** — PASS (3.15s; 75 files, 0 findings; all strict `odin check`s, 6 Python tests, and 7 Odin safety example tests passed).
3. **`mise run eval:dict`** (runs `data:fetch`, `dict:build`, `konbu-eval dict`, and `json.load` validation of `.raven/eval/report.json`) — PASS (24.23s):
   - `.raven/konbu.dict`: 75,513,856 bytes (75.51 MB <= 80 MB), byte-for-byte deterministic, `verify` and `check-source` passed.
   - `dictfile.open`: `1.075 ms`.
   - `mozc.tsv` (307 rows): top-1 `218/307` (**71.01%**; `tune=71.05%`, `test=70.97%`; gate `>= 70%` **PASS**; target `>= 73%` **missed**), top-16 `300/307` (97.72%), `reading_err=0`, `prot_err=0` (checked across all candidates), `path_ok_err=0`, `feas_err=0`, `inc_err=0` (2,503 prefixes).
   - `names.tsv` (30 rows): top-1 `29/30` (96.67%), top-16 `30/30` (100.00%), 0 errors (135 prefixes).
   - `mixed.tsv` (24 rows): top-1 `24/24` (100.00%), top-16 `24/24` (100.00%), 0 errors (169 prefixes).
   - `short.tsv` (30 rows): top-1 `29/30` (96.67%), top-16 `30/30` (100.00%), 0 errors (83 prefixes).
   - Timing (1,206 incremental keys, load `38.68/24.58/23.18`): `p50=0.0130 ms` (gate `<= 0.5 ms` **PASS**, target `<= 0.1 ms` **met**), `p95=0.0382 ms`, `p99=0.0753 ms` (target `<= 1.0 ms` **met**).
   - Memory: `ri_phys_footprint=2.58 MB` (gate `<= 60 MB` **PASS**, target `<= 40 MB` **met**), `ri_resident_size=50.88 MB`.
   - `.raven/eval/report.json` parsed cleanly with Python `json.load` and `gates.all_passed == true`.
4. **`mise run test`** — PASS (306.32s; `verify:packages`, `verify:safety`, `build:ir`, offline Python suites, all Odin package test suites under `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` including `core/rank`, `core/segs`, `core/lattice`, `core/kana`, `core/compose`, `engine`, and all 21 `tests/coverage_negative.py` cases).
5. **`mise run coverage`** — PASS (1201.84s, cache=on):
   - `core_entries_pct`: 100.00% (`>= 100.0%`)
   - `core_mapped_pct`: 100.00% (`>= 90.0%`)
   - `mapped_passed_pct`: 100.00% (`>= 100.0%`)
   - `procs_with_killed_mutant_pct`: 100.00% (`>= 100.0%`)
   - `mutants_killed_pct`: 99.41% (`>= 80.0%`; `core/dict` 21/22, `core/kana` 15/15, `core/lattice` 26/26, `core/rank` 8/8, `core/segs` 15/15, `core/text` 21/21, `core/compose` 42/42, `core/request` 21/21)
   - `equivalent_mutants_pct`: 0.00% (`<= 10.0%`)
   - `obligations_covered_pct`: 100.00% (`>= 95.0%`)
   - `model_actions_reached_pct`: 100.00% (`>= 100.0%`)
   - `quint_branches_reached_pct`: 98.68% (`>= 95.0%`)
6. **CLI smoke tests** (`.raven/konbu-cli convert --dict .raven/konbu.dict きょうはいいてんき`, `.raven/konbu-cli segments --dict .raven/konbu.dict まる`) — PASS.

## What remains unverified

- Neural model reranking (`model/zenz`, `model/rwkv`, and end-to-end live-conversion evaluation with `eval:rank`) belongs to later slices (`S04`/`S06`/`S08`); this slice verifies dictionary-only conversion and the `core/rank` and `core/segs` formal primitives.
- The 73% aspirational Mozc top-1 target is missed at 71.01% (70% gate passed; top-16 recall is 97.72% for neural reranking).

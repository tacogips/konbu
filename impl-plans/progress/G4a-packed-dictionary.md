# Progress: G4a-packed-dictionary

## What was built

- **Verified v3 primitives in `core/dict/` & Lean proofs (`proofs/extracted/Dict.lean`, `proofs/DictProofs.lean`, `coverage/map.json`, `core/dict/dict_test.odin`)**:
  - Added 12 `@(raven_checked)` v3 primitives in `core/dict/dict.odin` (retaining all 8 existing v1 procedures unchanged): `pack_pos_pair`, `unpack_pos_pair`, `pack_compact_token`, `unpack_compact_token`, `pack_u24_rev`, `unpack_u24_rev`, `bytes_cmp`, `read_leader_span`, `find_compact_block`, `find_token_block`, `popcount64` (overflow-free SWAR), and `edge_cost_compact`.
  - Extracted `proofs/extracted/Dict.lean` (`raven-ir extract-lean --fragment=advanced`), proved functional specifications, `no_fault` obligations, and precondition witnesses for all 12 new procedures in `proofs/DictProofs.lean`, and mapped them in `coverage/map.json` (0 exemptions, 0 warnings, standard axioms only).
  - Added unit tests in `core/dict/dict_test.odin` (7/7 pass).
- **Packed v3 dictionary reader and open-time validator (`dictfile/encode.odin`, `dictfile/compact.odin`, `dictfile/format.odin`, `dictfile/dictfile_test.odin`)**:
  - Added compact value UTF-8 encoding/decoding and `decoded_key_len`, enforcing `MAX_COMPACT_STR_BYTES = 512` decoded length and valid UTF-8 escapes on both build and read.
  - Added `dictfile/compact.odin` implementing front-coded 32-entry key/value block search, 6-byte compact tokens, 3-byte `u24` reverse index, deduplicated segmenter rows, and compact bitmask+rank connection lookup by calling `core/dict`'s verified procedures directly so the Lean proofs speak directly about the running code.
  - Updated `dictfile/format.odin` to `VERSION = 3` (`V2_SECTION_COUNT = 15`), returning `Error.Old_Version` with `error_message(err)` rebuild guidance for v1/v2 files, and validating every section offset/length (overflow-safe), every `Key_Block_Dir`/`Val_Block_Dir` entry, leader span, and strict lexicographic block-leader monotonicity (establishing `hmono` for `core/dict.find_compact_block_ok`), every connection `row_bases`/`chunk_ranks`/trailing mask bit (via `dict.popcount64`), and every segmenter `row_map` entry at `open` time.
  - Bounded `tok_count` decoding in `find_in_compact_blocks`, `read_from_compact_blocks`, `token_span_of`, `find_key_span`, and `key_of_token` against `dir[blk + 1].aux_base - tok_cur` and `v.tok_count_v2` (preventing `u32` wraparound or unbounded spans on damaged `Key_Blocks` streams), with matching overflow-free `token_count(v)` bounds in `engine/engine.odin` and `correct/recovery.odin`.
  - Expanded `dictfile/dictfile_test.odin` (7/7 pass, zero leaks) covering v1/v2 `.Old_Version` rejection, truncated/foreign/corrupt files, 19 targeted v3 section/offset/directory/leader-order/rank/trailing-mask-bit (`pos_count = 300`)/row-map corruptions, corrupt `tok_count` (`33`, `0x7FFFFFFF`, `0xFFFFFFFE`, `0xFFFFFFFF`) rejection, and overlong decoded word (> 512 bytes) rejection on read.
- **Deterministic v3 dictionary builder & verifier (`cmd/konbu-dict/builder.odin`, `cmd/konbu-dict/verify.odin`, `cmd/konbu-dict/dict_test.odin`)**:
  - Updated `konbu-dict build` to emit deterministic v3 `konbu.dict` (`22,151,168` bytes / `22.15 MB` / `21.12 MiB` vs v1 `75,513,856` bytes / `75.51 MB` / `72.02 MiB`, −70.7%), preserving LE8 (`MAX_PENALTY`) and LT15 (`MAX_ROMAJI_*` + UTF-8) checks and checking decoded & encoded word lengths `<= 512` bytes.
  - Updated `konbu-dict verify` and `check-source` to validate all v3 structures, all `1,281,963` entries, and all `2,672 × 2,672` connection and segmenter pairs against the Mozc sources.
  - Expanded `cmd/konbu-dict/dict_test.odin` (7/7 pass, zero leaks) including multi-block escape/high-cost/reverse-index and decoded-length boundary tests (510 B accepted, 513 B rejected).
- **Engine local POS connection cache & recovery migration (`engine/engine.odin`, `engine/engine_test.odin`, `correct/recovery.odin`)**:
  - Added active-lattice local POS remapping (`pos_to_local`, `local_to_pos`, `local_penalties`, `local_conns`, `local_conns_stride`, `local_pos_count`, `local_bos_rid`) in `engine/engine.odin`, backed by `dict.edge_cost_compact`, with OOM-safe dynamic growth past `INITIAL_LOCAL_POS_STRIDE = 128`.
  - Added `test_compact_connections_local_pos_remap_parity` and `test_local_conns_grows_past_initial_stride_and_handles_oom` in `engine/engine_test.odin` (71/71 pass, zero leaks).
  - Migrated `correct/recovery.odin` to unified `dictfile` accessors with owned `Alternative.surface` cleanup (13/13 pass, zero leaks).
- **Clear old-version error messages & automatic bundle rebuild (`cmd/konbu-cli/main.odin`, `cmd/konbu-eval/*.odin`, `app/konbu/*.odin`, `app/konbu-ui/check.odin`, `app/konbu-ui/check_test.odin`, `mise.toml`)**:
  - Added `dictfile.error_message(derr)` reporting to CLI, evaluator, `app/konbu`, and `app/konbu-ui` Check-page dictionary-open failures (with regression test `test_g4a_check_page_reports_old_dictionary_error_message`).
  - Updated `mise.toml` `[tasks.bundle]` to verify `.raven/konbu.dict` begins with `KNBDICT1` + version `3` and automatically run `mise run dict:build` if absent or stale.
- **Documentation (`design-docs/design.md`, `design-docs/measurements.md`)**:
  - Updated `design-docs/design.md` sections 4.2 and 5.4 for v3 `konbu.dict` (exact 6-byte token layout `(value_idx:20, pair_id:14, cost_lo:14)`, strict block-leader monotonicity at open, row-mode + bitmask + chunk-rank connections, and mapped `*_spec` Lean theorem names).
  - Recorded file size, memory (`phys_footprint` & `rss`), alternating 4× A/B before/after dictionary timings, and evaluation results in `design-docs/measurements.md`.

## Review Fixes Addressed (`design-docs/reviews/G4a-packed-dictionary.md`)

- **M1**: Bounded `tc <= dir[blk + 1].aux_base - tok_cur` (and `tok_end <= v.tok_count_v2`) in `find_in_compact_blocks`, `read_from_compact_blocks`, `find_key_span`, `token_span_of`, and `key_of_token`; added overflow-free `token_count(v)` guards in `engine/engine.odin` (lines 631, 682, 1702) and `correct/recovery.odin` (line 643); added `test_compact_blocks_reject_corrupt_tok_count` covering `33`, `0x7FFFFFFF`, `0xFFFFFFFE`, and `0xFFFFFFFF`.
- **M2**: Added strict lexicographic block-leader monotonicity validation via verified `dict.bytes_cmp` in `validate_block_dir` (`dictfile/format.odin`), establishing `Dict.find_compact_block_ok`'s `hmono` precondition at `dictfile.open` time; added swapped and duplicate `Key_Blocks`/`Val_Blocks` leader tests in `dictfile/dictfile_test.odin`.
- **L1**: Updated `design-docs/design.md` lines 138–139, 147, 239–241, and 258 to match the implemented `(value_idx:20, pair_id:14, cost_lo:14)` token layout, row-mode + bitmask + chunk-rank representation, and mapped Lean theorem names.
- **L2**: Updated `ensure_check_dict` / `check_start_run` in `app/konbu-ui/check.odin` to surface `dictfile.error_message(derr)` on open failure, added `test_g4a_check_page_reports_old_dictionary_error_message` in `app/konbu-ui/check_test.odin`, and added non-multiple-of-64 (`pos_count = 300`, bits 44 and 63) trailing-mask-bit corruption tests in `dictfile/dictfile_test.odin`.

## Commands run and results

| Command | Exit | Key Result |
|---|---:|---|
| `timeout -k 5 900 mise run dict:build` | 0 | Deterministic v3 `.raven/konbu.dict`: `22,151,168 B` (`22.15 MB` / `21.12 MiB`), `verify ok`, `check-source ok` (`1,281,963` entries, `2,672×2,672` connections & segmenter, `323` romaji rules) |
| Before vs after 506-row `eval/` candidate dump comparison (`konbu-cli`) | 0 | `0` diffs across all `8,510` output lines (candidates, costs, segments, order) |
| Old v1 file CLI open check (`konbu-cli convert --dict <v1> あい`) | non-zero (expected) | Rejected with `Old_Version (dictionary file uses an older format (v1/v2); rebuild konbu.dict with 'mise run dict:build' or 'konbu-dict build')` |
| Focused Lean extraction, `CheckDict.lean` checker + axiom audit (`core/dict`, 20 procs) | 0 | `20/20` procs passed, `0` failures, `2` modules / `1,330` declarations / `0` audit problems |
| Focused Lean mutant evaluation on all 12 new `core/dict` procs (exact `coverage.py` sampler & `evaluate_mutant`) | 0 | `36/36` killed (`36/36` `functional_killed = true`, `0` survived, `0` invalid, `0` error) |
| `timeout -k 5 900 mise run verify:packages` | 0 | PASS (`125` production files) |
| `timeout -k 5 900 mise run verify:safety` | 0 | PASS (`odin safety: 171 files, 0 findings`, `6` tests OK) |
| `timeout -k 5 600 mise run test` | 0 | PASS (`412.99 s`, all Odin test groups including `dictfile` 7/7, `engine` 71/71, `correct` 13/13, `imk` 63/63 debug+asan, `konbu-ui` 18/18, `test_ui.py`, `test_model_fetch_lifecycle.py`, and `30/30` `coverage_negative.py` passed) |
| `timeout -k 5 900 mise run eval:dict` | 0 | PASS (`dictfile.open 1.083 ms`, `mozc 71.01%`, `names 29/30`, `mixed 24/24`, `short 29/30`, `0` invariant errs, p50 `0.0344 ms`, p99 `0.8377 ms` under load `49.68`, footprint `3.52 MB`, RSS `25.69 MB`) |
| `timeout -k 5 900 mise run eval:typing` | 0 | PASS (`323/323` romaji, `50/50` exact, `30/7,026 = 0.43%`, `fuzz 100k` passed; JSON output identical to v1 baseline) |
| `timeout -k 5 900 mise run eval:context` | 0 | PASS (`mozc 83.71%`, `context test 74.56%` / `+29.82 pts`, `230/230` live=classic, stability `0.79%`, req p50 `3.282 ms`, footprint `35.37 MB`, RSS `35.14 MB`) |
| `timeout -k 5 900 mise run eval:check` | 0 | PASS (FA `0.703/1k`, `0` auto, planted `69.40%`, `doc_2000 417.55 ms`, `100%` complete, footprint `49.14 MB`, RSS `37.90 MB`) |
| `timeout -k 5 900 mise run bundle` | 0 | PASS (`bin/Konbu.app` rebuilt & signed ad hoc with updated `konbu`, `konbu-ui`, and v3 `konbu.dict`) |
| `timeout -k 5 900 mise run bundle:check` | 0 | PASS (`selectors=12/12`, `typing=50/50`, `scenarios=27/27`, `panel=3/3`, `path_ok_failures=0`, `konbu-ui smoke ok`) |
| `timeout -k 5 900 mise run eval:keys` | 0 | PASS (`no_model p50=0.0088ms p99=0.1207ms`, `blocked p50=0.0089ms p99=0.1266ms`, `300/300`, footprint `8.34 / 37.68 MB`, RSS `47.53 / 51.64 MB`) |
| Alternating 4× A/B before vs after `konbu-eval dict` (load `36.80/41.79/46.40`) | 0 | v1 mean open `0.377 ms`, p50 `0.0161 ms`, p95 `0.0523 ms`, p99 `0.0965 ms`, foot `3.23 MB`, RSS `57.79 MB`; v3 mean open `1.094 ms`, p50 `0.0260 ms`, p95 `0.0701 ms`, p99 `0.1256 ms`, foot `3.52 MB`, RSS `25.67 MB`; `sets` 100% identical |

## What remains unverified

- Full repository-wide `mise run coverage` was not run directly (per `.raven/workflow/current.json`, deferred to the workflow verify step; focused Lean extraction, `CheckDict.lean` theorem/obligation/axiom audit across all 20 `core/dict` procedures, and exact `coverage.py` mutant evaluation across all 36 mutants of the 12 new `core/dict` procedures all passed with `36/36` functional kills).
- Interactive macOS installation and live typing in external applications (reserved for owner manual checks per `docs/manual-check.md`).

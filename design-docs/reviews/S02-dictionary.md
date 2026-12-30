# Independent Implementation Review: S02-dictionary

Date: 2026-12-27  
Slice: `S02-dictionary` ([slices.json](../../impl-plans/slices.json), [progress](../../impl-plans/progress/S02-dictionary.md))  
Reviewed against: [requirements.md](../requirements.md) (R1, R6, R9), [design.md](../design.md) (Sections 3, 4.1, 4.2, 4.3, 5.4, 5.5, 15), `.raven/workflow/verify.log`, `.raven/coverage/report.json`.

**Decision: Approved** — 0 high, 0 medium, 0 low findings.

---

## Acceptance Check

1. **Pinned Mozc sources, fetcher, and Git hygiene**: Met.
   - `data/sources.json` pins all 21 Mozc data files at revision `83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb` with URL, revision, byte size, SHA-256, licence, and use.
   - `scripts/fetch.py` downloads only missing files via `/usr/bin/curl --proto =https` with a neutral User-Agent (`curl/8.0`, no user/project detail), writes atomically via `.tmp` + `os.replace`, checks byte size and SHA-256 on every file in `data/sources.json`, removes corrupt newly downloaded files on mismatch, rejects unsafe relative/parent paths, and exits non-zero on any mismatch.
   - `.raven` is listed in `.gitignore` and `git ls-files .raven` returns empty. `mise run data:fetch` passed in `verify.log` (`21 files verified (0 downloaded)`), and `tests/test_fetch.py` (5 offline tests) passed in `mise run test`.
2. **Deterministic build <= 80 MB and verification**: Met.
   - `mise run dict:build` compiles `cmd/konbu-dict` with release flags, builds `.raven/konbu.dict` twice, checks byte-for-byte identity with `cmp`, enforces size <= 80,000,000 bytes (actual: `75,513,856` bytes = 75.51 MB), and runs both `konbu-dict verify` and `konbu-dict check-source`. All passed (exit 0) in `verify.log`.
   - `cmd/konbu-dict/builder.odin` writes atomically via a PID-scoped `.tmp` file + `os.rename` and uses a `write_all` loop guarding against short writes.
3. **1,281,963 source entries round-trip and absent-key lookups**: Met.
   - `cmd/konbu-dict/verify.odin` (`check_against_source`) parses all lines of `dictionary00.txt..dictionary09.txt` (validating tab delimiters and numeric fields), looks up every entry through `core/dict.find_key` and `core/dict.token_span`, matches token multiplicity 1-to-1 via a `matched_tokens` bitset, checks `lid`, `rid`, `cost`, and UTF-8 surface string, verifies `total_source_entries == len(v.tokens) == 1,281,963`, and confirms absent keys return `found == false`.
   - `verify_dictionary` additionally verifies every key (`744,004`) via `core/dict.find_key`, every value (`981,230`) via `core/dict.find_value`, and the full reverse-index bijection across all `1,281,963` tokens.
4. **Connection matrix, segmenter, and boundary penalties parity**: Met.
   - `check_against_source` compares all `2,672 × 2,672 = 7,139,584` connection costs via `core/dict.edge_cost`, directly evaluates `segmenter.def` in forward first-match-wins order across all `7,139,584` `(rid, lid)` pairs against `dictfile.is_segment_boundary`, and checks all `2,672` prefix/suffix penalties against `boundary.def`.
   - Independent Python `re.compile` cross-check run directly against `.raven/konbu.dict` and `.raven/downloads/mozc` confirmed: 0/7,139,584 segmenter mismatches, 0/2,672 boundary penalty mismatches, and 0/2,672 POS-matcher class mismatches across all 35 rules. All regex metacharacters present in `segmenter.def`, `boundary.def`, and `pos_matcher_rule.def` (`^`, `$`, `*`, `(`, `)`, `|`) are supported by `cmd/konbu-dict/pattern.odin`.
5. **Symbols, single-kanji, and romaji rules compiled in**: Met.
   - Compiled into 16 KB page-aligned sections (`Symbols`: 1,883 keys / 6,041 items; `Single_Kanji`: 3,726 keys / 23,690 items; `Romaji_Rules`: 323 rules) and checked by both `verify_dictionary` and `check_against_source`.
   - Independent Python check against `.raven/konbu.dict` confirmed 0/323 romaji rule mismatches (exact `input`, `output`, `carry`, and zero padding).
6. **Corrupt file handling, Lean theorems, and precondition verification**: Met.
   - `dictfile/format.odin` (`parse_view`) and `dictfile/mmap.odin` (`open`/`close`) reject empty/truncated, bad-magic, wrong-version, misaligned, bad-bounds, missing, and NUL-byte-path inputs without crashing and without faulting in bulk section payloads during `open`. Covered by `dictfile/dictfile_test.odin`.
   - `RAVEN_SPEC_ROOT=vendor/raven/tests/parity_native bin/raven-ir check-lean --fragment=advanced core/dict proofs/extracted/Dict.lean` passed (`ok`), confirming `proofs/extracted/Dict.lean` is a fresh extraction of `core/dict/dict.odin`.
   - `proofs/DictProofs.lean` proves all 13 functional theorems (`key_hash_spec`, `key_equal_spec`, `find_key_sound`, `find_key_complete`, `find_value_sound`, `find_value_complete`, `token_span_spec`, `token_span_bounds`, `unpack_pack`, `pack_unpack`, `edge_cost_spec`) and all 8 `*_ok` no-fault theorems with 6 precondition witnesses (plus unconditional `pack_token_ok`, `unpack_token_ok`), 0 `sorry`, 0 warnings, and clean axiom audit.
   - `cmd/konbu-dict/verify.odin` (`verify_dictionary`) checks every file-level precondition named in `DictProofs.lean` (`VerifiedTable` for key and value tables, `key_tokens` ascending/bounded, token POS `< pos_count <= 2672`, cost `<= 32767`, `value_idx < value_count`, canonical `pack/unpack`, per-key sort order, `connections` length `pos_count^2` and costs in `0..32767`), with negative corruption tests in `cmd/konbu-dict/dict_test.odin`.
7. **Offline `mise run test`, licences, and `single_kanji/README.md` note**: Met.
   - `mise run test` runs completely offline against the synthetic dictionary in `tests/data/src/` (9 entries, 4 POS IDs, 8 romaji rules) and an in-memory fake downloader in `tests/test_fetch.py`.
   - `licenses/MOZC.txt`, `licenses/IPADIC.txt`, `licenses/ICOT.txt`, and `licenses/OKINAWA.txt` contain the full upstream licence texts matching Mozc's `LICENSE` and `src/data/dictionary_oss/README.txt`.
   - `data/sources.json` records that `src/data/single_kanji/README.md` (verified SHA-256 `d17fdf3601ec902da922c50f12f12d59ba3cc92cf8e9b667caa988c1a0fa6d1e`) was read in full and holds no further licence terms (confirmed by reading the downloaded file).

---

## Formal Coverage Assessment

Figures from `.raven/coverage/report.json` and `.raven/workflow/verify.log`:

- **Overall metrics**:
  - `core_entries_pct`: `100.00%` (22/22, threshold >= 100.0%)
  - `core_mapped_pct`: `100.00%` (22/22, 0 exemptions, threshold >= 90.0%)
  - `mapped_passed_pct`: `100.00%` (29/29, threshold >= 100.0%)
  - `procs_with_killed_mutant_pct`: `100.00%` (22/22, threshold >= 100.0%)
  - `mutants_killed_pct`: `98.44%` (63/64 counted, 0 equivalent declared, threshold >= 80.0%)
  - `obligations_covered_pct`: `100.00%` (22/22, threshold >= 95.0%)
  - `model_actions_reached_pct`: `100.00%` (7/7, threshold >= 100.0%)
  - `quint_branches_reached_pct`: `100.00%` (50/50, threshold >= 95.0%)
  - `core_lines`: `472/7638` (`6.18%`; non-core `cmd/konbu-dict` procedures are offline file I/O compiler/verifier routines, while all dictionary lookup/decoding primitives live in `core/dict`).
- **Lean (`core/dict`, added in S02)**:
  - 8/8 procedures mapped, 0 exemptions, fresh extraction (`fresh = true`).
  - 13/13 functional theorems passed; 8/8 `no_fault` obligations covered (matching `bin/raven-ir obligations --fragment=advanced core/dict`).
  - 21/22 mutants killed (`95.45%`), 8/8 procedures have >= 1 killed mutant. The single surviving mutant (`core/dict/dict.odin:108`, `find_value`: `idx = 0 -> 1` in the `if cap == 0` guard) is unreachable under `VerifiedTable` (`slots.size = 2^k >= 1`) and `idx` is unused when `found == false`.
- **Lean (`core/text`, baseline)**: 7/7 procedures mapped, fresh extraction, 9/9 theorems passed, 7/7 `no_fault` obligations covered, 21/21 mutants killed.
- **Quint (`core/request`, baseline)**: 7/7 procedures mapped, fresh extraction, Apalache depth 7 (`apalache_ok = true`), 7/7 actions reached, 50/50 branches reached, 3/3 witnesses reached, 7/7 fault probes passed, 21/21 mutants killed.
- **Assessment**: Coverage is complete, non-vacuous, and directly tied to production Odin source via fresh `raven-ir` extraction. Thresholds in `coverage/thresholds.json` are unchanged and match design 15.2. No test, threshold, or proof was weakened.

---

## Correctness, Safety & Merge Hygiene Check

- **Memory & thread safety**: `mise run verify:safety` passed (`47 files, 0 findings`; `odin check -vet -vet-nil-deref -vet-uninitialized -vet-atomic-access` across all packages; Odin tests run with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and 0 leaks/bad frees). `dictfile.File` owns a read-only `MAP_PRIVATE` mapping with idempotent `close`, closing the fd on all paths and unmapping on validation failure. Map-key slice lifetimes in `builder.odin` are safe under LIFO `defer` cleanup order.
- **Package boundaries**: `mise run verify:packages` passed; `core/dict` imports only `raven:spec`, `dictfile` depends only on `core/dict` and stdlib, `cmd/konbu-dict` depends only on `core/dict`, `dictfile`, and stdlib, and Darwin-only imports are absent from all portable packages.
- **UTF-8, alignment & bounds**: `dictfile/encode.odin` and `compile_single_kanji` decode UTF-8 safely; `dictfile/format.odin` validates all header fields, page alignments, `u32` section counts, `u64` bounds without overflow, and sub-headers cleanly.
- **Merge hygiene**: No `.main-version` files or conflict markers remain; `mise.toml` cleanly integrates S02 tasks (`data:fetch`, `dict:build`, `core/dict`, `dictfile`, `cmd/konbu-dict`, `tests/test_fetch.py`) with `main` (S07 `model/*` and `scripts/build_ir_worker.py`); all source timestamps precede `.raven/coverage/report.json` and `.raven/workflow/verify.log`.

---

## Findings

None (0 high, 0 medium, 0 low).

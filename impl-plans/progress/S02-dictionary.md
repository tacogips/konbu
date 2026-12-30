# S02-dictionary Progress

Date: 2026-12-27

## Built

1. **Pinned Mozc sources, fetcher, and licences**
   - [data/sources.json](../../data/sources.json): Pinned all 21 Mozc data files at revision `83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb` with exact URLs, byte sizes, SHA-256 digests, licences, and uses. Explicitly records that `src/data/single_kanji/README.md` (SHA-256 `d17fdf3601ec902da922c50f12f12d59ba3cc92cf8e9b667caa988c1a0fa6d1e`) was read in full and holds no further licence terms.
   - [scripts/fetch.py](../../scripts/fetch.py): Downloads only missing files into `.raven/downloads/mozc` (gitignored) over HTTPS with a neutral user-agent, checks byte size and SHA-256 for every file in `data/sources.json`, unlinks newly downloaded corrupt files on mismatch, and exits non-zero on any mismatch.
   - [tests/test_fetch.py](../../tests/test_fetch.py): 5 offline unit tests covering skip-existing, download-missing, size mismatch failure, SHA-256 mismatch failure, removal of corrupt new downloads, and `data/sources.json` schema + `single_kanji/README.md` note verification.
   - [licenses/](../../licenses/): Checked in full upstream licence notices (`MOZC.txt`, `IPADIC.txt`, `ICOT.txt`, `OKINAWA.txt`, `README.md`).

2. **`core/dict` (Lean-verified package)**
   - [core/dict/dict.odin](../../core/dict/dict.odin): Implemented all 8 lookup and decoding procedures (`key_hash`, `key_equal`, `find_key`, `find_value`, `token_span`, `pack_token`, `unpack_token`, `edge_cost`) over flat slices (`[]u8`, `[]u32`, `[]u64`, `[]i16`), with unit tests in [core/dict/dict_test.odin](../../core/dict/dict_test.odin).
   - [proofs/extracted/Dict.lean](../../proofs/extracted/Dict.lean): Fresh Lean extraction via `bin/raven-ir extract-lean --fragment=advanced`.
   - [proofs/DictProofs.lean](../../proofs/DictProofs.lean): Proved all 13 functional theorems (`Dict.key_hash_spec`, `Dict.key_equal_spec`, `Dict.find_key_sound`, `Dict.find_key_complete`, `Dict.find_value_sound`, `Dict.find_value_complete`, `Dict.token_span_spec`, `Dict.token_span_bounds`, `Dict.unpack_pack`, `Dict.pack_unpack`, `Dict.edge_cost_spec`, plus `VerifiedTable` invariants) and all 8 `*_no_fault` theorems (`Dict.key_hash_ok`, `Dict.key_equal_ok`, `Dict.find_key_ok`, `Dict.find_value_ok`, `Dict.token_span_ok`, `Dict.pack_token_ok`, `Dict.unpack_token_ok`, `Dict.edge_cost_ok`) with precondition witnesses; 0 `sorry`, 0 warnings under `-DwarningAsError=true`, axiom audit clean (only `propext`, `Classical.choice`, `Quot.sound`).

3. **`dictfile/` (binary format, key encoding, and read-only `mmap` reader)**
   - [dictfile/format.odin](../../dictfile/format.odin): `KNBDICT1` v1 binary format with 16 KB page-aligned sections (`Key_Bytes`, `Key_Offsets`, `Key_Slots`, `Key_Tokens`, `Tokens`, `Value_Bytes`, `Value_Offsets`, `Value_Slots`, `Value_Tok_Offsets`, `Value_Tok_Indices`, `Connections`, `Segmenter_Bits`, `Penalties`, `Pos_Classes`, `Pos_Rules`, `Symbols`, `Single_Kanji`, `Romaji_Rules`), `parse_view` header/section-bounds validation without touching section payloads, and read helpers (`is_segment_boundary`, `prefix_penalty`, `suffix_penalty`, `value_string`, `key_bytes_of`, `key_of_token`, `lookup_extras`, `extra_item`, `romaji_rule`, `pos_rule_name`).
   - [dictfile/encode.odin](../../dictfile/encode.odin): Compact 1-byte-per-kana key encoding (`U+3041..U+3096` -> `1..86`, `ー` -> `87`, other bytes escaped as `255 + UTF-8`) and round-trip decoder.
   - [dictfile/mmap.odin](../../dictfile/mmap.odin): Read-only `posix.mmap` owner `File`, `open`, `view`, and idempotent `close`.
   - [dictfile/dictfile_test.odin](../../dictfile/dictfile_test.odin): 3 unit tests covering key encode/decode round-trip and rejection of truncated, bad-magic, wrong-version, misaligned, missing, and NUL-byte-path files both in memory and via `dictfile.open`.

4. **`cmd/konbu-dict/` (deterministic compiler, verifier, and source parity checker)**
   - [cmd/konbu-dict/pattern.odin](../../cmd/konbu-dict/pattern.odin): Deterministic Mozc rule matcher (`^`, `$`, `*` -> `[^,]+`, `(...)`, `|`, optional boundary comma/EOS anchor).
   - [cmd/konbu-dict/builder.odin](../../cmd/konbu-dict/builder.odin): Deterministic atomic compiler writing page-aligned `konbu.dict` with SHA-256 source digest, sorted values/keys/tokens/reverse-index, bit-packed segmenter matrix, boundary penalties, POS matcher classes & rules, symbols, single-kanji extras, and romaji rules; uses a `write_all` loop to guard against short writes.
   - [cmd/konbu-dict/verify.odin](../../cmd/konbu-dict/verify.odin): `verify_dictionary` checking every precondition of `DictProofs.lean` (`VerifiedTable` for key and value tables, `key_tokens`, `tokens`, `pack/unpack`, reverse-index bijection, `connections` in `0..32767`, POS rules, symbols, single-kanji, and romaji rules); `check_against_source` validates tab delimiters and numeric fields on source lines and checks every entry through `core/dict.find_key` and `core/dict.token_span`, absent keys, full `pos_count × pos_count` connection and direct `segmenter.def` parity, boundary penalties, symbols, single-kanji runes, and romaji rules.
   - [cmd/konbu-dict/main.odin](../../cmd/konbu-dict/main.odin): CLI subcommands `build`, `verify`, `check-source`.
   - [cmd/konbu-dict/dict_test.odin](../../cmd/konbu-dict/dict_test.odin): 3 offline unit tests over synthetic fixture [tests/data/src/](../../tests/data/src/) covering pattern matching, deterministic two-pass build + `verify` + `check-source` + lookup spot-checks, and negative precondition corruption rejection (connection cost out of range, token POS id out of bounds, corrupt key hash slot).

5. **Build & coverage integration**
   - [coverage/map.json](../../coverage/map.json): Added `dict` package and all 8 `dict.*` procedures with theorems, `no_fault` theorems, and witnesses.
   - [mise.toml](../../mise.toml): Added `data:fetch` and `dict:build` tasks; updated `test`, `verify:packages`, and `verify:safety` to cover `core/dict`, `dictfile`, `cmd/konbu-dict`, and `tests/test_fetch.py`; resolved merge with `main` (S07) using `scripts/build_ir_worker.py` and `depends = ["build:ir"]`, removing the duplicate `scripts/build_ir.py`.

## Commands Run and Results

| Command | Result | Details |
|---|---|---|
| `mise run data:fetch` | PASS (exit 0, 407.9ms) | `21 files verified (0 downloaded)`; all 21 pinned Mozc files present under `.raven/downloads/mozc` with matching byte size and SHA-256 |
| `mise run dict:build` | PASS (exit 0, 19.79s) | Built `.raven/konbu.dict` twice byte-for-byte identically (`cmp` exit 0), size `75,513,856` bytes (75.51 MB <= 80 MB); `pos=2672 keys=744004 values=981230 tokens=1281963 symbols=1883/6041 kanji=3726/23690 romaji=323`; `konbu-dict verify ok`; `check-source ok: 1281963 entries, 2672x2672 connections & segmenter, penalties, symbols, single_kanji, 323 romaji rules` |
| Python Mozc rule cross-check on `.raven/konbu.dict` | PASS (exit 0) | Independent Python `re.compile` check matching Mozc `gen_segmenter_code.py`, `gen_boundary_data.py`, and `pos_util.py` on `.raven/konbu.dict`: 0/7,139,584 segmenter mismatches, 0/2,672 penalty mismatches, 0/2,672 POS class mismatches |
| `mise run verify:packages` | PASS (exit 0, 3.04s) | Darwin imports checked in 35 production files; `core/dict`, `dictfile`, `cmd/konbu-dict`, and merged `model/*` import boundaries enforced |
| `mise run verify:safety` | PASS (exit 0, 1.42s) | `odin safety: 47 files, 0 findings`; 6 checker tests + 7 Odin safety example tests passed; `odin check` with `-vet-nil-deref -vet-uninitialized -vet-atomic-access` passed on all packages including `core/dict`, `dictfile`, `cmd/konbu-dict`, and `model/*` |
| `mise run test` | PASS (exit 0, 418.10s) | Offline verification (no download): `verify:packages`, `verify:safety`, `tests/build_paths.py` (43 tests), `tests/test_harness_timeout.py` (2 tests), `tests/test_fetch.py` (5 tests), Odin tests with fatal bad-memory checks on `core/text` (4), `core/dict` (4), `core/request` (2), `dictfile` (3), `cmd/konbu-dict` (3, using `tests/data/src`), `tools/odin_scan` (3), `model`, `model/bpe`, `model/zenz`, `cmd/konbu-model`, and `tests/coverage_negative.py` (21/21 tests) |
| `mise run coverage` | PASS (exit 0, 338.62s) | All thresholds passed: `core_entries_pct=100.00%`, `core_mapped_pct=100.00%`, `mapped_passed_pct=100.00%` (29/29), `procs_with_killed_mutant_pct=100.00%` (22/22), `mutants_killed_pct=98.44%` (63/64: `core/dict` 21/22, `core/text` 21/21, `core/request` 21/21), `equivalent_mutants_pct=0.00%`, `obligations_covered_pct=100.00%` (22/22: `core/dict` 8/8, `core/text` 7/7, `core/request` 7/7), `model_actions_reached_pct=100.00%` (7/7), `quint_branches_reached_pct=100.00%` (50/50); report written to `.raven/coverage/report.json` |

## Unverified / Trust Boundary

- Per design 15.3, Raven's translators (`raven-ir`), Odin compiler, Lean 4, Quint, Apalache, and the generated Lean meta-checker (`CheckAll.lean`) are trusted.
- Establishing the `query.size <= MAX_POOL_BYTES` precondition of `core/dict` (`key_hash`, `key_equal`, `find_key`, `find_value`) at product call sites will be verified in later slices (`S03-engine`, `S10-correct`) when callers invoke dictionary lookup.
- One mutant in `core/dict/dict.odin:108` (`find_value`: `idx = 0` -> `idx = 1` inside the `if cap == 0` branch) survived because `cap == 0` is unreachable under `VerifiedTable` (`slots.size = 2^k >= 1`) and `idx` is unused when `found == false`; `mutants_killed_pct` is `98.44%` (21/22 in `core/dict`, 2/3 killed in `find_value`), well above the 80% gate.
- `dictfile.open` cold/warm open latency (target <= 5 ms in design 17) has not been formally benchmarked yet and will be measured in `S03-engine` / `S13-eval`.

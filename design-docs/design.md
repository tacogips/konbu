# konbu detailed design

Date: 2026-12-27. This document implements [requirements.md](requirements.md). It refines
[basic-design.md](basic-design.md) and uses the evidence in [research.md](research.md). Where it
differs from the basic design, this document wins; section 1 lists the differences. The build order
is in [../impl-plans/slices.json](../impl-plans/slices.json).

This version resolves the findings of [reviews/design-review.md](reviews/design-review.md). Section 20 lists
each finding, what was checked and where the change is.

Conventions: "kana" as a length means one hiragana character of the reading. MB is 10^6 bytes.
*Measured* means a command was run on the development machine; the log or probe is named.

## 1. Claims checked, and what changed

The probes are in `.raven/experiments/design/` and `design2/`, which expire. The results needed are copied here.
The machine was loaded (load average 8 to 13) during all of them.

| Claim or open question | Check | Result and consequence |
|---|---|---|
| Core packages can import each other (`lattice` imports `dict`, `session` imports `lattice`) | `raven-ir check` and `ir/frontend.odin:555` | **Wrong.** Every import except `raven:spec` is rejected (`E_IMPORT`). Core packages are therefore self-contained and are composed by a shell package, `engine` (section 3). A procedure may have only one result, so multi-value results are structs |
| One package can serve Lean and Quint | `extract-quint` on a package with an unbounded loop | Quint extraction rejects the **whole package** if one loop has no bound of at most 1024. State machines (Quint) and algorithms over slices (Lean) are separate packages |
| Theorems about extracted loops are practical | `lp/proofs/Q.lean` | **Yes.** `path_ok_sound` (section 5.4) was proved on the Lean text extracted from real Odin: no `sorry`, axiom audit passed. The unchanged proof fails when `<=` becomes `<` in the Odin source. One prove run takes about 3 s |
| Quint on extracted state machines is practical | `spec/sess_spec.qnt` | Apalache checked four invariants to depth 8 over `u32` generations in 6 s |
| Branch positions can be read from Odin source | `procs/main.odin`, `core:odin/parser` | Works. The coverage command is built on it |
| Tokenizer pre-tokenization might differ from the reference | Every entry of `vocab.json` decoded to bytes | **Resolved.** None of the 6,000 tokens spans more than one character or crosses a character boundary. No merge can join two characters, so the pre-tokenizer cannot change the result. BPE runs inside one character |
| An Odin run-time class can subclass `IMKInputController` | `imk/main.odin` | The framework links, the class registers, `handleEvent:client:` is called with type `B@:@@`. `commitComposition:` is not in the superclass, so its type string is written by hand (`v@:@`). Behaviour inside a real client is **not verified** |
| gekko must run a window session inside a foreign loop | `scene_paint.capture`, `cap/main.odin` | **Not needed.** `capture` renders a scene to pixels without a window or loop: first call 31 ms, then 0.27 to 0.35 ms for nine rows at 480×480 pixels, 1.3 ms after 2 s idle. A small overlay package shows those pixels in a panel (section 11). This replaces additions 3 and 4 of the basic design |
| Metal never wins for the default model | Model card of zenz-v3.5-xsmall; `kernel-probe.log` | **Too strong.** The probe used a naive `f32` shader. The author's card reports 16-token batches at 1.64 ms on Metal against 1.90 ms on two CPU threads (M2 Pro, claimed). konbu writes the Metal path and compares whole requests (section 8.6) |
| λ = 0.3 | Reference scorer at six values, `logs/design-lambda.log` | Mozc rows, zenz-v3.5-xsmall Q8: 77.2, 79.2, 80.1, **81.1**, 80.5, 80.5 % for λ = 0.1, 0.3, 0.5, 0.7, 1.0, 1.5. Context cases: 13 of 18 at 0.5 and 0.7, otherwise 12. nagamochi: 87.6 % at 0.5. The start value is 0.7. The basic design's 82 % is slightly above anything measured, so it is a target and not a gate |
| Dictionary file 65 to 70 MB | Section sizes added up with the reverse index | **About 75 MB.** The reverse index was undercounted. The limit is 80 MB |
| Symbol, single-kanji and romaji data unread | Fetched from the pinned Mozc revision | `symbol/symbol.tsv`, `single_kanji/single_kanji.tsv` and `preedit/romanji-hiragana.tsv` exist. They fall under the repository's BSD-3-Clause `LICENSE`; only `src/data/dictionary*` has the additional IPAdic, ICOT and Okinawa terms |
| Safetensors hashes unknown | `x-linked-etag` of the pinned revisions | Recorded in section 8.1. The files were not downloaded in this step |
| `insertText:replacementRange:` with an unsupported range fails | `IMKInputSession.h` | It does **not** fail. The range is **ignored** and the text goes to the cursor, which would duplicate text. Section 10.4 has the guard |
| `raven verify` can stay in `mise run test` | `vendor/raven/cli/main.odin:106` | It hard-codes `specs/counter.qnt`. The template sample cannot be removed while that command is used, so `test` calls the underlying commands itself |

Added after the review:

| Claim or open question | Check | Result and consequence |
|---|---|---|
| A fault-freedom theorem can be told from a partial-correctness theorem by a machine | `design2/Check.lean`, `logs/design2-nofault.log` | **Yes.** `raven-ir` emits `P_no_fault` for each procedure that can fault. A 40-line Lean check accepts a real no-fault theorem for `relax` and rejects seven bad ones: assumed success, success hidden in a definition, contradictory hypotheses, constants as arguments, another theorem's witness, a missing witness, and another conclusion (section 15.1, step 4) |
| The checker can import proof modules | `raven-lean olean` with `RAVEN_LEAN_SRC` and `RAVEN_LEAN_OLEAN` | Works. It publishes the `.olean` files of the proof and its imports. `raven-lean prove` deletes them, which explains the earlier failure |
| Replay runners can be compiled with konbu's flags | `design2/replay.sh`, `logs/design2-replay.log` | `raven-quint simulate`, then `odin build` with the shared flags: 20 traces replayed on the plain and on an instrumented package, and a changed package was caught with field and step. `raven-quint test` cannot do this, since it passes no collection flags |
| A Quint `safe` that forgets faults can be detected | A forced overflow at the start of each of four transitions | The unchanged `safe` was violated in all four, 0.3 s each (step 5) |
| A real controller can be created without a server | `design2/ctl`, `logs/design2-controller.log` | With server and client `nil`, `initWithServer:delegate:client:` through `super`, the ivar, `dealloc` and the session table work. With any other object as client the framework raises `unexpected client proxy of class ...`. The self-test therefore uses `nil` and replaces the `Client` table |
| Exceptions from client calls can be stopped | `design2/exc`, `logs/design2-exception.log` | Odin has no `@catch`. A small Objective-C object file that sends the message inside `@try` catches a raised `NSRangeException`, with `-o:none` and `-o:speed` (section 8.7) |
| `single_kanji/README.md` may hold licence terms | Read at the pinned revision (SHA-256 `d17fdf36...a6d1e`) | It only describes the files. No further notice is needed. `variant_rule.txt` is not used |

Two decisions the basic design left open are settled. Accelerate is allowed, since R7 allows small libraries for
kernels; its record is in section 8.7. For the default model the owner decided on 2026-12-27 (R7): build the CPU path and
the Metal path and ship the one that whole-request measurements show is faster. The second model is Metal-first.

## 2. Principles

1. The dictionary answers every key inside the key event. The model only revises a result that is
   already on screen, and nothing waits for it.
2. The model never writes text. It scores surfaces that the lattice produced.
3. Text the user typed is never lost and never inserted twice. Every rule that touches this is in a
   core package with a theorem or an invariant.
4. Decisions live in `core/`, effects outside it. The shell copies data and calls frameworks.
5. One working path per feature. An optional path that loses its measurement is not shipped.

## 3. Packages

```
core/text      core/kana    core/dict     core/lattice   core/segs   core/rank   core/verify   core/choice (Lean)
core/compose   core/request core/fix                                                             (Quint)
      │  imported only by the packages below; no core package imports another
dictfile ─ engine ─ worker ─ imk (darwin) ─ app/konbu
              │        └ model ─ model/gpt2 ─ model/gpt2/metal    model/bpe
              └ correct
panel (gekko overlay)      app/konbu-ui (gekko window)      cmd/{konbu-dict, konbu-model, konbu-cli, konbu-eval}
```

| Package | Responsibility and public procedures | May import |
|---|---|---|
| `core/text` | Offsets and ranges over UTF-8 bytes: `unit_count`, `utf16_of_byte`, `byte_of_utf16`, `range_ok`, `shift_range`, `sentence_end` | `raven:spec` |
| `core/kana` | Romaji automaton and JIS Kana layout/voicing: `match`, `step`, `flush`, `erase`, `jis_kana_lookup`, `jis_number_key`, `apply_voicing` | `raven:spec` |
| `core/dict` | Pure access to dictionary sections: `key_hash`, `key_equal`, `find_key`, `token_span`, `pack_token`, `unpack_token`, `find_value`, `edge_cost`, plus v3 packed primitives (`pack/unpack_pos_pair`, `pack/unpack_compact_token`, `pack/unpack_u24_rev`, `bytes_cmp`, `read_leader_span`, `find_compact_block`, `find_token_block`, `popcount64`, `edge_cost_compact`) | `raven:spec` |
| `core/lattice` | Nodes, Viterbi, N-best, certificates: `add_node`, `relax`, `forward`, `feasible`, `path_ok`, `path_cost`, `heap_push`, `heap_pop`, `next_best` | `raven:spec` |
| `core/segs` | Segment boundaries, sticky surfaces, settling, long-text chunk boundary selection: `split_path`, `keep_surface`, `settle`, `commit_boundary`, `resize`, `is_protected_codepoint`, `is_sentence_end_codepoint`, `is_closing_quote_codepoint`, `is_clause_punct_codepoint`, `is_safe_chunk_cut`, `find_punctuation_cut`, `choose_segment_cut` | `raven:spec` |
| `core/rank` | Fixed-point mixing, constraints, effective dictionary weight and generation gating: `mix`, `admissible`, `choose`, `gain`, `effective_dict_weight`, `beam_candidate_cost`, `any_exact_argmax`, `should_run_generation`, `should_run_live_generation` | `raven:spec` |
| `core/choice` | Pure own-choice preference thresholds, candidate selection, weight boost/decay, clock packing, and eviction: `gap_limit`, `shift_limit`, `qualifies`, `pick`, `qualifies_no_model`, `pick_no_model`, `boost_weight`, `decay_weight`, `advance_clock`, `clock_stamp`, `pack_meta`, `unpack_weight`, `unpack_stamp`, `aged_weight`, `evict_pick`, `next_count` | `raven:spec` |
| `core/verify` | Pure reading verifier for generated surfaces (kana, dictionary readings with rendaku/sokuonbin, protected ASCII spans, numbers, dates, counters, decimals, and positional-only `ぶんの` fractions): `verify_reading`, `verify_protected_spans`, `match_dict_entry`, `match_japanese_integer`, `parse_arabic_int`, `parse_kanji_numeral`, and character/numeral tables | `raven:spec` |
| `core/compose` | Composition state machine (section 7.1) | `raven:spec` |
| `core/request` | Request and model-loading protocol state machine (section 9.1) | `raven:spec` |
| `core/fix` | Correction flow state machine (section 10.3) | `raven:spec` |
| `dictfile` | `open`, `close`, `view`: owns the mapping, checks the header | `core/dict`, `core:os`, `core:sys/posix` |
| `engine` | `init`, `destroy`, `convert`, `candidates`, `build_request`, `apply_scores`, `key`: owns the buffers, composes the core packages, produces display text | `core/*`, `dictfile`, `model` |
| `correct` | `analyse`, `build_requests`, `findings`: reading recovery and findings | `core/*`, `dictfile`, `engine`, `model` |
| `model` | Adapter interface, shared context sanitization (`context.odin`), request and score types, `quantize`, the fake adapter, the conformance suite | nothing |
| `model/gpt2` | Parameterised GPT-2 engine (`genmai-90M`, `genmai-310M`), CPU path (Accelerate and plain reference) | `model`, `model/bpe`; Accelerate in a `_darwin` file |
| `model/bpe` | Encoding of one text with a compiled merge table (8.4) | nothing |
| `model/gpt2/metal` | Metal shaders and command encoding for `model/gpt2` | `model/gpt2`, `model`, Metal |
| `model/fetch` | Atomic model download, SHA-256 verification, conversion dispatch, and inspection | `model`, `model/bpe`, CPU adapter packages |
| `worker` | One thread, the slot, cancellation, hand-off to the main queue | `core/request`, `model` |
| `panel` | Rows to pixels and placement | gekko (`overlay`, `popup`, `scene_paint`, `ui`) |
| `imk` | Controller class, client calls, menu, secure input | `engine`, `correct`, `worker`, `panel`, gekko `native_menu`, system frameworks |
| `settings` | Read and write the settings file | `core:encoding/json`, `core:os` |
| `setup` | State, decisions and steps of the setup, shared by `konbu setup` and the **セットアップ** page: `read_state`, `setup_incomplete`, `start_app`, `add_source`, the replaceable `Setup_Ops` and their macOS calls | system frameworks |
| `app/konbu` | `main`, wiring, adapter table | all of the above |
| `app/konbu-ui` | Settings, check and setup window, a separate process | `engine`, `correct`, `worker`, `settings`, `setup`, gekko |
| `cmd/konbu-dict` | Dictionary compiler and verifier | `core/dict`, `dictfile` |
| `cmd/konbu-model` | Fetch, verify and convert weights | `model/*` |
| `cmd/konbu-cli` | Headless typing and conversion for tests and debugging | `engine`, `correct`, `worker`, adapters |
| `cmd/konbu-eval` | R10 measurements | the same as `konbu-cli` |

`mise run verify:packages` enforces: `core/*` imports nothing but `raven:spec`; `engine`, `correct`,
`worker` and `imk` never reach concrete engine packages (`model/gpt2`, `model/gpt2/metal`); adapters never reach each other;
`cmd/*` never reaches `imk` or gekko, so measurements that need the controller are a mode of `app/konbu` (section 16); no product package reaches `vendor/raven`, except the `spec`
markers, which compile to nothing.

All builds use one flag list, kept in `scripts/odin_flags.py` and used by every task:
`-collection:konbu=. -collection:gekko=vendor/gekko
-collection:raven=vendor/raven/tests/parity_native
-custom-attribute:raven_checked,raven_wrap -vet`. Checks and tests use `-o:none`; shipped binaries and
benchmarks use `-o:speed` with bounds checks on.

### 3.1 The rule for core code

- Fixed-width integers, enums, value structs, fixed arrays and slices as parameters. One result.
- Every procedure is `@(raven_checked)`. Overflow, a bad index or a bad slice is a fault in the
  extracted model. A theorem or invariant shows that no fault occurs under stated preconditions.
  Compiled Odin wraps on overflow, so the shell must establish those preconditions. Each one is a
  named constant or a check at a boundary (input length, file header).
- Loops in Quint packages have static bounds.

## 4. Data and formats

### 4.1 Sources

`mise run data:fetch` downloads missing files and always checks size and SHA-256 against
`data/sources.json` (URL, revision, SHA-256, licence, use). The Mozc files come from revision
`83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb` into `.raven/downloads/mozc`. Nothing downloaded is committed.
The requests use a generic client name and carry no project detail.

### 4.2 `konbu.dict`

`konbu-dict build SRC OUT` writes one deterministic little-endian file (format version 3, magic `KNBDICT1`, 15 sections starting on 16 KB pages). Files with older format versions (v1/v2) are rejected at `dictfile.open` with `Error.Old_Version` and a message directing the caller to rebuild; `mise run bundle` checks the header version and rebuilds automatically if needed.

| Section | Element | Size |
|---|---|---:|
| Header | magic `KNBDICT1`, version `3`, input SHA-256, 15-section table (offset, length, count) | 16 KB |
| Key blocks & directory | 32-key front-coded sorted blocks (`U+3041..U+3096` → 1..86, `ー` → 87, other characters escaped as 255 + UTF-8), 8 B `Block_Entry{byte_off, aux_base}` directory with token-count deltas; binary search + block scan | 3.60 MB |
| Token POS pairs & compact tokens | deduplicated `u32` `(lid:12, rid:12, cost_hi:8)` table (2 active bits of `cost >> 14` in `cost_hi`) + 6-byte tokens (`value_idx:20, pair_id:14, cost_lo:14`); per key sorted by cost, then value | 7.74 MB |
| Value blocks & directory | 32-value front-coded sorted compact-encoded UTF-8 blocks (deduplicated), 8 B directory with reverse-index deltas | 3.76 MB |
| Value → tokens (`Val_Tok_U24`) | packed 3-byte `u24` token indices per value, for reading recovery | 3.85 MB |
| Connections | lossless row-mode + 64-bit bitmask + per-chunk `popcount64` rank table + 875,729 sparse `i16` non-default entries (queried via `core/dict.edge_cost_compact`; `engine` materializes a dense local table over active lattice POS IDs that grows dynamically from initial stride 128) | 2.72 MB |
| Segmenter, penalties, POS classes & rules | 40 deduplicated segmenter bitset rows + `row_map`, prefix/suffix penalties, POS classes & rules | 0.05 MB |
| Extras & romaji rules | symbol and single-kanji lists by whole key (candidate list only) and compiled romaji rules | 0.28 MB |

Sum **22.15 MB** (`22,151,168` bytes, `21.12 MiB`, down from `75.51 MB` / `72.02 MiB` in v1; limit 80 MB). The key of a token is found via `core/dict.find_token_block` over `Key_Block_Dir` followed by a scan within that 32-key block. Every encoded and decoded key/value length is bounded by `MAX_COMPACT_STR_BYTES = 512` bytes, checked both when built and when read.

`konbu-dict verify FILE` checks every index, every cost and boundary-penalty bound, every romaji rule bound (input ≤ 4 bytes, carry ≤ 4 bytes, UTF-8 output ≤ 12 bytes so the worst-case combined `kana.step` emission fits in `MAX_KANA_EMIT_BYTES = 32` bytes), every decoded word length (`≤ 512` bytes), and every section invariant once after a build, and `check-source` verifies all 1,281,963 entries and all 2,672 × 2,672 connection and segmenter pairs against the Mozc sources. `dictfile.open` validates the header, rejects old/foreign/truncated files, and checks every section offset and length (overflow-safe), every `Key_Block_Dir` / `Val_Block_Dir` entry, leader span, and strict lexicographic block-leader order, every connection `row_bases` / `chunk_ranks` / trailing mask bit, and every segmenter `row_map` entry before returning a `View`, establishing the `core/dict` preconditions at open time. The product reads the dictionary from its signed bundle.

### 4.3 Other formats

- **Romaji rules**: compiled into the same file from `romanji-hiragana.tsv` (input, output, carry).
- **Weights** (`konbu.weights`): 48-byte common header (magic `KNBWGHT1`, adapter version/flags, NUL-padded adapter name), followed by model config, tensor table, compiled `model/bpe` table, and 16 KB page-aligned weight sections. Each backend maps `konbu.weights` read-only without copying (`newBufferWithBytesNoCopy` on Metal).

  | Section | `genmai-90M` (`gpt2`) | `genmai-310M` (`gpt2`) | Used by |
  |---|---:|---:|---|
  | Token embeddings (`wte`) | ~27 MB (`Q8_G64`) | ~67 MB (`f16`) | Metal and CPU |
  | Positional embeddings, layer norms, biases (`f16`) | ~1 MB | ~1 MB | Metal and CPU |
  | Linear projection matrices (`c_attn`, `c_proj`, `mlp`) | ~48 MB (`Q6_G64`: 6-bit packed + `f16` group-64 scales/biases) | ~268 MB (`Q8_G64`: `u8` + `f16` group-64 scales/biases) | Metal (`Q6_G64`/`Q8_G64` kernels) and CPU (tiled dequant + Accelerate/plain) |
  | Tokenizer (compiled `model/bpe` merge table) | under 1 MB | under 1 MB | Metal and CPU |
  | **Total `konbu.weights`** | **76.05 MB** (`76,054,528` B / `72.53 MiB`) | **336.23 MB** (`336,232,448` B / `320.66 MiB`) | Metal and CPU |

  `konbu-model fetch` writes the file atomically and validates both headers and the compiled tokenizer (`bpe.open_from_bytes` verifies every `byte_to_token` and merge token index against `vocab_size`) before moving it into place. For `genmai-90M`, published FP32 transformer linear matrices are locally quantized to 6-bit `Q6_G64` and token embeddings (`wte.weight`) to 8-bit `Q8_G64` during conversion (matching Section 8.8 and `models/models.json`); for `genmai-310M`, published `Q8_G64` weights are preserved losslessly with FP16 embeddings. Non-finite values or values exceeding the `f16` range fail conversion.
- **Settings**: `~/Library/Application Support/konbu/settings.json` with `live` (default true), `model`
  (`genmai-90M` default, `genmai-310M` for more accuracy with more memory, or `none`), `auto_download_model` (default true), `context` (default true), `context_range` (whole number `1..=200` characters per side or `"line"`, default `80`), `punctuation` (9 styles), `space_after_english` (default true), `latin_keys` (`"event"` default or `"us"` for US keycode/Shift ASCII logging in Kana mode with Karabiner chords), and `keys` (map from action name to chord strings; only differing actions are saved, invalid entries fall back to defaults with a note without overwriting the file).
  A settings file naming a retired model (`zenz-v3.5-xsmall` or `nagamochi-v1-stage2`) loads as `genmai-90M` with a note in the settings window, is not overwritten until the user saves, and preserves its other and unknown fields.
  An invalid `context_range` value (e.g. `0`, `201`, float, boolean, or unknown string) loads as default `80` with a note in the settings window and input menu, is not overwritten until the user saves, and preserves all other fields; `context: false` still sends no surrounding text regardless of `context_range`.
  Saving merges only the changed fields onto the latest readable file on disk, preserves unknown top-level JSON values losslessly (exact raw lexemes, including integers outside signed 64-bit range), and refuses to overwrite an existing file that cannot be read. A broken readable file gives the defaults and a note in the menu; it is not overwritten
  until the user saves.
- **Paths** come from one procedure. `KONBU_HOME` replaces the Application Support directory in tests.

## 5. Conversion engine

### 5.1 Input

konbu supports two Japanese input styles alongside direct Latin (`Roman`):

- **Romaji input** (`dev.tacogips.inputmethod.konbu.Japanese`, menu **日本語 – ローマ字**): `core/kana` consumes one ASCII byte at a time with up to 4 pending bytes. The longest matching rule wins; a doubled consonant emits `っ`; `n` before a consonant other than `y` emits `ん`; `flush` turns a final `n` into `ん` and leaves other pending bytes as typed. Digits, Latin capitals and symbols enter the reading as themselves and become protected.
- **Direct JIS kana input** (`dev.tacogips.inputmethod.konbu.Kana`, menu **日本語 – かな**): `imk` translates macOS virtual key codes (`0x00..=0x5F`) and Shift through the pure table `core/kana.jis_kana_lookup` (JIS X 6002:1980 and Mozc `src/data/preedit/mac-kana.tsv`, independent of the active Latin layout). On keyboards without JIS-only keys (`0x5D` `¥`, `0x5E` `_`, `0x5F`), every ordinary Japanese kana remains typeable via `0x32` (`kVK_ANSI_Grave` → `ろ`) and `Shift+0x1B` (`kVK_ANSI_Minus` → `ー`).
  - **Voicing (`゛` / `゜`)**: `core/kana.apply_voicing` maps exactly the 21 hiragana bases that have a precomposed dakuten form (`う` → `ゔ`, `か..こ`, `さ..そ`, `た..と`, `は..ほ`) and the 5 bases that have a precomposed handakuten form (`は..ほ`), leaving every other codepoint unchanged. `engine` applies this to the last editable kana through `core/compose.replace_last` (resetting the incremental lattice, preserving settled prefixes and constraints, advancing `gen`, cancelling stale model work, and storing only the final precomposed reading such as `が` in commit data, undo and range checks). An inapplicable voicing mark (at the start of a composition, outside `Edit`, after a settled/fixed kana, or after a base without a precomposed voiced form) falls through as standalone `゛` or `゜`, matching macOS Japanese Kana input.
  - **Candidate selection, range check, punctuation and modifiers**: while the candidate list is open (`Choose`), unshifted number-row keys `1`..`9` (`core/kana.jis_number_key`) keep choosing candidates 1..9 instead of typing `ぬ`..`よ` (while `Shift` + key or other kana keys commit and start a new kana composition); while the range-correction findings panel is `Showing`, unshifted `a` and `z` keep their apply-all/revert bindings. Direct-kana `、` and `。` honor the configured punctuation style identically to romaji output. On keyboards whose event character for `Shift+0x27` (right of `;`) is `"` (such as US/ANSI), `imk/key_darwin.odin` keeps `"` as typed while leaving JIS keyboards (whose event character there is `*`) on `ヶ` (`ヶ` remains reachable via conversion of `け` and `か`). `Command` and `Control` commit and pass through, `Option` bypasses the JIS kana table to use event characters (dead keys pass through), and `Caps Lock` does not disrupt JIS kana lookup. Switching between Romaji, Kana and Roman mid-composition commits any active composition (flushing pending romaji first) before changing mode.
- **Assurance split for input**:
  - *Proved in Lean 4 (`proofs/KanaProofs.lean`)*: `match`, `step`, `flush`, `erase` progress and fault freedom under `ValidState`/`ValidRules`; `jis_kana_lookup` totality, bounds safety, and reachability of all ordinary Japanese kana (both on JIS keyboards and on ANSI keyboards without `0x5D`/`0x5E`/`0x5F`); `jis_number_key` totality and specification; `apply_voicing` exact domain, fault freedom, UTF-8/UTF-16 length preservation, and reachability of all 26 voiced/half-voiced hiragana.
  - *Model checked in Quint (`specs/compose_spec.qnt`) and replayed natively (`replay/compose`)*: `core/compose.replace_last` preserves every composition invariant (`no_text_lost`, `settled_prefix`, `classic_quiet`, `choice_frozen`, `request_current`, `secure_silent`, `bounded`, `no_fault`) with reachability witness `replace_last_witness`.
  - *Exhaustively checked in tests (`mise run test` and `eval:typing`)*: `engine.verify_romaji_table` checks every precondition `KanaProofs.lean` assumes about the shipped 323-rule Mozc romaji table (well-formedness, no conflicting duplicate keys, valid UTF-8 and output length bounds, every rule reachable through `kana.step`/`kana.flush`, and complete typeability of all gojuon, voiced, half-voiced, small, contracted and mark forms), with negative tests that break rules on purpose; `core/kana` tests compare all 128 key codes with/without Shift against the cited Mozc `mac-kana.tsv` reference and test `apply_voicing` exhaustively across the BMP.
  - *Tested only (not proved)*: AppKit `NSEvent` translation (`imk/key_darwin.odin`), menu items and mode switching (`imk/controller_darwin.odin`), `app/bundle/Info.plist` (`bundle:check`), and live macOS keyboard hardware/TIS delivery (documented in `docs/manual-check.md`).
  - *Assumed*: macOS HIToolbox virtual key codes match `Events.h` on the user's keyboard hardware, and `konbu.dict` was compiled from a valid Mozc `romanji-hiragana.tsv` (checked by `konbu-dict verify` and `eval:typing`).

### 5.2 Lattice

- Reading limit: 64 characters (`MAX_READING`). `compose` keeps it at 48 or less (section 7.3).
- At each position: every dictionary key that is a prefix of the rest, at most 33 probes; at most 64
  tokens per key, which are the cheapest because of the sort order. One fallback node per
  character. One node for a run of digits, Latin letters or katakana.
- Capacity: 4,096 nodes in a fixed array. 64 places are reserved for fallback nodes, so a full lattice
  still has a path. The largest lattice measured had 1,046 nodes at 23 kana.
- Costs as in Mozc: word cost + connection cost, `boundary.def` penalties at both ends, POS id of the
  last committed word at the start.
- Typing at the end keeps all nodes that end before the last changed position and adds columns.
  A differential test compares this with a full rebuild for every prefix of every evaluation row.

### 5.3 Whole-sentence candidates

`next_best` is the backward A* of the probe with the forward cost as exact heuristic. It stops at 16
distinct surfaces or 2,000 pops. `feasible` and `path_ok` run on the result, in tests and
evaluation always, and in the product for `path_ok`, which is linear in the path. If `path_ok` is
false, the reading itself is the only candidate, so a defect shows kana and not wrong text.

**Second search.** When the best-scored candidate reports that the model preferred another token,
`next_best` continues with a filter "surface starts with this prefix", up to 5,000 pops, and the up to
8 new surfaces are scored in one more request. There is one extra round, and it is one step of the *same* revision:

1. The result of round 1 arrives on the main thread. If a second round is wanted and at least 25 ms of the deadline remain, the engine
   keeps the scores, publishes round 2 with the **same absolute deadline**, and does not touch the display (`held` in 7.1).
2. When round 2 ends, the display changes once: with the best of both rounds if it was `Done`, otherwise with the result of round 1.
3. If no second round is wanted, or time or new surfaces are missing, round 1 is applied at once.

So round 2 can never cost the result of round 1, and the text on screen is revised at most once per key. A new key makes both rounds stale.
The filter replaces the basic design's constrained search: it needs no new algorithm, and it is the guarantee. It can miss a path
that an exhaustive search would find; the evaluation reports how often the round changes a result and how often it was dropped for time.

### 5.4 Theorems

All theorems are about the Lean text that `raven-ir extract-lean` produces from the production source.
Specifications such as `Tiles` are written independently of the code. Optimality is proved through a
**certificate**: instead of proving that the Viterbi loop is optimal, we prove that a result accepted by
the small checker `feasible` is optimal, and run the checker.

Most of these theorems say "if the procedure returns `y`, then `P y`". That is empty if the procedure faults, so each procedure that can
fault also has a separate **no-fault theorem**, listed in the second table.

| Theorem | Statement |
|---|---|
| `Lattice.path_ok_sound` | `path_ok nodes path n = ok true` implies that the nodes cover `0..n` without gap or overlap, in order (**proved in the probe**) |
| `Lattice.path_ok_complete` | A tiling path is accepted |
| `Lattice.relax_least` | After `relax`, the cost is the minimum of the old cost and the new edge |
| `Lattice.feasible_optimal` | If `feasible` accepts the costs, no tiling path is cheaper than the final cost; with equality along the chosen path, that path is optimal |
| `Lattice.path_cost_exact` | `path_cost` is the sum of word, edge and penalty costs, without overflow for 64 nodes and the bounds of 4.2 |
| `Lattice.heap_pop_min`, `heap_push_perm` | `pop` returns a minimum; both keep the multiset and the heap order |
| `Lattice.next_best_sound` | Every result satisfies the filter, differs from the earlier ones and is not cheaper than the one before |
| `Dict.find_key_sound`, `find_key_complete` | A returned index has the wanted key; a present key is found if its probe chain has no gap |
| `Dict.unpack_pack`, `token_span_bounds` | Tokens decode to what was encoded; spans lie inside the array |
| `Dict.unpack_pack_pos_pair`, `pack_unpack_pos_pair`, `unpack_pack_compact_token`, `unpack_compact_token_oob`, `unpack_pack_u24_rev`, `pack_unpack_u24_rev` | Packed v3 POS pairs, 6-byte tokens (`value_idx:20, pair_id:14, cost_lo:14`), and 3-byte reverse-index entries round-trip without bit loss |
| `Dict.bytes_cmp_spec`, `read_leader_span_spec`, `read_leader_span_bounds`, `find_compact_block_sound`, `find_compact_block_complete`, `find_compact_block_bad_leader`, `find_token_block_spec` | Lexicographic block-leader comparisons and binary searches over validated v3 key/value/token directories return valid in-bounds blocks bracketing the query |
| `Dict.popcount64_spec`, `edge_cost_compact_spec` | SWAR `popcount64` equals exact bit count; `edge_cost_compact` returns the exact `i16` cost from the row-mode + 64-bit bitmask + chunk-rank format for every `(rid, lid)` |
| `Kana.step_progress`, `flush_empty` | Each step emits a kana or keeps at most 4 pending bytes, with no byte lost; after `flush` nothing is pending |
| `Kana.jis_kana_lookup_spec`, `jis_kana_ordinary_japanese_typeable`, `jis_kana_ansi_typeable`, `jis_kana_voiced_typeable`, `jis_number_key_spec` | JIS key lookup matches the independent JIS X 6002 / macOS Kana table for every `(u16, bool)`, never reads outside the table, and reaches every ordinary Japanese kana (both with and without JIS-only keys) and every voiced/half-voiced hiragana; `jis_number_key` maps number-row 1..9 |
| `Kana.apply_voicing_spec`, `apply_voicing_exact_domain`, `apply_voicing_len_preserved` | `apply_voicing` maps exactly the 21 dakuten and 5 handakuten hiragana bases to their precomposed forms, leaves every other codepoint unchanged, and preserves UTF-8 and UTF-16 encoded length for all `u32` inputs |
| `Segs.split_partition` | Segments partition the path |
| `Segs.can_settle_reading_spec`, `Segs.settle_monotone`, `commit_boundary_settled` | Live settling never activates at or below `CAP_KEEP_TAIL` (24 kana); above 24 kana, the settled boundary never moves back on append and is always a segment boundary |
| `Segs.keep_surface_reading` | A kept surface belongs to a segment with the same reading span |
| `Segs.find_punctuation_cut_spec`, `choose_segment_cut_progress_safe` | Long-text chunk cuts strictly advance within `min(len, pos + max_len)` and never split a protected ASCII span when another safe cut exists |
| `Rank.choose_mem`, `choose_max` | The choice is an admissible input, and no admissible input has a higher mixed score |
| `Rank.admissible_protected` | A candidate that changes a protected or fixed span is never admissible |
| `Rank.mix_exact` | The `i64` mixing does not overflow for scores in ±2^31 and costs up to 2^31 |
| `Rank.effective_dict_weight_spec`, `beam_candidate_cost_spec`, `any_exact_argmax_spec`, `should_run_generation_spec` | Effective dictionary weight selects `context_dict_weight` when `use_context_weight && has_context`; beam candidate cost adds the clamped penalty with saturation; 5-beam generation runs only in `full` mode when unconstrained, within deadline, and not already covered by an exact argmax with high probability mass |
| `Verify.verify_reading_spec`, `verify_reading_sound`, `match_japanese_integer_positional_only`, `verify_protected_spans_spec` | Any surface accepted by `verify_reading` has valid codepoints, keeps every maximal protected ASCII span in order, and decomposes into valid parts whose readings cover the input; `ぶんの` fractions accept positional integers only |
| `Text.utf16_roundtrip`, `range_ok_bounds`, `shift_range_disjoint` | Offsets round-trip on character boundaries; accepted ranges lie inside the text; shifting keeps later findings on their text |

`raven-ir` emits a proposition `P_no_fault` for every procedure `P` that can fault. The theorem `P_ok` states: under these preconditions,
`P_no_fault` holds. The preconditions are the only assumptions the shell must establish. Each has a witness theorem that shows it can be met.

| No-fault theorems | Precondition | Established by |
|---|---|---|
| `Lattice.add_node_ok`, `relax_ok`, `forward_ok` | `Bounded_Lattice`: at most 4,096 nodes, offsets at most 64, ids below 2672, word costs 0..32,767, connection array of 2672² entries, path costs at most 64 × 3 × 32,767 | `konbu-dict verify`, the limit in 5.1, the capacity check in `add_node` |
| `Lattice.feasible_ok`, `path_cost_ok`, `next_best_ok` | `Bounded_Lattice`; for `path_cost` also `path_ok = true` | the same; `path_ok` runs first |
| `Lattice.path_ok_ok` | slice lengths fit in `u32`, nothing else. It must hold for any input, because it guards the rest | the type of the buffers |
| `Lattice.heap_push_ok`, `heap_pop_ok` | `size` ≤ capacity; not full, not empty | the caller's test of the returned size |
| `Dict.find_key_ok`, `find_value_ok`, `key_hash_ok`, `key_equal_ok`, `token_span_ok`, `edge_cost_ok`, plus v3 `*_ok` (`pack/unpack_*`, `bytes_cmp_ok`, `read_leader_span_ok`, `find_compact_block_ok`, `find_token_block_ok`, `popcount64_ok`, `edge_cost_compact_ok`) | `Verified_File` / `VerifiedBlockDir` / `VerifiedTokenDir` / `VerifiedCompactConns`: section lengths of 4.2, ascending directory offsets and strictly ascending valid leader spans (`hmono`), validated row bases, chunk ranks, and ids below 2672 | `konbu-dict verify`; `dictfile.open` validates header, directories, leader order, connection ranks, and bounds |
| `Kana.match_ok`, `step_ok`, `flush_ok`, `erase_ok`, `jis_kana_lookup_ok`, `jis_number_key_ok`, `apply_voicing_ok` | at most 4 pending bytes and a valid rule table for romaji (`match`/`step`/`flush`/`erase`); unconditional (none) for `jis_kana_lookup`, `jis_number_key`, `apply_voicing` | `step_progress`; `konbu-dict verify` and `engine.verify_romaji_table`; unconditional for JIS/voicing |
| `Segs.split_path_ok`, `keep_surface_ok`, `settle_ok`, `commit_boundary_ok`, `resize_ok`, `is_safe_chunk_cut_ok`, `find_punctuation_cut_ok`, `choose_segment_cut_ok` | `path_ok = true`, at most 64 segments; long-text chunking up to `MAX_LONG_RUNES` (2^20) runes | `path_ok`, 5.1 |
| `Rank.mix_ok`, `admissible_ok`, `choose_ok`, `gain_ok`, `effective_dict_weight_ok`, `beam_candidate_cost_ok`, `any_exact_argmax_ok`, `should_run_generation_ok` | at most 16 candidates (`MAX_CANDIDATES`), costs at most 2^31 − 1 | `MAX_CANDIDATES`, `path_cost_exact` |
| `Verify.*_ok` | reading ≤ 64 runes, surface ≤ 128 runes, `dict_readings.size ≤ 65,536`, `dict_entries.size ≤ 4,096` | chunk limit in `core/segs` and slice caps in the caller |
| `Text.*_ok` | text of at most 2^20 bytes, offsets inside it | the limits of 5.1 and 10.1 |

The names are the plan; the coverage command decides which are needed, because it asks for one per emitted `P_no_fault`.
The Quint packages need none of them: their `safe` contains `no_fault`, and step 5 of 15.1 tests that it does.

N-best optimality beyond the first path is **not** proved. It is tested against enumeration of all paths on
generated lattices of up to 12 nodes.

### 5.5 What comes from Mozc

The table in basic design 2.1 stands, with these changes: symbols and single kanji are **ported** as
extras in the candidate list, since the data and licence are now read. Number forms are limited to
half-width, full-width and kanji digits. The compound and number heuristics of the candidate filter
stay out until the evaluation shows a need.

## 6. Ranking with the model

- `model.quantize` turns a log-probability into `round(lp * 500)` as `i32`. NaN, infinity or a positive value
  makes the whole response `Failed`.
- `mix = 10 * lp500 - eff_dict_weight * cost` in `i64`, where `core/rank.effective_dict_weight` selects
  `context_dict_weight = 0` when non-empty sanitized surrounding context is present (`use_context_weight = true`,
  checked with `model.sanitize_left` / `model.sanitize_right`) and `dict_weight = 7` otherwise (λ = 0.7 in Mozc's cost scale, 1/500 nat).
- `admissible` rejects a candidate whose protected spans or fixed segments differ from the base.
- Name margin: a candidate that replaces a proper-noun node of the dictionary's best path must win by
  1,500 cost units (3 nats) × 10. λ, context dictionary weight, and the margin are tuned only on the `tune` half of the evaluation set.
- Ties keep the dictionary order.
- **Reading-verified 5-beam generation & long-text conversion (`G2-verified-conversion`)**:
  - `engine/model_rank.odin` delegates round-2 gating (`core/rank.any_exact_argmax`), 5-beam generation gating
    (`core/rank.should_run_generation`: full mode only, unconstrained, within deadline, and no exact greedy argmax carrying
    `>= 80%` KKC probability mass), beam candidate cost (`core/rank.beam_candidate_cost` with `beam_dict_penalty = 1,500`),
    and candidate verification (`engine/reading_verify.odin` -> `core/verify.verify_reading` and `core/verify.verify_protected_spans`)
    directly to the Lean-proved core packages with no second copy in `engine/`.
  - `engine/long_convert.odin` (`convert_and_rank`) partitions readings longer than `lattice.MAX_READING` (64 runes) into
    `<= 64`-rune chunks exclusively via Lean-proved `core/segs.{find_punctuation_cut,choose_segment_cut,is_protected_codepoint}`,
    propagates converted left context and trailing POS (`bos_rid`) across chunks, maintains a `Settled_Chunk_Cache` keyed by
    chunk span and `next_protected` so incremental live typing matches at-once conversion, and enforces **one shared wall-clock
    deadline** across all chunks and rounds.

## 7. Live conversion

### 7.1 State machine `core/compose`

```odin
Mode          :: enum u8 { Empty, Edit, Convert, Choose }
Commit_Result :: enum u8 { Confirmed, Failed, Unknown }
// Edit: typing. Convert: classic conversion shown in the text. Choose: the candidate list is open.
Compose :: struct {
    mode: Mode, live, secure: bool,
    reading, settled: u16,       // kana; settled is a prefix of reading
    gen: u32,                    // changes with every edit
    refined: u32,                // the generation whose model result is final, or 0
    held: bool,                  // round 1 of this generation is kept, round 2 is running
    has_result: bool,            // a usable model result exists for this generation
    escaped: bool,               // live mode: first Escape showed raw kana; second clears
    undo: u16,                   // kana of the last confirmed Enter commit that can still be restored, or 0
    undoing: bool,               // two-step undo_begin / undo_done in progress
    pending_insert: u16,         // kana staged for insertion, awaiting client confirmation (0..=64)
    pending_undo: bool,          // true iff pending_insert came from Enter and may enable undo on confirm
    gen_cands: u8,               // reading-verified generated candidates joined to the active generation (0..=5)
}
Effect  :: struct { insert, keep: u16, convert, request, second, apply, accepted, cancel, close_list, pass, show_raw: bool }
```

Transitions, each `proc(s: ^Compose, ...) -> Effect`: `type_kana(n)`, `erase`, `enter`, `space`, `choose`,
`escape`, `finish` (deactivation, mode change, `commitComposition:`), `settle(boundary)` (monotonic settled prefix from `core/segs`), `trim(boundary)` (the cap of 7.3), `commit_done(status)`, `scores(gen, ok, again)`, `add_generated(gen, count)` (joins `0..=5` reading-verified generated candidates into the active generation's candidate list without mutating an open `Choose` list or applying directly to display), `pending_edit` (appending or erasing a pending romaji byte without emitting kana), `replace_last` (in-place replacement of the last unsettled editable kana, used by JIS voicing `゛`/`゜`),
`undo_begin`, `undo_done(ok)`, `set_secure(on)`, `set_live(on)`, `cancel_undo` (invalidates saved undo on the first new input including pending romaji bytes), `abort_mark` (discards an active composition whose initial client mark was definitively refused, without dropping a staged `pending_insert`). `insert` says how many kana from the front are
staged for insertion, `accepted` says whether `scores`, `add_generated`, `replace_last`, `undo_begin`, or `undo_done` accepted the transition, and `show_raw` tells the shell to rebuild the raw-kana display when entering classic `Edit`. The shell takes these decisions directly from `Effect` and never repeats them.

`pending_edit` advances `gen`, cancels in-flight scoring, and clears any held/cached model result while composing so results from before a pending key or pending Backspace are stale. Resets keep `gen` monotonic so a retained score from before a reset never matches a new composition.

Switching `live` off (`set_live(false)`) during `Edit` sets `show_raw = true` so classic `Edit` immediately shows raw kana (keeping any pending romaji, settled prefix segments, and fixed choices intact); during `Choose` it keeps the candidate list open and frozen so the user's open choice is not disturbed, and choosing or closing the list transitions to `Convert` (or `Edit` when `live` is turned back on).

Every commit-producing transition (`enter`, `finish`, `trim`, and commit-first `type_kana`) stages `pending_insert` without offering undo until `commit_done(Confirmed)`. A pre-mutation failure (`commit_done(Failed)`) keeps `pending_insert` and its session-owned text intact for retry on the same non-secure client and blocks a second commit from dropping active text; an indeterminate result or client switch (`commit_done(Unknown)`) clears `pending_insert` without retrying blindly and without offering undo. Entering secure input clears any already-pending commit without writing it to the secure field. All commit output, pending, and undo buffers are reserved before mutating composition state so allocation failure leaves the composition intact and never truncates UTF-8.

`scores` is the only entry for model results. For another generation, or one that is already final, it does nothing (`accepted = false`). With `ok` and `again` in round 1 it sets
`held` and asks for round 2 (`second`, `accepted`). In every other case the generation becomes final (`accepted`), and `apply` is set if there is a result (`ok`, or
`held` from round 1), except in `Edit` with `live` off, where the result is kept but the kana stay on screen. `space` with `held` set makes round 1 final first.

Quint invariants, in `specs/compose_spec.qnt` over the **extracted** transitions. The harness keeps its own
counters `typed`, `erased`, `inserted`, `unknown_inserted` and `restored`.

| Invariant | Meaning |
|---|---|
| `no_text_lost` | `typed + restored = inserted + unknown_inserted + erased + reading + pending_insert` after every step |
| `pending_commit_safe` | `pending_insert <= 64`; `pending_undo` holds only for an unconfirmed `Enter` commit; while `pending_insert > 0`, `undo = 0` and `undoing = false` |
| `stale_ignored` | `scores` with another generation changes nothing |
| `revised_once` | `scores` sets `apply` at most once per generation |
| `held_resolved` | A round 2 that failed or was late applies round 1; `held` is never set for a final generation |
| `choice_frozen` | A model result in `Choose` changes nothing |
| `classic_quiet` | With `live` off, nothing is applied in `Edit`; the kana stay |
| `settled_prefix` | `settled <= reading`; it only shrinks through erase, commit or escape |
| `empty_is_empty` | `Empty` exactly when `reading = 0`; then `settled = 0` |
| `secure_silent` | In secure mode: `reading = 0`, `pending_insert = 0`, no request, no conversion, and `pass` is set |
| `request_current` | A request is always for the generation just created |
| `undo_once` | Each confirmed `Enter` commit is restored at most once, never before confirmation and never after another edit |
| `bounded` | `reading <= 64`, `undo <= 64`, `pending_insert <= 64`, `gen_cands <= 5` |
| `generated_list_safe` | `gen_cands <= 5`; `Empty` implies `gen_cands == 0`; `gen_cands > 0` implies `gen != 0`; `add_generated` never sets `apply` or `second`, is ignored when stale/refined, and never mutates an open `Choose` list |
| `choose_enter_commits` | Return (`enter`) in `Choose` closes the list and commits the whole composition in one step (`mode = Empty`, `pending_insert = reading`, `pending_undo = true`, `close_list = true`, `cancel = true`, `refined = gen`), refusing without loss only when a prior commit is still pending |
| `no_fault` | No checked operation overflows; an edit at the last generation starts a new session |

Witnesses that must be reachable: a restored commit, an ignored stale result, a commit by `trim`, a choice, a second round
that failed with the first applied, a classic conversion that uses a model result before Space and one after it, a failed commit that later confirms, a commit resolved as `Unknown`, a pending-romaji edit invalidating a held round-1 result, switching live conversion off in `Edit` emitting `show_raw`, a cancelled undo (`cancel_undo`), an aborted refused mark (`abort_mark`), reading-verified generated candidates joining the list (`add_generated`), `add_generated` being rejected while `Choose` is open, an in-place last-kana replacement (`replace_last`), and a one-step Return commit from `Choose` (`choose_enter_commit_witness`, `choose_enter_failed_witness`, `choose_enter_unknown_witness`).

### 7.2 What the user sees

- **Calm live conversion (`imk/calm.odin`, Romaji and Kana mode).** To prevent mid-word flicker between dictionary guesses and model revisions, konbu separates the **real conversion** in `engine.Session` from what is *shown* during live `Edit`:
  - **Every key only appends.** Inside the key event, the text already shown stays untouched and the new kana (and pending romaji letters) follow at once. No key ever waits.
  - **At most one non-pause update per key.** When the Ready model's result for the current keys arrives — or, without a usable Ready model, on model failure/timeout, or if no result arrives within `CALM_MODEL_FALLBACK_MS` (`80 ms`), from the dictionary — at most one update runs for that generation, updating only segments **before the last one**. A segment whose reading span and surface did not change is not touched.
  - **Last segment and typing pause.** The unfinished, still growing last segment is converted when a further segment follows it or when typing pauses for `CALM_PAUSE_MS` (`120 ms`, single named constant in `imk/calm.odin`). What was once shown converted never falls back to kana when more keys are typed: the shown text stays and the new kana follow until the next update.
  - **Real conversion unchanged.** Candidates, model requests, context, settling (`try_settle`), and automatic long-text cap commits work on the real conversion in `engine.Session` as before. Return, Space, arrows, digits, function keys, Escape, focus change, client `commitComposition:`, undo, automatic cap commits, and the word columns first take the real current conversion, so committed text, cursor offsets, and undo always agree with the client.
  - **Timer lifecycle and silent client skips.** A single main-queue libdispatch timer (`g_calm_timer`) handles calm fallback and pause deadlines. It is cancelled by the next key, commit, focus change, secure input, or controller close, never fires on a dead session, stays disarmed whenever nothing waits, and draws only when the text differs. `imk` also skips calling `setMarkedText` whenever the target marked text and selection already equal what the client holds. Classic mode (`live` off) stays unchanged.
- **Short input.** A reading of 1 kana stays kana. Pending romaji is shown as typed at the end.
- **Sticky segments (`core/segs.keep_surface`).** In the underlying conversion, if the new segmentation contains a non-final segment with the same reading span as a previously displayed segment, its surface stays until the model revises it (while unsettled).
- **Settling (`core/segs.can_settle_reading`, `core/segs.settle`).** A segment settles only once the composition exceeds `CAP_KEEP_TAIL` (24 kana, enforced and proved in `core/segs`), when at least 4 kana follow it, it was unchanged in two consecutive displays,
  and either a model result covered it, the model is off, or 8 kana follow it. With the model on, the eight-kana fallback can wait when a candidate already offered for scoring contains a dictionary numeral with a large place (万・億・兆), followed by a smaller place (十・百・千) and a counter. The affected display segments can remain revisable if they have yet to spell out the compound, subject to the existing composition cap. Model coverage discharges the wait. Keeping short compositions (≤ 24 kana) unsettled lets later context revise earlier phrases (for example, `すもももももももものうち` → `スモモも桃も桃のうち`), while user-chosen candidates and word-mode pins remain fixed immediately. Settled segments are fixed
  values. The model cannot change them.
- **Typed ASCII keys (letters, digits, symbols, voicing), half-width first, enclosing marks, and unified Kana/Romaji decisions.** `engine.Session` logs the exact printable ASCII byte (`0x21..0x7E`) of every keystroke (`Typed_Keys`, zero heap allocations) — including all 32 symbols, digits `0`–`9`, voicing keys (`゛`/`゜` modifying the prior kana in place while logging `[`/`]` on US or `@`/`[` on JIS), small kana, `を`, `、`, and `。` — through Backspace, Escape, candidate-list undo, mode change, automatic long-text prefix commits, user segment resizes, and one-shot undo; spans with unknown keys offer nothing. `imk/key_darwin.odin` populates `latin` from the event character (`latin_keys = "event"`) or physical US keycode + Shift (`latin_keys = "us"`, keeping Karabiner chords `0x5E` ろ → `` ` ``, `0x5D` ー → `_`, `Shift+0x2A` 」 → `+`, `Option+Shift+0x21` 「 → `|`, `Shift+0x21` → `{`, `Shift+0x27` ヶ → `~`, `Option+Shift+0x2C` → `?`, `Option+Shift+0x27` → `"`).
  - **Half-width first.** Full-width ASCII (`U+FF01..U+FF5E`, `￥` `U+FFE5`) is never shown or committed by itself and never stands before its half-width form in either mode (dictionary lattice nodes, transliteration, beam generation, and candidate lists normalize disallowed full-width ASCII while keeping user-chosen fixed constraints intact and leaving real Japanese marks `、 。 「 」 『 』 ・ ー 〜` and small kana first). Evaluations comparing surfaces against legacy full-width fixtures normalize widths through one function (`engine.eval_surfaces_width_equal`).
  - **Single symbols/digits, shared bracket table, and open-bracket stack (`engine/symbols.odin`).** A single symbol, digit, or standalone/unapplicable voicing key never auto-switches; Space keeps the kana/mark first (or the symbol when shown) and offers the typed half-width character second (first when already shown), followed by its full-width form and bidirectional Japanese/typographic counterparts from one table (`SYMBOL_EQUIV_TABLE` / `BRACKET_TABLE`, no duplicates, dictionary candidates after). Every bracket key (`(`, `[`, `{`, `<`, `"`, `'`, closing keys, direct Japanese brackets, and pairs `()` `[]` `{}` `<>` `""` `''` empty or around text) offers all 12 Japanese bracket kinds (`（ 「 『 【 〔 ［ ｛ 〈 《 ＜ “ ‘`, closing and pairs in the same order, no duplicates) in both modes. A fixed-size stack (`Bracket_Stack`, 32 slots, zero text stored) tracks all 19 openable bracket kinds on the current line across left document context, own committed text, and earlier segments (straight quotes open when odd on the line, apostrophes between ASCII letters ignored, mismatched closing marks close nothing, newlines reset): typing a closing mark puts the innermost open bracket's closing form first (followed by outer open brackets, ahead of half-width-first) and displays it directly without conversion in Romaji mode and for unambiguous Kana mark keys (`」`, `"`); inside `「`, opening `[`/`「`/`"` offers `『` before `「` (`"` still closes `」` first); right context already having a matching closing mark skips/deletes nothing; in Kana mode a lone closing-mark key (`を`, `゜`, `」`, `。`, `け`) with an open bracket puts the fitting closing mark first after Space; and the readings `かっこ`, `かぎかっこ`, and `とじかっこ` use `BRACKET_TABLE` in one place (`かっこ` also empty pairs), putting the fitting closing mark first while a bracket is open and keeping dictionary words first when nothing is open.
  - **Enclosing marks around Japanese (`engine/symbols.odin`).** Seven matched pairs from one table (`( )`, `[ ]`, `{ }`, `< >`, `" "`, `' '`, `` ` ` ``) — supporting nested/multiple pairs, prefix/suffix text (`これは(仮)です`), voicing/yoon disambiguation (`[重要]`, `(了解)`), and unmatched opening/closing forms (`(今`, `今)`) — convert the inner Japanese as if typed alone and offer the whole paired text (first when preferred by the model margin, else second in segment 0's list), plus alternative pair forms changed on both sides together (half-width first). Choosing a paired candidate turns the marks into fixed segments of their own so inner Japanese segments remain selectable.
  - **Unified pause-triggered Self-LM decision and candidate list (`Choose`).** Both Kana and Romaji modes share the same candidate-list rule and active-model decision:
    - **Pause-only scheduling (non-blocking).** Keys never wait for the model; the combined `ENGLISH_ROUND` (`[jp, ascii?, pair?]`, `allow_self_lm_skip = false`) is requested at most once per calm pause (or on Space in Choose if not yet decided), never on every key of a long Japanese sentence, and unfinished romaji (`k`, `ky`, `sh`) never flashes.
    - **Margins.** With an active model, Kana mode and Romaji incomplete-kana (`git`, `tmux`, `mp3`, `foo-bar`, `v1.2`) use raw Self-LM `d > ENGLISH_KANA_MARGIN` (`0.5`, also without context); Romaji complete-kana (`make`, `konbu`, `you`, `name`) keeps `d > 0.0` with lexical right context, `d - b > 0.5` with non-whitespace left context only (`ENGLISH_BASE_CACHE_CAP = 64`), and Japanese without context. `-`, `,`, `.` stay `ー`, `、`, `。` while Japanese and become `-`, `,`, `.` when shown as typed. Without a model (`model_off`), the existing `likely_english` rule stays.
    - **Candidate list (`Choose`).** In both Kana and Romaji modes, typed ASCII (2+ keys) leads at index 0 unless Japanese is nearly certain (`P >= 95%`, `d <= -0.5 * ln(19)` ≈ `-1.47`), in which case Japanese stays first and typed ASCII is second (replacing the older Romaji `Page1_Last` slot). Multi-segment whole-composition candidates keep Japanese segments uncollapsed; late Space arrivals reorder at most once before any user move, choice, or scroll. Model re-ranking never displaces these slots.
- **English inside Japanese (mixed spans, `engine/mixed.odin`, `engine/latin_ngram_data.odin`, `imk/model_host.odin`).** Users can type one or more ASCII spans (words, digits, symbols, up to `MAX_MIXED_SPAN_KEYS = 24` keys) at the start, middle, or end of a live Japanese composition without committing or switching modes, in both Kana and Romaji modes:
  - **Key boundaries & compact character n-gram model.** `extract_key_boundaries` maps typed keys to reading rune boundaries (handling JIS dakuten/handakuten voicing `が/で/ど` — which always end a typed run — and Romaji carry/flush + trailing pending bytes). `scripts/build_latin_ngram.py` builds a compact 19,683-byte (`27³`, ≤ 50 KB) add-smoothed character trigram NLL table (`LATIN_TRIGRAM_NLL` in `engine/latin_ngram_data.odin`) from free-licence repository documentation (`licenses/`, `docs/`, `design-docs/`, excluding `eval/` and `TASK.md`; no word list).
  - **Skip gate, lattice selection, and Japanese homophone variants (≤ 6 span sets, ≤ 10 total candidates per pause).** At calm pause (`MIXED_ROUND`), `build_mixed_candidates` computes per-rune Japanese Mozc path costs (`compute_jp_cost_profile`) and evaluates spans between key boundaries (`evaluate_typed_span`). Pure Japanese compositions whose dictionary path is good everywhere are spared by the skip gate with zero extra model requests (65.3% spared on Kana `J`, 82.0% on Romaji `J`). Otherwise, cheap evidence (Japanese path cost per kana, fallback/fragmentation, incomplete romaji, non-kana capitals, bounded digit/inner-symbol credits restricted to non-clean-Japanese keys, and Latin trigram NLL) scores typed edges injected into `Engine`'s Viterbi + backward A* lattice (`convert_with_typed_edges`), selecting at most 6 distinct span sets with Japanese on both sides reconverted in the span's noun/number POS context while preserving non-overlapping model-refined Japanese segments from `display_segs`. Pass D then expands the top `MAX_MIXED_JP_EXPAND_BASES = 2` span sets with up to `MAX_MIXED_JP_VARIANTS = 2` distinct constrained Japanese homophone variants within `MIXED_JP_VARIANT_MAX_COST_DELTA = 3500` cost units (capped at `MAX_MIXED_CANDS = 10` total candidates) so Self-LM scores Japanese homophones conditioned on the resolved Latin span(s) in the same single GPU pass. Candidate guarantees protect whole-composition unbroken ASCII spans and their trailing-particle twins before Pass B/C, add particle-boundary pairs (`word+particle` vs `word+key`), symmetric left/right keep-whole twins with particle trimming, Romaji particle-merge recovery (`<c>+wo`, `<n>+ni/no`, `<t/d/s/c/w>+ha` with `mixed_set_is_simple_whole_word` keeping them in `MIXED_ROUND`), and general internal particle splits (top-2 distinct splits per span, guarded against splitting clean/short single lowercase words).
  - **Kana brackets in mixed search.** Eligible openings can add up to five complete bracket readings to the existing Self-LM request, including a reserved reading that prefers more whole typed bodies up to their chosen closers or the end of input, with key evidence breaking ties. A reading partitions the physical key log into literal marks, typed spans and Japanese gaps. A voicing key occupies one position even when it shares a rune in the display. A later direct opener gives Japanese its own boundary, so an earlier ambiguous opener needs a closer or a typed span to compete across it. An ASCII pair uses the original paired conversion for a Japanese body, while direct Japanese marks can reuse the Japanese segments already shown inside them. When a path reads every key as ordinary kana or its directly typed mark, the existing Japanese conversion handles it, including after an erase. When a model segment joins an opener's kana to a Japanese body, the builder offers the verified body alongside the ordinary dictionary conversion for the Japanese path. The two surfaces compete under the same score, and the reserved typed reading still has priority over the last split reading. A typed span without capitals incurs an evidence cost when its keys also spell a complete Japanese dictionary word. Digit-only spans on kana keys use the same evidence cost across the class, including when the kana forms a phrase or falls outside the dictionary. They still compete and can be offered in Space. A winning reading records its typed spans through the existing mixed-span retention path. A copied display segment also carries its previously decided span when the reading bounds and surface match. When a word is already decided, the beam also reserves a reading that prefers to keep more decided spans, with fresh dictionary conversion of the Japanese gaps when there are no explicit constraints. The existing mixed, Japanese and paired readings retain their scores and the winner retains the 0.5 margin against the new alternatives. A bracket candidate that changes a decided span must also beat the best model score that keeps that span by 0.5, before applying key evidence. The same candidate builder supplies Space in both conversion modes and appends only surfaces that are absent from the existing list. The initial word-list refresh uses fixed segments backed by explicit choices in the unsettled tail. For the whole-reading Space request, an unsettled ASCII mark supplied by the bracket search contributes the underlying key reading to the Japanese baseline. Settled segments and explicit choices keep their surfaces. `PartitionProofs.lean` proves that the extracted Odin walk accepts exactly the complete partitions and that each accepted partition covers every key once.
  - **Single-pass Self-LM scoring, KKC reading substitution, & decision rules.** `MIXED_ROUND` sets `model.Request.self_lm_only = true` so the GPT-2/Metal engine skips the KKC pass and pruning without disturbing `kkc_cache`, keeping pause overhead within the 10 ms p95 budget. `prepare_mixed_scoring_candidates` appends `"。"` to every candidate for scoring only when nothing lexical follows the composition. `decide_mixed_candidate` requires `d > 0.5` in Kana mode (and Romaji incomplete/sub-span) while preserving TASK-symbols context margins for whole-composition complete-kana Romaji; keeps a cut-inside typed word whole when within `0.5` of the best score, guarded so it never swallows a single trailing kana particle (`に/の/と/も/は/を/で/が/ど`), a synthetic Romaji particle (`を/に/の/は`), or merges two distinct spans separated by an internal joining particle; and preserves already-decided spans (`Session.decided_mixed`) while more is typed (allowing upgrades to a higher-scoring Japanese homophone variant with the exact same mixed spans) unless pure Japanese later beats them by `> 0.5`. Once mixed spans are decided, `session_model_reading` substitutes their surfaces into subsequent Round-1/Round-2 KKC readings so Japanese typed afterward is scored with the Latin prefix rather than raw kana. Line-break context boundaries in `model/context.odin` and `imk/access.odin` consistently stop at `\n`, `\r`, `U+2028`, and `U+2029`. Settling, cap-40 prefix trims (`decided_mixed_on_trim`), and rollover preserve decided spans.
  - **Candidate list & unbroken run rule.** Every decided typed span is a segment of its own whose candidate list holds Japanese readings and, for ambiguous trailing particle keys (`に/の/と/も/は/を/で`), holds the competing reading at place 2 (index 1). On any segment touching a multi-segment unbroken run of typed letters/digits/inner symbols, `inject_mixed_run_candidates` offers up to 3 plausible runs (best first, before the segment's own letters; working even with `model_off = true` and unknown/misspelt words). Previewing leaves `display_segs` intact so Escape restores cleanly; choosing merges touched segments and reconverts left and right Japanese. Space on one key alone still puts its letter/digit first.
- **A model result** is applied once per generation, only if `choose` prefers it, only to unsettled segments. Both rounds of 5.3 (and `ENGLISH_ROUND` / `MIXED_ROUND` when held after round 1) count as one result.

### 7.3 Commit, edit, undo

- **Enter** inserts what is displayed; any trailing pending romaji is resolved via `kana.flush` and appended without reconverting the already-displayed prefix. A sentence end (`。？！` or half-width) followed by one more key inserts
  everything through that character.
- **Cap.** When the reading passes 40 kana, the settled segments beyond the last 24 kana are inserted. With no
  settled segment, the first segment is inserted when the reading reaches 48. If flushing pending romaji on Return or Space triggers a hard-cap commit that consumes the composition, the key is consumed and reports its full insertion.
- **Backspace** (also **Control+H**, without other modifiers) removes the last pending byte or kana and never commits. The last segment then shows its reading until the next key,
  so deleting does not make new kanji appear. **Escape** shows the whole reading as kana; a second Escape clears it.
- **Space** opens the candidates of the focused segment. Arrows move the focus, Shift with arrows resizes. Digits or a click choose a candidate as a fixed value and close the list back to conversion without committing; **Return** takes the focused candidate, closes the list and commits the whole composition in one step (with one-shot Control+Backspace undo available after confirmation); **Escape** closes the list and restores the pre-list surface without committing; typing another kana commits first and starts a new composition. The list opens in the ranked order if the model result is there, and
  does not change while it is open.
- **Classic conversion** (`live` off). While the user types, kana is shown, but every key still makes a request, exactly as in live mode. The first
  **Space** converts in place (`Convert`) and uses the model result if it has arrived, which is the usual case; otherwise it shows the dictionary's
  result, and the late model result may revise it once. The second Space opens the list, which is then frozen. Enter
  inserts, Escape returns to kana, and typing another kana inserts the conversion and starts a new composition. Live and classic mode thus
  give the same first result for the same reading and context, and the evaluation checks this.
- **Configurable key bindings (`settings/keys.odin`, `imk/key_darwin.odin`)**: a single table of 12 actions (`next_candidate`, `prev_candidate`, `open_candidates`, `word_left`, `word_right`, `shrink_word`, `extend_word`, `erase`, `cancel`, `take_prediction`, `range_check`, `undo`) drives key translation instead of a fixed switch. Defaults include Control+H/N/P/G/J/K/B/F, Down/Control+N opening candidates, Shift+Left/Right resizing, Tab for accepting a visible user-dictionary prediction (committing an open composition before passing through when none is visible, or passing through when idle), Control+Shift+R for range check, and Control+Backspace for undo. Changes take effect at the next composition without restarting. Basic unmodified Return, Space, Escape, Backspace, and arrows always keep their basic function; with nothing composed every chord passes to the application unchanged except `range_check` and `undo`.
- **Space after English (`space_after_english`, default true)**: when a commit ends with an ASCII letter or a digit of a typed English word containing at least one ASCII letter (`konbu`, `mp3`, `foo-bar`, Romaji or Kana, chosen or decided by Konbu) — never after any of the 32 ASCII symbols (`c++`, `foo-`, `C#`, `foo_`, `ok!`, `(ok)`), and excluding digits/symbols only, URLs/paths/mail (`/` or `@` or `://`), Japanese, full-width letters, mid-composition English, secure fields, same-key line breaks, and when space or closing punctuation already follows the cursor — konbu appends one half-width space in the same insertion. Typing closing punctuation (`, . ; : ! ? ) ] }` or `、 。 」`) directly after removes that automatic space using the same verified safe-replacement guard as Undo when supported by the client (otherwise keeping it cleanly); Undo removes text and space together and restores composition, `own_left` and subsequent left context see the space, and `engine.strip_auto_space` returns the bare word for learning.
- **Keys with Command or Control** that konbu does not use insert the composition first and then pass.
- **Undo** is Control + Backspace after a confirmed Enter commit. Conditions: the client supports document access (10.4), the collapsed cursor is still at the exact UTF-16 endpoint recorded when the commit was confirmed (checked by range as well as content), no new input (including a pending romaji byte, via `core/compose.cancel_undo`) has occurred, and the text before the cursor still equals what was inserted. A single `setMarkedText` call replaces that range (never `insertText("", replacementRange)`, which InputMethodKit drops). Because InputMethodKit can report a shifted `markedRange` location (`cursor_before + new_len`) for the whole composition even when the client replaced the target cleanly (measured on macOS 27 `NSTextView`), the post-call outcome is decided from the document — text at the target, `selectedRange`, and document `length` before and after — distinguishing replaced from ignored ranges even when committed and restored texts are equal or prefix-related. When the document proves replacement, undo succeeds regardless of the reported location and records the signed `raw - real` offset so every later `markedRange` of that composition is adjusted for commit ranges, reconciliation, the candidate anchor (`konbu_client_first_rect`), and context reading; the offset ends with the composition (confirmed or `Unknown` `insertText`, empty mark, or any transition leaving the composition empty with no pending commit), a focus change, or a new client. Only when the document proves a stray/ignored mark is the stray mark cleared to restore the original document. If the document cannot prove either outcome, committed text is never cleared: konbu retains the indeterminate undo state with its target range and pre-call length and reconciles before the next edit, Return or focus loss, resuming the restored composition (with its offset) if confirmed, closing it if confirmed closed, and never overwriting an unresolved mark with a new mark. The application's own undo is not touched.
- **Focus loss** inserts the displayed text. Composition text is never dropped.

## 8. Models

### 8.1 Table of models

`models/models.json` is checked in and holds name, adapter, repository, revision, files with size and SHA-256, and the
licence as published.

| | Default (`gpt2`, 90M) | Opt-in (`gpt2`, 310M; more accuracy, more memory) |
|---|---|---|
| Name | `genmai-90M` | `genmai-310M` |
| Repository, revision | `subdiox/genmai-90M`, `a82a1eccd66094a394c1922de76df33de2130b8a` | `subdiox/genmai-310M`, `4faabbb5329b66eeb527a4f475e82847fddbf584` |
| Base model | `Miwa-Keita/zenz-v3.2-small-gguf` | `Miwa-Keita/zenz-v2.5-medium` |
| Weights file | `model.safetensors`, 361,816,704 B, `1295ecdd...` (locally quantized to `Q8_G64`) | `model-8bit.safetensors`, 335,939,120 B, `19c25202...` (published `Q8_G64`) |
| Licence | CC BY-SA 4.0 | CC BY-SA 4.0 |

Owner's 2026-12-29 decision: `genmai-90M` is the default model and `genmai-310M` is the opt-in model for more accuracy (with higher memory use). Earlier prototype models (`zenz-v3.5-xsmall` and `nagamochi-v1-stage2`) were removed in `G5-remove-old-models`; historical comparison figures remain in `design-docs/measurements.md` and `design-docs/model-baseline.md`. Full SHA-256 digests and attributions (including the CC BY-SA 4.0 licence text and local 8-bit conversion notices) are pinned in `models/models.json` and `licenses/MODELS.md`, and bundled under `Konbu.app/Contents/Resources/licenses/`.

The hashes are those announced by the server for the pinned revision. `konbu-model fetch NAME [--dir DIR]`
runs `/usr/bin/curl` with `--proto =https`, writes to a temporary file, checks size and hash, converts the
weights and renames the result into place. An interrupted run leaves the old model usable. konbu never downloads by itself: the
user starts it in the settings window or in a terminal. In development `DIR` is `.raven/models`.
No model is bundled. **Replacing a model** means choosing another name in the settings. A new version of a
supported family is a new row in the table; a new family is a new adapter package.

**Cleaning unused model files** (`konbu-model clean [NAME] [--dir DIR] [--manifest PATH] [--settings PATH] [--delete]`, shared with `konbu-ui` via `model/fetch/clean.odin`):
- `konbu-model clean` lists certainly unused files inside konbu's model directory with path, size and reason and deletes nothing; `--delete` deletes that exact list. Nothing is ever deleted automatically.
- The general list contains only: downloaded source files of a manifest model whose `konbu.weights` passed full metadata, tokenizer and `source_sha256` verification; stale leftovers of downloads that no longer run (`.staging-*` and unlocked `.staging-*.lock`); and konbu-created files of retired models (`zenz-v3.5-xsmall`, `nagamochi-v1-stage2`).
- Another installed manifest model that is not chosen is deleted only when explicitly named (`konbu-model clean NAME --delete`), never by the general action. The chosen model's weights (which also hold its CPU fallback sections), licence and notice texts, `settings.json`, and files konbu did not create are never listed.
- Nothing outside konbu's model directory is touched, symlinks are never followed (`lstat` / `O_NOFOLLOW`), and models with a running download (`flock` on `.staging-*.lock`) or open weights (`gpt2.open_weights` holds an advisory `LOCK_SH` `flock` with `O_CLOEXEC` until `close_weights`) are left alone, with every guard re-checked immediately before unlinking. Non-weights files are unlinked before weights; any failure in the middle is reported and leaves every installed model usable.

### 8.2 Adapter interface

```odin
package model
MAX_CANDIDATES :: 16
MAX_BEAMS      :: 5
Status  :: enum u8 { Invalid, Done, Cancelled, Deadline, Failed }     // zero is not success
Error   :: enum u8 { None, Not_Found, Bad_Format, Wrong_Model, Memory, Device }
Info    :: struct { name: string, max_tokens: int, weights_bytes: i64, backend: string, rank_deadline_ms: u16, supports_right_context: bool }
Request :: struct { left, right, reading: string, candidates: []string, deadline: time.Tick, trace: ^Trace, allow_self_lm_skip: bool }
Score   :: struct { log_prob: f32, diverge_at: i32, wanted: [8]u8, wanted_len: u8, kkc_log_prob: f32, has_kkc_log_prob: bool }   // diverge_at -1: agreed
Generate_Request    :: struct { left, right, reading: string, num_beams: int, max_new_tokens: int, deadline: time.Tick, trace: ^Trace }
Generated_Candidate :: struct { surface: string, log_prob: f32 }
Handle  :: distinct rawptr
Adapter :: struct {
    name:             string,
    rank_deadline_ms: u16,
    open:             proc(dir: string, allocator: runtime.Allocator) -> (Handle, Error),
    close:            proc(h: Handle),
    info:             proc(h: Handle) -> Info,
    score:            proc(h: Handle, r: Request, cancel: ^u32, out: []Score) -> Status,
    fits:             proc(h: Handle, r: Request) -> bool,
    generate:         proc(h: Handle, r: Generate_Request, cancel: ^u32, out: []Generated_Candidate, allocator: runtime.Allocator) -> (int, Status),
}
```

`open`, `score`, `fits`, `generate` (optional; `nil` for models without generation) and `close` are called only by the worker, one at a time. `fits` checks whether the request (reading, trimmed context, and every candidate) fits within the open model's exact token budget using its compiled tokenizer, performing no inference, state mutation, or GPU work. `rank_deadline_ms` is carried both statically on `Adapter` (currently 200 ms for `gpt2`, so the worker adopts the new model's budget the moment a model change is accepted, before `open` finishes, and validates the opened adapter's `Info` against it) and on `Info`. Strings are borrowed for the call. `cancel` is read with acquire order. `out` is meaningful only for `Done`. Every adapter also re-checks cancellation and the absolute deadline after its last CPU level or GPU completion and before returning `Done`, while keeping valid completed cache/snapshot state intact. Tokens, caches, state, Metal objects and threads do not appear in the interface. `diverge_at` is the byte offset in the candidate where the model preferred `wanted`. See [docs/adapters.md](../docs/adapters.md) for the checklist to add another model family.

The **conformance suite** is one test procedure that takes an `Adapter`: repeated calls agree; reused state
agrees with a fresh handle; candidate order does not matter; a set cancel flag gives `Cancelled` and leaves the handle usable; a passed
deadline gives `Deadline`; a missing, truncated or wrong-model file gives an error; the empty context, 16 candidates,
an over-long context and `fits` agreement on valid vs oversized requests work. It runs on the fake adapter, on `model/gpt2` (CPU and Metal) with tiny synthetic weights inside `mise run test`,
and on the real weights in `mise run model:conformance`.

### 8.3 Prompt and Context

The surrounding-context range (`context_range`) is configured once in `settings.json` (`1..=200` characters per side or `"line"`, default `80`) and defined once in `model/context.odin` (`DEFAULT_CONTEXT_RANGE = 80`, `MIN_CONTEXT_RANGE = 1`, `MAX_CONTEXT_RANGE = 200`, `LINE_MAX_CONTEXT_RUNES = 256`), then passed as a value through `imk`, `worker`, `model/gpt2`, and `correct`.

- **Numeric mode (`1..=200`, default `80`)**: left context keeps up to `N` characters before the cursor inside the current paragraph (stopping at `\n`/`\r`); right context keeps up to `N` characters after the cursor up to the end of the sentence (`。`, `！`, `？`, `!`, `?`, `\n`, `\r`). With an explicit `40`, all prompts, scores, and evaluation results match the prior fixed-40 implementation identically.
- **Whole-line mode (`"line"`)**: reads to the line break (`\n` / `\r`) on both sides (crossing sentence-ending punctuation on the right), capped at `LINE_MAX_CONTEXT_RUNES = 256` characters per side so client reads and prompt assembly stay bounded even on very long single-line documents. `"line"` reaches to the line break, not to where the application window wraps text visually.
- **Sanitization and 256-token budget**: Private-use characters are removed, space becomes U+3000, and newlines are dropped once in `model/context.odin` (`sanitize_left`, `sanitize_right`, `has_lexical_right_context`). Every model pass stays within the 256-token total budget (`MAX_TOTAL_TOKENS = 256`). When left and right context together with the reading and candidates exceed the token budget, characters farthest from the cursor are dropped first across both sides (`select_context_pair`); the reading and candidates are never cut. During an active composition, `imk` reserves `COMPOSITION_RESERVE_TOKENS = 112` tokens for a growing reading and candidates so the kept context prefix is chosen once at the start of composition and stays stable across keystrokes, keeping the prompt KV cache warm without recomputing the long context on each key. If the reading alone does not fit, `fits` returns `false` and the request is not made.

### 8.4 Tokenizer (`model/bpe`)

The tokenizer is shared code, `model/bpe`: byte-level BPE reading only the compiled merge table embedded in `konbu.weights`. Published `tokenizer.json` files are parsed once by `model/fetch` during `konbu-model fetch`, and special tokens are validated against the expected IDs before installing.

### 8.5 GPT-2 / genmai engine (`model/gpt2`, `model/gpt2/metal`)

One parameterised GPT-2 engine serves both `genmai-90M` (12 layers, 768 hidden dim, 12 heads) and `genmai-310M` (24 layers, 1,024 hidden dim, 16 heads) from the `config.json` dimensions stored in `konbu.weights`:

- **Quantized weights (`Q6_G64` / `Q8_G64`)**: linear projection matrices (`c_attn`, `c_proj`, `mlp.c_fc`, `mlp.c_proj`) are stored as group-64 affine quantized weights with FP16 per-group scales and biases: `genmai-90M` locally quantizes its published FP32 linear matrices to 6-bit `Q6_G64` and token embeddings (`wte.weight`) to 8-bit `Q8_G64` (`76,054,528` B / `72.53 MiB` total, matching Section 8.8), while `genmai-310M` preserves its published `genmai-quantized-out-in` 8-bit `Q8_G64` linear matrices with FP16 token embeddings (`336,232,448` B / `320.66 MiB` total). Positional embeddings, layer norms, and biases are stored in FP16. `open` maps `konbu.weights` read-only (`PROT_READ, MAP_PRIVATE`) and wraps the page-aligned weight arena with `newBufferWithBytesNoCopy` (`weights_zero_copy = true`, `open_cbs = 0`).
- **Scoring, right context, and generation**: KKC prompt `EE02 left` `EE00 reading` `EE01` scores candidates over a shared token trie with prefix KV-cache reuse (stored as FP16/U16 per head). When lexical right context is present (`model.has_lexical_right_context`), a second Self-LM pass scores `left + candidate + right` (causal Bayes Self-LM) so right context disambiguates homophones cleanly. `generate` runs autoregressive decoding over the same KV cache on both CPU and Metal (5-beam in pause/full mode gated by `core/rank.should_run_generation`, and calm speculative 1-beam in live mode gated by `core/rank.should_run_live_generation`).
- **Backends & safety**: Metal (`model/gpt2/metal`) is the default backend on Apple Silicon, with CPU Accelerate (`cblas_sgemm` over tiled dequantized blocks) and Plain Odin (`#simd[2]f64` tiled reference) always linked as reference and fallback. `model/gpt2` imports only `model` and `model/bpe`.

### 8.6 Metal, and how the backend is chosen

Each adapter may provide a Metal path alongside its CPU path: shaders with `simdgroup` matrix products, shared buffers over page-aligned weight sections via `newBufferWithBytesNoCopy`, prebuilt pipelines, and unretained references. Whether a read-only file mapping can be wrapped by `newBufferWithBytesNoCopy` is verified; if it cannot, weights fall back to a page-aligned copy counted in the memory report.

`mise run model:bench` measures **whole requests** from recorded typing (`legacy_27` and `typing_replay`): one request per key at 60, 120 and 200 ms spacing, 16 candidates, across the shipped backends (`metal`, `metal+keep_awake`, and `accelerate`) in alternating order. The slow plain CPU reference backend (`plain`) is omitted by default and measured only with `--include-plain`. The benchmark reports cold (first after opening), warm, 2 s and 10 s idle, and resource use per 1,000 keys: CPU energy from `ri_energy_nj` in `proc_pid_rusage`, and GPU time from `task_gpu_utilisation` in `TASK_POWER_INFO_V2` and Metal command-buffer execution time. GPU energy per process is not available without administrator rights, so GPU time stands for it, and the report says so.

**Rule.** The default backend of an adapter is the one with the lower p95 over the 120 ms run, idle starts included. A difference under 10 % goes to the one with less energy. The result, date, machine and load go into `design-docs/measurements.md`, and the choice is a constant in the adapter. **The CPU path is always linked**, because it is the reference and the fallback of R7, also when Metal wins. A losing Metal package is not linked into the product, and `verify:packages` enforces package boundaries. **Keep-awake** (an empty command buffer every 20 ms from the first key until 300 ms after the last) is written for the benchmark and shipped only if it lowers p95 by 20 % or more. No GPU work happens while the user is not typing.

### 8.7 Libraries through FFI

| Library | Reason | Licence | Size | Build cost |
|---|---|---|---|---|
| Accelerate (`cblas_sgemm`) | 4 to 20 times faster than the plain Odin loop (*measured*, research 4.2) | part of macOS | 0 | one `foreign import` |
| `imk/client_call.m` (konbu's own, about 60 lines of Objective-C) | Client calls can raise exceptions, and Mozc guards them with `@try`; Odin cannot catch them, and an uncaught one ends the input method with the user's text. Each function sends one message inside `@try` and returns false on an exception. No logic | konbu's | about 3 KB | one `clang -c` before `odin build`; clang is already needed for linking |
| Metal, Foundation, AppKit, InputMethodKit, Carbon | GPU, UI, input method | part of macOS | 0 | Odin's bindings, gekko, a few declarations |

There is no third-party library linked into konbu.

### 8.8 Parity

`mise run model:parity` compares with a full-precision reference that runs outside the product. For `genmai-90M` and `genmai-310M` (`gpt2` adapter), the reference is `scripts/gpt2_ref.py` (PyTorch/HuggingFace GPT-2 evaluating the published `model.safetensors` or dequantized `model-8bit.safetensors` in FP32 with `tokenizer.json`), run in the isolated Python environment under `.raven/tools/parity-venv` with pinned package hashes.
The comparison uses 200 checked-in prompts and the whole vocabulary plus OOV characters: token ids equal; argmax equal wherever the reference's top two logits differ by more than the tolerance; logits within the tolerance; reused state against fresh; and Accelerate against Plain and Metal. The tolerance is the first run's maximum difference doubled, stored in `tests/model/tolerances.json`, and never raised. The cap is `0.05` in logits for models whose converted weights match the published precision (`genmai-310M`). For a model whose published FP32 weights are locally quantized to 6-bit `Q6_G64` layers + 8-bit `Q8_G64` embeddings during `model:fetch` (`genmai-90M`), the reference-vs-engine cap is `1.5` to cover the deterministic 6-bit quantization delta in raw logits (`0.7375` max diff, with 0 argmax mismatches across all 200 prompts), while engine-to-engine and reuse tolerances (`accelerate_vs_plain`, `accelerate_vs_metal`, `fresh_vs_reused`, `metal_fresh_vs_reuse`) remain tightly bounded well under `0.05` (`<= 0.00078`). The Metal path has its own recorded tolerance under the same cap. If no reference runs, parity is reported as not run and the slice is not done. The command is not part of `mise run test`, because it needs downloads.

Floating-point inference is **not** covered by Lean or Quint. Parity, conformance and quality measurements cover it.

## 9. Threads and the request protocol

Two threads: the main thread (InputMethodKit, AppKit, engine) and one worker (adapter). The worker is started with
`thread.create_and_start_with_poly_data`, checked for nil and joined before its data is freed.

### 9.1 `core/request`

```odin
Kind  :: enum u8 { None, Rank, Check }
Model :: enum u8 { Off, Loading, Ready }
Task  :: enum u8 { Wait, Open, Score, Stop }
Slots :: struct {
    waiting, running: u32, waiting_kind, running_kind: Kind, latest: u32, latest_invalidated, generating, cancel, stopping: bool,
    model: Model, want, have: u32,      // versions of the model configuration
    fails: u8,
}
```

A ticket is a process-wide counter; the job records which session, generation and round, or which check and batch, it belongs to, and the result records the model configuration version that scored it.
Transitions: `publish(ticket, kind)`, `take() -> Task`, `begin_generate() -> bool`, `finish(status)`, `reload`, `opened(version, ok)`, `invalidate(ticket)`, `deliver(ticket, model_version, initial, expired) -> Delivery`, `stop`. The struct is only touched under one
mutex (and mirrored to a ref-counted delivery gate for main-queue callbacks), so every interleaving of the threads is a sequence of these transitions. That sequence is what Quint explores.

- `begin_generate` transitions an active, uncancelled `Rank` request from scoring into candidate generation (setting `generating = true`, cleared on `finish`), refusing non-`Rank`, already-generating, cancelled, or idle states. Cancellation (`publish`, `reload`, `invalidate`, `stop`) and late deadlines (`Deadline`) propagate through the same `cancel` flag and `finish`/`deliver` gates so cancelled or late generated candidates are never delivered.

- `publish` replaces a waiting request and marks a running one for cancellation. `Rank` replaces `Check`; typing wins. With the model `Off` it refuses.
  While it is `Loading`, the latest request waits, and its deadline decides whether it is still useful.
- `take` returns `Stop` if stopping, `Open` if `want != have`, `Score` if the model is `Ready` and a request waits, else `Wait`. `Score` moves waiting to running.
  `finish` returns `Drop` for a superseded or invalidated request, `Status` for one that failed, was late or was cancelled by `reload`, and `Scores` otherwise. With `Status` the main thread learns
  that the request is over, but gets no scores.
- **Model change and weights watching.** `reload` is called by the main thread at `activateServer:` whenever the model setting changes, whenever `settings.json` is re-saved while the active non-`none` model is `.Missing`/`.Error`/`.Off`, or whenever the active model's `<dir>/konbu.weights` file stamp (`settings.File_Stamp`: existence, size, mtime, dev, ino) changes (covering first-time download after starting without a model, recovery from a half-written file once writing finishes, and in-place replacement or repair without touching `settings.json`). No file check or loading occurs during key events, and an unchanged loaded file is never reloaded. `reload` only raises `want`, sets `Loading`, drops the waiting request, cancels the running one
  and clears `fails`. The worker then gets `Open`, closes the old adapter **first**, so that two models are never in memory together, opens the wanted one and reports `opened`. If `want` has
  moved on in the meantime, it gets `Open` again. A waiting request that `reload` drops is handled at once by the main thread as `Cancelled`: a held round 1 is applied (7.1) and a check is cut (10.3), so neither waits for a result that never comes. The model `none` is an `Open` that only closes. The main thread never joins, opens or closes anything while the process runs.
- **Shared generation and Round 2 rules.** `worker` and the IMK model request and result handlers (`imk/model_host_requests.odin` and `imk/model_host_results.odin`) call the exact same exported decision procedures in `engine/model_rank.odin` (`decide_generation`, `best_kkc_draft_surface_strings`, `filter_verified_generated`, `make_beam_candidate`, `decide_round2`) that `engine.rank_two_round` and `engine.session_score_sync` use—there is no second copy of any gate or scoring rule. After Pass 1, the worker runs `decide_generation` (`core/rank.should_run_live_generation` in live `Edit`, `core/rank.should_run_generation` in pause/classic), calls `core/request.begin_generate`, passes `draft_surface` and beam count (`1` live / `5` pause) to `adapter.generate`, filters candidates through `engine.verify_reading` (`filter_verified_generated`), scores surviving novel surfaces via `adapter.score` reusing Pass-1 KKC log-probs, and delivers them to `imk/model_host_results.odin` which adds them via `engine.session_add_generated` (`core/compose.add_generated`, preserving prior prefix segment boundaries and never mutating an open `Choose` list or chosen candidate). Round 2 is gated by `decide_round2` (`!live`) in both the app and the engine.
- Three `Failed` in a row set the model `Off` until the next `reload`. The menu shows it. A failed `opened` does the same. An oversized request rejected by `adapter.fits` before scoring is reported to the caller as `Too_Long` and never counts as a model failure.

| Invariant | Meaning |
|---|---|
| `one_running` | At most one request runs |
| `latest_wins` | The scores of a request older than the latest ticket are never delivered |
| `finish_once` | Each taken request finishes exactly once |
| `cancel_reaches` | A running request that is not the latest has the cancel flag |
| `stop_drains` | After `stop` nothing is taken, and the worker ends after the running request |
| `off_after_three` | After three failures no request is taken until a `reload`, which clears the count |
| `ready_is_wanted` | `Ready` implies `have = want`; no request starts while the model is `Loading` |
| `reload_cancels` | After `reload` no scores of the old model are delivered |
| `none_forgotten` | Every published request ends in exactly one of: superseded or invalidated, returned by `reload`, or a `finish` with `Status` or `Scores` |
| `generate_safe` | `generating` holds only while a `Rank` request (or an in-flight invalidated request with `cancel = true`) is running; stopping, reload, superseding, or invalidation while generating always sets `cancel` |
| `reload_lands` | Witness: a `reload` during opening leads to a second `Open` and then to `Ready` with the last version (plus witnesses for `generate_done`, `generate_cancelled`, and `generate_late`) |

### 9.2 Ownership and hand-off

- The request data (strings, candidates) is copied into an owned `Job`. Main allocates it, the slot owns it, `take` moves it to the
  worker, the result moves it back. Main frees it. A replaced job is freed by `publish`.
- The worker hands the result to the main queue with `dispatch_async_f`. It contains a **session id, generation and model configuration version**, never a
  controller pointer or worker pointer. Just before invoking the recipient callback on the main thread, a ref-counted delivery gate re-checks the queued result through `core/request.deliver`: superseded or invalidated tickets become `.Drop`/`.Stale`, obsolete model versions become `.Status`/`.Cancelled`, expired results become `.Status`/`.Deadline` (each with `score_count = 0`, preserving terminal notices so held round 1 resolves), and results draining after `stop`/`destroy` are freed without touching the worker or recipient. Main looks the session id up in the table of live sessions; a closed session means the result is freed.
- Main checks the generation again in `compose.scores`.
- **Deadlines** are absolute times set by the main thread. `Rank`: the key's time plus `rank_deadline_ms`, shared by Round 1, Round 2, and any ambiguous-English Self-LM check (`ENGLISH_ROUND`, 2 candidates `[japanese_surface, typed_english]` with `allow_self_lm_skip = false`). `Check`: 500 ms for each batch and 15 s for the
  whole check (section 10.2). A result after its deadline has the status `Deadline`. It is still delivered, so that a held round 1 is applied.
- The cancel flag that `score` reads is a separate atomic owned by the worker. The shell sets it, under the mutex, exactly when a transition sets `cancel`, and `take` clears it.
- The mutex is held only for the transitions above. No inference, model loading, allocation or framework call happens under it. That is why a key never waits for the model.
- **Start.** The worker starts at the first `activateServer:` of the process, not at login, and its first task is `Open`: map the weights and touch their pages, allocate buffers, build
  the pipelines. `activateServer:` returns at once. The engine is thus normally ready before the first key, as R7 asks; a key that comes sooner gets the dictionary result. Opening
  submits no GPU work, because the user is not typing yet.
- Shutdown order: `stop`, wake, join, close the adapter, free the slots. A stop while a model opens waits for that opening to end; nothing else ever joins the worker. Tests run under the thread and address sanitizers.

## 10. Range correction

### 10.1 Reading recovery

Input: the selected text, at most 2,000 characters, and surrounding text on both sides according to `context_range` (default 80 characters per side, or up to the line break capped at 256 characters per side in `"line"` mode). `sentence_end` splits it. For each sentence a Viterbi
over the surface uses "value → tokens" and the same costs. Runs without an entry are protected. The result is one reading per segment. It is
a guess, so findings compare only surfaces with the **same** recovered reading.

### 10.2 Findings

For each unprotected segment the alternatives are the entries with the same reading whose dictionary cost, with the neighbours fixed, is at
most 3,000 above the original; the best 4 are kept. A candidate for the model is the whole sentence with **one** segment replaced. The original is
candidate 0 of every request; 15 replacements fit in each, and one request is a **batch**. The gain of a replacement is its mixed score minus that of the original in the
same request. This gives an independent gain for each place, which whole-sentence N-best does not.

- gain ≥ 2.0 nats: suggestion. gain ≥ 5.0 and dictionary cost at most 1,000 worse: also eligible for automatic correction.
- At most 32 findings, highest gain first, shown in text order. Overlaps cannot occur, because segments partition the sentence.
- **Batches.** The main thread builds the batches of one sentence at a time, so a selection of 2,000 characters does not block it. Usual text needs 1 to 3 batches per
  sentence. Exactly one batch is in the request slot at a time, and the next one is published when its result arrives. The state machine of 10.3 counts them. The number of batches is known only for the current sentence, so progress and the end are counted in sentences ("parts"), with at most 32 batches each; further alternatives of a longer sentence are not checked and are counted. A typed key or a focus change ends the whole
  check, so a `Rank` request that replaces a batch never leaves a check waiting. A batch that fails, is cancelled or misses its deadline is skipped and counted; parts with any failed, cancelled or late batch are tracked separately as partial or failed (never counted as checked), findings from completed batches stay, and the status says the check is incomplete. After 15 s, or when the model goes `Off` or is changed, the
  check stops and shows what it has as incomplete with "n of m parts checked". The panel shows the progress, and Escape stops it.
- Whether a sentence (including its normalized reading, compulsory prompt markers and all retained replacements) fits within the model's token limit is decided with the open model's exact tokenizer (`adapter.fits`); sentences that do not fit are skipped and counted as unchecked without counting as a model failure.
- Without a model, the check says so and offers nothing. The dictionary cost alone cannot see context.

The thresholds are tuned on the `tune` half. The false-alarm rate counts first.

### 10.3 Flow `core/fix`

```odin
Phase :: enum u8 { Idle, Checking, Showing, Applying }
Fix   :: struct {
    phase: Phase, count, cursor, target: u8, eligible, applied, skipped: u32, session: u32,
    batch: u16,                        // number of the batch whose result is awaited
    part, parts, missed: u16,          // sentences done, sentences in total, batches without a result
    in_part: u8,                       // batches of the current sentence, at most 32
}
```

Transitions: `begin(parts)`, `batch_done(session, batch, ok, last_of_part) -> Next` (`Ignore`, `Publish`, `Finished`), `cut` (time over, model off or changed), `found(count, eligible)`, `move`, `apply_one`, `apply_all_eligible`, `verified(ok)`, `replaced(ok)`, `revert`, `end`.
`apply_one` with a chosen alternative serves offer (c); `apply_all_eligible` is offer (b); the list itself is offer (a).

| Invariant | Meaning |
|---|---|
| `batches_in_order` | A batch is published only after the result of the one before; a result of another check or batch is ignored |
| `check_ends` | Every check reaches `Showing` or `Idle` after at most `32 × parts` results, a `cut` or an `end`; `missed` counts exactly the batches without a result |
| `verify_first` | No replacement without a successful read-back of that range in the same step |
| `applied_once` | A finding is applied at most once, and never both applied and skipped |
| `only_eligible` | `apply_all_eligible` touches only eligible findings |
| `edit_ends` | After any other key, focus change or selection change nothing more is replaced |
| `progress` | Every apply run ends in `Showing` or `Idle` |

After each replacement, `shift_range` moves the ranges behind it by the UTF-16 length difference (theorem `shift_range_disjoint`), so places can be
applied in any order. `revert` restores all applied places the same way, with read-back, until the check ends.

### 10.4 Text access and the replacement guard

- Document access counts as supported when `supportsProperty:` accepts `kTSMDocumentSupportDocumentAccessPropertyTag` **and**
  `selectedRange` has a location other than `NSNotFound`. Microsoft Word, Excel and PowerPoint are excluded by bundle identifier **before**
  `selectedRange` is called, because Mozc avoids it there (`mozc_imk_input_controller.mm:154`).
- Without support there is no replacement. `replacementRange` would be ignored and the text inserted at the cursor.
- Before a replacement the target range, bounded unchanged neighbors on both sides (including end-of-document confirmation) and any disjoint selection snapshot are read and must match the expected original text. After it, the replaced range, the unchanged neighbors and selection boundaries (adjusted for the UTF-16 length difference), and post-write selection are verified. If any check fails (including an application that ignored `replacementRange`), the run stops and the panel says which place failed. It does not try to repair the document.
- Every call goes through the guarded functions of `client_call.m`. An exception counts as "no text"; during a replacement it ends the run.
- **Two rules for `actualRange`**, because the call has two purposes. It is preset to `NSNotFound`, so a client that does not write it is noticed.

  | Purpose | Accepted |
  |---|---|
  | **Exact**: before and after a replacement, and for undo | Only `actualRange` equal to the requested range and a string of that UTF-16 length with the expected content. Anything else is "no text" |
  | **Context**: up to `context_range` Unicode characters before and after the cursor (`1..=200`, default `80`, or `"line"` up to the line break with a fixed cap of `LINE_MAX_CONTEXT_RUNES = 256` characters per side; up to `2×` UTF-16 units when supplementary characters are present), read once at the start of composition and never used to write | The part strictly adjacent to the cursor. Right: `actualRange` starts at the requested start, or one unit later or earlier only when a split surrogate pair at the cursor boundary is demonstrated, and may be shorter (end of the document). Left: it ends at the cursor with the same surrogate-demonstrated tolerance and may be shorter. The string's length must match `actualRange`; a broken half pair at either end is cut off, any text past a line break (`\n`/`\r`) is dropped, and any excess beyond the configured limit is trimmed from the far end. Otherwise that side is empty, and the other side is still used |

  Near the end of a document a request for the configured range after the cursor is thus answered with fewer, or raises an exception and gives an empty right side. `length` is still never called during context reading, because the header warns that it can be expensive; it is queried only inside `undo_commit` and indeterminate-undo reconciliation (after document access and Office exclusions pass) to compare document length before and after a replacing `setMarkedText`. Because `"line"` requests at most one fixed-size window per side (256 runes, 1–2 `stringFromRange` calls per side if supplementary pairs are present), a very long single-line document cannot delay a key.
  An exception on one side does not affect the other side, nor later compositions.
- The exclusion of Word, Excel and PowerPoint is inside the one procedure that calls `selectedRange`, and secure-input checks happen before any read. Every 10.4 safety rule therefore holds identically for every `context_range` value, including `"line"`.

### 10.5 Applications without text access

The menu opens **konbu-ui** with its check page: a gekko text field. The user pastes text there, sees the findings, applies them and copies the result.
konbu sends no key events and does not read the pasteboard; pasting is the user's own action. The selected text is never passed on a command line.

## 11. User interface on gekko

### 11.1 In the input method process

`[NSApp run]` belongs to konbu, and gekko's `window.run` refuses a running loop. The panel therefore does not use a gekko window session.
Konbu uses Gekko's main branch without local changes (the submodule pins the revision). It added these general parts there, recorded in `design-docs/gekko-changes.md`:

1. **`overlay`**: a borderless, non-activating `NSPanel` that never becomes key or main, joins all Spaces and shows premultiplied BGRA pixels.
   ```odin
   init    :: proc(o: ^Overlay, hooks: Hooks, allocator := context.allocator) -> Error   // hooks: pointer down, move, scroll
   present :: proc(o: ^Overlay, image: Image, frame: Rect, level: i32) -> Error          // screen points, top-left origin; copies the pixels
   hide    :: proc(o: ^Overlay)
   destroy :: proc(o: ^Overlay)
   screen_at :: proc(x, y: f64) -> (Screen, bool)                                        // frame, visible frame, scale
   ```
   Main thread only. It works with and without a running loop. Tests keep the panel hidden.
   Coordinates are in one system: points with the origin at the top left of the primary screen, y downwards. Cocoa and InputMethodKit use the bottom left of the primary screen, y
   upwards. `overlay.from_cocoa(rect, primary_height)` is `y = primary_height - (rect.y + rect.height)` and is its own inverse. The primary screen is `NSScreen.screens[0]`, not `mainScreen`.
   Tests cover a second screen above, below and to the left of the primary one, where coordinates are negative.
2. **`native_menu`**: builds an `NSMenu` from rows (title, tag, enabled, checked, separator) with a caller-given target and selector. IMK's `menu`
   method must return one. IMK sends the chosen item to the controller through `doCommandBySelector:commandDictionary:`.
3. **`popup.List` pages**: `Page_Up` and `Page_Down` moves.

`panel` lays out up to 9 rows with number, text and annotation, uses `popup.place` with the caret rectangle and `popup.List` for the cursor,
draws with `scene_paint.capture` and hands the pixels to `overlay`. The level is the client's `windowLevel` plus one. The first drawing costs about 30 ms
once per process and happens when the list first opens. Drawing for live conversion never happens, because it has no panel.
If drawing fails, digits, arrows and Return still work and the marked text shows the focused candidate.

The same panel shows findings: original → proposal, confidence in three Japanese levels (`確度 高` / `確度 中` / `確度 低`), the text around it, and a one-line key hint footer (`Return:適用  a:自動適用  z:元に戻す  Esc:閉じる`). To avoid covering multi-line selections, `imk/fix_host.odin` queries the client for both the first character and the last non-line-break character of the selection (plus the currently focused finding's range on focus moves), and the pure placement function `panel.place_for_selection` validates rect plausibility (rejecting empty, non-finite, off-screen, cross-screen, inverted, or absurdly sized rects and falling back to single-anchor `place_among_screens`) before placing the panel: below the last line aligned to the selection's left edge, else above the first line, else at the side with the most room for long selections, else at the bottom edge of the screen shifted away from the focused finding so it stays visible whenever possible. Moving focus between findings keeps the panel at its current frame unless it would cover the newly focused finding; candidate lists while composing keep their existing single-caret `place_on_screen` placement unchanged. Up and Down move, Left and Right change the
alternative, Return applies, `a` applies all eligible (showing an explicit Japanese notice when no finding is sure enough for automatic application), `z` reverts, Escape closes. When the panel shows only a status notice (nothing found, no model, too long, or no document access; hint `Esc: 閉じる`), unmodified `a`, `z`, and `Return` also close the notice and are consumed (in both Romaji and Kana modes) so the selected text is not replaced by a letter or line break, while Escape closes as before and all other keys close the notice and pass on. The controller handles these keys, since the panel is never key. Single-line labels in `panel` and `konbu-ui` measure width with CoreText (`gekko:text`) and truncate overflowing text with `…` without splitting grapheme clusters or overlapping adjacent columns.

All user-visible UI strings in the candidate/correction panel, input method menu, and `konbu-ui` are short, natural Japanese centralized in one `texts.odin` per UI-facing package (`correct/texts.odin`, `imk/texts.odin`, `app/konbu-ui/texts.odin`), while product names (`Konbu`), model IDs, licences, units, file paths, and terminal/log texts remain as-is.

### 11.2 `konbu-ui`

A second executable in the same bundle, using gekko's `window.run` and `text_field` as they are. Pages: **設定** (live or classic, model, context on/off, **文脈の範囲** with `1..=200` per side and `行全体` stating that it reaches to the line break rather than window wrap, 9-style punctuation, **英語のあとに空白を入れる**, **モデルの自動ダウンロード** (`auto_download_model`, default `true`), and **かな入力の英数キー** for `latin_keys` `"event"` / `"us"`), **キー** (all 12 actions with `変更` key recorder, `追加`, `削除`, `初期設定に戻す`, Konbu duplicate refusal, read-only macOS `com.apple.symbolichotkeys` 60/61 conflict warnings, and notes about other apps and manual `settings.json` editing), **モデル** (download with progress, observing/cancelling downloads already running in another process via `models/.download.lock` / `.download.status` / `.download.cancel`, per-model **削除** with `.user_deleted` auto-download suppression, size, base model, licence, source, and cleanup), and **チェック** (10.5). The input method starts it with `posix_spawn` and never waits for it:
a `DISPATCH_SOURCE_TYPE_PROC` source with `NOTE_EXIT` on the main queue calls `waitpid` with `WNOHANG`. While it runs, the menu command brings it to the front instead of starting another.
On its **チェック** page the user can apply the proposal of a place, **choose another candidate for that place**, or apply all eligible ones: the same three offers of R5 as in the panel, with the same `core/fix`.
It writes `settings.json` atomically (merging only the field changed by the user); the input method checks `settings.json` and the active model's `konbu.weights` file stamp at `activateServer:` (never inside key events). If the model choice changed, `konbu.weights` appeared/changed/was replaced, or `settings.json` was re-saved while the active model was missing/off/errored, it calls `reload` (9.1) and goes on without restart.
Both pages scroll vertically within the window viewport (with a `320×240` minimum content size enforced on the `NSWindow` through `gekko/window`) so every control, status message and model disclosure remains reachable at any window size. The **モデル** page shows size, base model, licence and source for both `genmai-90M` and `genmai-310M` before download, reports `導入済み` only when lightweight metadata inspection (header, section bounds, tensor layout and compiled tokenizer, without loading weights) agrees with the `gpt2` adapter, uses distinct control identities for Download and Cancel, cancels and joins any active download when the window closes or the application is asked to quit, and provides one **未使用ファイルを整理…** action backed by `model/fetch.plan_clean` / `execute_clean` that shows the exact list (path, size and reason) and requires explicit confirmation (**一覧のファイルを削除** / **キャンセル**) before deleting anything. Downloads bound stall time and file size, cache each verified source file immediately, hold `flock` on their staging directory so subsequent runs remove only stale leftovers, and terminate child transfers if the parent is signalled or exits abruptly.
The **セットアップ** page does what `konbu setup` does, with the decisions and system calls of the package `setup`. It shows Konbu (running or not), Konbu romaji and Konbu kana (not registered, not enabled, enabled) and the chosen model, with a button only where something is left to do; nothing starts unasked, and "enabled" is shown as a report of macOS, never as a promise about the input menu. The download is that of the **モデル** page. The state is read again when the page opens, when the window comes to the front and after each action.
System calls run on one worker thread, so drawing never waits for them. Input source calls (TIS) go through a short helper process, `konbu-ui --tis ACTION [ID]`: Apple documents TIS as not thread safe, and a long-lived process can see an old list. Closing the window waits at most 0.5 s for a call that hangs, e.g. `open` during the first-start question of macOS. Because the window shares the bundle ID of Konbu, programs are told apart by executable name, and Konbu is started with `open -n` while only the window runs.
One window at a time, whoever starts it: it holds an `flock` on `.settings-window.lock` in the data directory with its pid inside; a second start brings that process to the front and ends.
This separation is needed because one process cannot run both loops, and it keeps window memory out of the input method.

## 12. InputMethodKit

- `app/konbu` registers the class, creates the one `IMKServer` with `initWithName:controllerClass:delegateClass:`, and runs the application.
- `KonbuInputController` has one ivar, the session id. Methods: `initWithServer:delegate:client:`, `handleEvent:client:`, `recognizedEvents:`, `activateServer:`,
  `deactivateServer:`, `commitComposition:`, `setValue:forTag:client:`, `menu`, `menuAction:`, `hidePalettes`, `inputControllerWillClose`, `dealloc`.
- **Life of a session.** `initWithServer:delegate:client:` calls `super` first with `objc_msgSendSuper`, returns nil if that is nil, then takes a new session id, stores it in the ivar and enters
  it in the session table. This happens once per controller, while `activateServer:` comes with every focus change. `inputControllerWillClose` and `dealloc` both remove the entry, which is harmless the second time; `dealloc` then
  calls `[super dealloc]`. Overridden methods of the superclass call `super` where it has an implementation with an effect (`activateServer:`, `deactivateServer:`, `hidePalettes`, `inputControllerWillClose`).
- **Session table**, main thread only: id → controller (stored as an Objective-C weak reference via `objc_initWeak` / `objc_destroyWeak`, never strongly retained) and engine session. A model result on the main queue looks its id up, atomically loads the controller with `objc_loadWeakRetained`, and asks for `[controller client]` at that moment without storing it. If `dealloc` runs off the main thread, it dispatches only the session id (with table epoch) to the main queue for removal, and `objc_loadWeakRetained` returns nil immediately during the gap so a lookup never touches a freed controller. If there is no entry, the controller is gone, the client is nil or the session is not active, the result is freed.
- **Reentrancy, bounded FIFO key queue, active state, and mark tracking.** Only an active session processes ordinary keys, reads context, or mutates composition state; genuinely inactive or closed sessions pass keys through with zero client calls. Because synchronous InputMethodKit calls (`setMarkedText`, `insertText`, `markedRange`, `selectedRange`, `stringFromRange`, `firstRectForCharacterRange:`, `attributesForCharacterIndex:`) pump the macOS run loop, subsequent `handleEvent:` and lifecycle callbacks can arrive *inside* an open call. Effects on one controller are serialized with an in-flight counter and a fixed-capacity per-session FIFO ring buffer (`imk/key_queue.odin`, `KEY_QUEUE_CAP = 256` keys plus 16 reserved slots for lifecycle events, `MAX_DEFERRED_DRAIN_OPS = 512`, zero heap allocation):
  - When a `keyDown` arrives while `in_flight > 0`, `activating == true` (including inside `[super activateServer:]` before `entry.active` is set), or the queue is non-empty, `imp_handle_event` copies only the needed value fields (`keycode`, `mods`, UTF-8 `characters`, and canonical NFC scalar if multi-scalar) into a self-contained `Raw_Key_Event` (no retained `NSEvent` across callbacks), enqueues it in FIFO order, and returns `YES` so the raw key never goes to the application to overwrite marked text. As soon as the outer call finishes (while `in_flight` stays `1`, preventing recursion), `drain_deferred_callbacks` drains keys and lifecycle events (`commitComposition:`, `activateServer:`, `deactivateServer:`, `setValue:forTag:`, `menuAction:` mode/live/check, secure check) in exact arrival order, translating each key against the session state valid *when dequeued*.
  - Edge states: **overflow** rejects keys past `KEY_QUEUE_CAP` by returning `YES` and incrementing `key_queue_overflows` (never reordering ahead of queued keys or overwriting marked text, while reserved lifecycle slots still accept `commit`/`deactivate`/`secure`); **drain cap** (`MAX_DEFERRED_DRAIN_OPS = 512`) pauses draining cleanly without deadlocking—the next entry point appends at the tail and immediately resumes draining in FIFO order; **secure input** drops all queued keys (`queued_keys_dropped_secure`) and commits cleanly once; **closing** (`inputControllerWillClose`) marks the entry closing/closed immediately (clearing any leftover queue before committing open text, consuming mid-commit keys into `queued_keys_dropped_close` so they cannot clobber marked text, aborting further client calls, and deferring `free` until `in_flight` reaches `0`); **focus loss** (`deactivateServer:`) never passes keys through while a composition is open, events are queued, an outer composing call is active, or activation is in progress—keys arriving before focus loss compose and commit in arrival order, and queued keys draining after focus loss go through the unconsumed-key path instead of being dropped; **mode change** commits before switching so keys before the switch use the old mode and keys after use the new mode; an **unregistered controller** (`id == 0`) counts `unknown_controller_events` and passes keys through (`NO`), while `activateServer:` lazily registers a never-closed controller without resurrecting a closed one (`SESSION_ID_CLOSED`).
  - **Queued key not consumed & direct pass-through rules.** Once a key has been queued (or when an unconsumed outer key had later events arrive re-entrantly during its client calls), Konbu must not let InputMethodKit deliver the key after later drained events. Konbu handles unconsumed and pass-through keys as follows:

    | Situation / Key class | Behaviour | Why |
    |---|---|---|
    | Nothing composed, queue empty, outer call cannot start a composition (`!in_flight_can_compose && !activating`), and key would not be consumed idle (arrows, chords, function keys, idle Return/Tab/Space, or any key in Roman mode) | Pass on directly (`return false`) without queuing | Safe to let macOS deliver the native `NSEvent` immediately: no marked text can be overwritten and no queued key can be reordered behind it |
    | Outer call can start a composition (`session_handle_key` e.g. inside `read_context`, `start_check`) or activation is in progress or composition is open or queue is non-empty | Enqueue (`return true`) and drain in order | The outer call may create marked text or change active state before returning, so passing directly would reorder or clobber marked text |
    | Outer key not consumed (`return false` candidate) AND re-entrant events were queued during its client calls (non-closed, non-secure) | Apply the unconsumed-key rule below *before* draining `entry.deferred` and return `true` | Returning `false` after draining would let macOS deliver the earlier outer key after the later queued keys, reordering text or clobbering newly marked text |
    | Queued key not consumed: **Return** (no Cmd/Ctrl), plain **Tab** (unmodified), **Space** (no Cmd/Ctrl), or printable text without Cmd/Ctrl (e.g. after switching to Roman mode, or multi-scalar text) | Commit any open composition first, then deliver `"\n"`, `"\t"`, `" "`, or the exact UTF-8 text via `insertText:` (`queued_unconsumed_text`) | InputMethodKit already saw `YES`; `insertText:` preserves typed text, whitespace, and newlines in exact order after the committed composition |
    | Queued key not consumed: **arrows, Command/Control chords, Shift+Tab, Delete/Escape/Home/End/function keys, JIS mode keys** | Commit any open composition first, do not call `insertText:`, increment `queued_unconsumed_non_text` | Non-text commands cannot be faithfully expressed through `insertText:`; committing first guarantees no typed composition is lost, and counting makes the rare drop observable |
    | Queued key when **secure input** turns on | Clear all queued keys (`queued_keys_dropped_secure`), commit pre-secure composition once, never call `insertText:` for queued keys | Privacy rule (section 13): Konbu must never buffer or inject password/secure-field keystrokes |

  - **Mark tracking and `commitComposition:` safety.** Each session tracks whether the client accepted its mark (`None` / `Active` / `Unknown`) and whether this client reported the exact expected `markedRange` length during this very composition (`mark_range_verified`, reset when the composition ends or the client changes). A definitively refused initial mark discards the unbacked composition via `core/compose.abort_mark` so selected text is untouched, and a refused clear keeps internal and visible composition state aligned. In `session_commit_inner`, an `.Active` composition is dropped when `markedRange` is empty *only* if `mark_range_verified` is true (so a click-outside in `NSTextView` never duplicates text, while a client whose `markedRange` never answers properly still commits normally and never loses text).
  - **Per-callback client call cache and inline prediction overlay.** Each active callback attaches a transient `Client_Callback_Cache` to its guarded `Client` (`gc`), caching `bundleIdentifier` + `supportsProperty` for the callback and caching `markedRange` / `selectedRange` until any mutating call, `stringFromRange`, or next drained event invalidates them. User-dictionary predictions (`engine/user_dict.odin`, `engine/user_dict_file.odin`) are drawn in a transparent, click-through `gekko:overlay` (`panel/inline_predict_darwin.odin`) directly right of `{end-1, 1}` (falling back to the one-line candidate panel when text follows on the same line or no usable rect/room exists), requiring at most 1 extra client call (`firstRectForCharacterRange`) per key while visible, 0 otherwise, and 0 idle polling; client range and rect drift are verified on demand when `Tab` is pressed.
- Every callback sets a context, opens an autorelease pool, checks the main thread and copies strings before use. An unknown session passes the key through.
- `handleEvent:` translates the key into an engine action, applies the `Effect`, and returns whether the key was used. The order is fixed: insert, then marked text, then panel, then request. In live `Edit`, `imk/calm.odin` keeps keys append-only and manages the single main-queue libdispatch calm timer (`g_calm_timer`, `CALM_PAUSE_MS = 120 ms`, `CALM_MODEL_FALLBACK_MS = 80 ms`) for non-final fallback and last-segment pause updates; `set_client_marked_combined_ex` skips calling the client whenever the target marked text and selection already equal what the client holds. Unhandled function/passthrough keyDown events flush any calm-deferred text to the real current conversion before passing through.
- UTF-8 to `NSRange` conversion goes only through `core/text`.
- Surrounding text is read once at the start of a composition, never while marked text exists, by the context rule and with the exclusions of 10.4. Mozc's limit of 1,000 characters for the
  document length is not copied, because `length` itself can be expensive; konbu asks only for the two short ranges.
- **Session own-text fallback context (clients without readable document text).** When a client cannot be read — either because it does not support document access (such as many Electron apps, terminals, or excluded apps), or because it claims document access (`supportsProperty` + valid `selectedRange`/`committed_range`) while every `stringFromRange` read fails even though text must exist (cursor position `> 0` or document length `> 0` beyond selection) — `imk/session_host_context.odin` keeps the text konbu itself just confirmed-committed in the same session (trimmed to `context_range` trailing characters after any line break) as fallback left context. Real document context always wins whenever a read succeeds or the client is genuinely empty at the cursor (discarding the fallback buffer). The fallback buffer is dropped immediately on focus change, client change, the 60 s privacy timeout, any key passing through to the application that can move the cursor or change text (arrows, Return, Tab, Delete/Backspace, shortcuts, or Roman mode), secure input, and `context: false`, and is corrected (removing the restored suffix) when an undo occurs.
- **Input mode synchronization (macOS ↔ session).** Choosing `Mode_Japanese`, `Mode_Kana`, or `Mode_Roman` in Konbu's menu commits any active composition once, updates the session mode immediately (so the session follows even if the client does not answer `selectInputMode:` or never calls `setValue:forTag:client:` back), and notifies macOS through `Client.select_input_mode` (`[client selectInputMode:]` guarded in `imk/client_call.m`; skipped under secure input) with no double commit and no feedback loop. A controller created or activated without a prior `setValue:forTag:client:` or menu selection (e.g., after process restart while Konbu kana is selected) adopts the currently selected input source when it is one of Konbu's three (`dev.tacogips.inputmethod.konbu.{Japanese,Kana,Roman}`), queried behind an injectable `Session_Table.current_input_source` hook (`TISCopyCurrentKeyboardInputSource` in production, `nil` in tests so tests never read or change real input sources; skipped under secure input and once an explicit mode is set); a later `setValue:forTag:client:` always wins. The checkmark in Konbu's menu reflects each session's active `input_mode`.
- `client` calls are behind a table of procedures (`Client`), so the same code runs against a **fake client**: a text buffer in Odin with switches for
  "no document access", "ignores replacement ranges", "returns a shorter range", "raises an exception past the end", "leaves `actualRange` unwritten", "splits a surrogate pair", "changes text between calls", and "InputMethodKit range reporting (`imk_range_mode`, shifted `markedRange` + full-mark `selectedRange` only when `setMarkedText` is given a `replacementRange`, retaining the offset until `insertText` or an empty mark, with zero offset when starting a normal composition without `replacementRange` even over a selection)".
  `imk/client_call.m` `konbu_client_first_rect` adjusts raw InputMethodKit `markedRange` by the active composition's offset so `attributesForCharacterIndex:lineHeightRectangle:` and `firstRectForCharacterRange:` anchor the candidate panel below the focused segment after undo as well. InputMethodKit delivers the rectangle of `firstRectForCharacterRange:` raised by its own height (measured on macOS 27 with NSTextView; other clients not measured), so the call subtracts the height.
  The fake client is this table and not an Objective-C object: the framework refuses unknown client objects (section 1), so the self-test creates its controllers with server and client `nil`.
- `Info.plist` as in research 8, bundle identifier `dev.tacogips.inputmethod.konbu`, three input modes (`Japanese` romaji, `Kana` direct JIS kana, and `Roman`), `LSUIElement`, and `CFBundleLocalizations` (`en`, `ja`). Localized `InfoPlist.strings` under `Contents/Resources/{en,ja}.lproj/` give readable mode names in System Settings and the input menu (`Konbu`, `Konbu Kana`, `Konbu Roman` in English; `Konbu romaji`, `Konbu kana`, `Konbu alphanumeric` in Japanese).
- **Automatic background model download (`imk/auto_download.odin`, `imk/auto_download_darwin.odin`)**: Configured only in production `IMKServer` mode (never during `--register`, `setup`, `--self-test`, `--server-check`, evaluation, or tests) and evaluated lazily starting at the first `activateServer:`. When the chosen model is not `"none"`, `auto_download_model` is `true`, `konbu.weights` is absent, no `.user_deleted` marker exists, no other process holds `models/.download.lock`, `NWPathMonitor` reports a satisfied non-expensive non-constrained path, and `statvfs` reports at least 2 GiB free, `imk` spawns bundled `konbu-model fetch <model> --dir ... --manifest ... --progress` directly via `posix_spawn` (never via a shell) and watches stdout/exit on the main dispatch queue. Failures back off 1 min, 5 min, 30 min, then 24 h; switching to an expensive/constrained network mid-download terminates the child cleanly (`SIGTERM`, leaving no staging garbage). The input menu shows live progress (`モデル: genmai-90M ダウンロード中 43%`), network/disk wait, or concise failure reason without notifications or focus-stealing windows; once `konbu.weights` appears, the existing settings/weights watcher reloads it without restart.
- **CLI, `konbu setup`, symlink resolution, and dev/release bundle identity (`app/konbu/cli.odin`, `setup.odin`, `setup_darwin.odin`, the package `setup`, `scripts/bundle.py`)**: `_NSGetExecutablePath` + `realpath` resolves symlinks (such as Homebrew's `/opt/homebrew/bin/konbu` → `Konbu.app/Contents/MacOS/konbu`) so `resolve_bundle_file`, `NSBundle`, `resolved_connection_name`, `resolved_bundle_id`, and `imk.run_imk_server` locate the real bundle. `konbu setup [--romaji] [--kana] [--no-model]` reports when LaunchServices resolves `dev.tacogips.inputmethod.konbu` to another copy than its own bundle, checks that the installed `Konbu.app` is running and starts it with `/usr/bin/open` when it is not (naming the macOS first-start *"downloaded from the internet"* dialog, never stripping quarantine or automating the dialog), registers the bundle, requests enabling the parent input method and requested modes with `TISEnableInputSource` (never calling `TISDisableInputSource` or `TISSelectInputSource`, and never reporting input-menu success solely because `TISEnableInputSource` returned `0`), downloads the chosen model in the foreground via `konbu-model --progress`, is safe to repeat, always tells the user to add (or remove with `−` and add again with `＋`) Konbu in **System Settings → Keyboard → Text Input → Input Sources** and to restart apps that were open during a reinstall (opening the Keyboard pane behind a replaceable `Setup_Ops` hook when attached to a TTY), and exits `1` if macOS refuses to start, register, list, or enable a source. `app/bundle/Info.plist` keeps the released `0.1.1` (`d3c6ce3`) mode keys after real-system confirmation that removing and re-adding the source in System Settings restores it to the menu. `konbu settings [--setup]` starts `konbu-ui` of the same bundle, on the setup page with `--setup` or if something is missing, otherwise on the **設定** page. `konbu --help` and `konbu --version` exit `0`; unknown arguments or a no-argument invocation from a terminal / non-`launchd` parent exit `2` without starting a second `IMKServer`.
- `mise run bundle` (`scripts/bundle.py build`) builds `bin/Konbu.app` with a separate development identity (`dev.tacogips.inputmethod.konbu.dev`, `.dev.{Japanese,Kana,Roman}`, `dev.tacogips.inputmethod.konbu.dev_Connection`) so build-lane copies never collide with the installed app in LaunchServices, and `scripts/bundle.py check` unregisters development bundles via `lsregister -u` when done. Only `mise run bundle:release` (`scripts/bundle.py build --release`) and `scripts/release_cask.sh` (which verifies the released bundle ID, mode IDs, and connection name and unregisters/cleans build copies on exit) use the released identity.
  `mise run bundle:check` verifies `Info.plist`, localized `InfoPlist.strings` for all three modes, signature and identifier, linked libraries (system only), notices, that the class answers all selectors, runs `konbu --self-test` (which drives a real controller object against the fake client in process, including real-model settling and in-process model reload/memory release when weights are present), runs `konbu --server-check`, runs symlinked CLI checks, and runs `konbu-ui --smoke`. It registers nothing.

## 13. Privacy

- Under secure input (`IsSecureEventInputEnabled`, main thread, checked before every key including Tab and function keys, before the menu, a mode change, and activation) konbu commits any open composition once, scrubs its transient buffers, passes keys through, makes no further marks, reads no context and makes no request.
- Text stays in memory. No learning, no history, no network, no log of text. Diagnostics contain counts, times and error codes.
- The last commit for undo, any fallback own-text left context, and the surrounding context (including while a composition stays open) are cleared at focus change and after 60 s via a main-queue timer even without a further key; an older commit's timer generation never clears a newer commit or context.
- The only network access is fetching pinned model files from Hugging Face (either via `konbu setup`, automatic background download on first use when `auto_download_model` is `true`, or manually from Settings). Only the model files' URLs are requested; nothing about the user, typed text, or Mac is sent.

## 14. Errors

| Failure | Behaviour |
|---|---|
| Dictionary missing or bad header | Kana input works, everything commits as kana, the menu names the problem |
| Model missing, wrong hash, wrong format | Dictionary only; the menu names it |
| Score `Failed`, `Cancelled`, `Deadline`, stale | The display stays as it is, or shows the held round 1 (5.3); three `Failed` switch the model off |
| Metal device or pipeline missing | CPU path of the same adapter |
| A client call raises an exception | Caught in `client_call.m`; treated as "no text" (10.4). For insertions, guarded pre/post inspection classifies `.Failed` (pre-mutation, kept staged for same-client retry), `.Confirmed` (post-mutation verified by exact read-back), or `.Unknown` (never retried blindly, no undo); composition text is kept and nothing is written into another client or under secure input |
| Model changed while a request runs | The request is cancelled, the display stays, the new model loads on the worker (9.1) |
| Out of memory while building a lattice or job | No fixed buffer grows in the key path; a failed job allocation means no request |
| Reading recovery finds nothing | 「修正候補はありません」（確認した区間数付き） |
| Client call returns nothing | Treated as "not supported" for that session |
| `path_ok` false | The reading is shown; a counter appears in the self-test and evaluation, where it must be 0 |

## 15. Coverage of core logic: `mise run coverage`

### 15.1 What is checked

`python -B scripts/coverage.py` uses the Odin tool `tools/odin_scan`, which parses with `core:odin/parser`. **Scope**: every directory below `core/`,
found by listing, and every procedure there, private ones included. Test files are excluded. File-scope `when` and nested procedures are errors, because they
could hide code. `coverage/map.json` maps each procedure `package.name` to one or both of

- `{"lean": ["Lattice.path_ok_sound"], "no_fault": {"theorem": "Lattice.path_ok_ok", "witness": "Lattice.path_ok_ok_witness"}, "proof": "proofs/LatticeProofs.lean"}`
- `{"quint": ["do_erase"], "spec": "specs/compose_spec.qnt"}`

or to `{"exempt": "reason", "test": "package.test_name"}`. `witness` is left out when the theorem has no preconditions. The command runs these steps and writes `.raven/coverage/report.json`:

1. **Enumerate and compare.** `core/` is walked recursively: nested core packages, loose production files directly in `core/`, empty package directories and an empty procedure inventory all fail, and the inventoried core files are cross-checked against `odin_scan stats`. A procedure without an entry, or an entry without a procedure, fails. Adding a core procedure therefore fails until it is mapped.
2. **Freshness.** `raven-ir check-lean` or `check-quint --fragment=advanced` on each core package; the checked-in text must be the current extraction.
3. **Lean.** `raven-lean olean` compiles every proof file and its imports into an **empty** `.raven/coverage/olean`, with warnings as errors and the axiom audit (no `sorry`, no axiom, no
   code-replacing attribute). Compiled `.olean` artifacts of a completed successful build are stored by content hash in `.raven/coverage/check_cache` (keyed on the proof file, all transitive local imports, options, and versions/hashes of `lean`, `raven-lean`, and the audit scripts) and reused only when every input matches and every stored blob passes SHA-256 verification. A generated Lean file then imports all modules on every run, audits every non-toolchain module and declaration for axioms, `sorry`, `unsafe`, and code-replacing attributes, checks that every proof module declares at least one theorem, checks each mapped theorem (existence, theorem kind, that its **statement**, not its proof, contains the extracted constant of that procedure, and that its elaborated statement is not definitionally reflexive or tautological when the extracted procedure is treated as opaque), and records declaration line ranges and per-procedure functional-theorem dependency cones.
4. **Obligations.** A Lean-mapped procedure `P` needs a `no_fault` theorem if its extraction contains the definition `P_no_fault`. The list from `raven-ir obligations` must be a subset of these procedures, as a cross-check.
   The same generated file checks each such theorem on its elaborated type, with the binders opened:
   - the conclusion is `P_no_fault x1 ... xn`, and the arguments are **distinct bound variables**, so the theorem is not about special values;
   - no hypothesis reaches, also through its own definitions, a constant that can fault and that `P` uses: `P` itself, its loops, its callees and the checked primitives. This rejects
     `f x = .ok y → ...` and every hidden form of it. `path_ok` as a precondition of `path_cost` is allowed, since `path_cost` does not call it;
   - if there are hypotheses, the type of `witness` equals the existential closure of exactly these hypotheses, so they are not contradictory.

   The report prints the hypotheses of every no-fault theorem, because whether the shell establishes them is a question for the reviewer. The table in 5.4 gives the answer for each.
5. **Quint.** Every spec is type-checked, its `safe` invariant (which includes `no_fault`) is verified over all reachable states by Veil through `raven verify` (configured in `raven.json` and kept in lockstep with `coverage/map.json`), and each declared witness must be violated (`raven quint refute`). When Veil gives no verdict on a future invariant, `scripts/coverage.py` accepts a recorded bounded Java (Apalache) fallback (`scripts/bounded_fallback.py`) only with matching native no-verdict evidence and intact logs; Java is never started automatically. **Fault probe**: for each mapped procedure the tool puts a certain overflow at its start in a copy, extracts it, and refutes `safe`. A spec that forgot to include faults, or never calls the procedure, fails here. This is what covers the obligations of Quint-mapped procedures. Witnesses (via `raven verify`) and fault probes count only with positive evidence that the named invariant was violated (a tool crash, timeout or start failure fails the run).
6. **Replay.** `raven-quint simulate` writes traces with fixed seeds. The command builds the runner in `replay/<name>` itself with `odin build` and the flags of `scripts/odin_flags.py`, except that the collection `konbu` points to
   `.raven/coverage/src`, an instrumented copy: `odin_scan` adds a counter at each procedure and case and wraps each `if` and loop condition, so both outcomes are counted. The runner drives the compiled core package and compares every state field and result.
   The typed trace decoders are generated by `raven-quint codegen`, and `check-codegen` verifies that they are current.
7. **Mutants.** For each mapped procedure the tool makes up to 3 mutants, chosen by a hash of name and operator from: `<`/`<=`, `==`/`!=`, `+`/`-`, `&&`/`||`, a negated
   condition, a constant ± 1, a dropped assignment, a changed enum value. A mutant counts only if it compiles and extracts. It is **killed** only with positive evidence: a genuine Lean proof error diagnostic in the unchanged proof files (with per-procedure credit requiring at least one mutant that breaks a declaration in the transitive dependency cone of that procedure's mapped functional theorems, not only an unrelated `no_fault` proof) or an identified invariant violation on the re-extracted Quint model (simulation or Veil counterexample). Signals, timeouts, missing tools, infrastructure errors and diagnostic-free exits fail the run and are never cached. A replay difference does not count as a kill, because the model is
   extracted from the same code and would differ for any change.

Step 7 and step 3's elaborated reflexivity check ensure an empty mapping cannot pass even when a separate `no_fault` proof kills mutants. A no-fault theorem does not count as the mapping of a procedure: `lean` must name at least
one theorem that is not listed under `no_fault`. `raven verify` reuses extractions, Lean proofs, Quint typechecks, exhaustive Veil checks, witnesses, and replay codegen checks from Raven's content-addressed store when their inputs match. Beside that store, `scripts/coverage.py` caches compiled Lean `.olean` builds in `.raven/coverage/check_cache`, passing Quint fault probes in `.raven/coverage/probe_cache.json`, and mutant verdicts in `.raven/coverage/mutant_cache.json` (`schema_version = 2`), all keyed by full inputs (source, proof/spec, module/options, functional dependency cone, and tool versions). Enumeration, `CheckAll.lean` axiom/sorry/theorem/obligation audits, and branch-instrumented replay always run. The report records per-phase timings and, for each check, whether it ran or was reused and when it ran (`ran_at`). `--no-cache` disables all caches (passing `--fresh` to `raven verify`) and repeats everything, and is used in the last slice (`mise run coverage:full`).

**Tool settings**, all tested in the probes of section 1. `raven verify` (configured by `raven.json`) runs extractions, Lean proofs, Quint models, exhaustive Veil checks, witnesses, vector checks, and plain replays with content-addressed reuse. `scripts/coverage.py` consumes those results, keeps Lean `.olean`s and `CheckAll.lean` theorem/obligation/axiom audits, fault probes, branch-instrumented replay, and mutants (running in parallel within Raven's shared verification slots and reusing precompiled unchanged Lean `.olean`s). `scripts/raven-setup.py` maintains only the `quint-odin` link; root `ir` and `lean-odin/*` links are no longer needed and are removed automatically.

### 15.2 Thresholds, in `coverage/thresholds.json`

| Measure | Threshold | Why |
|---|---:|---|
| Core procedures with an entry | 100 % | The purpose of the command |
| Core procedures mapped to a theorem or action (not exempt) | ≥ 90 % | Leaves room for a few trivial accessors, but not for a hard algorithm |
| Mapped items that exist and passed in this run | 100 % | A failed proof is not coverage |
| Mapped procedures with at least one killed mutant | 100 % | Rejects empty statements for each procedure |
| Mutants killed, overall | ≥ 80 % | Some mutants are equivalent. A survivor may be listed as equivalent with a reason; at most 10 % of all mutants |
| Procedures that can fault and are covered by step 4 (Lean) or the fault probe of step 5 (Quint) | ≥ 95 % | Overflow and index faults are the difference between checked model and compiled code. The report names every procedure in the remainder |
| Model actions reached by replayed traces | 100 % | An action that never runs tests nothing |
| Branch outcomes of Quint-mapped procedures reached by replay | ≥ 95 % | Defensive branches may be unreachable; each missed one is printed |

The report also prints, without a threshold, the share of core lines in all product lines and the ten largest procedures outside `core/`. A high figure
for a small core is thus visible, and reviewers can ask for logic to be moved. An exemption needs a reason of at least 40 characters and a named test that ran. Thresholds may rise, never fall; a change to that file is a review topic.

`tests/coverage_negative.py`, part of `mise run test`, proves that the command fails for: an unmapped new procedure, a stale entry, a missing theorem, a theorem about another
procedure, `f x = f x`, `sorry`, an edited extraction, an unreached action, an exemption without a test, a violated invariant, a procedure that can fault without a `no_fault` entry, a `no_fault` theorem that assumes success (`f x = .ok y → ...`),
the same assumption hidden in a definition, a `no_fault` theorem with contradictory hypotheses, one about constant arguments, and a `safe` without `no_fault`. For the obligation cases the test sets the threshold to 100 %, because its package has only one or two
procedures. Each case checks the message, not only the exit status.

### 15.3 What it does not say

Raven's translators, the Odin compiler, Lean, Quint, Veil (and Apalache when a recorded bounded fallback is used) are trusted. So is the small checker of steps 3 and 4. Veil checks all reachable states of the finite-state check models; any recorded Apalache fallback covers only the chosen inputs up to its bounded depth. That the shell establishes the preconditions of the no-fault theorems is checked by `konbu-dict verify`, limits and tests, not by proof. Replay samples executions. The shell packages,
inference, Objective-C calls and drawing are covered by ordinary tests: the fake client, conformance, parity, pixel tests and sanitizers.

### 15.4 Tie between production and proof, by rule

| Rule | Package | Proof or model | Tie |
|---|---|---|---|
| Reading preserved, best path, constraints | `core/lattice`, `core/segs`, `core/rank`, `core/verify` | Theorems of 5.4 | Extraction; `path_ok` and `verify_reading` also run in the product |
| Dictionary lookup | `core/dict` | `Dict.*` | Extraction; `konbu-dict verify` checks the preconditions |
| Romaji, JIS kana lookup, voicing | `core/kana` | `Kana.*` | Extraction; all 323 Mozc romaji rules exhaustively checked by `verify_romaji_table`; JIS table compared against `mac-kana.tsv` |
| Offsets | `core/text` | `Text.*` | Extraction |
| No text lost, live rules, undo | `core/compose` | `specs/compose_spec.qnt` | Extraction and native replay; the fake client checks the final document |
| Latest request only | `core/request` | `specs/request_spec.qnt` | Extraction and native replay; thread sanitizer on `worker` |
| Safe replacement | `core/fix`, `core/text` | `specs/fix_spec.qnt`, `Text.shift_range_disjoint` | Extraction and native replay; the fake client checks the final document |

## 16. Evaluation

`mise run eval` builds with `-o:speed` and runs two programs across three parts: `konbu-eval` for engine-path conversion quality, model ranking, and range checks; `konbu --self-test --bench` (`eval:keys`) for controller key latency, the blocked model, and process memory; and `konbu --self-test --eval-app` (`eval:app`) which drives every row of `mozc.tsv`, `context.tsv`, `long.tsv`, and `english.tsv` (also runnable standalone via `konbu --self-test --eval-english`) through the real app path (`KonbuInputController` + worker thread + real `genmai-90M`) and compares settled outputs row by row against `engine.rank_two_round` / `engine.convert_and_rank`, listing and explaining every difference while enforcing the same `eval/` gates on the app path and checking that context-aware English selection introduces 0 wrong switches to English across `mozc`, `context`, `long`, and `typing`, plus measuring natural-pace calm live conversion (90 ms key spacing, `CALM_PAUSE_MS = 120 ms`, also runnable standalone via `konbu --self-test --eval-calm`) to gate 0 second non-pause changes within a key and `≤ 2.5` rewrites of already-shown text per 10 keys. Each writes a part, and the task merges them into `.raven/eval/report.json` and a summary. `cmd/konbu-eval` therefore does not need `imk`. The sets are in `eval/`:

| File | Content |
|---|---|
| `mozc.tsv` | The 307 `Conversion Expected` rows of Mozc's `evaluation.tsv`, BSD-3-Clause, with notice |
| `context.tsv` | 270 cases (135 pairs) written for konbu as **pairs**: the same reading in two contexts with two different answers (including 20 pairs with disambiguating text beyond 40 characters and across sentence boundaries on the same line). A converter that ignores context gets at most half. 90 cases need the right context |
| `english.tsv` | 50 cases written for konbu (Japanese vs English for ambiguous words such as `you`, `make`, `name`, `mouse`, `data`, `time`) evaluated through the app path with both sides, left context only, and without context |
| `names.tsv`, `mixed.tsv`, `short.tsv` | Names; digits, Latin and symbols; particles and short input |
| `correct.tsv`, `planted.tsv` | 136 correct sentences for false alarms and 116 sentences with 1–3 planted homophone errors and their positions (including 16 multi-sentence single-line rows beyond 40 characters in each file) |
| `typing.tsv` | Romaji sequences with expected final text, for live conversion |

Every set is split into `tune` and `test` by a hash of the row; pairs stay together. Constants are tuned on `tune` only, and the report shows both. A Mozc baseline is optional: if the owner has a separately
built converter, `--baseline FILE` compares its output. AJIMEE-Bench is used only after its licence is read.

**Gate** fails the command. **Target** is reported as met or missed. Gates are values that existing measurements support; a missed target is reported, not hidden. Only the owner changes a target.

| Measure | Gate | Target |
|---|---:|---:|
| Results whose reading differs from the input; changed protected spans; `path_ok` failures | 0 | 0 |
| Mozc rows, dictionary only | ≥ 70 % | ≥ 73 % |
| Mozc rows, default model | ≥ 79 % | ≥ 82 % |
| Correct dictionary results broken by the default model | reported | ≤ 3 % |
| Context pairs (`test`), default model | ≥ 60 % and ≥ 15 points above dictionary only | ≥ 70 % and ≥ 25 points |
| Mozc rows, second model | ≥ 85 % | ≥ 87 % |
| Live: displayed characters changed later, outside the last segment | ≤ 10 % | ≤ 5 % |
| Calm live (`--eval-app`, 90 ms key spacing, `CALM_PAUSE_MS = 120 ms`, real controller + worker + `genmai-90M`): second non-pause changes within one key | 0 | 0 |
| Calm live (`--eval-app`, 90 ms key spacing, `CALM_PAUSE_MS = 120 ms`): rewrites of already-shown text per 10 keys (last segment included) | ≤ 2.5 | ≤ 2.0 |
| Check: false alarms per 1,000 correct characters | ≤ 2 | ≤ 1 |
| Automatic corrections of correct text | 0 | 0 |
| Planted errors suggested | ≥ 40 % | ≥ 60 % |
| Engine per key, p50 / p99 | ≤ 0.5 ms / reported | ≤ 0.1 ms / ≤ 1 ms |
| Key event in the fake client, p99 | ≤ 16 ms | ≤ 8 ms |
| Default model request, p50 / p95 | ≤ 20 ms / reported | ≤ 8 ms / ≤ 25 ms |
| Key event while a model request never returns (300 keys, against the same keys without a model, alternating runs) | p99 ≤ 16 ms, and p50 at most the larger of 1.25 times and 0.5 ms more than without a model | p99 ≤ 8 ms |
| Keys finished while the adapter is blocked | all 300; the adapter is released only after the last key returned | same |
| Requests finished before their deadline at 120 ms key spacing, each model | reported | ≥ 95 % |
| Live and classic mode give the same first result on `context.tsv` when the model result is awaited | all rows | same |
| Check of 2,000 characters, default model | reported | ≤ 5 s |
| Dictionary file; open | ≤ 80 MB; reported | same; ≤ 5 ms |
| Footprint without / with the default model | ≤ 60 MB / ≤ 160 MB | ≤ 40 MB / ≤ 110 MB |
| Resident size (RSS) without / with the default model | reported | – |

**Footprint** is `ri_phys_footprint` from `proc_pid_rusage`: private and compressed memory, the value macOS charges to a process. Unmodified pages of mapped files are not in it, but they are in the resident size
(`ri_resident_size`), which can reach about 170 MB more for the dictionary (75 MB) and the weights (92 MB). Both are printed. They are read after 1,000 keys.

The gates for the context pairs, live stability, the check and the footprint have no direct earlier measurement; they are the lowest values at which the feature would be worth shipping. If a gate
turns out to be unreachable, the slice reports the measurement and the owner decides. The gate is not lowered to pass. Latency gates are p50 or generous because the machine is shared; the report records the load average, and targets
are judged on a run with a load below 2.

Evaluation evidence rules (enforced by `cmd/konbu-eval` and `engine`):

- **Strict canonical corpora**: every TSV loader rejects malformed non-comment rows (missing/extra tabs or empty columns), empty sets, and canonical row-count mismatches (`mozc` 307, `names` 30, `mixed` 24, `short` 30, `typing` 50, `context` 270, `correct` 136, `planted` 116) with filename and line number before evaluating or writing a report. Small experimental runs require `--experimental`, which still rejects malformed or empty files and tags the report `"dataset_mode": "experimental"`.
- **Top-1 optimality certificate**: every returned candidate retains its own lattice path. Full and incremental evaluations verify `verify_top1_certificate`: non-fallback, dual feasibility (`lattice.feasible`), path tiling (`lattice.path_ok`), exact surface reconstruction from path bytes, exact path cost via `lattice.path_cost`, equality with `cand.cost`, and equality with the forward lower bound (`last_best_cost`), explicitly distinguishing reading fallback from a certified optimum.
- **Round-2 continuation diagnostics**: `convert_with_prefix` returns continuation `path_ok_failures` alongside candidates; `rank_two_round` and `session_score_sync` keep the safe first-round result and propagate each failed check once into the zero-failure gate (and prefix differential evaluation counts both `r_inc.path_ok_failures` and `r_ful.path_ok_failures`).
- **Per-request and whole-ranking timing**: `Two_Round_Result` records each dispatched `adapter.score` call with round (`1`/`2`), wall-clock duration, and effective outcome status. Design 16 request limits apply to individual requests, whole-ranking operation latency is reported alongside with its own `<= 20 ms` gate, and dispatched round-2 deadlines (`round2_deadline`) and failures (`round2_failed`) are reported separately from pre-dispatch budget exhaustion (`round2_dropped_time`).
- **Live/classic model equivalence**: a row of `context.tsv` counts as matched only when both live and classic sessions finish without key, Space, or scoring errors and the model successfully scores and `core/compose` accepts the final generation on both sides.

## 17. Tests

`mise run test` needs no download and no model: package checks (driven from one package list in `scripts/packages.json`, deriving core sibling bans from `core/` and rejecting unlisted packages), safety checks, unit tests of all packages built in groups with fatal bad memory and group-coverage enforcement, a small synthetic dictionary and tiny weights, conformance on them, the fake-client
scenarios, worker tests under both sanitizers, the coordinate tests, and `tests/coverage_negative.py` (including tool-failure cases for witnesses and fault probes, with forced-uncached cases isolated to their own cache file). `eval:dict`, `eval:typing`, `eval:context` and `eval:check` share one atomic release build (`build:eval`). Raven's own suites (`stage2`, `stage3`, `negative`) test Raven and belong to the submodule; they go with the template samples.

Commands that need local data, models or a bundle are slice checks: `data:fetch`, `dict:build`, `eval` with its parts `eval:dict`, `eval:typing`, `eval:context`, `eval:keys` (the controller benchmark), `eval:app` (the real app-path parity & latency check), `eval:long`, `eval:check` and `eval:second`, `model:fetch`, `model:parity`, `model:conformance`, `model:bench`, `bundle`, `bundle:check`, `verify:gekko`, `verify:ui`, `soak` and `coverage:full`
(coverage with `--no-cache`). `dict:build` runs `data:fetch` first. The model commands take a model name or `all`; the default is the default model.
`verify:gekko` runs the checks of the changed gekko packages with konbu's toolchain and flags. gekko's own `mise run check` needs its nested Raven submodule and a trusted configuration, which this checkout does not
have; the owner runs it before publishing gekko changes, and `gekko-changes.md` says so.

## 18. Installation and removal

Only the owner runs these commands. They are documented in `docs/install.md`. No task or test runs them.

- **Install**: `brew install --cask tacogips/tap/konbu && konbu setup` for the signed release, or for a local build `mise run bundle`, `mkdir -p ~/Library/Input\ Methods && cp -R bin/Konbu.app ~/Library/Input\ Methods/`, and `~/Library/Input\ Methods/Konbu.app/Contents/MacOS/konbu setup` (or register and add Konbu by hand in System Settings → Keyboard → Text Input → Input Sources). If `konbu setup` is skipped, the chosen model still downloads automatically on first use unless disabled in Settings.
- **Update**: remove the old bundle, copy the new one, log out and in.
- **Remove**: remove the input source in System Settings, log out and in, `rm -r ~/Library/Input\ Methods/Konbu.app`, and `rm -r ~/Library/Application\ Support/konbu` for settings and models.
- **Manual test sheet**, `docs/manual-check.md`: TextEdit, Safari, Terminal, a password field, a full-screen window, a second display, Word if present. These points cannot be verified without installation and stay marked as unverified until the owner reports.

Notices for Mozc, IPAdic, ICOT and the Okinawa dictionary are in `Resources/licenses/`. Model licences are shown before a download.

## 19. Requirements and open points

| Requirement | Sections | Slices |
|---|---|---|
| R1 | 4, 5, 12 | S02, S03, S04, S05, S13 |
| R2 | 6, 8, 10.4, 16 | S07, S08, S12, S13 |
| R3 | 6, 8, 16 | S08, S13 |
| R4 | 7 | S04, S05, S06, S08, S13 |
| R5 | 10 | S10, S11, S13 |
| R6 | 2, 9, 16 | S02, S03, S04, S05, S08, S09, S13 |
| R7 | 8 | S07, S08, S09, S11, S12, S13 |
| R8 | 11 | S06, S10, S11, S13 |
| R9 | 15 | S01, S02, S03, S04, S10, S13 (and every slice that adds core code) |
| R10 | 16 | S03, S08, S10, S12, S13 |

Open, and not hidden by this design:

- Behaviour in real applications, including ad-hoc signing and the run-time class under a real `IMKServer`, was partially exercised on macOS 27 in an `NSTextView` test window (2026-12-30 23:10, build after `U4`: Romaji and Kana live conversion, one Return from the list, `Control+Backspace` undo at start/middle/twice/after list choice/followed by typing/`Escape` twice/voiced kana, range check across a line break, and `a` on a notice); Safari, Terminal, full-screen, a second display, secure fields, and the input menu remain unverified (`docs/manual-check.md`).
- The default model (`genmai-90M`) and opt-in model (`genmai-310M`) are licensed under CC BY-SA 4.0 (with full licence text and base-model attributions bundled in `Resources/licenses/MODELS.md` and `CC-BY-SA-4.0.txt`). Models are never bundled in `Konbu.app`; the user downloads them explicitly from Settings.
- The model gain is modest in the data so far, and the context evidence is 18 cases. The pairs in `context.tsv` are the first real test of R3.
- Recovered readings are guesses. That limits how many planted errors can be found.
- `mitsume-v1` was not measured. It is a candidate for a third adapter and is not planned.

## 20. Review findings and resolutions

Review of 2026-12-27, [reviews/design-review.md](reviews/design-review.md). All eleven findings were checked and accepted.

| Finding | Checked | Resolution |
|---|---|---|
| F1 `lean-odin/` deleted | `AUDIT` in `vendor/raven/cli/lean.odin`, the links in `scripts/raven-setup.py` | Only the sample `lean-odin/lean.odin` is removed. The directory and all links into Raven stay (15.1, S01) |
| F2 obligation threshold not enforced | Prototype with one good and seven bad theorems | New step 4 with a check of the theorem's shape, `no_fault` and `witness` in the map, a fault probe for Quint, a table of no-fault theorems and six more negative tests (5.4, 15.1, 15.2, S01) |
| F3 weight precision; unlinking | Parameter counts of research 4.1 against the file size | Separate `f16` and `f32` matrix sections, each mapped by one backend without a copy. The CPU path is always linked; only a losing Metal package is not (4.3, 8.6, S07, S09) |
| F4 batches and second round | Transitions of 7.1, 9.1 and 10.3 traced by hand | Check: batches one at a time and progress by sentence in `core/fix`, with their own deadlines. Rank: round 1 is held, one display change, fallback to round 1 (5.3, 7.1, 9.2, 10.2, 10.3, S04, S08, S10) |
| F5 `actualRange`, exceptions, exclusions | SDK header, Mozc source, exception probe | Exact rule and context rule; `client_call.m` catches exceptions; the exclusion list sits inside the only `selectedRange` call (8.7, 10.4, 12, S05, S08) |
| F6 classic mode without the model | Transitions of 7.1 | Requests run in both modes; new mode `Convert`; the open list stays frozen (7.1, 7.3, S04, S08) |
| F7 controller init, model change, start | Controller probe; the framework refuses fake client objects | `initWithServer:delegate:client:` and `dealloc` with `super`, session table, `reload` and `opened` in `core/request`, worker start at the first `activateServer:` (9.1, 9.2, 12, S01, S05, S08, S12) |
| F8 Raven command details | The whole chain was run | Exact commands and settings (15.1, S01) |
| F9 evaluation gates | – | Numeric gate and a deterministic check for the blocked model, bench mode in `app/konbu`, footprint defined as `ri_phys_footprint` (3, 16, S08, S13) |
| F10 tokenizer files, converter | `api.json`, `conversion/rwkv.py` | `konbu-model` reads both formats and writes one compiled table; Python reference for nagamochi (8.4, 8.8, S07, S12) |
| F11 loose ends | `single_kanji/README.md` was read | No Lean lemmas are planned for the Quint packages, so `ComposeProofs.lean` is gone; candidate choice in `konbu-ui`; reaping without waiting; coordinate conversion with tests (3, 11.1, 11.2, S04, S06, S11) |

Found while checking, and not in the review: a common deadline of 60 ms would have dropped most results of the second model, so the deadline belongs to the adapter (8.2).

## 21. Own-choice preference (`core/choice`, `engine/choice_store.odin`, `engine/own_choice.odin`, `imk/choice_host.odin`)

- **Core rule (`core/choice` + `proofs/ChoiceProofs.lean`)**: `core/rank` and all model scores are untouched. `core/choice` holds the Lean-verified gap/shift thresholds, candidate pickers (with and without a model), weight updates (`1..16`, `+4` boost, `/2` rival decay), saturating `28`-bit clock packing (`stamp = clock >> 4`), and deterministic eviction (`min` of `(aged_weight, stamp, fp)` capped at `2,048` entries).
- **Entry points & isolation**: Applied on the main thread inside `engine/own_choice.odin` at `apply_pending_model_to_display` (with model), `prepare_conversion` (without model), `open_current_list` (Space list), and `apply_word_scores` (WORD_ROUND, scaling `lp500` differences by `10` to match the `5,000/nat` `core/choice` gap scale). `correct/` and `imk/fix_host.odin` are forbidden from importing `core/choice` and never touch the record.
- **Storage & privacy**: Keyed 64-bit SipHash-2-4 fingerprints of reduced `(reading, surface)` pairs live in a parallel-array `Choice_Record` (`24,584 B`, keeping 64 sessions + queue at `99,848 B` and with a waiting exchange at `124,432 B < 128 KiB`). Persistence (`KOC1` format, `<= 24,600 B`, mode `0600`, `O_NOFOLLOW` + own-uid reads, atomic temp + `fsync` + `rename`) runs only via `imk/choice_host.odin` on activation, the 60 s privacy timer (`darwin_privacy_timer_cb` -> `session_privacy_timer_tick`), deactivate, and destroy — never inside key handling. Load, setting changes, deletion, and foreign-key adoption use a single deferred exchange that waits until all sessions have no open composition. See [../docs/learning.md](../docs/learning.md) for threshold tables and measured results.

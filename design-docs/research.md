# konbu research

Research for the basic design in [basic-design.md](basic-design.md). Requirements are in
[requirements.md](requirements.md). Date: 2026-12-27.

Every number marked *measured* was produced on this machine by a command whose log is named.
Numbers taken from a model card or a document are marked *claimed*. Things that were not
run are marked *not measured*.

## 1. Conditions of the measurements

| Item | Value |
|---|---|
| Machine | Apple M6, 2 performance + 4 efficiency cores, 32 GB, 12-core GPU |
| OS | macOS 27.0 (26A425) |
| GPU families reported by the device | Apple7–Apple10, Mac2, Metal3, Metal4 all `true`; unified memory |
| Odin | dev-2026-12-nightly:709b1cf, benchmarks built with `-o:speed` |
| Load | **The machine was busy with other owners' jobs during all runs** (load average 8–11 on 6 cores). All latencies are therefore pessimistic and noisy. p50 values are usable, p90 and above contain scheduling noise. |

Logs and throwaway sources are under `.raven/experiments/` (this directory expires; the numbers
needed for the design are copied into this document):

| Path | Content |
|---|---|
| `lattice/probe.odin`, `logs/lattice-probe.log` | Odin lattice, Viterbi and N-best over Mozc's text data |
| `llmbench/bench.c`, `logs/llmbench-matrix.log` | llama.cpp reference: load, greedy, scoring for six models, CPU 2/4 threads and Metal |
| `llmbench/rescore.c`, `logs/rescore-rerun.log` | N-best rescoring by each model, all six models, exit 0 for all 12 runs |
| `kernel/main.odin`, `logs/kernel-probe.log` | Odin SIMD against Accelerate against Metal compute shaders, exit 0 |
| `scripts/inspect.py`, `scripts/dictsize.py`, `logs/dictsize.log` | GGUF tensor census, vocabulary, compiled dictionary size estimate |

The earlier run that was stopped left the clones, the models, both llama.cpp builds, the lattice
probe and the first benchmark matrix. They were checked (revisions, SHA-256, logs with exit
status) and reused. Its rescoring log stopped in the middle of the fourth model, so all
rescoring was run again in this step.

### Sources

Shallow or sparse clones under `.raven/downloads/`:

| Source | Revision | Licence |
|---|---|---|
| github.com/google/mozc | `83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb` | BSD-3-Clause; dictionary data "mixed" (see 2.1) |
| github.com/koyasi777/mozkey | `ffe4bcaec46d9a6e7fc9ba0431cf003a31ad6249` | BSD-3-Clause base plus third-party notices |
| github.com/azooKey/AzooKeyKanaKanjiConverter | `6da817432df43103904332a237a424a1ff015d14` | MIT |
| github.com/azooKey/azooKey-Desktop | `dbadddf651565ed8389f9eec5e550352e7fa06a2` | MIT |
| github.com/azooKey/llama.cpp (reference only) | `1d50055985c521dde0d784f042b8fbc5fcd6958e` | MIT |
| github.com/ggml-org/llama.cpp (reference only) | `620d2225cc436ab0b001e3200e590e3b286ef9ab` | MIT |
| gekko (submodule `vendor/gekko`) | working tree | owner's |

Both llama.cpp trees are built only under `.raven/experiments/llama-build-*` as references.
They are not part of the product or of `mise run test`.

The Mozc and mozkey clones are sparse. `src/rewriter`, `src/composer`, `src/renderer`,
`src/session` (Mozc) and `src/protocol`, `src/renderer`, `src/composer` (mozkey) have no file
contents. Statements about those parts are marked.

Models under `.raven/models/` (files from Hugging Face, `resolve/<revision>/<file>`):

| Repository | Revision | File | Bytes | SHA-256 |
|---|---|---|---:|---|
| Miwa-Keita/nagamochi-v1-stage2-gguf | `f8c94fb3efe4915b21dddf8bdeafd3a27682d8d4` | model-Q5_K_M.gguf | 79,340,960 | `bac5d6a0e9dd3a110c51b242eb9239f278e1bf8a5747a8611de8b0af9743c05c` |
| Miwa-Keita/zenz-v3.5-xsmall-gguf | `3f1dd14ab8e172e9be09ed02b9772678b9b5705a` | ggml-model-Q8_0.gguf | 58,415,808 | `47267b1158ef284d6b1229afd96c66ac6e1c520c41f73219792c49c9381df64b` |
| Miwa-Keita/zenz-v3.2-xsmall-gguf | `42cab8392a3727d1cf80932cf2275b7d523fbb9f` | ggml-model-Q5_K_M.gguf | 20,970,304 | `00c64b3d318045a708d0cad5434faccab10f5481a49e6362864551fd0995fa58` |
| Miwa-Keita/zenz-v3.2-small-gguf | `ef3e66e3665fe6a19598e6578e9b88a994b647fd` | ggml-model-Q5_K_M.gguf | 73,871,936 | `29c223d4c23327b80fd13ebb5ab2555057a46317997d5da391584ffbef0db673` |
| togatogah/jinen-v2-xsmall.gguf | `3910fd01bf4ba86eca89617f18db9b0c1c5b2283` | jinen-v2-xsmall-Q5_K_M.gguf | 28,261,056 | `24ff3af5db712fbbb4aa9254ee28ec4d731207134471ab68b06c1828726284c2` |
| togatogah/jinen-v2-small.gguf | `3461d0573ab447985badde3174165b967d06076c` | jinen-v2-small-Q5_K_M.gguf | 81,117,824 | `80482707513d6b67dafc31774371cf95d765542abf8d74eebf5f32f92d788bd3` |

The GGUF sizes equal the sizes in the Hugging Face file listings. The SHA-256 values were
computed locally and were not compared with a hash published by Hugging Face.

Model source files fetched in this step into `.raven/downloads/hf-meta/` (no user data in the
requests):

| File | Revision | SHA-256 |
|---|---|---|
| Miwa-Keita/zenz-v3.5-xsmall `modeling_zenz_hc.py` | `d67a9356f6c6fa87c3968598f361ef5b57c585a5` | `41d1f1a3db484e811c012bd593d853aa505b33ebc9ad37b9703a28fe9caa8ef3` |
| same, `vocab.json` | same | `67fd752abb091e649a9bb08bcb2b52b27cd6e3893ff5ee6e391e5555c0a90e0f` |
| same, `merges.txt` | same | `dde8cf4cc72f4d6eb7461a1c7dde6847916f0ad405395238aaf67501e2803ca7` |
| same, `tokenizer_config.json` | same | `6991de1d31cfc9dc8b3c98012a6a5d672f5df8e04bbd4ffef26df6f979d80fce` |
| Miwa-Keita/nagamochi-v1-stage2 `modeling_rwkv7.py` | `bb607baf138d1994462077910f8c1e029ec6a74d` | `157d4e9b7328a87b32f8c50aa4cc0d1c24eb65e987209f3260fa657738c22aaf` |
| same, `configuration_rwkv7.py` | same | `76f832fa713fd7e117273a67a86225fe2faebc6d80a6757113484def3a5671b4` |

Apple documentation was read on 2026-12-27 from developer.apple.com (Metal pages) and from the
SDK headers of the installed Xcode (`IMKInputSession.h`, `IMKInputController.h`, `IMKServer.h`,
`CarbonEventsCore.h`). The web pages for `IMKTextInput` returned 404, so the header is the
source for InputMethodKit.

## 2. Conversion engine (question 1)

### 2.1 Mozc's data

`src/data/dictionary_oss`:

| File | Rows | Bytes | Format |
|---|---:|---:|---|
| `dictionary00.txt` … `dictionary09.txt` | 1,281,963 | 60,158,226 | `key lid rid cost value [label]`, tab separated |
| `id.def` | 2,672 | 151,747 | `id feature`; id 0 is BOS/EOS |
| `connection_single_column.txt` | 7,139,585 | 36,432,016 | first line 2672, then 2672² costs, `rid = i / N`, `lid = i % N` |
| `reading_correction.tsv` | 759 | 29,650 | word, wrong reading, right reading |
| `evaluation.tsv` | 684 | 61,634 | Mozc's own result on its regression set |

`src/data/rules`: `segmenter.def` (260 lines, `left-POS-regexp right-POS-regexp true|false`,
first match wins), `boundary.def` (546 lines, 194 prefix and 199 suffix penalties),
`pos_matcher_rule.def` (35 rules).

Cost scale: `cost = -500 * log(probability)`. Word costs are 0–18,271 and connection costs
0–15,281 (*measured*, `dictsize.log`). Both fit in `i16`.

Licence. Mozc's code and Google's own data are BSD-3-Clause. The dictionary directory is
"mixed": the vocabulary derives from IPAdic (NAIST licence plus the ICOT terms, both of which
require the notices to accompany copies), the Okinawa dictionary (public domain) and Google's
additions. Redistribution of a compiled dictionary is allowed when the notices are shipped.
konbu ships them in `Resources/licenses/`.

The data for symbols, emoticons, single kanji, emoji and the romaji tables
(`src/data/symbol`, `emoticon`, `single_kanji`, `emoji`, `preedit`) is absent from the sparse
clone. **Their formats and licences were not read in this step.** The implementation plan for
the composer and the rewriters must fetch and check them first.

### 2.2 What Mozc does

- **Lattice.** At every position, a common-prefix search of the system dictionary. One
  single-character fallback node is always added (number POS with cost 3000 for a digit,
  otherwise unknown POS with cost 32767). A run of Latin letters or katakana gets one extra
  node at cost 16383. (`immutable_converter.cc:686-753`, `1358-1377`.)
- **Cost.** `cost(r) = min over l of (cost(l) + connection(l.rid, r.lid)) + r.wcost`
  (`immutable_converter.cc:796-804`). Prefix and suffix penalties from `boundary.def` are added
  to nodes at the two ends (`:1380-1402`).
- **Left context.** A history segment becomes a node with word cost 0 and the POS ids of the
  committed word, so that the first new word connects to it (`:1196-1337`).
- **Segmenter.** A bit table over (rid, lid) compiled from `segmenter.def`
  (`segmenter.cc:140-149`).
- **N-best.** Backward A* from the end of a segment with the Viterbi cost as an exact
  heuristic, 500 pops at most, with boundary rules per mode (`nbest_generator.cc`). A
  candidate filter with fixed cost offsets (6907, 3453, 1151) removes weak candidates
  (`candidate_filter.cc:66-93`).
- **Key corrector.** Adds nodes for common typing slips at +3000 (`key_corrector.cc`).
- **Rewriters.** About 30 (numbers, symbols, single kanji, variants, dates, emoji, user
  history, collocation and so on). Their sources are not in the clone. The open collocation
  data has 40 phrases, so the collocation rewriter has almost no effect in the open build.
- **Binary dictionary.** Two LOUDS tries and a token array with several bit-packed encodings
  (`dictionary/system/codec.cc`). The connection matrix is stored row-sparse.
- **No incremental lattice.** `Lattice::SetKey` always clears (`lattice.cc:83-84`).

### 2.3 Measured: a plain Odin port of the core

`lattice/probe.odin` (281 lines) loads the text data, builds a lattice with a hash map of
keys, runs Viterbi and a whole-sentence backward A* 16-best. It has no segmenter, no
penalties, no filter and no rewriter. Input: the 307 `Conversion Expected` rows of Mozc's
`evaluation.tsv` (232 of them pass in Mozc itself, 75 fail), and 18 context cases written for
this research (homophones with a left context).

| Measure (*measured*, `lattice-probe.log`) | Mozc rows (307) | Context cases (18) |
|---|---:|---:|
| Top-1 correct | 216 (70.4%) | 7 (38.9%) |
| Expected text within 16-best | 300 (97.7%) | 15 (83.3%) |
| Mean rank when found | 0.57 | 0.80 |
| Reading length, kana | p50 7, max 23 | p50 7, max 23 |
| Lattice nodes | p50 325, max 1046 | p50 351, max 946 |
| Build + Viterbi, ms | p50 0.009, p99 0.066, max 0.101 | p50 0.006, max 0.032 |
| 16-best, ms | p50 0.014, p99 0.151, max 0.770 | p50 0.010, max 0.065 |
| Parse text dictionary + sort + index at start, ms | 77 + 137 | |
| Parse connection matrix, ms | 34 | |
| Peak memory with text-derived tables | 232 MB | |

Findings:

1. The dictionary and the connection matrix carry most of the quality. A 281-line engine
   reaches 70.4% where Mozc itself reaches 75.6% (232/307) on the same rows.
2. The correct text is almost always in the 16-best (97.7%). The problem to solve is ranking,
   which is the model's job (section 3).
3. Lattice work costs microseconds. No FFI to Mozc is justified by speed. R1's condition for
   FFI ("a clearly large benefit that Odin cannot reach") is not met.
4. Loading text at start costs about 250 ms and 232 MB. A compiled file is needed.

### 2.4 Compiled dictionary: size estimate

*Measured* on the data (`dictsize.log`):

| Fact | Value |
|---|---:|
| Entries / distinct keys / distinct values | 1,281,963 / 744,004 / 981,230 |
| Keys, UTF-8 | 14.2 MB (4.7 MB at one byte per kana) |
| Values, UTF-8 / UTF-16 | 13.4 MB / 8.9 MB |
| Entries with `lid == rid` | 1,015,775 (79%) |
| Longest key / most entries for one key | 33 kana / 291 |
| Connection matrix, dense `i16` | 14.3 MB (2.0 MB with zlib) |
| Distinct rows / columns of the matrix | 2,527 / 2,511 of 2,672 |

A simple layout that needs no decompression: one-byte-per-kana key bytes (4.7 MB) with offsets
(3.0 MB), an open-addressing hash table of keys (8.4 MB at 1,048,576 slots), a token array of
8 bytes per entry (10.3 MB), a UTF-8 value pool with offsets (13.4 + 3.9 MB), the dense
connection matrix (14.3 MB), a reverse index from value to entries for misconversion detection
(about 8 MB), the segmenter bit table (0.9 MB) and the penalties. **Estimate: 65–70 MB** mapped
read-only. Only touched pages become resident.

Mozc's own format would be near half of that, at the price of LOUDS tries, rank/select and
four token encodings. That saving is not worth the code in the first version.

## 3. Models (question 2)

### 3.1 Candidates

| Model | Architecture | Parameters | File measured | Prompt | Licence as published |
|---|---|---:|---|---|---|
| nagamochi-v1-stage2 | RWKV-7, 12 layers, width 768, head 64, FFN 3072 | 99.7 M | Q5_K_M GGUF, 79.3 MB (safetensors BF16 199 MB) | history records, `[EE04 ref][EE02 left][EE07 right] EE00 reading EE01` | **No licence tag in the metadata.** The repository's `LICENSE` file says: weights Apache-2.0, tokenizer CC BY-SA 4.0 |
| zenz-v3.5-xsmall | "zenz-hc4": 8 layers, width 256, 4 residual streams, grouped-query attention 8/2, RoPE, SwiGLU 512, top-1 mixture of 8 experts in 3 layers, hashed n-gram memory | 31.2 M | Q8_0 GGUF, 58.4 MB (safetensors BF16 62.4 MB) | `[EE02 left][EE07 right] EE00 reading EE01` | Tag `cc-by-sa-4.0`. **No `LICENSE` file** (the URL returns "Entry not found") |
| zenz-v3.2-xsmall | GPT-2, 6 layers, width 512, 8 heads | 22.5 M | Q5_K_M GGUF, 21.0 MB | same as above | Tag `cc-by-sa-4.0`, no `LICENSE` file |
| zenz-v3.2-small | GPT-2, 12 layers, width 768, 12 heads | 90.5 M | Q5_K_M GGUF, 73.9 MB | same | Tag `cc-by-sa-4.0`, no `LICENSE` file |
| jinen-v2-xsmall | Qwen3-style decoder, 6 layers, width 512, RoPE, RMSNorm, SwiGLU 1408, SentencePiece 32,003 | 35.7 M | Q5_K_M GGUF, 28.3 MB | `[EE02 left] EE00 reading EE01`, **requires NFKC** | CC BY-SA 4.0, stated in the card |
| jinen-v2-small | same, 12 layers, width 768 | 109.5 M | Q5_K_M GGUF, 81.1 MB | same | CC BY-SA 4.0 |
| mitsume-v1-nano (*not measured*) | CRF pruner (0.95 M) + character LM (9.0 M, 6 layers, width 512) that scores a Mozc + Sudachi lattice | 9.95 M | safetensors 19.8 MB plus `lexicon.dict` 157.5 MB | not a prompt model: scores lattice paths | Apache-2.0 |
| genmai-90M (*not measured*) | GPT-2 small fine-tuned from zenz-v3.2-small | 90 M | safetensors 362 MB | `EE02 left EE00 reading [EE08 hint] EE01` | CC BY-SA 4.0 |

All Miwa-Keita models and genmai share one tokenizer: byte-level BPE with 6,000 tokens
derived from `ku-nlp/gpt2-small-japanese-char` (CC BY-SA 4.0). *Measured* on `vocab.json`:
4 special tokens (`[UNK]` 0, `[PAD]` 1, `<s>` 2, `</s>` 3), single-byte tokens, and 5,764
merges. No token is a whole private-use character: U+EE00 is the three byte tokens 172, 120,
203, which are exactly the "marker" ids hard-coded in the zenz-hc4 n-gram hash.

Parameter counts. The zenz-v3.5 card says 31,195,520, which equals the safetensors size
(62,409,640 bytes at 2 bytes). The GGUF holds 39,584,128 elements: the converter stores the
packed `attn_qkv` and `ffn_gate_up` matrices in addition to the separate ones (*measured*,
`inspect.py`). GGUF tensor types: zenz-v3.5 Q8_0 matrices, F16 n-gram tables, F32 routers and
norms; nagamochi Q5_K with BF16 low-rank matrices; zenz-v3.2 and jinen Q5_K/Q6_K.

### 3.2 Licence findings

- **nagamochi**: the model metadata has no licence, so licence filters and tools see "none".
  The `LICENSE` file in the repository is explicit (weights Apache-2.0, tokenizer CC BY-SA
  4.0). This is a clear grant. Bundling is possible with both notices. Only the first lines of
  the 32 KB file were read here, so the full text must be read before any redistribution.
- **zenz-v3.5 and zenz-v3.2**: the only licence statement is one metadata line. There is no
  licence text and no notice file in the repository. CC BY-SA 4.0 permits redistribution with
  attribution, and adapted material (for example weights converted to another format) must be
  shared under the same licence. The grant is thin evidence for a bundled binary.
- **Inconsistency**: the genmai card describes zenz-v3.2-small-gguf as Apache-2.0, while that
  repository's tag says CC BY-SA 4.0.
- **Meaning for konbu.** konbu does not bundle any model. The owner runs a documented
  download command that fetches a pinned revision from Hugging Face and checks its SHA-256.
  The user then receives the model from its author under the author's terms, and konbu
  redistributes nothing. A converted weight file stays on the user's machine. If a release
  ever bundles a model, it needs the full licence text, attribution, and for CC BY-SA the
  same licence on the converted file. For the zenz models it should also have a written
  confirmation from the author.
- The **tokenizer** is CC BY-SA 4.0 in every case. konbu reads `vocab.json` and `merges.txt`
  from the download and embeds no tokenizer data.

### 3.3 Measured with llama.cpp as reference

Free greedy generation and scoring of four fixed candidates on the 18 context cases
(*measured*, `llmbench-matrix.log`; 4 CPU threads unless noted):

| Model | Load ms | Footprint MB | Greedy p50 / p90 ms | ms per generated token | Score per candidate p50 ms | Greedy correct of 18 |
|---|---:|---:|---:|---:|---:|---:|
| nagamochi-v1-stage2 | 63 | 117 | 33.0 / 69.0 | 2.46 | 7.0 | 14 |
| zenz-v3.5-xsmall | 29 | 28 | 3.2 / 9.0 | 0.36 | 0.8 | 13 |
| zenz-v3.2-xsmall | 25 | 38 | 6.9 / 14.0 | 0.55 | 1.6 | 12 |
| zenz-v3.2-small | 46 | 61 | 27.2 / 70.3 | 1.77 | 6.0 | 14 |
| jinen-v2-xsmall | 60 | 70 | 4.8 / 8.9 | 0.67 | 2.2 | 12 |
| jinen-v2-small | 78 | 134 | 11.1 / 25.4 | 1.67 | 4.2 | 14 |

The same with llama.cpp's Metal backend (all layers on the GPU):

| Model | Greedy p50 ms (CPU → Metal) | ms per token (CPU → Metal) | Prompt ms (CPU → Metal) | Score per candidate p50 (CPU → Metal) |
|---|---:|---:|---:|---:|
| nagamochi-v1-stage2 | 33.0 → 28.5 | 2.46 → 4.94 | 20.9 → 1.5 | 7.0 → 4.7 |
| zenz-v3.5-xsmall | 3.2 → 9.8 | 0.36 → 1.40 | 1.3 → 2.7 | 0.8 → 1.9 |
| zenz-v3.2-xsmall | 6.9 → 11.1 | 0.55 → 1.39 | 3.9 → 3.4 | 1.6 → 2.1 |
| zenz-v3.2-small | 27.2 → 19.9 | 1.77 → 2.31 | 17.3 → 6.7 | 6.0 → 3.8 |
| jinen-v2-xsmall | 4.8 → 8.0 | 0.67 → 1.91 | 2.1 → 0.6 | 2.2 → 2.2 |
| jinen-v2-small | 11.1 → 12.9 | 1.67 → 3.38 | 6.3 → 0.9 | 4.2 → 3.6 |

Three of the six Metal runs printed their summary and then aborted at exit (status 134:
nagamochi and both jinen, upstream llama.cpp). Their numbers are kept, the exit failure is
recorded. The first decode on Metal took 180–209 ms for the jinen models.

Reading: a single token is 2–4 times slower on Metal than on the CPU for every model (one
command buffer per token). A batch (the prompt) is up to 14 times faster on Metal for the
wide models, and no faster for width 256.

Rescoring the dictionary's 16-best (*measured*, `rescore-rerun.log`, CPU 4 threads, candidates
scored one after another with the prompt cache kept):

| Model | Mozc rows: rescored top-1 | fixed / broke | mixed (λ = 0.3) | greedy exact | greedy output inside 16-best | Context cases: dict → rescored | Rescore 16, p50 / p99 ms | Greedy p50 ms |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| dictionary alone | 70.4% | | | | | 38.9% | | |
| nagamochi-v1-stage2 | 81.1% | 62 / 29 | **87.3%** | 77.9% | 94.1% | 72.2% | 131.6 / 764 | 23.8 |
| zenz-v3.5-xsmall | 74.6% | 54 / 41 | 79.2% | 68.4% | 89.9% | 66.7% | **11.6 / 32** | 2.7 |
| zenz-v3.2-xsmall | 67.8% | 47 / 55 | 74.9% | 59.0% | 83.1% | 66.7% | 25.4 / 71 | 4.9 |
| zenz-v3.2-small | 79.5% | 63 / 35 | 83.4% | 76.9% | 93.5% | 72.2% | 108.4 / 451 | 18.6 |
| jinen-v2-xsmall | 76.2% | 55 / 37 | 83.7% | 72.3% | 89.3% | 61.1% | 23.9 / 51 | 2.7 |
| jinen-v2-small | 81.4% | 63 / 29 | 86.3% | 77.9% | 91.9% | 72.2% | 61.2 / 232 | 8.6 |

"Mixed" ranks by `log p_model − 0.3 · dictionary_cost / 500`. λ = 0.3 was one fixed value,
not tuned. On the 18 context cases no model broke a correct dictionary result.

Limits of this comparison, stated plainly:

- The Mozc rows are Mozc's regression set. They reward agreement with Mozc's dictionary and
  have no left context. The context set has only 18 cases: one case is 5.6 points.
- jinen was run without NFKC normalisation, which its card calls mandatory, and with a
  katakana reading whose correctness for jinen was not confirmed. Its numbers may be low.
- No model was run on AJIMEE-Bench here. Claimed AJIMEE acc@1: zenz-v3.5-xsmall 75.0%,
  zenz-v3.2-xsmall 71.0–71.5%, zenz-v3.2-small 85.0%, nagamochi stage 2 86.5%,
  jinen-v2-xsmall 73.5%, jinen-v2-small 80.5%, mitsume-v1-nano 90.0% at 6.8 ms on an M4
  (mitsume's own card; its engine is Rust on ggml).
- mitsume and genmai were not run. mitsume is the most interesting newer model for konbu,
  because it scores lattice paths and never generates. It is tied to its own 157 MB lexicon
  and a two-part model, and nothing about it was verified here.

### 3.4 Reading of the results

- **Pure rescoring is not safe**: it fixes 47–63 rows and breaks 29–55. Mixing with the
  dictionary cost recovers most of the damage for every model.
- **Free generation is worse than rescoring** for every model, and 6–17% of generated outputs
  are not even among the 16 dictionary candidates.
- **zenz-v3.5-xsmall** is the only model whose 16-candidate rescoring fits between two
  keystrokes on the CPU (p50 11.6 ms, p99 32 ms with a naive sequential loop). Its quality
  gain is the smallest (+8.8 points mixed on Mozc rows, +27.8 on context cases).
- **nagamochi** gives the best result (+16.9 points mixed) at about 11 times the cost.
  Its recurrent state is a fixed 2.4 MB per prefix.
- **jinen-v2-xsmall** has a better ratio of quality to cost than zenz-v3.2-xsmall, but it
  needs a SentencePiece tokenizer and NFKC. NFKC changes full-width forms that the user
  typed, which conflicts with section 5.

## 4. Inference in Odin (question 3)

### 4.1 What each model needs

**zenz-hc4 (zenz-v3.5-xsmall).** The reference implementation is 400 lines of Python
(`modeling_zenz_hc.py`) and was read in full. Per token:

1. Embedding lookup (6000 × 256), copied into 4 streams. No position embedding.
2. Per layer, twice (before attention and before the FFN): a stream router. RMS-normalise the
   1024 joined values, one 1024→8 linear with bias, softmax over 4 read weights, `2·sigmoid`
   over 4 write gates. The read vector is the weighted sum of the streams; the branch result
   is added to every stream scaled by its write gate.
3. Layer 1 only: n-gram memory. Three hashed table lookups (131,072 × 32, 524,288 × 16,
   262,144 × 16) from the previous 1–3 token ids with a fixed integer hash that skips the
   U+EE00 marker, a 64→256 value projection, and a gate from two 32-wide RMS-normalised
   projections.
4. Attention: RMSNorm, Q 256→256 (8 heads of 32), K and V 256→64 (2 heads), RoPE on Q and K
   (base 10000), causal softmax, output 256→256. No biases. Each key head serves 4 query heads.
5. FFN: RMSNorm, SwiGLU `down(silu(gate·x) * (up·x))` with 256→512→256. In layers 3, 5, 7 a
   256→8 router picks one of 8 expert FFNs by argmax.
6. Output: mean of the 4 streams, RMSNorm, logits by the embedding matrix (tied).

Work per token: about 4.7 M multiply-adds in the layers and 1.5 M in the output head. The
n-gram tables are 16.8 M of the 31.2 M parameters and cost three row reads per token.

**RWKV-7 (nagamochi).** Per token and layer: 3 LayerNorms, six interpolations with the previous
token's activations, R/K/V/O 768×768 matrices, four low-rank pairs (ranks 64, 64, 32, 128)
with tanh or sigmoid, a per-head 64×64 state update, GroupNorm over 12 heads, and a channel
mix 768→3072→768 with squared ReLU. State: 202,752 bytes per layer as f32, 2.43 MB for 12
layers (llama.cpp reports 2,433,340). About 90 M multiply-adds per token.

**GPT-2 (zenz-v3.2).** Learned positions, LayerNorm, fused QKV with bias, GELU FFN, tied
head. The simplest of all. **Qwen3-style (jinen)**: RMSNorm, RoPE, SwiGLU, no bias, plus a
SentencePiece unigram tokenizer with 32,003 pieces.

| Work item | zenz-hc4 | RWKV-7 | GPT-2 | jinen |
|---|---|---|---|---|
| Layers to write | router, n-gram memory, GQA + RoPE, SwiGLU, top-1 experts, RMSNorm | time mix, state kernel, low-rank maps, GroupNorm, channel mix, LayerNorm | LayerNorm, attention, GELU FFN | RMSNorm, RoPE attention, SwiGLU |
| Tokenizer | byte-level BPE, 6,000 | same | same | SentencePiece unigram + NFKC |
| Source weights | safetensors BF16, 62 MB | safetensors BF16, 199 MB | safetensors, 45 / 181 MB | GGUF only (f16 72 / 220 MB) |
| Quantization to implement | none (see 4.4) | none on Metal (half floats) | none | GGUF reader |
| Reuse while typing | key/value cache, 8 layers × 128 values per token | state snapshot per prefix, 2.4 MB | key/value cache | key/value cache |
| Estimated effort, CPU reference + tests | 6–8 days | 6–8 days | 3–4 days | 5–6 days |
| Estimated effort, Metal path | 4–6 days | 5–7 days | 3–4 days | 4–5 days |

The estimates are judgement, not measurement.

### 4.2 Kernel experiment driven from Odin

`kernel/main.odin` runs the two dominant kernels of zenz-hc4 at their real shapes with random
weights: the SwiGLU FFN (1024×256 then 256×512) and the output head (6000×256), for N token
rows per request. Three implementations: Odin `core:simd` on one thread, Accelerate
`cblas_sgemm` through `foreign import`, and Metal compute shaders compiled from source by
Odin through `vendor:darwin/Metal`. The weights are page-aligned memory wrapped by
`newBufferWithBytesNoCopy` (shared storage, no copy). "8×FFN + head" encodes 17 dispatches in
one command buffer as a stand-in for one forward pass. A request is timed from encoding to
`waitUntilCompleted`.

*Measured* (`kernel-probe.log`, second run):

- Results agree: Metal against Odin SIMD max difference 6e-8 (FFN) and 4e-7 (head);
  Accelerate against Odin SIMD 1e-7 and 1e-6.
- **Dispatch floor**: a command buffer with a one-thread kernel takes p50 145 µs
  (min 99, max 822) of wall time for 3 µs of GPU time.
- Device creation 21–25 ms. Compiling the shader source 46 ms and four pipelines 28 ms on the
  first run of the binary, 2.2 ms and 0.9 ms on the second run (system shader cache).

Warm, microseconds per request, p50:

| Kernel | N | Odin SIMD, 1 thread | Accelerate | Metal wall | Metal GPU time |
|---|---:|---:|---:|---:|---:|
| FFN | 1 | 53 | 13 | 185 | 56 |
| FFN | 16 | 856 | 106 | 274 | 104 |
| FFN | 64 | 3,696 | 283 | 695 | 294 |
| FFN | 256 | 14,410 | 627 | 1,428 | 943 |
| Head | 1 | 203 | 67 | 309 | 98 |
| Head | 16 | 1,702 | 123 | 548 | 241 |
| Head | 256 | 26,186 | 634 | 4,135 | 3,666 |
| 8×FFN + head | 1 | 346 | 59 | 526 | 373 |
| 8×FFN + head | 4 | 1,033 | 428 | 748 | 447 |
| 8×FFN + head | 16 | 8,407 | 746 | 1,496 | 1,028 |
| 8×FFN + head | 64 | 14,553 | 919 | 3,658 | 3,255 |
| 8×FFN + head | 256 | 62,877 | 3,097 | 10,344 | 9,804 |

First request after idle (8×FFN + head, N = 4, three samples each, µs):

| Idle | Odin SIMD | Accelerate | Metal first request | Metal second request |
|---:|---|---|---|---|
| 0 ms | 1,241–1,272 | 392–453 | 655–1,020 | 484–651 |
| 100 ms | 1,047–2,591 | 544–1,296 | 880–8,285 | 587–8,714 |
| 500 ms | 944–1,220 | 448–495 | 889–1,073 | 567–578 |
| 2 s | 1,093–1,341 | 574–1,489 | 1,149–10,408 | 767–8,948 |
| 10 s | 954–3,875 | 833–1,700 | 1,407–1,520 | 580–782 |

What the experiment shows:

1. For width 256, **Metal never wins**. Its floor (145 µs dispatch, 373 µs GPU for one row of
   a forward pass) is above the whole CPU request for small N, and Accelerate is 3–4 times
   faster even at N = 256.
2. **Accelerate is 4–20 times faster than the plain Odin SIMD loop.** The Odin loop is
   vectorised correctly (`fmla.4s` in the disassembly) but it is one thread, has no
   blocking, and ran on a loaded machine. It is a correctness reference, not a tuned kernel.
3. After 2 s of idle the first Metal request is 1.1–10 ms. The CPU paths stay within 1–4 ms.
4. The Metal shader here is naive: one GPU thread per output element, f32. It reaches about
   90 G multiply-adds per second. A tiled shader with half floats would be faster. How much
   was not measured.
5. All numbers were taken under load. The table shows irregular values (for example Odin SIMD
   at N = 16 against N = 8) that are scheduling noise.

### 4.3 Apple's current Metal documentation

Read on 2026-12-27:

- GPU families listed: `apple1` … `apple11`, `metal3`, `metal4`, `common1–3`, `mac1–2`. The
  page maps `apple7` to A14/M1, `apple8` to A15/A16/M2, `apple9` to A17/M3/M4. It gives no
  mapping for `apple10` and no abstract for `metal4`. This machine's device reports
  `supportsFamily` true for Apple10 and Metal4 (*measured*).
- Metal 4 core API (`MTL4CommandQueue`, `MTL4CommandBuffer`, `MTL4CommandAllocator`,
  `MTL4ArgumentTable`): command buffers are created from the device and reused, hold no
  strong references, and "all resources [are] untracked". Apple states that it "improves
  runtime performance and memory efficiency" and that the queue "reduces CPU runtime and
  memory overhead". Nothing is said about small dispatches. Odin's bindings already contain
  the `MTL4*` types.
- `MTL4MachineLearningCommandEncoder` (OS 26.0 and later) dispatches a network from a
  machine-learning pipeline state made from a Core ML model, with `MTLTensor` resources. That
  is a general runtime for Core ML packages and not the hand-written kernels R7 asks for.
- Shared storage: "the CPU and the GPU share system memory"; shared is the default for
  buffers. `makeBuffer(bytesNoCopy:)` needs a page-aligned pointer and a length that "results
  in a page-aligned region", inside a single VM region. **The page says nothing about a
  read-only file mapping.** Whether a read-only `mmap` of a weight file can be wrapped must
  be tested. The experiment used anonymous page-aligned memory.
- `makeCommandBufferWithUnretainedReferences()` avoids retain and release of every resource;
  the app must keep the resources alive.
- `threadExecutionWidth` (32 on this GPU, *measured*): thread groups should be a multiple.
- `MTLBinaryArchive` (macOS 11 and later) stores compiled pipelines in a file.

Not tried: the Metal 4 queue for the dispatch floor, a binary archive, half-float shaders.

### 4.4 Predicted latency of a whole request

For zenz-hc4 a request while typing is: the new tokens of the reading (1–3), the output
marker, and the candidate tokens. Sixteen candidates of about 8 tokens share prefixes; as a
trie that is 60–100 token rows.

- Reference (*measured*): llama.cpp scores 16 candidates one after another in p50 11.6 ms.
- From the kernel table: with Accelerate, 64 rows of "8×FFN + head" take 0.9 ms. Attention,
  routers and the n-gram memory are not in the stand-in; they are under a third of the
  multiply-adds. **Prediction: 2–5 ms for a rescoring request with Accelerate, 15–40 ms with
  the plain Odin loop on one thread.** This is a prediction until the real engine is measured.
- On Metal the same request would cost at least 3.7 ms in the naive shader plus the idle
  penalty.

For nagamochi (width 768, about 90 M multiply-adds per token) llama.cpp's numbers show the
opposite: a batch is 14 times faster on Metal, a single token 2 times slower. Its natural
use is one Metal command buffer per request that advances all candidates together.

### 4.5 Libraries that would save real work

| Library | Would save | Licence | Size / build cost | Verdict |
|---|---|---|---|---|
| Accelerate (`cblas_sgemm`, vDSP), system framework | Tuned matrix kernels; 4–20× over the plain Odin loop (*measured*) | Part of macOS | 0 bytes shipped, one `foreign import` | **Use** for CPU matrix products. The Odin loop stays as reference and fallback. |
| zlib / zstd | Smaller dictionary file | zlib / BSD | small | Not needed: the file is mapped, not unpacked |
| A BPE tokenizer in C or Rust (for example Hugging Face `tokenizers`) | About one day | Apache-2.0 | Rust toolchain, a multi-megabyte static library | Not worth it for a 6,000-token byte-level BPE |
| SentencePiece (C++) | The jinen tokenizer | Apache-2.0 | C++ build, protobuf | Only if jinen is adopted. Not planned. |
| safetensors reader | Nothing real: the format is an 8-byte length, a JSON header and raw tensors | | | Write in Odin |
| llama.cpp / ggml | Everything | MIT | forbidden by R7 as a dependency | Reference under `.raven` only |

### 4.6 Checking against reference logits

The reference is llama.cpp (azooKey's fork for zenz-hc4, upstream for RWKV-7) built under
`.raven`, fed with a full-precision GGUF converted from the same safetensors, so that both
sides compute from identical weights. The published Q8_0 file is not a valid reference for
exact logits because konbu will not use that quantization.

Checks: token ids equal for a corpus of prompts; logits within an absolute tolerance per
position; the same argmax; and equal results for "from scratch" against "with reused state".
The tolerance is fixed after the first comparison and then never loosened. The conversion to
full-precision GGUF was **not done** in this step.

## 5. Keeping the model from inventing text (question 4)

Evidence from the sources:

- **azooKey Zenzai never outputs model text.** A dictionary candidate is checked token by
  token against the model's argmax. On the first disagreement the model's token becomes a
  byte-prefix constraint and the lattice is searched again
  (`ZenzCandidateEvaluator.swift:346-390`, `zenzai.swift:556-654`). Every result is a lattice
  path, so its reading is the input by construction. When the round limit is reached, the
  unverified draft is returned.
- **mozkey lets nagamochi generate freely** (greedy `/completion` through a bundled
  llama-server) and then defends: placeholders for Latin and mixed spans, a check that
  numeric literals survive, a proxy name for verified personal names, validators
  (`left_context_echo`, `too_long_value`, `url_or_email`, emoji changes), and an optional
  reverse conversion that must give the typed reading
  (`zenz_adoption_policy.cc`, `zenz_output_validator.cc:913-974`). The strict reading check
  is off by default. Its own design document records a regression (「夢を叶える」 →
  「夢をかなえる」).
- mozkey's newer **Mitsume** path scores at most 16 N-best paths of the same lattice and
  never generates (`mitsume/evidence.h:14-16`).
- genmai lists "constrained decoding — beams are restricted to spellings the dictionary
  lattice can produce" as its second use of the dictionary.

*Measured* here: the expected text is in the 16-best for 97.7% of the Mozc rows; free
generation leaves the 16-best in 6–17% of the cases; rescoring mixed with the dictionary cost
beats free generation for every model.

Conclusion: score lattice candidates, never emit model text. Numbers, Latin text and symbols
are lattice nodes with a fixed surface that is the same in every candidate, so no score can
change them. The 2.3% (Mozc rows) to 17% (context cases) that the 16-best misses are reached
by Zenzai's prefix-constrained second search, whose result is again a lattice path.

## 6. Live conversion (question 5)

| Point | mozkey | azooKey-Desktop |
|---|---|---|
| When conversion runs | A timer, 228 ms after the last key by default; 0 means at once (`session.cc:268-269`) | On every insert or delete, synchronously on the main actor |
| Short input | Minimum reading length 2, because 「に」「を」「が」 would become 「二」 and so on (`:275-277`) | Raw kana unless the reading is longer than 1 and the last operation was not a delete |
| Stability | Shows the previously converted prefix plus the raw suffix. Reuses only whole spans, never a character-level common prefix (`:5597-5878`) | None in the client. Only the converter's prefix constraint cache |
| Incomplete romaji | A trailing Latin letter is not promoted to the stable basis | not found |
| Model correction | 700 ms after input, timeout 180–250 ms, polled every 24 ms, one worker with a latest-only queue; stale results dropped by generation | inside the converter, up to 5 inference rounds |
| Auto-commit of leading text | none found | none found |
| Backspace | Removes the last segment from the stable prefix and shows its rest as reading; resumes after 700 ms | shows raw kana after a delete |
| Undo | Snapshot of pending and live state | not found |
| Password fields | No live conversion, no context read | not found |

mozkey waits because its conversion and correction are slow enough to disturb typing (three
processes and an HTTP request per correction). konbu's dictionary conversion takes
microseconds and the default model's request about 10 ms, so the delay is not needed. What
remains from mozkey is the rule that kept spans are whole segments, the minimum length, and
the generation check.

## 7. Misconversion detection in a selection (question 6)

From `IMKInputSession.h` (SDK header):

- `selectedRange`: "If the client does not support the TSMDocumentAccess protocol the
  returned range will have a location value of NSNotFound and a length of NSNotFound."
- `length`: `NSNotFound` in the same case.
- `attributedSubstringFromRange:` and `stringFromRange:actualRange:` (10.7 and later): text
  of a document-relative range.
- `insertText:replacementRange:`: "The replacementRange parameter is there to allow input
  methods to insert text at a location other than the current selection."
- `firstRectForCharacterRange:actualRange:`: a rectangle in global coordinates.
- `attributesForCharacterIndex:lineHeightRectangle:`: used "to place a candidate window".

Practice in the sources:

- Mozc reconversion: read `selectedRange`, send the selected text with `CONVERT_REVERSE`,
  remember the range and pass it as `replacementRange` of the next marked text or insert
  (`mozc_imk_input_controller.mm:484-519`).
- azooKey's "transform selection": `selectedRange()`, `string(from:)`, then
  `insertText(newText, replacementRange: storedRange)`.
- Mozc does not call `selectedRange` in Microsoft Word, Excel and PowerPoint because it
  crashes there, and reads no surrounding text in Evernote (`:149-209`). It also skips
  clients whose document is longer than 1000 characters when reading context.
- Neither source detects misconversions in existing text. The nearest algorithm is Zenzai's
  evaluator: one pass over a candidate that reports the first token where the model prefers
  something else.

Recovering the reading of existing text needs a lookup from surface to dictionary entries and
a Viterbi over the surface string. Mozc does this in its reverse converter. A surface can
have several readings (今日: きょう, こんにち), so the recovered reading is itself a guess.

## 8. InputMethodKit from Odin (question 7)

- **Server.** `IMKServer`: "An input method should create one and only one of these objects."
  `initWithName:bundleIdentifier:` reads the controller and delegate class names from
  Info.plist and registers a connection under the name.
  `initWithName:controllerClass:delegateClass:` takes the classes directly, which suits a
  class created at run time. Mozc's `main.mm` creates the server and then runs the
  application.
- **Controller.** One `IMKInputController` per input session. Events arrive through one of
  three informal ways; Mozc and azooKey implement `handleEvent:client:`. Mozc also implements
  `recognizedEvents:` (key down and flags changed), `activateServer:`, `deactivateServer:`,
  `commitComposition:`, `setValue:forTag:client:`, `menu`, `composedString:`,
  `originalString:`.
- **Info.plist** (Mozc and azooKey agree): `InputMethodConnectionName`
  (`<bundle id>_Connection` in azooKey), `InputMethodServerControllerClass`,
  `LSBackgroundOnly`, `LSUIElement`, `NSPrincipalClass = NSApplication`,
  `TISIntendedLanguage = ja`, `tsInputMethodCharacterRepertoireKey`,
  `tsInputMethodIconFileKey`, and `ComponentInputModeDict` with `tsInputModeListKey` (mode
  `com.apple.inputmethod.Japanese` and a Roman mode, each with a `TISInputSourceID`). Both
  bundle identifiers contain `.inputmethod.`.
- **Registration.** Mozc's binary calls `TISRegisterInputSource`, `TISEnableInputSource` and
  `TISSelectInputSource` when started with a flag. This changes the system's input sources
  and is only ever run by the owner.
- **Signing.** mozkey ships its macOS package unsigned and unnotarized. azooKey's
  entitlements file holds only the mach-register exception for the connection name, which a
  sandboxed build needs. A local build that is not sandboxed needs no entitlement. On Apple
  silicon the linker's ad-hoc signature is enough to run. **Not verified here**, because
  nothing was installed.
- **Secure input.** `IsSecureEventInputEnabled()` "returns whether secure event input is
  enabled by any process". mozkey treats it as a password field: no context read, no timers.
  Upstream Mozc has no such check in `src/mac`.
- **Threads.** Apple's pages and headers do not say on which thread controller methods run.
  Both clients treat them as main-thread calls. `IsSecureEventInputEnabled` is documented as
  not thread safe.
- **Candidate window.** azooKey uses a borderless `NSWindow` at `.popUpMenu` level shown with
  `orderFront` and never made key. Mozc uses a separate renderer process (sources absent).

gekko today (file references in the study of `vendor/gekko`):

- `ime` is the client side only (`NSTextInputClient` for gekko's own text fields). Nothing in
  gekko knows InputMethodKit.
- `window` always creates a titled window. `utility_panel` gives a non-activating `NSPanel`
  that still becomes key. `nonactivating` keeps a titled window and uses `orderFrontRegardless`.
  There is no borderless style, no window level, no collection behaviour, no way to place a
  window at a screen position, no screen query, and one window session per process.
- `window.run` owns `[NSApp run]`. `run_resident` needs an application that is *not* running
  and is pumped by the caller. Both fail with `Nested_Run` under a running application.
  There is no way to attach a window to a loop owned by someone else.
- `popup` is pure geometry and list logic (`place`, `List`) with no native window. It can
  place against a screen rectangle. It has no page moves.
- `scene_paint` draws a `ui` scene with CoreText line sprites on Metal, on demand. Each
  window session creates its own device, queue and run-time compiled pipelines. First-frame
  cost and memory are not measured anywhere.
- `status_item` builds its own menu-bar item and cannot hand an `NSMenu` to IMK's `menu`.
- gekko builds Objective-C classes by hand with `objc_allocateClassPair`, an ivar that links
  back to Odin state, `proc "c"` callbacks that set `context`, and an autorelease pool per
  callback. The same pattern serves for the IMK controller.

## 9. What Lean and Quint can cover (question 8)

Facts about Raven in this repository:

- `raven-ir` extracts Lean and Quint from real Odin, restricted to: fixed-width integers,
  `bool`, enums, value structs, pure procedures or one leading `^State`, `if`, `switch`,
  and with `--fragment=advanced` fixed arrays, borrowed slices, guarded indexing and loops
  with a bound or a decreasing measure. It rejects, with an error, strings, floats, heap,
  maps, unions, `int`, imports, foreign code, globals and `context`.
- `raven-ir obligations` lists every operation that can fault (overflow, division, shift,
  index, slice). `check-lean` and `check-quint` detect stale or edited extractions.
- `raven-lean prove` fails on `sorry`, custom axioms and `native_decide`.
- `raven-quint` replays ITF traces against real Odin transitions, with TLC (scaled integer
  widths) or Apalache (real widths, bounded depth). Replay samples executions. There are no
  concurrent interleavings.
- **There is no coverage command.** The only rule is prose: "Report model coverage and proof
  scope separately."

Consequences:

- Coverable: logic that can be written over integers and fixed arrays. That is the
  composition state machine, the live-conversion stability rules, the request and
  cancellation protocol, the range arithmetic for replacements, the lattice cost arithmetic
  and the path invariants over spans, hash probing and binary search bounds.
- Not coverable by Lean or Quint: floating-point inference, the tokenizer over strings (unless
  written over byte slices), Objective-C glue, Metal, file IO. These get reference tests.
- Coverage must be built as a command from the existing primitives: the list of procedures in
  the packages declared as core, which of them extract and are fresh, which are named in a
  proved theorem or hit by a replayed action, the obligations discharged, and mutants killed.

## 10. Not done in this step

- Nothing was installed or registered, and no bundle was built. Every InputMethodKit
  statement comes from headers and from other projects' sources.
- AJIMEE-Bench was not run and its licence was not checked.
- mitsume, genmai and the non-GGUF variants were not run.
- No full-precision reference GGUF was converted; no logits were compared.
- The Metal 4 queue, half-float shaders, a binary archive and a read-only mapped buffer were
  not tried.
- gekko's first-frame cost and memory were not measured.
- Mozc's rewriter, composer and renderer sources and the symbol and romaji data were not read.
- No quiet-machine run exists. All latencies were taken under load.

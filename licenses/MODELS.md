# Downloadable Model Attributions and Licences

konbu does not bundle model weights. Users download pinned model files directly
from Hugging Face on demand (`konbu-model fetch` or the Models page in `konbu-ui`).
All models supported by konbu are listed in `models/models.json` with their pinned
revisions, byte sizes, and SHA-256 digests.

## `subdiox/genmai-90M` (v1.2.0)

- **Source**: <https://huggingface.co/subdiox/genmai-90M>
- **Pinned revision**: `a82a1eccd66094a394c1922de76df33de2130b8a`
- **Licence**: Creative Commons Attribution-ShareAlike 4.0 International (CC BY-SA 4.0) — see [CC-BY-SA-4.0.txt](CC-BY-SA-4.0.txt)
- **Base model**: `Miwa-Keita/zenz-v3.2-small-gguf` (Apache-2.0)
- **Tokenizer**: CC BY-SA 4.0 (derived from `ku-nlp/gpt2-small-japanese-char`, Kyoto University NLP group)
- **Files (SHA-256)**:
  - `model.safetensors` (361,816,704 bytes): `1295ecddd39fd89561dff5619db1151d0140102df29c6476c184a8a04a352bc6`
  - `tokenizer.json` (394,106 bytes): `5f47a842d17ec6211bf243fc2f32b6ee12c9cbc00e68f9bbfdfd550b584c1838`
  - `config.json` (1,108 bytes): `1019e8f57112f5e1cfe8ca9d6cadf4038f1f58c1864aba74395b12ca39e15129`
  - `tokenizer_config.json` (371 bytes): `212ea248df8653cb6783a573d3f3ec3350d4076eafc72349daaac0ac3c868f56`
- **Local conversion note (CC BY-SA 4.0 indication of modifications)**:
  When the user runs `konbu-model fetch genmai-90M`, konbu locally converts the
  downloaded floating-point `model.safetensors` weights into a page-aligned
  `konbu.weights` file on the user's machine: transformer linear projection matrices
  (`c_attn`, `c_proj`, `mlp.c_fc`, `mlp.c_proj`) are affine-quantized in groups of
  64 weights to 8-bit unsigned integers (`Q8_G64`) with FP16 per-group scales and
  biases, embeddings and layer-norm parameters are stored as FP16, and `tokenizer.json`
  is compiled into konbu's binary BPE table. The locally converted `konbu.weights`
  derivative remains subject to CC BY-SA 4.0 and is never redistributed by konbu.

## `subdiox/genmai-310M` (v0.1.1)

- **Source**: <https://huggingface.co/subdiox/genmai-310M>
- **Pinned revision**: `4faabbb5329b66eeb527a4f475e82847fddbf584`
- **Licence**: Creative Commons Attribution-ShareAlike 4.0 International (CC BY-SA 4.0) — see [CC-BY-SA-4.0.txt](CC-BY-SA-4.0.txt)
- **Base model**: `Miwa-Keita/zenz-v2.5-medium` (CC BY-SA 4.0)
- **Tokenizer**: CC BY-SA 4.0 (derived from `ku-nlp/gpt2-small-japanese-char`, Kyoto University NLP group)
- **Files (SHA-256)**:
  - `model-8bit.safetensors` (335,939,120 bytes): `19c25202451477f7b2d8a4489fb9f3c5869e15276552085dd6964cd787cee843`
  - `tokenizer.json` (394,106 bytes): `5f47a842d17ec6211bf243fc2f32b6ee12c9cbc00e68f9bbfdfd550b584c1838`
  - `config.json` (918 bytes): `542911d6856c3e6fb7ee884158d8d32b3ad41cc48fe2dff2dbfc68185b0d3e10`
  - `tokenizer_config.json` (318 bytes): `b0c7081eebd7d34b1e9cff3c2d107bffff1273b39cfc21785786f309a86a173f`
- **Local conversion note (CC BY-SA 4.0 indication of modifications)**:
  When the user runs `konbu-model fetch genmai-310M`, konbu locally repacks the
  published 8-bit group-64 (`genmai-quantized-out-in`) `model-8bit.safetensors`
  weights into a page-aligned `konbu.weights` file (preserving the published 8-bit
  quantized values, converting BF16 scales, biases, embeddings, and layer-norm
  parameters to FP16, and compiling `tokenizer.json` into konbu's binary BPE table).
  The locally repacked `konbu.weights` file remains subject to CC BY-SA 4.0 and is
  never redistributed by konbu.

## `Miwa-Keita/zenz-v3.5-xsmall`

- **Source**: <https://huggingface.co/Miwa-Keita/zenz-v3.5-xsmall>
- **Pinned revision**: `d67a9356f6c6fa87c3968598f361ef5b57c585a5`
- **Licence**: CC BY-SA 4.0 (repository metadata tag; no `LICENSE` file in upstream repository) — see [CC-BY-SA-4.0.txt](CC-BY-SA-4.0.txt)

## `Miwa-Keita/nagamochi-v1-stage2`

- **Source**: <https://huggingface.co/Miwa-Keita/nagamochi-v1-stage2>
- **Pinned revision**: `bb607baf138d1994462077910f8c1e029ec6a74d`
- **Licence**: Weights & RWKV-7 code Apache-2.0; Tokenizer CC BY-SA 4.0 (see upstream `LICENSE` and [CC-BY-SA-4.0.txt](CC-BY-SA-4.0.txt))

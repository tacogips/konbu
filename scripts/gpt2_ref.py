#!/usr/bin/env python3
"""Full-precision reference evaluator for GPT-2 models (genmai-90M and genmai-310M)
using the published safetensors weights and tokenizer.json from the pinned revision."""
from __future__ import annotations

import json
from pathlib import Path
import struct
import sys


def cmd_tokenize(source_dir: Path, in_path: Path, out_path: Path) -> int:
    from tokenizers import Tokenizer

    tok = Tokenizer.from_file(str(source_dir / "tokenizer.json"))
    raw = in_path.read_text(encoding="utf-8")
    if raw.endswith("\n"):
        raw = raw[:-1]
    lines = raw.split("\n")
    out_lines: list[str] = []
    for line in lines:
        enc = tok.encode(line, add_special_tokens=False)
        out_lines.append(" ".join(str(i) for i in enc.ids))
    out_path.write_text("\n".join(out_lines) + "\n", encoding="utf-8")
    return 0


def _load_gpt2_state_dict(source_dir: Path):
    from safetensors import safe_open
    import torch

    q8_path = source_dir / "model-8bit.safetensors"
    sf_path = q8_path if q8_path.exists() else (source_dir / "model.safetensors")
    if not sf_path.exists():
        raise RuntimeError(f"No safetensors weights file in {source_dir}")

    sd: dict[str, torch.Tensor] = {}
    with safe_open(str(sf_path), framework="pt", device="cpu") as f:
        meta = f.metadata() or {}
        is_q8 = meta.get("format") == "genmai-quantized-out-in"
        keys = list(f.keys())

        if is_q8:
            bits = int(meta.get("bits", "0"))
            group_size = int(meta.get("group_size", "0"))
            if bits != 8 or group_size != 64:
                raise RuntimeError(f"Unsupported quantized format: bits={bits}, group_size={group_size}")

            key_set = set(keys)
            for k in keys:
                if k.endswith(".scales") or k.endswith(".biases"):
                    continue
                t = f.get_tensor(k)
                full_k = k if k.startswith("transformer.") else f"transformer.{k}"
                sc_k = f"{k}.scales"
                bi_k = f"{k}.biases"
                if sc_k in key_set and bi_k in key_set:
                    # Stored as packed U32 [out_rows, in_cols // 4] -> little-endian uint8 [out_rows, in_cols].
                    q_u8 = t.contiguous().view(torch.uint8)
                    out_rows, in_cols = q_u8.shape
                    scales = f.get_tensor(sc_k).to(torch.float32)
                    biases = f.get_tensor(bi_k).to(torch.float32)
                    w_out_in = (
                        q_u8.to(torch.float32).reshape(out_rows, in_cols // group_size, group_size)
                        * scales.unsqueeze(-1)
                        + biases.unsqueeze(-1)
                    ).reshape(out_rows, in_cols)
                    # HuggingFace GPT2LMHeadModel Conv1D stores weights as [in_features, out_features].
                    sd[full_k] = w_out_in.t().contiguous()
                else:
                    sd[full_k] = t.to(torch.float32)
        else:
            for k in keys:
                full_k = k if k.startswith("transformer.") or k == "lm_head.weight" else f"transformer.{k}"
                sd[full_k] = f.get_tensor(k).to(torch.float32)

    if "lm_head.weight" not in sd and "transformer.wte.weight" in sd:
        sd["lm_head.weight"] = sd["transformer.wte.weight"]
    return sd


def cmd_eval(source_dir: Path, prompts_path: Path, out_path: Path) -> int:
    import numpy as np
    from tokenizers import Tokenizer
    import torch
    from transformers import GPT2Config, GPT2LMHeadModel

    tok = Tokenizer.from_file(str(source_dir / "tokenizer.json"))
    cfg_dict = json.loads((source_dir / "config.json").read_text(encoding="utf-8"))
    cfg = GPT2Config(
        vocab_size=int(cfg_dict["vocab_size"]),
        n_positions=int(cfg_dict.get("n_positions", cfg_dict.get("n_ctx", 1024))),
        n_embd=int(cfg_dict["n_embd"]),
        n_layer=int(cfg_dict["n_layer"]),
        n_head=int(cfg_dict["n_head"]),
        n_inner=int(cfg_dict.get("n_inner") or cfg_dict.get("feed_forward_length") or 4 * int(cfg_dict["n_embd"])),
        activation_function=str(cfg_dict.get("activation_function", "gelu_new")),
        layer_norm_epsilon=float(cfg_dict.get("layer_norm_epsilon", 1e-5)),
        bos_token_id=int(cfg_dict.get("bos_token_id", 2)),
        eos_token_id=int(cfg_dict.get("eos_token_id", 3)),
        tie_word_embeddings=True,
    )

    model = GPT2LMHeadModel(cfg).to(torch.float32)
    f32_sd = _load_gpt2_state_dict(source_dir)
    missing, unexpected = model.load_state_dict(f32_sd, strict=True)
    if missing or unexpected:
        raise RuntimeError(f"State dict mismatch: missing={missing}, unexpected={unexpected}")
    model.eval()

    prompts = [ln for ln in prompts_path.read_text(encoding="utf-8").splitlines() if ln]
    with out_path.open("wb") as f, torch.inference_mode():
        for idx, prompt in enumerate(prompts):
            ids = tok.encode(prompt, add_special_tokens=False).ids
            if not ids:
                raise RuntimeError(f"Prompt {idx} encoded to 0 tokens")
            inp = torch.tensor([ids], dtype=torch.long)
            out = model(input_ids=inp, use_cache=False)
            logits = out.logits[0, -1].to(torch.float32).contiguous().numpy()
            if logits.shape != (cfg.vocab_size,):
                raise RuntimeError(f"Unexpected logits shape {logits.shape}")
            argmax_id = int(np.argmax(logits))
            f.write(struct.pack("<II", len(ids), argmax_id))
            f.write(struct.pack(f"<{len(ids)}I", *ids))
            f.write(logits.astype("<f4", copy=False).tobytes())
    print(f"GPT-2 Python reference evaluated {len(prompts)} prompts -> {out_path}")
    return 0


def main(argv: list[str]) -> int:
    if len(argv) != 4 or argv[0] not in ("eval", "tokenize"):
        print("usage: gpt2_ref.py <eval|tokenize> SOURCE_DIR IN_PATH OUT_PATH", file=sys.stderr)
        return 2
    mode = argv[0]
    source_dir = Path(argv[1])
    in_path = Path(argv[2])
    out_path = Path(argv[3])
    if mode == "eval":
        return cmd_eval(source_dir, in_path, out_path)
    return cmd_tokenize(source_dir, in_path, out_path)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

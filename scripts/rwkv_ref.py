#!/usr/bin/env python3
"""Full-precision reference evaluator for nagamochi-v1-stage2 (RWKV-7) using the
published modeling_rwkv7.py and tokenizer.json from the pinned revision (design 8.8)."""
from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import struct
import sys
import types


def load_rwkv7_modules(source_dir: Path):
    """Load configuration_rwkv7.py and modeling_rwkv7.py from the SHA-256-verified source dir."""
    pkg_name = "_konbu_rwkv7_ref"
    pkg = types.ModuleType(pkg_name)
    pkg.__path__ = [str(source_dir)]
    sys.modules[pkg_name] = pkg

    cfg_spec = importlib.util.spec_from_file_location(
        f"{pkg_name}.configuration_rwkv7",
        source_dir / "configuration_rwkv7.py",
    )
    assert cfg_spec and cfg_spec.loader
    cfg_mod = importlib.util.module_from_spec(cfg_spec)
    sys.modules[cfg_spec.name] = cfg_mod
    cfg_spec.loader.exec_module(cfg_mod)

    mod_spec = importlib.util.spec_from_file_location(
        f"{pkg_name}.modeling_rwkv7",
        source_dir / "modeling_rwkv7.py",
    )
    assert mod_spec and mod_spec.loader
    model_mod = importlib.util.module_from_spec(mod_spec)
    sys.modules[mod_spec.name] = model_mod
    mod_spec.loader.exec_module(model_mod)
    return cfg_mod, model_mod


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


def cmd_eval(source_dir: Path, prompts_path: Path, out_path: Path) -> int:
    import numpy as np
    from safetensors.torch import load_file
    from tokenizers import Tokenizer
    import torch

    tok = Tokenizer.from_file(str(source_dir / "tokenizer.json"))
    cfg_mod, model_mod = load_rwkv7_modules(source_dir)

    cfg_dict = json.loads((source_dir / "config.json").read_text(encoding="utf-8"))
    # Full-precision reference: float32 weights, float32 state, exact eager recurrence.
    cfg_dict["dtype"] = "float32"
    cfg_dict["wkv_state_dtype"] = "float32"
    cfg_dict["wkv_implementation"] = "eager"
    cfg = cfg_mod.Rwkv7Config(**cfg_dict)

    model = model_mod.Rwkv7ForCausalLM(cfg)
    raw_sd = load_file(str(source_dir / "model.safetensors"), device="cpu")
    f32_sd = {k: v.to(torch.float32) for k, v in raw_sd.items()}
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
            out = model(input_ids=inp, use_cache=False, logits_to_keep=1)
            logits = out.logits[0, -1].to(torch.float32).contiguous().numpy()
            if logits.shape != (cfg.vocab_size,):
                raise RuntimeError(f"Unexpected logits shape {logits.shape}")
            argmax_id = int(np.argmax(logits))
            f.write(struct.pack("<II", len(ids), argmax_id))
            f.write(struct.pack(f"<{len(ids)}I", *ids))
            f.write(logits.astype("<f4", copy=False).tobytes())
    print(f"RWKV-7 Python reference evaluated {len(prompts)} prompts -> {out_path}")
    return 0


def main(argv: list[str]) -> int:
    if len(argv) != 4 or argv[0] not in ("eval", "tokenize"):
        print("usage: rwkv_ref.py <eval|tokenize> SOURCE_DIR IN_PATH OUT_PATH", file=sys.stderr)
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

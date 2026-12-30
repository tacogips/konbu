"""Full-precision reference parity check for konbu models (design 8.8)."""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import math
from pathlib import Path
from raven_output import output as raven_output
import shutil
import struct
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from odin_paths import build_dir  # noqa: E402

MANIFEST_PATH = ROOT / "models" / "models.json"
PROMPTS_PATH = ROOT / "tests" / "model" / "parity_prompts.txt"
PLAIN_SHARDS = 6
EVAL_WORKERS = 6
TOLERANCES_PATH = ROOT / "tests" / "model" / "tolerances.json"
PARITY_REQS_PATH = ROOT / "tests" / "model" / "parity-requirements.txt"
LLAMA_BUILD_REQS_PATH = ROOT / "tests" / "model" / "llama-build-requirements.txt"
LLAMA_REF_SRC = ROOT / "tests" / "model" / "llama_ref.cpp"
RWKV_REF_SCRIPT = ROOT / "scripts" / "rwkv_ref.py"
GPT2_REF_SCRIPT = ROOT / "scripts" / "gpt2_ref.py"
LLAMA_REPO = raven_output(ROOT) / "downloads" / "llama.cpp-azookey"
LLAMA_BUILD = raven_output(ROOT) / "tools" / "llama-ref-build"
LLAMA_BIN = raven_output(ROOT) / "tools" / "llama-ref-eval"
LLAMA_BUILD_VENV = raven_output(ROOT) / "tools" / "llama-build-venv"
PARITY_VENV = raven_output(ROOT) / "tools" / "parity-venv"
PARITY_DIR = raven_output(ROOT) / "parity"
VOCAB_SIZE = 6000


def load_manifest_models(manifest_path: Path = MANIFEST_PATH) -> list[dict]:
    """Load the ordered model entries from models/models.json."""
    data = json.loads(manifest_path.read_text(encoding="utf-8"))
    models = data.get("models")
    if not isinstance(models, list) or not models:
        raise RuntimeError(f"Manifest {manifest_path} contains no models")
    return models


def manifest_model_names(manifest_path: Path = MANIFEST_PATH) -> list[str]:
    return [str(m["name"]) for m in load_manifest_models(manifest_path)]


def resolve_models_arg(target: str, manifest_path: Path = MANIFEST_PATH) -> list[str]:
    if target == "all":
        return manifest_model_names(manifest_path)
    return [target]


def manifest_adapter_for_model(model_name: str, manifest_path: Path = MANIFEST_PATH) -> str:
    for entry in load_manifest_models(manifest_path):
        if entry.get("name") == model_name:
            adapter = str(entry.get("adapter", ""))
            if not adapter:
                raise RuntimeError(f"Manifest entry for {model_name!r} has empty adapter")
            return adapter
    raise RuntimeError(f"Model {model_name!r} not found in manifest {manifest_path}")


def _prepare_zenz_reference(
    model_root: Path,
    source_dir: Path,
    out_dir: Path,
    ref_bin: Path,
) -> tuple[dict[str, int], Path, Path, Path, list[str]]:
    ref_gguf = model_root / "ref-f32.gguf"
    ensure_llama_reference(source_dir, ref_gguf)
    run([str(LLAMA_BIN), "eval", str(ref_gguf), str(PROMPTS_PATH), str(ref_bin)])
    vocab = json.loads((source_dir / "vocab.json").read_text(encoding="utf-8"))
    chars_in = out_dir / "chars.txt"
    ref_chars_out = out_dir / "ref_chars.txt"
    odin_chars_out = out_dir / "odin_chars.txt"
    ref_tok_cmd = [str(LLAMA_BIN), "tokenize", str(ref_gguf), str(chars_in), str(ref_chars_out)]
    return vocab, chars_in, ref_chars_out, odin_chars_out, ref_tok_cmd


def _prepare_rwkv_reference(
    model_root: Path,
    source_dir: Path,
    out_dir: Path,
    ref_bin: Path,
) -> tuple[dict[str, int], Path, Path, Path, list[str]]:
    _ = model_root
    py = ensure_parity_venv()
    if not ref_bin.exists():
        run([str(py), str(RWKV_REF_SCRIPT), "eval", str(source_dir), str(PROMPTS_PATH), str(ref_bin)])
    vocab = json.loads((source_dir / "tokenizer.json").read_text(encoding="utf-8"))["model"]["vocab"]
    chars_in = out_dir / "chars.txt"
    ref_chars_out = out_dir / "ref_chars.txt"
    odin_chars_out = out_dir / "odin_chars.txt"
    ref_tok_cmd = [str(py), str(RWKV_REF_SCRIPT), "tokenize", str(source_dir), str(chars_in), str(ref_chars_out)]
    return vocab, chars_in, ref_chars_out, odin_chars_out, ref_tok_cmd


def _prepare_gpt2_reference(
    model_root: Path,
    source_dir: Path,
    out_dir: Path,
    ref_bin: Path,
) -> tuple[dict[str, int], Path, Path, Path, list[str]]:
    _ = model_root
    py = ensure_parity_venv()
    if not ref_bin.exists():
        run([str(py), str(GPT2_REF_SCRIPT), "eval", str(source_dir), str(PROMPTS_PATH), str(ref_bin)])
    vocab = json.loads((source_dir / "tokenizer.json").read_text(encoding="utf-8"))["model"]["vocab"]
    chars_in = out_dir / "chars.txt"
    ref_chars_out = out_dir / "ref_chars.txt"
    odin_chars_out = out_dir / "odin_chars.txt"
    ref_tok_cmd = [str(py), str(GPT2_REF_SCRIPT), "tokenize", str(source_dir), str(chars_in), str(ref_chars_out)]
    return vocab, chars_in, ref_chars_out, odin_chars_out, ref_tok_cmd


REFERENCE_HANDLERS = {
    "zenz-hc4": _prepare_zenz_reference,
    "rwkv7": _prepare_rwkv_reference,
    "gpt2": _prepare_gpt2_reference,
}


def get_reference_handler(adapter: str):
    handler = REFERENCE_HANDLERS.get(adapter)
    if handler is None:
        known = ", ".join(sorted(REFERENCE_HANDLERS))
        raise RuntimeError(f"Unsupported adapter {adapter!r} for reference parity (known: {known})")
    return handler


def run(cmd: list[str], **kwargs) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, check=True, **kwargs)


def check_linked_libraries(binary: Path) -> list[str]:
    """Verify konbu binary links only system libraries and no general inference runtime."""
    out = subprocess.check_output(["/usr/bin/otool", "-L", str(binary)], text=True)
    libs: list[str] = []
    forbidden = ("llama", "ggml", "onnx", "torch", "mlx", "tensorflow", "tokenizers")
    for line in out.splitlines()[1:]:
        lib = line.strip().split(" ", 1)[0]
        if not lib:
            continue
        libs.append(lib)
        low = lib.lower()
        if any(bad in low for bad in forbidden):
            raise RuntimeError(f"Forbidden inference runtime linked into {binary}: {lib}")
        if not (lib.startswith("/System/Library/Frameworks/") or lib.startswith("/usr/lib/")):
            raise RuntimeError(f"Non-system library linked into {binary}: {lib}")
    return libs


def ensure_parity_venv() -> Path:
    """Ensure .raven/tools/parity-venv is provisioned from hash-pinned parity-requirements.txt."""
    if not PARITY_REQS_PATH.exists():
        raise RuntimeError(f"Missing pinned requirements file: {PARITY_REQS_PATH}")
    lock_sha = hashlib.sha256(PARITY_REQS_PATH.read_bytes()).hexdigest()
    py = PARITY_VENV / "bin" / "python"
    stamp = PARITY_VENV / ".lock.sha256"

    if py.exists() and stamp.exists() and stamp.read_text(encoding="utf-8").strip() == lock_sha:
        rc = subprocess.run(
            [str(py), "-c", "import numpy, torch, safetensors, transformers, tokenizers"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        ).returncode
        if rc == 0:
            return py

    uv = shutil.which("uv")
    if not uv:
        raise RuntimeError("uv is required to build .raven/tools/parity-venv with pinned hashes")
    PARITY_VENV.parent.mkdir(parents=True, exist_ok=True)
    if not py.exists():
        run([uv, "venv", str(PARITY_VENV), "--python", "3.13"])
    run([
        uv, "pip", "sync",
        "--python", str(py),
        "--require-hashes",
        str(PARITY_REQS_PATH),
    ])
    stamp.write_text(lock_sha + "\n", encoding="utf-8")
    return py


def ensure_llama_build_tools(
    *,
    venv_dir: Path | None = None,
    reqs_path: Path | None = None,
) -> tuple[str, str | None]:
    """Return (cmake_bin, ninja_bin), provisioning a hash-pinned venv under .raven/tools if needed."""
    vdir = LLAMA_BUILD_VENV if venv_dir is None else venv_dir
    rpath = LLAMA_BUILD_REQS_PATH if reqs_path is None else reqs_path
    if not rpath.exists():
        raise RuntimeError(f"Missing pinned llama build requirements file: {rpath}")

    lock_sha = hashlib.sha256(rpath.read_bytes()).hexdigest()
    cmake = vdir / "bin" / "cmake"
    ninja = vdir / "bin" / "ninja"
    py = vdir / "bin" / "python"
    stamp = vdir / ".lock.sha256"

    if cmake.exists() and stamp.exists() and stamp.read_text(encoding="utf-8").strip() == lock_sha:
        return str(cmake), (str(ninja) if ninja.exists() else None)

    sys_cmake = shutil.which("cmake")
    if sys_cmake:
        return sys_cmake, shutil.which("ninja")

    uv = shutil.which("uv")
    if not uv:
        raise RuntimeError("cmake is not on PATH and uv is unavailable to provision .raven/tools/llama-build-venv")
    vdir.parent.mkdir(parents=True, exist_ok=True)
    if not py.exists():
        run([uv, "venv", str(vdir), "--python", "3.13"])
    run([
        uv, "pip", "sync",
        "--python", str(py),
        "--require-hashes",
        str(rpath),
    ])
    if not cmake.exists():
        raise RuntimeError(f"Provisioned {vdir} did not provide cmake")
    stamp.write_text(lock_sha + "\n", encoding="utf-8")
    return str(cmake), (str(ninja) if ninja.exists() else None)


def ensure_llama_reference(model_source_dir: Path, ref_gguf: Path) -> None:
    if not LLAMA_REPO.exists():
        raise RuntimeError(f"Pinned llama.cpp-azookey missing at {LLAMA_REPO}")

    required_libs = [
        LLAMA_BUILD / "src" / "libllama.a",
        LLAMA_BUILD / "ggml" / "src" / "libggml.a",
        LLAMA_BUILD / "ggml" / "src" / "libggml-cpu.a",
        LLAMA_BUILD / "ggml" / "src" / "ggml-blas" / "libggml-blas.a",
        LLAMA_BUILD / "ggml" / "src" / "libggml-base.a",
    ]
    if not all(p.exists() for p in required_libs):
        cmake_bin, ninja_bin = ensure_llama_build_tools()
        LLAMA_BUILD.parent.mkdir(parents=True, exist_ok=True)
        gen_args = ["-G", "Ninja", f"-DCMAKE_MAKE_PROGRAM={ninja_bin}"] if ninja_bin else []
        run([
            cmake_bin, "-S", str(LLAMA_REPO), "-B", str(LLAMA_BUILD),
            *gen_args,
            "-DCMAKE_BUILD_TYPE=Release",
            "-DBUILD_SHARED_LIBS=OFF",
            "-DGGML_METAL=OFF",
            "-DLLAMA_BUILD_TESTS=OFF",
            "-DLLAMA_BUILD_EXAMPLES=OFF",
            "-DLLAMA_BUILD_SERVER=OFF",
            "-DLLAMA_BUILD_COMMON=OFF",
        ])
        run([cmake_bin, "--build", str(LLAMA_BUILD), "--target", "llama", "-j", "4"])

    if not LLAMA_BIN.exists() or LLAMA_BIN.stat().st_mtime < LLAMA_REF_SRC.stat().st_mtime:
        LLAMA_BIN.parent.mkdir(parents=True, exist_ok=True)
        tmp_bin = LLAMA_BIN.with_suffix(".tmp")
        run([
            "clang++", "-O2", "-std=c++17", str(LLAMA_REF_SRC),
            f"-I{LLAMA_REPO / 'include'}",
            f"-I{LLAMA_REPO / 'ggml' / 'include'}",
            *(str(p) for p in required_libs),
            "-framework", "Accelerate", "-lpthread",
            "-o", str(tmp_bin),
        ])
        tmp_bin.replace(LLAMA_BIN)

    if not ref_gguf.exists():
        py = ensure_parity_venv()
        tmp_gguf = ref_gguf.with_suffix(".gguf.tmp")
        run([
            str(py), str(LLAMA_REPO / "convert_hf_to_gguf.py"),
            str(model_source_dir),
            "--outtype", "f32",
            "--outfile", str(tmp_gguf),
        ])
        tmp_gguf.rename(ref_gguf)


def load_eval_bin(
    path: Path,
    expected_vocab_size: int = VOCAB_SIZE,
    expected_prompts: int | None = None,
) -> list[tuple[list[int], int, list[float]]]:
    import array

    if expected_vocab_size <= 0:
        raise ValueError(f"invalid expected_vocab_size={expected_vocab_size}")
    recs = []
    rec_idx = 0
    with path.open("rb") as f:
        while True:
            hdr = f.read(8)
            if not hdr:
                break
            if len(hdr) != 8:
                raise ValueError(f"{path}: truncated header at record {rec_idx} (got {len(hdr)} of 8 bytes)")
            n, argmax_id = struct.unpack("<II", hdr)
            if n == 0:
                raise ValueError(f"{path}: empty token sequence at record {rec_idx}")
            if argmax_id >= expected_vocab_size:
                raise ValueError(
                    f"{path}: argmax_id={argmax_id} out of range [0, {expected_vocab_size}) at record {rec_idx}"
                )
            tok_need = 4 * n
            tok_raw = f.read(tok_need)
            if len(tok_raw) != tok_need:
                raise ValueError(
                    f"{path}: truncated token ids at record {rec_idx} (got {len(tok_raw)} of {tok_need} bytes)"
                )
            toks = list(struct.unpack(f"<{n}I", tok_raw))
            for tid in toks:
                if tid >= expected_vocab_size:
                    raise ValueError(
                        f"{path}: token id {tid} out of range [0, {expected_vocab_size}) at record {rec_idx}"
                    )
            logit_need = 4 * expected_vocab_size
            logit_raw = f.read(logit_need)
            if len(logit_raw) != logit_need:
                raise ValueError(
                    f"{path}: truncated logits at record {rec_idx} (got {len(logit_raw)} of {logit_need} bytes)"
                )
            logits = array.array("f")
            logits.frombytes(logit_raw)
            if len(logits) != expected_vocab_size:
                raise ValueError(
                    f"{path}: decoded {len(logits)} logits, expected {expected_vocab_size} at record {rec_idx}"
                )
            recs.append((toks, argmax_id, logits))
            rec_idx += 1
    if not recs:
        raise ValueError(f"{path}: eval binary contains 0 records")
    if expected_prompts is not None and len(recs) != expected_prompts:
        raise ValueError(f"{path}: record count {len(recs)} != expected {expected_prompts}")
    return recs


def compare_eval(
    name: str,
    ref_recs,
    test_recs,
    tol: float,
    *,
    expected_prompts: int | None = None,
    expected_vocab_size: int | None = None,
) -> dict:
    if not ref_recs or not test_recs:
        raise RuntimeError(f"{name}: empty record list (ref={len(ref_recs)}, test={len(test_recs)})")
    if expected_prompts is not None:
        if len(ref_recs) != expected_prompts:
            raise RuntimeError(f"{name}: reference record count {len(ref_recs)} != expected {expected_prompts}")
        if len(test_recs) != expected_prompts:
            raise RuntimeError(f"{name}: candidate record count {len(test_recs)} != expected {expected_prompts}")
    if len(ref_recs) != len(test_recs):
        raise RuntimeError(f"{name}: record count mismatch {len(ref_recs)} vs {len(test_recs)}")

    tok_mismatches = 0
    argmax_mismatches = 0
    non_finite = 0
    max_diff = 0.0
    worst_prompt = -1

    for idx, ((tr, ar, lr), (tt, at, lt)) in enumerate(zip(ref_recs, test_recs)):
        if len(tr) == 0 or len(tt) == 0:
            raise RuntimeError(f"{name}: empty token sequence at prompt {idx} (ref={len(tr)}, test={len(tt)})")
        if len(lr) == 0 or len(lt) == 0:
            raise RuntimeError(f"{name}: empty logits at prompt {idx} (ref={len(lr)}, test={len(lt)})")
        if expected_vocab_size is not None:
            if len(lr) != expected_vocab_size or len(lt) != expected_vocab_size:
                raise RuntimeError(
                    f"{name}: logit length mismatch at prompt {idx}: ref={len(lr)} test={len(lt)} expected={expected_vocab_size}"
                )
        if len(lr) != len(lt):
            raise RuntimeError(f"{name}: logit length mismatch at prompt {idx}: ref={len(lr)} vs test={len(lt)}")
        if not (0 <= ar < len(lr)) or not (0 <= at < len(lt)):
            raise RuntimeError(f"{name}: argmax out of range at prompt {idx}: ref={ar}/{len(lr)} test={at}/{len(lt)}")
        if tr != tt:
            tok_mismatches += 1
            if tok_mismatches <= 5:
                print(f"  [{name}] token mismatch prompt {idx}: {tr} != {tt}", file=sys.stderr)

        local_max = 0.0
        top1 = -1e30
        top2 = -1e30
        for vr, vt in zip(lr, lt):
            if not (math.isfinite(vr) and math.isfinite(vt)):
                non_finite += 1
                local_max = math.inf
                continue
            d = abs(vr - vt)
            if d > local_max:
                local_max = d
            if vr > top1:
                top2 = top1
                top1 = vr
            elif vr > top2:
                top2 = vr
        if local_max > max_diff:
            max_diff = local_max
            worst_prompt = idx

        if ar != at and (top1 - top2) > tol:
            argmax_mismatches += 1
            if argmax_mismatches <= 5:
                print(
                    f"  [{name}] argmax mismatch prompt {idx}: ref={ar} test={at} gap={top1 - top2:.6e} diff={local_max:.6e}",
                    file=sys.stderr,
                )

    passed = tok_mismatches == 0 and argmax_mismatches == 0 and non_finite == 0 and max_diff <= tol
    print(
        f"{name:26s}: prompts={len(ref_recs)} tok_mis={tok_mismatches} "
        f"argmax_mis={argmax_mismatches} non_fin={non_finite} max_diff={max_diff:.6e} (worst={worst_prompt}, tol={tol:.6e}) "
        f"[{'PASS' if passed else 'FAIL'}]"
    )
    return {
        "prompts": len(ref_recs),
        "token_mismatches": tok_mismatches,
        "argmax_mismatches": argmax_mismatches,
        "non_finite": non_finite,
        "max_diff": max_diff,
        "worst_prompt": worst_prompt,
        "tolerance": tol,
        "passed": passed,
    }


def bytes_to_unicode() -> dict[int, str]:
    bs = (
        list(range(ord("!"), ord("~") + 1))
        + list(range(ord("¡"), ord("¬") + 1))
        + list(range(ord("®"), ord("ÿ") + 1))
    )
    cs = bs[:]
    n = 0
    for b in range(256):
        if b not in bs:
            bs.append(b)
            cs.append(256 + n)
            n += 1
    return dict(zip(bs, [chr(c) for c in cs]))


def build_vocab_and_oov_chars(vocab: dict[str, int]) -> tuple[list[str], list[str]]:
    u2b = {v: k for k, v in bytes_to_unicode().items()}
    vocab_chars: list[str] = []
    for tok, tid in sorted(vocab.items(), key=lambda kv: kv[1]):
        if tid < 4:
            continue
        raw = bytes(u2b[c] for c in tok)
        try:
            s = raw.decode("utf-8")
            if len(s) == 1 and s not in ("\n", "\r"):
                vocab_chars.append(s)
        except UnicodeDecodeError:
            pass

    vocab_set = set(vocab_chars)
    oov_candidates = [
        " ", "\t", "\u3000", "\uee00", "\uee01", "\uee02", "\uee07", "\uee08",
        "鬱", "龜", "龘", "𠀋", "𡈽", "𪚲", "😀", "🚀", "🇯", "🍣", "☕",
        "é", "ü", "ñ", "ß", "Ω", "Ж", "한", "글", "א", "ع", "€", "™", "±",
    ]
    oov_chars = [c for c in oov_candidates if c not in vocab_set]
    return vocab_chars, oov_chars


def verify_tokenizer_parity(
    model_name: str,
    konbu_model_bin: Path,
    model_dir: Path,
    vocab: dict[str, int],
    ref_tokenize_cmd: list[str],
    chars_in: Path,
    ref_out: Path,
    odin_out: Path,
) -> dict:
    vocab_chars, oov_chars = build_vocab_and_oov_chars(vocab)
    all_chars = vocab_chars + oov_chars
    chars_in.write_text("\n".join(all_chars) + "\n", encoding="utf-8")

    run(ref_tokenize_cmd)
    run([
        str(konbu_model_bin), "tokenize", model_name,
        "--dir", str(model_dir),
        "--in", str(chars_in),
        "--out", str(odin_out),
    ])

    ref_lines = ref_out.read_text(encoding="utf-8").splitlines()
    odin_lines = odin_out.read_text(encoding="utf-8").splitlines()
    if len(ref_lines) != len(all_chars) or len(odin_lines) != len(all_chars):
        raise RuntimeError(f"Tokenizer line count mismatch: {len(ref_lines)} vs {len(odin_lines)} vs {len(all_chars)}")

    mismatches = 0
    for ch, rl, ol in zip(all_chars, ref_lines, odin_lines):
        if rl != ol:
            mismatches += 1
            if mismatches <= 10:
                print(f"  [tokenizer] mismatch on {ch!r} (U+{ord(ch):04X}): ref={rl!r} odin={ol!r}", file=sys.stderr)

    passed = mismatches == 0
    print(
        f"tokenizer_chars           : vocab={len(vocab_chars)} oov={len(oov_chars)} "
        f"total={len(all_chars)} mismatches={mismatches} [{'PASS' if passed else 'FAIL'}]"
    )
    return {
        "vocab_chars": len(vocab_chars),
        "oov_chars": len(oov_chars),
        "total_chars": len(all_chars),
        "mismatches": mismatches,
        "passed": passed,
    }


def _prepare_model_parity(
    model_name: str,
    model_dir: Path,
    konbu_model_bin: Path,
    tols_all: dict,
    record_only: bool,
    manifest_path: Path,
) -> dict | None:
    model_root = model_dir / model_name
    weights_path = model_root / "konbu.weights"
    source_dir = model_root / "source"
    has_source_sf = (source_dir / "model.safetensors").exists() or (source_dir / "model-8bit.safetensors").exists()
    if not weights_path.exists() or not has_source_sf:
        print(f"Missing model weights or source in {model_root}; run `mise run model:fetch {model_name}` first.", file=sys.stderr)
        return None

    if not record_only:
        if model_name not in tols_all:
            print(f"No tolerances recorded for {model_name} in {TOLERANCES_PATH}", file=sys.stderr)
            return None
        entry = tols_all[model_name]
        cap = float(entry["cap"])
        tols = entry["tolerances"]
        for k, v in tols.items():
            if float(v) > cap:
                print(f"Tolerance {k}={v} exceeds cap {cap}", file=sys.stderr)
                return None
    else:
        tols = {
            "ref_vs_accelerate": 0.05,
            "ref_vs_plain": 0.05,
            "ref_vs_metal": 0.05,
            "accelerate_vs_plain": 0.05,
            "fresh_vs_reused": 0.05,
            "metal_fresh_vs_reuse": 0.05,
        }

    prompts = [ln for ln in PROMPTS_PATH.read_text(encoding="utf-8").splitlines() if ln]
    if len(prompts) < 200:
        print(f"Need at least 200 prompts in {PROMPTS_PATH}, found {len(prompts)}", file=sys.stderr)
        return None

    out_dir = PARITY_DIR / model_name
    out_dir.mkdir(parents=True, exist_ok=True)
    ref_bin = out_dir / "ref.bin"
    acc_fresh_bin = out_dir / "acc_fresh.bin"
    acc_reuse_bin = out_dir / "acc_reuse.bin"
    plain_fresh_bin = out_dir / "plain_fresh.bin"
    plain_reuse_bin = out_dir / "plain_reuse.bin"
    metal_fresh_bin = out_dir / "metal_fresh.bin"
    metal_reuse_bin = out_dir / "metal_reuse.bin"

    adapter_name = manifest_adapter_for_model(model_name, manifest_path)
    ref_handler = get_reference_handler(adapter_name)
    vocab, chars_in, ref_chars_out, odin_chars_out, ref_tok_cmd = ref_handler(
        model_root, source_dir, out_dir, ref_bin
    )
    w_size = weights_path.stat().st_size
    plain_fresh_shards = write_prompt_shards(prompts, out_dir, "plain_fresh")
    # The gpt2 engine reuses only the state of the previous prompt. rwkv7 also keeps an older snapshot, so the
    # other families stay one run (they are small).
    plain_reuse_shards = (
        write_prompt_shards(prompts, out_dir, "plain_reuse", lead=1)
        if adapter_name == "gpt2" else [(PROMPTS_PATH, plain_reuse_bin, 0)]
    )
    eval_jobs = [
        # Priority tuple: lower runs first (the plain evaluations take longest).
        *(((1, -w_size), [str(konbu_model_bin), "parity-eval", model_name, "--dir", str(model_dir), "--backend", "plain", "--prompts", str(shard_in), "--out", str(shard_out)])
          for shard_in, shard_out, _ in plain_fresh_shards),
        *(((0, -w_size), [str(konbu_model_bin), "parity-eval", model_name, "--dir", str(model_dir), "--backend", "plain", "--reuse", "--prompts", str(shard_in), "--out", str(shard_out)])
          for shard_in, shard_out, _ in plain_reuse_shards),
        ((2, -w_size), [str(konbu_model_bin), "parity-eval", model_name, "--dir", str(model_dir), "--backend", "accelerate", "--prompts", str(PROMPTS_PATH), "--out", str(acc_fresh_bin)]),
        ((3, -w_size), [str(konbu_model_bin), "parity-eval", model_name, "--dir", str(model_dir), "--backend", "accelerate", "--reuse", "--prompts", str(PROMPTS_PATH), "--out", str(acc_reuse_bin)]),
        ((4, -w_size), [str(konbu_model_bin), "parity-eval", model_name, "--dir", str(model_dir), "--backend", "metal", "--prompts", str(PROMPTS_PATH), "--out", str(metal_fresh_bin)]),
        ((5, -w_size), [str(konbu_model_bin), "parity-eval", model_name, "--dir", str(model_dir), "--backend", "metal", "--reuse", "--prompts", str(PROMPTS_PATH), "--out", str(metal_reuse_bin)]),
    ]
    return {
        "model_name": model_name,
        "adapter_name": adapter_name,
        "model_dir": model_dir,
        "konbu_model_bin": konbu_model_bin,
        "tols": tols,
        "expected_n": len(prompts),
        "out_dir": out_dir,
        "ref_bin": ref_bin,
        "acc_fresh_bin": acc_fresh_bin,
        "acc_reuse_bin": acc_reuse_bin,
        "plain_fresh_bin": plain_fresh_bin,
        "plain_fresh_shards": plain_fresh_shards,
        "plain_reuse_shards": plain_reuse_shards,
        "plain_reuse_bin": plain_reuse_bin,
        "metal_fresh_bin": metal_fresh_bin,
        "metal_reuse_bin": metal_reuse_bin,
        "vocab": vocab,
        "chars_in": chars_in,
        "ref_chars_out": ref_chars_out,
        "odin_chars_out": odin_chars_out,
        "ref_tok_cmd": ref_tok_cmd,
        "eval_jobs": eval_jobs,
    }


def write_prompt_shards(prompts: list[str], out_dir: Path, name: str, lead: int = 0) -> list[tuple[Path, Path, int]]:
    """Split the prompts into consecutive parts that are evaluated side by side.

    A fresh run starts every prompt from an empty state, so its parts are independent. A run that reuses the
    state of the previous prompt needs lead=1: each later part begins with the prompt before it, whose result
    is dropped, so every step from one prompt to the next is still evaluated with reused state.
    """
    size = -(-len(prompts) // PLAIN_SHARDS)
    shards = []
    for i in range(0, len(prompts), size):
        first = max(0, i - lead)
        shard_in, shard_out = (out_dir / f"{name}.{i // size}.{ext}" for ext in ("txt", "bin"))
        shard_in.write_text("\n".join(prompts[first:i + size]) + "\n", encoding="utf-8")
        shard_out.unlink(missing_ok=True)       # a result of an earlier run must not stand in for a missing one
        shards.append((shard_in, shard_out, i - first))
    return shards


def join_shards(shards: list[tuple[Path, Path, int]], out: Path) -> None:
    with out.open("wb") as whole:
        for _, shard_out, dropped in shards:
            data = shard_out.read_bytes()
            for _ in range(dropped):
                tokens = struct.unpack_from("<I", data)[0]
                data = data[8 + 4 * tokens + 4 * VOCAB_SIZE:]
            whole.write(data)


def _finalize_model_parity(
    prep: dict,
    libs: list[str],
    default_model_name: str | None = None,
) -> bool:
    model_name = prep["model_name"]
    adapter_name = prep["adapter_name"]
    tols = prep["tols"]
    expected_n = prep["expected_n"]
    out_dir = prep["out_dir"]
    print(f"\n=== Parity check: {model_name} (adapter={adapter_name}) ===")

    join_shards(prep["plain_fresh_shards"], prep["plain_fresh_bin"])
    if len(prep["plain_reuse_shards"]) > 1:
        join_shards(prep["plain_reuse_shards"], prep["plain_reuse_bin"])
    ref_recs = load_eval_bin(prep["ref_bin"], expected_vocab_size=VOCAB_SIZE, expected_prompts=expected_n)
    acc_f_recs = load_eval_bin(prep["acc_fresh_bin"], expected_vocab_size=VOCAB_SIZE, expected_prompts=expected_n)
    acc_r_recs = load_eval_bin(prep["acc_reuse_bin"], expected_vocab_size=VOCAB_SIZE, expected_prompts=expected_n)
    pln_f_recs = load_eval_bin(prep["plain_fresh_bin"], expected_vocab_size=VOCAB_SIZE, expected_prompts=expected_n)
    pln_r_recs = load_eval_bin(prep["plain_reuse_bin"], expected_vocab_size=VOCAB_SIZE, expected_prompts=expected_n)
    mtl_f_recs = load_eval_bin(prep["metal_fresh_bin"], expected_vocab_size=VOCAB_SIZE, expected_prompts=expected_n)
    mtl_r_recs = load_eval_bin(prep["metal_reuse_bin"], expected_vocab_size=VOCAB_SIZE, expected_prompts=expected_n)

    cmp_kw = {"expected_prompts": expected_n, "expected_vocab_size": VOCAB_SIZE}
    results = {
        "ref_vs_acc_fresh": compare_eval("ref vs acc_fresh", ref_recs, acc_f_recs, float(tols["ref_vs_accelerate"]), **cmp_kw),
        "ref_vs_acc_reuse": compare_eval("ref vs acc_reuse", ref_recs, acc_r_recs, float(tols["ref_vs_accelerate"]), **cmp_kw),
        "ref_vs_plain_fresh": compare_eval("ref vs plain_fresh", ref_recs, pln_f_recs, float(tols["ref_vs_plain"]), **cmp_kw),
        "ref_vs_plain_reuse": compare_eval("ref vs plain_reuse", ref_recs, pln_r_recs, float(tols["ref_vs_plain"]), **cmp_kw),
        "ref_vs_metal_fresh": compare_eval("ref vs metal_fresh", ref_recs, mtl_f_recs, float(tols["ref_vs_metal"]), **cmp_kw),
        "ref_vs_metal_reuse": compare_eval("ref vs metal_reuse", ref_recs, mtl_r_recs, float(tols["ref_vs_metal"]), **cmp_kw),
        "acc_fresh_vs_reuse": compare_eval("acc_fresh vs acc_reuse", acc_f_recs, acc_r_recs, float(tols["fresh_vs_reused"]), **cmp_kw),
        "plain_fresh_vs_reuse": compare_eval("plain_fresh vs plain_reuse", pln_f_recs, pln_r_recs, float(tols["fresh_vs_reused"]), **cmp_kw),
        "metal_fresh_vs_reuse": compare_eval("metal_fresh vs metal_reuse", mtl_f_recs, mtl_r_recs, float(tols["metal_fresh_vs_reuse"]), **cmp_kw),
        "acc_vs_plain": compare_eval("acc_fresh vs plain_fresh", acc_f_recs, pln_f_recs, float(tols["accelerate_vs_plain"]), **cmp_kw),
        "acc_vs_metal": compare_eval(
            "acc_fresh vs metal_fresh",
            acc_f_recs,
            mtl_f_recs,
            float(tols.get("accelerate_vs_metal", float(tols["ref_vs_accelerate"]) + float(tols["ref_vs_metal"]))),
            **cmp_kw,
        ),
    }

    tok_res = verify_tokenizer_parity(
        model_name, prep["konbu_model_bin"], prep["model_dir"], prep["vocab"],
        prep["ref_tok_cmd"], prep["chars_in"], prep["ref_chars_out"], prep["odin_chars_out"],
    )
    all_passed = all(r["passed"] for r in results.values()) and tok_res["passed"]
    largest_ref_diff_cpu = max(
        results["ref_vs_acc_fresh"]["max_diff"],
        results["ref_vs_acc_reuse"]["max_diff"],
        results["ref_vs_plain_fresh"]["max_diff"],
        results["ref_vs_plain_reuse"]["max_diff"],
    )
    largest_ref_diff_metal = max(
        results["ref_vs_metal_fresh"]["max_diff"],
        results["ref_vs_metal_reuse"]["max_diff"],
    )
    largest_ref_diff = max(largest_ref_diff_cpu, largest_ref_diff_metal)
    report = {
        "model": model_name,
        "linked_libraries": libs,
        "largest_ref_logit_diff": largest_ref_diff,
        "largest_ref_logit_diff_cpu": largest_ref_diff_cpu,
        "largest_ref_logit_diff_metal": largest_ref_diff_metal,
        "comparisons": results,
        "tokenizer": tok_res,
        "passed": all_passed,
    }
    report_path = out_dir / "report.json"
    report_path.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    if default_model_name is not None and model_name == default_model_name:
        (PARITY_DIR / "report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"Largest reference logit difference ({model_name}): cpu={largest_ref_diff_cpu:.6e}, metal={largest_ref_diff_metal:.6e} (report: {report_path})")
    return all_passed


def run_model_parity(
    model_name: str,
    model_dir: Path,
    konbu_model_bin: Path,
    libs: list[str],
    tols_all: dict,
    record_only: bool = False,
    manifest_path: Path = MANIFEST_PATH,
    default_model_name: str | None = None,
) -> bool:
    prep = _prepare_model_parity(model_name, model_dir, konbu_model_bin, tols_all, record_only, manifest_path)
    if prep is None:
        return False
    with ThreadPoolExecutor(max_workers=EVAL_WORKERS) as pool:
        futs = [pool.submit(run, cmd) for _, cmd in prep["eval_jobs"]]
        for fut in futs:
            fut.result()
    return _finalize_model_parity(prep, libs, default_model_name=default_model_name)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", default="zenz-v3.5-xsmall")
    parser.add_argument("--dir", type=Path, default=raven_output(ROOT) / "models")
    parser.add_argument("--manifest", type=Path, default=MANIFEST_PATH)
    parser.add_argument("--record-first-run", action="store_true", help="Measure first-run max diffs against cap 0.05 without requiring tolerances.json entry")
    args = parser.parse_args(argv)

    konbu_model_bin = build_dir(ROOT / "cmd" / "konbu-model") / "konbu-model"
    if not konbu_model_bin.exists():
        print(f"Missing {konbu_model_bin}; build cmd/konbu-model first.", file=sys.stderr)
        return 1

    libs = check_linked_libraries(konbu_model_bin)
    print(f"Linked libraries check PASS ({len(libs)} system libraries): {', '.join(libs)}")

    tols_all = json.loads(TOLERANCES_PATH.read_text(encoding="utf-8"))
    all_manifest_names = manifest_model_names(args.manifest)
    default_model_name = all_manifest_names[0]
    models = resolve_models_arg(args.model, args.manifest)

    prepped: list[dict] = []
    ok = True
    for m in models:
        prep = _prepare_model_parity(
            m,
            args.dir,
            konbu_model_bin,
            tols_all,
            record_only=args.record_first_run,
            manifest_path=args.manifest,
        )
        if prep is None:
            ok = False
        else:
            prepped.append(prep)

    if not ok:
        return 1

    # Schedule all parity-eval jobs across target models in one bounded pool,
    # launching the long single-threaded plain evaluations first to avoid serial tails.
    all_jobs: list[tuple[tuple[int, int], list[str]]] = []
    for prep in prepped:
        all_jobs.extend(prep["eval_jobs"])
    all_jobs.sort(key=lambda item: item[0])
    with ThreadPoolExecutor(max_workers=EVAL_WORKERS) as pool:
        futs = [pool.submit(run, cmd) for _, cmd in all_jobs]
        for fut in futs:
            fut.result()

    for prep in prepped:
        if not _finalize_model_parity(prep, libs, default_model_name=default_model_name):
            ok = False
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

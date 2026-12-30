"""Build .raven/raven-ir from vendor/raven/ir/cmd and write its Raven stamp.

Because the root `ir` link points to `vendor/raven/ir` while `examples/` was removed
in S01, building via `ir/cmd` resolves `../examples/gate_controller` in `ir_test.odin`
against the checkout root and fails on a fresh checkout. Building `vendor/raven/ir/cmd`
directly resolves that relative import inside `vendor/raven/` and produces the exact
worker binary and stamp expected by `bin/raven-ir`.
"""
from __future__ import annotations

import os
from pathlib import Path
from raven_output import output as raven_output
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
IR_DIR = ROOT / "ir"
VENDOR_IR_CMD = ROOT / "vendor" / "raven" / "ir" / "cmd"
WORKER = raven_output(ROOT) / "raven-ir"
STAMP = raven_output(ROOT) / "raven-ir.stamp"
IR_BUILD_FLAGS = "-o:minimal"
IR_ATTRIBUTE = "-custom-attribute:raven_checked,raven_wrap"

MASK64 = (1 << 64) - 1
FNV_OFFSET = 0xCBF29CE484222325
FNV_PRIME = 0x100000001B3


def fnv_bytes(h: int, data: bytes) -> int:
    for b in data:
        h = ((h ^ b) * FNV_PRIME) & MASK64
    return h


def fnv_string(h: int, s: str) -> int:
    h = fnv_bytes(h, s.encode("utf-8"))
    return fnv_bytes(h, b"\0")


def source_fingerprint() -> str:
    h = FNV_OFFSET
    h = fnv_string(h, IR_BUILD_FLAGS)
    h = fnv_string(h, IR_ATTRIBUTE)
    rels: list[str] = []
    for dirpath, _, filenames in os.walk(IR_DIR):
        base = Path(dirpath)
        for fn in filenames:
            if fn.endswith(".odin"):
                rels.append((base / fn).relative_to(IR_DIR).as_posix())
    rels.sort()
    for rel in rels:
        h = fnv_string(h, rel)
        h = fnv_string(h, (IR_DIR / rel).read_text(encoding="utf-8"))
    return f"{h:016x}"


def odin_fingerprint() -> str:
    odin_exe = shutil.which("odin") or "odin"
    out = subprocess.check_output([odin_exe, "version"], text=True).strip()
    h = fnv_string(FNV_OFFSET, out)
    return f"{h:016x}"


def binary_digest(path: Path) -> str:
    data = path.read_bytes()
    h = fnv_bytes(FNV_OFFSET, data)
    return f"{len(data)}:{h:016x}"


def parse_stamp(path: Path) -> dict[str, str]:
    res: dict[str, str] = {}
    if not path.is_file():
        return res
    for line in path.read_text(encoding="utf-8").splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            res[k.strip()] = v.strip()
    return res


def main() -> int:
    src = source_fingerprint()
    odin_fp = odin_fingerprint()

    if WORKER.is_file() and os.access(WORKER, os.X_OK):
        st = parse_stamp(STAMP)
        if st.get("src") == src and st.get("odin") == odin_fp and st.get("bin") == binary_digest(WORKER):
            return 0

    WORKER.parent.mkdir(parents=True, exist_ok=True)
    tmp_worker = WORKER.with_name(f"{WORKER.name}.new.{os.getpid()}")
    tmp_stamp = STAMP.with_name(f"{STAMP.name}.new.{os.getpid()}")
    try:
        subprocess.run(
            ["odin", "build", str(VENDOR_IR_CMD), f"-out:{tmp_worker}", IR_BUILD_FLAGS, IR_ATTRIBUTE],
            cwd=str(ROOT),
            check=True,
        )
        os.replace(tmp_worker, WORKER)
        b_dig = binary_digest(WORKER)
        tmp_stamp.write_text(f"src={src}\nodin={odin_fp}\nbin={b_dig}\n", encoding="utf-8")
        os.replace(tmp_stamp, STAMP)
    finally:
        for p in (tmp_worker, tmp_stamp):
            if p.exists():
                p.unlink()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

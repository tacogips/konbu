"""Fingerprint and build the Raven IR worker via `bin/raven ir build-worker`.

Matches `vendor/raven/cli/ir.odin`'s FNV-64a stamp format so `tool_identity.py`
can verify that the built IR worker matches `vendor/raven/ir`.
"""
from __future__ import annotations

import os
from pathlib import Path
from raven_output import output as raven_output
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
IR_DIR = ROOT / "vendor" / "raven" / "ir"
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
    for sub in ("", "args", "cmd", "kernel"):
        folder = IR_DIR / sub if sub else IR_DIR
        if not folder.is_dir():
            continue
        for entry in folder.iterdir():
            if entry.is_file() and entry.name.endswith(".odin") and not entry.name.endswith("_test.odin"):
                rels.append(entry.relative_to(IR_DIR).as_posix())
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
    return subprocess.run([str(ROOT / "bin" / "raven"), "ir", "build-worker"], cwd=str(ROOT)).returncode


if __name__ == "__main__":
    raise SystemExit(main())

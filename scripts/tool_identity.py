"""Name the Raven tools by what they are built from.

`bin/raven` holds no checkout path: scripts/build_raven.py installs the same bytes in every checkout with the same
sources and compiler, so its hash is its name. The IR worker contains the absolute path of its checkout. For it,
`identity` returns a hash of the source, the compiler and the build flags, but only while the stamp of the build says
that this very binary came from this very source. In every other case it returns the hash of the binary.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
import subprocess

import build_ir_worker as worker

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "bin" / "raven"


def file_hash(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_hash(folder: str, flags: str, root: Path = ROOT) -> str:
    compiler = subprocess.check_output(["odin", "version"], text=True).strip()
    h = hashlib.sha256(json.dumps([compiler, flags]).encode())
    for path in sorted((root / folder).rglob("*.odin")):
        h.update(json.dumps([path.relative_to(root).as_posix(), file_hash(path)]).encode())
    return h.hexdigest()


def identity(path: Path) -> str:
    """Empty when the tool is missing, like the hash that this replaces."""
    if not path.is_file():
        return ""
    try:
        if path.resolve() == worker.WORKER.resolve():
            found = worker.parse_stamp(worker.STAMP)
            now = dict(src=worker.source_fingerprint(), odin=worker.odin_fingerprint(), bin=worker.binary_digest(path))
            if found == now:
                return "source:" + source_hash("vendor/raven/ir", f"{worker.IR_BUILD_FLAGS} {worker.IR_ATTRIBUTE}")
    except (OSError, ValueError, subprocess.CalledProcessError):
        pass
    return file_hash(path)

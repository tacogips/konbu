"""Name the Raven tools by what they are built from.

An Odin binary contains the absolute path of its checkout, so the same source gives other bytes in every checkout
and a hash of the binary cannot be shared between them. `identity` returns a hash of the source, the compiler and
the build flags, but only while a stamp written by the build says that this very binary came from this very source.
In every other case it returns the hash of the binary.

Run as a script after the build: it writes the stamp of bin/raven. .raven/raven-ir has the stamp of
build_ir_worker.py, which the same function reads.
"""
from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
from raven_output import output as raven_output
import subprocess

import build_ir_worker as worker

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "bin" / "raven"
STAMP = raven_output(ROOT) / "raven-cli.stamp.json"
SOURCES = (
    "vendor/raven/cli",
    "vendor/raven/formal",
    "vendor/raven/support",
    "vendor/raven/reuse",
    "vendor/raven/quint-odin",
    "vendor/raven/ir",
)
FLAGS = "-o:size"


def file_hash(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_hash(folders: tuple[str, ...], flags: str, root: Path = ROOT) -> str:
    compiler = subprocess.check_output(["odin", "version"], text=True).strip()
    h = hashlib.sha256(json.dumps([compiler, flags]).encode())
    for folder in folders:
        for path in sorted((root / folder).rglob("*.odin")):
            h.update(json.dumps([path.relative_to(root).as_posix(), file_hash(path)]).encode())
    return h.hexdigest()


def stamp_cli(binary: Path = CLI, stamp: Path = STAMP, root: Path = ROOT) -> None:
    text = json.dumps({"binary": file_hash(binary), "source": source_hash(SOURCES, FLAGS, root)})
    new = stamp.with_name(f"{stamp.name}.{os.getpid()}")
    new.write_text(text + "\n", encoding="utf-8")
    os.replace(new, stamp)


def identity(path: Path, stamp: Path = STAMP, root: Path = ROOT) -> str:
    """Empty when the tool is missing, like the hash that this replaces."""
    if not path.is_file():
        return ""
    binary = file_hash(path)
    try:
        if path.resolve() == worker.WORKER.resolve():
            found = worker.parse_stamp(worker.STAMP)
            now = dict(src=worker.source_fingerprint(), odin=worker.odin_fingerprint(), bin=worker.binary_digest(path))
            if found == now:
                return "source:" + source_hash(("vendor/raven/ir",), f"{worker.IR_BUILD_FLAGS} {worker.IR_ATTRIBUTE}", root)
        else:
            found = json.loads(stamp.read_text(encoding="utf-8"))
            if found == {"binary": binary, "source": source_hash(SOURCES, FLAGS, root)}:
                return "source:" + found["source"]
    except (OSError, ValueError, subprocess.CalledProcessError):
        pass
    return binary


if __name__ == "__main__":
    stamp_cli()

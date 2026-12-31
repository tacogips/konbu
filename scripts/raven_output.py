"""Resolve the active checkout's output through the pinned Raven CLI."""
from contextlib import contextmanager
import tempfile
from functools import lru_cache
import os
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]


@lru_cache(maxsize=None)
def output(root=ROOT):
    root = Path(root).resolve()
    supplied = os.environ.get("RAVEN_OUTPUT_DIR") if root == ROOT else None
    if supplied:
        path = Path(supplied)
    else:
        env = os.environ.copy()
        env.pop("RAVEN_OUTPUT_DIR", None)
        path = Path(subprocess.check_output(
            [ROOT / "bin/raven", "home", "--create"], text=True, cwd=root, env=env
        ).rstrip("\n"))
    if not path.is_absolute() or not path.is_dir():
        raise ValueError(f"Invalid Raven output directory {path}")
    return path


@contextmanager
def linker_object(obj):
    """Odin splits -extra-linker-flags on spaces, including quoted paths."""
    (ROOT / "bin").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ROOT / "bin", prefix="link-") as folder:
        link = Path(folder) / "client.o"
        link.symlink_to(obj.resolve(strict=True))
        yield link.relative_to(ROOT)


if __name__ == "__main__":
    print(output())

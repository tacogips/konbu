#!/usr/bin/env python3
"""Build .raven/konbu-eval with release flags and publish it atomically.

Delegates to the shared stamped build helper in `scripts/stamped_build.py`.
Never caches evaluation scores.
"""
from __future__ import annotations

import argparse
from pathlib import Path
from raven_output import output as raven_output
import sys

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))
import stamped_build  # noqa: E402

EVAL_PKG = "cmd/konbu-eval"
OUT_BIN = raven_output(REPO_ROOT) / "konbu-eval"
STAMP_PATH = raven_output(REPO_ROOT) / "konbu-eval.stamp.json"
STAMP_SCHEMA_VERSION = stamped_build.STAMP_SCHEMA_VERSION
sha256_file = stamped_build.sha256_file
odin_version = stamped_build.odin_version
package_odin_files = stamped_build.package_odin_files


def stamp_is_current(
    flags: list[str],
    odin_ver: str,
    *,
    repo_root: Path = REPO_ROOT,
    eval_pkg: str = EVAL_PKG,
    out_bin: Path = OUT_BIN,
    stamp_path: Path = STAMP_PATH,
) -> bool:
    return stamped_build.stamp_is_current(
        eval_pkg,
        flags,
        odin_ver,
        repo_root=repo_root,
        out_bin=out_bin,
        stamp_path=stamp_path,
    )


def build_eval(
    *,
    force: bool = False,
    repo_root: Path = REPO_ROOT,
    eval_pkg: str = EVAL_PKG,
    out_bin: Path | None = None,
    stamp_path: Path | None = None,
    flags: list[str] | None = None,
) -> int:
    root = Path(repo_root).resolve()
    target_bin = Path(out_bin).resolve() if out_bin is not None else (raven_output(root) / "konbu-eval")
    return stamped_build.build_stamped(
        pkg=eval_pkg,
        out_bin=target_bin,
        stamp_path=stamp_path,
        flags=flags,
        release=True,
        force=force,
        repo_root=root,
        label="konbu-eval",
    )


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--force", action="store_true", help="Rebuild even if stamp matches")
    args = parser.parse_args(argv)
    return build_eval(force=args.force)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

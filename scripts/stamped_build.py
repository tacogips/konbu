#!/usr/bin/env python3
"""Shared stamped atomic builder for Odin executables (konbu-eval, konbu-model, ...).

Uses the compiler's own `-export-dependencies:json` source closure to skip
rebuilding when every input `.odin` source file, `#load` file, package file list,
compiler flag, `scripts/odin_flags.py`, Odin compiler version, and output binary
itself are unchanged. Publishes the binary and stamp atomically via `os.replace`.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))
import odin_flags  # noqa: E402

STAMP_SCHEMA_VERSION = 2


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def odin_version(odin_exe: str | None = None) -> str:
    exe = odin_exe or shutil.which("odin") or "odin"
    return subprocess.check_output([exe, "version"], text=True).strip()


def package_odin_files(pkg_dir: Path) -> list[str]:
    if not pkg_dir.is_dir():
        return []
    return sorted(
        p.name
        for p in pkg_dir.iterdir()
        if p.is_file() and p.suffix == ".odin" and not p.name.endswith("_test.odin")
    )


def default_stamp_path(out_bin: Path) -> Path:
    return out_bin.with_name(f"{out_bin.name}.stamp.json")


def stamp_is_current(
    pkg: str,
    flags: list[str],
    odin_ver: str,
    *,
    repo_root: Path = REPO_ROOT,
    out_bin: Path,
    stamp_path: Path | None = None,
    flags_file: Path | None = None,
) -> bool:
    root = Path(repo_root).resolve()
    target_bin = Path(out_bin).resolve()
    target_stamp = Path(stamp_path).resolve() if stamp_path is not None else default_stamp_path(target_bin)
    if not (target_bin.is_file() and os.access(target_bin, os.X_OK) and target_stamp.is_file()):
        return False
    try:
        stamp = json.loads(target_stamp.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return False
    if stamp.get("schema_version") != STAMP_SCHEMA_VERSION:
        return False
    if stamp.get("pkg") != pkg:
        return False
    if stamp.get("odin_version") != odin_ver:
        return False
    if stamp.get("flags") != flags:
        return False
    ff = flags_file if flags_file is not None else (SCRIPT_DIR / "odin_flags.py")
    if not ff.is_file() or stamp.get("flags_file_sha256") != sha256_file(ff):
        return False
    if stamp.get("bin_sha256") != sha256_file(target_bin):
        return False
    packages = stamp.get("packages")
    files = stamp.get("files")
    if not isinstance(packages, dict) or not isinstance(files, dict) or not files:
        return False
    for rel_dir, expected_names in packages.items():
        if package_odin_files(root / rel_dir) != expected_names:
            return False
    for rel_file, expected_hash in files.items():
        p = root / rel_file
        if not p.is_file() or sha256_file(p) != expected_hash:
            return False
    return True


def build_stamped(
    *,
    pkg: str,
    out_bin: Path,
    stamp_path: Path | None = None,
    flags: list[str] | None = None,
    release: bool = True,
    force: bool = False,
    repo_root: Path = REPO_ROOT,
    odin_exe: str | None = None,
    label: str | None = None,
) -> int:
    root = Path(repo_root).resolve()
    target_bin = Path(out_bin)
    if not target_bin.is_absolute():
        target_bin = (root / target_bin).resolve()
    else:
        target_bin = target_bin.resolve()
    target_stamp = (
        (root / stamp_path).resolve()
        if (stamp_path is not None and not Path(stamp_path).is_absolute())
        else (Path(stamp_path).resolve() if stamp_path is not None else default_stamp_path(target_bin))
    )
    build_flags = list(flags) if flags is not None else odin_flags.base_flags(release=release)
    exe = odin_exe or shutil.which("odin") or "odin"
    odin_ver = odin_version(exe)
    name = label or target_bin.name

    if not force and stamp_is_current(
        pkg,
        build_flags,
        odin_ver,
        repo_root=root,
        out_bin=target_bin,
        stamp_path=target_stamp,
    ):
        print(f"{name} up-to-date, skipping rebuild", flush=True)
        return 0

    target_bin.parent.mkdir(parents=True, exist_ok=True)
    target_stamp.parent.mkdir(parents=True, exist_ok=True)
    pid = os.getpid()
    tmp_bin = target_bin.with_name(f"{target_bin.name}.tmp.{pid}")
    tmp_deps = target_bin.with_name(f"{target_bin.name}.deps.{pid}.json")
    tmp_stamp = target_stamp.with_name(f"{target_stamp.name}.tmp.{pid}")
    try:
        cmd = [
            exe,
            "build",
            pkg,
            *build_flags,
            f"-out:{tmp_bin}",
            "-export-dependencies:json",
            f"-export-dependencies-file:{tmp_deps}",
        ]
        res = subprocess.run(cmd, cwd=str(root))
        if res.returncode != 0:
            return res.returncode

        deps_data = json.loads(tmp_deps.read_text(encoding="utf-8"))
        files: dict[str, str] = {}
        pkg_dirs: set[str] = set()
        for raw_path in sorted(deps_data.get("source_files", [])):
            p = Path(raw_path).resolve()
            if p.is_relative_to(root) and p.is_file():
                rel = p.relative_to(root).as_posix()
                files[rel] = sha256_file(p)
                pkg_dirs.add(p.parent.relative_to(root).as_posix())
        for raw_path in sorted(deps_data.get("load_files", [])):
            p = Path(raw_path).resolve()
            if p.is_relative_to(root) and p.is_file():
                rel = p.relative_to(root).as_posix()
                files[rel] = sha256_file(p)
        packages = {d: package_odin_files(root / d) for d in sorted(pkg_dirs)}

        bin_sha = sha256_file(tmp_bin)
        os.replace(tmp_bin, target_bin)

        stamp = {
            "schema_version": STAMP_SCHEMA_VERSION,
            "pkg": pkg,
            "odin_version": odin_ver,
            "flags": build_flags,
            "flags_file_sha256": sha256_file(SCRIPT_DIR / "odin_flags.py"),
            "bin_sha256": bin_sha,
            "packages": packages,
            "files": files,
        }
        tmp_stamp.write_text(json.dumps(stamp, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        os.replace(tmp_stamp, target_stamp)
        return 0
    finally:
        for p in (tmp_bin, tmp_deps, tmp_stamp):
            if p.exists():
                try:
                    p.unlink()
                except OSError:
                    pass


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pkg", required=True, help="Odin package directory relative to repo root")
    parser.add_argument("--out", required=True, type=Path, help="Output binary path")
    parser.add_argument("--stamp", type=Path, default=None, help="Optional stamp path")
    parser.add_argument("--mode", choices=["base", "check", "test", "release"], default="release")
    parser.add_argument("--force", action="store_true", help="Rebuild even if stamp matches")
    parser.add_argument("--label", default=None, help="Label printed when skipping rebuild")
    args = parser.parse_args(argv)

    if args.mode == "release":
        flags = odin_flags.base_flags(release=True)
    elif args.mode == "check":
        flags = odin_flags.check_flags()
    elif args.mode == "test":
        flags = odin_flags.test_flags()
    else:
        flags = odin_flags.base_flags(release=False)

    return build_stamped(
        pkg=args.pkg,
        out_bin=args.out,
        stamp_path=args.stamp,
        flags=flags,
        force=args.force,
        label=args.label,
    )


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

#!/usr/bin/env python3
"""Fetch pinned dictionary data sources and verify size and SHA-256."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
from typing import Callable

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_SOURCES = ROOT / "data" / "sources.json"


def sha256_file(path: Path) -> tuple[int, str]:
    h = hashlib.sha256()
    total = 0
    with path.open("rb") as f:
        while True:
            chunk = f.read(1 << 20)
            if not chunk:
                break
            total += len(chunk)
            h.update(chunk)
    return total, h.hexdigest()


def curl_download(url: str, dest: Path) -> None:
    if not url.startswith("https://"):
        raise ValueError(f"Refusing non-HTTPS URL: {url}")
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_name(dest.name + ".tmp")
    if tmp.exists():
        tmp.unlink()
    try:
        res = subprocess.run(
            [
                "/usr/bin/curl",
                "--proto",
                "=https",
                "-fsSL",
                "-A",
                "curl/8.0",
                url,
                "-o",
                str(tmp),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
        if res.returncode != 0:
            raise RuntimeError(f"curl failed ({res.returncode}) for {url}: {res.stderr.strip()}")
        os.replace(tmp, dest)
    except Exception:
        if tmp.exists():
            tmp.unlink()
        raise


def verify_entry(entry: dict, target: Path) -> None:
    expected_size = int(entry["size"])
    expected_sha = str(entry["sha256"]).lower()
    if not target.is_file():
        raise FileNotFoundError(f"Missing file: {target}")
    actual_size, actual_sha = sha256_file(target)
    if actual_size != expected_size:
        raise ValueError(
            f"Size mismatch for {entry['path']}: expected {expected_size} bytes, got {actual_size}"
        )
    if actual_sha != expected_sha:
        raise ValueError(
            f"SHA-256 mismatch for {entry['path']}: expected {expected_sha}, got {actual_sha}"
        )


def fetch_sources(
    sources_path: Path,
    dest_override: Path | None = None,
    downloader: Callable[[str, Path], None] = curl_download,
) -> tuple[int, int]:
    manifest = json.loads(sources_path.read_text(encoding="utf-8"))
    files = manifest.get("files")
    if not isinstance(files, list) or not files:
        raise ValueError(f"Invalid or empty files list in {sources_path}")

    dest_root = dest_override
    if dest_root is None:
        dest = Path(manifest["destination"])
        if dest.parts[:1] == (".raven",):
            from raven_output import output
            dest_root = output() / dest.relative_to(".raven")
        else:
            dest_root = ROOT / dest
    dest_root.mkdir(parents=True, exist_ok=True)

    downloaded = 0
    verified = 0
    for entry in files:
        for req_key in ("path", "url", "revision", "size", "sha256", "licence"):
            if req_key not in entry:
                raise ValueError(f"Missing required field '{req_key}' in entry: {entry}")
        rel = Path(entry["path"])
        if rel.is_absolute() or ".." in rel.parts:
            raise ValueError(f"Unsafe relative path in manifest: {entry['path']}")
        target = dest_root / rel
        was_downloaded = False
        if not target.exists():
            print(f"Downloading {entry['path']} ...")
            downloader(str(entry["url"]), target)
            downloaded += 1
            was_downloaded = True
        try:
            verify_entry(entry, target)
        except Exception:
            if was_downloaded and target.exists():
                target.unlink()
            raise
        verified += 1
    return downloaded, verified


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Fetch and verify pinned dictionary data sources.")
    parser.add_argument("--sources", type=Path, default=DEFAULT_SOURCES, help="Path to sources.json")
    parser.add_argument("--dest", type=Path, default=None, help="Override destination directory")
    args = parser.parse_args(argv)

    try:
        downloaded, verified = fetch_sources(args.sources, args.dest)
    except Exception as exc:
        print(f"data:fetch failed: {exc}", file=sys.stderr)
        return 1
    print(f"data:fetch ok: {verified} files verified ({downloaded} downloaded)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

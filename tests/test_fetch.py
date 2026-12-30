#!/usr/bin/env python3
"""Offline unit tests for scripts/fetch.py."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import fetch  # noqa: E402


class FetchTests(unittest.TestCase):
    def _make_manifest(self, tmp: Path, payload: bytes) -> tuple[Path, Path]:
        sha = hashlib.sha256(payload).hexdigest()
        manifest = {
            "dataset": "synthetic",
            "revision": "testrev",
            "destination": "out",
            "files": [
                {
                    "path": "sub/file.txt",
                    "url": "https://example.invalid/file.txt",
                    "revision": "testrev",
                    "size": len(payload),
                    "sha256": sha,
                    "licence": "BSD-3-Clause",
                    "use": "test",
                }
            ],
        }
        mpath = tmp / "sources.json"
        mpath.write_text(json.dumps(manifest), encoding="utf-8")
        dest = tmp / "dest"
        return mpath, dest

    def test_downloads_only_missing_and_verifies(self) -> None:
        payload = b"konbu-synthetic-data\n"
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            mpath, dest = self._make_manifest(tmp, payload)
            calls: list[str] = []

            def fake_dl(url: str, target: Path) -> None:
                calls.append(url)
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(payload)

            dl, ver = fetch.fetch_sources(mpath, dest, downloader=fake_dl)
            self.assertEqual((dl, ver), (1, 1))
            self.assertEqual(len(calls), 1)

            # Second run must NOT re-download existing valid file.
            dl2, ver2 = fetch.fetch_sources(mpath, dest, downloader=fake_dl)
            self.assertEqual((dl2, ver2), (0, 1))
            self.assertEqual(len(calls), 1)

    def test_size_mismatch_fails(self) -> None:
        payload = b"hello"
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            mpath, dest = self._make_manifest(tmp, payload)
            target = dest / "sub" / "file.txt"
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(b"hello-longer")

            with self.assertRaisesRegex(ValueError, "Size mismatch"):
                fetch.fetch_sources(mpath, dest, downloader=lambda u, t: None)

    def test_sha256_mismatch_fails(self) -> None:
        payload = b"hello"
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            mpath, dest = self._make_manifest(tmp, payload)
            target = dest / "sub" / "file.txt"
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(b"hellX")

            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                fetch.fetch_sources(mpath, dest, downloader=lambda u, t: None)

    def test_corrupt_new_download_is_removed(self) -> None:
        payload = b"expected-bytes"
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            mpath, dest = self._make_manifest(tmp, payload)

            def corrupt_dl(_url: str, target: Path) -> None:
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(b"corrupted-byte")

            with self.assertRaisesRegex(ValueError, "SHA-256 mismatch"):
                fetch.fetch_sources(mpath, dest, downloader=corrupt_dl)
            self.assertFalse((dest / "sub" / "file.txt").exists())

    def test_real_manifest_schema_and_single_kanji_note(self) -> None:
        sources = ROOT / "data" / "sources.json"
        data = json.loads(sources.read_text(encoding="utf-8"))
        notes_text = " ".join(data.get("notes", []))
        self.assertIn("single_kanji/README.md", notes_text)
        self.assertIn("no further licence terms", notes_text)
        self.assertGreaterEqual(len(data["files"]), 20)
        for entry in data["files"]:
            for k in ("path", "url", "revision", "size", "sha256", "licence", "use"):
                self.assertIn(k, entry)
            self.assertTrue(entry["url"].startswith("https://"))
            self.assertEqual(len(entry["sha256"]), 64)


if __name__ == "__main__":
    unittest.main()

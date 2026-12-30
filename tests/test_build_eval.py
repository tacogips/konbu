#!/usr/bin/env python3
"""Tests for scripts/build_eval.py (P5): stamp tracking, #load invalidation, and atomic replacement."""
from __future__ import annotations

import contextlib
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO_ROOT / "scripts"))
from raven_output import output as raven_output
import build_eval  # noqa: E402


class BuildEvalStampTests(unittest.TestCase):
    def setUp(self):
        base = raven_output(REPO_ROOT) / "build_eval_tests"
        base.mkdir(parents=True, exist_ok=True)
        self._tmp = tempfile.TemporaryDirectory(prefix="case.", dir=str(base))
        self.tmp = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def _make_fixture(self) -> tuple[Path, Path, Path, Path]:
        proj = self.tmp / "proj"
        pkg_dir = proj / "cmd" / "sample"
        asset_dir = proj / "assets"
        pkg_dir.mkdir(parents=True)
        asset_dir.mkdir(parents=True)

        asset_file = asset_dir / "payload.txt"
        asset_file.write_text("shader-v1", encoding="utf-8")

        (pkg_dir / "main.odin").write_text(
            'package main\n\n'
            'import "core:fmt"\n\n'
            'EMBEDDED :: #load("../../assets/payload.txt", string)\n\n'
            'main :: proc() {\n'
            '\tfmt.print(EMBEDDED)\n'
            '}\n',
            encoding="utf-8",
        )

        out_bin = proj / ".raven" / "sample-eval"
        stamp_path = proj / ".raven" / "sample-eval.stamp.json"
        return proj, asset_file, out_bin, stamp_path

    def _run_build(self, proj: Path, out_bin: Path, stamp_path: Path, *, force: bool = False) -> tuple[int, str]:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = build_eval.build_eval(
                force=force,
                repo_root=proj,
                eval_pkg="cmd/sample",
                out_bin=out_bin,
                stamp_path=stamp_path,
                flags=["-vet", "-o:none"],
            )
        return rc, buf.getvalue()

    def test_01_load_file_tracked_skip_unchanged_and_atomic_rebuild_on_edit(self):
        proj, asset_file, out_bin, stamp_path = self._make_fixture()

        # 1. Cold build: produces binary and stamp containing both source_files and load_files.
        rc1, out1 = self._run_build(proj, out_bin, stamp_path)
        self.assertEqual(rc1, 0, f"initial build failed: {out1}")
        self.assertNotIn("skipping rebuild", out1)
        self.assertTrue(out_bin.is_file())
        self.assertTrue(stamp_path.is_file())

        # Verify no leftover temporary files in .raven/.
        leftovers = [p.name for p in out_bin.parent.iterdir() if ".tmp." in p.name or ".deps." in p.name]
        self.assertEqual(leftovers, [], f"unexpected temp files left behind: {leftovers}")

        # Verify stamp contents: load_files hashed in files, pkg_dirs populated from source_files only.
        stamp1 = json.loads(stamp_path.read_text(encoding="utf-8"))
        self.assertIn("cmd/sample/main.odin", stamp1["files"])
        self.assertIn("assets/payload.txt", stamp1["files"])
        self.assertEqual(stamp1["files"]["assets/payload.txt"], build_eval.sha256_file(asset_file))
        self.assertIn("cmd/sample", stamp1["packages"])
        self.assertNotIn("assets", stamp1["packages"])

        # Binary outputs initial embedded payload.
        run1 = subprocess.check_output([str(out_bin)], text=True)
        self.assertEqual(run1, "shader-v1")
        st1 = out_bin.stat()

        # 2. Second unchanged build: skips recompilation and keeps exact binary inode/mtime.
        rc2, out2 = self._run_build(proj, out_bin, stamp_path)
        self.assertEqual(rc2, 0)
        self.assertIn("skipping rebuild", out2)
        st2 = out_bin.stat()
        self.assertEqual(st2.st_ino, st1.st_ino)
        self.assertEqual(st2.st_mtime_ns, st1.st_mtime_ns)

        # 3. Modifying the #load file invalidates the stamp and triggers an atomic rebuild.
        asset_file.write_text("shader-v2-updated", encoding="utf-8")
        rc3, out3 = self._run_build(proj, out_bin, stamp_path)
        self.assertEqual(rc3, 0, f"rebuild after #load edit failed: {out3}")
        self.assertNotIn("skipping rebuild", out3)

        st3 = out_bin.stat()
        self.assertNotEqual(st3.st_ino, st1.st_ino, "expected atomic os.replace to publish a new inode")
        leftovers3 = [p.name for p in out_bin.parent.iterdir() if ".tmp." in p.name or ".deps." in p.name]
        self.assertEqual(leftovers3, [], f"unexpected temp files left behind after rebuild: {leftovers3}")

        stamp3 = json.loads(stamp_path.read_text(encoding="utf-8"))
        self.assertEqual(stamp3["files"]["assets/payload.txt"], build_eval.sha256_file(asset_file))
        self.assertNotEqual(stamp3["files"]["assets/payload.txt"], stamp1["files"]["assets/payload.txt"])

        run3 = subprocess.check_output([str(out_bin)], text=True)
        self.assertEqual(run3, "shader-v2-updated")

        # 4. Pre-v2 stamp (missing schema_version) is invalidated and rebuilt.
        legacy_stamp = dict(stamp3)
        legacy_stamp.pop("schema_version", None)
        stamp_path.write_text(json.dumps(legacy_stamp, indent=2) + "\n", encoding="utf-8")
        rc4, out4 = self._run_build(proj, out_bin, stamp_path)
        self.assertEqual(rc4, 0)
        self.assertNotIn("skipping rebuild", out4)
        stamp4 = json.loads(stamp_path.read_text(encoding="utf-8"))
        self.assertEqual(stamp4.get("schema_version"), build_eval.STAMP_SCHEMA_VERSION)


if __name__ == "__main__":
    unittest.main(verbosity=2)

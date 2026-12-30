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
import stamped_build  # noqa: E402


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

    def test_02_source_flag_compiler_rebuild_and_unrelated_skips(self):
        proj, _, out_bin, stamp_path = self._make_fixture()
        main_odin = proj / "cmd" / "sample" / "main.odin"
        unrelated = proj / "README_UNRELATED.txt"
        unrelated.write_text("v1", encoding="utf-8")

        def run_stamped(flags: list[str], *, odin_ver_override: str | None = None) -> tuple[int, str]:
            buf = io.StringIO()
            orig_ver = stamped_build.odin_version
            if odin_ver_override is not None:
                stamped_build.odin_version = lambda _exe=None: odin_ver_override
            try:
                with contextlib.redirect_stdout(buf):
                    rc = stamped_build.build_stamped(
                        pkg="cmd/sample",
                        out_bin=out_bin,
                        stamp_path=stamp_path,
                        flags=flags,
                        repo_root=proj,
                        label="sample-model",
                    )
            finally:
                stamped_build.odin_version = orig_ver
            return rc, buf.getvalue()

        base_flags = ["-vet", "-o:none"]

        # 1. Cold build.
        rc0, out0 = run_stamped(base_flags)
        self.assertEqual(rc0, 0, out0)
        self.assertNotIn("skipping rebuild", out0)
        st0 = out_bin.stat()

        # 2. Unchanged repeat + unrelated file edit + new unrelated file -> MUST skip rebuild.
        unrelated.write_text("v2-changed-unrelated", encoding="utf-8")
        (proj / "assets" / "ignored.txt").write_text("not loaded", encoding="utf-8")
        rc_skip, out_skip = run_stamped(base_flags)
        self.assertEqual(rc_skip, 0)
        self.assertIn("skipping rebuild", out_skip)
        self.assertEqual(out_bin.stat().st_ino, st0.st_ino)
        self.assertEqual(out_bin.stat().st_mtime_ns, st0.st_mtime_ns)

        # 3. Changed `.odin` source file -> MUST rebuild.
        main_odin.write_text(
            'package main\n\n'
            'import "core:fmt"\n\n'
            'EMBEDDED :: #load("../../assets/payload.txt", string)\n\n'
            'main :: proc() {\n'
            '\tfmt.printf("v2:%s", EMBEDDED)\n'
            '}\n',
            encoding="utf-8",
        )
        rc_src, out_src = run_stamped(base_flags)
        self.assertEqual(rc_src, 0, out_src)
        self.assertNotIn("skipping rebuild", out_src)
        st_src = out_bin.stat()
        self.assertNotEqual(st_src.st_ino, st0.st_ino)
        self.assertEqual(subprocess.check_output([str(out_bin)], text=True), "v2:shader-v1")

        # 4. Unchanged after source rebuild -> skips again.
        rc_skip2, out_skip2 = run_stamped(base_flags)
        self.assertEqual(rc_skip2, 0)
        self.assertIn("skipping rebuild", out_skip2)
        self.assertEqual(out_bin.stat().st_ino, st_src.st_ino)

        # 5. Changed compiler flag -> MUST rebuild.
        rc_flag, out_flag = run_stamped(["-vet", "-o:none", "-define:SAMPLE_FLAG=1"])
        self.assertEqual(rc_flag, 0, out_flag)
        self.assertNotIn("skipping rebuild", out_flag)
        st_flag = out_bin.stat()
        self.assertNotEqual(st_flag.st_ino, st_src.st_ino)

        # 6. Changed compiler version -> MUST rebuild.
        rc_comp, out_comp = run_stamped(["-vet", "-o:none", "-define:SAMPLE_FLAG=1"], odin_ver_override="odin version dev-2026-12-upgraded")
        self.assertEqual(rc_comp, 0, out_comp)
        self.assertNotIn("skipping rebuild", out_comp)
        st_comp = out_bin.stat()
        self.assertNotEqual(st_comp.st_ino, st_flag.st_ino)

        # 7. Same upgraded compiler version + same flags -> skips again.
        rc_skip3, out_skip3 = run_stamped(["-vet", "-o:none", "-define:SAMPLE_FLAG=1"], odin_ver_override="odin version dev-2026-12-upgraded")
        self.assertEqual(rc_skip3, 0)
        self.assertIn("skipping rebuild", out_skip3)
        self.assertEqual(out_bin.stat().st_ino, st_comp.st_ino)


if __name__ == "__main__":
    unittest.main(verbosity=2)

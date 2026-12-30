#!/usr/bin/env python3
"""Tests for scripts/verify_packages.py (P6) and scripts/run_tests.py (T2)."""
from __future__ import annotations

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO_ROOT / "scripts"))
from raven_output import output
VERIFY_PACKAGES = REPO_ROOT / "scripts" / "verify_packages.py"
RUN_TESTS = REPO_ROOT / "scripts" / "run_tests.py"

CORE_PKGS = [
    "core/text",
    "core/dict",
    "core/rank",
    "core/segs",
    "core/lattice",
    "core/kana",
    "core/request",
    "core/compose",
]

LEGACY_PORTABLE_TREES = {
    "core",
    "dictfile",
    "engine",
    "correct",
    "cmd/konbu-dict",
    "cmd/konbu-cli",
    "settings",
    "model/fetch",
    "app/konbu-ui",
}


def _other_core(keep: set[str]) -> set[str]:
    return {c for c in CORE_PKGS if c not in keep}


# Exact assertions from the handwritten 32-package verify:packages matrix.
LEGACY_MATRIX: dict[str, dict[str, set[str]]] = {
    **{
        c: {
            "require": set(),
            "forbid": _other_core({c}) | {"vendor/raven/cli", "quint-odin", "vendor/gekko"},
            "forbid_tests_under": {"core"},
        }
        for c in CORE_PKGS
    },
    "dictfile": {
        "require": {"core/dict"},
        "forbid": _other_core({"core/dict"}) | {"vendor/raven/cli", "quint-odin", "vendor/gekko"},
        "forbid_tests_under": {"core", "dictfile"},
    },
    "engine": {
        "require": {
            "core/text", "core/kana", "core/compose", "core/dict",
            "core/lattice", "core/segs", "core/rank", "dictfile", "model",
        },
        "forbid": {
            "core/request", "model/bpe", "model/zenz", "model/zenz/metal",
            "model/rwkv", "model/rwkv/metal", "vendor/raven/cli", "quint-odin", "vendor/gekko",
        },
        "forbid_tests_under": {"core", "dictfile", "engine", "model"},
    },
    "correct": {
        "require": {"core/dict", "core/rank", "core/text", "dictfile", "model"},
        "forbid": {
            "core/request", "core/compose", "core/kana", "imk", "worker", "panel",
            "model/bpe", "model/zenz", "model/zenz/metal", "model/rwkv", "model/rwkv/metal",
            "vendor/raven/cli", "quint-odin", "vendor/gekko",
        },
        "forbid_tests_under": {"core", "dictfile", "correct", "model"},
    },
    "cmd/konbu-dict": {
        "require": {"core/dict", "dictfile"},
        "forbid": _other_core({"core/dict"}) | {"vendor/raven/cli", "quint-odin", "vendor/gekko"},
        "forbid_tests_under": {"core", "dictfile", "cmd/konbu-dict"},
    },
    "cmd/konbu-cli": {
        "require": {"dictfile", "engine", "correct", "model", "model/zenz", "model/zenz/metal"},
        "forbid": {
            "core/request", "imk", "model/rwkv", "model/rwkv/metal",
            "vendor/raven/cli", "quint-odin", "vendor/gekko",
        },
        "forbid_tests_under": {"core", "dictfile", "engine", "correct", "model", "cmd/konbu-cli"},
    },
    "cmd/konbu-eval": {
        "require": {
            "core/dict", "core/lattice", "dictfile", "engine", "correct",
            "model", "model/zenz", "model/zenz/metal",
        },
        "forbid": {
            "core/request", "imk", "model/rwkv", "model/rwkv/metal",
            "vendor/raven/cli", "quint-odin", "vendor/gekko",
        },
        "forbid_tests_under": {"core", "dictfile", "engine", "correct", "model", "cmd/konbu-eval"},
    },
    "replay/request": {
        "require": {"core/request", "quint-odin"},
        "forbid": _other_core({"core/request"}) | {"vendor/raven/cli", "vendor/gekko"},
        "forbid_tests_under": {"core"},
    },
    "replay/compose": {
        "require": {"core/compose", "quint-odin"},
        "forbid": _other_core({"core/compose"}) | {"vendor/raven/cli", "vendor/gekko"},
        "forbid_tests_under": {"core"},
    },
    "ir/kernel": {
        "require": set(),
        "forbid": {"vendor/raven/cli", "quint-odin"},
        "forbid_tests_under": set(),
    },
    "ir": {
        "require": {"ir/kernel"},
        "forbid": set(),
        "forbid_tests_under": set(),
    },
    "quint-odin": {
        "require": set(),
        "forbid": {"ir", "vendor/raven/cli"},
        "forbid_tests_under": set(),
    },
    "model": {
        "require": set(),
        "forbid": {"core", "model/bpe", "model/zenz", "model/rwkv", "vendor/raven", "vendor/gekko"},
        "forbid_tests_under": {"model"},
    },
    "model/bpe": {
        "require": set(),
        "forbid": {"core", "model/zenz", "model/rwkv", "vendor/raven", "vendor/gekko"},
        "forbid_tests_under": {"model"},
    },
    "model/zenz": {
        "require": {"model", "model/bpe"},
        "forbid": {"core", "model/zenz/metal", "model/rwkv", "model/rwkv/metal", "vendor/raven", "vendor/gekko"},
        "forbid_tests_under": {"model"},
    },
    "model/zenz/metal": {
        "require": {"model", "model/bpe", "model/zenz"},
        "forbid": {"core", "model/rwkv", "model/rwkv/metal", "vendor/raven", "vendor/gekko"},
        "forbid_tests_under": {"model"},
    },
    "model/rwkv": {
        "require": {"model", "model/bpe"},
        "forbid": {"core", "model/rwkv/metal", "model/zenz", "model/zenz/metal", "vendor/raven", "vendor/gekko"},
        "forbid_tests_under": {"model"},
    },
    "model/rwkv/metal": {
        "require": {"model", "model/bpe", "model/rwkv"},
        "forbid": {"core", "model/zenz", "model/zenz/metal", "vendor/raven", "vendor/gekko"},
        "forbid_tests_under": {"model"},
    },
    "model/fetch": {
        "require": {"model", "model/bpe", "model/zenz", "model/rwkv"},
        "forbid": {
            "core", "dictfile", "engine", "worker", "imk", "panel",
            "model/zenz/metal", "model/rwkv/metal", "vendor/raven", "vendor/gekko",
        },
        "forbid_tests_under": {"model"},
    },
    "cmd/konbu-model": {
        "require": {
            "model", "model/bpe", "model/fetch", "model/zenz",
            "model/zenz/metal", "model/rwkv", "model/rwkv/metal",
        },
        "forbid": {"core", "vendor/raven", "vendor/gekko"},
        "forbid_tests_under": {"cmd", "model"},
    },
    "settings": {
        "require": set(),
        "forbid": {
            "core", "dictfile", "engine", "model", "worker", "imk", "panel",
            "vendor/raven", "vendor/gekko",
        },
        "forbid_tests_under": {"settings"},
    },
    "imk": {
        "require": {"core/text", "engine"},
        "forbid": {"model/zenz", "model/rwkv", "vendor/raven/cli", "quint-odin"},
        "forbid_tests_under": {"core", "engine", "imk"},
    },
    "app/konbu": {
        "require": {
            "dictfile", "engine", "imk", "worker", "settings",
            "model", "model/zenz", "model/zenz/metal",
        },
        "forbid": {"model/rwkv", "vendor/raven/cli", "quint-odin"},
        "forbid_tests_under": {"core", "dictfile", "engine", "imk", "app/konbu"},
    },
    "worker": {
        "require": {"core/request", "model"},
        "forbid": _other_core({"core/request"}) | {
            "dictfile", "engine", "model/bpe", "model/zenz", "model/zenz/metal",
            "model/rwkv", "model/rwkv/metal", "vendor/raven/cli", "quint-odin", "vendor/gekko",
        },
        "forbid_tests_under": {"worker", "core", "model"},
    },
    "panel": {
        "require": {
            "vendor/gekko/overlay", "vendor/gekko/popup",
            "vendor/gekko/scene_paint", "vendor/gekko/ui",
        },
        "forbid": {
            "core", "dictfile", "engine", "model", "worker",
            "vendor/raven", "vendor/gekko/native_menu",
        },
        "forbid_tests_under": {"panel"},
    },
    "app/konbu-ui": {
        "require": {
            "settings", "model/fetch",
            "vendor/gekko/ui", "vendor/gekko/window", "vendor/gekko/scene_paint",
        },
        "forbid": {"imk", "model/zenz/metal", "model/rwkv/metal", "vendor/raven/cli", "quint-odin"},
        "forbid_tests_under": {"app/konbu-ui", "settings", "model"},
    },
}


def _make_mini_repo(root: Path, *, bad_import: bool = False) -> Path:
    (root / "core" / "alpha").mkdir(parents=True)
    (root / "core" / "beta").mkdir(parents=True)
    (root / "app").mkdir(parents=True)
    (root / "scripts").mkdir(parents=True)

    (root / "core" / "alpha" / "alpha.odin").write_text(
        "package alpha\n\nadd_one :: proc(x: int) -> int { return x + 1 }\n",
        encoding="utf-8",
    )
    if bad_import:
        beta_src = (
            'package beta\n\nimport alpha "mini:core/alpha"\n\n'
            "use_alpha :: proc(x: int) -> int { return alpha.add_one(x) }\n"
        )
    else:
        beta_src = "package beta\n\ndouble :: proc(x: int) -> int { return x * 2 }\n"
    (root / "core" / "beta" / "beta.odin").write_text(beta_src, encoding="utf-8")

    (root / "app" / "main.odin").write_text(
        'package app\n\nimport alpha "mini:core/alpha"\n\n'
        "run :: proc(x: int) -> int { return alpha.add_one(x) }\n",
        encoding="utf-8",
    )

    inventory = {
        "core_base_forbid": [],
        "default_collections": {"mini": "."},
        "default_attributes": [],
        "test_groups": {
            "alpha": {"entry": "core/alpha", "all_packages": False, "mode": "pool"},
        },
        "packages": [
            {"path": "core/alpha", "kind": "core", "test_group": "alpha"},
            {"path": "core/beta", "kind": "core"},
            {
                "path": "app",
                "kind": "app",
                "require": ["core/alpha"],
                "allow_core": ["core/alpha"],
                "forbid_other_core": True,
            },
        ],
    }
    inv_path = root / "scripts" / "packages.json"
    inv_path.write_text(json.dumps(inventory, indent=2) + "\n", encoding="utf-8")
    return inv_path


class PackageBoundaryAndGroupTests(unittest.TestCase):
    def setUp(self):
        base = output() / "pkg_tests"
        base.mkdir(parents=True, exist_ok=True)
        self._tmp = tempfile.TemporaryDirectory(prefix="case.", dir=str(base))
        self.tmp = Path(self._tmp.name)

    def tearDown(self):
        self._tmp.cleanup()

    def test_01_legacy_matrix_assertions_preserved(self):
        r = subprocess.run(
            [sys.executable, "-B", str(VERIFY_PACKAGES), "--print-rules"],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
        )
        self.assertEqual(r.returncode, 0, f"--print-rules failed:\n{r.stdout}\n{r.stderr}")
        data = json.loads(r.stdout)
        self.assertEqual(data["errors"], [])
        self.assertTrue(
            LEGACY_PORTABLE_TREES.issubset(set(data["portable_trees"])),
            f"missing portable trees: {LEGACY_PORTABLE_TREES - set(data['portable_trees'])}",
        )
        by_path = {p["path"]: p for p in data["packages"]}

        # Every one of the 32 legacy packages must be present with all legacy assertions intact.
        for pkg_path, expected in LEGACY_MATRIX.items():
            self.assertIn(pkg_path, by_path, f"missing legacy package {pkg_path}")
            got = by_path[pkg_path]
            for field in ("require", "forbid", "forbid_tests_under"):
                missing = expected[field] - set(got[field])
                self.assertEqual(
                    missing,
                    set(),
                    f"{pkg_path} dropped {field} assertions: {sorted(missing)}",
                )

        # Verify all 56 core sibling prohibitions exist and come from directory discovery.
        sibling_count = sum(
            len(set(by_path[c]["forbid"]) & (set(CORE_PKGS) - {c}))
            for c in CORE_PKGS
        )
        self.assertEqual(sibling_count, 56)

    def test_02_derived_core_sibling_ban_accepts_clean_and_rejects_forbidden(self):
        clean_root = self.tmp / "clean"
        _make_mini_repo(clean_root, bad_import=False)
        r_ok = subprocess.run(
            [
                sys.executable,
                "-B",
                str(VERIFY_PACKAGES),
                "--root",
                str(clean_root),
                "--skip-darwin-imports",
            ],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
        )
        self.assertEqual(r_ok.returncode, 0, f"clean fixture failed:\n{r_ok.stdout}\n{r_ok.stderr}")

        bad_root = self.tmp / "bad"
        _make_mini_repo(bad_root, bad_import=True)
        r_bad = subprocess.run(
            [
                sys.executable,
                "-B",
                str(VERIFY_PACKAGES),
                "--root",
                str(bad_root),
                "--skip-darwin-imports",
            ],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(r_bad.returncode, 0, f"forbidden sibling import was not rejected:\n{r_bad.stdout}")
        combined = r_bad.stdout + "\n" + r_bad.stderr
        self.assertIn("forbidden core/alpha", combined)

    def test_03_unlisted_package_is_rejected(self):
        root = self.tmp / "unlisted"
        _make_mini_repo(root, bad_import=False)
        (root / "rogue").mkdir()
        (root / "rogue" / "rogue.odin").write_text("package rogue\n", encoding="utf-8")
        r = subprocess.run(
            [
                sys.executable,
                "-B",
                str(VERIFY_PACKAGES),
                "--root",
                str(root),
                "--skip-darwin-imports",
            ],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(r.returncode, 0, f"unlisted package was not rejected:\n{r.stdout}")
        self.assertIn("unlisted Odin package: rogue", r.stderr)

    def test_04_package_with_tests_in_no_group_is_rejected(self):
        root = self.tmp / "no_group"
        _make_mini_repo(root, bad_import=False)
        # core/beta is listed in packages.json, has no test_group, and now gets a test file.
        (root / "core" / "beta" / "beta_test.odin").write_text(
            '#+test\npackage beta\nimport "core:testing"\n@(test)\ntest_b :: proc(t: ^testing.T) {}\n',
            encoding="utf-8",
        )
        r = subprocess.run(
            [
                sys.executable,
                "-B",
                str(RUN_TESTS),
                "--root",
                str(root),
                "--check-only",
            ],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(r.returncode, 0, f"ungrouped test package was not rejected:\n{r.stdout}")
        self.assertIn("belongs to no test group: core/beta", r.stderr)

    def test_05_real_repo_test_group_coverage_passes(self):
        r = subprocess.run(
            [sys.executable, "-B", str(RUN_TESTS), "--check-only"],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
        )
        self.assertEqual(r.returncode, 0, f"real repo test group coverage failed:\n{r.stdout}\n{r.stderr}")

    def test_06_single_package_group_rejects_non_entry_or_multiple_packages(self):
        # 6a. Assigning a second package with tests to a non-all_packages pooled group fails.
        root_pool = self.tmp / "non_all_pool"
        inv_path = _make_mini_repo(root_pool, bad_import=False)
        inv = json.loads(inv_path.read_text(encoding="utf-8"))
        for pkg in inv["packages"]:
            if pkg["path"] == "core/beta":
                pkg["test_group"] = "alpha"
        inv_path.write_text(json.dumps(inv, indent=2) + "\n", encoding="utf-8")
        (root_pool / "core" / "alpha" / "alpha_test.odin").write_text(
            '#+test\npackage alpha\nimport "core:testing"\n@(test)\ntest_a :: proc(t: ^testing.T) {}\n',
            encoding="utf-8",
        )
        (root_pool / "core" / "beta" / "beta_test.odin").write_text(
            '#+test\npackage beta\nimport "core:testing"\n@(test)\ntest_b :: proc(t: ^testing.T) {}\n',
            encoding="utf-8",
        )
        r_pool = subprocess.run(
            [sys.executable, "-B", str(RUN_TESTS), "--root", str(root_pool), "--check-only"],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(r_pool.returncode, 0, f"expected rejection of non-entry package in pool group:\n{r_pool.stdout}")
        self.assertIn("single-package test group 'alpha' (entry=core/alpha) cannot cover package: core/beta", r_pool.stderr)

        # 6b. Assigning a non-entry package to a serial group (entry-based or runner-based) fails.
        root_serial = self.tmp / "non_all_serial"
        inv_path_s = _make_mini_repo(root_serial, bad_import=False)
        inv_s = json.loads(inv_path_s.read_text(encoding="utf-8"))
        inv_s["test_groups"]["serial_alpha"] = {"entry": "core/alpha", "inline": True, "mode": "serial"}
        for pkg in inv_s["packages"]:
            if pkg["path"] in ("core/alpha", "core/beta"):
                pkg["test_group"] = "serial_alpha"
        inv_path_s.write_text(json.dumps(inv_s, indent=2) + "\n", encoding="utf-8")
        (root_serial / "core" / "beta" / "beta_test.odin").write_text(
            '#+test\npackage beta\nimport "core:testing"\n@(test)\ntest_b :: proc(t: ^testing.T) {}\n',
            encoding="utf-8",
        )
        r_serial = subprocess.run(
            [sys.executable, "-B", str(RUN_TESTS), "--root", str(root_serial), "--check-only"],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(r_serial.returncode, 0, f"expected rejection of non-entry package in serial group:\n{r_serial.stdout}")
        self.assertIn("single-package test group 'serial_alpha' (entry=core/alpha) cannot cover package: core/beta", r_serial.stderr)

        # 6c. Setting all_packages=true on a serial group is rejected.
        inv_s["test_groups"]["serial_alpha"]["all_packages"] = True
        inv_path_s.write_text(json.dumps(inv_s, indent=2) + "\n", encoding="utf-8")
        r_bad_mode = subprocess.run(
            [sys.executable, "-B", str(RUN_TESTS), "--root", str(root_serial), "--check-only"],
            cwd=str(REPO_ROOT),
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(r_bad_mode.returncode, 0, f"expected rejection of all_packages=true on serial group:\n{r_bad_mode.stdout}")
        self.assertIn("sets all_packages=true but mode is 'serial'", r_bad_mode.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)

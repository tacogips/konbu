#!/usr/bin/env python3
"""Verify raven.json and coverage/map.json stay in lockstep."""

from __future__ import annotations

import copy
import json
from pathlib import Path
import sys
import unittest

REPO_ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO_ROOT / "scripts"))
import raven_manifest  # noqa: E402


class RavenManifestTests(unittest.TestCase):
    def test_repo_manifest_matches_coverage_map(self):
        problems = raven_manifest.validate_manifest(REPO_ROOT)
        self.assertEqual(problems, [], f"raven.json vs coverage/map.json mismatch:\n" + "\n".join(problems))

    def test_detects_missing_witness_and_weaker_steps(self):
        cov_map = json.loads((REPO_ROOT / "coverage" / "map.json").read_text(encoding="utf-8"))
        mutated = copy.deepcopy(cov_map)
        mutated["packages"]["request"]["witnesses"].append("invented_witness")
        mutated["packages"]["request"]["replay"]["steps"] = 999
        problems = raven_manifest.validate_manifest(REPO_ROOT, mutated)
        joined = "\n".join(problems)
        self.assertIn("invented_witness", joined)
        self.assertIn("weaker than coverage/map.json", joined)

    def test_detects_missing_verify_invariant(self):
        cov_map = json.loads((REPO_ROOT / "coverage" / "map.json").read_text(encoding="utf-8"))
        mutated = copy.deepcopy(cov_map)
        mutated["packages"]["compose"]["verify_modules"].append(
            {"module": "compose_check_spec", "invariant": "safe_extra"}
        )
        problems = raven_manifest.validate_manifest(REPO_ROOT, mutated)
        self.assertTrue(any("safe_extra" in p for p in problems), problems)


if __name__ == "__main__":
    unittest.main(verbosity=2)

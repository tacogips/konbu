#!/usr/bin/env python3
"""Offline unit tests for data/external_benchmarks.json and scripts/eval_external.py."""
from __future__ import annotations

import json
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import eval_external  # noqa: E402


class TestExternalBenchmarks(unittest.TestCase):
    def test_manifest_has_pinned_ajimee_and_afh400(self) -> None:
        manifest_path = ROOT / "data" / "external_benchmarks.json"
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
        self.assertTrue(data["destination"].startswith(".raven/"))
        by_id = {b["id"]: b for b in data["benchmarks"]}
        self.assertIn("ajimee", by_id)
        self.assertIn("afh400", by_id)
        self.assertEqual(by_id["ajimee"]["expected_rows"], 200)
        self.assertEqual(by_id["afh400"]["expected_rows"], 400)
        for b in by_id.values():
            self.assertEqual(len(b["revision"]), 40)
            self.assertTrue(b["repository"].startswith("https://"))
            self.assertTrue(b["licence"])
            self.assertTrue(b["files"])
            for f in b["files"]:
                self.assertTrue(f["url"].startswith("https://"))
                self.assertEqual(len(f["sha256"]), 64)
                self.assertGreater(int(f["size"]), 0)
                self.assertTrue(f["licence"])

    def test_katakana_to_hiragana(self) -> None:
        self.assertEqual(
            eval_external.katakana_to_hiragana("カケイヲタスケルタメ、リード"),
            "かけいをたすけるため、りーど",
        )

    def test_score_run_counts_refused_as_wrong_and_nfc(self) -> None:
        rows = [
            {"id": "r1", "expected": ["がっこう"]},
            {"id": "r2", "expected": ["東京"]},
            {"id": "r3", "expected": ["京都"]},
        ]
        # NFD decomposed が (か + combining dakuten) must match NFC がっこう
        raw = {
            "model": "test",
            "backend": "fake",
            "timing": {"p50_ms": 1.0, "p95_ms": 2.0, "p99_ms": 3.0, "mean_ms": 1.5},
            "memory": {"available": True, "phys_footprint_mb": 10.0, "rss_mb": 12.0},
            "load": {"load_avg_1m": 1.0, "load_avg_5m": 1.0, "load_avg_15m": 1.0},
            "rows": [
                {"id": "r1", "refused": False, "error": "", "elapsed_ms": 1.0, "candidates": ["か\u3099っこう"]},
                {"id": "r2", "refused": False, "error": "", "elapsed_ms": 1.0, "candidates": ["当京", "東京"]},
                {"id": "r3", "refused": True, "error": "Reading_Too_Long", "elapsed_ms": 0.1, "candidates": ["京都"]},
            ],
        }
        scored = eval_external.score_run(rows, raw)
        self.assertEqual(scored["total"], 3)
        self.assertEqual(scored["top1_hits"], 1)
        self.assertEqual(scored["top16_hits"], 2)
        self.assertEqual(scored["refused"], 1)
        self.assertEqual(scored["refusal_errors"], {"Reading_Too_Long": 1})


if __name__ == "__main__":
    unittest.main()

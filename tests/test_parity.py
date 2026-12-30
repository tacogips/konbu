#!/usr/bin/env python3
"""Offline unit tests for scripts/parity.py."""

from __future__ import annotations

import contextlib
import io
import math
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import parity  # noqa: E402


class ParityCompareTests(unittest.TestCase):
    def _run_compare(self, name: str, ref_recs, test_recs, tol: float) -> dict:
        with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            return parity.compare_eval(name, ref_recs, test_recs, tol)

    def test_finite_within_tolerance_passes(self) -> None:
        ref = [([1, 2, 3], 1, [0.1, 2.5, -0.4])]
        tst = [([1, 2, 3], 1, [0.1 + 1e-5, 2.5 - 1e-5, -0.4])]
        res = self._run_compare("ok", ref, tst, 1e-4)
        self.assertTrue(res["passed"])
        self.assertEqual(res["non_finite"], 0)
        self.assertEqual(res["token_mismatches"], 0)
        self.assertEqual(res["argmax_mismatches"], 0)
        self.assertLessEqual(res["max_diff"], 1e-4)

    def test_nan_in_test_logits_fails(self) -> None:
        ref = [([1, 2], 1, [0.1, 2.5, -0.4])]
        tst = [([1, 2], 1, [0.1, float("nan"), -0.4])]
        res = self._run_compare("nan-test", ref, tst, 1e-2)
        self.assertFalse(res["passed"])
        self.assertEqual(res["non_finite"], 1)
        self.assertTrue(math.isinf(res["max_diff"]))

    def test_nan_in_ref_logits_fails(self) -> None:
        ref = [([1, 2], 1, [float("nan"), 2.5, -0.4])]
        tst = [([1, 2], 1, [0.1, 2.5, -0.4])]
        res = self._run_compare("nan-ref", ref, tst, 1e-2)
        self.assertFalse(res["passed"])
        self.assertEqual(res["non_finite"], 1)
        self.assertTrue(math.isinf(res["max_diff"]))

    def test_pos_and_neg_inf_logits_fail(self) -> None:
        ref = [([1, 2], 1, [0.1, 2.5, -0.4])]
        tst_pos = [([1, 2], 1, [0.1, float("inf"), -0.4])]
        res_pos = self._run_compare("pos-inf", ref, tst_pos, 1e-2)
        self.assertFalse(res_pos["passed"])
        self.assertEqual(res_pos["non_finite"], 1)

        tst_neg = [([1, 2], 1, [float("-inf"), 2.5, -0.4])]
        res_neg = self._run_compare("neg-inf", ref, tst_neg, 1e-2)
        self.assertFalse(res_neg["passed"])
        self.assertEqual(res_neg["non_finite"], 1)

        ref_inf = [([1, 2], 1, [0.1, float("inf"), -0.4])]
        tst_same_inf = [([1, 2], 1, [0.1, float("inf"), -0.4])]
        res_both = self._run_compare("both-inf", ref_inf, tst_same_inf, 1e-2)
        self.assertFalse(res_both["passed"])
        self.assertEqual(res_both["non_finite"], 1)

    def test_diff_exceeding_tolerance_fails(self) -> None:
        ref = [([1, 2], 1, [0.1, 2.5, -0.4])]
        tst = [([1, 2], 1, [0.1, 2.5 + 5e-3, -0.4])]
        res = self._run_compare("over-tol", ref, tst, 1e-3)
        self.assertFalse(res["passed"])
        self.assertEqual(res["non_finite"], 0)
        self.assertGreater(res["max_diff"], 1e-3)

    # LE9 regressions: truncated, malformed, or wrong-length parity binaries and comparisons.
    def _write_eval_bin(self, path: Path, records: list[tuple[list[int], int, list[float]]]) -> None:
        import struct
        with path.open("wb") as f:
            for toks, argmax_id, logits in records:
                f.write(struct.pack("<II", len(toks), argmax_id))
                f.write(struct.pack(f"<{len(toks)}I", *toks))
                f.write(struct.pack(f"<{len(logits)}f", *logits))

    def test_load_eval_bin_rejects_truncation_at_every_boundary(self) -> None:
        import struct
        import tempfile

        vsize = parity.VOCAB_SIZE
        full_logits = [0.0] * vsize
        full_logits[1] = 2.0
        rec = ([1, 2, 3], 1, full_logits)

        with tempfile.TemporaryDirectory() as td:
            d = Path(td)
            # Valid 2-record baseline passes.
            good = d / "good.bin"
            self._write_eval_bin(good, [rec, rec])
            loaded = parity.load_eval_bin(good)
            self.assertEqual(len(loaded), 2)
            self.assertEqual(len(loaded[1][2]), vsize)

            raw = good.read_bytes()
            rec_bytes = 8 + 4 * 3 + 4 * vsize
            self.assertEqual(len(raw), 2 * rec_bytes)

            # Truncated header (4 bytes of 2nd record), truncated tokens (10 bytes),
            # 0 logits remaining, 1 logit remaining, vsize-1 logits remaining, misaligned tail.
            bad_lengths = [
                0,                         # empty file
                4,                         # partial first header
                rec_bytes + 4,             # partial 2nd header
                rec_bytes + 8 + 4,         # partial 2nd tokens
                rec_bytes + 8 + 12,        # 0 logits in 2nd record (LE9)
                rec_bytes + 8 + 12 + 4,    # 1 logit in 2nd record (LE9)
                rec_bytes + 8 + 12 + 4 * (vsize - 1),  # 1 logit short
                len(raw) - 1,              # 1 byte short
            ]
            for blen in bad_lengths:
                with self.subTest(truncated_len=blen):
                    bp = d / f"trunc_{blen}.bin"
                    bp.write_bytes(raw[:blen])
                    with self.assertRaises((ValueError, struct.error)):
                        parity.load_eval_bin(bp)

            # Invalid argmax >= VOCAB_SIZE and empty token list rejected.
            bad_argmax = d / "bad_argmax.bin"
            self._write_eval_bin(bad_argmax, [([1, 2], vsize, full_logits)])
            with self.assertRaises(ValueError):
                parity.load_eval_bin(bad_argmax)

            bad_empty_toks = d / "bad_toks.bin"
            self._write_eval_bin(bad_empty_toks, [([], 1, full_logits)])
            with self.assertRaises(ValueError):
                parity.load_eval_bin(bad_empty_toks)

    def test_compare_eval_rejects_short_unequal_and_equally_truncated_sets(self) -> None:
        # 1. Unequal logit vector lengths (e.g. 0 or 1 logit vs 3 logits) must fail.
        ref = [([1, 2], 1, [0.1, 2.5, -0.4])]
        for short_lt in ([], [0.1]):
            with self.subTest(short_logits=len(short_lt)):
                tst = [([1, 2], 1, short_lt)]
                with self.assertRaises((ValueError, RuntimeError)):
                    self._run_compare("short-cand", ref, tst, 1e-2)
                with self.assertRaises((ValueError, RuntimeError)):
                    self._run_compare("short-ref", tst, ref, 1e-2)

        # 2. Both sides equally truncated in logit length when expected_vocab_size is given.
        with self.assertRaises((ValueError, RuntimeError)):
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                parity.compare_eval("both-short-logits", ref, ref, 1e-2, expected_vocab_size=parity.VOCAB_SIZE)

        # 3. Both sides equally truncated in record count when expected_prompts is given.
        with self.assertRaises((ValueError, RuntimeError)):
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                parity.compare_eval("both-short-prompts", ref, ref, 1e-2, expected_prompts=200)

        # 4. Empty record lists rejected.
        with self.assertRaises((ValueError, RuntimeError)):
            self._run_compare("empty", [], [], 1e-2)

    def test_manifest_all_and_unknown_adapter_rejected(self) -> None:
        import json
        import tempfile

        # Real models/models.json names behind `all`.
        names = parity.resolve_models_arg("all")
        self.assertEqual(names, ["zenz-v3.5-xsmall", "nagamochi-v1-stage2", "genmai-90M", "genmai-310M"])
        self.assertEqual(parity.resolve_models_arg("zenz-v3.5-xsmall"), ["zenz-v3.5-xsmall"])
        self.assertEqual(parity.manifest_adapter_for_model("zenz-v3.5-xsmall"), "zenz-hc4")
        self.assertEqual(parity.manifest_adapter_for_model("nagamochi-v1-stage2"), "rwkv7")
        self.assertEqual(parity.manifest_adapter_for_model("genmai-90M"), "gpt2")
        self.assertEqual(parity.manifest_adapter_for_model("genmai-310M"), "gpt2")
        self.assertIsNotNone(parity.get_reference_handler("gpt2"))

        # Custom 3-model manifest: `all` automatically includes the third entry.
        with tempfile.TemporaryDirectory() as td:
            mpath = Path(td) / "models.json"
            mpath.write_text(
                json.dumps({
                    "models": [
                        {"name": "m1", "adapter": "zenz-hc4"},
                        {"name": "m2", "adapter": "rwkv7"},
                        {"name": "m3", "adapter": "third-family"},
                    ]
                }),
                encoding="utf-8",
            )
            self.assertEqual(parity.resolve_models_arg("all", mpath), ["m1", "m2", "m3"])
            self.assertEqual(parity.manifest_adapter_for_model("m3", mpath), "third-family")

            # Unknown adapter is explicitly refused by reference handler lookup.
            with self.assertRaises(RuntimeError) as ctx:
                parity.get_reference_handler("third-family")
            self.assertIn("Unsupported adapter", str(ctx.exception))

    def test_ensure_llama_build_tools_provisions_pinned_venv_when_cmake_missing(self) -> None:
        import hashlib
        import tempfile
        from unittest import mock

        self.assertTrue(parity.LLAMA_BUILD_REQS_PATH.is_file())
        reqs_text = parity.LLAMA_BUILD_REQS_PATH.read_text(encoding="utf-8")
        self.assertIn("cmake==", reqs_text)
        self.assertIn("ninja==", reqs_text)
        self.assertIn("--hash=sha256:", reqs_text)

        with tempfile.TemporaryDirectory() as td:
            vdir = Path(td) / "tools" / "llama-build-venv"
            calls: list[list[str]] = []

            def fake_run(cmd: list[str], **kwargs):
                calls.append(cmd)
                bdir = vdir / "bin"
                bdir.mkdir(parents=True, exist_ok=True)
                if len(cmd) >= 2 and cmd[1] == "venv":
                    (bdir / "python").write_text("", encoding="utf-8")
                elif len(cmd) >= 3 and cmd[1] == "pip" and cmd[2] == "sync":
                    (bdir / "cmake").write_text("", encoding="utf-8")
                    (bdir / "ninja").write_text("", encoding="utf-8")
                return None

            def fake_which(name: str):
                return "/fake/uv" if name == "uv" else None

            with mock.patch.object(parity.shutil, "which", side_effect=fake_which), \
                 mock.patch.object(parity, "run", side_effect=fake_run):
                cmake_bin, ninja_bin = parity.ensure_llama_build_tools(venv_dir=vdir)
                self.assertEqual(cmake_bin, str(vdir / "bin" / "cmake"))
                self.assertEqual(ninja_bin, str(vdir / "bin" / "ninja"))
                self.assertEqual(len(calls), 2)
                self.assertEqual(calls[0][:2], ["/fake/uv", "venv"])
                self.assertIn("--require-hashes", calls[1])
                self.assertIn(str(parity.LLAMA_BUILD_REQS_PATH), calls[1])
                expected_sha = hashlib.sha256(parity.LLAMA_BUILD_REQS_PATH.read_bytes()).hexdigest()
                self.assertEqual((vdir / ".lock.sha256").read_text(encoding="utf-8").strip(), expected_sha)

                # Second call reuses the stamped venv without invoking uv again.
                cmake_bin2, ninja_bin2 = parity.ensure_llama_build_tools(venv_dir=vdir)
                self.assertEqual((cmake_bin2, ninja_bin2), (cmake_bin, ninja_bin))
                self.assertEqual(len(calls), 2)

    def test_prompt_shards_keep_every_prompt_in_order_and_need_every_result(self) -> None:
        import struct
        import tempfile

        def record(text: str) -> bytes:     # laid out as parity-eval writes it, with a length that varies
            tokens = [ord(c) for c in text]
            return struct.pack("<II", len(tokens), 0) + struct.pack(f"<{len(tokens)}I", *tokens) \
                + bytes(4 * parity.VOCAB_SIZE)

        for count, lead in ((200, 0), (200, 1), (201, 1), (5, 1)):
            with tempfile.TemporaryDirectory() as tmp:
                out_dir = Path(tmp)
                prompts = [f"prompt {i}" for i in range(count)]
                (out_dir / "plain.0.bin").write_bytes(b"stale")
                shards = parity.write_prompt_shards(prompts, out_dir, "plain", lead)
                self.assertLessEqual(len(shards), parity.PLAIN_SHARDS)
                self.assertFalse(shards[0][1].exists())
                steps = set()
                for shard_in, shard_out, _ in shards:
                    lines = shard_in.read_text(encoding="utf-8").splitlines()
                    steps |= set(zip(lines, lines[1:]))
                    shard_out.write_bytes(b"".join(map(record, lines)))
                if lead:        # every step from one prompt to the next is still evaluated
                    self.assertEqual(steps, set(zip(prompts, prompts[1:])))
                whole = out_dir / "plain.bin"
                parity.join_shards(shards, whole)
                self.assertEqual(whole.read_bytes(), b"".join(map(record, prompts)))
                shards[-1][1].unlink()
                with self.assertRaises(FileNotFoundError):
                    parity.join_shards(shards, whole)


if __name__ == "__main__":
    unittest.main()

"""Exercise scheduling with tiny local files and stub commands, without a solver."""
import importlib.util
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from raven_output import output as raven_output
import verification as checks


class EvidenceTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(dir=raven_output(ROOT))
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.store = self.root / "logs"
        (self.root / "Model.qnt").write_text('module M { import D.* from "./Dependency" }')
        (self.root / "Dependency.qnt").write_text('module D { val x = 1 }')
        (self.root / "Proof.lean").write_text("import Helper\n")
        (self.root / "Helper.lean").write_text("def x := 1\n")
        rev = patch.object(checks, "raven_revision", return_value="revision")
        self.rev = rev.start()
        self.addCleanup(rev.stop)

    def record(self, paths=("Model.qnt",), **options):
        return checks.run(self.root, self.store, [sys.executable, "-c", "print(42)"], paths, **options)

    def test_native_results(self):
        parse = checks.coverage_module().native_verdict
        for rc, line, refute, expected in [
            (0, "holds safe: veil, 1 state", False, "holds"),
            (1, "violated safe: veil, 7 states", False, "violated"),
            (0, "violated safe: simulator, 7 states, seed 42", True, "violated"),
            (0, "holds wrong: veil, 1 state", False, "error"),
            (0, "holds safe: simulator, 1 state", True, "error"),
            (0, "violated safe: simulator, 7 states", True, "error"),
            (0, "violated safe: veil, 7 states", False, "error"),
            (3, "no verdict", False, "error"),
        ]:
            with self.subTest(line=line):
                self.assertEqual(parse("safe", (rc, line, "", None, ""), refute=refute)[0], expected)

    def test_direct_output_without_link(self):
        import os
        import raven_output
        with tempfile.TemporaryDirectory(dir=self.root, prefix="path with spaces ") as folder:
            with patch.dict(os.environ, RAVEN_OUTPUT_DIR=folder):
                raven_output.output.cache_clear()
                self.addCleanup(raven_output.output.cache_clear)
                self.assertEqual(raven_output.output(), Path(folder))
                self.assertFalse((self.root / ".raven").exists())

    def test_dependencies_and_logs(self):
        for key, dep in [("Model.qnt", "Dependency.qnt"), ("Proof.lean", "Helper.lean")]:
            first = self.record([key])
            self.assertIn(dep, first["inputs"])
            self.assertEqual(first["result"], "passed")
            self.assertEqual(first, self.record([key]))
            (self.root / dep).write_text("-- changed")
            next_run = self.record([key])
            self.assertNotEqual(first["hash"], next_run["hash"])
            Path(next_run["log"]).write_text("truncated")
            self.assertNotEqual(next_run["log"], self.record([key])["log"])
        self.rev.return_value = "updated"
        self.assertNotEqual(next_run["hash"], self.record(["Proof.lean"])["hash"])

    def test_timeout_and_kill(self):
        with patch.object(checks, "execute", return_value=None) as execute:
            self.assertEqual(self.record()["result"], "no verdict")
            self.assertEqual(self.record()["result"], "no verdict")
            execute.assert_called_once()
        with self.assertRaises(ValueError):
            self.record(limit=181)
        with patch.object(checks, "execute", return_value=-9) as execute:
            self.assertEqual(self.record(limit=181, reason="fixture")["result"], "killed")
            self.record(limit=181, reason="fixture")
            self.assertEqual(execute.call_count, 2)
            self.assertIn("KONBU_PARENT_EXCLUSIVE", execute.call_args.kwargs)

    def test_final_inputs_and_outputs(self):
        source = self.root / "app.odin"
        source.write_text("package app")
        (self.root / "README.md").write_text("Documentation")
        artifact = self.root / ".raven/report.json"
        artifact.parent.mkdir()
        self.store = artifact.parent / "logs"
        artifact.write_text("report")
        def final():
            return self.record(["."], outputs=[".raven/report.json"])
        first = final()
        (self.root / "README.md").write_text("Edited documentation")
        self.assertEqual(final(), first)
        source.write_text("package changed")
        self.assertNotEqual(first["hash"], final()["hash"])
        artifact.unlink()
        self.assertEqual(final()["result"], "stale")

    def test_integration_and_slice_plan(self):
        gate_path = ROOT / ".riela/workflows/konbu-ime/gate.py"
        spec = importlib.util.spec_from_file_location("ime_gate", gate_path)
        gate = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(gate)
        plan = [{"checks": [["mise", "run", name] for name in
                            ("test", "test:product", "coverage", "coverage:full", "verify:safety")]}]
        self.assertEqual(gate.slice_commands(plan[0]), [["mise", "run", "verify:safety"]])
        self.assertEqual(gate.integration_commands(plan), [["mise", "run", "test"],
                                                            ["mise", "run", "coverage:full"]])
        self.assertEqual(gate.integration_commands([])[1][-1], "coverage")
        with patch.object(gate, "integrate") as integrate, patch.object(gate, "route"), \
                patch.object(gate, "state", return_value={"claims": {}}), \
                patch.object(gate, "load", return_value=[]), patch.object(gate, "slices", return_value=[{"id": "x"}]):
            gate.joined()
            integrate.assert_not_called()
        (self.root / "bin").mkdir()
        (self.root / "bin/raven").touch()
        ready = checks.subprocess.CompletedProcess([], 0, "ready fixture", "")
        with patch.object(gate, "MAIN", self.root), patch.object(gate, "STATE", self.root), \
                patch.object(gate.subprocess, "run", return_value=ready), \
                patch.object(gate, "run_check", return_value=0) as run_check, \
                patch.object(gate, "slices", return_value=plan), \
                patch.object(checks.coverage_module(), "QUINT_BACKEND", "apalache"):
            self.assertFalse(gate.integrate())
            run_check.assert_not_called()
            with patch.object(checks.coverage_module(), "QUINT_BACKEND", "veil"):
                self.assertTrue(gate.integrate())
                self.assertEqual([call.args[0] for call in run_check.call_args_list],
                                 gate.integration_commands(plan))

    def test_bounded_fallback_records_pass_and_rejects_invalid(self):
        import json
        import os
        import shutil
        import bounded_fallback
        import quint_search

        proj = self.root / "qproj"
        shutil.copytree(ROOT / "tests/coverage/quint_base", proj)
        ev_dir = self.root / "ev"
        spec = (proj / "specs/qmini_spec.qnt").resolve()
        cov = checks.coverage_module()
        files, missing = cov.collect_quint_files(spec.parent, spec.name)
        self.assertEqual(missing, [])
        rq_bin = str(ROOT / "bin/raven-quint")

        with patch.dict(os.environ, {"KONBU_EVIDENCE_DIR": str(ev_dir)}), \
                patch.object(quint_search, "raven_revision", return_value="revision"):
            key, _ = quint_search.identity(
                ROOT,
                [(spec.parent / p, h) for p, h in files],
                [rq_bin, str(spec), "verify", "--main", "qmini_spec", "--invariant", "safe"],
                180,
            )
            # Missing native evidence must fail with usage error (code 2).
            code, rec, msg = bounded_fallback.run_fallback(
                "qmini", "qmini_spec", "safe", reason="Veil no verdict", project_root=proj,
            )
            self.assertEqual(code, 2)
            self.assertIsNone(rec)
            self.assertIn("Missing native evidence", msg)

            # Write valid native no-verdict evidence beside where the bounded record belongs.
            qdir = ev_dir / "quint"
            qdir.mkdir(parents=True, exist_ok=True)
            nlog = qdir / f"{key}-1.log"
            nlog.write_text(json.dumps([3, "", "no verdict", None, ""]), encoding="utf-8")
            (qdir / f"{key}.json").write_text(json.dumps({
                "hash": key,
                "result": "no verdict",
                "log": str(nlog.resolve()),
                "log_hash": checks.digest(nlog),
            }), encoding="utf-8")

            # Passing Apalache run writes the bounded record beside native evidence.
            jlog = ev_dir / "java-pass.log"
            jlog.write_text(
                "# APALACHE version: 0.62.4\nThe outcome is: NoError\n[ok] No violation found (10ms).\n",
                encoding="utf-8",
            )
            def fake_pass_runner(_root, _store, _cmd, _paths, **_kw):
                return {
                    "result": "passed",
                    "exit": 0,
                    "log": str(jlog.resolve()),
                    "log_hash": checks.digest(jlog),
                    "finished": 1798624800.0,
                    "raven": "revision",
                }
            code, rec, msg = bounded_fallback.run_fallback(
                "qmini", "qmini_spec", "safe", reason="Veil no verdict",
                project_root=proj, runner=fake_pass_runner,
            )
            self.assertEqual(code, 0, msg)
            bpath = quint_search.bounded_record_path(ev_dir, key)
            self.assertTrue(bpath.is_file())
            stored = json.loads(bpath.read_text(encoding="utf-8"))
            for field in (
                "native_key", "package", "module", "invariant", "initializer",
                "depth", "options", "result", "date", "log", "log_hash",
            ):
                self.assertIn(field, stored)
            self.assertEqual(stored["native_key"], key)
            self.assertEqual(stored["package"], "qmini")
            self.assertEqual(stored["module"], "qmini_spec")
            self.assertEqual(stored["invariant"], "safe")
            self.assertIsNone(stored["initializer"])
            self.assertEqual(stored["depth"], 4)
            self.assertEqual(stored["options"], [])
            self.assertEqual(stored["result"], "passed")
            self.assertEqual(stored["log"], str(jlog.resolve()))
            self.assertEqual(stored["log_hash"], checks.digest(jlog))

            # Violating Apalache run fails and removes any bounded record for that key.
            v_log = ev_dir / "java-viol.log"
            v_log.write_text(
                "[violation] Found an issue\nThe outcome is: Error\nerror: found a counterexample\n",
                encoding="utf-8",
            )
            def fake_viol_runner(_root, _store, _cmd, _paths, **_kw):
                return {
                    "result": "failed",
                    "exit": 1,
                    "log": str(v_log.resolve()),
                    "log_hash": checks.digest(v_log),
                    "finished": 1798624801.0,
                    "raven": "revision",
                }
            code2, rec2, _ = bounded_fallback.run_fallback(
                "qmini", "qmini_spec", "safe", reason="Veil no verdict",
                project_root=proj, runner=fake_viol_runner,
            )
            self.assertEqual(code2, 1)
            self.assertIsNone(rec2)
            self.assertFalse(bpath.exists())

            # L1: damaged native record with non-object JSON or non-string log returns 2 cleanly.
            (qdir / f"{key}.json").write_text("[]", encoding="utf-8")
            code_arr, rec_arr, msg_arr = bounded_fallback.run_fallback(
                "qmini", "qmini_spec", "safe", reason="Veil no verdict", project_root=proj,
            )
            self.assertEqual(code_arr, 2)
            self.assertIsNone(rec_arr)
            self.assertIn("damaged", msg_arr)

            (qdir / f"{key}.json").write_text(
                json.dumps({"hash": key, "result": "no verdict", "log": 123, "log_hash": "0" * 64}),
                encoding="utf-8",
            )
            code_int, rec_int, _ = bounded_fallback.run_fallback(
                "qmini", "qmini_spec", "safe", reason="Veil no verdict", project_root=proj,
            )
            self.assertEqual(code_int, 2)
            self.assertIsNone(rec_int)

            # L1: quint_search.search ignores non-string log in a damaged native record instead of raising TypeError.
            called = []
            def stub_run():
                called.append(True)
                return (0, "holds safe: veil, 2 states\n", "", None, "")
            res = quint_search.search(
                ROOT,
                [(spec.parent / p, h) for p, h in files],
                [rq_bin, str(spec), "verify", "--main", "qmini_spec", "--invariant", "safe"],
                180,
                stub_run,
                lambda _r: "passed",
            )
            self.assertEqual(res[0], 0)
            self.assertEqual(len(called), 1)

            # L2: validate_bounded_fallback rejects native logs whose payload is not a Veil no verdict.
            for bad_name, bad_payload in [
                ("holds", [0, "holds safe: veil, 2 states\n", "", None, ""]),
                ("sigkill", [-9, "", "", None, ""]),
                ("child_sigkill", [3, "", "raven: no verdict: quint compile ended with exit 137 and no message\n", None, ""]),
            ]:
                with self.subTest(bad_native_payload=bad_name):
                    bad_log = qdir / f"{key}-{bad_name}.log"
                    bad_log.write_text(json.dumps(bad_payload), encoding="utf-8")
                    (qdir / f"{key}.json").write_text(json.dumps({
                        "hash": key,
                        "result": "no verdict",
                        "log": str(bad_log.resolve()),
                        "log_hash": checks.digest(bad_log),
                    }), encoding="utf-8")
                    quint_search.write_bounded_record(ev_dir, key, {
                        "native_key": key,
                        "package": "qmini",
                        "module": "qmini_spec",
                        "invariant": "safe",
                        "initializer": None,
                        "depth": 4,
                        "options": [],
                        "result": "passed",
                        "engine": "apalache",
                        "date": "2026-12-30T10:00:00Z",
                        "log": str(jlog.resolve()),
                        "log_hash": checks.digest(jlog),
                    })
                    ok_v, reason_v, info_v = cov.validate_bounded_fallback(
                        key, "qmini", "qmini_spec", "safe", None, 4, []
                    )
                    self.assertFalse(ok_v, f"expected rejection for {bad_name}")
                    self.assertIsNone(info_v)
                    self.assertIn("does not record a Veil no verdict", reason_v)

    def test_mutant_veil_no_verdict_classification(self):
        cov = checks.coverage_module()
        handoff = (
            "raven: engine simulator (refute): seed 42, 20000 samples, 60 steps, 4 threads\n"
            "raven: no violation in 20000 samples, which proves nothing; checking every reachable state with veil\n"
            "raven: engine veil (refute fallback): checks every reachable state; set fold uses Veil's iteration order\n"
        )
        cases = [
            # Refute path: child crashes, simulator failures/timeouts, setup errors -> False (stays error)
            ("refute_sim_sigkill", True, (3, "", "raven: engine simulator (refute): ...\nraven: no verdict: quint run ended with exit 137 and no message\n", None, ""), False),
            ("refute_sim_error", True, (3, "", "raven: engine simulator (refute): ...\nraven: no verdict: Quint reported errors (quint run exit 1)\n", None, ""), False),
            ("refute_sim_timeout", True, (None, "", "raven: engine simulator (refute): ...\n", "timeout", "timed out"), False),
            ("refute_compile_sigkill_after_handoff", True, (3, "", handoff + "raven: no verdict: quint compile ended with exit 137 and no message\n", None, ""), False),
            ("refute_verify_sigkill_after_handoff", True, (3, "", handoff + "raven: no verdict: quint verify ended with exit 137 and no message\n", None, ""), False),
            ("refute_setup_error_after_handoff", True, (3, "", handoff + "raven: no verdict: Veil is not installed; run: raven veil install\n", None, ""), False),
            # Refute path: genuine Veil no verdict or Veil timeout after handoff -> True (not_decided)
            ("refute_veil_no_verdict", True, (3, "", handoff + "raven: no verdict: Veil could not build a model checker\nraven: checker build hit Lean's recursion limit\n", None, ""), True),
            ("refute_veil_timeout", True, (None, "", handoff, "timeout", "timed out"), True),
            # Verify path: child crashes & setup errors -> False; genuine Veil no verdict -> True
            ("verify_compile_sigkill", False, (3, "", "raven: no verdict: quint compile ended with exit 137 and no message\n", None, ""), False),
            ("verify_bad_quint_version", False, (3, "", "raven: no verdict: Veil requires Quint 0.35.0\n", None, ""), False),
            ("verify_output_dir_error", False, (3, "", "raven: no verdict: cannot prepare the Raven output directory\n", None, ""), False),
            ("verify_direct_sigkill", False, (-9, "", "", None, ""), False),
            ("verify_veil_no_verdict", False, (3, "", "raven: engine veil (default): checks every reachable state; set fold uses Veil's iteration order\nraven: no verdict: Veil could not build a model checker\n", None, ""), True),
            ("verify_veil_timeout", False, (None, "", "", "timeout", "timed out"), True),
        ]
        for label, is_refute, result, expected in cases:
            with self.subTest(case=label):
                self.assertEqual(cov.is_mutant_veil_no_verdict(result, refute=is_refute), expected)


if __name__ == "__main__":
    unittest.main()

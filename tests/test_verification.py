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


if __name__ == "__main__":
    unittest.main()

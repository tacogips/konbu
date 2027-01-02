"""The name of a tool may depend on its source only while the stamp proves where the binary came from."""
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import tool_identity as tool  # noqa: E402


class ToolIdentity(unittest.TestCase):
    def test_raven_is_named_by_bytes_without_a_checkout_path(self) -> None:
        content = tool.CLI.read_bytes()
        self.assertNotIn(str(ROOT).encode(), content)
        for name in ("raven", "raven-lean", "raven-quint"):
            self.assertEqual(tool.identity(ROOT / "bin" / name), tool.file_hash(tool.CLI), name)

    def test_the_worker_is_named_by_source_and_every_change_ends_it(self) -> None:
        name = tool.identity(tool.worker.WORKER)
        self.assertTrue(name.startswith("source:"))
        with tempfile.TemporaryDirectory() as temporary:
            binary, stamp = Path(temporary) / "raven-ir", Path(temporary) / "raven-ir.stamp"
            shutil.copy(tool.worker.WORKER, binary)
            shutil.copy(tool.worker.STAMP, stamp)
            with mock.patch.multiple(tool.worker, WORKER=binary, STAMP=stamp):
                self.assertEqual(tool.identity(binary), name)
                with mock.patch.object(tool.worker, "source_fingerprint", return_value="changed"):
                    self.assertEqual(tool.identity(binary), tool.file_hash(binary))
                good = stamp.read_text()
                stamp.write_text("{")
                self.assertEqual(tool.identity(binary), tool.file_hash(binary))
                stamp.write_text(good)
                binary.write_bytes(b"replaced")
                self.assertEqual(tool.identity(binary), tool.file_hash(binary))
                binary.unlink()
                self.assertEqual(tool.identity(binary), "")


if __name__ == "__main__":
    unittest.main()

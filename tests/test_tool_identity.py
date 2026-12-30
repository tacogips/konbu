"""The name of a tool may depend on its source only while the stamp proves where the binary came from."""
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import tool_identity as tool  # noqa: E402


class ToolIdentity(unittest.TestCase):
    def checkout(self, folder: Path, binary: bytes) -> dict:
        for name in tool.SOURCES:
            (folder / name).mkdir(parents=True)
            (folder / name / "a.odin").write_text("package a\n")
        path = folder / "raven"
        path.write_bytes(binary)
        place = dict(stamp=folder / "stamp.json", root=folder)
        tool.stamp_cli(path, **place)
        return dict(path=path, **place)

    def test_checkouts_share_a_name_and_every_change_ends_it(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            one = self.checkout(Path(temporary) / "one", b"built in one")
            two = self.checkout(Path(temporary) / "two", b"built in two")
            name = tool.identity(**one)
            self.assertTrue(name.startswith("source:"))
            self.assertEqual(name, tool.identity(**two))

            two["path"].write_bytes(b"replaced")                     # not what the stamp names
            self.assertEqual(tool.identity(**two), tool.file_hash(two["path"]))

            source = one["root"] / tool.SOURCES[0] / "a.odin"
            source.write_text("package a // changed\n")              # source newer than the binary
            self.assertEqual(tool.identity(**one), tool.file_hash(one["path"]))
            tool.stamp_cli(**{"binary": one["path"], "stamp": one["stamp"], "root": one["root"]})
            self.assertNotEqual(tool.identity(**one), name)

            one["stamp"].write_text("{")
            self.assertEqual(tool.identity(**one), tool.file_hash(one["path"]))
            one["path"].unlink()
            self.assertEqual(tool.identity(**one), "")

    def test_the_tools_of_this_checkout_are_named_by_source(self) -> None:
        for path in (tool.CLI, ROOT / "bin" / "raven-lean", ROOT / "bin" / "raven-quint", tool.worker.WORKER):
            self.assertTrue(tool.identity(path).startswith("source:"), path)


if __name__ == "__main__":
    unittest.main()

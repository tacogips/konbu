"""Run the upstream path contract against Konbu's own compiled Raven."""
import importlib.util
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("native_paths", ROOT / "vendor/raven/tests/build_paths.py")
suite = importlib.util.module_from_spec(spec)
spec.loader.exec_module(suite)
suite.RAVEN = ROOT / "bin/raven"

if __name__ == "__main__":
    unittest.main(module=suite)

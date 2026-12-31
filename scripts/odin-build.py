"""Run the Odin compiler with a per-package output directory (via Raven's compile store when eligible)."""

import argparse
import os
from pathlib import Path
import subprocess
import sys
import tempfile

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
import odin_build  # noqa: E402
from odin_paths import build_dir  # noqa: E402


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("build", "run", "test"))
    parser.add_argument("package", type=Path)
    parser.add_argument("flags", nargs=argparse.REMAINDER, metavar="ODIN_FLAG")
    argv = sys.argv[1:]
    separator = argv.index("--") if "--" in argv else len(argv)
    args = parser.parse_args(argv[:separator])

    if any(flag == "-out" or flag.startswith("-out:") for flag in args.flags):
        parser.error("Set ODIN_BUILD_ROOT to change the output location.")

    package = args.package.resolve()
    is_source_file = package.is_file() and package.suffix == ".odin"
    if not (package.is_dir() or is_source_file):
        parser.error(f"Expected an Odin package directory or .odin file: {package}")

    package_name = package.stem if is_source_file else package.name
    output_dir = build_dir(package)
    output_name = package_name if args.command == "build" else f"{package_name}-{args.command}"

    command = ["odin", args.command, str(package), f"-out:{output_dir / output_name}"]
    if is_source_file:
        command.append("-file")
    full_cmd = [*command, *args.flags, *argv[separator:]]
    if not is_source_file and args.command in ("build", "test"):
        full_cmd = odin_build.shared(full_cmd, cwd=Path.cwd())
    print(f"Odin output directory: {output_dir}", flush=True)
    with tempfile.TemporaryDirectory(dir=output_dir, prefix="run-") as work:
        env = dict(os.environ, TMPDIR=work + os.sep, TMP=work, TEMP=work)
        return subprocess.run(full_cmd, env=env).returncode


if __name__ == "__main__":
    raise SystemExit(main())

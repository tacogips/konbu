"""Routes ordinary checkout builds and tests through Raven's shared compile store."""

from __future__ import annotations

import os
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PRIVATE_FLAGS = ("-build-mode:", "-overlay", "-export-", "-show-", "-keep-")
# Flags whose inputs the pinned Raven cannot fingerprint or that require direct odin.
DIRECT_FLAGS = {"-print-linker-flags", "-warnings-as-errors", "-file"}
RUNTIME_DEFINES = {
    "ODIN_TEST_NAMES": "-tests:",
    "ODIN_TEST_THREADS": "-threads:",
    "ODIN_TEST_RANDOM_SEED": "-seed:",
}


def shared(argv: list[str], cwd: Path | str = ROOT) -> list[str]:
    args = [str(arg) for arg in argv]
    command = args[3:] if args[:3] == ["mise", "exec", "--"] else args
    if len(command) < 3 or command[0] != "odin" or command[1] not in ("build", "test"):
        return args
    raven_bin = ROOT / "bin" / "raven"
    if not raven_bin.is_file():
        return args
    # Keep symlinked packages in staged copies private.
    directory = Path(os.path.abspath(cwd or ROOT))
    package = Path(os.path.abspath(directory / command[2]))
    if not directory.is_relative_to(ROOT) or not package.is_relative_to(ROOT):
        return args
    if not package.is_dir():
        return args
    verb, operand, *flags = command[1:]
    if any(flag.startswith(PRIVATE_FLAGS) or flag in DIRECT_FLAGS for flag in flags):
        return args
    for flag in flags:
        if flag == "--":
            break
        if flag.startswith("-collection:"):
            _, equals, target = flag.partition("=")
            if equals and not Path(os.path.abspath(directory / target)).is_relative_to(ROOT):
                return args
    if verb == "test":
        compile_flags: list[str] = []
        runtime: list[str] = []
        for index, flag in enumerate(flags):
            if flag == "--":
                runtime.extend(flags[index + 1:])
                break
            if flag.startswith("-out:"):
                continue
            name, equals, value = flag.removeprefix("-define:").partition("=")
            if flag.startswith("-define:") and equals and name in RUNTIME_DEFINES:
                runtime.append(RUNTIME_DEFINES[name] + value)
            else:
                compile_flags.append(flag)
        flags = [*compile_flags, "--", *runtime] if runtime else compile_flags
    return [str(raven_bin), "builds", "odin", verb, operand, *flags]

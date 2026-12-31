"""Shared Odin compiler flags for konbu builds, checks, tests and coverage."""
from __future__ import annotations

from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]

RAVEN_SPEC_ROOT = "vendor/raven/tests/parity_native"
GEKKO_PINNED_REV = "eb44904ec245b0361a7ceb2a1241a2df01ba9bc9"
ATTRIBUTES = ("raven_checked", "raven_wrap")


def common_flags(konbu_root: str | Path = ".") -> list[str]:
    """Collection, attribute and vet flags shared by check, build, run and test."""
    return [
        f"-collection:konbu={konbu_root}",
        "-collection:gekko=vendor/gekko",
        f"-collection:raven={RAVEN_SPEC_ROOT}",
        "-custom-attribute:" + ",".join(ATTRIBUTES),
        "-vet",
    ]


def base_flags(konbu_root: str | Path = ".", *, release: bool = False) -> list[str]:
    """Return the canonical konbu Odin flag list for build/run/test (design 3)."""
    opt = "-o:speed" if release else "-o:none"
    return [*common_flags(konbu_root), opt]


def check_flags(konbu_root: str | Path = ".") -> list[str]:
    """Flags for `odin check` in safety and CI verification."""
    return [
        *common_flags(konbu_root),
        "-vet-nil-deref",
        "-vet-uninitialized",
        "-vet-atomic-access",
    ]


def test_flags(konbu_root: str | Path = ".") -> list[str]:
    """Flags for `odin test` with fatal bad-memory checks."""
    return [
        *base_flags(konbu_root, release=False),
        "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
    ]


def main(argv: list[str]) -> int:
    mode = argv[0] if argv else "base"
    if mode == "base":
        flags = base_flags()
    elif mode == "release":
        flags = base_flags(release=True)
    elif mode == "check":
        flags = check_flags()
    elif mode == "test":
        flags = test_flags()
    else:
        print("usage: odin_flags.py [base|release|check|test]", file=sys.stderr)
        return 2
    print(" ".join(flags))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

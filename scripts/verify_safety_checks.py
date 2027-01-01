#!/usr/bin/env python3
"""Run konbu's strict `odin check` list for `verify:safety` with bounded parallelism."""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
import subprocess
import sys

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
sys.path.insert(0, str(SCRIPT_DIR))
import odin_flags  # noqa: E402

FIXED_TARGETS: list[tuple[str, bool]] = [
    ("core/text", True),
    ("core/dict", True),
    ("core/rank", True),
    ("core/segs", True),
    ("core/lattice", True),
    ("core/kana", True),
    ("core/request", True),
    ("core/compose", True),
    ("core/fix", True),
    ("core/verify", True),
    ("dictfile", True),
    ("dicttoml", True),
    ("engine", True),
    ("correct", True),
    ("cmd/konbu-dict", False),
    ("cmd/konbu-cli", False),
    ("cmd/konbu-eval", False),
    ("tools/odin_scan", False),
    ("replay/request", False),
    ("replay/compose", False),
    ("replay/fix", False),
    ("model", True),
    ("model/bpe", True),
    ("model/gpt2", True),
    ("model/gpt2/metal", True),
    ("model/fetch", True),
    ("cmd/konbu-model", False),
    ("settings", True),
    ("setup", True),
    ("imk", True),
    ("app/konbu", False),
    ("worker", True),
    ("panel", True),
    ("app/konbu-ui", False),
    ("tests/panel_bench", False),
]


def discover_targets(root: Path) -> list[tuple[str, bool]]:
    targets = list(FIXED_TARGETS)
    model_dir = root / "model"
    if model_dir.is_dir():
        for child in sorted(model_dir.iterdir()):
            if not child.is_dir() or child.name in ("bpe", "gpt2", "fetch") or child.name.startswith("."):
                continue
            rel = f"model/{child.name}"
            targets.append((rel, True))
            if (child / "metal").is_dir():
                targets.append((f"{rel}/metal", True))
    return targets


def main() -> int:
    cflags = odin_flags.check_flags(".")
    targets = discover_targets(REPO_ROOT)

    def _check_one(item: tuple[str, bool]) -> tuple[str, int, str]:
        pkg, no_entry = item
        cmd = ["odin", "check", pkg, *(["-no-entry-point"] if no_entry else []), *cflags]
        res = subprocess.run(cmd, cwd=str(REPO_ROOT), capture_output=True, text=True)
        return pkg, res.returncode, (res.stdout or "") + (res.stderr or "")

    results: list[tuple[str, int, str] | None] = [None] * len(targets)
    with ThreadPoolExecutor(max_workers=2) as pool:
        futs = {pool.submit(_check_one, item): idx for idx, item in enumerate(targets)}
        for fut in as_completed(futs):
            results[futs[fut]] = fut.result()

    failed = False
    for entry in results:
        pkg, rc, out = entry or ("?", 1, "missing result")
        if out:
            sys.stdout.write(out)
        if rc != 0:
            print(f"odin check failed for {pkg} (exit {rc})", file=sys.stderr)
            failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())

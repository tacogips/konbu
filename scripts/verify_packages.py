#!/usr/bin/env python3
"""Verify konbu package boundaries from the single package list (scripts/packages.json).

- Discovers all Odin package directories in the repository and fails on any
  unlisted package.
- Derives core sibling bans dynamically from the directories under `core/`.
- Checks Darwin import placement via darwin_imports.py using portable flags
  derived from the package list.
- Executes compiler-backed `deps.py` inspections in a bounded pool and prints
  results in inventory order.
"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import os
from pathlib import Path
import subprocess
import sys

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
DEPS_SCRIPT = REPO_ROOT / ".agents" / "skills" / "odin-package-design" / "scripts" / "deps.py"
DARWIN_IMPORTS_SCRIPT = REPO_ROOT / ".agents" / "skills" / "odin-package-design" / "scripts" / "darwin_imports.py"

EXCLUDED_TOP_DIRS = {
    ".agents",
    ".claude",
    ".codex",
    ".git",
    ".github",
    ".ign",
    ".raven",
    ".riela",
    "_apalache-out",
    "bin",
    "lean-odin",
    "vendor",
}
EXCLUDED_REL_PREFIXES = ("tests/coverage",)


def discover_odin_packages(root: Path) -> list[str]:
    """Find every directory in `root` containing at least one `.odin` file."""
    pkgs: set[str] = set()
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False):
        rel = Path(dirpath).relative_to(root)
        parts = rel.parts
        if not parts:
            dirnames[:] = sorted(
                d for d in dirnames
                if d not in EXCLUDED_TOP_DIRS
                and not d.startswith(".")
                and not (root / d).is_symlink()
            )
            continue
        rel_posix = rel.as_posix()
        if any(rel_posix == p or rel_posix.startswith(p + "/") for p in EXCLUDED_REL_PREFIXES):
            dirnames[:] = []
            continue
        dirnames[:] = sorted(
            d for d in dirnames
            if not d.startswith(".") and not (Path(dirpath) / d).is_symlink()
        )
        if any(fn.endswith(".odin") for fn in filenames):
            pkgs.add(rel_posix)
    return sorted(pkgs)


def discover_core_dirs(root: Path) -> list[str]:
    core_root = root / "core"
    if not core_root.is_dir():
        return []
    return sorted(
        f"core/{d.name}"
        for d in core_root.iterdir()
        if d.is_dir() and not d.name.startswith(".") and not d.is_symlink()
    )


def _dedup(items: list[str]) -> list[str]:
    seen: set[str] = set()
    out: list[str] = []
    for x in items:
        if x not in seen:
            seen.add(x)
            out.append(x)
    return out


def resolve_rules(root: Path, inventory: dict) -> tuple[list[dict], list[str], list[str]]:
    """Expand inventory entries into concrete deps.py invocations and portable trees.

    Returns (resolved_entries, portable_trees, errors).
    """
    errors: list[str] = []
    core_dirs = discover_core_dirs(root)
    discovered = set(discover_odin_packages(root))

    default_collections: dict[str, str] = dict(inventory.get("default_collections", {}))
    default_attributes: list[str] = list(inventory.get("default_attributes", []))
    core_base_forbid: list[str] = list(inventory.get("core_base_forbid", []))

    raw_packages = inventory.get("packages", [])
    listed_paths: list[str] = []
    listed_non_raven: set[str] = set()
    seen_paths: set[str] = set()

    for entry in raw_packages:
        p = entry["path"]
        if p in seen_paths:
            errors.append(f"duplicate package entry: {p}")
        seen_paths.add(p)
        listed_paths.append(p)
        if entry.get("kind") != "raven":
            listed_non_raven.add(p)

    unlisted = sorted(discovered - listed_non_raven)
    missing = sorted(listed_non_raven - discovered)
    for p in unlisted:
        errors.append(f"unlisted Odin package: {p}")
    for p in missing:
        errors.append(f"listed Odin package not found on disk: {p}")

    resolved: list[dict] = []
    portable_trees: list[str] = []
    core_portable_added = False

    for entry in raw_packages:
        path = entry["path"]
        kind = entry.get("kind", "library")
        if "collections" in entry:
            collections = dict(entry["collections"])
        else:
            collections = dict(default_collections)
            collections.update(entry.get("extra_collections", {}))

        if "attributes" in entry:
            attributes = list(entry["attributes"])
        else:
            attributes = list(default_attributes)

        require = list(entry.get("require", []))
        forbid = list(entry.get("forbid", []))
        forbid_tests_under = list(entry.get("forbid_tests_under", []))

        if kind == "core":
            sibling_bans = [c for c in core_dirs if c != path]
            forbid = _dedup([*sibling_bans, *core_base_forbid, *forbid])
            forbid_tests_under = _dedup(["core", *forbid_tests_under])
        elif entry.get("forbid_other_core"):
            allowed_core = set(entry.get("allow_core", []))
            other_core = [c for c in core_dirs if c not in allowed_core]
            forbid = _dedup([*other_core, *forbid])
        else:
            forbid = _dedup(forbid)
            forbid_tests_under = _dedup(forbid_tests_under)

        if entry.get("portable"):
            if kind == "core":
                if not core_portable_added:
                    portable_trees.append("core")
                    core_portable_added = True
            else:
                portable_trees.append(path)

        resolved.append({
            "path": path,
            "kind": kind,
            "collections": collections,
            "attributes": attributes,
            "require": _dedup(require),
            "forbid": forbid,
            "forbid_tests_under": forbid_tests_under,
        })

    return resolved, portable_trees, errors


def build_deps_argv(rule: dict, deps_script: Path) -> list[str]:
    argv = [sys.executable, "-B", str(deps_script), rule["path"]]
    for name, target in rule["collections"].items():
        argv.extend(["--collection", f"{name}={target}"])
    for attr in rule["attributes"]:
        argv.extend(["--attribute", attr])
    for req in rule["require"]:
        argv.extend(["--require", req])
    for fbd in rule["forbid"]:
        argv.extend(["--forbid", fbd])
    for prod in rule["forbid_tests_under"]:
        argv.extend(["--forbid-tests-under", prod])
    return argv


def run_verify(
    root: Path,
    inventory_path: Path,
    *,
    workers: int = 3,
    skip_darwin_imports: bool = False,
    print_rules: bool = False,
) -> int:
    root = root.resolve()
    inventory = json.loads(inventory_path.read_text(encoding="utf-8"))
    resolved, portable_trees, errors = resolve_rules(root, inventory)

    if print_rules:
        print(json.dumps({
            "portable_trees": portable_trees,
            "packages": resolved,
            "errors": errors,
        }, indent=2, sort_keys=True))
        return 1 if errors else 0

    if errors:
        for err in errors:
            print(f"verify:packages error: {err}", file=sys.stderr)
        return 1

    if not skip_darwin_imports:
        di_cmd = [sys.executable, "-B", str(DARWIN_IMPORTS_SCRIPT), "."]
        for tree in portable_trees:
            di_cmd.extend(["--portable", tree])
        di_res = subprocess.run(di_cmd, cwd=str(root), capture_output=True, text=True)
        if di_res.stdout:
            sys.stdout.write(di_res.stdout)
        if di_res.stderr:
            sys.stderr.write(di_res.stderr)
        if di_res.returncode != 0:
            return di_res.returncode

    def _run_one(rule: dict) -> tuple[int, str, str]:
        cmd = build_deps_argv(rule, DEPS_SCRIPT)
        res = subprocess.run(cmd, cwd=str(root), capture_output=True, text=True)
        return res.returncode, res.stdout or "", res.stderr or ""

    results: list[tuple[int, str, str] | None] = [None] * len(resolved)
    pool_size = max(1, min(2, workers, len(resolved))) if resolved else 1
    with ThreadPoolExecutor(max_workers=pool_size) as pool:
        fut_map = {pool.submit(_run_one, rule): idx for idx, rule in enumerate(resolved)}
        for fut in as_completed(fut_map):
            results[fut_map[fut]] = fut.result()

    failed = False
    for idx, rule in enumerate(resolved):
        rc, out, err = results[idx] or (1, "", "missing result")
        if out:
            sys.stdout.write(out)
        if err:
            sys.stderr.write(err)
        if rc != 0:
            print(f"verify:packages failed for {rule['path']} (exit {rc})", file=sys.stderr)
            failed = True
    return 1 if failed else 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default=str(REPO_ROOT), help="Project root directory")
    parser.add_argument("--inventory", default=None, help="Path to packages.json")
    parser.add_argument("--workers", type=int, default=2, help="Bounded worker pool size for deps.py")
    parser.add_argument("--skip-darwin-imports", action="store_true", help="Skip darwin_imports.py check")
    parser.add_argument("--print-rules", action="store_true", help="Print expanded rules JSON and exit")
    args = parser.parse_args(argv)
    root = Path(args.root).resolve()
    inv = Path(args.inventory).resolve() if args.inventory else (root / "scripts" / "packages.json")
    return run_verify(
        root,
        inv,
        workers=max(1, args.workers),
        skip_darwin_imports=args.skip_darwin_imports,
        print_rules=args.print_rules,
    )


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

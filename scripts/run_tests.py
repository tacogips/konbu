#!/usr/bin/env python3
"""Run konbu Odin unit tests in groups using scripts/packages.json.

- Fails if any package containing `*_test.odin` belongs to no test group.
- Builds and runs pooled groups (`cmd/konbu-cli -all-packages`,
  `cmd/konbu-model -all-packages`, `cmd/konbu-dict`, `core/request`,
  `tools/odin_scan`, `settings`) with bounded concurrency, fatal bad-memory
  checks, and exact test-name verification against every package assigned to
  each group.
- Runs serialized groups (`imk`, `worker` with ASan/TSan, `panel`, `konbu-ui`)
  in deterministic order.
"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import os
from pathlib import Path
import re
import subprocess
import sys

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent
sys.path.insert(0, str(SCRIPT_DIR))
import odin_flags  # noqa: E402
from verify_packages import EXCLUDED_REL_PREFIXES, EXCLUDED_TOP_DIRS  # noqa: E402

PKG_DECL_RE = re.compile(r"(?m)^\s*package\s+([A-Za-z_][A-Za-z0-9_]*)\b")
TEST_PROC_RE = re.compile(
    r"@\(\s*test\s*\)\s*(?:@[^\n]*\n\s*)*([A-Za-z_][A-Za-z0-9_]*)\s*::\s*proc\b"
)
EXECUTED_TEST_RE = re.compile(r"::\s+([A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*)\s*$")


def discover_test_packages(root: Path) -> list[str]:
    """Return every package directory in `root` containing at least one `*_test.odin`."""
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
        if any(fn.endswith("_test.odin") for fn in filenames):
            pkgs.add(rel_posix)
    return sorted(pkgs)


def _file_matches_platform(path: Path, text: str) -> bool:
    is_darwin = sys.platform == "darwin"
    if path.name.endswith("_darwin_test.odin") and not is_darwin:
        return False
    if path.name.endswith("_other_test.odin") and is_darwin:
        return False
    for line in text.splitlines()[:8]:
        s = line.strip()
        if not s:
            continue
        if s.startswith("#+build"):
            tags = s.split()[1:]
            if "!darwin" in tags and is_darwin:
                return False
            if "darwin" in tags and not is_darwin:
                return False
        elif not s.startswith("#+") and not s.startswith("//"):
            break
    return True


def expected_tests_for_package(pkg_dir: Path) -> set[str]:
    """Extract `odin_pkg.proc_name` for every `@(test)` procedure in `pkg_dir`."""
    names: set[str] = set()
    for tf in sorted(pkg_dir.glob("*_test.odin")):
        raw = tf.read_text(encoding="utf-8")
        if not _file_matches_platform(tf, raw):
            continue
        m_pkg = PKG_DECL_RE.search(raw)
        if not m_pkg:
            continue
        pkg_name = m_pkg.group(1)
        for m in TEST_PROC_RE.finditer(raw):
            names.add(f"{pkg_name}.{m.group(1)}")
    return names


def check_test_group_coverage(root: Path, inventory: dict) -> tuple[dict[str, list[str]], list[str]]:
    """Verify every package with `*_test.odin` belongs to a declared test group."""
    errors: list[str] = []
    groups = inventory.get("test_groups", {})
    by_path = {e["path"]: e for e in inventory.get("packages", [])}
    discovered = discover_test_packages(root)
    group_members: dict[str, list[str]] = {g: [] for g in groups}

    for pkg in discovered:
        entry = by_path.get(pkg)
        if entry is None:
            errors.append(f"package with tests is not listed in packages.json: {pkg}")
            continue
        grp = entry.get("test_group")
        if not grp:
            errors.append(f"package with tests belongs to no test group: {pkg}")
            continue
        if grp not in groups:
            errors.append(f"package {pkg} references unknown test group: {grp}")
            continue
        group_members[grp].append(pkg)

    for grp_name, grp_cfg in groups.items():
        members = group_members[grp_name]
        is_all = bool(grp_cfg.get("all_packages"))
        if is_all and grp_cfg.get("mode") != "pool":
            errors.append(
                f"test group '{grp_name}' sets all_packages=true but mode is {grp_cfg.get('mode')!r} (only 'pool' runs -all-packages)"
            )
            continue
        if not is_all:
            entry_pkg = grp_cfg.get("entry")
            if entry_pkg:
                for pkg in members:
                    if pkg != entry_pkg:
                        errors.append(
                            f"single-package test group '{grp_name}' (entry={entry_pkg}) cannot cover package: {pkg}"
                        )
            elif len(members) > 1:
                errors.append(
                    f"single-package test group '{grp_name}' cannot cover multiple packages: {', '.join(members)}"
                )

    return group_members, errors


def parse_executed_tests(output: str) -> set[str]:
    found: set[str] = set()
    for line in output.splitlines():
        m = EXECUTED_TEST_RE.search(line)
        if m:
            found.add(m.group(1))
    return found


def run_pool_group(
    root: Path,
    group_name: str,
    group_cfg: dict,
    member_pkgs: list[str],
    test_flags: list[str],
) -> tuple[int, str, set[str], list[str]]:
    entry = group_cfg["entry"]
    threads = group_cfg.get("threads")
    thread_flags = [f"-define:ODIN_TEST_THREADS={int(threads)}"] if threads else []
    cmd = [
        sys.executable,
        "-B",
        str(SCRIPT_DIR / "odin-build.py"),
        "test",
        entry,
        *test_flags,
        *(["-all-packages"] if group_cfg.get("all_packages") else []),
        *thread_flags,
        "-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true",
    ]
    res = subprocess.run(cmd, cwd=str(root), capture_output=True, text=True)
    combined = (res.stdout or "") + (res.stderr or "")
    ran = parse_executed_tests(combined)
    errs: list[str] = []
    if res.returncode != 0:
        errs.append(f"test group '{group_name}' ({entry}) exited {res.returncode}")
    else:
        expected: set[str] = set()
        for p in member_pkgs:
            expected |= expected_tests_for_package(root / p)
        missing = sorted(expected - ran)
        if missing:
            errs.append(
                f"test group '{group_name}' ({entry}) missed {len(missing)} expected test(s): {', '.join(missing)}"
            )
    return res.returncode, combined, ran, errs


def run_serial_group(root: Path, group_name: str, group_cfg: dict, test_flags: list[str]) -> tuple[int, str]:
    if "runner" in group_cfg:
        cmd = [sys.executable, "-B", group_cfg["runner"]]
        res = subprocess.run(cmd, cwd=str(root))
        return res.returncode, ""

    entry = group_cfg["entry"]
    inline_flags = ["-define:ODIN_TEST_INLINE=true"] if group_cfg.get("inline") else []
    base_cmd = [
        sys.executable,
        "-B",
        str(SCRIPT_DIR / "odin-build.py"),
        "test",
        entry,
        *test_flags,
        *inline_flags,
    ]
    res = subprocess.run(base_cmd, cwd=str(root))
    if res.returncode != 0:
        return res.returncode, f"test group '{group_name}' ({entry}) failed"

    for san in group_cfg.get("sanitizers", []):
        env = dict(os.environ)
        extra_san_flags: list[str] = []
        if san == "address":
            env["ASAN_OPTIONS"] = "detect_stack_use_after_return=1"
            if entry != "worker":
                extra_san_flags.append("-define:KONBU_ASAN_SHIM=true")
        san_cmd = [
            sys.executable,
            "-B",
            str(SCRIPT_DIR / "odin-build.py"),
            "test",
            entry,
            *test_flags,
            "-debug",
            f"-sanitize:{san}",
            *extra_san_flags,
            *inline_flags,
        ]
        res_s = subprocess.run(san_cmd, cwd=str(root), env=env)
        if res_s.returncode != 0:
            return res_s.returncode, f"test group '{group_name}' ({entry}, sanitize={san}) failed"
    return 0, ""


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default=str(REPO_ROOT), help="Project root directory")
    parser.add_argument("--inventory", default=None, help="Path to packages.json")
    parser.add_argument("--mode", choices=("all", "pool", "serial"), default="all")
    parser.add_argument("--workers", type=int, default=2, help="Bounded worker pool size for pooled test groups")
    parser.add_argument("--check-only", action="store_true", help="Only verify every package with tests belongs to a group")
    parser.add_argument("--write-test-names", default=None, help="Write sorted executed pooled test names JSON")
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    inv_path = Path(args.inventory).resolve() if args.inventory else (root / "scripts" / "packages.json")
    inventory = json.loads(inv_path.read_text(encoding="utf-8"))

    group_members, errors = check_test_group_coverage(root, inventory)
    if errors:
        for err in errors:
            print(f"test group coverage error: {err}", file=sys.stderr)
        return 1
    if args.check_only:
        total_pkgs = sum(len(v) for v in group_members.values())
        print(f"test group coverage OK: {total_pkgs} test packages across {len(group_members)} groups")
        return 0

    test_flags = odin_flags.test_flags(root)
    groups = inventory.get("test_groups", {})
    failed = False
    all_ran: set[str] = set()

    if args.mode in ("all", "pool"):
        pool_groups = [(name, cfg) for name, cfg in groups.items() if cfg.get("mode") == "pool"]
        results: list[tuple[int, str, set[str], list[str]] | None] = [None] * len(pool_groups)
        pool_size = max(1, min(2, args.workers, len(pool_groups))) if pool_groups else 1
        with ThreadPoolExecutor(max_workers=pool_size) as pool:
            fut_map = {
                pool.submit(
                    run_pool_group,
                    root,
                    name,
                    cfg,
                    group_members.get(name, []),
                    test_flags,
                ): idx
                for idx, (name, cfg) in enumerate(pool_groups)
            }
            for fut in as_completed(fut_map):
                results[fut_map[fut]] = fut.result()

        for idx, (name, cfg) in enumerate(pool_groups):
            rc, out, ran, errs = results[idx] or (1, "", set(), ["missing group result"])
            print(f"=== test group: {name} ({cfg['entry']}) ===", flush=True)
            sys.stdout.write(out)
            sys.stdout.flush()
            all_ran |= ran
            if rc != 0 or errs:
                failed = True
                for e in errs:
                    print(f"ERROR: {e}", file=sys.stderr)

        if args.write_test_names:
            Path(args.write_test_names).write_text(
                json.dumps(sorted(all_ran), indent=2) + "\n", encoding="utf-8"
            )
        if failed:
            return 1

    if args.mode in ("all", "serial"):
        serial_groups = [(name, cfg) for name, cfg in groups.items() if cfg.get("mode") == "serial"]
        for name, cfg in serial_groups:
            rc, msg = run_serial_group(root, name, cfg, test_flags)
            if rc != 0:
                if msg:
                    print(f"ERROR: {msg}", file=sys.stderr)
                return rc

    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

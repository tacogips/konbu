"""Run one original bounded check only after the same native check gave no verdict."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import sys

import coverage as cov
import quint_search
import verification

ROOT = Path(__file__).resolve().parents[1]


def run_fallback(
    package: str,
    module: str,
    invariant: str,
    *,
    init: str | None = None,
    limit: int = 180,
    native_limit: int = 180,
    reason: str = "",
    project_root: Path = ROOT,
    runner=None,
) -> tuple[int, dict | None, str]:
    """Run one bounded Java check after verified native no verdict and record a pass beside native evidence."""
    if not reason.strip():
        return 2, None, "A specific fallback reason is required"
    packages = json.loads((project_root / "coverage/map.json").read_text(encoding="utf-8")).get("packages", {})
    if package not in packages:
        return 2, None, f"Unknown package {package!r} in coverage/map.json"
    cfg = packages[package]
    checks = cfg.get("verify_modules") or [cfg["module"]]
    entries = [x if isinstance(x, dict) else {"module": x} for x in checks]
    matches = [
        x for x in entries
        if (x["module"], x.get("invariant", cfg.get("invariant", "safe")), x.get("init"))
        == (module, invariant, init)
    ]
    if len(matches) != 1:
        return 2, None, "Select exactly one check from coverage/map.json"
    spec = (project_root / cfg["spec"]).resolve()
    files, missing = cov.collect_quint_files(spec.parent, spec.name)
    if missing:
        return 2, None, f"Imports missing {missing}"
    vopts = list(matches[0].get("options") or cfg.get("apalache_options") or [])
    opts = ["--main", module, "--invariant", invariant]
    if init:
        opts.extend(["--init", init])
    raven_quint_bin = cov.resolve_tool_binary("raven-quint", default_path=ROOT / "bin/raven-quint")
    key, _ = quint_search.identity(
        ROOT,
        [(spec.parent / p, h) for p, h in files],
        [raven_quint_bin, str(spec), "verify", *opts, *vopts],
        native_limit,
    )
    store = verification.evidence_store(ROOT)
    evidence = quint_search.native_record_path(store, key)
    if not evidence.is_file():
        return 2, None, "Missing native evidence for these inputs"
    try:
        prior = json.loads(evidence.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return 2, None, "Native evidence record is damaged"
    if not isinstance(prior, dict):
        return 2, None, "Native evidence record is damaged"
    prior_log_str = prior.get("log")
    if (
        prior.get("result") != "no verdict"
        or prior.get("hash") != key
        or not isinstance(prior_log_str, str)
        or not prior_log_str
    ):
        return 2, None, "This check has no verified reason to use Java"
    prior_log = Path(prior_log_str)
    if not prior_log.is_file() or verification.digest(prior_log) != prior.get("log_hash"):
        return 2, None, "This check has no verified reason to use Java"
    try:
        prior_tuple = json.loads(prior_log.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return 2, None, "Native evidence log is damaged"
    if (
        not isinstance(prior_tuple, list)
        or len(prior_tuple) != 5
        or not cov.is_native_no_verdict(tuple(prior_tuple))
        or cov._is_native_tool_crash_or_setup_error(tuple(prior_tuple))
    ):
        return 2, None, "This check has no verified reason to use Java"

    depth = int(cfg["depth"])
    spec_arg = cfg["spec"] if project_root == ROOT else str(spec)
    command = [
        "mise", "exec", "java@temurin-21.0.13.1+2.0.LTS", "--", "bin/raven", "quint",
        "verify", spec_arg, "--backend", "apalache", *opts, "--max-steps", str(depth),
        *vopts,
    ]
    run_fn = runner or verification.run
    row = run_fn(project_root, store, command, [cfg["spec"]], limit=limit, reason=f"{key} {reason.strip()}")
    log_path = Path(row["log"]).resolve()
    text = log_path.read_text(encoding="utf-8", errors="replace") if log_path.is_file() else ""
    ok_log, detail, rep_ver = cov.verify_apalache_bounded_log(text)
    ok_exit, detail_exit, _ = cov.verify_apalache_succeeded(row["exit"], text, "", None, "")
    ok = ok_log and ok_exit and row["result"] == "passed"
    if ok:
        finished = row.get("finished")
        if isinstance(finished, (int, float)):
            date_str = datetime.fromtimestamp(finished, tz=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        else:
            date_str = cov.utc_now_iso()
        record = {
            "native_key": key,
            "package": package,
            "module": module,
            "invariant": invariant,
            "initializer": init,
            "depth": depth,
            "options": vopts,
            "result": "passed",
            "engine": "apalache",
            "date": date_str,
            "log": str(log_path),
            "log_hash": row["log_hash"],
            "reason": reason.strip(),
            "raven": row.get("raven", verification.raven_revision(ROOT)),
            "apalache_version": rep_ver,
        }
        rec_path = quint_search.write_bounded_record(store, key, record)
        msg = f"Veil no verdict {key} bounded check {row['result']} {detail} {log_path} record {rec_path}"
        return 0, record, msg
    quint_search.remove_bounded_record(store, key)
    fail_detail = detail if not ok_log else detail_exit
    msg = f"Veil no verdict {key} bounded check {row['result']} {fail_detail} {log_path}"
    return 1, None, msg


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package")
    parser.add_argument("module")
    parser.add_argument("invariant")
    parser.add_argument("--init")
    parser.add_argument("--limit", type=int, default=180)
    parser.add_argument("--native-limit", type=int, default=180)
    parser.add_argument("--root", default=str(ROOT))
    parser.add_argument("--reason", required=True)
    args = parser.parse_args()
    code, _, msg = run_fallback(
        args.package,
        args.module,
        args.invariant,
        init=args.init,
        limit=args.limit,
        native_limit=args.native_limit,
        reason=args.reason,
        project_root=Path(args.root).resolve(),
    )
    if code == 2:
        parser.error(msg)
    print(msg)
    return code


if __name__ == "__main__":
    sys.exit(main())

"""Run one original bounded check only after the same native check gave no verdict."""
import argparse
import json
from pathlib import Path
import sys

import coverage as cov
import quint_search
import verification

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("package")
    parser.add_argument("module")
    parser.add_argument("invariant")
    parser.add_argument("--init")
    parser.add_argument("--limit", type=int, default=180)
    parser.add_argument("--reason", required=True)
    args = parser.parse_args()
    if not args.reason.strip():
        parser.error("A specific fallback reason is required")
    cfg = json.loads((ROOT / "coverage/map.json").read_text())["packages"][args.package]
    checks = cfg.get("verify_modules") or [cfg["module"]]
    entries = [x if isinstance(x, dict) else {"module": x} for x in checks]
    matches = [x for x in entries if (x["module"], x.get("invariant", cfg.get("invariant", "safe")), x.get("init"))
               == (args.module, args.invariant, args.init)]
    if len(matches) != 1:
        parser.error("Select exactly one check from coverage/map.json")
    spec = ROOT / cfg["spec"]
    files, missing = cov.collect_quint_files(spec.parent, spec.name)
    if missing:
        parser.error(f"Imports missing {missing}")
    opts = ["--main", args.module, "--invariant", args.invariant]
    if args.init:
        opts.extend(["--init", args.init])
    key, _ = quint_search.identity(ROOT, [(spec.parent / p, h) for p, h in files],
                                   [str(ROOT / "bin/raven-quint"), str(spec), "verify", *opts], 180)
    store = verification.evidence_store(ROOT)
    evidence = store / "quint" / f"{key}.json"
    if not evidence.is_file():
        parser.error("Missing native evidence for these inputs")
    prior = json.loads(evidence.read_text())
    if (prior["result"] != "no verdict" or prior["hash"] != key or
            verification.digest(Path(prior["log"])) != prior["log_hash"]):
        parser.error("This check has no verified reason to use Java")
    command = ["mise", "exec", "java@temurin-21.0.13.1+2.0.LTS", "--", "bin/raven", "quint",
               "verify", cfg["spec"], "--backend", "apalache", *opts, "--max-steps", str(cfg["depth"]),
               *matches[0].get("options", cfg.get("apalache_options", []))]
    row = verification.run(ROOT, store, command, [cfg["spec"]], limit=args.limit, reason=f"{key} {args.reason}")
    text = Path(row["log"]).read_text(errors="replace")
    ok, detail, _ = cov.verify_apalache_succeeded(row["exit"], text, "", None, "")
    print("Veil no verdict", key, "bounded check", row["result"], detail, row["log"])
    return 0 if ok and row["result"] == "passed" else 1


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Validate consistency between raven.json and coverage/map.json."""

from __future__ import annotations

import json
from pathlib import Path


def _model_entries(models_cfg: dict, spec_rel: str) -> list[dict]:
    raw = models_cfg.get(spec_rel)
    if raw is None:
        return []
    if isinstance(raw, dict):
        return [raw]
    if isinstance(raw, list):
        return [e for e in raw if isinstance(e, dict)]
    return []


def validate_manifest(project_root: Path, cov_map: dict | None = None) -> list[str]:
    """Return a list of discrepancies between raven.json and coverage/map.json.

    Checks that every Quint package in coverage/map.json is represented in raven.json
    with at least as strong samples, traces, steps, matching seed and invariant,
    every witness in refute, every verify_modules (module, init, invariant) in verify,
    and every replay directory in replays.
    """
    raven_path = project_root / "raven.json"
    if not raven_path.is_file():
        return [f"missing raven.json at {raven_path}"]
    if cov_map is None:
        map_path = project_root / "coverage" / "map.json"
        if not map_path.is_file():
            return [f"missing coverage/map.json at {map_path}"]
        cov_map = json.loads(map_path.read_text(encoding="utf-8"))

    try:
        raven_cfg = json.loads(raven_path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as exc:
        return [f"cannot parse raven.json: {exc}"]

    models_cfg = raven_cfg.get("models") or {}
    replays_cfg = raven_cfg.get("replays") or {}
    packages_cfg = cov_map.get("packages") or {}
    problems: list[str] = []

    for pkg, cfg in sorted(packages_cfg.items()):
        if cfg.get("kind") != "quint":
            continue
        spec_rel = Path(cfg["spec"]).as_posix()
        entries = _model_entries(models_cfg, spec_rel)
        if not entries:
            problems.append(f"raven.json missing models[{spec_rel!r}] for package {pkg}")
            continue

        main_mod = str(cfg["module"])
        default_inv = str(cfg.get("invariant") or "safe")
        sim_entries = [e for e in entries if (e.get("main") or main_mod) == main_mod]
        if not sim_entries:
            problems.append(f"raven.json models[{spec_rel!r}] has no entry for main module {main_mod!r}")
        else:
            replay = cfg.get("replay") or {}
            req_traces = int(replay.get("traces", 40))
            req_steps = int(replay.get("steps", 35))
            req_seed = int(replay.get("seed", 42))
            req_samples = int(cfg.get("samples", max(req_traces, 5000)))

            # At least one main entry must match invariant & seed and meet samples/traces/steps bounds.
            matched_sim = False
            for ent in sim_entries:
                ent_inv = str(ent.get("invariant") or "safe")
                ent_seed = int(ent.get("seed", 42))
                ent_samples = int(ent.get("samples", 0))
                ent_traces = int(ent.get("traces", 0))
                ent_steps = int(ent.get("steps", 0))
                if (
                    ent_inv == default_inv
                    and ent_seed == req_seed
                    and ent_samples >= req_samples
                    and ent_traces >= req_traces
                    and ent_steps >= req_steps
                ):
                    matched_sim = True
                    break
            if not matched_sim:
                problems.append(
                    f"raven.json models[{spec_rel!r}] ({main_mod}) is weaker than coverage/map.json "
                    f"(need invariant={default_inv}, seed={req_seed}, samples>={req_samples}, "
                    f"traces>={req_traces}, steps>={req_steps})"
                )

            # Every witness in coverage/map.json must be in refute of a matching main entry.
            all_refutes: set[str] = set()
            for ent in sim_entries:
                for w in ent.get("refute") or []:
                    all_refutes.add(str(w))
            for w in cfg.get("witnesses") or []:
                if w not in all_refutes:
                    problems.append(
                        f"raven.json models[{spec_rel!r}] ({main_mod}) missing witness {w!r} in refute"
                    )

        # Every verify_modules entry must be verified in raven.json with matching module, init, invariant.
        verify_mods = cfg.get("verify_modules") or [main_mod]
        for ventry in verify_mods:
            vmod = ventry["module"] if isinstance(ventry, dict) else str(ventry)
            vinit = (ventry.get("init") if isinstance(ventry, dict) else None) or "init"
            vinv = (ventry.get("invariant") if isinstance(ventry, dict) else None) or default_inv
            found_verify = False
            for ent in entries:
                ent_mod = str(ent.get("main") or main_mod)
                ent_init = str(ent.get("init") or "init")
                ent_ver = [str(x) for x in (ent.get("verify") or [])]
                if ent_mod == vmod and ent_init == vinit and vinv in ent_ver:
                    found_verify = True
                    break
            if not found_verify:
                problems.append(
                    f"raven.json models[{spec_rel!r}] missing verify check "
                    f"module={vmod!r}, init={vinit!r}, invariant={vinv!r}"
                )

        # Replay directory must be configured in raven.json["replays"] referencing this spec.
        replay_cfg = cfg.get("replay")
        if replay_cfg and replay_cfg.get("dir"):
            rdir = Path(replay_cfg["dir"]).as_posix()
            rent = replays_cfg.get(rdir)
            if not isinstance(rent, dict):
                problems.append(f"raven.json missing replays[{rdir!r}] for package {pkg}")
            else:
                rmods = [Path(m).as_posix() for m in (rent.get("models") or [])]
                if spec_rel not in rmods:
                    problems.append(
                        f"raven.json replays[{rdir!r}].models does not include {spec_rel!r}"
                    )

    return problems


def main() -> int:
    root = Path(__file__).resolve().parents[1]
    problems = validate_manifest(root)
    if problems:
        for p in problems:
            print(f"FAIL: {p}")
        return 1
    print("raven.json matches coverage/map.json")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

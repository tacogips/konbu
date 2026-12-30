#!/usr/bin/env python3
"""Run the full Design 16 evaluation (`mise run eval`) and merge into .raven/eval/report.json.

Runs:
  1. konbu-eval dict    (mozc, names, mixed, short; dictionary baseline + incremental + footprint)
  2. konbu-eval typing  (romaji table, eval/typing.tsv live stability, 100k fuzz)
  3. konbu-eval context (default model genmai-90M: mozc, context, names, mixed, short, live/classic, stability, 120ms spacing)
  4. konbu-eval check   (default model genmai-90M: correct.tsv, planted.tsv, 2000-char doc, scenarios)
  5. konbu-eval context --second-model (genmai-310M: mozc >= 85%, context, names, mixed, short, live/classic, stability, 120ms spacing)
  6. konbu-eval long    (default model genmai-90M: eval/long.tsv chunked & stress cases)
  7. konbu --self-test --bench (controller 300-key blocked-model benchmark + process footprint/RSS)

Merges every sub-report into .raven/eval/report.json, checks every Design 16 gate,
and prints every Design 16 target as met or missed with load average, date,
ri_phys_footprint, and resident size (RSS).
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
from raven_output import output as raven_output
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
DECIMAL_MB = 1_000_000.0


def run_step(label: str, cmd: list[str]) -> None:
    print(f"\n[eval] === {label} ===", flush=True)
    res = subprocess.run(cmd, cwd=str(ROOT))
    if res.returncode != 0:
        raise SystemExit(res.returncode)


def read_json(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def target_status(met: bool) -> str:
    return "met" if met else "missed"


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dict", dest="dict_path", type=Path, default=raven_output(ROOT) / "konbu.dict")
    parser.add_argument("--eval-dir", type=Path, default=ROOT / "eval")
    parser.add_argument("--models-dir", type=Path, default=raven_output(ROOT) / "models")
    parser.add_argument("--eval-bin", type=Path, default=raven_output(ROOT) / "konbu-eval")
    parser.add_argument("--konbu-bin", type=Path, default=ROOT / "bin" / "Konbu.app" / "Contents" / "MacOS" / "konbu")
    parser.add_argument("--out", type=Path, default=raven_output(ROOT) / "eval" / "report.json")
    args = parser.parse_args(argv)

    eval_out = args.out.parent
    eval_out.mkdir(parents=True, exist_ok=True)

    dict_json = eval_out / "dict.json"
    typing_json = eval_out / "typing.json"
    context_json = eval_out / "context.json"
    check_json = eval_out / "check.json"
    second_json = eval_out / "second.json"
    long_json = eval_out / "long.json"
    keys_json = eval_out / "keys.json"
    app_json = eval_out / "app.json"

    default_model_dir = args.models_dir / "genmai-90M"
    second_model_dir = args.models_dir / "genmai-310M"

    # Pre-validate dataset schemas before running evaluation binaries.
    run_step("validate eval/context.tsv", [sys.executable, "-B", "tests/test_eval_context.py"])
    run_step("validate eval/check datasets", [sys.executable, "-B", "tests/test_eval_check.py"])
    run_step("validate eval/long.tsv", [sys.executable, "-B", "tests/test_eval_long.py"])

    # 1. Dictionary evaluation (mozc, names, mixed, short).
    run_step(
        "dictionary (mozc, names, mixed, short)",
        [
            str(args.eval_bin),
            "dict",
            "--dict", str(args.dict_path),
            "--eval-dir", str(args.eval_dir),
            "--out", str(dict_json),
        ],
    )

    # 2. Typing evaluation (romaji table, live stability, 100k fuzz).
    run_step(
        "typing (romaji, live stability, 100k fuzz)",
        [
            str(args.eval_bin),
            "typing",
            "--dict", str(args.dict_path),
            "--eval-dir", str(args.eval_dir),
            "--out", str(typing_json),
        ],
    )

    # 3. Default model (genmai-90M): mozc, context, names, mixed, short, live/classic, stability, 120ms spacing.
    run_step(
        "default model (genmai-90M, all sets + 120ms spacing)",
        [
            str(args.eval_bin),
            "context",
            "--dict", str(args.dict_path),
            "--model-dir", str(default_model_dir),
            "--adapter", "gpt2",
            "--eval-dir", str(args.eval_dir),
            "--include-extra-sets",
            "--measure-120ms",
            "--out", str(context_json),
        ],
    )

    # 4. Range correction evaluation (genmai-90M).
    run_step(
        "range correction check (genmai-90M)",
        [
            str(args.eval_bin),
            "check",
            "--dict", str(args.dict_path),
            "--model-dir", str(default_model_dir),
            "--adapter", "gpt2",
            "--eval-dir", str(args.eval_dir),
            "--out", str(check_json),
        ],
    )

    # 5. Second model (genmai-310M): mozc >= 85%, context, names, mixed, short, live/classic, stability, 120ms spacing.
    run_step(
        "second model (genmai-310M, all sets + 120ms spacing)",
        [
            str(args.eval_bin),
            "context",
            "--dict", str(args.dict_path),
            "--model-dir", str(second_model_dir),
            "--adapter", "gpt2",
            "--eval-dir", str(args.eval_dir),
            "--second-model",
            "--include-extra-sets",
            "--measure-120ms",
            "--out", str(second_json),
        ],
    )

    # 6. Long-reading chunked evaluation (genmai-90M).
    run_step(
        "long readings (genmai-90M, eval/long.tsv)",
        [
            str(args.eval_bin),
            "long",
            "--dict", str(args.dict_path),
            "--model-dir", str(default_model_dir),
            "--adapter", "gpt2",
            "--eval-dir", str(args.eval_dir),
            "--out", str(long_json),
        ],
    )

    # 7. Controller measurements via `konbu --self-test --bench`.
    run_step(
        "controller keys & footprint (konbu --self-test --bench)",
        [
            str(args.konbu_bin),
            "--self-test",
            "--bench",
            "--dict", str(args.dict_path),
            "--typing", str(args.eval_dir / "typing.tsv"),
            "--model-dir", str(default_model_dir),
            "--out", str(keys_json),
        ],
    )

    # 8. App-path row-by-row parity & accuracy check (`konbu --self-test --eval-app`).
    run_step(
        "app-path parity & accuracy (mozc, context, long via controller + worker + genmai-90M)",
        [
            str(args.konbu_bin),
            "--self-test",
            "--eval-app",
            "--dict", str(args.dict_path),
            "--eval-dir", str(args.eval_dir),
            "--model-dir", str(default_model_dir),
            "--out", str(app_json),
        ],
    )

    d_rep = read_json(dict_json)
    t_rep = read_json(typing_json)
    c_rep = read_json(context_json)
    k_rep = read_json(check_json)
    s_rep = read_json(second_json)
    l_rep = read_json(long_json)
    keys_rep = read_json(keys_json)
    app_rep = read_json(app_json)

    dict_size_bytes = args.dict_path.stat().st_size
    dict_size_mb = dict_size_bytes / DECIMAL_MB
    load1, load5, load15 = os.getloadavg()
    now_utc = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    now_local = datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")

    # Aggregate invariant counts across every sub-report.
    dict_sets = d_rep["sets"].values()
    zero_invariants = (
        all(s["reading_mismatches"] == 0 and s["protected_changed"] == 0 and s["path_ok_failures"] == 0 for s in dict_sets)
        and d_rep["gates"]["zero_feasible_failures"]
        and d_rep["gates"]["zero_optimal_cert_failures"]
        and t_rep["gates"]["zero_reading_mismatch"]
        and t_rep["gates"]["zero_protected_changed"]
        and t_rep["gates"]["zero_path_ok_failures"]
        and c_rep["gates"]["zero_reading_mismatch"]
        and c_rep["gates"]["zero_protected_changed"]
        and c_rep["gates"]["zero_path_ok_failures"]
        and c_rep["gates"]["zero_feasible_failures"]
        and c_rep["gates"]["zero_optimal_cert_failures"]
        and s_rep["gates"]["zero_reading_mismatch"]
        and s_rep["gates"]["zero_protected_changed"]
        and s_rep["gates"]["zero_path_ok_failures"]
        and s_rep["gates"]["zero_feasible_failures"]
        and s_rep["gates"]["zero_optimal_cert_failures"]
        and l_rep["gates"]["all_passed"]
        and keys_rep["gates"]["zero_path_ok_failures"]
    )

    dict_open_ms = float(d_rep["dict_open_ms"])
    mozc_dict_pct = float(d_rep["sets"]["mozc"]["top1_pct"])
    mozc_def_pct = float(c_rep["mozc"]["model_top1_pct"])
    mozc_def_broken_pct = float(c_rep["mozc"]["broken_dict_pct"])
    ctx_test_pct = float(c_rep["context"]["test_model_pct"])
    ctx_test_gain = float(c_rep["context"]["test_gain_points"])
    mozc_sec_pct = float(s_rep["mozc"]["model_top1_pct"])
    live_changed_pct = float(t_rep["typing"]["changed_pct"])
    check_fa_test = float(k_rep["correct"]["test_false_alarms_per_1k"])
    check_fa_all = float(k_rep["correct"]["false_alarms_per_1k"])
    check_auto_correct = int(k_rep["correct"]["auto_corrections"])
    planted_test_pct = float(k_rep["planted"]["test_suggested_pct"])
    planted_all_pct = float(k_rep["planted"]["suggested_pct"])
    engine_p50 = float(d_rep["timing"]["p50_ms"])
    engine_p99 = float(d_rep["timing"]["p99_ms"])
    key_no_p99 = float(keys_rep["no_model"]["p99_ms"])
    key_blk_p50 = float(keys_rep["blocked_model"]["p50_ms"])
    key_blk_p50_lim = float(keys_rep["blocked_model"]["p50_limit_ms"])
    key_blk_p99 = float(keys_rep["blocked_model"]["p99_ms"])
    key_blk_finished = int(keys_rep["blocked_model"]["min_keys_finished_while_blocked"])
    def_req_p50 = float(c_rep["timing"]["p50_ms"])
    def_req_p95 = float(c_rep["timing"]["p95_ms"])
    def_op_p50 = float(c_rep["timing"]["ranking_op_p50_ms"])
    def_120ms_pct = float(c_rep.get("spacing_120ms", {}).get("within_deadline_pct", 0.0))
    sec_120ms_pct = float(s_rep.get("spacing_120ms", {}).get("within_deadline_pct", 0.0))
    doc2k_ms = float(k_rep["doc_2000"]["elapsed_ms"])
    fp_no_mb = float(keys_rep["memory_without_model"]["phys_footprint_mb"])
    rss_no_mb = float(keys_rep["memory_without_model"]["rss_mb"])
    fp_with_mb = float(keys_rep["memory_with_model"]["phys_footprint_mb"])
    fp_with_peak_mb = float(keys_rep["memory_with_model"].get("peak_phys_footprint_mb", fp_with_mb))
    rss_with_mb = float(keys_rep["memory_with_model"]["rss_mb"])

    design_16_gates = {
        "zero_reading_protected_path_ok_failures": zero_invariants,
        "mozc_dict_ge_70": bool(d_rep["gates"]["mozc_top1_ge_70"]),
        "mozc_default_model_ge_79": bool(c_rep["gates"]["mozc_model_top1_ge_79"]),
        "context_test_default_ge_60": bool(c_rep["gates"]["context_test_top1_ge_60"]),
        "context_test_default_gain_ge_15": bool(c_rep["gates"]["context_test_gain_ge_15"]),
        "mozc_second_model_ge_85": bool(s_rep["gates"]["mozc_second_top1_ge_85"]),
        "live_changed_le_10pct": bool(t_rep["gates"]["live_changed_le_10pct"]) and bool(c_rep["gates"]["no_model_oscillation"]),
        "check_false_alarms_le_2_per_1k": bool(k_rep["gates"]["false_alarms_test_le_2_per_1k"]) and bool(k_rep["gates"]["false_alarms_all_le_2_per_1k"]),
        "check_auto_corrections_zero": bool(k_rep["gates"]["auto_corrections_correct_zero"]),
        "check_planted_ge_40pct": bool(k_rep["gates"]["planted_test_ge_40"]) and bool(k_rep["gates"]["planted_all_ge_40"]),
        "check_complete_and_scenarios": bool(k_rep["gates"]["completeness_ok"]) and bool(k_rep["gates"]["scenarios_ok"]),
        "engine_per_key_p50_le_0_5ms": bool(d_rep["gates"]["p50_le_0_5ms"]),
        "key_event_fake_client_p99_le_16ms": bool(keys_rep["gates"]["no_model_p99_le_16ms"]),
        "default_model_req_p50_le_20ms": bool(c_rep["gates"]["model_req_p50_le_20ms"]) and bool(c_rep["gates"]["ranking_op_p50_le_20ms"]),
        "blocked_model_p99_le_16ms_and_p50_limit": bool(keys_rep["gates"]["blocked_p99_le_16ms"]) and bool(keys_rep["gates"]["blocked_p50_within_limit"]),
        "blocked_model_all_300_finished": bool(keys_rep["gates"]["all_300_finished_while_blocked"]) and bool(keys_rep["gates"]["final_text_matches_dict"]),
        "live_classic_all_match_default": bool(c_rep["gates"]["live_classic_all_match"]),
        "live_classic_all_match_second": bool(s_rep["gates"]["live_classic_all_match"]),
        "dict_file_le_80mb": dict_size_bytes <= 80_000_000,
        "footprint_without_model_le_60mb": bool(keys_rep["gates"]["footprint_without_model_le_60mb"]) and bool(d_rep["gates"]["footprint_le_60mb"]),
        "footprint_with_default_model_le_160mb": bool(keys_rep["gates"]["footprint_with_model_le_160mb"]) and bool(c_rep["gates"]["footprint_le_160mb"]),
        "sub_reports_all_passed": all(
            bool(r["gates"]["all_passed"])
            for r in (d_rep, t_rep, c_rep, k_rep, s_rep, l_rep, keys_rep, app_rep)
        ),
    }
    all_passed = all(design_16_gates.values())
    design_16_gates["all_passed"] = all_passed

    design_16_targets = {
        "zero_reading_protected_path_ok": {"target": "0", "measured": "0" if zero_invariants else "non-zero", "status": target_status(zero_invariants)},
        "mozc_dict_top1": {"target": ">= 73%", "measured": f"{mozc_dict_pct:.2f}%", "status": target_status(mozc_dict_pct >= 73.0)},
        "mozc_default_model_top1": {"target": ">= 82%", "measured": f"{mozc_def_pct:.2f}%", "status": target_status(mozc_def_pct >= 82.0)},
        "default_model_broken_dict": {"target": "<= 3%", "measured": f"{mozc_def_broken_pct:.2f}%", "status": target_status(mozc_def_broken_pct <= 3.0)},
        "context_test_default_top1": {"target": ">= 70%", "measured": f"{ctx_test_pct:.2f}%", "status": target_status(ctx_test_pct >= 70.0)},
        "context_test_default_gain": {"target": ">= +25 pts", "measured": f"+{ctx_test_gain:.2f} pts", "status": target_status(ctx_test_gain >= 25.0)},
        "mozc_second_model_top1": {"target": ">= 87%", "measured": f"{mozc_sec_pct:.2f}%", "status": target_status(mozc_sec_pct >= 87.0)},
        "live_displayed_chars_changed": {"target": "<= 5%", "measured": f"{live_changed_pct:.2f}%", "status": target_status(live_changed_pct <= 5.0)},
        "check_false_alarms_per_1k": {"target": "<= 1/1k", "measured": f"all={check_fa_all:.3f}/1k test={check_fa_test:.3f}/1k", "status": target_status(check_fa_all <= 1.0 and check_fa_test <= 1.0)},
        "check_auto_corrections_correct": {"target": "0", "measured": str(check_auto_correct), "status": target_status(check_auto_correct == 0)},
        "check_planted_suggested": {"target": ">= 60%", "measured": f"all={planted_all_pct:.2f}% test={planted_test_pct:.2f}%", "status": target_status(planted_all_pct >= 60.0 and planted_test_pct >= 60.0)},
        "engine_per_key_p50": {"target": "<= 0.1 ms", "measured": f"{engine_p50:.4f} ms", "status": target_status(engine_p50 <= 0.1)},
        "engine_per_key_p99": {"target": "<= 1.0 ms", "measured": f"{engine_p99:.4f} ms", "status": target_status(engine_p99 <= 1.0)},
        "key_event_fake_client_p99": {"target": "<= 8 ms", "measured": f"{key_no_p99:.4f} ms", "status": target_status(key_no_p99 <= 8.0)},
        "default_model_req_p50": {"target": "<= 8 ms", "measured": f"{def_req_p50:.3f} ms (op {def_op_p50:.3f} ms)", "status": target_status(def_req_p50 <= 8.0)},
        "default_model_req_p95": {"target": "<= 25 ms", "measured": f"{def_req_p95:.3f} ms", "status": target_status(def_req_p95 <= 25.0)},
        "blocked_model_key_p99": {"target": "<= 8 ms", "measured": f"{key_blk_p99:.4f} ms (p50={key_blk_p50:.4f}<= {key_blk_p50_lim:.4f} ms)", "status": target_status(key_blk_p99 <= 8.0)},
        "blocked_model_keys_finished": {"target": "300/300", "measured": f"{key_blk_finished}/300", "status": target_status(key_blk_finished == 300)},
        "spacing_120ms_default_within_deadline": {"target": ">= 95%", "measured": f"{def_120ms_pct:.2f}%", "status": target_status(def_120ms_pct >= 95.0)},
        "spacing_120ms_second_within_deadline": {"target": ">= 95%", "measured": f"{sec_120ms_pct:.2f}%", "status": target_status(sec_120ms_pct >= 95.0)},
        "live_classic_equivalence": {"target": "all rows", "measured": f"90M={c_rep['live_vs_classic']['matched']}/{c_rep['live_vs_classic']['total']}, 310M={s_rep['live_vs_classic']['matched']}/{s_rep['live_vs_classic']['total']}", "status": target_status(c_rep["gates"]["live_classic_all_match"] and s_rep["gates"]["live_classic_all_match"])},
        "check_2000_chars_default": {"target": "<= 5000 ms", "measured": f"{doc2k_ms:.2f} ms", "status": target_status(doc2k_ms <= 5000.0)},
        "dict_file_size": {"target": "<= 80 MB", "measured": f"{dict_size_mb:.2f} MB ({dict_size_bytes} B)", "status": target_status(dict_size_bytes <= 80_000_000)},
        "dict_open_time": {"target": "<= 5 ms", "measured": f"{dict_open_ms:.3f} ms", "status": target_status(dict_open_ms <= 5.0)},
        "footprint_without_model": {"target": "<= 40 MB", "measured": f"phys_footprint={fp_no_mb:.2f} MB, rss={rss_no_mb:.2f} MB", "status": target_status(fp_no_mb <= 40.0)},
        "footprint_with_default_model": {"target": "<= 110 MB", "measured": f"phys_footprint={fp_with_mb:.2f} MB (peak={fp_with_peak_mb:.2f} MB), rss={rss_with_mb:.2f} MB", "status": target_status(fp_with_mb <= 110.0)},
    }

    merged = {
        "date_utc": now_utc,
        "date_local": now_local,
        "load": {
            "load_avg_1m": round(load1, 2),
            "load_avg_5m": round(load5, 2),
            "load_avg_15m": round(load15, 2),
        },
        "dict_file": {
            "path": str(args.dict_path),
            "size_bytes": dict_size_bytes,
            "size_mb": round(dict_size_mb, 2),
            "open_ms": round(dict_open_ms, 4),
        },
        "memory_summary": {
            "without_model": {
                "phys_footprint_mb": fp_no_mb,
                "rss_mb": rss_no_mb,
                "phys_footprint_bytes": keys_rep["memory_without_model"]["phys_footprint_bytes"],
                "rss_bytes": keys_rep["memory_without_model"]["rss_bytes"],
            },
            "with_default_model": {
                "phys_footprint_mb": fp_with_mb,
                "peak_phys_footprint_mb": fp_with_peak_mb,
                "rss_mb": rss_with_mb,
                "phys_footprint_bytes": keys_rep["memory_with_model"]["phys_footprint_bytes"],
                "rss_bytes": keys_rep["memory_with_model"]["rss_bytes"],
            },
        },
        "gates": design_16_gates,
        "targets": design_16_targets,
        "dict": d_rep,
        "typing": t_rep,
        "default_model": c_rep,
        "check": k_rep,
        "second_model": s_rep,
        "long": l_rep,
        "keys": keys_rep,
        "app_path": app_rep,
    }

    tmp = args.out.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(merged, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    tmp.replace(args.out)

    print("\n================ Design 16 Full Evaluation Summary ================")
    print(f"Date: {now_local} ({now_utc})")
    print(f"Load average: {load1:.2f} / {load5:.2f} / {load15:.2f}")
    print(f"Memory (without model):      ri_phys_footprint={fp_no_mb:.2f} MB | RSS={rss_no_mb:.2f} MB")
    print(f"Memory (with genmai-90M):    ri_phys_footprint={fp_with_mb:.2f} MB (peak {fp_with_peak_mb:.2f} MB) | RSS={rss_with_mb:.2f} MB")
    print("\nGates:")
    for k, v in design_16_gates.items():
        if k == "all_passed":
            continue
        print(f"  [{'PASS' if v else 'FAIL'}] {k}")
    print("\nTargets:")
    for k, info in design_16_targets.items():
        print(f"  [{info['status'].upper():6s}] {k:<40} measured={info['measured']}  (target {info['target']})")
    print(f"\nOverall gates: {'PASS' if all_passed else 'FAIL'}")
    print(f"Merged report: {args.out}")
    return 0 if all_passed else 1


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

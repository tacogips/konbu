#!/usr/bin/env python3
"""Fetch and report AJIMEE-Bench (200 rows) and KanaKanji-HardBench AFH-400 v3.3 (400 rows).

Reporting only: no constant or threshold in konbu is chosen from these benchmarks.
Downloads go under .raven/downloads/external/ with URL, revision, size, SHA-256 and licence checked.
"""
from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
from raven_output import output as raven_output
import subprocess
import sys
import unicodedata

ROOT = Path(__file__).resolve().parents[1]
MANIFEST_DEFAULT = ROOT / "data" / "external_benchmarks.json"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def download_file(url: str, dest: Path) -> None:
    dest.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest.with_suffix(dest.suffix + ".tmp")
    if tmp.exists():
        tmp.unlink()
    cmd = [
        "/usr/bin/curl",
        "--proto", "=https",
        "--fail",
        "--silent",
        "--show-error",
        "--location",
        "--retry", "2",
        "--connect-timeout", "20",
        "--max-time", "120",
        "-A", "curl/8",
        "-o", str(tmp),
        url,
    ]
    res = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True)
    if res.returncode != 0:
        if tmp.exists():
            tmp.unlink()
        raise RuntimeError(f"curl failed for {url} (rc={res.returncode}): {res.stderr.strip()}")
    tmp.replace(dest)


def fetch_and_verify(manifest: dict, dest_root: Path) -> list[dict]:
    provenance: list[dict] = []
    for bm in manifest["benchmarks"]:
        bm_files: list[dict] = []
        for entry in bm["files"]:
            target = dest_root / entry["path"]
            if not target.is_file():
                print(f"[external] fetching {entry['path']} from {entry['url']}", flush=True)
                download_file(entry["url"], target)
            actual_size = target.stat().st_size
            actual_sha = sha256_file(target)
            if actual_size != int(entry["size"]):
                raise RuntimeError(
                    f"size mismatch for {entry['path']}: got {actual_size}, expected {entry['size']}"
                )
            if actual_sha != entry["sha256"]:
                raise RuntimeError(
                    f"SHA-256 mismatch for {entry['path']}: got {actual_sha}, expected {entry['sha256']}"
                )
            bm_files.append({
                "path": str(target.relative_to(ROOT)) if target.is_relative_to(ROOT) else str(target),
                "url": entry["url"],
                "revision": entry["revision"],
                "size": actual_size,
                "sha256": actual_sha,
                "licence": entry["licence"],
            })
        provenance.append({
            "id": bm["id"],
            "name": bm["name"],
            "repository": bm["repository"],
            "revision": bm["revision"],
            "expected_rows": bm["expected_rows"],
            "licence": bm["licence"],
            "files": bm_files,
        })
    return provenance


def katakana_to_hiragana(text: str) -> str:
    out: list[str] = []
    for ch in text:
        code = ord(ch)
        if 0x30A1 <= code <= 0x30F6:
            out.append(chr(code - 0x60))
        else:
            out.append(ch)
    return "".join(out)


def escape_tsv(s: str) -> str:
    return (
        s.replace("\\", "\\\\")
        .replace("\t", "\\t")
        .replace("\n", "\\n")
        .replace("\r", "\\r")
    )


def nfc(s: str) -> str:
    return unicodedata.normalize("NFC", s)


def load_ajimee(dest_root: Path) -> list[dict]:
    items_path = dest_root / "ajimee" / "evaluation_items.json"
    items = json.loads(items_path.read_text(encoding="utf-8"))
    if not isinstance(items, list) or len(items) != 200:
        raise RuntimeError(f"expected 200 AJIMEE items, got {len(items) if isinstance(items, list) else type(items)}")
    rows: list[dict] = []
    for idx, item in enumerate(items):
        row_id = str(item.get("index", idx))
        left = str(item.get("context_text", "") or "")
        reading = katakana_to_hiragana(str(item.get("input", "")))
        expected = [str(x) for x in item.get("expected_output", [])]
        rows.append({
            "id": f"ajimee-{idx:03d}-{row_id}",
            "left": left,
            "reading": reading,
            "right": "",
            "expected": expected,
        })
    return rows


def load_afh400(dest_root: Path) -> list[dict]:
    q_path = dest_root / "afh400" / "questions.jsonl"
    a_path = dest_root / "afh400" / "answer_key.jsonl"
    questions = [json.loads(ln) for ln in q_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
    answers = [json.loads(ln) for ln in a_path.read_text(encoding="utf-8").splitlines() if ln.strip()]
    if len(questions) != 400 or len(answers) != 400:
        raise RuntimeError(f"expected 400 AFH-400 rows, got q={len(questions)} a={len(answers)}")
    rows: list[dict] = []
    for q, a in zip(questions, answers, strict=True):
        if q["id"] != a["id"]:
            raise RuntimeError(f"AFH-400 id mismatch: {q['id']} vs {a['id']}")
        rows.append({
            "id": str(q["id"]),
            "left": str(q.get("context_text", "") or ""),
            "reading": katakana_to_hiragana(str(q.get("input", ""))),
            "right": str(q.get("suffix_text", "") or ""),
            "expected": [str(x) for x in a.get("accepted_outputs", [])],
        })
    return rows


def write_tsv(rows: list[dict], path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    lines = [
        "\t".join((
            escape_tsv(r["id"]),
            escape_tsv(r["left"]),
            escape_tsv(r["reading"]),
            escape_tsv(r["right"]),
        ))
        for r in rows
    ]
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def score_run(rows: list[dict], raw_out: dict) -> dict:
    out_rows = raw_out["rows"]
    if len(out_rows) != len(rows):
        raise RuntimeError(f"row count mismatch: expected {len(rows)}, got {len(out_rows)}")
    top1_hits = 0
    top16_hits = 0
    refused = 0
    refusal_errors: dict[str, int] = {}

    for src, res in zip(rows, out_rows, strict=True):
        if src["id"] != res["id"]:
            raise RuntimeError(f"row id mismatch: {src['id']} vs {res['id']}")
        if res.get("refused"):
            refused += 1
            err_k = str(res.get("error") or "Unknown")
            refusal_errors[err_k] = refusal_errors.get(err_k, 0) + 1
            continue
        cands = [nfc(c) for c in res.get("candidates", [])]
        accepted = {nfc(e) for e in src["expected"]}
        if cands and cands[0] in accepted:
            top1_hits += 1
        if any(c in accepted for c in cands[:16]):
            top16_hits += 1

    total = len(rows)
    return {
        "model": raw_out["model"],
        "backend": raw_out["backend"],
        "total": total,
        "top1_hits": top1_hits,
        "top1_pct": round((top1_hits * 100.0) / total, 2) if total else 0.0,
        "top16_hits": top16_hits,
        "top16_pct": round((top16_hits * 100.0) / total, 2) if total else 0.0,
        "refused": refused,
        "refusal_errors": refusal_errors,
        "timing": raw_out["timing"],
        "memory": raw_out["memory"],
        "load": raw_out["load"],
    }


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=MANIFEST_DEFAULT)
    parser.add_argument("--dict", dest="dict_path", type=Path, default=raven_output(ROOT) / "konbu.dict")
    parser.add_argument("--eval-bin", type=Path, default=raven_output(ROOT) / "konbu-eval")
    parser.add_argument("--models-dir", type=Path, default=raven_output(ROOT) / "models")
    parser.add_argument("--out", type=Path, default=raven_output(ROOT) / "eval" / "external" / "report.json")
    parser.add_argument("--fetch-only", action="store_true")
    args = parser.parse_args(argv)

    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    dest_root = ROOT / manifest["destination"]
    provenance = fetch_and_verify(manifest, dest_root)
    if args.fetch_only:
        print("[external] fetch and SHA-256 verification complete")
        return 0

    if not args.eval_bin.is_file():
        print(f"error: {args.eval_bin} not found; run `mise run build:eval` first", file=sys.stderr)
        return 1
    if not args.dict_path.is_file():
        print(f"error: {args.dict_path} not found; run `mise run dict:build` first", file=sys.stderr)
        return 1

    work_dir = args.out.parent
    work_dir.mkdir(parents=True, exist_ok=True)

    datasets = {
        "ajimee": load_ajimee(dest_root),
        "afh400": load_afh400(dest_root),
    }

    engines: list[tuple[str, list[str]]] = [
        ("dictionary", []),
        ("genmai-90M", ["--model-dir", str(args.models_dir / "genmai-90M"), "--adapter", "gpt2"]),
        ("genmai-310M", ["--model-dir", str(args.models_dir / "genmai-310M"), "--adapter", "gpt2"]),
    ]

    results: dict[str, dict[str, dict]] = {}
    for bm_id, rows in datasets.items():
        tsv_path = work_dir / f"{bm_id}.tsv"
        write_tsv(rows, tsv_path)
        results[bm_id] = {}
        for eng_label, extra_args in engines:
            raw_json_path = work_dir / f"{bm_id}_{eng_label}.raw.json"
            cmd = [
                str(args.eval_bin),
                "external",
                "--dict", str(args.dict_path),
                "--tsv", str(tsv_path),
                "--name", bm_id,
                "--out", str(raw_json_path),
                *extra_args,
            ]
            print(f"[external] running {bm_id} ({len(rows)} rows) with {eng_label}", flush=True)
            proc = subprocess.run(cmd, cwd=str(ROOT))
            if proc.returncode != 0:
                return proc.returncode
            raw_out = json.loads(raw_json_path.read_text(encoding="utf-8"))
            results[bm_id][eng_label] = score_run(rows, raw_out)

    load1, load5, load15 = os.getloadavg()
    report = {
        "date_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "note": "Reported only; no constant or threshold in konbu is chosen from these external benchmarks. Refused rows count as wrong.",
        "load": {
            "load_avg_1m": round(load1, 2),
            "load_avg_5m": round(load5, 2),
            "load_avg_15m": round(load15, 2),
        },
        "provenance": provenance,
        "results": results,
    }
    tmp = args.out.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    tmp.replace(args.out)

    print("\n=== External Benchmarks Summary (reported only; refused rows count as wrong) ===")
    print(f"Date (UTC): {report['date_utc']}  Load: {load1:.2f} / {load5:.2f} / {load15:.2f}")
    for bm_id, label in (("ajimee", "AJIMEE-Bench (200)"), ("afh400", "AFH-400 v3.3 (400)")):
        print(f"\n{label}:")
        print("  Engine        Top-1              Top-16             Refused   p50 ms   p95 ms   mean ms")
        for eng_label, _ in engines:
            s = results[bm_id][eng_label]
            t = s["timing"]
            print(
                f"  {eng_label:<12}  {s['top1_hits']:3d}/{s['total']:<3d} ({s['top1_pct']:6.2f}%)  "
                f"{s['top16_hits']:3d}/{s['total']:<3d} ({s['top16_pct']:6.2f}%)  "
                f"{s['refused']:7d}  {t['p50_ms']:7.2f}  {t['p95_ms']:7.2f}  {t['mean_ms']:7.2f}"
            )
    print(f"\nReport written: {args.out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))

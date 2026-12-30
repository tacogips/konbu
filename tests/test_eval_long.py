#!/usr/bin/env python3
"""Validate eval/long.tsv row count, length (> 64 chars), punctuation mix, and balanced tune/test split."""

from __future__ import annotations

import pathlib
import sys


def fnv1a_32(data: bytes) -> int:
    """Matches core/dict.key_hash (32-bit FNV-1a)."""
    h = 2166136261
    for b in data:
        h ^= b
        h = (h * 16777619) & 0xFFFFFFFF
    return h


def validate_long_tsv(path: pathlib.Path) -> dict[str, int]:
    rows: list[tuple[int, str, str, str]] = []
    seen_ids: set[str] = set()
    seen_readings: set[str] = set()
    with path.open("r", encoding="utf-8") as f:
        for lineno, raw in enumerate(f, start=1):
            line = raw.rstrip("\r\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            parts = line.split("\t")
            assert len(parts) == 3, f"{path}:{lineno}: expected 3 tab-separated columns, got {len(parts)}"
            row_id, reading, expected = parts
            assert row_id, f"{path}:{lineno}: empty id"
            assert row_id not in seen_ids, f"{path}:{lineno}: duplicate id {row_id!r}"
            seen_ids.add(row_id)
            assert len(reading) > 64, f"{path}:{lineno} ({row_id}): reading must exceed 64 runes, got {len(reading)}"
            assert expected, f"{path}:{lineno} ({row_id}): empty expected"
            assert reading not in seen_readings, f"{path}:{lineno} ({row_id}): duplicate reading"
            seen_readings.add(reading)
            rows.append((lineno, row_id, reading, expected))

    assert len(rows) >= 40, f"expected at least 40 long rows, got {len(rows)}"

    tune_count = 0
    test_count = 0
    punct_count = 0
    unpunct_count = 0
    for _, row_id, reading, _ in rows:
        is_test = (fnv1a_32(row_id.encode("utf-8")) & 1) != 0
        if is_test:
            test_count += 1
        else:
            tune_count += 1
        if "。" in reading or "、" in reading:
            punct_count += 1
        else:
            unpunct_count += 1

    assert tune_count == test_count, f"expected exact 50/50 split: tune={tune_count}, test={test_count}"
    assert tune_count >= 20 and test_count >= 20, f"expected >=20 per split: tune={tune_count}, test={test_count}"
    assert punct_count >= 10 and unpunct_count >= 10, (
        f"expected both punctuated and unpunctuated long rows: punct={punct_count}, unpunct={unpunct_count}"
    )

    return {
        "total": len(rows),
        "tune": tune_count,
        "test": test_count,
        "punctuated": punct_count,
        "unpunctuated": unpunct_count,
    }


def main() -> int:
    repo_root = pathlib.Path(__file__).resolve().parent.parent
    long_path = repo_root / "eval" / "long.tsv"
    stats = validate_long_tsv(long_path)
    print(
        f"eval/long.tsv ok: total={stats['total']} tune={stats['tune']} test={stats['test']} "
        f"punctuated={stats['punctuated']} unpunctuated={stats['unpunctuated']}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())

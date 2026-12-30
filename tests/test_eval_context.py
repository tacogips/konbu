#!/usr/bin/env python3
"""Validate eval/context.tsv pairing, right-context count, and tune/test split."""

from __future__ import annotations

import pathlib
import sys
from collections import defaultdict


def fnv1a_32(data: bytes) -> int:
    """Matches core/dict.key_hash (32-bit FNV-1a)."""
    h = 2166136261
    for b in data:
        h ^= b
        h = (h * 16777619) & 0xFFFFFFFF
    return h


def validate_context_tsv(path: pathlib.Path) -> dict[str, int]:
    rows: list[tuple[int, str, str, str, str, str, str]] = []
    with path.open("r", encoding="utf-8") as f:
        for lineno, raw in enumerate(f, start=1):
            line = raw.rstrip("\r\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            parts = line.split("\t")
            assert len(parts) == 6, f"{path}:{lineno}: expected 6 tab-separated columns, got {len(parts)}"
            pair_id, side, left, reading, right, expected = parts
            assert pair_id, f"{path}:{lineno}: empty pair_id"
            assert side in ("left", "right"), f"{path}:{lineno}: invalid context_side {side!r}"
            assert len(reading) >= 2, f"{path}:{lineno}: reading too short: {reading!r}"
            assert expected, f"{path}:{lineno}: empty expected"
            rows.append((lineno, pair_id, side, left, reading, right, expected))

    assert len(rows) >= 200, f"expected at least 200 cases, got {len(rows)}"

    by_pair: dict[str, list[tuple[int, str, str, str, str, str, str]]] = defaultdict(list)
    seen_triples: set[tuple[str, str, str]] = set()
    for row in rows:
        lineno, pair_id, side, left, reading, right, expected = row
        by_pair[pair_id].append(row)
        triple = (left, reading, right)
        assert triple not in seen_triples, f"{path}:{lineno}: duplicate (left, reading, right)={triple!r}"
        seen_triples.add(triple)

    left_cases = 0
    right_cases = 0
    tune_pairs = 0
    test_pairs = 0
    tune_right_cases = 0
    test_right_cases = 0

    for pair_id, pair_rows in sorted(by_pair.items()):
        assert len(pair_rows) == 2, f"pair {pair_id} has {len(pair_rows)} rows (must be exactly 2)"
        r1, r2 = pair_rows
        assert r1[2] == r2[2], f"pair {pair_id} mixes context_side {r1[2]!r} and {r2[2]!r}"
        assert r1[4] == r2[4], f"pair {pair_id} has mismatched readings {r1[4]!r} vs {r2[4]!r}"
        assert r1[6] != r2[6], f"pair {pair_id} has identical expected answers {r1[6]!r}"

        side = r1[2]
        if side == "right":
            assert r1[3] == r2[3], f"right-context pair {pair_id} must have identical left context"
            assert r1[5] != r2[5], f"right-context pair {pair_id} must have different right context"
            assert r1[5] and r2[5], f"right-context pair {pair_id} must have non-empty right context"
            right_cases += 2
        else:
            assert r1[5] == r2[5], f"left-context pair {pair_id} must have identical right context"
            assert r1[3] != r2[3], f"left-context pair {pair_id} must have different left context"
            assert r1[3] and r2[3], f"left-context pair {pair_id} must have non-empty left context"
            left_cases += 2

        is_test = (fnv1a_32(pair_id.encode("utf-8")) & 1) != 0
        if is_test:
            test_pairs += 1
            if side == "right":
                test_right_cases += 2
        else:
            tune_pairs += 1
            if side == "right":
                tune_right_cases += 2

    assert right_cases >= 40, f"expected at least 40 right-context cases, got {right_cases}"
    total_pairs = len(by_pair)
    assert tune_pairs > 0 and test_pairs > 0, "both tune and test splits must be non-empty"
    assert abs(tune_pairs - test_pairs) <= max(10, total_pairs // 4), (
        f"unbalanced tune/test split: tune_pairs={tune_pairs}, test_pairs={test_pairs}"
    )
    assert tune_right_cases >= 10 and test_right_cases >= 10, (
        f"right-context cases not balanced across splits: tune={tune_right_cases}, test={test_right_cases}"
    )

    return {
        "total_cases": len(rows),
        "total_pairs": total_pairs,
        "left_cases": left_cases,
        "right_cases": right_cases,
        "tune_pairs": tune_pairs,
        "test_pairs": test_pairs,
        "tune_right_cases": tune_right_cases,
        "test_right_cases": test_right_cases,
    }


def main() -> int:
    root = pathlib.Path(__file__).resolve().parent.parent
    ctx_path = root / "eval" / "context.tsv"
    stats = validate_context_tsv(ctx_path)
    print(
        f"eval/context.tsv ok: {stats['total_cases']} cases ({stats['total_pairs']} pairs; "
        f"left={stats['left_cases']}, right={stats['right_cases']}; "
        f"tune={stats['tune_pairs']} pairs [{stats['tune_right_cases']} right], "
        f"test={stats['test_pairs']} pairs [{stats['test_right_cases']} right])"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())

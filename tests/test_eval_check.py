#!/usr/bin/env python3
"""Validate eval/correct.tsv and eval/planted.tsv format, offsets, and tune/test splits."""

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


def validate_correct_tsv(path: pathlib.Path) -> dict[str, int]:
    seen_ids: set[str] = set()
    seen_texts: set[str] = set()
    tune_rows = 0
    test_rows = 0
    tune_chars = 0
    test_chars = 0

    with path.open("r", encoding="utf-8") as f:
        for lineno, raw in enumerate(f, start=1):
            line = raw.rstrip("\r\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            parts = line.split("\t")
            assert len(parts) == 2, f"{path}:{lineno}: expected 2 tab-separated columns, got {len(parts)}"
            row_id, text = parts
            assert row_id, f"{path}:{lineno}: empty id"
            assert row_id not in seen_ids, f"{path}:{lineno}: duplicate id {row_id!r}"
            assert text, f"{path}:{lineno}: empty text"
            assert text not in seen_texts, f"{path}:{lineno}: duplicate text"
            seen_ids.add(row_id)
            seen_texts.add(text)
            is_test = (fnv1a_32(row_id.encode("utf-8")) & 1) != 0
            if is_test:
                test_rows += 1
                test_chars += len(text)
            else:
                tune_rows += 1
                tune_chars += len(text)

    total_rows = tune_rows + test_rows
    total_chars = tune_chars + test_chars
    assert total_rows >= 80, f"expected at least 80 correct rows, got {total_rows}"
    assert total_chars >= 2000, f"expected at least 2000 correct chars, got {total_chars}"
    assert tune_rows > 0 and test_rows > 0, "both tune and test splits must be non-empty"
    assert tune_chars >= 1000 and test_chars >= 1000, (
        f"both splits should have >= 1000 chars: tune={tune_chars}, test={test_chars}"
    )

    return {
        "rows": total_rows,
        "chars": total_chars,
        "tune_rows": tune_rows,
        "test_rows": test_rows,
        "tune_chars": tune_chars,
        "test_chars": test_chars,
    }


def validate_planted_tsv(path: pathlib.Path) -> dict[str, int]:
    seen_ids: set[str] = set()
    tune_rows = 0
    test_rows = 0
    tune_errors = 0
    test_errors = 0
    multi_error_rows = 0

    with path.open("r", encoding="utf-8") as f:
        for lineno, raw in enumerate(f, start=1):
            line = raw.rstrip("\r\n")
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            parts = line.split("\t")
            assert len(parts) == 3, f"{path}:{lineno}: expected 3 tab-separated columns, got {len(parts)}"
            row_id, text, errors_str = parts
            assert row_id, f"{path}:{lineno}: empty id"
            assert row_id not in seen_ids, f"{path}:{lineno}: duplicate id {row_id!r}"
            assert text, f"{path}:{lineno}: empty text"
            assert errors_str, f"{path}:{lineno}: empty errors"
            seen_ids.add(row_id)

            err_items = errors_str.split(";")
            prev_end = 0
            for item in err_items:
                assert ":" in item and "->" in item, f"{path}:{lineno}: malformed error spec {item!r}"
                pos_str, rest = item.split(":", 1)
                orig, exp = rest.split("->", 1)
                start = int(pos_str)
                assert orig and exp, f"{path}:{lineno}: empty orig/expected in {item!r}"
                assert orig != exp, f"{path}:{lineno}: orig equals expected in {item!r}"
                end = start + len(orig)
                assert start >= prev_end, (
                    f"{path}:{lineno}: overlapping or unsorted error span {start} < {prev_end}"
                )
                assert end <= len(text), f"{path}:{lineno}: span [{start},{end}) out of range {len(text)}"
                actual = text[start:end]
                assert actual == orig, (
                    f"{path}:{lineno}: at rune {start} expected {orig!r}, found {actual!r} in {text!r}"
                )
                prev_end = end

            if len(err_items) >= 2:
                multi_error_rows += 1
            is_test = (fnv1a_32(row_id.encode("utf-8")) & 1) != 0
            if is_test:
                test_rows += 1
                test_errors += len(err_items)
            else:
                tune_rows += 1
                tune_errors += len(err_items)

    total_rows = tune_rows + test_rows
    total_errors = tune_errors + test_errors
    assert total_rows >= 50, f"expected at least 50 planted rows, got {total_rows}"
    assert total_errors >= 60, f"expected at least 60 planted errors, got {total_errors}"
    assert multi_error_rows >= 10, f"expected at least 10 multi-error rows, got {multi_error_rows}"
    assert tune_errors >= 25 and test_errors >= 25, (
        f"both splits should have >= 25 errors: tune={tune_errors}, test={test_errors}"
    )

    return {
        "rows": total_rows,
        "errors": total_errors,
        "multi_error_rows": multi_error_rows,
        "tune_rows": tune_rows,
        "test_rows": test_rows,
        "tune_errors": tune_errors,
        "test_errors": test_errors,
    }


def main() -> int:
    root = pathlib.Path(__file__).resolve().parent.parent
    c_stats = validate_correct_tsv(root / "eval" / "correct.tsv")
    p_stats = validate_planted_tsv(root / "eval" / "planted.tsv")
    print(
        f"eval/correct.tsv ok: {c_stats['rows']} rows, {c_stats['chars']} chars "
        f"(tune={c_stats['tune_rows']} rows / {c_stats['tune_chars']} chars, "
        f"test={c_stats['test_rows']} rows / {c_stats['test_chars']} chars)"
    )
    print(
        f"eval/planted.tsv ok: {p_stats['rows']} rows, {p_stats['errors']} errors "
        f"({p_stats['multi_error_rows']} multi-error rows; "
        f"tune={p_stats['tune_rows']} rows / {p_stats['tune_errors']} errors, "
        f"test={p_stats['test_rows']} rows / {p_stats['test_errors']} errors)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())

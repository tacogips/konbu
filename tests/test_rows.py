#!/usr/bin/env python3
"""Type about 2,000 rows through the real key path and compare every one with the recorded result.

The evaluations check totals: one row may become wrong while another becomes right. This test shows
each row whose display after any key, whose candidate list, or whose committed text differs from tests/rows/expected.tsv.gz.
It runs without the language model, so that the result does not depend on time or on the GPU.

    python3 -B tests/test_rows.py            compare
    python3 -B tests/test_rows.py --update   record the present result after every difference was read
"""
from __future__ import annotations

import argparse
import gzip
import os
from pathlib import Path
import random
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "scripts"))
import raven_output  # noqa: E402

EXPECTED = ROOT / "tests" / "rows" / "expected.tsv.gz"
SEP = "\u241f"
SCRIPTS = 500
BRACKETS = [f"{before}{o}{inner}{c}{after}" for o, c in ("()", "[]", "{}", "<>", '""', "''", "``")
            for before, inner, after in (("f", "x", ""), ("", "sakura", "desu"), ("namae", "PII", ""), ("", "download", "suru"),
                                         ("kyou", "ame", ""), ("main", "", ""))]
# Kana input: Japanese and letters typed with Shift, without a bracket, in one and behind one.
KANA_MIXED = [a + w + b for w in ("NHK", "API", "CSV", "PDF", "AI", "OAuth", "Zoom", "Excel") for a, b in
              (("きょうの", ""), ("がいぶの", ""), ("けっかを", "で"), ("わたしが", "で"), ("しゅうしょくと", ""), ("ぎじゅつ", ""),
               ("(", ")"), ("(", ""), ("(", "をつかう)"), ("(", "から"), ("(", "がある"), ("(", "のまま"), ("[", "をみる]"),
               ("「", "」のがめん"), ("(", ")はべんり"), ("(", ")と(かいぎ)"), ("(かいぎ)と(", ")"))]
KANA_MIXED += ["(" + w + e for w in ("のりこ", "つくば", "らいしゅう", "きっぷ", "にほんし", "とくにはございません", "42", "2028", "linux",
                                        "commit", "window") for e in ("", ")")]


def table(name: str) -> list[list[str]]:
    lines = (ROOT / "eval" / name).read_text(encoding="utf-8").splitlines()
    return [l.split("\t") for l in lines if l.strip() and not l.startswith("#")]


def typeable(text: str) -> bool:
    return bool(text) and all("ぁ" <= c <= "ゖ" or c in "ー、。「」" or "!" <= c <= "~" for c in text)


def input_rows() -> list[str]:
    rows: list[str] = []
    for name in ("mixed_typing.tsv", "mixed_long.tsv"):
        for r in table(name):
            if len(r) > 2 and typeable(r[2]):
                rows += [f"{r[0]}\t{mode}\t{r[2]}" for mode in ("romaji", "kana")]
    for name in ("mozc.tsv", "names.tsv", "short.tsv"):
        for n, r in enumerate(table(name), 1):
            if typeable(r[0]):
                rows += [f"{name[:-4]}{n:03}\t{mode}\t{r[0]}" for mode in ("romaji", "kana")]
    keys = [r[0] for r in table("typing.tsv") if all("!" <= c <= "~" for c in r[0])]
    rows += [f"typing{n:03}\tkeys\t{k}" for n, k in enumerate(keys, 1)]
    for n, r in enumerate(table("kana_symbols.tsv"), 1):
        if len(r) > 5 and r[5] and all("!" <= c <= "~" for c in r[5]):
            rows.append(f"symbols{n:03}\tkeys\t{r[5]}")
    for n, r in enumerate(table("english_split.tsv"), 1):
        if all("!" <= c <= "~" for c in r[1]):
            rows += [f"split{n:03}\tkeys\t{r[1]}{end}" for end in ("", "␣")]
    for n, text in enumerate(BRACKETS, 1):
        rows.append(f"bracket{n:03}\tkeys\t{text}")
    rows += [f"kanamix{n:03}\tkana\t{text}" for n, text in enumerate(KANA_MIXED, 1)]
    # Random editing: words, conversion, candidates, moving, deleting, in an order nobody would write down.
    rng = random.Random(20270101)
    words = keys + ["kyou", "toukyou", "download", "github", "(", ")", "[", "1", "2027", ",", ".", "?", "nn", "Apple"]
    for n in range(1, SCRIPTS + 1):
        parts = []
        for _ in range(rng.randint(3, 12)):
            if rng.random() < 0.5:
                w = rng.choice(words)
                parts.append(w[: rng.randint(1, len(w))])
            else:
                parts.append(rng.choice("␣␣␣⏎⌫⌫⌫⎋←→⇤⇥↑↓") * rng.randint(1, 3))
        rows.append(f"script{n:03}\tkeys\t{''.join(parts)}")
    return rows


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--update", action="store_true")
    ap.add_argument("--app", type=Path, default=ROOT / "bin" / "Konbu.app" / "Contents" / "MacOS" / "konbu")
    ap.add_argument("--dict", dest="dict_path", type=Path)
    args = ap.parse_args()
    dict_path = args.dict_path or raven_output.output(ROOT) / "konbu.dict"
    with tempfile.TemporaryDirectory() as tmp:
        src, out = Path(tmp) / "in.tsv", Path(tmp) / "out.tsv"
        src.write_text("\n".join(input_rows()) + "\n", encoding="utf-8")
        cmd = [str(args.app), "--self-test", "--eval-rows", str(src), "--dict", str(dict_path), "--out", str(out)]
        run = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, timeout=280)
        if run.returncode != 0:
            print(run.stdout[-2000:], run.stderr[-2000:], sep="\n", file=sys.stderr)
            return 1
        got = out.read_text(encoding="utf-8")
    if args.update:
        EXPECTED.parent.mkdir(exist_ok=True)
        EXPECTED.write_bytes(gzip.compress(got.encode(), 9, mtime=0))
        print(f"recorded {len(got.splitlines())} rows")
        return 0
    want = {tuple(l.split("\t")[:3]): l.split("\t") for l in gzip.decompress(EXPECTED.read_bytes()).decode().splitlines()}
    have = {tuple(l.split("\t")[:3]): l.split("\t") for l in got.splitlines()}
    bad = 0
    for key in sorted(want.keys() | have.keys()):
        w, h = want.get(key), have.get(key)
        if w == h:
            continue
        bad += 1
        if bad > 40:
            continue
        print("\t".join(key))
        if w is None or h is None:
            print("   only in the", "present rows" if w is None else "recorded rows")
            continue
        for n, (a, b) in enumerate(zip(w[3].split(SEP), h[3].split(SEP)), 1):
            if a != b:
                print(f"   after key {n}: {a!r} -> {b!r}")
                break
        if w[5] != h[5]:
            print(f"   committed: {w[5]!r} -> {h[5]!r}")
        if w[6] != h[6]:
            print(f"   candidates: {w[6]} -> {h[6]}")
    print(f"rows: {len(have)}, different: {bad}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())

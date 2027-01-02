#!/usr/bin/env python3
"""Record and compare exact client traces for bracket conversion and its controls.

Use the same row runner and input file for HEAD and the worktree. Timing is
recorded separately from the equality check.
"""
from __future__ import annotations

import argparse
from collections import Counter
import hashlib
from itertools import product
import json
from pathlib import Path
import random
import re
from statistics import median
import unicodedata

ROOT = Path(__file__).resolve().parents[1]
MODES = [f"{layout}-{mode}-{pace}" for layout in ("us", "jis")
         for mode in ("live", "classic") for pace in ("fast", "pause", "late")]
WANTED = {
    "(linux)": "(linux)", "[42]": "[42]", "(PII)": "(PII)",
    "(APIをつかう)": "(APIを使う)", "「Dell」のがめん": "「Dell」の画面",
    "(かいぎ)と(API)": "(会議)と(API)", "(さくら)です": "(桜)です", "(のりこ)": "(のりこ)",
}
CONTROLS = (
    "「NHK」のきょうのばんぐみをみる", "「AI」でとうきょうのてんきをしらべる",
    "「API」のじょうほうをあつめる", "「AI」のしゅっちょう", "「AI」でしゅうしょくする",
    "きょうは、JRの", "「さくら」、GPSは", "「っていうか」", "「ぃやっほー」",
    "(JRのきっぷ)はたかい", "「CPUのせいのう」をはかる",
)
CONTINUATIONS = (
    "し␣⏎ゅふを", "りょこうち␣␣ゅうはSNSをみない", "でんし⏎ゅくが",
)
QUOTED_EDITS = (
    "「かみ」をみる⌫⌫", "「きかい」をみる⌫⌫", "「かんじ」をみる⌫",
    "「とうき」をみる⌫", "「きょうだい」をみる⌫",
    "「かみ」をみる←⌫→", "「きかい」をみる←←→⌫", "「かんじ」をみる⇤→⌫",
)
DIGIT_KEY_JAPANESE = (
    ("(ふゆ)をみる", "(冬)を見る"), ("(おゆ)です", "(お湯)です"),
    ("(やおや)をみる", "(八百屋)を見る"), ("[おおや]をみる", "[大家]を見る"),
    ("[おう]です", "[王]です"), ("(ふえ)です", "(増え)です"),
    ("「ふえ」をみる⌫⌫⌫", "「笛」"),
    ("[あおうよ]です", "[会おうよ]です"), ("(あうよ)です", "(合うよ)です"),
    ("「ぬうよ」という", "「縫うよ」という"), ("(ふゆや)です", "(冬や)です"),
    ("(うわあ)です", "(うわあ)です"), ("[おやおや]です", "[親親]です"),
    ("(えええ)です", "(えええ)です"), ("(ふゆよ)です", "(冬よ)です"),
    ("[ぬおお]です", "[ぬおお]です"),
)
BODY_PAUSE_BEFORE_SPACE = (
    ("(かいぎ)␣", "(会議)", "japanese"), ("[でんわ]␣", "[電話]", "japanese"),
    ("(API)␣", "(API)", "letters"), ("[42]␣", "[42]", "letters"),
    ("(てがみ)␣", "(手紙)", "japanese"), ("(しごと)␣", "(仕事)", "japanese"),
    ("(なまえ)␣", "(名前)", "japanese"), ("(じかん)␣", "(時間)", "japanese"),
)


def lines(path):
    return [line.split("\t") for line in path.read_text().splitlines()
            if line and not line.startswith("#")]


def normalized(text):
    return unicodedata.normalize("NFKC", text)


def edit_distance(text, target):
    previous = list(range(len(target) + 1))
    for i, char in enumerate(text, 1):
        current = [i]
        for j, expected in enumerate(target, 1):
            current.append(min(current[-1] + 1, previous[j] + 1,
                               previous[j - 1] + (char != expected)))
        previous = current
    return previous[-1]


def prepare(out):
    rows = []
    expected = {}

    def add(row_id, modes, keys, kind="control", want="", left="", split=""):
        expected[row_id] = [kind, left, want, split]
        for mode in modes:
            rows.append((row_id, mode, (left + "␞" if left else "") + keys))

    # Split by connected components of words. A word shared by two rows keeps
    # both rows in the same split, even when their other words differ.
    legacy = lines(ROOT.parent / "old" / "bracket_letters.tsv")
    groups = {}
    words_by_row = {}
    for rid, kind, subtype, _, _, _, _, want in legacy:
        if kind == "L":
            words = re.findall(r"[a-z0-9]+", normalized(want).lower())
        else:
            words = re.findall(r"[ぁ-ゖ一-龯ァ-ヶー]+", normalized(want))
        words = set(words) or {rid}
        group = set().union(words, *(groups.get(w, set()) for w in words))
        for word in group:
            groups[word] = group
        words_by_row[rid] = words

    def split_for(words):
        root = min(groups.get(min(words), words))
        return ("tuning", "hidden")[hashlib.sha256(root.encode()).digest()[0] % 2]

    for rid, kind, subtype, layout, left, keys, _, want in legacy:
        kind = "japanese" if kind == "J" else (
            "mixed" if re.search(r"[ぁ-ゖ一-龯]", want) else "letters")
        add(rid, (f"{layout}-live-fast",), keys, kind, want, left, split_for(words_by_row[rid]))
    for n, (keys, want) in enumerate(WANTED.items()):
        kind = ("letters" if n < 3 else "mixed" if n < 6 else "japanese")
        add(f"wanted{n}", MODES, keys, kind, want, split="required")
        for mode in MODES:
            spaces = "␣␣" if "-classic-" in mode else "␣"
            add(f"list{n}", (mode,), keys + spaces, "list", want, split="required")
    for n, keys in enumerate(CONTROLS):
        add(f"regression{n}", MODES, keys)
        for mode in MODES:
            spaces = "␣␣" if "-classic-" in mode else "␣"
            add(f"regression-list{n}", (mode,), keys + spaces)
    for n, keys in enumerate(CONTINUATIONS):
        add(f"continuation{n}", MODES, keys)
    for n, keys in enumerate(QUOTED_EDITS):
        add(f"quoted-edit{n}", MODES, keys)
    for n, (keys, want) in enumerate(DIGIT_KEY_JAPANESE):
        add(f"digit-key-japanese{n}", MODES, keys, "japanese", want, split="digit-key")
    for n, (keys, want, kind) in enumerate(BODY_PAUSE_BEFORE_SPACE):
        modes = ("us-live-single-pause", "jis-live-single-pause")
        for i, left in enumerate(("", "これは")):
            add(f"body-pause-list{n}-{i}", modes, keys, kind, want, left, split="body-pause-space")
    prefix = "きのうはあさからあめがふっていたのでうちにいましたあしたははれのよほうなのででかけるつもりです"
    for n in range(20, 111):
        for j, body in enumerate(("しゅっちょう", "きゃっか", "ちょっと")):
            keys = (prefix * 3)[:n] + body + "だけNHKをみる"
            add(f"trim{n}-{j}", ("us-classic-fast", "jis-classic-fast"), keys)
    rng = random.Random(20270101)
    phrases = product(
        ("きょうは", "あしたは", "らいしゅうは"),
        ("とうきょうに", "しごとで", "しゅっちょうで", "ひとりで"),
        ("いく", "でかける", "あう", "かえる", "はたらく"),
        ("とおもう", "ときいた", "ときめた", "かもしれない", "よていです",
         "ことにしました", "らしいです", "つもりです"),
    )
    for n, phrase in enumerate(rng.sample(list(phrases), 450)):
        keys = "".join(phrase)
        if n % 3 == 0:
            keys += rng.choice(("⌫⌫", "←→", "⏎", "␣⎋"))
        add(f"own{n}", (MODES[n % len(MODES)],), keys)

    kana = set("ー、。「」ヶゔゐ゛゜")
    edits = set("␣⏎↶⌫⎋←→⇤⇥↑↓")
    def typeable(keys, editing=False):
        return keys and all(
            "!" <= c <= "~" or "ぁ" <= c <= "ん" and c not in "ゎゑ" or c in kana or (editing and c in edits)
            for c in keys
        )

    for name in ("b2", "b4", "fast", "fc", "fo", "late"):
        supplied = lines(ROOT.parent / "cases" / f"{name}.tsv")
        # Replay all selected short review rows. Uniformly sample the large
        # stress corpora while keeping the layouts and pacing modes.
        stride = max(1, (len(supplied) + 95) // 96) if name not in ("b2", "b4") else 1
        for i, (_, mode, keys) in enumerate(supplied[::stride]):
            if typeable(keys, editing=True):
                add(f"review-{name}-{i}", (mode,), keys)

    columns = {
        "context": 3, "english": 3, "kana_letters": 3, "kana_symbols": 3,
        "long": 1, "mixed": 0, "mixed_long": 2, "mixed_typing": 2, "mozc": 0,
        "names": 0, "own_choice": 5, "short": 0, "heldout_rank": 0, "homophones_context": 3,
        "english_split": 1, "typing": 0,
    }
    for path in sorted((ROOT / "eval").glob("*.tsv")):
        if path.stem not in columns:
            continue
        for i, row in enumerate(lines(path)):
            index = columns[path.stem]
            if index < len(row) and typeable(row[index]):
                add(f"eval-{path.stem}-{i}", (f"{('us', 'jis')[i % 2]}-live-fast",), row[index])

    out.mkdir(parents=True, exist_ok=True)
    groups = {
        "metrics": [r for r in rows if expected[r[0]][3]],
        "controls": [r for r in rows if expected[r[0]][0] == "control" and not r[0].startswith("eval-")],
        "eval": [r for r in rows if r[0].startswith("eval-")],
    }
    for name, subset in groups.items():
        (out / f"{name}.tsv").write_text("".join("\t".join(r) + "\n" for r in subset))
    (out / "expected.json").write_text(json.dumps(expected, ensure_ascii=False, indent=2))


def compare(directory, before, after, first_page=False):
    want = json.loads((directory / "expected.json").read_text())
    base, new = ({tuple(row[:3]): row[3:] for row in lines(path)} for path in (before, after))
    if base.keys() != new.keys():
        raise ValueError(f"trace row mismatch {base.keys() ^ new.keys()}")
    counts = Counter()
    latency = [[], []]
    differences = []
    issues = Counter()
    improvements = []
    regressions = []
    alnum = re.compile(r"[A-Za-z0-9]")
    named_targets = dict(enumerate((
        "「NHK」の今日の番組を見る", "「AI」で東京の天気を調べる",
        "「API」の情報を集める", "「AI」の出張", "「AI」で就職する",
        "今日は、JRの", "「桜」、GPSは", "「っていうか」", "「ぃやっほー」",
        "(JRの切符)は高い", "「CPUの性能」を測る",
    )))
    for key, old in base.items():
        nxt = new[key]
        kind, left, target, split = want[key[0]]
        old_list, new_list = (trace[3].split("␟") for trace in (old, nxt))
        if first_page:
            old_list, new_list = old_list[:9], new_list[:9]
        rid, mode, _ = key
        if kind == "control":
            named = re.fullmatch(r"regression(?:-list)?(\d+)", rid)
            target = named_targets.get(int(named[1]), "") if named else ""
        if old[:3] != nxt[:3] or old_list != new_list:
            differences.append((key, old[:-1], nxt[:-1]))
            stages = []
            better = []
            if target:
                expected = normalized(left + target)
                for stage, i in (("shown", 1), ("committed", 2)):
                    if old[i] == nxt[i]:
                        continue
                    before_distance = edit_distance(normalized(old[i]), expected)
                    after_distance = edit_distance(normalized(nxt[i]), expected)
                    if after_distance > before_distance:
                        stages.append((stage, old[i], nxt[i]))
                    if after_distance < before_distance:
                        better.append((stage, old[i], nxt[i]))
            became_alnum = kind == "japanese" and any(
                not alnum.search(normalized(old[i][len(left):])) and alnum.search(normalized(nxt[i][len(left):]))
                for i in (1, 2)
            )
            if stages or became_alnum:
                regressions.append((key, target, stages, became_alnum))
                issues["shown or committed regressions"] += 1
            if kind == "control":
                added_target = target and target not in old_list and target in new_list
                if not stages and (better or (added_target and old[:3] == nxt[:3])):
                    improvements.append((key, better or [("list", "", target)]))
                else:
                    issues["control differences"] += 1
            if kind == "japanese" and (stages or became_alnum):
                issues["Japanese shown or committed regressions"] += 1
            if mode.endswith("-fast") and not key[2].endswith("␣") and old[0] != nxt[0]:
                issues["fast per-key differences"] += 1
        if kind == "list" and normalized(nxt[2]) != normalized(left + target) and not any(
            normalized(cand) == normalized(target) for cand in nxt[3].split("␟")
        ):
            issues["required Space readings missing"] += 1
        if kind == "list":
            counts[kind, split, "total"] += 1
            for version, trace in (("head", old), ("new", nxt)):
                counts[kind, split, version] += normalized(trace[2]) == normalized(left + target) or any(
                    normalized(cand) == normalized(target) for cand in trace[3].split("␟")
                )
        if mode.endswith("-live-fast"):
            for i, trace in enumerate((old, nxt)):
                latency[i].append(int(trace[-1]) / 1e6)
        if target and kind not in ("list", "control") and (
            mode.endswith("-live-fast") or split == "body-pause-space"
        ):
            counts[kind, split, "total"] += 1
            for version, trace in (("head", old), ("new", nxt)):
                counts[kind, split, version] += normalized(trace[1]) == normalized(left + target) and (
                    split != "body-pause-space" or normalized(trace[2]) == normalized(left + target)
                )
        if split == "body-pause-space":
            # The pause is exactly one additional snapshot between key snapshots.
            key_count = len(unicodedata.normalize("NFD", key[2].split("␞")[-1]))
            if any(len(trace[0].split("␟")) != key_count + 1 for trace in (old, nxt)):
                issues["invalid single-pause traces"] += 1
            if normalized(old[1]) == normalized(left + target) and normalized(old[2]) == normalized(left + target):
                if any(normalized(nxt[i]) != normalized(left + target) for i in (1, 2)):
                    issues["required single-pause closer lost"] += 1
    (directory / f"{after.stem}-differences.json").write_text(
        json.dumps(differences, ensure_ascii=False, indent=2))
    (directory / f"{after.stem}-improvements.json").write_text(
        json.dumps(improvements, ensure_ascii=False, indent=2))
    (directory / f"{after.stem}-regressions.json").write_text(
        json.dumps(regressions, ensure_ascii=False, indent=2))
    for kind, split, tag in sorted(counts):
        if tag == "total":
            print(kind, split, *(counts[kind, split, v] for v in ("head", "new", "total")))
    for label, values in zip(("head", "new"), latency):
        if not values:
            continue
        ordered = sorted(values)
        print(f"{label} pause ms p50={median(values):.3f} p95={ordered[int(len(ordered) * .95)]:.3f}")
    print(f"{len(base)} rows, {len(differences)} differences, {len(improvements)} named improvements")
    for issue, count in sorted(issues.items()):
        print(f"{issue}: {count}")
    return bool(issues)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--compare", nargs=2, type=Path)
    parser.add_argument("--first-page", action="store_true", help="compare list order with first-page historical traces")
    args = parser.parse_args()
    if args.compare:
        raise SystemExit(compare(args.directory, *args.compare, first_page=args.first_page))
    else:
        prepare(args.directory)

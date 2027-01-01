#!/usr/bin/env python3
"""Writes the step files for the typing window.

Usage: steps.py OUTDIR [NAME...]      (all of them without a name)

The codes are those of a Japanese (JIS) keyboard. All sentences are invented.
"""
import sys
from pathlib import Path

LETTERS = dict(zip("asdfhgzxcv", range(10)))
LETTERS.update({
    "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
    "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
    "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, ",": 43, "/": 44,
    "n": 45, "m": 46, ".": 47,
})
KANA = dict(zip(
    "ぬふあうえおやゆよわほへたていすかんなにらせちとしはきくまのりれけむつさそひこみもねるめ",
    [18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24, 12, 13, 14, 15, 17, 16, 32, 34, 31,
     35, 0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39, 42, 6, 7, 8, 9, 11, 45, 46, 43, 47, 44]))
SHIFTED = {"ぁ": 20, "ぅ": 21, "ぇ": 23, "ぉ": 22, "ゃ": 26, "ゅ": 28, "ょ": 25, "を": 29,
           "っ": 6, "ぃ": 14, "、": 43, "。": 47, "・": 44, "「": 30, "」": 42}
VOICED = dict(zip("がぎぐげござじずぜぞだぢづでどばびぶべぼゔ", "かきくけこさしすせそたちつてとはひふへほう"))
HALF_VOICED = dict(zip("ぱぴぷぺぽ", "はひふへほ"))
SHIFT = "20002"


def key(code, name="", flags="0", wait=None):
    return f"k\t{code}\t{flags}\t{name}" + ("" if wait is None else f"\t{wait}")


def kana(text):
    out = []
    for c in text:
        if c in VOICED:
            out += [key(KANA[VOICED[c]], VOICED[c]), key(33, "゛")]
        elif c in HALF_VOICED:
            out += [key(KANA[HALF_VOICED[c]], HALF_VOICED[c]), key(30, "゜")]
        elif c in SHIFTED:
            out.append(key(SHIFTED[c], c, SHIFT))
        elif c in KANA:
            out.append(key(KANA[c], c))
        elif c.lower() in LETTERS:
            out.append(key(LETTERS[c.lower()], c, SHIFT if c.isupper() else "0"))
        else:
            raise SystemExit(f"no key for {c}")
    return out


def romaji(text):
    return [key(LETTERS[c], c) for c in text]


ROMAJI_MODE = "i\tdev.tacogips.inputmethod.konbu.Japanese"
KANA_MODE = "i\tdev.tacogips.inputmethod.konbu.Kana"
SPACE = key(49, "Space", wait=0.9)
RETURN = key(36, "⏎", wait=0.9)
NEW_LINE = key(36, "", wait=0.5)
TAB = key(48, "Tab", wait=0.8)
ESCAPE = key(53, "esc", wait=0.6)


def wait(seconds):
    return f"w\t{seconds}"


def log(name):
    return f"s\t{name}"


def line(keys, name, pause=1.1):
    return keys + [wait(pause), log(name), RETURN, NEW_LINE]


CLIPS = {
    # Recordings
    "clip-live": [ROMAJI_MODE, "t\t打つだけで、文章が変換される"]
    + romaji("kinouhaamegafuttanode") + [wait(0.7)]
    + line(romaji(",iededokushowoshimashita."), "first", 1.2)
    + romaji("ashitahahareruyounanode") + [wait(0.6)]
    + romaji(",umimadeharubarudekakemasu.") + [wait(1.2), log("second"), RETURN, wait(1.2)],
    "clip-context": [ROMAJI_MODE, "t\t同じ読みを、文脈で書き分ける"]
    + line(romaji("tegamiwokaku"), "letter") + line(romaji("aburaewokaku"), "painting")
    + line(romaji("houchoudeyasaiwokiru"), "cut") + line(romaji("samuinodeko-towokiru"), "wear") + [wait(1.2)],
    # The words after it change a word which is already converted: 橋で -> 箸でご飯を食べる
    "clip-across": [ROMAJI_MODE, "t\t後に続く言葉を見て、前の単語まで直す"]
    + romaji("hashide") + [wait(1.3), log("bridge")] + line(romaji("gohanwotaberu"), "chopsticks", 1.4)
    + romaji("kikaiwo") + [wait(1.3), log("chance")] + line(romaji("shuurisuru"), "machine", 1.4)
    + romaji("seikano") + [wait(1.3), log("birthplace")] + romaji("koukaga") + [wait(0.9), log("result")]
    + line(romaji("agaru"), "result rises", 1.4) + [wait(1.2)],
    "clip-mixed": [KANA_MODE, "t\t日本語と英語を、切り替えずに打つ"]
    + line(kana("imeのきのう"), "ime", 1.2) + line(kana("このlaptopをかった"), "laptop", 1.2)
    + line(kana("cpuのおんどがあがる"), "cpu", 1.2) + [wait(1.2)],
    "clip-brackets": [KANA_MODE, "t\t開いたかっこに合う、閉じかっこが先頭に", "set\t『吾輩は猫である"]
    + kana("」") + [wait(0.8), SPACE, wait(1.2), log("double"), RETURN, wait(0.6), "set\t会議は午後（二時から"]
    + kana("とじかっこ") + [wait(0.8), SPACE, wait(1.4), log("round"), RETURN, wait(1.2), log("end")],
    "clip-check": [ROMAJI_MODE, "t\t書いた文章の誤変換を、まとめて見つける",
                   "set\t貴重な機械を逃さないよう、早めに応募した。夏の日差しがとても厚いので、帽子をかぶる。",
                   wait(1), "all", key(15, "⌃⇧R", "60000", 4), log("found"), key(0, "a", wait=2.5),
                   log("accepted"), key(53, "", wait=1), log("closed"), wait(1.5)],
    # Checks
    "check-typing": [ROMAJI_MODE] + line(romaji("tegamiwokaku"), "romaji", 0.8)
    + [KANA_MODE] + line(kana("cpuのおんどをはかる"), "mixed", 1.0) + line(kana("あぶらえをかく"), "kana", 0.8),
    "check-leaving": [KANA_MODE, "set\tabcdef。"]
    + kana("あしたのてん") + [wait(0.8), log("before the click outside"), "click\t1", log("after it"), wait(1), log("later")]
    + kana("か") + [wait(0.6), log("next key"), "set\t"]
    + kana("あしたのてん") + [wait(0.8), log("before Escape"), ESCAPE, log("after Escape"), RETURN, log("after Return"), "set\t"]
    + kana("あしたのてん") + [wait(0.8), "blur", log("after the focus left"), "focus", log("back again")],
}


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    names = sys.argv[2:] or list(CLIPS)
    unknown = [n for n in names if n not in CLIPS]
    if unknown:
        raise SystemExit(f"unknown: {', '.join(unknown)}; known: {', '.join(CLIPS)}")
    target = Path(sys.argv[1])
    target.mkdir(parents=True, exist_ok=True)
    for name in names:
        path = target / f"{name}.txt"
        path.write_text("\n".join(CLIPS[name]) + "\n", encoding="utf-8")
        print(path)


if __name__ == "__main__":
    main()

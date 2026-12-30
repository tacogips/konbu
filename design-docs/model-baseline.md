# Model Baseline: Accuracy, Latency and Memory

Fixed reference for the speed and memory work. Do not overwrite these figures: add new results under "Results after
the baseline". Raw figures of the comparison: `.raven/accuracy/configs.json` (not in git).

## Decision

Owner's decision, 2026-12-29: **genmai-90M alone is the default model**, genmai-310M alone the choice for more accuracy.
This replaces the earlier defaults (zenz-v3.5-xsmall, then nagamochi-v1-stage2) and the pair genmai-310M + genmai-90M
that the accuracy phase ended with.

## Conditions

- Apple M6, 32 GB, macOS 27.0, `-o:speed`, Metal, 8-bit weights. Measured 2026-12-28 and 29 with `cmd/konbu-acc`, which
  uses the engine and model packages of the product. The app itself does not use these models yet.
- State of the code: result of the accuracy phase (round 10) plus the model switch (round 11, same output). Dictionary
  lattice, model scoring, five-beam generation, right-context scoring; before any speed work.
- The machine was shared with other builds. All choices ran in turn; each time is the best of at least two passes.

## Accuracy (top candidate correct, %)

| Models | Development (840) | Sealed (780) | Sealed, text on the right (170) | AJIMEE (200) | AFH (400) |
|---|---:|---:|---:|---:|---:|
| **genmai-90M (default)** | 96.3 | 96.8 | 96.5 | 93.5 | 62.8 |
| genmai-310M (more accuracy) | 96.2 | 96.8 | 95.3 | 95.0 | 67.0 |
| genmai-310M + genmai-90M | 96.5 | 97.2 | 97.1 | 93.5 | 66.2 |
| nagamochi-v1-stage2 + genmai-90M | 95.8 | 96.7 | 96.5 | 93.5 | 64.5 |
| nagamochi-v1-stage2 | 92.6 | 90.4 | 88.8 | 86.5 | 60.0 |
| none (dictionary only) | 62.5 | 58.3 | 44.7 | 53.5 | 25.0 |
| Goal | | 93.8 | | 93.5 | |

Development rows were visible while the engine was improved. Sealed rows, AJIMEE and AFH were not: only their totals
were shown. Rows with fewer than about one point of difference should be read as equal.

## Latency (ms)

16 texts with readings near 10, 20, 40 and 80 kana, so long text weighs more than in normal typing. "Full" is a pause
or Space, "live" every typed key, "short" the median of full answers up to 25 kana.

| Models | Full p50 | Full p95 | Full, short | Live p50 | Live p95 |
|---|---:|---:|---:|---:|---:|
| **genmai-90M (default)** | 237.5 | 449.6 | 87.2 | 123.2 | 369.9 |
| genmai-310M | 678.4 | 1346.5 | 237.5 | 358.7 | 1084.2 |
| genmai-310M + genmai-90M | 508.4 | 1041.7 | 202.3 | 259.7 | 890.0 |
| nagamochi-v1-stage2 + genmai-90M | 295.6 | 575.8 | 122.8 | 160.1 | 477.6 |
| nagamochi-v1-stage2 | 46.5 | 97.7 | 21.9 | 23.7 | 85.0 |
| none | 0.3 | 0.6 | 0.2 | 0.1 | 0.3 |
| Target | 50 | 150 | | 20 | 60 |

## Memory (MB)

Corrected on 2026-12-29. "Private" is the peak physical footprint after the longest development text, GPU buffers
included: memory that only konbu uses and that the system cannot drop. "Total" adds the size of konbu's mapped files
(weights and dictionary); their pages are clean and can be dropped, so the total is an upper bound.

| Models | Private | Total | Weights file | First count |
|---|---:|---:|---:|---:|
| **genmai-90M (default)** | 102 | 270 | 101.6 | 388 |
| genmai-310M | 211 | 604 | 336.2 | 722 |
| genmai-310M + genmai-90M | 247 | 737 | 437.8 | 854 |
| nagamochi-v1-stage2 + genmai-90M | 158 | 518 | | 635 |
| nagamochi-v1-stage2 | 74 | 336 | | 454 |
| none | 3 | 75 | 0 | 75 |

The first count was wrong: it included about 75 MB of files of macOS that Metal and the text library map (shader
library, ICU data), and the memory of the shader compiler, which runs once after a build. Code and models are the same.
Neither count covers the shader compiler on the very first start after an installation, which was about 40 MB.

## Where the time went (genmai-310M + genmai-90M)

98.7 % waiting for the GPU, dictionary 0.09 %, checks 0.03 %. By pass, on 292 short and middle texts (mean 222 ms):
scoring by 310M 97 ms, generation by 90M 45 ms, scoring by 90M 34 ms, the rest is scoring of generated candidates and
the second pass.

## Models

| Model | Repository and revision | Licence |
|---|---|---|
| genmai-90M | `subdiox/genmai-90M`, `a82a1eccd66094a394c1922de76df33de2130b8a` (v1.2.0) | CC BY-SA 4.0 |
| genmai-310M | `subdiox/genmai-310M`, `4faabbb5329b66eeb527a4f475e82847fddbf584` (v0.1.1) | CC BY-SA 4.0 |

## Targets for the default model

Live p50 20 ms and p95 60 ms, full p50 50 ms and p95 150 ms, total memory 150 MB in the corrected count (no accepted
change may go above 300 MB). Development accuracy may not fall below 95.5 % (full), 1 point under the pair; AJIMEE and
the sealed rows must stay at their goals.

## Results after the baseline

Memory is the first count up to round 15, then the corrected total with the private part in brackets. For comparison:
the baseline of genmai-90M is 388 in the first count and 270 (102) in the corrected one.

| Round | Change | Models | Development | Full p50 / p95 | Live p50 / p95 | Memory |
|---|---|---|---:|---:|---:|---:|
| 12, before | baseline code, measured in turn with the next row | 310M + 90M | 96.5 | 540.1 / 1220.8 | 283.8 / 927.2 | 855 |
| 12 | new Metal matrix kernels | 310M + 90M | 96.5 | 293.2 / 604.3 | 161.6 / 527.9 | 856 |
| 13 | default is genmai-90M alone | 90M | 96.3 | 131.0 / 238.4 | 71.4 / 238.6 | 392 |
| 15, before | round 13, measured in turn with the next row | 90M | 96.3 | 121.5 / 237.0 | 67.9 / 217.4 | 392 |
| 15 | generation only where the lattice covers less than 80 % of the probability; finished parts of long text reused | 90M | 96.3 (live 94.9) | 43.6 / 175.2 | 17.9 / 46.9 | 372 |
| 16 | caches in 16 bits, working buffers shared, started small and given back after long text | 90M | 96.3 (live 94.9) | 43.2 / 165.9 | 16.7 / 46.3 | 222 (53) |
| 18 | unlikely candidates leave before the second pass | 90M | 96.3 (live 94.9) | 39.6 / 168.2 | 16.3 / 40.0 | 222 (53) |
| 19 | dictionary packed without loss, 72 to 33 MB | 90M | 96.3 (live 94.9) | 41.3 / 165.0 | 17.7 / 42.4 | 183 (54) |
| 20 | generation drafts from the dictionary paths and gives the same text faster; short generation also while typing where the model is not sure | 90M | 96.3 (live 96.4) | 32.1 / 141.8 | 17.9 / 45.6 | 183 (53) |
| 21 | layers in 6 bits, token table in 8 bits | 90M | 96.1 (live 96.1) | 32.0 / 118.8 | 16.7 / 44.6 | 161 (56) |
| 22 | connection table of the dictionary packed without loss, GPU buffers shared further | 90M | 96.1 (live 96.1) | 32.3 / 127.3 | 11.7 / 29.2 | 143 (49) |

Totals on rows that were not visible, at round 18 (genmai-90M): sealed 96.8 (the same as the baseline), text on the right
96.5, AJIMEE 93.5, AFH 62.8. **Sealed rows in live mode 93.3**: 3.5 points below the full answer, because live skips
generation since round 15. This gap is to be closed. Round 18 was measured at a load of 39; the round before it, with
nearly the same code, had full p95 148.0 ms.

At round 20: sealed 96.8, sealed in live mode 96.3, text on the right 96.5, AJIMEE 93.5, AFH 62.8.

At round 21 (6 bits): sealed 96.9, sealed in live mode 96.4, text on the right 96.5, AJIMEE 93.5, AFH 62.8.

At round 22, the end of this work: sealed 96.9, sealed in live mode 96.4, text on the right 96.5, AJIMEE 93.5, AFH 62.8. Its times are the best of eight alternating runs per row at a load of 28 to 40; round 21 gave 32.6 / 128.0 and 11.7 / 29.4 in the same runs, so they must not be compared with the rows above, which are the best of two or three runs at higher loads.

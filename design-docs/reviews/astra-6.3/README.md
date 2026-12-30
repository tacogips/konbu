# Review by gpt-6.3-astra, 2026-12-28

Performance and maintainability of the 14 slices finished by then, in three parts: [typing](typing.md) (T1 to T5),
[model](model.md) (M1 to M7) and [platform](platform.md) (P1 to P7). Paths and lines refer to that state. The experiments the reports name are
in `../konbu-lanes/astra/konbu/.raven/review/` and may be read there, not changed.

| Finding | Decision | Slice |
|---|---|---|
| P1 failed insertion loses text; T4 shell repeats decisions of `core/compose` | adopted | I1-commit-safety |
| T1 wrong allocation size of candidate strings; T5 two collection loops | adopted | I2-engine-candidates |
| P2, P3, P5, P6, T2 time of tests, coverage and evaluation, package list | adopted | I3-fast-checks |
| M5 lost notification; P4 footprint gate; P7 three copies of the stability count | adopted | I4-worker-and-metrics |
| M1 benchmark may measure the CPU; M3 unrepresentative workload; M4 family branches in the CLI | adopted | I5-model-tools |
| M2 slow plain RWKV; M6 unread recurrent state; M7 duplicated prompt code | adopted; M6 only with a measured gain | I6-model-engines |
| T3 memory of the dictionary compiler | not now: 3 s and 537 MB, offline, on the developer's machine only | – |

Found while checking P2: `scripts/coverage.py` counts any non-zero exit of a witness run as "reached", so a crashed tool looks like success. It is fixed in I3.

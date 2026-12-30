# Second review by gpt-6.3-astra, 2026-12-28: logic bugs

State: the 16 slices finished by then. Four parts: [typing](typing.md) (LT), [model](model.md) (LM), [platform](platform.md) (LP) and
[evidence](evidence.md) (LE). The probes are in `../konbu-lanes/astra/konbu/.raven/review/bugs-*/` and may be read there, not changed.
The coordinator ran the probes again and saw the reported results for all findings except LT15, LT16, LE4 to LE8, LE10, LE12, LE13 and LE14
(LE7 was seen), which are taken from the report. An implementer reproduces a finding as a failing test first. If one turns out to be wrong,
say so with evidence in the progress file.

| Findings | Slice |
|---|---|
| LT1, LT2, LT3, LT4, LT5, LT12, LP12: text and state of the composition | L1-composition-bugs |
| LP1, LP2, LP4, LP6, LP8: marks, undo and callbacks | L2-client-state-bugs |
| LP3, LP5, LP7, LP9, LP10, LP11: mode, replacement, keys and context | L3-client-input-bugs |
| LT6 to LT11, LP15: segments and candidates | L4-candidate-bugs |
| LT13, LT14 with LM1, LT16, LE1, LE14: correction check and its evaluation | L5-correction-bugs |
| LM2, LM3, LM4: late and old results | L6-late-results |
| LP13, LP14, LP17, LM6 with LP16: settings and model pages | L7-settings-bugs |
| LE2, LE4, LE7, LE9, LE10, LT15 with LE8: proofs, coverage, parity, dictionary limits | L8-true-coverage |
| LE3, LE5, LE6, LE11, LE12: evaluation gates | L9-true-evaluation |
| LL2, LL3 of [lifetime](lifetime.md) | L2-client-state-bugs |
| LL4, LL5: secure input and the 60 second limit | L3-client-input-bugs |
| LL1, LL6, LL7, LL8: downloads and weights files | L7-settings-bugs |
| LE13 | I4-worker-and-metrics |
| LM5 | I6-model-engines |

Published figures: the correction evaluation of S10b completed all 312 batches, and the last context evaluation records no failed or late first round.
LE1 and the first-round part of LE3 therefore did not change them. The coverage figure of 169 of 170 mutants is not confirmed until L8 has run every
mutant again with positive evidence.

Object lifetime, threads, secure input and downloads were reviewed separately by a Claude agent ([lifetime](lifetime.md), LL), because the first runs of
the model and platform parts with these topics were stopped by the provider's safety filter. The coordinator saw LL2 (close during a mark), LL3, LL4 and LL5 again.

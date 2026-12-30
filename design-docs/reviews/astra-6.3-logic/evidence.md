# Astra review 2: evidence

**Verdict.** Several passing gates can certify work that never completed. The most serious cases concern correction quality, mutation coverage and live/classic equivalence. I also found a missing connection between the lattice optimality theorem and the candidate actually returned.

I reproduced 13 logic bugs and counted one significant source of unnecessary evaluation work. The counterexamples establish weaknesses in the evidence. They do not establish that the published model accuracy figures are wrong.

All experiments are retained under `.raven/review/bugs-evidence`. No project files were changed. Commands below assume the checkout root and:

```sh
d=.raven/review/bugs-evidence
```

I used a 22-second command limit, isolated temporary directories and the project's Odin flags with `-o:none`. `probe` uses a deterministic model adapter. `faultprobe` additionally supports explicitly injected engine faults. Their sources are in `$d/fixture`, `$d/proofs_probe`, `$d/engine` and `$d/faults.py`.

## LE1: Correction evaluation passes when every correct-text batch fails

**Kind:** bug · **Severity:** high · **Reproduced:** yes

**Files:** `cmd/konbu-eval/check.odin:302–318,369–380,660–675,688–748,793–795`, `correct/correct.odin:628–664,919–932`.

A broken model can earn a perfect false-alarm score, zero automatic corrections, a passing document benchmark and a successful overall evaluation.

`run_sync` intentionally skips failed batches and increments their counters. This is appropriate for interactive correction under design 10.3. The evaluator accepts its successful return, counts the entire row's characters and ignores the failed batches when deciding whether the measurement is valid.

**Evidence.** I used the complete frozen datasets. The test adapter recognizes planted replacement targets, fails other untimed requests and returns `.Deadline` on timed requests. This deliberately isolates completeness from model quality.

```sh
timeout 22 "$d/faultprobe" check --eval-dir eval --out "$d/full.json"
```

The evaluator exited successfully.

| Measurement | Built | Completed | Failed |
|---|---:|---:|---:|
| Correct text | 129 | 0 | 129 |
| Planted errors | 121 | 102 | 19 |
| 2,000-character document | 62 | 0 | 62 |

```text
correct.tsv: all=0/4268 chars (0.000/1k; gate<=2: PASS ...)
planted.tsv: all=130/134 ...
doc_2000: 2000 chars, 58/58 parts, 0/62 batches, 218.26 ms
```

The JSON reports `row_errors: 0`, all three special scenarios successful and `all_passed: true`.

The document's elapsed time measures an entirely unsuccessful check. The emoji test can also pass with an empty findings loop, without exercising any finding offset.

**Fix.** Add an independent evaluation-completeness gate. Require every scheduled batch to finish successfully, account for skipped parts and alternatives, reject unexpected cuts and enforce the expected corpus and split sizes. Apply the same checks to every tuning point. Give intentional token-limit and no-model scenarios their own explicit expectations. For the emoji case, use a deterministic finding with independently known byte and UTF-16 offsets.

Keep the interactive partial-result policy and all existing quality thresholds.

**Regression.** Reuse this adapter against the complete datasets. Require a nonzero exit, failed completeness and document gates, and explicit failed-batch counts. Add a successful control with the same candidate preparation.

## LE2: A crashed mutation checker earns a killed mutant

**Kind:** bug · **Severity:** high · **Reproduced:** yes

**Files:** `scripts/coverage.py:443–549,1152–1165,1175–1194`.

The mutation score can increase because a child process died before establishing anything about the mutant. The result is also cached.

I3's positive-evidence requirement for witnesses and injected fault probes leaves this separate mutation classification path exposed.

**Evidence.** I exercised the actual `evaluate_mutant` routine with real mutation sites. The harness supplies successful prerequisite command results and injects a child process return code of `-9` at each checker independently.

```sh
timeout 22 python -B "$d/coverage_probe.py"
```

```text
quint -9 ('killed', 'Quint invariant violated (simulation)')
raven-quint -9 ('killed', 'Quint invariant violated (Apalache)')
raven-lean -9 ('killed', 'Lean proof failed')
```

None supplied a counterexample or proof diagnostic. All three receive the same credit as genuine kills.

**Fix.** Extend I3 to mutation analysis. Require an identified invariant violation or a genuine failure of the unchanged Lean proof against a successfully extracted mutant. Classify signals, tool failures, missing imports and malformed output as infrastructure failures that fail the run. Never cache them as kills. Version the existing cache entries.

**Regression.** Inject each of the three failures above, an ordinary diagnostic-free exit code of 1 and a missing dependency. Require zero credited kills and unsuccessful coverage. Retain positive controls for actual proof failure and actual `safe` violation.

## LE3: Matching dictionary fallbacks pass the live/classic model comparison

**Kind:** bug · **Severity:** high · **Reproduced:** yes

**Files:** `cmd/konbu-eval/context.odin:538–595,876–889,1193–1207`, `engine/model_rank.odin:306–355`.

The 230-row model equivalence gate can pass without one successful model call.

`session_score_sync` reports model failure through its information result while successfully handling the fallback transition. Both evaluation paths discard that information. They compare the resulting marked strings even when scoring failed.

**Evidence.**

```sh
timeout 22 "$d/probe" modes
```

```text
adapter failures 1036 comparison Live_Classic_Stats{
  total = 230, matched = 230, mismatches = 0
}
```

This uses the actual context corpus and the normal engine. All calls failed. The live/classic gate expression nevertheless evaluates to true.

The planned correction of misleading default `.Done` statuses does not cover explicit `.Failed` results.

**Fix.** Record each requested generation and its actual scoring outcome. Require successful final-generation model use on both sides when eligible. Count key, Space and scoring failures separately and invalidate incomplete comparisons. Successful model results may legitimately preserve the dictionary surface.

**Regression.** Run identical fallback, identical successful scoring, asymmetric failure and failed final-generation cases. Only the successful identical case should satisfy the model-equivalence gate.

## LE4: A reflexive theorem receives mutation credit from an unrelated safety proof

**Kind:** bug · **Severity:** high · **Reproduced:** yes

**Files:** `scripts/coverage.py:239–248,483–495,638–642,1180–1194`, `tests/coverage_negative.py:188–233`, `design-docs/design.md:759–766`.

Design 15 explicitly says mutation testing prevents a mapping consisting of `f x = f x`. The implementation checks whether the entire proof file fails. A separate no-fault proof can supply the necessary kill while the mapped functional theorem remains true for every implementation.

**Evidence.** I adapted the existing tiny Lean fixture to retain a valid direct safety proof and its witness, with this sole functional mapping:

```lean
theorem inc_refl (x : UInt32) : inc x = inc x := rfl
```

```sh
timeout 22 python -B "$d/lean_probe.py"
```

The generated production checker accepted both `Tiny.inc_refl` and `Tiny.inc_ok`. Actual Lean compilation gave:

```text
baseline 0
sub 1
return99 0
add2 1
```

The failures were in `inc_ok`. The mapped reflexive theorem survived.

The probe uses the production mutation-site selection and applies the corresponding changes directly to the scratch Lean extraction. It establishes the checker and per-procedure kill defect without running full coverage.

The existing negative test removes the safety proof for `inc`, eliminating precisely this counterexample.

**Fix.** Reject definitionally reflexive equality mappings during elaborated theorem inspection. Additionally require evidence that at least one mutation affects the mapped functional theorem or an actual proof dependency of it. Keep independent safety-proof mutation results and the existing aggregate mutation thresholds.

**Regression.** Extend negative test 05 with a valid no-fault proof and witness that genuinely kill a mutant. Require rejection of the reflexive mapping even when the procedure has a safety-related kill.

## LE5: The optimality certificate does not certify the first returned candidate

**Kind:** bug · **Severity:** high · **Reproduced:** yes

**Files:** `proofs/LatticeProofs.lean:1910–1923,3460–3475,4847–4876`, `engine/engine.odin:837–856,942–963,1019–1041`, `cmd/konbu-eval/main.odin:105–137,158–191`, `cmd/konbu-eval/context.odin:284–298,404–418`.

The mathematical lower-bound result is useful and correctly qualified. Design 5.4 additionally requires equality along the chosen path to establish optimality.

The shell checks the forward certificate and candidate tiling separately. It does not independently establish that the first returned candidate attains the certified bound. Comparing full and incremental outputs cannot detect a common ordering defect.

**Evidence.** I swapped the first two candidates after collection in a scratch copy of the engine, on both full and incremental paths. The test expectation follows the swapped surface so the experiment isolates certification from the accuracy metric.

```sh
timeout 22 "$d/faultprobe" modes
```

```text
certified lower bound 5808 displayed 箸 6393 runner up 橋 5808
```

For `はし`, evaluation reported:

```text
reading_mismatches = 0
protected_changed = 0
path_ok_failures = 0
feasible_failures = 0
incremental_mismatches = 0
prefixes_checked = 2
```

The first result is demonstrably 585 cost units more expensive than the second. No certificate failed.

**Fix.** Retain the path associated with the first dictionary candidate through final ordering. Verify its tiling, independently compute its cost with `lattice.path_cost`, reconstruct the associated surface and require equality with the accepted forward bound. Apply this to full and incremental evaluation. Distinguish explicitly allowed reading fallback from a certified optimum.

The existing Lean theorems can support this shell check without changing extracted code.

**Regression.** Inject the swap above, a forged candidate cost and a mismatched surface/path association. Require a certificate failure in each case. Preserve the existing exhaustive small-lattice comparisons.

## LE6: Round-two path failures disappear from the zero-failure gate

**Kind:** bug · **Severity:** medium · **Reproduced:** yes

**Files:** `engine/engine.odin:1020–1036,1135–1144`, `engine/model_rank.odin:215–246`, `cmd/konbu-eval/context.odin:292–336,412–463,1177–1192`.

A failed `path_ok` during continuation search simply breaks the collection loop. The caller receives no failure counter. Evaluation can therefore report zero path failures despite observing an invalid path.

I2 should retain first-round results on continuation failure, but retaining that behavior alone leaves this evidence defect.

**Evidence.** For `はしをわたる`, the adapter requests a second search with prefix byte `E3`. The scratch engine replaces the first continuation path node with the one-past-end node index immediately before the real checker.

```sh
timeout 22 "$d/faultprobe" modes
```

```text
injected invalid paths 1 path failures 0
```

**Fix.** Propagate a continuation diagnostic alongside the returned candidates. Preserve the safe first-round result and include the diagnostic in synchronous and asynchronous evaluation counters. Also count `r_ful.path_ok_failures` in the prefix comparison at `main.odin:176`.

**Regression.** Inject an invalid first and subsequent continuation path. Require the first-round result to remain usable and the evaluation failure count to increase exactly once per failed check.

## LE7: Coverage silently omits nested core packages

**Kind:** bug · **Severity:** medium · **Reproduced:** yes

**Files:** `scripts/coverage.py:575–599,1210–1223`, `tools/odin_scan/main.odin:133–165,710–744`.

Procedure inventory scans immediate children of `core`. Source statistics traverse deeper directories. An unmapped procedure can therefore appear in the reported core line count while contributing nothing to the coverage denominator.

**Evidence.** The tiny fixture contains a constant in `core/a/marker.odin` and one `@(raven_checked)` procedure, `plus_one`, in `core/a/b/child.odin`. Its mapping is empty.

```sh
timeout 22 "$d/scan" procs "$d/nested/core/a/b"
timeout 22 python -B "$d/coverage_probe.py"
```

The scanner finds `plus_one`. The production coverage calculation with the project's thresholds reports:

```text
core_entries_pct             100.00%
core_mapped_pct              100.00%
procs_with_killed_mutant_pct 100.00%
Core lines: 5/5 (100.0%)
exit 0 passed True count 0 core lines 5
```

I independently enumerated the actual checkout recursively. All 59 current procedures are accounted for. This defect concerns future enforcement.

**Fix.** Inventory every directory containing production Odin files under `core`, using unambiguous relative package paths. Alternatively reject unsupported layouts explicitly. Fail an empty procedure inventory and cross-check the source files used by statistics against those inventoried for coverage.

**Regression.** Include an unmapped nested procedure alongside a correctly mapped sibling, a loose root-level procedure and an empty inventory. All three must fail.

## LE8: Dictionary verification accepts penalties outside the Lean precondition

**Kind:** bug · **Severity:** medium · **Reproduced:** yes

**Files:** `cmd/konbu-dict/builder.odin:358–360,385–401`, `cmd/konbu-dict/verify.odin:144–182,563–580`, `dictfile/format.odin:303–305`, `core/lattice/lattice.odin:13`, `proofs/LatticeProofs.lean:10–22,928–956,3591–3599`.

`BoundedLattice` requires every boundary penalty to be at most 32,767. The boundary compiler accepts 65,535. Verification checks the section shape, and source comparison regenerates the same out-of-range value.

A dictionary can consequently pass both verification commands while lying outside the established arithmetic and optimality proof domain.

**Evidence.** I copied the small dictionary fixture and changed its applicable rule to:

```text
SUFFIX 名詞,一般, 65535
```

```sh
timeout 22 "$d/dict" build "$d/dict-src" "$d/penalty.dict"
timeout 22 "$d/dict" verify "$d/penalty.dict"
timeout 22 "$d/dict" check-source "$d/dict-src" "$d/penalty.dict"
```

All succeeded. The serialized penalties were:

```text
(0, 0, 0, 65535, 3000, 0, 0, 500)
```

The frozen dictionary's maximum is 9,000. I found no current-data violation and did not observe arithmetic overflow.

**Fix.** Enforce the existing 32,767 bound during boundary compilation and independently during binary verification. Preserve the Lean bound and its proofs.

**Regression.** Accept 32,767 and reject 32,768 and 65,535. Include a binary-only corruption test that bypasses the source compiler.

## LE9: Truncated model logits pass parity

**Kind:** bug · **Severity:** medium · **Reproduced:** yes

**Files:** `scripts/parity.py:135–155,162–172,196,338–341,381–406`, `tests/test_parity.py`.

`load_eval_bin` accepts a short final logits read when the byte count is a multiple of four. The comparator uses `zip`, silently comparing only the available values.

A truncated candidate or reference can pass parity even with a complete prompt count.

**Evidence.**

```sh
timeout 22 python -B "$d/parity_probe.py"
```

The reference has 200 complete records. The candidate retains the last record's header, tokens and argmax, with varying numbers of logits.

```text
last logits=0    prompts=200 tok_mis=0 argmax_mis=0 non_fin=0 max_diff=0 [PASS]
last logits=1    prompts=200 tok_mis=0 argmax_mis=0 non_fin=0 max_diff=0 [PASS]
last logits=6000 prompts=200 tok_mis=0 argmax_mis=0 non_fin=0 max_diff=0 [PASS]
```

The first case compares none of the final prompt's 6,000 logits.

**Fix.** Require exact header, token and logits lengths before accepting each record. Validate token counts and argmax ranges, enforce the expected corpus size independently for both inputs and reject unequal vector lengths before numerical comparison. Preserve the existing finite-value and tolerance checks.

**Regression.** Truncate reference and candidate independently at every field boundary, including zero and one remaining logits. Also reject two equally truncated record sets.

## LE10: The classic-after-Space witness succeeds without Space

**Kind:** bug · **Severity:** medium · **Reproduced:** yes

**Files:** `specs/compose_spec.qnt:47–54,84–110,365–395,985–994`, `coverage/map.json:73–80`, `design-docs/design.md:339–340`.

The required witness is supposed to demonstrate a classic conversion using a model result that arrived after Space. Its flag tests the current mode and application result. It does not require a preceding Space transition or a corresponding request.

**Evidence.** Restricting the simulator to scoring actions makes pressing Space impossible.

```sh
timeout 22 quint run specs/compose_spec.qnt \
  --main compose_spec --backend typescript \
  --step do_scores --invariant classic_after_space_witness \
  --max-steps 1 --max-samples 200 --seed 42 --verbosity 2
```

```text
State 0: Init(5), mode=Mode_Convert, held=true, gen=1
State 1: Scores({ again: false, gen: 1, ok: true })
         saw_classic_after_space=true
[violation] Found an issue
classic_after_space_witness
```

This is a genuine violation of the witness predicate. Improving child-process classification in I3 will still accept it.

**Fix.** Preserve the useful seeded boundary states for invariant checking. Add separate history variables for observed issuance, generation-matched Space and subsequent result application. Require the relevant order from an ordinary initial state for the reachability witness. Apply the same provenance discipline to the round-two failure witness.

This strengthens the Quint specification without changing `core/compose`. Recheck the existing invariants, extraction, generated replay decoder, witnesses and branch coverage.

**Regression.** The scoring-only command above must become unable to reach the witness. A deterministic trace containing typing, an issued request, Space and a matching successful result must reach it.

## LE11: Model-request latency counts rows and loses second-round deadlines

**Kind:** bug · **Severity:** medium · **Reproduced:** yes

**Files:** `engine/model_rank.odin:216–249,286`, `cmd/konbu-eval/context.odin:318–336,445–463,1145–1158,1199–1200,1309–1313`, `design-docs/measurements.md:168–172`.

Evaluation appends one total reranking duration per row. That interval includes continuation search and potentially a second model call. It is reported as a model-request duration.

A dispatched second round returning `.Deadline` also disappears from the reported deadline and dropped-time counts. The latter records insufficient budget before dispatch.

**Evidence.**

```sh
timeout 22 "$d/probe" modes
```

For `はしをわたる`, round one succeeds and requests continuation. Round two returns `.Deadline`.

```text
calls 2 timings 1 round2 ran 1 dropped_time 0 deadline 0
```

The published measurement itself identifies the unit discrepancy:

- 307 Mozc rows and 230 context rows produce 537 recorded durations.
- 53 and 14 second rounds add 67 scoring calls.
- Those rows therefore account for **604 scoring calls**, assuming the reported first rounds ran.

The published percentiles describe whole reranking operations. They do not establish the distribution of individual scoring requests.

**Fix.** Record each dispatched adapter call with its duration, round and status. Retain whole-operation latency as a separate metric with its existing gate. Apply the design request thresholds to actual request durations. Report pre-dispatch budget exhaustion separately from dispatched deadlines and failures.

**Regression.** Cover a successful single round, two successful rounds, dispatched deadline, dispatched failure and insufficient continuation budget. Assert the exact sample and outcome counts.

## LE12: Malformed evaluation rows silently shrink the denominator

**Kind:** bug · **Severity:** medium · **Reproduced:** yes

**Files:** `cmd/konbu-eval/main.odin:45–80,343–360,400–418`, `cmd/konbu-eval/typing.odin:61–90,916–925`, `eval/README.md:7–15`.

The basic TSV loaders skip malformed lines. The dictionary evaluator accepts empty sets and can publish a perfect result for a drastically shortened corpus.

**Evidence.** The fixture contains `あ<TAB>あ` followed by a missing-tab line in `mozc.tsv`. Each auxiliary set contains only `broken`.

```sh
timeout 22 "$d/probe" dict --eval-dir "$d/drop" --out "$d/badset.json"
```

The command returned success.

```text
mozc   1/1  100.00%
names  0/0
mixed  0/0
short  0/0
```

Only one prefix was checked. Repeating the remaining input for the key benchmark still provides the requested key count.

**Fix.** Reject malformed non-comment rows with filename and line number. Require nonempty sets and enforce canonical corpus counts for release evaluation. Keep any deliberately small experimental dataset mode explicit and distinguish its reports from release evidence.

**Regression.** Remove a tab from a valid row, truncate each corpus independently and supply an empty auxiliary set. Each canonical invocation must fail before publishing passing gates.

## LE13: Unchanged text is counted as changed when segments merge

**Kind:** bug · **Severity:** low · **Reproduced:** yes

**Files:** `cmd/konbu-eval/typing.odin:255–279,508–514`, `cmd/konbu-eval/context.odin:917–947`, `design-docs/design.md:838`.

The stability metric measures displayed characters. Its matcher requires every earlier segment boundary to survive in the final segmentation.

A merge of two unchanged earlier segments can therefore count both characters as changed. A partial surface change can also charge the entire segment.

I4's requirement to preserve old counts needs an additional correctness oracle for these cases.

**Evidence.** Capture adjacent non-final segments `[あ][い]`, followed by an unrelated final segment. Later merge the first two into `[あい]`, preserving all visible text.

```sh
timeout 22 "$d/faultprobe" modes
```

```text
snapshot あ final あい unchanged? false
snapshot い final あい unchanged? false
```

The existing calculation adds two changed characters. The displayed text changed by zero characters.

**Fix.** Compare concatenated surfaces over consecutive spans aligned at common reading boundaries, including committed prefixes. Count changed displayed runes independently of segmentation and report boundary changes separately if useful.

**Regression.** Require zero changes for identical merges and splits, and one for a single-character substitution. Preserve the existing corpus figures as comparison evidence and investigate any differences against a recorded display trace.

## LE14: The correction sweep repeats candidate preparation and scoring 15 times

**Kind:** performance · **Severity:** low · **Reproduced:** yes, by work count

**Files:** `cmd/konbu-eval/check.odin:621–675`, `correct/recovery.odin:809,904`, `correct/correct.odin:374–419,655–656`.

Fifteen sweep points use identical candidate-generation settings. Their differing dictionary weights, margins and gain thresholds act after model scoring. Each point nevertheless runs the entire correction pipeline again.

**Evidence.**

```sh
timeout 22 python -B "$d/sweep_count.py"
```

```text
Counter({'false': 15, 'true': 1}) [59, 49]
runs 1728 row/settings groups 216
```

There are 108 tuning rows and 16 points. Only two distinct preparation settings occur. Consequently **1,512 of 1,728 row-pipeline executions** repeat a preparation configuration.

This is a count of repeated work, without a claimed wall-clock speedup.

**Fix.** Group points by all candidate-generation and model-input settings. Prepare and score each row once per group, then replay the raw quantized scores through the existing ranking, thresholds and finding-selection logic. Keep the final evaluation independent and invalidate all dependent points on incomplete scoring.

**Regression.** Compare every original and grouped sweep cell with a deterministic adapter. Require identical counts and findings, unchanged tuning/test isolation, and 216 row preparations for the current sweep.

## Checked and right

- **Core inventory.** Independent recursive enumeration found eight packages and 59 procedures. All 59 names match `coverage/map.json`, with no missing or stale entry.
- **Evaluation corpus structure.** The focused offline validators passed. Context has 230 cases in 115 pairs, including 70 right-context cases. Correct text has 120 rows and 4,268 characters. The planted corpus has 100 rows and 134 errors. The expected tuning/test splits agree.
- **Existing parity checks.** All five focused parity unit tests passed, including the non-finite-value cases.
- **Lattice proof scope.** The lower-bound theorem states its qualification correctly. The missing step is establishing equality for the selected candidate in the shell.
- **Frozen dictionary.** Its maximum observed boundary penalty is within the Lean bound.
- **Typing sample.** The focused dictionary typing run retained 50/50 exact outputs and 287/7,026 changed characters. I did not establish that LE13 changes those published counts.
- **Replay structure.** The composition and request replay runners compare their principal state and result fields. I found no independently demonstrated field omission in those comparisons.

All proposed fixes preserve the existing core extraction boundary, theorems, invariants, tests, thresholds and coverage requirements. LE10 strengthens the specification and its reachability evidence. None requires replacing an extracted algorithm.

## Not checked

- I did not run the complete test suite, full mutation coverage, full Apalache verification, full Lean rebuild or complete native replay campaign.
- I did not independently reproduce the production Metal accuracy, latency, memory or energy measurements. The deterministic adapters demonstrate evaluator behavior.
- I did not audit every generated proof step or every extracted statement independently. The proof review concentrated on theorem strength, caller obligations and the evidence machinery.
- I did not install or register the input method, access personal typing data, change input sources or use the network.
- The scratch experiments remain exclusively under `.raven/review/bugs-evidence`. No background process was left running.
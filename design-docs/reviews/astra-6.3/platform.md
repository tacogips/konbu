# Astra review: platform

**Verdict.** The platform architecture is sound. Keep the guarded Objective-C boundary, session-ID ownership, persistent panel renderer, shared Odin flags and independent verification of extracted code. The dictionary path is already fast. The largest opportunities are in verification time, and the most important correctness issue is a failed client insertion that can lose composition text.

I found seven issues. I made no project changes. All experiments and generated binaries were confined to `.raven/review/platform`.

### Measurement conditions

The machine was heavily loaded throughout. Comparisons below used alternating A/B/A/B runs. Load figures are the one-minute averages at the start of each run. These measurements support comparisons under contention, not certification of the design's low-load targets.

| Workload | Existing | Alternative | Start loads, in run order |
|---|---:|---:|---|
| Quint witnesses and fault probes | 174.12 / 137.75 s | 77.03 / 83.77 s | 16.37, 46.51, 45.23, 35.58 |
| Package dependency checks | 10.72 / 7.90 s | 3.40 / 3.45 s | 18.63, 17.15, 17.15, 18.24 |
| Dictionary and typing evaluation, including evaluator builds | 20.35 / 16.89 s | 10.86 / 11.68 s | 47.19, 43.99, 45.11, 41.86 |

The S05 merge recorded `mise run test` at **244.07 s** and `mise run coverage` at **568.92 s** ([progress record](impl-plans/progress/S05-input-method.md#L59)). Full command times in this frozen checkout were **not measured**. The reasons are listed under Not checked. The component measurements above must not be added together as an end-to-end prediction.

For every proposal, retain design §§3.1 and 15, all existing tests, assertions, thresholds and proof obligations. The current reference is 59/59 core procedures mapped with no exemptions, 71/71 mapped items passing, 59/59 obligations covered, 169/170 mutants killed with a kill for every procedure, 21/21 model actions and 150/152 branches reached. P2–P7 require no changes to extracted core code or its proofs.

## P1: Failed client insertion can discard confirmed text

**Kind** bug · **Value** high · **Effort** M · **Risk** high, because recovery can also duplicate text

**Files** [imk/session_host.odin:285–315](imk/session_host.odin#L285), [343–369](imk/session_host.odin#L343), [494–516](imk/session_host.odin#L494), [engine/session_keys.odin:694–710](engine/session_keys.odin#L694), [739–752](engine/session_keys.odin#L739), [imk/client_call.m:158–184](imk/client_call.m#L158), [imk/fake_client.odin:429–455](imk/fake_client.odin#L429).

**Evidence.** I reproduced this through the actual session host, engine, dictionary and fake client in a headless `-o:none` build.

| Sequence | Normal client | `throw_on_insert = true` |
|---|---|---|
| Type `あ` | Marked `あ` | Marked `あ` |
| Enter | Committed `あ` | Still marked `あ`, engine empty, undo available |
| Type `い` | `あい` | **`い`** |

All three events returned handled in both runs. The engine clears the composition before applying the insertion. Both insertion paths discard the client's failure result. The next marked-text update replaces the uncommitted `あ`.

This violates design §§2 and 14. The existing exception guard prevents a crash but does not preserve the composition in this case.

**Change.** Give client-effect application an explicit success, failure or indeterminate result. Stage commit finalization so failed insertion cannot clear the recoverable composition, publish undo or allow a subsequent marked-text update to overwrite it. Use the same path for Enter, explicit commit, mode switches, focus loss and prefix commits.

Keep the recoverable text in session-owned storage. `Step_Output` borrows mutable engine buffers, so retaining it across keys is unsafe. Distinguish a failure before mutation from an exception after mutation using guarded client state where permitted. Never blindly retry an ambiguous insertion or write into a different or secure client.

Any new decision about pending or acknowledged commits belongs in `core/compose`. Re-extract it, extend the Quint model and independent accounting, preserve `no_text_lost`, `no_fault` and the existing invariants, and update the coverage map, witnesses and replay.

**Prove it.** Add fake-client regressions to `imk/controller_darwin_test.odin`. Run `python -B tests/test_imk_client.py`, `mise run test` and `mise run coverage`. Require `あい` exactly once after a transient failure, no undo before acknowledgement, zero lost or duplicated characters across pre- and post-mutation exceptions, and all existing scenarios passing.

The reproducer is in `.raven/review/platform/client/client.odin`.

## P2: Run independent Quint witnesses and fault probes concurrently

**Kind** performance · **Value** high · **Effort** S · **Risk** low with bounded concurrency

**Files** [scripts/coverage.py:374–440](scripts/coverage.py#L374), [825–920](scripts/coverage.py#L825), [coverage/map.json:39–105](coverage/map.json#L39).

**Evidence.** Every coverage run serially executes ten witness simulations and 21 fault probes. The latter also perform 21 separate extractions. These steps run even with a completely warm mutant cache.

I ran all 31 jobs with the configured specifications, seeds, simulation settings, installed Rust evaluator and a scratch-built IR worker. Every simulation produced an actual invariant violation as expected.

Three workers reduced mean elapsed time from **155.94 to 80.40 seconds**, a **48% reduction**. Both paired comparisons improved. This excludes typechecking, Apalache, native replay and mutants.

The serial component alone consumes most of the three-minute unchanged-coverage budget in [slices.json:43](impl-plans/slices.json#L43).

**Change.** Keep typechecking and Apalache verification serialized. Collect the independent witness and probe jobs after those checks, then execute them with a bounded three-worker pool. Each probe already has a distinct package/procedure directory. Return structured results and aggregate counts and diagnostics in deterministic order on the coordinator.

Keep replay separate because it shares the instrumented source tree. Preserve every seed, depth, timeout, sample count and witness. Require positive evidence of invariant violation so infrastructure failures cannot become successful probes.

**Prove it.** Alternate one and three workers using `zsh .raven/review/platform/quint.sh`, then instrument steps 5c–5d of `mise run coverage`. Require at least **25% less elapsed time**, ten reached witnesses and 21 caught injected faults. Run coverage twice and `mise run coverage:full`. Every verification step and existing coverage result must remain intact.

## P3: Uncached negative tests destroy the reusable mutant cache

**Kind** performance · **Value** high · **Effort** S · **Risk** low

**Files** [tests/coverage_negative.py:35–53](tests/coverage_negative.py#L35), [135–143](tests/coverage_negative.py#L135), [235–253](tests/coverage_negative.py#L235), [444–479](tests/coverage_negative.py#L444), [scripts/coverage.py:1072–1101](scripts/coverage.py#L1072), [1120–1165](scripts/coverage.py#L1120), [mise.toml:190](mise.toml#L190).

**Evidence.** The 21 negative-suite tests make 22 coverage invocations against one shared mutant-cache file. Cases 05, 19 and 20 request `--no-cache`. Coverage consequently starts with an empty cache and still writes that cache over the shared file at completion.

The final case uses modified UTF-8 Quint source. Its cache lacks both original baselines.

I counted the available mutation sites with `odin_scan mutants`.

| Fixture procedure | Sites | Initial candidate jobs |
|---|---:|---:|
| `tiny.inc` | 9 | 3 |
| `tiny.double_val` | 7 | 3 |
| `qmini.bump` | 7 | 3 |
| `qmini.reset` | 2 | 2 |

That forces **at least 11 fresh baseline mutant jobs** on the next unchanged test run. Case 05 also discards the baseline before case 07, which repeats six initial Lean jobs despite unchanged source and proof hashes. Additional invalid-candidate retries are possible. Wall time saved was **not measured**.

**Change.** In `run_cov`, give forced-uncached cases their own `work / "mutant_cache.json"`. Keep the existing shared cache for ordinary fixture runs. Leave production `--no-cache` behavior unchanged.

The three regression cases must continue performing fresh mutations. Freshness checks, proof compilation, theorem inspection, witnesses, fault probes and replay still execute on every invocation.

**Prove it.** Run `python -B tests/coverage_negative.py` twice, recording `cached` from each report. Require **21/21 tests passing both times**, zero fresh baseline mutant jobs on the second run, and fresh jobs in all three forced-uncached cases. Case 07 must still reject the stale extraction. Changing a fixture proof or source must invalidate its affected cache entries.

## P4: The evaluator accepts footprint values above the specified gates

**Kind** bug · **Value** medium · **Effort** S · **Risk** low

**Files** [design-docs/design.md:11](design-docs/design.md#L11), [851–855](design-docs/design.md#L851), [cmd/konbu-eval/main.odin:389–412](cmd/konbu-eval/main.odin#L389), [context.odin:1157–1161](cmd/konbu-eval/context.odin#L1157), [1202–1207](cmd/konbu-eval/context.odin#L1202), [metrics_darwin.odin:27–41](cmd/konbu-eval/metrics_darwin.odin#L27).

**Evidence.** The design explicitly defines MB as 1,000,000 bytes. Both evaluation paths divide by 1,048,576 and label the result MB. Both also accept an unavailable measurement through `!metrics.ok || ...`.

| Gate | Specified limit | Currently accepted limit | Excess |
|---|---:|---:|---:|
| Dictionary | 60,000,000 B | 62,914,560 B | 2,914,560 B |
| Default model | 160,000,000 B | 167,772,160 B | 7,772,160 B |

My dictionary run reported 3,260,944 footprint bytes as 3.11 MB and 57,688,064 RSS bytes as 55.02 MB. The design units give **3.26 MB and 57.69 MB**. This particular run still passes.

**Change.** Centralize footprint evaluation in one package-private helper. Compare integer bytes against the exact decimal limits, including the 40 MB and 110 MB targets. Convert to decimal MB only for display. On Darwin, an unavailable measurement must be reported as unavailable and cannot satisfy the gate. Preserve the raw byte fields.

**Prove it.** Add evaluator unit tests and include that package in `mise run test`. Exercise each of the four boundaries exactly and one byte above, plus failed measurement. Require all four exact boundaries to pass their respective comparisons, all four excesses to fail, and **zero successful footprint gates with unavailable Darwin metrics**.

## P5: Build the evaluator once per evaluation task graph

**Kind** performance · **Value** medium · **Effort** S · **Risk** low

**Files** [mise.toml:78–112](mise.toml#L78), [scripts/odin_flags.py:20–24](scripts/odin_flags.py#L20).

**Evidence.** `eval:dict`, `eval:typing` and `eval:context` independently issue the same release compilation to the same output path. Running all three can compile the evaluator three times. Concurrent invocation can also give multiple writers ownership of that binary.

Using the staged dictionary and canonical release flags, I alternated two builds and one build across dictionary-plus-typing evaluation. Mean elapsed time fell from **18.62 to 11.27 seconds**, saving **7.35 seconds**. Dictionary result sets and the entire typing report matched. This excludes dictionary construction and mise startup.

**Change.** Introduce a shared `build:eval` prerequisite. Build once per task graph with the existing release flags, publish the completed binary atomically, and let each evaluator command retain its own input dependencies, execution, report and assertions.

Keep the dictionary's double-build determinism check, source parity check and all model verification. Do not cache evaluation scores.

**Prove it.** The isolated comparison is `zsh .raven/review/platform/evalpair.sh`. In the implementation checkout, run `mise run eval:dict ::: eval:typing` and count compiler invocations. Require **one evaluator build**, 218/307 dictionary top-1 hits on the current data, 50/50 typing matches, and all 100,000 fuzz keys passing.

## P6: The package-boundary matrix is expensive to extend and execute

**Kind** maintainability · **Value** medium · **Effort** M · **Risk** low if the generated checks are compared before adoption

**Files** [mise.toml:130–190](mise.toml#L130), [298–363](mise.toml#L298), [366–524](mise.toml#L366), [deps.py:80–145](.agents/skills/odin-package-design/scripts/deps.py#L80).

**Evidence.** The package task contains 29 separate compiler dependency inspections, 213 explicit forbidden dependencies, 53 required dependencies and 48 test-directory exclusions.

Eight isolated core packages account for 56 explicitly named sibling prohibitions. Adding a ninth requires editing all eight existing rows, adding its own row and separately maintaining safety and test lists. Forgetting one edit leaves an asymmetric boundary.

I replayed the 29 dependency inspections with scratch-local output and matching compiler flags. Three workers reduced mean time from **9.31 to 3.43 seconds**, with identical output for every package.

**Change.** Maintain one small package inventory containing package type, required dependencies, permitted exceptions and test treatment. Derive the complete core sibling prohibition set from the discovered core directories. Fail on unclassified packages.

Continue using the existing compiler-backed dependency checker. Execute its independent inspections in a bounded pool after preparation and print results in inventory order. Keep sanitizer builds and tests with shared binary paths serialized.

**Prove it.** Compare the generated assertion records with the current matrix before removing the handwritten rows. Require **29 identical dependency closures, all 56 sibling prohibitions, and zero removed assertions**. Add a fixture with a forbidden sibling import and require rejection. Run `mise run verify:packages`, `mise run verify:safety` and `mise run test`. Target under five seconds for the isolated dependency inspections at comparable load.

## P7: Typing stability has three implementations of the same accounting rule

**Kind** maintainability · **Value** medium · **Effort** M · **Risk** medium because this determines a release metric

**Files** [cmd/konbu-eval/typing.odin:254–281](cmd/konbu-eval/typing.odin#L254), [310–458](cmd/konbu-eval/typing.odin#L310), [501–516](cmd/konbu-eval/typing.odin#L501), [context.odin:604–617](cmd/konbu-eval/context.odin#L604), [790–858](cmd/konbu-eval/context.odin#L790), [889–948](cmd/konbu-eval/context.odin#L889).

**Evidence.** The dictionary evaluator duplicates its sampling block for JIS and roman input. The model evaluator separately implements the snapshot types, pre-key capture, commit reconstruction, owned surface copies, absolute offsets and contiguous final-segment comparison.

A change to prefix trimming, segment splitting or pending-consonant sampling must be reconciled across three paths. A missed edit changes the denominator or numerator of the stability metric and makes dictionary and model results difficult to compare.

**Change.** Extract one package-private stability tracker that owns pre-key segments, committed segments and sampled surfaces. Give it explicit operations for capture, commit recording, sampling, final comparison and cleanup.

Keep the independent reading oracle, model-only flicker history and model observation timing separate. In particular, retain the existing sampling point after model scoring and the exclusion of pending-consonant repetitions.

**Prove it.** Add cases for split and merged segments, prefix commits, pending input and final Enter. Run `mise run eval:typing` and `mise run eval:context` against identical inputs. Preserve **287/7,026** changed characters for `typing.tsv` and **626/4,008** for the informational Mozc live run. Require zero differences in both counts on a fixed model-response trace and no new allocator failures.

## Looked at and fine

- **Dictionary performance.** The release evaluator opened the dictionary in 0.619 ms. Across 1,206 timed incremental prefixes, p50 was 0.0152 ms, p95 0.0575 ms and p99 0.2520 ms. Load was 47.26/32.35/23.68. All 2,890 prefix comparisons across the four datasets agreed. The timed subset covers the first 135 Mozc rows, so these are engine measurements only.
- **Typing and independent checks.** All 323 romaji rules passed, all 50 typing rows matched across 1,888 keys, and the 100,000-key fuzz run passed. The independent reading and protected-span checks are worth retaining.
- **IMK ownership.** Keep session-ID lookup after teardown, main-thread ownership, the guarded Objective-C calls and the single guarded document-selection entry point. The ordinary composition path avoids repeated surrounding-text reads while marked text exists.
- **Panel and Gekko changes.** Persistent painter ownership, bounded candidate rows, scrolling, overlay cleanup and the lazy image-data copy are sensible. [Existing measurements](design-docs/measurements.md#L114) give 34.02 ms for the first hidden 2× overlay draw and 1.06 ms for repeated p95. I found insufficient evidence to justify a renderer redesign.
- **Safety and test structure.** The 28 strict compiler checks took 1.91–2.02 seconds serially in isolation. Their individual cost is small. Keep the memory checks, separate ASan and TSan runs, Objective-C exception coverage, source-parity checks and deterministic dictionary builds.
- **Python tests.** The existing evaluator-context, mocked fetch and parity suites passed locally, five tests each.

## Not checked

- **Full `mise run test` and `mise run coverage` elapsed time — not measured.** Both task graphs can initialize a Git submodule and install Raven executables into `bin/`. Several subordinate tasks also have fixed output paths outside the permitted review directory. See [mise.toml:269–296](mise.toml#L269) and [scripts/raven-setup.py:28–48](scripts/raven-setup.py#L28). I used isolated component experiments instead. The historical merge timings do not establish a warm-cache result for this checkout.
- Full Apalache verification, complete native replay, all production mutants and the full negative suite were not rerun. P2 measures only the witness and fault-probe portion. P3 is a counted-work finding.
- Live IMKServer operation, input-source registration, real application replacement behavior, visible panels, multiple displays and actual window compositing were not exercised.
- Real-model request latency, GPU utilization, model memory and blocked-adapter controller latency were not measured. I excluded unfinished integration assigned to later slices from the findings.
- No low-load performance certification was possible. The machine stayed well above the design's load-average threshold of two.
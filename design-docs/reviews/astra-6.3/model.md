# Astra review: model

The two engines have a good production boundary. Keep the small `model.Adapter` interface, the resident worker, the specialised inference implementations, the CPU references, and the single-command-buffer Metal paths. The recorded backend decisions are convincing.

The biggest opportunities are faster RWKV verification, more representative backend measurements, and making a third adapter cheaper to introduce. I also found two places where the implementation can silently lose evidence or a result.

I made no changes to project files. All experiments and their results are under `.raven/review/model/`, using the checked-in weights, dictionary and `scripts/odin_flags.py release` flags with bounds checks enabled. No downloads or installation were performed.

## M1: Metal benchmarks and parity can silently measure the CPU

**Kind** bug · **Value** high · **Effort** S · **Risk** low

**Files**

- `cmd/konbu-model/bench.odin:160–193,255–287,519–577`
- `cmd/konbu-model/main.odin:989–1071,1115–1120`
- `model/zenz/metal/metal_darwin.odin:447–521,675–689`
- `model/rwkv/metal/metal_darwin.odin:453–525,683–697`
- `model/zenz/metal/encode_darwin.odin:415–422`
- `model/rwkv/metal/encode_darwin.odin:492–499`

**Evidence.** Both Metal adapters intentionally return a working CPU handle when device or pipeline creation fails. Both raw-token forwarding procedures honour that fallback.

The benchmark labels the result using the requested backend without checking `ad.info(h).backend`. Likewise, `parity-eval --backend metal` can produce a complete CPU result file. This affects both fresh and reused runs of 200 prompts per model.

Consequently, a future shader compilation failure could produce apparently successful Metal parity and a misleading backend comparison. The separate conformance command already performs the necessary backend check at `main.odin:651–664,844–856`.

The recorded measurements show actual GPU submissions, so I see no reason to discard those results.

**Proposed change.** Add a CLI-local checked-open helper. After every benchmark or parity open, compare the actual backend with the requested one. Close the handle and fail with a diagnostic on mismatch. Validate both keep-awake variants against `"metal"`. Keep the current automatic fallback in the product.

**Verification.** Extend `cmd/konbu-model` tests with the existing missing-device and failed-pipeline simulation options. Run `mise run test`, `mise run model:parity all` and `mise run model:bench all`.

Expect four simulated failure combinations across the two engines to be rejected by measurement mode, zero successful reports labelled Metal after fallback, and unchanged product fallback tests.

## M2: RWKV plain matrix multiplication makes verification unnecessarily expensive

**Kind** performance · **Value** high · **Effort** M · **Risk** medium, principally floating-point agreement

**Files**

- `model/rwkv/matmul.odin:13–29,52–77`
- `model/rwkv/engine.odin:416–459,532–551,780`
- `cmd/konbu-model/bench.odin:255–406`
- `scripts/parity.py:374–379`

**Evidence.** `linear_f16_plain` traverses the same weight matrix separately for every input row and widens each half value inside the scalar dot product.

I compared the current implementation with an isolated Odin SIMD experiment that processes four input rows together, reusing each converted four-element weight vector. It preserves the existing four accumulator lanes and final addition order.

| Measurement | Current median | Experiment median | Improvement |
|---|---:|---:|---:|
| FFN matrix, 56 × 768 by 3,072 × 768, 24 alternating pairs | 37.86 ms | 9.90 ms | 3.82× |
| Whole first 16-candidate benchmark request, 10 alternating pairs | 4,173.92 ms | 1,344.09 ms | 3.11× |

All 24 matrix comparisons had zero differing output bits. All ten whole-request comparisons returned exactly equal `Score` arrays. Every experimental run was faster than its paired baseline.

Load averages were `13.21 15.67 16.70` for the matrix experiment and `29.58 19.63 18.11` to `38.01 23.36 19.57` for the whole requests. Absolute times are noisy.

The benchmark alone executes 110 plain RWKV requests. Parity executes another 400 raw-token evaluations. This is a developer-time improvement. The selected Metal backend and Accelerate fallback would be unaffected.

**Proposed change.** Specialise the plain multiplication for four-row tiles, loading four `f16` weights once, widening to `#simd[4]f32`, and accumulating against four input rows. Retain the scalar implementation for tails, unusual dimensions and an independent numerical test oracle. Keep the same reduction order and avoid enabling relaxed floating-point flags.

The experimental implementation and comparison drivers are in `.raven/review/model/{linear.odin,alt/matmul.odin,pair/}`.

**Verification.** Run `.raven/review/model/compare`, `mise run model:parity all`, `mise run model:conformance all` and `mise run model:bench nagamochi-v1-stage2`.

Expect at least a 2× paired median improvement on the plain whole-request experiment, zero score differences, all 200 parity prompts passing in both cache modes, and every existing tolerance unchanged. Recheck the full benchmark before adopting the optimisation.

## M3: The backend decision workload misses much of the real candidate-trie depth

**Kind** performance · **Value** high · **Effort** M · **Risk** low

**Files**

- `cmd/konbu-model/bench.odin:78–149,289–377,519–545`
- `model/rwkv/metal/encode_darwin.odin:387–420`
- `model/zenz/engine.odin:675–745`
- `cmd/konbu-eval/context.odin:859–888`

**Evidence.** The benchmark varies the reading while retaining one fixed list of completed candidate surfaces throughout each burst. Its 27 requests therefore exercise just four candidate tries.

I replayed all 50 sentences in `eval/typing.tsv` through the real dictionary, live session and zenz Accelerate scoring, then constructed the RWKV tries from those same requests. This produced 1,000 first-round requests. The comparison below restricts them to 16 candidates and the benchmark's 7–62 prompt-token range.

| Work per request | Existing benchmark | Typing replay |
|---|---:|---:|
| Requests | 27 | 964 |
| Trie depth p50 | 7 | 10 |
| Trie depth p95 | 9 | 24 |
| Maximum depth | 9 | 33 |
| Trie nodes p95 | 55 | 91 |
| Requests deeper than 9 | 0 | 491 |

RWKV encodes one WKV dispatch per depth per layer. The p95 depth therefore corresponds to **108 versus 288 WKV dispatches** across twelve layers, still inside one command buffer. Zenz's CPU fallback also runs a complete layer stack per depth.

Load averaged `16.83 16.51 17.03` at the start and `15.94 16.34 16.96` at the end. These are work counts. The effect on GPU latency was not measured.

**Proposed change.** Retain the existing workload as a stable comparison. Add a deterministic workload generated from the checked-in typing sentences using actual round-one candidate surfaces, with examples spanning the measured depth distribution. Record prompt tokens, evaluated prompt rows, trie nodes and depth alongside latency.

Run backend variants in alternating order across repetitions to reduce shared-machine bias. Preserve the design 8.6 spacing, idle starts, energy comparison and 10%/20% decision rules. Record the new comparison before reconsidering either backend.

**Verification.** Run `python -IB .raven/review/model/summary.py` for the baseline and `mise run model:bench all` after implementation. Expect the original 27 requests to remain available, the additional workload to include depths of at least 24 and at least 91 trie nodes, and both models to report the same workload distribution.

## M4: A third adapter requires changes throughout the measurement CLI

**Kind** maintainability · **Value** high · **Effort** M · **Risk** medium

**Files**

- `cmd/konbu-model/main.odin:203–257,336–432,518–932,989–1120,1173–1206`
- `cmd/konbu-model/bench.odin:160–213,245–296,474–510`
- `models/models.json:1–82`
- `mise.toml:193–267`
- `scripts/parity.py:28–29,354–371,451–455`

**Evidence.** The production adapter interface successfully isolates inference. The CLI repeatedly reconstructs the family selection around that interface.

- Fetch has separate converter branches and represents the shared result as `zenz.Convert_Stats`, including a manual RWKV-to-zenz conversion.
- Conformance has two separate backend orchestration implementations.
- Benchmark opening and four telemetry functions branch on `is_rwkv`.
- Parity manages separate CPU handles, Metal handles, tokenizer mappings and cleanup flags for each family.
- The manifest, three mise task lists and Python's `ALL_MODELS` independently enumerate supported models.

Several commands treat anything other than RWKV as zenz. A third family needs coordinated edits across these paths, including correct handling of opaque handles. The 1,264-line `main.odin` makes those ownership changes particularly difficult to review.

**Proposed change.** Introduce a small registry **inside `cmd/konbu-model`** keyed by adapter identifier. Give each family its own CLI file with converter, backend factories, tokenizer access, raw-token parity operations and Metal telemetry. Define a neutral conversion report and one owning parity session with explicit cleanup.

Keep conformance orchestration, benchmark statistics and command-line parsing independent of family selection. Reject unknown adapters explicitly. Derive the `all` model names from `models/models.json`. Keep reference-specific execution in the external parity tooling.

A third adapter should add a specialised engine, one CLI binding, manifest metadata, reference configuration and tests. It should require no changes to the worker, ranking engine, public adapter contract or benchmark statistics.

**Verification.** Run `mise run test`, `mise run verify:packages`, `mise run model:conformance all` and `mise run model:parity all`.

Expect two real manifest entries exercised, six real backend combinations, zero unknown-family fallthroughs, and a test-only third binding selectable without adding family branches to the shared benchmark or parity loop.

## M5: A completed worker request can lose its terminal notification on allocation failure

**Kind** bug · **Value** medium · **Effort** M · **Risk** medium, ownership and shutdown paths

**Files**

- `worker/job.odin:34–69,165–184,195–221`
- `worker/worker.odin:231–269,339–347,597–605,670–720`
- `core/request/request.odin:117–187`
- `specs/request_spec.qnt:399–402,430–437`

**Evidence.** The worker accepts and owns a job before reserving storage for its result. `make_result` subsequently allocates a `Result` at four delivery sites. Each failure path frees the job without informing the recipient.

For example, a failed allocation after `request.finish` can leave a held first round without its second-round terminal notification. The same issue exists for a waiting job cancelled by reload.

The Quint accounting can remain valid throughout. It verifies that the ticket ended in the slot protocol. The later native allocation and callback are outside that model.

**Proposed change.** Reserve the result storage when creating the job, before publication. Either allocate one owning envelope with a job and result, or allocate both up front and retain their existing cleanup semantics. A failed reservation should refuse publication. Once accepted, a job must be deliverable without another allocation.

Keep allocation and deallocation outside the mutex. Preserve synchronous reload cancellation, stale-result handling, shutdown ownership, and the main-queue callback lifetime.

**Verification.** Extend the existing failure-injecting allocator tests to cover the allocation immediately following acceptance, including normal completion, reload cancellation, failed opening and the third-failure waiting-job drop. Run `mise run test` and `mise run coverage`.

Expect zero lost terminal notifications for accepted, non-superseded jobs, zero double deliveries, zero leaks and zero sanitizer findings. No `core/request` change or Quint re-extraction is necessary.

## M6: RWKV writes recurrent state that no candidate will read

**Kind** performance · **Value** medium · **Effort** M · **Risk** medium, recurrence and sibling isolation

**Files**

- `model/rwkv/prompt.odin:278–321`
- `model/rwkv/engine.odin:493–525`
- `model/rwkv/layers.odin:218–258`
- `model/rwkv/metal/encode_darwin.odin:387–419,710–727`
- `model/rwkv/metal/shaders.metal:587–601,674–689`

**Evidence.** The Metal implementation suppresses state writes only for nodes at the globally deepest level. A shorter candidate ending on an earlier level still writes its entire recurrent state, even when it has no children.

The real configuration requires `12 layers × 12 heads × 64 × 64 × 4 bytes`, or **2,359,296 bytes per trie node** across the forward pass.

On the 1,000 first-round typing requests from M3:

- 43,696 nodes currently qualify for Metal state writes.
- 9,357 of those are childless.
- Removing those writes would eliminate **22.08 MB of logical stores per request**, approximately 21% of the current trie-state stores.
- The CPU path also copies the entire parent state before every node update, averaging **118.14 MB of copies per request**.

These are logical work counts. Physical memory traffic, GPU time and latency savings were not measured.

**Proposed change.** Mark nodes with children while constructing the trie. Pass that bit through `Trie_Step_Meta` and use it to guard the destination-state stores. Always compute the current token's output.

On CPU, separate immutable source state from destination state in `wkv_step_one`. Compute the updated row directly from the parent bank, storing it only for nodes with children. Keep the existing in-place prompt recurrence and ping-pong bank ownership.

Measure each implementation separately. Adopt only changes with a repeatable whole-request or energy benefit.

**Verification.** Run `mise run model:parity nagamochi-v1-stage2`, `mise run model:conformance nagamochi-v1-stage2` and alternating `mise run model:bench nagamochi-v1-stage2` comparisons.

On the captured replay, expect 34,339 state-producing nodes, zero parent-to-child bulk copies in the CPU trie, unchanged scores and divergence offsets, and one Metal command buffer per ordinary request.

## M7: Prompt preparation and candidate construction duplicate the same contract

**Kind** maintainability · **Value** medium · **Effort** M · **Risk** medium, token offsets and cache boundaries

**Files**

- `model/zenz/tokenizer.odin:7–312`
- `model/rwkv/prompt.odin:8–322`
- `model/zenz/engine.odin:589–656,682–704`
- `model/rwkv/engine.odin:353–367,686–738`
- `model/zenz/metal/encode_darwin.odin:533–601`
- `model/rwkv/metal/encode_darwin.odin:640–689`

**Evidence.** The two prompt implementations contain 157 consecutive identical non-comment lines after normalising the package name. Those lines implement private-use filtering, paragraph handling, sentence boundaries, space conversion, katakana conversion, candidate encoding and original byte offsets.

The prompt-budget loops are also nearly identical. RWKV additionally returns snapshot boundaries. Candidate trie construction repeats the same search and insertion algorithm, adding level slots for RWKV.

A change to context sanitisation or candidate offsets must be checked in both implementations and both CPU/Metal callers. The earlier halfwidth punctuation finding illustrates the cost of maintaining this rule independently.

There is also a shared failure-handling problem. Both trie builders record a new node index after an unchecked `append`. A failed growth can leave an index referring beyond the constructed trie.

**Proposed change.** Put the shared Japanese prompt encoding and byte-offset rules in a focused file in `model/bpe`, preserving design 8.5's existing shared-package boundary. Return token count and the two optional boundary offsets. Keep snapshot selection, attention, recurrent state and inference scheduling inside their respective engines.

Use one tested token-prefix construction operation with explicit failure reporting, or retain the two specialised builders and share their contract tests. Reserve sufficient node capacity before publishing indices and check all growth operations. Return `.Failed` on allocation failure.

**Verification.** Run `mise run test`, `mise run verify:packages`, `mise run model:parity all` and `mise run model:conformance all`.

Expect one implementation of prompt sanitisation, zero tokenizer mismatches on the existing vocabulary and OOV sets, zero invalid node indices under injected allocation failures, and unchanged fresh-versus-reused tolerances.

## Looked at and fine

- **Production adapter boundary.** `model/model.odin:26–57` exposes requests, scores and lifecycle operations without leaking model state, GPU objects or tokenizer representations. The worker can already host another family.
- **Worker locking.** Publication copies data before locking. Loading, inference, disposal and handoff occur outside the slot mutex. Keep this structure and the atomic cancellation flag.
- **Metal backend choice.** The existing measurements show 120 ms-spaced p95 of 7.75 ms for zenz Metal versus 22.38 ms for Accelerate, and 28.41 ms versus 152.22 ms for RWKV. Keep-awake failed its improvement threshold for both. Retain the choices pending representative remeasurement.
- **Mapped weights and reusable storage.** Keep the separate zenz precision sections, RWKV's bounded widening scratch, reusable pipelines and buffers, and the existing zero-copy mapping strategy.
- **BPE runtime.** The compiled table and character-local merge algorithm suit the current vocabulary. I found no evidence supporting a replacement tokenizer.
- **Specialised kernels.** The two Metal matrix kernels have 116 identical executable/source lines after removing comments and whitespace. Their dispatch helpers also match. Given design 8.5's explicit separation, I would keep the specialised implementations and use common numerical test cases before introducing a shared GPU package or runtime.
- **Formal assurance.** All proposed changes remain outside `core/`. Preserve the existing extracted request transitions, Quint invariants, Lean theorems, replay, mutation checks, coverage thresholds and evaluation gates.

## Not checked

- Fresh Metal execution, GPU energy, cold pipeline compilation and physical GPU memory traffic. Metal latency figures above come from the checked-in measurements.
- Complete reference parity, sanitizer suites, full coverage and end-to-end installation. The scratch optimisation has only the differential evidence reported in M2.
- Real InputMethodKit clients, model selection UI, range correction and final second-model evaluation covered by later slices.
- A new full build/test timing comparison. The measured developer-time finding concerns RWKV inference in verification commands, rather than compiler or proof execution.

The scratch measurements remain reproducible with `python -IB .raven/review/model/summary.py`. Load records are in `.raven/review/model/load.txt`.
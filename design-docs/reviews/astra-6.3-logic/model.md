# Astra review 2: model

**Verdict:** The inference engines agree closely on the requests I tested. The more consequential mistakes are at the boundaries between tokenization, scoring and result delivery. I reproduced six functional defects, including one that can switch off a healthy model.

I changed no project files. The [Odin probe](.raven/review/bugs-model/main.odin), [runner](.raven/review/bugs-model/run.zsh) and [CPU results](.raven/review/bugs-model/cpu.log) are under `.raven/review/bugs-model/`. The build uses `scripts/odin_flags.py base`, including `-o:none` and bounds checks.

The commands below run from the checkout root, with this abbreviation:

```sh
d=.raven/review/bugs-model
timeout 30s zsh "$d/run.zsh" build
```

All proposed repairs preserve the existing proofs, invariants, tests, thresholds, evaluation gates and coverage requirements.

## LM1: An oversized sentence can switch off a healthy model

**Kind:** bug · **Severity:** high · **Reproduced:** yes

**Files**

- `correct/correct.odin:307–334,430–440,470–475,618–674`
- `model/zenz/engine.odin:605–627`
- `model/rwkv/engine.odin:690–710`
- `worker/worker.odin:639–674`
- `core/request/request.odin:132–146`

**What the user sees**

A sentence can be counted as checked despite receiving no scores. Three such requests through the worker disable model ranking until reload. Conversely, some sentences that comfortably fit the model are skipped entirely.

**Steps and evidence**

I used the real dictionary and zenz weights. The probe constructs correction batches for repeated characters followed by `橋を渡る。`, then measures the actual prompt and longest candidate with the compiled tokenizer.

```sh
timeout 20s zsh "$d/run.zsh" budget
```

Selected output:

```text
㍻ 256 prompt+longest 153 146 299
Failed Check_Stats{parts_total = 1, parts_checked = 1,
parts_skipped_tokens = 0, ... batches_done = 0, batches_failed = 1, ...}
ticket 1 Status Failed 0 expired false
ticket 2 Status Failed 0 expired false
ticket 3 Status Failed 0 expired false
model Off normal rank accepted false
```

The opposite case:

```text
😀 256 no batch Check_Stats{parts_total = 1, parts_checked = 0,
parts_skipped_tokens = 1, ...}
😀 1024 prompt+longest 53 46 99
fits real model Done
```

The `1024` setting relaxes only the checker's preliminary estimate so the probe can inspect the batch. The actual adapter retains its 256-token limit.

The problem is the estimate. It gives ordinary BMP characters one token and non-BMP characters four. The actual tokenizer gives `㍻` two tokens and `😀` one. Seventy copies of the former exceed the budget. Forty copies of the latter fit easily.

As a control, seventy copies of `漢` produced a 228-token request and passed the preliminary check.

Design §§8.3 and 10.2 require an oversized sentence to be skipped and counted as unchecked. The adapter currently reports `.Failed`, which the worker correctly counts toward its three-failure rule.

The correction checker and worker were exercised together by the probe. The complete installed correction flow remains a later slice.

**Proposed fix**

Provide an exact token-budget operation backed by the adapter's compiled tokenizer. Run it before accepting a correction sentence for scoring, including the longest replacement, normalized reading and compulsory prompt markers. Apply the normal context-trimming rules.

Keep the adapter's existing oversized-input error contract for direct invalid calls, including conformance test 11. Prevent oversized requests from reaching the worker as ordinary scoring jobs.

If exact counting must happen on the worker, introduce a distinct non-failure outcome for an input that cannot fit. Account for it as unchecked in the correction driver. Preserve the three-failure transition for genuine model failures.

This is an additional requirement for I6's shared prompt implementation.

**Regression test**

Use the two examples above with the real tokenizer and a synthetic tokenizer with deliberately variable token widths. Verify the exact 255-, 256- and 257-token boundaries. Three oversized sentences must leave the model Ready and a subsequent valid rank request must succeed.

## LM2: Queued scores remain valid after supersession, expiry or model reload

**Kind:** bug · **Severity:** high · **Reproduced:** yes

**Files**

- `worker/worker.odin:317–347,538–546,639–711`
- `worker/dispatch_darwin.odin:22–49`
- `worker/job.odin:47–69,186–221`
- `core/request/request.odin:122–155`

**What the user sees**

A main-queue recipient can receive an obsolete conversion as a successful result. In particular, the recipient can receive scores from a model that has already been switched off, or a second-round result after its shared deadline.

I reproduced the incorrect callback status. The live controller integration is unfinished in this checkout, so I did not observe an actual marked-text change.

**Steps and evidence**

The probe uses the real zenz Accelerate adapter and the actual macOS main dispatch queue. Its handoff wrapper signals only after `dispatch_to_main_queue` has queued the result. The main thread deliberately delays draining that queue.

```sh
timeout 20s zsh "$d/run.zsh" queue
```

```text
latest 2
ticket 1 Scores Scores 2 expired false
ticket 2 Scores Scores 2 expired false
queued before deadline true
ticket 3 Scores Scores 2 expired true
reloaded 2 Off
ticket 4 Scores Scores 2 expired false
```

Three separate interleavings produce the problem:

1. Finish ticket 1, publish and finish ticket 2, then drain the queue.
2. Finish ticket 3 before its deadline, wait past the deadline, then drain.
3. Finish ticket 4, reload to `none`, wait for the worker to reach Off, then drain.

All four callbacks received two usable scores.

I checked the corresponding running-request transitions separately. Supersession and invalidation correctly produce `.Drop` before `finish`. The gap begins after `finish` and lasts until the callback consumes the result.

The current main-queue trampoline merely calls the saved callback. The returned result carries no model-configuration version. A generation check alone cannot distinguish a completed old-model request when the composition generation is unchanged.

**Proposed fix**

Add a final acceptance check at the main-thread delivery boundary. Record the configuration version in the accepted job, and retain the recipient's expected ticket, generation, round or batch.

Before exposing scores:

- Reject superseded or invalidated tickets.
- Convert results from an obsolete configuration to cancellation.
- Convert results past their absolute deadline to `.Deadline`.
- Clear the score count for every unsuccessful delivery.

Keep terminal notifications where the recipient needs to resolve a held first round. Retain the existing session lookup and generation checks.

Use main-thread-owned delivery state or a separately owned delivery record with a lifetime extending through queued callbacks. Avoid retaining a worker pointer after destruction.

I4's up-front result allocation fixes the earlier allocation problem. It does not close this delivery interval.

**Regression test**

Extend `worker/dispatch_darwin_test.odin` with the three controlled interleavings above. Add invalidation after enqueue, controller closure and shutdown with a queued result. Verify status, zero returned scores for rejected results, exactly-once cleanup and first-round fallback.

## LM3: An inference that finishes late can return Done

**Kind:** bug · **Severity:** medium · **Reproduced:** yes

**Files**

- `model/zenz/engine.odin:675–746`
- `model/zenz/metal/encode_darwin.odin:710–776`
- `model/rwkv/engine.odin:403–405,768–834`
- `model/rwkv/metal/encode_darwin.odin:806–880`
- `engine/model_rank.odin:181–196,244–250,325–329,400–405`
- `correct/correct.odin:918–920`

**What the user sees**

Synchronous ranking and correction can use a result that missed its deadline. Evaluation can consequently count a late conversion as a successful model revision. A late second round can also displace the first round.

The worker's post-score deadline check protects its own scoring path from this particular failure. Synchronous callers trust the adapter's status directly.

**Steps and evidence**

I ran both real Metal implementations, checking that their reported backend was `metal`.

```sh
timeout 30s zsh "$d/run.zsh" late
```

Selected output, with the requested deadline in milliseconds:

```text
zenz-hc4 -1 Deadline 12µs
zenz-hc4 1 Done 30.239958ms
zenz-hc4 2 Done 5.160084ms
zenz-hc4 10 Done 13.205292ms
rwkv7 -1 Deadline 1.75µs
rwkv7 1 Done 177.671709ms
rwkv7 5 Done 12.145125ms
rwkv7 10 Done 12.604333ms
```

Both recognize a deadline already in the past. Both miss expiry during GPU execution.

I also reproduced the CPU case deterministically with zenz's existing `on_trie_level` test hook, adding 60 ms after a completed level.

```sh
timeout 10s zsh "$d/run.zsh" cpu
```

```text
橋 limit 50ms Done 81.102209ms 1
橋を limit 50ms Deadline 65.691167ms 1
```

The one-token candidate has no next level at which to notice expiry. The longer candidate does.

The Metal paths check immediately before submitting the command buffer, wait for completion, assemble results and return `.Done` without checking again.

**Proposed fix**

Check cancellation and the absolute deadline again before returning successful scores from every real adapter. On Metal, complete the necessary cache bookkeeping after the command buffer finishes, then test the status before publishing scores. Preserve valid completed cache state or explicitly invalidate any state that cannot be reused.

Keep the worker's independent post-call check. Also enforce the shared deadline at synchronous ranking and correction acceptance, so a future adapter cannot reintroduce the problem.

**Regression test**

Use the existing CPU level hook to expire a deadline during the last level. Add a controlled completion hook to both Metal engines for expiry and cancellation after submission. Verify `.Deadline` or `.Cancelled`, continued handle usability, fresh-versus-reused agreement, and a late second round preserving round one.

## LM4: Requests during a model change inherit the previous model's deadline

**Kind:** bug · **Severity:** medium · **Reproduced:** yes

**Files**

- `worker/worker.odin:11–19,317–329,418–429,480–501,552–585`
- `model/zenz/engine.odin:10`
- `model/rwkv/engine.odin:12`

**What the user sees**

A request published while switching from nagamochi to zenz can remain eligible for 200 ms, although zenz's limit is 60 ms. In the other direction, nagamochi can lose requests after only 60 ms.

**Steps and evidence**

I opened the real RWKV adapter, requested a reload to zenz, and held the new adapter's `open` behind a test gate. I published a request using the public `worker.rank_deadline_ms` value and released the opening after 80 ms.

```sh
timeout 15s zsh "$d/run.zsh" loading
```

```text
Loading nagamochi-v1-stage2 200
ticket 1 Scores Scores 1 expired false
loaded deadline 60 elapsed 100.730084ms
```

The old adapter had already been closed. The new zenz request completed after its intended 60 ms budget and still received scores.

`reload` changes `want` and the protocol state immediately. The stored adapter information remains unchanged until `handle_open` finishes. Initial loading without previous information defaults to 60 ms.

This is an existing worker API problem relevant to S12's adapter-specific deadline requirement. The settings-switching UI itself is outside this finding.

**Proposed fix**

Make the desired configuration's rank budget available when reload is accepted. The adapter registration or model configuration can carry this static value without importing either engine into `worker`.

Update the desired deadline under the same mutex as `request.reload`. Keep loaded and desired information distinct. Validate the opened adapter's reported budget against the requested one.

Preserve the original absolute key deadline for queued work and both ranking rounds.

**Regression test**

Gate opening in both switching directions and on initial nagamochi startup. Publish during Loading. A zenz request delayed by 80 ms must expire, while a nagamochi request with the same delay must remain eligible. Include two rapid reloads to verify that only the last desired budget survives.

## LM5: Nagamochi ignores the tokenizer's literal special-token matches

**Kind:** bug · **Severity:** medium · **Reproduced:** yes

**Files**

- `model/bpe/bpe.odin:173–203,557–591`
- `model/rwkv/prompt.odin:110–171,198–209`
- `scripts/rwkv_ref.py:42–53,84`
- `cmd/konbu-model/main.odin:698–709,809–825`

**What the user sees**

Typing near literal markup such as `<s>例</s>` supplies nagamochi with a different context from its published tokenizer. Scores and the remaining context budget can therefore differ from the reference.

**Steps and evidence**

I compared the installed compiled table against the pinned local nagamochi `tokenizer.json` using the project's reference tokenizer.

```sh
timeout 10s zsh "$d/run.zsh" special
timeout 10s zsh "$d/run.zsh" reference
```

| Input | Odin | Published nagamochi tokenizer |
|---|---|---|
| `<s>例</s>` | `31 86 33 982 31 18 86 33` | `2 982 3` |
| `[UNK]` | `62 56 49 46 64` | `0` |
| `例` | `982` | `982` |

The actual adapter prompt for left context `<s>例</s>` and reading `かな` showed the same discrepancy.

```text
Odin:      172 120 204 31 86 33 982 31 18 86 33 172 120 202 350 434 172 120 203
Reference: 172 120 204 2 982 3 172 120 202 350 434 172 120 203
```

The reference uses `add_special_tokens=False`. That setting still recognizes literal entries in `added_tokens`.

I ran the same inputs through the local zenz GGUF reference. Its output agreed with Odin's character-by-character encoding. Applying the nagamochi behavior universally would introduce a zenz regression.

**Proposed fix**

Retain the published tokenizer's literal added-token matching behavior in the compiled table for nagamochi. Match the four declared sequences before ordinary character-local BPE. Preserve original candidate byte offsets.

Make the context and candidate encoders consume complete normalized text spans so a match can extend across characters. Keep the zenz tokenizer behavior unchanged.

I6's shared prompt implementation should retain this family-specific tokenizer distinction.

**Regression test**

Add the four declared special tokens, embedded and adjacent occurrences, incomplete spellings and Japanese surrounding text to tokenizer parity. Compare both the CLI tokenizer and actual adapter prompt against each model's own reference. Keep all existing vocabulary and OOV comparisons.

## LM6: A truncated model is displayed as Installed

**Kind:** bug · **Severity:** low · **Reproduced:** yes

**Files**

- `model/fetch/fetch.odin:306–355`
- `app/konbu-ui/scene.odin:239–247,515–532`
- `model/zenz/weights.odin:317–355`
- `model/rwkv/weights.odin:289–327`

**What the user sees**

Settings can display **Installed** and offer **Re-download** for a model that the corresponding adapter cannot open.

**Steps and evidence**

The probe uses copies containing only the first 48 bytes of each real weights file. The original files remain untouched.

```sh
timeout 10s zsh "$d/run.zsh" badge
```

```text
zenz-v3.5-xsmall intact true cut true open Bad_Format
nagamochi-v1-stage2 intact true cut true open Bad_Format
```

Both intact files pass the installed check. Both truncated files also pass it, while both actual adapter opens correctly reject them.

`detect_weights_adapter` reads the adapter-name field in that prefix. `model_installed` treats the matching name as sufficient evidence. The UI uses that boolean directly.

**Proposed fix**

Add a lightweight weights inspection operation that validates the mandatory header, format version, model identity, file length and required section bounds using the same checks as the adapter. Keep inference allocations and pipeline creation out of the settings refresh.

Show an unusable-file status and a download action for a rejected file.

**Regression test**

Cover missing, 47-byte, 48-byte, header-only, truncated-section, wrong-model and intact files for both families. Assert agreement between inspection and adapter opening for these fixtures, and check the resulting settings labels.

## Checked and right

- **CPU and Metal scores.** I ran real Accelerate and Metal handles for both models and confirmed the actual backend names. Five requests per model used 16 candidates, including shared prefixes, duplicate surfaces, an empty candidate, an uncommon supplementary character, prompt extension, shrinking and changed context.

  ```sh
  timeout 55s zsh "$d/run.zsh" scores
  ```

  | Model | Maximum absolute log-probability difference | Divergence or wanted-token mismatches |
  |---|---:|---:|
  | zenz | 0.0000916 | 0 / 80 |
  | nagamochi | 0.0000267 | 0 / 80 |

  Exact repeated requests agreed. After extending and shrinking the prompt, the largest observed difference from the original score was `0.0000114` on zenz Accelerate and zero on the other three paths. These are candidate-score measurements, separate from the established raw-logit parity thresholds.

- **Running-request order and cancellation.** Rank displaced Check, Check could not displace Rank, superseded results were dropped, and invalidating a running request prevented score delivery. Cancellation after the first zenz trie level returned `.Cancelled`. Reusing that handle with reversed candidate order reproduced the original scores within `1e-4`.

- **Ordinary prompt construction.** Exact token comparisons passed for paragraph selection, private-use filtering, ASCII-space normalization, halfwidth sentence termination, katakana conversion and marker order. Context trimming removed the beginning of the left context before shortening the right.

- **Exact adapter budget.** Both prompt builders accepted a seven-token prompt with a 249-token candidate and rejected it with a 250-token candidate. LM1 concerns the preliminary estimate outside those builders.

  ```sh
  timeout 15s zsh "$d/run.zsh" controls tokens
  ```

  ```text
  running supersession, priority and invalidate passed
  cancel Cancelled 1
  reuse after cancel + reorder passed
  prompt exact tokens + trim left then right passed
  ```

- **Worker ownership and locking.** The worker continues to copy borrowed request data before publication, perform inference outside the mutex, and close the old adapter before opening its replacement. Keep these properties.

- **Earlier review.** I found no reason to repeat M1–M7. LM2 identifies a separate delivery condition that I4 should preserve. LM1 and LM5 add correctness cases to I6.

## Not checked

- Full 200-prompt reference parity, exhaustive candidate permutations, complete plain-CPU parity, sanitizer runs, full tests and coverage. No thresholds were changed.
- Installed InputMethodKit behavior, actual focus switches, settings-driven model replacement and the complete correction-panel flow. Callback and worker results above were observed in isolated programs.
- Network downloads, interrupted network transfers, installation, registration and input-source changes.
- Fresh performance or energy benchmarks. The machine was loaded, and the timing probes establish deadline behavior only.
- A precise historical diff of new code. The frozen checkout has no Git commits. I used the earlier review and slice progress records to distinguish previously reported work and concentrated the additional maintainability review on the shared fetch and prompt boundaries.
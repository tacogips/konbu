# Astra review: typing

**Verdict:** The typing path is fast. Keep the memory-mapped dictionary, reusable lattice buffers, incremental Viterbi pass, bounded A* search and extracted core. The most valuable changes are fixing candidate memory ownership and reducing the time developers spend rebuilding tests.

I measured the real dictionary and replayed all 50 rows of `eval/typing.tsv` with the model off, using the project's release flags and bounds checks.

| Measurement | Result |
|---|---:|
| Character keys per replay | 1,888 |
| Engine p50 / p99, five timed replays | 0.0086 / 0.0986 ms |
| Conversion keys per replay | 1,000 |
| Allocations and resizes per replay, including session setup | 170,804 |
| Dictionary size | 75.51 MB |
| In-scope native tests | 70 passed |

The timing runs had load averages of 17.01 / 16.55 / 17.05. The allocation measurements were separate from the timing runs. These are engine measurements, without client calls, drawing or inference.

The checkout remains unchanged. Reproduction scripts, binaries and measurements are under `.raven/review/typing/`. The verification commands below are for the implementation checkout. Every proposal retains the existing tests, gates, thresholds, theorem statements and design §15 coverage requirements.

## T1: Candidate strings lose their allocation size

**Kind:** bug · **Value:** high · **Effort:** M · **Risk:** Medium, because candidate ownership extends across conversion, display and model ranking.

**Files:** `engine/engine.odin:239–260, 688–692, 728–769, 1170–1202`; `engine/translit.odin:43–127, 145–181, 189–291`; `engine/session.odin:184–224`.

**Evidence.** `build_candidate_from_path` initializes a string builder with the reading length, writes the converted surface and retains `strings.to_string(sb)`. Cleanup later deletes that string using its text length. A six-byte reading producing a three-byte kanji therefore frees a six-byte allocation as three bytes.

This violates the exact-size ownership rule in `.agents/odin-safety/GUIDE.md:101–106`.

I adapted the repository's `Size_Allocator` example and measured the following.

| Workload | Wrong-size frees | Outstanding pointers |
|---|---:|---:|
| 1,888 live typing keys | 33,142 | 0 |
| `segment_candidates("にほんご")` | 7 | 0 |
| `to_fullwidth_ascii("にほんご")` | 1 | 0 |

All 33,142 typing mismatches came from `engine.odin:243`. The default heap tolerates them, and the normal test allocator misses them. A size-sensitive allocator cannot safely use this API.

**Proposed change.** Make `Candidate_Output.surface` the owner of the complete converted text. Derive segment surface slices from that allocation using the lengths in `surf_offsets` and the partition returned by `segs.split_path`. Remove the per-segment surface builders and corresponding individual frees.

Apply the same ownership convention to cloned and fallback candidates. Keep display segments independently owned where their lifetimes differ. For transliteration functions that return an owned string, allocate the exact result or clone the finished builder and destroy the builder. Check every fallible write.

The existing `Segs.split_partition` theorem supports the partitioning. No extracted code or proof change is necessary. Add native tests for the byte-offset calculations and allocation failures.

**Verification.** Run `sh .raven/review/typing/run.sh sizes` with the review probe available. Expect **0 wrong-size frees and 0 outstanding pointers** in all three cases. Add the allocator regression to `engine` and run `mise run test`, `mise run verify:safety` and `mise run eval:typing`. Retain 50/50 exact rows and zero reading, protected-span and `path_ok` failures.

## T2: Separate test builds consume most of the typing verification time

**Kind:** performance · **Value:** high · **Effort:** S · **Risk:** Low if test discovery is checked explicitly.

**Files:** `mise.toml:130–168`; `scripts/odin-build.py:30–40`; `cmd/konbu-cli/main.odin:3–9`; `engine/session.odin:3–10`; `engine/engine.odin:3–10`.

**Evidence.** The test task compiles each package separately. In the first measured run, `core/text` took 6.60 seconds to build and execute, while its four tests took 125 μs.

I alternated three serial and two-job runs over the 11 in-scope packages, preserving the shared `-o:none` flags and fatal memory checks.

| Schedule | Run 1 | Run 2 | Run 3 |
|---|---:|---:|---:|
| Current serial order | 93.47 s | 86.41 s | 62.48 s |
| Two jobs, engine first | 46.27 s | 36.92 s | 39.66 s |

I then tested a stronger alternative. Odin's `-all-packages` on `cmd/konbu-cli` discovers the imported engine, dictionary, core and model tests. The dictionary compiler remains a separate test build.

For this comparison I included the two existing `model` tests in both schedules, enabled test-name logging in both and checked every successful test name.

| Alternating schedule, two jobs | Run 1 | Run 2 | Successful tests |
|---|---:|---:|---:|
| 2 grouped builds | 11.52 s | 9.37 s | 72/72 |
| 12 separate builds | 41.16 s | 36.97 s | 72/72 |

The grouped schedule saved **28.6 seconds on average**, even against the parallel alternative. Every run had zero missing and zero extra test names. Load averages ranged from 36.87–38.92 / 34.90–35.82 / 26.91–28.06 during this comparison.

The sandbox produced repeated Xcode cache warnings, so absolute savings on an unrestricted developer machine remain uncertain.

**Proposed change.** Group the covered test invocations behind the existing build wrapper.

```sh
flags=$(python -B scripts/odin_flags.py test)
python -B scripts/odin-build.py test cmd/konbu-cli $flags -all-packages
python -B scripts/odin-build.py test cmd/konbu-dict $flags
```

Run those two commands with bounded concurrency and propagate both exit statuses. Keep the separate package checks, safety checks, coverage machinery, sanitizer runs and other suites. Protect against future import changes by checking the discovered test inventory against the packages assigned to the group. Remove individual invocations only when their tests are accounted for.

No core source, extraction, replay or proof changes are needed.

**Verification.** Run `sh .raven/review/typing/run.sh compare`. Expect **72 successful names, zero missing, zero extra**, and at least a 30% reduction in elapsed time against the separate two-job schedule. Run the complete `mise run test` and `mise run coverage` afterward.

## T3: The dictionary compiler keeps hundreds of megabytes of temporary data alive

**Kind:** performance · **Value:** medium · **Effort:** M · **Risk:** Medium, principally deterministic ordering and borrowed string lifetimes.

**Files:** `cmd/konbu-dict/builder.odin:821–901, 945–1011, 1013–1128, 1149–1174, 1296–1446`; `mise.toml:57–92`.

**Evidence.** Two real dictionary builds produced identical files, both matching the supplied dictionary byte for byte.

| Build | Elapsed | Peak RSS |
|---|---:|---:|
| First | 3.09 s | 536.87 MB |
| Second | 1.72 s | 537.36 MB |

Load averages were 17.15 / 16.52 / 17.05 at the beginning and 17.22 / 16.54 / 17.05 at the end.

The comment at line 1014 describes a single arena. The implementation allocates an encoded byte slice and a dynamic token array for each distinct key.

- 744,004 keys require at least **1,488,008 initial allocations** for those two fields.
- 513,307 keys contain exactly one token.
- 101,152 keys exceed the initial two-token capacity and require growth.
- All ten source buffers, totaling 60.16 MB, the parsed entries, maps and per-key allocations remain alive while the final sections are constructed.

`dict:build` performs this work twice for determinism, and multiple evaluation tasks depend on it.

**Proposed change.** Separate entry preparation, key grouping and serialization into distinct ownership scopes. Encode keys in contiguous storage and retain offsets and lengths. Count each key's tokens, prefix-sum the counts into `key_tokens`, and fill a single packed token array. Sort each final token span with the existing cost, value, left-ID and right-ID comparator.

Retain the lexicographic encoded-key ordering and value ordering. Release the source buffers, parsed entries and temporary maps once the final sections no longer borrow them. Preserve the atomic writer and both deterministic builds.

This changes the offline compiler only. Keep `core/dict.pack_token`, hash semantics, section layout and verifier preconditions unchanged. The existing dictionary proofs remain applicable.

**Verification.** Run `sh .raven/review/typing/run.sh dict`. Require two byte-identical **75,513,856-byte** files, successful `verify` and `check-source`, and all **1,281,963** source entries matched. A useful acceptance target is peak compiler RSS below **400 MB**. The optimized implementation's RSS and elapsed time are not measured yet.

## T4: The shell repeats decisions already made by the composition machine

**Kind:** maintainability · **Value:** medium · **Effort:** M · **Risk:** Medium, because these decisions affect commits and stale model results.

**Files:** `engine/session_keys.odin:189–237, 817–850`; `engine/session.odin:897–944`; `core/compose/compose.odin:47–80, 346–370`; `specs/compose_spec.qnt:535–575`.

**Evidence.** Two decisions have competing implementations.

- `feed_kana_to_compose` computes `commit_first` from mode and remaining capacity, commits the displayed text, clears buffers, then calls `compose.type_kana`, which evaluates the same conditions and returns `eff.insert`.
- `session_scores` saves the previous mode, generation and refinement state, calls `compose.scores`, then reconstructs whether the transition accepted the result.

Changing the overflow policy, introducing another composition mode or modifying when a score becomes final requires synchronized changes in the extracted transition and in the shell. The Quint checks exercise the extracted transition. They cannot establish that the shell's independently implemented condition still agrees with it.

**Proposed change.** For typing, call `compose.type_kana` on a local copy of the small value state. Use its returned `insert` count to commit from the still-intact old session, then publish the new state and append the emitted reading. Preserve the existing handling of pending romaji and accumulated effects.

For scoring, determine acceptance from the actual transition, using `eff.second` or a change in `refined`. Retain the shell's explicit resize invalidation guard, which represents information outside `Compose`.

Both changes can use the existing extracted API. Keep `core/compose` unchanged, including every invariant, witness, fault probe and replay obligation.

**Verification.** Run `mise run test` and `mise run coverage`. Extend the shell tests across the four modes, capacity boundaries, stale and repeated scores, and held-round resolution. Expect **zero differences** between commit counts and actual inserted readings, zero stale display changes, and the existing **100,000-key** conservation test to pass.

## T5: Both A* rounds maintain their own candidate collection loop

**Kind:** maintainability · **Value:** medium · **Effort:** S · **Risk:** Low to medium, mainly fallback behavior.

**Files:** `engine/engine.odin:976–1070, 1072–1167`; `engine/model_rank_test.odin:12–94`.

**Evidence.** The two conversion entry points independently implement the `next_best` argument list, heap and state updates, pop accounting, path validation, seen-surface recording, candidate construction, allocation cleanup and final slice transfer.

The consequences have already appeared in development. The S03 review identified lost constraint boundaries in the second round. The current checkout contains the fix and regression test. The duplicated collection machinery remains, so the next change to candidate storage or search-state handling must again be implemented in two places.

This also makes T1 harder to implement and review.

**Proposed change.** Extract one private collection procedure inside `engine`. Pass the active constraints, prefix, candidate limit and pop budget explicitly. Return the collected candidates together with failure information. Keep first-round lattice construction and seeding in `convert`, and continuation validation in `convert_with_prefix`.

Retain the distinct failure policies. The first round must discard candidates and return the reading on a failed path check. The continuation must preserve the existing first-round result. Keep `lattice.next_best`, heap operations and `path_ok` in the extracted package with their existing proofs.

**Verification.** Run `mise run test` and `mise run eval:dict`. Require zero differences against the existing enumeration tests, zero incremental mismatches, zero certificate failures, and both explicit and cached constraint cases in `test_convert_with_prefix_keeps_settled_constraints` to pass. Keep the **2,000 / 5,000** pop budgets and **16 / 8** candidate limits.

## Looked at and fine

- **Romaji.** The linear matcher scans the 323-rule table, but pending and raw character keys measured 0.50 μs p50 and 1.29 μs p99. A more complicated index would add proof work for little practical benefit.
- **Dictionary access.** Read-only mapping, compact keys, packed tokens, dense connection lookup and offline verification are appropriate. Both rebuilt dictionaries passed source verification and matched the frozen file.
- **Viterbi and incremental conversion.** During live replay, 597 of 1,000 conversion keys used constrained lattices, which disable incremental reuse. Their p50 was 33.42 μs and p99 was 141.29 μs. I would retain the conservative rebuild policy at these timings.
- **16-best search.** The reusable heap, bounded expansion, distinct-surface filtering and path certificates should stay. Even a 16-digit protected reading, where many paths produce one surface, measured approximately 0.126 ms at p50.
- **Package boundaries.** The isolated verified packages and headless engine are worth preserving. None of these recommendations requires a new production dependency.
- **Independent checks.** Keep the small-lattice enumeration, full-rebuild differential tests, randomized reading oracle, memory tracking and separate dictionary source verifier.

## Not checked

- Installation, registration, physical keyboard input, real macOS clients and drawing.
- `core/request`, worker scheduling, inference backends, GPU use and model request timing.
- Full-project `mise run test`, sanitizer suites and fresh Lean/Quint coverage execution. I ran the scoped native tests and reviewed the checked-in proof contracts and prior coverage evidence.
- Performance under load below 2, long-duration footprint growth and the proposed dictionary compiler implementation.

All experiments used local data. No network requests, installation, input-source changes, commits or project-file repairs were made.
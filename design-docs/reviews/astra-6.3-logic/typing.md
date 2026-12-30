# Astra review 2: typing

**Verdict.** I reproduced three ways to lose or unexpectedly replace text, several violations of candidate-selection and model-result semantics, and two cases where correction reports more work completed than it actually performed. The most important gap is between the composition machine’s reading counts and the surfaces the engine actually delivers.

I left the project unchanged. All experiments, binaries and logs are under `.raven/review/bugs-typing/`. I used the project’s Odin flags with `-o:none`, bounded each command, and ran no full suite.

The reproductions below use `D=.raven/review/bugs-typing`. The complete replay, including the CLI cases and the standalone Odin probe, is available in [replay.py](.raven/review/bugs-typing/replay.py), [probe.odin](.raven/review/bugs-typing/probe.odin) and [replay.log](.raven/review/bugs-typing/replay.log). Run it from the checkout root with `python3 -IB "$D/replay.py"`. Model-delivery tests supply deterministic scores to the real engine. The tokenizer test uses the local Zenz weights.

All proposed fixes retain the existing theorems, invariants, witnesses, tests, thresholds, evaluation gates and coverage requirements of design §§3.1 and 15. Where a fix changes `core/compose`, it also needs renewed Quint extraction, invariants, witnesses, fault probes, replay and coverage mapping. The other fixes can remain outside the extracted core.

## LT1: Switching to classic mode can discard the settled prefix

**Kind** bug · **Severity** high · **Reproduced** yes

**Files** `engine/session_keys.odin:11–61,228–233,529–535,907–920`, `engine/session.odin:515–539,694–734`, `core/compose/compose.odin:447–475`, `imk/session_host.odin:318–338`.

The beginning of a sentence disappears on conversion and is missing from the committed document.

**Sequence and evidence.** Run `"$D/probe"` with `model_off=false`. Type `わたしはねこです`, deliver equal valid scores, turn live conversion off, type `よ`, deliver equal scores again, then press Space and Enter.

```text
live=true  settled=4 marked=私は猫です
live=false settled=4 marked=わたしはねこですよ
mode=Convert settled=4 marked=猫ですよ rd=わたしはねこですよ
segs= [4-9 猫ですよ 1851/430]
mode=Empty ins=猫ですよ
```

The settled boundary survives the mode switch. Classic typing replaces the display with one raw segment `[0,9)`. The model merge checks that the incoming candidate has a boundary at 4, copies existing display segments ending at or before 4, then skips incoming segments through 4. No existing display segment qualifies. The resulting display starts at 4.

The reading is still complete, so a conservation test based on reading counts can pass.

**Fix.** Preserve the settled surface segments independently of the classic raw display, or reconstruct them from the fixed constraints when applying a classic result. Before publishing the merged display, require contiguous coverage of `[0,reading)` and exact reading reconstruction. Fall back to a complete constrained conversion if the merge cannot establish that condition. Preserve the monotonic settlement invariant.

**Regression.** Exercise both delivery orders around Space, both live-mode transitions and a subsequent Enter. Require the full original reading, the settled surface `私は`, and a display beginning at zero in every case.

## LT2: A failed output allocation silently truncates committed UTF-8

**Kind** bug · **Severity** high · **Reproduced** yes

**Files** `engine/session.odin:405–410,742–768,897–925`, `engine/session_keys.odin:255–285,698–710`.

A commit can return success, clear the composition and deliver an incomplete UTF-8 string.

**Sequence and evidence.** `"$D/probe"` runs `failure()` with a session allocator that rejects exactly one resize of `out_inserted`. Type 43 copies of `あ` in classic mode and press Enter. The reading occupies 129 bytes. The initial output capacity is 128.

```text
refused 1 err None mode Empty effect 43
reading bytes 129 inserted bytes 128
```

The last rune is incomplete. `commit_whole_display` ignores the builder write result and advances the session as though the entire surface had been written. The prefix-commit and marked-text paths have the same unchecked-write pattern.

This remains a problem even with I1’s client acknowledgement work. The failure occurs while constructing the text to send to the client.

**Fix.** Reserve and check all required output and undo buffer capacity before publishing a commit. Check every append, including the aggregate prefix-commit case. On failure, retain the original composition and return a recoverable error without publishing partial bytes or a successful insert effect. Integrate this preparation step with I1’s commit protocol.

**Regression.** Inject failures at every output and undo-buffer growth point. Verify valid UTF-8, unchanged composition on failure and exactly one complete insertion after retry. Include 127-, 128- and 129-byte boundaries, prefix commits and focus loss.

## LT3: Flushing pending romaji reconverts text immediately before commit

**Kind** bug · **Severity** high · **Reproduced** yes

**Files** `engine/session_keys.odin:189–250,669–681,698–710,739–752`.

Enter and focus loss can insert kanji that were never displayed. This is particularly damaging after the user explicitly reverted a conversion.

**Sequence and evidence.**

```sh
"$D/cli" type ね こ Escape k FocusOut
"$D/cli" type ね こ た Backspace k Enter
```

Both produced the following transition.

```text
key=k          mode=Edit  marked=ねこk
key=FocusOut   mode=Empty inserted=猫k
final: 猫k
```

The Enter case also finished with `猫k`.

`flush_pending_into_compose` feeds the pending `k` through ordinary typing. That clears the escaped or raw-last-segment state and runs live conversion before committing. The `k` itself requires no transformation, so the changed prefix cannot be explained by final-`n` handling.

**Fix.** Introduce a commit-finalization path that resolves the pending bytes according to `kana.flush` while preserving the already displayed prefix. Account for the flushed reading in composition state, suppress unnecessary conversion and model requests, and commit the resulting surface atomically. Space should retain explicit conversion semantics.

**Regression.** Check Enter, focus loss and unused modifier keys after Escape and Backspace with pending `k`, `ky` and `n`. Require the displayed prefix to survive and only the pending suffix to undergo flush semantics.

## LT4: CLI Undo can erase an intervening composition

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `cmd/konbu-cli/main.odin:149–164`, `engine/session_keys.odin:753–811`, `core/compose/compose.odin:375–416`.

The CLI can remove an earlier committed word and replace the current composition with that word’s reading.

**Sequence and evidence.**

```sh
"$D/cli" type ね こ Enter い ぬ Undo Enter
```

```text
key=ぬ     mode=Edit marked=犬    doc=猫
key=Undo  mode=Edit marked=ねこ  doc=
final: ねこ
```

A pending-only edit also exposes the error.

```sh
"$D/cli" type a Enter k Undo
```

```text
key=k     mode=Empty marked=k   doc=あ
key=Undo  mode=Edit  marked=あk doc=
```

`compose.undo_begin` returns `keep=reading` when rejecting an undo during an active composition. The two-step shell API interprets nonzero `keep` as approval. It exposes the saved commit and subsequently interprets another rejected transition as a successful restoration.

The IMK host guards active and pending compositions at `imk/session_host.odin:461–480`. I reproduced this through the CLI and engine API.

**Fix.** Require an actual transition into `undoing`, with an empty composition and no pending bytes, before exposing saved text. Require an outstanding accepted begin before completing or restoring anything. Have the CLI truncate its document only after a confirmed restoration. An explicit accepted flag in the transition result would require the corresponding Quint changes.

**Regression.** Test valid undo once, duplicate completion, intervening kana, pending-only input and rejected document replacement. A rejected operation must leave every document, composition and pending byte unchanged.

## LT5: An old model result can revise text after another key or a reset

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `engine/session_keys.odin:377–386,400–405,835–904`, `engine/session.odin:438–464`, `core/compose/compose.odin:346–370`.

The display can change under a newly typed pending consonant. Reset can also make an old result look current for a different reading.

**Sequence and evidence.** `"$D/probe"` exercises both cases.

First, type `ねこ`, supply a first round preferring `ねこ` over `猫`, request a second round, type `k`, then deliver failure for the old second round.

```text
gen=2 marked=猫
round2 true held true
gen=2 marked=猫k
gen=2 marked=ねこk
```

The usual failed-second-round rule is correct when the reading and edit are still current. Here the pending key never invalidates the held result.

Second, type `はし`, retain its generation and scores, reset, type `ねこ`, then deliver the retained scores.

```text
gen=2 marked=橋
gen=2 marked=猫
lengths 16 16
gen=2 marked=ねこ
```

Both candidate arrays have 16 entries. Matching array lengths cannot protect against this substitution.

I1’s planned use of the transition’s acceptance decision alone leaves both cases open. The transition receives a generation that still compares equal.

**Fix.** Make pending-byte edits invalidate outstanding generations and held candidates, including pending Backspace. Add an extracted transition if necessary to preserve `held_resolved`, `stale_ignored` and `revised_once`. Give resets a fresh request identity or retain a monotonic generation with explicit session rollover.

**Regression.** Deliver successful and failed rounds after pending append, pending erase, reset and same-length replacement. Require no stale display revision. Retain the positive witness where an uninterrupted failed second round applies the first.

## LT6: Resizing one segment removes confirmed choices to its right

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `engine/session_keys.odin:320–325,604–644`.

A user who corrects an earlier boundary can silently lose a later candidate choice.

**Sequence and evidence.**

```sh
"$D/cli" convert --limit 1 わたしはねこ
"$D/cli" type わ た し は ね こ Space Right 2 Left Shift+Left Enter
```

```text
[わたしは:私は | ねこ:猫]
key=2           marked=私はねこ
key=Shift+Left  marked=私は猫
final: 私は猫
```

The resize shortens `[0,4)` to `[0,3)`. The confirmed `[4,6)` span is disjoint. The removal loop nevertheless deletes every constraint whose end exceeds `rr.start`.

**Fix.** Remove only constraints invalidated by the edited old and new spans. Preserve disjoint fixed surfaces and their metadata. Reject a resize that would consume a separately fixed segment unless the operation explicitly releases that choice.

**Regression.** Fix a right-hand segment, shrink and expand an earlier segment, and verify the fixed value survives every nonoverlapping resize, subsequent conversion and commit. Include overlapping and settled-boundary guards.

## LT7: Cancelling a candidate preview leaves it in the committed display

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `engine/session_keys.odin:114–184,297–333,551–569,648–657`, `core/compose/compose.odin:214–230`.

Escape can leave an unconfirmed preview in the display while the engine still holds the previous fixed choice.

**Sequence and evidence.**

```sh
"$D/cli" type ね こ Space 2 Space Down Escape Enter
```

```text
key=2       marked=ねこ
key=Down    marked=猫
key=Escape  marked=猫
final: 猫
```

Repeating with `あ` before the final Enter gives `ねこあ`. The old constraint is still present.

A second reproduction shows the candidate order changing while the list remains open.

```sh
"$D/cli" type ね こ Space 2 Space Down Left 2 Enter
```

```text
final: ねこ
```

Left cannot move to another segment here. It nevertheless rebuilds the list, putting the preview first and changing what digit 2 selects.

**Fix.** Keep the preview separate from the confirmed segment, or snapshot and restore the pre-list surface and metadata. Publish the selected value only on confirmation. Rebuild a frozen list only when focus actually changes or an explicit resize changes its reading.

**Regression.** Test Escape followed by immediate Enter and by additional typing. Snapshot every candidate and index before and after a horizontal key at either edge. Require identical order and restoration of the previously confirmed surface.

## LT8: Space opens the first segment regardless of the current focus

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `engine/session_keys.odin:520–535,648–656`.

Moving focus before opening the list can edit the wrong word.

**Sequence and evidence.**

```sh
"$D/cli" type わ た し は ね こ Right Space Down Enter Enter
"$D/cli" type わ た し は ね こ Space Right 2 Enter
```

```text
final: わたしは猫
final: 私はねこ
```

The first sequence focuses the second segment before Space. `handle_space_key` unconditionally assigns `focused_seg = 0`. The second sequence establishes that the intended second candidate of the second segment is `ねこ`.

**Fix.** Preserve the focused reading position across Space and resolve it against any new segmentation. Default to the first segment only when there is no previous valid focus.

**Regression.** Move focus before Space in a three-segment composition. Verify the opened reading and chosen surface at every position, including after a late model resegmentation.

## LT9: Candidate choice retains the previous word’s grammatical IDs

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `engine/engine.odin:79–82,426–450,1243–1275`, `engine/session_keys.odin:170–184,320–325`, `engine/session.odin:634–675,897–925`.

Choosing a different word can bias the conversion of the next word using the grammatical category of the rejected candidate.

**Sequence and evidence.** `"$D/probe"` types `はし`, opens the list, chooses `派し`, commits, and types `た` followed by Space.

```text
1=橋 2=派し
marked=派し ... [0-2 派し 1851/1851]
next bos 1851
marked=他 rd=た
tail た 他 た
派し:625/625
```

The last comparison calls the same converter with the retained right ID 1851 and the dictionary ID 625 respectively. The outputs differ.

`Seg_Candidate` stores only the surface and kind. Preview changes only the surface. Confirmation saves the old segment IDs, and the fixed-node lookup trusts those nonzero IDs. Surface retention in `run_conversion` can similarly combine one surface with another path’s metadata.

**Fix.** Carry first and last grammatical IDs and relevant proper-noun metadata through candidate generation, preview, confirmation, fixed constraints and retained surfaces. Use the actual path endpoints for multi-token candidates and a defined fallback for transliterations.

**Regression.** Require `派し` to commit with ID 625 and the following conversion to match a fresh conversion using that ID. Exercise homophones with different IDs, multi-token words and retained model surfaces.

## LT10: Choosing full-width digits disables model ranking for following text

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `engine/engine.odin:1373–1427,1471–1482,1501–1512`.

After explicitly choosing a number’s full-width representation, the user can lose model assistance for the rest of the composition.

**Sequence and evidence.** `"$D/probe"` types `123`, chooses candidate 2, then types `はし` and supplies valid scores.

```text
marked=１２３橋 rd=123はし
candidates １２３橋 １２３箸 １２３はし １２３端 ...
found false
plain found true
```

All 16 candidates preserve the chosen `１２３`. The control using unmodified `123はし` finds an admissible candidate.

The protection check searches for the original ASCII run `123` before checking the fixed value. The two requirements have become mutually exclusive.

**Fix.** Construct protected spans from the effective baseline, respecting explicit fixed replacements. Split protected runs at fixed boundaries and continue checking each remaining protected run and every fixed surface with the verified admissibility procedure. Keep `Rank.admissible_protected` intact.

**Regression.** Exercise full-width digits, kanji numerals and adjacent protected Latin text in both scoring rounds. Require valid suffix alternatives to remain admissible and forged changes to any protected or fixed value to be rejected.

## LT11: The candidate list discards the model ranking below first place

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `engine/session_keys.odin:114–166,853–904`, `engine/engine.odin:1243–1275`.

The second-best scored candidate can appear several places down the list. Digit selection then chooses an unrelated dictionary candidate.

**Sequence and evidence.** `"$D/probe"` runs `ranking()` on `はし`. It assigns scores favouring `橋`, followed by `箸`, with every other scored candidate substantially worse.

```text
橋 = -45656  箸 = -79751  端 = -396977
はし = -397243  ハシ = -398552
```

After delivery, opening Space produced the following list.

```text
橋 派し ハシ はし 箸
key 2 → 派し
```

The engine retains the winning candidate, regenerates the segment list from dictionary order and moves only the displayed surface to the front. Design §7.3 requires the ranked order when the result has arrived.

**Fix.** Retain the accepted generation’s ordered, admissible scored alternatives. For each focused span, project compatible candidates onto that span, deduplicate surfaces in score order, then append unscored dictionary and transliteration choices deterministically. Freeze the resulting order on opening.

**Regression.** Supply a deliberate ordering opposite to dictionary order. Verify the first several candidate indices, both rounds, duplicate surfaces and score deliveries after list opening.

## LT12: A cap-triggering flush passes Enter or Space through to the application

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `engine/session_keys.odin:503–510,698–703`, `engine/session.odin:873–893`, `imk/session_host.odin:493–516`.

The application can receive an additional newline, submission or space after the composition has already been inserted.

**Sequence and evidence.** In classic mode, type 47 capital `A` characters and pending `n`, then press Enter or Space. `"$D/probe"` produced:

```text
Space true 0 48
mode=Empty ... pass=true
effect.insert 0 inserted runes 48
```

The first line reports Space’s pass flag, effect insertion count and actual inserted rune count. Both keys flush `n` to `ん`, reach the hard cap and commit the entire single raw segment. The subsequent Empty branch returns a fresh pass-through effect, discarding the accumulated commit effect.

The host applies the generated text and returns `!out.pass`.

**Fix.** If flushing consumes the composition through a cap commit, retain the aggregate insertion and cancellation effects and consume the triggering key. Preserve pass-through for genuinely empty input.

**Regression.** Test 46, 47 and 48 characters with pending `n`, Enter and Space through a fake client that records passed keys. Require exact agreement between inserted readings and effects, with no extra host key.

## LT13: Failed correction batches can be reported as a successful clean check

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `correct/correct.odin:432–444,618–678,811–844,899–930`, `cmd/konbu-cli/main.odin:317–330`, `cmd/konbu-eval/check.odin:302–315,369–378,725–748`.

The checker can tell the user that there are no findings and zero skipped characters even though the model evaluated no candidate.

**Sequence and evidence.** `"$D/probe"` calls the real `correct.run_sync` with `機械` and an adapter returning `.Deadline`.

```text
candidates ["機械", "機会", "器械", "奇怪"]
error None
parts_checked = 1
batches_done = 0
batches_failed = 1
No findings (0 skipped characters)
```

A successful synthetic adapter on the same word produces a finding, confirming that there was meaningful work to perform.

The failure counter is correct. `finish_active_part` nevertheless increments `parts_checked`, and `status_message` omits failed batches. The evaluator also includes such rows in its denominators, and its final gate expression does not require successful completion of their batches. I found no evidence that prior published measurements encountered this failure.

**Fix.** Track fully evaluated, partially evaluated and missed parts separately. Preserve valid partial findings and disclose missed batches in the status. Keep failed rows in the evaluation report and make unexpected adapter failures invalidate the quality run. Retain every existing quality threshold.

**Regression.** Inject deadline, cancellation, failure, nonfinite scores and a mixed-success multi-batch sentence. Require an explicit incomplete status and an unsuccessful evaluation gate when expected work was missed.

## LT14: Correction’s token estimate accepts sentences that cannot fit the model

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `correct/correct.odin:303–335,470–475`, `model/zenz/tokenizer.odin:121–158,187–216`, `model/zenz/engine.odin:608–626`.

A sentence that should be skipped as over-limit is submitted for scoring, where the adapter rejects it. The checker can then count the sentence as checked.

**Sequence and evidence.** `"$D/probe"` uses 70 copies of `☃` followed by `機械`. It runs recovery and batch construction, then invokes the actual local Zenz tokenizer.

```text
☃ sent=72 read=73 prompt=149 cand=142 fit=false
parts_skipped_tokens = 0
batches_built = 1
```

The mandatory prompt and longest candidate require 291 tokens against a budget of 256, with empty surrounding context. The same probe finds this problem with `㊙`. A control using 70 capital `A` characters fits.

The estimate allows extra byte-fallback tokens only for supplementary-plane characters. BMP symbols can also expand.

**Fix.** Provide an exact token-budget check through the model adapter using its existing tokenizer and prompt construction rules. Preflight the sentence and its retained replacements before scoring it. Distinguish over-budget input from an adapter failure and count the entire affected sentence as unchecked.

**Regression.** Include BMP fallback, supplementary characters, known-token controls, replacements longer than the original and exact 255/256/257-token boundaries. Compare the checker's decision with the adapter’s actual prompt-fit decision.

## LT15: Dictionary verification accepts values outside engine and proof limits

**Kind** bug · **Severity** low · **Reproduced** yes

**Files** `cmd/konbu-dict/builder.odin:358–369,737–781`, `cmd/konbu-dict/verify.odin:143–186`, `engine/session.odin:299–357`, `engine/session_keys.odin:243–249,359–379`, `core/lattice/lattice.odin:10–14`, `proofs/LatticeProofs.lean:10–21`.

An accepted dictionary can silently swallow a key. The verifier can also certify a boundary penalty outside the assumptions of the lattice proofs.

**Sequence and evidence.** I copied `tests/data/src` into the experiment directory, added a romaji rule mapping `u` to eleven `あ` characters, and set one prefix penalty to 32768. The resulting fixture and dictionary remain available.

```sh
"$D/dict" build "$D/fixture" "$D/tiny.dict"
"$D/dict" verify "$D/tiny.dict"
"$D/dict" check-source "$D/fixture" "$D/tiny.dict"
"$D/cli" type --dict "$D/tiny.dict" u Enter
```

```text
konbu-dict verify ok
check-source ok: 9 entries, 4x4 connections & segmenter, ...
key=u mode=Empty marked= inserted= doc=
final:
penalties (0, 0, 32768, 0, 0, 0, 0, 0)
```

The rule emits 33 bytes into a 32-byte buffer. `append_kana_emit` silently skips any emission that does not fit after the kana state has advanced.

Separately, `compile_boundary` accepts up to 65535, while `BoundedLattice` requires every penalty to be at most 32767. This demonstrates a failed proof precondition. I did not observe arithmetic overflow in the pinned dictionary.

**Fix.** Enforce compatible limits during compilation and verification. Bound the worst combined kana emission, including carry and multiple emits, and propagate unpacking failure without consuming the key. Validate every penalty against `MAX_PENALTY`. These checks can establish the existing Lean preconditions without changing them.

**Regression.** Test exact-fit and over-limit emissions, combined emits, and penalties 32767 and 32768 in both source compilation and binary verification. Require the pinned dictionary to continue passing unchanged.

## LT16: Correction repeatedly scans the entire selection for UTF-16 offsets

**Kind** performance · **Severity** low · **Reproduced** yes

**Files** `correct/recovery.odin:254–287,327–347,487–492,763–764,797–798`, `correct/correct.odin:448–507`, `core/text/text.odin:42–65`.

A punctuation-heavy selection can perform substantial quadratic work before producing a batch or returning control.

**Sequence and evidence.** `"$D/probe"` runs `checker_init` and one `next_batch` call on 2,000 copies of `。`, the design’s maximum selection length.

```text
parts_total = 2000
parts_checked = 2000
parts_no_recovery = 2000
batches_built = 0
```

The replay also counts the work implied by the loops.

```text
bytes examined per UTF-16 pass 12000000
left context runes 1999000
```

Each part is one three-byte character. Computing both offsets from the start of the selection takes `Σ(3i + 3(i+1))` byte visits, or 12 million. Segment materialization repeats those scans, bringing the total to **24 million byte visits**, plus almost two million left-context rune visits. All of this occurs without a model request to yield on.

**Fix.** Compute cumulative UTF-16 offsets during the existing validated scan and reuse them for part and segment boundaries. Build the left context by decoding backwards until the paragraph boundary or 40-rune limit. Reuse extracted `core/text` operations on disjoint spans where needed.

**Regression.** Compare offsets against the current verified implementation on mixed BMP, supplementary characters, whitespace and sentence boundaries. Add a work-count test over 500, 1,000 and 2,000 short parts to demonstrate linear scaling.

## Checked and right

- **Romaji basics.** The real dictionary produced the expected results for final `n`, `nn`, `n'`, `nya`, `nka`, `kka`, `a-`, `kA`, `n1`, pending-syllable Backspace and unchanged digits.
- **Lattice stress.** I exercised repeated high-ambiguity readings up to 64 runes. The sampled cases reached 4,058 nodes and heap sizes of 32,768. The tested best candidates matched the forward costs, the feasibility checks passed and no reading fallback was triggered.
- **Correction coordinates.** With synthetic successful scores, `😀。 機械` yielded a `機械 → 機会` finding at byte range `[8,14)` and UTF-16 range `[4,6)`, both correct.
- **Correction scoring.** The inspected implementation compares each alternative with the original in the same batch, computes local costs with neighbouring grammatical IDs, deduplicates alternatives by surface and retains the four cheapest under the configured limit.
- **Undo isolation.** The IMK host explicitly guards the active-composition case that exposes LT4 in the CLI.

## Not checked

- Full suites, coverage, proof regeneration, release builds and whole-corpus evaluations, as requested.
- A registered input method, real application callbacks, actual candidate-panel interaction and end-to-end worker scheduling.
- Real neural inference quality or GPU performance. Model-result timing was reproduced at the engine API, and token accounting used the real tokenizer.
- Exhaustive lattice enumeration, exhaustive allocator failure injection and every possible romaji sequence.
- Settings, model fetching and the standalone UI outside the assigned typing area.

All experiment processes completed. No installation, registration, network access or project-source edits were performed.
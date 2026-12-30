# Astra review 2: platform

**Verdict.** Ordinary typing works well, but I would address the first six findings before relying on konbu for everyday editing. I reproduced lost text, duplicated text, a Roman-mode switch that the controller ignores, and conversion state carrying over between text fields. The settings and candidate UI also have reproducible inconsistencies.

I made no project changes. All new experiments, binaries and logs are under `.raven/review/bugs-platform/round2/`.

## Reproduction

The probes use the real dictionary, real Odin engine, real Objective-C controller objects with nil server and client, and konbu's fake client. The UI probe uses the unchanged `scene.odin` and `download.odin` in a separate test executable. It exercises the scene, pointer handling and panel logic without displaying a window.

Run from the checkout root.

```sh
p=.raven/review/bugs-platform/round2

# C — controller, client, composition and settings
timeout -k 2 45 zsh "$p/run" ime

# U — settings UI, model UI and candidate panel
timeout -k 2 45 zsh "$p/run" ui
```

For an inexpensive repeat using the existing binaries, replace `ime` with `controller` and `ui` with `scene`.

| Evidence | Location under `round2/` |
|---|---|
| Controller program | `ime/main.odin`, `event.m` |
| UI and panel program | `ui/main.odin` |
| Exact build commands and environment | `run` |
| Captured output | `ime.log`, `ui.log` |

Both builds used `scripts/odin_flags.py` with `-o:none`. The tests below identify the command and individual case. Output excerpts omit unrelated cases.

**Assurance constraint for every proposed repair.** Retain every existing theorem, invariant, witness, regression, threshold and gate. Decisions about composition, acknowledgement, undo and replacement belong in the appropriate checked core package. Any new core transitions require extraction, coverage-map entries, independent accounting, fault probes, witnesses, mutation checks and native replay under design §§3.1 and 15. The additional fake-client and UI tests complement those checks.

## LP1: A failed undo read-back can make the next key erase committed text

**Kind** bug · **Severity** high · **Reproduced** yes

**Files** `imk/access.odin:359–408`, `imk/session_host.odin:375–427,494–514`, `imk/access_test.odin:952–1008`

**What the user sees.** A previously confirmed character disappears when typing resumes after an unsuccessful undo.

**Steps.** Type `a`, Return, Control+Backspace. Let `setMarkedText` succeed and the following `markedRange` call fail once. Restore normal client behavior, type `i`, Return.

**Evidence.** C, `undoFail` and `undoOK`, `ime/main.odin:68–79`.

```text
undoFail  before=[あ] used=true marked=true@0 mode=Empty final=[い]
undoOK  before=[あ] used=true marked=true@0 mode=Edit final=[愛]
```

The client still has marked `あ`, while the engine considers the composition empty. Its next ordinary mark replaces that `あ`.

The existing equal-text and prefix-overlap tests correctly prevent speculative clearing or rewriting during undo recovery. They stop before the next key. I1's insertion acknowledgement work does not explicitly resolve this separate failed-undo state.

**Proposed fix.** Retain an indeterminate undo state when the client may already have created a mark. Preserve the original surface, reading and target range. Before another edit, reconcile the marked range and exact document contents. Resume the restored composition if confirmed, or close it if the original commit is confirmed intact. If neither can be established, prevent a new mark from overwriting the unresolved one. Preserve the existing prohibition against blind prefix recovery.

**Regression.** Extend every ambiguous post-undo case through another character, Return and focus loss. Test equal strings and both prefix directions. Assert the final document, marked range and engine mode together.

## LP2: Backspace can delete an existing selection after the first mark was refused

**Kind** bug · **Severity** high · **Reproduced** yes

**Files** `imk/session_host.odin:343–368,482–501`, `imk/fake_client.odin:461–504,526–544`, `engine/session_keys.odin:400–425`

**What the user sees.** Selected document text disappears even though the application refused the composing text that was supposed to replace it.

**Steps.** Select all of `既存`. Refuse the first `setMarkedText` call. Type `a`, restore normal client behavior and press Backspace.

**Evidence.** C, `selection`, `cancel` and `cancelOK`, `ime/main.odin:80–87`.

```text
selection  before=[既存] marked=false used=true after=[] mode=Empty marked=false
cancel  before=[あ] marked=true used=true after=[あ] mode=Empty marked=true
cancelOK  doc=[] mark=false mode=Empty inserts=0 length=0
```

The host ignores the failed mark, advances the engine, then sends an empty mark with an unspecified replacement range. The fake client correctly resolves that range to the existing selection. The reverse failure also leaves a stale mark visible after cancellation.

This extends beyond P1 and I1. Neither `insertText` nor an insertion failure is involved.

**Proposed fix.** Track whether the client actually acquired the composition mark. Handle failed and indeterminate mark updates explicitly, including clearing. Never issue an empty unspecified-range mark merely because the engine previously had a reading. Reconcile the client's mark with the expected document range before destructive cleanup.

**Regression.** Test refused initial marks with collapsed and nonempty selections, failed clear operations, Backspace, Escape and focus loss. Assert preservation of the original selection contents and agreement between visible and internal composition state.

## LP3: The system's Roman-mode property is ignored

**Kind** bug · **Severity** high · **Reproduced** yes

**Files** `imk/controller_darwin.odin:60–61,408–443,788–795`, `imk/controller_darwin_test.odin:843–873`, `app/bundle/Info.plist:50–73`

**What the user sees.** Switching to Roman mode can leave Japanese composition active. Subsequent Roman typing is consumed by konbu.

**Steps.** Type `a`. Send `setValue:forTag:client:` with the Roman identifier from the plist and the SDK's `kTextServiceInputModePropertyTag`. Type `i`.

**Evidence.** C, `SDK` and `helper`, `ime/main.odin:54–59`, `event.m:4–7`.

```text
SDK     tag=696d696d roman=false marked=true used=true doc=愛
helper  tag=696d6d64 roman=true marked=false used=false doc=あ
```

The installed SDK's `TextServices.h:370,1186` defines the property as `'imim'`. Konbu uses `'immd'`. The existing helper supplies the same incorrect constant as the implementation, so its passing test misses the discrepancy.

**Proposed fix.** Bind the SDK constant through the Objective-C bridge or use `0x696D696D` with a compile-time SDK assertion. Match the two actual plist identifiers exactly. Retain the existing commit-before-mode-change behavior.

**Regression.** Send both SDK-tagged mode changes through Objective-C independently of `controller_set_mode`. Verify the previous composition is inserted once, Roman keys pass, and switching back enables Japanese input. An unrelated property must have no effect.

## LP4: Undo can reopen an earlier occurrence of the same text

**Kind** bug · **Severity** high · **Reproduced** yes

**Files** `imk/session_host.odin:39–41,375–405,503–510`, `imk/access.odin:314–350`, `engine/session_keys.odin:377–385,400–408,585–588`

**What the user sees.** Control+Backspace can select and subsequently erase a character somewhere other than the last commit.

**Steps.** Start with `あい`, cursor at the end. Type `a`, Return, producing `あいあ`. Move left twice, allowing the application to perform the passed-through cursor movements. Press Control+Backspace, then Backspace.

**Evidence.** C, `undoMoved`, `undoPending` and `undoPlain`.

```text
undoMoved  before=[あいあ] used=true marked=true@0 mode=Edit final=[いあ]
undoPending  before=[あ] used=true marked=true@0 mode=Edit final=[愛]
undoPlain  undo after full kana false
```

The last commit was at UTF-16 offset 2. Undo marked offset 0. Comparing the text immediately before the current cursor cannot establish that it is the original commit.

There is also an inconsistent undo lifetime. Typing a pending `k` and erasing it leaves the earlier undo available. Typing and erasing a complete kana invalidates it.

**Proposed fix.** Associate confirmed undo with the original document range and focus lifetime. Require the collapsed selection to remain at the recorded endpoint, in addition to the exact text check. Invalidate undo on a new composition edit, including the first pending romaji byte. Include the invalidation decision in `core/compose`.

**Regression.** Use repeated identical surfaces, cursor movement by arrows and direct selection changes, supplementary characters before the commit, and pending versus complete kana edits. A refused undo must leave every document character untouched.

## LP5: A replacement can report success after writing in the wrong place

**Kind** bug · **Severity** high · **Reproduced** yes

**Files** `imk/access.odin:248–298`, `imk/fake_client.odin:429–457,526–544`

**What the user sees.** A correction can append duplicate text or replace the entire selection, yet the replacement API reports success. A subsequent correction could then use incorrect shifted positions.

**Steps.** Start with `取扱いです`. Request replacement of UTF-16 range `{0,3}` from `取扱い` to `取扱`. Configure the client to ignore explicit replacement ranges. Test once with the cursor at the end and once with the entire document selected.

Both surfaces occur under the reading `とりあつかい` in the local Mozc dictionary data.

**Evidence.** C, `prefix`, `whole` and `replace`, `ime/main.odin:113–117`.

```text
prefix   Ok 取扱いです取扱
whole    Ok 取扱
replace  Ok 取扱です
```

The third line is the cooperating-client control. In the first case, the unchanged original already begins with the proposed replacement. In the second case, the post-read sees the expected replacement but misses the deleted suffix.

This is an existing defect in the completed replacement primitive. The forthcoming S10 integration would inherit it.

**Proposed fix.** Strengthen the replacement acknowledgement under §§10.3–10.4. Preserve bounded adjacent text and the surrounding selection before writing. Confirm the proposed replacement and the expected unchanged boundaries afterward, adjusting for the UTF-16 length difference. For an ambiguous result, stop the run and report the affected place. Avoid speculative document repair or further range shifts.

**Regression.** Cover ignored ranges with shorter prefix replacements, selected text larger than the target, identical neighboring text and supplementary characters. Require `.Ok` only for a confirmed replacement and prohibit a second application after an ambiguous first result.

## LP6: A nested composition callback duplicates text

**Kind** bug · **Severity** high · **Reproduced** yes, through a synchronous fake-client callback

**Files** `imk/controller_darwin.odin:283–310,382–405`, `imk/session_host.odin:285–303,343–368,494–501`

**What the user sees.** One typed character becomes two, and a marked character remains visible after focus loss.

**Steps.** During the first `setMarkedText` call for `a`, synchronously call `commitComposition:` on the same controller. Complete the original mark operation and deactivate the controller.

**Evidence.** C, `nested` and `readThenCommit`, `ime/main.odin:18–19,88–93`.

```text
nested  ああ true Empty
readThenCommit  あ false Empty
```

The nested callback commits the composition. The outer client call then installs the original stale mark. The ordinary sequential callback produces exactly one character.

I did not establish how frequently a real application generates this callback ordering.

**Proposed fix.** Serialize effects for each controller. While a client operation is in progress, record nested commit and lifecycle requests and resolve them after that operation returns. Recheck the session identity and composition generation before continuing outer effects. Own any data that must survive a nested callback.

**Regression.** Inject nested commit, deactivation and close callbacks at both mark and insert boundaries. Require exactly one committed character, no stale mark and no further effects against a closed session.

## LP7: The previous field changes conversion in the next field

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `imk/session_host.odin:261–303`, `engine/session.odin:438–455,595,897–942`

**What the user sees.** The same reading in an empty text field converts differently depending on what was typed in another field.

**Steps.** Type `kyou` in field A. Deactivate the controller, attach empty field B and reactivate the same controller. Type `hashi`, Return. Compare with a fresh controller.

**Evidence.** C, `focus`, `focusEnter`, `fresh`, `focusReset` and `interleave`.

```text
focus       rid=1913 A=[今日] marked=false B=[はし]
focusEnter  rid=1913 A=[今日] marked=false B=[はし]
fresh       rid=0 A=[] marked=false B=[橋]
focusReset  rid=0 A=[今日] marked=false B=[橋]
interleave  今日 橋
```

This survives an explicit Enter before deactivation. Resetting the engine after focus loss removes the discrepancy.

The cached context strings are cleared, but `bos_rid` retains the previous conversion's dictionary connection state.

**Proposed fix.** Clear cross-composition linguistic state when the focus lifetime ends, after resolving any pending commit. Preserve controller identity, configuration and generation freshness. Expose a focused engine operation for this purpose if resetting the entire session would reuse generation numbers.

**Regression.** Compare a reused controller with an independent fresh controller under identical field-B contents. Cover implicit focus commits, explicit Enter and several consecutive field switches.

## LP8: An inactive session still accepts keys

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `imk/controller_darwin.odin:201–218,283–310`, `imk/session_host.odin:262–282,432–438`

**What the user sees.** A late key can reopen composition in a field that has already lost focus. Its reading then carries into another field.

**Steps.** Deactivate after typing `kyou`. Deliver a late `a` event before reactivation. Attach field B, activate and type `hashi`.

**Evidence.** C, `late` and `inactiveLookup`.

```text
inactiveLookup  lookup false handled true reads 1
late  inactive key=true rid=1913 A=[今日あ] marked=true B=[吾橋]
```

The main-queue lookup correctly rejects inactive sessions. The synchronous key-event path only checks table membership.

**Proposed fix.** Require an active entry before processing an ordinary key or reading context. Apply the check at the session-host boundary as well as the controller boundary. Keep explicit lifecycle operations separate.

**Regression.** Deliver keys between deactivation and activation, and after closure. Expect pass-through, zero client operations and unchanged engine state. Verify that reactivation starts a clean composition with the same session ID.

## LP9: A multi-character key event silently loses everything after its first scalar

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `imk/key_darwin.odin:39–65,159–177`, `imk/controller_darwin.odin:304–310`

**What the user sees.** A decomposed Japanese character loses its voicing mark. Other multi-character event strings are truncated.

**Steps.** Construct an `NSEvent` whose `characters` is `か` followed by U+3099, the combining voiced sound mark. Send it through the controller and press Return. Repeat with precomposed `が` and `abc`.

**Evidence.** C, `keys`, `event.m:8–11`.

```text
0:true[か] 1:true[が] 2:false[] 3:false[] 4:true[あ]
```

Cases 2 and 3 are function-key and Tab controls. Case 4 consumes all of `abc` while processing only `a`.

`translate_nsevent` decodes one rune and never checks for remaining input. Its fixed 64-byte NSString conversion also lacks a complete-consumption check.

**Proposed fix.** Validate the complete event string before consuming it. Support multi-scalar input as one ordered event, preserving combining characters, or pass the intact event through when it cannot be represented. Never consume a prefix and discard the rest.

**Regression.** Test decomposed and precomposed kana, multiple ASCII scalars, emoji sequences and a string longer than the local buffer. Assert complete handling or complete pass-through.

## LP10: Composition rollover and undo retain the wrong surrounding text

**Kind** bug · **Severity** medium · **Reproduced** yes, at the context capture boundary

**Files** `imk/session_host.odin:375–427,461–514`, `engine/session_keys.odin:197–205,347–374`, `engine/session.odin:740–788`

**What the user sees.** A new reading can be ranked using text from before the previous conversion. A restored reading can have no surrounding context at all.

**Steps.** Place the cursor in `左😀|右`. In classic mode type `a`, Space, `i`. Repeat in live mode with `あ。` followed by `i`. Compare with explicitly pressing Return between compositions. Separately commit `hashi` and undo it.

**Evidence.** C, `classic`, `sentence`, `ordinary`, `undoContext` and `capContext`.

```text
classic   doc=[左😀あい右] newMark@4 left=[左😀] right=[右] reads=1
sentence  doc=[左😀あ。い右] newMark@5 left=[左😀] right=[右] reads=1
ordinary  doc=[左😀あい右] newMark@4 left=[左😀あ] right=[右] reads=2
undoContext  doc=[左😀橋右] mark=true ctx=[|]
capContext  inserted=1 markStart=16 ctx=[]
```

The host decides whether a composition starts solely from the state before processing a character. It misses keys that both commit and start another composition. It also clears the previous context on Enter without restoring or reacquiring it during undo.

The ranking worker integration is scheduled for S08. These observations concern the context already captured by the completed controller.

**Proposed fix.** Make composition-boundary information explicit in the engine effect. After a confirmed insertion and before a replacement mark, refresh context when the new composition begins. For prefix trimming, advance the cached left context with the confirmed surface. For undo, obtain surrounding text relative to the verified commit range before marking it. Preserve the prohibition on document reads while marked text exists.

**Regression.** Assert both context strings, UTF-16 mark location and client-call ordering across all four boundaries. Feed those strings into the S08 fake adapter when connected.

## LP11: Context accepts a one-character gap and counts UTF-16 units as characters

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `imk/client.odin:11–12`, `imk/access.odin:157–185,411–495`

**What the user sees.** The model can receive nonadjacent context or lose useful words near emoji and supplementary-plane characters.

**Steps.**

1. Use `甲乙丙|丁戊`. Limit the fake client to two returned units, keeping the beginning of the requested left range.
2. Place `文脈` before twenty emoji and put the cursor at the end. Repeat with the text on the right.

**Evidence.** C, `gap`, `adjacent`, `40` and `right40`.

```text
gap       left=[甲乙] right=[丁戊]
adjacent  left=[乙丙] right=[丁戊]
40        left=[😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀]
right40   left=[] right=[😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀😀]
```

The first result omits `丙` next to the cursor. There is no surrogate pair in that document. The ±1 allowance is applied to every range.

The emoji cases contain only 22 Unicode scalars. The fixed 40-unit request excludes `文脈` despite the 40-character allowance in §§8.3 and 10.4.

**Proposed fix.** Require demonstrated surrogate-boundary adjustment for cursor-side tolerance. Otherwise require adjacency. Obtain sufficient bounded UTF-16 input to recover up to 40 Unicode characters, trimming from the far end, with independent handling of both sides. Preserve the existing split-pair and shorter-range cases.

**Regression.** Add the two examples, mirrored right-side gaps, valid expanded pairs, broken halves and a document containing 40 supplementary characters. Keep the existing surrogate-boundary tests intact.

## LP12: Turning live conversion off leaves converted text in classic Edit

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `imk/session_host.odin:317–340`, `engine/session_keys.odin:907–920`, `core/compose/compose.odin:447–475`

**What the user sees.** The menu indicates that live conversion is off, but the current editable reading remains converted.

**Steps.** Type `kyou` in live mode and toggle Live Conversion off. Compare with turning it off before typing.

**Evidence.** C, `liveOff` and `liveClassic`.

```text
liveOff      今日 -> 今日 true Edit
liveClassic  doc=[きょう] mark=true mode=Edit inserts=0 length=3
```

The transition changes `live` but requests no raw-reading display when turning it off. The shell republishes the previous surface.

**Proposed fix.** Give the transition an explicit display effect for entering classic Edit. Rebuild the raw reading and preserve pending romaji. Define the corresponding behavior for an open list and converted classic text without invalidating fixed choices accidentally.

**Regression.** Toggle both directions during Edit, Convert and Choose, with and without pending romaji. Assert the displayed surface, internal mode, subsequent Enter and absence of unintended insertions.

## LP13: Releasing Cancel can start another download

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `app/konbu-ui/scene.odin:524–533,707–733,739–765,839–858`, `app/konbu-ui/download.odin:264–277,311–345`

**What the user sees.** Pressing Cancel just as a download finishes or fails can start another download and replace the terminal message.

**Steps.** Show an active download. Press the Cancel button without releasing it. Publish a failed terminal snapshot, poll and redraw. Release at the same coordinates.

**Evidence.** U, `ui/main.odin:48–63`. The terminal transition was injected deterministically. The new worker received a nonexistent local manifest.

```text
pressed Cancel true 100
before Up true 100 false
after Up false true 3
```

The last two boolean fields show whether the original error remains visible and whether a worker exists.

Cancel and Download reuse the same control ID. Pointer-up interprets that ID using the new state. This remains possible after the previously scheduled S11a terminal-snapshot fixes.

**Proposed fix.** Give Cancel and Download distinct action IDs, or retain the pressed action and download identity. Invalidate the press when the action changes. A completed Cancel gesture must never become a new download request.

**Regression.** Interleave pointer-down, terminal success/failure/cancellation, poll and pointer-up. Assert that no second worker starts and the terminal status remains visible. Retain the ordinary Cancel and retry tests.

## LP14: Saving settings can discard unrelated values

**Kind** bug · **Severity** medium · **Reproduced** yes

**Files** `settings/settings.odin:284–338,435–502`, `app/konbu-ui/scene.odin:287–298,649–706`

**What the user sees.** Changing one preference can undo another preference or remove settings written by a newer version.

I reproduced three distinct ways this happens.

| Case | Command and result |
|---|---|
| A second writer changes context while the settings window is open. Click only Live. | U — `disk context false`, then `Saved to settings.json ... use_context = true` |
| A valid settings file containing `context:false` and `future:"keep"` cannot be read, but its parent allows replacement. Save defaults. | U — `unreadable Broken None Ok`. Both original values disappear. |
| A valid unknown numeric field contains `18446744073709551615`. Load and save unchanged. | C — load `Ok`, saved `"future": -1`, reload `Ok` |

The first case follows from replacing all four known fields from a stale UI snapshot. The second follows from treating every read failure as absence when saving. The third follows from decoding and reserializing an unknown value through a narrower numeric representation.

Ordinary nested unknown fields, escaped emoji and `1e-10` round-tripped successfully.

**Proposed fix.**

- Track the fields changed by the current UI action and merge them into the latest readable document.
- Distinguish a missing file, an explicitly replaceable malformed file and an I/O failure. Refuse to overwrite a file whose contents could not be read.
- Preserve unknown JSON values losslessly, including numeric lexemes outside the native signed range. Retain the sibling temporary file, checked write, sync, close and atomic rename.

**Regression.** Run two independent settings snapshots against one temporary file, inject read failure and round-trip large integer, decimal, string, array and object values. Compare unrelated values before and after each save, and require that a refused save leaves the original bytes intact.

## LP15: The panel and engine disagree about what digit 1 selects

**Kind** bug · **Severity** medium · **Reproduced** yes, across the two existing APIs

**Files** `panel/panel_darwin.odin:364–414,665–685`, `panel/layout.odin:284–303`, `engine/session_keys.odin:338–344,722–736`

**What the user sees.** A numbered candidate can differ from the candidate inserted by its digit. Scrolling can also leave the page indicator on the preceding page.

**Steps.** Type `こう`, open candidates, populate the panel with the engine's list and move down nine times in both. Compare the first visible numbered row with the engine's response to `1`, Return.

**Evidence.** U, `ui/main.odin:64–90`.

```text
focus 9 9 label 1 1 高 index 9 校
insert 校
```

Both cursors agree on index 9. The sliding panel viewport starts at index 1, while the engine computes a fixed nine-row page starting at index 9.

A separate 18-row scroll gives:

```text
page = 1, total_pages = 2, first_visible = 9,
visible_count = 9, total_rows = 18, cursor = 0
```

The panel now displays rows 10–18 with a `1/2` indicator.

S06 is responsible for connecting the panel. These are conflicting behaviors in the already implemented selection APIs, which S06 needs to reconcile.

**Proposed fix.** Establish one authoritative visible-row-to-candidate mapping. Route digit and pointer choices through that mapping and `session_choose`, with a consistent keyboard-only mapping when drawing fails. Make the page indicator reflect the displayed viewport or keep the cursor and viewport on the same defined page.

**Regression.** Compare the rendered digit, clicked index and inserted surface after each Down, Page Down and wheel movement. Include partial final pages, disabled rows and rendering failure.

## LP16: The model page reports truncated weights as installed

**Kind** bug · **Severity** low · **Reproduced** yes

**Files** `app/konbu-ui/scene.odin:239–248,514–533`, `model/fetch/fetch.odin:304–353`, `model/zenz/weights.odin:330–357`

**What the user sees.** A model that cannot open is labeled Installed and offered for Re-download.

**Steps.** Under the temporary `KONBU_HOME`, write a 48-byte `konbu.weights` with the expected adapter name at byte 16. Refresh the Models tab and call the adapter's existing weight opener.

**Evidence.** U, `ui/main.odin:37–47`.

```text
truncated true true Bad_Format
```

The installation detector reads only the adapter-name prefix. The real opener rejects the file before mapping its header.

**Proposed fix.** Share a bounded metadata validation procedure with the adapter. Check minimum size, magic, version, adapter identity and declared section bounds without loading all weights on the UI thread. Distinguish missing, invalid and installed states.

**Regression.** Exercise missing, truncated, wrong-version, wrong-adapter and valid tiny weights. Compare the displayed state with the adapter's metadata result.

## LP17: Resizing the settings window hides controls and model disclosure

**Kind** bug · **Severity** low · **Reproduced** yes, in scene layout

**Files** `app/konbu-ui/main.odin:85–98,195–202`, `app/konbu-ui/scene.odin:410–474,493–554,605–638`

**What the user sees.** In a smaller resizable window, the punctuation controls and save message are inaccessible. The second model's Download button can remain available while its source is outside the visible window.

**Steps.** Rebuild the settings and model scenes at the default width and a height of 320 points.

**Evidence.** U, `ui/main.odin:27–36`.

```text
height 320 punctuation y 372
height 320 second download 236 30
y 296 Licence: ...
y 320 Source: ...
y 342 Repository: ...
```

The layout uses fixed vertical positions. The window is resizable and the page has no scrolling mechanism. The default 720×560 scene contains both models with licence, size and source labels.

**Proposed fix.** Use a scrollable content area or enforce an appropriate minimum content size through gekko. Include the warning banner and download progress/error states when determining the required height.

**Regression.** At multiple window dimensions, verify that every enabled control and required disclosure can be reached, including broken settings and active or failed downloads. Use geometry and hit testing in addition to label existence.

## Checked and right

- **Ordinary insertion order.** A 55-kana sequence crossed the prefix limit and finished with exactly 55 characters, two insertions and no mark.
- **Focus commits.** Pending `n` became `ん`, pending `k` remained `k`, and ordinary deactivation committed each once.
- **Independent controllers.** Interleaving `kyou` and `hashi` through separate sessions produced `今日` and `橋`.
- **Ordinary cancellation.** Live Escape exposed `きょう`, the second Escape cleared it, and ordinary Backspace cleared a one-character mark.
- **Command handling.** The ordinary unused Command shortcut committed `今日`, returned pass-through and left no mark. Tab and the tested function key passed through.
- **UTF-16 marked positions.** A supplementary character occupied two UTF-16 units, with the cursor at offset 2. The ordinary context test correctly placed a subsequent mark after an emoji and Japanese character.
- **Document access.** Unsupported clients and the Word exclusion made zero selection calls in the corresponding probes. Unwritten `actualRange` prevented undo without changing the document.
- **Settings parsing.** Malformed, truncated and concatenated JSON objects returned defaults with `Broken`. Ordinary unknown nested fields and Unicode strings survived save.
- **Model page baseline.** Both catalogue entries and their licence, size and source labels were present at the default dimensions.
- **Performance and maintainability.** I found no measured reason to replace the persistent panel renderer or the main-thread session table. The repeated interpretation of candidate positions and the inconsistent handling of client-effect outcomes are better addressed by the functional repairs above.

## Not checked

- Installation, input-source registration, an operating IMKServer, real application focus ordering, real keyboard layouts and visible window compositing.
- Real model downloads, network behavior, live worker-to-controller ranking and the unfinished S06, S08, S10 and S11 integrations. I excluded missing features assigned to those slices.
- Whether actual applications generate the nested callback ordering in LP6 or the inactive event ordering in LP8. Both were reproduced with the real controller and injected client behavior.
- Full test, coverage, sanitizer and benchmark suites, as requested. The frozen checkout has no Git commit history available for a precise changed-lines comparison against the earlier review.
- The default Odin scratch destination was unavailable inside the sandbox. Automatic approval review rejected an escalated placement retry. I used the supported `ODIN_BUILD_ROOT` override under the permitted review directory and completed both probes there. All foreground probes exited, and the download test explicitly joined its worker. A separate process-list check was denied by the sandbox.
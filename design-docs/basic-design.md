# konbu basic design

Basic design for the requirements in [requirements.md](requirements.md). The evidence for
every choice is in [research.md](research.md); section numbers below written as "research N"
point there. Date: 2026-12-27.

This document settles the eight design questions and ends with the architecture, the
packages, the numeric targets, the risks and the rejected alternatives. Items that depend on
something not yet measured are marked **spike**: the implementation plan must run that
experiment before building on it.

## 1. Principles

1. The dictionary engine answers every keystroke by itself, in well under a millisecond. The
   model only improves a result that is already on screen. (R6)
2. The model never writes text. It ranks candidates that the lattice produced. A candidate's
   reading is the typed reading by construction. (R3, question 4)
3. One working path per feature. Compression schemes, extra rewriters, learning and a second
   UI path are left out until a measurement asks for them.
4. Everything that can be written over integers and fixed arrays lives in pure packages that
   Raven can extract. Floating-point, Objective-C and IO stay at the edges. (R9)

## 2. Conversion engine (question 1, R1)

The engine is written in Odin. No Mozc code is linked. The measured plain port needs
microseconds per conversion (research 2.3), so the condition in R1 for considering FFI is not
met.

### 2.1 Mozc features: ported, improved or left out

| Mozc feature | Decision | Reason |
|---|---|---|
| Dictionary entries, POS ids, connection matrix as data | **Ported** as data | They carry most of the quality: 70.4% top-1 with nothing else |
| Common-prefix lookup into a lattice | **Ported**, with a hash table of keys in place of LOUDS tries | One probe per prefix length, at most 33; simpler than rank/select; measured fast enough |
| Fallback nodes: single character, digits, runs of Latin or katakana | **Ported**, and **improved**: such nodes are marked *protected* and keep their surface in every candidate | Needed for coverage of any input; protection serves question 4 |
| Cost = word cost + connection cost | **Ported** | Core of the model |
| Prefix and suffix penalties (`boundary.def`) | **Ported** | Small table, part of Mozc's quality |
| Segmenter table (`segmenter.def`) | **Ported** | Gives the segment boundaries for display, focus and stability |
| Viterbi | **Ported**, over the whole reading in one pass | Mozc's per-segment variant exists for its constraints; one pass is enough here |
| History node for the left context | **Ported** in reduced form: the POS id of the last committed word is the left id of BOS | Cheap context for the dictionary. The compound-overlap lookup is left out |
| N-best by backward A* | **Improved**: whole-sentence N-best (16) with the exact Viterbi heuristic, plus a search under a surface-prefix constraint | The model needs whole-sentence candidates; the constraint serves the second search of section 5 |
| Candidate filter (cost offsets, duplicate removal) | **Ported** in part: duplicates, the cost-offset rule, structure-cost rule | Keeps junk out of the candidate list. The compound and number heuristics are left out until the evaluation shows a need |
| Segment candidates (per segment N-best with boundary modes) | **Ported** for classic conversion: candidates of the focused segment with fixed neighbours | Needed for the candidate panel |
| Resizing a segment, fixed boundaries and values | **Ported** as lattice constraints | Classic conversion and the stability rule use them |
| Key corrector (んあ → んな and so on) | **Left out** | Mixes typing repair into conversion. Revisit with evaluation data |
| Kana-modifier-insensitive expansion | **Left out** | Mobile feature |
| Prediction, suggestion, zero query | **Left out** | Not required. Live conversion replaces their purpose |
| Rewriters: transliterations (hiragana, katakana, half-width, Latin) | **Ported** as candidates appended to a segment's list | Expected by every user |
| Rewriters: number forms, symbols, single kanji | **Ported later**, after their data and licences are read (research 2.1) | Sources and data were absent from the clone |
| Rewriters: collocation | **Left out** | The open data has 40 phrases. The model does this job |
| Rewriters: user segment and boundary history (learning) | **Left out of the first version** | Persistent typing history is a privacy and assurance topic of its own |
| Rewriters: date, emoji, emoticon, calculator, zip code, usage, unicode, commands | **Left out** | Not needed for the quality goals |
| User dictionary, suppression dictionary | **Left out of the first version** | Not required |
| Binary format (LOUDS, packed tokens, sparse connection rows) | **Left out**, replaced by the flat file of 2.2 | About twice the size, a fraction of the code, no unpacking |
| Incremental lattice while typing | **Improved** (Mozc has none): typing at the end appends columns to the lattice, because nodes that end before the old end do not change | Only where the last key did not change earlier kana. Otherwise rebuild, which costs microseconds |

### 2.2 Compiled dictionary

A command-line tool written in Odin (`konbu-dict`) reads Mozc's text files and writes one
file, `konbu.dict`. The tool runs at build time. The file is not committed.

Sections, all little-endian, page-aligned, with a header holding a magic, a format version,
the SHA-256 of the inputs, and offset and length per section:

| Section | Content | Estimated size |
|---|---|---:|
| Key bytes | keys as one byte per kana (a fixed mapping; other characters escaped), with `u32` offsets | 7.7 MB |
| Key hash table | open addressing, 2²⁰ slots of (`u32` fingerprint, `u32` key index) | 8.4 MB |
| Token array | per entry 8 bytes: left id 12 bits, right id 12 bits, cost 16 bits, value index 24 bits; entries of one key contiguous, sorted by cost | 10.3 MB |
| Value pool | UTF-8 surfaces, deduplicated, with `u32` offsets | 17.3 MB |
| Reverse index | hash table from value to its entries, for section 7 | about 8 MB |
| Connection matrix | dense `i16`, 2672 × 2672 | 14.3 MB |
| Segmenter bits, penalties, POS classes | bit table and small arrays | 0.9 MB |

Expected: **65–70 MB** on disk, mapped read-only with `mmap`. Start-up is the mapping plus a
header check: the target is under 5 ms, against 250 ms for parsing the text (research 2.3).
Resident memory is the touched pages. The connection matrix is dense so that a lookup is one
load. A mapped slice is borrowed from the mapping and never freed by its users; the package
that opens the file owns the mapping until shutdown.

The licence notices required by the dictionary's sources are copied into the bundle.

### 2.3 Expected latency

*Measured* with the plain port on readings up to 23 kana: lattice and Viterbi p50 0.009 ms,
p99 0.066 ms; 16-best p50 0.014 ms, p99 0.151 ms. The design adds the segmenter, the
penalties and the filter, which are table lookups. Target in section 11.

## 3. Model (question 2, R2, R7)

### 3.1 Choice

**Default: zenz-v3.5-xsmall.** It is the only candidate whose rescoring of 16 candidates fits
between keystrokes (reference p50 11.6 ms, p99 32 ms on a loaded machine, research 3.3), it
is the smallest download with full-precision weights (62 MB), its reference implementation
is 400 lines, and it accepts text after the cursor (U+EE07), which R2 and R5 need. Its
weakness is the smallest quality gain of the group (+8.8 points on Mozc's rows, +27.8 on the
context cases).

**Second family: nagamochi-v1-stage2.** Best measured quality (+16.9 points), weights under
Apache-2.0 with an explicit licence file, and an architecture (RWKV-7, recurrent state) that
shares nothing with the default model except the tokenizer. It is opt-in: 199 MB of weights
and about 11 times the compute.

Not chosen: zenz-v3.2 (older, slower and weaker than v3.5 at xsmall; no better than nagamochi
at small), jinen-v2 (needs NFKC, which rewrites what the user typed, and a second tokenizer),
genmai (not measured, 362 MB). mitsume-v1 is recorded as the candidate to examine next: it
scores lattice paths, is Apache-2.0 and claims 90% on AJIMEE at 10 M parameters. It was not
run, and it is tied to its own lexicon.

### 3.2 Licences and distribution

konbu bundles no model and commits none. The owner runs
`konbu-model fetch <name>`, which downloads the files of a pinned revision from Hugging Face
into `~/Library/Application Support/konbu/models/<name>/` (the command is documented; the
agent never runs it against `~/Library`; in development the target is `.raven/models`),
checks SHA-256, and converts the weights once into konbu's layout next to them. The request
carries no user data.

- zenz-v3.5-xsmall: CC BY-SA 4.0 by its metadata tag only, no licence file. Download by the
  user is fine. Bundling would need attribution, share-alike on the converted file, and
  should have the author's confirmation.
- nagamochi: no licence in the metadata, an explicit `LICENSE` file (Apache-2.0 weights,
  CC BY-SA 4.0 tokenizer). Bundling would be possible with notices. It is still downloaded.
- Tokenizer files are read from the download.

The model list is a checked-in table: name, repository, revision, files, SHA-256, licence
text as published, adapter name.

### 3.3 Prompt

For both models the prompt is built from: left context (at most 40 characters, within the
current paragraph), right context (at most 40 characters, up to the end of the sentence),
the reading in katakana, and the output marker. Space becomes U+3000 and newlines are
removed, as in Zenzai. nagamochi's history records and reference text are not used in the
first version.

## 4. Inference in Odin (question 3, R7)

### 4.1 Adapter interface

One small package, `model`, defines the interface. The engine sees nothing else.

```
Adapter :: struct {                       // a table of procedures plus an opaque handle
    open:    proc(dir: string, allocator) -> (Handle, Error),
    close:   proc(Handle),
    info:    proc(Handle) -> Info,         // name, max context, token limits
    score:   proc(Handle, Request, ^Cancel, []Score) -> Status,
}
Request :: struct {
    left, right: string,                   // text around the cursor
    reading:     string,                   // hiragana
    candidates:  []string,                 // surfaces from the lattice, at most 16
    deadline_ns: i64,
}
Score :: struct {
    log_prob:      f32,                    // of the whole candidate including the end token
    diverge_at:    i32,                    // byte offset where the model's best token left this candidate, or -1
    diverge_token: [8]u8,                  // bytes of the token the model preferred there
    diverge_len:   u8,
}
Status :: enum { Invalid, Done, Cancelled, Deadline, Failed }   // the zero value is not success
```

Tokens, key/value caches, recurrent state, Metal objects and thread pools are all behind the
handle. The interface has no word about them.

The boundary is real when all of these hold, and each is a check:

1. Two adapters with different architectures and different reuse mechanisms (key/value cache
   against recurrent state snapshots) pass the same conformance suite: equal results for
   repeated calls, equal results with and without reused state within tolerance, a cancelled
   call returns `Cancelled` within its bound, a passed deadline returns `Deadline`.
2. A third, table-driven fake adapter drives the engine in tests and Quint replays.
3. `verify:packages` forbids the engine, session and IMK packages from importing any adapter
   package, and forbids adapters from importing each other.
4. Nothing shared is written in advance. Code moves into a common package only when the
   second adapter needs the same lines.

### 4.2 Engine for zenz-hc4

Layers as listed in research 4.1. Fixed shapes: width 256, 8 layers, 4 streams, 8 query and 2
key heads of 32, FFN 512, 8 experts in layers 3, 5, 7, n-gram tables of 131,072, 524,288 and
262,144 rows, context 256 tokens.

- **Weights.** `konbu-model` reads the BF16 safetensors and writes one file per model in
  konbu's own layout: matrices as `f32` (exact from BF16), n-gram tables as `f16`, every
  tensor page-aligned, a header with shapes and the SHA-256 of the source. About 92 MB,
  mapped read-only. **No quantization scheme is implemented.** Only one expert of eight is
  touched per token in the expert layers, so the resident part is smaller than the file.
- **Tokenizer.** Byte-level BPE over the 6,000-token vocabulary, built from `vocab.json` and
  `merges.txt`. **Spike:** confirm on a corpus that tokenization equals the reference's
  `gpt2-small-japanese-char` pre-tokenizer (merges inside one character only).
- **Request as a trie.** The prompt tokens extend the cached prefix. The candidates are
  merged into a token trie so that shared prefixes are computed once. The trie is processed
  level by level; each level is one batch of rows for the matrix kernels.
- **Reuse while typing.** The cache holds, per prompt token, the keys and values of the 8
  layers (2 heads × 32 × 2 per layer) and the token ids (the n-gram hash needs the last 6).
  Left and right context stand before the reading in the prompt, so typing at the end only
  appends. On a request the adapter keeps the longest common token prefix with the previous
  prompt and drops the rest. Candidate rows are never cached. A context change (commit,
  cursor move) resets the cache. Memory is bounded by 256 tokens × 8 layers × 128 × 4 bytes
  = 1 MB.
- **Backends, chosen by measurement.** R7 names Metal as the main target and tells us to use
  the CPU for a step where it is measured faster. For this model's sizes that is every step
  measured so far (research 4.2): a command buffer costs 145 µs before any work, one row of
  a forward pass costs 373 µs of GPU time against 59 µs with Accelerate, and at 64 rows
  Accelerate is still 4 times faster than the naive shader. Therefore:
  - the **reference path** is plain Odin (`core:simd`), one thread, used for correctness
    tests and as the fallback;
  - the **default path** for zenz-hc4 uses Accelerate's `cblas_sgemm` for the matrix
    products, with everything else in Odin;
  - the **Metal path** is written for the batched candidate levels (one command buffer per
    request, shaders fixed to these shapes, half floats, shared buffers that wrap the mapped
    weights without a copy, unretained references), and is switched on per step only where
    the benchmark command shows it faster on the target machine, including the first request
    after idle.
  This is the point where the measurements and the wording of R7 pull apart. It is listed as
  an owner decision in section 12.
- **Start.** The model is opened on the worker thread after the first key of a session.
  Typing does not wait for it. Until it is ready, results are the dictionary's.

### 4.3 Engine for RWKV-7 (second family)

Weights as `f16` (199 MB mapped), used directly as half floats on Metal. Reuse is a state
snapshot (2.4 MB) at the end of the prompt; candidates advance copies of it. One Metal
command buffer per request advances all candidate rows of a trie level together, because for
width 768 a batch is 14 times faster on Metal while a single token is slower (research 3.3).
The CPU reference path in Odin exists for correctness and fallback. It is built only after
the default model works end to end.

### 4.4 Libraries through FFI

| Library | Used for | Licence | Shipped size | Build cost |
|---|---|---|---|---|
| Accelerate.framework (system) | `cblas_sgemm` in the default model's CPU path | part of macOS | none | one `foreign import` |
| Metal.framework, Foundation, AppKit, InputMethodKit, Carbon (system) | GPU, UI, input method | part of macOS | none | Odin's bindings and gekko |

No third-party C or Rust library is used. llama.cpp is built under `.raven` only, as the
reference.

### 4.5 Worker, cancellation, budget, fallback

- One worker thread owns the adapter handle. It is started with a value, checked for nil,
  and joined before its data is freed, as the safety guide requires.
- The main thread publishes requests into a **latest-only slot** under a mutex: a new request
  replaces an unstarted one. Each request carries a **generation** number.
- **Cancellation** is an atomic flag the adapter checks between trie levels (CPU) or before
  committing a command buffer (Metal). A committed Metal buffer is allowed to finish and its
  result is dropped.
- **Deadline:** 60 ms from the keystroke. When it passes, the adapter returns `Deadline`.
- The worker hands a result to the main thread with `dispatch_async_f` on the main queue and
  a heap-allocated result that the main thread frees. The main thread applies it only if its
  generation is the current one.
- **Fallback:** the dictionary result is already displayed. On `Cancelled`, `Deadline`,
  `Failed` or a stale generation nothing changes. Three failures in a row switch the model
  off for the session and show it in the menu.

### 4.6 Checking against reference logits

Under `.raven`: the reference llama.cpp build and a full-precision GGUF converted from the
same safetensors with the reference's converter. A command `mise run model:parity` compares,
for a checked-in corpus of prompts: token ids, logits at every position within a tolerance,
argmax tokens, and candidate log-probabilities; and the same with reused state against from
scratch. The tolerance is set once from the first run of the plain Odin path and is not
raised afterwards. The Accelerate and Metal paths are compared against the Odin path with
their own tolerance. The command is not part of `mise run test`, because it needs the
downloads. `mise run test` runs the adapters on a tiny synthetic weight file with known
outputs.

## 5. Keeping the model from inventing text (question 4, R3)

1. **Candidates come from the lattice.** Every candidate is a path of dictionary and fallback
   nodes whose spans cover the reading exactly. This is an invariant of the path builder and
   a Lean target.
2. **The model ranks.** Final order is by
   `log p_model(candidate) − λ · cost(candidate) / 500`, with λ = 0.3 as the start value.
   Pure model ranking is rejected: it broke 29–55 of 307 correct results (research 3.3).
3. **Second search under a prefix constraint.** When the best-scored candidate reports a
   divergence (the model preferred another token at some position), the engine searches the
   lattice again for the best paths whose surface starts with the agreed prefix plus that
   token, and scores those. At most 2 extra rounds. If the lattice has no such path, the
   model's wish is ignored. This reaches results outside the first 16 without ever taking
   text from the model.
4. **Protected spans.** Digits, Latin letters, symbols and any character the composer passes
   through unconverted become nodes flagged *protected*. Their surface is identical in every
   candidate, except for width variants that the transliteration rewriter offers in classic
   conversion. The check "all candidates agree on protected spans" runs before scoring.
5. **Names.** If the dictionary's best path contains a node with a proper-noun POS (person,
   place, organisation ranges of `id.def`), a candidate that replaces that node must win by
   an additional margin of 3.0 in log-probability. The value is a start and is tuned on the
   evaluation set, where names get their own category.
6. **A changed model cannot change these guarantees**, because they hold before and after
   the adapter.

## 6. Live conversion (question 5, R4)

Live conversion is the default mode. Classic conversion is reached with Space.

- **When conversion runs.** On every key. The composer updates the reading, the engine
  converts synchronously, the marked text is updated in the same event. No timer.
  A model request for the same generation is published afterwards.
- **Short input and particles.** A reading shorter than 2 kana stays kana (「に」, 「を」,
  「が」, 「は」 are not turned into 「二」, 「尾」 and so on). A trailing incomplete romaji
  sequence is shown as typed and is not part of the reading. A display tail consisting of the
  small っ produced by a doubled consonant waits for the next key.
- **Stability.** The displayed result is a list of segments. A segment becomes **settled**
  when at least 4 kana of reading follow it and it was unchanged in two consecutive results.
  Settled segments become fixed-value constraints for later conversions, so the dictionary
  cannot change them. Kept spans are always whole segments. A model result may change
  settled segments only once per segment and only before the user has typed 8 more kana past
  it. Text that changes far behind the cursor is what makes live conversion unpleasant.
- **Model revisions.** A model result for the current generation replaces the unsettled
  tail, at most once per keystroke. The evaluation measures how often displayed text changes
  after it was first shown.
- **Commit rules.**
  - Enter commits what is displayed.
  - A sentence-ending character (。 ？ ！ and their half-width forms) followed by one more
    key commits everything up to and including that character.
  - When the reading exceeds 40 kana, the oldest settled segments are committed until 24
    remain. This bounds the lattice and the prompt.
  - Committed text becomes left context.
  - A change of input mode, a click elsewhere or `commitComposition:` from the client
    commits what is displayed.
- **Editing.** Backspace removes the last kana; the last segment falls back to its reading
  and converts again with the next key. Escape turns the whole composition back to kana; a
  second Escape clears it. Space opens the candidates of the focused segment (classic
  conversion): arrows move the focus, Shift + arrows resize, digits or Enter choose. A
  chosen candidate is a fixed-value constraint and the model does not override it.
- **Undo.** After a commit, Control + Backspace restores the composition as it was before
  the commit: konbu reads back the committed range, and only if the text there is still what
  it committed, replaces it with the marked text (`setMarkedText:…replacementRange:`). If the
  client reports no selection (`NSNotFound`) or the text differs, undo does nothing. The
  application's own undo is not touched.
- **Password fields.** When `IsSecureEventInputEnabled()` is true: no surrounding text is
  read, no model request is made, nothing is logged, keys pass through as direct input.

## 7. Misconversion detection in a selection (question 6, R5)

Started from the input method's menu or a shortcut while text is selected.

1. **Get the selection.** `selectedRange`; if the location is `NSNotFound` or the length is
   0, or the client is on the deny list (Microsoft Word, Excel, PowerPoint, where Mozc found
   `selectedRange` to crash), go to the fallback. Read the text with
   `stringFromRange:actualRange:`, and up to 40 characters before and after it. Limit: 2,000
   characters; longer selections are refused with a message.
2. **Recover the reading.** Split the text into sentences. For each sentence run a Viterbi
   over the *surface* with the reverse index (value → entries), the same costs and the same
   connection matrix. The result is a segmentation with one entry, and therefore one reading,
   per segment. Characters with no entry (Latin, digits, symbols, unknown words) form
   protected segments that are never changed. The reading is a best guess, and the user
   interface says so.
3. **Score.** One model request per sentence with the original surface as the first
   candidate and the lattice N-best for the recovered reading as the others, with the text
   before and after the sentence as context. For every segment where the original differs
   from the best-scored candidate, compute the gain: the log-probability difference between
   the two whole-sentence candidates that differ only in that segment.
4. **Findings.** A finding is (range in UTF-16 units of the document, original, proposal,
   gain, alternatives). gain ≥ 2.0 is a **suggestion**. gain ≥ 5.0, with a dictionary cost
   of the proposal not worse than the original's by more than 1,000, is **eligible for
   automatic correction**. Both thresholds are start values to be tuned on the evaluation
   set, where false alarms on correct text are counted.
5. **The three offers.**
   - (a) *Suggestions*: a panel near the selection (`firstRectForCharacterRange:`) lists the
     findings; Enter applies the focused one.
   - (b) *Automatic correction*: one command applies all eligible findings.
   - (c) *Candidates*: for the focused finding the panel shows the other candidates of that
     segment.
6. **Replace.** Findings are applied from the last to the first with
   `insertText:replacementRange:`, so earlier ranges stay valid. Before each replacement the
   range is read back and must still contain the original text; otherwise that finding is
   skipped and reported. Only the finding's own range is replaced, so formatting elsewhere in
   the selection is untouched.
7. **Applications without support.** The same check runs in konbu's own window, opened from
   the menu: a gekko text field into which the user pastes text, with the same panel, and a
   button that copies the corrected text. konbu sends no events to other applications, so it
   never copies or pastes on the user's behalf.

## 8. InputMethodKit from Odin (question 7, R1, R8)

- **Process.** A background application (`LSBackgroundOnly`, `LSUIElement`). `main` creates
  the shared `NSApplication`, registers the controller class, creates the one `IMKServer`
  with `initWithName:controllerClass:delegateClass:`, and calls `[NSApp run]`.
- **Controller class.** Created at run time with `objc_allocateClassPair` as a subclass of
  `IMKInputController`, named `KonbuInputController`, with one ivar that points to the Odin
  session. Methods added with `class_addMethod`: `initWithServer:delegate:client:`,
  `handleEvent:client:`, `recognizedEvents:` (key down and flags changed),
  `activateServer:`, `deactivateServer:`, `commitComposition:`, `composedString:`,
  `originalString:`, `setValue:forTag:client:`, `menu`, `inputControllerWillClose` and
  `dealloc`. Each callback is `proc "c"`, sets `context`, opens an autorelease pool, checks
  that it runs on the main thread, and copies any `NSString` it needs into Odin memory
  before returning. The Odin session is heap-allocated, owned by the controller object and
  freed in `dealloc`.
- **Client calls** (all on the main thread, inside a callback or a main-queue hand-off):
  `setMarkedText:selectionRange:replacementRange:`, `insertText:replacementRange:`,
  `selectedRange`, `markedRange`, `stringFromRange:actualRange:`,
  `attributesForCharacterIndex:lineHeightRectangle:`, `firstRectForCharacterRange:actualRange:`,
  `bundleIdentifier`, `windowLevel`. Surrounding text is read only when no marked text
  exists, at most 40 characters on each side of the selection; `NSNotFound` anywhere means
  "no context". Mozc skips the read for documents over 1,000 characters; whether konbu
  needs such a limit is decided from the echo input method's behaviour in real applications.
- **Bundle.** `Konbu.app/Contents/{Info.plist, MacOS/konbu, Resources/{konbu.dict, icon,
  licenses/}}`, built under `.raven/app` or `bin`. Info.plist keys as in research 8:
  bundle identifier `dev.tacogips.inputmethod.konbu`, `InputMethodConnectionName`
  `dev.tacogips.inputmethod.konbu_Connection`, `InputMethodServerControllerClass`
  `KonbuInputController`, `NSPrincipalClass`, `TISIntendedLanguage` `ja`,
  `tsInputMethodCharacterRepertoireKey` (Hira, Kana, Hani, Latn), and two input modes
  (`com.apple.inputmethod.Japanese` and `com.apple.inputmethod.Roman`).
- **Signing.** Ad-hoc (`codesign -s -`) for local use, no sandbox, no entitlements.
  Notarization is a release topic.
- **Installation** is a documented sequence the owner runs: copy the bundle to
  `~/Library/Input Methods/`, then enable it in System Settings (or log out and in). No
  build step, test or agent copies there, registers an input source or selects one.
- **Candidate panel with gekko.** The panel shows candidates, the focused row, a short
  annotation and a page indicator. It must not take focus. gekko cannot do this today, so
  gekko gets general additions (to be made in `vendor/gekko`, following its AGENTS.md, and
  listed in `design-docs/gekko-changes.md` when made):
  1. a window kind for a borderless panel that never becomes key or main, does not activate
     the application, with a settable window level and a collection behaviour for all Spaces
     and full-screen windows;
  2. placement in screen coordinates: set the frame at open and while shown, and a query for
     the visible frame and scale of the screen that contains a point;
  3. a way to run a window session inside an application loop that gekko does not own
     (today `run` and `run_resident` both fail under a running loop);
  4. show, hide, move and resize of a live panel without tearing down its renderer;
  5. page moves in `popup.List`.
  Placement uses `popup.place` with the caret rectangle from the client; the list logic is
  `popup.List`; drawing is `scene_paint`. The panel's level is the client's `windowLevel`
  plus one.
  **Spike before anything else in the UI:** a gekko overlay panel shown from an IMK server
  process, with first-frame time and memory measured. If attaching to the running loop is
  not possible in gekko, the alternative is to drive the application with gekko's resident
  pump in place of `[NSApp run]`; whether InputMethodKit works under that pump is unknown.
- **Menu.** IMK's `menu` needs an `NSMenu`. gekko's `status_item` cannot return one. The
  second gekko addition under consideration is a small general menu builder that returns
  the native menu; until then the menu has the few fixed items built in the IMK package.
  This is the only UI not drawn by gekko and is recorded as a deviation from R8 to be closed.

## 9. Lean and Quint (question 8, R9)

### 9.1 What is covered

| Core logic | Package | Tool | Property |
|---|---|---|---|
| Composition and live-conversion state machine | `session` | Quint + replay | Displayed reading equals the composer's reading; settled segments change only by the rules of section 6; a stale generation is never applied; after commit the composition is empty |
| Request protocol (latest-only slot, generation, cancel, deadline) | `session` | Quint + replay | At most one result applied per generation; a result is applied only if current; every request ends in exactly one status |
| Correction flow (findings applied last to first, read-back check) | `correction` | Quint + replay | No replacement outside a finding's range; skipped when the text changed |
| Lattice paths | `lattice` | Lean | Every path returned covers the reading exactly once, in order (reading preserved); protected spans keep their surface |
| Viterbi | `lattice` | Lean | The returned cost equals the minimum over all paths, for the extracted bounded form; no overflow in cost sums |
| N-best | `lattice` | Lean | Results are distinct and in non-decreasing cost; the first equals the Viterbi path; a prefix-constrained result satisfies its constraint |
| Ranking | `rank` | Lean | The chosen candidate is one of the inputs; fixed-value and protected constraints hold for it; the fixed-point mixing has no overflow |
| Range arithmetic (UTF-8 and UTF-16 offsets, replacement ranges) | `ranges` | Lean | Conversions round-trip on boundaries; ranges stay inside the text |
| Dictionary lookup (hash probing, token ranges) | `dict` | Lean | Probing terminates; every index is in bounds (obligations) |

These packages use only fixed-width integers, enums, value structs, fixed arrays and
borrowed slices, so `raven-ir` can extract them. Scores cross into `rank` as fixed-point
integers.

**Not covered by Lean or Quint, and reported as such:** floating-point inference (covered by
reference parity, section 4.6), the tokenizer (reference comparison on a corpus), Objective-C
glue and gekko drawing (integration tests with a fake client), file formats (round-trip and
corruption tests). Quint replay samples executions and does not explore thread interleavings;
the worker hand-off is additionally run under the thread sanitizer.

### 9.2 How coverage is measured

A new command, `mise run coverage:formal`, prints a table and fails below the thresholds in a
checked-in file. It is built from Raven's existing primitives; Raven has no coverage command.

- **Scope**: the list of core packages is a checked-in file. Removing a package or lowering a
  threshold shows up in review as a change to that file.
- **Procedure coverage**: of all procedures in the core packages, the share that (a) extract
  with `raven-ir` and are fresh by `check-lean` / `check-quint`, and (b) are named in a
  theorem accepted by `raven-lean prove`, or are executed by a replayed Quint action (the
  replay driver counts hits per transition).
- **Obligation coverage**: obligations from `raven-ir obligations` that are discharged by a
  proved theorem, over all obligations.
- **Mutant score**: mutants of the core packages that a proof or a replay rejects, over all
  mutants.
- **Honesty line**: lines of code in core packages over lines in the whole product, so that
  a high percentage of a small core is visible for what it is.

Every implementation review runs the command and quotes its output.

## 10. Chosen architecture

```
 key event ─▶ imk (ObjC glue) ─▶ session (state machine, pure)
                                    │  reading
                                    ▼
                    composer ─▶ lattice + dict ─▶ candidates ─▶ rank ─▶ display plan
                                    ▲                    │               │
                                    │                    ▼               ▼
                              konbu.dict (mmap)     worker thread     imk: setMarkedText /
                                                    model.Adapter     insertText, panel (gekko)
                                                    ├ zenz_hc4  (Accelerate / Odin / Metal)
                                                    └ rwkv7     (Metal / Odin)
```

The main thread does everything except inference. One worker thread owns the model.

### 10.1 Packages

| Package | Responsibility | May import |
|---|---|---|
| `ranges` | UTF-8 / UTF-16 offsets and ranges, pure | nothing |
| `composer` | romaji and kana input to a reading, pure tables | `ranges` |
| `dict` | read-only view of `konbu.dict`: key lookup, tokens, connection, segmenter, reverse lookup; pure over borrowed slices | nothing |
| `dict_file` | `mmap`, header and checksum checks, ownership of the mapping | `dict` |
| `lattice` | lattice, Viterbi, N-best, constraints, segment candidates, pure | `dict` |
| `rank` | mixing of dictionary cost and model score, protection and name rules, pure | `lattice` |
| `session` | composition, live conversion, commit, undo, request protocol; pure state machine with explicit effects | `composer`, `lattice`, `rank`, `ranges` |
| `correction` | reading recovery, findings, replacement plan, pure | `dict`, `lattice`, `rank`, `ranges` |
| `model` | adapter interface, request and score types, fake adapter | nothing |
| `model_zenz_hc4` | tokenizer, weights view, layers, cache; CPU reference | `model` |
| `model_zenz_hc4/accel_darwin`, `/metal_darwin` | Accelerate and Metal kernels | `model_zenz_hc4`, system frameworks |
| `model_rwkv7`, `/metal_darwin` | second family | `model`, system frameworks |
| `worker` | thread, latest-only slot, cancellation, hand-off to the main queue | `model` |
| `imk_darwin` | controller class, client calls, secure input, menu | `session`, `correction`, `worker`, `panel`, `ranges`, system frameworks |
| `panel` | candidate and findings panel | gekko (`window`, `popup`, `scene_paint`, `text`), `ranges` |
| `app` (`src`) | `main`, wiring, model list | all of the above |
| `cmd/konbu-dict` | dictionary compiler | `dict` |
| `cmd/konbu-model` | fetch, verify, convert weights | `model_*` |
| `cmd/konbu-eval` | quality, latency and memory measurements (R10) | engine and model packages, never `imk_darwin` or `panel` |

Rules enforced by `verify:packages`: the pure packages (`ranges`, `composer`, `dict`,
`lattice`, `rank`, `session`, `correction`, `model`) import no system framework, no gekko and
no adapter; no package but `app` and the commands imports an adapter; adapters do not import
each other; only `imk_darwin`, `panel` and the `*_darwin` kernels import Apple frameworks.

### 10.2 Evaluation (R10)

`mise run eval` runs `konbu-eval` on a checked-in set and prints quality, latency
percentiles and peak memory. The set has categories: Mozc's regression rows (BSD-3-Clause,
with attribution), homophones decided only by context (written for konbu, at least 200,
each with left and where needed right context), names, numbers and Latin text, particles and
short input, and correct sentences for the false-alarm rate of section 7. AJIMEE-Bench is
added only after its licence is read. A separately built Mozc may be run as a baseline and
is never linked.

## 11. Numeric targets

Measured on the development machine (Apple M6) with the commands of 10.2, on a machine that
is otherwise idle. Today's numbers come from a loaded machine (research 1).

### Latency

| Target | Value | Reasoning |
|---|---|---|
| Engine time per keystroke (lattice, Viterbi, segments) | p50 ≤ 0.1 ms, p99 ≤ 1 ms | Measured plain port: p50 0.009, p99 0.066 ms; tables and constraints added; 10× margin |
| 16-best | p99 ≤ 2 ms | Measured p99 0.151, max 0.770 ms |
| Key event handled, including the client calls | p99 ≤ 8 ms | One 120 Hz frame; the engine uses a small part |
| Model rescoring request, default model, 16 candidates | p50 ≤ 8 ms, p95 ≤ 25 ms | Reference llama.cpp without prefix sharing: p50 11.6, p99 32 ms; predicted 2–5 ms with Accelerate |
| Deadline for a model request | 60 ms, then the dictionary result stands | About the gap between keys of a fast typist; nothing waits for it |
| First model request after 10 s idle | p95 ≤ 15 ms | Measured CPU 1–4 ms, Metal up to 10.4 ms |
| Dictionary open | ≤ 5 ms | Mapping and header check; parsing text took 250 ms |
| Process start to first key handled | ≤ 150 ms | Dictionary open plus class registration; the model loads later |
| Model open on the worker | ≤ 100 ms | Reference load 29–63 ms |
| Selection check, 400 characters | ≤ 500 ms | About 10 sentences, one request each |
| Second family (nagamochi) rescoring | p50 ≤ 40 ms on Metal | Reference: 4.7 ms per candidate on Metal one by one; batching expected to do better. Not yet shown |

### Memory

| Target | Value | Reasoning |
|---|---|---|
| `konbu.dict` | ≤ 72 MB file | Estimate 65–70 MB |
| Process without a model, typing | ≤ 40 MB footprint | Touched dictionary pages plus the session. gekko's share is unknown until the spike |
| Process with the default model | ≤ 110 MB footprint, of which ≤ 20 MB dirty for the model | 92 MB mapped weights of which a part is touched; cache 1 MB; reference footprint 28 MB with Q8 |
| Converted default model on disk | ≤ 100 MB | 92 MB estimate |

### Quality

| Target | Value | Reasoning |
|---|---|---|
| Output whose reading differs from the typed reading | 0 on the whole set | Invariant of section 5 |
| Protected spans changed | 0 | Invariant |
| Mozc regression rows, dictionary only, top-1 | ≥ 73% | Plain port 70.4%; Mozc itself 75.6%; penalties, segmenter and filter close part of the gap |
| Same, with the default model | ≥ 82% | Measured 79.2% with fixed λ and no second search; expected text is in the 16-best for 97.7% |
| Correct dictionary results broken by the model | ≤ 3% of rows | Pure rescoring broke 9–18%; mixing, margins and tuning must bring it down |
| Context homophones, default model | ≥ 70% top-1 and ≥ 25 points above dictionary only | Measured 66.7% against 38.9% on 18 cases; the real set has 200 or more |
| Same, second family | ≥ 78% | Measured 72.2% on 18 cases |
| Live conversion: characters changed after first shown, outside the last segment | ≤ 5% of typed characters | Stability rule of section 6; to be calibrated |
| Selection check: false alarms on correct sentences | ≤ 1 per 1,000 characters at the suggestion threshold; 0 automatic corrections of correct text in the set | Automatic correction must be conservative |
| Selection check: planted homophone errors found | ≥ 60% as suggestions | No prior measurement; a start value |

A target that is missed is reported as missed. It is changed only by the owner.

## 12. Risks and open decisions

| Risk | Effect | Mitigation |
|---|---|---|
| **Metal does not pay for the default model.** For width 256 every measured step is faster on the CPU | R7 calls Metal the main target | **Owner decision.** Recommended: keep zenz-v3.5-xsmall as default with the CPU path as default and Metal behind the benchmark gate, and let the second family be the Metal-first engine. The alternative is a wide default model (nagamochi) at 11× the compute and 199 MB |
| Accelerate is a system BLAS, not Odin code | R7 says "its own inference engine in Odin" | It is a kernel library in the sense of R7. The whole model is Odin; the plain Odin path stays complete. If the owner rejects it, a blocked multi-thread Odin kernel is needed and the latency target becomes p50 ≤ 25 ms |
| gekko cannot show a non-activating overlay panel under a foreign run loop | No candidate panel | Spike first. Five general gekko additions are listed in section 8 |
| InputMethodKit behaviour from a run-time class in Odin is unverified (nothing was installed) | Unknown defects | First implementation plan is a minimal echo input method built into `.raven/app`, which the owner installs and tries |
| Thin licence evidence for zenz models | Cannot bundle | Download by the owner; no bundling; ask the author before any bundled release |
| The default model's quality gain is modest | R3 only partly met | λ, margins and the second search are tuned on the evaluation set; the second family and mitsume are the next steps; the adapter boundary makes the swap cheap |
| Recovered readings of existing text are guesses | False findings in R5 | Conservative thresholds, read-back before replacing, automatic correction only above the high threshold, false-alarm target |
| `insertText:replacementRange:` support differs by application | Replacement fails or misplaces | Read-back check before and after; deny list; konbu's own window as fallback |
| Read-only mapped weights may not be wrappable by a Metal buffer | A copy of the weights on the Metal path | Test in the Metal spike; fall back to a private copy made once |
| Symbol, number and romaji data and their licences were not read | Composer and rewriters blocked | Read them at the start of the composer plan |
| Measurements were taken under load | Targets may be off | Repeat on an idle machine in the first implementation step; targets changed only by the owner |
| Tokenizer pre-tokenization assumed | Wrong tokens, wrong scores | Parity check against the reference on a corpus before any quality number is trusted |
| Formal coverage command does not exist yet | R9 unmeasured | It is an early implementation plan of its own; until it runs, coverage is reported as "not measured" |
| The evaluation set for context is 18 cases today | Quality claims weak | Build the 200-case set before tuning |

## 13. Rejected alternatives

| Alternative | Why rejected |
|---|---|
| Linking or calling Mozc's converter | R1 forbids it without a large measured benefit. The Odin port needs microseconds and 70% of the quality comes from the data |
| Mozc's binary dictionary format | Half the size for several times the code (LOUDS, rank/select, packed tokens, sparse matrix). Revisit only if 70 MB is a problem |
| Free generation by the model with validators afterwards (mozkey's nagamochi path) | Measured worse than rescoring for every model; 6–17% of outputs are outside the lattice's candidates; needs a growing list of repairs |
| Pure model ranking of the N-best | Breaks 29–55 of 307 correct results |
| Full Zenzai loop (up to 10 inference rounds per conversion) | Latency grows with rounds; one batched scoring plus at most 2 constrained rounds gives the same guarantee |
| llama.cpp, ggml, Core ML or the Metal 4 machine-learning encoder as the runtime | R7: no general runtime. The last two run Core ML packages |
| GGUF quantized weights (Q8_0, Q5_K) | Each scheme is code to write and to verify; full-precision weights of the default model are 62 MB to download |
| jinen-v2 as default | Requires NFKC, which rewrites the user's characters, and a SentencePiece tokenizer |
| zenz-v3.2-small or nagamochi as default | 9–11 times the compute; rescoring p50 108–132 ms on the CPU |
| A delay timer before live conversion (mozkey, 228 ms) | Needed there because conversion and correction are slow. Here the dictionary answers within the key event |
| Auto-commit after every segment | Removes the chance to revise with later context, which is the point of R2 |
| Synthesised copy and paste for applications without text access | Sends events to other applications, which the project rules forbid |
| A renderer process for the candidate window (Mozc) | A second process and IPC for one panel |
| `IMKCandidates` (the system candidate window) | R8: all UI uses gekko |
| Manual event pumping in place of `[NSApp run]` as the first choice | InputMethodKit under a manual pump is unverified. Kept as the fallback of the gekko spike |
| A third-party tokenizer or BLAS library | No real work saved for this vocabulary; Accelerate is already on the system |
| User dictionary and learning in the first version | Not required; persistent typing data needs its own design |

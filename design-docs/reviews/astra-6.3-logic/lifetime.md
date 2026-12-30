# Lifetime, threads, secure input and downloads

**Verdict.** I found eight problems: two medium, six low. Seven were reproduced in full; for LL1 the settings-window route was read, not run.

- **Medium:** an interrupted download leaves up to the full model size on disk for good (LL1), and konbu uses freed memory if a controller is closed inside a client call (LL2).
- **Good results:** the worker, the download manager and the Metal handles showed no lifetime or data-race defect. No failed, short, changed or cancelled download damaged an installed model.

The affected main sources (`imk/session_host.odin`, `imk/controller_darwin.odin`, `model/fetch/fetch.odin`, `model/bpe/bpe.odin`, `app/konbu-ui/download.odin`, `worker/worker.odin`) were identical in the main checkout when I compared them. I edited no project file.

## Reproduction

Everything is in `/Users/taco/gits/tacogips/konbu-lanes/astra/konbu/.raven/review/bugs-lifetime/`. Run from the checkout root in zsh:

```sh
source .raven/review/bugs-lifetime/env.sh
$p/imk-asan CASE            # close-read close-mark close-commit close-undo dealloc-off-main secure privacy
source $p/fetch.sh          # all download cases; local file:// only
```

| Item | Location |
|---|---|
| Controller probe: real controller, engine and dictionary, fake client, address sanitizer | `imk/main.odin`, `imk-*.log` |
| Download probe: real `fetch_model`, tiny model | `fetch/main.odin`, `fetch.sh`, `fetch.log` |
| Damaged token table | `patch.py`, `token.log` |
| Download manager under both sanitizers | `dl/main.odin`, `dl-address.log`, `dl-thread.log` |
| Worker tests under both sanitizers | `worker-address.log`, `worker-thread.log` |

Builds used `scripts/odin_flags.py` with `-o:none`. The `work-*` directories were deleted; `fetch.sh` makes the ones it needs again.

## LL1: An interrupted download leaves its files behind for good

**Severity** medium · **Reproduced** yes for the command line; the settings-window route is from the code

**Files** `model/fetch/fetch.odin:555-566` (staging directory and its `defer`), `423-446` (curl child), `cmd/konbu-model/main.odin:91`, `app/konbu-ui/main.odin:71-86,134-148`

**What the user sees.** Disk space disappears. Each interrupted attempt can leave up to 62 MB (zenz) or 200 MB (nagamochi) of source files, plus a partly converted file, in a hidden directory. Nothing removes it, not even a later successful download.

**Sequence.** Start `konbu-model fetch`, then press Ctrl-C, or let the process be killed. In the settings window, quitting from the Dock or logging out should do the same: konbu-ui installs no close hook, so `window_quit_requested` answers "terminate now" and the process exits without joining the worker. Command-W and Command-Q inside the window take the clean path.

**Evidence.** The second file was a FIFO, so the transfer was still running when the signal came.

```text
SIGTERM to the parent only:
  parent gone, curl child 18721:   18721     1 /usr/bin/curl
  ./.staging-18716-155975447541875/model.safetensors 22020
next successful fetch:
  ok=true ...
  ./konbu.weights 131072
  ./.staging-18716-155975447541875/model.safetensors 22020     <- still there
SIGINT:
  ./.staging-21406-155995713955875/model.safetensors 22020
```

If only the parent dies, curl lives on (parent 1) and keeps writing. Cleanup exists only as a `defer`, which a signal or `exit` skips.

**Proposed fix.**
- At the start of `fetch_model`, remove `.staging-<pid>-*` directories in that model's directory whose owner is gone. A lock file held with `flock` in the staging directory is safer than the pid, because pids are reused.
- In the command line tool, turn SIGINT and SIGTERM into the existing `cancel` flag.
- In konbu-ui, cancel and join the download when the application is asked to quit.

**Regression test.** Start a fetch that blocks on a FIFO, kill it, and fetch again. Require no `.staging-*` directory and no curl child. A second fetch that is still running must keep its staging directory.

## LL2: Closing a controller inside a client call makes konbu use freed memory

**Severity** medium · **Reproduced** yes, with an injected callback. I do not know whether a real application causes this order.

**Files** `imk/session_host.odin:285-304,375-427,432-516`, `imk/controller_darwin.odin:283-310,382-405,573-597`

**Relation to LP6.** LP6 reported duplicated text from a nested commit, and L2 covers nested calls "during a mark or an insertion". This finding adds the memory error and two places outside that wording: the context read at the start of a composition, and undo. Handle it in L2.

**What the user sees.** The input method can crash or corrupt its memory; the composition is lost.

**Sequence.** `session_handle_key` holds a `^Session_Entry` while it calls the client. If `inputControllerWillClose` or `dealloc` of the same controller runs during that call, `session_table_remove` frees the entry and its engine session. The outer call then goes on using both.

**Evidence.** Address sanitizer, one process per case, all `heap-use-after-free`:

| Close during | First bad access |
|---|---|
| `selectedRange` of the context read | write, `session_host.odin:487` |
| `setMarkedText` | read, `session_host.odin:504` |
| `insertText` in `commitComposition:` | read, `session_host.odin:122` |
| `selectedRange` of undo | write, `engine/session_keys.odin:294` |

**Proposed fix.** Count the callbacks in progress per entry. While the count is above zero, removal only takes the entry out of the table and marks it closed; the outermost callback frees it. After every client call, stop if the entry is closed. The strings in `Step_Output` borrow engine buffers, so nested keys and commits must also wait, as LP6 proposes.

**Regression test.** Put these four cases, plus the live toggle, into `imk/controller_darwin_test.odin` and run them with the address sanitizer. Require no report, no further client call after the close, and an empty table.

## LL3: Releasing a controller off the main thread leaves a dangling pointer in the session table

**Severity** low now, higher once S08 uses the lookup · **Reproduced** yes, by a forced release on another thread

**Files** `imk/controller_darwin.odin:201-224,600-617`

**What the user sees.** Today, only a leaked session. When model results arrive through `lookup_session_client`, the input method crashes.

**Sequence.** The last release happens on another thread without an earlier `inputControllerWillClose`. `imp_dealloc` clears the ivar but skips the table when it is not on the main thread. The entry stays, still active, with the pointer to the freed controller. The next lookup sends `client` to it.

**Evidence.**

```text
released on another thread; entry still in table: true active: true controller pointer kept: true
AddressSanitizer: SEGV ... in objc_msgSend+0x20
```

I found no evidence that InputMethodKit releases controllers this way. The code handles the case, but only half of it.

**Proposed fix.** Off the main thread, send the session id (not the controller) to the main queue and remove the entry there. That still leaves a short gap, so keep the controller as an Objective-C weak reference and load it with `objc_loadWeakRetained` in the lookup.

**Regression test.** The probe case: release on a second thread, drain the main queue, require an empty table and a lookup that returns false.

## LL4: Secure input is noticed only by keys that konbu translates

**Severity** low · **Reproduced** yes

**Files** `imk/controller_darwin.odin:304-307,513-552`, `imk/session_host.odin:318-341,440-453`

**What the user sees.** With secure input switched on during a composition, the marked text stays. The Live Conversion menu item still converts and shows marked text. Tab and function keys do not end the composition.

**Sequence.** Type `kyou`, switch secure input on, choose Live Conversion twice, press Tab, press F5, then type `x`.

**Evidence.**

```text
before secure: doc 左右今日 marked true
secure on, menu toggle 0 : setMarkedText calls 1 ... marked true engine secure false
secure on, menu toggle 1 : setMarkedText calls 2 ... marked true engine secure false
secure on, Tab used: false marked true engine secure false reading bytes 9
secure on, F5 used: false marked true engine secure false
secure on, x used: false doc 左右今日 marked false engine secure true reads 1
text kept in out_inserted: 今日
```

The secure check sits in `session_handle_key`. `imp_handle_event` returns earlier for keys it cannot translate, and the menu path has no check. The next ordinary key does the right thing: it commits, passes through and reads no context. The last line shows that the committed text then stays in the engine's output buffer while secure input is on.

**Proposed fix.** Move the check into one procedure, `enter_secure_if_needed`, and call it first in `imp_handle_event` (before translation), `session_toggle_live`, `session_set_mode` and `session_activate`. Under secure input the toggle may change the setting but must not touch the client. Clear `out_inserted` and `out_inserted_read` after the final commit has been applied. S08 needs the same check before it applies a model result.

**Regression test.** The sequence above with `setMarkedText` counted. Require one commit, then no client call and no remaining composition text.

## LL5: The 60-second limit works only when another key arrives

**Severity** low · **Reproduced** yes

**Files** `imk/session_host.odin:247-259,438`

**What the user sees.** Nothing directly. The last committed text and its reading stay in memory for as long as the field keeps focus and no key is pressed. Design 13 says they are cleared after 60 s.

**Evidence.** The clock was moved forward one hour and the main run loop was pumped:

```text
one hour later, no key: undo_available=true surface="秘密" reading="ひみつ"
composition open for an hour: has_context=true left="左右秘密"
```

Undo itself is safe, because the next key clears the text first. The second line is separate: `expire_privacy_if_needed` keeps the context of an open composition with no time limit.

**Proposed fix.** Set one main-queue timer when undo or context is stored. It carries the session id and a generation, and clears what has expired. Then either clear the context of an open composition too, or state the exception in design 13.

**Regression test.** Commit, advance the clock, fire the timer without a key, and require empty buffers. A timer from an older commit must not clear a newer one.

## LL6: A download has no limit in time or size

**Severity** low · **Reproduced** yes, with local files

**Files** `model/fetch/fetch.odin:426-435,461-514`

**What the user sees.** If the server stops sending but keeps the connection, progress stands still with no error. If the answer is far too long, it is written to disk in full before it is refused.

**Evidence.** A FIFO stood in for the stalled server:

```text
still waiting after 20 s
largest staged vocab.json seen: 419430400 bytes        (the manifest says 88)
size or SHA-256 mismatch for vocab.json
```

curl gets no `--connect-timeout`, `--speed-limit`/`--speed-time` or `--max-filesize`. Cancel does work during a stall: it returned after 1.51 s, with the request sent at 1.5 s.

**Proposed fix.** Add `--connect-timeout 30 --speed-limit 1 --speed-time 60`. The loop already reads the file size every 10 ms, so stop curl as soon as the size exceeds the manifest's. Do not rely on `--max-filesize` alone, because a server may not announce a length. The speed limit may not cover a blocked `file://` read, so also keep a "no growth" clock in the loop.

**Regression test.** With an injectable short limit, a FIFO source must fail with a clear message. An oversized source must stop near the expected size.

## LL7: One bad small file throws away the large verified one

**Severity** low · **Reproduced** yes

**Files** `model/fetch/fetch.odin:583-693,798-809`

**What the user sees.** For nagamochi, 199 MB arrive and pass the hash check, then `tokenizer.json` or `LICENSE` fails, or the user cancels during conversion. The next try downloads the 199 MB again.

**Evidence.** Three files, the last one wrong: files 1 and 2 passed verification, then `size or SHA-256 mismatch for merges.txt`. Afterwards the model directory contained no file. Verified files move to `source/` only after a successful conversion, and `model.safetensors` comes first in both manifest entries.

**Proposed fix.** Rename each file into `source/` right after its own check. This is safe because every later run checks size and hash again before using a file there. Resuming part of a file is not needed.

**Regression test.** Make the last file fail, repair it, fetch again, and require that the first files are not downloaded a second time. Repeat with a cancel during conversion.

## LL8: The check of the converted file misses two cases

**Severity** low · **Reproduced** yes

**Files** `model/bpe/bpe.odin:50-96`, `model/fetch/fetch.odin:738-742`, `model/zenz/weights_f16.odin:145`, `model/zenz/metal/encode_darwin.odin:759`, `cmd/konbu-model/main.odin:56-90`

**(a) Token ids are not checked.** `open_from_bytes` checks sizes and offsets, but not `byte_to_token` or `merged`. A damaged value opens normally and ends the process at the first request:

```text
byte_to_token[a] was 4 vocab 12         (set to 12, then to 5000000)
opened backend metal
encode_darwin.odin(759:48) Bounds check failed: 5000000 is out of range 0..<12     exit 133
```

The GPU has already used the id by then. In the input method this would end the whole process instead of falling back to the dictionary, as design 14 requires. A normal fetch does not produce such a file; it takes later damage on disk.

**(b) `--no-f16-matrices` installs a file the default backend refuses.** The fetch verifies only the CPU view:

```text
ok=true
open Bad_Format                    (Metal adapter)
opened backend accelerate
model page says installed: true
```

**Proposed fix.** (a) In `open_from_bytes`, require every `byte_to_token` and every used `left`, `right` and `merged` to be below `vocab_size`, or `NO_TOKEN` where that is allowed. (b) Remove the flag, or let the Metal adapter use its CPU path when only the f16 section is missing. After converting with f16 matrices, verify with `open_f16_weights` too. L7 should use the same check for "Installed".

**Regression test.** Damage one id of each kind and require `.Bad_Format` from both backends. Test the file without f16 matrices according to the choice made in (b).

## Checked and right

**Lifetime**
- `client_call.m` is built with ARC and `-fobjc-arc-exceptions`. Strings are copied out before the pool ends, and buffers are freed on the exception path.
- Client objects are never stored. Menu items, titles and events are balanced. Closing and then releasing a controller is harmless.
- Panel and overlay: rows are cloned, the view's back pointer is cleared before release, pixels are copied, and `on_click` runs last in its hook.
- Metal, both adapters: buffers are released before the mapping, and every return after encoding either never commits or waits for completion. Autorelease pools cover opening, scoring and closing. Caches and snapshots become valid only after a completed command buffer. No GPU memory tool was run.
- An installed model can be replaced while it is mapped, because the new file arrives by rename.

**Threads**
- The worker's 8 tests pass under the thread and the address sanitizer with no report. I found no lost wake-up, and no allocation, inference or framework call under the mutex.
- `download.odin`: 40 starts with cancels, restarts and a shutdown during a running download gave no report under either sanitizer.
- Neither the worker nor the download thread calls AppKit or InputMethodKit. There is one mutex per object, so no lock order to break.

**Secure input**
- An ordinary key under secure input commits the open composition once, passes through, clears undo and context, and reads nothing. Undo is unreachable.

**Downloads**
- Short, changed and oversized answers are refused. With an older model installed, the short answer left its weights unchanged.
- A write failure in curl (exit 23) or in the converter removed the staging directory and left the old weights unchanged. I simulated the full disk with a file size limit.
- Production allows only `https`. The weights are written, synced, closed, reopened for a check and then renamed.
- Header, section and tensor bounds are checked against the real file size before use.

## Not checked

- A live IMKServer, real applications and password fields, and the real order of close and dealloc callbacks (LL2, LL3).
- A real network, redirects, TLS errors, and a really full volume.
- Quitting konbu-ui from the Dock or by logging out (LL1).
- Metal with the real weights, GPU errors in the middle of a request, and memory over many model changes.
- Closing the panel from inside its own click callback. Nothing does this yet; S06 should avoid it.
- Results still queued on the main queue after the worker is destroyed. L6 already covers them.
- The full test and coverage suites, as asked. No process of mine is left running.

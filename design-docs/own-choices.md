# Own choices: design

Names of procedures are the anchors; line numbers are those of the version before this feature. All numbers come from
the **tuning half** only, with `genmai-90M` and `konbu.dict`, measured with prototypes that are not in the repository.
Rules, file format and limits for users: [docs/learning.md](../docs/learning.md).

Terms: 1 nat = 500 `lp500` = 500 dictionary cost = 5,000 units of `rank.mix`. **B** = best candidate of today's
ranking. **X** = another candidate. **Span** = smallest run of segments, on boundaries common to B and X, in which
their surfaces differ.

## 1. The rule

X replaces B only if all of this holds:

1. B and X are admissible for today's ranking, and neither is a generated candidate (those have no real dictionary cost).
2. Every span starts at or after `settled_end`; its reading and surfaces contain no ASCII, digits or letters (half or full width).
3. In **every** span `w(X) > w(B)`; `w` is the weight in the record (§4), 0 if absent.
4. **gap ≤ limit**: `gap = mix(B) − mix(X)`. If each span of X is a proper noun, `gap = mix_plain(B) − mix_plain(X)`, that is without the name margin on **both** sides.
5. **shift ≤ limit**: `shift = (lp500(B) + cost(B)) − (lp500(X) + cost(X))`.

Among the qualifying X: largest sum of `w(X) − w(B)`, then smallest `gap` as defined in 4, then lower index. None: B.

The limits depend on **how** X differs from B. K(s) is the sequence of characters of a span which are not kana;
kana here are exactly U+3041–U+3096 and U+30A1–U+30FE (so ー is kana, 々 is not):

| kind (the first which fits) | gap ≤ | shift ≤ |
|---|---|---|
| **name**: each span is a proper noun in both | 6 nats | 4 nats |
| **fewer kanji**: in each span K(X) is a subsequence of K(B): できる for 出来る, 子ども for 子供 | 6 | 1 |
| **more kanji**: in each span one of K(X), K(B) is a subsequence of the other: 下さい for ください, 身体 for 体 | 3 | 1 |
| **other word**: everything else, 橋/箸, 影/陰, 止める/停める | 6; **1** with document context | 1 |

If the composition is one segment without document context, the shift limit is 4 for every kind.
Document context = `has_context_text(left, right, context_range)`, with the range of the request. In integers: 1 nat = 5,000 for gap, 500 for shift.

**Why this works.** The dictionary cost is a prior which knows no context. So shift is how much *more* the model
speaks against X than the dictionary does, that is, what the sentence itself says. A context says *which word* is meant, but
hardly how a name or a word is spelled; hence the narrow limit only for other words. Both numbers are already there for
each scored candidate: **no second model pass**, no cache, no extra latency, no change in `worker/`.

Every row below was asked with a habit for exactly the other word, with the real key and record (§3, §4).
*Sentence*: open sentences without document context (49 + 24 fresh ones, written before the rule was run on them).
*In context*: the open word with the rest of its sentence as document context (66).
*Clear*: clear sentences turned (42 + 31). *Pairs*: rows of `context` turned by the opposite habit (124).
*Full*: rows of `mozc` (138) and `context` (124) turned by the full record with **all** 72 habits and the hostile user (§10).

| changed limit | word alone (78) | sentence | in context | clear | pairs | full |
|---|---|---|---|---|---|---|
| **chosen** | **59** | **27 + 16** | **35** | **1 + 1** | **0** | **0, 0** |
| one gap of 6 for all kinds (version 2) | 61 | 32 + 16 | 45 | 1 + 1 | 3 | 4, 2 |
| other word in context: gap 0.5 | 59 | 27 + 16 | 35 | 1 + 1 | 0 | 0, 0 |
| 1.5 | 59 | 27 + 16 | 36 | 1 + 1 | 0 | 0, 1 |
| 2 | 59 | 27 + 16 | 37 | 1 + 1 | 1 | 0, 1 |
| 3 | 59 | 27 + 16 | 41 | 1 + 1 | 3 | 0, 2 |
| more kanji: gap 2 | 57 | 26 + 16 | 31 | 1 + 1 | 0 | 0, 0 |
| 4 | 61 | 29 + 16 | 36 | 1 + 1 | 0 | 1, 0 |
| 6 | 61 | 32 + 16 | 37 | 1 + 1 | 0 | 4, 0 |
| the gaps of 6: 4 | 48 | 21 + 12 | 30 | 0 + 1 | 0 | 0, 0 |
| 5 | 52 | 24 + 13 | 32 | 0 + 1 | 0 | 0, 0 |
| 7 | 61 | 28 + 17 | 35 | 1 + 1 | 0 | 0, 0 |
| 8 | 66 | 28 + 17 | 35 | 1 + 1 | 0 | 1, 0 |
| shift of 1: 0 | 59 | 21 + 10 | 29 | 0 + 1 | 0 | 0, 0 |
| 0.5 | 59 | 25 + 12 | 33 | 0 + 1 | 0 | 0, 0 |
| 1.5 | 59 | 27 + 16 | 36 | 1 + 1 | 2 | 0, 0 |
| 2 | 59 | 30 + 16 | 40 | 1 + 1 | 2 | 1, 0 |
| wide shift of 4: 2 | 51 | 24 + 15 | 31 | 1 + 1 | 0 | 0, 0 |
| 3 | 55 | 26 + 16 | 33 | 1 + 1 | 0 | 0, 0 |
| 5 | 62 | 27 + 16 | 35 | 1 + 1 | 0 | 0, 0 |

- 6 stays below 7 nats, the margin at which Round 1 prunes the second model pass (`SELF_LM_PRUNE_MARGIN`). With context a pruned candidate can therefore never qualify. Without context a pruned score is still a pure function of the request, so the result stays deterministic.
- The price of the kinds: with document context 10 of 66 open words fewer than in version 2 (寂しい/淋しい, 硬い/堅い, 会う/逢う). Their score looks exactly like 止める/停める in `context`, so no limit can separate them. The Space list offers them as the next entry (§8).
- はしでごはんをたべる stays 箸 with and without document context for every habit; はし alone turns from 橋 to 端 (gap 2.1) and 箸 (3.4).

**Without a model** (`s.model_off`) only the dictionary is there and the left context is not seen. Conditions 1–3 stay.
4 and 5 become: `cost(X) − cost(B) ≤` **1,500**, and the composition is one segment **or** the kind is not *other word*.

| cost ≤ | word alone (78) | `context` turned (58, all one segment) | sentence: names (13) | spelling (26) | other word open (30) | other word clear, turned (38) |
|---|---|---|---|---|---|---|
| 500 | 24 | 18 | 5 | 10 | 1 | 10 |
| 1,000 | 48 | 33 | 12 | 15 | 12 | 20 |
| **1,500** | **64** | **44** | **13** | **20** | 22 | 25 |
| 2,500 | 76 | 56 | 13 | 24 | 29 | 33 |

In a sentence the dictionary cannot tell an open word from a clear one: at every limit it turns about as large a share of the clear ones as of the open ones (1,500: 25 of 38 and 22 of 30).
So there other words are never preferred, only offered in the Space list. This is decided. Of all sentences 7 open and 5 clear
ones are one segment and not in the sentence columns; one open and one clear row have no such candidate.
While a model is active the preference is *not* applied at the dictionary stage.

## 2. Where it enters, and why the guarantees stay

- `core/rank`, its proofs and all scores are unchanged. New core package `core/choice` holds the pure rule; new file `engine/own_choice.odin` calls it.
- **With a model**: at the start of `apply_pending_model_to_display` (`session_keys.odin:12`), the only way a model result reaches the display. `cand := s.pending_model_cand` becomes `cand := own_choice_pick(s)`, which returns that candidate or borrows one of `s.scored_cands`. All later checks (alignment with `settled_end`, brackets, coverage of the reading) then apply to it. Nothing is picked unless `s.scored_cands_gen == s.comp.gen`.
- **B** is the entry of `scored_cands` whose surface equals `pending_model_cand.surface`, not index 0. No such entry: no preference.
- `Scored_Candidate` gets `lp500`, `mix_plain` (score before the name margin is subtracted), `generated` and `admissible_now`. `record_scored_candidates` computes `admissible_now` with `effective_session_constraints`, so words protected by `decided_mixed` hold. It is a flag and not a filter, because filtering would change today's Space list. When a duplicate surface replaces an entry, all these fields are replaced with `score`; they are also copied in the merge loop.
- `scored_cands` holds at most 16 (round 1) + 5 (generated) + 8 (round 2) = 29 entries. `core/choice.MAX_ITEMS = 32`; more than that: no preference.
- `session_scores` and `session_add_generated` pass `has_context_text(left, right, context_range)`, the same call as in `effective_rank_params`, to `record_scored_candidates`, which stores it in `s.scored_has_context` together with the new list. `clear_scored_cands` resets it, and it is read only if `s.scored_cands_gen == s.comp.gen`.
- **Without a model**: in `prepare_conversion` (`session.odin:1081`) and the classic path, `top := res.candidates[pick]`. The order of `last_cands` stays.
- X is a member of an admitted list, so reading and protected parts hold. Without a gain the index of B is returned: an empty record gives today's result, byte for byte.
- No words outside the candidates are injected; the habit was among them in 59/60 short, 59/60 middle and 56/60 long sentences.
- **No flicker**: the result is a function of the input, the scores and the record, and the record does not change while a composition is open (§6).
- The range check (`correct/`, `imk/fix_host.odin`) does not pass through Session and gets no access; a test asserts that neither refers to the record.

**Lookups.** Order of the tests per candidate: gap, shift, spans, then the record. At most **64** lookups per decision;
equal (reading, surface) pairs are looked up once. Beyond 64, the remaining candidates do not qualify.
Measured by the review: 2.6 µs for 64 (limit 5 µs).

## 3. Key

`fingerprint = SipHash-2-4(seed, len(r) as u16 LE ‖ r ‖ s)`, 64 bit, seed 16 random bytes per installation.
`(r, s) = reduce(reading, surface)`, a pure function of these **two** strings, used alike for recording and lookup:

1. **Surface all hiragana** and equal to the reading: cut particles at the end (から まで を は が に で と も の へ) again and again while 2 kana remain. Nothing else is cut.
2. **Otherwise** cut the longest hiragana tail which reading and surface share, leaving at least one character of each. Exception: if the tail begins with one of をはがにでとものへ and is not a pure chain of particles, nothing is cut, because it may hold another word.
   Then, **only in this step 2**, if both begin with the same お or ご and more follows, cut it. All-hiragana words (おと, ごま) keep theirs.

| form | key | | form | key |
|---|---|---|---|---|
| はしを/橋を, はしで/橋で, はしには/橋には | はし,橋 | | 友達 / 友だち | ともだち,友達 / とも,友 |
| はしで/はしで | はし,はし | | 子供 / 子ども | こども,子供 / こ,子 |
| かいて/書いて, かく/書く | か,書 | | 見つける / 見付ける | み,見 / みつ,見付 |
| かいて/かいて | かいて,かいて | | 気がついて / 気が付いて | whole form / きがつ,気が付 |
| 終わった / 終った | お,終 / おわ,終 | | 待ってください / 待って下さい | ま,待 / まってくだ,待って下 |
| 軽視している | けいし,軽視 | | おさけ/お酒 | さけ,酒 |

The stem of a verb stands for its base form; a spelled stem needs no dictionary and cannot fail on words the dictionary
does not know. In the tuning data 5,128 forms give 3,973 keys. Shared keys are forms of one word
(買う, 買って, 買いたい) or words with one stem and one kanji (見る, 見つける). Known limits: 子ども shares (こ,子) with 子, and お前
shares (まえ,前) with 前. Tails which begin with a particle character are not cut, so 急がない does not share with 急ぐ, 上がる not with 上がった, 橋です not with 橋.

Chance of a mix-up: at most 2,048 / 2^64 ≈ 1.1·10⁻¹⁶ per lookup of an unrecorded word.

## 4. Weight, ageing, eviction

- **Hand pick**: chosen word `w = min(16, w + 4)`, stamp = now. Each rival in the note `w = w / 2`; at 0 it is removed. A rival with the key of the chosen word is skipped.
- **Strictly greater** is required; a tie gives today's proposal.
- **Confirmed text does not count at all.** Counting it lowered corrections per user from 11.5 to 10.7 at best and delayed a change of habit from 2 to 3 choices.
- No clock time anywhere. `clock` counts hand picks and stops at `MAX_CLOCK = 2^28 − 1`, so that `clock >> 4` fits in 24 bits.

Choices of the other word until it leads, after k choices of the first: 1 for k = 0 and 1, 2 for k = 2…100.
One wrong choice after k right ones: k = 1 the new one leads, k = 2 tie, k ≥ 3 the habit still leads.

**Eviction** (only when a new word meets 2,048 entries): smallest `w >> min(age / 4096, 5)`, age in choices; then oldest
stamp; then smallest fingerprint. Misses for Zipf users with 6,000 words: oldest first 19.56 %, per **4,096** 18.60 %,
never ageing 18.04 % (but old entries never leave). Ageing affects eviction only, not ranking.

## 5. Record in bytes

`choices.bin`, little endian, 0600, at most 24 + 2,048 × 12 = **24,600 bytes**:

| offset | size | field |
|---|---|---|
| 0 | 4 | `KOC1` |
| 4 | 2 | version = 1 |
| 6 | 2 | count ≤ 2,048 |
| 8 | 4 | clock ≤ 2^28 − 1 |
| 12 | 4 | zero |
| 16 | 8 | SipHash-2-4 with the seed over bytes 0–15 and all entries |
| 24 | 12 × count | entries, strictly ascending by fingerprint |

Entry: `u64` fingerprint, `u32` = weight (high 8 bits, 1…16) | stamp `clock >> 4` (low 24 bits).
Loading accepts only exact size, magic, version, zero field, order, weight range, clock range, stamp ≤ clock >> 4, and tag.

`choices.key`: 16 bytes from `crypto.rand_bytes`, 0600. Separate, so that the record alone tells nothing.
Honest limit: whoever holds **both** files and a dictionary can test which words are in it.

**Memory**: one record 24,600 bytes, queue 32 × 48 bytes, per session 3 × 8 notes of 48 bytes = 1,152 bytes.
With 64 sessions 99,864 bytes. A loaded record which waits for its exchange (§6) needs 24,600 more for that time: 124,464, below 128 KiB = 131,072. A `size_of` test asserts both.

`predict_learning.bin` (KBL1) is left alone: not read, not removed. It holds confirmed words, and those did not help.

## 6. Record, threads, saving

- Everything runs on the **main thread**. The worker knows nothing of it. No lock.
- The store belongs to the session table, new file `imk/choice_host.odin`. Sessions hold a pointer to it, `nil` when off or secure.
- **Open composition**: `comp.mode != .Empty` or pending kana. The store gets a procedure `all_empty`, set by the table (all entries) and by a headless session (itself).
- **Settle** = if `all_empty`, first carry out a waiting **exchange** (below), then apply the queue (≤ 32 updates) to the record. In memory only, no file. Otherwise do nothing. If the queue is full, the oldest update is dropped.
- Settle is called at four places and nowhere else:
  1. `session_key`, for a `.Char` key while this session is empty and not secure, **before** anything of the key is handled: first the held batch goes to the queue, then settle. So a choice confirmed with Return works in the very next composition. `imk` retries a failed commit before it calls `session_key`, so that batch is in time too. Other keys do not open a composition and leave undo and the held batch alone.
  2. `choice_tick`, the 60 s timer (below); then save.
  3. `session_deactivate_inner`, after `clear_entry_privacy` and before `sync_privacy_timer_after_clear`; then save.
  4. `session_table_destroy`, before entries are freed: held batches of all entries, then the queue **without** the `all_empty` test, then save. If an exchange waits, everything is discarded and nothing saved.
- **Save** if dirty, only at 2, 3 and 4; at 2 and 3 only if settle ran (`all_empty`). Never on a key. Temp file with `O_EXCL|O_NOFOLLOW` 0600, write, fsync, rename. Failure: stays dirty, typing not disturbed.
- **Timer.** The existing privacy timer is used. On macOS its callback is `darwin_privacy_timer_cb`, which calls `session_expire_all_privacy`; that sweep also runs on key presses (`schedule_privacy_timer`, `darwin_schedule_privacy_timer`) and therefore **never** touches a file. `session_privacy_timer_fire` is called only by tests and stays as it is.
  - *Waits* = record dirty, queue not empty, a held batch in any session, or an exchange waiting. `st.choice_due_ns` = time of the next save.
  - `choice_arm(st)`: `choice_due_ns = now + 60 s` (`effective_privacy_expire_ns`), then `schedule_privacy_timer(st, 0, 0)`. Called at the end of `flush_pending_commit`, after `sync_entry_undo`, if this commit produced a batch (held or queued: all commits of the input method pass there, also prefix, rollover, focus loss and typing on), and at activation if an exchange has to wait. So each new choice restarts the pause.
  - `has_any_pending_privacy` also returns true if the store waits. `session_expire_all_privacy` includes `max(choice_due_ns − now, 0)` in the shortest delay if it waits. Nothing else changes there.
  - `darwin_privacy_timer_cb` calls the new `session_privacy_timer_tick(st)` instead: sweep (expired undo sends its held batch to the queue); `choice_tick`; sweep again, and arm with the result of the second one.
  - `choice_tick`: if it waits and `now ≥ choice_due_ns`, settle and save. If it **still** waits afterwards (composition open, save failed, undo still possible), `choice_due_ns = now + 60 s`. So after a tick the delay for choices is never 0, and the timer cannot spin at its 1 ms minimum. Save and settle at deactivate set the same new time if something is left.
  - A sweep on a key which finds the time already past arms the 1 ms minimum: the save then runs in the callback, not in the key.
- **Exchange** = a new state `(key, key_on_disk, record)` or *off*, which replaces the present one. Files are read when it is made, never when it is carried out. It is carried out at once if `all_empty`, else by the next settle; until then open compositions keep the old state (also none), and nothing is saved. Carrying it out drops queue, notes and all batches, because their fingerprints belong to the old key, and sets or clears the pointer of every session. A newer exchange replaces a waiting one. First load, deletion, foreign key and the setting switched off all go this way, so none of them changes an open composition.
- **Load** at activation (`model_host_on_activate`, after the settings are read, outside any key) if the setting is on and nothing is loaded, as an exchange: `O_NOFOLLOW`, regular file, own uid. Broken, too long, foreign or with a wrong tag: treated as empty and replaced at the next save.
- **Key**, state `(key, key_on_disk)`. No valid file (exactly 16 bytes, regular, own uid): a new key **in memory**, `key_on_disk = false`. The first save writes it before `choices.bin`: temp file 0600 with `O_EXCL|O_NOFOLLOW`, 16 bytes, fsync, `link(tmp, choices.key)`, `unlink(tmp)`. `EEXIST` with a valid file: a foreign key, see below. `EEXIST` with an invalid file: `rename(tmp, choices.key)` instead. So a crash never leaves a half key which blocks saving. Leftover temp files of this program are removed at the next save.
- **Deletion and foreign change**: each activation and each save first reads `choices.key`.

| on disk | `key_on_disk` | action |
|---|---|---|
| equal to the key in memory | true | go on |
| valid, different | any | exchange: **adopt** the key from disk, `key_on_disk = true`, and load `choices.bin` with it (gone or wrong tag: empty) |
| missing or invalid | true | exchange: **new key** in memory, `key_on_disk = false`, empty record |
| missing or invalid | false | go on with the key in memory |

  A save which finds an exchange necessary writes nothing; the next choice is recorded and saved as usual.
- Nothing of this goes to a log: no word, fingerprint, weight or count. An error logs a fixed text, once until a save succeeds.

## 7. Where a choice is recorded

A **note** = span in the reading (2 × u16), fingerprint of the chosen word, fingerprints of ≤ 4 rivals. No text.
Rivals: first the proposal `s.pre_list_surface`, then the other listed words with the largest weights.
A session holds ≤ 8 notes; a ninth drops the oldest.

**One test for all paths**, `own_choice_note(s, cand)`: the candidate is normal (no `pair_form`, `whole_comp`,
`span_end > span_start`, `typed_slot`, `.Prediction`, half-width form, ASCII or digit), the record is on, the field is
not secure, and `surface != s.pre_list_surface`. Position in the list, `choose_touched` and `words.preview` do not matter.
A candidate with the key of the proposal makes no note. If the span has a note already, the new one replaces the chosen word but
**keeps the first rival** (the original proposal); if the chosen word is that first rival, the note is removed.
Confirming a word again leaves its note as it is.

| Path | Call |
|---|---|
| digit key or click in word mode; ← → after a preview (`move_word`); **Option + ← →** after a preview (`handle_horiz_key`, `session_keys.odin:1832`) | `pin_word` (`words.odin`), first line, before `fix_display_word` changes the text |
| digit key or click otherwise | `session_choose` (`session_keys.odin:957`), only after the `by_word` branch has returned, before `fix_display_word` |
| ↑ ↓ Page Space or hover, then Return, focus loss, modifier key or typing on | `stage_prefix_text` (`session_commit.odin`) with `stage_pending`, if `comp.mode == .Choose` and the focused candidate is shown. All callers stage before they change `s.comp`; a test holds this |
| Backspace or undo, then another pick | the paths above |
| plain Return, first entry confirmed, ↓ then ↑ back, → onto the next word, automatic prefix commit, promoted own choice confirmed | the test fails: no note |
| pair form, typed span, whole typed word, prediction, range check | not normal: no note |

`session_choose` reaches `pin_word` or its own call, never both, so each pick counts once.

**Life of a note**

| Event | Notes | Pending batch | Held batch |
|---|---|---|---|
| Escape in `.Choose` | kept (the open preview never was a note) | | |
| Escape in `.Edit`/`.Convert`, `session_abort_mark`, reset | dropped | | |
| Backspace, resize, retyping over the span | that note dropped | | |
| `stage_prefix_text` with `stage_pending` | those with `end ≤ boundary` and the fingerprint of the displayed segment move to the batch; others are shifted by the cut in `commit_prefix_boundary` | filled | |
| `session_commit_done(.Confirmed)`, `comp.undo == 0` after it (prefix, rollover, focus loss, modifier, typing on, no staging) | | to the queue at once | |
| the same, `comp.undo > 0` (Return) | | becomes held | an older one goes to the queue first |
| `.Failed` | | kept with `pending_commit_surface` for the retry | |
| `.Unknown` | | dropped | |
| undo succeeded: `session_undo_done(true)` | | | dropped there, before the caller's `clear_entry_undo` |
| undo refused or `.Confirmed_Closed`: `session_undo_done(false)` | | | untouched there; the `clear_entry_undo` which follows sends it to the queue |
| `.Still_Unknown` in `session_commit_inner` in `imk/session_host_commit.odin` | | | `own_choice_drop_held` **before** `session_undo_done(false)` |
| `.Char` key on an empty session (§6), undo expires (`clear_entry_undo`), deactivate, destroy | | | to the queue |
| secure field: `enter_secure_if_needed_entry` in `imk/session_host_privacy.odin`, **first** action for the entry, before its `session_undo_done(false)`, or `session_set_secure(true)` | dropped | dropped | dropped |
| setting off, deletion | dropped | dropped | dropped |

The held batch has one way to the queue, `own_choice_flush_held`, called by `clear_entry_undo` (only if undo is not indeterminate), the `.Char` key,
a newer Return, and the end of a session (`destroy_session_entry`).

## 8. Space list

**Order: the shown word `sg.surface`, then the own choices which are close in the order of §1, then the rest in its order.**
If the preference has already put an own choice into the text, that is the first entry, and today's B comes after the own choices.
If no candidate qualifies (always so with an empty record), list and focus are exactly today's.

*Close* here is the rule of §1 with one difference: for another word the gap limit is 6 also with document context. The list is
what the user asked for, and its order changes no text. Pinned words, typed letters and their slots keep their place.

- **`open_current_list`, with scores** (`use_scored`). `pending_model_cand` is already cleared here and index 0 may be inadmissible, so B is found anew: among the entries of `scored_cands` which pass `cand_compatible_with_other_constraints` and project onto the focused span, the first with `admissible_now`. If it is a generated candidate: no preference. Without pinned words this is the B of §2; a test compares them.
  X qualifies if it passes the same tests, is not generated, and its text before and after the focused span equals that of B; the focused span is the one span of the rule, so its key is the one a pick would record. Gap and shift come from `scored_cands`, the context flag is `s.scored_has_context`.
  If at least one X qualifies, `sg.surface` itself included, then after step 3 ("currently displayed surface is present") and before `final_slice`: `sg.surface` moves to index 0, the other qualifying surfaces to 1, 2, …, and `focus_idx = 0`. This is needed because a composition of one segment never reaches `promote_word`. With more segments `promote_word(s.seg_cands, s.focused_cand)` then has nothing to do and strands nobody. Half-width order and typed letters follow as today.
  The projected entries take `cost` and `has_cost` from the equal entry of `dict_cands`, where they take `kind` today; entries appended in step 2 carry theirs. The word added in step 3 is by construction not in `dict_cands` and has no cost.
- **`open_current_list`, without scores** (`model_off`, or no valid scores): B is the shown word; `cost(X) − cost(B) ≤ 1,500` on `Seg_Candidate.cost`, for every kind and any number of segments.
- **`apply_word_scores`** (`words.odin:211`). Runs only after WORD_ROUND. That round runs only if `s.words.refresh` is set, that is after a word was pinned in a composition of two or more words; not on a plain Space and never for one segment. The steps:
  1. `sorted` is built by `lp500` as today. B = the scored entry with the best `lp500`, the pinned word at `jp_slot` included (on a tie the pinned word, else the first in `sorted`). If B is a typed letter entry or has no cost, nothing changes.
  2. The rule runs on the single words: `gap = lp500(B) − lp500(X)` (no name margin is known here, no dictionary part), shift with `Seg_Candidate.cost`, kinds and limits of §1. Document context is a new last parameter `doc_context := false`, not the other words, so that a word has the same limits as in the first ranking. `request_word_scores` stores `has_context_text(ctx_left, ctx_right, context_range)` of the **document** parts in the entry when it publishes, false without context; `deliver_word_scores` passes it on. So it belongs to the scores, also after a resize, a classic Space or the expiry of the context.
  3. Directly after the loop which builds it, `sorted` is **reordered in place, stable, by class**: winner of §1, B, other own choices by the wider rule of the list, rest. Without a winner B, if it is in `sorted`, stays first. Nothing is ever inserted: with `sg.fixed` the pinned word is not in `sorted` and keeps its slot, so if it is B, it appears once, in that slot, and the winner follows it.
  4. Everything after that stays as today: the first entry becomes `display_segs[index].surface`, and `pre_list_surface` in the focused column, unless the word is pinned. The test `list[jp_slot].surface != sg.surface` holds, because the shown word is first. So an own choice shown before is not replaced by B, and it is the new *proposal*: confirming it makes no note.
  As today only columns which are not in focus change, or the focused one before the user moved, previewed or scrolled.

**Cost**: `Seg_Candidate` gets `cost: i32` and `has_cost: bool`. They are set **only** from the `convert(..., 8)` which `segment_candidates`
makes anyway; its path cost has all penalties and limits. If the surface is already in the list as a direct word, the cost is
written into that entry (the smallest, if it occurs twice). There is no second formula. Direct words outside these 8 and kana forms which `convert` does not
give have no cost: they are never moved, and if B has none, nothing moves. Nothing is lost: all 72 wanted words of the tuning half are among the 8.

Measured for the rule of the word round (`v3c.py`), 72 open and 73 clear words: without document context 7 were first and 42 more are moved to the front, 2 clear ones turn;
with document context 7 and 32, 1 turns. The list rule reaches 7 + 42 in both cases.
No extra request is made. Live, classic, Kana and Romaji use the same places.

## 9. Setting

- `settings.learn_choices`, bool, default true; new member of `Field` (11 of 16 bits), defaults, parse, `save_fields`.
- `Paths` gets `choices_file` and `choices_key`, from `paths_for_dir`, so `KONBU_HOME` covers them.
- Window: own card **below Row 5** in `app/konbu-ui/pages.odin`, switch 「よく選ぶ変換を優先する」 and button 「記録を削除…」, which asks first.
- Off: no file opened, no lookup, no note; record, queue, notes and batches are dropped without saving. The file stays until deleted.
- Delete: the window **replaces** `choices.key` by a new random key (temp file and rename), then removes `choices.bin`. The old record is unreadable from the first step on. The input method sees the other key and drops its memory (§6), also if it had never saved.

## 10. Evaluation

`eval/own_choice.tsv`, columns `user  group  kind  history  left  reading  right  expected`.
`history` is a list `reading/surface*count`, oldest first. Kinds: `open` (habit wins), `clear` (context wins over the opposite habit), `change` (new habit after old; expected after 1 and 2 choices).

- At least 240 questions: 100 open, 100 clear, 40 change, from at least 12 invented users (names, homophones, kanji/kana, okurigana) and at least 80 word groups.
- Split: `key_hash(group) & 1`, 0 = tuning. The group is the reading stem, so no sentence and no word pair is in both halves. At least 100 questions per half.
- Sentences are written by hand, `open` and `clear` in pairs, before any run. Groups used in the prototypes may go **only** to the tuning half; if the hash says otherwise, the group is left out.
- The hidden half is run once at the end and not edited afterwards. The limits of §1 do not change after that run.
- Each question is asked with the record of its own user only.

New command `konbu-eval own`, in its own file, **through the real Session** for all sets (`session_key`, `session_score_sync`), never through `rank_two_round`. It reports, each half apart:

1. open right before/after, clear kept, change after 1 and 2 choices, choices until a habit works, the same for the Space list;
2. empty record: `context`, `check`, `typing`, `long`, `english` equal to today, row by row;
3. **full record** = hostile user + all histories + filler up to 2,048, replayed in this order, **nothing left out**. Gate: `mozc` broken and `context` broken rise by 0 on tuning, ≤ 1 row on test; false alarms of the range check do not rise. Opposite habits in one record weaken each other, therefore the same gate also holds for hostile user + filler + **each user alone**;
4. **pairwise**: each `context` row against exactly the opposite habit. Gate: 0 rows on tuning (now 0 of 124), ≤ 3 rows on test; the 6 turned rows of `homophones_context` with all habits (観る, 停める, 堅い ×3, 端) are printed;
5. time per key and per ranking with empty and full record, lookup time, bytes on disk and in memory.

**Hostile user**: for the reading of every span in which a candidate of a `mozc` or `context` row differs from the right
one, the dictionary candidate (of 16) with the highest cost, without ASCII or digits, weight 16. 365 words on tuning: 0 rows turned in `mozc` (138), `context` (124) and `homophones_context` (47).

**No habit is excluded from any gate.** With all 72 tuning habits (among them 箸, 端, 陰, 停める, 逢う, 描く, 正確, 下さい, 出来た) in one full record, and with each of them alone
on top of the hostile user, `mozc` turns 0 of 138 and `context` 0 of 124. The kinds of §1 do this, not a list of words.
The histories must contain at least 箸, 端, 陰, 停める, 下さい and 出来た, so that the gate tests the hard cases.
Of all candidates of all `context` rows only two could still turn one by an exact habit: しめる (締める, gap 1.3) and 紀行 (気候, gap 0.3).
If a history has such a habit and a gate fails, the failure is reported; neither history, limit nor gate is changed for it.

`docs/learning.md` shows the tables of §1. No limit is fitted to single rows.

## 11. Proved and tested

**Lean** (`proofs/ChoiceProofs.lean`, code of `core/choice` extracted as for `core/rank`):

- pick returns the index of B, or an index in range which satisfies the gap and shift limits of its kind and a gain > 0 in every span; an *other word* with document context never wins with a gap above 1 nat;
- no gain anywhere → B (so empty record = today); the chosen gain is maximal;
- weight stays in 1…16 or the entry is gone; after one choice an unrecorded word leads; one opposite choice passes one earlier choice; two opposite choices pass any weight; weight ≥ 12 survives one wrong choice;
- clock ≤ 2^28 − 1 and stamp < 2^24, so packing and unpacking weight and stamp is exact;
- eviction picks the minimum of (aged weight, stamp, fingerprint); aged weight never grows with age; count ≤ 2,048.

The kind of a pair is an input of the proved rule. The subsequence test, SipHash, `reduce` and the file format are tested, not proved (SipHash against the published vectors).
No new Quint model: one thread, no change in `core/compose`. If the implementation does need one there, `compose_spec.qnt` comes first.
`coverage/map.json`, `raven.json` and `tests/test_raven_manifest.py` are extended together. While working only `bin/raven verify proofs/ChoiceProofs.lean --jobs 1`.

**Tests** (temporary `KONBU_HOME`, fake client):

- every row of both tables in §7; no note for: ↓ then ↑, → onto a word whose proposal is at index 1, digit 1 on the proposal in word mode, rollover; a note for: Up to index 0 when the proposal is at 1;
- commit confirmed, failed then confirmed, unknown; undo restored, closed, still unknown, expired; destroy with a held batch;
- はし alone with each of 橋/箸/端 as habit; はしでごはんをたべる stays 箸 after 100 × 橋; はしを and はしで share;
- a choice confirmed with Return works in the **next** composition; also after a failed commit and its retry;
- Option + ← → after a preview makes one note; a click in word mode makes one, not two; pick and then pick the proposal again: none;
- timer, through `session_privacy_timer_tick` and, on macOS, through the real `darwin_privacy_timer_cb` with the test clock: 60 s after Return the file holds the choice; the same after a prefix commit, rollover and typing on, where no undo is open; a second choice restarts the pause; a choice which was undone arms nothing and writes nothing;
- no spin: with a read-only directory, and with a composition left open, the next delay after each tick is 60 s, and the save succeeds once the cause is gone; an overdue save found by a sweep on a key writes nothing in that key;
- secure field and `.Still_Unknown` with a held batch: nothing recorded;
- two sessions: a choice in one takes effect in the other with its next composition, never in an open one; deactivate of one while the other composes changes nothing for the other; queue full;
- `decided_mixed` part stays; B not at index 0; duplicate surface replaced; generated candidates never qualify; 29 candidates; more than 64 lookups;
- same input twice → same result; live equals classic; Kana equals Romaji;
- kinds: each example of §1, ー as kana and 々 as not kana, a span of two words, both directions of ください/下さい, name only on one side, `replaces_name` on B; ties;
- without a model: one segment, sentence with a name, with a spelling, with another word (never);
- list: for one segment and for three, with scores, and an own choice already in the text: it is at index 0 with the focus, a second own choice at 1, B after them; empty record: list and focus byte for byte as today; B with an inadmissible or generated first entry; projected entries have the `convert` cost; the order after any `apply_word_scores` is a permutation of the list, also with a pinned word which is B; context flag after resize, classic Space and expiry;
- list: `promote_word` changes nothing, pinned and typed slots; word round keeps a shown own choice, before and after the user moved; cost equals the `convert` cost, kana form without cost stays;
- setting off: no file opened (checked with an unreadable file); no file operation inside `handle_key` (counting file layer);
- file: every truncated length, each header byte changed, unsorted, symlink, wrong mode, read-only directory, kill between temp and rename; file mode 0600; size bound; no word of a test in the file or the log;
- full record, eviction order, clock at and above `MAX_CLOCK`; deletion while the record is dirty, and before the first save; after it a new choice is saved and survives a restart; key file missing, 0, 15 and 17 bytes long, appearing during the save; deletion, setting off, setting on and a foreign key during an open composition: nothing changes until it ends, then the new state holds and old notes are gone;
- `reduce`: the table of §3, and random strings: a pure function, never empty, never invalid UTF-8.

## 12. Order of the steps

Prediction is being removed at the same time. Use new files; in `session_keys.odin`, `words.odin`, `session_commit.odin`, `session_host.odin`, `model_host.odin`, `words_darwin.odin` and `controller_darwin.odin` add single calls. **No change** in `imk/predict_host.odin`, `engine/predict*.odin`, `engine/session_predict.odin`, `panel/` and `worker/`. Do not use `pending_chosen_words`.

1. `eval/own_choice.tsv`, `konbu-eval own` with set check (counts, halves, readings in the dictionary) and today's ranking (the "before" numbers).
2. `core/choice` with Lean theorems first, map and manifest.
3. Key, record and format (`engine/choice_store.odin`), files, queue, exchange and timer (`imk/choice_host.odin`).
4. Ranking with a model (§2). Run the tuning half; `context` pairwise must give 0 of 124, the full record 0 and 0. If not, find the cause; do not move a limit.
5. Ranking without a model.
6. Notes, batches, undo.
7. Space list.
8. Setting, window, deletion.
9. Hidden half once, full record, times.
10. README, `docs/learning.md`, `docs/typing.md`, `docs/settings.md`, `design-docs/design.md`, `eval/README.md`; then `sh ../check.sh full`.

## 13. Known limits

- 30 of 73 open sentences keep today's word, because a limit is exceeded: 髙橋さん (gap 9.2), ここに印しておく (17.7), 性格→正確を調べる. With document context the habit for another word wins only if the model is nearly undecided (1 nat). The Space list offers the close ones as the next entry.
- Without a model the left context is not seen, and a habit for another word counts only for a word typed alone.
- Words outside the candidates are not reached.

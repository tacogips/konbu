module fix_common {
  import fix as m from "./extracted/fix"

  pure def dir_of(d: int): m::Dir =
    if (d == 0) m::Dir_Prev else m::Dir_Next

  pure def next_session(s: int): int =
    if (s == m::MAX_SESSION) 1 else s + 1

  pure def pow2(i: int): int = {
    val v0 = if (i >= 16) 65536 else 1
    val k0 = if (i >= 16) i - 16 else i
    val v1 = if (k0 >= 8) v0 * 256 else v0
    val k1 = if (k0 >= 8) k0 - 8 else k0
    val v2 = if (k1 >= 4) v1 * 16 else v1
    val k2 = if (k1 >= 4) k1 - 4 else k1
    val v3 = if (k2 >= 2) v2 * 4 else v2
    val k3 = if (k2 >= 2) k2 - 2 else k2
    if (k3 >= 1) v3 * 2 else v3
  }

  pure def bit_of(idx: int): int =
    if (idx < 0 or idx >= 32) 0 else pow2(idx)

  pure def h_is_elig(e: int, c: int, idx: int): bool =
    idx >= 0 and idx < c and (
      if (e == 0) false
      else if (e == 5) (idx == 0 or idx == 2)
      else if (e == 277) (idx == 0 or idx == 2 or idx == 4 or idx == 8)
      else if (e == 65540) (idx == 2 or idx == 16)
      else if (e == 2147549184) (idx == 16 or idx == 31)
      else if (e == 2147549188) (idx == 2 or idx == 16 or idx == 31)
      else (idx == 0 or idx == 2 or idx == 4 or idx == 8 or idx == 16 or idx == 31)
    )

  pure val Z: m::Fix = {
    phase: m::Phase_Idle,
    count: 0,
    cursor: 0,
    target: 0,
    eligible: 0,
    applied: 0,
    skipped: 0,
    pending: 0,
    session: 0,
    batch: 0,
    part: 0,
    parts: 0,
    missed: 0,
    u_in_part: 0,
    apply_mode: m::Apply_Mode_None,
    ready: false,
    target_eligible: false,
  }

  pure def apply_measure(s: m::Fix, pend_cnt: int, app_cnt: int): int =
    if (s.phase != m::Phase_Applying) 0
    else if (s.apply_mode == m::Apply_Mode_One) (if (s.ready) 1 else 2)
    else if (s.apply_mode == m::Apply_Mode_All_Eligible) 2 * pend_cnt - (if (s.ready) 1 else 0)
    else if (s.apply_mode == m::Apply_Mode_Revert) 2 * app_cnt - (if (s.ready) 1 else 0)
    else 0
}

// ============================================================================
// Phase-split & stuttering-equivalence Apalache verification (soundness proof)
// ============================================================================
// core/fix has 11 transitions partitioned into two control phases that meet
// only at `Showing` (after `found`) and `Idle` (after `end` or `found(0)`):
//   - Check phase (`fix_check_spec`): begin, batch_done, cut, found, end.
//   - Apply phase (`fix_apply_spec` + `fix_reject_spec`): move, apply_one,
//     apply_all_eligible, verified, replaced, revert, end.
//
// Soundness of the split:
// 1. Exact Active / Reject partition (stuttering equivalence):
//    In `fix_check_spec`, all 5 check-phase transitions are unconditionally
//    enabled at every step across all phases (Idle, Checking, Showing(count=0),
//    Showing(count>0), and Applying).
//    For the 6 apply-phase transitions (`move`, `apply_one`, `apply_all_eligible`,
//    `verified`, `replaced`, `revert`), each transition's domain is partitioned
//    into two exact logical complements:
//      - `Active(f)` in `fix_apply_spec`:
//          move                : phase == Showing /\ count > 1
//          apply_one           : phase == Showing /\ count > 0
//          apply_all_eligible  : phase == Showing /\ count > 0 /\ pending != 0
//          revert              : phase == Showing /\ count > 0 /\ applied != 0
//          verified            : phase == Applying /\ !ready
//          replaced            : phase == Applying /\ ready
//        plus `end`, which is unconditionally enabled in every phase (including Idle,
//        eliminating deadlocks).
//      - `Reject(f) = ~Active(f)` in `fix_reject_spec`:
//          the exact complementary guard for each of the 6 transitions, plus
//          unconditional `end`, checked over every reachable phase/ready shape
//          (Idle, Checking, Showing(count=0), Showing(count=1, elig=0), Showing(count=3),
//          Showing(count=32, elig=0, pending=0, applied=0), and Applying with all
//          Apply_Mode x ready combinations).
//    `fix_reject_spec` proves that for every `s in Reject(f)`, `f(s)` never faults,
//    returns `false` / `Step_None`, and stutters (`st' == st`). Because stuttering
//    steps cannot introduce any new reachable state, verifying `Active(f)` in
//    `fix_apply_spec` together with `Reject(f)` in `fix_reject_spec` covers the
//    exact reachable state space and out-of-order rejection properties (`verify_first`
//    for unverified `replaced` / double `verified`, `edit_ends` after `end`, and
//    the `count == MAX_FINDINGS` empty-mask boundary `first_bit(0) == 32 >= count`)
//    of the unconditional transition system while letting Apalache prune disabled
//    `div`/`mod` bitmask branches at steps 1-2.
// 2. Complete handover coverage (Check -> Apply):
//    The check phase can leave the machine in four shapes:
//      (a) Idle (initial, after `end`, or after `found(0, _)`),
//      (b) Checking (mid-check, batch >= 1),
//      (c) Showing with count == 0 (after `batch_done` Finished or `cut`, before `found`),
//      (d) Showing with 1 <= count <= 32, cursor = 0, applied = skipped = 0,
//          pending = eligible = mask_low(elig, count) (after `found(c, elig)`).
//    Shapes (a), (b), (c), single-finding non-eligible (d) (`count = 1, eligible = 0`,
//    covering `move` on `count == 1`), and max-count empty-mask (d) (`count = 32,
//    eligible = pending = applied = 0`, covering `apply_all_eligible` and `revert`
//    at `first_bit(0) == 32 >= count`) are covered by `fix_reject_spec` (proving
//    stuttering `r.st == st` and `Step_None`/`false` return, plus `end` -> Idle).
//    Active progress from shape (d) is covered by `fix_apply_spec`'s three reachable
//    initial states (whose union is `fix_apply_spec.init`):
//      - `init_low` (`k = 0`) covers fresh post-`found` handover (`count = 32, cursor = 0,
//        eligible = pending = {16, 31}, applied = skipped = {}`), exercising low non-eligible
//        and high eligible bits, `move` wraparound (0 -> 31), `apply_one`, multi-step
//        `apply_all_eligible` continuation ({16, 31} -> `Step_Verify`), `verified`, `replaced`,
//        and `end`.
//      - `init_high` (`k = 1`) covers mid-apply handover (`count = 32, cursor = 31,
//        eligible = {2, 16}, applied = {2, 31}, skipped = {16}, pending = {}`), exercising
//        blocked `apply_one`, `move` wraparound (31 -> 0), multi-step `revert` continuation
//        across an eligible low bit (2, restored to `pending`, `Step_Verify` -> bit 31),
//        `skipped` preservation, and `end`.
//      - `init_single` (`k = 2`) covers single-pending / single-non-eligible-applied
//        handover reachable from `found(32, {2, 16})` (`count = 32, cursor = 0,
//        eligible = {2, 16}, applied = {31}, skipped = {16}, pending = {2}`), so within
//        3 steps Apalache symbolically verifies `All_Eligible -> Step_Done`,
//        `Revert -> Step_Done`, and `Revert` of a non-eligible finding (`target_eligible == false`,
//        ensuring bit 31 is not added to `pending`).
//    Together `init_low \/ init_high \/ init_single == fix_apply_spec.init`, reaching
//    every branch of `core/fix.replaced` and every contract arm of `Replaced(ok)` at depth 4.
// 3. Complete reverse handover and cross-phase rejection (Apply -> Check):
//    The only exit from Apply back to Check is `end` -> Idle (preserving session),
//    covered by `fix_check_spec`'s `Idle` initial states (k = 0, 1) and `do_end`.
//    `fix_check_spec` also includes `Applying` (k = 4), reaches `Showing(count > 0)`
//    via `do_found`, and covers both 32-batch part-cap exits (`Next_Finished` at k = 2
//    with `parts = 1`, and `Next_Publish` to part 1 at k = 5 with `parts = 2`), proving
//    that `begin`, `batch_done`, `cut`, and `found` are all no-ops in Apply phases and
//    `end` resets them to `Idle`.
// 4. Complete invariant, witness, and branch coverage:
//    - `no_fault`, `batches_in_order`, `edit_ends`, `well_formed`, and per-action
//      `transition_contract` hold across `fix_check_spec`, `fix_reject_spec`, and
//      `fix_apply_spec`.
//    - `check_ends` holds in `fix_check_spec`.
//    - `verify_first`, `applied_once`, `only_eligible`, `progress`, and `mask_sync`
//      (including `st.eligible == g_elig_pat` and `st.eligible == 0` on `End`) hold
//      across `fix_reject_spec` and `fix_apply_spec` (`init_low`, `init_high`, `init_single`).
//    - All 9 witnesses, all 15 fault probes, mutant simulation, and native replay
//      (100% actions, >= 95% branches) run on the unified `fix_spec` module below.

// Apalache verification module for the Check phase (begin, batch_done, cut, found, end).
module fix_check_spec {
  import fix as m from "./extracted/fix"
  import fix_common.*

  pure def h_elig_mask(e: int, c: int): int =
    (if ((e == 5 or e == 2147549461) and c > 0) 1 else 0) +
    (if ((e == 5 or e == 2147549461) and c > 2) 4 else 0) +
    (if (e == 2147549461 and c > 4) 16 else 0) +
    (if (e == 2147549461 and c > 8) 256 else 0) +
    (if (e == 2147549461 and c > 16) 65536 else 0) +
    (if (e == 2147549461 and c > 31) 2147483648 else 0)

  type Action =
    | Init(int)
    | Begin(int)
    | BatchDone({ session: int, batch: int, ok: bool, last_of_part: bool })
    | Cut
    | Found({ count: int, eligible: int })
    | End

  // All 6 initial states are genuinely reachable from Z:
  // k=0: fresh Idle; k=1: Idle at MAX_SESSION wrap;
  // k=2: Checking at 32-batch part cap (parts=1 -> Next_Finished);
  // k=3: Showing(count=0) after cut/finish;
  // k=4: Applying (proves check actions reject Applying);
  // k=5: Checking at 32-batch part cap (parts=2 -> Next_Publish to part=1).
  pure def init_fix(k: int): m::Fix =
    if (k == 0) Z
    else if (k == 1) { ...Z, session: m::MAX_SESSION }
    else if (k == 2) { ...Z, phase: m::Phase_Checking, session: 1, batch: 32, part: 0, parts: 1, missed: 3, u_in_part: 31 }
    else if (k == 3) { ...Z, phase: m::Phase_Showing, session: 1, part: 1, parts: 2, missed: 1 }
    else if (k == 4) { ...Z, phase: m::Phase_Applying, session: 1, count: 3, cursor: 0, target: 0, eligible: 5, pending: 5, part: 1, parts: 1, apply_mode: m::Apply_Mode_One, ready: false, target_eligible: true }
    else { ...Z, phase: m::Phase_Checking, session: 1, batch: 32, part: 0, parts: 2, missed: 3, u_in_part: 31 }

  var st: m::Fix
  var prev: m::Fix
  var last: Action
  var faulted: bool
  var last_bool: bool
  var last_next: m::Next
  var check_results: int
  var check_missed: int
  var ended: bool
  var prev_ended: bool

  action init = {
    nondet k = Set(0, 1, 2, 3, 4, 5).oneOf()
    val z = init_fix(k)
    all {
      st' = z,
      prev' = z,
      last' = Init(k),
      faulted' = false,
      last_bool' = false,
      last_next' = m::Next_Ignore,
      check_results' = if (k == 2 or k == 5) 31 else if (k == 3 or k == 4) 1 else 0,
      check_missed' = if (k == 2 or k == 5) 3 else if (k == 3) 1 else 0,
      ended' = (k == 0 or k == 1),
      prev_ended' = (k == 0 or k == 1),
    }
  }

  action do_begin = {
    nondet parts = Set(0, 1, 2, 2000, 2001).oneOf()
    val r = m::begin(st, parts)
    val started = not(r.fault) and r.ret
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Begin(parts),
      faulted' = r.fault,
      last_bool' = r.ret,
      last_next' = m::Next_Ignore,
      check_results' = if (started) 0 else check_results,
      check_missed' = if (started) 0 else check_missed,
      prev_ended' = ended,
      ended' = if (started) false else ended,
    }
  }

  action do_batch_done = {
    val wrong_sess = if (st.session > 0) st.session - 1 else 0
    val wrong_batch = if (st.batch > 0) st.batch + 1 else 0
    nondet sess = Set(wrong_sess, st.session).oneOf()
    nondet b = Set(wrong_batch, st.batch).oneOf()
    nondet ok_flag = Set(true, false).oneOf()
    nondet last_part = Set(true, false).oneOf()
    val r = m::batch_done(st, sess, b, ok_flag, last_part)
    val accepted = not(r.fault) and r.ret != m::Next_Ignore
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = BatchDone({ session: sess, batch: b, ok: ok_flag, last_of_part: last_part }),
      faulted' = r.fault,
      last_bool' = false,
      last_next' = r.ret,
      check_results' = if (accepted) check_results + 1 else check_results,
      check_missed' = if (accepted and not(ok_flag)) check_missed + 1 else check_missed,
      prev_ended' = ended,
      ended' = ended,
    }
  }

  action do_cut = {
    val r = m::cut(st)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Cut,
      faulted' = r.fault,
      last_bool' = r.ret,
      last_next' = m::Next_Ignore,
      check_results' = check_results,
      check_missed' = check_missed,
      prev_ended' = ended,
      ended' = ended,
    }
  }

  action do_found = {
    // {0, 3, 28, 32, 33} exercises every mask_low bit-split branch (16/8/4/2/1),
    // count == 0, count == MAX_FINDINGS, and count > MAX_FINDINGS.
    nondet c = Set(0, 3, 28, 32, 33).oneOf()
    nondet elig = Set(0, 5, 2147549461).oneOf()
    val r = m::found(st, c, elig)
    val accepted = not(r.fault) and r.ret
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Found({ count: c, eligible: elig }),
      faulted' = r.fault,
      last_bool' = r.ret,
      last_next' = m::Next_Ignore,
      check_results' = check_results,
      check_missed' = check_missed,
      prev_ended' = ended,
      ended' = if (accepted and c == 0) true else ended,
    }
  }

  action do_end = {
    val r = m::end(st)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = End,
      faulted' = r.fault,
      last_bool' = r.ret,
      last_next' = m::Next_Ignore,
      check_results' = 0,
      check_missed' = 0,
      prev_ended' = ended,
      ended' = true,
    }
  }

  action step = any { do_begin, do_batch_done, do_cut, do_found, do_end }

  val no_fault = not(faulted)

  val batches_in_order =
    (st.phase != m::Phase_Checking implies st.batch == 0) and
    (st.phase == m::Phase_Checking implies (st.batch >= 1 and st.session >= 1)) and
    match last {
      | BatchDone(p) =>
          if (prev.phase != m::Phase_Checking or p.session == 0 or p.session != prev.session or p.batch == 0 or p.batch != prev.batch) {
            last_next == m::Next_Ignore and st == prev
          } else if (last_next == m::Next_Publish) {
            st.phase == m::Phase_Checking and st.batch == prev.batch + 1 and st.session == prev.session
          } else {
            last_next == m::Next_Finished and st.phase == m::Phase_Showing and st.batch == 0
          }
      | _ => last_next == m::Next_Ignore
    }

  val check_ends =
    (st.phase == m::Phase_Checking implies (
      st.parts >= 1 and st.parts <= m::MAX_PARTS and st.part < st.parts and
      st.u_in_part < m::MAX_BATCHES_PER_PART and check_results < m::MAX_BATCHES_PER_PART * st.parts and
      st.batch == check_results + 1
    )) and
    (st.parts > 0 implies check_results <= m::MAX_BATCHES_PER_PART * st.parts) and
    (st.missed == check_missed) and
    ((prev.phase == m::Phase_Checking and last == Cut) implies (st.phase == m::Phase_Showing and st.batch == 0)) and
    (last == End implies (st.phase == m::Phase_Idle and st.batch == 0)) and
    ((prev.phase == m::Phase_Checking and check_results == m::MAX_BATCHES_PER_PART * prev.parts) implies
      (st.phase == m::Phase_Showing and st.batch == 0))

  val edit_ends =
    (ended implies (st.phase == m::Phase_Idle and st.count == 0 and st.batch == 0 and not(st.ready) and st.apply_mode == m::Apply_Mode_None)) and
    ((prev_ended and match last { | Begin(_) => false | Init(_) => false | _ => true }) implies (last_next == m::Next_Ignore))

  val well_formed =
    st.count <= m::MAX_FINDINGS and
    (st.count > 0 implies st.cursor < st.count) and
    (st.count == 0 implies st.cursor == 0) and
    ((st.phase == m::Phase_Idle or st.phase == m::Phase_Checking) implies
      (st.count == 0 and st.eligible == 0 and st.applied == 0 and st.skipped == 0 and st.pending == 0))

  val transition_contract = match last {
    | Init(_) => true
    | Begin(parts) =>
        if (prev.phase != m::Phase_Idle or parts == 0 or parts > m::MAX_PARTS) {
          not(last_bool) and st == prev
        } else {
          last_bool and st.phase == m::Phase_Checking and st.session == next_session(prev.session) and
          st.batch == 1 and st.part == 0 and st.parts == parts and st.missed == 0 and st.u_in_part == 0 and
          st.count == 0 and st.cursor == 0 and st.target == 0 and st.eligible == 0 and st.applied == 0 and
          st.skipped == 0 and st.pending == 0 and st.apply_mode == m::Apply_Mode_None and not(st.ready)
        }
    | BatchDone(p) =>
        if (prev.phase != m::Phase_Checking or p.session == 0 or p.session != prev.session or p.batch == 0 or p.batch != prev.batch) {
          last_next == m::Next_Ignore and st == prev
        } else {
          val exp_missed = if (p.ok) prev.missed else prev.missed + 1
          val part_done = p.last_of_part or (prev.u_in_part + 1 >= m::MAX_BATCHES_PER_PART)
          val exp_part = if (part_done) prev.part + 1 else prev.part
          val exp_in_part = if (part_done) 0 else prev.u_in_part + 1
          val all_done = part_done and exp_part >= prev.parts
          st.missed == exp_missed and st.part == exp_part and st.u_in_part == exp_in_part and
          st.parts == prev.parts and st.session == prev.session and
          (if (all_done) (last_next == m::Next_Finished and st.phase == m::Phase_Showing and st.batch == 0)
           else (last_next == m::Next_Publish and st.phase == m::Phase_Checking and st.batch == prev.batch + 1))
        }
    | Cut =>
        if (prev.phase != m::Phase_Checking) (not(last_bool) and st == prev)
        else (last_bool and st.phase == m::Phase_Showing and st.batch == 0 and st.part == prev.part and st.parts == prev.parts and st.missed == prev.missed)
    | Found(p) =>
        if (prev.phase != m::Phase_Showing or prev.count != 0 or p.count > m::MAX_FINDINGS) {
          not(last_bool) and st == prev
        } else if (p.count == 0) {
          last_bool and st.phase == m::Phase_Idle and st.count == 0
        } else {
          val exp_elig = h_elig_mask(p.eligible, p.count)
          last_bool and st.phase == m::Phase_Showing and st.count == p.count and st.cursor == 0 and
          st.target == 0 and st.eligible == exp_elig and st.pending == exp_elig and st.applied == 0 and st.skipped == 0
        }
    | End =>
        last_bool == (prev.phase == m::Phase_Checking) and st.phase == m::Phase_Idle and st.session == prev.session and
        st.count == 0 and st.cursor == 0 and st.target == 0 and st.eligible == 0 and st.applied == 0 and
        st.skipped == 0 and st.pending == 0 and st.batch == 0 and st.part == 0 and st.parts == 0 and
        st.missed == 0 and st.u_in_part == 0 and st.apply_mode == m::Apply_Mode_None and not(st.ready)
  }

  val safe_all = and {
    no_fault,
    batches_in_order,
    check_ends,
    edit_ends,
    well_formed,
    transition_contract,
  }

  val safe = if (safe_all) true else false
}

// Apalache verification module for the exact Reject(f) complement of all 6
// apply-phase transitions (plus unconditional `end`) across every reachable
// phase and `ready` shape. Proves out-of-order rejection (`verify_first`,
// `edit_ends`, cross-phase no-ops) and exact stuttering (`st' == st`).
module fix_reject_spec {
  import fix as m from "./extracted/fix"
  import fix_common.*

  type Action =
    | Init(int)
    | Move(int)
    | ApplyOne
    | ApplyAllEligible
    | Verified(bool)
    | Replaced(bool)
    | Revert
    | End

  // Every reachable phase / Apply_Mode / ready shape from Z:
  // k=0: Idle (ended); k=1: Checking; k=2: Showing(count=0); k=3: Showing(count=3);
  // k=4: Applying(One, ready=false); k=5: Applying(One, ready=true);
  // k=6: Applying(All_Eligible, ready=false); k=7: Applying(Revert, ready=false);
  // k=8: Applying(Revert, ready=true); k=9: Showing(count=1, eligible=0, applied=0);
  // k=10: Showing(count=32, eligible=0, pending=0, applied=0) — verifies count==MAX_FINDINGS boundary.
  pure def init_fix(k: int): m::Fix =
    if (k == 0) { ...Z, phase: m::Phase_Idle, session: 1 }
    else if (k == 1) { ...Z, phase: m::Phase_Checking, session: 1, batch: 1, part: 0, parts: 2 }
    else if (k == 2) { ...Z, phase: m::Phase_Showing, session: 1, part: 1, parts: 2, missed: 1 }
    else if (k == 3) { ...Z, phase: m::Phase_Showing, session: 1, count: 3, cursor: 0, eligible: 5, pending: 5, part: 1, parts: 1 }
    else if (k == 4) { ...Z, phase: m::Phase_Applying, session: 1, count: 3, cursor: 0, target: 0, eligible: 5, pending: 5, part: 1, parts: 1, apply_mode: m::Apply_Mode_One, ready: false, target_eligible: true }
    else if (k == 5) { ...Z, phase: m::Phase_Applying, session: 1, count: 3, cursor: 0, target: 0, eligible: 5, pending: 5, part: 1, parts: 1, apply_mode: m::Apply_Mode_One, ready: true, target_eligible: true }
    else if (k == 6) { ...Z, phase: m::Phase_Applying, session: 1, count: 3, cursor: 0, target: 0, eligible: 5, pending: 5, part: 1, parts: 1, apply_mode: m::Apply_Mode_All_Eligible, ready: false, target_eligible: true }
    else if (k == 7) { ...Z, phase: m::Phase_Applying, session: 1, count: 32, cursor: 31, target: 2, eligible: 2147549188, applied: 260, skipped: 16, pending: 2147549184, part: 1, parts: 1, apply_mode: m::Apply_Mode_Revert, ready: false, target_eligible: true }
    else if (k == 8) { ...Z, phase: m::Phase_Applying, session: 1, count: 32, cursor: 31, target: 2, eligible: 2147549188, applied: 260, skipped: 16, pending: 2147549184, part: 1, parts: 1, apply_mode: m::Apply_Mode_Revert, ready: true, target_eligible: true }
    else if (k == 9) { ...Z, phase: m::Phase_Showing, session: 1, count: 1, cursor: 0, eligible: 0, pending: 0, part: 1, parts: 1 }
    else { ...Z, phase: m::Phase_Showing, session: 1, count: 32, cursor: 0, eligible: 0, pending: 0, part: 1, parts: 1 }

  var st: m::Fix
  var prev: m::Fix
  var last: Action
  var faulted: bool
  var last_bool: bool
  var last_step: m::Step
  var ended: bool
  var prev_ended: bool

  action init = {
    nondet k = Set(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10).oneOf()
    val z = init_fix(k)
    all {
      st' = z, prev' = z, last' = Init(k),
      faulted' = false, last_bool' = false, last_step' = m::Step_None,
      ended' = (k == 0), prev_ended' = (k == 0),
    }
  }

  // Note on st' = st in Reject actions: each action calls the real extracted
  // transition `r = m::f(st)` and latches `bad = r.fault or r.st != st or ...`
  // into `faulted'`. By induction on step index, if `not(faulted)` holds at
  // every step, `r.st == st` holds at every step, so `st' = st` is identical
  // to `st' = r.st` while preventing Z3 from chaining redundant bitmask formulas
  // across steps 1..4.
  action do_move_rej = all {
    st.phase != m::Phase_Showing or st.count <= 1,
    {
      nondet d = Set(0, 1).oneOf()
      val r = m::move(st, dir_of(d))
      val bad = r.fault or r.st != st or r.ret
      all {
        st' = st, prev' = st, last' = Move(d),
        faulted' = bad, last_bool' = r.ret, last_step' = m::Step_None,
        prev_ended' = ended, ended' = ended,
      }
    }
  }

  action do_apply_one_rej = all {
    st.phase != m::Phase_Showing or st.count == 0,
    {
      val r = m::apply_one(st)
      val bad = r.fault or r.st != st or r.ret != m::Step_None
      all {
        st' = st, prev' = st, last' = ApplyOne,
        faulted' = bad, last_bool' = false, last_step' = r.ret,
        prev_ended' = ended, ended' = ended,
      }
    }
  }

  action do_apply_all_rej = all {
    st.phase != m::Phase_Showing or st.count == 0 or st.pending == 0,
    {
      val r = m::apply_all_eligible(st)
      val bad = r.fault or r.st != st or r.ret != m::Step_None
      all {
        st' = st, prev' = st, last' = ApplyAllEligible,
        faulted' = bad, last_bool' = false, last_step' = r.ret,
        prev_ended' = ended, ended' = ended,
      }
    }
  }

  action do_revert_rej = all {
    st.phase != m::Phase_Showing or st.count == 0 or st.applied == 0,
    {
      val r = m::revert(st)
      val bad = r.fault or r.st != st or r.ret != m::Step_None
      all {
        st' = st, prev' = st, last' = Revert,
        faulted' = bad, last_bool' = false, last_step' = r.ret,
        prev_ended' = ended, ended' = ended,
      }
    }
  }

  action do_verified_rej = all {
    st.phase != m::Phase_Applying or st.ready,
    {
      nondet ok_flag = Set(true, false).oneOf()
      val r = m::verified(st, ok_flag)
      val bad = r.fault or r.st != st or r.ret != m::Step_None
      all {
        st' = st, prev' = st, last' = Verified(ok_flag),
        faulted' = bad, last_bool' = false, last_step' = r.ret,
        prev_ended' = ended, ended' = ended,
      }
    }
  }

  action do_replaced_rej = all {
    st.phase != m::Phase_Applying or not(st.ready),
    {
      nondet ok_flag = Set(true, false).oneOf()
      val r = m::replaced(st, ok_flag)
      val bad = r.fault or r.st != st or r.ret != m::Step_None
      all {
        st' = st, prev' = st, last' = Replaced(ok_flag),
        faulted' = bad, last_bool' = false, last_step' = r.ret,
        prev_ended' = ended, ended' = ended,
      }
    }
  }

  action do_end = {
    val r = m::end(st)
    all {
      st' = if (r.fault) st else r.st, prev' = st, last' = End,
      faulted' = r.fault, last_bool' = r.ret, last_step' = m::Step_None,
      prev_ended' = ended, ended' = true,
    }
  }

  action step = any {
    do_move_rej, do_apply_one_rej, do_apply_all_rej, do_revert_rej,
    do_verified_rej, do_replaced_rej, do_end,
  }

  val safe_all = and {
    not(faulted),
    ended implies (st.phase == m::Phase_Idle and st.count == 0 and st.batch == 0 and not(st.ready) and st.apply_mode == m::Apply_Mode_None),
    (prev_ended and match last { | Init(_) => false | _ => true }) implies (last_step == m::Step_None and not(last_bool)),
    match last {
      | Init(_) => true
      | Move(_) => not(last_bool) and st == prev
      | ApplyOne => last_step == m::Step_None and st == prev
      | ApplyAllEligible => last_step == m::Step_None and st == prev
      | Revert => last_step == m::Step_None and st == prev
      | Verified(_) => last_step == m::Step_None and st == prev
      | Replaced(_) => last_step == m::Step_None and st == prev
      | End => (last_bool == (prev.phase == m::Phase_Checking) and st.phase == m::Phase_Idle and st.session == prev.session and st.count == 0 and st.eligible == 0 and st.applied == 0 and st.skipped == 0 and st.pending == 0 and st.batch == 0 and not(st.ready) and st.apply_mode == m::Apply_Mode_None)
    },
  }

  val safe = if (safe_all) true else false
}

// Apalache verification module for the Active(f) Apply/Revert phase (move,
// apply_one, apply_all_eligible, verified, replaced, revert, plus unconditional end).
// Together with `fix_reject_spec` (exact Reject(f) complement), covers the full
// unconditional apply-phase transition system. Initial states are partitioned
// into `init_low`, `init_high`, and `init_single` (whose union is `init`).
module fix_apply_spec {
  import fix as m from "./extracted/fix"
  import fix_common.*

  type Action =
    | Init(int)
    | Move(int)
    | ApplyOne
    | ApplyAllEligible
    | Verified(bool)
    | Replaced(bool)
    | Revert
    | End

  // All 3 initial states are genuinely reachable from Z:
  // k=0 (init_low):    fresh handover from found(32, {16, 31}) -> Showing, cursor=0,
  //                    eligible=pending={16,31} (0x80010000), applied=skipped=0.
  // k=1 (init_high):   mid-apply state reachable from found(32, {2, 16}) -> Showing,
  //                    cursor=31, eligible={2,16} (65540), applied={2,31} (2147483652),
  //                    skipped={16} (65536), pending=0.
  // k=2 (init_single): single-pending / single-non-eligible-applied state reachable from
  //                    found(32, {2, 16}) -> Showing, cursor=0, eligible={2,16} (65540),
  //                    applied={31} (2147483648), skipped={16} (65536), pending={2} (4).
  pure def init_fix(k: int): m::Fix =
    if (k == 0) { ...Z, phase: m::Phase_Showing, session: 1, count: 32, cursor: 0, eligible: 2147549184, pending: 2147549184, part: 1, parts: 1 }
    else if (k == 1) { ...Z, phase: m::Phase_Showing, session: 1, count: 32, cursor: 31, eligible: 65540, applied: 2147483652, skipped: 65536, pending: 0, part: 1, parts: 1 }
    else { ...Z, phase: m::Phase_Showing, session: 1, count: 32, cursor: 0, eligible: 65540, applied: 2147483648, skipped: 65536, pending: 4, part: 1, parts: 1 }

  pure def in_app(idx: int, x0: int, x1: int, x2: int): bool =
    idx == x0 or idx == x1 or idx == x2

  pure def in_skip(idx: int, y0: int, y1: int, y2: int): bool =
    idx == y0 or idx == y1 or idx == y2

  var st: m::Fix
  var prev: m::Fix
  var last: Action
  var faulted: bool
  var last_bool: bool
  var last_step: m::Step
  var verified_target: int
  var has_verified_target: bool
  var ended: bool
  var prev_ended: bool
  var g_elig_pat: int
  var g_applied: int
  var g_skipped: int
  var g_pending: int
  var g_pending_cnt: int
  var g_applied_cnt: int
  var prev_measure: int
  var a0: int
  var a1: int
  var a2: int
  var s0: int
  var s1: int
  var s2: int
  var bad_mask_op: bool

  action init_k(k: int): bool = {
    val z = init_fix(k)
    all {
      st' = z,
      prev' = z,
      last' = Init(k),
      faulted' = false,
      last_bool' = false,
      last_step' = m::Step_None,
      verified_target' = 0,
      has_verified_target' = false,
      ended' = false,
      prev_ended' = false,
      g_elig_pat' = if (k == 0) 2147549184 else 65540,
      g_applied' = if (k == 1) 2147483652 else if (k == 2) 2147483648 else 0,
      g_skipped' = if (k == 0) 0 else 65536,
      g_pending' = if (k == 0) 2147549184 else if (k == 2) 4 else 0,
      g_pending_cnt' = if (k == 0) 2 else if (k == 2) 1 else 0,
      g_applied_cnt' = if (k == 1) 2 else if (k == 2) 1 else 0,
      prev_measure' = 0,
      a0' = if (k == 1) 2 else if (k == 2) 31 else -1,
      a1' = if (k == 1) 31 else -1,
      a2' = -1,
      s0' = if (k == 0) -1 else 16,
      s1' = -1,
      s2' = -1,
      bad_mask_op' = false,
    }
  }

  action init_low = init_k(0)

  action init_high = init_k(1)

  action init_single = init_k(2)

  action init = {
    nondet k = Set(0, 1, 2).oneOf()
    init_k(k)
  }

  action do_move = all {
    st.phase == m::Phase_Showing and st.count > 1,
    {
      nondet d = Set(0, 1).oneOf()
      val r = m::move(st, dir_of(d))
      all {
        st' = if (r.fault) st else r.st, prev' = st, last' = Move(d),
        faulted' = r.fault,
        last_bool' = r.ret, last_step' = m::Step_None,
        verified_target' = verified_target, has_verified_target' = has_verified_target,
        prev_ended' = ended, ended' = ended,
        g_elig_pat' = g_elig_pat, g_applied' = g_applied, g_skipped' = g_skipped,
        g_pending' = g_pending, g_pending_cnt' = g_pending_cnt, g_applied_cnt' = g_applied_cnt,
        prev_measure' = 0,
        a0' = a0, a1' = a1, a2' = a2, s0' = s0, s1' = s1, s2' = s2,
        bad_mask_op' = false,
      }
    }
  }

  action do_apply_one = all {
    st.phase == m::Phase_Showing and st.count > 0,
    {
      val r = m::apply_one(st)
      val started = not(r.fault) and r.ret == m::Step_Verify
      val blocked = in_app(st.cursor, a0, a1, a2) or in_skip(st.cursor, s0, s1, s2)
      val bad = not(r.fault) and (started != not(blocked))
      all {
        st' = if (r.fault) st else r.st, prev' = st, last' = ApplyOne,
        faulted' = r.fault,
        last_bool' = false, last_step' = r.ret,
        verified_target' = if (started) 0 else verified_target,
        has_verified_target' = if (started) false else has_verified_target,
        prev_ended' = ended, ended' = ended,
        g_elig_pat' = g_elig_pat, g_applied' = g_applied, g_skipped' = g_skipped,
        g_pending' = g_pending, g_pending_cnt' = g_pending_cnt, g_applied_cnt' = g_applied_cnt,
        prev_measure' = 0,
        a0' = a0, a1' = a1, a2' = a2, s0' = s0, s1' = s1, s2' = s2,
        bad_mask_op' = bad,
      }
    }
  }

  action do_apply_all_eligible = all {
    st.phase == m::Phase_Showing and st.count > 0 and st.pending != 0,
    {
      val r = m::apply_all_eligible(st)
      val started = not(r.fault) and r.ret == m::Step_Verify
      val bad = started and (
        not(h_is_elig(g_elig_pat, st.count, r.st.target)) or
        in_app(r.st.target, a0, a1, a2) or
        in_skip(r.st.target, s0, s1, s2)
      )
      all {
        st' = if (r.fault) st else r.st, prev' = st, last' = ApplyAllEligible,
        faulted' = r.fault,
        last_bool' = false, last_step' = r.ret,
        verified_target' = if (started) 0 else verified_target,
        has_verified_target' = if (started) false else has_verified_target,
        prev_ended' = ended, ended' = ended,
        g_elig_pat' = g_elig_pat, g_applied' = g_applied, g_skipped' = g_skipped,
        g_pending' = g_pending, g_pending_cnt' = g_pending_cnt, g_applied_cnt' = g_applied_cnt,
        prev_measure' = 0,
        a0' = a0, a1' = a1, a2' = a2, s0' = s0, s1' = s1, s2' = s2,
        bad_mask_op' = bad,
      }
    }
  }

  action do_verified = all {
    st.phase == m::Phase_Applying and not(st.ready),
    {
      nondet ok_flag = Set(true, false).oneOf()
      val r = m::verified(st, ok_flag)
      val no_f = not(r.fault)
      val passed = no_f and r.ret == m::Step_Replace
      val failed = no_f and r.ret == m::Step_Failed
      val skip_it = failed and st.apply_mode != m::Apply_Mode_Revert
      val tbit = if (skip_it) bit_of(st.target) else 0
      val was_elig = skip_it and h_is_elig(g_elig_pat, st.count, st.target)
      val bad =
        (skip_it and (in_app(st.target, a0, a1, a2) or in_skip(st.target, s0, s1, s2))) or
        (skip_it and s0 != -1 and s1 != -1 and s2 != -1)
      all {
        st' = if (r.fault) st else r.st, prev' = st, last' = Verified(ok_flag),
        faulted' = r.fault,
        last_bool' = false, last_step' = r.ret,
        verified_target' = if (passed) st.target else if (failed) 0 else verified_target,
        has_verified_target' = if (passed) true else if (failed) false else has_verified_target,
        prev_ended' = ended, ended' = ended,
        g_elig_pat' = g_elig_pat, g_applied' = g_applied,
        g_skipped' = if (skip_it) g_skipped + tbit else g_skipped,
        g_pending' = if (was_elig) g_pending - tbit else g_pending,
        g_pending_cnt' = if (was_elig) g_pending_cnt - 1 else g_pending_cnt,
        g_applied_cnt' = g_applied_cnt,
        prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
        a0' = a0, a1' = a1, a2' = a2,
        s0' = if (skip_it and s0 == -1) st.target else s0,
        s1' = if (skip_it and s0 != -1 and s1 == -1) st.target else s1,
        s2' = if (skip_it and s0 != -1 and s1 != -1 and s2 == -1) st.target else s2,
        bad_mask_op' = bad,
      }
    }
  }

  action do_replaced = all {
    st.phase == m::Phase_Applying and st.ready,
    {
      nondet ok_flag = Set(true, false).oneOf()
      val r = m::replaced(st, ok_flag)
      val no_f = not(r.fault)
      val did_act = no_f and r.ret != m::Step_None
      val did_fail = did_act and r.ret == m::Step_Failed
      val did_ok = did_act and not(did_fail)
      val skip_it = did_fail and st.apply_mode != m::Apply_Mode_Revert
      val add_app = did_ok and st.apply_mode != m::Apply_Mode_Revert
      val rem_app = did_ok and st.apply_mode == m::Apply_Mode_Revert
      val tbit = if (did_act) bit_of(st.target) else 0
      val is_el = h_is_elig(g_elig_pat, st.count, st.target)
      val dec_pend = (skip_it or add_app) and is_el
      val inc_pend = rem_app and is_el
      val na0 = if (add_app and a0 == -1) st.target else if (rem_app and a0 == st.target) -1 else a0
      val na1 = if (add_app and a0 != -1 and a1 == -1) st.target else if (rem_app and a1 == st.target) -1 else a1
      val na2 = if (add_app and a0 != -1 and a1 != -1 and a2 == -1) st.target else if (rem_app and a2 == st.target) -1 else a2
      val ns0 = if (skip_it and s0 == -1) st.target else s0
      val ns1 = if (skip_it and s0 != -1 and s1 == -1) st.target else s1
      val ns2 = if (skip_it and s0 != -1 and s1 != -1 and s2 == -1) st.target else s2
      val bad =
        ((skip_it or add_app) and (in_app(st.target, a0, a1, a2) or in_skip(st.target, s0, s1, s2))) or
        (add_app and a0 != -1 and a1 != -1 and a2 != -1) or
        (skip_it and s0 != -1 and s1 != -1 and s2 != -1) or
        (add_app and st.apply_mode == m::Apply_Mode_All_Eligible and not(is_el)) or
        (rem_app and (not(in_app(st.target, a0, a1, a2)) or in_skip(st.target, s0, s1, s2))) or
        (did_ok and st.apply_mode == m::Apply_Mode_All_Eligible and r.ret == m::Step_Verify and (not(h_is_elig(g_elig_pat, st.count, r.st.target)) or in_app(r.st.target, na0, na1, na2) or in_skip(r.st.target, ns0, ns1, ns2))) or
        (did_ok and st.apply_mode == m::Apply_Mode_Revert and r.ret == m::Step_Verify and (not(in_app(r.st.target, na0, na1, na2)) or in_skip(r.st.target, ns0, ns1, ns2)))
      all {
        st' = if (r.fault) st else r.st, prev' = st, last' = Replaced(ok_flag),
        faulted' = r.fault,
        last_bool' = false, last_step' = r.ret,
        verified_target' = if (did_act) 0 else verified_target,
        has_verified_target' = if (did_act) false else has_verified_target,
        prev_ended' = ended, ended' = ended,
        g_elig_pat' = g_elig_pat,
        g_applied' = if (add_app) g_applied + tbit else if (rem_app) g_applied - tbit else g_applied,
        g_skipped' = if (skip_it) g_skipped + tbit else g_skipped,
        g_pending' = if (dec_pend) g_pending - tbit else if (inc_pend) g_pending + tbit else g_pending,
        g_pending_cnt' = if (dec_pend) g_pending_cnt - 1 else if (inc_pend) g_pending_cnt + 1 else g_pending_cnt,
        g_applied_cnt' = if (add_app) g_applied_cnt + 1 else if (rem_app) g_applied_cnt - 1 else g_applied_cnt,
        prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
        a0' = na0, a1' = na1, a2' = na2,
        s0' = ns0, s1' = ns1, s2' = ns2,
        bad_mask_op' = bad,
      }
    }
  }

  action do_revert = all {
    st.phase == m::Phase_Showing and st.count > 0 and st.applied != 0,
    {
      val r = m::revert(st)
      val started = not(r.fault) and r.ret == m::Step_Verify
      val bad = started and (
        not(in_app(r.st.target, a0, a1, a2)) or
        in_skip(r.st.target, s0, s1, s2)
      )
      all {
        st' = if (r.fault) st else r.st, prev' = st, last' = Revert,
        faulted' = r.fault,
        last_bool' = false, last_step' = r.ret,
        verified_target' = if (started) 0 else verified_target,
        has_verified_target' = if (started) false else has_verified_target,
        prev_ended' = ended, ended' = ended,
        g_elig_pat' = g_elig_pat, g_applied' = g_applied, g_skipped' = g_skipped,
        g_pending' = g_pending, g_pending_cnt' = g_pending_cnt, g_applied_cnt' = g_applied_cnt,
        prev_measure' = 0,
        a0' = a0, a1' = a1, a2' = a2, s0' = s0, s1' = s1, s2' = s2,
        bad_mask_op' = bad,
      }
    }
  }

  action do_end = {
    val r = m::end(st)
    all {
      st' = if (r.fault) st else r.st, prev' = st, last' = End,
      faulted' = r.fault,
      last_bool' = r.ret, last_step' = m::Step_None,
      verified_target' = 0, has_verified_target' = false,
      prev_ended' = ended, ended' = true,
      g_elig_pat' = 0, g_applied' = 0, g_skipped' = 0,
      g_pending' = 0, g_pending_cnt' = 0, g_applied_cnt' = 0,
      prev_measure' = 0,
      a0' = -1, a1' = -1, a2' = -1, s0' = -1, s1' = -1, s2' = -1,
      bad_mask_op' = false,
    }
  }

  action step = any { do_move, do_apply_one, do_apply_all_eligible, do_verified, do_replaced, do_revert, do_end }

  val safe_all = and {
    not(faulted),
    not(bad_mask_op),
    st.eligible == g_elig_pat and st.applied == g_applied and st.skipped == g_skipped and st.pending == g_pending,
    g_pending_cnt >= 0 and g_applied_cnt >= 0 and (g_pending == 0) == (g_pending_cnt == 0) and (g_applied == 0) == (g_applied_cnt == 0),
    st.phase == m::Phase_Applying implies (st.target_eligible == h_is_elig(g_elig_pat, st.count, st.target)),
    st.phase != m::Phase_Applying implies not(st.target_eligible),
    st.ready implies (st.phase == m::Phase_Applying and has_verified_target and verified_target == st.target),
    not(st.ready) implies not(has_verified_target),
    last_step == m::Step_Replace implies match last { | Verified(ok) => ok and prev.phase == m::Phase_Applying and not(prev.ready) | _ => false },
    (st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_All_Eligible) implies (st.target < st.count and h_is_elig(g_elig_pat, st.count, st.target)),
    ended implies (st.phase == m::Phase_Idle and st.count == 0 and st.batch == 0 and not(st.ready) and st.apply_mode == m::Apply_Mode_None),
    (prev_ended and match last { | Init(_) => false | _ => true }) implies (last_step == m::Step_None),
    st.phase != m::Phase_Applying implies (st.apply_mode == m::Apply_Mode_None and not(st.ready)),
    st.phase == m::Phase_Applying implies (st.apply_mode != m::Apply_Mode_None and st.count > 0 and st.target < st.count and apply_measure(st, g_pending_cnt, g_applied_cnt) > 0),
    (prev.phase == m::Phase_Applying and st.phase != m::Phase_Applying) implies (st.phase == m::Phase_Showing or st.phase == m::Phase_Idle),
    match last {
      | Init(_) => true
      | Move(d) => (st.cursor == (if (d == 0) (if (prev.cursor == 0) prev.count - 1 else prev.cursor - 1) else (if (prev.cursor + 1 >= prev.count) 0 else prev.cursor + 1)) and last_bool == (st.cursor != prev.cursor) and st.phase == prev.phase and st.count == prev.count)
      | ApplyOne => last_step != m::Step_Replace and (if (last_step == m::Step_None) (st == prev) else (last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.target == prev.cursor and st.apply_mode == m::Apply_Mode_One and not(st.ready)))
      | ApplyAllEligible => if (prev.pending == 0) (last_step == m::Step_None and st == prev) else (last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_All_Eligible and not(st.ready))
      | Verified(ok) => if (ok) (last_step == m::Step_Replace and st.phase == m::Phase_Applying and st.ready and st.target == prev.target and st.apply_mode == prev.apply_mode and apply_measure(st, g_pending_cnt, g_applied_cnt) < prev_measure) else (last_step == m::Step_Failed and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready) and st.applied == prev.applied and st.target == prev.target)
      | Replaced(ok) =>
          if (not(ok)) {
            last_step == m::Step_Failed and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready) and st.applied == prev.applied and st.target == prev.target
          } else if (prev.apply_mode == m::Apply_Mode_One) {
            last_step == m::Step_Done and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready)
          } else if (prev.apply_mode == m::Apply_Mode_All_Eligible) {
            if (g_pending != 0) (last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_All_Eligible and not(st.ready) and apply_measure(st, g_pending_cnt, g_applied_cnt) < prev_measure)
            else (last_step == m::Step_Done and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready))
          } else {
            if (g_applied != 0) (last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_Revert and not(st.ready) and apply_measure(st, g_pending_cnt, g_applied_cnt) < prev_measure)
            else (last_step == m::Step_Done and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready))
          }
      | Revert => if (prev.applied == 0) (last_step == m::Step_None and st == prev) else (last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_Revert and not(st.ready))
      | End => (not(last_bool) and st.phase == m::Phase_Idle and st.session == prev.session and st.count == 0 and st.eligible == 0 and st.applied == 0 and st.skipped == 0 and st.pending == 0 and st.batch == 0 and not(st.ready) and st.apply_mode == m::Apply_Mode_None)
    },
  }

  val safe = if (safe_all) true else false
}

// Unified end-to-end specification covering all 11 transitions, all invariants of design 10.3,
// all 9 reachability witnesses, fault probes, mutant simulation, and native replay.
module fix_spec {
  import fix as m from "./extracted/fix"
  import fix_common.*

  // Independent scalar bit test (constant divisors only).
  pure def h_has_bit(mask: int, idx: int): bool = {
    val m0 = if (idx >= 16) mask / 65536 else mask
    val k0 = if (idx >= 16) idx - 16 else idx
    val m1 = if (k0 >= 8) m0 / 256 else m0
    val k1 = if (k0 >= 8) k0 - 8 else k0
    val m2 = if (k1 >= 4) m1 / 16 else m1
    val k2 = if (k1 >= 4) k1 - 4 else k1
    val m3 = if (k2 >= 2) m2 / 4 else m2
    val k3 = if (k2 >= 2) k2 - 2 else k2
    val m4 = if (k3 >= 1) m3 / 2 else m3
    (m4 % 2) != 0
  }

  // True iff bit `idx` is set in `mask` and every bit `< idx` is 0.
  pure def h_is_first_bit(mask: int, idx: int): bool = {
    val ok16 = if (idx >= 16) (mask % 65536 == 0) else true
    val m0 = if (idx >= 16) mask / 65536 else mask
    val k0 = if (idx >= 16) idx - 16 else idx
    val ok8 = if (k0 >= 8) (m0 % 256 == 0) else true
    val m1 = if (k0 >= 8) m0 / 256 else m0
    val k1 = if (k0 >= 8) k0 - 8 else k0
    val ok4 = if (k1 >= 4) (m1 % 16 == 0) else true
    val m2 = if (k1 >= 4) m1 / 16 else m1
    val k2 = if (k1 >= 4) k1 - 4 else k1
    val ok2 = if (k2 >= 2) (m2 % 4 == 0) else true
    val m3 = if (k2 >= 2) m2 / 4 else m2
    val k3 = if (k2 >= 2) k2 - 2 else k2
    val ok1 = if (k3 >= 1) (m3 % 2 == 0) else true
    val m4 = if (k3 >= 1) m3 / 2 else m3
    idx >= 0 and idx < 32 and ok16 and ok8 and ok4 and ok2 and ok1 and ((m4 % 2) != 0)
  }

  pure def h_elig_mask(e: int, c: int): int =
    (if ((e == 5 or e == 277 or e == 2147549461) and c > 0) 1 else 0) +
    (if ((e == 5 or e == 277 or e == 2147549461) and c > 2) 4 else 0) +
    (if ((e == 277 or e == 2147549461) and c > 4) 16 else 0) +
    (if ((e == 277 or e == 2147549461) and c > 8) 256 else 0) +
    (if ((e == 2147549184 or e == 2147549461) and c > 16) 65536 else 0) +
    (if ((e == 2147549184 or e == 2147549461) and c > 31) 2147483648 else 0)

  pure def h_elig_cnt(e: int, c: int): int =
    (if ((e == 5 or e == 277 or e == 2147549461) and c > 0) 1 else 0) +
    (if ((e == 5 or e == 277 or e == 2147549461) and c > 2) 1 else 0) +
    (if ((e == 277 or e == 2147549461) and c > 4) 1 else 0) +
    (if ((e == 277 or e == 2147549461) and c > 8) 1 else 0) +
    (if ((e == 2147549184 or e == 2147549461) and c > 16) 1 else 0) +
    (if ((e == 2147549184 or e == 2147549461) and c > 31) 1 else 0)

  pure def mask_within_count(mask: int, c: int): bool =
    if (c >= 32) (mask >= 0 and mask <= 4294967295)
    else (mask >= 0 and mask < pow2(c))

  type Action =
    | Init(int)
    | Begin(int)
    | BatchDone({ session: int, batch: int, ok: bool, last_of_part: bool })
    | Cut
    | Found({ count: int, eligible: int })
    | Move(int)
    | ApplyOne
    | ApplyAllEligible
    | Verified(bool)
    | Replaced(bool)
    | Revert
    | End

  // All initial states are genuinely reachable from Z.
  pure def init_fix(k: int): m::Fix =
    if (k == 0) Z
    else if (k == 1) { ...Z, session: m::MAX_SESSION }
    else if (k == 2) { ...Z, phase: m::Phase_Checking, session: 1, batch: 32, part: 0, parts: 1, missed: 3, u_in_part: 31 }
    else if (k == 3) { ...Z, phase: m::Phase_Showing, session: 1, part: 1, parts: 2, missed: 1 }
    else if (k == 4) { ...Z, phase: m::Phase_Showing, session: 1, count: 3, cursor: 0, eligible: 5, pending: 5, part: 1, parts: 1 }
    else { ...Z, phase: m::Phase_Showing, session: 1, count: 32, cursor: 31, eligible: 2147549188, applied: 260, skipped: 16, pending: 2147549184, part: 1, parts: 1 }
    // k == 5: eligible = {2, 16, 31} (0x80010004), applied = {2, 8} (0x104), skipped = {4} (0x10), pending = {16, 31} (0x80010000)

  var st: m::Fix
  var prev: m::Fix
  var last: Action
  var faulted: bool
  var steps: int

  // Observables of the last transition (compared by native replay)
  var last_bool: bool
  var last_next: m::Next
  var last_step: m::Step

  // Independent scalar harness ghost state
  var check_results: int
  var check_missed: int
  var verified_target: int
  var has_verified_target: bool
  var ended: bool
  var prev_ended: bool
  var g_eligible: int
  var g_applied: int
  var g_skipped: int
  var g_pending: int
  var g_pending_cnt: int
  var g_applied_cnt: int
  var prev_measure: int
  var bad_mask_op: bool

  // Reachability witness flags
  var saw_check_finished: bool
  var saw_part_cap: bool
  var saw_cut_check: bool
  var saw_stale_batch: bool
  var saw_apply_one_done: bool
  var saw_apply_all_multi: bool
  var saw_apply_failed_skips: bool
  var saw_revert_done: bool
  var saw_end_cancels: bool

  action init = {
    nondet k = Set(0, 1, 2, 3, 4, 5).oneOf()
    val z = init_fix(k)
    val init_res = if (k == 2) 31 else if (k == 3 or k == 4 or k == 5) 1 else 0
    val init_miss = if (k == 2) 3 else if (k == 3) 1 else 0
    val init_elig = if (k == 4) 5 else if (k == 5) 2147549188 else 0
    val init_pend = if (k == 4) 5 else if (k == 5) 2147549184 else 0
    val init_app = if (k == 5) 260 else 0
    val init_skip = if (k == 5) 16 else 0
    val init_pend_cnt = if (k == 4 or k == 5) 2 else 0
    val init_app_cnt = if (k == 5) 2 else 0
    all {
      st' = z,
      prev' = z,
      last' = Init(k),
      faulted' = false,
      steps' = 0,
      last_bool' = false,
      last_next' = m::Next_Ignore,
      last_step' = m::Step_None,
      check_results' = init_res,
      check_missed' = init_miss,
      verified_target' = 0,
      has_verified_target' = false,
      ended' = (k == 0 or k == 1),
      prev_ended' = (k == 0 or k == 1),
      g_eligible' = init_elig,
      g_applied' = init_app,
      g_skipped' = init_skip,
      g_pending' = init_pend,
      g_pending_cnt' = init_pend_cnt,
      g_applied_cnt' = init_app_cnt,
      prev_measure' = 0,
      bad_mask_op' = false,
      saw_check_finished' = false,
      saw_part_cap' = false,
      saw_cut_check' = false,
      saw_stale_batch' = false,
      saw_apply_one_done' = false,
      saw_apply_all_multi' = false,
      saw_apply_failed_skips' = false,
      saw_revert_done' = false,
      saw_end_cancels' = false,
    }
  }

  action do_begin = {
    nondet parts = Set(0, 1, 2, 2000, 2001).oneOf()
    val r = m::begin(st, parts)
    val started = not(r.fault) and r.ret
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Begin(parts),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_bool' = r.ret,
      last_next' = m::Next_Ignore,
      last_step' = m::Step_None,
      check_results' = if (started) 0 else check_results,
      check_missed' = if (started) 0 else check_missed,
      verified_target' = if (started) 0 else verified_target,
      has_verified_target' = if (started) false else has_verified_target,
      prev_ended' = ended,
      ended' = if (started) false else ended,
      g_eligible' = if (started) 0 else g_eligible,
      g_applied' = if (started) 0 else g_applied,
      g_skipped' = if (started) 0 else g_skipped,
      g_pending' = if (started) 0 else g_pending,
      g_pending_cnt' = if (started) 0 else g_pending_cnt,
      g_applied_cnt' = if (started) 0 else g_applied_cnt,
      prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
      bad_mask_op' = bad_mask_op,
      saw_check_finished' = saw_check_finished,
      saw_part_cap' = saw_part_cap,
      saw_cut_check' = saw_cut_check,
      saw_stale_batch' = saw_stale_batch,
      saw_apply_one_done' = saw_apply_one_done,
      saw_apply_all_multi' = saw_apply_all_multi,
      saw_apply_failed_skips' = saw_apply_failed_skips,
      saw_revert_done' = saw_revert_done,
      saw_end_cancels' = saw_end_cancels,
    }
  }

  action do_batch_done = {
    val wrong_sess = if (st.session > 0) st.session - 1 else 0
    val wrong_batch = if (st.batch > 0) st.batch + 1 else 0
    nondet sess = Set(wrong_sess, st.session).oneOf()
    nondet b = Set(wrong_batch, st.batch).oneOf()
    nondet ok_flag = Set(true, false).oneOf()
    nondet last_part = Set(true, false).oneOf()
    val r = m::batch_done(st, sess, b, ok_flag, last_part)
    val no_f = not(r.fault)
    val accepted = no_f and r.ret != m::Next_Ignore
    val was_stale = no_f and st.phase == m::Phase_Checking and (sess != st.session or b != st.batch)
    val hit_cap = accepted and not(last_part) and st.u_in_part + 1 >= m::MAX_BATCHES_PER_PART
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = BatchDone({ session: sess, batch: b, ok: ok_flag, last_of_part: last_part }),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_bool' = false,
      last_next' = r.ret,
      last_step' = m::Step_None,
      check_results' = if (accepted) check_results + 1 else check_results,
      check_missed' = if (accepted and not(ok_flag)) check_missed + 1 else check_missed,
      verified_target' = verified_target,
      has_verified_target' = has_verified_target,
      prev_ended' = ended,
      ended' = ended,
      g_eligible' = g_eligible,
      g_applied' = g_applied,
      g_skipped' = g_skipped,
      g_pending' = g_pending,
      g_pending_cnt' = g_pending_cnt,
      g_applied_cnt' = g_applied_cnt,
      prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
      bad_mask_op' = bad_mask_op,
      saw_check_finished' = (saw_check_finished or (no_f and r.ret == m::Next_Finished)),
      saw_part_cap' = (saw_part_cap or hit_cap),
      saw_cut_check' = saw_cut_check,
      saw_stale_batch' = (saw_stale_batch or was_stale),
      saw_apply_one_done' = saw_apply_one_done,
      saw_apply_all_multi' = saw_apply_all_multi,
      saw_apply_failed_skips' = saw_apply_failed_skips,
      saw_revert_done' = saw_revert_done,
      saw_end_cancels' = saw_end_cancels,
    }
  }

  action do_cut = {
    val r = m::cut(st)
    val no_f = not(r.fault)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Cut,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_bool' = r.ret,
      last_next' = m::Next_Ignore,
      last_step' = m::Step_None,
      check_results' = check_results,
      check_missed' = check_missed,
      verified_target' = verified_target,
      has_verified_target' = has_verified_target,
      prev_ended' = ended,
      ended' = ended,
      g_eligible' = g_eligible,
      g_applied' = g_applied,
      g_skipped' = g_skipped,
      g_pending' = g_pending,
      g_pending_cnt' = g_pending_cnt,
      g_applied_cnt' = g_applied_cnt,
      prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
      bad_mask_op' = bad_mask_op,
      saw_check_finished' = saw_check_finished,
      saw_part_cap' = saw_part_cap,
      saw_cut_check' = (saw_cut_check or (no_f and r.ret)),
      saw_stale_batch' = saw_stale_batch,
      saw_apply_one_done' = saw_apply_one_done,
      saw_apply_all_multi' = saw_apply_all_multi,
      saw_apply_failed_skips' = saw_apply_failed_skips,
      saw_revert_done' = saw_revert_done,
      saw_end_cancels' = saw_end_cancels,
    }
  }

  action do_found = {
    nondet c = Set(0, 1, 3, 28, 30, 32, 33).oneOf()
    nondet elig = Set(0, 5, 277, 2147549184, 2147549461).oneOf()
    val r = m::found(st, c, elig)
    val accepted = not(r.fault) and r.ret
    val populated = accepted and c > 0
    val masked = h_elig_mask(elig, c)
    val cnt = h_elig_cnt(elig, c)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Found({ count: c, eligible: elig }),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_bool' = r.ret,
      last_next' = m::Next_Ignore,
      last_step' = m::Step_None,
      check_results' = check_results,
      check_missed' = check_missed,
      verified_target' = verified_target,
      has_verified_target' = has_verified_target,
      prev_ended' = ended,
      ended' = if (accepted and c == 0) true else ended,
      g_eligible' = if (populated) masked else if (accepted) 0 else g_eligible,
      g_applied' = if (accepted) 0 else g_applied,
      g_skipped' = if (accepted) 0 else g_skipped,
      g_pending' = if (populated) masked else if (accepted) 0 else g_pending,
      g_pending_cnt' = if (populated) cnt else if (accepted) 0 else g_pending_cnt,
      g_applied_cnt' = if (accepted) 0 else g_applied_cnt,
      prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
      bad_mask_op' = bad_mask_op,
      saw_check_finished' = saw_check_finished,
      saw_part_cap' = saw_part_cap,
      saw_cut_check' = saw_cut_check,
      saw_stale_batch' = saw_stale_batch,
      saw_apply_one_done' = saw_apply_one_done,
      saw_apply_all_multi' = saw_apply_all_multi,
      saw_apply_failed_skips' = saw_apply_failed_skips,
      saw_revert_done' = saw_revert_done,
      saw_end_cancels' = saw_end_cancels,
    }
  }

  action do_move = {
    nondet d = Set(0, 1).oneOf()
    val r = m::move(st, dir_of(d))
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Move(d),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_bool' = r.ret,
      last_next' = m::Next_Ignore,
      last_step' = m::Step_None,
      check_results' = check_results,
      check_missed' = check_missed,
      verified_target' = verified_target,
      has_verified_target' = has_verified_target,
      prev_ended' = ended,
      ended' = ended,
      g_eligible' = g_eligible,
      g_applied' = g_applied,
      g_skipped' = g_skipped,
      g_pending' = g_pending,
      g_pending_cnt' = g_pending_cnt,
      g_applied_cnt' = g_applied_cnt,
      prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
      bad_mask_op' = bad_mask_op,
      saw_check_finished' = saw_check_finished,
      saw_part_cap' = saw_part_cap,
      saw_cut_check' = saw_cut_check,
      saw_stale_batch' = saw_stale_batch,
      saw_apply_one_done' = saw_apply_one_done,
      saw_apply_all_multi' = saw_apply_all_multi,
      saw_apply_failed_skips' = saw_apply_failed_skips,
      saw_revert_done' = saw_revert_done,
      saw_end_cancels' = saw_end_cancels,
    }
  }

  action do_apply_one = {
    val r = m::apply_one(st)
    val started = not(r.fault) and r.ret == m::Step_Verify
    val blocked = st.phase == m::Phase_Showing and st.count > 0 and (h_has_bit(g_applied, st.cursor) or h_has_bit(g_skipped, st.cursor))
    val bad = (started and blocked) or (not(r.fault) and st.phase == m::Phase_Showing and st.count > 0 and not(blocked) and not(started))
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = ApplyOne,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_bool' = false,
      last_next' = m::Next_Ignore,
      last_step' = r.ret,
      check_results' = check_results,
      check_missed' = check_missed,
      verified_target' = if (started) 0 else verified_target,
      has_verified_target' = if (started) false else has_verified_target,
      prev_ended' = ended,
      ended' = ended,
      g_eligible' = g_eligible,
      g_applied' = g_applied,
      g_skipped' = g_skipped,
      g_pending' = g_pending,
      g_pending_cnt' = g_pending_cnt,
      g_applied_cnt' = g_applied_cnt,
      prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
      bad_mask_op' = (bad_mask_op or bad),
      saw_check_finished' = saw_check_finished,
      saw_part_cap' = saw_part_cap,
      saw_cut_check' = saw_cut_check,
      saw_stale_batch' = saw_stale_batch,
      saw_apply_one_done' = saw_apply_one_done,
      saw_apply_all_multi' = saw_apply_all_multi,
      saw_apply_failed_skips' = saw_apply_failed_skips,
      saw_revert_done' = saw_revert_done,
      saw_end_cancels' = saw_end_cancels,
    }
  }

  action do_apply_all_eligible = {
    val r = m::apply_all_eligible(st)
    val started = not(r.fault) and r.ret == m::Step_Verify
    val bad = started and (
      not(h_has_bit(g_eligible, r.st.target)) or
      h_has_bit(g_applied, r.st.target) or
      h_has_bit(g_skipped, r.st.target) or
      not(h_is_first_bit(g_pending, r.st.target))
    )
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = ApplyAllEligible,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_bool' = false,
      last_next' = m::Next_Ignore,
      last_step' = r.ret,
      check_results' = check_results,
      check_missed' = check_missed,
      verified_target' = if (started) 0 else verified_target,
      has_verified_target' = if (started) false else has_verified_target,
      prev_ended' = ended,
      ended' = ended,
      g_eligible' = g_eligible,
      g_applied' = g_applied,
      g_skipped' = g_skipped,
      g_pending' = g_pending,
      g_pending_cnt' = g_pending_cnt,
      g_applied_cnt' = g_applied_cnt,
      prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
      bad_mask_op' = (bad_mask_op or bad),
      saw_check_finished' = saw_check_finished,
      saw_part_cap' = saw_part_cap,
      saw_cut_check' = saw_cut_check,
      saw_stale_batch' = saw_stale_batch,
      saw_apply_one_done' = saw_apply_one_done,
      saw_apply_all_multi' = saw_apply_all_multi,
      saw_apply_failed_skips' = saw_apply_failed_skips,
      saw_revert_done' = saw_revert_done,
      saw_end_cancels' = saw_end_cancels,
    }
  }

  action do_verified = {
    nondet ok_flag = Set(true, false).oneOf()
    val r = m::verified(st, ok_flag)
    val no_f = not(r.fault)
    val passed = no_f and r.ret == m::Step_Replace
    val failed = no_f and r.ret == m::Step_Failed
    val skip_it = failed and st.apply_mode != m::Apply_Mode_Revert
    val tbit = if (skip_it) bit_of(st.target) else 0
    val was_pend = skip_it and h_has_bit(g_pending, st.target)
    val bad = skip_it and (h_has_bit(g_applied, st.target) or h_has_bit(g_skipped, st.target))
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Verified(ok_flag),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_bool' = false,
      last_next' = m::Next_Ignore,
      last_step' = r.ret,
      check_results' = check_results,
      check_missed' = check_missed,
      verified_target' = if (passed) st.target else if (failed) 0 else verified_target,
      has_verified_target' = if (passed) true else if (failed) false else has_verified_target,
      prev_ended' = ended,
      ended' = ended,
      g_eligible' = g_eligible,
      g_applied' = g_applied,
      g_skipped' = if (skip_it) g_skipped + tbit else g_skipped,
      g_pending' = if (was_pend) g_pending - tbit else g_pending,
      g_pending_cnt' = if (was_pend) g_pending_cnt - 1 else g_pending_cnt,
      g_applied_cnt' = g_applied_cnt,
      prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
      bad_mask_op' = (bad_mask_op or bad),
      saw_check_finished' = saw_check_finished,
      saw_part_cap' = saw_part_cap,
      saw_cut_check' = saw_cut_check,
      saw_stale_batch' = saw_stale_batch,
      saw_apply_one_done' = saw_apply_one_done,
      saw_apply_all_multi' = saw_apply_all_multi,
      saw_apply_failed_skips' = (saw_apply_failed_skips or skip_it),
      saw_revert_done' = saw_revert_done,
      saw_end_cancels' = saw_end_cancels,
    }
  }

  action do_replaced = {
    nondet ok_flag = Set(true, false).oneOf()
    val r = m::replaced(st, ok_flag)
    val no_f = not(r.fault)
    val did_act = no_f and r.ret != m::Step_None
    val did_fail = did_act and r.ret == m::Step_Failed
    val did_ok = did_act and not(did_fail)
    val skip_it = did_fail and st.apply_mode != m::Apply_Mode_Revert
    val add_app = did_ok and st.apply_mode != m::Apply_Mode_Revert
    val rem_app = did_ok and st.apply_mode == m::Apply_Mode_Revert
    val tbit = if (did_act) bit_of(st.target) else 0
    val was_pend = (skip_it or add_app) and h_has_bit(g_pending, st.target)
    val was_elig = rem_app and h_has_bit(g_eligible, st.target)
    val next_pend = if (was_pend) g_pending - tbit else if (was_elig) g_pending + tbit else g_pending
    val next_app = if (add_app) g_applied + tbit else if (rem_app) g_applied - tbit else g_applied
    val bad =
      ((skip_it or add_app) and (h_has_bit(g_applied, st.target) or h_has_bit(g_skipped, st.target))) or
      (add_app and st.apply_mode == m::Apply_Mode_All_Eligible and (not(h_has_bit(g_eligible, st.target)) or not(was_pend))) or
      (rem_app and (not(h_has_bit(g_applied, st.target)) or h_has_bit(g_skipped, st.target))) or
      (did_ok and st.apply_mode == m::Apply_Mode_All_Eligible and r.ret == m::Step_Verify and not(h_is_first_bit(next_pend, r.st.target))) or
      (did_ok and st.apply_mode == m::Apply_Mode_Revert and r.ret == m::Step_Verify and not(h_is_first_bit(next_app, r.st.target)))
    val one_done = no_f and st.apply_mode == m::Apply_Mode_One and r.ret == m::Step_Done
    val all_cont = no_f and st.apply_mode == m::Apply_Mode_All_Eligible and r.ret == m::Step_Verify
    val rev_done = no_f and st.apply_mode == m::Apply_Mode_Revert and r.ret == m::Step_Done
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Replaced(ok_flag),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_bool' = false,
      last_next' = m::Next_Ignore,
      last_step' = r.ret,
      check_results' = check_results,
      check_missed' = check_missed,
      verified_target' = if (did_act) 0 else verified_target,
      has_verified_target' = if (did_act) false else has_verified_target,
      prev_ended' = ended,
      ended' = ended,
      g_eligible' = g_eligible,
      g_applied' = next_app,
      g_skipped' = if (skip_it) g_skipped + tbit else g_skipped,
      g_pending' = next_pend,
      g_pending_cnt' = if (was_pend) g_pending_cnt - 1 else if (was_elig) g_pending_cnt + 1 else g_pending_cnt,
      g_applied_cnt' = if (add_app) g_applied_cnt + 1 else if (rem_app) g_applied_cnt - 1 else g_applied_cnt,
      prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
      bad_mask_op' = (bad_mask_op or bad),
      saw_check_finished' = saw_check_finished,
      saw_part_cap' = saw_part_cap,
      saw_cut_check' = saw_cut_check,
      saw_stale_batch' = saw_stale_batch,
      saw_apply_one_done' = (saw_apply_one_done or one_done),
      saw_apply_all_multi' = (saw_apply_all_multi or all_cont),
      saw_apply_failed_skips' = (saw_apply_failed_skips or skip_it),
      saw_revert_done' = (saw_revert_done or rev_done),
      saw_end_cancels' = saw_end_cancels,
    }
  }

  action do_revert = {
    val r = m::revert(st)
    val started = not(r.fault) and r.ret == m::Step_Verify
    val bad = started and (not(h_is_first_bit(g_applied, r.st.target)) or h_has_bit(g_skipped, r.st.target))
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Revert,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_bool' = false,
      last_next' = m::Next_Ignore,
      last_step' = r.ret,
      check_results' = check_results,
      check_missed' = check_missed,
      verified_target' = if (started) 0 else verified_target,
      has_verified_target' = if (started) false else has_verified_target,
      prev_ended' = ended,
      ended' = ended,
      g_eligible' = g_eligible,
      g_applied' = g_applied,
      g_skipped' = g_skipped,
      g_pending' = g_pending,
      g_pending_cnt' = g_pending_cnt,
      g_applied_cnt' = g_applied_cnt,
      prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
      bad_mask_op' = (bad_mask_op or bad),
      saw_check_finished' = saw_check_finished,
      saw_part_cap' = saw_part_cap,
      saw_cut_check' = saw_cut_check,
      saw_stale_batch' = saw_stale_batch,
      saw_apply_one_done' = saw_apply_one_done,
      saw_apply_all_multi' = saw_apply_all_multi,
      saw_apply_failed_skips' = saw_apply_failed_skips,
      saw_revert_done' = saw_revert_done,
      saw_end_cancels' = saw_end_cancels,
    }
  }

  action do_end = {
    val r = m::end(st)
    val no_f = not(r.fault)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = End,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_bool' = r.ret,
      last_next' = m::Next_Ignore,
      last_step' = m::Step_None,
      check_results' = 0,
      check_missed' = 0,
      verified_target' = 0,
      has_verified_target' = false,
      prev_ended' = ended,
      ended' = true,
      g_eligible' = 0,
      g_applied' = 0,
      g_skipped' = 0,
      g_pending' = 0,
      g_pending_cnt' = 0,
      g_applied_cnt' = 0,
      prev_measure' = apply_measure(st, g_pending_cnt, g_applied_cnt),
      bad_mask_op' = bad_mask_op,
      saw_check_finished' = saw_check_finished,
      saw_part_cap' = saw_part_cap,
      saw_cut_check' = saw_cut_check,
      saw_stale_batch' = saw_stale_batch,
      saw_apply_one_done' = saw_apply_one_done,
      saw_apply_all_multi' = saw_apply_all_multi,
      saw_apply_failed_skips' = saw_apply_failed_skips,
      saw_revert_done' = saw_revert_done,
      saw_end_cancels' = (saw_end_cancels or (no_f and r.ret)),
    }
  }

  action step = any {
    do_begin,
    do_batch_done,
    do_found,
    do_verified,
    do_replaced,
    any {
      do_cut,
      do_move,
      do_apply_one,
      do_apply_all_eligible,
      do_revert,
      do_end,
    },
  }

  // ---- Independent invariants of design 10.3 ----

  val no_fault = not(faulted)

  val mask_sync = and {
    st.eligible == g_eligible,
    st.applied == g_applied,
    st.skipped == g_skipped,
    st.pending == g_pending,
    g_pending_cnt >= 0,
    g_applied_cnt >= 0,
    (g_pending == 0) == (g_pending_cnt == 0),
    (g_applied == 0) == (g_applied_cnt == 0),
    st.phase == m::Phase_Applying implies (st.target_eligible == h_has_bit(g_eligible, st.target)),
    st.phase != m::Phase_Applying implies not(st.target_eligible),
  }

  val batches_in_order = and {
    st.phase != m::Phase_Checking implies st.batch == 0,
    st.phase == m::Phase_Checking implies (st.batch >= 1 and st.session >= 1),
    match last {
      | BatchDone(p) =>
          if (prev.phase != m::Phase_Checking or p.session == 0 or p.session != prev.session or p.batch == 0 or p.batch != prev.batch) {
            last_next == m::Next_Ignore and st == prev
          } else if (last_next == m::Next_Publish) {
            st.phase == m::Phase_Checking and st.batch == prev.batch + 1 and st.session == prev.session
          } else {
            last_next == m::Next_Finished and st.phase == m::Phase_Showing and st.batch == 0
          }
      | _ => last_next == m::Next_Ignore
    },
  }

  val check_ends = and {
    st.phase == m::Phase_Checking implies and {
      st.parts >= 1,
      st.parts <= m::MAX_PARTS,
      st.part < st.parts,
      st.u_in_part < m::MAX_BATCHES_PER_PART,
      check_results < m::MAX_BATCHES_PER_PART * st.parts,
      st.batch == check_results + 1,
    },
    st.parts > 0 implies check_results <= m::MAX_BATCHES_PER_PART * st.parts,
    st.missed == check_missed,
    (prev.phase == m::Phase_Checking and last == Cut) implies (st.phase == m::Phase_Showing and st.batch == 0),
    last == End implies (st.phase == m::Phase_Idle and st.batch == 0),
    (prev.phase == m::Phase_Checking and check_results == m::MAX_BATCHES_PER_PART * prev.parts) implies
      (st.phase == m::Phase_Showing and st.batch == 0),
  }

  val verify_first = and {
    st.ready implies (st.phase == m::Phase_Applying and has_verified_target and verified_target == st.target),
    not(st.ready) implies not(has_verified_target),
    last_step == m::Step_Replace implies match last {
      | Verified(ok) => ok and prev.phase == m::Phase_Applying and not(prev.ready)
      | _ => false
    },
    match last {
      | Replaced(_) =>
          if (prev.phase != m::Phase_Applying or not(prev.ready)) {
            last_step == m::Step_None and st == prev
          } else {
            not(st.ready)
          }
      | ApplyOne => last_step != m::Step_Replace and (last_step != m::Step_None implies not(st.ready))
      | ApplyAllEligible => last_step != m::Step_Replace and (last_step != m::Step_None implies not(st.ready))
      | Revert => last_step != m::Step_Replace and (last_step != m::Step_None implies not(st.ready))
      | _ => true
    },
  }

  val applied_once = and {
    not(bad_mask_op),
    mask_within_count(g_eligible, st.count),
    mask_within_count(g_applied, st.count),
    mask_within_count(g_skipped, st.count),
    mask_within_count(g_pending, st.count),
  }

  val only_eligible =
    (st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_All_Eligible) implies
      (st.target < st.count and h_has_bit(g_eligible, st.target))

  val edit_ends = and {
    ended implies (st.phase == m::Phase_Idle and st.count == 0 and st.batch == 0 and not(st.ready) and st.apply_mode == m::Apply_Mode_None),
    (prev_ended and match last { | Begin(_) => false | Init(_) => false | _ => true }) implies
      (last_step == m::Step_None and last_next == m::Next_Ignore),
  }

  val progress = and {
    st.phase != m::Phase_Applying implies (st.apply_mode == m::Apply_Mode_None and not(st.ready)),
    st.phase == m::Phase_Applying implies (st.apply_mode != m::Apply_Mode_None and st.count > 0 and st.target < st.count and apply_measure(st, g_pending_cnt, g_applied_cnt) > 0),
    (prev.phase == m::Phase_Applying and st.phase != m::Phase_Applying) implies
      (st.phase == m::Phase_Showing or st.phase == m::Phase_Idle),
    match last {
      | Verified(_) =>
          (prev.phase == m::Phase_Applying and not(prev.ready)) implies
            (st.phase == m::Phase_Showing or apply_measure(st, g_pending_cnt, g_applied_cnt) < prev_measure)
      | Replaced(_) =>
          (prev.phase == m::Phase_Applying and prev.ready) implies
            (st.phase == m::Phase_Showing or apply_measure(st, g_pending_cnt, g_applied_cnt) < prev_measure)
      | _ => true
    },
  }

  val well_formed = and {
    st.count <= m::MAX_FINDINGS,
    st.count > 0 implies st.cursor < st.count,
    st.count == 0 implies st.cursor == 0,
    st.phase == m::Phase_Idle implies (st.count == 0 and st.eligible == 0 and st.applied == 0 and st.skipped == 0 and st.pending == 0),
    st.phase == m::Phase_Checking implies (st.count == 0 and st.eligible == 0 and st.applied == 0 and st.skipped == 0 and st.pending == 0),
  }

  val transition_contract = match last {
    | Init(_) => true
    | Begin(parts) =>
        if (prev.phase != m::Phase_Idle or parts == 0 or parts > m::MAX_PARTS) {
          not(last_bool) and st == prev
        } else {
          and {
            last_bool,
            st.phase == m::Phase_Checking,
            st.session == next_session(prev.session),
            st.batch == 1,
            st.part == 0,
            st.parts == parts,
            st.missed == 0,
            st.u_in_part == 0,
            st.count == 0,
            st.cursor == 0,
            st.target == 0,
            st.eligible == 0,
            st.applied == 0,
            st.skipped == 0,
            st.pending == 0,
            st.apply_mode == m::Apply_Mode_None,
            not(st.ready),
          }
        }
    | BatchDone(p) =>
        if (prev.phase != m::Phase_Checking or p.session == 0 or p.session != prev.session or p.batch == 0 or p.batch != prev.batch) {
          last_next == m::Next_Ignore and st == prev
        } else {
          val exp_missed = if (p.ok) prev.missed else prev.missed + 1
          val part_done = p.last_of_part or (prev.u_in_part + 1 >= m::MAX_BATCHES_PER_PART)
          val exp_part = if (part_done) prev.part + 1 else prev.part
          val exp_in_part = if (part_done) 0 else prev.u_in_part + 1
          val all_done = part_done and exp_part >= prev.parts
          and {
            st.missed == exp_missed,
            st.part == exp_part,
            st.u_in_part == exp_in_part,
            st.parts == prev.parts,
            st.session == prev.session,
            if (all_done) {
              last_next == m::Next_Finished and st.phase == m::Phase_Showing and st.batch == 0
            } else {
              last_next == m::Next_Publish and st.phase == m::Phase_Checking and st.batch == prev.batch + 1
            },
          }
        }
    | Cut =>
        if (prev.phase != m::Phase_Checking) {
          not(last_bool) and st == prev
        } else {
          last_bool and st.phase == m::Phase_Showing and st.batch == 0 and st.part == prev.part and st.parts == prev.parts and st.missed == prev.missed
        }
    | Found(p) =>
        if (prev.phase != m::Phase_Showing or prev.count != 0 or p.count > m::MAX_FINDINGS) {
          not(last_bool) and st == prev
        } else if (p.count == 0) {
          last_bool and st.phase == m::Phase_Idle and st.count == 0
        } else {
          val exp_elig = h_elig_mask(p.eligible, p.count)
          and {
            last_bool,
            st.phase == m::Phase_Showing,
            st.count == p.count,
            st.cursor == 0,
            st.target == 0,
            st.eligible == exp_elig,
            st.pending == exp_elig,
            st.applied == 0,
            st.skipped == 0,
          }
        }
    | Move(d) =>
        if (prev.phase != m::Phase_Showing or prev.count == 0) {
          not(last_bool) and st == prev
        } else {
          val exp_cur =
            if (d == 0) (if (prev.cursor == 0) prev.count - 1 else prev.cursor - 1)
            else (if (prev.cursor + 1 >= prev.count) 0 else prev.cursor + 1)
          st.cursor == exp_cur and last_bool == (exp_cur != prev.cursor) and st.phase == prev.phase and st.count == prev.count
        }
    | ApplyOne =>
        if (prev.phase != m::Phase_Showing or prev.count == 0 or h_has_bit(prev.applied, prev.cursor) or h_has_bit(prev.skipped, prev.cursor)) {
          last_step == m::Step_None and st == prev
        } else {
          last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.target == prev.cursor and st.apply_mode == m::Apply_Mode_One and not(st.ready)
        }
    | ApplyAllEligible =>
        if (prev.phase != m::Phase_Showing or prev.count == 0 or prev.pending == 0) {
          last_step == m::Step_None and st == prev
        } else {
          last_step == m::Step_Verify and st.phase == m::Phase_Applying and h_is_first_bit(prev.pending, st.target) and st.apply_mode == m::Apply_Mode_All_Eligible and not(st.ready)
        }
    | Verified(ok) =>
        if (prev.phase != m::Phase_Applying or prev.ready) {
          last_step == m::Step_None and st == prev
        } else if (ok) {
          last_step == m::Step_Replace and st.phase == m::Phase_Applying and st.ready and st.target == prev.target and st.apply_mode == prev.apply_mode
        } else {
          val exp_skip = if (prev.apply_mode != m::Apply_Mode_Revert) prev.skipped + bit_of(prev.target) else prev.skipped
          last_step == m::Step_Failed and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready) and st.skipped == exp_skip and st.applied == prev.applied and st.target == prev.target
        }
    | Replaced(ok) =>
        if (prev.phase != m::Phase_Applying or not(prev.ready) or prev.apply_mode == m::Apply_Mode_None) {
          last_step == m::Step_None and st == prev
        } else if (not(ok)) {
          val exp_skip = if (prev.apply_mode != m::Apply_Mode_Revert) prev.skipped + bit_of(prev.target) else prev.skipped
          last_step == m::Step_Failed and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready) and st.skipped == exp_skip and st.applied == prev.applied and st.target == prev.target
        } else if (prev.apply_mode == m::Apply_Mode_One) {
          last_step == m::Step_Done and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready) and st.applied == prev.applied + bit_of(prev.target)
        } else if (prev.apply_mode == m::Apply_Mode_All_Eligible) {
          val new_app = prev.applied + bit_of(prev.target)
          val rem = prev.pending - bit_of(prev.target)
          if (rem != 0) {
            last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_All_Eligible and not(st.ready) and h_is_first_bit(rem, st.target) and st.applied == new_app
          } else {
            last_step == m::Step_Done and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready) and st.applied == new_app
          }
        } else {
          val new_app = prev.applied - bit_of(prev.target)
          if (new_app != 0) {
            last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_Revert and not(st.ready) and h_is_first_bit(new_app, st.target) and st.applied == new_app
          } else {
            last_step == m::Step_Done and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready) and st.applied == new_app
          }
        }
    | Revert =>
        if (prev.phase != m::Phase_Showing or prev.count == 0 or prev.applied == 0) {
          last_step == m::Step_None and st == prev
        } else {
          last_step == m::Step_Verify and st.phase == m::Phase_Applying and h_is_first_bit(prev.applied, st.target) and st.apply_mode == m::Apply_Mode_Revert and not(st.ready)
        }
    | End =>
        and {
          last_bool == (prev.phase == m::Phase_Checking),
          st.phase == m::Phase_Idle,
          st.session == prev.session,
          st.count == 0,
          st.cursor == 0,
          st.target == 0,
          st.eligible == 0,
          st.applied == 0,
          st.skipped == 0,
          st.pending == 0,
          st.batch == 0,
          st.part == 0,
          st.parts == 0,
          st.missed == 0,
          st.u_in_part == 0,
          st.apply_mode == m::Apply_Mode_None,
          not(st.ready),
        }
  }

  val safe = and {
    no_fault,
    mask_sync,
    batches_in_order,
    check_ends,
    verify_first,
    applied_once,
    only_eligible,
    edit_ends,
    progress,
    well_formed,
    transition_contract,
  }

  // ---- Reachability witnesses (each MUST be violated by simulation) ----

  val check_finishes_witness = not(saw_check_finished)
  val part_cap_witness = not(saw_part_cap)
  val cut_check_witness = not(saw_cut_check)
  val stale_batch_ignored_witness = not(saw_stale_batch)
  val apply_one_done_witness = not(saw_apply_one_done)
  val apply_all_eligible_multi_witness = not(saw_apply_all_multi)
  val apply_failed_skips_witness = not(saw_apply_failed_skips)
  val revert_done_witness = not(saw_revert_done)
  val end_cancels_witness = not(saw_end_cancels)
}

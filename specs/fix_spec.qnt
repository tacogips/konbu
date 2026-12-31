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

  pure def common_has_bit(mask: int, idx: int): bool = {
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

  pure def h_is_elig(e: int, c: int, idx: int): bool =
    idx >= 0 and idx < c and common_has_bit(e, idx)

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
// Phase-split & stuttering-equivalence Veil verification (soundness proof)
// ============================================================================
// core/fix has 11 transitions partitioned into two control phases that meet
// only at `Showing` (after `found`) and `Idle` (after `end` or `found(0)`):
//   - Check phase (`fix_check_spec`): begin, batch_done, cut, found, end.
//   - Apply phase (`fix_apply_spec` + `fix_reject_spec`): move, apply_one,
//     apply_all_eligible, verified, replaced, revert, end.
//
// Each verification module uses distinct sum-type names (`RejAction`, `AppAction`,
// or step latches) so Quint 0.35.0's Veil translator never collides inductive
// types across modules, and groups ghost variables into records so Lean
// elaboration stays shallow.
//
// Finite-state abstractions for exhaustive Veil reachability:
// - `fix_check_spec`:
//     * Symmetry quotient on `session`: `core/fix` only distinguishes `0`,
//       `MAX_SESSION` (wraparound to 1), and equality `arg == st.session`.
//       Rebasing non-zero, non-`MAX_SESSION` sessions to `1` preserves every
//       transition and invariant identically.
//     * `parts == MAX_PARTS (2000)`: `Begin(2000)` and `Begin(2001)` verify the
//       exact upper bound; `k = 6` starts at `part = 1999, parts = 2000, u_in_part = 31`
//       to verify the final `Next_Finished` exit at `MAX_PARTS`, while intermediate
//       part progression (`0 -> 1 -> Finished` and `u_in_part = 0..31 -> 32`) is
//       checked exhaustively for `parts in {1, 2}`.
//     * `missed`: `core/fix` only increments `missed` on `!ok` and never branches
//       on its value; `ok_flag = false` is exercised for `missed < 4` (with `k=2,5`
//       checking `3 -> 4`), verifying `st.missed == check_missed` without a
//       quadratic `batch * missed` state explosion.
// - `fix_reject_spec`:
//     * No abstraction: checks all 103 reachable states across all 11 shapes.
// - `fix_apply_spec` (`init_low`, `init_high`, `init_single`):
//     * `Move` traverses all 32 cursor positions `0..31` (checking wraparound
//       `0 <-> 31`); `ApplyOne` acts on the representative finding indices
//       `{0, 2, 16, 31}` covering all 5 bit-split levels (`16/8/4/2/1`) and both
//       eligible and non-eligible findings, avoiding `3^32` bitmask states while
//       keeping exact bitmask tracking (`common_has_bit`, no fixed-slot cap).

// Exhaustive Veil verification module for the Check phase (begin, batch_done, cut, found, end).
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

  type CheckGhost = {
    faulted: bool,
    check_results: int,
    check_missed: int,
    ended: bool,
    bad_order: bool,
    bad_ends: bool,
    bad_edit: bool,
    bad_contract: bool,
  }

  // All 7 initial states are genuinely reachable from Z:
  // k=0: fresh Idle; k=1: Idle at MAX_SESSION wrap;
  // k=2: Checking at 32-batch part cap (parts=1 -> Next_Finished);
  // k=3: Showing(count=0) after cut/finish;
  // k=4: Applying (proves check actions reject Applying);
  // k=5: Checking at 32-batch part cap (parts=2 -> Next_Publish to part=1);
  // k=6: Checking at MAX_PARTS (2000) final part cap (part=1999, u_in_part=31 -> Next_Finished).
  pure def init_fix(k: int): m::Fix =
    if (k == 0) Z
    else if (k == 1) { ...Z, session: m::MAX_SESSION }
    else if (k == 2) { ...Z, phase: m::Phase_Checking, session: 1, batch: 32, part: 0, parts: 1, missed: 3, u_in_part: 31 }
    else if (k == 3) { ...Z, phase: m::Phase_Showing, session: 1, part: 1, parts: 2, missed: 1 }
    else if (k == 4) { ...Z, phase: m::Phase_Applying, session: 1, count: 3, cursor: 0, target: 0, eligible: 5, pending: 5, part: 1, parts: 1, apply_mode: m::Apply_Mode_One, ready: false, target_eligible: true }
    else if (k == 5) { ...Z, phase: m::Phase_Checking, session: 1, batch: 32, part: 0, parts: 2, missed: 3, u_in_part: 31 }
    else { ...Z, phase: m::Phase_Checking, session: 1, batch: 64000, part: 1999, parts: 2000, missed: 0, u_in_part: 31 }

  pure def rebase_session(s: m::Fix): m::Fix =
    if (s.session == 0 or s.session == m::MAX_SESSION) s
    else { ...s, session: 1 }

  var st: m::Fix
  var g: CheckGhost

  action init = {
    nondet k = Set(0, 1, 2, 3, 4, 5, 6).oneOf()
    val z = init_fix(k)
    all {
      st' = z,
      g' = {
        faulted: false,
        check_results: if (k == 2 or k == 5) 31 else if (k == 3 or k == 4) 1 else if (k == 6) 63999 else 0,
        check_missed: if (k == 2 or k == 5) 3 else if (k == 3) 1 else 0,
        ended: (k == 0 or k == 1),
        bad_order: false,
        bad_ends: false,
        bad_edit: false,
        bad_contract: false,
      },
    }
  }

  action do_begin = {
    val s0 = rebase_session(st)
    nondet parts = Set(0, 1, 2, 2000, 2001).oneOf()
    val r = m::begin(s0, parts)
    val ns = if (r.fault) s0 else r.st
    val started = not(r.fault) and r.ret
    val c_ok =
      if (s0.phase != m::Phase_Idle or parts == 0 or parts > m::MAX_PARTS) (not(r.ret) and ns == s0)
      else (r.ret and ns.phase == m::Phase_Checking and ns.session == next_session(s0.session) and
            ns.batch == 1 and ns.part == 0 and ns.parts == parts and ns.missed == 0 and ns.u_in_part == 0 and
            ns.count == 0 and ns.cursor == 0 and ns.target == 0 and ns.eligible == 0 and ns.applied == 0 and
            ns.skipped == 0 and ns.pending == 0 and ns.apply_mode == m::Apply_Mode_None and not(ns.ready))
    all {
      st' = ns,
      g' = {
        faulted: g.faulted or r.fault,
        check_results: if (started) 0 else g.check_results,
        check_missed: if (started) 0 else g.check_missed,
        ended: if (started) false else g.ended,
        bad_order: g.bad_order,
        bad_ends: g.bad_ends,
        bad_edit: g.bad_edit,
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action do_batch_done = all {
    st.parts <= 2 or st.part >= st.parts - 1,
    {
      val s0 = rebase_session(st)
      val wrong_sess = if (s0.session > 0) s0.session - 1 else 0
      val wrong_batch = if (s0.batch > 0) s0.batch + 1 else 0
      nondet sess = Set(wrong_sess, s0.session).oneOf()
      nondet b = Set(wrong_batch, s0.batch).oneOf()
      nondet ok_flag = Set(true, false).oneOf()
      nondet last_part = Set(true, false).oneOf()
      all {
        ok_flag or s0.missed < 4,
        {
          val r = m::batch_done(s0, sess, b, ok_flag, last_part)
          val ns = if (r.fault) s0 else r.st
          val accepted = not(r.fault) and r.ret != m::Next_Ignore
          val n_res = if (accepted) g.check_results + 1 else g.check_results
          val n_miss = if (accepted and not(ok_flag)) g.check_missed + 1 else g.check_missed
          val bad_arg = s0.phase != m::Phase_Checking or sess == 0 or sess != s0.session or b == 0 or b != s0.batch
          val ord_ok =
            if (bad_arg) (r.ret == m::Next_Ignore and ns == s0)
            else if (r.ret == m::Next_Publish) (ns.phase == m::Phase_Checking and ns.batch == s0.batch + 1 and ns.session == s0.session)
            else (r.ret == m::Next_Finished and ns.phase == m::Phase_Showing and ns.batch == 0)
          val ends_ok =
            (s0.phase == m::Phase_Checking and n_res == m::MAX_BATCHES_PER_PART * s0.parts) implies
              (ns.phase == m::Phase_Showing and ns.batch == 0)
          val edit_ok = g.ended implies (r.ret == m::Next_Ignore)
          val exp_missed = if (ok_flag) s0.missed else s0.missed + 1
          val part_done = last_part or (s0.u_in_part + 1 >= m::MAX_BATCHES_PER_PART)
          val exp_part = if (part_done) s0.part + 1 else s0.part
          val exp_in_part = if (part_done) 0 else s0.u_in_part + 1
          val all_done = part_done and exp_part >= s0.parts
          val c_ok =
            if (bad_arg) (r.ret == m::Next_Ignore and ns == s0)
            else (ns.missed == exp_missed and ns.part == exp_part and ns.u_in_part == exp_in_part and
                  ns.parts == s0.parts and ns.session == s0.session and
                  (if (all_done) (r.ret == m::Next_Finished and ns.phase == m::Phase_Showing and ns.batch == 0)
                   else (r.ret == m::Next_Publish and ns.phase == m::Phase_Checking and ns.batch == s0.batch + 1)))
          all {
            st' = ns,
            g' = {
              faulted: g.faulted or r.fault,
              check_results: n_res,
              check_missed: n_miss,
              ended: g.ended,
              bad_order: g.bad_order or not(ord_ok),
              bad_ends: g.bad_ends or not(ends_ok),
              bad_edit: g.bad_edit or not(edit_ok),
              bad_contract: g.bad_contract or not(c_ok),
            },
          }
        }
      }
    }
  }

  action do_cut = {
    val s0 = rebase_session(st)
    val r = m::cut(s0)
    val ns = if (r.fault) s0 else r.st
    val ends_ok = (s0.phase == m::Phase_Checking) implies (ns.phase == m::Phase_Showing and ns.batch == 0)
    val c_ok =
      if (s0.phase != m::Phase_Checking) (not(r.ret) and ns == s0)
      else (r.ret and ns.phase == m::Phase_Showing and ns.batch == 0 and ns.part == s0.part and ns.parts == s0.parts and ns.missed == s0.missed)
    all {
      st' = ns,
      g' = { ...g, faulted: g.faulted or r.fault, bad_ends: g.bad_ends or not(ends_ok), bad_contract: g.bad_contract or not(c_ok) },
    }
  }

  action do_found = {
    val s0 = rebase_session(st)
    nondet c = Set(0, 3, 28, 32, 33).oneOf()
    nondet elig = Set(0, 5, 2147549461).oneOf()
    val r = m::found(s0, c, elig)
    val ns = if (r.fault) s0 else r.st
    val accepted = not(r.fault) and r.ret
    val exp_elig = h_elig_mask(elig, c)
    val c_ok =
      if (s0.phase != m::Phase_Showing or s0.count != 0 or c > m::MAX_FINDINGS) (not(r.ret) and ns == s0)
      else if (c == 0) (r.ret and ns.phase == m::Phase_Idle and ns.count == 0)
      else (r.ret and ns.phase == m::Phase_Showing and ns.count == c and ns.cursor == 0 and
            ns.target == 0 and ns.eligible == exp_elig and ns.pending == exp_elig and ns.applied == 0 and ns.skipped == 0)
    all {
      st' = ns,
      g' = {
        ...g, faulted: g.faulted or r.fault,
        ended: if (accepted and c == 0) true else g.ended,
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action do_end = {
    val s0 = rebase_session(st)
    val r = m::end(s0)
    val ns = if (r.fault) s0 else r.st
    val ends_ok = ns.phase == m::Phase_Idle and ns.batch == 0
    val c_ok =
      r.ret == (s0.phase == m::Phase_Checking) and ns.phase == m::Phase_Idle and ns.session == s0.session and
      ns.count == 0 and ns.cursor == 0 and ns.target == 0 and ns.eligible == 0 and ns.applied == 0 and
      ns.skipped == 0 and ns.pending == 0 and ns.batch == 0 and ns.part == 0 and ns.parts == 0 and
      ns.missed == 0 and ns.u_in_part == 0 and ns.apply_mode == m::Apply_Mode_None and not(ns.ready)
    all {
      st' = ns,
      g' = {
        faulted: g.faulted or r.fault,
        check_results: 0, check_missed: 0, ended: true,
        bad_order: g.bad_order,
        bad_ends: g.bad_ends or not(ends_ok),
        bad_edit: g.bad_edit,
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action step = any { do_begin, do_batch_done, do_cut, do_found, do_end }

  val no_fault = not(g.faulted)

  val batches_in_order =
    not(g.bad_order) and
    (st.phase != m::Phase_Checking implies st.batch == 0) and
    (st.phase == m::Phase_Checking implies (st.batch >= 1 and st.session >= 1))

  val check_ends =
    not(g.bad_ends) and
    (st.phase == m::Phase_Checking implies (
      st.parts >= 1 and st.parts <= m::MAX_PARTS and st.part < st.parts and
      st.u_in_part < m::MAX_BATCHES_PER_PART and g.check_results < m::MAX_BATCHES_PER_PART * st.parts and
      st.batch == g.check_results + 1
    )) and
    (st.parts > 0 implies g.check_results <= m::MAX_BATCHES_PER_PART * st.parts) and
    (st.missed == g.check_missed)

  val edit_ends =
    not(g.bad_edit) and
    (g.ended implies (st.phase == m::Phase_Idle and st.count == 0 and st.batch == 0 and not(st.ready) and st.apply_mode == m::Apply_Mode_None))

  val well_formed =
    st.count <= m::MAX_FINDINGS and
    (st.count > 0 implies st.cursor < st.count) and
    (st.count == 0 implies st.cursor == 0) and
    ((st.phase == m::Phase_Idle or st.phase == m::Phase_Checking) implies
      (st.count == 0 and st.eligible == 0 and st.applied == 0 and st.skipped == 0 and st.pending == 0))

  val transition_contract = not(g.bad_contract)

  val safe = and {
    no_fault,
    batches_in_order,
    check_ends,
    edit_ends,
    well_formed,
    transition_contract,
  }
}

// Exhaustive Veil verification module for the exact Reject(f) complement of all 6
// apply-phase transitions (plus unconditional `end`) across every reachable
// phase and `ready` shape. Proves out-of-order rejection (`verify_first`,
// `edit_ends`, cross-phase no-ops) and exact stuttering (`st' == st`).
module fix_reject_spec {
  import fix as m from "./extracted/fix"
  import fix_common.*

  type RejAction =
    | RInit(int)
    | RMove(int)
    | RApplyOne
    | RApplyAllEligible
    | RVerified(bool)
    | RReplaced(bool)
    | RRevert
    | REnd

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
  var last: RejAction
  var faulted: bool
  var last_bool: bool
  var last_step: m::Step
  var ended: bool
  var prev_ended: bool

  action init = {
    nondet k = Set(0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10).oneOf()
    val z = init_fix(k)
    all {
      st' = z, prev' = z, last' = RInit(k),
      faulted' = false, last_bool' = false, last_step' = m::Step_None,
      ended' = (k == 0), prev_ended' = (k == 0),
    }
  }

  action do_move_rej = all {
    st.phase != m::Phase_Showing or st.count <= 1,
    {
      nondet d = Set(0, 1).oneOf()
      val r = m::move(st, dir_of(d))
      val bad = r.fault or r.st != st or r.ret
      all {
        st' = st, prev' = st, last' = RMove(d),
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
        st' = st, prev' = st, last' = RApplyOne,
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
        st' = st, prev' = st, last' = RApplyAllEligible,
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
        st' = st, prev' = st, last' = RRevert,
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
        st' = st, prev' = st, last' = RVerified(ok_flag),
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
        st' = st, prev' = st, last' = RReplaced(ok_flag),
        faulted' = bad, last_bool' = false, last_step' = r.ret,
        prev_ended' = ended, ended' = ended,
      }
    }
  }

  action do_end = {
    val r = m::end(st)
    all {
      st' = if (r.fault) st else r.st, prev' = st, last' = REnd,
      faulted' = r.fault, last_bool' = r.ret, last_step' = m::Step_None,
      prev_ended' = ended, ended' = true,
    }
  }

  action step = any {
    do_move_rej, do_apply_one_rej, do_apply_all_rej, do_revert_rej,
    do_verified_rej, do_replaced_rej, do_end,
  }

  val safe = and {
    not(faulted),
    ended implies (st.phase == m::Phase_Idle and st.count == 0 and st.batch == 0 and not(st.ready) and st.apply_mode == m::Apply_Mode_None),
    (prev_ended and match last { | RInit(_) => false | _ => true }) implies (last_step == m::Step_None and not(last_bool)),
    match last {
      | RInit(_) => true
      | RMove(_) => not(last_bool) and st == prev
      | RApplyOne => last_step == m::Step_None and st == prev
      | RApplyAllEligible => last_step == m::Step_None and st == prev
      | RRevert => last_step == m::Step_None and st == prev
      | RVerified(_) => last_step == m::Step_None and st == prev
      | RReplaced(_) => last_step == m::Step_None and st == prev
      | REnd => (last_bool == (prev.phase == m::Phase_Checking) and st.phase == m::Phase_Idle and st.session == prev.session and st.count == 0 and st.eligible == 0 and st.applied == 0 and st.skipped == 0 and st.pending == 0 and st.batch == 0 and not(st.ready) and st.apply_mode == m::Apply_Mode_None)
    },
  }
}

// Exhaustive Veil verification module for the Active(f) Apply/Revert phase (move,
// apply_one, apply_all_eligible, verified, replaced, revert, plus unconditional end).
module fix_apply_spec {
  import fix as m from "./extracted/fix"
  import fix_common.*

  type AppAction =
    | AInit(int)
    | AMove(int)
    | AApplyOne
    | AApplyAllEligible
    | AVerified(bool)
    | AReplaced(bool)
    | ARevert
    | AEnd

  type AppObs = {
    faulted: bool,
    last_bool: bool,
    last_step: m::Step,
    verified_target: int,
    has_verified_target: bool,
    ended: bool,
    prev_ended: bool,
  }

  type AppGhost = {
    elig_pat: int,
    applied: int,
    skipped: int,
    pending: int,
    pending_cnt: int,
    applied_cnt: int,
    prev_measure: int,
    bad_mask_op: bool,
  }

  pure def init_fix(k: int): m::Fix =
    if (k == 0) { ...Z, phase: m::Phase_Showing, session: 1, count: 32, cursor: 0, eligible: 2147549184, pending: 2147549184, part: 1, parts: 1 }
    else if (k == 1) { ...Z, phase: m::Phase_Showing, session: 1, count: 32, cursor: 31, eligible: 65540, applied: 2147483652, skipped: 65536, pending: 0, part: 1, parts: 1 }
    else { ...Z, phase: m::Phase_Showing, session: 1, count: 32, cursor: 0, eligible: 65540, applied: 2147483648, skipped: 65536, pending: 4, part: 1, parts: 1 }

  pure def is_rep_cursor(c: int): bool = c == 0 or c == 2 or c == 16 or c == 31

  var st: m::Fix
  var prev: m::Fix
  var last: AppAction
  var obs: AppObs
  var g: AppGhost

  action init_k(k: int): bool = {
    val z = init_fix(k)
    all {
      st' = z,
      prev' = z,
      last' = AInit(k),
      obs' = {
        faulted: false, last_bool: false, last_step: m::Step_None,
        verified_target: 0, has_verified_target: false, ended: false, prev_ended: false,
      },
      g' = {
        elig_pat: if (k == 0) 2147549184 else 65540,
        applied: if (k == 1) 2147483652 else if (k == 2) 2147483648 else 0,
        skipped: if (k == 0) 0 else 65536,
        pending: if (k == 0) 2147549184 else if (k == 2) 4 else 0,
        pending_cnt: if (k == 0) 2 else if (k == 2) 1 else 0,
        applied_cnt: if (k == 1) 2 else if (k == 2) 1 else 0,
        prev_measure: 0,
        bad_mask_op: false,
      },
    }
  }

  action init_low = init_k(0)
  action init_high = init_k(1)
  action init_single = init_k(2)
  action init = { nondet k = Set(0, 1, 2).oneOf() init_k(k) }

  action do_move = all {
    st.phase == m::Phase_Showing and st.count > 1,
    {
      nondet d = Set(0, 1).oneOf()
      val r = m::move(st, dir_of(d))
      all {
        st' = if (r.fault) st else r.st,
        prev' = st,
        last' = AMove(d),
        obs' = { ...obs, faulted: r.fault, last_bool: r.ret, last_step: m::Step_None, prev_ended: obs.ended },
        g' = { ...g, prev_measure: 0, bad_mask_op: false },
      }
    }
  }

  action do_apply_one = all {
    st.phase == m::Phase_Showing and st.count > 0 and is_rep_cursor(st.cursor),
    {
      val r = m::apply_one(st)
      val started = not(r.fault) and r.ret == m::Step_Verify
      val blocked = common_has_bit(g.applied, st.cursor) or common_has_bit(g.skipped, st.cursor)
      val bad = not(r.fault) and (started != not(blocked))
      all {
        st' = if (r.fault) st else r.st,
        prev' = st,
        last' = AApplyOne,
        obs' = {
          ...obs,
          faulted: r.fault, last_bool: false, last_step: r.ret,
          verified_target: if (started) 0 else obs.verified_target,
          has_verified_target: if (started) false else obs.has_verified_target,
          prev_ended: obs.ended,
        },
        g' = { ...g, prev_measure: 0, bad_mask_op: bad },
      }
    }
  }

  action do_apply_all_eligible = all {
    st.phase == m::Phase_Showing and st.count > 0 and st.pending != 0,
    {
      val r = m::apply_all_eligible(st)
      val started = not(r.fault) and r.ret == m::Step_Verify
      val bad = started and (
        not(h_is_elig(g.elig_pat, st.count, r.st.target)) or
        common_has_bit(g.applied, r.st.target) or
        common_has_bit(g.skipped, r.st.target)
      )
      all {
        st' = if (r.fault) st else r.st,
        prev' = st,
        last' = AApplyAllEligible,
        obs' = {
          ...obs,
          faulted: r.fault, last_bool: false, last_step: r.ret,
          verified_target: if (started) 0 else obs.verified_target,
          has_verified_target: if (started) false else obs.has_verified_target,
          prev_ended: obs.ended,
        },
        g' = { ...g, prev_measure: 0, bad_mask_op: bad },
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
      val was_elig = skip_it and h_is_elig(g.elig_pat, st.count, st.target)
      val bad = skip_it and (common_has_bit(g.applied, st.target) or common_has_bit(g.skipped, st.target))
      all {
        st' = if (r.fault) st else r.st,
        prev' = st,
        last' = AVerified(ok_flag),
        obs' = {
          ...obs,
          faulted: r.fault, last_bool: false, last_step: r.ret,
          verified_target: if (passed) st.target else if (failed) 0 else obs.verified_target,
          has_verified_target: if (passed) true else if (failed) false else obs.has_verified_target,
          prev_ended: obs.ended,
        },
        g' = {
          ...g,
          skipped: if (skip_it) g.skipped + tbit else g.skipped,
          pending: if (was_elig) g.pending - tbit else g.pending,
          pending_cnt: if (was_elig) g.pending_cnt - 1 else g.pending_cnt,
          prev_measure: apply_measure(st, g.pending_cnt, g.applied_cnt),
          bad_mask_op: bad,
        },
      }
    }
  }

  pure def replaced_ghost(s: m::Fix, gg: AppGhost, r: { st: m::Fix, ret: m::Step, fault: bool }): AppGhost = {
    val no_f = not(r.fault)
    val did_act = no_f and r.ret != m::Step_None
    val did_fail = did_act and r.ret == m::Step_Failed
    val did_ok = did_act and not(did_fail)
    val skip_it = did_fail and s.apply_mode != m::Apply_Mode_Revert
    val add_app = did_ok and s.apply_mode != m::Apply_Mode_Revert
    val rem_app = did_ok and s.apply_mode == m::Apply_Mode_Revert
    val tbit = if (did_act) bit_of(s.target) else 0
    val is_el = h_is_elig(gg.elig_pat, s.count, s.target)
    val dec_pend = (skip_it or add_app) and is_el
    val inc_pend = rem_app and is_el
    val next_app = if (add_app) gg.applied + tbit else if (rem_app) gg.applied - tbit else gg.applied
    val next_skip = if (skip_it) gg.skipped + tbit else gg.skipped
    val bad =
      ((skip_it or add_app) and (common_has_bit(gg.applied, s.target) or common_has_bit(gg.skipped, s.target))) or
      (add_app and s.apply_mode == m::Apply_Mode_All_Eligible and not(is_el)) or
      (rem_app and (not(common_has_bit(gg.applied, s.target)) or common_has_bit(gg.skipped, s.target))) or
      (did_ok and s.apply_mode == m::Apply_Mode_All_Eligible and r.ret == m::Step_Verify and (not(h_is_elig(gg.elig_pat, s.count, r.st.target)) or common_has_bit(next_app, r.st.target) or common_has_bit(next_skip, r.st.target))) or
      (did_ok and s.apply_mode == m::Apply_Mode_Revert and r.ret == m::Step_Verify and (not(common_has_bit(next_app, r.st.target)) or common_has_bit(next_skip, r.st.target)))
    {
      elig_pat: gg.elig_pat,
      applied: next_app,
      skipped: next_skip,
      pending: if (dec_pend) gg.pending - tbit else if (inc_pend) gg.pending + tbit else gg.pending,
      pending_cnt: if (dec_pend) gg.pending_cnt - 1 else if (inc_pend) gg.pending_cnt + 1 else gg.pending_cnt,
      applied_cnt: if (add_app) gg.applied_cnt + 1 else if (rem_app) gg.applied_cnt - 1 else gg.applied_cnt,
      prev_measure: apply_measure(s, gg.pending_cnt, gg.applied_cnt),
      bad_mask_op: bad,
    }
  }

  action do_replaced = all {
    st.phase == m::Phase_Applying and st.ready,
    {
      nondet ok_flag = Set(true, false).oneOf()
      val r = m::replaced(st, ok_flag)
      val did_act = not(r.fault) and r.ret != m::Step_None
      all {
        st' = if (r.fault) st else r.st,
        prev' = st,
        last' = AReplaced(ok_flag),
        obs' = {
          ...obs,
          faulted: r.fault, last_bool: false, last_step: r.ret,
          verified_target: if (did_act) 0 else obs.verified_target,
          has_verified_target: if (did_act) false else obs.has_verified_target,
          prev_ended: obs.ended,
        },
        g' = replaced_ghost(st, g, r),
      }
    }
  }

  action do_revert = all {
    st.phase == m::Phase_Showing and st.count > 0 and st.applied != 0,
    {
      val r = m::revert(st)
      val started = not(r.fault) and r.ret == m::Step_Verify
      val bad = started and (not(common_has_bit(g.applied, r.st.target)) or common_has_bit(g.skipped, r.st.target))
      all {
        st' = if (r.fault) st else r.st,
        prev' = st,
        last' = ARevert,
        obs' = {
          ...obs,
          faulted: r.fault, last_bool: false, last_step: r.ret,
          verified_target: if (started) 0 else obs.verified_target,
          has_verified_target: if (started) false else obs.has_verified_target,
          prev_ended: obs.ended,
        },
        g' = { ...g, prev_measure: 0, bad_mask_op: bad },
      }
    }
  }

  action do_end = {
    val r = m::end(st)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = AEnd,
      obs' = {
        faulted: r.fault, last_bool: r.ret, last_step: m::Step_None,
        verified_target: 0, has_verified_target: false, prev_ended: obs.ended, ended: true,
      },
      g' = {
        elig_pat: 0, applied: 0, skipped: 0, pending: 0,
        pending_cnt: 0, applied_cnt: 0, prev_measure: 0, bad_mask_op: false,
      },
    }
  }

  action step = any { do_move, do_apply_one, do_apply_all_eligible, do_verified, do_replaced, do_revert, do_end }

  val inv_masks = and {
    not(obs.faulted),
    not(g.bad_mask_op),
    st.eligible == g.elig_pat and st.applied == g.applied and st.skipped == g.skipped and st.pending == g.pending,
    g.pending_cnt >= 0 and g.applied_cnt >= 0 and (g.pending == 0) == (g.pending_cnt == 0) and (g.applied == 0) == (g.applied_cnt == 0),
    st.phase == m::Phase_Applying implies (st.target_eligible == h_is_elig(g.elig_pat, st.count, st.target)),
    st.phase != m::Phase_Applying implies not(st.target_eligible),
  }

  val inv_state = and {
    st.ready implies (st.phase == m::Phase_Applying and obs.has_verified_target and obs.verified_target == st.target),
    not(st.ready) implies not(obs.has_verified_target),
    obs.last_step == m::Step_Replace implies match last { | AVerified(ok) => ok and prev.phase == m::Phase_Applying and not(prev.ready) | _ => false },
    (st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_All_Eligible) implies (st.target < st.count and h_is_elig(g.elig_pat, st.count, st.target)),
    obs.ended implies (st.phase == m::Phase_Idle and st.count == 0 and st.batch == 0 and not(st.ready) and st.apply_mode == m::Apply_Mode_None),
    (obs.prev_ended and match last { | AInit(_) => false | _ => true }) implies (obs.last_step == m::Step_None),
    st.phase != m::Phase_Applying implies (st.apply_mode == m::Apply_Mode_None and not(st.ready)),
    st.phase == m::Phase_Applying implies (st.apply_mode != m::Apply_Mode_None and st.count > 0 and st.target < st.count and apply_measure(st, g.pending_cnt, g.applied_cnt) > 0),
    (prev.phase == m::Phase_Applying and st.phase != m::Phase_Applying) implies (st.phase == m::Phase_Showing or st.phase == m::Phase_Idle),
  }

  val inv_contract = match last {
    | AInit(_) => true
    | AMove(d) => (st.cursor == (if (d == 0) (if (prev.cursor == 0) prev.count - 1 else prev.cursor - 1) else (if (prev.cursor + 1 >= prev.count) 0 else prev.cursor + 1)) and obs.last_bool == (st.cursor != prev.cursor) and st.phase == prev.phase and st.count == prev.count)
    | AApplyOne => obs.last_step != m::Step_Replace and (if (obs.last_step == m::Step_None) (st == prev) else (obs.last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.target == prev.cursor and st.apply_mode == m::Apply_Mode_One and not(st.ready)))
    | AApplyAllEligible => if (prev.pending == 0) (obs.last_step == m::Step_None and st == prev) else (obs.last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_All_Eligible and not(st.ready))
    | AVerified(ok) => if (ok) (obs.last_step == m::Step_Replace and st.phase == m::Phase_Applying and st.ready and st.target == prev.target and st.apply_mode == prev.apply_mode and apply_measure(st, g.pending_cnt, g.applied_cnt) < g.prev_measure) else (obs.last_step == m::Step_Failed and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready) and st.applied == prev.applied and st.target == prev.target)
    | AReplaced(ok) =>
        if (not(ok)) {
          obs.last_step == m::Step_Failed and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready) and st.applied == prev.applied and st.target == prev.target
        } else if (prev.apply_mode == m::Apply_Mode_One) {
          obs.last_step == m::Step_Done and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready)
        } else if (prev.apply_mode == m::Apply_Mode_All_Eligible) {
          if (g.pending != 0) (obs.last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_All_Eligible and not(st.ready) and apply_measure(st, g.pending_cnt, g.applied_cnt) < g.prev_measure)
          else (obs.last_step == m::Step_Done and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready))
        } else {
          if (g.applied != 0) (obs.last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_Revert and not(st.ready) and apply_measure(st, g.pending_cnt, g.applied_cnt) < g.prev_measure)
          else (obs.last_step == m::Step_Done and st.phase == m::Phase_Showing and st.apply_mode == m::Apply_Mode_None and not(st.ready))
        }
    | ARevert => if (prev.applied == 0) (obs.last_step == m::Step_None and st == prev) else (obs.last_step == m::Step_Verify and st.phase == m::Phase_Applying and st.apply_mode == m::Apply_Mode_Revert and not(st.ready))
    | AEnd => (not(obs.last_bool) and st.phase == m::Phase_Idle and st.session == prev.session and st.count == 0 and st.eligible == 0 and st.applied == 0 and st.skipped == 0 and st.pending == 0 and st.batch == 0 and not(st.ready) and st.apply_mode == m::Apply_Mode_None)
  }

  val safe = and { inv_masks, inv_state, inv_contract }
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

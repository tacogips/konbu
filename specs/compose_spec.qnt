module compose_spec {
  import compose as m from "./extracted/compose"

  type Action =
    | Init(int)
    | TypeKana(int)
    | Erase
    | Enter
    | Space
    | Choose
    | Escape
    | Finish
    | Settle(int)
    | Trim(int)
    | CommitDone(m::Commit_Result)
    | Scores({ gen: int, ok: bool, again: bool })
    | AddGenerated({ gen: int, count: int })
    | PendingEdit
    | UndoBegin
    | UndoDone(bool)
    | SetSecure(bool)
    | SetLive(bool)
    | CancelUndo
    | AbortMark
    | ReplaceLast

  pure val EMPTY_EFF: m::Effect = {
    insert: 0,
    keep: 0,
    convert: false,
    request: false,
    second: false,
    apply: false,
    accepted: false,
    cancel: false,
    close_list: false,
    pass: false,
    show_raw: false,
  }

  pure val Z: m::Compose = {
    mode: m::Mode_Empty,
    live: true,
    secure: false,
    reading: 0,
    settled: 0,
    gen: 0,
    refined: 0,
    held: false,
    has_result: false,
    escaped: false,
    undo: 0,
    undoing: false,
    pending_insert: 0,
    pending_undo: false,
    gen_cands: 0,
  }

  pure def init_compose(k: int): m::Compose =
    if (k == 0) Z
    else if (k == 1) { ...Z, live: false }
    else if (k == 2) { ...Z, mode: m::Mode_Edit, live: false, reading: 3, gen: m::MAX_GEN, held: true, has_result: true }
    else if (k == 3) { ...Z, mode: m::Mode_Edit, reading: 5, settled: 5, gen: m::MAX_GEN }
    else if (k == 4) { ...Z, undo: 2, gen: m::MAX_GEN }
    else { ...Z, mode: m::Mode_Convert, live: false, reading: 3, gen: 1, held: true, has_result: true }

  pure def next_gen(g: int): int =
    if (g == m::MAX_GEN) 1 else g + 1

  var st: m::Compose
  var prev: m::Compose
  var last: Action
  var last_eff: m::Effect
  var faulted: bool
  var steps: int

  // Independent harness counters and ghost state (design 7.1)
  var typed: int
  var erased: int
  var inserted: int
  var unknown_inserted: int
  var restored: int
  var applied_this_gen: bool
  var prev_applied_this_gen: bool
  var undo_available: bool
  var pending_enter: bool
  var pending_failed_once: bool
  var pending_from_choose: bool

  // Provenance ghost state for reachability witnesses (LE10)
  var normal_start: bool
  var req_issued_gen: int
  var space_converted_gen: int
  var round2_requested_gen: int

  // Reachability witness flags
  var saw_restored_commit: bool
  var saw_stale_ignored: bool
  var saw_trim_commit: bool
  var saw_choice: bool
  var saw_round2_fail_applied: bool
  var saw_classic_before_space: bool
  var saw_classic_after_space: bool
  var saw_commit_failed_then_confirmed: bool
  var saw_commit_unknown: bool
  var saw_pending_invalidated_held: bool
  var saw_classic_show_raw: bool
  var saw_cancel_undo: bool
  var saw_abort_mark: bool
  var saw_generated_joined: bool
  var saw_generated_frozen_in_choose: bool
  var saw_replace_last: bool
  var saw_choose_enter_commit: bool
  var saw_choose_enter_failed: bool
  var saw_choose_enter_unknown: bool

  action init_k(k: int): bool = {
    val z = init_compose(k)
    val init_typed = if (k == 2 or k == 5) 3 else if (k == 3) 5 else if (k == 4) 2 else 0
    val init_inserted = if (k == 4) 2 else 0
    all {
      st' = z,
      prev' = z,
      last' = Init(k),
      last_eff' = EMPTY_EFF,
      faulted' = false,
      steps' = 0,
      typed' = init_typed,
      erased' = 0,
      inserted' = init_inserted,
      unknown_inserted' = 0,
      restored' = 0,
      applied_this_gen' = false,
      prev_applied_this_gen' = false,
      undo_available' = (k == 4),
      pending_enter' = false,
      pending_failed_once' = false,
      pending_from_choose' = false,
      normal_start' = (k == 0 or k == 1),
      req_issued_gen' = 0,
      space_converted_gen' = 0,
      round2_requested_gen' = 0,
      saw_restored_commit' = false,
      saw_stale_ignored' = false,
      saw_trim_commit' = false,
      saw_choice' = false,
      saw_round2_fail_applied' = false,
      saw_classic_before_space' = false,
      saw_classic_after_space' = false,
      saw_commit_failed_then_confirmed' = false,
      saw_commit_unknown' = false,
      saw_pending_invalidated_held' = false,
      saw_classic_show_raw' = false,
      saw_cancel_undo' = false,
      saw_abort_mark' = false,
      saw_generated_joined' = false,
      saw_generated_frozen_in_choose' = false,
      saw_replace_last' = false,
      saw_choose_enter_commit' = false,
      saw_choose_enter_failed' = false,
      saw_choose_enter_unknown' = false,
    }
  }

  action init = {
    nondet k = Set(0, 1, 2, 3, 4, 5).oneOf()
    init_k(k)
  }


  action apply_type_kana(n: int): bool = {
    val r = m::type_kana(st, n)
    val ok = not(r.fault)
    val commit_first = st.mode == m::Mode_Convert or st.mode == m::Mode_Choose or (n <= m::MAX_READING and n > m::MAX_READING - st.reading)
    val accepted = ok and not(st.secure) and n > 0 and n <= m::MAX_READING and not(commit_first and st.pending_insert > 0)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = TypeKana(n),
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = if (accepted) typed + n else typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = if (accepted) false else applied_this_gen,
      undo_available' = if (accepted) false else undo_available,
      pending_enter' = if (accepted) false else pending_enter,
      pending_failed_once' = if (accepted and r.ret.insert > 0) false else pending_failed_once,
      pending_from_choose' = if (accepted and r.ret.insert > 0) false else pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and r.ret.request) r.st.gen else if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_type_kana = {
    nondet n = Set(0, 1, 2, 20, 65).oneOf()
    apply_type_kana(n)
  }

  action do_erase = {
    val r = m::erase(st)
    val ok = not(r.fault)
    val did_erase = ok and not(st.secure) and st.mode != m::Mode_Empty
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Erase,
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = if (did_erase) erased + 1 else erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = if (did_erase) false else applied_this_gen,
      undo_available' = if (did_erase) false else undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_enter = {
    val r = m::enter(st)
    val ok = not(r.fault)
    val staged = ok and not(st.secure) and st.mode != m::Mode_Empty and st.pending_insert == 0
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Enter,
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = if (staged) false else undo_available,
      pending_enter' = if (staged) true else pending_enter,
      pending_failed_once' = if (staged) false else pending_failed_once,
      pending_from_choose' = if (staged) (st.mode == m::Mode_Choose) else pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_space = {
    val r = m::space(st)
    val ok = not(r.fault)
    val classic_pre = normal_start and ok and not(st.secure) and st.mode == m::Mode_Edit and not(st.live) and st.gen != 0 and req_issued_gen == st.gen and r.ret.apply and st.refined == st.gen and st.has_result
    val space_awaiting_result = ok and not(st.secure) and st.mode == m::Mode_Edit and not(st.live) and r.st.mode == m::Mode_Convert and not(r.ret.apply) and st.gen != 0 and req_issued_gen == st.gen
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Space,
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = (applied_this_gen or (ok and r.ret.apply)),
      undo_available' = undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (space_awaiting_result) r.st.gen else if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = (saw_classic_before_space or classic_pre),
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_choose = {
    val r = m::choose(st)
    val ok = not(r.fault)
    val did_choose = ok and not(st.secure) and st.mode == m::Mode_Choose
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Choose,
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = (saw_choice or did_choose),
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_escape = {
    val r = m::escape(st)
    val ok = not(r.fault)
    val cleared = ok and not(st.secure) and st.mode == m::Mode_Edit and (not(st.live) or st.escaped)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Escape,
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = if (cleared) erased + st.reading else erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = if (cleared) false else undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_finish = {
    val r = m::finish(st)
    val ok = not(r.fault)
    val staged = ok and not(st.secure) and st.mode != m::Mode_Empty and st.pending_insert == 0
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Finish,
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = false,
      pending_enter' = false,
      pending_failed_once' = if (staged) false else pending_failed_once,
      pending_from_choose' = if (staged) false else pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_settle = {
    nondet b = Set(0, 1, 2, st.settled + 1, st.reading, st.reading + 1).oneOf()
    val r = m::settle(st, b)
    val ok = not(r.fault)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Settle(b),
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_trim = {
    nondet b = Set(0, 1, st.reading, st.reading + 1).oneOf()
    val r = m::trim(st, b)
    val ok = not(r.fault)
    val trimmed = ok and not(st.secure) and st.mode == m::Mode_Edit and st.pending_insert == 0 and b > 0 and b <= st.reading
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Trim(b),
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = if (trimmed) false else applied_this_gen,
      undo_available' = if (trimmed) false else undo_available,
      pending_enter' = if (trimmed) false else pending_enter,
      pending_failed_once' = if (trimmed) false else pending_failed_once,
      pending_from_choose' = if (trimmed) false else pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and r.ret.request) r.st.gen else if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = (saw_trim_commit or trimmed),
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action apply_commit_done(status: m::Commit_Result): bool = {
    val r = m::commit_done(st, status)
    val ok = not(r.fault)
    val active = ok and not(st.secure) and st.pending_insert > 0
    val confirmed = active and status == m::Commit_Result_Confirmed
    val failed = active and status == m::Commit_Result_Failed
    val unknown = active and status == m::Commit_Result_Unknown
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = CommitDone(status),
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = if (confirmed) inserted + st.pending_insert else inserted,
      unknown_inserted' = if (unknown) unknown_inserted + st.pending_insert else unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = if (confirmed) pending_enter else if (unknown) false else undo_available,
      pending_enter' = if (confirmed or unknown) false else pending_enter,
      pending_failed_once' = if (confirmed or unknown) false else if (failed) true else pending_failed_once,
      pending_from_choose' = if (confirmed or unknown) false else pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = (saw_commit_failed_then_confirmed or (confirmed and pending_failed_once)),
      saw_commit_unknown' = (saw_commit_unknown or unknown),
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = (saw_choose_enter_commit or (confirmed and pending_from_choose)),
      saw_choose_enter_failed' = (saw_choose_enter_failed or (failed and pending_from_choose)),
      saw_choose_enter_unknown' = (saw_choose_enter_unknown or (unknown and pending_from_choose)),
    }
  }

  action do_commit_done = {
    nondet status = Set(m::Commit_Result_Confirmed, m::Commit_Result_Failed, m::Commit_Result_Unknown).oneOf()
    apply_commit_done(status)
  }

  action apply_scores(g: int, ok_flag: bool, again_flag: bool): bool = {
    val r = m::scores(st, g, ok_flag, again_flag)
    val no_f = not(r.fault)
    val was_stale = no_f and not(st.secure) and st.mode != m::Mode_Empty and st.mode != m::Mode_Choose and g != st.gen
    val r2_fail_applied = normal_start and no_f and st.held and not(ok_flag) and g == st.gen and g != 0 and req_issued_gen == g and round2_requested_gen == g and st.refined != st.gen and r.ret.apply
    val classic_post = normal_start and no_f and not(st.live) and st.mode == m::Mode_Convert and g == st.gen and g != 0 and req_issued_gen == g and space_converted_gen == g and r.ret.apply
    val started_round2 = no_f and g == st.gen and g != 0 and req_issued_gen == g and r.ret.second and r.st.held
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Scores({ gen: g, ok: ok_flag, again: again_flag }),
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = (applied_this_gen or (no_f and r.ret.apply)),
      undo_available' = undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (no_f and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (no_f and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen or r.st.refined == r.st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (started_round2) r.st.gen else if (no_f and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = (saw_stale_ignored or was_stale),
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = (saw_round2_fail_applied or r2_fail_applied),
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = (saw_classic_after_space or classic_post),
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_pending_edit = {
    val r = m::pending_edit(st)
    val ok = not(r.fault)
    val active = ok and not(st.secure) and st.mode != m::Mode_Empty
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = PendingEdit,
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = if (active) false else applied_this_gen,
      undo_available' = undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = (saw_pending_invalidated_held or (active and st.held)),
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_scores = {
    val stale_gen = if (st.gen > 0) st.gen - 1 else 0
    nondet g = Set(0, stale_gen, st.gen).oneOf()
    nondet ok_flag = Set(true, false).oneOf()
    nondet again_flag = Set(true, false).oneOf()
    apply_scores(g, ok_flag, again_flag)
  }

  action apply_add_generated(g: int, c: int): bool = {
    val r = m::add_generated(st, g, c)
    val no_f = not(r.fault)
    val joined = normal_start and no_f and r.ret.accepted and r.st.gen_cands > 0
    val frozen_rej = no_f and not(st.secure) and st.mode == m::Mode_Choose and g == st.gen and g != 0 and c > 0 and c <= m::MAX_GEN_CANDS and not(r.ret.accepted)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = AddGenerated({ gen: g, count: c }),
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = req_issued_gen,
      space_converted_gen' = space_converted_gen,
      round2_requested_gen' = round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = (saw_stale_ignored or (no_f and not(st.secure) and st.mode != m::Mode_Empty and st.mode != m::Mode_Choose and g != st.gen)),
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = (saw_generated_joined or joined),
      saw_generated_frozen_in_choose' = (saw_generated_frozen_in_choose or frozen_rej),
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_add_generated = {
    val stale_gen = if (st.gen > 0) st.gen - 1 else 0
    nondet g = Set(stale_gen, st.gen).oneOf()
    nondet c = Set(0, 1, m::MAX_GEN_CANDS + 1).oneOf()
    apply_add_generated(g, c)
  }

  action do_undo_begin = {
    val r = m::undo_begin(st)
    val ok = not(r.fault)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = UndoBegin,
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action apply_undo_done(ok_flag: bool): bool = {
    val r = m::undo_done(st, ok_flag)
    val no_f = not(r.fault)
    val did_try = no_f and not(st.secure) and st.undoing and st.mode == m::Mode_Empty and st.undo > 0 and st.undo <= m::MAX_READING
    val did_restore = did_try and ok_flag
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = UndoDone(ok_flag),
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = if (did_restore) restored + st.undo else restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = if (did_restore) false else applied_this_gen,
      undo_available' = if (did_try) false else undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (no_f and r.ret.request) r.st.gen else if (no_f and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (no_f and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (no_f and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = (saw_restored_commit or did_restore),
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_undo_done = {
    nondet ok_flag = Set(true, false).oneOf()
    apply_undo_done(ok_flag)
  }

  action apply_set_secure(on: bool): bool = {
    val r = m::set_secure(st, on)
    val ok = not(r.fault)
    val drop_pending = ok and on and st.pending_insert > 0
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = SetSecure(on),
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = if (ok) inserted + r.ret.insert else inserted,
      unknown_inserted' = if (drop_pending) unknown_inserted + st.pending_insert + st.reading else unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = if (ok and on) false else undo_available,
      pending_enter' = if (ok and on) false else pending_enter,
      pending_failed_once' = if (ok and on) false else pending_failed_once,
      pending_from_choose' = if (ok and on) false else pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_set_secure = {
    nondet on = Set(true, false).oneOf()
    apply_set_secure(on)
  }

  action do_set_live = {
    nondet on = Set(true, false).oneOf()
    val r = m::set_live(st, on)
    val ok = not(r.fault)
    val did_show_raw = ok and not(st.secure) and st.live and not(on) and st.mode == m::Mode_Edit and r.ret.show_raw
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = SetLive(on),
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = (saw_classic_show_raw or did_show_raw),
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_cancel_undo = {
    val r = m::cancel_undo(st)
    val ok = not(r.fault)
    val active = ok and not(st.secure)
    val cleared_undo = active and st.undo > 0
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = CancelUndo,
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = if (active) false else undo_available,
      pending_enter' = if (active) false else pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = (saw_cancel_undo or cleared_undo),
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_abort_mark = {
    val r = m::abort_mark(st)
    val ok = not(r.fault)
    val aborted = ok and not(st.secure) and st.mode != m::Mode_Empty and st.pending_insert == 0
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = AbortMark,
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = if (aborted) erased + st.reading else erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = applied_this_gen,
      undo_available' = undo_available,
      pending_enter' = pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = (saw_abort_mark or aborted),
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = saw_replace_last,
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action do_replace_last = {
    val r = m::replace_last(st)
    val ok = not(r.fault)
    val accepted = ok and not(st.secure) and st.mode == m::Mode_Edit and st.reading > 0 and st.settled < st.reading
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = ReplaceLast,
      last_eff' = r.ret,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      typed' = typed,
      erased' = erased,
      inserted' = inserted,
      unknown_inserted' = unknown_inserted,
      restored' = restored,
      prev_applied_this_gen' = applied_this_gen,
      applied_this_gen' = if (accepted) false else applied_this_gen,
      undo_available' = if (accepted) false else undo_available,
      pending_enter' = if (accepted) false else pending_enter,
      pending_failed_once' = pending_failed_once,
      pending_from_choose' = pending_from_choose,
      normal_start' = normal_start,
      req_issued_gen' = if (ok and r.ret.request) r.st.gen else if (ok and (r.st.gen != st.gen or r.st.mode == m::Mode_Empty or r.ret.cancel)) 0 else req_issued_gen,
      space_converted_gen' = if (ok and (r.st.mode != m::Mode_Convert or r.st.gen != st.gen)) 0 else space_converted_gen,
      round2_requested_gen' = if (ok and (not(r.st.held) or r.st.gen != st.gen)) 0 else round2_requested_gen,
      saw_restored_commit' = saw_restored_commit,
      saw_stale_ignored' = saw_stale_ignored,
      saw_trim_commit' = saw_trim_commit,
      saw_choice' = saw_choice,
      saw_round2_fail_applied' = saw_round2_fail_applied,
      saw_classic_before_space' = saw_classic_before_space,
      saw_classic_after_space' = saw_classic_after_space,
      saw_commit_failed_then_confirmed' = saw_commit_failed_then_confirmed,
      saw_commit_unknown' = saw_commit_unknown,
      saw_pending_invalidated_held' = saw_pending_invalidated_held,
      saw_classic_show_raw' = saw_classic_show_raw,
      saw_cancel_undo' = saw_cancel_undo,
      saw_abort_mark' = saw_abort_mark,
      saw_generated_joined' = saw_generated_joined,
      saw_generated_frozen_in_choose' = saw_generated_frozen_in_choose,
      saw_replace_last' = (saw_replace_last or accepted),
      saw_choose_enter_commit' = saw_choose_enter_commit,
      saw_choose_enter_failed' = saw_choose_enter_failed,
      saw_choose_enter_unknown' = saw_choose_enter_unknown,
    }
  }

  action step = any {
    do_type_kana,
    any {
      do_scores,
      do_add_generated,
    },
    do_space,
    any {
      do_enter,
      do_commit_done,
    },
    any {
      do_undo_begin,
      do_undo_done,
    },
    any {
      do_trim,
      do_replace_last,
      any {
        do_escape,
        do_erase,
      },
      any {
        do_choose,
        do_finish,
      },
      any {
        do_settle,
        do_pending_edit,
      },
      any {
        do_set_secure,
        do_set_live,
      },
      any {
        do_cancel_undo,
        do_abort_mark,
      },
    },
  }

  // ---- Independent invariants of design 7.1 ----

  val no_fault = not(faulted)

  val no_text_lost = typed + restored == inserted + unknown_inserted + erased + st.reading + st.pending_insert

  val pending_commit_safe = and {
    st.pending_insert == 0 implies not(st.pending_undo),
    st.pending_undo == pending_enter,
    st.pending_undo implies (st.pending_insert > 0 and st.mode == m::Mode_Empty and st.reading == 0 and not(st.secure)),
    st.pending_insert > 0 implies (st.undo == 0 and not(st.undoing)),
  }

  val stale_ignored = match last {
    | Scores(p) =>
        (not(prev.secure) and p.gen != prev.gen) implies
          (st == prev and not(last_eff.apply) and not(last_eff.second) and not(last_eff.accepted))
    | AddGenerated(p) =>
        (not(prev.secure) and p.gen != prev.gen) implies
          (st == prev and not(last_eff.apply) and not(last_eff.second) and not(last_eff.accepted))
    | _ => true
  }

  val revised_once = match last {
    | Scores(_) => and {
        last_eff.apply implies not(prev_applied_this_gen),
        (prev.refined == prev.gen and prev.gen != 0) implies (not(last_eff.apply) and not(last_eff.second) and not(last_eff.accepted)),
      }
    | AddGenerated(_) => and {
        not(last_eff.apply),
        (prev.refined == prev.gen and prev.gen != 0) implies not(last_eff.accepted),
      }
    | _ => true
  }

  val held_resolved = and {
    (st.refined == st.gen and st.gen != 0) implies not(st.held),
    match last {
      | Scores(p) =>
          (not(prev.secure) and prev.held and prev.mode != m::Mode_Empty and prev.mode != m::Mode_Choose and
           p.gen != 0 and p.gen == prev.gen and prev.refined != prev.gen and
           not(prev.mode == m::Mode_Edit and prev.escaped)) implies and {
            st.refined == st.gen,
            not(st.held),
            st.has_result,
            last_eff.accepted,
            if (prev.mode == m::Mode_Edit and not(prev.live)) not(last_eff.apply) else last_eff.apply,
          }
      | _ => true
    }
  }

  val choice_frozen = match last {
    | Scores(_) =>
        (not(prev.secure) and prev.mode == m::Mode_Choose) implies
          (st == prev and not(last_eff.apply) and not(last_eff.second) and not(last_eff.accepted))
    | AddGenerated(_) =>
        (not(prev.secure) and prev.mode == m::Mode_Choose) implies
          (st == prev and not(last_eff.apply) and not(last_eff.second) and not(last_eff.accepted))
    | _ => true
  }

  val classic_quiet = match last {
    | Scores(_) => (not(prev.live) and prev.mode == m::Mode_Edit) implies not(last_eff.apply)
    | TypeKana(_) => (not(st.live) and st.mode == m::Mode_Edit) implies not(last_eff.convert)
    | ReplaceLast => (not(st.live) and st.mode == m::Mode_Edit) implies not(last_eff.convert)
    | SetLive(on) => (not(prev.secure) and prev.live and not(on) and prev.mode == m::Mode_Edit) implies last_eff.show_raw
    | _ => true
  }

  val settled_prefix = and {
    st.settled <= st.reading,
    st.settled < prev.settled implies match last {
      | Erase => true
      | Enter => true
      | Finish => true
      | Trim(_) => true
      | Escape => true
      | AbortMark => true
      | SetSecure(on) => on
      | TypeKana(_) => last_eff.insert > 0
      | _ => false
    }
  }

  val empty_is_empty = and {
    (st.mode == m::Mode_Empty) == (st.reading == 0),
    st.mode == m::Mode_Empty implies (st.settled == 0 and not(st.held) and not(st.has_result) and not(st.escaped) and st.gen_cands == 0),
  }

  val secure_silent = and {
    st.secure implies (st.mode == m::Mode_Empty and st.reading == 0 and st.pending_insert == 0 and not(st.pending_undo) and st.gen_cands == 0 and not(last_eff.request) and not(last_eff.convert)),
    prev.secure implies match last {
      | SetSecure(on) => on implies last_eff.pass
      | _ => not(last_eff.request) and not(last_eff.convert) and last_eff.pass
    },
  }

  val request_current =
    last_eff.request implies (st.gen != prev.gen and st.gen != 0 and st.refined == 0 and not(st.held))

  val undo_once = and {
    st.undo > 0 implies (undo_available and st.pending_insert == 0 and st.mode == m::Mode_Empty and not(st.secure)),
    st.undoing implies (st.undo > 0 and st.pending_insert == 0 and st.mode == m::Mode_Empty and not(st.secure)),
  }

  val bounded = st.reading <= m::MAX_READING and st.reading >= 0 and st.settled >= 0 and st.undo <= m::MAX_READING and st.pending_insert <= m::MAX_READING and st.pending_insert >= 0 and st.gen_cands >= 0 and st.gen_cands <= m::MAX_GEN_CANDS

  val generated_list_safe = and {
    st.gen_cands >= 0 and st.gen_cands <= m::MAX_GEN_CANDS,
    st.mode == m::Mode_Empty implies st.gen_cands == 0,
    st.gen_cands > 0 implies st.gen != 0,
    match last {
      | AddGenerated(_) => not(last_eff.apply) and not(last_eff.second)
      | _ => true
    }
  }

  // Return in the candidate list closes the list and commits the whole composition in one step
  // (refusing only when a prior commit is still unconfirmed).
  val choose_enter_commits = match last {
    | Enter =>
        (not(prev.secure) and prev.mode == m::Mode_Choose) implies (
          if (prev.pending_insert > 0) {
            st == prev and last_eff.insert == 0 and not(last_eff.close_list) and last_eff.keep == prev.reading
          } else {
            and {
              st.mode == m::Mode_Empty,
              st.reading == 0,
              st.settled == 0,
              st.pending_insert == prev.reading,
              st.pending_undo,
              st.refined == prev.gen,
              not(st.held),
              not(st.has_result),
              not(st.escaped),
              st.gen_cands == 0,
              last_eff.insert == prev.reading,
              last_eff.close_list,
              last_eff.cancel,
              not(last_eff.pass),
            }
          }
        )
    | _ => true
  }

  // Independent per-action transition contract (ensures every branch and output field is verified)
  val transition_contract = match last {
    | Init(_) => true
    | TypeKana(n) =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (n == 0 or n > m::MAX_READING) {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else {
          val commit_first = prev.mode == m::Mode_Convert or prev.mode == m::Mode_Choose or n > m::MAX_READING - prev.reading
          if (commit_first and prev.pending_insert > 0) {
            st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
          } else {
            val exp_read = if (commit_first) n else prev.reading + n
            val exp_ins = if (commit_first) prev.reading else 0
            val exp_settled = if (commit_first) 0 else prev.settled
            val exp_pending = if (commit_first) prev.reading else prev.pending_insert
            and {
              st.mode == m::Mode_Edit,
              st.reading == exp_read,
              st.settled == exp_settled,
              st.gen == next_gen(prev.gen),
              st.refined == 0,
              not(st.held),
              not(st.has_result),
              not(st.escaped),
              st.undo == 0,
              not(st.undoing),
              st.pending_insert == exp_pending,
              not(st.pending_undo),
              st.gen_cands == 0,
              last_eff == {
                insert: exp_ins,
                keep: exp_read,
                convert: prev.live and exp_read >= 2,
                request: exp_read >= 2,
                second: false,
                apply: false,
                accepted: false,
                cancel: prev.reading > 0,
                close_list: commit_first and prev.mode == m::Mode_Choose,
                pass: false,
                show_raw: false,
              }
            }
          }
        }
    | Erase =>
        if (prev.secure or prev.mode == m::Mode_Empty) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else {
          val nr = prev.reading - 1
          val ns = if (prev.settled > nr) nr else prev.settled
          and {
            st.reading == nr,
            st.settled == (if (nr == 0) 0 else ns),
            st.mode == (if (nr == 0) m::Mode_Empty else m::Mode_Edit),
            st.gen == (if (nr == 0) prev.gen else next_gen(prev.gen)),
            st.refined == (if (nr == 0) prev.gen else 0),
            not(st.held),
            not(st.has_result),
            not(st.escaped),
            st.undo == 0,
            not(st.undoing),
            st.pending_insert == prev.pending_insert,
            st.pending_undo == prev.pending_undo,
            st.gen_cands == 0,
            last_eff == {
              insert: 0,
              keep: nr,
              convert: nr > 0 and prev.live and nr >= 2,
              request: false,
              second: false,
              apply: false,
              accepted: false,
              cancel: true,
              close_list: prev.mode == m::Mode_Choose,
              pass: false,
              show_raw: false,
            }
          }
        }
    | Enter =>
        if (prev.secure or prev.mode == m::Mode_Empty) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.pending_insert > 0) {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else {
          and {
            st.mode == m::Mode_Empty,
            st.reading == 0,
            st.settled == 0,
            st.undo == 0,
            not(st.undoing),
            st.pending_insert == prev.reading,
            st.pending_undo,
            st.refined == prev.gen,
            not(st.held),
            not(st.has_result),
            not(st.escaped),
            st.gen_cands == 0,
            last_eff == {
              ...EMPTY_EFF,
              insert: prev.reading,
              close_list: prev.mode == m::Mode_Choose,
              cancel: true,
            }
          }
        }
    | Space =>
        if (prev.secure or prev.mode == m::Mode_Empty) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.mode == m::Mode_Edit) {
          if (prev.live) {
            and {
              st.mode == m::Mode_Choose,
              not(st.escaped),
              not(st.held),
              st.refined == (if (prev.held) prev.gen else prev.refined),
              st.pending_insert == prev.pending_insert,
              st.pending_undo == prev.pending_undo,
              last_eff == {
                ...EMPTY_EFF,
                keep: prev.reading,
                convert: true,
                apply: prev.held,
                cancel: prev.held,
              }
            }
          } else {
            val use_res = prev.held or (prev.refined == prev.gen and prev.has_result)
            and {
              st.mode == m::Mode_Convert,
              not(st.escaped),
              not(st.held),
              st.refined == (if (prev.held) prev.gen else prev.refined),
              st.pending_insert == prev.pending_insert,
              st.pending_undo == prev.pending_undo,
              last_eff == {
                ...EMPTY_EFF,
                keep: prev.reading,
                convert: true,
                apply: use_res,
                cancel: prev.held,
              }
            }
          }
        } else if (prev.mode == m::Mode_Convert) {
          and {
            st.mode == m::Mode_Choose,
            not(st.held),
            st.refined == (if (prev.held) prev.gen else prev.refined),
            st.pending_insert == prev.pending_insert,
            st.pending_undo == prev.pending_undo,
            last_eff == {
              ...EMPTY_EFF,
              keep: prev.reading,
              apply: prev.held,
              cancel: prev.held,
            }
          }
        } else {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        }
    | Choose =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.mode != m::Mode_Choose) {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else {
          and {
            st.mode == (if (prev.live) m::Mode_Edit else m::Mode_Convert),
            st.refined == prev.gen,
            not(st.held),
            not(st.escaped),
            st.pending_insert == prev.pending_insert,
            st.pending_undo == prev.pending_undo,
            last_eff == { ...EMPTY_EFF, keep: prev.reading, cancel: true, close_list: true },
          }
        }
    | Escape =>
        if (prev.secure or prev.mode == m::Mode_Empty) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.mode == m::Mode_Choose) {
          st.mode == (if (prev.live) m::Mode_Edit else m::Mode_Convert) and
            st.pending_insert == prev.pending_insert and
            st.pending_undo == prev.pending_undo and
            last_eff == { ...EMPTY_EFF, keep: prev.reading, close_list: true }
        } else if (prev.mode == m::Mode_Convert) {
          and {
            st.mode == m::Mode_Edit,
            st.settled == 0,
            st.refined == prev.gen,
            not(st.held),
            not(st.has_result),
            st.escaped,
            st.pending_insert == prev.pending_insert,
            st.pending_undo == prev.pending_undo,
            st.gen_cands == 0,
            last_eff == { ...EMPTY_EFF, keep: prev.reading, cancel: true },
          }
        } else if (prev.live and not(prev.escaped)) {
          and {
            st.mode == m::Mode_Edit,
            st.escaped,
            st.settled == 0,
            st.refined == prev.gen,
            not(st.held),
            not(st.has_result),
            st.pending_insert == prev.pending_insert,
            st.pending_undo == prev.pending_undo,
            st.gen_cands == 0,
            last_eff == { ...EMPTY_EFF, keep: prev.reading, cancel: true },
          }
        } else {
          and {
            st.mode == m::Mode_Empty,
            st.reading == 0,
            st.settled == 0,
            st.refined == prev.gen,
            not(st.held),
            not(st.has_result),
            not(st.escaped),
            st.undo == 0,
            not(st.undoing),
            st.pending_insert == prev.pending_insert,
            st.pending_undo == prev.pending_undo,
            last_eff == { ...EMPTY_EFF, cancel: true },
          }
        }
    | Finish =>
        if (prev.secure) {
          st.undo == 0 and not(st.undoing) and not(st.pending_undo) and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.mode == m::Mode_Empty or prev.pending_insert > 0) {
          st.undo == 0 and not(st.undoing) and not(st.pending_undo) and
            st.mode == prev.mode and st.reading == prev.reading and st.pending_insert == prev.pending_insert and
            last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else {
          and {
            st.mode == m::Mode_Empty,
            st.reading == 0,
            st.settled == 0,
            st.undo == 0,
            not(st.undoing),
            st.pending_insert == prev.reading,
            not(st.pending_undo),
            st.refined == prev.gen,
            not(st.held),
            not(st.has_result),
            not(st.escaped),
            st.gen_cands == 0,
            last_eff == {
              ...EMPTY_EFF,
              insert: prev.reading,
              close_list: prev.mode == m::Mode_Choose,
              cancel: true,
            }
          }
        }
    | Settle(b) =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else {
          val can_settle = prev.mode == m::Mode_Edit and prev.live and not(prev.escaped) and b > prev.settled and b <= prev.reading
          st.settled == (if (can_settle) b else prev.settled) and
            st.pending_insert == prev.pending_insert and
            st.pending_undo == prev.pending_undo and
            last_eff == { ...EMPTY_EFF, keep: prev.reading }
        }
    | Trim(b) =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.mode != m::Mode_Edit or prev.pending_insert > 0 or b == 0 or b > prev.reading) {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else {
          val nr = prev.reading - b
          val ns = if (prev.settled > b) prev.settled - b else 0
          and {
            st.reading == nr,
            st.settled == (if (nr == 0) 0 else ns),
            st.mode == (if (nr == 0) m::Mode_Empty else m::Mode_Edit),
            st.gen == (if (nr == 0) prev.gen else next_gen(prev.gen)),
            st.refined == (if (nr == 0) prev.gen else 0),
            not(st.held),
            not(st.has_result),
            not(st.escaped),
            st.undo == 0,
            not(st.undoing),
            st.pending_insert == b,
            not(st.pending_undo),
            st.gen_cands == 0,
            last_eff == {
              insert: b,
              keep: nr,
              convert: nr > 0 and prev.live and nr >= 2,
              request: nr > 0 and nr >= 2,
              second: false,
              apply: false,
              accepted: false,
              cancel: true,
              close_list: false,
              pass: false,
              show_raw: false,
            }
          }
        }
    | CommitDone(status) =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.pending_insert == 0 or status == m::Commit_Result_Failed) {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else {
          val exp_undo = if (status == m::Commit_Result_Confirmed and prev.pending_undo) prev.pending_insert else 0
          and {
            st.mode == prev.mode,
            st.reading == prev.reading,
            st.settled == prev.settled,
            st.gen == prev.gen,
            st.refined == prev.refined,
            st.held == prev.held,
            st.has_result == prev.has_result,
            st.escaped == prev.escaped,
            st.undo == exp_undo,
            not(st.undoing),
            st.pending_insert == 0,
            not(st.pending_undo),
            last_eff == { ...EMPTY_EFF, keep: prev.reading },
          }
        }
    | Scores(p) =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.mode == m::Mode_Empty or prev.mode == m::Mode_Choose or p.gen == 0 or p.gen != prev.gen or prev.refined == prev.gen) {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else if (not(prev.held) and p.ok and p.again) {
          st.held and st.has_result and st.refined == prev.refined and st.gen_cands == prev.gen_cands and
            last_eff == { ...EMPTY_EFF, keep: prev.reading, second: true, accepted: true }
        } else {
          val have_res = p.ok or prev.held
          val show_now = have_res and not(prev.mode == m::Mode_Edit and not(prev.live))
          and {
            st.refined == prev.gen,
            not(st.held),
            st.has_result == have_res,
            st.gen_cands == prev.gen_cands,
            last_eff == { ...EMPTY_EFF, keep: prev.reading, apply: show_now, accepted: true },
          }
        }
    | AddGenerated(p) =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.mode == m::Mode_Empty or prev.mode == m::Mode_Choose or p.gen == 0 or p.gen != prev.gen or prev.refined == prev.gen or p.count == 0 or p.count > m::MAX_GEN_CANDS or prev.gen_cands > 0) {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else {
          st == { ...prev, gen_cands: p.count } and
            last_eff == { ...EMPTY_EFF, keep: prev.reading, accepted: true }
        }
    | PendingEdit =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.mode == m::Mode_Empty) {
          st == prev and last_eff == EMPTY_EFF
        } else {
          and {
            st.mode == prev.mode,
            st.reading == prev.reading,
            st.settled == prev.settled,
            st.gen == next_gen(prev.gen),
            st.refined == 0,
            not(st.held),
            not(st.has_result),
            st.escaped == prev.escaped,
            st.undo == prev.undo,
            st.undoing == prev.undoing,
            st.pending_insert == prev.pending_insert,
            st.pending_undo == prev.pending_undo,
            st.gen_cands == 0,
            last_eff == { ...EMPTY_EFF, keep: prev.reading, cancel: true },
          }
        }
    | UndoBegin =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.mode != m::Mode_Empty or prev.undo == 0 or prev.undoing) {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else {
          st.undoing and last_eff == { ...EMPTY_EFF, keep: prev.undo, accepted: true }
        }
    | UndoDone(ok_flag) =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (not(prev.undoing) or prev.mode != m::Mode_Empty or prev.undo == 0 or prev.undo > m::MAX_READING) {
          not(st.undoing) and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else if (not(ok_flag)) {
          st.undo == 0 and not(st.undoing) and st.mode == m::Mode_Empty and last_eff == EMPTY_EFF
        } else {
          and {
            st.mode == m::Mode_Edit,
            st.reading == prev.undo,
            st.settled == 0,
            st.undo == 0,
            not(st.undoing),
            not(st.escaped),
            st.gen == next_gen(prev.gen),
            st.refined == 0,
            not(st.held),
            not(st.has_result),
            st.pending_insert == 0,
            not(st.pending_undo),
            last_eff == {
              ...EMPTY_EFF,
              keep: prev.undo,
              convert: prev.live and prev.undo >= 2,
              request: prev.undo >= 2,
              accepted: true,
            }
          }
        }
    | SetSecure(on) =>
        if (on) {
          val exp_ins = if (prev.pending_insert == 0) prev.reading else 0
          and {
            st.secure,
            st.mode == m::Mode_Empty,
            st.reading == 0,
            st.settled == 0,
            not(st.escaped),
            st.undo == 0,
            not(st.undoing),
            st.pending_insert == 0,
            not(st.pending_undo),
            last_eff == {
              ...EMPTY_EFF,
              insert: exp_ins,
              close_list: prev.reading > 0 and prev.mode == m::Mode_Choose,
              cancel: prev.reading > 0,
              pass: true,
            }
          }
        } else {
          not(st.secure) and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        }
    | SetLive(on) =>
        if (prev.secure) {
          st.live == on and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.live == on) {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else if (prev.mode == m::Mode_Empty) {
          st.live == on and last_eff == EMPTY_EFF
        } else if (on and prev.mode == m::Mode_Convert) {
          st.live and st.mode == m::Mode_Edit and
            last_eff == { ...EMPTY_EFF, keep: prev.reading, convert: prev.reading >= 2 }
        } else if (on and prev.mode == m::Mode_Edit and not(prev.escaped)) {
          st.live and last_eff == {
            ...EMPTY_EFF,
            keep: prev.reading,
            convert: prev.reading >= 2,
            apply: prev.refined == prev.gen and prev.has_result,
          }
        } else if (not(on) and prev.mode == m::Mode_Edit) {
          not(st.live) and st.mode == m::Mode_Edit and
            last_eff == { ...EMPTY_EFF, keep: prev.reading, show_raw: true }
        } else {
          st.live == on and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        }
    | CancelUndo =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else {
          and {
            st.mode == prev.mode,
            st.live == prev.live,
            st.secure == prev.secure,
            st.reading == prev.reading,
            st.settled == prev.settled,
            st.gen == prev.gen,
            st.refined == prev.refined,
            st.held == prev.held,
            st.has_result == prev.has_result,
            st.escaped == prev.escaped,
            st.undo == 0,
            not(st.undoing),
            st.pending_insert == prev.pending_insert,
            not(st.pending_undo),
            last_eff == { ...EMPTY_EFF, keep: prev.reading },
          }
        }
    | AbortMark =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.mode == m::Mode_Empty or prev.pending_insert > 0) {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else {
          and {
            st.mode == m::Mode_Empty,
            st.reading == 0,
            st.settled == 0,
            st.gen == prev.gen,
            st.refined == prev.gen,
            not(st.held),
            not(st.has_result),
            not(st.escaped),
            st.undo == 0,
            not(st.undoing),
            st.pending_insert == 0,
            not(st.pending_undo),
            last_eff == {
              ...EMPTY_EFF,
              close_list: prev.mode == m::Mode_Choose,
              cancel: true,
            }
          }
        }
    | ReplaceLast =>
        if (prev.secure) {
          st == prev and last_eff == { ...EMPTY_EFF, pass: true }
        } else if (prev.mode != m::Mode_Edit or prev.reading == 0 or prev.settled >= prev.reading) {
          st == prev and last_eff == { ...EMPTY_EFF, keep: prev.reading }
        } else {
          and {
            st.mode == m::Mode_Edit,
            st.reading == prev.reading,
            st.settled == prev.settled,
            st.gen == next_gen(prev.gen),
            st.refined == 0,
            not(st.held),
            not(st.has_result),
            not(st.escaped),
            st.undo == 0,
            not(st.undoing),
            st.pending_insert == prev.pending_insert,
            not(st.pending_undo),
            st.gen_cands == 0,
            last_eff == {
              insert: 0,
              keep: prev.reading,
              convert: prev.live and prev.reading >= 2,
              request: prev.reading >= 2,
              second: false,
              apply: false,
              accepted: true,
              cancel: true,
              close_list: false,
              pass: false,
              show_raw: false,
            }
          }
        }
  }

  // Model checking takes these four parts side by side; coverage.py checks that together they are all of safe.
  val safe_contract = transition_contract

  val safe_text = no_text_lost

  val safe_scores = and {
    no_fault,
    pending_commit_safe,
    stale_ignored,
    revised_once,
    held_resolved,
    choice_frozen,
    classic_quiet,
  }

  val safe_state = and {
    settled_prefix,
    empty_is_empty,
    secure_silent,
    request_current,
    undo_once,
    bounded,
    generated_list_safe,
    choose_enter_commits,
  }

  val safe = and {
    safe_contract,
    safe_text,
    safe_scores,
    safe_state,
  }

  // ---- Reachability witnesses (design 7.1; each MUST be violated by simulation) ----

  val restored_commit_witness = not(saw_restored_commit)
  val stale_ignored_witness = not(saw_stale_ignored)
  val trim_commit_witness = not(saw_trim_commit)
  val choice_witness = not(saw_choice)
  val round2_fail_applies_round1_witness = not(saw_round2_fail_applied)
  val classic_before_space_witness = not(saw_classic_before_space)
  val classic_after_space_witness = not(saw_classic_after_space)
  val commit_failed_then_confirmed_witness = not(saw_commit_failed_then_confirmed)
  val commit_unknown_witness = not(saw_commit_unknown)
  val pending_invalidated_held_witness = not(saw_pending_invalidated_held)
  val classic_show_raw_witness = not(saw_classic_show_raw)
  val cancel_undo_witness = not(saw_cancel_undo)
  val abort_mark_witness = not(saw_abort_mark)
  val generated_joined_witness = not(saw_generated_joined)
  val generated_frozen_in_choose_witness = not(saw_generated_frozen_in_choose)
  val replace_last_witness = not(saw_replace_last)
  val choose_enter_commit_witness = not(saw_choose_enter_commit)
  val choose_enter_failed_witness = not(saw_choose_enter_failed)
  val choose_enter_unknown_witness = not(saw_choose_enter_unknown)

  // Deterministic provenance traces (LE10): normal start -> TypeKana(request) -> Space / Round1 -> Scores.
  action init_normal(k: int): bool = {
    val z = init_compose(k)
    all {
      st' = z,
      prev' = z,
      last' = Init(k),
      last_eff' = EMPTY_EFF,
      faulted' = false,
      steps' = 0,
      typed' = 0,
      erased' = 0,
      inserted' = 0,
      unknown_inserted' = 0,
      restored' = 0,
      applied_this_gen' = false,
      prev_applied_this_gen' = false,
      undo_available' = false,
      pending_enter' = false,
      pending_failed_once' = false,
      pending_from_choose' = false,
      normal_start' = (k == 0 or k == 1),
      req_issued_gen' = 0,
      space_converted_gen' = 0,
      round2_requested_gen' = 0,
      saw_restored_commit' = false,
      saw_stale_ignored' = false,
      saw_trim_commit' = false,
      saw_choice' = false,
      saw_round2_fail_applied' = false,
      saw_classic_before_space' = false,
      saw_classic_after_space' = false,
      saw_commit_failed_then_confirmed' = false,
      saw_commit_unknown' = false,
      saw_pending_invalidated_held' = false,
      saw_classic_show_raw' = false,
      saw_cancel_undo' = false,
      saw_abort_mark' = false,
      saw_generated_joined' = false,
      saw_generated_frozen_in_choose' = false,
      saw_replace_last' = false,
      saw_choose_enter_commit' = false,
      saw_choose_enter_failed' = false,
      saw_choose_enter_unknown' = false,
    }
  }

  run classic_after_space_traceTest =
    init_normal(1)
      .then(apply_type_kana(2))
      .then(do_space)
      .then(apply_scores(1, true, false))
      .expect(safe and saw_classic_after_space)

  run round2_fail_traceTest =
    init_normal(0)
      .then(apply_type_kana(2))
      .then(apply_scores(1, true, true))
      .then(apply_scores(1, false, false))
      .expect(safe and saw_round2_fail_applied)

  run generated_join_and_freeze_traceTest =
    init_normal(0)
      .then(apply_type_kana(2))
      .then(apply_add_generated(1, 2))
      .then(do_space)
      .then(apply_add_generated(1, 1))
      .expect(safe and saw_generated_joined and saw_generated_frozen_in_choose)

  run replace_last_traceTest =
    init_normal(0)
      .then(apply_type_kana(2))
      .then(do_replace_last)
      .expect(safe and saw_replace_last)

  run choose_enter_commit_and_undo_traceTest =
    init_normal(0)
      .then(apply_type_kana(2))
      .then(do_space)
      .then(do_enter)
      .then(apply_commit_done(m::Commit_Result_Confirmed))
      .then(do_undo_begin)
      .then(apply_undo_done(true))
      .expect(safe and saw_choose_enter_commit and saw_restored_commit)

  run choose_enter_classic_traceTest =
    init_normal(1)
      .then(apply_type_kana(2))
      .then(do_space)
      .then(do_space)
      .then(do_enter)
      .then(apply_commit_done(m::Commit_Result_Confirmed))
      .expect(safe and saw_choose_enter_commit)

  run choose_enter_failed_late_score_and_focus_traceTest =
    init_normal(0)
      .then(apply_type_kana(2))
      .then(do_space)
      .then(do_enter)
      .then(apply_scores(1, true, false))
      .then(apply_commit_done(m::Commit_Result_Failed))
      .then(do_finish)
      .then(apply_commit_done(m::Commit_Result_Confirmed))
      .expect(safe and saw_choose_enter_failed and saw_choose_enter_commit)

  run choose_enter_unknown_and_secure_traceTest =
    init_normal(0)
      .then(apply_type_kana(2))
      .then(do_space)
      .then(do_enter)
      .then(apply_commit_done(m::Commit_Result_Unknown))
      .then(apply_type_kana(2))
      .then(do_space)
      .then(do_enter)
      .then(apply_commit_done(m::Commit_Result_Failed))
      .then(apply_set_secure(true))
      .expect(safe and saw_choose_enter_unknown and saw_choose_enter_failed and st.secure and st.pending_insert == 0)
}

// ============================================================================
// Exhaustive Veil verification module (`compose_check_spec`)
// ============================================================================
// Restructured from `compose_spec` for exhaustive Veil model checking over all
// reachable states:
// 1. Groups ghost state into one record (`g`) and omits witness-only bookkeeping
//    (`saw_*`, `steps`, provenance flags) so Lean elaboration stays well below
//    its recursion depth limit.
// 2. Checks all 2-state / per-action safety properties (`transition_contract`,
//    `stale_ignored`, `revised_once`, `held_resolved`, `choice_frozen`,
//    `classic_quiet`, `settled_prefix`, `secure_silent`, `request_current`,
//    `choose_enter_commits`) as exact step latches (`bad_contract`, `bad_scores`,
//    `bad_state`), avoiding a ~50x state-space blowup from storing `(prev, last,
//    last_eff)` while preserving equivalence by induction.
// 3. Applies an exact finite quotient on unbounded/large integer domains:
//      - `gen` / `refined`: `core/compose` only tests `== 0`, `== MAX_GEN`,
//        `== gen`, and `!= gen`. Non-zero, non-`MAX_GEN` generations rebase to `1`
//        (keeping `MAX_GEN -> 1` wraparound intact).
//      - `typed + restored - inserted - unknown_inserted - erased` is tracked as
//        one exact balance `text_balance`, checking `text_balance == st.reading +
//        st.pending_insert` (identical to `no_text_lost`).
//      - `reading` / `settled` / `pending_insert` / `undo`: `core/compose` only
//        distinguishes `0`, `1` (`< 2`), `2` (`>= 2`), `3` (for `settled < reading`
//        and `trim` leaving `>= 2`), and `MAX_READING` (`64`). Rebasing preserves
//        every guard and shifts `text_balance` by the exact same delta.
module compose_check_spec {
  import compose as m from "./extracted/compose"

  type CompAction =
    | CInit(int)
    | CTypeKana(int)
    | CErase
    | CEnter
    | CSpace
    | CChoose
    | CEscape
    | CFinish
    | CSettle(int)
    | CTrim(int)
    | CCommitDone(m::Commit_Result)
    | CScores({ gen: int, ok: bool, again: bool })
    | CAddGenerated({ gen: int, count: int })
    | CPendingEdit
    | CUndoBegin
    | CUndoDone(bool)
    | CSetSecure(bool)
    | CSetLive(bool)
    | CCancelUndo
    | CAbortMark
    | CReplaceLast

  type CompGhost = {
    text_balance: int,
    applied_this_gen: bool,
    undo_available: bool,
    pending_enter: bool,
    faulted: bool,
    bad_scores: bool,
    bad_state: bool,
    bad_contract: bool,
  }

  pure val EMPTY_EFF: m::Effect = {
    insert: 0, keep: 0, convert: false, request: false, second: false,
    apply: false, accepted: false, cancel: false, close_list: false,
    pass: false, show_raw: false,
  }

  pure val Z: m::Compose = {
    mode: m::Mode_Empty, live: true, secure: false,
    reading: 0, settled: 0, gen: 0, refined: 0,
    held: false, has_result: false, escaped: false,
    undo: 0, undoing: false, pending_insert: 0, pending_undo: false, gen_cands: 0,
  }

  pure def init_compose(k: int): m::Compose =
    if (k == 0) Z
    else if (k == 1) { ...Z, live: false }
    else if (k == 2) { ...Z, mode: m::Mode_Edit, live: false, reading: 3, gen: m::MAX_GEN, held: true, has_result: true }
    else if (k == 3) { ...Z, mode: m::Mode_Edit, reading: 3, settled: 3, gen: m::MAX_GEN }
    else if (k == 4) { ...Z, undo: 2, gen: m::MAX_GEN }
    else { ...Z, mode: m::Mode_Convert, live: false, reading: 3, gen: 1, held: true, has_result: true }

  pure def next_gen(g: int): int =
    if (g == m::MAX_GEN) 1 else g + 1

  pure def norm_small(x: int): int =
    if (x <= 2) x else 2

  pure def norm_reading(r: int): int =
    if (r <= 3 or r == m::MAX_READING) r else 3

  pure def norm_settled(s: int, r_norm: int): int =
    if (s <= 0) 0
    else if (s >= r_norm) r_norm
    else if (r_norm == m::MAX_READING and s > 2) 2
    else s

  pure def rebase_st(s: m::Compose): m::Compose = {
    val ng = if (s.gen == 0 or s.gen == m::MAX_GEN) s.gen else 1
    val nref = if (s.refined == 0) 0 else if (s.refined == s.gen) ng else 0
    val nr = norm_reading(s.reading)
    val ns = norm_settled(s.settled, nr)
    val npi = norm_small(s.pending_insert)
    val nu = norm_small(s.undo)
    { ...s, gen: ng, refined: nref, reading: nr, settled: ns, pending_insert: npi, undo: nu }
  }

  pure def rebase_bal(s: m::Compose, bal: int): int = {
    val nr = norm_reading(s.reading)
    val npi = norm_small(s.pending_insert)
    bal - (s.reading - nr) - (s.pending_insert - npi)
  }

  pure def step_scores_ok(prev: m::Compose, st: m::Compose, eff: m::Effect, act: CompAction, prev_applied: bool): bool =
    match act {
      | CScores(p) => and {
          (not(prev.secure) and p.gen != prev.gen) implies (st == prev and not(eff.apply) and not(eff.second) and not(eff.accepted)),
          eff.apply implies not(prev_applied),
          (prev.refined == prev.gen and prev.gen != 0) implies (not(eff.apply) and not(eff.second) and not(eff.accepted)),
          (not(prev.secure) and prev.held and prev.mode != m::Mode_Empty and prev.mode != m::Mode_Choose and
           p.gen != 0 and p.gen == prev.gen and prev.refined != prev.gen and
           not(prev.mode == m::Mode_Edit and prev.escaped)) implies and {
            st.refined == st.gen, not(st.held), st.has_result, eff.accepted,
            if (prev.mode == m::Mode_Edit and not(prev.live)) not(eff.apply) else eff.apply,
          },
          (not(prev.secure) and prev.mode == m::Mode_Choose) implies (st == prev and not(eff.apply) and not(eff.second) and not(eff.accepted)),
          (not(prev.live) and prev.mode == m::Mode_Edit) implies not(eff.apply),
        }
      | CAddGenerated(p) => and {
          (not(prev.secure) and p.gen != prev.gen) implies (st == prev and not(eff.apply) and not(eff.second) and not(eff.accepted)),
          not(eff.apply),
          (prev.refined == prev.gen and prev.gen != 0) implies not(eff.accepted),
          (not(prev.secure) and prev.mode == m::Mode_Choose) implies (st == prev and not(eff.apply) and not(eff.second) and not(eff.accepted)),
        }
      | CTypeKana(_) => (not(st.live) and st.mode == m::Mode_Edit) implies not(eff.convert)
      | CReplaceLast => (not(st.live) and st.mode == m::Mode_Edit) implies not(eff.convert)
      | CSetLive(on) => (not(prev.secure) and prev.live and not(on) and prev.mode == m::Mode_Edit) implies eff.show_raw
      | _ => true
    }

  pure def step_state_ok(prev: m::Compose, st: m::Compose, eff: m::Effect, act: CompAction): bool = and {
    st.settled < prev.settled implies match act {
      | CErase => true | CEnter => true | CFinish => true | CTrim(_) => true
      | CEscape => true | CAbortMark => true | CSetSecure(on) => on
      | CTypeKana(_) => eff.insert > 0 | _ => false
    },
    st.secure implies (not(eff.request) and not(eff.convert)),
    prev.secure implies match act {
      | CSetSecure(on) => on implies eff.pass
      | _ => not(eff.request) and not(eff.convert) and eff.pass
    },
    eff.request implies (st.gen != prev.gen and st.gen != 0 and st.refined == 0 and not(st.held)),
    match act {
      | CAddGenerated(_) => not(eff.apply) and not(eff.second)
      | CEnter =>
          (not(prev.secure) and prev.mode == m::Mode_Choose) implies (
            if (prev.pending_insert > 0) {
              st == prev and eff.insert == 0 and not(eff.close_list) and eff.keep == prev.reading
            } else {
              st.mode == m::Mode_Empty and st.reading == 0 and st.settled == 0 and
              st.pending_insert == prev.reading and st.pending_undo and st.refined == prev.gen and
              not(st.held) and not(st.has_result) and not(st.escaped) and st.gen_cands == 0 and
              eff.insert == prev.reading and eff.close_list and eff.cancel and not(eff.pass)
            }
          )
      | _ => true
    },
  }

  pure def contract_type_kana(prev: m::Compose, st: m::Compose, eff: m::Effect, n: int): bool =
    if (prev.secure) (st == prev and eff == { ...EMPTY_EFF, pass: true })
    else if (n == 0 or n > m::MAX_READING) (st == prev and eff == { ...EMPTY_EFF, keep: prev.reading })
    else {
      val commit_first = prev.mode == m::Mode_Convert or prev.mode == m::Mode_Choose or n > m::MAX_READING - prev.reading
      if (commit_first and prev.pending_insert > 0) (st == prev and eff == { ...EMPTY_EFF, keep: prev.reading })
      else {
        val exp_read = if (commit_first) n else prev.reading + n
        val exp_ins = if (commit_first) prev.reading else 0
        val exp_settled = if (commit_first) 0 else prev.settled
        val exp_pending = if (commit_first) prev.reading else prev.pending_insert
        st.mode == m::Mode_Edit and st.reading == exp_read and st.settled == exp_settled and
        st.gen == next_gen(prev.gen) and st.refined == 0 and not(st.held) and not(st.has_result) and
        not(st.escaped) and st.undo == 0 and not(st.undoing) and st.pending_insert == exp_pending and
        not(st.pending_undo) and st.gen_cands == 0 and
        eff == { insert: exp_ins, keep: exp_read, convert: prev.live and exp_read >= 2, request: exp_read >= 2,
                 second: false, apply: false, accepted: false, cancel: prev.reading > 0,
                 close_list: commit_first and prev.mode == m::Mode_Choose, pass: false, show_raw: false }
      }
    }

  pure def contract_erase(prev: m::Compose, st: m::Compose, eff: m::Effect): bool =
    if (prev.secure or prev.mode == m::Mode_Empty) (st == prev and eff == { ...EMPTY_EFF, pass: true })
    else {
      val nr = prev.reading - 1
      val ns = if (prev.settled > nr) nr else prev.settled
      st.reading == nr and st.settled == (if (nr == 0) 0 else ns) and
      st.mode == (if (nr == 0) m::Mode_Empty else m::Mode_Edit) and
      st.gen == (if (nr == 0) prev.gen else next_gen(prev.gen)) and
      st.refined == (if (nr == 0) prev.gen else 0) and
      not(st.held) and not(st.has_result) and not(st.escaped) and st.undo == 0 and not(st.undoing) and
      st.pending_insert == prev.pending_insert and st.pending_undo == prev.pending_undo and st.gen_cands == 0 and
      eff == { insert: 0, keep: nr, convert: nr > 0 and prev.live and nr >= 2, request: false,
               second: false, apply: false, accepted: false, cancel: true,
               close_list: prev.mode == m::Mode_Choose, pass: false, show_raw: false }
    }

  pure def contract_enter(prev: m::Compose, st: m::Compose, eff: m::Effect): bool =
    if (prev.secure or prev.mode == m::Mode_Empty) (st == prev and eff == { ...EMPTY_EFF, pass: true })
    else if (prev.pending_insert > 0) (st == prev and eff == { ...EMPTY_EFF, keep: prev.reading })
    else
      st.mode == m::Mode_Empty and st.reading == 0 and st.settled == 0 and st.undo == 0 and not(st.undoing) and
      st.pending_insert == prev.reading and st.pending_undo and st.refined == prev.gen and
      not(st.held) and not(st.has_result) and not(st.escaped) and st.gen_cands == 0 and
      eff == { ...EMPTY_EFF, insert: prev.reading, close_list: prev.mode == m::Mode_Choose, cancel: true }

  pure def contract_space(prev: m::Compose, st: m::Compose, eff: m::Effect): bool =
    if (prev.secure or prev.mode == m::Mode_Empty) (st == prev and eff == { ...EMPTY_EFF, pass: true })
    else if (prev.mode == m::Mode_Edit) (
      if (prev.live)
        st.mode == m::Mode_Choose and not(st.escaped) and not(st.held) and
        st.refined == (if (prev.held) prev.gen else prev.refined) and
        st.pending_insert == prev.pending_insert and st.pending_undo == prev.pending_undo and
        eff == { ...EMPTY_EFF, keep: prev.reading, convert: true, apply: prev.held, cancel: prev.held }
      else {
        val use_res = prev.held or (prev.refined == prev.gen and prev.has_result)
        st.mode == m::Mode_Convert and not(st.escaped) and not(st.held) and
        st.refined == (if (prev.held) prev.gen else prev.refined) and
        st.pending_insert == prev.pending_insert and st.pending_undo == prev.pending_undo and
        eff == { ...EMPTY_EFF, keep: prev.reading, convert: true, apply: use_res, cancel: prev.held }
      }
    )
    else if (prev.mode == m::Mode_Convert)
      st.mode == m::Mode_Choose and not(st.held) and
      st.refined == (if (prev.held) prev.gen else prev.refined) and
      st.pending_insert == prev.pending_insert and st.pending_undo == prev.pending_undo and
      eff == { ...EMPTY_EFF, keep: prev.reading, apply: prev.held, cancel: prev.held }
    else (st == prev and eff == { ...EMPTY_EFF, keep: prev.reading })

  pure def contract_escape(prev: m::Compose, st: m::Compose, eff: m::Effect): bool =
    if (prev.secure or prev.mode == m::Mode_Empty) (st == prev and eff == { ...EMPTY_EFF, pass: true })
    else if (prev.mode == m::Mode_Choose)
      st.mode == (if (prev.live) m::Mode_Edit else m::Mode_Convert) and
      st.pending_insert == prev.pending_insert and st.pending_undo == prev.pending_undo and
      eff == { ...EMPTY_EFF, keep: prev.reading, close_list: true }
    else if (prev.mode == m::Mode_Convert or (prev.live and not(prev.escaped)))
      st.mode == m::Mode_Edit and st.settled == 0 and st.refined == prev.gen and
      not(st.held) and not(st.has_result) and st.escaped and
      st.pending_insert == prev.pending_insert and st.pending_undo == prev.pending_undo and st.gen_cands == 0 and
      eff == { ...EMPTY_EFF, keep: prev.reading, cancel: true }
    else
      st.mode == m::Mode_Empty and st.reading == 0 and st.settled == 0 and st.refined == prev.gen and
      not(st.held) and not(st.has_result) and not(st.escaped) and st.undo == 0 and not(st.undoing) and
      st.pending_insert == prev.pending_insert and st.pending_undo == prev.pending_undo and
      eff == { ...EMPTY_EFF, cancel: true }

  pure def contract_trim(prev: m::Compose, st: m::Compose, eff: m::Effect, b: int): bool =
    if (prev.secure) (st == prev and eff == { ...EMPTY_EFF, pass: true })
    else if (prev.mode != m::Mode_Edit or prev.pending_insert > 0 or b == 0 or b > prev.reading)
      (st == prev and eff == { ...EMPTY_EFF, keep: prev.reading })
    else {
      val nr = prev.reading - b
      val ns = if (prev.settled > b) prev.settled - b else 0
      st.reading == nr and st.settled == (if (nr == 0) 0 else ns) and
      st.mode == (if (nr == 0) m::Mode_Empty else m::Mode_Edit) and
      st.gen == (if (nr == 0) prev.gen else next_gen(prev.gen)) and
      st.refined == (if (nr == 0) prev.gen else 0) and
      not(st.held) and not(st.has_result) and not(st.escaped) and st.undo == 0 and not(st.undoing) and
      st.pending_insert == b and not(st.pending_undo) and st.gen_cands == 0 and
      eff == { insert: b, keep: nr, convert: nr > 0 and prev.live and nr >= 2, request: nr > 0 and nr >= 2,
               second: false, apply: false, accepted: false, cancel: true, close_list: false, pass: false, show_raw: false }
    }

  pure def contract_scores(prev: m::Compose, st: m::Compose, eff: m::Effect, g: int, ok_f: bool, ag_f: bool): bool =
    if (prev.secure) (st == prev and eff == { ...EMPTY_EFF, pass: true })
    else if (prev.mode == m::Mode_Empty or prev.mode == m::Mode_Choose or g == 0 or g != prev.gen or prev.refined == prev.gen)
      (st == prev and eff == { ...EMPTY_EFF, keep: prev.reading })
    else if (not(prev.held) and ok_f and ag_f)
      st.held and st.has_result and st.refined == prev.refined and st.gen_cands == prev.gen_cands and
      eff == { ...EMPTY_EFF, keep: prev.reading, second: true, accepted: true }
    else {
      val have_res = ok_f or prev.held
      val show_now = have_res and not(prev.mode == m::Mode_Edit and not(prev.live))
      st.refined == prev.gen and not(st.held) and st.has_result == have_res and st.gen_cands == prev.gen_cands and
      eff == { ...EMPTY_EFF, keep: prev.reading, apply: show_now, accepted: true }
    }

  pure def contract_undo_done(prev: m::Compose, st: m::Compose, eff: m::Effect, ok_f: bool): bool =
    if (prev.secure) (st == prev and eff == { ...EMPTY_EFF, pass: true })
    else if (not(prev.undoing) or prev.mode != m::Mode_Empty or prev.undo == 0 or prev.undo > m::MAX_READING)
      (not(st.undoing) and eff == { ...EMPTY_EFF, keep: prev.reading })
    else if (not(ok_f))
      (st.undo == 0 and not(st.undoing) and st.mode == m::Mode_Empty and eff == EMPTY_EFF)
    else
      st.mode == m::Mode_Edit and st.reading == prev.undo and st.settled == 0 and st.undo == 0 and
      not(st.undoing) and not(st.escaped) and st.gen == next_gen(prev.gen) and st.refined == 0 and
      not(st.held) and not(st.has_result) and st.pending_insert == 0 and not(st.pending_undo) and
      eff == { ...EMPTY_EFF, keep: prev.undo, convert: prev.live and prev.undo >= 2, request: prev.undo >= 2, accepted: true }

  pure def contract_set_secure(prev: m::Compose, st: m::Compose, eff: m::Effect, on: bool): bool =
    if (on) {
      val exp_ins = if (prev.pending_insert == 0) prev.reading else 0
      st.secure and st.mode == m::Mode_Empty and st.reading == 0 and st.settled == 0 and not(st.escaped) and
      st.undo == 0 and not(st.undoing) and st.pending_insert == 0 and not(st.pending_undo) and
      eff == { ...EMPTY_EFF, insert: exp_ins, close_list: prev.reading > 0 and prev.mode == m::Mode_Choose, cancel: prev.reading > 0, pass: true }
    } else (not(st.secure) and eff == { ...EMPTY_EFF, keep: prev.reading })

  pure def contract_set_live(prev: m::Compose, st: m::Compose, eff: m::Effect, on: bool): bool =
    if (prev.secure) (st.live == on and eff == { ...EMPTY_EFF, pass: true })
    else if (prev.live == on) (st == prev and eff == { ...EMPTY_EFF, keep: prev.reading })
    else if (prev.mode == m::Mode_Empty) (st.live == on and eff == EMPTY_EFF)
    else if (on and prev.mode == m::Mode_Convert) (st.live and st.mode == m::Mode_Edit and eff == { ...EMPTY_EFF, keep: prev.reading, convert: prev.reading >= 2 })
    else if (on and prev.mode == m::Mode_Edit and not(prev.escaped))
      (st.live and eff == { ...EMPTY_EFF, keep: prev.reading, convert: prev.reading >= 2, apply: prev.refined == prev.gen and prev.has_result })
    else if (not(on) and prev.mode == m::Mode_Edit)
      (not(st.live) and st.mode == m::Mode_Edit and eff == { ...EMPTY_EFF, keep: prev.reading, show_raw: true })
    else (st.live == on and eff == { ...EMPTY_EFF, keep: prev.reading })

  var st: m::Compose
  var g: CompGhost

  action init = {
    nondet k = Set(0, 1, 2, 3, 4, 5).oneOf()
    val z = init_compose(k)
    all {
      st' = z,
      g' = {
        text_balance: z.reading,
        applied_this_gen: false,
        undo_available: (k == 4),
        pending_enter: false,
        faulted: false,
        bad_scores: false,
        bad_state: false,
        bad_contract: false,
      },
    }
  }

  action do_type_kana = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    nondet n = Set(0, 1, 2, 64, 65).oneOf()
    val r = m::type_kana(s0, n)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val commit_first = s0.mode == m::Mode_Convert or s0.mode == m::Mode_Choose or (n <= m::MAX_READING and n > m::MAX_READING - s0.reading)
    val accepted = ok and not(s0.secure) and n > 0 and n <= m::MAX_READING and not(commit_first and s0.pending_insert > 0)
    val act = CTypeKana(n)
    all {
      st' = ns,
      g' = {
        text_balance: if (accepted) b0 + n else b0,
        applied_this_gen: if (accepted) false else g.applied_this_gen,
        undo_available: if (accepted) false else g.undo_available,
        pending_enter: if (accepted) false else g.pending_enter,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, act, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, act)),
        bad_contract: g.bad_contract or not(contract_type_kana(s0, ns, r.ret, n)),
      },
    }
  }

  action do_erase = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val r = m::erase(s0)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val did = ok and not(s0.secure) and s0.mode != m::Mode_Empty
    all {
      st' = ns,
      g' = {
        text_balance: if (did) b0 - 1 else b0,
        applied_this_gen: if (did) false else g.applied_this_gen,
        undo_available: if (did) false else g.undo_available,
        pending_enter: g.pending_enter,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CErase, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CErase)),
        bad_contract: g.bad_contract or not(contract_erase(s0, ns, r.ret)),
      },
    }
  }

  action do_enter = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val r = m::enter(s0)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val staged = ok and not(s0.secure) and s0.mode != m::Mode_Empty and s0.pending_insert == 0
    all {
      st' = ns,
      g' = {
        text_balance: b0,
        applied_this_gen: g.applied_this_gen,
        undo_available: if (staged) false else g.undo_available,
        pending_enter: if (staged) true else g.pending_enter,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CEnter, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CEnter)),
        bad_contract: g.bad_contract or not(contract_enter(s0, ns, r.ret)),
      },
    }
  }

  action do_space = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val r = m::space(s0)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    all {
      st' = ns,
      g' = {
        text_balance: b0,
        applied_this_gen: g.applied_this_gen or (ok and r.ret.apply),
        undo_available: g.undo_available,
        pending_enter: g.pending_enter,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CSpace, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CSpace)),
        bad_contract: g.bad_contract or not(contract_space(s0, ns, r.ret)),
      },
    }
  }

  action do_choose = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val r = m::choose(s0)
    val ns = if (r.fault) s0 else r.st
    val c_ok =
      if (s0.secure) (ns == s0 and r.ret == { ...EMPTY_EFF, pass: true })
      else if (s0.mode != m::Mode_Choose) (ns == s0 and r.ret == { ...EMPTY_EFF, keep: s0.reading })
      else (ns.mode == (if (s0.live) m::Mode_Edit else m::Mode_Convert) and ns.refined == s0.gen and not(ns.held) and not(ns.escaped) and ns.pending_insert == s0.pending_insert and ns.pending_undo == s0.pending_undo and r.ret == { ...EMPTY_EFF, keep: s0.reading, cancel: true, close_list: true })
    all {
      st' = ns,
      g' = {
        ...g, text_balance: b0, faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CChoose, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CChoose)),
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action do_escape = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val r = m::escape(s0)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val cleared = ok and not(s0.secure) and s0.mode == m::Mode_Edit and (not(s0.live) or s0.escaped)
    all {
      st' = ns,
      g' = {
        ...g,
        text_balance: if (cleared) b0 - s0.reading else b0,
        undo_available: if (cleared) false else g.undo_available,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CEscape, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CEscape)),
        bad_contract: g.bad_contract or not(contract_escape(s0, ns, r.ret)),
      },
    }
  }

  action do_finish = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val r = m::finish(s0)
    val ns = if (r.fault) s0 else r.st
    val c_ok =
      if (s0.secure) (ns.undo == 0 and not(ns.undoing) and not(ns.pending_undo) and r.ret == { ...EMPTY_EFF, pass: true })
      else if (s0.mode == m::Mode_Empty or s0.pending_insert > 0) (ns.undo == 0 and not(ns.undoing) and not(ns.pending_undo) and ns.mode == s0.mode and ns.reading == s0.reading and ns.pending_insert == s0.pending_insert and r.ret == { ...EMPTY_EFF, keep: s0.reading })
      else (ns.mode == m::Mode_Empty and ns.reading == 0 and ns.settled == 0 and ns.undo == 0 and not(ns.undoing) and ns.pending_insert == s0.reading and not(ns.pending_undo) and ns.refined == s0.gen and not(ns.held) and not(ns.has_result) and not(ns.escaped) and ns.gen_cands == 0 and r.ret == { ...EMPTY_EFF, insert: s0.reading, close_list: s0.mode == m::Mode_Choose, cancel: true })
    all {
      st' = ns,
      g' = {
        ...g, text_balance: b0, undo_available: false, pending_enter: false,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CFinish, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CFinish)),
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action do_settle = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    nondet b = Set(0, 1, 2, s0.settled + 1, s0.reading, s0.reading + 1).oneOf()
    val r = m::settle(s0, b)
    val ns = if (r.fault) s0 else r.st
    val can_settle = s0.mode == m::Mode_Edit and s0.live and not(s0.escaped) and b > s0.settled and b <= s0.reading
    val c_ok =
      if (s0.secure) (ns == s0 and r.ret == { ...EMPTY_EFF, pass: true })
      else (ns.settled == (if (can_settle) b else s0.settled) and ns.pending_insert == s0.pending_insert and ns.pending_undo == s0.pending_undo and r.ret == { ...EMPTY_EFF, keep: s0.reading })
    all {
      st' = ns,
      g' = {
        ...g, text_balance: b0, faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CSettle(b), g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CSettle(b))),
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action do_trim = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    nondet b = Set(0, 1, s0.reading, s0.reading + 1).oneOf()
    val r = m::trim(s0, b)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val trimmed = ok and not(s0.secure) and s0.mode == m::Mode_Edit and s0.pending_insert == 0 and b > 0 and b <= s0.reading
    all {
      st' = ns,
      g' = {
        ...g,
        text_balance: b0,
        applied_this_gen: if (trimmed) false else g.applied_this_gen,
        undo_available: if (trimmed) false else g.undo_available,
        pending_enter: if (trimmed) false else g.pending_enter,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CTrim(b), g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CTrim(b))),
        bad_contract: g.bad_contract or not(contract_trim(s0, ns, r.ret, b)),
      },
    }
  }

  action do_commit_done = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    nondet status = Set(m::Commit_Result_Confirmed, m::Commit_Result_Failed, m::Commit_Result_Unknown).oneOf()
    val r = m::commit_done(s0, status)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val active = ok and not(s0.secure) and s0.pending_insert > 0
    val confirmed = active and status == m::Commit_Result_Confirmed
    val unknown = active and status == m::Commit_Result_Unknown
    val exp_undo = if (status == m::Commit_Result_Confirmed and s0.pending_undo) s0.pending_insert else 0
    val c_ok =
      if (s0.secure) (ns == s0 and r.ret == { ...EMPTY_EFF, pass: true })
      else if (s0.pending_insert == 0 or status == m::Commit_Result_Failed) (ns == s0 and r.ret == { ...EMPTY_EFF, keep: s0.reading })
      else (ns.mode == s0.mode and ns.reading == s0.reading and ns.settled == s0.settled and ns.gen == s0.gen and ns.refined == s0.refined and ns.held == s0.held and ns.has_result == s0.has_result and ns.escaped == s0.escaped and ns.undo == exp_undo and not(ns.undoing) and ns.pending_insert == 0 and not(ns.pending_undo) and r.ret == { ...EMPTY_EFF, keep: s0.reading })
    all {
      st' = ns,
      g' = {
        ...g,
        text_balance: if (confirmed or unknown) b0 - s0.pending_insert else b0,
        undo_available: if (confirmed) g.pending_enter else if (unknown) false else g.undo_available,
        pending_enter: if (confirmed or unknown) false else g.pending_enter,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CCommitDone(status), g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CCommitDone(status))),
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action do_scores = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val stale_gen = if (s0.gen > 0) s0.gen - 1 else 0
    nondet gg = Set(0, stale_gen, s0.gen).oneOf()
    nondet ok_f = Set(true, false).oneOf()
    nondet ag_f = Set(true, false).oneOf()
    val r = m::scores(s0, gg, ok_f, ag_f)
    val no_f = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val act = CScores({ gen: gg, ok: ok_f, again: ag_f })
    all {
      st' = ns,
      g' = {
        ...g, text_balance: b0,
        applied_this_gen: g.applied_this_gen or (no_f and r.ret.apply),
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, act, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, act)),
        bad_contract: g.bad_contract or not(contract_scores(s0, ns, r.ret, gg, ok_f, ag_f)),
      },
    }
  }

  action do_add_generated = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val stale_gen = if (s0.gen > 0) s0.gen - 1 else 0
    nondet gg = Set(stale_gen, s0.gen).oneOf()
    nondet c = Set(0, 1, m::MAX_GEN_CANDS + 1).oneOf()
    val r = m::add_generated(s0, gg, c)
    val ns = if (r.fault) s0 else r.st
    val act = CAddGenerated({ gen: gg, count: c })
    val c_ok =
      if (s0.secure) (ns == s0 and r.ret == { ...EMPTY_EFF, pass: true })
      else if (s0.mode == m::Mode_Empty or s0.mode == m::Mode_Choose or gg == 0 or gg != s0.gen or s0.refined == s0.gen or c == 0 or c > m::MAX_GEN_CANDS or s0.gen_cands > 0)
        (ns == s0 and r.ret == { ...EMPTY_EFF, keep: s0.reading })
      else (ns == { ...s0, gen_cands: c } and r.ret == { ...EMPTY_EFF, keep: s0.reading, accepted: true })
    all {
      st' = ns,
      g' = {
        ...g, text_balance: b0, faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, act, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, act)),
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action do_pending_edit = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val r = m::pending_edit(s0)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val active = ok and not(s0.secure) and s0.mode != m::Mode_Empty
    val c_ok =
      if (s0.secure) (ns == s0 and r.ret == { ...EMPTY_EFF, pass: true })
      else if (s0.mode == m::Mode_Empty) (ns == s0 and r.ret == EMPTY_EFF)
      else (ns.mode == s0.mode and ns.reading == s0.reading and ns.settled == s0.settled and ns.gen == next_gen(s0.gen) and ns.refined == 0 and not(ns.held) and not(ns.has_result) and ns.escaped == s0.escaped and ns.undo == s0.undo and ns.undoing == s0.undoing and ns.pending_insert == s0.pending_insert and ns.pending_undo == s0.pending_undo and ns.gen_cands == 0 and r.ret == { ...EMPTY_EFF, keep: s0.reading, cancel: true })
    all {
      st' = ns,
      g' = {
        ...g, text_balance: b0,
        applied_this_gen: if (active) false else g.applied_this_gen,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CPendingEdit, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CPendingEdit)),
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action do_undo_begin = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val r = m::undo_begin(s0)
    val ns = if (r.fault) s0 else r.st
    val c_ok =
      if (s0.secure) (ns == s0 and r.ret == { ...EMPTY_EFF, pass: true })
      else if (s0.mode != m::Mode_Empty or s0.undo == 0 or s0.undoing) (ns == s0 and r.ret == { ...EMPTY_EFF, keep: s0.reading })
      else (ns.undoing and r.ret == { ...EMPTY_EFF, keep: s0.undo, accepted: true })
    all {
      st' = ns,
      g' = {
        ...g, text_balance: b0, faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CUndoBegin, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CUndoBegin)),
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action do_undo_done = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    nondet ok_f = Set(true, false).oneOf()
    val r = m::undo_done(s0, ok_f)
    val no_f = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val did_try = no_f and not(s0.secure) and s0.undoing and s0.mode == m::Mode_Empty and s0.undo > 0 and s0.undo <= m::MAX_READING
    val did_restore = did_try and ok_f
    all {
      st' = ns,
      g' = {
        ...g,
        text_balance: if (did_restore) b0 + s0.undo else b0,
        applied_this_gen: if (did_restore) false else g.applied_this_gen,
        undo_available: if (did_try) false else g.undo_available,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CUndoDone(ok_f), g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CUndoDone(ok_f))),
        bad_contract: g.bad_contract or not(contract_undo_done(s0, ns, r.ret, ok_f)),
      },
    }
  }

  action do_set_secure = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    nondet on = Set(true, false).oneOf()
    val r = m::set_secure(s0, on)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val drop_pending = ok and on and s0.pending_insert > 0
    val sub = (if (ok) r.ret.insert else 0) + (if (drop_pending) s0.pending_insert + s0.reading else 0)
    all {
      st' = ns,
      g' = {
        ...g,
        text_balance: b0 - sub,
        undo_available: if (ok and on) false else g.undo_available,
        pending_enter: if (ok and on) false else g.pending_enter,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CSetSecure(on), g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CSetSecure(on))),
        bad_contract: g.bad_contract or not(contract_set_secure(s0, ns, r.ret, on)),
      },
    }
  }

  action do_set_live = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    nondet on = Set(true, false).oneOf()
    val r = m::set_live(s0, on)
    val ns = if (r.fault) s0 else r.st
    all {
      st' = ns,
      g' = {
        ...g, text_balance: b0, faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CSetLive(on), g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CSetLive(on))),
        bad_contract: g.bad_contract or not(contract_set_live(s0, ns, r.ret, on)),
      },
    }
  }

  action do_cancel_undo = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val r = m::cancel_undo(s0)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val active = ok and not(s0.secure)
    val c_ok =
      if (s0.secure) (ns == s0 and r.ret == { ...EMPTY_EFF, pass: true })
      else (ns.mode == s0.mode and ns.live == s0.live and ns.secure == s0.secure and ns.reading == s0.reading and ns.settled == s0.settled and ns.gen == s0.gen and ns.refined == s0.refined and ns.held == s0.held and ns.has_result == s0.has_result and ns.escaped == s0.escaped and ns.undo == 0 and not(ns.undoing) and ns.pending_insert == s0.pending_insert and not(ns.pending_undo) and r.ret == { ...EMPTY_EFF, keep: s0.reading })
    all {
      st' = ns,
      g' = {
        ...g, text_balance: b0,
        undo_available: if (active) false else g.undo_available,
        pending_enter: if (active) false else g.pending_enter,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CCancelUndo, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CCancelUndo)),
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action do_abort_mark = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val r = m::abort_mark(s0)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val aborted = ok and not(s0.secure) and s0.mode != m::Mode_Empty and s0.pending_insert == 0
    val c_ok =
      if (s0.secure) (ns == s0 and r.ret == { ...EMPTY_EFF, pass: true })
      else if (s0.mode == m::Mode_Empty or s0.pending_insert > 0) (ns == s0 and r.ret == { ...EMPTY_EFF, keep: s0.reading })
      else (ns.mode == m::Mode_Empty and ns.reading == 0 and ns.settled == 0 and ns.gen == s0.gen and ns.refined == s0.gen and not(ns.held) and not(ns.has_result) and not(ns.escaped) and ns.undo == 0 and not(ns.undoing) and ns.pending_insert == 0 and not(ns.pending_undo) and r.ret == { ...EMPTY_EFF, close_list: s0.mode == m::Mode_Choose, cancel: true })
    all {
      st' = ns,
      g' = {
        ...g,
        text_balance: if (aborted) b0 - s0.reading else b0,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CAbortMark, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CAbortMark)),
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action do_replace_last = {
    val s0 = rebase_st(st)
    val b0 = rebase_bal(st, g.text_balance)
    val r = m::replace_last(s0)
    val ok = not(r.fault)
    val ns = if (r.fault) s0 else r.st
    val accepted = ok and not(s0.secure) and s0.mode == m::Mode_Edit and s0.reading > 0 and s0.settled < s0.reading
    val c_ok =
      if (s0.secure) (ns == s0 and r.ret == { ...EMPTY_EFF, pass: true })
      else if (s0.mode != m::Mode_Edit or s0.reading == 0 or s0.settled >= s0.reading) (ns == s0 and r.ret == { ...EMPTY_EFF, keep: s0.reading })
      else (ns.mode == m::Mode_Edit and ns.reading == s0.reading and ns.settled == s0.settled and ns.gen == next_gen(s0.gen) and ns.refined == 0 and not(ns.held) and not(ns.has_result) and not(ns.escaped) and ns.undo == 0 and not(ns.undoing) and ns.pending_insert == s0.pending_insert and not(ns.pending_undo) and ns.gen_cands == 0 and r.ret == { insert: 0, keep: s0.reading, convert: s0.live and s0.reading >= 2, request: s0.reading >= 2, second: false, apply: false, accepted: true, cancel: true, close_list: false, pass: false, show_raw: false })
    all {
      st' = ns,
      g' = {
        ...g, text_balance: b0,
        applied_this_gen: if (accepted) false else g.applied_this_gen,
        undo_available: if (accepted) false else g.undo_available,
        pending_enter: if (accepted) false else g.pending_enter,
        faulted: g.faulted or r.fault,
        bad_scores: g.bad_scores or not(step_scores_ok(s0, ns, r.ret, CReplaceLast, g.applied_this_gen)),
        bad_state: g.bad_state or not(step_state_ok(s0, ns, r.ret, CReplaceLast)),
        bad_contract: g.bad_contract or not(c_ok),
      },
    }
  }

  action step = any {
    do_type_kana, do_erase, do_enter, do_space, do_choose, do_escape,
    do_finish, do_settle, do_trim, do_commit_done, do_scores,
    do_add_generated, do_pending_edit, do_undo_begin, do_undo_done,
    do_set_secure, do_set_live, do_cancel_undo, do_abort_mark, do_replace_last,
  }

  val safe_contract = not(g.bad_contract)

  val safe_text = g.text_balance == st.reading + st.pending_insert

  val safe_scores = and {
    not(g.faulted),
    not(g.bad_scores),
    st.pending_insert == 0 implies not(st.pending_undo),
    st.pending_undo == g.pending_enter,
    st.pending_undo implies (st.pending_insert > 0 and st.mode == m::Mode_Empty and st.reading == 0 and not(st.secure)),
    st.pending_insert > 0 implies (st.undo == 0 and not(st.undoing)),
    (st.refined == st.gen and st.gen != 0) implies not(st.held),
  }

  val safe_state = and {
    not(g.bad_state),
    st.settled <= st.reading,
    (st.mode == m::Mode_Empty) == (st.reading == 0),
    st.mode == m::Mode_Empty implies (st.settled == 0 and not(st.held) and not(st.has_result) and not(st.escaped) and st.gen_cands == 0),
    st.secure implies (st.mode == m::Mode_Empty and st.reading == 0 and st.pending_insert == 0 and not(st.pending_undo) and st.gen_cands == 0),
    st.undo > 0 implies (g.undo_available and st.pending_insert == 0 and st.mode == m::Mode_Empty and not(st.secure)),
    st.undoing implies (st.undo > 0 and st.pending_insert == 0 and st.mode == m::Mode_Empty and not(st.secure)),
    st.reading <= m::MAX_READING and st.reading >= 0 and st.settled >= 0 and st.undo <= m::MAX_READING and st.pending_insert <= m::MAX_READING and st.pending_insert >= 0 and st.gen_cands >= 0 and st.gen_cands <= m::MAX_GEN_CANDS,
    st.gen_cands > 0 implies st.gen != 0,
  }

  val safe = and {
    safe_contract,
    safe_text,
    safe_scores,
    safe_state,
  }
}

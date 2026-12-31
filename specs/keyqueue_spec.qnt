// Formal specification for konbu:core/keyqueue (bounded FIFO key queue and callback serialization).
//
// Contains:
//   - `keyqueue_common`: shared pure helpers and queue-kind conversions.
//   - `keyqueue_spec`: full simulation, witness, fault-probe, and replay specification
//     with exact List-based FIFO queue and document trace.
//   - `keyqueue_check_spec`: finite-state exhaustive Veil verification module proving
//     all invariants over all reachable states (FIFO ordering, key conservation, no
//     unsafe pass-through, bounds, reserved lifecycle slots, no arithmetic faults,
//     and exact transition contracts for all 11 procedures).
//   - `keyqueue_old_spec`: pre-0.1.6 non-deferring variant that MUST be refuted.

module keyqueue_common {
  import keyqueue as m from "./extracted/keyqueue"

  pure def kind_of(k: int): m::Event_Kind =
    if (k == 0) m::Event_Kind_Key
    else if (k == 1) m::Event_Kind_Commit
    else if (k == 2) m::Event_Kind_Mode
    else if (k == 3) m::Event_Kind_Activate
    else if (k == 4) m::Event_Kind_Deactivate
    else if (k == 5) m::Event_Kind_Secure_Check
    else m::Event_Kind_Start_Check

  pure def make_init_state(mode: int): m::State =
    if (mode == 0) {
      key_cap: 2, total_cap: 4, drain_limit: 2,
      len: 0, key_count: 0,
      active: false, pending_active: false, activating: false,
      closing: false, closed: false,
      call_open: false, can_compose: false, draining: false, drain_ops: 0,
    } else if (mode == 1) {
      key_cap: 2, total_cap: 4, drain_limit: 2,
      len: 0, key_count: 0,
      active: true, pending_active: true, activating: false,
      closing: false, closed: false,
      call_open: false, can_compose: false, draining: false, drain_ops: 0,
    } else {
      key_cap: 3, total_cap: 5, drain_limit: 3,
      len: 0, key_count: 0,
      active: true, pending_active: true, activating: false,
      closing: false, closed: false,
      call_open: false, can_compose: false, draining: false, drain_ops: 0,
    }

  pure def list_final_active(qs: List[int], base: bool): bool =
    qs.foldl(base, (acc, k) => if (k == 3) true else if (k == 4) false else acc)

  pure def list_drop_keys(qs: List[int]): List[int] =
    qs.select(k => k != 0)

  pure def list_drop_key_ids(qs: List[int], ids: List[int]): List[int] =
    range(0, qs.length()).foldl([], (acc, i) => if (qs[i] != 0) acc.append(ids[i]) else acc)

  pure def list_key_count(qs: List[int]): int =
    qs.foldl(0, (acc, k) => if (k == 0) acc + 1 else acc)

  pure def is_strictly_increasing(xs: List[int]): bool =
    xs.indices().forall(i => i == 0 or xs[i - 1] < xs[i])
}

// ============================================================================
// Simulation, witness, fault-probe, and native replay specification
// ============================================================================
module keyqueue_spec {
  import keyqueue as m from "./extracted/keyqueue"
  import keyqueue_common.*

  type Action =
    | Init(int)
    | KeyArrive({ secure_now: bool, has_comp: bool, idle_passthrough: bool })
    | EventArrive(int)
    | BeginCallback(bool)
    | DeliverUnconsumed({ consumed: bool, secure: bool })
    | BeginDrain
    | Pop(int)
    | EndCallback
    | Resume
    | DropKeysSecure
    | ClearForClose(bool)
    | SetActive({ active: bool, final_active: bool })

  var st: m::State
  var prev: m::State
  var last: Action
  var faulted: bool
  var steps: int

  // Observables of the last transition result (checked by replay too)
  var last_key_decision: m::Key_Action
  var last_key_drop: bool
  var last_key_dropped: int
  var last_key_push_sec: bool
  var last_key_resume: bool
  var last_ev_decision: m::Event_Action
  var last_ev_resume: bool
  var last_bool_out: bool
  var last_pop_out: m::Pop_Action
  var last_u16_out: int

  // Ghost model of real FIFO ring buffer, active key, document, and accounting
  var q_kinds: List[int]
  var q_ids: List[int]
  var arrived: int
  var cur_key: int
  var late_key: int
  var doc: List[int]
  var passed_secure: int
  var passed_closed: int
  var dropped_overflow: int
  var dropped_secure: int
  var dropped_close: int
  var has_comp_env: bool
  var roman_mode: bool

  // Witness latches
  var saw_full_queue: bool
  var saw_reserved_slot_used: bool
  var saw_hit_drain_limit: bool
  var saw_resume_after_limit: bool
  var saw_secure_wipe: bool
  var saw_close_during_drain: bool
  var saw_unconsumed_before_queued: bool
  var saw_commit_between_keys: bool
  var saw_mode_between_keys: bool
  var saw_activate_queues_key: bool
  var saw_close_drop_in_comp: bool

  action init = {
    nondet init_mode = Set(0, 1, 2).oneOf()
    val z = make_init_state(init_mode)
    all {
      st' = z,
      prev' = z,
      last' = Init(init_mode),
      faulted' = false,
      steps' = 0,
      last_key_decision' = m::Key_Action_Pass_Through,
      last_key_drop' = false,
      last_key_dropped' = 0,
      last_key_push_sec' = false,
      last_key_resume' = false,
      last_ev_decision' = m::Event_Action_Ignore,
      last_ev_resume' = false,
      last_bool_out' = false,
      last_pop_out' = m::Pop_Action_Empty,
      last_u16_out' = 0,
      q_kinds' = [],
      q_ids' = [],
      arrived' = 0,
      cur_key' = 0,
      late_key' = 0,
      doc' = [],
      passed_secure' = 0,
      passed_closed' = 0,
      dropped_overflow' = 0,
      dropped_secure' = 0,
      dropped_close' = 0,
      has_comp_env' = false,
      roman_mode' = false,
      saw_full_queue' = false,
      saw_reserved_slot_used' = false,
      saw_hit_drain_limit' = false,
      saw_resume_after_limit' = false,
      saw_secure_wipe' = false,
      saw_close_during_drain' = false,
      saw_unconsumed_before_queued' = false,
      saw_commit_between_keys' = false,
      saw_mode_between_keys' = false,
      saw_activate_queues_key' = false,
      saw_close_drop_in_comp' = false,
    }
  }

  action do_key_arrive = {
    nondet sec = Set(false, false, false, true).oneOf()
    nondet idle_pt = Set(false, true).oneOf()
    val hc = has_comp_env
    val r = m::key_arrive(st, sec, hc, idle_pt or roman_mode)
    val ip = idle_pt or roman_mode
    val ok = not(r.fault)
    val kid = arrived + 1
    val is_work = ok and r.ret.decision == m::Key_Action_Work_Now
    val is_enq = ok and r.ret.decision == m::Key_Action_Enqueue
    val is_ovf = ok and r.ret.decision == m::Key_Action_Overflow
    val is_drop_c = ok and r.ret.decision == m::Key_Action_Drop_Close
    val is_pass = ok and r.ret.decision == m::Key_Action_Pass_Through
    val is_sec_pass = is_pass and not(st.closed) and not(st.closing) and (st.call_open or st.activating or st.len > 0) and sec
    val is_close_pass = is_pass and (st.closed or st.closing)
    val is_doc_pass = is_pass and not(is_sec_pass) and not(is_close_pass)
    val qk_after_wipe = if (is_sec_pass) list_drop_keys(q_kinds) else q_kinds
    val qi_after_wipe = if (is_sec_pass) list_drop_key_ids(q_kinds, q_ids) else q_ids
    val next_qk =
      if (is_enq) q_kinds.append(0)
      else if (is_sec_pass and r.ret.push_secure) qk_after_wipe.append(5)
      else qk_after_wipe
    val next_qi =
      if (is_enq) q_ids.append(kid)
      else if (is_sec_pass and r.ret.push_secure) qi_after_wipe.append(0)
      else qi_after_wipe
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KeyArrive({ secure_now: sec, has_comp: hc, idle_passthrough: ip }),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_key_decision' = r.ret.decision,
      last_key_drop' = r.ret.drop_keys,
      last_key_dropped' = r.ret.dropped_keys,
      last_key_push_sec' = r.ret.push_secure,
      last_key_resume' = r.ret.resume_drain,
      last_ev_decision' = m::Event_Action_Ignore,
      last_ev_resume' = false,
      last_bool_out' = false,
      last_pop_out' = m::Pop_Action_Empty,
      last_u16_out' = 0,
      q_kinds' = next_qk,
      q_ids' = next_qi,
      arrived' = if (ok) kid else arrived,
      cur_key' = if (is_work) kid else cur_key,
      late_key' = late_key,
      doc' = if (is_doc_pass) doc.append(kid) else doc,
      passed_secure' = if (is_sec_pass) passed_secure + 1 else passed_secure,
      passed_closed' = if (is_close_pass) passed_closed + 1 else passed_closed,
      dropped_overflow' = if (is_ovf) dropped_overflow + 1 else dropped_overflow,
      dropped_secure' = if (is_sec_pass) dropped_secure + r.ret.dropped_keys else dropped_secure,
      dropped_close' = if (is_drop_c) dropped_close + 1 else dropped_close,
      has_comp_env' = if (is_work and not(roman_mode) and not(idle_pt)) true else has_comp_env,
      roman_mode' = roman_mode,
      saw_full_queue' = (saw_full_queue or (is_ovf and st.key_count == st.key_cap)),
      saw_reserved_slot_used' = saw_reserved_slot_used,
      saw_hit_drain_limit' = saw_hit_drain_limit,
      saw_resume_after_limit' = saw_resume_after_limit,
      saw_secure_wipe' = (saw_secure_wipe or (is_sec_pass and r.ret.dropped_keys > 0)),
      saw_close_during_drain' = saw_close_during_drain,
      saw_unconsumed_before_queued' = saw_unconsumed_before_queued,
      saw_commit_between_keys' = saw_commit_between_keys,
      saw_mode_between_keys' = saw_mode_between_keys,
      saw_activate_queues_key' = (saw_activate_queues_key or (is_enq and st.activating)),
      saw_close_drop_in_comp' = (saw_close_drop_in_comp or is_drop_c),
    }
  }

  action do_event_arrive = {
    nondet k = Set(0, 1, 2, 3, 4, 5, 6).oneOf()
    val r = m::event_arrive(st, kind_of(k))
    val ok = not(r.fault)
    val is_enq = ok and r.ret.decision == m::Event_Action_Enqueue
    val is_work = ok and r.ret.decision == m::Event_Action_Work_Now
    val used_reserved = is_enq and st.key_count == st.key_cap and r.st.len > st.key_cap
    val next_comp =
      if (is_work and (k == 1 or k == 2 or k == 4 or k == 5)) false
      else has_comp_env
    val next_roman = if (is_work and k == 2) not(roman_mode) else roman_mode
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = EventArrive(k),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_key_decision' = m::Key_Action_Pass_Through,
      last_key_drop' = false,
      last_key_dropped' = 0,
      last_key_push_sec' = false,
      last_key_resume' = false,
      last_ev_decision' = r.ret.decision,
      last_ev_resume' = r.ret.resume_drain,
      last_bool_out' = false,
      last_pop_out' = m::Pop_Action_Empty,
      last_u16_out' = 0,
      q_kinds' = if (is_enq) q_kinds.append(k) else q_kinds,
      q_ids' = if (is_enq) q_ids.append(0) else q_ids,
      arrived' = arrived,
      cur_key' = cur_key,
      late_key' = late_key,
      doc' = doc,
      passed_secure' = passed_secure,
      passed_closed' = passed_closed,
      dropped_overflow' = dropped_overflow,
      dropped_secure' = dropped_secure,
      dropped_close' = dropped_close,
      has_comp_env' = next_comp,
      roman_mode' = next_roman,
      saw_full_queue' = saw_full_queue,
      saw_reserved_slot_used' = (saw_reserved_slot_used or used_reserved),
      saw_hit_drain_limit' = saw_hit_drain_limit,
      saw_resume_after_limit' = saw_resume_after_limit,
      saw_secure_wipe' = saw_secure_wipe,
      saw_close_during_drain' = saw_close_during_drain,
      saw_unconsumed_before_queued' = saw_unconsumed_before_queued,
      saw_commit_between_keys' = (saw_commit_between_keys or (is_enq and k == 1 and st.key_count > 0)),
      saw_mode_between_keys' = (saw_mode_between_keys or (is_enq and k == 2 and st.key_count > 0)),
      saw_activate_queues_key' = saw_activate_queues_key,
      saw_close_drop_in_comp' = saw_close_drop_in_comp,
    }
  }

  action do_begin_callback = {
    nondet cc = Set(false, true).oneOf()
    val r = m::begin_callback(st, cc)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = BeginCallback(cc),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_key_decision' = m::Key_Action_Pass_Through,
      last_key_drop' = false,
      last_key_dropped' = 0,
      last_key_push_sec' = false,
      last_key_resume' = false,
      last_ev_decision' = m::Event_Action_Ignore,
      last_ev_resume' = false,
      last_bool_out' = r.ret,
      last_pop_out' = m::Pop_Action_Empty,
      last_u16_out' = 0,
      q_kinds' = q_kinds,
      q_ids' = q_ids,
      arrived' = arrived,
      cur_key' = cur_key,
      late_key' = late_key,
      doc' = doc,
      passed_secure' = passed_secure,
      passed_closed' = passed_closed,
      dropped_overflow' = dropped_overflow,
      dropped_secure' = dropped_secure,
      dropped_close' = dropped_close,
      has_comp_env' = has_comp_env,
      roman_mode' = roman_mode,
      saw_full_queue' = saw_full_queue,
      saw_reserved_slot_used' = saw_reserved_slot_used,
      saw_hit_drain_limit' = saw_hit_drain_limit,
      saw_resume_after_limit' = saw_resume_after_limit,
      saw_secure_wipe' = saw_secure_wipe,
      saw_close_during_drain' = saw_close_during_drain,
      saw_unconsumed_before_queued' = saw_unconsumed_before_queued,
      saw_commit_between_keys' = saw_commit_between_keys,
      saw_mode_between_keys' = saw_mode_between_keys,
      saw_activate_queues_key' = saw_activate_queues_key,
      saw_close_drop_in_comp' = saw_close_drop_in_comp,
    }
  }

  // Complete an outer key call (or test deliver_unconsumed guard).
  action do_deliver_unconsumed = {
    nondet consumed = Set(false, true).oneOf()
    nondet sec = Set(false, false, true).oneOf()
    val r = m::deliver_unconsumed(st, consumed, sec)
    val ok = not(r.fault)
    val finish_cur = ok and cur_key != 0 and not(st.draining)
    val to_sec = finish_cur and not(consumed) and sec and not(st.closed) and not(st.closing)
    val to_close = finish_cur and (st.closed or st.closing) and not(consumed)
    val defer_late = finish_cur and not(to_sec) and not(to_close) and not(consumed) and not(r.ret) and st.len > 0
    val to_doc = finish_cur and not(to_sec) and not(to_close) and not(defer_late)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = DeliverUnconsumed({ consumed: consumed, secure: sec }),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_key_decision' = m::Key_Action_Pass_Through,
      last_key_drop' = false,
      last_key_dropped' = 0,
      last_key_push_sec' = false,
      last_key_resume' = false,
      last_ev_decision' = m::Event_Action_Ignore,
      last_ev_resume' = false,
      last_bool_out' = r.ret,
      last_pop_out' = m::Pop_Action_Empty,
      last_u16_out' = 0,
      q_kinds' = q_kinds,
      q_ids' = q_ids,
      arrived' = arrived,
      cur_key' = if (finish_cur) 0 else cur_key,
      late_key' = if (defer_late) cur_key else late_key,
      doc' = if (to_doc) doc.append(cur_key) else doc,
      passed_secure' = if (to_sec) passed_secure + 1 else passed_secure,
      passed_closed' = if (to_close) passed_closed + 1 else passed_closed,
      dropped_overflow' = dropped_overflow,
      dropped_secure' = dropped_secure,
      dropped_close' = dropped_close,
      has_comp_env' = if (finish_cur and not(consumed)) false else has_comp_env,
      roman_mode' = roman_mode,
      saw_full_queue' = saw_full_queue,
      saw_reserved_slot_used' = saw_reserved_slot_used,
      saw_hit_drain_limit' = saw_hit_drain_limit,
      saw_resume_after_limit' = saw_resume_after_limit,
      saw_secure_wipe' = saw_secure_wipe,
      saw_close_during_drain' = saw_close_during_drain,
      saw_unconsumed_before_queued' = (saw_unconsumed_before_queued or (finish_cur and r.ret)),
      saw_commit_between_keys' = saw_commit_between_keys,
      saw_mode_between_keys' = saw_mode_between_keys,
      saw_activate_queues_key' = saw_activate_queues_key,
      saw_close_drop_in_comp' = saw_close_drop_in_comp,
    }
  }

  action do_begin_drain = {
    val r = m::begin_drain(st)
    val ok = not(r.fault)
    val started = ok and r.ret
    val finish_cur = started and cur_key != 0
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = BeginDrain,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_key_decision' = m::Key_Action_Pass_Through,
      last_key_drop' = false,
      last_key_dropped' = 0,
      last_key_push_sec' = false,
      last_key_resume' = false,
      last_ev_decision' = m::Event_Action_Ignore,
      last_ev_resume' = false,
      last_bool_out' = r.ret,
      last_pop_out' = m::Pop_Action_Empty,
      last_u16_out' = 0,
      q_kinds' = q_kinds,
      q_ids' = q_ids,
      arrived' = arrived,
      cur_key' = if (finish_cur) 0 else cur_key,
      late_key' = late_key,
      doc' = if (finish_cur) doc.append(cur_key) else doc,
      passed_secure' = passed_secure,
      passed_closed' = passed_closed,
      dropped_overflow' = dropped_overflow,
      dropped_secure' = dropped_secure,
      dropped_close' = dropped_close,
      has_comp_env' = has_comp_env,
      roman_mode' = roman_mode,
      saw_full_queue' = saw_full_queue,
      saw_reserved_slot_used' = saw_reserved_slot_used,
      saw_hit_drain_limit' = saw_hit_drain_limit,
      saw_resume_after_limit' = saw_resume_after_limit,
      saw_secure_wipe' = saw_secure_wipe,
      saw_close_during_drain' = saw_close_during_drain,
      saw_unconsumed_before_queued' = saw_unconsumed_before_queued,
      saw_commit_between_keys' = saw_commit_between_keys,
      saw_mode_between_keys' = saw_mode_between_keys,
      saw_activate_queues_key' = saw_activate_queues_key,
      saw_close_drop_in_comp' = saw_close_drop_in_comp,
    }
  }

  action do_pop = {
    val hk = if (q_kinds.length() > 0) q_kinds.head() else 1
    val hid = if (q_ids.length() > 0) q_ids.head() else 0
    val r = m::pop(st, kind_of(hk))
    val ok = not(r.fault)
    val did_pop = ok and r.ret == m::Pop_Action_Pop
    val hit_lim = ok and r.ret == m::Pop_Action_Limit_Hit
    val finish_cur = did_pop and cur_key != 0
    val next_comp =
      if (did_pop and (hk == 1 or hk == 2 or hk == 4 or hk == 5)) false
      else if (did_pop and hk == 0 and st.active and not(roman_mode)) true
      else has_comp_env
    val next_roman = if (did_pop and hk == 2) not(roman_mode) else roman_mode
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Pop(hk),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_key_decision' = m::Key_Action_Pass_Through,
      last_key_drop' = false,
      last_key_dropped' = 0,
      last_key_push_sec' = false,
      last_key_resume' = false,
      last_ev_decision' = m::Event_Action_Ignore,
      last_ev_resume' = false,
      last_bool_out' = false,
      last_pop_out' = r.ret,
      last_u16_out' = 0,
      q_kinds' = if (did_pop) q_kinds.tail() else q_kinds,
      q_ids' = if (did_pop) q_ids.tail() else q_ids,
      arrived' = arrived,
      cur_key' = if (did_pop) (if (hk == 0) hid else 0) else cur_key,
      late_key' = late_key,
      doc' = if (finish_cur) doc.append(cur_key) else doc,
      passed_secure' = passed_secure,
      passed_closed' = passed_closed,
      dropped_overflow' = dropped_overflow,
      dropped_secure' = dropped_secure,
      dropped_close' = dropped_close,
      has_comp_env' = next_comp,
      roman_mode' = next_roman,
      saw_full_queue' = saw_full_queue,
      saw_reserved_slot_used' = saw_reserved_slot_used,
      saw_hit_drain_limit' = (saw_hit_drain_limit or hit_lim),
      saw_resume_after_limit' = saw_resume_after_limit,
      saw_secure_wipe' = saw_secure_wipe,
      saw_close_during_drain' = saw_close_during_drain,
      saw_unconsumed_before_queued' = saw_unconsumed_before_queued,
      saw_commit_between_keys' = saw_commit_between_keys,
      saw_mode_between_keys' = saw_mode_between_keys,
      saw_activate_queues_key' = saw_activate_queues_key,
      saw_close_drop_in_comp' = saw_close_drop_in_comp,
    }
  }

  action do_end_callback = {
    val r = m::end_callback(st)
    val ok = not(r.fault)
    val ended = ok and r.ret
    val finish_cur = ended and cur_key != 0
    val finish_late = ended and late_key != 0
    val doc1 = if (finish_cur and not(st.closed)) doc.append(cur_key) else doc
    val doc2 = if (finish_late and not(st.closed)) doc1.append(late_key) else doc1
    val close_inc = (if (finish_cur and st.closed) 1 else 0) + (if (finish_late and st.closed) 1 else 0)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = EndCallback,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_key_decision' = m::Key_Action_Pass_Through,
      last_key_drop' = false,
      last_key_dropped' = 0,
      last_key_push_sec' = false,
      last_key_resume' = false,
      last_ev_decision' = m::Event_Action_Ignore,
      last_ev_resume' = false,
      last_bool_out' = r.ret,
      last_pop_out' = m::Pop_Action_Empty,
      last_u16_out' = 0,
      q_kinds' = q_kinds,
      q_ids' = q_ids,
      arrived' = arrived,
      cur_key' = if (finish_cur) 0 else cur_key,
      late_key' = if (finish_late) 0 else late_key,
      doc' = doc2,
      passed_secure' = passed_secure,
      passed_closed' = passed_closed,
      dropped_overflow' = dropped_overflow,
      dropped_secure' = dropped_secure,
      dropped_close' = dropped_close + close_inc,
      has_comp_env' = has_comp_env,
      roman_mode' = roman_mode,
      saw_full_queue' = saw_full_queue,
      saw_reserved_slot_used' = saw_reserved_slot_used,
      saw_hit_drain_limit' = saw_hit_drain_limit,
      saw_resume_after_limit' = saw_resume_after_limit,
      saw_secure_wipe' = saw_secure_wipe,
      saw_close_during_drain' = saw_close_during_drain,
      saw_unconsumed_before_queued' = saw_unconsumed_before_queued,
      saw_commit_between_keys' = saw_commit_between_keys,
      saw_mode_between_keys' = saw_mode_between_keys,
      saw_activate_queues_key' = saw_activate_queues_key,
      saw_close_drop_in_comp' = saw_close_drop_in_comp,
    }
  }

  action do_resume = {
    val r = m::resume(st)
    val ok = not(r.fault)
    val resumed = ok and r.ret
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Resume,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_key_decision' = m::Key_Action_Pass_Through,
      last_key_drop' = false,
      last_key_dropped' = 0,
      last_key_push_sec' = false,
      last_key_resume' = false,
      last_ev_decision' = m::Event_Action_Ignore,
      last_ev_resume' = false,
      last_bool_out' = r.ret,
      last_pop_out' = m::Pop_Action_Empty,
      last_u16_out' = 0,
      q_kinds' = q_kinds,
      q_ids' = q_ids,
      arrived' = arrived,
      cur_key' = cur_key,
      late_key' = late_key,
      doc' = doc,
      passed_secure' = passed_secure,
      passed_closed' = passed_closed,
      dropped_overflow' = dropped_overflow,
      dropped_secure' = dropped_secure,
      dropped_close' = dropped_close,
      has_comp_env' = has_comp_env,
      roman_mode' = roman_mode,
      saw_full_queue' = saw_full_queue,
      saw_reserved_slot_used' = saw_reserved_slot_used,
      saw_hit_drain_limit' = saw_hit_drain_limit,
      saw_resume_after_limit' = (saw_resume_after_limit or (resumed and saw_hit_drain_limit)),
      saw_secure_wipe' = saw_secure_wipe,
      saw_close_during_drain' = saw_close_during_drain,
      saw_unconsumed_before_queued' = saw_unconsumed_before_queued,
      saw_commit_between_keys' = saw_commit_between_keys,
      saw_mode_between_keys' = saw_mode_between_keys,
      saw_activate_queues_key' = saw_activate_queues_key,
      saw_close_drop_in_comp' = saw_close_drop_in_comp,
    }
  }

  action do_drop_keys_secure = {
    val r = m::drop_keys_secure(st)
    val ok = not(r.fault)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = DropKeysSecure,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_key_decision' = m::Key_Action_Pass_Through,
      last_key_drop' = false,
      last_key_dropped' = 0,
      last_key_push_sec' = false,
      last_key_resume' = false,
      last_ev_decision' = m::Event_Action_Ignore,
      last_ev_resume' = false,
      last_bool_out' = false,
      last_pop_out' = m::Pop_Action_Empty,
      last_u16_out' = r.ret,
      q_kinds' = if (ok) list_drop_keys(q_kinds) else q_kinds,
      q_ids' = if (ok) list_drop_key_ids(q_kinds, q_ids) else q_ids,
      arrived' = arrived,
      cur_key' = cur_key,
      late_key' = late_key,
      doc' = doc,
      passed_secure' = passed_secure,
      passed_closed' = passed_closed,
      dropped_overflow' = dropped_overflow,
      dropped_secure' = if (ok) dropped_secure + r.ret else dropped_secure,
      dropped_close' = dropped_close,
      has_comp_env' = false,
      roman_mode' = roman_mode,
      saw_full_queue' = saw_full_queue,
      saw_reserved_slot_used' = saw_reserved_slot_used,
      saw_hit_drain_limit' = saw_hit_drain_limit,
      saw_resume_after_limit' = saw_resume_after_limit,
      saw_secure_wipe' = (saw_secure_wipe or (ok and r.ret > 0)),
      saw_close_during_drain' = saw_close_during_drain,
      saw_unconsumed_before_queued' = saw_unconsumed_before_queued,
      saw_commit_between_keys' = saw_commit_between_keys,
      saw_mode_between_keys' = saw_mode_between_keys,
      saw_activate_queues_key' = saw_activate_queues_key,
      saw_close_drop_in_comp' = saw_close_drop_in_comp,
    }
  }

  action do_clear_for_close = {
    nondet mc = Set(false, true).oneOf()
    val r = m::clear_for_close(st, mc)
    val ok = not(r.fault)
    val abort_cur = ok and mc and cur_key != 0
    val abort_late = ok and mc and late_key != 0
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = ClearForClose(mc),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_key_decision' = m::Key_Action_Pass_Through,
      last_key_drop' = false,
      last_key_dropped' = 0,
      last_key_push_sec' = false,
      last_key_resume' = false,
      last_ev_decision' = m::Event_Action_Ignore,
      last_ev_resume' = false,
      last_bool_out' = false,
      last_pop_out' = m::Pop_Action_Empty,
      last_u16_out' = r.ret,
      q_kinds' = if (ok) [] else q_kinds,
      q_ids' = if (ok) [] else q_ids,
      arrived' = arrived,
      cur_key' = if (abort_cur) 0 else cur_key,
      late_key' = if (abort_late) 0 else late_key,
      doc' = doc,
      passed_secure' = passed_secure,
      passed_closed' = passed_closed,
      dropped_overflow' = dropped_overflow,
      dropped_secure' = dropped_secure,
      dropped_close' = if (ok) dropped_close + r.ret + (if (abort_cur) 1 else 0) + (if (abort_late) 1 else 0) else dropped_close,
      has_comp_env' = if (mc) false else has_comp_env,
      roman_mode' = roman_mode,
      saw_full_queue' = saw_full_queue,
      saw_reserved_slot_used' = saw_reserved_slot_used,
      saw_hit_drain_limit' = saw_hit_drain_limit,
      saw_resume_after_limit' = saw_resume_after_limit,
      saw_secure_wipe' = saw_secure_wipe,
      saw_close_during_drain' = (saw_close_during_drain or (ok and mc and st.draining and r.ret > 0)),
      saw_unconsumed_before_queued' = saw_unconsumed_before_queued,
      saw_commit_between_keys' = saw_commit_between_keys,
      saw_mode_between_keys' = saw_mode_between_keys,
      saw_activate_queues_key' = saw_activate_queues_key,
      saw_close_drop_in_comp' = saw_close_drop_in_comp,
    }
  }

  action do_set_active = {
    nondet act = Set(false, true).oneOf()
    val fa = list_final_active(q_kinds, act)
    val r = m::set_active(st, act, fa)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = SetActive({ active: act, final_active: fa }),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_key_decision' = m::Key_Action_Pass_Through,
      last_key_drop' = false,
      last_key_dropped' = 0,
      last_key_push_sec' = false,
      last_key_resume' = false,
      last_ev_decision' = m::Event_Action_Ignore,
      last_ev_resume' = false,
      last_bool_out' = false,
      last_pop_out' = m::Pop_Action_Empty,
      last_u16_out' = 0,
      q_kinds' = q_kinds,
      q_ids' = q_ids,
      arrived' = arrived,
      cur_key' = cur_key,
      late_key' = late_key,
      doc' = doc,
      passed_secure' = passed_secure,
      passed_closed' = passed_closed,
      dropped_overflow' = dropped_overflow,
      dropped_secure' = dropped_secure,
      dropped_close' = dropped_close,
      has_comp_env' = if (not(act)) false else has_comp_env,
      roman_mode' = roman_mode,
      saw_full_queue' = saw_full_queue,
      saw_reserved_slot_used' = saw_reserved_slot_used,
      saw_hit_drain_limit' = saw_hit_drain_limit,
      saw_resume_after_limit' = saw_resume_after_limit,
      saw_secure_wipe' = saw_secure_wipe,
      saw_close_during_drain' = saw_close_during_drain,
      saw_unconsumed_before_queued' = saw_unconsumed_before_queued,
      saw_commit_between_keys' = saw_commit_between_keys,
      saw_mode_between_keys' = saw_mode_between_keys,
      saw_activate_queues_key' = saw_activate_queues_key,
      saw_close_drop_in_comp' = saw_close_drop_in_comp,
    }
  }

  action step = any {
    do_key_arrive,
    do_event_arrive,
    do_begin_callback,
    do_deliver_unconsumed,
    do_begin_drain,
    do_pop,
    do_end_callback,
    do_resume,
    do_drop_keys_secure,
    do_clear_for_close,
    do_set_active,
  }

  // ---- Independent safety invariants ----

  val no_fault = not(faulted)

  // Bounds & structural state invariants
  val bounds_hold = and {
    st.key_cap > 0,
    st.key_cap < st.total_cap,
    st.drain_limit > 0,
    st.len >= 0 and st.len <= st.total_cap,
    st.key_count >= 0 and st.key_count <= st.key_cap,
    st.key_count <= st.len,
    st.drain_ops >= 0 and st.drain_ops <= st.drain_limit,
    st.draining implies (st.call_open and not(st.closed) and not(st.activating)),
    not(st.draining) implies st.drain_ops == 0,
    not(st.call_open) implies (not(st.can_compose) and not(st.draining) and not(st.activating)),
    st.closed implies (st.closing and not(st.active) and not(st.activating) and not(st.pending_active) and st.len == 0 and st.key_count == 0 and not(st.draining)),
    q_kinds.length() == st.len,
    q_ids.length() == st.len,
    list_key_count(q_kinds) == st.key_count,
  }

  // Reserved lifecycle slots stay free: keys never consume the lifecycle reserve.
  val reserved_lifecycle_free = and {
    st.key_count <= st.key_cap,
    (st.len - st.key_count < st.total_cap - st.key_cap) implies (st.len < st.total_cap),
  }

  // Strict FIFO ordering: no key reaches the document before an earlier one,
  // and every live key (current or queued) is strictly newer than everything in doc.
  val live_q_ids = q_ids.select(x => x > 0)
  val open_ids = if (cur_key == 0) [] else [cur_key]
  val late_ids = if (late_key == 0) [] else [late_key]
  val ordered_doc = is_strictly_increasing(doc.concat(open_ids).concat(live_q_ids).concat(late_ids))

  // Exact key conservation: no key is lost or doubled except for full queue,
  // secure input, and closing, each explicitly counted.
  val key_conservation =
    arrived == doc.length() + passed_secure + passed_closed + dropped_overflow + dropped_secure + dropped_close + (if (cur_key != 0) 1 else 0) + (if (late_key != 0) 1 else 0) + st.key_count

  // No key is passed on while a composing call is open, activation is open,
  // the queue is non-empty, or a composition exists (except under secure input or closing without comp).
  val no_unsafe_passthrough = match last {
    | KeyArrive(k) =>
        if (last_key_decision == m::Key_Action_Pass_Through and not(k.secure_now) and not(prev.closing) and not(prev.closed)) {
          and {
            not(prev.can_compose),
            not(prev.activating),
            prev.len == 0,
            not(k.has_comp),
            not(prev.call_open) implies not(prev.active),
            prev.call_open implies (not(prev.pending_active) or (prev.active and k.idle_passthrough)),
          }
        } else if (prev.closing and not(prev.closed) and prev.call_open and k.has_comp and not(k.secure_now)) {
          last_key_decision == m::Key_Action_Drop_Close
        } else true
    | _ => true
  }

  // Full transition contract for every procedure in core/keyqueue
  val transition_contract = match last {
    | Init(_) => true
    | KeyArrive(k) =>
        if (prev.closed) {
          last_key_decision == m::Key_Action_Pass_Through and st == prev
        } else if (prev.closing) {
          if (prev.call_open and k.has_comp and not(k.secure_now))
            last_key_decision == m::Key_Action_Drop_Close and st == prev
          else
            last_key_decision == m::Key_Action_Pass_Through and st == prev
        } else if (not(prev.call_open) and not(prev.activating) and prev.len == 0) {
          if (not(prev.active))
            last_key_decision == m::Key_Action_Pass_Through and st == prev
          else
            last_key_decision == m::Key_Action_Work_Now and st == { ...prev, call_open: true, can_compose: true }
        } else {
          val nr = not(prev.call_open) and not(prev.activating)
          if (k.secure_now) {
            val rem = prev.len - prev.key_count
            val psec = rem < prev.total_cap
            val nlen = if (psec) rem + 1 else rem
            last_key_decision == m::Key_Action_Pass_Through and
            last_key_drop == (prev.key_count > 0) and
            last_key_dropped == prev.key_count and
            last_key_push_sec == psec and
            last_key_resume == (nr and nlen > 0) and
            st == { ...prev, len: nlen, key_count: 0 }
          } else if (not(prev.pending_active) and not(k.has_comp) and prev.len == 0 and not(prev.can_compose) and not(prev.activating)) {
            last_key_decision == m::Key_Action_Pass_Through and st == prev
          } else if (prev.active and not(prev.activating) and not(prev.can_compose) and prev.len == 0 and not(k.has_comp) and k.idle_passthrough) {
            last_key_decision == m::Key_Action_Pass_Through and st == prev
          } else if (prev.key_count >= prev.key_cap or prev.len >= prev.total_cap) {
            last_key_decision == m::Key_Action_Overflow and last_key_resume == nr and st == prev
          } else {
            last_key_decision == m::Key_Action_Enqueue and last_key_resume == nr and
            st == { ...prev, len: prev.len + 1, key_count: prev.key_count + 1 }
          }
        }
    | EventArrive(k) => {
        val ek = kind_of(k)
        if (prev.closed or ek == m::Event_Kind_Key)
          last_ev_decision == m::Event_Action_Ignore and st == prev
        else if ((ek == m::Event_Kind_Activate or ek == m::Event_Kind_Start_Check) and prev.closing)
          last_ev_decision == m::Event_Action_Ignore and st == prev
        else if (ek == m::Event_Kind_Start_Check and not(prev.active) and not(prev.activating) and not(prev.pending_active))
          last_ev_decision == m::Event_Action_Ignore and st == prev
        else if (prev.call_open or prev.activating or prev.len > 0) {
          val nr = not(prev.call_open) and not(prev.activating)
          if (prev.len >= prev.total_cap)
            last_ev_decision == m::Event_Action_Full and last_ev_resume == nr and st == prev
          else {
            val npa = if (ek == m::Event_Kind_Activate) true else if (ek == m::Event_Kind_Deactivate) false else prev.pending_active
            last_ev_decision == m::Event_Action_Enqueue and last_ev_resume == nr and
            st == { ...prev, len: prev.len + 1, pending_active: npa }
          }
        } else if (ek == m::Event_Kind_Start_Check and not(prev.active)) {
          last_ev_decision == m::Event_Action_Ignore and st == prev
        } else {
          val nact = if (ek == m::Event_Kind_Activate) true else prev.activating
          val npa = if (ek == m::Event_Kind_Activate) true else if (ek == m::Event_Kind_Deactivate) false else prev.pending_active
          last_ev_decision == m::Event_Action_Work_Now and
          not(last_ev_resume) and
          st == { ...prev, call_open: true, can_compose: (ek == m::Event_Kind_Start_Check), activating: nact, pending_active: npa }
        }
      }
    | BeginCallback(cc) =>
        if (prev.closed or prev.call_open) (not(last_bool_out) and st == prev)
        else (last_bool_out and st == { ...prev, call_open: true, can_compose: cc })
    | DeliverUnconsumed(u) =>
        st == prev and last_bool_out == (not(u.consumed) and prev.len > 0 and not(prev.closed) and not(prev.closing) and not(u.secure))
    | BeginDrain =>
        if (prev.closed or not(prev.call_open) or prev.activating or prev.draining or prev.len == 0)
          not(last_bool_out) and st == prev
        else
          last_bool_out and st == { ...prev, draining: true, drain_ops: 0 }
    | Pop(hk) =>
        if (prev.closed or not(prev.draining) or prev.len == 0)
          last_pop_out == m::Pop_Action_Empty and st == prev
        else if (prev.drain_ops >= prev.drain_limit)
          last_pop_out == m::Pop_Action_Limit_Hit and st == prev
        else {
          val ek = kind_of(hk)
          val nkc = if (ek == m::Event_Kind_Key) prev.key_count - 1 else prev.key_count
          val ncc = (ek == m::Event_Kind_Key or ek == m::Event_Kind_Start_Check)
          last_pop_out == m::Pop_Action_Pop and
          st == { ...prev, len: prev.len - 1, key_count: nkc, can_compose: ncc, drain_ops: prev.drain_ops + 1 }
        }
    | EndCallback =>
        if (not(prev.call_open))
          not(last_bool_out) and st == { ...prev, draining: false, drain_ops: 0 }
        else
          last_bool_out and st == { ...prev, call_open: false, can_compose: false, activating: false, draining: false, drain_ops: 0 }
    | Resume =>
        if (prev.closed or prev.call_open or prev.activating or prev.len == 0)
          not(last_bool_out) and st == prev
        else
          last_bool_out and st == { ...prev, call_open: true, can_compose: false, draining: true, drain_ops: 0 }
    | DropKeysSecure =>
        if (prev.key_count == 0) last_u16_out == 0 and st == prev
        else last_u16_out == prev.key_count and st == { ...prev, len: prev.len - prev.key_count, key_count: 0 }
    | ClearForClose(mc) =>
        last_u16_out == prev.key_count and
        st == (if (mc) { ...prev, len: 0, key_count: 0, closing: true, pending_active: false, closed: true, active: false, activating: false, draining: false, drain_ops: 0 }
               else { ...prev, len: 0, key_count: 0, closing: true, pending_active: false })
    | SetActive(a) =>
        if (prev.closed) st == prev
        else {
          val nact = if (a.active) false else prev.activating
          val npa = if (prev.len == 0) a.active else a.final_active
          st == { ...prev, active: a.active, activating: nact, pending_active: npa }
        }
  }

  val safe = and {
    no_fault,
    bounds_hold,
    reserved_lifecycle_free,
    ordered_doc,
    key_conservation,
    no_unsafe_passthrough,
    transition_contract,
  }

  // ---- Reachability witnesses (each MUST be refuted!) ----
  val full_queue_witness = not(saw_full_queue)
  val reserved_slot_used_witness = not(saw_reserved_slot_used)
  val resume_after_drain_limit_witness = not(saw_resume_after_limit)
  val secure_wipe_witness = not(saw_secure_wipe)
  val close_during_drain_witness = not(saw_close_during_drain)
  val unconsumed_before_queued_witness = not(saw_unconsumed_before_queued)
  val commit_mode_between_keys_witness = not(saw_commit_between_keys and saw_mode_between_keys)
  val activate_queues_key_witness = not(saw_activate_queues_key)
  val close_drop_in_comp_witness = not(saw_close_drop_in_comp)
}

// ============================================================================
// Exhaustive Veil verification module (proves `safe` over ALL reachable states)
// ============================================================================
// Finite-state exact FIFO abstraction for `key_cap = 2, total_cap = 4, drain_limit = 2`:
//   - Fixed 4-slot scalar FIFO queue `(k0..k3, id0..id3)` with exact push/pop/drop-keys.
//   - Relative key-ID rebasing: since at most `1 + key_cap = 3` keys are live at once
//     (cur_id + 2 queued keys), subtracting `last_doc_id` whenever all live IDs exceed it
//     keeps `last_doc_id == 0` and all live IDs in `{1, 2, 3}` while checking exact
//     monotonicity (`kid > last_doc_id`) and exact key conservation (`live_keys`).
module keyqueue_check_spec {
  import keyqueue as m from "./extracted/keyqueue"
  import keyqueue_common.*

  type KAction =
    | KInit(int)
    | KKeyArrive({ secure_now: bool, has_comp: bool, idle_passthrough: bool })
    | KEventArrive(int)
    | KBeginCallback(bool)
    | KDeliverUnconsumed({ consumed: bool, secure: bool })
    | KBeginDrain
    | KPop(int)
    | KEndCallback
    | KResume
    | KDropKeysSecure
    | KClearForClose(bool)
    | KSetActive({ active: bool, final_active: bool })

  type KObs = {
    faulted: bool,
    key_dec: m::Key_Action,
    key_drop: bool,
    key_dropped: int,
    key_push_sec: bool,
    key_resume: bool,
    ev_dec: m::Event_Action,
    ev_resume: bool,
    bool_out: bool,
    pop_out: m::Pop_Action,
    u16_out: int,
  }

  // Exact 4-slot FIFO queue + relative-ID ordering & conservation ghost state
  type KGhost = {
    k0: int, k1: int, k2: int, k3: int,
    id0: int, id1: int, id2: int, id3: int,
    cur_id: int,
    late_id: int,
    last_doc_id: int,
    live_keys: int,
    order_ok: bool,
    has_comp: bool,
  }

  pure val EMPTY_OBS: KObs = {
    faulted: false,
    key_dec: m::Key_Action_Pass_Through,
    key_drop: false,
    key_dropped: 0,
    key_push_sec: false,
    key_resume: false,
    ev_dec: m::Event_Action_Ignore,
    ev_resume: false,
    bool_out: false,
    pop_out: m::Pop_Action_Empty,
    u16_out: 0,
  }

  pure val EMPTY_GHOST: KGhost = {
    k0: 0, k1: 0, k2: 0, k3: 0,
    id0: 0, id1: 0, id2: 0, id3: 0,
    cur_id: 0,
    late_id: 0,
    last_doc_id: 0,
    live_keys: 0,
    order_ok: true,
    has_comp: false,
  }

  pure def max2(a: int, b: int): int = if (a >= b) a else b

  pure def max_id(g: KGhost): int =
    max2(max2(g.last_doc_id, max2(g.cur_id, g.late_id)), max2(max2(g.id0, g.id1), max2(g.id2, g.id3)))

  pure def sub_pos(x: int, d: int): int = if (x > 0) x - d else 0

  pure def rebase_ghost(g: KGhost): KGhost =
    if (g.last_doc_id == 0) g
    else if (
      (g.cur_id == 0 or g.cur_id > g.last_doc_id) and
      (g.late_id == 0 or g.late_id > g.last_doc_id) and
      (g.id0 == 0 or g.id0 > g.last_doc_id) and
      (g.id1 == 0 or g.id1 > g.last_doc_id) and
      (g.id2 == 0 or g.id2 > g.last_doc_id) and
      (g.id3 == 0 or g.id3 > g.last_doc_id)
    ) {
      ...g,
      cur_id: sub_pos(g.cur_id, g.last_doc_id),
      late_id: sub_pos(g.late_id, g.last_doc_id),
      id0: sub_pos(g.id0, g.last_doc_id),
      id1: sub_pos(g.id1, g.last_doc_id),
      id2: sub_pos(g.id2, g.last_doc_id),
      id3: sub_pos(g.id3, g.last_doc_id),
      last_doc_id: 0,
    }
    else g

  pure def q_push(g: KGhost, qlen: int, kind: int, kid: int): KGhost =
    if (qlen == 0) { ...g, k0: kind, id0: kid }
    else if (qlen == 1) { ...g, k1: kind, id1: kid }
    else if (qlen == 2) { ...g, k2: kind, id2: kid }
    else { ...g, k3: kind, id3: kid }

  pure def q_pop(g: KGhost, qlen: int): KGhost =
    if (qlen <= 1) { ...g, k0: 0, id0: 0, k1: 0, id1: 0, k2: 0, id2: 0, k3: 0, id3: 0 }
    else if (qlen == 2) { ...g, k0: g.k1, id0: g.id1, k1: 0, id1: 0, k2: 0, id2: 0, k3: 0, id3: 0 }
    else if (qlen == 3) { ...g, k0: g.k1, id0: g.id1, k1: g.k2, id1: g.id2, k2: 0, id2: 0, k3: 0, id3: 0 }
    else { ...g, k0: g.k1, id0: g.id1, k1: g.k2, id1: g.id2, k2: g.k3, id2: g.id3, k3: 0, id3: 0 }

  pure def q_clear(g: KGhost): KGhost =
    { ...g, k0: 0, id0: 0, k1: 0, id1: 0, k2: 0, id2: 0, k3: 0, id3: 0 }

  pure def q_drop_keys(g: KGhost, qlen: int): KGhost = {
    val g0 = q_clear(g)
    val n0 = 0
    val g1 = if (qlen > 0 and g.k0 != 0) q_push(g0, n0, g.k0, 0) else g0
    val n1 = if (qlen > 0 and g.k0 != 0) n0 + 1 else n0
    val g2 = if (qlen > 1 and g.k1 != 0) q_push(g1, n1, g.k1, 0) else g1
    val n2 = if (qlen > 1 and g.k1 != 0) n1 + 1 else n1
    val g3 = if (qlen > 2 and g.k2 != 0) q_push(g2, n2, g.k2, 0) else g2
    val n3 = if (qlen > 2 and g.k2 != 0) n2 + 1 else n2
    if (qlen > 3 and g.k3 != 0) q_push(g3, n3, g.k3, 0) else g3
  }

  pure def q_key_cnt(g: KGhost, qlen: int): int =
    (if (qlen > 0 and g.k0 == 0) 1 else 0) +
    (if (qlen > 1 and g.k1 == 0) 1 else 0) +
    (if (qlen > 2 and g.k2 == 0) 1 else 0) +
    (if (qlen > 3 and g.k3 == 0) 1 else 0)

  pure def q_final_active(g: KGhost, qlen: int, base: bool): bool = {
    val a1 = if (qlen > 0) (if (g.k0 == 3) true else if (g.k0 == 4) false else base) else base
    val a2 = if (qlen > 1) (if (g.k1 == 3) true else if (g.k1 == 4) false else a1) else a1
    val a3 = if (qlen > 2) (if (g.k2 == 3) true else if (g.k2 == 4) false else a2) else a2
    if (qlen > 3) (if (g.k3 == 3) true else if (g.k3 == 4) false else a3) else a3
  }

  pure def q_ids_ordered(g: KGhost, qlen: int): bool = {
    val d = g.last_doc_id
    val c = g.cur_id
    val ok_c = (c == 0 or c > d)
    val b0 = if (c > 0) c else d
    val ok_0 = (qlen <= 0 or g.id0 == 0 or g.id0 > b0)
    val b1 = if (qlen > 0 and g.id0 > 0) g.id0 else b0
    val ok_1 = (qlen <= 1 or g.id1 == 0 or g.id1 > b1)
    val b2 = if (qlen > 1 and g.id1 > 0) g.id1 else b1
    val ok_2 = (qlen <= 2 or g.id2 == 0 or g.id2 > b2)
    val b3 = if (qlen > 2 and g.id2 > 0) g.id2 else b2
    val ok_3 = (qlen <= 3 or g.id3 == 0 or g.id3 > b3)
    val b4 = if (qlen > 3 and g.id3 > 0) g.id3 else b3
    val ok_late = (g.late_id == 0 or g.late_id > b4)
    ok_c and ok_0 and ok_1 and ok_2 and ok_3 and ok_late
  }

  pure def deliver_to_doc(g: KGhost, kid: int): KGhost = {
    val ok_ord = g.order_ok and kid > g.last_doc_id
    rebase_ghost({ ...g, last_doc_id: kid, order_ok: ok_ord })
  }

  var st: m::State
  var prev: m::State
  var last: KAction
  var obs: KObs
  var g: KGhost

  action init = {
    nondet mode = Set(0, 1).oneOf()
    val z = make_init_state(mode)
    all {
      st' = z,
      prev' = z,
      last' = KInit(mode),
      obs' = EMPTY_OBS,
      g' = EMPTY_GHOST,
    }
  }

  action do_key_arrive = {
    nondet sec = Set(false, true).oneOf()
    nondet ip = Set(false, true).oneOf()
    val hc = g.has_comp
    val r = m::key_arrive(st, sec, hc, ip)
    val ok = not(r.fault)
    val kid = max_id(g) + 1
    val is_work = ok and r.ret.decision == m::Key_Action_Work_Now
    val is_enq = ok and r.ret.decision == m::Key_Action_Enqueue
    val is_pass = ok and r.ret.decision == m::Key_Action_Pass_Through
    val is_sec_pass = is_pass and not(st.closed) and not(st.closing) and (st.call_open or st.activating or st.len > 0) and sec
    val is_close_pass = is_pass and (st.closed or st.closing)
    val is_doc_pass = is_pass and not(is_sec_pass) and not(is_close_pass)
    val g1 =
      if (is_work) { ...g, cur_id: kid, live_keys: g.live_keys + 1, has_comp: if (not(ip)) true else g.has_comp }
      else if (is_enq) { ...q_push(g, st.len, 0, kid), live_keys: g.live_keys + 1 }
      else if (is_sec_pass) {
        val gw = q_drop_keys(g, st.len)
        val rem = st.len - st.key_count
        val gw2 = if (r.ret.push_secure) q_push(gw, rem, 5, 0) else gw
        rebase_ghost({ ...gw2, live_keys: g.live_keys - r.ret.dropped_keys })
      }
      else if (is_doc_pass) deliver_to_doc(g, kid)
      else g
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KKeyArrive({ secure_now: sec, has_comp: hc, idle_passthrough: ip }),
      obs' = {
        ...EMPTY_OBS,
        faulted: (obs.faulted or r.fault),
        key_dec: r.ret.decision,
        key_drop: r.ret.drop_keys,
        key_dropped: r.ret.dropped_keys,
        key_push_sec: r.ret.push_secure,
        key_resume: r.ret.resume_drain,
      },
      g' = g1,
    }
  }

  action do_event_arrive = {
    nondet k = Set(0, 1, 2, 3, 4, 5, 6).oneOf()
    val r = m::event_arrive(st, kind_of(k))
    val ok = not(r.fault)
    val is_enq = ok and r.ret.decision == m::Event_Action_Enqueue
    val is_work = ok and r.ret.decision == m::Event_Action_Work_Now
    val g1 =
      if (is_enq) q_push(g, st.len, k, 0)
      else if (is_work and (k == 1 or k == 2 or k == 4 or k == 5)) { ...g, has_comp: false }
      else g
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KEventArrive(k),
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), ev_dec: r.ret.decision, ev_resume: r.ret.resume_drain },
      g' = g1,
    }
  }

  action do_begin_callback = {
    nondet cc = Set(false, true).oneOf()
    val r = m::begin_callback(st, cc)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KBeginCallback(cc),
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), bool_out: r.ret },
      g' = g,
    }
  }

  action do_deliver_unconsumed = {
    nondet consumed = Set(false, true).oneOf()
    nondet sec = Set(false, true).oneOf()
    val r = m::deliver_unconsumed(st, consumed, sec)
    val ok = not(r.fault)
    val finish_cur = ok and g.cur_id != 0 and not(st.draining)
    val to_sec = finish_cur and not(consumed) and sec and not(st.closed) and not(st.closing)
    val to_close = finish_cur and (st.closed or st.closing) and not(consumed)
    val defer_late = finish_cur and not(to_sec) and not(to_close) and not(consumed) and not(r.ret) and st.len > 0
    val to_doc = finish_cur and not(to_sec) and not(to_close) and not(defer_late)
    val g1 =
      if (to_doc) deliver_to_doc({ ...g, cur_id: 0, live_keys: g.live_keys - 1, has_comp: if (not(consumed)) false else g.has_comp }, g.cur_id)
      else if (defer_late) { ...g, cur_id: 0, late_id: g.cur_id, has_comp: false }
      else if (finish_cur) rebase_ghost({ ...g, cur_id: 0, live_keys: g.live_keys - 1, has_comp: false })
      else g
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KDeliverUnconsumed({ consumed: consumed, secure: sec }),
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), bool_out: r.ret },
      g' = g1,
    }
  }

  action do_begin_drain = {
    val r = m::begin_drain(st)
    val ok = not(r.fault)
    val finish_cur = ok and r.ret and g.cur_id != 0
    val g1 = if (finish_cur) deliver_to_doc({ ...g, cur_id: 0, live_keys: g.live_keys - 1 }, g.cur_id) else g
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KBeginDrain,
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), bool_out: r.ret },
      g' = g1,
    }
  }

  action do_pop = {
    val hk = if (st.len > 0) g.k0 else 1
    val r = m::pop(st, kind_of(hk))
    val ok = not(r.fault)
    val did_pop = ok and r.ret == m::Pop_Action_Pop
    val g0 = if (did_pop and g.cur_id != 0) deliver_to_doc({ ...g, cur_id: 0, live_keys: g.live_keys - 1 }, g.cur_id) else g
    val hid = if (st.len > 0) g0.id0 else 0
    val g1 =
      if (did_pop) {
        val gp = q_pop(g0, st.len)
        val ncomp = if (hk == 1 or hk == 2 or hk == 4 or hk == 5) false else if (hk == 0 and st.active) true else gp.has_comp
        { ...gp, cur_id: if (hk == 0) hid else 0, has_comp: ncomp }
      } else g0
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KPop(hk),
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), pop_out: r.ret },
      g' = g1,
    }
  }

  action do_end_callback = {
    val r = m::end_callback(st)
    val ok = not(r.fault)
    val ended = ok and r.ret
    val finish_cur = ended and g.cur_id != 0
    val g0 =
      if (finish_cur and not(st.closed)) deliver_to_doc({ ...g, cur_id: 0, live_keys: g.live_keys - 1 }, g.cur_id)
      else if (finish_cur) rebase_ghost({ ...g, cur_id: 0, live_keys: g.live_keys - 1 })
      else g
    val finish_late = ended and g0.late_id != 0
    val g1 =
      if (finish_late and not(st.closed)) deliver_to_doc({ ...g0, late_id: 0, live_keys: g0.live_keys - 1 }, g0.late_id)
      else if (finish_late) rebase_ghost({ ...g0, late_id: 0, live_keys: g0.live_keys - 1 })
      else g0
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KEndCallback,
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), bool_out: r.ret },
      g' = g1,
    }
  }

  action do_resume = {
    val r = m::resume(st)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KResume,
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), bool_out: r.ret },
      g' = g,
    }
  }

  action do_drop_keys_secure = {
    val r = m::drop_keys_secure(st)
    val ok = not(r.fault)
    val g1 = if (ok) rebase_ghost({ ...q_drop_keys(g, st.len), live_keys: g.live_keys - r.ret, has_comp: false }) else g
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KDropKeysSecure,
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), u16_out: r.ret },
      g' = g1,
    }
  }

  action do_clear_for_close = {
    nondet mc = Set(false, true).oneOf()
    val r = m::clear_for_close(st, mc)
    val ok = not(r.fault)
    val abort_cur = ok and mc and g.cur_id != 0
    val abort_late = ok and mc and g.late_id != 0
    val g1 =
      if (ok) rebase_ghost({
        ...q_clear(g),
        cur_id: if (abort_cur) 0 else g.cur_id,
        late_id: if (abort_late) 0 else g.late_id,
        live_keys: g.live_keys - r.ret - (if (abort_cur) 1 else 0) - (if (abort_late) 1 else 0),
        has_comp: if (mc) false else g.has_comp,
      }) else g
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KClearForClose(mc),
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), u16_out: r.ret },
      g' = g1,
    }
  }

  action do_set_active = {
    nondet act = Set(false, true).oneOf()
    val fa = q_final_active(g, st.len, act)
    val r = m::set_active(st, act, fa)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = KSetActive({ active: act, final_active: fa }),
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault) },
      g' = if (not(act)) { ...g, has_comp: false } else g,
    }
  }

  action step = any {
    do_key_arrive,
    do_event_arrive,
    do_begin_callback,
    do_deliver_unconsumed,
    do_begin_drain,
    do_pop,
    do_end_callback,
    do_resume,
    do_drop_keys_secure,
    do_clear_for_close,
    do_set_active,
  }

  val no_fault = not(obs.faulted)

  val bounds_hold = and {
    st.key_cap == 2,
    st.total_cap == 4,
    st.drain_limit == 2,
    st.len >= 0 and st.len <= st.total_cap,
    st.key_count >= 0 and st.key_count <= st.key_cap,
    st.key_count <= st.len,
    st.drain_ops >= 0 and st.drain_ops <= st.drain_limit,
    st.draining implies (st.call_open and not(st.closed) and not(st.activating)),
    not(st.draining) implies st.drain_ops == 0,
    not(st.call_open) implies (not(st.can_compose) and not(st.draining) and not(st.activating)),
    st.closed implies (st.closing and not(st.active) and not(st.activating) and not(st.pending_active) and st.len == 0 and st.key_count == 0 and not(st.draining)),
    q_key_cnt(g, st.len) == st.key_count,
  }

  val reserved_lifecycle_free = and {
    st.key_count <= st.key_cap,
    (st.len - st.key_count < st.total_cap - st.key_cap) implies (st.len < st.total_cap),
  }

  val ordered_doc = g.order_ok and q_ids_ordered(g, st.len)

  val key_conservation = g.live_keys == (if (g.cur_id != 0) 1 else 0) + (if (g.late_id != 0) 1 else 0) + st.key_count

  val no_unsafe_passthrough = match last {
    | KKeyArrive(k) =>
        if (obs.key_dec == m::Key_Action_Pass_Through and not(k.secure_now) and not(prev.closing) and not(prev.closed)) {
          and {
            not(prev.can_compose),
            not(prev.activating),
            prev.len == 0,
            not(k.has_comp),
            not(prev.call_open) implies not(prev.active),
            prev.call_open implies (not(prev.pending_active) or (prev.active and k.idle_passthrough)),
          }
        } else if (prev.closing and not(prev.closed) and prev.call_open and k.has_comp and not(k.secure_now)) {
          obs.key_dec == m::Key_Action_Drop_Close
        } else true
    | _ => true
  }

  val transition_contract = match last {
    | KInit(_) => true
    | KKeyArrive(k) =>
        if (prev.closed) {
          obs.key_dec == m::Key_Action_Pass_Through and st == prev
        } else if (prev.closing) {
          if (prev.call_open and k.has_comp and not(k.secure_now))
            obs.key_dec == m::Key_Action_Drop_Close and st == prev
          else
            obs.key_dec == m::Key_Action_Pass_Through and st == prev
        } else if (not(prev.call_open) and not(prev.activating) and prev.len == 0) {
          if (not(prev.active))
            obs.key_dec == m::Key_Action_Pass_Through and st == prev
          else
            obs.key_dec == m::Key_Action_Work_Now and st == { ...prev, call_open: true, can_compose: true }
        } else {
          val nr = not(prev.call_open) and not(prev.activating)
          if (k.secure_now) {
            val rem = prev.len - prev.key_count
            val psec = rem < prev.total_cap
            val nlen = if (psec) rem + 1 else rem
            obs.key_dec == m::Key_Action_Pass_Through and
            obs.key_drop == (prev.key_count > 0) and
            obs.key_dropped == prev.key_count and
            obs.key_push_sec == psec and
            obs.key_resume == (nr and nlen > 0) and
            st == { ...prev, len: nlen, key_count: 0 }
          } else if (not(prev.pending_active) and not(k.has_comp) and prev.len == 0 and not(prev.can_compose) and not(prev.activating)) {
            obs.key_dec == m::Key_Action_Pass_Through and st == prev
          } else if (prev.active and not(prev.activating) and not(prev.can_compose) and prev.len == 0 and not(k.has_comp) and k.idle_passthrough) {
            obs.key_dec == m::Key_Action_Pass_Through and st == prev
          } else if (prev.key_count >= prev.key_cap or prev.len >= prev.total_cap) {
            obs.key_dec == m::Key_Action_Overflow and obs.key_resume == nr and st == prev
          } else {
            obs.key_dec == m::Key_Action_Enqueue and obs.key_resume == nr and
            st == { ...prev, len: prev.len + 1, key_count: prev.key_count + 1 }
          }
        }
    | KEventArrive(k) => {
        val ek = kind_of(k)
        if (prev.closed or ek == m::Event_Kind_Key)
          obs.ev_dec == m::Event_Action_Ignore and st == prev
        else if ((ek == m::Event_Kind_Activate or ek == m::Event_Kind_Start_Check) and prev.closing)
          obs.ev_dec == m::Event_Action_Ignore and st == prev
        else if (ek == m::Event_Kind_Start_Check and not(prev.active) and not(prev.activating) and not(prev.pending_active))
          obs.ev_dec == m::Event_Action_Ignore and st == prev
        else if (prev.call_open or prev.activating or prev.len > 0) {
          val nr = not(prev.call_open) and not(prev.activating)
          if (prev.len >= prev.total_cap)
            obs.ev_dec == m::Event_Action_Full and obs.ev_resume == nr and st == prev
          else {
            val npa = if (ek == m::Event_Kind_Activate) true else if (ek == m::Event_Kind_Deactivate) false else prev.pending_active
            obs.ev_dec == m::Event_Action_Enqueue and obs.ev_resume == nr and
            st == { ...prev, len: prev.len + 1, pending_active: npa }
          }
        } else if (ek == m::Event_Kind_Start_Check and not(prev.active)) {
          obs.ev_dec == m::Event_Action_Ignore and st == prev
        } else {
          val nact = if (ek == m::Event_Kind_Activate) true else prev.activating
          val npa = if (ek == m::Event_Kind_Activate) true else if (ek == m::Event_Kind_Deactivate) false else prev.pending_active
          obs.ev_dec == m::Event_Action_Work_Now and
          not(obs.ev_resume) and
          st == { ...prev, call_open: true, can_compose: (ek == m::Event_Kind_Start_Check), activating: nact, pending_active: npa }
        }
      }
    | KBeginCallback(cc) =>
        if (prev.closed or prev.call_open) (not(obs.bool_out) and st == prev)
        else (obs.bool_out and st == { ...prev, call_open: true, can_compose: cc })
    | KDeliverUnconsumed(u) =>
        st == prev and obs.bool_out == (not(u.consumed) and prev.len > 0 and not(prev.closed) and not(prev.closing) and not(u.secure))
    | KBeginDrain =>
        if (prev.closed or not(prev.call_open) or prev.activating or prev.draining or prev.len == 0)
          not(obs.bool_out) and st == prev
        else
          obs.bool_out and st == { ...prev, draining: true, drain_ops: 0 }
    | KPop(hk) =>
        if (prev.closed or not(prev.draining) or prev.len == 0)
          obs.pop_out == m::Pop_Action_Empty and st == prev
        else if (prev.drain_ops >= prev.drain_limit)
          obs.pop_out == m::Pop_Action_Limit_Hit and st == prev
        else {
          val ek = kind_of(hk)
          val nkc = if (ek == m::Event_Kind_Key) prev.key_count - 1 else prev.key_count
          val ncc = (ek == m::Event_Kind_Key or ek == m::Event_Kind_Start_Check)
          obs.pop_out == m::Pop_Action_Pop and
          st == { ...prev, len: prev.len - 1, key_count: nkc, can_compose: ncc, drain_ops: prev.drain_ops + 1 }
        }
    | KEndCallback =>
        if (not(prev.call_open))
          not(obs.bool_out) and st == { ...prev, draining: false, drain_ops: 0 }
        else
          obs.bool_out and st == { ...prev, call_open: false, can_compose: false, activating: false, draining: false, drain_ops: 0 }
    | KResume =>
        if (prev.closed or prev.call_open or prev.activating or prev.len == 0)
          not(obs.bool_out) and st == prev
        else
          obs.bool_out and st == { ...prev, call_open: true, can_compose: false, draining: true, drain_ops: 0 }
    | KDropKeysSecure =>
        if (prev.key_count == 0) obs.u16_out == 0 and st == prev
        else obs.u16_out == prev.key_count and st == { ...prev, len: prev.len - prev.key_count, key_count: 0 }
    | KClearForClose(mc) =>
        obs.u16_out == prev.key_count and
        st == (if (mc) { ...prev, len: 0, key_count: 0, closing: true, pending_active: false, closed: true, active: false, activating: false, draining: false, drain_ops: 0 }
               else { ...prev, len: 0, key_count: 0, closing: true, pending_active: false })
    | KSetActive(a) =>
        if (prev.closed) st == prev
        else {
          val nact = if (a.active) false else prev.activating
          val npa = if (prev.len == 0) a.active else a.final_active
          st == { ...prev, active: a.active, activating: nact, pending_active: npa }
        }
  }

  val safe = and {
    no_fault,
    bounds_hold,
    reserved_lifecycle_free,
    ordered_doc,
    key_conservation,
    no_unsafe_passthrough,
    transition_contract,
  }
}

// ============================================================================
// Old pre-0.1.6 behaviour variant (no queueing during open call -> MUST be refuted!)
// ============================================================================
module keyqueue_old_spec {
  import keyqueue as m from "./extracted/keyqueue"
  import keyqueue_common.*

  var arrived: int
  var cur_key: int
  var call_open: bool
  var doc: List[int]
  var passed_while_open: bool

  action init = all {
    arrived' = 0,
    cur_key' = 0,
    call_open' = false,
    doc' = [],
    passed_while_open' = false,
  }

  action arrive_idle = all {
    arrived < 6,
    not(call_open),
    cur_key == 0,
    arrived' = arrived + 1,
    cur_key' = arrived + 1,
    call_open' = true,
    doc' = doc,
    passed_while_open' = false,
  }

  // Old 0.1.5 behaviour: key arriving during an open client call is passed straight
  // through to the client instead of being queued, overtaking `cur_key`.
  action arrive_during_open_call = all {
    arrived < 6,
    call_open,
    arrived' = arrived + 1,
    cur_key' = cur_key,
    call_open' = call_open,
    doc' = doc.append(arrived + 1),
    passed_while_open' = true,
  }

  action call_returns = all {
    call_open,
    cur_key != 0,
    arrived' = arrived,
    cur_key' = 0,
    call_open' = false,
    doc' = doc.append(cur_key),
    passed_while_open' = false,
  }

  action step = any { arrive_idle, arrive_during_open_call, call_returns }

  val ordered_doc = is_strictly_increasing(doc)
  val no_pass_while_open = not(passed_while_open)
  val safe = ordered_doc and no_pass_while_open
}

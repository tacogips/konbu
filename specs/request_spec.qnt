module request_spec {
  import request as m from "./extracted/request"

  type Action =
    | Init(int)
    | Publish({ ticket: int, kind: int })
    | Take
    | BeginGenerate
    | Finish(int)
    | Reload
    | Opened({ version: int, ok: bool })
    | Invalidate(int)
    | Deliver({ ticket: int, model_version: int, initial: int, expired: bool })
    | Stop

  pure def kind_of(k: int): m::Kind =
    if (k == 1) m::Kind_Rank
    else if (k == 2) m::Kind_Check
    else m::Kind_None

  pure def status_of(s: int): m::Finish_Status =
    if (s == 0) m::Finish_Status_Done
    else if (s == 1) m::Finish_Status_Cancelled
    else if (s == 2) m::Finish_Status_Deadline
    else m::Finish_Status_Failed

  pure def delivery_of(d: int): m::Delivery =
    if (d == 0) m::Delivery_Drop
    else if (d == 1) m::Delivery_Status
    else m::Delivery_Scores

  pure val Z: m::Slots = {
    waiting: 0,
    running: 0,
    waiting_kind: m::Kind_None,
    running_kind: m::Kind_None,
    latest: 0,
    latest_invalidated: false,
    generating: false,
    cancel: false,
    stopping: false,
    model: m::Model_Loading,
    want: 1,
    have: 0,
    fails: 0,
  }

  pure def init_slots(mode: int): m::Slots =
    if (mode == 0) Z
    else if (mode == 1) { ...Z, model: m::Model_Ready, have: 1, fails: 0 }
    else { ...Z, model: m::Model_Ready, have: 1, fails: 2 }

  var st: m::Slots
  var prev: m::Slots
  var last: Action
  var faulted: bool
  var steps: int

  // Observables of the last transition result (checked by replay too)
  var last_pub_ok: bool
  var last_replaced: int
  var last_task: m::Task
  var last_gen_ok: bool
  var last_delivery: m::Delivery
  var last_fin_ticket: int
  var last_dropped: int
  var last_inv_ok: bool
  var last_del_out: m::Delivery
  var last_del_ticket: int
  var last_del_ver: int
  var last_del_expired: bool
  var saw_deliver_downgraded: bool
  var saw_generate_done: bool
  var saw_generate_cancelled: bool
  var saw_generate_late: bool

  // Harness ghost state (scalars for fast Apalache SMT solving)
  var opening_ver: int
  var running_ver: int
  var last_fin_ver: int
  var fail_transitions: int
  var published_count: int
  var ended_count: int
  var taken_count: int
  var finished_count: int
  var active_ticket: int
  var double_ended: bool
  var saw_reload_while_open: bool
  var saw_second_open: bool

  pure def live_count(s: m::Slots): int =
    (if (s.waiting != 0) 1 else 0) +
    (if (s.running != 0 and s.running_kind != m::Kind_None and s.running == s.latest) 1 else 0)

  action init = {
    nondet init_mode = Set(0, 1, 2).oneOf()
    val z = init_slots(init_mode)
    all {
      st' = z,
      prev' = z,
      last' = Init(init_mode),
      faulted' = false,
      steps' = 0,
      last_pub_ok' = false,
      last_replaced' = 0,
      last_task' = m::Task_Wait,
      last_gen_ok' = false,
      last_delivery' = m::Delivery_Drop,
      last_fin_ticket' = 0,
      last_dropped' = 0,
      last_inv_ok' = false,
      last_del_out' = m::Delivery_Drop,
      last_del_ticket' = 0,
      last_del_ver' = 0,
      last_del_expired' = false,
      saw_deliver_downgraded' = false,
      saw_generate_done' = false,
      saw_generate_cancelled' = false,
      saw_generate_late' = false,
      opening_ver' = 0,
      running_ver' = 0,
      last_fin_ver' = 0,
      fail_transitions' = 0,
      published_count' = 0,
      ended_count' = 0,
      taken_count' = 0,
      finished_count' = 0,
      active_ticket' = 0,
      double_ended' = false,
      saw_reload_while_open' = false,
      saw_second_open' = false,
    }
  }

  action do_publish = {
    nondet mode = Set(0, 1, 2, 3, 4).oneOf()
    val k = if (mode == 0) 0 else if (mode == 3) 2 else 1
    val t = if (mode == 4) st.latest else st.latest + 1
    val r = m::publish(st, t, kind_of(k))
    val queued = not(r.fault) and r.ret.outcome == m::Publish_Outcome_Queued
    val end_wait = if (queued and r.ret.replaced != 0) 1 else 0
    val end_run = if (queued and st.running != 0 and st.running_kind != m::Kind_None and st.running == st.latest) 1 else 0
    val bad_end = queued and r.ret.replaced != 0 and r.ret.replaced != st.waiting
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Publish({ ticket: t, kind: k }),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_pub_ok' = (r.ret.outcome == m::Publish_Outcome_Queued),
      last_replaced' = r.ret.replaced,
      last_task' = m::Task_Wait,
      last_gen_ok' = false,
      last_delivery' = m::Delivery_Drop,
      last_fin_ticket' = 0,
      last_dropped' = 0,
      last_inv_ok' = false,
      last_del_out' = m::Delivery_Drop,
      last_del_ticket' = 0,
      last_del_ver' = 0,
      last_del_expired' = false,
      saw_deliver_downgraded' = saw_deliver_downgraded,
      saw_generate_done' = saw_generate_done,
      saw_generate_cancelled' = saw_generate_cancelled,
      saw_generate_late' = saw_generate_late,
      opening_ver' = opening_ver,
      running_ver' = running_ver,
      last_fin_ver' = 0,
      fail_transitions' = fail_transitions,
      published_count' = if (queued) published_count + 1 else published_count,
      ended_count' = ended_count + end_wait + end_run,
      taken_count' = taken_count,
      finished_count' = finished_count,
      active_ticket' = active_ticket,
      double_ended' = (double_ended or bad_end),
      saw_reload_while_open' = saw_reload_while_open,
      saw_second_open' = saw_second_open,
    }
  }

  action do_take = {
    all {
      opening_ver == 0,
      {
        val r = m::take(st)
        val ok = not(r.fault)
        val got_open = ok and r.ret == m::Task_Open
        val got_score = ok and r.ret == m::Task_Score
        all {
          st' = if (r.fault) st else r.st,
          prev' = st,
          last' = Take,
          faulted' = (faulted or r.fault),
          steps' = steps + 1,
          last_pub_ok' = false,
          last_replaced' = 0,
          last_task' = r.ret,
          last_gen_ok' = false,
          last_delivery' = m::Delivery_Drop,
          last_fin_ticket' = 0,
          last_dropped' = 0,
          last_inv_ok' = false,
          last_del_out' = m::Delivery_Drop,
          last_del_ticket' = 0,
          last_del_ver' = 0,
          last_del_expired' = false,
          saw_deliver_downgraded' = saw_deliver_downgraded,
          saw_generate_done' = saw_generate_done,
          saw_generate_cancelled' = saw_generate_cancelled,
          saw_generate_late' = saw_generate_late,
          opening_ver' = if (got_open) st.want else opening_ver,
          running_ver' = if (got_score) st.have else running_ver,
          last_fin_ver' = 0,
          fail_transitions' = fail_transitions,
          published_count' = published_count,
          ended_count' = ended_count,
          taken_count' = if (got_score) taken_count + 1 else taken_count,
          finished_count' = finished_count,
          active_ticket' = if (got_score) r.st.running else active_ticket,
          double_ended' = (double_ended or (got_score and active_ticket != 0)),
          saw_reload_while_open' = saw_reload_while_open,
          saw_second_open' = (saw_second_open or (got_open and saw_reload_while_open)),
        }
      }
    }
  }

  action do_begin_generate = {
    all {
      opening_ver == 0,
      {
        val r = m::begin_generate(st)
        all {
          st' = if (r.fault) st else r.st,
          prev' = st,
          last' = BeginGenerate,
          faulted' = (faulted or r.fault),
          steps' = steps + 1,
          last_pub_ok' = false,
          last_replaced' = 0,
          last_task' = m::Task_Wait,
          last_gen_ok' = r.ret,
          last_delivery' = m::Delivery_Drop,
          last_fin_ticket' = 0,
          last_dropped' = 0,
          last_inv_ok' = false,
          last_del_out' = m::Delivery_Drop,
          last_del_ticket' = 0,
          last_del_ver' = 0,
          last_del_expired' = false,
          saw_deliver_downgraded' = saw_deliver_downgraded,
          saw_generate_done' = saw_generate_done,
          saw_generate_cancelled' = saw_generate_cancelled,
          saw_generate_late' = saw_generate_late,
          opening_ver' = opening_ver,
          running_ver' = running_ver,
          last_fin_ver' = 0,
          fail_transitions' = fail_transitions,
          published_count' = published_count,
          ended_count' = ended_count,
          taken_count' = taken_count,
          finished_count' = finished_count,
          active_ticket' = active_ticket,
          double_ended' = double_ended,
          saw_reload_while_open' = saw_reload_while_open,
          saw_second_open' = saw_second_open,
        }
      }
    }
  }

  action do_finish = {
    nondet sc = Set(0, 1, 2, 3).oneOf()
    all {
      opening_ver == 0,
      st.running != 0 or steps == 0,
      {
        val r = m::finish(st, status_of(sc))
        val ok = not(r.fault)
        val did_finish = ok and r.ret.ticket != 0
        val end_run = if (did_finish and r.ret.delivery != m::Delivery_Drop) 1 else 0
        val end_drop = if (ok and r.ret.dropped != 0) 1 else 0
        val bad_fin = did_finish and r.ret.ticket != active_ticket
        val bad_drop = ok and r.ret.dropped != 0 and r.ret.dropped != st.waiting
        val bad_del = did_finish and r.ret.delivery != m::Delivery_Drop and (st.running != st.latest or st.running_kind == m::Kind_None)
        all {
          st' = if (r.fault) st else r.st,
          prev' = st,
          last' = Finish(sc),
          faulted' = (faulted or r.fault),
          steps' = steps + 1,
          last_pub_ok' = false,
          last_replaced' = 0,
          last_task' = m::Task_Wait,
          last_gen_ok' = false,
          last_delivery' = r.ret.delivery,
          last_fin_ticket' = r.ret.ticket,
          last_dropped' = r.ret.dropped,
          last_inv_ok' = false,
          last_del_out' = m::Delivery_Drop,
          last_del_ticket' = 0,
          last_del_ver' = 0,
          last_del_expired' = false,
          saw_deliver_downgraded' = saw_deliver_downgraded,
          saw_generate_done' = (saw_generate_done or (did_finish and st.generating and status_of(sc) == m::Finish_Status_Done and r.ret.delivery == m::Delivery_Scores)),
          saw_generate_cancelled' = (saw_generate_cancelled or (did_finish and st.generating and (st.cancel or status_of(sc) == m::Finish_Status_Cancelled) and r.ret.delivery != m::Delivery_Scores)),
          saw_generate_late' = (saw_generate_late or (did_finish and st.generating and status_of(sc) == m::Finish_Status_Deadline and r.ret.delivery == m::Delivery_Status)),
          opening_ver' = opening_ver,
          running_ver' = if (did_finish) 0 else running_ver,
          last_fin_ver' = if (did_finish) running_ver else 0,
          fail_transitions' = if (did_finish and st.model == m::Model_Ready and status_of(sc) == m::Finish_Status_Failed) fail_transitions + 1 else fail_transitions,
          published_count' = published_count,
          ended_count' = ended_count + end_run + end_drop,
          taken_count' = taken_count,
          finished_count' = if (did_finish) finished_count + 1 else finished_count,
          active_ticket' = if (did_finish) 0 else active_ticket,
          double_ended' = (double_ended or bad_fin or bad_drop or bad_del),
          saw_reload_while_open' = saw_reload_while_open,
          saw_second_open' = saw_second_open,
        }
      }
    }
  }

  action do_reload = {
    val r = m::reload(st)
    val ok = not(r.fault)
    val end_drop = if (ok and r.ret != 0) 1 else 0
    val bad_drop = ok and r.ret != 0 and r.ret != st.waiting
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Reload,
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_pub_ok' = false,
      last_replaced' = 0,
      last_task' = m::Task_Wait,
      last_gen_ok' = false,
      last_delivery' = m::Delivery_Drop,
      last_fin_ticket' = 0,
      last_dropped' = r.ret,
      last_inv_ok' = false,
      last_del_out' = m::Delivery_Drop,
      last_del_ticket' = 0,
      last_del_ver' = 0,
      last_del_expired' = false,
      saw_deliver_downgraded' = saw_deliver_downgraded,
      saw_generate_done' = saw_generate_done,
      saw_generate_cancelled' = saw_generate_cancelled,
      saw_generate_late' = saw_generate_late,
      opening_ver' = opening_ver,
      running_ver' = running_ver,
      last_fin_ver' = 0,
      fail_transitions' = fail_transitions,
      published_count' = published_count,
      ended_count' = ended_count + end_drop,
      taken_count' = taken_count,
      finished_count' = finished_count,
      active_ticket' = active_ticket,
      double_ended' = (double_ended or bad_drop),
      saw_reload_while_open' = (saw_reload_while_open or (ok and not(st.stopping) and opening_ver != 0)),
      saw_second_open' = saw_second_open,
    }
  }

  action do_opened = {
    nondet ok_flag = Set(true, false).oneOf()
    val ver = opening_ver
    all {
      opening_ver != 0 or steps == 0,
      {
        val r = m::opened(st, ver, ok_flag)
        val no_f = not(r.fault)
        val applied = no_f and st.running == 0 and ver != 0 and ver <= st.want
        val end_drop = if (applied and r.ret != 0) 1 else 0
        val bad_drop = applied and r.ret != 0 and r.ret != st.waiting
        all {
          st' = if (r.fault) st else r.st,
          prev' = st,
          last' = Opened({ version: ver, ok: ok_flag }),
          faulted' = (faulted or r.fault),
          steps' = steps + 1,
          last_pub_ok' = false,
          last_replaced' = 0,
          last_task' = m::Task_Wait,
          last_gen_ok' = false,
          last_delivery' = m::Delivery_Drop,
          last_fin_ticket' = 0,
          last_dropped' = r.ret,
          last_inv_ok' = false,
          last_del_out' = m::Delivery_Drop,
          last_del_ticket' = 0,
          last_del_ver' = 0,
          last_del_expired' = false,
          saw_deliver_downgraded' = saw_deliver_downgraded,
          saw_generate_done' = saw_generate_done,
          saw_generate_cancelled' = saw_generate_cancelled,
          saw_generate_late' = saw_generate_late,
          opening_ver' = if (applied) 0 else opening_ver,
          running_ver' = running_ver,
          last_fin_ver' = 0,
          fail_transitions' = fail_transitions,
          published_count' = published_count,
          ended_count' = ended_count + end_drop,
          taken_count' = taken_count,
          finished_count' = finished_count,
          active_ticket' = active_ticket,
          double_ended' = (double_ended or bad_drop),
          saw_reload_while_open' = saw_reload_while_open,
          saw_second_open' = saw_second_open,
        }
      }
    }
  }

  action do_invalidate = {
    nondet t = Set(0, st.waiting, st.running, st.latest).oneOf()
    val r = m::invalidate(st, t)
    val ok = not(r.fault)
    val was_live = t != 0 and (st.waiting == t or (st.running == t and st.running_kind != m::Kind_None and t == st.latest))
    val end_inv = if (ok and r.ret and was_live) 1 else 0
    val valid_inv = t != 0 and (was_live or (t == st.latest and not(st.latest_invalidated)))
    val bad_inv = ok and r.ret and not(valid_inv)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Invalidate(t),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_pub_ok' = false,
      last_replaced' = 0,
      last_task' = m::Task_Wait,
      last_gen_ok' = false,
      last_delivery' = m::Delivery_Drop,
      last_fin_ticket' = 0,
      last_dropped' = 0,
      last_inv_ok' = r.ret,
      last_del_out' = m::Delivery_Drop,
      last_del_ticket' = 0,
      last_del_ver' = 0,
      last_del_expired' = false,
      saw_deliver_downgraded' = saw_deliver_downgraded,
      saw_generate_done' = saw_generate_done,
      saw_generate_cancelled' = saw_generate_cancelled,
      saw_generate_late' = saw_generate_late,
      opening_ver' = opening_ver,
      running_ver' = running_ver,
      last_fin_ver' = 0,
      fail_transitions' = fail_transitions,
      published_count' = published_count,
      ended_count' = ended_count + end_inv,
      taken_count' = taken_count,
      finished_count' = finished_count,
      active_ticket' = active_ticket,
      double_ended' = (double_ended or bad_inv),
      saw_reload_while_open' = saw_reload_while_open,
      saw_second_open' = saw_second_open,
    }
  }

  action do_deliver = {
    val prev_t = if (st.latest > 0) st.latest - 1 else 0
    val prev_v = if (st.want > 1) st.want - 1 else 0
    nondet mode = Set(0, 1, 2, 3, 4, 5).oneOf()
    val t = if (mode == 1) prev_t else st.latest
    val ver = if (mode == 2) prev_v else st.want
    val init_d = if (mode == 5) 0 else if (mode == 4) 1 else 2
    val exp = (mode == 3)
    val r = m::deliver(st, t, ver, delivery_of(init_d), exp)
    val ok = not(r.fault)
    val downgraded = ok and delivery_of(init_d) == m::Delivery_Scores and r.ret != m::Delivery_Scores
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Deliver({ ticket: t, model_version: ver, initial: init_d, expired: exp }),
      faulted' = (faulted or r.fault),
      steps' = steps + 1,
      last_pub_ok' = false,
      last_replaced' = 0,
      last_task' = m::Task_Wait,
      last_gen_ok' = false,
      last_delivery' = m::Delivery_Drop,
      last_fin_ticket' = 0,
      last_dropped' = 0,
      last_inv_ok' = false,
      last_del_out' = r.ret,
      last_del_ticket' = t,
      last_del_ver' = ver,
      last_del_expired' = exp,
      saw_deliver_downgraded' = (saw_deliver_downgraded or downgraded),
      saw_generate_done' = saw_generate_done,
      saw_generate_cancelled' = saw_generate_cancelled,
      saw_generate_late' = saw_generate_late,
      opening_ver' = opening_ver,
      running_ver' = running_ver,
      last_fin_ver' = 0,
      fail_transitions' = fail_transitions,
      published_count' = published_count,
      ended_count' = ended_count,
      taken_count' = taken_count,
      finished_count' = finished_count,
      active_ticket' = active_ticket,
      double_ended' = double_ended,
      saw_reload_while_open' = saw_reload_while_open,
      saw_second_open' = saw_second_open,
    }
  }

  action do_stop = {
    all {
      not(st.stopping),
      {
        val r = m::stop(st)
        val ok = not(r.fault)
        val end_drop = if (ok and r.ret != 0) 1 else 0
        val bad_drop = ok and r.ret != 0 and r.ret != st.waiting
        all {
          st' = if (r.fault) st else r.st,
          prev' = st,
          last' = Stop,
          faulted' = (faulted or r.fault),
          steps' = steps + 1,
          last_pub_ok' = false,
          last_replaced' = 0,
          last_task' = m::Task_Wait,
          last_gen_ok' = false,
          last_delivery' = m::Delivery_Drop,
          last_fin_ticket' = 0,
          last_dropped' = r.ret,
          last_inv_ok' = false,
          last_del_out' = m::Delivery_Drop,
          last_del_ticket' = 0,
          last_del_ver' = 0,
          last_del_expired' = false,
          saw_deliver_downgraded' = saw_deliver_downgraded,
          saw_generate_done' = saw_generate_done,
          saw_generate_cancelled' = saw_generate_cancelled,
          saw_generate_late' = saw_generate_late,
          opening_ver' = opening_ver,
          running_ver' = running_ver,
          last_fin_ver' = 0,
          fail_transitions' = fail_transitions,
          published_count' = published_count,
          ended_count' = ended_count + end_drop,
          taken_count' = taken_count,
          finished_count' = finished_count,
          active_ticket' = active_ticket,
          double_ended' = (double_ended or bad_drop),
          saw_reload_while_open' = saw_reload_while_open,
          saw_second_open' = saw_second_open,
        }
      }
    }
  }

  action step = any {
    do_publish,
    do_take,
    do_begin_generate,
    do_finish,
    do_opened,
    any {
      do_reload,
      do_invalidate,
      any {
        do_deliver,
        do_stop,
      },
    },
  }

  // ---- Independent protocol invariants (design 9.1) ----

  val no_fault = not(faulted)

  val one_running = and {
    st.running == active_ticket,
    st.running != 0 implies st.running <= st.latest,
    (last == Take and prev.running != 0) implies (last_task == m::Task_Wait and st == prev),
  }

  val latest_wins = and {
    last_delivery == m::Delivery_Scores implies (last_fin_ticket == st.latest and last_fin_ticket == prev.running and prev.running_kind != m::Kind_None),
    last_del_out == m::Delivery_Scores implies (last_del_ticket == st.latest and last_del_ticket != 0 and not(st.latest_invalidated)),
  }

  val finish_once = and {
    taken_count == finished_count + (if (st.running != 0) 1 else 0),
    not(double_ended),
  }

  val cancel_reaches =
    (st.running != 0 and st.running != st.latest) implies st.cancel

  val stop_drains = and {
    prev.stopping implies (last != Take or last_task == m::Task_Stop or last_task == m::Task_Wait),
    (last == Take and prev.stopping and prev.running == 0) implies last_task == m::Task_Stop,
    last == Stop implies (st.stopping and st.waiting == 0 and (prev.running != 0 implies st.cancel)),
  }

  val off_after_three = and {
    st.fails <= 3,
    st.fails >= 3 implies st.model == m::Model_Off,
    (st.model == m::Model_Off and last == Take) implies last_task != m::Task_Score,
    (last == Reload and not(prev.stopping)) implies (st.fails == 0 and st.model == m::Model_Loading and st.want == prev.want + 1),
  }

  val ready_is_wanted = and {
    st.model == m::Model_Ready implies st.have == st.want,
    (prev.model != m::Model_Ready and last == Take) implies last_task != m::Task_Score,
    (last == Take and prev.running == 0 and not(prev.stopping) and prev.want != prev.have) implies last_task == m::Task_Open,
    (last == Take and prev.running == 0 and not(prev.stopping) and prev.want == prev.have and prev.model == m::Model_Ready and prev.waiting != 0) implies last_task == m::Task_Score,
  }

  val reload_cancels = and {
    last_delivery == m::Delivery_Scores implies (st.model == m::Model_Ready and st.have == st.want and last_fin_ver == st.want and not(st.stopping)),
    last_del_out == m::Delivery_Scores implies (st.model == m::Model_Ready and st.have == st.want and last_del_ver == st.want and not(st.stopping) and not(last_del_expired)),
  }

  val none_forgotten = and {
    not(double_ended),
    published_count == ended_count + live_count(st),
    st.waiting == 0 implies st.waiting_kind == m::Kind_None,
    st.running == 0 implies st.running_kind == m::Kind_None,
    st.waiting != 0 implies st.waiting == st.latest,
    (st.waiting != 0 and st.running != 0) implies st.running < st.waiting,
  }

  val generate_safe = and {
    st.generating implies (st.running != 0 and (st.running_kind == m::Kind_Rank or (st.running_kind == m::Kind_None and st.cancel))),
    (st.generating and (st.stopping or st.have != st.want or st.running != st.latest or st.latest_invalidated)) implies st.cancel,
  }

  val transition_contract = match last {
    | Init(_) => true
    | Publish(p) => {
        val rank_busy = (prev.waiting != 0 and prev.waiting_kind == m::Kind_Rank) or (prev.running != 0 and prev.running_kind == m::Kind_Rank)
        val should_refuse = prev.stopping or prev.model == m::Model_Off or kind_of(p.kind) == m::Kind_None or p.ticket == 0 or p.ticket <= prev.latest or (kind_of(p.kind) == m::Kind_Check and rank_busy)
        if (should_refuse) {
          not(last_pub_ok) and st == prev and last_replaced == 0
        } else {
          last_pub_ok and st.waiting == p.ticket and st.waiting_kind == kind_of(p.kind) and st.latest == p.ticket and not(st.latest_invalidated) and last_replaced == prev.waiting and (prev.running != 0 implies st.cancel)
        }
      }
    | Take =>
        if (prev.running != 0) (last_task == m::Task_Wait and st == prev)
        else if (prev.stopping) (last_task == m::Task_Stop and st == prev)
        else if (prev.want != prev.have) (last_task == m::Task_Open and st == prev)
        else if (prev.model == m::Model_Ready and prev.waiting != 0) (last_task == m::Task_Score and st.running == prev.waiting and st.running_kind == prev.waiting_kind and st.waiting == 0 and st.waiting_kind == m::Kind_None and not(st.generating) and not(st.cancel))
        else (last_task == m::Task_Wait and st == prev)
    | BeginGenerate => {
        val can_gen = prev.running != 0 and prev.running_kind == m::Kind_Rank and not(prev.generating) and not(prev.cancel)
        if (can_gen) {
          and {
            last_gen_ok,
            prev.running == prev.latest,
            not(prev.latest_invalidated),
            not(prev.stopping),
            prev.model == m::Model_Ready,
            prev.have == prev.want,
            st == { ...prev, generating: true },
          }
        } else {
          not(last_gen_ok) and st == prev
        }
      }
    | Finish(sc) => {
        if (prev.running == 0) {
          last_delivery == m::Delivery_Drop and last_fin_ticket == 0 and st == prev
        } else {
          val s = status_of(sc)
          val stale = prev.running != prev.latest or prev.running_kind == m::Kind_None
          val expect_off = prev.model == m::Model_Ready and s == m::Finish_Status_Failed and prev.fails + 1 >= 3
          val expect_del =
            if (stale) m::Delivery_Drop
            else if (s != m::Finish_Status_Done or prev.cancel or prev.model != m::Model_Ready or prev.have != prev.want or prev.stopping or expect_off) m::Delivery_Status
            else m::Delivery_Scores
          and {
            st.running == 0,
            st.running_kind == m::Kind_None,
            not(st.generating),
            not(st.cancel),
            last_fin_ticket == prev.running,
            last_delivery == expect_del,
            (prev.model == m::Model_Ready and s == m::Finish_Status_Done) implies st.fails == 0,
            (prev.model == m::Model_Ready and s == m::Finish_Status_Failed) implies st.fails == prev.fails + 1,
            expect_off implies (st.model == m::Model_Off and st.waiting == 0 and last_dropped == prev.waiting),
          }
        }
      }
    | Reload =>
        if (prev.stopping) {
          st == prev and last_dropped == 0
        } else {
          st.want == prev.want + 1 and st.model == m::Model_Loading and st.fails == 0 and st.waiting == 0 and last_dropped == prev.waiting and (prev.running != 0 implies st.cancel)
        }
    | Opened(o) =>
        if (prev.running != 0 or o.version == 0 or o.version > prev.want) {
          st == prev and last_dropped == 0
        } else if (o.version != prev.want) {
          st.have == o.version and st.model == m::Model_Loading and last_dropped == 0
        } else if (o.ok and not(prev.stopping)) {
          st.have == o.version and st.model == m::Model_Ready and st.fails == 0 and last_dropped == 0
        } else {
          st.have == o.version and st.model == m::Model_Off and st.waiting == 0 and last_dropped == prev.waiting
        }
    | Invalidate(t) =>
        if (t == 0) {
          not(last_inv_ok) and st == prev
        } else if (prev.waiting == t) {
          last_inv_ok and st.waiting == 0 and st.waiting_kind == m::Kind_None and st.latest_invalidated
        } else if (prev.running == t and prev.running_kind != m::Kind_None and t == prev.latest) {
          last_inv_ok and st.running_kind == m::Kind_None and st.cancel and st.latest_invalidated
        } else if (t == prev.latest and not(prev.latest_invalidated)) {
          last_inv_ok and st.latest_invalidated and st.waiting == prev.waiting and st.running == prev.running
        } else {
          not(last_inv_ok) and st == prev
        }
    | Deliver(d) => {
        val init_del = delivery_of(d.initial)
        val expect_del =
          if (init_del == m::Delivery_Drop or d.ticket == 0 or d.ticket != prev.latest or prev.latest_invalidated) m::Delivery_Drop
          else if (init_del != m::Delivery_Scores or prev.stopping or d.expired) m::Delivery_Status
          else if (prev.model != m::Model_Ready or prev.have != prev.want or d.model_version != prev.want) m::Delivery_Status
          else m::Delivery_Scores
        st == prev and last_del_out == expect_del
      }
    | Stop =>
        st.stopping and st.waiting == 0 and st.waiting_kind == m::Kind_None and last_dropped == prev.waiting and (prev.running != 0 implies st.cancel)
  }

  val safe = and {
    no_fault,
    one_running,
    latest_wins,
    finish_once,
    cancel_reaches,
    stop_drains,
    off_after_three,
    ready_is_wanted,
    reload_cancels,
    none_forgotten,
    generate_safe,
    transition_contract,
  }

  // ---- Reachability witnesses (each MUST be violated by simulation) ----

  val reload_lands_witness =
    not(saw_reload_while_open and saw_second_open and st.model == m::Model_Ready and st.have == st.want)

  val off_after_three_witness =
    not(st.fails == 3 and st.model == m::Model_Off and fail_transitions >= 3)

  val scores_delivered_witness =
    not(last_delivery == m::Delivery_Scores)

  val deliver_downgraded_witness =
    not(saw_deliver_downgraded)

  val generate_done_witness =
    not(saw_generate_done)

  val generate_cancelled_witness =
    not(saw_generate_cancelled)

  val generate_late_witness =
    not(saw_generate_late)
}

// ============================================================================
// Exhaustive Veil verification module (`request_check_spec`)
// ============================================================================
// Restructured from `request_spec` for exhaustive Veil model checking over all
// reachable states:
// 1. Groups state variables into records (`obs`, `g`) and omits witness-only
//    bookkeeping (`saw_*`, `steps`, `fail_transitions`) so Lean elaboration stays
//    well below its recursion depth limit.
// 2. Uses a distinct sum type (`ReqAction`) to avoid Quint 0.35.0's multi-module
//    sum-type collision in Veil.
// 3. Applies an exact order-preserving quotient on unbounded ticket numbers and
//    model versions before each step:
//      - `core/request` only compares tickets (`waiting`, `running`, `latest`)
//        for zero, equality, and strict ordering, and increments `latest`.
//        Rebasing positive tickets to `{1, 2}` preserves every transition and
//        invariant identically.
//      - `core/request` only compares versions (`want`, `have`, `opening_ver`,
//        `running_ver`) for zero, equality, and ordering (plus `MAX_WANT`), and
//        increments `want`. Ranking positive versions into `{1, 2, 3, 4}` is an
//        exact order-preserving bisimulation.
//      - Monotone counters `(published_count, ended_count)` and
//        `(taken_count, finished_count)` are replaced by their exact differences
//        `in_flight` and `run_balance`, checking the identical balance invariants.
module request_check_spec {
  import request as m from "./extracted/request"

  type ReqAction =
    | RInit(int)
    | RPublish({ ticket: int, kind: int })
    | RTake
    | RBeginGenerate
    | RFinish(int)
    | RReload
    | ROpened({ version: int, ok: bool })
    | RInvalidate(int)
    | RDeliver({ ticket: int, model_version: int, initial: int, expired: bool })
    | RStop

  type ReqObs = {
    faulted: bool,
    last_pub_ok: bool,
    last_replaced: int,
    last_task: m::Task,
    last_gen_ok: bool,
    last_delivery: m::Delivery,
    last_fin_ticket: int,
    last_dropped: int,
    last_inv_ok: bool,
    last_del_out: m::Delivery,
    last_del_ticket: int,
    last_del_ver: int,
    last_del_expired: bool,
  }

  type ReqGhost = {
    opening_ver: int,
    running_ver: int,
    last_fin_ver: int,
    in_flight: int,
    run_balance: int,
    active_ticket: int,
    double_ended: bool,
  }

  pure def kind_of(k: int): m::Kind =
    if (k == 1) m::Kind_Rank
    else if (k == 2) m::Kind_Check
    else m::Kind_None

  pure def status_of(s: int): m::Finish_Status =
    if (s == 0) m::Finish_Status_Done
    else if (s == 1) m::Finish_Status_Cancelled
    else if (s == 2) m::Finish_Status_Deadline
    else m::Finish_Status_Failed

  pure def delivery_of(d: int): m::Delivery =
    if (d == 0) m::Delivery_Drop
    else if (d == 1) m::Delivery_Status
    else m::Delivery_Scores

  pure val Z: m::Slots = {
    waiting: 0, running: 0,
    waiting_kind: m::Kind_None, running_kind: m::Kind_None,
    latest: 0, latest_invalidated: false, generating: false,
    cancel: false, stopping: false,
    model: m::Model_Loading, want: 1, have: 0, fails: 0,
  }

  pure def init_slots(mode: int): m::Slots =
    if (mode == 0) Z
    else if (mode == 1) { ...Z, model: m::Model_Ready, have: 1, fails: 0 }
    else { ...Z, model: m::Model_Ready, have: 1, fails: 2 }

  pure val EMPTY_OBS: ReqObs = {
    faulted: false, last_pub_ok: false, last_replaced: 0,
    last_task: m::Task_Wait, last_gen_ok: false,
    last_delivery: m::Delivery_Drop, last_fin_ticket: 0, last_dropped: 0,
    last_inv_ok: false, last_del_out: m::Delivery_Drop,
    last_del_ticket: 0, last_del_ver: 0, last_del_expired: false,
  }

  pure def live_count(s: m::Slots): int =
    (if (s.waiting != 0) 1 else 0) +
    (if (s.running != 0 and s.running_kind != m::Kind_None and s.running == s.latest) 1 else 0)

  pure def norm_ticket(x: int, run_t: int, lat_t: int): int =
    if (x <= 0) x
    else if (run_t != 0 and run_t < lat_t) (if (x == run_t) 1 else if (x == lat_t) 2 else x)
    else if (lat_t > 0 and x == lat_t) 1
    else x

  pure def rank_ver(v: int, a: int, b: int, c: int, d: int): int =
    if (v <= 0) v
    else
      1
      + (if (a > 0 and a < v) 1 else 0)
      + (if (b > 0 and b < v and b != a) 1 else 0)
      + (if (c > 0 and c < v and c != a and c != b) 1 else 0)
      + (if (d > 0 and d < v and d != a and d != b and d != c) 1 else 0)

  pure def rebase_slots(s: m::Slots, gg: ReqGhost): m::Slots = {
    val nt_w = norm_ticket(s.waiting, s.running, s.latest)
    val nt_r = norm_ticket(s.running, s.running, s.latest)
    val nt_l = norm_ticket(s.latest, s.running, s.latest)
    val nv_want = rank_ver(s.want, s.have, gg.opening_ver, gg.running_ver, s.want)
    val nv_have = rank_ver(s.have, s.have, gg.opening_ver, gg.running_ver, s.want)
    { ...s, waiting: nt_w, running: nt_r, latest: nt_l, want: nv_want, have: nv_have }
  }

  pure def rebase_ghost(s: m::Slots, gg: ReqGhost): ReqGhost = {
    val nv_open = rank_ver(gg.opening_ver, s.have, gg.opening_ver, gg.running_ver, s.want)
    val nv_run = rank_ver(gg.running_ver, s.have, gg.opening_ver, gg.running_ver, s.want)
    val nt_act = norm_ticket(gg.active_ticket, s.running, s.latest)
    { ...gg, opening_ver: nv_open, running_ver: nv_run, active_ticket: nt_act }
  }

  var st: m::Slots
  var prev: m::Slots
  var last: ReqAction
  var obs: ReqObs
  var g: ReqGhost

  action init = {
    nondet init_mode = Set(0, 1, 2).oneOf()
    val z = init_slots(init_mode)
    all {
      st' = z,
      prev' = z,
      last' = RInit(init_mode),
      obs' = EMPTY_OBS,
      g' = {
        opening_ver: 0, running_ver: 0, last_fin_ver: 0,
        in_flight: 0, run_balance: 0, active_ticket: 0, double_ended: false,
      },
    }
  }

  action do_publish = {
    val s0 = rebase_slots(st, g)
    val g0 = rebase_ghost(st, g)
    nondet mode = Set(0, 1, 2, 3, 4).oneOf()
    val k = if (mode == 0) 0 else if (mode == 3) 2 else 1
    val t = if (mode == 4) s0.latest else s0.latest + 1
    val r = m::publish(s0, t, kind_of(k))
    val queued = not(r.fault) and r.ret.outcome == m::Publish_Outcome_Queued
    val end_wait = if (queued and r.ret.replaced != 0) 1 else 0
    val end_run = if (queued and s0.running != 0 and s0.running_kind != m::Kind_None and s0.running == s0.latest) 1 else 0
    val bad_end = queued and r.ret.replaced != 0 and r.ret.replaced != s0.waiting
    all {
      st' = if (r.fault) s0 else r.st,
      prev' = s0,
      last' = RPublish({ ticket: t, kind: k }),
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), last_pub_ok: (r.ret.outcome == m::Publish_Outcome_Queued), last_replaced: r.ret.replaced },
      g' = { ...g0, last_fin_ver: 0, in_flight: g0.in_flight + (if (queued) 1 else 0) - end_wait - end_run, double_ended: (g0.double_ended or bad_end) },
    }
  }

  action do_take = all {
    g.opening_ver == 0,
    {
      val s0 = rebase_slots(st, g)
      val g0 = rebase_ghost(st, g)
      val r = m::take(s0)
      val ok = not(r.fault)
      val got_open = ok and r.ret == m::Task_Open
      val got_score = ok and r.ret == m::Task_Score
      all {
        st' = if (r.fault) s0 else r.st,
        prev' = s0,
        last' = RTake,
        obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), last_task: r.ret },
        g' = {
          ...g0,
          opening_ver: if (got_open) s0.want else g0.opening_ver,
          running_ver: if (got_score) s0.have else g0.running_ver,
          last_fin_ver: 0,
          run_balance: if (got_score) g0.run_balance + 1 else g0.run_balance,
          active_ticket: if (got_score) r.st.running else g0.active_ticket,
          double_ended: (g0.double_ended or (got_score and g0.active_ticket != 0)),
        },
      }
    }
  }

  action do_begin_generate = all {
    g.opening_ver == 0,
    {
      val s0 = rebase_slots(st, g)
      val g0 = rebase_ghost(st, g)
      val r = m::begin_generate(s0)
      all {
        st' = if (r.fault) s0 else r.st,
        prev' = s0,
        last' = RBeginGenerate,
        obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), last_gen_ok: r.ret },
        g' = { ...g0, last_fin_ver: 0 },
      }
    }
  }

  action do_finish = all {
    g.opening_ver == 0,
    {
      val s0 = rebase_slots(st, g)
      val g0 = rebase_ghost(st, g)
      nondet sc = Set(0, 1, 2, 3).oneOf()
      val r = m::finish(s0, status_of(sc))
      val ok = not(r.fault)
      val did_finish = ok and r.ret.ticket != 0
      val end_run = if (did_finish and r.ret.delivery != m::Delivery_Drop) 1 else 0
      val end_drop = if (ok and r.ret.dropped != 0) 1 else 0
      val bad_fin = did_finish and r.ret.ticket != g0.active_ticket
      val bad_drop = ok and r.ret.dropped != 0 and r.ret.dropped != s0.waiting
      val bad_del = did_finish and r.ret.delivery != m::Delivery_Drop and (s0.running != s0.latest or s0.running_kind == m::Kind_None)
      all {
        st' = if (r.fault) s0 else r.st,
        prev' = s0,
        last' = RFinish(sc),
        obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), last_delivery: r.ret.delivery, last_fin_ticket: r.ret.ticket, last_dropped: r.ret.dropped },
        g' = {
          ...g0,
          running_ver: if (did_finish) 0 else g0.running_ver,
          last_fin_ver: if (did_finish) g0.running_ver else 0,
          in_flight: g0.in_flight - end_run - end_drop,
          run_balance: if (did_finish) g0.run_balance - 1 else g0.run_balance,
          active_ticket: if (did_finish) 0 else g0.active_ticket,
          double_ended: (g0.double_ended or bad_fin or bad_drop or bad_del),
        },
      }
    }
  }

  action do_reload = {
    val s0 = rebase_slots(st, g)
    val g0 = rebase_ghost(st, g)
    val r = m::reload(s0)
    val ok = not(r.fault)
    val end_drop = if (ok and r.ret != 0) 1 else 0
    val bad_drop = ok and r.ret != 0 and r.ret != s0.waiting
    all {
      st' = if (r.fault) s0 else r.st,
      prev' = s0,
      last' = RReload,
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), last_dropped: r.ret },
      g' = { ...g0, last_fin_ver: 0, in_flight: g0.in_flight - end_drop, double_ended: (g0.double_ended or bad_drop) },
    }
  }

  action do_opened = {
    val s0 = rebase_slots(st, g)
    val g0 = rebase_ghost(st, g)
    nondet ok_flag = Set(true, false).oneOf()
    val ver = g0.opening_ver
    val r = m::opened(s0, ver, ok_flag)
    val no_f = not(r.fault)
    val applied = no_f and s0.running == 0 and ver != 0 and ver <= s0.want
    val end_drop = if (applied and r.ret != 0) 1 else 0
    val bad_drop = applied and r.ret != 0 and r.ret != s0.waiting
    all {
      st' = if (r.fault) s0 else r.st,
      prev' = s0,
      last' = ROpened({ version: ver, ok: ok_flag }),
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), last_dropped: r.ret },
      g' = {
        ...g0,
        opening_ver: if (applied) 0 else g0.opening_ver,
        last_fin_ver: 0,
        in_flight: g0.in_flight - end_drop,
        double_ended: (g0.double_ended or bad_drop),
      },
    }
  }

  action do_invalidate = {
    val s0 = rebase_slots(st, g)
    val g0 = rebase_ghost(st, g)
    nondet t = Set(0, s0.waiting, s0.running, s0.latest).oneOf()
    val r = m::invalidate(s0, t)
    val ok = not(r.fault)
    val was_live = t != 0 and (s0.waiting == t or (s0.running == t and s0.running_kind != m::Kind_None and t == s0.latest))
    val end_inv = if (ok and r.ret and was_live) 1 else 0
    val valid_inv = t != 0 and (was_live or (t == s0.latest and not(s0.latest_invalidated)))
    val bad_inv = ok and r.ret and not(valid_inv)
    all {
      st' = if (r.fault) s0 else r.st,
      prev' = s0,
      last' = RInvalidate(t),
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), last_inv_ok: r.ret },
      g' = { ...g0, last_fin_ver: 0, in_flight: g0.in_flight - end_inv, double_ended: (g0.double_ended or bad_inv) },
    }
  }

  action do_deliver = {
    val s0 = rebase_slots(st, g)
    val g0 = rebase_ghost(st, g)
    val prev_t = if (s0.latest > 0) s0.latest - 1 else 0
    val prev_v = if (s0.want > 1) s0.want - 1 else 0
    nondet mode = Set(0, 1, 2, 3, 4, 5).oneOf()
    val t = if (mode == 1) prev_t else s0.latest
    val ver = if (mode == 2) prev_v else s0.want
    val init_d = if (mode == 5) 0 else if (mode == 4) 1 else 2
    val exp = (mode == 3)
    val r = m::deliver(s0, t, ver, delivery_of(init_d), exp)
    all {
      st' = if (r.fault) s0 else r.st,
      prev' = s0,
      last' = RDeliver({ ticket: t, model_version: ver, initial: init_d, expired: exp }),
      obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), last_del_out: r.ret, last_del_ticket: t, last_del_ver: ver, last_del_expired: exp },
      g' = { ...g0, last_fin_ver: 0 },
    }
  }

  action do_stop = all {
    not(st.stopping),
    {
      val s0 = rebase_slots(st, g)
      val g0 = rebase_ghost(st, g)
      val r = m::stop(s0)
      val ok = not(r.fault)
      val end_drop = if (ok and r.ret != 0) 1 else 0
      val bad_drop = ok and r.ret != 0 and r.ret != s0.waiting
      all {
        st' = if (r.fault) s0 else r.st,
        prev' = s0,
        last' = RStop,
        obs' = { ...EMPTY_OBS, faulted: (obs.faulted or r.fault), last_dropped: r.ret },
        g' = { ...g0, last_fin_ver: 0, in_flight: g0.in_flight - end_drop, double_ended: (g0.double_ended or bad_drop) },
      }
    }
  }

  action step = any {
    do_publish, do_take, do_begin_generate, do_finish,
    do_opened, do_reload, do_invalidate, do_deliver, do_stop,
  }

  val no_fault = not(obs.faulted)

  val one_running = and {
    st.running == g.active_ticket,
    st.running != 0 implies st.running <= st.latest,
    (last == RTake and prev.running != 0) implies (obs.last_task == m::Task_Wait and st == prev),
  }

  val latest_wins = and {
    obs.last_delivery == m::Delivery_Scores implies (obs.last_fin_ticket == st.latest and obs.last_fin_ticket == prev.running and prev.running_kind != m::Kind_None),
    obs.last_del_out == m::Delivery_Scores implies (obs.last_del_ticket == st.latest and obs.last_del_ticket != 0 and not(st.latest_invalidated)),
  }

  val finish_once = and {
    g.run_balance == (if (st.running != 0) 1 else 0),
    not(g.double_ended),
  }

  val cancel_reaches = (st.running != 0 and st.running != st.latest) implies st.cancel

  val stop_drains = and {
    prev.stopping implies (last != RTake or obs.last_task == m::Task_Stop or obs.last_task == m::Task_Wait),
    (last == RTake and prev.stopping and prev.running == 0) implies obs.last_task == m::Task_Stop,
    last == RStop implies (st.stopping and st.waiting == 0 and (prev.running != 0 implies st.cancel)),
  }

  val off_after_three = and {
    st.fails <= 3,
    st.fails >= 3 implies st.model == m::Model_Off,
    (st.model == m::Model_Off and last == RTake) implies obs.last_task != m::Task_Score,
    (last == RReload and not(prev.stopping)) implies (st.fails == 0 and st.model == m::Model_Loading and st.want == prev.want + 1),
  }

  val ready_is_wanted = and {
    st.model == m::Model_Ready implies st.have == st.want,
    (prev.model != m::Model_Ready and last == RTake) implies obs.last_task != m::Task_Score,
    (last == RTake and prev.running == 0 and not(prev.stopping) and prev.want != prev.have) implies obs.last_task == m::Task_Open,
    (last == RTake and prev.running == 0 and not(prev.stopping) and prev.want == prev.have and prev.model == m::Model_Ready and prev.waiting != 0) implies obs.last_task == m::Task_Score,
  }

  val reload_cancels = and {
    obs.last_delivery == m::Delivery_Scores implies (st.model == m::Model_Ready and st.have == st.want and g.last_fin_ver == st.want and not(st.stopping)),
    obs.last_del_out == m::Delivery_Scores implies (st.model == m::Model_Ready and st.have == st.want and obs.last_del_ver == st.want and not(st.stopping) and not(obs.last_del_expired)),
  }

  val none_forgotten = and {
    not(g.double_ended),
    g.in_flight == live_count(st),
    st.waiting == 0 implies st.waiting_kind == m::Kind_None,
    st.running == 0 implies st.running_kind == m::Kind_None,
    st.waiting != 0 implies st.waiting == st.latest,
    (st.waiting != 0 and st.running != 0) implies st.running < st.waiting,
  }

  val generate_safe = and {
    st.generating implies (st.running != 0 and (st.running_kind == m::Kind_Rank or (st.running_kind == m::Kind_None and st.cancel))),
    (st.generating and (st.stopping or st.have != st.want or st.running != st.latest or st.latest_invalidated)) implies st.cancel,
  }

  val transition_contract = match last {
    | RInit(_) => true
    | RPublish(p) => {
        val rank_busy = (prev.waiting != 0 and prev.waiting_kind == m::Kind_Rank) or (prev.running != 0 and prev.running_kind == m::Kind_Rank)
        val should_refuse = prev.stopping or prev.model == m::Model_Off or kind_of(p.kind) == m::Kind_None or p.ticket == 0 or p.ticket <= prev.latest or (kind_of(p.kind) == m::Kind_Check and rank_busy)
        if (should_refuse) not(obs.last_pub_ok) and st == prev and obs.last_replaced == 0
        else obs.last_pub_ok and st.waiting == p.ticket and st.waiting_kind == kind_of(p.kind) and st.latest == p.ticket and not(st.latest_invalidated) and obs.last_replaced == prev.waiting and (prev.running != 0 implies st.cancel)
      }
    | RTake =>
        if (prev.running != 0) (obs.last_task == m::Task_Wait and st == prev)
        else if (prev.stopping) (obs.last_task == m::Task_Stop and st == prev)
        else if (prev.want != prev.have) (obs.last_task == m::Task_Open and st == prev)
        else if (prev.model == m::Model_Ready and prev.waiting != 0) (obs.last_task == m::Task_Score and st.running == prev.waiting and st.running_kind == prev.waiting_kind and st.waiting == 0 and st.waiting_kind == m::Kind_None and not(st.generating) and not(st.cancel))
        else (obs.last_task == m::Task_Wait and st == prev)
    | RBeginGenerate => {
        val can_gen = prev.running != 0 and prev.running_kind == m::Kind_Rank and not(prev.generating) and not(prev.cancel)
        if (can_gen) (obs.last_gen_ok and prev.running == prev.latest and not(prev.latest_invalidated) and not(prev.stopping) and prev.model == m::Model_Ready and prev.have == prev.want and st == { ...prev, generating: true })
        else (not(obs.last_gen_ok) and st == prev)
      }
    | RFinish(sc) => {
        if (prev.running == 0) (obs.last_delivery == m::Delivery_Drop and obs.last_fin_ticket == 0 and st == prev)
        else {
          val s = status_of(sc)
          val stale = prev.running != prev.latest or prev.running_kind == m::Kind_None
          val expect_off = prev.model == m::Model_Ready and s == m::Finish_Status_Failed and prev.fails + 1 >= 3
          val expect_del =
            if (stale) m::Delivery_Drop
            else if (s != m::Finish_Status_Done or prev.cancel or prev.model != m::Model_Ready or prev.have != prev.want or prev.stopping or expect_off) m::Delivery_Status
            else m::Delivery_Scores
          st.running == 0 and st.running_kind == m::Kind_None and not(st.generating) and not(st.cancel) and
          obs.last_fin_ticket == prev.running and obs.last_delivery == expect_del and
          ((prev.model == m::Model_Ready and s == m::Finish_Status_Done) implies st.fails == 0) and
          ((prev.model == m::Model_Ready and s == m::Finish_Status_Failed) implies st.fails == prev.fails + 1) and
          (expect_off implies (st.model == m::Model_Off and st.waiting == 0 and obs.last_dropped == prev.waiting))
        }
      }
    | RReload =>
        if (prev.stopping) (st == prev and obs.last_dropped == 0)
        else (st.want == prev.want + 1 and st.model == m::Model_Loading and st.fails == 0 and st.waiting == 0 and obs.last_dropped == prev.waiting and (prev.running != 0 implies st.cancel))
    | ROpened(o) =>
        if (prev.running != 0 or o.version == 0 or o.version > prev.want) (st == prev and obs.last_dropped == 0)
        else if (o.version != prev.want) (st.have == o.version and st.model == m::Model_Loading and obs.last_dropped == 0)
        else if (o.ok and not(prev.stopping)) (st.have == o.version and st.model == m::Model_Ready and st.fails == 0 and obs.last_dropped == 0)
        else (st.have == o.version and st.model == m::Model_Off and st.waiting == 0 and obs.last_dropped == prev.waiting)
    | RInvalidate(t) =>
        if (t == 0) (not(obs.last_inv_ok) and st == prev)
        else if (prev.waiting == t) (obs.last_inv_ok and st.waiting == 0 and st.waiting_kind == m::Kind_None and st.latest_invalidated)
        else if (prev.running == t and prev.running_kind != m::Kind_None and t == prev.latest) (obs.last_inv_ok and st.running_kind == m::Kind_None and st.cancel and st.latest_invalidated)
        else if (t == prev.latest and not(prev.latest_invalidated)) (obs.last_inv_ok and st.latest_invalidated and st.waiting == prev.waiting and st.running == prev.running)
        else (not(obs.last_inv_ok) and st == prev)
    | RDeliver(d) => {
        val init_del = delivery_of(d.initial)
        val expect_del =
          if (init_del == m::Delivery_Drop or d.ticket == 0 or d.ticket != prev.latest or prev.latest_invalidated) m::Delivery_Drop
          else if (init_del != m::Delivery_Scores or prev.stopping or d.expired) m::Delivery_Status
          else if (prev.model != m::Model_Ready or prev.have != prev.want or d.model_version != prev.want) m::Delivery_Status
          else m::Delivery_Scores
        st == prev and obs.last_del_out == expect_del
      }
    | RStop =>
        st.stopping and st.waiting == 0 and st.waiting_kind == m::Kind_None and obs.last_dropped == prev.waiting and (prev.running != 0 implies st.cancel)
  }

  val safe = and {
    no_fault, one_running, latest_wins, finish_once, cancel_reaches,
    stop_drains, off_after_three, ready_is_wanted, reload_cancels,
    none_forgotten, generate_safe, transition_contract,
  }
}

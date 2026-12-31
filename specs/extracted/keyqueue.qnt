// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: core/keyqueue
// source-file: keyqueue.odin sha256=500abb0e398bb3d4fdd381eef14c560f64bcdfedafeb6506cbfe1037545f923b
// overflow-default: wrap
// body-sha256: 19cc248cd6167ea174d88a4543e6fef0c64ac5f87e0bf659c31f0168e7a57e41
module keyqueue {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def in_u16(x: int): bool = x >= 0 and x <= 65535
  
  // keyqueue.odin:11:1
  type Event_Kind = Event_Kind_Key | Event_Kind_Commit | Event_Kind_Mode | Event_Kind_Activate | Event_Kind_Deactivate | Event_Kind_Secure_Check | Event_Kind_Start_Check
  // keyqueue.odin:21:1
  type Key_Action = Key_Action_Pass_Through | Key_Action_Drop_Close | Key_Action_Work_Now | Key_Action_Enqueue | Key_Action_Overflow
  // keyqueue.odin:37:1
  type Event_Action = Event_Action_Ignore | Event_Action_Work_Now | Event_Action_Enqueue | Event_Action_Full
  // keyqueue.odin:49:1
  type Pop_Action = Pop_Action_Empty | Pop_Action_Limit_Hit | Pop_Action_Pop
  // keyqueue.odin:29:1
  type Key_Result = { decision: Key_Action, drop_keys: bool, dropped_keys: int, push_secure: bool, resume_drain: bool }
  // keyqueue.odin:44:1
  type Event_Result = { decision: Event_Action, resume_drain: bool }
  // keyqueue.odin:55:1
  type State = { key_cap: int, total_cap: int, drain_limit: int, len: int, key_count: int, active: bool, pending_active: bool, activating: bool, closing: bool, closed: bool, call_open: bool, can_compose: bool, draining: bool, drain_ops: int }
  pure val DEFAULT_KEY_CAP = 256
  pure val DEFAULT_TOTAL_CAP = 272
  pure val DEFAULT_DRAIN_LIMIT = 512
  
  // keyqueue.odin:75:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def key_arrive(state_in: State, secure_now: bool, has_comp: bool, idle_passthrough: bool): { st: State, ret: Key_Result, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { decision: Key_Action_Pass_Through, drop_keys: false, dropped_keys: 0, push_secure: false, resume_drain: false }, l3_need_resume: false, l4_dropped: 0, l5_push_sec: false }
    val f1 = if (f0.st.closed) {
      val f2 = { ...f0, ret: { decision: Key_Action_Pass_Through, drop_keys: false, dropped_keys: 0, push_secure: false, resume_drain: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (f1.st.closing) {
        val f5 = if (((f1.st.call_open and has_comp) and not(secure_now))) {
          val f6 = { ...f1, ret: { decision: Key_Action_Drop_Close, drop_keys: false, dropped_keys: 0, push_secure: false, resume_drain: false }, done: true }
          f6
        } else {
          f1
        }
        val f7 = if (f5.done) f5 else {
          val f8 = { ...f5, ret: { decision: Key_Action_Pass_Through, drop_keys: false, dropped_keys: 0, push_secure: false, resume_drain: false }, done: true }
          f8
        }
        f7
      } else {
        f1
      }
      f4
    }
    val f9 = if (f3.done) f3 else {
      val f10 = if (((not(f3.st.call_open) and not(f3.st.activating)) and (f3.st.len == 0))) {
        val f11 = if (not(f3.st.active)) {
          val f12 = { ...f3, ret: { decision: Key_Action_Pass_Through, drop_keys: false, dropped_keys: 0, push_secure: false, resume_drain: false }, done: true }
          f12
        } else {
          f3
        }
        val f13 = if (f11.done) f11 else {
          val f14 = { ...f11, st: { ...f11.st, call_open: true } }
          f14
        }
        val f15 = if (f13.done) f13 else {
          val f16 = { ...f13, st: { ...f13.st, can_compose: true } }
          f16
        }
        val f17 = if (f15.done) f15 else {
          val f18 = { ...f15, ret: { decision: Key_Action_Work_Now, drop_keys: false, dropped_keys: 0, push_secure: false, resume_drain: false }, done: true }
          f18
        }
        f17
      } else {
        f3
      }
      f10
    }
    val f19 = if (f9.done) f9 else {
      val f20 = { ...f9, l3_need_resume: (not(f9.st.call_open) and not(f9.st.activating)) }
      f20
    }
    val f21 = if (f19.done) f19 else {
      val f22 = if (secure_now) {
        val f23 = { ...f19, l4_dropped: f19.st.key_count }
        val t24 = (f23.st.len - f23.l4_dropped)
        val e25 = not(in_u16(t24))
        val f26 = if (e25) { ...f23, done: true, fault: true } else { ...f23, st: { ...f23.st, len: t24 } }
        val f27 = if (f26.done) f26 else {
          val f28 = { ...f26, st: { ...f26.st, key_count: 0 } }
          f28
        }
        val f29 = if (f27.done) f27 else {
          val f30 = { ...f27, l5_push_sec: (f27.st.len < f27.st.total_cap) }
          f30
        }
        val f31 = if (f29.done) f29 else {
          val f32 = if (f29.l5_push_sec) {
            val t33 = (f29.st.len + 1)
            val e34 = not(in_u16(t33))
            val f35 = if (e34) { ...f29, done: true, fault: true } else { ...f29, st: { ...f29.st, len: t33 } }
            f35
          } else {
            f29
          }
          f32
        }
        val f36 = if (f31.done) f31 else {
          val f37 = { ...f31, ret: { decision: Key_Action_Pass_Through, drop_keys: (f31.l4_dropped > 0), dropped_keys: f31.l4_dropped, push_secure: f31.l5_push_sec, resume_drain: (f31.l3_need_resume and (f31.st.len > 0)) }, done: true }
          f37
        }
        f36
      } else {
        f19
      }
      f22
    }
    val f38 = if (f21.done) f21 else {
      val f39 = if (((((not(f21.st.pending_active) and not(has_comp)) and (f21.st.len == 0)) and not(f21.st.can_compose)) and not(f21.st.activating))) {
        val f40 = { ...f21, ret: { decision: Key_Action_Pass_Through, drop_keys: false, dropped_keys: 0, push_secure: false, resume_drain: false }, done: true }
        f40
      } else {
        f21
      }
      f39
    }
    val f41 = if (f38.done) f38 else {
      val f42 = if ((((((f38.st.active and not(f38.st.activating)) and not(f38.st.can_compose)) and (f38.st.len == 0)) and not(has_comp)) and idle_passthrough)) {
        val f43 = { ...f38, ret: { decision: Key_Action_Pass_Through, drop_keys: false, dropped_keys: 0, push_secure: false, resume_drain: false }, done: true }
        f43
      } else {
        f38
      }
      f42
    }
    val f44 = if (f41.done) f41 else {
      val f45 = if (((f41.st.key_count >= f41.st.key_cap) or (f41.st.len >= f41.st.total_cap))) {
        val f46 = { ...f41, ret: { decision: Key_Action_Overflow, drop_keys: false, dropped_keys: 0, push_secure: false, resume_drain: f41.l3_need_resume }, done: true }
        f46
      } else {
        f41
      }
      f45
    }
    val f47 = if (f44.done) f44 else {
      val t48 = (f44.st.len + 1)
      val e49 = not(in_u16(t48))
      val f50 = if (e49) { ...f44, done: true, fault: true } else { ...f44, st: { ...f44.st, len: t48 } }
      f50
    }
    val f51 = if (f47.done) f47 else {
      val t52 = (f47.st.key_count + 1)
      val e53 = not(in_u16(t52))
      val f54 = if (e53) { ...f47, done: true, fault: true } else { ...f47, st: { ...f47.st, key_count: t52 } }
      f54
    }
    val f55 = if (f51.done) f51 else {
      val f56 = { ...f51, ret: { decision: Key_Action_Enqueue, drop_keys: false, dropped_keys: 0, push_secure: false, resume_drain: f51.l3_need_resume }, done: true }
      f56
    }
    { st: if (f55.fault) state_in else f55.st, ret: f55.ret, fault: f55.fault }
  }
  
  // keyqueue.odin:139:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def event_arrive(state_in: State, kind: Event_Kind): { st: State, ret: Event_Result, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { decision: Event_Action_Ignore, resume_drain: false }, l1_need_resume: false }
    val f1 = if ((f0.st.closed or (kind == Event_Kind_Key))) {
      val f2 = { ...f0, ret: { decision: Event_Action_Ignore, resume_drain: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((((kind == Event_Kind_Activate) or (kind == Event_Kind_Start_Check)) and f1.st.closing)) {
        val f5 = { ...f1, ret: { decision: Event_Action_Ignore, resume_drain: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if (((((kind == Event_Kind_Start_Check) and not(f3.st.active)) and not(f3.st.activating)) and not(f3.st.pending_active))) {
        val f8 = { ...f3, ret: { decision: Event_Action_Ignore, resume_drain: false }, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = if (((f6.st.call_open or f6.st.activating) or (f6.st.len > 0))) {
        val f11 = { ...f6, l1_need_resume: (not(f6.st.call_open) and not(f6.st.activating)) }
        val f12 = if ((f11.st.len >= f11.st.total_cap)) {
          val f13 = { ...f11, ret: { decision: Event_Action_Full, resume_drain: f11.l1_need_resume }, done: true }
          f13
        } else {
          f11
        }
        val f14 = if (f12.done) f12 else {
          val t15 = (f12.st.len + 1)
          val e16 = not(in_u16(t15))
          val f17 = if (e16) { ...f12, done: true, fault: true } else { ...f12, st: { ...f12.st, len: t15 } }
          f17
        }
        val f18 = if (f14.done) f14 else {
          val f19 = if ((kind == Event_Kind_Activate)) {
            val f20 = { ...f14, st: { ...f14.st, pending_active: true } }
            f20
          } else {
            val f21 = if ((kind == Event_Kind_Deactivate)) {
              val f22 = { ...f14, st: { ...f14.st, pending_active: false } }
              f22
            } else {
              f14
            }
            f21
          }
          f19
        }
        val f23 = if (f18.done) f18 else {
          val f24 = { ...f18, ret: { decision: Event_Action_Enqueue, resume_drain: f18.l1_need_resume }, done: true }
          f24
        }
        f23
      } else {
        f6
      }
      f10
    }
    val f25 = if (f9.done) f9 else {
      val f26 = if (((kind == Event_Kind_Start_Check) and not(f9.st.active))) {
        val f27 = { ...f9, ret: { decision: Event_Action_Ignore, resume_drain: false }, done: true }
        f27
      } else {
        f9
      }
      f26
    }
    val f28 = if (f25.done) f25 else {
      val f29 = { ...f25, st: { ...f25.st, call_open: true } }
      f29
    }
    val f30 = if (f28.done) f28 else {
      val f31 = { ...f28, st: { ...f28.st, can_compose: (kind == Event_Kind_Start_Check) } }
      f31
    }
    val f32 = if (f30.done) f30 else {
      val f33 = if ((kind == Event_Kind_Activate)) {
        val f34 = { ...f30, st: { ...f30.st, activating: true } }
        val f35 = { ...f34, st: { ...f34.st, pending_active: true } }
        f35
      } else {
        val f36 = if ((kind == Event_Kind_Deactivate)) {
          val f37 = { ...f30, st: { ...f30.st, pending_active: false } }
          f37
        } else {
          f30
        }
        f36
      }
      f33
    }
    val f38 = if (f32.done) f32 else {
      val f39 = { ...f32, ret: { decision: Event_Action_Work_Now, resume_drain: false }, done: true }
      f39
    }
    { st: if (f38.fault) state_in else f38.st, ret: f38.ret, fault: f38.fault }
  }
  
  // keyqueue.odin:178:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def begin_callback(state_in: State, can_compose: bool): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = if ((f0.st.closed or f0.st.call_open)) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, st: { ...f1.st, call_open: true } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val f6 = { ...f3, st: { ...f3.st, can_compose: can_compose } }
      f6
    }
    val f7 = if (f5.done) f5 else {
      val f8 = { ...f5, ret: true, done: true }
      f8
    }
    { st: if (f7.fault) state_in else f7.st, ret: f7.ret, fault: f7.fault }
  }
  
  // keyqueue.odin:190:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def deliver_unconsumed(state_in: State, consumed: bool, secure: bool): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = if (((((consumed or (f0.st.len == 0)) or f0.st.closed) or f0.st.closing) or secure)) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, ret: true, done: true }
      f4
    }
    { st: if (f3.fault) state_in else f3.st, ret: f3.ret, fault: f3.fault }
  }
  
  // keyqueue.odin:199:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def begin_drain(state_in: State): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = if (((((f0.st.closed or not(f0.st.call_open)) or f0.st.activating) or f0.st.draining) or (f0.st.len == 0))) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, st: { ...f1.st, draining: true } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val f6 = { ...f3, st: { ...f3.st, drain_ops: 0 } }
      f6
    }
    val f7 = if (f5.done) f5 else {
      val f8 = { ...f5, ret: true, done: true }
      f8
    }
    { st: if (f7.fault) state_in else f7.st, ret: f7.ret, fault: f7.fault }
  }
  
  // keyqueue.odin:210:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def pop(state_in: State, head_kind: Event_Kind): { st: State, ret: Pop_Action, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: Pop_Action_Empty }
    val f1 = if (((f0.st.closed or not(f0.st.draining)) or (f0.st.len == 0))) {
      val f2 = { ...f0, ret: Pop_Action_Empty, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((f1.st.drain_ops >= f1.st.drain_limit)) {
        val f5 = { ...f1, ret: Pop_Action_Limit_Hit, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((head_kind == Event_Kind_Key)) {
        val t8 = (f3.st.key_count - 1)
        val e9 = not(in_u16(t8))
        val f10 = if (e9) { ...f3, done: true, fault: true } else { ...f3, st: { ...f3.st, key_count: t8 } }
        val f11 = if (f10.done) f10 else {
          val f12 = { ...f10, st: { ...f10.st, can_compose: true } }
          f12
        }
        f11
      } else {
        val f13 = { ...f3, st: { ...f3.st, can_compose: (head_kind == Event_Kind_Start_Check) } }
        f13
      }
      f7
    }
    val f14 = if (f6.done) f6 else {
      val t15 = (f6.st.len - 1)
      val e16 = not(in_u16(t15))
      val f17 = if (e16) { ...f6, done: true, fault: true } else { ...f6, st: { ...f6.st, len: t15 } }
      f17
    }
    val f18 = if (f14.done) f14 else {
      val t19 = (f14.st.drain_ops + 1)
      val e20 = not(in_u16(t19))
      val f21 = if (e20) { ...f14, done: true, fault: true } else { ...f14, st: { ...f14.st, drain_ops: t19 } }
      f21
    }
    val f22 = if (f18.done) f18 else {
      val f23 = { ...f18, ret: Pop_Action_Pop, done: true }
      f23
    }
    { st: if (f22.fault) state_in else f22.st, ret: f22.ret, fault: f22.fault }
  }
  
  // keyqueue.odin:231:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def end_callback(state_in: State): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = { ...f0, st: { ...f0.st, draining: false } }
    val f2 = { ...f1, st: { ...f1.st, drain_ops: 0 } }
    val f3 = if (not(f2.st.call_open)) {
      val f4 = { ...f2, ret: false, done: true }
      f4
    } else {
      f2
    }
    val f5 = if (f3.done) f3 else {
      val f6 = { ...f3, st: { ...f3.st, call_open: false } }
      f6
    }
    val f7 = if (f5.done) f5 else {
      val f8 = { ...f5, st: { ...f5.st, can_compose: false } }
      f8
    }
    val f9 = if (f7.done) f7 else {
      val f10 = { ...f7, st: { ...f7.st, activating: false } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, ret: true, done: true }
      f12
    }
    { st: if (f11.fault) state_in else f11.st, ret: f11.ret, fault: f11.fault }
  }
  
  // keyqueue.odin:245:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def resume(state_in: State): { st: State, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = if ((((f0.st.closed or f0.st.call_open) or f0.st.activating) or (f0.st.len == 0))) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, st: { ...f1.st, call_open: true } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val f6 = { ...f3, st: { ...f3.st, can_compose: false } }
      f6
    }
    val f7 = if (f5.done) f5 else {
      val f8 = { ...f5, st: { ...f5.st, draining: true } }
      f8
    }
    val f9 = if (f7.done) f7 else {
      val f10 = { ...f7, st: { ...f7.st, drain_ops: 0 } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, ret: true, done: true }
      f12
    }
    { st: if (f11.fault) state_in else f11.st, ret: f11.ret, fault: f11.fault }
  }
  
  // keyqueue.odin:258:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def drop_keys_secure(state_in: State): { st: State, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0, l0_dropped: 0 }
    val f1 = if ((f0.st.key_count == 0)) {
      val f2 = { ...f0, ret: 0, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, l0_dropped: f1.st.key_count }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val t6 = (f3.st.len - f3.l0_dropped)
      val e7 = not(in_u16(t6))
      val f8 = if (e7) { ...f3, done: true, fault: true } else { ...f3, st: { ...f3.st, len: t6 } }
      f8
    }
    val f9 = if (f5.done) f5 else {
      val f10 = { ...f5, st: { ...f5.st, key_count: 0 } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, ret: f9.l0_dropped, done: true }
      f12
    }
    { st: if (f11.fault) state_in else f11.st, ret: f11.ret, fault: f11.fault }
  }
  
  // keyqueue.odin:270:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def clear_for_close(state_in: State, mark_closed: bool): { st: State, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0, l1_dropped: 0 }
    val f1 = { ...f0, l1_dropped: f0.st.key_count }
    val f2 = { ...f1, st: { ...f1.st, len: 0 } }
    val f3 = { ...f2, st: { ...f2.st, key_count: 0 } }
    val f4 = { ...f3, st: { ...f3.st, closing: true } }
    val f5 = { ...f4, st: { ...f4.st, pending_active: false } }
    val f6 = if (mark_closed) {
      val f7 = { ...f5, st: { ...f5.st, closed: true } }
      val f8 = { ...f7, st: { ...f7.st, active: false } }
      val f9 = { ...f8, st: { ...f8.st, activating: false } }
      val f10 = { ...f9, st: { ...f9.st, draining: false } }
      val f11 = { ...f10, st: { ...f10.st, drain_ops: 0 } }
      f11
    } else {
      f5
    }
    val f12 = { ...f6, ret: f6.l1_dropped, done: true }
    { st: if (f12.fault) state_in else f12.st, ret: f12.ret, fault: f12.fault }
  }
  
  // keyqueue.odin:288:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def set_active(state_in: State, active: bool, final_active: bool): { st: State, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false }
    val f1 = if (f0.st.closed) {
      val f2 = { ...f0, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, st: { ...f1.st, active: active } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val f6 = if (active) {
        val f7 = { ...f3, st: { ...f3.st, activating: false } }
        f7
      } else {
        f3
      }
      f6
    }
    val f8 = if (f5.done) f5 else {
      val f9 = if ((f5.st.len == 0)) {
        val f10 = { ...f5, st: { ...f5.st, pending_active: active } }
        f10
      } else {
        val f11 = { ...f5, st: { ...f5.st, pending_active: final_active } }
        f11
      }
      f9
    }
    { st: if (f8.fault) state_in else f8.st, fault: f8.fault }
  }
  
}

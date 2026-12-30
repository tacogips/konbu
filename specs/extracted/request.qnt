// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: core/request
// source-file: request.odin sha256=b6bf28240311d8529d4d99bfdfcb0a6158e2d7710b5dd76b44797ed49ffca235
// overflow-default: wrap
// body-sha256: 1822c23e2fa7612bfee47320c54d9e0fb9e8abc491ccd09e0478e021abb9e538
module request {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def in_u8(x: int): bool = x >= 0 and x <= 255
  pure def in_u32(x: int): bool = x >= 0 and x <= 4294967295
  
  // request.odin:6:1
  type Kind = Kind_None | Kind_Rank | Kind_Check
  // request.odin:12:1
  type Model = Model_Off | Model_Loading | Model_Ready
  // request.odin:18:1
  type Task = Task_Wait | Task_Open | Task_Score | Task_Stop
  // request.odin:25:1
  type Finish_Status = Finish_Status_Done | Finish_Status_Cancelled | Finish_Status_Deadline | Finish_Status_Failed
  // request.odin:32:1
  type Delivery = Delivery_Drop | Delivery_Status | Delivery_Scores
  // request.odin:38:1
  type Publish_Outcome = Publish_Outcome_Refused | Publish_Outcome_Queued
  // request.odin:43:1
  type Publish_Result = { outcome: Publish_Outcome, replaced: int }
  // request.odin:48:1
  type Finish_Result = { delivery: Delivery, ticket: int, dropped: int }
  // request.odin:54:1
  type Slots = { waiting: int, running: int, waiting_kind: Kind, running_kind: Kind, latest: int, latest_invalidated: bool, cancel: bool, stopping: bool, model: Model, want: int, have: int, fails: int }
  pure val MAX_FAILS = 3
  pure val MAX_WANT = 4294967295
  
  // request.odin:75:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def publish(state_in: Slots, ticket: int, kind: Kind): { st: Slots, ret: Publish_Result, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { outcome: Publish_Outcome_Refused, replaced: 0 }, l2_prev: 0 }
    val f1 = if (((f0.st.stopping or (f0.st.model == Model_Off)) or (kind == Kind_None))) {
      val f2 = { ...f0, ret: { outcome: Publish_Outcome_Refused, replaced: 0 }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (((ticket == 0) or (ticket <= f1.st.latest))) {
        val f5 = { ...f1, ret: { outcome: Publish_Outcome_Refused, replaced: 0 }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((kind == Kind_Check)) {
        val f8 = if ((((f3.st.waiting != 0) and (f3.st.waiting_kind == Kind_Rank)) or ((f3.st.running != 0) and (f3.st.running_kind == Kind_Rank)))) {
          val f9 = { ...f3, ret: { outcome: Publish_Outcome_Refused, replaced: 0 }, done: true }
          f9
        } else {
          f3
        }
        f8
      } else {
        f3
      }
      f7
    }
    val f10 = if (f6.done) f6 else {
      val f11 = { ...f6, l2_prev: f6.st.waiting }
      f11
    }
    val f12 = if (f10.done) f10 else {
      val f13 = { ...f10, st: { ...f10.st, waiting: ticket } }
      f13
    }
    val f14 = if (f12.done) f12 else {
      val f15 = { ...f12, st: { ...f12.st, waiting_kind: kind } }
      f15
    }
    val f16 = if (f14.done) f14 else {
      val f17 = { ...f14, st: { ...f14.st, latest: ticket } }
      f17
    }
    val f18 = if (f16.done) f16 else {
      val f19 = { ...f16, st: { ...f16.st, latest_invalidated: false } }
      f19
    }
    val f20 = if (f18.done) f18 else {
      val f21 = if ((f18.st.running != 0)) {
        val f22 = { ...f18, st: { ...f18.st, cancel: true } }
        f22
      } else {
        f18
      }
      f21
    }
    val f23 = if (f20.done) f20 else {
      val f24 = { ...f20, ret: { outcome: Publish_Outcome_Queued, replaced: f20.l2_prev }, done: true }
      f24
    }
    { st: if (f23.fault) state_in else f23.st, ret: f23.ret, fault: f23.fault }
  }
  
  // request.odin:100:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def take(state_in: Slots): { st: Slots, ret: Task, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: Task_Wait }
    val f1 = if ((f0.st.running != 0)) {
      val f2 = { ...f0, ret: Task_Wait, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (f1.st.stopping) {
        val f5 = { ...f1, ret: Task_Stop, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((f3.st.want != f3.st.have)) {
        val f8 = { ...f3, ret: Task_Open, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = if (((f6.st.model == Model_Ready) and (f6.st.waiting != 0))) {
        val f11 = { ...f6, st: { ...f6.st, running: f6.st.waiting } }
        val f12 = { ...f11, st: { ...f11.st, running_kind: f11.st.waiting_kind } }
        val f13 = { ...f12, st: { ...f12.st, waiting: 0 } }
        val f14 = { ...f13, st: { ...f13.st, waiting_kind: Kind_None } }
        val f15 = { ...f14, st: { ...f14.st, cancel: false } }
        val f16 = { ...f15, ret: Task_Score, done: true }
        f16
      } else {
        f6
      }
      f10
    }
    val f17 = if (f9.done) f9 else {
      val f18 = { ...f9, ret: Task_Wait, done: true }
      f18
    }
    { st: if (f17.fault) state_in else f17.st, ret: f17.ret, fault: f17.fault }
  }
  
  // request.odin:124:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def finish(state_in: Slots, status: Finish_Status): { st: Slots, ret: Finish_Result, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { delivery: Delivery_Drop, ticket: 0, dropped: 0 }, l1_ticket: 0, l2_kind: Kind_None, l3_was_cancel: false, l4_dropped: 0 }
    val f1 = if ((f0.st.running == 0)) {
      val f2 = { ...f0, ret: { delivery: Delivery_Drop, ticket: 0, dropped: 0 }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, l1_ticket: f1.st.running }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val f6 = { ...f3, l2_kind: f3.st.running_kind }
      f6
    }
    val f7 = if (f5.done) f5 else {
      val f8 = { ...f5, l3_was_cancel: f5.st.cancel }
      f8
    }
    val f9 = if (f7.done) f7 else {
      val f10 = { ...f7, st: { ...f7.st, running: 0 } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, st: { ...f9.st, running_kind: Kind_None } }
      f12
    }
    val f13 = if (f11.done) f11 else {
      val f14 = { ...f11, st: { ...f11.st, cancel: false } }
      f14
    }
    val f15 = if (f13.done) f13 else {
      val f16 = { ...f13, l4_dropped: 0 }
      f16
    }
    val f17 = if (f15.done) f15 else {
      val f18 = if ((f15.st.model == Model_Ready)) {
        val f19 = if ((status == Finish_Status_Failed)) {
          val t20 = (f15.st.fails + 1)
          val e21 = not(in_u8(t20))
          val f22 = if (e21) { ...f15, done: true, fault: true } else { ...f15, st: { ...f15.st, fails: t20 } }
          val f23 = if (f22.done) f22 else {
            val f24 = if ((f22.st.fails >= MAX_FAILS)) {
              val f25 = { ...f22, st: { ...f22.st, model: Model_Off } }
              val f26 = { ...f25, l4_dropped: f25.st.waiting }
              val f27 = { ...f26, st: { ...f26.st, waiting: 0 } }
              val f28 = { ...f27, st: { ...f27.st, waiting_kind: Kind_None } }
              f28
            } else {
              f22
            }
            f24
          }
          f23
        } else {
          val f29 = if ((status == Finish_Status_Done)) {
            val f30 = { ...f15, st: { ...f15.st, fails: 0 } }
            f30
          } else {
            f15
          }
          f29
        }
        f19
      } else {
        f15
      }
      f18
    }
    val f31 = if (f17.done) f17 else {
      val f32 = if (((f17.l1_ticket != f17.st.latest) or (f17.l2_kind == Kind_None))) {
        val f33 = { ...f17, ret: { delivery: Delivery_Drop, ticket: f17.l1_ticket, dropped: f17.l4_dropped }, done: true }
        f33
      } else {
        f17
      }
      f32
    }
    val f34 = if (f31.done) f31 else {
      val f35 = if ((((((status != Finish_Status_Done) or f31.l3_was_cancel) or (f31.st.model != Model_Ready)) or (f31.st.have != f31.st.want)) or f31.st.stopping)) {
        val f36 = { ...f31, ret: { delivery: Delivery_Status, ticket: f31.l1_ticket, dropped: f31.l4_dropped }, done: true }
        f36
      } else {
        f31
      }
      f35
    }
    val f37 = if (f34.done) f34 else {
      val f38 = { ...f34, ret: { delivery: Delivery_Scores, ticket: f34.l1_ticket, dropped: f34.l4_dropped }, done: true }
      f38
    }
    { st: if (f37.fault) state_in else f37.st, ret: f37.ret, fault: f37.fault }
  }
  
  // request.odin:162:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def reload(state_in: Slots): { st: Slots, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0, l0_dropped: 0 }
    val f1 = if ((f0.st.stopping or (f0.st.want == MAX_WANT))) {
      val f2 = { ...f0, ret: 0, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val t4 = (f1.st.want + 1)
      val e5 = not(in_u32(t4))
      val f6 = if (e5) { ...f1, done: true, fault: true } else { ...f1, st: { ...f1.st, want: t4 } }
      f6
    }
    val f7 = if (f3.done) f3 else {
      val f8 = { ...f3, st: { ...f3.st, model: Model_Loading } }
      f8
    }
    val f9 = if (f7.done) f7 else {
      val f10 = { ...f7, st: { ...f7.st, fails: 0 } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, l0_dropped: f9.st.waiting }
      f12
    }
    val f13 = if (f11.done) f11 else {
      val f14 = { ...f11, st: { ...f11.st, waiting: 0 } }
      f14
    }
    val f15 = if (f13.done) f13 else {
      val f16 = { ...f13, st: { ...f13.st, waiting_kind: Kind_None } }
      f16
    }
    val f17 = if (f15.done) f15 else {
      val f18 = if ((f15.st.running != 0)) {
        val f19 = { ...f15, st: { ...f15.st, cancel: true } }
        f19
      } else {
        f15
      }
      f18
    }
    val f20 = if (f17.done) f17 else {
      val f21 = { ...f17, ret: f17.l0_dropped, done: true }
      f21
    }
    { st: if (f20.fault) state_in else f20.st, ret: f20.ret, fault: f20.fault }
  }
  
  // request.odin:181:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def opened(state_in: Slots, version: int, ok: bool): { st: Slots, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0, l2_dropped: 0 }
    val f1 = if ((((f0.st.running != 0) or (version == 0)) or (version > f0.st.want))) {
      val f2 = { ...f0, ret: 0, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, st: { ...f1.st, have: version } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val f6 = if ((version != f3.st.want)) {
        val f7 = { ...f3, st: { ...f3.st, model: Model_Loading } }
        val f8 = { ...f7, ret: 0, done: true }
        f8
      } else {
        f3
      }
      f6
    }
    val f9 = if (f5.done) f5 else {
      val f10 = if ((ok and not(f5.st.stopping))) {
        val f11 = { ...f5, st: { ...f5.st, model: Model_Ready } }
        val f12 = { ...f11, st: { ...f11.st, fails: 0 } }
        val f13 = { ...f12, ret: 0, done: true }
        f13
      } else {
        f5
      }
      f10
    }
    val f14 = if (f9.done) f9 else {
      val f15 = { ...f9, st: { ...f9.st, model: Model_Off } }
      f15
    }
    val f16 = if (f14.done) f14 else {
      val f17 = { ...f14, l2_dropped: f14.st.waiting }
      f17
    }
    val f18 = if (f16.done) f16 else {
      val f19 = { ...f16, st: { ...f16.st, waiting: 0 } }
      f19
    }
    val f20 = if (f18.done) f18 else {
      val f21 = { ...f18, st: { ...f18.st, waiting_kind: Kind_None } }
      f21
    }
    val f22 = if (f20.done) f20 else {
      val f23 = { ...f20, ret: f20.l2_dropped, done: true }
      f23
    }
    { st: if (f22.fault) state_in else f22.st, ret: f22.ret, fault: f22.fault }
  }
  
  // request.odin:204:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def invalidate(state_in: Slots, ticket: int): { st: Slots, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = if ((ticket == 0)) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((f1.st.waiting == ticket)) {
        val f5 = { ...f1, st: { ...f1.st, waiting: 0 } }
        val f6 = { ...f5, st: { ...f5.st, waiting_kind: Kind_None } }
        val f7 = { ...f6, st: { ...f6.st, latest_invalidated: true } }
        val f8 = { ...f7, ret: true, done: true }
        f8
      } else {
        f1
      }
      f4
    }
    val f9 = if (f3.done) f3 else {
      val f10 = if ((((f3.st.running == ticket) and (f3.st.running_kind != Kind_None)) and (ticket == f3.st.latest))) {
        val f11 = { ...f3, st: { ...f3.st, running_kind: Kind_None } }
        val f12 = { ...f11, st: { ...f11.st, cancel: true } }
        val f13 = { ...f12, st: { ...f12.st, latest_invalidated: true } }
        val f14 = { ...f13, ret: true, done: true }
        f14
      } else {
        f3
      }
      f10
    }
    val f15 = if (f9.done) f9 else {
      val f16 = if (((ticket == f9.st.latest) and not(f9.st.latest_invalidated))) {
        val f17 = { ...f9, st: { ...f9.st, latest_invalidated: true } }
        val f18 = { ...f17, ret: true, done: true }
        f18
      } else {
        f9
      }
      f16
    }
    val f19 = if (f15.done) f15 else {
      val f20 = { ...f15, ret: false, done: true }
      f20
    }
    { st: if (f19.fault) state_in else f19.st, ret: f19.ret, fault: f19.fault }
  }
  
  // request.odin:232:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def deliver(state_in: Slots, ticket: int, model_version: int, initial: Delivery, expired: bool): { st: Slots, ret: Delivery, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: Delivery_Drop }
    val f1 = if (((((initial == Delivery_Drop) or (ticket == 0)) or (ticket != f0.st.latest)) or f0.st.latest_invalidated)) {
      val f2 = { ...f0, ret: Delivery_Drop, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((((initial != Delivery_Scores) or f1.st.stopping) or expired)) {
        val f5 = { ...f1, ret: Delivery_Status, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((((f3.st.model != Model_Ready) or (f3.st.have != f3.st.want)) or (model_version != f3.st.want))) {
        val f8 = { ...f3, ret: Delivery_Status, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = { ...f6, ret: Delivery_Scores, done: true }
      f10
    }
    { st: if (f9.fault) state_in else f9.st, ret: f9.ret, fault: f9.fault }
  }
  
  // request.odin:253:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def stop(state_in: Slots): { st: Slots, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0, l0_dropped: 0 }
    val f1 = { ...f0, st: { ...f0.st, stopping: true } }
    val f2 = { ...f1, l0_dropped: f1.st.waiting }
    val f3 = { ...f2, st: { ...f2.st, waiting: 0 } }
    val f4 = { ...f3, st: { ...f3.st, waiting_kind: Kind_None } }
    val f5 = if ((f4.st.running != 0)) {
      val f6 = { ...f4, st: { ...f4.st, cancel: true } }
      f6
    } else {
      f4
    }
    val f7 = { ...f5, ret: f5.l0_dropped, done: true }
    { st: if (f7.fault) state_in else f7.st, ret: f7.ret, fault: f7.fault }
  }
  
}

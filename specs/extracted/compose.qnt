// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: core/compose
// source-file: compose.odin sha256=4419a615aa3effc60077e8b06e56481da555539de2d5061b2c4d930e96993c69
// overflow-default: wrap
// body-sha256: acf06eaa1609707d442f67fe49ff78ebb19017d63da9dfb05ab9badb50114dce
module compose {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def in_u16(x: int): bool = x >= 0 and x <= 65535
  pure def in_u32(x: int): bool = x >= 0 and x <= 4294967295
  
  // compose.odin:11:1
  type Mode = Mode_Empty | Mode_Edit | Mode_Convert | Mode_Choose
  // compose.odin:18:1
  type Commit_Result = Commit_Result_Confirmed | Commit_Result_Failed | Commit_Result_Unknown
  // compose.odin:24:1
  type Compose = { mode: Mode, live: bool, secure: bool, reading: int, settled: int, gen: int, refined: int, held: bool, has_result: bool, escaped: bool, undo: int, undoing: bool, pending_insert: int, pending_undo: bool, gen_cands: int }
  // compose.odin:42:1
  type Effect = { insert: int, keep: int, convert: bool, request: bool, second: bool, apply: bool, accepted: bool, cancel: bool, close_list: bool, pass: bool, show_raw: bool }
  pure val MAX_READING = 64
  pure val MAX_GEN = 4294967295
  pure val MAX_GEN_CANDS = 5
  
  // compose.odin:60:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def type_kana(state_in: Compose, n: int): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, l1_commit_first: false, l2_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (((n == 0) or (n > MAX_READING))) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val t7 = (MAX_READING - f3.st.reading)
      val e8 = not(in_u16(t7))
      val e9 = (not(((f3.st.mode == Mode_Convert) or (f3.st.mode == Mode_Choose))) and e8)
      val f10 = if (e9) { ...f3, done: true, fault: true } else { ...f3, l1_commit_first: (((f3.st.mode == Mode_Convert) or (f3.st.mode == Mode_Choose)) or (n > t7)) }
      f10
    }
    val f11 = if (f6.done) f6 else {
      val f12 = if ((f6.l1_commit_first and (f6.st.pending_insert > 0))) {
        val f13 = { ...f6, ret: { insert: 0, keep: f6.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f13
      } else {
        f6
      }
      f12
    }
    val f14 = if (f11.done) f11 else {
      val f15 = { ...f11, l2_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
      f15
    }
    val f16 = if (f14.done) f14 else {
      val f17 = { ...f14, st: { ...f14.st, undo: 0 } }
      f17
    }
    val f18 = if (f16.done) f16 else {
      val f19 = { ...f16, st: { ...f16.st, undoing: false } }
      f19
    }
    val f20 = if (f18.done) f18 else {
      val f21 = { ...f18, st: { ...f18.st, pending_undo: false } }
      f21
    }
    val f22 = if (f20.done) f20 else {
      val f23 = if (f20.l1_commit_first) {
        val f24 = { ...f20, l2_eff: { ...f20.l2_eff, insert: f20.st.reading } }
        val f25 = { ...f24, l2_eff: { ...f24.l2_eff, close_list: (f24.st.mode == Mode_Choose) } }
        val f26 = { ...f25, l2_eff: { ...f25.l2_eff, cancel: true } }
        val f27 = { ...f26, st: { ...f26.st, pending_insert: f26.st.reading } }
        val f28 = { ...f27, st: { ...f27.st, reading: n } }
        val f29 = { ...f28, st: { ...f28.st, settled: 0 } }
        f29
      } else {
        val f30 = { ...f20, l2_eff: { ...f20.l2_eff, cancel: (f20.st.reading > 0) } }
        val t31 = (f30.st.reading + n)
        val e32 = not(in_u16(t31))
        val f33 = if (e32) { ...f30, done: true, fault: true } else { ...f30, st: { ...f30.st, reading: t31 } }
        f33
      }
      f23
    }
    val f34 = if (f22.done) f22 else {
      val f35 = { ...f22, st: { ...f22.st, mode: Mode_Edit } }
      f35
    }
    val f36 = if (f34.done) f34 else {
      val f37 = { ...f34, st: { ...f34.st, escaped: false } }
      f37
    }
    val f38 = if (f36.done) f36 else {
      val f39 = if ((f36.st.gen == MAX_GEN)) {
        val f40 = { ...f36, st: { ...f36.st, gen: 1 } }
        f40
      } else {
        val t41 = (f36.st.gen + 1)
        val e42 = not(in_u32(t41))
        val f43 = if (e42) { ...f36, done: true, fault: true } else { ...f36, st: { ...f36.st, gen: t41 } }
        f43
      }
      f39
    }
    val f44 = if (f38.done) f38 else {
      val f45 = { ...f38, st: { ...f38.st, refined: 0 } }
      f45
    }
    val f46 = if (f44.done) f44 else {
      val f47 = { ...f44, st: { ...f44.st, held: false } }
      f47
    }
    val f48 = if (f46.done) f46 else {
      val f49 = { ...f46, st: { ...f46.st, has_result: false } }
      f49
    }
    val f50 = if (f48.done) f48 else {
      val f51 = { ...f48, st: { ...f48.st, gen_cands: 0 } }
      f51
    }
    val f52 = if (f50.done) f50 else {
      val f53 = { ...f50, l2_eff: { ...f50.l2_eff, keep: f50.st.reading } }
      f53
    }
    val f54 = if (f52.done) f52 else {
      val f55 = { ...f52, l2_eff: { ...f52.l2_eff, convert: (f52.st.live and (f52.st.reading >= 2)) } }
      f55
    }
    val f56 = if (f54.done) f54 else {
      val f57 = { ...f54, l2_eff: { ...f54.l2_eff, request: (f54.st.reading >= 2) } }
      f57
    }
    val f58 = if (f56.done) f56 else {
      val f59 = { ...f56, ret: f56.l2_eff, done: true }
      f59
    }
    { st: if (f58.fault) state_in else f58.st, ret: f58.ret, fault: f58.fault }
  }
  
  // compose.odin:105:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def erase(state_in: Compose): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, l0_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if ((f0.st.secure or (f0.st.mode == Mode_Empty))) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, l0_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: true, close_list: (f1.st.mode == Mode_Choose), pass: false, show_raw: false } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val t6 = (f3.st.reading - 1)
      val e7 = not(in_u16(t6))
      val f8 = if (e7) { ...f3, done: true, fault: true } else { ...f3, st: { ...f3.st, reading: t6 } }
      f8
    }
    val f9 = if (f5.done) f5 else {
      val f10 = if ((f5.st.settled > f5.st.reading)) {
        val f11 = { ...f5, st: { ...f5.st, settled: f5.st.reading } }
        f11
      } else {
        f5
      }
      f10
    }
    val f12 = if (f9.done) f9 else {
      val f13 = { ...f9, st: { ...f9.st, escaped: false } }
      f13
    }
    val f14 = if (f12.done) f12 else {
      val f15 = { ...f12, st: { ...f12.st, held: false } }
      f15
    }
    val f16 = if (f14.done) f14 else {
      val f17 = { ...f14, st: { ...f14.st, has_result: false } }
      f17
    }
    val f18 = if (f16.done) f16 else {
      val f19 = { ...f16, st: { ...f16.st, gen_cands: 0 } }
      f19
    }
    val f20 = if (f18.done) f18 else {
      val f21 = if ((f18.st.reading == 0)) {
        val f22 = { ...f18, st: { ...f18.st, mode: Mode_Empty } }
        val f23 = { ...f22, st: { ...f22.st, refined: f22.st.gen } }
        f23
      } else {
        val f24 = { ...f18, st: { ...f18.st, mode: Mode_Edit } }
        val f25 = if ((f24.st.gen == MAX_GEN)) {
          val f26 = { ...f24, st: { ...f24.st, gen: 1 } }
          f26
        } else {
          val t27 = (f24.st.gen + 1)
          val e28 = not(in_u32(t27))
          val f29 = if (e28) { ...f24, done: true, fault: true } else { ...f24, st: { ...f24.st, gen: t27 } }
          f29
        }
        val f30 = if (f25.done) f25 else {
          val f31 = { ...f25, st: { ...f25.st, refined: 0 } }
          f31
        }
        val f32 = if (f30.done) f30 else {
          val f33 = { ...f30, l0_eff: { ...f30.l0_eff, keep: f30.st.reading } }
          f33
        }
        val f34 = if (f32.done) f32 else {
          val f35 = { ...f32, l0_eff: { ...f32.l0_eff, convert: (f32.st.live and (f32.st.reading >= 2)) } }
          f35
        }
        f34
      }
      f21
    }
    val f36 = if (f20.done) f20 else {
      val f37 = { ...f20, ret: f20.l0_eff, done: true }
      f37
    }
    { st: if (f36.fault) state_in else f36.st, ret: f36.ret, fault: f36.fault }
  }
  
  // compose.odin:140:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def enter(state_in: Compose): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, l0_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if ((f0.st.secure or (f0.st.mode == Mode_Empty))) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((f1.st.pending_insert > 0)) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = { ...f3, l0_eff: { insert: f3.st.reading, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: true, close_list: (f3.st.mode == Mode_Choose), pass: false, show_raw: false } }
      f7
    }
    val f8 = if (f6.done) f6 else {
      val f9 = { ...f6, st: { ...f6.st, pending_insert: f6.st.reading } }
      f9
    }
    val f10 = if (f8.done) f8 else {
      val f11 = { ...f8, st: { ...f8.st, pending_undo: true } }
      f11
    }
    val f12 = if (f10.done) f10 else {
      val f13 = { ...f10, st: { ...f10.st, reading: 0 } }
      f13
    }
    val f14 = if (f12.done) f12 else {
      val f15 = { ...f12, st: { ...f12.st, settled: 0 } }
      f15
    }
    val f16 = if (f14.done) f14 else {
      val f17 = { ...f14, st: { ...f14.st, mode: Mode_Empty } }
      f17
    }
    val f18 = if (f16.done) f16 else {
      val f19 = { ...f16, st: { ...f16.st, refined: f16.st.gen } }
      f19
    }
    val f20 = if (f18.done) f18 else {
      val f21 = { ...f18, st: { ...f18.st, held: false } }
      f21
    }
    val f22 = if (f20.done) f20 else {
      val f23 = { ...f20, st: { ...f20.st, has_result: false } }
      f23
    }
    val f24 = if (f22.done) f22 else {
      val f25 = { ...f22, st: { ...f22.st, escaped: false } }
      f25
    }
    val f26 = if (f24.done) f24 else {
      val f27 = { ...f24, st: { ...f24.st, gen_cands: 0 } }
      f27
    }
    val f28 = if (f26.done) f26 else {
      val f29 = { ...f26, ret: f26.l0_eff, done: true }
      f29
    }
    { st: if (f28.fault) state_in else f28.st, ret: f28.ret, fault: f28.fault }
  }
  
  // compose.odin:171:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def space(state_in: Compose): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, l0_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if ((f0.st.secure or (f0.st.mode == Mode_Empty))) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, l0_eff: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val f6 = if ((f3.st.mode == Mode_Edit)) {
        val f7 = { ...f3, st: { ...f3.st, escaped: false } }
        val f8 = if (f7.st.live) {
          val f9 = if (f7.st.held) {
            val f10 = { ...f7, st: { ...f7.st, refined: f7.st.gen } }
            val f11 = { ...f10, st: { ...f10.st, held: false } }
            val f12 = { ...f11, l0_eff: { ...f11.l0_eff, apply: true } }
            val f13 = { ...f12, l0_eff: { ...f12.l0_eff, cancel: true } }
            f13
          } else {
            f7
          }
          val f14 = { ...f9, st: { ...f9.st, mode: Mode_Choose } }
          val f15 = { ...f14, l0_eff: { ...f14.l0_eff, convert: true } }
          val f16 = { ...f15, ret: f15.l0_eff, done: true }
          f16
        } else {
          f7
        }
        val f17 = if (f8.done) f8 else {
          val f18 = { ...f8, l0_eff: { ...f8.l0_eff, convert: true } }
          f18
        }
        val f19 = if (f17.done) f17 else {
          val f20 = if (f17.st.held) {
            val f21 = { ...f17, st: { ...f17.st, refined: f17.st.gen } }
            val f22 = { ...f21, st: { ...f21.st, held: false } }
            val f23 = { ...f22, l0_eff: { ...f22.l0_eff, apply: true } }
            val f24 = { ...f23, l0_eff: { ...f23.l0_eff, cancel: true } }
            f24
          } else {
            val f25 = if (((f17.st.refined == f17.st.gen) and f17.st.has_result)) {
              val f26 = { ...f17, l0_eff: { ...f17.l0_eff, apply: true } }
              f26
            } else {
              f17
            }
            f25
          }
          f20
        }
        val f27 = if (f19.done) f19 else {
          val f28 = { ...f19, st: { ...f19.st, mode: Mode_Convert } }
          f28
        }
        val f29 = if (f27.done) f27 else {
          val f30 = { ...f27, ret: f27.l0_eff, done: true }
          f30
        }
        f29
      } else {
        f3
      }
      f6
    }
    val f31 = if (f5.done) f5 else {
      val f32 = if ((f5.st.mode == Mode_Convert)) {
        val f33 = if (f5.st.held) {
          val f34 = { ...f5, st: { ...f5.st, refined: f5.st.gen } }
          val f35 = { ...f34, st: { ...f34.st, held: false } }
          val f36 = { ...f35, l0_eff: { ...f35.l0_eff, apply: true } }
          val f37 = { ...f36, l0_eff: { ...f36.l0_eff, cancel: true } }
          f37
        } else {
          f5
        }
        val f38 = { ...f33, st: { ...f33.st, mode: Mode_Choose } }
        val f39 = { ...f38, ret: f38.l0_eff, done: true }
        f39
      } else {
        f5
      }
      f32
    }
    val f40 = if (f31.done) f31 else {
      val f41 = { ...f31, ret: f31.l0_eff, done: true }
      f41
    }
    { st: if (f40.fault) state_in else f40.st, ret: f40.ret, fault: f40.fault }
  }
  
  // compose.odin:216:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def choose(state_in: Compose): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((f1.st.mode != Mode_Choose)) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if (f3.st.live) {
        val f8 = { ...f3, st: { ...f3.st, mode: Mode_Edit } }
        f8
      } else {
        val f9 = { ...f3, st: { ...f3.st, mode: Mode_Convert } }
        f9
      }
      f7
    }
    val f10 = if (f6.done) f6 else {
      val f11 = { ...f6, st: { ...f6.st, refined: f6.st.gen } }
      f11
    }
    val f12 = if (f10.done) f10 else {
      val f13 = { ...f10, ret: { insert: 0, keep: f10.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: true, close_list: true, pass: false, show_raw: false }, done: true }
      f13
    }
    { st: if (f12.fault) state_in else f12.st, ret: f12.ret, fault: f12.fault }
  }
  
  // compose.odin:242:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def escape(state_in: Compose): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if ((f0.st.secure or (f0.st.mode == Mode_Empty))) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((f1.st.mode == Mode_Choose)) {
        val f5 = if (f1.st.live) {
          val f6 = { ...f1, st: { ...f1.st, mode: Mode_Edit } }
          f6
        } else {
          val f7 = { ...f1, st: { ...f1.st, mode: Mode_Convert } }
          f7
        }
        val f8 = { ...f5, ret: { insert: 0, keep: f5.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: true, pass: false, show_raw: false }, done: true }
        f8
      } else {
        f1
      }
      f4
    }
    val f9 = if (f3.done) f3 else {
      val f10 = if ((f3.st.mode == Mode_Convert)) {
        val f11 = { ...f3, st: { ...f3.st, mode: Mode_Edit } }
        val f12 = { ...f11, st: { ...f11.st, settled: 0 } }
        val f13 = { ...f12, st: { ...f12.st, refined: f12.st.gen } }
        val f14 = { ...f13, st: { ...f13.st, held: false } }
        val f15 = { ...f14, st: { ...f14.st, has_result: false } }
        val f16 = { ...f15, st: { ...f15.st, escaped: true } }
        val f17 = { ...f16, st: { ...f16.st, gen_cands: 0 } }
        val f18 = { ...f17, ret: { insert: 0, keep: f17.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: true, close_list: false, pass: false, show_raw: false }, done: true }
        f18
      } else {
        f3
      }
      f10
    }
    val f19 = if (f9.done) f9 else {
      val f20 = if ((f9.st.live and not(f9.st.escaped))) {
        val f21 = { ...f9, st: { ...f9.st, escaped: true } }
        val f22 = { ...f21, st: { ...f21.st, settled: 0 } }
        val f23 = { ...f22, st: { ...f22.st, refined: f22.st.gen } }
        val f24 = { ...f23, st: { ...f23.st, held: false } }
        val f25 = { ...f24, st: { ...f24.st, has_result: false } }
        val f26 = { ...f25, st: { ...f25.st, gen_cands: 0 } }
        val f27 = { ...f26, ret: { insert: 0, keep: f26.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: true, close_list: false, pass: false, show_raw: false }, done: true }
        f27
      } else {
        f9
      }
      f20
    }
    val f28 = if (f19.done) f19 else {
      val f29 = { ...f19, st: { ...f19.st, reading: 0 } }
      f29
    }
    val f30 = if (f28.done) f28 else {
      val f31 = { ...f28, st: { ...f28.st, settled: 0 } }
      f31
    }
    val f32 = if (f30.done) f30 else {
      val f33 = { ...f30, st: { ...f30.st, mode: Mode_Empty } }
      f33
    }
    val f34 = if (f32.done) f32 else {
      val f35 = { ...f32, st: { ...f32.st, refined: f32.st.gen } }
      f35
    }
    val f36 = if (f34.done) f34 else {
      val f37 = { ...f34, st: { ...f34.st, held: false } }
      f37
    }
    val f38 = if (f36.done) f36 else {
      val f39 = { ...f36, st: { ...f36.st, has_result: false } }
      f39
    }
    val f40 = if (f38.done) f38 else {
      val f41 = { ...f38, st: { ...f38.st, escaped: false } }
      f41
    }
    val f42 = if (f40.done) f40 else {
      val f43 = { ...f40, st: { ...f40.st, gen_cands: 0 } }
      f43
    }
    val f44 = if (f42.done) f42 else {
      val f45 = { ...f42, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: true, close_list: false, pass: false, show_raw: false }, done: true }
      f45
    }
    { st: if (f44.fault) state_in else f44.st, ret: f44.ret, fault: f44.fault }
  }
  
  // compose.odin:296:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def finish(state_in: Compose): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, l0_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = { ...f0, st: { ...f0.st, undo: 0 } }
    val f2 = { ...f1, st: { ...f1.st, undoing: false } }
    val f3 = { ...f2, st: { ...f2.st, pending_undo: false } }
    val f4 = if (f3.st.secure) {
      val f5 = { ...f3, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f5
    } else {
      f3
    }
    val f6 = if (f4.done) f4 else {
      val f7 = if (((f4.st.mode == Mode_Empty) or (f4.st.pending_insert > 0))) {
        val f8 = { ...f4, ret: { insert: 0, keep: f4.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f8
      } else {
        f4
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = { ...f6, l0_eff: { insert: f6.st.reading, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: true, close_list: (f6.st.mode == Mode_Choose), pass: false, show_raw: false } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, st: { ...f9.st, pending_insert: f9.st.reading } }
      f12
    }
    val f13 = if (f11.done) f11 else {
      val f14 = { ...f11, st: { ...f11.st, reading: 0 } }
      f14
    }
    val f15 = if (f13.done) f13 else {
      val f16 = { ...f13, st: { ...f13.st, settled: 0 } }
      f16
    }
    val f17 = if (f15.done) f15 else {
      val f18 = { ...f15, st: { ...f15.st, mode: Mode_Empty } }
      f18
    }
    val f19 = if (f17.done) f17 else {
      val f20 = { ...f17, st: { ...f17.st, refined: f17.st.gen } }
      f20
    }
    val f21 = if (f19.done) f19 else {
      val f22 = { ...f19, st: { ...f19.st, held: false } }
      f22
    }
    val f23 = if (f21.done) f21 else {
      val f24 = { ...f21, st: { ...f21.st, has_result: false } }
      f24
    }
    val f25 = if (f23.done) f23 else {
      val f26 = { ...f23, st: { ...f23.st, escaped: false } }
      f26
    }
    val f27 = if (f25.done) f25 else {
      val f28 = { ...f25, st: { ...f25.st, gen_cands: 0 } }
      f28
    }
    val f29 = if (f27.done) f27 else {
      val f30 = { ...f27, ret: f27.l0_eff, done: true }
      f30
    }
    { st: if (f29.fault) state_in else f29.st, ret: f29.ret, fault: f29.fault }
  }
  
  // compose.odin:325:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def settle(state_in: Compose, boundary: int): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((((f1.st.mode != Mode_Edit) or not(f1.st.live)) or f1.st.escaped)) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if (((boundary > f3.st.settled) and (boundary <= f3.st.reading))) {
        val f8 = { ...f3, st: { ...f3.st, settled: boundary } }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = { ...f6, ret: { insert: 0, keep: f6.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
      f10
    }
    { st: if (f9.fault) state_in else f9.st, ret: f9.ret, fault: f9.fault }
  }
  
  // compose.odin:340:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def trim(state_in: Compose, boundary: int): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, l1_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (((((f1.st.mode != Mode_Edit) or (f1.st.pending_insert > 0)) or (boundary == 0)) or (boundary > f1.st.reading))) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = { ...f3, l1_eff: { insert: boundary, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: true, close_list: false, pass: false, show_raw: false } }
      f7
    }
    val f8 = if (f6.done) f6 else {
      val f9 = { ...f6, st: { ...f6.st, pending_insert: boundary } }
      f9
    }
    val f10 = if (f8.done) f8 else {
      val f11 = { ...f8, st: { ...f8.st, pending_undo: false } }
      f11
    }
    val f12 = if (f10.done) f10 else {
      val t13 = (f10.st.reading - boundary)
      val e14 = not(in_u16(t13))
      val f15 = if (e14) { ...f10, done: true, fault: true } else { ...f10, st: { ...f10.st, reading: t13 } }
      f15
    }
    val f16 = if (f12.done) f12 else {
      val f17 = if ((f12.st.settled > boundary)) {
        val t18 = (f12.st.settled - boundary)
        val e19 = not(in_u16(t18))
        val f20 = if (e19) { ...f12, done: true, fault: true } else { ...f12, st: { ...f12.st, settled: t18 } }
        f20
      } else {
        val f21 = { ...f12, st: { ...f12.st, settled: 0 } }
        f21
      }
      f17
    }
    val f22 = if (f16.done) f16 else {
      val f23 = { ...f16, st: { ...f16.st, held: false } }
      f23
    }
    val f24 = if (f22.done) f22 else {
      val f25 = { ...f22, st: { ...f22.st, has_result: false } }
      f25
    }
    val f26 = if (f24.done) f24 else {
      val f27 = { ...f24, st: { ...f24.st, escaped: false } }
      f27
    }
    val f28 = if (f26.done) f26 else {
      val f29 = { ...f26, st: { ...f26.st, gen_cands: 0 } }
      f29
    }
    val f30 = if (f28.done) f28 else {
      val f31 = if ((f28.st.reading == 0)) {
        val f32 = { ...f28, st: { ...f28.st, mode: Mode_Empty } }
        val f33 = { ...f32, st: { ...f32.st, refined: f32.st.gen } }
        f33
      } else {
        val f34 = if ((f28.st.gen == MAX_GEN)) {
          val f35 = { ...f28, st: { ...f28.st, gen: 1 } }
          f35
        } else {
          val t36 = (f28.st.gen + 1)
          val e37 = not(in_u32(t36))
          val f38 = if (e37) { ...f28, done: true, fault: true } else { ...f28, st: { ...f28.st, gen: t36 } }
          f38
        }
        val f39 = if (f34.done) f34 else {
          val f40 = { ...f34, st: { ...f34.st, refined: 0 } }
          f40
        }
        val f41 = if (f39.done) f39 else {
          val f42 = { ...f39, l1_eff: { ...f39.l1_eff, keep: f39.st.reading } }
          f42
        }
        val f43 = if (f41.done) f41 else {
          val f44 = { ...f41, l1_eff: { ...f41.l1_eff, convert: (f41.st.live and (f41.st.reading >= 2)) } }
          f44
        }
        val f45 = if (f43.done) f43 else {
          val f46 = { ...f43, l1_eff: { ...f43.l1_eff, request: (f43.st.reading >= 2) } }
          f46
        }
        f45
      }
      f31
    }
    val f47 = if (f30.done) f30 else {
      val f48 = { ...f30, ret: f30.l1_eff, done: true }
      f48
    }
    { st: if (f47.fault) state_in else f47.st, ret: f47.ret, fault: f47.fault }
  }
  
  // compose.odin:385:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def commit_done(state_in: Compose, status: Commit_Result): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((f1.st.pending_insert == 0)) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((status == Commit_Result_Failed)) {
        val f8 = { ...f3, ret: { insert: 0, keep: f3.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = if (((status == Commit_Result_Confirmed) and f6.st.pending_undo)) {
        val f11 = { ...f6, st: { ...f6.st, undo: f6.st.pending_insert } }
        f11
      } else {
        f6
      }
      f10
    }
    val f12 = if (f9.done) f9 else {
      val f13 = { ...f9, st: { ...f9.st, pending_insert: 0 } }
      f13
    }
    val f14 = if (f12.done) f12 else {
      val f15 = { ...f12, st: { ...f12.st, pending_undo: false } }
      f15
    }
    val f16 = if (f14.done) f14 else {
      val f17 = { ...f14, ret: { insert: 0, keep: f14.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
      f17
    }
    { st: if (f16.fault) state_in else f16.st, ret: f16.ret, fault: f16.fault }
  }
  
  // compose.odin:407:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def scores(state_in: Compose, gen: int, ok: bool, again: bool): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, l3_have_res: false, l4_show_now: false }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((((((f1.st.mode == Mode_Empty) or (f1.st.mode == Mode_Choose)) or (gen == 0)) or (gen != f1.st.gen)) or (f1.st.refined == f1.st.gen))) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if (((not(f3.st.held) and ok) and again)) {
        val f8 = { ...f3, st: { ...f3.st, held: true } }
        val f9 = { ...f8, st: { ...f8.st, has_result: true } }
        val f10 = { ...f9, ret: { insert: 0, keep: f9.st.reading, convert: false, request: false, second: true, apply: false, accepted: true, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f10
      } else {
        f3
      }
      f7
    }
    val f11 = if (f6.done) f6 else {
      val f12 = { ...f6, l3_have_res: (ok or f6.st.held) }
      f12
    }
    val f13 = if (f11.done) f11 else {
      val f14 = { ...f11, st: { ...f11.st, refined: f11.st.gen } }
      f14
    }
    val f15 = if (f13.done) f13 else {
      val f16 = { ...f13, st: { ...f13.st, held: false } }
      f16
    }
    val f17 = if (f15.done) f15 else {
      val f18 = { ...f15, st: { ...f15.st, has_result: f15.l3_have_res } }
      f18
    }
    val f19 = if (f17.done) f17 else {
      val f20 = { ...f17, l4_show_now: (f17.l3_have_res and not(((f17.st.mode == Mode_Edit) and not(f17.st.live)))) }
      f20
    }
    val f21 = if (f19.done) f19 else {
      val f22 = { ...f19, ret: { insert: 0, keep: f19.st.reading, convert: false, request: false, second: false, apply: f19.l4_show_now, accepted: true, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
      f22
    }
    { st: if (f21.fault) state_in else f21.st, ret: f21.ret, fault: f21.fault }
  }
  
  // compose.odin:439:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def add_generated(state_in: Compose, gen: int, count: int): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((((((f1.st.mode == Mode_Empty) or (f1.st.mode == Mode_Choose)) or (gen == 0)) or (gen != f1.st.gen)) or (f1.st.refined == f1.st.gen))) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((((count == 0) or (count > MAX_GEN_CANDS)) or (f3.st.gen_cands > 0))) {
        val f8 = { ...f3, ret: { insert: 0, keep: f3.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = { ...f6, st: { ...f6.st, gen_cands: count } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, ret: { insert: 0, keep: f9.st.reading, convert: false, request: false, second: false, apply: false, accepted: true, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
      f12
    }
    { st: if (f11.fault) state_in else f11.st, ret: f11.ret, fault: f11.fault }
  }
  
  // compose.odin:460:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def pending_edit(state_in: Compose): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((f1.st.mode == Mode_Empty)) {
        val f5 = { ...f1, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((f3.st.gen == MAX_GEN)) {
        val f8 = { ...f3, st: { ...f3.st, gen: 1 } }
        f8
      } else {
        val t9 = (f3.st.gen + 1)
        val e10 = not(in_u32(t9))
        val f11 = if (e10) { ...f3, done: true, fault: true } else { ...f3, st: { ...f3.st, gen: t9 } }
        f11
      }
      f7
    }
    val f12 = if (f6.done) f6 else {
      val f13 = { ...f6, st: { ...f6.st, refined: 0 } }
      f13
    }
    val f14 = if (f12.done) f12 else {
      val f15 = { ...f12, st: { ...f12.st, held: false } }
      f15
    }
    val f16 = if (f14.done) f14 else {
      val f17 = { ...f14, st: { ...f14.st, has_result: false } }
      f17
    }
    val f18 = if (f16.done) f16 else {
      val f19 = { ...f16, st: { ...f16.st, gen_cands: 0 } }
      f19
    }
    val f20 = if (f18.done) f18 else {
      val f21 = { ...f18, ret: { insert: 0, keep: f18.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: true, close_list: false, pass: false, show_raw: false }, done: true }
      f21
    }
    { st: if (f20.fault) state_in else f20.st, ret: f20.ret, fault: f20.fault }
  }
  
  // compose.odin:486:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def replace_last(state_in: Compose): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (((f1.st.mode != Mode_Edit) or (f1.st.settled >= f1.st.reading))) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = { ...f3, st: { ...f3.st, escaped: false } }
      f7
    }
    val f8 = if (f6.done) f6 else {
      val f9 = if ((f6.st.gen == MAX_GEN)) {
        val f10 = { ...f6, st: { ...f6.st, gen: 1 } }
        f10
      } else {
        val t11 = (f6.st.gen + 1)
        val e12 = not(in_u32(t11))
        val f13 = if (e12) { ...f6, done: true, fault: true } else { ...f6, st: { ...f6.st, gen: t11 } }
        f13
      }
      f9
    }
    val f14 = if (f8.done) f8 else {
      val f15 = { ...f8, st: { ...f8.st, refined: 0 } }
      f15
    }
    val f16 = if (f14.done) f14 else {
      val f17 = { ...f14, st: { ...f14.st, held: false } }
      f17
    }
    val f18 = if (f16.done) f16 else {
      val f19 = { ...f16, st: { ...f16.st, has_result: false } }
      f19
    }
    val f20 = if (f18.done) f18 else {
      val f21 = { ...f18, st: { ...f18.st, gen_cands: 0 } }
      f21
    }
    val f22 = if (f20.done) f20 else {
      val f23 = { ...f20, ret: { insert: 0, keep: f20.st.reading, convert: (f20.st.live and (f20.st.reading >= 2)), request: (f20.st.reading >= 2), second: false, apply: false, accepted: true, cancel: true, close_list: false, pass: false, show_raw: false }, done: true }
      f23
    }
    { st: if (f22.fault) state_in else f22.st, ret: f22.ret, fault: f22.fault }
  }
  
  // compose.odin:515:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def undo_begin(state_in: Compose): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((((f1.st.mode != Mode_Empty) or (f1.st.undo == 0)) or f1.st.undoing)) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = { ...f3, st: { ...f3.st, undoing: true } }
      f7
    }
    val f8 = if (f6.done) f6 else {
      val f9 = { ...f6, ret: { insert: 0, keep: f6.st.undo, convert: false, request: false, second: false, apply: false, accepted: true, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
      f9
    }
    { st: if (f8.fault) state_in else f8.st, ret: f8.ret, fault: f8.fault }
  }
  
  // compose.odin:532:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def undo_done(state_in: Compose, ok: bool): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, l1_restored: 0 }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (not(f1.st.undoing)) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = { ...f3, l1_restored: f3.st.undo }
      f7
    }
    val f8 = if (f6.done) f6 else {
      val f9 = { ...f6, st: { ...f6.st, undo: 0 } }
      f9
    }
    val f10 = if (f8.done) f8 else {
      val f11 = { ...f8, st: { ...f8.st, undoing: false } }
      f11
    }
    val f12 = if (f10.done) f10 else {
      val f13 = if (not(ok)) {
        val f14 = { ...f10, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f14
      } else {
        f10
      }
      f13
    }
    val f15 = if (f12.done) f12 else {
      val f16 = { ...f12, st: { ...f12.st, mode: Mode_Edit } }
      f16
    }
    val f17 = if (f15.done) f15 else {
      val f18 = { ...f15, st: { ...f15.st, reading: f15.l1_restored } }
      f18
    }
    val f19 = if (f17.done) f17 else {
      val f20 = if ((f17.st.gen == MAX_GEN)) {
        val f21 = { ...f17, st: { ...f17.st, gen: 1 } }
        f21
      } else {
        val t22 = (f17.st.gen + 1)
        val e23 = not(in_u32(t22))
        val f24 = if (e23) { ...f17, done: true, fault: true } else { ...f17, st: { ...f17.st, gen: t22 } }
        f24
      }
      f20
    }
    val f25 = if (f19.done) f19 else {
      val f26 = { ...f19, st: { ...f19.st, refined: 0 } }
      f26
    }
    val f27 = if (f25.done) f25 else {
      val f28 = { ...f25, ret: { insert: 0, keep: f25.st.reading, convert: (f25.st.live and (f25.st.reading >= 2)), request: (f25.st.reading >= 2), second: false, apply: false, accepted: true, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
      f28
    }
    { st: if (f27.fault) state_in else f27.st, ret: f27.ret, fault: f27.fault }
  }
  
  // compose.odin:564:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def set_secure(state_in: Compose, on: bool): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, l1_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (on) {
      val f2 = { ...f0, l1_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false } }
      val f3 = if ((f2.st.reading > 0)) {
        val f4 = if ((f2.st.pending_insert == 0)) {
          val f5 = { ...f2, l1_eff: { ...f2.l1_eff, insert: f2.st.reading } }
          f5
        } else {
          f2
        }
        val f6 = { ...f4, l1_eff: { ...f4.l1_eff, close_list: (f4.st.mode == Mode_Choose) } }
        val f7 = { ...f6, l1_eff: { ...f6.l1_eff, cancel: true } }
        val f8 = { ...f7, st: { ...f7.st, reading: 0 } }
        val f9 = { ...f8, st: { ...f8.st, settled: 0 } }
        val f10 = { ...f9, st: { ...f9.st, mode: Mode_Empty } }
        val f11 = { ...f10, st: { ...f10.st, refined: f10.st.gen } }
        val f12 = { ...f11, st: { ...f11.st, held: false } }
        val f13 = { ...f12, st: { ...f12.st, has_result: false } }
        val f14 = { ...f13, st: { ...f13.st, escaped: false } }
        val f15 = { ...f14, st: { ...f14.st, gen_cands: 0 } }
        f15
      } else {
        f2
      }
      val f16 = { ...f3, st: { ...f3.st, undo: 0 } }
      val f17 = { ...f16, st: { ...f16.st, undoing: false } }
      val f18 = { ...f17, st: { ...f17.st, pending_insert: 0 } }
      val f19 = { ...f18, st: { ...f18.st, pending_undo: false } }
      val f20 = { ...f19, st: { ...f19.st, secure: true } }
      val f21 = { ...f20, ret: f20.l1_eff, done: true }
      f21
    } else {
      f0
    }
    val f22 = if (f1.done) f1 else {
      val f23 = { ...f1, st: { ...f1.st, secure: false } }
      f23
    }
    val f24 = if (f22.done) f22 else {
      val f25 = { ...f22, ret: { insert: 0, keep: f22.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
      f25
    }
    { st: if (f24.fault) state_in else f24.st, ret: f24.ret, fault: f24.fault }
  }
  
  // compose.odin:595:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def set_live(state_in: Compose, on: bool): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, st: { ...f0.st, live: on } }
      val f3 = { ...f2, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f3
    } else {
      f0
    }
    val f4 = if (f1.done) f1 else {
      val f5 = if ((f1.st.live == on)) {
        val f6 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f6
      } else {
        f1
      }
      f5
    }
    val f7 = if (f4.done) f4 else {
      val f8 = { ...f4, st: { ...f4.st, live: on } }
      f8
    }
    val f9 = if (f7.done) f7 else {
      val f10 = if ((f7.st.mode == Mode_Empty)) {
        val f11 = { ...f7, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f11
      } else {
        f7
      }
      f10
    }
    val f12 = if (f9.done) f9 else {
      val f13 = if (on) {
        val f14 = if ((f9.st.mode == Mode_Convert)) {
          val f15 = { ...f9, st: { ...f9.st, mode: Mode_Edit } }
          val f16 = { ...f15, ret: { insert: 0, keep: f15.st.reading, convert: (f15.st.reading >= 2), request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
          f16
        } else {
          f9
        }
        val f17 = if (f14.done) f14 else {
          val f18 = if (((f14.st.mode == Mode_Edit) and not(f14.st.escaped))) {
            val f19 = { ...f14, ret: { insert: 0, keep: f14.st.reading, convert: (f14.st.reading >= 2), request: false, second: false, apply: ((f14.st.refined == f14.st.gen) and f14.st.has_result), accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
            f19
          } else {
            f14
          }
          f18
        }
        f17
      } else {
        val f20 = if ((f9.st.mode == Mode_Edit)) {
          val f21 = { ...f9, ret: { insert: 0, keep: f9.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: true }, done: true }
          f21
        } else {
          f9
        }
        f20
      }
      f13
    }
    val f22 = if (f12.done) f12 else {
      val f23 = { ...f12, ret: { insert: 0, keep: f12.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
      f23
    }
    { st: if (f22.fault) state_in else f22.st, ret: f22.ret, fault: f22.fault }
  }
  
  // compose.odin:634:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def cancel_undo(state_in: Compose): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, st: { ...f1.st, undo: 0 } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val f6 = { ...f3, st: { ...f3.st, undoing: false } }
      f6
    }
    val f7 = if (f5.done) f5 else {
      val f8 = { ...f5, st: { ...f5.st, pending_undo: false } }
      f8
    }
    val f9 = if (f7.done) f7 else {
      val f10 = { ...f7, ret: { insert: 0, keep: f7.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
      f10
    }
    { st: if (f9.fault) state_in else f9.st, ret: f9.ret, fault: f9.fault }
  }
  
  // compose.odin:647:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def abort_mark(state_in: Compose): { st: Compose, ret: Effect, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, l0_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false } }
    val f1 = if (f0.st.secure) {
      val f2 = { ...f0, ret: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: true, show_raw: false }, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (((f1.st.mode == Mode_Empty) or (f1.st.pending_insert > 0))) {
        val f5 = { ...f1, ret: { insert: 0, keep: f1.st.reading, convert: false, request: false, second: false, apply: false, accepted: false, cancel: false, close_list: false, pass: false, show_raw: false }, done: true }
        f5
      } else {
        f1
      }
      f4
    }
    val f6 = if (f3.done) f3 else {
      val f7 = { ...f3, l0_eff: { insert: 0, keep: 0, convert: false, request: false, second: false, apply: false, accepted: false, cancel: true, close_list: (f3.st.mode == Mode_Choose), pass: false, show_raw: false } }
      f7
    }
    val f8 = if (f6.done) f6 else {
      val f9 = { ...f6, st: { ...f6.st, reading: 0 } }
      f9
    }
    val f10 = if (f8.done) f8 else {
      val f11 = { ...f8, st: { ...f8.st, settled: 0 } }
      f11
    }
    val f12 = if (f10.done) f10 else {
      val f13 = { ...f10, st: { ...f10.st, mode: Mode_Empty } }
      f13
    }
    val f14 = if (f12.done) f12 else {
      val f15 = { ...f12, st: { ...f12.st, refined: f12.st.gen } }
      f15
    }
    val f16 = if (f14.done) f14 else {
      val f17 = { ...f14, st: { ...f14.st, held: false } }
      f17
    }
    val f18 = if (f16.done) f16 else {
      val f19 = { ...f16, st: { ...f16.st, has_result: false } }
      f19
    }
    val f20 = if (f18.done) f18 else {
      val f21 = { ...f18, st: { ...f18.st, escaped: false } }
      f21
    }
    val f22 = if (f20.done) f20 else {
      val f23 = { ...f20, st: { ...f20.st, gen_cands: 0 } }
      f23
    }
    val f24 = if (f22.done) f22 else {
      val f25 = { ...f22, ret: f22.l0_eff, done: true }
      f25
    }
    { st: if (f24.fault) state_in else f24.st, ret: f24.ret, fault: f24.fault }
  }
  
}

// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: core/fix
// source-file: fix.odin sha256=7fb6771ecf30f7ef4c1ed7cca34310e579154b4a57b3f4637e1e877ffb354e90
// overflow-default: wrap
// body-sha256: 3026ceca955b60cd5abd3f2c457cebbba3366f645e7a331f6371eb8ad10d5462
module fix {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def in_u8(x: int): bool = x >= 0 and x <= 255
  pure def in_u16(x: int): bool = x >= 0 and x <= 65535
  pure def in_u32(x: int): bool = x >= 0 and x <= 4294967295
  pure def div_trunc(a: int, b: int): int = if (b == 0) 0 else a / b
  pure def rem_trunc(a: int, b: int): int = if (b == 0) 0 else a % b
  pure def enum_value_Dir(x: Dir): int = match x { | Dir_Prev => 0 | Dir_Next => 1 }
  
  // fix.odin:12:1
  type Phase = Phase_Idle | Phase_Checking | Phase_Showing | Phase_Applying
  // fix.odin:19:1
  type Next = Next_Ignore | Next_Publish | Next_Finished
  // fix.odin:25:1
  type Dir = Dir_Prev | Dir_Next
  // fix.odin:30:1
  type Apply_Mode = Apply_Mode_None | Apply_Mode_One | Apply_Mode_All_Eligible | Apply_Mode_Revert
  // fix.odin:37:1
  type Step = Step_None | Step_Verify | Step_Replace | Step_Done | Step_Failed
  // fix.odin:45:1
  type Fix = { phase: Phase, count: int, cursor: int, target: int, eligible: int, applied: int, skipped: int, pending: int, session: int, batch: int, part: int, parts: int, missed: int, u_in_part: int, apply_mode: Apply_Mode, ready: bool, target_eligible: bool }
  pure val MAX_FINDINGS = 32
  pure val MAX_BATCHES_PER_PART = 32
  pure val MAX_PARTS = 2000
  pure val MAX_SESSION = 4294967295
  
  // fix.odin:68:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def bit_of(idx: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0, l1_v: 0, l2_k: 0 }
    val f1 = { ...f0, l1_v: 1 }
    val f2 = { ...f1, l2_k: idx }
    val f3 = if ((f2.l2_k >= 16)) {
      val t4 = (f2.l1_v * 65536)
      val e5 = not(in_u32(t4))
      val f6 = if (e5) { ...f2, done: true, fault: true } else { ...f2, l1_v: t4 }
      val f7 = if (f6.done) f6 else {
        val t8 = (f6.l2_k - 16)
        val e9 = not(in_u8(t8))
        val f10 = if (e9) { ...f6, done: true, fault: true } else { ...f6, l2_k: t8 }
        f10
      }
      f7
    } else {
      f2
    }
    val f11 = if (f3.done) f3 else {
      val f12 = if ((f3.l2_k >= 8)) {
        val t13 = (f3.l1_v * 256)
        val e14 = not(in_u32(t13))
        val f15 = if (e14) { ...f3, done: true, fault: true } else { ...f3, l1_v: t13 }
        val f16 = if (f15.done) f15 else {
          val t17 = (f15.l2_k - 8)
          val e18 = not(in_u8(t17))
          val f19 = if (e18) { ...f15, done: true, fault: true } else { ...f15, l2_k: t17 }
          f19
        }
        f16
      } else {
        f3
      }
      f12
    }
    val f20 = if (f11.done) f11 else {
      val f21 = if ((f11.l2_k >= 4)) {
        val t22 = (f11.l1_v * 16)
        val e23 = not(in_u32(t22))
        val f24 = if (e23) { ...f11, done: true, fault: true } else { ...f11, l1_v: t22 }
        val f25 = if (f24.done) f24 else {
          val t26 = (f24.l2_k - 4)
          val e27 = not(in_u8(t26))
          val f28 = if (e27) { ...f24, done: true, fault: true } else { ...f24, l2_k: t26 }
          f28
        }
        f25
      } else {
        f11
      }
      f21
    }
    val f29 = if (f20.done) f20 else {
      val f30 = if ((f20.l2_k >= 2)) {
        val t31 = (f20.l1_v * 4)
        val e32 = not(in_u32(t31))
        val f33 = if (e32) { ...f20, done: true, fault: true } else { ...f20, l1_v: t31 }
        val f34 = if (f33.done) f33 else {
          val t35 = (f33.l2_k - 2)
          val e36 = not(in_u8(t35))
          val f37 = if (e36) { ...f33, done: true, fault: true } else { ...f33, l2_k: t35 }
          f37
        }
        f34
      } else {
        f20
      }
      f30
    }
    val f38 = if (f29.done) f29 else {
      val f39 = if ((f29.l2_k >= 1)) {
        val t40 = (f29.l1_v * 2)
        val e41 = not(in_u32(t40))
        val f42 = if (e41) { ...f29, done: true, fault: true } else { ...f29, l1_v: t40 }
        f42
      } else {
        f29
      }
      f39
    }
    val f43 = if (f38.done) f38 else {
      val f44 = { ...f38, ret: f38.l1_v, done: true }
      f44
    }
    { ret: f43.ret, fault: f43.fault }
  }
  
  // fix.odin:96:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def has_bit(mask: int, idx: int): { ret: bool, fault: bool } = {
    val f0 = { done: false, fault: false, ret: false, l2_m: 0, l3_k: 0 }
    val f1 = { ...f0, l2_m: mask }
    val f2 = { ...f1, l3_k: idx }
    val f3 = if ((f2.l3_k >= 16)) {
      val f4 = { ...f2, l2_m: div_trunc(f2.l2_m, 65536) }
      val t5 = (f4.l3_k - 16)
      val e6 = not(in_u8(t5))
      val f7 = if (e6) { ...f4, done: true, fault: true } else { ...f4, l3_k: t5 }
      f7
    } else {
      f2
    }
    val f8 = if (f3.done) f3 else {
      val f9 = if ((f3.l3_k >= 8)) {
        val f10 = { ...f3, l2_m: div_trunc(f3.l2_m, 256) }
        val t11 = (f10.l3_k - 8)
        val e12 = not(in_u8(t11))
        val f13 = if (e12) { ...f10, done: true, fault: true } else { ...f10, l3_k: t11 }
        f13
      } else {
        f3
      }
      f9
    }
    val f14 = if (f8.done) f8 else {
      val f15 = if ((f8.l3_k >= 4)) {
        val f16 = { ...f8, l2_m: div_trunc(f8.l2_m, 16) }
        val t17 = (f16.l3_k - 4)
        val e18 = not(in_u8(t17))
        val f19 = if (e18) { ...f16, done: true, fault: true } else { ...f16, l3_k: t17 }
        f19
      } else {
        f8
      }
      f15
    }
    val f20 = if (f14.done) f14 else {
      val f21 = if ((f14.l3_k >= 2)) {
        val f22 = { ...f14, l2_m: div_trunc(f14.l2_m, 4) }
        val t23 = (f22.l3_k - 2)
        val e24 = not(in_u8(t23))
        val f25 = if (e24) { ...f22, done: true, fault: true } else { ...f22, l3_k: t23 }
        f25
      } else {
        f14
      }
      f21
    }
    val f26 = if (f20.done) f20 else {
      val f27 = if ((f20.l3_k >= 1)) {
        val f28 = { ...f20, l2_m: div_trunc(f20.l2_m, 2) }
        f28
      } else {
        f20
      }
      f27
    }
    val f29 = if (f26.done) f26 else {
      val f30 = { ...f26, ret: (rem_trunc(f26.l2_m, 2) != 0), done: true }
      f30
    }
    { ret: f29.ret, fault: f29.fault }
  }
  
  // fix.odin:124:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def mask_low(mask: int, count: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0, l2_hi: 0, l3_k: 0 }
    val f1 = if ((count >= MAX_FINDINGS)) {
      val f2 = { ...f0, ret: mask, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, l2_hi: mask }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val f6 = { ...f3, l3_k: count }
      f6
    }
    val f7 = if (f5.done) f5 else {
      val f8 = if ((f5.l3_k >= 16)) {
        val f9 = { ...f5, l2_hi: div_trunc(f5.l2_hi, 65536) }
        val t10 = (f9.l3_k - 16)
        val e11 = not(in_u8(t10))
        val f12 = if (e11) { ...f9, done: true, fault: true } else { ...f9, l3_k: t10 }
        f12
      } else {
        f5
      }
      f8
    }
    val f13 = if (f7.done) f7 else {
      val f14 = if ((f7.l3_k >= 8)) {
        val f15 = { ...f7, l2_hi: div_trunc(f7.l2_hi, 256) }
        val t16 = (f15.l3_k - 8)
        val e17 = not(in_u8(t16))
        val f18 = if (e17) { ...f15, done: true, fault: true } else { ...f15, l3_k: t16 }
        f18
      } else {
        f7
      }
      f14
    }
    val f19 = if (f13.done) f13 else {
      val f20 = if ((f13.l3_k >= 4)) {
        val f21 = { ...f13, l2_hi: div_trunc(f13.l2_hi, 16) }
        val t22 = (f21.l3_k - 4)
        val e23 = not(in_u8(t22))
        val f24 = if (e23) { ...f21, done: true, fault: true } else { ...f21, l3_k: t22 }
        f24
      } else {
        f13
      }
      f20
    }
    val f25 = if (f19.done) f19 else {
      val f26 = if ((f19.l3_k >= 2)) {
        val f27 = { ...f19, l2_hi: div_trunc(f19.l2_hi, 4) }
        val t28 = (f27.l3_k - 2)
        val e29 = not(in_u8(t28))
        val f30 = if (e29) { ...f27, done: true, fault: true } else { ...f27, l3_k: t28 }
        f30
      } else {
        f19
      }
      f26
    }
    val f31 = if (f25.done) f25 else {
      val f32 = if ((f25.l3_k >= 1)) {
        val f33 = { ...f25, l2_hi: div_trunc(f25.l2_hi, 2) }
        f33
      } else {
        f25
      }
      f32
    }
    val f34 = if (f31.done) f31 else {
      val f35 = { ...f31, l3_k: count }
      f35
    }
    val f36 = if (f34.done) f34 else {
      val f37 = if ((f34.l3_k >= 16)) {
        val t38 = (f34.l2_hi * 65536)
        val e39 = not(in_u32(t38))
        val f40 = if (e39) { ...f34, done: true, fault: true } else { ...f34, l2_hi: t38 }
        val f41 = if (f40.done) f40 else {
          val t42 = (f40.l3_k - 16)
          val e43 = not(in_u8(t42))
          val f44 = if (e43) { ...f40, done: true, fault: true } else { ...f40, l3_k: t42 }
          f44
        }
        f41
      } else {
        f34
      }
      f37
    }
    val f45 = if (f36.done) f36 else {
      val f46 = if ((f36.l3_k >= 8)) {
        val t47 = (f36.l2_hi * 256)
        val e48 = not(in_u32(t47))
        val f49 = if (e48) { ...f36, done: true, fault: true } else { ...f36, l2_hi: t47 }
        val f50 = if (f49.done) f49 else {
          val t51 = (f49.l3_k - 8)
          val e52 = not(in_u8(t51))
          val f53 = if (e52) { ...f49, done: true, fault: true } else { ...f49, l3_k: t51 }
          f53
        }
        f50
      } else {
        f36
      }
      f46
    }
    val f54 = if (f45.done) f45 else {
      val f55 = if ((f45.l3_k >= 4)) {
        val t56 = (f45.l2_hi * 16)
        val e57 = not(in_u32(t56))
        val f58 = if (e57) { ...f45, done: true, fault: true } else { ...f45, l2_hi: t56 }
        val f59 = if (f58.done) f58 else {
          val t60 = (f58.l3_k - 4)
          val e61 = not(in_u8(t60))
          val f62 = if (e61) { ...f58, done: true, fault: true } else { ...f58, l3_k: t60 }
          f62
        }
        f59
      } else {
        f45
      }
      f55
    }
    val f63 = if (f54.done) f54 else {
      val f64 = if ((f54.l3_k >= 2)) {
        val t65 = (f54.l2_hi * 4)
        val e66 = not(in_u32(t65))
        val f67 = if (e66) { ...f54, done: true, fault: true } else { ...f54, l2_hi: t65 }
        val f68 = if (f67.done) f67 else {
          val t69 = (f67.l3_k - 2)
          val e70 = not(in_u8(t69))
          val f71 = if (e70) { ...f67, done: true, fault: true } else { ...f67, l3_k: t69 }
          f71
        }
        f68
      } else {
        f54
      }
      f64
    }
    val f72 = if (f63.done) f63 else {
      val f73 = if ((f63.l3_k >= 1)) {
        val t74 = (f63.l2_hi * 2)
        val e75 = not(in_u32(t74))
        val f76 = if (e75) { ...f63, done: true, fault: true } else { ...f63, l2_hi: t74 }
        f76
      } else {
        f63
      }
      f73
    }
    val f77 = if (f72.done) f72 else {
      val t79 = (mask - f72.l2_hi)
      val e80 = not(in_u32(t79))
      val f78 = if (e80) { ...f72, done: true, fault: true } else { ...f72, ret: t79, done: true }
      f78
    }
    { ret: f77.ret, fault: f77.fault }
  }
  
  // fix.odin:175:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def first_bit(mask: int): { ret: int, fault: bool } = {
    val f0 = { done: false, fault: false, ret: 0, l1_m: 0, l2_idx: 0 }
    val f1 = if ((mask == 0)) {
      val f2 = { ...f0, ret: MAX_FINDINGS, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, l1_m: mask }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val f6 = { ...f3, l2_idx: 0 }
      f6
    }
    val f7 = if (f5.done) f5 else {
      val f8 = if ((rem_trunc(f5.l1_m, 65536) == 0)) {
        val t9 = (f5.l2_idx + 16)
        val e10 = not(in_u8(t9))
        val f11 = if (e10) { ...f5, done: true, fault: true } else { ...f5, l2_idx: t9 }
        val f12 = if (f11.done) f11 else {
          val f13 = { ...f11, l1_m: div_trunc(f11.l1_m, 65536) }
          f13
        }
        f12
      } else {
        f5
      }
      f8
    }
    val f14 = if (f7.done) f7 else {
      val f15 = if ((rem_trunc(f7.l1_m, 256) == 0)) {
        val t16 = (f7.l2_idx + 8)
        val e17 = not(in_u8(t16))
        val f18 = if (e17) { ...f7, done: true, fault: true } else { ...f7, l2_idx: t16 }
        val f19 = if (f18.done) f18 else {
          val f20 = { ...f18, l1_m: div_trunc(f18.l1_m, 256) }
          f20
        }
        f19
      } else {
        f7
      }
      f15
    }
    val f21 = if (f14.done) f14 else {
      val f22 = if ((rem_trunc(f14.l1_m, 16) == 0)) {
        val t23 = (f14.l2_idx + 4)
        val e24 = not(in_u8(t23))
        val f25 = if (e24) { ...f14, done: true, fault: true } else { ...f14, l2_idx: t23 }
        val f26 = if (f25.done) f25 else {
          val f27 = { ...f25, l1_m: div_trunc(f25.l1_m, 16) }
          f27
        }
        f26
      } else {
        f14
      }
      f22
    }
    val f28 = if (f21.done) f21 else {
      val f29 = if ((rem_trunc(f21.l1_m, 4) == 0)) {
        val t30 = (f21.l2_idx + 2)
        val e31 = not(in_u8(t30))
        val f32 = if (e31) { ...f21, done: true, fault: true } else { ...f21, l2_idx: t30 }
        val f33 = if (f32.done) f32 else {
          val f34 = { ...f32, l1_m: div_trunc(f32.l1_m, 4) }
          f34
        }
        f33
      } else {
        f21
      }
      f29
    }
    val f35 = if (f28.done) f28 else {
      val f36 = if ((rem_trunc(f28.l1_m, 2) == 0)) {
        val t37 = (f28.l2_idx + 1)
        val e38 = not(in_u8(t37))
        val f39 = if (e38) { ...f28, done: true, fault: true } else { ...f28, l2_idx: t37 }
        f39
      } else {
        f28
      }
      f36
    }
    val f40 = if (f35.done) f35 else {
      val f41 = { ...f35, ret: f35.l2_idx, done: true }
      f41
    }
    { ret: f40.ret, fault: f40.fault }
  }
  
  // fix.odin:206:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def begin(state_in: Fix, parts: int): { st: Fix, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = if ((((f0.st.phase != Phase_Idle) or (parts == 0)) or (parts > MAX_PARTS))) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((f1.st.session == MAX_SESSION)) {
        val f5 = { ...f1, st: { ...f1.st, session: 1 } }
        f5
      } else {
        val t6 = (f1.st.session + 1)
        val e7 = not(in_u32(t6))
        val f8 = if (e7) { ...f1, done: true, fault: true } else { ...f1, st: { ...f1.st, session: t6 } }
        f8
      }
      f4
    }
    val f9 = if (f3.done) f3 else {
      val f10 = { ...f3, st: { ...f3.st, phase: Phase_Checking } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, st: { ...f9.st, count: 0 } }
      f12
    }
    val f13 = if (f11.done) f11 else {
      val f14 = { ...f11, st: { ...f11.st, cursor: 0 } }
      f14
    }
    val f15 = if (f13.done) f13 else {
      val f16 = { ...f13, st: { ...f13.st, target: 0 } }
      f16
    }
    val f17 = if (f15.done) f15 else {
      val f18 = { ...f15, st: { ...f15.st, eligible: 0 } }
      f18
    }
    val f19 = if (f17.done) f17 else {
      val f20 = { ...f17, st: { ...f17.st, applied: 0 } }
      f20
    }
    val f21 = if (f19.done) f19 else {
      val f22 = { ...f19, st: { ...f19.st, skipped: 0 } }
      f22
    }
    val f23 = if (f21.done) f21 else {
      val f24 = { ...f21, st: { ...f21.st, pending: 0 } }
      f24
    }
    val f25 = if (f23.done) f23 else {
      val f26 = { ...f23, st: { ...f23.st, batch: 1 } }
      f26
    }
    val f27 = if (f25.done) f25 else {
      val f28 = { ...f25, st: { ...f25.st, part: 0 } }
      f28
    }
    val f29 = if (f27.done) f27 else {
      val f30 = { ...f27, st: { ...f27.st, parts: parts } }
      f30
    }
    val f31 = if (f29.done) f29 else {
      val f32 = { ...f29, st: { ...f29.st, missed: 0 } }
      f32
    }
    val f33 = if (f31.done) f31 else {
      val f34 = { ...f31, st: { ...f31.st, u_in_part: 0 } }
      f34
    }
    val f35 = if (f33.done) f33 else {
      val f36 = { ...f33, st: { ...f33.st, apply_mode: Apply_Mode_None } }
      f36
    }
    val f37 = if (f35.done) f35 else {
      val f38 = { ...f35, st: { ...f35.st, ready: false } }
      f38
    }
    val f39 = if (f37.done) f37 else {
      val f40 = { ...f37, st: { ...f37.st, target_eligible: false } }
      f40
    }
    val f41 = if (f39.done) f39 else {
      val f42 = { ...f39, ret: true, done: true }
      f42
    }
    { st: if (f41.fault) state_in else f41.st, ret: f41.ret, fault: f41.fault }
  }
  
  // fix.odin:238:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def batch_done(state_in: Fix, session: int, batch: int, ok: bool, last_of_part: bool): { st: Fix, ret: Next, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: Next_Ignore }
    val f1 = if ((((((f0.st.phase != Phase_Checking) or (session == 0)) or (session != f0.st.session)) or (batch == 0)) or (batch != f0.st.batch))) {
      val f2 = { ...f0, ret: Next_Ignore, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (not(ok)) {
        val t5 = (f1.st.missed + 1)
        val e6 = not(in_u16(t5))
        val f7 = if (e6) { ...f1, done: true, fault: true } else { ...f1, st: { ...f1.st, missed: t5 } }
        f7
      } else {
        f1
      }
      f4
    }
    val f8 = if (f3.done) f3 else {
      val t9 = (f3.st.u_in_part + 1)
      val e10 = not(in_u8(t9))
      val f11 = if (e10) { ...f3, done: true, fault: true } else { ...f3, st: { ...f3.st, u_in_part: t9 } }
      f11
    }
    val f12 = if (f8.done) f8 else {
      val f13 = if ((last_of_part or (f8.st.u_in_part >= MAX_BATCHES_PER_PART))) {
        val t14 = (f8.st.part + 1)
        val e15 = not(in_u16(t14))
        val f16 = if (e15) { ...f8, done: true, fault: true } else { ...f8, st: { ...f8.st, part: t14 } }
        val f17 = if (f16.done) f16 else {
          val f18 = { ...f16, st: { ...f16.st, u_in_part: 0 } }
          f18
        }
        val f19 = if (f17.done) f17 else {
          val f20 = if ((f17.st.part >= f17.st.parts)) {
            val f21 = { ...f17, st: { ...f17.st, phase: Phase_Showing } }
            val f22 = { ...f21, st: { ...f21.st, batch: 0 } }
            val f23 = { ...f22, ret: Next_Finished, done: true }
            f23
          } else {
            f17
          }
          f20
        }
        f19
      } else {
        f8
      }
      f13
    }
    val f24 = if (f12.done) f12 else {
      val t25 = (f12.st.batch + 1)
      val e26 = not(in_u16(t25))
      val f27 = if (e26) { ...f12, done: true, fault: true } else { ...f12, st: { ...f12.st, batch: t25 } }
      f27
    }
    val f28 = if (f24.done) f24 else {
      val f29 = { ...f24, ret: Next_Publish, done: true }
      f29
    }
    { st: if (f28.fault) state_in else f28.st, ret: f28.ret, fault: f28.fault }
  }
  
  // fix.odin:262:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def cut(state_in: Fix): { st: Fix, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = if ((f0.st.phase != Phase_Checking)) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, st: { ...f1.st, phase: Phase_Showing } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val f6 = { ...f3, st: { ...f3.st, batch: 0 } }
      f6
    }
    val f7 = if (f5.done) f5 else {
      val f8 = { ...f5, ret: true, done: true }
      f8
    }
    { st: if (f7.fault) state_in else f7.st, ret: f7.ret, fault: f7.fault }
  }
  
  // fix.odin:274:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def found(state_in: Fix, count: int, eligible: int): { st: Fix, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false }
    val f1 = if ((((f0.st.phase != Phase_Showing) or (f0.st.count != 0)) or (count > MAX_FINDINGS))) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if ((count == 0)) {
        val f5 = { ...f1, st: { ...f1.st, phase: Phase_Idle } }
        val f6 = { ...f5, ret: true, done: true }
        f6
      } else {
        f1
      }
      f4
    }
    val f7 = if (f3.done) f3 else {
      val f8 = { ...f3, st: { ...f3.st, count: count } }
      f8
    }
    val f9 = if (f7.done) f7 else {
      val f10 = { ...f7, st: { ...f7.st, cursor: 0 } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, st: { ...f9.st, target: 0 } }
      f12
    }
    val f13 = if (f11.done) f11 else {
      val t14 = mask_low(eligible, count)
      val f15 = if (t14.fault) { ...f11, done: true, fault: true } else { ...f11, st: { ...f11.st, eligible: t14.ret } }
      f15
    }
    val f16 = if (f13.done) f13 else {
      val f17 = { ...f13, st: { ...f13.st, pending: f13.st.eligible } }
      f17
    }
    val f18 = if (f16.done) f16 else {
      val f19 = { ...f16, st: { ...f16.st, applied: 0 } }
      f19
    }
    val f20 = if (f18.done) f18 else {
      val f21 = { ...f18, st: { ...f18.st, skipped: 0 } }
      f21
    }
    val f22 = if (f20.done) f20 else {
      val f23 = { ...f20, st: { ...f20.st, target_eligible: false } }
      f23
    }
    val f24 = if (f22.done) f22 else {
      val f25 = { ...f22, ret: true, done: true }
      f25
    }
    { st: if (f24.fault) state_in else f24.st, ret: f24.ret, fault: f24.fault }
  }
  
  // fix.odin:295:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def move(state_in: Fix, dir: Dir): { st: Fix, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false, l1_old: 0 }
    val f1 = if (((f0.st.phase != Phase_Showing) or (f0.st.count == 0))) {
      val f2 = { ...f0, ret: false, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, l1_old: f1.st.cursor }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val t6 = enum_value_Dir(dir)
      val f7 = if (t6 == 0) {
        val f8 = if ((f3.st.cursor == 0)) {
          val t9 = (f3.st.count - 1)
          val e10 = not(in_u8(t9))
          val f11 = if (e10) { ...f3, done: true, fault: true } else { ...f3, st: { ...f3.st, cursor: t9 } }
          f11
        } else {
          val t12 = (f3.st.cursor - 1)
          val e13 = not(in_u8(t12))
          val f14 = if (e13) { ...f3, done: true, fault: true } else { ...f3, st: { ...f3.st, cursor: t12 } }
          f14
        }
        f8
      } else if (t6 == 1) {
        val t15 = (f3.st.cursor + 1)
        val e16 = not(in_u8(t15))
        val f17 = if (e16) { ...f3, done: true, fault: true } else if ((t15 >= f3.st.count)) {
          val f18 = { ...f3, st: { ...f3.st, cursor: 0 } }
          f18
        } else {
          val t19 = (f3.st.cursor + 1)
          val e20 = not(in_u8(t19))
          val f21 = if (e20) { ...f3, done: true, fault: true } else { ...f3, st: { ...f3.st, cursor: t19 } }
          f21
        }
        f17
      } else {
        f3
      }
      f7
    }
    val f22 = if (f5.done) f5 else {
      val f23 = { ...f5, ret: (f5.st.cursor != f5.l1_old), done: true }
      f23
    }
    { st: if (f22.fault) state_in else f22.st, ret: f22.ret, fault: f22.fault }
  }
  
  // fix.odin:320:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def apply_one(state_in: Fix): { st: Fix, ret: Step, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: Step_None }
    val f1 = if (((f0.st.phase != Phase_Showing) or (f0.st.count == 0))) {
      val f2 = { ...f0, ret: Step_None, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val t4 = (f1.st.applied + f1.st.skipped)
      val e5 = not(in_u32(t4))
      val t6 = has_bit(t4, f1.st.cursor)
      val f7 = if (e5 or t6.fault) { ...f1, done: true, fault: true } else if (t6.ret) {
        val f8 = { ...f1, ret: Step_None, done: true }
        f8
      } else {
        f1
      }
      f7
    }
    val f9 = if (f3.done) f3 else {
      val f10 = { ...f3, st: { ...f3.st, phase: Phase_Applying } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, st: { ...f9.st, target: f9.st.cursor } }
      f12
    }
    val f13 = if (f11.done) f11 else {
      val f14 = { ...f11, st: { ...f11.st, apply_mode: Apply_Mode_One } }
      f14
    }
    val f15 = if (f13.done) f13 else {
      val f16 = { ...f13, st: { ...f13.st, ready: false } }
      f16
    }
    val f17 = if (f15.done) f15 else {
      val t18 = has_bit(f15.st.eligible, f15.st.cursor)
      val f19 = if (t18.fault) { ...f15, done: true, fault: true } else { ...f15, st: { ...f15.st, target_eligible: t18.ret } }
      f19
    }
    val f20 = if (f17.done) f17 else {
      val f21 = { ...f17, ret: Step_Verify, done: true }
      f21
    }
    { st: if (f20.fault) state_in else f20.st, ret: f20.ret, fault: f20.fault }
  }
  
  // fix.odin:338:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def apply_all_eligible(state_in: Fix): { st: Fix, ret: Step, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: Step_None, l0_idx: 0 }
    val f1 = if (((f0.st.phase != Phase_Showing) or (f0.st.count == 0))) {
      val f2 = { ...f0, ret: Step_None, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val t4 = first_bit(f1.st.pending)
      val f5 = if (t4.fault) { ...f1, done: true, fault: true } else { ...f1, l0_idx: t4.ret }
      f5
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((f3.l0_idx >= f3.st.count)) {
        val f8 = { ...f3, ret: Step_None, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = { ...f6, st: { ...f6.st, phase: Phase_Applying } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, st: { ...f9.st, target: f9.l0_idx } }
      f12
    }
    val f13 = if (f11.done) f11 else {
      val f14 = { ...f11, st: { ...f11.st, apply_mode: Apply_Mode_All_Eligible } }
      f14
    }
    val f15 = if (f13.done) f13 else {
      val f16 = { ...f13, st: { ...f13.st, ready: false } }
      f16
    }
    val f17 = if (f15.done) f15 else {
      val f18 = { ...f15, st: { ...f15.st, target_eligible: true } }
      f18
    }
    val f19 = if (f17.done) f17 else {
      val f20 = { ...f17, ret: Step_Verify, done: true }
      f20
    }
    { st: if (f19.fault) state_in else f19.st, ret: f19.ret, fault: f19.fault }
  }
  
  // fix.odin:357:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def verified(state_in: Fix, ok: bool): { st: Fix, ret: Step, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: Step_None, l1_bit: 0 }
    val f1 = if (((f0.st.phase != Phase_Applying) or f0.st.ready)) {
      val f2 = { ...f0, ret: Step_None, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = if (ok) {
        val f5 = { ...f1, st: { ...f1.st, ready: true } }
        val f6 = { ...f5, ret: Step_Replace, done: true }
        f6
      } else {
        f1
      }
      f4
    }
    val f7 = if (f3.done) f3 else {
      val f8 = if ((f3.st.apply_mode != Apply_Mode_Revert)) {
        val t9 = bit_of(f3.st.target)
        val f10 = if (t9.fault) { ...f3, done: true, fault: true } else { ...f3, l1_bit: t9.ret }
        val f11 = if (f10.done) f10 else {
          val t12 = (f10.st.skipped + f10.l1_bit)
          val e13 = not(in_u32(t12))
          val f14 = if (e13) { ...f10, done: true, fault: true } else { ...f10, st: { ...f10.st, skipped: t12 } }
          f14
        }
        val f15 = if (f11.done) f11 else {
          val f16 = if (f11.st.target_eligible) {
            val t17 = (f11.st.pending - f11.l1_bit)
            val e18 = not(in_u32(t17))
            val f19 = if (e18) { ...f11, done: true, fault: true } else { ...f11, st: { ...f11.st, pending: t17 } }
            f19
          } else {
            f11
          }
          f16
        }
        f15
      } else {
        f3
      }
      f8
    }
    val f20 = if (f7.done) f7 else {
      val f21 = { ...f7, st: { ...f7.st, phase: Phase_Showing } }
      f21
    }
    val f22 = if (f20.done) f20 else {
      val f23 = { ...f20, st: { ...f20.st, apply_mode: Apply_Mode_None } }
      f23
    }
    val f24 = if (f22.done) f22 else {
      val f25 = { ...f22, st: { ...f22.st, ready: false } }
      f25
    }
    val f26 = if (f24.done) f24 else {
      val f27 = { ...f24, st: { ...f24.st, target_eligible: false } }
      f27
    }
    val f28 = if (f26.done) f26 else {
      val f29 = { ...f26, ret: Step_Failed, done: true }
      f29
    }
    { st: if (f28.fault) state_in else f28.st, ret: f28.ret, fault: f28.fault }
  }
  
  // fix.odin:382:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def replaced(state_in: Fix, ok: bool): { st: Fix, ret: Step, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: Step_None, l1_bit: 0, l2_next_mask: 0, l3_next: 0 }
    val f1 = if ((((f0.st.phase != Phase_Applying) or not(f0.st.ready)) or (f0.st.apply_mode == Apply_Mode_None))) {
      val f2 = { ...f0, ret: Step_None, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val f4 = { ...f1, st: { ...f1.st, ready: false } }
      f4
    }
    val f5 = if (f3.done) f3 else {
      val t6 = bit_of(f3.st.target)
      val f7 = if (t6.fault) { ...f3, done: true, fault: true } else { ...f3, l1_bit: t6.ret }
      f7
    }
    val f8 = if (f5.done) f5 else {
      val f9 = if (not(ok)) {
        val f10 = if ((f5.st.apply_mode != Apply_Mode_Revert)) {
          val t11 = (f5.st.skipped + f5.l1_bit)
          val e12 = not(in_u32(t11))
          val f13 = if (e12) { ...f5, done: true, fault: true } else { ...f5, st: { ...f5.st, skipped: t11 } }
          val f14 = if (f13.done) f13 else {
            val f15 = if (f13.st.target_eligible) {
              val t16 = (f13.st.pending - f13.l1_bit)
              val e17 = not(in_u32(t16))
              val f18 = if (e17) { ...f13, done: true, fault: true } else { ...f13, st: { ...f13.st, pending: t16 } }
              f18
            } else {
              f13
            }
            f15
          }
          f14
        } else {
          f5
        }
        val f19 = if (f10.done) f10 else {
          val f20 = { ...f10, st: { ...f10.st, phase: Phase_Showing } }
          f20
        }
        val f21 = if (f19.done) f19 else {
          val f22 = { ...f19, st: { ...f19.st, apply_mode: Apply_Mode_None } }
          f22
        }
        val f23 = if (f21.done) f21 else {
          val f24 = { ...f21, st: { ...f21.st, target_eligible: false } }
          f24
        }
        val f25 = if (f23.done) f23 else {
          val f26 = { ...f23, ret: Step_Failed, done: true }
          f26
        }
        f25
      } else {
        f5
      }
      f9
    }
    val f27 = if (f8.done) f8 else {
      val f28 = if ((f8.st.apply_mode == Apply_Mode_One)) {
        val t29 = (f8.st.applied + f8.l1_bit)
        val e30 = not(in_u32(t29))
        val f31 = if (e30) { ...f8, done: true, fault: true } else { ...f8, st: { ...f8.st, applied: t29 } }
        val f32 = if (f31.done) f31 else {
          val f33 = if (f31.st.target_eligible) {
            val t34 = (f31.st.pending - f31.l1_bit)
            val e35 = not(in_u32(t34))
            val f36 = if (e35) { ...f31, done: true, fault: true } else { ...f31, st: { ...f31.st, pending: t34 } }
            f36
          } else {
            f31
          }
          f33
        }
        val f37 = if (f32.done) f32 else {
          val f38 = { ...f32, st: { ...f32.st, phase: Phase_Showing } }
          f38
        }
        val f39 = if (f37.done) f37 else {
          val f40 = { ...f37, st: { ...f37.st, apply_mode: Apply_Mode_None } }
          f40
        }
        val f41 = if (f39.done) f39 else {
          val f42 = { ...f39, st: { ...f39.st, target_eligible: false } }
          f42
        }
        val f43 = if (f41.done) f41 else {
          val f44 = { ...f41, ret: Step_Done, done: true }
          f44
        }
        f43
      } else {
        f8
      }
      f28
    }
    val f45 = if (f27.done) f27 else {
      val f46 = { ...f27, l2_next_mask: 0 }
      f46
    }
    val f47 = if (f45.done) f45 else {
      val f48 = if ((f45.st.apply_mode == Apply_Mode_All_Eligible)) {
        val t49 = (f45.st.applied + f45.l1_bit)
        val e50 = not(in_u32(t49))
        val f51 = if (e50) { ...f45, done: true, fault: true } else { ...f45, st: { ...f45.st, applied: t49 } }
        val f52 = if (f51.done) f51 else {
          val t53 = (f51.st.pending - f51.l1_bit)
          val e54 = not(in_u32(t53))
          val f55 = if (e54) { ...f51, done: true, fault: true } else { ...f51, st: { ...f51.st, pending: t53 } }
          f55
        }
        val f56 = if (f52.done) f52 else {
          val f57 = { ...f52, l2_next_mask: f52.st.pending }
          f57
        }
        f56
      } else {
        val t58 = (f45.st.applied - f45.l1_bit)
        val e59 = not(in_u32(t58))
        val f60 = if (e59) { ...f45, done: true, fault: true } else { ...f45, st: { ...f45.st, applied: t58 } }
        val f61 = if (f60.done) f60 else {
          val f62 = if (f60.st.target_eligible) {
            val t63 = (f60.st.pending + f60.l1_bit)
            val e64 = not(in_u32(t63))
            val f65 = if (e64) { ...f60, done: true, fault: true } else { ...f60, st: { ...f60.st, pending: t63 } }
            f65
          } else {
            f60
          }
          f62
        }
        val f66 = if (f61.done) f61 else {
          val f67 = { ...f61, l2_next_mask: f61.st.applied }
          f67
        }
        f66
      }
      f48
    }
    val f68 = if (f47.done) f47 else {
      val t69 = first_bit(f47.l2_next_mask)
      val f70 = if (t69.fault) { ...f47, done: true, fault: true } else { ...f47, l3_next: t69.ret }
      f70
    }
    val f71 = if (f68.done) f68 else {
      val f72 = if ((f68.l3_next < f68.st.count)) {
        val f73 = { ...f68, st: { ...f68.st, target: f68.l3_next } }
        val f74 = if ((f73.st.apply_mode == Apply_Mode_Revert)) {
          val t75 = has_bit(f73.st.eligible, f73.l3_next)
          val f76 = if (t75.fault) { ...f73, done: true, fault: true } else { ...f73, st: { ...f73.st, target_eligible: t75.ret } }
          f76
        } else {
          val f77 = { ...f73, st: { ...f73.st, target_eligible: true } }
          f77
        }
        val f78 = if (f74.done) f74 else {
          val f79 = { ...f74, ret: Step_Verify, done: true }
          f79
        }
        f78
      } else {
        f68
      }
      f72
    }
    val f80 = if (f71.done) f71 else {
      val f81 = { ...f71, st: { ...f71.st, phase: Phase_Showing } }
      f81
    }
    val f82 = if (f80.done) f80 else {
      val f83 = { ...f80, st: { ...f80.st, apply_mode: Apply_Mode_None } }
      f83
    }
    val f84 = if (f82.done) f82 else {
      val f85 = { ...f82, st: { ...f82.st, target_eligible: false } }
      f85
    }
    val f86 = if (f84.done) f84 else {
      val f87 = { ...f84, ret: Step_Done, done: true }
      f87
    }
    { st: if (f86.fault) state_in else f86.st, ret: f86.ret, fault: f86.fault }
  }
  
  // fix.odin:440:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def revert(state_in: Fix): { st: Fix, ret: Step, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: Step_None, l0_idx: 0 }
    val f1 = if (((f0.st.phase != Phase_Showing) or (f0.st.count == 0))) {
      val f2 = { ...f0, ret: Step_None, done: true }
      f2
    } else {
      f0
    }
    val f3 = if (f1.done) f1 else {
      val t4 = first_bit(f1.st.applied)
      val f5 = if (t4.fault) { ...f1, done: true, fault: true } else { ...f1, l0_idx: t4.ret }
      f5
    }
    val f6 = if (f3.done) f3 else {
      val f7 = if ((f3.l0_idx >= f3.st.count)) {
        val f8 = { ...f3, ret: Step_None, done: true }
        f8
      } else {
        f3
      }
      f7
    }
    val f9 = if (f6.done) f6 else {
      val f10 = { ...f6, st: { ...f6.st, phase: Phase_Applying } }
      f10
    }
    val f11 = if (f9.done) f9 else {
      val f12 = { ...f9, st: { ...f9.st, target: f9.l0_idx } }
      f12
    }
    val f13 = if (f11.done) f11 else {
      val f14 = { ...f11, st: { ...f11.st, apply_mode: Apply_Mode_Revert } }
      f14
    }
    val f15 = if (f13.done) f13 else {
      val f16 = { ...f13, st: { ...f13.st, ready: false } }
      f16
    }
    val f17 = if (f15.done) f15 else {
      val t18 = has_bit(f15.st.eligible, f15.l0_idx)
      val f19 = if (t18.fault) { ...f15, done: true, fault: true } else { ...f15, st: { ...f15.st, target_eligible: t18.ret } }
      f19
    }
    val f20 = if (f17.done) f17 else {
      val f21 = { ...f17, ret: Step_Verify, done: true }
      f21
    }
    { st: if (f20.fault) state_in else f20.st, ret: f20.ret, fault: f20.fault }
  }
  
  // fix.odin:460:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def end(state_in: Fix): { st: Fix, ret: bool, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: false, l0_was_checking: false }
    val f1 = { ...f0, l0_was_checking: (f0.st.phase == Phase_Checking) }
    val f2 = { ...f1, st: { ...f1.st, phase: Phase_Idle } }
    val f3 = { ...f2, st: { ...f2.st, count: 0 } }
    val f4 = { ...f3, st: { ...f3.st, cursor: 0 } }
    val f5 = { ...f4, st: { ...f4.st, target: 0 } }
    val f6 = { ...f5, st: { ...f5.st, eligible: 0 } }
    val f7 = { ...f6, st: { ...f6.st, applied: 0 } }
    val f8 = { ...f7, st: { ...f7.st, skipped: 0 } }
    val f9 = { ...f8, st: { ...f8.st, pending: 0 } }
    val f10 = { ...f9, st: { ...f9.st, batch: 0 } }
    val f11 = { ...f10, st: { ...f10.st, part: 0 } }
    val f12 = { ...f11, st: { ...f11.st, parts: 0 } }
    val f13 = { ...f12, st: { ...f12.st, missed: 0 } }
    val f14 = { ...f13, st: { ...f13.st, u_in_part: 0 } }
    val f15 = { ...f14, st: { ...f14.st, apply_mode: Apply_Mode_None } }
    val f16 = { ...f15, st: { ...f15.st, ready: false } }
    val f17 = { ...f16, st: { ...f16.st, target_eligible: false } }
    val f18 = { ...f17, ret: f17.l0_was_checking, done: true }
    { st: if (f18.fault) state_in else f18.st, ret: f18.ret, fault: f18.fault }
  }
  
}

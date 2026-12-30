// raven-ir extract-quint (raven-ir/1 quint)
// GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-quint`.
// source: tests/coverage/quint_base/core/qmini
// source-file: qmini.odin sha256=1540d1325f1b9ed549e4328820556f60beba37dd7edd40b13ccd2073bc0b65db
// overflow-default: wrap
// body-sha256: e5f1b1ccd598fef41ce9c6b28af008fcdccb8c435b1d42742f149229829da185
module qmini {
  // ---- fixed-width integer primitives (Quint `int` is unbounded) ----
  pure def in_u8(x: int): bool = x >= 0 and x <= 255
  
  // qmini.odin:3:1
  type State = { count: int }
  
  // qmini.odin:8:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def bump(state_in: State): { st: State, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0 }
    val f1 = if ((f0.st.count < 10)) {
      val t2 = (f0.st.count + 1)
      val e3 = not(in_u8(t2))
      val f4 = if (e3) { ...f0, done: true, fault: true } else { ...f0, st: { ...f0.st, count: t2 } }
      f4
    } else {
      f0
    }
    val f5 = if (f1.done) f1 else {
      val f6 = { ...f1, ret: f1.st.count, done: true }
      f6
    }
    { st: if (f5.fault) state_in else f5.st, ret: f5.ret, fault: f5.fault }
  }
  
  // qmini.odin:16:1
  // overflow mode: checked (arithmetic that leaves the type range sets fault)
  pure def reset(state_in: State): { st: State, ret: int, fault: bool } = {
    val f0 = { st: state_in, done: false, fault: false, ret: 0 }
    val f1 = { ...f0, st: { ...f0.st, count: 0 } }
    val f2 = { ...f1, ret: f1.st.count, done: true }
    { st: if (f2.fault) state_in else f2.st, ret: f2.ret, fault: f2.fault }
  }
  
}

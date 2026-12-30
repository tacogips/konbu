module qmini_spec {
  import qmini as m from "./extracted/qmini"

  type Action =
    | Init
    | Bump
    | Reset

  pure val Z: m::State = { count: 0 }

  var st: m::State
  var prev: m::State
  var last: Action
  var ret_val: int
  var faulted: bool

  action init = all {
    st' = Z,
    prev' = Z,
    last' = Init,
    ret_val' = 0,
    faulted' = false,
  }

  action do_bump = {
    val r = m::bump(st)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Bump,
      ret_val' = r.ret,
      faulted' = (faulted or r.fault),
    }
  }

  action do_reset = {
    val r = m::reset(st)
    all {
      st' = if (r.fault) st else r.st,
      prev' = st,
      last' = Reset,
      ret_val' = r.ret,
      faulted' = (faulted or r.fault),
    }
  }

  action step = any {
    do_bump,
    do_bump,
    do_reset,
  }

  val no_fault = not(faulted)

  val bounded = st.count >= 0 and st.count <= 10

  val step_contract = match last {
    | Init => st.count == 0
    | Bump =>
        if (prev.count < 10) (st.count == prev.count + 1 and ret_val == st.count)
        else (st.count == 10 and ret_val == 10)
    | Reset => st.count == 0 and ret_val == 0
  }

  val safe = and {
    no_fault,
    bounded,
    step_contract,
  }

  val reached_max_witness = not(st.count == 10)
}

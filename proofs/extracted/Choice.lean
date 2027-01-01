-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: core/choice
-- source-file: choice.odin sha256=0dc96fbaab7917ecefd5587c441c3770bba811aed708def26d76a635473d15ce
-- overflow-default: wrap
-- fragment: advanced
-- check-invariants: false
-- body-sha256: 37a98c7a330c3f7623a608fff8b3fef0e71375663e755682480686b46b10543b
set_option linter.unusedVariables false
namespace Choice

inductive RavenFault where
  | Div_By_Zero
  | Div_Overflow
  | Shift_Range
  | Overflow
  | Index_OOB
  | Slice_OOB
  | Len_Overflow
  | Measure_Negative
  | Measure_Not_Decreasing
  | Bound_Exceeded
  | Invariant_Violation
  deriving Repr, DecidableEq, Inhabited

def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_add_u32 (a b : UInt32) : Except RavenFault UInt32 := if a.toNat + b.toNat < 4294967296 then .ok (a + b) else .error .Overflow
def raven_sub_u32 (a b : UInt32) : Except RavenFault UInt32 := if b.toNat ≤ a.toNat then .ok (a - b) else .error .Overflow
def raven_shl_raw_u32 (a : UInt32) (n : Int) : UInt32 := raven_ofint_u32 ((a.toNat : Int) * 2 ^ n.toNat)
def raven_shr_raw_u32 (a : UInt32) (n : Int) : UInt32 := raven_ofint_u32 ((a.toNat : Int) / 2 ^ n.toNat)
def raven_shr_u32 (a : UInt32) (n : Int) : Except RavenFault UInt32 := if 0 ≤ n ∧ n < 32 then .ok (raven_shr_raw_u32 a n) else .error .Shift_Range
def raven_len_u32 (n : Nat) : Except RavenFault UInt32 := if n ≤ 4294967295 then .ok (UInt32.ofNat n) else .error .Len_Overflow
def raven_aget {α : Type} (v : Array α) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB

-- choice.odin:34:1
structure Item where
  eligible : Bool
  kind : UInt8
  gap : Int64
  shift : Int64
  gain : Int64
  deriving Repr, DecidableEq, Inhabited

def MAX_ITEMS : UInt32 := (32 : UInt32)
def MAX_ENTRIES : UInt32 := (2048 : UInt32)
def MAX_WEIGHT : UInt32 := (16 : UInt32)
def WEIGHT_STEP : UInt32 := (4 : UInt32)
def MAX_CLOCK : UInt32 := (268435455 : UInt32)
def MAX_STAMP : UInt32 := (16777215 : UInt32)
def MAX_AGE_SHIFT : UInt32 := (5 : UInt32)
def GAP_NAME : Int64 := (30000 : Int64)
def GAP_FEWER_KANJI : Int64 := (30000 : Int64)
def GAP_MORE_KANJI : Int64 := (15000 : Int64)
def GAP_OTHER : Int64 := (30000 : Int64)
def GAP_OTHER_CTX : Int64 := (5000 : Int64)
def SHIFT_NARROW : Int64 := (500 : Int64)
def SHIFT_WIDE : Int64 := (2000 : Int64)
def NOMODEL_COST_LIMIT : Int64 := (1500 : Int64)
def KIND_NAME : UInt8 := (0 : UInt8)
def KIND_FEWER_KANJI : UInt8 := (1 : UInt8)
def KIND_MORE_KANJI : UInt8 := (2 : UInt8)
def KIND_OTHER : UInt8 := (3 : UInt8)

-- choice.odin:44:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def gap_limit (kind : UInt8) (has_context : Bool) (for_list : Bool) : Except RavenFault Int64 := do
  if (decide (kind = (0 : UInt8))) then
    return (30000 : Int64)
  if (decide (kind = (1 : UInt8))) then
    return (30000 : Int64)
  if (decide (kind = (2 : UInt8))) then
    return (15000 : Int64)
  if (has_context && (!for_list)) then
    return (5000 : Int64)
  return (30000 : Int64)
-- proof obligation: a call of gap_limit does not fault
def gap_limit_no_fault (kind : UInt8) (has_context : Bool) (for_list : Bool) : Prop := (_root_.Choice.gap_limit kind has_context for_list).toBool = true

-- choice.odin:62:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def shift_limit (kind : UInt8) (alone : Bool) : Except RavenFault Int64 := do
  if (alone || (decide (kind = (0 : UInt8)))) then
    return (2000 : Int64)
  return (500 : Int64)
-- proof obligation: a call of shift_limit does not fault
def shift_limit_no_fault (kind : UInt8) (alone : Bool) : Prop := (_root_.Choice.shift_limit kind alone).toBool = true

-- choice.odin:71:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def qualifies (item : Item) (has_context : Bool) (alone : Bool) (for_list : Bool) : Except RavenFault Bool := do
  if ((!item.eligible) || (decide (item.gain ≤ (0 : Int64)))) then
    return false
  let t2 ← (do let x1 ← (_root_.Choice.gap_limit item.kind has_context for_list); pure (decide (item.gap > x1)))
  if t2 then
    return false
  let t4 ← (do let x3 ← (_root_.Choice.shift_limit item.kind alone); pure (decide (item.shift > x3)))
  if t4 then
    return false
  return true
-- proof obligation: a call of qualifies does not fault
def qualifies_no_fault (item : Item) (has_context : Bool) (alone : Bool) (for_list : Bool) : Prop := (_root_.Choice.qualifies item has_context alone for_list).toBool = true

def pick__loop0_measure (items : (Array Item)) (base_idx : UInt32) (has_context : Bool) (alone : Bool) (n : UInt32) (best_idx : UInt32) (best_gain : Int64) (best_gap : Int64) (found : Bool) (i : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (i.toNat : Int))
def pick__loop0_m (items : (Array Item)) (base_idx : UInt32) (has_context : Bool) (alone : Bool) (n : UInt32) (best_idx : UInt32) (best_gain : Int64) (best_gap : Int64) (found : Bool) (i : UInt32) : Nat := match pick__loop0_measure items base_idx has_context alone n best_idx best_gain best_gap found i with | .ok v => v.toNat | .error _ => 0

def pick__loop0_body (items : (Array Item)) (base_idx : UInt32) (has_context : Bool) (alone : Bool) (n : UInt32) (best_idx : UInt32) (best_gain : Int64) (best_gap : Int64) (found : Bool) (i : UInt32) : Except RavenFault (Nat × (Option UInt32) × UInt32 × Int64 × Int64 × Bool × UInt32) := do
  let mut best_idx := best_idx
  let mut best_gain := best_gain
  let mut best_gap := best_gap
  let mut found := found
  let mut i := i
  if (decide (i ≠ base_idx)) then
    let mut it : Item ← (raven_aget items (i.toNat : Int))
    let t1 ← (_root_.Choice.qualifies it has_context alone false)
    if t1 then
      if (((!found) || (decide (it.gain > best_gain))) || ((decide (it.gain = best_gain)) && (decide (it.gap < best_gap)))) then
        best_idx := i
        best_gain := it.gain
        best_gap := it.gap
        found := true
  let t2 ← (raven_add_u32 i (1 : UInt32))
  i := t2
  return (0, none, best_idx, best_gain, best_gap, found, i)

def pick__loop0 (items : (Array Item)) (base_idx : UInt32) (has_context : Bool) (alone : Bool) (n : UInt32) (best_idx : UInt32) (best_gain : Int64) (best_gap : Int64) (found : Bool) (i : UInt32) : Except RavenFault ((Option UInt32) × UInt32 × Int64 × Int64 × Bool × UInt32) :=
  let raven_mc : Nat := pick__loop0_m items base_idx has_context alone n best_idx best_gain best_gap found i
  do
    let mut best_idx := best_idx
    let mut best_gain := best_gain
    let mut best_gap := best_gap
    let mut found := found
    let mut i := i
    if !(decide (i < n)) then
      return (none, best_idx, best_gain, best_gap, found, i)
    let raven_mcur ← pick__loop0_measure items base_idx has_context alone n best_idx best_gain best_gap found i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← pick__loop0_body items base_idx has_context alone n best_idx best_gain best_gap found i
    best_idx := raven_tb.2.2.1
    best_gain := raven_tb.2.2.2.1
    best_gap := raven_tb.2.2.2.2.1
    found := raven_tb.2.2.2.2.2.1
    i := raven_tb.2.2.2.2.2.2
    let raven_mr := pick__loop0_measure items base_idx has_context alone n best_idx best_gain best_gap found i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : pick__loop0_m items base_idx has_context alone n best_idx best_gain best_gap found i < raven_mc then
      pick__loop0 items base_idx has_context alone n best_idx best_gain best_gap found i
    else
      if (decide (i < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, best_idx, best_gain, best_gap, found, i)
termination_by pick__loop0_m items base_idx has_context alone n best_idx best_gain best_gap found i
decreasing_by all_goals exact h

-- choice.odin:88:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site choice.odin:89:7: Len_In_Range (u32)
-- fault site choice.odin:99:18: No_Overflow (u32)
-- fault site choice.odin:101:10: Index_In_Bounds (Item)
-- fault site choice.odin:111:3: No_Overflow (u32)
def pick (items : (Array Item)) (base_idx : UInt32) (has_context : Bool) (alone : Bool) : Except RavenFault UInt32 := do
  let mut n : UInt32 ← (raven_len_u32 items.size)
  if (((decide (n = (0 : UInt32))) || (decide (n > (32 : UInt32)))) || (decide (base_idx ≥ n))) then
    return base_idx
  let mut best_idx : UInt32 := base_idx
  let mut best_gain : Int64 := (0 : Int64)
  let mut best_gap : Int64 := (0 : Int64)
  let mut found : Bool := false
  let mut i : UInt32 := (0 : UInt32)
  let t3 ← pick__loop0 items base_idx has_context alone n best_idx best_gain best_gap found i
  best_idx := t3.2.1
  best_gain := t3.2.2.1
  best_gap := t3.2.2.2.1
  found := t3.2.2.2.2.1
  i := t3.2.2.2.2.2
  return best_idx
-- proof obligation: a call of pick does not fault
def pick_no_fault (items : (Array Item)) (base_idx : UInt32) (has_context : Bool) (alone : Bool) : Prop := (_root_.Choice.pick items base_idx has_context alone).toBool = true

-- choice.odin:119:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def qualifies_no_model (item : Item) (one_seg : Bool) (for_list : Bool) : Except RavenFault Bool := do
  if ((!item.eligible) || (decide (item.gain ≤ (0 : Int64)))) then
    return false
  if (decide (item.gap > (1500 : Int64))) then
    return false
  if (((((!for_list) && (!one_seg)) && (decide (item.kind ≠ (0 : UInt8)))) && (decide (item.kind ≠ (1 : UInt8)))) && (decide (item.kind ≠ (2 : UInt8)))) then
    return false
  return true
-- proof obligation: a call of qualifies_no_model does not fault
def qualifies_no_model_no_fault (item : Item) (one_seg : Bool) (for_list : Bool) : Prop := (_root_.Choice.qualifies_no_model item one_seg for_list).toBool = true

def pick_no_model__loop0_measure (items : (Array Item)) (base_idx : UInt32) (one_seg : Bool) (n : UInt32) (best_idx : UInt32) (best_gain : Int64) (best_cost : Int64) (found : Bool) (i : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (i.toNat : Int))
def pick_no_model__loop0_m (items : (Array Item)) (base_idx : UInt32) (one_seg : Bool) (n : UInt32) (best_idx : UInt32) (best_gain : Int64) (best_cost : Int64) (found : Bool) (i : UInt32) : Nat := match pick_no_model__loop0_measure items base_idx one_seg n best_idx best_gain best_cost found i with | .ok v => v.toNat | .error _ => 0

def pick_no_model__loop0_body (items : (Array Item)) (base_idx : UInt32) (one_seg : Bool) (n : UInt32) (best_idx : UInt32) (best_gain : Int64) (best_cost : Int64) (found : Bool) (i : UInt32) : Except RavenFault (Nat × (Option UInt32) × UInt32 × Int64 × Int64 × Bool × UInt32) := do
  let mut best_idx := best_idx
  let mut best_gain := best_gain
  let mut best_cost := best_cost
  let mut found := found
  let mut i := i
  if (decide (i ≠ base_idx)) then
    let mut it : Item ← (raven_aget items (i.toNat : Int))
    let t1 ← (_root_.Choice.qualifies_no_model it one_seg false)
    if t1 then
      if (((!found) || (decide (it.gain > best_gain))) || ((decide (it.gain = best_gain)) && (decide (it.gap < best_cost)))) then
        best_idx := i
        best_gain := it.gain
        best_cost := it.gap
        found := true
  let t2 ← (raven_add_u32 i (1 : UInt32))
  i := t2
  return (0, none, best_idx, best_gain, best_cost, found, i)

def pick_no_model__loop0 (items : (Array Item)) (base_idx : UInt32) (one_seg : Bool) (n : UInt32) (best_idx : UInt32) (best_gain : Int64) (best_cost : Int64) (found : Bool) (i : UInt32) : Except RavenFault ((Option UInt32) × UInt32 × Int64 × Int64 × Bool × UInt32) :=
  let raven_mc : Nat := pick_no_model__loop0_m items base_idx one_seg n best_idx best_gain best_cost found i
  do
    let mut best_idx := best_idx
    let mut best_gain := best_gain
    let mut best_cost := best_cost
    let mut found := found
    let mut i := i
    if !(decide (i < n)) then
      return (none, best_idx, best_gain, best_cost, found, i)
    let raven_mcur ← pick_no_model__loop0_measure items base_idx one_seg n best_idx best_gain best_cost found i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← pick_no_model__loop0_body items base_idx one_seg n best_idx best_gain best_cost found i
    best_idx := raven_tb.2.2.1
    best_gain := raven_tb.2.2.2.1
    best_cost := raven_tb.2.2.2.2.1
    found := raven_tb.2.2.2.2.2.1
    i := raven_tb.2.2.2.2.2.2
    let raven_mr := pick_no_model__loop0_measure items base_idx one_seg n best_idx best_gain best_cost found i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : pick_no_model__loop0_m items base_idx one_seg n best_idx best_gain best_cost found i < raven_mc then
      pick_no_model__loop0 items base_idx one_seg n best_idx best_gain best_cost found i
    else
      if (decide (i < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, best_idx, best_gain, best_cost, found, i)
termination_by pick_no_model__loop0_m items base_idx one_seg n best_idx best_gain best_cost found i
decreasing_by all_goals exact h

-- choice.odin:135:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site choice.odin:136:7: Len_In_Range (u32)
-- fault site choice.odin:146:18: No_Overflow (u32)
-- fault site choice.odin:148:10: Index_In_Bounds (Item)
-- fault site choice.odin:158:3: No_Overflow (u32)
def pick_no_model (items : (Array Item)) (base_idx : UInt32) (one_seg : Bool) : Except RavenFault UInt32 := do
  let mut n : UInt32 ← (raven_len_u32 items.size)
  if (((decide (n = (0 : UInt32))) || (decide (n > (32 : UInt32)))) || (decide (base_idx ≥ n))) then
    return base_idx
  let mut best_idx : UInt32 := base_idx
  let mut best_gain : Int64 := (0 : Int64)
  let mut best_cost : Int64 := (0 : Int64)
  let mut found : Bool := false
  let mut i : UInt32 := (0 : UInt32)
  let t3 ← pick_no_model__loop0 items base_idx one_seg n best_idx best_gain best_cost found i
  best_idx := t3.2.1
  best_gain := t3.2.2.1
  best_cost := t3.2.2.2.1
  found := t3.2.2.2.2.1
  i := t3.2.2.2.2.2
  return best_idx
-- proof obligation: a call of pick_no_model does not fault
def pick_no_model_no_fault (items : (Array Item)) (base_idx : UInt32) (one_seg : Bool) : Prop := (_root_.Choice.pick_no_model items base_idx one_seg).toBool = true

-- choice.odin:165:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site choice.odin:169:8: No_Overflow (u32)
def boost_weight (w : UInt32) : Except RavenFault UInt32 := do
  if (decide (w ≥ (16 : UInt32))) then
    return (16 : UInt32)
  let mut nw : UInt32 ← (raven_add_u32 w (4 : UInt32))
  if (decide (nw > (16 : UInt32))) then
    return (16 : UInt32)
  return nw
-- proof obligation: a call of boost_weight does not fault
def boost_weight_no_fault (w : UInt32) : Prop := (_root_.Choice.boost_weight w).toBool = true

-- choice.odin:178:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site choice.odin:183:9: Shift_In_Range (u32)
def decay_weight (w : UInt32) : Except RavenFault UInt32 := do
  let mut c : UInt32 := w
  if (decide (c > (16 : UInt32))) then
    c := (16 : UInt32)
  return (raven_shr_raw_u32 c 1)
-- proof obligation: a call of decay_weight does not fault
def decay_weight_no_fault (w : UInt32) : Prop := (_root_.Choice.decay_weight w).toBool = true

-- choice.odin:188:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site choice.odin:192:9: No_Overflow (u32)
def advance_clock (clock : UInt32) : Except RavenFault UInt32 := do
  if (decide (clock ≥ (268435455 : UInt32))) then
    return (268435455 : UInt32)
  let t1 ← (raven_add_u32 clock (1 : UInt32))
  return t1
-- proof obligation: a call of advance_clock does not fault
def advance_clock_no_fault (clock : UInt32) : Prop := (_root_.Choice.advance_clock clock).toBool = true

-- choice.odin:197:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site choice.odin:202:9: Shift_In_Range (u32)
def clock_stamp (clock : UInt32) : Except RavenFault UInt32 := do
  let mut c : UInt32 := clock
  if (decide (c > (268435455 : UInt32))) then
    c := (268435455 : UInt32)
  return (raven_shr_raw_u32 c 4)
-- proof obligation: a call of clock_stamp does not fault
def clock_stamp_no_fault (clock : UInt32) : Prop := (_root_.Choice.clock_stamp clock).toBool = true

-- choice.odin:207:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site choice.odin:216:10: Shift_In_Range (u32)
def pack_meta (weight : UInt32) (stamp : UInt32) : Except RavenFault UInt32 := do
  let mut w : UInt32 := weight
  if (decide (w > (16 : UInt32))) then
    w := (16 : UInt32)
  let mut st : UInt32 := stamp
  if (decide (st > (16777215 : UInt32))) then
    st := (16777215 : UInt32)
  return ((raven_shl_raw_u32 w 24) ||| st)
-- proof obligation: a call of pack_meta does not fault
def pack_meta_no_fault (weight : UInt32) (stamp : UInt32) : Prop := (_root_.Choice.pack_meta weight stamp).toBool = true

-- choice.odin:221:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site choice.odin:222:9: Shift_In_Range (u32)
def unpack_weight (u_meta : UInt32) : Except RavenFault UInt32 := do
  return (raven_shr_raw_u32 u_meta 24)
-- proof obligation: a call of unpack_weight does not fault
def unpack_weight_no_fault (u_meta : UInt32) : Prop := (_root_.Choice.unpack_weight u_meta).toBool = true

-- choice.odin:227:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def unpack_stamp (u_meta : UInt32) : Except RavenFault UInt32 := do
  return (u_meta &&& (16777215 : UInt32))
-- proof obligation: a call of unpack_stamp does not fault
def unpack_stamp_no_fault (u_meta : UInt32) : Prop := (_root_.Choice.unpack_stamp u_meta).toBool = true

-- choice.odin:234:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site choice.odin:242:12: No_Overflow (u32)
-- fault site choice.odin:244:8: Shift_In_Range (u32)
-- fault site choice.odin:248:9: Shift_In_Range (u32)
def aged_weight (weight : UInt32) (stamp : UInt32) (now_clock : UInt32) : Except RavenFault UInt32 := do
  let mut w : UInt32 := weight
  if (decide (w > (16 : UInt32))) then
    w := (16 : UInt32)
  let mut now_st : UInt32 ← (_root_.Choice.clock_stamp now_clock)
  let mut age_st : UInt32 := (0 : UInt32)
  if (decide (stamp < now_st)) then
    let t1 ← (raven_sub_u32 now_st stamp)
    age_st := t1
  let mut sh : UInt32 := (raven_shr_raw_u32 age_st 8)
  if (decide (sh > (5 : UInt32))) then
    sh := (5 : UInt32)
  let t2 ← (raven_shr_u32 w (sh.toNat : Int))
  return t2
-- proof obligation: a call of aged_weight does not fault
def aged_weight_no_fault (weight : UInt32) (stamp : UInt32) (now_clock : UInt32) : Prop := (_root_.Choice.aged_weight weight stamp now_clock).toBool = true

def evict_pick__loop0_measure (fps : (Array UInt64)) (metas : (Array UInt32)) (count : UInt32) (now_clock : UInt32) (best_idx : UInt32) (best_aw : UInt32) (best_st : UInt32) (best_fp : UInt64) (i : UInt32) : Except RavenFault Int := pure ((count.toNat : Int) - (i.toNat : Int))
def evict_pick__loop0_m (fps : (Array UInt64)) (metas : (Array UInt32)) (count : UInt32) (now_clock : UInt32) (best_idx : UInt32) (best_aw : UInt32) (best_st : UInt32) (best_fp : UInt64) (i : UInt32) : Nat := match evict_pick__loop0_measure fps metas count now_clock best_idx best_aw best_st best_fp i with | .ok v => v.toNat | .error _ => 0

def evict_pick__loop0_body (fps : (Array UInt64)) (metas : (Array UInt32)) (count : UInt32) (now_clock : UInt32) (best_idx : UInt32) (best_aw : UInt32) (best_st : UInt32) (best_fp : UInt64) (i : UInt32) : Except RavenFault (Nat × (Option UInt32) × UInt32 × UInt32 × UInt32 × UInt64 × UInt32) := do
  let mut best_idx := best_idx
  let mut best_aw := best_aw
  let mut best_st := best_st
  let mut best_fp := best_fp
  let mut i := i
  let mut m : UInt32 ← (raven_aget metas (i.toNat : Int))
  let mut st : UInt32 ← (_root_.Choice.unpack_stamp m)
  let mut aw : UInt32 ← (do let x7 ← (_root_.Choice.unpack_weight m); (_root_.Choice.aged_weight x7 st now_clock))
  let mut fp : UInt64 ← (raven_aget fps (i.toNat : Int))
  let mut better : Bool := false
  if (decide (aw < best_aw)) then
    better := true
  else
    if (decide (aw = best_aw)) then
      if (decide (st < best_st)) then
        better := true
      else
        if ((decide (st = best_st)) && (decide (fp < best_fp))) then
          better := true
  if better then
    best_idx := i
    best_aw := aw
    best_st := st
    best_fp := fp
  let t8 ← (raven_add_u32 i (1 : UInt32))
  i := t8
  return (0, none, best_idx, best_aw, best_st, best_fp, i)

def evict_pick__loop0 (fps : (Array UInt64)) (metas : (Array UInt32)) (count : UInt32) (now_clock : UInt32) (best_idx : UInt32) (best_aw : UInt32) (best_st : UInt32) (best_fp : UInt64) (i : UInt32) : Except RavenFault ((Option UInt32) × UInt32 × UInt32 × UInt32 × UInt64 × UInt32) :=
  let raven_mc : Nat := evict_pick__loop0_m fps metas count now_clock best_idx best_aw best_st best_fp i
  do
    let mut best_idx := best_idx
    let mut best_aw := best_aw
    let mut best_st := best_st
    let mut best_fp := best_fp
    let mut i := i
    if !(decide (i < count)) then
      return (none, best_idx, best_aw, best_st, best_fp, i)
    let raven_mcur ← evict_pick__loop0_measure fps metas count now_clock best_idx best_aw best_st best_fp i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← evict_pick__loop0_body fps metas count now_clock best_idx best_aw best_st best_fp i
    best_idx := raven_tb.2.2.1
    best_aw := raven_tb.2.2.2.1
    best_st := raven_tb.2.2.2.2.1
    best_fp := raven_tb.2.2.2.2.2.1
    i := raven_tb.2.2.2.2.2.2
    let raven_mr := evict_pick__loop0_measure fps metas count now_clock best_idx best_aw best_st best_fp i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : evict_pick__loop0_m fps metas count now_clock best_idx best_aw best_st best_fp i < raven_mc then
      evict_pick__loop0 fps metas count now_clock best_idx best_aw best_st best_fp i
    else
      if (decide (i < count)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, best_idx, best_aw, best_st, best_fp, i)
termination_by evict_pick__loop0_m fps metas count now_clock best_idx best_aw best_st best_fp i
decreasing_by all_goals exact h

-- choice.odin:254:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site choice.odin:255:27: Len_In_Range (u32)
-- fault site choice.odin:255:52: Len_In_Range (u32)
-- fault site choice.odin:259:8: Index_In_Bounds (u32)
-- fault site choice.odin:262:13: Index_In_Bounds (u64)
-- fault site choice.odin:265:18: No_Overflow (u32)
-- fault site choice.odin:266:8: Index_In_Bounds (u32)
-- fault site choice.odin:269:9: Index_In_Bounds (u64)
-- fault site choice.odin:286:3: No_Overflow (u32)
def evict_pick (fps : (Array UInt64)) (metas : (Array UInt32)) (count : UInt32) (now_clock : UInt32) : Except RavenFault UInt32 := do
  let t4 ← (do let x3 ← (if (decide (count = (0 : UInt32))) then pure true else (do let x1 ← (raven_len_u32 fps.size); pure (decide (count > x1)))); (if x3 then pure true else (do let x2 ← (raven_len_u32 metas.size); pure (decide (count > x2)))))
  if t4 then
    return (0 : UInt32)
  let mut best_idx : UInt32 := (0 : UInt32)
  let mut m0 : UInt32 ← (raven_aget metas ((0 : UInt32).toNat : Int))
  let mut best_aw : UInt32 ← (do let x5 ← (_root_.Choice.unpack_weight m0); let x6 ← (_root_.Choice.unpack_stamp m0); (_root_.Choice.aged_weight x5 x6 now_clock))
  let mut best_st : UInt32 ← (_root_.Choice.unpack_stamp m0)
  let mut best_fp : UInt64 ← (raven_aget fps ((0 : UInt32).toNat : Int))
  let mut i : UInt32 := (1 : UInt32)
  let t9 ← evict_pick__loop0 fps metas count now_clock best_idx best_aw best_st best_fp i
  best_idx := t9.2.1
  best_aw := t9.2.2.1
  best_st := t9.2.2.2.1
  best_fp := t9.2.2.2.2.1
  i := t9.2.2.2.2.2
  return best_idx
-- proof obligation: a call of evict_pick does not fault
def evict_pick_no_fault (fps : (Array UInt64)) (metas : (Array UInt32)) (count : UInt32) (now_clock : UInt32) : Prop := (_root_.Choice.evict_pick fps metas count now_clock).toBool = true

-- choice.odin:294:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site choice.odin:302:9: No_Overflow (u32)
def next_count (count : UInt32) (existed : Bool) : Except RavenFault UInt32 := do
  let mut c : UInt32 := count
  if (decide (c > (2048 : UInt32))) then
    c := (2048 : UInt32)
  if (existed || (decide (c ≥ (2048 : UInt32)))) then
    return c
  let t1 ← (raven_add_u32 c (1 : UInt32))
  return t1
-- proof obligation: a call of next_count does not fault
def next_count_no_fault (count : UInt32) (existed : Bool) : Prop := (_root_.Choice.next_count count existed).toBool = true

end Choice

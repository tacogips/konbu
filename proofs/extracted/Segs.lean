-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: core/segs
-- source-file: segs.odin sha256=0b918671957a9c3ff5e3d3d9809fb05e1ff246ca75eca2726c9581b303c287fa
-- overflow-default: wrap
-- fragment: advanced
-- check-invariants: false
-- body-sha256: c528afd518dd9ea0bd57fb8f4b1320a3b38d32ccb659684df6dee54eb2e84536
set_option linter.unusedVariables false
namespace Segs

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

def raven_ofint_i32 (i : Int) : Int32 := Int32.ofInt i
def raven_add_i32 (a b : Int32) : Except RavenFault Int32 := if (-2147483648 : Int) ≤ a.toInt + b.toInt ∧ a.toInt + b.toInt ≤ 2147483647 then .ok (a + b) else .error .Overflow
def raven_ofint_u16 (i : Int) : UInt16 := UInt16.ofNat (i % 65536).toNat
def raven_sub_u16 (a b : UInt16) : Except RavenFault UInt16 := if b.toNat ≤ a.toNat then .ok (a - b) else .error .Overflow
def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_add_u32 (a b : UInt32) : Except RavenFault UInt32 := if a.toNat + b.toNat < 4294967296 then .ok (a + b) else .error .Overflow
def raven_sub_u32 (a b : UInt32) : Except RavenFault UInt32 := if b.toNat ≤ a.toNat then .ok (a - b) else .error .Overflow
def raven_len_u32 (n : Nat) : Except RavenFault UInt32 := if n ≤ 4294967295 then .ok (UInt32.ofNat n) else .error .Len_Overflow
def raven_ofint_u64 (i : Int) : UInt64 := UInt64.ofNat (i % 18446744073709551616).toNat
def raven_shl_raw_u64 (a : UInt64) (n : Int) : UInt64 := raven_ofint_u64 ((a.toNat : Int) * 2 ^ n.toNat)
def raven_shl_u64 (a : UInt64) (n : Int) : Except RavenFault UInt64 := if 0 ≤ n ∧ n < 64 then .ok (raven_shl_raw_u64 a n) else .error .Shift_Range
def raven_aget {α : Type} (v : Array α) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB
def raven_aset {α : Type} (v : Array α) (i : Int) (x : α) : Except RavenFault (Array α) :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v.set i.toNat x (by omega)) else .error .Index_OOB

-- segs.odin:24:1
structure Chunk_Cut where
  cut : UInt32
  found : Bool
  deriving Repr, DecidableEq, Inhabited

-- segs.odin:30:1
structure Segment where
  start : UInt16
  u_end : UInt16
  node_start : UInt16
  node_end : UInt16
  deriving Repr, DecidableEq, Inhabited

-- segs.odin:38:1
structure Keep_Result where
  prev_idx : UInt32
  keep : Bool
  deriving Repr, DecidableEq, Inhabited

-- segs.odin:44:1
structure Resize_Result where
  start : UInt16
  new_end : UInt16
  ok : Bool
  deriving Repr, DecidableEq, Inhabited

def MAX_READING : UInt16 := (64 : UInt16)
def MAX_SEGMENTS : UInt32 := (64 : UInt32)
def SETTLE_TAIL_MIN : UInt16 := (4 : UInt16)
def SETTLE_TAIL_FORCE : UInt16 := (8 : UInt16)
def CAP_SOFT : UInt16 := (40 : UInt16)
def CAP_KEEP_TAIL : UInt16 := (24 : UInt16)
def CAP_HARD : UInt16 := (48 : UInt16)
def UNPUNCTUATED_LOOKAHEAD : UInt32 := (8 : UInt32)
def MAX_LONG_RUNES : UInt32 := (1048576 : UInt32)

def split_path__loop0_measure (node_starts : (Array UInt16)) (node_ends : (Array UInt16)) (break_before : (Array Bool)) (out_segs : (Array Segment)) (k : UInt32) (count : UInt32) (seg_nstart : UInt32) (i : UInt32) : Except RavenFault Int := pure ((k.toNat : Int) - (i.toNat : Int))
def split_path__loop0_m (node_starts : (Array UInt16)) (node_ends : (Array UInt16)) (break_before : (Array Bool)) (out_segs : (Array Segment)) (k : UInt32) (count : UInt32) (seg_nstart : UInt32) (i : UInt32) : Nat := match split_path__loop0_measure node_starts node_ends break_before out_segs k count seg_nstart i with | .ok v => v.toNat | .error _ => 0

def split_path__loop0_body (node_starts : (Array UInt16)) (node_ends : (Array UInt16)) (break_before : (Array Bool)) (out_segs : (Array Segment)) (k : UInt32) (count : UInt32) (seg_nstart : UInt32) (i : UInt32) : Except RavenFault (Nat × (Option (UInt32 × (Array Segment))) × (Array Segment) × UInt32 × UInt32 × UInt32) := do
  let mut out_segs := out_segs
  let mut count := count
  let mut seg_nstart := seg_nstart
  let mut i := i
  let t7 ← (raven_aget break_before (i.toNat : Int))
  if t7 then
    let t8 := (count.toNat : Int)
    let t9 ← raven_aget out_segs t8
    let t14 ← (do let x12 ← (raven_aget node_starts (seg_nstart.toNat : Int)); let x13 ← (do let x11 ← (do let x10 ← (raven_sub_u32 i (1 : UInt32)); pure (x10.toNat : Int)); (raven_aget node_ends x11)); pure ({ start := x12, u_end := x13, node_start := (raven_ofint_u16 (seg_nstart.toNat : Int)), node_end := (raven_ofint_u16 (i.toNat : Int)) } : Segment))
    out_segs := (← raven_aset out_segs t8 t14)
    let t15 ← (raven_add_u32 count (1 : UInt32))
    count := t15
    seg_nstart := i
  let t16 ← (raven_add_u32 i (1 : UInt32))
  i := t16
  return (0, none, out_segs, count, seg_nstart, i)

def split_path__loop0 (node_starts : (Array UInt16)) (node_ends : (Array UInt16)) (break_before : (Array Bool)) (out_segs : (Array Segment)) (k : UInt32) (count : UInt32) (seg_nstart : UInt32) (i : UInt32) : Except RavenFault ((Option (UInt32 × (Array Segment))) × (Array Segment) × UInt32 × UInt32 × UInt32) :=
  let raven_mc : Nat := split_path__loop0_m node_starts node_ends break_before out_segs k count seg_nstart i
  do
    let mut out_segs := out_segs
    let mut count := count
    let mut seg_nstart := seg_nstart
    let mut i := i
    if !(decide (i < k)) then
      return (none, out_segs, count, seg_nstart, i)
    let raven_mcur ← split_path__loop0_measure node_starts node_ends break_before out_segs k count seg_nstart i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← split_path__loop0_body node_starts node_ends break_before out_segs k count seg_nstart i
    out_segs := raven_tb.2.2.1
    count := raven_tb.2.2.2.1
    seg_nstart := raven_tb.2.2.2.2.1
    i := raven_tb.2.2.2.2.2
    let raven_mr := split_path__loop0_measure node_starts node_ends break_before out_segs k count seg_nstart i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : split_path__loop0_m node_starts node_ends break_before out_segs k count seg_nstart i < raven_mc then
      split_path__loop0 node_starts node_ends break_before out_segs k count seg_nstart i
    else
      if (decide (i < k)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, out_segs, count, seg_nstart, i)
termination_by split_path__loop0_m node_starts node_ends break_before out_segs k count seg_nstart i
decreasing_by all_goals exact h

-- segs.odin:53:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site segs.odin:54:7: Len_In_Range (u32)
-- fault site segs.odin:58:5: Len_In_Range (u32)
-- fault site segs.odin:58:33: Len_In_Range (u32)
-- fault site segs.odin:58:64: Len_In_Range (u32)
-- fault site segs.odin:65:18: No_Overflow (u32)
-- fault site segs.odin:66:6: Index_In_Bounds (bool)
-- fault site segs.odin:68:18: Index_In_Bounds (u16)
-- fault site segs.odin:69:18: Index_In_Bounds (u16)
-- fault site segs.odin:69:28: No_Overflow (u32)
-- fault site segs.odin:73:4: No_Overflow (u32)
-- fault site segs.odin:76:3: No_Overflow (u32)
-- fault site segs.odin:79:16: Index_In_Bounds (u16)
-- fault site segs.odin:80:16: Index_In_Bounds (u16)
-- fault site segs.odin:80:26: No_Overflow (u32)
-- fault site segs.odin:84:2: No_Overflow (u32)
-- fault site segs.odin:67:4: Index_In_Bounds (u32)
-- fault site segs.odin:78:2: Index_In_Bounds (u32)
def split_path (node_starts : (Array UInt16)) (node_ends : (Array UInt16)) (break_before : (Array Bool)) (out_segs : (Array Segment)) : Except RavenFault (UInt32 × (Array Segment)) := do
  let mut out_segs := out_segs
  let mut k : UInt32 ← (raven_len_u32 node_starts.size)
  if (decide (k = (0 : UInt32))) then
    return ((0 : UInt32), out_segs)
  let t6 ← (do let x5 ← (do let x3 ← (do let x1 ← (raven_len_u32 node_ends.size); pure (decide (x1 ≠ k))); (if x3 then pure true else (do let x2 ← (raven_len_u32 break_before.size); pure (decide (x2 ≠ k))))); (if x5 then pure true else (do let x4 ← (raven_len_u32 out_segs.size); pure (decide (x4 < k)))))
  if t6 then
    return ((0 : UInt32), out_segs)
  let mut count : UInt32 := (0 : UInt32)
  let mut seg_nstart : UInt32 := (0 : UInt32)
  let mut i : UInt32 := (1 : UInt32)
  let t17 ← split_path__loop0 node_starts node_ends break_before out_segs k count seg_nstart i
  out_segs := t17.2.1
  count := t17.2.2.1
  seg_nstart := t17.2.2.2.1
  i := t17.2.2.2.2
  let t18 := (count.toNat : Int)
  let t19 ← raven_aget out_segs t18
  let t24 ← (do let x22 ← (raven_aget node_starts (seg_nstart.toNat : Int)); let x23 ← (do let x21 ← (do let x20 ← (raven_sub_u32 k (1 : UInt32)); pure (x20.toNat : Int)); (raven_aget node_ends x21)); pure ({ start := x22, u_end := x23, node_start := (raven_ofint_u16 (seg_nstart.toNat : Int)), node_end := (raven_ofint_u16 (k.toNat : Int)) } : Segment))
  out_segs := (← raven_aset out_segs t18 t24)
  let t25 ← (raven_add_u32 count (1 : UInt32))
  count := t25
  return (count, out_segs)
-- proof obligation: a call of split_path does not fault
def split_path_no_fault (node_starts : (Array UInt16)) (node_ends : (Array UInt16)) (break_before : (Array Bool)) (out_segs : (Array Segment)) : Prop := (_root_.Segs.split_path node_starts node_ends break_before out_segs).toBool = true

def keep_surface__loop0_measure (prev_segs : (Array Segment)) (prev_count : UInt32) (target : Segment) (j : UInt32) : Except RavenFault Int := pure ((prev_count.toNat : Int) - (j.toNat : Int))
def keep_surface__loop0_m (prev_segs : (Array Segment)) (prev_count : UInt32) (target : Segment) (j : UInt32) : Nat := match keep_surface__loop0_measure prev_segs prev_count target j with | .ok v => v.toNat | .error _ => 0

def keep_surface__loop0_body (prev_segs : (Array Segment)) (prev_count : UInt32) (target : Segment) (j : UInt32) : Except RavenFault (Nat × (Option Keep_Result) × UInt32) := do
  let mut j := j
  let t12 ← (do let x11 ← (do let x8 ← (do let x7 ← (raven_aget prev_segs (j.toNat : Int)); pure x7.start); pure (decide (x8 = target.start))); (if x11 then (do let x10 ← (do let x9 ← (raven_aget prev_segs (j.toNat : Int)); pure x9.u_end); pure (decide (x10 = target.u_end))) else pure false))
  if t12 then
    return (2, (some ({ prev_idx := j, keep := true } : Keep_Result)), j)
  let t13 ← (raven_add_u32 j (1 : UInt32))
  j := t13
  return (0, none, j)

def keep_surface__loop0 (prev_segs : (Array Segment)) (prev_count : UInt32) (target : Segment) (j : UInt32) : Except RavenFault ((Option Keep_Result) × UInt32) :=
  let raven_mc : Nat := keep_surface__loop0_m prev_segs prev_count target j
  do
    let mut j := j
    if !(decide (j < prev_count)) then
      return (none, j)
    let raven_mcur ← keep_surface__loop0_measure prev_segs prev_count target j
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← keep_surface__loop0_body prev_segs prev_count target j
    j := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, j)
    let raven_mr := keep_surface__loop0_measure prev_segs prev_count target j
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : keep_surface__loop0_m prev_segs prev_count target j < raven_mc then
      keep_surface__loop0 prev_segs prev_count target j
    else
      if (decide (j < prev_count)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, j)
termination_by keep_surface__loop0_m prev_segs prev_count target j
decreasing_by all_goals exact h

-- segs.odin:91:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site segs.odin:92:34: No_Overflow (u32)
-- fault site segs.odin:95:16: Len_In_Range (u32)
-- fault site segs.odin:95:51: Len_In_Range (u32)
-- fault site segs.odin:98:12: Index_In_Bounds (Segment)
-- fault site segs.odin:101:18: No_Overflow (u32)
-- fault site segs.odin:102:6: Index_In_Bounds (Segment)
-- fault site segs.odin:102:44: Index_In_Bounds (Segment)
-- fault site segs.odin:105:3: No_Overflow (u32)
def keep_surface (new_segs : (Array Segment)) (new_count : UInt32) (prev_segs : (Array Segment)) (prev_count : UInt32) (seg_idx : UInt32) : Except RavenFault Keep_Result := do
  let t2 ← (if (decide (new_count ≤ (1 : UInt32))) then pure true else (do let x1 ← (raven_sub_u32 new_count (1 : UInt32)); pure (decide (seg_idx ≥ x1))))
  if t2 then
    return ({ prev_idx := (0 : UInt32), keep := false } : Keep_Result)
  let t6 ← (do let x5 ← (do let x3 ← (raven_len_u32 new_segs.size); pure (decide (seg_idx ≥ x3))); (if x5 then pure true else (do let x4 ← (raven_len_u32 prev_segs.size); pure (decide (prev_count > x4)))))
  if t6 then
    return ({ prev_idx := (0 : UInt32), keep := false } : Keep_Result)
  let mut target : Segment ← (raven_aget new_segs (seg_idx.toNat : Int))
  let mut j : UInt32 := (0 : UInt32)
  let t14 ← keep_surface__loop0 prev_segs prev_count target j
  j := t14.2
  if let some raven_r := t14.1 then
    return raven_r
  return ({ prev_idx := (0 : UInt32), keep := false } : Keep_Result)
-- proof obligation: a call of keep_surface does not fault
def keep_surface_no_fault (new_segs : (Array Segment)) (new_count : UInt32) (prev_segs : (Array Segment)) (prev_count : UInt32) (seg_idx : UInt32) : Prop := (_root_.Segs.keep_surface new_segs new_count prev_segs prev_count seg_idx).toBool = true

-- segs.odin:113:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def can_settle_reading (reading_len : UInt16) : Except RavenFault Bool := do
  return (decide (reading_len > (24 : UInt16)))
-- proof obligation: a call of can_settle_reading does not fault
def can_settle_reading_no_fault (reading_len : UInt16) : Prop := (_root_.Segs.can_settle_reading reading_len).toBool = true

def settle__loop0_measure (segs : (Array Segment)) (seg_count : UInt32) (reading_len : UInt16) (unchanged_mask : UInt64) (model_covered_mask : UInt64) (wait_for_model_mask : UInt64) (model_off : Bool) (settled : UInt16) (i : UInt32) : Except RavenFault Int := pure ((seg_count.toNat : Int) - (i.toNat : Int))
def settle__loop0_m (segs : (Array Segment)) (seg_count : UInt32) (reading_len : UInt16) (unchanged_mask : UInt64) (model_covered_mask : UInt64) (wait_for_model_mask : UInt64) (model_off : Bool) (settled : UInt16) (i : UInt32) : Nat := match settle__loop0_measure segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off settled i with | .ok v => v.toNat | .error _ => 0

def settle__loop0_body (segs : (Array Segment)) (seg_count : UInt32) (reading_len : UInt16) (unchanged_mask : UInt64) (model_covered_mask : UInt64) (wait_for_model_mask : UInt64) (model_off : Bool) (settled : UInt16) (i : UInt32) : Except RavenFault (Nat × (Option UInt16) × UInt16 × UInt32) := do
  let mut settled := settled
  let mut i := i
  let mut seg : Segment ← (raven_aget segs (i.toNat : Int))
  if (decide (seg.u_end ≤ settled)) then
    let t6 ← (raven_add_u32 i (1 : UInt32))
    i := t6
    return (0, none, settled, i)
  if ((decide (seg.start > settled)) || (decide (seg.u_end > reading_len))) then
    return (1, none, settled, i)
  let mut tail : UInt16 ← (raven_sub_u16 reading_len seg.u_end)
  let mut bit : UInt64 ← (raven_shl_u64 (1 : UInt64) (i.toNat : Int))
  let mut unchanged : Bool := (decide ((unchanged_mask &&& bit) ≠ (0 : UInt64)))
  let mut covered : Bool := (decide ((model_covered_mask &&& bit) ≠ (0 : UInt64)))
  if (((decide (tail ≥ (4 : UInt16))) && unchanged) && ((covered || model_off) || ((decide ((wait_for_model_mask &&& bit) = (0 : UInt64))) && (decide (tail ≥ (8 : UInt16)))))) then
    settled := seg.u_end
    let t7 ← (raven_add_u32 i (1 : UInt32))
    i := t7
  else
    return (1, none, settled, i)
  return (0, none, settled, i)

def settle__loop0 (segs : (Array Segment)) (seg_count : UInt32) (reading_len : UInt16) (unchanged_mask : UInt64) (model_covered_mask : UInt64) (wait_for_model_mask : UInt64) (model_off : Bool) (settled : UInt16) (i : UInt32) : Except RavenFault ((Option UInt16) × UInt16 × UInt32) :=
  let raven_mc : Nat := settle__loop0_m segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off settled i
  do
    let mut settled := settled
    let mut i := i
    if !(decide (i < seg_count)) then
      return (none, settled, i)
    let raven_mcur ← settle__loop0_measure segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off settled i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← settle__loop0_body segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off settled i
    settled := raven_tb.2.2.1
    i := raven_tb.2.2.2
    if raven_tb.1 == 1 then
      return (none, settled, i)
    let raven_mr := settle__loop0_measure segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off settled i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : settle__loop0_m segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off settled i < raven_mc then
      settle__loop0 segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off settled i
    else
      if (decide (i < seg_count)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, settled, i)
termination_by settle__loop0_m segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off settled i
decreasing_by all_goals exact h

-- segs.odin:123:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site segs.odin:133:53: Len_In_Range (u32)
-- fault site segs.odin:139:18: No_Overflow (u32)
-- fault site segs.odin:140:10: Index_In_Bounds (Segment)
-- fault site segs.odin:142:4: No_Overflow (u32)
-- fault site segs.odin:148:11: No_Overflow (u16)
-- fault site segs.odin:149:10: Shift_In_Range (u64)
-- fault site segs.odin:155:4: No_Overflow (u32)
def settle (segs : (Array Segment)) (seg_count : UInt32) (reading_len : UInt16) (prev_settled : UInt16) (unchanged_mask : UInt64) (model_covered_mask : UInt64) (wait_for_model_mask : UInt64) (model_off : Bool) : Except RavenFault UInt16 := do
  let t5 ← (do let x4 ← (do let x3 ← (do let x1 ← (_root_.Segs.can_settle_reading reading_len); pure (!x1)); (if x3 then pure true else (do let x2 ← (raven_len_u32 segs.size); pure (decide (seg_count > x2))))); pure (x4 || (decide (seg_count > (64 : UInt32)))))
  if t5 then
    return prev_settled
  let mut settled : UInt16 := prev_settled
  let mut i : UInt32 := (0 : UInt32)
  let t8 ← settle__loop0 segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off settled i
  settled := t8.2.1
  i := t8.2.2
  return settled
-- proof obligation: a call of settle does not fault
def settle_no_fault (segs : (Array Segment)) (seg_count : UInt32) (reading_len : UInt16) (prev_settled : UInt16) (unchanged_mask : UInt64) (model_covered_mask : UInt64) (wait_for_model_mask : UInt64) (model_off : Bool) : Prop := (_root_.Segs.settle segs seg_count reading_len prev_settled unchanged_mask model_covered_mask wait_for_model_mask model_off).toBool = true

def commit_boundary__loop0_measure (segs : (Array Segment)) (seg_count : UInt32) (settled : UInt16) (cutoff : UInt16) (best : UInt16) (i : UInt32) : Except RavenFault Int := pure ((seg_count.toNat : Int) - (i.toNat : Int))
def commit_boundary__loop0_m (segs : (Array Segment)) (seg_count : UInt32) (settled : UInt16) (cutoff : UInt16) (best : UInt16) (i : UInt32) : Nat := match commit_boundary__loop0_measure segs seg_count settled cutoff best i with | .ok v => v.toNat | .error _ => 0

def commit_boundary__loop0_body (segs : (Array Segment)) (seg_count : UInt32) (settled : UInt16) (cutoff : UInt16) (best : UInt16) (i : UInt32) : Except RavenFault (Nat × (Option UInt16) × UInt16 × UInt32) := do
  let mut best := best
  let mut i := i
  let mut u_end : UInt16 ← (do let x4 ← (raven_aget segs (i.toNat : Int)); pure x4.u_end)
  if (((decide (u_end ≤ settled)) && (decide (u_end ≤ cutoff))) && (decide (u_end > best))) then
    best := u_end
  let t5 ← (raven_add_u32 i (1 : UInt32))
  i := t5
  return (0, none, best, i)

def commit_boundary__loop0 (segs : (Array Segment)) (seg_count : UInt32) (settled : UInt16) (cutoff : UInt16) (best : UInt16) (i : UInt32) : Except RavenFault ((Option UInt16) × UInt16 × UInt32) :=
  let raven_mc : Nat := commit_boundary__loop0_m segs seg_count settled cutoff best i
  do
    let mut best := best
    let mut i := i
    if !(decide (i < seg_count)) then
      return (none, best, i)
    let raven_mcur ← commit_boundary__loop0_measure segs seg_count settled cutoff best i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← commit_boundary__loop0_body segs seg_count settled cutoff best i
    best := raven_tb.2.2.1
    i := raven_tb.2.2.2
    let raven_mr := commit_boundary__loop0_measure segs seg_count settled cutoff best i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : commit_boundary__loop0_m segs seg_count settled cutoff best i < raven_mc then
      commit_boundary__loop0 segs seg_count settled cutoff best i
    else
      if (decide (i < seg_count)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, best, i)
termination_by commit_boundary__loop0_m segs seg_count settled cutoff best i
decreasing_by all_goals exact h

-- segs.odin:167:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site segs.odin:168:35: Len_In_Range (u32)
-- fault site segs.odin:171:12: No_Overflow (u16)
-- fault site segs.odin:175:18: No_Overflow (u32)
-- fault site segs.odin:176:10: Index_In_Bounds (Segment)
-- fault site segs.odin:180:3: No_Overflow (u32)
-- fault site segs.odin:185:32: Index_In_Bounds (Segment)
-- fault site segs.odin:186:10: Index_In_Bounds (Segment)
def commit_boundary (segs : (Array Segment)) (seg_count : UInt32) (reading_len : UInt16) (settled : UInt16) : Except RavenFault UInt16 := do
  let t3 ← (do let x2 ← (if (decide (seg_count = (0 : UInt32))) then pure true else (do let x1 ← (raven_len_u32 segs.size); pure (decide (seg_count > x1)))); pure (x2 || (decide (reading_len ≤ (40 : UInt16)))))
  if t3 then
    return (0 : UInt16)
  let mut cutoff : UInt16 ← (raven_sub_u16 reading_len (24 : UInt16))
  let mut best : UInt16 := (0 : UInt16)
  let mut i : UInt32 := (0 : UInt32)
  let t6 ← commit_boundary__loop0 segs seg_count settled cutoff best i
  best := t6.2.1
  i := t6.2.2
  if (decide (best > (0 : UInt16))) then
    return best
  let t9 ← (if (decide (reading_len ≥ (48 : UInt16))) then (do let x8 ← (do let x7 ← (raven_aget segs ((0 : UInt32).toNat : Int)); pure x7.u_end); pure (decide (x8 ≤ reading_len))) else pure false)
  if t9 then
    let t11 ← (do let x10 ← (raven_aget segs ((0 : UInt32).toNat : Int)); pure x10.u_end)
    return t11
  return (0 : UInt16)
-- proof obligation: a call of commit_boundary does not fault
def commit_boundary_no_fault (segs : (Array Segment)) (seg_count : UInt32) (reading_len : UInt16) (settled : UInt16) : Prop := (_root_.Segs.commit_boundary segs seg_count reading_len settled).toBool = true

-- segs.odin:193:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site segs.odin:194:17: Len_In_Range (u32)
-- fault site segs.odin:197:9: Index_In_Bounds (Segment)
-- fault site segs.odin:198:12: No_Overflow (i32)
def resize (segs : (Array Segment)) (seg_count : UInt32) (seg_idx : UInt32) (delta : Int16) (reading_len : UInt16) : Except RavenFault Resize_Result := do
  let t3 ← (do let x2 ← (do let x1 ← (raven_len_u32 segs.size); pure (decide (seg_count > x1))); pure (x2 || (decide (seg_idx ≥ seg_count))))
  if t3 then
    return ({ start := (0 : UInt16), new_end := (0 : UInt16), ok := false } : Resize_Result)
  let mut seg : Segment ← (raven_aget segs (seg_idx.toNat : Int))
  let mut target : Int32 ← (raven_add_i32 (raven_ofint_i32 (seg.u_end.toNat : Int)) (raven_ofint_i32 delta.toInt))
  if ((decide (target ≤ (raven_ofint_i32 (seg.start.toNat : Int)))) || (decide (target > (raven_ofint_i32 (reading_len.toNat : Int))))) then
    return ({ start := seg.start, new_end := seg.u_end, ok := false } : Resize_Result)
  return ({ start := seg.start, new_end := (raven_ofint_u16 target.toInt), ok := true } : Resize_Result)
-- proof obligation: a call of resize does not fault
def resize_no_fault (segs : (Array Segment)) (seg_count : UInt32) (seg_idx : UInt32) (delta : Int16) (reading_len : UInt16) : Prop := (_root_.Segs.resize segs seg_count seg_idx delta reading_len).toBool = true

-- segs.odin:208:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def is_protected_codepoint (r : UInt32) : Except RavenFault Bool := do
  return ((decide (r ≥ (33 : UInt32))) && (decide (r ≤ (126 : UInt32))))
-- proof obligation: a call of is_protected_codepoint does not fault
def is_protected_codepoint_no_fault (r : UInt32) : Prop := (_root_.Segs.is_protected_codepoint r).toBool = true

-- segs.odin:215:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def is_sentence_end_codepoint (r : UInt32) : Except RavenFault Bool := do
  return ((((((((decide (r = (12290 : UInt32))) || (decide (r = (65377 : UInt32)))) || (decide (r = (65281 : UInt32)))) || (decide (r = (65311 : UInt32)))) || (decide (r = (33 : UInt32)))) || (decide (r = (63 : UInt32)))) || (decide (r = (10 : UInt32)))) || (decide (r = (13 : UInt32))))
-- proof obligation: a call of is_sentence_end_codepoint does not fault
def is_sentence_end_codepoint_no_fault (r : UInt32) : Prop := (_root_.Segs.is_sentence_end_codepoint r).toBool = true

-- segs.odin:223:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def is_closing_quote_codepoint (r : UInt32) : Except RavenFault Bool := do
  return ((((((((((decide (r = (12301 : UInt32))) || (decide (r = (12303 : UInt32)))) || (decide (r = (65289 : UInt32)))) || (decide (r = (12305 : UInt32)))) || (decide (r = (12297 : UInt32)))) || (decide (r = (12299 : UInt32)))) || (decide (r = (12309 : UInt32)))) || (decide (r = (65373 : UInt32)))) || (decide (r = (8221 : UInt32)))) || (decide (r = (8217 : UInt32))))
-- proof obligation: a call of is_closing_quote_codepoint does not fault
def is_closing_quote_codepoint_no_fault (r : UInt32) : Prop := (_root_.Segs.is_closing_quote_codepoint r).toBool = true

-- segs.odin:232:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def is_clause_punct_codepoint (r : UInt32) : Except RavenFault Bool := do
  return (((((((((decide (r = (12289 : UInt32))) || (decide (r = (65380 : UInt32)))) || (decide (r = (65292 : UInt32)))) || (decide (r = (65307 : UInt32)))) || (decide (r = (65306 : UInt32)))) || (decide (r = (12288 : UInt32)))) || (decide (r = (32 : UInt32)))) || (decide (r = (44 : UInt32)))) || (decide (r = (59 : UInt32))))
-- proof obligation: a call of is_clause_punct_codepoint does not fault
def is_clause_punct_codepoint_no_fault (r : UInt32) : Prop := (_root_.Segs.is_clause_punct_codepoint r).toBool = true

-- segs.odin:240:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site segs.odin:241:7: Len_In_Range (u32)
-- fault site segs.odin:245:34: Index_In_Bounds (u32)
-- fault site segs.odin:245:40: No_Overflow (u32)
-- fault site segs.odin:245:76: Index_In_Bounds (u32)
def is_safe_chunk_cut (runes : (Array UInt32)) (cut : UInt32) : Except RavenFault Bool := do
  let mut n : UInt32 ← (raven_len_u32 runes.size)
  if ((decide (cut = (0 : UInt32))) || (decide (cut ≥ n))) then
    return false
  let t7 ← (do let x6 ← (do let x5 ← (do let x3 ← (do let x2 ← (do let x1 ← (raven_sub_u32 cut (1 : UInt32)); pure (x1.toNat : Int)); (raven_aget runes x2)); (_root_.Segs.is_protected_codepoint x3)); (if x5 then (do let x4 ← (raven_aget runes (cut.toNat : Int)); (_root_.Segs.is_protected_codepoint x4)) else pure false)); pure (!x6))
  return t7
-- proof obligation: a call of is_safe_chunk_cut does not fault
def is_safe_chunk_cut_no_fault (runes : (Array UInt32)) (cut : UInt32) : Prop := (_root_.Segs.is_safe_chunk_cut runes cut).toBool = true

def find_punctuation_cut__loop0_measure (runes : (Array UInt32)) (pos : UInt32) (max_end : UInt32) (rem1 : UInt32) : Except RavenFault Int := pure (rem1.toNat : Int)
def find_punctuation_cut__loop0_m (runes : (Array UInt32)) (pos : UInt32) (max_end : UInt32) (rem1 : UInt32) : Nat := match find_punctuation_cut__loop0_measure runes pos max_end rem1 with | .ok v => v.toNat | .error _ => 0

def find_punctuation_cut__loop1_measure (runes : (Array UInt32)) (max_end : UInt32) (c : UInt32) : Except RavenFault Int := pure ((max_end.toNat : Int) - (c.toNat : Int))
def find_punctuation_cut__loop1_m (runes : (Array UInt32)) (max_end : UInt32) (c : UInt32) : Nat := match find_punctuation_cut__loop1_measure runes max_end c with | .ok v => v.toNat | .error _ => 0

def find_punctuation_cut__loop1_body (runes : (Array UInt32)) (max_end : UInt32) (c : UInt32) : Except RavenFault (Nat × (Option Chunk_Cut) × UInt32) := do
  let mut c := c
  let t6 ← (raven_add_u32 c (1 : UInt32))
  c := t6
  return (0, none, c)

def find_punctuation_cut__loop1 (runes : (Array UInt32)) (max_end : UInt32) (c : UInt32) : Except RavenFault ((Option Chunk_Cut) × UInt32) :=
  let raven_mc : Nat := find_punctuation_cut__loop1_m runes max_end c
  do
    let mut c := c
    let t8 ← (if (decide (c < max_end)) then (do let x7 ← (raven_aget runes (c.toNat : Int)); (_root_.Segs.is_closing_quote_codepoint x7)) else pure false)
    if !t8 then
      return (none, c)
    let raven_mcur ← find_punctuation_cut__loop1_measure runes max_end c
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← find_punctuation_cut__loop1_body runes max_end c
    c := raven_tb.2.2
    let raven_mr := find_punctuation_cut__loop1_measure runes max_end c
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : find_punctuation_cut__loop1_m runes max_end c < raven_mc then
      find_punctuation_cut__loop1 runes max_end c
    else
      let t10 ← (if (decide (c < max_end)) then (do let x9 ← (raven_aget runes (c.toNat : Int)); (_root_.Segs.is_closing_quote_codepoint x9)) else pure false)
      if t10 then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, c)
termination_by find_punctuation_cut__loop1_m runes max_end c
decreasing_by all_goals exact h

def find_punctuation_cut__loop0_body (runes : (Array UInt32)) (pos : UInt32) (max_end : UInt32) (rem1 : UInt32) : Except RavenFault (Nat × (Option Chunk_Cut) × UInt32) := do
  let mut rem1 := rem1
  let mut i : UInt32 ← (do let x3 ← (raven_add_u32 pos rem1); (raven_sub_u32 x3 (1 : UInt32)))
  let t5 ← (do let x4 ← (raven_aget runes (i.toNat : Int)); (_root_.Segs.is_sentence_end_codepoint x4))
  if t5 then
    let mut c : UInt32 ← (raven_add_u32 i (1 : UInt32))
    let t11 ← find_punctuation_cut__loop1 runes max_end c
    c := t11.2
    let t12 ← (_root_.Segs.is_safe_chunk_cut runes c)
    if t12 then
      return (2, (some ({ cut := c, found := true } : Chunk_Cut)), rem1)
  let t13 ← (raven_sub_u32 rem1 (1 : UInt32))
  rem1 := t13
  return (0, none, rem1)

def find_punctuation_cut__loop0 (runes : (Array UInt32)) (pos : UInt32) (max_end : UInt32) (rem1 : UInt32) : Except RavenFault ((Option Chunk_Cut) × UInt32) :=
  let raven_mc : Nat := find_punctuation_cut__loop0_m runes pos max_end rem1
  do
    let mut rem1 := rem1
    if !(decide (rem1 > (0 : UInt32))) then
      return (none, rem1)
    let raven_mcur ← find_punctuation_cut__loop0_measure runes pos max_end rem1
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← find_punctuation_cut__loop0_body runes pos max_end rem1
    rem1 := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, rem1)
    let raven_mr := find_punctuation_cut__loop0_measure runes pos max_end rem1
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : find_punctuation_cut__loop0_m runes pos max_end rem1 < raven_mc then
      find_punctuation_cut__loop0 runes pos max_end rem1
    else
      if (decide (rem1 > (0 : UInt32))) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, rem1)
termination_by find_punctuation_cut__loop0_m runes pos max_end rem1
decreasing_by all_goals exact h

def find_punctuation_cut__loop2_measure (runes : (Array UInt32)) (pos : UInt32) (rem2 : UInt32) : Except RavenFault Int := pure (rem2.toNat : Int)
def find_punctuation_cut__loop2_m (runes : (Array UInt32)) (pos : UInt32) (rem2 : UInt32) : Nat := match find_punctuation_cut__loop2_measure runes pos rem2 with | .ok v => v.toNat | .error _ => 0

def find_punctuation_cut__loop2_body (runes : (Array UInt32)) (pos : UInt32) (rem2 : UInt32) : Except RavenFault (Nat × (Option Chunk_Cut) × UInt32) := do
  let mut rem2 := rem2
  let mut i_9 : UInt32 ← (do let x15 ← (raven_add_u32 pos rem2); (raven_sub_u32 x15 (1 : UInt32)))
  let t17 ← (do let x16 ← (raven_aget runes (i_9.toNat : Int)); (_root_.Segs.is_clause_punct_codepoint x16))
  if t17 then
    let mut c_10 : UInt32 ← (raven_add_u32 i_9 (1 : UInt32))
    let t18 ← (_root_.Segs.is_safe_chunk_cut runes c_10)
    if t18 then
      return (2, (some ({ cut := c_10, found := true } : Chunk_Cut)), rem2)
  let t19 ← (raven_sub_u32 rem2 (1 : UInt32))
  rem2 := t19
  return (0, none, rem2)

def find_punctuation_cut__loop2 (runes : (Array UInt32)) (pos : UInt32) (rem2 : UInt32) : Except RavenFault ((Option Chunk_Cut) × UInt32) :=
  let raven_mc : Nat := find_punctuation_cut__loop2_m runes pos rem2
  do
    let mut rem2 := rem2
    if !(decide (rem2 > (0 : UInt32))) then
      return (none, rem2)
    let raven_mcur ← find_punctuation_cut__loop2_measure runes pos rem2
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← find_punctuation_cut__loop2_body runes pos rem2
    rem2 := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, rem2)
    let raven_mr := find_punctuation_cut__loop2_measure runes pos rem2
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : find_punctuation_cut__loop2_m runes pos rem2 < raven_mc then
      find_punctuation_cut__loop2 runes pos rem2
    else
      if (decide (rem2 > (0 : UInt32))) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, rem2)
termination_by find_punctuation_cut__loop2_m runes pos rem2
decreasing_by all_goals exact h

-- segs.odin:253:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site segs.odin:254:7: Len_In_Range (u32)
-- fault site segs.odin:255:33: No_Overflow (u32)
-- fault site segs.odin:258:13: No_Overflow (u32)
-- fault site segs.odin:264:8: No_Overflow (u32)
-- fault site segs.odin:264:8: No_Overflow (u32)
-- fault site segs.odin:265:32: Index_In_Bounds (u32)
-- fault site segs.odin:266:9: No_Overflow (u32)
-- fault site segs.odin:267:50: Index_In_Bounds (u32)
-- fault site segs.odin:268:20: No_Overflow (u32)
-- fault site segs.odin:269:5: No_Overflow (u32)
-- fault site segs.odin:275:3: No_Overflow (u32)
-- fault site segs.odin:282:8: No_Overflow (u32)
-- fault site segs.odin:282:8: No_Overflow (u32)
-- fault site segs.odin:283:32: Index_In_Bounds (u32)
-- fault site segs.odin:284:9: No_Overflow (u32)
-- fault site segs.odin:289:3: No_Overflow (u32)
def find_punctuation_cut (runes : (Array UInt32)) (pos : UInt32) (max_len : UInt32) : Except RavenFault Chunk_Cut := do
  let mut n : UInt32 ← (raven_len_u32 runes.size)
  let t2 ← (if ((decide (max_len = (0 : UInt32))) || (decide (pos ≥ n))) then pure true else (do let x1 ← (raven_sub_u32 n pos); pure (decide (x1 ≤ max_len))))
  if t2 then
    return ({ cut := (0 : UInt32), found := false } : Chunk_Cut)
  let mut max_end : UInt32 ← (raven_add_u32 pos max_len)
  let mut rem1 : UInt32 := max_len
  let t14 ← find_punctuation_cut__loop0 runes pos max_end rem1
  rem1 := t14.2
  if let some raven_r := t14.1 then
    return raven_r
  let mut rem2 : UInt32 := max_len
  let t20 ← find_punctuation_cut__loop2 runes pos rem2
  rem2 := t20.2
  if let some raven_r := t20.1 then
    return raven_r
  return ({ cut := (0 : UInt32), found := false } : Chunk_Cut)
-- proof obligation: a call of find_punctuation_cut does not fault
def find_punctuation_cut_no_fault (runes : (Array UInt32)) (pos : UInt32) (max_len : UInt32) : Prop := (_root_.Segs.find_punctuation_cut runes pos max_len).toBool = true

def choose_segment_cut__loop0_measure (runes : (Array UInt32)) (pos : UInt32) (seg_ends : (Array UInt16)) (safe_limit : UInt32) (n_segs : UInt32) (best1 : UInt32) (j1 : UInt32) : Except RavenFault Int := pure ((n_segs.toNat : Int) - (j1.toNat : Int))
def choose_segment_cut__loop0_m (runes : (Array UInt32)) (pos : UInt32) (seg_ends : (Array UInt16)) (safe_limit : UInt32) (n_segs : UInt32) (best1 : UInt32) (j1 : UInt32) : Nat := match choose_segment_cut__loop0_measure runes pos seg_ends safe_limit n_segs best1 j1 with | .ok v => v.toNat | .error _ => 0

def choose_segment_cut__loop0_body (runes : (Array UInt32)) (pos : UInt32) (seg_ends : (Array UInt16)) (safe_limit : UInt32) (n_segs : UInt32) (best1 : UInt32) (j1 : UInt32) : Except RavenFault (Nat × (Option UInt32) × UInt32 × UInt32) := do
  let mut best1 := best1
  let mut j1 := j1
  let mut ei : UInt32 ← (do let x4 ← (raven_aget seg_ends (j1.toNat : Int)); pure (raven_ofint_u32 (x4.toNat : Int)))
  let t6 ← (if ((decide (ei > best1)) && (decide (ei ≤ safe_limit))) then (do let x5 ← (raven_add_u32 pos ei); (_root_.Segs.is_safe_chunk_cut runes x5)) else pure false)
  if t6 then
    best1 := ei
  let t7 ← (raven_add_u32 j1 (1 : UInt32))
  j1 := t7
  return (0, none, best1, j1)

def choose_segment_cut__loop0 (runes : (Array UInt32)) (pos : UInt32) (seg_ends : (Array UInt16)) (safe_limit : UInt32) (n_segs : UInt32) (best1 : UInt32) (j1 : UInt32) : Except RavenFault ((Option UInt32) × UInt32 × UInt32) :=
  let raven_mc : Nat := choose_segment_cut__loop0_m runes pos seg_ends safe_limit n_segs best1 j1
  do
    let mut best1 := best1
    let mut j1 := j1
    if !(decide (j1 < n_segs)) then
      return (none, best1, j1)
    let raven_mcur ← choose_segment_cut__loop0_measure runes pos seg_ends safe_limit n_segs best1 j1
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← choose_segment_cut__loop0_body runes pos seg_ends safe_limit n_segs best1 j1
    best1 := raven_tb.2.2.1
    j1 := raven_tb.2.2.2
    let raven_mr := choose_segment_cut__loop0_measure runes pos seg_ends safe_limit n_segs best1 j1
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : choose_segment_cut__loop0_m runes pos seg_ends safe_limit n_segs best1 j1 < raven_mc then
      choose_segment_cut__loop0 runes pos seg_ends safe_limit n_segs best1 j1
    else
      if (decide (j1 < n_segs)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, best1, j1)
termination_by choose_segment_cut__loop0_m runes pos seg_ends safe_limit n_segs best1 j1
decreasing_by all_goals exact h

def choose_segment_cut__loop1_measure (runes : (Array UInt32)) (pos : UInt32) (max_len : UInt32) (seg_ends : (Array UInt16)) (n_segs : UInt32) (best2 : UInt32) (j2 : UInt32) : Except RavenFault Int := pure ((n_segs.toNat : Int) - (j2.toNat : Int))
def choose_segment_cut__loop1_m (runes : (Array UInt32)) (pos : UInt32) (max_len : UInt32) (seg_ends : (Array UInt16)) (n_segs : UInt32) (best2 : UInt32) (j2 : UInt32) : Nat := match choose_segment_cut__loop1_measure runes pos max_len seg_ends n_segs best2 j2 with | .ok v => v.toNat | .error _ => 0

def choose_segment_cut__loop1_body (runes : (Array UInt32)) (pos : UInt32) (max_len : UInt32) (seg_ends : (Array UInt16)) (n_segs : UInt32) (best2 : UInt32) (j2 : UInt32) : Except RavenFault (Nat × (Option UInt32) × UInt32 × UInt32) := do
  let mut best2 := best2
  let mut j2 := j2
  let mut ei_14 : UInt32 ← (do let x10 ← (raven_aget seg_ends (j2.toNat : Int)); pure (raven_ofint_u32 (x10.toNat : Int)))
  let t12 ← (if ((decide (ei_14 > best2)) && (decide (ei_14 < max_len))) then (do let x11 ← (raven_add_u32 pos ei_14); (_root_.Segs.is_safe_chunk_cut runes x11)) else pure false)
  if t12 then
    best2 := ei_14
  let t13 ← (raven_add_u32 j2 (1 : UInt32))
  j2 := t13
  return (0, none, best2, j2)

def choose_segment_cut__loop1 (runes : (Array UInt32)) (pos : UInt32) (max_len : UInt32) (seg_ends : (Array UInt16)) (n_segs : UInt32) (best2 : UInt32) (j2 : UInt32) : Except RavenFault ((Option UInt32) × UInt32 × UInt32) :=
  let raven_mc : Nat := choose_segment_cut__loop1_m runes pos max_len seg_ends n_segs best2 j2
  do
    let mut best2 := best2
    let mut j2 := j2
    if !(decide (j2 < n_segs)) then
      return (none, best2, j2)
    let raven_mcur ← choose_segment_cut__loop1_measure runes pos max_len seg_ends n_segs best2 j2
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← choose_segment_cut__loop1_body runes pos max_len seg_ends n_segs best2 j2
    best2 := raven_tb.2.2.1
    j2 := raven_tb.2.2.2
    let raven_mr := choose_segment_cut__loop1_measure runes pos max_len seg_ends n_segs best2 j2
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : choose_segment_cut__loop1_m runes pos max_len seg_ends n_segs best2 j2 < raven_mc then
      choose_segment_cut__loop1 runes pos max_len seg_ends n_segs best2 j2
    else
      if (decide (j2 < n_segs)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, best2, j2)
termination_by choose_segment_cut__loop1_m runes pos max_len seg_ends n_segs best2 j2
decreasing_by all_goals exact h

def choose_segment_cut__loop2_measure (runes : (Array UInt32)) (pos : UInt32) (rem : UInt32) : Except RavenFault Int := pure (rem.toNat : Int)
def choose_segment_cut__loop2_m (runes : (Array UInt32)) (pos : UInt32) (rem : UInt32) : Nat := match choose_segment_cut__loop2_measure runes pos rem with | .ok v => v.toNat | .error _ => 0

def choose_segment_cut__loop2_body (runes : (Array UInt32)) (pos : UInt32) (rem : UInt32) : Except RavenFault (Nat × (Option UInt32) × UInt32) := do
  let mut rem := rem
  let mut c : UInt32 ← (raven_add_u32 pos rem)
  let t16 ← (_root_.Segs.is_safe_chunk_cut runes c)
  if t16 then
    return (2, (some c), rem)
  let t17 ← (raven_sub_u32 rem (1 : UInt32))
  rem := t17
  return (0, none, rem)

def choose_segment_cut__loop2 (runes : (Array UInt32)) (pos : UInt32) (rem : UInt32) : Except RavenFault ((Option UInt32) × UInt32) :=
  let raven_mc : Nat := choose_segment_cut__loop2_m runes pos rem
  do
    let mut rem := rem
    if !(decide (rem > (0 : UInt32))) then
      return (none, rem)
    let raven_mcur ← choose_segment_cut__loop2_measure runes pos rem
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← choose_segment_cut__loop2_body runes pos rem
    rem := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, rem)
    let raven_mr := choose_segment_cut__loop2_measure runes pos rem
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : choose_segment_cut__loop2_m runes pos rem < raven_mc then
      choose_segment_cut__loop2 runes pos rem
    else
      if (decide (rem > (0 : UInt32))) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, rem)
termination_by choose_segment_cut__loop2_m runes pos rem
decreasing_by all_goals exact h

-- segs.odin:301:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site segs.odin:302:7: Len_In_Range (u32)
-- fault site segs.odin:306:5: No_Overflow (u32)
-- fault site segs.odin:309:13: No_Overflow (u32)
-- fault site segs.odin:312:16: No_Overflow (u32)
-- fault site segs.odin:314:12: Len_In_Range (u32)
-- fault site segs.odin:320:18: No_Overflow (u32)
-- fault site segs.odin:321:13: Index_In_Bounds (u16)
-- fault site segs.odin:322:65: No_Overflow (u32)
-- fault site segs.odin:325:3: No_Overflow (u32)
-- fault site segs.odin:328:10: No_Overflow (u32)
-- fault site segs.odin:335:18: No_Overflow (u32)
-- fault site segs.odin:336:13: Index_In_Bounds (u16)
-- fault site segs.odin:337:61: No_Overflow (u32)
-- fault site segs.odin:340:3: No_Overflow (u32)
-- fault site segs.odin:343:10: No_Overflow (u32)
-- fault site segs.odin:350:8: No_Overflow (u32)
-- fault site segs.odin:354:3: No_Overflow (u32)
def choose_segment_cut (runes : (Array UInt32)) (pos : UInt32) (max_len : UInt32) (seg_ends : (Array UInt16)) (lookahead : UInt32) : Except RavenFault UInt32 := do
  let mut n : UInt32 ← (raven_len_u32 runes.size)
  if ((decide (max_len = (0 : UInt32))) || (decide (pos ≥ n))) then
    return pos
  let t2 ← (do let x1 ← (raven_sub_u32 n pos); pure (decide (x1 ≤ max_len)))
  if t2 then
    return n
  let mut max_end : UInt32 ← (raven_add_u32 pos max_len)
  let mut safe_limit : UInt32 := (1 : UInt32)
  if (decide (max_len > lookahead)) then
    let t3 ← (raven_sub_u32 max_len lookahead)
    safe_limit := t3
  let mut n_segs : UInt32 ← (raven_len_u32 seg_ends.size)
  let mut best1 : UInt32 := (0 : UInt32)
  let mut j1 : UInt32 := (0 : UInt32)
  let t8 ← choose_segment_cut__loop0 runes pos seg_ends safe_limit n_segs best1 j1
  best1 := t8.2.1
  j1 := t8.2.2
  if (decide (best1 > (0 : UInt32))) then
    let t9 ← (raven_add_u32 pos best1)
    return t9
  let mut best2 : UInt32 := (0 : UInt32)
  let mut j2 : UInt32 := (0 : UInt32)
  let t14 ← choose_segment_cut__loop1 runes pos max_len seg_ends n_segs best2 j2
  best2 := t14.2.1
  j2 := t14.2.2
  if (decide (best2 > (0 : UInt32))) then
    let t15 ← (raven_add_u32 pos best2)
    return t15
  let mut rem : UInt32 := max_len
  let t18 ← choose_segment_cut__loop2 runes pos rem
  rem := t18.2
  if let some raven_r := t18.1 then
    return raven_r
  return max_end
-- proof obligation: a call of choose_segment_cut does not fault
def choose_segment_cut_no_fault (runes : (Array UInt32)) (pos : UInt32) (max_len : UInt32) (seg_ends : (Array UInt16)) (lookahead : UInt32) : Prop := (_root_.Segs.choose_segment_cut runes pos max_len seg_ends lookahead).toBool = true

end Segs

-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: core/partition
-- source-file: partition.odin sha256=6ef80f7c776fe5f61714414acc3ec8342d8ae4a6e0344204830aa78a112aaedb
-- overflow-default: wrap
-- fragment: advanced
-- check-invariants: false
-- body-sha256: fcffd3b737e54a306df8eb643af2743646755947d7a9e51bb0c878d0877a9bc4
set_option linter.unusedVariables false
namespace Partition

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

def raven_len_u32 (n : Nat) : Except RavenFault UInt32 := if n ≤ 4294967295 then .ok (UInt32.ofNat n) else .error .Len_Overflow
def raven_ofint_u64 (i : Int) : UInt64 := UInt64.ofNat (i % 18446744073709551616).toNat
def raven_len_u64 (n : Nat) : Except RavenFault UInt64 := if n ≤ 18446744073709551615 then .ok (UInt64.ofNat n) else .error .Len_Overflow
def raven_aget {α : Type} (v : Array α) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB

-- partition.odin:4:1
structure Part where
  start : UInt16
  stop : UInt16
  deriving Repr, DecidableEq, Inhabited

-- partition.odin:7:1
def part_fits (cursor : UInt16) (start : UInt16) (stop : UInt16) (limit : UInt16) : Except RavenFault Bool := do
  return (((decide (start = cursor)) && (decide (start < stop))) && (decide (stop ≤ limit)))
-- proof obligation: a call of part_fits does not fault
def part_fits_no_fault (cursor : UInt16) (start : UInt16) (stop : UInt16) (limit : UInt16) : Prop := (_root_.Partition.part_fits cursor start stop limit).toBool = true

def complete__loop0_measure (parts : (Array Part)) (limit : UInt16) (cursor : UInt16) (i : UInt32) (_hi : UInt32) : Except RavenFault Int := pure ((_hi.toNat : Int) - (i.toNat : Int))
def complete__loop0_m (parts : (Array Part)) (limit : UInt16) (cursor : UInt16) (i : UInt32) (_hi : UInt32) : Nat := match complete__loop0_measure parts limit cursor i _hi with | .ok v => v.toNat | .error _ => 0

def complete__loop0_body (parts : (Array Part)) (limit : UInt16) (cursor : UInt16) (i : UInt32) (_hi : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt16 × UInt32) := do
  let mut cursor := cursor
  let mut i := i
  let mut part : Part ← (raven_aget parts (i.toNat : Int))
  let t4 ← (do let x3 ← (_root_.Partition.part_fits cursor part.start part.stop limit); pure (!x3))
  if t4 then
    return (2, (some false), cursor, i)
  cursor := part.stop
  return (0, none, cursor, i)

def complete__loop0 (parts : (Array Part)) (limit : UInt16) (cursor : UInt16) (i : UInt32) (_hi : UInt32) : Except RavenFault ((Option Bool) × UInt16 × UInt32) :=
  let raven_mc : Nat := complete__loop0_m parts limit cursor i _hi
  do
    let mut cursor := cursor
    let mut i := i
    if !(decide (i < _hi)) then
      return (none, cursor, i)
    let raven_mcur ← complete__loop0_measure parts limit cursor i _hi
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← complete__loop0_body parts limit cursor i _hi
    cursor := raven_tb.2.2.1
    i := raven_tb.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, cursor, i)
    i := (i + (1 : UInt32))
    let raven_mr := complete__loop0_measure parts limit cursor i _hi
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : complete__loop0_m parts limit cursor i _hi < raven_mc then
      complete__loop0 parts limit cursor i _hi
    else
      if (decide (i < _hi)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, cursor, i)
termination_by complete__loop0_m parts limit cursor i _hi
decreasing_by all_goals exact h

-- partition.odin:11:1
-- fault site partition.odin:12:5: Len_In_Range (u64)
-- fault site partition.odin:14:11: Len_In_Range (u32)
-- fault site partition.odin:16:11: Index_In_Bounds (Part)
def complete (parts : (Array Part)) (limit : UInt16) : Except RavenFault Bool := do
  let t2 ← (do let x1 ← (raven_len_u64 parts.size); pure (decide (x1 > (raven_ofint_u64 (limit.toNat : Int)))))
  if t2 then
    return false
  let mut cursor : UInt16 := (0 : UInt16)
  let mut count : UInt32 ← (raven_len_u32 parts.size)
  let mut i : UInt32 := (0 : UInt32)
  let mut _hi : UInt32 := count
  let t5 ← complete__loop0 parts limit cursor i _hi
  cursor := t5.2.1
  i := t5.2.2
  if let some raven_r := t5.1 then
    return raven_r
  return (decide (cursor = limit))
-- proof obligation: a call of complete does not fault
def complete_no_fault (parts : (Array Part)) (limit : UInt16) : Prop := (_root_.Partition.complete parts limit).toBool = true

end Partition

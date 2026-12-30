-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: tests/coverage/lean_base/core/tiny
-- source-file: tiny.odin sha256=52e897552c55a8c56acc2468a13cb0ff8e7641b8e570b5d4fb6dca3cc643fb18
-- overflow-default: wrap
-- fragment: advanced
-- check-invariants: false
-- body-sha256: ee90e17134601297b89d2ad31e72901b69a73766f935e47a991f3f71188666f5
set_option linter.unusedVariables false
namespace Tiny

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
def raven_len_u32 (n : Nat) : Except RavenFault UInt32 := if n ≤ 4294967295 then .ok (UInt32.ofNat n) else .error .Len_Overflow

-- tiny.odin:4:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site tiny.odin:6:10: No_Overflow (u32)
def inc (x : UInt32) : Except RavenFault UInt32 := do
  if (decide (x < (100 : UInt32))) then
    let t1 ← (raven_add_u32 x (1 : UInt32))
    return t1
  return (100 : UInt32)
-- proof obligation: a call of inc does not fault
def inc_no_fault (x : UInt32) : Prop := (_root_.Tiny.inc x).toBool = true

-- tiny.odin:13:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site tiny.odin:14:7: Len_In_Range (u32)
-- fault site tiny.odin:16:10: No_Overflow (u32)
-- fault site tiny.odin:18:9: No_Overflow (u32)
def double_val (xs : (Array UInt8)) (x : UInt32) : Except RavenFault UInt32 := do
  let mut n : UInt32 ← (raven_len_u32 xs.size)
  if (decide (n > (0 : UInt32))) then
    let t1 ← (raven_add_u32 x x)
    return t1
  let t2 ← (raven_add_u32 x (1 : UInt32))
  return t2
-- proof obligation: a call of double_val does not fault
def double_val_no_fault (xs : (Array UInt8)) (x : UInt32) : Prop := (_root_.Tiny.double_val xs x).toBool = true

end Tiny

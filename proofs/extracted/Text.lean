-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: core/text
-- source-file: text.odin sha256=9c93329070d04698511e37ab373dbebd13df73187e044e42d02efac2fe6d6fde
-- overflow-default: wrap
-- fragment: advanced
-- check-invariants: false
-- body-sha256: 49423f8a743356eeb9775f8e0015108e5f61622b9308d18de9cb48f1785d164a
set_option linter.unusedVariables false
namespace Text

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
def raven_len_u32 (n : Nat) : Except RavenFault UInt32 := if n ≤ 4294967295 then .ok (UInt32.ofNat n) else .error .Len_Overflow
def raven_aget {α : Type} (v : Array α) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB

-- text.odin:9:1
structure Range where
  start : UInt32
  len : UInt32
  deriving Repr, DecidableEq, Inhabited

-- text.odin:15:1
structure Shift_Result where
  range : Range
  shifted : Bool
  overlap : Bool
  deriving Repr, DecidableEq, Inhabited

def MAX_TEXT_BYTES : UInt32 := (1048576 : UInt32)

-- text.odin:25:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def lead_units (b : UInt8) : Except RavenFault UInt32 := do
  if (decide (b < (128 : UInt8))) then
    return (1 : UInt32)
  if (decide (b < (192 : UInt8))) then
    return (0 : UInt32)
  if (decide (b < (240 : UInt8))) then
    return (1 : UInt32)
  return (2 : UInt32)
-- proof obligation: a call of lead_units does not fault
def lead_units_no_fault (b : UInt8) : Prop := (_root_.Text.lead_units b).toBool = true

def unit_count__loop0_measure (text : (Array UInt8)) (n : UInt32) (units : UInt32) (i : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (i.toNat : Int))
def unit_count__loop0_m (text : (Array UInt8)) (n : UInt32) (units : UInt32) (i : UInt32) : Nat := match unit_count__loop0_measure text n units i with | .ok v => v.toNat | .error _ => 0

def unit_count__loop0_body (text : (Array UInt8)) (n : UInt32) (units : UInt32) (i : UInt32) : Except RavenFault (Nat × (Option UInt32) × UInt32 × UInt32) := do
  let mut units := units
  let mut i := i
  let t3 ← (do let x2 ← (do let x1 ← (raven_aget text (i.toNat : Int)); (_root_.Text.lead_units x1)); (raven_add_u32 units x2))
  units := t3
  let t4 ← (raven_add_u32 i (1 : UInt32))
  i := t4
  return (0, none, units, i)

def unit_count__loop0 (text : (Array UInt8)) (n : UInt32) (units : UInt32) (i : UInt32) : Except RavenFault ((Option UInt32) × UInt32 × UInt32) :=
  let raven_mc : Nat := unit_count__loop0_m text n units i
  do
    let mut units := units
    let mut i := i
    if !(decide (i < n)) then
      return (none, units, i)
    let raven_mcur ← unit_count__loop0_measure text n units i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← unit_count__loop0_body text n units i
    units := raven_tb.2.2.1
    i := raven_tb.2.2.2
    let raven_mr := unit_count__loop0_measure text n units i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : unit_count__loop0_m text n units i < raven_mc then
      unit_count__loop0 text n units i
    else
      if (decide (i < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, units, i)
termination_by unit_count__loop0_m text n units i
decreasing_by all_goals exact h

-- text.odin:40:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site text.odin:41:7: Len_In_Range (u32)
-- fault site text.odin:45:18: No_Overflow (u32)
-- fault site text.odin:46:3: No_Overflow (u32)
-- fault site text.odin:46:23: Index_In_Bounds (u8)
-- fault site text.odin:47:3: No_Overflow (u32)
def unit_count (text : (Array UInt8)) : Except RavenFault UInt32 := do
  let mut n : UInt32 ← (raven_len_u32 text.size)
  let mut units : UInt32 := (0 : UInt32)
  let mut i : UInt32 := (0 : UInt32)
  let t5 ← unit_count__loop0 text n units i
  units := t5.2.1
  i := t5.2.2
  return units
-- proof obligation: a call of unit_count does not fault
def unit_count_no_fault (text : (Array UInt8)) : Prop := (_root_.Text.unit_count text).toBool = true

def utf16_of_byte__loop0_measure (text : (Array UInt8)) (limit : UInt32) (units : UInt32) (i : UInt32) : Except RavenFault Int := pure ((limit.toNat : Int) - (i.toNat : Int))
def utf16_of_byte__loop0_m (text : (Array UInt8)) (limit : UInt32) (units : UInt32) (i : UInt32) : Nat := match utf16_of_byte__loop0_measure text limit units i with | .ok v => v.toNat | .error _ => 0

def utf16_of_byte__loop0_body (text : (Array UInt8)) (limit : UInt32) (units : UInt32) (i : UInt32) : Except RavenFault (Nat × (Option UInt32) × UInt32 × UInt32) := do
  let mut units := units
  let mut i := i
  let t3 ← (do let x2 ← (do let x1 ← (raven_aget text (i.toNat : Int)); (_root_.Text.lead_units x1)); (raven_add_u32 units x2))
  units := t3
  let t4 ← (raven_add_u32 i (1 : UInt32))
  i := t4
  return (0, none, units, i)

def utf16_of_byte__loop0 (text : (Array UInt8)) (limit : UInt32) (units : UInt32) (i : UInt32) : Except RavenFault ((Option UInt32) × UInt32 × UInt32) :=
  let raven_mc : Nat := utf16_of_byte__loop0_m text limit units i
  do
    let mut units := units
    let mut i := i
    if !(decide (i < limit)) then
      return (none, units, i)
    let raven_mcur ← utf16_of_byte__loop0_measure text limit units i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← utf16_of_byte__loop0_body text limit units i
    units := raven_tb.2.2.1
    i := raven_tb.2.2.2
    let raven_mr := utf16_of_byte__loop0_measure text limit units i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : utf16_of_byte__loop0_m text limit units i < raven_mc then
      utf16_of_byte__loop0 text limit units i
    else
      if (decide (i < limit)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, units, i)
termination_by utf16_of_byte__loop0_m text limit units i
decreasing_by all_goals exact h

-- text.odin:54:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site text.odin:55:7: Len_In_Range (u32)
-- fault site text.odin:63:18: No_Overflow (u32)
-- fault site text.odin:64:3: No_Overflow (u32)
-- fault site text.odin:64:23: Index_In_Bounds (u8)
-- fault site text.odin:65:3: No_Overflow (u32)
def utf16_of_byte (text : (Array UInt8)) (byte_off : UInt32) : Except RavenFault UInt32 := do
  let mut n : UInt32 ← (raven_len_u32 text.size)
  let mut limit : UInt32 := n
  if (decide (byte_off < n)) then
    limit := byte_off
  let mut units : UInt32 := (0 : UInt32)
  let mut i : UInt32 := (0 : UInt32)
  let t5 ← utf16_of_byte__loop0 text limit units i
  units := t5.2.1
  i := t5.2.2
  return units
-- proof obligation: a call of utf16_of_byte does not fault
def utf16_of_byte_no_fault (text : (Array UInt8)) (byte_off : UInt32) : Prop := (_root_.Text.utf16_of_byte text byte_off).toBool = true

def byte_of_utf16__loop0_measure (text : (Array UInt8)) (u16_off : UInt32) (n : UInt32) (units : UInt32) (i : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (i.toNat : Int))
def byte_of_utf16__loop0_m (text : (Array UInt8)) (u16_off : UInt32) (n : UInt32) (units : UInt32) (i : UInt32) : Nat := match byte_of_utf16__loop0_measure text u16_off n units i with | .ok v => v.toNat | .error _ => 0

def byte_of_utf16__loop0_body (text : (Array UInt8)) (u16_off : UInt32) (n : UInt32) (units : UInt32) (i : UInt32) : Except RavenFault (Nat × (Option UInt32) × UInt32 × UInt32) := do
  let mut units := units
  let mut i := i
  let mut u : UInt32 ← (do let x1 ← (raven_aget text (i.toNat : Int)); (_root_.Text.lead_units x1))
  if ((decide (u > (0 : UInt32))) && (decide (units ≥ u16_off))) then
    return (2, (some i), units, i)
  let t2 ← (raven_add_u32 units u)
  units := t2
  let t3 ← (raven_add_u32 i (1 : UInt32))
  i := t3
  return (0, none, units, i)

def byte_of_utf16__loop0 (text : (Array UInt8)) (u16_off : UInt32) (n : UInt32) (units : UInt32) (i : UInt32) : Except RavenFault ((Option UInt32) × UInt32 × UInt32) :=
  let raven_mc : Nat := byte_of_utf16__loop0_m text u16_off n units i
  do
    let mut units := units
    let mut i := i
    if !(decide (i < n)) then
      return (none, units, i)
    let raven_mcur ← byte_of_utf16__loop0_measure text u16_off n units i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← byte_of_utf16__loop0_body text u16_off n units i
    units := raven_tb.2.2.1
    i := raven_tb.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, units, i)
    let raven_mr := byte_of_utf16__loop0_measure text u16_off n units i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : byte_of_utf16__loop0_m text u16_off n units i < raven_mc then
      byte_of_utf16__loop0 text u16_off n units i
    else
      if (decide (i < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, units, i)
termination_by byte_of_utf16__loop0_m text u16_off n units i
decreasing_by all_goals exact h

-- text.odin:72:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site text.odin:73:7: Len_In_Range (u32)
-- fault site text.odin:77:18: No_Overflow (u32)
-- fault site text.odin:78:19: Index_In_Bounds (u8)
-- fault site text.odin:82:3: No_Overflow (u32)
-- fault site text.odin:83:3: No_Overflow (u32)
def byte_of_utf16 (text : (Array UInt8)) (u16_off : UInt32) : Except RavenFault UInt32 := do
  let mut n : UInt32 ← (raven_len_u32 text.size)
  let mut units : UInt32 := (0 : UInt32)
  let mut i : UInt32 := (0 : UInt32)
  let t4 ← byte_of_utf16__loop0 text u16_off n units i
  units := t4.2.1
  i := t4.2.2
  if let some raven_r := t4.1 then
    return raven_r
  return n
-- proof obligation: a call of byte_of_utf16 does not fault
def byte_of_utf16_no_fault (text : (Array UInt8)) (u16_off : UInt32) : Prop := (_root_.Text.byte_of_utf16 text u16_off).toBool = true

-- text.odin:90:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site text.odin:91:7: Len_In_Range (u32)
-- fault site text.odin:95:13: No_Overflow (u32)
-- fault site text.odin:98:31: Index_In_Bounds (u8)
-- fault site text.odin:101:9: No_Overflow (u32)
-- fault site text.odin:102:27: Index_In_Bounds (u8)
def range_ok (text : (Array UInt8)) (r : Range) : Except RavenFault Bool := do
  let mut n : UInt32 ← (raven_len_u32 text.size)
  if (decide (r.start > n)) then
    return false
  let t2 ← (do let x1 ← (raven_sub_u32 n r.start); pure (decide (r.len > x1)))
  if t2 then
    return false
  let t5 ← (if (decide (r.start < n)) then (do let x4 ← (do let x3 ← (raven_aget text (r.start.toNat : Int)); (_root_.Text.lead_units x3)); pure (decide (x4 = (0 : UInt32)))) else pure false)
  if t5 then
    return false
  let mut u_end : UInt32 ← (raven_add_u32 r.start r.len)
  let t8 ← (if (decide (u_end < n)) then (do let x7 ← (do let x6 ← (raven_aget text (u_end.toNat : Int)); (_root_.Text.lead_units x6)); pure (decide (x7 = (0 : UInt32)))) else pure false)
  if t8 then
    return false
  return true
-- proof obligation: a call of range_ok does not fault
def range_ok_no_fault (text : (Array UInt8)) (r : Range) : Prop := (_root_.Text.range_ok text r).toBool = true

-- text.odin:112:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site text.odin:113:11: No_Overflow (u32)
-- fault site text.odin:114:14: No_Overflow (u32)
-- fault site text.odin:119:10: No_Overflow (u32)
-- fault site text.odin:120:16: No_Overflow (u32)
-- fault site text.odin:120:16: No_Overflow (u32)
def shift_range (r : Range) (edit : Range) (new_len : UInt32) : Except RavenFault Shift_Result := do
  let mut r_end : UInt32 ← (raven_add_u32 r.start r.len)
  let mut edit_end : UInt32 ← (raven_add_u32 edit.start edit.len)
  if (decide (r_end ≤ edit.start)) then
    return ({ range := r, shifted := false, overlap := false } : Shift_Result)
  if (decide (r.start ≥ edit_end)) then
    let mut gap : UInt32 ← (raven_sub_u32 r.start edit_end)
    let mut new_start : UInt32 ← (do let x1 ← (raven_add_u32 edit.start new_len); (raven_add_u32 x1 gap))
    return ({ range := ({ start := new_start, len := r.len } : Range), shifted := true, overlap := false } : Shift_Result)
  return ({ range := r, shifted := false, overlap := true } : Shift_Result)
-- proof obligation: a call of shift_range does not fault
def shift_range_no_fault (r : Range) (edit : Range) (new_len : UInt32) : Prop := (_root_.Text.shift_range r edit new_len).toBool = true

-- text.odin:133:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site text.odin:134:7: Len_In_Range (u32)
-- fault site text.odin:138:8: Index_In_Bounds (u8)
-- fault site text.odin:142:5: No_Overflow (u32)
-- fault site text.odin:143:9: Index_In_Bounds (u8)
-- fault site text.odin:143:14: No_Overflow (u32)
-- fault site text.odin:144:9: Index_In_Bounds (u8)
-- fault site text.odin:144:14: No_Overflow (u32)
def sentence_end (text : (Array UInt8)) (pos : UInt32) : Except RavenFault UInt32 := do
  let mut n : UInt32 ← (raven_len_u32 text.size)
  if (decide (pos ≥ n)) then
    return (0 : UInt32)
  let mut b0 : UInt8 ← (raven_aget text (pos.toNat : Int))
  if (((decide (b0 = (33 : UInt8))) || (decide (b0 = (63 : UInt8)))) || (decide (b0 = (10 : UInt8)))) then
    return (1 : UInt32)
  let t2 ← (do let x1 ← (raven_sub_u32 n pos); pure (decide (x1 ≥ (3 : UInt32))))
  if t2 then
    let mut b1 : UInt8 ← (do let x4 ← (do let x3 ← (raven_add_u32 pos (1 : UInt32)); pure (x3.toNat : Int)); (raven_aget text x4))
    let mut b2 : UInt8 ← (do let x6 ← (do let x5 ← (raven_add_u32 pos (2 : UInt32)); pure (x5.toNat : Int)); (raven_aget text x6))
    if (((decide (b0 = (227 : UInt8))) && (decide (b1 = (128 : UInt8)))) && (decide (b2 = (130 : UInt8)))) then
      return (3 : UInt32)
    if (((decide (b0 = (239 : UInt8))) && (decide (b1 = (188 : UInt8)))) && ((decide (b2 = (129 : UInt8))) || (decide (b2 = (159 : UInt8))))) then
      return (3 : UInt32)
    if (((decide (b0 = (239 : UInt8))) && (decide (b1 = (189 : UInt8)))) && (decide (b2 = (161 : UInt8)))) then
      return (3 : UInt32)
  return (0 : UInt32)
-- proof obligation: a call of sentence_end does not fault
def sentence_end_no_fault (text : (Array UInt8)) (pos : UInt32) : Prop := (_root_.Text.sentence_end text pos).toBool = true

end Text

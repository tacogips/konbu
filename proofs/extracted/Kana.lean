-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: core/kana
-- source-file: jis.odin sha256=e47821ab9a29c9915dfd0d0a751bfb9d8f735e6e756dad92dd14dd812923e7aa
-- source-file: kana.odin sha256=391de8e773eeda9f287d022f64df91060825683bc563d443171d69a76e6a1eac
-- overflow-default: wrap
-- fragment: advanced
-- check-invariants: false
-- body-sha256: 61be3e174fb90462e6a97638da4951f7b0f2db63e6cb81006c336c02ff7fea70
set_option linter.unusedVariables false
namespace Kana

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

def raven_ofint_u8 (i : Int) : UInt8 := UInt8.ofNat (i % 256).toNat
def raven_add_u8 (a b : UInt8) : Except RavenFault UInt8 := if a.toNat + b.toNat < 256 then .ok (a + b) else .error .Overflow
def raven_sub_u8 (a b : UInt8) : Except RavenFault UInt8 := if b.toNat ≤ a.toNat then .ok (a - b) else .error .Overflow
def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_add_u32 (a b : UInt32) : Except RavenFault UInt32 := if a.toNat + b.toNat < 4294967296 then .ok (a + b) else .error .Overflow
def raven_len_u32 (n : Nat) : Except RavenFault UInt32 := if n ≤ 4294967295 then .ok (UInt32.ofNat n) else .error .Len_Overflow
def raven_vget {α : Type} {n : Nat} (v : Vector α n) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (n : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB
def raven_vset {α : Type} {n : Nat} (v : Vector α n) (i : Int) (x : α) : Except RavenFault (Vector α n) :=
  if h : 0 ≤ i ∧ i < (n : Int) then .ok (v.set i.toNat x (by omega)) else .error .Index_OOB
def raven_aget {α : Type} (v : Array α) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB

-- kana.odin:46:1
inductive Emit_Kind where
  | None
  | Rule
  | Small_Tsu
  | Syllabic_N
  | Raw
  deriving Repr, DecidableEq, Inhabited
def Emit_Kind.value : Emit_Kind → Int
  | Emit_Kind.None => 0
  | Emit_Kind.Rule => 1
  | Emit_Kind.Small_Tsu => 2
  | Emit_Kind.Syllabic_N => 3
  | Emit_Kind.Raw => 4

-- kana.odin:26:1
structure Rule where
  input : (Vector UInt8 4)
  in_len : UInt8
  out_off : UInt32
  out_len : UInt8
  carry : (Vector UInt8 4)
  carry_len : UInt8
  deriving Repr, DecidableEq, Inhabited

-- kana.odin:35:1
structure State where
  pending : (Vector UInt8 4)
  pending_len : UInt8
  deriving Repr, DecidableEq, Inhabited

-- kana.odin:40:1
structure Match_Result where
  rule : UInt32
  matched : UInt8
  has_longer : Bool
  deriving Repr, DecidableEq, Inhabited

-- kana.odin:54:1
structure Emit where
  kind : Emit_Kind
  rule : UInt32
  raw : (Vector UInt8 8)
  raw_len : UInt8
  deriving Repr, DecidableEq, Inhabited

-- kana.odin:61:1
structure Step_Result where
  next : State
  first : Emit
  second : Emit
  third : Emit
  deriving Repr, DecidableEq, Inhabited

-- kana.odin:68:1
structure Erase_Result where
  next : State
  erased : Bool
  deriving Repr, DecidableEq, Inhabited

-- kana.odin:73:1
structure Single_Result where
  next : State
  emit : Emit
  deriving Repr, DecidableEq, Inhabited

def JIS_KEY_TABLE_LEN : UInt16 := (96 : UInt16)
def KANA_DAKUTEN : UInt32 := (12443 : UInt32)
def KANA_HANDAKUTEN : UInt32 := (12444 : UInt32)
def MAX_PENDING : UInt8 := (4 : UInt8)
def MAX_RULES : UInt32 := (4096 : UInt32)
def NO_RULE : UInt32 := (4294967295 : UInt32)
def BYTE_A : UInt8 := (97 : UInt8)
def BYTE_B : UInt8 := (98 : UInt8)
def BYTE_E : UInt8 := (101 : UInt8)
def BYTE_I : UInt8 := (105 : UInt8)
def BYTE_N : UInt8 := (110 : UInt8)
def BYTE_O : UInt8 := (111 : UInt8)
def BYTE_U : UInt8 := (117 : UInt8)
def BYTE_Y : UInt8 := (121 : UInt8)
def BYTE_Z : UInt8 := (122 : UInt8)

-- jis.odin:18:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site jis.odin:51:10: Index_In_Bounds (u32)
-- fault site jis.odin:81:9: Index_In_Bounds (u32)
def jis_kana_lookup (key_code : UInt16) (shifted : Bool) : Except RavenFault UInt32 := do
  if (decide (key_code ≥ (96 : UInt16))) then
    return (0 : UInt32)
  if shifted then
    let mut sh : (Vector UInt32 96) := (#v[(12385 : UInt32), (12392 : UInt32), (12375 : UInt32), (12399 : UInt32), (12367 : UInt32), (12365 : UInt32), (12387 : UInt32), (12373 : UInt32), (12381 : UInt32), (12432 : UInt32), (0 : UInt32), (12371 : UInt32), (12383 : UInt32), (12390 : UInt32), (12355 : UInt32), (12377 : UInt32), (12435 : UInt32), (12363 : UInt32), (12396 : UInt32), (12405 : UInt32), (12353 : UInt32), (12357 : UInt32), (12361 : UInt32), (12359 : UInt32), (12433 : UInt32), (12423 : UInt32), (12419 : UInt32), (12540 : UInt32), (12421 : UInt32), (12434 : UInt32), (12300 : UInt32), (12425 : UInt32), (12394 : UInt32), (12443 : UInt32), (12395 : UInt32), (12379 : UInt32), (0 : UInt32), (12426 : UInt32), (12414 : UInt32), (12534 : UInt32), (12398 : UInt32), (12428 : UInt32), (12301 : UInt32), (12289 : UInt32), (12539 : UInt32), (12415 : UInt32), (12418 : UInt32), (12290 : UInt32), (0 : UInt32), (0 : UInt32), (12429 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (12540 : UInt32), (12429 : UInt32), (12289 : UInt32)] : (Vector UInt32 96))
    let t1 ← (raven_vget sh (key_code.toNat : Int))
    return t1
  let mut unsh : (Vector UInt32 96) := (#v[(12385 : UInt32), (12392 : UInt32), (12375 : UInt32), (12399 : UInt32), (12367 : UInt32), (12365 : UInt32), (12388 : UInt32), (12373 : UInt32), (12381 : UInt32), (12402 : UInt32), (0 : UInt32), (12371 : UInt32), (12383 : UInt32), (12390 : UInt32), (12356 : UInt32), (12377 : UInt32), (12435 : UInt32), (12363 : UInt32), (12396 : UInt32), (12405 : UInt32), (12354 : UInt32), (12358 : UInt32), (12362 : UInt32), (12360 : UInt32), (12408 : UInt32), (12424 : UInt32), (12420 : UInt32), (12411 : UInt32), (12422 : UInt32), (12431 : UInt32), (12444 : UInt32), (12425 : UInt32), (12394 : UInt32), (12443 : UInt32), (12395 : UInt32), (12379 : UInt32), (0 : UInt32), (12426 : UInt32), (12414 : UInt32), (12369 : UInt32), (12398 : UInt32), (12428 : UInt32), (12416 : UInt32), (12397 : UInt32), (12417 : UInt32), (12415 : UInt32), (12418 : UInt32), (12427 : UInt32), (0 : UInt32), (0 : UInt32), (12429 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (12540 : UInt32), (12429 : UInt32), (12289 : UInt32)] : (Vector UInt32 96))
  let t2 ← (raven_vget unsh (key_code.toNat : Int))
  return t2
-- proof obligation: a call of jis_kana_lookup does not fault
def jis_kana_lookup_no_fault (key_code : UInt16) (shifted : Bool) : Prop := (_root_.Kana.jis_kana_lookup key_code shifted).toBool = true

-- jis.odin:87:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def jis_number_key (key_code : UInt16) : Except RavenFault UInt8 := do
  if (decide (key_code = (18 : UInt16))) then
    return (1 : UInt8)
  if (decide (key_code = (19 : UInt16))) then
    return (2 : UInt8)
  if (decide (key_code = (20 : UInt16))) then
    return (3 : UInt8)
  if (decide (key_code = (21 : UInt16))) then
    return (4 : UInt8)
  if (decide (key_code = (23 : UInt16))) then
    return (5 : UInt8)
  if (decide (key_code = (22 : UInt16))) then
    return (6 : UInt8)
  if (decide (key_code = (26 : UInt16))) then
    return (7 : UInt8)
  if (decide (key_code = (28 : UInt16))) then
    return (8 : UInt8)
  if (decide (key_code = (25 : UInt16))) then
    return (9 : UInt8)
  return (0 : UInt8)
-- proof obligation: a call of jis_number_key does not fault
def jis_number_key_no_fault (key_code : UInt16) : Prop := (_root_.Kana.jis_number_key key_code).toBool = true

-- jis.odin:104:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site jis.odin:111:11: No_Overflow (u32)
-- fault site jis.odin:115:11: No_Overflow (u32)
-- fault site jis.odin:119:11: No_Overflow (u32)
-- fault site jis.odin:123:11: No_Overflow (u32)
-- fault site jis.odin:130:11: No_Overflow (u32)
def apply_voicing (base : UInt32) (mark : UInt32) : Except RavenFault UInt32 := do
  if (decide (mark = (12443 : UInt32))) then
    if (decide (base = (12358 : UInt32))) then
      return (12436 : UInt32)
    if (((((decide (base = (12363 : UInt32))) || (decide (base = (12365 : UInt32)))) || (decide (base = (12367 : UInt32)))) || (decide (base = (12369 : UInt32)))) || (decide (base = (12371 : UInt32)))) then
      let t1 ← (raven_add_u32 base (1 : UInt32))
      return t1
    if (((((decide (base = (12373 : UInt32))) || (decide (base = (12375 : UInt32)))) || (decide (base = (12377 : UInt32)))) || (decide (base = (12379 : UInt32)))) || (decide (base = (12381 : UInt32)))) then
      let t2 ← (raven_add_u32 base (1 : UInt32))
      return t2
    if (((((decide (base = (12383 : UInt32))) || (decide (base = (12385 : UInt32)))) || (decide (base = (12388 : UInt32)))) || (decide (base = (12390 : UInt32)))) || (decide (base = (12392 : UInt32)))) then
      let t3 ← (raven_add_u32 base (1 : UInt32))
      return t3
    if (((((decide (base = (12399 : UInt32))) || (decide (base = (12402 : UInt32)))) || (decide (base = (12405 : UInt32)))) || (decide (base = (12408 : UInt32)))) || (decide (base = (12411 : UInt32)))) then
      let t4 ← (raven_add_u32 base (1 : UInt32))
      return t4
    return base
  if (decide (mark = (12444 : UInt32))) then
    if (((((decide (base = (12399 : UInt32))) || (decide (base = (12402 : UInt32)))) || (decide (base = (12405 : UInt32)))) || (decide (base = (12408 : UInt32)))) || (decide (base = (12411 : UInt32)))) then
      let t5 ← (raven_add_u32 base (2 : UInt32))
      return t5
    return base
  return base
-- proof obligation: a call of apply_voicing does not fault
def apply_voicing_no_fault (base : UInt32) (mark : UInt32) : Prop := (_root_.Kana.apply_voicing base mark).toBool = true

def u_match__loop0_measure (buf : (Vector UInt8 5)) (buf_len : UInt8) (rules : (Array Rule)) (n : UInt32) (best_rule : UInt32) (best_len : UInt8) (has_longer : Bool) (i : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (i.toNat : Int))
def u_match__loop0_m (buf : (Vector UInt8 5)) (buf_len : UInt8) (rules : (Array Rule)) (n : UInt32) (best_rule : UInt32) (best_len : UInt8) (has_longer : Bool) (i : UInt32) : Nat := match u_match__loop0_measure buf buf_len rules n best_rule best_len has_longer i with | .ok v => v.toNat | .error _ => 0

def u_match__loop0_body (buf : (Vector UInt8 5)) (buf_len : UInt8) (rules : (Array Rule)) (n : UInt32) (best_rule : UInt32) (best_len : UInt8) (has_longer : Bool) (i : UInt32) : Except RavenFault (Nat × (Option Match_Result) × UInt32 × UInt8 × Bool × UInt32) := do
  let mut best_rule := best_rule
  let mut best_len := best_len
  let mut has_longer := has_longer
  let mut i := i
  let mut r : Rule ← (raven_aget rules (i.toNat : Int))
  if ((decide (r.in_len > (0 : UInt8))) && (decide (r.in_len ≤ (4 : UInt8)))) then
    let mut cmp_len : UInt8 := r.in_len
    if (decide (buf_len < cmp_len)) then
      cmp_len := buf_len
    let mut eq : Bool := true
    let t3 ← (if (decide (cmp_len ≥ (1 : UInt8))) then (do let x1 ← (raven_vget r.input ((0 : UInt32).toNat : Int)); let x2 ← (raven_vget buf ((0 : UInt32).toNat : Int)); pure (decide (x1 ≠ x2))) else pure false)
    if t3 then
      eq := false
    let t6 ← (if (decide (cmp_len ≥ (2 : UInt8))) then (do let x4 ← (raven_vget r.input ((1 : UInt32).toNat : Int)); let x5 ← (raven_vget buf ((1 : UInt32).toNat : Int)); pure (decide (x4 ≠ x5))) else pure false)
    if t6 then
      eq := false
    let t9 ← (if (decide (cmp_len ≥ (3 : UInt8))) then (do let x7 ← (raven_vget r.input ((2 : UInt32).toNat : Int)); let x8 ← (raven_vget buf ((2 : UInt32).toNat : Int)); pure (decide (x7 ≠ x8))) else pure false)
    if t9 then
      eq := false
    let t12 ← (if (decide (cmp_len ≥ (4 : UInt8))) then (do let x10 ← (raven_vget r.input ((3 : UInt32).toNat : Int)); let x11 ← (raven_vget buf ((3 : UInt32).toNat : Int)); pure (decide (x10 ≠ x11))) else pure false)
    if t12 then
      eq := false
    if eq then
      if (decide (r.in_len ≤ buf_len)) then
        if (decide (r.in_len > best_len)) then
          best_rule := i
          best_len := r.in_len
      else
        has_longer := true
  let t13 ← (raven_add_u32 i (1 : UInt32))
  i := t13
  return (0, none, best_rule, best_len, has_longer, i)

def u_match__loop0 (buf : (Vector UInt8 5)) (buf_len : UInt8) (rules : (Array Rule)) (n : UInt32) (best_rule : UInt32) (best_len : UInt8) (has_longer : Bool) (i : UInt32) : Except RavenFault ((Option Match_Result) × UInt32 × UInt8 × Bool × UInt32) :=
  let raven_mc : Nat := u_match__loop0_m buf buf_len rules n best_rule best_len has_longer i
  do
    let mut best_rule := best_rule
    let mut best_len := best_len
    let mut has_longer := has_longer
    let mut i := i
    if !(decide (i < n)) then
      return (none, best_rule, best_len, has_longer, i)
    let raven_mcur ← u_match__loop0_measure buf buf_len rules n best_rule best_len has_longer i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← u_match__loop0_body buf buf_len rules n best_rule best_len has_longer i
    best_rule := raven_tb.2.2.1
    best_len := raven_tb.2.2.2.1
    has_longer := raven_tb.2.2.2.2.1
    i := raven_tb.2.2.2.2.2
    let raven_mr := u_match__loop0_measure buf buf_len rules n best_rule best_len has_longer i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : u_match__loop0_m buf buf_len rules n best_rule best_len has_longer i < raven_mc then
      u_match__loop0 buf buf_len rules n best_rule best_len has_longer i
    else
      if (decide (i < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, best_rule, best_len, has_longer, i)
termination_by u_match__loop0_m buf buf_len rules n best_rule best_len has_longer i
decreasing_by all_goals exact h

-- kana.odin:81:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site kana.odin:85:7: Len_In_Range (u32)
-- fault site kana.odin:91:18: No_Overflow (u32)
-- fault site kana.odin:92:8: Index_In_Bounds (Rule)
-- fault site kana.odin:99:23: Index_In_Bounds (u8)
-- fault site kana.odin:99:37: Index_In_Bounds (u8)
-- fault site kana.odin:102:23: Index_In_Bounds (u8)
-- fault site kana.odin:102:37: Index_In_Bounds (u8)
-- fault site kana.odin:105:23: Index_In_Bounds (u8)
-- fault site kana.odin:105:37: Index_In_Bounds (u8)
-- fault site kana.odin:108:23: Index_In_Bounds (u8)
-- fault site kana.odin:108:37: Index_In_Bounds (u8)
-- fault site kana.odin:122:3: No_Overflow (u32)
def u_match (buf : (Vector UInt8 5)) (buf_len : UInt8) (rules : (Array Rule)) : Except RavenFault Match_Result := do
  if (decide (buf_len = (0 : UInt8))) then
    return ({ rule := (4294967295 : UInt32), matched := (0 : UInt8), has_longer := false } : Match_Result)
  let mut n : UInt32 ← (raven_len_u32 rules.size)
  let mut best_rule : UInt32 := (4294967295 : UInt32)
  let mut best_len : UInt8 := (0 : UInt8)
  let mut has_longer : Bool := false
  let mut i : UInt32 := (0 : UInt32)
  let t14 ← u_match__loop0 buf buf_len rules n best_rule best_len has_longer i
  best_rule := t14.2.1
  best_len := t14.2.2.1
  has_longer := t14.2.2.2.1
  i := t14.2.2.2.2
  return ({ rule := best_rule, matched := best_len, has_longer := has_longer } : Match_Result)
-- proof obligation: a call of match does not fault
def u_match_no_fault (buf : (Vector UInt8 5)) (buf_len : UInt8) (rules : (Array Rule)) : Prop := (_root_.Kana.u_match buf buf_len rules).toBool = true

-- kana.odin:130:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site kana.odin:140:8: Index_In_Bounds (Rule)
def step_single (b : UInt8) (rules : (Array Rule)) : Except RavenFault Single_Result := do
  let mut one : (Vector UInt8 5) := (#v[b, (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 5))
  let mut m : Match_Result ← (_root_.Kana.u_match one (1 : UInt8) rules)
  if m.has_longer then
    return ({ next := ({ pending := (#v[b, (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := (1 : UInt8) } : State), emit := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Single_Result)
  if (decide (m.matched = (1 : UInt8))) then
    let mut r : Rule ← (raven_aget rules (m.rule.toNat : Int))
    return ({ next := ({ pending := r.carry, pending_len := r.carry_len } : State), emit := ({ kind := Emit_Kind.Rule, rule := m.rule, raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Single_Result)
  return ({ next := ({ pending := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := (0 : UInt8) } : State), emit := ({ kind := Emit_Kind.Raw, rule := (0 : UInt32), raw := (#v[b, (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (1 : UInt8) } : Emit) } : Single_Result)
-- proof obligation: a call of step_single does not fault
def step_single_no_fault (b : UInt8) (rules : (Array Rule)) : Prop := (_root_.Kana.step_single b rules).toBool = true

def step__loop0_measure (buf : (Vector UInt8 5)) (m : Match_Result) (rem_prefix : UInt8) (raw : (Vector UInt8 8)) (out_len : UInt8) (j : UInt8) : Except RavenFault Int := pure ((rem_prefix.toNat : Int) - (j.toNat : Int))
def step__loop0_m (buf : (Vector UInt8 5)) (m : Match_Result) (rem_prefix : UInt8) (raw : (Vector UInt8 8)) (out_len : UInt8) (j : UInt8) : Nat := match step__loop0_measure buf m rem_prefix raw out_len j with | .ok v => v.toNat | .error _ => 0

def step__loop0_body (buf : (Vector UInt8 5)) (m : Match_Result) (rem_prefix : UInt8) (raw : (Vector UInt8 8)) (out_len : UInt8) (j : UInt8) : Except RavenFault (Nat × (Option Step_Result) × (Vector UInt8 8) × UInt8 × UInt8) := do
  let mut raw := raw
  let mut out_len := out_len
  let mut j := j
  let t44 := (out_len.toNat : Int)
  let t45 ← raven_vget raw t44
  let t48 ← (do let x47 ← (do let x46 ← (raven_add_u8 m.matched j); pure (x46.toNat : Int)); (raven_vget buf x47))
  raw := (← raven_vset raw t44 t48)
  let t49 ← (raven_add_u8 out_len (1 : UInt8))
  out_len := t49
  let t50 ← (raven_add_u8 j (1 : UInt8))
  j := t50
  return (0, none, raw, out_len, j)

def step__loop0 (buf : (Vector UInt8 5)) (m : Match_Result) (rem_prefix : UInt8) (raw : (Vector UInt8 8)) (out_len : UInt8) (j : UInt8) : Except RavenFault ((Option Step_Result) × (Vector UInt8 8) × UInt8 × UInt8) :=
  let raven_mc : Nat := step__loop0_m buf m rem_prefix raw out_len j
  do
    let mut raw := raw
    let mut out_len := out_len
    let mut j := j
    if !(decide (j < rem_prefix)) then
      return (none, raw, out_len, j)
    let raven_mcur ← step__loop0_measure buf m rem_prefix raw out_len j
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← step__loop0_body buf m rem_prefix raw out_len j
    raw := raven_tb.2.2.1
    out_len := raven_tb.2.2.2.1
    j := raven_tb.2.2.2.2
    let raven_mr := step__loop0_measure buf m rem_prefix raw out_len j
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : step__loop0_m buf m rem_prefix raw out_len j < raven_mc then
      step__loop0 buf m rem_prefix raw out_len j
    else
      if (decide (j < rem_prefix)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, raw, out_len, j)
termination_by step__loop0_m buf m rem_prefix raw out_len j
decreasing_by all_goals exact h

-- kana.odin:154:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site kana.odin:157:12: Index_In_Bounds (u8)
-- fault site kana.odin:160:12: Index_In_Bounds (u8)
-- fault site kana.odin:163:12: Index_In_Bounds (u8)
-- fault site kana.odin:166:12: Index_In_Bounds (u8)
-- fault site kana.odin:169:13: No_Overflow (u8)
-- fault site kana.odin:176:21: Index_In_Bounds (u8)
-- fault site kana.odin:177:21: Index_In_Bounds (u8)
-- fault site kana.odin:178:21: Index_In_Bounds (u8)
-- fault site kana.odin:179:21: Index_In_Bounds (u8)
-- fault site kana.odin:190:8: Index_In_Bounds (Rule)
-- fault site kana.odin:200:17: No_Overflow (u8)
-- fault site kana.odin:200:17: No_Overflow (u8)
-- fault site kana.odin:214:19: Index_In_Bounds (u8)
-- fault site kana.odin:215:4: No_Overflow (u8)
-- fault site kana.odin:218:19: Index_In_Bounds (u8)
-- fault site kana.odin:219:4: No_Overflow (u8)
-- fault site kana.odin:222:19: Index_In_Bounds (u8)
-- fault site kana.odin:223:4: No_Overflow (u8)
-- fault site kana.odin:226:19: Index_In_Bounds (u8)
-- fault site kana.odin:227:4: No_Overflow (u8)
-- fault site kana.odin:231:19: No_Overflow (u8)
-- fault site kana.odin:232:19: Index_In_Bounds (u8)
-- fault site kana.odin:232:23: No_Overflow (u8)
-- fault site kana.odin:233:4: No_Overflow (u8)
-- fault site kana.odin:234:4: No_Overflow (u8)
-- fault site kana.odin:239:14: Index_In_Bounds (u8)
-- fault site kana.odin:240:14: Index_In_Bounds (u8)
-- fault site kana.odin:241:14: Index_In_Bounds (u8)
-- fault site kana.odin:242:14: Index_In_Bounds (u8)
-- fault site kana.odin:244:12: No_Overflow (u8)
-- fault site kana.odin:248:23: Index_In_Bounds (u8)
-- fault site kana.odin:249:23: Index_In_Bounds (u8)
-- fault site kana.odin:250:23: Index_In_Bounds (u8)
-- fault site kana.odin:251:23: Index_In_Bounds (u8)
-- fault site kana.odin:260:11: Index_In_Bounds (Rule)
-- fault site kana.odin:280:9: Index_In_Bounds (u8)
-- fault site kana.odin:281:9: Index_In_Bounds (u8)
-- fault site kana.odin:321:20: Index_In_Bounds (u8)
-- fault site kana.odin:324:20: Index_In_Bounds (u8)
-- fault site kana.odin:327:20: Index_In_Bounds (u8)
-- fault site kana.odin:330:20: Index_In_Bounds (u8)
-- fault site kana.odin:157:3: Index_In_Bounds (u32)
-- fault site kana.odin:160:3: Index_In_Bounds (u32)
-- fault site kana.odin:163:3: Index_In_Bounds (u32)
-- fault site kana.odin:166:3: Index_In_Bounds (u32)
-- fault site kana.odin:168:2: Index_In_Bounds (u8)
-- fault site kana.odin:176:3: Index_In_Bounds (u32)
-- fault site kana.odin:177:3: Index_In_Bounds (u32)
-- fault site kana.odin:178:3: Index_In_Bounds (u32)
-- fault site kana.odin:179:3: Index_In_Bounds (u32)
-- fault site kana.odin:214:4: Index_In_Bounds (u8)
-- fault site kana.odin:218:4: Index_In_Bounds (u8)
-- fault site kana.odin:222:4: Index_In_Bounds (u8)
-- fault site kana.odin:226:4: Index_In_Bounds (u8)
-- fault site kana.odin:232:4: Index_In_Bounds (u8)
-- fault site kana.odin:239:4: Index_In_Bounds (u32)
-- fault site kana.odin:240:4: Index_In_Bounds (u32)
-- fault site kana.odin:241:4: Index_In_Bounds (u32)
-- fault site kana.odin:242:4: Index_In_Bounds (u32)
-- fault site kana.odin:243:4: Index_In_Bounds (u8)
-- fault site kana.odin:248:5: Index_In_Bounds (u32)
-- fault site kana.odin:249:5: Index_In_Bounds (u32)
-- fault site kana.odin:250:5: Index_In_Bounds (u32)
-- fault site kana.odin:251:5: Index_In_Bounds (u32)
-- fault site kana.odin:321:3: Index_In_Bounds (u32)
-- fault site kana.odin:324:3: Index_In_Bounds (u32)
-- fault site kana.odin:327:3: Index_In_Bounds (u32)
-- fault site kana.odin:330:3: Index_In_Bounds (u32)
def step (s : State) (b : UInt8) (rules : (Array Rule)) : Except RavenFault Step_Result := do
  let mut buf : (Vector UInt8 5) := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 5))
  if (decide (s.pending_len ≥ (1 : UInt8))) then
    let t1 := ((0 : UInt32).toNat : Int)
    let t2 ← raven_vget buf t1
    let t3 ← (raven_vget s.pending ((0 : UInt32).toNat : Int))
    buf := (← raven_vset buf t1 t3)
  if (decide (s.pending_len ≥ (2 : UInt8))) then
    let t4 := ((1 : UInt32).toNat : Int)
    let t5 ← raven_vget buf t4
    let t6 ← (raven_vget s.pending ((1 : UInt32).toNat : Int))
    buf := (← raven_vset buf t4 t6)
  if (decide (s.pending_len ≥ (3 : UInt8))) then
    let t7 := ((2 : UInt32).toNat : Int)
    let t8 ← raven_vget buf t7
    let t9 ← (raven_vget s.pending ((2 : UInt32).toNat : Int))
    buf := (← raven_vset buf t7 t9)
  if (decide (s.pending_len ≥ (4 : UInt8))) then
    let t10 := ((3 : UInt32).toNat : Int)
    let t11 ← raven_vget buf t10
    let t12 ← (raven_vget s.pending ((3 : UInt32).toNat : Int))
    buf := (← raven_vset buf t10 t12)
  let t13 := (s.pending_len.toNat : Int)
  let t14 ← raven_vget buf t13
  buf := (← raven_vset buf t13 b)
  let mut buf_len : UInt8 ← (raven_add_u8 s.pending_len (1 : UInt8))
  let mut m : Match_Result ← (_root_.Kana.u_match buf buf_len rules)
  if (m.has_longer && (decide (buf_len ≤ (4 : UInt8)))) then
    let mut next : State := ({ pending := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := buf_len } : State)
    let t15 := ((0 : UInt32).toNat : Int)
    let t16 ← raven_vget next.pending t15
    let t17 ← (raven_vget buf ((0 : UInt32).toNat : Int))
    next := { next with pending := (← raven_vset next.pending t15 t17) }
    let t18 := ((1 : UInt32).toNat : Int)
    let t19 ← raven_vget next.pending t18
    let t20 ← (raven_vget buf ((1 : UInt32).toNat : Int))
    next := { next with pending := (← raven_vset next.pending t18 t20) }
    let t21 := ((2 : UInt32).toNat : Int)
    let t22 ← raven_vget next.pending t21
    let t23 ← (raven_vget buf ((2 : UInt32).toNat : Int))
    next := { next with pending := (← raven_vset next.pending t21 t23) }
    let t24 := ((3 : UInt32).toNat : Int)
    let t25 ← raven_vget next.pending t24
    let t26 ← (raven_vget buf ((3 : UInt32).toNat : Int))
    next := { next with pending := (← raven_vset next.pending t24 t26) }
    return ({ next := next, first := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), second := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
  if (decide (m.matched > (0 : UInt8))) then
    let mut r : Rule ← (raven_aget rules (m.rule.toNat : Int))
    let mut first : Emit := ({ kind := Emit_Kind.Rule, rule := m.rule, raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit)
    if (decide (m.matched = buf_len)) then
      return ({ next := ({ pending := r.carry, pending_len := r.carry_len } : State), first := first, second := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
    let mut rem_prefix : UInt8 ← (do let x27 ← (raven_sub_u8 buf_len m.matched); (raven_sub_u8 x27 (1 : UInt8)))
    if ((decide (r.carry_len = (0 : UInt8))) && (decide (rem_prefix = (0 : UInt8)))) then
      let mut sr : Single_Result ← (_root_.Kana.step_single b rules)
      return ({ next := sr.next, first := first, second := sr.emit, third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
    let mut raw : (Vector UInt8 8) := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8))
    let mut out_len : UInt8 := (0 : UInt8)
    if (decide (r.carry_len ≥ (1 : UInt8))) then
      let t28 := (out_len.toNat : Int)
      let t29 ← raven_vget raw t28
      let t30 ← (raven_vget r.carry ((0 : UInt32).toNat : Int))
      raw := (← raven_vset raw t28 t30)
      let t31 ← (raven_add_u8 out_len (1 : UInt8))
      out_len := t31
    if (decide (r.carry_len ≥ (2 : UInt8))) then
      let t32 := (out_len.toNat : Int)
      let t33 ← raven_vget raw t32
      let t34 ← (raven_vget r.carry ((1 : UInt32).toNat : Int))
      raw := (← raven_vset raw t32 t34)
      let t35 ← (raven_add_u8 out_len (1 : UInt8))
      out_len := t35
    if (decide (r.carry_len ≥ (3 : UInt8))) then
      let t36 := (out_len.toNat : Int)
      let t37 ← raven_vget raw t36
      let t38 ← (raven_vget r.carry ((2 : UInt32).toNat : Int))
      raw := (← raven_vset raw t36 t38)
      let t39 ← (raven_add_u8 out_len (1 : UInt8))
      out_len := t39
    if (decide (r.carry_len ≥ (4 : UInt8))) then
      let t40 := (out_len.toNat : Int)
      let t41 ← raven_vget raw t40
      let t42 ← (raven_vget r.carry ((3 : UInt32).toNat : Int))
      raw := (← raven_vset raw t40 t42)
      let t43 ← (raven_add_u8 out_len (1 : UInt8))
      out_len := t43
    let mut j : UInt8 := (0 : UInt8)
    let t51 ← step__loop0 buf m rem_prefix raw out_len j
    raw := t51.2.1
    out_len := t51.2.2.1
    j := t51.2.2.2
    if (decide (out_len ≤ (4 : UInt8))) then
      let mut tbuf : (Vector UInt8 5) := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 5))
      let t52 := ((0 : UInt32).toNat : Int)
      let t53 ← raven_vget tbuf t52
      let t54 ← (raven_vget raw ((0 : UInt32).toNat : Int))
      tbuf := (← raven_vset tbuf t52 t54)
      let t55 := ((1 : UInt32).toNat : Int)
      let t56 ← raven_vget tbuf t55
      let t57 ← (raven_vget raw ((1 : UInt32).toNat : Int))
      tbuf := (← raven_vset tbuf t55 t57)
      let t58 := ((2 : UInt32).toNat : Int)
      let t59 ← raven_vget tbuf t58
      let t60 ← (raven_vget raw ((2 : UInt32).toNat : Int))
      tbuf := (← raven_vset tbuf t58 t60)
      let t61 := ((3 : UInt32).toNat : Int)
      let t62 ← raven_vget tbuf t61
      let t63 ← (raven_vget raw ((3 : UInt32).toNat : Int))
      tbuf := (← raven_vset tbuf t61 t63)
      let t64 := (out_len.toNat : Int)
      let t65 ← raven_vget tbuf t64
      tbuf := (← raven_vset tbuf t64 b)
      let mut tlen : UInt8 ← (raven_add_u8 out_len (1 : UInt8))
      let mut tm : Match_Result ← (_root_.Kana.u_match tbuf tlen rules)
      if (tm.has_longer && (decide (tlen ≤ (4 : UInt8)))) then
        let mut next_17 : State := ({ pending := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := tlen } : State)
        let t66 := ((0 : UInt32).toNat : Int)
        let t67 ← raven_vget next_17.pending t66
        let t68 ← (raven_vget tbuf ((0 : UInt32).toNat : Int))
        next_17 := { next_17 with pending := (← raven_vset next_17.pending t66 t68) }
        let t69 := ((1 : UInt32).toNat : Int)
        let t70 ← raven_vget next_17.pending t69
        let t71 ← (raven_vget tbuf ((1 : UInt32).toNat : Int))
        next_17 := { next_17 with pending := (← raven_vset next_17.pending t69 t71) }
        let t72 := ((2 : UInt32).toNat : Int)
        let t73 ← raven_vget next_17.pending t72
        let t74 ← (raven_vget tbuf ((2 : UInt32).toNat : Int))
        next_17 := { next_17 with pending := (← raven_vset next_17.pending t72 t74) }
        let t75 := ((3 : UInt32).toNat : Int)
        let t76 ← raven_vget next_17.pending t75
        let t77 ← (raven_vget tbuf ((3 : UInt32).toNat : Int))
        next_17 := { next_17 with pending := (← raven_vset next_17.pending t75 t77) }
        return ({ next := next_17, first := first, second := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
      if (decide (tm.matched = tlen)) then
        let mut u_r2 : Rule ← (raven_aget rules (tm.rule.toNat : Int))
        return ({ next := ({ pending := u_r2.carry, pending_len := u_r2.carry_len } : State), first := first, second := ({ kind := Emit_Kind.Rule, rule := tm.rule, raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
    let mut sr_19 : Single_Result ← (_root_.Kana.step_single b rules)
    return ({ next := sr_19.next, first := first, second := ({ kind := Emit_Kind.Raw, rule := (0 : UInt32), raw := raw, raw_len := out_len } : Emit), third := sr_19.emit } : Step_Result)
  if (decide (buf_len = (2 : UInt8))) then
    let mut c0 : UInt8 ← (raven_vget buf ((0 : UInt32).toNat : Int))
    let mut c1 : UInt8 ← (raven_vget buf ((1 : UInt32).toNat : Int))
    if ((decide (c0 = (110 : UInt8))) && (decide (c1 = (110 : UInt8)))) then
      return ({ next := ({ pending := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := (0 : UInt8) } : State), first := ({ kind := Emit_Kind.Syllabic_N, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), second := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
    if ((((((((decide (c0 = c1)) && (decide (c0 ≥ (98 : UInt8)))) && (decide (c0 ≤ (122 : UInt8)))) && (decide (c0 ≠ (101 : UInt8)))) && (decide (c0 ≠ (105 : UInt8)))) && (decide (c0 ≠ (111 : UInt8)))) && (decide (c0 ≠ (117 : UInt8)))) && (decide (c0 ≠ (110 : UInt8)))) then
      return ({ next := ({ pending := (#v[c1, (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := (1 : UInt8) } : State), first := ({ kind := Emit_Kind.Small_Tsu, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), second := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
    if (((((((decide (c0 = (110 : UInt8))) && (decide (c1 ≠ (97 : UInt8)))) && (decide (c1 ≠ (105 : UInt8)))) && (decide (c1 ≠ (117 : UInt8)))) && (decide (c1 ≠ (101 : UInt8)))) && (decide (c1 ≠ (111 : UInt8)))) && (decide (c1 ≠ (121 : UInt8)))) then
      let mut sr_22 : Single_Result ← (_root_.Kana.step_single c1 rules)
      return ({ next := sr_22.next, first := ({ kind := Emit_Kind.Syllabic_N, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), second := sr_22.emit, third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
  if (decide (s.pending_len = (0 : UInt8))) then
    return ({ next := ({ pending := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := (0 : UInt8) } : State), first := ({ kind := Emit_Kind.Raw, rule := (0 : UInt32), raw := (#v[b, (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (1 : UInt8) } : Emit), second := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
  let mut pending_raw : (Vector UInt8 8) := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8))
  if (decide (s.pending_len ≥ (1 : UInt8))) then
    let t78 := ((0 : UInt32).toNat : Int)
    let t79 ← raven_vget pending_raw t78
    let t80 ← (raven_vget s.pending ((0 : UInt32).toNat : Int))
    pending_raw := (← raven_vset pending_raw t78 t80)
  if (decide (s.pending_len ≥ (2 : UInt8))) then
    let t81 := ((1 : UInt32).toNat : Int)
    let t82 ← raven_vget pending_raw t81
    let t83 ← (raven_vget s.pending ((1 : UInt32).toNat : Int))
    pending_raw := (← raven_vset pending_raw t81 t83)
  if (decide (s.pending_len ≥ (3 : UInt8))) then
    let t84 := ((2 : UInt32).toNat : Int)
    let t85 ← raven_vget pending_raw t84
    let t86 ← (raven_vget s.pending ((2 : UInt32).toNat : Int))
    pending_raw := (← raven_vset pending_raw t84 t86)
  if (decide (s.pending_len ≥ (4 : UInt8))) then
    let t87 := ((3 : UInt32).toNat : Int)
    let t88 ← raven_vget pending_raw t87
    let t89 ← (raven_vget s.pending ((3 : UInt32).toNat : Int))
    pending_raw := (← raven_vset pending_raw t87 t89)
  let mut sr_24 : Single_Result ← (_root_.Kana.step_single b rules)
  return ({ next := sr_24.next, first := ({ kind := Emit_Kind.Raw, rule := (0 : UInt32), raw := pending_raw, raw_len := s.pending_len } : Emit), second := sr_24.emit, third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
-- proof obligation: a call of step does not fault
def step_no_fault (s : State) (b : UInt8) (rules : (Array Rule)) : Prop := (_root_.Kana.step s b rules).toBool = true

-- kana.odin:344:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site kana.odin:355:12: Index_In_Bounds (u8)
-- fault site kana.odin:358:12: Index_In_Bounds (u8)
-- fault site kana.odin:361:12: Index_In_Bounds (u8)
-- fault site kana.odin:364:12: Index_In_Bounds (u8)
-- fault site kana.odin:368:8: Index_In_Bounds (Rule)
-- fault site kana.odin:370:26: Index_In_Bounds (u8)
-- fault site kana.odin:375:14: Index_In_Bounds (u8)
-- fault site kana.odin:378:14: Index_In_Bounds (u8)
-- fault site kana.odin:381:14: Index_In_Bounds (u8)
-- fault site kana.odin:384:14: Index_In_Bounds (u8)
-- fault site kana.odin:395:27: Index_In_Bounds (u8)
-- fault site kana.odin:405:12: Index_In_Bounds (u8)
-- fault site kana.odin:408:12: Index_In_Bounds (u8)
-- fault site kana.odin:411:12: Index_In_Bounds (u8)
-- fault site kana.odin:414:12: Index_In_Bounds (u8)
-- fault site kana.odin:355:3: Index_In_Bounds (u32)
-- fault site kana.odin:358:3: Index_In_Bounds (u32)
-- fault site kana.odin:361:3: Index_In_Bounds (u32)
-- fault site kana.odin:364:3: Index_In_Bounds (u32)
-- fault site kana.odin:375:5: Index_In_Bounds (u32)
-- fault site kana.odin:378:5: Index_In_Bounds (u32)
-- fault site kana.odin:381:5: Index_In_Bounds (u32)
-- fault site kana.odin:384:5: Index_In_Bounds (u32)
-- fault site kana.odin:405:3: Index_In_Bounds (u32)
-- fault site kana.odin:408:3: Index_In_Bounds (u32)
-- fault site kana.odin:411:3: Index_In_Bounds (u32)
-- fault site kana.odin:414:3: Index_In_Bounds (u32)
def flush (s : State) (rules : (Array Rule)) : Except RavenFault Step_Result := do
  if (decide (s.pending_len = (0 : UInt8))) then
    return ({ next := ({ pending := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := (0 : UInt8) } : State), first := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), second := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
  let mut buf : (Vector UInt8 5) := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 5))
  if (decide (s.pending_len ≥ (1 : UInt8))) then
    let t1 := ((0 : UInt32).toNat : Int)
    let t2 ← raven_vget buf t1
    let t3 ← (raven_vget s.pending ((0 : UInt32).toNat : Int))
    buf := (← raven_vset buf t1 t3)
  if (decide (s.pending_len ≥ (2 : UInt8))) then
    let t4 := ((1 : UInt32).toNat : Int)
    let t5 ← raven_vget buf t4
    let t6 ← (raven_vget s.pending ((1 : UInt32).toNat : Int))
    buf := (← raven_vset buf t4 t6)
  if (decide (s.pending_len ≥ (3 : UInt8))) then
    let t7 := ((2 : UInt32).toNat : Int)
    let t8 ← raven_vget buf t7
    let t9 ← (raven_vget s.pending ((2 : UInt32).toNat : Int))
    buf := (← raven_vset buf t7 t9)
  if (decide (s.pending_len ≥ (4 : UInt8))) then
    let t10 := ((3 : UInt32).toNat : Int)
    let t11 ← raven_vget buf t10
    let t12 ← (raven_vget s.pending ((3 : UInt32).toNat : Int))
    buf := (← raven_vset buf t10 t12)
  let mut m : Match_Result ← (_root_.Kana.u_match buf s.pending_len rules)
  if ((decide (m.matched = s.pending_len)) && (decide (m.matched > (0 : UInt8)))) then
    let mut r : Rule ← (raven_aget rules (m.rule.toNat : Int))
    let mut second : Emit := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit)
    let t14 ← (if (decide (r.carry_len = (1 : UInt8))) then (do let x13 ← (raven_vget r.carry ((0 : UInt32).toNat : Int)); pure (decide (x13 = (110 : UInt8)))) else pure false)
    if t14 then
      second := ({ kind := Emit_Kind.Syllabic_N, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit)
    else
      if (decide (r.carry_len > (0 : UInt8))) then
        let mut raw : (Vector UInt8 8) := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8))
        if (decide (r.carry_len ≥ (1 : UInt8))) then
          let t15 := ((0 : UInt32).toNat : Int)
          let t16 ← raven_vget raw t15
          let t17 ← (raven_vget r.carry ((0 : UInt32).toNat : Int))
          raw := (← raven_vset raw t15 t17)
        if (decide (r.carry_len ≥ (2 : UInt8))) then
          let t18 := ((1 : UInt32).toNat : Int)
          let t19 ← raven_vget raw t18
          let t20 ← (raven_vget r.carry ((1 : UInt32).toNat : Int))
          raw := (← raven_vset raw t18 t20)
        if (decide (r.carry_len ≥ (3 : UInt8))) then
          let t21 := ((2 : UInt32).toNat : Int)
          let t22 ← raven_vget raw t21
          let t23 ← (raven_vget r.carry ((2 : UInt32).toNat : Int))
          raw := (← raven_vset raw t21 t23)
        if (decide (r.carry_len ≥ (4 : UInt8))) then
          let t24 := ((3 : UInt32).toNat : Int)
          let t25 ← raven_vget raw t24
          let t26 ← (raven_vget r.carry ((3 : UInt32).toNat : Int))
          raw := (← raven_vset raw t24 t26)
        second := ({ kind := Emit_Kind.Raw, rule := (0 : UInt32), raw := raw, raw_len := r.carry_len } : Emit)
    return ({ next := ({ pending := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := (0 : UInt8) } : State), first := ({ kind := Emit_Kind.Rule, rule := m.rule, raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), second := second, third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
  let t28 ← (if (decide (s.pending_len = (1 : UInt8))) then (do let x27 ← (raven_vget s.pending ((0 : UInt32).toNat : Int)); pure (decide (x27 = (110 : UInt8)))) else pure false)
  if t28 then
    return ({ next := ({ pending := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := (0 : UInt8) } : State), first := ({ kind := Emit_Kind.Syllabic_N, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), second := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
  let mut raw_7 : (Vector UInt8 8) := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8))
  if (decide (s.pending_len ≥ (1 : UInt8))) then
    let t29 := ((0 : UInt32).toNat : Int)
    let t30 ← raven_vget raw_7 t29
    let t31 ← (raven_vget s.pending ((0 : UInt32).toNat : Int))
    raw_7 := (← raven_vset raw_7 t29 t31)
  if (decide (s.pending_len ≥ (2 : UInt8))) then
    let t32 := ((1 : UInt32).toNat : Int)
    let t33 ← raven_vget raw_7 t32
    let t34 ← (raven_vget s.pending ((1 : UInt32).toNat : Int))
    raw_7 := (← raven_vset raw_7 t32 t34)
  if (decide (s.pending_len ≥ (3 : UInt8))) then
    let t35 := ((2 : UInt32).toNat : Int)
    let t36 ← raven_vget raw_7 t35
    let t37 ← (raven_vget s.pending ((2 : UInt32).toNat : Int))
    raw_7 := (← raven_vset raw_7 t35 t37)
  if (decide (s.pending_len ≥ (4 : UInt8))) then
    let t38 := ((3 : UInt32).toNat : Int)
    let t39 ← raven_vget raw_7 t38
    let t40 ← (raven_vget s.pending ((3 : UInt32).toNat : Int))
    raw_7 := (← raven_vset raw_7 t38 t40)
  return ({ next := ({ pending := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := (0 : UInt8) } : State), first := ({ kind := Emit_Kind.Raw, rule := (0 : UInt32), raw := raw_7, raw_len := s.pending_len } : Emit), second := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
-- proof obligation: a call of flush does not fault
def flush_no_fault (s : State) (rules : (Array Rule)) : Prop := (_root_.Kana.flush s rules).toBool = true

-- kana.odin:426:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site kana.odin:431:2: No_Overflow (u8)
-- fault site kana.odin:432:2: Index_In_Bounds (u8)
def erase (s : State) : Except RavenFault Erase_Result := do
  if (decide (s.pending_len = (0 : UInt8))) then
    return ({ next := s, erased := false } : Erase_Result)
  let mut next : State := s
  let t1 ← (raven_sub_u8 next.pending_len (1 : UInt8))
  next := { next with pending_len := t1 }
  let t2 := (next.pending_len.toNat : Int)
  let t3 ← raven_vget next.pending t2
  next := { next with pending := (← raven_vset next.pending t2 (0 : UInt8)) }
  return ({ next := next, erased := true } : Erase_Result)
-- proof obligation: a call of erase does not fault
def erase_no_fault (s : State) : Prop := (_root_.Kana.erase s).toBool = true

end Kana

-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: core/dict
-- source-file: dict.odin sha256=3cc002aeca582038431f5ac71bc221a1b1e1207dd13998e431195c506e48af6f
-- overflow-default: wrap
-- fragment: advanced
-- check-invariants: false
-- body-sha256: 4c19f6288e704b720f528100dad05f5c8000e8060db36d8da2aa988ceb183424
set_option linter.unusedVariables false
namespace Dict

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

def raven_ofint_u16 (i : Int) : UInt16 := UInt16.ofNat (i % 65536).toNat
def raven_shl_raw_u16 (a : UInt16) (n : Int) : UInt16 := raven_ofint_u16 ((a.toNat : Int) * 2 ^ n.toNat)
def raven_shr_raw_u16 (a : UInt16) (n : Int) : UInt16 := raven_ofint_u16 ((a.toNat : Int) / 2 ^ n.toNat)
def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_add_u32 (a b : UInt32) : Except RavenFault UInt32 := if a.toNat + b.toNat < 4294967296 then .ok (a + b) else .error .Overflow
def raven_sub_u32 (a b : UInt32) : Except RavenFault UInt32 := if b.toNat ≤ a.toNat then .ok (a - b) else .error .Overflow
def raven_mul_u32 (a b : UInt32) : Except RavenFault UInt32 := if a.toNat * b.toNat < 4294967296 then .ok (a * b) else .error .Overflow
def raven_shl_raw_u32 (a : UInt32) (n : Int) : UInt32 := raven_ofint_u32 ((a.toNat : Int) * 2 ^ n.toNat)
def raven_shr_raw_u32 (a : UInt32) (n : Int) : UInt32 := raven_ofint_u32 ((a.toNat : Int) / 2 ^ n.toNat)
def raven_len_u32 (n : Nat) : Except RavenFault UInt32 := if n ≤ 4294967295 then .ok (UInt32.ofNat n) else .error .Len_Overflow
def raven_ofint_u64 (i : Int) : UInt64 := UInt64.ofNat (i % 18446744073709551616).toNat
def raven_add_u64 (a b : UInt64) : Except RavenFault UInt64 := if a.toNat + b.toNat < 18446744073709551616 then .ok (a + b) else .error .Overflow
def raven_sub_u64 (a b : UInt64) : Except RavenFault UInt64 := if b.toNat ≤ a.toNat then .ok (a - b) else .error .Overflow
def raven_mul_u64 (a b : UInt64) : Except RavenFault UInt64 := if a.toNat * b.toNat < 18446744073709551616 then .ok (a * b) else .error .Overflow
def raven_shl_raw_u64 (a : UInt64) (n : Int) : UInt64 := raven_ofint_u64 ((a.toNat : Int) * 2 ^ n.toNat)
def raven_shr_raw_u64 (a : UInt64) (n : Int) : UInt64 := raven_ofint_u64 ((a.toNat : Int) / 2 ^ n.toNat)
def raven_shl_u64 (a : UInt64) (n : Int) : Except RavenFault UInt64 := if 0 ≤ n ∧ n < 64 then .ok (raven_shl_raw_u64 a n) else .error .Shift_Range
def raven_shr_u64 (a : UInt64) (n : Int) : Except RavenFault UInt64 := if 0 ≤ n ∧ n < 64 then .ok (raven_shr_raw_u64 a n) else .error .Shift_Range
def raven_aget {α : Type} (v : Array α) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB

-- dict.odin:21:1
structure Token where
  lid : UInt16
  rid : UInt16
  cost : UInt16
  value_idx : UInt32
  deriving Repr, DecidableEq, Inhabited

-- dict.odin:29:1
structure Span where
  start : UInt32
  count : UInt32
  deriving Repr, DecidableEq, Inhabited

-- dict.odin:35:1
structure Lookup_Result where
  idx : UInt32
  found : Bool
  deriving Repr, DecidableEq, Inhabited

-- dict.odin:43:1
structure Block_Entry where
  byte_off : UInt32
  aux_base : UInt32
  deriving Repr, DecidableEq, Inhabited

-- dict.odin:49:1
structure Pos_Pair where
  lid : UInt16
  rid : UInt16
  cost_hi : UInt16
  deriving Repr, DecidableEq, Inhabited

-- dict.odin:56:1
structure Compact_Token where
  w0 : UInt32
  w1 : UInt16
  deriving Repr, DecidableEq, Inhabited

-- dict.odin:62:1
structure Compact_Token_Result where
  tok : Token
  ok : Bool
  deriving Repr, DecidableEq, Inhabited

-- dict.odin:68:1
structure Rev_Entry where
  tok_idx : UInt32
  is_last : Bool
  deriving Repr, DecidableEq, Inhabited

-- dict.odin:74:1
structure Leader_Span where
  off : UInt32
  u_end : UInt32
  ok : Bool
  deriving Repr, DecidableEq, Inhabited

def MAX_POS_COUNT : UInt32 := (2672 : UInt32)
def MAX_COST : UInt16 := (32767 : UInt16)
def MAX_POOL_BYTES : UInt32 := (67108864 : UInt32)
def MAX_SLOTS : UInt32 := (4194304 : UInt32)
def MAX_ENTRIES : UInt32 := (4194304 : UInt32)
def COMPACT_BLOCK_SIZE : UInt32 := (32 : UInt32)
def MAX_POS_PAIRS : UInt32 := (16384 : UInt32)
def MAX_COMPACT_VALUES : UInt32 := (1048576 : UInt32)
def MAX_COMPACT_TOKENS : UInt32 := (8388608 : UInt32)
def FNV_OFFSET_BASIS : UInt32 := (2166136261 : UInt32)
def FNV_PRIME : UInt64 := (16777619 : UInt64)

def key_hash__loop0_measure (key : (Array UInt8)) (n : UInt32) (acc : UInt32) (i : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (i.toNat : Int))
def key_hash__loop0_m (key : (Array UInt8)) (n : UInt32) (acc : UInt32) (i : UInt32) : Nat := match key_hash__loop0_measure key n acc i with | .ok v => v.toNat | .error _ => 0

def key_hash__loop0_body (key : (Array UInt8)) (n : UInt32) (acc : UInt32) (i : UInt32) : Except RavenFault (Nat × (Option UInt32) × UInt32 × UInt32) := do
  let mut acc := acc
  let mut i := i
  let mut x : UInt32 ← (do let x2 ← (do let x1 ← (raven_aget key (i.toNat : Int)); pure (raven_ofint_u32 (x1.toNat : Int))); pure (acc ^^^ x2))
  let mut prod : UInt64 ← (raven_mul_u64 (raven_ofint_u64 (x.toNat : Int)) (16777619 : UInt64))
  acc := (raven_ofint_u32 ((prod &&& (4294967295 : UInt64)).toNat : Int))
  let t3 ← (raven_add_u32 i (1 : UInt32))
  i := t3
  return (0, none, acc, i)

def key_hash__loop0 (key : (Array UInt8)) (n : UInt32) (acc : UInt32) (i : UInt32) : Except RavenFault ((Option UInt32) × UInt32 × UInt32) :=
  let raven_mc : Nat := key_hash__loop0_m key n acc i
  do
    let mut acc := acc
    let mut i := i
    if !(decide (i < n)) then
      return (none, acc, i)
    let raven_mcur ← key_hash__loop0_measure key n acc i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← key_hash__loop0_body key n acc i
    acc := raven_tb.2.2.1
    i := raven_tb.2.2.2
    let raven_mr := key_hash__loop0_measure key n acc i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : key_hash__loop0_m key n acc i < raven_mc then
      key_hash__loop0 key n acc i
    else
      if (decide (i < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, acc, i)
termination_by key_hash__loop0_m key n acc i
decreasing_by all_goals exact h

-- dict.odin:83:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:84:7: Len_In_Range (u32)
-- fault site dict.odin:88:18: No_Overflow (u32)
-- fault site dict.odin:89:18: Index_In_Bounds (u8)
-- fault site dict.odin:90:11: No_Overflow (u64)
-- fault site dict.odin:92:3: No_Overflow (u32)
def key_hash (key : (Array UInt8)) : Except RavenFault UInt32 := do
  let mut n : UInt32 ← (raven_len_u32 key.size)
  let mut acc : UInt32 := (2166136261 : UInt32)
  let mut i : UInt32 := (0 : UInt32)
  let t4 ← key_hash__loop0 key n acc i
  acc := t4.2.1
  i := t4.2.2
  return acc
-- proof obligation: a call of key_hash does not fault
def key_hash_no_fault (key : (Array UInt8)) : Prop := (_root_.Dict.key_hash key).toBool = true

def key_equal__loop0_measure (pool : (Array UInt8)) (off : UInt32) (query : (Array UInt8)) (qlen : UInt32) (i : UInt32) : Except RavenFault Int := pure ((qlen.toNat : Int) - (i.toNat : Int))
def key_equal__loop0_m (pool : (Array UInt8)) (off : UInt32) (query : (Array UInt8)) (qlen : UInt32) (i : UInt32) : Nat := match key_equal__loop0_measure pool off query qlen i with | .ok v => v.toNat | .error _ => 0

def key_equal__loop0_body (pool : (Array UInt8)) (off : UInt32) (query : (Array UInt8)) (qlen : UInt32) (i : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32) := do
  let mut i := i
  let t7 ← (do let x5 ← (do let x4 ← (do let x3 ← (raven_add_u32 off i); pure (x3.toNat : Int)); (raven_aget pool x4)); let x6 ← (raven_aget query (i.toNat : Int)); pure (decide (x5 ≠ x6)))
  if t7 then
    return (2, (some false), i)
  let t8 ← (raven_add_u32 i (1 : UInt32))
  i := t8
  return (0, none, i)

def key_equal__loop0 (pool : (Array UInt8)) (off : UInt32) (query : (Array UInt8)) (qlen : UInt32) (i : UInt32) : Except RavenFault ((Option Bool) × UInt32) :=
  let raven_mc : Nat := key_equal__loop0_m pool off query qlen i
  do
    let mut i := i
    if !(decide (i < qlen)) then
      return (none, i)
    let raven_mcur ← key_equal__loop0_measure pool off query qlen i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← key_equal__loop0_body pool off query qlen i
    i := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, i)
    let raven_mr := key_equal__loop0_measure pool off query qlen i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : key_equal__loop0_m pool off query qlen i < raven_mc then
      key_equal__loop0 pool off query qlen i
    else
      if (decide (i < qlen)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, i)
termination_by key_equal__loop0_m pool off query qlen i
decreasing_by all_goals exact h

-- dict.odin:99:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:100:10: Len_In_Range (u32)
-- fault site dict.odin:104:5: No_Overflow (u32)
-- fault site dict.odin:109:18: No_Overflow (u32)
-- fault site dict.odin:110:6: Index_In_Bounds (u8)
-- fault site dict.odin:110:11: No_Overflow (u32)
-- fault site dict.odin:110:23: Index_In_Bounds (u8)
-- fault site dict.odin:113:3: No_Overflow (u32)
def key_equal (pool : (Array UInt8)) (off : UInt32) (u_end : UInt32) (query : (Array UInt8)) : Except RavenFault Bool := do
  let mut qlen : UInt32 ← (raven_len_u32 query.size)
  if (decide (u_end < off)) then
    return false
  let t2 ← (do let x1 ← (raven_sub_u32 u_end off); pure (decide (x1 ≠ qlen)))
  if t2 then
    return false
  let mut i : UInt32 := (0 : UInt32)
  let t9 ← key_equal__loop0 pool off query qlen i
  i := t9.2
  if let some raven_r := t9.1 then
    return raven_r
  return true
-- proof obligation: a call of key_equal does not fault
def key_equal_no_fault (pool : (Array UInt8)) (off : UInt32) (u_end : UInt32) (query : (Array UInt8)) : Prop := (_root_.Dict.key_equal pool off u_end query).toBool = true

def find_key__loop0_measure (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) (cap : UInt32) (mask : UInt32) (pos : UInt32) (probes : UInt32) : Except RavenFault Int := pure ((cap.toNat : Int) - (probes.toNat : Int))
def find_key__loop0_m (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) (cap : UInt32) (mask : UInt32) (pos : UInt32) (probes : UInt32) : Nat := match find_key__loop0_measure slots offsets pool query cap mask pos probes with | .ok v => v.toNat | .error _ => 0

def find_key__loop0_body (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) (cap : UInt32) (mask : UInt32) (pos : UInt32) (probes : UInt32) : Except RavenFault (Nat × (Option Lookup_Result) × UInt32 × UInt32) := do
  let mut pos := pos
  let mut probes := probes
  let mut slot : UInt32 ← (raven_aget slots (pos.toNat : Int))
  if (decide (slot = (0 : UInt32))) then
    return (2, (some ({ idx := (0 : UInt32), found := false } : Lookup_Result)), pos, probes)
  let mut idx : UInt32 ← (raven_sub_u32 slot (1 : UInt32))
  let t5 ← (do let x3 ← (raven_aget offsets (idx.toNat : Int)); let x4 ← (do let x2 ← (do let x1 ← (raven_add_u32 idx (1 : UInt32)); pure (x1.toNat : Int)); (raven_aget offsets x2)); (_root_.Dict.key_equal pool x3 x4 query))
  if t5 then
    return (2, (some ({ idx := idx, found := true } : Lookup_Result)), pos, probes)
  let t7 ← (do let x6 ← (raven_add_u32 pos (1 : UInt32)); pure (x6 &&& mask))
  pos := t7
  let t8 ← (raven_add_u32 probes (1 : UInt32))
  probes := t8
  return (0, none, pos, probes)

def find_key__loop0 (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) (cap : UInt32) (mask : UInt32) (pos : UInt32) (probes : UInt32) : Except RavenFault ((Option Lookup_Result) × UInt32 × UInt32) :=
  let raven_mc : Nat := find_key__loop0_m slots offsets pool query cap mask pos probes
  do
    let mut pos := pos
    let mut probes := probes
    if !(decide (probes < cap)) then
      return (none, pos, probes)
    let raven_mcur ← find_key__loop0_measure slots offsets pool query cap mask pos probes
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← find_key__loop0_body slots offsets pool query cap mask pos probes
    pos := raven_tb.2.2.1
    probes := raven_tb.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, pos, probes)
    let raven_mr := find_key__loop0_measure slots offsets pool query cap mask pos probes
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : find_key__loop0_m slots offsets pool query cap mask pos probes < raven_mc then
      find_key__loop0 slots offsets pool query cap mask pos probes
    else
      if (decide (probes < cap)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, pos, probes)
termination_by find_key__loop0_m slots offsets pool query cap mask pos probes
decreasing_by all_goals exact h

-- dict.odin:121:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:122:9: Len_In_Range (u32)
-- fault site dict.odin:126:10: No_Overflow (u32)
-- fault site dict.odin:131:18: No_Overflow (u32)
-- fault site dict.odin:132:11: Index_In_Bounds (u32)
-- fault site dict.odin:136:10: No_Overflow (u32)
-- fault site dict.odin:137:22: Index_In_Bounds (u32)
-- fault site dict.odin:137:36: Index_In_Bounds (u32)
-- fault site dict.odin:137:44: No_Overflow (u32)
-- fault site dict.odin:140:10: No_Overflow (u32)
-- fault site dict.odin:141:3: No_Overflow (u32)
def find_key (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) : Except RavenFault Lookup_Result := do
  let mut cap : UInt32 ← (raven_len_u32 slots.size)
  if (decide (cap = (0 : UInt32))) then
    return ({ idx := (0 : UInt32), found := false } : Lookup_Result)
  let mut mask : UInt32 ← (raven_sub_u32 cap (1 : UInt32))
  let mut hash : UInt32 ← (_root_.Dict.key_hash query)
  let mut pos : UInt32 := (hash &&& mask)
  let mut probes : UInt32 := (0 : UInt32)
  let t9 ← find_key__loop0 slots offsets pool query cap mask pos probes
  pos := t9.2.1
  probes := t9.2.2
  if let some raven_r := t9.1 then
    return raven_r
  return ({ idx := (0 : UInt32), found := false } : Lookup_Result)
-- proof obligation: a call of find_key does not fault
def find_key_no_fault (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) : Prop := (_root_.Dict.find_key slots offsets pool query).toBool = true

def find_value__loop0_measure (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) (cap : UInt32) (mask : UInt32) (pos : UInt32) (probes : UInt32) : Except RavenFault Int := pure ((cap.toNat : Int) - (probes.toNat : Int))
def find_value__loop0_m (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) (cap : UInt32) (mask : UInt32) (pos : UInt32) (probes : UInt32) : Nat := match find_value__loop0_measure slots offsets pool query cap mask pos probes with | .ok v => v.toNat | .error _ => 0

def find_value__loop0_body (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) (cap : UInt32) (mask : UInt32) (pos : UInt32) (probes : UInt32) : Except RavenFault (Nat × (Option Lookup_Result) × UInt32 × UInt32) := do
  let mut pos := pos
  let mut probes := probes
  let mut slot : UInt32 ← (raven_aget slots (pos.toNat : Int))
  if (decide (slot = (0 : UInt32))) then
    return (2, (some ({ idx := (0 : UInt32), found := false } : Lookup_Result)), pos, probes)
  let mut idx : UInt32 ← (raven_sub_u32 slot (1 : UInt32))
  let t5 ← (do let x3 ← (raven_aget offsets (idx.toNat : Int)); let x4 ← (do let x2 ← (do let x1 ← (raven_add_u32 idx (1 : UInt32)); pure (x1.toNat : Int)); (raven_aget offsets x2)); (_root_.Dict.key_equal pool x3 x4 query))
  if t5 then
    return (2, (some ({ idx := idx, found := true } : Lookup_Result)), pos, probes)
  let t7 ← (do let x6 ← (raven_add_u32 pos (1 : UInt32)); pure (x6 &&& mask))
  pos := t7
  let t8 ← (raven_add_u32 probes (1 : UInt32))
  probes := t8
  return (0, none, pos, probes)

def find_value__loop0 (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) (cap : UInt32) (mask : UInt32) (pos : UInt32) (probes : UInt32) : Except RavenFault ((Option Lookup_Result) × UInt32 × UInt32) :=
  let raven_mc : Nat := find_value__loop0_m slots offsets pool query cap mask pos probes
  do
    let mut pos := pos
    let mut probes := probes
    if !(decide (probes < cap)) then
      return (none, pos, probes)
    let raven_mcur ← find_value__loop0_measure slots offsets pool query cap mask pos probes
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← find_value__loop0_body slots offsets pool query cap mask pos probes
    pos := raven_tb.2.2.1
    probes := raven_tb.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, pos, probes)
    let raven_mr := find_value__loop0_measure slots offsets pool query cap mask pos probes
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : find_value__loop0_m slots offsets pool query cap mask pos probes < raven_mc then
      find_value__loop0 slots offsets pool query cap mask pos probes
    else
      if (decide (probes < cap)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, pos, probes)
termination_by find_value__loop0_m slots offsets pool query cap mask pos probes
decreasing_by all_goals exact h

-- dict.odin:149:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:150:9: Len_In_Range (u32)
-- fault site dict.odin:154:10: No_Overflow (u32)
-- fault site dict.odin:159:18: No_Overflow (u32)
-- fault site dict.odin:160:11: Index_In_Bounds (u32)
-- fault site dict.odin:164:10: No_Overflow (u32)
-- fault site dict.odin:165:22: Index_In_Bounds (u32)
-- fault site dict.odin:165:36: Index_In_Bounds (u32)
-- fault site dict.odin:165:44: No_Overflow (u32)
-- fault site dict.odin:168:10: No_Overflow (u32)
-- fault site dict.odin:169:3: No_Overflow (u32)
def find_value (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) : Except RavenFault Lookup_Result := do
  let mut cap : UInt32 ← (raven_len_u32 slots.size)
  if (decide (cap = (0 : UInt32))) then
    return ({ idx := (0 : UInt32), found := false } : Lookup_Result)
  let mut mask : UInt32 ← (raven_sub_u32 cap (1 : UInt32))
  let mut hash : UInt32 ← (_root_.Dict.key_hash query)
  let mut pos : UInt32 := (hash &&& mask)
  let mut probes : UInt32 := (0 : UInt32)
  let t9 ← find_value__loop0 slots offsets pool query cap mask pos probes
  pos := t9.2.1
  probes := t9.2.2
  if let some raven_r := t9.1 then
    return raven_r
  return ({ idx := (0 : UInt32), found := false } : Lookup_Result)
-- proof obligation: a call of find_value does not fault
def find_value_no_fault (slots : (Array UInt32)) (offsets : (Array UInt32)) (pool : (Array UInt8)) (query : (Array UInt8)) : Prop := (_root_.Dict.find_value slots offsets pool query).toBool = true

-- dict.odin:176:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:177:7: Len_In_Range (u32)
-- fault site dict.odin:181:16: No_Overflow (u32)
-- fault site dict.odin:184:11: Index_In_Bounds (u32)
-- fault site dict.odin:185:9: Index_In_Bounds (u32)
-- fault site dict.odin:185:20: No_Overflow (u32)
-- fault site dict.odin:189:37: No_Overflow (u32)
def token_span (key_tokens : (Array UInt32)) (key_idx : UInt32) : Except RavenFault Span := do
  let mut n : UInt32 ← (raven_len_u32 key_tokens.size)
  if (decide (n < (2 : UInt32))) then
    return ({ start := (0 : UInt32), count := (0 : UInt32) } : Span)
  let t2 ← (do let x1 ← (raven_sub_u32 n (1 : UInt32)); pure (decide (key_idx ≥ x1)))
  if t2 then
    return ({ start := (0 : UInt32), count := (0 : UInt32) } : Span)
  let mut start : UInt32 ← (raven_aget key_tokens (key_idx.toNat : Int))
  let mut u_end : UInt32 ← (do let x4 ← (do let x3 ← (raven_add_u32 key_idx (1 : UInt32)); pure (x3.toNat : Int)); (raven_aget key_tokens x4))
  if (decide (u_end < start)) then
    return ({ start := (0 : UInt32), count := (0 : UInt32) } : Span)
  let t6 ← (do let x5 ← (raven_sub_u32 u_end start); pure ({ start := start, count := x5 } : Span))
  return t6
-- proof obligation: a call of token_span does not fault
def token_span_no_fault (key_tokens : (Array UInt32)) (key_idx : UInt32) : Prop := (_root_.Dict.token_span key_tokens key_idx).toBool = true

-- dict.odin:194:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:196:7: Shift_In_Range (u64)
-- fault site dict.odin:197:7: Shift_In_Range (u64)
-- fault site dict.odin:198:7: Shift_In_Range (u64)
def pack_token (t : Token) : Except RavenFault UInt64 := do
  let mut a : UInt64 := ((raven_ofint_u64 (t.lid.toNat : Int)) &&& (4095 : UInt64))
  let mut b : UInt64 := (raven_shl_raw_u64 ((raven_ofint_u64 (t.rid.toNat : Int)) &&& (4095 : UInt64)) 12)
  let mut c : UInt64 := (raven_shl_raw_u64 ((raven_ofint_u64 (t.cost.toNat : Int)) &&& (65535 : UInt64)) 24)
  let mut d : UInt64 := (raven_shl_raw_u64 ((raven_ofint_u64 (t.value_idx.toNat : Int)) &&& (16777215 : UInt64)) 40)
  return (((a ||| b) ||| c) ||| d)
-- proof obligation: a call of pack_token does not fault
def pack_token_no_fault (t : Token) : Prop := (_root_.Dict.pack_token t).toBool = true

-- dict.odin:204:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:207:20: Shift_In_Range (u64)
-- fault site dict.odin:208:20: Shift_In_Range (u64)
-- fault site dict.odin:209:20: Shift_In_Range (u64)
def unpack_token (raw : UInt64) : Except RavenFault Token := do
  return ({ lid := (raven_ofint_u16 ((raw &&& (4095 : UInt64)).toNat : Int)), rid := (raven_ofint_u16 (((raven_shr_raw_u64 raw 12) &&& (4095 : UInt64)).toNat : Int)), cost := (raven_ofint_u16 (((raven_shr_raw_u64 raw 24) &&& (65535 : UInt64)).toNat : Int)), value_idx := (raven_ofint_u32 (((raven_shr_raw_u64 raw 40) &&& (16777215 : UInt64)).toNat : Int)) } : Token)
-- proof obligation: a call of unpack_token does not fault
def unpack_token_no_fault (raw : UInt64) : Prop := (_root_.Dict.unpack_token raw).toBool = true

-- dict.odin:215:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:216:9: No_Overflow (u32)
-- fault site dict.odin:216:9: No_Overflow (u32)
-- fault site dict.odin:217:9: Index_In_Bounds (i16)
def edge_cost (conns : (Array Int16)) (pos_count : UInt32) (rid : UInt16) (lid : UInt16) : Except RavenFault Int16 := do
  let mut idx : UInt32 ← (do let x1 ← (raven_mul_u32 (raven_ofint_u32 (rid.toNat : Int)) pos_count); (raven_add_u32 x1 (raven_ofint_u32 (lid.toNat : Int))))
  let t2 ← (raven_aget conns (idx.toNat : Int))
  return t2
-- proof obligation: a call of edge_cost does not fault
def edge_cost_no_fault (conns : (Array Int16)) (pos_count : UInt32) (rid : UInt16) (lid : UInt16) : Prop := (_root_.Dict.edge_cost conns pos_count rid lid).toBool = true

-- dict.odin:222:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:224:7: Shift_In_Range (u32)
-- fault site dict.odin:225:7: Shift_In_Range (u32)
def pack_pos_pair (lid : UInt16) (rid : UInt16) (cost_hi : UInt16) : Except RavenFault UInt32 := do
  let mut a : UInt32 := ((raven_ofint_u32 (lid.toNat : Int)) &&& (4095 : UInt32))
  let mut b : UInt32 := (raven_shl_raw_u32 ((raven_ofint_u32 (rid.toNat : Int)) &&& (4095 : UInt32)) 12)
  let mut c : UInt32 := (raven_shl_raw_u32 ((raven_ofint_u32 (cost_hi.toNat : Int)) &&& (255 : UInt32)) 24)
  return ((a ||| b) ||| c)
-- proof obligation: a call of pack_pos_pair does not fault
def pack_pos_pair_no_fault (lid : UInt16) (rid : UInt16) (cost_hi : UInt16) : Prop := (_root_.Dict.pack_pos_pair lid rid cost_hi).toBool = true

-- dict.odin:231:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:234:18: Shift_In_Range (u32)
-- fault site dict.odin:235:18: Shift_In_Range (u32)
def unpack_pos_pair (raw : UInt32) : Except RavenFault Pos_Pair := do
  return ({ lid := (raven_ofint_u16 ((raw &&& (4095 : UInt32)).toNat : Int)), rid := (raven_ofint_u16 (((raven_shr_raw_u32 raw 12) &&& (4095 : UInt32)).toNat : Int)), cost_hi := (raven_ofint_u16 (((raven_shr_raw_u32 raw 24) &&& (255 : UInt32)).toNat : Int)) } : Pos_Pair)
-- proof obligation: a call of unpack_pos_pair does not fault
def unpack_pos_pair_no_fault (raw : UInt32) : Prop := (_root_.Dict.unpack_pos_pair raw).toBool = true

-- dict.odin:243:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:244:33: Shift_In_Range (u32)
-- fault site dict.odin:245:13: Shift_In_Range (u32)
-- fault site dict.odin:245:38: Shift_In_Range (u16)
def pack_compact_token (value_idx : UInt32) (pair_id : UInt32) (cost_lo : UInt16) : Except RavenFault Compact_Token := do
  let mut w0 : UInt32 := ((value_idx &&& (1048575 : UInt32)) ||| (raven_shl_raw_u32 (pair_id &&& (4095 : UInt32)) 20))
  let mut w1 : UInt16 := ((raven_ofint_u16 (((raven_shr_raw_u32 pair_id 12) &&& (3 : UInt32)).toNat : Int)) ||| (raven_shl_raw_u16 (cost_lo &&& (16383 : UInt16)) 2))
  return ({ w0 := w0, w1 := w1 } : Compact_Token)
-- proof obligation: a call of pack_compact_token does not fault
def pack_compact_token_no_fault (value_idx : UInt32) (pair_id : UInt32) (cost_lo : UInt16) : Prop := (_root_.Dict.pack_compact_token value_idx pair_id cost_lo).toBool = true

-- dict.odin:251:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:253:15: Shift_In_Range (u32)
-- fault site dict.odin:253:37: Shift_In_Range (u32)
-- fault site dict.odin:254:14: Shift_In_Range (u16)
-- fault site dict.odin:255:10: Len_In_Range (u32)
-- fault site dict.odin:259:24: Index_In_Bounds (u32)
-- fault site dict.odin:260:11: Shift_In_Range (u16)
def unpack_compact_token (w0 : UInt32) (w1 : UInt16) (pairs : (Array UInt32)) : Except RavenFault Compact_Token_Result := do
  let mut val_idx : UInt32 := (w0 &&& (1048575 : UInt32))
  let mut pair_id : UInt32 := (((raven_shr_raw_u32 w0 20) &&& (4095 : UInt32)) ||| (raven_shl_raw_u32 ((raven_ofint_u32 (w1.toNat : Int)) &&& (3 : UInt32)) 12))
  let mut cost_lo : UInt16 := ((raven_shr_raw_u16 w1 2) &&& (16383 : UInt16))
  let mut plen : UInt32 ← (raven_len_u32 pairs.size)
  if (decide (pair_id ≥ plen)) then
    return ({ tok := ({ lid := (0 : UInt16), rid := (0 : UInt16), cost := (0 : UInt16), value_idx := (0 : UInt32) } : Token), ok := false } : Compact_Token_Result)
  let mut pp : Pos_Pair ← (do let x1 ← (raven_aget pairs (pair_id.toNat : Int)); (_root_.Dict.unpack_pos_pair x1))
  let mut cost : UInt16 := ((raven_shl_raw_u16 pp.cost_hi 14) ||| cost_lo)
  return ({ tok := ({ lid := pp.lid, rid := pp.rid, cost := cost, value_idx := val_idx } : Token), ok := true } : Compact_Token_Result)
-- proof obligation: a call of unpack_compact_token does not fault
def unpack_compact_token_no_fault (w0 : UInt32) (w1 : UInt16) (pairs : (Array UInt32)) : Prop := (_root_.Dict.unpack_compact_token w0 w1 pairs).toBool = true

-- dict.odin:274:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def pack_u24_rev (tok_idx : UInt32) (is_last : Bool) : Except RavenFault UInt32 := do
  let mut v : UInt32 := (tok_idx &&& (8388607 : UInt32))
  if is_last then
    v := (v ||| (8388608 : UInt32))
  return v
-- proof obligation: a call of pack_u24_rev does not fault
def pack_u24_rev_no_fault (tok_idx : UInt32) (is_last : Bool) : Prop := (_root_.Dict.pack_u24_rev tok_idx is_last).toBool = true

-- dict.odin:284:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def unpack_u24_rev (raw : UInt32) : Except RavenFault Rev_Entry := do
  return ({ tok_idx := (raw &&& (8388607 : UInt32)), is_last := (decide ((raw &&& (8388608 : UInt32)) ≠ (0 : UInt32))) } : Rev_Entry)
-- proof obligation: a call of unpack_u24_rev does not fault
def unpack_u24_rev_no_fault (raw : UInt32) : Prop := (_root_.Dict.unpack_u24_rev raw).toBool = true

def bytes_cmp__loop0_measure (pool : (Array UInt8)) (off : UInt32) (query : (Array UInt8)) (n : UInt32) (i : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (i.toNat : Int))
def bytes_cmp__loop0_m (pool : (Array UInt8)) (off : UInt32) (query : (Array UInt8)) (n : UInt32) (i : UInt32) : Nat := match bytes_cmp__loop0_measure pool off query n i with | .ok v => v.toNat | .error _ => 0

def bytes_cmp__loop0_body (pool : (Array UInt8)) (off : UInt32) (query : (Array UInt8)) (n : UInt32) (i : UInt32) : Except RavenFault (Nat × (Option Int32) × UInt32) := do
  let mut i := i
  let mut a : UInt8 ← (do let x2 ← (do let x1 ← (raven_add_u32 off i); pure (x1.toNat : Int)); (raven_aget pool x2))
  let mut b : UInt8 ← (raven_aget query (i.toNat : Int))
  if (decide (a < b)) then
    return (2, (some (-1 : Int32)), i)
  if (decide (a > b)) then
    return (2, (some (1 : Int32)), i)
  let t3 ← (raven_add_u32 i (1 : UInt32))
  i := t3
  return (0, none, i)

def bytes_cmp__loop0 (pool : (Array UInt8)) (off : UInt32) (query : (Array UInt8)) (n : UInt32) (i : UInt32) : Except RavenFault ((Option Int32) × UInt32) :=
  let raven_mc : Nat := bytes_cmp__loop0_m pool off query n i
  do
    let mut i := i
    if !(decide (i < n)) then
      return (none, i)
    let raven_mcur ← bytes_cmp__loop0_measure pool off query n i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← bytes_cmp__loop0_body pool off query n i
    i := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, i)
    let raven_mr := bytes_cmp__loop0_measure pool off query n i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : bytes_cmp__loop0_m pool off query n i < raven_mc then
      bytes_cmp__loop0 pool off query n i
    else
      if (decide (i < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, i)
termination_by bytes_cmp__loop0_m pool off query n i
decreasing_by all_goals exact h

-- dict.odin:294:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:298:10: No_Overflow (u32)
-- fault site dict.odin:299:10: Len_In_Range (u32)
-- fault site dict.odin:306:18: No_Overflow (u32)
-- fault site dict.odin:307:8: Index_In_Bounds (u8)
-- fault site dict.odin:307:13: No_Overflow (u32)
-- fault site dict.odin:308:8: Index_In_Bounds (u8)
-- fault site dict.odin:315:3: No_Overflow (u32)
def bytes_cmp (pool : (Array UInt8)) (off : UInt32) (u_end : UInt32) (query : (Array UInt8)) : Except RavenFault Int32 := do
  if (decide (u_end < off)) then
    return (-1 : Int32)
  let mut plen : UInt32 ← (raven_sub_u32 u_end off)
  let mut qlen : UInt32 ← (raven_len_u32 query.size)
  let mut n : UInt32 := plen
  if (decide (qlen < n)) then
    n := qlen
  let mut i : UInt32 := (0 : UInt32)
  let t4 ← bytes_cmp__loop0 pool off query n i
  i := t4.2
  if let some raven_r := t4.1 then
    return raven_r
  if (decide (plen < qlen)) then
    return (-1 : Int32)
  if (decide (plen > qlen)) then
    return (1 : Int32)
  return (0 : Int32)
-- proof obligation: a call of bytes_cmp does not fault
def bytes_cmp_no_fault (pool : (Array UInt8)) (off : UInt32) (u_end : UInt32) (query : (Array UInt8)) : Prop := (_root_.Dict.bytes_cmp pool off u_end query).toBool = true

-- dict.odin:328:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:329:10: Len_In_Range (u32)
-- fault site dict.odin:333:8: Index_In_Bounds (u8)
-- fault site dict.odin:334:9: No_Overflow (u32)
-- fault site dict.odin:339:6: No_Overflow (u32)
-- fault site dict.odin:342:13: Index_In_Bounds (u8)
-- fault site dict.odin:343:13: Index_In_Bounds (u8)
-- fault site dict.odin:343:20: No_Overflow (u32)
-- fault site dict.odin:344:16: Shift_In_Range (u32)
-- fault site dict.odin:345:3: No_Overflow (u32)
-- fault site dict.odin:347:12: No_Overflow (u32)
-- fault site dict.odin:350:38: No_Overflow (u32)
def read_leader_span (blocks : (Array UInt8)) (start_off : UInt32) (end_off : UInt32) : Except RavenFault Leader_Span := do
  let mut blen : UInt32 ← (raven_len_u32 blocks.size)
  if ((decide (start_off ≥ end_off)) || (decide (end_off > blen))) then
    return ({ off := (0 : UInt32), u_end := (0 : UInt32), ok := false } : Leader_Span)
  let mut b0 : UInt8 ← (raven_aget blocks (start_off.toNat : Int))
  let mut pos : UInt32 ← (raven_add_u32 start_off (1 : UInt32))
  let mut slen : UInt32 := (0 : UInt32)
  if (decide (b0 < (255 : UInt8))) then
    slen := (raven_ofint_u32 (b0.toNat : Int))
  else
    let t2 ← (do let x1 ← (raven_sub_u32 end_off pos); pure (decide (x1 < (2 : UInt32))))
    if t2 then
      return ({ off := (0 : UInt32), u_end := (0 : UInt32), ok := false } : Leader_Span)
    let mut lo : UInt32 ← (do let x3 ← (raven_aget blocks (pos.toNat : Int)); pure (raven_ofint_u32 (x3.toNat : Int)))
    let mut hi : UInt32 ← (do let x6 ← (do let x5 ← (do let x4 ← (raven_add_u32 pos (1 : UInt32)); pure (x4.toNat : Int)); (raven_aget blocks x5)); pure (raven_ofint_u32 (x6.toNat : Int)))
    slen := (lo ||| (raven_shl_raw_u32 hi 8))
    let t7 ← (raven_add_u32 pos (2 : UInt32))
    pos := t7
  let t9 ← (do let x8 ← (raven_sub_u32 end_off pos); pure (decide (slen > x8)))
  if t9 then
    return ({ off := (0 : UInt32), u_end := (0 : UInt32), ok := false } : Leader_Span)
  let t11 ← (do let x10 ← (raven_add_u32 pos slen); pure ({ off := pos, u_end := x10, ok := true } : Leader_Span))
  return t11
-- proof obligation: a call of read_leader_span does not fault
def read_leader_span_no_fault (blocks : (Array UInt8)) (start_off : UInt32) (end_off : UInt32) : Prop := (_root_.Dict.read_leader_span blocks start_off end_off).toBool = true

def find_compact_block__loop0_measure (blocks : (Array UInt8)) (dir : (Array Block_Entry)) (query : (Array UInt8)) (lo : UInt32) (hi : UInt32) : Except RavenFault Int := pure ((hi.toNat : Int) - (lo.toNat : Int))
def find_compact_block__loop0_m (blocks : (Array UInt8)) (dir : (Array Block_Entry)) (query : (Array UInt8)) (lo : UInt32) (hi : UInt32) : Nat := match find_compact_block__loop0_measure blocks dir query lo hi with | .ok v => v.toNat | .error _ => 0

def find_compact_block__loop0_body (blocks : (Array UInt8)) (dir : (Array Block_Entry)) (query : (Array UInt8)) (lo : UInt32) (hi : UInt32) : Except RavenFault (Nat × (Option Lookup_Result) × UInt32 × UInt32) := do
  let mut lo := lo
  let mut hi := hi
  let mut mid : UInt32 ← (do let x2 ← (do let x1 ← (raven_sub_u32 hi lo); pure (x1 / (2 : UInt32))); (raven_add_u32 lo x2))
  let mut bs : UInt32 ← (do let x3 ← (raven_aget dir (mid.toNat : Int)); pure x3.byte_off)
  let mut be : UInt32 ← (do let x6 ← (do let x5 ← (do let x4 ← (raven_add_u32 mid (1 : UInt32)); pure (x4.toNat : Int)); (raven_aget dir x5)); pure x6.byte_off)
  let mut ldr : Leader_Span ← (_root_.Dict.read_leader_span blocks bs be)
  if (!ldr.ok) then
    return (2, (some ({ idx := (0 : UInt32), found := false } : Lookup_Result)), lo, hi)
  let t8 ← (do let x7 ← (_root_.Dict.bytes_cmp blocks ldr.off ldr.u_end query); pure (decide (x7 ≤ (0 : Int32))))
  if t8 then
    let t9 ← (raven_add_u32 mid (1 : UInt32))
    lo := t9
  else
    hi := mid
  return (0, none, lo, hi)

def find_compact_block__loop0 (blocks : (Array UInt8)) (dir : (Array Block_Entry)) (query : (Array UInt8)) (lo : UInt32) (hi : UInt32) : Except RavenFault ((Option Lookup_Result) × UInt32 × UInt32) :=
  let raven_mc : Nat := find_compact_block__loop0_m blocks dir query lo hi
  do
    let mut lo := lo
    let mut hi := hi
    if !(decide (lo < hi)) then
      return (none, lo, hi)
    let raven_mcur ← find_compact_block__loop0_measure blocks dir query lo hi
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← find_compact_block__loop0_body blocks dir query lo hi
    lo := raven_tb.2.2.1
    hi := raven_tb.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, lo, hi)
    let raven_mr := find_compact_block__loop0_measure blocks dir query lo hi
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : find_compact_block__loop0_m blocks dir query lo hi < raven_mc then
      find_compact_block__loop0 blocks dir query lo hi
    else
      if (decide (lo < hi)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, lo, hi)
termination_by find_compact_block__loop0_m blocks dir query lo hi
decreasing_by all_goals exact h

-- dict.odin:356:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:357:10: Len_In_Range (u32)
-- fault site dict.odin:361:14: No_Overflow (u32)
-- fault site dict.odin:365:18: No_Overflow (u32)
-- fault site dict.odin:366:10: No_Overflow (u32)
-- fault site dict.odin:366:15: Div_Nonzero (u32)
-- fault site dict.odin:366:16: No_Overflow (u32)
-- fault site dict.odin:367:9: Index_In_Bounds (Block_Entry)
-- fault site dict.odin:368:9: Index_In_Bounds (Block_Entry)
-- fault site dict.odin:368:13: No_Overflow (u32)
-- fault site dict.odin:374:9: No_Overflow (u32)
-- fault site dict.odin:382:29: No_Overflow (u32)
def find_compact_block (blocks : (Array UInt8)) (dir : (Array Block_Entry)) (query : (Array UInt8)) : Except RavenFault Lookup_Result := do
  let mut dlen : UInt32 ← (raven_len_u32 dir.size)
  if (decide (dlen < (2 : UInt32))) then
    return ({ idx := (0 : UInt32), found := false } : Lookup_Result)
  let mut n_blocks : UInt32 ← (raven_sub_u32 dlen (1 : UInt32))
  let mut lo : UInt32 := (0 : UInt32)
  let mut hi : UInt32 := n_blocks
  let t10 ← find_compact_block__loop0 blocks dir query lo hi
  lo := t10.2.1
  hi := t10.2.2
  if let some raven_r := t10.1 then
    return raven_r
  if (decide (lo = (0 : UInt32))) then
    return ({ idx := (0 : UInt32), found := false } : Lookup_Result)
  let t12 ← (do let x11 ← (raven_sub_u32 lo (1 : UInt32)); pure ({ idx := x11, found := true } : Lookup_Result))
  return t12
-- proof obligation: a call of find_compact_block does not fault
def find_compact_block_no_fault (blocks : (Array UInt8)) (dir : (Array Block_Entry)) (query : (Array UInt8)) : Prop := (_root_.Dict.find_compact_block blocks dir query).toBool = true

def find_token_block__loop0_measure (dir : (Array Block_Entry)) (tok_idx : UInt32) (lo : UInt32) (hi : UInt32) : Except RavenFault Int := pure ((hi.toNat : Int) - (lo.toNat : Int))
def find_token_block__loop0_m (dir : (Array Block_Entry)) (tok_idx : UInt32) (lo : UInt32) (hi : UInt32) : Nat := match find_token_block__loop0_measure dir tok_idx lo hi with | .ok v => v.toNat | .error _ => 0

def find_token_block__loop0_body (dir : (Array Block_Entry)) (tok_idx : UInt32) (lo : UInt32) (hi : UInt32) : Except RavenFault (Nat × (Option Lookup_Result) × UInt32 × UInt32) := do
  let mut lo := lo
  let mut hi := hi
  let mut mid : UInt32 ← (do let x8 ← (do let x7 ← (raven_sub_u32 hi lo); pure (x7 / (2 : UInt32))); (raven_add_u32 lo x8))
  let t13 ← (do let x12 ← (do let x11 ← (do let x10 ← (do let x9 ← (raven_add_u32 mid (1 : UInt32)); pure (x9.toNat : Int)); (raven_aget dir x10)); pure x11.aux_base); pure (decide (x12 ≤ tok_idx)))
  if t13 then
    let t14 ← (raven_add_u32 mid (1 : UInt32))
    lo := t14
  else
    hi := mid
  return (0, none, lo, hi)

def find_token_block__loop0 (dir : (Array Block_Entry)) (tok_idx : UInt32) (lo : UInt32) (hi : UInt32) : Except RavenFault ((Option Lookup_Result) × UInt32 × UInt32) :=
  let raven_mc : Nat := find_token_block__loop0_m dir tok_idx lo hi
  do
    let mut lo := lo
    let mut hi := hi
    if !(decide (lo < hi)) then
      return (none, lo, hi)
    let raven_mcur ← find_token_block__loop0_measure dir tok_idx lo hi
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← find_token_block__loop0_body dir tok_idx lo hi
    lo := raven_tb.2.2.1
    hi := raven_tb.2.2.2
    let raven_mr := find_token_block__loop0_measure dir tok_idx lo hi
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : find_token_block__loop0_m dir tok_idx lo hi < raven_mc then
      find_token_block__loop0 dir tok_idx lo hi
    else
      if (decide (lo < hi)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, lo, hi)
termination_by find_token_block__loop0_m dir tok_idx lo hi
decreasing_by all_goals exact h

-- dict.odin:387:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:388:10: Len_In_Range (u32)
-- fault site dict.odin:392:14: No_Overflow (u32)
-- fault site dict.odin:393:15: Index_In_Bounds (Block_Entry)
-- fault site dict.odin:393:45: Index_In_Bounds (Block_Entry)
-- fault site dict.odin:399:18: No_Overflow (u32)
-- fault site dict.odin:400:10: No_Overflow (u32)
-- fault site dict.odin:400:15: Div_Nonzero (u32)
-- fault site dict.odin:400:16: No_Overflow (u32)
-- fault site dict.odin:401:6: Index_In_Bounds (Block_Entry)
-- fault site dict.odin:401:10: No_Overflow (u32)
-- fault site dict.odin:402:9: No_Overflow (u32)
def find_token_block (dir : (Array Block_Entry)) (tok_idx : UInt32) : Except RavenFault Lookup_Result := do
  let mut dlen : UInt32 ← (raven_len_u32 dir.size)
  if (decide (dlen < (2 : UInt32))) then
    return ({ idx := (0 : UInt32), found := false } : Lookup_Result)
  let mut n_blocks : UInt32 ← (raven_sub_u32 dlen (1 : UInt32))
  let t6 ← (do let x5 ← (do let x2 ← (do let x1 ← (raven_aget dir ((0 : UInt32).toNat : Int)); pure x1.aux_base); pure (decide (tok_idx < x2))); (if x5 then pure true else (do let x4 ← (do let x3 ← (raven_aget dir (n_blocks.toNat : Int)); pure x3.aux_base); pure (decide (tok_idx ≥ x4)))))
  if t6 then
    return ({ idx := (0 : UInt32), found := false } : Lookup_Result)
  let mut lo : UInt32 := (0 : UInt32)
  let mut hi : UInt32 := n_blocks
  let t15 ← find_token_block__loop0 dir tok_idx lo hi
  lo := t15.2.1
  hi := t15.2.2
  return ({ idx := lo, found := true } : Lookup_Result)
-- proof obligation: a call of find_token_block does not fault
def find_token_block_no_fault (dir : (Array Block_Entry)) (tok_idx : UInt32) : Prop := (_root_.Dict.find_token_block dir tok_idx).toBool = true

-- dict.odin:412:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:413:7: No_Overflow (u64)
-- fault site dict.odin:413:36: Shift_In_Range (u64)
-- fault site dict.odin:414:6: No_Overflow (u64)
-- fault site dict.odin:414:35: Shift_In_Range (u64)
-- fault site dict.odin:415:7: No_Overflow (u64)
-- fault site dict.odin:415:12: Shift_In_Range (u64)
-- fault site dict.odin:416:6: No_Overflow (u64)
-- fault site dict.odin:416:11: Shift_In_Range (u64)
-- fault site dict.odin:417:6: No_Overflow (u64)
-- fault site dict.odin:417:11: Shift_In_Range (u64)
-- fault site dict.odin:418:6: No_Overflow (u64)
-- fault site dict.odin:418:11: Shift_In_Range (u64)
def popcount64 (x : UInt64) : Except RavenFault UInt32 := do
  let mut v : UInt64 ← (raven_add_u64 (x &&& (6148914691236517205 : UInt64)) ((raven_shr_raw_u64 x 1) &&& (6148914691236517205 : UInt64)))
  let t1 ← (raven_add_u64 (v &&& (3689348814741910323 : UInt64)) ((raven_shr_raw_u64 v 2) &&& (3689348814741910323 : UInt64)))
  v := t1
  let t3 ← (do let x2 ← (raven_add_u64 v (raven_shr_raw_u64 v 4)); pure (x2 &&& (1085102592571150095 : UInt64)))
  v := t3
  let t4 ← (raven_add_u64 v (raven_shr_raw_u64 v 8))
  v := t4
  let t5 ← (raven_add_u64 v (raven_shr_raw_u64 v 16))
  v := t5
  let t6 ← (raven_add_u64 v (raven_shr_raw_u64 v 32))
  v := t6
  return (raven_ofint_u32 ((v &&& (127 : UInt64)).toNat : Int))
-- proof obligation: a call of popcount64 does not fault
def popcount64_no_fault (x : UInt64) : Prop := (_root_.Dict.popcount64 x).toBool = true

def edge_cost_compact__loop0_measure (mask : (Array UInt64)) (word_idx : UInt32) (row_w : UInt32) (rank : UInt32) (wi : UInt32) : Except RavenFault Int := pure ((word_idx.toNat : Int) - (wi.toNat : Int))
def edge_cost_compact__loop0_m (mask : (Array UInt64)) (word_idx : UInt32) (row_w : UInt32) (rank : UInt32) (wi : UInt32) : Nat := match edge_cost_compact__loop0_measure mask word_idx row_w rank wi with | .ok v => v.toNat | .error _ => 0

def edge_cost_compact__loop0_body (mask : (Array UInt64)) (word_idx : UInt32) (row_w : UInt32) (rank : UInt32) (wi : UInt32) : Except RavenFault (Nat × (Option Int16) × UInt32 × UInt32) := do
  let mut rank := rank
  let mut wi := wi
  let t15 ← (do let x14 ← (do let x13 ← (do let x12 ← (do let x11 ← (raven_add_u32 row_w wi); pure (x11.toNat : Int)); (raven_aget mask x12)); (_root_.Dict.popcount64 x13)); (raven_add_u32 rank x14))
  rank := t15
  let t16 ← (raven_add_u32 wi (1 : UInt32))
  wi := t16
  return (0, none, rank, wi)

def edge_cost_compact__loop0 (mask : (Array UInt64)) (word_idx : UInt32) (row_w : UInt32) (rank : UInt32) (wi : UInt32) : Except RavenFault ((Option Int16) × UInt32 × UInt32) :=
  let raven_mc : Nat := edge_cost_compact__loop0_m mask word_idx row_w rank wi
  do
    let mut rank := rank
    let mut wi := wi
    if !(decide (wi < word_idx)) then
      return (none, rank, wi)
    let raven_mcur ← edge_cost_compact__loop0_measure mask word_idx row_w rank wi
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← edge_cost_compact__loop0_body mask word_idx row_w rank wi
    rank := raven_tb.2.2.1
    wi := raven_tb.2.2.2
    let raven_mr := edge_cost_compact__loop0_measure mask word_idx row_w rank wi
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : edge_cost_compact__loop0_m mask word_idx row_w rank wi < raven_mc then
      edge_cost_compact__loop0 mask word_idx row_w rank wi
    else
      if (decide (wi < word_idx)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, rank, wi)
termination_by edge_cost_compact__loop0_m mask word_idx row_w rank wi
decreasing_by all_goals exact h

-- dict.odin:425:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site dict.odin:436:14: Shift_In_Range (u32)
-- fault site dict.odin:438:11: No_Overflow (u32)
-- fault site dict.odin:439:7: Index_In_Bounds (u64)
-- fault site dict.odin:439:12: No_Overflow (u32)
-- fault site dict.odin:440:7: Shift_In_Range (u64)
-- fault site dict.odin:441:10: Index_In_Bounds (i16)
-- fault site dict.odin:443:11: Shift_In_Range (u32)
-- fault site dict.odin:444:14: Index_In_Bounds (u16)
-- fault site dict.odin:444:26: No_Overflow (u32)
-- fault site dict.odin:444:26: No_Overflow (u32)
-- fault site dict.odin:445:13: Shift_In_Range (u32)
-- fault site dict.odin:448:18: No_Overflow (u32)
-- fault site dict.odin:449:3: No_Overflow (u32)
-- fault site dict.odin:449:22: Index_In_Bounds (u64)
-- fault site dict.odin:449:27: No_Overflow (u32)
-- fault site dict.odin:450:3: No_Overflow (u32)
-- fault site dict.odin:452:16: No_Overflow (u64)
-- fault site dict.odin:452:17: Shift_In_Range (u64)
-- fault site dict.odin:453:2: No_Overflow (u32)
-- fault site dict.odin:454:9: No_Overflow (u32)
-- fault site dict.odin:454:9: Index_In_Bounds (u32)
-- fault site dict.odin:455:9: Index_In_Bounds (i16)
def edge_cost_compact (mask : (Array UInt64)) (row_bases : (Array UInt32)) (row_modes : (Array Int16)) (chunk_ranks : (Array UInt16)) (exc_vals : (Array Int16)) (wpr : UInt32) (cpr : UInt32) (rid : UInt16) (lid : UInt16) : Except RavenFault Int16 := do
  let mut word_idx : UInt32 := (raven_shr_raw_u32 (raven_ofint_u32 (lid.toNat : Int)) 6)
  let mut bit_idx : UInt32 := ((raven_ofint_u32 (lid.toNat : Int)) &&& (63 : UInt32))
  let mut row_w : UInt32 ← (raven_mul_u32 (raven_ofint_u32 (rid.toNat : Int)) wpr)
  let mut w : UInt64 ← (do let x2 ← (do let x1 ← (raven_add_u32 row_w word_idx); pure (x1.toNat : Int)); (raven_aget mask x2))
  let t5 ← (do let x4 ← (do let x3 ← (raven_shr_u64 w (bit_idx.toNat : Int)); pure (x3 &&& (1 : UInt64))); pure (decide (x4 = (0 : UInt64))))
  if t5 then
    let t6 ← (raven_aget row_modes (rid.toNat : Int))
    return t6
  let mut chunk : UInt32 := (raven_shr_raw_u32 word_idx 2)
  let mut rank : UInt32 ← (do let x10 ← (do let x9 ← (do let x8 ← (do let x7 ← (raven_mul_u32 (raven_ofint_u32 (rid.toNat : Int)) cpr); (raven_add_u32 x7 chunk)); pure (x8.toNat : Int)); (raven_aget chunk_ranks x9)); pure (raven_ofint_u32 (x10.toNat : Int)))
  let mut w_start : UInt32 := (raven_shl_raw_u32 chunk 2)
  let mut wi : UInt32 := w_start
  let t17 ← edge_cost_compact__loop0 mask word_idx row_w rank wi
  rank := t17.2.1
  wi := t17.2.2
  let mut below_mask : UInt64 ← (do let x18 ← (raven_shl_u64 (1 : UInt64) (bit_idx.toNat : Int)); (raven_sub_u64 x18 (1 : UInt64)))
  let t20 ← (do let x19 ← (_root_.Dict.popcount64 (w &&& below_mask)); (raven_add_u32 rank x19))
  rank := t20
  let mut idx : UInt32 ← (do let x21 ← (raven_aget row_bases (rid.toNat : Int)); (raven_add_u32 x21 rank))
  let t22 ← (raven_aget exc_vals (idx.toNat : Int))
  return t22
-- proof obligation: a call of edge_cost_compact does not fault
def edge_cost_compact_no_fault (mask : (Array UInt64)) (row_bases : (Array UInt32)) (row_modes : (Array Int16)) (chunk_ranks : (Array UInt16)) (exc_vals : (Array Int16)) (wpr : UInt32) (cpr : UInt32) (rid : UInt16) (lid : UInt16) : Prop := (_root_.Dict.edge_cost_compact mask row_bases row_modes chunk_ranks exc_vals wpr cpr rid lid).toBool = true

end Dict

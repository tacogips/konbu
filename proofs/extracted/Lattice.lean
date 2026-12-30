-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: core/lattice
-- source-file: lattice.odin sha256=fd45978cfc5703b4631437dba7084708cce684c8c1dfc40116cecd9b25fb5b4f
-- overflow-default: wrap
-- fragment: advanced
-- check-invariants: false
-- body-sha256: 0529edc8d2caff82748687059eece5cf97026ef6feb950ea5c2c46c38ace02b0
set_option linter.unusedVariables false
namespace Lattice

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
def raven_add_u16 (a b : UInt16) : Except RavenFault UInt16 := if a.toNat + b.toNat < 65536 then .ok (a + b) else .error .Overflow
def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_wrapx_u32 (i : Int) : Int := i % 4294967296
def raven_add_u32 (a b : UInt32) : Except RavenFault UInt32 := if a.toNat + b.toNat < 4294967296 then .ok (a + b) else .error .Overflow
def raven_sub_u32 (a b : UInt32) : Except RavenFault UInt32 := if b.toNat ≤ a.toNat then .ok (a - b) else .error .Overflow
def raven_mul_u32 (a b : UInt32) : Except RavenFault UInt32 := if a.toNat * b.toNat < 4294967296 then .ok (a * b) else .error .Overflow
def raven_len_u32 (n : Nat) : Except RavenFault UInt32 := if n ≤ 4294967295 then .ok (UInt32.ofNat n) else .error .Len_Overflow
def raven_aget {α : Type} (v : Array α) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB
def raven_aset {α : Type} (v : Array α) (i : Int) (x : α) : Except RavenFault (Array α) :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v.set i.toNat x (by omega)) else .error .Index_OOB

-- lattice.odin:30:1
structure Node where
  start : UInt16
  u_end : UInt16
  lid : UInt16
  rid : UInt16
  wcost : UInt16
  value_id : UInt32
  flags : UInt8
  deriving Repr, DecidableEq, Inhabited

-- lattice.odin:40:1
structure Add_Result where
  count : UInt32
  added : Bool
  deriving Repr, DecidableEq, Inhabited

-- lattice.odin:45:1
structure Relax_Result where
  cost : Int32
  prev : UInt32
  improved : Bool
  deriving Repr, DecidableEq, Inhabited

-- lattice.odin:51:1
structure Forward_Result where
  best_cost : Int32
  best_last : UInt32
  reachable : Bool
  deriving Repr, DecidableEq, Inhabited

-- lattice.odin:58:1
structure Heap_Entry where
  f_cost : Int32
  g_cost : Int32
  node_id : UInt32
  parent : UInt32
  depth : UInt16
  deriving Repr, DecidableEq, Inhabited

-- lattice.odin:66:1
structure Heap_Pop_Result where
  entry : Heap_Entry
  size : UInt32
  ok : Bool
  deriving Repr, DecidableEq, Inhabited

-- lattice.odin:73:1
structure Astar_State where
  node_id : UInt32
  parent : UInt32
  depth : UInt16
  deriving Repr, DecidableEq, Inhabited

-- lattice.odin:80:1
structure Next_Best_Result where
  heap_size : UInt32
  state_count : UInt32
  pops : UInt32
  path_len : UInt32
  surf_len : UInt32
  total_cost : Int32
  found : Bool
  deriving Repr, DecidableEq, Inhabited

def MAX_READING : UInt16 := (64 : UInt16)
def MAX_NODES : UInt32 := (4096 : UInt32)
def RESERVED_FALLBACK : UInt32 := (64 : UInt32)
def MAX_REGULAR_NODES : UInt32 := (4032 : UInt32)
def MAX_POS_COUNT : UInt32 := (2672 : UInt32)
def MAX_WORD_COST : UInt16 := (32767 : UInt16)
def MAX_CONN_COST : Int16 := (32767 : Int16)
def MAX_PENALTY : UInt16 := (32767 : UInt16)
def MAX_PATH_COST : Int32 := (6291264 : Int32)
def INF_COST : Int32 := (1000000000 : Int32)
def INVALID_NODE : UInt32 := (4294967295 : UInt32)
def MAX_HEAP : UInt32 := (65536 : UInt32)
def MAX_STATES : UInt32 := (8192 : UInt32)
def MAX_POPS : UInt32 := (5000 : UInt32)
def MAX_SURF_BYTES : UInt32 := (1048576 : UInt32)
def MAX_CAND_BYTES : UInt32 := (1024 : UInt32)
def MAX_SEEN : UInt32 := (64 : UInt32)
def NODE_FLAG_FALLBACK : UInt8 := (1 : UInt8)
def NODE_FLAG_PROTECTED : UInt8 := (2 : UInt8)
def NODE_FLAG_PROPER_NOUN : UInt8 := (4 : UInt8)
def NODE_FLAG_FIXED : UInt8 := (8 : UInt8)

-- lattice.odin:92:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site lattice.odin:97:9: Len_In_Range (u32)
-- fault site lattice.odin:105:28: No_Overflow (u32)
-- fault site lattice.odin:104:2: Index_In_Bounds (u32)
def add_node (nodes : (Array Node)) (count : UInt32) (node : Node) (is_fallback : Bool) : Except RavenFault (Add_Result × (Array Node)) := do
  let mut nodes := nodes
  let mut limit : UInt32 := (4032 : UInt32)
  if is_fallback then
    limit := (4096 : UInt32)
  let mut cap : UInt32 ← (raven_len_u32 nodes.size)
  if (decide (limit > cap)) then
    limit := cap
  if (decide (count ≥ limit)) then
    return (({ count := count, added := false } : Add_Result), nodes)
  let t1 := (count.toNat : Int)
  let t2 ← raven_aget nodes t1
  nodes := (← raven_aset nodes t1 node)
  let t4 ← (do let x3 ← (raven_add_u32 count (1 : UInt32)); pure ({ count := x3, added := true } : Add_Result))
  return (t4, nodes)
-- proof obligation: a call of add_node does not fault
def add_node_no_fault (nodes : (Array Node)) (count : UInt32) (node : Node) (is_fallback : Bool) : Prop := (_root_.Lattice.add_node nodes count node is_fallback).toBool = true

-- lattice.odin:110:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def relax (cur_cost : Int32) (cur_prev : UInt32) (cand_cost : Int32) (cand_prev : UInt32) : Except RavenFault Relax_Result := do
  if (decide (cand_cost < cur_cost)) then
    return ({ cost := cand_cost, prev := cand_prev, improved := true } : Relax_Result)
  return ({ cost := cur_cost, prev := cur_prev, improved := false } : Relax_Result)
-- proof obligation: a call of relax does not fault
def relax_no_fault (cur_cost : Int32) (cur_prev : UInt32) (cand_cost : Int32) (cand_prev : UInt32) : Prop := (_root_.Lattice.relax cur_cost cur_prev cand_cost cand_prev).toBool = true

def forward__loop0_measure (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (fwd_prev : (Array UInt32)) (pos : UInt16) : Except RavenFault Int := pure (((raven_wrapx_u32 (reading_len.toNat : Int)) + (1 : Int)) - (raven_wrapx_u32 (pos.toNat : Int)))
def forward__loop0_m (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (fwd_prev : (Array UInt32)) (pos : UInt16) : Nat := match forward__loop0_measure nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos with | .ok v => v.toNat | .error _ => 0

def forward__loop1_measure (nodes : (Array Node)) (end_offsets : (Array UInt32)) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (fwd_prev : (Array UInt32)) (r_end : UInt32) (r : UInt32) : Except RavenFault Int := pure ((r_end.toNat : Int) - (r.toNat : Int))
def forward__loop1_m (nodes : (Array Node)) (end_offsets : (Array UInt32)) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (fwd_prev : (Array UInt32)) (r_end : UInt32) (r : UInt32) : Nat := match forward__loop1_measure nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r with | .ok v => v.toNat | .error _ => 0

def forward__loop2_measure (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (rn : Node) (best_c : Int32) (best_p : UInt32) (l_end : UInt32) (l : UInt32) : Except RavenFault Int := pure ((l_end.toNat : Int) - (l.toNat : Int))
def forward__loop2_m (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (rn : Node) (best_c : Int32) (best_p : UInt32) (l_end : UInt32) (l : UInt32) : Nat := match forward__loop2_measure nodes conns pos_count fwd_cost rn best_c best_p l_end l with | .ok v => v.toNat | .error _ => 0

def forward__loop2_body (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (rn : Node) (best_c : Int32) (best_p : UInt32) (l_end : UInt32) (l : UInt32) : Except RavenFault (Nat × (Option (Forward_Result × (Array Int32) × (Array UInt32))) × Int32 × UInt32 × UInt32) := do
  let mut best_c := best_c
  let mut best_p := best_p
  let mut l := l
  let mut lc : Int32 ← (raven_aget fwd_cost (l.toNat : Int))
  if (decide (lc < (1000000000 : Int32))) then
    let mut ln : Node ← (raven_aget nodes (l.toNat : Int))
    let mut conn_c_27 : Int32 ← (do let x16 ← (do let x15 ← (do let x14 ← (do let x13 ← (raven_mul_u32 (raven_ofint_u32 (ln.rid.toNat : Int)) pos_count); (raven_add_u32 x13 (raven_ofint_u32 (rn.lid.toNat : Int)))); pure (x14.toNat : Int)); (raven_aget conns x15)); pure (raven_ofint_i32 x16.toInt))
    let mut cand_c_28 : Int32 ← (do let x17 ← (raven_add_i32 lc conn_c_27); (raven_add_i32 x17 (raven_ofint_i32 (rn.wcost.toNat : Int))))
    let mut rr_29 : Relax_Result ← (_root_.Lattice.relax best_c best_p cand_c_28 l)
    best_c := rr_29.cost
    best_p := rr_29.prev
  let t18 ← (raven_add_u32 l (1 : UInt32))
  l := t18
  return (0, none, best_c, best_p, l)

def forward__loop2 (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (rn : Node) (best_c : Int32) (best_p : UInt32) (l_end : UInt32) (l : UInt32) : Except RavenFault ((Option (Forward_Result × (Array Int32) × (Array UInt32))) × Int32 × UInt32 × UInt32) :=
  let raven_mc : Nat := forward__loop2_m nodes conns pos_count fwd_cost rn best_c best_p l_end l
  do
    let mut best_c := best_c
    let mut best_p := best_p
    let mut l := l
    if !(decide (l < l_end)) then
      return (none, best_c, best_p, l)
    let raven_mcur ← forward__loop2_measure nodes conns pos_count fwd_cost rn best_c best_p l_end l
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← forward__loop2_body nodes conns pos_count fwd_cost rn best_c best_p l_end l
    best_c := raven_tb.2.2.1
    best_p := raven_tb.2.2.2.1
    l := raven_tb.2.2.2.2
    let raven_mr := forward__loop2_measure nodes conns pos_count fwd_cost rn best_c best_p l_end l
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : forward__loop2_m nodes conns pos_count fwd_cost rn best_c best_p l_end l < raven_mc then
      forward__loop2 nodes conns pos_count fwd_cost rn best_c best_p l_end l
    else
      if (decide (l < l_end)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, best_c, best_p, l)
termination_by forward__loop2_m nodes conns pos_count fwd_cost rn best_c best_p l_end l
decreasing_by all_goals exact h

def forward__loop1_body (nodes : (Array Node)) (end_offsets : (Array UInt32)) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (fwd_prev : (Array UInt32)) (r_end : UInt32) (r : UInt32) : Except RavenFault (Nat × (Option (Forward_Result × (Array Int32) × (Array UInt32))) × (Array Int32) × (Array UInt32) × UInt32) := do
  let mut fwd_cost := fwd_cost
  let mut fwd_prev := fwd_prev
  let mut r := r
  let mut rn : Node ← (raven_aget nodes (r.toNat : Int))
  let mut best_c : Int32 := (1000000000 : Int32)
  let mut best_p : UInt32 := (4294967295 : UInt32)
  if (decide (rn.start = (0 : UInt16))) then
    let mut conn_c : Int32 ← (do let x6 ← (do let x5 ← (do let x4 ← (do let x3 ← (raven_mul_u32 (raven_ofint_u32 (bos_rid.toNat : Int)) pos_count); (raven_add_u32 x3 (raven_ofint_u32 (rn.lid.toNat : Int)))); pure (x4.toNat : Int)); (raven_aget conns x5)); pure (raven_ofint_i32 x6.toInt))
    let mut pref_c : Int32 ← (do let x9 ← (do let x8 ← (do let x7 ← (raven_mul_u32 (raven_ofint_u32 (rn.lid.toNat : Int)) (2 : UInt32)); pure (x7.toNat : Int)); (raven_aget penalties x8)); pure (raven_ofint_i32 (x9.toNat : Int)))
    let mut cand_c : Int32 ← (do let x10 ← (raven_add_i32 conn_c pref_c); (raven_add_i32 x10 (raven_ofint_i32 (rn.wcost.toNat : Int))))
    let mut rr : Relax_Result ← (_root_.Lattice.relax best_c best_p cand_c (4294967295 : UInt32))
    best_c := rr.cost
    best_p := rr.prev
  else
    let mut l_beg : UInt32 ← (raven_aget end_offsets (rn.start.toNat : Int))
    let mut l_end : UInt32 ← (do let x12 ← (do let x11 ← (raven_add_u16 rn.start (1 : UInt16)); pure (x11.toNat : Int)); (raven_aget end_offsets x12))
    let mut l : UInt32 := l_beg
    let t19 ← forward__loop2 nodes conns pos_count fwd_cost rn best_c best_p l_end l
    best_c := t19.2.1
    best_p := t19.2.2.1
    l := t19.2.2.2
  let t20 := (r.toNat : Int)
  let t21 ← raven_aget fwd_cost t20
  fwd_cost := (← raven_aset fwd_cost t20 best_c)
  let t22 := (r.toNat : Int)
  let t23 ← raven_aget fwd_prev t22
  fwd_prev := (← raven_aset fwd_prev t22 best_p)
  let t24 ← (raven_add_u32 r (1 : UInt32))
  r := t24
  return (0, none, fwd_cost, fwd_prev, r)

def forward__loop1 (nodes : (Array Node)) (end_offsets : (Array UInt32)) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (fwd_prev : (Array UInt32)) (r_end : UInt32) (r : UInt32) : Except RavenFault ((Option (Forward_Result × (Array Int32) × (Array UInt32))) × (Array Int32) × (Array UInt32) × UInt32) :=
  let raven_mc : Nat := forward__loop1_m nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r
  do
    let mut fwd_cost := fwd_cost
    let mut fwd_prev := fwd_prev
    let mut r := r
    if !(decide (r < r_end)) then
      return (none, fwd_cost, fwd_prev, r)
    let raven_mcur ← forward__loop1_measure nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← forward__loop1_body nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r
    fwd_cost := raven_tb.2.2.1
    fwd_prev := raven_tb.2.2.2.1
    r := raven_tb.2.2.2.2
    let raven_mr := forward__loop1_measure nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : forward__loop1_m nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r < raven_mc then
      forward__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r
    else
      if (decide (r < r_end)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, fwd_cost, fwd_prev, r)
termination_by forward__loop1_m nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r
decreasing_by all_goals exact h

def forward__loop0_body (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (fwd_prev : (Array UInt32)) (pos : UInt16) : Except RavenFault (Nat × (Option (Forward_Result × (Array Int32) × (Array UInt32))) × (Array Int32) × (Array UInt32) × UInt16) := do
  let mut fwd_cost := fwd_cost
  let mut fwd_prev := fwd_prev
  let mut pos := pos
  let mut r_beg : UInt32 ← (raven_aget end_offsets (pos.toNat : Int))
  let mut r_end : UInt32 ← (do let x2 ← (do let x1 ← (raven_add_u16 pos (1 : UInt16)); pure (x1.toNat : Int)); (raven_aget end_offsets x2))
  let mut r : UInt32 := r_beg
  let t25 ← forward__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r
  fwd_cost := t25.2.1
  fwd_prev := t25.2.2.1
  r := t25.2.2.2
  let t26 ← (raven_add_u16 pos (1 : UInt16))
  pos := t26
  return (0, none, fwd_cost, fwd_prev, pos)

def forward__loop0 (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (fwd_prev : (Array UInt32)) (pos : UInt16) : Except RavenFault ((Option (Forward_Result × (Array Int32) × (Array UInt32))) × (Array Int32) × (Array UInt32) × UInt16) :=
  let raven_mc : Nat := forward__loop0_m nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos
  do
    let mut fwd_cost := fwd_cost
    let mut fwd_prev := fwd_prev
    let mut pos := pos
    if !(decide (pos ≤ reading_len)) then
      return (none, fwd_cost, fwd_prev, pos)
    let raven_mcur ← forward__loop0_measure nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← forward__loop0_body nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos
    fwd_cost := raven_tb.2.2.1
    fwd_prev := raven_tb.2.2.2.1
    pos := raven_tb.2.2.2.2
    let raven_mr := forward__loop0_measure nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : forward__loop0_m nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos < raven_mc then
      forward__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos
    else
      if (decide (pos ≤ reading_len)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, fwd_cost, fwd_prev, pos)
termination_by forward__loop0_m nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos
decreasing_by all_goals exact h

def forward__loop3_measure (nodes : (Array Node)) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (eos_cost : Int32) (eos_last : UInt32) (u_end : UInt32) (u : UInt32) : Except RavenFault Int := pure ((u_end.toNat : Int) - (u.toNat : Int))
def forward__loop3_m (nodes : (Array Node)) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (eos_cost : Int32) (eos_last : UInt32) (u_end : UInt32) (u : UInt32) : Nat := match forward__loop3_measure nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u with | .ok v => v.toNat | .error _ => 0

def forward__loop3_body (nodes : (Array Node)) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (eos_cost : Int32) (eos_last : UInt32) (u_end : UInt32) (u : UInt32) : Except RavenFault (Nat × (Option (Forward_Result × (Array Int32) × (Array UInt32))) × Int32 × UInt32 × UInt32) := do
  let mut eos_cost := eos_cost
  let mut eos_last := eos_last
  let mut u := u
  let mut uc : Int32 ← (raven_aget fwd_cost (u.toNat : Int))
  if (decide (uc < (1000000000 : Int32))) then
    let mut un : Node ← (raven_aget nodes (u.toNat : Int))
    let mut suff_c : Int32 ← (do let x33 ← (do let x32 ← (do let x31 ← (do let x30 ← (raven_mul_u32 (raven_ofint_u32 (un.rid.toNat : Int)) (2 : UInt32)); (raven_add_u32 x30 (1 : UInt32))); pure (x31.toNat : Int)); (raven_aget penalties x32)); pure (raven_ofint_i32 (x33.toNat : Int)))
    let mut conn_c_38 : Int32 ← (do let x37 ← (do let x36 ← (do let x35 ← (do let x34 ← (raven_mul_u32 (raven_ofint_u32 (un.rid.toNat : Int)) pos_count); (raven_add_u32 x34 (raven_ofint_u32 (eos_lid.toNat : Int)))); pure (x35.toNat : Int)); (raven_aget conns x36)); pure (raven_ofint_i32 x37.toInt))
    let mut cand_c_39 : Int32 ← (do let x38 ← (raven_add_i32 uc suff_c); (raven_add_i32 x38 conn_c_38))
    let mut rr_40 : Relax_Result ← (_root_.Lattice.relax eos_cost eos_last cand_c_39 u)
    eos_cost := rr_40.cost
    eos_last := rr_40.prev
  let t39 ← (raven_add_u32 u (1 : UInt32))
  u := t39
  return (0, none, eos_cost, eos_last, u)

def forward__loop3 (nodes : (Array Node)) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (eos_cost : Int32) (eos_last : UInt32) (u_end : UInt32) (u : UInt32) : Except RavenFault ((Option (Forward_Result × (Array Int32) × (Array UInt32))) × Int32 × UInt32 × UInt32) :=
  let raven_mc : Nat := forward__loop3_m nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u
  do
    let mut eos_cost := eos_cost
    let mut eos_last := eos_last
    let mut u := u
    if !(decide (u < u_end)) then
      return (none, eos_cost, eos_last, u)
    let raven_mcur ← forward__loop3_measure nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← forward__loop3_body nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u
    eos_cost := raven_tb.2.2.1
    eos_last := raven_tb.2.2.2.1
    u := raven_tb.2.2.2.2
    let raven_mr := forward__loop3_measure nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : forward__loop3_m nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u < raven_mc then
      forward__loop3 nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u
    else
      if (decide (u < u_end)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, eos_cost, eos_last, u)
termination_by forward__loop3_m nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u
decreasing_by all_goals exact h

-- lattice.odin:120:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site lattice.odin:141:18: No_Overflow (u32)
-- fault site lattice.odin:141:18: No_Overflow (u32)
-- fault site lattice.odin:142:12: Index_In_Bounds (u32)
-- fault site lattice.odin:143:12: Index_In_Bounds (u32)
-- fault site lattice.odin:143:24: No_Overflow (u16)
-- fault site lattice.odin:146:19: No_Overflow (u32)
-- fault site lattice.odin:147:10: Index_In_Bounds (Node)
-- fault site lattice.odin:151:19: Index_In_Bounds (i16)
-- fault site lattice.odin:151:25: No_Overflow (u32)
-- fault site lattice.odin:151:25: No_Overflow (u32)
-- fault site lattice.odin:152:19: Index_In_Bounds (u16)
-- fault site lattice.odin:152:29: No_Overflow (u32)
-- fault site lattice.odin:153:15: No_Overflow (i32)
-- fault site lattice.odin:153:15: No_Overflow (i32)
-- fault site lattice.odin:158:14: Index_In_Bounds (u32)
-- fault site lattice.odin:159:14: Index_In_Bounds (u32)
-- fault site lattice.odin:159:26: No_Overflow (u16)
-- fault site lattice.odin:162:21: No_Overflow (u32)
-- fault site lattice.odin:163:12: Index_In_Bounds (i32)
-- fault site lattice.odin:165:13: Index_In_Bounds (Node)
-- fault site lattice.odin:166:21: Index_In_Bounds (i16)
-- fault site lattice.odin:166:27: No_Overflow (u32)
-- fault site lattice.odin:166:27: No_Overflow (u32)
-- fault site lattice.odin:167:17: No_Overflow (i32)
-- fault site lattice.odin:167:17: No_Overflow (i32)
-- fault site lattice.odin:172:6: No_Overflow (u32)
-- fault site lattice.odin:177:4: No_Overflow (u32)
-- fault site lattice.odin:179:3: No_Overflow (u16)
-- fault site lattice.odin:184:11: Index_In_Bounds (u32)
-- fault site lattice.odin:185:11: Index_In_Bounds (u32)
-- fault site lattice.odin:185:23: No_Overflow (u16)
-- fault site lattice.odin:188:18: No_Overflow (u32)
-- fault site lattice.odin:189:9: Index_In_Bounds (i32)
-- fault site lattice.odin:191:10: Index_In_Bounds (Node)
-- fault site lattice.odin:192:18: Index_In_Bounds (u16)
-- fault site lattice.odin:192:28: No_Overflow (u32)
-- fault site lattice.odin:192:28: No_Overflow (u32)
-- fault site lattice.odin:193:18: Index_In_Bounds (i16)
-- fault site lattice.odin:193:24: No_Overflow (u32)
-- fault site lattice.odin:193:24: No_Overflow (u32)
-- fault site lattice.odin:194:14: No_Overflow (i32)
-- fault site lattice.odin:194:14: No_Overflow (i32)
-- fault site lattice.odin:199:3: No_Overflow (u32)
-- fault site lattice.odin:175:4: Index_In_Bounds (u32)
-- fault site lattice.odin:176:4: Index_In_Bounds (u32)
def forward (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (start_pos : UInt16) (bos_rid : UInt16) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (fwd_prev : (Array UInt32)) : Except RavenFault (Forward_Result × (Array Int32) × (Array UInt32)) := do
  let mut fwd_cost := fwd_cost
  let mut fwd_prev := fwd_prev
  if (decide (reading_len = (0 : UInt16))) then
    return (({ best_cost := (0 : Int32), best_last := (4294967295 : UInt32), reachable := true } : Forward_Result), fwd_cost, fwd_prev)
  let mut pos : UInt16 := start_pos
  if (decide (pos < (1 : UInt16))) then
    pos := (1 : UInt16)
  let t27 ← forward__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos
  fwd_cost := t27.2.1
  fwd_prev := t27.2.2.1
  pos := t27.2.2.2
  let mut eos_cost : Int32 := (1000000000 : Int32)
  let mut eos_last : UInt32 := (4294967295 : UInt32)
  let mut u_beg : UInt32 ← (raven_aget end_offsets (reading_len.toNat : Int))
  let mut u_end : UInt32 ← (do let x29 ← (do let x28 ← (raven_add_u16 reading_len (1 : UInt16)); pure (x28.toNat : Int)); (raven_aget end_offsets x29))
  let mut u : UInt32 := u_beg
  let t40 ← forward__loop3 nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u
  eos_cost := t40.2.1
  eos_last := t40.2.2.1
  u := t40.2.2.2
  return (({ best_cost := eos_cost, best_last := eos_last, reachable := (decide (eos_last ≠ (4294967295 : UInt32))) } : Forward_Result), fwd_cost, fwd_prev)
-- proof obligation: a call of forward does not fault
def forward_no_fault (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (start_pos : UInt16) (bos_rid : UInt16) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (fwd_prev : (Array UInt32)) : Prop := (_root_.Lattice.forward nodes end_offsets reading_len start_pos bos_rid eos_lid conns penalties pos_count fwd_cost fwd_prev).toBool = true

def feasible__loop0_measure (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (pos : UInt16) : Except RavenFault Int := pure (((raven_wrapx_u32 (reading_len.toNat : Int)) + (1 : Int)) - (raven_wrapx_u32 (pos.toNat : Int)))
def feasible__loop0_m (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (pos : UInt16) : Nat := match feasible__loop0_measure nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos with | .ok v => v.toNat | .error _ => 0

def feasible__loop1_measure (nodes : (Array Node)) (end_offsets : (Array UInt32)) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (r_end : UInt32) (r : UInt32) : Except RavenFault Int := pure ((r_end.toNat : Int) - (r.toNat : Int))
def feasible__loop1_m (nodes : (Array Node)) (end_offsets : (Array UInt32)) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (r_end : UInt32) (r : UInt32) : Nat := match feasible__loop1_measure nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r with | .ok v => v.toNat | .error _ => 0

def feasible__loop2_measure (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (rn : Node) (rc : Int32) (l_end : UInt32) (l : UInt32) : Except RavenFault Int := pure ((l_end.toNat : Int) - (l.toNat : Int))
def feasible__loop2_m (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (rn : Node) (rc : Int32) (l_end : UInt32) (l : UInt32) : Nat := match feasible__loop2_measure nodes conns pos_count fwd_cost rn rc l_end l with | .ok v => v.toNat | .error _ => 0

def feasible__loop2_body (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (rn : Node) (rc : Int32) (l_end : UInt32) (l : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32) := do
  let mut l := l
  let mut lc : Int32 ← (raven_aget fwd_cost (l.toNat : Int))
  if (decide (lc < (1000000000 : Int32))) then
    let mut ln : Node ← (raven_aget nodes (l.toNat : Int))
    let mut conn_c_23 : Int32 ← (do let x18 ← (do let x17 ← (do let x16 ← (do let x15 ← (raven_mul_u32 (raven_ofint_u32 (ln.rid.toNat : Int)) pos_count); (raven_add_u32 x15 (raven_ofint_u32 (rn.lid.toNat : Int)))); pure (x16.toNat : Int)); (raven_aget conns x17)); pure (raven_ofint_i32 x18.toInt))
    let t21 ← (do let x20 ← (do let x19 ← (raven_add_i32 lc conn_c_23); (raven_add_i32 x19 (raven_ofint_i32 (rn.wcost.toNat : Int)))); pure (decide (rc > x20)))
    if t21 then
      return (2, (some false), l)
  let t22 ← (raven_add_u32 l (1 : UInt32))
  l := t22
  return (0, none, l)

def feasible__loop2 (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (rn : Node) (rc : Int32) (l_end : UInt32) (l : UInt32) : Except RavenFault ((Option Bool) × UInt32) :=
  let raven_mc : Nat := feasible__loop2_m nodes conns pos_count fwd_cost rn rc l_end l
  do
    let mut l := l
    if !(decide (l < l_end)) then
      return (none, l)
    let raven_mcur ← feasible__loop2_measure nodes conns pos_count fwd_cost rn rc l_end l
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← feasible__loop2_body nodes conns pos_count fwd_cost rn rc l_end l
    l := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, l)
    let raven_mr := feasible__loop2_measure nodes conns pos_count fwd_cost rn rc l_end l
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : feasible__loop2_m nodes conns pos_count fwd_cost rn rc l_end l < raven_mc then
      feasible__loop2 nodes conns pos_count fwd_cost rn rc l_end l
    else
      if (decide (l < l_end)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, l)
termination_by feasible__loop2_m nodes conns pos_count fwd_cost rn rc l_end l
decreasing_by all_goals exact h

def feasible__loop1_body (nodes : (Array Node)) (end_offsets : (Array UInt32)) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (r_end : UInt32) (r : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32) := do
  let mut r := r
  let mut rn : Node ← (raven_aget nodes (r.toNat : Int))
  let mut rc : Int32 ← (raven_aget fwd_cost (r.toNat : Int))
  if (decide (rn.start = (0 : UInt16))) then
    let mut conn_c : Int32 ← (do let x6 ← (do let x5 ← (do let x4 ← (do let x3 ← (raven_mul_u32 (raven_ofint_u32 (bos_rid.toNat : Int)) pos_count); (raven_add_u32 x3 (raven_ofint_u32 (rn.lid.toNat : Int)))); pure (x4.toNat : Int)); (raven_aget conns x5)); pure (raven_ofint_i32 x6.toInt))
    let mut pref_c : Int32 ← (do let x9 ← (do let x8 ← (do let x7 ← (raven_mul_u32 (raven_ofint_u32 (rn.lid.toNat : Int)) (2 : UInt32)); pure (x7.toNat : Int)); (raven_aget penalties x8)); pure (raven_ofint_i32 (x9.toNat : Int)))
    let t12 ← (do let x11 ← (do let x10 ← (raven_add_i32 conn_c pref_c); (raven_add_i32 x10 (raven_ofint_i32 (rn.wcost.toNat : Int)))); pure (decide (rc > x11)))
    if t12 then
      return (2, (some false), r)
  else
    let mut l_beg : UInt32 ← (raven_aget end_offsets (rn.start.toNat : Int))
    let mut l_end : UInt32 ← (do let x14 ← (do let x13 ← (raven_add_u16 rn.start (1 : UInt16)); pure (x13.toNat : Int)); (raven_aget end_offsets x14))
    let mut l : UInt32 := l_beg
    let t23 ← feasible__loop2 nodes conns pos_count fwd_cost rn rc l_end l
    l := t23.2
    if let some raven_r := t23.1 then
      return (2, (some raven_r), r)
  let t24 ← (raven_add_u32 r (1 : UInt32))
  r := t24
  return (0, none, r)

def feasible__loop1 (nodes : (Array Node)) (end_offsets : (Array UInt32)) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (r_end : UInt32) (r : UInt32) : Except RavenFault ((Option Bool) × UInt32) :=
  let raven_mc : Nat := feasible__loop1_m nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r
  do
    let mut r := r
    if !(decide (r < r_end)) then
      return (none, r)
    let raven_mcur ← feasible__loop1_measure nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← feasible__loop1_body nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r
    r := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, r)
    let raven_mr := feasible__loop1_measure nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : feasible__loop1_m nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r < raven_mc then
      feasible__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r
    else
      if (decide (r < r_end)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, r)
termination_by feasible__loop1_m nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r
decreasing_by all_goals exact h

def feasible__loop0_body (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (pos : UInt16) : Except RavenFault (Nat × (Option Bool) × UInt16) := do
  let mut pos := pos
  let mut r_beg : UInt32 ← (raven_aget end_offsets (pos.toNat : Int))
  let mut r_end : UInt32 ← (do let x2 ← (do let x1 ← (raven_add_u16 pos (1 : UInt16)); pure (x1.toNat : Int)); (raven_aget end_offsets x2))
  let mut r : UInt32 := r_beg
  let t25 ← feasible__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r
  r := t25.2
  if let some raven_r := t25.1 then
    return (2, (some raven_r), pos)
  let t26 ← (raven_add_u16 pos (1 : UInt16))
  pos := t26
  return (0, none, pos)

def feasible__loop0 (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (bos_rid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (pos : UInt16) : Except RavenFault ((Option Bool) × UInt16) :=
  let raven_mc : Nat := feasible__loop0_m nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos
  do
    let mut pos := pos
    if !(decide (pos ≤ reading_len)) then
      return (none, pos)
    let raven_mcur ← feasible__loop0_measure nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← feasible__loop0_body nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos
    pos := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, pos)
    let raven_mr := feasible__loop0_measure nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : feasible__loop0_m nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos < raven_mc then
      feasible__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos
    else
      if (decide (pos ≤ reading_len)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, pos)
termination_by feasible__loop0_m nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos
decreasing_by all_goals exact h

def feasible__loop3_measure (nodes : (Array Node)) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (best_cost : Int32) (u_end : UInt32) (u : UInt32) : Except RavenFault Int := pure ((u_end.toNat : Int) - (u.toNat : Int))
def feasible__loop3_m (nodes : (Array Node)) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (best_cost : Int32) (u_end : UInt32) (u : UInt32) : Nat := match feasible__loop3_measure nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u with | .ok v => v.toNat | .error _ => 0

def feasible__loop3_body (nodes : (Array Node)) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (best_cost : Int32) (u_end : UInt32) (u : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32) := do
  let mut u := u
  let mut uc : Int32 ← (raven_aget fwd_cost (u.toNat : Int))
  if (decide (uc < (1000000000 : Int32))) then
    let mut un : Node ← (raven_aget nodes (u.toNat : Int))
    let mut suff_c : Int32 ← (do let x33 ← (do let x32 ← (do let x31 ← (do let x30 ← (raven_mul_u32 (raven_ofint_u32 (un.rid.toNat : Int)) (2 : UInt32)); (raven_add_u32 x30 (1 : UInt32))); pure (x31.toNat : Int)); (raven_aget penalties x32)); pure (raven_ofint_i32 (x33.toNat : Int)))
    let mut conn_c_30 : Int32 ← (do let x37 ← (do let x36 ← (do let x35 ← (do let x34 ← (raven_mul_u32 (raven_ofint_u32 (un.rid.toNat : Int)) pos_count); (raven_add_u32 x34 (raven_ofint_u32 (eos_lid.toNat : Int)))); pure (x35.toNat : Int)); (raven_aget conns x36)); pure (raven_ofint_i32 x37.toInt))
    let t40 ← (do let x39 ← (do let x38 ← (raven_add_i32 uc suff_c); (raven_add_i32 x38 conn_c_30)); pure (decide (best_cost > x39)))
    if t40 then
      return (2, (some false), u)
  let t41 ← (raven_add_u32 u (1 : UInt32))
  u := t41
  return (0, none, u)

def feasible__loop3 (nodes : (Array Node)) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (best_cost : Int32) (u_end : UInt32) (u : UInt32) : Except RavenFault ((Option Bool) × UInt32) :=
  let raven_mc : Nat := feasible__loop3_m nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u
  do
    let mut u := u
    if !(decide (u < u_end)) then
      return (none, u)
    let raven_mcur ← feasible__loop3_measure nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← feasible__loop3_body nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u
    u := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, u)
    let raven_mr := feasible__loop3_measure nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : feasible__loop3_m nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u < raven_mc then
      feasible__loop3 nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u
    else
      if (decide (u < u_end)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, u)
termination_by feasible__loop3_m nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u
decreasing_by all_goals exact h

-- lattice.odin:211:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site lattice.odin:228:18: No_Overflow (u32)
-- fault site lattice.odin:228:18: No_Overflow (u32)
-- fault site lattice.odin:229:12: Index_In_Bounds (u32)
-- fault site lattice.odin:230:12: Index_In_Bounds (u32)
-- fault site lattice.odin:230:24: No_Overflow (u16)
-- fault site lattice.odin:233:19: No_Overflow (u32)
-- fault site lattice.odin:234:10: Index_In_Bounds (Node)
-- fault site lattice.odin:235:10: Index_In_Bounds (i32)
-- fault site lattice.odin:237:19: Index_In_Bounds (i16)
-- fault site lattice.odin:237:25: No_Overflow (u32)
-- fault site lattice.odin:237:25: No_Overflow (u32)
-- fault site lattice.odin:238:19: Index_In_Bounds (u16)
-- fault site lattice.odin:238:29: No_Overflow (u32)
-- fault site lattice.odin:239:13: No_Overflow (i32)
-- fault site lattice.odin:239:13: No_Overflow (i32)
-- fault site lattice.odin:243:14: Index_In_Bounds (u32)
-- fault site lattice.odin:244:14: Index_In_Bounds (u32)
-- fault site lattice.odin:244:26: No_Overflow (u16)
-- fault site lattice.odin:247:21: No_Overflow (u32)
-- fault site lattice.odin:248:12: Index_In_Bounds (i32)
-- fault site lattice.odin:250:13: Index_In_Bounds (Node)
-- fault site lattice.odin:251:21: Index_In_Bounds (i16)
-- fault site lattice.odin:251:27: No_Overflow (u32)
-- fault site lattice.odin:251:27: No_Overflow (u32)
-- fault site lattice.odin:252:15: No_Overflow (i32)
-- fault site lattice.odin:252:15: No_Overflow (i32)
-- fault site lattice.odin:256:6: No_Overflow (u32)
-- fault site lattice.odin:259:4: No_Overflow (u32)
-- fault site lattice.odin:261:3: No_Overflow (u16)
-- fault site lattice.odin:264:11: Index_In_Bounds (u32)
-- fault site lattice.odin:265:11: Index_In_Bounds (u32)
-- fault site lattice.odin:265:23: No_Overflow (u16)
-- fault site lattice.odin:268:18: No_Overflow (u32)
-- fault site lattice.odin:269:9: Index_In_Bounds (i32)
-- fault site lattice.odin:271:10: Index_In_Bounds (Node)
-- fault site lattice.odin:272:18: Index_In_Bounds (u16)
-- fault site lattice.odin:272:28: No_Overflow (u32)
-- fault site lattice.odin:272:28: No_Overflow (u32)
-- fault site lattice.odin:273:18: Index_In_Bounds (i16)
-- fault site lattice.odin:273:24: No_Overflow (u32)
-- fault site lattice.odin:273:24: No_Overflow (u32)
-- fault site lattice.odin:274:19: No_Overflow (i32)
-- fault site lattice.odin:274:19: No_Overflow (i32)
-- fault site lattice.odin:278:3: No_Overflow (u32)
def feasible (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (bos_rid : UInt16) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (best_cost : Int32) : Except RavenFault Bool := do
  if (decide (reading_len = (0 : UInt16))) then
    return (decide (best_cost ≤ (0 : Int32)))
  let mut pos : UInt16 := (1 : UInt16)
  let t27 ← feasible__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos
  pos := t27.2
  if let some raven_r := t27.1 then
    return raven_r
  let mut u_beg : UInt32 ← (raven_aget end_offsets (reading_len.toNat : Int))
  let mut u_end : UInt32 ← (do let x29 ← (do let x28 ← (raven_add_u16 reading_len (1 : UInt16)); pure (x28.toNat : Int)); (raven_aget end_offsets x29))
  let mut u : UInt32 := u_beg
  let t42 ← feasible__loop3 nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u
  u := t42.2
  if let some raven_r := t42.1 then
    return raven_r
  return true
-- proof obligation: a call of feasible does not fault
def feasible_no_fault (nodes : (Array Node)) (end_offsets : (Array UInt32)) (reading_len : UInt16) (bos_rid : UInt16) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (best_cost : Int32) : Prop := (_root_.Lattice.feasible nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost).toBool = true

def path_ok__loop0_measure (nodes : (Array Node)) (path : (Array UInt32)) (reading_len : UInt16) (ncount : UInt32) (plen : UInt32) (pos : UInt16) (i : UInt32) : Except RavenFault Int := pure ((plen.toNat : Int) - (i.toNat : Int))
def path_ok__loop0_m (nodes : (Array Node)) (path : (Array UInt32)) (reading_len : UInt16) (ncount : UInt32) (plen : UInt32) (pos : UInt16) (i : UInt32) : Nat := match path_ok__loop0_measure nodes path reading_len ncount plen pos i with | .ok v => v.toNat | .error _ => 0

def path_ok__loop0_body (nodes : (Array Node)) (path : (Array UInt32)) (reading_len : UInt16) (ncount : UInt32) (plen : UInt32) (pos : UInt16) (i : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt16 × UInt32) := do
  let mut pos := pos
  let mut i := i
  let mut nid : UInt32 ← (raven_aget path (i.toNat : Int))
  if (decide (nid ≥ ncount)) then
    return (2, (some false), pos, i)
  let mut nd : Node ← (raven_aget nodes (nid.toNat : Int))
  if (((decide (nd.start ≠ pos)) || (decide (nd.u_end ≤ nd.start))) || (decide (nd.u_end > reading_len))) then
    return (2, (some false), pos, i)
  pos := nd.u_end
  let t1 ← (raven_add_u32 i (1 : UInt32))
  i := t1
  return (0, none, pos, i)

def path_ok__loop0 (nodes : (Array Node)) (path : (Array UInt32)) (reading_len : UInt16) (ncount : UInt32) (plen : UInt32) (pos : UInt16) (i : UInt32) : Except RavenFault ((Option Bool) × UInt16 × UInt32) :=
  let raven_mc : Nat := path_ok__loop0_m nodes path reading_len ncount plen pos i
  do
    let mut pos := pos
    let mut i := i
    if !(decide (i < plen)) then
      return (none, pos, i)
    let raven_mcur ← path_ok__loop0_measure nodes path reading_len ncount plen pos i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← path_ok__loop0_body nodes path reading_len ncount plen pos i
    pos := raven_tb.2.2.1
    i := raven_tb.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, pos, i)
    let raven_mr := path_ok__loop0_measure nodes path reading_len ncount plen pos i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : path_ok__loop0_m nodes path reading_len ncount plen pos i < raven_mc then
      path_ok__loop0 nodes path reading_len ncount plen pos i
    else
      if (decide (i < plen)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, pos, i)
termination_by path_ok__loop0_m nodes path reading_len ncount plen pos i
decreasing_by all_goals exact h

-- lattice.odin:286:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site lattice.odin:287:12: Len_In_Range (u32)
-- fault site lattice.odin:288:10: Len_In_Range (u32)
-- fault site lattice.odin:298:18: No_Overflow (u32)
-- fault site lattice.odin:299:10: Index_In_Bounds (u32)
-- fault site lattice.odin:303:9: Index_In_Bounds (Node)
-- fault site lattice.odin:308:3: No_Overflow (u32)
def path_ok (nodes : (Array Node)) (path : (Array UInt32)) (reading_len : UInt16) : Except RavenFault Bool := do
  let mut ncount : UInt32 ← (raven_len_u32 nodes.size)
  let mut plen : UInt32 ← (raven_len_u32 path.size)
  if (decide (reading_len = (0 : UInt16))) then
    return (decide (plen = (0 : UInt32)))
  if (decide (plen = (0 : UInt32))) then
    return false
  let mut pos : UInt16 := (0 : UInt16)
  let mut i : UInt32 := (0 : UInt32)
  let t2 ← path_ok__loop0 nodes path reading_len ncount plen pos i
  pos := t2.2.1
  i := t2.2.2
  if let some raven_r := t2.1 then
    return raven_r
  return (decide (pos = reading_len))
-- proof obligation: a call of path_ok does not fault
def path_ok_no_fault (nodes : (Array Node)) (path : (Array UInt32)) (reading_len : UInt16) : Prop := (_root_.Lattice.path_ok nodes path reading_len).toBool = true

def path_cost__loop0_measure (nodes : (Array Node)) (path : (Array UInt32)) (conns : (Array Int16)) (pos_count : UInt32) (plen : UInt32) (total : Int32) (prev_rid : UInt16) (i : UInt32) : Except RavenFault Int := pure ((plen.toNat : Int) - (i.toNat : Int))
def path_cost__loop0_m (nodes : (Array Node)) (path : (Array UInt32)) (conns : (Array Int16)) (pos_count : UInt32) (plen : UInt32) (total : Int32) (prev_rid : UInt16) (i : UInt32) : Nat := match path_cost__loop0_measure nodes path conns pos_count plen total prev_rid i with | .ok v => v.toNat | .error _ => 0

def path_cost__loop0_body (nodes : (Array Node)) (path : (Array UInt32)) (conns : (Array Int16)) (pos_count : UInt32) (plen : UInt32) (total : Int32) (prev_rid : UInt16) (i : UInt32) : Except RavenFault (Nat × (Option Int32) × Int32 × UInt16 × UInt32) := do
  let mut total := total
  let mut prev_rid := prev_rid
  let mut i := i
  let mut nd : Node ← (do let x14 ← (do let x13 ← (raven_aget path (i.toNat : Int)); pure (x13.toNat : Int)); (raven_aget nodes x14))
  let t21 ← (do let x20 ← (do let x19 ← (do let x18 ← (do let x17 ← (do let x16 ← (do let x15 ← (raven_mul_u32 (raven_ofint_u32 (prev_rid.toNat : Int)) pos_count); (raven_add_u32 x15 (raven_ofint_u32 (nd.lid.toNat : Int)))); pure (x16.toNat : Int)); (raven_aget conns x17)); pure (raven_ofint_i32 x18.toInt)); (raven_add_i32 x19 (raven_ofint_i32 (nd.wcost.toNat : Int)))); (raven_add_i32 total x20))
  total := t21
  prev_rid := nd.rid
  let t22 ← (raven_add_u32 i (1 : UInt32))
  i := t22
  return (0, none, total, prev_rid, i)

def path_cost__loop0 (nodes : (Array Node)) (path : (Array UInt32)) (conns : (Array Int16)) (pos_count : UInt32) (plen : UInt32) (total : Int32) (prev_rid : UInt16) (i : UInt32) : Except RavenFault ((Option Int32) × Int32 × UInt16 × UInt32) :=
  let raven_mc : Nat := path_cost__loop0_m nodes path conns pos_count plen total prev_rid i
  do
    let mut total := total
    let mut prev_rid := prev_rid
    let mut i := i
    if !(decide (i < plen)) then
      return (none, total, prev_rid, i)
    let raven_mcur ← path_cost__loop0_measure nodes path conns pos_count plen total prev_rid i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← path_cost__loop0_body nodes path conns pos_count plen total prev_rid i
    total := raven_tb.2.2.1
    prev_rid := raven_tb.2.2.2.1
    i := raven_tb.2.2.2.2
    let raven_mr := path_cost__loop0_measure nodes path conns pos_count plen total prev_rid i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : path_cost__loop0_m nodes path conns pos_count plen total prev_rid i < raven_mc then
      path_cost__loop0 nodes path conns pos_count plen total prev_rid i
    else
      if (decide (i < plen)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, total, prev_rid, i)
termination_by path_cost__loop0_m nodes path conns pos_count plen total prev_rid i
decreasing_by all_goals exact h

-- lattice.odin:315:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site lattice.odin:324:10: Len_In_Range (u32)
-- fault site lattice.odin:328:11: Index_In_Bounds (Node)
-- fault site lattice.odin:328:17: Index_In_Bounds (u32)
-- fault site lattice.odin:329:11: No_Overflow (i32)
-- fault site lattice.odin:329:11: No_Overflow (i32)
-- fault site lattice.odin:329:15: Index_In_Bounds (i16)
-- fault site lattice.odin:329:21: No_Overflow (u32)
-- fault site lattice.odin:329:21: No_Overflow (u32)
-- fault site lattice.odin:329:71: Index_In_Bounds (u16)
-- fault site lattice.odin:329:81: No_Overflow (u32)
-- fault site lattice.odin:333:18: No_Overflow (u32)
-- fault site lattice.odin:334:9: Index_In_Bounds (Node)
-- fault site lattice.odin:334:15: Index_In_Bounds (u32)
-- fault site lattice.odin:335:3: No_Overflow (i32)
-- fault site lattice.odin:335:12: No_Overflow (i32)
-- fault site lattice.odin:335:16: Index_In_Bounds (i16)
-- fault site lattice.odin:335:22: No_Overflow (u32)
-- fault site lattice.odin:335:22: No_Overflow (u32)
-- fault site lattice.odin:337:3: No_Overflow (u32)
-- fault site lattice.odin:339:2: No_Overflow (i32)
-- fault site lattice.odin:339:11: No_Overflow (i32)
-- fault site lattice.odin:339:15: Index_In_Bounds (u16)
-- fault site lattice.odin:339:25: No_Overflow (u32)
-- fault site lattice.odin:339:25: No_Overflow (u32)
-- fault site lattice.odin:339:55: Index_In_Bounds (i16)
-- fault site lattice.odin:339:61: No_Overflow (u32)
-- fault site lattice.odin:339:61: No_Overflow (u32)
def path_cost (nodes : (Array Node)) (path : (Array UInt32)) (bos_rid : UInt16) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) : Except RavenFault Int32 := do
  let mut plen : UInt32 ← (raven_len_u32 path.size)
  if (decide (plen = (0 : UInt32))) then
    return (0 : Int32)
  let mut first : Node ← (do let x2 ← (do let x1 ← (raven_aget path ((0 : UInt32).toNat : Int)); pure (x1.toNat : Int)); (raven_aget nodes x2))
  let mut total : Int32 ← (do let x12 ← (do let x10 ← (do let x6 ← (do let x5 ← (do let x4 ← (do let x3 ← (raven_mul_u32 (raven_ofint_u32 (bos_rid.toNat : Int)) pos_count); (raven_add_u32 x3 (raven_ofint_u32 (first.lid.toNat : Int)))); pure (x4.toNat : Int)); (raven_aget conns x5)); pure (raven_ofint_i32 x6.toInt)); let x11 ← (do let x9 ← (do let x8 ← (do let x7 ← (raven_mul_u32 (raven_ofint_u32 (first.lid.toNat : Int)) (2 : UInt32)); pure (x7.toNat : Int)); (raven_aget penalties x8)); pure (raven_ofint_i32 (x9.toNat : Int))); (raven_add_i32 x10 x11)); (raven_add_i32 x12 (raven_ofint_i32 (first.wcost.toNat : Int))))
  let mut prev_rid : UInt16 := first.rid
  let mut i : UInt32 := (1 : UInt32)
  let t23 ← path_cost__loop0 nodes path conns pos_count plen total prev_rid i
  total := t23.2.1
  prev_rid := t23.2.2.1
  i := t23.2.2.2
  let t35 ← (do let x34 ← (do let x32 ← (do let x27 ← (do let x26 ← (do let x25 ← (do let x24 ← (raven_mul_u32 (raven_ofint_u32 (prev_rid.toNat : Int)) (2 : UInt32)); (raven_add_u32 x24 (1 : UInt32))); pure (x25.toNat : Int)); (raven_aget penalties x26)); pure (raven_ofint_i32 (x27.toNat : Int))); let x33 ← (do let x31 ← (do let x30 ← (do let x29 ← (do let x28 ← (raven_mul_u32 (raven_ofint_u32 (prev_rid.toNat : Int)) pos_count); (raven_add_u32 x28 (raven_ofint_u32 (eos_lid.toNat : Int)))); pure (x29.toNat : Int)); (raven_aget conns x30)); pure (raven_ofint_i32 x31.toInt)); (raven_add_i32 x32 x33)); (raven_add_i32 total x34))
  total := t35
  return total
-- proof obligation: a call of path_cost does not fault
def path_cost_no_fault (nodes : (Array Node)) (path : (Array UInt32)) (bos_rid : UInt16) (eos_lid : UInt16) (conns : (Array Int16)) (penalties : (Array UInt16)) (pos_count : UInt32) : Prop := (_root_.Lattice.path_cost nodes path bos_rid eos_lid conns penalties pos_count).toBool = true

def heap_push__loop0_measure (heap : (Array Heap_Entry)) (idx : UInt32) : Except RavenFault Int := pure (idx.toNat : Int)
def heap_push__loop0_m (heap : (Array Heap_Entry)) (idx : UInt32) : Nat := match heap_push__loop0_measure heap idx with | .ok v => v.toNat | .error _ => 0

def heap_push__loop0_body (heap : (Array Heap_Entry)) (idx : UInt32) : Except RavenFault (Nat × (Option (UInt32 × (Array Heap_Entry))) × (Array Heap_Entry) × UInt32) := do
  let mut heap := heap
  let mut idx := idx
  let mut parent : UInt32 ← (do let x3 ← (raven_sub_u32 idx (1 : UInt32)); pure (x3 / (2 : UInt32)))
  let mut p_ent : Heap_Entry ← (raven_aget heap (parent.toNat : Int))
  let mut c_ent : Heap_Entry ← (raven_aget heap (idx.toNat : Int))
  if (decide (p_ent.f_cost ≤ c_ent.f_cost)) then
    return (1, none, heap, idx)
  let t4 := (parent.toNat : Int)
  let t5 ← raven_aget heap t4
  heap := (← raven_aset heap t4 c_ent)
  let t6 := (idx.toNat : Int)
  let t7 ← raven_aget heap t6
  heap := (← raven_aset heap t6 p_ent)
  idx := parent
  return (0, none, heap, idx)

def heap_push__loop0 (heap : (Array Heap_Entry)) (idx : UInt32) : Except RavenFault ((Option (UInt32 × (Array Heap_Entry))) × (Array Heap_Entry) × UInt32) :=
  let raven_mc : Nat := heap_push__loop0_m heap idx
  do
    let mut heap := heap
    let mut idx := idx
    if !(decide (idx > (0 : UInt32))) then
      return (none, heap, idx)
    let raven_mcur ← heap_push__loop0_measure heap idx
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← heap_push__loop0_body heap idx
    heap := raven_tb.2.2.1
    idx := raven_tb.2.2.2
    if raven_tb.1 == 1 then
      return (none, heap, idx)
    let raven_mr := heap_push__loop0_measure heap idx
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : heap_push__loop0_m heap idx < raven_mc then
      heap_push__loop0 heap idx
    else
      if (decide (idx > (0 : UInt32))) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, heap, idx)
termination_by heap_push__loop0_m heap idx
decreasing_by all_goals exact h

-- lattice.odin:345:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site lattice.odin:346:9: Len_In_Range (u32)
-- fault site lattice.odin:354:13: Div_Nonzero (u32)
-- fault site lattice.odin:354:14: No_Overflow (u32)
-- fault site lattice.odin:355:12: Index_In_Bounds (Heap_Entry)
-- fault site lattice.odin:356:12: Index_In_Bounds (Heap_Entry)
-- fault site lattice.odin:364:9: No_Overflow (u32)
-- fault site lattice.odin:351:2: Index_In_Bounds (u32)
-- fault site lattice.odin:360:3: Index_In_Bounds (u32)
-- fault site lattice.odin:361:3: Index_In_Bounds (u32)
def heap_push (heap : (Array Heap_Entry)) (size : UInt32) (entry : Heap_Entry) : Except RavenFault (UInt32 × (Array Heap_Entry)) := do
  let mut heap := heap
  let mut cap : UInt32 ← (raven_len_u32 heap.size)
  if (decide (size ≥ cap)) then
    return (size, heap)
  let mut idx : UInt32 := size
  let t1 := (idx.toNat : Int)
  let t2 ← raven_aget heap t1
  heap := (← raven_aset heap t1 entry)
  let t8 ← heap_push__loop0 heap idx
  heap := t8.2.1
  idx := t8.2.2
  let t9 ← (raven_add_u32 size (1 : UInt32))
  return (t9, heap)
-- proof obligation: a call of heap_push does not fault
def heap_push_no_fault (heap : (Array Heap_Entry)) (size : UInt32) (entry : Heap_Entry) : Prop := (_root_.Lattice.heap_push heap size entry).toBool = true

def heap_pop__loop0_measure (heap : (Array Heap_Entry)) (new_size : UInt32) (idx : UInt32) : Except RavenFault Int := pure ((new_size.toNat : Int) - (idx.toNat : Int))
def heap_pop__loop0_m (heap : (Array Heap_Entry)) (new_size : UInt32) (idx : UInt32) : Nat := match heap_pop__loop0_measure heap new_size idx with | .ok v => v.toNat | .error _ => 0

def heap_pop__loop0_body (heap : (Array Heap_Entry)) (new_size : UInt32) (idx : UInt32) : Except RavenFault (Nat × (Option (Heap_Pop_Result × (Array Heap_Entry))) × (Array Heap_Entry) × UInt32) := do
  let mut heap := heap
  let mut idx := idx
  let mut left : UInt32 ← (do let x4 ← (raven_mul_u32 idx (2 : UInt32)); (raven_add_u32 x4 (1 : UInt32)))
  if (decide (left ≥ new_size)) then
    return (1, none, heap, idx)
  let mut smallest : UInt32 := left
  let mut right : UInt32 ← (raven_add_u32 left (1 : UInt32))
  let t9 ← (if (decide (right < new_size)) then (do let x7 ← (do let x5 ← (raven_aget heap (right.toNat : Int)); pure x5.f_cost); let x8 ← (do let x6 ← (raven_aget heap (left.toNat : Int)); pure x6.f_cost); pure (decide (x7 < x8))) else pure false)
  if t9 then
    smallest := right
  let t14 ← (do let x12 ← (do let x10 ← (raven_aget heap (idx.toNat : Int)); pure x10.f_cost); let x13 ← (do let x11 ← (raven_aget heap (smallest.toNat : Int)); pure x11.f_cost); pure (decide (x12 ≤ x13)))
  if t14 then
    return (1, none, heap, idx)
  let mut tmp : Heap_Entry ← (raven_aget heap (idx.toNat : Int))
  let t15 := (idx.toNat : Int)
  let t16 ← raven_aget heap t15
  let t17 ← (raven_aget heap (smallest.toNat : Int))
  heap := (← raven_aset heap t15 t17)
  let t18 := (smallest.toNat : Int)
  let t19 ← raven_aget heap t18
  heap := (← raven_aset heap t18 tmp)
  idx := smallest
  return (0, none, heap, idx)

def heap_pop__loop0 (heap : (Array Heap_Entry)) (new_size : UInt32) (idx : UInt32) : Except RavenFault ((Option (Heap_Pop_Result × (Array Heap_Entry))) × (Array Heap_Entry) × UInt32) :=
  let raven_mc : Nat := heap_pop__loop0_m heap new_size idx
  do
    let mut heap := heap
    let mut idx := idx
    if !(decide (idx < new_size)) then
      return (none, heap, idx)
    let raven_mcur ← heap_pop__loop0_measure heap new_size idx
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← heap_pop__loop0_body heap new_size idx
    heap := raven_tb.2.2.1
    idx := raven_tb.2.2.2
    if raven_tb.1 == 1 then
      return (none, heap, idx)
    let raven_mr := heap_pop__loop0_measure heap new_size idx
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : heap_pop__loop0_m heap new_size idx < raven_mc then
      heap_pop__loop0 heap new_size idx
    else
      if (decide (idx < new_size)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, heap, idx)
termination_by heap_pop__loop0_m heap new_size idx
decreasing_by all_goals exact h

-- lattice.odin:369:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site lattice.odin:370:9: Len_In_Range (u32)
-- fault site lattice.odin:374:9: Index_In_Bounds (Heap_Entry)
-- fault site lattice.odin:375:14: No_Overflow (u32)
-- fault site lattice.odin:379:12: Index_In_Bounds (Heap_Entry)
-- fault site lattice.odin:382:18: No_Overflow (u32)
-- fault site lattice.odin:383:11: No_Overflow (u32)
-- fault site lattice.odin:383:11: No_Overflow (u32)
-- fault site lattice.odin:388:12: No_Overflow (u32)
-- fault site lattice.odin:389:26: Index_In_Bounds (Heap_Entry)
-- fault site lattice.odin:389:47: Index_In_Bounds (Heap_Entry)
-- fault site lattice.odin:392:6: Index_In_Bounds (Heap_Entry)
-- fault site lattice.odin:392:26: Index_In_Bounds (Heap_Entry)
-- fault site lattice.odin:395:10: Index_In_Bounds (Heap_Entry)
-- fault site lattice.odin:396:15: Index_In_Bounds (Heap_Entry)
-- fault site lattice.odin:379:2: Index_In_Bounds (u32)
-- fault site lattice.odin:396:3: Index_In_Bounds (u32)
-- fault site lattice.odin:397:3: Index_In_Bounds (u32)
def heap_pop (heap : (Array Heap_Entry)) (size : UInt32) : Except RavenFault (Heap_Pop_Result × (Array Heap_Entry)) := do
  let mut heap := heap
  let mut cap : UInt32 ← (raven_len_u32 heap.size)
  if ((decide (size = (0 : UInt32))) || (decide (size > cap))) then
    return (({ entry := ({ f_cost := (0 : Int32), g_cost := (0 : Int32), node_id := (0 : UInt32), parent := (0 : UInt32), depth := (0 : UInt16) } : Heap_Entry), size := size, ok := false } : Heap_Pop_Result), heap)
  let mut top : Heap_Entry ← (raven_aget heap ((0 : UInt32).toNat : Int))
  let mut new_size : UInt32 ← (raven_sub_u32 size (1 : UInt32))
  if (decide (new_size = (0 : UInt32))) then
    return (({ entry := top, size := (0 : UInt32), ok := true } : Heap_Pop_Result), heap)
  let t1 := ((0 : UInt32).toNat : Int)
  let t2 ← raven_aget heap t1
  let t3 ← (raven_aget heap (new_size.toNat : Int))
  heap := (← raven_aset heap t1 t3)
  let mut idx : UInt32 := (0 : UInt32)
  let t20 ← heap_pop__loop0 heap new_size idx
  heap := t20.2.1
  idx := t20.2.2
  return (({ entry := top, size := new_size, ok := true } : Heap_Pop_Result), heap)
-- proof obligation: a call of heap_pop does not fault
def heap_pop_no_fault (heap : (Array Heap_Entry)) (size : UInt32) : Prop := (_root_.Lattice.heap_pop heap size).toBool = true

def next_best__loop0_measure (nodes : (Array Node)) (end_offsets : (Array UInt32)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (surf_offsets : (Array UInt32)) (surf_bytes : (Array UInt8)) (filter_prefix : (Array UInt8)) (seen_offsets : (Array UInt32)) (seen_bytes : (Array UInt8)) (seen_count : UInt32) (heap : (Array Heap_Entry)) (states : (Array Astar_State)) (max_pops : UInt32) (out_path : (Array UInt32)) (out_surf : (Array UInt8)) (hsz : UInt32) (sc : UInt32) (max_heap : UInt32) (max_states : UInt32) (max_out_path : UInt32) (max_out_surf : UInt32) (pref_len : UInt32) (pops : UInt32) : Except RavenFault Int := pure ((max_pops.toNat : Int) - (pops.toNat : Int))
def next_best__loop0_m (nodes : (Array Node)) (end_offsets : (Array UInt32)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (surf_offsets : (Array UInt32)) (surf_bytes : (Array UInt8)) (filter_prefix : (Array UInt8)) (seen_offsets : (Array UInt32)) (seen_bytes : (Array UInt8)) (seen_count : UInt32) (heap : (Array Heap_Entry)) (states : (Array Astar_State)) (max_pops : UInt32) (out_path : (Array UInt32)) (out_surf : (Array UInt8)) (hsz : UInt32) (sc : UInt32) (max_heap : UInt32) (max_states : UInt32) (max_out_path : UInt32) (max_out_surf : UInt32) (pref_len : UInt32) (pops : UInt32) : Nat := match next_best__loop0_measure nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf hsz sc max_heap max_states max_out_path max_out_surf pref_len pops with | .ok v => v.toNat | .error _ => 0

def next_best__loop1_measure (surf_offsets : (Array UInt32)) (surf_bytes : (Array UInt8)) (states : (Array Astar_State)) (out_path : (Array UInt32)) (out_surf : (Array UInt8)) (sc : UInt32) (max_out_path : UInt32) (max_out_surf : UInt32) (plen : UInt32) (slen : UInt32) (walk_node : UInt32) (walk_parent : UInt32) (steps_left : UInt32) (fit : Bool) : Except RavenFault Int := pure (steps_left.toNat : Int)
def next_best__loop1_m (surf_offsets : (Array UInt32)) (surf_bytes : (Array UInt8)) (states : (Array Astar_State)) (out_path : (Array UInt32)) (out_surf : (Array UInt8)) (sc : UInt32) (max_out_path : UInt32) (max_out_surf : UInt32) (plen : UInt32) (slen : UInt32) (walk_node : UInt32) (walk_parent : UInt32) (steps_left : UInt32) (fit : Bool) : Nat := match next_best__loop1_measure surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf plen slen walk_node walk_parent steps_left fit with | .ok v => v.toNat | .error _ => 0

def next_best__loop2_measure (surf_bytes : (Array UInt8)) (out_surf : (Array UInt8)) (slen : UInt32) (se : UInt32) (k : UInt32) : Except RavenFault Int := pure ((se.toNat : Int) - (k.toNat : Int))
def next_best__loop2_m (surf_bytes : (Array UInt8)) (out_surf : (Array UInt8)) (slen : UInt32) (se : UInt32) (k : UInt32) : Nat := match next_best__loop2_measure surf_bytes out_surf slen se k with | .ok v => v.toNat | .error _ => 0

def next_best__loop2_body (surf_bytes : (Array UInt8)) (out_surf : (Array UInt8)) (slen : UInt32) (se : UInt32) (k : UInt32) : Except RavenFault (Nat × (Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × (Array UInt8) × UInt32 × UInt32) := do
  let mut out_surf := out_surf
  let mut slen := slen
  let mut k := k
  let t12 := (slen.toNat : Int)
  let t13 ← raven_aget out_surf t12
  let t14 ← (raven_aget surf_bytes (k.toNat : Int))
  out_surf := (← raven_aset out_surf t12 t14)
  let t15 ← (raven_add_u32 slen (1 : UInt32))
  slen := t15
  let t16 ← (raven_add_u32 k (1 : UInt32))
  k := t16
  return (0, none, out_surf, slen, k)

def next_best__loop2 (surf_bytes : (Array UInt8)) (out_surf : (Array UInt8)) (slen : UInt32) (se : UInt32) (k : UInt32) : Except RavenFault ((Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × (Array UInt8) × UInt32 × UInt32) :=
  let raven_mc : Nat := next_best__loop2_m surf_bytes out_surf slen se k
  do
    let mut out_surf := out_surf
    let mut slen := slen
    let mut k := k
    if !(decide (k < se)) then
      return (none, out_surf, slen, k)
    let raven_mcur ← next_best__loop2_measure surf_bytes out_surf slen se k
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← next_best__loop2_body surf_bytes out_surf slen se k
    out_surf := raven_tb.2.2.1
    slen := raven_tb.2.2.2.1
    k := raven_tb.2.2.2.2
    let raven_mr := next_best__loop2_measure surf_bytes out_surf slen se k
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : next_best__loop2_m surf_bytes out_surf slen se k < raven_mc then
      next_best__loop2 surf_bytes out_surf slen se k
    else
      if (decide (k < se)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, out_surf, slen, k)
termination_by next_best__loop2_m surf_bytes out_surf slen se k
decreasing_by all_goals exact h

def next_best__loop1_body (surf_offsets : (Array UInt32)) (surf_bytes : (Array UInt8)) (states : (Array Astar_State)) (out_path : (Array UInt32)) (out_surf : (Array UInt8)) (sc : UInt32) (max_out_path : UInt32) (max_out_surf : UInt32) (plen : UInt32) (slen : UInt32) (walk_node : UInt32) (walk_parent : UInt32) (steps_left : UInt32) (fit : Bool) : Except RavenFault (Nat × (Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × (Array UInt32) × (Array UInt8) × UInt32 × UInt32 × UInt32 × UInt32 × UInt32 × Bool) := do
  let mut out_path := out_path
  let mut out_surf := out_surf
  let mut plen := plen
  let mut slen := slen
  let mut walk_node := walk_node
  let mut walk_parent := walk_parent
  let mut steps_left := steps_left
  let mut fit := fit
  if (decide (plen ≥ max_out_path)) then
    fit := false
    return (1, none, out_path, out_surf, plen, slen, walk_node, walk_parent, steps_left, fit)
  let t4 := (plen.toNat : Int)
  let t5 ← raven_aget out_path t4
  out_path := (← raven_aset out_path t4 walk_node)
  let t6 ← (raven_add_u32 plen (1 : UInt32))
  plen := t6
  let mut sb : UInt32 ← (raven_aget surf_offsets (walk_node.toNat : Int))
  let mut se : UInt32 ← (do let x8 ← (do let x7 ← (raven_add_u32 walk_node (1 : UInt32)); pure (x7.toNat : Int)); (raven_aget surf_offsets x8))
  let t11 ← (if (decide (se < sb)) then pure true else (do let x9 ← (raven_sub_u32 se sb); let x10 ← (raven_sub_u32 max_out_surf slen); pure (decide (x9 > x10))))
  if t11 then
    fit := false
    return (1, none, out_path, out_surf, plen, slen, walk_node, walk_parent, steps_left, fit)
  let mut k : UInt32 := sb
  let t17 ← next_best__loop2 surf_bytes out_surf slen se k
  out_surf := t17.2.1
  slen := t17.2.2.1
  k := t17.2.2.2
  let t18 ← (raven_sub_u32 steps_left (1 : UInt32))
  steps_left := t18
  if (decide (steps_left > (0 : UInt32))) then
    if (decide (walk_parent ≥ sc)) then
      fit := false
      return (1, none, out_path, out_surf, plen, slen, walk_node, walk_parent, steps_left, fit)
    let mut st : Astar_State ← (raven_aget states (walk_parent.toNat : Int))
    walk_node := st.node_id
    walk_parent := st.parent
  return (0, none, out_path, out_surf, plen, slen, walk_node, walk_parent, steps_left, fit)

def next_best__loop1 (surf_offsets : (Array UInt32)) (surf_bytes : (Array UInt8)) (states : (Array Astar_State)) (out_path : (Array UInt32)) (out_surf : (Array UInt8)) (sc : UInt32) (max_out_path : UInt32) (max_out_surf : UInt32) (plen : UInt32) (slen : UInt32) (walk_node : UInt32) (walk_parent : UInt32) (steps_left : UInt32) (fit : Bool) : Except RavenFault ((Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × (Array UInt32) × (Array UInt8) × UInt32 × UInt32 × UInt32 × UInt32 × UInt32 × Bool) :=
  let raven_mc : Nat := next_best__loop1_m surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf plen slen walk_node walk_parent steps_left fit
  do
    let mut out_path := out_path
    let mut out_surf := out_surf
    let mut plen := plen
    let mut slen := slen
    let mut walk_node := walk_node
    let mut walk_parent := walk_parent
    let mut steps_left := steps_left
    let mut fit := fit
    if !(decide (steps_left > (0 : UInt32))) then
      return (none, out_path, out_surf, plen, slen, walk_node, walk_parent, steps_left, fit)
    let raven_mcur ← next_best__loop1_measure surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf plen slen walk_node walk_parent steps_left fit
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← next_best__loop1_body surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf plen slen walk_node walk_parent steps_left fit
    out_path := raven_tb.2.2.1
    out_surf := raven_tb.2.2.2.1
    plen := raven_tb.2.2.2.2.1
    slen := raven_tb.2.2.2.2.2.1
    walk_node := raven_tb.2.2.2.2.2.2.1
    walk_parent := raven_tb.2.2.2.2.2.2.2.1
    steps_left := raven_tb.2.2.2.2.2.2.2.2.1
    fit := raven_tb.2.2.2.2.2.2.2.2.2
    if raven_tb.1 == 1 then
      return (none, out_path, out_surf, plen, slen, walk_node, walk_parent, steps_left, fit)
    let raven_mr := next_best__loop1_measure surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf plen slen walk_node walk_parent steps_left fit
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : next_best__loop1_m surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf plen slen walk_node walk_parent steps_left fit < raven_mc then
      next_best__loop1 surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf plen slen walk_node walk_parent steps_left fit
    else
      if (decide (steps_left > (0 : UInt32))) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, out_path, out_surf, plen, slen, walk_node, walk_parent, steps_left, fit)
termination_by next_best__loop1_m surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf plen slen walk_node walk_parent steps_left fit
decreasing_by all_goals exact h

def next_best__loop3_measure (filter_prefix : (Array UInt8)) (out_surf : (Array UInt8)) (pref_len : UInt32) (pref_ok : Bool) (bi : UInt32) : Except RavenFault Int := pure ((pref_len.toNat : Int) - (bi.toNat : Int))
def next_best__loop3_m (filter_prefix : (Array UInt8)) (out_surf : (Array UInt8)) (pref_len : UInt32) (pref_ok : Bool) (bi : UInt32) : Nat := match next_best__loop3_measure filter_prefix out_surf pref_len pref_ok bi with | .ok v => v.toNat | .error _ => 0

def next_best__loop3_body (filter_prefix : (Array UInt8)) (out_surf : (Array UInt8)) (pref_len : UInt32) (pref_ok : Bool) (bi : UInt32) : Except RavenFault (Nat × (Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × Bool × UInt32) := do
  let mut pref_ok := pref_ok
  let mut bi := bi
  let t22 ← (do let x20 ← (raven_aget out_surf (bi.toNat : Int)); let x21 ← (raven_aget filter_prefix (bi.toNat : Int)); pure (decide (x20 ≠ x21)))
  if t22 then
    pref_ok := false
    return (1, none, pref_ok, bi)
  let t23 ← (raven_add_u32 bi (1 : UInt32))
  bi := t23
  return (0, none, pref_ok, bi)

def next_best__loop3 (filter_prefix : (Array UInt8)) (out_surf : (Array UInt8)) (pref_len : UInt32) (pref_ok : Bool) (bi : UInt32) : Except RavenFault ((Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × Bool × UInt32) :=
  let raven_mc : Nat := next_best__loop3_m filter_prefix out_surf pref_len pref_ok bi
  do
    let mut pref_ok := pref_ok
    let mut bi := bi
    if !(decide (bi < pref_len)) then
      return (none, pref_ok, bi)
    let raven_mcur ← next_best__loop3_measure filter_prefix out_surf pref_len pref_ok bi
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← next_best__loop3_body filter_prefix out_surf pref_len pref_ok bi
    pref_ok := raven_tb.2.2.1
    bi := raven_tb.2.2.2
    if raven_tb.1 == 1 then
      return (none, pref_ok, bi)
    let raven_mr := next_best__loop3_measure filter_prefix out_surf pref_len pref_ok bi
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : next_best__loop3_m filter_prefix out_surf pref_len pref_ok bi < raven_mc then
      next_best__loop3 filter_prefix out_surf pref_len pref_ok bi
    else
      if (decide (bi < pref_len)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, pref_ok, bi)
termination_by next_best__loop3_m filter_prefix out_surf pref_len pref_ok bi
decreasing_by all_goals exact h

def next_best__loop4_measure (seen_offsets : (Array UInt32)) (seen_bytes : (Array UInt8)) (seen_count : UInt32) (out_surf : (Array UInt8)) (slen : UInt32) (dup : Bool) (si : UInt32) : Except RavenFault Int := pure ((seen_count.toNat : Int) - (si.toNat : Int))
def next_best__loop4_m (seen_offsets : (Array UInt32)) (seen_bytes : (Array UInt8)) (seen_count : UInt32) (out_surf : (Array UInt8)) (slen : UInt32) (dup : Bool) (si : UInt32) : Nat := match next_best__loop4_measure seen_offsets seen_bytes seen_count out_surf slen dup si with | .ok v => v.toNat | .error _ => 0

def next_best__loop5_measure (seen_bytes : (Array UInt8)) (out_surf : (Array UInt8)) (slen : UInt32) (ob : UInt32) (same : Bool) (bi_46 : UInt32) : Except RavenFault Int := pure ((slen.toNat : Int) - (bi_46.toNat : Int))
def next_best__loop5_m (seen_bytes : (Array UInt8)) (out_surf : (Array UInt8)) (slen : UInt32) (ob : UInt32) (same : Bool) (bi_46 : UInt32) : Nat := match next_best__loop5_measure seen_bytes out_surf slen ob same bi_46 with | .ok v => v.toNat | .error _ => 0

def next_best__loop5_body (seen_bytes : (Array UInt8)) (out_surf : (Array UInt8)) (slen : UInt32) (ob : UInt32) (same : Bool) (bi_46 : UInt32) : Except RavenFault (Nat × (Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × Bool × UInt32) := do
  let mut same := same
  let mut bi_46 := bi_46
  let t33 ← (do let x31 ← (raven_aget out_surf (bi_46.toNat : Int)); let x32 ← (do let x30 ← (do let x29 ← (raven_add_u32 ob bi_46); pure (x29.toNat : Int)); (raven_aget seen_bytes x30)); pure (decide (x31 ≠ x32)))
  if t33 then
    same := false
    return (1, none, same, bi_46)
  let t34 ← (raven_add_u32 bi_46 (1 : UInt32))
  bi_46 := t34
  return (0, none, same, bi_46)

def next_best__loop5 (seen_bytes : (Array UInt8)) (out_surf : (Array UInt8)) (slen : UInt32) (ob : UInt32) (same : Bool) (bi_46 : UInt32) : Except RavenFault ((Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × Bool × UInt32) :=
  let raven_mc : Nat := next_best__loop5_m seen_bytes out_surf slen ob same bi_46
  do
    let mut same := same
    let mut bi_46 := bi_46
    if !(decide (bi_46 < slen)) then
      return (none, same, bi_46)
    let raven_mcur ← next_best__loop5_measure seen_bytes out_surf slen ob same bi_46
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← next_best__loop5_body seen_bytes out_surf slen ob same bi_46
    same := raven_tb.2.2.1
    bi_46 := raven_tb.2.2.2
    if raven_tb.1 == 1 then
      return (none, same, bi_46)
    let raven_mr := next_best__loop5_measure seen_bytes out_surf slen ob same bi_46
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : next_best__loop5_m seen_bytes out_surf slen ob same bi_46 < raven_mc then
      next_best__loop5 seen_bytes out_surf slen ob same bi_46
    else
      if (decide (bi_46 < slen)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, same, bi_46)
termination_by next_best__loop5_m seen_bytes out_surf slen ob same bi_46
decreasing_by all_goals exact h

def next_best__loop4_body (seen_offsets : (Array UInt32)) (seen_bytes : (Array UInt8)) (seen_count : UInt32) (out_surf : (Array UInt8)) (slen : UInt32) (dup : Bool) (si : UInt32) : Except RavenFault (Nat × (Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × Bool × UInt32) := do
  let mut dup := dup
  let mut si := si
  let mut ob : UInt32 ← (raven_aget seen_offsets (si.toNat : Int))
  let mut oe : UInt32 ← (do let x26 ← (do let x25 ← (raven_add_u32 si (1 : UInt32)); pure (x25.toNat : Int)); (raven_aget seen_offsets x26))
  let t28 ← (if (decide (oe ≥ ob)) then (do let x27 ← (raven_sub_u32 oe ob); pure (decide (x27 = slen))) else pure false)
  if t28 then
    let mut same : Bool := true
    let mut bi_46 : UInt32 := (0 : UInt32)
    let t35 ← next_best__loop5 seen_bytes out_surf slen ob same bi_46
    same := t35.2.1
    bi_46 := t35.2.2
    if same then
      dup := true
      return (1, none, dup, si)
  let t36 ← (raven_add_u32 si (1 : UInt32))
  si := t36
  return (0, none, dup, si)

def next_best__loop4 (seen_offsets : (Array UInt32)) (seen_bytes : (Array UInt8)) (seen_count : UInt32) (out_surf : (Array UInt8)) (slen : UInt32) (dup : Bool) (si : UInt32) : Except RavenFault ((Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × Bool × UInt32) :=
  let raven_mc : Nat := next_best__loop4_m seen_offsets seen_bytes seen_count out_surf slen dup si
  do
    let mut dup := dup
    let mut si := si
    if !(decide (si < seen_count)) then
      return (none, dup, si)
    let raven_mcur ← next_best__loop4_measure seen_offsets seen_bytes seen_count out_surf slen dup si
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← next_best__loop4_body seen_offsets seen_bytes seen_count out_surf slen dup si
    dup := raven_tb.2.2.1
    si := raven_tb.2.2.2
    if raven_tb.1 == 1 then
      return (none, dup, si)
    let raven_mr := next_best__loop4_measure seen_offsets seen_bytes seen_count out_surf slen dup si
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : next_best__loop4_m seen_offsets seen_bytes seen_count out_surf slen dup si < raven_mc then
      next_best__loop4 seen_offsets seen_bytes seen_count out_surf slen dup si
    else
      if (decide (si < seen_count)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, dup, si)
termination_by next_best__loop4_m seen_offsets seen_bytes seen_count out_surf slen dup si
decreasing_by all_goals exact h

def next_best__loop6_measure (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (heap : (Array Heap_Entry)) (hsz : UInt32) (max_heap : UInt32) (cur : Heap_Entry) (u : Node) (my_state : UInt32) (l_end : UInt32) (l : UInt32) : Except RavenFault Int := pure ((l_end.toNat : Int) - (l.toNat : Int))
def next_best__loop6_m (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (heap : (Array Heap_Entry)) (hsz : UInt32) (max_heap : UInt32) (cur : Heap_Entry) (u : Node) (my_state : UInt32) (l_end : UInt32) (l : UInt32) : Nat := match next_best__loop6_measure nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l with | .ok v => v.toNat | .error _ => 0

def next_best__loop6_body (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (heap : (Array Heap_Entry)) (hsz : UInt32) (max_heap : UInt32) (cur : Heap_Entry) (u : Node) (my_state : UInt32) (l_end : UInt32) (l : UInt32) : Except RavenFault (Nat × (Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × (Array Heap_Entry) × UInt32 × UInt32) := do
  let mut heap := heap
  let mut hsz := hsz
  let mut l := l
  let mut lc : Int32 ← (raven_aget fwd_cost (l.toNat : Int))
  if ((decide (lc < (1000000000 : Int32))) && (decide (hsz < max_heap))) then
    let mut ln : Node ← (raven_aget nodes (l.toNat : Int))
    let mut edge_c : Int32 ← (do let x46 ← (do let x45 ← (do let x44 ← (do let x43 ← (raven_mul_u32 (raven_ofint_u32 (ln.rid.toNat : Int)) pos_count); (raven_add_u32 x43 (raven_ofint_u32 (u.lid.toNat : Int)))); pure (x44.toNat : Int)); (raven_aget conns x45)); pure (raven_ofint_i32 x46.toInt))
    let mut new_g : Int32 ← (do let x47 ← (raven_add_i32 cur.g_cost (raven_ofint_i32 (u.wcost.toNat : Int))); (raven_add_i32 x47 edge_c))
    let mut new_f : Int32 ← (raven_add_i32 lc new_g)
    let t48 := hsz
    let t49 := new_f
    let t50 := new_g
    let t51 := l
    let t52 := my_state
    let t53 := cur
    let t54 := t53.depth
    let t55 := (1 : UInt16)
    let t56 ← (raven_add_u16 t54 t55)
    let t57 := ({ f_cost := t49, g_cost := t50, node_id := t51, parent := t52, depth := t56 } : Heap_Entry)
    let t58 ← (_root_.Lattice.heap_push heap t48 t57)
    heap := t58.2
    hsz := t58.1
  let t59 ← (raven_add_u32 l (1 : UInt32))
  l := t59
  return (0, none, heap, hsz, l)

def next_best__loop6 (nodes : (Array Node)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (heap : (Array Heap_Entry)) (hsz : UInt32) (max_heap : UInt32) (cur : Heap_Entry) (u : Node) (my_state : UInt32) (l_end : UInt32) (l : UInt32) : Except RavenFault ((Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × (Array Heap_Entry) × UInt32 × UInt32) :=
  let raven_mc : Nat := next_best__loop6_m nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l
  do
    let mut heap := heap
    let mut hsz := hsz
    let mut l := l
    if !(decide (l < l_end)) then
      return (none, heap, hsz, l)
    let raven_mcur ← next_best__loop6_measure nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← next_best__loop6_body nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l
    heap := raven_tb.2.2.1
    hsz := raven_tb.2.2.2.1
    l := raven_tb.2.2.2.2
    let raven_mr := next_best__loop6_measure nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : next_best__loop6_m nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l < raven_mc then
      next_best__loop6 nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l
    else
      if (decide (l < l_end)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, heap, hsz, l)
termination_by next_best__loop6_m nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l
decreasing_by all_goals exact h

def next_best__loop0_body (nodes : (Array Node)) (end_offsets : (Array UInt32)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (surf_offsets : (Array UInt32)) (surf_bytes : (Array UInt8)) (filter_prefix : (Array UInt8)) (seen_offsets : (Array UInt32)) (seen_bytes : (Array UInt8)) (seen_count : UInt32) (heap : (Array Heap_Entry)) (states : (Array Astar_State)) (max_pops : UInt32) (out_path : (Array UInt32)) (out_surf : (Array UInt8)) (hsz : UInt32) (sc : UInt32) (max_heap : UInt32) (max_states : UInt32) (max_out_path : UInt32) (max_out_surf : UInt32) (pref_len : UInt32) (pops : UInt32) : Except RavenFault (Nat × (Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8) × UInt32 × UInt32 × UInt32) := do
  let mut heap := heap
  let mut states := states
  let mut out_path := out_path
  let mut out_surf := out_surf
  let mut hsz := hsz
  let mut sc := sc
  let mut pops := pops
  let t1 := hsz
  let t2 ← (_root_.Lattice.heap_pop heap t1)
  heap := t2.2
  let mut pr : Heap_Pop_Result := t2.1
  if (!pr.ok) then
    return (1, none, heap, states, out_path, out_surf, hsz, sc, pops)
  hsz := pr.size
  let t3 ← (raven_add_u32 pops (1 : UInt32))
  pops := t3
  let mut cur : Heap_Entry := pr.entry
  let mut u : Node ← (raven_aget nodes (cur.node_id.toNat : Int))
  if (decide (u.start = (0 : UInt16))) then
    let mut plen : UInt32 := (0 : UInt32)
    let mut slen : UInt32 := (0 : UInt32)
    let mut walk_node : UInt32 := cur.node_id
    let mut walk_parent : UInt32 := cur.parent
    let mut steps_left : UInt32 := (raven_ofint_u32 (cur.depth.toNat : Int))
    let mut fit : Bool := true
    let t19 ← next_best__loop1 surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf plen slen walk_node walk_parent steps_left fit
    out_path := t19.2.1
    out_surf := t19.2.2.1
    plen := t19.2.2.2.1
    slen := t19.2.2.2.2.1
    walk_node := t19.2.2.2.2.2.1
    walk_parent := t19.2.2.2.2.2.2.1
    steps_left := t19.2.2.2.2.2.2.2.1
    fit := t19.2.2.2.2.2.2.2.2
    if fit then
      let mut pref_ok : Bool := (decide (slen ≥ pref_len))
      if pref_ok then
        let mut bi : UInt32 := (0 : UInt32)
        let t24 ← next_best__loop3 filter_prefix out_surf pref_len pref_ok bi
        pref_ok := t24.2.1
        bi := t24.2.2
      if pref_ok then
        let mut dup : Bool := false
        let mut si : UInt32 := (0 : UInt32)
        let t37 ← next_best__loop4 seen_offsets seen_bytes seen_count out_surf slen dup si
        dup := t37.2.1
        si := t37.2.2
        if (!dup) then
          return (2, (some (({ heap_size := hsz, state_count := sc, pops := pops, path_len := plen, surf_len := slen, total_cost := cur.f_cost, found := true } : Next_Best_Result), heap, states, out_path, out_surf)), heap, states, out_path, out_surf, hsz, sc, pops)
  else
    if ((decide (cur.depth < (64 : UInt16))) && (decide (sc < max_states))) then
      let mut my_state : UInt32 := sc
      let t38 := (sc.toNat : Int)
      let t39 ← raven_aget states t38
      states := (← raven_aset states t38 ({ node_id := cur.node_id, parent := cur.parent, depth := cur.depth } : Astar_State))
      let t40 ← (raven_add_u32 sc (1 : UInt32))
      sc := t40
      let mut l_beg : UInt32 ← (raven_aget end_offsets (u.start.toNat : Int))
      let mut l_end : UInt32 ← (do let x42 ← (do let x41 ← (raven_add_u16 u.start (1 : UInt16)); pure (x41.toNat : Int)); (raven_aget end_offsets x42))
      let mut l : UInt32 := l_beg
      let t60 ← next_best__loop6 nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l
      heap := t60.2.1
      hsz := t60.2.2.1
      l := t60.2.2.2
  return (0, none, heap, states, out_path, out_surf, hsz, sc, pops)

def next_best__loop0 (nodes : (Array Node)) (end_offsets : (Array UInt32)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (surf_offsets : (Array UInt32)) (surf_bytes : (Array UInt8)) (filter_prefix : (Array UInt8)) (seen_offsets : (Array UInt32)) (seen_bytes : (Array UInt8)) (seen_count : UInt32) (heap : (Array Heap_Entry)) (states : (Array Astar_State)) (max_pops : UInt32) (out_path : (Array UInt32)) (out_surf : (Array UInt8)) (hsz : UInt32) (sc : UInt32) (max_heap : UInt32) (max_states : UInt32) (max_out_path : UInt32) (max_out_surf : UInt32) (pref_len : UInt32) (pops : UInt32) : Except RavenFault ((Option (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8))) × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8) × UInt32 × UInt32 × UInt32) :=
  let raven_mc : Nat := next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf hsz sc max_heap max_states max_out_path max_out_surf pref_len pops
  do
    let mut heap := heap
    let mut states := states
    let mut out_path := out_path
    let mut out_surf := out_surf
    let mut hsz := hsz
    let mut sc := sc
    let mut pops := pops
    if !((decide (pops < max_pops)) && (decide (hsz > (0 : UInt32)))) then
      return (none, heap, states, out_path, out_surf, hsz, sc, pops)
    let raven_mcur ← next_best__loop0_measure nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf hsz sc max_heap max_states max_out_path max_out_surf pref_len pops
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← next_best__loop0_body nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf hsz sc max_heap max_states max_out_path max_out_surf pref_len pops
    heap := raven_tb.2.2.1
    states := raven_tb.2.2.2.1
    out_path := raven_tb.2.2.2.2.1
    out_surf := raven_tb.2.2.2.2.2.1
    hsz := raven_tb.2.2.2.2.2.2.1
    sc := raven_tb.2.2.2.2.2.2.2.1
    pops := raven_tb.2.2.2.2.2.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, heap, states, out_path, out_surf, hsz, sc, pops)
    if raven_tb.1 == 1 then
      return (none, heap, states, out_path, out_surf, hsz, sc, pops)
    let raven_mr := next_best__loop0_measure nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf hsz sc max_heap max_states max_out_path max_out_surf pref_len pops
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf hsz sc max_heap max_states max_out_path max_out_surf pref_len pops < raven_mc then
      next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf hsz sc max_heap max_states max_out_path max_out_surf pref_len pops
    else
      if ((decide (pops < max_pops)) && (decide (hsz > (0 : UInt32)))) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, heap, states, out_path, out_surf, hsz, sc, pops)
termination_by next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf hsz sc max_heap max_states max_out_path max_out_surf pref_len pops
decreasing_by all_goals exact h

-- lattice.odin:406:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site lattice.odin:428:14: Len_In_Range (u32)
-- fault site lattice.odin:429:16: Len_In_Range (u32)
-- fault site lattice.odin:430:18: Len_In_Range (u32)
-- fault site lattice.odin:431:18: Len_In_Range (u32)
-- fault site lattice.odin:432:14: Len_In_Range (u32)
-- fault site lattice.odin:436:18: No_Overflow (u32)
-- fault site lattice.odin:442:3: No_Overflow (u32)
-- fault site lattice.odin:444:8: Index_In_Bounds (Node)
-- fault site lattice.odin:461:5: No_Overflow (u32)
-- fault site lattice.odin:462:11: Index_In_Bounds (u32)
-- fault site lattice.odin:463:11: Index_In_Bounds (u32)
-- fault site lattice.odin:463:24: No_Overflow (u32)
-- fault site lattice.odin:464:19: No_Overflow (u32)
-- fault site lattice.odin:464:29: No_Overflow (u32)
-- fault site lattice.odin:470:21: No_Overflow (u32)
-- fault site lattice.odin:471:23: Index_In_Bounds (u8)
-- fault site lattice.odin:472:6: No_Overflow (u32)
-- fault site lattice.odin:473:6: No_Overflow (u32)
-- fault site lattice.odin:475:5: No_Overflow (u32)
-- fault site lattice.odin:481:12: Index_In_Bounds (Astar_State)
-- fault site lattice.odin:493:22: No_Overflow (u32)
-- fault site lattice.odin:494:10: Index_In_Bounds (u8)
-- fault site lattice.odin:494:26: Index_In_Bounds (u8)
-- fault site lattice.odin:498:7: No_Overflow (u32)
-- fault site lattice.odin:507:22: No_Overflow (u32)
-- fault site lattice.odin:508:13: Index_In_Bounds (u32)
-- fault site lattice.odin:509:13: Index_In_Bounds (u32)
-- fault site lattice.odin:509:26: No_Overflow (u32)
-- fault site lattice.odin:510:22: No_Overflow (u32)
-- fault site lattice.odin:514:24: No_Overflow (u32)
-- fault site lattice.odin:515:12: Index_In_Bounds (u8)
-- fault site lattice.odin:515:28: Index_In_Bounds (u8)
-- fault site lattice.odin:515:39: No_Overflow (u32)
-- fault site lattice.odin:519:9: No_Overflow (u32)
-- fault site lattice.odin:526:7: No_Overflow (u32)
-- fault site lattice.odin:549:4: No_Overflow (u32)
-- fault site lattice.odin:550:13: Index_In_Bounds (u32)
-- fault site lattice.odin:551:13: Index_In_Bounds (u32)
-- fault site lattice.odin:551:25: No_Overflow (u16)
-- fault site lattice.odin:554:20: No_Overflow (u32)
-- fault site lattice.odin:555:11: Index_In_Bounds (i32)
-- fault site lattice.odin:557:12: Index_In_Bounds (Node)
-- fault site lattice.odin:558:20: Index_In_Bounds (i16)
-- fault site lattice.odin:558:26: No_Overflow (u32)
-- fault site lattice.odin:558:26: No_Overflow (u32)
-- fault site lattice.odin:559:15: No_Overflow (i32)
-- fault site lattice.odin:559:15: No_Overflow (i32)
-- fault site lattice.odin:560:15: No_Overflow (i32)
-- fault site lattice.odin:566:17: No_Overflow (u16)
-- fault site lattice.odin:569:5: No_Overflow (u32)
-- fault site lattice.odin:460:5: Index_In_Bounds (u32)
-- fault site lattice.odin:471:6: Index_In_Bounds (u32)
-- fault site lattice.odin:544:4: Index_In_Bounds (u32)
def next_best (nodes : (Array Node)) (end_offsets : (Array UInt32)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (surf_offsets : (Array UInt32)) (surf_bytes : (Array UInt8)) (filter_prefix : (Array UInt8)) (seen_offsets : (Array UInt32)) (seen_bytes : (Array UInt8)) (seen_count : UInt32) (heap : (Array Heap_Entry)) (heap_size : UInt32) (states : (Array Astar_State)) (state_count : UInt32) (max_pops : UInt32) (out_path : (Array UInt32)) (out_surf : (Array UInt8)) : Except RavenFault (Next_Best_Result × (Array Heap_Entry) × (Array Astar_State) × (Array UInt32) × (Array UInt8)) := do
  let mut heap := heap
  let mut states := states
  let mut out_path := out_path
  let mut out_surf := out_surf
  let mut hsz : UInt32 := heap_size
  let mut sc : UInt32 := state_count
  let mut max_heap : UInt32 ← (raven_len_u32 heap.size)
  let mut max_states : UInt32 ← (raven_len_u32 states.size)
  let mut max_out_path : UInt32 ← (raven_len_u32 out_path.size)
  let mut max_out_surf : UInt32 ← (raven_len_u32 out_surf.size)
  let mut pref_len : UInt32 ← (raven_len_u32 filter_prefix.size)
  let mut pops : UInt32 := (0 : UInt32)
  let t61 ← next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf hsz sc max_heap max_states max_out_path max_out_surf pref_len pops
  heap := t61.2.1
  states := t61.2.2.1
  out_path := t61.2.2.2.1
  out_surf := t61.2.2.2.2.1
  hsz := t61.2.2.2.2.2.1
  sc := t61.2.2.2.2.2.2.1
  pops := t61.2.2.2.2.2.2.2
  if let some raven_r := t61.1 then
    return raven_r
  return (({ heap_size := hsz, state_count := sc, pops := pops, path_len := (0 : UInt32), surf_len := (0 : UInt32), total_cost := (1000000000 : Int32), found := false } : Next_Best_Result), heap, states, out_path, out_surf)
-- proof obligation: a call of next_best does not fault
def next_best_no_fault (nodes : (Array Node)) (end_offsets : (Array UInt32)) (conns : (Array Int16)) (pos_count : UInt32) (fwd_cost : (Array Int32)) (surf_offsets : (Array UInt32)) (surf_bytes : (Array UInt8)) (filter_prefix : (Array UInt8)) (seen_offsets : (Array UInt32)) (seen_bytes : (Array UInt8)) (seen_count : UInt32) (heap : (Array Heap_Entry)) (heap_size : UInt32) (states : (Array Astar_State)) (state_count : UInt32) (max_pops : UInt32) (out_path : (Array UInt32)) (out_surf : (Array UInt8)) : Prop := (_root_.Lattice.next_best nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix seen_offsets seen_bytes seen_count heap heap_size states state_count max_pops out_path out_surf).toBool = true

end Lattice

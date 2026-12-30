-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: core/rank
-- source-file: rank.odin sha256=ef9a4a38b3276f1850c3a3a5b0c5b3efa5a6649dd0be0c8bcf0cc6d82677a178
-- overflow-default: wrap
-- fragment: advanced
-- check-invariants: false
-- body-sha256: 001f9ef78f2243c5ff4fcf62dcde3956714982fe347218394a7db2c2243dcc13
set_option linter.unusedVariables false
namespace Rank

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
def raven_sub_i32 (a b : Int32) : Except RavenFault Int32 := if (-2147483648 : Int) ≤ a.toInt - b.toInt ∧ a.toInt - b.toInt ≤ 2147483647 then .ok (a - b) else .error .Overflow
def raven_ofint_i64 (i : Int) : Int64 := Int64.ofInt i
def raven_add_i64 (a b : Int64) : Except RavenFault Int64 := if (-9223372036854775808 : Int) ≤ a.toInt + b.toInt ∧ a.toInt + b.toInt ≤ 9223372036854775807 then .ok (a + b) else .error .Overflow
def raven_sub_i64 (a b : Int64) : Except RavenFault Int64 := if (-9223372036854775808 : Int) ≤ a.toInt - b.toInt ∧ a.toInt - b.toInt ≤ 9223372036854775807 then .ok (a - b) else .error .Overflow
def raven_mul_i64 (a b : Int64) : Except RavenFault Int64 := if (-9223372036854775808 : Int) ≤ a.toInt * b.toInt ∧ a.toInt * b.toInt ≤ 9223372036854775807 then .ok (a * b) else .error .Overflow
def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_add_u32 (a b : UInt32) : Except RavenFault UInt32 := if a.toNat + b.toNat < 4294967296 then .ok (a + b) else .error .Overflow
def raven_sub_u32 (a b : UInt32) : Except RavenFault UInt32 := if b.toNat ≤ a.toNat then .ok (a - b) else .error .Overflow
def raven_len_u32 (n : Nat) : Except RavenFault UInt32 := if n ≤ 4294967295 then .ok (UInt32.ofNat n) else .error .Len_Overflow
def raven_ofint_u64 (i : Int) : UInt64 := UInt64.ofNat (i % 18446744073709551616).toNat
def raven_add_u64 (a b : UInt64) : Except RavenFault UInt64 := if a.toNat + b.toNat < 18446744073709551616 then .ok (a + b) else .error .Overflow
def raven_aget {α : Type} (v : Array α) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB

-- rank.odin:48:1
structure Kkc_Score where
  prob_ppm : UInt32
  exact_argmax : Bool
  valid : Bool
  deriving Repr, DecidableEq, Inhabited

-- rank.odin:55:1
structure Span where
  start : UInt32
  len : UInt32
  deriving Repr, DecidableEq, Inhabited

-- rank.odin:61:1
structure Candidate where
  lp500 : Int32
  dict_cost : Int32
  admissible : Bool
  replaces_name : Bool
  deriving Repr, DecidableEq, Inhabited

-- rank.odin:69:1
structure Choice where
  idx : UInt32
  score : Int64
  found : Bool
  deriving Repr, DecidableEq, Inhabited

def MAX_CANDIDATES : UInt32 := (16 : UInt32)
def MAX_SPANS : UInt32 := (64 : UInt32)
def MAX_TEXT_BYTES : UInt32 := (1048576 : UInt32)
def DEFAULT_LM_WEIGHT : Int32 := (10 : Int32)
def DEFAULT_DICT_WEIGHT : Int32 := (7 : Int32)
def MAX_WEIGHT : Int32 := (1000 : Int32)
def DEFAULT_CONTEXT_DICT_WEIGHT : Int32 := (0 : Int32)
def DEFAULT_BEAM_DICT_PENALTY : Int32 := (1500 : Int32)
def INF_DICT_COST : Int32 := (1000000000 : Int32)
def ROUND2_MIN_REMAINING_MS : UInt32 := (25 : UInt32)
def BEAM_MIN_REMAINING_MS : UInt32 := (60 : UInt32)
def PROB_SCALE : UInt32 := (1000000 : UInt32)
def DEFAULT_BEAM_MASS_THRESHOLD_PPM : UInt32 := (800000 : UInt32)
def DEFAULT_NAME_MARGIN : Int64 := (15000 : Int64)
def MAX_MARGIN : Int64 := (1000000000 : Int64)
def MAX_GAIN_SCORE : Int64 := (1000000000000000 : Int64)

-- rank.odin:78:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site rank.odin:79:13: No_Overflow (i64)
-- fault site rank.odin:80:15: No_Overflow (i64)
-- fault site rank.odin:81:9: No_Overflow (i64)
def mix (lp500 : Int32) (dict_cost : Int32) (lm_weight : Int32) (dict_weight : Int32) : Except RavenFault Int64 := do
  let mut lm_term : Int64 ← (raven_mul_i64 (raven_ofint_i64 lm_weight.toInt) (raven_ofint_i64 lp500.toInt))
  let mut dict_term : Int64 ← (raven_mul_i64 (raven_ofint_i64 dict_weight.toInt) (raven_ofint_i64 dict_cost.toInt))
  let t1 ← (raven_sub_i64 lm_term dict_term)
  return t1
-- proof obligation: a call of mix does not fault
def mix_no_fault (lp500 : Int32) (dict_cost : Int32) (lm_weight : Int32) (dict_weight : Int32) : Prop := (_root_.Rank.mix lp500 dict_cost lm_weight dict_weight).toBool = true

def admissible__loop0_measure (base : (Array UInt8)) (cand : (Array UInt8)) (base_spans : (Array Span)) (cand_spans : (Array Span)) (n_base : UInt32) (n_cand : UInt32) (n_spans : UInt32) (k : UInt32) : Except RavenFault Int := pure ((n_spans.toNat : Int) - (k.toNat : Int))
def admissible__loop0_m (base : (Array UInt8)) (cand : (Array UInt8)) (base_spans : (Array Span)) (cand_spans : (Array Span)) (n_base : UInt32) (n_cand : UInt32) (n_spans : UInt32) (k : UInt32) : Nat := match admissible__loop0_measure base cand base_spans cand_spans n_base n_cand n_spans k with | .ok v => v.toNat | .error _ => 0

def admissible__loop1_measure (base : (Array UInt8)) (cand : (Array UInt8)) (bs : Span) (cs : Span) (i : UInt32) : Except RavenFault Int := pure ((bs.len.toNat : Int) - (i.toNat : Int))
def admissible__loop1_m (base : (Array UInt8)) (cand : (Array UInt8)) (bs : Span) (cs : Span) (i : UInt32) : Nat := match admissible__loop1_measure base cand bs cs i with | .ok v => v.toNat | .error _ => 0

def admissible__loop1_body (base : (Array UInt8)) (cand : (Array UInt8)) (bs : Span) (cs : Span) (i : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32) := do
  let mut i := i
  let t13 ← (do let x11 ← (do let x8 ← (do let x7 ← (raven_add_u32 bs.start i); pure (x7.toNat : Int)); (raven_aget base x8)); let x12 ← (do let x10 ← (do let x9 ← (raven_add_u32 cs.start i); pure (x9.toNat : Int)); (raven_aget cand x10)); pure (decide (x11 ≠ x12)))
  if t13 then
    return (2, (some false), i)
  let t14 ← (raven_add_u32 i (1 : UInt32))
  i := t14
  return (0, none, i)

def admissible__loop1 (base : (Array UInt8)) (cand : (Array UInt8)) (bs : Span) (cs : Span) (i : UInt32) : Except RavenFault ((Option Bool) × UInt32) :=
  let raven_mc : Nat := admissible__loop1_m base cand bs cs i
  do
    let mut i := i
    if !(decide (i < bs.len)) then
      return (none, i)
    let raven_mcur ← admissible__loop1_measure base cand bs cs i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← admissible__loop1_body base cand bs cs i
    i := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, i)
    let raven_mr := admissible__loop1_measure base cand bs cs i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : admissible__loop1_m base cand bs cs i < raven_mc then
      admissible__loop1 base cand bs cs i
    else
      if (decide (i < bs.len)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, i)
termination_by admissible__loop1_m base cand bs cs i
decreasing_by all_goals exact h

def admissible__loop0_body (base : (Array UInt8)) (cand : (Array UInt8)) (base_spans : (Array Span)) (cand_spans : (Array Span)) (n_base : UInt32) (n_cand : UInt32) (n_spans : UInt32) (k : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32) := do
  let mut k := k
  let mut bs : Span ← (raven_aget base_spans (k.toNat : Int))
  let mut cs : Span ← (raven_aget cand_spans (k.toNat : Int))
  if (decide (bs.len ≠ cs.len)) then
    return (2, (some false), k)
  let t4 ← (if (decide (bs.start > n_base)) then pure true else (do let x3 ← (raven_sub_u32 n_base bs.start); pure (decide (bs.len > x3))))
  if t4 then
    return (2, (some false), k)
  let t6 ← (if (decide (cs.start > n_cand)) then pure true else (do let x5 ← (raven_sub_u32 n_cand cs.start); pure (decide (cs.len > x5))))
  if t6 then
    return (2, (some false), k)
  let mut i : UInt32 := (0 : UInt32)
  let t15 ← admissible__loop1 base cand bs cs i
  i := t15.2
  if let some raven_r := t15.1 then
    return (2, (some raven_r), k)
  let t16 ← (raven_add_u32 k (1 : UInt32))
  k := t16
  return (0, none, k)

def admissible__loop0 (base : (Array UInt8)) (cand : (Array UInt8)) (base_spans : (Array Span)) (cand_spans : (Array Span)) (n_base : UInt32) (n_cand : UInt32) (n_spans : UInt32) (k : UInt32) : Except RavenFault ((Option Bool) × UInt32) :=
  let raven_mc : Nat := admissible__loop0_m base cand base_spans cand_spans n_base n_cand n_spans k
  do
    let mut k := k
    if !(decide (k < n_spans)) then
      return (none, k)
    let raven_mcur ← admissible__loop0_measure base cand base_spans cand_spans n_base n_cand n_spans k
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← admissible__loop0_body base cand base_spans cand_spans n_base n_cand n_spans k
    k := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, k)
    let raven_mr := admissible__loop0_measure base cand base_spans cand_spans n_base n_cand n_spans k
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : admissible__loop0_m base cand base_spans cand_spans n_base n_cand n_spans k < raven_mc then
      admissible__loop0 base cand base_spans cand_spans n_base n_cand n_spans k
    else
      if (decide (k < n_spans)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, k)
termination_by admissible__loop0_m base cand base_spans cand_spans n_base n_cand n_spans k
decreasing_by all_goals exact h

-- rank.odin:86:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site rank.odin:87:12: Len_In_Range (u32)
-- fault site rank.odin:88:12: Len_In_Range (u32)
-- fault site rank.odin:89:13: Len_In_Range (u32)
-- fault site rank.odin:90:16: Len_In_Range (u32)
-- fault site rank.odin:95:18: No_Overflow (u32)
-- fault site rank.odin:96:9: Index_In_Bounds (Span)
-- fault site rank.odin:97:9: Index_In_Bounds (Span)
-- fault site rank.odin:101:36: No_Overflow (u32)
-- fault site rank.odin:104:36: No_Overflow (u32)
-- fault site rank.odin:109:19: No_Overflow (u32)
-- fault site rank.odin:110:7: Index_In_Bounds (u8)
-- fault site rank.odin:110:12: No_Overflow (u32)
-- fault site rank.odin:110:29: Index_In_Bounds (u8)
-- fault site rank.odin:110:34: No_Overflow (u32)
-- fault site rank.odin:113:4: No_Overflow (u32)
-- fault site rank.odin:115:3: No_Overflow (u32)
def admissible (base : (Array UInt8)) (cand : (Array UInt8)) (base_spans : (Array Span)) (cand_spans : (Array Span)) : Except RavenFault Bool := do
  let mut n_base : UInt32 ← (raven_len_u32 base.size)
  let mut n_cand : UInt32 ← (raven_len_u32 cand.size)
  let mut n_spans : UInt32 ← (raven_len_u32 base_spans.size)
  let t2 ← (do let x1 ← (raven_len_u32 cand_spans.size); pure (decide (n_spans ≠ x1)))
  if t2 then
    return false
  let mut k : UInt32 := (0 : UInt32)
  let t17 ← admissible__loop0 base cand base_spans cand_spans n_base n_cand n_spans k
  k := t17.2
  if let some raven_r := t17.1 then
    return raven_r
  return true
-- proof obligation: a call of admissible does not fault
def admissible_no_fault (base : (Array UInt8)) (cand : (Array UInt8)) (base_spans : (Array Span)) (cand_spans : (Array Span)) : Prop := (_root_.Rank.admissible base cand base_spans cand_spans).toBool = true

def choose__loop0_measure (items : (Array Candidate)) (lm_weight : Int32) (dict_weight : Int32) (name_margin : Int64) (n : UInt32) (best_idx : UInt32) (best_score : Int64) (found : Bool) (i : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (i.toNat : Int))
def choose__loop0_m (items : (Array Candidate)) (lm_weight : Int32) (dict_weight : Int32) (name_margin : Int64) (n : UInt32) (best_idx : UInt32) (best_score : Int64) (found : Bool) (i : UInt32) : Nat := match choose__loop0_measure items lm_weight dict_weight name_margin n best_idx best_score found i with | .ok v => v.toNat | .error _ => 0

def choose__loop0_body (items : (Array Candidate)) (lm_weight : Int32) (dict_weight : Int32) (name_margin : Int64) (n : UInt32) (best_idx : UInt32) (best_score : Int64) (found : Bool) (i : UInt32) : Except RavenFault (Nat × (Option Choice) × UInt32 × Int64 × Bool × UInt32) := do
  let mut best_idx := best_idx
  let mut best_score := best_score
  let mut found := found
  let mut i := i
  let mut item : Candidate ← (raven_aget items (i.toNat : Int))
  if item.admissible then
    let mut s : Int64 ← (_root_.Rank.mix item.lp500 item.dict_cost lm_weight dict_weight)
    if item.replaces_name then
      let t1 ← (raven_sub_i64 s name_margin)
      s := t1
    if ((!found) || (decide (s > best_score))) then
      best_idx := i
      best_score := s
      found := true
  let t2 ← (raven_add_u32 i (1 : UInt32))
  i := t2
  return (0, none, best_idx, best_score, found, i)

def choose__loop0 (items : (Array Candidate)) (lm_weight : Int32) (dict_weight : Int32) (name_margin : Int64) (n : UInt32) (best_idx : UInt32) (best_score : Int64) (found : Bool) (i : UInt32) : Except RavenFault ((Option Choice) × UInt32 × Int64 × Bool × UInt32) :=
  let raven_mc : Nat := choose__loop0_m items lm_weight dict_weight name_margin n best_idx best_score found i
  do
    let mut best_idx := best_idx
    let mut best_score := best_score
    let mut found := found
    let mut i := i
    if !(decide (i < n)) then
      return (none, best_idx, best_score, found, i)
    let raven_mcur ← choose__loop0_measure items lm_weight dict_weight name_margin n best_idx best_score found i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← choose__loop0_body items lm_weight dict_weight name_margin n best_idx best_score found i
    best_idx := raven_tb.2.2.1
    best_score := raven_tb.2.2.2.1
    found := raven_tb.2.2.2.2.1
    i := raven_tb.2.2.2.2.2
    let raven_mr := choose__loop0_measure items lm_weight dict_weight name_margin n best_idx best_score found i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : choose__loop0_m items lm_weight dict_weight name_margin n best_idx best_score found i < raven_mc then
      choose__loop0 items lm_weight dict_weight name_margin n best_idx best_score found i
    else
      if (decide (i < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, best_idx, best_score, found, i)
termination_by choose__loop0_m items lm_weight dict_weight name_margin n best_idx best_score found i
decreasing_by all_goals exact h

-- rank.odin:124:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site rank.odin:125:7: Len_In_Range (u32)
-- fault site rank.odin:131:18: No_Overflow (u32)
-- fault site rank.odin:132:11: Index_In_Bounds (Candidate)
-- fault site rank.odin:136:5: No_Overflow (i64)
-- fault site rank.odin:144:3: No_Overflow (u32)
def choose (items : (Array Candidate)) (lm_weight : Int32) (dict_weight : Int32) (name_margin : Int64) : Except RavenFault Choice := do
  let mut n : UInt32 ← (raven_len_u32 items.size)
  let mut best_idx : UInt32 := (0 : UInt32)
  let mut best_score : Int64 := (0 : Int64)
  let mut found : Bool := false
  let mut i : UInt32 := (0 : UInt32)
  let t3 ← choose__loop0 items lm_weight dict_weight name_margin n best_idx best_score found i
  best_idx := t3.2.1
  best_score := t3.2.2.1
  found := t3.2.2.2.1
  i := t3.2.2.2.2
  return ({ idx := best_idx, score := best_score, found := found } : Choice)
-- proof obligation: a call of choose does not fault
def choose_no_fault (items : (Array Candidate)) (lm_weight : Int32) (dict_weight : Int32) (name_margin : Int64) : Prop := (_root_.Rank.choose items lm_weight dict_weight name_margin).toBool = true

-- rank.odin:151:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site rank.odin:152:9: No_Overflow (i64)
def gain (cand_score : Int64) (orig_score : Int64) : Except RavenFault Int64 := do
  let t1 ← (raven_sub_i64 cand_score orig_score)
  return t1
-- proof obligation: a call of gain does not fault
def gain_no_fault (cand_score : Int64) (orig_score : Int64) : Prop := (_root_.Rank.gain cand_score orig_score).toBool = true

-- rank.odin:160:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def effective_dict_weight (dict_weight : Int32) (context_dict_weight : Int32) (use_context_weight : Bool) (has_context : Bool) : Except RavenFault Int32 := do
  if (use_context_weight && has_context) then
    return context_dict_weight
  return dict_weight
-- proof obligation: a call of effective_dict_weight does not fault
def effective_dict_weight_no_fault (dict_weight : Int32) (context_dict_weight : Int32) (use_context_weight : Bool) (has_context : Bool) : Prop := (_root_.Rank.effective_dict_weight dict_weight context_dict_weight use_context_weight has_context).toBool = true

-- rank.odin:175:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site rank.odin:180:9: No_Overflow (i64)
-- fault site rank.odin:184:11: No_Overflow (i64)
-- fault site rank.odin:185:10: No_Overflow (i32)
def beam_candidate_cost (base_cost : Int32) (beam_penalty : Int32) : Except RavenFault Int32 := do
  let mut pen : Int32 := beam_penalty
  if (decide (pen < (0 : Int32))) then
    pen := (0 : Int32)
  let mut sum : Int64 ← (raven_add_i64 (raven_ofint_i64 base_cost.toInt) (raven_ofint_i64 pen.toInt))
  if (decide (sum > (raven_ofint_i64 (1000000000 : Int32).toInt))) then
    return (1000000000 : Int32)
  let t2 ← (do let x1 ← (raven_sub_i64 (0 : Int64) (raven_ofint_i64 (1000000000 : Int32).toInt)); pure (decide (sum < x1)))
  if t2 then
    let t3 ← (raven_sub_i32 (0 : Int32) (1000000000 : Int32))
    return t3
  return (raven_ofint_i32 sum.toInt)
-- proof obligation: a call of beam_candidate_cost does not fault
def beam_candidate_cost_no_fault (base_cost : Int32) (beam_penalty : Int32) : Prop := (_root_.Rank.beam_candidate_cost base_cost beam_penalty).toBool = true

def any_exact_argmax__loop0_measure (scores : (Array Kkc_Score)) (n : UInt32) (found : Bool) (i : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (i.toNat : Int))
def any_exact_argmax__loop0_m (scores : (Array Kkc_Score)) (n : UInt32) (found : Bool) (i : UInt32) : Nat := match any_exact_argmax__loop0_measure scores n found i with | .ok v => v.toNat | .error _ => 0

def any_exact_argmax__loop0_body (scores : (Array Kkc_Score)) (n : UInt32) (found : Bool) (i : UInt32) : Except RavenFault (Nat × (Option Bool) × Bool × UInt32) := do
  let mut found := found
  let mut i := i
  let mut sc : Kkc_Score ← (raven_aget scores (i.toNat : Int))
  if ((!sc.valid) || (decide (sc.prob_ppm > (1000000 : UInt32)))) then
    return (2, (some false), found, i)
  if sc.exact_argmax then
    found := true
  let t1 ← (raven_add_u32 i (1 : UInt32))
  i := t1
  return (0, none, found, i)

def any_exact_argmax__loop0 (scores : (Array Kkc_Score)) (n : UInt32) (found : Bool) (i : UInt32) : Except RavenFault ((Option Bool) × Bool × UInt32) :=
  let raven_mc : Nat := any_exact_argmax__loop0_m scores n found i
  do
    let mut found := found
    let mut i := i
    if !(decide (i < n)) then
      return (none, found, i)
    let raven_mcur ← any_exact_argmax__loop0_measure scores n found i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← any_exact_argmax__loop0_body scores n found i
    found := raven_tb.2.2.1
    i := raven_tb.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, found, i)
    let raven_mr := any_exact_argmax__loop0_measure scores n found i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : any_exact_argmax__loop0_m scores n found i < raven_mc then
      any_exact_argmax__loop0 scores n found i
    else
      if (decide (i < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, found, i)
termination_by any_exact_argmax__loop0_m scores n found i
decreasing_by all_goals exact h

-- rank.odin:193:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site rank.odin:194:7: Len_In_Range (u32)
-- fault site rank.odin:201:18: No_Overflow (u32)
-- fault site rank.odin:202:9: Index_In_Bounds (Kkc_Score)
-- fault site rank.odin:209:3: No_Overflow (u32)
def any_exact_argmax (scores : (Array Kkc_Score)) : Except RavenFault Bool := do
  let mut n : UInt32 ← (raven_len_u32 scores.size)
  if (decide (n = (0 : UInt32))) then
    return false
  let mut found : Bool := false
  let mut i : UInt32 := (0 : UInt32)
  let t2 ← any_exact_argmax__loop0 scores n found i
  found := t2.2.1
  i := t2.2.2
  if let some raven_r := t2.1 then
    return raven_r
  return found
-- proof obligation: a call of any_exact_argmax does not fault
def any_exact_argmax_no_fault (scores : (Array Kkc_Score)) : Prop := (_root_.Rank.any_exact_argmax scores).toBool = true

def should_run_generation__loop0_measure (scores : (Array Kkc_Score)) (n : UInt32) (any_exact : Bool) (mass : UInt64) (i : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (i.toNat : Int))
def should_run_generation__loop0_m (scores : (Array Kkc_Score)) (n : UInt32) (any_exact : Bool) (mass : UInt64) (i : UInt32) : Nat := match should_run_generation__loop0_measure scores n any_exact mass i with | .ok v => v.toNat | .error _ => 0

def should_run_generation__loop0_body (scores : (Array Kkc_Score)) (n : UInt32) (any_exact : Bool) (mass : UInt64) (i : UInt32) : Except RavenFault (Nat × (Option Bool) × Bool × UInt64 × UInt32) := do
  let mut any_exact := any_exact
  let mut mass := mass
  let mut i := i
  let mut sc : Kkc_Score ← (raven_aget scores (i.toNat : Int))
  if ((!sc.valid) || (decide (sc.prob_ppm > (1000000 : UInt32)))) then
    return (2, (some true), any_exact, mass, i)
  if sc.exact_argmax then
    any_exact := true
  let t1 ← (raven_add_u64 mass (raven_ofint_u64 (sc.prob_ppm.toNat : Int)))
  mass := t1
  let t2 ← (raven_add_u32 i (1 : UInt32))
  i := t2
  return (0, none, any_exact, mass, i)

def should_run_generation__loop0 (scores : (Array Kkc_Score)) (n : UInt32) (any_exact : Bool) (mass : UInt64) (i : UInt32) : Except RavenFault ((Option Bool) × Bool × UInt64 × UInt32) :=
  let raven_mc : Nat := should_run_generation__loop0_m scores n any_exact mass i
  do
    let mut any_exact := any_exact
    let mut mass := mass
    let mut i := i
    if !(decide (i < n)) then
      return (none, any_exact, mass, i)
    let raven_mcur ← should_run_generation__loop0_measure scores n any_exact mass i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← should_run_generation__loop0_body scores n any_exact mass i
    any_exact := raven_tb.2.2.1
    mass := raven_tb.2.2.2.1
    i := raven_tb.2.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, any_exact, mass, i)
    let raven_mr := should_run_generation__loop0_measure scores n any_exact mass i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : should_run_generation__loop0_m scores n any_exact mass i < raven_mc then
      should_run_generation__loop0 scores n any_exact mass i
    else
      if (decide (i < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, any_exact, mass, i)
termination_by should_run_generation__loop0_m scores n any_exact mass i
decreasing_by all_goals exact h

-- rank.odin:222:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site rank.odin:237:7: Len_In_Range (u32)
-- fault site rank.odin:245:18: No_Overflow (u32)
-- fault site rank.odin:246:9: Index_In_Bounds (Kkc_Score)
-- fault site rank.odin:253:3: No_Overflow (u64)
-- fault site rank.odin:254:3: No_Overflow (u32)
def should_run_generation (live : Bool) (has_generator : Bool) (has_constraints : Bool) (has_deadline : Bool) (remaining_ms : UInt32) (scores : (Array Kkc_Score)) (mass_threshold_ppm : UInt32) : Except RavenFault Bool := do
  if ((live || (!has_generator)) || has_constraints) then
    return false
  if (has_deadline && (decide (remaining_ms < (60 : UInt32)))) then
    return false
  let mut n : UInt32 ← (raven_len_u32 scores.size)
  if (decide (n = (0 : UInt32))) then
    return true
  let mut any_exact : Bool := false
  let mut mass : UInt64 := (0 : UInt64)
  let mut i : UInt32 := (0 : UInt32)
  let t3 ← should_run_generation__loop0 scores n any_exact mass i
  any_exact := t3.2.1
  mass := t3.2.2.1
  i := t3.2.2.2
  if let some raven_r := t3.1 then
    return raven_r
  if (!any_exact) then
    return true
  return (decide (mass < (raven_ofint_u64 (mass_threshold_ppm.toNat : Int))))
-- proof obligation: a call of should_run_generation does not fault
def should_run_generation_no_fault (live : Bool) (has_generator : Bool) (has_constraints : Bool) (has_deadline : Bool) (remaining_ms : UInt32) (scores : (Array Kkc_Score)) (mass_threshold_ppm : UInt32) : Prop := (_root_.Rank.should_run_generation live has_generator has_constraints has_deadline remaining_ms scores mass_threshold_ppm).toBool = true

-- rank.odin:267:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def should_run_live_generation (has_generator : Bool) (has_constraints : Bool) (has_deadline : Bool) (remaining_ms : UInt32) (scores : (Array Kkc_Score)) : Except RavenFault Bool := do
  if ((!has_generator) || has_constraints) then
    return false
  if (has_deadline && (decide (remaining_ms < (60 : UInt32)))) then
    return false
  let t2 ← (do let x1 ← (_root_.Rank.any_exact_argmax scores); pure (!x1))
  return t2
-- proof obligation: a call of should_run_live_generation does not fault
def should_run_live_generation_no_fault (has_generator : Bool) (has_constraints : Bool) (has_deadline : Bool) (remaining_ms : UInt32) (scores : (Array Kkc_Score)) : Prop := (_root_.Rank.should_run_live_generation has_generator has_constraints has_deadline remaining_ms scores).toBool = true

end Rank

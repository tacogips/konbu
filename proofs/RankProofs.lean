import proofs.extracted.Rank

namespace Rank

-- ============================================================================
-- Independent specifications
-- ============================================================================

/-- Exact mathematical mixed score as an unbounded integer. -/
def specMixInt (lp500 dict_cost lm_weight dict_weight : Int32) : Int :=
  lm_weight.toInt * lp500.toInt - dict_weight.toInt * dict_cost.toInt

/-- Exact effective score of a candidate, applying `name_margin` when `replaces_name` is true. -/
def specEffInt (c : Candidate) (lm_weight dict_weight : Int32) (name_margin : Int64) : Int :=
  specMixInt c.lp500 c.dict_cost lm_weight dict_weight - (if c.replaces_name then name_margin.toInt else 0)

/-- True iff `bs` in `base` and `cs` in `cand` are in-bounds, equal-length, and byte-identical. -/
def specSpanMatch (base cand : Array UInt8) (bs cs : Span) : Prop :=
  bs.len = cs.len ∧
  bs.start.toNat + bs.len.toNat ≤ base.size ∧
  cs.start.toNat + cs.len.toNat ≤ cand.size ∧
  ∀ (i : Nat), i < bs.len.toNat →
    (hb : bs.start.toNat + i < base.size) →
    (hc : cs.start.toNat + i < cand.size) →
    base[bs.start.toNat + i] = cand[cs.start.toNat + i]

/-- Independent specification of admissibility: all protected/fixed spans match byte-for-byte. -/
def specAdmissible (base cand : Array UInt8) (base_spans cand_spans : Array Span) : Prop :=
  base_spans.size = cand_spans.size ∧
  ∀ (k : Nat) (hk : k < base_spans.size) (hk' : k < cand_spans.size),
    specSpanMatch base cand base_spans[k] cand_spans[k]

-- ============================================================================
-- Helper lemmas for extracted primitives
-- ============================================================================

private theorem u32_eq {a b : UInt32} (h : a.toNat = b.toNat) : a = b :=
  UInt32.toNat_inj.mp h

private theorem ebind_ok {ε α β : Type} (a : α) (f : α → Except ε β) :
    (Except.ok a >>= f) = f a := rfl

private theorem u32_len_ok {n : Nat} (h : n ≤ 4294967295) :
    raven_len_u32 n = .ok (UInt32.ofNat n) := by
  unfold raven_len_u32
  simp [h]

private theorem u32_add_ok {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    raven_add_u32 a b = .ok (a + b) := by
  unfold raven_add_u32
  simp [h]

private theorem u32_sub_ok {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    raven_sub_u32 a b = .ok (a - b) := by
  unfold raven_sub_u32
  simp [h]

private theorem u32_ofNat_toNat {n : Nat} (h : n < 4294967296) :
    (UInt32.ofNat n).toNat = n := by
  simp [UInt32.toNat_ofNat', h]

private theorem u32_add_toNat {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    (a + b).toNat = a.toNat + b.toNat := by
  rw [UInt32.toNat_add]
  exact Nat.mod_eq_of_lt h

private theorem u32_sub_toNat {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    (a - b).toNat = a.toNat - b.toNat :=
  UInt32.toNat_sub_of_le a b (UInt32.le_iff_toNat_le.mpr h)

private theorem aget_ok_val {α : Type} (v : Array α) (i : Nat) (h : i < v.size) :
    raven_aget v (i : Int) = .ok v[i] := by
  unfold raven_aget
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (v.size : Int) := by omega
  simp [hc]

private theorem i32_bounds (x : Int32) :
    (-2147483648 : Int) ≤ x.toInt ∧ x.toInt ≤ 2147483647 := by
  have h1 := x.le_toInt
  have h2 := x.toInt_le
  have hmin : Int32.minValue.toInt = -2147483648 := by decide
  have hmax : Int32.maxValue.toInt = 2147483647 := by decide
  omega

private theorem i64_ofInt_toInt {x : Int}
    (hlo : (-9223372036854775808 : Int) ≤ x)
    (hhi : x ≤ 9223372036854775807) :
    (Int64.ofInt x).toInt = x := by
  rw [Int64.toInt_ofInt]
  have hsz : (Int64.size : Int) = 18446744073709551616 := by decide
  exact Int.bmod_eq_of_le (by omega) (by omega)

private theorem i64_mul_ok {a b : Int64}
    (hlo : (-9223372036854775808 : Int) ≤ a.toInt * b.toInt)
    (hhi : a.toInt * b.toInt ≤ 9223372036854775807) :
    raven_mul_i64 a b = .ok (a * b) ∧ (a * b).toInt = a.toInt * b.toInt := by
  have hsz : (Int64.size : Int) = 18446744073709551616 := by decide
  constructor
  · unfold raven_mul_i64
    simp [hlo, hhi]
  · rw [Int64.toInt_mul]
    exact Int.bmod_eq_of_le (by omega) (by omega)

private theorem i64_sub_ok {a b : Int64}
    (hlo : (-9223372036854775808 : Int) ≤ a.toInt - b.toInt)
    (hhi : a.toInt - b.toInt ≤ 9223372036854775807) :
    raven_sub_i64 a b = .ok (a - b) ∧ (a - b).toInt = a.toInt - b.toInt := by
  have hsz : (Int64.size : Int) = 18446744073709551616 := by decide
  constructor
  · unfold raven_sub_i64
    simp [hlo, hhi]
  · rw [Int64.toInt_sub]
    exact Int.bmod_eq_of_le (by omega) (by omega)

private theorem prod_i32_bounds (w x : Int32)
    (hwlo : (-MAX_WEIGHT.toInt : Int) ≤ w.toInt)
    (hwhi : w.toInt ≤ MAX_WEIGHT.toInt) :
    (-2147483648000 : Int) ≤ w.toInt * x.toInt ∧ w.toInt * x.toInt ≤ 2147483648000 := by
  have hx := i32_bounds x
  have hmax : MAX_WEIGHT.toInt = 1000 := by decide
  have hwn : w.toInt.natAbs ≤ 1000 := by omega
  have hxn : x.toInt.natAbs ≤ 2147483648 := by omega
  have hprod : (w.toInt * x.toInt).natAbs ≤ 2147483648000 := by
    rw [Int.natAbs_mul]
    exact Nat.mul_le_mul hwn hxn
  omega

-- ============================================================================
-- 1. mix
-- ============================================================================

theorem mix_exact (lp500 dict_cost lm_weight dict_weight : Int32)
    (hlm_lo : (-MAX_WEIGHT.toInt : Int) ≤ lm_weight.toInt)
    (hlm_hi : lm_weight.toInt ≤ MAX_WEIGHT.toInt)
    (hdict_lo : (-MAX_WEIGHT.toInt : Int) ≤ dict_weight.toInt)
    (hdict_hi : dict_weight.toInt ≤ MAX_WEIGHT.toInt) :
    ∃ r : Int64,
      mix lp500 dict_cost lm_weight dict_weight = .ok r ∧
      r.toInt = specMixInt lp500 dict_cost lm_weight dict_weight := by
  have hlp := i32_bounds lp500
  have hdc := i32_bounds dict_cost
  have hlm := i32_bounds lm_weight
  have hdw := i32_bounds dict_weight
  have h_lm_toInt : (raven_ofint_i64 lm_weight.toInt).toInt = lm_weight.toInt :=
    i64_ofInt_toInt (by omega) (by omega)
  have h_lp_toInt : (raven_ofint_i64 lp500.toInt).toInt = lp500.toInt :=
    i64_ofInt_toInt (by omega) (by omega)
  have h_dw_toInt : (raven_ofint_i64 dict_weight.toInt).toInt = dict_weight.toInt :=
    i64_ofInt_toInt (by omega) (by omega)
  have h_dc_toInt : (raven_ofint_i64 dict_cost.toInt).toInt = dict_cost.toInt :=
    i64_ofInt_toInt (by omega) (by omega)
  have hp1 := prod_i32_bounds lm_weight lp500 hlm_lo hlm_hi
  have hp2 := prod_i32_bounds dict_weight dict_cost hdict_lo hdict_hi
  have hm1 := i64_mul_ok
    (a := raven_ofint_i64 lm_weight.toInt)
    (b := raven_ofint_i64 lp500.toInt)
    (by rw [h_lm_toInt, h_lp_toInt]; omega)
    (by rw [h_lm_toInt, h_lp_toInt]; omega)
  have hm2 := i64_mul_ok
    (a := raven_ofint_i64 dict_weight.toInt)
    (b := raven_ofint_i64 dict_cost.toInt)
    (by rw [h_dw_toInt, h_dc_toInt]; omega)
    (by rw [h_dw_toInt, h_dc_toInt]; omega)
  have hsub := i64_sub_ok
    (a := raven_ofint_i64 lm_weight.toInt * raven_ofint_i64 lp500.toInt)
    (b := raven_ofint_i64 dict_weight.toInt * raven_ofint_i64 dict_cost.toInt)
    (by rw [hm1.2, hm2.2, h_lm_toInt, h_lp_toInt, h_dw_toInt, h_dc_toInt]; omega)
    (by rw [hm1.2, hm2.2, h_lm_toInt, h_lp_toInt, h_dw_toInt, h_dc_toInt]; omega)
  refine ⟨raven_ofint_i64 lm_weight.toInt * raven_ofint_i64 lp500.toInt -
          raven_ofint_i64 dict_weight.toInt * raven_ofint_i64 dict_cost.toInt, ?_, ?_⟩
  · unfold mix
    simp only [bind, Except.bind, hm1.1, hm2.1, hsub.1]
  · rw [hsub.2, hm1.2, hm2.2, h_lm_toInt, h_lp_toInt, h_dw_toInt, h_dc_toInt]
    rfl

theorem mix_ok (lp500 dict_cost lm_weight dict_weight : Int32)
    (hlm_lo : (-MAX_WEIGHT.toInt : Int) ≤ lm_weight.toInt)
    (hlm_hi : lm_weight.toInt ≤ MAX_WEIGHT.toInt)
    (hdict_lo : (-MAX_WEIGHT.toInt : Int) ≤ dict_weight.toInt)
    (hdict_hi : dict_weight.toInt ≤ MAX_WEIGHT.toInt) :
    mix_no_fault lp500 dict_cost lm_weight dict_weight := by
  obtain ⟨r, hr, _⟩ := mix_exact lp500 dict_cost lm_weight dict_weight hlm_lo hlm_hi hdict_lo hdict_hi
  unfold mix_no_fault
  rw [hr]
  rfl

theorem mix_ok_witness :
    ∃ (_ _ lm_weight dict_weight : Int32),
      ∃ (_ : (-MAX_WEIGHT.toInt : Int) ≤ lm_weight.toInt),
      ∃ (_ : lm_weight.toInt ≤ MAX_WEIGHT.toInt),
      ∃ (_ : (-MAX_WEIGHT.toInt : Int) ≤ dict_weight.toInt),
      ∃ (_ : dict_weight.toInt ≤ MAX_WEIGHT.toInt),
        True :=
  ⟨0, 0, DEFAULT_LM_WEIGHT, DEFAULT_DICT_WEIGHT,
   by decide, by decide, by decide, by decide, trivial⟩

-- ============================================================================
-- 2. admissible
-- ============================================================================

private theorem admissible_loop1_done (base cand : Array UInt8) (bs cs : Span) (i : UInt32)
    (h : ¬ (i < bs.len)) :
    admissible__loop1 base cand bs cs i = .ok (none, i) := by
  rw [admissible__loop1]
  simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem admissible_loop1_step (base cand : Array UInt8) (bs cs : Span) (i : UInt32)
    (hi : i < bs.len)
    (hbs : bs.start.toNat + bs.len.toNat ≤ base.size)
    (hcs : cs.start.toNat + bs.len.toNat ≤ cand.size)
    (hbn : base.size ≤ MAX_TEXT_BYTES.toNat)
    (hcn : cand.size ≤ MAX_TEXT_BYTES.toNat) :
    (base[bs.start.toNat + i.toNat]'(by have := UInt32.lt_iff_toNat_lt.mp hi; omega) ≠
     cand[cs.start.toNat + i.toNat]'(by have := UInt32.lt_iff_toNat_lt.mp hi; omega) →
      admissible__loop1 base cand bs cs i = .ok (some false, i)) ∧
    (base[bs.start.toNat + i.toNat]'(by have := UInt32.lt_iff_toNat_lt.mp hi; omega) =
     cand[cs.start.toNat + i.toNat]'(by have := UInt32.lt_iff_toNat_lt.mp hi; omega) →
      admissible__loop1 base cand bs cs i = admissible__loop1 base cand bs cs (i + 1)) := by
  have hilt : i.toNat < bs.len.toNat := UInt32.lt_iff_toNat_lt.mp hi
  have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by rfl
  have h_badd : bs.start.toNat + i.toNat < 4294967296 := by omega
  have h_cadd : cs.start.toNat + i.toNat < 4294967296 := by omega
  have h_bi : bs.start.toNat + i.toNat < base.size := by omega
  have h_ci : cs.start.toNat + i.toNat < cand.size := by omega
  have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
    have : (1 : UInt32).toNat = 1 := rfl; omega
  have h_bto : (bs.start + i).toNat = bs.start.toNat + i.toNat := u32_add_toNat h_badd
  have h_cto : (cs.start + i).toNat = cs.start.toNat + i.toNat := u32_add_toNat h_cadd
  have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
  constructor
  · intro hne
    have hbody : admissible__loop1_body base cand bs cs i = .ok (2, some false, i) := by
      unfold admissible__loop1_body
      dsimp only
      rw [u32_add_ok h_badd, ebind_ok]
      simp only [pure, Except.pure, h_bto]
      rw [ebind_ok, aget_ok_val base (bs.start.toNat + i.toNat) h_bi, ebind_ok]
      rw [u32_add_ok h_cadd, ebind_ok]
      simp only [h_cto]
      rw [ebind_ok, aget_ok_val cand (cs.start.toNat + i.toNat) h_ci, ebind_ok]
      simp [hne, bind, Except.bind]
    rw [admissible__loop1]
    have hnonneg : ¬ ((bs.len.toNat : Int) - (i.toNat : Int) < 0) := by omega
    simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
      admissible__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
    rfl
  · intro heq
    have hbody : admissible__loop1_body base cand bs cs i = .ok (0, none, i + 1) := by
      unfold admissible__loop1_body
      dsimp only
      rw [u32_add_ok h_badd, ebind_ok]
      simp only [pure, Except.pure, h_bto]
      rw [ebind_ok, aget_ok_val base (bs.start.toNat + i.toNat) h_bi, ebind_ok]
      rw [u32_add_ok h_cadd, ebind_ok]
      simp only [h_cto]
      rw [ebind_ok, aget_ok_val cand (cs.start.toNat + i.toNat) h_ci, ebind_ok]
      simp only [heq, ne_eq, not_true_eq_false, decide_false, Bool.false_eq_true, ↓reduceIte, ebind_ok]
      rw [u32_add_ok h_iadd, ebind_ok]
    have hdec : admissible__loop1_m base cand bs cs (i + 1) < admissible__loop1_m base cand bs cs i := by
      unfold admissible__loop1_m admissible__loop1_measure
      simp only [pure, Except.pure]
      rw [h_i1]; omega
    have hnonneg : ¬ ((bs.len.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((bs.len.toNat : Int) - ((i + 1).toNat : Int) < (bs.len.toNat : Int) - (i.toNat : Int)) := by
      rw [h_i1]; omega
    rw [admissible__loop1]
    simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
      admissible__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
      hstrict, hdec, ↓reduceDIte]
    rfl

private theorem admissible_loop1_spec (base cand : Array UInt8) (bs cs : Span)
    (hbs : bs.start.toNat + bs.len.toNat ≤ base.size)
    (hcs : cs.start.toNat + bs.len.toNat ≤ cand.size)
    (hbn : base.size ≤ MAX_TEXT_BYTES.toNat)
    (hcn : cand.size ≤ MAX_TEXT_BYTES.toNat) :
    ∀ (rem : Nat) (i : UInt32), bs.len.toNat - i.toNat = rem → i.toNat ≤ bs.len.toNat →
      ∃ (r : Option Bool) (j : UInt32),
        admissible__loop1 base cand bs cs i = .ok (r, j) ∧
        (r = none ∨ r = some false) ∧
        (r = none ↔ ∀ (t : Nat), i.toNat ≤ t → (ht : t < bs.len.toNat) →
          base[bs.start.toNat + t]'(by omega) = cand[cs.start.toNat + t]'(by omega)) := by
  intro rem
  induction rem with
  | zero =>
    intro i hrem hle
    have hge : ¬ (i < bs.len) := by
      intro hlt; have := UInt32.lt_iff_toNat_lt.mp hlt; omega
    refine ⟨none, i, admissible_loop1_done base cand bs cs i hge, Or.inl rfl, ?_⟩
    constructor
    · intro _ t ht1 ht2; omega
    · intro _; rfl
  | succ rem ih =>
    intro i hrem hle
    have hilt : i.toNat < bs.len.toNat := by omega
    have hi : i < bs.len := UInt32.lt_iff_toNat_lt.mpr hilt
    have hstep := admissible_loop1_step base cand bs cs i hi hbs hcs hbn hcn
    by_cases hbyte : base[bs.start.toNat + i.toNat]'(by omega) = cand[cs.start.toNat + i.toNat]'(by omega)
    · have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by rfl
      have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
      obtain ⟨r, j, hok, hror, hiff⟩ := ih (i + 1) (by omega) (by omega)
      refine ⟨r, j, by rw [hstep.2 hbyte, hok], hror, ?_⟩
      rw [hiff]
      constructor
      · intro hall t ht1 ht2
        by_cases hti : t = i.toNat
        · subst hti; exact hbyte
        · exact hall t (by omega) ht2
      · intro hall t ht1 ht2
        exact hall t (by omega) ht2
    · refine ⟨some false, i, hstep.1 hbyte, Or.inr rfl, ?_⟩
      constructor
      · intro h; cases h
      · intro hall
        exact absurd (hall i.toNat (Nat.le_refl _) hilt) hbyte

private theorem admissible_loop0_done (base cand : Array UInt8)
    (base_spans cand_spans : Array Span) (n_base n_cand n_spans k : UInt32)
    (h : ¬ (k < n_spans)) :
    admissible__loop0 base cand base_spans cand_spans n_base n_cand n_spans k = .ok (none, k) := by
  rw [admissible__loop0]
  simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem admissible_loop0_spec (base cand : Array UInt8)
    (base_spans cand_spans : Array Span) (n_base n_cand n_spans : UInt32)
    (hnb : n_base.toNat = base.size)
    (hnc : n_cand.toNat = cand.size)
    (hns : n_spans.toNat = base_spans.size)
    (heq_sz : base_spans.size = cand_spans.size)
    (hbn : base.size ≤ MAX_TEXT_BYTES.toNat)
    (hcn : cand.size ≤ MAX_TEXT_BYTES.toNat)
    (hsn : base_spans.size ≤ MAX_SPANS.toNat) :
    ∀ (rem : Nat) (k : UInt32), n_spans.toNat - k.toNat = rem → k.toNat ≤ n_spans.toNat →
      ∃ (r : Option Bool) (k' : UInt32),
        admissible__loop0 base cand base_spans cand_spans n_base n_cand n_spans k = .ok (r, k') ∧
        (r = none ∨ r = some false) ∧
        (r = none ↔ ∀ (t : Nat), k.toNat ≤ t → (ht : t < base_spans.size) →
          specSpanMatch base cand base_spans[t] (cand_spans[t]'(by omega))) := by
  intro rem
  induction rem with
  | zero =>
    intro k hrem hle
    have hge : ¬ (k < n_spans) := by
      intro hlt; have := UInt32.lt_iff_toNat_lt.mp hlt; omega
    refine ⟨none, k, admissible_loop0_done base cand base_spans cand_spans n_base n_cand n_spans k hge, Or.inl rfl, ?_⟩
    constructor
    · intro _ t ht1 ht2; omega
    · intro _; rfl
  | succ rem ih =>
    intro k hrem hle
    have hklt : k.toNat < n_spans.toNat := by omega
    have hk : k < n_spans := UInt32.lt_iff_toNat_lt.mpr hklt
    have hkb : k.toNat < base_spans.size := by omega
    have hkc : k.toNat < cand_spans.size := by omega
    let bs := base_spans[k.toNat]
    let cs := cand_spans[k.toNat]
    have hmaxs : MAX_SPANS.toNat = 64 := rfl
    have hmaxt : MAX_TEXT_BYTES.toNat = 1048576 := rfl
    have hnonneg : ¬ ((n_spans.toNat : Int) - (k.toNat : Int) < 0) := by omega
    by_cases hlen : bs.len = cs.len
    · by_cases hbs_ok : bs.start.toNat + bs.len.toNat ≤ base.size
      · by_cases hcs_ok : cs.start.toNat + cs.len.toNat ≤ cand.size
        · have hbs_s : ¬ (bs.start > n_base) := by
            intro hgt; have := UInt32.lt_iff_toNat_lt.mp hgt; omega
          have hbs_sub : bs.start.toNat ≤ n_base.toNat := by omega
          have hbs_l : ¬ (bs.len > n_base - bs.start) := by
            intro hgt
            have h1 := UInt32.lt_iff_toNat_lt.mp hgt
            rw [u32_sub_toNat hbs_sub] at h1; omega
          have hcs_s : ¬ (cs.start > n_cand) := by
            intro hgt; have := UInt32.lt_iff_toNat_lt.mp hgt; omega
          have hcs_sub : cs.start.toNat ≤ n_cand.toNat := by omega
          have hcs_l : ¬ (cs.len > n_cand - cs.start) := by
            intro hgt
            have h1 := UInt32.lt_iff_toNat_lt.mp hgt
            rw [u32_sub_toNat hcs_sub] at h1; omega
          have hcs_ok' : cs.start.toNat + bs.len.toNat ≤ cand.size := by rw [hlen]; exact hcs_ok
          obtain ⟨r1, j1, h1ok, h1or, h1iff⟩ :=
            admissible_loop1_spec base cand bs cs hbs_ok hcs_ok' hbn hcn bs.len.toNat 0
              (by simp) (by simp)
          cases h1or with
          | inl hr1 =>
            subst hr1
            have h_kadd : k.toNat + (1 : UInt32).toNat < 4294967296 := by
              have : (1 : UInt32).toNat = 1 := rfl; omega
            have h_k1 : (k + 1).toNat = k.toNat + 1 := by rw [u32_add_toNat h_kadd]; rfl
            have hbody : admissible__loop0_body base cand base_spans cand_spans n_base n_cand n_spans k =
                .ok (0, none, k + 1) := by
              unfold admissible__loop0_body
              dsimp only
              rw [aget_ok_val base_spans k.toNat hkb, ebind_ok]
              rw [aget_ok_val cand_spans k.toNat hkc, ebind_ok]
              have hbs_eq : base_spans[k.toNat] = bs := rfl
              have hcs_eq : cand_spans[k.toNat] = cs := rfl
              rw [hbs_eq, hcs_eq]
              have hbs_le : cs.len ≤ n_base - bs.start := by
                rw [← hlen]; exact UInt32.le_iff_toNat_le.mpr (by rw [u32_sub_toNat hbs_sub]; omega)
              simp [hlen, hbs_s, hcs_s, u32_sub_ok hbs_sub, u32_sub_ok hcs_sub,
                hbs_le, hcs_l, h1ok, u32_add_ok h_kadd, bind, Except.bind, pure, Except.pure]
            have hdec : admissible__loop0_m base cand base_spans cand_spans n_base n_cand n_spans (k + 1) <
                        admissible__loop0_m base cand base_spans cand_spans n_base n_cand n_spans k := by
              unfold admissible__loop0_m admissible__loop0_measure
              simp only [pure, Except.pure]
              rw [h_k1]; omega
            have hstrict : ((n_spans.toNat : Int) - ((k + 1).toNat : Int) < (n_spans.toNat : Int) - (k.toNat : Int)) := by
              rw [h_k1]; omega
            have hstep : admissible__loop0 base cand base_spans cand_spans n_base n_cand n_spans k =
                admissible__loop0 base cand base_spans cand_spans n_base n_cand n_spans (k + 1) := by
              rw [admissible__loop0]
              simp only [hk, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
                admissible__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
                hstrict, hdec, ↓reduceDIte]
              rfl
            obtain ⟨r2, k2, h2ok, h2or, h2iff⟩ := ih (k + 1) (by omega) (by omega)
            have hmatch_k : specSpanMatch base cand bs cs := by
              refine ⟨hlen, hbs_ok, hcs_ok, ?_⟩
              intro i hi _ _
              exact (h1iff.mp rfl) i (by simp) hi
            refine ⟨r2, k2, by rw [hstep, h2ok], h2or, ?_⟩
            rw [h2iff]
            constructor
            · intro hall t ht1 ht2
              by_cases htk : t = k.toNat
              · subst htk; exact hmatch_k
              · exact hall t (by omega) ht2
            · intro hall t ht1 ht2
              exact hall t (by omega) ht2
          | inr hr1 =>
            subst hr1
            have hbody : admissible__loop0_body base cand base_spans cand_spans n_base n_cand n_spans k =
                .ok (2, some false, k) := by
              unfold admissible__loop0_body
              dsimp only
              rw [aget_ok_val base_spans k.toNat hkb, ebind_ok]
              rw [aget_ok_val cand_spans k.toNat hkc, ebind_ok]
              have hbs_eq : base_spans[k.toNat] = bs := rfl
              have hcs_eq : cand_spans[k.toNat] = cs := rfl
              rw [hbs_eq, hcs_eq]
              simp [hlen, hbs_s, hcs_s, u32_sub_ok hbs_sub, u32_sub_ok hcs_sub,
                hcs_l, h1ok, bind, Except.bind, pure, Except.pure]
            have hres : admissible__loop0 base cand base_spans cand_spans n_base n_cand n_spans k =
                .ok (some false, k) := by
              rw [admissible__loop0]
              simp only [hk, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
                admissible__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
              rfl
            refine ⟨some false, k, hres, Or.inr rfl, ?_⟩
            constructor
            · intro h; cases h
            · intro hall
              have hmk : specSpanMatch base cand bs cs := hall k.toNat (Nat.le_refl _) hkb
              have hnone : some false = none :=
                h1iff.mpr (fun t _ ht => hmk.2.2.2 t ht (by omega) (by omega))
              cases hnone
        · -- cs out of bounds
          have hbs_s : ¬ (bs.start > n_base) := by
            intro hgt; have := UInt32.lt_iff_toNat_lt.mp hgt; omega
          have hbs_sub : bs.start.toNat ≤ n_base.toNat := by omega
          have hbs_l : ¬ (bs.len > n_base - bs.start) := by
            intro hgt
            have h1 := UInt32.lt_iff_toNat_lt.mp hgt
            rw [u32_sub_toNat hbs_sub] at h1; omega
          have hbody : admissible__loop0_body base cand base_spans cand_spans n_base n_cand n_spans k =
              .ok (2, some false, k) := by
            unfold admissible__loop0_body
            dsimp only
            rw [aget_ok_val base_spans k.toNat hkb, ebind_ok]
            rw [aget_ok_val cand_spans k.toNat hkc, ebind_ok]
            have hbs_eq : base_spans[k.toNat] = bs := rfl
            have hcs_eq : cand_spans[k.toNat] = cs := rfl
            rw [hbs_eq, hcs_eq]
            by_cases hcs_s : cs.start > n_cand
            · simp [hlen, hbs_s, u32_sub_ok hbs_sub, hcs_s, bind, Except.bind, pure, Except.pure]
            · have hcs_sub : cs.start.toNat ≤ n_cand.toNat := by
                have : ¬ (n_cand.toNat < cs.start.toNat) := fun h => hcs_s (UInt32.lt_iff_toNat_lt.mpr h)
                omega
              have hcs_l : n_cand - cs.start < cs.len := by
                apply UInt32.lt_iff_toNat_lt.mpr
                rw [u32_sub_toNat hcs_sub]; omega
              simp [hlen, hbs_s, u32_sub_ok hbs_sub, hcs_s, u32_sub_ok hcs_sub, hcs_l,
                bind, Except.bind, pure, Except.pure]
          have hres : admissible__loop0 base cand base_spans cand_spans n_base n_cand n_spans k =
              .ok (some false, k) := by
            rw [admissible__loop0]
            simp only [hk, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              admissible__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
            rfl
          refine ⟨some false, k, hres, Or.inr rfl, ?_⟩
          constructor
          · intro h; cases h
          · intro hall
            have hmk := hall k.toNat (Nat.le_refl _) hkb
            exact absurd hmk.2.2.1 hcs_ok
      · -- bs out of bounds
        have hbody : admissible__loop0_body base cand base_spans cand_spans n_base n_cand n_spans k =
            .ok (2, some false, k) := by
          unfold admissible__loop0_body
          dsimp only
          rw [aget_ok_val base_spans k.toNat hkb, ebind_ok]
          rw [aget_ok_val cand_spans k.toNat hkc, ebind_ok]
          have hbs_eq : base_spans[k.toNat] = bs := rfl
          have hcs_eq : cand_spans[k.toNat] = cs := rfl
          rw [hbs_eq, hcs_eq]
          by_cases hbs_s : bs.start > n_base
          · simp [hlen, hbs_s, bind, Except.bind, pure, Except.pure]
          · have hbs_sub : bs.start.toNat ≤ n_base.toNat := by
              have : ¬ (n_base.toNat < bs.start.toNat) := fun h => hbs_s (UInt32.lt_iff_toNat_lt.mpr h)
              omega
            have hbs_l : n_base - bs.start < cs.len := by
              rw [← hlen]
              apply UInt32.lt_iff_toNat_lt.mpr
              rw [u32_sub_toNat hbs_sub]; omega
            simp [hlen, hbs_s, u32_sub_ok hbs_sub, hbs_l, bind, Except.bind, pure, Except.pure]
        have hres : admissible__loop0 base cand base_spans cand_spans n_base n_cand n_spans k =
            .ok (some false, k) := by
          rw [admissible__loop0]
          simp only [hk, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            admissible__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        refine ⟨some false, k, hres, Or.inr rfl, ?_⟩
        constructor
        · intro h; cases h
        · intro hall
          have hmk := hall k.toNat (Nat.le_refl _) hkb
          exact absurd hmk.2.1 hbs_ok
    · -- bs.len != cs.len
      have hbody : admissible__loop0_body base cand base_spans cand_spans n_base n_cand n_spans k =
          .ok (2, some false, k) := by
        unfold admissible__loop0_body
        dsimp only
        rw [aget_ok_val base_spans k.toNat hkb, ebind_ok]
        rw [aget_ok_val cand_spans k.toNat hkc, ebind_ok]
        have hbs_eq : base_spans[k.toNat] = bs := rfl
        have hcs_eq : cand_spans[k.toNat] = cs := rfl
        rw [hbs_eq, hcs_eq]
        simp [hlen, pure, Except.pure]
      have hres : admissible__loop0 base cand base_spans cand_spans n_base n_cand n_spans k =
          .ok (some false, k) := by
        rw [admissible__loop0]
        simp only [hk, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          admissible__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
        rfl
      refine ⟨some false, k, hres, Or.inr rfl, ?_⟩
      constructor
      · intro h; cases h
      · intro hall
        have hmk := hall k.toNat (Nat.le_refl _) hkb
        exact absurd hmk.1 hlen

theorem admissible_protected (base cand : Array UInt8) (base_spans cand_spans : Array Span)
    (hb : base.size ≤ MAX_TEXT_BYTES.toNat)
    (hc : cand.size ≤ MAX_TEXT_BYTES.toNat)
    (hbs : base_spans.size ≤ MAX_SPANS.toNat)
    (hcs : cand_spans.size ≤ MAX_SPANS.toNat) :
    ∃ res : Bool,
      admissible base cand base_spans cand_spans = .ok res ∧
      (res = true ↔ specAdmissible base cand base_spans cand_spans) := by
  have hmaxt : MAX_TEXT_BYTES.toNat = 1048576 := rfl
  have hmaxs : MAX_SPANS.toNat = 64 := rfl
  have hb_ok := u32_len_ok (n := base.size) (by omega)
  have hc_ok := u32_len_ok (n := cand.size) (by omega)
  have hbs_ok := u32_len_ok (n := base_spans.size) (by omega)
  have hcs_ok := u32_len_ok (n := cand_spans.size) (by omega)
  by_cases hsz : base_spans.size = cand_spans.size
  · have hneq : ¬ (UInt32.ofNat base_spans.size ≠ UInt32.ofNat cand_spans.size) := by
      rw [hsz]; intro h; exact h rfl
    have hnb : (UInt32.ofNat base.size).toNat = base.size := u32_ofNat_toNat (by omega)
    have hnc : (UInt32.ofNat cand.size).toNat = cand.size := u32_ofNat_toNat (by omega)
    have hns : (UInt32.ofNat base_spans.size).toNat = base_spans.size := u32_ofNat_toNat (by omega)
    obtain ⟨r, k', hok, hor, hiff⟩ :=
      admissible_loop0_spec base cand base_spans cand_spans
        (UInt32.ofNat base.size) (UInt32.ofNat cand.size) (UInt32.ofNat base_spans.size)
        hnb hnc hns hsz hb hc hbs base_spans.size 0 (by rw [hns]; simp) (by simp)
    cases hor with
    | inl hr =>
      subst hr
      refine ⟨true, ?_, ?_⟩
      · unfold admissible
        simp only [hb_ok, hc_ok, hbs_ok, hcs_ok, bind, Except.bind, pure, Except.pure,
          hneq, decide_false, Bool.false_eq_true, ↓reduceIte, hok]
      · constructor
        · intro _; exact ⟨hsz, fun k hk _ => (hiff.mp rfl) k (Nat.zero_le _) hk⟩
        · intro _; rfl
    | inr hr =>
      subst hr
      refine ⟨false, ?_, ?_⟩
      · unfold admissible
        simp only [hb_ok, hc_ok, hbs_ok, hcs_ok, bind, Except.bind, pure, Except.pure,
          hneq, decide_false, Bool.false_eq_true, ↓reduceIte, hok]
      · constructor
        · intro h; cases h
        · intro hadm
          have hnone : some false = none := hiff.mpr (fun t _ ht => hadm.2 t ht (by omega))
          cases hnone
  · have hneq : UInt32.ofNat base_spans.size ≠ UInt32.ofNat cand_spans.size := by
      intro heq
      have h1 := congrArg UInt32.toNat heq
      rw [u32_ofNat_toNat (by omega), u32_ofNat_toNat (by omega)] at h1
      exact hsz h1
    refine ⟨false, ?_, ?_⟩
    · unfold admissible
      simp [hb_ok, hc_ok, hbs_ok, hcs_ok, hneq, bind, Except.bind, pure, Except.pure]
    · constructor
      · intro h; cases h
      · intro hadm; exact absurd hadm.1 hsz

theorem admissible_ok (base cand : Array UInt8) (base_spans cand_spans : Array Span)
    (hb : base.size ≤ MAX_TEXT_BYTES.toNat)
    (hc : cand.size ≤ MAX_TEXT_BYTES.toNat)
    (hbs : base_spans.size ≤ MAX_SPANS.toNat)
    (hcs : cand_spans.size ≤ MAX_SPANS.toNat) :
    admissible_no_fault base cand base_spans cand_spans := by
  obtain ⟨r, hr, _⟩ := admissible_protected base cand base_spans cand_spans hb hc hbs hcs
  unfold admissible_no_fault
  rw [hr]
  rfl

theorem admissible_ok_witness :
    ∃ (base cand : Array UInt8) (base_spans cand_spans : Array Span),
      ∃ (_ : base.size ≤ MAX_TEXT_BYTES.toNat),
      ∃ (_ : cand.size ≤ MAX_TEXT_BYTES.toNat),
      ∃ (_ : base_spans.size ≤ MAX_SPANS.toNat),
      ∃ (_ : cand_spans.size ≤ MAX_SPANS.toNat),
        True :=
  ⟨#[], #[], #[], #[], by decide, by decide, by decide, by decide, trivial⟩

-- ============================================================================
-- 3. choose
-- ============================================================================

private def ChooseInv (items : Array Candidate) (lm_w dict_w : Int32) (margin : Int64)
    (i best_idx : UInt32) (best_score : Int64) (found : Bool) : Prop :=
  (found = true →
    best_idx.toNat < i.toNat ∧
    ∃ (hb : best_idx.toNat < items.size),
      items[best_idx.toNat].admissible = true ∧
      best_score.toInt = specEffInt items[best_idx.toNat] lm_w dict_w margin ∧
      (∀ (j : Nat) (hj : j < i.toNat) (hj' : j < items.size),
        items[j].admissible = true →
        specEffInt items[j] lm_w dict_w margin ≤ best_score.toInt ∧
        (j < best_idx.toNat → specEffInt items[j] lm_w dict_w margin < best_score.toInt))) ∧
  (found = false →
    ∀ (j : Nat) (hj : j < i.toNat) (hj' : j < items.size),
      items[j].admissible = false)

private theorem choose_loop_done (items : Array Candidate) (lm_w dict_w : Int32) (margin : Int64)
    (n best_idx : UInt32) (best_score : Int64) (found : Bool) (i : UInt32)
    (h : ¬ (i < n)) :
    choose__loop0 items lm_w dict_w margin n best_idx best_score found i =
      .ok (none, best_idx, best_score, found, i) := by
  rw [choose__loop0]
  simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem choose_loop_spec (items : Array Candidate) (lm_w dict_w : Int32) (margin : Int64)
    (n : UInt32)
    (hn : n.toNat = items.size)
    (hcap : items.size ≤ MAX_CANDIDATES.toNat)
    (hlm_lo : (-MAX_WEIGHT.toInt : Int) ≤ lm_w.toInt)
    (hlm_hi : lm_w.toInt ≤ MAX_WEIGHT.toInt)
    (hdict_lo : (-MAX_WEIGHT.toInt : Int) ≤ dict_w.toInt)
    (hdict_hi : dict_w.toInt ≤ MAX_WEIGHT.toInt)
    (hm_lo : (-MAX_MARGIN.toInt : Int) ≤ margin.toInt)
    (hm_hi : margin.toInt ≤ MAX_MARGIN.toInt) :
    ∀ (rem : Nat) (best_idx : UInt32) (best_score : Int64) (found : Bool) (i : UInt32),
      n.toNat - i.toNat = rem → i.toNat ≤ n.toNat →
      ChooseInv items lm_w dict_w margin i best_idx best_score found →
      ∃ (bidx : UInt32) (bscore : Int64) (bfound : Bool) (i' : UInt32),
        choose__loop0 items lm_w dict_w margin n best_idx best_score found i =
          .ok (none, bidx, bscore, bfound, i') ∧
        ChooseInv items lm_w dict_w margin n bidx bscore bfound := by
  intro rem
  induction rem with
  | zero =>
    intro best_idx best_score found i hrem hle hinv
    have heq : i = n := u32_eq (by omega)
    subst heq
    exact ⟨best_idx, best_score, found, i,
      choose_loop_done items lm_w dict_w margin i best_idx best_score found i (UInt32.lt_irrefl i),
      hinv⟩
  | succ rem ih =>
    intro best_idx best_score found i hrem hle hinv
    have hilt : i.toNat < n.toNat := by omega
    have hi : i < n := UInt32.lt_iff_toNat_lt.mpr hilt
    have hidx : i.toNat < items.size := by omega
    have hmaxc : MAX_CANDIDATES.toNat = 16 := rfl
    have hmaxm : MAX_MARGIN.toInt = 1000000000 := by decide
    have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
    have hnonneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((n.toNat : Int) - ((i + 1).toNat : Int) < (n.toNat : Int) - (i.toNat : Int)) := by
      rw [h_i1]; omega
    let item := items[i.toNat]
    cases hadm : item.admissible with
    | false =>
      have hbody : choose__loop0_body items lm_w dict_w margin n best_idx best_score found i =
          .ok (0, none, best_idx, best_score, found, i + 1) := by
        unfold choose__loop0_body
        dsimp only
        rw [aget_ok_val items i.toNat hidx, ebind_ok]
        change (do
          if item.admissible then
            let mut s ← mix item.lp500 item.dict_cost lm_w dict_w
            if item.replaces_name then
              let t1 ← raven_sub_i64 s margin
              s := t1
            if !found || decide (s > best_score) then
              let t2 ← raven_add_u32 i 1
              return (0, none, i, s, true, t2)
            else
              let t2 ← raven_add_u32 i 1
              return (0, none, best_idx, best_score, found, t2)
          else
            let t2 ← raven_add_u32 i 1
            return (0, none, best_idx, best_score, found, t2)) = .ok (0, none, best_idx, best_score, found, i + 1)
        simp only [hadm, Bool.false_eq_true, ↓reduceIte, u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
      have hdec : choose__loop0_m items lm_w dict_w margin n best_idx best_score found (i + 1) <
                  choose__loop0_m items lm_w dict_w margin n best_idx best_score found i := by
        unfold choose__loop0_m choose__loop0_measure
        simp only [pure, Except.pure]; rw [h_i1]; omega
      have hstep : choose__loop0 items lm_w dict_w margin n best_idx best_score found i =
          choose__loop0 items lm_w dict_w margin n best_idx best_score found (i + 1) := by
        rw [choose__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          choose__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      have hinv' : ChooseInv items lm_w dict_w margin (i + 1) best_idx best_score found := by
        constructor
        · intro hf
          obtain ⟨hbi, hb, hba, hbs, hall⟩ := hinv.1 hf
          refine ⟨by omega, hb, hba, hbs, ?_⟩
          intro j hj hj' hja
          by_cases hji : j = i.toNat
          · subst hji; rw [hadm] at hja; cases hja
          · exact hall j (by omega) hj' hja
        · intro hf j hj hj'
          by_cases hji : j = i.toNat
          · subst hji; exact hadm
          · exact hinv.2 hf j (by omega) hj'
      obtain ⟨bidx, bscore, bfound, i', hok, hinv_end⟩ := ih best_idx best_score found (i + 1) (by omega) (by omega) hinv'
      exact ⟨bidx, bscore, bfound, i', by rw [hstep, hok], hinv_end⟩
    | true =>
      obtain ⟨rmix, hmix, hmix_int⟩ := mix_exact item.lp500 item.dict_cost lm_w dict_w hlm_lo hlm_hi hdict_lo hdict_hi
      have hp1 := prod_i32_bounds lm_w item.lp500 hlm_lo hlm_hi
      have hp2 := prod_i32_bounds dict_w item.dict_cost hdict_lo hdict_hi
      have hrmix_b : (-4294967296000 : Int) ≤ rmix.toInt ∧ rmix.toInt ≤ 4294967296000 := by
        rw [hmix_int]; unfold specMixInt; omega
      have hsub := i64_sub_ok (a := rmix) (b := margin) (by omega) (by omega)
      let eff : Int64 := if item.replaces_name then rmix - margin else rmix
      have heff_int : eff.toInt = specEffInt item lm_w dict_w margin := by
        unfold eff specEffInt
        cases hrep : item.replaces_name with
        | false => simp [hmix_int]
        | true => simp [hsub.2, hmix_int]
      let upd : Bool := (!found) || decide (eff > best_score)
      let bidx' : UInt32 := if upd then i else best_idx
      let bscore' : Int64 := if upd then eff else best_score
      let found' : Bool := if upd then true else found
      have hbody : choose__loop0_body items lm_w dict_w margin n best_idx best_score found i =
          .ok (0, none, bidx', bscore', found', i + 1) := by
        unfold choose__loop0_body
        dsimp only
        rw [aget_ok_val items i.toNat hidx, ebind_ok]
        cases hrep : item.replaces_name with
        | false =>
          have heff_eq : eff = rmix := by simp [eff, hrep]
          simp only [show items[i.toNat] = item from rfl, hadm, ↓reduceIte, hmix,
            Bool.false_eq_true, bind, Except.bind, pure, Except.pure, u32_add_ok h_iadd]
          cases hcond : (!found || decide (rmix > best_score)) <;>
            simp [bidx', bscore', found', upd, heff_eq, hcond]
        | true =>
          have heff_eq : eff = rmix - margin := by simp [eff, hrep]
          simp only [show items[i.toNat] = item from rfl, hadm, ↓reduceIte, hmix,
            hsub.1, bind, Except.bind, pure, Except.pure, u32_add_ok h_iadd]
          cases hcond : (!found || decide (rmix - margin > best_score)) <;>
            simp [bidx', bscore', found', upd, heff_eq, hcond]
      have hdec : choose__loop0_m items lm_w dict_w margin n bidx' bscore' found' (i + 1) <
                  choose__loop0_m items lm_w dict_w margin n best_idx best_score found i := by
        unfold choose__loop0_m choose__loop0_measure
        simp only [pure, Except.pure]; rw [h_i1]; omega
      have hstep : choose__loop0 items lm_w dict_w margin n best_idx best_score found i =
          choose__loop0 items lm_w dict_w margin n bidx' bscore' found' (i + 1) := by
        rw [choose__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          choose__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      have hinv' : ChooseInv items lm_w dict_w margin (i + 1) bidx' bscore' found' := by
        by_cases hupd : upd = true
        · have hbi' : bidx' = i := by simp [bidx', hupd]
          have hbs' : bscore' = eff := by simp [bscore', hupd]
          have hfd' : found' = true := by simp [found', hupd]
          rw [hbi', hbs', hfd']
          constructor
          · intro _
            refine ⟨by omega, hidx, hadm, heff_int, ?_⟩
            intro j hj hj' hja
            by_cases hji : j = i.toNat
            · subst hji
              exact ⟨by rw [heff_int]; exact Int.le_refl _, fun hlt => absurd hlt (Nat.lt_irrefl _)⟩
            · have hj_lt : j < i.toNat := by omega
              cases hfold : found with
              | false =>
                have hbad := hinv.2 hfold j hj_lt hj'
                rw [hbad] at hja; cases hja
              | true =>
                have hgt : eff > best_score := by
                  unfold upd at hupd; rw [hfold] at hupd; simpa using hupd
                have hgt_int : best_score.toInt < eff.toInt := Int64.lt_iff_toInt_lt.mp hgt
                obtain ⟨_, _, _, _, hall⟩ := hinv.1 hfold
                have hjle := (hall j hj_lt hj' hja).1
                exact ⟨by omega, fun _ => by omega⟩
          · intro h; cases h
        · have hupd_f : upd = false := Bool.eq_false_iff.mpr hupd
          have hfold : found = true := by
            unfold upd at hupd_f
            cases h : found with
            | false => simp [h] at hupd_f
            | true => rfl
          have hnotgt : ¬ (eff > best_score) := by
            unfold upd at hupd_f; rw [hfold] at hupd_f; simpa using hupd_f
          have hle_int : eff.toInt ≤ best_score.toInt := by
            have : ¬ (best_score.toInt < eff.toInt) := fun h => hnotgt (Int64.lt_iff_toInt_lt.mpr h)
            omega
          have hbi' : bidx' = best_idx := by simp [bidx', hupd_f]
          have hbs' : bscore' = best_score := by simp [bscore', hupd_f]
          have hfd' : found' = true := by simp [found', hupd_f, hfold]
          rw [hbi', hbs', hfd']
          constructor
          · intro _
            obtain ⟨hbi, hb, hba, hbs, hall⟩ := hinv.1 hfold
            refine ⟨by omega, hb, hba, hbs, ?_⟩
            intro j hj hj' hja
            by_cases hji : j = i.toNat
            · subst hji
              exact ⟨by rw [← heff_int]; exact hle_int, fun hlt => by omega⟩
            · exact hall j (by omega) hj' hja
          · intro h; cases h
      obtain ⟨bidx_r, bscore_r, bfound_r, i', hok, hinv_end⟩ :=
        ih bidx' bscore' found' (i + 1) (by omega) (by omega) hinv'
      exact ⟨bidx_r, bscore_r, bfound_r, i', by rw [hstep, hok], hinv_end⟩

private theorem choose_full (items : Array Candidate) (lm_w dict_w : Int32) (margin : Int64)
    (hcap : items.size ≤ MAX_CANDIDATES.toNat)
    (hlm_lo : (-MAX_WEIGHT.toInt : Int) ≤ lm_w.toInt)
    (hlm_hi : lm_w.toInt ≤ MAX_WEIGHT.toInt)
    (hdict_lo : (-MAX_WEIGHT.toInt : Int) ≤ dict_w.toInt)
    (hdict_hi : dict_w.toInt ≤ MAX_WEIGHT.toInt)
    (hm_lo : (-MAX_MARGIN.toInt : Int) ≤ margin.toInt)
    (hm_hi : margin.toInt ≤ MAX_MARGIN.toInt) :
    ∃ c : Choice,
      choose items lm_w dict_w margin = .ok c ∧
      ChooseInv items lm_w dict_w margin (UInt32.ofNat items.size) c.idx c.score c.found := by
  have hmaxc : MAX_CANDIDATES.toNat = 16 := rfl
  have hlen_ok := u32_len_ok (n := items.size) (by omega)
  have hn : (UInt32.ofNat items.size).toNat = items.size := u32_ofNat_toNat (by omega)
  have hinit : ChooseInv items lm_w dict_w margin 0 0 0 false := by
    constructor
    · intro h; cases h
    · intro _ j hj _; simp at hj
  obtain ⟨bidx, bscore, bfound, i', hok, hinv⟩ :=
    choose_loop_spec items lm_w dict_w margin (UInt32.ofNat items.size) hn hcap
      hlm_lo hlm_hi hdict_lo hdict_hi hm_lo hm_hi items.size 0 0 false 0 (by rw [hn]; simp) (by simp) hinit
  refine ⟨{ idx := bidx, score := bscore, found := bfound }, ?_, hinv⟩
  unfold choose
  simp only [hlen_ok, hok, bind, Except.bind, pure, Except.pure]

theorem choose_mem (items : Array Candidate) (lm_w dict_w : Int32) (margin : Int64)
    (hcap : items.size ≤ MAX_CANDIDATES.toNat)
    (hlm_lo : (-MAX_WEIGHT.toInt : Int) ≤ lm_w.toInt)
    (hlm_hi : lm_w.toInt ≤ MAX_WEIGHT.toInt)
    (hdict_lo : (-MAX_WEIGHT.toInt : Int) ≤ dict_w.toInt)
    (hdict_hi : dict_w.toInt ≤ MAX_WEIGHT.toInt)
    (hm_lo : (-MAX_MARGIN.toInt : Int) ≤ margin.toInt)
    (hm_hi : margin.toInt ≤ MAX_MARGIN.toInt) :
    ∃ c : Choice,
      choose items lm_w dict_w margin = .ok c ∧
      (c.found = true ↔ ∃ (j : Nat) (hj : j < items.size), items[j].admissible = true) ∧
      (c.found = true → ∃ (hb : c.idx.toNat < items.size),
        items[c.idx.toNat].admissible = true ∧
        c.score.toInt = specEffInt items[c.idx.toNat] lm_w dict_w margin) := by
  have hmaxc : MAX_CANDIDATES.toNat = 16 := rfl
  have hn : (UInt32.ofNat items.size).toNat = items.size := u32_ofNat_toNat (by omega)
  obtain ⟨c, hc, hinv⟩ := choose_full items lm_w dict_w margin hcap hlm_lo hlm_hi hdict_lo hdict_hi hm_lo hm_hi
  refine ⟨c, hc, ?_, ?_⟩
  · constructor
    · intro hf
      obtain ⟨_, hb, hba, _, _⟩ := hinv.1 hf
      exact ⟨c.idx.toNat, hb, hba⟩
    · intro ⟨j, hj, hja⟩
      cases hf : c.found with
      | true => rfl
      | false =>
        have hbad := hinv.2 hf j (by omega) hj
        rw [hbad] at hja; cases hja
  · intro hf
    obtain ⟨_, hb, hba, hbs, _⟩ := hinv.1 hf
    exact ⟨hb, hba, hbs⟩

theorem choose_max (items : Array Candidate) (lm_w dict_w : Int32) (margin : Int64)
    (c : Choice)
    (hcap : items.size ≤ MAX_CANDIDATES.toNat)
    (hlm_lo : (-MAX_WEIGHT.toInt : Int) ≤ lm_w.toInt)
    (hlm_hi : lm_w.toInt ≤ MAX_WEIGHT.toInt)
    (hdict_lo : (-MAX_WEIGHT.toInt : Int) ≤ dict_w.toInt)
    (hdict_hi : dict_w.toInt ≤ MAX_WEIGHT.toInt)
    (hm_lo : (-MAX_MARGIN.toInt : Int) ≤ margin.toInt)
    (hm_hi : margin.toInt ≤ MAX_MARGIN.toInt)
    (hres : choose items lm_w dict_w margin = .ok c)
    (hf : c.found = true) :
    ∀ (j : Nat) (hj : j < items.size),
      items[j].admissible = true →
      specEffInt items[j] lm_w dict_w margin ≤ c.score.toInt ∧
      (j < c.idx.toNat → specEffInt items[j] lm_w dict_w margin < c.score.toInt) := by
  have hmaxc : MAX_CANDIDATES.toNat = 16 := rfl
  have hn : (UInt32.ofNat items.size).toNat = items.size := u32_ofNat_toNat (by omega)
  obtain ⟨c', hc', hinv⟩ := choose_full items lm_w dict_w margin hcap hlm_lo hlm_hi hdict_lo hdict_hi hm_lo hm_hi
  rw [hres] at hc'
  injection hc' with heq
  subst heq
  obtain ⟨_, _, _, _, hall⟩ := hinv.1 hf
  intro j hj hja
  exact hall j (by omega) hj hja

theorem choose_ok (items : Array Candidate) (lm_weight dict_weight : Int32) (name_margin : Int64)
    (hcap : items.size ≤ MAX_CANDIDATES.toNat)
    (hlm_lo : (-MAX_WEIGHT.toInt : Int) ≤ lm_weight.toInt)
    (hlm_hi : lm_weight.toInt ≤ MAX_WEIGHT.toInt)
    (hdict_lo : (-MAX_WEIGHT.toInt : Int) ≤ dict_weight.toInt)
    (hdict_hi : dict_weight.toInt ≤ MAX_WEIGHT.toInt)
    (hm_lo : (-MAX_MARGIN.toInt : Int) ≤ name_margin.toInt)
    (hm_hi : name_margin.toInt ≤ MAX_MARGIN.toInt) :
    choose_no_fault items lm_weight dict_weight name_margin := by
  obtain ⟨c, hc, _⟩ := choose_full items lm_weight dict_weight name_margin hcap hlm_lo hlm_hi hdict_lo hdict_hi hm_lo hm_hi
  unfold choose_no_fault
  rw [hc]
  rfl

theorem choose_ok_witness :
    ∃ (items : Array Candidate) (lm_weight dict_weight : Int32) (name_margin : Int64),
      ∃ (_ : items.size ≤ MAX_CANDIDATES.toNat),
      ∃ (_ : (-MAX_WEIGHT.toInt : Int) ≤ lm_weight.toInt),
      ∃ (_ : lm_weight.toInt ≤ MAX_WEIGHT.toInt),
      ∃ (_ : (-MAX_WEIGHT.toInt : Int) ≤ dict_weight.toInt),
      ∃ (_ : dict_weight.toInt ≤ MAX_WEIGHT.toInt),
      ∃ (_ : (-MAX_MARGIN.toInt : Int) ≤ name_margin.toInt),
      ∃ (_ : name_margin.toInt ≤ MAX_MARGIN.toInt),
        True :=
  ⟨#[], DEFAULT_LM_WEIGHT, DEFAULT_DICT_WEIGHT, DEFAULT_NAME_MARGIN,
   by decide, by decide, by decide, by decide, by decide, by decide, by decide, trivial⟩

-- ============================================================================
-- 4. gain
-- ============================================================================

theorem gain_spec (cand_score orig_score : Int64)
    (hc_lo : (-MAX_GAIN_SCORE.toInt : Int) ≤ cand_score.toInt)
    (hc_hi : cand_score.toInt ≤ MAX_GAIN_SCORE.toInt)
    (ho_lo : (-MAX_GAIN_SCORE.toInt : Int) ≤ orig_score.toInt)
    (ho_hi : orig_score.toInt ≤ MAX_GAIN_SCORE.toInt) :
    ∃ r : Int64,
      gain cand_score orig_score = .ok r ∧
      r.toInt = cand_score.toInt - orig_score.toInt := by
  have hmaxg : MAX_GAIN_SCORE.toInt = 1000000000000000 := by decide
  have hsub := i64_sub_ok (a := cand_score) (b := orig_score) (by omega) (by omega)
  refine ⟨cand_score - orig_score, ?_, hsub.2⟩
  unfold gain
  exact hsub.1

theorem gain_ok (cand_score orig_score : Int64)
    (hc_lo : (-MAX_GAIN_SCORE.toInt : Int) ≤ cand_score.toInt)
    (hc_hi : cand_score.toInt ≤ MAX_GAIN_SCORE.toInt)
    (ho_lo : (-MAX_GAIN_SCORE.toInt : Int) ≤ orig_score.toInt)
    (ho_hi : orig_score.toInt ≤ MAX_GAIN_SCORE.toInt) :
    gain_no_fault cand_score orig_score := by
  obtain ⟨r, hr, _⟩ := gain_spec cand_score orig_score hc_lo hc_hi ho_lo ho_hi
  unfold gain_no_fault
  rw [hr]
  rfl

theorem gain_ok_witness :
    ∃ (cand_score orig_score : Int64),
      ∃ (_ : (-MAX_GAIN_SCORE.toInt : Int) ≤ cand_score.toInt),
      ∃ (_ : cand_score.toInt ≤ MAX_GAIN_SCORE.toInt),
      ∃ (_ : (-MAX_GAIN_SCORE.toInt : Int) ≤ orig_score.toInt),
      ∃ (_ : orig_score.toInt ≤ MAX_GAIN_SCORE.toInt),
        True :=
  ⟨0, 0, by decide, by decide, by decide, by decide, trivial⟩

-- ============================================================================
-- 5. effective_dict_weight
-- ============================================================================

/-- Independent specification of context-aware dictionary weight selection. -/
def specEffectiveDictWeight (dict_weight context_dict_weight : Int32)
    (use_context_weight has_context : Bool) : Int32 :=
  if use_context_weight = true ∧ has_context = true then context_dict_weight else dict_weight

theorem effective_dict_weight_spec (dict_weight context_dict_weight : Int32)
    (use_context_weight has_context : Bool) :
    effective_dict_weight dict_weight context_dict_weight use_context_weight has_context =
      .ok (specEffectiveDictWeight dict_weight context_dict_weight use_context_weight has_context) := by
  unfold effective_dict_weight specEffectiveDictWeight
  cases use_context_weight <;> cases has_context <;> rfl

theorem effective_dict_weight_ok (dict_weight context_dict_weight : Int32)
    (use_context_weight has_context : Bool) :
    effective_dict_weight_no_fault dict_weight context_dict_weight use_context_weight has_context := by
  unfold effective_dict_weight_no_fault
  rw [effective_dict_weight_spec]
  rfl

-- ============================================================================
-- 6. beam_candidate_cost
-- ============================================================================

/-- Independent specification of clamped beam candidate cost as an unbounded integer. -/
def specBeamCandidateCost (base_cost beam_penalty : Int32) : Int :=
  let pen : Int := if beam_penalty.toInt < 0 then 0 else beam_penalty.toInt
  let sum : Int := base_cost.toInt + pen
  if sum > 1000000000 then 1000000000
  else if sum < -1000000000 then -1000000000
  else sum

private theorem i64_add_ok {a b : Int64}
    (hlo : (-9223372036854775808 : Int) ≤ a.toInt + b.toInt)
    (hhi : a.toInt + b.toInt ≤ 9223372036854775807) :
    raven_add_i64 a b = .ok (a + b) ∧ (a + b).toInt = a.toInt + b.toInt := by
  have hsz : (Int64.size : Int) = 18446744073709551616 := by decide
  constructor
  · unfold raven_add_i64; simp [hlo, hhi]
  · rw [Int64.toInt_add]; exact Int.bmod_eq_of_le (by omega) (by omega)

private theorem i32_ofInt_toInt {x : Int}
    (hlo : (-2147483648 : Int) ≤ x)
    (hhi : x ≤ 2147483647) :
    (Int32.ofInt x).toInt = x := by
  rw [Int32.toInt_ofInt]
  have hsz : (Int32.size : Int) = 4294967296 := by decide
  exact Int.bmod_eq_of_le (by omega) (by omega)

theorem beam_candidate_cost_spec (base_cost beam_penalty : Int32) :
    ∃ r : Int32,
      beam_candidate_cost base_cost beam_penalty = .ok r ∧
      r.toInt = specBeamCandidateCost base_cost beam_penalty ∧
      (-INF_DICT_COST.toInt : Int) ≤ r.toInt ∧
      r.toInt ≤ INF_DICT_COST.toInt := by
  have hb := i32_bounds base_cost
  have hp := i32_bounds beam_penalty
  have hinf : INF_DICT_COST.toInt = 1000000000 := by decide
  have hinf32 : (1000000000 : Int32).toInt = 1000000000 := by decide
  have h0_32 : (0 : Int32).toInt = 0 := by decide
  have h0_64 : (0 : Int64).toInt = 0 := by decide
  let pen : Int32 := if beam_penalty < 0 then 0 else beam_penalty
  have hpen_eq : pen.toInt = if beam_penalty.toInt < 0 then 0 else beam_penalty.toInt := by
    by_cases hneg : beam_penalty < 0
    · have hlt : beam_penalty.toInt < 0 := by
        have := Int32.lt_iff_toInt_lt.mp hneg; omega
      simp [pen, hneg, hlt, h0_32]
    · have hge : ¬ (beam_penalty.toInt < 0) := by
        intro hlt; exact hneg (Int32.lt_iff_toInt_lt.mpr (by omega))
      simp [pen, hneg, hge]
  have hpen_b := i32_bounds pen
  have h_b64 : (raven_ofint_i64 base_cost.toInt).toInt = base_cost.toInt :=
    i64_ofInt_toInt (by omega) (by omega)
  have h_p64 : (raven_ofint_i64 pen.toInt).toInt = pen.toInt :=
    i64_ofInt_toInt (by omega) (by omega)
  have h_inf64 : (raven_ofint_i64 (1000000000 : Int32).toInt).toInt = 1000000000 :=
    i64_ofInt_toInt (by omega) (by omega)
  have hadd := i64_add_ok (a := raven_ofint_i64 base_cost.toInt) (b := raven_ofint_i64 pen.toInt)
    (by rw [h_b64, h_p64]; omega) (by rw [h_b64, h_p64]; omega)
  let sum : Int64 := raven_ofint_i64 base_cost.toInt + raven_ofint_i64 pen.toInt
  have hsum_to : sum.toInt = base_cost.toInt + pen.toInt := by
    rw [hadd.2, h_b64, h_p64]
  have hsub_inf64 : raven_sub_i64 (0 : Int64) (raven_ofint_i64 (1000000000 : Int32).toInt) =
      .ok ((0 : Int64) - raven_ofint_i64 (1000000000 : Int32).toInt) :=
    (i64_sub_ok (a := (0 : Int64)) (b := raven_ofint_i64 (1000000000 : Int32).toInt)
      (by rw [h0_64, h_inf64]; omega) (by rw [h0_64, h_inf64]; omega)).1
  have hneg_inf64 : ((0 : Int64) - raven_ofint_i64 (1000000000 : Int32).toInt).toInt = -1000000000 := by
    have hs := (i64_sub_ok (a := (0 : Int64)) (b := raven_ofint_i64 (1000000000 : Int32).toInt)
      (by rw [h0_64, h_inf64]; omega) (by rw [h0_64, h_inf64]; omega)).2
    rw [hs, h0_64, h_inf64]; omega
  have hsub_inf32 : raven_sub_i32 (0 : Int32) (1000000000 : Int32) = .ok ((0 : Int32) - (1000000000 : Int32)) := by
    unfold raven_sub_i32; simp [h0_32, hinf32]
  have hneg_inf32 : ((0 : Int32) - (1000000000 : Int32)).toInt = -1000000000 := by decide
  have hpen_step :
      beam_candidate_cost base_cost beam_penalty = do
        if (decide (sum > (raven_ofint_i64 (1000000000 : Int32).toInt))) then
          return (1000000000 : Int32)
        let t2 ← (do let x1 ← (raven_sub_i64 (0 : Int64) (raven_ofint_i64 (1000000000 : Int32).toInt)); pure (decide (sum < x1)))
        if t2 then
          let t3 ← (raven_sub_i32 (0 : Int32) (1000000000 : Int32))
          return t3
        return (raven_ofint_i32 sum.toInt) := by
    unfold beam_candidate_cost
    by_cases hneg : beam_penalty < 0
    · have hpen_val : pen = 0 := by simp [pen, hneg]
      have hsum_val : raven_ofint_i64 base_cost.toInt + raven_ofint_i64 (0 : Int32).toInt = sum := by
        simp [sum, hpen_val]
      have hadd' : raven_add_i64 (raven_ofint_i64 base_cost.toInt) (raven_ofint_i64 (0 : Int32).toInt) = .ok sum := by
        rw [← hsum_val]; simpa [hpen_val] using hadd.1
      simp only [hneg, decide_true, ↓reduceIte, bind, Except.bind, hadd']
    · have hpen_val : pen = beam_penalty := by simp [pen, hneg]
      have hsum_val : raven_ofint_i64 base_cost.toInt + raven_ofint_i64 beam_penalty.toInt = sum := by
        simp [sum, hpen_val]
      have hadd' : raven_add_i64 (raven_ofint_i64 base_cost.toInt) (raven_ofint_i64 beam_penalty.toInt) = .ok sum := by
        rw [← hsum_val]; simpa [hpen_val] using hadd.1
      simp only [hneg, decide_false, Bool.false_eq_true, ↓reduceIte, bind, Except.bind, hadd']
  by_cases hhi : base_cost.toInt + pen.toInt > 1000000000
  · have hgt : sum > raven_ofint_i64 (1000000000 : Int32).toInt :=
      Int64.lt_iff_toInt_lt.mpr (by rw [hsum_to, h_inf64]; omega)
    refine ⟨(1000000000 : Int32), ?_, ?_, by omega, by omega⟩
    · rw [hpen_step]; simp only [hgt, decide_true, ↓reduceIte, pure, Except.pure]
    · unfold specBeamCandidateCost; rw [← hpen_eq]; simp [hhi, hinf32]
  · have hngt : ¬ (sum > raven_ofint_i64 (1000000000 : Int32).toInt) := by
      intro h; have := Int64.lt_iff_toInt_lt.mp h; rw [hsum_to, h_inf64] at this; omega
    by_cases hlo : base_cost.toInt + pen.toInt < -1000000000
    · have hlt : sum < (0 : Int64) - raven_ofint_i64 (1000000000 : Int32).toInt :=
        Int64.lt_iff_toInt_lt.mpr (by rw [hsum_to, hneg_inf64]; omega)
      refine ⟨(0 : Int32) - (1000000000 : Int32), ?_, ?_, by omega, by omega⟩
      · rw [hpen_step]
        simp only [hngt, decide_false, Bool.false_eq_true, ↓reduceIte, bind, Except.bind,
          hsub_inf64, pure, Except.pure, hlt, decide_true, hsub_inf32]
      · unfold specBeamCandidateCost; rw [← hpen_eq]; simp [hhi, hlo]
    · have hnlt : ¬ (sum < (0 : Int64) - raven_ofint_i64 (1000000000 : Int32).toInt) := by
        intro h; have := Int64.lt_iff_toInt_lt.mp h; rw [hsum_to, hneg_inf64] at this; omega
      have hres_to : (raven_ofint_i32 sum.toInt).toInt = sum.toInt :=
        i32_ofInt_toInt (by omega) (by omega)
      refine ⟨raven_ofint_i32 sum.toInt, ?_, ?_, by omega, by omega⟩
      · rw [hpen_step]
        simp only [hngt, decide_false, Bool.false_eq_true, ↓reduceIte, bind, Except.bind,
          hsub_inf64, pure, Except.pure, hnlt]
      · unfold specBeamCandidateCost; rw [← hpen_eq, hres_to, hsum_to]; simp [hhi, hlo]

theorem beam_candidate_cost_ok (base_cost beam_penalty : Int32) :
    beam_candidate_cost_no_fault base_cost beam_penalty := by
  obtain ⟨r, hr, _⟩ := beam_candidate_cost_spec base_cost beam_penalty
  unfold beam_candidate_cost_no_fault
  rw [hr]
  rfl

-- ============================================================================
-- 7. any_exact_argmax & 8. should_run_generation
-- ============================================================================

/-- Independent predicate: every KKC score in `scores[lo..hi)` is valid with `prob_ppm ≤ PROB_SCALE`. -/
def specScoresValidFrom (scores : Array Kkc_Score) (lo : Nat) : Prop :=
  ∀ (j : Nat), lo ≤ j → (hj : j < scores.size) →
    scores[j].valid = true ∧ scores[j].prob_ppm.toNat ≤ PROB_SCALE.toNat

/-- Independent predicate: some entry in `scores[lo..hi)` has `exact_argmax = true`. -/
def specHasExactFrom (scores : Array Kkc_Score) (lo : Nat) : Prop :=
  ∃ (j : Nat) (hj : j < scores.size), lo ≤ j ∧ scores[j].exact_argmax = true

/-- Independent recursive sum of `prob_ppm` over `scores[lo..scores.size)`. -/
def specMassFrom (scores : Array Kkc_Score) (lo : Nat) : Nat :=
  if h : lo < scores.size then
    scores[lo].prob_ppm.toNat + specMassFrom scores (lo + 1)
  else
    0
termination_by scores.size - lo

private theorem specMassFrom_le (scores : Array Kkc_Score) (lo : Nat)
    (hv : specScoresValidFrom scores lo) :
    specMassFrom scores lo ≤ (scores.size - lo) * PROB_SCALE.toNat := by
  unfold specMassFrom
  split
  · next hlt =>
    have hcur := (hv lo (Nat.le_refl _) hlt).2
    have hrest := specMassFrom_le scores (lo + 1) (fun j hj1 hj2 => hv j (by omega) hj2)
    have hmul : (scores.size - lo) * PROB_SCALE.toNat =
        PROB_SCALE.toNat + (scores.size - (lo + 1)) * PROB_SCALE.toNat := by
      have : scores.size - lo = 1 + (scores.size - (lo + 1)) := by omega
      rw [this, Nat.add_mul, Nat.one_mul]
    omega
  · omega
termination_by scores.size - lo

private theorem u64_add_ok {a b : UInt64} (h : a.toNat + b.toNat < 18446744073709551616) :
    raven_add_u64 a b = .ok (a + b) ∧ (a + b).toNat = a.toNat + b.toNat := by
  constructor
  · unfold raven_add_u64; simp [h]
  · rw [UInt64.toNat_add]; exact Nat.mod_eq_of_lt h

private theorem ofint_u64_nat (n : Nat) (h : n < 18446744073709551616) :
    (raven_ofint_u64 (n : Int)).toNat = n := by
  unfold raven_ofint_u64
  have h1 : ((n : Int) % (18446744073709551616 : Int)) = (n : Int) :=
    Int.emod_eq_of_lt (by omega) (by omega)
  rw [h1, Int.toNat_natCast, UInt64.toNat_ofNat']
  exact Nat.mod_eq_of_lt h

private theorem any_exact_loop_done (scores : Array Kkc_Score) (n : UInt32) (found : Bool) (i : UInt32)
    (h : ¬ (i < n)) :
    any_exact_argmax__loop0 scores n found i = .ok (none, found, i) := by
  rw [any_exact_argmax__loop0]
  simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem any_exact_loop_spec (scores : Array Kkc_Score) (n : UInt32)
    (hn : n.toNat = scores.size) (hcap : scores.size ≤ MAX_CANDIDATES.toNat) :
    ∀ (rem : Nat) (found : Bool) (i : UInt32),
      n.toNat - i.toNat = rem → i.toNat ≤ n.toNat →
      ∃ (r : Option Bool) (f' : Bool) (i' : UInt32),
        any_exact_argmax__loop0 scores n found i = .ok (r, f', i') ∧
        ((r = some false ∧ ¬ specScoresValidFrom scores i.toNat) ∨
         (r = none ∧ specScoresValidFrom scores i.toNat ∧
           (f' = true ↔ (found = true ∨ specHasExactFrom scores i.toNat)))) := by
  intro rem
  induction rem with
  | zero =>
    intro found i hrem hle
    have hge : ¬ (i < n) := by intro hlt; have := UInt32.lt_iff_toNat_lt.mp hlt; omega
    refine ⟨none, found, i, any_exact_loop_done scores n found i hge, Or.inr ⟨rfl, ?_, ?_⟩⟩
    · intro j hj1 hj2; omega
    · constructor
      · intro hf; exact Or.inl hf
      · intro h
        rcases h with hf | ⟨j, hj, hjge, _⟩
        · exact hf
        · omega
  | succ rem ih =>
    intro found i hrem hle
    have hilt : i.toNat < n.toNat := by omega
    have hi : i < n := UInt32.lt_iff_toNat_lt.mpr hilt
    have hib : i.toNat < scores.size := by omega
    have hmaxc : MAX_CANDIDATES.toNat = 16 := rfl
    have hps : PROB_SCALE.toNat = 1000000 := rfl
    have hnonneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
    let sc := scores[i.toNat]
    by_cases hbad : (!sc.valid) || decide (sc.prob_ppm > (1000000 : UInt32))
    · have hbody : any_exact_argmax__loop0_body scores n found i = .ok (2, some false, found, i) := by
        unfold any_exact_argmax__loop0_body; dsimp only
        rw [aget_ok_val scores i.toNat hib, ebind_ok]
        have : scores[i.toNat] = sc := rfl
        rw [this]; simp [hbad, pure, Except.pure]
      have hstep : any_exact_argmax__loop0 scores n found i = .ok (some false, found, i) := by
        rw [any_exact_argmax__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          any_exact_argmax__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
        rfl
      refine ⟨some false, found, i, hstep, Or.inl ⟨rfl, ?_⟩⟩
      intro hv
      have hcur := hv i.toNat (Nat.le_refl _) hib
      have hng : ¬ (sc.prob_ppm > (1000000 : UInt32)) := by
        intro hgt; have := UInt32.lt_iff_toNat_lt.mp hgt
        have : (1000000 : UInt32).toNat = 1000000 := rfl
        have hle_sc : sc.prob_ppm.toNat ≤ PROB_SCALE.toNat := hcur.2
        omega
      simp [sc, hcur.1, hng] at hbad
    · have hsc_valid : sc.valid = true := by
        cases h : sc.valid <;> simp [h] at hbad ⊢
      have hsc_le : sc.prob_ppm.toNat ≤ PROB_SCALE.toNat := by
        by_cases hgt : sc.prob_ppm.toNat > PROB_SCALE.toNat
        · have hlt : (1000000 : UInt32) < sc.prob_ppm := UInt32.lt_iff_toNat_lt.mpr (by
            have : (1000000 : UInt32).toNat = 1000000 := rfl; omega)
          exfalso; simp [hsc_valid, hlt] at hbad
        · omega
      let found1 : Bool := if sc.exact_argmax then true else found
      have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
      have hbody : any_exact_argmax__loop0_body scores n found i = .ok (0, none, found1, i + 1) := by
        unfold any_exact_argmax__loop0_body; dsimp only
        rw [aget_ok_val scores i.toNat hib, ebind_ok]
        have : scores[i.toNat] = sc := rfl
        rw [this]
        simp only [hbad, Bool.false_eq_true, ↓reduceIte]
        cases hx : sc.exact_argmax <;> simp [found1, hx, u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
      have hdec : any_exact_argmax__loop0_m scores n found1 (i + 1) < any_exact_argmax__loop0_m scores n found i := by
        unfold any_exact_argmax__loop0_m any_exact_argmax__loop0_measure
        simp only [pure, Except.pure]; rw [h_i1]; omega
      have hstrict : ((n.toNat : Int) - ((i + 1).toNat : Int) < (n.toNat : Int) - (i.toNat : Int)) := by
        rw [h_i1]; omega
      have hstep : any_exact_argmax__loop0 scores n found i = any_exact_argmax__loop0 scores n found1 (i + 1) := by
        rw [any_exact_argmax__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          any_exact_argmax__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨r, f', i', hok, hpost⟩ := ih found1 (i + 1) (by omega) (by omega)
      refine ⟨r, f', i', by rw [hstep, hok], ?_⟩
      rcases hpost with ⟨hr, hnv⟩ | ⟨hr, hv, hfiff⟩
      · refine Or.inl ⟨hr, ?_⟩
        intro hall; exact hnv (fun j hj1 hj2 => hall j (by omega) hj2)
      · refine Or.inr ⟨hr, ?_, ?_⟩
        · intro j hj1 hj2
          by_cases hji : j = i.toNat
          · subst hji; exact ⟨hsc_valid, hsc_le⟩
          · exact hv j (by omega) hj2
        · rw [hfiff]
          constructor
          · intro h
            rcases h with hf1 | ⟨j, hj, hjge, hje⟩
            · cases hx : sc.exact_argmax
              · simp [found1, hx] at hf1; exact Or.inl hf1
              · exact Or.inr ⟨i.toNat, hib, Nat.le_refl _, hx⟩
            · exact Or.inr ⟨j, hj, by omega, hje⟩
          · intro h
            rcases h with hf0 | ⟨j, hj, hjge, hje⟩
            · left; cases hx : sc.exact_argmax <;> simp [found1, hx, hf0]
            · by_cases hji : j = i.toNat
              · subst hji; left; simp [found1, sc, hje]
              · exact Or.inr ⟨j, hj, by omega, hje⟩

theorem any_exact_argmax_spec (scores : Array Kkc_Score)
    (hcap : scores.size ≤ MAX_CANDIDATES.toNat) :
    ∃ r : Bool,
      any_exact_argmax scores = .ok r ∧
      (r = true ↔ scores.size > 0 ∧ specScoresValidFrom scores 0 ∧ specHasExactFrom scores 0) := by
  have hmaxc : MAX_CANDIDATES.toNat = 16 := rfl
  let n : UInt32 := UInt32.ofNat scores.size
  have hn_ok : raven_len_u32 scores.size = .ok n := u32_len_ok (n := scores.size) (by omega)
  have hn_to : n.toNat = scores.size := u32_ofNat_toNat (by omega)
  by_cases h0 : scores.size = 0
  · have hn0 : n = 0 := u32_eq (by rw [hn_to, h0]; rfl)
    refine ⟨false, ?_, ?_⟩
    · unfold any_exact_argmax; simp [hn_ok, hn0, bind, Except.bind, pure, Except.pure]
    · simp [h0]
  · have hnz : ¬ (n = 0) := by
      intro h; have := congrArg UInt32.toNat h; rw [hn_to] at this
      have : (0 : UInt32).toNat = 0 := rfl; omega
    obtain ⟨r, f', i', hloop, hpost⟩ :=
      any_exact_loop_spec scores n hn_to hcap scores.size false 0 (by simp [hn_to]) (by simp)
    rcases hpost with ⟨hr, hnv⟩ | ⟨hr, hv, hfiff⟩
    · subst hr
      refine ⟨false, ?_, ?_⟩
      · unfold any_exact_argmax
        simp only [bind, Except.bind, hn_ok, hnz, decide_false, Bool.false_eq_true, ↓reduceIte,
          hloop, pure, Except.pure]
      · constructor
        · intro h; cases h
        · intro ⟨_, hv, _⟩; exact absurd hv hnv
    · subst hr
      refine ⟨f', ?_, ?_⟩
      · unfold any_exact_argmax
        simp only [bind, Except.bind, hn_ok, hnz, decide_false, Bool.false_eq_true, ↓reduceIte,
          hloop, pure, Except.pure]
      · rw [hfiff]
        constructor
        · intro h
          rcases h with hf | hex
          · cases hf
          · exact ⟨by omega, hv, hex⟩
        · intro ⟨_, _, hex⟩; exact Or.inr hex

theorem any_exact_argmax_ok (scores : Array Kkc_Score)
    (hcap : scores.size ≤ MAX_CANDIDATES.toNat) :
    any_exact_argmax_no_fault scores := by
  obtain ⟨r, hr, _⟩ := any_exact_argmax_spec scores hcap
  unfold any_exact_argmax_no_fault; rw [hr]; rfl

theorem any_exact_argmax_ok_witness :
    ∃ (scores : Array Kkc_Score), ∃ (_ : scores.size ≤ MAX_CANDIDATES.toNat), True :=
  ⟨#[], by decide, trivial⟩

private theorem gen_loop_done (scores : Array Kkc_Score) (n : UInt32) (any_exact : Bool) (mass : UInt64) (i : UInt32)
    (h : ¬ (i < n)) :
    should_run_generation__loop0 scores n any_exact mass i = .ok (none, any_exact, mass, i) := by
  rw [should_run_generation__loop0]
  simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem gen_loop_spec (scores : Array Kkc_Score) (n : UInt32)
    (hn : n.toNat = scores.size) (hcap : scores.size ≤ MAX_CANDIDATES.toNat) :
    ∀ (rem : Nat) (any_exact : Bool) (mass : UInt64) (i : UInt32),
      n.toNat - i.toNat = rem → i.toNat ≤ n.toNat →
      mass.toNat ≤ i.toNat * PROB_SCALE.toNat →
      ∃ (r : Option Bool) (ae' : Bool) (mass' : UInt64) (i' : UInt32),
        should_run_generation__loop0 scores n any_exact mass i = .ok (r, ae', mass', i') ∧
        ((r = some true ∧ ¬ specScoresValidFrom scores i.toNat) ∨
         (r = none ∧ specScoresValidFrom scores i.toNat ∧
           (ae' = true ↔ (any_exact = true ∨ specHasExactFrom scores i.toNat)) ∧
           mass'.toNat = mass.toNat + specMassFrom scores i.toNat)) := by
  intro rem
  induction rem with
  | zero =>
    intro any_exact mass i hrem hle hmb
    have hge : ¬ (i < n) := by intro hlt; have := UInt32.lt_iff_toNat_lt.mp hlt; omega
    have hsm : specMassFrom scores i.toNat = 0 := by unfold specMassFrom; split <;> omega
    refine ⟨none, any_exact, mass, i, gen_loop_done scores n any_exact mass i hge, Or.inr ⟨rfl, ?_, ?_, by omega⟩⟩
    · intro j hj1 hj2; omega
    · constructor
      · intro h; exact Or.inl h
      · intro h
        rcases h with ha | ⟨j, hj, hjge, _⟩
        · exact ha
        · omega
  | succ rem ih =>
    intro any_exact mass i hrem hle hmb
    have hilt : i.toNat < n.toNat := by omega
    have hi : i < n := UInt32.lt_iff_toNat_lt.mpr hilt
    have hib : i.toNat < scores.size := by omega
    have hmaxc : MAX_CANDIDATES.toNat = 16 := rfl
    have hps : PROB_SCALE.toNat = 1000000 := rfl
    have hnonneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
    let sc := scores[i.toNat]
    by_cases hbad : (!sc.valid) || decide (sc.prob_ppm > (1000000 : UInt32))
    · have hbody : should_run_generation__loop0_body scores n any_exact mass i =
          .ok (2, some true, any_exact, mass, i) := by
        unfold should_run_generation__loop0_body; dsimp only
        rw [aget_ok_val scores i.toNat hib, ebind_ok]
        have : scores[i.toNat] = sc := rfl
        rw [this]; simp [hbad, pure, Except.pure]
      have hstep : should_run_generation__loop0 scores n any_exact mass i =
          .ok (some true, any_exact, mass, i) := by
        rw [should_run_generation__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          should_run_generation__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
        rfl
      refine ⟨some true, any_exact, mass, i, hstep, Or.inl ⟨rfl, ?_⟩⟩
      intro hv
      have hcur := hv i.toNat (Nat.le_refl _) hib
      have hng : ¬ (sc.prob_ppm > (1000000 : UInt32)) := by
        intro hgt; have := UInt32.lt_iff_toNat_lt.mp hgt
        have : (1000000 : UInt32).toNat = 1000000 := rfl
        have hle_sc : sc.prob_ppm.toNat ≤ PROB_SCALE.toNat := hcur.2
        omega
      simp [sc, hcur.1, hng] at hbad
    · have hsc_valid : sc.valid = true := by
        cases h : sc.valid <;> simp [h] at hbad ⊢
      have hsc_le : sc.prob_ppm.toNat ≤ PROB_SCALE.toNat := by
        by_cases hgt : sc.prob_ppm.toNat > PROB_SCALE.toNat
        · have hlt : (1000000 : UInt32) < sc.prob_ppm := UInt32.lt_iff_toNat_lt.mpr (by
            have : (1000000 : UInt32).toNat = 1000000 := rfl; omega)
          exfalso; simp [hsc_valid, hlt] at hbad
        · omega
      let ae1 : Bool := if sc.exact_argmax then true else any_exact
      have hsc_u64 : (raven_ofint_u64 (sc.prob_ppm.toNat : Int)).toNat = sc.prob_ppm.toNat :=
        ofint_u64_nat sc.prob_ppm.toNat (by omega)
      have hm_add := u64_add_ok (a := mass) (b := raven_ofint_u64 (sc.prob_ppm.toNat : Int)) (by
        rw [hsc_u64]; rw [hps] at hmb; omega)
      let mass1 : UInt64 := mass + raven_ofint_u64 (sc.prob_ppm.toNat : Int)
      have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
      have hbody : should_run_generation__loop0_body scores n any_exact mass i =
          .ok (0, none, ae1, mass1, i + 1) := by
        unfold should_run_generation__loop0_body; dsimp only
        rw [aget_ok_val scores i.toNat hib, ebind_ok]
        have : scores[i.toNat] = sc := rfl
        rw [this]
        simp only [hbad, Bool.false_eq_true, ↓reduceIte]
        cases hx : sc.exact_argmax <;>
          simp [ae1, mass1, hx, hm_add.1, u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
      have hdec : should_run_generation__loop0_m scores n ae1 mass1 (i + 1) <
                  should_run_generation__loop0_m scores n any_exact mass i := by
        unfold should_run_generation__loop0_m should_run_generation__loop0_measure
        simp only [pure, Except.pure]; rw [h_i1]; omega
      have hstrict : ((n.toNat : Int) - ((i + 1).toNat : Int) < (n.toNat : Int) - (i.toNat : Int)) := by
        rw [h_i1]; omega
      have hstep : should_run_generation__loop0 scores n any_exact mass i =
          should_run_generation__loop0 scores n ae1 mass1 (i + 1) := by
        rw [should_run_generation__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          should_run_generation__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
        rfl
      have hm1_to : mass1.toNat = mass.toNat + sc.prob_ppm.toNat := by
        rw [hm_add.2, hsc_u64]
      have hm1_b : mass1.toNat ≤ (i + 1).toNat * PROB_SCALE.toNat := by
        rw [hm1_to, h_i1, Nat.add_mul, Nat.one_mul]; omega
      obtain ⟨r, ae', mass', i', hok, hpost⟩ := ih ae1 mass1 (i + 1) (by omega) (by omega) hm1_b
      refine ⟨r, ae', mass', i', by rw [hstep, hok], ?_⟩
      rcases hpost with ⟨hr, hnv⟩ | ⟨hr, hv, haiff, hmeq⟩
      · refine Or.inl ⟨hr, ?_⟩
        intro hall; exact hnv (fun j hj1 hj2 => hall j (by omega) hj2)
      · refine Or.inr ⟨hr, ?_, ?_, ?_⟩
        · intro j hj1 hj2
          by_cases hji : j = i.toNat
          · subst hji; exact ⟨hsc_valid, hsc_le⟩
          · exact hv j (by omega) hj2
        · rw [haiff]
          constructor
          · intro h
            rcases h with ha1 | ⟨j, hj, hjge, hje⟩
            · cases hx : sc.exact_argmax
              · simp [ae1, hx] at ha1; exact Or.inl ha1
              · exact Or.inr ⟨i.toNat, hib, Nat.le_refl _, hx⟩
            · exact Or.inr ⟨j, hj, by omega, hje⟩
          · intro h
            rcases h with ha0 | ⟨j, hj, hjge, hje⟩
            · left; cases hx : sc.exact_argmax <;> simp [ae1, hx, ha0]
            · by_cases hji : j = i.toNat
              · subst hji; left; simp [ae1, sc, hje]
              · exact Or.inr ⟨j, hj, by omega, hje⟩
        · have hsm : specMassFrom scores i.toNat = sc.prob_ppm.toNat + specMassFrom scores (i.toNat + 1) := by
            conv => lhs; unfold specMassFrom
            simp [hib, sc]
          rw [hmeq, hm1_to, h_i1, hsm]; omega

/-- Independent specification of when 5-beam generation should run (live vs full). -/
def specShouldRunGeneration (live has_generator has_constraints has_deadline : Bool)
    (remaining_ms : UInt32) (scores : Array Kkc_Score) (mass_threshold_ppm : UInt32) : Prop :=
  live = false ∧
  has_generator = true ∧
  has_constraints = false ∧
  (has_deadline = true → remaining_ms.toNat ≥ BEAM_MIN_REMAINING_MS.toNat) ∧
  (scores.size = 0 ∨
   ¬ specScoresValidFrom scores 0 ∨
   ¬ specHasExactFrom scores 0 ∨
   specMassFrom scores 0 < mass_threshold_ppm.toNat)

theorem should_run_generation_spec (live has_generator has_constraints has_deadline : Bool)
    (remaining_ms : UInt32) (scores : Array Kkc_Score) (mass_threshold_ppm : UInt32)
    (hcap : scores.size ≤ MAX_CANDIDATES.toNat) :
    ∃ r : Bool,
      should_run_generation live has_generator has_constraints has_deadline remaining_ms scores mass_threshold_ppm = .ok r ∧
      (r = true ↔ specShouldRunGeneration live has_generator has_constraints has_deadline remaining_ms scores mass_threshold_ppm) := by
  have hmaxc : MAX_CANDIDATES.toNat = 16 := rfl
  have hbm : BEAM_MIN_REMAINING_MS.toNat = 60 := rfl
  have h60 : (60 : UInt32).toNat = 60 := rfl
  by_cases hgate : (live || (!has_generator)) || has_constraints
  · refine ⟨false, ?_, ?_⟩
    · unfold should_run_generation; simp [hgate, pure, Except.pure]
    · unfold specShouldRunGeneration
      constructor
      · intro h; cases h
      · intro ⟨hl, hg, hc, _, _⟩; simp [hl, hg, hc] at hgate
  · have hl : live = false := by cases live <;> simp at hgate ⊢
    have hg : has_generator = true := by cases has_generator <;> simp [hl] at hgate ⊢
    have hc : has_constraints = false := by cases has_constraints <;> simp [hl, hg] at hgate ⊢
    by_cases hdl : has_deadline && decide (remaining_ms < (60 : UInt32))
    · refine ⟨false, ?_, ?_⟩
      · unfold should_run_generation; simp [hgate, hdl, pure, Except.pure]
      · unfold specShouldRunGeneration
        constructor
        · intro h; cases h
        · intro ⟨_, _, _, hrem, _⟩
          have hd_t : has_deadline = true := by cases has_deadline <;> simp at hdl ⊢
          have hlt : remaining_ms < (60 : UInt32) := by simpa [hd_t] using hdl
          have := UInt32.lt_iff_toNat_lt.mp hlt
          have := hrem hd_t; omega
    · have hrem_ok : has_deadline = true → remaining_ms.toNat ≥ BEAM_MIN_REMAINING_MS.toNat := by
        intro hd_t
        have hnlt : ¬ (remaining_ms < (60 : UInt32)) := by
          intro hlt; simp [hd_t, hlt] at hdl
        by_cases hlt_nat : remaining_ms.toNat < BEAM_MIN_REMAINING_MS.toNat
        · exfalso; exact hnlt (UInt32.lt_iff_toNat_lt.mpr (by omega))
        · omega
      let n : UInt32 := UInt32.ofNat scores.size
      have hn_ok : raven_len_u32 scores.size = .ok n := u32_len_ok (n := scores.size) (by omega)
      have hn_to : n.toNat = scores.size := u32_ofNat_toNat (by omega)
      by_cases h0 : scores.size = 0
      · have hn0 : n = 0 := u32_eq (by rw [hn_to, h0]; rfl)
        refine ⟨true, ?_, ?_⟩
        · unfold should_run_generation; simp [hgate, hdl, hn_ok, hn0, bind, Except.bind, pure, Except.pure]
        · unfold specShouldRunGeneration
          exact ⟨fun _ => ⟨hl, hg, hc, hrem_ok, Or.inl h0⟩, fun _ => rfl⟩
      · have hnz : ¬ (n = 0) := by
          intro h; have := congrArg UInt32.toNat h; rw [hn_to] at this
          have : (0 : UInt32).toNat = 0 := rfl; omega
        obtain ⟨r, ae', mass', i', hloop, hpost⟩ :=
          gen_loop_spec scores n hn_to hcap scores.size false 0 0 (by simp [hn_to]) (by simp) (by simp)
        rcases hpost with ⟨hr, hnv⟩ | ⟨hr, hv, haiff, hmeq⟩
        · subst hr
          refine ⟨true, ?_, ?_⟩
          · unfold should_run_generation
            simp only [hgate, Bool.false_eq_true, ↓reduceIte, hdl, bind, Except.bind, hn_ok,
              hnz, decide_false, hloop, pure, Except.pure]
          · unfold specShouldRunGeneration
            exact ⟨fun _ => ⟨hl, hg, hc, hrem_ok, Or.inr (Or.inl hnv)⟩, fun _ => rfl⟩
        · subst hr
          have hm_eq : mass'.toNat = specMassFrom scores 0 := by simpa using hmeq
          cases hae : ae' with
          | false =>
            have hnex : ¬ specHasExactFrom scores 0 := by
              intro hex; have := haiff.mpr (Or.inr hex); rw [hae] at this; cases this
            refine ⟨true, ?_, ?_⟩
            · unfold should_run_generation
              simp only [hgate, Bool.false_eq_true, ↓reduceIte, hdl, bind, Except.bind, hn_ok,
                hnz, decide_false, hloop, hae, Bool.not_false, ↓reduceIte, pure, Except.pure]
            · unfold specShouldRunGeneration
              exact ⟨fun _ => ⟨hl, hg, hc, hrem_ok, Or.inr (Or.inr (Or.inl hnex))⟩, fun _ => rfl⟩
          | true =>
            have hex : specHasExactFrom scores 0 := by
              rcases haiff.mp hae with hfalse | hok
              · cases hfalse
              · exact hok
            have hthr_u64 : (raven_ofint_u64 (mass_threshold_ppm.toNat : Int)).toNat = mass_threshold_ppm.toNat :=
              ofint_u64_nat mass_threshold_ppm.toNat (by have := mass_threshold_ppm.toNat_lt; omega)
            refine ⟨decide (mass' < raven_ofint_u64 (mass_threshold_ppm.toNat : Int)), ?_, ?_⟩
            · unfold should_run_generation
              simp only [hgate, Bool.false_eq_true, ↓reduceIte, hdl, bind, Except.bind, hn_ok,
                hnz, decide_false, hloop, hae, Bool.not_true, pure, Except.pure]
            · unfold specShouldRunGeneration
              constructor
              · intro hlt_b
                have hlt := UInt64.lt_iff_toNat_lt.mp (of_decide_eq_true hlt_b)
                rw [hm_eq, hthr_u64] at hlt
                exact ⟨hl, hg, hc, hrem_ok, Or.inr (Or.inr (Or.inr hlt))⟩
              · intro ⟨_, _, _, _, hdisj⟩
                rcases hdisj with hz | hnv | hnex | hlt
                · exact absurd hz h0
                · exact absurd hv hnv
                · exact absurd hex hnex
                · exact decide_eq_true (UInt64.lt_iff_toNat_lt.mpr (by rw [hm_eq, hthr_u64]; exact hlt))

theorem should_run_generation_ok (live has_generator has_constraints has_deadline : Bool)
    (remaining_ms : UInt32) (scores : Array Kkc_Score) (mass_threshold_ppm : UInt32)
    (hcap : scores.size ≤ MAX_CANDIDATES.toNat) :
    should_run_generation_no_fault live has_generator has_constraints has_deadline remaining_ms scores mass_threshold_ppm := by
  obtain ⟨r, hr, _⟩ := should_run_generation_spec live has_generator has_constraints has_deadline remaining_ms scores mass_threshold_ppm hcap
  unfold should_run_generation_no_fault; rw [hr]; rfl

theorem should_run_generation_ok_witness :
    ∃ (_ _ _ _ : Bool) (_ : UInt32) (scores : Array Kkc_Score) (_ : UInt32),
      ∃ (_ : scores.size ≤ MAX_CANDIDATES.toNat), True :=
  ⟨false, true, false, false, 0, #[], DEFAULT_BEAM_MASS_THRESHOLD_PPM, by decide, trivial⟩

/-- Independent specification of when calm live 1-beam recovery should run (Round 20). -/
def specShouldRunLiveGeneration (has_generator has_constraints has_deadline : Bool)
    (remaining_ms : UInt32) (scores : Array Kkc_Score) : Prop :=
  has_generator = true ∧
  has_constraints = false ∧
  (has_deadline = true → remaining_ms.toNat ≥ BEAM_MIN_REMAINING_MS.toNat) ∧
  ¬ (scores.size > 0 ∧ specScoresValidFrom scores 0 ∧ specHasExactFrom scores 0)

theorem should_run_live_generation_spec (has_generator has_constraints has_deadline : Bool)
    (remaining_ms : UInt32) (scores : Array Kkc_Score)
    (hcap : scores.size ≤ MAX_CANDIDATES.toNat) :
    ∃ r : Bool,
      should_run_live_generation has_generator has_constraints has_deadline remaining_ms scores = .ok r ∧
      (r = true ↔ specShouldRunLiveGeneration has_generator has_constraints has_deadline remaining_ms scores) := by
  have hbm : BEAM_MIN_REMAINING_MS.toNat = 60 := rfl
  have h60 : (60 : UInt32).toNat = 60 := rfl
  by_cases hgate : (!has_generator) || has_constraints
  · refine ⟨false, ?_, ?_⟩
    · unfold should_run_live_generation; simp [hgate, pure, Except.pure]
    · unfold specShouldRunLiveGeneration
      constructor
      · intro h; cases h
      · intro ⟨hg, hc, _, _⟩; simp [hg, hc] at hgate
  · have hg : has_generator = true := by cases has_generator <;> simp at hgate ⊢
    have hc : has_constraints = false := by cases has_constraints <;> simp [hg] at hgate ⊢
    by_cases hdl : has_deadline && decide (remaining_ms < (60 : UInt32))
    · refine ⟨false, ?_, ?_⟩
      · unfold should_run_live_generation; simp [hgate, hdl, pure, Except.pure]
      · unfold specShouldRunLiveGeneration
        constructor
        · intro h; cases h
        · intro ⟨_, _, hrem, _⟩
          have hd_t : has_deadline = true := by cases has_deadline <;> simp at hdl ⊢
          have hlt : remaining_ms < (60 : UInt32) := by simpa [hd_t] using hdl
          have := UInt32.lt_iff_toNat_lt.mp hlt
          have := hrem hd_t; omega
    · have hrem_ok : has_deadline = true → remaining_ms.toNat ≥ BEAM_MIN_REMAINING_MS.toNat := by
        intro hd_t
        have hnlt : ¬ (remaining_ms < (60 : UInt32)) := by
          intro hlt; simp [hd_t, hlt] at hdl
        by_cases hlt_nat : remaining_ms.toNat < BEAM_MIN_REMAINING_MS.toNat
        · exfalso; exact hnlt (UInt32.lt_iff_toNat_lt.mpr (by omega))
        · omega
      obtain ⟨ax, hax_ok, hax_iff⟩ := any_exact_argmax_spec scores hcap
      refine ⟨!ax, ?_, ?_⟩
      · unfold should_run_live_generation
        simp only [hgate, Bool.false_eq_true, ↓reduceIte, hdl, bind, Except.bind, hax_ok, pure, Except.pure]
      · unfold specShouldRunLiveGeneration
        cases hax : ax with
        | false =>
          have hnot : ¬ (scores.size > 0 ∧ specScoresValidFrom scores 0 ∧ specHasExactFrom scores 0) := by
            intro h; have := hax_iff.mpr h; rw [hax] at this; cases this
          exact ⟨fun _ => ⟨hg, hc, hrem_ok, hnot⟩, fun _ => rfl⟩
        | true =>
          have hyes : scores.size > 0 ∧ specScoresValidFrom scores 0 ∧ specHasExactFrom scores 0 :=
            hax_iff.mp hax
          constructor
          · intro h; cases h
          · intro ⟨_, _, _, hnot⟩; exact absurd hyes hnot

theorem should_run_live_generation_ok (has_generator has_constraints has_deadline : Bool)
    (remaining_ms : UInt32) (scores : Array Kkc_Score)
    (hcap : scores.size ≤ MAX_CANDIDATES.toNat) :
    should_run_live_generation_no_fault has_generator has_constraints has_deadline remaining_ms scores := by
  obtain ⟨r, hr, _⟩ := should_run_live_generation_spec has_generator has_constraints has_deadline remaining_ms scores hcap
  unfold should_run_live_generation_no_fault; rw [hr]; rfl

theorem should_run_live_generation_ok_witness :
    ∃ (_ _ _ : Bool) (_ : UInt32) (scores : Array Kkc_Score),
      ∃ (_ : scores.size ≤ MAX_CANDIDATES.toNat), True :=
  ⟨true, false, false, 0, #[], by decide, trivial⟩

end Rank

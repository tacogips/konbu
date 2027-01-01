import proofs.extracted.Choice

namespace Choice

-- ============================================================================
-- Independent specifications
-- ============================================================================

def specGapLimit (kind : UInt8) (has_context for_list : Bool) : Int64 :=
  if kind = KIND_NAME then GAP_NAME
  else if kind = KIND_FEWER_KANJI then GAP_FEWER_KANJI
  else if kind = KIND_MORE_KANJI then GAP_MORE_KANJI
  else if has_context && !for_list then GAP_OTHER_CTX
  else GAP_OTHER

def specShiftLimit (kind : UInt8) (alone : Bool) : Int64 :=
  if alone || kind = KIND_NAME then SHIFT_WIDE
  else SHIFT_NARROW

def specQualifies (item : Item) (has_context alone for_list : Bool) : Prop :=
  item.eligible = true ∧
  item.gain > (0 : Int64) ∧
  item.gap ≤ specGapLimit item.kind has_context for_list ∧
  item.shift ≤ specShiftLimit item.kind alone

def specQualifiesNoModel (item : Item) (one_seg for_list : Bool) : Prop :=
  item.eligible = true ∧
  item.gain > (0 : Int64) ∧
  item.gap ≤ NOMODEL_COST_LIMIT ∧
  (for_list = true ∨ one_seg = true ∨ item.kind = KIND_NAME ∨ item.kind = KIND_FEWER_KANJI ∨ item.kind = KIND_MORE_KANJI)

def specClockStamp (clock : UInt32) : Nat :=
  (min clock.toNat MAX_CLOCK.toNat) / 16

def specAgedWeight (weight stamp now_clock : UInt32) : Nat :=
  let w := min weight.toNat MAX_WEIGHT.toNat
  let now_st := specClockStamp now_clock
  let age_st := if stamp.toNat < now_st then now_st - stamp.toNat else 0
  let sh := min (age_st / 256) MAX_AGE_SHIFT.toNat
  w / (2 ^ sh)

def specEvictLe (aw1 st1 : Nat) (fp1 : UInt64) (aw2 st2 : Nat) (fp2 : UInt64) : Prop :=
  aw1 < aw2 ∨ (aw1 = aw2 ∧ (st1 < st2 ∨ (st1 = st2 ∧ fp1.toNat ≤ fp2.toNat)))

-- ============================================================================
-- Helper lemmas
-- ============================================================================

private theorem ebind_ok {ε α β : Type} (a : α) (f : α → Except ε β) :
    (Except.ok a >>= f) = f a := rfl

private theorem u32_len_ok {n : Nat} (h : n ≤ 4294967295) :
    raven_len_u32 n = .ok (UInt32.ofNat n) := by
  unfold raven_len_u32; simp [h]

private theorem u32_ofNat_toNat {n : Nat} (h : n < 4294967296) :
    (UInt32.ofNat n).toNat = n := by
  simp [UInt32.toNat_ofNat', h]

private theorem u32_add_ok {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    raven_add_u32 a b = .ok (a + b) := by
  unfold raven_add_u32; simp [h]

private theorem u32_sub_ok {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    raven_sub_u32 a b = .ok (a - b) := by
  unfold raven_sub_u32; simp [h]

private theorem u32_add_toNat {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    (a + b).toNat = a.toNat + b.toNat := by
  rw [UInt32.toNat_add]; exact Nat.mod_eq_of_lt h

private theorem u32_sub_toNat {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    (a - b).toNat = a.toNat - b.toNat :=
  UInt32.toNat_sub_of_le a b (UInt32.le_iff_toNat_le.mpr h)

private theorem aget_ok_val {α : Type} (v : Array α) (i : Nat) (h : i < v.size) :
    raven_aget v (i : Int) = .ok v[i] := by
  unfold raven_aget
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (v.size : Int) := by omega
  simp [hc]

private theorem ofint_u32_nat {n : Nat} (h : n < 4294967296) :
    (raven_ofint_u32 (n : Int)).toNat = n := by
  unfold raven_ofint_u32
  have hmod : ((n : Int) % (4294967296 : Int)).toNat = n := by omega
  rw [hmod]
  exact u32_ofNat_toNat h

private theorem shr_raw_u32_toNat (a : UInt32) (k : Nat) :
    (raven_shr_raw_u32 a (k : Int)).toNat = a.toNat / (2 ^ k) := by
  unfold raven_shr_raw_u32
  have hlt : a.toNat < 4294967296 := a.toNat_lt
  have hdiv : a.toNat / (2 ^ k) < 4294967296 := Nat.lt_of_le_of_lt (Nat.div_le_self _ _) hlt
  have hcast : ((a.toNat : Int) / (2 : Int) ^ (k : Int).toNat) = ((a.toNat / 2 ^ k : Nat) : Int) := by
    simp [Int.natCast_ediv]
  rw [hcast]
  exact ofint_u32_nat hdiv

private theorem shl_raw_u32_toNat (a : UInt32) (k : Nat) (h : a.toNat * (2 ^ k) < 4294967296) :
    (raven_shl_raw_u32 a (k : Int)).toNat = a.toNat * (2 ^ k) := by
  unfold raven_shl_raw_u32
  have hcast : ((a.toNat : Int) * (2 : Int) ^ (k : Int).toNat) = ((a.toNat * 2 ^ k : Nat) : Int) := by
    simp
  rw [hcast]
  exact ofint_u32_nat h

private theorem i64_le_of_not_gt {a b : Int64} (h : ¬ (a > b)) : a ≤ b := by
  have h1 : ¬ (b < a) := h
  exact Int64.not_lt.mp h1

private theorem i64_gt_of_not_le {a b : Int64} (h : ¬ (a ≤ b)) : a > b := by
  exact Int64.not_le.mp h

-- ============================================================================
-- 1. gap_limit, shift_limit, qualifies
-- ============================================================================

theorem gap_limit_spec (kind : UInt8) (has_context for_list : Bool) :
    gap_limit kind has_context for_list = .ok (specGapLimit kind has_context for_list) := by
  unfold gap_limit specGapLimit KIND_NAME KIND_FEWER_KANJI KIND_MORE_KANJI GAP_NAME GAP_FEWER_KANJI GAP_MORE_KANJI GAP_OTHER GAP_OTHER_CTX
  by_cases h0 : kind = 0
  · simp [h0, pure, Except.pure]
  · by_cases h1 : kind = 1
    · simp [h1, pure, Except.pure]
    · by_cases h2 : kind = 2
      · simp [h2, pure, Except.pure]
      · cases has_context <;> cases for_list <;> simp [h0, h1, h2, pure, Except.pure]

theorem gap_limit_ok (kind : UInt8) (has_context for_list : Bool) :
    gap_limit_no_fault kind has_context for_list := by
  unfold gap_limit_no_fault; rw [gap_limit_spec]; rfl

theorem shift_limit_spec (kind : UInt8) (alone : Bool) :
    shift_limit kind alone = .ok (specShiftLimit kind alone) := by
  unfold shift_limit specShiftLimit KIND_NAME SHIFT_WIDE SHIFT_NARROW
  cases alone <;> by_cases h0 : kind = 0 <;> simp [h0, pure, Except.pure]

theorem shift_limit_ok (kind : UInt8) (alone : Bool) :
    shift_limit_no_fault kind alone := by
  unfold shift_limit_no_fault; rw [shift_limit_spec]; rfl

theorem qualifies_spec (item : Item) (has_context alone for_list : Bool) :
    ∃ r : Bool,
      qualifies item has_context alone for_list = .ok r ∧
      (r = true ↔ specQualifies item has_context alone for_list) := by
  unfold qualifies specQualifies
  rw [gap_limit_spec, shift_limit_spec]
  by_cases h1 : (!item.eligible) || decide (item.gain ≤ (0 : Int64))
  · refine ⟨false, by simp [h1, pure, Except.pure], ?_⟩
    constructor
    · intro h; cases h
    · intro ⟨he, hg, _, _⟩
      have hng : ¬ (item.gain ≤ (0 : Int64)) := Int64.not_le.mpr hg
      simp [he, hng] at h1
  · have he : item.eligible = true := by
      cases h : item.eligible <;> simp [h] at h1 ⊢
    have hng : ¬ (item.gain ≤ (0 : Int64)) := by
      intro hle; simp [he, hle] at h1
    have hg : item.gain > (0 : Int64) := i64_gt_of_not_le hng
    by_cases h2 : item.gap > specGapLimit item.kind has_context for_list
    · refine ⟨false, by simp [h1, h2, bind, Except.bind, pure, Except.pure], ?_⟩
      constructor
      · intro h; cases h
      · intro ⟨_, _, hgap, _⟩
        exact absurd h2 (Int64.not_lt.mpr hgap)
    · have hgap : item.gap ≤ specGapLimit item.kind has_context for_list := i64_le_of_not_gt h2
      by_cases h3 : item.shift > specShiftLimit item.kind alone
      · refine ⟨false, by simp [h1, h2, h3, bind, Except.bind, pure, Except.pure], ?_⟩
        constructor
        · intro h; cases h
        · intro ⟨_, _, _, hsh⟩
          exact absurd h3 (Int64.not_lt.mpr hsh)
      · have hsh : item.shift ≤ specShiftLimit item.kind alone := i64_le_of_not_gt h3
        refine ⟨true, by simp [h1, h2, h3, bind, Except.bind, pure, Except.pure], ?_⟩
        exact ⟨fun _ => ⟨he, hg, hgap, hsh⟩, fun _ => rfl⟩

theorem qualifies_ok (item : Item) (has_context alone for_list : Bool) :
    qualifies_no_fault item has_context alone for_list := by
  obtain ⟨r, hr, _⟩ := qualifies_spec item has_context alone for_list
  unfold qualifies_no_fault; rw [hr]; rfl

-- ============================================================================
-- 2. pick
-- ============================================================================

private def PickInv (items : Array Item) (base_idx : UInt32) (has_context alone : Bool)
    (limit best_idx : UInt32) (best_gain best_gap : Int64) (found : Bool) : Prop :=
  (found = true →
    best_idx.toNat < limit.toNat ∧
    best_idx.toNat < items.size ∧
    best_idx ≠ base_idx ∧
    specQualifies items[best_idx.toNat]! has_context alone false ∧
    best_gain = items[best_idx.toNat]!.gain ∧
    best_gap = items[best_idx.toNat]!.gap ∧
    ∀ j : Nat, j < limit.toNat → j < items.size → j ≠ base_idx.toNat →
      specQualifies items[j]! has_context alone false →
      items[j]!.gain < best_gain ∨ (items[j]!.gain = best_gain ∧ best_gap ≤ items[j]!.gap)) ∧
  (found = false →
    best_idx = base_idx ∧
    ∀ j : Nat, j < limit.toNat → j < items.size → j ≠ base_idx.toNat →
      ¬ specQualifies items[j]! has_context alone false)

private theorem pick_loop_done (items : Array Item) (base_idx : UInt32) (has_context alone : Bool)
    (n best_idx : UInt32) (best_gain best_gap : Int64) (found : Bool) (i : UInt32)
    (hge : ¬ (i < n)) :
    pick__loop0 items base_idx has_context alone n best_idx best_gain best_gap found i =
      .ok (none, best_idx, best_gain, best_gap, found, i) := by
  rw [pick__loop0]
  simp [hge, pure, Except.pure]

private theorem pick_loop_spec (items : Array Item) (base_idx : UInt32) (has_context alone : Bool)
    (n : UInt32) (hn : n.toNat = items.size) (hcap : items.size ≤ MAX_ITEMS.toNat) :
    ∀ rem : Nat, ∀ best_idx : UInt32, ∀ best_gain best_gap : Int64, ∀ found : Bool, ∀ i : UInt32,
      rem = n.toNat - i.toNat →
      i.toNat ≤ n.toNat →
      PickInv items base_idx has_context alone i best_idx best_gain best_gap found →
      ∃ bidx : UInt32, ∃ bgain bgap : Int64, ∃ bfound : Bool, ∃ i' : UInt32,
        pick__loop0 items base_idx has_context alone n best_idx best_gain best_gap found i =
          .ok (none, bidx, bgain, bgap, bfound, i') ∧
        PickInv items base_idx has_context alone n bidx bgain bgap bfound := by
  intro rem
  induction rem with
  | zero =>
    intro best_idx best_gain best_gap found i hrem hle hinv
    have heq : i = n := UInt32.toNat_inj.mp (by omega)
    subst heq
    exact ⟨best_idx, best_gain, best_gap, found, i,
      pick_loop_done items base_idx has_context alone i best_idx best_gain best_gap found i (UInt32.lt_irrefl i),
      hinv⟩
  | succ rem ih =>
    intro best_idx best_gain best_gap found i hrem hle hinv
    have hilt : i.toNat < n.toNat := by omega
    have hi : i < n := UInt32.lt_iff_toNat_lt.mpr hilt
    have hidx : i.toNat < items.size := by omega
    have hmax : MAX_ITEMS.toNat = 32 := rfl
    have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
    have hnonneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((n.toNat : Int) - ((i + 1).toNat : Int) < (n.toNat : Int) - (i.toNat : Int)) := by
      rw [h_i1]; omega
    by_cases hib : i = base_idx
    · have hbody : pick__loop0_body items base_idx has_context alone n best_idx best_gain best_gap found i =
          .ok (0, none, best_idx, best_gain, best_gap, found, i + 1) := by
        unfold pick__loop0_body
        simp only [hib, ne_eq, not_true_eq_false, decide_false, Bool.false_eq_true, ↓reduceIte]
        have hadd_b : raven_add_u32 base_idx (1 : UInt32) = .ok (base_idx + 1) := by
          rw [← hib]; exact u32_add_ok h_iadd
        simp [hadd_b, bind, Except.bind, pure, Except.pure]
      have hdec : pick__loop0_m items base_idx has_context alone n best_idx best_gain best_gap found (i + 1) <
                  pick__loop0_m items base_idx has_context alone n best_idx best_gain best_gap found i := by
        unfold pick__loop0_m pick__loop0_measure; simp only [pure, Except.pure]; rw [h_i1]; omega
      have hstep : pick__loop0 items base_idx has_context alone n best_idx best_gain best_gap found i =
          pick__loop0 items base_idx has_context alone n best_idx best_gain best_gap found (i + 1) := by
        rw [pick__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          pick__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      have hinv' : PickInv items base_idx has_context alone (i + 1) best_idx best_gain best_gap found := by
        constructor
        · intro hf
          obtain ⟨hbi, hsz, hnb, hq, hbg, hbp, hall⟩ := hinv.1 hf
          refine ⟨by omega, hsz, hnb, hq, hbg, hbp, ?_⟩
          intro j hj hj' hjb hjq
          by_cases hji : j = i.toNat
          · subst hji; rw [hib] at hjb; exact absurd rfl hjb
          · exact hall j (by omega) hj' hjb hjq
        · intro hf
          obtain ⟨hbb, hall⟩ := hinv.2 hf
          refine ⟨hbb, ?_⟩
          intro j hj hj' hjb
          by_cases hji : j = i.toNat
          · subst hji; rw [hib] at hjb; exact absurd rfl hjb
          · exact hall j (by omega) hj' hjb
      obtain ⟨bidx, bgain, bgap, bfound, i', hok, hend⟩ := ih best_idx best_gain best_gap found (i + 1) (by omega) (by omega) hinv'
      exact ⟨bidx, bgain, bgap, bfound, i', by rw [hstep, hok], hend⟩
    · have hib_nat : i.toNat ≠ base_idx.toNat := fun h => hib (UInt32.toNat_inj.mp h)
      let it := items[i.toNat]
      have hit_bang : items[i.toNat]! = it := getElem!_pos items i.toNat hidx
      obtain ⟨q, hq_ok, hq_iff⟩ := qualifies_spec it has_context alone false
      let upd : Bool := ((!found) || decide (it.gain > best_gain)) || (decide (it.gain = best_gain) && decide (it.gap < best_gap))
      let bidx' : UInt32 := if q && upd then i else best_idx
      let bgain' : Int64 := if q && upd then it.gain else best_gain
      let bgap' : Int64 := if q && upd then it.gap else best_gap
      let found' : Bool := if q && upd then true else found
      have hbody : pick__loop0_body items base_idx has_context alone n best_idx best_gain best_gap found i =
          .ok (0, none, bidx', bgain', bgap', found', i + 1) := by
        unfold pick__loop0_body
        dsimp only
        simp only [hib, ne_eq, not_false_eq_true, decide_true, ↓reduceIte,
          aget_ok_val items i.toNat hidx, ebind_ok, show items[i.toNat] = it from rfl, hq_ok]
        cases hq : q with
        | false =>
          simp [bidx', bgain', bgap', found', hq, u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
        | true =>
          cases hu : upd <;>
            simp [bidx', bgain', bgap', found', upd, hq, hu, u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
      have hdec : pick__loop0_m items base_idx has_context alone n bidx' bgain' bgap' found' (i + 1) <
                  pick__loop0_m items base_idx has_context alone n best_idx best_gain best_gap found i := by
        unfold pick__loop0_m pick__loop0_measure; simp only [pure, Except.pure]; rw [h_i1]; omega
      have hstep : pick__loop0 items base_idx has_context alone n best_idx best_gain best_gap found i =
          pick__loop0 items base_idx has_context alone n bidx' bgain' bgap' found' (i + 1) := by
        rw [pick__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          pick__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      have hinv' : PickInv items base_idx has_context alone (i + 1) bidx' bgain' bgap' found' := by
        cases hq : q with
        | false =>
          have hnq : ¬ specQualifies it has_context alone false := by
            intro h; have := hq_iff.mpr h; rw [hq] at this; cases this
          simp only [bidx', bgain', bgap', found', hq, Bool.false_and, Bool.false_eq_true, ↓reduceIte]
          constructor
          · intro hf
            obtain ⟨hbi, hsz, hnb, hqi, hbg, hbp, hall⟩ := hinv.1 hf
            refine ⟨by omega, hsz, hnb, hqi, hbg, hbp, ?_⟩
            intro j hj hj' hjb hjq
            by_cases hji : j = i.toNat
            · subst hji; rw [hit_bang] at hjq; exact absurd hjq hnq
            · exact hall j (by omega) hj' hjb hjq
          · intro hf
            obtain ⟨hbb, hall⟩ := hinv.2 hf
            refine ⟨hbb, ?_⟩
            intro j hj hj' hjb
            by_cases hji : j = i.toNat
            · subst hji; rw [hit_bang]; exact hnq
            · exact hall j (by omega) hj' hjb
        | true =>
          have hqi : specQualifies it has_context alone false := hq_iff.mp hq
          cases hu : upd with
          | true =>
            simp only [bidx', bgain', bgap', found', hq, hu, Bool.true_and, ↓reduceIte]
            constructor
            · intro _
              refine ⟨by omega, hidx, hib, by rw [hit_bang]; exact hqi, by rw [hit_bang], by rw [hit_bang], ?_⟩
              intro j hj hj' hjb hjq
              by_cases hji : j = i.toNat
              · subst hji; rw [hit_bang]; exact Or.inr ⟨rfl, Int64.le_refl _⟩
              · cases hf0 : found with
                | false =>
                  exact absurd hjq ((hinv.2 hf0).2 j (by omega) hj' hjb)
                | true =>
                  have hall := (hinv.1 hf0).2.2.2.2.2.2 j (by omega) hj' hjb hjq
                  have hu' : decide (it.gain > best_gain) || (decide (it.gain = best_gain) && decide (it.gap < best_gap)) = true := by
                    simpa [upd, hf0] using hu
                  rcases Bool.or_eq_true_iff.mp hu' with hgt_b | heq_b
                  · have hgt : best_gain < it.gain := of_decide_eq_true hgt_b
                    rcases hall with hjlt | ⟨hjeq, _⟩
                    · exact Or.inl (Int64.lt_trans hjlt hgt)
                    · exact Or.inl (by rw [hjeq]; exact hgt)
                  · have ⟨heq_g, hlt_p⟩ := Bool.and_eq_true_iff.mp heq_b
                    have heq_gain : it.gain = best_gain := of_decide_eq_true heq_g
                    have hlt_gap : it.gap < best_gap := of_decide_eq_true hlt_p
                    rcases hall with hjlt | ⟨hjeq, hjle⟩
                    · exact Or.inl (by rw [heq_gain]; exact hjlt)
                    · exact Or.inr ⟨by rw [hjeq, heq_gain], Int64.le_trans (Int64.le_of_lt hlt_gap) hjle⟩
            · intro h; cases h
          | false =>
            simp only [bidx', bgain', bgap', found', hq, hu, Bool.and_false, Bool.false_eq_true, ↓reduceIte]
            have hf0 : found = true := by
              cases h : found with
              | true => rfl
              | false => simp [upd, h] at hu
            constructor
            · intro _
              obtain ⟨hbi, hsz, hnb, hqb, hbg, hbp, hall⟩ := hinv.1 hf0
              refine ⟨by omega, hsz, hnb, hqb, hbg, hbp, ?_⟩
              intro j hj hj' hjb hjq
              by_cases hji : j = i.toNat
              · subst hji; rw [hit_bang]
                have hng : ¬ (it.gain > best_gain) := by
                  intro h; simp [upd, hf0, h] at hu
                have hle_g : it.gain ≤ best_gain := i64_le_of_not_gt hng
                by_cases heg : it.gain = best_gain
                · have hnp : ¬ (it.gap < best_gap) := by
                    intro h; simp [upd, hf0, heg, h] at hu
                  exact Or.inr ⟨heg, i64_le_of_not_gt hnp⟩
                · exact Or.inl (Int64.lt_iff_le_and_ne.mpr ⟨hle_g, heg⟩)
              · exact hall j (by omega) hj' hjb hjq
            · intro h; rw [hf0] at h; cases h
      obtain ⟨bidx, bgain, bgap, bfound, i', hok, hend⟩ := ih bidx' bgain' bgap' found' (i + 1) (by omega) (by omega) hinv'
      exact ⟨bidx, bgain, bgap, bfound, i', by rw [hstep, hok], hend⟩

theorem pick_spec (items : Array Item) (base_idx : UInt32) (has_context alone : Bool)
    (hcap : items.size ≤ MAX_ITEMS.toNat) :
    ∃ r : UInt32,
      pick items base_idx has_context alone = .ok r ∧
      (r = base_idx ∨
        (r.toNat < items.size ∧ r ≠ base_idx ∧
          specQualifies items[r.toNat]! has_context alone false ∧
          ∀ j : Nat, j < items.size → j ≠ base_idx.toNat →
            specQualifies items[j]! has_context alone false →
            items[j]!.gain < items[r.toNat]!.gain ∨
            (items[j]!.gain = items[r.toNat]!.gain ∧ items[r.toNat]!.gap ≤ items[j]!.gap))) ∧
      (r = base_idx → base_idx.toNat < items.size →
        ∀ j : Nat, j < items.size → j ≠ base_idx.toNat →
          ¬ specQualifies items[j]! has_context alone false) := by
  have hmax : MAX_ITEMS.toNat = 32 := rfl
  have h0_nat : (0 : UInt32).toNat = 0 := rfl
  have h32_nat : (32 : UInt32).toNat = 32 := rfl
  have hn_ok : raven_len_u32 items.size = .ok (UInt32.ofNat items.size) := u32_len_ok (by omega)
  let n := UInt32.ofNat items.size
  have hn_nat : n.toNat = items.size := u32_ofNat_toNat (by omega)
  by_cases hguard : (decide (n = (0 : UInt32)) || decide (n > (32 : UInt32))) || decide (base_idx ≥ n)
  · refine ⟨base_idx, ?_, Or.inl rfl, ?_⟩
    · unfold pick
      simp only [bind, Except.bind, hn_ok, show UInt32.ofNat items.size = n from rfl, hguard, ↓reduceIte, pure, Except.pure]
    · intro _ hblt
      have hnz : ¬ (n = (0 : UInt32)) := by
        intro h; have := congrArg UInt32.toNat h; rw [hn_nat, h0_nat] at this; omega
      have hng : ¬ (n > (32 : UInt32)) := by
        intro h; have := UInt32.lt_iff_toNat_lt.mp h; rw [hn_nat, h32_nat] at this; omega
      have hnb : ¬ (base_idx ≥ n) := by
        intro h; have := UInt32.le_iff_toNat_le.mp h; rw [hn_nat] at this; omega
      simp [hnz, hng, hnb] at hguard
  · have hinv0 : PickInv items base_idx has_context alone 0 base_idx 0 0 false := by
      constructor
      · intro h; cases h
      · intro _; exact ⟨rfl, fun j hj => by rw [h0_nat] at hj; omega⟩
    obtain ⟨bidx, bgain, bgap, bfound, i', hloop, hend⟩ :=
      pick_loop_spec items base_idx has_context alone n hn_nat hcap n.toNat base_idx 0 0 false 0 (by simp) (by simp) hinv0
    refine ⟨bidx, ?_, ?_, ?_⟩
    · unfold pick
      simp only [bind, Except.bind, hn_ok, show UInt32.ofNat items.size = n from rfl, hguard, Bool.false_eq_true, ↓reduceIte, hloop, pure, Except.pure]
    · cases hf : bfound with
      | false => exact Or.inl (hend.2 hf).1
      | true =>
        obtain ⟨_, hsz, hnb, hq, hbg, hbp, hall⟩ := hend.1 hf
        refine Or.inr ⟨hsz, hnb, hq, ?_⟩
        intro j hj hjb hjq
        have := hall j (by omega) hj hjb hjq
        rwa [hbg, hbp] at this
    · intro hrb _ j hj hjb
      cases hf : bfound with
      | false => exact (hend.2 hf).2 j (by omega) hj hjb
      | true => exact absurd hrb (hend.1 hf).2.2.1

theorem pick_other_context_bound (items : Array Item) (base_idx : UInt32) (alone : Bool)
    (hcap : items.size ≤ MAX_ITEMS.toNat) :
    ∃ r : UInt32,
      pick items base_idx true alone = .ok r ∧
      (r ≠ base_idx → items[r.toNat]!.kind = KIND_OTHER → items[r.toNat]!.gap ≤ GAP_OTHER_CTX) := by
  obtain ⟨r, hr, hspec, _⟩ := pick_spec items base_idx true alone hcap
  refine ⟨r, hr, ?_⟩
  intro hne hk
  rcases hspec with heq | ⟨_, _, hq, _⟩
  · exact absurd heq hne
  · have hgap := hq.2.2.1
    rw [hk] at hgap
    simpa [specGapLimit, KIND_OTHER, KIND_NAME, KIND_FEWER_KANJI, KIND_MORE_KANJI] using hgap

theorem pick_no_gain_keeps_base (items : Array Item) (base_idx : UInt32) (has_context alone : Bool)
    (hcap : items.size ≤ MAX_ITEMS.toNat)
    (hno : ∀ j : Nat, j < items.size → items[j]!.gain ≤ (0 : Int64)) :
    pick items base_idx has_context alone = .ok base_idx := by
  obtain ⟨r, hr, hspec, _⟩ := pick_spec items base_idx has_context alone hcap
  rcases hspec with heq | ⟨hsz, _, hq, _⟩
  · rw [heq] at hr; exact hr
  · exfalso
    have hle := hno r.toNat hsz
    exact Int64.not_le.mpr hq.2.1 hle

theorem pick_ok (items : Array Item) (base_idx : UInt32) (has_context alone : Bool)
    (hcap : items.size ≤ MAX_ITEMS.toNat) :
    pick_no_fault items base_idx has_context alone := by
  obtain ⟨r, hr, _, _⟩ := pick_spec items base_idx has_context alone hcap
  unfold pick_no_fault; rw [hr]; rfl

theorem pick_ok_witness :
    ∃ (items : Array Item) (_ : UInt32) (_ _ : Bool), ∃ (_ : items.size ≤ MAX_ITEMS.toNat), True :=
  ⟨#[], 0, false, false, by decide, trivial⟩

-- ============================================================================
-- 3. qualifies_no_model, pick_no_model
-- ============================================================================

theorem qualifies_no_model_spec (item : Item) (one_seg for_list : Bool) :
    ∃ r : Bool,
      qualifies_no_model item one_seg for_list = .ok r ∧
      (r = true ↔ specQualifiesNoModel item one_seg for_list) := by
  unfold qualifies_no_model specQualifiesNoModel NOMODEL_COST_LIMIT KIND_NAME KIND_FEWER_KANJI KIND_MORE_KANJI
  by_cases h1 : (!item.eligible) || decide (item.gain ≤ (0 : Int64))
  · refine ⟨false, by simp [h1, pure, Except.pure], ?_⟩
    constructor
    · intro h; cases h
    · intro ⟨he, hg, _, _⟩
      have hng : ¬ (item.gain ≤ (0 : Int64)) := Int64.not_le.mpr hg
      simp [he, hng] at h1
  · have he : item.eligible = true := by cases h : item.eligible <;> simp [h] at h1 ⊢
    have hng : ¬ (item.gain ≤ (0 : Int64)) := fun hle => by simp [he, hle] at h1
    have hg : item.gain > (0 : Int64) := i64_gt_of_not_le hng
    by_cases h2 : item.gap > (1500 : Int64)
    · refine ⟨false, by simp [h1, h2, pure, Except.pure], ?_⟩
      constructor
      · intro h; cases h
      · intro ⟨_, _, hle, _⟩; exact absurd h2 (Int64.not_lt.mpr hle)
    · have hle : item.gap ≤ (1500 : Int64) := i64_le_of_not_gt h2
      by_cases h3 : (((((!for_list) && (!one_seg)) && decide (item.kind ≠ 0)) && decide (item.kind ≠ 1)) && decide (item.kind ≠ 2)) = true
      · refine ⟨false, ?_, ?_⟩
        · simp only [h1, Bool.false_eq_true, ↓reduceIte, h2, decide_false, h3, pure, Except.pure]
        · constructor
          · intro h; cases h
          · intro ⟨_, _, _, hk⟩
            rcases hk with hfl | hos | h0 | h1k | h2k
            · simp [hfl] at h3
            · simp [hos] at h3
            · simp [h0] at h3
            · simp [h1k] at h3
            · simp [h2k] at h3
      · refine ⟨true, ?_, ?_⟩
        · simp only [h1, Bool.false_eq_true, ↓reduceIte, h2, decide_false, h3, pure, Except.pure]
        · constructor
          · intro _
            refine ⟨he, hg, hle, ?_⟩
            cases hfl : for_list with
            | true => exact Or.inl rfl
            | false =>
              cases hos : one_seg with
              | true => exact Or.inr (Or.inl rfl)
              | false =>
                by_cases h0 : item.kind = 0
                · exact Or.inr (Or.inr (Or.inl h0))
                · by_cases h1k : item.kind = 1
                  · exact Or.inr (Or.inr (Or.inr (Or.inl h1k)))
                  · by_cases h2k : item.kind = 2
                    · exact Or.inr (Or.inr (Or.inr (Or.inr h2k)))
                    · exfalso; exact h3 (by simp [hfl, hos, h0, h1k, h2k])
          · intro _; rfl

theorem qualifies_no_model_ok (item : Item) (one_seg for_list : Bool) :
    qualifies_no_model_no_fault item one_seg for_list := by
  obtain ⟨r, hr, _⟩ := qualifies_no_model_spec item one_seg for_list
  unfold qualifies_no_model_no_fault; rw [hr]; rfl

private def PickNMInv (items : Array Item) (base_idx : UInt32) (one_seg : Bool)
    (limit best_idx : UInt32) (best_gain best_cost : Int64) (found : Bool) : Prop :=
  (found = true →
    best_idx.toNat < limit.toNat ∧
    best_idx.toNat < items.size ∧
    best_idx ≠ base_idx ∧
    specQualifiesNoModel items[best_idx.toNat]! one_seg false ∧
    best_gain = items[best_idx.toNat]!.gain ∧
    best_cost = items[best_idx.toNat]!.gap ∧
    ∀ j : Nat, j < limit.toNat → j < items.size → j ≠ base_idx.toNat →
      specQualifiesNoModel items[j]! one_seg false →
      items[j]!.gain < best_gain ∨ (items[j]!.gain = best_gain ∧ best_cost ≤ items[j]!.gap)) ∧
  (found = false →
    best_idx = base_idx ∧
    ∀ j : Nat, j < limit.toNat → j < items.size → j ≠ base_idx.toNat →
      ¬ specQualifiesNoModel items[j]! one_seg false)

private theorem pick_nm_loop_done (items : Array Item) (base_idx : UInt32) (one_seg : Bool)
    (n best_idx : UInt32) (best_gain best_cost : Int64) (found : Bool) (i : UInt32)
    (hge : ¬ (i < n)) :
    pick_no_model__loop0 items base_idx one_seg n best_idx best_gain best_cost found i =
      .ok (none, best_idx, best_gain, best_cost, found, i) := by
  rw [pick_no_model__loop0]; simp [hge, pure, Except.pure]

private theorem pick_nm_loop_spec (items : Array Item) (base_idx : UInt32) (one_seg : Bool)
    (n : UInt32) (hn : n.toNat = items.size) (hcap : items.size ≤ MAX_ITEMS.toNat) :
    ∀ rem : Nat, ∀ best_idx : UInt32, ∀ best_gain best_cost : Int64, ∀ found : Bool, ∀ i : UInt32,
      rem = n.toNat - i.toNat →
      i.toNat ≤ n.toNat →
      PickNMInv items base_idx one_seg i best_idx best_gain best_cost found →
      ∃ bidx : UInt32, ∃ bgain bcost : Int64, ∃ bfound : Bool, ∃ i' : UInt32,
        pick_no_model__loop0 items base_idx one_seg n best_idx best_gain best_cost found i =
          .ok (none, bidx, bgain, bcost, bfound, i') ∧
        PickNMInv items base_idx one_seg n bidx bgain bcost bfound := by
  intro rem
  induction rem with
  | zero =>
    intro best_idx best_gain best_cost found i hrem hle hinv
    have heq : i = n := UInt32.toNat_inj.mp (by omega)
    subst heq
    exact ⟨best_idx, best_gain, best_cost, found, i,
      pick_nm_loop_done items base_idx one_seg i best_idx best_gain best_cost found i (UInt32.lt_irrefl i),
      hinv⟩
  | succ rem ih =>
    intro best_idx best_gain best_cost found i hrem hle hinv
    have hilt : i.toNat < n.toNat := by omega
    have hi : i < n := UInt32.lt_iff_toNat_lt.mpr hilt
    have hidx : i.toNat < items.size := by omega
    have hmax : MAX_ITEMS.toNat = 32 := rfl
    have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
    have hnonneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((n.toNat : Int) - ((i + 1).toNat : Int) < (n.toNat : Int) - (i.toNat : Int)) := by
      rw [h_i1]; omega
    by_cases hib : i = base_idx
    · have hbody : pick_no_model__loop0_body items base_idx one_seg n best_idx best_gain best_cost found i =
          .ok (0, none, best_idx, best_gain, best_cost, found, i + 1) := by
        unfold pick_no_model__loop0_body
        simp only [hib, ne_eq, not_true_eq_false, decide_false, Bool.false_eq_true, ↓reduceIte]
        have hadd_b : raven_add_u32 base_idx (1 : UInt32) = .ok (base_idx + 1) := by
          rw [← hib]; exact u32_add_ok h_iadd
        simp [hadd_b, bind, Except.bind, pure, Except.pure]
      have hdec : pick_no_model__loop0_m items base_idx one_seg n best_idx best_gain best_cost found (i + 1) <
                  pick_no_model__loop0_m items base_idx one_seg n best_idx best_gain best_cost found i := by
        unfold pick_no_model__loop0_m pick_no_model__loop0_measure; simp only [pure, Except.pure]; rw [h_i1]; omega
      have hstep : pick_no_model__loop0 items base_idx one_seg n best_idx best_gain best_cost found i =
          pick_no_model__loop0 items base_idx one_seg n best_idx best_gain best_cost found (i + 1) := by
        rw [pick_no_model__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          pick_no_model__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      have hinv' : PickNMInv items base_idx one_seg (i + 1) best_idx best_gain best_cost found := by
        constructor
        · intro hf
          obtain ⟨hbi, hsz, hnb, hq, hbg, hbp, hall⟩ := hinv.1 hf
          refine ⟨by omega, hsz, hnb, hq, hbg, hbp, ?_⟩
          intro j hj hj' hjb hjq
          by_cases hji : j = i.toNat
          · subst hji; rw [hib] at hjb; exact absurd rfl hjb
          · exact hall j (by omega) hj' hjb hjq
        · intro hf
          obtain ⟨hbb, hall⟩ := hinv.2 hf
          refine ⟨hbb, ?_⟩
          intro j hj hj' hjb
          by_cases hji : j = i.toNat
          · subst hji; rw [hib] at hjb; exact absurd rfl hjb
          · exact hall j (by omega) hj' hjb
      obtain ⟨bidx, bgain, bcost, bfound, i', hok, hend⟩ := ih best_idx best_gain best_cost found (i + 1) (by omega) (by omega) hinv'
      exact ⟨bidx, bgain, bcost, bfound, i', by rw [hstep, hok], hend⟩
    · let it := items[i.toNat]
      have hit_bang : items[i.toNat]! = it := getElem!_pos items i.toNat hidx
      obtain ⟨q, hq_ok, hq_iff⟩ := qualifies_no_model_spec it one_seg false
      let upd : Bool := ((!found) || decide (it.gain > best_gain)) || (decide (it.gain = best_gain) && decide (it.gap < best_cost))
      let bidx' : UInt32 := if q && upd then i else best_idx
      let bgain' : Int64 := if q && upd then it.gain else best_gain
      let bcost' : Int64 := if q && upd then it.gap else best_cost
      let found' : Bool := if q && upd then true else found
      have hbody : pick_no_model__loop0_body items base_idx one_seg n best_idx best_gain best_cost found i =
          .ok (0, none, bidx', bgain', bcost', found', i + 1) := by
        unfold pick_no_model__loop0_body
        dsimp only
        simp only [hib, ne_eq, not_false_eq_true, decide_true, ↓reduceIte,
          aget_ok_val items i.toNat hidx, ebind_ok, show items[i.toNat] = it from rfl, hq_ok]
        cases hq : q with
        | false =>
          simp [bidx', bgain', bcost', found', hq, u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
        | true =>
          cases hu : upd <;>
            simp [bidx', bgain', bcost', found', upd, hq, hu, u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
      have hdec : pick_no_model__loop0_m items base_idx one_seg n bidx' bgain' bcost' found' (i + 1) <
                  pick_no_model__loop0_m items base_idx one_seg n best_idx best_gain best_cost found i := by
        unfold pick_no_model__loop0_m pick_no_model__loop0_measure; simp only [pure, Except.pure]; rw [h_i1]; omega
      have hstep : pick_no_model__loop0 items base_idx one_seg n best_idx best_gain best_cost found i =
          pick_no_model__loop0 items base_idx one_seg n bidx' bgain' bcost' found' (i + 1) := by
        rw [pick_no_model__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          pick_no_model__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      have hinv' : PickNMInv items base_idx one_seg (i + 1) bidx' bgain' bcost' found' := by
        cases hq : q with
        | false =>
          have hnq : ¬ specQualifiesNoModel it one_seg false := by
            intro h; have := hq_iff.mpr h; rw [hq] at this; cases this
          simp only [bidx', bgain', bcost', found', hq, Bool.false_and, Bool.false_eq_true, ↓reduceIte]
          constructor
          · intro hf
            obtain ⟨hbi, hsz, hnb, hqi, hbg, hbp, hall⟩ := hinv.1 hf
            refine ⟨by omega, hsz, hnb, hqi, hbg, hbp, ?_⟩
            intro j hj hj' hjb hjq
            by_cases hji : j = i.toNat
            · subst hji; rw [hit_bang] at hjq; exact absurd hjq hnq
            · exact hall j (by omega) hj' hjb hjq
          · intro hf
            obtain ⟨hbb, hall⟩ := hinv.2 hf
            refine ⟨hbb, ?_⟩
            intro j hj hj' hjb
            by_cases hji : j = i.toNat
            · subst hji; rw [hit_bang]; exact hnq
            · exact hall j (by omega) hj' hjb
        | true =>
          have hqi : specQualifiesNoModel it one_seg false := hq_iff.mp hq
          cases hu : upd with
          | true =>
            simp only [bidx', bgain', bcost', found', hq, hu, Bool.true_and, ↓reduceIte]
            constructor
            · intro _
              refine ⟨by omega, hidx, hib, by rw [hit_bang]; exact hqi, by rw [hit_bang], by rw [hit_bang], ?_⟩
              intro j hj hj' hjb hjq
              by_cases hji : j = i.toNat
              · subst hji; rw [hit_bang]; exact Or.inr ⟨rfl, Int64.le_refl _⟩
              · cases hf0 : found with
                | false => exact absurd hjq ((hinv.2 hf0).2 j (by omega) hj' hjb)
                | true =>
                  have hall := (hinv.1 hf0).2.2.2.2.2.2 j (by omega) hj' hjb hjq
                  have hu' : decide (it.gain > best_gain) || (decide (it.gain = best_gain) && decide (it.gap < best_cost)) = true := by
                    simpa [upd, hf0] using hu
                  rcases Bool.or_eq_true_iff.mp hu' with hgt_b | heq_b
                  · have hgt : best_gain < it.gain := of_decide_eq_true hgt_b
                    rcases hall with hjlt | ⟨hjeq, _⟩
                    · exact Or.inl (Int64.lt_trans hjlt hgt)
                    · exact Or.inl (by rw [hjeq]; exact hgt)
                  · have ⟨heq_g, hlt_p⟩ := Bool.and_eq_true_iff.mp heq_b
                    have heq_gain : it.gain = best_gain := of_decide_eq_true heq_g
                    have hlt_gap : it.gap < best_cost := of_decide_eq_true hlt_p
                    rcases hall with hjlt | ⟨hjeq, hjle⟩
                    · exact Or.inl (by rw [heq_gain]; exact hjlt)
                    · exact Or.inr ⟨by rw [hjeq, heq_gain], Int64.le_trans (Int64.le_of_lt hlt_gap) hjle⟩
            · intro h; cases h
          | false =>
            simp only [bidx', bgain', bcost', found', hq, hu, Bool.and_false, Bool.false_eq_true, ↓reduceIte]
            have hf0 : found = true := by
              cases h : found with
              | true => rfl
              | false => simp [upd, h] at hu
            constructor
            · intro _
              obtain ⟨hbi, hsz, hnb, hqb, hbg, hbp, hall⟩ := hinv.1 hf0
              refine ⟨by omega, hsz, hnb, hqb, hbg, hbp, ?_⟩
              intro j hj hj' hjb hjq
              by_cases hji : j = i.toNat
              · subst hji; rw [hit_bang]
                have hng : ¬ (it.gain > best_gain) := fun h => by simp [upd, hf0, h] at hu
                have hle_g : it.gain ≤ best_gain := i64_le_of_not_gt hng
                by_cases heg : it.gain = best_gain
                · have hnp : ¬ (it.gap < best_cost) := fun h => by simp [upd, hf0, heg, h] at hu
                  exact Or.inr ⟨heg, i64_le_of_not_gt hnp⟩
                · exact Or.inl (Int64.lt_iff_le_and_ne.mpr ⟨hle_g, heg⟩)
              · exact hall j (by omega) hj' hjb hjq
            · intro h; rw [hf0] at h; cases h
      obtain ⟨bidx, bgain, bcost, bfound, i', hok, hend⟩ := ih bidx' bgain' bcost' found' (i + 1) (by omega) (by omega) hinv'
      exact ⟨bidx, bgain, bcost, bfound, i', by rw [hstep, hok], hend⟩

theorem pick_no_model_spec (items : Array Item) (base_idx : UInt32) (one_seg : Bool)
    (hcap : items.size ≤ MAX_ITEMS.toNat) :
    ∃ r : UInt32,
      pick_no_model items base_idx one_seg = .ok r ∧
      (r = base_idx ∨
        (r.toNat < items.size ∧ r ≠ base_idx ∧
          specQualifiesNoModel items[r.toNat]! one_seg false ∧
          ∀ j : Nat, j < items.size → j ≠ base_idx.toNat →
            specQualifiesNoModel items[j]! one_seg false →
            items[j]!.gain < items[r.toNat]!.gain ∨
            (items[j]!.gain = items[r.toNat]!.gain ∧ items[r.toNat]!.gap ≤ items[j]!.gap))) := by
  have hmax : MAX_ITEMS.toNat = 32 := rfl
  have hn_ok : raven_len_u32 items.size = .ok (UInt32.ofNat items.size) := u32_len_ok (by omega)
  let n := UInt32.ofNat items.size
  have hn_nat : n.toNat = items.size := u32_ofNat_toNat (by omega)
  by_cases hguard : (decide (n = (0 : UInt32)) || decide (n > (32 : UInt32))) || decide (base_idx ≥ n)
  · refine ⟨base_idx, ?_, Or.inl rfl⟩
    unfold pick_no_model
    simp only [bind, Except.bind, hn_ok, show UInt32.ofNat items.size = n from rfl, hguard, ↓reduceIte, pure, Except.pure]
  · have h0_nat : (0 : UInt32).toNat = 0 := rfl
    have hinv0 : PickNMInv items base_idx one_seg 0 base_idx 0 0 false := by
      constructor
      · intro h; cases h
      · intro _; exact ⟨rfl, fun j hj => by rw [h0_nat] at hj; omega⟩
    obtain ⟨bidx, bgain, bcost, bfound, i', hloop, hend⟩ :=
      pick_nm_loop_spec items base_idx one_seg n hn_nat hcap n.toNat base_idx 0 0 false 0 (by simp) (by simp) hinv0
    refine ⟨bidx, ?_, ?_⟩
    · unfold pick_no_model
      simp only [bind, Except.bind, hn_ok, show UInt32.ofNat items.size = n from rfl, hguard, Bool.false_eq_true, ↓reduceIte, hloop, pure, Except.pure]
    · cases hf : bfound with
      | false => exact Or.inl (hend.2 hf).1
      | true =>
        obtain ⟨_, hsz, hnb, hq, hbg, hbp, hall⟩ := hend.1 hf
        refine Or.inr ⟨hsz, hnb, hq, ?_⟩
        intro j hj hjb hjq
        have := hall j (by omega) hj hjb hjq
        rwa [hbg, hbp] at this

theorem pick_no_model_ok (items : Array Item) (base_idx : UInt32) (one_seg : Bool)
    (hcap : items.size ≤ MAX_ITEMS.toNat) :
    pick_no_model_no_fault items base_idx one_seg := by
  obtain ⟨r, hr, _⟩ := pick_no_model_spec items base_idx one_seg hcap
  unfold pick_no_model_no_fault; rw [hr]; rfl

theorem pick_no_model_ok_witness :
    ∃ (items : Array Item) (_ : UInt32) (_ : Bool), ∃ (_ : items.size ≤ MAX_ITEMS.toNat), True :=
  ⟨#[], 0, false, by decide, trivial⟩

-- ============================================================================
-- 4. boost_weight, decay_weight, and weight dynamics (§11)
-- ============================================================================

theorem boost_weight_spec (w : UInt32) :
    ∃ r : UInt32,
      boost_weight w = .ok r ∧
      1 ≤ r.toNat ∧ r.toNat ≤ MAX_WEIGHT.toNat ∧
      r.toNat = min MAX_WEIGHT.toNat (w.toNat + WEIGHT_STEP.toNat) := by
  have h16 : (16 : UInt32).toNat = 16 := rfl
  have h4 : (4 : UInt32).toNat = 4 := rfl
  have hmw : MAX_WEIGHT.toNat = 16 := rfl
  have hws : WEIGHT_STEP.toNat = 4 := rfl
  by_cases hge : w ≥ (16 : UInt32)
  · have hge_n : w.toNat ≥ 16 := UInt32.le_iff_toNat_le.mp hge
    refine ⟨16, ?_, by omega, by omega, by omega⟩
    unfold boost_weight; simp [hge, pure, Except.pure]
  · have hlt_n : w.toNat < 16 := by
      have : ¬ (16 ≤ w.toNat) := fun h => hge (UInt32.le_iff_toNat_le.mpr h); omega
    have hadd : w.toNat + (4 : UInt32).toNat < 4294967296 := by omega
    have hnw : (w + 4).toNat = w.toNat + 4 := u32_add_toNat hadd
    by_cases hgt : (w + 4) > (16 : UInt32)
    · have hgt_n : (w + 4).toNat > 16 := UInt32.lt_iff_toNat_lt.mp hgt
      refine ⟨16, ?_, by omega, by omega, by omega⟩
      unfold boost_weight; simp [hge, u32_add_ok hadd, hgt, bind, Except.bind, pure, Except.pure]
    · have hle_n : (w + 4).toNat ≤ 16 := by
        have : ¬ (16 < (w + 4).toNat) := fun h => hgt (UInt32.lt_iff_toNat_lt.mpr h); omega
      refine ⟨w + 4, ?_, by omega, by omega, by omega⟩
      unfold boost_weight; simp [hge, u32_add_ok hadd, hgt, bind, Except.bind, pure, Except.pure]

theorem boost_weight_ok (w : UInt32) : boost_weight_no_fault w := by
  obtain ⟨r, hr, _⟩ := boost_weight_spec w
  unfold boost_weight_no_fault; rw [hr]; rfl

theorem decay_weight_spec (w : UInt32) :
    ∃ r : UInt32,
      decay_weight w = .ok r ∧
      r.toNat ≤ MAX_WEIGHT.toNat ∧
      r.toNat = (min w.toNat MAX_WEIGHT.toNat) / 2 := by
  have h16 : (16 : UInt32).toNat = 16 := rfl
  have hmw : MAX_WEIGHT.toNat = 16 := rfl
  by_cases hgt : w > (16 : UInt32)
  · have hgt_n : w.toNat > 16 := UInt32.lt_iff_toNat_lt.mp hgt
    have hshr : (raven_shr_raw_u32 16 1).toNat = 16 / 2 := by simpa using shr_raw_u32_toNat 16 1
    refine ⟨raven_shr_raw_u32 16 1, ?_, ?_, ?_⟩
    · unfold decay_weight; simp [hgt, pure, Except.pure]
    · rw [hshr]; omega
    · rw [hshr]; omega
  · have hle_n : w.toNat ≤ 16 := by
      have : ¬ (16 < w.toNat) := fun h => hgt (UInt32.lt_iff_toNat_lt.mpr h); omega
    have hshr : (raven_shr_raw_u32 w 1).toNat = w.toNat / 2 := by simpa using shr_raw_u32_toNat w 1
    refine ⟨raven_shr_raw_u32 w 1, ?_, ?_, ?_⟩
    · unfold decay_weight; simp [hgt, pure, Except.pure]
    · rw [hshr]; omega
    · rw [hshr]; omega

theorem decay_weight_ok (w : UInt32) : decay_weight_no_fault w := by
  obtain ⟨r, hr, _⟩ := decay_weight_spec w
  unfold decay_weight_no_fault; rw [hr]; rfl

/-- After one choice, an unrecorded word leads (weight 4 > 0). -/
theorem one_choice_leads :
    ∃ w1 : UInt32, boost_weight 0 = .ok w1 ∧ w1.toNat > 0 := by
  obtain ⟨w1, hw1, _, _, hval⟩ := boost_weight_spec 0
  exact ⟨w1, hw1, by simp [MAX_WEIGHT, WEIGHT_STEP] at hval; omega⟩

/-- One opposite choice passes one earlier choice (4 > 2). -/
theorem one_opposite_passes_one :
    ∃ a1 b1 a2 : UInt32,
      boost_weight 0 = .ok a1 ∧
      boost_weight 0 = .ok b1 ∧
      decay_weight a1 = .ok a2 ∧
      b1.toNat > a2.toNat := by
  obtain ⟨a1, ha1, _, _, ha1v⟩ := boost_weight_spec 0
  obtain ⟨a2, ha2, _, ha2v⟩ := decay_weight_spec a1
  have : a1.toNat = 4 := by simp [MAX_WEIGHT, WEIGHT_STEP] at ha1v; omega
  have : a2.toNat = 2 := by simp [MAX_WEIGHT] at ha2v; omega
  exact ⟨a1, a1, a2, ha1, ha1, ha2, by omega⟩

/-- Two opposite choices pass any earlier weight (8 > w/4 ≤ 4). -/
theorem two_opposite_passes_any (w : UInt32) :
    ∃ b1 b2 a1 a2 : UInt32,
      boost_weight 0 = .ok b1 ∧
      boost_weight b1 = .ok b2 ∧
      decay_weight w = .ok a1 ∧
      decay_weight a1 = .ok a2 ∧
      b2.toNat > a2.toNat := by
  obtain ⟨b1, hb1, _, _, hb1v⟩ := boost_weight_spec 0
  obtain ⟨b2, hb2, _, _, hb2v⟩ := boost_weight_spec b1
  obtain ⟨a1, ha1, _, ha1v⟩ := decay_weight_spec w
  obtain ⟨a2, ha2, _, ha2v⟩ := decay_weight_spec a1
  have hb1n : b1.toNat = 4 := by simp [MAX_WEIGHT, WEIGHT_STEP] at hb1v; omega
  have hb2n : b2.toNat = 8 := by simp [MAX_WEIGHT, WEIGHT_STEP] at hb2v; omega
  have ha1n : a1.toNat ≤ 8 := by simp [MAX_WEIGHT] at ha1v; omega
  have ha2n : a2.toNat ≤ 4 := by simp [MAX_WEIGHT] at ha2v; omega
  exact ⟨b1, b2, a1, a2, hb1, hb2, ha1, ha2, by omega⟩

/-- Weight >= 12 survives one wrong choice (w/2 >= 6 > 4). -/
theorem weight_12_survives_one_wrong (w : UInt32) (hw : 12 ≤ w.toNat) :
    ∃ a1 b1 : UInt32,
      decay_weight w = .ok a1 ∧
      boost_weight 0 = .ok b1 ∧
      a1.toNat > b1.toNat := by
  obtain ⟨a1, ha1, _, ha1v⟩ := decay_weight_spec w
  obtain ⟨b1, hb1, _, _, hb1v⟩ := boost_weight_spec 0
  have ha1n : a1.toNat ≥ 6 := by simp [MAX_WEIGHT] at ha1v; omega
  have hb1n : b1.toNat = 4 := by simp [MAX_WEIGHT, WEIGHT_STEP] at hb1v; omega
  exact ⟨a1, b1, ha1, hb1, by omega⟩

-- ============================================================================
-- 5. advance_clock, clock_stamp, pack_meta, unpack_weight, unpack_stamp
-- ============================================================================

theorem advance_clock_spec (clock : UInt32) :
    ∃ r : UInt32,
      advance_clock clock = .ok r ∧
      r.toNat ≤ MAX_CLOCK.toNat ∧
      r.toNat = min MAX_CLOCK.toNat (clock.toNat + 1) := by
  have hmc : MAX_CLOCK.toNat = 268435455 := rfl
  have h268 : (268435455 : UInt32).toNat = 268435455 := rfl
  by_cases hge : clock ≥ (268435455 : UInt32)
  · have hge_n : clock.toNat ≥ 268435455 := UInt32.le_iff_toNat_le.mp hge
    refine ⟨268435455, ?_, by omega, by omega⟩
    unfold advance_clock; simp [hge, pure, Except.pure]
  · have hlt_n : clock.toNat < 268435455 := by
      have : ¬ (268435455 ≤ clock.toNat) := fun h => hge (UInt32.le_iff_toNat_le.mpr h); omega
    have hadd : clock.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have hcl : (clock + 1).toNat = clock.toNat + 1 := by rw [u32_add_toNat hadd]; rfl
    refine ⟨clock + 1, ?_, by omega, by omega⟩
    unfold advance_clock; simp [hge, u32_add_ok hadd]

theorem advance_clock_ok (clock : UInt32) : advance_clock_no_fault clock := by
  obtain ⟨r, hr, _⟩ := advance_clock_spec clock
  unfold advance_clock_no_fault; rw [hr]; rfl

theorem clock_stamp_spec (clock : UInt32) :
    ∃ r : UInt32,
      clock_stamp clock = .ok r ∧
      r.toNat < 16777216 ∧
      r.toNat = specClockStamp clock := by
  have hmc : MAX_CLOCK.toNat = 268435455 := rfl
  have h268 : (268435455 : UInt32).toNat = 268435455 := rfl
  by_cases hgt : clock > (268435455 : UInt32)
  · have hgt_n : clock.toNat > 268435455 := UInt32.lt_iff_toNat_lt.mp hgt
    have hshr : (raven_shr_raw_u32 268435455 4).toNat = 268435455 / 16 := by
      simpa using shr_raw_u32_toNat 268435455 4
    refine ⟨raven_shr_raw_u32 268435455 4, ?_, ?_, ?_⟩
    · unfold clock_stamp; simp [hgt, pure, Except.pure]
    · rw [hshr]; omega
    · unfold specClockStamp; rw [hshr]; omega
  · have hle_n : clock.toNat ≤ 268435455 := by
      have : ¬ (268435455 < clock.toNat) := fun h => hgt (UInt32.lt_iff_toNat_lt.mpr h); omega
    have hshr : (raven_shr_raw_u32 clock 4).toNat = clock.toNat / 16 := by
      simpa using shr_raw_u32_toNat clock 4
    refine ⟨raven_shr_raw_u32 clock 4, ?_, ?_, ?_⟩
    · unfold clock_stamp; simp [hgt, pure, Except.pure]
    · rw [hshr]; omega
    · unfold specClockStamp; rw [hshr]; omega

theorem clock_stamp_ok (clock : UInt32) : clock_stamp_no_fault clock := by
  obtain ⟨r, hr, _⟩ := clock_stamp_spec clock
  unfold clock_stamp_no_fault; rw [hr]; rfl

theorem pack_meta_spec (weight stamp : UInt32) :
    ∃ m : UInt32,
      pack_meta weight stamp = .ok m ∧
      m.toNat = (min weight.toNat MAX_WEIGHT.toNat) * 16777216 + (min stamp.toNat MAX_STAMP.toNat) := by
  have hmw : MAX_WEIGHT.toNat = 16 := rfl
  have hms : MAX_STAMP.toNat = 16777215 := rfl
  have h16 : (16 : UInt32).toNat = 16 := rfl
  have h16m : (16777215 : UInt32).toNat = 16777215 := rfl
  let wc : UInt32 := if weight > (16 : UInt32) then 16 else weight
  let sc : UInt32 := if stamp > (16777215 : UInt32) then 16777215 else stamp
  have hwc : wc.toNat = min weight.toNat 16 := by
    by_cases h : weight > (16 : UInt32)
    · have := UInt32.lt_iff_toNat_lt.mp h; simp [wc, h, h16]; omega
    · have : weight.toNat ≤ 16 := by
        have h' : ¬ (16 < weight.toNat) := fun hlt => h (UInt32.lt_iff_toNat_lt.mpr hlt); omega
      simp [wc, h]; omega
  have hsc : sc.toNat = min stamp.toNat 16777215 := by
    by_cases h : stamp > (16777215 : UInt32)
    · have := UInt32.lt_iff_toNat_lt.mp h; simp [sc, h, h16m]; omega
    · have : stamp.toNat ≤ 16777215 := by
        have h' : ¬ (16777215 < stamp.toNat) := fun hlt => h (UInt32.lt_iff_toNat_lt.mpr hlt); omega
      simp [sc, h]; omega
  have hshl : (raven_shl_raw_u32 wc 24).toNat = wc.toNat * 16777216 := by
    have := shl_raw_u32_toNat wc 24 (by omega)
    simpa using this
  have hdisj : ((raven_shl_raw_u32 wc 24) ||| sc).toNat = wc.toNat * 16777216 + sc.toNat := by
    rw [UInt32.toNat_or, hshl]
    have hor : ∀ a b : Nat, b < 16777216 → (a * 16777216) ||| b = a * 16777216 + b := by
      intro a b hb
      apply Nat.eq_of_testBit_eq
      intro k
      rw [Nat.testBit_or]
      have h16_pow : (16777216 : Nat) = 2 ^ 24 := by decide
      rw [h16_pow]
      by_cases hk : k < 24
      · have hzero : (a * 2 ^ 24).testBit k = false := by
          rw [Nat.testBit_eq_decide_div_mod_eq]
          have hpow : 2 ^ 24 = 2 ^ k * 2 ^ (24 - k) := by rw [← Nat.pow_add]; congr 1; omega
          have heven : 2 ^ (24 - k) = 2 * 2 ^ (23 - k) := by
            have : 24 - k = (23 - k) + 1 := by omega
            rw [this, Nat.pow_succ, Nat.mul_comm]
          have hdiv : a * 2 ^ 24 / 2 ^ k = 2 * (a * 2 ^ (23 - k)) := by
            rw [hpow, ← Nat.mul_assoc, Nat.mul_comm a (2 ^ k), Nat.mul_assoc,
              Nat.mul_div_cancel_left _ (Nat.two_pow_pos k), heven, Nat.mul_left_comm]
          rw [hdiv]; simp
        have hsum : (a * 2 ^ 24 + b).testBit k = b.testBit k := by
          rw [Nat.testBit_eq_decide_div_mod_eq, Nat.testBit_eq_decide_div_mod_eq]
          have hpow : 2 ^ 24 = 2 ^ k * 2 ^ (24 - k) := by rw [← Nat.pow_add]; congr 1; omega
          have heven : 2 ^ (24 - k) = 2 * 2 ^ (23 - k) := by
            have : 24 - k = (23 - k) + 1 := by omega
            rw [this, Nat.pow_succ, Nat.mul_comm]
          have hdiv : (a * 2 ^ 24 + b) / 2 ^ k = 2 * (a * 2 ^ (23 - k)) + b / 2 ^ k := by
            rw [hpow, ← Nat.mul_assoc, Nat.mul_comm a (2 ^ k), Nat.mul_assoc,
              Nat.mul_add_div (Nat.two_pow_pos k), heven, Nat.mul_left_comm]
          rw [hdiv]; simp
        rw [hzero, hsum, Bool.false_or]
      · have hb24 : b < 2 ^ 24 := by omega
        have hbzero : b.testBit k = false :=
          Nat.testBit_lt_two_pow (Nat.lt_of_lt_of_le hb24 (Nat.pow_le_pow_right (by omega) (by omega)))
        have hsum : (a * 2 ^ 24 + b).testBit k = (a * 2 ^ 24).testBit k := by
          rw [Nat.testBit_eq_decide_div_mod_eq, Nat.testBit_eq_decide_div_mod_eq]
          have hpow : 2 ^ k = 2 ^ 24 * 2 ^ (k - 24) := by rw [← Nat.pow_add]; congr 1; omega
          have hdiv1 : (a * 2 ^ 24 + b) / 2 ^ k = a / 2 ^ (k - 24) := by
            rw [hpow, ← Nat.div_div_eq_div_mul, Nat.mul_comm a (2 ^ 24),
              Nat.mul_add_div (Nat.two_pow_pos 24), Nat.div_eq_of_lt hb24, Nat.add_zero]
          have hdiv2 : (a * 2 ^ 24) / 2 ^ k = a / 2 ^ (k - 24) := by
            rw [hpow, ← Nat.div_div_eq_div_mul, Nat.mul_div_cancel _ (Nat.two_pow_pos 24)]
          rw [hdiv1, hdiv2]
        rw [hbzero, hsum, Bool.or_false]
    exact hor wc.toNat sc.toNat (by omega)
  refine ⟨(raven_shl_raw_u32 wc 24) ||| sc, ?_, ?_⟩
  · unfold pack_meta
    by_cases hw : weight > (16 : UInt32) <;> by_cases hs : stamp > (16777215 : UInt32) <;>
      simp [wc, sc, hw, hs, pure, Except.pure]
  · rw [hdisj, hwc, hsc, hmw, hms]

theorem pack_meta_ok (weight stamp : UInt32) : pack_meta_no_fault weight stamp := by
  obtain ⟨m, hm, _⟩ := pack_meta_spec weight stamp
  unfold pack_meta_no_fault; rw [hm]; rfl

theorem unpack_weight_spec (u_meta : UInt32) :
    ∃ w : UInt32, unpack_weight u_meta = .ok w ∧ w.toNat = u_meta.toNat / 16777216 := by
  refine ⟨raven_shr_raw_u32 u_meta 24, rfl, ?_⟩
  simpa using shr_raw_u32_toNat u_meta 24

theorem unpack_weight_ok (u_meta : UInt32) : unpack_weight_no_fault u_meta := by
  unfold unpack_weight_no_fault; rfl

theorem unpack_stamp_spec (u_meta : UInt32) :
    ∃ s : UInt32, unpack_stamp u_meta = .ok s ∧ s.toNat = u_meta.toNat % 16777216 := by
  refine ⟨u_meta &&& 16777215, rfl, ?_⟩
  rw [UInt32.toNat_and]
  have h1 : (16777215 : UInt32).toNat = 2 ^ 24 - 1 := rfl
  rw [h1, Nat.and_two_pow_sub_one_eq_mod]

theorem unpack_stamp_ok (u_meta : UInt32) : unpack_stamp_no_fault u_meta := by
  unfold unpack_stamp_no_fault; rfl

/-- Exact roundtrip of packing and unpacking weight (<= 16) and 24-bit stamp (< 2^24). -/
theorem unpack_pack_meta (weight stamp : UInt32)
    (hw : weight.toNat ≤ MAX_WEIGHT.toNat) (hs : stamp.toNat ≤ MAX_STAMP.toNat) :
    ∃ m : UInt32,
      pack_meta weight stamp = .ok m ∧
      unpack_weight m = .ok weight ∧
      unpack_stamp m = .ok stamp := by
  obtain ⟨m, hm, hm_nat⟩ := pack_meta_spec weight stamp
  obtain ⟨uw, huw, huw_nat⟩ := unpack_weight_spec m
  obtain ⟨us, hus, hus_nat⟩ := unpack_stamp_spec m
  have hmw : MAX_WEIGHT.toNat = 16 := rfl
  have hms : MAX_STAMP.toNat = 16777215 := rfl
  have hm_eq : m.toNat = weight.toNat * 16777216 + stamp.toNat := by
    rw [hm_nat, Nat.min_eq_left hw, Nat.min_eq_left hs]
  have huw_eq : uw = weight := UInt32.toNat_inj.mp (by rw [huw_nat, hm_eq]; omega)
  have hus_eq : us = stamp := UInt32.toNat_inj.mp (by rw [hus_nat, hm_eq]; omega)
  exact ⟨m, hm, by rwa [huw_eq] at huw, by rwa [hus_eq] at hus⟩

-- ============================================================================
-- 6. aged_weight, evict_pick, next_count
-- ============================================================================

theorem aged_weight_spec (weight stamp now_clock : UInt32) :
    ∃ r : UInt32,
      aged_weight weight stamp now_clock = .ok r ∧
      r.toNat = specAgedWeight weight stamp now_clock := by
  have hmw : MAX_WEIGHT.toNat = 16 := rfl
  have hms : MAX_AGE_SHIFT.toNat = 5 := rfl
  have h16 : (16 : UInt32).toNat = 16 := rfl
  have h5 : (5 : UInt32).toNat = 5 := rfl
  obtain ⟨now_st, hnst, hnst_lt, hnst_val⟩ := clock_stamp_spec now_clock
  let wc : UInt32 := if weight > (16 : UInt32) then 16 else weight
  have hwc : wc.toNat = min weight.toNat 16 := by
    by_cases h : weight > (16 : UInt32)
    · have := UInt32.lt_iff_toNat_lt.mp h; simp [wc, h, h16]; omega
    · have : weight.toNat ≤ 16 := by
        have h' : ¬ (16 < weight.toNat) := fun hlt => h (UInt32.lt_iff_toNat_lt.mpr hlt); omega
      simp [wc, h]; omega
  let age_st : UInt32 := if stamp < now_st then now_st - stamp else 0
  have hage : age_st.toNat = if stamp.toNat < now_st.toNat then now_st.toNat - stamp.toNat else 0 := by
    by_cases h : stamp < now_st
    · have hlt := UInt32.lt_iff_toNat_lt.mp h
      simp [age_st, h, hlt, u32_sub_toNat (Nat.le_of_lt hlt)]
    · have hnlt : ¬ (stamp.toNat < now_st.toNat) := fun hlt => h (UInt32.lt_iff_toNat_lt.mpr hlt)
      simp [age_st, h, hnlt]
  let sh0 := raven_shr_raw_u32 age_st 8
  have hsh0 : sh0.toNat = age_st.toNat / 256 := by simpa using shr_raw_u32_toNat age_st 8
  let sh : UInt32 := if sh0 > (5 : UInt32) then 5 else sh0
  have hsh : sh.toNat = min (age_st.toNat / 256) 5 := by
    by_cases h : sh0 > (5 : UInt32)
    · have := UInt32.lt_iff_toNat_lt.mp h; simp [sh, h, h5]; omega
    · have : sh0.toNat ≤ 5 := by
        have h' : ¬ (5 < sh0.toNat) := fun hlt => h (UInt32.lt_iff_toNat_lt.mpr hlt); omega
      simp [sh, h]; omega
  have hsh_ok : raven_shr_u32 wc (sh.toNat : Int) = .ok (raven_shr_raw_u32 wc (sh.toNat : Int)) := by
    unfold raven_shr_u32
    have : (0 : Int) ≤ (sh.toNat : Int) ∧ (sh.toNat : Int) < 32 := by omega
    simp [this]
  refine ⟨raven_shr_raw_u32 wc (sh.toNat : Int), ?_, ?_⟩
  · unfold aged_weight
    have hstep1 : (do
        let mut w : UInt32 := weight
        if decide (w > (16 : UInt32)) then w := (16 : UInt32)
        let mut now_st_v : UInt32 ← clock_stamp now_clock
        let mut age_st_v : UInt32 := (0 : UInt32)
        if decide (stamp < now_st_v) then
          let t1 ← raven_sub_u32 now_st_v stamp
          age_st_v := t1
        let mut sh_v : UInt32 := raven_shr_raw_u32 age_st_v 8
        if decide (sh_v > (5 : UInt32)) then sh_v := (5 : UInt32)
        let t2 ← raven_shr_u32 w (sh_v.toNat : Int)
        return t2) = raven_shr_u32 wc (sh.toNat : Int) := by
      simp only [hnst, ebind_ok]
      by_cases hlt : stamp < now_st
      · have hle : stamp.toNat ≤ now_st.toNat := Nat.le_of_lt (UInt32.lt_iff_toNat_lt.mp hlt)
        simp only [hlt, decide_true, ↓reduceIte, u32_sub_ok hle, ebind_ok]
        have hage_eq : age_st = now_st - stamp := by simp [age_st, hlt]
        rw [← hage_eq]
        by_cases hw : weight > (16 : UInt32) <;> by_cases hs : raven_shr_raw_u32 age_st 8 > (5 : UInt32) <;>
          simp [wc, sh, sh0, hw, hs]
      · simp only [hlt, decide_false, Bool.false_eq_true, ↓reduceIte]
        have hage_eq : age_st = (0 : UInt32) := by simp [age_st, hlt]
        rw [← hage_eq]
        by_cases hw : weight > (16 : UInt32) <;> by_cases hs : raven_shr_raw_u32 age_st 8 > (5 : UInt32) <;>
          simp [wc, sh, sh0, hw, hs]
    rw [hstep1, hsh_ok]
  · rw [shr_raw_u32_toNat]
    unfold specAgedWeight
    rw [hwc, hsh, hage, hnst_val, hmw, hms]

theorem aged_weight_ok (weight stamp now_clock : UInt32) :
    aged_weight_no_fault weight stamp now_clock := by
  obtain ⟨r, hr, _⟩ := aged_weight_spec weight stamp now_clock
  unfold aged_weight_no_fault; rw [hr]; rfl

theorem specAgedWeight_monotone (weight stamp clock1 clock2 : UInt32) (h : clock1.toNat ≤ clock2.toNat) :
    specAgedWeight weight stamp clock2 ≤ specAgedWeight weight stamp clock1 := by
  unfold specAgedWeight specClockStamp
  have hst : min clock1.toNat MAX_CLOCK.toNat / 16 ≤ min clock2.toNat MAX_CLOCK.toNat / 16 :=
    Nat.div_le_div_right (by omega)
  have hage : (if stamp.toNat < min clock1.toNat MAX_CLOCK.toNat / 16
               then min clock1.toNat MAX_CLOCK.toNat / 16 - stamp.toNat else 0) ≤
              (if stamp.toNat < min clock2.toNat MAX_CLOCK.toNat / 16
               then min clock2.toNat MAX_CLOCK.toNat / 16 - stamp.toNat else 0) := by
    split <;> split <;> omega
  have hdiv : (if stamp.toNat < min clock1.toNat MAX_CLOCK.toNat / 16
               then min clock1.toNat MAX_CLOCK.toNat / 16 - stamp.toNat else 0) / 256 ≤
              (if stamp.toNat < min clock2.toNat MAX_CLOCK.toNat / 16
               then min clock2.toNat MAX_CLOCK.toNat / 16 - stamp.toNat else 0) / 256 :=
    Nat.div_le_div_right hage
  have hsh : min ((if stamp.toNat < min clock1.toNat MAX_CLOCK.toNat / 16
                   then min clock1.toNat MAX_CLOCK.toNat / 16 - stamp.toNat else 0) / 256) MAX_AGE_SHIFT.toNat ≤
             min ((if stamp.toNat < min clock2.toNat MAX_CLOCK.toNat / 16
                   then min clock2.toNat MAX_CLOCK.toNat / 16 - stamp.toNat else 0) / 256) MAX_AGE_SHIFT.toNat := by
    omega
  have hpow : 2 ^ min ((if stamp.toNat < min clock1.toNat MAX_CLOCK.toNat / 16
                        then min clock1.toNat MAX_CLOCK.toNat / 16 - stamp.toNat else 0) / 256) MAX_AGE_SHIFT.toNat ≤
              2 ^ min ((if stamp.toNat < min clock2.toNat MAX_CLOCK.toNat / 16
                        then min clock2.toNat MAX_CLOCK.toNat / 16 - stamp.toNat else 0) / 256) MAX_AGE_SHIFT.toNat :=
    Nat.pow_le_pow_right (by omega) hsh
  exact Nat.div_le_div_left hpow (Nat.two_pow_pos _)

/-- Aged weight never grows as the clock advances. -/
theorem aged_weight_monotone (weight stamp clock1 clock2 : UInt32) (h : clock1.toNat ≤ clock2.toNat) :
    ∃ r1 r2 : UInt32,
      aged_weight weight stamp clock1 = .ok r1 ∧
      aged_weight weight stamp clock2 = .ok r2 ∧
      r2.toNat ≤ r1.toNat := by
  obtain ⟨r1, h1, v1⟩ := aged_weight_spec weight stamp clock1
  obtain ⟨r2, h2, v2⟩ := aged_weight_spec weight stamp clock2
  exact ⟨r1, r2, h1, h2, by rw [v1, v2]; exact specAgedWeight_monotone weight stamp clock1 clock2 h⟩

-- ============================================================================
-- 7. evict_pick
-- ============================================================================

private def entryAW (metas : Array UInt32) (j : Nat) (now_clock : UInt32) : Nat :=
  specAgedWeight (raven_shr_raw_u32 metas[j]! 24) (metas[j]! &&& 16777215) now_clock

private def entrySt (metas : Array UInt32) (j : Nat) : Nat :=
  metas[j]!.toNat % 16777216

private def EvictInv (fps : Array UInt64) (metas : Array UInt32) (now_clock : UInt32)
    (limit best_idx best_aw best_st : UInt32) (best_fp : UInt64) : Prop :=
  best_idx.toNat < limit.toNat ∧
  best_idx.toNat < fps.size ∧
  best_idx.toNat < metas.size ∧
  best_aw.toNat = entryAW metas best_idx.toNat now_clock ∧
  best_st.toNat = entrySt metas best_idx.toNat ∧
  best_fp = fps[best_idx.toNat]! ∧
  ∀ j : Nat, j < limit.toNat → j < fps.size → j < metas.size →
    specEvictLe best_aw.toNat best_st.toNat best_fp (entryAW metas j now_clock) (entrySt metas j) fps[j]!

private theorem evict_le_trans {a1 s1 a2 s2 a3 s3 : Nat} {f1 f2 f3 : UInt64}
    (h12 : specEvictLe a1 s1 f1 a2 s2 f2) (h23 : specEvictLe a2 s2 f2 a3 s3 f3) :
    specEvictLe a1 s1 f1 a3 s3 f3 := by
  unfold specEvictLe at *
  rcases h12 with h | ⟨ha, hs | ⟨hs', hf⟩⟩
  · rcases h23 with h' | ⟨ha', _⟩
    · exact Or.inl (Nat.lt_trans h h')
    · exact Or.inl (by omega)
  · rcases h23 with h' | ⟨ha', hs2 | ⟨hs2', hf2⟩⟩
    · exact Or.inl (by omega)
    · exact Or.inr ⟨by omega, Or.inl (by omega)⟩
    · exact Or.inr ⟨by omega, Or.inl (by omega)⟩
  · rcases h23 with h' | ⟨ha', hs2 | ⟨hs2', hf2⟩⟩
    · exact Or.inl (by omega)
    · exact Or.inr ⟨by omega, Or.inl (by omega)⟩
    · exact Or.inr ⟨by omega, Or.inr ⟨by omega, Nat.le_trans hf hf2⟩⟩

private theorem evict_loop_done (fps : Array UInt64) (metas : Array UInt32) (count now_clock : UInt32)
    (best_idx best_aw best_st : UInt32) (best_fp : UInt64) (i : UInt32)
    (hge : ¬ (i < count)) :
    evict_pick__loop0 fps metas count now_clock best_idx best_aw best_st best_fp i =
      .ok (none, best_idx, best_aw, best_st, best_fp, i) := by
  rw [evict_pick__loop0]; simp [hge, pure, Except.pure]

private theorem evict_loop_spec (fps : Array UInt64) (metas : Array UInt32) (count now_clock : UInt32)
    (hcf : count.toNat ≤ fps.size) (hcm : count.toNat ≤ metas.size) (hcap : count.toNat ≤ MAX_ENTRIES.toNat) :
    ∀ rem : Nat, ∀ best_idx best_aw best_st : UInt32, ∀ best_fp : UInt64, ∀ i : UInt32,
      rem = count.toNat - i.toNat →
      i.toNat ≤ count.toNat →
      EvictInv fps metas now_clock i best_idx best_aw best_st best_fp →
      ∃ bidx baw bst : UInt32, ∃ bfp : UInt64, ∃ i' : UInt32,
        evict_pick__loop0 fps metas count now_clock best_idx best_aw best_st best_fp i =
          .ok (none, bidx, baw, bst, bfp, i') ∧
        EvictInv fps metas now_clock count bidx baw bst bfp := by
  intro rem
  induction rem with
  | zero =>
    intro best_idx best_aw best_st best_fp i hrem hle hinv
    have heq : i = count := UInt32.toNat_inj.mp (by omega)
    subst heq
    exact ⟨best_idx, best_aw, best_st, best_fp, i,
      evict_loop_done fps metas i now_clock best_idx best_aw best_st best_fp i (UInt32.lt_irrefl i),
      hinv⟩
  | succ rem ih =>
    intro best_idx best_aw best_st best_fp i hrem hle hinv
    have hilt : i.toNat < count.toNat := by omega
    have hi : i < count := UInt32.lt_iff_toNat_lt.mpr hilt
    have hif : i.toNat < fps.size := by omega
    have him : i.toNat < metas.size := by omega
    have hme : MAX_ENTRIES.toNat = 2048 := rfl
    have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
    have hnonneg : ¬ ((count.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((count.toNat : Int) - ((i + 1).toNat : Int) < (count.toNat : Int) - (i.toNat : Int)) := by
      rw [h_i1]; omega
    let m := metas[i.toNat]
    let fp := fps[i.toNat]
    have hm_bang : metas[i.toNat]! = m := getElem!_pos metas i.toNat him
    have hfp_bang : fps[i.toNat]! = fp := getElem!_pos fps i.toNat hif
    obtain ⟨st, hst_ok, hst_nat⟩ := unpack_stamp_spec m
    obtain ⟨w, hw_ok, _⟩ := unpack_weight_spec m
    have hw_def : w = raven_shr_raw_u32 m 24 := by
      unfold unpack_weight at hw_ok; exact Except.ok.inj hw_ok.symm
    have hst_def : st = m &&& 16777215 := by
      unfold unpack_stamp at hst_ok; exact Except.ok.inj hst_ok.symm
    obtain ⟨aw, haw_ok, haw_nat⟩ := aged_weight_spec w st now_clock
    have haw_e : aw.toNat = entryAW metas i.toNat now_clock := by
      rw [haw_nat, hw_def, hst_def]; unfold entryAW; rw [hm_bang]
    have hst_e : st.toNat = entrySt metas i.toNat := by
      rw [hst_nat]; unfold entrySt; rw [hm_bang]
    let better : Bool :=
      if aw < best_aw then true
      else if aw = best_aw then
        if st < best_st then true
        else if st = best_st && fp < best_fp then true else false
      else false
    let bidx' := if better then i else best_idx
    let baw' := if better then aw else best_aw
    let bst' := if better then st else best_st
    let bfp' := if better then fp else best_fp
    have hbody : evict_pick__loop0_body fps metas count now_clock best_idx best_aw best_st best_fp i =
        .ok (0, none, bidx', baw', bst', bfp', i + 1) := by
      unfold evict_pick__loop0_body
      dsimp only
      simp only [aget_ok_val metas i.toNat him, aget_ok_val fps i.toNat hif,
        show metas[i.toNat] = m from rfl, show fps[i.toNat] = fp from rfl,
        hst_ok, hw_ok, haw_ok, ebind_ok, u32_add_ok h_iadd]
      by_cases h1 : aw < best_aw
      · simp [better, bidx', baw', bst', bfp', h1, pure, Except.pure]
      · by_cases h2 : aw = best_aw
        · by_cases h3 : st < best_st
          · simp [better, bidx', baw', bst', bfp', h2, h3, pure, Except.pure]
          · by_cases h4 : st = best_st ∧ fp < best_fp
            · simp [better, bidx', baw', bst', bfp', h2, h4.1, h4.2, pure, Except.pure]
            · have h4b : (decide (st = best_st) && decide (fp < best_fp)) = false := by
                cases hc : (decide (st = best_st) && decide (fp < best_fp))
                · rfl
                · exfalso
                  have ⟨ha, hb⟩ := Bool.and_eq_true_iff.mp hc
                  exact h4 ⟨of_decide_eq_true ha, of_decide_eq_true hb⟩
              simp [better, bidx', baw', bst', bfp', h2, h3, h4b, pure, Except.pure]
        · simp [better, bidx', baw', bst', bfp', h1, h2, pure, Except.pure]
    have hdec : evict_pick__loop0_m fps metas count now_clock bidx' baw' bst' bfp' (i + 1) <
                evict_pick__loop0_m fps metas count now_clock best_idx best_aw best_st best_fp i := by
      unfold evict_pick__loop0_m evict_pick__loop0_measure; simp only [pure, Except.pure]; rw [h_i1]; omega
    have hstep : evict_pick__loop0 fps metas count now_clock best_idx best_aw best_st best_fp i =
        evict_pick__loop0 fps metas count now_clock bidx' baw' bst' bfp' (i + 1) := by
      rw [evict_pick__loop0]
      simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        evict_pick__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
        hstrict, hdec, ↓reduceDIte]
    have hinv' : EvictInv fps metas now_clock (i + 1) bidx' baw' bst' bfp' := by
      cases hb : better with
      | true =>
        have hlt_old : specEvictLe aw.toNat st.toNat fp best_aw.toNat best_st.toNat best_fp := by
          unfold specEvictLe
          by_cases h1 : aw < best_aw
          · exact Or.inl (UInt32.lt_iff_toNat_lt.mp h1)
          · by_cases h2 : aw = best_aw
            · rw [h2]
              by_cases h3 : st < best_st
              · exact Or.inr ⟨rfl, Or.inl (UInt32.lt_iff_toNat_lt.mp h3)⟩
              · by_cases h4 : st = best_st ∧ fp < best_fp
                · exact Or.inr ⟨rfl, Or.inr ⟨congrArg UInt32.toNat h4.1, Nat.le_of_lt (UInt64.lt_iff_toNat_lt.mp h4.2)⟩⟩
                · exfalso
                  have h4b : (decide (st = best_st) && decide (fp < best_fp)) = false := by
                    cases hc : (decide (st = best_st) && decide (fp < best_fp))
                    · rfl
                    · exfalso
                      have ⟨ha, hb'⟩ := Bool.and_eq_true_iff.mp hc
                      exact h4 ⟨of_decide_eq_true ha, of_decide_eq_true hb'⟩
                  have : better = false := by unfold better; simp [h2, h3, h4b]
                  rw [this] at hb; cases hb
            · exfalso
              have : better = false := by unfold better; simp [h1, h2]
              rw [this] at hb; cases hb
        simp only [bidx', baw', bst', bfp', hb, ↓reduceIte]
        refine ⟨by omega, hif, him, haw_e, hst_e, hfp_bang.symm, ?_⟩
        intro j hj hjf hjm
        by_cases hji : j = i.toNat
        · subst hji; rw [haw_e, hst_e, hfp_bang]; exact Or.inr ⟨rfl, Or.inr ⟨rfl, Nat.le_refl _⟩⟩
        · exact evict_le_trans hlt_old (hinv.2.2.2.2.2.2 j (by omega) hjf hjm)
      | false =>
        have hle_new : specEvictLe best_aw.toNat best_st.toNat best_fp aw.toNat st.toNat fp := by
          unfold specEvictLe
          have h1 : ¬ (aw < best_aw) := fun h => by simp [better, h] at hb
          have h1n : best_aw.toNat ≤ aw.toNat := by
            have : ¬ (aw.toNat < best_aw.toNat) := fun h => h1 (UInt32.lt_iff_toNat_lt.mpr h); omega
          by_cases h2 : aw = best_aw
          · have h2n : best_aw.toNat = aw.toNat := congrArg UInt32.toNat h2.symm
            have h3 : ¬ (st < best_st) := fun h => by simp [better, h2, h] at hb
            have h3n : best_st.toNat ≤ st.toNat := by
              have : ¬ (st.toNat < best_st.toNat) := fun h => h3 (UInt32.lt_iff_toNat_lt.mpr h); omega
            by_cases h4 : st = best_st
            · have h4n : best_st.toNat = st.toNat := congrArg UInt32.toNat h4.symm
              have h5 : ¬ (fp < best_fp) := fun h => by simp [better, h2, h4, h] at hb
              have h5n : best_fp.toNat ≤ fp.toNat := by
                have : ¬ (fp.toNat < best_fp.toNat) := fun h => h5 (UInt64.lt_iff_toNat_lt.mpr h); omega
              exact Or.inr ⟨h2n, Or.inr ⟨h4n, h5n⟩⟩
            · have hne : best_st.toNat ≠ st.toNat := fun h => h4 (UInt32.toNat_inj.mp h.symm)
              exact Or.inr ⟨h2n, Or.inl (by omega)⟩
          · have hne : best_aw.toNat ≠ aw.toNat := fun h => h2 (UInt32.toNat_inj.mp h.symm)
            exact Or.inl (by omega)
        simp only [bidx', baw', bst', bfp', hb, Bool.false_eq_true, ↓reduceIte]
        obtain ⟨hbi, hszf, hszm, hba, hbs, hbf, hall⟩ := hinv
        refine ⟨by omega, hszf, hszm, hba, hbs, hbf, ?_⟩
        intro j hj hjf hjm
        by_cases hji : j = i.toNat
        · subst hji; rw [← haw_e, ← hst_e, hfp_bang]; exact hle_new
        · exact hall j (by omega) hjf hjm
    obtain ⟨bidx, baw, bst, bfp, i', hok, hend⟩ := ih bidx' baw' bst' bfp' (i + 1) (by omega) (by omega) hinv'
    exact ⟨bidx, baw, bst, bfp, i', by rw [hstep, hok], hend⟩

theorem evict_pick_spec (fps : Array UInt64) (metas : Array UInt32) (count now_clock : UInt32)
    (hpos : 0 < count.toNat) (hcf : count.toNat ≤ fps.size) (hcm : count.toNat ≤ metas.size)
    (hcap : count.toNat ≤ MAX_ENTRIES.toNat)
    (hflen : fps.size ≤ 4294967295) (hmlen : metas.size ≤ 4294967295) :
    ∃ r : UInt32,
      evict_pick fps metas count now_clock = .ok r ∧
      r.toNat < count.toNat ∧
      ∀ j : Nat, j < count.toNat →
        specEvictLe (entryAW metas r.toNat now_clock) (entrySt metas r.toNat) fps[r.toNat]!
                    (entryAW metas j now_clock) (entrySt metas j) fps[j]! := by
  have hf_ok := u32_len_ok hflen
  have hm_ok := u32_len_ok hmlen
  have hfn : (UInt32.ofNat fps.size).toNat = fps.size := u32_ofNat_toNat (by omega)
  have hmn : (UInt32.ofNat metas.size).toNat = metas.size := u32_ofNat_toNat (by omega)
  have h0f : 0 < fps.size := by omega
  have h0m : 0 < metas.size := by omega
  let m0 := metas[0]
  let fp0 := fps[0]
  have hm0_bang : metas[0]! = m0 := getElem!_pos metas 0 h0m
  have hfp0_bang : fps[0]! = fp0 := getElem!_pos fps 0 h0f
  obtain ⟨st0, hst0_ok, hst0_nat⟩ := unpack_stamp_spec m0
  obtain ⟨w0, hw0_ok, _⟩ := unpack_weight_spec m0
  have hw0_def : w0 = raven_shr_raw_u32 m0 24 := by
    unfold unpack_weight at hw0_ok; exact Except.ok.inj hw0_ok.symm
  have hst0_def : st0 = m0 &&& 16777215 := by
    unfold unpack_stamp at hst0_ok; exact Except.ok.inj hst0_ok.symm
  obtain ⟨aw0, haw0_ok, haw0_nat⟩ := aged_weight_spec w0 st0 now_clock
  have haw0_e : aw0.toNat = entryAW metas 0 now_clock := by
    rw [haw0_nat, hw0_def, hst0_def]; unfold entryAW; rw [hm0_bang]
  have hst0_e : st0.toNat = entrySt metas 0 := by
    rw [hst0_nat]; unfold entrySt; rw [hm0_bang]
  have h0_nat : (0 : UInt32).toNat = 0 := rfl
  have h1_nat : (1 : UInt32).toNat = 1 := rfl
  have hinv1 : EvictInv fps metas now_clock 1 0 aw0 st0 fp0 := by
    refine ⟨by decide, h0f, h0m, haw0_e, hst0_e, hfp0_bang.symm, ?_⟩
    intro j hj _ _
    have hj0 : j = 0 := by rw [h1_nat] at hj; omega
    subst hj0; rw [haw0_e, hst0_e, hfp0_bang]; exact Or.inr ⟨rfl, Or.inr ⟨rfl, Nat.le_refl _⟩⟩
  obtain ⟨bidx, baw, bst, bfp, i', hloop, hend⟩ :=
    evict_loop_spec fps metas count now_clock hcf hcm hcap (count.toNat - 1) 0 aw0 st0 fp0 1 rfl (by rw [h1_nat]; omega) hinv1
  have hnz : ¬ (count = (0 : UInt32)) := fun h => by
    have := congrArg UInt32.toNat h; rw [h0_nat] at this; omega
  have hngf : ¬ (count > UInt32.ofNat fps.size) := fun h => by
    have := UInt32.lt_iff_toNat_lt.mp h; rw [hfn] at this; omega
  have hngm : ¬ (count > UInt32.ofNat metas.size) := fun h => by
    have := UInt32.lt_iff_toNat_lt.mp h; rw [hmn] at this; omega
  refine ⟨bidx, ?_, hend.1, ?_⟩
  · unfold evict_pick
    simp only [hnz, decide_false, hf_ok, hm_ok, hngf, hngm, Bool.false_eq_true, ↓reduceIte,
      bind, Except.bind, pure, Except.pure, h0_nat,
      aget_ok_val metas 0 h0m, aget_ok_val fps 0 h0f,
      show metas[0] = m0 from rfl, show fps[0] = fp0 from rfl,
      hw0_ok, hst0_ok, haw0_ok, hloop]
  · intro j hj
    have := hend.2.2.2.2.2.2 j hj (by omega) (by omega)
    rwa [hend.2.2.2.1, hend.2.2.2.2.1, hend.2.2.2.2.2.1] at this

theorem evict_pick_ok (fps : Array UInt64) (metas : Array UInt32) (count now_clock : UInt32)
    (hcap : count.toNat ≤ MAX_ENTRIES.toNat)
    (hflen : fps.size ≤ 4294967295) (hmlen : metas.size ≤ 4294967295) :
    evict_pick_no_fault fps metas count now_clock := by
  have hf_ok := u32_len_ok hflen
  have hm_ok := u32_len_ok hmlen
  have hfn : (UInt32.ofNat fps.size).toNat = fps.size := u32_ofNat_toNat (by omega)
  have hmn : (UInt32.ofNat metas.size).toNat = metas.size := u32_ofNat_toNat (by omega)
  by_cases hbad : count.toNat = 0 ∨ count.toNat > fps.size ∨ count.toNat > metas.size
  · have hret0 : evict_pick fps metas count now_clock = .ok 0 := by
      unfold evict_pick
      rcases hbad with h0 | hf | hm
      · have hc0 : count = (0 : UInt32) := UInt32.toNat_inj.mp h0
        simp [hc0, bind, Except.bind, pure, Except.pure]
      · by_cases hc0 : count = (0 : UInt32)
        · simp [hc0, bind, Except.bind, pure, Except.pure]
        · have hgtf : count > UInt32.ofNat fps.size := UInt32.lt_iff_toNat_lt.mpr (by omega)
          simp [hc0, hf_ok, hgtf, bind, Except.bind, pure, Except.pure]
      · by_cases hc0 : count = (0 : UInt32)
        · simp [hc0, bind, Except.bind, pure, Except.pure]
        · by_cases hgtf : count > UInt32.ofNat fps.size
          · simp [hc0, hf_ok, hgtf, bind, Except.bind, pure, Except.pure]
          · have hgtm : count > UInt32.ofNat metas.size := UInt32.lt_iff_toNat_lt.mpr (by omega)
            simp [hc0, hf_ok, hgtf, hm_ok, hgtm, bind, Except.bind, pure, Except.pure]
    unfold evict_pick_no_fault; rw [hret0]; rfl
  · obtain ⟨r, hr, _⟩ := evict_pick_spec fps metas count now_clock (by omega) (by omega) (by omega) hcap hflen hmlen
    unfold evict_pick_no_fault; rw [hr]; rfl

theorem evict_pick_ok_witness :
    ∃ (fps : Array UInt64) (metas : Array UInt32) (count : UInt32) (_ : UInt32),
      ∃ (_ : count.toNat ≤ MAX_ENTRIES.toNat) (_ : fps.size ≤ 4294967295) (_ : metas.size ≤ 4294967295), True :=
  ⟨#[1], #[67108864], 1, 0, by decide, by decide, by decide, trivial⟩

-- ============================================================================
-- 8. next_count
-- ============================================================================

theorem next_count_spec (count : UInt32) (existed : Bool) :
    ∃ r : UInt32,
      next_count count existed = .ok r ∧
      r.toNat ≤ MAX_ENTRIES.toNat ∧
      r.toNat = if existed || decide (count.toNat ≥ MAX_ENTRIES.toNat)
                then min count.toNat MAX_ENTRIES.toNat
                else count.toNat + 1 := by
  have hme : MAX_ENTRIES.toNat = 2048 := rfl
  have h2048 : (2048 : UInt32).toNat = 2048 := rfl
  by_cases hgt : count > (2048 : UInt32)
  · have hgt_n : count.toNat > 2048 := UInt32.lt_iff_toNat_lt.mp hgt
    refine ⟨2048, ?_, by omega, ?_⟩
    · unfold next_count; simp [hgt, pure, Except.pure]
    · cases existed <;> simp [hme, h2048, show 2048 ≤ count.toNat by omega] <;> omega
  · have hle_n : count.toNat ≤ 2048 := by
      have : ¬ (2048 < count.toNat) := fun h => hgt (UInt32.lt_iff_toNat_lt.mpr h); omega
    by_cases hdone : existed || decide (count ≥ (2048 : UInt32))
    · refine ⟨count, ?_, by omega, ?_⟩
      · unfold next_count; simp [hgt, hdone, pure, Except.pure]
      · cases existed with
        | true => simp [hme]; omega
        | false =>
          have hge : count ≥ (2048 : UInt32) := by simpa using hdone
          have hge_n : count.toNat ≥ 2048 := UInt32.le_iff_toNat_le.mp hge
          simp [hme, hge_n]; omega
    · have hex : existed = false := by cases existed <;> simp at hdone ⊢
      have hlt_n : count.toNat < 2048 := by
        have : ¬ (count ≥ (2048 : UInt32)) := by simpa [hex] using hdone
        have : ¬ (2048 ≤ count.toNat) := fun h => this (UInt32.le_iff_toNat_le.mpr h)
        omega
      have hadd : count.toNat + (1 : UInt32).toNat < 4294967296 := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      have hc1 : (count + 1).toNat = count.toNat + 1 := by rw [u32_add_toNat hadd]; rfl
      refine ⟨count + 1, ?_, by omega, ?_⟩
      · unfold next_count; simp [hgt, hdone, u32_add_ok hadd]
      · simp [hex, hme, show ¬ (2048 ≤ count.toNat) by omega, hc1]

theorem next_count_ok (count : UInt32) (existed : Bool) :
    next_count_no_fault count existed := by
  obtain ⟨r, hr, _⟩ := next_count_spec count existed
  unfold next_count_no_fault; rw [hr]; rfl

end Choice

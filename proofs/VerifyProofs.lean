import proofs.extracted.Verify

namespace Verify

-- ============================================================================
-- Helper lemmas for extracted primitives and bitmasks
-- ============================================================================

private theorem u8_eq {a b : UInt8} (h : a.toNat = b.toNat) : a = b :=
  UInt8.toNat_inj.mp h

private theorem u32_eq {a b : UInt32} (h : a.toNat = b.toNat) : a = b :=
  UInt32.toNat_inj.mp h

private theorem u64_eq {a b : UInt64} (h : a.toNat = b.toNat) : a = b :=
  UInt64.toNat_inj.mp h

private theorem u32_len_ok {n : Nat} (h : n ≤ 4294967295) :
    raven_len_u32 n = .ok (UInt32.ofNat n) := by
  unfold raven_len_u32; simp [h]

private theorem u32_ofNat_toNat {n : Nat} (h : n < 4294967296) :
    (UInt32.ofNat n).toNat = n := by
  simp [UInt32.toNat_ofNat', h]

private theorem u8_ofNat_toNat {n : Nat} (h : n < 256) :
    (UInt8.ofNat n).toNat = n := by
  simp [UInt8.toNat_ofNat', h]

private theorem u64_ofNat_toNat {n : Nat} (h : n < 18446744073709551616) :
    (UInt64.ofNat n).toNat = n := by
  simp [UInt64.toNat_ofNat', h]

private theorem u32_add_ok {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    raven_add_u32 a b = .ok (a + b) := by
  unfold raven_add_u32; simp [h]

private theorem u32_sub_ok {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    raven_sub_u32 a b = .ok (a - b) := by
  unfold raven_sub_u32; simp [h]

private theorem u32_mul_ok {a b : UInt32} (h : a.toNat * b.toNat < 4294967296) :
    raven_mul_u32 a b = .ok (a * b) := by
  unfold raven_mul_u32; simp [h]

private theorem u32_add_toNat {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    (a + b).toNat = a.toNat + b.toNat := by
  rw [UInt32.toNat_add]; exact Nat.mod_eq_of_lt h

private theorem u32_sub_toNat {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    (a - b).toNat = a.toNat - b.toNat :=
  UInt32.toNat_sub_of_le a b (UInt32.le_iff_toNat_le.mpr h)

private theorem u32_mul_toNat {a b : UInt32} (h : a.toNat * b.toNat < 4294967296) :
    (a * b).toNat = a.toNat * b.toNat := by
  rw [UInt32.toNat_mul]; exact Nat.mod_eq_of_lt h

private theorem u64_add_ok {a b : UInt64} (h : a.toNat + b.toNat < 18446744073709551616) :
    raven_add_u64 a b = .ok (a + b) ∧ (a + b).toNat = a.toNat + b.toNat := by
  constructor
  · unfold raven_add_u64; simp [h]
  · rw [UInt64.toNat_add]; exact Nat.mod_eq_of_lt h

private theorem u64_mul_ok {a b : UInt64} (h : a.toNat * b.toNat < 18446744073709551616) :
    raven_mul_u64 a b = .ok (a * b) ∧ (a * b).toNat = a.toNat * b.toNat := by
  constructor
  · unfold raven_mul_u64; simp [h]
  · rw [UInt64.toNat_mul]; exact Nat.mod_eq_of_lt h

private theorem ofint_u8_nat (n : Nat) (h : n < 256) :
    (raven_ofint_u8 (n : Int)).toNat = n := by
  unfold raven_ofint_u8
  have h1 : ((n : Int) % (256 : Int)) = (n : Int) := Int.emod_eq_of_lt (Int.natCast_nonneg n) (by omega)
  rw [h1, Int.toNat_natCast, u8_ofNat_toNat h]

private theorem ofint_u32_nat (n : Nat) (h : n < 4294967296) :
    (raven_ofint_u32 (n : Int)).toNat = n := by
  unfold raven_ofint_u32
  have h1 : ((n : Int) % (4294967296 : Int)) = (n : Int) := Int.emod_eq_of_lt (Int.natCast_nonneg n) (by omega)
  rw [h1, Int.toNat_natCast, u32_ofNat_toNat h]

private theorem ofint_u64_nat (n : Nat) (h : n < 18446744073709551616) :
    (raven_ofint_u64 (n : Int)).toNat = n := by
  unfold raven_ofint_u64
  have h1 : ((n : Int) % (18446744073709551616 : Int)) = (n : Int) := Int.emod_eq_of_lt (Int.natCast_nonneg n) (by omega)
  rw [h1, Int.toNat_natCast, u64_ofNat_toNat h]

private theorem aget_ok_val {α : Type} (v : Array α) (i : Nat) (h : i < v.size) :
    raven_aget v (i : Int) = .ok (v[i]'h) := by
  unfold raven_aget
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (v.size : Int) := by omega
  simp [hc]

private theorem vget_ok_val {α : Type} {n : Nat} (v : Vector α n) (i : Nat) (h : i < n) :
    raven_vget v (i : Int) = .ok (v[i]'h) := by
  unfold raven_vget
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (n : Int) := by omega
  simp [hc]

private theorem vset_ok_val {α : Type} {n : Nat} (v : Vector α n) (i : Nat) (x : α) (h : i < n) :
    raven_vset v (i : Int) x = .ok (v.set i x h) := by
  unfold raven_vset
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (n : Int) := by omega
  simp [hc]

private theorem shl_u64_one_ok (k : Nat) (hk : k < 64) :
    raven_shl_u64 (1 : UInt64) (k : Int) = .ok (UInt64.ofNat (2 ^ k)) ∧
    (UInt64.ofNat (2 ^ k)).toNat = 2 ^ k := by
  have hlt : 2 ^ k < 18446744073709551616 := Nat.pow_lt_pow_right (by omega) hk
  constructor
  · unfold raven_shl_u64 raven_shl_raw_u64 raven_ofint_u64
    have hc : (0 : Int) ≤ (k : Int) ∧ (k : Int) < 64 := by omega
    simp only [hc, and_self, ↓reduceIte, Except.ok.injEq]
    have h1 : ((1 : UInt64).toNat : Int) = 1 := rfl
    have h2 : (k : Int).toNat = k := Int.toNat_natCast k
    rw [h1, h2, Int.one_mul]
    have hcast : ((2 : Int) ^ k) = ((2 ^ k : Nat) : Int) := by simp
    have hlt_i : ((2 ^ k : Nat) : Int) < (18446744073709551616 : Int) := Int.ofNat_lt.mpr hlt
    have hmod : ((2 ^ k : Nat) : Int) % (18446744073709551616 : Int) = ((2 ^ k : Nat) : Int) :=
      Int.emod_eq_of_lt (Int.natCast_nonneg _) hlt_i
    rw [hcast, hmod, Int.toNat_natCast]
  · exact u64_ofNat_toNat hlt

private theorem shr_u64_ok (a : UInt64) (k : Nat) (hk : k < 64) :
    raven_shr_u64 a (k : Int) = .ok (UInt64.ofNat (a.toNat / 2 ^ k)) ∧
    (UInt64.ofNat (a.toNat / 2 ^ k)).toNat = a.toNat / 2 ^ k := by
  have halt : a.toNat < 18446744073709551616 := a.toNat_lt
  have hdiv : a.toNat / 2 ^ k < 18446744073709551616 := Nat.lt_of_le_of_lt (Nat.div_le_self _ _) halt
  constructor
  · unfold raven_shr_u64 raven_shr_raw_u64 raven_ofint_u64
    have hc : (0 : Int) ≤ (k : Int) ∧ (k : Int) < 64 := by omega
    simp only [hc, and_self, ↓reduceIte, Except.ok.injEq]
    have h2 : (k : Int).toNat = k := Int.toNat_natCast k
    rw [h2]
    have hcast : ((2 : Int) ^ k) = ((2 ^ k : Nat) : Int) := by simp
    have hlt_i : ((a.toNat / 2 ^ k : Nat) : Int) < (18446744073709551616 : Int) := Int.ofNat_lt.mpr hdiv
    rw [hcast, ← Int.natCast_ediv]
    have hmod : (((a.toNat / 2 ^ k : Nat) : Int) % (18446744073709551616 : Int)) = ((a.toNat / 2 ^ k : Nat) : Int) :=
      Int.emod_eq_of_lt (Int.natCast_nonneg _) hlt_i
    rw [hmod, Int.toNat_natCast]
  · exact u64_ofNat_toNat hdiv

private theorem u64_and_255_to_u8 (x : UInt64) :
    (raven_ofint_u8 ((x &&& (255 : UInt64)).toNat : Int)).toNat = x.toNat % 256 := by
  have h255 : (255 : UInt64).toNat = 2 ^ 8 - 1 := rfl
  have hand : (x &&& (255 : UInt64)).toNat = x.toNat % 256 := by
    rw [UInt64.toNat_and, h255, Nat.and_two_pow_sub_one_eq_mod]
  rw [hand, ofint_u8_nat _ (Nat.mod_lt _ (by decide))]

private theorem u32_eq_const_iff (r : UInt32) (k : Nat) (hk : k < 4294967296) :
    (r = UInt32.ofNat k) ↔ r.toNat = k := by
  constructor
  · intro h; subst h; exact u32_ofNat_toNat hk
  · intro h; exact u32_eq (by rw [h, u32_ofNat_toNat hk])

private theorem u8_eq_const_iff (r : UInt8) (k : Nat) (hk : k < 256) :
    (r = UInt8.ofNat k) ↔ r.toNat = k := by
  constructor
  · intro h; subst h; exact u8_ofNat_toNat hk
  · intro h; exact u8_eq (by rw [h, u8_ofNat_toNat hk])

private theorem u64_eq_const_iff (r : UInt64) (k : Nat) (hk : k < 18446744073709551616) :
    (r = UInt64.ofNat k) ↔ r.toNat = k := by
  constructor
  · intro h; subst h; exact u64_ofNat_toNat hk
  · intro h; exact u64_eq (by rw [h, u64_ofNat_toNat hk])

-- ============================================================================
-- Bitmask abstraction (`maskHas`) and relational mask steps (`MaskStep`)
-- ============================================================================

/-- Position `i` (in `0..=64`) is reachable in `m`. -/
def maskHas (m : Mask) (i : Nat) : Prop :=
  if i < 64 then m.lo.toNat.testBit i = true
  else if i = 64 then m.hi = true
  else False

private theorem maskHas_empty (i : Nat) : ¬ maskHas { lo := 0, hi := false } i := by
  unfold maskHas
  split
  · simp
  · split <;> simp

private theorem maskHas_init (i : Nat) : maskHas { lo := 1, hi := false } i ↔ i = 0 := by
  unfold maskHas
  split
  · have h1 : (1 : UInt64).toNat = 1 := rfl
    rw [h1]
    cases i with
    | zero => simp
    | succ k => simp [Nat.testBit_succ]
  · split <;> simp <;> omega

private theorem maskHas_or (a b : Mask) (i : Nat) :
    maskHas { lo := a.lo ||| b.lo, hi := a.hi || b.hi } i ↔ maskHas a i ∨ maskHas b i := by
  unfold maskHas
  split
  · simp [UInt64.toNat_or, Nat.testBit_or]
  · split <;> simp

private theorem maskHas_lo_zero (m : Mask) (h0 : m.lo = 0) (i : Nat) (hi : i < 64) :
    ¬ maskHas m i := by
  unfold maskHas; simp [hi, h0]

private theorem maskHas_lo_and_pow_iff (m : Mask) (i : Nat) (hi : i < 64) :
    ((m.lo &&& UInt64.ofNat (2 ^ i)) ≠ (0 : UInt64)) ↔ maskHas m i := by
  have hpow : (UInt64.ofNat (2 ^ i)).toNat = 2 ^ i := (shl_u64_one_ok i hi).2
  unfold maskHas; simp only [hi, ↓reduceIte]
  constructor
  · intro hne
    by_cases ht : m.lo.toNat.testBit i = true
    · exact ht
    · exfalso
      apply hne
      apply u64_eq
      apply Nat.eq_of_testBit_eq
      intro k
      rw [UInt64.toNat_and, Nat.testBit_and, hpow, Nat.testBit_two_pow]
      by_cases hki : i = k
      · subst hki; simp [ht]
      · simp [hki]
  · intro ht heq
    have hbit := congrArg (fun x : UInt64 => x.toNat.testBit i) heq
    rw [UInt64.toNat_and, Nat.testBit_and, hpow, Nat.testBit_two_pow] at hbit
    simp [ht] at hbit

private theorem maskHas_set_lo (m : Mask) (p : Nat) (hp : p < 64) (k : Nat) :
    maskHas { m with lo := m.lo ||| UInt64.ofNat (2 ^ p) } k ↔ maskHas m k ∨ k = p := by
  have hpow : (UInt64.ofNat (2 ^ p)).toNat = 2 ^ p := (shl_u64_one_ok p hp).2
  unfold maskHas
  by_cases hk : k < 64
  · simp only [hk, ↓reduceIte, UInt64.toNat_or, Nat.testBit_or, hpow, Nat.testBit_two_pow,
      Bool.or_eq_true, decide_eq_true_eq]
    constructor
    · intro h; rcases h with h1 | h2; exact Or.inl h1; exact Or.inr h2.symm
    · intro h; rcases h with h1 | h2; exact Or.inl h1; exact Or.inr h2.symm
  · by_cases hk64 : k = 64
    · simp only [hk64, ↓reduceIte]; constructor <;> intro h
      · exact Or.inl h
      · rcases h with h1 | h2; exact h1; omega
    · simp only [hk, hk64, ↓reduceIte]; constructor <;> intro h
      · exact Or.inl h
      · rcases h with h1 | h2; exact h1; omega

private theorem maskHas_set_hi (m : Mask) (k : Nat) :
    maskHas { m with hi := true } k ↔ maskHas m k ∨ k = 64 := by
  unfold maskHas
  by_cases hk : k < 64
  · simp only [hk, ↓reduceIte]; constructor <;> intro h
    · exact Or.inl h
    · rcases h with h1 | h2; exact h1; omega
  · by_cases hk64 : k = 64
    · simp [hk64]
    · simp [hk, hk64]

/-- Mask `m2` holds exactly the positions reachable from `m1` by one step of relation `R`. -/
def MaskStep (m1 m2 : Mask) (R : Nat → Nat → Prop) : Prop :=
  ∀ end_i, maskHas m2 end_i ↔ ∃ i, maskHas m1 i ∧ R i end_i

def relOr (P Q : Nat → Nat → Prop) (i j : Nat) : Prop := P i j ∨ Q i j
def relSeq (P Q : Nat → Nat → Prop) (i j : Nat) : Prop := ∃ mid, P i mid ∧ Q mid j
def relEmpty (_ _ : Nat) : Prop := False

private theorem maskStep_empty (m : Mask) :
    MaskStep m { lo := 0, hi := false } relEmpty := by
  intro end_i
  simp [maskHas_empty, relEmpty]

private theorem maskStep_of_lo_zero (m : Mask) (R : Nat → Nat → Prop)
    (h0 : m.lo = 0) (hdom : ∀ i j, R i j → i < 64) :
    MaskStep m { lo := 0, hi := false } R := by
  intro end_i
  constructor
  · intro h; exact False.elim (maskHas_empty end_i h)
  · rintro ⟨i, hm, hr⟩; exact False.elim (maskHas_lo_zero m h0 i (hdom i end_i hr) hm)

private theorem maskStep_or {m a b : Mask} {P Q : Nat → Nat → Prop}
    (ha : MaskStep m a P) (hb : MaskStep m b Q) :
    MaskStep m { lo := a.lo ||| b.lo, hi := a.hi || b.hi } (relOr P Q) := by
  intro end_i
  rw [maskHas_or, ha end_i, hb end_i]
  constructor
  · rintro (⟨i, hm, hp⟩ | ⟨i, hm, hq⟩)
    · exact ⟨i, hm, Or.inl hp⟩
    · exact ⟨i, hm, Or.inr hq⟩
  · rintro ⟨i, hm, hp | hq⟩
    · exact Or.inl ⟨i, hm, hp⟩
    · exact Or.inr ⟨i, hm, hq⟩

private theorem maskStep_or3 {m a b c : Mask} {P Q R : Nat → Nat → Prop}
    (ha : MaskStep m a P) (hb : MaskStep m b Q) (hc : MaskStep m c R) :
    MaskStep m { lo := (a.lo ||| b.lo) ||| c.lo, hi := (a.hi || b.hi) || c.hi }
      (relOr (relOr P Q) R) := by
  intro end_i
  have h1 := maskHas_or { lo := a.lo ||| b.lo, hi := a.hi || b.hi } c end_i
  have h2 := maskHas_or a b end_i
  rw [h1, h2, ha end_i, hb end_i, hc end_i]
  constructor
  · rintro ((⟨i, hm, hp⟩ | ⟨i, hm, hq⟩) | ⟨i, hm, hr⟩)
    · exact ⟨i, hm, Or.inl (Or.inl hp)⟩
    · exact ⟨i, hm, Or.inl (Or.inr hq)⟩
    · exact ⟨i, hm, Or.inr hr⟩
  · rintro ⟨i, hm, (hp | hq) | hr⟩
    · exact Or.inl (Or.inl ⟨i, hm, hp⟩)
    · exact Or.inl (Or.inr ⟨i, hm, hq⟩)
    · exact Or.inr ⟨i, hm, hr⟩

private theorem maskStep_or4 {m a b c d : Mask} {P Q R S : Nat → Nat → Prop}
    (ha : MaskStep m a P) (hb : MaskStep m b Q) (hc : MaskStep m c R) (hd : MaskStep m d S) :
    MaskStep m { lo := ((a.lo ||| b.lo) ||| c.lo) ||| d.lo, hi := ((a.hi || b.hi) || c.hi) || d.hi }
      (relOr (relOr (relOr P Q) R) S) := by
  intro end_i
  have h1 := maskHas_or { lo := (a.lo ||| b.lo) ||| c.lo, hi := (a.hi || b.hi) || c.hi } d end_i
  have h2 := maskHas_or { lo := a.lo ||| b.lo, hi := a.hi || b.hi } c end_i
  have h3 := maskHas_or a b end_i
  rw [h1, h2, h3, ha end_i, hb end_i, hc end_i, hd end_i]
  constructor
  · rintro (((⟨i, hm, hp⟩ | ⟨i, hm, hq⟩) | ⟨i, hm, hr⟩) | ⟨i, hm, hs⟩)
    · exact ⟨i, hm, Or.inl (Or.inl (Or.inl hp))⟩
    · exact ⟨i, hm, Or.inl (Or.inl (Or.inr hq))⟩
    · exact ⟨i, hm, Or.inl (Or.inr hr)⟩
    · exact ⟨i, hm, Or.inr hs⟩
  · rintro ⟨i, hm, ((hp | hq) | hr) | hs⟩
    · exact Or.inl (Or.inl (Or.inl ⟨i, hm, hp⟩))
    · exact Or.inl (Or.inl (Or.inr ⟨i, hm, hq⟩))
    · exact Or.inl (Or.inr ⟨i, hm, hr⟩)
    · exact Or.inr ⟨i, hm, hs⟩

private theorem maskStep_seq {m1 m2 m3 : Mask} {P Q : Nat → Nat → Prop}
    (h1 : MaskStep m1 m2 P) (h2 : MaskStep m2 m3 Q) :
    MaskStep m1 m3 (relSeq P Q) := by
  intro end_i
  rw [h2 end_i]
  constructor
  · rintro ⟨mid, hm2, hq⟩
    obtain ⟨i, hm1, hp⟩ := (h1 mid).mp hm2
    exact ⟨i, hm1, mid, hp, hq⟩
  · rintro ⟨i, hm1, mid, hp, hq⟩
    exact ⟨mid, (h1 mid).mpr ⟨i, hm1, hp⟩, hq⟩

private theorem maskStep_congr {m1 m2 : Mask} {P Q : Nat → Nat → Prop}
    (h : MaskStep m1 m2 P) (hiff : ∀ i j, P i j ↔ Q i j) :
    MaskStep m1 m2 Q := by
  intro end_i
  rw [h end_i]
  constructor
  · rintro ⟨i, hm, hp⟩; exact ⟨i, hm, (hiff i end_i).mp hp⟩
  · rintro ⟨i, hm, hq⟩; exact ⟨i, hm, (hiff i end_i).mpr hq⟩

private theorem maskStep_id (m : Mask) : MaskStep m m (fun i j => i = j) := by
  intro end_i
  constructor
  · intro h; exact ⟨end_i, h, rfl⟩
  · rintro ⟨i, hm, rfl⟩; exact hm

-- ============================================================================
-- 1..6. Character classification, kana equivalence, phonology, and digit decode
-- ============================================================================

/-- Independent predicate: codepoint is allowed in a verified surface (no ASCII/C1 control or PUA). -/
def specValidSurfaceCodepoint (r : UInt32) : Bool :=
  decide (0x20 ≤ r.toNat ∧ ¬ (0x7F ≤ r.toNat ∧ r.toNat ≤ 0x9F) ∧ ¬ (0xE000 ≤ r.toNat ∧ r.toNat ≤ 0xF8FF))

/-- Independent predicate: hiragana/katakana/space equivalence of two codepoints. -/
def specKanaEquiv (r1 r2 : UInt32) : Bool :=
  decide (r1.toNat = r2.toNat ∨
          (0x3041 ≤ r1.toNat ∧ r1.toNat ≤ 0x3096 ∧ r2.toNat = r1.toNat + 0x60) ∨
          (0x30A1 ≤ r1.toNat ∧ r1.toNat ≤ 0x30F6 ∧ r2.toNat = r1.toNat - 0x60) ∨
          (r1.toNat = 0x20 ∧ r2.toNat = 0x3000) ∨
          (r1.toNat = 0x3000 ∧ r2.toNat = 0x20))

/-- Normalize full-width katakana (U+30A1..U+30F6) to hiragana as a natural number. -/
def specToHiraNat (c : Nat) : Nat :=
  if 0x30A1 ≤ c ∧ c ≤ 0x30F6 then c - 0x60 else c

/-- Independent hiragana encoding: 1..=86 for hiragana/katakana, 87 for 'ー', 0 otherwise. -/
def specHiraEnc (r : UInt32) : Nat :=
  let h := specToHiraNat r.toNat
  if 0x3041 ≤ h ∧ h ≤ 0x3096 then h - 0x3041 + 1
  else if h = 0x30FC then 87
  else 0

/-- Independent voiceless obstruent kana predicate (k, s, t, p rows). -/
def specVoiceless (r : UInt32) : Bool :=
  let h := specToHiraNat r.toNat
  decide (h = 0x304B ∨ h = 0x304D ∨ h = 0x304F ∨ h = 0x3051 ∨ h = 0x3053 ∨
          h = 0x3055 ∨ h = 0x3057 ∨ h = 0x3059 ∨ h = 0x305B ∨ h = 0x305D ∨
          h = 0x305F ∨ h = 0x3061 ∨ h = 0x3064 ∨ h = 0x3066 ∨ h = 0x3068 ∨
          h = 0x3071 ∨ h = 0x3074 ∨ h = 0x3077 ∨ h = 0x307A ∨ h = 0x307D)

/-- Independent rendaku unvoicing map (returns unvoiced hiragana codepoint or 0). -/
def specRendakuUnvoice (r : UInt32) : Nat :=
  let h := specToHiraNat r.toNat
  if h = 0x304C ∨ h = 0x304E ∨ h = 0x3050 ∨ h = 0x3052 ∨ h = 0x3054 ∨
     h = 0x3056 ∨ h = 0x3058 ∨ h = 0x305A ∨ h = 0x305C ∨ h = 0x305E ∨
     h = 0x3060 ∨ h = 0x3062 ∨ h = 0x3065 ∨ h = 0x3067 ∨ h = 0x3069 ∨
     h = 0x3070 ∨ h = 0x3073 ∨ h = 0x3076 ∨ h = 0x3079 ∨ h = 0x307C then
    h - 1
  else if h = 0x3071 ∨ h = 0x3074 ∨ h = 0x3077 ∨ h = 0x307A ∨ h = 0x307D then
    h - 2
  else
    0

/-- Independent decimal/kanji digit decoder (0..=9 or 255). -/
def specDigitVal (r : UInt32) (is_kanji : Bool) : Nat :=
  let c := r.toNat
  if !is_kanji then
    if 0x30 ≤ c ∧ c ≤ 0x39 then c - 0x30
    else if 0xFF10 ≤ c ∧ c ≤ 0xFF19 then c - 0xFF10
    else 255
  else
    if c = 0x3007 ∨ c = 0x96F6 then 0
    else if c = 0x4E00 then 1
    else if c = 0x4E8C then 2
    else if c = 0x4E09 then 3
    else if c = 0x56DB then 4
    else if c = 0x4E94 then 5
    else if c = 0x516D then 6
    else if c = 0x4E03 then 7
    else if c = 0x516B then 8
    else if c = 0x4E5D then 9
    else 255

theorem is_valid_surface_codepoint_spec (r : UInt32) :
    is_valid_surface_codepoint r = .ok (specValidSurfaceCodepoint r) := by
  unfold is_valid_surface_codepoint specValidSurfaceCodepoint
  by_cases h1 : r.toNat < 0x20
  · have hb : r < (32 : UInt32) := UInt32.lt_iff_toNat_lt.mpr h1
    simp [hb, pure, Except.pure]; omega
  · have hb1 : ¬ (r < (32 : UInt32)) := fun h => h1 (UInt32.lt_iff_toNat_lt.mp h)
    by_cases h2 : 0x7F ≤ r.toNat ∧ r.toNat ≤ 0x9F
    · have hb2a : (127 : UInt32) ≤ r := UInt32.le_iff_toNat_le.mpr h2.1
      have hb2b : r ≤ (159 : UInt32) := UInt32.le_iff_toNat_le.mpr h2.2
      simp [hb1, hb2a, hb2b, pure, Except.pure]; omega
    · have hb2 : (decide (r ≥ (127 : UInt32)) && decide (r ≤ (159 : UInt32))) = false := by
        apply Bool.eq_false_iff.mpr; intro ht
        have hp := Bool.and_eq_true_iff.mp ht
        exact h2 ⟨UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1),
                  UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)⟩
      by_cases h3 : 0xE000 ≤ r.toNat ∧ r.toNat ≤ 0xF8FF
      · have hb3a : (57344 : UInt32) ≤ r := UInt32.le_iff_toNat_le.mpr h3.1
        have hb3b : r ≤ (63743 : UInt32) := UInt32.le_iff_toNat_le.mpr h3.2
        simp [hb1, hb2, hb3a, hb3b, pure, Except.pure]; omega
      · have hb3 : (decide (r ≥ (57344 : UInt32)) && decide (r ≤ (63743 : UInt32))) = false := by
          apply Bool.eq_false_iff.mpr; intro ht
          have hp := Bool.and_eq_true_iff.mp ht
          exact h3 ⟨UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1),
                    UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)⟩
        simp [hb1, hb2, hb3, pure, Except.pure]; omega

theorem is_valid_surface_codepoint_ok (r : UInt32) :
    is_valid_surface_codepoint_no_fault r := by
  unfold is_valid_surface_codepoint_no_fault; rw [is_valid_surface_codepoint_spec]; rfl

theorem runes_kana_equivalent_spec (r_read r_surf : UInt32) :
    runes_kana_equivalent r_read r_surf = .ok (specKanaEquiv r_read r_surf) := by
  unfold runes_kana_equivalent specKanaEquiv
  by_cases heq : r_read = r_surf
  · subst heq; simp [pure, Except.pure]
  · have hneq_n : r_read.toNat ≠ r_surf.toNat := fun h => heq (u32_eq h)
    by_cases hh : 0x3041 ≤ r_read.toNat ∧ r_read.toNat ≤ 0x3096
    · have hha : (12353 : UInt32) ≤ r_read := UInt32.le_iff_toNat_le.mpr hh.1
      have hhb : r_read ≤ (12438 : UInt32) := UInt32.le_iff_toNat_le.mpr hh.2
      have hadd : r_read.toNat + (96 : UInt32).toNat < 4294967296 := by
        have : (96 : UInt32).toNat = 96 := rfl; omega
      have hadd_to : (r_read + (96 : UInt32)).toNat = r_read.toNat + 0x60 := by
        rw [u32_add_toNat hadd]; rfl
      by_cases hsurf : r_surf.toNat = r_read.toNat + 0x60
      · have hs_eq : r_surf = r_read + (96 : UInt32) := u32_eq (by rw [hsurf, hadd_to])
        simp only [heq, decide_false, Bool.false_eq_true, ↓reduceIte]
        simp only [hha, hhb, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind,
          u32_add_ok hadd, hs_eq, pure, Except.pure, Except.ok.injEq]
        have ht : r_read.toNat = (r_read + 96).toNat ∨
            (0x3041 ≤ r_read.toNat ∧ r_read.toNat ≤ 0x3096 ∧ (r_read + 96).toNat = r_read.toNat + 0x60) ∨
            (0x30A1 ≤ r_read.toNat ∧ r_read.toNat ≤ 0x30F6 ∧ (r_read + 96).toNat = r_read.toNat - 0x60) ∨
            (r_read.toNat = 0x20 ∧ (r_read + 96).toNat = 0x3000) ∨
            (r_read.toNat = 0x3000 ∧ (r_read + 96).toNat = 0x20) :=
          Or.inr (Or.inl ⟨hh.1, hh.2, hadd_to⟩)
        exact (decide_eq_true ht).symm
      · have hs_ne : r_surf ≠ r_read + (96 : UInt32) := fun h => hsurf (by rw [h, hadd_to])
        have hnk : (decide (r_read ≥ (12449 : UInt32)) && decide (r_read ≤ (12534 : UInt32))) = false := by
          apply Bool.eq_false_iff.mpr; intro ht
          have hp := Bool.and_eq_true_iff.mp ht
          have := UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1)
          have : (12449 : UInt32).toNat = 12449 := rfl; omega
        have hnsp : ((decide (r_read = (32 : UInt32)) && decide (r_surf = (12288 : UInt32))) ||
            (decide (r_read = (12288 : UInt32)) && decide (r_surf = (32 : UInt32)))) = false := by
          have h1 : r_read ≠ (32 : UInt32) := fun h => by have := congrArg UInt32.toNat h; have : (32 : UInt32).toNat = 32 := rfl; omega
          have h2 : r_read ≠ (12288 : UInt32) := fun h => by have := congrArg UInt32.toNat h; have : (12288 : UInt32).toNat = 12288 := rfl; omega
          simp [h1, h2]
        simp [heq, hha, hhb, u32_add_ok hadd, hs_ne, hnk, hnsp, bind, Except.bind, pure, Except.pure]
        omega
    · have hnh : (decide (r_read ≥ (12353 : UInt32)) && decide (r_read ≤ (12438 : UInt32))) = false := by
        apply Bool.eq_false_iff.mpr; intro ht
        have hp := Bool.and_eq_true_iff.mp ht
        exact hh ⟨UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1),
                  UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)⟩
      by_cases hk : 0x30A1 ≤ r_read.toNat ∧ r_read.toNat ≤ 0x30F6
      · have hka : (12449 : UInt32) ≤ r_read := UInt32.le_iff_toNat_le.mpr hk.1
        have hkb : r_read ≤ (12534 : UInt32) := UInt32.le_iff_toNat_le.mpr hk.2
        have hsub : (96 : UInt32).toNat ≤ r_read.toNat := by
          have : (96 : UInt32).toNat = 96 := rfl; omega
        have hsub_to : (r_read - (96 : UInt32)).toNat = r_read.toNat - 0x60 := by
          rw [u32_sub_toNat hsub]; rfl
        by_cases hsurf : r_surf.toNat = r_read.toNat - 0x60
        · have hs_eq : r_surf = r_read - (96 : UInt32) := u32_eq (by rw [hsurf, hsub_to])
          simp only [heq, hnh, decide_false, Bool.false_eq_true, ↓reduceIte]
          simp only [hka, hkb, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind,
            u32_sub_ok hsub, hs_eq, pure, Except.pure, Bool.false_eq_true, Except.ok.injEq]
          have ht : r_read.toNat = (r_read - 96).toNat ∨
              (0x3041 ≤ r_read.toNat ∧ r_read.toNat ≤ 0x3096 ∧ (r_read - 96).toNat = r_read.toNat + 0x60) ∨
              (0x30A1 ≤ r_read.toNat ∧ r_read.toNat ≤ 0x30F6 ∧ (r_read - 96).toNat = r_read.toNat - 0x60) ∨
              (r_read.toNat = 0x20 ∧ (r_read - 96).toNat = 0x3000) ∨
              (r_read.toNat = 0x3000 ∧ (r_read - 96).toNat = 0x20) :=
            Or.inr (Or.inr (Or.inl ⟨hk.1, hk.2, hsub_to⟩))
          exact (decide_eq_true ht).symm
        · have hs_ne : r_surf ≠ r_read - (96 : UInt32) := fun h => hsurf (by rw [h, hsub_to])
          have hnsp : ((decide (r_read = (32 : UInt32)) && decide (r_surf = (12288 : UInt32))) ||
              (decide (r_read = (12288 : UInt32)) && decide (r_surf = (32 : UInt32)))) = false := by
            have h1 : r_read ≠ (32 : UInt32) := fun h => by have := congrArg UInt32.toNat h; have : (32 : UInt32).toNat = 32 := rfl; omega
            have h2 : r_read ≠ (12288 : UInt32) := fun h => by have := congrArg UInt32.toNat h; have : (12288 : UInt32).toNat = 12288 := rfl; omega
            simp [h1, h2]
          simp [heq, hnh, hka, hkb, u32_sub_ok hsub, hs_ne, hnsp, bind, Except.bind, pure, Except.pure]
          omega
      · have hnk : (decide (r_read ≥ (12449 : UInt32)) && decide (r_read ≤ (12534 : UInt32))) = false := by
          apply Bool.eq_false_iff.mpr; intro ht
          have hp := Bool.and_eq_true_iff.mp ht
          exact hk ⟨UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1),
                    UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)⟩
        by_cases hsp : (r_read.toNat = 0x20 ∧ r_surf.toNat = 0x3000) ∨ (r_read.toNat = 0x3000 ∧ r_surf.toNat = 0x20)
        · have hsp_b : ((decide (r_read = (32 : UInt32)) && decide (r_surf = (12288 : UInt32))) ||
              (decide (r_read = (12288 : UInt32)) && decide (r_surf = (32 : UInt32)))) = true := by
            rw [Bool.or_eq_true]
            rcases hsp with ⟨a, b⟩ | ⟨a, b⟩
            · left
              have ha : r_read = (32 : UInt32) := u32_eq a
              have hb : r_surf = (12288 : UInt32) := u32_eq b
              simp [ha, hb]
            · right
              have ha : r_read = (12288 : UInt32) := u32_eq a
              have hb : r_surf = (32 : UInt32) := u32_eq b
              simp [ha, hb]
          simp [heq, hnh, hnk, hsp_b, bind, Except.bind, pure, Except.pure, hsp]
        · have hsp_f : ((decide (r_read = (32 : UInt32)) && decide (r_surf = (12288 : UInt32))) ||
              (decide (r_read = (12288 : UInt32)) && decide (r_surf = (32 : UInt32)))) = false := by
            apply Bool.eq_false_iff.mpr; intro ht
            rw [Bool.or_eq_true] at ht
            rcases ht with h1 | h2
            · have hp := Bool.and_eq_true_iff.mp h1
              exact hsp (Or.inl ⟨(u32_eq_const_iff r_read 32 (by decide)).mp (of_decide_eq_true hp.1),
                                 (u32_eq_const_iff r_surf 12288 (by decide)).mp (of_decide_eq_true hp.2)⟩)
            · have hp := Bool.and_eq_true_iff.mp h2
              exact hsp (Or.inr ⟨(u32_eq_const_iff r_read 12288 (by decide)).mp (of_decide_eq_true hp.1),
                                 (u32_eq_const_iff r_surf 32 (by decide)).mp (of_decide_eq_true hp.2)⟩)
          simp [heq, hnh, hnk, hsp_f, bind, Except.bind, pure, Except.pure]
          omega

theorem runes_kana_equivalent_ok (r_read r_surf : UInt32) :
    runes_kana_equivalent_no_fault r_read r_surf := by
  unfold runes_kana_equivalent_no_fault; rw [runes_kana_equivalent_spec]; rfl

private theorem hira_enc_body_spec (h : UInt32) :
    (if (decide (h ≥ (12353 : UInt32)) && decide (h ≤ (12438 : UInt32))) = true then
      (do
        let t4 ← (do let x3 ← (do let x2 ← raven_sub_u32 h (12353 : UInt32); raven_add_u32 x2 (1 : UInt32)); pure (raven_ofint_u8 (x3.toNat : Int)))
        pure t4)
    else if decide (h = (12540 : UInt32)) = true then
      pure (87 : UInt8)
    else
      pure (0 : UInt8)) =
    .ok (UInt8.ofNat (if 0x3041 ≤ h.toNat ∧ h.toNat ≤ 0x3096 then h.toNat - 0x3041 + 1
                      else if h.toNat = 0x30FC then 87 else 0)) := by
  by_cases hi : 0x3041 ≤ h.toNat ∧ h.toNat ≤ 0x3096
  · have hia : (12353 : UInt32) ≤ h := UInt32.le_iff_toNat_le.mpr hi.1
    have hib : h ≤ (12438 : UInt32) := UInt32.le_iff_toNat_le.mpr hi.2
    have hsub : (12353 : UInt32).toNat ≤ h.toNat := by have : (12353 : UInt32).toNat = 12353 := rfl; omega
    have hsub_to : (h - (12353 : UInt32)).toNat = h.toNat - 0x3041 := by rw [u32_sub_toNat hsub]; rfl
    have hadd : (h - (12353 : UInt32)).toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have hadd_to : ((h - (12353 : UInt32)) + (1 : UInt32)).toNat = h.toNat - 0x3041 + 1 := by
      rw [u32_add_toNat hadd, hsub_to]; rfl
    simp only [hia, hib, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind,
      u32_sub_ok hsub, u32_add_ok hadd, pure, Except.pure, hi, and_self, Except.ok.injEq]
    apply u8_eq
    rw [ofint_u8_nat _ (by omega), hadd_to, u8_ofNat_toNat (by omega)]
  · have hni : (decide (h ≥ (12353 : UInt32)) && decide (h ≤ (12438 : UInt32))) = false := by
      apply Bool.eq_false_iff.mpr; intro ht
      have hp := Bool.and_eq_true_iff.mp ht
      exact hi ⟨UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1),
                UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)⟩
    simp only [hni, Bool.false_eq_true, ↓reduceIte, hi]
    by_cases hch : h.toNat = 0x30FC
    · have heq : h = (12540 : UInt32) := u32_eq hch
      simp [heq, pure, Except.pure]
    · have hne : h ≠ (12540 : UInt32) := fun hc => hch (congrArg UInt32.toNat hc)
      simp [hne, hch, pure, Except.pure]

theorem hira_enc_codepoint_spec (r : UInt32) :
    hira_enc_codepoint r = .ok (UInt8.ofNat (specHiraEnc r)) ∧
    (UInt8.ofNat (specHiraEnc r)).toNat = specHiraEnc r := by
  have hlt : specHiraEnc r < 256 := by
    unfold specHiraEnc; dsimp only
    by_cases h1 : 0x3041 ≤ specToHiraNat r.toNat ∧ specToHiraNat r.toNat ≤ 0x3096
    · simp only [h1, and_self, ↓reduceIte]; omega
    · simp only [h1, ↓reduceIte]
      by_cases h2 : specToHiraNat r.toNat = 0x30FC <;> simp [h2]
  refine ⟨?_, u8_ofNat_toNat hlt⟩
  unfold hira_enc_codepoint specHiraEnc specToHiraNat
  by_cases hk : 0x30A1 ≤ r.toNat ∧ r.toNat ≤ 0x30F6
  · have hka : (12449 : UInt32) ≤ r := UInt32.le_iff_toNat_le.mpr hk.1
    have hkb : r ≤ (12534 : UInt32) := UInt32.le_iff_toNat_le.mpr hk.2
    have hsub : (96 : UInt32).toNat ≤ r.toNat := by have : (96 : UInt32).toNat = 96 := rfl; omega
    have hsub_to : (r - (96 : UInt32)).toNat = r.toNat - 0x60 := by rw [u32_sub_toNat hsub]; rfl
    simp only [hka, hkb, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind,
      u32_sub_ok hsub, hk, and_self]
    rw [← hsub_to]
    exact hira_enc_body_spec (r - (96 : UInt32))
  · have hnk : (decide (r ≥ (12449 : UInt32)) && decide (r ≤ (12534 : UInt32))) = false := by
      apply Bool.eq_false_iff.mpr; intro ht
      have hp := Bool.and_eq_true_iff.mp ht
      exact hk ⟨UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1),
                UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)⟩
    simp only [hnk, Bool.false_eq_true, ↓reduceIte, hk]
    exact hira_enc_body_spec r

theorem hira_enc_codepoint_ok (r : UInt32) :
    hira_enc_codepoint_no_fault r := by
  unfold hira_enc_codepoint_no_fault; rw [(hira_enc_codepoint_spec r).1]; rfl

private theorem voiceless_body_spec (c : UInt32) :
    (if (((((decide (c = (12363 : UInt32)) || decide (c = (12365 : UInt32))) || decide (c = (12367 : UInt32))) || decide (c = (12369 : UInt32))) || decide (c = (12371 : UInt32))) = true) then (pure true : Except RavenFault Bool)
     else if (((((decide (c = (12373 : UInt32)) || decide (c = (12375 : UInt32))) || decide (c = (12377 : UInt32))) || decide (c = (12379 : UInt32))) || decide (c = (12381 : UInt32))) = true) then pure true
     else if (((((decide (c = (12383 : UInt32)) || decide (c = (12385 : UInt32))) || decide (c = (12388 : UInt32))) || decide (c = (12390 : UInt32))) || decide (c = (12392 : UInt32))) = true) then pure true
     else if (((((decide (c = (12401 : UInt32)) || decide (c = (12404 : UInt32))) || decide (c = (12407 : UInt32))) || decide (c = (12410 : UInt32))) || decide (c = (12413 : UInt32))) = true) then pure true
     else pure false) =
    .ok (decide (c.toNat = 0x304B ∨ c.toNat = 0x304D ∨ c.toNat = 0x304F ∨ c.toNat = 0x3051 ∨ c.toNat = 0x3053 ∨
                 c.toNat = 0x3055 ∨ c.toNat = 0x3057 ∨ c.toNat = 0x3059 ∨ c.toNat = 0x305B ∨ c.toNat = 0x305D ∨
                 c.toNat = 0x305F ∨ c.toNat = 0x3061 ∨ c.toNat = 0x3064 ∨ c.toNat = 0x3066 ∨ c.toNat = 0x3068 ∨
                 c.toNat = 0x3071 ∨ c.toNat = 0x3074 ∨ c.toNat = 0x3077 ∨ c.toNat = 0x307A ∨ c.toNat = 0x307D)) := by
  simp only [pure, Except.pure]
  split
  · next h1 =>
    simp only [Bool.or_eq_true, decide_eq_true_eq] at h1
    rcases h1 with ((((a | a) | a) | a) | a) <;> subst a <;> rfl
  · split
    · next _ h2 =>
      simp only [Bool.or_eq_true, decide_eq_true_eq] at h2
      rcases h2 with ((((a | a) | a) | a) | a) <;> subst a <;> rfl
    · split
      · next _ _ h3 =>
        simp only [Bool.or_eq_true, decide_eq_true_eq] at h3
        rcases h3 with ((((a | a) | a) | a) | a) <;> subst a <;> rfl
      · split
        · next _ _ _ h4 =>
          simp only [Bool.or_eq_true, decide_eq_true_eq] at h4
          rcases h4 with ((((a | a) | a) | a) | a) <;> subst a <;> rfl
        · next h1 h2 h3 h4 =>
          simp only [Bool.or_eq_true, decide_eq_true_eq, not_or] at h1 h2 h3 h4
          have hnone : ¬ (c.toNat = 0x304B ∨ c.toNat = 0x304D ∨ c.toNat = 0x304F ∨ c.toNat = 0x3051 ∨ c.toNat = 0x3053 ∨
                          c.toNat = 0x3055 ∨ c.toNat = 0x3057 ∨ c.toNat = 0x3059 ∨ c.toNat = 0x305B ∨ c.toNat = 0x305D ∨
                          c.toNat = 0x305F ∨ c.toNat = 0x3061 ∨ c.toNat = 0x3064 ∨ c.toNat = 0x3066 ∨ c.toNat = 0x3068 ∨
                          c.toNat = 0x3071 ∨ c.toNat = 0x3074 ∨ c.toNat = 0x3077 ∨ c.toNat = 0x307A ∨ c.toNat = 0x307D) := by
            intro hor
            rcases hor with a | a | a | a | a | a | a | a | a | a | a | a | a | a | a | a | a | a | a | a <;>
              first | exact h1.1.1.1.1 (u32_eq a) | exact h1.1.1.1.2 (u32_eq a) | exact h1.1.1.2 (u32_eq a) | exact h1.1.2 (u32_eq a) | exact h1.2 (u32_eq a)
                    | exact h2.1.1.1.1 (u32_eq a) | exact h2.1.1.1.2 (u32_eq a) | exact h2.1.1.2 (u32_eq a) | exact h2.1.2 (u32_eq a) | exact h2.2 (u32_eq a)
                    | exact h3.1.1.1.1 (u32_eq a) | exact h3.1.1.1.2 (u32_eq a) | exact h3.1.1.2 (u32_eq a) | exact h3.1.2 (u32_eq a) | exact h3.2 (u32_eq a)
                    | exact h4.1.1.1.1 (u32_eq a) | exact h4.1.1.1.2 (u32_eq a) | exact h4.1.1.2 (u32_eq a) | exact h4.1.2 (u32_eq a) | exact h4.2 (u32_eq a)
          simp [hnone]

theorem is_voiceless_obstruent_spec (r : UInt32) :
    is_voiceless_obstruent r = .ok (specVoiceless r) := by
  unfold is_voiceless_obstruent specVoiceless specToHiraNat
  by_cases hk : 0x30A1 ≤ r.toNat ∧ r.toNat ≤ 0x30F6
  · have hka : (12449 : UInt32) ≤ r := UInt32.le_iff_toNat_le.mpr hk.1
    have hkb : r ≤ (12534 : UInt32) := UInt32.le_iff_toNat_le.mpr hk.2
    have hsub : (96 : UInt32).toNat ≤ r.toNat := by have : (96 : UInt32).toNat = 96 := rfl; omega
    have hsub_to : (r - (96 : UInt32)).toNat = r.toNat - 0x60 := by rw [u32_sub_toNat hsub]; rfl
    simp only [hka, hkb, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind,
      u32_sub_ok hsub, hk, and_self]
    rw [← hsub_to]
    exact voiceless_body_spec (r - (96 : UInt32))
  · have hnk : (decide (r ≥ (12449 : UInt32)) && decide (r ≤ (12534 : UInt32))) = false := by
      apply Bool.eq_false_iff.mpr; intro ht
      have hp := Bool.and_eq_true_iff.mp ht
      exact hk ⟨UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1),
                UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)⟩
    simp only [hnk, Bool.false_eq_true, ↓reduceIte, hk]
    exact voiceless_body_spec r

theorem is_voiceless_obstruent_ok (r : UInt32) :
    is_voiceless_obstruent_no_fault r := by
  unfold is_voiceless_obstruent_no_fault; rw [is_voiceless_obstruent_spec]; rfl

private theorem rendaku_body_spec (h : UInt32) :
    (if (((((decide (h = (12364 : UInt32)) || decide (h = (12366 : UInt32))) || decide (h = (12368 : UInt32))) || decide (h = (12370 : UInt32))) || decide (h = (12372 : UInt32))) = true) then raven_sub_u32 h (1 : UInt32)
     else if (((((decide (h = (12374 : UInt32)) || decide (h = (12376 : UInt32))) || decide (h = (12378 : UInt32))) || decide (h = (12380 : UInt32))) || decide (h = (12382 : UInt32))) = true) then raven_sub_u32 h (1 : UInt32)
     else if ((decide (h = (12384 : UInt32)) || decide (h = (12386 : UInt32))) = true) then raven_sub_u32 h (1 : UInt32)
     else if (((decide (h = (12389 : UInt32)) || decide (h = (12391 : UInt32))) || decide (h = (12393 : UInt32))) = true) then raven_sub_u32 h (1 : UInt32)
     else if (((((decide (h = (12400 : UInt32)) || decide (h = (12403 : UInt32))) || decide (h = (12406 : UInt32))) || decide (h = (12409 : UInt32))) || decide (h = (12412 : UInt32))) = true) then raven_sub_u32 h (1 : UInt32)
     else if (((((decide (h = (12401 : UInt32)) || decide (h = (12404 : UInt32))) || decide (h = (12407 : UInt32))) || decide (h = (12410 : UInt32))) || decide (h = (12413 : UInt32))) = true) then raven_sub_u32 h (2 : UInt32)
     else pure (0 : UInt32)) =
    .ok (UInt32.ofNat (
      if h.toNat = 0x304C ∨ h.toNat = 0x304E ∨ h.toNat = 0x3050 ∨ h.toNat = 0x3052 ∨ h.toNat = 0x3054 ∨
         h.toNat = 0x3056 ∨ h.toNat = 0x3058 ∨ h.toNat = 0x305A ∨ h.toNat = 0x305C ∨ h.toNat = 0x305E ∨
         h.toNat = 0x3060 ∨ h.toNat = 0x3062 ∨ h.toNat = 0x3065 ∨ h.toNat = 0x3067 ∨ h.toNat = 0x3069 ∨
         h.toNat = 0x3070 ∨ h.toNat = 0x3073 ∨ h.toNat = 0x3076 ∨ h.toNat = 0x3079 ∨ h.toNat = 0x307C then
        h.toNat - 1
      else if h.toNat = 0x3071 ∨ h.toNat = 0x3074 ∨ h.toNat = 0x3077 ∨ h.toNat = 0x307A ∨ h.toNat = 0x307D then
        h.toNat - 2
      else 0)) := by
  split
  · next h1 =>
    simp only [Bool.or_eq_true, decide_eq_true_eq] at h1
    rcases h1 with ((((a | a) | a) | a) | a) <;> subst a <;> rfl
  · split
    · next _ h2 =>
      simp only [Bool.or_eq_true, decide_eq_true_eq] at h2
      rcases h2 with ((((a | a) | a) | a) | a) <;> subst a <;> rfl
    · split
      · next _ _ h3 =>
        simp only [Bool.or_eq_true, decide_eq_true_eq] at h3
        rcases h3 with a | a <;> subst a <;> rfl
      · split
        · next _ _ _ h4 =>
          simp only [Bool.or_eq_true, decide_eq_true_eq] at h4
          rcases h4 with ((a | a) | a) <;> subst a <;> rfl
        · split
          · next _ _ _ _ h5 =>
            simp only [Bool.or_eq_true, decide_eq_true_eq] at h5
            rcases h5 with ((((a | a) | a) | a) | a) <;> subst a <;> rfl
          · split
            · next _ _ _ _ _ h6 =>
              simp only [Bool.or_eq_true, decide_eq_true_eq] at h6
              rcases h6 with ((((a | a) | a) | a) | a) <;> subst a <;> rfl
            · next h1 h2 h3 h4 h5 h6 =>
              simp only [Bool.or_eq_true, decide_eq_true_eq, not_or] at h1 h2 h3 h4 h5 h6
              have hn1 : ¬ (h.toNat = 0x304C ∨ h.toNat = 0x304E ∨ h.toNat = 0x3050 ∨ h.toNat = 0x3052 ∨ h.toNat = 0x3054 ∨
                            h.toNat = 0x3056 ∨ h.toNat = 0x3058 ∨ h.toNat = 0x305A ∨ h.toNat = 0x305C ∨ h.toNat = 0x305E ∨
                            h.toNat = 0x3060 ∨ h.toNat = 0x3062 ∨ h.toNat = 0x3065 ∨ h.toNat = 0x3067 ∨ h.toNat = 0x3069 ∨
                            h.toNat = 0x3070 ∨ h.toNat = 0x3073 ∨ h.toNat = 0x3076 ∨ h.toNat = 0x3079 ∨ h.toNat = 0x307C) := by
                intro hor
                rcases hor with a | a | a | a | a | a | a | a | a | a | a | a | a | a | a | a | a | a | a | a <;>
                  first | exact h1.1.1.1.1 (u32_eq a) | exact h1.1.1.1.2 (u32_eq a) | exact h1.1.1.2 (u32_eq a) | exact h1.1.2 (u32_eq a) | exact h1.2 (u32_eq a)
                        | exact h2.1.1.1.1 (u32_eq a) | exact h2.1.1.1.2 (u32_eq a) | exact h2.1.1.2 (u32_eq a) | exact h2.1.2 (u32_eq a) | exact h2.2 (u32_eq a)
                        | exact h3.1 (u32_eq a) | exact h3.2 (u32_eq a)
                        | exact h4.1.1 (u32_eq a) | exact h4.1.2 (u32_eq a) | exact h4.2 (u32_eq a)
                        | exact h5.1.1.1.1 (u32_eq a) | exact h5.1.1.1.2 (u32_eq a) | exact h5.1.1.2 (u32_eq a) | exact h5.1.2 (u32_eq a) | exact h5.2 (u32_eq a)
              have hn2 : ¬ (h.toNat = 0x3071 ∨ h.toNat = 0x3074 ∨ h.toNat = 0x3077 ∨ h.toNat = 0x307A ∨ h.toNat = 0x307D) := by
                intro hor
                rcases hor with a | a | a | a | a <;>
                  first | exact h6.1.1.1.1 (u32_eq a) | exact h6.1.1.1.2 (u32_eq a) | exact h6.1.1.2 (u32_eq a) | exact h6.1.2 (u32_eq a) | exact h6.2 (u32_eq a)
              simp [hn1, hn2, pure, Except.pure]

theorem rendaku_unvoice_spec (r : UInt32) :
    rendaku_unvoice r = .ok (UInt32.ofNat (specRendakuUnvoice r)) ∧
    (UInt32.ofNat (specRendakuUnvoice r)).toNat = specRendakuUnvoice r := by
  have hlt : specRendakuUnvoice r < 4294967296 := by
    have := r.toNat_lt
    have hth : specToHiraNat r.toNat ≤ r.toNat := by unfold specToHiraNat; split <;> omega
    unfold specRendakuUnvoice; dsimp only
    split
    · omega
    · split <;> omega
  refine ⟨?_, u32_ofNat_toNat hlt⟩
  unfold rendaku_unvoice specRendakuUnvoice specToHiraNat
  by_cases hk : 0x30A1 ≤ r.toNat ∧ r.toNat ≤ 0x30F6
  · have hka : (12449 : UInt32) ≤ r := UInt32.le_iff_toNat_le.mpr hk.1
    have hkb : r ≤ (12534 : UInt32) := UInt32.le_iff_toNat_le.mpr hk.2
    have hsub : (96 : UInt32).toNat ≤ r.toNat := by have : (96 : UInt32).toNat = 96 := rfl; omega
    have hsub_to : (r - (96 : UInt32)).toNat = r.toNat - 0x60 := by rw [u32_sub_toNat hsub]; rfl
    simp only [hka, hkb, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind,
      u32_sub_ok hsub, hk, and_self]
    rw [← hsub_to]
    exact rendaku_body_spec (r - (96 : UInt32))
  · have hnk : (decide (r ≥ (12449 : UInt32)) && decide (r ≤ (12534 : UInt32))) = false := by
      apply Bool.eq_false_iff.mpr; intro ht
      have hp := Bool.and_eq_true_iff.mp ht
      exact hk ⟨UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1),
                UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)⟩
    simp only [hnk, Bool.false_eq_true, ↓reduceIte, hk]
    exact rendaku_body_spec r

theorem rendaku_unvoice_ok (r : UInt32) :
    rendaku_unvoice_no_fault r := by
  unfold rendaku_unvoice_no_fault; rw [(rendaku_unvoice_spec r).1]; rfl

theorem digit_value_spec (r : UInt32) (is_kanji : Bool) :
    digit_value r is_kanji = .ok (UInt8.ofNat (specDigitVal r is_kanji)) ∧
    (UInt8.ofNat (specDigitVal r is_kanji)).toNat = specDigitVal r is_kanji := by
  have hlt : specDigitVal r is_kanji < 256 := by
    unfold specDigitVal; cases is_kanji <;> dsimp only
    · simp only [Bool.not_false, ↓reduceIte]
      by_cases h1 : 0x30 ≤ r.toNat ∧ r.toNat ≤ 0x39
      · simp only [h1, and_self, ↓reduceIte]; omega
      · simp only [h1, ↓reduceIte]
        by_cases h2 : 0xFF10 ≤ r.toNat ∧ r.toNat ≤ 0xFF19
        · simp only [h2, and_self, ↓reduceIte]; omega
        · simp [h2]
    · simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte]
      repeat (split; omega)
      omega
  refine ⟨?_, u8_ofNat_toNat hlt⟩
  unfold digit_value specDigitVal
  cases is_kanji with
  | false =>
    simp only [Bool.not_false, ↓reduceIte]
    by_cases h1 : 0x30 ≤ r.toNat ∧ r.toNat ≤ 0x39
    · have ha : (48 : UInt32) ≤ r := UInt32.le_iff_toNat_le.mpr h1.1
      have hb : r ≤ (57 : UInt32) := UInt32.le_iff_toNat_le.mpr h1.2
      have hsub : (48 : UInt32).toNat ≤ r.toNat := by have : (48 : UInt32).toNat = 48 := rfl; omega
      have hsub_to : (r - (48 : UInt32)).toNat = r.toNat - 0x30 := by rw [u32_sub_toNat hsub]; rfl
      simp only [ha, hb, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind,
        u32_sub_ok hsub, pure, Except.pure, h1, and_self, Except.ok.injEq]
      apply u8_eq; rw [ofint_u8_nat _ (by omega), hsub_to, u8_ofNat_toNat (by omega)]
    · have hn1 : (decide (r ≥ (48 : UInt32)) && decide (r ≤ (57 : UInt32))) = false := by
        apply Bool.eq_false_iff.mpr; intro ht
        have hp := Bool.and_eq_true_iff.mp ht
        exact h1 ⟨UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1),
                  UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)⟩
      by_cases h2 : 0xFF10 ≤ r.toNat ∧ r.toNat ≤ 0xFF19
      · have ha : (65296 : UInt32) ≤ r := UInt32.le_iff_toNat_le.mpr h2.1
        have hb : r ≤ (65305 : UInt32) := UInt32.le_iff_toNat_le.mpr h2.2
        have hsub : (65296 : UInt32).toNat ≤ r.toNat := by have : (65296 : UInt32).toNat = 65296 := rfl; omega
        have hsub_to : (r - (65296 : UInt32)).toNat = r.toNat - 0xFF10 := by rw [u32_sub_toNat hsub]; rfl
        simp only [hn1, Bool.false_eq_true, ↓reduceIte, ha, hb, decide_true, Bool.and_self,
          bind, Except.bind, u32_sub_ok hsub, pure, Except.pure, h1, h2, and_self, Except.ok.injEq]
        apply u8_eq; rw [ofint_u8_nat _ (by omega), hsub_to, u8_ofNat_toNat (by omega)]
      · have hn2 : (decide (r ≥ (65296 : UInt32)) && decide (r ≤ (65305 : UInt32))) = false := by
          apply Bool.eq_false_iff.mpr; intro ht
          have hp := Bool.and_eq_true_iff.mp ht
          exact h2 ⟨UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1),
                    UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)⟩
        simp [hn1, hn2, h1, h2, pure, Except.pure]
  | true =>
    simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte]
    by_cases h0 : r.toNat = 0x3007 ∨ r.toNat = 0x96F6
    · rcases h0 with h | h
      · have hc : r = (12295 : UInt32) := u32_eq h; subst hc; rfl
      · have hc : r = (38646 : UInt32) := u32_eq h; subst hc; rfl
    · have hn0 : (decide (r = (12295 : UInt32)) || decide (r = (38646 : UInt32))) = false := by
        apply Bool.eq_false_iff.mpr; intro ht; rw [Bool.or_eq_true] at ht
        rcases ht with a | a
        · exact h0 (Or.inl ((u32_eq_const_iff r 12295 (by decide)).mp (of_decide_eq_true a)))
        · exact h0 (Or.inr ((u32_eq_const_iff r 38646 (by decide)).mp (of_decide_eq_true a)))
      simp only [hn0, Bool.false_eq_true, ↓reduceIte, h0]
      by_cases h1 : r.toNat = 0x4E00
      · have hc : r = (19968 : UInt32) := u32_eq h1; subst hc; rfl
      · have hn1 : r ≠ (19968 : UInt32) := fun hc => h1 ((u32_eq_const_iff r 19968 (by decide)).mp hc)
        simp only [hn1, decide_false, Bool.false_eq_true, ↓reduceIte, h1]
        by_cases h2 : r.toNat = 0x4E8C
        · have hc : r = (20108 : UInt32) := u32_eq h2; subst hc; rfl
        · have hn2 : r ≠ (20108 : UInt32) := fun hc => h2 ((u32_eq_const_iff r 20108 (by decide)).mp hc)
          simp only [hn2, decide_false, Bool.false_eq_true, ↓reduceIte, h2]
          by_cases h3 : r.toNat = 0x4E09
          · have hc : r = (19977 : UInt32) := u32_eq h3; subst hc; rfl
          · have hn3 : r ≠ (19977 : UInt32) := fun hc => h3 ((u32_eq_const_iff r 19977 (by decide)).mp hc)
            simp only [hn3, decide_false, Bool.false_eq_true, ↓reduceIte, h3]
            by_cases h4 : r.toNat = 0x56DB
            · have hc : r = (22235 : UInt32) := u32_eq h4; subst hc; rfl
            · have hn4 : r ≠ (22235 : UInt32) := fun hc => h4 ((u32_eq_const_iff r 22235 (by decide)).mp hc)
              simp only [hn4, decide_false, Bool.false_eq_true, ↓reduceIte, h4]
              by_cases h5 : r.toNat = 0x4E94
              · have hc : r = (20116 : UInt32) := u32_eq h5; subst hc; rfl
              · have hn5 : r ≠ (20116 : UInt32) := fun hc => h5 ((u32_eq_const_iff r 20116 (by decide)).mp hc)
                simp only [hn5, decide_false, Bool.false_eq_true, ↓reduceIte, h5]
                by_cases h6 : r.toNat = 0x516D
                · have hc : r = (20845 : UInt32) := u32_eq h6; subst hc; rfl
                · have hn6 : r ≠ (20845 : UInt32) := fun hc => h6 ((u32_eq_const_iff r 20845 (by decide)).mp hc)
                  simp only [hn6, decide_false, Bool.false_eq_true, ↓reduceIte, h6]
                  by_cases h7 : r.toNat = 0x4E03
                  · have hc : r = (19971 : UInt32) := u32_eq h7; subst hc; rfl
                  · have hn7 : r ≠ (19971 : UInt32) := fun hc => h7 ((u32_eq_const_iff r 19971 (by decide)).mp hc)
                    simp only [hn7, decide_false, Bool.false_eq_true, ↓reduceIte, h7]
                    by_cases h8 : r.toNat = 0x516B
                    · have hc : r = (20843 : UInt32) := u32_eq h8; subst hc; rfl
                    · have hn8 : r ≠ (20843 : UInt32) := fun hc => h8 ((u32_eq_const_iff r 20843 (by decide)).mp hc)
                      simp only [hn8, decide_false, Bool.false_eq_true, ↓reduceIte, h8]
                      by_cases h9 : r.toNat = 0x4E5D
                      · have hc : r = (20061 : UInt32) := u32_eq h9; subst hc; rfl
                      · have hn9 : r ≠ (20061 : UInt32) := fun hc => h9 ((u32_eq_const_iff r 20061 (by decide)).mp hc)
                        simp [hn9, h9, pure, Except.pure]

theorem digit_value_ok (r : UInt32) (is_kanji : Bool) :
    digit_value_no_fault r is_kanji := by
  unfold digit_value_no_fault; rw [(digit_value_spec r is_kanji).1]; rfl

-- ============================================================================
-- 7. `advance_lit`: packed hiragana literal matcher
-- ============================================================================

/-- Byte `k` (0-indexed) of a packed little-endian hiragana literal. -/
def specLitByte (lit_packed : UInt64) (k : Nat) : Nat :=
  (lit_packed.toNat / 2 ^ (8 * k)) % 256

/-- Reading span `[i, end_i)` matches packed literal `(lit_packed, lit_len)` with optional voiceless lookahead. -/
def specLit (reading : Array UInt32) (lit_packed : UInt64) (lit_len : Nat)
    (need_voiceless : Bool) (i end_i : Nat) : Prop :=
  1 ≤ lit_len ∧ lit_len ≤ 7 ∧
  i + lit_len ≤ reading.size ∧ reading.size ≤ 64 ∧
  end_i = i + lit_len ∧
  (∀ k, k < lit_len → specHiraEnc (reading[i + k]!) = specLitByte lit_packed k) ∧
  (need_voiceless = true → i + lit_len < reading.size ∧ specVoiceless (reading[i + lit_len]!) = true)

private theorem specLit_dom {reading : Array UInt32} {p : UInt64} {l : Nat} {nv : Bool} {i j : Nat}
    (h : specLit reading p l nv i j) : i < 64 ∧ j ≤ 64 := by
  unfold specLit at h; omega

private theorem advance_lit_loop1_spec (reading : Array UInt32) (lit_packed : UInt64)
    (lit_len i : UInt32)
    (hll : lit_len.toNat ≤ 7) (hib : i.toNat + lit_len.toNat ≤ reading.size) (hsz : reading.size ≤ 64)
    (rem : Nat) (k : UInt32) (hrem : lit_len.toNat - k.toNat = rem) (hkle : k.toNat ≤ lit_len.toNat) :
    ∃ ok' k', advance_lit__loop1 reading lit_packed lit_len i true k = .ok (none, ok', k') ∧
      (ok' = true ↔ ∀ j, k.toNat ≤ j → j < lit_len.toNat → specHiraEnc (reading[i.toNat + j]!) = specLitByte lit_packed j) := by
  induction rem generalizing k with
  | zero =>
    have hge : ¬ (k < lit_len) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨true, k, ?_, ?_⟩
    · unfold advance_lit__loop1; simp [hge, pure, Except.pure]
    · simp only [true_iff]; intro j hj1 hj2; omega
  | succ rem ih =>
    have hlt : k < lit_len := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : advance_lit__loop1_measure reading lit_packed lit_len i true k = .ok ((lit_len.toNat : Int) - (k.toNat : Int)) := rfl
    have hmul : k.toNat * (8 : UInt32).toNat < 4294967296 := by
      have h8 : (8 : UInt32).toNat = 8 := rfl; rw [h8]; omega
    have hmul_to : (k * (8 : UInt32)).toNat = 8 * k.toNat := by
      rw [u32_mul_toNat hmul]; have h8 : (8 : UInt32).toNat = 8 := rfl; rw [h8]; omega
    have hsh := shr_u64_ok lit_packed (8 * k.toNat) (by omega)
    have hadd_ik : i.toNat + k.toNat < 4294967296 := by omega
    have hadd_ik_to : (i + k).toNat = i.toNat + k.toNat := u32_add_toNat hadd_ik
    have hik_lt : i.toNat + k.toNat < reading.size := by omega
    have henc := hira_enc_codepoint_spec (reading[i.toNat + k.toNat]'hik_lt)
    have hwant_to : (raven_ofint_u8 (((UInt64.ofNat (lit_packed.toNat / 2 ^ (8 * k.toNat))) &&& (255 : UInt64)).toNat : Int)).toNat =
        specLitByte lit_packed k.toNat := by
      rw [u64_and_255_to_u8, hsh.2]; rfl
    have hget_bang : reading[i.toNat + k.toNat]! = reading[i.toNat + k.toNat]'hik_lt := by
      simp [hik_lt]
    by_cases hmatch : specHiraEnc (reading[i.toNat + k.toNat]!) = specLitByte lit_packed k.toNat
    · have hEq : UInt8.ofNat (specHiraEnc (reading[i.toNat + k.toNat]'hik_lt)) =
          raven_ofint_u8 (((UInt64.ofNat (lit_packed.toNat / 2 ^ (8 * k.toNat))) &&& (255 : UInt64)).toNat : Int) := by
        apply u8_eq; rw [henc.2, hwant_to, ← hget_bang, hmatch]
      have hk1 : k.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hk1_to : (k + (1 : UInt32)).toNat = k.toNat + 1 := by rw [u32_add_toNat hk1]; rfl
      have hbody : advance_lit__loop1_body reading lit_packed lit_len i true k = .ok (0, none, true, k + 1) := by
        unfold advance_lit__loop1_body
        simp only [bind, Except.bind, pure, Except.pure, u32_mul_ok hmul, hmul_to, hsh.1,
          u32_add_ok hadd_ik, hadd_ik_to, aget_ok_val reading (i.toNat + k.toNat) hik_lt,
          henc.1, hEq, ne_eq, not_true_eq_false, decide_false, Bool.false_eq_true, ↓reduceIte,
          u32_add_ok hk1]
      have hdec : advance_lit__loop1_m reading lit_packed lit_len i true (k + 1) <
                  advance_lit__loop1_m reading lit_packed lit_len i true k := by
        unfold advance_lit__loop1_m advance_lit__loop1_measure; simp only [pure, Except.pure, hk1_to]; omega
      obtain ⟨ok', k', hrec, hiff⟩ := ih (k + 1) (by omega) (by omega)
      refine ⟨ok', k', ?_, ?_⟩
      · unfold advance_lit__loop1
        have hnn : ¬ (((lit_len.toNat : Int) - (k.toNat : Int)) < 0) := by omega
        have hltm : (((lit_len.toNat : Int) - ((k + 1).toNat : Int)) < ((lit_len.toNat : Int) - (k.toNat : Int))) := by
          rw [hk1_to]; omega
        simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
          bind, Except.bind, pure, Except.pure, hnn, hbody, hdec, hrec,
          advance_lit__loop1_measure, hltm, beq_iff_eq, Nat.zero_ne_one]
      · rw [hiff]
        constructor
        · intro hall j hj1 hj2
          by_cases hjk : j = k.toNat
          · subst hjk; exact hmatch
          · exact hall j (by omega) hj2
        · intro hall j hj1 hj2
          exact hall j (by omega) hj2
    · have hNe : UInt8.ofNat (specHiraEnc (reading[i.toNat + k.toNat]'hik_lt)) ≠
          raven_ofint_u8 (((UInt64.ofNat (lit_packed.toNat / 2 ^ (8 * k.toNat))) &&& (255 : UInt64)).toNat : Int) := by
        intro hc
        have htn := congrArg UInt8.toNat hc
        rw [henc.2, hwant_to, ← hget_bang] at htn
        exact hmatch htn
      have hbody : advance_lit__loop1_body reading lit_packed lit_len i true k = .ok (1, none, false, k) := by
        unfold advance_lit__loop1_body
        simp only [bind, Except.bind, pure, Except.pure, u32_mul_ok hmul, hmul_to, hsh.1,
          u32_add_ok hadd_ik, hadd_ik_to, aget_ok_val reading (i.toNat + k.toNat) hik_lt,
          henc.1, hNe, ne_eq, not_false_eq_true, decide_true, ↓reduceIte]
      refine ⟨false, k, ?_, ?_⟩
      · unfold advance_lit__loop1
        have hnn : ¬ (((lit_len.toNat : Int) - (k.toNat : Int)) < 0) := by omega
        simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
      · constructor
        · intro hf; exact False.elim (Bool.false_ne_true hf)
        · intro hall; exact False.elim (hmatch (hall k.toNat (Nat.le_refl _) (by omega)))

private theorem advance_lit_loop0_spec (mask : Mask) (reading : Array UInt32) (lit_packed : UInt64)
    (lit_len : UInt32) (need_voiceless : Bool) (m limit : UInt32)
    (hll1 : 1 ≤ lit_len.toNat) (hll7 : lit_len.toNat ≤ 7)
    (hm : m.toNat = reading.size) (hsz : reading.size ≤ 64)
    (hlim : limit.toNat = m.toNat - lit_len.toNat) (hlm : lit_len.toNat ≤ m.toNat)
    (rem : Nat) (out : Mask) (i : UInt32)
    (hrem : limit.toNat + 1 - i.toNat = rem) (hile : i.toNat ≤ limit.toNat + 1) :
    ∃ out' i', advance_lit__loop0 mask reading lit_packed lit_len need_voiceless out m limit i = .ok (none, out', i') ∧
      ∀ end_i, maskHas out' end_i ↔
        maskHas out end_i ∨
        ∃ p, i.toNat ≤ p ∧ p ≤ limit.toNat ∧ maskHas mask p ∧
          specLit reading lit_packed lit_len.toNat need_voiceless p end_i := by
  induction rem generalizing out i with
  | zero =>
    have hgt : ¬ (i ≤ limit) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
    refine ⟨out, i, ?_, ?_⟩
    · unfold advance_lit__loop0; simp [hgt, pure, Except.pure]
    · intro end_i; constructor
      · intro h; exact Or.inl h
      · rintro (h | ⟨p, hp1, hp2, _⟩); exact h; omega
  | succ rem ih =>
    have hle : i ≤ limit := UInt32.le_iff_toNat_le.mpr (by omega)
    have hmcur : advance_lit__loop0_measure mask reading lit_packed lit_len need_voiceless out m limit i =
        .ok (((limit.toNat : Int) + 1) - (i.toNat : Int)) := rfl
    have hi64 : i.toNat < 64 := by omega
    have hsh_i := shl_u64_one_ok i.toNat hi64
    have hi1 : i.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hi1_to : (i + (1 : UInt32)).toNat = i.toNat + 1 := by rw [u32_add_toNat hi1]; rfl
    have hstep_body : ∃ out1,
        advance_lit__loop0_body mask reading lit_packed lit_len need_voiceless out m limit i =
          .ok (0, none, out1, i + 1) ∧
        (∀ end_i, maskHas out1 end_i ↔
          maskHas out end_i ∨
          (maskHas mask i.toNat ∧ specLit reading lit_packed lit_len.toNat need_voiceless i.toNat end_i)) := by
      by_cases hbit : maskHas mask i.toNat
      · have hne : (mask.lo &&& UInt64.ofNat (2 ^ i.toNat)) ≠ (0 : UInt64) :=
          (maskHas_lo_and_pow_iff mask i.toNat hi64).mpr hbit
        obtain ⟨ok', k', hloop1, hok_iff⟩ :=
          advance_lit_loop1_spec reading lit_packed lit_len i hll7 (by omega) hsz lit_len.toNat 0
            (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
        by_cases hok : ok' = true
        · subst hok
          have hall_k : ∀ k, k < lit_len.toNat → specHiraEnc (reading[i.toNat + k]!) = specLitByte lit_packed k := by
            intro k hk; exact hok_iff.mp rfl k (by have : (0 : UInt32).toNat = 0 := rfl; omega) hk
          have hend_add : i.toNat + lit_len.toNat < 4294967296 := by omega
          have hend_to : (i + lit_len).toNat = i.toNat + lit_len.toNat := u32_add_toNat hend_add
          have ht13 : ∃ b13,
              (if (!need_voiceless) = true then (pure true : Except RavenFault Bool)
               else if decide (i + lit_len < m) = true then
                 (do let x12 ← raven_aget reading ((i + lit_len).toNat : Int); is_voiceless_obstruent x12)
               else pure false) = .ok b13 ∧
              (b13 = true ↔ (need_voiceless = true → i.toNat + lit_len.toNat < reading.size ∧ specVoiceless (reading[i.toNat + lit_len.toNat]!) = true)) := by
            cases need_voiceless with
            | false =>
              refine ⟨true, by simp [pure, Except.pure], by simp⟩
            | true =>
              simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte]
              by_cases hlt_m : i.toNat + lit_len.toNat < reading.size
              · have hlt_u : i + lit_len < m := UInt32.lt_iff_toNat_lt.mpr (by omega)
                have hbang : reading[i.toNat + lit_len.toNat]! = reading[i.toNat + lit_len.toNat]'hlt_m := by
                  simp [hlt_m]
                refine ⟨specVoiceless (reading[i.toNat + lit_len.toNat]'hlt_m), ?_, ?_⟩
                · simp only [hlt_u, decide_true, ↓reduceIte, bind, Except.bind, hend_to,
                    aget_ok_val reading (i.toNat + lit_len.toNat) hlt_m, is_voiceless_obstruent_spec]
                · rw [hbang]; simp [hlt_m]
              · have hng_u : ¬ (i + lit_len < m) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
                refine ⟨false, by simp [hng_u, pure, Except.pure], by simp [hlt_m]⟩
          obtain ⟨b13, hb13_eq, hb13_iff⟩ := ht13
          simp only [bind, Except.bind, pure, Except.pure] at hb13_eq
          by_cases hb13 : b13 = true
          · subst hb13
            have hvl := hb13_iff.mp rfl
            by_cases he64 : i.toNat + lit_len.toNat < 64
            · have he_u : i + lit_len < (64 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (64 : UInt32).toNat = 64 := rfl; omega)
              have hsh_e := shl_u64_one_ok (i.toNat + lit_len.toNat) he64
              refine ⟨{ out with lo := out.lo ||| UInt64.ofNat (2 ^ (i.toNat + lit_len.toNat)) }, ?_, ?_⟩
              · unfold advance_lit__loop0_body
                simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
                  decide_true, ↓reduceIte, hloop1, u32_add_ok hend_add]
                rw [hb13_eq]
                simp only [↓reduceIte, he_u, decide_true, hend_to, hsh_e.1, u32_add_ok hi1]
              · intro end_i
                rw [maskHas_set_lo out (i.toNat + lit_len.toNat) he64 end_i]
                constructor
                · rintro (h | rfl)
                  · exact Or.inl h
                  · exact Or.inr ⟨hbit, hll1, hll7, by omega, hsz, rfl, hall_k, hvl⟩
                · rintro (h | ⟨_, hsp⟩)
                  · exact Or.inl h
                  · exact Or.inr hsp.2.2.2.2.1
            · have heq64 : i.toNat + lit_len.toNat = 64 := by omega
              have hne_u : ¬ (i + lit_len < (64 : UInt32)) := fun h => by
                have := UInt32.lt_iff_toNat_lt.mp h; have : (64 : UInt32).toNat = 64 := rfl; omega
              have heq_u : i + lit_len = (64 : UInt32) := u32_eq (by rw [hend_to, heq64]; rfl)
              refine ⟨{ out with hi := true }, ?_, ?_⟩
              · unfold advance_lit__loop0_body
                simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
                  decide_true, ↓reduceIte, hloop1, u32_add_ok hend_add]
                rw [hb13_eq]
                simp only [↓reduceIte, hne_u, decide_false, Bool.false_eq_true]
                simp only [heq_u, decide_true, ↓reduceIte, u32_add_ok hi1]
              · intro end_i
                rw [maskHas_set_hi out end_i]
                constructor
                · rintro (h | rfl)
                  · exact Or.inl h
                  · exact Or.inr ⟨hbit, hll1, hll7, by omega, hsz, heq64.symm, hall_k, hvl⟩
                · rintro (h | ⟨_, hsp⟩)
                  · exact Or.inl h
                  · exact Or.inr (by rw [hsp.2.2.2.2.1, heq64])
          · have hb13f : b13 = false := Bool.eq_false_iff.mpr hb13
            subst hb13f
            refine ⟨out, ?_, ?_⟩
            · unfold advance_lit__loop0_body
              simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
                decide_true, ↓reduceIte, hloop1, u32_add_ok hend_add]
              rw [hb13_eq]
              simp only [Bool.false_eq_true, ↓reduceIte, u32_add_ok hi1]
            · intro end_i; constructor
              · intro h; exact Or.inl h
              · rintro (h | ⟨_, hsp⟩)
                · exact h
                · exact False.elim (Bool.false_ne_true (hb13_iff.mpr hsp.2.2.2.2.2.2))
        · have hokf : ok' = false := Bool.eq_false_iff.mpr hok
          subst hokf
          refine ⟨out, ?_, ?_⟩
          · unfold advance_lit__loop0_body
            simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
              decide_true, ↓reduceIte, hloop1, Bool.false_eq_true, u32_add_ok hi1]
          · intro end_i; constructor
            · intro h; exact Or.inl h
            · rintro (h | ⟨_, hsp⟩)
              · exact h
              · have ht := hok_iff.mpr (fun j _ hj2 => hsp.2.2.2.2.2.1 j hj2)
                exact False.elim (Bool.false_ne_true ht)
      · have heq0 : (mask.lo &&& UInt64.ofNat (2 ^ i.toNat)) = (0 : UInt64) := by
          by_cases hne : (mask.lo &&& UInt64.ofNat (2 ^ i.toNat)) ≠ (0 : UInt64)
          · exact False.elim (hbit ((maskHas_lo_and_pow_iff mask i.toNat hi64).mp hne))
          · exact Classical.byContradiction hne
        refine ⟨out, ?_, ?_⟩
        · unfold advance_lit__loop0_body
          simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, heq0, ne_eq, not_true_eq_false,
            decide_false, Bool.false_eq_true, ↓reduceIte, u32_add_ok hi1]
        · intro end_i; constructor
          · intro h; exact Or.inl h
          · rintro (h | ⟨hm, _⟩); exact h; exact False.elim (hbit hm)
    obtain ⟨out1, hbody, hout1_iff⟩ := hstep_body
    have hdec : advance_lit__loop0_m mask reading lit_packed lit_len need_voiceless out1 m limit (i + 1) <
                advance_lit__loop0_m mask reading lit_packed lit_len need_voiceless out m limit i := by
      unfold advance_lit__loop0_m advance_lit__loop0_measure; simp only [pure, Except.pure, hi1_to]; omega
    obtain ⟨out', i', hrec, hrec_iff⟩ := ih out1 (i + 1) (by omega) (by omega)
    refine ⟨out', i', ?_, ?_⟩
    · unfold advance_lit__loop0
      have hnn : ¬ ((((limit.toNat : Int) + 1) - (i.toNat : Int)) < 0) := by omega
      have hltm : ((((limit.toNat : Int) + 1) - ((i + 1).toNat : Int)) < (((limit.toNat : Int) + 1) - (i.toNat : Int))) := by
        rw [hi1_to]; omega
      simp only [hle, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
        bind, Except.bind, pure, Except.pure, hnn, hbody, hdec, hrec, advance_lit__loop0_measure, hltm]
    · intro end_i
      rw [hrec_iff end_i, hout1_iff end_i]
      constructor
      · rintro ((h | ⟨hm, hsp⟩) | ⟨p, hp1, hp2, hm, hsp⟩)
        · exact Or.inl h
        · exact Or.inr ⟨i.toNat, Nat.le_refl _, by omega, hm, hsp⟩
        · exact Or.inr ⟨p, by omega, hp2, hm, hsp⟩
      · rintro (h | ⟨p, hp1, hp2, hm, hsp⟩)
        · exact Or.inl (Or.inl h)
        · by_cases hpi : p = i.toNat
          · subst hpi; exact Or.inl (Or.inr ⟨hm, hsp⟩)
          · exact Or.inr ⟨p, by omega, hp2, hm, hsp⟩

theorem advance_lit_spec (mask : Mask) (reading : Array UInt32) (lit_packed : UInt64)
    (lit_len : UInt32) (need_voiceless : Bool)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat) :
    ∃ out, advance_lit mask reading lit_packed lit_len need_voiceless = .ok out ∧
      MaskStep mask out (specLit reading lit_packed lit_len.toNat need_voiceless) := by
  have hsz64 : reading.size ≤ 64 := hsz
  unfold advance_lit
  by_cases h0 : mask.lo = (0 : UInt64) ∨ lit_len = (0 : UInt32) ∨ lit_len > (7 : UInt32)
  · have hg : ((decide (mask.lo = (0 : UInt64)) || decide (lit_len = (0 : UInt32))) || decide (lit_len > (7 : UInt32))) = true := by
      rcases h0 with a | a | a <;> simp [a]
    refine ⟨{ lo := 0, hi := false }, by simp [hg, pure, Except.pure], ?_⟩
    intro end_i
    constructor
    · intro h; exact False.elim (maskHas_empty end_i h)
    · rintro ⟨i, hm, hsp⟩
      unfold specLit at hsp
      rcases h0 with hlo | hll0 | hll7
      · exact False.elim (maskHas_lo_zero mask hlo i (by omega) hm)
      · subst hll0; have : (0 : UInt32).toNat = 0 := rfl; omega
      · have := UInt32.lt_iff_toNat_lt.mp hll7; have : (7 : UInt32).toNat = 7 := rfl; omega
  · have hg : ((decide (mask.lo = (0 : UInt64)) || decide (lit_len = (0 : UInt32))) || decide (lit_len > (7 : UInt32))) = false := by
      apply Bool.eq_false_iff.mpr; intro ht
      simp only [Bool.or_eq_true, decide_eq_true_eq] at ht
      rcases ht with (a | a) | a
      · exact h0 (Or.inl a)
      · exact h0 (Or.inr (Or.inl a))
      · exact h0 (Or.inr (Or.inr a))
    have hll1 : 1 ≤ lit_len.toNat := by
      have hne : lit_len ≠ (0 : UInt32) := fun hc => h0 (Or.inr (Or.inl hc))
      by_cases hz : lit_len.toNat = 0
      · exact False.elim (hne (u32_eq hz))
      · omega
    have hll7 : lit_len.toNat ≤ 7 := by
      have hng : ¬ (lit_len > (7 : UInt32)) := fun hc => h0 (Or.inr (Or.inr hc))
      by_cases hgt : 7 < lit_len.toNat
      · exact False.elim (hng (UInt32.lt_iff_toNat_lt.mpr (by have : (7 : UInt32).toNat = 7 := rfl; omega)))
      · omega
    have hlen_ok := u32_len_ok (n := reading.size) (by omega)
    have hm_to : (UInt32.ofNat reading.size).toNat = reading.size := u32_ofNat_toNat (by omega)
    have hm_le64 : ¬ (UInt32.ofNat reading.size > (64 : UInt32)) := fun h => by
      have := UInt32.lt_iff_toNat_lt.mp h; have : (64 : UInt32).toNat = 64 := rfl; omega
    by_cases hlm : lit_len > UInt32.ofNat reading.size
    · have hlm_n : reading.size < lit_len.toNat := by
        have := UInt32.lt_iff_toNat_lt.mp hlm; omega
      refine ⟨{ lo := 0, hi := false }, ?_, ?_⟩
      · simp [hg, hlen_ok, hm_le64, hlm, bind, Except.bind, pure, Except.pure]
      · intro end_i; constructor
        · intro h; exact False.elim (maskHas_empty end_i h)
        · rintro ⟨i, _, hsp⟩; unfold specLit at hsp; omega
    · have hlm_n : lit_len.toNat ≤ (UInt32.ofNat reading.size).toNat := by
        by_cases hgt : (UInt32.ofNat reading.size).toNat < lit_len.toNat
        · exact False.elim (hlm (UInt32.lt_iff_toNat_lt.mpr hgt))
        · omega
      have hlim_to : (UInt32.ofNat reading.size - lit_len).toNat = (UInt32.ofNat reading.size).toNat - lit_len.toNat :=
        u32_sub_toNat hlm_n
      obtain ⟨out', i', hloop0, hiff⟩ :=
        advance_lit_loop0_spec mask reading lit_packed lit_len need_voiceless (UInt32.ofNat reading.size)
          (UInt32.ofNat reading.size - lit_len)
          hll1 hll7 hm_to hsz64 hlim_to hlm_n ((UInt32.ofNat reading.size - lit_len).toNat + 1)
          { lo := 0, hi := false } 0
          (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
      refine ⟨out', ?_, ?_⟩
      · simp [hg, hlen_ok, hm_le64, hlm, u32_sub_ok hlm_n, hloop0, bind, Except.bind, pure, Except.pure]
      · intro end_i
        rw [hiff end_i]
        constructor
        · rintro (h | ⟨p, _, _, hm, hsp⟩)
          · exact False.elim (maskHas_empty end_i h)
          · exact ⟨p, hm, hsp⟩
        · rintro ⟨p, hm, hsp⟩
          unfold specLit at hsp
          exact Or.inr ⟨p, by have : (0 : UInt32).toNat = 0 := rfl; omega, by omega, hm, hsp⟩

theorem advance_lit_ok (mask : Mask) (reading : Array UInt32) (lit_packed : UInt64)
    (lit_len : UInt32) (need_voiceless : Bool)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat) :
    advance_lit_no_fault mask reading lit_packed lit_len need_voiceless := by
  obtain ⟨out, hok, _⟩ := advance_lit_spec mask reading lit_packed lit_len need_voiceless hsz
  unfold advance_lit_no_fault; rw [hok]; rfl

theorem advance_lit_ok_witness :
    ∃ (_ : Mask) (reading : Array UInt32) (_ : UInt64) (_ : UInt32) (_ : Bool),
      ∃ (_ : reading.size ≤ MAX_READING_RUNES.toNat), True :=
  ⟨{ lo := 0, hi := false }, #[], 0, 0, false, by decide, trivial⟩

-- ============================================================================
-- 8. `match_single_digit`
-- ============================================================================

/-- Independent specification of single-digit Japanese readings (0..=9, optional native readings). -/
def specSingleDigit (d : Nat) (allow_native : Bool) (reading : Array UInt32) (i j : Nat) : Prop :=
  match d with
  | 0 => specLit reading LIT_ZERO 2 false i j ∨ specLit reading LIT_REI 2 false i j ∨ specLit reading LIT_MARU 2 false i j
  | 1 => specLit reading LIT_ICHI 2 false i j ∨ specLit reading LIT_IXTSU 2 true i j ∨
         (allow_native = true ∧ (specLit reading LIT_HITO 2 false i j ∨ specLit reading LIT_HI 1 false i j))
  | 2 => specLit reading LIT_NI 1 false i j ∨
         (allow_native = true ∧ specLit reading LIT_FUTA 2 false i j)
  | 3 => specLit reading LIT_SAN 2 false i j ∨
         (allow_native = true ∧ (specLit reading LIT_MI 1 false i j ∨ specLit reading LIT_MIXTSU 2 true i j))
  | 4 => specLit reading LIT_YON 2 false i j ∨ specLit reading LIT_SHI 1 false i j ∨ specLit reading LIT_YO 1 false i j ∨
         (allow_native = true ∧ specLit reading LIT_YOXTSU 2 true i j)
  | 5 => specLit reading LIT_GO 1 false i j ∨
         (allow_native = true ∧ specLit reading LIT_ITSU 2 false i j)
  | 6 => specLit reading LIT_ROKU 2 false i j ∨ specLit reading LIT_ROXTSU 2 true i j ∨
         (allow_native = true ∧ (specLit reading LIT_MU 1 false i j ∨ specLit reading LIT_MUXTSU 2 true i j))
  | 7 => specLit reading LIT_NANA 2 false i j ∨ specLit reading LIT_SHICHI 2 false i j
  | 8 => specLit reading LIT_HACHI 2 false i j ∨ specLit reading LIT_HAXTSU 2 true i j ∨
         (allow_native = true ∧ (specLit reading LIT_YA 1 false i j ∨ specLit reading LIT_YAXTSU 2 true i j))
  | 9 => specLit reading LIT_KYUU 3 false i j ∨ specLit reading LIT_KU 1 false i j ∨
         (allow_native = true ∧ specLit reading LIT_KOKONO 3 false i j)
  | _ => False

private theorem specSingleDigit_dom {d : Nat} {an : Bool} {reading : Array UInt32} {i j : Nat}
    (h : specSingleDigit d an reading i j) : i < 64 ∧ j ≤ 64 := by
  unfold specSingleDigit at h
  match d with
  | 0 => rcases h with a | a | a <;> exact specLit_dom a
  | 1 => rcases h with a | a | ⟨_, a | a⟩ <;> exact specLit_dom a
  | 2 => rcases h with a | ⟨_, a⟩ <;> exact specLit_dom a
  | 3 => rcases h with a | ⟨_, a | a⟩ <;> exact specLit_dom a
  | 4 => rcases h with a | a | a | ⟨_, a⟩ <;> exact specLit_dom a
  | 5 => rcases h with a | ⟨_, a⟩ <;> exact specLit_dom a
  | 6 => rcases h with a | a | ⟨_, a | a⟩ <;> exact specLit_dom a
  | 7 => rcases h with a | a <;> exact specLit_dom a
  | 8 => rcases h with a | a | ⟨_, a | a⟩ <;> exact specLit_dom a
  | 9 => rcases h with a | a | ⟨_, a⟩ <;> exact specLit_dom a
  | n + 10 => exact False.elim h

theorem match_single_digit_spec (mask : Mask) (d : UInt8) (reading : Array UInt32) (allow_native : Bool)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat) :
    ∃ out, match_single_digit mask d reading allow_native = .ok out ∧
      MaskStep mask out (specSingleDigit d.toNat allow_native reading) := by
  unfold match_single_digit
  by_cases h0 : mask.lo = (0 : UInt64)
  · refine ⟨{ lo := 0, hi := false }, by simp [h0, pure, Except.pure],
      maskStep_of_lo_zero mask _ h0 (fun i j h => (specSingleDigit_dom h).1)⟩
  · simp only [h0, decide_false, Bool.false_eq_true, ↓reduceIte]
    by_cases hd0 : d = (0 : UInt8)
    · subst hd0
      obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_ZERO 2 false hsz; dsimp only [LIT_ZERO] at ha
      obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_REI 2 false hsz; dsimp only [LIT_REI] at hb
      obtain ⟨c, hc, hsc⟩ := advance_lit_spec mask reading LIT_MARU 2 false hsz; dsimp only [LIT_MARU] at hc
      refine ⟨{ lo := (a.lo ||| b.lo) ||| c.lo, hi := (a.hi || b.hi) || c.hi }, ?_, ?_⟩
      · simp [ha, hb, hc, bind, Except.bind, pure, Except.pure]
      · exact maskStep_congr (maskStep_or3 hsa hsb hsc) (fun i j => by
          simp [relOr, specSingleDigit, or_assoc])
    · simp only [hd0, decide_false, Bool.false_eq_true, ↓reduceIte]
      by_cases hd1 : d = (1 : UInt8)
      · subst hd1
        obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_ICHI 2 false hsz; dsimp only [LIT_ICHI] at ha
        obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_IXTSU 2 true hsz; dsimp only [LIT_IXTSU] at hb
        cases allow_native with
        | false =>
          refine ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi }, ?_, ?_⟩
          · simp [ha, hb, bind, Except.bind, pure, Except.pure]
          · exact maskStep_congr (maskStep_or hsa hsb) (fun i j => by
              simp [relOr, specSingleDigit])
        | true =>
          obtain ⟨c, hc, hsc⟩ := advance_lit_spec mask reading LIT_HITO 2 false hsz; dsimp only [LIT_HITO] at hc
          obtain ⟨e, he, hse⟩ := advance_lit_spec mask reading LIT_HI 1 false hsz; dsimp only [LIT_HI] at he
          refine ⟨{ lo := ((a.lo ||| b.lo) ||| c.lo) ||| e.lo, hi := ((a.hi || b.hi) || c.hi) || e.hi }, ?_, ?_⟩
          · simp [ha, hb, hc, he, bind, Except.bind, pure, Except.pure]
          · exact maskStep_congr (maskStep_or4 hsa hsb hsc hse) (fun i j => by
              simp [relOr, specSingleDigit, or_assoc])
      · simp only [hd1, decide_false, Bool.false_eq_true, ↓reduceIte]
        by_cases hd2 : d = (2 : UInt8)
        · subst hd2
          obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_NI 1 false hsz; dsimp only [LIT_NI] at ha
          cases allow_native with
          | false =>
            refine ⟨a, ?_, ?_⟩
            · simp [ha, bind, Except.bind, pure, Except.pure]
            · exact maskStep_congr hsa (fun i j => by simp [specSingleDigit])
          | true =>
            obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_FUTA 2 false hsz; dsimp only [LIT_FUTA] at hb
            refine ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi }, ?_, ?_⟩
            · simp [ha, hb, bind, Except.bind, pure, Except.pure]
            · exact maskStep_congr (maskStep_or hsa hsb) (fun i j => by simp [relOr, specSingleDigit])
        · simp only [hd2, decide_false, Bool.false_eq_true, ↓reduceIte]
          by_cases hd3 : d = (3 : UInt8)
          · subst hd3
            obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_SAN 2 false hsz; dsimp only [LIT_SAN] at ha
            cases allow_native with
            | false =>
              refine ⟨a, ?_, ?_⟩
              · simp [ha, bind, Except.bind, pure, Except.pure]
              · exact maskStep_congr hsa (fun i j => by simp [specSingleDigit])
            | true =>
              obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_MI 1 false hsz; dsimp only [LIT_MI] at hb
              obtain ⟨c, hc, hsc⟩ := advance_lit_spec mask reading LIT_MIXTSU 2 true hsz; dsimp only [LIT_MIXTSU] at hc
              refine ⟨{ lo := (a.lo ||| b.lo) ||| c.lo, hi := (a.hi || b.hi) || c.hi }, ?_, ?_⟩
              · simp [ha, hb, hc, bind, Except.bind, pure, Except.pure]
              · exact maskStep_congr (maskStep_or3 hsa hsb hsc) (fun i j => by
                  simp [relOr, specSingleDigit, or_assoc])
          · simp only [hd3, decide_false, Bool.false_eq_true, ↓reduceIte]
            by_cases hd4 : d = (4 : UInt8)
            · subst hd4
              obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_YON 2 false hsz; dsimp only [LIT_YON] at ha
              obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_SHI 1 false hsz; dsimp only [LIT_SHI] at hb
              obtain ⟨c, hc, hsc⟩ := advance_lit_spec mask reading LIT_YO 1 false hsz; dsimp only [LIT_YO] at hc
              cases allow_native with
              | false =>
                refine ⟨{ lo := (a.lo ||| b.lo) ||| c.lo, hi := (a.hi || b.hi) || c.hi }, ?_, ?_⟩
                · simp [ha, hb, hc, bind, Except.bind, pure, Except.pure]
                · exact maskStep_congr (maskStep_or3 hsa hsb hsc) (fun i j => by
                    simp [relOr, specSingleDigit, or_assoc])
              | true =>
                obtain ⟨e, he, hse⟩ := advance_lit_spec mask reading LIT_YOXTSU 2 true hsz; dsimp only [LIT_YOXTSU] at he
                refine ⟨{ lo := ((a.lo ||| b.lo) ||| c.lo) ||| e.lo, hi := ((a.hi || b.hi) || c.hi) || e.hi }, ?_, ?_⟩
                · simp [ha, hb, hc, he, bind, Except.bind, pure, Except.pure]
                · exact maskStep_congr (maskStep_or4 hsa hsb hsc hse) (fun i j => by
                    simp [relOr, specSingleDigit, or_assoc])
            · simp only [hd4, decide_false, Bool.false_eq_true, ↓reduceIte]
              by_cases hd5 : d = (5 : UInt8)
              · subst hd5
                obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_GO 1 false hsz; dsimp only [LIT_GO] at ha
                cases allow_native with
                | false =>
                  refine ⟨a, ?_, ?_⟩
                  · simp [ha, bind, Except.bind, pure, Except.pure]
                  · exact maskStep_congr hsa (fun i j => by simp [specSingleDigit])
                | true =>
                  obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_ITSU 2 false hsz; dsimp only [LIT_ITSU] at hb
                  refine ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi }, ?_, ?_⟩
                  · simp [ha, hb, bind, Except.bind, pure, Except.pure]
                  · exact maskStep_congr (maskStep_or hsa hsb) (fun i j => by simp [relOr, specSingleDigit])
              · simp only [hd5, decide_false, Bool.false_eq_true, ↓reduceIte]
                by_cases hd6 : d = (6 : UInt8)
                · subst hd6
                  obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_ROKU 2 false hsz; dsimp only [LIT_ROKU] at ha
                  obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_ROXTSU 2 true hsz; dsimp only [LIT_ROXTSU] at hb
                  cases allow_native with
                  | false =>
                    refine ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi }, ?_, ?_⟩
                    · simp [ha, hb, bind, Except.bind, pure, Except.pure]
                    · exact maskStep_congr (maskStep_or hsa hsb) (fun i j => by simp [relOr, specSingleDigit])
                  | true =>
                    obtain ⟨c, hc, hsc⟩ := advance_lit_spec mask reading LIT_MU 1 false hsz; dsimp only [LIT_MU] at hc
                    obtain ⟨e, he, hse⟩ := advance_lit_spec mask reading LIT_MUXTSU 2 true hsz; dsimp only [LIT_MUXTSU] at he
                    refine ⟨{ lo := ((a.lo ||| b.lo) ||| c.lo) ||| e.lo, hi := ((a.hi || b.hi) || c.hi) || e.hi }, ?_, ?_⟩
                    · simp [ha, hb, hc, he, bind, Except.bind, pure, Except.pure]
                    · exact maskStep_congr (maskStep_or4 hsa hsb hsc hse) (fun i j => by
                        simp [relOr, specSingleDigit, or_assoc])
                · simp only [hd6, decide_false, Bool.false_eq_true, ↓reduceIte]
                  by_cases hd7 : d = (7 : UInt8)
                  · subst hd7
                    obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_NANA 2 false hsz; dsimp only [LIT_NANA] at ha
                    obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_SHICHI 2 false hsz; dsimp only [LIT_SHICHI] at hb
                    refine ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi }, ?_, ?_⟩
                    · simp [ha, hb, bind, Except.bind, pure, Except.pure]
                    · exact maskStep_congr (maskStep_or hsa hsb) (fun i j => by simp [relOr, specSingleDigit])
                  · simp only [hd7, decide_false, Bool.false_eq_true, ↓reduceIte]
                    by_cases hd8 : d = (8 : UInt8)
                    · subst hd8
                      obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_HACHI 2 false hsz; dsimp only [LIT_HACHI] at ha
                      obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_HAXTSU 2 true hsz; dsimp only [LIT_HAXTSU] at hb
                      cases allow_native with
                      | false =>
                        refine ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi }, ?_, ?_⟩
                        · simp [ha, hb, bind, Except.bind, pure, Except.pure]
                        · exact maskStep_congr (maskStep_or hsa hsb) (fun i j => by simp [relOr, specSingleDigit])
                      | true =>
                        obtain ⟨c, hc, hsc⟩ := advance_lit_spec mask reading LIT_YA 1 false hsz; dsimp only [LIT_YA] at hc
                        obtain ⟨e, he, hse⟩ := advance_lit_spec mask reading LIT_YAXTSU 2 true hsz; dsimp only [LIT_YAXTSU] at he
                        refine ⟨{ lo := ((a.lo ||| b.lo) ||| c.lo) ||| e.lo, hi := ((a.hi || b.hi) || c.hi) || e.hi }, ?_, ?_⟩
                        · simp [ha, hb, hc, he, bind, Except.bind, pure, Except.pure]
                        · exact maskStep_congr (maskStep_or4 hsa hsb hsc hse) (fun i j => by
                            simp [relOr, specSingleDigit, or_assoc])
                    · simp only [hd8, decide_false, Bool.false_eq_true, ↓reduceIte]
                      by_cases hd9 : d = (9 : UInt8)
                      · subst hd9
                        obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_KYUU 3 false hsz; dsimp only [LIT_KYUU] at ha
                        obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_KU 1 false hsz; dsimp only [LIT_KU] at hb
                        cases allow_native with
                        | false =>
                          refine ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi }, ?_, ?_⟩
                          · simp [ha, hb, bind, Except.bind, pure, Except.pure]
                          · exact maskStep_congr (maskStep_or hsa hsb) (fun i j => by simp [relOr, specSingleDigit])
                        | true =>
                          obtain ⟨c, hc, hsc⟩ := advance_lit_spec mask reading LIT_KOKONO 3 false hsz; dsimp only [LIT_KOKONO] at hc
                          refine ⟨{ lo := (a.lo ||| b.lo) ||| c.lo, hi := (a.hi || b.hi) || c.hi }, ?_, ?_⟩
                          · simp [ha, hb, hc, bind, Except.bind, pure, Except.pure]
                          · exact maskStep_congr (maskStep_or3 hsa hsb hsc) (fun i j => by
                              simp [relOr, specSingleDigit, or_assoc])
                      · simp only [hd9, decide_false, Bool.false_eq_true, ↓reduceIte]
                        have hge10 : 10 ≤ d.toNat := by
                          have hne : ∀ k < 10, d.toNat ≠ k := fun k hk eq => by
                            have hc : d = UInt8.ofNat k := u8_eq (by rw [eq, u8_ofNat_toNat (by omega)])
                            match k with
                            | 0 => exact hd0 hc | 1 => exact hd1 hc | 2 => exact hd2 hc
                            | 3 => exact hd3 hc | 4 => exact hd4 hc | 5 => exact hd5 hc
                            | 6 => exact hd6 hc | 7 => exact hd7 hc | 8 => exact hd8 hc
                            | 9 => exact hd9 hc
                          by_cases hlt : d.toNat < 10
                          · exact False.elim (hne d.toNat hlt rfl)
                          · omega
                        refine ⟨{ lo := 0, hi := false }, rfl, ?_⟩
                        exact maskStep_congr (maskStep_empty mask) (fun i j => by
                          obtain ⟨k, hk⟩ : ∃ k, d.toNat = k + 10 := ⟨d.toNat - 10, by omega⟩
                          rw [hk]; simp [relEmpty, specSingleDigit])

theorem match_single_digit_ok (mask : Mask) (d : UInt8) (reading : Array UInt32) (allow_native : Bool)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat) :
    match_single_digit_no_fault mask d reading allow_native := by
  obtain ⟨out, hok, _⟩ := match_single_digit_spec mask d reading allow_native hsz
  unfold match_single_digit_no_fault; rw [hok]; rfl

theorem match_single_digit_ok_witness :
    ∃ (_ : Mask) (_ : UInt8) (reading : Array UInt32) (_ : Bool),
      ∃ (_ : reading.size ≤ MAX_READING_RUNES.toNat), True :=
  ⟨{ lo := 0, hi := false }, 0, #[], false, by decide, trivial⟩

-- ============================================================================
-- 9. `match_place_digit`
-- ============================================================================

/-- Independent specification of place-prefix digits (2..=9 before 十/百/千/万/億/兆). -/
def specPlaceDigit (d : Nat) (reading : Array UInt32) (i j : Nat) : Prop :=
  match d with
  | 2 => specLit reading LIT_NI 1 false i j
  | 3 => specLit reading LIT_SAN 2 false i j
  | 4 => specLit reading LIT_YON 2 false i j
  | 5 => specLit reading LIT_GO 1 false i j
  | 6 => specLit reading LIT_ROKU 2 false i j
  | 7 => specLit reading LIT_NANA 2 false i j
  | 8 => specLit reading LIT_HACHI 2 false i j
  | 9 => specLit reading LIT_KYUU 3 false i j
  | _ => False

private theorem specPlaceDigit_dom {d : Nat} {reading : Array UInt32} {i j : Nat}
    (h : specPlaceDigit d reading i j) : i < 64 ∧ j ≤ 64 := by
  unfold specPlaceDigit at h
  match d with
  | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 => exact specLit_dom h
  | 0 | 1 | _ + 10 => exact False.elim h

theorem match_place_digit_spec (mask : Mask) (d : UInt8) (reading : Array UInt32)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat) :
    ∃ out, match_place_digit mask d reading = .ok out ∧
      MaskStep mask out (specPlaceDigit d.toNat reading) := by
  unfold match_place_digit
  by_cases h0 : mask.lo = (0 : UInt64)
  · refine ⟨{ lo := 0, hi := false }, by simp [h0, pure, Except.pure],
      maskStep_of_lo_zero mask _ h0 (fun i j h => (specPlaceDigit_dom h).1)⟩
  · simp only [h0, decide_false, Bool.false_eq_true, ↓reduceIte]
    by_cases hd2 : d = (2 : UInt8)
    · subst hd2; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_NI 1 false hsz; dsimp only [LIT_NI] at ha
      exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha, hsa⟩
    · simp only [hd2, decide_false, Bool.false_eq_true, ↓reduceIte]
      by_cases hd3 : d = (3 : UInt8)
      · subst hd3; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_SAN 2 false hsz; dsimp only [LIT_SAN] at ha
        exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha, hsa⟩
      · simp only [hd3, decide_false, Bool.false_eq_true, ↓reduceIte]
        by_cases hd4 : d = (4 : UInt8)
        · subst hd4; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_YON 2 false hsz; dsimp only [LIT_YON] at ha
          exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha, hsa⟩
        · simp only [hd4, decide_false, Bool.false_eq_true, ↓reduceIte]
          by_cases hd5 : d = (5 : UInt8)
          · subst hd5; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_GO 1 false hsz; dsimp only [LIT_GO] at ha
            exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha, hsa⟩
          · simp only [hd5, decide_false, Bool.false_eq_true, ↓reduceIte]
            by_cases hd6 : d = (6 : UInt8)
            · subst hd6; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_ROKU 2 false hsz; dsimp only [LIT_ROKU] at ha
              exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha, hsa⟩
            · simp only [hd6, decide_false, Bool.false_eq_true, ↓reduceIte]
              by_cases hd7 : d = (7 : UInt8)
              · subst hd7; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_NANA 2 false hsz; dsimp only [LIT_NANA] at ha
                exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha, hsa⟩
              · simp only [hd7, decide_false, Bool.false_eq_true, ↓reduceIte]
                by_cases hd8 : d = (8 : UInt8)
                · subst hd8; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_HACHI 2 false hsz; dsimp only [LIT_HACHI] at ha
                  exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha, hsa⟩
                · simp only [hd8, decide_false, Bool.false_eq_true, ↓reduceIte]
                  by_cases hd9 : d = (9 : UInt8)
                  · subst hd9; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_KYUU 3 false hsz; dsimp only [LIT_KYUU] at ha
                    exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha, hsa⟩
                  · simp only [hd9, decide_false, Bool.false_eq_true, ↓reduceIte]
                    refine ⟨{ lo := 0, hi := false }, rfl, ?_⟩
                    exact maskStep_congr (maskStep_empty mask) (fun i j => by
                      have hne : d.toNat < 2 ∨ 10 ≤ d.toNat := by
                        by_cases hlt : 2 ≤ d.toNat ∧ d.toNat ≤ 9
                        · exfalso
                          have hc : d = UInt8.ofNat d.toNat := u8_eq (by rw [u8_ofNat_toNat (by omega)])
                          have hcases : d.toNat = 2 ∨ d.toNat = 3 ∨ d.toNat = 4 ∨ d.toNat = 5 ∨
                              d.toNat = 6 ∨ d.toNat = 7 ∨ d.toNat = 8 ∨ d.toNat = 9 := by omega
                          rcases hcases with hd | hd | hd | hd | hd | hd | hd | hd
                          · exact hd2 (by rw [hc, hd]; rfl)
                          · exact hd3 (by rw [hc, hd]; rfl)
                          · exact hd4 (by rw [hc, hd]; rfl)
                          · exact hd5 (by rw [hc, hd]; rfl)
                          · exact hd6 (by rw [hc, hd]; rfl)
                          · exact hd7 (by rw [hc, hd]; rfl)
                          · exact hd8 (by rw [hc, hd]; rfl)
                          · exact hd9 (by rw [hc, hd]; rfl)
                        · omega
                      rcases hne with hlt2 | hge10
                      · have h01 : d.toNat = 0 ∨ d.toNat = 1 := by omega
                        rcases h01 with hd | hd <;> rw [hd] <;> simp [relEmpty, specPlaceDigit]
                      · obtain ⟨k, hk⟩ : ∃ k, d.toNat = k + 10 := ⟨d.toNat - 10, by omega⟩
                        rw [hk]; simp [relEmpty, specPlaceDigit])

theorem match_place_digit_ok (mask : Mask) (d : UInt8) (reading : Array UInt32)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat) :
    match_place_digit_no_fault mask d reading := by
  obtain ⟨out, hok, _⟩ := match_place_digit_spec mask d reading hsz
  unfold match_place_digit_no_fault; rw [hok]; rfl

theorem match_place_digit_ok_witness :
    ∃ (_ : Mask) (_ : UInt8) (reading : Array UInt32),
      ∃ (_ : reading.size ≤ MAX_READING_RUNES.toNat), True :=
  ⟨{ lo := 0, hi := false }, 0, #[], by decide, trivial⟩

-- ============================================================================
-- 10. `match_group_9999`
-- ============================================================================

def specThousands (th : Nat) (reading : Array UInt32) (i j : Nat) : Prop :=
  if th = 0 then i = j
  else if th = 1 then specLit reading LIT_SEN 2 false i j ∨ specLit reading LIT_ISSEN 4 false i j
  else if th = 3 then specLit reading LIT_SANZEN 4 false i j
  else if th = 8 then specLit reading LIT_HASSEN 4 false i j
  else relSeq (specPlaceDigit th reading) (specLit reading LIT_SEN 2 false) i j

def specHundreds (hu : Nat) (at_end : Bool) (reading : Array UInt32) (i j : Nat) : Prop :=
  if hu = 0 then i = j
  else if hu = 1 then
    specLit reading LIT_HYAKU 3 false i j ∨ specLit reading LIT_IPPYAKU 5 false i j ∨
    (at_end = true ∧ specLit reading LIT_HYAXTSU 3 true i j)
  else if hu = 3 then
    specLit reading LIT_SANBYAKU 5 false i j ∨
    (at_end = true ∧ specLit reading LIT_SANBYAXTSU 5 true i j)
  else if hu = 6 then
    specLit reading LIT_ROPPYAKU 5 false i j ∨
    (at_end = true ∧ specLit reading LIT_ROPPYAXTSU 5 true i j)
  else if hu = 8 then
    specLit reading LIT_HAPPYAKU 5 false i j ∨
    (at_end = true ∧ specLit reading LIT_HAPPYAXTSU 5 true i j)
  else
    relSeq (specPlaceDigit hu reading) (specLit reading LIT_HYAKU 3 false) i j ∨
    (at_end = true ∧ relSeq (specPlaceDigit hu reading) (specLit reading LIT_HYAXTSU 3 true) i j)

def specTens (te n : Nat) (at_end : Bool) (reading : Array UInt32) (i j : Nat) : Prop :=
  if te = 0 then i = j
  else if te = 1 then
    specLit reading LIT_JUU 3 false i j ∨
    (at_end = true ∧ (specLit reading LIT_JUXTSU 3 true i j ∨ specLit reading LIT_JIXTSU 2 true i j ∨
                      (n = 10 ∧ specLit reading LIT_TOO 2 false i j)))
  else
    relSeq (specPlaceDigit te reading) (specLit reading LIT_JUU 3 false) i j ∨
    (at_end = true ∧ (relSeq (specPlaceDigit te reading) (specLit reading LIT_JUXTSU 3 true) i j ∨
                      relSeq (specPlaceDigit te reading) (specLit reading LIT_JIXTSU 2 true) i j))

def specOnes (on n : Nat) (is_final : Bool) (reading : Array UInt32) (i j : Nat) : Prop :=
  if on = 0 then i = j
  else if is_final then specSingleDigit on (decide (n < 10)) reading i j
  else if on = 1 then specLit reading LIT_ICHI 2 false i j ∨ specLit reading LIT_IXTSU 2 true i j
  else if on = 8 then specLit reading LIT_HACHI 2 false i j ∨ specLit reading LIT_HAXTSU 2 true i j
  else specPlaceDigit on reading i j

/-- Independent specification of Japanese positional reading of a 1..=9999 group. -/
def specGroup9999 (n : Nat) (is_final : Bool) (reading : Array UInt32) (i j : Nat) : Prop :=
  1 ≤ n ∧ n ≤ 9999 ∧
  let th := (n / 1000) % 10
  let hu := (n / 100) % 10
  let te := (n / 10) % 10
  let on := n % 10
  relSeq (specThousands th reading)
    (relSeq (specHundreds hu (is_final && decide (te = 0) && decide (on = 0)) reading)
      (relSeq (specTens te n (is_final && decide (on = 0)) reading)
        (specOnes on n is_final reading))) i j

private theorem specThousands_dom {th : Nat} {reading : Array UInt32} {i j : Nat}
    (ht : th > 0) (h : specThousands th reading i j) : i < 64 ∧ j ≤ 64 := by
  unfold specThousands at h
  have h0 : th ≠ 0 := by omega
  simp only [h0, ↓reduceIte] at h
  split at h
  · rcases h with a | a <;> exact specLit_dom a
  · split at h
    · exact specLit_dom h
    · split at h
      · exact specLit_dom h
      · obtain ⟨_, hp, hl⟩ := h; exact ⟨(specPlaceDigit_dom hp).1, (specLit_dom hl).2⟩

private theorem specHundreds_dom {hu : Nat} {ae : Bool} {reading : Array UInt32} {i j : Nat}
    (hh : hu > 0) (h : specHundreds hu ae reading i j) : i < 64 ∧ j ≤ 64 := by
  unfold specHundreds at h
  have h0 : hu ≠ 0 := by omega
  simp only [h0, ↓reduceIte] at h
  split at h
  · rcases h with a | a | ⟨_, a⟩ <;> exact specLit_dom a
  · split at h
    · rcases h with a | ⟨_, a⟩ <;> exact specLit_dom a
    · split at h
      · rcases h with a | ⟨_, a⟩ <;> exact specLit_dom a
      · split at h
        · rcases h with a | ⟨_, a⟩ <;> exact specLit_dom a
        · rcases h with ⟨_, hp, hl⟩ | ⟨_, _, hp, hl⟩ <;> exact ⟨(specPlaceDigit_dom hp).1, (specLit_dom hl).2⟩

private theorem specTens_dom {te n : Nat} {ae : Bool} {reading : Array UInt32} {i j : Nat}
    (ht : te > 0) (h : specTens te n ae reading i j) : i < 64 ∧ j ≤ 64 := by
  unfold specTens at h
  have h0 : te ≠ 0 := by omega
  simp only [h0, ↓reduceIte] at h
  split at h
  · rcases h with a | ⟨_, a | a | ⟨_, a⟩⟩ <;> exact specLit_dom a
  · rcases h with ⟨_, hp, hl⟩ | ⟨_, ⟨_, hp, hl⟩ | ⟨_, hp, hl⟩⟩ <;> exact ⟨(specPlaceDigit_dom hp).1, (specLit_dom hl).2⟩

private theorem specOnes_dom {on n : Nat} {fin : Bool} {reading : Array UInt32} {i j : Nat}
    (ho : on > 0) (h : specOnes on n fin reading i j) : i < 64 ∧ j ≤ 64 := by
  unfold specOnes at h
  have h0 : on ≠ 0 := by omega
  simp only [h0, ↓reduceIte] at h
  split at h
  · exact specSingleDigit_dom h
  · split at h
    · rcases h with a | a <;> exact specLit_dom a
    · split at h
      · rcases h with a | a <;> exact specLit_dom a
      · exact specPlaceDigit_dom h

private theorem specGroup9999_dom {n : Nat} {is_final : Bool} {reading : Array UInt32} {i j : Nat}
    (h : specGroup9999 n is_final reading i j) : i < 64 ∧ j ≤ 64 := by
  obtain ⟨hn1, hn2, m1, hth, m2, hhu, m3, hte, hon⟩ := h
  have hnz : (n / 1000) % 10 > 0 ∨ (n / 100) % 10 > 0 ∨ (n / 10) % 10 > 0 ∨ n % 10 > 0 := by omega
  have hdom_hi : ∀ a b, specOnes (n % 10) n is_final reading a b → (n % 10 > 0 → a < 64 ∧ b ≤ 64) :=
    fun _ _ ho hp => specOnes_dom hp ho
  have hi_lt : i < 64 := by
    by_cases ht : (n / 1000) % 10 > 0
    · exact (specThousands_dom ht hth).1
    · have hteq : (n / 1000) % 10 = 0 := by omega
      unfold specThousands at hth; simp only [hteq, ↓reduceIte] at hth; subst hth
      by_cases hh : (n / 100) % 10 > 0
      · exact (specHundreds_dom hh hhu).1
      · have hheq : (n / 100) % 10 = 0 := by omega
        unfold specHundreds at hhu; simp only [hheq, ↓reduceIte] at hhu; subst hhu
        by_cases hte' : (n / 10) % 10 > 0
        · exact (specTens_dom hte' hte).1
        · have hteeq : (n / 10) % 10 = 0 := by omega
          unfold specTens at hte; simp only [hteeq, ↓reduceIte] at hte; subst hte
          exact (specOnes_dom (by omega) hon).1
  have hj_le : j ≤ 64 := by
    by_cases ho : n % 10 > 0
    · exact (specOnes_dom ho hon).2
    · have hoeq : n % 10 = 0 := by omega
      unfold specOnes at hon; simp only [hoeq, ↓reduceIte] at hon; subst hon
      by_cases hte' : (n / 10) % 10 > 0
      · exact (specTens_dom hte' hte).2
      · have hteeq : (n / 10) % 10 = 0 := by omega
        unfold specTens at hte; simp only [hteeq, ↓reduceIte] at hte; subst hte
        by_cases hh : (n / 100) % 10 > 0
        · exact (specHundreds_dom hh hhu).2
        · have hheq : (n / 100) % 10 = 0 := by omega
          unfold specHundreds at hhu; simp only [hheq, ↓reduceIte] at hhu; subst hhu
          exact (specThousands_dom (by omega) hth).2
  exact ⟨hi_lt, hj_le⟩

private theorem maskHas_zero_all {m : Mask} (hlo : m.lo = 0) (hhi : m.hi = false) (k : Nat) :
    ¬ maskHas m k := by
  unfold maskHas; split
  · simp [hlo]
  · split <;> simp [hhi]

private theorem maskStep_zero_seq {m1 m2 : Mask} {P Q : Nat → Nat → Prop}
    (h1 : MaskStep m1 m2 P) (hlo : m2.lo = 0) (hhi : m2.hi = false) :
    MaskStep m1 { lo := 0, hi := false } (relSeq P Q) := by
  intro end_i
  constructor
  · intro h; exact False.elim (maskHas_empty end_i h)
  · rintro ⟨i, hm1, mid, hp, _⟩
    have hm2 := (h1 mid).mpr ⟨i, hm1, hp⟩
    exact False.elim (maskHas_zero_all hlo hhi mid hm2)

theorem match_group_9999_spec (mask : Mask) (n : UInt64) (is_final : Bool) (reading : Array UInt32)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat) :
    ∃ out, match_group_9999 mask n is_final reading = .ok out ∧
      MaskStep mask out (specGroup9999 n.toNat is_final reading) := by
  unfold match_group_9999
  by_cases h0 : mask.lo = (0 : UInt64) ∨ n = (0 : UInt64) ∨ n > (9999 : UInt64)
  · have hg : ((decide (mask.lo = (0 : UInt64)) || decide (n = (0 : UInt64))) || decide (n > (9999 : UInt64))) = true := by
      rcases h0 with a | a | a <;> simp [a]
    refine ⟨{ lo := 0, hi := false }, by simp [hg, pure, Except.pure], ?_⟩
    intro end_i; constructor
    · intro h; exact False.elim (maskHas_empty end_i h)
    · rintro ⟨i, hm, hsp⟩
      rcases h0 with hlo | hn0 | hn9
      · exact False.elim (maskHas_lo_zero mask hlo i (specGroup9999_dom hsp).1 hm)
      · subst hn0; have : (0 : UInt64).toNat = 0 := rfl; exact absurd hsp.1 (by omega)
      · have := UInt64.lt_iff_toNat_lt.mp hn9; have : (9999 : UInt64).toNat = 9999 := rfl; exact absurd hsp.2.1 (by omega)
  · have hg : ((decide (mask.lo = (0 : UInt64)) || decide (n = (0 : UInt64))) || decide (n > (9999 : UInt64))) = false := by
      apply Bool.eq_false_iff.mpr; intro ht
      simp only [Bool.or_eq_true, decide_eq_true_eq] at ht
      rcases ht with (a | a) | a
      · exact h0 (Or.inl a)
      · exact h0 (Or.inr (Or.inl a))
      · exact h0 (Or.inr (Or.inr a))
    have hn1 : 1 ≤ n.toNat := by
      have hne : n ≠ (0 : UInt64) := fun hc => h0 (Or.inr (Or.inl hc))
      by_cases hz : n.toNat = 0
      · exact False.elim (hne (u64_eq hz))
      · omega
    have hn9 : n.toNat ≤ 9999 := by
      have hng : ¬ (n > (9999 : UInt64)) := fun hc => h0 (Or.inr (Or.inr hc))
      by_cases hgt : 9999 < n.toNat
      · exact False.elim (hng (UInt64.lt_iff_toNat_lt.mpr (by have : (9999 : UInt64).toNat = 9999 := rfl; omega)))
      · omega
    simp only [hg, Bool.false_eq_true, ↓reduceIte]
    generalize hth_def : ((n / (1000 : UInt64)) % (10 : UInt64)) = th
    generalize hhu_def : ((n / (100 : UInt64)) % (10 : UInt64)) = hu
    generalize hte_def : ((n / (10 : UInt64)) % (10 : UInt64)) = te
    generalize hon_def : (n % (10 : UInt64)) = on
    have hth_to : th.toNat = (n.toNat / 1000) % 10 := by rw [← hth_def]; simp [UInt64.toNat_mod, UInt64.toNat_div]
    have hhu_to : hu.toNat = (n.toNat / 100) % 10 := by rw [← hhu_def]; simp [UInt64.toNat_mod, UInt64.toNat_div]
    have hte_to : te.toNat = (n.toNat / 10) % 10 := by rw [← hte_def]; simp [UInt64.toNat_mod, UInt64.toNat_div]
    have hon_to : on.toNat = n.toNat % 10 := by rw [← hon_def]; simp [UInt64.toNat_mod]
    -- Step 1: thousands
    have hstep1 : ∃ cur1 : Mask,
        (if decide (th > (0 : UInt64)) = true then
          if decide (th = (1 : UInt64)) = true then
            (do let a ← advance_lit mask reading (21275 : UInt64) (2 : UInt32) false
                let b ← advance_lit mask reading (1394287364 : UInt64) (4 : UInt32) false
                pure ({ lo := a.lo ||| b.lo, hi := a.hi || b.hi } : Mask))
          else if decide (th = (3 : UInt64)) = true then
            advance_lit mask reading (1394365205 : UInt64) (4 : UInt32) false
          else if decide (th = (8 : UInt64)) = true then
            advance_lit mask reading (1394287407 : UInt64) (4 : UInt32) false
          else
            (do let dm ← match_place_digit mask (raven_ofint_u8 (th.toNat : Int)) reading
                advance_lit dm reading (21275 : UInt64) (2 : UInt32) false)
        else pure mask) = .ok cur1 ∧
        MaskStep mask cur1 (specThousands th.toNat reading) := by
      by_cases hth0 : th > (0 : UInt64)
      · have hth_nz : th.toNat ≠ 0 := by have := UInt64.lt_iff_toNat_lt.mp hth0; have : (0 : UInt64).toNat = 0 := rfl; omega
        simp only [hth0, decide_true, ↓reduceIte]
        by_cases hth1 : th = (1 : UInt64)
        · obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_SEN 2 false hsz; dsimp only [LIT_SEN] at ha
          obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_ISSEN 4 false hsz; dsimp only [LIT_ISSEN] at hb
          refine ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi }, ?_, ?_⟩
          · simp [hth1, ha, hb, bind, Except.bind, pure, Except.pure]
          · rw [hth1]; exact maskStep_congr (maskStep_or hsa hsb) (fun i j => by simp [relOr, specThousands])
        · simp only [hth1, decide_false, Bool.false_eq_true, ↓reduceIte]
          have hth1_n : th.toNat ≠ 1 := fun hc => hth1 (u64_eq hc)
          by_cases hth3 : th = (3 : UInt64)
          · obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_SANZEN 4 false hsz; dsimp only [LIT_SANZEN] at ha
            refine ⟨a, by simp [hth3, ha], ?_⟩
            rw [hth3]; exact maskStep_congr hsa (fun i j => by simp [specThousands])
          · simp only [hth3, decide_false, Bool.false_eq_true, ↓reduceIte]
            have hth3_n : th.toNat ≠ 3 := fun hc => hth3 (u64_eq hc)
            by_cases hth8 : th = (8 : UInt64)
            · obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_HASSEN 4 false hsz; dsimp only [LIT_HASSEN] at ha
              refine ⟨a, by simp [hth8, ha], ?_⟩
              rw [hth8]; exact maskStep_congr hsa (fun i j => by simp [specThousands])
            · simp only [hth8, decide_false, Bool.false_eq_true, ↓reduceIte]
              have hth8_n : th.toNat ≠ 8 := fun hc => hth8 (u64_eq hc)
              obtain ⟨dm, hdm, hsdm⟩ := match_place_digit_spec mask (raven_ofint_u8 (th.toNat : Int)) reading hsz
              obtain ⟨a, ha, hsa⟩ := advance_lit_spec dm reading LIT_SEN 2 false hsz; dsimp only [LIT_SEN] at ha
              have hcast : (raven_ofint_u8 (th.toNat : Int)).toNat = th.toNat := ofint_u8_nat _ (by omega)
              rw [hcast] at hsdm
              refine ⟨a, by simp [hdm, ha, bind, Except.bind], ?_⟩
              exact maskStep_congr (maskStep_seq hsdm hsa) (fun i j => by
                unfold specThousands; simp [hth_nz, hth1_n, hth3_n, hth8_n])
      · have hth_z : th.toNat = 0 := by
          by_cases hp : th.toNat > 0
          · exact False.elim (hth0 (UInt64.lt_iff_toNat_lt.mpr (by have : (0 : UInt64).toNat = 0 := rfl; omega)))
          · omega
        refine ⟨mask, by simp [hth0, pure, Except.pure], ?_⟩
        exact maskStep_congr (maskStep_id mask) (fun i j => by unfold specThousands; simp [hth_z])
    -- Step 2: hundreds (parameterized over any input mask `c1`)
    have hstep2 : ∀ (c1 : Mask), ∃ cur2 : Mask,
        (if decide (hu > (0 : UInt64)) = true then
          let at_end : Bool := (is_final && decide (te = (0 : UInt64))) && decide (on = (0 : UInt64))
          if decide (hu = (1 : UInt64)) = true then
            (do let a ← advance_lit c1 reading (1000242 : UInt64) (3 : UInt32) false
                let b ← advance_lit c1 reading (65551999748 : UInt64) (5 : UInt32) false
                let n0 : Mask := { lo := a.lo ||| b.lo, hi := a.hi || b.hi }
                if at_end then
                  let c ← advance_lit c1 reading (2310962 : UInt64) (3 : UInt32) true
                  pure ({ lo := n0.lo ||| c.lo, hi := n0.hi || c.hi } : Mask)
                else pure n0)
          else if decide (hu = (3 : UInt64)) = true then
            (do let n0 ← advance_lit c1 reading (65551946517 : UInt64) (5 : UInt32) false
                if at_end then
                  let c ← advance_lit c1 reading (151451292437 : UInt64) (5 : UInt32) true
                  pure ({ lo := n0.lo ||| c.lo, hi := n0.hi || c.hi } : Mask)
                else pure n0)
          else if decide (hu = (6 : UInt64)) = true then
            (do let n0 ← advance_lit c1 reading (65551999821 : UInt64) (5 : UInt32) false
                if at_end then
                  let c ← advance_lit c1 reading (151451345741 : UInt64) (5 : UInt32) true
                  pure ({ lo := n0.lo ||| c.lo, hi := n0.hi || c.hi } : Mask)
                else pure n0)
          else if decide (hu = (8 : UInt64)) = true then
            (do let n0 ← advance_lit c1 reading (65551999791 : UInt64) (5 : UInt32) false
                if at_end then
                  let c ← advance_lit c1 reading (151451345711 : UInt64) (5 : UInt32) true
                  pure ({ lo := n0.lo ||| c.lo, hi := n0.hi || c.hi } : Mask)
                else pure n0)
          else
            (do let dm ← match_place_digit c1 (raven_ofint_u8 (hu.toNat : Int)) reading
                let n0 ← advance_lit dm reading (1000242 : UInt64) (3 : UInt32) false
                if at_end then
                  let c ← advance_lit dm reading (2310962 : UInt64) (3 : UInt32) true
                  pure ({ lo := n0.lo ||| c.lo, hi := n0.hi || c.hi } : Mask)
                else pure n0)
        else pure c1) = .ok cur2 ∧
        MaskStep c1 cur2 (specHundreds hu.toNat (is_final && decide (te.toNat = 0) && decide (on.toNat = 0)) reading) := by
      intro c1
      have hae_eq : ((is_final && decide (te = (0 : UInt64))) && decide (on = (0 : UInt64))) =
          (is_final && decide (te.toNat = 0) && decide (on.toNat = 0)) := by
        have hte0 : (te = (0 : UInt64)) ↔ te.toNat = 0 := u64_eq_const_iff te 0 (by decide)
        have hon0 : (on = (0 : UInt64)) ↔ on.toNat = 0 := u64_eq_const_iff on 0 (by decide)
        simp [hte0, hon0]
      generalize hae_def : (is_final && decide (te.toNat = 0) && decide (on.toNat = 0)) = ae
      by_cases hhu0 : hu > (0 : UInt64)
      · have hhu_nz : hu.toNat ≠ 0 := by have := UInt64.lt_iff_toNat_lt.mp hhu0; have : (0 : UInt64).toNat = 0 := rfl; omega
        simp only [hhu0, decide_true, ↓reduceIte, hae_eq, hae_def]
        by_cases hhu1 : hu = (1 : UInt64)
        · obtain ⟨a, ha, hsa⟩ := advance_lit_spec c1 reading LIT_HYAKU 3 false hsz; dsimp only [LIT_HYAKU] at ha
          obtain ⟨b, hb, hsb⟩ := advance_lit_spec c1 reading LIT_IPPYAKU 5 false hsz; dsimp only [LIT_IPPYAKU] at hb
          cases hae : ae with
          | false =>
            refine ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi }, ?_, ?_⟩
            · simp [hhu1, ha, hb, bind, Except.bind, pure, Except.pure]
            · rw [hhu1]; exact maskStep_congr (maskStep_or hsa hsb) (fun i j => by simp [relOr, specHundreds])
          | true =>
            obtain ⟨c, hc, hsc⟩ := advance_lit_spec c1 reading LIT_HYAXTSU 3 true hsz; dsimp only [LIT_HYAXTSU] at hc
            refine ⟨{ lo := (a.lo ||| b.lo) ||| c.lo, hi := (a.hi || b.hi) || c.hi }, ?_, ?_⟩
            · simp [hhu1, ha, hb, hc, bind, Except.bind, pure, Except.pure]
            · rw [hhu1]; exact maskStep_congr (maskStep_or3 hsa hsb hsc) (fun i j => by
                simp [relOr, specHundreds, or_assoc])
        · simp only [hhu1, decide_false, Bool.false_eq_true, ↓reduceIte]
          have hhu1_n : hu.toNat ≠ 1 := fun hc => hhu1 (u64_eq hc)
          by_cases hhu3 : hu = (3 : UInt64)
          · obtain ⟨a, ha, hsa⟩ := advance_lit_spec c1 reading LIT_SANBYAKU 5 false hsz; dsimp only [LIT_SANBYAKU] at ha
            cases hae : ae with
            | false =>
              refine ⟨a, by simp [hhu3, ha, bind, Except.bind, pure, Except.pure], ?_⟩
              rw [hhu3]; exact maskStep_congr hsa (fun i j => by simp [specHundreds])
            | true =>
              obtain ⟨c, hc, hsc⟩ := advance_lit_spec c1 reading LIT_SANBYAXTSU 5 true hsz; dsimp only [LIT_SANBYAXTSU] at hc
              refine ⟨{ lo := a.lo ||| c.lo, hi := a.hi || c.hi },
                by simp [hhu3, ha, hc, bind, Except.bind, pure, Except.pure], ?_⟩
              rw [hhu3]; exact maskStep_congr (maskStep_or hsa hsc) (fun i j => by simp [relOr, specHundreds])
          · simp only [hhu3, decide_false, Bool.false_eq_true, ↓reduceIte]
            have hhu3_n : hu.toNat ≠ 3 := fun hc => hhu3 (u64_eq hc)
            by_cases hhu6 : hu = (6 : UInt64)
            · obtain ⟨a, ha, hsa⟩ := advance_lit_spec c1 reading LIT_ROPPYAKU 5 false hsz; dsimp only [LIT_ROPPYAKU] at ha
              cases hae : ae with
              | false =>
                refine ⟨a, by simp [hhu6, ha, bind, Except.bind, pure, Except.pure], ?_⟩
                rw [hhu6]; exact maskStep_congr hsa (fun i j => by simp [specHundreds])
              | true =>
                obtain ⟨c, hc, hsc⟩ := advance_lit_spec c1 reading LIT_ROPPYAXTSU 5 true hsz; dsimp only [LIT_ROPPYAXTSU] at hc
                refine ⟨{ lo := a.lo ||| c.lo, hi := a.hi || c.hi },
                  by simp [hhu6, ha, hc, bind, Except.bind, pure, Except.pure], ?_⟩
                rw [hhu6]; exact maskStep_congr (maskStep_or hsa hsc) (fun i j => by simp [relOr, specHundreds])
            · simp only [hhu6, decide_false, Bool.false_eq_true, ↓reduceIte]
              have hhu6_n : hu.toNat ≠ 6 := fun hc => hhu6 (u64_eq hc)
              by_cases hhu8 : hu = (8 : UInt64)
              · obtain ⟨a, ha, hsa⟩ := advance_lit_spec c1 reading LIT_HAPPYAKU 5 false hsz; dsimp only [LIT_HAPPYAKU] at ha
                cases hae : ae with
                | false =>
                  refine ⟨a, by simp [hhu8, ha, bind, Except.bind, pure, Except.pure], ?_⟩
                  rw [hhu8]; exact maskStep_congr hsa (fun i j => by simp [specHundreds])
                | true =>
                  obtain ⟨c, hc, hsc⟩ := advance_lit_spec c1 reading LIT_HAPPYAXTSU 5 true hsz; dsimp only [LIT_HAPPYAXTSU] at hc
                  refine ⟨{ lo := a.lo ||| c.lo, hi := a.hi || c.hi },
                    by simp [hhu8, ha, hc, bind, Except.bind, pure, Except.pure], ?_⟩
                  rw [hhu8]; exact maskStep_congr (maskStep_or hsa hsc) (fun i j => by simp [relOr, specHundreds])
              · simp only [hhu8, decide_false, Bool.false_eq_true, ↓reduceIte]
                have hhu8_n : hu.toNat ≠ 8 := fun hc => hhu8 (u64_eq hc)
                obtain ⟨dm, hdm, hsdm⟩ := match_place_digit_spec c1 (raven_ofint_u8 (hu.toNat : Int)) reading hsz
                obtain ⟨a, ha, hsa⟩ := advance_lit_spec dm reading LIT_HYAKU 3 false hsz; dsimp only [LIT_HYAKU] at ha
                have hcast : (raven_ofint_u8 (hu.toNat : Int)).toNat = hu.toNat := ofint_u8_nat _ (by omega)
                rw [hcast] at hsdm
                cases hae : ae with
                | false =>
                  refine ⟨a, by simp [hdm, ha, bind, Except.bind, pure, Except.pure], ?_⟩
                  exact maskStep_congr (maskStep_seq hsdm hsa) (fun i j => by
                    unfold specHundreds; simp [hhu_nz, hhu1_n, hhu3_n, hhu6_n, hhu8_n])
                | true =>
                  obtain ⟨c, hc, hsc⟩ := advance_lit_spec dm reading LIT_HYAXTSU 3 true hsz; dsimp only [LIT_HYAXTSU] at hc
                  refine ⟨{ lo := a.lo ||| c.lo, hi := a.hi || c.hi },
                    by simp [hdm, ha, hc, bind, Except.bind, pure, Except.pure], ?_⟩
                  exact maskStep_congr (maskStep_or (maskStep_seq hsdm hsa) (maskStep_seq hsdm hsc)) (fun i j => by
                    unfold specHundreds; simp [relOr, hhu_nz, hhu1_n, hhu3_n, hhu6_n, hhu8_n])
      · have hhu_z : hu.toNat = 0 := by
          by_cases hp : hu.toNat > 0
          · exact False.elim (hhu0 (UInt64.lt_iff_toNat_lt.mpr (by have : (0 : UInt64).toNat = 0 := rfl; omega)))
          · omega
        refine ⟨c1, by simp [hhu0, pure, Except.pure], ?_⟩
        exact maskStep_congr (maskStep_id c1) (fun i j => by unfold specHundreds; simp [hhu_z])
    -- Step 3: tens (parameterized over any input mask `c2`)
    have hstep3 : ∀ (c2 : Mask), ∃ cur3 : Mask,
        (if decide (te > (0 : UInt64)) = true then
          let at_end : Bool := is_final && decide (on = (0 : UInt64))
          if decide (te = (1 : UInt64)) = true then
            (do let n0 ← advance_lit c2 reading (410904 : UInt64) (3 : UInt32) false
                if at_end then
                  let a ← advance_lit c2 reading (2311448 : UInt64) (3 : UInt32) true
                  let b ← advance_lit c2 reading (8984 : UInt64) (2 : UInt32) true
                  let n1 : Mask := { lo := (n0.lo ||| a.lo) ||| b.lo, hi := (n0.hi || a.hi) || b.hi }
                  if decide (n = (10 : UInt64)) = true then
                    let c ← advance_lit c2 reading (2600 : UInt64) (2 : UInt32) false
                    pure ({ lo := n1.lo ||| c.lo, hi := n1.hi || c.hi } : Mask)
                  else pure n1
                else pure n0)
          else
            (do let dm ← match_place_digit c2 (raven_ofint_u8 (te.toNat : Int)) reading
                let n0 ← advance_lit dm reading (410904 : UInt64) (3 : UInt32) false
                if at_end then
                  let a ← advance_lit dm reading (2311448 : UInt64) (3 : UInt32) true
                  let b ← advance_lit dm reading (8984 : UInt64) (2 : UInt32) true
                  pure ({ lo := (n0.lo ||| a.lo) ||| b.lo, hi := (n0.hi || a.hi) || b.hi } : Mask)
                else pure n0)
        else pure c2) = .ok cur3 ∧
        MaskStep c2 cur3 (specTens te.toNat n.toNat (is_final && decide (on.toNat = 0)) reading) := by
      intro c2
      have hae_eq : (is_final && decide (on = (0 : UInt64))) = (is_final && decide (on.toNat = 0)) := by
        have hon0 : (on = (0 : UInt64)) ↔ on.toNat = 0 := u64_eq_const_iff on 0 (by decide)
        simp [hon0]
      generalize hae_def : (is_final && decide (on.toNat = 0)) = ae
      by_cases hte0 : te > (0 : UInt64)
      · have hte_nz : te.toNat ≠ 0 := by have := UInt64.lt_iff_toNat_lt.mp hte0; have : (0 : UInt64).toNat = 0 := rfl; omega
        simp only [hte0, decide_true, ↓reduceIte, hae_eq, hae_def]
        by_cases hte1 : te = (1 : UInt64)
        · obtain ⟨n0, hn0, hsn0⟩ := advance_lit_spec c2 reading LIT_JUU 3 false hsz; dsimp only [LIT_JUU] at hn0
          cases hae : ae with
          | false =>
            refine ⟨n0, by simp [hte1, hn0, bind, Except.bind, pure, Except.pure], ?_⟩
            rw [hte1]; exact maskStep_congr hsn0 (fun i j => by simp [specTens])
          | true =>
            obtain ⟨a, ha, hsa⟩ := advance_lit_spec c2 reading LIT_JUXTSU 3 true hsz; dsimp only [LIT_JUXTSU] at ha
            obtain ⟨b, hb, hsb⟩ := advance_lit_spec c2 reading LIT_JIXTSU 2 true hsz; dsimp only [LIT_JIXTSU] at hb
            by_cases hn10 : n = (10 : UInt64)
            · obtain ⟨c, hc, hsc⟩ := advance_lit_spec c2 reading LIT_TOO 2 false hsz; dsimp only [LIT_TOO] at hc
              refine ⟨{ lo := ((n0.lo ||| a.lo) ||| b.lo) ||| c.lo, hi := ((n0.hi || a.hi) || b.hi) || c.hi },
                by simp [hte1, hn0, ha, hb, hn10, hc,
                         bind, Except.bind, pure, Except.pure], ?_⟩
              rw [hte1, hn10]
              exact maskStep_congr (maskStep_or4 hsn0 hsa hsb hsc) (fun i j => by
                simp [relOr, specTens, or_assoc])
            · have hn10_n : n.toNat ≠ 10 := fun hc => hn10 (u64_eq hc)
              refine ⟨{ lo := (n0.lo ||| a.lo) ||| b.lo, hi := (n0.hi || a.hi) || b.hi },
                by simp [hte1, hn0, ha, hb, hn10,
                         bind, Except.bind, pure, Except.pure], ?_⟩
              rw [hte1]
              exact maskStep_congr (maskStep_or3 hsn0 hsa hsb) (fun i j => by
                simp [relOr, specTens, hn10_n, or_assoc])
        · simp only [hte1, decide_false, Bool.false_eq_true, ↓reduceIte]
          have hte1_n : te.toNat ≠ 1 := fun hc => hte1 (u64_eq hc)
          obtain ⟨dm, hdm, hsdm⟩ := match_place_digit_spec c2 (raven_ofint_u8 (te.toNat : Int)) reading hsz
          obtain ⟨n0, hn0, hsn0⟩ := advance_lit_spec dm reading LIT_JUU 3 false hsz; dsimp only [LIT_JUU] at hn0
          have hcast : (raven_ofint_u8 (te.toNat : Int)).toNat = te.toNat := ofint_u8_nat _ (by omega)
          rw [hcast] at hsdm
          cases hae : ae with
          | false =>
            refine ⟨n0, by simp [hdm, hn0, bind, Except.bind, pure, Except.pure], ?_⟩
            exact maskStep_congr (maskStep_seq hsdm hsn0) (fun i j => by
              unfold specTens; simp [hte_nz, hte1_n])
          | true =>
            obtain ⟨a, ha, hsa⟩ := advance_lit_spec dm reading LIT_JUXTSU 3 true hsz; dsimp only [LIT_JUXTSU] at ha
            obtain ⟨b, hb, hsb⟩ := advance_lit_spec dm reading LIT_JIXTSU 2 true hsz; dsimp only [LIT_JIXTSU] at hb
            refine ⟨{ lo := (n0.lo ||| a.lo) ||| b.lo, hi := (n0.hi || a.hi) || b.hi },
              by simp [hdm, hn0, ha, hb, bind, Except.bind, pure, Except.pure], ?_⟩
            exact maskStep_congr
              (maskStep_or3 (maskStep_seq hsdm hsn0) (maskStep_seq hsdm hsa) (maskStep_seq hsdm hsb))
              (fun i j => by unfold specTens; simp [relOr, hte_nz, hte1_n, or_assoc])
      · have hte_z : te.toNat = 0 := by
          by_cases hp : te.toNat > 0
          · exact False.elim (hte0 (UInt64.lt_iff_toNat_lt.mpr (by have : (0 : UInt64).toNat = 0 := rfl; omega)))
          · omega
        refine ⟨c2, by simp [hte0, pure, Except.pure], ?_⟩
        exact maskStep_congr (maskStep_id c2) (fun i j => by unfold specTens; simp [hte_z])
    -- Step 4: ones (parameterized over any input mask `c3`)
    have hstep4 : ∀ (c3 : Mask), ∃ cur4 : Mask,
        (if decide (on > (0 : UInt64)) = true then
          if is_final = true then
            match_single_digit c3 (raven_ofint_u8 (on.toNat : Int)) reading (decide (n < (10 : UInt64)))
          else if decide (on = (1 : UInt64)) = true then
            (do let a ← advance_lit c3 reading (8452 : UInt64) (2 : UInt32) false
                let b ← advance_lit c3 reading (8964 : UInt64) (2 : UInt32) true
                pure ({ lo := a.lo ||| b.lo, hi := a.hi || b.hi } : Mask))
          else if decide (on = (8 : UInt64)) = true then
            (do let a ← advance_lit c3 reading (8495 : UInt64) (2 : UInt32) false
                let b ← advance_lit c3 reading (9007 : UInt64) (2 : UInt32) true
                pure ({ lo := a.lo ||| b.lo, hi := a.hi || b.hi } : Mask))
          else
            match_place_digit c3 (raven_ofint_u8 (on.toNat : Int)) reading
        else pure c3) = .ok cur4 ∧
        MaskStep c3 cur4 (specOnes on.toNat n.toNat is_final reading) := by
      intro c3
      by_cases hon0 : on > (0 : UInt64)
      · have hon_nz : on.toNat ≠ 0 := by have := UInt64.lt_iff_toNat_lt.mp hon0; have : (0 : UInt64).toNat = 0 := rfl; omega
        simp only [hon0, decide_true, ↓reduceIte]
        cases is_final with
        | true =>
          have hnlt : decide (n < (10 : UInt64)) = decide (n.toNat < 10) := by
            have : (n < (10 : UInt64)) ↔ n.toNat < 10 := UInt64.lt_iff_toNat_lt
            simp [this]
          obtain ⟨a, ha, hsa⟩ := match_single_digit_spec c3 (raven_ofint_u8 (on.toNat : Int)) reading (decide (n < (10 : UInt64))) hsz
          have hcast : (raven_ofint_u8 (on.toNat : Int)).toNat = on.toNat := ofint_u8_nat _ (by omega)
          rw [hcast, hnlt] at hsa
          refine ⟨a, by simp [ha], ?_⟩
          exact maskStep_congr hsa (fun i j => by unfold specOnes; simp [hon_nz])
        | false =>
          simp only [Bool.false_eq_true, ↓reduceIte]
          by_cases hon1 : on = (1 : UInt64)
          · obtain ⟨a, ha, hsa⟩ := advance_lit_spec c3 reading LIT_ICHI 2 false hsz; dsimp only [LIT_ICHI] at ha
            obtain ⟨b, hb, hsb⟩ := advance_lit_spec c3 reading LIT_IXTSU 2 true hsz; dsimp only [LIT_IXTSU] at hb
            refine ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi },
              by simp [hon1, ha, hb, bind, Except.bind, pure, Except.pure], ?_⟩
            rw [hon1]; exact maskStep_congr (maskStep_or hsa hsb) (fun i j => by simp [relOr, specOnes])
          · simp only [hon1, decide_false, Bool.false_eq_true, ↓reduceIte]
            have hon1_n : on.toNat ≠ 1 := fun hc => hon1 (u64_eq hc)
            by_cases hon8 : on = (8 : UInt64)
            · obtain ⟨a, ha, hsa⟩ := advance_lit_spec c3 reading LIT_HACHI 2 false hsz; dsimp only [LIT_HACHI] at ha
              obtain ⟨b, hb, hsb⟩ := advance_lit_spec c3 reading LIT_HAXTSU 2 true hsz; dsimp only [LIT_HAXTSU] at hb
              refine ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi },
                by simp [hon8, ha, hb, bind, Except.bind, pure, Except.pure], ?_⟩
              rw [hon8]; exact maskStep_congr (maskStep_or hsa hsb) (fun i j => by simp [relOr, specOnes])
            · simp only [hon8, decide_false, Bool.false_eq_true, ↓reduceIte]
              have hon8_n : on.toNat ≠ 8 := fun hc => hon8 (u64_eq hc)
              obtain ⟨a, ha, hsa⟩ := match_place_digit_spec c3 (raven_ofint_u8 (on.toNat : Int)) reading hsz
              have hcast : (raven_ofint_u8 (on.toNat : Int)).toNat = on.toNat := ofint_u8_nat _ (by omega)
              rw [hcast] at hsa
              refine ⟨a, by simp [ha], ?_⟩
              exact maskStep_congr hsa (fun i j => by unfold specOnes; simp [hon_nz, hon1_n, hon8_n])
      · have hon_z : on.toNat = 0 := by
          by_cases hp : on.toNat > 0
          · exact False.elim (hon0 (UInt64.lt_iff_toNat_lt.mpr (by have : (0 : UInt64).toNat = 0 := rfl; omega)))
          · omega
        refine ⟨c3, by simp [hon0, pure, Except.pure], ?_⟩
        exact maskStep_congr (maskStep_id c3) (fun i j => by unfold specOnes; simp [hon_z])
    -- CPS evaluation lemmas matching Lean's `do` desugaring (one stage at a time, no exponential blowup)
    let empty : Mask := { lo := (0 : UInt64), hi := false }
    let stage4 (cur : Mask) : Except RavenFault Mask := do
      let mut cur := cur
      if (decide (on > (0 : UInt64))) then
        if is_final then
          let t10 ← (_root_.Verify.match_single_digit cur (raven_ofint_u8 (on.toNat : Int)) reading (decide (n < (10 : UInt64))))
          cur := t10
        else
          if (decide (on = (1 : UInt64))) then
            let mut a_32 : Mask ← (_root_.Verify.advance_lit cur reading (8452 : UInt64) (2 : UInt32) false)
            let mut b_33 : Mask ← (_root_.Verify.advance_lit cur reading (8964 : UInt64) (2 : UInt32) true)
            cur := ({ lo := (a_32.lo ||| b_33.lo), hi := (a_32.hi || b_33.hi) } : Mask)
          else
            if (decide (on = (8 : UInt64))) then
              let mut a_34 : Mask ← (_root_.Verify.advance_lit cur reading (8495 : UInt64) (2 : UInt32) false)
              let mut b_35 : Mask ← (_root_.Verify.advance_lit cur reading (9007 : UInt64) (2 : UInt32) true)
              cur := ({ lo := (a_34.lo ||| b_35.lo), hi := (a_34.hi || b_35.hi) } : Mask)
            else
              let t11 ← (_root_.Verify.match_place_digit cur (raven_ofint_u8 (on.toNat : Int)) reading)
              cur := t11
      return cur
    let stage3 (cur : Mask) (k : Mask → Except RavenFault Mask) : Except RavenFault Mask := do
      let mut cur := cur
      if (decide (te > (0 : UInt64))) then
        let mut at_end_24 : Bool := (is_final && (decide (on = (0 : UInt64))))
        let mut nxt_25 : Mask := empty
        if (decide (te = (1 : UInt64))) then
          let t8 ← (_root_.Verify.advance_lit cur reading (410904 : UInt64) (3 : UInt32) false)
          nxt_25 := t8
          if at_end_24 then
            let mut a_26 : Mask ← (_root_.Verify.advance_lit cur reading (2311448 : UInt64) (3 : UInt32) true)
            let mut b_27 : Mask ← (_root_.Verify.advance_lit cur reading (8984 : UInt64) (2 : UInt32) true)
            nxt_25 := ({ lo := ((nxt_25.lo ||| a_26.lo) ||| b_27.lo), hi := ((nxt_25.hi || a_26.hi) || b_27.hi) } : Mask)
            if (decide (n = (10 : UInt64))) then
              let mut c_28 : Mask ← (_root_.Verify.advance_lit cur reading (2600 : UInt64) (2 : UInt32) false)
              nxt_25 := ({ lo := (nxt_25.lo ||| c_28.lo), hi := (nxt_25.hi || c_28.hi) } : Mask)
        else
          let mut dm_29 : Mask ← (_root_.Verify.match_place_digit cur (raven_ofint_u8 (te.toNat : Int)) reading)
          let t9 ← (_root_.Verify.advance_lit dm_29 reading (410904 : UInt64) (3 : UInt32) false)
          nxt_25 := t9
          if at_end_24 then
            let mut a_30 : Mask ← (_root_.Verify.advance_lit dm_29 reading (2311448 : UInt64) (3 : UInt32) true)
            let mut b_31 : Mask ← (_root_.Verify.advance_lit dm_29 reading (8984 : UInt64) (2 : UInt32) true)
            nxt_25 := ({ lo := ((nxt_25.lo ||| a_30.lo) ||| b_31.lo), hi := ((nxt_25.hi || a_30.hi) || b_31.hi) } : Mask)
        cur := nxt_25
        if ((decide (cur.lo = (0 : UInt64))) && (!cur.hi)) then
          return empty
      k cur
    let stage2 (cur : Mask) (k : Mask → Except RavenFault Mask) : Except RavenFault Mask := do
      let mut cur := cur
      if (decide (hu > (0 : UInt64))) then
        let mut at_end : Bool := ((is_final && (decide (te = (0 : UInt64)))) && (decide (on = (0 : UInt64))))
        let mut nxt_15 : Mask := empty
        if (decide (hu = (1 : UInt64))) then
          let mut a_16 : Mask ← (_root_.Verify.advance_lit cur reading (1000242 : UInt64) (3 : UInt32) false)
          let mut b_17 : Mask ← (_root_.Verify.advance_lit cur reading (65551999748 : UInt64) (5 : UInt32) false)
          nxt_15 := ({ lo := (a_16.lo ||| b_17.lo), hi := (a_16.hi || b_17.hi) } : Mask)
          if at_end then
            let mut c : Mask ← (_root_.Verify.advance_lit cur reading (2310962 : UInt64) (3 : UInt32) true)
            nxt_15 := ({ lo := (nxt_15.lo ||| c.lo), hi := (nxt_15.hi || c.hi) } : Mask)
        else
          if (decide (hu = (3 : UInt64))) then
            let t4 ← (_root_.Verify.advance_lit cur reading (65551946517 : UInt64) (5 : UInt32) false)
            nxt_15 := t4
            if at_end then
              let mut c_19 : Mask ← (_root_.Verify.advance_lit cur reading (151451292437 : UInt64) (5 : UInt32) true)
              nxt_15 := ({ lo := (nxt_15.lo ||| c_19.lo), hi := (nxt_15.hi || c_19.hi) } : Mask)
          else
            if (decide (hu = (6 : UInt64))) then
              let t5 ← (_root_.Verify.advance_lit cur reading (65551999821 : UInt64) (5 : UInt32) false)
              nxt_15 := t5
              if at_end then
                let mut c_20 : Mask ← (_root_.Verify.advance_lit cur reading (151451345741 : UInt64) (5 : UInt32) true)
                nxt_15 := ({ lo := (nxt_15.lo ||| c_20.lo), hi := (nxt_15.hi || c_20.hi) } : Mask)
            else
              if (decide (hu = (8 : UInt64))) then
                let t6 ← (_root_.Verify.advance_lit cur reading (65551999791 : UInt64) (5 : UInt32) false)
                nxt_15 := t6
                if at_end then
                  let mut c_21 : Mask ← (_root_.Verify.advance_lit cur reading (151451345711 : UInt64) (5 : UInt32) true)
                  nxt_15 := ({ lo := (nxt_15.lo ||| c_21.lo), hi := (nxt_15.hi || c_21.hi) } : Mask)
              else
                let mut dm_22 : Mask ← (_root_.Verify.match_place_digit cur (raven_ofint_u8 (hu.toNat : Int)) reading)
                let t7 ← (_root_.Verify.advance_lit dm_22 reading (1000242 : UInt64) (3 : UInt32) false)
                nxt_15 := t7
                if at_end then
                  let mut c_23 : Mask ← (_root_.Verify.advance_lit dm_22 reading (2310962 : UInt64) (3 : UInt32) true)
                  nxt_15 := ({ lo := (nxt_15.lo ||| c_23.lo), hi := (nxt_15.hi || c_23.hi) } : Mask)
        cur := nxt_15
        if ((decide (cur.lo = (0 : UInt64))) && (!cur.hi)) then
          return empty
      k cur
    let stage1 (cur : Mask) (k : Mask → Except RavenFault Mask) : Except RavenFault Mask := do
      let mut cur := cur
      if (decide (th > (0 : UInt64))) then
        let mut nxt : Mask := empty
        if (decide (th = (1 : UInt64))) then
          let mut a : Mask ← (_root_.Verify.advance_lit cur reading (21275 : UInt64) (2 : UInt32) false)
          let mut b : Mask ← (_root_.Verify.advance_lit cur reading (1394287364 : UInt64) (4 : UInt32) false)
          nxt := ({ lo := (a.lo ||| b.lo), hi := (a.hi || b.hi) } : Mask)
        else
          if (decide (th = (3 : UInt64))) then
            let t1 ← (_root_.Verify.advance_lit cur reading (1394365205 : UInt64) (4 : UInt32) false)
            nxt := t1
          else
            if (decide (th = (8 : UInt64))) then
              let t2 ← (_root_.Verify.advance_lit cur reading (1394287407 : UInt64) (4 : UInt32) false)
              nxt := t2
            else
              let mut dm : Mask ← (_root_.Verify.match_place_digit cur (raven_ofint_u8 (th.toNat : Int)) reading)
              let t3 ← (_root_.Verify.advance_lit dm reading (21275 : UInt64) (2 : UInt32) false)
              nxt := t3
        cur := nxt
        if ((decide (cur.lo = (0 : UInt64))) && (!cur.hi)) then
          return empty
      k cur
    have hs1_cps : ∀ (c1 : Mask) (k : Mask → Except RavenFault Mask),
        (if decide (th > (0 : UInt64)) = true then
          if decide (th = (1 : UInt64)) = true then
            (do let a ← advance_lit mask reading (21275 : UInt64) (2 : UInt32) false
                let b ← advance_lit mask reading (1394287364 : UInt64) (4 : UInt32) false
                pure ({ lo := a.lo ||| b.lo, hi := a.hi || b.hi } : Mask))
          else if decide (th = (3 : UInt64)) = true then
            advance_lit mask reading (1394365205 : UInt64) (4 : UInt32) false
          else if decide (th = (8 : UInt64)) = true then
            advance_lit mask reading (1394287407 : UInt64) (4 : UInt32) false
          else
            (do let dm ← match_place_digit mask (raven_ofint_u8 (th.toNat : Int)) reading
                advance_lit dm reading (21275 : UInt64) (2 : UInt32) false)
        else pure mask) = .ok c1 →
        stage1 mask k =
          if decide (th > (0 : UInt64)) = true ∧ decide (c1.lo = (0 : UInt64)) = true ∧ c1.hi = false then
            pure empty
          else k c1 := by
      intro c1 k hc1
      dsimp only [stage1]
      by_cases hth0 : th > (0 : UInt64)
      · simp only [hth0, decide_true, ↓reduceIte] at hc1 ⊢
        by_cases h1 : th = (1 : UInt64)
        · simp only [h1, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc1 ⊢
          cases ha : advance_lit mask reading (21275 : UInt64) (2 : UInt32) false with
          | error e => simp [ha] at hc1
          | ok a =>
            cases hb : advance_lit mask reading (1394287364 : UInt64) (4 : UInt32) false with
            | error e => simp [ha, hb] at hc1
            | ok b =>
              simp only [ha, hb, Except.ok.injEq] at hc1 ⊢; subst hc1
              cases hc_lo : decide ((a.lo ||| b.lo) = (0 : UInt64)) <;> cases hc_hi : (a.hi || b.hi) <;> simp
        · simp only [h1, decide_false, Bool.false_eq_true, ↓reduceIte] at hc1 ⊢
          by_cases h3 : th = (3 : UInt64)
          · simp only [h3, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc1 ⊢
            rw [hc1]; dsimp only; cases hc_lo : decide (c1.lo = (0 : UInt64)) <;> cases hc_hi : c1.hi <;> simp
          · simp only [h3, decide_false, Bool.false_eq_true, ↓reduceIte] at hc1 ⊢
            by_cases h8 : th = (8 : UInt64)
            · simp only [h8, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc1 ⊢
              rw [hc1]; dsimp only; cases hc_lo : decide (c1.lo = (0 : UInt64)) <;> cases hc_hi : c1.hi <;> simp
            · simp only [h8, decide_false, Bool.false_eq_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc1 ⊢
              cases hdm : match_place_digit mask (raven_ofint_u8 (th.toNat : Int)) reading with
              | error e => simp [hdm] at hc1
              | ok dm =>
                simp only [hdm] at hc1 ⊢
                rw [hc1]; dsimp only; cases hc_lo : decide (c1.lo = (0 : UInt64)) <;> cases hc_hi : c1.hi <;> simp
      · simp only [hth0, decide_false, Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq, false_and] at hc1 ⊢
        subst hc1; rfl
    have hs2_cps : ∀ (c1 c2 : Mask) (k : Mask → Except RavenFault Mask),
        (if decide (hu > (0 : UInt64)) = true then
          let at_end : Bool := (is_final && decide (te = (0 : UInt64))) && decide (on = (0 : UInt64))
          if decide (hu = (1 : UInt64)) = true then
            (do let a ← advance_lit c1 reading (1000242 : UInt64) (3 : UInt32) false
                let b ← advance_lit c1 reading (65551999748 : UInt64) (5 : UInt32) false
                let n0 : Mask := { lo := a.lo ||| b.lo, hi := a.hi || b.hi }
                if at_end then
                  let c ← advance_lit c1 reading (2310962 : UInt64) (3 : UInt32) true
                  pure ({ lo := n0.lo ||| c.lo, hi := n0.hi || c.hi } : Mask)
                else pure n0)
          else if decide (hu = (3 : UInt64)) = true then
            (do let n0 ← advance_lit c1 reading (65551946517 : UInt64) (5 : UInt32) false
                if at_end then
                  let c ← advance_lit c1 reading (151451292437 : UInt64) (5 : UInt32) true
                  pure ({ lo := n0.lo ||| c.lo, hi := n0.hi || c.hi } : Mask)
                else pure n0)
          else if decide (hu = (6 : UInt64)) = true then
            (do let n0 ← advance_lit c1 reading (65551999821 : UInt64) (5 : UInt32) false
                if at_end then
                  let c ← advance_lit c1 reading (151451345741 : UInt64) (5 : UInt32) true
                  pure ({ lo := n0.lo ||| c.lo, hi := n0.hi || c.hi } : Mask)
                else pure n0)
          else if decide (hu = (8 : UInt64)) = true then
            (do let n0 ← advance_lit c1 reading (65551999791 : UInt64) (5 : UInt32) false
                if at_end then
                  let c ← advance_lit c1 reading (151451345711 : UInt64) (5 : UInt32) true
                  pure ({ lo := n0.lo ||| c.lo, hi := n0.hi || c.hi } : Mask)
                else pure n0)
          else
            (do let dm ← match_place_digit c1 (raven_ofint_u8 (hu.toNat : Int)) reading
                let n0 ← advance_lit dm reading (1000242 : UInt64) (3 : UInt32) false
                if at_end then
                  let c ← advance_lit dm reading (2310962 : UInt64) (3 : UInt32) true
                  pure ({ lo := n0.lo ||| c.lo, hi := n0.hi || c.hi } : Mask)
                else pure n0)
        else pure c1) = .ok c2 →
        stage2 c1 k =
          if decide (hu > (0 : UInt64)) = true ∧ decide (c2.lo = (0 : UInt64)) = true ∧ c2.hi = false then
            pure empty
          else k c2 := by
      intro c1 c2 k hc2
      dsimp only [stage2]
      by_cases hhu0 : hu > (0 : UInt64)
      · simp only [hhu0, decide_true, ↓reduceIte] at hc2 ⊢
        generalize hae : ((is_final && decide (te = (0 : UInt64))) && decide (on = (0 : UInt64))) = ae at hc2 ⊢
        by_cases h1 : hu = (1 : UInt64)
        · simp only [h1, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc2 ⊢
          cases ha : advance_lit c1 reading (1000242 : UInt64) (3 : UInt32) false with
          | error e => simp [ha] at hc2
          | ok a =>
            cases hb : advance_lit c1 reading (65551999748 : UInt64) (5 : UInt32) false with
            | error e => simp [ha, hb] at hc2
            | ok b =>
              cases ae with
              | false =>
                simp only [ha, hb, Bool.false_eq_true, ↓reduceIte, Except.ok.injEq] at hc2 ⊢; subst hc2
                cases hc_lo : decide ((a.lo ||| b.lo) = (0 : UInt64)) <;> cases hc_hi : (a.hi || b.hi) <;> simp
              | true =>
                cases hc : advance_lit c1 reading (2310962 : UInt64) (3 : UInt32) true with
                | error e => simp [ha, hb, hc] at hc2
                | ok c =>
                  simp only [ha, hb, hc, ↓reduceIte, Except.ok.injEq] at hc2 ⊢; subst hc2
                  cases hc_lo : decide (((a.lo ||| b.lo) ||| c.lo) = (0 : UInt64)) <;> cases hc_hi : ((a.hi || b.hi) || c.hi) <;> simp
        · simp only [h1, decide_false, Bool.false_eq_true, ↓reduceIte] at hc2 ⊢
          by_cases h3 : hu = (3 : UInt64)
          · simp only [h3, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc2 ⊢
            cases ha : advance_lit c1 reading (65551946517 : UInt64) (5 : UInt32) false with
            | error e => simp [ha] at hc2
            | ok a =>
              cases ae with
              | false =>
                simp only [ha, Bool.false_eq_true, ↓reduceIte, Except.ok.injEq] at hc2 ⊢; subst hc2
                cases hc_lo : decide (a.lo = (0 : UInt64)) <;> cases hc_hi : a.hi <;> simp
              | true =>
                cases hc : advance_lit c1 reading (151451292437 : UInt64) (5 : UInt32) true with
                | error e => simp [ha, hc] at hc2
                | ok c =>
                  simp only [ha, hc, ↓reduceIte, Except.ok.injEq] at hc2 ⊢; subst hc2
                  cases hc_lo : decide ((a.lo ||| c.lo) = (0 : UInt64)) <;> cases hc_hi : (a.hi || c.hi) <;> simp
          · simp only [h3, decide_false, Bool.false_eq_true, ↓reduceIte] at hc2 ⊢
            by_cases h6 : hu = (6 : UInt64)
            · simp only [h6, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc2 ⊢
              cases ha : advance_lit c1 reading (65551999821 : UInt64) (5 : UInt32) false with
              | error e => simp [ha] at hc2
              | ok a =>
                cases ae with
                | false =>
                  simp only [ha, Bool.false_eq_true, ↓reduceIte, Except.ok.injEq] at hc2 ⊢; subst hc2
                  cases hc_lo : decide (a.lo = (0 : UInt64)) <;> cases hc_hi : a.hi <;> simp
                | true =>
                  cases hc : advance_lit c1 reading (151451345741 : UInt64) (5 : UInt32) true with
                  | error e => simp [ha, hc] at hc2
                  | ok c =>
                    simp only [ha, hc, ↓reduceIte, Except.ok.injEq] at hc2 ⊢; subst hc2
                    cases hc_lo : decide ((a.lo ||| c.lo) = (0 : UInt64)) <;> cases hc_hi : (a.hi || c.hi) <;> simp
            · simp only [h6, decide_false, Bool.false_eq_true, ↓reduceIte] at hc2 ⊢
              by_cases h8 : hu = (8 : UInt64)
              · simp only [h8, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc2 ⊢
                cases ha : advance_lit c1 reading (65551999791 : UInt64) (5 : UInt32) false with
                | error e => simp [ha] at hc2
                | ok a =>
                  cases ae with
                  | false =>
                    simp only [ha, Bool.false_eq_true, ↓reduceIte, Except.ok.injEq] at hc2 ⊢; subst hc2
                    cases hc_lo : decide (a.lo = (0 : UInt64)) <;> cases hc_hi : a.hi <;> simp
                  | true =>
                    cases hc : advance_lit c1 reading (151451345711 : UInt64) (5 : UInt32) true with
                    | error e => simp [ha, hc] at hc2
                    | ok c =>
                      simp only [ha, hc, ↓reduceIte, Except.ok.injEq] at hc2 ⊢; subst hc2
                      cases hc_lo : decide ((a.lo ||| c.lo) = (0 : UInt64)) <;> cases hc_hi : (a.hi || c.hi) <;> simp
              · simp only [h8, decide_false, Bool.false_eq_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc2 ⊢
                cases hdm : match_place_digit c1 (raven_ofint_u8 (hu.toNat : Int)) reading with
                | error e => simp [hdm] at hc2
                | ok dm =>
                  cases ha : advance_lit dm reading (1000242 : UInt64) (3 : UInt32) false with
                  | error e => simp [hdm, ha] at hc2
                  | ok a =>
                    cases ae with
                    | false =>
                      simp only [hdm, ha, Bool.false_eq_true, ↓reduceIte, Except.ok.injEq] at hc2 ⊢; subst hc2
                      cases hc_lo : decide (a.lo = (0 : UInt64)) <;> cases hc_hi : a.hi <;> simp
                    | true =>
                      cases hc : advance_lit dm reading (2310962 : UInt64) (3 : UInt32) true with
                      | error e => simp [hdm, ha, hc] at hc2
                      | ok c =>
                        simp only [hdm, ha, hc, ↓reduceIte, Except.ok.injEq] at hc2 ⊢; subst hc2
                        cases hc_lo : decide ((a.lo ||| c.lo) = (0 : UInt64)) <;> cases hc_hi : (a.hi || c.hi) <;> simp
      · simp only [hhu0, decide_false, Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq, false_and] at hc2 ⊢
        subst hc2; rfl
    have hs3_cps : ∀ (c2 c3 : Mask) (k : Mask → Except RavenFault Mask),
        (if decide (te > (0 : UInt64)) = true then
          let at_end : Bool := is_final && decide (on = (0 : UInt64))
          if decide (te = (1 : UInt64)) = true then
            (do let n0 ← advance_lit c2 reading (410904 : UInt64) (3 : UInt32) false
                if at_end then
                  let a ← advance_lit c2 reading (2311448 : UInt64) (3 : UInt32) true
                  let b ← advance_lit c2 reading (8984 : UInt64) (2 : UInt32) true
                  let n1 : Mask := { lo := (n0.lo ||| a.lo) ||| b.lo, hi := (n0.hi || a.hi) || b.hi }
                  if decide (n = (10 : UInt64)) = true then
                    let c ← advance_lit c2 reading (2600 : UInt64) (2 : UInt32) false
                    pure ({ lo := n1.lo ||| c.lo, hi := n1.hi || c.hi } : Mask)
                  else pure n1
                else pure n0)
          else
            (do let dm ← match_place_digit c2 (raven_ofint_u8 (te.toNat : Int)) reading
                let n0 ← advance_lit dm reading (410904 : UInt64) (3 : UInt32) false
                if at_end then
                  let a ← advance_lit dm reading (2311448 : UInt64) (3 : UInt32) true
                  let b ← advance_lit dm reading (8984 : UInt64) (2 : UInt32) true
                  pure ({ lo := (n0.lo ||| a.lo) ||| b.lo, hi := (n0.hi || a.hi) || b.hi } : Mask)
                else pure n0)
        else pure c2) = .ok c3 →
        stage3 c2 k =
          if decide (te > (0 : UInt64)) = true ∧ decide (c3.lo = (0 : UInt64)) = true ∧ c3.hi = false then
            pure empty
          else k c3 := by
      intro c2 c3 k hc3
      dsimp only [stage3]
      by_cases hte0 : te > (0 : UInt64)
      · simp only [hte0, decide_true, ↓reduceIte] at hc3 ⊢
        generalize hae : (is_final && decide (on = (0 : UInt64))) = ae at hc3 ⊢
        by_cases h1 : te = (1 : UInt64)
        · simp only [h1, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc3 ⊢
          cases hn0 : advance_lit c2 reading (410904 : UInt64) (3 : UInt32) false with
          | error e => simp [hn0] at hc3
          | ok n0 =>
            cases ae with
            | false =>
              simp only [hn0, Bool.false_eq_true, ↓reduceIte, Except.ok.injEq] at hc3 ⊢; subst hc3
              cases hc_lo : decide (n0.lo = (0 : UInt64)) <;> cases hc_hi : n0.hi <;> simp
            | true =>
              cases ha : advance_lit c2 reading (2311448 : UInt64) (3 : UInt32) true with
              | error e => simp [hn0, ha] at hc3
              | ok a =>
                cases hb : advance_lit c2 reading (8984 : UInt64) (2 : UInt32) true with
                | error e => simp [hn0, ha, hb] at hc3
                | ok b =>
                  by_cases hn10 : n = (10 : UInt64)
                  · cases hc : advance_lit c2 reading (2600 : UInt64) (2 : UInt32) false with
                    | error e => simp [hn0, ha, hb, hn10, hc] at hc3
                    | ok c =>
                      simp only [hn0, ha, hb, hn10, hc, decide_true, ↓reduceIte, Except.ok.injEq] at hc3 ⊢; subst hc3
                      cases hc_lo : decide ((((n0.lo ||| a.lo) ||| b.lo) ||| c.lo) = (0 : UInt64)) <;>
                        cases hc_hi : (((n0.hi || a.hi) || b.hi) || c.hi) <;> simp
                  · simp only [hn0, ha, hb, hn10, decide_false, Bool.false_eq_true, ↓reduceIte, Except.ok.injEq] at hc3 ⊢; subst hc3
                    cases hc_lo : decide (((n0.lo ||| a.lo) ||| b.lo) = (0 : UInt64)) <;>
                      cases hc_hi : ((n0.hi || a.hi) || b.hi) <;> simp
        · simp only [h1, decide_false, Bool.false_eq_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc3 ⊢
          cases hdm : match_place_digit c2 (raven_ofint_u8 (te.toNat : Int)) reading with
          | error e => simp [hdm] at hc3
          | ok dm =>
            cases hn0 : advance_lit dm reading (410904 : UInt64) (3 : UInt32) false with
            | error e => simp [hdm, hn0] at hc3
            | ok n0 =>
              cases ae with
              | false =>
                simp only [hdm, hn0, Bool.false_eq_true, ↓reduceIte, Except.ok.injEq] at hc3 ⊢; subst hc3
                cases hc_lo : decide (n0.lo = (0 : UInt64)) <;> cases hc_hi : n0.hi <;> simp
              | true =>
                cases ha : advance_lit dm reading (2311448 : UInt64) (3 : UInt32) true with
                | error e => simp [hdm, hn0, ha] at hc3
                | ok a =>
                  cases hb : advance_lit dm reading (8984 : UInt64) (2 : UInt32) true with
                  | error e => simp [hdm, hn0, ha, hb] at hc3
                  | ok b =>
                    simp only [hdm, hn0, ha, hb, ↓reduceIte, Except.ok.injEq] at hc3 ⊢; subst hc3
                    cases hc_lo : decide (((n0.lo ||| a.lo) ||| b.lo) = (0 : UInt64)) <;>
                      cases hc_hi : ((n0.hi || a.hi) || b.hi) <;> simp
      · simp only [hte0, decide_false, Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq, false_and] at hc3 ⊢
        subst hc3; rfl
    have hs4_cps : ∀ (c3 c4 : Mask),
        (if decide (on > (0 : UInt64)) = true then
          if is_final = true then
            match_single_digit c3 (raven_ofint_u8 (on.toNat : Int)) reading (decide (n < (10 : UInt64)))
          else if decide (on = (1 : UInt64)) = true then
            (do let a ← advance_lit c3 reading (8452 : UInt64) (2 : UInt32) false
                let b ← advance_lit c3 reading (8964 : UInt64) (2 : UInt32) true
                pure ({ lo := a.lo ||| b.lo, hi := a.hi || b.hi } : Mask))
          else if decide (on = (8 : UInt64)) = true then
            (do let a ← advance_lit c3 reading (8495 : UInt64) (2 : UInt32) false
                let b ← advance_lit c3 reading (9007 : UInt64) (2 : UInt32) true
                pure ({ lo := a.lo ||| b.lo, hi := a.hi || b.hi } : Mask))
          else
            match_place_digit c3 (raven_ofint_u8 (on.toNat : Int)) reading
        else pure c3) = .ok c4 →
        stage4 c3 = .ok c4 := by
      intro c3 c4 hc4
      dsimp only [stage4]
      by_cases hon0 : on > (0 : UInt64)
      · simp only [hon0, decide_true, ↓reduceIte] at hc4 ⊢
        cases is_final with
        | true =>
          simp only [↓reduceIte, bind, Except.bind, pure, Except.pure] at hc4 ⊢
          rw [hc4]
        | false =>
          simp only [Bool.false_eq_true, ↓reduceIte] at hc4 ⊢
          by_cases h1 : on = (1 : UInt64)
          · simp only [h1, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc4 ⊢
            exact hc4
          · simp only [h1, decide_false, Bool.false_eq_true, ↓reduceIte] at hc4 ⊢
            by_cases h8 : on = (8 : UInt64)
            · simp only [h8, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc4 ⊢
              exact hc4
            · simp only [h8, decide_false, Bool.false_eq_true, ↓reduceIte, bind, Except.bind, pure, Except.pure] at hc4 ⊢
              rw [hc4]
      · simp only [hon0, decide_false, Bool.false_eq_true, ↓reduceIte, pure, Except.pure] at hc4 ⊢
        exact hc4
    -- Compose stages 1..4 cleanly via CPS rewriting (linear size, no blowup!)
    obtain ⟨c1, hc1_eq, hs1⟩ := hstep1
    have hspec_eq : ∀ i j,
        relSeq (specThousands th.toNat reading)
          (relSeq (specHundreds hu.toNat (is_final && decide (te.toNat = 0) && decide (on.toNat = 0)) reading)
            (relSeq (specTens te.toNat n.toNat (is_final && decide (on.toNat = 0)) reading)
              (specOnes on.toNat n.toNat is_final reading))) i j ↔
        specGroup9999 n.toNat is_final reading i j := by
      intro i j; unfold specGroup9999; simp [hn1, hn9, hth_to, hhu_to, hte_to, hon_to]
    have hdecomp : (stage1 mask (fun c => stage2 c (fun c => stage3 c stage4))) =
        (do
          let mut cur : Mask := mask
          if (decide (th > (0 : UInt64))) then
            let mut nxt : Mask := empty
            if (decide (th = (1 : UInt64))) then
              let mut a : Mask ← (_root_.Verify.advance_lit cur reading (21275 : UInt64) (2 : UInt32) false)
              let mut b : Mask ← (_root_.Verify.advance_lit cur reading (1394287364 : UInt64) (4 : UInt32) false)
              nxt := ({ lo := (a.lo ||| b.lo), hi := (a.hi || b.hi) } : Mask)
            else
              if (decide (th = (3 : UInt64))) then
                let t1 ← (_root_.Verify.advance_lit cur reading (1394365205 : UInt64) (4 : UInt32) false)
                nxt := t1
              else
                if (decide (th = (8 : UInt64))) then
                  let t2 ← (_root_.Verify.advance_lit cur reading (1394287407 : UInt64) (4 : UInt32) false)
                  nxt := t2
                else
                  let mut dm : Mask ← (_root_.Verify.match_place_digit cur (raven_ofint_u8 (th.toNat : Int)) reading)
                  let t3 ← (_root_.Verify.advance_lit dm reading (21275 : UInt64) (2 : UInt32) false)
                  nxt := t3
            cur := nxt
            if ((decide (cur.lo = (0 : UInt64))) && (!cur.hi)) then
              return empty
          if (decide (hu > (0 : UInt64))) then
            let mut at_end : Bool := ((is_final && (decide (te = (0 : UInt64)))) && (decide (on = (0 : UInt64))))
            let mut nxt_15 : Mask := empty
            if (decide (hu = (1 : UInt64))) then
              let mut a_16 : Mask ← (_root_.Verify.advance_lit cur reading (1000242 : UInt64) (3 : UInt32) false)
              let mut b_17 : Mask ← (_root_.Verify.advance_lit cur reading (65551999748 : UInt64) (5 : UInt32) false)
              nxt_15 := ({ lo := (a_16.lo ||| b_17.lo), hi := (a_16.hi || b_17.hi) } : Mask)
              if at_end then
                let mut c : Mask ← (_root_.Verify.advance_lit cur reading (2310962 : UInt64) (3 : UInt32) true)
                nxt_15 := ({ lo := (nxt_15.lo ||| c.lo), hi := (nxt_15.hi || c.hi) } : Mask)
            else
              if (decide (hu = (3 : UInt64))) then
                let t4 ← (_root_.Verify.advance_lit cur reading (65551946517 : UInt64) (5 : UInt32) false)
                nxt_15 := t4
                if at_end then
                  let mut c_19 : Mask ← (_root_.Verify.advance_lit cur reading (151451292437 : UInt64) (5 : UInt32) true)
                  nxt_15 := ({ lo := (nxt_15.lo ||| c_19.lo), hi := (nxt_15.hi || c_19.hi) } : Mask)
              else
                if (decide (hu = (6 : UInt64))) then
                  let t5 ← (_root_.Verify.advance_lit cur reading (65551999821 : UInt64) (5 : UInt32) false)
                  nxt_15 := t5
                  if at_end then
                    let mut c_20 : Mask ← (_root_.Verify.advance_lit cur reading (151451345741 : UInt64) (5 : UInt32) true)
                    nxt_15 := ({ lo := (nxt_15.lo ||| c_20.lo), hi := (nxt_15.hi || c_20.hi) } : Mask)
                else
                  if (decide (hu = (8 : UInt64))) then
                    let t6 ← (_root_.Verify.advance_lit cur reading (65551999791 : UInt64) (5 : UInt32) false)
                    nxt_15 := t6
                    if at_end then
                      let mut c_21 : Mask ← (_root_.Verify.advance_lit cur reading (151451345711 : UInt64) (5 : UInt32) true)
                      nxt_15 := ({ lo := (nxt_15.lo ||| c_21.lo), hi := (nxt_15.hi || c_21.hi) } : Mask)
                  else
                    let mut dm_22 : Mask ← (_root_.Verify.match_place_digit cur (raven_ofint_u8 (hu.toNat : Int)) reading)
                    let t7 ← (_root_.Verify.advance_lit dm_22 reading (1000242 : UInt64) (3 : UInt32) false)
                    nxt_15 := t7
                    if at_end then
                      let mut c_23 : Mask ← (_root_.Verify.advance_lit dm_22 reading (2310962 : UInt64) (3 : UInt32) true)
                      nxt_15 := ({ lo := (nxt_15.lo ||| c_23.lo), hi := (nxt_15.hi || c_23.hi) } : Mask)
            cur := nxt_15
            if ((decide (cur.lo = (0 : UInt64))) && (!cur.hi)) then
              return empty
          if (decide (te > (0 : UInt64))) then
            let mut at_end_24 : Bool := (is_final && (decide (on = (0 : UInt64))))
            let mut nxt_25 : Mask := empty
            if (decide (te = (1 : UInt64))) then
              let t8 ← (_root_.Verify.advance_lit cur reading (410904 : UInt64) (3 : UInt32) false)
              nxt_25 := t8
              if at_end_24 then
                let mut a_26 : Mask ← (_root_.Verify.advance_lit cur reading (2311448 : UInt64) (3 : UInt32) true)
                let mut b_27 : Mask ← (_root_.Verify.advance_lit cur reading (8984 : UInt64) (2 : UInt32) true)
                nxt_25 := ({ lo := ((nxt_25.lo ||| a_26.lo) ||| b_27.lo), hi := ((nxt_25.hi || a_26.hi) || b_27.hi) } : Mask)
                if (decide (n = (10 : UInt64))) then
                  let mut c_28 : Mask ← (_root_.Verify.advance_lit cur reading (2600 : UInt64) (2 : UInt32) false)
                  nxt_25 := ({ lo := (nxt_25.lo ||| c_28.lo), hi := (nxt_25.hi || c_28.hi) } : Mask)
            else
              let mut dm_29 : Mask ← (_root_.Verify.match_place_digit cur (raven_ofint_u8 (te.toNat : Int)) reading)
              let t9 ← (_root_.Verify.advance_lit dm_29 reading (410904 : UInt64) (3 : UInt32) false)
              nxt_25 := t9
              if at_end_24 then
                let mut a_30 : Mask ← (_root_.Verify.advance_lit dm_29 reading (2311448 : UInt64) (3 : UInt32) true)
                let mut b_31 : Mask ← (_root_.Verify.advance_lit dm_29 reading (8984 : UInt64) (2 : UInt32) true)
                nxt_25 := ({ lo := ((nxt_25.lo ||| a_30.lo) ||| b_31.lo), hi := ((nxt_25.hi || a_30.hi) || b_31.hi) } : Mask)
            cur := nxt_25
            if ((decide (cur.lo = (0 : UInt64))) && (!cur.hi)) then
              return empty
          if (decide (on > (0 : UInt64))) then
            if is_final then
              let t10 ← (_root_.Verify.match_single_digit cur (raven_ofint_u8 (on.toNat : Int)) reading (decide (n < (10 : UInt64))))
              cur := t10
            else
              if (decide (on = (1 : UInt64))) then
                let mut a_32 : Mask ← (_root_.Verify.advance_lit cur reading (8452 : UInt64) (2 : UInt32) false)
                let mut b_33 : Mask ← (_root_.Verify.advance_lit cur reading (8964 : UInt64) (2 : UInt32) true)
                cur := ({ lo := (a_32.lo ||| b_33.lo), hi := (a_32.hi || b_33.hi) } : Mask)
              else
                if (decide (on = (8 : UInt64))) then
                  let mut a_34 : Mask ← (_root_.Verify.advance_lit cur reading (8495 : UInt64) (2 : UInt32) false)
                  let mut b_35 : Mask ← (_root_.Verify.advance_lit cur reading (9007 : UInt64) (2 : UInt32) true)
                  cur := ({ lo := (a_34.lo ||| b_35.lo), hi := (a_34.hi || b_35.hi) } : Mask)
                else
                  let t11 ← (_root_.Verify.match_place_digit cur (raven_ofint_u8 (on.toNat : Int)) reading)
                  cur := t11
          return cur) := rfl
    have heval1 := hs1_cps c1 (fun c => stage2 c (fun c => stage3 c stage4)) hc1_eq
    by_cases hdead1 : decide (th > (0 : UInt64)) = true ∧ decide (c1.lo = (0 : UInt64)) = true ∧ c1.hi = false
    · refine ⟨empty, ?_, ?_⟩
      · rw [← hdecomp, heval1]; simp [hdead1, pure, Except.pure]
      · exact maskStep_congr (maskStep_zero_seq hs1 (of_decide_eq_true hdead1.2.1) hdead1.2.2) hspec_eq
    · obtain ⟨c2, hc2_eq, hs2⟩ := hstep2 c1
      have hs12 := maskStep_seq hs1 hs2
      have heval2 := hs2_cps c1 c2 (fun c => stage3 c stage4) hc2_eq
      by_cases hdead2 : decide (hu > (0 : UInt64)) = true ∧ decide (c2.lo = (0 : UInt64)) = true ∧ c2.hi = false
      · refine ⟨empty, ?_, ?_⟩
        · rw [← hdecomp, heval1]; simp only [hdead1, ↓reduceIte]; rw [heval2]; simp [hdead2, pure, Except.pure]
        · have hs_dead := maskStep_zero_seq
            (Q := relSeq (specTens te.toNat n.toNat (is_final && decide (on.toNat = 0)) reading)
                         (specOnes on.toNat n.toNat is_final reading))
            hs12 (of_decide_eq_true hdead2.2.1) hdead2.2.2
          exact maskStep_congr hs_dead (fun i j => by
            rw [← hspec_eq i j]
            constructor
            · rintro ⟨m2, ⟨m1, h1, h2⟩, m3, h3, h4⟩; exact ⟨m1, h1, m2, h2, m3, h3, h4⟩
            · rintro ⟨m1, h1, m2, h2, m3, h3, h4⟩; exact ⟨m2, ⟨m1, h1, h2⟩, m3, h3, h4⟩)
      · obtain ⟨c3, hc3_eq, hs3⟩ := hstep3 c2
        have hs123 := maskStep_seq hs12 hs3
        have heval3 := hs3_cps c2 c3 stage4 hc3_eq
        by_cases hdead3 : decide (te > (0 : UInt64)) = true ∧ decide (c3.lo = (0 : UInt64)) = true ∧ c3.hi = false
        · refine ⟨empty, ?_, ?_⟩
          · rw [← hdecomp, heval1]; simp only [hdead1, ↓reduceIte]
            rw [heval2]; simp only [hdead2, ↓reduceIte]
            rw [heval3]; simp [hdead3, pure, Except.pure]
          · have hs_dead := maskStep_zero_seq
              (Q := specOnes on.toNat n.toNat is_final reading)
              hs123 (of_decide_eq_true hdead3.2.1) hdead3.2.2
            exact maskStep_congr hs_dead (fun i j => by
              rw [← hspec_eq i j]
              constructor
              · rintro ⟨m3, ⟨m2, ⟨m1, h1, h2⟩, h3⟩, h4⟩; exact ⟨m1, h1, m2, h2, m3, h3, h4⟩
              · rintro ⟨m1, h1, m2, h2, m3, h3, h4⟩; exact ⟨m3, ⟨m2, ⟨m1, h1, h2⟩, h3⟩, h4⟩)
        · obtain ⟨c4, hc4_eq, hs4⟩ := hstep4 c3
          have hs_all := maskStep_seq hs123 hs4
          have heval4 := hs4_cps c3 c4 hc4_eq
          refine ⟨c4, ?_, ?_⟩
          · rw [← hdecomp, heval1]; simp only [hdead1, ↓reduceIte]
            rw [heval2]; simp only [hdead2, ↓reduceIte]
            rw [heval3]; simp only [hdead3, ↓reduceIte]
            exact heval4
          · exact maskStep_congr hs_all (fun i j => by
              rw [← hspec_eq i j]
              constructor
              · rintro ⟨m3, ⟨m2, ⟨m1, h1, h2⟩, h3⟩, h4⟩; exact ⟨m1, h1, m2, h2, m3, h3, h4⟩
              · rintro ⟨m1, h1, m2, h2, m3, h3, h4⟩; exact ⟨m3, ⟨m2, ⟨m1, h1, h2⟩, h3⟩, h4⟩)

theorem match_group_9999_ok (mask : Mask) (n : UInt64) (is_final : Bool) (reading : Array UInt32)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat) :
    match_group_9999_no_fault mask n is_final reading := by
  obtain ⟨out, hok, _⟩ := match_group_9999_spec mask n is_final reading hsz
  unfold match_group_9999_no_fault; rw [hok]; rfl

theorem match_group_9999_ok_witness :
    ∃ (_ : Mask) (_ : UInt64) (_ : Bool) (reading : Array UInt32),
      ∃ (_ : reading.size ≤ MAX_READING_RUNES.toNat), True :=
  ⟨{ lo := 0, hi := false }, 1, true, #[], by decide, trivial⟩

-- ============================================================================
-- 11. `match_special_counter`
-- ============================================================================

/-- Independent specification of irregular Japanese counter readings (日, 人, 歳/才). -/
def specSpecialCounter (val next_r : Nat) (reading : Array UInt32) (i j : Nat) : Prop :=
  if next_r = 0x65E5 then
    match val with
    | 1 => specLit reading LIT_TSUITACHI 4 false i j ∨ specLit reading LIT_ICHINICHI 4 false i j ∨ specLit reading LIT_IPPI 3 false i j
    | 2 => specLit reading LIT_FUTSUKA 3 false i j
    | 3 => specLit reading LIT_MIKKA 3 false i j
    | 4 => specLit reading LIT_YOKKA 3 false i j
    | 5 => specLit reading LIT_ITSUKA 3 false i j
    | 6 => specLit reading LIT_MUIKA 3 false i j
    | 7 => specLit reading LIT_NANOKA 3 false i j ∨ specLit reading LIT_NANUKA 3 false i j
    | 8 => specLit reading LIT_YOUKA 3 false i j
    | 9 => specLit reading LIT_KOKONOKA 4 false i j
    | 10 => specLit reading LIT_TOOKA 3 false i j
    | 14 => specLit reading LIT_JUUYOKKA 6 false i j
    | 20 => specLit reading LIT_HATSUKA 3 false i j
    | 24 => specLit reading LIT_NIJUUYOKKA 7 false i j
    | _ => False
  else if next_r = 0x4EBA then
    match val with
    | 1 => specLit reading LIT_HITORI 3 false i j
    | 2 => specLit reading LIT_FUTARI 3 false i j
    | _ => False
  else if next_r = 0x6B73 ∨ next_r = 0x624D then
    if val = 20 then specLit reading LIT_HATACHI 3 false i j else False
  else False

private theorem specSpecialCounter_dom {val nr : Nat} {reading : Array UInt32} {i j : Nat}
    (h : specSpecialCounter val nr reading i j) : i < 64 ∧ j ≤ 64 := by
  unfold specSpecialCounter at h
  split at h
  · match val with
    | 1 => rcases h with a | a | a <;> exact specLit_dom a
    | 7 => rcases h with a | a <;> exact specLit_dom a
    | 2 | 3 | 4 | 5 | 6 | 8 | 9 | 10 | 14 | 20 | 24 => exact specLit_dom h
    | 0 | 11 | 12 | 13 | 15 | 16 | 17 | 18 | 19 | 21 | 22 | 23 | _ + 25 => exact False.elim h
  · split at h
    · match val with
      | 1 | 2 => exact specLit_dom h
      | 0 | _ + 3 => exact False.elim h
    · split at h
      · split at h
        · exact specLit_dom h
        · exact False.elim h
      · exact False.elim h

theorem match_special_counter_spec (mask : Mask) (val : UInt64) (next_r : UInt32) (reading : Array UInt32)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat) :
    ∃ out, match_special_counter mask val next_r reading = .ok out ∧
      MaskStep mask out (specSpecialCounter val.toNat next_r.toNat reading) := by
  unfold match_special_counter
  by_cases h0 : mask.lo = (0 : UInt64)
  · refine ⟨{ lo := 0, hi := false }, by simp [h0, pure, Except.pure],
      maskStep_of_lo_zero mask _ h0 (fun i j h => (specSpecialCounter_dom h).1)⟩
  · simp only [h0, decide_false, Bool.false_eq_true, ↓reduceIte]
    by_cases hr1 : next_r = (26085 : UInt32)
    · subst hr1
      simp only [decide_true, ↓reduceIte]
      by_cases hv1 : val = (1 : UInt64)
      · subst hv1
        obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_TSUITACHI 4 false hsz; dsimp only [LIT_TSUITACHI] at ha
        obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_ICHINICHI 4 false hsz; dsimp only [LIT_ICHINICHI] at hb
        obtain ⟨c, hc, hsc⟩ := advance_lit_spec mask reading LIT_IPPI 3 false hsz; dsimp only [LIT_IPPI] at hc
        refine ⟨{ lo := (a.lo ||| b.lo) ||| c.lo, hi := (a.hi || b.hi) || c.hi },
          by simp [ha, hb, hc, bind, Except.bind, pure, Except.pure], ?_⟩
        exact maskStep_congr (maskStep_or3 hsa hsb hsc) (fun i j => by unfold specSpecialCounter; simp only [relOr, or_assoc]; exact Iff.rfl)
      · simp only [hv1, decide_false, Bool.false_eq_true, ↓reduceIte]
        by_cases hv2 : val = (2 : UInt64)
        · subst hv2; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_FUTSUKA 3 false hsz; dsimp only [LIT_FUTSUKA] at ha
          exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
            maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
        · simp only [hv2, decide_false, Bool.false_eq_true, ↓reduceIte]
          by_cases hv3 : val = (3 : UInt64)
          · subst hv3; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_MIKKA 3 false hsz; dsimp only [LIT_MIKKA] at ha
            exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
              maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
          · simp only [hv3, decide_false, Bool.false_eq_true, ↓reduceIte]
            by_cases hv4 : val = (4 : UInt64)
            · subst hv4; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_YOKKA 3 false hsz; dsimp only [LIT_YOKKA] at ha
              exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
                maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
            · simp only [hv4, decide_false, Bool.false_eq_true, ↓reduceIte]
              by_cases hv5 : val = (5 : UInt64)
              · subst hv5; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_ITSUKA 3 false hsz; dsimp only [LIT_ITSUKA] at ha
                exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
                  maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
              · simp only [hv5, decide_false, Bool.false_eq_true, ↓reduceIte]
                by_cases hv6 : val = (6 : UInt64)
                · subst hv6; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_MUIKA 3 false hsz; dsimp only [LIT_MUIKA] at ha
                  exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
                    maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
                · simp only [hv6, decide_false, Bool.false_eq_true, ↓reduceIte]
                  by_cases hv7 : val = (7 : UInt64)
                  · subst hv7
                    obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_NANOKA 3 false hsz; dsimp only [LIT_NANOKA] at ha
                    obtain ⟨b, hb, hsb⟩ := advance_lit_spec mask reading LIT_NANUKA 3 false hsz; dsimp only [LIT_NANUKA] at hb
                    exact ⟨{ lo := a.lo ||| b.lo, hi := a.hi || b.hi },
                      by simp [ha, hb, bind, Except.bind, pure, Except.pure],
                      maskStep_congr (maskStep_or hsa hsb) (fun i j => by unfold specSpecialCounter; simp only [relOr]; exact Iff.rfl)⟩
                  · simp only [hv7, decide_false, Bool.false_eq_true, ↓reduceIte]
                    by_cases hv8 : val = (8 : UInt64)
                    · subst hv8; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_YOUKA 3 false hsz; dsimp only [LIT_YOUKA] at ha
                      exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
                        maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
                    · simp only [hv8, decide_false, Bool.false_eq_true, ↓reduceIte]
                      by_cases hv9 : val = (9 : UInt64)
                      · subst hv9; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_KOKONOKA 4 false hsz; dsimp only [LIT_KOKONOKA] at ha
                        exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
                          maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
                      · simp only [hv9, decide_false, Bool.false_eq_true, ↓reduceIte]
                        by_cases hv10 : val = (10 : UInt64)
                        · subst hv10; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_TOOKA 3 false hsz; dsimp only [LIT_TOOKA] at ha
                          exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
                            maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
                        · simp only [hv10, decide_false, Bool.false_eq_true, ↓reduceIte]
                          by_cases hv14 : val = (14 : UInt64)
                          · subst hv14; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_JUUYOKKA 6 false hsz; dsimp only [LIT_JUUYOKKA] at ha
                            exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
                              maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
                          · simp only [hv14, decide_false, Bool.false_eq_true, ↓reduceIte]
                            by_cases hv20 : val = (20 : UInt64)
                            · subst hv20; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_HATSUKA 3 false hsz; dsimp only [LIT_HATSUKA] at ha
                              exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
                                maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
                            · simp only [hv20, decide_false, Bool.false_eq_true, ↓reduceIte]
                              by_cases hv24 : val = (24 : UInt64)
                              · subst hv24; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_NIJUUYOKKA 7 false hsz; dsimp only [LIT_NIJUUYOKKA] at ha
                                exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
                                  maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
                              · simp only [hv24, decide_false, Bool.false_eq_true, ↓reduceIte]
                                refine ⟨{ lo := 0, hi := false }, rfl, ?_⟩
                                exact maskStep_congr (maskStep_empty mask) (fun i j => by
                                  have hv_ne : ∀ k : Nat, val.toNat = k → k ∈ ([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 14, 20, 24] : List Nat) → False := by
                                    intro k heq hk
                                    have hc : val = UInt64.ofNat k := u64_eq (by rw [heq, u64_ofNat_toNat (by
                                      simp at hk; rcases hk with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl <;> decide)])
                                    simp at hk
                                    rcases hk with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl
                                    · exact hv1 hc
                                    · exact hv2 hc
                                    · exact hv3 hc
                                    · exact hv4 hc
                                    · exact hv5 hc
                                    · exact hv6 hc
                                    · exact hv7 hc
                                    · exact hv8 hc
                                    · exact hv9 hc
                                    · exact hv10 hc
                                    · exact hv14 hc
                                    · exact hv20 hc
                                    · exact hv24 hc
                                  unfold relEmpty specSpecialCounter
                                  have hr : (26085 : UInt32).toNat = 0x65E5 := rfl
                                  rw [hr]; simp only [↓reduceIte]
                                  split
                                  all_goals first
                                    | exact Iff.rfl
                                    | exact False.elim (hv_ne _ (by assumption) (by simp)))
    · simp only [hr1, decide_false, Bool.false_eq_true, ↓reduceIte]
      have hr1_n : next_r.toNat ≠ 0x65E5 := fun h => hr1 (u32_eq h)
      by_cases hr2 : next_r = (20154 : UInt32)
      · subst hr2
        simp only [decide_true, ↓reduceIte]
        by_cases hv1 : val = (1 : UInt64)
        · subst hv1; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_HITORI 3 false hsz; dsimp only [LIT_HITORI] at ha
          exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
            maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
        · simp only [hv1, decide_false, Bool.false_eq_true, ↓reduceIte]
          by_cases hv2 : val = (2 : UInt64)
          · subst hv2; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_FUTARI 3 false hsz; dsimp only [LIT_FUTARI] at ha
            exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
              maskStep_congr hsa (fun i j => by unfold specSpecialCounter; exact Iff.rfl)⟩
          · simp only [hv2, decide_false, Bool.false_eq_true, ↓reduceIte]
            refine ⟨{ lo := 0, hi := false }, rfl, ?_⟩
            exact maskStep_congr (maskStep_empty mask) (fun i j => by
              have hne1 : val.toNat ≠ 1 := fun h => hv1 (u64_eq h)
              have hne2 : val.toNat ≠ 2 := fun h => hv2 (u64_eq h)
              unfold relEmpty specSpecialCounter
              have hr : (20154 : UInt32).toNat = 0x4EBA := rfl
              rw [hr]; simp only [show (0x4EBA : Nat) ≠ 0x65E5 by decide, ↓reduceIte])
      · simp only [hr2, decide_false, Bool.false_eq_true, ↓reduceIte]
        have hr2_n : next_r.toNat ≠ 0x4EBA := fun h => hr2 (u32_eq h)
        by_cases hr3 : next_r = (27507 : UInt32) ∨ next_r = (25165 : UInt32)
        · have hr3_b : (decide (next_r = (27507 : UInt32)) || decide (next_r = (25165 : UInt32))) = true := by
            rcases hr3 with a | a <;> simp [a]
          have hr3_n : next_r.toNat = 0x6B73 ∨ next_r.toNat = 0x624D := by
            rcases hr3 with a | a <;> subst a <;> decide
          simp only [hr3_b, ↓reduceIte]
          by_cases hv20 : val = (20 : UInt64)
          · subst hv20; obtain ⟨a, ha, hsa⟩ := advance_lit_spec mask reading LIT_HATACHI 3 false hsz; dsimp only [LIT_HATACHI] at ha
            exact ⟨a, by simp only [decide_true, ↓reduceIte]; exact ha,
              maskStep_congr hsa (fun i j => by unfold specSpecialCounter; simp [hr1_n, hr2_n, hr3_n])⟩
          · simp only [hv20, decide_false, Bool.false_eq_true, ↓reduceIte]
            have hv20_n : val.toNat ≠ 20 := fun h => hv20 (u64_eq h)
            refine ⟨{ lo := 0, hi := false }, rfl, ?_⟩
            exact maskStep_congr (maskStep_empty mask) (fun i j => by
              unfold relEmpty specSpecialCounter; simp [hr1_n, hr2_n, hr3_n, hv20_n])
        · have hr3_b : (decide (next_r = (27507 : UInt32)) || decide (next_r = (25165 : UInt32))) = false := by
            apply Bool.eq_false_iff.mpr; intro ht; rw [Bool.or_eq_true] at ht
            rcases ht with a | a
            · exact hr3 (Or.inl (of_decide_eq_true a))
            · exact hr3 (Or.inr (of_decide_eq_true a))
          have hr3_n : ¬ (next_r.toNat = 0x6B73 ∨ next_r.toNat = 0x624D) := by
            rintro (a | a)
            · exact hr3 (Or.inl (u32_eq a))
            · exact hr3 (Or.inr (u32_eq a))
          simp only [hr3_b, Bool.false_eq_true, ↓reduceIte]
          refine ⟨{ lo := 0, hi := false }, rfl, ?_⟩
          exact maskStep_congr (maskStep_empty mask) (fun i j => by
            unfold relEmpty specSpecialCounter; simp [hr1_n, hr2_n, hr3_n])

theorem match_special_counter_ok (mask : Mask) (val : UInt64) (next_r : UInt32) (reading : Array UInt32)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat) :
    match_special_counter_no_fault mask val next_r reading := by
  obtain ⟨out, hok, _⟩ := match_special_counter_spec mask val next_r reading hsz
  unfold match_special_counter_no_fault; rw [hok]; rfl

theorem match_special_counter_ok_witness :
    ∃ (_ : Mask) (_ : UInt64) (_ : UInt32) (reading : Array UInt32),
      ∃ (_ : reading.size ≤ MAX_READING_RUNES.toNat), True :=
  ⟨{ lo := 0, hi := false }, 1, 26085, #[], by decide, trivial⟩

-- ============================================================================
-- 12. `match_japanese_integer`
-- ============================================================================

/-- Independent specification of digit-by-digit reading of `rem` digits starting at `dig_start + off`. -/
def specDigitSeq (surface : Array UInt32) (dig_start : Nat) (is_kanji : Bool) (reading : Array UInt32) :
    Nat → Nat → Nat → Nat → Prop
  | 0, _, i, j => i = j
  | k + 1, off, i, j =>
    let dv := specDigitVal (surface[dig_start + off]!) is_kanji
    dv ≠ 255 ∧ relSeq (specSingleDigit dv false reading)
      (specDigitSeq surface dig_start is_kanji reading k (off + 1)) i j

/-- Independent specification of Japanese positional integer reading for `0..=9999999999999999`. -/
def specPositionalInt (val : Nat) (reading : Array UInt32) (i j : Nat) : Prop :=
  if val = 0 then specSingleDigit 0 false reading i j
  else if val > 9999999999999999 then False
  else
    let cho := val / 1000000000000
    let oku := (val / 100000000) % 10000
    let man := (val / 10000) % 10000
    let rem := val % 10000
    let rCho := if cho > 0 then relSeq (specGroup9999 cho false reading) (specLit reading LIT_CHOU 3 false) else (· = ·)
    let rOku := if oku > 0 then relSeq (specGroup9999 oku false reading) (specLit reading LIT_OKU 2 false) else (· = ·)
    let rMan := if man > 0 then relSeq (specGroup9999 man false reading) (specLit reading LIT_MAN 2 false) else (· = ·)
    let rRem := if rem > 0 then specGroup9999 rem true reading else (· = ·)
    relSeq rCho (relSeq rOku (relSeq rMan rRem)) i j

/-- Independent specification of `match_japanese_integer`. Note: `dig_len = 0` disables digit-by-digit. -/
def specJapaneseInt (val : Nat) (has_val : Bool) (surface : Array UInt32)
    (dig_start dig_len : Nat) (is_kanji : Bool) (reading : Array UInt32) (i j : Nat) : Prop :=
  let digOk := dig_len > 0 ∧ dig_start + dig_len ≤ surface.size
  let leadZero := digOk ∧ dig_len > 1 ∧ specDigitVal (surface[dig_start]!) is_kanji = 0
  (digOk ∧ specDigitSeq surface dig_start is_kanji reading dig_len 0 i j) ∨
  (has_val = true ∧ ¬ leadZero ∧ specPositionalInt val reading i j)

private theorem specDigitSeq_dom {surface : Array UInt32} {ds : Nat} {ik : Bool} {reading : Array UInt32}
    {len off i j : Nat} (hlen : len > 0) (h : specDigitSeq surface ds ik reading len off i j) : i < 64 := by
  cases len with
  | zero => omega
  | succ k =>
    obtain ⟨_, _, hs, _⟩ := h
    exact (specSingleDigit_dom hs).1

private theorem specPositionalInt_dom {val : Nat} {reading : Array UInt32} {i j : Nat}
    (h : specPositionalInt val reading i j) : i < 64 ∧ j ≤ 64 := by
  unfold specPositionalInt at h
  by_cases hv0 : val = 0
  · simp only [hv0, ↓reduceIte] at h; exact specSingleDigit_dom h
  · simp only [hv0, ↓reduceIte] at h
    by_cases hvbig : val > 9999999999999999
    · simp only [hvbig, ↓reduceIte] at h
    · simp only [hvbig, ↓reduceIte] at h
      obtain ⟨m1, h1, m2, h2, m3, h3, h4⟩ := h
      have hnz : val / 1000000000000 > 0 ∨ (val / 100000000) % 10000 > 0 ∨
                 (val / 10000) % 10000 > 0 ∨ val % 10000 > 0 := by omega
      have hi : i < 64 := by
        by_cases hc : val / 1000000000000 > 0
        · simp only [hc, ↓reduceIte] at h1; obtain ⟨_, hg, _⟩ := h1; exact (specGroup9999_dom hg).1
        · simp only [hc, ↓reduceIte] at h1; subst h1
          by_cases ho : (val / 100000000) % 10000 > 0
          · simp only [ho, ↓reduceIte] at h2; obtain ⟨_, hg, _⟩ := h2; exact (specGroup9999_dom hg).1
          · simp only [ho, ↓reduceIte] at h2; subst h2
            by_cases hm : (val / 10000) % 10000 > 0
            · simp only [hm, ↓reduceIte] at h3; obtain ⟨_, hg, _⟩ := h3; exact (specGroup9999_dom hg).1
            · simp only [hm, ↓reduceIte] at h3; subst h3
              have hr : val % 10000 > 0 := by omega
              simp only [hr, ↓reduceIte] at h4; exact (specGroup9999_dom h4).1
      have hj : j ≤ 64 := by
        by_cases hr : val % 10000 > 0
        · simp only [hr, ↓reduceIte] at h4; exact (specGroup9999_dom h4).2
        · simp only [hr, ↓reduceIte] at h4; subst h4
          by_cases hm : (val / 10000) % 10000 > 0
          · simp only [hm, ↓reduceIte] at h3; obtain ⟨_, _, hl⟩ := h3; exact (specLit_dom hl).2
          · simp only [hm, ↓reduceIte] at h3; subst h3
            by_cases ho : (val / 100000000) % 10000 > 0
            · simp only [ho, ↓reduceIte] at h2; obtain ⟨_, _, hl⟩ := h2; exact (specLit_dom hl).2
            · simp only [ho, ↓reduceIte] at h2; subst h2
              have hc : val / 1000000000000 > 0 := by omega
              simp only [hc, ↓reduceIte] at h1; obtain ⟨_, _, hl⟩ := h1; exact (specLit_dom hl).2
      exact ⟨hi, hj⟩

private theorem specJapaneseInt_dom {val : Nat} {hv : Bool} {surface : Array UInt32}
    {ds dl : Nat} {ik : Bool} {reading : Array UInt32} {i j : Nat}
    (h : specJapaneseInt val hv surface ds dl ik reading i j) : i < 64 := by
  rcases h with ⟨hd, hseq⟩ | ⟨_, _, hpos⟩
  · exact specDigitSeq_dom hd.1 hseq
  · exact (specPositionalInt_dom hpos).1

private theorem match_japanese_integer_loop0_spec (surface : Array UInt32) (dig_start dig_len : UInt32)
    (is_kanji : Bool) (reading : Array UInt32)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat)
    (hssz : surface.size ≤ MAX_SURFACE_RUNES.toNat)
    (hbounds : dig_start.toNat + dig_len.toNat ≤ surface.size)
    (rem : Nat) (lz : Bool) (cur_d : Mask) (k : UInt32)
    (hrem : dig_len.toNat - k.toNat = rem) (hkle : k.toNat ≤ dig_len.toNat) :
    ∃ lz' out_d k',
      match_japanese_integer__loop0 surface dig_start dig_len is_kanji reading lz cur_d k =
        .ok (none, lz', out_d, k') ∧
      MaskStep cur_d out_d (specDigitSeq surface dig_start.toNat is_kanji reading rem k.toNat) ∧
      lz' = (if k.toNat = 0 ∧ dig_len.toNat > 1 ∧ specDigitVal (surface[dig_start.toNat]!) is_kanji = 0
             then true else lz) := by
  induction rem generalizing lz cur_d k with
  | zero =>
    have hge : ¬ (k < dig_len) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    have hnlz : ¬ (k.toNat = 0 ∧ dig_len.toNat > 1 ∧ specDigitVal (surface[dig_start.toNat]!) is_kanji = 0) := by omega
    refine ⟨lz, cur_d, k, ?_, maskStep_id cur_d, by simp [hnlz]⟩
    unfold match_japanese_integer__loop0; simp [hge, pure, Except.pure]
  | succ rem ih =>
    have hlt : k < dig_len := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : match_japanese_integer__loop0_measure surface dig_start dig_len is_kanji reading lz cur_d k =
        .ok ((dig_len.toNat : Int) - (k.toNat : Int)) := rfl
    have hadd_dk : dig_start.toNat + k.toNat < 4294967296 := by have : MAX_SURFACE_RUNES.toNat = 128 := rfl; omega
    have hadd_dk_to : (dig_start + k).toNat = dig_start.toNat + k.toNat := u32_add_toNat hadd_dk
    have hdk_lt : dig_start.toNat + k.toNat < surface.size := by omega
    have hbang : surface[dig_start.toNat + k.toNat]! = surface[dig_start.toNat + k.toNat]'hdk_lt := by simp [hdk_lt]
    have hdv := digit_value_spec (surface[dig_start.toNat + k.toNat]'hdk_lt) is_kanji
    generalize hdv_def : UInt8.ofNat (specDigitVal (surface[dig_start.toNat + k.toNat]'hdk_lt) is_kanji) = dv
    have hdv_ok : digit_value (surface[dig_start.toNat + k.toNat]'hdk_lt) is_kanji = .ok dv := by
      rw [← hdv_def]; exact hdv.1
    have hdv_to : dv.toNat = specDigitVal (surface[dig_start.toNat + k.toNat]!) is_kanji := by
      rw [← hdv_def, hbang]; exact hdv.2
    by_cases hdv255 : dv = (255 : UInt8)
    · have hdv255_n : specDigitVal (surface[dig_start.toNat + k.toNat]!) is_kanji = 255 := by
        rw [← hdv_to, hdv255]; rfl
      have hnlz : ¬ (k.toNat = 0 ∧ dig_len.toNat > 1 ∧ specDigitVal (surface[dig_start.toNat]!) is_kanji = 0) := by
        intro ⟨hk0, _, hz⟩; rw [hk0, Nat.add_zero] at hdv255_n; omega
      have hbody : match_japanese_integer__loop0_body surface dig_start dig_len is_kanji reading lz cur_d k =
          .ok (1, none, lz, { lo := 0, hi := false }, k) := by
        unfold match_japanese_integer__loop0_body
        simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd_dk, hadd_dk_to,
          aget_ok_val surface (dig_start.toNat + k.toNat) hdk_lt, hdv_ok, hdv255, decide_true, ↓reduceIte]
      refine ⟨lz, { lo := 0, hi := false }, k, ?_, ?_, by simp [hnlz]⟩
      · unfold match_japanese_integer__loop0
        have hnn : ¬ (((dig_len.toNat : Int) - (k.toNat : Int)) < 0) := by omega
        simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
      · exact maskStep_congr (maskStep_empty cur_d) (fun i j => by
          unfold relEmpty specDigitSeq; simp [hdv255_n])
    · have hdv_ne : specDigitVal (surface[dig_start.toNat + k.toNat]!) is_kanji ≠ 255 := fun hc =>
        hdv255 (u8_eq (by rw [hdv_to, hc]; rfl))
      let lz1 : Bool := if ((decide (k = (0 : UInt32)) && decide (dig_len > (1 : UInt32))) && decide (dv = (0 : UInt8))) = true then true else lz
      have hlz1_eq : lz1 = (if k.toNat = 0 ∧ dig_len.toNat > 1 ∧ specDigitVal (surface[dig_start.toNat]!) is_kanji = 0
                            then true else lz) := by
        have hk0 : (k = (0 : UInt32)) ↔ k.toNat = 0 := u32_eq_const_iff k 0 (by decide)
        have hdl1 : (dig_len > (1 : UInt32)) ↔ dig_len.toNat > 1 := by
          have : (1 : UInt32).toNat = 1 := rfl
          exact ⟨fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega,
                 fun h => UInt32.lt_iff_toNat_lt.mpr (by omega)⟩
        have hdv0 : (dv = (0 : UInt8)) ↔ specDigitVal (surface[dig_start.toNat + k.toNat]!) is_kanji = 0 := by
          rw [← hdv_to]; exact u8_eq_const_iff dv 0 (by decide)
        by_cases hc : k.toNat = 0 ∧ dig_len.toNat > 1 ∧ specDigitVal (surface[dig_start.toNat]!) is_kanji = 0
        · have hdv0' : dv = (0 : UInt8) := hdv0.mpr (by rw [hc.1, Nat.add_zero]; exact hc.2.2)
          simp [lz1, hc, hk0.mpr hc.1, hdl1.mpr hc.2.1, hdv0']
        · have hbf : ((decide (k = (0 : UInt32)) && decide (dig_len > (1 : UInt32))) && decide (dv = (0 : UInt8))) = false := by
            apply Bool.eq_false_iff.mpr; intro ht
            have hp1 := Bool.and_eq_true_iff.mp ht
            have hp2 := Bool.and_eq_true_iff.mp hp1.1
            have hk0' := hk0.mp (of_decide_eq_true hp2.1)
            have hdl1' := hdl1.mp (of_decide_eq_true hp2.2)
            have hdv0' := hdv0.mp (of_decide_eq_true hp1.2)
            rw [hk0', Nat.add_zero] at hdv0'
            exact hc ⟨hk0', hdl1', hdv0'⟩
          simp [lz1, hc, hbf]
      obtain ⟨cur1, hcur1_eq, hs1⟩ := match_single_digit_spec cur_d dv reading false hsz
      rw [hdv_to] at hs1
      by_cases hdead : cur1.lo = (0 : UInt64) ∧ cur1.hi = false
      · have hbody : match_japanese_integer__loop0_body surface dig_start dig_len is_kanji reading lz cur_d k =
            .ok (1, none, lz1, cur1, k) := by
          unfold match_japanese_integer__loop0_body
          simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd_dk, hadd_dk_to,
            aget_ok_val surface (dig_start.toNat + k.toNat) hdk_lt, hdv_ok, hdv255, decide_false,
            Bool.false_eq_true, ↓reduceIte]
          by_cases hcond : ((decide (k = (0 : UInt32)) && decide (dig_len > (1 : UInt32))) && decide (dv = (0 : UInt8))) = true <;>
            simp [lz1, hcond, hcur1_eq, hdead.1, hdead.2]
        refine ⟨lz1, cur1, k, ?_, ?_, hlz1_eq⟩
        · unfold match_japanese_integer__loop0
          have hnn : ¬ (((dig_len.toNat : Int) - (k.toNat : Int)) < 0) := by omega
          simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
        · have hcur1_zero : cur1 = { lo := 0, hi := false } := by
            cases cur1; simp only at hdead; rw [hdead.1, hdead.2]
          have hs_seq := maskStep_zero_seq (Q := specDigitSeq surface dig_start.toNat is_kanji reading rem (k.toNat + 1)) hs1 hdead.1 hdead.2
          rw [hcur1_zero]
          exact maskStep_congr hs_seq (fun i j => by unfold specDigitSeq; simp [hdv_ne])
      · have hnd : (decide (cur1.lo = (0 : UInt64)) && (!cur1.hi)) = false := by
          apply Bool.eq_false_iff.mpr; intro ht
          have hp := Bool.and_eq_true_iff.mp ht
          exact hdead ⟨of_decide_eq_true hp.1, Bool.eq_false_iff.mpr (by simpa using hp.2)⟩
        have hk1 : k.toNat + (1 : UInt32).toNat < 4294967296 := by
          have : MAX_SURFACE_RUNES.toNat = 128 := rfl; have : (1 : UInt32).toNat = 1 := rfl; omega
        have hk1_to : (k + (1 : UInt32)).toNat = k.toNat + 1 := by rw [u32_add_toNat hk1]; rfl
        have hbody : match_japanese_integer__loop0_body surface dig_start dig_len is_kanji reading lz cur_d k =
            .ok (0, none, lz1, cur1, k + 1) := by
          unfold match_japanese_integer__loop0_body
          simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd_dk, hadd_dk_to,
            aget_ok_val surface (dig_start.toNat + k.toNat) hdk_lt, hdv_ok, hdv255, decide_false,
            Bool.false_eq_true, ↓reduceIte]
          by_cases hcond : ((decide (k = (0 : UInt32)) && decide (dig_len > (1 : UInt32))) && decide (dv = (0 : UInt8))) = true <;>
            simp [lz1, hcond, hcur1_eq, hnd, u32_add_ok hk1]
        have hdec : match_japanese_integer__loop0_m surface dig_start dig_len is_kanji reading lz1 cur1 (k + 1) <
                    match_japanese_integer__loop0_m surface dig_start dig_len is_kanji reading lz cur_d k := by
          unfold match_japanese_integer__loop0_m match_japanese_integer__loop0_measure; simp only [pure, Except.pure, hk1_to]; omega
        obtain ⟨lz', out_d, k', hrec, hs_rec, hlz_rec⟩ := ih lz1 cur1 (k + 1) (by omega) (by omega)
        rw [hk1_to] at hs_rec hlz_rec
        have hnlz_rec : ¬ (k.toNat + 1 = 0 ∧ dig_len.toNat > 1 ∧ specDigitVal (surface[dig_start.toNat]!) is_kanji = 0) := by omega
        simp only [hnlz_rec, ↓reduceIte] at hlz_rec
        refine ⟨lz', out_d, k', ?_, ?_, by rw [hlz_rec, hlz1_eq]⟩
        · unfold match_japanese_integer__loop0
          have hnn : ¬ (((dig_len.toNat : Int) - (k.toNat : Int)) < 0) := by omega
          have hltm : (((dig_len.toNat : Int) - ((k + 1).toNat : Int)) < ((dig_len.toNat : Int) - (k.toNat : Int))) := by
            rw [hk1_to]; omega
          simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
            bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, Nat.zero_ne_one,
            hdec, hrec, match_japanese_integer__loop0_measure, hltm]
        · exact maskStep_congr (maskStep_seq hs1 hs_rec) (fun i j => by unfold specDigitSeq; simp [hdv_ne])

theorem match_japanese_integer_spec (mask : Mask) (val : UInt64) (has_val : Bool)
    (surface : Array UInt32) (dig_start dig_len : UInt32) (is_kanji : Bool) (reading : Array UInt32)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat)
    (hssz : surface.size ≤ MAX_SURFACE_RUNES.toNat) :
    ∃ out, match_japanese_integer mask val has_val surface dig_start dig_len is_kanji reading = .ok out ∧
      MaskStep mask out (specJapaneseInt val.toNat has_val surface dig_start.toNat dig_len.toNat is_kanji reading) := by
  have hssz128 : surface.size ≤ 128 := hssz
  unfold match_japanese_integer
  by_cases h0 : mask.lo = (0 : UInt64)
  · refine ⟨{ lo := 0, hi := false }, by simp [h0, pure, Except.pure],
      maskStep_of_lo_zero mask _ h0 (fun i j h => specJapaneseInt_dom h)⟩
  · simp only [h0, decide_false, Bool.false_eq_true, ↓reduceIte]
    have hlen_ok := u32_len_ok (n := surface.size) (by omega)
    let n_surf : UInt32 := UInt32.ofNat surface.size
    have hns_to : n_surf.toNat = surface.size := u32_ofNat_toNat (by omega)
    -- Step A: digit-by-digit pass (CPS over any continuation `k`)
    have hstepA : ∃ (lz : Bool) (out_d : Mask),
        (∀ (k : Bool → Mask → Except RavenFault Mask),
          (do
            let mut out : Mask := ({ lo := (0 : UInt64), hi := false } : Mask)
            let mut leading_zero : Bool := false
            let t2 ← (if ((decide (dig_len > (0 : UInt32))) && (decide (dig_start ≤ n_surf))) then
              (do let x1 ← (raven_sub_u32 n_surf dig_start); pure (decide (dig_len ≤ x1)))
            else pure false)
            if t2 then
              let mut cur_d : Mask := mask
              let mut k_idx : UInt32 := (0 : UInt32)
              let t8 ← match_japanese_integer__loop0 surface dig_start dig_len is_kanji reading leading_zero cur_d k_idx
              leading_zero := t8.2.1
              cur_d := t8.2.2.1
              k_idx := t8.2.2.2
              out := ({ lo := (out.lo ||| cur_d.lo), hi := (out.hi || cur_d.hi) } : Mask)
            k leading_zero out) = k lz out_d) ∧
        MaskStep mask out_d (fun i j => dig_len.toNat > 0 ∧ dig_start.toNat + dig_len.toNat ≤ surface.size ∧
          specDigitSeq surface dig_start.toNat is_kanji reading dig_len.toNat 0 i j) ∧
        (lz = true ↔ ((dig_len.toNat > 0 ∧ dig_start.toNat + dig_len.toNat ≤ surface.size) ∧
          dig_len.toNat > 1 ∧ specDigitVal (surface[dig_start.toNat]!) is_kanji = 0)) := by
      by_cases hdig : dig_len.toNat > 0 ∧ dig_start.toNat + dig_len.toNat ≤ surface.size
      · have hdl_gt : dig_len > (0 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (0 : UInt32).toNat = 0 := rfl; omega)
        have hds_le : dig_start ≤ n_surf := UInt32.le_iff_toNat_le.mpr (by omega)
        have hsub : dig_start.toNat ≤ n_surf.toNat := by omega
        have hsub_to : (n_surf - dig_start).toNat = surface.size - dig_start.toNat := by rw [u32_sub_toNat hsub, hns_to]
        have hdl_le : dig_len ≤ n_surf - dig_start := UInt32.le_iff_toNat_le.mpr (by omega)
        obtain ⟨lz', out_d, k', hloop, hs_d, hlz_eq⟩ :=
          match_japanese_integer_loop0_spec surface dig_start dig_len is_kanji reading hsz hssz hdig.2
            dig_len.toNat false mask 0 (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
        have hz0 : (0 : UInt32).toNat = 0 := rfl
        rw [hz0] at hs_d hlz_eq
        refine ⟨lz', { lo := (0 : UInt64) ||| out_d.lo, hi := false || out_d.hi }, ?_, ?_, ?_⟩
        · intro k
          simp only [hdl_gt, hds_le, decide_true, Bool.and_self, ↓reduceIte,
            bind, Except.bind, u32_sub_ok hsub, hdl_le, hloop, pure, Except.pure]
        · have heq_m : ({ lo := (0 : UInt64) ||| out_d.lo, hi := false || out_d.hi } : Mask) = out_d := by
            cases out_d; simp
          rw [heq_m]
          exact maskStep_congr hs_d (fun i j => by simp [hdig.1, hdig.2])
        · rw [hlz_eq]; simp [hdig.1, hdig.2]
      · have ht2f :
            (if ((decide (dig_len > (0 : UInt32))) && (decide (dig_start ≤ n_surf))) = true then
              (do let x1 ← raven_sub_u32 n_surf dig_start; pure (decide (dig_len ≤ x1)))
            else pure false) = .ok false := by
          by_cases h1 : dig_len.toNat > 0 ∧ dig_start.toNat ≤ surface.size
          · have hdl_gt : dig_len > (0 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (0 : UInt32).toNat = 0 := rfl; omega)
            have hds_le : dig_start ≤ n_surf := UInt32.le_iff_toNat_le.mpr (by omega)
            have hsub : dig_start.toNat ≤ n_surf.toNat := by omega
            have hsub_to : (n_surf - dig_start).toNat = surface.size - dig_start.toNat := by rw [u32_sub_toNat hsub, hns_to]
            have hdl_ng : ¬ (dig_len ≤ n_surf - dig_start) := fun h => by
              have := UInt32.le_iff_toNat_le.mp h; omega
            simp [hdl_gt, hds_le, u32_sub_ok hsub, hdl_ng, bind, Except.bind, pure, Except.pure]
          · have hbf : (decide (dig_len > (0 : UInt32)) && decide (dig_start ≤ n_surf)) = false := by
              apply Bool.eq_false_iff.mpr; intro ht
              have hp := Bool.and_eq_true_iff.mp ht
              have h1a := UInt32.lt_iff_toNat_lt.mp (of_decide_eq_true hp.1)
              have h1b := UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)
              have : (0 : UInt32).toNat = 0 := rfl
              exact h1 ⟨by omega, by omega⟩
            simp [hbf, pure, Except.pure]
        refine ⟨false, { lo := 0, hi := false }, ?_, ?_, ?_⟩
        · intro k
          simp only [bind, Except.bind, pure, Except.pure] at ht2f ⊢
          rw [ht2f]; rfl
        · exact maskStep_congr (maskStep_empty mask) (fun i j => by
            unfold relEmpty; constructor
            · exact False.elim
            · intro ⟨h1, h2, _⟩; exact hdig ⟨h1, h2⟩)
        · constructor
          · intro hf; exact False.elim (Bool.false_ne_true hf)
          · intro ⟨hd, _⟩; exact False.elim (hdig hd)
    obtain ⟨lz, out_d, hstepA_cps, hsA, hlz_iff⟩ := hstepA
    -- Step B: positional pass
    let contB (leading_zero : Bool) (out : Mask) : Except RavenFault Mask := do
      if ((!has_val) || leading_zero) then
        return out
      if (decide (val = (0 : UInt64))) then
        let mut z : Mask ← (_root_.Verify.match_single_digit mask (0 : UInt8) reading false)
        return ({ lo := (out.lo ||| z.lo), hi := (out.hi || z.hi) } : Mask)
      if (decide (val > (9999999999999999 : UInt64))) then
        return out
      let mut cur : Mask := mask
      let mut cho : UInt64 := (val / (1000000000000 : UInt64))
      let mut oku : UInt64 := ((val / (100000000 : UInt64)) % (10000 : UInt64))
      let mut man : UInt64 := ((val / (10000 : UInt64)) % (10000 : UInt64))
      let mut rem : UInt64 := (val % (10000 : UInt64))
      if (decide (cho > (0 : UInt64))) then
        let t9 ← (_root_.Verify.match_group_9999 cur cho false reading)
        cur := t9
        let t10 ← (_root_.Verify.advance_lit cur reading (411425 : UInt64) (3 : UInt32) false)
        cur := t10
      if (decide (oku > (0 : UInt64))) then
        let t11 ← (_root_.Verify.match_group_9999 cur oku false reading)
        cur := t11
        let t12 ← (_root_.Verify.advance_lit cur reading (3850 : UInt64) (2 : UInt32) false)
        cur := t12
      if (decide (man > (0 : UInt64))) then
        let t13 ← (_root_.Verify.match_group_9999 cur man false reading)
        cur := t13
        let t14 ← (_root_.Verify.advance_lit cur reading (21310 : UInt64) (2 : UInt32) false)
        cur := t14
      if (decide (rem > (0 : UInt64))) then
        let t15 ← (_root_.Verify.match_group_9999 cur rem true reading)
        cur := t15
      return ({ lo := (out.lo ||| cur.lo), hi := (out.hi || cur.hi) } : Mask)
    have hpos_step : ∃ (out_all : Mask), contB lz out_d = .ok out_all ∧
        MaskStep mask out_all (specJapaneseInt val.toNat has_val surface dig_start.toNat dig_len.toNat is_kanji reading) := by
      dsimp only [contB]
      by_cases hskip : (!has_val) || lz
      · refine ⟨out_d, by simp [hskip, pure, Except.pure], ?_⟩
        exact maskStep_congr hsA (fun i j => by
          unfold specJapaneseInt; dsimp only
          constructor
          · intro h; exact Or.inl ⟨⟨h.1, h.2.1⟩, h.2.2⟩
          · rintro (⟨⟨h1, h2⟩, h3⟩ | ⟨hhv, hnlz, _⟩)
            · exact ⟨h1, h2, h3⟩
            · rw [hhv] at hskip; simp at hskip; exact False.elim (hnlz (hlz_iff.mp hskip)))
      · have hhv : has_val = true := by cases has_val <;> simp at hskip ⊢
        have hlzf : lz = false := by cases lz <;> simp [hhv] at hskip ⊢
        have hnlz : ¬ ((dig_len.toNat > 0 ∧ dig_start.toNat + dig_len.toNat ≤ surface.size) ∧
                       dig_len.toNat > 1 ∧ specDigitVal (surface[dig_start.toNat]!) is_kanji = 0) := by
          intro hc; exact Bool.false_ne_true (hlzf.symm.trans (hlz_iff.mpr hc))
        simp only [hskip]
        by_cases hv0 : val = (0 : UInt64)
        · subst hv0
          obtain ⟨z, hz_eq, hs_z⟩ := match_single_digit_spec mask 0 reading false hsz
          refine ⟨{ lo := out_d.lo ||| z.lo, hi := out_d.hi || z.hi },
            by simp [hz_eq, bind, Except.bind, pure, Except.pure], ?_⟩
          exact maskStep_congr (maskStep_or hsA hs_z) (fun i j => by
            unfold relOr specJapaneseInt specPositionalInt; dsimp only
            have hz0 : (0 : UInt64).toNat = 0 := rfl
            simp only [hz0, hhv, ↓reduceIte, true_and]
            constructor
            · rintro (⟨h1, h2, h3⟩ | h4)
              · exact Or.inl ⟨⟨h1, h2⟩, h3⟩
              · exact Or.inr ⟨hnlz, h4⟩
            · rintro (⟨⟨h1, h2⟩, h3⟩ | ⟨_, h4⟩)
              · exact Or.inl ⟨h1, h2, h3⟩
              · exact Or.inr h4)
        · simp only [hv0, decide_false, Bool.false_eq_true, ↓reduceIte]
          have hv0_n : val.toNat ≠ 0 := fun h => hv0 (u64_eq h)
          by_cases hvbig : val > (9999999999999999 : UInt64)
          · have hvbig_n : val.toNat > 9999999999999999 := UInt64.lt_iff_toNat_lt.mp hvbig
            refine ⟨out_d, by simp [hvbig, pure, Except.pure], ?_⟩
            exact maskStep_congr hsA (fun i j => by
              unfold specJapaneseInt specPositionalInt; dsimp only
              simp [hv0_n, hvbig_n, hhv, hnlz, and_assoc])
          · simp only [hvbig, decide_false, Bool.false_eq_true, ↓reduceIte]
            have hvbig_n : ¬ (val.toNat > 9999999999999999) := fun h =>
              hvbig (UInt64.lt_iff_toNat_lt.mpr (by have : (9999999999999999 : UInt64).toNat = 9999999999999999 := rfl; omega))
            let cho : UInt64 := val / (1000000000000 : UInt64)
            let oku : UInt64 := (val / (100000000 : UInt64)) % (10000 : UInt64)
            let man : UInt64 := (val / (10000 : UInt64)) % (10000 : UInt64)
            let rem : UInt64 := val % (10000 : UInt64)
            have hcho_to : cho.toNat = val.toNat / 1000000000000 := by simp [cho, UInt64.toNat_div]
            have hoku_to : oku.toNat = (val.toNat / 100000000) % 10000 := by simp [oku, UInt64.toNat_mod, UInt64.toNat_div]
            have hman_to : man.toNat = (val.toNat / 10000) % 10000 := by simp [man, UInt64.toNat_mod, UInt64.toNat_div]
            have hrem_to : rem.toNat = val.toNat % 10000 := by simp [rem, UInt64.toNat_mod]
            have hstep_group : ∀ (c : Mask) (g : UInt64) (lit : UInt64) (llen : UInt32),
                ∃ c' : Mask,
                  (∀ (k : Mask → Except RavenFault Mask),
                    (do
                      let mut cur := c
                      if decide (g > (0 : UInt64)) then
                        let t1 ← match_group_9999 cur g false reading
                        cur := t1
                        let t2 ← advance_lit cur reading lit llen false
                        cur := t2
                      k cur) = k c') ∧
                  MaskStep c c' (if g.toNat > 0 then relSeq (specGroup9999 g.toNat false reading) (specLit reading lit llen.toNat false) else (· = ·)) := by
              intro c g lit llen
              by_cases hg : g > (0 : UInt64)
              · have hgn : g.toNat > 0 := by have := UInt64.lt_iff_toNat_lt.mp hg; have : (0 : UInt64).toNat = 0 := rfl; omega
                obtain ⟨t, ht, hst⟩ := match_group_9999_spec c g false reading hsz
                obtain ⟨c', hc', hsc'⟩ := advance_lit_spec t reading lit llen false hsz
                refine ⟨c', fun k => by simp only [hg, decide_true, ↓reduceIte, bind, Except.bind, ht, hc'], ?_⟩
                simp only [hgn, ↓reduceIte]; exact maskStep_seq hst hsc'
              · have hgn : ¬ (g.toNat > 0) := fun h => hg (UInt64.lt_iff_toNat_lt.mpr (by have : (0 : UInt64).toNat = 0 := rfl; omega))
                refine ⟨c, fun k => by simp only [hg, decide_false, Bool.false_eq_true, ↓reduceIte], ?_⟩
                simp only [hgn, ↓reduceIte]; exact maskStep_id c
            obtain ⟨c1, hc1, hs1⟩ := hstep_group mask cho LIT_CHOU 3
            obtain ⟨c2, hc2, hs2⟩ := hstep_group c1 oku LIT_OKU 2
            obtain ⟨c3, hc3, hs3⟩ := hstep_group c2 man LIT_MAN 2
            have hstep_rem : ∃ c4 : Mask,
                (∀ (k : Mask → Except RavenFault Mask),
                  (do
                    let mut cur := c3
                    if decide (rem > (0 : UInt64)) then
                      let t ← match_group_9999 cur rem true reading
                      cur := t
                    k cur) = k c4) ∧
                MaskStep c3 c4 (if rem.toNat > 0 then specGroup9999 rem.toNat true reading else (· = ·)) := by
              by_cases hr : rem > (0 : UInt64)
              · have hrn : rem.toNat > 0 := by have := UInt64.lt_iff_toNat_lt.mp hr; have : (0 : UInt64).toNat = 0 := rfl; omega
                obtain ⟨c4, hc4, hsc4⟩ := match_group_9999_spec c3 rem true reading hsz
                exact ⟨c4, fun k => by simp only [hr, decide_true, ↓reduceIte, bind, Except.bind, hc4], by simp only [hrn, ↓reduceIte]; exact hsc4⟩
              · have hrn : ¬ (rem.toNat > 0) := fun h => hr (UInt64.lt_iff_toNat_lt.mpr (by have : (0 : UInt64).toNat = 0 := rfl; omega))
                exact ⟨c3, fun k => by simp only [hr, decide_false, Bool.false_eq_true, ↓reduceIte], by simp only [hrn, ↓reduceIte]; exact maskStep_id c3⟩
            obtain ⟨c4, hc4, hs4⟩ := hstep_rem
            have hs_pos := maskStep_seq (maskStep_seq (maskStep_seq hs1 hs2) hs3) hs4
            refine ⟨{ lo := out_d.lo ||| c4.lo, hi := out_d.hi || c4.hi }, ?_, ?_⟩
            · let k4 (cur : Mask) : Except RavenFault Mask :=
                pure ({ lo := out_d.lo ||| cur.lo, hi := out_d.hi || cur.hi } : Mask)
              let k3 (cur : Mask) : Except RavenFault Mask := do
                let mut cur := cur
                if decide (rem > (0 : UInt64)) then
                  let t15 ← match_group_9999 cur rem true reading
                  cur := t15
                k4 cur
              let k2 (cur : Mask) : Except RavenFault Mask := do
                let mut cur := cur
                if decide (man > (0 : UInt64)) then
                  let t13 ← match_group_9999 cur man false reading
                  cur := t13
                  let t14 ← advance_lit cur reading (21310 : UInt64) (2 : UInt32) false
                  cur := t14
                k3 cur
              let k1 (cur : Mask) : Except RavenFault Mask := do
                let mut cur := cur
                if decide (oku > (0 : UInt64)) then
                  let t11 ← match_group_9999 cur oku false reading
                  cur := t11
                  let t12 ← advance_lit cur reading (3850 : UInt64) (2 : UInt32) false
                  cur := t12
                k2 cur
              have h1 := hc1 k1
              have h2 := hc2 k2
              have h3 := hc3 k3
              have h4 := hc4 k4
              dsimp only [LIT_CHOU] at h1
              dsimp only [LIT_OKU] at h2
              dsimp only [LIT_MAN] at h3
              exact h1.trans (h2.trans (h3.trans h4))
            · exact maskStep_congr (maskStep_or hsA hs_pos) (fun i j => by
                unfold relOr specJapaneseInt specPositionalInt; dsimp only
                simp only [hv0_n, hvbig_n, ↓reduceIte, hhv, hnlz, not_false_eq_true, true_and,
                  hcho_to, hoku_to, hman_to, hrem_to]
                have hl3 : (3 : UInt32).toNat = 3 := rfl
                have hl2 : (2 : UInt32).toNat = 2 := rfl
                simp only [hl3, hl2]
                constructor
                · rintro (⟨h1, h2, h3⟩ | ⟨m3, ⟨m2, ⟨m1, a1, a2⟩, a3⟩, a4⟩)
                  · exact Or.inl ⟨⟨h1, h2⟩, h3⟩
                  · exact Or.inr ⟨m1, a1, m2, a2, m3, a3, a4⟩
                · rintro (⟨⟨h1, h2⟩, h3⟩ | ⟨m1, a1, m2, a2, m3, a3, a4⟩)
                  · exact Or.inl ⟨h1, h2, h3⟩
                  · exact Or.inr ⟨m3, ⟨m2, ⟨m1, a1, a2⟩, a3⟩, a4⟩)
    obtain ⟨out_all, hpos_eq, hs_all⟩ := hpos_step
    refine ⟨out_all, ?_, hs_all⟩
    simp only [bind, Except.bind, hlen_ok]
    exact (hstepA_cps contB).trans hpos_eq

/-- Round 8 fraction repair corollary: passing `dig_len = 0` accepts positional readings only. -/
theorem match_japanese_integer_positional_only (mask : Mask) (val : UInt64)
    (surface : Array UInt32) (reading : Array UInt32)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat)
    (hssz : surface.size ≤ MAX_SURFACE_RUNES.toNat) :
    ∃ out, match_japanese_integer mask val true surface 0 0 false reading = .ok out ∧
      MaskStep mask out (specPositionalInt val.toNat reading) := by
  obtain ⟨out, hok, hs⟩ := match_japanese_integer_spec mask val true surface 0 0 false reading hsz hssz
  exact ⟨out, hok, maskStep_congr hs (fun i j => by
    unfold specJapaneseInt; have hz : (0 : UInt32).toNat = 0 := rfl; simp [hz])⟩

theorem match_japanese_integer_ok (mask : Mask) (val : UInt64) (has_val : Bool)
    (surface : Array UInt32) (dig_start dig_len : UInt32) (is_kanji : Bool) (reading : Array UInt32)
    (hsz : reading.size ≤ MAX_READING_RUNES.toNat)
    (hssz : surface.size ≤ MAX_SURFACE_RUNES.toNat) :
    match_japanese_integer_no_fault mask val has_val surface dig_start dig_len is_kanji reading := by
  obtain ⟨out, hok, _⟩ := match_japanese_integer_spec mask val has_val surface dig_start dig_len is_kanji reading hsz hssz
  unfold match_japanese_integer_no_fault; rw [hok]; rfl

theorem match_japanese_integer_ok_witness :
    ∃ (_ : Mask) (_ : UInt64) (_ : Bool) (surface : Array UInt32) (_ _ : UInt32) (_ : Bool) (reading : Array UInt32),
      ∃ (_ : reading.size ≤ MAX_READING_RUNES.toNat),
      ∃ (_ : surface.size ≤ MAX_SURFACE_RUNES.toNat), True :=
  ⟨{ lo := 0, hi := false }, 0, true, #[], 0, 0, false, #[], by decide, by decide, trivial⟩

-- ============================================================================
-- 13. `parse_arabic_int`
-- ============================================================================

def isCommaCodepoint (r : UInt32) : Bool :=
  decide (r.toNat = 0x2C ∨ r.toNat = 0xFF0C)

/-- Independent recursive scan of leading Arabic digits (rejecting runs > 64 digits). -/
def specArabicLead (surface : Array UInt32) :
    Nat → Nat → Nat → Nat → Nat → Bool → Option (Nat × Nat × Nat × Nat × Bool)
  | 0, cur, nd, fd, v, ov => some (cur, nd, fd, v, ov)
  | fuel + 1, cur, nd, fd, v, ov =>
    if cur < surface.size then
      let d := specDigitVal (surface[cur]!) false
      if d = 255 then some (cur, nd, fd, v, ov)
      else if nd ≥ 64 then none
      else
        let fd' := if nd = 0 then d else fd
        let nd' := nd + 1
        let v' := if nd' ≤ 16 then v * 10 + d else v
        let ov' := if nd' ≤ 16 then ov else true
        specArabicLead surface fuel (cur + 1) nd' fd' v' ov'
    else some (cur, nd, fd, v, ov)

/-- Independent recursive scan of one post-comma digit group. -/
def specArabicGroup (surface : Array UInt32) :
    Nat → Bool → Nat → Nat → Nat → Bool → Nat → (Bool × Nat × Nat × Nat × Bool × Nat)
  | 0, vg, scan, tnd, tv, tov, gl => (vg, scan, tnd, tv, tov, gl)
  | fuel + 1, vg, scan, tnd, tv, tov, gl =>
    if scan < surface.size then
      let d := specDigitVal (surface[scan]!) false
      if d = 255 then (vg, scan, tnd, tv, tov, gl)
      else
        let vg' := if tnd ≥ 64 then false else vg
        let tnd' := tnd + 1
        let gl' := gl + 1
        let tv' := if tnd' ≤ 16 then tv * 10 + d else tv
        let tov' := if tnd' ≤ 16 then tov else true
        specArabicGroup surface fuel vg' (scan + 1) tnd' tv' tov' gl'
    else (vg, scan, tnd, tv, tov, gl)

/-- Independent recursive scan of strict `,ddd` groups after the leading group. -/
def specArabicCommas (surface : Array UInt32) :
    Nat → Bool → Nat → Nat → Nat → Bool → (Bool × Nat × Nat × Nat × Bool)
  | 0, vg, scan, tnd, tv, tov => (vg, scan, tnd, tv, tov)
  | fuel + 1, vg, scan, tnd, tv, tov =>
    if scan + 1 < surface.size ∧ isCommaCodepoint (surface[scan]!) then
      if specDigitVal (surface[scan + 1]!) false = 255 then (vg, scan, tnd, tv, tov)
      else
        let (vg1, scan1, tnd1, tv1, tov1, gl) :=
          specArabicGroup surface (surface.size - (scan + 1)) vg (scan + 1) tnd tv tov 0
        let vg2 := if gl ≠ 3 then false else vg1
        specArabicCommas surface fuel vg2 scan1 tnd1 tv1 tov1
    else (vg, scan, tnd, tv, tov)

/-- Independent specification of `parse_arabic_int`. -/
def specParseArabicInt (surface : Array UInt32) (start : Nat) (allow_commas : Bool) : Parsed_Num :=
  let fail : Parsed_Num := { end_pos := UInt32.ofNat start, val := 0, n_digits := 0, has_val := false, ok := false }
  if start ≥ surface.size then fail
  else
    match specArabicLead surface (surface.size - start) start 0 0 0 false with
    | none => fail
    | some (cur, nd, fd, v, ov) =>
      if nd = 0 then fail
      else
        if allow_commas ∧ cur + 1 < surface.size ∧ isCommaCodepoint (surface[cur]!) ∧
           specDigitVal (surface[cur + 1]!) false ≠ 255 then
          let vg0 := decide (1 ≤ nd ∧ nd ≤ 3 ∧ fd ≠ 0)
          let (vg, scan, _, tv, tov) :=
            specArabicCommas surface (surface.size - cur) vg0 cur nd v ov
          if vg && !tov then
            { end_pos := UInt32.ofNat scan, val := UInt64.ofNat tv, n_digits := 0, has_val := true, ok := true }
          else
            let lz := decide (nd > 1 ∧ fd = 0)
            { end_pos := UInt32.ofNat cur, val := UInt64.ofNat v, n_digits := UInt32.ofNat nd,
              has_val := !lz && !ov, ok := true }
        else
          let lz := decide (nd > 1 ∧ fd = 0)
          { end_pos := UInt32.ofNat cur, val := UInt64.ofNat v, n_digits := UInt32.ofNat nd,
            has_val := !lz && !ov, ok := true }

private theorem pow10_lt_u64 (k : Nat) (hk : k ≤ 16) : 10 ^ k < 18446744073709551616 := by
  have hle : 10 ^ k ≤ 10 ^ 16 := Nat.pow_le_pow_right (by decide) hk
  have h16 : 10 ^ 16 < 18446744073709551616 := by decide
  omega

private theorem specDigitVal_le9 (r : UInt32) (ik : Bool) (hne : specDigitVal r ik ≠ 255) :
    specDigitVal r ik ≤ 9 := by
  unfold specDigitVal at hne ⊢
  cases ik
  · simp only [Bool.not_false, ↓reduceIte] at hne ⊢
    by_cases h1 : r.toNat ≥ 0x30 ∧ r.toNat ≤ 0x39
    · simp only [h1, and_self, ↓reduceIte]; omega
    · simp only [h1, ↓reduceIte] at hne ⊢
      by_cases h2 : r.toNat ≥ 0xFF10 ∧ r.toNat ≤ 0xFF19
      · simp only [h2, and_self, ↓reduceIte]; omega
      · simp only [h2, ↓reduceIte] at hne; exact absurd rfl hne
  · simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte] at hne ⊢
    by_cases h0 : r.toNat = 0x3007 ∨ r.toNat = 0x96F6; · simp [h0]
    by_cases h1 : r.toNat = 0x4E00; · simp [h1]
    by_cases h2 : r.toNat = 0x4E8C; · simp [h2]
    by_cases h3 : r.toNat = 0x4E09; · simp [h3]
    by_cases h4 : r.toNat = 0x56DB; · simp [h4]
    by_cases h5 : r.toNat = 0x4E94; · simp [h5]
    by_cases h6 : r.toNat = 0x516D; · simp [h6]
    by_cases h7 : r.toNat = 0x4E03; · simp [h7]
    by_cases h8 : r.toNat = 0x516B; · simp [h8]
    by_cases h9 : r.toNat = 0x4E5D; · simp [h9]
    simp [h0, h1, h2, h3, h4, h5, h6, h7, h8, h9] at hne

private theorem parse_arabic_loop0_spec (surface : Array UInt32) (fail : Parsed_Num) (n : UInt32)
    (hn : n.toNat = surface.size) (hssz : surface.size ≤ 128)
    (rem : Nat) (cur nd : UInt32) (fd : UInt8) (v : UInt64) (ov : Bool)
    (hrem : surface.size - cur.toNat = rem) (hcur : cur.toNat ≤ surface.size)
    (hnd : nd.toNat ≤ cur.toNat) (hnd64 : nd.toNat ≤ 64)
    (hv : v.toNat < 10 ^ (min nd.toNat 16)) :
    ∃ r cur' nd' fd' v' ov',
      parse_arabic_int__loop0 surface fail n cur nd fd v ov = .ok (r, cur', nd', fd', v', ov') ∧
      match specArabicLead surface rem cur.toNat nd.toNat fd.toNat v.toNat ov with
      | none => r = some fail
      | some (c, d, f, vl, o) =>
        r = none ∧ cur'.toNat = c ∧ nd'.toNat = d ∧ fd'.toNat = f ∧ v'.toNat = vl ∧ ov' = o ∧
        cur.toNat ≤ c ∧ c ≤ surface.size ∧ d = nd.toNat + (c - cur.toNat) ∧ d ≤ 64 ∧
        vl < 10 ^ (min d 16) := by
  induction rem generalizing cur nd fd v ov with
  | zero =>
    have hge : ¬ (cur < n) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨none, cur, nd, fd, v, ov, ?_, ?_⟩
    · unfold parse_arabic_int__loop0; simp [hge, pure, Except.pure]
    · dsimp only [specArabicLead]
      exact ⟨rfl, rfl, rfl, rfl, rfl, rfl, Nat.le_refl _, hcur, by omega, hnd64, hv⟩
  | succ rem ih =>
    have hlt_n : cur.toNat < surface.size := by omega
    have hlt_u : cur < n := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : parse_arabic_int__loop0_measure surface fail n cur nd fd v ov =
        .ok ((n.toNat : Int) - (cur.toNat : Int)) := rfl
    have hbang : surface[cur.toNat]! = surface[cur.toNat]'hlt_n := by simp [hlt_n]
    have hdv := digit_value_spec (surface[cur.toNat]'hlt_n) false
    generalize hd_def : UInt8.ofNat (specDigitVal (surface[cur.toNat]'hlt_n) false) = d
    have hdv_ok : digit_value (surface[cur.toNat]'hlt_n) false = .ok d := by rw [← hd_def]; exact hdv.1
    have hd_to : d.toNat = specDigitVal (surface[cur.toNat]!) false := by rw [← hd_def, hbang]; exact hdv.2
    by_cases hd255 : d = (255 : UInt8)
    · have hd255_n : specDigitVal (surface[cur.toNat]!) false = 255 := by rw [← hd_to, hd255]; rfl
      have hbody : parse_arabic_int__loop0_body surface fail n cur nd fd v ov =
          .ok (1, none, cur, nd, fd, v, ov) := by
        unfold parse_arabic_int__loop0_body
        simp only [bind, Except.bind, pure, Except.pure, aget_ok_val surface cur.toNat hlt_n,
          hdv_ok, hd255, decide_true, ↓reduceIte]
      refine ⟨none, cur, nd, fd, v, ov, ?_, ?_⟩
      · unfold parse_arabic_int__loop0
        have hnn : ¬ (((n.toNat : Int) - (cur.toNat : Int)) < 0) := by omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_iff_eq,
          show (1 : Nat) ≠ 2 by decide, beq_self_eq_true]
      · dsimp only [specArabicLead]; simp only [hlt_n, ↓reduceIte, hd255_n]
        exact ⟨trivial, trivial, trivial, trivial, trivial, trivial, Nat.le_refl _, hcur, by omega, hnd64, hv⟩
    · have hd_ne : specDigitVal (surface[cur.toNat]!) false ≠ 255 := fun h =>
        hd255 (u8_eq (by rw [hd_to, h]; rfl))
      have hd_le9 : d.toNat ≤ 9 := by rw [hd_to]; exact specDigitVal_le9 _ false hd_ne
      by_cases hnd_ge : nd ≥ (64 : UInt32)
      · have hnd_ge_n : nd.toNat ≥ 64 := UInt32.le_iff_toNat_le.mp hnd_ge
        have hbody : parse_arabic_int__loop0_body surface fail n cur nd fd v ov =
            .ok (2, some fail, cur, nd, fd, v, ov) := by
          unfold parse_arabic_int__loop0_body
          simp only [bind, Except.bind, pure, Except.pure, aget_ok_val surface cur.toNat hlt_n,
            hdv_ok, hd255, decide_false, Bool.false_eq_true, ↓reduceIte, hnd_ge, decide_true]
        refine ⟨some fail, cur, nd, fd, v, ov, ?_, ?_⟩
        · unfold parse_arabic_int__loop0
          have hnn : ¬ (((n.toNat : Int) - (cur.toNat : Int)) < 0) := by omega
          simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
        · simp only [specArabicLead, hlt_n, ↓reduceIte, hd_ne, hnd_ge_n]
      · have hnd_lt : nd.toNat < 64 := by
          by_cases h : 64 ≤ nd.toNat
          · exact False.elim (hnd_ge (UInt32.le_iff_toNat_le.mpr (by have : (64 : UInt32).toNat = 64 := rfl; omega)))
          · omega
        let fd1 : UInt8 := if decide (nd = (0 : UInt32)) = true then d else fd
        have hfd1_to : fd1.toNat = if nd.toNat = 0 then specDigitVal (surface[cur.toNat]!) false else fd.toNat := by
          have hz : (nd = (0 : UInt32)) ↔ nd.toNat = 0 := u32_eq_const_iff nd 0 (by decide)
          by_cases h0 : nd.toNat = 0 <;> simp [fd1, h0, hz, hd_to]
        have hnd1_add : nd.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
        have hnd1_to : (nd + (1 : UInt32)).toNat = nd.toNat + 1 := by rw [u32_add_toNat hnd1_add]; rfl
        have hcur1_add : cur.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
        have hcur1_to : (cur + (1 : UInt32)).toNat = cur.toNat + 1 := by rw [u32_add_toNat hcur1_add]; rfl
        have hstep_v : ∃ (v1 : UInt64) (ov1 : Bool),
            (if decide (nd + (1 : UInt32) ≤ (16 : UInt32)) = true then
              (do let x3 ← raven_mul_u64 v (10 : UInt64)
                  let t4 ← raven_add_u64 x3 (raven_ofint_u64 (d.toNat : Int))
                  pure (t4, ov))
            else pure (v, true)) = .ok (v1, ov1) ∧
            v1.toNat = (if nd.toNat + 1 ≤ 16 then v.toNat * 10 + d.toNat else v.toNat) ∧
            ov1 = (if nd.toNat + 1 ≤ 16 then ov else true) ∧
            v1.toNat < 10 ^ (min (nd.toNat + 1) 16) := by
          by_cases h16 : nd.toNat + 1 ≤ 16
          · have h16_u : nd + (1 : UInt32) ≤ (16 : UInt32) := UInt32.le_iff_toNat_le.mpr (by
              have : (16 : UInt32).toNat = 16 := rfl; omega)
            have hv_lt : v.toNat < 10 ^ nd.toNat := by
              have hm : min nd.toNat 16 = nd.toNat := Nat.min_eq_left (by omega)
              rw [hm] at hv; exact hv
            have hp1 : 10 ^ (nd.toNat + 1) = 10 ^ nd.toNat * 10 := Nat.pow_succ 10 nd.toNat
            have hbound : 10 ^ (nd.toNat + 1) < 18446744073709551616 := pow10_lt_u64 (nd.toNat + 1) h16
            have hmul_lt : v.toNat * (10 : UInt64).toNat < 18446744073709551616 := by
              have h10 : (10 : UInt64).toNat = 10 := rfl; rw [h10]
              have : v.toNat * 10 < 10 ^ nd.toNat * 10 := Nat.mul_lt_mul_of_pos_right hv_lt (by decide)
              omega
            have hmul := u64_mul_ok hmul_lt
            have hmul_to : (v * (10 : UInt64)).toNat = v.toNat * 10 := hmul.2
            have hd64_to : (raven_ofint_u64 (d.toNat : Int)).toNat = d.toNat := ofint_u64_nat _ (by omega)
            have hadd_lt : (v * (10 : UInt64)).toNat + (raven_ofint_u64 (d.toNat : Int)).toNat < 18446744073709551616 := by
              rw [hmul_to, hd64_to]
              have : v.toNat * 10 + d.toNat < 10 ^ nd.toNat * 10 := by omega
              omega
            have hadd := u64_add_ok hadd_lt
            refine ⟨v * (10 : UInt64) + raven_ofint_u64 (d.toNat : Int), ov, ?_, ?_, by simp [h16], ?_⟩
            · simp [h16_u, hmul.1, hadd.1, bind, Except.bind, pure, Except.pure]
            · simp only [h16, ↓reduceIte, hadd.2, hmul_to, hd64_to]
            · rw [hadd.2, hmul_to, hd64_to, Nat.min_eq_left h16, hp1]; omega
          · have h16_nu : ¬ (nd + (1 : UInt32) ≤ (16 : UInt32)) := fun h => by
              have := UInt32.le_iff_toNat_le.mp h; have : (16 : UInt32).toNat = 16 := rfl; omega
            refine ⟨v, true, by simp [h16_nu, pure, Except.pure], by simp [h16], by simp [h16], ?_⟩
            have hm1 : min nd.toNat 16 = 16 := Nat.min_eq_right (by omega)
            have hm2 : min (nd.toNat + 1) 16 = 16 := Nat.min_eq_right (by omega)
            rw [hm1] at hv; rw [hm2]; exact hv
        obtain ⟨v1, ov1, hv1_eq, hv1_to, hov1_eq, hv1_lt⟩ := hstep_v
        have hbody : parse_arabic_int__loop0_body surface fail n cur nd fd v ov =
            .ok (0, none, cur + 1, nd + 1, fd1, v1, ov1) := by
          unfold parse_arabic_int__loop0_body
          simp only [bind, Except.bind, pure, Except.pure, aget_ok_val surface cur.toNat hlt_n,
            hdv_ok, hd255, decide_false, Bool.false_eq_true, ↓reduceIte, hnd_ge, u32_add_ok hnd1_add]
          by_cases h16 : nd + (1 : UInt32) ≤ (16 : UInt32)
          · simp only [h16, decide_true, ↓reduceIte] at hv1_eq ⊢
            cases hmul : raven_mul_u64 v (10 : UInt64) with
            | error e => simp [hmul, bind, Except.bind] at hv1_eq
            | ok m =>
              cases hadd : raven_add_u64 m (raven_ofint_u64 (d.toNat : Int)) with
              | error e => simp [hmul, hadd, bind, Except.bind] at hv1_eq
              | ok a =>
                simp only [hmul, hadd, bind, Except.bind, pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at hv1_eq
                obtain ⟨rfl, rfl⟩ := hv1_eq
                by_cases hz : nd = (0 : UInt32) <;> simp [fd1, hz, hadd, u32_add_ok hcur1_add]
          · simp only [h16, decide_false, Bool.false_eq_true, ↓reduceIte, pure, Except.pure,
              Except.ok.injEq, Prod.mk.injEq] at hv1_eq ⊢
            obtain ⟨rfl, rfl⟩ := hv1_eq
            by_cases hz : nd = (0 : UInt32) <;> simp [fd1, hz, u32_add_ok hcur1_add]
        have hdec : parse_arabic_int__loop0_m surface fail n (cur + 1) (nd + 1) fd1 v1 ov1 <
                    parse_arabic_int__loop0_m surface fail n cur nd fd v ov := by
          unfold parse_arabic_int__loop0_m parse_arabic_int__loop0_measure; simp only [pure, Except.pure, hcur1_to]; omega
        obtain ⟨r, cur', nd', fd', v', ov', hrec, hpost⟩ :=
          ih (cur + 1) (nd + 1) fd1 v1 ov1 (by omega) (by omega) (by omega) (by omega) (by rw [hnd1_to]; exact hv1_lt)
        refine ⟨r, cur', nd', fd', v', ov', ?_, ?_⟩
        · unfold parse_arabic_int__loop0
          have hnn : ¬ (((n.toNat : Int) - (cur.toNat : Int)) < 0) := by omega
          have hltm : (((n.toNat : Int) - ((cur + 1).toNat : Int)) < ((n.toNat : Int) - (cur.toNat : Int))) := by
            rw [hcur1_to]; omega
          simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
            bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, Nat.zero_ne_one, show (0 : Nat) ≠ 2 by decide,
            hdec, hrec, parse_arabic_int__loop0_measure, hltm]
        · have hnd_ng : ¬ (nd.toNat ≥ 64) := by omega
          dsimp only [specArabicLead]; simp only [hlt_n, ↓reduceIte, hd_ne, hnd_ng]
          rw [hcur1_to, hnd1_to, hfd1_to, hv1_to, hov1_eq, hd_to] at hpost
          cases hsp : specArabicLead surface rem (cur.toNat + 1) (nd.toNat + 1)
              (if nd.toNat = 0 then specDigitVal (surface[cur.toNat]!) false else fd.toNat)
              (if nd.toNat + 1 ≤ 16 then v.toNat * 10 + specDigitVal (surface[cur.toNat]!) false else v.toNat)
              (if nd.toNat + 1 ≤ 16 then ov else true) with
          | none => rw [hsp] at hpost; exact hpost
          | some p =>
            rcases p with ⟨c, dd, f, vl, o⟩
            rw [hsp] at hpost
            obtain ⟨h1, h2, h3, h4, h5, h6, h7, h8, h9, h10, h11⟩ := hpost
            exact ⟨h1, h2, h3, h4, h5, h6, by omega, h8, by omega, h10, h11⟩

private theorem parse_arabic_loop2_spec (surface : Array UInt32) (n : UInt32)
    (hn : n.toNat = surface.size) (hssz : surface.size ≤ 128)
    (rem : Nat) (vg : Bool) (scan tnd : UInt32) (tv : UInt64) (tov : Bool) (gl : UInt32)
    (hrem : surface.size - scan.toNat = rem) (hscan : scan.toNat ≤ surface.size)
    (htnd : tnd.toNat ≤ scan.toNat) (hgl : gl.toNat ≤ scan.toNat)
    (hv : tv.toNat < 10 ^ (min tnd.toNat 16)) :
    ∃ vg' scan' tnd' tv' tov' gl',
      parse_arabic_int__loop2 surface n vg scan tnd tv tov gl =
        .ok (none, vg', scan', tnd', tv', tov', gl') ∧
      let res := specArabicGroup surface rem vg scan.toNat tnd.toNat tv.toNat tov gl.toNat
      vg' = res.1 ∧ scan'.toNat = res.2.1 ∧ tnd'.toNat = res.2.2.1 ∧
      tv'.toNat = res.2.2.2.1 ∧ tov' = res.2.2.2.2.1 ∧ gl'.toNat = res.2.2.2.2.2 ∧
      scan.toNat ≤ res.2.1 ∧ res.2.1 ≤ surface.size ∧ res.2.2.1 ≤ res.2.1 ∧
      res.2.2.2.1 < 10 ^ (min res.2.2.1 16) := by
  induction rem generalizing vg scan tnd tv tov gl with
  | zero =>
    have hge : ¬ (scan < n) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨vg, scan, tnd, tv, tov, gl, ?_, rfl, rfl, rfl, rfl, rfl, rfl, Nat.le_refl _, hscan, htnd, hv⟩
    unfold parse_arabic_int__loop2; simp [hge, pure, Except.pure]
  | succ rem ih =>
    have hlt_n : scan.toNat < surface.size := by omega
    have hlt_u : scan < n := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : parse_arabic_int__loop2_measure surface n vg scan tnd tv tov gl =
        .ok ((n.toNat : Int) - (scan.toNat : Int)) := rfl
    have hbang : surface[scan.toNat]! = surface[scan.toNat]'hlt_n := by simp [hlt_n]
    have hdv := digit_value_spec (surface[scan.toNat]'hlt_n) false
    generalize hd_def : UInt8.ofNat (specDigitVal (surface[scan.toNat]'hlt_n) false) = d
    have hdv_ok : digit_value (surface[scan.toNat]'hlt_n) false = .ok d := by rw [← hd_def]; exact hdv.1
    have hd_to : d.toNat = specDigitVal (surface[scan.toNat]!) false := by rw [← hd_def, hbang]; exact hdv.2
    by_cases hd255 : d = (255 : UInt8)
    · have hd255_n : specDigitVal (surface[scan.toNat]!) false = 255 := by rw [← hd_to, hd255]; rfl
      have hbody : parse_arabic_int__loop2_body surface n vg scan tnd tv tov gl =
          .ok (1, none, vg, scan, tnd, tv, tov, gl) := by
        unfold parse_arabic_int__loop2_body
        simp only [bind, Except.bind, pure, Except.pure, aget_ok_val surface scan.toNat hlt_n,
          hdv_ok, hd255, decide_true, ↓reduceIte]
      refine ⟨vg, scan, tnd, tv, tov, gl, ?_, ?_⟩
      · unfold parse_arabic_int__loop2
        have hnn : ¬ (((n.toNat : Int) - (scan.toNat : Int)) < 0) := by omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
      · dsimp only [specArabicGroup]; simp only [hlt_n, ↓reduceIte, hd255_n]
        exact ⟨trivial, trivial, trivial, trivial, trivial, trivial, Nat.le_refl _, hscan, htnd, hv⟩
    · have hd_ne : specDigitVal (surface[scan.toNat]!) false ≠ 255 := fun h =>
        hd255 (u8_eq (by rw [hd_to, h]; rfl))
      have hd_le9 : d.toNat ≤ 9 := by rw [hd_to]; exact specDigitVal_le9 _ false hd_ne
      let vg1 : Bool := if decide (tnd ≥ (64 : UInt32)) = true then false else vg
      have hvg1_eq : vg1 = if tnd.toNat ≥ 64 then false else vg := by
        have : (tnd ≥ (64 : UInt32)) ↔ tnd.toNat ≥ 64 := UInt32.le_iff_toNat_le
        by_cases h64 : tnd.toNat ≥ 64 <;> simp [vg1, h64, this]
      have htnd1_add : tnd.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have htnd1_to : (tnd + (1 : UInt32)).toNat = tnd.toNat + 1 := by rw [u32_add_toNat htnd1_add]; rfl
      have hgl1_add : gl.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hgl1_to : (gl + (1 : UInt32)).toNat = gl.toNat + 1 := by rw [u32_add_toNat hgl1_add]; rfl
      have hsc1_add : scan.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hsc1_to : (scan + (1 : UInt32)).toNat = scan.toNat + 1 := by rw [u32_add_toNat hsc1_add]; rfl
      have hstep_v : ∃ (tv1 : UInt64) (tov1 : Bool),
          (if decide (tnd + (1 : UInt32) ≤ (16 : UInt32)) = true then
            (do let x27 ← raven_mul_u64 tv (10 : UInt64)
                let t28 ← raven_add_u64 x27 (raven_ofint_u64 (d.toNat : Int))
                pure (t28, tov))
          else pure (tv, true)) = .ok (tv1, tov1) ∧
          tv1.toNat = (if tnd.toNat + 1 ≤ 16 then tv.toNat * 10 + d.toNat else tv.toNat) ∧
          tov1 = (if tnd.toNat + 1 ≤ 16 then tov else true) ∧
          tv1.toNat < 10 ^ (min (tnd.toNat + 1) 16) := by
        by_cases h16 : tnd.toNat + 1 ≤ 16
        · have h16_u : tnd + (1 : UInt32) ≤ (16 : UInt32) := UInt32.le_iff_toNat_le.mpr (by
            have : (16 : UInt32).toNat = 16 := rfl; omega)
          have hv_lt : tv.toNat < 10 ^ tnd.toNat := by
            rw [Nat.min_eq_left (by omega)] at hv; exact hv
          have hp1 : 10 ^ (tnd.toNat + 1) = 10 ^ tnd.toNat * 10 := Nat.pow_succ 10 tnd.toNat
          have hbound : 10 ^ (tnd.toNat + 1) < 18446744073709551616 := pow10_lt_u64 (tnd.toNat + 1) h16
          have hmul_lt : tv.toNat * (10 : UInt64).toNat < 18446744073709551616 := by
            have h10 : (10 : UInt64).toNat = 10 := rfl; rw [h10]
            have : tv.toNat * 10 < 10 ^ tnd.toNat * 10 := Nat.mul_lt_mul_of_pos_right hv_lt (by decide)
            omega
          have hmul := u64_mul_ok hmul_lt
          have hmul_to : (tv * (10 : UInt64)).toNat = tv.toNat * 10 := hmul.2
          have hd64_to : (raven_ofint_u64 (d.toNat : Int)).toNat = d.toNat := ofint_u64_nat _ (by omega)
          have hadd_lt : (tv * (10 : UInt64)).toNat + (raven_ofint_u64 (d.toNat : Int)).toNat < 18446744073709551616 := by
            rw [hmul_to, hd64_to]; omega
          have hadd := u64_add_ok hadd_lt
          refine ⟨tv * (10 : UInt64) + raven_ofint_u64 (d.toNat : Int), tov, ?_, ?_, by simp [h16], ?_⟩
          · simp [h16_u, hmul.1, hadd.1, bind, Except.bind, pure, Except.pure]
          · simp only [h16, ↓reduceIte, hadd.2, hmul_to, hd64_to]
          · rw [hadd.2, hmul_to, hd64_to, Nat.min_eq_left h16, hp1]; omega
        · have h16_nu : ¬ (tnd + (1 : UInt32) ≤ (16 : UInt32)) := fun h => by
            have := UInt32.le_iff_toNat_le.mp h; have : (16 : UInt32).toNat = 16 := rfl; omega
          refine ⟨tv, true, by simp [h16_nu, pure, Except.pure], by simp [h16], by simp [h16], ?_⟩
          rw [Nat.min_eq_right (by omega)] at hv; rw [Nat.min_eq_right (by omega)]; exact hv
      obtain ⟨tv1, tov1, htv1_eq, htv1_to, htov1_eq, htv1_lt⟩ := hstep_v
      have hbody : parse_arabic_int__loop2_body surface n vg scan tnd tv tov gl =
          .ok (0, none, vg1, scan + 1, tnd + 1, tv1, tov1, gl + 1) := by
        unfold parse_arabic_int__loop2_body
        simp only [bind, Except.bind, pure, Except.pure, aget_ok_val surface scan.toNat hlt_n,
          hdv_ok, hd255, decide_false, Bool.false_eq_true, ↓reduceIte, u32_add_ok htnd1_add, u32_add_ok hgl1_add]
        by_cases h16 : tnd + (1 : UInt32) ≤ (16 : UInt32)
        · simp only [h16, decide_true, ↓reduceIte] at htv1_eq ⊢
          cases hmul : raven_mul_u64 tv (10 : UInt64) with
          | error e => simp [hmul, bind, Except.bind] at htv1_eq
          | ok m =>
            cases hadd : raven_add_u64 m (raven_ofint_u64 (d.toNat : Int)) with
            | error e => simp [hmul, hadd, bind, Except.bind] at htv1_eq
            | ok a =>
              simp only [hmul, hadd, bind, Except.bind, pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at htv1_eq
              obtain ⟨rfl, rfl⟩ := htv1_eq
              by_cases h64 : tnd ≥ (64 : UInt32) <;> simp [vg1, h64, hadd, u32_add_ok hsc1_add]
        · simp only [h16, decide_false, Bool.false_eq_true, ↓reduceIte, pure, Except.pure,
            Except.ok.injEq, Prod.mk.injEq] at htv1_eq ⊢
          obtain ⟨rfl, rfl⟩ := htv1_eq
          by_cases h64 : tnd ≥ (64 : UInt32) <;> simp [vg1, h64, u32_add_ok hsc1_add]
      have hdec : parse_arabic_int__loop2_m surface n vg1 (scan + 1) (tnd + 1) tv1 tov1 (gl + 1) <
                  parse_arabic_int__loop2_m surface n vg scan tnd tv tov gl := by
        unfold parse_arabic_int__loop2_m parse_arabic_int__loop2_measure; simp only [pure, Except.pure, hsc1_to]; omega
      obtain ⟨vg', scan', tnd', tv', tov', gl', hrec, hpost⟩ :=
        ih vg1 (scan + 1) (tnd + 1) tv1 tov1 (gl + 1) (by omega) (by omega) (by omega) (by omega) (by rw [htnd1_to]; exact htv1_lt)
      refine ⟨vg', scan', tnd', tv', tov', gl', ?_, ?_⟩
      · unfold parse_arabic_int__loop2
        have hnn : ¬ (((n.toNat : Int) - (scan.toNat : Int)) < 0) := by omega
        have hltm : (((n.toNat : Int) - ((scan + 1).toNat : Int)) < ((n.toNat : Int) - (scan.toNat : Int))) := by
          rw [hsc1_to]; omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
          bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, Nat.zero_ne_one,
          hdec, hrec, parse_arabic_int__loop2_measure, hltm]
      · simp only [specArabicGroup, hlt_n, ↓reduceIte, hd_ne]
        rw [hvg1_eq, hsc1_to, htnd1_to, htv1_to, htov1_eq, hgl1_to, hd_to] at hpost
        obtain ⟨a1, a2, a3, a4, a5, a6, a7, a8, a9, a10⟩ := hpost
        exact ⟨a1, a2, a3, a4, a5, a6, by omega, a8, a9, a10⟩

private theorem specArabicCommas_fuel_indep (surface : Array UInt32) :
    ∀ (f1 f2 : Nat) (vg : Bool) (scan tnd tv : Nat) (tov : Bool),
      surface.size - scan ≤ f1 → surface.size - scan ≤ f2 →
      specArabicCommas surface f1 vg scan tnd tv tov =
      specArabicCommas surface f2 vg scan tnd tv tov := by
  intro f1
  induction f1 with
  | zero =>
    intro f2 vg scan tnd tv tov h1 h2
    have hge : ¬ (scan + 1 < surface.size) := by omega
    cases f2 with
    | zero => rfl
    | succ f2' => simp [specArabicCommas, hge]
  | succ f1 ih =>
    intro f2 vg scan tnd tv tov h1 h2
    by_cases hcond : scan + 1 < surface.size ∧ isCommaCodepoint (surface[scan]!)
    · cases f2 with
      | zero => omega
      | succ f2' =>
        simp only [specArabicCommas, hcond, and_self, ↓reduceIte]
        by_cases hd : specDigitVal (surface[scan + 1]!) false = 255
        · simp [hd]
        · simp only [hd, ↓reduceIte]
          have hge_scan : ∀ (k : Nat) (vg0 : Bool) (sc0 tn0 tv0 : Nat) (to0 : Bool) (gl0 : Nat),
              sc0 ≤ (specArabicGroup surface k vg0 sc0 tn0 tv0 to0 gl0).2.1 := by
            intro k; induction k with
            | zero => intro _ _ _ _ _ _; exact Nat.le_refl _
            | succ k ihk =>
              intro vg0 sc0 tn0 tv0 to0 gl0
              unfold specArabicGroup
              by_cases hlt_s : sc0 < surface.size
              · simp only [hlt_s, ↓reduceIte]
                by_cases hd0 : specDigitVal (surface[sc0]!) false = 255
                · simp only [hd0, ↓reduceIte]; exact Nat.le_refl _
                · simp only [hd0, ↓reduceIte]
                  have := ihk (if tn0 ≥ 64 then false else vg0) (sc0 + 1) (tn0 + 1)
                    (if tn0 + 1 ≤ 16 then tv0 * 10 + specDigitVal (surface[sc0]!) false else tv0)
                    (if tn0 + 1 ≤ 16 then to0 else true) (gl0 + 1)
                  omega
              · simp only [hlt_s, ↓reduceIte]; exact Nat.le_refl _
          have hsc_le := hge_scan (surface.size - (scan + 1)) vg (scan + 1) tnd tv tov 0
          let g := specArabicGroup surface (surface.size - (scan + 1)) vg (scan + 1) tnd tv tov 0
          have hsc_le' : scan + 1 ≤ g.2.1 := hsc_le
          exact ih f2' (if g.2.2.2.2.2 ≠ 3 then false else g.1) g.2.1 g.2.2.1 g.2.2.2.1 g.2.2.2.2.1 (by omega) (by omega)
    · cases f2 with
      | zero => simp [specArabicCommas, hcond]
      | succ f2' => simp [specArabicCommas, hcond]

private theorem comma_cond_eval (surface : Array UInt32) (n scan : UInt32)
    (hn : n.toNat = surface.size) (hssz : surface.size ≤ 128) (hscan : scan.toNat ≤ surface.size) :
    (do let x35 ← (do let x31 ← raven_add_u32 scan (1 : UInt32); pure (decide (x31 < n)))
        if x35 then
          let x34 ← (do let x32 ← raven_aget surface (scan.toNat : Int); pure (decide (x32 = (44 : UInt32))))
          if x34 then pure true
          else (do let x33 ← raven_aget surface (scan.toNat : Int); pure (decide (x33 = (65292 : UInt32))))
        else pure false) =
    .ok (decide (scan.toNat + 1 < surface.size ∧ isCommaCodepoint (surface[scan.toNat]!) = true)) := by
  have hsc1 : scan.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
  have hsc1_to : (scan + (1 : UInt32)).toNat = scan.toNat + 1 := by rw [u32_add_toNat hsc1]; rfl
  by_cases hlt : scan.toNat + 1 < surface.size
  · have hlt_u : scan + (1 : UInt32) < n := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hlt_s : scan.toNat < surface.size := by omega
    have hbang : surface[scan.toNat]! = surface[scan.toNat]'hlt_s := by simp [hlt_s]
    have hcm : isCommaCodepoint (surface[scan.toNat]!) =
        (decide ((surface[scan.toNat]'hlt_s) = (44 : UInt32)) || decide ((surface[scan.toNat]'hlt_s) = (65292 : UInt32))) := by
      rw [hbang]; unfold isCommaCodepoint
      have h1 : (surface[scan.toNat]'hlt_s = (44 : UInt32)) ↔ (surface[scan.toNat]'hlt_s).toNat = 0x2C :=
        u32_eq_const_iff _ 44 (by decide)
      have h2 : (surface[scan.toNat]'hlt_s = (65292 : UInt32)) ↔ (surface[scan.toNat]'hlt_s).toNat = 0xFF0C :=
        u32_eq_const_iff _ 65292 (by decide)
      by_cases c1 : (surface[scan.toNat]'hlt_s).toNat = 0x2C <;>
        by_cases c2 : (surface[scan.toNat]'hlt_s).toNat = 0xFF0C <;> simp [h1, h2, c1, c2]
    simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hsc1, hlt_u, decide_true, ↓reduceIte,
      aget_ok_val surface scan.toNat hlt_s, hcm, hlt, true_and]
    by_cases c1 : surface[scan.toNat]'hlt_s = (44 : UInt32) <;>
      by_cases c2 : surface[scan.toNat]'hlt_s = (65292 : UInt32) <;> simp [c1, c2]
  · have hng_u : ¬ (scan + (1 : UInt32) < n) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    simp [u32_add_ok hsc1, hng_u, hlt, bind, Except.bind, pure, Except.pure]

private theorem parse_arabic_loop1_spec (surface : Array UInt32) (n : UInt32)
    (hn : n.toNat = surface.size) (hssz : surface.size ≤ 128)
    (rem : Nat) (vg : Bool) (scan tnd : UInt32) (tv : UInt64) (tov : Bool)
    (hrem : surface.size - scan.toNat = rem) (hscan : scan.toNat ≤ surface.size)
    (htnd : tnd.toNat ≤ scan.toNat) (hv : tv.toNat < 10 ^ (min tnd.toNat 16)) :
    ∃ vg' scan' tnd' tv' tov',
      parse_arabic_int__loop1 surface n vg scan tnd tv tov =
        .ok (none, vg', scan', tnd', tv', tov') ∧
      let res := specArabicCommas surface rem vg scan.toNat tnd.toNat tv.toNat tov
      vg' = res.1 ∧ scan'.toNat = res.2.1 ∧ tnd'.toNat = res.2.2.1 ∧
      tv'.toNat = res.2.2.2.1 ∧ tov' = res.2.2.2.2 ∧
      scan.toNat ≤ res.2.1 ∧ res.2.1 ≤ surface.size ∧ res.2.2.2.1 < 10 ^ (min res.2.2.1 16) := by
  induction rem using Nat.strongRecOn generalizing vg scan tnd tv tov with
  | ind rem ih =>
    have hcond := comma_cond_eval surface n scan hn hssz hscan
    simp only [bind, Except.bind, pure, Except.pure] at hcond
    by_cases hc : scan.toNat + 1 < surface.size ∧ isCommaCodepoint (surface[scan.toNat]!) = true
    · have hrem_pos : rem ≥ 2 := by omega
      obtain ⟨rem', rfl⟩ : ∃ rem', rem = rem' + 1 := ⟨rem - 1, by omega⟩
      have hmcur : parse_arabic_int__loop1_measure surface n vg scan tnd tv tov =
          .ok ((n.toNat : Int) - (scan.toNat : Int)) := rfl
      have hsc1_add : scan.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hsc1_to : (scan + (1 : UInt32)).toNat = scan.toNat + 1 := by rw [u32_add_toNat hsc1_add]; rfl
      have hlt_s1 : scan.toNat + 1 < surface.size := hc.1
      have hbang1 : surface[scan.toNat + 1]! = surface[scan.toNat + 1]'hlt_s1 := by simp [hlt_s1]
      have hdv1 := digit_value_spec (surface[scan.toNat + 1]'hlt_s1) false
      generalize hd1_def : UInt8.ofNat (specDigitVal (surface[scan.toNat + 1]'hlt_s1) false) = d1
      have hdv1_ok : digit_value (surface[scan.toNat + 1]'hlt_s1) false = .ok d1 := by rw [← hd1_def]; exact hdv1.1
      have hd1_to : d1.toNat = specDigitVal (surface[scan.toNat + 1]!) false := by rw [← hd1_def, hbang1]; exact hdv1.2
      by_cases hd255 : d1 = (255 : UInt8)
      · have hd255_n : specDigitVal (surface[scan.toNat + 1]!) false = 255 := by rw [← hd1_to, hd255]; rfl
        have hbody : parse_arabic_int__loop1_body surface n vg scan tnd tv tov =
            .ok (1, none, vg, scan, tnd, tv, tov) := by
          unfold parse_arabic_int__loop1_body
          simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hsc1_add, hsc1_to,
            aget_ok_val surface (scan.toNat + 1) hlt_s1, hdv1_ok, hd255, decide_true, ↓reduceIte]
        refine ⟨vg, scan, tnd, tv, tov, ?_, ?_⟩
        · unfold parse_arabic_int__loop1
          have hnn : ¬ (((n.toNat : Int) - (scan.toNat : Int)) < 0) := by omega
          simp only [bind, Except.bind, pure, Except.pure]
          rw [hcond]
          simp only [hc, and_self, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            hmcur, hnn, hbody, beq_self_eq_true]
        · dsimp only [specArabicCommas]; simp only [hc, and_self, ↓reduceIte, hd255_n]
          exact ⟨trivial, trivial, trivial, trivial, trivial, Nat.le_refl _, hscan, hv⟩
      · have hd1_ne : specDigitVal (surface[scan.toNat + 1]!) false ≠ 255 := fun h =>
          hd255 (u8_eq (by rw [hd1_to, h]; rfl))
        obtain ⟨vg1, scan1, tnd1, tv1, tov1, gl1, hloop2, hg1, hsc1, htnd1, htv1, htov1, hgl1, hge1, hle1, htnd_le1, htv_lt1⟩ :=
          parse_arabic_loop2_spec surface n hn hssz (surface.size - (scan.toNat + 1))
            vg (scan + 1) tnd tv tov 0 (by omega) (by omega) (by omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega) hv
        rw [hsc1_to] at hg1 hsc1 htnd1 htv1 htov1 hgl1 hge1 hle1 htnd_le1 htv_lt1
        have hz0 : (0 : UInt32).toNat = 0 := rfl
        rw [hz0] at hg1 hsc1 htnd1 htv1 htov1 hgl1 hge1 hle1 htnd_le1 htv_lt1
        have hge1_sc : scan.toNat + 1 ≤ scan1.toNat := by rw [hsc1]; exact hge1
        let vg2 : Bool := if decide (gl1 ≠ (3 : UInt32)) = true then false else vg1
        have hvg2_eq : vg2 = if gl1.toNat ≠ 3 then false else vg1 := by
          have : (gl1 = (3 : UInt32)) ↔ gl1.toNat = 3 := u32_eq_const_iff gl1 3 (by decide)
          by_cases h3 : gl1.toNat = 3 <;> simp [vg2, h3, this]
        have hbody : parse_arabic_int__loop1_body surface n vg scan tnd tv tov =
            .ok (0, none, vg2, scan1, tnd1, tv1, tov1) := by
          unfold parse_arabic_int__loop1_body
          simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hsc1_add, hsc1_to,
            aget_ok_val surface (scan.toNat + 1) hlt_s1, hdv1_ok, hd255, decide_false,
            Bool.false_eq_true, ↓reduceIte, hloop2]
          by_cases h3 : gl1 ≠ (3 : UInt32) <;> simp [vg2, h3]
        have hdec : parse_arabic_int__loop1_m surface n vg2 scan1 tnd1 tv1 tov1 <
                    parse_arabic_int__loop1_m surface n vg scan tnd tv tov := by
          unfold parse_arabic_int__loop1_m parse_arabic_int__loop1_measure; simp only [pure, Except.pure]; omega
        let rem1 : Nat := surface.size - scan1.toNat
        have hrem1_lt : rem1 < rem' + 1 := by omega
        obtain ⟨vg', scan', tnd', tv', tov', hrec, hpost⟩ :=
          ih rem1 hrem1_lt vg2 scan1 tnd1 tv1 tov1 rfl (by omega) (by omega) (by rw [htv1, htnd1]; exact htv_lt1)
        refine ⟨vg', scan', tnd', tv', tov', ?_, ?_⟩
        · unfold parse_arabic_int__loop1
          have hnn : ¬ (((n.toNat : Int) - (scan.toNat : Int)) < 0) := by omega
          have hltm : (((n.toNat : Int) - (scan1.toNat : Int)) < ((n.toNat : Int) - (scan.toNat : Int))) := by omega
          simp only [bind, Except.bind, pure, Except.pure]
          rw [hcond]
          simp only [hc, and_self, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
            hnn, hbody, beq_iff_eq, Nat.zero_ne_one,
            hdec, hrec, parse_arabic_int__loop1_measure, pure, Except.pure, hltm]
        · simp only [specArabicCommas, hc, and_self, ↓reduceIte, hd1_ne]
          have hfuel := specArabicCommas_fuel_indep surface rem1 rem' vg2 scan1.toNat tnd1.toNat tv1.toNat tov1 (by omega) (by omega)
          rw [hfuel, hvg2_eq, hgl1, hg1, hsc1, htnd1, htv1, htov1] at hpost
          obtain ⟨a1, a2, a3, a4, a5, a6, a7, a8⟩ := hpost
          exact ⟨a1, a2, a3, a4, a5, Nat.le_trans (by omega) a6, a7, a8⟩
    · have hcf : decide (scan.toNat + 1 < surface.size ∧ isCommaCodepoint (surface[scan.toNat]!) = true) = false :=
        decide_eq_false hc
      refine ⟨vg, scan, tnd, tv, tov, ?_, ?_⟩
      · unfold parse_arabic_int__loop1
        simp only [bind, Except.bind, pure, Except.pure]
        rw [hcond]
        simp only [hcf, Bool.not_false, ↓reduceIte]
      · cases rem with
        | zero =>
          dsimp only [specArabicCommas]
          exact ⟨rfl, rfl, rfl, rfl, rfl, Nat.le_refl _, hscan, hv⟩
        | succ rem' =>
          dsimp only [specArabicCommas]; simp only [hc, ↓reduceIte]
          exact ⟨trivial, trivial, trivial, trivial, trivial, Nat.le_refl _, hscan, hv⟩

theorem parse_arabic_int_spec (surface : Array UInt32) (start : UInt32) (allow_commas : Bool)
    (hssz : surface.size ≤ MAX_SURFACE_RUNES.toNat) :
    parse_arabic_int surface start allow_commas = .ok (specParseArabicInt surface start.toNat allow_commas) := by
  have hssz128 : surface.size ≤ 128 := hssz
  have hlen_ok := u32_len_ok (n := surface.size) (by omega)
  generalize hn_def : UInt32.ofNat surface.size = n
  have hlen_ok' : raven_len_u32 surface.size = .ok n := by rw [← hn_def]; exact hlen_ok
  have hn_to : n.toNat = surface.size := by rw [← hn_def]; exact u32_ofNat_toNat (by omega)
  unfold parse_arabic_int specParseArabicInt
  simp only [bind, Except.bind, hlen_ok']
  by_cases hge : start.toNat ≥ surface.size
  · have hge_u : start ≥ n := UInt32.le_iff_toNat_le.mpr (by omega)
    simp only [hge_u, decide_true, ↓reduceIte, pure, Except.pure, hge, Except.ok.injEq]
    have hst_eq : start = UInt32.ofNat start.toNat := u32_eq (by rw [u32_ofNat_toNat start.toNat_lt])
    rw [← hst_eq]
  · have hlt_u : ¬ (start ≥ n) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
    simp only [hlt_u, decide_false, Bool.false_eq_true, ↓reduceIte, hge]
    let fail : Parsed_Num := { end_pos := start, val := 0, n_digits := 0, has_val := false, ok := false }
    have hfail_eq : ({ end_pos := UInt32.ofNat start.toNat, val := 0, n_digits := 0, has_val := false, ok := false } : Parsed_Num) = fail := by
      have : UInt32.ofNat start.toNat = start := u32_eq (by rw [u32_ofNat_toNat start.toNat_lt])
      simp [fail, this]
    obtain ⟨r, cur, nd, fd, v, ov, hloop0, hpost0⟩ :=
      parse_arabic_loop0_spec surface fail n hn_to hssz128 (surface.size - start.toNat)
        start 0 0 0 false rfl (by omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
        (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by decide)
    have hz32 : (0 : UInt32).toNat = 0 := rfl
    have hz8 : (0 : UInt8).toNat = 0 := rfl
    have hz64 : (0 : UInt64).toNat = 0 := rfl
    rw [hz32, hz8, hz64] at hpost0
    dsimp only [fail] at hloop0
    rw [hloop0]; dsimp only
    cases hlead : specArabicLead surface (surface.size - start.toNat) start.toNat 0 0 0 false with
    | none =>
      rw [hlead] at hpost0; subst hpost0
      rw [hfail_eq]; rfl
    | some p =>
      rcases p with ⟨c, d, f, vl, o⟩
      rw [hlead] at hpost0
      obtain ⟨rfl, hc_eq, hd_eq, hf_eq, hv_eq, ho_eq, hst_le, hc_le, hd_len, hd_64, hvl_lt⟩ := hpost0
      by_cases hd0 : d = 0
      · have hnd0 : nd = (0 : UInt32) := u32_eq (by rw [hd_eq, hd0]; rfl)
        simp [hnd0, hd0, pure, Except.pure]
      · have hnd_nz : nd ≠ (0 : UInt32) := fun h => hd0 (by rw [← hd_eq, h]; rfl)
        simp only [hnd_nz, decide_false, Bool.false_eq_true, ↓reduceIte, hd0]
        have hcur_eq : UInt32.ofNat c = cur := u32_eq (by rw [hc_eq, u32_ofNat_toNat (by omega)])
        have hnd_eq : UInt32.ofNat d = nd := u32_eq (by rw [hd_eq, u32_ofNat_toNat (by omega)])
        have hv_eq_u : UInt64.ofNat vl = v := u64_eq (by
          rw [hv_eq, u64_ofNat_toNat (Nat.lt_trans hvl_lt (pow10_lt_u64 _ (Nat.min_le_right _ _)))])
        have hlz_eq : (decide (nd > (1 : UInt32)) && decide (fd = (0 : UInt8))) = decide (d > 1 ∧ f = 0) := by
          have h1 : (nd > (1 : UInt32)) ↔ d > 1 := by
            rw [← hd_eq]; have : (1 : UInt32).toNat = 1 := rfl
            exact ⟨fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega, fun h => UInt32.lt_iff_toNat_lt.mpr (by omega)⟩
          have h2 : (fd = (0 : UInt8)) ↔ f = 0 := by rw [← hf_eq]; exact u8_eq_const_iff fd 0 (by decide)
          by_cases c1 : d > 1 <;> by_cases c2 : f = 0 <;> simp [h1, h2, c1, c2]
        have hfb_eq :
            ({ end_pos := cur, val := v, n_digits := nd,
               has_val := (!(decide (nd > (1 : UInt32)) && decide (fd = (0 : UInt8)))) && (!ov), ok := true } : Parsed_Num) =
            { end_pos := UInt32.ofNat c, val := UInt64.ofNat vl, n_digits := UInt32.ofNat d,
              has_val := (!decide (d > 1 ∧ f = 0)) && (!o), ok := true } := by
          rw [hcur_eq, hv_eq_u, hnd_eq, hlz_eq, ho_eq]
        have hcc := comma_cond_eval surface n cur hn_to hssz128 (by omega)
        by_cases hcm : allow_commas = true ∧ cur.toNat + 1 < surface.size ∧
                       isCommaCodepoint (surface[cur.toNat]!) = true ∧
                       specDigitVal (surface[cur.toNat + 1]!) false ≠ 255
        · have hcur1_add : cur.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
          have hcur1_to : (cur + (1 : UInt32)).toNat = cur.toNat + 1 := by rw [u32_add_toNat hcur1_add]; rfl
          have hlt_c1 : cur.toNat + 1 < surface.size := hcm.2.1
          have hbang1 : surface[cur.toNat + 1]! = surface[cur.toNat + 1]'hlt_c1 := by simp [hlt_c1]
          have hdv1 := digit_value_spec (surface[cur.toNat + 1]'hlt_c1) false
          have hdv1_ne : UInt8.ofNat (specDigitVal (surface[cur.toNat + 1]'hlt_c1) false) ≠ (255 : UInt8) := fun h => by
            have := congrArg UInt8.toNat h; rw [hdv1.2, ← hbang1] at this; exact hcm.2.2.2 this
          have ht12 :
              (do let x11 ← (if allow_commas = true then (do let x7 ← raven_add_u32 cur (1 : UInt32); pure (decide (x7 < n))) else pure false)
                  if x11 = true then
                    let x10 ← (do let x8 ← raven_aget surface (cur.toNat : Int); pure (decide (x8 = (44 : UInt32))))
                    if x10 = true then pure true
                    else (do let x9 ← raven_aget surface (cur.toNat : Int); pure (decide (x9 = (65292 : UInt32))))
                  else pure false) = .ok true := by
            rw [hcm.1]; simp only [↓reduceIte]
            rw [hcc]; simp [hcm.2.1, hcm.2.2.1]
          let vg0 : Bool := ((decide (nd ≥ (1 : UInt32)) && decide (nd ≤ (3 : UInt32))) && decide (fd ≠ (0 : UInt8)))
          have hvg0_eq : vg0 = decide (1 ≤ d ∧ d ≤ 3 ∧ f ≠ 0) := by
            have h1 : (nd ≥ (1 : UInt32)) ↔ 1 ≤ d := by rw [← hd_eq]; exact UInt32.le_iff_toNat_le
            have h2 : (nd ≤ (3 : UInt32)) ↔ d ≤ 3 := by rw [← hd_eq]; exact UInt32.le_iff_toNat_le
            have h3 : (fd ≠ (0 : UInt8)) ↔ f ≠ 0 := by
              rw [← hf_eq]; constructor <;> intro h heq
              · exact h (u8_eq (by rw [heq]; rfl))
              · exact h (by rw [heq]; rfl)
            by_cases a1 : 1 ≤ d <;> by_cases a2 : d ≤ 3 <;> by_cases a3 : f ≠ 0 <;> simp [vg0, h1, h2, h3, a1, a2, a3]
          obtain ⟨vg', scan', tnd', tv', tov', hloop1, hvg', hsc', htnd', htv', htov', _, hsc_le, htv_lt⟩ :=
            parse_arabic_loop1_spec surface n hn_to hssz128 (surface.size - cur.toNat)
              vg0 cur nd v ov rfl (by omega) (by omega) (by rw [hv_eq, hd_eq]; exact hvl_lt)
          rw [hvg0_eq, hc_eq, hd_eq, hv_eq, ho_eq] at hvg' hsc' htnd' htv' htov' hsc_le htv_lt
          have hcm_c : allow_commas = true ∧ c + 1 < surface.size ∧ isCommaCodepoint (surface[c]!) = true ∧
              specDigitVal (surface[c + 1]!) false ≠ 255 := by rw [← hc_eq]; exact hcm
          simp only [bind, Except.bind] at ht12
          rw [ht12]
          dsimp only [vg0] at hloop1; simp only [ne_eq] at hloop1
          simp only [↓reduceIte, u32_add_ok hcur1_add, hcur1_to,
            aget_ok_val surface (cur.toNat + 1) hlt_c1, hdv1.1, hdv1_ne, ne_eq, not_false_eq_true,
            decide_true, hloop1, hcm_c, and_self, pure, Except.pure]
          rw [hvg', htov']
          by_cases hacc : (specArabicCommas surface (surface.size - c) (decide (1 ≤ d ∧ d ≤ 3 ∧ f ≠ 0)) c d vl o).1 &&
                          !(specArabicCommas surface (surface.size - c) (decide (1 ≤ d ∧ d ≤ 3 ∧ f ≠ 0)) c d vl o).2.2.2.2
          · simp only [hacc, ↓reduceIte, Except.ok.injEq]
            have hsc_u : scan' = UInt32.ofNat (specArabicCommas surface (surface.size - c) (decide (1 ≤ d ∧ d ≤ 3 ∧ f ≠ 0)) c d vl o).2.1 :=
              u32_eq (by rw [hsc', u32_ofNat_toNat (by omega)])
            have htv_u : tv' = UInt64.ofNat (specArabicCommas surface (surface.size - c) (decide (1 ≤ d ∧ d ≤ 3 ∧ f ≠ 0)) c d vl o).2.2.2.1 :=
              u64_eq (by rw [htv', u64_ofNat_toNat (Nat.lt_trans htv_lt (pow10_lt_u64 _ (Nat.min_le_right _ _)))])
            rw [hsc_u, htv_u]
          · simp only [hacc, Bool.false_eq_true, ↓reduceIte, Except.ok.injEq]
            exact hfb_eq
        · have hcm_c : ¬ (allow_commas = true ∧ c + 1 < surface.size ∧ isCommaCodepoint (surface[c]!) = true ∧
              specDigitVal (surface[c + 1]!) false ≠ 255) := by rw [← hc_eq]; exact hcm
          simp only [hcm_c, ↓reduceIte]
          by_cases ht12_c : allow_commas = true ∧ cur.toNat + 1 < surface.size ∧ isCommaCodepoint (surface[cur.toNat]!) = true
          · have hdv_255 : specDigitVal (surface[cur.toNat + 1]!) false = 255 := by
              by_cases h : specDigitVal (surface[cur.toNat + 1]!) false = 255
              · exact h
              · exact False.elim (hcm ⟨ht12_c.1, ht12_c.2.1, ht12_c.2.2, h⟩)
            have hcur1_add : cur.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
            have hcur1_to : (cur + (1 : UInt32)).toNat = cur.toNat + 1 := by rw [u32_add_toNat hcur1_add]; rfl
            have hlt_c1 : cur.toNat + 1 < surface.size := ht12_c.2.1
            have hbang1 : surface[cur.toNat + 1]! = surface[cur.toNat + 1]'hlt_c1 := by simp [hlt_c1]
            have hdv1 := digit_value_spec (surface[cur.toNat + 1]'hlt_c1) false
            have hdv1_eq : UInt8.ofNat (specDigitVal (surface[cur.toNat + 1]'hlt_c1) false) = (255 : UInt8) :=
              u8_eq (by rw [hdv1.2, ← hbang1, hdv_255]; rfl)
            have ht12 :
                (do let x11 ← (if allow_commas = true then (do let x7 ← raven_add_u32 cur (1 : UInt32); pure (decide (x7 < n))) else pure false)
                    if x11 = true then
                      let x10 ← (do let x8 ← raven_aget surface (cur.toNat : Int); pure (decide (x8 = (44 : UInt32))))
                      if x10 = true then pure true
                      else (do let x9 ← raven_aget surface (cur.toNat : Int); pure (decide (x9 = (65292 : UInt32))))
                    else pure false) = .ok true := by
              rw [ht12_c.1]; simp only [↓reduceIte]; rw [hcc]; simp [ht12_c.2.1, ht12_c.2.2]
            simp only [bind, Except.bind] at ht12
            rw [ht12]
            simp only [↓reduceIte, u32_add_ok hcur1_add, hcur1_to,
              aget_ok_val surface (cur.toNat + 1) hlt_c1, hdv1.1, hdv1_eq, ne_eq, not_true_eq_false,
              decide_false, Bool.false_eq_true, pure, Except.pure, Except.ok.injEq]
            exact hfb_eq
          · have ht12 :
                (do let x11 ← (if allow_commas = true then (do let x7 ← raven_add_u32 cur (1 : UInt32); pure (decide (x7 < n))) else pure false)
                    if x11 = true then
                      let x10 ← (do let x8 ← raven_aget surface (cur.toNat : Int); pure (decide (x8 = (44 : UInt32))))
                      if x10 = true then pure true
                      else (do let x9 ← raven_aget surface (cur.toNat : Int); pure (decide (x9 = (65292 : UInt32))))
                    else pure false) = .ok false := by
              cases allow_commas with
              | false => simp [bind, Except.bind, pure, Except.pure]
              | true =>
                simp only [↓reduceIte]; rw [hcc]
                have hnf : ¬ (cur.toNat + 1 < surface.size ∧ isCommaCodepoint (surface[cur.toNat]!) = true) :=
                  fun h => ht12_c ⟨rfl, h.1, h.2⟩
                simp [hnf]
            simp only [bind, Except.bind, pure, Except.pure] at ht12
            simp only [ht12, Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq]
            exact hfb_eq

theorem parse_arabic_int_ok (surface : Array UInt32) (start : UInt32) (allow_commas : Bool)
    (hssz : surface.size ≤ MAX_SURFACE_RUNES.toNat) :
    parse_arabic_int_no_fault surface start allow_commas := by
  unfold parse_arabic_int_no_fault; rw [parse_arabic_int_spec surface start allow_commas hssz]; rfl

theorem parse_arabic_int_ok_witness :
    ∃ (surface : Array UInt32) (_ : UInt32) (_ : Bool),
      ∃ (_ : surface.size ≤ MAX_SURFACE_RUNES.toNat), True :=
  ⟨#[], 0, true, by decide, trivial⟩

-- ============================================================================
-- 14. `parse_kanji_numeral`
-- ============================================================================

/-- Independent check whether all `rem` kanji runes from `start + k0` are digits, capturing `first_d`. -/
def specKanjiAllDigits (surface : Array UInt32) (start : Nat) : Nat → Nat → Nat → Bool × Nat
  | 0, _, fd => (true, fd)
  | rem + 1, k0, fd =>
    let d := specDigitVal (surface[start + k0]!) true
    if d = 255 then (false, fd)
    else specKanjiAllDigits surface start rem (k0 + 1) (if k0 = 0 then d else fd)

/-- Independent recursive parser for unit-bearing kanji numerals (`十/百/千/万/億/兆`). -/
def specKanjiUnits (surface : Array UInt32) (start : Nat) :
    Nat → Nat → Nat → Nat → Nat → Bool → Nat → Nat → Option Nat
  | 0, _, total, usec, cur_d, has_d, _, _ =>
    let usec' := if has_d then usec + cur_d else usec
    let tot' := total + usec'
    if tot' = 0 then none else some tot'
  | rem + 1, k, total, usec, cur_d, has_d, big_r, small_r =>
    let r := surface[start + k]!
    let d := specDigitVal r true
    if d ≠ 255 then
      if d = 0 ∨ has_d then none
      else specKanjiUnits surface start rem (k + 1) total usec d true big_r small_r
    else if r.toNat = 0x5341 then
      if small_r ≤ 1 ∨ (has_d ∧ cur_d = 1) then none
      else specKanjiUnits surface start rem (k + 1) total (usec + (if has_d then cur_d else 1) * 10) 0 false big_r 1
    else if r.toNat = 0x767E then
      if small_r ≤ 2 then none
      else specKanjiUnits surface start rem (k + 1) total (usec + (if has_d then cur_d else 1) * 100) 0 false big_r 2
    else if r.toNat = 0x5343 then
      if small_r ≤ 3 then none
      else specKanjiUnits surface start rem (k + 1) total (usec + (if has_d then cur_d else 1) * 1000) 0 false big_r 3
    else if r.toNat = 0x4E07 then
      if big_r ≤ 1 then none
      else
        let us := if has_d then usec + cur_d else usec
        if us = 0 then none
        else specKanjiUnits surface start rem (k + 1) (total + us * 10000) 0 0 false 1 4
    else if r.toNat = 0x5104 then
      if big_r ≤ 2 then none
      else
        let us := if has_d then usec + cur_d else usec
        if us = 0 then none
        else specKanjiUnits surface start rem (k + 1) (total + us * 100000000) 0 0 false 2 4
    else if r.toNat = 0x5146 then
      if big_r ≤ 3 then none
      else
        let us := if has_d then usec + cur_d else usec
        if us = 0 then none
        else specKanjiUnits surface start rem (k + 1) (total + us * 1000000000000) 0 0 false 3 4
    else none

/-- Independent specification of `parse_kanji_numeral`. -/
def specParseKanjiNumeral (surface : Array UInt32) (start kl : Nat) : Parsed_Num :=
  let fail : Parsed_Num := { end_pos := UInt32.ofNat start, val := 0, n_digits := 0, has_val := false, ok := false }
  if kl = 0 ∨ kl > 32 ∨ start + kl > surface.size then fail
  else
    let (all_d, fd) := specKanjiAllDigits surface start kl 0 0
    if all_d then
      if kl = 1 then
        { end_pos := UInt32.ofNat (start + 1), val := UInt64.ofNat fd, n_digits := 1, has_val := true, ok := true }
      else
        { end_pos := UInt32.ofNat (start + kl), val := 0, n_digits := UInt32.ofNat kl, has_val := false, ok := true }
    else
      match specKanjiUnits surface start kl 0 0 0 0 false 4 4 with
      | none => fail
      | some tot =>
        { end_pos := UInt32.ofNat (start + kl), val := UInt64.ofNat tot, n_digits := 0, has_val := true, ok := true }

private theorem parse_kanji_loop0_spec (surface : Array UInt32) (start kl : UInt32)
    (hssz : surface.size ≤ 128) (hbounds : start.toNat + kl.toNat ≤ surface.size)
    (rem : Nat) (fd : UInt8) (k0 : UInt32)
    (hrem : kl.toNat - k0.toNat = rem) (hk0 : k0.toNat ≤ kl.toNat) :
    ∃ all_d' fd' k0',
      parse_kanji_numeral__loop0 surface start kl true fd k0 = .ok (none, all_d', fd', k0') ∧
      all_d' = (specKanjiAllDigits surface start.toNat rem k0.toNat fd.toNat).1 ∧
      fd'.toNat = (specKanjiAllDigits surface start.toNat rem k0.toNat fd.toNat).2 := by
  induction rem generalizing fd k0 with
  | zero =>
    have hge : ¬ (k0 < kl) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨true, fd, k0, ?_, rfl, rfl⟩
    unfold parse_kanji_numeral__loop0; simp [hge, pure, Except.pure]
  | succ rem ih =>
    have hlt_u : k0 < kl := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : parse_kanji_numeral__loop0_measure surface start kl true fd k0 =
        .ok ((kl.toNat : Int) - (k0.toNat : Int)) := rfl
    have hadd : start.toNat + k0.toNat < 4294967296 := by omega
    have hadd_to : (start + k0).toNat = start.toNat + k0.toNat := u32_add_toNat hadd
    have hlt_s : start.toNat + k0.toNat < surface.size := by omega
    have hbang : surface[start.toNat + k0.toNat]! = surface[start.toNat + k0.toNat]'hlt_s := by simp [hlt_s]
    have hdv := digit_value_spec (surface[start.toNat + k0.toNat]'hlt_s) true
    generalize hd_def : UInt8.ofNat (specDigitVal (surface[start.toNat + k0.toNat]'hlt_s) true) = d
    have hdv_ok : digit_value (surface[start.toNat + k0.toNat]'hlt_s) true = .ok d := by rw [← hd_def]; exact hdv.1
    have hd_to : d.toNat = specDigitVal (surface[start.toNat + k0.toNat]!) true := by rw [← hd_def, hbang]; exact hdv.2
    by_cases hd255 : d = (255 : UInt8)
    · have hd255_n : specDigitVal (surface[start.toNat + k0.toNat]!) true = 255 := by rw [← hd_to, hd255]; rfl
      have hbody : parse_kanji_numeral__loop0_body surface start kl true fd k0 =
          .ok (1, none, false, fd, k0) := by
        unfold parse_kanji_numeral__loop0_body
        simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd, hadd_to,
          aget_ok_val surface (start.toNat + k0.toNat) hlt_s, hdv_ok, hd255, decide_true, ↓reduceIte]
      refine ⟨false, fd, k0, ?_, ?_, ?_⟩
      · unfold parse_kanji_numeral__loop0
        have hnn : ¬ (((kl.toNat : Int) - (k0.toNat : Int)) < 0) := by omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
      · simp [specKanjiAllDigits, hd255_n]
      · simp [specKanjiAllDigits, hd255_n]
    · have hd_ne : specDigitVal (surface[start.toNat + k0.toNat]!) true ≠ 255 := fun h =>
        hd255 (u8_eq (by rw [hd_to, h]; rfl))
      let fd1 : UInt8 := if decide (k0 = (0 : UInt32)) = true then d else fd
      have hfd1_to : fd1.toNat = if k0.toNat = 0 then specDigitVal (surface[start.toNat + k0.toNat]!) true else fd.toNat := by
        have hz : (k0 = (0 : UInt32)) ↔ k0.toNat = 0 := u32_eq_const_iff k0 0 (by decide)
        by_cases h0 : k0.toNat = 0 <;> simp [fd1, h0, hz, hd_to]
      have hk1_add : k0.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hk1_to : (k0 + (1 : UInt32)).toNat = k0.toNat + 1 := by rw [u32_add_toNat hk1_add]; rfl
      have hbody : parse_kanji_numeral__loop0_body surface start kl true fd k0 =
          .ok (0, none, true, fd1, k0 + 1) := by
        unfold parse_kanji_numeral__loop0_body
        simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd, hadd_to,
          aget_ok_val surface (start.toNat + k0.toNat) hlt_s, hdv_ok, hd255, decide_false,
          Bool.false_eq_true, ↓reduceIte, u32_add_ok hk1_add]
        by_cases h0 : k0 = (0 : UInt32) <;> simp [fd1, h0]
      have hdec : parse_kanji_numeral__loop0_m surface start kl true fd1 (k0 + 1) <
                  parse_kanji_numeral__loop0_m surface start kl true fd k0 := by
        unfold parse_kanji_numeral__loop0_m parse_kanji_numeral__loop0_measure; simp only [pure, Except.pure, hk1_to]; omega
      obtain ⟨all_d', fd', k0', hrec, ha', hfd'⟩ := ih fd1 (k0 + 1) (by omega) (by omega)
      refine ⟨all_d', fd', k0', ?_, ?_, ?_⟩
      · unfold parse_kanji_numeral__loop0
        have hnn : ¬ (((kl.toNat : Int) - (k0.toNat : Int)) < 0) := by omega
        have hltm : (((kl.toNat : Int) - ((k0 + 1).toNat : Int)) < ((kl.toNat : Int) - (k0.toNat : Int))) := by
          rw [hk1_to]; omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
          bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, Nat.zero_ne_one,
          hdec, hrec, parse_kanji_numeral__loop0_measure, hltm]
      · simp only [specKanjiAllDigits, hd_ne, ↓reduceIte]
        rw [hk1_to, hfd1_to] at ha'; exact ha'
      · simp only [specKanjiAllDigits, hd_ne, ↓reduceIte]
        rw [hk1_to, hfd1_to] at hfd'; exact hfd'

/-- Numeric rank-bound invariant ensuring `parse_kanji_numeral__loop1` never overflows `u64`. -/
def kanjiUnitInv (total usec cur_d : Nat) (big_r small_r : Nat) : Prop :=
  cur_d ≤ 9 ∧
  (small_r = 4 → usec = 0) ∧
  (small_r = 3 → usec ≤ 9000) ∧
  (small_r = 2 → usec ≤ 9900) ∧
  (small_r = 1 → usec ≤ 9990) ∧
  (1 ≤ small_r ∧ small_r ≤ 4) ∧
  (big_r = 4 → total = 0) ∧
  (big_r = 3 → total ≤ 9999000000000000) ∧
  (big_r = 2 → total ≤ 9999999900000000) ∧
  (big_r = 1 → total ≤ 9999999999990000) ∧
  (1 ≤ big_r ∧ big_r ≤ 4)

private theorem kanjiUnitInv_bounds {total usec cur_d big_r small_r : Nat}
    (h : kanjiUnitInv total usec cur_d big_r small_r) :
    usec ≤ 9990 ∧ total ≤ 9999999999990000 ∧ total + usec + cur_d ≤ 9999999999999999 := by
  obtain ⟨hcd, hs4, hs3, hs2, hs1, hsle, hb4, hb3, hb2, hb1, hble⟩ := h
  have hus : usec ≤ 9990 := by
    by_cases h4 : small_r = 4
    · have := hs4 h4; omega
    · by_cases h3 : small_r = 3
      · have := hs3 h3; omega
      · by_cases h2 : small_r = 2
        · have := hs2 h2; omega
        · by_cases h1 : small_r = 1
          · have := hs1 h1; omega
          · omega
  have htot : total ≤ 9999999999990000 := by
    by_cases h4 : big_r = 4
    · have := hb4 h4; omega
    · by_cases h3 : big_r = 3
      · have := hb3 h3; omega
      · by_cases h2 : big_r = 2
        · have := hb2 h2; omega
        · by_cases h1 : big_r = 1
          · have := hb1 h1; omega
          · omega
  exact ⟨hus, htot, by omega⟩

private theorem except_bind_ok {α β : Type} (a : α) (f : α → Except RavenFault β) :
    (Except.ok a >>= f) = f a := rfl

private theorem bind_eq {α β : Type} (m : Except RavenFault α) (a : α) (f : α → Except RavenFault β)
    (h : m = .ok a) : (m >>= f) = f a := by
  rw [h]; rfl

private theorem u32_eq_iff (a b : UInt32) : (a = b) ↔ a.toNat = b.toNat :=
  ⟨fun h => by rw [h], u32_eq⟩

private theorem ite_t {α : Type _} {p : Prop} [Decidable p] {a b : α} (h : p) : (if p then a else b) = a := by
  split <;> first | rfl | contradiction

private theorem ite_f {α : Type _} {p : Prop} [Decidable p] {a b : α} (h : ¬p) : (if p then a else b) = b := by
  split <;> first | rfl | contradiction

private theorem bind_bind_eq {α β γ : Type} (m1 : Except RavenFault α) (a : α)
    (m2 : α → Except RavenFault β) (b : β) (f : α → β → Except RavenFault γ)
    (h1 : m1 = .ok a) (h2 : m2 a = .ok b) :
    (m1 >>= fun x => m2 x >>= fun y => f x y) = f a b := by
  rw [h1, except_bind_ok, h2, except_bind_ok]

private theorem parse_kanji_loop1_spec (surface : Array UInt32) (start kl : UInt32) (fail : Parsed_Num)
    (hssz : surface.size ≤ 128) (hbounds : start.toNat + kl.toNat ≤ surface.size)
    (rem : Nat) (total usec cur_d : UInt64) (has_d : Bool) (big_r small_r k : UInt32)
    (hrem : kl.toNat - k.toNat = rem) (hk : k.toNat ≤ kl.toNat)
    (hinv : kanjiUnitInv total.toNat usec.toNat cur_d.toNat big_r.toNat small_r.toNat) :
    ∃ r tot' usec' curd' hasd' br' sr' k',
      parse_kanji_numeral__loop1 surface start kl fail total usec cur_d has_d big_r small_r k =
        .ok (r, tot', usec', curd', hasd', br', sr', k') ∧
      match r with
      | some f =>
        f = fail ∧ specKanjiUnits surface start.toNat rem k.toNat total.toNat usec.toNat cur_d.toNat has_d big_r.toNat small_r.toNat = none
      | none =>
        kanjiUnitInv tot'.toNat usec'.toNat curd'.toNat br'.toNat sr'.toNat ∧
        (let us := if hasd' then usec'.toNat + curd'.toNat else usec'.toNat
         let tt := tot'.toNat + us
         (if tt = 0 then none else some tt) =
           specKanjiUnits surface start.toNat rem k.toNat total.toNat usec.toNat cur_d.toNat has_d big_r.toNat small_r.toNat) := by
  induction rem generalizing total usec cur_d has_d big_r small_r k with
  | zero =>
    have hge : ¬ (k < kl) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨none, total, usec, cur_d, has_d, big_r, small_r, k, ?_, hinv, rfl⟩
    unfold parse_kanji_numeral__loop1; simp [hge, pure, Except.pure]
  | succ rem ih =>
    have hlt_u : k < kl := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : parse_kanji_numeral__loop1_measure surface start kl fail total usec cur_d has_d big_r small_r k =
        .ok ((kl.toNat : Int) - (k.toNat : Int)) := rfl
    have hadd_sk : start.toNat + k.toNat < 4294967296 := by omega
    have hadd_sk_to : (start + k).toNat = start.toNat + k.toNat := u32_add_toNat hadd_sk
    have hlt_s : start.toNat + k.toNat < surface.size := by omega
    have hbang : surface[start.toNat + k.toNat]! = surface[start.toNat + k.toNat]'hlt_s := by simp [hlt_s]
    generalize hrc_def : surface[start.toNat + k.toNat]'hlt_s = rc
    have haget_rc : raven_aget surface ((start.toNat + k.toNat : Nat) : Int) = .ok rc := by
      rw [← hrc_def]; exact aget_ok_val surface (start.toNat + k.toNat) hlt_s
    have hbang_rc : surface[start.toNat + k.toNat]! = rc := by rw [hbang, hrc_def]
    have hdv := digit_value_spec rc true
    generalize hd_def : UInt8.ofNat (specDigitVal rc true) = d
    have hdv_ok : digit_value rc true = .ok d := by rw [← hd_def]; exact hdv.1
    have hd_to : d.toNat = specDigitVal (surface[start.toNat + k.toNat]!) true := by rw [← hd_def, hbang_rc]; exact hdv.2
    have hk1_add : k.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hk1_to : (k + (1 : UInt32)).toNat = k.toNat + 1 := by rw [u32_add_toNat hk1_add]; rfl
    have hr_eval :
        (do let x13 ← (do let x12 ← raven_add_u32 start k; pure (x12.toNat : Int)); raven_aget surface x13) = .ok rc := by
      simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd_sk, hadd_sk_to, haget_rc]
    have hinv_b := kanjiUnitInv_bounds hinv
    -- Prove a single step transition lemma: either early-return fail (tag=2), or advance k+1 preserving kanjiUnitInv
    have hstep :
        (parse_kanji_numeral__loop1_body surface start kl fail total usec cur_d has_d big_r small_r k =
          .ok (2, some fail, total, usec, cur_d, has_d, big_r, small_r, k) ∧
         specKanjiUnits surface start.toNat (rem + 1) k.toNat total.toNat usec.toNat cur_d.toNat has_d big_r.toNat small_r.toNat = none) ∨
        (∃ tot1 usec1 curd1 hasd1 br1 sr1,
          parse_kanji_numeral__loop1_body surface start kl fail total usec cur_d has_d big_r small_r k =
            .ok (0, none, tot1, usec1, curd1, hasd1, br1, sr1, k + 1) ∧
          kanjiUnitInv tot1.toNat usec1.toNat curd1.toNat br1.toNat sr1.toNat ∧
          specKanjiUnits surface start.toNat (rem + 1) k.toNat total.toNat usec.toNat cur_d.toNat has_d big_r.toNat small_r.toNat =
          specKanjiUnits surface start.toNat rem (k.toNat + 1) tot1.toNat usec1.toNat curd1.toNat hasd1 br1.toNat sr1.toNat) := by
      by_cases hd255 : d ≠ (255 : UInt8)
      · have hd_ne : specDigitVal (surface[start.toNat + k.toNat]!) true ≠ 255 := fun h =>
          hd255 (u8_eq (by rw [hd_to, h]; rfl))
        have hd_le9 : d.toNat ≤ 9 := by rw [hd_to]; exact specDigitVal_le9 _ true hd_ne
        by_cases hbad : d = (0 : UInt8) ∨ has_d = true
        · have hbad_b : (decide (d = (0 : UInt8)) || has_d) = true := by rcases hbad with a | a <;> simp [a]
          have hbad_n : specDigitVal (surface[start.toNat + k.toNat]!) true = 0 ∨ has_d = true := by
            rcases hbad with a | a
            · left; rw [← hd_to, a]; rfl
            · right; exact a
          left; constructor
          · unfold parse_kanji_numeral__loop1_body
            refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
            rw [ite_t (by simp [hd255]), ite_t hbad_b]
            rfl
          · simp only [specKanjiUnits, hd_ne, ne_eq, not_false_eq_true, ↓reduceIte, hbad_n]
        · have hbad_f : (decide (d = (0 : UInt8)) || has_d) = false := by
            apply Bool.eq_false_iff.mpr; intro ht; rw [Bool.or_eq_true] at ht
            rcases ht with a | a; exact hbad (Or.inl (of_decide_eq_true a)); exact hbad (Or.inr a)
          have hbad_nn : ¬ (specDigitVal (surface[start.toNat + k.toNat]!) true = 0 ∨ has_d = true) := by
            rintro (a | a)
            · exact hbad (Or.inl (u8_eq (by rw [hd_to, a]; rfl)))
            · exact hbad (Or.inr a)
          have hcd_to : (raven_ofint_u64 (d.toNat : Int)).toNat = d.toNat := ofint_u64_nat _ (by omega)
          right
          refine ⟨total, usec, raven_ofint_u64 (d.toNat : Int), true, big_r, small_r, ?_, ?_, ?_⟩
          · unfold parse_kanji_numeral__loop1_body
            refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
            rw [ite_t (by simp [hd255]), ite_f (by simp [hbad_f])]
            simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hk1_add]
          · obtain ⟨_, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11⟩ := hinv
            exact ⟨by omega, a2, a3, a4, a5, a6, a7, a8, a9, a10, a11⟩
          · simp only [specKanjiUnits, hd_ne, ne_eq, not_false_eq_true, ↓reduceIte, hbad_nn]
            rw [hcd_to, hd_to]
      · have hd_eq : d = (255 : UInt8) := Classical.byContradiction hd255
        have hd_255n : specDigitVal (surface[start.toNat + k.toNat]!) true = 255 := by rw [← hd_to, hd_eq]; rfl
        have hmult_to : (if has_d = true then cur_d else (1 : UInt64)).toNat = if has_d = true then cur_d.toNat else 1 := by
          cases has_d <;> rfl
        have hmult_le9 : (if has_d = true then cur_d else (1 : UInt64)).toNat ≤ 9 := by
          rw [hmult_to]; cases has_d
          · simp
          · exact hinv.1
        by_cases h10 : rc = (21313 : UInt32)
        · have h10_n : (surface[start.toNat + k.toNat]!).toNat = 0x5341 := by rw [hbang_rc, h10]; rfl
          by_cases hbad : small_r.toNat ≤ 1 ∨ (has_d = true ∧ cur_d.toNat = 1)
          · have hbad_b : (decide (small_r ≤ (1 : UInt32)) || (has_d && decide (cur_d = (1 : UInt64)))) = true := by
              rw [Bool.or_eq_true]
              rcases hbad with a | ⟨a, b⟩
              · left; exact decide_eq_true (UInt32.le_iff_toNat_le.mpr (by have : (1 : UInt32).toNat = 1 := rfl; omega))
              · right; simp [a, u64_eq (b := (1 : UInt64)) b]
            left; constructor
            · unfold parse_kanji_numeral__loop1_body
              refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
              rw [ite_f (by simp [hd_eq]), ite_t (by simp [h10]), ite_t hbad_b]
              rfl
            · simp [specKanjiUnits, hd_255n, h10_n, hbad]
          · have hbad_f : (decide (small_r ≤ (1 : UInt32)) || (has_d && decide (cur_d = (1 : UInt64)))) = false := by
              apply Bool.eq_false_iff.mpr; intro ht; rw [Bool.or_eq_true] at ht
              rcases ht with a | a
              · exact hbad (Or.inl (UInt32.le_iff_toNat_le.mp (of_decide_eq_true a)))
              · have hp := Bool.and_eq_true_iff.mp a
                exact hbad (Or.inr ⟨hp.1, (u64_eq_const_iff cur_d 1 (by decide)).mp (of_decide_eq_true hp.2)⟩)
            have hsr_ge2 : small_r.toNat ≥ 2 := by omega
            have hus_le : usec.toNat ≤ 9900 := by
              obtain ⟨_, hs4, hs3, hs2, _, hsle, _⟩ := hinv
              by_cases h4 : small_r.toNat = 4; · have := hs4 h4; omega
              · by_cases h3 : small_r.toNat = 3; · have := hs3 h3; omega
                · have := hs2 (by omega); omega
            let m : UInt64 := if has_d then cur_d else (1 : UInt64)
            have hm_le9 : m.toNat ≤ 9 := hmult_le9
            have hm := u64_mul_ok (a := m) (b := (10 : UInt64)) (by have hc : (10 : UInt64).toNat = 10 := rfl; rw [hc]; omega)
            have ha := u64_add_ok (a := usec) (b := m * (10 : UInt64)) (by rw [hm.2]; have hc : (10 : UInt64).toNat = 10 := rfl; rw [hc]; omega)
            right
            refine ⟨total, usec + m * (10 : UInt64), 0, false, big_r, 1, ?_, ?_, ?_⟩
            · unfold parse_kanji_numeral__loop1_body
              refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
              rw [ite_f (by simp [hd_eq]), ite_t (by simp [h10]), ite_f (by simp [hbad_f])]
              cases has_d
              · simp only [m, Bool.false_eq_true, ↓reduceIte] at hm ha ⊢
                refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
              · simp only [m, ↓reduceIte] at hm ha ⊢
                refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
            · obtain ⟨_, _, _, _, _, _, hb4, hb3, hb2, hb1, hble⟩ := hinv
              refine ⟨by decide, fun h => by simp at h, fun h => by simp at h, fun h => by simp at h,
                fun _ => by rw [ha.2, hm.2]; have hc : (10 : UInt64).toNat = 10 := rfl; rw [hc]; omega,
                by decide, hb4, hb3, hb2, hb1, hble⟩
            · simp only [specKanjiUnits, hd_255n, ne_eq, not_true_eq_false, ↓reduceIte, h10_n, hbad]
              have hz64 : (0 : UInt64).toNat = 0 := rfl
              have h1_32 : (1 : UInt32).toNat = 1 := rfl
              rw [ha.2, hm.2, hmult_to, hz64, h1_32]; rfl
        · have h10_n : (surface[start.toNat + k.toNat]!).toNat ≠ 0x5341 := by rw [hbang_rc]; exact fun h => h10 (u32_eq h)
          by_cases h100 : rc = (30334 : UInt32)
          · have h100_n : (surface[start.toNat + k.toNat]!).toNat = 0x767E := by rw [hbang_rc, h100]; rfl
            by_cases hbad : small_r.toNat ≤ 2
            · have hbad_u : small_r ≤ (2 : UInt32) := UInt32.le_iff_toNat_le.mpr (by have : (2 : UInt32).toNat = 2 := rfl; omega)
              left; constructor
              · unfold parse_kanji_numeral__loop1_body
                refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_t (by simp [h100]), ite_t (by simp [hbad_u])]
                rfl
              · simp [specKanjiUnits, hd_255n, h100_n, hbad]
            · have hbad_nu : ¬ (small_r ≤ (2 : UInt32)) := fun h => hbad (UInt32.le_iff_toNat_le.mp h)
              have hus_le : usec.toNat ≤ 9000 := by
                obtain ⟨_, hs4, hs3, _, _, hsle, _⟩ := hinv
                by_cases h4 : small_r.toNat = 4; · have := hs4 h4; omega
                · have := hs3 (by omega); omega
              let m : UInt64 := if has_d then cur_d else (1 : UInt64)
              have hm_le9 : m.toNat ≤ 9 := hmult_le9
              have hm := u64_mul_ok (a := m) (b := (100 : UInt64)) (by have hc : (100 : UInt64).toNat = 100 := rfl; rw [hc]; omega)
              have ha := u64_add_ok (a := usec) (b := m * (100 : UInt64)) (by rw [hm.2]; have hc : (100 : UInt64).toNat = 100 := rfl; rw [hc]; omega)
              right
              refine ⟨total, usec + m * (100 : UInt64), 0, false, big_r, 2, ?_, ?_, ?_⟩
              · unfold parse_kanji_numeral__loop1_body
                refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_t (by simp [h100]), ite_f (by simp [hbad_nu])]
                cases has_d
                · simp only [m, Bool.false_eq_true, ↓reduceIte] at hm ha ⊢
                  refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                  exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
                · simp only [m, ↓reduceIte] at hm ha ⊢
                  refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                  exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
              · obtain ⟨_, _, _, _, _, _, hb4, hb3, hb2, hb1, hble⟩ := hinv
                refine ⟨by decide, fun h => by simp at h, fun h => by simp at h,
                  fun _ => by rw [ha.2, hm.2]; have hc : (100 : UInt64).toNat = 100 := rfl; rw [hc]; omega,
                  fun h => by simp at h, by decide, hb4, hb3, hb2, hb1, hble⟩
              · simp only [specKanjiUnits, hd_255n, ne_eq, not_true_eq_false, ↓reduceIte, h100_n, hbad]
                have hz64 : (0 : UInt64).toNat = 0 := rfl
                have h2_32 : (2 : UInt32).toNat = 2 := rfl
                rw [ha.2, hm.2, hmult_to, hz64, h2_32]; rfl
          · have h100_n : (surface[start.toNat + k.toNat]!).toNat ≠ 0x767E := by rw [hbang_rc]; exact fun h => h100 (u32_eq h)
            by_cases h1000 : rc = (21315 : UInt32)
            · have h1000_n : (surface[start.toNat + k.toNat]!).toNat = 0x5343 := by rw [hbang_rc, h1000]; rfl
              by_cases hbad : small_r.toNat ≤ 3
              · have hbad_u : small_r ≤ (3 : UInt32) := UInt32.le_iff_toNat_le.mpr (by have : (3 : UInt32).toNat = 3 := rfl; omega)
                left; constructor
                · unfold parse_kanji_numeral__loop1_body
                  refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                  rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                      ite_t (by simp [h1000]), ite_t (by simp [hbad_u])]
                  rfl
                · simp [specKanjiUnits, hd_255n, h1000_n, hbad]
              · have hbad_nu : ¬ (small_r ≤ (3 : UInt32)) := fun h => hbad (UInt32.le_iff_toNat_le.mp h)
                have hus0 : usec.toNat = 0 := hinv.2.1 (by have := hinv.2.2.2.2.2.1; omega)
                let m : UInt64 := if has_d then cur_d else (1 : UInt64)
                have hm_le9 : m.toNat ≤ 9 := hmult_le9
                have hm := u64_mul_ok (a := m) (b := (1000 : UInt64)) (by have hc : (1000 : UInt64).toNat = 1000 := rfl; rw [hc]; omega)
                have ha := u64_add_ok (a := usec) (b := m * (1000 : UInt64)) (by rw [hm.2]; have hc : (1000 : UInt64).toNat = 1000 := rfl; rw [hc]; omega)
                right
                refine ⟨total, usec + m * (1000 : UInt64), 0, false, big_r, 3, ?_, ?_, ?_⟩
                · unfold parse_kanji_numeral__loop1_body
                  refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                  rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                      ite_t (by simp [h1000]), ite_f (by simp [hbad_nu])]
                  cases has_d
                  · simp only [m, Bool.false_eq_true, ↓reduceIte] at hm ha ⊢
                    refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                    exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
                  · simp only [m, ↓reduceIte] at hm ha ⊢
                    refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                    exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
                · obtain ⟨_, _, _, _, _, _, hb4, hb3, hb2, hb1, hble⟩ := hinv
                  refine ⟨by decide, fun h => by simp at h,
                    fun _ => by rw [ha.2, hm.2]; have hc : (1000 : UInt64).toNat = 1000 := rfl; rw [hc]; omega,
                    fun h => by simp at h, fun h => by simp at h, by decide, hb4, hb3, hb2, hb1, hble⟩
                · simp only [specKanjiUnits, hd_255n, ne_eq, not_true_eq_false, ↓reduceIte, h1000_n, hbad]
                  have hz64 : (0 : UInt64).toNat = 0 := rfl
                  have h3_32 : (3 : UInt32).toNat = 3 := rfl
                  rw [ha.2, hm.2, hmult_to, hz64, h3_32]; rfl
            · have h1000_n : (surface[start.toNat + k.toNat]!).toNat ≠ 0x5343 := by rw [hbang_rc]; exact fun h => h1000 (u32_eq h)
              -- Helper for big unit flush (usec + cur_d if has_d)
              have hflush : ∃ (us : UInt64),
                  (if has_d = true then raven_add_u64 usec cur_d else pure usec) = .ok us ∧
                  us.toNat = (if has_d = true then usec.toNat + cur_d.toNat else usec.toNat) ∧
                  us.toNat ≤ 9999 := by
                cases has_d with
                | false => exact ⟨usec, rfl, rfl, by omega⟩
                | true =>
                  have ha := u64_add_ok (a := usec) (b := cur_d) (by omega)
                  exact ⟨usec + cur_d, by simp [ha.1], by simp [ha.2], by rw [ha.2]; have := hinv.1; omega⟩
              obtain ⟨us, hus_eq, hus_to, hus_le⟩ := hflush
              by_cases hman : rc = (19975 : UInt32)
              · have hman_n : (surface[start.toNat + k.toNat]!).toNat = 0x4E07 := by rw [hbang_rc, hman]; rfl
                by_cases hbad : big_r.toNat ≤ 1
                · have hbad_u : big_r ≤ (1 : UInt32) := UInt32.le_iff_toNat_le.mpr (by have : (1 : UInt32).toNat = 1 := rfl; omega)
                  left; constructor
                  · unfold parse_kanji_numeral__loop1_body
                    refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                    rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                        ite_f (by simp [h1000]), ite_t (by simp [hman]), ite_t (by simp [hbad_u])]
                    rfl
                  · simp [specKanjiUnits, hd_255n, hman_n, hbad]
                · have hbad_nu : ¬ (big_r ≤ (1 : UInt32)) := fun h => hbad (UInt32.le_iff_toNat_le.mp h)
                  by_cases hus0 : us = (0 : UInt64)
                  · have hus0_n : (if has_d = true then usec.toNat + cur_d.toNat else usec.toNat) = 0 := by rw [← hus_to, hus0]; rfl
                    left; constructor
                    · unfold parse_kanji_numeral__loop1_body
                      refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                      rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                          ite_f (by simp [h1000]), ite_t (by simp [hman]), ite_f (by simp [hbad_nu])]
                      cases has_d
                      · simp only [Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq] at hus_eq; subst hus_eq
                        rw [ite_f Bool.false_ne_true]; dsimp only
                        rw [ite_t (by simp [hus0])]; rfl
                      · simp only [↓reduceIte] at hus_eq
                        rw [ite_t rfl]
                        refine (bind_eq _ _ _ hus_eq).trans ?_; dsimp only
                        rw [ite_t (by simp [hus0])]
                        have husec_eq : us = usec := u64_eq (by simp only [↓reduceIte] at hus0_n; rw [hus0]; have : (0 : UInt64).toNat = 0 := rfl; omega)
                        rw [husec_eq]; rfl
                    · simp [specKanjiUnits, hd_255n, hman_n, hbad, hus0_n]
                  · have hus0_n : (if has_d = true then usec.toNat + cur_d.toNat else usec.toNat) ≠ 0 := fun h =>
                      hus0 (u64_eq (by rw [hus_to, h]; rfl))
                    have htot_le : total.toNat ≤ 9999999900000000 := by
                      obtain ⟨_, _, _, _, _, _, hb4, hb3, hb2, _, hble⟩ := hinv
                      by_cases h4 : big_r.toNat = 4; · have := hb4 h4; omega
                      · by_cases h3 : big_r.toNat = 3; · have := hb3 h3; omega
                        · have := hb2 (by omega); omega
                    have hm := u64_mul_ok (a := us) (b := (10000 : UInt64)) (by have hc : (10000 : UInt64).toNat = 10000 := rfl; rw [hc]; omega)
                    have ha := u64_add_ok (a := total) (b := us * (10000 : UInt64)) (by rw [hm.2]; have hc : (10000 : UInt64).toNat = 10000 := rfl; rw [hc]; omega)
                    right
                    refine ⟨total + us * (10000 : UInt64), 0, 0, false, 1, 4, ?_, ?_, ?_⟩
                    · unfold parse_kanji_numeral__loop1_body
                      refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                      rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                          ite_f (by simp [h1000]), ite_t (by simp [hman]), ite_f (by simp [hbad_nu])]
                      cases has_d
                      · simp only [Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq] at hus_eq; subst hus_eq
                        rw [ite_f Bool.false_ne_true]; dsimp only
                        rw [ite_f (by simp [hus0])]
                        refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                        exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
                      · simp only [↓reduceIte] at hus_eq
                        rw [ite_t rfl]
                        refine (bind_eq _ _ _ hus_eq).trans ?_; dsimp only
                        rw [ite_f (by simp [hus0])]
                        refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                        exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
                    · refine ⟨by decide, fun _ => rfl, fun h => by simp at h, fun h => by simp at h,
                        fun h => by simp at h, by decide,
                        fun h => by simp at h, fun h => by simp at h, fun h => by simp at h,
                        fun _ => by rw [ha.2, hm.2]; have hc : (10000 : UInt64).toNat = 10000 := rfl; rw [hc]; omega,
                        by decide⟩
                    · simp only [specKanjiUnits, hd_255n, ne_eq, not_true_eq_false, ↓reduceIte,
                        hman_n, hbad, hus0_n]
                      have hz64 : (0 : UInt64).toNat = 0 := rfl
                      have h1_32 : (1 : UInt32).toNat = 1 := rfl
                      have h4_32 : (4 : UInt32).toNat = 4 := rfl
                      rw [ha.2, hm.2, hus_to, hz64, h1_32, h4_32]; rfl
              · have hman_n : (surface[start.toNat + k.toNat]!).toNat ≠ 0x4E07 := by rw [hbang_rc]; exact fun h => hman (u32_eq h)
                by_cases hoku : rc = (20740 : UInt32)
                · have hoku_n : (surface[start.toNat + k.toNat]!).toNat = 0x5104 := by rw [hbang_rc, hoku]; rfl
                  by_cases hbad : big_r.toNat ≤ 2
                  · have hbad_u : big_r ≤ (2 : UInt32) := UInt32.le_iff_toNat_le.mpr (by have : (2 : UInt32).toNat = 2 := rfl; omega)
                    left; constructor
                    · unfold parse_kanji_numeral__loop1_body
                      refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                      rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                          ite_f (by simp [h1000]), ite_f (by simp [hman]), ite_t (by simp [hoku]), ite_t (by simp [hbad_u])]
                      rfl
                    · simp [specKanjiUnits, hd_255n, hoku_n, hbad]
                  · have hbad_nu : ¬ (big_r ≤ (2 : UInt32)) := fun h => hbad (UInt32.le_iff_toNat_le.mp h)
                    by_cases hus0 : us = (0 : UInt64)
                    · have hus0_n : (if has_d = true then usec.toNat + cur_d.toNat else usec.toNat) = 0 := by rw [← hus_to, hus0]; rfl
                      left; constructor
                      · unfold parse_kanji_numeral__loop1_body
                        refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                        rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                            ite_f (by simp [h1000]), ite_f (by simp [hman]), ite_t (by simp [hoku]), ite_f (by simp [hbad_nu])]
                        cases has_d
                        · simp only [Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq] at hus_eq; subst hus_eq
                          rw [ite_f Bool.false_ne_true]; dsimp only
                          rw [ite_t (by simp [hus0])]; rfl
                        · simp only [↓reduceIte] at hus_eq
                          rw [ite_t rfl]
                          refine (bind_eq _ _ _ hus_eq).trans ?_; dsimp only
                          rw [ite_t (by simp [hus0])]
                          have husec_eq : us = usec := u64_eq (by simp only [↓reduceIte] at hus0_n; rw [hus0]; have : (0 : UInt64).toNat = 0 := rfl; omega)
                          rw [husec_eq]; rfl
                      · simp [specKanjiUnits, hd_255n, hoku_n, hbad, hus0_n]
                    · have hus0_n : (if has_d = true then usec.toNat + cur_d.toNat else usec.toNat) ≠ 0 := fun h =>
                        hus0 (u64_eq (by rw [hus_to, h]; rfl))
                      have htot_le : total.toNat ≤ 9999000000000000 := by
                        obtain ⟨_, _, _, _, _, _, hb4, hb3, _, _, hble⟩ := hinv
                        by_cases h4 : big_r.toNat = 4; · have := hb4 h4; omega
                        · have := hb3 (by omega); omega
                      have hm := u64_mul_ok (a := us) (b := (100000000 : UInt64)) (by have hc : (100000000 : UInt64).toNat = 100000000 := rfl; rw [hc]; omega)
                      have ha := u64_add_ok (a := total) (b := us * (100000000 : UInt64)) (by rw [hm.2]; have hc : (100000000 : UInt64).toNat = 100000000 := rfl; rw [hc]; omega)
                      right
                      refine ⟨total + us * (100000000 : UInt64), 0, 0, false, 2, 4, ?_, ?_, ?_⟩
                      · unfold parse_kanji_numeral__loop1_body
                        refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                        rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                            ite_f (by simp [h1000]), ite_f (by simp [hman]), ite_t (by simp [hoku]), ite_f (by simp [hbad_nu])]
                        cases has_d
                        · simp only [Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq] at hus_eq; subst hus_eq
                          rw [ite_f Bool.false_ne_true]; dsimp only
                          rw [ite_f (by simp [hus0])]
                          refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                          exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
                        · simp only [↓reduceIte] at hus_eq
                          rw [ite_t rfl]
                          refine (bind_eq _ _ _ hus_eq).trans ?_; dsimp only
                          rw [ite_f (by simp [hus0])]
                          refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                          exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
                      · refine ⟨by decide, fun _ => rfl, fun h => by simp at h, fun h => by simp at h,
                          fun h => by simp at h, by decide,
                          fun h => by simp at h, fun h => by simp at h,
                          fun _ => by rw [ha.2, hm.2]; have hc : (100000000 : UInt64).toNat = 100000000 := rfl; rw [hc]; omega,
                          fun h => by simp at h, by decide⟩
                      · simp only [specKanjiUnits, hd_255n, ne_eq, not_true_eq_false, ↓reduceIte,
                          hoku_n, hbad, hus0_n]
                        have hz64 : (0 : UInt64).toNat = 0 := rfl
                        have h2_32 : (2 : UInt32).toNat = 2 := rfl
                        have h4_32 : (4 : UInt32).toNat = 4 := rfl
                        rw [ha.2, hm.2, hus_to, hz64, h2_32, h4_32]; rfl
                · have hoku_n : (surface[start.toNat + k.toNat]!).toNat ≠ 0x5104 := by rw [hbang_rc]; exact fun h => hoku (u32_eq h)
                  by_cases hcho : rc = (20806 : UInt32)
                  · have hcho_n : (surface[start.toNat + k.toNat]!).toNat = 0x5146 := by rw [hbang_rc, hcho]; rfl
                    by_cases hbad : big_r.toNat ≤ 3
                    · have hbad_u : big_r ≤ (3 : UInt32) := UInt32.le_iff_toNat_le.mpr (by have : (3 : UInt32).toNat = 3 := rfl; omega)
                      left; constructor
                      · unfold parse_kanji_numeral__loop1_body
                        refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                        rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                            ite_f (by simp [h1000]), ite_f (by simp [hman]), ite_f (by simp [hoku]),
                            ite_t (by simp [hcho]), ite_t (by simp [hbad_u])]
                        rfl
                      · simp [specKanjiUnits, hd_255n, hcho_n, hbad]
                    · have hbad_nu : ¬ (big_r ≤ (3 : UInt32)) := fun h => hbad (UInt32.le_iff_toNat_le.mp h)
                      by_cases hus0 : us = (0 : UInt64)
                      · have hus0_n : (if has_d = true then usec.toNat + cur_d.toNat else usec.toNat) = 0 := by rw [← hus_to, hus0]; rfl
                        left; constructor
                        · unfold parse_kanji_numeral__loop1_body
                          refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                          rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                              ite_f (by simp [h1000]), ite_f (by simp [hman]), ite_f (by simp [hoku]),
                              ite_t (by simp [hcho]), ite_f (by simp [hbad_nu])]
                          cases has_d
                          · simp only [Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq] at hus_eq; subst hus_eq
                            rw [ite_f Bool.false_ne_true]; dsimp only
                            rw [ite_t (by simp [hus0])]; rfl
                          · simp only [↓reduceIte] at hus_eq
                            rw [ite_t rfl]
                            refine (bind_eq _ _ _ hus_eq).trans ?_; dsimp only
                            rw [ite_t (by simp [hus0])]
                            have husec_eq : us = usec := u64_eq (by simp only [↓reduceIte] at hus0_n; rw [hus0]; have : (0 : UInt64).toNat = 0 := rfl; omega)
                            rw [husec_eq]; rfl
                        · simp [specKanjiUnits, hd_255n, hcho_n, hbad, hus0_n]
                      · have hus0_n : (if has_d = true then usec.toNat + cur_d.toNat else usec.toNat) ≠ 0 := fun h =>
                          hus0 (u64_eq (by rw [hus_to, h]; rfl))
                        have htot0 : total.toNat = 0 := hinv.2.2.2.2.2.2.1 (by have := hinv.2.2.2.2.2.2.2.2.2.2; omega)
                        have hm := u64_mul_ok (a := us) (b := (1000000000000 : UInt64)) (by have hc : (1000000000000 : UInt64).toNat = 1000000000000 := rfl; rw [hc]; omega)
                        have ha := u64_add_ok (a := total) (b := us * (1000000000000 : UInt64)) (by rw [hm.2]; have hc : (1000000000000 : UInt64).toNat = 1000000000000 := rfl; rw [hc]; omega)
                        right
                        refine ⟨total + us * (1000000000000 : UInt64), 0, 0, false, 3, 4, ?_, ?_, ?_⟩
                        · unfold parse_kanji_numeral__loop1_body
                          refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                          rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                              ite_f (by simp [h1000]), ite_f (by simp [hman]), ite_f (by simp [hoku]),
                              ite_t (by simp [hcho]), ite_f (by simp [hbad_nu])]
                          cases has_d
                          · simp only [Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq] at hus_eq; subst hus_eq
                            rw [ite_f Bool.false_ne_true]; dsimp only
                            rw [ite_f (by simp [hus0])]
                            refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                            exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
                          · simp only [↓reduceIte] at hus_eq
                            rw [ite_t rfl]
                            refine (bind_eq _ _ _ hus_eq).trans ?_; dsimp only
                            rw [ite_f (by simp [hus0])]
                            refine (bind_eq _ _ _ (bind_eq _ _ _ hm.1 |>.trans ha.1)).trans ?_
                            exact (bind_eq _ _ _ (u32_add_ok hk1_add)).trans rfl
                        · refine ⟨by decide, fun _ => rfl, fun h => by simp at h, fun h => by simp at h,
                            fun h => by simp at h, by decide,
                            fun h => by simp at h,
                            fun _ => by rw [ha.2, hm.2]; have hc : (1000000000000 : UInt64).toNat = 1000000000000 := rfl; rw [hc]; omega,
                            fun h => by simp at h, fun h => by simp at h, by decide⟩
                        · simp only [specKanjiUnits, hd_255n, ne_eq, not_true_eq_false, ↓reduceIte,
                            hcho_n, hbad, hus0_n]
                          have hz64 : (0 : UInt64).toNat = 0 := rfl
                          have h3_32 : (3 : UInt32).toNat = 3 := rfl
                          have h4_32 : (4 : UInt32).toNat = 4 := rfl
                          rw [ha.2, hm.2, hus_to, hz64, h3_32, h4_32]; rfl
                  · have hcho_n : (surface[start.toNat + k.toNat]!).toNat ≠ 0x5146 := by rw [hbang_rc]; exact fun h => hcho (u32_eq h)
                    left; constructor
                    · unfold parse_kanji_numeral__loop1_body
                      refine (bind_bind_eq _ rc _ d _ hr_eval hdv_ok).trans ?_
                      rw [ite_f (by simp [hd_eq]), ite_f (by simp [h10]), ite_f (by simp [h100]),
                          ite_f (by simp [h1000]), ite_f (by simp [hman]), ite_f (by simp [hoku]),
                          ite_f (by simp [hcho])]
                      rfl
                    · simp [specKanjiUnits, hd_255n, h10_n, h100_n, h1000_n, hman_n, hoku_n, hcho_n]
    rcases hstep with ⟨hbody, hnone⟩ | ⟨tot1, usec1, curd1, hasd1, br1, sr1, hbody, hinv1, hspec1⟩
    · refine ⟨some fail, total, usec, cur_d, has_d, big_r, small_r, k, ?_, rfl, hnone⟩
      unfold parse_kanji_numeral__loop1
      have hnn : ¬ (((kl.toNat : Int) - (k.toNat : Int)) < 0) := by omega
      simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
    · have hdec : parse_kanji_numeral__loop1_m surface start kl fail tot1 usec1 curd1 hasd1 br1 sr1 (k + 1) <
                  parse_kanji_numeral__loop1_m surface start kl fail total usec cur_d has_d big_r small_r k := by
        unfold parse_kanji_numeral__loop1_m parse_kanji_numeral__loop1_measure; simp only [pure, Except.pure, hk1_to]; omega
      obtain ⟨r, tot', usec', curd', hasd', br', sr', k', hrec, hpost⟩ :=
        ih tot1 usec1 curd1 hasd1 br1 sr1 (k + 1) (by omega) (by omega) hinv1
      refine ⟨r, tot', usec', curd', hasd', br', sr', k', ?_, ?_⟩
      · unfold parse_kanji_numeral__loop1
        have hnn : ¬ (((kl.toNat : Int) - (k.toNat : Int)) < 0) := by omega
        have hltm : (((kl.toNat : Int) - ((k + 1).toNat : Int)) < ((kl.toNat : Int) - (k.toNat : Int))) := by
          rw [hk1_to]; omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
          bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, show (0 : Nat) ≠ 2 by decide,
          hdec, hrec, parse_kanji_numeral__loop1_measure, hltm]
      · rw [hk1_to] at hpost; rw [hspec1]; exact hpost

theorem parse_kanji_numeral_spec (surface : Array UInt32) (start kl : UInt32)
    (hssz : surface.size ≤ MAX_SURFACE_RUNES.toNat) :
    parse_kanji_numeral surface start kl = .ok (specParseKanjiNumeral surface start.toNat kl.toNat) := by
  have hssz128 : surface.size ≤ 128 := hssz
  have hlen_ok := u32_len_ok (n := surface.size) (by omega)
  generalize hn_def : UInt32.ofNat surface.size = n
  have hlen_ok' : raven_len_u32 surface.size = .ok n := by rw [← hn_def]; exact hlen_ok
  have hn_to : n.toNat = surface.size := by rw [← hn_def]; exact u32_ofNat_toNat (by omega)
  unfold parse_kanji_numeral specParseKanjiNumeral
  simp only [bind, Except.bind, pure, Except.pure, hlen_ok']
  let fail : Parsed_Num := { end_pos := start, val := 0, n_digits := 0, has_val := false, ok := false }
  have hfail_eq : ({ end_pos := UInt32.ofNat start.toNat, val := 0, n_digits := 0, has_val := false, ok := false } : Parsed_Num) = fail := by
    have : UInt32.ofNat start.toNat = start := u32_eq (by rw [u32_ofNat_toNat start.toNat_lt])
    simp [fail, this]
  by_cases hbad : kl.toNat = 0 ∨ kl.toNat > 32 ∨ start.toNat + kl.toNat > surface.size
  · have ht2 :
        (if ((decide (kl = (0 : UInt32)) || decide (kl > (32 : UInt32))) || decide (start > n)) = true then
          (pure true : Except RavenFault Bool)
         else (do let x1 ← raven_sub_u32 n start; pure (decide (kl > x1)))) = .ok true := by
      by_cases hb1 : kl.toNat = 0 ∨ kl.toNat > 32 ∨ start.toNat > surface.size
      · have hg : ((decide (kl = (0 : UInt32)) || decide (kl > (32 : UInt32))) || decide (start > n)) = true := by
          rcases hb1 with a | a | a
          · have : kl = (0 : UInt32) := u32_eq a; simp [this]
          · have : kl > (32 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (32 : UInt32).toNat = 32 := rfl; omega); simp [this]
          · have : start > n := UInt32.lt_iff_toNat_lt.mpr (by omega); simp [this]
        simp [hg, pure, Except.pure]
      · have hg : ((decide (kl = (0 : UInt32)) || decide (kl > (32 : UInt32))) || decide (start > n)) = false := by
          apply Bool.eq_false_iff.mpr; intro ht
          simp only [Bool.or_eq_true, decide_eq_true_eq] at ht
          rcases ht with (a | a) | a
          · exact hb1 (Or.inl (by rw [a]; rfl))
          · exact hb1 (Or.inr (Or.inl (UInt32.lt_iff_toNat_lt.mp a)))
          · exact hb1 (Or.inr (Or.inr (by have := UInt32.lt_iff_toNat_lt.mp a; omega)))
        have hsub : start.toNat ≤ n.toNat := by omega
        have hsub_to : (n - start).toNat = surface.size - start.toNat := by rw [u32_sub_toNat hsub, hn_to]
        have hkl_gt : kl > n - start := UInt32.lt_iff_toNat_lt.mpr (by omega)
        simp [hg, u32_sub_ok hsub, hkl_gt, bind, Except.bind, pure, Except.pure]
    simp only [bind, Except.bind, pure, Except.pure] at ht2
    rw [ht2]; simp [hbad]
  · have hkl1 : 1 ≤ kl.toNat := by omega
    have hkl32 : kl.toNat ≤ 32 := by omega
    have hbounds : start.toNat + kl.toNat ≤ surface.size := by omega
    have ht2 :
        (if ((decide (kl = (0 : UInt32)) || decide (kl > (32 : UInt32))) || decide (start > n)) = true then
          (pure true : Except RavenFault Bool)
         else (do let x1 ← raven_sub_u32 n start; pure (decide (kl > x1)))) = .ok false := by
      have hg : ((decide (kl = (0 : UInt32)) || decide (kl > (32 : UInt32))) || decide (start > n)) = false := by
        apply Bool.eq_false_iff.mpr; intro ht
        simp only [Bool.or_eq_true, decide_eq_true_eq] at ht
        rcases ht with (a | a) | a
        · exact hbad (Or.inl (by rw [a]; rfl))
        · exact hbad (Or.inr (Or.inl (UInt32.lt_iff_toNat_lt.mp a)))
        · exact hbad (Or.inr (Or.inr (by have := UInt32.lt_iff_toNat_lt.mp a; omega)))
      have hsub : start.toNat ≤ n.toNat := by omega
      have hsub_to : (n - start).toNat = surface.size - start.toNat := by rw [u32_sub_toNat hsub, hn_to]
      have hkl_ng : ¬ (kl > n - start) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
      simp [hg, u32_sub_ok hsub, hkl_ng, bind, Except.bind, pure, Except.pure]
    simp only [bind, Except.bind, pure, Except.pure] at ht2
    rw [ht2]
    simp only [Bool.false_eq_true, ↓reduceIte, hbad]
    obtain ⟨all_d', fd', k0', hloop0, hall_eq, hfd_eq⟩ :=
      parse_kanji_loop0_spec surface start kl hssz128 hbounds kl.toNat 0 0
        (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
    have hz32 : (0 : UInt32).toNat = 0 := rfl
    have hz8 : (0 : UInt8).toNat = 0 := rfl
    rw [hz32, hz8] at hall_eq hfd_eq
    rw [hloop0]; dsimp only
    cases hall : (specKanjiAllDigits surface start.toNat kl.toNat 0 0).1 with
    | true =>
      rw [hall] at hall_eq; subst hall_eq
      simp only [↓reduceIte]
      by_cases hk1 : kl.toNat = 1
      · have hk1_u : kl = (1 : UInt32) := u32_eq hk1
        have hadd1 : start.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
        have h1_32 : (1 : UInt32).toNat = 1 := rfl
        simp only [hk1_u, h1_32, decide_true, ↓reduceIte, u32_add_ok hadd1, Except.ok.injEq]
        have hs1 : start + (1 : UInt32) = UInt32.ofNat (start.toNat + 1) :=
          u32_eq (by rw [u32_add_toNat hadd1, u32_ofNat_toNat (by omega)]; rfl)
        have hlt64 : fd'.toNat < 18446744073709551616 := by have := fd'.toNat_lt; omega
        have hfd64 : raven_ofint_u64 (fd'.toNat : Int) = UInt64.ofNat (specKanjiAllDigits surface start.toNat 1 0 0).2 :=
          u64_eq (by rw [ofint_u64_nat _ hlt64, hfd_eq, hk1, u64_ofNat_toNat (by rw [← hk1, ← hfd_eq]; exact hlt64)])
        rw [hs1, hfd64]
      · have hk1_nu : kl ≠ (1 : UInt32) := fun h => hk1 (by rw [h]; rfl)
        have haddk : start.toNat + kl.toNat < 4294967296 := by omega
        simp only [hk1_nu, decide_false, Bool.false_eq_true, ↓reduceIte, hk1, u32_add_ok haddk,
          Except.ok.injEq]
        have hsk : start + kl = UInt32.ofNat (start.toNat + kl.toNat) :=
          u32_eq (by rw [u32_add_toNat haddk, u32_ofNat_toNat (by omega)])
        have hkl_u : kl = UInt32.ofNat kl.toNat := u32_eq (by rw [u32_ofNat_toNat (by omega)])
        rw [hsk, ← hkl_u]
    | false =>
      rw [hall] at hall_eq; subst hall_eq
      simp only [Bool.false_eq_true, ↓reduceIte]
      have hinv0 : kanjiUnitInv (0 : UInt64).toNat (0 : UInt64).toNat (0 : UInt64).toNat (4 : UInt32).toNat (4 : UInt32).toNat := by
        refine ⟨by decide, fun _ => rfl, fun h => by simp at h, fun h => by simp at h, fun h => by simp at h,
          by decide, fun _ => rfl, fun h => by simp at h, fun h => by simp at h, fun h => by simp at h, by decide⟩
      obtain ⟨r, tot', usec', curd', hasd', br', sr', k', hloop1, hpost1⟩ :=
        parse_kanji_loop1_spec surface start kl fail hssz128 hbounds kl.toNat 0 0 0 false 4 4 0
          (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega) hinv0
      have hz64 : (0 : UInt64).toNat = 0 := rfl
      have h4_32 : (4 : UInt32).toNat = 4 := rfl
      rw [hz32, hz64, h4_32] at hpost1
      dsimp only [fail] at hloop1
      rw [hloop1]; dsimp only
      cases r with
      | some f =>
        obtain ⟨rfl, hnone⟩ := hpost1
        rw [hnone, hfail_eq]
      | none =>
        obtain ⟨hinv', hspec_eq⟩ := hpost1
        have hb' := kanjiUnitInv_bounds hinv'
        have hflush : ∃ (us : UInt64),
            (if hasd' = true then raven_add_u64 usec' curd' else pure usec') = .ok us ∧
            us.toNat = (if hasd' = true then usec'.toNat + curd'.toNat else usec'.toNat) ∧
            us.toNat ≤ 9999 := by
          cases hasd' with
          | false => exact ⟨usec', rfl, rfl, by omega⟩
          | true =>
            have ha := u64_add_ok (a := usec') (b := curd') (by omega)
            exact ⟨usec' + curd', by simp [ha.1], by simp [ha.2], by rw [ha.2]; have := hinv'.1; omega⟩
        obtain ⟨us, hus_eq, hus_to, hus_le⟩ := hflush
        have hadd_tot := u64_add_ok (a := tot') (b := us) (by omega)
        let fin_tot : UInt64 := tot' + us
        have hfin_to : fin_tot.toNat = tot'.toNat + (if hasd' = true then usec'.toNat + curd'.toNat else usec'.toNat) := by
          rw [hadd_tot.2, hus_to]
        rw [← hspec_eq, ← hfin_to]
        cases hasd'
        · simp only [Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq] at hus_eq
          subst hus_eq
          simp only [Bool.false_eq_true, ↓reduceIte, hadd_tot.1]
          by_cases hz : fin_tot.toNat = 0
          · have hzu : fin_tot = (0 : UInt64) := u64_eq hz
            simp only [fin_tot] at hzu; simp [hzu, hz]
          · have hzu : fin_tot ≠ (0 : UInt64) := fun h => hz (by rw [h]; rfl)
            have haddk : start.toNat + kl.toNat < 4294967296 := by omega
            simp only [fin_tot] at hzu
            simp only [hzu, decide_false, Bool.false_eq_true, ↓reduceIte, hz, u32_add_ok haddk, Except.ok.injEq]
            have hsk : start + kl = UInt32.ofNat (start.toNat + kl.toNat) :=
              u32_eq (by rw [u32_add_toNat haddk, u32_ofNat_toNat (by omega)])
            have hft : fin_tot = UInt64.ofNat fin_tot.toNat :=
              u64_eq (by rw [u64_ofNat_toNat fin_tot.toNat_lt])
            rw [hsk]; dsimp only [fin_tot] at hft; rw [← hft]
        · simp only [↓reduceIte] at hus_eq
          simp only [↓reduceIte, hus_eq, hadd_tot.1]
          by_cases hz : fin_tot.toNat = 0
          · have hzu : fin_tot = (0 : UInt64) := u64_eq hz
            simp only [fin_tot] at hzu; simp [hzu, hz]
          · have hzu : fin_tot ≠ (0 : UInt64) := fun h => hz (by rw [h]; rfl)
            have haddk : start.toNat + kl.toNat < 4294967296 := by omega
            simp only [fin_tot] at hzu
            simp only [hzu, decide_false, Bool.false_eq_true, ↓reduceIte, hz, u32_add_ok haddk, Except.ok.injEq]
            have hsk : start + kl = UInt32.ofNat (start.toNat + kl.toNat) :=
              u32_eq (by rw [u32_add_toNat haddk, u32_ofNat_toNat (by omega)])
            have hft : fin_tot = UInt64.ofNat fin_tot.toNat :=
              u64_eq (by rw [u64_ofNat_toNat fin_tot.toNat_lt])
            rw [hsk]; dsimp only [fin_tot] at hft; rw [← hft]

theorem parse_kanji_numeral_ok (surface : Array UInt32) (start kl : UInt32)
    (hssz : surface.size ≤ MAX_SURFACE_RUNES.toNat) :
    parse_kanji_numeral_no_fault surface start kl := by
  unfold parse_kanji_numeral_no_fault; rw [parse_kanji_numeral_spec surface start kl hssz]; rfl

theorem parse_kanji_numeral_ok_witness :
    ∃ (surface : Array UInt32) (_ _ : UInt32),
      ∃ (_ : surface.size ≤ MAX_SURFACE_RUNES.toNat), True :=
  ⟨#[], 0, 1, by decide, trivial⟩

-- ============================================================================
-- 15. `verify_protected_spans`
-- ============================================================================

/-- Printable non-space ASCII (`0x21..=0x7E`): digits, Latin letters, and ASCII punctuation. -/
def isProtectedAscii (r : UInt32) : Bool :=
  decide (33 ≤ r.toNat ∧ r.toNat ≤ 126)

/-- `surface[s_start .. s_start + len)` equals `reading[r_start .. r_start + len)` verbatim. -/
def sliceEqAt (reading surface : Array UInt32) (r_start s_start len : Nat) : Prop :=
  r_start + len ≤ reading.size ∧ s_start + len ≤ surface.size ∧
  ∀ k, k < len → surface[s_start + k]! = reading[r_start + k]!

/-- End index of the maximal protected ASCII run starting at `i` in `reading`. -/
def specScanRunEnd (reading : Array UInt32) : Nat → Nat → Nat
  | 0, i => i
  | fuel + 1, i =>
    if i < reading.size ∧ isProtectedAscii (reading[i]!) then
      specScanRunEnd reading fuel (i + 1)
    else i

/-- Earliest `p ∈ [start_p, max_p]` where `sliceEqAt reading surface run_start p run_len`. -/
def specFindSlice (reading surface : Array UInt32) (run_start run_len : Nat) :
    Nat → Nat → Option Nat
  | 0, _ => none
  | fuel + 1, p =>
    if decide (∀ k, k < run_len → surface[p + k]! = reading[run_start + k]!) then some p
    else specFindSlice reading surface run_start run_len fuel (p + 1)

/-- Independent recursive specification of `verify_protected_spans` from `(i, surf_pos)`. -/
def specProtectedSpansFrom (reading surface : Array UInt32) : Nat → Nat → Nat → Bool
  | 0, _, _ => true
  | fuel + 1, i, surf_pos =>
    if i < reading.size then
      if !isProtectedAscii (reading[i]!) then
        specProtectedSpansFrom reading surface fuel (i + 1) surf_pos
      else
        let run_start := i
        let run_end := specScanRunEnd reading (reading.size - (i + 1)) (i + 1)
        let run_len := run_end - run_start
        let next_sp : Option Nat :=
          if run_start = 0 then
            if run_len ≤ surface.size ∧ (∀ k, k < run_len → surface[k]! = reading[k]!) then some run_len
            else none
          else
            if run_len ≤ surface.size ∧ surf_pos ≤ surface.size - run_len then
              match specFindSlice reading surface run_start run_len (surface.size - run_len + 1 - surf_pos) surf_pos with
              | some fp => some (fp + run_len)
              | none => none
            else none
        match next_sp with
        | none => false
        | some sp' =>
          if run_end = reading.size ∧ sp' ≠ surface.size then
            if run_len ≤ surface.size ∧
               (∀ k, k < run_len → surface[surface.size - run_len + k]! = reading[run_start + k]!) then
              specProtectedSpansFrom reading surface fuel run_end sp'
            else false
          else
            specProtectedSpansFrom reading surface fuel run_end sp'
    else true

/-- Independent specification: every maximal protected ASCII run in `reading` appears verbatim in `surface` in order, anchored at start/end. -/
def specProtectedSpans (reading surface : Array UInt32) : Prop :=
  specProtectedSpansFrom reading surface reading.size 0 0 = true

private theorem not_prot_iff (r : UInt32) :
    (decide (r < (33 : UInt32)) || decide (r > (126 : UInt32))) = !isProtectedAscii r := by
  unfold isProtectedAscii
  have h1 : (r < (33 : UInt32)) ↔ r.toNat < 33 := UInt32.lt_iff_toNat_lt
  have h2 : (r > (126 : UInt32)) ↔ r.toNat > 126 := UInt32.lt_iff_toNat_lt
  by_cases c1 : r.toNat < 33 <;> by_cases c2 : r.toNat > 126 <;> simp [h1, h2, c1, c2] <;> omega

private theorem prot_loop1_spec (reading : Array UInt32) (m : UInt32)
    (hm : m.toNat = reading.size) (hsz : reading.size ≤ 64)
    (rem : Nat) (i : UInt32) (hrem : reading.size - i.toNat = rem) (hi : i.toNat ≤ reading.size) :
    ∃ i', verify_protected_spans__loop1 reading m i = .ok (none, i') ∧
      i'.toNat = specScanRunEnd reading rem i.toNat ∧
      i.toNat ≤ i'.toNat ∧ i'.toNat ≤ reading.size := by
  induction rem generalizing i with
  | zero =>
    have hge : ¬ (i < m) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨i, ?_, rfl, Nat.le_refl _, hi⟩
    unfold verify_protected_spans__loop1; simp [hge, pure, Except.pure]
  | succ rem ih =>
    have hlt_n : i.toNat < reading.size := by omega
    have hlt_u : i < m := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : verify_protected_spans__loop1_measure reading m i = .ok ((m.toNat : Int) - (i.toNat : Int)) := rfl
    have hbang : reading[i.toNat]! = reading[i.toNat]'hlt_n := by simp [hlt_n]
    by_cases hp : isProtectedAscii (reading[i.toNat]!) = true
    · have hnp : (decide (reading[i.toNat]'hlt_n < (33 : UInt32)) || decide (reading[i.toNat]'hlt_n > (126 : UInt32))) = false := by
        rw [not_prot_iff, ← hbang, hp]; rfl
      have hi1_add : i.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hi1_to : (i + (1 : UInt32)).toNat = i.toNat + 1 := by rw [u32_add_toNat hi1_add]; rfl
      have hbody : verify_protected_spans__loop1_body reading m i = .ok (0, none, i + 1) := by
        unfold verify_protected_spans__loop1_body
        simp only [bind, Except.bind, pure, Except.pure, aget_ok_val reading i.toNat hlt_n,
          hnp, Bool.false_eq_true, ↓reduceIte, u32_add_ok hi1_add]
      have hdec : verify_protected_spans__loop1_m reading m (i + 1) < verify_protected_spans__loop1_m reading m i := by
        unfold verify_protected_spans__loop1_m verify_protected_spans__loop1_measure; simp only [pure, Except.pure, hi1_to]; omega
      obtain ⟨i', hrec, hsp, hle1, hle2⟩ := ih (i + 1) (by omega) (by omega)
      refine ⟨i', ?_, ?_, by omega, hle2⟩
      · unfold verify_protected_spans__loop1
        have hnn : ¬ (((m.toNat : Int) - (i.toNat : Int)) < 0) := by omega
        have hltm : (((m.toNat : Int) - ((i + 1).toNat : Int)) < ((m.toNat : Int) - (i.toNat : Int))) := by
          rw [hi1_to]; omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
          bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, Nat.zero_ne_one,
          hdec, hrec, verify_protected_spans__loop1_measure, hltm]
      · simp only [specScanRunEnd, hlt_n, hp, and_self, ↓reduceIte]
        rw [hi1_to] at hsp; exact hsp
    · have hnp : (decide (reading[i.toNat]'hlt_n < (33 : UInt32)) || decide (reading[i.toNat]'hlt_n > (126 : UInt32))) = true := by
        rw [not_prot_iff, ← hbang, Bool.eq_false_iff.mpr hp]; rfl
      have hbody : verify_protected_spans__loop1_body reading m i = .ok (1, none, i) := by
        unfold verify_protected_spans__loop1_body
        simp only [bind, Except.bind, pure, Except.pure, aget_ok_val reading i.toNat hlt_n, hnp, ↓reduceIte]
      refine ⟨i, ?_, ?_, Nat.le_refl _, hi⟩
      · unfold verify_protected_spans__loop1
        have hnn : ¬ (((m.toNat : Int) - (i.toNat : Int)) < 0) := by omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
      · simp [specScanRunEnd, hp]

private theorem prot_loop2_spec (reading surface : Array UInt32) (run_len : UInt32)
    (hrm : reading.size ≤ 64) (_hsn : surface.size ≤ 128)
    (hlr : run_len.toNat ≤ reading.size) (hls : run_len.toNat ≤ surface.size)
    (rem : Nat) (k0 : UInt32) (hrem : run_len.toNat - k0.toNat = rem) (hk0 : k0.toNat ≤ run_len.toNat) :
    ∃ r k0', verify_protected_spans__loop2 reading surface run_len k0 = .ok (r, k0') ∧
      (r = none ↔ ∀ k, k0.toNat ≤ k → k < run_len.toNat → surface[k]! = reading[k]!) ∧
      (r ≠ none → r = some false) := by
  induction rem generalizing k0 with
  | zero =>
    have hge : ¬ (k0 < run_len) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨none, k0, ?_, ?_, fun h => absurd rfl h⟩
    · unfold verify_protected_spans__loop2; simp [hge, pure, Except.pure]
    · simp only [true_iff]; intro k h1 h2; omega
  | succ rem ih =>
    have hlt_u : k0 < run_len := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : verify_protected_spans__loop2_measure reading surface run_len k0 =
        .ok ((run_len.toNat : Int) - (k0.toNat : Int)) := rfl
    have hk_r : k0.toNat < reading.size := by omega
    have hk_s : k0.toNat < surface.size := by omega
    have hbr : reading[k0.toNat]! = reading[k0.toNat]'hk_r := by simp [hk_r]
    have hbs : surface[k0.toNat]! = surface[k0.toNat]'hk_s := by simp [hk_s]
    by_cases heq : surface[k0.toNat]! = reading[k0.toNat]!
    · have heq' : surface[k0.toNat]'hk_s = reading[k0.toNat]'hk_r := by rw [← hbs, ← hbr]; exact heq
      have hk1_add : k0.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hk1_to : (k0 + (1 : UInt32)).toNat = k0.toNat + 1 := by rw [u32_add_toNat hk1_add]; rfl
      have hbody : verify_protected_spans__loop2_body reading surface run_len k0 = .ok (0, none, k0 + 1) := by
        unfold verify_protected_spans__loop2_body
        simp only [bind, Except.bind, pure, Except.pure, aget_ok_val surface k0.toNat hk_s,
          aget_ok_val reading k0.toNat hk_r, heq', ne_eq, not_true_eq_false, decide_false,
          Bool.false_eq_true, ↓reduceIte, u32_add_ok hk1_add]
      have hdec : verify_protected_spans__loop2_m reading surface run_len (k0 + 1) <
                  verify_protected_spans__loop2_m reading surface run_len k0 := by
        unfold verify_protected_spans__loop2_m verify_protected_spans__loop2_measure; simp only [pure, Except.pure, hk1_to]; omega
      obtain ⟨r, k0', hrec, hiff, hsf⟩ := ih (k0 + 1) (by omega) (by omega)
      refine ⟨r, k0', ?_, ?_, hsf⟩
      · unfold verify_protected_spans__loop2
        have hnn : ¬ (((run_len.toNat : Int) - (k0.toNat : Int)) < 0) := by omega
        have hltm : (((run_len.toNat : Int) - ((k0 + 1).toNat : Int)) < ((run_len.toNat : Int) - (k0.toNat : Int))) := by
          rw [hk1_to]; omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
          bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, show (0 : Nat) ≠ 2 by decide,
          hdec, hrec, verify_protected_spans__loop2_measure, hltm]
      · rw [hiff, hk1_to]
        constructor
        · intro hall k h1 h2; by_cases hke : k = k0.toNat; subst hke; exact heq; exact hall k (by omega) h2
        · intro hall k h1 h2; exact hall k (by omega) h2
    · have hne' : surface[k0.toNat]'hk_s ≠ reading[k0.toNat]'hk_r := fun h => heq (by rw [hbs, hbr, h])
      have hbody : verify_protected_spans__loop2_body reading surface run_len k0 = .ok (2, some false, k0) := by
        unfold verify_protected_spans__loop2_body
        simp only [bind, Except.bind, pure, Except.pure, aget_ok_val surface k0.toNat hk_s,
          aget_ok_val reading k0.toNat hk_r, hne', ne_eq, not_false_eq_true, decide_true, ↓reduceIte]
      refine ⟨some false, k0, ?_, ?_, fun _ => rfl⟩
      · unfold verify_protected_spans__loop2
        have hnn : ¬ (((run_len.toNat : Int) - (k0.toNat : Int)) < 0) := by omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
      · constructor
        · intro h; exact absurd h (by simp)
        · intro hall; exact absurd (hall k0.toNat (Nat.le_refl _) (by omega)) heq

private theorem prot_loop4_spec (reading surface : Array UInt32) (run_start run_len p : UInt32)
    (hrm : reading.size ≤ 64) (hsn : surface.size ≤ 128)
    (hlr : run_start.toNat + run_len.toNat ≤ reading.size)
    (hls : p.toNat + run_len.toNat ≤ surface.size)
    (rem : Nat) (k1 : UInt32) (hrem : run_len.toNat - k1.toNat = rem) (hk1 : k1.toNat ≤ run_len.toNat) :
    ∃ eq' k1', verify_protected_spans__loop4 reading surface run_start run_len p true k1 = .ok (none, eq', k1') ∧
      (eq' = true ↔ ∀ k, k1.toNat ≤ k → k < run_len.toNat → surface[p.toNat + k]! = reading[run_start.toNat + k]!) := by
  induction rem generalizing k1 with
  | zero =>
    have hge : ¬ (k1 < run_len) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨true, k1, ?_, ?_⟩
    · unfold verify_protected_spans__loop4; simp [hge, pure, Except.pure]
    · simp only [true_iff]; intro k h1 h2; omega
  | succ rem ih =>
    have hlt_u : k1 < run_len := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : verify_protected_spans__loop4_measure reading surface run_start run_len p true k1 =
        .ok ((run_len.toNat : Int) - (k1.toNat : Int)) := rfl
    have hadd_p : p.toNat + k1.toNat < 4294967296 := by omega
    have hadd_p_to : (p + k1).toNat = p.toNat + k1.toNat := u32_add_toNat hadd_p
    have hadd_r : run_start.toNat + k1.toNat < 4294967296 := by omega
    have hadd_r_to : (run_start + k1).toNat = run_start.toNat + k1.toNat := u32_add_toNat hadd_r
    have hk_s : p.toNat + k1.toNat < surface.size := by omega
    have hk_r : run_start.toNat + k1.toNat < reading.size := by omega
    have hbs : surface[p.toNat + k1.toNat]! = surface[p.toNat + k1.toNat]'hk_s := by simp [hk_s]
    have hbr : reading[run_start.toNat + k1.toNat]! = reading[run_start.toNat + k1.toNat]'hk_r := by simp [hk_r]
    by_cases heq : surface[p.toNat + k1.toNat]! = reading[run_start.toNat + k1.toNat]!
    · have heq' : surface[p.toNat + k1.toNat]'hk_s = reading[run_start.toNat + k1.toNat]'hk_r := by rw [← hbs, ← hbr]; exact heq
      have hk1_add : k1.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hk1_to : (k1 + (1 : UInt32)).toNat = k1.toNat + 1 := by rw [u32_add_toNat hk1_add]; rfl
      have hbody : verify_protected_spans__loop4_body reading surface run_start run_len p true k1 = .ok (0, none, true, k1 + 1) := by
        unfold verify_protected_spans__loop4_body
        simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd_p, hadd_p_to,
          u32_add_ok hadd_r, hadd_r_to, aget_ok_val surface (p.toNat + k1.toNat) hk_s,
          aget_ok_val reading (run_start.toNat + k1.toNat) hk_r, heq', ne_eq, not_true_eq_false,
          decide_false, Bool.false_eq_true, ↓reduceIte, u32_add_ok hk1_add]
      have hdec : verify_protected_spans__loop4_m reading surface run_start run_len p true (k1 + 1) <
                  verify_protected_spans__loop4_m reading surface run_start run_len p true k1 := by
        unfold verify_protected_spans__loop4_m verify_protected_spans__loop4_measure; simp only [pure, Except.pure, hk1_to]; omega
      obtain ⟨eq', k1', hrec, hiff⟩ := ih (k1 + 1) (by omega) (by omega)
      refine ⟨eq', k1', ?_, ?_⟩
      · unfold verify_protected_spans__loop4
        have hnn : ¬ (((run_len.toNat : Int) - (k1.toNat : Int)) < 0) := by omega
        have hltm : (((run_len.toNat : Int) - ((k1 + 1).toNat : Int)) < ((run_len.toNat : Int) - (k1.toNat : Int))) := by
          rw [hk1_to]; omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
          bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, Nat.zero_ne_one,
          hdec, hrec, verify_protected_spans__loop4_measure, hltm]
      · rw [hiff, hk1_to]
        constructor
        · intro hall k h1 h2; by_cases hke : k = k1.toNat; subst hke; exact heq; exact hall k (by omega) h2
        · intro hall k h1 h2; exact hall k (by omega) h2
    · have hne' : surface[p.toNat + k1.toNat]'hk_s ≠ reading[run_start.toNat + k1.toNat]'hk_r := fun h => heq (by rw [hbs, hbr, h])
      have hbody : verify_protected_spans__loop4_body reading surface run_start run_len p true k1 = .ok (1, none, false, k1) := by
        unfold verify_protected_spans__loop4_body
        simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd_p, hadd_p_to,
          u32_add_ok hadd_r, hadd_r_to, aget_ok_val surface (p.toNat + k1.toNat) hk_s,
          aget_ok_val reading (run_start.toNat + k1.toNat) hk_r, hne', ne_eq, not_false_eq_true,
          decide_true, ↓reduceIte]
      refine ⟨false, k1, ?_, ?_⟩
      · unfold verify_protected_spans__loop4
        have hnn : ¬ (((run_len.toNat : Int) - (k1.toNat : Int)) < 0) := by omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
      · constructor
        · intro h; exact absurd h Bool.false_ne_true
        · intro hall; exact absurd (hall k1.toNat (Nat.le_refl _) (by omega)) heq

private theorem prot_loop3_spec (reading surface : Array UInt32) (run_start run_len max_p : UInt32)
    (hrm : reading.size ≤ 64) (hsn : surface.size ≤ 128)
    (hlr : run_start.toNat + run_len.toNat ≤ reading.size)
    (hmp : max_p.toNat = surface.size - run_len.toNat) (hls : run_len.toNat ≤ surface.size)
    (rem : Nat) (p : UInt32) (hrem : max_p.toNat + 1 - p.toNat = rem) (hp : p.toNat ≤ max_p.toNat + 1) :
    ∃ found' found_at' p',
      verify_protected_spans__loop3 reading surface run_start run_len max_p false 0 p =
        .ok (none, found', found_at', p') ∧
      match specFindSlice reading surface run_start.toNat run_len.toNat rem p.toNat with
      | none => found' = false
      | some fp => found' = true ∧ found_at'.toNat = fp ∧ p.toNat ≤ fp ∧ fp ≤ max_p.toNat := by
  induction rem generalizing p with
  | zero =>
    have hgt : ¬ (p ≤ max_p) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
    refine ⟨false, 0, p, ?_, rfl⟩
    unfold verify_protected_spans__loop3; simp [hgt, pure, Except.pure]
  | succ rem ih =>
    have hle_u : p ≤ max_p := UInt32.le_iff_toNat_le.mpr (by omega)
    have hmcur : verify_protected_spans__loop3_measure reading surface run_start run_len max_p false 0 p =
        .ok (((max_p.toNat : Int) + 1) - (p.toNat : Int)) := rfl
    obtain ⟨eq', k1', hloop4, heq_iff⟩ :=
      prot_loop4_spec reading surface run_start run_len p hrm hsn hlr (by omega) run_len.toNat 0
        (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
    have hz0 : (0 : UInt32).toNat = 0 := rfl
    rw [hz0] at heq_iff
    have heq_iff' : eq' = true ↔ ∀ k, k < run_len.toNat → surface[p.toNat + k]! = reading[run_start.toNat + k]! := by
      rw [heq_iff]; exact ⟨fun h k hk => h k (Nat.zero_le _) hk, fun h k _ hk => h k hk⟩
    by_cases hhit : eq' = true
    · subst hhit
      have hall := heq_iff'.mp rfl
      have hbody : verify_protected_spans__loop3_body reading surface run_start run_len max_p false 0 p =
          .ok (1, none, true, p, p) := by
        unfold verify_protected_spans__loop3_body
        simp only [bind, Except.bind, pure, Except.pure, hloop4, ↓reduceIte]
      refine ⟨true, p, p, ?_, ?_⟩
      · unfold verify_protected_spans__loop3
        have hnn : ¬ ((((max_p.toNat : Int) + 1) - (p.toNat : Int)) < 0) := by omega
        simp only [hle_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
      · unfold specFindSlice
        rw [ite_t (decide_eq_true hall)]
        exact ⟨rfl, rfl, Nat.le_refl _, by omega⟩
    · have hmiss : eq' = false := Bool.eq_false_iff.mpr hhit
      subst hmiss
      have hnall : ¬ (∀ k, k < run_len.toNat → surface[p.toNat + k]! = reading[run_start.toNat + k]!) :=
        fun h => Bool.false_ne_true (heq_iff'.mpr h)
      have hp1_add : p.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hp1_to : (p + (1 : UInt32)).toNat = p.toNat + 1 := by rw [u32_add_toNat hp1_add]; rfl
      have hbody : verify_protected_spans__loop3_body reading surface run_start run_len max_p false 0 p =
          .ok (0, none, false, 0, p + 1) := by
        unfold verify_protected_spans__loop3_body
        simp only [bind, Except.bind, pure, Except.pure, hloop4, Bool.false_eq_true, ↓reduceIte, u32_add_ok hp1_add]
      have hdec : verify_protected_spans__loop3_m reading surface run_start run_len max_p false 0 (p + 1) <
                  verify_protected_spans__loop3_m reading surface run_start run_len max_p false 0 p := by
        unfold verify_protected_spans__loop3_m verify_protected_spans__loop3_measure; simp only [pure, Except.pure, hp1_to]; omega
      obtain ⟨found', found_at', p', hrec, hpost⟩ := ih (p + 1) (by omega) (by omega)
      refine ⟨found', found_at', p', ?_, ?_⟩
      · unfold verify_protected_spans__loop3
        have hnn : ¬ ((((max_p.toNat : Int) + 1) - (p.toNat : Int)) < 0) := by omega
        have hltm : ((((max_p.toNat : Int) + 1) - ((p + 1).toNat : Int)) < (((max_p.toNat : Int) + 1) - (p.toNat : Int))) := by
          rw [hp1_to]; omega
        simp only [hle_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
          bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, Nat.zero_ne_one,
          hdec, hrec, verify_protected_spans__loop3_measure, hltm]
      · simp only [specFindSlice, hnall, decide_false, Bool.false_eq_true, ↓reduceIte]
        rw [hp1_to] at hpost
        cases hsp : specFindSlice reading surface run_start.toNat run_len.toNat rem (p.toNat + 1) with
        | none => rw [hsp] at hpost; exact hpost
        | some fp =>
          rw [hsp] at hpost; obtain ⟨a1, a2, a3, a4⟩ := hpost
          exact ⟨a1, a2, by omega, a4⟩

private theorem prot_loop5_spec (reading surface : Array UInt32) (run_start run_len tail_start : UInt32)
    (hrm : reading.size ≤ 64) (hsn : surface.size ≤ 128)
    (hlr : run_start.toNat + run_len.toNat ≤ reading.size)
    (hlt : tail_start.toNat + run_len.toNat ≤ surface.size)
    (rem : Nat) (k2 : UInt32) (hrem : run_len.toNat - k2.toNat = rem) (hk2 : k2.toNat ≤ run_len.toNat) :
    ∃ r k2', verify_protected_spans__loop5 reading surface run_start run_len tail_start k2 = .ok (r, k2') ∧
      (r = none ↔ ∀ k, k2.toNat ≤ k → k < run_len.toNat → surface[tail_start.toNat + k]! = reading[run_start.toNat + k]!) ∧
      (r ≠ none → r = some false) := by
  induction rem generalizing k2 with
  | zero =>
    have hge : ¬ (k2 < run_len) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨none, k2, ?_, ?_, fun h => absurd rfl h⟩
    · unfold verify_protected_spans__loop5; simp [hge, pure, Except.pure]
    · simp only [true_iff]; intro k h1 h2; omega
  | succ rem ih =>
    have hlt_u : k2 < run_len := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : verify_protected_spans__loop5_measure reading surface run_start run_len tail_start k2 =
        .ok ((run_len.toNat : Int) - (k2.toNat : Int)) := rfl
    have hadd_t : tail_start.toNat + k2.toNat < 4294967296 := by omega
    have hadd_t_to : (tail_start + k2).toNat = tail_start.toNat + k2.toNat := u32_add_toNat hadd_t
    have hadd_r : run_start.toNat + k2.toNat < 4294967296 := by omega
    have hadd_r_to : (run_start + k2).toNat = run_start.toNat + k2.toNat := u32_add_toNat hadd_r
    have hk_s : tail_start.toNat + k2.toNat < surface.size := by omega
    have hk_r : run_start.toNat + k2.toNat < reading.size := by omega
    have hbs : surface[tail_start.toNat + k2.toNat]! = surface[tail_start.toNat + k2.toNat]'hk_s := by simp [hk_s]
    have hbr : reading[run_start.toNat + k2.toNat]! = reading[run_start.toNat + k2.toNat]'hk_r := by simp [hk_r]
    by_cases heq : surface[tail_start.toNat + k2.toNat]! = reading[run_start.toNat + k2.toNat]!
    · have heq' : surface[tail_start.toNat + k2.toNat]'hk_s = reading[run_start.toNat + k2.toNat]'hk_r := by rw [← hbs, ← hbr]; exact heq
      have hk1_add : k2.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hk1_to : (k2 + (1 : UInt32)).toNat = k2.toNat + 1 := by rw [u32_add_toNat hk1_add]; rfl
      have hbody : verify_protected_spans__loop5_body reading surface run_start run_len tail_start k2 = .ok (0, none, k2 + 1) := by
        unfold verify_protected_spans__loop5_body
        simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd_t, hadd_t_to,
          u32_add_ok hadd_r, hadd_r_to, aget_ok_val surface (tail_start.toNat + k2.toNat) hk_s,
          aget_ok_val reading (run_start.toNat + k2.toNat) hk_r, heq', ne_eq, not_true_eq_false,
          decide_false, Bool.false_eq_true, ↓reduceIte, u32_add_ok hk1_add]
      have hdec : verify_protected_spans__loop5_m reading surface run_start run_len tail_start (k2 + 1) <
                  verify_protected_spans__loop5_m reading surface run_start run_len tail_start k2 := by
        unfold verify_protected_spans__loop5_m verify_protected_spans__loop5_measure; simp only [pure, Except.pure, hk1_to]; omega
      obtain ⟨r, k2', hrec, hiff, hsf⟩ := ih (k2 + 1) (by omega) (by omega)
      refine ⟨r, k2', ?_, ?_, hsf⟩
      · unfold verify_protected_spans__loop5
        have hnn : ¬ (((run_len.toNat : Int) - (k2.toNat : Int)) < 0) := by omega
        have hltm : (((run_len.toNat : Int) - ((k2 + 1).toNat : Int)) < ((run_len.toNat : Int) - (k2.toNat : Int))) := by
          rw [hk1_to]; omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
          bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, show (0 : Nat) ≠ 2 by decide,
          hdec, hrec, verify_protected_spans__loop5_measure, hltm]
      · rw [hiff, hk1_to]
        constructor
        · intro hall k h1 h2; by_cases hke : k = k2.toNat; subst hke; exact heq; exact hall k (by omega) h2
        · intro hall k h1 h2; exact hall k (by omega) h2
    · have hne' : surface[tail_start.toNat + k2.toNat]'hk_s ≠ reading[run_start.toNat + k2.toNat]'hk_r := fun h => heq (by rw [hbs, hbr, h])
      have hbody : verify_protected_spans__loop5_body reading surface run_start run_len tail_start k2 = .ok (2, some false, k2) := by
        unfold verify_protected_spans__loop5_body
        simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd_t, hadd_t_to,
          u32_add_ok hadd_r, hadd_r_to, aget_ok_val surface (tail_start.toNat + k2.toNat) hk_s,
          aget_ok_val reading (run_start.toNat + k2.toNat) hk_r, hne', ne_eq, not_false_eq_true,
          decide_true, ↓reduceIte]
      refine ⟨some false, k2, ?_, ?_, fun _ => rfl⟩
      · unfold verify_protected_spans__loop5
        have hnn : ¬ (((run_len.toNat : Int) - (k2.toNat : Int)) < 0) := by omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
      · constructor
        · intro h; exact absurd h (by simp)
        · intro hall; exact absurd (hall k2.toNat (Nat.le_refl _) (by omega)) heq

private theorem specProtectedSpansFrom_fuel_indep (reading surface : Array UInt32) :
    ∀ (f1 f2 i sp : Nat), reading.size - i ≤ f1 → reading.size - i ≤ f2 →
      specProtectedSpansFrom reading surface f1 i sp =
      specProtectedSpansFrom reading surface f2 i sp := by
  intro f1
  induction f1 with
  | zero =>
    intro f2 i sp h1 h2
    have hge : ¬ (i < reading.size) := by omega
    cases f2 with
    | zero => rfl
    | succ f2' => simp [specProtectedSpansFrom, hge]
  | succ f1 ih =>
    intro f2 i sp h1 h2
    by_cases hlt : i < reading.size
    · cases f2 with
      | zero => omega
      | succ f2' =>
        simp only [specProtectedSpansFrom, hlt, ↓reduceIte]
        by_cases hp : isProtectedAscii (reading[i]!) = true
        · simp only [hp, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
          have hge_end : ∀ (k a : Nat), a ≤ specScanRunEnd reading k a := by
            intro k; induction k with
            | zero => intro _; exact Nat.le_refl _
            | succ k ihk =>
              intro a; unfold specScanRunEnd; split
              · have := ihk (a + 1); omega
              · exact Nat.le_refl _
          have hend_ge := hge_end (reading.size - (i + 1)) (i + 1)
          generalize hre_def : specScanRunEnd reading (reading.size - (i + 1)) (i + 1) = re
          have hend_ge' : i + 1 ≤ re := by rw [← hre_def]; exact hend_ge
          cases hsp : (if i = 0 then
              if re - i ≤ surface.size ∧ ∀ k < re - i, surface[k]! = reading[k]! then some (re - i) else none
            else
              if re - i ≤ surface.size ∧ sp ≤ surface.size - (re - i) then
                match specFindSlice reading surface i (re - i) (surface.size - (re - i) + 1 - sp) sp with
                | some fp => some (fp + (re - i))
                | none => none
              else none) with
          | none => rfl
          | some sp' =>
            dsimp only
            by_cases htail : re = reading.size ∧ sp' ≠ surface.size
            · simp only [htail.1, eq_true htail.2, and_self, ↓reduceIte]
              by_cases htl : reading.size - i ≤ surface.size ∧ ∀ k < reading.size - i, surface[surface.size - (reading.size - i) + k]! = reading[i + k]!
              · rw [ite_t htl, ite_t htl]; exact ih f2' reading.size sp' (by omega) (by omega)
              · rw [ite_f htl, ite_f htl]
            · simp only [htail, ↓reduceIte]
              exact ih f2' re sp' (by omega) (by omega)
        · have hpf : isProtectedAscii (reading[i]!) = false := Bool.eq_false_iff.mpr hp
          simp only [hpf, Bool.not_false, ↓reduceIte]
          exact ih f2' (i + 1) sp (by omega) (by omega)
    · cases f2 with
      | zero => simp [specProtectedSpansFrom, hlt]
      | succ f2' => simp [specProtectedSpansFrom, hlt]

private theorem prot_loop0_spec (reading surface : Array UInt32) (m n : UInt32)
    (hm : m.toNat = reading.size) (hn : n.toNat = surface.size)
    (hrm : reading.size ≤ 64) (hsn : surface.size ≤ 128)
    (rem : Nat) (surf_pos i : UInt32)
    (hrem : reading.size - i.toNat = rem) (hi : i.toNat ≤ reading.size) (hsp : surf_pos.toNat ≤ surface.size) :
    ∃ r sp' i', verify_protected_spans__loop0 reading surface m n surf_pos i = .ok (r, sp', i') ∧
      (r = none ↔ specProtectedSpansFrom reading surface rem i.toNat surf_pos.toNat = true) ∧
      (r ≠ none → r = some false) := by
  induction rem using Nat.strongRecOn generalizing surf_pos i with
  | ind rem ih =>
    cases rem with
    | zero =>
      have hge : ¬ (i < m) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
      refine ⟨none, surf_pos, i, ?_, by simp [specProtectedSpansFrom], fun h => absurd rfl h⟩
      unfold verify_protected_spans__loop0; simp [hge, pure, Except.pure]
    | succ rem' =>
      have hlt_n : i.toNat < reading.size := by omega
      have hlt_u : i < m := UInt32.lt_iff_toNat_lt.mpr (by omega)
      have hmcur : verify_protected_spans__loop0_measure reading surface m n surf_pos i =
          .ok ((m.toNat : Int) - (i.toNat : Int)) := rfl
      have hbang : reading[i.toNat]! = reading[i.toNat]'hlt_n := by simp [hlt_n]
      have hi1_add : i.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hi1_to : (i + (1 : UInt32)).toNat = i.toNat + 1 := by rw [u32_add_toNat hi1_add]; rfl
      by_cases hp : isProtectedAscii (reading[i.toNat]!) = true
      · have hnp : (decide (reading[i.toNat]'hlt_n < (33 : UInt32)) || decide (reading[i.toNat]'hlt_n > (126 : UInt32))) = false := by
          rw [not_prot_iff, ← hbang, hp]; rfl
        obtain ⟨i_end, hloop1, hiend_eq, hiend_ge, hiend_le⟩ :=
          prot_loop1_spec reading m hm hrm (reading.size - (i.toNat + 1)) (i + 1) (by omega) (by omega)
        rw [hi1_to] at hiend_eq hiend_ge
        have hsub_rl : i.toNat ≤ i_end.toNat := by omega
        generalize hrl_def : i_end - i = run_len
        have hsub_rl_ok : raven_sub_u32 i_end i = .ok run_len := by rw [← hrl_def]; exact u32_sub_ok hsub_rl
        have hrl_to : run_len.toNat = i_end.toNat - i.toNat := by rw [← hrl_def]; exact u32_sub_toNat hsub_rl
        -- Step A: match run in surface
        have hstepA :
            ∃ (next_sp : Option UInt32),
              (if decide (i = (0 : UInt32)) = true then
                if decide (run_len > n) = true then (pure (none : Option UInt32) : Except RavenFault (Option UInt32))
                else
                  (do let t9 ← verify_protected_spans__loop2 reading surface run_len (0 : UInt32)
                      if let some _ := t9.1 then pure none else pure (some run_len))
               else
                (do let t11 ← (if decide (run_len > n) = true then pure true
                               else (do let x10 ← raven_sub_u32 n run_len; pure (decide (surf_pos > x10))))
                    if t11 = true then pure none
                    else
                      let max_p ← raven_sub_u32 n run_len
                      let t22 ← verify_protected_spans__loop3 reading surface i run_len max_p false (0 : UInt32) surf_pos
                      if !t22.2.1 then pure none
                      else (do let t23 ← raven_add_u32 t22.2.2.1 run_len; pure (some t23)))) = .ok next_sp ∧
              (match next_sp with
               | none =>
                 (if i.toNat = 0 then
                    if i_end.toNat - i.toNat ≤ surface.size ∧ ∀ k < i_end.toNat - i.toNat, surface[k]! = reading[k]! then some (i_end.toNat - i.toNat) else none
                  else
                    if i_end.toNat - i.toNat ≤ surface.size ∧ surf_pos.toNat ≤ surface.size - (i_end.toNat - i.toNat) then
                      match specFindSlice reading surface i.toNat (i_end.toNat - i.toNat) (surface.size - (i_end.toNat - i.toNat) + 1 - surf_pos.toNat) surf_pos.toNat with
                      | some fp => some (fp + (i_end.toNat - i.toNat))
                      | none => none
                    else none) = none
               | some sp1 =>
                 sp1.toNat ≤ surface.size ∧
                 (if i.toNat = 0 then
                    if i_end.toNat - i.toNat ≤ surface.size ∧ ∀ k < i_end.toNat - i.toNat, surface[k]! = reading[k]! then some (i_end.toNat - i.toNat) else none
                  else
                    if i_end.toNat - i.toNat ≤ surface.size ∧ surf_pos.toNat ≤ surface.size - (i_end.toNat - i.toNat) then
                      match specFindSlice reading surface i.toNat (i_end.toNat - i.toNat) (surface.size - (i_end.toNat - i.toNat) + 1 - surf_pos.toNat) surf_pos.toNat with
                      | some fp => some (fp + (i_end.toNat - i.toNat))
                      | none => none
                    else none) = some sp1.toNat) := by
          by_cases hi0 : i = (0 : UInt32)
          · have hi0_n : i.toNat = 0 := by rw [hi0]; rfl
            simp only [hi0, decide_true, ↓reduceIte]
            by_cases hgt : run_len.toNat > surface.size
            · have hgt_u : run_len > n := UInt32.lt_iff_toNat_lt.mpr (by omega)
              refine ⟨none, by simp [hgt_u, pure, Except.pure], ?_⟩
              have hnl : ¬ (i_end.toNat - 0 ≤ surface.size) := by omega
              simp only [Nat.sub_zero] at hnl ⊢; simp [hnl]
            · have hle_u : ¬ (run_len > n) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
              obtain ⟨r2, k0', hloop2, hiff2, _⟩ :=
                prot_loop2_spec reading surface run_len hrm hsn (by omega) (by omega) run_len.toNat 0
                  (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
              have hz0 : (0 : UInt32).toNat = 0 := rfl
              rw [hz0] at hiff2
              cases r2 with
              | none =>
                have hall := fun k hk => hiff2.mp rfl k (Nat.zero_le _) (by omega)
                refine ⟨some run_len, by simp [hle_u, hloop2, bind, Except.bind, pure, Except.pure],
                  by omega, ?_⟩
                have hall' : ∀ k < i_end.toNat, surface[k]! = reading[k]! := fun k hk => hall k (by omega)
                have hz0' : (0 : UInt32).toNat = 0 := rfl
                simp only [hz0', Nat.sub_zero, show i_end.toNat ≤ surface.size by omega, eq_true hall', and_self, ↓reduceIte, hrl_to, hi0_n]
              | some b =>
                have hnall : ¬ (∀ k < i_end.toNat, surface[k]! = reading[k]!) := fun h => by
                  have := hiff2.mpr (fun k _ hk => h k (by omega)); simp at this
                refine ⟨none, by simp [hle_u, hloop2, bind, Except.bind, pure, Except.pure], ?_⟩
                have hz0' : (0 : UInt32).toNat = 0 := rfl
                simp only [hz0', Nat.sub_zero, hnall, and_false, ↓reduceIte]
          · have hi0_n : i.toNat ≠ 0 := fun h => hi0 (u32_eq h)
            simp only [hi0, decide_false, Bool.false_eq_true, ↓reduceIte, hi0_n]
            by_cases hfit : run_len.toNat ≤ surface.size ∧ surf_pos.toNat ≤ surface.size - run_len.toNat
            · have hng : ¬ (run_len > n) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
              have hsub_mp : run_len.toNat ≤ n.toNat := by omega
              have hmp_to : (n - run_len).toNat = surface.size - run_len.toNat := by rw [u32_sub_toNat hsub_mp, hn]
              have hsp_le : ¬ (surf_pos > n - run_len) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
              obtain ⟨f3, fa3, p3, hloop3, hpost3⟩ :=
                prot_loop3_spec reading surface i run_len (n - run_len) hrm hsn (by omega) hmp_to hfit.1
                  ((n - run_len).toNat + 1 - surf_pos.toNat) surf_pos rfl (by omega)
              rw [hmp_to, hrl_to] at hpost3
              cases hfs : specFindSlice reading surface i.toNat (i_end.toNat - i.toNat)
                  (surface.size - (i_end.toNat - i.toNat) + 1 - surf_pos.toNat) surf_pos.toNat with
              | none =>
                rw [hfs] at hpost3; subst hpost3
                refine ⟨none, ?_, ?_⟩
                · simp [hng, u32_sub_ok hsub_mp, hsp_le, hloop3, bind, Except.bind, pure, Except.pure]
                · rw [← hrl_to]; simp [hrl_to]
              | some fp =>
                rw [hfs] at hpost3
                obtain ⟨rfl, hfa_eq, hfp_ge, hfp_le⟩ := hpost3
                have hadd_fp : fa3.toNat + run_len.toNat < 4294967296 := by omega
                have hadd_fp_to : (fa3 + run_len).toNat = fp + (i_end.toNat - i.toNat) := by
                  rw [u32_add_toNat hadd_fp, hfa_eq, hrl_to]
                refine ⟨some (fa3 + run_len), ?_, by omega, ?_⟩
                · simp [hng, u32_sub_ok hsub_mp, hsp_le, hloop3, u32_add_ok hadd_fp, bind, Except.bind, pure, Except.pure]
                · simp only [show i_end.toNat - i.toNat ≤ surface.size by omega,
                        show surf_pos.toNat ≤ surface.size - (i_end.toNat - i.toNat) by omega,
                        and_self, ↓reduceIte, hadd_fp_to]
            · have ht11 :
                  (if decide (run_len > n) = true then (pure true : Except RavenFault Bool)
                   else (do let x10 ← raven_sub_u32 n run_len; pure (decide (surf_pos > x10)))) = .ok true := by
                by_cases hgt : run_len.toNat > surface.size
                · have hgt_u : run_len > n := UInt32.lt_iff_toNat_lt.mpr (by omega)
                  simp [hgt_u, pure, Except.pure]
                · have hng : ¬ (run_len > n) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
                  have hsub_mp : run_len.toNat ≤ n.toNat := by omega
                  have hmp_to : (n - run_len).toNat = surface.size - run_len.toNat := by rw [u32_sub_toNat hsub_mp, hn]
                  have hsp_gt : surf_pos > n - run_len := UInt32.lt_iff_toNat_lt.mpr (by omega)
                  simp [hng, u32_sub_ok hsub_mp, hsp_gt, bind, Except.bind, pure, Except.pure]
              refine ⟨none, ?_, ?_⟩
              · simp only [bind, Except.bind, pure, Except.pure] at ht11 ⊢; rw [ht11]; rfl
              · have hnf : ¬ (i_end.toNat - i.toNat ≤ surface.size ∧ surf_pos.toNat ≤ surface.size - (i_end.toNat - i.toNat)) := by
                  rw [← hrl_to]; exact hfit
                simp only [hnf, ↓reduceIte]
        obtain ⟨next_sp, hstepA_eq, hstepA_post⟩ := hstepA
        simp only [bind, Except.bind, pure, Except.pure] at hstepA_eq
        -- Connect hstepA to loop0_body and handle the tail check
        have hbody_step :
            ((∃ sp_f, verify_protected_spans__loop0_body reading surface m n surf_pos i = .ok (2, some false, sp_f, i_end)) ∧
             specProtectedSpansFrom reading surface (rem' + 1) i.toNat surf_pos.toNat = false) ∨
            (∃ sp1 : UInt32,
              sp1.toNat ≤ surface.size ∧
              verify_protected_spans__loop0_body reading surface m n surf_pos i = .ok (0, none, sp1, i_end) ∧
              specProtectedSpansFrom reading surface (rem' + 1) i.toNat surf_pos.toNat =
              specProtectedSpansFrom reading surface rem' i_end.toNat sp1.toNat) := by
          cases next_sp with
          | none =>
            left; constructor
            · refine ⟨surf_pos, ?_⟩
              unfold verify_protected_spans__loop0_body
              simp only [bind, Except.bind, pure, Except.pure, aget_ok_val reading i.toNat hlt_n,
                hnp, Bool.false_eq_true, ↓reduceIte, u32_add_ok hi1_add, hloop1, hsub_rl_ok]
              by_cases hi0 : i = (0 : UInt32)
              · simp only [hi0, decide_true, ↓reduceIte] at hstepA_eq ⊢
                by_cases hgt : run_len > n
                · simp [hgt]
                · simp only [hgt, decide_false, Bool.false_eq_true, ↓reduceIte] at hstepA_eq ⊢
                  cases hl2 : verify_protected_spans__loop2 reading surface run_len 0 with
                  | error e => simp [hl2] at hstepA_eq
                  | ok v =>
                    rw [hl2] at hstepA_eq; dsimp only at hstepA_eq ⊢
                    cases hv1 : v.1 with
                    | none => simp [hv1] at hstepA_eq
                    | some b =>
                      have hgl : ¬ (run_len.toNat > surface.size) := fun h => hgt (UInt32.lt_iff_toNat_lt.mpr (by omega))
                      obtain ⟨r2, k0', hl2', _, hsf2⟩ :=
                        prot_loop2_spec reading surface run_len hrm hsn (by omega) (by omega) run_len.toNat 0
                          (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
                      rw [hl2] at hl2'; injection hl2' with heqv
                      have hr2_eq : r2 = some b := (congrArg Prod.fst heqv.symm).trans hv1
                      have hbf := hsf2 (by rw [hr2_eq]; simp)
                      rw [hr2_eq] at hbf; injection hbf with hbf'; subst hbf'; rfl
              · simp only [hi0, decide_false, Bool.false_eq_true, ↓reduceIte] at hstepA_eq ⊢
                by_cases hgt : run_len > n
                · simp [hgt]
                · simp only [hgt, decide_false, Bool.false_eq_true, ↓reduceIte] at hstepA_eq ⊢
                  cases hmp : raven_sub_u32 n run_len with
                  | error e => rw [hmp] at hstepA_eq; simp at hstepA_eq
                  | ok mp =>
                    rw [hmp] at hstepA_eq; dsimp only at hstepA_eq ⊢
                    by_cases hsp_gt : surf_pos > mp
                    · simp [hsp_gt]
                    · simp only [hsp_gt, decide_false, Bool.false_eq_true, ↓reduceIte] at hstepA_eq ⊢
                      cases hl3 : verify_protected_spans__loop3 reading surface i run_len mp false 0 surf_pos with
                      | error e => rw [hl3] at hstepA_eq; simp at hstepA_eq
                      | ok v =>
                        rw [hl3] at hstepA_eq; dsimp only at hstepA_eq ⊢
                        cases hf : v.2.1 with
                        | false => simp
                        | true =>
                          simp only [hf, Bool.not_true, Bool.false_eq_true, ↓reduceIte] at hstepA_eq
                          cases hadd : raven_add_u32 v.2.2.1 run_len with
                          | error e => rw [hadd] at hstepA_eq; simp at hstepA_eq
                          | ok _ => rw [hadd] at hstepA_eq; simp at hstepA_eq
            · simp only [specProtectedSpansFrom, hlt_n, hp, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
              rw [← hiend_eq, hstepA_post]
          | some sp1 =>
            obtain ⟨hsp1_le, hsp1_spec⟩ := hstepA_post
            have hprefix_body :
                verify_protected_spans__loop0_body reading surface m n surf_pos i =
                (do
                  if decide (i_end = m) && decide (sp1 ≠ n) then
                    if decide (run_len > n) then return (2, some false, sp1, i_end)
                    let tail_start ← raven_sub_u32 n run_len
                    let t32 ← verify_protected_spans__loop5 reading surface i run_len tail_start (0 : UInt32)
                    if let some raven_r := t32.1 then return (2, some raven_r, sp1, i_end)
                  return (0, none, sp1, i_end)) := by
              unfold verify_protected_spans__loop0_body
              simp only [bind, Except.bind, pure, Except.pure, aget_ok_val reading i.toNat hlt_n,
                hnp, Bool.false_eq_true, ↓reduceIte, u32_add_ok hi1_add, hloop1, hsub_rl_ok]
              by_cases hi0 : i = (0 : UInt32)
              · simp only [hi0, decide_true, ↓reduceIte] at hstepA_eq ⊢
                by_cases hgt : run_len > n
                · simp [hgt] at hstepA_eq
                · simp only [hgt, decide_false, Bool.false_eq_true, ↓reduceIte] at hstepA_eq ⊢
                  cases hl2 : verify_protected_spans__loop2 reading surface run_len 0 with
                  | error e => rw [hl2] at hstepA_eq; simp at hstepA_eq
                  | ok v =>
                    rw [hl2] at hstepA_eq; dsimp only at hstepA_eq ⊢
                    cases hv1 : v.1 with
                    | some b => simp [hv1] at hstepA_eq
                    | none =>
                      simp only [hv1, Except.ok.injEq, Option.some.injEq] at hstepA_eq
                      subst hstepA_eq; rfl
              · simp only [hi0, decide_false, Bool.false_eq_true, ↓reduceIte] at hstepA_eq ⊢
                by_cases hgt : run_len > n
                · simp [hgt] at hstepA_eq
                · simp only [hgt, decide_false, Bool.false_eq_true, ↓reduceIte] at hstepA_eq ⊢
                  cases hmp : raven_sub_u32 n run_len with
                  | error e => rw [hmp] at hstepA_eq; simp at hstepA_eq
                  | ok mp =>
                    rw [hmp] at hstepA_eq; dsimp only at hstepA_eq ⊢
                    by_cases hsp_gt : surf_pos > mp
                    · simp [hsp_gt] at hstepA_eq
                    · simp only [hsp_gt, decide_false, Bool.false_eq_true, ↓reduceIte] at hstepA_eq ⊢
                      cases hl3 : verify_protected_spans__loop3 reading surface i run_len mp false 0 surf_pos with
                      | error e => rw [hl3] at hstepA_eq; simp at hstepA_eq
                      | ok v =>
                        rw [hl3] at hstepA_eq; dsimp only at hstepA_eq ⊢
                        cases hf : v.2.1 with
                        | false => simp [hf] at hstepA_eq
                        | true =>
                          simp only [hf, Bool.not_true, Bool.false_eq_true, ↓reduceIte] at hstepA_eq ⊢
                          cases hadd : raven_add_u32 v.2.2.1 run_len with
                          | error e => rw [hadd] at hstepA_eq; simp at hstepA_eq
                          | ok spv =>
                            rw [hadd] at hstepA_eq
                            simp only [Except.ok.injEq, Option.some.injEq] at hstepA_eq
                            subst hstepA_eq; rfl
            -- Now evaluate the tail check
            by_cases htail : i_end.toNat = reading.size ∧ sp1.toNat ≠ surface.size
            · have htail_b : (decide (i_end = m) && decide (sp1 ≠ n)) = true := by
                have h1 : i_end = m := u32_eq (by rw [htail.1, hm])
                have h2 : sp1 ≠ n := fun h => htail.2 (by rw [h, hn])
                simp [h1, h2]
              by_cases hgt : run_len.toNat > surface.size
              · have hgt_u : run_len > n := UInt32.lt_iff_toNat_lt.mpr (by omega)
                left; constructor
                · exact ⟨sp1, by rw [hprefix_body]; simp only [htail_b, ↓reduceIte, hgt_u, decide_true, pure, Except.pure]⟩
                · simp only [specProtectedSpansFrom, hlt_n, hp, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
                  rw [← hiend_eq, hsp1_spec]; dsimp only
                  have hnl : ¬ (reading.size - i.toNat ≤ surface.size) := by omega
                  simp only [htail.1, eq_true htail.2, and_self, ↓reduceIte, hnl, false_and]
              · have hng_u : ¬ (run_len > n) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
                have hsub_t : run_len.toNat ≤ n.toNat := by omega
                have hts_to : (n - run_len).toNat = surface.size - run_len.toNat := by rw [u32_sub_toNat hsub_t, hn]
                obtain ⟨r5, k2', hloop5, hiff5, hsf5⟩ :=
                  prot_loop5_spec reading surface i run_len (n - run_len) hrm hsn (by omega) (by omega)
                    run_len.toNat 0 (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
                have hz0 : (0 : UInt32).toNat = 0 := rfl
                rw [hz0, hts_to, hrl_to] at hiff5
                cases r5 with
                | none =>
                  have hall := fun k hk => hiff5.mp rfl k (Nat.zero_le _) (by omega)
                  right; refine ⟨sp1, hsp1_le, ?_, ?_⟩
                  · rw [hprefix_body]; simp only [htail_b, ↓reduceIte, hng_u, decide_false, Bool.false_eq_true,
                      u32_sub_ok hsub_t, hloop5, bind, Except.bind, pure, Except.pure]
                  · simp only [specProtectedSpansFrom, hlt_n, hp, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
                    rw [← hiend_eq, hsp1_spec]; dsimp only
                    rw [htail.1] at hall
                    simp only [htail.1, eq_true htail.2, and_self, ↓reduceIte, show reading.size - i.toNat ≤ surface.size by omega, eq_true hall]
                | some b =>
                  have hbf := hsf5 (by simp); injection hbf with hbf'; subst hbf'
                  have hnall : ¬ (∀ k < i_end.toNat - i.toNat, surface[surface.size - (i_end.toNat - i.toNat) + k]! = reading[i.toNat + k]!) := fun h => by
                    have := hiff5.mpr (fun k _ hk => h k (by omega)); simp at this
                  left; constructor
                  · exact ⟨sp1, by rw [hprefix_body]; simp only [htail_b, ↓reduceIte, hng_u, decide_false, Bool.false_eq_true,
                      u32_sub_ok hsub_t, hloop5, bind, Except.bind, pure, Except.pure]⟩
                  · simp only [specProtectedSpansFrom, hlt_n, hp, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
                    rw [← hiend_eq, hsp1_spec]; dsimp only
                    rw [htail.1] at hnall
                    simp only [htail.1, eq_true htail.2, and_self, ↓reduceIte, hnall, and_false]
            · have htail_f : (decide (i_end = m) && decide (sp1 ≠ n)) = false := by
                apply Bool.eq_false_iff.mpr; intro ht
                have hpair := Bool.and_eq_true_iff.mp ht
                have h1 : i_end.toNat = reading.size := by rw [of_decide_eq_true hpair.1, hm]
                have h2 : sp1.toNat ≠ surface.size := fun h => of_decide_eq_true hpair.2 (u32_eq (by rw [h, hn]))
                exact htail ⟨h1, h2⟩
              right; refine ⟨sp1, hsp1_le, ?_, ?_⟩
              · rw [hprefix_body]; simp only [htail_f, Bool.false_eq_true, ↓reduceIte, pure, Except.pure]
              · simp only [specProtectedSpansFrom, hlt_n, hp, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
                rw [← hiend_eq, hsp1_spec]; dsimp only
                simp only [htail, ↓reduceIte]
        rcases hbody_step with ⟨⟨sp_f, hbody⟩, hfalse⟩ | ⟨sp1, hsp1_le, hbody, hspec_eq⟩
        · refine ⟨some false, sp_f, i_end, ?_, by simp [hfalse], fun _ => rfl⟩
          unfold verify_protected_spans__loop0
          have hnn : ¬ (((m.toNat : Int) - (i.toNat : Int)) < 0) := by omega
          simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
        · have hdec : verify_protected_spans__loop0_m reading surface m n sp1 i_end <
                      verify_protected_spans__loop0_m reading surface m n surf_pos i := by
            unfold verify_protected_spans__loop0_m verify_protected_spans__loop0_measure; simp only [pure, Except.pure]; omega
          let rem1 : Nat := reading.size - i_end.toNat
          have hrem1_lt : rem1 < rem' + 1 := by omega
          obtain ⟨r, sp', i', hrec, hiff, hsf⟩ := ih rem1 hrem1_lt sp1 i_end rfl hiend_le hsp1_le
          refine ⟨r, sp', i', ?_, ?_, hsf⟩
          · unfold verify_protected_spans__loop0
            have hnn : ¬ (((m.toNat : Int) - (i.toNat : Int)) < 0) := by omega
            have hltm : (((m.toNat : Int) - (i_end.toNat : Int)) < ((m.toNat : Int) - (i.toNat : Int))) := by omega
            simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
              bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, show (0 : Nat) ≠ 2 by decide,
              hdec, hrec, verify_protected_spans__loop0_measure, hltm]
          · rw [hspec_eq, ← specProtectedSpansFrom_fuel_indep reading surface rem1 rem' i_end.toNat sp1.toNat (by omega) (by omega)]
            exact hiff
      · have hpf : isProtectedAscii (reading[i.toNat]!) = false := Bool.eq_false_iff.mpr hp
        have hnp : (decide (reading[i.toNat]'hlt_n < (33 : UInt32)) || decide (reading[i.toNat]'hlt_n > (126 : UInt32))) = true := by
          rw [not_prot_iff, ← hbang, hpf]; rfl
        have hbody : verify_protected_spans__loop0_body reading surface m n surf_pos i = .ok (0, none, surf_pos, i + 1) := by
          unfold verify_protected_spans__loop0_body
          simp only [bind, Except.bind, pure, Except.pure, aget_ok_val reading i.toNat hlt_n,
            hnp, ↓reduceIte, u32_add_ok hi1_add]
        have hdec : verify_protected_spans__loop0_m reading surface m n surf_pos (i + 1) <
                    verify_protected_spans__loop0_m reading surface m n surf_pos i := by
          unfold verify_protected_spans__loop0_m verify_protected_spans__loop0_measure; simp only [pure, Except.pure, hi1_to]; omega
        obtain ⟨r, sp', i', hrec, hiff, hsf⟩ := ih rem' (by omega) surf_pos (i + 1) (by omega) (by omega) hsp
        refine ⟨r, sp', i', ?_, ?_, hsf⟩
        · unfold verify_protected_spans__loop0
          have hnn : ¬ (((m.toNat : Int) - (i.toNat : Int)) < 0) := by omega
          have hltm : (((m.toNat : Int) - ((i + 1).toNat : Int)) < ((m.toNat : Int) - (i.toNat : Int))) := by
            rw [hi1_to]; omega
          simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
            bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, show (0 : Nat) ≠ 2 by decide,
            hdec, hrec, verify_protected_spans__loop0_measure, hltm]
        · simp only [specProtectedSpansFrom, hlt_n, hpf, Bool.not_false, ↓reduceIte]
          rw [hi1_to] at hiff; exact hiff

theorem verify_protected_spans_spec (reading surface : Array UInt32)
    (hrm : reading.size ≤ MAX_READING_RUNES.toNat)
    (hsn : surface.size ≤ MAX_SURFACE_RUNES.toNat) :
    ∃ b, verify_protected_spans reading surface = .ok b ∧
      (b = true ↔ specProtectedSpans reading surface) := by
  have hrm64 : reading.size ≤ 64 := hrm
  have hsn128 : surface.size ≤ 128 := hsn
  have hm_ok := u32_len_ok (n := reading.size) (by omega)
  have hn_ok := u32_len_ok (n := surface.size) (by omega)
  have hm_to : (UInt32.ofNat reading.size).toNat = reading.size := u32_ofNat_toNat (by omega)
  have hn_to : (UInt32.ofNat surface.size).toNat = surface.size := u32_ofNat_toNat (by omega)
  obtain ⟨r, sp', i', hloop0, hiff, hsf⟩ :=
    prot_loop0_spec reading surface (UInt32.ofNat reading.size) (UInt32.ofNat surface.size)
      hm_to hn_to hrm64 hsn128 reading.size 0 0
      (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
      (by have : (0 : UInt32).toNat = 0 := rfl; omega)
  have hz0 : (0 : UInt32).toNat = 0 := rfl
  rw [hz0] at hiff
  unfold verify_protected_spans specProtectedSpans
  cases r with
  | none =>
    refine ⟨true, by simp [hm_ok, hn_ok, hloop0, bind, Except.bind, pure, Except.pure], by simp [hiff.mp rfl]⟩
  | some b =>
    have hbf := hsf (by simp); injection hbf with hbf'; subst hbf'
    have hnf : specProtectedSpansFrom reading surface reading.size 0 0 ≠ true := fun h => by
      have := hiff.mpr h; simp at this
    refine ⟨false, by simp [hm_ok, hn_ok, hloop0, bind, Except.bind, pure, Except.pure], by simp [hnf]⟩

theorem verify_protected_spans_ok (reading surface : Array UInt32)
    (hrm : reading.size ≤ MAX_READING_RUNES.toNat)
    (hsn : surface.size ≤ MAX_SURFACE_RUNES.toNat) :
    verify_protected_spans_no_fault reading surface := by
  obtain ⟨b, hok, _⟩ := verify_protected_spans_spec reading surface hrm hsn
  unfold verify_protected_spans_no_fault; rw [hok]; rfl

theorem verify_protected_spans_ok_witness :
    ∃ (reading surface : Array UInt32),
      ∃ (_ : reading.size ≤ MAX_READING_RUNES.toNat),
      ∃ (_ : surface.size ≤ MAX_SURFACE_RUNES.toNat), True :=
  ⟨#[], #[], by decide, by decide, trivial⟩

-- ============================================================================
-- 16. `match_dict_entry`
-- ============================================================================

/-- Independent predicate for one kana position `k` of a dictionary reading entry matching `reading[i + k]`. -/
def specDictCharMatch (reading dict_readings : Array UInt32) (entry : Dict_Entry) (i k : Nat) : Prop :=
  let cur := i + k
  let rlen := entry.read_len.toNat
  let rr := reading[cur]!
  let dr := dict_readings[entry.read_off.toNat + k]!
  let allow_rendaku := (entry.flags &&& (1 : UInt8)) ≠ (0 : UInt8)
  let allow_sokuon := (entry.flags &&& (2 : UInt8)) ≠ (0 : UInt8)
  specToHiraNat rr.toNat = dr.toNat ∨
  (k = 0 ∧ allow_rendaku ∧ cur > 0 ∧ 0x3041 ≤ dr.toNat ∧ dr.toNat ≤ 0x3096 ∧
   specRendakuUnvoice rr = dr.toNat) ∨
  (k + 1 = rlen ∧ k > 0 ∧ allow_sokuon ∧
   (specHiraEnc dr = 15 ∨ specHiraEnc dr = 13 ∨ specHiraEnc dr = 36 ∨ specHiraEnc dr = 33) ∧
   specHiraEnc rr = 35 ∧ cur + 1 < reading.size ∧ specVoiceless (reading[cur + 1]!) = true)

/-- Independent relational specification of `match_dict_entry`. -/
def specDictEntry (reading dict_readings : Array UInt32) (entry : Dict_Entry) (i end_i : Nat) : Prop :=
  let rlen := entry.read_len.toNat
  1 ≤ rlen ∧ i + rlen ≤ reading.size ∧ reading.size ≤ 64 ∧
  entry.read_off.toNat + rlen ≤ dict_readings.size ∧
  end_i = i + rlen ∧
  ∀ k, k < rlen → specDictCharMatch reading dict_readings entry i k

private theorem specDictEntry_dom {reading dr : Array UInt32} {e : Dict_Entry} {i j : Nat}
    (h : specDictEntry reading dr e i j) : i < 64 ∧ j ≤ 64 := by
  unfold specDictEntry at h; omega

private theorem match_dict_loop1_spec (reading dict_readings : Array UInt32) (entry : Dict_Entry)
    (m rlen : UInt32) (allow_rendaku allow_sokuon : Bool) (i : UInt32)
    (hm : m.toNat = reading.size) (hrm : reading.size ≤ 64)
    (hdr : dict_readings.size ≤ MAX_DICT_READINGS.toNat)
    (hrlen : rlen.toNat = entry.read_len.toNat)
    (hib : i.toNat + rlen.toNat ≤ reading.size)
    (hdb : entry.read_off.toNat + rlen.toNat ≤ dict_readings.size)
    (har : allow_rendaku = decide ((entry.flags &&& (1 : UInt8)) ≠ (0 : UInt8)))
    (has : allow_sokuon = decide ((entry.flags &&& (2 : UInt8)) ≠ (0 : UInt8)))
    (rem : Nat) (k : UInt32) (hrem : rlen.toNat - k.toNat = rem) (hkle : k.toNat ≤ rlen.toNat) :
    ∃ ok' k', match_dict_entry__loop1 reading dict_readings entry m rlen allow_rendaku allow_sokuon i true k =
        .ok (none, ok', k') ∧
      (ok' = true ↔ ∀ j, k.toNat ≤ j → j < rlen.toNat → specDictCharMatch reading dict_readings entry i.toNat j) := by
  have hdr65 : dict_readings.size ≤ 65536 := hdr
  induction rem generalizing k with
  | zero =>
    have hge : ¬ (k < rlen) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨true, k, ?_, ?_⟩
    · unfold match_dict_entry__loop1; simp [hge, pure, Except.pure]
    · simp only [true_iff]; intro j h1 h2; omega
  | succ rem ih =>
    have hlt_u : k < rlen := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : match_dict_entry__loop1_measure reading dict_readings entry m rlen allow_rendaku allow_sokuon i true k =
        .ok ((rlen.toNat : Int) - (k.toNat : Int)) := rfl
    have hadd_ik : i.toNat + k.toNat < 4294967296 := by omega
    have hadd_ik_to : (i + k).toNat = i.toNat + k.toNat := u32_add_toNat hadd_ik
    have hlt_r : i.toNat + k.toNat < reading.size := by omega
    have hadd_dk : entry.read_off.toNat + k.toNat < 4294967296 := by omega
    have hadd_dk_to : (entry.read_off + k).toNat = entry.read_off.toNat + k.toNat := u32_add_toNat hadd_dk
    have hlt_d : entry.read_off.toNat + k.toNat < dict_readings.size := by omega
    have hbr : reading[i.toNat + k.toNat]! = reading[i.toNat + k.toNat]'hlt_r := by simp [hlt_r]
    have hbd : dict_readings[entry.read_off.toNat + k.toNat]! = dict_readings[entry.read_off.toNat + k.toNat]'hlt_d := by simp [hlt_d]
    let rr : UInt32 := reading[i.toNat + k.toNat]'hlt_r
    let dr : UInt32 := dict_readings[entry.read_off.toNat + k.toNat]'hlt_d
    have hnorm : ∃ rr_norm : UInt32,
        (if (decide (rr ≥ (12449 : UInt32)) && decide (rr ≤ (12534 : UInt32))) = true then
          raven_sub_u32 rr (96 : UInt32) else pure rr) = .ok rr_norm ∧
        rr_norm.toNat = specToHiraNat rr.toNat := by
      by_cases hk : 0x30A1 ≤ rr.toNat ∧ rr.toNat ≤ 0x30F6
      · have ha : (12449 : UInt32) ≤ rr := UInt32.le_iff_toNat_le.mpr hk.1
        have hb : rr ≤ (12534 : UInt32) := UInt32.le_iff_toNat_le.mpr hk.2
        have hsub : (96 : UInt32).toNat ≤ rr.toNat := by have : (96 : UInt32).toNat = 96 := rfl; omega
        refine ⟨rr - (96 : UInt32), by simp [ha, hb, u32_sub_ok hsub], ?_⟩
        unfold specToHiraNat; simp only [hk, and_self, ↓reduceIte, u32_sub_toNat hsub]; rfl
      · have hnk : (decide (rr ≥ (12449 : UInt32)) && decide (rr ≤ (12534 : UInt32))) = false := by
          apply Bool.eq_false_iff.mpr; intro ht; have hp := Bool.and_eq_true_iff.mp ht
          exact hk ⟨UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.1), UInt32.le_iff_toNat_le.mp (of_decide_eq_true hp.2)⟩
        refine ⟨rr, by simp [hnk, pure, Except.pure], ?_⟩
        unfold specToHiraNat; simp [hk]
    obtain ⟨rr_norm, hnorm_eq, hnorm_to⟩ := hnorm
    have hk1_add : k.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hk1_to : (k + (1 : UInt32)).toNat = k.toNat + 1 := by rw [u32_add_toNat hk1_add]; rfl
    -- Evaluate single-char match check inside loop1_body
    have hchar_step : ∃ (ok_c : Bool),
        (match_dict_entry__loop1_body reading dict_readings entry m rlen allow_rendaku allow_sokuon i true k =
          if ok_c then .ok (0, none, true, k + 1) else .ok (1, none, false, k)) ∧
        (ok_c = true ↔ specDictCharMatch reading dict_readings entry i.toNat k.toNat) := by
      have hbody_norm :
          match_dict_entry__loop1_body reading dict_readings entry m rlen allow_rendaku allow_sokuon i true k =
          (do
            if decide (rr_norm ≠ dr) then
              let mut ok_alt : Bool := false
              if (((((decide (k = (0 : UInt32)) && allow_rendaku) && decide (i + k > (0 : UInt32))) && decide (dr ≥ (12353 : UInt32))) && decide (dr ≤ (12438 : UInt32)))) then
                let t10 ← (do let x9 ← rendaku_unvoice rr; pure (decide (x9 = dr)))
                if t10 then ok_alt := true
              let t14 ← (do let x13 ← (do let x12 ← (if !ok_alt then (do let x11 ← raven_add_u32 k (1 : UInt32); pure (decide (x11 = rlen))) else pure false)
                                          pure (x12 && decide (k > (0 : UInt32))))
                            pure (x13 && allow_sokuon))
              if t14 then
                let d_enc ← hira_enc_codepoint dr
                if ((((decide (d_enc = (15 : UInt8)) || decide (d_enc = (13 : UInt8))) || decide (d_enc = (36 : UInt8))) || decide (d_enc = (33 : UInt8)))) then
                  let t22 ← (do let x21 ← (do let x17 ← (do let x15 ← hira_enc_codepoint rr; pure (decide (x15 = (35 : UInt8))))
                                              if x17 then (do let x16 ← raven_add_u32 (i + k) (1 : UInt32); pure (decide (x16 < m))) else pure false)
                                if x21 then (do let x20 ← (do let x19 ← (do let x18 ← raven_add_u32 (i + k) (1 : UInt32); pure (x18.toNat : Int)); raven_aget reading x19); is_voiceless_obstruent x20) else pure false)
                  if t22 then ok_alt := true
              if !ok_alt then return (1, none, false, k)
            let t23 ← raven_add_u32 k (1 : UInt32)
            return (0, none, true, t23)) := by
        unfold match_dict_entry__loop1_body
        simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd_ik, hadd_ik_to,
          aget_ok_val reading (i.toNat + k.toNat) hlt_r, u32_add_ok hadd_dk, hadd_dk_to,
          aget_ok_val dict_readings (entry.read_off.toNat + k.toNat) hlt_d]
        simp only [pure, Except.pure] at hnorm_eq
        dsimp only [rr] at hnorm_eq
        by_cases hkat : (decide (reading[i.toNat + k.toNat]'hlt_r ≥ (12449 : UInt32)) && decide (reading[i.toNat + k.toNat]'hlt_r ≤ (12534 : UInt32))) = true
        · simp only [hkat, ↓reduceIte] at hnorm_eq ⊢; rw [hnorm_eq]
        · simp only [hkat, Bool.false_eq_true, ↓reduceIte, Except.ok.injEq] at hnorm_eq ⊢
          subst rr_norm; rfl
      by_cases hdirect : rr_norm = dr
      · have hdir_n : specToHiraNat rr.toNat = dr.toNat := by rw [← hnorm_to, hdirect]
        refine ⟨true, ?_, ?_⟩
        · rw [hbody_norm]; simp [hdirect, u32_add_ok hk1_add, bind, Except.bind, pure, Except.pure]
        · unfold specDictCharMatch; dsimp only; rw [hbr, hbd]; exact iff_of_true rfl (Or.inl hdir_n)
      · have hdir_nn : specToHiraNat rr.toNat ≠ dr.toNat := fun h => hdirect (u32_eq (by rw [hnorm_to, h]))
        -- Evaluate rendaku branch
        have hrend_prop :
            (k.toNat = 0 ∧ (entry.flags &&& (1 : UInt8)) ≠ (0 : UInt8) ∧ i.toNat + k.toNat > 0 ∧
             0x3041 ≤ dr.toNat ∧ dr.toNat ≤ 0x3096 ∧ specRendakuUnvoice rr = dr.toNat) ↔
            (((((decide (k = (0 : UInt32)) && allow_rendaku) && decide (i + k > (0 : UInt32))) && decide (dr ≥ (12353 : UInt32))) && decide (dr ≤ (12438 : UInt32))) = true ∧
             UInt32.ofNat (specRendakuUnvoice rr) = dr) := by
          have hk0 : (k = (0 : UInt32)) ↔ k.toNat = 0 := u32_eq_const_iff k 0 (by decide)
          have hik0 : (i + k > (0 : UInt32)) ↔ i.toNat + k.toNat > 0 := by
            have : (0 : UInt32).toNat = 0 := rfl
            exact ⟨fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega, fun h => UInt32.lt_iff_toNat_lt.mpr (by omega)⟩
          have hdr1 : (dr ≥ (12353 : UInt32)) ↔ 0x3041 ≤ dr.toNat := UInt32.le_iff_toNat_le
          have hdr2 : (dr ≤ (12438 : UInt32)) ↔ dr.toNat ≤ 0x3096 := UInt32.le_iff_toNat_le
          have hru := (rendaku_unvoice_spec rr).2
          have hru_eq : (UInt32.ofNat (specRendakuUnvoice rr) = dr) ↔ specRendakuUnvoice rr = dr.toNat :=
            ⟨fun h => by rw [← hru, h], fun h => u32_eq (by rw [hru, h])⟩
          simp [hk0, har, hik0, hdr1, hdr2, hru_eq, and_assoc]
        -- Evaluate sokuonbin branch
        have hsok_prop :
            (k.toNat + 1 = entry.read_len.toNat ∧ k.toNat > 0 ∧ (entry.flags &&& (2 : UInt8)) ≠ (0 : UInt8) ∧
             (specHiraEnc dr = 15 ∨ specHiraEnc dr = 13 ∨ specHiraEnc dr = 36 ∨ specHiraEnc dr = 33) ∧
             specHiraEnc rr = 35 ∧ i.toNat + k.toNat + 1 < reading.size ∧
             specVoiceless (reading[i.toNat + k.toNat + 1]!) = true) ↔
            (((decide (k + (1 : UInt32) = rlen) && decide (k > (0 : UInt32))) && allow_sokuon) = true ∧
             ((((decide (UInt8.ofNat (specHiraEnc dr) = (15 : UInt8)) || decide (UInt8.ofNat (specHiraEnc dr) = (13 : UInt8))) ||
                decide (UInt8.ofNat (specHiraEnc dr) = (36 : UInt8))) || decide (UInt8.ofNat (specHiraEnc dr) = (33 : UInt8))) = true) ∧
             UInt8.ofNat (specHiraEnc rr) = (35 : UInt8) ∧
             (i + k) + (1 : UInt32) < m ∧
             specVoiceless (reading[i.toNat + k.toNat + 1]!) = true) := by
          have hk_end : (k + (1 : UInt32) = rlen) ↔ k.toNat + 1 = entry.read_len.toNat :=
            ⟨fun h => by have := congrArg UInt32.toNat h; omega, fun h => u32_eq (by omega)⟩
          have hk_pos : (k > (0 : UInt32)) ↔ k.toNat > 0 := by
            have : (0 : UInt32).toNat = 0 := rfl
            exact ⟨fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega, fun h => UInt32.lt_iff_toNat_lt.mpr (by omega)⟩
          have hd_enc := (hira_enc_codepoint_spec dr).2
          have hr_enc := (hira_enc_codepoint_spec rr).2
          have h15 : (UInt8.ofNat (specHiraEnc dr) = (15 : UInt8)) ↔ specHiraEnc dr = 15 := ⟨fun h => by rw [← hd_enc, h]; rfl, fun h => u8_eq (by rw [hd_enc, h]; rfl)⟩
          have h13 : (UInt8.ofNat (specHiraEnc dr) = (13 : UInt8)) ↔ specHiraEnc dr = 13 := ⟨fun h => by rw [← hd_enc, h]; rfl, fun h => u8_eq (by rw [hd_enc, h]; rfl)⟩
          have h36 : (UInt8.ofNat (specHiraEnc dr) = (36 : UInt8)) ↔ specHiraEnc dr = 36 := ⟨fun h => by rw [← hd_enc, h]; rfl, fun h => u8_eq (by rw [hd_enc, h]; rfl)⟩
          have h33 : (UInt8.ofNat (specHiraEnc dr) = (33 : UInt8)) ↔ specHiraEnc dr = 33 := ⟨fun h => by rw [← hd_enc, h]; rfl, fun h => u8_eq (by rw [hd_enc, h]; rfl)⟩
          have h35 : (UInt8.ofNat (specHiraEnc rr) = (35 : UInt8)) ↔ specHiraEnc rr = 35 := ⟨fun h => by rw [← hr_enc, h]; rfl, fun h => u8_eq (by rw [hr_enc, h]; rfl)⟩
          have hcur1_add : (i + k).toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
          have hcur1_to : ((i + k) + (1 : UInt32)).toNat = i.toNat + k.toNat + 1 := by rw [u32_add_toNat hcur1_add, hadd_ik_to]; rfl
          have hcur1_lt : ((i + k) + (1 : UInt32) < m) ↔ i.toNat + k.toNat + 1 < reading.size :=
            ⟨fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega, fun h => UInt32.lt_iff_toNat_lt.mpr (by omega)⟩
          simp [Bool.or_eq_true, hk_end, hk_pos, has, h15, h13, h36, h33, h35, hcur1_lt, and_assoc, or_assoc]
        by_cases hrend : k.toNat = 0 ∧ (entry.flags &&& (1 : UInt8)) ≠ (0 : UInt8) ∧ i.toNat + k.toNat > 0 ∧
                         0x3041 ≤ dr.toNat ∧ dr.toNat ≤ 0x3096 ∧ specRendakuUnvoice rr = dr.toNat
        · have ⟨hr_cond, hr_eq⟩ := hrend_prop.mp hrend
          refine ⟨true, ?_, ?_⟩
          · rw [hbody_norm]
            simp only [hdirect, ne_eq, not_false_eq_true, decide_true, ↓reduceIte, hr_cond,
              bind, Except.bind, (rendaku_unvoice_spec rr).1, hr_eq, Bool.not_true, Bool.false_eq_true,
              Bool.false_and, pure, Except.pure, u32_add_ok hk1_add]
          · unfold specDictCharMatch; dsimp only; rw [hbr, hbd]; exact iff_of_true rfl (Or.inr (Or.inl hrend))
        · have hrend_body :
              (if (((((decide (k = (0 : UInt32)) && allow_rendaku) && decide (i + k > (0 : UInt32))) && decide (dr ≥ (12353 : UInt32))) && decide (dr ≤ (12438 : UInt32)))) = true then
                (do let x9 ← rendaku_unvoice rr; pure (decide (x9 = dr)))
               else pure false) = .ok false := by
            by_cases hc : (((((decide (k = (0 : UInt32)) && allow_rendaku) && decide (i + k > (0 : UInt32))) && decide (dr ≥ (12353 : UInt32))) && decide (dr ≤ (12438 : UInt32)))) = true
            · have hne : UInt32.ofNat (specRendakuUnvoice rr) ≠ dr := fun h => hrend (hrend_prop.mpr ⟨hc, h⟩)
              simp [hc, (rendaku_unvoice_spec rr).1, hne, bind, Except.bind, pure, Except.pure]
            · simp [hc, pure, Except.pure]
          have hcur1_add : (i + k).toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
          have hcur1_to : ((i + k) + (1 : UInt32)).toNat = i.toNat + k.toNat + 1 := by rw [u32_add_toNat hcur1_add, hadd_ik_to]; rfl
          by_cases hsok : k.toNat + 1 = entry.read_len.toNat ∧ k.toNat > 0 ∧ (entry.flags &&& (2 : UInt8)) ≠ (0 : UInt8) ∧
                          (specHiraEnc dr = 15 ∨ specHiraEnc dr = 13 ∨ specHiraEnc dr = 36 ∨ specHiraEnc dr = 33) ∧
                          specHiraEnc rr = 35 ∧ i.toNat + k.toNat + 1 < reading.size ∧
                          specVoiceless (reading[i.toNat + k.toNat + 1]!) = true
          · obtain ⟨hs1, hs2, hs3, hs4, hs5⟩ := hsok_prop.mp hsok
            have hlt_n1 : i.toNat + k.toNat + 1 < reading.size := hsok.2.2.2.2.2.1
            have hb1 : reading[i.toNat + k.toNat + 1]! = reading[i.toNat + k.toNat + 1]'hlt_n1 := by simp [hlt_n1]
            have hvl : specVoiceless (reading[i.toNat + k.toNat + 1]'hlt_n1) = true := by rw [← hb1]; exact hs5
            refine ⟨true, ?_, ?_⟩
            · rw [hbody_norm]
              simp only [hdirect, ne_eq, not_false_eq_true, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure]
              by_cases hc : (((((decide (k = (0 : UInt32)) && allow_rendaku) && decide (i + k > (0 : UInt32))) && decide (dr ≥ (12353 : UInt32))) && decide (dr ≤ (12438 : UInt32)))) = true
              · have hne : UInt32.ofNat (specRendakuUnvoice rr) ≠ dr := fun h => hrend (hrend_prop.mpr ⟨hc, h⟩)
                simp only [hc, ↓reduceIte, (rendaku_unvoice_spec rr).1, hne, decide_false, Bool.false_eq_true,
                  Bool.not_false, u32_add_ok hk1_add, hs1, (hira_enc_codepoint_spec dr).1, hs2,
                  (hira_enc_codepoint_spec rr).1, hs3, u32_add_ok hcur1_add, hs4, decide_true,
                  hcur1_to, aget_ok_val reading (i.toNat + k.toNat + 1) hlt_n1, is_voiceless_obstruent_spec, hvl,
                  Bool.not_true]
              · simp only [hc, Bool.false_eq_true, ↓reduceIte, Bool.not_false, u32_add_ok hk1_add, hs1,
                  (hira_enc_codepoint_spec dr).1, hs2, (hira_enc_codepoint_spec rr).1, hs3,
                  u32_add_ok hcur1_add, hs4, decide_true, hcur1_to,
                  aget_ok_val reading (i.toNat + k.toNat + 1) hlt_n1, is_voiceless_obstruent_spec, hvl,
                  Bool.not_true]
            · unfold specDictCharMatch; dsimp only; rw [hbr, hbd]; exact iff_of_true rfl (Or.inr (Or.inr hsok))
          · -- Neither direct, rendaku, nor sokuonbin matched -> ok_alt remains false
            have hsok_eval :
                (if ((decide (k + (1 : UInt32) = rlen) && decide (k > (0 : UInt32))) && allow_sokuon) = true then
                  (do
                    let d_enc ← hira_enc_codepoint dr
                    if ((((decide (d_enc = (15 : UInt8)) || decide (d_enc = (13 : UInt8))) || decide (d_enc = (36 : UInt8))) || decide (d_enc = (33 : UInt8)))) then
                      let x21 ← (do let x17 ← (do let x15 ← hira_enc_codepoint rr; pure (decide (x15 = (35 : UInt8))))
                                    if x17 then (do let x16 ← raven_add_u32 (i + k) (1 : UInt32); pure (decide (x16 < m))) else pure false)
                      if x21 then (do let x18 ← raven_add_u32 (i + k) (1 : UInt32); let x20 ← raven_aget reading (x18.toNat : Int); is_voiceless_obstruent x20) else pure false
                    else pure false)
                 else pure false) = .ok false := by
              by_cases hs1 : ((decide (k + (1 : UInt32) = rlen) && decide (k > (0 : UInt32))) && allow_sokuon) = true
              · simp only [hs1, ↓reduceIte, bind, Except.bind, (hira_enc_codepoint_spec dr).1]
                by_cases hs2 : ((((decide (UInt8.ofNat (specHiraEnc dr) = (15 : UInt8)) || decide (UInt8.ofNat (specHiraEnc dr) = (13 : UInt8))) ||
                                  decide (UInt8.ofNat (specHiraEnc dr) = (36 : UInt8))) || decide (UInt8.ofNat (specHiraEnc dr) = (33 : UInt8)))) = true
                · simp only [hs2, ↓reduceIte, (hira_enc_codepoint_spec rr).1]
                  by_cases hs3 : UInt8.ofNat (specHiraEnc rr) = (35 : UInt8)
                  · simp only [hs3, decide_true, u32_add_ok hcur1_add]
                    by_cases hs4 : (i + k) + (1 : UInt32) < m
                    · have hlt_n1 : i.toNat + k.toNat + 1 < reading.size := by have := UInt32.lt_iff_toNat_lt.mp hs4; omega
                      have hb1 : reading[i.toNat + k.toNat + 1]! = reading[i.toNat + k.toNat + 1]'hlt_n1 := by simp [hlt_n1]
                      have hvlf : specVoiceless (reading[i.toNat + k.toNat + 1]'hlt_n1) = false := by
                        apply Bool.eq_false_iff.mpr; intro ht
                        exact hsok (hsok_prop.mpr ⟨hs1, hs2, hs3, hs4, by rw [hb1]; exact ht⟩)
                      simp only [hs4, decide_true, ↓reduceIte, hcur1_to, aget_ok_val reading (i.toNat + k.toNat + 1) hlt_n1,
                        is_voiceless_obstruent_spec, hvlf, pure, Except.pure]
                    · simp [hs4, pure, Except.pure]
                  · simp [hs3, pure, Except.pure]
                · simp [hs2, pure, Except.pure]
              · simp [hs1, pure, Except.pure]
            refine ⟨false, ?_, ?_⟩
            · rw [hbody_norm]
              simp only [hdirect, ne_eq, not_false_eq_true, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure]
              by_cases hc : (((((decide (k = (0 : UInt32)) && allow_rendaku) && decide (i + k > (0 : UInt32))) && decide (dr ≥ (12353 : UInt32))) && decide (dr ≤ (12438 : UInt32)))) = true
              · have hne : UInt32.ofNat (specRendakuUnvoice rr) ≠ dr := fun h => hrend (hrend_prop.mpr ⟨hc, h⟩)
                simp only [hc, ↓reduceIte, (rendaku_unvoice_spec rr).1, hne, decide_false, Bool.false_eq_true,
                  Bool.not_false, u32_add_ok hk1_add]
                by_cases hs1 : ((decide (k + (1 : UInt32) = rlen) && decide (k > (0 : UInt32))) && allow_sokuon) = true
                · simp only [hs1, ↓reduceIte, (hira_enc_codepoint_spec dr).1]
                  by_cases hs2 : ((((decide (UInt8.ofNat (specHiraEnc dr) = (15 : UInt8)) || decide (UInt8.ofNat (specHiraEnc dr) = (13 : UInt8))) ||
                                    decide (UInt8.ofNat (specHiraEnc dr) = (36 : UInt8))) || decide (UInt8.ofNat (specHiraEnc dr) = (33 : UInt8)))) = true
                  · simp only [hs2, ↓reduceIte, (hira_enc_codepoint_spec rr).1]
                    by_cases hs3 : UInt8.ofNat (specHiraEnc rr) = (35 : UInt8)
                    · simp only [hs3, decide_true, ↓reduceIte, u32_add_ok hcur1_add]
                      by_cases hs4 : (i + k) + (1 : UInt32) < m
                      · have hlt_n1 : i.toNat + k.toNat + 1 < reading.size := by have := UInt32.lt_iff_toNat_lt.mp hs4; omega
                        have hb1 : reading[i.toNat + k.toNat + 1]! = reading[i.toNat + k.toNat + 1]'hlt_n1 := by simp [hlt_n1]
                        have hvlf : specVoiceless (reading[i.toNat + k.toNat + 1]'hlt_n1) = false := by
                          apply Bool.eq_false_iff.mpr; intro ht
                          exact hsok (hsok_prop.mpr ⟨hs1, hs2, hs3, hs4, by rw [hb1]; exact ht⟩)
                        simp only [hs4, decide_true, ↓reduceIte, hcur1_to, aget_ok_val reading (i.toNat + k.toNat + 1) hlt_n1,
                          is_voiceless_obstruent_spec, hvlf, Bool.false_eq_true]
                      · simp [hs4]
                    · simp [hs3]
                  · simp [hs2]
                · simp [hs1]
              · simp only [hc, Bool.false_eq_true, ↓reduceIte, Bool.not_false, u32_add_ok hk1_add]
                by_cases hs1 : ((decide (k + (1 : UInt32) = rlen) && decide (k > (0 : UInt32))) && allow_sokuon) = true
                · simp only [hs1, ↓reduceIte, (hira_enc_codepoint_spec dr).1]
                  by_cases hs2 : ((((decide (UInt8.ofNat (specHiraEnc dr) = (15 : UInt8)) || decide (UInt8.ofNat (specHiraEnc dr) = (13 : UInt8))) ||
                                    decide (UInt8.ofNat (specHiraEnc dr) = (36 : UInt8))) || decide (UInt8.ofNat (specHiraEnc dr) = (33 : UInt8)))) = true
                  · simp only [hs2, ↓reduceIte, (hira_enc_codepoint_spec rr).1]
                    by_cases hs3 : UInt8.ofNat (specHiraEnc rr) = (35 : UInt8)
                    · simp only [hs3, decide_true, ↓reduceIte, u32_add_ok hcur1_add]
                      by_cases hs4 : (i + k) + (1 : UInt32) < m
                      · have hlt_n1 : i.toNat + k.toNat + 1 < reading.size := by have := UInt32.lt_iff_toNat_lt.mp hs4; omega
                        have hb1 : reading[i.toNat + k.toNat + 1]! = reading[i.toNat + k.toNat + 1]'hlt_n1 := by simp [hlt_n1]
                        have hvlf : specVoiceless (reading[i.toNat + k.toNat + 1]'hlt_n1) = false := by
                          apply Bool.eq_false_iff.mpr; intro ht
                          exact hsok (hsok_prop.mpr ⟨hs1, hs2, hs3, hs4, by rw [hb1]; exact ht⟩)
                        simp only [hs4, decide_true, ↓reduceIte, hcur1_to, aget_ok_val reading (i.toNat + k.toNat + 1) hlt_n1,
                          is_voiceless_obstruent_spec, hvlf, Bool.false_eq_true]
                      · simp [hs4]
                    · simp [hs3]
                  · simp [hs2]
                · simp [hs1]
            · unfold specDictCharMatch; dsimp only; rw [hbr, hbd]
              exact iff_of_false Bool.false_ne_true (fun h => by rcases h with h1 | h2 | h3; exact hdir_nn h1; exact hrend h2; exact hsok h3)
    obtain ⟨ok_c, hbody_eq, hokc_iff⟩ := hchar_step
    cases ok_c with
    | true =>
      simp only [↓reduceIte] at hbody_eq
      have hmatch := hokc_iff.mp rfl
      have hdec : match_dict_entry__loop1_m reading dict_readings entry m rlen allow_rendaku allow_sokuon i true (k + 1) <
                  match_dict_entry__loop1_m reading dict_readings entry m rlen allow_rendaku allow_sokuon i true k := by
        unfold match_dict_entry__loop1_m match_dict_entry__loop1_measure; simp only [pure, Except.pure, hk1_to]; omega
      obtain ⟨ok', k', hrec, hiff⟩ := ih (k + 1) (by omega) (by omega)
      refine ⟨ok', k', ?_, ?_⟩
      · unfold match_dict_entry__loop1
        have hnn : ¬ (((rlen.toNat : Int) - (k.toNat : Int)) < 0) := by omega
        have hltm : (((rlen.toNat : Int) - ((k + 1).toNat : Int)) < ((rlen.toNat : Int) - (k.toNat : Int))) := by
          rw [hk1_to]; omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
          bind, Except.bind, pure, Except.pure, hnn, hbody_eq, beq_iff_eq, Nat.zero_ne_one,
          hdec, hrec, match_dict_entry__loop1_measure, hltm]
      · rw [hiff, hk1_to]
        constructor
        · intro hall j h1 h2; by_cases hjk : j = k.toNat; subst hjk; exact hmatch; exact hall j (by omega) h2
        · intro hall j h1 h2; exact hall j (by omega) h2
    | false =>
      simp only [Bool.false_eq_true, ↓reduceIte] at hbody_eq
      have hnm : ¬ specDictCharMatch reading dict_readings entry i.toNat k.toNat :=
        fun h => Bool.false_ne_true (hokc_iff.mpr h)
      refine ⟨false, k, ?_, ?_⟩
      · unfold match_dict_entry__loop1
        have hnn : ¬ (((rlen.toNat : Int) - (k.toNat : Int)) < 0) := by omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody_eq, beq_self_eq_true]
      · constructor
        · intro h; exact absurd h Bool.false_ne_true
        · intro hall; exact absurd (hall k.toNat (Nat.le_refl _) (by omega)) hnm

private theorem match_dict_loop0_spec (mask : Mask) (reading dict_readings : Array UInt32) (entry : Dict_Entry)
    (m rlen : UInt32) (allow_rendaku allow_sokuon : Bool) (limit : UInt32)
    (hm : m.toNat = reading.size) (hrm : reading.size ≤ 64)
    (hdr : dict_readings.size ≤ MAX_DICT_READINGS.toNat)
    (hrlen : rlen.toNat = entry.read_len.toNat) (hrlen1 : 1 ≤ rlen.toNat) (hrlenm : rlen.toNat ≤ m.toNat)
    (hdb : entry.read_off.toNat + rlen.toNat ≤ dict_readings.size)
    (har : allow_rendaku = decide ((entry.flags &&& (1 : UInt8)) ≠ (0 : UInt8)))
    (has : allow_sokuon = decide ((entry.flags &&& (2 : UInt8)) ≠ (0 : UInt8)))
    (hlim : limit.toNat = m.toNat - rlen.toNat)
    (rem : Nat) (out : Mask) (i : UInt32)
    (hrem : limit.toNat + 1 - i.toNat = rem) (hile : i.toNat ≤ limit.toNat + 1) :
    ∃ out' i', match_dict_entry__loop0 mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i =
        .ok (none, out', i') ∧
      ∀ end_i, maskHas out' end_i ↔
        maskHas out end_i ∨
        ∃ p, i.toNat ≤ p ∧ p ≤ limit.toNat ∧ maskHas mask p ∧
          specDictEntry reading dict_readings entry p end_i := by
  induction rem generalizing out i with
  | zero =>
    have hgt : ¬ (i ≤ limit) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
    refine ⟨out, i, ?_, ?_⟩
    · unfold match_dict_entry__loop0; simp [hgt, pure, Except.pure]
    · intro end_i; constructor
      · intro h; exact Or.inl h
      · rintro (h | ⟨p, h1, h2, _⟩); exact h; omega
  | succ rem ih =>
    have hle_u : i ≤ limit := UInt32.le_iff_toNat_le.mpr (by omega)
    have hmcur : match_dict_entry__loop0_measure mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i =
        .ok (((limit.toNat : Int) + 1) - (i.toNat : Int)) := rfl
    have hi64 : i.toNat < 64 := by omega
    have hsh_i := shl_u64_one_ok i.toNat hi64
    have hi1 : i.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hi1_to : (i + (1 : UInt32)).toNat = i.toNat + 1 := by rw [u32_add_toNat hi1]; rfl
    have hstep_body : ∃ out1,
        match_dict_entry__loop0_body mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i =
          .ok (0, none, out1, i + 1) ∧
        (∀ end_i, maskHas out1 end_i ↔
          maskHas out end_i ∨ (maskHas mask i.toNat ∧ specDictEntry reading dict_readings entry i.toNat end_i)) := by
      by_cases hbit : maskHas mask i.toNat
      · have hne : (mask.lo &&& UInt64.ofNat (2 ^ i.toNat)) ≠ (0 : UInt64) :=
          (maskHas_lo_and_pow_iff mask i.toNat hi64).mpr hbit
        obtain ⟨ok', k', hloop1, hok_iff⟩ :=
          match_dict_loop1_spec reading dict_readings entry m rlen allow_rendaku allow_sokuon i
            hm hrm hdr hrlen (by omega) hdb har has rlen.toNat 0
            (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
        by_cases hok : ok' = true
        · subst hok
          have hall_k : ∀ k, k < entry.read_len.toNat → specDictCharMatch reading dict_readings entry i.toNat k := by
            intro k hk; exact hok_iff.mp rfl k (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by omega)
          have hend_add : i.toNat + rlen.toNat < 4294967296 := by omega
          have hend_to : (i + rlen).toNat = i.toNat + rlen.toNat := u32_add_toNat hend_add
          by_cases he64 : i.toNat + rlen.toNat < 64
          · have he_u : i + rlen < (64 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (64 : UInt32).toNat = 64 := rfl; omega)
            have hsh_e := shl_u64_one_ok (i.toNat + rlen.toNat) he64
            refine ⟨{ out with lo := out.lo ||| UInt64.ofNat (2 ^ (i.toNat + rlen.toNat)) }, ?_, ?_⟩
            · unfold match_dict_entry__loop0_body
              simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
                decide_true, ↓reduceIte, hloop1, u32_add_ok hend_add, he_u, hend_to, hsh_e.1, u32_add_ok hi1]
            · intro end_i; rw [maskHas_set_lo out (i.toNat + rlen.toNat) he64 end_i]
              constructor
              · rintro (h | rfl)
                · exact Or.inl h
                · exact Or.inr ⟨hbit, by omega, by omega, hrm, by omega, by omega, hall_k⟩
              · rintro (h | ⟨_, hsp⟩)
                · exact Or.inl h
                · exact Or.inr (by rw [hsp.2.2.2.2.1, hrlen])
          · have heq64 : i.toNat + rlen.toNat = 64 := by omega
            have hne_u : ¬ (i + rlen < (64 : UInt32)) := fun h => by
              have := UInt32.lt_iff_toNat_lt.mp h; have : (64 : UInt32).toNat = 64 := rfl; omega
            have heq_u : i + rlen = (64 : UInt32) := u32_eq (by rw [hend_to, heq64]; rfl)
            refine ⟨{ out with hi := true }, ?_, ?_⟩
            · unfold match_dict_entry__loop0_body
              simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
                decide_true, ↓reduceIte, hloop1, u32_add_ok hend_add, hne_u, decide_false,
                Bool.false_eq_true]
              simp only [heq_u, decide_true, ↓reduceIte, u32_add_ok hi1]
            · intro end_i; rw [maskHas_set_hi out end_i]
              constructor
              · rintro (h | rfl)
                · exact Or.inl h
                · exact Or.inr ⟨hbit, by omega, by omega, hrm, by omega, by omega, hall_k⟩
              · rintro (h | ⟨_, hsp⟩)
                · exact Or.inl h
                · exact Or.inr (by rw [hsp.2.2.2.2.1, ← hrlen, heq64])
        · have hokf : ok' = false := Bool.eq_false_iff.mpr hok
          subst hokf
          refine ⟨out, ?_, ?_⟩
          · unfold match_dict_entry__loop0_body
            simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
              decide_true, ↓reduceIte, hloop1, Bool.false_eq_true, u32_add_ok hi1]
          · intro end_i; constructor
            · intro h; exact Or.inl h
            · rintro (h | ⟨_, hsp⟩)
              · exact h
              · exact absurd (hok_iff.mpr (fun j _ hj2 => hsp.2.2.2.2.2 j (by omega))) Bool.false_ne_true
      · have heq0 : (mask.lo &&& UInt64.ofNat (2 ^ i.toNat)) = (0 : UInt64) := by
          by_cases hne : (mask.lo &&& UInt64.ofNat (2 ^ i.toNat)) ≠ (0 : UInt64)
          · exact False.elim (hbit ((maskHas_lo_and_pow_iff mask i.toNat hi64).mp hne))
          · exact Classical.byContradiction hne
        refine ⟨out, ?_, ?_⟩
        · unfold match_dict_entry__loop0_body
          simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, heq0, ne_eq, not_true_eq_false,
            decide_false, Bool.false_eq_true, ↓reduceIte, u32_add_ok hi1]
        · intro end_i; constructor
          · intro h; exact Or.inl h
          · rintro (h | ⟨hm, _⟩); exact h; exact False.elim (hbit hm)
    obtain ⟨out1, hbody, hout1_iff⟩ := hstep_body
    have hdec : match_dict_entry__loop0_m mask reading dict_readings entry out1 m rlen allow_rendaku allow_sokuon limit (i + 1) <
                match_dict_entry__loop0_m mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i := by
      unfold match_dict_entry__loop0_m match_dict_entry__loop0_measure; simp only [pure, Except.pure, hi1_to]; omega
    obtain ⟨out', i', hrec, hrec_iff⟩ := ih out1 (i + 1) (by omega) (by omega)
    refine ⟨out', i', ?_, ?_⟩
    · unfold match_dict_entry__loop0
      have hnn : ¬ ((((limit.toNat : Int) + 1) - (i.toNat : Int)) < 0) := by omega
      have hltm : ((((limit.toNat : Int) + 1) - ((i + 1).toNat : Int)) < (((limit.toNat : Int) + 1) - (i.toNat : Int))) := by
        rw [hi1_to]; omega
      simp only [hle_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
        bind, Except.bind, pure, Except.pure, hnn, hbody, hdec, hrec, match_dict_entry__loop0_measure, hltm]
    · intro end_i
      rw [hrec_iff end_i, hout1_iff end_i]
      constructor
      · rintro ((h | ⟨hm, hsp⟩) | ⟨p, hp1, hp2, hm, hsp⟩)
        · exact Or.inl h
        · exact Or.inr ⟨i.toNat, Nat.le_refl _, by omega, hm, hsp⟩
        · exact Or.inr ⟨p, by omega, hp2, hm, hsp⟩
      · rintro (h | ⟨p, hp1, hp2, hm, hsp⟩)
        · exact Or.inl (Or.inl h)
        · by_cases hpi : p = i.toNat
          · subst hpi; exact Or.inl (Or.inr ⟨hm, hsp⟩)
          · exact Or.inr ⟨p, by omega, hp2, hm, hsp⟩

theorem match_dict_entry_spec (mask : Mask) (reading dict_readings : Array UInt32) (entry : Dict_Entry)
    (hrm : reading.size ≤ MAX_READING_RUNES.toNat)
    (hdr : dict_readings.size ≤ MAX_DICT_READINGS.toNat) :
    ∃ out, match_dict_entry mask reading dict_readings entry = .ok out ∧
      MaskStep mask out (specDictEntry reading dict_readings entry) := by
  have hrm64 : reading.size ≤ 64 := hrm
  have hdr65 : dict_readings.size ≤ 65536 := hdr
  unfold match_dict_entry
  by_cases h0 : mask.lo = (0 : UInt64)
  · refine ⟨{ lo := 0, hi := false }, by simp [h0, pure, Except.pure],
      maskStep_of_lo_zero mask _ h0 (fun i j h => (specDictEntry_dom h).1)⟩
  · simp only [h0, decide_false, Bool.false_eq_true, ↓reduceIte]
    have hm_ok := u32_len_ok (n := reading.size) (by omega)
    have hd_ok := u32_len_ok (n := dict_readings.size) (by omega)
    generalize hm_def : UInt32.ofNat reading.size = m
    generalize hd_def : UInt32.ofNat dict_readings.size = d_total
    have hm_ok' : raven_len_u32 reading.size = .ok m := by rw [← hm_def]; exact hm_ok
    have hd_ok' : raven_len_u32 dict_readings.size = .ok d_total := by rw [← hd_def]; exact hd_ok
    generalize hrlen_def : raven_ofint_u32 (entry.read_len.toNat : Int) = rlen
    have hm_to : m.toNat = reading.size := by rw [← hm_def]; exact u32_ofNat_toNat (by omega)
    have hd_to : d_total.toNat = dict_readings.size := by rw [← hd_def]; exact u32_ofNat_toNat (by omega)
    have hrlen_to : rlen.toNat = entry.read_len.toNat := by rw [← hrlen_def]; exact ofint_u32_nat _ (by have := entry.read_len.toNat_lt; omega)
    have hm_le64 : ¬ (m > (64 : UInt32)) := fun h => by
      have := UInt32.lt_iff_toNat_lt.mp h; have : (64 : UInt32).toNat = 64 := rfl; omega
    by_cases hbad1 : entry.read_len.toNat = 0 ∨ entry.read_len.toNat > reading.size
    · have hg1 : ((decide (m > (64 : UInt32)) || decide (rlen = (0 : UInt32))) || decide (rlen > m)) = true := by
        rcases hbad1 with a | a
        · have : rlen = (0 : UInt32) := u32_eq (by rw [hrlen_to, a]; rfl); simp [this]
        · have : rlen > m := UInt32.lt_iff_toNat_lt.mpr (by omega); simp [this]
      refine ⟨{ lo := 0, hi := false }, by simp only [bind, Except.bind, pure, Except.pure, hm_ok', hd_ok', hg1, ↓reduceIte], ?_⟩
      intro end_i; constructor
      · intro h; exact False.elim (maskHas_empty end_i h)
      · rintro ⟨i, _, hsp⟩; unfold specDictEntry at hsp; omega
    · have hg1 : ((decide (m > (64 : UInt32)) || decide (rlen = (0 : UInt32))) || decide (rlen > m)) = false := by
        apply Bool.eq_false_iff.mpr; intro ht
        simp only [Bool.or_eq_true, decide_eq_true_eq] at ht
        rcases ht with (a | a) | a
        · exact hm_le64 a
        · exact hbad1 (Or.inl (by rw [← hrlen_to, a]; rfl))
        · exact hbad1 (Or.inr (by have := UInt32.lt_iff_toNat_lt.mp a; omega))
      by_cases hbad2 : entry.read_off.toNat + entry.read_len.toNat > dict_readings.size
      · have ht2 :
            (if decide (entry.read_off > d_total) = true then (pure true : Except RavenFault Bool)
             else (do let x1 ← raven_sub_u32 d_total entry.read_off; pure (decide (rlen > x1)))) = .ok true := by
          by_cases hgt : entry.read_off.toNat > dict_readings.size
          · have hgt_u : entry.read_off > d_total := UInt32.lt_iff_toNat_lt.mpr (by omega)
            simp [hgt_u, pure, Except.pure]
          · have hng : ¬ (entry.read_off > d_total) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
            have hsub : entry.read_off.toNat ≤ d_total.toNat := by omega
            have hsub_to : (d_total - entry.read_off).toNat = dict_readings.size - entry.read_off.toNat := by
              rw [u32_sub_toNat hsub, hd_to]
            have hrgt : rlen > d_total - entry.read_off := UInt32.lt_iff_toNat_lt.mpr (by omega)
            simp [hng, u32_sub_ok hsub, hrgt, bind, Except.bind, pure, Except.pure]
        refine ⟨{ lo := 0, hi := false }, ?_, ?_⟩
        · simp only [bind, Except.bind, pure, Except.pure] at ht2 ⊢
          simp only [hm_ok', hd_ok', hg1, Bool.false_eq_true, ↓reduceIte]; rw [ht2]; rfl
        · intro end_i; constructor
          · intro h; exact False.elim (maskHas_empty end_i h)
          · rintro ⟨i, _, hsp⟩; unfold specDictEntry at hsp; omega
      · have hdb : entry.read_off.toNat + rlen.toNat ≤ dict_readings.size := by omega
        have ht2 :
            (if decide (entry.read_off > d_total) = true then (pure true : Except RavenFault Bool)
             else (do let x1 ← raven_sub_u32 d_total entry.read_off; pure (decide (rlen > x1)))) = .ok false := by
          have hng : ¬ (entry.read_off > d_total) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
          have hsub : entry.read_off.toNat ≤ d_total.toNat := by omega
          have hsub_to : (d_total - entry.read_off).toNat = dict_readings.size - entry.read_off.toNat := by
            rw [u32_sub_toNat hsub, hd_to]
          have hrng : ¬ (rlen > d_total - entry.read_off) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
          simp [hng, u32_sub_ok hsub, hrng, bind, Except.bind, pure, Except.pure]
        have hsub_lim : rlen.toNat ≤ m.toNat := by omega
        have hlim_to : (m - rlen).toNat = m.toNat - rlen.toNat := u32_sub_toNat hsub_lim
        obtain ⟨out', i', hloop0, hiff⟩ :=
          match_dict_loop0_spec mask reading dict_readings entry m rlen
            (decide ((entry.flags &&& (1 : UInt8)) ≠ (0 : UInt8)))
            (decide ((entry.flags &&& (2 : UInt8)) ≠ (0 : UInt8)))
            (m - rlen) hm_to hrm64 hdr hrlen_to (by omega) hsub_lim hdb rfl rfl hlim_to
            ((m - rlen).toNat + 1) { lo := 0, hi := false } 0
            (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
        refine ⟨out', ?_, ?_⟩
        · simp only [bind, Except.bind, pure, Except.pure] at ht2 ⊢
          simp only [hm_ok', hd_ok', hg1, Bool.false_eq_true, ↓reduceIte]; rw [ht2]
          simp only [Bool.false_eq_true, ↓reduceIte, u32_sub_ok hsub_lim, hloop0]
        · intro end_i; rw [hiff end_i]
          constructor
          · rintro (h | ⟨p, _, _, hm, hsp⟩)
            · exact False.elim (maskHas_empty end_i h)
            · exact ⟨p, hm, hsp⟩
          · rintro ⟨p, hm, hsp⟩
            unfold specDictEntry at hsp
            exact Or.inr ⟨p, by have : (0 : UInt32).toNat = 0 := rfl; omega, by omega, hm, hsp⟩

theorem match_dict_entry_ok (mask : Mask) (reading dict_readings : Array UInt32) (entry : Dict_Entry)
    (hrm : reading.size ≤ MAX_READING_RUNES.toNat)
    (hdr : dict_readings.size ≤ MAX_DICT_READINGS.toNat) :
    match_dict_entry_no_fault mask reading dict_readings entry := by
  obtain ⟨out, hok, _⟩ := match_dict_entry_spec mask reading dict_readings entry hrm hdr
  unfold match_dict_entry_no_fault; rw [hok]; rfl

theorem match_dict_entry_ok_witness :
    ∃ (_ : Mask) (reading dict_readings : Array UInt32) (_ : Dict_Entry),
      ∃ (_ : reading.size ≤ MAX_READING_RUNES.toNat),
      ∃ (_ : dict_readings.size ≤ MAX_DICT_READINGS.toNat), True :=
  ⟨{ lo := 0, hi := false }, #[], #[], ⟨0, 0, 0, 0, 0⟩, by decide, by decide, trivial⟩

-- ============================================================================
-- 17. `verify_reading`: full DP verifier specification and soundness theorem
-- ============================================================================

/-- Codepoint can appear inside a kanji numeral run (digits or 十/百/千/万/億/兆). -/
def isKanjiNumChar (r : UInt32) : Bool :=
  decide (specDigitVal r true ≠ 255 ∨
          r.toNat = 0x5341 ∨ r.toNat = 0x767E ∨ r.toNat = 0x5343 ∨
          r.toNat = 0x4E07 ∨ r.toNat = 0x5104 ∨ r.toNat = 0x5146)

/-- End index of a contiguous kanji numeral run starting at `j` (capped at length 32). -/
def specKanjiRunEnd (surface : Array UInt32) (j : Nat) : Nat → Nat → Nat
  | 0, k_end => k_end
  | fuel + 1, k_end =>
    if k_end < surface.size ∧ k_end - j < 32 then
      if isKanjiNumChar (surface[k_end]!) then specKanjiRunEnd surface j fuel (k_end + 1)
      else k_end
    else k_end

/-- One valid DP transition covering `surface[j..j')` with reading `reading[i..i')`. -/
def ValidPart (reading surface dict_readings : Array UInt32) (dict_entries : Array Dict_Entry)
    (j j' i i' : Nat) : Prop :=
  j < surface.size ∧
  ( -- T1: single rune kana-equivalent
    (j' = j + 1 ∧ i < reading.size ∧ i < 64 ∧ i' = i + 1 ∧
     specKanaEquiv (reading[i]!) (surface[j]!) = true) ∨
    -- T2/T3: dictionary entry (with optional initial rendaku / final sokuonbin)
    (∃ ei, ei < dict_entries.size ∧
      let ent := dict_entries[ei]!
      ent.surf_start.toNat = j ∧ j < ent.surf_end.toNat ∧ ent.surf_end.toNat ≤ surface.size ∧
      j' = ent.surf_end.toNat ∧ specDictEntry reading dict_readings ent i i') ∨
    -- Unit symbols (%, ％, ℃, °, ・)
    (j' = j + 1 ∧
      ((((surface[j]!).toNat = 0x25 ∨ (surface[j]!).toNat = 0xFF05) ∧
        specLit reading LIT_PAASENTO 5 false i i') ∨
       (((surface[j]!).toNat = 0x2103 ∨ (surface[j]!).toNat = 0xB0) ∧
        specLit reading LIT_DO 1 false i i') ∨
       ((surface[j]!).toNat = 0x30FB ∧
        (specLit reading LIT_TEN 2 false i i' ∨ specLit reading LIT_NAKAGURO 4 false i i')))) ∨
    -- T4a: Arabic numeral (integer, special counter, decimal, fraction)
    (specDigitVal (surface[j]!) false ≠ 255 ∧
     ¬ (j > 0 ∧ specDigitVal (surface[j - 1]!) false ≠ 255) ∧
     i < reading.size ∧ i < 64 ∧ !isProtectedAscii (reading[i]!) = true ∧
     let p1 := specParseArabicInt surface j true
     p1.ok = true ∧ j < p1.end_pos.toNat ∧ p1.end_pos.toNat ≤ surface.size ∧
     ( -- plain / comma-grouped integer
       (j' = p1.end_pos.toNat ∧
        specJapaneseInt p1.val.toNat p1.has_val surface j p1.n_digits.toNat false reading i i') ∨
       -- integer + special counter (日, 人, 歳/才)
       (p1.has_val = true ∧ p1.end_pos.toNat < surface.size ∧ j' = p1.end_pos.toNat + 1 ∧
        specSpecialCounter p1.val.toNat (surface[p1.end_pos.toNat]!).toNat reading i i') ∨
       -- decimal: <int> (てん|ぽいんと) <frac-digits>
       (p1.has_val = true ∧ p1.end_pos.toNat + 1 < surface.size ∧
        ((surface[p1.end_pos.toNat]!).toNat = 0x2E ∨ (surface[p1.end_pos.toNat]!).toNat = 0xFF0E ∨
         (surface[p1.end_pos.toNat]!).toNat = 0x30FB) ∧
        specDigitVal (surface[p1.end_pos.toNat + 1]!) false ≠ 255 ∧
        let p2 := specParseArabicInt surface (p1.end_pos.toNat + 1) false
        p2.ok = true ∧ p2.n_digits.toNat > 0 ∧ p2.end_pos.toNat > p1.end_pos.toNat + 1 ∧
        p2.end_pos.toNat ≤ surface.size ∧ j' = p2.end_pos.toNat ∧
        relSeq (specJapaneseInt p1.val.toNat p1.has_val surface j p1.n_digits.toNat false reading)
          (relSeq (relOr (specLit reading LIT_TEN 2 false) (specLit reading LIT_POINTO 4 false))
            (specJapaneseInt 0 false surface (p1.end_pos.toNat + 1) p2.n_digits.toNat false reading)) i i') ∨
       -- fraction: <den> ぶんの <num> (positional only — Round 8 repair) or <num> すらっしゅ <den>
       (p1.end_pos.toNat + 1 < surface.size ∧
        ((surface[p1.end_pos.toNat]!).toNat = 0x2F ∨ (surface[p1.end_pos.toNat]!).toNat = 0xFF0F) ∧
        specDigitVal (surface[p1.end_pos.toNat + 1]!) false ≠ 255 ∧
        let p2 := specParseArabicInt surface (p1.end_pos.toNat + 1) true
        p2.ok = true ∧ p2.end_pos.toNat > p1.end_pos.toNat + 1 ∧ p2.end_pos.toNat ≤ surface.size ∧
        j' = p2.end_pos.toNat ∧
        ((p1.has_val = true ∧ p2.has_val = true ∧
          relSeq (specPositionalInt p2.val.toNat reading)
            (relSeq (specLit reading LIT_BUNNO 3 false)
              (specPositionalInt p1.val.toNat reading)) i i') ∨
         relSeq (specJapaneseInt p1.val.toNat p1.has_val surface j p1.n_digits.toNat false reading)
           (relSeq (specLit reading LIT_SURASSHU 5 false)
             (specJapaneseInt p2.val.toNat p2.has_val surface (p1.end_pos.toNat + 1) p2.n_digits.toNat false reading)) i i')))) ∨
    -- T4b: Kanji numeral (multi-char numeral or kanji numeral + special counter)
    (isKanjiNumChar (surface[j]!) = true ∧
     let max_kl := specKanjiRunEnd surface j (surface.size - j) j - j
     ∃ kl, 1 ≤ kl ∧ kl ≤ max_kl ∧
       let pk := specParseKanjiNumeral surface j kl
       pk.ok = true ∧
       ((kl ≥ 2 ∧ j' = j + kl ∧
         specJapaneseInt pk.val.toNat pk.has_val surface j pk.n_digits.toNat true reading i i') ∨
        (pk.has_val = true ∧ j + kl < surface.size ∧ j' = j + kl + 1 ∧
         specSpecialCounter pk.val.toNat (surface[j + kl]!).toNat reading i i'))))

/-- Inductive decomposition: `surface[0..j)` splits into `ValidPart`s whose readings cover `reading[0..i)`. -/
inductive Decomp (reading surface dict_readings : Array UInt32) (dict_entries : Array Dict_Entry) :
    Nat → Nat → Prop where
  | nil : Decomp reading surface dict_readings dict_entries 0 0
  | cons {j j' i i' : Nat} :
      Decomp reading surface dict_readings dict_entries j i →
      ValidPart reading surface dict_readings dict_entries j j' i i' →
      Decomp reading surface dict_readings dict_entries j' i'

private theorem specKanjiRunEnd_bounds (surface : Array UInt32) (j : Nat) :
    ∀ fuel k_end, j ≤ k_end → k_end ≤ surface.size → k_end - j ≤ 32 →
      k_end ≤ specKanjiRunEnd surface j fuel k_end ∧
      specKanjiRunEnd surface j fuel k_end ≤ surface.size ∧
      specKanjiRunEnd surface j fuel k_end - j ≤ 32 := by
  intro fuel
  induction fuel with
  | zero => intro k_end _ hle h32; exact ⟨Nat.le_refl _, hle, h32⟩
  | succ fuel ih =>
    intro k_end hge hle h32
    unfold specKanjiRunEnd
    by_cases hc : k_end < surface.size ∧ k_end - j < 32
    · simp only [hc, and_self, ↓reduceIte]
      by_cases hk : isKanjiNumChar (surface[k_end]!) = true
      · simp only [hk, ↓reduceIte]
        have ⟨a, b, c⟩ := ih (k_end + 1) (by omega) (by omega) (by omega)
        exact ⟨by omega, b, c⟩
      · simp only [hk]; exact ⟨Nat.le_refl _, hle, h32⟩
    · simp only [hc, ↓reduceIte]; exact ⟨Nat.le_refl _, hle, h32⟩

private theorem validPart_bounds {reading surface dr : Array UInt32} {de : Array Dict_Entry}
    {j j' i i' : Nat} (h : ValidPart reading surface dr de j j' i i') :
    j < j' ∧ j' ≤ surface.size ∧ i < 64 := by
  obtain ⟨hj_lt, hbody⟩ := h
  rcases hbody with h1 | h2 | h3 | h4 | h5
  · exact ⟨by omega, by omega, h1.2.2.1⟩
  · obtain ⟨ei, _, hst, hlt, hle, rfl, hde⟩ := h2
    exact ⟨by omega, hle, (specDictEntry_dom hde).1⟩
  · obtain ⟨rfl, hu⟩ := h3
    rcases hu with ⟨_, hl⟩ | ⟨_, hl⟩ | ⟨_, hl | hl⟩ <;> exact ⟨by omega, by omega, (specLit_dom hl).1⟩
  · obtain ⟨_, _, _, hi64, _, _, hlt, hle, hsub⟩ := h4
    rcases hsub with ⟨rfl, _⟩ | ⟨_, hlt2, rfl, _⟩ | ⟨_, _, _, _, _, _, hgt, hle2, rfl, _⟩ | ⟨_, _, _, _, hgt, hle2, rfl, _⟩
    · exact ⟨hlt, hle, hi64⟩
    · exact ⟨by omega, by omega, hi64⟩
    · exact ⟨by omega, hle2, hi64⟩
    · exact ⟨by omega, hle2, hi64⟩
  · obtain ⟨_, kl, hkl1, hklmax, _, hsub⟩ := h5
    have hre := specKanjiRunEnd_bounds surface j (surface.size - j) j (Nat.le_refl _) (by omega) (by omega)
    rcases hsub with ⟨hkl2, rfl, hjint⟩ | ⟨_, hlt2, rfl, hsc⟩
    · exact ⟨by omega, by omega, specJapaneseInt_dom hjint⟩
    · exact ⟨by omega, by omega, (specSpecialCounter_dom hsc).1⟩

private theorem decomp_zero_iff {reading surface dr : Array UInt32} {de : Array Dict_Entry} {i : Nat} :
    Decomp reading surface dr de 0 i ↔ i = 0 := by
  constructor
  · intro h
    cases h with
    | nil => rfl
    | cons _ hvp => have := (validPart_bounds hvp).1; omega
  · rintro rfl; exact Decomp.nil

private theorem decomp_succ_iff {reading surface dr : Array UInt32} {de : Array Dict_Entry} {k i : Nat}
    (hk : k > 0) :
    Decomp reading surface dr de k i ↔
    ∃ j0 < k, ∃ i0, Decomp reading surface dr de j0 i0 ∧ ValidPart reading surface dr de j0 k i0 i := by
  constructor
  · intro h
    cases h with
    | nil => omega
    | cons hd hvp => exact ⟨_, (validPart_bounds hvp).1, _, hd, hvp⟩
  · rintro ⟨j0, _, i0, hd, hvp⟩; exact Decomp.cons hd hvp

private theorem dp_or_mask_ok (dp : Vector Mask 129) (idx : UInt32) (hidx : idx.toNat < 129) (m : Mask) :
    ∃ dp' : Vector Mask 129,
      (do
        let mut dp := dp
        let t1 := (idx.toNat : Int)
        let _ ← raven_vget dp t1
        let t2 ← (do let x ← raven_vget dp (idx.toNat : Int); pure (x.lo ||| m.lo))
        dp := (← raven_vset dp t1 { (← raven_vget dp t1) with lo := t2 })
        let t3 := (idx.toNat : Int)
        let _ ← raven_vget dp t3
        let t4 ← (do let x ← raven_vget dp (idx.toNat : Int); pure (x.hi || m.hi))
        dp := (← raven_vset dp t3 { (← raven_vget dp t3) with hi := t4 })
        pure dp) = .ok dp' ∧
      ∀ k (hk : k < 129) i, maskHas (dp'[k]'hk) i ↔ maskHas (dp[k]'hk) i ∨ (k = idx.toNat ∧ maskHas m i) := by
  generalize hdp1_def : dp.set idx.toNat { dp[idx.toNat]'hidx with lo := (dp[idx.toNat]'hidx).lo ||| m.lo } hidx = dp1
  have hdp1_at : dp1[idx.toNat]'hidx = { dp[idx.toNat]'hidx with lo := (dp[idx.toNat]'hidx).lo ||| m.lo } := by
    rw [← hdp1_def]; simp
  let dp2 : Vector Mask 129 := dp1.set idx.toNat { dp1[idx.toNat]'hidx with hi := (dp1[idx.toNat]'hidx).hi || m.hi } hidx
  refine ⟨dp2, ?_, ?_⟩
  · simp only [bind, Except.bind, pure, Except.pure, vget_ok_val dp idx.toNat hidx,
      vset_ok_val dp idx.toNat _ hidx, hdp1_def, vget_ok_val dp1 idx.toNat hidx, vset_ok_val dp1 idx.toNat _ hidx]
    rfl
  · intro k hk i
    by_cases hke : k = idx.toNat
    · subst k
      have hget : dp2[idx.toNat]'hk = { lo := (dp[idx.toNat]'hk).lo ||| m.lo, hi := (dp[idx.toNat]'hk).hi || m.hi } := by
        simp [dp2, hdp1_at]
      rw [hget, maskHas_or]; simp
    · have hget1 : dp1[k]'hk = dp[k]'hk := by rw [← hdp1_def]; simp [show idx.toNat ≠ k by omega]
      have hget2 : dp2[k]'hk = dp[k]'hk := by
        have : dp2[k]'hk = dp1[k]'hk := by simp [dp2, show idx.toNat ≠ k by omega]
        rw [this, hget1]
      rw [hget2]; simp only [hke, false_and, or_false]

private theorem dp_or2_mask_ok (dp : Vector Mask 129) (idx : UInt32) (hidx : idx.toNat < 129) (m1 m2 : Mask) :
    ∃ dp' : Vector Mask 129,
      (do
        let mut dp := dp
        let t1 := (idx.toNat : Int)
        let _ ← raven_vget dp t1
        let t2 ← (do let x ← raven_vget dp (idx.toNat : Int); pure ((x.lo ||| m1.lo) ||| m2.lo))
        dp := (← raven_vset dp t1 { (← raven_vget dp t1) with lo := t2 })
        let t3 := (idx.toNat : Int)
        let _ ← raven_vget dp t3
        let t4 ← (do let x ← raven_vget dp (idx.toNat : Int); pure ((x.hi || m1.hi) || m2.hi))
        dp := (← raven_vset dp t3 { (← raven_vget dp t3) with hi := t4 })
        pure dp) = .ok dp' ∧
      ∀ k (hk : k < 129) i, maskHas (dp'[k]'hk) i ↔
        maskHas (dp[k]'hk) i ∨ (k = idx.toNat ∧ (maskHas m1 i ∨ maskHas m2 i)) := by
  generalize hdp1_def : dp.set idx.toNat { dp[idx.toNat]'hidx with lo := ((dp[idx.toNat]'hidx).lo ||| m1.lo) ||| m2.lo } hidx = dp1
  have hdp1_at : dp1[idx.toNat]'hidx = { dp[idx.toNat]'hidx with lo := ((dp[idx.toNat]'hidx).lo ||| m1.lo) ||| m2.lo } := by
    rw [← hdp1_def]; simp
  let dp2 : Vector Mask 129 := dp1.set idx.toNat { dp1[idx.toNat]'hidx with hi := ((dp1[idx.toNat]'hidx).hi || m1.hi) || m2.hi } hidx
  refine ⟨dp2, ?_, ?_⟩
  · simp only [bind, Except.bind, pure, Except.pure, vget_ok_val dp idx.toNat hidx,
      vset_ok_val dp idx.toNat _ hidx, hdp1_def, vget_ok_val dp1 idx.toNat hidx, vset_ok_val dp1 idx.toNat _ hidx]
    rfl
  · intro k hk i
    by_cases hke : k = idx.toNat
    · subst k
      have hget : dp2[idx.toNat]'hk = { lo := ((dp[idx.toNat]'hk).lo ||| m1.lo) ||| m2.lo, hi := ((dp[idx.toNat]'hk).hi || m1.hi) || m2.hi } := by
        simp [dp2, hdp1_at]
      rw [hget]
      have h1 := maskHas_or { lo := (dp[idx.toNat]'hk).lo ||| m1.lo, hi := (dp[idx.toNat]'hk).hi || m1.hi } m2 i
      have h2 := maskHas_or (dp[idx.toNat]'hk) m1 i
      rw [h1, h2]; simp [or_assoc]
    · have hget1 : dp1[k]'hk = dp[k]'hk := by rw [← hdp1_def]; simp [show idx.toNat ≠ k by omega]
      have hget2 : dp2[k]'hk = dp[k]'hk := by
        have : dp2[k]'hk = dp1[k]'hk := by simp [dp2, show idx.toNat ≠ k by omega]
        rw [this, hget1]
      rw [hget2]; simp only [hke, false_and, or_false]

private theorem dp_or_mask_cps (dp : Vector Mask 129) (idx : UInt32) (hidx : idx.toNat < 129) (m : Mask) :
    ∃ dp' : Vector Mask 129,
      (∀ {R : Type} (k : Vector Mask 129 → Except RavenFault R),
        (do
          let mut dp := dp
          let t1 := (idx.toNat : Int)
          let _ ← raven_vget dp t1
          let t2 ← (do let x ← (do let y ← raven_vget dp (idx.toNat : Int); pure y.lo); pure (x ||| m.lo))
          dp := (← raven_vset dp t1 { (← raven_vget dp t1) with lo := t2 })
          let t3 := (idx.toNat : Int)
          let _ ← raven_vget dp t3
          let t4 ← (do let x ← (do let y ← raven_vget dp (idx.toNat : Int); pure y.hi); pure (x || m.hi))
          dp := (← raven_vset dp t3 { (← raven_vget dp t3) with hi := t4 })
          k dp) = k dp') ∧
      ∀ k (hk : k < 129) i, maskHas (dp'[k]'hk) i ↔ maskHas (dp[k]'hk) i ∨ (k = idx.toNat ∧ maskHas m i) := by
  generalize hdp1_def : dp.set idx.toNat { dp[idx.toNat]'hidx with lo := (dp[idx.toNat]'hidx).lo ||| m.lo } hidx = dp1
  have hdp1_at : dp1[idx.toNat]'hidx = { dp[idx.toNat]'hidx with lo := (dp[idx.toNat]'hidx).lo ||| m.lo } := by rw [← hdp1_def]; simp
  let dp2 : Vector Mask 129 := dp1.set idx.toNat { dp1[idx.toNat]'hidx with hi := (dp1[idx.toNat]'hidx).hi || m.hi } hidx
  refine ⟨dp2, fun k => ?_, ?_⟩
  · simp only [bind, Except.bind, pure, Except.pure, vget_ok_val dp idx.toNat hidx,
      vset_ok_val dp idx.toNat _ hidx, hdp1_def, vget_ok_val dp1 idx.toNat hidx, vset_ok_val dp1 idx.toNat _ hidx]
    rfl
  · intro k hk i
    by_cases hke : k = idx.toNat
    · subst k
      have hget : dp2[idx.toNat]'hk = { lo := (dp[idx.toNat]'hk).lo ||| m.lo, hi := (dp[idx.toNat]'hk).hi || m.hi } := by simp [dp2, hdp1_at]
      rw [hget, maskHas_or]; simp
    · have hget1 : dp1[k]'hk = dp[k]'hk := by rw [← hdp1_def]; simp [show idx.toNat ≠ k by omega]
      have hget2 : dp2[k]'hk = dp[k]'hk := by
        have : dp2[k]'hk = dp1[k]'hk := by simp [dp2, show idx.toNat ≠ k by omega]
        rw [this, hget1]
      rw [hget2]; simp only [hke, false_and, or_false]

private theorem dp_or_mask_add1_cps (dp : Vector Mask 129) (base : UInt32) (hidx : base.toNat + 1 < 129) (m : Mask) :
    ∃ dp' : Vector Mask 129,
      (∀ {R : Type} (k : Vector Mask 129 → Except RavenFault R),
        (do
          let mut dp := dp
          let t1 ← (do let x ← raven_add_u32 base (1 : UInt32); pure (x.toNat : Int))
          let _ ← raven_vget dp t1
          let t2 ← (do let x ← (do let y ← (do let z ← (do let w ← raven_add_u32 base (1 : UInt32); pure (w.toNat : Int)); raven_vget dp z); pure y.lo); pure (x ||| m.lo))
          dp := (← raven_vset dp t1 { (← raven_vget dp t1) with lo := t2 })
          let t3 ← (do let x ← raven_add_u32 base (1 : UInt32); pure (x.toNat : Int))
          let _ ← raven_vget dp t3
          let t4 ← (do let x ← (do let y ← (do let z ← (do let w ← raven_add_u32 base (1 : UInt32); pure (w.toNat : Int)); raven_vget dp z); pure y.hi); pure (x || m.hi))
          dp := (← raven_vset dp t3 { (← raven_vget dp t3) with hi := t4 })
          k dp) = k dp') ∧
      ∀ k (hk : k < 129) i, maskHas (dp'[k]'hk) i ↔ maskHas (dp[k]'hk) i ∨ (k = base.toNat + 1 ∧ maskHas m i) := by
  have hadd : base.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
  have hto : (base + (1 : UInt32)).toNat = base.toNat + 1 := by rw [u32_add_toNat hadd]; rfl
  obtain ⟨dp', hcps, hiff⟩ := dp_or_mask_cps dp (base + 1) (by omega) m
  refine ⟨dp', fun k => ?_, fun k hk i => by rw [hiff k hk i, hto]⟩
  simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd]
  have h := hcps k
  simp only [bind, Except.bind, pure, Except.pure] at h
  exact h

private theorem dp_or2_mask_add1_cps (dp : Vector Mask 129) (base : UInt32) (hidx : base.toNat + 1 < 129) (m1 m2 : Mask) :
    ∃ dp' : Vector Mask 129,
      (∀ {R : Type} (k : Vector Mask 129 → Except RavenFault R),
        (do
          let mut dp := dp
          let t1 ← (do let x ← raven_add_u32 base (1 : UInt32); pure (x.toNat : Int))
          let _ ← raven_vget dp t1
          let t2 ← (do let x ← (do let y ← (do let z ← (do let w ← (do let u ← raven_add_u32 base (1 : UInt32); pure (u.toNat : Int)); raven_vget dp w); pure z.lo); pure (y ||| m1.lo)); pure (x ||| m2.lo))
          dp := (← raven_vset dp t1 { (← raven_vget dp t1) with lo := t2 })
          let t3 ← (do let x ← raven_add_u32 base (1 : UInt32); pure (x.toNat : Int))
          let _ ← raven_vget dp t3
          let t4 ← (do let x ← (do let y ← (do let z ← (do let w ← (do let u ← raven_add_u32 base (1 : UInt32); pure (u.toNat : Int)); raven_vget dp w); pure z.hi); pure (y || m1.hi)); pure (x || m2.hi))
          dp := (← raven_vset dp t3 { (← raven_vget dp t3) with hi := t4 })
          k dp) = k dp') ∧
      ∀ k (hk : k < 129) i, maskHas (dp'[k]'hk) i ↔ maskHas (dp[k]'hk) i ∨ (k = base.toNat + 1 ∧ (maskHas m1 i ∨ maskHas m2 i)) := by
  have hadd : base.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
  have hto : (base + (1 : UInt32)).toNat = base.toNat + 1 := by rw [u32_add_toNat hadd]; rfl
  have hb1 : (base + (1 : UInt32)).toNat < 129 := by omega
  generalize hdp1_def : dp.set (base + 1).toNat { dp[(base + 1).toNat]'hb1 with lo := ((dp[(base + 1).toNat]'hb1).lo ||| m1.lo) ||| m2.lo } hb1 = dp1
  have hdp1_at : dp1[(base + 1).toNat]'hb1 = { dp[(base + 1).toNat]'hb1 with lo := ((dp[(base + 1).toNat]'hb1).lo ||| m1.lo) ||| m2.lo } := by rw [← hdp1_def]; simp
  let dp2 : Vector Mask 129 := dp1.set (base + 1).toNat { dp1[(base + 1).toNat]'hb1 with hi := ((dp1[(base + 1).toNat]'hb1).hi || m1.hi) || m2.hi } hb1
  refine ⟨dp2, fun k => ?_, ?_⟩
  · simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hadd, vget_ok_val dp (base + 1).toNat hb1,
      vset_ok_val dp (base + 1).toNat _ hb1, hdp1_def, vget_ok_val dp1 (base + 1).toNat hb1, vset_ok_val dp1 (base + 1).toNat _ hb1]
    rfl
  · intro k hk i
    rw [← hto]
    by_cases hke : k = (base + 1).toNat
    · subst k
      have hget : dp2[(base + 1).toNat]'hk = { lo := ((dp[(base + 1).toNat]'hk).lo ||| m1.lo) ||| m2.lo, hi := ((dp[(base + 1).toNat]'hk).hi || m1.hi) || m2.hi } := by
        simp only [dp2, Vector.getElem_set_self, hdp1_at]
      rw [hget]
      have h1 := maskHas_or { lo := (dp[(base + 1).toNat]'hk).lo ||| m1.lo, hi := (dp[(base + 1).toNat]'hk).hi || m1.hi } m2 i
      have h2 := maskHas_or (dp[(base + 1).toNat]'hk) m1 i
      rw [h1, h2]; simp [or_assoc]
    · have hget1 : dp1[k]'hk = dp[k]'hk := by rw [← hdp1_def]; exact Vector.getElem_set_ne hb1 hk (by omega)
      have hget2 : dp2[k]'hk = dp[k]'hk := by
        have : dp2[k]'hk = dp1[k]'hk := Vector.getElem_set_ne hb1 hk (by omega)
        rw [this, hget1]
      rw [hget2]; simp only [hke, false_and, or_false]

private theorem verify_loop0_spec (surface : Array UInt32) (n : UInt32)
    (hn : n.toNat = surface.size) (hsn : surface.size ≤ 128)
    (rem : Nat) (jc : UInt32) (hrem : surface.size - jc.toNat = rem) (hjc : jc.toNat ≤ surface.size) :
    ∃ r jc', verify_reading__loop0 surface n jc = .ok (r, jc') ∧
      (r = none ↔ ∀ k, jc.toNat ≤ k → (hk : k < surface.size) → specValidSurfaceCodepoint (surface[k]'hk) = true) ∧
      (r ≠ none → r = some false) := by
  induction rem generalizing jc with
  | zero =>
    have hge : ¬ (jc < n) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨none, jc, ?_, ?_, fun h => absurd rfl h⟩
    · unfold verify_reading__loop0; simp [hge, pure, Except.pure]
    · simp only [true_iff]; intro k h1 hk; omega
  | succ rem ih =>
    have hlt_n : jc.toNat < surface.size := by omega
    have hlt_u : jc < n := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : verify_reading__loop0_measure surface n jc = .ok ((n.toNat : Int) - (jc.toNat : Int)) := rfl
    by_cases hv : specValidSurfaceCodepoint (surface[jc.toNat]'hlt_n) = true
    · have hjc1_add : jc.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hjc1_to : (jc + (1 : UInt32)).toNat = jc.toNat + 1 := by rw [u32_add_toNat hjc1_add]; rfl
      have hbody : verify_reading__loop0_body surface n jc = .ok (0, none, jc + 1) := by
        unfold verify_reading__loop0_body
        simp only [bind, Except.bind, pure, Except.pure, aget_ok_val surface jc.toNat hlt_n,
          is_valid_surface_codepoint_spec, hv, Bool.not_true, Bool.false_eq_true, ↓reduceIte, u32_add_ok hjc1_add]
      have hdec : verify_reading__loop0_m surface n (jc + 1) < verify_reading__loop0_m surface n jc := by
        unfold verify_reading__loop0_m verify_reading__loop0_measure; simp only [pure, Except.pure, hjc1_to]; omega
      obtain ⟨r, jc', hrec, hiff, hsf⟩ := ih (jc + 1) (by omega) (by omega)
      refine ⟨r, jc', ?_, ?_, hsf⟩
      · unfold verify_reading__loop0
        have hnn : ¬ (((n.toNat : Int) - (jc.toNat : Int)) < 0) := by omega
        have hltm : (((n.toNat : Int) - ((jc + 1).toNat : Int)) < ((n.toNat : Int) - (jc.toNat : Int))) := by
          rw [hjc1_to]; omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
          bind, Except.bind, pure, Except.pure, hnn, hbody, beq_iff_eq, show (0 : Nat) ≠ 2 by decide,
          hdec, hrec, verify_reading__loop0_measure, hltm]
      · rw [hiff, hjc1_to]
        constructor
        · intro hall k h1 hk; by_cases hke : k = jc.toNat; subst hke; exact hv; exact hall k (by omega) hk
        · intro hall k h1 hk; exact hall k (by omega) hk
    · have hvf : specValidSurfaceCodepoint (surface[jc.toNat]'hlt_n) = false := Bool.eq_false_iff.mpr hv
      have hbody : verify_reading__loop0_body surface n jc = .ok (2, some false, jc) := by
        unfold verify_reading__loop0_body
        simp only [bind, Except.bind, pure, Except.pure, aget_ok_val surface jc.toNat hlt_n,
          is_valid_surface_codepoint_spec, hvf, Bool.not_false, ↓reduceIte]
      refine ⟨some false, jc, ?_, ?_, fun _ => rfl⟩
      · unfold verify_reading__loop0
        have hnn : ¬ (((n.toNat : Int) - (jc.toNat : Int)) < 0) := by omega
        simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure, hmcur, hnn, hbody, beq_self_eq_true]
      · constructor
        · intro h; exact absurd h (by simp)
        · intro hall; exact absurd (hall jc.toNat (Nat.le_refl _) hlt_n) hv

private theorem verify_loop2_spec (reading : Array UInt32) (m j : UInt32) (mask : Mask) (sj : UInt32)
    (hm : m.toNat = reading.size) (hrm : reading.size ≤ 64) (hj : j.toNat < 128)
    (rem : Nat) (dp : Vector Mask 129) (i1 : UInt32)
    (hrem : reading.size - i1.toNat = rem) (hi1 : i1.toNat ≤ reading.size) :
    ∃ dp' i1', verify_reading__loop2 reading m dp j mask sj i1 = .ok (none, dp', i1') ∧
      ∀ k (hk : k < 129) end_i, maskHas (dp'[k]'hk) end_i ↔
        maskHas (dp[k]'hk) end_i ∨
        (k = j.toNat + 1 ∧ ∃ p, i1.toNat ≤ p ∧ p < reading.size ∧ p < 64 ∧
          maskHas mask p ∧ end_i = p + 1 ∧ specKanaEquiv (reading[p]!) sj = true) := by
  induction rem generalizing dp i1 with
  | zero =>
    have hge : ¬ (i1 < m) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨dp, i1, ?_, ?_⟩
    · unfold verify_reading__loop2; simp [hge, pure, Except.pure]
    · intro k hk end_i; constructor
      · intro h; exact Or.inl h
      · rintro (h | ⟨_, p, h1, h2, _⟩); exact h; omega
  | succ rem ih =>
    have hlt_r : i1.toNat < reading.size := by omega
    have hlt_u : i1 < m := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : verify_reading__loop2_measure reading m dp j mask sj i1 = .ok ((m.toNat : Int) - (i1.toNat : Int)) := rfl
    have hi64 : i1.toNat < 64 := by omega
    have hsh_i := shl_u64_one_ok i1.toNat hi64
    have hi1_add : i1.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hi1_to : (i1 + (1 : UInt32)).toNat = i1.toNat + 1 := by rw [u32_add_toNat hi1_add]; rfl
    have hj1_add : j.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hj1_to : (j + (1 : UInt32)).toNat = j.toNat + 1 := by rw [u32_add_toNat hj1_add]; rfl
    have hj1_lt : j.toNat + 1 < 129 := by omega
    have hbr : reading[i1.toNat]! = reading[i1.toNat]'hlt_r := by simp [hlt_r]
    have hstep_body : ∃ dp1 : Vector Mask 129,
        verify_reading__loop2_body reading m dp j mask sj i1 = .ok (0, none, dp1, i1 + 1) ∧
        ∀ k (hk : k < 129) end_i, maskHas (dp1[k]'hk) end_i ↔
          maskHas (dp[k]'hk) end_i ∨
          (k = j.toNat + 1 ∧ maskHas mask i1.toNat ∧ end_i = i1.toNat + 1 ∧ specKanaEquiv (reading[i1.toNat]!) sj = true) := by
      by_cases hbit : maskHas mask i1.toNat
      · have hne : (mask.lo &&& UInt64.ofNat (2 ^ i1.toNat)) ≠ (0 : UInt64) :=
          (maskHas_lo_and_pow_iff mask i1.toNat hi64).mpr hbit
        by_cases hke : specKanaEquiv (reading[i1.toNat]!) sj = true
        · have hke' : specKanaEquiv (reading[i1.toNat]'hlt_r) sj = true := by rw [← hbr]; exact hke
          by_cases hn64 : i1.toNat + 1 < 64
          · have hn_u : i1 + (1 : UInt32) < (64 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (64 : UInt32).toNat = 64 := rfl; omega)
            have hsh_n := shl_u64_one_ok (i1.toNat + 1) hn64
            let dp1 := dp.set (j.toNat + 1) { dp[j.toNat + 1]'hj1_lt with lo := (dp[j.toNat + 1]'hj1_lt).lo ||| UInt64.ofNat (2 ^ (i1.toNat + 1)) } hj1_lt
            refine ⟨dp1, ?_, ?_⟩
            · unfold verify_reading__loop2_body
              simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
                decide_true, ↓reduceIte, aget_ok_val reading i1.toNat hlt_r, runes_kana_equivalent_spec,
                hke', u32_add_ok hi1_add, hn_u, u32_add_ok hj1_add, hj1_to,
                vget_ok_val dp (j.toNat + 1) hj1_lt, hi1_to, hsh_n.1, vset_ok_val dp (j.toNat + 1) _ hj1_lt]
              rfl
            · intro k hk end_i
              by_cases hkj : k = j.toNat + 1
              · subst k
                have hget : dp1[j.toNat + 1]'hk = { dp[j.toNat + 1]'hj1_lt with lo := (dp[j.toNat + 1]'hj1_lt).lo ||| UInt64.ofNat (2 ^ (i1.toNat + 1)) } := by simp [dp1]
                rw [hget, maskHas_set_lo _ _ hn64]; simp [hbit, hke]
              · have hget : dp1[k]'hk = dp[k]'hk := by simp [dp1, show j.toNat + 1 ≠ k by omega]
                rw [hget]; simp only [hkj, false_and, or_false]
          · have hneq64 : i1.toNat + 1 = 64 := by omega
            have hnn_u : ¬ (i1 + (1 : UInt32) < (64 : UInt32)) := fun h => by
              have := UInt32.lt_iff_toNat_lt.mp h; have : (64 : UInt32).toNat = 64 := rfl; omega
            have heq_u : i1 + (1 : UInt32) = (64 : UInt32) := u32_eq (by rw [hi1_to, hneq64]; rfl)
            let dp1 := dp.set (j.toNat + 1) { dp[j.toNat + 1]'hj1_lt with hi := true } hj1_lt
            refine ⟨dp1, ?_, ?_⟩
            · unfold verify_reading__loop2_body
              simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
                decide_true, ↓reduceIte, aget_ok_val reading i1.toNat hlt_r, runes_kana_equivalent_spec,
                hke', u32_add_ok hi1_add, hnn_u, decide_false, Bool.false_eq_true]
              simp only [heq_u, decide_true, ↓reduceIte, u32_add_ok hj1_add, hj1_to,
                vget_ok_val dp (j.toNat + 1) hj1_lt, vset_ok_val dp (j.toNat + 1) _ hj1_lt]
              rfl
            · intro k hk end_i
              by_cases hkj : k = j.toNat + 1
              · subst k
                have hget : dp1[j.toNat + 1]'hk = { dp[j.toNat + 1]'hj1_lt with hi := true } := by simp [dp1]
                rw [hget, maskHas_set_hi]; simp [hneq64, hbit, hke]
              · have hget : dp1[k]'hk = dp[k]'hk := by simp [dp1, show j.toNat + 1 ≠ k by omega]
                rw [hget]; simp only [hkj, false_and, or_false]
        · have hkef : specKanaEquiv (reading[i1.toNat]'hlt_r) sj = false := by rw [← hbr]; exact Bool.eq_false_iff.mpr hke
          refine ⟨dp, ?_, ?_⟩
          · unfold verify_reading__loop2_body
            simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
              decide_true, ↓reduceIte, aget_ok_val reading i1.toNat hlt_r, runes_kana_equivalent_spec,
              hkef, Bool.false_eq_true, u32_add_ok hi1_add]
          · intro k hk end_i; simp [hke]
      · have heq0 : (mask.lo &&& UInt64.ofNat (2 ^ i1.toNat)) = (0 : UInt64) := by
          by_cases hne : (mask.lo &&& UInt64.ofNat (2 ^ i1.toNat)) ≠ (0 : UInt64)
          · exact False.elim (hbit ((maskHas_lo_and_pow_iff mask i1.toNat hi64).mp hne))
          · exact Classical.byContradiction hne
        refine ⟨dp, ?_, ?_⟩
        · unfold verify_reading__loop2_body
          simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, heq0, ne_eq, not_true_eq_false,
            decide_false, Bool.false_eq_true, ↓reduceIte, u32_add_ok hi1_add]
        · intro k hk end_i; simp [hbit]
    obtain ⟨dp1, hbody, hdp1_iff⟩ := hstep_body
    have hdec : verify_reading__loop2_m reading m dp1 j mask sj (i1 + 1) <
                verify_reading__loop2_m reading m dp j mask sj i1 := by
      unfold verify_reading__loop2_m verify_reading__loop2_measure; simp only [pure, Except.pure, hi1_to]; omega
    obtain ⟨dp', i1', hrec, hrec_iff⟩ := ih dp1 (i1 + 1) (by omega) (by omega)
    refine ⟨dp', i1', ?_, ?_⟩
    · unfold verify_reading__loop2
      have hnn : ¬ (((m.toNat : Int) - (i1.toNat : Int)) < 0) := by omega
      have hltm : (((m.toNat : Int) - ((i1 + 1).toNat : Int)) < ((m.toNat : Int) - (i1.toNat : Int))) := by
        rw [hi1_to]; omega
      simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
        bind, Except.bind, pure, Except.pure, hnn, hbody, hdec, hrec, verify_reading__loop2_measure, hltm]
    · intro k hk end_i
      rw [hrec_iff k hk end_i, hdp1_iff k hk end_i, hi1_to]
      constructor
      · rintro ((h | ⟨rfl, hm', rfl, hke'⟩) | ⟨rfl, p, h1, h2, h3, hm', rfl, hke'⟩)
        · exact Or.inl h
        · exact Or.inr ⟨rfl, i1.toNat, Nat.le_refl _, hlt_r, hi64, hm', rfl, hke'⟩
        · exact Or.inr ⟨rfl, p, by omega, h2, h3, hm', rfl, hke'⟩
      · rintro (h | ⟨rfl, p, h1, h2, h3, hm', rfl, hke'⟩)
        · exact Or.inl (Or.inl h)
        · by_cases hpi : p = i1.toNat
          · subst hpi; exact Or.inl (Or.inr ⟨rfl, hm', rfl, hke'⟩)
          · exact Or.inr ⟨rfl, p, by omega, h2, h3, hm', rfl, hke'⟩

private theorem verify_loop3_spec (reading dict_readings : Array UInt32) (dict_entries : Array Dict_Entry)
    (n n_entries j : UInt32) (mask : Mask)
    (hrm : reading.size ≤ MAX_READING_RUNES.toNat)
    (hdr : dict_readings.size ≤ MAX_DICT_READINGS.toNat)
    (hde : dict_entries.size ≤ MAX_DICT_ENTRIES.toNat)
    (hn_le : n.toNat ≤ 128) (hne : n_entries.toNat = dict_entries.size)
    (rem : Nat) (dp : Vector Mask 129) (ei : UInt32)
    (hrem : dict_entries.size - ei.toNat = rem) (hei : ei.toNat ≤ dict_entries.size) :
    ∃ dp' ei', verify_reading__loop3 reading dict_readings dict_entries n n_entries dp j mask ei =
        .ok (none, dp', ei') ∧
      ∀ k (hk : k < 129) end_i, maskHas (dp'[k]'hk) end_i ↔
        maskHas (dp[k]'hk) end_i ∨
        ∃ e, ei.toNat ≤ e ∧ e < dict_entries.size ∧
          let ent := dict_entries[e]!
          ent.surf_start.toNat = j.toNat ∧ j.toNat < ent.surf_end.toNat ∧ ent.surf_end.toNat ≤ n.toNat ∧
          k = ent.surf_end.toNat ∧ ∃ i, maskHas mask i ∧ specDictEntry reading dict_readings ent i end_i := by
  have hde4096 : dict_entries.size ≤ 4096 := hde
  induction rem generalizing dp ei with
  | zero =>
    have hge : ¬ (ei < n_entries) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨dp, ei, ?_, ?_⟩
    · unfold verify_reading__loop3; simp [hge, pure, Except.pure]
    · intro k hk end_i; constructor
      · intro h; exact Or.inl h
      · rintro (h | ⟨e, h1, h2, _⟩); exact h; omega
  | succ rem ih =>
    have hlt_e : ei.toNat < dict_entries.size := by omega
    have hlt_u : ei < n_entries := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : verify_reading__loop3_measure reading dict_readings dict_entries n n_entries dp j mask ei =
        .ok ((n_entries.toNat : Int) - (ei.toNat : Int)) := rfl
    have hbe : dict_entries[ei.toNat]! = dict_entries[ei.toNat]'hlt_e := by simp [hlt_e]
    generalize hent_def : dict_entries[ei.toNat]'hlt_e = ent
    have haget_ent : raven_aget dict_entries (ei.toNat : Int) = .ok ent := by rw [← hent_def]; exact aget_ok_val dict_entries ei.toNat hlt_e
    have hbe' : dict_entries[ei.toNat]! = ent := by rw [hbe, hent_def]
    have hss_to : (raven_ofint_u32 (ent.surf_start.toNat : Int)).toNat = ent.surf_start.toNat :=
      ofint_u32_nat _ (by have := ent.surf_start.toNat_lt; omega)
    have hse_to : (raven_ofint_u32 (ent.surf_end.toNat : Int)).toNat = ent.surf_end.toNat :=
      ofint_u32_nat _ (by have := ent.surf_end.toNat_lt; omega)
    have hei1_add : ei.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hei1_to : (ei + (1 : UInt32)).toNat = ei.toNat + 1 := by rw [u32_add_toNat hei1_add]; rfl
    have hcond_iff :
        (((decide (raven_ofint_u32 (ent.surf_start.toNat : Int) = j) &&
           decide (raven_ofint_u32 (ent.surf_end.toNat : Int) > j)) &&
          decide (raven_ofint_u32 (ent.surf_end.toNat : Int) ≤ n)) = true) ↔
        (ent.surf_start.toNat = j.toNat ∧ j.toNat < ent.surf_end.toNat ∧ ent.surf_end.toNat ≤ n.toNat) := by
      have h1 : (raven_ofint_u32 (ent.surf_start.toNat : Int) = j) ↔ ent.surf_start.toNat = j.toNat :=
        ⟨fun h => by rw [← hss_to, h], fun h => u32_eq (by rw [hss_to, h])⟩
      have h2 : (raven_ofint_u32 (ent.surf_end.toNat : Int) > j) ↔ j.toNat < ent.surf_end.toNat := by
        show (j < raven_ofint_u32 (ent.surf_end.toNat : Int)) ↔ j.toNat < ent.surf_end.toNat
        rw [UInt32.lt_iff_toNat_lt, hse_to]
      have h3 : (raven_ofint_u32 (ent.surf_end.toNat : Int) ≤ n) ↔ ent.surf_end.toNat ≤ n.toNat := by
        rw [UInt32.le_iff_toNat_le, hse_to]
      simp [h1, h2, h3, and_assoc]
    have hstep_body : ∃ dp1 : Vector Mask 129,
        verify_reading__loop3_body reading dict_readings dict_entries n n_entries dp j mask ei =
          .ok (0, none, dp1, ei + 1) ∧
        ∀ k (hk : k < 129) end_i, maskHas (dp1[k]'hk) end_i ↔
          maskHas (dp[k]'hk) end_i ∨
          (ent.surf_start.toNat = j.toNat ∧ j.toNat < ent.surf_end.toNat ∧ ent.surf_end.toNat ≤ n.toNat ∧
           k = ent.surf_end.toNat ∧ ∃ i, maskHas mask i ∧ specDictEntry reading dict_readings ent i end_i) := by
      by_cases hc : ent.surf_start.toNat = j.toNat ∧ j.toNat < ent.surf_end.toNat ∧ ent.surf_end.toNat ≤ n.toNat
      · have hct := hcond_iff.mpr hc
        obtain ⟨md, hmd_eq, hmd_step⟩ := match_dict_entry_spec mask reading dict_readings ent hrm hdr
        let se : UInt32 := raven_ofint_u32 (ent.surf_end.toNat : Int)
        have hse_lt : se.toNat < 129 := by dsimp only [se]; omega
        obtain ⟨dp1, hdp1_cps, hdp1_iff⟩ := dp_or_mask_cps dp se hse_lt md
        refine ⟨dp1, ?_, ?_⟩
        · unfold verify_reading__loop3_body
          refine (bind_eq _ _ _ haget_ent).trans ?_
          rw [ite_t hct]
          refine (bind_eq _ _ _ hmd_eq).trans ?_
          have hcps := hdp1_cps (fun dp_out => do let t ← raven_add_u32 ei (1 : UInt32); pure (0, (none : Option Bool), dp_out, t))
          refine hcps.trans ?_
          exact (bind_eq _ _ _ (u32_add_ok hei1_add)).trans rfl
        · intro k hk end_i
          rw [hdp1_iff k hk end_i, hmd_step end_i, hse_to]
          simp [hc]
      · have hcf : (((decide (raven_ofint_u32 (ent.surf_start.toNat : Int) = j) &&
                      decide (raven_ofint_u32 (ent.surf_end.toNat : Int) > j)) &&
                     decide (raven_ofint_u32 (ent.surf_end.toNat : Int) ≤ n))) = false :=
          Bool.eq_false_iff.mpr (fun ht => hc (hcond_iff.mp ht))
        refine ⟨dp, ?_, ?_⟩
        · unfold verify_reading__loop3_body
          simp only [bind, Except.bind, pure, Except.pure, haget_ent,
            hcf, Bool.false_eq_true, ↓reduceIte, u32_add_ok hei1_add]
        · intro k hk end_i; constructor
          · intro h; exact Or.inl h
          · rintro (h | ⟨a, b, c, _⟩); exact h; exact False.elim (hc ⟨a, b, c⟩)
    obtain ⟨dp1, hbody, hdp1_iff⟩ := hstep_body
    have hdec : verify_reading__loop3_m reading dict_readings dict_entries n n_entries dp1 j mask (ei + 1) <
                verify_reading__loop3_m reading dict_readings dict_entries n n_entries dp j mask ei := by
      unfold verify_reading__loop3_m verify_reading__loop3_measure; simp only [pure, Except.pure, hei1_to]; omega
    obtain ⟨dp', ei', hrec, hrec_iff⟩ := ih dp1 (ei + 1) (by omega) (by omega)
    refine ⟨dp', ei', ?_, ?_⟩
    · unfold verify_reading__loop3
      have hnn : ¬ (((n_entries.toNat : Int) - (ei.toNat : Int)) < 0) := by omega
      have hltm : (((n_entries.toNat : Int) - ((ei + 1).toNat : Int)) < ((n_entries.toNat : Int) - (ei.toNat : Int))) := by
        rw [hei1_to]; omega
      simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
        bind, Except.bind, pure, Except.pure, hnn, hbody, hdec, hrec, verify_reading__loop3_measure, hltm]
    · intro k hk end_i
      rw [hrec_iff k hk end_i, hdp1_iff k hk end_i, hei1_to]
      constructor
      · rintro ((h | hcur) | ⟨e, h1, h2, he⟩)
        · exact Or.inl h
        · exact Or.inr ⟨ei.toNat, Nat.le_refl _, hlt_e, by rw [hbe']; exact hcur⟩
        · exact Or.inr ⟨e, by omega, h2, he⟩
      · rintro (h | ⟨e, h1, h2, he⟩)
        · exact Or.inl (Or.inl h)
        · by_cases hei_e : e = ei.toNat
          · subst hei_e; exact Or.inl (Or.inr (by rw [← hbe']; exact he))
          · exact Or.inr ⟨e, by omega, h2, he⟩

private theorem verify_loop4_spec (reading : Array UInt32) (m : UInt32) (mask : Mask)
    (hm : m.toNat = reading.size) (hrm : reading.size ≤ 64)
    (rem : Nat) (non_prot : Mask) (ip : UInt32)
    (hrem : reading.size - ip.toNat = rem) (hip : ip.toNat ≤ reading.size) (hnhi : non_prot.hi = false) :
    ∃ np' ip', verify_reading__loop4 reading m mask non_prot ip = .ok (none, np', ip') ∧
      np'.hi = false ∧
      ∀ k, maskHas np' k ↔ maskHas non_prot k ∨
        (ip.toNat ≤ k ∧ k < reading.size ∧ k < 64 ∧ maskHas mask k ∧ !isProtectedAscii (reading[k]!) = true) := by
  induction rem generalizing non_prot ip with
  | zero =>
    have hge : ¬ (ip < m) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨non_prot, ip, ?_, hnhi, ?_⟩
    · unfold verify_reading__loop4; simp [hge, pure, Except.pure]
    · intro k; constructor
      · intro h; exact Or.inl h
      · rintro (h | ⟨h1, h2, _⟩); exact h; omega
  | succ rem ih =>
    have hlt_r : ip.toNat < reading.size := by omega
    have hlt_u : ip < m := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : verify_reading__loop4_measure reading m mask non_prot ip = .ok ((m.toNat : Int) - (ip.toNat : Int)) := rfl
    have hip64 : ip.toNat < 64 := by omega
    have hsh_i := shl_u64_one_ok ip.toNat hip64
    have hip1_add : ip.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hip1_to : (ip + (1 : UInt32)).toNat = ip.toNat + 1 := by rw [u32_add_toNat hip1_add]; rfl
    have hbr : reading[ip.toNat]! = reading[ip.toNat]'hlt_r := by simp [hlt_r]
    have hstep_body : ∃ np1 : Mask,
        verify_reading__loop4_body reading m mask non_prot ip = .ok (0, none, np1, ip + 1) ∧
        np1.hi = false ∧
        ∀ k, maskHas np1 k ↔ maskHas non_prot k ∨ (k = ip.toNat ∧ maskHas mask ip.toNat ∧ !isProtectedAscii (reading[ip.toNat]!) = true) := by
      by_cases hbit : maskHas mask ip.toNat
      · have hne : (mask.lo &&& UInt64.ofNat (2 ^ ip.toNat)) ≠ (0 : UInt64) :=
          (maskHas_lo_and_pow_iff mask ip.toNat hip64).mpr hbit
        by_cases hnp : !isProtectedAscii (reading[ip.toNat]!) = true
        · have hnp' : (decide (reading[ip.toNat]'hlt_r < (33 : UInt32)) || decide (reading[ip.toNat]'hlt_r > (126 : UInt32))) = true := by
            rw [not_prot_iff, ← hbr]; exact hnp
          refine ⟨{ non_prot with lo := non_prot.lo ||| UInt64.ofNat (2 ^ ip.toNat) }, ?_, hnhi, ?_⟩
          · unfold verify_reading__loop4_body
            simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
              decide_true, ↓reduceIte, aget_ok_val reading ip.toNat hlt_r, hnp', u32_add_ok hip1_add]
          · intro k; rw [maskHas_set_lo non_prot ip.toNat hip64 k]; simp only [hbit, hnp, and_true]
        · have hnp' : (decide (reading[ip.toNat]'hlt_r < (33 : UInt32)) || decide (reading[ip.toNat]'hlt_r > (126 : UInt32))) = false := by
            rw [not_prot_iff, ← hbr]; exact Bool.eq_false_iff.mpr hnp
          refine ⟨non_prot, ?_, hnhi, ?_⟩
          · unfold verify_reading__loop4_body
            simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, hne, ne_eq, not_false_eq_true,
              decide_true, ↓reduceIte, aget_ok_val reading ip.toNat hlt_r, hnp', Bool.false_eq_true, u32_add_ok hip1_add]
          · intro k; simp only [hnp, Bool.false_eq_true, and_false, or_false]
      · have heq0 : (mask.lo &&& UInt64.ofNat (2 ^ ip.toNat)) = (0 : UInt64) := by
          by_cases hne : (mask.lo &&& UInt64.ofNat (2 ^ ip.toNat)) ≠ (0 : UInt64)
          · exact False.elim (hbit ((maskHas_lo_and_pow_iff mask ip.toNat hip64).mp hne))
          · exact Classical.byContradiction hne
        refine ⟨non_prot, ?_, hnhi, ?_⟩
        · unfold verify_reading__loop4_body
          simp only [bind, Except.bind, pure, Except.pure, hsh_i.1, heq0, ne_eq, not_true_eq_false,
            decide_false, Bool.false_eq_true, ↓reduceIte, u32_add_ok hip1_add]
        · intro k; simp [hbit]
    obtain ⟨np1, hbody, hnp1_hi, hnp1_iff⟩ := hstep_body
    have hdec : verify_reading__loop4_m reading m mask np1 (ip + 1) <
                verify_reading__loop4_m reading m mask non_prot ip := by
      unfold verify_reading__loop4_m verify_reading__loop4_measure; simp only [pure, Except.pure, hip1_to]; omega
    obtain ⟨np', ip', hrec, hnp'_hi, hrec_iff⟩ := ih np1 (ip + 1) (by omega) (by omega) hnp1_hi
    refine ⟨np', ip', ?_, hnp'_hi, ?_⟩
    · unfold verify_reading__loop4
      have hnn : ¬ (((m.toNat : Int) - (ip.toNat : Int)) < 0) := by omega
      have hltm : (((m.toNat : Int) - ((ip + 1).toNat : Int)) < ((m.toNat : Int) - (ip.toNat : Int))) := by
        rw [hip1_to]; omega
      simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
        bind, Except.bind, pure, Except.pure, hnn, hbody, hdec, hrec, verify_reading__loop4_measure, hltm]
    · intro k
      rw [hrec_iff k, hnp1_iff k, hip1_to]
      constructor
      · rintro ((h | ⟨rfl, hm', hnp'⟩) | ⟨h1, h2, h3, hm', hnp'⟩)
        · exact Or.inl h
        · exact Or.inr ⟨Nat.le_refl _, hlt_r, hip64, hm', hnp'⟩
        · exact Or.inr ⟨by omega, h2, h3, hm', hnp'⟩
      · rintro (h | ⟨h1, h2, h3, hm', hnp'⟩)
        · exact Or.inl (Or.inl h)
        · by_cases hkip : k = ip.toNat
          · subst hkip; exact Or.inl (Or.inr ⟨rfl, hm', hnp'⟩)
          · exact Or.inr ⟨by omega, h2, h3, hm', hnp'⟩

private theorem isKanjiNumChar_bool_or (r : UInt32) :
    ((((((decide (UInt8.ofNat (specDigitVal r true) ≠ (255 : UInt8)) || decide (r = (21313 : UInt32))) ||
         decide (r = (30334 : UInt32))) || decide (r = (21315 : UInt32))) ||
       decide (r = (19975 : UInt32))) || decide (r = (20740 : UInt32))) ||
     decide (r = (20806 : UInt32))) = isKanjiNumChar r := by
  have hdv := (digit_value_spec r true).2
  unfold isKanjiNumChar
  have hd : (UInt8.ofNat (specDigitVal r true) ≠ (255 : UInt8)) ↔ specDigitVal r true ≠ 255 :=
    ⟨fun h heq => h (u8_eq (by rw [hdv, heq]; rfl)), fun h heq => h (by rw [← hdv, heq]; rfl)⟩
  have h1 : (r = (21313 : UInt32)) ↔ r.toNat = 0x5341 := u32_eq_const_iff r 21313 (by decide)
  have h2 : (r = (30334 : UInt32)) ↔ r.toNat = 0x767E := u32_eq_const_iff r 30334 (by decide)
  have h3 : (r = (21315 : UInt32)) ↔ r.toNat = 0x5343 := u32_eq_const_iff r 21315 (by decide)
  have h4 : (r = (19975 : UInt32)) ↔ r.toNat = 0x4E07 := u32_eq_const_iff r 19975 (by decide)
  have h5 : (r = (20740 : UInt32)) ↔ r.toNat = 0x5104 := u32_eq_const_iff r 20740 (by decide)
  have h6 : (r = (20806 : UInt32)) ↔ r.toNat = 0x5146 := u32_eq_const_iff r 20806 (by decide)
  apply Bool.eq_iff_iff.mpr
  simp only [Bool.or_eq_true, decide_eq_true_eq, hd, h1, h2, h3, h4, h5, h6, or_assoc]

private theorem isKanjiNumChar_bool_and_not (r : UInt32) :
    ((((((decide (UInt8.ofNat (specDigitVal r true) = (255 : UInt8)) && decide (r ≠ (21313 : UInt32))) &&
         decide (r ≠ (30334 : UInt32))) && decide (r ≠ (21315 : UInt32))) &&
       decide (r ≠ (19975 : UInt32))) && decide (r ≠ (20740 : UInt32))) &&
     decide (r ≠ (20806 : UInt32))) = !isKanjiNumChar r := by
  have hdv := (digit_value_spec r true).2
  unfold isKanjiNumChar
  have hd : (UInt8.ofNat (specDigitVal r true) = (255 : UInt8)) ↔ specDigitVal r true = 255 :=
    ⟨fun h => by rw [← hdv, h]; rfl, fun h => u8_eq (by rw [hdv, h]; rfl)⟩
  have h1 : (r = (21313 : UInt32)) ↔ r.toNat = 0x5341 := u32_eq_const_iff r 21313 (by decide)
  have h2 : (r = (30334 : UInt32)) ↔ r.toNat = 0x767E := u32_eq_const_iff r 30334 (by decide)
  have h3 : (r = (21315 : UInt32)) ↔ r.toNat = 0x5343 := u32_eq_const_iff r 21315 (by decide)
  have h4 : (r = (19975 : UInt32)) ↔ r.toNat = 0x4E07 := u32_eq_const_iff r 19975 (by decide)
  have h5 : (r = (20740 : UInt32)) ↔ r.toNat = 0x5104 := u32_eq_const_iff r 20740 (by decide)
  have h6 : (r = (20806 : UInt32)) ↔ r.toNat = 0x5146 := u32_eq_const_iff r 20806 (by decide)
  apply Bool.eq_iff_iff.mpr
  simp only [Bool.and_eq_true, Bool.not_eq_true', decide_eq_true_eq, decide_eq_false_iff_not, ne_eq,
    hd, h1, h2, h3, h4, h5, h6]
  constructor
  · rintro ⟨⟨⟨⟨⟨⟨a, b⟩, c⟩, d⟩, e⟩, f⟩, g⟩ h
    rcases h with h | h | h | h | h | h | h <;> contradiction
  · intro h
    refine ⟨⟨⟨⟨⟨⟨?_, ?_⟩, ?_⟩, ?_⟩, ?_⟩, ?_⟩, ?_⟩
    · exact Classical.byContradiction (fun hn => h (Or.inl hn))
    · exact fun hc => h (Or.inr (Or.inl hc))
    · exact fun hc => h (Or.inr (Or.inr (Or.inl hc)))
    · exact fun hc => h (Or.inr (Or.inr (Or.inr (Or.inl hc))))
    · exact fun hc => h (Or.inr (Or.inr (Or.inr (Or.inr (Or.inl hc)))))
    · exact fun hc => h (Or.inr (Or.inr (Or.inr (Or.inr (Or.inr (Or.inl hc))))))
    · exact fun hc => h (Or.inr (Or.inr (Or.inr (Or.inr (Or.inr (Or.inr hc))))))

private theorem verify_loop5_spec (surface : Array UInt32) (n j : UInt32)
    (hn : n.toNat = surface.size) (hsn : surface.size ≤ 128) (_hj : j.toNat ≤ surface.size)
    (rem : Nat) (k_end : UInt32)
    (hrem : surface.size - k_end.toNat = rem) (hge : j.toNat ≤ k_end.toNat) (hle : k_end.toNat ≤ surface.size) :
    ∃ ke', verify_reading__loop5 surface n j k_end = .ok (none, ke') ∧
      ke'.toNat = specKanjiRunEnd surface j.toNat rem k_end.toNat ∧
      k_end.toNat ≤ ke'.toNat ∧ ke'.toNat ≤ surface.size := by
  induction rem generalizing k_end with
  | zero =>
    have hng : ¬ (k_end < n) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨k_end, ?_, rfl, Nat.le_refl _, hle⟩
    unfold verify_reading__loop5; simp [hng, bind, Except.bind, pure, Except.pure]
  | succ rem ih =>
    have hlt_s : k_end.toNat < surface.size := by omega
    have hlt_u : k_end < n := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hsub_kj : j.toNat ≤ k_end.toNat := hge
    have hsub_to : (k_end - j).toNat = k_end.toNat - j.toNat := u32_sub_toNat hsub_kj
    by_cases h32 : k_end.toNat - j.toNat < 32
    · have h32_u : k_end - j < (32 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (32 : UInt32).toNat = 32 := rfl; omega)
      have hmcur : verify_reading__loop5_measure surface n j k_end = .ok ((n.toNat : Int) - (k_end.toNat : Int)) := rfl
      have hbs : surface[k_end.toNat]! = surface[k_end.toNat]'hlt_s := by simp [hlt_s]
      by_cases hk : isKanjiNumChar (surface[k_end.toNat]!) = true
      · have hk' : isKanjiNumChar (surface[k_end.toNat]'hlt_s) = true := by rw [← hbs]; exact hk
        have hke1_add : k_end.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
        have hke1_to : (k_end + (1 : UInt32)).toNat = k_end.toNat + 1 := by rw [u32_add_toNat hke1_add]; rfl
        have hbody : verify_reading__loop5_body surface n j k_end = .ok (0, none, k_end + 1) := by
          unfold verify_reading__loop5_body
          simp only [bind, Except.bind, pure, Except.pure, aget_ok_val surface k_end.toNat hlt_s,
            (digit_value_spec (surface[k_end.toNat]'hlt_s) true).1,
            isKanjiNumChar_bool_and_not (surface[k_end.toNat]'hlt_s), hk', Bool.not_true,
            Bool.false_eq_true, ↓reduceIte, u32_add_ok hke1_add]
        have hdec : verify_reading__loop5_m surface n j (k_end + 1) < verify_reading__loop5_m surface n j k_end := by
          unfold verify_reading__loop5_m verify_reading__loop5_measure; simp only [pure, Except.pure, hke1_to]; omega
        obtain ⟨ke', hrec, hsp, hle1, hle2⟩ := ih (k_end + 1) (by omega) (by omega) (by omega)
        refine ⟨ke', ?_, ?_, by omega, hle2⟩
        · unfold verify_reading__loop5
          have hnn : ¬ (((n.toNat : Int) - (k_end.toNat : Int)) < 0) := by omega
          have hltm : (((n.toNat : Int) - ((k_end + 1).toNat : Int)) < ((n.toNat : Int) - (k_end.toNat : Int))) := by
            rw [hke1_to]; omega
          simp only [hlt_u, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure, u32_sub_ok hsub_kj,
            h32_u, Bool.not_true, Bool.false_eq_true, ↓reduceDIte, hnn, hbody, beq_iff_eq,
            Nat.zero_ne_one, hdec, hrec, verify_reading__loop5_measure, hltm]
        · simp only [specKanjiRunEnd, hlt_s, h32, and_self, ↓reduceIte, hk]
          rw [hke1_to] at hsp; exact hsp
      · have hkf : isKanjiNumChar (surface[k_end.toNat]'hlt_s) = false := by rw [← hbs]; exact Bool.eq_false_iff.mpr hk
        have hbody : verify_reading__loop5_body surface n j k_end = .ok (1, none, k_end) := by
          unfold verify_reading__loop5_body
          simp only [bind, Except.bind, pure, Except.pure, aget_ok_val surface k_end.toNat hlt_s,
            (digit_value_spec (surface[k_end.toNat]'hlt_s) true).1,
            isKanjiNumChar_bool_and_not (surface[k_end.toNat]'hlt_s), hkf, Bool.not_false, ↓reduceIte]
        refine ⟨k_end, ?_, ?_, Nat.le_refl _, hle⟩
        · unfold verify_reading__loop5
          have hnn : ¬ (((n.toNat : Int) - (k_end.toNat : Int)) < 0) := by omega
          simp only [hlt_u, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure,
            u32_sub_ok hsub_kj, h32_u, Bool.not_true, Bool.false_eq_true, hmcur, hnn, hbody, beq_self_eq_true]
        · simp only [specKanjiRunEnd, hlt_s, h32, and_self, ↓reduceIte, hbs, hkf, Bool.false_eq_true]
    · have h32_nu : ¬ (k_end - j < (32 : UInt32)) := fun h => by
        have := UInt32.lt_iff_toNat_lt.mp h; have : (32 : UInt32).toNat = 32 := rfl; omega
      refine ⟨k_end, ?_, ?_, Nat.le_refl _, hle⟩
      · unfold verify_reading__loop5
        simp [hlt_u, u32_sub_ok hsub_kj, h32_nu, bind, Except.bind, pure, Except.pure]
      · simp [specKanjiRunEnd, h32]

private theorem verify_loop6_spec (reading surface : Array UInt32) (n j max_kl : UInt32) (mask : Mask)
    (hrm : reading.size ≤ MAX_READING_RUNES.toNat)
    (hsn : surface.size ≤ MAX_SURFACE_RUNES.toNat)
    (hn : n.toNat = surface.size) (hbound : j.toNat + max_kl.toNat ≤ surface.size)
    (rem : Nat) (dp : Vector Mask 129) (kl : UInt32)
    (hrem : max_kl.toNat + 1 - kl.toNat = rem) (hkl : kl.toNat ≤ max_kl.toNat + 1) :
    ∃ dp' kl', verify_reading__loop6 reading surface n dp j mask max_kl kl = .ok (none, dp', kl') ∧
      ∀ k (hk : k < 129) end_i, maskHas (dp'[k]'hk) end_i ↔
        maskHas (dp[k]'hk) end_i ∨
        ∃ l, kl.toNat ≤ l ∧ l ≤ max_kl.toNat ∧
          let pk := specParseKanjiNumeral surface j.toNat l
          pk.ok = true ∧
          ((l ≥ 2 ∧ k = j.toNat + l ∧
            ∃ i, maskHas mask i ∧ specJapaneseInt pk.val.toNat pk.has_val surface j.toNat pk.n_digits.toNat true reading i end_i) ∨
           (pk.has_val = true ∧ j.toNat + l < surface.size ∧ k = j.toNat + l + 1 ∧
            ∃ i, maskHas mask i ∧ specSpecialCounter pk.val.toNat (surface[j.toNat + l]!).toNat reading i end_i)) := by
  have hsn128 : surface.size ≤ 128 := hsn
  induction rem generalizing dp kl with
  | zero =>
    have hgt : ¬ (kl ≤ max_kl) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
    refine ⟨dp, kl, ?_, ?_⟩
    · unfold verify_reading__loop6; simp [hgt, pure, Except.pure]
    · intro k hk end_i; constructor
      · intro h; exact Or.inl h
      · rintro (h | ⟨l, h1, h2, _⟩); exact h; omega
  | succ rem ih =>
    have hle_u : kl ≤ max_kl := UInt32.le_iff_toNat_le.mpr (by omega)
    have hmcur : verify_reading__loop6_measure reading surface n dp j mask max_kl kl =
        .ok (((max_kl.toNat : Int) + 1) - (kl.toNat : Int)) := rfl
    have hkl1_add : kl.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hkl1_to : (kl + (1 : UInt32)).toNat = kl.toNat + 1 := by rw [u32_add_toNat hkl1_add]; rfl
    have hpk := parse_kanji_numeral_spec surface j kl hsn
    generalize hpk_def : specParseKanjiNumeral surface j.toNat kl.toNat = pk
    have hpk' : parse_kanji_numeral surface j kl = .ok pk := by rw [← hpk_def]; exact hpk
    have hjk_add : j.toNat + kl.toNat < 4294967296 := by omega
    have hjk_to : (j + kl).toNat = j.toNat + kl.toNat := u32_add_toNat hjk_add
    have hjk_lt129 : j.toNat + kl.toNat < 129 := by omega
    have hstep_body : ∃ dp1 : Vector Mask 129,
        verify_reading__loop6_body reading surface n dp j mask max_kl kl = .ok (0, none, dp1, kl + 1) ∧
        ∀ k (hk : k < 129) end_i, maskHas (dp1[k]'hk) end_i ↔
          maskHas (dp[k]'hk) end_i ∨
          (pk.ok = true ∧
           ((kl.toNat ≥ 2 ∧ k = j.toNat + kl.toNat ∧
             ∃ i, maskHas mask i ∧ specJapaneseInt pk.val.toNat pk.has_val surface j.toNat pk.n_digits.toNat true reading i end_i) ∨
            (pk.has_val = true ∧ j.toNat + kl.toNat < surface.size ∧ k = j.toNat + kl.toNat + 1 ∧
             ∃ i, maskHas mask i ∧ specSpecialCounter pk.val.toNat (surface[j.toNat + kl.toNat]!).toNat reading i end_i))) := by
      cases hok : pk.ok with
      | false =>
        refine ⟨dp, ?_, ?_⟩
        · unfold verify_reading__loop6_body
          refine (bind_eq _ _ _ hpk').trans ?_
          rw [ite_f (by simp [hok])]
          simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hkl1_add]
        · intro k hk end_i; simp
      | true =>
        -- Step 1 (CPS): kl ≥ 2 integer match
        let s6a_do (dp : Vector Mask 129) (k : Vector Mask 129 → Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32)) :
            Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32) := do
          let mut dp := dp
          if (decide (kl ≥ (2 : UInt32))) then
            let mut u_mk : Mask ← (_root_.Verify.match_japanese_integer mask pk.val pk.has_val surface j pk.n_digits true reading)
            let t211 ← (do let x210 ← (raven_add_u32 j kl); pure (x210.toNat : Int))
            let _ ← raven_vget dp t211
            let t217 ← (do let x216 ← (do let x215 ← (do let x214 ← (do let x213 ← (raven_add_u32 j kl); pure (x213.toNat : Int)); (raven_vget dp x214)); pure x215.lo); pure (x216 ||| u_mk.lo))
            dp := (← raven_vset dp t211 { (← raven_vget dp t211) with lo := t217 })
            let t219 ← (do let x218 ← (raven_add_u32 j kl); pure (x218.toNat : Int))
            let _ ← raven_vget dp t219
            let t225 ← (do let x224 ← (do let x223 ← (do let x222 ← (do let x221 ← (raven_add_u32 j kl); pure (x221.toNat : Int)); (raven_vget dp x222)); pure x223.hi); pure (x224 || u_mk.hi))
            dp := (← raven_vset dp t219 { (← raven_vget dp t219) with hi := t225 })
          k dp
        let s6b_do (dp : Vector Mask 129) : Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32) := do
          let mut dp := dp
          let mut kl := kl
          let t227 ← (if pk.has_val then (do let x226 ← (raven_add_u32 j kl); pure (decide (x226 < n))) else pure false)
          if t227 then
            let mut mc_48 : Mask ← (do let x230 ← (do let x229 ← (do let x228 ← (raven_add_u32 j kl); pure (x228.toNat : Int)); (raven_aget surface x229)); (_root_.Verify.match_special_counter mask pk.val x230 reading))
            let t233 ← (do let x232 ← (do let x231 ← (raven_add_u32 j kl); (raven_add_u32 x231 (1 : UInt32))); pure (x232.toNat : Int))
            let _ ← raven_vget dp t233
            let t240 ← (do let x239 ← (do let x238 ← (do let x237 ← (do let x236 ← (do let x235 ← (raven_add_u32 j kl); (raven_add_u32 x235 (1 : UInt32))); pure (x236.toNat : Int)); (raven_vget dp x237)); pure x238.lo); pure (x239 ||| mc_48.lo))
            dp := (← raven_vset dp t233 { (← raven_vget dp t233) with lo := t240 })
            let t243 ← (do let x242 ← (do let x241 ← (raven_add_u32 j kl); (raven_add_u32 x241 (1 : UInt32))); pure (x242.toNat : Int))
            let _ ← raven_vget dp t243
            let t250 ← (do let x249 ← (do let x248 ← (do let x247 ← (do let x246 ← (do let x245 ← (raven_add_u32 j kl); (raven_add_u32 x245 (1 : UInt32))); pure (x246.toNat : Int)); (raven_vget dp x247)); pure x248.hi); pure (x249 || mc_48.hi))
            dp := (← raven_vset dp t243 { (← raven_vget dp t243) with hi := t250 })
          let t251 ← (raven_add_u32 kl (1 : UInt32))
          kl := t251
          return (0, none, dp, kl)
        have hsub1 : ∃ dp_a : Vector Mask 129,
            (∀ k, s6a_do dp k = k dp_a) ∧
            ∀ k (hk : k < 129) end_i, maskHas (dp_a[k]'hk) end_i ↔
              maskHas (dp[k]'hk) end_i ∨
              (kl.toNat ≥ 2 ∧ k = j.toNat + kl.toNat ∧
               ∃ i, maskHas mask i ∧ specJapaneseInt pk.val.toNat pk.has_val surface j.toNat pk.n_digits.toNat true reading i end_i) := by
          by_cases h2 : kl.toNat ≥ 2
          · have h2_u : kl ≥ (2 : UInt32) := UInt32.le_iff_toNat_le.mpr (by have : (2 : UInt32).toNat = 2 := rfl; omega)
            obtain ⟨u_mk, hmk_eq, hmk_step⟩ := match_japanese_integer_spec mask pk.val pk.has_val surface j pk.n_digits true reading hrm hsn
            obtain ⟨dp_a, hdpa_cps, hdpa_iff⟩ := dp_or_mask_cps dp (j + kl) (by omega) u_mk
            refine ⟨dp_a, fun k => ?_, ?_⟩
            · dsimp only [s6a_do]
              simp only [h2_u, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure, hmk_eq, u32_add_ok hjk_add]
              have h := hdpa_cps k; simp only [bind, Except.bind, pure, Except.pure] at h; exact h
            · intro k hk end_i; rw [hdpa_iff k hk end_i, hmk_step end_i, hjk_to]; simp [h2]
          · have h2_nu : ¬ (kl ≥ (2 : UInt32)) := fun h => h2 (UInt32.le_iff_toNat_le.mp h)
            refine ⟨dp, fun k => by dsimp only [s6a_do]; simp only [h2_nu, decide_false, Bool.false_eq_true, ↓reduceIte], by intro k hk end_i; simp [h2]⟩
        obtain ⟨dp_a, hdpa_cps, hdpa_iff⟩ := hsub1
        -- Step 2: special counter match + kl + 1
        have hsub2 : ∃ dp_b : Vector Mask 129,
            s6b_do dp_a = .ok (0, none, dp_b, kl + 1) ∧
            ∀ k (hk : k < 129) end_i, maskHas (dp_b[k]'hk) end_i ↔
              maskHas (dp_a[k]'hk) end_i ∨
              (pk.has_val = true ∧ j.toNat + kl.toNat < surface.size ∧ k = j.toNat + kl.toNat + 1 ∧
               ∃ i, maskHas mask i ∧ specSpecialCounter pk.val.toNat (surface[j.toNat + kl.toNat]!).toNat reading i end_i) := by
          by_cases hsc : pk.has_val = true ∧ j.toNat + kl.toNat < surface.size
          · have hlt_u : j + kl < n := UInt32.lt_iff_toNat_lt.mpr (by omega)
            have hlt_s : j.toNat + kl.toNat < surface.size := hsc.2
            have hbs : surface[j.toNat + kl.toNat]! = surface[j.toNat + kl.toNat]'hlt_s := by simp [hlt_s]
            obtain ⟨mc, hmc_eq, hmc_step⟩ := match_special_counter_spec mask pk.val (surface[j.toNat + kl.toNat]'hlt_s) reading hrm
            have hjk1_add : (j + kl).toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
            have hjk1_to : ((j + kl) + (1 : UInt32)).toNat = j.toNat + kl.toNat + 1 := by rw [u32_add_toNat hjk1_add, hjk_to]; rfl
            obtain ⟨dp_b, hdpb_cps, hdpb_iff⟩ := dp_or_mask_cps dp_a ((j + kl) + 1) (by omega) mc
            refine ⟨dp_b, ?_, ?_⟩
            · dsimp only [s6b_do]
              simp only [hsc.1, ↓reduceIte, bind, Except.bind, pure, Except.pure, u32_add_ok hjk_add, hlt_u, decide_true,
                hjk_to, aget_ok_val surface (j.toNat + kl.toNat) hlt_s, hmc_eq, u32_add_ok hjk1_add]
              have h := hdpb_cps (fun dp_out => do let t ← raven_add_u32 kl (1 : UInt32); pure (0, (none : Option Bool), dp_out, t))
              simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hkl1_add] at h ⊢
              exact h
            · intro k hk end_i
              rw [hdpb_iff k hk end_i, hmc_step end_i, hjk1_to, hbs]; simp [hsc.1, hsc.2]
          · have ht227 : (if pk.has_val = true then (do let x226 ← raven_add_u32 j kl; pure (decide (x226 < n))) else pure false) = .ok false := by
              cases hhv : pk.has_val with
              | false => simp [pure, Except.pure]
              | true =>
                have hng : ¬ (j + kl < n) := fun h => hsc ⟨hhv, by have := UInt32.lt_iff_toNat_lt.mp h; omega⟩
                simp [u32_add_ok hjk_add, hng, bind, Except.bind, pure, Except.pure]
            refine ⟨dp_a, ?_, ?_⟩
            · dsimp only [s6b_do]
              refine (bind_eq _ _ _ ht227).trans ?_
              rw [ite_f (by decide)]
              simp only [bind, Except.bind, pure, Except.pure, u32_add_ok hkl1_add]
            · intro k hk end_i; constructor
              · intro h; exact Or.inl h
              · rintro (h | ⟨a, b, _⟩); exact h; exact False.elim (hsc ⟨a, b⟩)
        obtain ⟨dp_b, hdpb_eq, hdpb_iff⟩ := hsub2
        refine ⟨dp_b, ?_, ?_⟩
        · have hpre6 : verify_reading__loop6_body reading surface n dp j mask max_kl kl = s6a_do dp s6b_do := by
            unfold verify_reading__loop6_body
            refine (bind_eq _ _ _ hpk').trans ?_
            rw [ite_t hok]
          exact hpre6.trans ((hdpa_cps s6b_do).trans hdpb_eq)
        · intro k hk end_i
          rw [hdpb_iff k hk end_i, hdpa_iff k hk end_i]; simp [or_assoc]
    obtain ⟨dp1, hbody, hdp1_iff⟩ := hstep_body
    have hdec : verify_reading__loop6_m reading surface n dp1 j mask max_kl (kl + 1) <
                verify_reading__loop6_m reading surface n dp j mask max_kl kl := by
      unfold verify_reading__loop6_m verify_reading__loop6_measure; simp only [pure, Except.pure, hkl1_to]; omega
    obtain ⟨dp', kl', hrec, hrec_iff⟩ := ih dp1 (kl + 1) (by omega) (by omega)
    refine ⟨dp', kl', ?_, ?_⟩
    · unfold verify_reading__loop6
      have hnn : ¬ ((((max_kl.toNat : Int) + 1) - (kl.toNat : Int)) < 0) := by omega
      have hltm : ((((max_kl.toNat : Int) + 1) - ((kl + 1).toNat : Int)) < (((max_kl.toNat : Int) + 1) - (kl.toNat : Int))) := by
        rw [hkl1_to]; omega
      simp only [hle_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
        bind, Except.bind, pure, Except.pure, hnn, hbody, hdec, hrec, verify_reading__loop6_measure, hltm]
    · intro k hk end_i
      rw [hrec_iff k hk end_i, hdp1_iff k hk end_i, hkl1_to]
      constructor
      · rintro ((h | hcur) | ⟨l, h1, h2, hl⟩)
        · exact Or.inl h
        · exact Or.inr ⟨kl.toNat, Nat.le_refl _, by omega, by dsimp only; rw [hpk_def]; exact hcur⟩
        · exact Or.inr ⟨l, by omega, h2, hl⟩
      · rintro (h | ⟨l, h1, h2, hl⟩)
        · exact Or.inl (Or.inl h)
        · by_cases hlk : l = kl.toNat
          · subst hlk; exact Or.inl (Or.inr (by rw [← hpk_def]; exact hl))
          · exact Or.inr ⟨l, by omega, h2, hl⟩

private theorem verify_loop1_body_spec (reading surface dict_readings : Array UInt32)
    (dict_entries : Array Dict_Entry) (m n n_entries : UInt32) (dp : Vector Mask 129) (j : UInt32)
    (hrm : reading.size ≤ MAX_READING_RUNES.toNat)
    (hsn : surface.size ≤ MAX_SURFACE_RUNES.toNat)
    (hdr : dict_readings.size ≤ MAX_DICT_READINGS.toNat)
    (hde : dict_entries.size ≤ MAX_DICT_ENTRIES.toNat)
    (hm : m.toNat = reading.size) (hn : n.toNat = surface.size) (hne : n_entries.toNat = dict_entries.size)
    (hj : j.toNat < surface.size) :
    ∃ dp' : Vector Mask 129,
      verify_reading__loop1_body reading surface dict_readings dict_entries m n n_entries dp j =
        .ok (0, none, dp', j + 1) ∧
      ∀ k (hk : k < 129) end_i, maskHas (dp'[k]'hk) end_i ↔
        maskHas (dp[k]'hk) end_i ∨
        ∃ i, maskHas (dp[j.toNat]'(by have : MAX_SURFACE_RUNES.toNat = 128 := rfl; omega)) i ∧
          ValidPart reading surface dict_readings dict_entries j.toNat k i end_i := by
  have hrm64 : reading.size ≤ 64 := hrm
  have hsn128 : surface.size ≤ 128 := hsn
  have hj129 : j.toNat < 129 := by omega
  have hj1_add : j.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
  have hj1_to : (j + (1 : UInt32)).toNat = j.toNat + 1 := by rw [u32_add_toNat hj1_add]; rfl
  let mask : Mask := dp[j.toNat]'hj129
  by_cases hm0 : mask.lo = (0 : UInt64)
  · refine ⟨dp, ?_, ?_⟩
    · unfold verify_reading__loop1_body
      refine (bind_eq _ _ _ (vget_ok_val dp j.toNat hj129)).trans ?_
      rw [ite_t (by simp [mask, hm0])]
      refine (bind_eq _ _ _ (u32_add_ok hj1_add)).trans ?_
      rfl
    · intro k hk end_i; constructor
      · intro h; exact Or.inl h
      · rintro (h | ⟨i, hmi, hvp⟩)
        · exact h
        · exact False.elim (maskHas_lo_zero mask hm0 i (validPart_bounds hvp).2.2 hmi)
  · generalize hsj_def : surface[j.toNat]'hj = sj
    have haget_sj : raven_aget surface (j.toNat : Int) = .ok sj := by rw [← hsj_def]; exact aget_ok_val surface j.toNat hj
    have hbsj : surface[j.toNat]! = sj := by rw [← hsj_def]; simp [hj]
    -- Stage 1: T1 (loop2)
    obtain ⟨dp1, i1', hloop2, hdp1_iff⟩ :=
      verify_loop2_spec reading m j mask sj hm hrm64 (by omega) reading.size dp 0
        (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
    -- Stage 2: T2/T3 (loop3)
    obtain ⟨dp2, ei', hloop3, hdp2_iff⟩ :=
      verify_loop3_spec reading dict_readings dict_entries n n_entries j mask hrm hdr hde
        (by omega) hne dict_entries.size dp1 0
        (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
    -- Define Stages 3, 4, 5 in exact CPS form matching verify_reading__loop1_body (linear, zero blowup)
    let stage3_do (dp : Vector Mask 129) (k : Vector Mask 129 → Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32)) :
        Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32) := do
      let mut dp := dp
      if ((decide (sj = (37 : UInt32))) || (decide (sj = (65285 : UInt32)))) then
        let mut mp : Mask ← (_root_.Verify.advance_lit mask reading (173192992561 : UInt64) (5 : UInt32) false)
        let t43 ← (do let x42 ← (raven_add_u32 j (1 : UInt32)); pure (x42.toNat : Int))
        let _ ← raven_vget dp t43
        let t49 ← (do let x48 ← (do let x47 ← (do let x46 ← (do let x45 ← (raven_add_u32 j (1 : UInt32)); pure (x45.toNat : Int)); (raven_vget dp x46)); pure x47.lo); pure (x48 ||| mp.lo))
        dp := (← raven_vset dp t43 { (← raven_vget dp t43) with lo := t49 })
        let t51 ← (do let x50 ← (raven_add_u32 j (1 : UInt32)); pure (x50.toNat : Int))
        let _ ← raven_vget dp t51
        let t57 ← (do let x56 ← (do let x55 ← (do let x54 ← (do let x53 ← (raven_add_u32 j (1 : UInt32)); pure (x53.toNat : Int)); (raven_vget dp x54)); pure x55.hi); pure (x56 || mp.hi))
        dp := (← raven_vset dp t51 { (← raven_vget dp t51) with hi := t57 })
      else
        if ((decide (sj = (8451 : UInt32))) || (decide (sj = (176 : UInt32)))) then
          let mut md_19 : Mask ← (_root_.Verify.advance_lit mask reading (41 : UInt64) (1 : UInt32) false)
          let t59 ← (do let x58 ← (raven_add_u32 j (1 : UInt32)); pure (x58.toNat : Int))
          let _ ← raven_vget dp t59
          let t65 ← (do let x64 ← (do let x63 ← (do let x62 ← (do let x61 ← (raven_add_u32 j (1 : UInt32)); pure (x61.toNat : Int)); (raven_vget dp x62)); pure x63.lo); pure (x64 ||| md_19.lo))
          dp := (← raven_vset dp t59 { (← raven_vget dp t59) with lo := t65 })
          let t67 ← (do let x66 ← (raven_add_u32 j (1 : UInt32)); pure (x66.toNat : Int))
          let _ ← raven_vget dp t67
          let t73 ← (do let x72 ← (do let x71 ← (do let x70 ← (do let x69 ← (raven_add_u32 j (1 : UInt32)); pure (x69.toNat : Int)); (raven_vget dp x70)); pure x71.hi); pure (x72 || md_19.hi))
          dp := (← raven_vset dp t67 { (← raven_vget dp t67) with hi := t73 })
        else
          if (decide (sj = (12539 : UInt32))) then
            let mut mt : Mask ← (_root_.Verify.advance_lit mask reading (21286 : UInt64) (2 : UInt32) false)
            let mut mn : Mask ← (_root_.Verify.advance_lit mask reading (1292897066 : UInt64) (4 : UInt32) false)
            let t75 ← (do let x74 ← (raven_add_u32 j (1 : UInt32)); pure (x74.toNat : Int))
            let _ ← raven_vget dp t75
            let t82 ← (do let x81 ← (do let x80 ← (do let x79 ← (do let x78 ← (do let x77 ← (raven_add_u32 j (1 : UInt32)); pure (x77.toNat : Int)); (raven_vget dp x78)); pure x79.lo); pure (x80 ||| mt.lo)); pure (x81 ||| mn.lo))
            dp := (← raven_vset dp t75 { (← raven_vget dp t75) with lo := t82 })
            let t84 ← (do let x83 ← (raven_add_u32 j (1 : UInt32)); pure (x83.toNat : Int))
            let _ ← raven_vget dp t84
            let t91 ← (do let x90 ← (do let x89 ← (do let x88 ← (do let x87 ← (do let x86 ← (raven_add_u32 j (1 : UInt32)); pure (x86.toNat : Int)); (raven_vget dp x87)); pure x88.hi); pure (x89 || mt.hi)); pure (x90 || mn.hi))
            dp := (← raven_vset dp t84 { (← raven_vget dp t84) with hi := t91 })
      k dp
    -- Stage 3: unit symbols (%, ％, ℃, °, ・)
    have hstage3 : ∃ dp3 : Vector Mask 129,
        (∀ k, stage3_do dp2 k = k dp3) ∧
        ∀ k (hk : k < 129) end_i, maskHas (dp3[k]'hk) end_i ↔
          maskHas (dp2[k]'hk) end_i ∨
          (k = j.toNat + 1 ∧ ∃ i, maskHas mask i ∧
            (((sj.toNat = 0x25 ∨ sj.toNat = 0xFF05) ∧ specLit reading LIT_PAASENTO 5 false i end_i) ∨
             ((sj.toNat = 0x2103 ∨ sj.toNat = 0xB0) ∧ specLit reading LIT_DO 1 false i end_i) ∨
             (sj.toNat = 0x30FB ∧ (specLit reading LIT_TEN 2 false i end_i ∨ specLit reading LIT_NAKAGURO 4 false i end_i)))) := by
      have hpct_iff : ((decide (sj = (37 : UInt32)) || decide (sj = (65285 : UInt32))) = true) ↔
          (sj.toNat = 0x25 ∨ sj.toNat = 0xFF05) := by
        simp only [Bool.or_eq_true, decide_eq_true_eq, u32_eq_iff]; rfl
      have hdeg_iff : ((decide (sj = (8451 : UInt32)) || decide (sj = (176 : UInt32))) = true) ↔
          (sj.toNat = 0x2103 ∨ sj.toNat = 0xB0) := by
        simp only [Bool.or_eq_true, decide_eq_true_eq, u32_eq_iff]; rfl
      have hdot_iff : (sj = (12539 : UInt32)) ↔ sj.toNat = 0x30FB := u32_eq_const_iff sj 12539 (by decide)
      by_cases hpct : sj.toNat = 0x25 ∨ sj.toNat = 0xFF05
      · obtain ⟨mp, hmp_eq, hmp_step⟩ := advance_lit_spec mask reading LIT_PAASENTO 5 false hrm; dsimp only [LIT_PAASENTO] at hmp_eq
        obtain ⟨dp3, hdp3_cps, hdp3_iff⟩ := dp_or_mask_add1_cps dp2 j (by omega) mp
        refine ⟨dp3, fun k => ?_, ?_⟩
        · dsimp only [stage3_do]
          simp only [hpct_iff.mpr hpct, ↓reduceIte, bind, Except.bind, hmp_eq]
          have h := hdp3_cps k; simp only [bind, Except.bind] at h; exact h
        · intro k hk end_i; rw [hdp3_iff k hk end_i, hmp_step end_i]
          have hnd : ¬ (sj.toNat = 0x2103 ∨ sj.toNat = 0xB0) := by omega
          have hnt : sj.toNat ≠ 0x30FB := by omega
          simp [hpct, hnd, hnt]
      · have hpctf : (decide (sj = (37 : UInt32)) || decide (sj = (65285 : UInt32))) = false :=
          Bool.eq_false_iff.mpr (fun h => hpct (hpct_iff.mp h))
        by_cases hdeg : sj.toNat = 0x2103 ∨ sj.toNat = 0xB0
        · obtain ⟨md, hmd_eq, hmd_step⟩ := advance_lit_spec mask reading LIT_DO 1 false hrm; dsimp only [LIT_DO] at hmd_eq
          obtain ⟨dp3, hdp3_cps, hdp3_iff⟩ := dp_or_mask_add1_cps dp2 j (by omega) md
          refine ⟨dp3, fun k => ?_, ?_⟩
          · dsimp only [stage3_do]
            simp only [hpctf, Bool.false_eq_true, ↓reduceIte, hdeg_iff.mpr hdeg, bind, Except.bind, hmd_eq]
            have h := hdp3_cps k; simp only [bind, Except.bind] at h; exact h
          · intro k hk end_i; rw [hdp3_iff k hk end_i, hmd_step end_i]
            have hnt : sj.toNat ≠ 0x30FB := by omega
            simp [hpct, hdeg, hnt]
        · have hdegf : (decide (sj = (8451 : UInt32)) || decide (sj = (176 : UInt32))) = false :=
            Bool.eq_false_iff.mpr (fun h => hdeg (hdeg_iff.mp h))
          by_cases hdot : sj.toNat = 0x30FB
          · obtain ⟨mt, hmt_eq, hmt_step⟩ := advance_lit_spec mask reading LIT_TEN 2 false hrm; dsimp only [LIT_TEN] at hmt_eq
            obtain ⟨mn, hmn_eq, hmn_step⟩ := advance_lit_spec mask reading LIT_NAKAGURO 4 false hrm; dsimp only [LIT_NAKAGURO] at hmn_eq
            obtain ⟨dp3, hdp3_cps, hdp3_iff⟩ := dp_or2_mask_add1_cps dp2 j (by omega) mt mn
            refine ⟨dp3, fun k => ?_, ?_⟩
            · dsimp only [stage3_do]
              simp only [↓reduceIte, hdot_iff.mpr hdot, decide_true,
                bind, Except.bind, hmt_eq, hmn_eq]
              have h := hdp3_cps k; simp only [bind, Except.bind] at h; exact h
            · intro k hk end_i; rw [hdp3_iff k hk end_i, hmt_step end_i, hmn_step end_i]
              simp only [hpct, hdeg, false_and, false_or]
              simp only [hdot, true_and]
              constructor
              · rintro (h | ⟨rfl, ⟨i, hm', ht⟩ | ⟨i, hm', hn'⟩⟩)
                · exact Or.inl h
                · exact Or.inr ⟨rfl, i, hm', Or.inl ht⟩
                · exact Or.inr ⟨rfl, i, hm', Or.inr hn'⟩
              · rintro (h | ⟨rfl, i, hm', ht | hn'⟩)
                · exact Or.inl h
                · exact Or.inr ⟨rfl, Or.inl ⟨i, hm', ht⟩⟩
                · exact Or.inr ⟨rfl, Or.inr ⟨i, hm', hn'⟩⟩
          · have hdotf : sj ≠ (12539 : UInt32) := fun h => hdot (hdot_iff.mp h)
            refine ⟨dp2, fun k => by dsimp only [stage3_do]; simp only [hpctf, hdegf, hdotf, decide_false, Bool.false_eq_true, ↓reduceIte], ?_⟩
            intro k hk end_i; simp [hpct, hdeg, hdot]
    obtain ⟨dp3, hstage3_cps, hdp3_iff⟩ := hstage3
    -- Stage 4: T4a Arabic numerals
    have hprev_dig_eval :
        (if decide (j > (0 : UInt32)) = true then
          (do let x92 ← raven_sub_u32 j (1 : UInt32); let x94 ← raven_aget surface (x92.toNat : Int)
              let x95 ← digit_value x94 false; pure (decide (x95 ≠ (255 : UInt8))))
         else pure false) =
        .ok (decide (j.toNat > 0 ∧ specDigitVal (surface[j.toNat - 1]!) false ≠ 255)) := by
      by_cases hj0 : j.toNat > 0
      · have hj0_u : j > (0 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (0 : UInt32).toNat = 0 := rfl; omega)
        have hsub : (1 : UInt32).toNat ≤ j.toNat := by have : (1 : UInt32).toNat = 1 := rfl; omega
        have hsub_to : (j - (1 : UInt32)).toNat = j.toNat - 1 := by rw [u32_sub_toNat hsub]; rfl
        have hlt_p : j.toNat - 1 < surface.size := by omega
        have hbp : surface[j.toNat - 1]! = surface[j.toNat - 1]'hlt_p := by simp [hlt_p]
        have hdv := digit_value_spec (surface[j.toNat - 1]'hlt_p) false
        have hne_iff : (UInt8.ofNat (specDigitVal (surface[j.toNat - 1]'hlt_p) false) ≠ (255 : UInt8)) ↔
            specDigitVal (surface[j.toNat - 1]!) false ≠ 255 := by
          rw [hbp]; exact ⟨fun h eq => h (u8_eq (by rw [hdv.2, eq]; rfl)), fun h eq => h (by rw [← hdv.2, eq]; rfl)⟩
        simp only [hj0_u, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure,
          u32_sub_ok hsub, hsub_to, aget_ok_val surface (j.toNat - 1) hlt_p, hdv.1, hj0, true_and, Except.ok.injEq]
        by_cases hd : specDigitVal (surface[j.toNat - 1]!) false ≠ 255 <;> simp [hne_iff, hd]
      · have hj0_nu : ¬ (j > (0 : UInt32)) := fun h => hj0 (by have := UInt32.lt_iff_toNat_lt.mp h; have : (0 : UInt32).toNat = 0 := rfl; omega)
        simp [hj0_nu, hj0, pure, Except.pure]
    have hsj_dig := digit_value_spec sj false
    have hsj_dig_iff : (UInt8.ofNat (specDigitVal sj false) ≠ (255 : UInt8)) ↔ specDigitVal sj false ≠ 255 :=
      ⟨fun h eq => h (u8_eq (by rw [hsj_dig.2, eq]; rfl)), fun h eq => h (by rw [← hsj_dig.2, eq]; rfl)⟩
    let stage4_do (dp : Vector Mask 129) (k : Vector Mask 129 → Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32)) :
        Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32) := do
      let mut dp := dp
      let mut prev_is_dig : Bool := false
      let t96 ← (if (decide (j > (0 : UInt32))) then (do let x95 ← (do let x94 ← (do let x93 ← (do let x92 ← (raven_sub_u32 j (1 : UInt32)); pure (x92.toNat : Int)); (raven_aget surface x93)); (_root_.Verify.digit_value x94 false)); pure (decide (x95 ≠ (255 : UInt8)))) else pure false)
      if t96 then
        prev_is_dig := true
      let t99 ← (do let x98 ← (do let x97 ← (_root_.Verify.digit_value sj false); pure (decide (x97 ≠ (255 : UInt8)))); pure (x98 && (!prev_is_dig)))
      if t99 then
        let mut non_prot : Mask := ({ lo := (0 : UInt64), hi := false } : Mask)
        let mut ip : UInt32 := (0 : UInt32)
        let t106 ← verify_reading__loop4 reading m mask non_prot ip
        non_prot := t106.2.1
        ip := t106.2.2
        if (decide (non_prot.lo ≠ (0 : UInt64))) then
          let mut p1 : Parsed_Num ← (_root_.Verify.parse_arabic_int surface j true)
          if ((p1.ok && (decide (p1.end_pos > j))) && (decide (p1.end_pos ≤ n))) then
            let mut m_int : Mask ← (_root_.Verify.match_japanese_integer non_prot p1.val p1.has_val surface j p1.n_digits false reading)
            let t107 := (p1.end_pos.toNat : Int)
            let _ ← raven_vget dp t107
            let t111 ← (do let x110 ← (do let x109 ← (raven_vget dp (p1.end_pos.toNat : Int)); pure x109.lo); pure (x110 ||| m_int.lo))
            dp := (← raven_vset dp t107 { (← raven_vget dp t107) with lo := t111 })
            let t112 := (p1.end_pos.toNat : Int)
            let _ ← raven_vget dp t112
            let t116 ← (do let x115 ← (do let x114 ← (raven_vget dp (p1.end_pos.toNat : Int)); pure x114.hi); pure (x115 || m_int.hi))
            dp := (← raven_vset dp t112 { (← raven_vget dp t112) with hi := t116 })
            if (p1.has_val && (decide (p1.end_pos < n))) then
              let mut mc : Mask ← (do let x117 ← (raven_aget surface (p1.end_pos.toNat : Int)); (_root_.Verify.match_special_counter non_prot p1.val x117 reading))
              let t119 ← (do let x118 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x118.toNat : Int))
              let _ ← raven_vget dp t119
              let t125 ← (do let x124 ← (do let x123 ← (do let x122 ← (do let x121 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x121.toNat : Int)); (raven_vget dp x122)); pure x123.lo); pure (x124 ||| mc.lo))
              dp := (← raven_vset dp t119 { (← raven_vget dp t119) with lo := t125 })
              let t127 ← (do let x126 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x126.toNat : Int))
              let _ ← raven_vget dp t127
              let t133 ← (do let x132 ← (do let x131 ← (do let x130 ← (do let x129 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x129.toNat : Int)); (raven_vget dp x130)); pure x131.hi); pure (x132 || mc.hi))
              dp := (← raven_vset dp t127 { (← raven_vget dp t127) with hi := t133 })
            let t135 ← (if (p1.has_val && (decide (m_int.lo ≠ (0 : UInt64)))) then (do let x134 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (decide (x134 < n))) else pure false)
            if t135 then
              let mut sep : UInt32 ← (raven_aget surface (p1.end_pos.toNat : Int))
              let t140 ← (if (((decide (sep = (46 : UInt32))) || (decide (sep = (65294 : UInt32)))) || (decide (sep = (12539 : UInt32)))) then (do let x139 ← (do let x138 ← (do let x137 ← (do let x136 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x136.toNat : Int)); (raven_aget surface x137)); (_root_.Verify.digit_value x138 false)); pure (decide (x139 ≠ (255 : UInt8)))) else pure false)
              if t140 then
                let mut p2 : Parsed_Num ← (do let x141 ← (raven_add_u32 p1.end_pos (1 : UInt32)); (_root_.Verify.parse_arabic_int surface x141 false))
                let t144 ← (do let x143 ← (if (p2.ok && (decide (p2.n_digits > (0 : UInt32)))) then (do let x142 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (decide (p2.end_pos > x142))) else pure false); pure (x143 && (decide (p2.end_pos ≤ n))))
                if t144 then
                  let mut mt_31 : Mask ← (_root_.Verify.advance_lit m_int reading (21286 : UInt64) (2 : UInt32) false)
                  let mut mp_32 : Mask ← (_root_.Verify.advance_lit m_int reading (676529213 : UInt64) (4 : UInt32) false)
                  let mut m_dot : Mask := ({ lo := (mt_31.lo ||| mp_32.lo), hi := (mt_31.hi || mp_32.hi) } : Mask)
                  let mut m_frac : Mask ← (do let x145 ← (raven_add_u32 p1.end_pos (1 : UInt32)); (_root_.Verify.match_japanese_integer m_dot (0 : UInt64) false surface x145 p2.n_digits false reading))
                  let t146 := (p2.end_pos.toNat : Int)
                  let _ ← raven_vget dp t146
                  let t150 ← (do let x149 ← (do let x148 ← (raven_vget dp (p2.end_pos.toNat : Int)); pure x148.lo); pure (x149 ||| m_frac.lo))
                  dp := (← raven_vset dp t146 { (← raven_vget dp t146) with lo := t150 })
                  let t151 := (p2.end_pos.toNat : Int)
                  let _ ← raven_vget dp t151
                  let t155 ← (do let x154 ← (do let x153 ← (raven_vget dp (p2.end_pos.toNat : Int)); pure x153.hi); pure (x154 || m_frac.hi))
                  dp := (← raven_vset dp t151 { (← raven_vget dp t151) with hi := t155 })
            let t157 ← (do let x156 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (decide (x156 < n)))
            if t157 then
              let mut sep_35 : UInt32 ← (raven_aget surface (p1.end_pos.toNat : Int))
              let t162 ← (if ((decide (sep_35 = (47 : UInt32))) || (decide (sep_35 = (65295 : UInt32)))) then (do let x161 ← (do let x160 ← (do let x159 ← (do let x158 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x158.toNat : Int)); (raven_aget surface x159)); (_root_.Verify.digit_value x160 false)); pure (decide (x161 ≠ (255 : UInt8)))) else pure false)
              if t162 then
                let mut p2_36 : Parsed_Num ← (do let x163 ← (raven_add_u32 p1.end_pos (1 : UInt32)); (_root_.Verify.parse_arabic_int surface x163 true))
                let t166 ← (do let x165 ← (if p2_36.ok then (do let x164 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (decide (p2_36.end_pos > x164))) else pure false); pure (x165 && (decide (p2_36.end_pos ≤ n))))
                if t166 then
                  if (p1.has_val && p2_36.has_val) then
                    let mut m_den : Mask ← (_root_.Verify.match_japanese_integer non_prot p2_36.val true surface (0 : UInt32) (0 : UInt32) false reading)
                    let mut m_bun : Mask ← (_root_.Verify.advance_lit m_den reading (3035958 : UInt64) (3 : UInt32) false)
                    let mut m_num : Mask ← (_root_.Verify.match_japanese_integer m_bun p1.val true surface (0 : UInt32) (0 : UInt32) false reading)
                    let t167 := (p2_36.end_pos.toNat : Int)
                    let _ ← raven_vget dp t167
                    let t171 ← (do let x170 ← (do let x169 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x169.lo); pure (x170 ||| m_num.lo))
                    dp := (← raven_vset dp t167 { (← raven_vget dp t167) with lo := t171 })
                    let t172 := (p2_36.end_pos.toNat : Int)
                    let _ ← raven_vget dp t172
                    let t176 ← (do let x175 ← (do let x174 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x174.hi); pure (x175 || m_num.hi))
                    dp := (← raven_vset dp t172 { (← raven_vget dp t172) with hi := t176 })
                  if (decide (m_int.lo ≠ (0 : UInt64))) then
                    let mut m_sl : Mask ← (_root_.Verify.advance_lit m_int reading (296740931865 : UInt64) (5 : UInt32) false)
                    let mut m_rhs : Mask ← (do let x177 ← (raven_add_u32 p1.end_pos (1 : UInt32)); (_root_.Verify.match_japanese_integer m_sl p2_36.val p2_36.has_val surface x177 p2_36.n_digits false reading))
                    let t178 := (p2_36.end_pos.toNat : Int)
                    let _ ← raven_vget dp t178
                    let t182 ← (do let x181 ← (do let x180 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x180.lo); pure (x181 ||| m_rhs.lo))
                    dp := (← raven_vset dp t178 { (← raven_vget dp t178) with lo := t182 })
                    let t183 := (p2_36.end_pos.toNat : Int)
                    let _ ← raven_vget dp t183
                    let t187 ← (do let x186 ← (do let x185 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x185.hi); pure (x186 || m_rhs.hi))
                    dp := (← raven_vset dp t183 { (← raven_vget dp t183) with hi := t187 })
      k dp
    have hstage4 : ∃ dp4 : Vector Mask 129,
        (∀ k, stage4_do dp3 k = k dp4) ∧
        ∀ k (hk : k < 129) end_i, maskHas (dp4[k]'hk) end_i ↔
          maskHas (dp3[k]'hk) end_i ∨
          (specDigitVal sj false ≠ 255 ∧ ¬ (j.toNat > 0 ∧ specDigitVal (surface[j.toNat - 1]!) false ≠ 255) ∧
           ∃ i, maskHas mask i ∧ i < reading.size ∧ i < 64 ∧ !isProtectedAscii (reading[i]!) = true ∧
           let p1 := specParseArabicInt surface j.toNat true
           p1.ok = true ∧ j.toNat < p1.end_pos.toNat ∧ p1.end_pos.toNat ≤ surface.size ∧
           ((k = p1.end_pos.toNat ∧
             specJapaneseInt p1.val.toNat p1.has_val surface j.toNat p1.n_digits.toNat false reading i end_i) ∨
            (p1.has_val = true ∧ p1.end_pos.toNat < surface.size ∧ k = p1.end_pos.toNat + 1 ∧
             specSpecialCounter p1.val.toNat (surface[p1.end_pos.toNat]!).toNat reading i end_i) ∨
            (p1.has_val = true ∧ p1.end_pos.toNat + 1 < surface.size ∧
             ((surface[p1.end_pos.toNat]!).toNat = 0x2E ∨ (surface[p1.end_pos.toNat]!).toNat = 0xFF0E ∨
              (surface[p1.end_pos.toNat]!).toNat = 0x30FB) ∧
             specDigitVal (surface[p1.end_pos.toNat + 1]!) false ≠ 255 ∧
             let p2 := specParseArabicInt surface (p1.end_pos.toNat + 1) false
             p2.ok = true ∧ p2.n_digits.toNat > 0 ∧ p2.end_pos.toNat > p1.end_pos.toNat + 1 ∧
             p2.end_pos.toNat ≤ surface.size ∧ k = p2.end_pos.toNat ∧
             relSeq (specJapaneseInt p1.val.toNat p1.has_val surface j.toNat p1.n_digits.toNat false reading)
               (relSeq (relOr (specLit reading LIT_TEN 2 false) (specLit reading LIT_POINTO 4 false))
                 (specJapaneseInt 0 false surface (p1.end_pos.toNat + 1) p2.n_digits.toNat false reading)) i end_i) ∨
            (p1.end_pos.toNat + 1 < surface.size ∧
             ((surface[p1.end_pos.toNat]!).toNat = 0x2F ∨ (surface[p1.end_pos.toNat]!).toNat = 0xFF0F) ∧
             specDigitVal (surface[p1.end_pos.toNat + 1]!) false ≠ 255 ∧
             let p2 := specParseArabicInt surface (p1.end_pos.toNat + 1) true
             p2.ok = true ∧ p2.end_pos.toNat > p1.end_pos.toNat + 1 ∧ p2.end_pos.toNat ≤ surface.size ∧
             k = p2.end_pos.toNat ∧
             ((p1.has_val = true ∧ p2.has_val = true ∧
               relSeq (specPositionalInt p2.val.toNat reading)
                 (relSeq (specLit reading LIT_BUNNO 3 false)
                   (specPositionalInt p1.val.toNat reading)) i end_i) ∨
              relSeq (specJapaneseInt p1.val.toNat p1.has_val surface j.toNat p1.n_digits.toNat false reading)
                (relSeq (specLit reading LIT_SURASSHU 5 false)
                  (specJapaneseInt p2.val.toNat p2.has_val surface (p1.end_pos.toNat + 1) p2.n_digits.toNat false reading)) i end_i)))) := by
      have hprev_mut : ∀ (b : Bool), (if b = true then true else false) = b := fun b => by cases b <;> rfl
      have hprev_eq : (if decide (j > (0 : UInt32)) = true then
            (do let x95 ← (do let x94 ← (do let x93 ← (do let x92 ← raven_sub_u32 j (1 : UInt32); pure (x92.toNat : Int)); raven_aget surface x93); digit_value x94 false); pure (decide (x95 ≠ (255 : UInt8))))
          else pure false) = .ok (decide (j.toNat > 0 ∧ specDigitVal (surface[j.toNat - 1]!) false ≠ 255)) := by
        by_cases hj0 : j.toNat > 0
        · have hj0_u : j > (0 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (0 : UInt32).toNat = 0 := rfl; omega)
          have hsub : (1 : UInt32).toNat ≤ j.toNat := by have : (1 : UInt32).toNat = 1 := rfl; omega
          have hsub_to : (j - (1 : UInt32)).toNat = j.toNat - 1 := by rw [u32_sub_toNat hsub]; rfl
          have hlt1 : j.toNat - 1 < surface.size := by omega
          have hb1 : surface[j.toNat - 1]! = surface[j.toNat - 1]'hlt1 := by simp [hlt1]
          have hdv := digit_value_spec (surface[j.toNat - 1]'hlt1) false
          have hne_iff : (UInt8.ofNat (specDigitVal (surface[j.toNat - 1]'hlt1) false) ≠ (255 : UInt8)) ↔
              specDigitVal (surface[j.toNat - 1]!) false ≠ 255 := by
            rw [hb1]; constructor <;> intro h heq
            · exact h (u8_eq (by rw [hdv.2, heq]; rfl))
            · exact h (by have := congrArg UInt8.toNat heq; rw [hdv.2] at this; exact this)
          simp only [hj0_u, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure,
            u32_sub_ok hsub, hsub_to, aget_ok_val surface (j.toNat - 1) hlt1, hdv.1,
            hj0, true_and, hne_iff]
        · have hj0_nu : ¬ (j > (0 : UInt32)) := fun h => hj0 (by have := UInt32.lt_iff_toNat_lt.mp h; have : (0 : UInt32).toNat = 0 := rfl; omega)
          simp [hj0_nu, hj0, pure, Except.pure]
      by_cases har : specDigitVal sj false ≠ 255 ∧ ¬ (j.toNat > 0 ∧ specDigitVal (surface[j.toNat - 1]!) false ≠ 255)
      · have h99_true : (do let x98 ← (do let x97 ← digit_value sj false; pure (decide (x97 ≠ (255 : UInt8)))); pure (x98 && !false)) = .ok true := by
          simp only [bind, Except.bind, pure, Except.pure, hsj_dig.1, hsj_dig_iff, har.1, ne_eq, not_false_eq_true, decide_true, Bool.not_false, Bool.and_self]
        obtain ⟨non_prot, ip', hloop4, hnp_hi, hnp_iff⟩ :=
          verify_loop4_spec reading m mask hm hrm64 reading.size { lo := 0, hi := false } 0
            (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega) rfl
        have hnp_clean : ∀ i, maskHas non_prot i ↔
            i < reading.size ∧ i < 64 ∧ maskHas mask i ∧ !isProtectedAscii (reading[i]!) = true := by
          intro i; rw [hnp_iff i]
          have hz0 : (0 : UInt32).toNat = 0 := rfl; rw [hz0]
          simp [maskHas_empty]
        by_cases hnp0 : non_prot.lo = (0 : UInt64)
        · refine ⟨dp3, fun k => ?_, ?_⟩
          · dsimp only [stage4_do]
            refine (bind_eq _ _ _ hprev_eq).trans ?_
            rw [ite_f (by simp [har.2])]
            refine (bind_eq _ _ _ h99_true).trans ?_
            rw [ite_t rfl]
            refine (bind_eq _ _ _ hloop4).trans ?_
            rw [ite_f (by simp [hnp0])]
          · intro k hk end_i; constructor
            · intro h; exact Or.inl h
            · rintro (h | ⟨_, _, i, hmi, hir, hi64, hnp_i, _⟩)
              · exact h
              · exact False.elim (maskHas_zero_all hnp0 hnp_hi i ((hnp_clean i).mpr ⟨hir, hi64, hmi, hnp_i⟩))
        · have hp1_eq := parse_arabic_int_spec surface j true hsn
          let p1 : Parsed_Num := specParseArabicInt surface j.toNat true
          by_cases hp1ok : p1.ok = true ∧ j.toNat < p1.end_pos.toNat ∧ p1.end_pos.toNat ≤ surface.size
          · have hp1_b : ((p1.ok && decide (p1.end_pos > j)) && decide (p1.end_pos ≤ n)) = true := by
              have h1 : p1.end_pos > j := UInt32.lt_iff_toNat_lt.mpr hp1ok.2.1
              have h2 : p1.end_pos ≤ n := UInt32.le_iff_toNat_le.mpr (by omega)
              simp [hp1ok.1, h1, h2]
            -- 4a: plain integer
            obtain ⟨m_int, hmint_eq, hmint_step⟩ :=
              match_japanese_integer_spec non_prot p1.val p1.has_val surface j p1.n_digits false reading hrm hsn
            obtain ⟨dpa1, hdpa1_cps, hdpa1_iff⟩ := dp_or_mask_cps dp3 p1.end_pos (by omega) m_int
            -- Define 4b, 4c, 4d in CPS form
            let s4b_do (dp : Vector Mask 129) (k : Vector Mask 129 → Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32)) :
                Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32) := do
              let mut dp := dp
              if (p1.has_val && (decide (p1.end_pos < n))) then
                let mut mc : Mask ← (do let x117 ← (raven_aget surface (p1.end_pos.toNat : Int)); (_root_.Verify.match_special_counter non_prot p1.val x117 reading))
                let t119 ← (do let x118 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x118.toNat : Int))
                let _ ← raven_vget dp t119
                let t125 ← (do let x124 ← (do let x123 ← (do let x122 ← (do let x121 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x121.toNat : Int)); (raven_vget dp x122)); pure x123.lo); pure (x124 ||| mc.lo))
                dp := (← raven_vset dp t119 { (← raven_vget dp t119) with lo := t125 })
                let t127 ← (do let x126 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x126.toNat : Int))
                let _ ← raven_vget dp t127
                let t133 ← (do let x132 ← (do let x131 ← (do let x130 ← (do let x129 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x129.toNat : Int)); (raven_vget dp x130)); pure x131.hi); pure (x132 || mc.hi))
                dp := (← raven_vset dp t127 { (← raven_vget dp t127) with hi := t133 })
              k dp
            -- 4b: special counter
            have hstep4b : ∃ dpa2 : Vector Mask 129,
                (∀ k, s4b_do dpa1 k = k dpa2) ∧
                ∀ k (hk : k < 129) end_i, maskHas (dpa2[k]'hk) end_i ↔
                  maskHas (dpa1[k]'hk) end_i ∨
                  (p1.has_val = true ∧ p1.end_pos.toNat < surface.size ∧ k = p1.end_pos.toNat + 1 ∧
                   ∃ i, maskHas non_prot i ∧ specSpecialCounter p1.val.toNat (surface[p1.end_pos.toNat]!).toNat reading i end_i) := by
              by_cases hsc : p1.has_val = true ∧ p1.end_pos.toNat < surface.size
              · have hlt_u : p1.end_pos < n := UInt32.lt_iff_toNat_lt.mpr (by omega)
                have hbp1 : surface[p1.end_pos.toNat]! = surface[p1.end_pos.toNat]'hsc.2 := by simp [hsc.2]
                obtain ⟨mc, hmc_eq, hmc_step⟩ := match_special_counter_spec non_prot p1.val (surface[p1.end_pos.toNat]'hsc.2) reading hrm
                obtain ⟨dpa2, hdpa2_cps, hdpa2_iff⟩ := dp_or_mask_add1_cps dpa1 p1.end_pos (by omega) mc
                refine ⟨dpa2, fun k => ?_, ?_⟩
                · dsimp only [s4b_do]
                  simp only [hsc.1, hlt_u, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind,
                    aget_ok_val surface p1.end_pos.toNat hsc.2, hmc_eq]
                  have h := hdpa2_cps k; simp only [bind, Except.bind] at h; exact h
                · intro k hk end_i; rw [hdpa2_iff k hk end_i, hmc_step end_i, hbp1]; simp [hsc.1, hsc.2]
              · have hscf : (p1.has_val && decide (p1.end_pos < n)) = false := by
                  apply Bool.eq_false_iff.mpr; intro ht; have hp := Bool.and_eq_true_iff.mp ht
                  exact hsc ⟨hp.1, by have := UInt32.lt_iff_toNat_lt.mp (of_decide_eq_true hp.2); omega⟩
                refine ⟨dpa1, fun k => by dsimp only [s4b_do]; simp only [hscf, Bool.false_eq_true, ↓reduceIte], ?_⟩
                intro k hk end_i; constructor
                · intro h; exact Or.inl h
                · rintro (h | ⟨a, b, _⟩); exact h; exact False.elim (hsc ⟨a, b⟩)
            obtain ⟨dpa2, hdpa2_cps, hdpa2_iff⟩ := hstep4b
            have hp11_add : p1.end_pos.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
            have hp11_to : (p1.end_pos + (1 : UInt32)).toNat = p1.end_pos.toNat + 1 := by rw [u32_add_toNat hp11_add]; rfl
            -- 4c: decimal
            let s4c_do (dp : Vector Mask 129) (k : Vector Mask 129 → Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32)) :
                Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32) := do
              let mut dp := dp
              let t135 ← (if (p1.has_val && (decide (m_int.lo ≠ (0 : UInt64)))) then (do let x134 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (decide (x134 < n))) else pure false)
              if t135 then
                let mut sep : UInt32 ← (raven_aget surface (p1.end_pos.toNat : Int))
                let t140 ← (if (((decide (sep = (46 : UInt32))) || (decide (sep = (65294 : UInt32)))) || (decide (sep = (12539 : UInt32)))) then (do let x139 ← (do let x138 ← (do let x137 ← (do let x136 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x136.toNat : Int)); (raven_aget surface x137)); (_root_.Verify.digit_value x138 false)); pure (decide (x139 ≠ (255 : UInt8)))) else pure false)
                if t140 then
                  let mut p2 : Parsed_Num ← (do let x141 ← (raven_add_u32 p1.end_pos (1 : UInt32)); (_root_.Verify.parse_arabic_int surface x141 false))
                  let t144 ← (do let x143 ← (if (p2.ok && (decide (p2.n_digits > (0 : UInt32)))) then (do let x142 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (decide (p2.end_pos > x142))) else pure false); pure (x143 && (decide (p2.end_pos ≤ n))))
                  if t144 then
                    let mut mt_31 : Mask ← (_root_.Verify.advance_lit m_int reading (21286 : UInt64) (2 : UInt32) false)
                    let mut mp_32 : Mask ← (_root_.Verify.advance_lit m_int reading (676529213 : UInt64) (4 : UInt32) false)
                    let mut m_dot : Mask := ({ lo := (mt_31.lo ||| mp_32.lo), hi := (mt_31.hi || mp_32.hi) } : Mask)
                    let mut m_frac : Mask ← (do let x145 ← (raven_add_u32 p1.end_pos (1 : UInt32)); (_root_.Verify.match_japanese_integer m_dot (0 : UInt64) false surface x145 p2.n_digits false reading))
                    let t146 := (p2.end_pos.toNat : Int)
                    let _ ← raven_vget dp t146
                    let t150 ← (do let x149 ← (do let x148 ← (raven_vget dp (p2.end_pos.toNat : Int)); pure x148.lo); pure (x149 ||| m_frac.lo))
                    dp := (← raven_vset dp t146 { (← raven_vget dp t146) with lo := t150 })
                    let t151 := (p2.end_pos.toNat : Int)
                    let _ ← raven_vget dp t151
                    let t155 ← (do let x154 ← (do let x153 ← (raven_vget dp (p2.end_pos.toNat : Int)); pure x153.hi); pure (x154 || m_frac.hi))
                    dp := (← raven_vset dp t151 { (← raven_vget dp t151) with hi := t155 })
              k dp
            have hstep4c : ∃ dpa3 : Vector Mask 129,
                (∀ k, s4c_do dpa2 k = k dpa3) ∧
                ∀ k (hk : k < 129) end_i, maskHas (dpa3[k]'hk) end_i ↔
                  maskHas (dpa2[k]'hk) end_i ∨
                  (p1.has_val = true ∧ p1.end_pos.toNat + 1 < surface.size ∧
                   ((surface[p1.end_pos.toNat]!).toNat = 0x2E ∨ (surface[p1.end_pos.toNat]!).toNat = 0xFF0E ∨
                    (surface[p1.end_pos.toNat]!).toNat = 0x30FB) ∧
                   specDigitVal (surface[p1.end_pos.toNat + 1]!) false ≠ 255 ∧
                   let p2 := specParseArabicInt surface (p1.end_pos.toNat + 1) false
                   p2.ok = true ∧ p2.n_digits.toNat > 0 ∧ p2.end_pos.toNat > p1.end_pos.toNat + 1 ∧
                   p2.end_pos.toNat ≤ surface.size ∧ k = p2.end_pos.toNat ∧
                   ∃ i, maskHas non_prot i ∧
                     relSeq (specJapaneseInt p1.val.toNat p1.has_val surface j.toNat p1.n_digits.toNat false reading)
                       (relSeq (relOr (specLit reading LIT_TEN 2 false) (specLit reading LIT_POINTO 4 false))
                         (specJapaneseInt 0 false surface (p1.end_pos.toNat + 1) p2.n_digits.toNat false reading)) i end_i) := by
              by_cases h135 : p1.has_val = true ∧ m_int.lo ≠ (0 : UInt64) ∧ p1.end_pos.toNat + 1 < surface.size
              · have hlt_p11 : p1.end_pos + (1 : UInt32) < n := UInt32.lt_iff_toNat_lt.mpr (by omega)
                have hlt_s0 : p1.end_pos.toNat < surface.size := by omega
                have hlt_s1 : p1.end_pos.toNat + 1 < surface.size := h135.2.2
                have hbs0 : surface[p1.end_pos.toNat]! = surface[p1.end_pos.toNat]'hlt_s0 := by simp [hlt_s0]
                have hbs1 : surface[p1.end_pos.toNat + 1]! = surface[p1.end_pos.toNat + 1]'hlt_s1 := by simp [hlt_s1]
                let sep := surface[p1.end_pos.toNat]'hlt_s0
                have hsep_iff : (((decide (sep = (46 : UInt32)) || decide (sep = (65294 : UInt32))) || decide (sep = (12539 : UInt32))) = true) ↔
                    (sep.toNat = 0x2E ∨ sep.toNat = 0xFF0E ∨ sep.toNat = 0x30FB) := by
                  simp only [Bool.or_eq_true, decide_eq_true_eq, u32_eq_iff, or_assoc]; rfl
                by_cases h140 : (sep.toNat = 0x2E ∨ sep.toNat = 0xFF0E ∨ sep.toNat = 0x30FB) ∧
                                specDigitVal (surface[p1.end_pos.toNat + 1]!) false ≠ 255
                · have hdv := digit_value_spec (surface[p1.end_pos.toNat + 1]'hlt_s1) false
                  have hdv_ne : UInt8.ofNat (specDigitVal (surface[p1.end_pos.toNat + 1]'hlt_s1) false) ≠ (255 : UInt8) := fun h => by
                    have := congrArg UInt8.toNat h; rw [hdv.2, ← hbs1] at this; exact h140.2 this
                  have hp2 := parse_arabic_int_spec surface (p1.end_pos + 1) false hsn
                  rw [hp11_to] at hp2
                  let p2 := specParseArabicInt surface (p1.end_pos.toNat + 1) false
                  by_cases h144 : p2.ok = true ∧ p2.n_digits.toNat > 0 ∧ p2.end_pos.toNat > p1.end_pos.toNat + 1 ∧ p2.end_pos.toNat ≤ surface.size
                  · have hnd_gt : p2.n_digits > (0 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (0 : UInt32).toNat = 0 := rfl; omega)
                    have hep_gt : p2.end_pos > p1.end_pos + (1 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by omega)
                    have hep_le : p2.end_pos ≤ n := UInt32.le_iff_toNat_le.mpr (by omega)
                    obtain ⟨mt, hmt_eq, hmt_step⟩ := advance_lit_spec m_int reading LIT_TEN 2 false hrm; dsimp only [LIT_TEN] at hmt_eq
                    obtain ⟨mp, hmp_eq, hmp_step⟩ := advance_lit_spec m_int reading LIT_POINTO 4 false hrm; dsimp only [LIT_POINTO] at hmp_eq
                    let m_dot : Mask := { lo := mt.lo ||| mp.lo, hi := mt.hi || mp.hi }
                    have hmdot_step := maskStep_or hmt_step hmp_step
                    obtain ⟨m_frac, hmf_eq, hmf_step⟩ :=
                      match_japanese_integer_spec m_dot 0 false surface (p1.end_pos + 1) p2.n_digits false reading hrm hsn
                    rw [hp11_to] at hmf_step
                    have hz64 : (0 : UInt64).toNat = 0 := rfl; rw [hz64] at hmf_step
                    have hseq_all := maskStep_seq hmint_step (maskStep_seq hmdot_step hmf_step)
                    obtain ⟨dpa3, hdpa3_cps, hdpa3_iff⟩ := dp_or_mask_cps dpa2 p2.end_pos (by omega) m_frac
                    refine ⟨dpa3, fun k => ?_, ?_⟩
                    · have ht135_ok : (if (p1.has_val && decide (m_int.lo ≠ (0 : UInt64))) = true then (do let x134 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (x134 < n))) else pure false) = .ok true := by
                        simp [bind, Except.bind, pure, Except.pure, h135.1, h135.2.1, u32_add_ok hp11_add, hlt_p11]
                      have ht140_ok : (if (((decide (sep = (46 : UInt32)) || decide (sep = (65294 : UInt32))) || decide (sep = (12539 : UInt32)))) = true then
                          (do let x139 ← (do let x138 ← (do let x137 ← (do let x136 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (x136.toNat : Int)); raven_aget surface x137); digit_value x138 false); pure (decide (x139 ≠ (255 : UInt8))))
                          else pure false) = .ok true := by
                        simp only [bind, Except.bind, pure, Except.pure, hsep_iff.mpr h140.1, ↓reduceIte,
                          u32_add_ok hp11_add, hp11_to, aget_ok_val surface (p1.end_pos.toNat + 1) hlt_s1,
                          hdv.1, hdv_ne, ne_eq, not_false_eq_true, decide_true]
                      have hp2_ok : (do let x141 ← raven_add_u32 p1.end_pos (1 : UInt32); parse_arabic_int surface x141 false) = .ok p2 := by
                        simp [bind, Except.bind, u32_add_ok hp11_add, hp2, p2]
                      have ht144_ok : (do let x143 ← (if (p2.ok && decide (p2.n_digits > (0 : UInt32))) = true then (do let x142 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (p2.end_pos > x142))) else pure false); pure (x143 && decide (p2.end_pos ≤ n))) = .ok true := by
                        simp [bind, Except.bind, pure, Except.pure, h144.1, hnd_gt, u32_add_ok hp11_add, hep_gt, hep_le]
                      have hmf_ok : (do let x145 ← raven_add_u32 p1.end_pos (1 : UInt32); match_japanese_integer m_dot (0 : UInt64) false surface x145 p2.n_digits false reading) = .ok m_frac := by
                        simp [bind, Except.bind, u32_add_ok hp11_add, hmf_eq]
                      dsimp only [s4c_do]
                      refine (bind_eq _ _ _ ht135_ok).trans ?_
                      rw [ite_t rfl]
                      refine (bind_eq _ _ _ (aget_ok_val surface p1.end_pos.toNat hlt_s0)).trans ?_
                      refine (bind_eq _ _ _ ht140_ok).trans ?_
                      rw [ite_t rfl]
                      refine (bind_eq _ _ _ hp2_ok).trans ?_
                      refine (bind_eq _ _ _ ht144_ok).trans ?_
                      rw [ite_t rfl]
                      refine (bind_eq _ _ _ hmt_eq).trans ?_
                      refine (bind_eq _ _ _ hmp_eq).trans ?_
                      refine (bind_eq _ _ _ hmf_ok).trans ?_
                      exact hdpa3_cps k
                    · intro k hk end_i
                      rw [hdpa3_iff k hk end_i, hseq_all end_i, hbs0]
                      dsimp only [sep] at h140
                      dsimp only [p2] at h144 ⊢
                      have h2_32 : (2 : UInt32).toNat = 2 := rfl
                      have h4_32 : (4 : UInt32).toNat = 4 := rfl
                      rw [h2_32, h4_32]
                      simp only [h135.1, h135.2.2, h140.1, eq_true h140.2, h144.1, h144.2.1, h144.2.2.1, h144.2.2.2, true_and]
                  · have ht144 :
                        (do let x143 ← (if p2.ok && decide (p2.n_digits > (0 : UInt32)) then (do let x142 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (p2.end_pos > x142))) else pure false)
                            pure (x143 && decide (p2.end_pos ≤ n))) = .ok false := by
                      by_cases h1 : p2.ok = true ∧ p2.n_digits.toNat > 0
                      · have hnd_gt : p2.n_digits > (0 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (0 : UInt32).toNat = 0 := rfl; omega)
                        simp only [h1.1, hnd_gt, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind,
                          u32_add_ok hp11_add, pure, Except.pure, Except.ok.injEq]
                        apply Bool.eq_false_iff.mpr; intro ht; have hpair := Bool.and_eq_true_iff.mp ht
                        have ha := UInt32.lt_iff_toNat_lt.mp (of_decide_eq_true hpair.1)
                        have hb := UInt32.le_iff_toNat_le.mp (of_decide_eq_true hpair.2)
                        exact h144 ⟨h1.1, h1.2, by omega, by omega⟩
                      · have hbf : (p2.ok && decide (p2.n_digits > (0 : UInt32))) = false := by
                          apply Bool.eq_false_iff.mpr; intro ht; have hpair := Bool.and_eq_true_iff.mp ht
                          have ha := UInt32.lt_iff_toNat_lt.mp (of_decide_eq_true hpair.2)
                          have : (0 : UInt32).toNat = 0 := rfl; exact h1 ⟨hpair.1, by omega⟩
                        simp [hbf, bind, Except.bind, pure, Except.pure]
                    refine ⟨dpa2, fun k => ?_, ?_⟩
                    · have ht135_ok : (if (p1.has_val && decide (m_int.lo ≠ (0 : UInt64))) = true then (do let x134 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (x134 < n))) else pure false) = .ok true := by
                        simp [bind, Except.bind, pure, Except.pure, h135.1, h135.2.1, u32_add_ok hp11_add, hlt_p11]
                      have ht140_ok : (if (((decide (sep = (46 : UInt32)) || decide (sep = (65294 : UInt32))) || decide (sep = (12539 : UInt32)))) = true then
                          (do let x139 ← (do let x138 ← (do let x137 ← (do let x136 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (x136.toNat : Int)); raven_aget surface x137); digit_value x138 false); pure (decide (x139 ≠ (255 : UInt8))))
                          else pure false) = .ok true := by
                        simp only [bind, Except.bind, pure, Except.pure, hsep_iff.mpr h140.1, ↓reduceIte,
                          u32_add_ok hp11_add, hp11_to, aget_ok_val surface (p1.end_pos.toNat + 1) hlt_s1,
                          hdv.1, hdv_ne, ne_eq, not_false_eq_true, decide_true]
                      have hp2_ok : (do let x141 ← raven_add_u32 p1.end_pos (1 : UInt32); parse_arabic_int surface x141 false) = .ok p2 := by
                        simp [bind, Except.bind, u32_add_ok hp11_add, hp2, p2]
                      dsimp only [s4c_do]
                      refine (bind_eq _ _ _ ht135_ok).trans ?_
                      rw [ite_t rfl]
                      refine (bind_eq _ _ _ (aget_ok_val surface p1.end_pos.toNat hlt_s0)).trans ?_
                      refine (bind_eq _ _ _ ht140_ok).trans ?_
                      rw [ite_t rfl]
                      refine (bind_eq _ _ _ hp2_ok).trans ?_
                      refine (bind_eq _ _ _ ht144).trans ?_
                      rw [ite_f (by decide)]
                    · intro k hk end_i; constructor
                      · intro h; exact Or.inl h
                      · rintro (h | ⟨_, _, _, _, a, b, c, d, _⟩); exact h; exact False.elim (h144 ⟨a, b, c, d⟩)
                · have ht140 :
                      (if (((decide (sep = (46 : UInt32)) || decide (sep = (65294 : UInt32))) || decide (sep = (12539 : UInt32)))) = true then
                        (do let x139 ← (do let x138 ← (do let x137 ← (do let x136 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (x136.toNat : Int)); raven_aget surface x137); digit_value x138 false); pure (decide (x139 ≠ (255 : UInt8))))
                       else pure false) = .ok false := by
                    by_cases hs : sep.toNat = 0x2E ∨ sep.toNat = 0xFF0E ∨ sep.toNat = 0x30FB
                    · have hdv := digit_value_spec (surface[p1.end_pos.toNat + 1]'hlt_s1) false
                      have h255 : specDigitVal (surface[p1.end_pos.toNat + 1]!) false = 255 := by
                        by_cases h : specDigitVal (surface[p1.end_pos.toNat + 1]!) false = 255
                        · exact h
                        · exact False.elim (h140 ⟨hs, h⟩)
                      have hdv_eq : UInt8.ofNat (specDigitVal (surface[p1.end_pos.toNat + 1]'hlt_s1) false) = (255 : UInt8) :=
                        u8_eq (by rw [hdv.2, ← hbs1, h255]; rfl)
                      simp only [hsep_iff.mpr hs, ↓reduceIte, bind, Except.bind, pure, Except.pure,
                        u32_add_ok hp11_add, hp11_to, aget_ok_val surface (p1.end_pos.toNat + 1) hlt_s1,
                        hdv.1, hdv_eq, ne_eq, not_true_eq_false, decide_false]
                    · have hsf : ((decide (sep = (46 : UInt32)) || decide (sep = (65294 : UInt32))) || decide (sep = (12539 : UInt32))) = false :=
                        Bool.eq_false_iff.mpr (fun ht => hs (hsep_iff.mp ht))
                      simp [hsf, pure, Except.pure]
                  refine ⟨dpa2, fun k => ?_, ?_⟩
                  · have ht135_ok : (if (p1.has_val && decide (m_int.lo ≠ (0 : UInt64))) = true then (do let x134 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (x134 < n))) else pure false) = .ok true := by
                      simp [bind, Except.bind, pure, Except.pure, h135.1, h135.2.1, u32_add_ok hp11_add, hlt_p11]
                    dsimp only [s4c_do]
                    refine (bind_eq _ _ _ ht135_ok).trans ?_
                    rw [ite_t rfl]
                    refine (bind_eq _ _ _ (aget_ok_val surface p1.end_pos.toNat hlt_s0)).trans ?_
                    refine (bind_eq _ _ _ ht140).trans ?_
                    rw [ite_f (by decide)]
                  · intro k hk end_i; constructor
                    · intro h; exact Or.inl h
                    · rintro (h | ⟨_, _, hs, hd, _⟩); exact h; rw [hbs0] at hs; exact False.elim (h140 ⟨hs, hd⟩)
              · have ht135 :
                    (if (p1.has_val && decide (m_int.lo ≠ (0 : UInt64))) = true then (do let x ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (x < n))) else pure false) = .ok false := by
                  by_cases h1 : p1.has_val = true ∧ m_int.lo ≠ (0 : UInt64)
                  · have hng : ¬ (p1.end_pos + (1 : UInt32) < n) := fun h =>
                      h135 ⟨h1.1, h1.2, by have := UInt32.lt_iff_toNat_lt.mp h; omega⟩
                    simp only [h1.1, h1.2, ne_eq, not_false_eq_true, decide_true, Bool.and_self, ↓reduceIte,
                      bind, Except.bind, pure, Except.pure, u32_add_ok hp11_add, hng, decide_false]
                  · have hbf : (p1.has_val && decide (m_int.lo ≠ (0 : UInt64))) = false := by
                      apply Bool.eq_false_iff.mpr; intro ht; have hpair := Bool.and_eq_true_iff.mp ht
                      exact h1 ⟨hpair.1, of_decide_eq_true hpair.2⟩
                    rw [hbf]; rfl
                refine ⟨dpa2, fun k => ?_, ?_⟩
                · dsimp only [s4c_do]
                  refine (bind_eq _ _ _ ht135).trans ?_
                  rw [ite_f (by decide)]
                · intro k hk end_i; constructor
                  · intro h; exact Or.inl h
                  · rintro (h | ⟨hhv, hlt1, _, _, _, _, _, _, _, i, hnp_i, m1, hji, m2, hsep, _⟩)
                    · exact h
                    · have hm1_in : maskHas m_int m1 := (hmint_step m1).mpr ⟨i, hnp_i, hji⟩
                      have hm1_64 : m1 < 64 := by rcases hsep with hl | hl <;> exact (specLit_dom hl).1
                      have hm_nz : m_int.lo ≠ (0 : UInt64) := fun hz => maskHas_lo_zero m_int hz m1 hm1_64 hm1_in
                      exact False.elim (h135 ⟨hhv, hm_nz, hlt1⟩)
            obtain ⟨dpa3, hdpa3_cps, hdpa3_iff⟩ := hstep4c
            -- 4d: fraction (ぶんの positional-only + すらっしゅ)
            let s4d_do (dp : Vector Mask 129) (k : Vector Mask 129 → Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32)) :
                Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32) := do
              let mut dp := dp
              let t157 ← (do let x156 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (decide (x156 < n)))
              if t157 then
                let mut sep_35 : UInt32 ← (raven_aget surface (p1.end_pos.toNat : Int))
                let t162 ← (if ((decide (sep_35 = (47 : UInt32))) || (decide (sep_35 = (65295 : UInt32)))) then (do let x161 ← (do let x160 ← (do let x159 ← (do let x158 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x158.toNat : Int)); (raven_aget surface x159)); (_root_.Verify.digit_value x160 false)); pure (decide (x161 ≠ (255 : UInt8)))) else pure false)
                if t162 then
                  let mut p2_36 : Parsed_Num ← (do let x163 ← (raven_add_u32 p1.end_pos (1 : UInt32)); (_root_.Verify.parse_arabic_int surface x163 true))
                  let t166 ← (do let x165 ← (if p2_36.ok then (do let x164 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (decide (p2_36.end_pos > x164))) else pure false); pure (x165 && (decide (p2_36.end_pos ≤ n))))
                  if t166 then
                    if (p1.has_val && p2_36.has_val) then
                      let mut m_den : Mask ← (_root_.Verify.match_japanese_integer non_prot p2_36.val true surface (0 : UInt32) (0 : UInt32) false reading)
                      let mut m_bun : Mask ← (_root_.Verify.advance_lit m_den reading (3035958 : UInt64) (3 : UInt32) false)
                      let mut m_num : Mask ← (_root_.Verify.match_japanese_integer m_bun p1.val true surface (0 : UInt32) (0 : UInt32) false reading)
                      let t167 := (p2_36.end_pos.toNat : Int)
                      let _ ← raven_vget dp t167
                      let t171 ← (do let x170 ← (do let x169 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x169.lo); pure (x170 ||| m_num.lo))
                      dp := (← raven_vset dp t167 { (← raven_vget dp t167) with lo := t171 })
                      let t172 := (p2_36.end_pos.toNat : Int)
                      let _ ← raven_vget dp t172
                      let t176 ← (do let x175 ← (do let x174 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x174.hi); pure (x175 || m_num.hi))
                      dp := (← raven_vset dp t172 { (← raven_vget dp t172) with hi := t176 })
                    if (decide (m_int.lo ≠ (0 : UInt64))) then
                      let mut m_sl : Mask ← (_root_.Verify.advance_lit m_int reading (296740931865 : UInt64) (5 : UInt32) false)
                      let mut m_rhs : Mask ← (do let x177 ← (raven_add_u32 p1.end_pos (1 : UInt32)); (_root_.Verify.match_japanese_integer m_sl p2_36.val p2_36.has_val surface x177 p2_36.n_digits false reading))
                      let t178 := (p2_36.end_pos.toNat : Int)
                      let _ ← raven_vget dp t178
                      let t182 ← (do let x181 ← (do let x180 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x180.lo); pure (x181 ||| m_rhs.lo))
                      dp := (← raven_vset dp t178 { (← raven_vget dp t178) with lo := t182 })
                      let t183 := (p2_36.end_pos.toNat : Int)
                      let _ ← raven_vget dp t183
                      let t187 ← (do let x186 ← (do let x185 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x185.hi); pure (x186 || m_rhs.hi))
                      dp := (← raven_vset dp t183 { (← raven_vget dp t183) with hi := t187 })
              k dp
            have hstep4d : ∃ dpa4 : Vector Mask 129,
                (∀ k, s4d_do dpa3 k = k dpa4) ∧
                ∀ k (hk : k < 129) end_i, maskHas (dpa4[k]'hk) end_i ↔
                  maskHas (dpa3[k]'hk) end_i ∨
                  (p1.end_pos.toNat + 1 < surface.size ∧
                   ((surface[p1.end_pos.toNat]!).toNat = 0x2F ∨ (surface[p1.end_pos.toNat]!).toNat = 0xFF0F) ∧
                   specDigitVal (surface[p1.end_pos.toNat + 1]!) false ≠ 255 ∧
                   let p2 := specParseArabicInt surface (p1.end_pos.toNat + 1) true
                   p2.ok = true ∧ p2.end_pos.toNat > p1.end_pos.toNat + 1 ∧ p2.end_pos.toNat ≤ surface.size ∧
                   k = p2.end_pos.toNat ∧
                   ∃ i, maskHas non_prot i ∧
                     ((p1.has_val = true ∧ p2.has_val = true ∧
                       relSeq (specPositionalInt p2.val.toNat reading)
                         (relSeq (specLit reading LIT_BUNNO 3 false)
                           (specPositionalInt p1.val.toNat reading)) i end_i) ∨
                      relSeq (specJapaneseInt p1.val.toNat p1.has_val surface j.toNat p1.n_digits.toNat false reading)
                        (relSeq (specLit reading LIT_SURASSHU 5 false)
                          (specJapaneseInt p2.val.toNat p2.has_val surface (p1.end_pos.toNat + 1) p2.n_digits.toNat false reading)) i end_i)) := by
              by_cases h157 : p1.end_pos.toNat + 1 < surface.size
              · have hlt_p11 : p1.end_pos + (1 : UInt32) < n := UInt32.lt_iff_toNat_lt.mpr (by omega)
                have hlt_s0 : p1.end_pos.toNat < surface.size := by omega
                have hbs0 : surface[p1.end_pos.toNat]! = surface[p1.end_pos.toNat]'hlt_s0 := by simp [hlt_s0]
                have hbs1 : surface[p1.end_pos.toNat + 1]! = surface[p1.end_pos.toNat + 1]'h157 := by simp [h157]
                let sep := surface[p1.end_pos.toNat]'hlt_s0
                have hsep_iff : ((decide (sep = (47 : UInt32)) || decide (sep = (65295 : UInt32))) = true) ↔
                    (sep.toNat = 0x2F ∨ sep.toNat = 0xFF0F) := by
                  simp only [Bool.or_eq_true, decide_eq_true_eq, u32_eq_iff]; rfl
                by_cases h162 : (sep.toNat = 0x2F ∨ sep.toNat = 0xFF0F) ∧
                                specDigitVal (surface[p1.end_pos.toNat + 1]!) false ≠ 255
                · have hdv := digit_value_spec (surface[p1.end_pos.toNat + 1]'h157) false
                  have hdv_ne : UInt8.ofNat (specDigitVal (surface[p1.end_pos.toNat + 1]'h157) false) ≠ (255 : UInt8) := fun h => by
                    have := congrArg UInt8.toNat h; rw [hdv.2, ← hbs1] at this; exact h162.2 this
                  have hp2 := parse_arabic_int_spec surface (p1.end_pos + 1) true hsn
                  rw [hp11_to] at hp2
                  let p2 := specParseArabicInt surface (p1.end_pos.toNat + 1) true
                  by_cases h166 : p2.ok = true ∧ p2.end_pos.toNat > p1.end_pos.toNat + 1 ∧ p2.end_pos.toNat ≤ surface.size
                  · have hep_gt : p2.end_pos > p1.end_pos + (1 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by omega)
                    have hep_le : p2.end_pos ≤ n := UInt32.le_iff_toNat_le.mpr (by omega)
                    -- Substep 4d1: ぶんの (positional only)
                    let sbun_do (dp : Vector Mask 129) (k : Vector Mask 129 → Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32)) :
                        Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32) := do
                      let mut dp := dp
                      if (p1.has_val && p2.has_val) then
                        let mut m_den : Mask ← (_root_.Verify.match_japanese_integer non_prot p2.val true surface (0 : UInt32) (0 : UInt32) false reading)
                        let mut m_bun : Mask ← (_root_.Verify.advance_lit m_den reading (3035958 : UInt64) (3 : UInt32) false)
                        let mut m_num : Mask ← (_root_.Verify.match_japanese_integer m_bun p1.val true surface (0 : UInt32) (0 : UInt32) false reading)
                        let t167 := (p2.end_pos.toNat : Int)
                        let _ ← raven_vget dp t167
                        let t171 ← (do let x170 ← (do let x169 ← (raven_vget dp (p2.end_pos.toNat : Int)); pure x169.lo); pure (x170 ||| m_num.lo))
                        dp := (← raven_vset dp t167 { (← raven_vget dp t167) with lo := t171 })
                        let t172 := (p2.end_pos.toNat : Int)
                        let _ ← raven_vget dp t172
                        let t176 ← (do let x175 ← (do let x174 ← (raven_vget dp (p2.end_pos.toNat : Int)); pure x174.hi); pure (x175 || m_num.hi))
                        dp := (← raven_vset dp t172 { (← raven_vget dp t172) with hi := t176 })
                      k dp
                    let ssl_do (dp : Vector Mask 129) (k : Vector Mask 129 → Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32)) :
                        Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32) := do
                      let mut dp := dp
                      if (decide (m_int.lo ≠ (0 : UInt64))) then
                        let mut m_sl : Mask ← (_root_.Verify.advance_lit m_int reading (296740931865 : UInt64) (5 : UInt32) false)
                        let mut m_rhs : Mask ← (do let x177 ← (raven_add_u32 p1.end_pos (1 : UInt32)); (_root_.Verify.match_japanese_integer m_sl p2.val p2.has_val surface x177 p2.n_digits false reading))
                        let t178 := (p2.end_pos.toNat : Int)
                        let _ ← raven_vget dp t178
                        let t182 ← (do let x181 ← (do let x180 ← (raven_vget dp (p2.end_pos.toNat : Int)); pure x180.lo); pure (x181 ||| m_rhs.lo))
                        dp := (← raven_vset dp t178 { (← raven_vget dp t178) with lo := t182 })
                        let t183 := (p2.end_pos.toNat : Int)
                        let _ ← raven_vget dp t183
                        let t187 ← (do let x186 ← (do let x185 ← (raven_vget dp (p2.end_pos.toNat : Int)); pure x185.hi); pure (x186 || m_rhs.hi))
                        dp := (← raven_vset dp t183 { (← raven_vget dp t183) with hi := t187 })
                      k dp
                    have hsub_bun : ∃ dpf1 : Vector Mask 129,
                        (∀ k, sbun_do dpa3 k = k dpf1) ∧
                        ∀ k (hk : k < 129) end_i, maskHas (dpf1[k]'hk) end_i ↔
                          maskHas (dpa3[k]'hk) end_i ∨
                          (k = p2.end_pos.toNat ∧ p1.has_val = true ∧ p2.has_val = true ∧
                           ∃ i, maskHas non_prot i ∧
                             relSeq (specPositionalInt p2.val.toNat reading)
                               (relSeq (specLit reading LIT_BUNNO 3 false)
                                 (specPositionalInt p1.val.toNat reading)) i end_i) := by
                      by_cases hhv : p1.has_val = true ∧ p2.has_val = true
                      · obtain ⟨m_den, hmd_eq, hmd_step⟩ := match_japanese_integer_positional_only non_prot p2.val surface reading hrm hsn
                        obtain ⟨m_bun, hmb_eq, hmb_step⟩ := advance_lit_spec m_den reading LIT_BUNNO 3 false hrm; dsimp only [LIT_BUNNO] at hmb_eq
                        obtain ⟨m_num, hmn_eq, hmn_step⟩ := match_japanese_integer_positional_only m_bun p1.val surface reading hrm hsn
                        have hseq := maskStep_seq hmd_step (maskStep_seq hmb_step hmn_step)
                        obtain ⟨dpf1, hdpf1_cps, hdpf1_iff⟩ := dp_or_mask_cps dpa3 p2.end_pos (by omega) m_num
                        refine ⟨dpf1, fun k => ?_, ?_⟩
                        · dsimp only [sbun_do]
                          simp only [hhv.1, hhv.2, Bool.and_self, ↓reduceIte, bind, Except.bind, hmd_eq, hmb_eq, hmn_eq]
                          have h := hdpf1_cps k; simp only [bind, Except.bind] at h; exact h
                        · intro k hk end_i; rw [hdpf1_iff k hk end_i, hseq end_i]; simp [hhv.1, hhv.2]
                      · have hhvf : (p1.has_val && p2.has_val) = false := by
                          apply Bool.eq_false_iff.mpr; intro ht; exact hhv (Bool.and_eq_true_iff.mp ht)
                        refine ⟨dpa3, fun k => by dsimp only [sbun_do]; simp only [hhvf, Bool.false_eq_true, ↓reduceIte], ?_⟩
                        intro k hk end_i; constructor
                        · intro h; exact Or.inl h
                        · rintro (h | ⟨_, a, b, _⟩); exact h; exact False.elim (hhv ⟨a, b⟩)
                    obtain ⟨dpf1, hdpf1_cps, hdpf1_iff⟩ := hsub_bun
                    -- Substep 4d2: すらっしゅ
                    have hsub_sl : ∃ dpf2 : Vector Mask 129,
                        (∀ k, ssl_do dpf1 k = k dpf2) ∧
                        ∀ k (hk : k < 129) end_i, maskHas (dpf2[k]'hk) end_i ↔
                          maskHas (dpf1[k]'hk) end_i ∨
                          (k = p2.end_pos.toNat ∧ ∃ i, maskHas non_prot i ∧
                            relSeq (specJapaneseInt p1.val.toNat p1.has_val surface j.toNat p1.n_digits.toNat false reading)
                              (relSeq (specLit reading LIT_SURASSHU 5 false)
                                (specJapaneseInt p2.val.toNat p2.has_val surface (p1.end_pos.toNat + 1) p2.n_digits.toNat false reading)) i end_i) := by
                      by_cases hml : m_int.lo ≠ (0 : UInt64)
                      · obtain ⟨m_sl, hmsl_eq, hmsl_step⟩ := advance_lit_spec m_int reading LIT_SURASSHU 5 false hrm; dsimp only [LIT_SURASSHU] at hmsl_eq
                        obtain ⟨m_rhs, hmr_eq, hmr_step⟩ :=
                          match_japanese_integer_spec m_sl p2.val p2.has_val surface (p1.end_pos + 1) p2.n_digits false reading hrm hsn
                        rw [hp11_to] at hmr_step
                        have hseq := maskStep_seq hmint_step (maskStep_seq hmsl_step hmr_step)
                        obtain ⟨dpf2, hdpf2_cps, hdpf2_iff⟩ := dp_or_mask_cps dpf1 p2.end_pos (by omega) m_rhs
                        refine ⟨dpf2, fun k => ?_, ?_⟩
                        · dsimp only [ssl_do]
                          simp only [hml, ne_eq, not_false_eq_true, decide_true, ↓reduceIte, bind, Except.bind,
                            u32_add_ok hp11_add, hmsl_eq, hmr_eq]
                          have h := hdpf2_cps k; simp only [bind, Except.bind] at h; exact h
                        · intro k hk end_i; rw [hdpf2_iff k hk end_i, hseq end_i]; rfl
                      · have hml0 : m_int.lo = (0 : UInt64) := Classical.byContradiction hml
                        refine ⟨dpf1, fun k => by dsimp only [ssl_do]; simp only [hml0, ne_eq, not_true_eq_false, decide_false, Bool.false_eq_true, ↓reduceIte], ?_⟩
                        intro k hk end_i; constructor
                        · intro h; exact Or.inl h
                        · rintro (h | ⟨_, i, hnp_i, m1, hji, m2, hsl, _⟩)
                          · exact h
                          · exact False.elim (maskHas_lo_zero m_int hml0 m1 (specLit_dom hsl).1 ((hmint_step m1).mpr ⟨i, hnp_i, hji⟩))
                    obtain ⟨dpf2, hdpf2_cps, hdpf2_iff⟩ := hsub_sl
                    refine ⟨dpf2, fun k => ?_, ?_⟩
                    · have ht157_ok : (do let x156 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (x156 < n))) = .ok true := by
                        simp [bind, Except.bind, pure, Except.pure, u32_add_ok hp11_add, hlt_p11]
                      have ht162_ok : (if (decide (sep = (47 : UInt32)) || decide (sep = (65295 : UInt32))) = true then
                          (do let x161 ← (do let x160 ← (do let x159 ← (do let x158 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (x158.toNat : Int)); raven_aget surface x159); digit_value x160 false); pure (decide (x161 ≠ (255 : UInt8))))
                          else pure false) = .ok true := by
                        simp only [bind, Except.bind, pure, Except.pure, hsep_iff.mpr h162.1, ↓reduceIte,
                          u32_add_ok hp11_add, hp11_to, aget_ok_val surface (p1.end_pos.toNat + 1) h157,
                          hdv.1, hdv_ne, ne_eq, not_false_eq_true, decide_true]
                      have hp2_ok : (do let x163 ← raven_add_u32 p1.end_pos (1 : UInt32); parse_arabic_int surface x163 true) = .ok p2 := by
                        simp [bind, Except.bind, u32_add_ok hp11_add, hp2, p2]
                      have ht166_ok : (do let x165 ← (if p2.ok = true then (do let x164 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (p2.end_pos > x164))) else pure false); pure (x165 && decide (p2.end_pos ≤ n))) = .ok true := by
                        simp [bind, Except.bind, pure, Except.pure, h166.1, u32_add_ok hp11_add, hep_gt, hep_le]
                      dsimp only [s4d_do]
                      refine (bind_eq _ _ _ ht157_ok).trans ?_
                      rw [ite_t rfl]
                      refine (bind_eq _ _ _ (aget_ok_val surface p1.end_pos.toNat hlt_s0)).trans ?_
                      refine (bind_eq _ _ _ ht162_ok).trans ?_
                      rw [ite_t rfl]
                      refine (bind_eq _ _ _ hp2_ok).trans ?_
                      refine (bind_eq _ _ _ ht166_ok).trans ?_
                      rw [ite_t rfl]
                      exact (hdpf1_cps (fun dp => ssl_do dp k)).trans (hdpf2_cps k)
                    · intro k hk end_i
                      rw [hdpf2_iff k hk end_i, hdpf1_iff k hk end_i, hbs0]
                      dsimp only [sep] at h162
                      dsimp only [p2] at h166
                      have h162_1 : (surface[p1.end_pos.toNat]'hlt_s0).toNat = 0x2F ∨ (surface[p1.end_pos.toNat]'hlt_s0).toNat = 0xFF0F := h162.1
                      have h162_2 : specDigitVal (surface[p1.end_pos.toNat + 1]!) false ≠ 255 := h162.2
                      simp only [h157, h162_1, eq_true h162_2, h166.1, h166.2.1, h166.2.2, true_and]
                      constructor
                      · rintro ((h | ⟨hk_eq, a, b, i, hnp_i, hb⟩) | ⟨hk_eq, i, hnp_i, hs⟩)
                        · exact Or.inl h
                        · exact Or.inr ⟨hk_eq, i, hnp_i, Or.inl ⟨a, b, hb⟩⟩
                        · exact Or.inr ⟨hk_eq, i, hnp_i, Or.inr hs⟩
                      · rintro (h | ⟨hk_eq, i, hnp_i, ⟨a, b, hb⟩ | hs⟩)
                        · exact Or.inl (Or.inl h)
                        · exact Or.inl (Or.inr ⟨hk_eq, a, b, i, hnp_i, hb⟩)
                        · exact Or.inr ⟨hk_eq, i, hnp_i, hs⟩
                  · have ht166 :
                        (do let x165 ← (if p2.ok then (do let x164 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (p2.end_pos > x164))) else pure false)
                            pure (x165 && decide (p2.end_pos ≤ n))) = .ok false := by
                      cases hok2 : p2.ok with
                      | false => simp [bind, Except.bind, pure, Except.pure]
                      | true =>
                        simp only [↓reduceIte, bind, Except.bind, u32_add_ok hp11_add, pure, Except.pure, Except.ok.injEq]
                        apply Bool.eq_false_iff.mpr; intro ht; have hpair := Bool.and_eq_true_iff.mp ht
                        have ha := UInt32.lt_iff_toNat_lt.mp (of_decide_eq_true hpair.1)
                        have hb := UInt32.le_iff_toNat_le.mp (of_decide_eq_true hpair.2)
                        exact h166 ⟨hok2, by omega, by omega⟩
                    refine ⟨dpa3, fun k => ?_, ?_⟩
                    · have ht157_ok : (do let x156 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (x156 < n))) = .ok true := by
                        simp [bind, Except.bind, pure, Except.pure, u32_add_ok hp11_add, hlt_p11]
                      have ht162_ok : (if (decide (sep = (47 : UInt32)) || decide (sep = (65295 : UInt32))) = true then
                          (do let x161 ← (do let x160 ← (do let x159 ← (do let x158 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (x158.toNat : Int)); raven_aget surface x159); digit_value x160 false); pure (decide (x161 ≠ (255 : UInt8))))
                          else pure false) = .ok true := by
                        simp only [bind, Except.bind, pure, Except.pure, hsep_iff.mpr h162.1, ↓reduceIte,
                          u32_add_ok hp11_add, hp11_to, aget_ok_val surface (p1.end_pos.toNat + 1) h157,
                          hdv.1, hdv_ne, ne_eq, not_false_eq_true, decide_true]
                      have hp2_ok : (do let x163 ← raven_add_u32 p1.end_pos (1 : UInt32); parse_arabic_int surface x163 true) = .ok p2 := by
                        simp [bind, Except.bind, u32_add_ok hp11_add, hp2, p2]
                      dsimp only [s4d_do]
                      refine (bind_eq _ _ _ ht157_ok).trans ?_
                      rw [ite_t rfl]
                      refine (bind_eq _ _ _ (aget_ok_val surface p1.end_pos.toNat hlt_s0)).trans ?_
                      refine (bind_eq _ _ _ ht162_ok).trans ?_
                      rw [ite_t rfl]
                      refine (bind_eq _ _ _ hp2_ok).trans ?_
                      refine (bind_eq _ _ _ ht166).trans ?_
                      rw [ite_f (by decide)]
                    · intro k hk end_i; constructor
                      · intro h; exact Or.inl h
                      · rintro (h | ⟨_, _, _, a, b, c, _⟩); exact h; exact False.elim (h166 ⟨a, b, c⟩)
                · have ht162 :
                      (if (decide (sep = (47 : UInt32)) || decide (sep = (65295 : UInt32))) = true then
                        (do let x161 ← (do let x160 ← (do let x159 ← (do let x158 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (x158.toNat : Int)); raven_aget surface x159); digit_value x160 false); pure (decide (x161 ≠ (255 : UInt8))))
                       else pure false) = .ok false := by
                    by_cases hs : sep.toNat = 0x2F ∨ sep.toNat = 0xFF0F
                    · have hdv := digit_value_spec (surface[p1.end_pos.toNat + 1]'h157) false
                      have h255 : specDigitVal (surface[p1.end_pos.toNat + 1]!) false = 255 := by
                        by_cases h : specDigitVal (surface[p1.end_pos.toNat + 1]!) false = 255
                        · exact h
                        · exact False.elim (h162 ⟨hs, h⟩)
                      have hdv_eq : UInt8.ofNat (specDigitVal (surface[p1.end_pos.toNat + 1]'h157) false) = (255 : UInt8) :=
                        u8_eq (by rw [hdv.2, ← hbs1, h255]; rfl)
                      simp only [hsep_iff.mpr hs, ↓reduceIte, bind, Except.bind, pure, Except.pure,
                        u32_add_ok hp11_add, hp11_to, aget_ok_val surface (p1.end_pos.toNat + 1) h157,
                        hdv.1, hdv_eq, ne_eq, not_true_eq_false, decide_false]
                    · have hsf : (decide (sep = (47 : UInt32)) || decide (sep = (65295 : UInt32))) = false :=
                        Bool.eq_false_iff.mpr (fun ht => hs (hsep_iff.mp ht))
                      simp [hsf, pure, Except.pure]
                  refine ⟨dpa3, fun k => ?_, ?_⟩
                  · have ht157_ok : (do let x156 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (x156 < n))) = .ok true := by
                      simp [bind, Except.bind, pure, Except.pure, u32_add_ok hp11_add, hlt_p11]
                    dsimp only [s4d_do]
                    refine (bind_eq _ _ _ ht157_ok).trans ?_
                    rw [ite_t rfl]
                    refine (bind_eq _ _ _ (aget_ok_val surface p1.end_pos.toNat hlt_s0)).trans ?_
                    refine (bind_eq _ _ _ ht162).trans ?_
                    rw [ite_f (by decide)]
                  · intro k hk end_i; constructor
                    · intro h; exact Or.inl h
                    · rintro (h | ⟨_, hs, hd, _⟩); exact h; rw [hbs0] at hs; exact False.elim (h162 ⟨hs, hd⟩)
              · have hng : ¬ (p1.end_pos + (1 : UInt32) < n) := fun h => h157 (by have := UInt32.lt_iff_toNat_lt.mp h; omega)
                have ht157_f : (do let x156 ← raven_add_u32 p1.end_pos (1 : UInt32); pure (decide (x156 < n))) = .ok false := by
                  simp [bind, Except.bind, pure, Except.pure, u32_add_ok hp11_add, hng]
                refine ⟨dpa3, fun k => by dsimp only [s4d_do]; refine (bind_eq _ _ _ ht157_f).trans ?_; rw [ite_f (by decide)], ?_⟩
                intro k hk end_i; constructor
                · intro h; exact Or.inl h
                · rintro (h | ⟨hlt1, _⟩); exact h; exact False.elim (h157 hlt1)
            obtain ⟨dpa4, hdpa4_cps, hdpa4_iff⟩ := hstep4d
            refine ⟨dpa4, fun k => ?_, ?_⟩
            · dsimp only [stage4_do]
              refine (bind_eq _ _ _ hprev_eq).trans ?_
              rw [ite_f (by simp [har.2])]
              refine (bind_eq _ _ _ h99_true).trans ?_
              rw [ite_t rfl]
              refine (bind_eq _ _ _ hloop4).trans ?_
              rw [ite_t (by simp [hnp0])]
              refine (bind_eq _ _ _ hp1_eq).trans ?_
              rw [ite_t hp1_b]
              refine (bind_eq _ _ _ hmint_eq).trans ?_
              exact (hdpa1_cps (fun dp => s4b_do dp (fun dp => s4c_do dp (fun dp => s4d_do dp k)))).trans
                ((hdpa2_cps (fun dp => s4c_do dp (fun dp => s4d_do dp k))).trans
                  ((hdpa3_cps (fun dp => s4d_do dp k)).trans (hdpa4_cps k)))
            · intro k hk end_i
              rw [hdpa4_iff k hk end_i, hdpa3_iff k hk end_i, hdpa2_iff k hk end_i, hdpa1_iff k hk end_i, hmint_step end_i]
              dsimp only [p1] at hp1ok
              simp only [har.1, har.2, ne_eq, not_false_eq_true, true_and, hp1ok.1, hp1ok.2.1, hp1ok.2.2]
              constructor
              · rintro ((((h | ⟨hk_eq, i, hnp_i, hji⟩) | ⟨a, b, hk_eq, i, hnp_i, hsc⟩) | ⟨a, b, c, d, e, f, g, hle, hk_eq, i, hnp_i, hdec⟩) | ⟨a, b, c, d, e, f, hk_eq, i, hnp_i, hfr⟩)
                · exact Or.inl h
                · obtain ⟨hir, hi64, hmi, hnp'⟩ := (hnp_clean i).mp hnp_i
                  exact Or.inr ⟨i, hmi, hir, hi64, hnp', Or.inl ⟨hk_eq, hji⟩⟩
                · obtain ⟨hir, hi64, hmi, hnp'⟩ := (hnp_clean i).mp hnp_i
                  exact Or.inr ⟨i, hmi, hir, hi64, hnp', Or.inr (Or.inl ⟨a, b, hk_eq, hsc⟩)⟩
                · obtain ⟨hir, hi64, hmi, hnp'⟩ := (hnp_clean i).mp hnp_i
                  exact Or.inr ⟨i, hmi, hir, hi64, hnp', Or.inr (Or.inr (Or.inl ⟨a, b, c, d, e, f, g, hle, hk_eq, hdec⟩))⟩
                · obtain ⟨hir, hi64, hmi, hnp'⟩ := (hnp_clean i).mp hnp_i
                  exact Or.inr ⟨i, hmi, hir, hi64, hnp', Or.inr (Or.inr (Or.inr ⟨a, b, c, d, e, f, hk_eq, hfr⟩))⟩
              · rintro (h | ⟨i, hmi, hir, hi64, hnp', hsub⟩)
                · exact Or.inl (Or.inl (Or.inl (Or.inl h)))
                · have hnp_i : maskHas non_prot i := (hnp_clean i).mpr ⟨hir, hi64, hmi, hnp'⟩
                  rcases hsub with ⟨hk_eq, hji⟩ | ⟨a, b, hk_eq, hsc⟩ | ⟨a, b, c, d, e, f, g, hle, hk_eq, hdec⟩ | ⟨a, b, c, d, e, f, hk_eq, hfr⟩
                  · exact Or.inl (Or.inl (Or.inl (Or.inr ⟨hk_eq, i, hnp_i, hji⟩)))
                  · exact Or.inl (Or.inl (Or.inr ⟨a, b, hk_eq, i, hnp_i, hsc⟩))
                  · exact Or.inl (Or.inr ⟨a, b, c, d, e, f, g, hle, hk_eq, i, hnp_i, hdec⟩)
                  · exact Or.inr ⟨a, b, c, d, e, f, hk_eq, i, hnp_i, hfr⟩
          · have hp1_f : ((p1.ok && decide (p1.end_pos > j)) && decide (p1.end_pos ≤ n)) = false := by
              apply Bool.eq_false_iff.mpr; intro ht
              have hpair1 := Bool.and_eq_true_iff.mp ht
              have hpair2 := Bool.and_eq_true_iff.mp hpair1.1
              exact hp1ok ⟨hpair2.1, UInt32.lt_iff_toNat_lt.mp (of_decide_eq_true hpair2.2),
                           by have := UInt32.le_iff_toNat_le.mp (of_decide_eq_true hpair1.2); omega⟩
            refine ⟨dp3, fun k => ?_, ?_⟩
            · dsimp only [stage4_do]
              refine (bind_eq _ _ _ hprev_eq).trans ?_
              rw [ite_f (by simp [har.2])]
              refine (bind_eq _ _ _ h99_true).trans ?_
              rw [ite_t rfl]
              refine (bind_eq _ _ _ hloop4).trans ?_
              rw [ite_t (by simp [hnp0])]
              refine (bind_eq _ _ _ hp1_eq).trans ?_
              dsimp only [p1] at hp1_f
              rw [ite_f (by simp [hp1_f])]
            · intro k hk end_i; constructor
              · intro h; exact Or.inl h
              · rintro (h | ⟨_, _, _, _, _, _, _, a, b, c, _⟩); exact h; exact False.elim (hp1ok ⟨a, b, c⟩)
      · refine ⟨dp3, fun k => ?_, ?_⟩
        · dsimp only [stage4_do]
          refine (bind_eq _ _ _ hprev_eq).trans ?_
          by_cases hpd : j.toNat > 0 ∧ specDigitVal (surface[j.toNat - 1]!) false ≠ 255
          · rw [ite_t (decide_eq_true hpd)]
            have h99_f : (do let x98 ← (do let x97 ← digit_value sj false; pure (decide (x97 ≠ (255 : UInt8)))); pure (x98 && !true)) = .ok false := by
              simp [bind, Except.bind, pure, Except.pure, hsj_dig.1]
            refine (bind_eq _ _ _ h99_f).trans ?_
            rw [ite_f (by decide)]
          · rw [ite_f (by simp [hpd])]
            have hnd : ¬ (specDigitVal sj false ≠ 255) := fun h => har ⟨h, hpd⟩
            have h99_f : (do let x98 ← (do let x97 ← digit_value sj false; pure (decide (x97 ≠ (255 : UInt8)))); pure (x98 && !false)) = .ok false := by
              simp [bind, Except.bind, pure, Except.pure, hsj_dig.1, hsj_dig_iff, hnd]
            refine (bind_eq _ _ _ h99_f).trans ?_
            rw [ite_f (by decide)]
        · intro k hk end_i; constructor
          · intro h; exact Or.inl h
          · rintro (h | ⟨a, b, _⟩); exact h; exact False.elim (har ⟨a, b⟩)
    obtain ⟨dp4, hstage4_cps, hdp4_iff⟩ := hstage4
    -- Stage 5: T4b Kanji numerals + final j + 1
    let stage5_do (dp : Vector Mask 129) : Except RavenFault (Nat × Option Bool × Vector Mask 129 × UInt32) := do
      let mut dp := dp
      let mut j := j
      let t195 ← (do let x194 ← (do let x193 ← (do let x192 ← (do let x191 ← (do let x190 ← (do let x189 ← (do let x188 ← (_root_.Verify.digit_value sj true); pure (decide (x188 ≠ (255 : UInt8)))); pure (x189 || (decide (sj = (21313 : UInt32))))); pure (x190 || (decide (sj = (30334 : UInt32))))); pure (x191 || (decide (sj = (21315 : UInt32))))); pure (x192 || (decide (sj = (19975 : UInt32))))); pure (x193 || (decide (sj = (20740 : UInt32))))); pure (x194 || (decide (sj = (20806 : UInt32)))))
      if t195 then
        let mut k_end : UInt32 := j
        let t209 ← verify_reading__loop5 surface n j k_end
        k_end := t209.2
        let mut max_kl : UInt32 ← (raven_sub_u32 k_end j)
        let mut kl : UInt32 := (1 : UInt32)
        let t252 ← verify_reading__loop6 reading surface n dp j mask max_kl kl
        dp := t252.2.1
        kl := t252.2.2
      let t253 ← (raven_add_u32 j (1 : UInt32))
      j := t253
      return (0, none, dp, j)
    have hstage5 : ∃ dp5 : Vector Mask 129,
        stage5_do dp4 = .ok (0, none, dp5, j + 1) ∧
        ∀ k (hk : k < 129) end_i, maskHas (dp5[k]'hk) end_i ↔
          maskHas (dp4[k]'hk) end_i ∨
          (isKanjiNumChar sj = true ∧
           let max_kl := specKanjiRunEnd surface j.toNat (surface.size - j.toNat) j.toNat - j.toNat
           ∃ l, 1 ≤ l ∧ l ≤ max_kl ∧
             let pk := specParseKanjiNumeral surface j.toNat l
             pk.ok = true ∧
             ((l ≥ 2 ∧ k = j.toNat + l ∧
               ∃ i, maskHas mask i ∧ specJapaneseInt pk.val.toNat pk.has_val surface j.toNat pk.n_digits.toNat true reading i end_i) ∨
              (pk.has_val = true ∧ j.toNat + l < surface.size ∧ k = j.toNat + l + 1 ∧
               ∃ i, maskHas mask i ∧ specSpecialCounter pk.val.toNat (surface[j.toNat + l]!).toNat reading i end_i))) := by
      by_cases hkn : isKanjiNumChar sj = true
      · obtain ⟨ke', hloop5, hke_eq, hke_ge, hke_le⟩ :=
          verify_loop5_spec surface n j hn hsn128 (by omega) (surface.size - j.toNat) j rfl (Nat.le_refl _) (by omega)
        have hsub_kl : j.toNat ≤ ke'.toNat := hke_ge
        have hmkl_to : (ke' - j).toNat = ke'.toNat - j.toNat := u32_sub_toNat hsub_kl
        obtain ⟨dp5, kl', hloop6, hdp5_iff⟩ :=
          verify_loop6_spec reading surface n j (ke' - j) mask hrm hsn hn (by omega)
            ((ke' - j).toNat + 1 - 1) dp4 1 (by have : (1 : UInt32).toNat = 1 := rfl; omega)
            (by have : (1 : UInt32).toNat = 1 := rfl; omega)
        refine ⟨dp5, ?_, ?_⟩
        · dsimp only [stage5_do]
          simp only [bind, Except.bind, pure, Except.pure, (digit_value_spec sj true).1,
            isKanjiNumChar_bool_or sj, hkn, ↓reduceIte, hloop5, u32_sub_ok hsub_kl, hloop6, u32_add_ok hj1_add]
        · intro k hk end_i
          rw [hdp5_iff k hk end_i, hmkl_to, hke_eq]
          have h1_32 : (1 : UInt32).toNat = 1 := rfl; rw [h1_32]; simp [hkn]
      · have hknf : isKanjiNumChar sj = false := Bool.eq_false_iff.mpr hkn
        refine ⟨dp4, ?_, by intro k hk end_i; simp [hkn]⟩
        dsimp only [stage5_do]
        simp only [bind, Except.bind, pure, Except.pure, (digit_value_spec sj true).1,
          isKanjiNumChar_bool_or sj, hknf, Bool.false_eq_true, ↓reduceIte, u32_add_ok hj1_add]
    obtain ⟨dp5, hstage5_eq, hdp5_iff⟩ := hstage5
    -- Combine stages 1..5 into loop1_body via CPS chaining (linear size, zero blowup!)
    refine ⟨dp5, ?_, ?_⟩
    · have hbody_prefix :
          verify_reading__loop1_body reading surface dict_readings dict_entries m n n_entries dp j =
          stage3_do dp2 (fun dp => stage4_do dp stage5_do) := by
        unfold verify_reading__loop1_body
        refine (bind_eq _ _ _ (vget_ok_val dp j.toNat hj129)).trans ?_
        rw [ite_f (by simp [mask, hm0])]
        refine (bind_eq _ _ _ haget_sj).trans ?_
        refine (bind_eq _ _ _ hloop2).trans ?_
        refine (bind_eq _ _ _ hloop3).trans ?_
        rfl
      exact hbody_prefix.trans ((hstage3_cps (fun dp => stage4_do dp stage5_do)).trans
        ((hstage4_cps stage5_do).trans hstage5_eq))
    · intro k hk end_i
      rw [hdp5_iff k hk end_i, hdp4_iff k hk end_i, hdp3_iff k hk end_i, hdp2_iff k hk end_i, hdp1_iff k hk end_i]
      have hz32 : (0 : UInt32).toNat = 0 := rfl
      rw [hz32]
      unfold ValidPart
      simp only [hj, true_and, hbsj, hn]
      constructor
      · intro h
        rcases h with ((((h0 | ⟨rfl, p, _, hp1, hp2, hmp, rfl, hke⟩) | ⟨e, _, he1, hst, hlt, hle, rfl, i, hmi, hde'⟩) |
                         ⟨rfl, i, hmi, hu⟩) | ⟨hd1, hd2, i, hmi, hir, hi64, hnp, hp1a, hp1b, hp1c, ha4⟩) |
                      ⟨hkn, l, hl1, hl2, hpk_ok, hksub⟩
        · exact Or.inl h0
        · exact Or.inr ⟨p, hmp, Or.inl ⟨rfl, hp1, hp2, rfl, hke⟩⟩
        · exact Or.inr ⟨i, hmi, Or.inr (Or.inl ⟨e, he1, hst, hlt, hle, rfl, hde'⟩)⟩
        · exact Or.inr ⟨i, hmi, Or.inr (Or.inr (Or.inl ⟨rfl, hu⟩))⟩
        · exact Or.inr ⟨i, hmi, Or.inr (Or.inr (Or.inr (Or.inl ⟨hd1, hd2, hir, hi64, hnp, hp1a, hp1b, hp1c, ha4⟩)))⟩
        · rcases hksub with ⟨hl2', rfl, i, hmi, hji⟩ | ⟨hhv, hlt2, rfl, i, hmi, hsc⟩
          · exact Or.inr ⟨i, hmi, Or.inr (Or.inr (Or.inr (Or.inr ⟨hkn, l, hl1, hl2, hpk_ok, Or.inl ⟨hl2', rfl, hji⟩⟩)))⟩
          · exact Or.inr ⟨i, hmi, Or.inr (Or.inr (Or.inr (Or.inr ⟨hkn, l, hl1, hl2, hpk_ok, Or.inr ⟨hhv, hlt2, rfl, hsc⟩⟩)))⟩
      · rintro (h0 | ⟨i, hmi, hvp⟩)
        · exact Or.inl (Or.inl (Or.inl (Or.inl (Or.inl h0))))
        · rcases hvp with ⟨rfl, hp1, hp2, rfl, hke⟩ | ⟨e, he1, hst, hlt, hle, rfl, hde'⟩ | ⟨rfl, hu⟩ |
                          ⟨hd1, hd2, hir, hi64, hnp, hp1a, hp1b, hp1c, ha4⟩ | ⟨hkn, l, hl1, hl2, hpk_ok, hksub⟩
          · exact Or.inl (Or.inl (Or.inl (Or.inl (Or.inr ⟨rfl, i, Nat.zero_le _, hp1, hp2, hmi, rfl, hke⟩))))
          · exact Or.inl (Or.inl (Or.inl (Or.inr ⟨e, Nat.zero_le _, he1, hst, hlt, hle, rfl, i, hmi, hde'⟩)))
          · exact Or.inl (Or.inl (Or.inr ⟨rfl, i, hmi, hu⟩))
          · exact Or.inl (Or.inr ⟨hd1, hd2, i, hmi, hir, hi64, hnp, hp1a, hp1b, hp1c, ha4⟩)
          · rcases hksub with ⟨hl2', rfl, hji⟩ | ⟨hhv, hlt2, rfl, hsc⟩
            · exact Or.inr ⟨hkn, l, hl1, hl2, hpk_ok, Or.inl ⟨hl2', rfl, i, hmi, hji⟩⟩
            · exact Or.inr ⟨hkn, l, hl1, hl2, hpk_ok, Or.inr ⟨hhv, hlt2, rfl, i, hmi, hsc⟩⟩

/-- DP invariant at column `j`: columns `≤ j` hold exact `Decomp`, columns `> j` hold transitions from `< j`. -/
def dpInv (reading surface dict_readings : Array UInt32) (dict_entries : Array Dict_Entry)
    (dp : Vector Mask 129) (j : Nat) : Prop :=
  (∀ k (hk : k < 129), k ≤ j → ∀ i, maskHas (dp[k]'hk) i ↔ Decomp reading surface dict_readings dict_entries k i) ∧
  (∀ k (hk : k < 129), j < k → ∀ i, maskHas (dp[k]'hk) i ↔
    ∃ j0 < j, ∃ i0, Decomp reading surface dict_readings dict_entries j0 i0 ∧
      ValidPart reading surface dict_readings dict_entries j0 k i0 i)

private theorem verify_loop1_spec (reading surface dict_readings : Array UInt32)
    (dict_entries : Array Dict_Entry) (m n n_entries : UInt32)
    (hrm : reading.size ≤ MAX_READING_RUNES.toNat)
    (hsn : surface.size ≤ MAX_SURFACE_RUNES.toNat)
    (hdr : dict_readings.size ≤ MAX_DICT_READINGS.toNat)
    (hde : dict_entries.size ≤ MAX_DICT_ENTRIES.toNat)
    (hm : m.toNat = reading.size) (hn : n.toNat = surface.size) (hne : n_entries.toNat = dict_entries.size)
    (rem : Nat) (dp : Vector Mask 129) (j : UInt32)
    (hrem : surface.size - j.toNat = rem) (hj : j.toNat ≤ surface.size)
    (hinv : dpInv reading surface dict_readings dict_entries dp j.toNat) :
    ∃ dp' j', verify_reading__loop1 reading surface dict_readings dict_entries m n n_entries dp j =
        .ok (none, dp', j') ∧
      dpInv reading surface dict_readings dict_entries dp' surface.size := by
  have hsn128 : surface.size ≤ 128 := hsn
  induction rem generalizing dp j with
  | zero =>
    have hge : ¬ (j < n) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    have hjeq : j.toNat = surface.size := by omega
    refine ⟨dp, j, ?_, by rw [← hjeq]; exact hinv⟩
    unfold verify_reading__loop1; simp [hge, pure, Except.pure]
  | succ rem ih =>
    have hlt_s : j.toNat < surface.size := by omega
    have hlt_u : j < n := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hmcur : verify_reading__loop1_measure reading surface dict_readings dict_entries m n n_entries dp j =
        .ok ((n.toNat : Int) - (j.toNat : Int)) := rfl
    have hj1_add : j.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hj1_to : (j + (1 : UInt32)).toNat = j.toNat + 1 := by rw [u32_add_toNat hj1_add]; rfl
    obtain ⟨dp1, hbody, hdp1_iff⟩ :=
      verify_loop1_body_spec reading surface dict_readings dict_entries m n n_entries dp j
        hrm hsn hdr hde hm hn hne hlt_s
    have hinv1 : dpInv reading surface dict_readings dict_entries dp1 (j + 1).toNat := by
      rw [hj1_to]
      constructor
      · intro k hk hkle i
        rw [hdp1_iff k hk i]
        by_cases hkj : k ≤ j.toNat
        · rw [hinv.1 k hk hkj i]
          constructor
          · rintro (h | ⟨_, _, hvp⟩)
            · exact h
            · have := (validPart_bounds hvp).1; omega
          · intro h; exact Or.inl h
        · have hkeq : k = j.toNat + 1 := by omega
          rw [hinv.2 k hk (by omega) i]
          rw [decomp_succ_iff (by omega)]
          constructor
          · rintro (⟨j0, hj0, i0, hd, hvp⟩ | ⟨i0, hd, hvp⟩)
            · exact ⟨j0, by omega, i0, hd, hvp⟩
            · exact ⟨j.toNat, by omega, i0, (hinv.1 j.toNat (by omega) (Nat.le_refl _) i0).mp hd, hvp⟩
          · rintro ⟨j0, hj0, i0, hd, hvp⟩
            by_cases h0j : j0 = j.toNat
            · subst j0; exact Or.inr ⟨i0, (hinv.1 j.toNat (by omega) (Nat.le_refl _) i0).mpr hd, hvp⟩
            · exact Or.inl ⟨j0, by omega, i0, hd, hvp⟩
      · intro k hk hkgt i
        rw [hdp1_iff k hk i, hinv.2 k hk (by omega) i]
        constructor
        · rintro (⟨j0, hj0, i0, hd, hvp⟩ | ⟨i0, hmi, hvp⟩)
          · exact ⟨j0, by omega, i0, hd, hvp⟩
          · exact ⟨j.toNat, by omega, i0, (hinv.1 j.toNat (by omega) (Nat.le_refl _) i0).mp hmi, hvp⟩
        · rintro ⟨j0, hj0, i0, hd, hvp⟩
          by_cases h0j : j0 = j.toNat
          · subst j0; exact Or.inr ⟨i0, (hinv.1 j.toNat (by omega) (Nat.le_refl _) i0).mpr hd, hvp⟩
          · exact Or.inl ⟨j0, by omega, i0, hd, hvp⟩
    have hdec : verify_reading__loop1_m reading surface dict_readings dict_entries m n n_entries dp1 (j + 1) <
                verify_reading__loop1_m reading surface dict_readings dict_entries m n n_entries dp j := by
      unfold verify_reading__loop1_m verify_reading__loop1_measure; simp only [pure, Except.pure, hj1_to]; omega
    obtain ⟨dp', j', hrec, hinv'⟩ := ih dp1 (j + 1) (by omega) (by omega) hinv1
    refine ⟨dp', j', ?_, hinv'⟩
    unfold verify_reading__loop1
    have hnn : ¬ (((n.toNat : Int) - (j.toNat : Int)) < 0) := by omega
    have hltm : (((n.toNat : Int) - ((j + 1).toNat : Int)) < ((n.toNat : Int) - (j.toNat : Int))) := by
      rw [hj1_to]; omega
    simp only [hlt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte,
      bind, Except.bind, pure, Except.pure, hnn, hbody, hdec, hrec, verify_reading__loop1_measure, hltm]

private theorem dp_zero_vec_get (k : Nat) (hk : k < 129) :
    (Vector.replicate 129 ({ lo := 0, hi := false } : Mask))[k]'hk = { lo := 0, hi := false } := by
  simp

/-- Full specification of `verify_reading`: exact equivalence with valid codepoints, protected spans, and `Decomp`. -/
theorem verify_reading_spec (reading surface dict_readings : Array UInt32)
    (dict_entries : Array Dict_Entry)
    (hrm : reading.size ≤ MAX_READING_RUNES.toNat)
    (hsn : surface.size ≤ MAX_SURFACE_RUNES.toNat)
    (hdr : dict_readings.size ≤ MAX_DICT_READINGS.toNat)
    (hde : dict_entries.size ≤ MAX_DICT_ENTRIES.toNat) :
    ∃ b, verify_reading reading surface dict_readings dict_entries = .ok b ∧
      (b = true ↔
        0 < reading.size ∧ 0 < surface.size ∧
        specProtectedSpans reading surface ∧
        (∀ k (hk : k < surface.size), specValidSurfaceCodepoint (surface[k]'hk) = true) ∧
        Decomp reading surface dict_readings dict_entries surface.size reading.size) := by
  have hrm64 : reading.size ≤ 64 := hrm
  have hsn128 : surface.size ≤ 128 := hsn
  have hde4096 : dict_entries.size ≤ 4096 := hde
  have hm_ok := u32_len_ok (n := reading.size) (by omega)
  have hn_ok := u32_len_ok (n := surface.size) (by omega)
  have hne_ok := u32_len_ok (n := dict_entries.size) (by omega)
  generalize hm_def : UInt32.ofNat reading.size = m
  generalize hn_def : UInt32.ofNat surface.size = n
  generalize hne_def : UInt32.ofNat dict_entries.size = n_entries
  have hm_ok' : raven_len_u32 reading.size = .ok m := by rw [← hm_def]; exact hm_ok
  have hn_ok' : raven_len_u32 surface.size = .ok n := by rw [← hn_def]; exact hn_ok
  have hne_ok' : raven_len_u32 dict_entries.size = .ok n_entries := by rw [← hne_def]; exact hne_ok
  have hm_to : m.toNat = reading.size := by rw [← hm_def]; exact u32_ofNat_toNat (by omega)
  have hn_to : n.toNat = surface.size := by rw [← hn_def]; exact u32_ofNat_toNat (by omega)
  have hne_to : n_entries.toNat = dict_entries.size := by rw [← hne_def]; exact u32_ofNat_toNat (by omega)
  unfold verify_reading
  simp only [bind, Except.bind, pure, Except.pure, hm_ok', hn_ok']
  by_cases hempty : reading.size = 0 ∨ surface.size = 0
  · have hg : (((decide (m = (0 : UInt32)) || decide (m > (64 : UInt32))) || decide (n = (0 : UInt32))) || decide (n > (128 : UInt32))) = true := by
      rcases hempty with a | a
      · have : m = (0 : UInt32) := u32_eq (by rw [hm_to, a]; rfl); simp [this]
      · have : n = (0 : UInt32) := u32_eq (by rw [hn_to, a]; rfl); simp [this]
    refine ⟨false, by simp [hg], by simp; omega⟩
  · have hpos_r : 0 < reading.size := by omega
    have hpos_s : 0 < surface.size := by omega
    have hg : (((decide (m = (0 : UInt32)) || decide (m > (64 : UInt32))) || decide (n = (0 : UInt32))) || decide (n > (128 : UInt32))) = false := by
      apply Bool.eq_false_iff.mpr; intro ht
      simp only [Bool.or_eq_true, decide_eq_true_eq] at ht
      rcases ht with ((a | a) | a) | a
      · have := congrArg UInt32.toNat a; rw [hm_to] at this; exact hempty (Or.inl this)
      · have := UInt32.lt_iff_toNat_lt.mp a; have : (64 : UInt32).toNat = 64 := rfl; omega
      · have := congrArg UInt32.toNat a; rw [hn_to] at this; exact hempty (Or.inr this)
      · have := UInt32.lt_iff_toNat_lt.mp a; have : (128 : UInt32).toNat = 128 := rfl; omega
    simp only [hg, Bool.false_eq_true, ↓reduceIte]
    obtain ⟨b_prot, hprot_eq, hprot_iff⟩ := verify_protected_spans_spec reading surface hrm hsn
    simp only [hprot_eq]
    cases b_prot with
    | false =>
      have hnp : ¬ specProtectedSpans reading surface := fun h => Bool.false_ne_true (hprot_iff.mpr h)
      refine ⟨false, by simp, by simp [hnp]⟩
    | true =>
      have hp : specProtectedSpans reading surface := hprot_iff.mp rfl
      simp only [Bool.not_true, Bool.false_eq_true, ↓reduceIte]
      obtain ⟨r0, jc', hloop0, hiff0, hsf0⟩ :=
        verify_loop0_spec surface n hn_to hsn128 surface.size 0
          (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega)
      have hz32 : (0 : UInt32).toNat = 0 := rfl
      rw [hz32] at hiff0
      simp only [hloop0]
      cases r0 with
      | some b =>
        have hbf := hsf0 (by simp); injection hbf with hbf'; subst hbf'
        have hnv : ¬ (∀ k (hk : k < surface.size), specValidSurfaceCodepoint (surface[k]'hk) = true) := fun h => by
          have := hiff0.mpr (fun k _ hk => h k hk); simp at this
        refine ⟨false, by simp, by simp [hnv]⟩
      | none =>
        have hvalid : ∀ k (hk : k < surface.size), specValidSurfaceCodepoint (surface[k]'hk) = true :=
          fun k hk => hiff0.mp rfl k (Nat.zero_le _) hk
        simp only [hne_ok']
        -- Initialize DP table: dp0[0] = {1, false}, dp0[k > 0] = {0, false}
        let zvec : Vector Mask 129 := Vector.replicate 129 ({ lo := 0, hi := false } : Mask)
        let dp0 : Vector Mask 129 := zvec.set 0 { lo := 1, hi := false } (by decide)
        have hinv0 : dpInv reading surface dict_readings dict_entries dp0 0 := by
          constructor
          · intro k hk hkle i
            have hk0 : k = 0 := by omega
            subst hk0
            have hget : dp0[0]'(by decide) = { lo := 1, hi := false } := by simp [dp0]
            rw [hget, maskHas_init, decomp_zero_iff]
          · intro k hk hkgt i
            have hget : dp0[k]'hk = { lo := 0, hi := false } := by
              have h1 : dp0[k]'hk = zvec[k]'hk := by simp [dp0, show (0 : Nat) ≠ k by omega]
              rw [h1]; exact dp_zero_vec_get k hk
            rw [hget]; constructor
            · intro h; exact False.elim (maskHas_empty i h)
            · rintro ⟨j0, hj0, _⟩; omega
        obtain ⟨dp', j', hloop1, hinv_end⟩ :=
          verify_loop1_spec reading surface dict_readings dict_entries m n n_entries
            hrm hsn hdr hde hm_to hn_to hne_to surface.size dp0 0
            (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by have : (0 : UInt32).toNat = 0 := rfl; omega) hinv0
        have hn129 : surface.size < 129 := by omega
        have hdp_final := hinv_end.1 surface.size hn129 (Nat.le_refl _) reading.size
        have hvec_eq :
            (#v[({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask)] : Vector Mask 129) = zvec := rfl
        rw [hvec_eq]
        dsimp only [dp0] at hloop1
        simp only [hz32, vget_ok_val zvec 0 (by decide), vset_ok_val zvec 0 _ (by decide), hloop1]
        by_cases hm64 : reading.size < 64
        · have hm_u : m < (64 : UInt32) := UInt32.lt_iff_toNat_lt.mpr (by have : (64 : UInt32).toNat = 64 := rfl; omega)
          have hsh_m := shl_u64_one_ok reading.size hm64
          refine ⟨decide (((dp'[surface.size]'hn129).lo &&& UInt64.ofNat (2 ^ reading.size)) ≠ (0 : UInt64)), ?_, ?_⟩
          · simp only [hm_u, decide_true, ↓reduceIte, hn_to, hm_to, vget_ok_val dp' surface.size hn129,
              hsh_m.1]
          · simp only [decide_eq_true_eq, maskHas_lo_and_pow_iff (dp'[surface.size]'hn129) reading.size hm64, hdp_final]
            exact ⟨fun h => ⟨hpos_r, hpos_s, hp, hvalid, h⟩, fun h => h.2.2.2.2⟩
        · have hmeq64 : reading.size = 64 := by omega
          have hm_nu : ¬ (m < (64 : UInt32)) := fun h => by
            have := UInt32.lt_iff_toNat_lt.mp h; have : (64 : UInt32).toNat = 64 := rfl; omega
          refine ⟨(dp'[surface.size]'hn129).hi, ?_, ?_⟩
          · simp only [hm_nu, decide_false, Bool.false_eq_true, ↓reduceIte, hn_to, vget_ok_val dp' surface.size hn129]
          · have hhi_iff : (dp'[surface.size]'hn129).hi = true ↔ maskHas (dp'[surface.size]'hn129) 64 := by
              unfold maskHas; simp
            rw [hhi_iff, ← hmeq64, hdp_final]
            exact ⟨fun h => ⟨hpos_r, hpos_s, hp, hvalid, h⟩, fun h => h.2.2.2.2⟩

/-- High-level soundness theorem: any accepted surface has valid codepoints, keeps protected ASCII spans, and decomposes into parts whose readings cover `reading`. -/
theorem verify_reading_sound (reading surface dict_readings : Array UInt32)
    (dict_entries : Array Dict_Entry)
    (hrm : reading.size ≤ MAX_READING_RUNES.toNat)
    (hsn : surface.size ≤ MAX_SURFACE_RUNES.toNat)
    (hdr : dict_readings.size ≤ MAX_DICT_READINGS.toNat)
    (hde : dict_entries.size ≤ MAX_DICT_ENTRIES.toNat)
    (hacc : verify_reading reading surface dict_readings dict_entries = .ok true) :
    0 < reading.size ∧ 0 < surface.size ∧
    specProtectedSpans reading surface ∧
    (∀ k (hk : k < surface.size), specValidSurfaceCodepoint (surface[k]'hk) = true) ∧
    Decomp reading surface dict_readings dict_entries surface.size reading.size := by
  obtain ⟨b, hok, hiff⟩ := verify_reading_spec reading surface dict_readings dict_entries hrm hsn hdr hde
  rw [hacc] at hok; injection hok with heq; subst heq
  exact hiff.mp rfl

theorem verify_reading_ok (reading surface dict_readings : Array UInt32)
    (dict_entries : Array Dict_Entry)
    (hrm : reading.size ≤ MAX_READING_RUNES.toNat)
    (hsn : surface.size ≤ MAX_SURFACE_RUNES.toNat)
    (hdr : dict_readings.size ≤ MAX_DICT_READINGS.toNat)
    (hde : dict_entries.size ≤ MAX_DICT_ENTRIES.toNat) :
    verify_reading_no_fault reading surface dict_readings dict_entries := by
  obtain ⟨b, hok, _⟩ := verify_reading_spec reading surface dict_readings dict_entries hrm hsn hdr hde
  unfold verify_reading_no_fault; rw [hok]; rfl

theorem verify_reading_ok_witness :
    ∃ (reading surface dict_readings : Array UInt32) (dict_entries : Array Dict_Entry),
      ∃ (_ : reading.size ≤ MAX_READING_RUNES.toNat),
      ∃ (_ : surface.size ≤ MAX_SURFACE_RUNES.toNat),
      ∃ (_ : dict_readings.size ≤ MAX_DICT_READINGS.toNat),
      ∃ (_ : dict_entries.size ≤ MAX_DICT_ENTRIES.toNat), True :=
  ⟨#[], #[], #[], #[], by decide, by decide, by decide, by decide, trivial⟩

end Verify


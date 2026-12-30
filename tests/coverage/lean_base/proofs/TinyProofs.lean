import proofs.extracted.Tiny

namespace Tiny

private theorem add_ok {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    raven_add_u32 a b = .ok (a + b) := by
  unfold raven_add_u32
  simp [h]

private theorem len_ok {n : Nat} (h : n ≤ 4294967295) :
    raven_len_u32 n = .ok (UInt32.ofNat n) := by
  unfold raven_len_u32
  simp [h]

theorem inc_spec (x : UInt32) (hx : x.toNat < 1000) :
    inc x = .ok (if x < 100 then x + 1 else 100) := by
  unfold inc
  by_cases h : x < 100
  · have h1 : (1 : UInt32).toNat = 1 := by decide
    have ha : raven_add_u32 x 1 = .ok (x + 1) := add_ok (by omega)
    simp [h, ha]
  · simp [h, pure, Except.pure]

theorem inc_ok (x : UInt32) (hx : x.toNat < 1000) : inc_no_fault x := by
  unfold inc_no_fault
  rw [inc_spec x hx]
  rfl

theorem inc_ok_witness : ∃ (x : UInt32) (_ : x.toNat < 1000), True :=
  ⟨0, by decide, trivial⟩

theorem double_val_spec (xs : Array UInt8) (x : UInt32) (hs : xs.size < 1000) (hx : x.toNat < 1000) :
    double_val xs x = .ok (if xs.size > 0 then x + x else x + 1) := by
  unfold double_val
  have hl : raven_len_u32 xs.size = .ok (UInt32.ofNat xs.size) := len_ok (by omega)
  have hnt : (UInt32.ofNat xs.size).toNat = xs.size := by simp [UInt32.toNat_ofNat']; omega
  simp only [hl, bind, Except.bind]
  by_cases h : xs.size > 0
  · have hgt : UInt32.ofNat xs.size > (0 : UInt32) := by
      simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hnt]; exact h
    have ha : raven_add_u32 x x = .ok (x + x) := add_ok (by omega)
    simp [h, hgt, ha]
  · have hngt : ¬ (UInt32.ofNat xs.size > (0 : UInt32)) := by
      simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hnt]; exact h
    have h1 : (1 : UInt32).toNat = 1 := by decide
    have ha : raven_add_u32 x 1 = .ok (x + 1) := add_ok (by omega)
    simp [h, hngt, ha]

theorem double_val_ok (xs : Array UInt8) (x : UInt32) (hs : xs.size < 1000) (hx : x.toNat < 1000) :
    double_val_no_fault xs x := by
  unfold double_val_no_fault
  rw [double_val_spec xs x hs hx]
  rfl

theorem double_val_ok_witness :
    ∃ (xs : Array UInt8) (x : UInt32) (_ : xs.size < 1000) (_ : x.toNat < 1000), True :=
  ⟨#[], 0, by decide, by decide, trivial⟩

end Tiny

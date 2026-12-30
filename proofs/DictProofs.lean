import proofs.extracted.Dict

namespace Dict

/-- Independent 32-bit FNV-1a specification over a byte list. -/
def specFnv1aStep (h : UInt32) (b : UInt8) : UInt32 :=
  UInt32.ofNat ((((h ^^^ UInt32.ofNat b.toNat).toNat * 16777619) % 4294967296))

def specFnv1aList (l : List UInt8) (h : UInt32) : UInt32 :=
  l.foldl specFnv1aStep h

def specFnv1a (key : Array UInt8) : UInt32 :=
  specFnv1aList key.toList (2166136261 : UInt32)

/-- Independent specification of slice equality: `pool[off:end_] == query`. -/
def specSliceEq (pool : Array UInt8) (off end_ : Nat) (query : Array UInt8) : Prop :=
  off ≤ end_ ∧
  end_ - off = query.size ∧
  ∀ (i : Nat), (hi : i < query.size) → (hp : off + i < pool.size) → pool[off + i] = query[i]

/-- Preconditions for a verified open-addressing dictionary table (design 4.2, 5.4). -/
def VerifiedTable (slots offsets : Array UInt32) (pool : Array UInt8) : Prop :=
  (∃ k : Nat, slots.size = 2 ^ k) ∧
  slots.size ≤ MAX_SLOTS.toNat ∧
  offsets.size ≤ MAX_ENTRIES.toNat + 1 ∧
  pool.size ≤ MAX_POOL_BYTES.toNat ∧
  (∀ (p : Nat), (hp : p < slots.size) → slots[p].toNat ≠ 0 → slots[p].toNat < offsets.size) ∧
  (∀ (i : Nat), (hi : i < offsets.size) → offsets[i].toNat ≤ pool.size) ∧
  (∀ (i : Nat), (hi : i + 1 < offsets.size) → offsets[i].toNat ≤ offsets[i + 1].toNat)

/-- A gap-free linear-probing chain from `specFnv1a query % slots.size` to `targetIdx`. -/
def ProbeChain (slots offsets : Array UInt32) (pool query : Array UInt8)
    (targetIdx : UInt32) (step : Nat) : Prop :=
  step < slots.size ∧
  (∀ (j : Nat), j < step →
    (hj : ((specFnv1a query).toNat + j) % slots.size < slots.size) →
    slots[((specFnv1a query).toNat + j) % slots.size] ≠ (0 : UInt32)) ∧
  (∀ (hs : ((specFnv1a query).toNat + step) % slots.size < slots.size),
    slots[((specFnv1a query).toNat + step) % slots.size].toNat = targetIdx.toNat + 1) ∧
  (∃ (h1 : targetIdx.toNat < offsets.size) (h2 : targetIdx.toNat + 1 < offsets.size),
    specSliceEq pool offsets[targetIdx.toNat].toNat offsets[targetIdx.toNat + 1].toNat query)

/-- Independent specification of `token_span`. -/
def specTokenSpan (key_tokens : Array UInt32) (key_idx : UInt32) : Span :=
  if h : 2 ≤ key_tokens.size ∧ key_idx.toNat < key_tokens.size - 1 then
    let s := key_tokens[key_idx.toNat]'(by omega)
    let e := key_tokens[key_idx.toNat + 1]'(by omega)
    if e < s then { start := 0, count := 0 }
    else { start := s, count := e - s }
  else
    { start := 0, count := 0 }

-- ============================================================================
-- Helper lemmas for extracted primitives
-- ============================================================================

private theorem u32_eq {a b : UInt32} (h : a.toNat = b.toNat) : a = b :=
  UInt32.toNat_inj.mp h

private theorem u16_eq {a b : UInt16} (h : a.toNat = b.toNat) : a = b :=
  UInt16.toNat_inj.mp h

private theorem u64_eq {a b : UInt64} (h : a.toNat = b.toNat) : a = b :=
  UInt64.toNat_inj.mp h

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

private theorem u32_mul_ok {a b : UInt32} (h : a.toNat * b.toNat < 4294967296) :
    raven_mul_u32 a b = .ok (a * b) := by
  unfold raven_mul_u32
  simp [h]

private theorem u64_mul_ok {a b : UInt64} (h : a.toNat * b.toNat < 18446744073709551616) :
    raven_mul_u64 a b = .ok (a * b) := by
  unfold raven_mul_u64
  simp [h]

private theorem aget_ok_val {α : Type} (v : Array α) (i : Nat) (h : i < v.size) :
    raven_aget v (i : Int) = .ok v[i] := by
  unfold raven_aget
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (v.size : Int) := by omega
  simp [hc]

private theorem u16_ofNat_toNat {n : Nat} (h : n < 65536) :
    (UInt16.ofNat n).toNat = n := by
  simp [UInt16.toNat_ofNat', h]

private theorem u32_ofNat_toNat {n : Nat} (h : n < 4294967296) :
    (UInt32.ofNat n).toNat = n := by
  simp [UInt32.toNat_ofNat', h]

private theorem u64_ofNat_toNat {n : Nat} (h : n < 18446744073709551616) :
    (UInt64.ofNat n).toNat = n := by
  simp [UInt64.toNat_ofNat', h]

private theorem u32_add_toNat {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    (a + b).toNat = a.toNat + b.toNat := by
  rw [UInt32.toNat_add]
  exact Nat.mod_eq_of_lt h

private theorem u32_sub_toNat {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    (a - b).toNat = a.toNat - b.toNat := by
  exact UInt32.toNat_sub_of_le a b (UInt32.le_iff_toNat_le.mpr h)

private theorem u32_mul_toNat {a b : UInt32} (h : a.toNat * b.toNat < 4294967296) :
    (a * b).toNat = a.toNat * b.toNat := by
  rw [UInt32.toNat_mul]
  exact Nat.mod_eq_of_lt h

private theorem ofint_u32_nat (n : Nat) :
    raven_ofint_u32 (n : Int) = UInt32.ofNat (n % 4294967296) := by
  unfold raven_ofint_u32
  have h1 : ((n : Int) % (4294967296 : Int)) = ((n % 4294967296 : Nat) : Int) := by
    omega
  rw [h1, Int.toNat_natCast]

private theorem ofint_u64_nat (n : Nat) :
    raven_ofint_u64 (n : Int) = UInt64.ofNat (n % 18446744073709551616) := by
  unfold raven_ofint_u64
  have h1 : ((n : Int) % (18446744073709551616 : Int)) = ((n % 18446744073709551616 : Nat) : Int) := by
    omega
  rw [h1, Int.toNat_natCast]

private theorem ofint_u16_nat (n : Nat) :
    raven_ofint_u16 (n : Int) = UInt16.ofNat (n % 65536) := by
  unfold raven_ofint_u16
  have h1 : ((n : Int) % (65536 : Int)) = ((n % 65536 : Nat) : Int) := by
    omega
  rw [h1, Int.toNat_natCast]

private theorem u32_and_pow2_sub_one (x : UInt32) (k : Nat) (hk : 2 ^ k ≤ 4294967296) :
    (x &&& UInt32.ofNat (2 ^ k - 1)).toNat = x.toNat % (2 ^ k) := by
  have hpos : 0 < 2 ^ k := Nat.pow_pos (by decide : 0 < 2)
  have hlt : 2 ^ k - 1 < 4294967296 := by omega
  rw [UInt32.toNat_and, u32_ofNat_toNat hlt]
  exact Nat.and_two_pow_sub_one_eq_mod x.toNat k

private theorem u64_and_mask32 (x : UInt64) :
    (x &&& (4294967295 : UInt64)).toNat = x.toNat % 4294967296 := by
  have h : (4294967295 : UInt64).toNat = 2 ^ 32 - 1 := by rfl
  rw [UInt64.toNat_and, h]
  exact Nat.and_two_pow_sub_one_eq_mod x.toNat 32

-- ============================================================================
-- 1. key_hash
-- ============================================================================

private theorem key_hash_step_eq (h : UInt32) (b : UInt8) :
    raven_ofint_u32 (((UInt64.ofNat (h ^^^ UInt32.ofNat b.toNat).toNat * (16777619 : UInt64)) &&& (4294967295 : UInt64)).toNat : Int) =
    specFnv1aStep h b := by
  have hlt : (h ^^^ UInt32.ofNat b.toNat).toNat < 4294967296 := UInt32.toNat_lt _
  have h2 : (16777619 : UInt64).toNat = 16777619 := by rfl
  have h_mul_lt : (UInt64.ofNat (h ^^^ UInt32.ofNat b.toNat).toNat).toNat * (16777619 : UInt64).toNat < 18446744073709551616 := by
    rw [u64_ofNat_toNat (by omega), h2]; omega
  rw [u64_and_mask32, ofint_u32_nat]
  have hprod : (UInt64.ofNat (h ^^^ UInt32.ofNat b.toNat).toNat * (16777619 : UInt64)).toNat =
      (h ^^^ UInt32.ofNat b.toNat).toNat * 16777619 := by
    rw [UInt64.toNat_mul, Nat.mod_eq_of_lt h_mul_lt, u64_ofNat_toNat (by omega), h2]
  rw [hprod, Nat.mod_mod]
  rfl

private theorem ebind_ok {ε α β : Type} (a : α) (f : α → Except ε β) :
    (Except.ok a >>= f) = f a := rfl

private theorem key_hash_body_eq (key : Array UInt8) (n h i : UInt32)
    (hi_key : i.toNat < key.size) (hi_lt : i.toNat < n.toNat) :
    key_hash__loop0_body key n h i = .ok (0, none, specFnv1aStep h key[i.toNat], i + 1) := by
  have h_b_lt : (key[i.toNat]).toNat < 4294967296 := by
    have := UInt8.toNat_lt key[i.toNat]; omega
  have h_ofint_b : raven_ofint_u32 ((key[i.toNat]).toNat : Int) = UInt32.ofNat (key[i.toNat]).toNat := by
    rw [ofint_u32_nat, Nat.mod_eq_of_lt h_b_lt]
  have h_x_lt : (h ^^^ UInt32.ofNat (key[i.toNat]).toNat).toNat < 4294967296 := UInt32.toNat_lt _
  have h_ofint_x : raven_ofint_u64 ((h ^^^ UInt32.ofNat (key[i.toNat]).toNat).toNat : Int) =
      UInt64.ofNat (h ^^^ UInt32.ofNat (key[i.toNat]).toNat).toNat := by
    rw [ofint_u64_nat, Nat.mod_eq_of_lt (by omega)]
  have h2 : (16777619 : UInt64).toNat = 16777619 := by rfl
  have h_mul_lt : (UInt64.ofNat (h ^^^ UInt32.ofNat (key[i.toNat]).toNat).toNat).toNat * (16777619 : UInt64).toNat < 18446744073709551616 := by
    rw [u64_ofNat_toNat (by omega), h2]; omega
  have h_i_add : i.toNat + (1 : UInt32).toNat < 4294967296 := by
    have := UInt32.toNat_lt n; have : (1 : UInt32).toNat = 1 := rfl; omega
  unfold key_hash__loop0_body
  dsimp only
  simp only [aget_ok_val key i.toNat hi_key, pure, Except.pure]
  rw [ebind_ok, ebind_ok, ebind_ok, h_ofint_b, h_ofint_x,
    u64_mul_ok h_mul_lt, ebind_ok, u32_add_ok h_i_add, ebind_ok,
    key_hash_step_eq h key[i.toNat]]

private theorem key_hash_loop_step (key : Array UInt8) (n h h' i i' : UInt32)
    (hilt : i < n)
    (hbody : key_hash__loop0_body key n h i = .ok (0, none, h', i'))
    (hi1 : i'.toNat = i.toNat + 1) :
    key_hash__loop0 key n h i = key_hash__loop0 key n h' i' := by
  have hilt_nat : i.toNat < n.toNat := UInt32.lt_iff_toNat_lt.mp hilt
  have hdec : key_hash__loop0_m key n h' i' < key_hash__loop0_m key n h i := by
    unfold key_hash__loop0_m key_hash__loop0_measure
    simp only [pure, Except.pure]
    rw [hi1]; omega
  rw [key_hash__loop0]
  simp only [hilt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
    key_hash__loop0_measure, pure, Except.pure, bind, Except.bind]
  have hnonneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
  have hstrict : ((n.toNat : Int) - (i'.toNat : Int) < (n.toNat : Int) - (i.toNat : Int)) := by
    rw [hi1]; omega
  simp only [hnonneg, ↓reduceIte, hbody, hstrict, decide_true, Bool.not_true, Bool.false_eq_true, hdec, ↓reduceDIte]

private theorem key_hash_loop_done (key : Array UInt8) (n acc i : UInt32) (hlt : ¬ (i < n)) :
    key_hash__loop0 key n acc i = .ok (none, acc, i) := by
  rw [key_hash__loop0]
  simp only [hlt, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem key_hash_loop_eq (key : Array UInt8) (n : UInt32)
    (hn : n.toNat = key.size) :
    ∀ (rem : Nat) (h i : UInt32), n.toNat - i.toNat = rem → i.toNat ≤ n.toNat →
      key_hash__loop0 key n h i = .ok (none, specFnv1aList (key.toList.drop i.toNat) h, n) := by
  intro rem
  induction rem with
  | zero =>
    intro h i hm hi
    have heq : i = n := u32_eq (by omega)
    subst heq
    rw [key_hash_loop_done key i h i (UInt32.lt_irrefl i)]
    have hdrop : key.toList.drop i.toNat = [] :=
      List.drop_eq_nil_of_le (by rw [Array.length_toList, hn]; exact Nat.le_refl _)
    rw [hdrop]; rfl
  | succ rem ih =>
    intro h i hm hi
    have hilt : i.toNat < n.toNat := by omega
    have hilt' : i < n := UInt32.lt_iff_toNat_lt.mpr hilt
    have hi_key : i.toNat < key.size := by omega
    have h_i_add : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have := UInt32.toNat_lt n; have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_i_add]; rfl
    have h_body := key_hash_body_eq key n h i hi_key hilt
    rw [key_hash_loop_step key n h (specFnv1aStep h key[i.toNat]) i (i + 1) hilt' h_body h_i1]
    have h_drop : key.toList.drop i.toNat = key[i.toNat]'hi_key :: key.toList.drop (i + 1).toNat := by
      rw [h_i1]
      have hlen : i.toNat < key.toList.length := by simpa using hi_key
      rw [List.drop_eq_getElem_cons hlen]; rfl
    rw [h_drop]
    unfold specFnv1aList
    rw [List.foldl_cons]
    exact ih (specFnv1aStep h (key[i.toNat]'hi_key)) (i + 1) (by rw [h_i1]; omega) (by rw [h_i1]; omega)

/-- Functional specification of `key_hash`. -/
theorem key_hash_spec (key : Array UInt8) (hsz : key.size ≤ MAX_POOL_BYTES.toNat) :
    key_hash key = .ok (specFnv1a key) := by
  have hmax : MAX_POOL_BYTES.toNat = 67108864 := by rfl
  unfold key_hash
  have hlen : raven_len_u32 key.size = .ok (UInt32.ofNat key.size) := u32_len_ok (by omega)
  have hn : (UInt32.ofNat key.size).toNat = key.size := u32_ofNat_toNat (by omega)
  have hloop := key_hash_loop_eq key (UInt32.ofNat key.size) hn key.size (2166136261 : UInt32) 0 (by simp [hn]) (by simp)
  dsimp only
  simp only [pure, Except.pure]
  rw [hlen, ebind_ok, hloop, ebind_ok]
  simp only [UInt32.toNat_zero, List.drop_zero]
  rfl

/-- No-fault theorem for `key_hash`. -/
theorem key_hash_ok (key : Array UInt8) (hsz : key.size ≤ MAX_POOL_BYTES.toNat) :
    key_hash_no_fault key := by
  unfold key_hash_no_fault
  rw [key_hash_spec key hsz]
  rfl

theorem key_hash_ok_witness :
    ∃ (key : Array UInt8) (_ : key.size ≤ MAX_POOL_BYTES.toNat), True :=
  ⟨#[], Nat.zero_le _, trivial⟩

-- ============================================================================
-- 2. key_equal
-- ============================================================================

private theorem key_equal_loop_eq (pool : Array UInt8) (off : UInt32) (query : Array UInt8)
    (qlen : UInt32) (hq : qlen.toNat = query.size)
    (hbound : off.toNat + qlen.toNat ≤ pool.size) (hpool : pool.size ≤ MAX_POOL_BYTES.toNat)
    (i : UInt32) (hi : i.toNat ≤ qlen.toNat) :
    ∃ res : Option Bool, ∃ i' : UInt32,
      key_equal__loop0 pool off query qlen i = .ok (res, i') ∧
      (res = none ↔ ∀ (j : Nat), i.toNat ≤ j → (hj : j < query.size) → (hp : off.toNat + j < pool.size) → pool[off.toNat + j] = query[j]) ∧
      (∀ b, res = some b → b = false) := by
  have hmax : MAX_POOL_BYTES.toNat = 67108864 := by rfl
  generalize hm : qlen.toNat - i.toNat = rem
  induction rem generalizing i with
  | zero =>
    have heq : i = qlen := u32_eq (by omega)
    subst heq
    rw [key_equal__loop0]
    have hlt : ¬ (i < i) := by simp
    simp only [hlt, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]
    refine ⟨none, i, rfl, ⟨fun _ j hj1 hj2 _ => by omega, fun _ => rfl⟩, fun _ h => by cases h⟩
  | succ rem ih =>
    have hilt : i.toNat < qlen.toNat := by omega
    have hilt' : i < qlen := UInt32.lt_iff_toNat_lt.mpr hilt
    have hi_q : i.toNat < query.size := by omega
    have hi_p : off.toNat + i.toNat < pool.size := by omega
    have h_off_add : off.toNat + i.toNat < 4294967296 := by omega
    have h_i_add : i.toNat + (1 : UInt32).toNat < 4294967296 := by simp; omega
    have h_off_toNat : (off + i).toNat = off.toNat + i.toNat := u32_add_toNat h_off_add
    have h_mcur : key_equal__loop0_measure pool off query qlen i = .ok ((qlen.toNat : Int) - (i.toNat : Int)) := rfl
    have h_mc : key_equal__loop0_m pool off query qlen i = qlen.toNat - i.toNat := by
      unfold key_equal__loop0_m key_equal__loop0_measure
      simp only [pure, Except.pure]; omega
    by_cases hne : pool[off.toNat + i.toNat] ≠ query[i.toNat]
    · have h_body : key_equal__loop0_body pool off query qlen i = .ok (2, some false, i) := by
        unfold key_equal__loop0_body
        simp only [u32_add_ok h_off_add, h_off_toNat,
          aget_ok_val pool (off.toNat + i.toNat) hi_p, aget_ok_val query i.toNat hi_q,
          bind, Except.bind, pure, Except.pure]
        simp [hne]
      rw [key_equal__loop0]
      simp only [hilt', decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        h_mcur, h_body, bind, Except.bind, pure, Except.pure]
      have h_nonneg : ¬ (((qlen.toNat : Int) - (i.toNat : Int)) < 0) := by omega
      simp only [h_nonneg, ↓reduceIte, beq_self_eq_true]
      refine ⟨some false, i, rfl, ?_, fun b hb => by cases hb; rfl⟩
      constructor
      · intro h; cases h
      · intro hall
        exact absurd (hall i.toNat (Nat.le_refl _) hi_q hi_p) hne
    · have heq_byte : pool[off.toNat + i.toNat] = query[i.toNat] := Classical.not_not.mp hne
      have h_body : key_equal__loop0_body pool off query qlen i = .ok (0, none, i + 1) := by
        unfold key_equal__loop0_body
        simp only [u32_add_ok h_off_add, h_off_toNat,
          aget_ok_val pool (off.toNat + i.toNat) hi_p, aget_ok_val query i.toNat hi_q,
          heq_byte, ne_eq, not_true_eq_false, decide_false, Bool.false_eq_true, ↓reduceIte,
          u32_add_ok h_i_add, bind, Except.bind, pure, Except.pure]
      have h_i1_toNat : (i + 1).toNat = i.toNat + 1 := u32_add_toNat h_i_add
      have h_mnext : key_equal__loop0_m pool off query qlen (i + 1) = qlen.toNat - (i.toNat + 1) := by
        unfold key_equal__loop0_m key_equal__loop0_measure
        simp only [pure, Except.pure, h_i1_toNat]; omega
      rw [key_equal__loop0]
      simp only [hilt', decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        h_mcur, h_body, bind, Except.bind, pure, Except.pure]
      have h_nonneg : ¬ (((qlen.toNat : Int) - (i.toNat : Int)) < 0) := by omega
      have h_dec : (((qlen.toNat : Int) - ((i + 1).toNat : Int)) < ((qlen.toNat : Int) - (i.toNat : Int))) := by
        rw [h_i1_toNat]; omega
      have h_mlt : key_equal__loop0_m pool off query qlen (i + 1) < key_equal__loop0_m pool off query qlen i := by
        rw [h_mnext, h_mc]; omega
      have h_zero_ne_two : ((0 : Nat) == 2) = false := by decide
      simp only [h_nonneg, ↓reduceIte, h_zero_ne_two, Bool.false_eq_true,
        key_equal__loop0_measure, pure, Except.pure, h_dec, decide_true, Bool.not_true, h_mlt, ↓reduceDIte]
      obtain ⟨res, i', hres, hiff, hfalse⟩ := ih (i + 1) (by omega) (by omega)
      refine ⟨res, i', hres, ?_, hfalse⟩
      constructor
      · intro hr j hj1 hj2 hp
        by_cases hj_eq : j = i.toNat
        · subst hj_eq; exact heq_byte
        · exact hiff.mp hr j (by omega) hj2 hp
      · intro hall
        exact hiff.mpr (fun j hj1 hj2 hp => hall j (by omega) hj2 hp)

/-- Functional specification of `key_equal`. -/
theorem key_equal_spec (pool : Array UInt8) (off u_end : UInt32) (query : Array UInt8)
    (hpool : pool.size ≤ MAX_POOL_BYTES.toNat)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (hend : u_end.toNat ≤ pool.size) :
    ∃ b : Bool, key_equal pool off u_end query = .ok b ∧
      (b = true ↔ specSliceEq pool off.toNat u_end.toNat query) := by
  have hmax : MAX_POOL_BYTES.toNat = 67108864 := by rfl
  unfold key_equal
  rw [u32_len_ok (by omega)]
  simp only [bind, Except.bind, pure, Except.pure]
  have hq : (UInt32.ofNat query.size).toNat = query.size := u32_ofNat_toNat (by omega)
  by_cases hlt : u_end < off
  · simp only [hlt, decide_true, ↓reduceIte]
    refine ⟨false, rfl, ?_⟩
    have hlt' : u_end.toNat < off.toNat := UInt32.lt_iff_toNat_lt.mp hlt
    constructor
    · intro h; cases h
    · intro ⟨hle, _, _⟩; omega
  · have hle : off.toNat ≤ u_end.toNat := by
      have := mt UInt32.lt_iff_toNat_lt.mpr hlt; omega
    simp only [hlt, decide_false, Bool.false_eq_true, ↓reduceIte]
    rw [u32_sub_ok hle]
    have hsub : (u_end - off).toNat = u_end.toNat - off.toNat := u32_sub_toNat hle
    by_cases hneq : u_end - off ≠ UInt32.ofNat query.size
    · have hneq_t : decide (u_end - off ≠ UInt32.ofNat query.size) = true := decide_eq_true hneq
      simp only [hneq_t, ↓reduceIte]
      refine ⟨false, rfl, ?_⟩
      constructor
      · intro h; cases h
      · intro ⟨_, hlen, _⟩
        exact False.elim (hneq (u32_eq (by omega)))
    · have heq : u_end - off = UInt32.ofNat query.size := Classical.not_not.mp hneq
      have hlen : u_end.toNat - off.toNat = query.size := by
        have := congrArg UInt32.toNat heq; omega
      have hneq_d : decide (u_end - off ≠ UInt32.ofNat query.size) = false := decide_eq_false hneq
      simp only [hneq_d, Bool.false_eq_true, ↓reduceIte]
      obtain ⟨res, i', hloop, hiff, hfalse⟩ :=
        key_equal_loop_eq pool off query (UInt32.ofNat query.size) hq (by omega) hpool 0 (by simp)
      rw [hloop]
      cases res with
      | none =>
        refine ⟨true, rfl, ?_⟩
        constructor
        · intro _
          exact ⟨hle, hlen, fun j hj hp => hiff.mp rfl j (by simp) hj hp⟩
        · intro _; rfl
      | some b =>
        have hb : b = false := hfalse b rfl
        subst hb
        refine ⟨false, rfl, ?_⟩
        constructor
        · intro h; cases h
        · intro ⟨_, _, hall⟩
          have hnone : some false = none := hiff.mpr (fun j _ hj hp => hall j hj hp)
          cases hnone

/-- No-fault theorem for `key_equal`. -/
theorem key_equal_ok (pool : Array UInt8) (off u_end : UInt32) (query : Array UInt8)
    (hpool : pool.size ≤ MAX_POOL_BYTES.toNat)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (hend : u_end.toNat ≤ pool.size) :
    key_equal_no_fault pool off u_end query := by
  unfold key_equal_no_fault
  obtain ⟨b, hb, _⟩ := key_equal_spec pool off u_end query hpool hquery hend
  rw [hb]; rfl

theorem key_equal_ok_witness :
    ∃ (pool : Array UInt8) (_off u_end : UInt32) (query : Array UInt8)
      (_ : pool.size ≤ MAX_POOL_BYTES.toNat)
      (_ : query.size ≤ MAX_POOL_BYTES.toNat)
      (_ : u_end.toNat ≤ pool.size), True :=
  ⟨#[], 0, 0, #[], Nat.zero_le _, Nat.zero_le _, Nat.zero_le _, trivial⟩

-- ============================================================================
-- 3. find_key (soundness, completeness, no-fault)
-- ============================================================================

private theorem find_key_loop_props (slots offsets : Array UInt32) (pool query : Array UInt8)
    (hver : VerifiedTable slots offsets pool)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (cap mask : UInt32)
    (hcap : cap.toNat = slots.size)
    (hmask : mask = cap - 1)
    (hpow : ∃ k : Nat, slots.size = 2 ^ k)
    (pos probes : UInt32)
    (hpos : pos.toNat < slots.size)
    (hprobes : probes.toNat ≤ slots.size) :
    ∃ res : Option Lookup_Result, ∃ pos' probes' : UInt32,
      find_key__loop0 slots offsets pool query cap mask pos probes = .ok (res, pos', probes') ∧
      (∀ r, res = some r → r.found = true →
        ∃ (h1 : r.idx.toNat < offsets.size) (h2 : r.idx.toNat + 1 < offsets.size),
          specSliceEq pool offsets[r.idx.toNat].toNat offsets[r.idx.toNat + 1].toNat query) ∧
      (∀ (d : Nat), probes.toNat + d < slots.size →
        (∀ (j : Nat), j < d → (hj : (pos.toNat + j) % slots.size < slots.size) →
          slots[(pos.toNat + j) % slots.size] ≠ (0 : UInt32)) →
        (∀ (hd : (pos.toNat + d) % slots.size < slots.size),
          slots[(pos.toNat + d) % slots.size] ≠ (0 : UInt32) ∧
          let idx := (slots[(pos.toNat + d) % slots.size] - 1).toNat
          ∃ (h1 : idx < offsets.size) (h2 : idx + 1 < offsets.size),
            specSliceEq pool offsets[idx].toNat offsets[idx + 1].toNat query) →
        ∃ r, res = some r ∧ r.found = true) := by
  obtain ⟨_, hslots_max, hoff_max, hpool_max, hslot_valid, hoff_bound, _⟩ := hver
  obtain ⟨k, hk⟩ := hpow
  have hmax_s : MAX_SLOTS.toNat = 4194304 := by rfl
  have hmax_e : MAX_ENTRIES.toNat = 4194304 := by rfl
  have hpow_pos : 0 < 2 ^ k := Nat.pow_pos (by decide : 0 < 2)
  have hcap_pos : 0 < slots.size := by omega
  have hmask_eq : mask = UInt32.ofNat (2 ^ k - 1) := by
    apply u32_eq
    rw [hmask, u32_sub_toNat (by simp; omega), u32_ofNat_toNat (by omega)]
    simp; omega
  generalize hm : cap.toNat - probes.toNat = rem
  induction rem generalizing pos probes with
  | zero =>
    have heq : probes = cap := u32_eq (by omega)
    subst heq
    rw [find_key__loop0]
    have hlt : ¬ (probes < probes) := by simp
    simp only [hlt, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]
    refine ⟨none, pos, probes, rfl, (fun _ h => by cases h), (fun d hd => by omega)⟩
  | succ rem ih =>
    have hplt : probes.toNat < cap.toNat := by omega
    have hplt' : probes < cap := UInt32.lt_iff_toNat_lt.mpr hplt
    have h_mcur : find_key__loop0_measure slots offsets pool query cap mask pos probes =
        .ok ((cap.toNat : Int) - (probes.toNat : Int)) := rfl
    have h_mc : find_key__loop0_m slots offsets pool query cap mask pos probes = cap.toNat - probes.toNat := by
      unfold find_key__loop0_m find_key__loop0_measure
      simp only [pure, Except.pure]; omega
    have h_nonneg : ¬ (((cap.toNat : Int) - (probes.toNat : Int)) < 0) := by omega
    let slot := slots[pos.toNat]
    have hslot_def : slot = slots[pos.toNat] := rfl
    by_cases hzero : slot = (0 : UInt32)
    · have h_body : find_key__loop0_body slots offsets pool query cap mask pos probes =
          .ok (2, some { idx := 0, found := false }, pos, probes) := by
        unfold find_key__loop0_body
        simp only [aget_ok_val slots pos.toNat hpos, ← hslot_def, hzero, decide_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure]
      rw [find_key__loop0]
      simp only [hplt', decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        h_mcur, h_body, bind, Except.bind, pure, Except.pure, h_nonneg, beq_self_eq_true]
      refine ⟨some { idx := 0, found := false }, pos, probes, rfl, ?_, ?_⟩
      · intro r hr hrf; cases hr; simp at hrf
      · intro d _ hprev hlast
        cases d with
        | zero =>
          have hpos_mod : (pos.toNat + 0) % slots.size = pos.toNat := by
            rw [Nat.add_zero]; exact Nat.mod_eq_of_lt hpos
          have hne := (hlast (by omega)).1
          simp only [hpos_mod] at hne
          exact absurd hzero hne
        | succ d' =>
          have hpos_mod : (pos.toNat + 0) % slots.size = pos.toNat := by
            rw [Nat.add_zero]; exact Nat.mod_eq_of_lt hpos
          have hne := hprev 0 (Nat.zero_lt_succ _) (by omega)
          simp only [hpos_mod] at hne
          exact absurd hzero hne
    · have hslot_nz : slot.toNat ≠ 0 := fun hz => hzero (u32_eq (by simpa using hz))
      have hslot_lt : slot.toNat < offsets.size := hslot_valid pos.toNat hpos hslot_nz
      have hsub1 : (1 : UInt32).toNat ≤ slot.toNat := by simp; omega
      let idx := slot - 1
      have hidx_def : idx = slot - 1 := rfl
      have hidx_toNat : idx.toNat = slot.toNat - 1 := u32_sub_toNat hsub1
      have hidx_lt : idx.toNat < offsets.size := by omega
      have hidx1_lt : idx.toNat + 1 < offsets.size := by omega
      have hidx_add : idx.toNat + (1 : UInt32).toNat < 4294967296 := by simp; omega
      have hidx1_toNat : (idx + 1).toNat = idx.toNat + 1 := u32_add_toNat hidx_add
      have hend_bound : offsets[idx.toNat + 1].toNat ≤ pool.size := hoff_bound (idx.toNat + 1) hidx1_lt
      obtain ⟨eqb, heqb, hspec_eq⟩ :=
        key_equal_spec pool offsets[idx.toNat] offsets[idx.toNat + 1] query hpool_max hquery hend_bound
      cases eqb with
      | true =>
        have h_body : find_key__loop0_body slots offsets pool query cap mask pos probes =
            .ok (2, some { idx := idx, found := true }, pos, probes) := by
          unfold find_key__loop0_body
          simp only [aget_ok_val slots pos.toNat hpos, ← hslot_def, hzero, decide_false,
            Bool.false_eq_true, ↓reduceIte, u32_sub_ok hsub1, ← hidx_def,
            aget_ok_val offsets idx.toNat hidx_lt, u32_add_ok hidx_add, hidx1_toNat,
            aget_ok_val offsets (idx.toNat + 1) hidx1_lt, heqb,
            bind, Except.bind, pure, Except.pure]
        rw [find_key__loop0]
        simp only [hplt', decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          h_mcur, h_body, bind, Except.bind, pure, Except.pure, h_nonneg, beq_self_eq_true]
        refine ⟨some { idx := idx, found := true }, pos, probes, rfl, ?_, ?_⟩
        · intro r hr _
          cases hr
          exact ⟨hidx_lt, hidx1_lt, hspec_eq.mp rfl⟩
        · intro _ _ _ _
          exact ⟨{ idx := idx, found := true }, rfl, rfl⟩
      | false =>
        have hpos_add : pos.toNat + (1 : UInt32).toNat < 4294967296 := by simp; omega
        have hpr_add : probes.toNat + (1 : UInt32).toNat < 4294967296 := by simp; omega
        let pos_next := (pos + 1) &&& mask
        have hpn_def : pos_next = (pos + 1) &&& mask := rfl
        have hpn_toNat : pos_next.toNat = (pos.toNat + 1) % slots.size := by
          rw [hpn_def, hmask_eq, u32_and_pow2_sub_one (pos + 1) k (by omega),
            u32_add_toNat hpos_add, hk]
          simp
        have hpn_lt : pos_next.toNat < slots.size := by
          rw [hpn_toNat]; exact Nat.mod_lt _ hcap_pos
        have hpr1_toNat : (probes + 1).toNat = probes.toNat + 1 := u32_add_toNat hpr_add
        have h_body : find_key__loop0_body slots offsets pool query cap mask pos probes =
            .ok (0, none, pos_next, probes + 1) := by
          unfold find_key__loop0_body
          simp only [aget_ok_val slots pos.toNat hpos, ← hslot_def, hzero, decide_false,
            Bool.false_eq_true, ↓reduceIte, u32_sub_ok hsub1, ← hidx_def,
            aget_ok_val offsets idx.toNat hidx_lt, u32_add_ok hidx_add, hidx1_toNat,
            aget_ok_val offsets (idx.toNat + 1) hidx1_lt, heqb,
            u32_add_ok hpos_add, ← hpn_def, u32_add_ok hpr_add,
            bind, Except.bind, pure, Except.pure]
        have h_mnext : find_key__loop0_m slots offsets pool query cap mask pos_next (probes + 1) =
            cap.toNat - (probes.toNat + 1) := by
          unfold find_key__loop0_m find_key__loop0_measure
          simp only [pure, Except.pure, hpr1_toNat]; omega
        have h_dec : (((cap.toNat : Int) - ((probes + 1).toNat : Int)) < ((cap.toNat : Int) - (probes.toNat : Int))) := by
          rw [hpr1_toNat]; omega
        have h_mlt : find_key__loop0_m slots offsets pool query cap mask pos_next (probes + 1) <
            find_key__loop0_m slots offsets pool query cap mask pos probes := by
          rw [h_mnext, h_mc]; omega
        have h_zero_ne_two : ((0 : Nat) == 2) = false := by decide
        rw [find_key__loop0]
        simp only [hplt', decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          h_body, bind, Except.bind, pure, Except.pure, h_nonneg, h_zero_ne_two,
          find_key__loop0_measure, h_dec, decide_true, h_mlt, ↓reduceDIte]
        obtain ⟨res, pos', probes', hloop, hsound, hcomp⟩ :=
          ih pos_next (probes + 1) hpn_lt (by omega) (by omega)
        refine ⟨res, pos', probes', hloop, hsound, ?_⟩
        intro d hd hprev hlast
        cases d with
        | zero =>
          have hpos_mod : (pos.toNat + 0) % slots.size = pos.toNat := by
            rw [Nat.add_zero]; exact Nat.mod_eq_of_lt hpos
          obtain ⟨_, h1', h2', hmatch⟩ := hlast (by omega)
          have hidx_eq : (slots[(pos.toNat + 0) % slots.size]'(by omega) - 1).toNat = idx.toNat := by
            simp only [hpos_mod]; rfl
          have hmatch' : specSliceEq pool offsets[idx.toNat].toNat offsets[idx.toNat + 1].toNat query := by
            simpa only [hidx_eq] using hmatch
          have htrue := hspec_eq.mpr hmatch'
          cases htrue
        | succ d' =>
          apply hcomp d' (by omega)
          · intro j hj hjb
            have hmod : (pos_next.toNat + j) % slots.size = (pos.toNat + (j + 1)) % slots.size := by
              rw [hpn_toNat, Nat.mod_add_mod, Nat.add_assoc, Nat.add_comm 1 j]
            have h1 := hprev (j + 1) (by omega) (by rw [← hmod]; exact hjb)
            simpa [hmod] using h1
          · intro hdb
            have hmod : (pos_next.toNat + d') % slots.size = (pos.toNat + (d' + 1)) % slots.size := by
              rw [hpn_toNat, Nat.mod_add_mod, Nat.add_assoc, Nat.add_comm 1 d']
            have h1 := hlast (by rw [← hmod]; exact hdb)
            simpa [hmod] using h1

/-- Soundness of `find_key`: any found index holds a key equal to `query`. -/
theorem find_key_sound (slots offsets : Array UInt32) (pool query : Array UInt8)
    (hver : VerifiedTable slots offsets pool)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (res : Lookup_Result) (hres : find_key slots offsets pool query = .ok res)
    (hfound : res.found = true) :
    ∃ (h1 : res.idx.toNat < offsets.size) (h2 : res.idx.toNat + 1 < offsets.size),
      specSliceEq pool offsets[res.idx.toNat].toNat offsets[res.idx.toNat + 1].toNat query := by
  have ⟨⟨k, hk⟩, hslots_max, _, _, _, _, _⟩ := hver
  have hmax_s : MAX_SLOTS.toNat = 4194304 := by rfl
  have hpow_pos : 0 < 2 ^ k := Nat.pow_pos (by decide : 0 < 2)
  have hcap_pos : 0 < slots.size := by omega
  unfold find_key at hres
  rw [u32_len_ok (by omega)] at hres
  have hcap_toNat : (UInt32.ofNat slots.size).toNat = slots.size := u32_ofNat_toNat (by omega)
  have hcap_nz : UInt32.ofNat slots.size ≠ (0 : UInt32) := by
    intro hz; have := congrArg UInt32.toNat hz; rw [hcap_toNat, UInt32.toNat_zero] at this; omega
  have hsub1 : (1 : UInt32).toNat ≤ (UInt32.ofNat slots.size).toNat := by simp; omega
  simp only [bind, Except.bind, pure, Except.pure, hcap_nz, decide_false, Bool.false_eq_true,
    ↓reduceIte, u32_sub_ok hsub1, key_hash_spec query hquery] at hres
  let mask := UInt32.ofNat slots.size - 1
  have hmask_eq : mask = UInt32.ofNat (2 ^ k - 1) := by
    apply u32_eq
    rw [u32_sub_toNat hsub1, hcap_toNat, u32_ofNat_toNat (by rw [← hk]; omega), hk]
    simp
  have hpos_lt : (specFnv1a query &&& mask).toNat < slots.size := by
    rw [hmask_eq, u32_and_pow2_sub_one (specFnv1a query) k (by rw [← hk]; omega), ← hk]
    exact Nat.mod_lt _ hcap_pos
  obtain ⟨loopRes, _, _, hloop, hsound, _⟩ :=
    find_key_loop_props slots offsets pool query hver hquery
      (UInt32.ofNat slots.size) mask hcap_toNat rfl ⟨k, hk⟩
      (specFnv1a query &&& mask) 0 hpos_lt (by simp)
  rw [hloop] at hres
  cases loopRes with
  | none =>
    cases hres; simp at hfound
  | some r =>
    have hr : res = r := by cases hres; rfl
    subst hr
    exact hsound res rfl hfound

/-- Completeness of `find_key`: a key reachable by a gap-free probe chain is found. -/
theorem find_key_complete (slots offsets : Array UInt32) (pool query : Array UInt8)
    (targetIdx : UInt32) (step : Nat)
    (hver : VerifiedTable slots offsets pool)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (hchain : ProbeChain slots offsets pool query targetIdx step) :
    ∃ res : Lookup_Result, find_key slots offsets pool query = .ok res ∧ res.found = true := by
  have ⟨⟨k, hk⟩, hslots_max, _, _, _, _, _⟩ := hver
  obtain ⟨hstep_lt, hprev, hslot_target, ht1, ht2, htmatch⟩ := hchain
  have hmax_s : MAX_SLOTS.toNat = 4194304 := by rfl
  have hpow_pos : 0 < 2 ^ k := Nat.pow_pos (by decide : 0 < 2)
  have hcap_pos : 0 < slots.size := by omega
  unfold find_key
  rw [u32_len_ok (by omega)]
  have hcap_toNat : (UInt32.ofNat slots.size).toNat = slots.size := u32_ofNat_toNat (by omega)
  have hcap_nz : UInt32.ofNat slots.size ≠ (0 : UInt32) := by
    intro hz; have := congrArg UInt32.toNat hz; rw [hcap_toNat, UInt32.toNat_zero] at this; omega
  have hsub1 : (1 : UInt32).toNat ≤ (UInt32.ofNat slots.size).toNat := by simp; omega
  simp only [bind, Except.bind, pure, Except.pure, hcap_nz, decide_false, Bool.false_eq_true,
    ↓reduceIte, u32_sub_ok hsub1, key_hash_spec query hquery]
  let mask := UInt32.ofNat slots.size - 1
  have hmask_eq : mask = UInt32.ofNat (2 ^ k - 1) := by
    apply u32_eq
    rw [u32_sub_toNat hsub1, hcap_toNat, u32_ofNat_toNat (by rw [← hk]; omega), hk]
    simp
  have hpos_toNat : (specFnv1a query &&& mask).toNat = (specFnv1a query).toNat % slots.size := by
    rw [hmask_eq, u32_and_pow2_sub_one (specFnv1a query) k (by rw [← hk]; omega), ← hk]
  have hpos_lt : (specFnv1a query &&& mask).toNat < slots.size := by
    rw [hpos_toNat]; exact Nat.mod_lt _ hcap_pos
  obtain ⟨loopRes, _, _, hloop, _, hcomp⟩ :=
    find_key_loop_props slots offsets pool query hver hquery
      (UInt32.ofNat slots.size) mask hcap_toNat rfl ⟨k, hk⟩
      (specFnv1a query &&& mask) 0 hpos_lt (by simp)
  rw [hloop]
  have ⟨r, hr, hrf⟩ := hcomp step (by simp; omega)
    (fun j hj hjb => by
      have hmod : ((specFnv1a query &&& mask).toNat + j) % slots.size =
          ((specFnv1a query).toNat + j) % slots.size := by
        rw [hpos_toNat, Nat.mod_add_mod]
      simp only [hmod]
      exact hprev j hj (by rw [← hmod]; exact hjb))
    (fun hdb => by
      have hmod : ((specFnv1a query &&& mask).toNat + step) % slots.size =
          ((specFnv1a query).toNat + step) % slots.size := by
        rw [hpos_toNat, Nat.mod_add_mod]
      have hst := hslot_target (by rw [← hmod]; exact hdb)
      simp only [hmod]
      have hnz : slots[((specFnv1a query).toNat + step) % slots.size] ≠ (0 : UInt32) := by
        intro hz; rw [hz] at hst; simp at hst
      have hsub_t : (slots[((specFnv1a query).toNat + step) % slots.size] - 1).toNat = targetIdx.toNat := by
        rw [u32_sub_toNat (by simp; omega), hst]; simp
      refine ⟨hnz, ?_⟩
      simpa [hsub_t] using (⟨ht1, ht2, htmatch⟩ : ∃ (h1 : targetIdx.toNat < offsets.size) (h2 : targetIdx.toNat + 1 < offsets.size),
        specSliceEq pool offsets[targetIdx.toNat].toNat offsets[targetIdx.toNat + 1].toNat query))
  rw [hr]
  exact ⟨r, rfl, hrf⟩

/-- No-fault theorem for `find_key`. -/
theorem find_key_ok (slots offsets : Array UInt32) (pool query : Array UInt8)
    (hver : VerifiedTable slots offsets pool)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat) :
    find_key_no_fault slots offsets pool query := by
  have ⟨⟨k, hk⟩, hslots_max, _, _, _, _, _⟩ := hver
  have hmax_s : MAX_SLOTS.toNat = 4194304 := by rfl
  have hpow_pos : 0 < 2 ^ k := Nat.pow_pos (by decide : 0 < 2)
  have hcap_pos : 0 < slots.size := by omega
  unfold find_key_no_fault find_key
  rw [u32_len_ok (by omega)]
  have hcap_toNat : (UInt32.ofNat slots.size).toNat = slots.size := u32_ofNat_toNat (by omega)
  have hcap_nz : UInt32.ofNat slots.size ≠ (0 : UInt32) := by
    intro hz; have := congrArg UInt32.toNat hz; rw [hcap_toNat, UInt32.toNat_zero] at this; omega
  have hsub1 : (1 : UInt32).toNat ≤ (UInt32.ofNat slots.size).toNat := by simp; omega
  simp only [bind, Except.bind, pure, Except.pure, hcap_nz, decide_false, Bool.false_eq_true,
    ↓reduceIte, u32_sub_ok hsub1, key_hash_spec query hquery]
  let mask := UInt32.ofNat slots.size - 1
  have hmask_eq : mask = UInt32.ofNat (2 ^ k - 1) := by
    apply u32_eq
    rw [u32_sub_toNat hsub1, hcap_toNat, u32_ofNat_toNat (by rw [← hk]; omega), hk]
    simp
  have hpos_lt : (specFnv1a query &&& mask).toNat < slots.size := by
    rw [hmask_eq, u32_and_pow2_sub_one (specFnv1a query) k (by rw [← hk]; omega), ← hk]
    exact Nat.mod_lt _ hcap_pos
  obtain ⟨loopRes, _, _, hloop, _, _⟩ :=
    find_key_loop_props slots offsets pool query hver hquery
      (UInt32.ofNat slots.size) mask hcap_toNat rfl ⟨k, hk⟩
      (specFnv1a query &&& mask) 0 hpos_lt (by simp)
  rw [hloop]
  cases loopRes <;> rfl

theorem find_key_ok_witness :
    ∃ (slots offsets : Array UInt32) (pool query : Array UInt8)
      (_ : VerifiedTable slots offsets pool)
      (_ : query.size ≤ MAX_POOL_BYTES.toNat), True := by
  refine ⟨#[0], #[0], #[], #[], ?_, Nat.zero_le _, trivial⟩
  refine ⟨⟨0, by rfl⟩, by show 1 ≤ 4194304; omega, by show 1 ≤ 4194304 + 1; omega, Nat.zero_le _, ?_, ?_, ?_⟩
  · intro p hp hnz; have : p = 0 := by simp at hp; omega
    subst this; simp at hnz
  · intro i hi; have : i = 0 := by simp at hi; omega
    subst this; exact Nat.zero_le _
  · intro i hi; simp at hi

-- ============================================================================
-- 4. find_value (soundness, completeness, no-fault)
-- ============================================================================

private theorem find_value_loop_props (slots offsets : Array UInt32) (pool query : Array UInt8)
    (hver : VerifiedTable slots offsets pool)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (cap mask : UInt32)
    (hcap : cap.toNat = slots.size)
    (hmask : mask = cap - 1)
    (hpow : ∃ k : Nat, slots.size = 2 ^ k)
    (pos probes : UInt32)
    (hpos : pos.toNat < slots.size)
    (hprobes : probes.toNat ≤ slots.size) :
    ∃ res : Option Lookup_Result, ∃ pos' probes' : UInt32,
      find_value__loop0 slots offsets pool query cap mask pos probes = .ok (res, pos', probes') ∧
      (∀ r, res = some r → r.found = true →
        ∃ (h1 : r.idx.toNat < offsets.size) (h2 : r.idx.toNat + 1 < offsets.size),
          specSliceEq pool offsets[r.idx.toNat].toNat offsets[r.idx.toNat + 1].toNat query) ∧
      (∀ (d : Nat), probes.toNat + d < slots.size →
        (∀ (j : Nat), j < d → (hj : (pos.toNat + j) % slots.size < slots.size) →
          slots[(pos.toNat + j) % slots.size] ≠ (0 : UInt32)) →
        (∀ (hd : (pos.toNat + d) % slots.size < slots.size),
          slots[(pos.toNat + d) % slots.size] ≠ (0 : UInt32) ∧
          let idx := (slots[(pos.toNat + d) % slots.size] - 1).toNat
          ∃ (h1 : idx < offsets.size) (h2 : idx + 1 < offsets.size),
            specSliceEq pool offsets[idx].toNat offsets[idx + 1].toNat query) →
        ∃ r, res = some r ∧ r.found = true) := by
  obtain ⟨_, hslots_max, hoff_max, hpool_max, hslot_valid, hoff_bound, _⟩ := hver
  obtain ⟨k, hk⟩ := hpow
  have hmax_s : MAX_SLOTS.toNat = 4194304 := by rfl
  have hmax_e : MAX_ENTRIES.toNat = 4194304 := by rfl
  have hpow_pos : 0 < 2 ^ k := Nat.pow_pos (by decide : 0 < 2)
  have hcap_pos : 0 < slots.size := by omega
  have hmask_eq : mask = UInt32.ofNat (2 ^ k - 1) := by
    apply u32_eq
    rw [hmask, u32_sub_toNat (by simp; omega), u32_ofNat_toNat (by omega)]
    simp; omega
  generalize hm : cap.toNat - probes.toNat = rem
  induction rem generalizing pos probes with
  | zero =>
    have heq : probes = cap := u32_eq (by omega)
    subst heq
    rw [find_value__loop0]
    have hlt : ¬ (probes < probes) := by simp
    simp only [hlt, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]
    refine ⟨none, pos, probes, rfl, (fun _ h => by cases h), (fun d hd => by omega)⟩
  | succ rem ih =>
    have hplt : probes.toNat < cap.toNat := by omega
    have hplt' : probes < cap := UInt32.lt_iff_toNat_lt.mpr hplt
    have h_mcur : find_value__loop0_measure slots offsets pool query cap mask pos probes =
        .ok ((cap.toNat : Int) - (probes.toNat : Int)) := rfl
    have h_mc : find_value__loop0_m slots offsets pool query cap mask pos probes = cap.toNat - probes.toNat := by
      unfold find_value__loop0_m find_value__loop0_measure
      simp only [pure, Except.pure]; omega
    have h_nonneg : ¬ (((cap.toNat : Int) - (probes.toNat : Int)) < 0) := by omega
    let slot := slots[pos.toNat]
    have hslot_def : slot = slots[pos.toNat] := rfl
    by_cases hzero : slot = (0 : UInt32)
    · have h_body : find_value__loop0_body slots offsets pool query cap mask pos probes =
          .ok (2, some { idx := 0, found := false }, pos, probes) := by
        unfold find_value__loop0_body
        simp only [aget_ok_val slots pos.toNat hpos, ← hslot_def, hzero, decide_true, ↓reduceIte,
          bind, Except.bind, pure, Except.pure]
      rw [find_value__loop0]
      simp only [hplt', decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        h_mcur, h_body, bind, Except.bind, pure, Except.pure, h_nonneg, beq_self_eq_true]
      refine ⟨some { idx := 0, found := false }, pos, probes, rfl, ?_, ?_⟩
      · intro r hr hrf; cases hr; simp at hrf
      · intro d _ hprev hlast
        cases d with
        | zero =>
          have hpos_mod : (pos.toNat + 0) % slots.size = pos.toNat := by
            rw [Nat.add_zero]; exact Nat.mod_eq_of_lt hpos
          have hne := (hlast (by omega)).1
          simp only [hpos_mod] at hne
          exact absurd hzero hne
        | succ d' =>
          have hpos_mod : (pos.toNat + 0) % slots.size = pos.toNat := by
            rw [Nat.add_zero]; exact Nat.mod_eq_of_lt hpos
          have hne := hprev 0 (Nat.zero_lt_succ _) (by omega)
          simp only [hpos_mod] at hne
          exact absurd hzero hne
    · have hslot_nz : slot.toNat ≠ 0 := fun hz => hzero (u32_eq (by simpa using hz))
      have hslot_lt : slot.toNat < offsets.size := hslot_valid pos.toNat hpos hslot_nz
      have hsub1 : (1 : UInt32).toNat ≤ slot.toNat := by simp; omega
      let idx := slot - 1
      have hidx_def : idx = slot - 1 := rfl
      have hidx_toNat : idx.toNat = slot.toNat - 1 := u32_sub_toNat hsub1
      have hidx_lt : idx.toNat < offsets.size := by omega
      have hidx1_lt : idx.toNat + 1 < offsets.size := by omega
      have hidx_add : idx.toNat + (1 : UInt32).toNat < 4294967296 := by simp; omega
      have hidx1_toNat : (idx + 1).toNat = idx.toNat + 1 := u32_add_toNat hidx_add
      have hend_bound : offsets[idx.toNat + 1].toNat ≤ pool.size := hoff_bound (idx.toNat + 1) hidx1_lt
      obtain ⟨eqb, heqb, hspec_eq⟩ :=
        key_equal_spec pool offsets[idx.toNat] offsets[idx.toNat + 1] query hpool_max hquery hend_bound
      cases eqb with
      | true =>
        have h_body : find_value__loop0_body slots offsets pool query cap mask pos probes =
            .ok (2, some { idx := idx, found := true }, pos, probes) := by
          unfold find_value__loop0_body
          simp only [aget_ok_val slots pos.toNat hpos, ← hslot_def, hzero, decide_false,
            Bool.false_eq_true, ↓reduceIte, u32_sub_ok hsub1, ← hidx_def,
            aget_ok_val offsets idx.toNat hidx_lt, u32_add_ok hidx_add, hidx1_toNat,
            aget_ok_val offsets (idx.toNat + 1) hidx1_lt, heqb,
            bind, Except.bind, pure, Except.pure]
        rw [find_value__loop0]
        simp only [hplt', decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          h_mcur, h_body, bind, Except.bind, pure, Except.pure, h_nonneg, beq_self_eq_true]
        refine ⟨some { idx := idx, found := true }, pos, probes, rfl, ?_, ?_⟩
        · intro r hr _
          cases hr
          exact ⟨hidx_lt, hidx1_lt, hspec_eq.mp rfl⟩
        · intro _ _ _ _
          exact ⟨{ idx := idx, found := true }, rfl, rfl⟩
      | false =>
        have hpos_add : pos.toNat + (1 : UInt32).toNat < 4294967296 := by simp; omega
        have hpr_add : probes.toNat + (1 : UInt32).toNat < 4294967296 := by simp; omega
        let pos_next := (pos + 1) &&& mask
        have hpn_def : pos_next = (pos + 1) &&& mask := rfl
        have hpn_toNat : pos_next.toNat = (pos.toNat + 1) % slots.size := by
          rw [hpn_def, hmask_eq, u32_and_pow2_sub_one (pos + 1) k (by omega),
            u32_add_toNat hpos_add, hk]
          simp
        have hpn_lt : pos_next.toNat < slots.size := by
          rw [hpn_toNat]; exact Nat.mod_lt _ hcap_pos
        have hpr1_toNat : (probes + 1).toNat = probes.toNat + 1 := u32_add_toNat hpr_add
        have h_body : find_value__loop0_body slots offsets pool query cap mask pos probes =
            .ok (0, none, pos_next, probes + 1) := by
          unfold find_value__loop0_body
          simp only [aget_ok_val slots pos.toNat hpos, ← hslot_def, hzero, decide_false,
            Bool.false_eq_true, ↓reduceIte, u32_sub_ok hsub1, ← hidx_def,
            aget_ok_val offsets idx.toNat hidx_lt, u32_add_ok hidx_add, hidx1_toNat,
            aget_ok_val offsets (idx.toNat + 1) hidx1_lt, heqb,
            u32_add_ok hpos_add, ← hpn_def, u32_add_ok hpr_add,
            bind, Except.bind, pure, Except.pure]
        have h_mnext : find_value__loop0_m slots offsets pool query cap mask pos_next (probes + 1) =
            cap.toNat - (probes.toNat + 1) := by
          unfold find_value__loop0_m find_value__loop0_measure
          simp only [pure, Except.pure, hpr1_toNat]; omega
        have h_dec : (((cap.toNat : Int) - ((probes + 1).toNat : Int)) < ((cap.toNat : Int) - (probes.toNat : Int))) := by
          rw [hpr1_toNat]; omega
        have h_mlt : find_value__loop0_m slots offsets pool query cap mask pos_next (probes + 1) <
            find_value__loop0_m slots offsets pool query cap mask pos probes := by
          rw [h_mnext, h_mc]; omega
        have h_zero_ne_two : ((0 : Nat) == 2) = false := by decide
        rw [find_value__loop0]
        simp only [hplt', decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          h_body, bind, Except.bind, pure, Except.pure, h_nonneg, h_zero_ne_two,
          find_value__loop0_measure, h_dec, decide_true, h_mlt, ↓reduceDIte]
        obtain ⟨res, pos', probes', hloop, hsound, hcomp⟩ :=
          ih pos_next (probes + 1) hpn_lt (by omega) (by omega)
        refine ⟨res, pos', probes', hloop, hsound, ?_⟩
        intro d hd hprev hlast
        cases d with
        | zero =>
          have hpos_mod : (pos.toNat + 0) % slots.size = pos.toNat := by
            rw [Nat.add_zero]; exact Nat.mod_eq_of_lt hpos
          obtain ⟨_, h1', h2', hmatch⟩ := hlast (by omega)
          have hidx_eq : (slots[(pos.toNat + 0) % slots.size]'(by omega) - 1).toNat = idx.toNat := by
            simp only [hpos_mod]; rfl
          have hmatch' : specSliceEq pool offsets[idx.toNat].toNat offsets[idx.toNat + 1].toNat query := by
            simpa only [hidx_eq] using hmatch
          have htrue := hspec_eq.mpr hmatch'
          cases htrue
        | succ d' =>
          apply hcomp d' (by omega)
          · intro j hj hjb
            have hmod : (pos_next.toNat + j) % slots.size = (pos.toNat + (j + 1)) % slots.size := by
              rw [hpn_toNat, Nat.mod_add_mod, Nat.add_assoc, Nat.add_comm 1 j]
            have h1 := hprev (j + 1) (by omega) (by rw [← hmod]; exact hjb)
            simpa [hmod] using h1
          · intro hdb
            have hmod : (pos_next.toNat + d') % slots.size = (pos.toNat + (d' + 1)) % slots.size := by
              rw [hpn_toNat, Nat.mod_add_mod, Nat.add_assoc, Nat.add_comm 1 d']
            have h1 := hlast (by rw [← hmod]; exact hdb)
            simpa [hmod] using h1

/-- Soundness of `find_value`. -/
theorem find_value_sound (slots offsets : Array UInt32) (pool query : Array UInt8)
    (hver : VerifiedTable slots offsets pool)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (res : Lookup_Result) (hres : find_value slots offsets pool query = .ok res)
    (hfound : res.found = true) :
    ∃ (h1 : res.idx.toNat < offsets.size) (h2 : res.idx.toNat + 1 < offsets.size),
      specSliceEq pool offsets[res.idx.toNat].toNat offsets[res.idx.toNat + 1].toNat query := by
  have ⟨⟨k, hk⟩, hslots_max, _, _, _, _, _⟩ := hver
  have hmax_s : MAX_SLOTS.toNat = 4194304 := by rfl
  have hpow_pos : 0 < 2 ^ k := Nat.pow_pos (by decide : 0 < 2)
  have hcap_pos : 0 < slots.size := by omega
  unfold find_value at hres
  rw [u32_len_ok (by omega)] at hres
  have hcap_toNat : (UInt32.ofNat slots.size).toNat = slots.size := u32_ofNat_toNat (by omega)
  have hcap_nz : UInt32.ofNat slots.size ≠ (0 : UInt32) := by
    intro hz; have := congrArg UInt32.toNat hz; rw [hcap_toNat, UInt32.toNat_zero] at this; omega
  have hsub1 : (1 : UInt32).toNat ≤ (UInt32.ofNat slots.size).toNat := by simp; omega
  simp only [bind, Except.bind, pure, Except.pure, hcap_nz, decide_false, Bool.false_eq_true,
    ↓reduceIte, u32_sub_ok hsub1, key_hash_spec query hquery] at hres
  let mask := UInt32.ofNat slots.size - 1
  have hmask_eq : mask = UInt32.ofNat (2 ^ k - 1) := by
    apply u32_eq
    rw [u32_sub_toNat hsub1, hcap_toNat, u32_ofNat_toNat (by rw [← hk]; omega), hk]
    simp
  have hpos_lt : (specFnv1a query &&& mask).toNat < slots.size := by
    rw [hmask_eq, u32_and_pow2_sub_one (specFnv1a query) k (by rw [← hk]; omega), ← hk]
    exact Nat.mod_lt _ hcap_pos
  obtain ⟨loopRes, _, _, hloop, hsound, _⟩ :=
    find_value_loop_props slots offsets pool query hver hquery
      (UInt32.ofNat slots.size) mask hcap_toNat rfl ⟨k, hk⟩
      (specFnv1a query &&& mask) 0 hpos_lt (by simp)
  rw [hloop] at hres
  cases loopRes with
  | none =>
    cases hres; simp at hfound
  | some r =>
    have hr : res = r := by cases hres; rfl
    subst hr
    exact hsound res rfl hfound

/-- Completeness of `find_value`. -/
theorem find_value_complete (slots offsets : Array UInt32) (pool query : Array UInt8)
    (targetIdx : UInt32) (step : Nat)
    (hver : VerifiedTable slots offsets pool)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (hchain : ProbeChain slots offsets pool query targetIdx step) :
    ∃ res : Lookup_Result, find_value slots offsets pool query = .ok res ∧ res.found = true := by
  have ⟨⟨k, hk⟩, hslots_max, _, _, _, _, _⟩ := hver
  obtain ⟨hstep_lt, hprev, hslot_target, ht1, ht2, htmatch⟩ := hchain
  have hmax_s : MAX_SLOTS.toNat = 4194304 := by rfl
  have hpow_pos : 0 < 2 ^ k := Nat.pow_pos (by decide : 0 < 2)
  have hcap_pos : 0 < slots.size := by omega
  unfold find_value
  rw [u32_len_ok (by omega)]
  have hcap_toNat : (UInt32.ofNat slots.size).toNat = slots.size := u32_ofNat_toNat (by omega)
  have hcap_nz : UInt32.ofNat slots.size ≠ (0 : UInt32) := by
    intro hz; have := congrArg UInt32.toNat hz; rw [hcap_toNat, UInt32.toNat_zero] at this; omega
  have hsub1 : (1 : UInt32).toNat ≤ (UInt32.ofNat slots.size).toNat := by simp; omega
  simp only [bind, Except.bind, pure, Except.pure, hcap_nz, decide_false, Bool.false_eq_true,
    ↓reduceIte, u32_sub_ok hsub1, key_hash_spec query hquery]
  let mask := UInt32.ofNat slots.size - 1
  have hmask_eq : mask = UInt32.ofNat (2 ^ k - 1) := by
    apply u32_eq
    rw [u32_sub_toNat hsub1, hcap_toNat, u32_ofNat_toNat (by rw [← hk]; omega), hk]
    simp
  have hpos_toNat : (specFnv1a query &&& mask).toNat = (specFnv1a query).toNat % slots.size := by
    rw [hmask_eq, u32_and_pow2_sub_one (specFnv1a query) k (by rw [← hk]; omega), ← hk]
  have hpos_lt : (specFnv1a query &&& mask).toNat < slots.size := by
    rw [hpos_toNat]; exact Nat.mod_lt _ hcap_pos
  obtain ⟨loopRes, _, _, hloop, _, hcomp⟩ :=
    find_value_loop_props slots offsets pool query hver hquery
      (UInt32.ofNat slots.size) mask hcap_toNat rfl ⟨k, hk⟩
      (specFnv1a query &&& mask) 0 hpos_lt (by simp)
  rw [hloop]
  have ⟨r, hr, hrf⟩ := hcomp step (by simp; omega)
    (fun j hj hjb => by
      have hmod : ((specFnv1a query &&& mask).toNat + j) % slots.size =
          ((specFnv1a query).toNat + j) % slots.size := by
        rw [hpos_toNat, Nat.mod_add_mod]
      simp only [hmod]
      exact hprev j hj (by rw [← hmod]; exact hjb))
    (fun hdb => by
      have hmod : ((specFnv1a query &&& mask).toNat + step) % slots.size =
          ((specFnv1a query).toNat + step) % slots.size := by
        rw [hpos_toNat, Nat.mod_add_mod]
      have hst := hslot_target (by rw [← hmod]; exact hdb)
      simp only [hmod]
      have hnz : slots[((specFnv1a query).toNat + step) % slots.size] ≠ (0 : UInt32) := by
        intro hz; rw [hz] at hst; simp at hst
      have hsub_t : (slots[((specFnv1a query).toNat + step) % slots.size] - 1).toNat = targetIdx.toNat := by
        rw [u32_sub_toNat (by simp; omega), hst]; simp
      refine ⟨hnz, ?_⟩
      simpa [hsub_t] using (⟨ht1, ht2, htmatch⟩ : ∃ (h1 : targetIdx.toNat < offsets.size) (h2 : targetIdx.toNat + 1 < offsets.size),
        specSliceEq pool offsets[targetIdx.toNat].toNat offsets[targetIdx.toNat + 1].toNat query))
  rw [hr]
  exact ⟨r, rfl, hrf⟩

/-- No-fault theorem for `find_value`. -/
theorem find_value_ok (slots offsets : Array UInt32) (pool query : Array UInt8)
    (hver : VerifiedTable slots offsets pool)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat) :
    find_value_no_fault slots offsets pool query := by
  have ⟨⟨k, hk⟩, hslots_max, _, _, _, _, _⟩ := hver
  have hmax_s : MAX_SLOTS.toNat = 4194304 := by rfl
  have hpow_pos : 0 < 2 ^ k := Nat.pow_pos (by decide : 0 < 2)
  have hcap_pos : 0 < slots.size := by omega
  unfold find_value_no_fault find_value
  rw [u32_len_ok (by omega)]
  have hcap_toNat : (UInt32.ofNat slots.size).toNat = slots.size := u32_ofNat_toNat (by omega)
  have hcap_nz : UInt32.ofNat slots.size ≠ (0 : UInt32) := by
    intro hz; have := congrArg UInt32.toNat hz; rw [hcap_toNat, UInt32.toNat_zero] at this; omega
  have hsub1 : (1 : UInt32).toNat ≤ (UInt32.ofNat slots.size).toNat := by simp; omega
  simp only [bind, Except.bind, pure, Except.pure, hcap_nz, decide_false, Bool.false_eq_true,
    ↓reduceIte, u32_sub_ok hsub1, key_hash_spec query hquery]
  let mask := UInt32.ofNat slots.size - 1
  have hmask_eq : mask = UInt32.ofNat (2 ^ k - 1) := by
    apply u32_eq
    rw [u32_sub_toNat hsub1, hcap_toNat, u32_ofNat_toNat (by rw [← hk]; omega), hk]
    simp
  have hpos_lt : (specFnv1a query &&& mask).toNat < slots.size := by
    rw [hmask_eq, u32_and_pow2_sub_one (specFnv1a query) k (by rw [← hk]; omega), ← hk]
    exact Nat.mod_lt _ hcap_pos
  obtain ⟨loopRes, _, _, hloop, _, _⟩ :=
    find_value_loop_props slots offsets pool query hver hquery
      (UInt32.ofNat slots.size) mask hcap_toNat rfl ⟨k, hk⟩
      (specFnv1a query &&& mask) 0 hpos_lt (by simp)
  rw [hloop]
  cases loopRes <;> rfl

theorem find_value_ok_witness :
    ∃ (slots offsets : Array UInt32) (pool query : Array UInt8)
      (_ : VerifiedTable slots offsets pool)
      (_ : query.size ≤ MAX_POOL_BYTES.toNat), True := by
  refine ⟨#[0], #[0], #[], #[], ?_, Nat.zero_le _, trivial⟩
  refine ⟨⟨0, by rfl⟩, by show 1 ≤ 4194304; omega, by show 1 ≤ 4194304 + 1; omega, Nat.zero_le _, ?_, ?_, ?_⟩
  · intro p hp hnz; have : p = 0 := by simp at hp; omega
    subst this; simp at hnz
  · intro i hi; have : i = 0 := by simp at hi; omega
    subst this; exact Nat.zero_le _
  · intro i hi; simp at hi

-- ============================================================================
-- 5. token_span
-- ============================================================================

/-- Exact functional specification of `token_span`. -/
theorem token_span_spec (key_tokens : Array UInt32) (key_idx : UInt32)
    (hsz : key_tokens.size ≤ MAX_ENTRIES.toNat + 1) :
    token_span key_tokens key_idx = .ok (specTokenSpan key_tokens key_idx) := by
  have hmax : MAX_ENTRIES.toNat = 4194304 := by rfl
  unfold token_span specTokenSpan
  rw [u32_len_ok (by omega)]
  simp only [bind, Except.bind, pure, Except.pure]
  have hn : (UInt32.ofNat key_tokens.size).toNat = key_tokens.size := u32_ofNat_toNat (by omega)
  by_cases hlt2 : UInt32.ofNat key_tokens.size < (2 : UInt32)
  · have hlt2' : key_tokens.size < 2 := by
      have := UInt32.lt_iff_toNat_lt.mp hlt2; simp [hn] at this; exact this
    simp [hlt2, show ¬ (2 ≤ key_tokens.size ∧ key_idx.toNat < key_tokens.size - 1) by omega]
  · have hge2 : 2 ≤ key_tokens.size := by
      have := mt UInt32.lt_iff_toNat_lt.mpr hlt2; simp [hn] at this; exact this
    simp only [hlt2, decide_false, Bool.false_eq_true, ↓reduceIte]
    have hsub1 : (1 : UInt32).toNat ≤ (UInt32.ofNat key_tokens.size).toNat := by simp; omega
    rw [u32_sub_ok hsub1]
    have hnm1 : (UInt32.ofNat key_tokens.size - 1).toNat = key_tokens.size - 1 := by
      rw [u32_sub_toNat hsub1, hn]; simp
    by_cases hge : key_idx ≥ UInt32.ofNat key_tokens.size - 1
    · have hge' : key_idx.toNat ≥ key_tokens.size - 1 := by
        have := UInt32.le_iff_toNat_le.mp hge; omega
      simp [hge, show ¬ (2 ≤ key_tokens.size ∧ key_idx.toNat < key_tokens.size - 1) by omega]
    · have hidx_lt : key_idx.toNat < key_tokens.size - 1 := by
        have := mt UInt32.le_iff_toNat_le.mpr hge; omega
      have hcond : 2 ≤ key_tokens.size ∧ key_idx.toNat < key_tokens.size - 1 := ⟨hge2, hidx_lt⟩
      simp only [hge, decide_false, Bool.false_eq_true, ↓reduceIte, hcond]
      have hidx_add : key_idx.toNat + (1 : UInt32).toNat < 4294967296 := by simp; omega
      have hidx1_toNat : (key_idx + 1).toNat = key_idx.toNat + 1 := u32_add_toNat hidx_add
      rw [aget_ok_val key_tokens key_idx.toNat (by omega), u32_add_ok hidx_add]
      simp only [hidx1_toNat]
      rw [aget_ok_val key_tokens (key_idx.toNat + 1) (by omega)]
      by_cases hes : (key_tokens[key_idx.toNat + 1]'(by omega)) < (key_tokens[key_idx.toNat]'(by omega))
      · simp only [hes, decide_true, ↓reduceIte, and_self, ↓reduceDIte]
      · have hle : (key_tokens[key_idx.toNat]'(by omega)).toNat ≤ (key_tokens[key_idx.toNat + 1]'(by omega)).toNat := by
          have := mt UInt32.lt_iff_toNat_lt.mpr hes; omega
        simp only [hes, decide_false, Bool.false_eq_true, ↓reduceIte, u32_sub_ok hle, and_self, ↓reduceDIte]

/-- Bounds theorem for `token_span`: returned span lies inside `[0, tokens_len]`. -/
theorem token_span_bounds (key_tokens : Array UInt32) (key_idx : UInt32) (tokens_len : Nat)
    (hsz : key_tokens.size ≤ MAX_ENTRIES.toNat + 1)
    (hbound : ∀ (i : Nat), (hi : i < key_tokens.size) → key_tokens[i].toNat ≤ tokens_len)
    (hasc : ∀ (i : Nat), (hi : i + 1 < key_tokens.size) → key_tokens[i].toNat ≤ key_tokens[i + 1].toNat) :
    ∃ sp : Span, token_span key_tokens key_idx = .ok sp ∧
      sp.start.toNat + sp.count.toNat ≤ tokens_len := by
  refine ⟨specTokenSpan key_tokens key_idx, token_span_spec key_tokens key_idx hsz, ?_⟩
  unfold specTokenSpan
  split
  · rename_i h
    have hle : (key_tokens[key_idx.toNat]'(by omega)).toNat ≤ (key_tokens[key_idx.toNat + 1]'(by omega)).toNat :=
      hasc key_idx.toNat (by omega)
    have hnotlt : ¬ (key_tokens[key_idx.toNat + 1]'(by omega) < key_tokens[key_idx.toNat]'(by omega)) := by
      intro hlt; have := UInt32.lt_iff_toNat_lt.mp hlt; omega
    simp only [hnotlt, ↓reduceIte]
    rw [u32_sub_toNat hle]
    have hb := hbound (key_idx.toNat + 1) (by omega)
    omega
  · simp

/-- No-fault theorem for `token_span`. -/
theorem token_span_ok (key_tokens : Array UInt32) (key_idx : UInt32)
    (hsz : key_tokens.size ≤ MAX_ENTRIES.toNat + 1) :
    token_span_no_fault key_tokens key_idx := by
  unfold token_span_no_fault
  rw [token_span_spec key_tokens key_idx hsz]
  rfl

theorem token_span_ok_witness :
    ∃ (key_tokens : Array UInt32) (_key_idx : UInt32)
      (_ : key_tokens.size ≤ MAX_ENTRIES.toNat + 1), True :=
  ⟨#[0, 0], 0, by show 2 ≤ 4194304 + 1; omega, trivial⟩

-- ============================================================================
-- 6. pack_token and unpack_token
-- ============================================================================

private theorem nat_or_add_shift (a b k : Nat) (ha : a < 2 ^ k) :
    a ||| (b * 2 ^ k) = a + b * 2 ^ k := by
  have h1 : b * 2 ^ k = 2 ^ k * b := Nat.mul_comm b (2 ^ k)
  rw [h1, Nat.add_comm]
  apply Nat.eq_of_testBit_eq
  intro i
  rw [Nat.testBit_or, Nat.testBit_two_pow_mul, Nat.testBit_two_pow_mul_add b ha]
  by_cases hi : i < k
  · have hge : ¬ i ≥ k := by omega
    simp [hi, hge]
  · have hge : i ≥ k := by omega
    have ha0 : a.testBit i = false :=
      Nat.testBit_lt_two_pow (Nat.lt_of_lt_of_le ha (Nat.pow_le_pow_right (by decide : 0 < 2) (by omega)))
    simp [hi, hge, ha0]

private theorem u64_pack_toNat (t : Token)
    (hlid : t.lid.toNat < 4096) (hrid : t.rid.toNat < 4096)
    (hval : t.value_idx.toNat < 16777216) :
    pack_token t = .ok (UInt64.ofNat
      (t.lid.toNat + t.rid.toNat * 2 ^ 12 + t.cost.toNat * 2 ^ 24 + t.value_idx.toNat * 2 ^ 40)) := by
  have hcost : t.cost.toNat < 65536 := UInt16.toNat_lt t.cost
  have htot : t.lid.toNat + t.rid.toNat * 2 ^ 12 + t.cost.toNat * 2 ^ 24 + t.value_idx.toNat * 2 ^ 40 <
      18446744073709551616 := by omega
  unfold pack_token raven_shl_raw_u64
  simp only [pure, Except.pure]
  congr 1
  apply u64_eq
  have ha : ((raven_ofint_u64 (t.lid.toNat : Int)) &&& (4095 : UInt64)).toNat = t.lid.toNat := by
    rw [ofint_u64_nat, Nat.mod_eq_of_lt (by omega), UInt64.toNat_and,
      u64_ofNat_toNat (by omega), show (4095 : UInt64).toNat = 2 ^ 12 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt (by omega)]
  have hb_base : ((raven_ofint_u64 (t.rid.toNat : Int)) &&& (4095 : UInt64)).toNat = t.rid.toNat := by
    rw [ofint_u64_nat, Nat.mod_eq_of_lt (by omega), UInt64.toNat_and,
      u64_ofNat_toNat (by omega), show (4095 : UInt64).toNat = 2 ^ 12 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt (by omega)]
  have hc_base : ((raven_ofint_u64 (t.cost.toNat : Int)) &&& (65535 : UInt64)).toNat = t.cost.toNat := by
    rw [ofint_u64_nat, Nat.mod_eq_of_lt (by omega), UInt64.toNat_and,
      u64_ofNat_toNat (by omega), show (65535 : UInt64).toNat = 2 ^ 16 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt (by omega)]
  have hd_base : ((raven_ofint_u64 (t.value_idx.toNat : Int)) &&& (16777215 : UInt64)).toNat = t.value_idx.toNat := by
    rw [ofint_u64_nat, Nat.mod_eq_of_lt (by omega), UInt64.toNat_and,
      u64_ofNat_toNat (by omega), show (16777215 : UInt64).toNat = 2 ^ 24 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt (by omega)]
  have hb : (raven_ofint_u64 (((raven_ofint_u64 (t.rid.toNat : Int) &&& (4095 : UInt64)).toNat : Int) * 2 ^ (12 : Int).toNat)).toNat =
      t.rid.toNat * 2 ^ 12 := by
    rw [hb_base]
    have : (((t.rid.toNat : Int) * 2 ^ (12 : Int).toNat)) = ((t.rid.toNat * 2 ^ 12 : Nat) : Int) := by
      simp
    rw [this, ofint_u64_nat, Nat.mod_eq_of_lt (by omega), u64_ofNat_toNat (by omega)]
  have hc : (raven_ofint_u64 (((raven_ofint_u64 (t.cost.toNat : Int) &&& (65535 : UInt64)).toNat : Int) * 2 ^ (24 : Int).toNat)).toNat =
      t.cost.toNat * 2 ^ 24 := by
    rw [hc_base]
    have : (((t.cost.toNat : Int) * 2 ^ (24 : Int).toNat)) = ((t.cost.toNat * 2 ^ 24 : Nat) : Int) := by
      simp
    rw [this, ofint_u64_nat, Nat.mod_eq_of_lt (by omega), u64_ofNat_toNat (by omega)]
  have hd : (raven_ofint_u64 (((raven_ofint_u64 (t.value_idx.toNat : Int) &&& (16777215 : UInt64)).toNat : Int) * 2 ^ (40 : Int).toNat)).toNat =
      t.value_idx.toNat * 2 ^ 40 := by
    rw [hd_base]
    have : (((t.value_idx.toNat : Int) * 2 ^ (40 : Int).toNat)) = ((t.value_idx.toNat * 2 ^ 40 : Nat) : Int) := by
      simp
    rw [this, ofint_u64_nat, Nat.mod_eq_of_lt (by omega), u64_ofNat_toNat (by omega)]
  rw [UInt64.toNat_or, UInt64.toNat_or, UInt64.toNat_or, ha, hb, hc, hd, u64_ofNat_toNat htot]
  have hor1 : t.lid.toNat ||| t.rid.toNat * 2 ^ 12 = t.lid.toNat + t.rid.toNat * 2 ^ 12 :=
    nat_or_add_shift _ _ 12 (by omega)
  have hor2 : (t.lid.toNat + t.rid.toNat * 2 ^ 12) ||| t.cost.toNat * 2 ^ 24 =
      t.lid.toNat + t.rid.toNat * 2 ^ 12 + t.cost.toNat * 2 ^ 24 :=
    nat_or_add_shift _ _ 24 (by omega)
  have hor3 : (t.lid.toNat + t.rid.toNat * 2 ^ 12 + t.cost.toNat * 2 ^ 24) ||| t.value_idx.toNat * 2 ^ 40 =
      t.lid.toNat + t.rid.toNat * 2 ^ 12 + t.cost.toNat * 2 ^ 24 + t.value_idx.toNat * 2 ^ 40 :=
    nat_or_add_shift _ _ 40 (by omega)
  rw [hor1, hor2, hor3]

/-- Tokens decode to what was encoded (design 5.4). -/
theorem unpack_pack (t : Token)
    (hlid : t.lid.toNat < 4096) (hrid : t.rid.toNat < 4096)
    (hval : t.value_idx.toNat < 16777216) :
    ∃ raw : UInt64, pack_token t = .ok raw ∧ unpack_token raw = .ok t := by
  have hcost : t.cost.toNat < 65536 := UInt16.toNat_lt t.cost
  let n := t.lid.toNat + t.rid.toNat * 2 ^ 12 + t.cost.toNat * 2 ^ 24 + t.value_idx.toNat * 2 ^ 40
  have hn_lt : n < 18446744073709551616 := by omega
  refine ⟨UInt64.ofNat n, u64_pack_toNat t hlid hrid hval, ?_⟩
  unfold unpack_token raven_shr_raw_u64
  simp only [pure, Except.pure]
  congr 1
  have hraw : (UInt64.ofNat n).toNat = n := u64_ofNat_toNat hn_lt
  have hdiv12 : ((n : Int) / 2 ^ (12 : Int).toNat) = ((n / 2 ^ 12 : Nat) : Int) := by simp
  have hdiv24 : ((n : Int) / 2 ^ (24 : Int).toNat) = ((n / 2 ^ 24 : Nat) : Int) := by simp
  have hdiv40 : ((n : Int) / 2 ^ (40 : Int).toNat) = ((n / 2 ^ 40 : Nat) : Int) := by simp
  have h1 : raven_ofint_u16 (((UInt64.ofNat n &&& (4095 : UInt64)).toNat : Int)) = t.lid := by
    rw [UInt64.toNat_and, hraw, show (4095 : UInt64).toNat = 2 ^ 12 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat]
    apply u16_eq
    have : n % 2 ^ 12 = t.lid.toNat := by omega
    rw [this, Nat.mod_eq_of_lt (by omega), u16_ofNat_toNat (by omega)]
  have h2 : raven_ofint_u16 (((raven_ofint_u64 ((UInt64.ofNat n).toNat / 2 ^ (12 : Int).toNat) &&& (4095 : UInt64)).toNat : Int)) = t.rid := by
    rw [hraw, hdiv12, ofint_u64_nat, Nat.mod_eq_of_lt (by omega), UInt64.toNat_and,
      u64_ofNat_toNat (by omega), show (4095 : UInt64).toNat = 2 ^ 12 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat]
    apply u16_eq
    have : (n / 2 ^ 12) % 2 ^ 12 = t.rid.toNat := by omega
    rw [this, Nat.mod_eq_of_lt (by omega), u16_ofNat_toNat (by omega)]
  have h3 : raven_ofint_u16 (((raven_ofint_u64 ((UInt64.ofNat n).toNat / 2 ^ (24 : Int).toNat) &&& (65535 : UInt64)).toNat : Int)) = t.cost := by
    rw [hraw, hdiv24, ofint_u64_nat, Nat.mod_eq_of_lt (by omega), UInt64.toNat_and,
      u64_ofNat_toNat (by omega), show (65535 : UInt64).toNat = 2 ^ 16 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat]
    apply u16_eq
    have : (n / 2 ^ 24) % 2 ^ 16 = t.cost.toNat := by omega
    rw [this, Nat.mod_eq_of_lt (by omega), u16_ofNat_toNat (by omega)]
  have h4 : raven_ofint_u32 (((raven_ofint_u64 ((UInt64.ofNat n).toNat / 2 ^ (40 : Int).toNat) &&& (16777215 : UInt64)).toNat : Int)) = t.value_idx := by
    rw [hraw, hdiv40, ofint_u64_nat, Nat.mod_eq_of_lt (by omega), UInt64.toNat_and,
      u64_ofNat_toNat (by omega), show (16777215 : UInt64).toNat = 2 ^ 24 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, ofint_u32_nat]
    apply u32_eq
    have : (n / 2 ^ 40) % 2 ^ 24 = t.value_idx.toNat := by omega
    rw [this, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
  cases t
  simp only [Token.mk.injEq] at *
  exact ⟨h1, h2, h3, h4⟩

/-- Encoding an unpacked 64-bit word recovers the exact word. -/
theorem pack_unpack (raw : UInt64) :
    ∃ t : Token, unpack_token raw = .ok t ∧ pack_token t = .ok raw := by
  let n := raw.toNat
  have hn_lt : n < 18446744073709551616 := UInt64.toNat_lt raw
  have hdiv12 : ((n : Int) / 2 ^ (12 : Int).toNat) = ((n / 2 ^ 12 : Nat) : Int) := by simp
  have hdiv24 : ((n : Int) / 2 ^ (24 : Int).toNat) = ((n / 2 ^ 24 : Nat) : Int) := by simp
  have hdiv40 : ((n : Int) / 2 ^ (40 : Int).toNat) = ((n / 2 ^ 40 : Nat) : Int) := by simp
  let t : Token := {
    lid := UInt16.ofNat (n % 2 ^ 12),
    rid := UInt16.ofNat ((n / 2 ^ 12) % 2 ^ 12),
    cost := UInt16.ofNat ((n / 2 ^ 24) % 2 ^ 16),
    value_idx := UInt32.ofNat ((n / 2 ^ 40) % 2 ^ 24)
  }
  have hlid : t.lid.toNat = n % 2 ^ 12 := u16_ofNat_toNat (by omega)
  have hrid : t.rid.toNat = (n / 2 ^ 12) % 2 ^ 12 := u16_ofNat_toNat (by omega)
  have hcost : t.cost.toNat = (n / 2 ^ 24) % 2 ^ 16 := u16_ofNat_toNat (by omega)
  have hval : t.value_idx.toNat = (n / 2 ^ 40) % 2 ^ 24 := u32_ofNat_toNat (by omega)
  refine ⟨t, ?_, ?_⟩
  · unfold unpack_token raven_shr_raw_u64
    simp only [pure, Except.pure]
    congr 1
    show Token.mk _ _ _ _ = t
    congr 1
    · rw [UInt64.toNat_and, show (4095 : UInt64).toNat = 2 ^ 12 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat, Nat.mod_eq_of_lt (by omega)]
    · rw [hdiv12, ofint_u64_nat, Nat.mod_eq_of_lt (by omega), UInt64.toNat_and,
        u64_ofNat_toNat (by omega), show (4095 : UInt64).toNat = 2 ^ 12 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat, Nat.mod_eq_of_lt (by omega)]
    · rw [hdiv24, ofint_u64_nat, Nat.mod_eq_of_lt (by omega), UInt64.toNat_and,
        u64_ofNat_toNat (by omega), show (65535 : UInt64).toNat = 2 ^ 16 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat, Nat.mod_eq_of_lt (by omega)]
    · rw [hdiv40, ofint_u64_nat, Nat.mod_eq_of_lt (by omega), UInt64.toNat_and,
        u64_ofNat_toNat (by omega), show (16777215 : UInt64).toNat = 2 ^ 24 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod, ofint_u32_nat, Nat.mod_eq_of_lt (by omega)]
  · rw [u64_pack_toNat t (by omega) (by omega) (by omega)]
    congr 1
    apply u64_eq
    have hsum : t.lid.toNat + t.rid.toNat * 2 ^ 12 + t.cost.toNat * 2 ^ 24 + t.value_idx.toNat * 2 ^ 40 = n := by
      rw [hlid, hrid, hcost, hval]; omega
    rw [hsum, u64_ofNat_toNat hn_lt]

/-- No-fault theorem for `pack_token` (unconditional). -/
theorem pack_token_ok (t : Token) : pack_token_no_fault t := by
  unfold pack_token_no_fault pack_token
  rfl

/-- No-fault theorem for `unpack_token` (unconditional). -/
theorem unpack_token_ok (raw : UInt64) : unpack_token_no_fault raw := by
  unfold unpack_token_no_fault unpack_token
  rfl

-- ============================================================================
-- 7. edge_cost
-- ============================================================================

/-- Functional specification of `edge_cost`. -/
theorem edge_cost_spec (conns : Array Int16) (pos_count : UInt32) (rid lid : UInt16)
    (hpos : pos_count.toNat ≤ MAX_POS_COUNT.toNat)
    (hrid : rid.toNat < pos_count.toNat)
    (hlid : lid.toNat < pos_count.toNat)
    (hconns : conns.size = pos_count.toNat * pos_count.toNat) :
    edge_cost conns pos_count rid lid =
      .ok (conns[rid.toNat * pos_count.toNat + lid.toNat]'(by
        have h1 : (rid.toNat + 1) * pos_count.toNat ≤ pos_count.toNat * pos_count.toNat :=
          Nat.mul_le_mul_right pos_count.toNat (by omega)
        rw [Nat.add_mul, Nat.one_mul] at h1
        omega)) := by
  have hmax : MAX_POS_COUNT.toNat = 2672 := by rfl
  have hrid_lt : rid.toNat < 4294967296 := by omega
  have hlid_lt : lid.toNat < 4294967296 := by omega
  have hmul_bound : rid.toNat * pos_count.toNat < 2672 * 2672 := by
    have h1 : rid.toNat * pos_count.toNat ≤ 2671 * 2672 := Nat.mul_le_mul (by omega) (by omega)
    omega
  have hmul_lt : (UInt32.ofNat rid.toNat).toNat * pos_count.toNat < 4294967296 := by
    rw [u32_ofNat_toNat hrid_lt]; omega
  have hadd_lt : (UInt32.ofNat rid.toNat * pos_count).toNat + (UInt32.ofNat lid.toNat).toNat < 4294967296 := by
    rw [u32_mul_toNat hmul_lt, u32_ofNat_toNat hrid_lt, u32_ofNat_toNat hlid_lt]; omega
  have hidx_toNat : (UInt32.ofNat rid.toNat * pos_count + UInt32.ofNat lid.toNat).toNat =
      rid.toNat * pos_count.toNat + lid.toNat := by
    rw [u32_add_toNat hadd_lt, u32_mul_toNat hmul_lt, u32_ofNat_toNat hrid_lt, u32_ofNat_toNat hlid_lt]
  have hidx_lt : rid.toNat * pos_count.toNat + lid.toNat < conns.size := by
    have h1 : (rid.toNat + 1) * pos_count.toNat ≤ pos_count.toNat * pos_count.toNat :=
      Nat.mul_le_mul_right pos_count.toNat (by omega)
    rw [Nat.add_mul, Nat.one_mul] at h1
    omega
  unfold edge_cost
  rw [ofint_u32_nat rid.toNat, Nat.mod_eq_of_lt hrid_lt,
      ofint_u32_nat lid.toNat, Nat.mod_eq_of_lt hlid_lt]
  rw [u32_mul_ok hmul_lt]
  simp only [bind, Except.bind]
  rw [u32_add_ok hadd_lt]
  simp only [hidx_toNat]
  rw [aget_ok_val conns (rid.toNat * pos_count.toNat + lid.toNat) hidx_lt]

/-- No-fault theorem for `edge_cost`. -/
theorem edge_cost_ok (conns : Array Int16) (pos_count : UInt32) (rid lid : UInt16)
    (hpos : pos_count.toNat ≤ MAX_POS_COUNT.toNat)
    (hrid : rid.toNat < pos_count.toNat)
    (hlid : lid.toNat < pos_count.toNat)
    (hconns : conns.size = pos_count.toNat * pos_count.toNat) :
    edge_cost_no_fault conns pos_count rid lid := by
  unfold edge_cost_no_fault
  rw [edge_cost_spec conns pos_count rid lid hpos hrid hlid hconns]
  rfl

theorem edge_cost_ok_witness :
    ∃ (conns : Array Int16) (pos_count : UInt32) (rid lid : UInt16)
      (_ : pos_count.toNat ≤ MAX_POS_COUNT.toNat)
      (_ : rid.toNat < pos_count.toNat)
      (_ : lid.toNat < pos_count.toNat)
      (_ : conns.size = pos_count.toNat * pos_count.toNat), True :=
  ⟨#[0], 1, 0, 0, by show 1 ≤ 2672; omega, by decide, by decide, by rfl, trivial⟩

-- ============================================================================
-- 8. pack_pos_pair and unpack_pos_pair (v3 compact token POS table)
-- ============================================================================

private theorem u32_pack_pos_pair_toNat (lid rid cost_hi : UInt16)
    (hlid : lid.toNat < 2 ^ 12)
    (hrid : rid.toNat < 2 ^ 12)
    (hchi : cost_hi.toNat < 2 ^ 8) :
    pack_pos_pair lid rid cost_hi =
      .ok (UInt32.ofNat (lid.toNat + rid.toNat * 2 ^ 12 + cost_hi.toNat * 2 ^ 24)) := by
  unfold pack_pos_pair raven_shl_raw_u32
  simp only [pure, Except.pure]
  congr 1
  apply u32_eq
  have ha : (raven_ofint_u32 (lid.toNat : Int) &&& (4095 : UInt32)).toNat = lid.toNat := by
    rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), UInt32.toNat_and,
      u32_ofNat_toNat (by omega), show (4095 : UInt32).toNat = 2 ^ 12 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt hlid]
  have hb_in : (raven_ofint_u32 (rid.toNat : Int) &&& (4095 : UInt32)).toNat = rid.toNat := by
    rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), UInt32.toNat_and,
      u32_ofNat_toNat (by omega), show (4095 : UInt32).toNat = 2 ^ 12 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt hrid]
  have hb : (raven_ofint_u32 (((raven_ofint_u32 (rid.toNat : Int) &&& (4095 : UInt32)).toNat : Int) * 2 ^ (12 : Int).toNat)).toNat =
      rid.toNat * 2 ^ 12 := by
    rw [hb_in]
    change (raven_ofint_u32 ((rid.toNat * 2 ^ 12 : Nat) : Int)).toNat = rid.toNat * 2 ^ 12
    rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
  have hc_in : (raven_ofint_u32 (cost_hi.toNat : Int) &&& (255 : UInt32)).toNat = cost_hi.toNat := by
    rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), UInt32.toNat_and,
      u32_ofNat_toNat (by omega), show (255 : UInt32).toNat = 2 ^ 8 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt hchi]
  have hc : (raven_ofint_u32 (((raven_ofint_u32 (cost_hi.toNat : Int) &&& (255 : UInt32)).toNat : Int) * 2 ^ (24 : Int).toNat)).toNat =
      cost_hi.toNat * 2 ^ 24 := by
    rw [hc_in]
    change (raven_ofint_u32 ((cost_hi.toNat * 2 ^ 24 : Nat) : Int)).toNat = cost_hi.toNat * 2 ^ 24
    rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
  have h1 : lid.toNat ||| rid.toNat * 2 ^ 12 = lid.toNat + rid.toNat * 2 ^ 12 :=
    nat_or_add_shift lid.toNat rid.toNat 12 hlid
  have h2 : (lid.toNat + rid.toNat * 2 ^ 12) ||| cost_hi.toNat * 2 ^ 24 =
      lid.toNat + rid.toNat * 2 ^ 12 + cost_hi.toNat * 2 ^ 24 :=
    nat_or_add_shift (lid.toNat + rid.toNat * 2 ^ 12) cost_hi.toNat 24 (by omega)
  rw [UInt32.toNat_or, UInt32.toNat_or, ha, hb, hc, h1, h2, u32_ofNat_toNat (by omega)]

/-- Roundtrip: `unpack_pos_pair (pack_pos_pair lid rid cost_hi)` recovers `(lid, rid, cost_hi)`. -/
theorem unpack_pack_pos_pair (lid rid cost_hi : UInt16)
    (hlid : lid.toNat < 2 ^ 12)
    (hrid : rid.toNat < 2 ^ 12)
    (hchi : cost_hi.toNat < 2 ^ 8) :
    ∃ raw : UInt32,
      pack_pos_pair lid rid cost_hi = .ok raw ∧
      unpack_pos_pair raw = .ok { lid := lid, rid := rid, cost_hi := cost_hi } := by
  let n : Nat := lid.toNat + rid.toNat * 2 ^ 12 + cost_hi.toNat * 2 ^ 24
  have hn_lt : n < 4294967296 := by omega
  refine ⟨UInt32.ofNat n, u32_pack_pos_pair_toNat lid rid cost_hi hlid hrid hchi, ?_⟩
  unfold unpack_pos_pair raven_shr_raw_u32
  simp only [pure, Except.pure]
  congr 1
  have hr : (UInt32.ofNat n).toNat = n := u32_ofNat_toNat hn_lt
  have hdiv12 : ((UInt32.ofNat n).toNat : Int) / 2 ^ (12 : Int).toNat =
      ((n / 2 ^ 12 : Nat) : Int) := by rw [hr]; rfl
  have hdiv24 : ((UInt32.ofNat n).toNat : Int) / 2 ^ (24 : Int).toNat =
      ((n / 2 ^ 24 : Nat) : Int) := by rw [hr]; rfl
  show Pos_Pair.mk _ _ _ = Pos_Pair.mk lid rid cost_hi
  congr 1
  · apply u16_eq
    rw [UInt32.toNat_and, hr, show (4095 : UInt32).toNat = 2 ^ 12 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat,
      show n % 2 ^ 12 = lid.toNat by omega, Nat.mod_eq_of_lt (by omega), u16_ofNat_toNat (by omega)]
  · apply u16_eq
    rw [hdiv12, ofint_u32_nat, Nat.mod_eq_of_lt (by omega), UInt32.toNat_and,
      u32_ofNat_toNat (by omega), show (4095 : UInt32).toNat = 2 ^ 12 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat,
      show (n / 2 ^ 12) % 2 ^ 12 = rid.toNat by omega, Nat.mod_eq_of_lt (by omega),
      u16_ofNat_toNat (by omega)]
  · apply u16_eq
    rw [hdiv24, ofint_u32_nat, Nat.mod_eq_of_lt (by omega), UInt32.toNat_and,
      u32_ofNat_toNat (by omega), show (255 : UInt32).toNat = 2 ^ 8 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat,
      show (n / 2 ^ 24) % 2 ^ 8 = cost_hi.toNat by omega, Nat.mod_eq_of_lt (by omega),
      u16_ofNat_toNat (by omega)]

/-- Inverse roundtrip: `pack_pos_pair (unpack_pos_pair raw)` recovers `raw`. -/
theorem pack_unpack_pos_pair (raw : UInt32) :
    ∃ pp : Pos_Pair, unpack_pos_pair raw = .ok pp ∧ pack_pos_pair pp.lid pp.rid pp.cost_hi = .ok raw := by
  let n := raw.toNat
  have hn_lt : n < 4294967296 := raw.toBitVec.isLt
  have hdiv12 : (raw.toNat : Int) / 2 ^ (12 : Int).toNat = ((n / 2 ^ 12 : Nat) : Int) := rfl
  have hdiv24 : (raw.toNat : Int) / 2 ^ (24 : Int).toNat = ((n / 2 ^ 24 : Nat) : Int) := rfl
  let pp : Pos_Pair := {
    lid := UInt16.ofNat (n % 2 ^ 12),
    rid := UInt16.ofNat ((n / 2 ^ 12) % 2 ^ 12),
    cost_hi := UInt16.ofNat ((n / 2 ^ 24) % 2 ^ 8)
  }
  have hlid : pp.lid.toNat = n % 2 ^ 12 := u16_ofNat_toNat (by omega)
  have hrid : pp.rid.toNat = (n / 2 ^ 12) % 2 ^ 12 := u16_ofNat_toNat (by omega)
  have hchi : pp.cost_hi.toNat = (n / 2 ^ 24) % 2 ^ 8 := u16_ofNat_toNat (by omega)
  refine ⟨pp, ?_, ?_⟩
  · unfold unpack_pos_pair raven_shr_raw_u32
    simp only [pure, Except.pure]
    congr 1
    show Pos_Pair.mk _ _ _ = pp
    congr 1
    · rw [UInt32.toNat_and, show (4095 : UInt32).toNat = 2 ^ 12 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat, Nat.mod_eq_of_lt (by omega)]
    · rw [hdiv12, ofint_u32_nat, Nat.mod_eq_of_lt (by omega), UInt32.toNat_and,
        u32_ofNat_toNat (by omega), show (4095 : UInt32).toNat = 2 ^ 12 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat, Nat.mod_eq_of_lt (by omega)]
    · rw [hdiv24, ofint_u32_nat, Nat.mod_eq_of_lt (by omega), UInt32.toNat_and,
        u32_ofNat_toNat (by omega), show (255 : UInt32).toNat = 2 ^ 8 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod, ofint_u16_nat, Nat.mod_eq_of_lt (by omega)]
  · rw [u32_pack_pos_pair_toNat pp.lid pp.rid pp.cost_hi (by omega) (by omega) (by omega)]
    congr 1
    apply u32_eq
    have hsum : pp.lid.toNat + pp.rid.toNat * 2 ^ 12 + pp.cost_hi.toNat * 2 ^ 24 = n := by
      rw [hlid, hrid, hchi]; omega
    rw [hsum, u32_ofNat_toNat hn_lt]

theorem pack_pos_pair_ok (lid rid cost_hi : UInt16) : pack_pos_pair_no_fault lid rid cost_hi := by
  unfold pack_pos_pair_no_fault pack_pos_pair
  rfl

theorem unpack_pos_pair_ok (raw : UInt32) : unpack_pos_pair_no_fault raw := by
  unfold unpack_pos_pair_no_fault unpack_pos_pair
  rfl

-- ============================================================================
-- 9. pack_compact_token and unpack_compact_token (v3 48-bit compact token)
-- ============================================================================

private theorem pack_compact_token_vals (value_idx pair_id : UInt32) (cost_lo : UInt16)
    (hval : value_idx.toNat < 2 ^ 20)
    (hpid : pair_id.toNat < 2 ^ 14)
    (hclo : cost_lo.toNat < 2 ^ 14) :
    pack_compact_token value_idx pair_id cost_lo =
      .ok {
        w0 := UInt32.ofNat (value_idx.toNat + (pair_id.toNat % 2 ^ 12) * 2 ^ 20),
        w1 := UInt16.ofNat (pair_id.toNat / 2 ^ 12 + cost_lo.toNat * 4)
      } := by
  unfold pack_compact_token raven_shl_raw_u32 raven_shr_raw_u32 raven_shl_raw_u16
  simp only [pure, Except.pure]
  congr 1
  show Compact_Token.mk _ _ = Compact_Token.mk _ _
  congr 1
  · apply u32_eq
    have ha : (value_idx &&& (1048575 : UInt32)).toNat = value_idx.toNat := by
      rw [UInt32.toNat_and, show (1048575 : UInt32).toNat = 2 ^ 20 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt hval]
    have hb_in : (pair_id &&& (4095 : UInt32)).toNat = pair_id.toNat % 2 ^ 12 := by
      rw [UInt32.toNat_and, show (4095 : UInt32).toNat = 2 ^ 12 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod]
    have hb : (raven_ofint_u32 (((pair_id &&& (4095 : UInt32)).toNat : Int) * 2 ^ (20 : Int).toNat)).toNat =
        (pair_id.toNat % 2 ^ 12) * 2 ^ 20 := by
      rw [hb_in]
      change (raven_ofint_u32 (((pair_id.toNat % 2 ^ 12) * 2 ^ 20 : Nat) : Int)).toNat = _
      rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
    rw [UInt32.toNat_or, ha, hb,
      nat_or_add_shift value_idx.toNat (pair_id.toNat % 2 ^ 12) 20 hval,
      u32_ofNat_toNat (by omega)]
  · apply u16_eq
    have hdiv12 : (pair_id.toNat : Int) / 2 ^ (12 : Int).toNat = ((pair_id.toNat / 2 ^ 12 : Nat) : Int) := rfl
    have ha : (raven_ofint_u16 (((raven_ofint_u32 ((pair_id.toNat : Int) / 2 ^ (12 : Int).toNat) &&& (3 : UInt32)).toNat : Int))).toNat =
        pair_id.toNat / 2 ^ 12 := by
      rw [hdiv12, ofint_u32_nat, Nat.mod_eq_of_lt (by omega), UInt32.toNat_and,
        u32_ofNat_toNat (by omega), show (3 : UInt32).toNat = 2 ^ 2 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt (by omega),
        ofint_u16_nat, Nat.mod_eq_of_lt (by omega), u16_ofNat_toNat (by omega)]
    have hb_in : (cost_lo &&& (16383 : UInt16)).toNat = cost_lo.toNat := by
      rw [UInt16.toNat_and, show (16383 : UInt16).toNat = 2 ^ 14 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt hclo]
    have hb : (raven_ofint_u16 (((cost_lo &&& (16383 : UInt16)).toNat : Int) * 2 ^ (2 : Int).toNat)).toNat =
        cost_lo.toNat * 4 := by
      rw [hb_in]
      change (raven_ofint_u16 ((cost_lo.toNat * 4 : Nat) : Int)).toNat = _
      rw [ofint_u16_nat, Nat.mod_eq_of_lt (by omega), u16_ofNat_toNat (by omega)]
    rw [UInt16.toNat_or, ha, hb,
      show pair_id.toNat / 2 ^ 12 ||| cost_lo.toNat * 4 = pair_id.toNat / 2 ^ 12 + cost_lo.toNat * 4 from
        nat_or_add_shift (pair_id.toNat / 2 ^ 12) cost_lo.toNat 2 (by omega),
      u16_ofNat_toNat (by omega)]

/-- Roundtrip for v3 48-bit compact token: packing `(t, pair_id)` and unpacking with `pairs`
    recovers `t` identically when `pairs[pair_id]` holds `pack_pos_pair t.lid t.rid (t.cost / 2^14)`. -/
theorem unpack_pack_compact_token (t : Token) (pair_id : UInt32) (pairs : Array UInt32)
    (hlid : t.lid.toNat < 2 ^ 12)
    (hrid : t.rid.toNat < 2 ^ 12)
    (hval : t.value_idx.toNat < MAX_COMPACT_VALUES.toNat)
    (hplen : pairs.size ≤ MAX_POS_PAIRS.toNat)
    (hpid : pair_id.toNat < pairs.size)
    (hpair : pairs[pair_id.toNat] = UInt32.ofNat (t.lid.toNat + t.rid.toNat * 2 ^ 12 + (t.cost.toNat / 2 ^ 14) * 2 ^ 24)) :
    ∃ ct : Compact_Token,
      pack_compact_token t.value_idx pair_id (UInt16.ofNat (t.cost.toNat % 2 ^ 14)) = .ok ct ∧
      unpack_compact_token ct.w0 ct.w1 pairs = .ok { tok := t, ok := true } := by
  have hmaxv : MAX_COMPACT_VALUES.toNat = 2 ^ 20 := by rfl
  have hmaxp : MAX_POS_PAIRS.toNat = 2 ^ 14 := by rfl
  have hcost_lt : t.cost.toNat < 65536 := t.cost.toBitVec.isLt
  have hclo_val : (UInt16.ofNat (t.cost.toNat % 2 ^ 14)).toNat = t.cost.toNat % 2 ^ 14 :=
    u16_ofNat_toNat (by omega)
  have hchi_val : (UInt16.ofNat (t.cost.toNat / 2 ^ 14)).toNat = t.cost.toNat / 2 ^ 14 :=
    u16_ofNat_toNat (by omega)
  let w0n : Nat := t.value_idx.toNat + (pair_id.toNat % 2 ^ 12) * 2 ^ 20
  let w1n : Nat := pair_id.toNat / 2 ^ 12 + (t.cost.toNat % 2 ^ 14) * 4
  let ct : Compact_Token := { w0 := UInt32.ofNat w0n, w1 := UInt16.ofNat w1n }
  refine ⟨ct, ?_, ?_⟩
  · have hpk := pack_compact_token_vals t.value_idx pair_id (UInt16.ofNat (t.cost.toNat % 2 ^ 14))
      (by omega) (by omega) (by rw [hclo_val]; omega)
    rw [hclo_val] at hpk
    exact hpk
  · have hw0 : ct.w0.toNat = w0n := u32_ofNat_toNat (by omega)
    have hw1 : ct.w1.toNat = w1n := u16_ofNat_toNat (by omega)
    have hval_ext : (ct.w0 &&& (1048575 : UInt32)) = t.value_idx := by
      apply u32_eq
      rw [UInt32.toNat_and, hw0, show (1048575 : UInt32).toNat = 2 ^ 20 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod]
      omega
    have hpid_ext : ((raven_shr_raw_u32 ct.w0 20 &&& (4095 : UInt32)) |||
        raven_shl_raw_u32 (raven_ofint_u32 (ct.w1.toNat : Int) &&& (3 : UInt32)) 12) = pair_id := by
      apply u32_eq
      unfold raven_shr_raw_u32 raven_shl_raw_u32
      have hdiv20 : (ct.w0.toNat : Int) / 2 ^ (20 : Int).toNat = ((w0n / 2 ^ 20 : Nat) : Int) := by
        rw [hw0]; rfl
      have hlo : (raven_ofint_u32 ((ct.w0.toNat : Int) / 2 ^ (20 : Int).toNat) &&& (4095 : UInt32)).toNat =
          pair_id.toNat % 2 ^ 12 := by
        rw [hdiv20, ofint_u32_nat, Nat.mod_eq_of_lt (by omega), UInt32.toNat_and,
          u32_ofNat_toNat (by omega), show (4095 : UInt32).toNat = 2 ^ 12 - 1 by rfl,
          Nat.and_two_pow_sub_one_eq_mod]
        omega
      have hhi_in : (raven_ofint_u32 (ct.w1.toNat : Int) &&& (3 : UInt32)).toNat = pair_id.toNat / 2 ^ 12 := by
        rw [hw1, ofint_u32_nat, Nat.mod_eq_of_lt (by omega), UInt32.toNat_and,
          u32_ofNat_toNat (by omega), show (3 : UInt32).toNat = 2 ^ 2 - 1 by rfl,
          Nat.and_two_pow_sub_one_eq_mod]
        omega
      have hhi : (raven_ofint_u32 (((raven_ofint_u32 (ct.w1.toNat : Int) &&& (3 : UInt32)).toNat : Int) * 2 ^ (12 : Int).toNat)).toNat =
          (pair_id.toNat / 2 ^ 12) * 2 ^ 12 := by
        rw [hhi_in]
        change (raven_ofint_u32 (((pair_id.toNat / 2 ^ 12) * 2 ^ 12 : Nat) : Int)).toNat = _
        rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
      rw [UInt32.toNat_or, hlo, hhi,
        nat_or_add_shift (pair_id.toNat % 2 ^ 12) (pair_id.toNat / 2 ^ 12) 12 (by omega)]
      omega
    have hclo_ext : (raven_shr_raw_u16 ct.w1 2 &&& (16383 : UInt16)) = UInt16.ofNat (t.cost.toNat % 2 ^ 14) := by
      apply u16_eq
      unfold raven_shr_raw_u16
      have hdiv2 : (ct.w1.toNat : Int) / 2 ^ (2 : Int).toNat = ((w1n / 4 : Nat) : Int) := by
        rw [hw1]; rfl
      rw [hdiv2, ofint_u16_nat, Nat.mod_eq_of_lt (by omega), UInt16.toNat_and,
        u16_ofNat_toNat (by omega), show (16383 : UInt16).toNat = 2 ^ 14 - 1 by rfl,
        Nat.and_two_pow_sub_one_eq_mod, hclo_val]
      omega
    have hup := unpack_pack_pos_pair t.lid t.rid (UInt16.ofNat (t.cost.toNat / 2 ^ 14))
      hlid hrid (by rw [hchi_val]; omega)
    rcases hup with ⟨raw_p, hpk_p, hup_p⟩
    have hraw_eq : raw_p = pairs[pair_id.toNat] := by
      have hpk2 := u32_pack_pos_pair_toNat t.lid t.rid (UInt16.ofNat (t.cost.toNat / 2 ^ 14))
        hlid hrid (by rw [hchi_val]; omega)
      rw [hpk_p] at hpk2
      injection hpk2 with hEq
      rw [hEq, hchi_val, hpair]
    unfold unpack_compact_token
    rw [hval_ext, hpid_ext, hclo_ext, u32_len_ok (by omega)]
    simp only [bind, Except.bind]
    have hge : decide (pair_id ≥ UInt32.ofNat pairs.size) = false := by
      rw [decide_eq_false_iff_not]
      intro h
      have h1 : (UInt32.ofNat pairs.size).toNat ≤ pair_id.toNat := h
      rw [u32_ofNat_toNat (by omega)] at h1
      omega
    rw [hge]
    simp only [Bool.false_eq_true, ↓reduceIte]
    rw [aget_ok_val pairs pair_id.toNat hpid]
    dsimp only
    rw [← hraw_eq, hup_p]
    dsimp only
    congr 1
    show Compact_Token_Result.mk (Token.mk t.lid t.rid _ t.value_idx) true = Compact_Token_Result.mk t true
    congr 1
    show Token.mk t.lid t.rid _ t.value_idx = t
    cases t with
    | mk lid rid cost value_idx =>
      have hclt : cost.toNat < 65536 := cost.toBitVec.isLt
      congr 1
      apply u16_eq
      unfold raven_shl_raw_u16
      have hshl : (raven_ofint_u16 (((UInt16.ofNat (cost.toNat / 2 ^ 14)).toNat : Int) * 2 ^ (14 : Int).toNat)).toNat =
          (cost.toNat / 2 ^ 14) * 2 ^ 14 := by
        rw [u16_ofNat_toNat (by omega)]
        change (raven_ofint_u16 (((cost.toNat / 2 ^ 14) * 2 ^ 14 : Nat) : Int)).toNat = _
        rw [ofint_u16_nat, Nat.mod_eq_of_lt (by omega), u16_ofNat_toNat (by omega)]
      rw [UInt16.toNat_or, hshl, u16_ofNat_toNat (by omega), Nat.or_comm,
        nat_or_add_shift (cost.toNat % 2 ^ 14) (cost.toNat / 2 ^ 14) 14 (by omega)]
      omega

/-- Out-of-range `pair_id` returns `{tok := zero, ok := false}` without faulting. -/
theorem unpack_compact_token_oob (w0 : UInt32) (w1 : UInt16) (pairs : Array UInt32)
    (hplen : pairs.size ≤ MAX_POS_PAIRS.toNat)
    (hoob : pairs.size ≤ (((raven_shr_raw_u32 w0 20 &&& (4095 : UInt32)) |||
        raven_shl_raw_u32 (raven_ofint_u32 (w1.toNat : Int) &&& (3 : UInt32)) 12)).toNat) :
    unpack_compact_token w0 w1 pairs =
      .ok { tok := { lid := 0, rid := 0, cost := 0, value_idx := 0 }, ok := false } := by
  have hmaxp : MAX_POS_PAIRS.toNat = 16384 := by rfl
  unfold unpack_compact_token
  rw [u32_len_ok (by omega)]
  simp only [bind, Except.bind, pure, Except.pure]
  have hge : decide ((((raven_shr_raw_u32 w0 20 &&& (4095 : UInt32)) |||
      raven_shl_raw_u32 (raven_ofint_u32 (w1.toNat : Int) &&& (3 : UInt32)) 12)) ≥ UInt32.ofNat pairs.size) = true := by
    rw [decide_eq_true_eq]
    show (UInt32.ofNat pairs.size).toNat ≤ _
    rw [u32_ofNat_toNat (by omega)]
    exact hoob
  rw [hge]
  simp

theorem pack_compact_token_ok (value_idx pair_id : UInt32) (cost_lo : UInt16) :
    pack_compact_token_no_fault value_idx pair_id cost_lo := by
  unfold pack_compact_token_no_fault pack_compact_token
  rfl

theorem unpack_compact_token_ok (w0 : UInt32) (w1 : UInt16) (pairs : Array UInt32)
    (hplen : pairs.size ≤ MAX_POS_PAIRS.toNat) :
    unpack_compact_token_no_fault w0 w1 pairs := by
  have hmaxp : MAX_POS_PAIRS.toNat = 16384 := by rfl
  unfold unpack_compact_token_no_fault unpack_compact_token
  rw [u32_len_ok (by omega)]
  simp only [bind, Except.bind]
  let pid := ((raven_shr_raw_u32 w0 20 &&& (4095 : UInt32)) |||
      raven_shl_raw_u32 (raven_ofint_u32 (w1.toNat : Int) &&& (3 : UInt32)) 12)
  by_cases hge : pid ≥ UInt32.ofNat pairs.size
  · have hge_t : decide (pid ≥ UInt32.ofNat pairs.size) = true := by rw [decide_eq_true_eq]; exact hge
    dsimp only [pid] at hge_t
    rw [hge_t]; rfl
  · have hge_f : decide (pid ≥ UInt32.ofNat pairs.size) = false := by rw [decide_eq_false_iff_not]; exact hge
    dsimp only [pid] at hge_f
    rw [hge_f]
    simp only [Bool.false_eq_true, ↓reduceIte]
    have hlt : pid.toNat < pairs.size := by
      have h1 : ¬ ((UInt32.ofNat pairs.size).toNat ≤ pid.toNat) := hge
      rw [u32_ofNat_toNat (by omega)] at h1
      omega
    rw [aget_ok_val pairs pid.toNat hlt]
    simp only [unpack_pos_pair]
    rfl

theorem unpack_compact_token_ok_witness :
    ∃ (_w0 : UInt32) (_w1 : UInt16) (pairs : Array UInt32)
      (_ : pairs.size ≤ MAX_POS_PAIRS.toNat), True :=
  ⟨0, 0, #[0], by show 1 ≤ 16384; omega, trivial⟩

-- ============================================================================
-- 10. pack_u24_rev and unpack_u24_rev (v3 u24 reverse index)
-- ============================================================================

/-- Roundtrip: `unpack_u24_rev (pack_u24_rev tok_idx is_last)` recovers `(tok_idx, is_last)`. -/
theorem unpack_pack_u24_rev (tok_idx : UInt32) (is_last : Bool)
    (htok : tok_idx.toNat < MAX_COMPACT_TOKENS.toNat) :
    ∃ raw : UInt32,
      pack_u24_rev tok_idx is_last = .ok raw ∧
      unpack_u24_rev raw = .ok { tok_idx := tok_idx, is_last := is_last } := by
  have hmaxt : MAX_COMPACT_TOKENS.toNat = 2 ^ 23 := by rfl
  have hmask : (tok_idx &&& (8388607 : UInt32)) = tok_idx := by
    apply u32_eq
    rw [UInt32.toNat_and, show (8388607 : UInt32).toNat = 2 ^ 23 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt (by omega)]
  cases is_last with
  | false =>
    refine ⟨tok_idx, ?_, ?_⟩
    · unfold pack_u24_rev; simp [hmask, pure, Except.pure]
    · unfold unpack_u24_rev
      simp only [pure, Except.pure, hmask]
      congr 1
      show Rev_Entry.mk tok_idx _ = Rev_Entry.mk tok_idx false
      congr 1
      rw [decide_eq_false_iff_not]
      intro h
      apply h
      apply u32_eq
      rw [UInt32.toNat_and]
      have hbit : tok_idx.toNat &&& (8388608 : UInt32).toNat = 0 := by
        apply Nat.eq_of_testBit_eq
        intro i
        rw [Nat.testBit_and, Nat.zero_testBit]
        by_cases hi : i = 23
        · subst hi
          have h0 : tok_idx.toNat.testBit 23 = false := Nat.testBit_lt_two_pow (by omega)
          simp [h0]
        · have h1 : ((8388608 : UInt32).toNat).testBit i = false := by
            have h23 : (8388608 : UInt32).toNat = 2 ^ 23 := by rfl
            rw [h23, Nat.testBit_two_pow]
            have : decide (23 = i) = false := by rw [decide_eq_false_iff_not]; omega
            exact this
          rw [h1]; simp
      exact hbit
  | true =>
    refine ⟨tok_idx ||| (8388608 : UInt32), ?_, ?_⟩
    · unfold pack_u24_rev; simp [hmask]; rfl
    · unfold unpack_u24_rev
      simp only [pure, Except.pure]
      congr 1
      have hor_toNat : (tok_idx ||| (8388608 : UInt32)).toNat = tok_idx.toNat + 2 ^ 23 := by
        rw [UInt32.toNat_or]
        exact nat_or_add_shift tok_idx.toNat 1 23 (by omega)
      show Rev_Entry.mk _ _ = Rev_Entry.mk tok_idx true
      congr 1
      · apply u32_eq
        rw [UInt32.toNat_and, hor_toNat, show (8388607 : UInt32).toNat = 2 ^ 23 - 1 by rfl,
          Nat.and_two_pow_sub_one_eq_mod]
        omega
      · rw [decide_eq_true_eq]
        intro h
        have h1 : ((tok_idx ||| (8388608 : UInt32)) &&& (8388608 : UInt32)).toNat = 0 := by
          rw [h]; rfl
        rw [UInt32.toNat_and, hor_toNat] at h1
        have ht : ((tok_idx.toNat + 2 ^ 23) &&& (8388608 : UInt32).toNat).testBit 23 = true := by
          rw [Nat.testBit_and]
          have ha : (tok_idx.toNat + 2 ^ 23).testBit 23 = true := by
            rw [Nat.testBit, Nat.shiftRight_eq_div_pow]
            have : (tok_idx.toNat + 2 ^ 23) / 2 ^ 23 = 1 := by omega
            rw [this]; rfl
          have hb : ((8388608 : UInt32).toNat).testBit 23 = true := by decide
          rw [ha, hb]; rfl
        rw [h1] at ht
        simp at ht

/-- Inverse roundtrip for 24-bit raw values (`raw < 2^24`). -/
theorem pack_unpack_u24_rev (raw : UInt32) (hraw : raw.toNat < 2 ^ 24) :
    ∃ re : Rev_Entry, unpack_u24_rev raw = .ok re ∧ pack_u24_rev re.tok_idx re.is_last = .ok raw := by
  let lo := raw &&& (8388607 : UInt32)
  have hlo_toNat : lo.toNat = raw.toNat % 2 ^ 23 := by
    rw [UInt32.toNat_and, show (8388607 : UInt32).toNat = 2 ^ 23 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod]
  have hlo_mask : (lo &&& (8388607 : UInt32)) = lo := by
    apply u32_eq
    rw [UInt32.toNat_and, hlo_toNat, show (8388607 : UInt32).toNat = 2 ^ 23 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod, Nat.mod_eq_of_lt (by omega)]
  let is_last := decide ((raw &&& (8388608 : UInt32)) ≠ (0 : UInt32))
  refine ⟨{ tok_idx := lo, is_last := is_last }, ?_, ?_⟩
  · unfold unpack_u24_rev; rfl
  · unfold pack_u24_rev
    simp only [pure, Except.pure, hlo_mask]
    by_cases hbit : (raw &&& (8388608 : UInt32)) ≠ (0 : UInt32)
    · have his : is_last = true := by simp [is_last, hbit]
      simp only [his, ↓reduceIte]
      congr 1
      apply u32_eq
      rw [UInt32.toNat_or, hlo_toNat,
        show raw.toNat % 2 ^ 23 ||| (8388608 : UInt32).toNat = raw.toNat % 2 ^ 23 + 2 ^ 23 from
          nat_or_add_shift (raw.toNat % 2 ^ 23) 1 23 (by omega)]
      have hge : 2 ^ 23 ≤ raw.toNat := by
        cases Nat.lt_or_ge raw.toNat (2 ^ 23) with
        | inr h => exact h
        | inl hlt =>
          exfalso
          apply hbit
          apply u32_eq
          rw [UInt32.toNat_and]
          apply Nat.eq_of_testBit_eq
          intro i
          have h0_eq : (0 : UInt32).toNat = 0 := rfl
          rw [Nat.testBit_and, h0_eq, Nat.zero_testBit]
          by_cases hi : i = 23
          · subst hi
            have h0 : raw.toNat.testBit 23 = false := Nat.testBit_lt_two_pow (by omega)
            rw [h0]; rfl
          · have h1 : ((8388608 : UInt32).toNat).testBit i = false := by
              have h23 : (8388608 : UInt32).toNat = 2 ^ 23 := by rfl
              rw [h23, Nat.testBit_two_pow]
              have : decide (23 = i) = false := by rw [decide_eq_false_iff_not]; omega
              exact this
            rw [h1]; simp
      omega
    · have his : is_last = false := by
        dsimp only [is_last]
        rw [decide_eq_false_iff_not]; exact hbit
      simp only [his, Bool.false_eq_true, ↓reduceIte]
      congr 1
      apply u32_eq
      rw [hlo_toNat]
      have hlt : raw.toNat < 2 ^ 23 := by
        cases Nat.lt_or_ge raw.toNat (2 ^ 23) with
        | inl h => exact h
        | inr hge =>
          exfalso
          apply hbit
          intro heq
          have h1 : (raw &&& (8388608 : UInt32)).toNat = 0 := by rw [heq]; rfl
          rw [UInt32.toNat_and] at h1
          have ht : (raw.toNat &&& (8388608 : UInt32).toNat).testBit 23 = true := by
            rw [Nat.testBit_and]
            have ha : raw.toNat.testBit 23 = true := by
              rw [Nat.testBit, Nat.shiftRight_eq_div_pow]
              have : raw.toNat / 2 ^ 23 = 1 := by omega
              rw [this]; rfl
            have hb : ((8388608 : UInt32).toNat).testBit 23 = true := by decide
            rw [ha, hb]; rfl
          rw [h1] at ht; simp at ht
      omega

theorem pack_u24_rev_ok (tok_idx : UInt32) (is_last : Bool) : pack_u24_rev_no_fault tok_idx is_last := by
  unfold pack_u24_rev_no_fault pack_u24_rev
  cases is_last <;> rfl

theorem unpack_u24_rev_ok (raw : UInt32) : unpack_u24_rev_no_fault raw := by
  unfold unpack_u24_rev_no_fault unpack_u24_rev
  rfl

-- ============================================================================
-- 11. bytes_cmp (lexicographic comparison over compact block leaders)
-- ============================================================================

/-- Independent lexicographic byte-slice comparison specification. -/
def specBytesCmpAux (pool : Array UInt8) (off : Nat) (query : Array UInt8)
    (plen qlen n i : Nat) : Int32 :=
  if h : i < n then
    let a := pool.getD (off + i) 0
    let b := query.getD i 0
    if a < b then (-1 : Int32)
    else if a > b then (1 : Int32)
    else specBytesCmpAux pool off query plen qlen n (i + 1)
  else
    if plen < qlen then (-1 : Int32)
    else if plen > qlen then (1 : Int32)
    else (0 : Int32)
termination_by n - i

def specBytesCmp (pool : Array UInt8) (off end_ : Nat) (query : Array UInt8) : Int32 :=
  if end_ < off then (-1 : Int32)
  else
    let plen := end_ - off
    let qlen := query.size
    specBytesCmpAux pool off query plen qlen (min plen qlen) 0

private theorem bytes_cmp_loop_eq (pool : Array UInt8) (off : UInt32) (query : Array UInt8)
    (n : UInt32) (plen qlen : Nat)
    (hn_le_p : n.toNat ≤ plen)
    (hn_le_q : n.toNat ≤ qlen)
    (hplen : off.toNat + plen ≤ pool.size)
    (hqlen : qlen = query.size)
    (hpool : pool.size ≤ MAX_POOL_BYTES.toNat)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat) :
    ∀ (k : Nat) (i : UInt32),
      k = n.toNat - i.toNat →
      i.toNat ≤ n.toNat →
      ∃ r : Option Int32, ∃ i_end : UInt32,
        bytes_cmp__loop0 pool off query n i = .ok (r, i_end) ∧
        (match r with
         | some v => v
         | none => if plen < qlen then (-1 : Int32) else if plen > qlen then (1 : Int32) else (0 : Int32))
        = specBytesCmpAux pool off.toNat query plen qlen n.toNat i.toNat := by
  have hmaxp : MAX_POOL_BYTES.toNat = 67108864 := by rfl
  intro k
  induction k with
  | zero =>
    intro i hk hi
    have hge : ¬ (i < n) := by
      intro hlt; have : i.toNat < n.toNat := hlt; omega
    refine ⟨none, i, ?_, ?_⟩
    · unfold bytes_cmp__loop0; simp [hge]; rfl
    · unfold specBytesCmpAux
      have hnot : ¬ (i.toNat < n.toNat) := by omega
      simp [hnot]
  | succ k ih =>
    intro i hk hi
    have hlt_nat : i.toNat < n.toNat := by omega
    have hlt : i < n := hlt_nat
    have hoff_i_lt : off.toNat + i.toNat < 4294967296 := by omega
    have hoff_i_pool : off.toNat + i.toNat < pool.size := by omega
    have hi_query : i.toNat < query.size := by omega
    have hi1_lt : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have hmeas_cur : bytes_cmp__loop0_measure pool off query n i = .ok ((n.toNat : Int) - (i.toNat : Int)) := rfl
    have hm_cur : bytes_cmp__loop0_m pool off query n i = n.toNat - i.toNat := by
      unfold bytes_cmp__loop0_m; rw [hmeas_cur]; dsimp only; omega
    have hget_a : pool.getD (off.toNat + i.toNat) 0 = pool[off.toNat + i.toNat]'hoff_i_pool := by
      simp [Array.getD, hoff_i_pool]
    have hget_b : query.getD i.toNat 0 = query[i.toNat]'hi_query := by
      simp [Array.getD, hi_query]
    have hbody_step :
        bytes_cmp__loop0_body pool off query n i =
          if pool[off.toNat + i.toNat]'hoff_i_pool < query[i.toNat]'hi_query then
            .ok (2, some (-1 : Int32), i)
          else if pool[off.toNat + i.toNat]'hoff_i_pool > query[i.toNat]'hi_query then
            .ok (2, some (1 : Int32), i)
          else
            .ok (0, none, i + (1 : UInt32)) := by
      unfold bytes_cmp__loop0_body
      dsimp only
      rw [u32_add_ok hoff_i_lt]
      simp only [bind, Except.bind, pure, Except.pure, u32_add_toNat hoff_i_lt]
      rw [aget_ok_val pool (off.toNat + i.toNat) hoff_i_pool]
      rw [aget_ok_val query i.toNat hi_query]
      by_cases h1 : pool[off.toNat + i.toNat]'hoff_i_pool < query[i.toNat]'hi_query
      · simp [h1]
      · by_cases h2 : pool[off.toNat + i.toNat]'hoff_i_pool > query[i.toNat]'hi_query
        · simp [h1, h2]
        · simp only [h1, h2, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [u32_add_ok hi1_lt]
    by_cases h1 : pool[off.toNat + i.toNat]'hoff_i_pool < query[i.toNat]'hi_query
    · refine ⟨some (-1 : Int32), i, ?_, ?_⟩
      · rw [bytes_cmp__loop0]
        simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          hmeas_cur, bind, Except.bind, pure, Except.pure]
        have hneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
        simp only [hneg, ↓reduceIte, hbody_step, h1, beq_self_eq_true]
      · unfold specBytesCmpAux
        simp [hlt_nat, hget_a, hget_b, h1]
    · by_cases h2 : pool[off.toNat + i.toNat]'hoff_i_pool > query[i.toNat]'hi_query
      · refine ⟨some (1 : Int32), i, ?_, ?_⟩
        · rw [bytes_cmp__loop0]
          simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            hmeas_cur, bind, Except.bind, pure, Except.pure]
          have hneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
          simp only [hneg, ↓reduceIte, hbody_step, h1, h2, beq_self_eq_true]
        · unfold specBytesCmpAux
          simp [hlt_nat, hget_a, hget_b, h1, h2]
      · have hi_next_toNat : (i + (1 : UInt32)).toNat = i.toNat + 1 := by
          rw [u32_add_toNat hi1_lt]; rfl
        have hmeas_next : bytes_cmp__loop0_measure pool off query n (i + 1) =
            .ok ((n.toNat : Int) - ((i + 1).toNat : Int)) := rfl
        have hm_next : bytes_cmp__loop0_m pool off query n (i + 1) = n.toNat - (i.toNat + 1) := by
          unfold bytes_cmp__loop0_m; rw [hmeas_next, hi_next_toNat]; dsimp only; omega
        have hm_dec : bytes_cmp__loop0_m pool off query n (i + 1) < bytes_cmp__loop0_m pool off query n i := by
          rw [hm_next, hm_cur]; omega
        rcases ih (i + 1) (by omega) (by omega) with ⟨r, i_end, hrec, hspec⟩
        refine ⟨r, i_end, ?_, ?_⟩
        · rw [bytes_cmp__loop0]
          simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            hmeas_cur, bind, Except.bind, pure, Except.pure]
          have hneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
          simp only [hneg, ↓reduceIte, hbody_step, h1, h2]
          have hne2 : ((0 : Nat) == 2) = false := rfl
          simp only [hne2, Bool.false_eq_true, ↓reduceIte, hmeas_next]
          have hdec_int : decide (((n.toNat : Int) - ((i + 1).toNat : Int)) < ((n.toNat : Int) - (i.toNat : Int))) = true := by
            rw [decide_eq_true_eq, hi_next_toNat]; omega
          simp only [hdec_int, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hm_dec]
          exact hrec
        · unfold specBytesCmpAux
          simp only [hlt_nat, ↓reduceDIte, hget_a, hget_b, h1, h2, ↓reduceIte]
          rw [← hi_next_toNat]
          exact hspec

/-- Functional specification of `bytes_cmp` on valid slice bounds. -/
theorem bytes_cmp_spec (pool : Array UInt8) (off u_end : UInt32) (query : Array UInt8)
    (hpool : pool.size ≤ MAX_POOL_BYTES.toNat)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (hend : u_end.toNat ≤ pool.size) :
    bytes_cmp pool off u_end query = .ok (specBytesCmp pool off.toNat u_end.toNat query) := by
  have hmaxp : MAX_POOL_BYTES.toNat = 67108864 := by rfl
  unfold bytes_cmp specBytesCmp
  by_cases hlt : u_end < off
  · have hlt_nat : u_end.toNat < off.toNat := hlt
    simp [hlt, hlt_nat, pure, Except.pure]
  · have hle : off.toNat ≤ u_end.toNat := by
      have : ¬ (u_end.toNat < off.toNat) := hlt; omega
    have hnot_nat : ¬ (u_end.toNat < off.toNat) := by omega
    simp only [hlt, hnot_nat, decide_false, Bool.false_eq_true, ↓reduceIte]
    rw [u32_sub_ok hle, u32_len_ok (by omega)]
    simp only [bind, Except.bind, pure, Except.pure]
    have hplen : (u_end - off).toNat = u_end.toNat - off.toNat := u32_sub_toNat hle
    have hqlen : (UInt32.ofNat query.size).toNat = query.size := u32_ofNat_toNat (by omega)
    let n : UInt32 := if UInt32.ofNat query.size < u_end - off then UInt32.ofNat query.size else u_end - off
    have hn_toNat : n.toNat = min (u_end.toNat - off.toNat) query.size := by
      dsimp only [n]
      by_cases hq : UInt32.ofNat query.size < u_end - off
      · simp only [hq, ↓reduceIte]
        have : query.size < u_end.toNat - off.toNat := by
          have h1 : (UInt32.ofNat query.size).toNat < (u_end - off).toNat := hq
          rw [hqlen, hplen] at h1; exact h1
        rw [hqlen]; omega
      · simp only [hq, ↓reduceIte]
        have : ¬ (query.size < u_end.toNat - off.toNat) := by
          intro h1; apply hq
          show (UInt32.ofNat query.size).toNat < (u_end - off).toNat
          rw [hqlen, hplen]; exact h1
        rw [hplen]; omega
    rcases bytes_cmp_loop_eq pool off query n (u_end.toNat - off.toNat) query.size
      (by rw [hn_toNat]; omega) (by rw [hn_toNat]; omega) (by omega) rfl hpool hquery
      n.toNat 0 (by simp) (by simp) with ⟨r, i_end, hloop, hspec⟩
    rw [show (0 : UInt32).toNat = 0 from rfl] at hspec
    have hcmp1 : decide (u_end - off < UInt32.ofNat query.size) = decide (u_end.toNat - off.toNat < query.size) := by
      apply Bool.eq_iff_iff.mpr
      rw [decide_eq_true_eq, decide_eq_true_eq]
      constructor <;> intro h
      · have h1 : (u_end - off).toNat < (UInt32.ofNat query.size).toNat := h
        rw [hplen, hqlen] at h1; exact h1
      · show (u_end - off).toNat < (UInt32.ofNat query.size).toNat
        rw [hplen, hqlen]; exact h
    have hcmp2 : decide (u_end - off > UInt32.ofNat query.size) = decide (u_end.toNat - off.toNat > query.size) := by
      apply Bool.eq_iff_iff.mpr
      rw [decide_eq_true_eq, decide_eq_true_eq]
      constructor <;> intro h
      · have h1 : (UInt32.ofNat query.size).toNat < (u_end - off).toNat := h
        rw [hplen, hqlen] at h1; exact h1
      · show (UInt32.ofNat query.size).toNat < (u_end - off).toNat
        rw [hplen, hqlen]; exact h
    by_cases hq : UInt32.ofNat query.size < u_end - off
    · have hloop' : bytes_cmp__loop0 pool off query (UInt32.ofNat query.size) 0 = .ok (r, i_end) := by
        have hn_val : n = UInt32.ofNat query.size := by dsimp only [n]; simp [hq]
        rw [← hn_val]; exact hloop
      have hgt_nat : query.size < u_end.toNat - off.toNat := by
        have h1 : (UInt32.ofNat query.size).toNat < (u_end - off).toNat := hq
        rw [hqlen, hplen] at h1; exact h1
      simp only [hq, decide_true, ↓reduceIte]
      rw [hloop']
      dsimp only
      rw [← hn_toNat]
      cases r with
      | some v => dsimp only at hspec ⊢; rw [hspec]
      | none =>
        dsimp only at hspec ⊢
        rw [← hspec, hcmp1]
        have h1 : ¬ (u_end.toNat - off.toNat < query.size) := by omega
        have h2 : u_end.toNat - off.toNat > query.size := by omega
        simp [h1, h2]
    · have hloop' : bytes_cmp__loop0 pool off query (u_end - off) 0 = .ok (r, i_end) := by
        have hn_val : n = u_end - off := by dsimp only [n]; simp [hq]
        rw [← hn_val]; exact hloop
      have hle_nat : u_end.toNat - off.toNat ≤ query.size := by
        have h1 : ¬ ((UInt32.ofNat query.size).toNat < (u_end - off).toNat) := hq
        rw [hqlen, hplen] at h1; omega
      simp only [hq, decide_false, Bool.false_eq_true, ↓reduceIte]
      rw [hloop']
      dsimp only
      rw [← hn_toNat]
      cases r with
      | some v => dsimp only at hspec ⊢; rw [hspec]
      | none =>
        dsimp only at hspec ⊢
        rw [← hspec, hcmp1]
        have h2 : ¬ (u_end.toNat - off.toNat > query.size) := by omega
        by_cases h1 : u_end.toNat - off.toNat < query.size
        · simp [h1]
        · simp [h1, h2]

theorem bytes_cmp_ok (pool : Array UInt8) (off u_end : UInt32) (query : Array UInt8)
    (hpool : pool.size ≤ MAX_POOL_BYTES.toNat)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (hend : u_end.toNat ≤ pool.size) :
    bytes_cmp_no_fault pool off u_end query := by
  unfold bytes_cmp_no_fault
  rw [bytes_cmp_spec pool off u_end query hpool hquery hend]
  rfl

theorem bytes_cmp_ok_witness :
    ∃ (pool : Array UInt8) (_off : UInt32) (u_end : UInt32) (query : Array UInt8)
      (_ : pool.size ≤ MAX_POOL_BYTES.toNat)
      (_ : query.size ≤ MAX_POOL_BYTES.toNat)
      (_ : u_end.toNat ≤ pool.size), True :=
  ⟨#[1, 2], 0, 2, #[1, 2], by show 2 ≤ 67108864; omega, by show 2 ≤ 67108864; omega, by decide, trivial⟩

-- ============================================================================
-- 12. read_leader_span (front-coded block leader decoding)
-- ============================================================================

/-- Independent specification of `read_leader_span`. -/
def specReadLeaderSpan (blocks : Array UInt8) (start_off end_off : UInt32) : Leader_Span :=
  if h1 : start_off.toNat < end_off.toNat ∧ end_off.toNat ≤ blocks.size then
    let b0 := blocks[start_off.toNat]'(by omega)
    let pos0 := start_off.toNat + 1
    if b0.toNat < 255 then
      let slen := b0.toNat
      if slen ≤ end_off.toNat - pos0 then
        { off := UInt32.ofNat pos0, u_end := UInt32.ofNat (pos0 + slen), ok := true }
      else
        { off := 0, u_end := 0, ok := false }
    else
      if h2 : 2 ≤ end_off.toNat - pos0 then
        let lo := (blocks[pos0]'(by omega)).toNat
        let hi := (blocks[pos0 + 1]'(by omega)).toNat
        let slen := lo + hi * 256
        let pos1 := pos0 + 2
        if slen ≤ end_off.toNat - pos1 then
          { off := UInt32.ofNat pos1, u_end := UInt32.ofNat (pos1 + slen), ok := true }
        else
          { off := 0, u_end := 0, ok := false }
      else
        { off := 0, u_end := 0, ok := false }
  else
    { off := 0, u_end := 0, ok := false }

theorem read_leader_span_spec (blocks : Array UInt8) (start_off end_off : UInt32)
    (hbl : blocks.size ≤ MAX_POOL_BYTES.toNat) :
    read_leader_span blocks start_off end_off = .ok (specReadLeaderSpan blocks start_off end_off) := by
  have hmaxp : MAX_POOL_BYTES.toNat = 67108864 := by rfl
  unfold read_leader_span specReadLeaderSpan
  rw [u32_len_ok (by omega)]
  simp only [bind, Except.bind, pure, Except.pure]
  have hblen : (UInt32.ofNat blocks.size).toNat = blocks.size := u32_ofNat_toNat (by omega)
  by_cases hvalid : start_off.toNat < end_off.toNat ∧ end_off.toNat ≤ blocks.size
  · have hguard : (decide (start_off ≥ end_off) || decide (end_off > UInt32.ofNat blocks.size)) = false := by
      have h1 : decide (start_off ≥ end_off) = false := by
        rw [decide_eq_false_iff_not]; intro h; have : end_off.toNat ≤ start_off.toNat := h; omega
      have h2 : decide (end_off > UInt32.ofNat blocks.size) = false := by
        rw [decide_eq_false_iff_not]; intro h
        have : (UInt32.ofNat blocks.size).toNat < end_off.toNat := h
        rw [hblen] at this; omega
      rw [h1, h2]; rfl
    simp only [hguard, hvalid, Bool.false_eq_true, ↓reduceIte]
    have hs_lt : start_off.toNat < blocks.size := by omega
    rw [aget_ok_val blocks start_off.toNat hs_lt]
    dsimp only
    have hpos0_lt : start_off.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    rw [u32_add_ok hpos0_lt]
    dsimp only
    have hpos0_toNat : (start_off + 1).toNat = start_off.toNat + 1 := by
      rw [u32_add_toNat hpos0_lt]; rfl
    by_cases hb0 : (blocks[start_off.toNat]'hs_lt).toNat < 255
    · have hb0_u8 : decide (blocks[start_off.toNat]'hs_lt < (255 : UInt8)) = true := by
        rw [decide_eq_true_eq]; exact hb0
      rw [hb0_u8]
      simp only [hb0, ↓reduceIte]
      have hslen_toNat : (raven_ofint_u32 ((blocks[start_off.toNat]'hs_lt).toNat : Int)).toNat = (blocks[start_off.toNat]'hs_lt).toNat := by
        rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
      have hsub_ok : (start_off + 1).toNat ≤ end_off.toNat := by omega
      rw [u32_sub_ok hsub_ok]
      dsimp only
      have hrem_toNat : (end_off - (start_off + 1)).toNat = end_off.toNat - (start_off.toNat + 1) := by
        rw [u32_sub_toNat hsub_ok, hpos0_toNat]
      by_cases hfit : (blocks[start_off.toNat]'hs_lt).toNat ≤ end_off.toNat - (start_off.toNat + 1)
      · have hgt : decide (raven_ofint_u32 ((blocks[start_off.toNat]'hs_lt).toNat : Int) > end_off - (start_off + 1)) = false := by
          rw [decide_eq_false_iff_not]; intro h
          have : (end_off - (start_off + 1)).toNat < (raven_ofint_u32 ((blocks[start_off.toNat]'hs_lt).toNat : Int)).toNat := h
          rw [hrem_toNat, hslen_toNat] at this; omega
        rw [hgt]
        simp only [hfit, Bool.false_eq_true, ↓reduceIte]
        have hadd_lt : (start_off + 1).toNat + (raven_ofint_u32 ((blocks[start_off.toNat]'hs_lt).toNat : Int)).toNat < 4294967296 := by
          rw [hpos0_toNat, hslen_toNat]; omega
        rw [u32_add_ok hadd_lt]
        dsimp only
        congr 1
        show Leader_Span.mk (start_off + 1) ((start_off + 1) + raven_ofint_u32 ((blocks[start_off.toNat]'hs_lt).toNat : Int)) true =
             Leader_Span.mk (UInt32.ofNat (start_off.toNat + 1)) (UInt32.ofNat (start_off.toNat + 1 + (blocks[start_off.toNat]'hs_lt).toNat)) true
        have hoff_eq : start_off + 1 = UInt32.ofNat (start_off.toNat + 1) := by
          apply u32_eq; rw [hpos0_toNat, u32_ofNat_toNat (by omega)]
        have hend_eq : (start_off + 1) + raven_ofint_u32 ((blocks[start_off.toNat]'hs_lt).toNat : Int) =
            UInt32.ofNat (start_off.toNat + 1 + (blocks[start_off.toNat]'hs_lt).toNat) := by
          apply u32_eq; rw [u32_add_toNat hadd_lt, hpos0_toNat, hslen_toNat, u32_ofNat_toNat (by omega)]
        rw [hend_eq, hoff_eq]
      · have hgt : decide (raven_ofint_u32 ((blocks[start_off.toNat]'hs_lt).toNat : Int) > end_off - (start_off + 1)) = true := by
          rw [decide_eq_true_eq]
          show (end_off - (start_off + 1)).toNat < (raven_ofint_u32 ((blocks[start_off.toNat]'hs_lt).toNat : Int)).toNat
          rw [hrem_toNat, hslen_toNat]; omega
        rw [hgt]; simp [hfit]
    · have hb0_u8 : decide (blocks[start_off.toNat]'hs_lt < (255 : UInt8)) = false := by
        rw [decide_eq_false_iff_not]; intro h; have : (blocks[start_off.toNat]'hs_lt).toNat < 255 := h; omega
      rw [hb0_u8]
      simp only [hb0, Bool.false_eq_true, ↓reduceIte]
      have hsub_ok : (start_off + 1).toNat ≤ end_off.toNat := by omega
      rw [u32_sub_ok hsub_ok]
      dsimp only
      have hrem_toNat : (end_off - (start_off + 1)).toNat = end_off.toNat - (start_off.toNat + 1) := by
        rw [u32_sub_toNat hsub_ok, hpos0_toNat]
      by_cases h2 : 2 ≤ end_off.toNat - (start_off.toNat + 1)
      · have hlt2 : decide (end_off - (start_off + 1) < (2 : UInt32)) = false := by
          rw [decide_eq_false_iff_not]; intro h
          have : (end_off - (start_off + 1)).toNat < 2 := h
          rw [hrem_toNat] at this; omega
        rw [hlt2]
        simp only [h2, Bool.false_eq_true, ↓reduceIte, ↓reduceDIte]
        have hlo_lt : (start_off + 1).toNat < blocks.size := by omega
        have hhi_add_lt : (start_off + 1).toNat + (1 : UInt32).toNat < 4294967296 := by
          have : (1 : UInt32).toNat = 1 := rfl; omega
        have hhi_lt : (start_off + 1).toNat + 1 < blocks.size := by omega
        have hpos1_add_lt : (start_off + 1).toNat + (2 : UInt32).toNat < 4294967296 := by
          have : (2 : UInt32).toNat = 2 := rfl; omega
        rw [aget_ok_val blocks (start_off + 1).toNat hlo_lt]
        dsimp only
        rw [u32_add_ok hhi_add_lt]
        dsimp only
        have hhi_idx : (start_off + 1 + 1).toNat = (start_off + 1).toNat + 1 := by
          rw [u32_add_toNat hhi_add_lt]; rfl
        rw [hhi_idx, aget_ok_val blocks ((start_off + 1).toNat + 1) hhi_lt]
        dsimp only
        rw [u32_add_ok hpos1_add_lt]
        dsimp only
        have hpos1_toNat : (start_off + 1 + 2).toNat = start_off.toNat + 1 + 2 := by
          rw [u32_add_toNat hpos1_add_lt, hpos0_toNat]; rfl
        let lo_b := blocks[start_off.toNat + 1]'(by omega)
        let hi_b := blocks[start_off.toNat + 1 + 1]'(by omega)
        have hlo_eq : blocks[(start_off + 1).toNat]'hlo_lt = lo_b := by simp [lo_b, hpos0_toNat]
        have hhi_eq : blocks[(start_off + 1).toNat + 1]'hhi_lt = hi_b := by simp [hi_b, hpos0_toNat]
        have hslen_toNat :
            (raven_ofint_u32 ((blocks[(start_off + 1).toNat]'hlo_lt).toNat : Int) |||
              raven_shl_raw_u32 (raven_ofint_u32 ((blocks[(start_off + 1).toNat + 1]'hhi_lt).toNat : Int)) 8).toNat =
            lo_b.toNat + hi_b.toNat * 256 := by
          rw [hlo_eq, hhi_eq]
          have hlo_lt256 : lo_b.toNat < 256 := lo_b.toBitVec.isLt
          have hhi_lt256 : hi_b.toNat < 256 := hi_b.toBitVec.isLt
          unfold raven_shl_raw_u32
          have ha : (raven_ofint_u32 (lo_b.toNat : Int)).toNat = lo_b.toNat := by
            rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
          have hb_in : (raven_ofint_u32 (hi_b.toNat : Int)).toNat = hi_b.toNat := by
            rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
          have hb : (raven_ofint_u32 (((raven_ofint_u32 (hi_b.toNat : Int)).toNat : Int) * 2 ^ (8 : Int).toNat)).toNat =
              hi_b.toNat * 256 := by
            rw [hb_in]
            change (raven_ofint_u32 ((hi_b.toNat * 256 : Nat) : Int)).toNat = _
            rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
          rw [UInt32.toNat_or, ha, hb]
          exact nat_or_add_shift lo_b.toNat hi_b.toNat 8 hlo_lt256
        have hsub1_ok : (start_off + 1 + 2).toNat ≤ end_off.toNat := by omega
        rw [u32_sub_ok hsub1_ok]
        dsimp only
        have hrem1_toNat : (end_off - (start_off + 1 + 2)).toNat = end_off.toNat - (start_off.toNat + 1 + 2) := by
          rw [u32_sub_toNat hsub1_ok, hpos1_toNat]
        let slen_u := raven_ofint_u32 ((blocks[(start_off + 1).toNat]'hlo_lt).toNat : Int) |||
            raven_shl_raw_u32 (raven_ofint_u32 ((blocks[(start_off + 1).toNat + 1]'hhi_lt).toNat : Int)) 8
        by_cases hfit : lo_b.toNat + hi_b.toNat * 256 ≤ end_off.toNat - (start_off.toNat + 1 + 2)
        · have hfit_raw : (blocks[start_off.toNat + 1]'(by omega)).toNat +
              (blocks[start_off.toNat + 1 + 1]'(by omega)).toNat * 256 ≤ end_off.toNat - (start_off.toNat + 1 + 2) := hfit
          have hgt : decide (slen_u > end_off - (start_off + 1 + 2)) = false := by
            rw [decide_eq_false_iff_not]; intro h
            have : (end_off - (start_off + 1 + 2)).toNat < slen_u.toNat := h
            rw [hrem1_toNat, hslen_toNat] at this; omega
          dsimp only [slen_u] at hgt
          rw [hgt]
          simp only [hfit_raw, Bool.false_eq_true, ↓reduceIte]
          have hadd_lt : (start_off + 1 + 2).toNat + slen_u.toNat < 4294967296 := by
            rw [hpos1_toNat, hslen_toNat]; omega
          rw [u32_add_ok hadd_lt]
          dsimp only
          congr 1
          show Leader_Span.mk (start_off + 1 + 2) ((start_off + 1 + 2) + slen_u) true =
               Leader_Span.mk (UInt32.ofNat (start_off.toNat + 1 + 2))
                 (UInt32.ofNat (start_off.toNat + 1 + 2 + (lo_b.toNat + hi_b.toNat * 256))) true
          congr 1
          · apply u32_eq; rw [hpos1_toNat, u32_ofNat_toNat (by omega)]
          · apply u32_eq
            rw [u32_add_toNat hadd_lt, hpos1_toNat, hslen_toNat, u32_ofNat_toNat (by omega)]
        · have hfit_raw : ¬ ((blocks[start_off.toNat + 1]'(by omega)).toNat +
              (blocks[start_off.toNat + 1 + 1]'(by omega)).toNat * 256 ≤ end_off.toNat - (start_off.toNat + 1 + 2)) := hfit
          have hgt : decide (slen_u > end_off - (start_off + 1 + 2)) = true := by
            rw [decide_eq_true_eq]
            show (end_off - (start_off + 1 + 2)).toNat < slen_u.toNat
            rw [hrem1_toNat, hslen_toNat]; omega
          dsimp only [slen_u] at hgt
          rw [hgt]; simp [hfit_raw]
      · have hlt2 : decide (end_off - (start_off + 1) < (2 : UInt32)) = true := by
          rw [decide_eq_true_eq]
          show (end_off - (start_off + 1)).toNat < 2
          rw [hrem_toNat]; omega
        rw [hlt2]; simp [h2]
  · have hguard : (decide (start_off ≥ end_off) || decide (end_off > UInt32.ofNat blocks.size)) = true := by
      by_cases h1 : start_off.toNat < end_off.toNat
      · have h2 : blocks.size < end_off.toNat := by omega
        have hgt : decide (end_off > UInt32.ofNat blocks.size) = true := by
          rw [decide_eq_true_eq]
          show (UInt32.ofNat blocks.size).toNat < end_off.toNat
          rw [hblen]; exact h2
        simp [hgt]
      · have hge : decide (start_off ≥ end_off) = true := by
          rw [decide_eq_true_eq]; show end_off.toNat ≤ start_off.toNat; omega
        simp [hge]
    simp [hguard, hvalid]

/-- Bounds theorem: any accepted leader span lies strictly inside `[start_off, end_off] ⊆ [0, blocks.size]`. -/
theorem read_leader_span_bounds (blocks : Array UInt8) (start_off end_off : UInt32) (res : Leader_Span)
    (hbl : blocks.size ≤ MAX_POOL_BYTES.toNat)
    (hcall : read_leader_span blocks start_off end_off = .ok res)
    (hok : res.ok = true) :
    start_off.toNat < res.off.toNat ∧
    res.off.toNat ≤ res.u_end.toNat ∧
    res.u_end.toNat ≤ end_off.toNat ∧
    end_off.toNat ≤ blocks.size := by
  have hmaxp : MAX_POOL_BYTES.toNat = 67108864 := by rfl
  rw [read_leader_span_spec blocks start_off end_off hbl] at hcall
  injection hcall with heq
  subst heq
  unfold specReadLeaderSpan at hok ⊢
  by_cases h1 : start_off.toNat < end_off.toNat ∧ end_off.toNat ≤ blocks.size
  · simp only [h1, and_self, ↓reduceDIte] at hok ⊢
    by_cases h2 : (blocks[start_off.toNat]'(by omega)).toNat < 255
    · simp only [h2, ↓reduceIte] at hok ⊢
      by_cases h3 : (blocks[start_off.toNat]'(by omega)).toNat ≤ end_off.toNat - (start_off.toNat + 1)
      · simp only [h3, ↓reduceIte] at hok ⊢
        rw [u32_ofNat_toNat (by omega : start_off.toNat + 1 < 4294967296),
            u32_ofNat_toNat (by omega : start_off.toNat + 1 + (blocks[start_off.toNat]'(by omega)).toNat < 4294967296)]
        refine ⟨by omega, by omega, by omega, trivial⟩
      · simp [h3] at hok
    · simp only [h2, ↓reduceIte] at hok ⊢
      by_cases h4 : 2 ≤ end_off.toNat - (start_off.toNat + 1)
      · simp only [h4, ↓reduceDIte] at hok ⊢
        by_cases h5 : (blocks[start_off.toNat + 1]'(by omega)).toNat + (blocks[start_off.toNat + 1 + 1]'(by omega)).toNat * 256 ≤ end_off.toNat - (start_off.toNat + 1 + 2)
        · simp only [h5, ↓reduceIte] at hok ⊢
          rw [u32_ofNat_toNat (by omega : start_off.toNat + 1 + 2 < 4294967296),
              u32_ofNat_toNat (by omega : start_off.toNat + 1 + 2 + ((blocks[start_off.toNat + 1]'(by omega)).toNat + (blocks[start_off.toNat + 1 + 1]'(by omega)).toNat * 256) < 4294967296)]
          refine ⟨by omega, by omega, by omega, trivial⟩
        · simp [h5] at hok
      · simp [h4] at hok
  · simp [h1] at hok

theorem read_leader_span_ok (blocks : Array UInt8) (start_off end_off : UInt32)
    (hbl : blocks.size ≤ MAX_POOL_BYTES.toNat) :
    read_leader_span_no_fault blocks start_off end_off := by
  unfold read_leader_span_no_fault
  rw [read_leader_span_spec blocks start_off end_off hbl]
  rfl

theorem read_leader_span_ok_witness :
    ∃ (blocks : Array UInt8) (_start_off _end_off : UInt32)
      (_ : blocks.size ≤ MAX_POOL_BYTES.toNat), True :=
  ⟨#[2, 10, 20], 0, 3, by show 3 ≤ 67108864; omega, trivial⟩

-- ============================================================================
-- 13. find_compact_block (binary search over uncompressed block leaders)
-- ============================================================================

/-- Preconditions for a verified compact block directory (`Key_Block_Dir` / `Val_Block_Dir`). -/
def VerifiedBlockDir (blocks : Array UInt8) (dir : Array Block_Entry) : Prop :=
  blocks.size ≤ MAX_POOL_BYTES.toNat ∧
  dir.size ≤ MAX_ENTRIES.toNat + 1 ∧
  ∀ (b : Nat) (hb : b + 1 < dir.size),
    (specReadLeaderSpan blocks (dir[b]'(by omega)).byte_off (dir[b + 1]'hb).byte_off).ok = true

/-- Helper: `leaderLe blocks dir b query` holds iff `leader(b) ≤ query`. -/
def leaderLe (blocks : Array UInt8) (dir : Array Block_Entry) (b : Nat) (hb : b + 1 < dir.size)
    (query : Array UInt8) : Prop :=
  let ldr := specReadLeaderSpan blocks (dir[b]'(by omega)).byte_off (dir[b + 1]'hb).byte_off
  specBytesCmp blocks ldr.off.toNat ldr.u_end.toNat query ≤ (0 : Int32)

private theorem find_compact_block_loop_props (blocks : Array UInt8) (dir : Array Block_Entry)
    (query : Array UInt8)
    (hver : VerifiedBlockDir blocks dir)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (hdlen : 2 ≤ dir.size) :
    ∀ (k : Nat) (lo hi : UInt32),
      k = hi.toNat - lo.toNat →
      lo.toNat ≤ hi.toNat →
      hi.toNat ≤ dir.size - 1 →
      (∀ (j : Nat) (hj : j + 1 < dir.size), j < lo.toNat → leaderLe blocks dir j hj query) →
      (∀ (j : Nat) (hj : j + 1 < dir.size), hi.toNat ≤ j → ¬ leaderLe blocks dir j hj query) →
      (∀ (a b : Nat) (ha : a + 1 < dir.size) (hb : b + 1 < dir.size),
        a ≤ b → leaderLe blocks dir b hb query → leaderLe blocks dir a ha query) →
      ∃ lo_end : UInt32,
        find_compact_block__loop0 blocks dir query lo hi = .ok (none, lo_end, lo_end) ∧
        lo_end.toNat ≤ dir.size - 1 ∧
        (∀ (j : Nat) (hj : j + 1 < dir.size), j < lo_end.toNat → leaderLe blocks dir j hj query) ∧
        (∀ (j : Nat) (hj : j + 1 < dir.size), lo_end.toNat ≤ j → ¬ leaderLe blocks dir j hj query) := by
  have hmaxp : MAX_POOL_BYTES.toNat = 67108864 := by rfl
  have hmaxe : MAX_ENTRIES.toNat = 4194304 := by rfl
  rcases hver with ⟨hbl, hdsz, hldr_ok⟩
  intro k
  induction k using Nat.strongRecOn with
  | ind k ih =>
    intro lo hi hk hle hhi hlo_inv hhi_inv hmono
    by_cases hlt_nat : lo.toNat < hi.toNat
    · have hlt : lo < hi := hlt_nat
      have hsub_ok : lo.toNat ≤ hi.toNat := hle
      have hdiff_toNat : (hi - lo).toNat = hi.toNat - lo.toNat := u32_sub_toNat hsub_ok
      have hhalf_toNat : ((hi - lo) / (2 : UInt32)).toNat = (hi.toNat - lo.toNat) / 2 := by
        rw [UInt32.toNat_div, hdiff_toNat]; rfl
      have hmid_add_lt : lo.toNat + ((hi - lo) / (2 : UInt32)).toNat < 4294967296 := by
        rw [hhalf_toNat]; omega
      let mid : UInt32 := lo + (hi - lo) / (2 : UInt32)
      have hmid_toNat : mid.toNat = lo.toNat + (hi.toNat - lo.toNat) / 2 := by
        dsimp only [mid]; rw [u32_add_toNat hmid_add_lt, hhalf_toNat]
      have hmid_bounds : lo.toNat ≤ mid.toNat ∧ mid.toNat < hi.toNat := by omega
      have hmid_lt : mid.toNat < dir.size := by omega
      have hmid1_add_lt : mid.toNat + (1 : UInt32).toNat < 4294967296 := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      have hmid1_lt : mid.toNat + 1 < dir.size := by omega
      let bs := (dir[mid.toNat]'hmid_lt).byte_off
      let be := (dir[mid.toNat + 1]'hmid1_lt).byte_off
      let ldr := specReadLeaderSpan blocks bs be
      have hok_mid : ldr.ok = true := hldr_ok mid.toNat hmid1_lt
      have hldr_call : read_leader_span blocks bs be = .ok ldr := read_leader_span_spec blocks bs be hbl
      have hldr_b := read_leader_span_bounds blocks bs be ldr hbl hldr_call hok_mid
      have hcmp_call : bytes_cmp blocks ldr.off ldr.u_end query =
          .ok (specBytesCmp blocks ldr.off.toNat ldr.u_end.toNat query) :=
        bytes_cmp_spec blocks ldr.off ldr.u_end query hbl hquery (by omega)
      have hmeas_cur : find_compact_block__loop0_measure blocks dir query lo hi =
          .ok ((hi.toNat : Int) - (lo.toNat : Int)) := rfl
      have hm_cur : find_compact_block__loop0_m blocks dir query lo hi = hi.toNat - lo.toNat := by
        unfold find_compact_block__loop0_m; rw [hmeas_cur]; dsimp only; omega
      by_cases hle_mid : specBytesCmp blocks ldr.off.toNat ldr.u_end.toNat query ≤ (0 : Int32)
      · have hmid1_toNat : (mid + 1).toNat = mid.toNat + 1 := by
          rw [u32_add_toNat hmid1_add_lt]; rfl
        have hbody : find_compact_block__loop0_body blocks dir query lo hi =
            .ok (0, none, mid + 1, hi) := by
          unfold find_compact_block__loop0_body
          dsimp only
          rw [u32_sub_ok hsub_ok]
          simp only [bind, Except.bind, pure, Except.pure]
          rw [u32_add_ok hmid_add_lt]
          dsimp only
          rw [aget_ok_val dir mid.toNat hmid_lt]
          dsimp only
          rw [u32_add_ok hmid1_add_lt]
          dsimp only
          rw [hmid1_toNat, aget_ok_val dir (mid.toNat + 1) hmid1_lt]
          dsimp only
          rw [hldr_call]
          simp only [hok_mid, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
          rw [hcmp_call]
          simp only [hle_mid, decide_true, ↓reduceIte]
        have hmeas_next : find_compact_block__loop0_measure blocks dir query (mid + 1) hi =
            .ok ((hi.toNat : Int) - ((mid + 1).toNat : Int)) := rfl
        have hm_next : find_compact_block__loop0_m blocks dir query (mid + 1) hi = hi.toNat - (mid.toNat + 1) := by
          unfold find_compact_block__loop0_m; rw [hmeas_next, hmid1_toNat]; dsimp only; omega
        have hm_dec : find_compact_block__loop0_m blocks dir query (mid + 1) hi <
            find_compact_block__loop0_m blocks dir query lo hi := by
          rw [hm_next, hm_cur]; omega
        have hlo_inv' : ∀ (j : Nat) (hj : j + 1 < dir.size), j < (mid + 1).toNat → leaderLe blocks dir j hj query := by
          intro j hj hjlt
          exact hmono j mid.toNat hj hmid1_lt (by omega) hle_mid
        rcases ih (hi.toNat - (mid + 1).toNat) (by omega) (mid + 1) hi rfl (by omega) hhi hlo_inv' hhi_inv hmono with
          ⟨lo_end, hrec, h1, h2, h3⟩
        refine ⟨lo_end, ?_, h1, h2, h3⟩
        rw [find_compact_block__loop0]
        simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          hmeas_cur, bind, Except.bind, pure, Except.pure]
        have hneg : ¬ ((hi.toNat : Int) - (lo.toNat : Int) < 0) := by omega
        simp only [hneg, ↓reduceIte, hbody]
        have hne2 : ((0 : Nat) == 2) = false := rfl
        simp only [hne2, Bool.false_eq_true, ↓reduceIte, hmeas_next]
        have hdec_int : decide (((hi.toNat : Int) - ((mid + 1).toNat : Int)) < ((hi.toNat : Int) - (lo.toNat : Int))) = true := by
          rw [decide_eq_true_eq, hmid1_toNat]; omega
        simp only [hdec_int, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hm_dec]
        exact hrec
      · have hmid1_toNat : (mid + 1).toNat = mid.toNat + 1 := by
          rw [u32_add_toNat hmid1_add_lt]; rfl
        have hbody : find_compact_block__loop0_body blocks dir query lo hi =
            .ok (0, none, lo, mid) := by
          unfold find_compact_block__loop0_body
          dsimp only
          rw [u32_sub_ok hsub_ok]
          simp only [bind, Except.bind, pure, Except.pure]
          rw [u32_add_ok hmid_add_lt]
          dsimp only
          rw [aget_ok_val dir mid.toNat hmid_lt]
          dsimp only
          rw [u32_add_ok hmid1_add_lt]
          dsimp only
          rw [hmid1_toNat, aget_ok_val dir (mid.toNat + 1) hmid1_lt]
          dsimp only
          rw [hldr_call]
          simp only [hok_mid, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
          rw [hcmp_call]
          simp only [hle_mid, decide_false, Bool.false_eq_true, ↓reduceIte]
          rfl
        have hmeas_next : find_compact_block__loop0_measure blocks dir query lo mid =
            .ok ((mid.toNat : Int) - (lo.toNat : Int)) := rfl
        have hm_next : find_compact_block__loop0_m blocks dir query lo mid = mid.toNat - lo.toNat := by
          unfold find_compact_block__loop0_m; rw [hmeas_next]; dsimp only; omega
        have hm_dec : find_compact_block__loop0_m blocks dir query lo mid <
            find_compact_block__loop0_m blocks dir query lo hi := by
          rw [hm_next, hm_cur]; omega
        have hhi_inv' : ∀ (j : Nat) (hj : j + 1 < dir.size), mid.toNat ≤ j → ¬ leaderLe blocks dir j hj query := by
          intro j hj hjge hle_j
          exact hle_mid (hmono mid.toNat j hmid1_lt hj hjge hle_j)
        rcases ih (mid.toNat - lo.toNat) (by omega) lo mid rfl (by omega) (by omega) hlo_inv hhi_inv' hmono with
          ⟨lo_end, hrec, h1, h2, h3⟩
        refine ⟨lo_end, ?_, h1, h2, h3⟩
        rw [find_compact_block__loop0]
        simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          hmeas_cur, bind, Except.bind, pure, Except.pure]
        have hneg : ¬ ((hi.toNat : Int) - (lo.toNat : Int) < 0) := by omega
        simp only [hneg, ↓reduceIte, hbody]
        have hne2 : ((0 : Nat) == 2) = false := rfl
        simp only [hne2, Bool.false_eq_true, ↓reduceIte, hmeas_next]
        have hdec_int : decide (((mid.toNat : Int) - (lo.toNat : Int)) < ((hi.toNat : Int) - (lo.toNat : Int))) = true := by
          rw [decide_eq_true_eq]; omega
        simp only [hdec_int, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hm_dec]
        exact hrec
    · have heq_lo_hi : lo = hi := u32_eq (by omega)
      subst heq_lo_hi
      have hge : ¬ (lo < lo) := by intro h; have : lo.toNat < lo.toNat := h; omega
      refine ⟨lo, ?_, hhi, hlo_inv, hhi_inv⟩
      unfold find_compact_block__loop0
      simp [hge]; rfl

/-- Soundness of `find_compact_block`: when leaders are monotone with respect to `query`,
    any returned block `idx` satisfies `leader(idx) ≤ query` and (if `idx + 1 < n_blocks`) `query < leader(idx + 1)`. -/
theorem find_compact_block_sound (blocks : Array UInt8) (dir : Array Block_Entry) (query : Array UInt8)
    (hver : VerifiedBlockDir blocks dir)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (hmono : ∀ (a b : Nat) (ha : a + 1 < dir.size) (hb : b + 1 < dir.size),
      a ≤ b → leaderLe blocks dir b hb query → leaderLe blocks dir a ha query) :
    ∃ res : Lookup_Result,
      find_compact_block blocks dir query = .ok res ∧
      (res.found = true →
        ∃ h1 : res.idx.toNat + 1 < dir.size,
          leaderLe blocks dir res.idx.toNat h1 query ∧
          ∀ h2 : res.idx.toNat + 2 < dir.size, ¬ leaderLe blocks dir (res.idx.toNat + 1) h2 query) ∧
      (res.found = false →
        res.idx = 0 ∧ (dir.size < 2 ∨ ∀ h0 : 1 < dir.size, ¬ leaderLe blocks dir 0 h0 query)) := by
  have hmaxe : MAX_ENTRIES.toNat = 4194304 := by rfl
  rcases hver with ⟨hbl, hdsz, hldr_ok⟩
  unfold find_compact_block
  rw [u32_len_ok (by omega)]
  simp only [bind, Except.bind, pure, Except.pure]
  have hd_toNat : (UInt32.ofNat dir.size).toNat = dir.size := u32_ofNat_toNat (by omega)
  by_cases hd2 : dir.size < 2
  · have hlt2 : decide (UInt32.ofNat dir.size < (2 : UInt32)) = true := by
      rw [decide_eq_true_eq]; show (UInt32.ofNat dir.size).toNat < 2; rw [hd_toNat]; exact hd2
    simp only [hlt2, ↓reduceIte]
    exact ⟨{ idx := 0, found := false }, rfl, by intro h; simp at h, fun _ => ⟨rfl, Or.inl hd2⟩⟩
  · have hge2 : 2 ≤ dir.size := by omega
    have hlt2 : decide (UInt32.ofNat dir.size < (2 : UInt32)) = false := by
      rw [decide_eq_false_iff_not]; intro h; have : (UInt32.ofNat dir.size).toNat < 2 := h
      rw [hd_toNat] at this; omega
    simp only [hlt2, Bool.false_eq_true, ↓reduceIte]
    have hsub1 : (1 : UInt32).toNat ≤ (UInt32.ofNat dir.size).toNat := by
      have h1 : (1 : UInt32).toNat = 1 := rfl; rw [hd_toNat]; omega
    rw [u32_sub_ok hsub1]
    dsimp only
    have hnb_toNat : (UInt32.ofNat dir.size - 1).toNat = dir.size - 1 := by
      rw [u32_sub_toNat hsub1, hd_toNat]; rfl
    rcases find_compact_block_loop_props blocks dir query ⟨hbl, hdsz, hldr_ok⟩ hquery hge2
      (dir.size - 1) 0 (UInt32.ofNat dir.size - 1)
      (by rw [hnb_toNat]; have : (0 : UInt32).toNat = 0 := rfl; omega)
      (by have : (0 : UInt32).toNat = 0 := rfl; omega) (by rw [hnb_toNat]; exact Nat.le_refl _)
      (by intro j _ hj; have : (0 : UInt32).toNat = 0 := rfl; omega)
      (by intro j hj hge; rw [hnb_toNat] at hge; omega)
      hmono with ⟨lo_end, hloop, hlo_le, hlo_inv, hhi_inv⟩
    rw [hloop]
    dsimp only
    by_cases hzero : lo_end = (0 : UInt32)
    · simp only [hzero, decide_true, ↓reduceIte]
      refine ⟨{ idx := 0, found := false }, rfl, by intro h; simp at h, ?_⟩
      intro _
      refine ⟨rfl, Or.inr ?_⟩
      intro h0
      exact hhi_inv 0 h0 (by rw [hzero]; exact Nat.le_refl _)
    · have hpos : (1 : UInt32).toNat ≤ lo_end.toNat := by
        have h1 : (1 : UInt32).toNat = 1 := rfl
        cases Nat.eq_zero_or_pos lo_end.toNat with
        | inr h => omega
        | inl h0 => exfalso; exact hzero (u32_eq h0)
      have hne0 : decide (lo_end = (0 : UInt32)) = false := by simp [hzero]
      simp only [hne0, Bool.false_eq_true, ↓reduceIte]
      rw [u32_sub_ok hpos]
      dsimp only
      have hidx_toNat : (lo_end - 1).toNat = lo_end.toNat - 1 := by
        rw [u32_sub_toNat hpos]; rfl
      refine ⟨{ idx := lo_end - 1, found := true }, rfl, ?_, by intro h; simp at h⟩
      intro _
      have h1 : (lo_end - 1).toNat + 1 < dir.size := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      refine ⟨h1, hlo_inv (lo_end - 1).toNat h1 (by have : (1 : UInt32).toNat = 1 := rfl; omega), ?_⟩
      intro h2
      exact hhi_inv ((lo_end - 1).toNat + 1) h2 (by have : (1 : UInt32).toNat = 1 := rfl; omega)

/-- Completeness of `find_compact_block`: if block `b` brackets `query`, binary search returns `b`. -/
theorem find_compact_block_complete (blocks : Array UInt8) (dir : Array Block_Entry) (query : Array UInt8)
    (b : Nat) (hb : b + 1 < dir.size)
    (hver : VerifiedBlockDir blocks dir)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (hmono : ∀ (a c : Nat) (ha : a + 1 < dir.size) (hc : c + 1 < dir.size),
      a ≤ c → leaderLe blocks dir c hc query → leaderLe blocks dir a ha query)
    (hble : leaderLe blocks dir b hb query)
    (hbnext : ∀ hb2 : b + 2 < dir.size, ¬ leaderLe blocks dir (b + 1) hb2 query) :
    find_compact_block blocks dir query = .ok { idx := UInt32.ofNat b, found := true } := by
  have hmaxe : MAX_ENTRIES.toNat = 4194304 := by rfl
  rcases find_compact_block_sound blocks dir query hver hquery hmono with ⟨res, hcall, hfound, hnot⟩
  rw [hcall]
  congr 1
  cases hrf : res.found with
  | false =>
    rcases hnot hrf with ⟨_, hcases⟩
    rcases hcases with hlt2 | hgt0
    · omega
    · exfalso
      have h0 : 1 < dir.size := by omega
      exact hgt0 h0 (hmono 0 b h0 hb (by omega) hble)
  | true =>
    rcases hfound hrf with ⟨h1, hle_r, hgt_r⟩
    have heq_idx : res.idx.toNat = b := by
      cases Nat.lt_trichotomy res.idx.toNat b with
      | inl hlt =>
        exfalso
        have h2 : res.idx.toNat + 2 < dir.size := by omega
        exact hgt_r h2 (hmono (res.idx.toNat + 1) b h2 hb (by omega) hble)
      | inr hge =>
        cases hge with
        | inl heq => exact heq
        | inr hgt =>
          exfalso
          have hb2 : b + 2 < dir.size := by omega
          exact hbnext hb2 (hmono (b + 1) res.idx.toNat hb2 h1 (by omega) hle_r)
    cases res with
    | mk idx found =>
      simp only at hrf heq_idx
      subst hrf
      congr 1
      apply u32_eq
      rw [heq_idx, u32_ofNat_toNat (by have := hver.2.1; omega)]

/-- A directory whose leader span fails returns `{idx := 0, found := false}` without faulting. -/
theorem find_compact_block_bad_leader (blocks : Array UInt8) (dir : Array Block_Entry) (query : Array UInt8)
    (hbl : blocks.size ≤ MAX_POOL_BYTES.toNat)
    (hdlen : dir.size = 2)
    (hbad : (specReadLeaderSpan blocks (dir[0]'(by omega)).byte_off (dir[1]'(by omega)).byte_off).ok = false) :
    find_compact_block blocks dir query = .ok { idx := 0, found := false } := by
  have hmaxp : MAX_POOL_BYTES.toNat = 67108864 := by rfl
  unfold find_compact_block
  rw [u32_len_ok (by omega)]
  simp only [bind, Except.bind, pure, Except.pure, hdlen]
  have h2 : decide (UInt32.ofNat 2 < (2 : UInt32)) = false := by decide
  simp only [h2, Bool.false_eq_true, ↓reduceIte]
  rw [u32_sub_ok (by decide : (1 : UInt32).toNat ≤ (UInt32.ofNat 2).toNat)]
  dsimp only
  have hnb : UInt32.ofNat 2 - 1 = (1 : UInt32) := by decide
  rw [hnb, find_compact_block__loop0]
  have hlt : decide ((0 : UInt32) < (1 : UInt32)) = true := by decide
  simp only [hlt, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
  have hm : find_compact_block__loop0_measure blocks dir query 0 1 = .ok 1 := rfl
  rw [hm]
  simp only [bind, Except.bind, pure, Except.pure]
  have hnotneg : ¬ ((1 : Int) < 0) := by omega
  simp only [hnotneg, ↓reduceIte]
  have hbody : find_compact_block__loop0_body blocks dir query 0 1 =
      .ok (2, some { idx := 0, found := false }, 0, 1) := by
    unfold find_compact_block__loop0_body
    dsimp only
    rw [u32_sub_ok (by decide : (0 : UInt32).toNat ≤ (1 : UInt32).toNat)]
    simp only [bind, Except.bind, pure, Except.pure]
    have hd0 : ((1 : UInt32) - (0 : UInt32)) / (2 : UInt32) = (0 : UInt32) := by decide
    rw [hd0, u32_add_ok (by decide : (0 : UInt32).toNat + (0 : UInt32).toNat < 4294967296)]
    dsimp only
    have h00 : (0 : UInt32) + (0 : UInt32) = (0 : UInt32) := by decide
    have h0n : (0 : UInt32).toNat = 0 := rfl
    rw [h00, h0n, aget_ok_val dir 0 (by omega)]
    dsimp only
    rw [u32_add_ok (by decide : (0 : UInt32).toNat + (1 : UInt32).toNat < 4294967296)]
    dsimp only
    have h01 : ((0 : UInt32) + (1 : UInt32)).toNat = 1 := by decide
    rw [h01, aget_ok_val dir 1 (by omega)]
    dsimp only
    rw [read_leader_span_spec blocks (dir[0]'(by omega)).byte_off (dir[1]'(by omega)).byte_off hbl]
    simp [hbad]
  rw [hbody]
  simp

theorem find_compact_block_ok (blocks : Array UInt8) (dir : Array Block_Entry) (query : Array UInt8)
    (hver : VerifiedBlockDir blocks dir)
    (hquery : query.size ≤ MAX_POOL_BYTES.toNat)
    (hmono : ∀ (a b : Nat) (ha : a + 1 < dir.size) (hb : b + 1 < dir.size),
      a ≤ b → leaderLe blocks dir b hb query → leaderLe blocks dir a ha query) :
    find_compact_block_no_fault blocks dir query := by
  unfold find_compact_block_no_fault
  rcases find_compact_block_sound blocks dir query hver hquery hmono with ⟨res, hcall, _, _⟩
  rw [hcall]; rfl

theorem find_compact_block_ok_witness :
    ∃ (blocks : Array UInt8) (dir : Array Block_Entry) (query : Array UInt8)
      (_ : VerifiedBlockDir blocks dir)
      (_ : query.size ≤ MAX_POOL_BYTES.toNat)
      (_ : ∀ (a b : Nat) (ha : a + 1 < dir.size) (hb : b + 1 < dir.size),
        a ≤ b → leaderLe blocks dir b hb query → leaderLe blocks dir a ha query), True := by
  refine ⟨#[1, 5], #[{ byte_off := 0, aux_base := 0 }, { byte_off := 2, aux_base := 1 }], #[5],
    ?_, by show 1 ≤ 67108864; omega, ?_, trivial⟩
  · refine ⟨by show 2 ≤ 67108864; omega, by show 2 ≤ 4194305; omega, ?_⟩
    intro b hb
    have hsz : (#[{ byte_off := (0 : UInt32), aux_base := 0 }, { byte_off := 2, aux_base := 1 }] : Array Block_Entry).size = 2 := rfl
    have hb0 : b = 0 := by omega
    subst hb0; rfl
  · intro a b ha hb hab hle
    have hsz : (#[{ byte_off := (0 : UInt32), aux_base := 0 }, { byte_off := 2, aux_base := 1 }] : Array Block_Entry).size = 2 := rfl
    have ha0 : a = 0 := by omega
    have hb0 : b = 0 := by omega
    subst ha0; subst hb0; exact hle

-- ============================================================================
-- 14. find_token_block (binary search over key_block_dir.aux_base)
-- ============================================================================

/-- Preconditions for a verified token block directory (`aux_base` ascending). -/
def VerifiedTokenDir (dir : Array Block_Entry) : Prop :=
  dir.size ≤ MAX_ENTRIES.toNat + 1 ∧
  ∀ (i : Nat) (hi : i + 1 < dir.size),
    (dir[i]'(by omega)).aux_base.toNat ≤ (dir[i + 1]'hi).aux_base.toNat

private theorem token_dir_mono (dir : Array Block_Entry) (hver : VerifiedTokenDir dir) :
    ∀ (a b : Nat) (ha : a < dir.size) (hb : b < dir.size),
      a ≤ b → (dir[a]'ha).aux_base.toNat ≤ (dir[b]'hb).aux_base.toNat := by
  intro a b ha hb hab
  induction b with
  | zero =>
    have : a = 0 := by omega
    subst this; exact Nat.le_refl _
  | succ b ih =>
    by_cases h : a = b + 1
    · subst h; exact Nat.le_refl _
    · have h1 := ih (by omega) (by omega)
      have h2 := hver.2 b hb
      omega

private theorem find_token_block_loop_props (dir : Array Block_Entry) (tok_idx : UInt32)
    (hver : VerifiedTokenDir dir) (hd2 : 2 ≤ dir.size) :
    ∀ (k : Nat) (lo hi : UInt32),
      k = hi.toNat - lo.toNat →
      lo.toNat ≤ hi.toNat →
      hi.toNat ≤ dir.size - 1 →
      (hlo_bound : lo.toNat < dir.size) →
      (hhi_bound : hi.toNat < dir.size) →
      (dir[lo.toNat]'hlo_bound).aux_base.toNat ≤ tok_idx.toNat →
      tok_idx.toNat < (dir[hi.toNat]'hhi_bound).aux_base.toNat →
      ∃ (blk : UInt32) (hblk : blk.toNat + 1 < dir.size),
        find_token_block__loop0 dir tok_idx lo hi = .ok (none, blk, blk) ∧
        (dir[blk.toNat]'(by omega)).aux_base.toNat ≤ tok_idx.toNat ∧
        tok_idx.toNat < (dir[blk.toNat + 1]'hblk).aux_base.toNat := by
  have hmaxe : MAX_ENTRIES.toNat = 4194304 := by rfl
  have hdsz := hver.1
  intro k
  induction k using Nat.strongRecOn with
  | ind k ih =>
    intro lo hi hk hle hhi hlo_b hhi_b hlo_le hhi_gt
    by_cases hlt_nat : lo.toNat < hi.toNat
    · have hlt : lo < hi := hlt_nat
      have hdiff_toNat : (hi - lo).toNat = hi.toNat - lo.toNat := u32_sub_toNat hle
      have hhalf_toNat : ((hi - lo) / (2 : UInt32)).toNat = (hi.toNat - lo.toNat) / 2 := by
        rw [UInt32.toNat_div, hdiff_toNat]; rfl
      have hmid_add_lt : lo.toNat + ((hi - lo) / (2 : UInt32)).toNat < 4294967296 := by
        rw [hhalf_toNat]; omega
      let mid : UInt32 := lo + (hi - lo) / (2 : UInt32)
      have hmid_toNat : mid.toNat = lo.toNat + (hi.toNat - lo.toNat) / 2 := by
        dsimp only [mid]; rw [u32_add_toNat hmid_add_lt, hhalf_toNat]
      have hmid_bounds : lo.toNat ≤ mid.toNat ∧ mid.toNat < hi.toNat := by omega
      have hmid1_add_lt : mid.toNat + (1 : UInt32).toNat < 4294967296 := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      have hmid1_toNat : (mid + 1).toNat = mid.toNat + 1 := by
        rw [u32_add_toNat hmid1_add_lt]; rfl
      have hmid1_lt : mid.toNat + 1 < dir.size := by omega
      have hmeas_cur : find_token_block__loop0_measure dir tok_idx lo hi =
          .ok ((hi.toNat : Int) - (lo.toNat : Int)) := rfl
      have hm_cur : find_token_block__loop0_m dir tok_idx lo hi = hi.toNat - lo.toNat := by
        unfold find_token_block__loop0_m; rw [hmeas_cur]; dsimp only; omega
      by_cases hcond : (dir[mid.toNat + 1]'hmid1_lt).aux_base.toNat ≤ tok_idx.toNat
      · have hcond_u32 : decide ((dir[mid.toNat + 1]'hmid1_lt).aux_base ≤ tok_idx) = true := by
          rw [decide_eq_true_eq]; exact hcond
        have hbody : find_token_block__loop0_body dir tok_idx lo hi = .ok (0, none, mid + 1, hi) := by
          unfold find_token_block__loop0_body
          dsimp only
          rw [u32_sub_ok hle]
          simp only [bind, Except.bind, pure, Except.pure]
          rw [u32_add_ok hmid_add_lt]
          dsimp only
          rw [u32_add_ok hmid1_add_lt]
          dsimp only
          rw [hmid1_toNat, aget_ok_val dir (mid.toNat + 1) hmid1_lt]
          dsimp only
          rw [hcond_u32]
          simp only [↓reduceIte]
        have hmeas_next : find_token_block__loop0_measure dir tok_idx (mid + 1) hi =
            .ok ((hi.toNat : Int) - ((mid + 1).toNat : Int)) := rfl
        have hm_next : find_token_block__loop0_m dir tok_idx (mid + 1) hi = hi.toNat - (mid.toNat + 1) := by
          unfold find_token_block__loop0_m; rw [hmeas_next, hmid1_toNat]; dsimp only; omega
        have hm_dec : find_token_block__loop0_m dir tok_idx (mid + 1) hi <
            find_token_block__loop0_m dir tok_idx lo hi := by
          rw [hm_next, hm_cur]; omega
        rcases ih (hi.toNat - (mid + 1).toNat) (by omega) (mid + 1) hi rfl (by omega) hhi
          (by omega) hhi_b (by simp only [hmid1_toNat]; exact hcond) hhi_gt with ⟨blk, h1, hrec, h2, h3⟩
        refine ⟨blk, h1, ?_, h2, h3⟩
        rw [find_token_block__loop0]
        simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          hmeas_cur, bind, Except.bind, pure, Except.pure]
        have hneg : ¬ ((hi.toNat : Int) - (lo.toNat : Int) < 0) := by omega
        simp only [hneg, ↓reduceIte, hbody, hmeas_next]
        have hdec_int : decide (((hi.toNat : Int) - ((mid + 1).toNat : Int)) < ((hi.toNat : Int) - (lo.toNat : Int))) = true := by
          rw [decide_eq_true_eq, hmid1_toNat]; omega
        simp only [hdec_int, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hm_dec]
        exact hrec
      · have hcond_u32 : decide ((dir[mid.toNat + 1]'hmid1_lt).aux_base ≤ tok_idx) = false := by
          rw [decide_eq_false_iff_not]; intro h; exact hcond h
        have hbody : find_token_block__loop0_body dir tok_idx lo hi = .ok (0, none, lo, mid) := by
          unfold find_token_block__loop0_body
          dsimp only
          rw [u32_sub_ok hle]
          simp only [bind, Except.bind, pure, Except.pure]
          rw [u32_add_ok hmid_add_lt]
          dsimp only
          rw [u32_add_ok hmid1_add_lt]
          dsimp only
          rw [hmid1_toNat, aget_ok_val dir (mid.toNat + 1) hmid1_lt]
          dsimp only
          rw [hcond_u32]
          simp only [Bool.false_eq_true, ↓reduceIte]
          rfl
        have hmeas_next : find_token_block__loop0_measure dir tok_idx lo mid =
            .ok ((mid.toNat : Int) - (lo.toNat : Int)) := rfl
        have hm_next : find_token_block__loop0_m dir tok_idx lo mid = mid.toNat - lo.toNat := by
          unfold find_token_block__loop0_m; rw [hmeas_next]; dsimp only; omega
        have hm_dec : find_token_block__loop0_m dir tok_idx lo mid <
            find_token_block__loop0_m dir tok_idx lo hi := by
          rw [hm_next, hm_cur]; omega
        by_cases hmid_eq_lo : mid.toNat = lo.toNat
        · have heq : lo = mid := u32_eq hmid_eq_lo.symm
          have hge : ¬ (lo < mid) := by rw [← heq]; intro h; have : lo.toNat < lo.toNat := h; omega
          refine ⟨lo, by omega, ?_, hlo_le, ?_⟩
          · rw [find_token_block__loop0]
            simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              hmeas_cur, bind, Except.bind, pure, Except.pure]
            have hneg : ¬ ((hi.toNat : Int) - (lo.toNat : Int) < 0) := by omega
            simp only [hneg, ↓reduceIte, hbody, hmeas_next]
            have hdec_int : decide (((mid.toNat : Int) - (lo.toNat : Int)) < ((hi.toNat : Int) - (lo.toNat : Int))) = true := by
              rw [decide_eq_true_eq]; omega
            simp only [hdec_int, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hm_dec]
            unfold find_token_block__loop0
            simp [← heq]; rfl
          · have hlt_c := Nat.lt_of_not_ge hcond
            have hidx_eq : lo.toNat + 1 = mid.toNat + 1 := by omega
            have hget_eq : (dir[lo.toNat + 1]'(by omega)).aux_base = (dir[mid.toNat + 1]'hmid1_lt).aux_base := by
              congr 1; simp [hidx_eq]
            rw [hget_eq]; exact hlt_c
        · have hmid_gt_lo : lo.toNat < mid.toNat := by omega
          by_cases hlt_mid : tok_idx.toNat < (dir[mid.toNat]'(by omega)).aux_base.toNat
          · rcases ih (mid.toNat - lo.toNat) (by omega) lo mid rfl (by omega) (by omega) hlo_b (by omega) hlo_le hlt_mid with
              ⟨blk, h1, hrec, h2, h3⟩
            refine ⟨blk, h1, ?_, h2, h3⟩
            rw [find_token_block__loop0]
            simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              hmeas_cur, bind, Except.bind, pure, Except.pure]
            have hneg : ¬ ((hi.toNat : Int) - (lo.toNat : Int) < 0) := by omega
            simp only [hneg, ↓reduceIte, hbody, hmeas_next]
            have hdec_int : decide (((mid.toNat : Int) - (lo.toNat : Int)) < ((hi.toNat : Int) - (lo.toNat : Int))) = true := by
              rw [decide_eq_true_eq]; omega
            simp only [hdec_int, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hm_dec]
            exact hrec
          · have hge_mid : (dir[mid.toNat]'(by omega)).aux_base.toNat ≤ tok_idx.toNat := by omega
            have hreach : ∀ (m : Nat) (a : UInt32), m = mid.toNat - a.toNat → a.toNat ≤ mid.toNat →
                find_token_block__loop0 dir tok_idx a mid = .ok (none, mid, mid) := by
              intro m
              induction m using Nat.strongRecOn with
              | ind m ihm =>
                intro a hm_a ha_le
                by_cases ha_lt : a.toNat < mid.toNat
                · have ha_lt_u : a < mid := ha_lt
                  have hda : (mid - a).toNat = mid.toNat - a.toNat := u32_sub_toNat ha_le
                  have hha : ((mid - a) / (2 : UInt32)).toNat = (mid.toNat - a.toNat) / 2 := by
                    rw [UInt32.toNat_div, hda]; rfl
                  have hma_lt : a.toNat + ((mid - a) / (2 : UInt32)).toNat < 4294967296 := by rw [hha]; omega
                  let m2 : UInt32 := a + (mid - a) / (2 : UInt32)
                  have hm2_toNat : m2.toNat = a.toNat + (mid.toNat - a.toNat) / 2 := by
                    dsimp only [m2]; rw [u32_add_toNat hma_lt, hha]
                  have hm2_1_add : m2.toNat + (1 : UInt32).toNat < 4294967296 := by
                    have : (1 : UInt32).toNat = 1 := rfl; omega
                  have hm2_1_toNat : (m2 + 1).toNat = m2.toNat + 1 := by
                    rw [u32_add_toNat hm2_1_add]; rfl
                  have hm2_1_le_mid : m2.toNat + 1 ≤ mid.toNat := by omega
                  have hdir_le : (dir[m2.toNat + 1]'(by omega)).aux_base.toNat ≤ tok_idx.toNat := by
                    have hmon := token_dir_mono dir hver (m2.toNat + 1) mid.toNat (by omega) (by omega) hm2_1_le_mid
                    omega
                  have hc2 : decide ((dir[m2.toNat + 1]'(by omega)).aux_base ≤ tok_idx) = true := by
                    rw [decide_eq_true_eq]; exact hdir_le
                  have hb2 : find_token_block__loop0_body dir tok_idx a mid = .ok (0, none, m2 + 1, mid) := by
                    unfold find_token_block__loop0_body
                    dsimp only
                    rw [u32_sub_ok ha_le]
                    simp only [bind, Except.bind, pure, Except.pure]
                    rw [u32_add_ok hma_lt]
                    dsimp only
                    rw [u32_add_ok hm2_1_add]
                    dsimp only
                    rw [hm2_1_toNat, aget_ok_val dir (m2.toNat + 1) (by omega)]
                    dsimp only
                    rw [hc2]
                    simp only [↓reduceIte]
                  have hmc : find_token_block__loop0_measure dir tok_idx a mid = .ok ((mid.toNat : Int) - (a.toNat : Int)) := rfl
                  have hmn : find_token_block__loop0_measure dir tok_idx (m2 + 1) mid = .ok ((mid.toNat : Int) - ((m2 + 1).toNat : Int)) := rfl
                  have hmd : find_token_block__loop0_m dir tok_idx (m2 + 1) mid < find_token_block__loop0_m dir tok_idx a mid := by
                    unfold find_token_block__loop0_m; rw [hmc, hmn, hm2_1_toNat]; dsimp only; omega
                  rw [find_token_block__loop0]
                  simp only [ha_lt_u, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
                    hmc, bind, Except.bind, pure, Except.pure]
                  have hng : ¬ ((mid.toNat : Int) - (a.toNat : Int) < 0) := by omega
                  simp only [hng, ↓reduceIte, hb2, hmn]
                  have hdi : decide (((mid.toNat : Int) - ((m2 + 1).toNat : Int)) < ((mid.toNat : Int) - (a.toNat : Int))) = true := by
                    rw [decide_eq_true_eq, hm2_1_toNat]; omega
                  simp only [hdi, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hmd]
                  exact ihm (mid.toNat - (m2 + 1).toNat) (by omega) (m2 + 1) rfl (by omega)
                · have ha_eq : a = mid := u32_eq (by omega)
                  subst ha_eq
                  have hnot : ¬ (mid < mid) := by intro h; have : mid.toNat < mid.toNat := h; omega
                  unfold find_token_block__loop0; simp [hnot]; rfl
            refine ⟨mid, hmid1_lt, ?_, hge_mid, Nat.lt_of_not_ge hcond⟩
            rw [find_token_block__loop0]
            simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              hmeas_cur, bind, Except.bind, pure, Except.pure]
            have hneg : ¬ ((hi.toNat : Int) - (lo.toNat : Int) < 0) := by omega
            simp only [hneg, ↓reduceIte, hbody, hmeas_next]
            have hdec_int : decide (((mid.toNat : Int) - (lo.toNat : Int)) < ((hi.toNat : Int) - (lo.toNat : Int))) = true := by
              rw [decide_eq_true_eq]; omega
            simp only [hdec_int, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hm_dec]
            exact hreach (mid.toNat - lo.toNat) lo rfl (by omega)
    · have heq : lo = hi := u32_eq (by omega)
      subst heq
      omega

/-- Full specification of `find_token_block` over a verified monotone block directory. -/
theorem find_token_block_spec (dir : Array Block_Entry) (tok_idx : UInt32)
    (hver : VerifiedTokenDir dir) :
    ∃ res : Lookup_Result,
      find_token_block dir tok_idx = .ok res ∧
      (res.found = true →
        ∃ h1 : res.idx.toNat + 1 < dir.size,
          (dir[res.idx.toNat]'(by omega)).aux_base.toNat ≤ tok_idx.toNat ∧
          tok_idx.toNat < (dir[res.idx.toNat + 1]'h1).aux_base.toNat) ∧
      (res.found = false →
        res.idx = 0 ∧
        (dir.size < 2 ∨
          (∃ h0 : 0 < dir.size, tok_idx.toNat < (dir[0]'h0).aux_base.toNat) ∨
          (∃ hn : dir.size - 1 < dir.size, (dir[dir.size - 1]'hn).aux_base.toNat ≤ tok_idx.toNat))) := by
  have hmaxe : MAX_ENTRIES.toNat = 4194304 := by rfl
  have hdsz := hver.1
  unfold find_token_block
  rw [u32_len_ok (by omega)]
  simp only [bind, Except.bind, pure, Except.pure]
  have hd_toNat : (UInt32.ofNat dir.size).toNat = dir.size := u32_ofNat_toNat (by omega)
  by_cases hd2 : dir.size < 2
  · have hlt2 : decide (UInt32.ofNat dir.size < (2 : UInt32)) = true := by
      rw [decide_eq_true_eq]; show (UInt32.ofNat dir.size).toNat < 2; rw [hd_toNat]; exact hd2
    simp only [hlt2, ↓reduceIte]
    exact ⟨{ idx := 0, found := false }, rfl, by intro h; simp at h, fun _ => ⟨rfl, Or.inl hd2⟩⟩
  · have hge2 : 2 ≤ dir.size := by omega
    have hlt2 : decide (UInt32.ofNat dir.size < (2 : UInt32)) = false := by
      rw [decide_eq_false_iff_not]; intro h; have : (UInt32.ofNat dir.size).toNat < 2 := h
      rw [hd_toNat] at this; omega
    simp only [hlt2, Bool.false_eq_true, ↓reduceIte]
    have hsub1 : (1 : UInt32).toNat ≤ (UInt32.ofNat dir.size).toNat := by
      have : (1 : UInt32).toNat = 1 := rfl; rw [hd_toNat]; omega
    rw [u32_sub_ok hsub1]
    dsimp only
    have hnb_toNat : (UInt32.ofNat dir.size - 1).toNat = dir.size - 1 := by
      rw [u32_sub_toNat hsub1, hd_toNat]; rfl
    have h0_toNat : (0 : UInt32).toNat = 0 := rfl
    rw [h0_toNat, aget_ok_val dir 0 (by omega)]
    dsimp only
    by_cases hlt0 : tok_idx.toNat < (dir[0]'(by omega)).aux_base.toNat
    · have hc0 : decide (tok_idx < (dir[0]'(by omega)).aux_base) = true := by
        rw [decide_eq_true_eq]; exact hlt0
      rw [hc0]
      simp only [↓reduceIte]
      exact ⟨{ idx := 0, found := false }, rfl, by intro h; simp at h,
        fun _ => ⟨rfl, Or.inr (Or.inl ⟨by omega, hlt0⟩)⟩⟩
    · have hc0 : decide (tok_idx < (dir[0]'(by omega)).aux_base) = false := by
        rw [decide_eq_false_iff_not]; intro h; exact hlt0 h
      rw [hc0]
      simp only [Bool.false_eq_true, ↓reduceIte, hnb_toNat]
      rw [aget_ok_val dir (dir.size - 1) (by omega)]
      dsimp only
      by_cases hge_end : (dir[dir.size - 1]'(by omega)).aux_base.toNat ≤ tok_idx.toNat
      · have hce : decide (tok_idx ≥ (dir[dir.size - 1]'(by omega)).aux_base) = true := by
          rw [decide_eq_true_eq]; exact hge_end
        rw [hce]
        simp only [↓reduceIte]
        exact ⟨{ idx := 0, found := false }, rfl, by intro h; simp at h,
          fun _ => ⟨rfl, Or.inr (Or.inr ⟨by omega, hge_end⟩)⟩⟩
      · have hce : decide (tok_idx ≥ (dir[dir.size - 1]'(by omega)).aux_base) = false := by
          rw [decide_eq_false_iff_not]; intro h; exact hge_end h
        rw [hce]
        simp only [Bool.false_eq_true, ↓reduceIte]
        rcases find_token_block_loop_props dir tok_idx hver hge2
          (dir.size - 1) 0 (UInt32.ofNat dir.size - 1)
          (by rw [hnb_toNat, h0_toNat]; omega) (by rw [h0_toNat]; omega) (by rw [hnb_toNat]; exact Nat.le_refl _)
          (by rw [h0_toNat]; omega) (by rw [hnb_toNat]; omega)
          (by simp only [h0_toNat]; omega) (by simp only [hnb_toNat]; omega) with ⟨blk, h1, hloop, h2, h3⟩
        rw [hloop]
        dsimp only
        exact ⟨{ idx := blk, found := true }, rfl, fun _ => ⟨h1, h2, h3⟩, by intro h; simp at h⟩

theorem find_token_block_ok (dir : Array Block_Entry) (tok_idx : UInt32)
    (hver : VerifiedTokenDir dir) :
    find_token_block_no_fault dir tok_idx := by
  unfold find_token_block_no_fault
  rcases find_token_block_spec dir tok_idx hver with ⟨res, hcall, _, _⟩
  rw [hcall]; rfl

theorem find_token_block_ok_witness :
    ∃ (dir : Array Block_Entry) (_tok_idx : UInt32)
      (_ : VerifiedTokenDir dir), True := by
  refine ⟨#[{ byte_off := 0, aux_base := 0 }, { byte_off := 2, aux_base := 3 }], 1, ?_, trivial⟩
  refine ⟨by show 2 ≤ 4194305; omega, ?_⟩
  intro i hi
  have hsz : (#[{ byte_off := (0 : UInt32), aux_base := 0 }, { byte_off := 2, aux_base := 3 }] : Array Block_Entry).size = 2 := rfl
  have hi0 : i = 0 := by omega
  subst hi0; change 0 ≤ 3; omega

-- ============================================================================
-- 15. popcount64 (exact 64-bit SWAR population count)
-- ============================================================================

/-- Independent specification: number of set bits in the low `k` bits of `n`. -/
def specPopcountNat (n : Nat) : Nat → Nat
  | 0 => 0
  | k + 1 => specPopcountNat n k + (n / 2 ^ k) % 2

private theorem specPopcountNat_le (n k : Nat) : specPopcountNat n k ≤ k := by
  induction k with
  | zero => simp [specPopcountNat]
  | succ k ih =>
    unfold specPopcountNat
    have : (n / 2 ^ k) % 2 ≤ 1 := by omega
    omega

private theorem specPopcountNat_split (n a b : Nat) :
    specPopcountNat n (a + b) = specPopcountNat n a + specPopcountNat (n / 2 ^ a) b := by
  induction b with
  | zero => simp [specPopcountNat]
  | succ b ih =>
    rw [← Nat.add_assoc]
    change specPopcountNat n (a + b) + (n / 2 ^ (a + b)) % 2 =
      specPopcountNat n a + (specPopcountNat (n / 2 ^ a) b + ((n / 2 ^ a) / 2 ^ b) % 2)
    rw [ih, Nat.div_div_eq_div_mul, ← Nat.pow_add]
    omega

private theorem specPopcountNat_mod_pow (n k : Nat) :
    specPopcountNat (n % 2 ^ k) k = specPopcountNat n k := by
  suffices h : ∀ j, j ≤ k → specPopcountNat (n % 2 ^ k) j = specPopcountNat n j from h k (Nat.le_refl k)
  intro j
  induction j with
  | zero => intro _; rfl
  | succ j ih =>
    intro hjk
    unfold specPopcountNat
    rw [ih (by omega)]
    congr 1
    have hpow : 2 ^ k = (2 * 2 ^ (k - (j + 1))) * 2 ^ j := by
      have : 2 * 2 ^ (k - (j + 1)) = 2 ^ (k - j) := by
        rw [Nat.mul_comm, ← Nat.pow_succ]; congr 1; omega
      rw [this, ← Nat.pow_add]; congr 1; omega
    have hdiv : (n % 2 ^ k) / 2 ^ j = (n / 2 ^ j) % (2 * 2 ^ (k - (j + 1))) := by
      rw [hpow, Nat.mod_mul_left_div_self]
    rw [hdiv]
    have hdvd : 2 ∣ 2 * 2 ^ (k - (j + 1)) := Nat.dvd_mul_right 2 _
    exact Nat.mod_mod_of_dvd (n / 2 ^ j) hdvd

private theorem u64_add_ok_dict {a b : UInt64} (h : a.toNat + b.toNat < 18446744073709551616) :
    raven_add_u64 a b = .ok (a + b) := by
  unfold raven_add_u64; simp [h]

private theorem u64_add_toNat_dict {a b : UInt64} (h : a.toNat + b.toNat < 18446744073709551616) :
    (a + b).toNat = a.toNat + b.toNat := by
  rw [UInt64.toNat_add]; exact Nat.mod_eq_of_lt h

private def laneVal (B : Nat) (f : Nat → Nat) : Nat → Nat
  | 0 => 0
  | k + 1 => laneVal B f k + f k * B ^ k

private theorem laneVal_lt (B : Nat) (f : Nat → Nat) (k : Nat)
    (_hB : 0 < B) (hf : ∀ i < k, f i < B) :
    laneVal B f k < B ^ k := by
  induction k with
  | zero => simp [laneVal]
  | succ k ih =>
    unfold laneVal
    have h1 := ih (fun i hi => hf i (by omega))
    have h2 := hf k (by omega)
    have h3 : (f k + 1) * B ^ k ≤ B * B ^ k := Nat.mul_le_mul_right (B ^ k) h2
    rw [Nat.add_mul, Nat.one_mul] at h3
    rw [Nat.pow_succ, Nat.mul_comm (B ^ k) B]
    omega

private theorem laneVal_add (B : Nat) (f g : Nat → Nat) (k : Nat) :
    laneVal B f k + laneVal B g k = laneVal B (fun i => f i + g i) k := by
  induction k with
  | zero => rfl
  | succ k ih =>
    unfold laneVal
    rw [Nat.add_mul]
    omega

private theorem laneVal_eq_of_digits (n B k : Nat) (hB : 1 < B) (hn : n < B ^ k) :
    n = laneVal B (fun i => (n / B ^ i) % B) k := by
  induction k generalizing n with
  | zero =>
    simp only [laneVal, Nat.pow_zero] at hn ⊢
    omega
  | succ k ih =>
    unfold laneVal
    have hq_lt : n / B ^ k < B := by
      have : n < B ^ k * B := by rw [← Nat.pow_succ]; exact hn
      exact Nat.div_lt_of_lt_mul this
    have hmod_lt : n % B ^ k < B ^ k := Nat.mod_lt n (Nat.pow_pos (by omega))
    have hsub := ih (n % B ^ k) hmod_lt
    have hsame : laneVal B (fun i => ((n % B ^ k) / B ^ i) % B) k =
        laneVal B (fun i => (n / B ^ i) % B) k := by
      suffices ∀ j ≤ k, laneVal B (fun i => ((n % B ^ k) / B ^ i) % B) j =
          laneVal B (fun i => (n / B ^ i) % B) j from this k (Nat.le_refl k)
      intro j
      induction j with
      | zero => intro _; rfl
      | succ j ihj =>
        intro hjk
        unfold laneVal
        rw [ihj (by omega)]
        congr 2
        have hpow : B ^ k = (B * B ^ (k - (j + 1))) * B ^ j := by
          have : B * B ^ (k - (j + 1)) = B ^ (k - j) := by
            rw [Nat.mul_comm, ← Nat.pow_succ]; congr 1; omega
          rw [this, ← Nat.pow_add]; congr 1; omega
        rw [hpow, Nat.mod_mul_left_div_self]
        exact Nat.mod_mod_of_dvd (n / B ^ j) (Nat.dvd_mul_right B _)
    rw [hsame] at hsub
    rw [← hsub, Nat.mod_eq_of_lt hq_lt]
    have hdm := Nat.div_add_mod n (B ^ k)
    rw [Nat.mul_comm] at hdm
    omega

private theorem laneVal_get (B : Nat) (f : Nat → Nat) (k idx : Nat)
    (hB : 0 < B) (hf : ∀ i < k, f i < B) (hidx : idx < k) :
    (laneVal B f k / B ^ idx) % B = f idx := by
  induction k with
  | zero => omega
  | succ k ih =>
    unfold laneVal
    by_cases h : idx = k
    · subst h
      have hlt := laneVal_lt B f idx hB (fun i hi => hf i (by omega))
      have hdiv : (laneVal B f idx + f idx * B ^ idx) / B ^ idx = f idx := by
        rw [Nat.add_mul_div_right _ _ (Nat.pow_pos hB), Nat.div_eq_of_lt hlt, Nat.zero_add]
      rw [hdiv, Nat.mod_eq_of_lt (hf idx (by omega))]
    · have hlt : idx < k := by omega
      have hpow : B ^ k = B ^ idx * (B * B ^ (k - (idx + 1))) := by
        have : B * B ^ (k - (idx + 1)) = B ^ (k - idx) := by
          rw [Nat.mul_comm, ← Nat.pow_succ]; congr 1; omega
        rw [this, ← Nat.pow_add]; congr 1; omega
      have hmul : f k * B ^ k = (f k * (B * B ^ (k - (idx + 1)))) * B ^ idx := by
        rw [hpow]; ac_rfl
      rw [hmul, Nat.add_mul_div_right _ _ (Nat.pow_pos hB)]
      have hmul2 : f k * (B * B ^ (k - (idx + 1))) = B * (f k * B ^ (k - (idx + 1))) := by ac_rfl
      rw [hmul2, Nat.add_mul_mod_self_left]
      exact ih (fun i hi => hf i (by omega)) hlt

private theorem laneVal_and_mask (w k : Nat) (f : Nat → Nat) (M : Nat)
    (hw : 0 < w)
    (hM_lanes : M = laneVal (2 ^ (2 * w)) (fun _ => 2 ^ w - 1) k)
    (hf : ∀ i < k, f i < 2 ^ (2 * w)) :
    laneVal (2 ^ (2 * w)) f k &&& M = laneVal (2 ^ (2 * w)) (fun i => f i % 2 ^ w) k := by
  rw [hM_lanes]
  apply Nat.eq_of_testBit_eq
  intro b
  rw [Nat.testBit_and]
  have hB : 0 < 2 ^ (2 * w) := Nat.pow_pos (by decide)
  by_cases hb : b < k * (2 * w)
  · let q := b / (2 * w)
    let r := b % (2 * w)
    have hq : q < k := Nat.div_lt_of_lt_mul (by rw [Nat.mul_comm]; exact hb)
    have hr : r < 2 * w := Nat.mod_lt b (by omega)
    have hbr : b = q * (2 * w) + r := by
      have := Nat.div_add_mod b (2 * w); dsimp only [q, r]; rw [Nat.mul_comm] at this; omega
    have htb : ∀ (g : Nat → Nat), (∀ i < k, g i < 2 ^ (2 * w)) →
        (laneVal (2 ^ (2 * w)) g k).testBit b = (g q).testBit r := by
      intro g hg
      have hget := laneVal_get (2 ^ (2 * w)) g k q hB hg hq
      have hpow_q : (2 ^ (2 * w)) ^ q = 2 ^ (q * (2 * w)) := by rw [← Nat.pow_mul, Nat.mul_comm]
      rw [hpow_q] at hget
      rw [Nat.testBit, Nat.testBit, Nat.shiftRight_eq_div_pow, Nat.shiftRight_eq_div_pow,
          hbr, Nat.pow_add, ← Nat.div_div_eq_div_mul]
      have hmod_div : (((laneVal (2 ^ (2 * w)) g k / 2 ^ (q * (2 * w))) % 2 ^ (2 * w)) / 2 ^ r) % 2 =
          ((laneVal (2 ^ (2 * w)) g k / 2 ^ (q * (2 * w))) / 2 ^ r) % 2 := by
        have hp : 2 ^ (2 * w) = (2 * 2 ^ (2 * w - (r + 1))) * 2 ^ r := by
          have : 2 * 2 ^ (2 * w - (r + 1)) = 2 ^ (2 * w - r) := by
            rw [Nat.mul_comm, ← Nat.pow_succ]; congr 1; omega
          rw [this, ← Nat.pow_add]; congr 1; omega
        rw [hp, Nat.mod_mul_left_div_self]
        exact Nat.mod_mod_of_dvd _ (Nat.dvd_mul_right 2 _)
      rw [hget] at hmod_div
      have h1 : (g q / 2 ^ r) % 2 = (laneVal (2 ^ (2 * w)) g k / 2 ^ (q * (2 * w)) / 2 ^ r) % 2 := hmod_div
      simp [h1]
    rw [htb f hf, htb (fun _ => 2 ^ w - 1) (fun _ _ => by have : 2 ^ w ≤ 2 ^ (2 * w) := Nat.pow_le_pow_right (by decide) (by omega); have : 0 < 2 ^ w := Nat.pow_pos (by decide); omega),
        htb (fun i => f i % 2 ^ w) (fun i hi => by have : f i % 2 ^ w < 2 ^ w := Nat.mod_lt _ (Nat.pow_pos (by decide)); have : 2 ^ w ≤ 2 ^ (2 * w) := Nat.pow_le_pow_right (by decide) (by omega); omega)]
    rw [← Nat.testBit_and, Nat.and_two_pow_sub_one_eq_mod]
  · have hlt1 : laneVal (2 ^ (2 * w)) f k < 2 ^ b := by
      have h1 := laneVal_lt (2 ^ (2 * w)) f k hB hf
      have hpow_k : (2 ^ (2 * w)) ^ k = 2 ^ (k * (2 * w)) := by rw [← Nat.pow_mul, Nat.mul_comm]
      rw [hpow_k] at h1
      exact Nat.lt_of_lt_of_le h1 (Nat.pow_le_pow_right (by decide) (by omega))
    have hlt2 : laneVal (2 ^ (2 * w)) (fun i => f i % 2 ^ w) k < 2 ^ b := by
      have h1 := laneVal_lt (2 ^ (2 * w)) (fun i => f i % 2 ^ w) k hB
        (fun i hi => by have : f i % 2 ^ w < 2 ^ w := Nat.mod_lt _ (Nat.pow_pos (by decide)); have : 2 ^ w ≤ 2 ^ (2 * w) := Nat.pow_le_pow_right (by decide) (by omega); omega)
      have hpow_k : (2 ^ (2 * w)) ^ k = 2 ^ (k * (2 * w)) := by rw [← Nat.pow_mul, Nat.mul_comm]
      rw [hpow_k] at h1
      exact Nat.lt_of_lt_of_le h1 (Nat.pow_le_pow_right (by decide) (by omega))
    rw [Nat.testBit_lt_two_pow hlt1, Nat.testBit_lt_two_pow hlt2]
    simp

private theorem laneVal_shr (w k : Nat) (f : Nat → Nat)
    (hw : 0 < w) (hf : ∀ i < k, f i < 2 ^ (2 * w)) :
    laneVal (2 ^ (2 * w)) f k / 2 ^ w =
      laneVal (2 ^ (2 * w)) (fun i =>
        f i / 2 ^ w + (if i + 1 < k then (f (i + 1) % 2 ^ w) * 2 ^ w else 0)) k := by
  have hB : 0 < 2 ^ (2 * w) := Nat.pow_pos (by decide)
  have h2w : 0 < 2 ^ w := Nat.pow_pos (by decide)
  have hlt : laneVal (2 ^ (2 * w)) f k / 2 ^ w < (2 ^ (2 * w)) ^ k := by
    have h1 := laneVal_lt (2 ^ (2 * w)) f k hB hf
    exact Nat.lt_of_le_of_lt (Nat.div_le_self _ _) h1
  rw [laneVal_eq_of_digits (laneVal (2 ^ (2 * w)) f k / 2 ^ w) (2 ^ (2 * w)) k (by have : 2 ≤ 2 ^ (2 * w) := Nat.le_trans (by decide : 2 ≤ 2 ^ 1) (Nat.pow_le_pow_right (by decide) (by omega)); omega) hlt]
  suffices ∀ j ≤ k,
      laneVal (2 ^ (2 * w)) (fun i => (laneVal (2 ^ (2 * w)) f k / 2 ^ w / (2 ^ (2 * w)) ^ i) % 2 ^ (2 * w)) j =
      laneVal (2 ^ (2 * w)) (fun i => f i / 2 ^ w + if i + 1 < k then (f (i + 1) % 2 ^ w) * 2 ^ w else 0) j from
    this k (Nat.le_refl k)
  intro j
  induction j with
  | zero => intro _; rfl
  | succ j ih =>
    intro hjk
    unfold laneVal
    rw [ih (by omega)]
    congr 2
    have hj : j < k := by omega
    have hget_j := laneVal_get (2 ^ (2 * w)) f k j hB hf hj
    have hdiv_swap : laneVal (2 ^ (2 * w)) f k / 2 ^ w / (2 ^ (2 * w)) ^ j =
        (laneVal (2 ^ (2 * w)) f k / (2 ^ (2 * w)) ^ j) / 2 ^ w := by
      rw [Nat.div_div_eq_div_mul, Nat.div_div_eq_div_mul, Nat.mul_comm (2 ^ w)]
    rw [hdiv_swap]
    let Q := laneVal (2 ^ (2 * w)) f k / (2 ^ (2 * w)) ^ j
    have hQ_mod : Q % 2 ^ (2 * w) = f j := hget_j
    have h2w_sq : 2 ^ (2 * w) = 2 ^ w * 2 ^ w := by rw [← Nat.pow_add]; congr 1; omega
    have hQ_decomp : Q = f j + (Q / 2 ^ (2 * w)) * 2 ^ (2 * w) := by
      have hdm := Nat.div_add_mod Q (2 ^ (2 * w))
      rw [hQ_mod, Nat.mul_comm] at hdm; omega
    have hdiv_Q : Q / 2 ^ w = f j / 2 ^ w + (Q / 2 ^ (2 * w)) * 2 ^ w := by
      conv => lhs; rw [hQ_decomp, h2w_sq]
      have hmul : (Q / (2 ^ w * 2 ^ w)) * (2 ^ w * 2 ^ w) = ((Q / (2 ^ w * 2 ^ w)) * 2 ^ w) * 2 ^ w := by ac_rfl
      rw [hmul, Nat.add_mul_div_right _ _ h2w, ← h2w_sq]
    rw [hdiv_Q]
    have hfj_div : f j / 2 ^ w < 2 ^ w := by
      have h1 := hf j hj; rw [h2w_sq] at h1; exact Nat.div_lt_of_lt_mul h1
    by_cases hj1 : j + 1 < k
    · simp only [hj1, ↓reduceIte]
      have hget_j1 := laneVal_get (2 ^ (2 * w)) f k (j + 1) hB hf hj1
      have hQ_next : (Q / 2 ^ (2 * w)) % 2 ^ (2 * w) = f (j + 1) := by
        dsimp only [Q]; rw [Nat.div_div_eq_div_mul, ← Nat.pow_succ]; exact hget_j1
      have hQ_next_mod : (Q / 2 ^ (2 * w)) % 2 ^ w = f (j + 1) % 2 ^ w := by
        rw [← hQ_next, h2w_sq]
        exact (Nat.mod_mod_of_dvd (Q / (2 ^ w * 2 ^ w)) (Nat.dvd_mul_right (2 ^ w) (2 ^ w))).symm
      have hpart : (Q / 2 ^ (2 * w)) = (f (j + 1) % 2 ^ w) + ((Q / 2 ^ (2 * w)) / 2 ^ w) * 2 ^ w := by
        have hdm := Nat.div_add_mod (Q / 2 ^ (2 * w)) (2 ^ w)
        rw [hQ_next_mod, Nat.mul_comm] at hdm; omega
      conv => lhs; rw [hpart, Nat.add_mul, ← Nat.add_assoc, Nat.mul_assoc, ← h2w_sq, Nat.mul_comm _ (2 ^ (2 * w)), Nat.add_mul_mod_self_left]
      have hfit : f j / 2 ^ w + (f (j + 1) % 2 ^ w) * 2 ^ w < 2 ^ (2 * w) := by
        have h1 : f (j + 1) % 2 ^ w < 2 ^ w := Nat.mod_lt _ h2w
        have h2 : (f (j + 1) % 2 ^ w + 1) * 2 ^ w ≤ 2 ^ w * 2 ^ w := Nat.mul_le_mul_right (2 ^ w) h1
        rw [Nat.add_mul, Nat.one_mul, ← h2w_sq] at h2; omega
      exact Nat.mod_eq_of_lt hfit
    · simp only [hj1, ↓reduceIte, Nat.add_zero]
      have hQ_zero : Q / 2 ^ (2 * w) = 0 := by
        dsimp only [Q]
        rw [Nat.div_div_eq_div_mul, ← Nat.pow_succ]
        have hlt_k := laneVal_lt (2 ^ (2 * w)) f k hB hf
        have hle_p : (2 ^ (2 * w)) ^ k ≤ (2 ^ (2 * w)) ^ (j + 1) := Nat.pow_le_pow_right hB (by omega)
        exact Nat.div_eq_of_lt (Nat.lt_of_lt_of_le hlt_k hle_p)
      rw [hQ_zero, Nat.zero_mul, Nat.add_zero]
      have hlt_b : f j / 2 ^ w < 2 ^ (2 * w) := by
        have : 2 ^ w ≤ 2 ^ (2 * w) := Nat.pow_le_pow_right (by decide) (by omega); omega
      exact Nat.mod_eq_of_lt hlt_b

private theorem laneVal_fold_pair (w k : Nat) (f : Nat → Nat) (M : Nat)
    (hw : 0 < w)
    (hM : M = laneVal (2 ^ (2 * w)) (fun _ => 2 ^ w - 1) k)
    (hf : ∀ i < k, f i < 2 ^ (2 * w)) :
    (laneVal (2 ^ (2 * w)) f k &&& M) + ((laneVal (2 ^ (2 * w)) f k / 2 ^ w) &&& M) =
      laneVal (2 ^ (2 * w)) (fun i => f i % 2 ^ w + f i / 2 ^ w) k := by
  rw [laneVal_and_mask w k f M hw hM hf]
  rw [laneVal_shr w k f hw hf]
  have h2w : 0 < 2 ^ w := Nat.pow_pos (by decide)
  have h2w_sq : 2 ^ (2 * w) = 2 ^ w * 2 ^ w := by rw [← Nat.pow_add]; congr 1; omega
  have hf' : ∀ i < k, f i / 2 ^ w + (if i + 1 < k then (f (i + 1) % 2 ^ w) * 2 ^ w else 0) < 2 ^ (2 * w) := by
    intro i hi
    have hdiv : f i / 2 ^ w < 2 ^ w := by
      have h1 := hf i hi; rw [h2w_sq] at h1; exact Nat.div_lt_of_lt_mul h1
    by_cases h1 : i + 1 < k
    · simp only [h1, ↓reduceIte]
      have hm : f (i + 1) % 2 ^ w < 2 ^ w := Nat.mod_lt _ h2w
      have h2 : (f (i + 1) % 2 ^ w + 1) * 2 ^ w ≤ 2 ^ w * 2 ^ w := Nat.mul_le_mul_right (2 ^ w) hm
      rw [Nat.add_mul, Nat.one_mul, ← h2w_sq] at h2; omega
    · simp only [h1, ↓reduceIte]
      have : 2 ^ w ≤ 2 ^ (2 * w) := Nat.pow_le_pow_right (by decide) (by omega); omega
  rw [laneVal_and_mask w k _ M hw hM hf']
  rw [laneVal_add]
  suffices ∀ j ≤ k,
      laneVal (2 ^ (2 * w)) (fun i => f i % 2 ^ w + (f i / 2 ^ w + if i + 1 < k then (f (i + 1) % 2 ^ w) * 2 ^ w else 0) % 2 ^ w) j =
      laneVal (2 ^ (2 * w)) (fun i => f i % 2 ^ w + f i / 2 ^ w) j from this k (Nat.le_refl k)
  intro j
  induction j with
  | zero => intro _; rfl
  | succ j ih =>
    intro hjk
    unfold laneVal
    rw [ih (by omega)]
    congr 2
    have hdiv : f j / 2 ^ w < 2 ^ w := by
      have h1 := hf j (by omega); rw [h2w_sq] at h1; exact Nat.div_lt_of_lt_mul h1
    by_cases h1 : j + 1 < k
    · simp only [h1, ↓reduceIte]
      rw [Nat.mul_comm, Nat.add_mul_mod_self_left, Nat.mod_eq_of_lt hdiv]
    · simp only [h1, ↓reduceIte]
      rw [Nat.add_zero, Nat.mod_eq_of_lt hdiv]

private theorem laneVal_popcount_base (n k : Nat) (hn : n < 2 ^ (2 * k)) :
    n = laneVal 4 (fun i => (n / 4 ^ i) % 4) k := by
  have h4 : 4 ^ k = 2 ^ (2 * k) := by rw [Nat.pow_mul]
  exact laneVal_eq_of_digits n 4 k (by decide) (by rw [h4]; exact hn)

private theorem laneVal_repack (B : Nat) (f : Nat → Nat) (k : Nat) :
    laneVal B f (2 * k) = laneVal (B * B) (fun i => f (2 * i) + f (2 * i + 1) * B) k := by
  induction k with
  | zero => rfl
  | succ k ih =>
    rw [show 2 * (k + 1) = 2 * k + 1 + 1 by omega]
    change (laneVal B f (2 * k) + f (2 * k) * B ^ (2 * k)) + f (2 * k + 1) * B ^ (2 * k + 1) =
      laneVal (B * B) (fun i => f (2 * i) + f (2 * i + 1) * B) k +
        (f (2 * k) + f (2 * k + 1) * B) * (B * B) ^ k
    rw [ih]
    have hpow : (B * B) ^ k = B ^ (2 * k) := by
      rw [Nat.mul_pow, ← Nat.pow_add, show k + k = 2 * k by omega]
    have hpow1 : B ^ (2 * k + 1) = B * B ^ (2 * k) := by rw [Nat.pow_succ, Nat.mul_comm]
    rw [hpow, hpow1, Nat.add_mul]
    have hmul : f (2 * k + 1) * B * B ^ (2 * k) = f (2 * k + 1) * (B * B ^ (2 * k)) := by ac_rfl
    rw [hmul]
    omega

private theorem byte_lane_add_shift (f : Nat → Nat) (m s : Nat)
    (_hs : 0 < s) (_hsm : s < m)
    (hf : ∀ i < m, f i < 256)
    (_hsum : ∀ i < m, f i + (if i + s < m then f (i + s) else 0) < 256) :
    laneVal 256 f m + laneVal 256 f m / 256 ^ s =
      laneVal 256 (fun i => f i + if i + s < m then f (i + s) else 0) m := by
  have hdiv : laneVal 256 f m / 256 ^ s = laneVal 256 (fun i => if i + s < m then f (i + s) else 0) m := by
    have hlt : laneVal 256 f m / 256 ^ s < 256 ^ m :=
      Nat.lt_of_le_of_lt (Nat.div_le_self _ _) (laneVal_lt 256 f m (by decide) hf)
    rw [laneVal_eq_of_digits (laneVal 256 f m / 256 ^ s) 256 m (by decide) hlt]
    suffices ∀ j ≤ m,
        laneVal 256 (fun i => (laneVal 256 f m / 256 ^ s / 256 ^ i) % 256) j =
        laneVal 256 (fun i => if i + s < m then f (i + s) else 0) j from this m (Nat.le_refl m)
    intro j
    induction j with
    | zero => intro _; rfl
    | succ j ih =>
      intro hjm
      unfold laneVal
      rw [ih (by omega)]
      congr 2
      rw [Nat.div_div_eq_div_mul, ← Nat.pow_add, Nat.add_comm s j]
      by_cases hjs : j + s < m
      · simp only [hjs, ↓reduceIte]
        exact laneVal_get 256 f m (j + s) (by decide) hf hjs
      · simp only [hjs, ↓reduceIte]
        have hlt_m := laneVal_lt 256 f m (by decide) hf
        have hle_p : 256 ^ m ≤ 256 ^ (j + s) := Nat.pow_le_pow_right (by decide) (by omega)
        rw [Nat.div_eq_of_lt (Nat.lt_of_lt_of_le hlt_m hle_p)]
  rw [hdiv, laneVal_add]

/-- Exact functional specification of `popcount64`: equals the count of set bits in `x`. -/
theorem popcount64_spec (x : UInt64) :
    popcount64 x = .ok (UInt32.ofNat (specPopcountNat x.toNat 64)) := by
  have hx_lt : x.toNat < 2 ^ 64 := x.toBitVec.isLt
  have hM1 : (6148914691236517205 : UInt64).toNat = laneVal (2 ^ (2 * 1)) (fun _ => 2 ^ 1 - 1) 32 := by decide
  have hM2 : (3689348814741910323 : UInt64).toNat = laneVal (2 ^ (2 * 2)) (fun _ => 2 ^ 2 - 1) 16 := by decide
  have hM4 : (1085102592571150095 : UInt64).toNat = laneVal (2 ^ (2 * 4)) (fun _ => 2 ^ 4 - 1) 8 := by decide
  -- Stage 1: 32 x 2-bit lanes
  let f0 : Nat → Nat := fun i => (x.toNat / 4 ^ i) % 4
  have hx_eq : x.toNat = laneVal 4 f0 32 := laneVal_popcount_base x.toNat 32 hx_lt
  have hf0 : ∀ i < 32, f0 i < 4 := fun i _ => Nat.mod_lt _ (by decide)
  let f1 : Nat → Nat := fun i => specPopcountNat (x.toNat / 2 ^ (2 * i)) 2
  have hf1_eq : ∀ i, f0 i % 2 + f0 i / 2 = f1 i := by
    intro i
    dsimp only [f0, f1, specPopcountNat]
    have h4i : 4 ^ i = 2 ^ (2 * i) := by rw [Nat.pow_mul]
    rw [h4i]
    have hdiv : (x.toNat / 2 ^ (2 * i) % 4) / 2 = (x.toNat / 2 ^ (2 * i) / 2) % 2 := by
      have : (4 : Nat) = 2 * 2 := rfl
      rw [this, Nat.mod_mul_left_div_self]
    have hmod : (x.toNat / 2 ^ (2 * i) % 4) % 2 = (x.toNat / 2 ^ (2 * i)) % 2 :=
      Nat.mod_mod_of_dvd _ (by decide : 2 ∣ 4)
    simp [hdiv, hmod]
  have hv1_nat :
      (x &&& (6148914691236517205 : UInt64)).toNat +
        ((raven_shr_raw_u64 x 1) &&& (6148914691236517205 : UInt64)).toNat =
      laneVal 4 f1 32 := by
    unfold raven_shr_raw_u64
    have hshr1 : (raven_ofint_u64 ((x.toNat : Int) / 2 ^ (1 : Int).toNat)).toNat = x.toNat / 2 := by
      change (raven_ofint_u64 ((x.toNat / 2 : Nat) : Int)).toNat = _
      rw [ofint_u64_nat, Nat.mod_eq_of_lt (by omega), u64_ofNat_toNat (by omega)]
    rw [UInt64.toNat_and, UInt64.toNat_and, hshr1, hx_eq]
    have hfold := laneVal_fold_pair 1 32 f0 (6148914691236517205 : UInt64).toNat (by decide) hM1 hf0
    have h1 : laneVal 4 (fun i => f0 i % 2 + f0 i / 2) 32 = laneVal 4 f1 32 := by
      suffices ∀ j, laneVal 4 (fun i => f0 i % 2 + f0 i / 2) j = laneVal 4 f1 j from this 32
      intro j; induction j with
      | zero => rfl
      | succ j ih => unfold laneVal; rw [ih, hf1_eq]
    rw [hfold, h1]
  have hf1_le : ∀ i < 32, f1 i ≤ 2 := fun i _ => specPopcountNat_le _ 2
  have hv1_lt : laneVal 4 f1 32 < 2 ^ 64 := by
    have h1 := laneVal_lt 4 f1 32 (by decide) (fun i hi => by have := hf1_le i hi; omega)
    exact h1
  -- Stage 2: repack into 16 x 4-bit lanes
  let g1 : Nat → Nat := fun i => f1 (2 * i) + f1 (2 * i + 1) * 4
  have hv1_repack : laneVal 4 f1 32 = laneVal 16 g1 16 := laneVal_repack 4 f1 16
  have hg1 : ∀ i < 16, g1 i < 16 := by
    intro i hi; dsimp only [g1]; have := hf1_le (2 * i) (by omega); have := hf1_le (2 * i + 1) (by omega); omega
  let f2 : Nat → Nat := fun i => specPopcountNat (x.toNat / 2 ^ (4 * i)) 4
  have hf2_eq : ∀ i < 16, g1 i % 4 + g1 i / 4 = f2 i := by
    intro i hi
    dsimp only [g1, f2]
    have h1 : f1 (2 * i) < 4 := by have := hf1_le (2 * i) (by omega); omega
    have hmod : (f1 (2 * i) + f1 (2 * i + 1) * 4) % 4 = f1 (2 * i) := by
      rw [Nat.mul_comm (f1 (2 * i + 1)) 4, Nat.add_mul_mod_self_left, Nat.mod_eq_of_lt h1]
    have hdiv : (f1 (2 * i) + f1 (2 * i + 1) * 4) / 4 = f1 (2 * i + 1) := by
      rw [Nat.add_mul_div_right _ _ (by decide), Nat.div_eq_of_lt h1, Nat.zero_add]
    rw [hmod, hdiv]
    have hsp := specPopcountNat_split (x.toNat / 2 ^ (4 * i)) 2 2
    rw [Nat.div_div_eq_div_mul, ← Nat.pow_add] at hsp
    have heq1 : 2 * (2 * i) = 4 * i := by omega
    have heq2 : 2 * (2 * i + 1) = 4 * i + 2 := by omega
    dsimp only [f1]; rw [heq1, heq2, ← hsp]
  have hf2_le : ∀ i < 16, f2 i ≤ 4 := fun i _ => specPopcountNat_le _ 4
  have hv2_lt : laneVal 16 f2 16 < 2 ^ 64 := by
    have h1 := laneVal_lt 16 f2 16 (by decide) (fun i hi => by have := hf2_le i hi; omega)
    exact h1
  -- Stage 3: repack into 8 x 8-bit lanes
  let g2 : Nat → Nat := fun i => f2 (2 * i) + f2 (2 * i + 1) * 16
  have hv2_repack : laneVal 16 f2 16 = laneVal 256 g2 8 := laneVal_repack 16 f2 8
  have hg2 : ∀ i < 8, g2 i < 256 := by
    intro i hi; dsimp only [g2]; have := hf2_le (2 * i) (by omega); have := hf2_le (2 * i + 1) (by omega); omega
  let f3 : Nat → Nat := fun i => specPopcountNat (x.toNat / 2 ^ (8 * i)) 8
  have hf3_le : ∀ i < 8, f3 i ≤ 8 := fun i _ => specPopcountNat_le _ 8
  have hv3_nat :
      (laneVal 256 g2 8 + laneVal 256 g2 8 / 16) &&& (1085102592571150095 : UInt64).toNat =
      laneVal 256 f3 8 := by
    have hshr4 := laneVal_shr 4 8 g2 (by decide) hg2
    rw [hshr4, laneVal_add]
    have hsum_lt : ∀ i < 8, g2 i + (g2 i / 16 + if i + 1 < 8 then g2 (i + 1) % 16 * 16 else 0) < 256 := by
      intro i hi
      dsimp only [g2]
      have ha := hf2_le (2 * i) (by omega)
      have hb := hf2_le (2 * i + 1) (by omega)
      have hdiv : (f2 (2 * i) + f2 (2 * i + 1) * 16) / 16 = f2 (2 * i + 1) := by
        rw [Nat.add_mul_div_right _ _ (by decide), Nat.div_eq_of_lt (by omega), Nat.zero_add]
      rw [hdiv]
      by_cases h1 : i + 1 < 8
      · simp only [h1, ↓reduceIte]
        have hc := hf2_le (2 * (i + 1)) (by omega)
        have hm : (f2 (2 * (i + 1)) + f2 (2 * (i + 1) + 1) * 16) % 16 = f2 (2 * (i + 1)) := by
          rw [Nat.mul_comm (f2 (2 * (i + 1) + 1)) 16, Nat.add_mul_mod_self_left, Nat.mod_eq_of_lt (by omega)]
        rw [hm]; omega
      · simp only [h1, ↓reduceIte]; omega
    rw [laneVal_and_mask 4 8 _ (1085102592571150095 : UInt64).toNat (by decide) hM4 hsum_lt]
    suffices ∀ j ≤ 8,
        laneVal 256 (fun i => (g2 i + (g2 i / 16 + if i + 1 < 8 then g2 (i + 1) % 16 * 16 else 0)) % 16) j =
        laneVal 256 f3 j from this 8 (Nat.le_refl 8)
    intro j
    induction j with
    | zero => intro _; rfl
    | succ j ih =>
      intro hj8
      unfold laneVal
      rw [ih (by omega)]
      congr 2
      have ha := hf2_le (2 * j) (by omega)
      have hb := hf2_le (2 * j + 1) (by omega)
      have hdiv : g2 j / 16 = f2 (2 * j + 1) := by
        dsimp only [g2]
        rw [Nat.add_mul_div_right _ _ (by decide), Nat.div_eq_of_lt (by omega), Nat.zero_add]
      have hsp := specPopcountNat_split (x.toNat / 2 ^ (8 * j)) 4 4
      rw [Nat.div_div_eq_div_mul, ← Nat.pow_add] at hsp
      have heq1 : 4 * (2 * j) = 8 * j := by omega
      have heq2 : 4 * (2 * j + 1) = 8 * j + 4 := by omega
      have hf3j : f3 j = f2 (2 * j) + f2 (2 * j + 1) := by
        dsimp only [f3, f2]; rw [heq1, heq2, ← hsp]
      rw [hdiv, hf3j]
      dsimp only [g2]
      by_cases h1 : j + 1 < 8
      · simp only [h1, ↓reduceIte]
        have hmod : (f2 (2 * j) + f2 (2 * j + 1) * 16 + (f2 (2 * j + 1) + g2 (j + 1) % 16 * 16)) % 16 =
            (f2 (2 * j) + f2 (2 * j + 1) + 16 * (f2 (2 * j + 1) + g2 (j + 1) % 16)) % 16 := by
          congr 1; omega
        rw [hmod, Nat.add_mul_mod_self_left, Nat.mod_eq_of_lt (by omega)]
      · simp only [h1, ↓reduceIte]
        have hmod : (f2 (2 * j) + f2 (2 * j + 1) * 16 + (f2 (2 * j + 1) + 0)) % 16 =
            (f2 (2 * j) + f2 (2 * j + 1) + 16 * f2 (2 * j + 1)) % 16 := by
          congr 1; omega
        rw [hmod, Nat.add_mul_mod_self_left, Nat.mod_eq_of_lt (by omega)]
  -- Stage 4, 5, 6: byte-lane shift-adds (8, 16, 32)
  let f4 : Nat → Nat := fun i => f3 i + if i + 1 < 8 then f3 (i + 1) else 0
  have hf4_le : ∀ i < 8, f4 i ≤ 16 := by
    intro i hi; dsimp only [f4]; by_cases h1 : i + 1 < 8
    · simp only [h1, ↓reduceIte]; have := hf3_le i hi; have := hf3_le (i + 1) h1; omega
    · simp only [h1, ↓reduceIte]; have := hf3_le i hi; omega
  let f5 : Nat → Nat := fun i => f4 i + if i + 2 < 8 then f4 (i + 2) else 0
  have hf5_le : ∀ i < 8, f5 i ≤ 32 := by
    intro i hi; dsimp only [f5]; by_cases h1 : i + 2 < 8
    · simp only [h1, ↓reduceIte]; have := hf4_le i hi; have := hf4_le (i + 2) h1; omega
    · simp only [h1, ↓reduceIte]; have := hf4_le i hi; omega
  let f6 : Nat → Nat := fun i => f5 i + if i + 4 < 8 then f5 (i + 4) else 0
  have hf6_le : ∀ i < 8, f6 i ≤ 64 := by
    intro i hi; dsimp only [f6]; by_cases h1 : i + 4 < 8
    · simp only [h1, ↓reduceIte]; have := hf5_le i hi; have := hf5_le (i + 4) h1; omega
    · simp only [h1, ↓reduceIte]; have := hf5_le i hi; omega
  have hv3_lt : laneVal 256 f3 8 < 2 ^ 64 :=
    laneVal_lt 256 f3 8 (by decide) (fun i hi => by have := hf3_le i hi; omega)
  have hv4_lt : laneVal 256 f4 8 < 2 ^ 64 :=
    laneVal_lt 256 f4 8 (by decide) (fun i hi => by have := hf4_le i hi; omega)
  have hv5_lt : laneVal 256 f5 8 < 2 ^ 64 :=
    laneVal_lt 256 f5 8 (by decide) (fun i hi => by have := hf5_le i hi; omega)
  have hv6_lt : laneVal 256 f6 8 < 2 ^ 64 :=
    laneVal_lt 256 f6 8 (by decide) (fun i hi => by have := hf6_le i hi; omega)
  have hf6_0 : f6 0 = specPopcountNat x.toNat 64 := by
    dsimp only [f6, f5, f4]
    simp only [show 0 + 4 < 8 by decide, show 0 + 2 < 8 by decide, show 0 + 1 < 8 by decide,
      show 0 + 2 + 1 < 8 by decide, show 0 + 4 + 2 < 8 by decide, show 0 + 4 + 1 < 8 by decide,
      show 0 + 4 + 2 + 1 < 8 by decide, ↓reduceIte]
    have hsp1 := specPopcountNat_split x.toNat 8 56
    have hsp2 := specPopcountNat_split (x.toNat / 2 ^ 8) 8 48
    have hsp3 := specPopcountNat_split (x.toNat / 2 ^ 16) 8 40
    have hsp4 := specPopcountNat_split (x.toNat / 2 ^ 24) 8 32
    have hsp5 := specPopcountNat_split (x.toNat / 2 ^ 32) 8 24
    have hsp6 := specPopcountNat_split (x.toNat / 2 ^ 40) 8 16
    have hsp7 := specPopcountNat_split (x.toNat / 2 ^ 48) 8 8
    simp only [Nat.div_div_eq_div_mul, ← Nat.pow_add, Nat.reduceAdd] at hsp1 hsp2 hsp3 hsp4 hsp5 hsp6 hsp7
    dsimp only [f3]
    change (specPopcountNat (x.toNat / 1) 8 + specPopcountNat (x.toNat / 2 ^ 8) 8 +
        (specPopcountNat (x.toNat / 2 ^ 16) 8 + specPopcountNat (x.toNat / 2 ^ 24) 8)) +
      (specPopcountNat (x.toNat / 2 ^ 32) 8 + specPopcountNat (x.toNat / 2 ^ 40) 8 +
        (specPopcountNat (x.toNat / 2 ^ 48) 8 + specPopcountNat (x.toNat / 2 ^ 56) 8)) =
      specPopcountNat x.toNat 64
    rw [Nat.div_one]
    omega
  -- Now evaluate `popcount64 x` step by step.
  unfold popcount64
  have hstep1_ok : (x &&& (6148914691236517205 : UInt64)).toNat +
      ((raven_shr_raw_u64 x 1) &&& (6148914691236517205 : UInt64)).toNat < 18446744073709551616 := by
    rw [hv1_nat]; exact hv1_lt
  rw [u64_add_ok_dict hstep1_ok]
  simp only [bind, Except.bind, pure, Except.pure]
  let v1 := (x &&& (6148914691236517205 : UInt64)) + ((raven_shr_raw_u64 x 1) &&& (6148914691236517205 : UInt64))
  have hv1_toNat : v1.toNat = laneVal 16 g1 16 := by
    dsimp only [v1]; rw [u64_add_toNat_dict hstep1_ok, hv1_nat, hv1_repack]
  have hv2_nat :
      (v1 &&& (3689348814741910323 : UInt64)).toNat +
        ((raven_shr_raw_u64 v1 2) &&& (3689348814741910323 : UInt64)).toNat =
      laneVal 16 f2 16 := by
    unfold raven_shr_raw_u64
    have hshr2 : (raven_ofint_u64 ((v1.toNat : Int) / 2 ^ (2 : Int).toNat)).toNat = v1.toNat / 4 := by
      change (raven_ofint_u64 ((v1.toNat / 4 : Nat) : Int)).toNat = _
      rw [ofint_u64_nat, Nat.mod_eq_of_lt (by omega), u64_ofNat_toNat (by omega)]
    rw [UInt64.toNat_and, UInt64.toNat_and, hshr2, hv1_toNat]
    have hfold := laneVal_fold_pair 2 16 g1 (3689348814741910323 : UInt64).toNat (by decide) hM2 hg1
    have h2 : laneVal 16 (fun i => g1 i % 4 + g1 i / 4) 16 = laneVal 16 f2 16 := by
      suffices ∀ j ≤ 16, laneVal 16 (fun i => g1 i % 4 + g1 i / 4) j = laneVal 16 f2 j from this 16 (Nat.le_refl 16)
      intro j; induction j with
      | zero => intro _; rfl
      | succ j ih => intro hj; unfold laneVal; rw [ih (by omega), hf2_eq j (by omega)]
    rw [hfold, h2]
  have hstep2_ok : (v1 &&& (3689348814741910323 : UInt64)).toNat +
      ((raven_shr_raw_u64 v1 2) &&& (3689348814741910323 : UInt64)).toNat < 18446744073709551616 := by
    rw [hv2_nat]; exact hv2_lt
  change (do
    let t1 ← raven_add_u64 (v1 &&& (3689348814741910323 : UInt64)) ((raven_shr_raw_u64 v1 2) &&& (3689348814741910323 : UInt64))
    let t3 ← (do let x2 ← raven_add_u64 t1 (raven_shr_raw_u64 t1 4); pure (x2 &&& (1085102592571150095 : UInt64)))
    let t4 ← raven_add_u64 t3 (raven_shr_raw_u64 t3 8)
    let t5 ← raven_add_u64 t4 (raven_shr_raw_u64 t4 16)
    let t6 ← raven_add_u64 t5 (raven_shr_raw_u64 t5 32)
    return raven_ofint_u32 ((t6 &&& (127 : UInt64)).toNat : Int)) = _
  rw [u64_add_ok_dict hstep2_ok]
  simp only [bind, Except.bind, pure, Except.pure]
  let v2 := (v1 &&& (3689348814741910323 : UInt64)) + ((raven_shr_raw_u64 v1 2) &&& (3689348814741910323 : UInt64))
  have hv2_toNat : v2.toNat = laneVal 256 g2 8 := by
    dsimp only [v2]; rw [u64_add_toNat_dict hstep2_ok, hv2_nat, hv2_repack]
  have hshr4_v2 : (raven_shr_raw_u64 v2 4).toNat = laneVal 256 g2 8 / 16 := by
    unfold raven_shr_raw_u64
    change (raven_ofint_u64 ((v2.toNat / 16 : Nat) : Int)).toNat = _
    rw [ofint_u64_nat, Nat.mod_eq_of_lt (by omega), u64_ofNat_toNat (by omega), hv2_toNat]
  have hv2_bound : laneVal 256 g2 8 < 5 * 2 ^ 60 := by
    have hlt := laneVal_lt 256 g2 8 (by decide) hg2
    -- Each nibble of v2 is <= 4, so v2 <= 0x4444444444444444 < 5 * 2^60.
    have hle : laneVal 256 g2 8 ≤ laneVal 256 (fun _ => 68) 8 := by
      suffices ∀ j ≤ 8, laneVal 256 g2 j ≤ laneVal 256 (fun _ => 68) j from this 8 (Nat.le_refl 8)
      intro j; induction j with
      | zero => intro _; exact Nat.le_refl 0
      | succ j ih =>
        intro hj; unfold laneVal
        have h1 := ih (by omega)
        have h2 : g2 j ≤ 68 := by
          dsimp only [g2]; have := hf2_le (2 * j) (by omega); have := hf2_le (2 * j + 1) (by omega); omega
        have h3 := Nat.mul_le_mul_right (256 ^ j) h2
        omega
    have h68 : laneVal 256 (fun _ => 68) 8 < 5 * 2 ^ 60 := by decide
    omega
  have hstep3_ok : v2.toNat + (raven_shr_raw_u64 v2 4).toNat < 18446744073709551616 := by
    rw [hv2_toNat, hshr4_v2]; omega
  rw [u64_add_ok_dict hstep3_ok]
  dsimp only
  let v3 := (v2 + raven_shr_raw_u64 v2 4) &&& (1085102592571150095 : UInt64)
  have hv3_toNat : v3.toNat = laneVal 256 f3 8 := by
    dsimp only [v3]
    rw [UInt64.toNat_and, u64_add_toNat_dict hstep3_ok, hv2_toNat, hshr4_v2, hv3_nat]
  have hshr8_v3 : (raven_shr_raw_u64 v3 8).toNat = laneVal 256 f3 8 / 256 ^ 1 := by
    unfold raven_shr_raw_u64
    change (raven_ofint_u64 ((v3.toNat / 256 : Nat) : Int)).toNat = _
    rw [ofint_u64_nat, Nat.mod_eq_of_lt (by omega), u64_ofNat_toNat (by omega), hv3_toNat]
  have hv4_sum : v3.toNat + (raven_shr_raw_u64 v3 8).toNat = laneVal 256 f4 8 := by
    rw [hv3_toNat, hshr8_v3]
    exact byte_lane_add_shift f3 8 1 (by decide) (by decide) (fun i hi => by have := hf3_le i hi; omega)
      (fun i hi => by have := hf4_le i hi; dsimp only [f4] at this; omega)
  have hstep4_ok : v3.toNat + (raven_shr_raw_u64 v3 8).toNat < 18446744073709551616 := by
    rw [hv4_sum]; exact hv4_lt
  rw [u64_add_ok_dict hstep4_ok]
  dsimp only
  let v4 := v3 + raven_shr_raw_u64 v3 8
  have hv4_toNat : v4.toNat = laneVal 256 f4 8 := by
    dsimp only [v4]; rw [u64_add_toNat_dict hstep4_ok, hv4_sum]
  have hshr16_v4 : (raven_shr_raw_u64 v4 16).toNat = laneVal 256 f4 8 / 256 ^ 2 := by
    unfold raven_shr_raw_u64
    change (raven_ofint_u64 ((v4.toNat / 65536 : Nat) : Int)).toNat = _
    rw [ofint_u64_nat, Nat.mod_eq_of_lt (by omega), u64_ofNat_toNat (by omega), hv4_toNat]
  have hv5_sum : v4.toNat + (raven_shr_raw_u64 v4 16).toNat = laneVal 256 f5 8 := by
    rw [hv4_toNat, hshr16_v4]
    exact byte_lane_add_shift f4 8 2 (by decide) (by decide) (fun i hi => by have := hf4_le i hi; omega)
      (fun i hi => by have := hf5_le i hi; dsimp only [f5] at this; omega)
  have hstep5_ok : v4.toNat + (raven_shr_raw_u64 v4 16).toNat < 18446744073709551616 := by
    rw [hv5_sum]; exact hv5_lt
  rw [u64_add_ok_dict hstep5_ok]
  dsimp only
  let v5 := v4 + raven_shr_raw_u64 v4 16
  have hv5_toNat : v5.toNat = laneVal 256 f5 8 := by
    dsimp only [v5]; rw [u64_add_toNat_dict hstep5_ok, hv5_sum]
  have hshr32_v5 : (raven_shr_raw_u64 v5 32).toNat = laneVal 256 f5 8 / 256 ^ 4 := by
    unfold raven_shr_raw_u64
    change (raven_ofint_u64 ((v5.toNat / 4294967296 : Nat) : Int)).toNat = _
    rw [ofint_u64_nat, Nat.mod_eq_of_lt (by omega), u64_ofNat_toNat (by omega), hv5_toNat]
  have hv6_sum : v5.toNat + (raven_shr_raw_u64 v5 32).toNat = laneVal 256 f6 8 := by
    rw [hv5_toNat, hshr32_v5]
    exact byte_lane_add_shift f5 8 4 (by decide) (by decide) (fun i hi => by have := hf5_le i hi; omega)
      (fun i hi => by have := hf6_le i hi; dsimp only [f6] at this; omega)
  have hstep6_ok : v5.toNat + (raven_shr_raw_u64 v5 32).toNat < 18446744073709551616 := by
    rw [hv6_sum]; exact hv6_lt
  rw [u64_add_ok_dict hstep6_ok]
  dsimp only
  let v6 := v5 + raven_shr_raw_u64 v5 32
  have hv6_toNat : v6.toNat = laneVal 256 f6 8 := by
    dsimp only [v6]; rw [u64_add_toNat_dict hstep6_ok, hv6_sum]
  congr 1
  apply u32_eq
  have hget0 := laneVal_get 256 f6 8 0 (by decide) (fun i hi => by have := hf6_le i hi; omega) (by decide)
  simp only [Nat.pow_zero, Nat.div_one] at hget0
  rw [UInt64.toNat_and, hv6_toNat, show (127 : UInt64).toNat = 2 ^ 7 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod,
      show laneVal 256 f6 8 % 2 ^ 7 = (laneVal 256 f6 8 % 256) % 128 from
        (Nat.mod_mod_of_dvd _ (by decide : 128 ∣ 256)).symm,
      hget0, hf6_0,
      Nat.mod_eq_of_lt (by have := specPopcountNat_le x.toNat 64; omega),
      ofint_u32_nat,
      Nat.mod_eq_of_lt (by have := specPopcountNat_le x.toNat 64; omega),
      u32_ofNat_toNat (by have := specPopcountNat_le x.toNat 64; omega)]

/-- Unconditional no-fault theorem for `popcount64`. -/
theorem popcount64_ok (x : UInt64) : popcount64_no_fault x := by
  unfold popcount64_no_fault
  rw [popcount64_spec x]
  rfl

-- ============================================================================
-- 16. edge_cost_compact (v3 compact row-mode + bitmask + chunk-rank connections)
-- ============================================================================

/-- Total number of set bits in `mask[row_w .. row_w + nw)`. -/
def rowWordsPopcount (mask : Array UInt64) (row_w : Nat) : Nat → Nat
  | 0 => 0
  | nw + 1 => rowWordsPopcount mask row_w nw + specPopcountNat (mask.getD (row_w + nw) 0).toNat 64

/-- Number of set bits strictly before column `lid` in row `rid`. -/
def rowPrefixPopcount (mask : Array UInt64) (row_w lid : Nat) : Nat :=
  rowWordsPopcount mask row_w (lid / 64) +
    specPopcountNat (mask.getD (row_w + lid / 64) 0).toNat (lid % 64)

private theorem rowWordsPopcount_le (mask : Array UInt64) (row_w nw : Nat) :
    rowWordsPopcount mask row_w nw ≤ nw * 64 := by
  induction nw with
  | zero => simp [rowWordsPopcount]
  | succ nw ih =>
    unfold rowWordsPopcount
    have h1 := specPopcountNat_le (mask.getD (row_w + nw) 0).toNat 64
    omega

private theorem rowPrefixPopcount_lt_total (mask : Array UInt64) (row_w wpr lid : Nat)
    (hw : lid / 64 < wpr)
    (hbit : ((mask.getD (row_w + lid / 64) 0).toNat / 2 ^ (lid % 64)) % 2 = 1) :
    rowPrefixPopcount mask row_w lid < rowWordsPopcount mask row_w wpr := by
  have hmono : ∀ a b, a ≤ b → rowWordsPopcount mask row_w a ≤ rowWordsPopcount mask row_w b := by
    intro a b hab
    induction b with
    | zero =>
      have ha0 : a = 0 := by omega
      subst ha0; exact Nat.le_refl _
    | succ b ih =>
      by_cases h : a = b + 1
      · subst h; exact Nat.le_refl _
      · have hb1 : rowWordsPopcount mask row_w (b + 1) =
            rowWordsPopcount mask row_w b + specPopcountNat (mask.getD (row_w + b) 0).toNat 64 := rfl
        rw [hb1]; have := ih (by omega); omega
  have hstep := hmono (lid / 64 + 1) wpr (by omega)
  have hstep_eq : rowWordsPopcount mask row_w (lid / 64 + 1) =
      rowWordsPopcount mask row_w (lid / 64) + specPopcountNat (mask.getD (row_w + lid / 64) 0).toNat 64 := rfl
  rw [hstep_eq] at hstep
  unfold rowPrefixPopcount
  have hlt_word : specPopcountNat (mask.getD (row_w + lid / 64) 0).toNat (lid % 64) <
      specPopcountNat (mask.getD (row_w + lid / 64) 0).toNat 64 := by
    have hsp := specPopcountNat_split (mask.getD (row_w + lid / 64) 0).toNat (lid % 64 + 1) (64 - (lid % 64 + 1))
    have h64 : lid % 64 + 1 + (64 - (lid % 64 + 1)) = 64 := by omega
    rw [h64] at hsp
    have hstep1 : specPopcountNat (mask.getD (row_w + lid / 64) 0).toNat (lid % 64 + 1) =
        specPopcountNat (mask.getD (row_w + lid / 64) 0).toNat (lid % 64) +
        ((mask.getD (row_w + lid / 64) 0).toNat / 2 ^ (lid % 64)) % 2 := rfl
    rw [hstep1] at hsp
    omega
  omega

/-- Preconditions for a verified v3 compact connection matrix (checked by `dictfile.open` and `konbu-dict verify`). -/
def VerifiedCompactConns (mask : Array UInt64) (row_bases : Array UInt32)
    (row_modes : Array Int16) (chunk_ranks : Array UInt16) (exc_vals : Array Int16)
    (pos_count wpr cpr : UInt32) : Prop :=
  0 < pos_count.toNat ∧
  pos_count.toNat ≤ MAX_POS_COUNT.toNat ∧
  wpr.toNat = (pos_count.toNat + 63) / 64 ∧
  cpr.toNat = (wpr.toNat + 3) / 4 ∧
  mask.size = pos_count.toNat * wpr.toNat ∧
  row_bases.size = pos_count.toNat + 1 ∧
  row_modes.size = pos_count.toNat ∧
  chunk_ranks.size = pos_count.toNat * cpr.toNat ∧
  exc_vals.size ≤ pos_count.toNat * pos_count.toNat ∧
  (∀ (r : Nat), r < pos_count.toNat →
    (row_bases.getD r 0).toNat + rowWordsPopcount mask (r * wpr.toNat) wpr.toNat ≤ exc_vals.size) ∧
  (∀ (r : Nat), r < pos_count.toNat → ∀ (ch : Nat), ch < cpr.toNat →
    (chunk_ranks.getD (r * cpr.toNat + ch) 0).toNat =
    rowWordsPopcount mask (r * wpr.toNat) (ch * 4))

private theorem edge_cost_compact_loop_eq (mask : Array UInt64) (word_idx row_w : UInt32)
    (hbound : row_w.toNat + word_idx.toNat ≤ mask.size)
    (hmask_sz : mask.size ≤ 2672 * 42)
    (hword_le : word_idx.toNat ≤ 42) :
    ∀ (k : Nat) (wi rank : UInt32),
      k = word_idx.toNat - wi.toNat →
      wi.toNat ≤ word_idx.toNat →
      rank.toNat = rowWordsPopcount mask row_w.toNat wi.toNat →
      edge_cost_compact__loop0 mask word_idx row_w rank wi =
        .ok (none, UInt32.ofNat (rowWordsPopcount mask row_w.toNat word_idx.toNat), word_idx) := by
  intro k
  induction k with
  | zero =>
    intro wi rank hk hle hrank
    have heq : wi = word_idx := u32_eq (by omega)
    subst heq
    have hnot : ¬ (wi < wi) := by intro h; have : wi.toNat < wi.toNat := h; omega
    unfold edge_cost_compact__loop0
    simp only [hnot, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]
    congr 1
    show (none, rank, wi) = (none, UInt32.ofNat (rowWordsPopcount mask row_w.toNat wi.toNat), wi)
    congr 2
    apply u32_eq
    have hle_r := rowWordsPopcount_le mask row_w.toNat wi.toNat
    rw [hrank, u32_ofNat_toNat (by omega)]
  | succ k ih =>
    intro wi rank hk hle hrank
    have hlt_nat : wi.toNat < word_idx.toNat := by omega
    have hlt : wi < word_idx := hlt_nat
    have hadd_rw_lt : row_w.toNat + wi.toNat < 4294967296 := by omega
    have hidx_lt : row_w.toNat + wi.toNat < mask.size := by omega
    have hpc_le := specPopcountNat_le (mask[row_w.toNat + wi.toNat]'hidx_lt).toNat 64
    have hrank_le := rowWordsPopcount_le mask row_w.toNat wi.toNat
    have hrank_add_lt : rank.toNat + (UInt32.ofNat (specPopcountNat (mask[row_w.toNat + wi.toNat]'hidx_lt).toNat 64)).toNat < 4294967296 := by
      rw [u32_ofNat_toNat (by omega)]; omega
    have hwi1_lt : wi.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have hmeas_cur : edge_cost_compact__loop0_measure mask word_idx row_w rank wi =
        .ok ((word_idx.toNat : Int) - (wi.toNat : Int)) := rfl
    have hm_cur : edge_cost_compact__loop0_m mask word_idx row_w rank wi = word_idx.toNat - wi.toNat := by
      unfold edge_cost_compact__loop0_m; rw [hmeas_cur]; dsimp only; omega
    let new_rank := rank + UInt32.ofNat (specPopcountNat (mask[row_w.toNat + wi.toNat]'hidx_lt).toNat 64)
    have hnew_rank_toNat : new_rank.toNat = rowWordsPopcount mask row_w.toNat (wi.toNat + 1) := by
      dsimp only [new_rank]
      rw [u32_add_toNat hrank_add_lt, hrank, u32_ofNat_toNat (by omega)]
      have hstep : rowWordsPopcount mask row_w.toNat (wi.toNat + 1) =
          rowWordsPopcount mask row_w.toNat wi.toNat + specPopcountNat (mask.getD (row_w.toNat + wi.toNat) 0).toNat 64 := rfl
      rw [hstep]
      simp [Array.getD, hidx_lt]
    have hwi1_toNat : (wi + 1).toNat = wi.toNat + 1 := by
      rw [u32_add_toNat hwi1_lt]; rfl
    have hbody : edge_cost_compact__loop0_body mask word_idx row_w rank wi = .ok (0, none, new_rank, wi + 1) := by
      unfold edge_cost_compact__loop0_body
      dsimp only
      rw [u32_add_ok hadd_rw_lt]
      simp only [bind, Except.bind, pure, Except.pure, u32_add_toNat hadd_rw_lt]
      rw [aget_ok_val mask (row_w.toNat + wi.toNat) hidx_lt]
      dsimp only
      rw [popcount64_spec]
      dsimp only
      rw [u32_add_ok hrank_add_lt]
      dsimp only
      rw [u32_add_ok hwi1_lt]
    have hmeas_next : edge_cost_compact__loop0_measure mask word_idx row_w new_rank (wi + 1) =
        .ok ((word_idx.toNat : Int) - ((wi + 1).toNat : Int)) := rfl
    have hm_next : edge_cost_compact__loop0_m mask word_idx row_w new_rank (wi + 1) = word_idx.toNat - (wi.toNat + 1) := by
      unfold edge_cost_compact__loop0_m; rw [hmeas_next, hwi1_toNat]; dsimp only; omega
    have hm_dec : edge_cost_compact__loop0_m mask word_idx row_w new_rank (wi + 1) <
        edge_cost_compact__loop0_m mask word_idx row_w rank wi := by
      rw [hm_next, hm_cur]; omega
    rw [edge_cost_compact__loop0]
    simp only [hlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
      hmeas_cur, bind, Except.bind, pure, Except.pure]
    have hneg : ¬ ((word_idx.toNat : Int) - (wi.toNat : Int) < 0) := by omega
    simp only [hneg, ↓reduceIte, hbody, hmeas_next]
    have hdec_int : decide (((word_idx.toNat : Int) - ((wi + 1).toNat : Int)) < ((word_idx.toNat : Int) - (wi.toNat : Int))) = true := by
      rw [decide_eq_true_eq, hwi1_toNat]; omega
    simp only [hdec_int, Bool.not_true, Bool.false_eq_true, ↓reduceIte, hm_dec]
    exact ih (wi + 1) new_rank (by omega) (by omega) (by rw [hwi1_toNat]; exact hnew_rank_toNat)

/-- Functional specification of `edge_cost_compact`: returns `row_modes[rid]` when the exception
    bit is 0, and `exc_vals[row_bases[rid] + rowPrefixPopcount(mask, rid*wpr, lid)]` when 1. -/
theorem edge_cost_compact_spec (mask : Array UInt64) (row_bases : Array UInt32)
    (row_modes : Array Int16) (chunk_ranks : Array UInt16) (exc_vals : Array Int16)
    (pos_count wpr cpr : UInt32) (rid lid : UInt16)
    (hver : VerifiedCompactConns mask row_bases row_modes chunk_ranks exc_vals pos_count wpr cpr)
    (hrid : rid.toNat < pos_count.toNat)
    (hlid : lid.toNat < pos_count.toNat) :
    edge_cost_compact mask row_bases row_modes chunk_ranks exc_vals wpr cpr rid lid =
      if hbit : ((mask.getD (rid.toNat * wpr.toNat + lid.toNat / 64) 0).toNat / 2 ^ (lid.toNat % 64)) % 2 = 0 then
        .ok (row_modes[rid.toNat]'(by have := hver.2.2.2.2.2.2.1; omega))
      else
        .ok (exc_vals[(row_bases[rid.toNat]'(by have := hver.2.2.2.2.2.1; omega)).toNat +
            rowPrefixPopcount mask (rid.toNat * wpr.toNat) lid.toNat]'(by
          rcases hver with ⟨_, _, hwpr, _, _, _, _, _, _, hrb_ok, _⟩
          have hw_lt : lid.toNat / 64 < wpr.toNat := by omega
          have hbit1 : ((mask.getD (rid.toNat * wpr.toNat + lid.toNat / 64) 0).toNat / 2 ^ (lid.toNat % 64)) % 2 = 1 := by omega
          have hlt := rowPrefixPopcount_lt_total mask (rid.toNat * wpr.toNat) wpr.toNat lid.toNat hw_lt hbit1
          have hrb := hrb_ok rid.toNat hrid
          have hrb_sz : rid.toNat < row_bases.size := by omega
          have hgd : row_bases.getD rid.toNat 0 = row_bases[rid.toNat]'hrb_sz := by simp [Array.getD, hrb_sz]
          rw [hgd] at hrb
          omega)) := by
  have hmax : MAX_POS_COUNT.toNat = 2672 := by rfl
  rcases hver with ⟨hpc_pos, hpc_le, hwpr, hcpr, hmsz, hrbsz, hrmsz, hcrsz, hevsz, hrb_ok, hcr_ok⟩
  have hwpr_le : wpr.toNat ≤ 42 := by omega
  have hcpr_le : cpr.toNat ≤ 11 := by omega
  have hwid_lt : lid.toNat / 64 < wpr.toNat := by omega
  have hbit_lt : lid.toNat % 64 < 64 := Nat.mod_lt _ (by decide)
  have hwid_toNat : (raven_shr_raw_u32 (raven_ofint_u32 (lid.toNat : Int)) 6).toNat = lid.toNat / 64 := by
    unfold raven_shr_raw_u32
    rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
    change (raven_ofint_u32 ((lid.toNat / 64 : Nat) : Int)).toNat = _
    rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
  have hbidx_toNat : ((raven_ofint_u32 (lid.toNat : Int)) &&& (63 : UInt32)).toNat = lid.toNat % 64 := by
    rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), UInt32.toNat_and,
      u32_ofNat_toNat (by omega), show (63 : UInt32).toNat = 2 ^ 6 - 1 by rfl,
      Nat.and_two_pow_sub_one_eq_mod]
  have hrid_u32 : (raven_ofint_u32 (rid.toNat : Int)).toNat = rid.toNat := by
    rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
  have hmul_rw_lt : (raven_ofint_u32 (rid.toNat : Int)).toNat * wpr.toNat < 4294967296 := by
    rw [hrid_u32]; have : rid.toNat * wpr.toNat ≤ 2671 * 42 := Nat.mul_le_mul (by omega) (by omega); omega
  have hrw_toNat : (raven_ofint_u32 (rid.toNat : Int) * wpr).toNat = rid.toNat * wpr.toNat := by
    rw [u32_mul_toNat hmul_rw_lt, hrid_u32]
  have hadd_w_lt : (raven_ofint_u32 (rid.toNat : Int) * wpr).toNat +
      (raven_shr_raw_u32 (raven_ofint_u32 (lid.toNat : Int)) 6).toNat < 4294967296 := by
    rw [hrw_toNat, hwid_toNat]
    have : rid.toNat * wpr.toNat ≤ 2671 * 42 := Nat.mul_le_mul (by omega) (by omega); omega
  have hmask_idx_lt : rid.toNat * wpr.toNat + lid.toNat / 64 < mask.size := by
    have h1 : (rid.toNat + 1) * wpr.toNat ≤ pos_count.toNat * wpr.toNat := Nat.mul_le_mul_right wpr.toNat (by omega)
    rw [Nat.add_mul, Nat.one_mul] at h1; omega
  have hgetD_w : mask.getD (rid.toNat * wpr.toNat + lid.toNat / 64) 0 =
      mask[rid.toNat * wpr.toNat + lid.toNat / 64]'hmask_idx_lt := by
    simp [Array.getD, hmask_idx_lt]
  unfold edge_cost_compact
  rw [u32_mul_ok hmul_rw_lt]
  simp only [bind, Except.bind, pure, Except.pure]
  rw [u32_add_ok hadd_w_lt]
  dsimp only
  simp only [u32_add_toNat hadd_w_lt, hrw_toNat, hwid_toNat]
  rw [aget_ok_val mask (rid.toNat * wpr.toNat + lid.toNat / 64) hmask_idx_lt]
  dsimp only
  let w := mask[rid.toNat * wpr.toNat + lid.toNat / 64]'hmask_idx_lt
  have hshr_w_ok : raven_shr_u64 w (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) =
      .ok (raven_shr_raw_u64 w (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int))) := by
    unfold raven_shr_u64
    have hc : 0 ≤ (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) ∧
        (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) < 64 := by
      rw [hbidx_toNat]; omega
    split
    · rfl
    · contradiction
  rw [hshr_w_ok]
  dsimp only
  have hbit_extract : ((raven_shr_raw_u64 w (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) &&& (1 : UInt64))).toNat =
      (w.toNat / 2 ^ (lid.toNat % 64)) % 2 := by
    unfold raven_shr_raw_u64
    rw [hbidx_toNat]
    have hdiv_lt : w.toNat / 2 ^ (lid.toNat % 64) < 18446744073709551616 :=
      Nat.lt_of_le_of_lt (Nat.div_le_self _ _) w.toBitVec.isLt
    change (raven_ofint_u64 ((w.toNat / 2 ^ (lid.toNat % 64) : Nat) : Int) &&& (1 : UInt64)).toNat = _
    rw [ofint_u64_nat, Nat.mod_eq_of_lt hdiv_lt, UInt64.toNat_and, u64_ofNat_toNat hdiv_lt,
      show (1 : UInt64).toNat = 2 ^ 1 - 1 by rfl, Nat.and_two_pow_sub_one_eq_mod]
  by_cases hbit0 : (w.toNat / 2 ^ (lid.toNat % 64)) % 2 = 0
  · have ht5 : decide ((raven_shr_raw_u64 w (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) &&& (1 : UInt64)) = (0 : UInt64)) = true := by
      rw [decide_eq_true_eq]; apply u64_eq; rw [hbit_extract, hbit0]; rfl
    simp only [w, ht5, ↓reduceIte, hgetD_w, hbit0, ↓reduceDIte]
    rw [aget_ok_val row_modes rid.toNat (by omega)]
  · have ht5 : decide ((raven_shr_raw_u64 w (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) &&& (1 : UInt64)) = (0 : UInt64)) = false := by
      rw [decide_eq_false_iff_not]; intro h
      have : ((raven_shr_raw_u64 w (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) &&& (1 : UInt64))).toNat = 0 := by rw [h]; rfl
      rw [hbit_extract] at this; exact hbit0 this
    simp only [w, ht5, Bool.false_eq_true, ↓reduceIte, hgetD_w, hbit0, ↓reduceDIte]
    let word_idx := raven_shr_raw_u32 (raven_ofint_u32 (lid.toNat : Int)) 6
    let chunk := raven_shr_raw_u32 word_idx 2
    have hch_toNat : chunk.toNat = (lid.toNat / 64) / 4 := by
      dsimp only [chunk, word_idx]; unfold raven_shr_raw_u32
      have hw_t : (raven_shr_raw_u32 (raven_ofint_u32 (lid.toNat : Int)) 6).toNat = lid.toNat / 64 := hwid_toNat
      unfold raven_shr_raw_u32 at hw_t
      rw [hw_t]
      change (raven_ofint_u32 (((lid.toNat / 64) / 4 : Nat) : Int)).toNat = _
      rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
    have hch_lt : chunk.toNat < cpr.toNat := by omega
    have hmul_cr_lt : (raven_ofint_u32 (rid.toNat : Int)).toNat * cpr.toNat < 4294967296 := by
      rw [hrid_u32]; have : rid.toNat * cpr.toNat ≤ 2671 * 11 := Nat.mul_le_mul (by omega) (by omega); omega
    have hrc_toNat : (raven_ofint_u32 (rid.toNat : Int) * cpr).toNat = rid.toNat * cpr.toNat := by
      rw [u32_mul_toNat hmul_cr_lt, hrid_u32]
    have hadd_cr_lt : (raven_ofint_u32 (rid.toNat : Int) * cpr).toNat + chunk.toNat < 4294967296 := by
      rw [hrc_toNat]; have : rid.toNat * cpr.toNat ≤ 2671 * 11 := Nat.mul_le_mul (by omega) (by omega); omega
    have hcr_idx_lt : rid.toNat * cpr.toNat + chunk.toNat < chunk_ranks.size := by
      have h1 : (rid.toNat + 1) * cpr.toNat ≤ pos_count.toNat * cpr.toNat := Nat.mul_le_mul_right cpr.toNat (by omega)
      rw [Nat.add_mul, Nat.one_mul] at h1; omega
    rw [u32_mul_ok hmul_cr_lt]
    dsimp only
    rw [u32_add_ok hadd_cr_lt]
    dsimp only
    simp only [u32_add_toNat hadd_cr_lt, hrc_toNat]
    rw [aget_ok_val chunk_ranks (rid.toNat * cpr.toNat + chunk.toNat) hcr_idx_lt]
    dsimp only
    let w_start := raven_shl_raw_u32 chunk 2
    have hws_toNat : w_start.toNat = chunk.toNat * 4 := by
      dsimp only [w_start]; unfold raven_shl_raw_u32
      change (raven_ofint_u32 ((chunk.toNat * 4 : Nat) : Int)).toNat = _
      rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega)]
    have hinit_rank_toNat :
        (raven_ofint_u32 ((chunk_ranks[rid.toNat * cpr.toNat + chunk.toNat]'hcr_idx_lt).toNat : Int)).toNat =
        rowWordsPopcount mask (rid.toNat * wpr.toNat) w_start.toNat := by
      have hcr_lt65536 : (chunk_ranks[rid.toNat * cpr.toNat + chunk.toNat]'hcr_idx_lt).toNat < 65536 :=
        (chunk_ranks[rid.toNat * cpr.toNat + chunk.toNat]'hcr_idx_lt).toBitVec.isLt
      rw [ofint_u32_nat, Nat.mod_eq_of_lt (by omega), u32_ofNat_toNat (by omega), hws_toNat]
      have hcr_eq := hcr_ok rid.toNat hrid chunk.toNat hch_lt
      simp only [Array.getD, hcr_idx_lt, ↓reduceDIte] at hcr_eq
      exact hcr_eq
    have hmask_bound : mask.size ≤ 2672 * 42 := by
      rw [hmsz]; exact Nat.mul_le_mul (by omega) (by omega)
    have hloop := edge_cost_compact_loop_eq mask word_idx (raven_ofint_u32 (rid.toNat : Int) * wpr)
      (by rw [hrw_toNat, hwid_toNat]; omega) hmask_bound (by rw [hwid_toNat]; omega)
      (word_idx.toNat - w_start.toNat) w_start
      (raven_ofint_u32 ((chunk_ranks[rid.toNat * cpr.toNat + chunk.toNat]'hcr_idx_lt).toNat : Int))
      rfl (by rw [hws_toNat, hch_toNat, hwid_toNat]; omega) (by rw [hrw_toNat]; exact hinit_rank_toNat)
    rw [hloop]
    dsimp only [word_idx]
    simp only [hrw_toNat, hwid_toNat]
    have hshl1_ok : raven_shl_u64 (1 : UInt64) (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) =
        .ok (raven_shl_raw_u64 (1 : UInt64) (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int))) := by
      unfold raven_shl_u64
      have hc : 0 ≤ (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) ∧
          (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) < 64 := by
        rw [hbidx_toNat]; omega
      split
      · rfl
      · contradiction
    rw [hshl1_ok]
    dsimp only
    have hpow_b : (raven_shl_raw_u64 (1 : UInt64) (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int))).toNat =
        2 ^ (lid.toNat % 64) := by
      unfold raven_shl_raw_u64
      rw [hbidx_toNat]
      have hlt64 : 2 ^ (lid.toNat % 64) < 18446744073709551616 := by
        have : 2 ^ (lid.toNat % 64) ≤ 2 ^ 63 := Nat.pow_le_pow_right (by decide) (by omega); omega
      change (raven_ofint_u64 ((1 * 2 ^ (lid.toNat % 64) : Nat) : Int)).toNat = _
      rw [Nat.one_mul, ofint_u64_nat, Nat.mod_eq_of_lt hlt64, u64_ofNat_toNat hlt64]
    have hsub1_ok : (1 : UInt64).toNat ≤ (raven_shl_raw_u64 (1 : UInt64) (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int))).toNat := by
      have h1u : (1 : UInt64).toNat = 1 := rfl
      rw [h1u, hpow_b]; exact Nat.pow_pos (by decide)
    have hsub1_fn : raven_sub_u64 (raven_shl_raw_u64 (1 : UInt64) (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int))) (1 : UInt64) =
        .ok (raven_shl_raw_u64 (1 : UInt64) (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) - (1 : UInt64)) := by
      unfold raven_sub_u64; split; rfl; contradiction
    rw [hsub1_fn]
    dsimp only
    rw [popcount64_spec]
    dsimp only
    have hbelow_toNat : ((raven_shl_raw_u64 (1 : UInt64) (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) - (1 : UInt64))).toNat =
        2 ^ (lid.toNat % 64) - 1 := by
      rw [UInt64.toNat_sub_of_le _ _ (UInt64.le_iff_toNat_le.mpr hsub1_ok), hpow_b]; rfl
    have hpc_below : specPopcountNat (w &&& (raven_shl_raw_u64 (1 : UInt64) (((raven_ofint_u32 (lid.toNat : Int) &&& (63 : UInt32)).toNat : Int)) - (1 : UInt64))).toNat 64 =
        specPopcountNat w.toNat (lid.toNat % 64) := by
      rw [UInt64.toNat_and, hbelow_toNat, Nat.and_two_pow_sub_one_eq_mod]
      have hsp := specPopcountNat_split (w.toNat % 2 ^ (lid.toNat % 64)) (lid.toNat % 64) (64 - lid.toNat % 64)
      have h64 : lid.toNat % 64 + (64 - lid.toNat % 64) = 64 := by omega
      rw [h64] at hsp
      have hzero : (w.toNat % 2 ^ (lid.toNat % 64)) / 2 ^ (lid.toNat % 64) = 0 :=
        Nat.div_eq_of_lt (Nat.mod_lt _ (Nat.pow_pos (by decide)))
      have hpc0 : ∀ m, specPopcountNat 0 m = 0 := by
        intro m; induction m with
        | zero => rfl
        | succ m ih => unfold specPopcountNat; simp [ih]
      rw [hsp, hzero, hpc0, Nat.add_zero, specPopcountNat_mod_pow]
    rw [hpc_below]
    have hrw_pop_le := rowWordsPopcount_le mask (rid.toNat * wpr.toNat) (lid.toNat / 64)
    have hpc_b_le := specPopcountNat_le w.toNat (lid.toNat % 64)
    have hrank_add_lt : (UInt32.ofNat (rowWordsPopcount mask (rid.toNat * wpr.toNat) (lid.toNat / 64))).toNat +
        (UInt32.ofNat (specPopcountNat w.toNat (lid.toNat % 64))).toNat < 4294967296 := by
      rw [u32_ofNat_toNat (by omega), u32_ofNat_toNat (by omega)]; omega
    rw [u32_add_ok hrank_add_lt]
    dsimp only
    have htotal_rank : (UInt32.ofNat (rowWordsPopcount mask (rid.toNat * wpr.toNat) (lid.toNat / 64)) +
        UInt32.ofNat (specPopcountNat w.toNat (lid.toNat % 64))).toNat =
        rowPrefixPopcount mask (rid.toNat * wpr.toNat) lid.toNat := by
      rw [u32_add_toNat hrank_add_lt, u32_ofNat_toNat (by omega), u32_ofNat_toNat (by omega)]
      unfold rowPrefixPopcount; rw [hgetD_w]
    rw [aget_ok_val row_bases rid.toNat (by omega)]
    dsimp only
    have hbit1 : (w.toNat / 2 ^ (lid.toNat % 64)) % 2 = 1 := by omega
    have hpref_lt := rowPrefixPopcount_lt_total mask (rid.toNat * wpr.toNat) wpr.toNat lid.toNat hwid_lt (by rw [hgetD_w]; exact hbit1)
    have hrb_r := hrb_ok rid.toNat hrid
    have hrb_sz : rid.toNat < row_bases.size := by omega
    have hgd_r : row_bases.getD rid.toNat 0 = row_bases[rid.toNat]'hrb_sz := by simp [Array.getD, hrb_sz]
    rw [hgd_r] at hrb_r
    have hidx_add_lt : (row_bases[rid.toNat]'(by omega)).toNat +
        (UInt32.ofNat (rowWordsPopcount mask (rid.toNat * wpr.toNat) (lid.toNat / 64)) +
         UInt32.ofNat (specPopcountNat w.toNat (lid.toNat % 64))).toNat < 4294967296 := by
      rw [htotal_rank]
      have : pos_count.toNat * pos_count.toNat ≤ 2672 * 2672 := Nat.mul_le_mul (by omega) (by omega)
      omega
    rw [u32_add_ok hidx_add_lt]
    dsimp only
    simp only [u32_add_toNat hidx_add_lt, htotal_rank]
    rw [aget_ok_val exc_vals ((row_bases[rid.toNat]'(by omega)).toNat + rowPrefixPopcount mask (rid.toNat * wpr.toNat) lid.toNat) (by omega)]

/-- No-fault theorem for `edge_cost_compact`. -/
theorem edge_cost_compact_ok (mask : Array UInt64) (row_bases : Array UInt32)
    (row_modes : Array Int16) (chunk_ranks : Array UInt16) (exc_vals : Array Int16)
    (wpr cpr : UInt32) (rid lid : UInt16)
    (hvalid : ∃ pos_count : UInt32,
      VerifiedCompactConns mask row_bases row_modes chunk_ranks exc_vals pos_count wpr cpr ∧
      rid.toNat < pos_count.toNat ∧ lid.toNat < pos_count.toNat) :
    edge_cost_compact_no_fault mask row_bases row_modes chunk_ranks exc_vals wpr cpr rid lid := by
  rcases hvalid with ⟨pos_count, hver, hrid, hlid⟩
  unfold edge_cost_compact_no_fault
  rw [edge_cost_compact_spec mask row_bases row_modes chunk_ranks exc_vals pos_count wpr cpr rid lid hver hrid hlid]
  by_cases h : ((mask.getD (rid.toNat * wpr.toNat + lid.toNat / 64) 0).toNat / 2 ^ (lid.toNat % 64)) % 2 = 0
  · simp only [h, ↓reduceDIte]; rfl
  · simp only [h, ↓reduceDIte]; rfl

theorem edge_cost_compact_ok_witness :
    ∃ (mask : Array UInt64) (row_bases : Array UInt32)
      (row_modes : Array Int16) (chunk_ranks : Array UInt16) (exc_vals : Array Int16)
      (wpr cpr : UInt32) (rid lid : UInt16)
      (_ : ∃ pos_count : UInt32,
        VerifiedCompactConns mask row_bases row_modes chunk_ranks exc_vals pos_count wpr cpr ∧
        rid.toNat < pos_count.toNat ∧ lid.toNat < pos_count.toNat), True := by
  refine ⟨#[1], #[0, 1], #[100], #[0], #[250], 1, 1, 0, 0, ?_, trivial⟩
  refine ⟨1, ?_, by decide, by decide⟩
  refine ⟨by decide, by show 1 ≤ 2672; omega, by decide, by decide, rfl, rfl, rfl, rfl, by decide, ?_, ?_⟩
  · intro r hr
    have h1 : (1 : UInt32).toNat = 1 := rfl
    have hr0 : r = 0 := by omega
    subst hr0; decide
  · intro r hr ch hch
    have h1 : (1 : UInt32).toNat = 1 := rfl
    have hr0 : r = 0 := by omega
    have hch0 : ch = 0 := by omega
    subst hr0; subst hch0; decide

end Dict

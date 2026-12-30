import proofs.extracted.Text

namespace Text

/-- Independent specification of UTF-16 code units contributed by a UTF-8 byte. -/
def specLeadUnits (b : UInt8) : Nat :=
  if b.toNat < 0x80 then 1
  else if b.toNat < 0xC0 then 0
  else if b.toNat < 0xF0 then 1
  else 2

/-- Independent specification of total UTF-16 code units in the first `k` bytes. -/
def specUnitsPrefix (text : Array UInt8) (k : Nat) : Nat :=
  ((text.toList.take k).map specLeadUnits).sum

/-- Independent specification of sentence-ending punctuation byte length at `pos`. -/
def specSentenceEnd (text : Array UInt8) (pos : Nat) : Nat :=
  match text.toList.drop pos with
  | 0x21 :: _ => 1
  | 0x3F :: _ => 1
  | 0x0A :: _ => 1
  | 0xE3 :: 0x80 :: 0x82 :: _ => 3
  | 0xEF :: 0xBC :: 0x81 :: _ => 3
  | 0xEF :: 0xBC :: 0x9F :: _ => 3
  | 0xEF :: 0xBD :: 0xA1 :: _ => 3
  | _ => 0

private theorem u32_eq {a b : UInt32} (h : a.toNat = b.toNat) : a = b :=
  UInt32.toNat_inj.mp h

private theorem specLeadUnits_le_two (b : UInt8) : specLeadUnits b ≤ 2 := by
  unfold specLeadUnits
  split
  · omega
  · split
    · omega
    · split <;> omega

private theorem list_sum_map_le {α : Type} (f : α → Nat) (k : Nat) (hf : ∀ a, f a ≤ k) :
    ∀ l : List α, (l.map f).sum ≤ l.length * k
  | [] => by simp
  | a :: as => by
    simp only [List.map_cons, List.sum_cons, List.length_cons, Nat.succ_mul]
    have h1 := hf a
    have h2 := list_sum_map_le f k hf as
    omega

private theorem specUnitsPrefix_le (text : Array UInt8) (k : Nat) :
    specUnitsPrefix text k ≤ min k text.size * 2 := by
  unfold specUnitsPrefix
  have h := list_sum_map_le specLeadUnits 2 specLeadUnits_le_two (text.toList.take k)
  simp only [List.length_take, Array.length_toList] at h
  exact h

private theorem specUnitsPrefix_succ (text : Array UInt8) (i : Nat) (hi : i < text.size) :
    specUnitsPrefix text (i + 1) = specUnitsPrefix text i + specLeadUnits text[i] := by
  unfold specUnitsPrefix
  have hlen : i < text.toList.length := by simpa using hi
  rw [List.take_succ_eq_append_getElem hlen]
  simp only [List.map_append, List.map_singleton, List.sum_append, List.sum_singleton]
  rfl

private theorem specUnitsPrefix_mono (text : Array UInt8) {a b : Nat} (hab : a ≤ b) :
    specUnitsPrefix text a ≤ specUnitsPrefix text b := by
  induction b with
  | zero =>
    have : a = 0 := by omega
    subst this; exact Nat.le_refl _
  | succ b ih =>
    by_cases h : a ≤ b
    · have h1 := ih h
      by_cases hb : b < text.size
      · rw [specUnitsPrefix_succ text b hb]; omega
      · have heq : specUnitsPrefix text (b + 1) = specUnitsPrefix text b := by
          unfold specUnitsPrefix
          have hlen : text.toList.length ≤ b := by simp; omega
          rw [List.take_of_length_le (by omega), List.take_of_length_le hlen]
        rw [heq]; exact h1
    · have : a = b + 1 := by omega
      subst this; exact Nat.le_refl _

private theorem specUnitsPrefix_lt_of_lead (text : Array UInt8) {i off : Nat}
    (hi : i < off) (hoff : off ≤ text.size) (hlead : specLeadUnits text[i] > 0) :
    specUnitsPrefix text i < specUnitsPrefix text off := by
  have h1 : specUnitsPrefix text (i + 1) ≤ specUnitsPrefix text off :=
    specUnitsPrefix_mono text (by omega)
  rw [specUnitsPrefix_succ text i (by omega)] at h1
  omega

private theorem u32_add_ok {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    raven_add_u32 a b = .ok (a + b) := by
  unfold raven_add_u32
  simp [h]

private theorem u32_sub_ok {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    raven_sub_u32 a b = .ok (a - b) := by
  unfold raven_sub_u32
  simp [h]

private theorem u32_len_ok {n : Nat} (h : n ≤ 4294967295) :
    raven_len_u32 n = .ok (UInt32.ofNat n) := by
  unfold raven_len_u32
  simp [h]

private theorem aget_ok_val {α : Type} (v : Array α) (i : Nat) (h : i < v.size) :
    raven_aget v (i : Int) = .ok v[i] := by
  unfold raven_aget
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (v.size : Int) := by omega
  simp [hc]

private theorem u32_ofNat_toNat {n : Nat} (h : n < 4294967296) :
    (UInt32.ofNat n).toNat = n := by
  simp [UInt32.toNat_ofNat', h]

private theorem u32_add_toNat {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    (a + b).toNat = a.toNat + b.toNat := by
  rw [UInt32.toNat_add]
  exact Nat.mod_eq_of_lt h

private theorem u32_sub_toNat {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    (a - b).toNat = a.toNat - b.toNat := by
  exact UInt32.toNat_sub_of_le a b (by rw [UInt32.le_iff_toNat_le]; exact h)

-- ============================================================================
-- lead_units
-- ============================================================================

theorem lead_units_spec (b : UInt8) :
    lead_units b = .ok (UInt32.ofNat (specLeadUnits b)) := by
  unfold lead_units specLeadUnits
  by_cases h1 : b.toNat < 128
  · have hb : b < (128 : UInt8) := by rw [UInt8.lt_iff_toNat_lt]; exact h1
    simp [h1, hb]; rfl
  · have hb1 : ¬ b < (128 : UInt8) := by rw [UInt8.lt_iff_toNat_lt]; exact h1
    by_cases h2 : b.toNat < 192
    · have hb2 : b < (192 : UInt8) := by rw [UInt8.lt_iff_toNat_lt]; exact h2
      simp [h1, hb1, h2, hb2]; rfl
    · have hb2 : ¬ b < (192 : UInt8) := by rw [UInt8.lt_iff_toNat_lt]; exact h2
      by_cases h3 : b.toNat < 240
      · have hb3 : b < (240 : UInt8) := by rw [UInt8.lt_iff_toNat_lt]; exact h3
        simp [h1, hb1, h2, hb2, h3, hb3]; rfl
      · have hb3 : ¬ b < (240 : UInt8) := by rw [UInt8.lt_iff_toNat_lt]; exact h3
        simp [h1, hb1, h2, hb2, h3, hb3]; rfl

theorem lead_units_ok (b : UInt8) : lead_units_no_fault b := by
  unfold lead_units_no_fault
  rw [lead_units_spec]
  rfl

-- ============================================================================
-- unit_count
-- ============================================================================

private theorem unit_count_loop_spec (text : Array UInt8) (n : UInt32)
    (hn : n.toNat = text.size) (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    ∀ (rem : Nat) (units i : UInt32),
      n.toNat - i.toNat = rem →
      i.toNat ≤ n.toNat →
      units.toNat = specUnitsPrefix text i.toNat →
      unit_count__loop0 text n units i = .ok (none, UInt32.ofNat (specUnitsPrefix text text.size), n) := by
  intro rem
  induction rem with
  | zero =>
    intro units i hrem hi hunits
    have heq : i = n := u32_eq (by omega)
    subst heq
    rw [unit_count__loop0]
    have hnot : ¬ i < i := UInt32.lt_irrefl i
    simp only [hnot, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]
    congr 1; congr 1; congr 1
    apply u32_eq
    have hle := specUnitsPrefix_le text text.size
    have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
    rw [u32_ofNat_toNat (by omega), hunits, hn]
  | succ rem ih =>
    intro units i hrem hi hunits
    have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
    have hilt : i < n := by rw [UInt32.lt_iff_toNat_lt]; omega
    have hisize : i.toNat < text.size := by omega
    have hlead_le := specLeadUnits_le_two text[i.toNat]
    have hpref_le := specUnitsPrefix_le text i.toNat
    have hadd_u : units.toNat + (UInt32.ofNat (specLeadUnits text[i.toNat])).toNat < 4294967296 := by
      rw [u32_ofNat_toNat (by omega)]; omega
    have hadd_i : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := by decide
      omega
    have hbody : unit_count__loop0_body text n units i =
        .ok (0, none, units + UInt32.ofNat (specLeadUnits text[i.toNat]), i + 1) := by
      unfold unit_count__loop0_body
      simp only [aget_ok_val text i.toNat hisize, lead_units_spec, u32_add_ok hadd_u,
        u32_add_ok hadd_i, bind, Except.bind, pure, Except.pure]
    have hi1 : (i + 1).toNat = i.toNat + 1 := by
      rw [u32_add_toNat hadd_i]; rfl
    have hu1 : (units + UInt32.ofNat (specLeadUnits text[i.toNat])).toNat =
        specUnitsPrefix text (i + 1).toNat := by
      rw [u32_add_toNat hadd_u, u32_ofNat_toNat (by omega), hi1,
        specUnitsPrefix_succ text i.toNat hisize, hunits]
    have hdec : unit_count__loop0_m text n (units + UInt32.ofNat (specLeadUnits text[i.toNat])) (i + 1) <
        unit_count__loop0_m text n units i := by
      unfold unit_count__loop0_m unit_count__loop0_measure
      simp only [pure, Except.pure]
      rw [hi1]; omega
    rw [unit_count__loop0]
    simp only [hilt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
      unit_count__loop0_measure, pure, Except.pure, bind, Except.bind]
    have hnonneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((n.toNat : Int) - ((i + 1).toNat : Int) < (n.toNat : Int) - (i.toNat : Int)) := by
      rw [hi1]; omega
    simp only [hnonneg, ↓reduceIte, hbody, hstrict, decide_true, Bool.not_true, hdec]
    exact ih (units + UInt32.ofNat (specLeadUnits text[i.toNat])) (i + 1)
      (by rw [hi1]; omega) (by rw [hi1]; omega) hu1

theorem unit_count_spec (text : Array UInt8) (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    unit_count text = .ok (UInt32.ofNat (specUnitsPrefix text text.size)) := by
  have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
  unfold unit_count
  have hlen : raven_len_u32 text.size = .ok (UInt32.ofNat text.size) := u32_len_ok (by omega)
  have hn : (UInt32.ofNat text.size).toNat = text.size := u32_ofNat_toNat (by omega)
  have hloop := unit_count_loop_spec text (UInt32.ofNat text.size) hn hsize
    text.size 0 0 (by simp [hn]) (by simp) (by unfold specUnitsPrefix; simp)
  simp only [hlen, hloop, bind, Except.bind, pure, Except.pure]

theorem unit_count_ok (text : Array UInt8) (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    unit_count_no_fault text := by
  unfold unit_count_no_fault
  rw [unit_count_spec text hsize]
  rfl

theorem unit_count_ok_witness :
    ∃ (text : Array UInt8) (_ : text.size ≤ MAX_TEXT_BYTES.toNat), True :=
  ⟨#[], by decide, trivial⟩

-- ============================================================================
-- utf16_of_byte
-- ============================================================================

private theorem utf16_of_byte_loop_spec (text : Array UInt8) (limit : UInt32)
    (hlim : limit.toNat ≤ text.size) (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    ∀ (rem : Nat) (units i : UInt32),
      limit.toNat - i.toNat = rem →
      i.toNat ≤ limit.toNat →
      units.toNat = specUnitsPrefix text i.toNat →
      utf16_of_byte__loop0 text limit units i = .ok (none, UInt32.ofNat (specUnitsPrefix text limit.toNat), limit) := by
  intro rem
  induction rem with
  | zero =>
    intro units i hrem hi hunits
    have heq : i = limit := u32_eq (by omega)
    subst heq
    rw [utf16_of_byte__loop0]
    have hnot : ¬ i < i := UInt32.lt_irrefl i
    simp only [hnot, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]
    congr 1; congr 1; congr 1
    apply u32_eq
    have hle := specUnitsPrefix_le text i.toNat
    have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
    rw [u32_ofNat_toNat (by omega), hunits]
  | succ rem ih =>
    intro units i hrem hi hunits
    have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
    have hilt : i < limit := by rw [UInt32.lt_iff_toNat_lt]; omega
    have hisize : i.toNat < text.size := by omega
    have hlead_le := specLeadUnits_le_two text[i.toNat]
    have hpref_le := specUnitsPrefix_le text i.toNat
    have hadd_u : units.toNat + (UInt32.ofNat (specLeadUnits text[i.toNat])).toNat < 4294967296 := by
      rw [u32_ofNat_toNat (by omega)]; omega
    have hadd_i : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := by decide
      omega
    have hbody : utf16_of_byte__loop0_body text limit units i =
        .ok (0, none, units + UInt32.ofNat (specLeadUnits text[i.toNat]), i + 1) := by
      unfold utf16_of_byte__loop0_body
      simp only [aget_ok_val text i.toNat hisize, lead_units_spec, u32_add_ok hadd_u,
        u32_add_ok hadd_i, bind, Except.bind, pure, Except.pure]
    have hi1 : (i + 1).toNat = i.toNat + 1 := by
      rw [u32_add_toNat hadd_i]; rfl
    have hu1 : (units + UInt32.ofNat (specLeadUnits text[i.toNat])).toNat =
        specUnitsPrefix text (i + 1).toNat := by
      rw [u32_add_toNat hadd_u, u32_ofNat_toNat (by omega), hi1,
        specUnitsPrefix_succ text i.toNat hisize, hunits]
    have hdec : utf16_of_byte__loop0_m text limit (units + UInt32.ofNat (specLeadUnits text[i.toNat])) (i + 1) <
        utf16_of_byte__loop0_m text limit units i := by
      unfold utf16_of_byte__loop0_m utf16_of_byte__loop0_measure
      simp only [pure, Except.pure]
      rw [hi1]; omega
    rw [utf16_of_byte__loop0]
    simp only [hilt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
      utf16_of_byte__loop0_measure, pure, Except.pure, bind, Except.bind]
    have hnonneg : ¬ ((limit.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((limit.toNat : Int) - ((i + 1).toNat : Int) < (limit.toNat : Int) - (i.toNat : Int)) := by
      rw [hi1]; omega
    simp only [hnonneg, ↓reduceIte, hbody, hstrict, decide_true, Bool.not_true, hdec]
    exact ih (units + UInt32.ofNat (specLeadUnits text[i.toNat])) (i + 1)
      (by rw [hi1]; omega) (by rw [hi1]; omega) hu1

theorem utf16_of_byte_spec (text : Array UInt8) (byte_off : UInt32)
    (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    utf16_of_byte text byte_off = .ok (UInt32.ofNat (specUnitsPrefix text (min byte_off.toNat text.size))) := by
  have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
  unfold utf16_of_byte
  have hlen : raven_len_u32 text.size = .ok (UInt32.ofNat text.size) := u32_len_ok (by omega)
  have hn : (UInt32.ofNat text.size).toNat = text.size := u32_ofNat_toNat (by omega)
  simp only [hlen, bind, Except.bind, pure, Except.pure]
  by_cases hlt : byte_off < UInt32.ofNat text.size
  · have hlt_nat : byte_off.toNat < text.size := by
      rw [UInt32.lt_iff_toNat_lt, hn] at hlt; exact hlt
    have hmin : min byte_off.toNat text.size = byte_off.toNat := by omega
    have hloop := utf16_of_byte_loop_spec text byte_off (by omega) hsize
      byte_off.toNat 0 0 (by simp) (by simp) (by unfold specUnitsPrefix; simp)
    simp only [hlt, decide_true, ↓reduceIte, hloop, hmin]
  · have hge_nat : text.size ≤ byte_off.toNat := by
      rw [UInt32.lt_iff_toNat_lt, hn] at hlt; omega
    have hmin : min byte_off.toNat text.size = text.size := by omega
    have hloop := utf16_of_byte_loop_spec text (UInt32.ofNat text.size) (by rw [hn]; exact Nat.le_refl _) hsize
      text.size 0 0 (by simp [hn]) (by simp) (by unfold specUnitsPrefix; simp)
    simp only [hlt, decide_false, Bool.false_eq_true, ↓reduceIte, hloop, hn, hmin]

theorem utf16_of_byte_ok (text : Array UInt8) (byte_off : UInt32)
    (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    utf16_of_byte_no_fault text byte_off := by
  unfold utf16_of_byte_no_fault
  rw [utf16_of_byte_spec text byte_off hsize]
  rfl

theorem utf16_of_byte_ok_witness :
    ∃ (text : Array UInt8) (_ : UInt32) (_ : text.size ≤ MAX_TEXT_BYTES.toNat), True :=
  ⟨#[], 0, by decide, trivial⟩

-- ============================================================================
-- byte_of_utf16 and utf16_roundtrip
-- ============================================================================

/-- Independent specification of `byte_of_utf16`: smallest byte offset `k ≤ text.size`
    that is a character boundary (or `text.size`) with `specUnitsPrefix text k ≥ target`. -/
def specByteOfUtf16From (text : Array UInt8) (target : Nat) : Nat → Nat
  | i =>
    if h : i < text.size then
      if specLeadUnits text[i] > 0 ∧ specUnitsPrefix text i ≥ target then
        i
      else
        specByteOfUtf16From text target (i + 1)
    else
      text.size
termination_by i => text.size - i

private theorem byte_of_utf16_loop_spec (text : Array UInt8) (u16_off n : UInt32)
    (hn : n.toNat = text.size) (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    ∀ (rem : Nat) (units i : UInt32),
      n.toNat - i.toNat = rem →
      i.toNat ≤ n.toNat →
      units.toNat = specUnitsPrefix text i.toNat →
      ∃ (r : Option UInt32) (u' i' : UInt32),
        byte_of_utf16__loop0 text u16_off n units i = .ok (r, u', i') ∧
        (match r with | some v => v | none => n) = UInt32.ofNat (specByteOfUtf16From text u16_off.toNat i.toNat) := by
  intro rem
  induction rem with
  | zero =>
    intro units i hrem hi hunits
    have heq : i = n := u32_eq (by omega)
    subst heq
    rw [byte_of_utf16__loop0]
    have hnot : ¬ i < i := UInt32.lt_irrefl i
    simp only [hnot, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]
    refine ⟨none, units, i, rfl, ?_⟩
    rw [specByteOfUtf16From]
    have hnot_lt : ¬ i.toNat < text.size := by omega
    simp only [hnot_lt, ↓reduceDIte]
    apply u32_eq
    have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
    rw [hn, u32_ofNat_toNat (by omega)]
  | succ rem ih =>
    intro units i hrem hi hunits
    have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
    have hilt : i < n := by rw [UInt32.lt_iff_toNat_lt]; omega
    have hisize : i.toNat < text.size := by omega
    have hlead_le := specLeadUnits_le_two text[i.toNat]
    have hpref_le := specUnitsPrefix_le text i.toNat
    have hu_toNat : (UInt32.ofNat (specLeadUnits text[i.toNat])).toNat = specLeadUnits text[i.toNat] :=
      u32_ofNat_toNat (by omega)
    by_cases hstop : specLeadUnits text[i.toNat] > 0 ∧ specUnitsPrefix text i.toNat ≥ u16_off.toNat
    · have hcond1 : (0 : UInt32) < UInt32.ofNat (specLeadUnits text[i.toNat]) := by
        rw [UInt32.lt_iff_toNat_lt, hu_toNat]; exact hstop.1
      have hcond2 : u16_off ≤ units := by
        rw [UInt32.le_iff_toNat_le, hunits]; exact hstop.2
      have hbody : byte_of_utf16__loop0_body text u16_off n units i = .ok (2, some i, units, i) := by
        unfold byte_of_utf16__loop0_body
        simp only [aget_ok_val text i.toNat hisize, lead_units_spec, gt_iff_lt, ge_iff_le,
          hcond1, hcond2, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind, pure, Except.pure]
      rw [byte_of_utf16__loop0]
      simp only [hilt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        byte_of_utf16__loop0_measure, pure, Except.pure, bind, Except.bind]
      have hnonneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
      simp only [hnonneg, ↓reduceIte, hbody, beq_self_eq_true]
      refine ⟨some i, units, i, rfl, ?_⟩
      rw [specByteOfUtf16From]
      simp only [hisize, ↓reduceDIte, hstop, and_self, ↓reduceIte]
      apply u32_eq
      rw [u32_ofNat_toNat (by omega)]
    · have hcond_false : ((decide (UInt32.ofNat (specLeadUnits text[i.toNat]) > (0 : UInt32))) &&
          (decide (units ≥ u16_off))) = false := by
        cases hc1 : decide (UInt32.ofNat (specLeadUnits text[i.toNat]) > (0 : UInt32)) with
        | false => rfl
        | true =>
          cases hc2 : decide (units ≥ u16_off) with
          | false => rfl
          | true =>
            exfalso; apply hstop
            simp only [decide_eq_true_eq, gt_iff_lt, ge_iff_le] at hc1 hc2
            rw [UInt32.lt_iff_toNat_lt, hu_toNat] at hc1
            rw [UInt32.le_iff_toNat_le, hunits] at hc2
            exact ⟨hc1, hc2⟩
      have hadd_u : units.toNat + (UInt32.ofNat (specLeadUnits text[i.toNat])).toNat < 4294967296 := by
        rw [hu_toNat]; omega
      have hadd_i : i.toNat + (1 : UInt32).toNat < 4294967296 := by
        have : (1 : UInt32).toNat = 1 := by decide
        omega
      have hbody : byte_of_utf16__loop0_body text u16_off n units i =
          .ok (0, none, units + UInt32.ofNat (specLeadUnits text[i.toNat]), i + 1) := by
        unfold byte_of_utf16__loop0_body
        simp only [aget_ok_val text i.toNat hisize, lead_units_spec, hcond_false,
          Bool.false_eq_true, ↓reduceIte, u32_add_ok hadd_u, u32_add_ok hadd_i,
          bind, Except.bind, pure, Except.pure]
      have hi1 : (i + 1).toNat = i.toNat + 1 := by
        rw [u32_add_toNat hadd_i]; rfl
      have hu1 : (units + UInt32.ofNat (specLeadUnits text[i.toNat])).toNat =
          specUnitsPrefix text (i + 1).toNat := by
        rw [u32_add_toNat hadd_u, hu_toNat, hi1,
          specUnitsPrefix_succ text i.toNat hisize, hunits]
      have hdec : byte_of_utf16__loop0_m text u16_off n
          (units + UInt32.ofNat (specLeadUnits text[i.toNat])) (i + 1) <
          byte_of_utf16__loop0_m text u16_off n units i := by
        unfold byte_of_utf16__loop0_m byte_of_utf16__loop0_measure
        simp only [pure, Except.pure]
        rw [hi1]; omega
      rw [byte_of_utf16__loop0]
      simp only [hilt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        byte_of_utf16__loop0_measure, pure, Except.pure, bind, Except.bind]
      have hnonneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
      have hstrict : ((n.toNat : Int) - ((i + 1).toNat : Int) < (n.toNat : Int) - (i.toNat : Int)) := by
        rw [hi1]; omega
      have hzero_ne_two : ((0 : Nat) == 2) = false := by decide
      simp only [hnonneg, ↓reduceIte, hbody, hzero_ne_two, Bool.false_eq_true,
        hstrict, decide_true, Bool.not_true, hdec]
      obtain ⟨r, u', i', heval, hmatch⟩ := ih
        (units + UInt32.ofNat (specLeadUnits text[i.toNat])) (i + 1)
        (by rw [hi1]; omega) (by rw [hi1]; omega) hu1
      refine ⟨r, u', i', heval, ?_⟩
      rw [hmatch]
      have hstep : specByteOfUtf16From text u16_off.toNat i.toNat =
          specByteOfUtf16From text u16_off.toNat (i.toNat + 1) := by
        rw [specByteOfUtf16From]
        simp only [hisize, ↓reduceDIte, hstop, ↓reduceIte]
      rw [hi1, hstep]

theorem byte_of_utf16_spec (text : Array UInt8) (u16_off : UInt32)
    (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    byte_of_utf16 text u16_off = .ok (UInt32.ofNat (specByteOfUtf16From text u16_off.toNat 0)) := by
  have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
  unfold byte_of_utf16
  have hlen : raven_len_u32 text.size = .ok (UInt32.ofNat text.size) := u32_len_ok (by omega)
  have hn : (UInt32.ofNat text.size).toNat = text.size := u32_ofNat_toNat (by omega)
  obtain ⟨r, u', i', heval, hmatch⟩ := byte_of_utf16_loop_spec text u16_off (UInt32.ofNat text.size)
    hn hsize text.size 0 0 (by simp [hn]) (by simp) (by unfold specUnitsPrefix; simp)
  simp only [hlen, heval, bind, Except.bind, pure, Except.pure]
  cases r with
  | none => simpa using hmatch
  | some v => simpa using hmatch

theorem byte_of_utf16_ok (text : Array UInt8) (u16_off : UInt32)
    (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    byte_of_utf16_no_fault text u16_off := by
  unfold byte_of_utf16_no_fault
  rw [byte_of_utf16_spec text u16_off hsize]
  rfl

theorem byte_of_utf16_ok_witness :
    ∃ (text : Array UInt8) (_ : UInt32) (_ : text.size ≤ MAX_TEXT_BYTES.toNat), True :=
  ⟨#[], 0, by decide, trivial⟩

private theorem specByteOfUtf16From_exact (text : Array UInt8) (off : Nat)
    (hoff : off ≤ text.size)
    (hbound : ∀ h : off < text.size, specLeadUnits text[off] > 0) :
    ∀ (rem i : Nat), off - i = rem → i ≤ off →
      specByteOfUtf16From text (specUnitsPrefix text off) i = off := by
  intro rem
  induction rem with
  | zero =>
    intro i hrem hi
    have heq : i = off := by omega
    subst heq
    rw [specByteOfUtf16From]
    by_cases hlt : i < text.size
    · have hl := hbound hlt
      simp [hlt, hl]
    · have : i = text.size := by omega
      simp [this]
  | succ rem ih =>
    intro i hrem hi
    have hilt : i < off := by omega
    have hisize : i < text.size := by omega
    rw [specByteOfUtf16From]
    simp only [hisize, ↓reduceDIte]
    have hnot : ¬ (specLeadUnits text[i] > 0 ∧ specUnitsPrefix text i ≥ specUnitsPrefix text off) := by
      intro ⟨hl, hge⟩
      have hlt := specUnitsPrefix_lt_of_lead text hilt hoff hl
      omega
    simp only [hnot, ↓reduceIte]
    exact ih (i + 1) (by omega) (by omega)

/-- Offsets round-trip on character boundaries (design 5.4). -/
theorem utf16_roundtrip (text : Array UInt8) (byte_off : UInt32)
    (hsize : text.size ≤ MAX_TEXT_BYTES.toNat)
    (hoff : byte_off.toNat ≤ text.size)
    (hbound : ∀ h : byte_off.toNat < text.size, specLeadUnits text[byte_off.toNat] > 0) :
    ∃ u, utf16_of_byte text byte_off = .ok u ∧ byte_of_utf16 text u = .ok byte_off := by
  have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
  have hmin : min byte_off.toNat text.size = byte_off.toNat := by omega
  have hpref_le := specUnitsPrefix_le text byte_off.toNat
  refine ⟨UInt32.ofNat (specUnitsPrefix text byte_off.toNat), ?_, ?_⟩
  · rw [utf16_of_byte_spec text byte_off hsize, hmin]
  · rw [byte_of_utf16_spec text _ hsize]
    rw [u32_ofNat_toNat (by omega)]
    rw [specByteOfUtf16From_exact text byte_off.toNat hoff hbound byte_off.toNat 0 (by omega) (by omega)]
    congr 1
    apply u32_eq
    exact u32_ofNat_toNat (by omega)

-- ============================================================================
-- range_ok
-- ============================================================================

/-- Accepted ranges lie inside the text on UTF-8 character boundaries (design 5.4). -/
theorem range_ok_bounds (text : Array UInt8) (r : Range)
    (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    range_ok text r = .ok true ↔
      r.start.toNat + r.len.toNat ≤ text.size ∧
      (∀ h : r.start.toNat < text.size, specLeadUnits text[r.start.toNat] > 0) ∧
      (∀ h : r.start.toNat + r.len.toNat < text.size, specLeadUnits text[r.start.toNat + r.len.toNat] > 0) := by
  have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
  unfold range_ok
  have hlen : raven_len_u32 text.size = .ok (UInt32.ofNat text.size) := u32_len_ok (by omega)
  have hn : (UInt32.ofNat text.size).toNat = text.size := u32_ofNat_toNat (by omega)
  simp only [hlen, bind, Except.bind, pure, Except.pure]
  by_cases hs : r.start > UInt32.ofNat text.size
  · have hs_nat : r.start.toNat > text.size := by
      simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hn] at hs; exact hs
    simp only [hs, decide_true, ↓reduceIte]
    constructor
    · intro h; cases h
    · intro ⟨h1, _, _⟩; omega
  · have hs_nat : r.start.toNat ≤ text.size := by
      simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hn] at hs; omega
    have hsub : raven_sub_u32 (UInt32.ofNat text.size) r.start = .ok (UInt32.ofNat text.size - r.start) :=
      u32_sub_ok (by rw [hn]; exact hs_nat)
    have hsub_nat : (UInt32.ofNat text.size - r.start).toNat = text.size - r.start.toNat := by
      rw [u32_sub_toNat (by rw [hn]; exact hs_nat), hn]
    simp only [hs, decide_false, Bool.false_eq_true, ↓reduceIte, hsub]
    by_cases hl : r.len > UInt32.ofNat text.size - r.start
    · have hl_nat : r.len.toNat > text.size - r.start.toNat := by
        simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hsub_nat] at hl; exact hl
      simp only [hl, decide_true, ↓reduceIte]
      constructor
      · intro h; cases h
      · intro ⟨h1, _, _⟩; omega
    · have hl_nat : r.start.toNat + r.len.toNat ≤ text.size := by
        simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hsub_nat] at hl; omega
      simp only [hl, decide_false, Bool.false_eq_true, ↓reduceIte]
      have hadd : raven_add_u32 r.start r.len = .ok (r.start + r.len) := u32_add_ok (by omega)
      have hadd_nat : (r.start + r.len).toNat = r.start.toNat + r.len.toNat := u32_add_toNat (by omega)
      by_cases hs_lt : r.start < UInt32.ofNat text.size
      · have hs_lt_nat : r.start.toNat < text.size := by
          rw [UInt32.lt_iff_toNat_lt, hn] at hs_lt; exact hs_lt
        have hlu_s := specLeadUnits_le_two text[r.start.toNat]
        simp only [hs_lt, decide_true, ↓reduceIte, aget_ok_val text r.start.toNat hs_lt_nat,
          lead_units_spec]
        by_cases hsz : UInt32.ofNat (specLeadUnits text[r.start.toNat]) = (0 : UInt32)
        · have hsz_nat : specLeadUnits text[r.start.toNat] = 0 := by
            have := congrArg UInt32.toNat hsz
            rw [u32_ofNat_toNat (by omega)] at this; exact this
          simp only [hsz, decide_true, ↓reduceIte]
          constructor
          · intro h; cases h
          · intro ⟨_, h2, _⟩; have := h2 hs_lt_nat; omega
        · have hsp_nat : specLeadUnits text[r.start.toNat] > 0 :=
            Nat.pos_of_ne_zero fun hc => hsz (by rw [hc]; rfl)
          simp only [hsz, decide_false, Bool.false_eq_true, ↓reduceIte, hadd]
          by_cases he_lt : r.start + r.len < UInt32.ofNat text.size
          · have he_lt_nat : r.start.toNat + r.len.toNat < text.size := by
              rw [UInt32.lt_iff_toNat_lt, hn, hadd_nat] at he_lt; exact he_lt
            have hlu_e := specLeadUnits_le_two text[r.start.toNat + r.len.toNat]
            have haget_e : raven_aget text ((r.start + r.len).toNat : Int) = .ok text[r.start.toNat + r.len.toNat] := by
              rw [hadd_nat]; exact aget_ok_val text (r.start.toNat + r.len.toNat) he_lt_nat
            simp only [he_lt, decide_true, ↓reduceIte, haget_e]
            by_cases hez : UInt32.ofNat (specLeadUnits text[r.start.toNat + r.len.toNat]) = (0 : UInt32)
            · have hez_nat : specLeadUnits text[r.start.toNat + r.len.toNat] = 0 := by
                have := congrArg UInt32.toNat hez
                rw [u32_ofNat_toNat (by omega)] at this; exact this
              simp only [hez, decide_true, ↓reduceIte]
              constructor
              · intro h; cases h
              · intro ⟨_, _, h3⟩; have := h3 he_lt_nat; omega
            · have hep_nat : specLeadUnits text[r.start.toNat + r.len.toNat] > 0 :=
                Nat.pos_of_ne_zero fun hc => hez (by rw [hc]; rfl)
              simp only [hez, decide_false, Bool.false_eq_true, ↓reduceIte]
              constructor
              · intro _; exact ⟨hl_nat, fun _ => hsp_nat, fun _ => hep_nat⟩
              · intro _; trivial
          · have he_ge_nat : text.size ≤ r.start.toNat + r.len.toNat := by
              rw [UInt32.lt_iff_toNat_lt, hn, hadd_nat] at he_lt; omega
            simp only [he_lt, decide_false, Bool.false_eq_true, ↓reduceIte]
            constructor
            · intro _; exact ⟨hl_nat, fun _ => hsp_nat, fun h => by omega⟩
            · intro _; trivial
      · have hs_ge_nat : text.size ≤ r.start.toNat := by
          rw [UInt32.lt_iff_toNat_lt, hn] at hs_lt; omega
        have he_not_lt : ¬ (r.start + r.len < UInt32.ofNat text.size) := by
          rw [UInt32.lt_iff_toNat_lt, hn, hadd_nat]; omega
        simp only [hs_lt, decide_false, Bool.false_eq_true, ↓reduceIte, hadd, he_not_lt]
        constructor
        · intro _; exact ⟨hl_nat, fun h => by omega, fun h => by omega⟩
        · intro _; trivial

theorem range_ok_ok (text : Array UInt8) (r : Range)
    (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    range_ok_no_fault text r := by
  have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
  unfold range_ok_no_fault range_ok
  have hlen : raven_len_u32 text.size = .ok (UInt32.ofNat text.size) := u32_len_ok (by omega)
  have hn : (UInt32.ofNat text.size).toNat = text.size := u32_ofNat_toNat (by omega)
  simp only [hlen, bind, Except.bind, pure, Except.pure]
  by_cases hs : r.start > UInt32.ofNat text.size
  · simp [hs]; rfl
  · have hs_nat : r.start.toNat ≤ text.size := by
      simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hn] at hs; omega
    have hsub : raven_sub_u32 (UInt32.ofNat text.size) r.start = .ok (UInt32.ofNat text.size - r.start) :=
      u32_sub_ok (by rw [hn]; exact hs_nat)
    have hsub_nat : (UInt32.ofNat text.size - r.start).toNat = text.size - r.start.toNat := by
      rw [u32_sub_toNat (by rw [hn]; exact hs_nat), hn]
    simp only [hs, decide_false, Bool.false_eq_true, ↓reduceIte, hsub]
    by_cases hl : r.len > UInt32.ofNat text.size - r.start
    · simp [hl]; rfl
    · have hl_nat : r.start.toNat + r.len.toNat ≤ text.size := by
        simp only [gt_iff_lt, UInt32.lt_iff_toNat_lt, hsub_nat] at hl; omega
      have hadd : raven_add_u32 r.start r.len = .ok (r.start + r.len) := u32_add_ok (by omega)
      have hadd_nat : (r.start + r.len).toNat = r.start.toNat + r.len.toNat := u32_add_toNat (by omega)
      simp only [hl, decide_false, Bool.false_eq_true, ↓reduceIte]
      by_cases hs_lt : r.start < UInt32.ofNat text.size
      · have hs_lt_nat : r.start.toNat < text.size := by rw [UInt32.lt_iff_toNat_lt, hn] at hs_lt; exact hs_lt
        simp only [hs_lt, decide_true, ↓reduceIte, aget_ok_val text r.start.toNat hs_lt_nat, lead_units_spec]
        split
        · rfl
        · simp only [hadd]
          by_cases he_lt : r.start + r.len < UInt32.ofNat text.size
          · have he_lt_nat : r.start.toNat + r.len.toNat < text.size := by
              rw [UInt32.lt_iff_toNat_lt, hn, hadd_nat] at he_lt; exact he_lt
            have haget_e : raven_aget text ((r.start + r.len).toNat : Int) = .ok text[r.start.toNat + r.len.toNat] := by
              rw [hadd_nat]; exact aget_ok_val text (r.start.toNat + r.len.toNat) he_lt_nat
            simp only [he_lt, decide_true, ↓reduceIte, haget_e]
            split <;> rfl
          · simp [he_lt]; rfl
      · simp only [hs_lt, decide_false, Bool.false_eq_true, ↓reduceIte, hadd]
        have he_not_lt : ¬ (r.start + r.len < UInt32.ofNat text.size) := by
          rw [UInt32.lt_iff_toNat_lt, hn] at hs_lt
          rw [UInt32.lt_iff_toNat_lt, hn, hadd_nat]; omega
        simp [he_not_lt]; rfl

theorem range_ok_ok_witness :
    ∃ (text : Array UInt8) (_ : Range) (_ : text.size ≤ MAX_TEXT_BYTES.toNat), True :=
  ⟨#[], { start := 0, len := 0 }, by decide, trivial⟩

-- ============================================================================
-- shift_range
-- ============================================================================

/-- Shifting keeps disjoint earlier ranges unchanged, shifts later ranges by the exact
    length delta, and flags overlapping ranges (design 5.4, 10.3). -/
theorem shift_range_disjoint (r edit : Range) (new_len : UInt32)
    (hr : r.start.toNat + r.len.toNat ≤ 2 * MAX_TEXT_BYTES.toNat)
    (he : edit.start.toNat + edit.len.toNat ≤ 2 * MAX_TEXT_BYTES.toNat)
    (hn : new_len.toNat ≤ 2 * MAX_TEXT_BYTES.toNat) :
    (r.start.toNat + r.len.toNat ≤ edit.start.toNat →
      shift_range r edit new_len = .ok { range := r, shifted := false, overlap := false }) ∧
    (edit.start.toNat + edit.len.toNat ≤ r.start.toNat ∧ edit.start.toNat < r.start.toNat + r.len.toNat →
      ∃ res, shift_range r edit new_len = .ok res ∧
        res.shifted = true ∧ res.overlap = false ∧
        res.range.len = r.len ∧
        res.range.start.toNat + edit.len.toNat = r.start.toNat + new_len.toNat) ∧
    (edit.start.toNat < r.start.toNat + r.len.toNat ∧ r.start.toNat < edit.start.toNat + edit.len.toNat →
      shift_range r edit new_len = .ok { range := r, shifted := false, overlap := true }) := by
  have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
  have h1 : raven_add_u32 r.start r.len = .ok (r.start + r.len) := u32_add_ok (by omega)
  have h2 : raven_add_u32 edit.start edit.len = .ok (edit.start + edit.len) := u32_add_ok (by omega)
  have hr_nat : (r.start + r.len).toNat = r.start.toNat + r.len.toNat := u32_add_toNat (by omega)
  have he_nat : (edit.start + edit.len).toNat = edit.start.toNat + edit.len.toNat := u32_add_toNat (by omega)
  refine ⟨?_, ?_, ?_⟩
  · intro hbefore
    unfold shift_range
    have hc : r.start + r.len ≤ edit.start := by rw [UInt32.le_iff_toNat_le, hr_nat]; exact hbefore
    simp only [h1, h2, hc, decide_true, ↓reduceIte, bind, Except.bind, pure, Except.pure]
  · intro ⟨hafter, hstrict⟩
    unfold shift_range
    simp only [h1, h2, bind, Except.bind, pure, Except.pure]
    have hbefore : ¬ (r.start + r.len ≤ edit.start) := by
      rw [UInt32.le_iff_toNat_le, hr_nat]; omega
    have hge : edit.start + edit.len ≤ r.start := by rw [UInt32.le_iff_toNat_le, he_nat]; exact hafter
    have hsub : raven_sub_u32 r.start (edit.start + edit.len) = .ok (r.start - (edit.start + edit.len)) :=
      u32_sub_ok (by rw [he_nat]; exact hafter)
    have hgap_nat : (r.start - (edit.start + edit.len)).toNat = r.start.toNat - (edit.start.toNat + edit.len.toNat) := by
      rw [u32_sub_toNat (by rw [he_nat]; exact hafter), he_nat]
    have hadd1 : raven_add_u32 edit.start new_len = .ok (edit.start + new_len) := u32_add_ok (by omega)
    have hadd1_nat : (edit.start + new_len).toNat = edit.start.toNat + new_len.toNat := u32_add_toNat (by omega)
    have hadd2 : raven_add_u32 (edit.start + new_len) (r.start - (edit.start + edit.len)) =
        .ok ((edit.start + new_len) + (r.start - (edit.start + edit.len))) :=
      u32_add_ok (by rw [hadd1_nat, hgap_nat]; omega)
    have hadd2_nat : ((edit.start + new_len) + (r.start - (edit.start + edit.len))).toNat =
        (edit.start.toNat + new_len.toNat) + (r.start.toNat - (edit.start.toNat + edit.len.toNat)) := by
      rw [u32_add_toNat (by rw [hadd1_nat, hgap_nat]; omega), hadd1_nat, hgap_nat]
    simp only [hbefore, decide_false, Bool.false_eq_true, ↓reduceIte, ge_iff_le, hge, decide_true,
      hsub, hadd1, hadd2]
    exact ⟨_, rfl, rfl, rfl, rfl, by rw [hadd2_nat]; omega⟩
  · intro ⟨hgt, hlt⟩
    unfold shift_range
    have hc1 : ¬ (r.start + r.len ≤ edit.start) := by rw [UInt32.le_iff_toNat_le, hr_nat]; omega
    have hc2 : ¬ (edit.start + edit.len ≤ r.start) := by rw [UInt32.le_iff_toNat_le, he_nat]; omega
    simp only [h1, h2, hc1, ge_iff_le, hc2, decide_false, Bool.false_eq_true, ↓reduceIte, bind, Except.bind, pure, Except.pure]

theorem shift_range_ok (r edit : Range) (new_len : UInt32)
    (hr : r.start.toNat + r.len.toNat ≤ 2 * MAX_TEXT_BYTES.toNat)
    (he : edit.start.toNat + edit.len.toNat ≤ 2 * MAX_TEXT_BYTES.toNat)
    (hn : new_len.toNat ≤ 2 * MAX_TEXT_BYTES.toNat) :
    shift_range_no_fault r edit new_len := by
  have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
  unfold shift_range_no_fault shift_range
  have h1 : raven_add_u32 r.start r.len = .ok (r.start + r.len) := u32_add_ok (by omega)
  have h2 : raven_add_u32 edit.start edit.len = .ok (edit.start + edit.len) := u32_add_ok (by omega)
  have he_nat : (edit.start + edit.len).toNat = edit.start.toNat + edit.len.toNat := u32_add_toNat (by omega)
  simp only [h1, h2, bind, Except.bind, pure, Except.pure]
  by_cases hc1 : r.start + r.len ≤ edit.start
  · simp [hc1]; rfl
  · simp only [hc1, decide_false, Bool.false_eq_true, ↓reduceIte, ge_iff_le]
    by_cases hc2 : edit.start + edit.len ≤ r.start
    · have hafter : edit.start.toNat + edit.len.toNat ≤ r.start.toNat := by
        rw [UInt32.le_iff_toNat_le, he_nat] at hc2; exact hc2
      have hsub : raven_sub_u32 r.start (edit.start + edit.len) = .ok (r.start - (edit.start + edit.len)) :=
        u32_sub_ok (by rw [he_nat]; exact hafter)
      have hgap_nat : (r.start - (edit.start + edit.len)).toNat = r.start.toNat - (edit.start.toNat + edit.len.toNat) := by
        rw [u32_sub_toNat (by rw [he_nat]; exact hafter), he_nat]
      have hadd1 : raven_add_u32 edit.start new_len = .ok (edit.start + new_len) := u32_add_ok (by omega)
      have hadd1_nat : (edit.start + new_len).toNat = edit.start.toNat + new_len.toNat := u32_add_toNat (by omega)
      have hadd2 : raven_add_u32 (edit.start + new_len) (r.start - (edit.start + edit.len)) =
          .ok ((edit.start + new_len) + (r.start - (edit.start + edit.len))) :=
        u32_add_ok (by rw [hadd1_nat, hgap_nat]; omega)
      simp only [hc2, decide_true, ↓reduceIte, hsub, hadd1, hadd2]; rfl
    · simp [hc2]; rfl

theorem shift_range_ok_witness :
    ∃ (r edit : Range) (new_len : UInt32)
      (_ : r.start.toNat + r.len.toNat ≤ 2 * MAX_TEXT_BYTES.toNat)
      (_ : edit.start.toNat + edit.len.toNat ≤ 2 * MAX_TEXT_BYTES.toNat)
      (_ : new_len.toNat ≤ 2 * MAX_TEXT_BYTES.toNat), True :=
  ⟨{ start := 0, len := 0 }, { start := 0, len := 0 }, 0, by decide, by decide, by decide, trivial⟩

-- ============================================================================
-- sentence_end
-- ============================================================================

private theorem list_drop_eq_cons_three {α : Type} (a : Array α) (p : Nat) (h : p + 3 ≤ a.size) :
    a.toList.drop p = a[p] :: a[p + 1] :: a[p + 2] :: a.toList.drop (p + 3) := by
  have h1 : p < a.toList.length := by simp; omega
  have h2 : p + 1 < a.toList.length := by simp; omega
  have h3 : p + 2 < a.toList.length := by simp; omega
  rw [List.drop_eq_getElem_cons h1, List.drop_eq_getElem_cons h2, List.drop_eq_getElem_cons h3]
  rfl

private theorem list_drop_eq_cons_one {α : Type} (a : Array α) (p : Nat) (h : p < a.size) :
    a.toList.drop p = a[p] :: a.toList.drop (p + 1) := by
  have h1 : p < a.toList.length := by simp; omega
  rw [List.drop_eq_getElem_cons h1]
  rfl

private theorem sentence_end_three_helper (b0 b1 b2 : UInt8) (tail : List UInt8)
    (hne1 : b0 ≠ 33) (hne2 : b0 ≠ 63) (hne3 : b0 ≠ 10) :
    (if ((decide (b0 = 227) && decide (b1 = 128)) && decide (b2 = 130)) = true then
      Except.ok (ε := RavenFault) (3 : UInt32)
    else if ((decide (b0 = 239) && decide (b1 = 188)) && (decide (b2 = 129) || decide (b2 = 159))) = true then
      Except.ok (ε := RavenFault) (3 : UInt32)
    else if ((decide (b0 = 239) && decide (b1 = 189)) && decide (b2 = 161)) = true then
      Except.ok (ε := RavenFault) (3 : UInt32)
    else
      Except.ok (ε := RavenFault) (0 : UInt32)) =
    Except.ok (ε := RavenFault) (UInt32.ofNat (match b0 :: b1 :: b2 :: tail with
      | 0x21 :: _ => 1
      | 0x3F :: _ => 1
      | 0x0A :: _ => 1
      | 0xE3 :: 0x80 :: 0x82 :: _ => 3
      | 0xEF :: 0xBC :: 0x81 :: _ => 3
      | 0xEF :: 0xBC :: 0x9F :: _ => 3
      | 0xEF :: 0xBD :: 0xA1 :: _ => 3
      | _ => 0)) := by
  by_cases h1 : b0 = 227 ∧ b1 = 128 ∧ b2 = 130
  · rcases h1 with ⟨rfl, rfl, rfl⟩; rfl
  · have hf1 : ((decide (b0 = 227) && decide (b1 = 128)) && decide (b2 = 130)) = false := by
      cases c0 : decide (b0 = 227) <;> cases c1 : decide (b1 = 128) <;> cases c2 : decide (b2 = 130)
      all_goals first | rfl | (simp only [decide_eq_true_eq] at c0 c1 c2; exact absurd ⟨c0, c1, c2⟩ h1)
    simp only [hf1, Bool.false_eq_true, ↓reduceIte]
    by_cases h2 : b0 = 239 ∧ b1 = 188 ∧ (b2 = 129 ∨ b2 = 159)
    · rcases h2 with ⟨rfl, rfl, rfl | rfl⟩ <;> rfl
    · have hf2 : ((decide (b0 = 239) && decide (b1 = 188)) && (decide (b2 = 129) || decide (b2 = 159))) = false := by
        cases c0 : decide (b0 = 239) <;> cases c1 : decide (b1 = 188) <;>
          cases c2 : decide (b2 = 129) <;> cases c3 : decide (b2 = 159)
        all_goals first | rfl |
          (exfalso; apply h2; simp only [decide_eq_true_eq] at *; exact ⟨c0, c1, Or.inl c2⟩) |
          (exfalso; apply h2; simp only [decide_eq_true_eq] at *; exact ⟨c0, c1, Or.inr c3⟩)
      simp only [hf2, Bool.false_eq_true, ↓reduceIte]
      by_cases h3 : b0 = 239 ∧ b1 = 189 ∧ b2 = 161
      · rcases h3 with ⟨rfl, rfl, rfl⟩; rfl
      · have hf3 : ((decide (b0 = 239) && decide (b1 = 189)) && decide (b2 = 161)) = false := by
          cases c0 : decide (b0 = 239) <;> cases c1 : decide (b1 = 189) <;> cases c2 : decide (b2 = 161)
          all_goals first | rfl | (simp only [decide_eq_true_eq] at c0 c1 c2; exact absurd ⟨c0, c1, c2⟩ h3)
        simp only [hf3, Bool.false_eq_true, ↓reduceIte]
        split
        all_goals first | rfl | (exfalso; simp_all)

theorem sentence_end_spec (text : Array UInt8) (pos : UInt32)
    (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    sentence_end text pos = .ok (UInt32.ofNat (specSentenceEnd text pos.toNat)) := by
  have hmax : MAX_TEXT_BYTES.toNat = 1048576 := by decide
  unfold sentence_end specSentenceEnd
  have hlen : raven_len_u32 text.size = .ok (UInt32.ofNat text.size) := u32_len_ok (by omega)
  have hn : (UInt32.ofNat text.size).toNat = text.size := u32_ofNat_toNat (by omega)
  simp only [hlen, bind, Except.bind, pure, Except.pure, ge_iff_le]
  by_cases hge : UInt32.ofNat text.size ≤ pos
  · have hge_nat : text.size ≤ pos.toNat := by rw [UInt32.le_iff_toNat_le, hn] at hge; exact hge
    have hdrop : text.toList.drop pos.toNat = [] := List.drop_of_length_le (by simp; omega)
    simp only [hge, decide_true, ↓reduceIte, hdrop]; rfl
  · have hlt_nat : pos.toNat < text.size := by rw [UInt32.le_iff_toNat_le, hn] at hge; omega
    simp only [hge, decide_false, Bool.false_eq_true, ↓reduceIte, aget_ok_val text pos.toNat hlt_nat]
    by_cases h1 : text[pos.toNat] = (33 : UInt8) ∨ text[pos.toNat] = (63 : UInt8) ∨ text[pos.toNat] = (10 : UInt8)
    · have hcond : (((decide (text[pos.toNat] = (33 : UInt8))) || (decide (text[pos.toNat] = (63 : UInt8)))) ||
          (decide (text[pos.toNat] = (10 : UInt8)))) = true := by
        rcases h1 with h | h | h <;> simp [h]
      simp only [hcond, ↓reduceIte]
      rw [list_drop_eq_cons_one text pos.toNat hlt_nat]
      rcases h1 with h | h | h <;> simp [h] <;> rfl
    · have hcond : (((decide (text[pos.toNat] = (33 : UInt8))) || (decide (text[pos.toNat] = (63 : UInt8)))) ||
          (decide (text[pos.toNat] = (10 : UInt8)))) = false := by
        simp only [Bool.or_eq_false_iff, decide_eq_false_iff_not]
        exact ⟨⟨fun h => h1 (Or.inl h), fun h => h1 (Or.inr (Or.inl h))⟩, fun h => h1 (Or.inr (Or.inr h))⟩
      have hsub : raven_sub_u32 (UInt32.ofNat text.size) pos = .ok (UInt32.ofNat text.size - pos) :=
        u32_sub_ok (by rw [hn]; omega)
      have hsub_nat : (UInt32.ofNat text.size - pos).toNat = text.size - pos.toNat := by
        rw [u32_sub_toNat (by rw [hn]; omega), hn]
      simp only [hcond, Bool.false_eq_true, ↓reduceIte, hsub]
      by_cases h3 : (3 : UInt32) ≤ UInt32.ofNat text.size - pos
      · have h3_nat : pos.toNat + 3 ≤ text.size := by
          rw [UInt32.le_iff_toNat_le, hsub_nat] at h3
          have : (3 : UInt32).toNat = 3 := by decide
          omega
        have h1_u32 : (1 : UInt32).toNat = 1 := by decide
        have h2_u32 : (2 : UInt32).toNat = 2 := by decide
        have ha1 : raven_add_u32 pos (1 : UInt32) = .ok (pos + 1) := u32_add_ok (by omega)
        have ha2 : raven_add_u32 pos (2 : UInt32) = .ok (pos + 2) := u32_add_ok (by omega)
        have ha1_nat : (pos + 1).toNat = pos.toNat + 1 := by rw [u32_add_toNat (by omega), h1_u32]
        have ha2_nat : (pos + 2).toNat = pos.toNat + 2 := by rw [u32_add_toNat (by omega), h2_u32]
        have hg1 : raven_aget text ((pos + 1).toNat : Int) = .ok text[pos.toNat + 1] := by
          rw [ha1_nat]; exact aget_ok_val text (pos.toNat + 1) (by omega)
        have hg2 : raven_aget text ((pos + 2).toNat : Int) = .ok text[pos.toNat + 2] := by
          rw [ha2_nat]; exact aget_ok_val text (pos.toNat + 2) (by omega)
        simp only [h3, decide_true, ↓reduceIte, ha1, ha2, hg1, hg2]
        rw [list_drop_eq_cons_three text pos.toNat h3_nat]
        exact sentence_end_three_helper text[pos.toNat] text[pos.toNat + 1] text[pos.toNat + 2]
          (text.toList.drop (pos.toNat + 3))
          (fun h => h1 (Or.inl h)) (fun h => h1 (Or.inr (Or.inl h))) (fun h => h1 (Or.inr (Or.inr h)))
      · have hlt3 : text.size - pos.toNat < 3 := by
          rw [UInt32.le_iff_toNat_le, hsub_nat] at h3
          have : (3 : UInt32).toNat = 3 := by decide
          omega
        simp only [h3, decide_false, Bool.false_eq_true, ↓reduceIte]
        rw [list_drop_eq_cons_one text pos.toNat hlt_nat]
        have hne1 : text[pos.toNat] ≠ 0x21 := fun h => h1 (Or.inl h)
        have hne2 : text[pos.toNat] ≠ 0x3F := fun h => h1 (Or.inr (Or.inl h))
        have hne3 : text[pos.toNat] ≠ 0x0A := fun h => h1 (Or.inr (Or.inr h))
        cases hd : text.toList.drop (pos.toNat + 1) with
        | nil => split <;> first | rfl | (exfalso; simp_all)
        | cons x xs =>
          cases xs with
          | nil => split <;> first | rfl | (exfalso; simp_all)
          | cons y ys =>
            exfalso
            have : (text.toList.drop (pos.toNat + 1)).length = text.size - (pos.toNat + 1) := by simp
            rw [hd] at this; simp at this; omega

theorem sentence_end_ok (text : Array UInt8) (pos : UInt32)
    (hsize : text.size ≤ MAX_TEXT_BYTES.toNat) :
    sentence_end_no_fault text pos := by
  unfold sentence_end_no_fault
  rw [sentence_end_spec text pos hsize]
  rfl

theorem sentence_end_ok_witness :
    ∃ (text : Array UInt8) (_ : UInt32) (_ : text.size ≤ MAX_TEXT_BYTES.toNat), True :=
  ⟨#[], 0, by decide, trivial⟩

end Text

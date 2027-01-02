import proofs.extracted.Segs

namespace Segs

-- ============================================================================
-- Independent specifications
-- ============================================================================

/-- Independent predicate: `segs[0..cnt)` partitions path nodes `0..k` according to `break_before`. -/
def specPartition (node_starts node_ends : Array UInt16) (break_before : Array Bool)
    (segs : Array Segment) (cnt k : Nat) : Prop :=
  1 ≤ cnt ∧ cnt ≤ k ∧ cnt ≤ segs.size ∧
  node_starts.size = k ∧ node_ends.size = k ∧ break_before.size = k ∧
  (∀ (h0 : 0 < segs.size), segs[0].node_start.toNat = 0) ∧
  (∀ (hl : cnt - 1 < segs.size), segs[cnt - 1].node_end.toNat = k) ∧
  (∀ (s : Nat), s < cnt → (hs : s < segs.size) →
    let seg := segs[s]
    seg.node_start.toNat < seg.node_end.toNat ∧
    seg.node_end.toNat ≤ k ∧
    (∀ (hns : seg.node_start.toNat < node_starts.size), seg.start = node_starts[seg.node_start.toNat]) ∧
    (∀ (hne : seg.node_end.toNat - 1 < node_ends.size), seg.u_end = node_ends[seg.node_end.toNat - 1]) ∧
    (∀ (j : Nat), seg.node_start.toNat < j → j < seg.node_end.toNat → (hb : j < break_before.size) →
      break_before[j] = false)) ∧
  (∀ (s : Nat), s + 1 < cnt → (hs1 : s < segs.size) → (hs2 : s + 1 < segs.size) →
    segs[s].node_end = segs[s + 1].node_start ∧
    (∀ (hb : segs[s + 1].node_start.toNat < break_before.size), break_before[segs[s + 1].node_start.toNat] = true))

/-- Independent recursive specification of `settle` starting at index `i`. -/
def specSettleFrom (segs : Array Segment) (seg_count : Nat) (reading_len : UInt16)
    (unchanged_mask model_covered_mask wait_for_model_mask : UInt64) (model_off : Bool)
    (i : Nat) (settled : UInt16) : UInt16 :=
  if h : i < seg_count ∧ i < segs.size then
    let seg := segs[i]'(h.2)
    if seg.u_end ≤ settled then
      specSettleFrom segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off (i + 1) settled
    else if seg.start > settled ∨ seg.u_end > reading_len then
      settled
    else
      let tail := reading_len.toNat - seg.u_end.toNat
      let bit : UInt64 := UInt64.ofNat ((2 ^ i) % 18446744073709551616)
      let unchanged := (unchanged_mask &&& bit) ≠ 0
      let covered := (model_covered_mask &&& bit) ≠ 0
      if tail ≥ 4 ∧ unchanged ∧ (covered ∨ model_off ∨ ((wait_for_model_mask &&& bit) = 0 ∧ tail ≥ 8)) then
        specSettleFrom segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off (i + 1) seg.u_end
      else
        settled
  else
    settled
termination_by seg_count - i

/-- Independent recursive specification of the best settled segment end `<= cutoff`. -/
def specBestSettled (segs : Array Segment) (seg_count : Nat) (settled cutoff : UInt16)
    (i : Nat) (best : UInt16) : UInt16 :=
  if h : i < seg_count ∧ i < segs.size then
    let e := segs[i].u_end
    let best' := if e ≤ settled ∧ e ≤ cutoff ∧ e > best then e else best
    specBestSettled segs seg_count settled cutoff (i + 1) best'
  else
    best
termination_by seg_count - i

def specCommitBoundary (segs : Array Segment) (seg_count : UInt32) (reading_len settled : UInt16) : UInt16 :=
  if h : seg_count.toNat = 0 ∨ seg_count.toNat > segs.size ∨ reading_len.toNat ≤ 40 then
    0
  else
    let cutoff := UInt16.ofNat (reading_len.toNat - 24)
    let best := specBestSettled segs seg_count.toNat settled cutoff 0 0
    if best > 0 then
      best
    else if reading_len.toNat ≥ 48 ∧ (segs[0]'(by omega)).u_end ≤ reading_len then
      (segs[0]'(by omega)).u_end
    else
      0

-- ============================================================================
-- Helper lemmas
-- ============================================================================

private theorem u32_eq {a b : UInt32} (h : a.toNat = b.toNat) : a = b :=
  UInt32.toNat_inj.mp h

private theorem ebind_ok {ε α β : Type} (a : α) (f : α → Except ε β) :
    (Except.ok a >>= f) = f a := rfl

private theorem u32_len_ok {n : Nat} (h : n ≤ 4294967295) :
    raven_len_u32 n = .ok (UInt32.ofNat n) := by
  unfold raven_len_u32; simp [h]

private theorem u32_add_ok {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    raven_add_u32 a b = .ok (a + b) := by
  unfold raven_add_u32; simp [h]

private theorem u32_sub_ok {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    raven_sub_u32 a b = .ok (a - b) := by
  unfold raven_sub_u32; simp [h]

private theorem u16_sub_ok {a b : UInt16} (h : b.toNat ≤ a.toNat) :
    raven_sub_u16 a b = .ok (a - b) := by
  unfold raven_sub_u16; simp [h]

private theorem u32_ofNat_toNat {n : Nat} (h : n < 4294967296) :
    (UInt32.ofNat n).toNat = n := by
  simp [UInt32.toNat_ofNat', h]

private theorem u16_ofNat_toNat {n : Nat} (h : n < 65536) :
    (UInt16.ofNat n).toNat = n := by
  simp [UInt16.toNat_ofNat', h]

private theorem u32_add_toNat {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    (a + b).toNat = a.toNat + b.toNat := by
  rw [UInt32.toNat_add]; exact Nat.mod_eq_of_lt h

private theorem u32_sub_toNat {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    (a - b).toNat = a.toNat - b.toNat :=
  UInt32.toNat_sub_of_le a b (UInt32.le_iff_toNat_le.mpr h)

private theorem u16_sub_toNat {a b : UInt16} (h : b.toNat ≤ a.toNat) :
    (a - b).toNat = a.toNat - b.toNat :=
  UInt16.toNat_sub_of_le a b (UInt16.le_iff_toNat_le.mpr h)

private theorem ofint_u16_nat (n : Nat) (h : n < 65536) :
    raven_ofint_u16 (n : Int) = UInt16.ofNat n := by
  unfold raven_ofint_u16
  have h1 : ((n : Int) % (65536 : Int)) = (n : Int) := Int.emod_eq_of_lt (by omega) (by omega)
  rw [h1, Int.toNat_natCast]

private theorem aget_ok_val {α : Type} (v : Array α) (i : Nat) (h : i < v.size) :
    raven_aget v (i : Int) = .ok v[i] := by
  unfold raven_aget
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (v.size : Int) := by omega
  simp [hc]

private theorem aset_ok_val {α : Type} (v : Array α) (i : Nat) (x : α) (h : i < v.size) :
    raven_aset v (i : Int) x = .ok (v.set i x h) := by
  unfold raven_aset
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (v.size : Int) := by omega
  simp [hc]

private theorem i32_ofInt_toInt {x : Int}
    (hlo : (-2147483648 : Int) ≤ x)
    (hhi : x ≤ 2147483647) :
    (Int32.ofInt x).toInt = x := by
  rw [Int32.toInt_ofInt]
  have hsz : (Int32.size : Int) = 4294967296 := by decide
  exact Int.bmod_eq_of_le (by omega) (by omega)

private theorem i32_add_ok {a b : Int32}
    (hlo : (-2147483648 : Int) ≤ a.toInt + b.toInt)
    (hhi : a.toInt + b.toInt ≤ 2147483647) :
    raven_add_i32 a b = .ok (a + b) ∧ (a + b).toInt = a.toInt + b.toInt := by
  have hsz : (Int32.size : Int) = 4294967296 := by decide
  constructor
  · unfold raven_add_i32; simp [hlo, hhi]
  · rw [Int32.toInt_add]; exact Int.bmod_eq_of_le (by omega) (by omega)

-- ============================================================================
-- 1. split_path
-- ============================================================================

private def SplitInv (node_starts node_ends : Array UInt16) (break_before : Array Bool)
    (k : Nat) (out_segs : Array Segment) (count seg_nstart i : UInt32) : Prop :=
  k ≤ out_segs.size ∧
  count.toNat < i.toNat ∧
  seg_nstart.toNat < i.toNat ∧
  i.toNat ≤ k ∧
  (count.toNat = 0 → seg_nstart.toNat = 0) ∧
  (count.toNat > 0 →
    (∀ (h0 : 0 < out_segs.size), out_segs[0].node_start.toNat = 0) ∧
    (∀ (hl : count.toNat - 1 < out_segs.size), out_segs[count.toNat - 1].node_end.toNat = seg_nstart.toNat) ∧
    (∀ (hb : seg_nstart.toNat < break_before.size), break_before[seg_nstart.toNat] = true)) ∧
  (∀ (s : Nat), s < count.toNat → (hs : s < out_segs.size) →
    let seg := out_segs[s]
    seg.node_start.toNat < seg.node_end.toNat ∧
    seg.node_end.toNat ≤ seg_nstart.toNat ∧
    (∀ (hns : seg.node_start.toNat < node_starts.size), seg.start = node_starts[seg.node_start.toNat]) ∧
    (∀ (hne : seg.node_end.toNat - 1 < node_ends.size), seg.u_end = node_ends[seg.node_end.toNat - 1]) ∧
    (∀ (j : Nat), seg.node_start.toNat < j → j < seg.node_end.toNat → (hb : j < break_before.size) →
      break_before[j] = false)) ∧
  (∀ (s : Nat), s + 1 < count.toNat → (hs1 : s < out_segs.size) → (hs2 : s + 1 < out_segs.size) →
    out_segs[s].node_end = out_segs[s + 1].node_start ∧
    (∀ (hb : out_segs[s + 1].node_start.toNat < break_before.size), break_before[out_segs[s + 1].node_start.toNat] = true)) ∧
  (∀ (j : Nat), seg_nstart.toNat < j → j < i.toNat → (hb : j < break_before.size) → break_before[j] = false)

private theorem split_loop_done (node_starts node_ends : Array UInt16) (break_before : Array Bool)
    (out_segs : Array Segment) (k count seg_nstart i : UInt32) (h : ¬ (i < k)) :
    split_path__loop0 node_starts node_ends break_before out_segs k count seg_nstart i =
      .ok (none, out_segs, count, seg_nstart, i) := by
  rw [split_path__loop0]
  simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem split_loop_spec (node_starts node_ends : Array UInt16) (break_before : Array Bool)
    (k : UInt32)
    (hk1 : node_starts.size = k.toNat)
    (hk2 : node_ends.size = k.toNat)
    (hk3 : break_before.size = k.toNat)
    (hmax : k.toNat ≤ MAX_SEGMENTS.toNat) :
    ∀ (rem : Nat) (out_segs : Array Segment) (count seg_nstart i : UInt32),
      k.toNat - i.toNat = rem → i.toNat ≤ k.toNat →
      SplitInv node_starts node_ends break_before k.toNat out_segs count seg_nstart i →
      ∃ (out' : Array Segment) (count' seg_nstart' i' : UInt32),
        split_path__loop0 node_starts node_ends break_before out_segs k count seg_nstart i =
          .ok (none, out', count', seg_nstart', i') ∧
        out'.size = out_segs.size ∧
        SplitInv node_starts node_ends break_before k.toNat out' count' seg_nstart' k := by
  intro rem
  induction rem with
  | zero =>
    intro out_segs count seg_nstart i hrem hle hinv
    have heq : i = k := u32_eq (by omega)
    subst heq
    exact ⟨out_segs, count, seg_nstart, i,
      split_loop_done node_starts node_ends break_before out_segs i count seg_nstart i (UInt32.lt_irrefl i),
      rfl, hinv⟩
  | succ rem ih =>
    intro out_segs count seg_nstart i hrem hle hinv
    have hilt : i.toNat < k.toNat := by omega
    have hi : i < k := UInt32.lt_iff_toNat_lt.mpr hilt
    have hmaxs : MAX_SEGMENTS.toNat = 64 := rfl
    have ⟨hout_sz, hcnt_lt, hns_lt, hi_le, hcnt0, hcnt_pos, hsegs, hadj, hopen⟩ := hinv
    have hbi : i.toNat < break_before.size := by omega
    have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
    have hnonneg : ¬ ((k.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((k.toNat : Int) - ((i + 1).toNat : Int) < (k.toNat : Int) - (i.toNat : Int)) := by
      rw [h_i1]; omega
    cases hbrk : break_before[i.toNat] with
    | false =>
      have hbody : split_path__loop0_body node_starts node_ends break_before out_segs k count seg_nstart i =
          .ok (0, none, out_segs, count, seg_nstart, i + 1) := by
        unfold split_path__loop0_body
        dsimp only
        rw [aget_ok_val break_before i.toNat hbi, ebind_ok]
        simp [hbrk, u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
      have hdec : split_path__loop0_m node_starts node_ends break_before out_segs k count seg_nstart (i + 1) <
                  split_path__loop0_m node_starts node_ends break_before out_segs k count seg_nstart i := by
        unfold split_path__loop0_m split_path__loop0_measure
        simp only [pure, Except.pure]; rw [h_i1]; omega
      have hstep : split_path__loop0 node_starts node_ends break_before out_segs k count seg_nstart i =
          split_path__loop0 node_starts node_ends break_before out_segs k count seg_nstart (i + 1) := by
        rw [split_path__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          split_path__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      have hinv' : SplitInv node_starts node_ends break_before k.toNat out_segs count seg_nstart (i + 1) := by
        refine ⟨hout_sz, by omega, by omega, by omega, hcnt0, hcnt_pos, hsegs, hadj, ?_⟩
        intro j hj1 hj2 hb
        by_cases hji : j = i.toNat
        · subst hji; exact hbrk
        · exact hopen j hj1 (by omega) hb
      obtain ⟨out', count', seg_nstart', i', hok, hsz, hinv_end⟩ :=
        ih out_segs count seg_nstart (i + 1) (by omega) (by omega) hinv'
      exact ⟨out', count', seg_nstart', i', by rw [hstep, hok], hsz, hinv_end⟩
    | true =>
      have hcnt_b : count.toNat < out_segs.size := by omega
      have hns_b : seg_nstart.toNat < node_starts.size := by omega
      have hi_pos : (1 : UInt32).toNat ≤ i.toNat := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      have hi_sub : (i - 1).toNat = i.toNat - 1 := by rw [u32_sub_toNat hi_pos]; rfl
      have h_cadd : count.toNat + (1 : UInt32).toNat < 4294967296 := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      have h_c1 : (count + 1).toNat = count.toNat + 1 := by rw [u32_add_toNat h_cadd]; rfl
      let new_seg : Segment := {
        start := node_starts[seg_nstart.toNat],
        u_end := node_ends[i.toNat - 1]'(by omega),
        node_start := UInt16.ofNat seg_nstart.toNat,
        node_end := UInt16.ofNat i.toNat
      }
      let out1 := out_segs.set count.toNat new_seg hcnt_b
      have hbody : split_path__loop0_body node_starts node_ends break_before out_segs k count seg_nstart i =
          .ok (0, none, out1, count + 1, i, i + 1) := by
        unfold split_path__loop0_body
        dsimp only
        rw [aget_ok_val break_before i.toNat hbi, ebind_ok]
        simp only [hbrk, ↓reduceIte]
        rw [aget_ok_val out_segs count.toNat hcnt_b, ebind_ok]
        rw [aget_ok_val node_starts seg_nstart.toNat hns_b, ebind_ok]
        rw [u32_sub_ok hi_pos, ebind_ok]
        simp only [pure, Except.pure, hi_sub]
        rw [ebind_ok, aget_ok_val node_ends (i.toNat - 1) (by omega), ebind_ok]
        rw [ofint_u16_nat seg_nstart.toNat (by omega), ofint_u16_nat i.toNat (by omega)]
        rw [ebind_ok, aset_ok_val out_segs count.toNat new_seg hcnt_b, ebind_ok]
        rw [u32_add_ok h_cadd, ebind_ok, u32_add_ok h_iadd, ebind_ok]
      have hdec : split_path__loop0_m node_starts node_ends break_before out1 k (count + 1) i (i + 1) <
                  split_path__loop0_m node_starts node_ends break_before out_segs k count seg_nstart i := by
        unfold split_path__loop0_m split_path__loop0_measure
        simp only [pure, Except.pure]; rw [h_i1]; omega
      have hstep : split_path__loop0 node_starts node_ends break_before out_segs k count seg_nstart i =
          split_path__loop0 node_starts node_ends break_before out1 k (count + 1) i (i + 1) := by
        rw [split_path__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          split_path__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      have hout1_sz : out1.size = out_segs.size := Array.size_set hcnt_b
      have hns_u16 : new_seg.node_start.toNat = seg_nstart.toNat := u16_ofNat_toNat (by omega)
      have hne_u16 : new_seg.node_end.toNat = i.toNat := u16_ofNat_toNat (by omega)
      have hinv' : SplitInv node_starts node_ends break_before k.toNat out1 (count + 1) i (i + 1) := by
        refine ⟨by omega, by omega, by omega, by omega, ?_, ?_, ?_, ?_, ?_⟩
        · intro hc0; omega
        · intro _
          refine ⟨?_, ?_, fun _ => hbrk⟩
          · intro h0
            by_cases hc0 : count.toNat = 0
            · have hget : out1[0]'h0 = new_seg := by
                simp only [out1]; rw [Array.getElem_set]; simp [hc0]
              rw [hget, hns_u16]; exact hcnt0 hc0
            · have hget : out1[0]'h0 = out_segs[0]'(by omega) := by
                simp only [out1]; exact Array.getElem_set_ne hcnt_b (by omega) (by omega)
              rw [hget]; exact (hcnt_pos (by omega)).1 (by omega)
          · intro hl
            have hidx_eq : (count + 1).toNat - 1 = count.toNat := by omega
            have hget : out1[(count + 1).toNat - 1]'hl = new_seg := by
              simp only [out1, hidx_eq]; exact Array.getElem_set_self hcnt_b
            rw [hget, hne_u16]
        · intro s hs hs_sz
          by_cases hsc : s = count.toNat
          · subst hsc
            have hget : out1[count.toNat]'hs_sz = new_seg := Array.getElem_set_self hcnt_b
            simp only [hget, hns_u16, hne_u16]
            exact ⟨hns_lt, Nat.le_refl _, fun _ => rfl, fun _ => rfl, fun j hj1 hj2 hb => hopen j hj1 hj2 hb⟩
          · have hs_old : s < count.toNat := by omega
            have hget : out1[s]'hs_sz = out_segs[s]'(by omega) :=
              Array.getElem_set_ne hcnt_b (by omega) (by omega)
            simp only [hget]
            have ho := hsegs s hs_old (by omega)
            exact ⟨ho.1, by omega, ho.2.2.1, ho.2.2.2.1, ho.2.2.2.2⟩
        · intro s hs hs1 hs2
          by_cases hsc : s + 1 = count.toNat
          · have h1 : out1[s]'hs1 = out_segs[s]'(by omega) :=
              Array.getElem_set_ne hcnt_b (by omega) (by omega)
            have h2 : out1[s + 1]'hs2 = new_seg := by
              simp only [out1, hsc]; exact Array.getElem_set_self hcnt_b
            simp only [h1, h2]
            have hpos := hcnt_pos (by omega)
            have hs_eq : s = count.toNat - 1 := by omega
            constructor
            · apply UInt16.toNat_inj.mp
              rw [hns_u16]
              have hlast := hpos.2.1 (by omega)
              have : out_segs[s]'(by omega) = out_segs[count.toNat - 1]'(by omega) := by simp [hs_eq]
              rw [this]; exact hlast
            · intro _; simp only [hns_u16]; exact hpos.2.2 (by omega)
          · have hs_old : s + 1 < count.toNat := by omega
            have h1 : out1[s]'hs1 = out_segs[s]'(by omega) :=
              Array.getElem_set_ne hcnt_b (by omega) (by omega)
            have h2 : out1[s + 1]'hs2 = out_segs[s + 1]'(by omega) :=
              Array.getElem_set_ne hcnt_b (by omega) (by omega)
            simp only [h1, h2]
            exact hadj s hs_old (by omega) (by omega)
        · intro j hj1 hj2 _; omega
      obtain ⟨out', count', seg_nstart', i', hok, hsz, hinv_end⟩ :=
        ih out1 (count + 1) i (i + 1) (by omega) (by omega) hinv'
      exact ⟨out', count', seg_nstart', i', by rw [hstep, hok], by rw [hsz, hout1_sz], hinv_end⟩

theorem split_partition (node_starts node_ends : Array UInt16) (break_before : Array Bool)
    (out_segs : Array Segment)
    (h1 : node_starts.size ≤ MAX_SEGMENTS.toNat)
    (h2 : node_ends.size ≤ MAX_SEGMENTS.toNat)
    (h3 : break_before.size ≤ MAX_SEGMENTS.toNat)
    (h4 : out_segs.size ≤ MAX_SEGMENTS.toNat) :
    ∃ (cnt : UInt32) (out' : Array Segment),
      split_path node_starts node_ends break_before out_segs = .ok (cnt, out') ∧
      out'.size = out_segs.size ∧
      (node_starts.size > 0 ∧ node_ends.size = node_starts.size ∧
       break_before.size = node_starts.size ∧ node_starts.size ≤ out_segs.size →
         specPartition node_starts node_ends break_before out' cnt.toNat node_starts.size) ∧
      (node_starts.size = 0 ∨ node_ends.size ≠ node_starts.size ∨
       break_before.size ≠ node_starts.size ∨ out_segs.size < node_starts.size →
         cnt = 0 ∧ out' = out_segs) := by
  have hmax : MAX_SEGMENTS.toNat = 64 := rfl
  have hk_ok := u32_len_ok (n := node_starts.size) (by omega)
  have hne_ok := u32_len_ok (n := node_ends.size) (by omega)
  have hbr_ok := u32_len_ok (n := break_before.size) (by omega)
  have hou_ok := u32_len_ok (n := out_segs.size) (by omega)
  let k : UInt32 := UInt32.ofNat node_starts.size
  have hk_to : k.toNat = node_starts.size := u32_ofNat_toNat (by omega)
  by_cases hvalid : node_starts.size > 0 ∧ node_ends.size = node_starts.size ∧
      break_before.size = node_starts.size ∧ node_starts.size ≤ out_segs.size
  · obtain ⟨hpos, heq1, heq2, hout_ge⟩ := hvalid
    have hk_nz : ¬ (k = 0) := by
      intro h; have := congrArg UInt32.toNat h; rw [hk_to] at this
      have : (0 : UInt32).toNat = 0 := rfl; omega
    have hne_eq : UInt32.ofNat node_ends.size = k := u32_eq (by rw [u32_ofNat_toNat (by omega), hk_to, heq1])
    have hbr_eq : UInt32.ofNat break_before.size = k := u32_eq (by rw [u32_ofNat_toNat (by omega), hk_to, heq2])
    have hou_nlt : ¬ (UInt32.ofNat out_segs.size < k) := by
      intro hlt; have := UInt32.lt_iff_toNat_lt.mp hlt; rw [u32_ofNat_toNat (by omega), hk_to] at this; omega
    have hinit : SplitInv node_starts node_ends break_before k.toNat out_segs 0 0 1 := by
      refine ⟨by rw [hk_to]; exact hout_ge, by decide, by decide, by rw [hk_to]; exact hpos,
        fun _ => rfl, fun h => by simp at h, fun s hs _ => by simp at hs,
        fun s hs _ _ => by simp at hs, fun j hj1 hj2 _ => by
          have : (0 : UInt32).toNat = 0 := rfl
          have : (1 : UInt32).toNat = 1 := rfl
          omega⟩
    have h1_nat : (1 : UInt32).toNat = 1 := rfl
    obtain ⟨out1, count1, ns1, i1, hloop, hout1_sz, hinv1⟩ :=
      split_loop_spec node_starts node_ends break_before k hk_to.symm (by omega) (by omega) (by omega)
        (k.toNat - 1) out_segs 0 0 1 (by omega) (by omega) hinit
    have ⟨hout_sz1, hcnt_lt1, hns_lt1, _, hcnt0, hcnt_pos, hsegs1, hadj1, hopen1⟩ := hinv1
    have hcnt_b : count1.toNat < out1.size := by omega
    have hns_b : ns1.toNat < node_starts.size := by omega
    have hk_pos : (1 : UInt32).toNat ≤ k.toNat := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hk_sub : (k - 1).toNat = k.toNat - 1 := by rw [u32_sub_toNat hk_pos]; rfl
    have h_cadd : count1.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_c1 : (count1 + 1).toNat = count1.toNat + 1 := by rw [u32_add_toNat h_cadd]; rfl
    let final_seg : Segment := {
      start := node_starts[ns1.toNat],
      u_end := node_ends[k.toNat - 1]'(by omega),
      node_start := UInt16.ofNat ns1.toNat,
      node_end := UInt16.ofNat k.toNat
    }
    let out_final := out1.set count1.toNat final_seg hcnt_b
    have hof_sz : out_final.size = out_segs.size := by rw [Array.size_set, hout1_sz]
    have hns_u16 : final_seg.node_start.toNat = ns1.toNat := u16_ofNat_toNat (by omega)
    have hne_u16 : final_seg.node_end.toNat = k.toNat := u16_ofNat_toNat (by omega)
    refine ⟨count1 + 1, out_final, ?_, hof_sz, ?_, ?_⟩
    · unfold split_path
      rw [hk_ok, ebind_ok]
      have hk_def : UInt32.ofNat node_starts.size = k := rfl
      have hne_nneq : ¬ (UInt32.ofNat node_ends.size ≠ k) := fun h => h hne_eq
      have hbr_nneq : ¬ (UInt32.ofNat break_before.size ≠ k) := fun h => h hbr_eq
      simp only [hk_def, hk_nz, decide_false, Bool.false_eq_true, ↓reduceIte, hne_ok, hbr_ok, hou_ok,
        hne_nneq, hbr_nneq, hou_nlt, bind, Except.bind, pure, Except.pure, hloop]
      rw [aget_ok_val out1 count1.toNat hcnt_b]
      simp only [aget_ok_val node_starts ns1.toNat hns_b, u32_sub_ok hk_pos, hk_sub,
        aget_ok_val node_ends (k.toNat - 1) (by omega),
        ofint_u16_nat ns1.toNat (by omega), ofint_u16_nat k.toNat (by omega),
        u32_add_ok h_cadd]
      have hf_eq : raven_aset out1 (count1.toNat : Int)
          ({ start := node_starts[ns1.toNat], u_end := node_ends[k.toNat - 1],
             node_start := UInt16.ofNat ns1.toNat, node_end := UInt16.ofNat k.toNat } : Segment) =
          .ok out_final := aset_ok_val out1 count1.toNat final_seg hcnt_b
      rw [hf_eq]
    · intro _
      refine ⟨by omega, by omega, by omega, rfl, heq1, heq2, ?_, ?_, ?_, ?_⟩
      · intro h0
        by_cases hc0 : count1.toNat = 0
        · have hget : out_final[0]'h0 = final_seg := by
            simp only [out_final]; rw [Array.getElem_set]; simp [hc0]
          rw [hget, hns_u16]; exact hcnt0 hc0
        · have hget : out_final[0]'h0 = out1[0]'(by omega) :=
            Array.getElem_set_ne hcnt_b (by omega) (by omega)
          rw [hget]; exact (hcnt_pos (by omega)).1 (by omega)
      · intro hl
        have hidx : (count1 + 1).toNat - 1 = count1.toNat := by omega
        have hget : out_final[(count1 + 1).toNat - 1]'hl = final_seg := by
          simp only [out_final, hidx]; exact Array.getElem_set_self hcnt_b
        rw [hget, hne_u16, hk_to]
      · intro s hs hs_sz
        by_cases hsc : s = count1.toNat
        · subst hsc
          have hget : out_final[count1.toNat]'hs_sz = final_seg := Array.getElem_set_self hcnt_b
          simp only [hget, hns_u16, hne_u16, hk_to]
          exact ⟨by omega, Nat.le_refl _, fun _ => rfl, fun _ => by simp [final_seg, hk_to], fun j hj1 hj2 hb => hopen1 j hj1 (by omega) hb⟩
        · have hs_old : s < count1.toNat := by omega
          have hget : out_final[s]'hs_sz = out1[s]'(by omega) :=
            Array.getElem_set_ne hcnt_b (by omega) (by omega)
          simp only [hget]
          have ho := hsegs1 s hs_old (by omega)
          exact ⟨ho.1, by omega, ho.2.2.1, ho.2.2.2.1, ho.2.2.2.2⟩
      · intro s hs hs1 hs2
        by_cases hsc : s + 1 = count1.toNat
        · have h1 : out_final[s]'hs1 = out1[s]'(by omega) :=
            Array.getElem_set_ne hcnt_b (by omega) (by omega)
          have h2 : out_final[s + 1]'hs2 = final_seg := by
            simp only [out_final, hsc]; exact Array.getElem_set_self hcnt_b
          simp only [h1, h2]
          have hpos := hcnt_pos (by omega)
          have hs_eq : s = count1.toNat - 1 := by omega
          constructor
          · apply UInt16.toNat_inj.mp
            rw [hns_u16]
            have hlast := hpos.2.1 (by omega)
            have : out1[s]'(by omega) = out1[count1.toNat - 1]'(by omega) := by simp [hs_eq]
            rw [this]; exact hlast
          · intro _; simp only [hns_u16]; exact hpos.2.2 (by omega)
        · have hs_old : s + 1 < count1.toNat := by omega
          have h1 : out_final[s]'hs1 = out1[s]'(by omega) :=
            Array.getElem_set_ne hcnt_b (by omega) (by omega)
          have h2 : out_final[s + 1]'hs2 = out1[s + 1]'(by omega) :=
            Array.getElem_set_ne hcnt_b (by omega) (by omega)
          simp only [h1, h2]
          exact hadj1 s hs_old (by omega) (by omega)
    · intro hbad; omega
  · refine ⟨0, out_segs, ?_, rfl, fun hv => absurd hv hvalid, fun _ => ⟨rfl, rfl⟩⟩
    unfold split_path
    rw [hk_ok, ebind_ok]
    by_cases h0 : node_starts.size = 0
    · have hk0 : UInt32.ofNat node_starts.size = 0 := u32_eq (by rw [u32_ofNat_toNat (by omega), h0]; rfl)
      simp [hk0, pure, Except.pure]
    · have hk_nz : ¬ (UInt32.ofNat node_starts.size = 0) := by
        intro h; have := congrArg UInt32.toNat h; rw [u32_ofNat_toNat (by omega)] at this
        have h0z : (0 : UInt32).toNat = 0 := rfl; omega
      by_cases heq1 : node_ends.size = node_starts.size
      · by_cases heq2 : break_before.size = node_starts.size
        · have hlt : out_segs.size < node_starts.size := by omega
          have hlt_u : UInt32.ofNat out_segs.size < UInt32.ofNat node_starts.size :=
            UInt32.lt_iff_toNat_lt.mpr (by rw [u32_ofNat_toNat (by omega), u32_ofNat_toNat (by omega)]; exact hlt)
          have heq1_u : UInt32.ofNat node_ends.size = UInt32.ofNat node_starts.size := by rw [heq1]
          have heq2_u : UInt32.ofNat break_before.size = UInt32.ofNat node_starts.size := by rw [heq2]
          simp [hk_nz, hne_ok, hbr_ok, hou_ok, heq1_u, heq2_u, hlt_u, bind, Except.bind, pure, Except.pure]
        · have hneq2 : UInt32.ofNat break_before.size ≠ UInt32.ofNat node_starts.size := by
            intro h; have := congrArg UInt32.toNat h
            rw [u32_ofNat_toNat (by omega), u32_ofNat_toNat (by omega)] at this; exact heq2 this
          have heq1_u : UInt32.ofNat node_ends.size = UInt32.ofNat node_starts.size := by rw [heq1]
          simp [hk_nz, hne_ok, hbr_ok, heq1_u, hneq2, bind, Except.bind, pure, Except.pure]
      · have hneq1 : UInt32.ofNat node_ends.size ≠ UInt32.ofNat node_starts.size := by
          intro h; have := congrArg UInt32.toNat h
          rw [u32_ofNat_toNat (by omega), u32_ofNat_toNat (by omega)] at this; exact heq1 this
        simp [hk_nz, hne_ok, hneq1, bind, Except.bind, pure, Except.pure]

theorem split_path_ok (node_starts node_ends : Array UInt16) (break_before : Array Bool)
    (out_segs : Array Segment)
    (h1 : node_starts.size ≤ MAX_SEGMENTS.toNat)
    (h2 : node_ends.size ≤ MAX_SEGMENTS.toNat)
    (h3 : break_before.size ≤ MAX_SEGMENTS.toNat)
    (h4 : out_segs.size ≤ MAX_SEGMENTS.toNat) :
    split_path_no_fault node_starts node_ends break_before out_segs := by
  obtain ⟨cnt, out', hok, _⟩ := split_partition node_starts node_ends break_before out_segs h1 h2 h3 h4
  unfold split_path_no_fault; rw [hok]; rfl

theorem split_path_ok_witness :
    ∃ (node_starts node_ends : Array UInt16) (break_before : Array Bool) (out_segs : Array Segment),
      ∃ (_ : node_starts.size ≤ MAX_SEGMENTS.toNat),
      ∃ (_ : node_ends.size ≤ MAX_SEGMENTS.toNat),
      ∃ (_ : break_before.size ≤ MAX_SEGMENTS.toNat),
      ∃ (_ : out_segs.size ≤ MAX_SEGMENTS.toNat),
        True :=
  ⟨#[], #[], #[], #[], by decide, by decide, by decide, by decide, trivial⟩

-- ============================================================================
-- 2. keep_surface
-- ============================================================================

private theorem keep_loop_done (prev_segs : Array Segment) (prev_count : UInt32) (target : Segment) (j : UInt32)
    (h : ¬ (j < prev_count)) :
    keep_surface__loop0 prev_segs prev_count target j = .ok (none, j) := by
  rw [keep_surface__loop0]
  simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem keep_loop_spec (prev_segs : Array Segment) (prev_count : UInt32) (target : Segment)
    (hpc : prev_count.toNat ≤ prev_segs.size)
    (hmax : prev_segs.size ≤ MAX_SEGMENTS.toNat) :
    ∀ (rem : Nat) (j : UInt32), prev_count.toNat - j.toNat = rem → j.toNat ≤ prev_count.toNat →
      ∃ (r : Option Keep_Result) (j' : UInt32),
        keep_surface__loop0 prev_segs prev_count target j = .ok (r, j') ∧
        (r = none → ∀ (t : Nat), j.toNat ≤ t → (ht : t < prev_count.toNat) → (ht' : t < prev_segs.size) →
          ¬ (prev_segs[t].start = target.start ∧ prev_segs[t].u_end = target.u_end)) ∧
        (∀ kr, r = some kr →
          kr.keep = true ∧ kr.prev_idx.toNat < prev_count.toNat ∧
          (∀ (hb : kr.prev_idx.toNat < prev_segs.size),
            prev_segs[kr.prev_idx.toNat].start = target.start ∧
            prev_segs[kr.prev_idx.toNat].u_end = target.u_end)) := by
  intro rem
  induction rem with
  | zero =>
    intro j hrem hle
    have hge : ¬ (j < prev_count) := by intro h; have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨none, j, keep_loop_done prev_segs prev_count target j hge, ?_, ?_⟩
    · intro _ t ht1 ht2 _; omega
    · intro kr h; cases h
  | succ rem ih =>
    intro j hrem hle
    have hjlt : j.toNat < prev_count.toNat := by omega
    have hj : j < prev_count := UInt32.lt_iff_toNat_lt.mpr hjlt
    have hjb : j.toNat < prev_segs.size := by omega
    have hmaxs : MAX_SEGMENTS.toNat = 64 := rfl
    have h_jadd : j.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_j1 : (j + 1).toNat = j.toNat + 1 := by rw [u32_add_toNat h_jadd]; rfl
    have hnonneg : ¬ ((prev_count.toNat : Int) - (j.toNat : Int) < 0) := by omega
    have hstrict : ((prev_count.toNat : Int) - ((j + 1).toNat : Int) < (prev_count.toNat : Int) - (j.toNat : Int)) := by
      rw [h_j1]; omega
    by_cases hmatch : prev_segs[j.toNat].start = target.start ∧ prev_segs[j.toNat].u_end = target.u_end
    · have hbody : keep_surface__loop0_body prev_segs prev_count target j =
          .ok (2, some { prev_idx := j, keep := true }, j) := by
        unfold keep_surface__loop0_body; dsimp only
        simp [aget_ok_val prev_segs j.toNat hjb, hmatch.1, hmatch.2, bind, Except.bind, pure, Except.pure]
      have hres : keep_surface__loop0 prev_segs prev_count target j =
          .ok (some { prev_idx := j, keep := true }, j) := by
        rw [keep_surface__loop0]
        simp only [hj, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          keep_surface__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
        rfl
      refine ⟨some { prev_idx := j, keep := true }, j, hres, ?_, ?_⟩
      · intro h; cases h
      · intro kr hkr
        injection hkr with heq; subst heq
        exact ⟨rfl, hjlt, fun _ => ⟨hmatch.1, hmatch.2⟩⟩
    · have hbody : keep_surface__loop0_body prev_segs prev_count target j =
          .ok (0, none, j + 1) := by
        unfold keep_surface__loop0_body; dsimp only
        by_cases hs : prev_segs[j.toNat].start = target.start
        · have he : prev_segs[j.toNat].u_end ≠ target.u_end := fun h => hmatch ⟨hs, h⟩
          simp [aget_ok_val prev_segs j.toNat hjb, hs, he, u32_add_ok h_jadd, bind, Except.bind, pure, Except.pure]
        · simp [aget_ok_val prev_segs j.toNat hjb, hs, u32_add_ok h_jadd, bind, Except.bind, pure, Except.pure]
      have hdec : keep_surface__loop0_m prev_segs prev_count target (j + 1) <
                  keep_surface__loop0_m prev_segs prev_count target j := by
        unfold keep_surface__loop0_m keep_surface__loop0_measure
        simp only [pure, Except.pure]; rw [h_j1]; omega
      have hstep : keep_surface__loop0 prev_segs prev_count target j =
          keep_surface__loop0 prev_segs prev_count target (j + 1) := by
        rw [keep_surface__loop0]
        simp only [hj, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          keep_surface__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨r, j', hok, hnone, hsome⟩ := ih (j + 1) (by omega) (by omega)
      refine ⟨r, j', by rw [hstep, hok], ?_, hsome⟩
      intro hr t ht1 ht2 ht'
      by_cases htj : t = j.toNat
      · subst htj; exact hmatch
      · exact hnone hr t (by omega) ht2 ht'

theorem keep_surface_reading (new_segs : Array Segment) (new_count : UInt32)
    (prev_segs : Array Segment) (prev_count seg_idx : UInt32)
    (hn : new_segs.size ≤ MAX_SEGMENTS.toNat)
    (hp : prev_segs.size ≤ MAX_SEGMENTS.toNat) :
    ∃ r : Keep_Result,
      keep_surface new_segs new_count prev_segs prev_count seg_idx = .ok r ∧
      (r.keep = true ↔
        new_count.toNat > 1 ∧ seg_idx.toNat + 1 < new_count.toNat ∧
        ∃ (hsi : seg_idx.toNat < new_segs.size),
          prev_count.toNat ≤ prev_segs.size ∧
          ∃ (j : Nat) (_ : j < prev_count.toNat) (_ : j < prev_segs.size),
            prev_segs[j].start = new_segs[seg_idx.toNat].start ∧
            prev_segs[j].u_end = new_segs[seg_idx.toNat].u_end) ∧
      (r.keep = true →
        ∃ (_ : seg_idx.toNat < new_segs.size) (_ : r.prev_idx.toNat < prev_count.toNat)
          (_ : r.prev_idx.toNat < prev_segs.size),
          seg_idx.toNat + 1 < new_count.toNat ∧
          prev_segs[r.prev_idx.toNat].start = new_segs[seg_idx.toNat].start ∧
          prev_segs[r.prev_idx.toNat].u_end = new_segs[seg_idx.toNat].u_end) := by
  have hmax : MAX_SEGMENTS.toNat = 64 := rfl
  have hn_ok := u32_len_ok (n := new_segs.size) (by omega)
  have hp_ok := u32_len_ok (n := prev_segs.size) (by omega)
  by_cases hguard1 : new_count.toNat ≤ 1 ∨ seg_idx.toNat + 1 ≥ new_count.toNat
  · have ht2 : (if decide (new_count ≤ (1 : UInt32)) then (pure true : Except RavenFault Bool)
        else do let x1 ← raven_sub_u32 new_count 1; pure (decide (seg_idx ≥ x1))) = .ok true := by
      by_cases h1 : new_count ≤ 1
      · simp [h1, pure, Except.pure]
      · have hgt1 : (1 : UInt32).toNat ≤ new_count.toNat := by
          have h1nat : (1 : UInt32).toNat = 1 := rfl
          have : ¬ (new_count.toNat ≤ 1) := fun h => h1 (UInt32.le_iff_toNat_le.mpr (by rw [h1nat]; exact h))
          omega
        have hge : new_count - 1 ≤ seg_idx :=
          UInt32.le_iff_toNat_le.mpr (by rw [u32_sub_toNat hgt1]; have : (1 : UInt32).toNat = 1 := rfl; omega)
        simp [h1, u32_sub_ok hgt1, hge, bind, Except.bind, pure, Except.pure]
    refine ⟨{ prev_idx := 0, keep := false }, ?_, ?_, fun h => by cases h⟩
    · unfold keep_surface; rw [ht2]; rfl
    · constructor
      · intro h; cases h
      · intro h; omega
  · have hnc_gt1 : new_count.toNat > 1 := by omega
    have hsi_lt : seg_idx.toNat + 1 < new_count.toNat := by omega
    have h1_le : (1 : UInt32).toNat ≤ new_count.toNat := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hnc_nle : ¬ (new_count ≤ 1) := fun h => by
      have h1nat : (1 : UInt32).toNat = 1 := rfl
      have := UInt32.le_iff_toNat_le.mp h; omega
    have hsi_nge : ¬ (seg_idx ≥ new_count - 1) := fun h => by
      have h1 := UInt32.le_iff_toNat_le.mp h
      rw [u32_sub_toNat h1_le] at h1; have : (1 : UInt32).toNat = 1 := rfl; omega
    have ht2 : (if decide (new_count ≤ (1 : UInt32)) then (pure true : Except RavenFault Bool)
        else do let x1 ← raven_sub_u32 new_count 1; pure (decide (seg_idx ≥ x1))) = .ok false := by
      simp [hnc_nle, u32_sub_ok h1_le, hsi_nge, bind, Except.bind, pure, Except.pure]
    by_cases hguard2 : seg_idx.toNat ≥ new_segs.size ∨ prev_count.toNat > prev_segs.size
    · refine ⟨{ prev_idx := 0, keep := false }, ?_, ?_, fun h => by cases h⟩
      · unfold keep_surface; rw [ht2]
        by_cases hg : seg_idx.toNat ≥ new_segs.size
        · have hge : UInt32.ofNat new_segs.size ≤ seg_idx :=
            UInt32.le_iff_toNat_le.mpr (by rw [u32_ofNat_toNat (by omega)]; exact hg)
          simp [hn_ok, hge, bind, Except.bind, pure, Except.pure]
        · have hnle : ¬ (UInt32.ofNat new_segs.size ≤ seg_idx) := fun h => by
            have := UInt32.le_iff_toNat_le.mp h; rw [u32_ofNat_toNat (by omega)] at this; omega
          have hgt : UInt32.ofNat prev_segs.size < prev_count :=
            UInt32.lt_iff_toNat_lt.mpr (by rw [u32_ofNat_toNat (by omega)]; omega)
          simp [hn_ok, hp_ok, hnle, hgt, bind, Except.bind, pure, Except.pure]
      · constructor
        · intro h; cases h
        · intro ⟨_, _, hsi, hpc, _⟩; omega
    · have hsi_b : seg_idx.toNat < new_segs.size := by omega
      have hpc_le : prev_count.toNat ≤ prev_segs.size := by omega
      have hsi_nle : ¬ (UInt32.ofNat new_segs.size ≤ seg_idx) := fun h => by
        have := UInt32.le_iff_toNat_le.mp h; rw [u32_ofNat_toNat (by omega)] at this; omega
      have hpc_ngt : ¬ (UInt32.ofNat prev_segs.size < prev_count) := fun h => by
        have := UInt32.lt_iff_toNat_lt.mp h; rw [u32_ofNat_toNat (by omega)] at this; omega
      obtain ⟨ropt, j', hloop, hnone, hsome⟩ :=
        keep_loop_spec prev_segs prev_count new_segs[seg_idx.toNat] hpc_le hp prev_count.toNat 0
          (by simp) (by simp)
      cases ropt with
      | none =>
        refine ⟨{ prev_idx := 0, keep := false }, ?_, ?_, fun h => by cases h⟩
        · unfold keep_surface
          rw [ht2, ebind_ok]
          simp [hn_ok, hp_ok, hsi_nle, hpc_ngt, aget_ok_val new_segs seg_idx.toNat hsi_b,
            hloop, bind, Except.bind, pure, Except.pure]
        · constructor
          · intro h; cases h
          · intro ⟨_, _, _, _, j, hj, hj', hst, hen⟩
            exact absurd ⟨hst, hen⟩ (hnone rfl j (Nat.zero_le _) hj hj')
      | some kr =>
        obtain ⟨hkeep, hj_lt, hpair⟩ := hsome kr rfl
        have hpair' := hpair (by omega)
        refine ⟨kr, ?_, ?_, ?_⟩
        · unfold keep_surface
          rw [ht2, ebind_ok]
          simp [hn_ok, hp_ok, hsi_nle, hpc_ngt, aget_ok_val new_segs seg_idx.toNat hsi_b,
            hloop, bind, Except.bind, pure, Except.pure]
        · constructor
          · intro _; exact ⟨hnc_gt1, hsi_lt, hsi_b, hpc_le, kr.prev_idx.toNat, hj_lt, by omega, hpair'.1, hpair'.2⟩
          · intro _; exact hkeep
        · intro _; exact ⟨hsi_b, hj_lt, by omega, hsi_lt, hpair'.1, hpair'.2⟩

theorem keep_surface_ok (new_segs : Array Segment) (new_count : UInt32)
    (prev_segs : Array Segment) (prev_count seg_idx : UInt32)
    (hn : new_segs.size ≤ MAX_SEGMENTS.toNat)
    (hp : prev_segs.size ≤ MAX_SEGMENTS.toNat) :
    keep_surface_no_fault new_segs new_count prev_segs prev_count seg_idx := by
  obtain ⟨r, hr, _⟩ := keep_surface_reading new_segs new_count prev_segs prev_count seg_idx hn hp
  unfold keep_surface_no_fault; rw [hr]; rfl

theorem keep_surface_ok_witness :
    ∃ (new_segs : Array Segment) (_ : UInt32) (prev_segs : Array Segment) (_ _ : UInt32),
      ∃ (_ : new_segs.size ≤ MAX_SEGMENTS.toNat),
      ∃ (_ : prev_segs.size ≤ MAX_SEGMENTS.toNat),
        True :=
  ⟨#[], 0, #[], 0, 0, by decide, by decide, trivial⟩

-- ============================================================================
-- 3. can_settle_reading and settle
-- ============================================================================

theorem can_settle_reading_spec (reading_len : UInt16) :
    can_settle_reading reading_len = .ok (decide (reading_len.toNat > CAP_KEEP_TAIL.toNat)) := by
  unfold can_settle_reading
  have hcap : CAP_KEEP_TAIL.toNat = 24 := rfl
  have h24 : (24 : UInt16).toNat = 24 := rfl
  have hiff : (reading_len > (24 : UInt16)) ↔ reading_len.toNat > CAP_KEEP_TAIL.toNat := by
    simp only [gt_iff_lt, UInt16.lt_iff_toNat_lt, hcap, h24]
  simp only [pure, Except.pure, decide_eq_decide.mpr hiff]

theorem can_settle_reading_ok (reading_len : UInt16) :
    can_settle_reading_no_fault reading_len := by
  unfold can_settle_reading_no_fault
  rw [can_settle_reading_spec reading_len]
  rfl

private theorem specSettleFrom_mono (segs : Array Segment) (seg_count : Nat) (reading_len : UInt16)
    (um cm wm : UInt64) (mo : Bool) :
    ∀ (rem i : Nat) (settled : UInt16), seg_count - i = rem →
      settled.toNat ≤ (specSettleFrom segs seg_count reading_len um cm wm mo i settled).toNat := by
  intro rem
  induction rem with
  | zero =>
    intro i settled hrem
    rw [specSettleFrom]
    have hnot : ¬ (i < seg_count ∧ i < segs.size) := by omega
    simp [hnot]
  | succ rem ih =>
    intro i settled hrem
    rw [specSettleFrom]
    by_cases h : i < seg_count ∧ i < segs.size
    · simp only [h.1, h.2, and_self, ↓reduceDIte]
      by_cases hle : (segs[i]'h.2).u_end ≤ settled
      · simp only [hle, ↓reduceIte]
        exact ih (i + 1) settled (by omega)
      · have hgt : settled.toNat < (segs[i]'h.2).u_end.toNat := by
          have : ¬ ((segs[i]'h.2).u_end.toNat ≤ settled.toNat) := fun hc => hle (UInt16.le_iff_toNat_le.mpr hc)
          omega
        simp only [hle, ↓reduceIte]
        by_cases hbrk : (segs[i]'h.2).start > settled ∨ (segs[i]'h.2).u_end > reading_len
        · simp [hbrk]
        · simp only [hbrk, ↓reduceIte]
          by_cases hcond : reading_len.toNat - (segs[i]'h.2).u_end.toNat ≥ 4 ∧
              (um &&& UInt64.ofNat ((2 ^ i) % 18446744073709551616)) ≠ 0 ∧
              ((cm &&& UInt64.ofNat ((2 ^ i) % 18446744073709551616)) ≠ 0 ∨ mo = true ∨
                ((wm &&& UInt64.ofNat ((2 ^ i) % 18446744073709551616)) = 0 ∧
                  reading_len.toNat - (segs[i]'h.2).u_end.toNat ≥ 8))
          · simp [hcond]
            have hrec := ih (i + 1) (segs[i]'h.2).u_end (by omega)
            exact Nat.le_trans (Nat.le_of_lt hgt) hrec
          · simp only [hcond, ↓reduceIte]
            exact Nat.le_refl _
    · simp [h]

private theorem settle_loop_done (segs : Array Segment) (seg_count : UInt32) (reading_len : UInt16)
    (um cm wm : UInt64) (mo : Bool) (settled : UInt16) (i : UInt32) (h : ¬ (i < seg_count)) :
    settle__loop0 segs seg_count reading_len um cm wm mo settled i = .ok (none, settled, i) := by
  rw [settle__loop0]
  simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem shl_u64_one (i : Nat) (hi : i < 64) :
    raven_shl_u64 (1 : UInt64) (i : Int) = .ok (UInt64.ofNat ((2 ^ i) % 18446744073709551616)) := by
  unfold raven_shl_u64 raven_shl_raw_u64 raven_ofint_u64
  have h1 : (0 : Int) ≤ (i : Int) ∧ (i : Int) < 64 := by omega
  simp only [h1, and_self, ↓reduceIte, Int.toNat_natCast]
  have h2 : ((1 : UInt64).toNat : Int) * (2 : Int) ^ i = ((2 ^ i : Nat) : Int) := by
    have : (1 : UInt64).toNat = 1 := rfl
    rw [this]; simp
  rw [h2]
  have h3 : ((2 ^ i : Nat) : Int) % (18446744073709551616 : Int) = (((2 ^ i) % 18446744073709551616 : Nat) : Int) := by omega
  rw [h3, Int.toNat_natCast]

private theorem settle_loop_spec (segs : Array Segment) (seg_count : UInt32) (reading_len : UInt16)
    (um cm wm : UInt64) (mo : Bool)
    (hsc_le : seg_count.toNat ≤ segs.size)
    (hsc_max : seg_count.toNat ≤ MAX_SEGMENTS.toNat) :
    ∀ (rem : Nat) (settled : UInt16) (i : UInt32),
      seg_count.toNat - i.toNat = rem → i.toNat ≤ seg_count.toNat →
      ∃ (res : UInt16) (i' : UInt32),
        settle__loop0 segs seg_count reading_len um cm wm mo settled i = .ok (none, res, i') ∧
        res = specSettleFrom segs seg_count.toNat reading_len um cm wm mo i.toNat settled := by
  intro rem
  induction rem with
  | zero =>
    intro settled i hrem hle
    have hge : ¬ (i < seg_count) := by intro h; have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨settled, i, settle_loop_done segs seg_count reading_len um cm wm mo settled i hge, ?_⟩
    rw [specSettleFrom]
    have hnot : ¬ (i.toNat < seg_count.toNat ∧ i.toNat < segs.size) := by omega
    simp [hnot]
  | succ rem ih =>
    intro settled i hrem hle
    have hilt : i.toNat < seg_count.toNat := by omega
    have hi : i < seg_count := UInt32.lt_iff_toNat_lt.mpr hilt
    have hib : i.toNat < segs.size := by omega
    have hmaxs : MAX_SEGMENTS.toNat = 64 := rfl
    have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
    have hnonneg : ¬ ((seg_count.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((seg_count.toNat : Int) - ((i + 1).toNat : Int) < (seg_count.toNat : Int) - (i.toNat : Int)) := by
      rw [h_i1]; omega
    let seg := segs[i.toNat]
    have hseg_eq : segs[i.toNat] = seg := rfl
    by_cases hle_s : seg.u_end ≤ settled
    · have hbody : settle__loop0_body segs seg_count reading_len um cm wm mo settled i =
          .ok (0, none, settled, i + 1) := by
        unfold settle__loop0_body; dsimp only
        rw [aget_ok_val segs i.toNat hib, ebind_ok, hseg_eq]
        simp [hle_s, u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
      have hdec : settle__loop0_m segs seg_count reading_len um cm wm mo settled (i + 1) <
                  settle__loop0_m segs seg_count reading_len um cm wm mo settled i := by
        unfold settle__loop0_m settle__loop0_measure; simp only [pure, Except.pure]; rw [h_i1]; omega
      have hstep : settle__loop0 segs seg_count reading_len um cm wm mo settled i =
          settle__loop0 segs seg_count reading_len um cm wm mo settled (i + 1) := by
        rw [settle__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          settle__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨res, i', hok, hspec⟩ := ih settled (i + 1) (by omega) (by omega)
      refine ⟨res, i', by rw [hstep, hok], ?_⟩
      rw [specSettleFrom]
      simp only [hilt, hib, and_self, ↓reduceDIte, hseg_eq, hle_s, ↓reduceIte]
      rw [← h_i1]; exact hspec
    · by_cases hbrk : seg.start > settled ∨ seg.u_end > reading_len
      · have hbrk_b : (decide (seg.start > settled) || decide (seg.u_end > reading_len)) = true := by
          cases hbrk with
          | inl h => simp [h]
          | inr h => simp [h]
        have hbody : settle__loop0_body segs seg_count reading_len um cm wm mo settled i =
            .ok (1, none, settled, i) := by
          unfold settle__loop0_body; dsimp only
          rw [aget_ok_val segs i.toNat hib, ebind_ok, hseg_eq]
          simp [hle_s, hbrk_b, pure, Except.pure]
        have hres : settle__loop0 segs seg_count reading_len um cm wm mo settled i = .ok (none, settled, i) := by
          rw [settle__loop0]
          simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            settle__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        refine ⟨settled, i, hres, ?_⟩
        rw [specSettleFrom]
        simp [hilt, hib, hseg_eq, hle_s, hbrk]
      · have hbrk_b : (decide (seg.start > settled) || decide (seg.u_end > reading_len)) = false := by
          have h1 : ¬ (seg.start > settled) := fun h => hbrk (Or.inl h)
          have h2 : ¬ (seg.u_end > reading_len) := fun h => hbrk (Or.inr h)
          simp [h1, h2]
        have hend_le : seg.u_end.toNat ≤ reading_len.toNat := by
          have : ¬ (reading_len.toNat < seg.u_end.toNat) := fun h => hbrk (Or.inr (UInt16.lt_iff_toNat_lt.mpr h))
          omega
        have htail_to : (reading_len - seg.u_end).toNat = reading_len.toNat - seg.u_end.toNat := u16_sub_toNat hend_le
        let bit := UInt64.ofNat ((2 ^ i.toNat) % 18446744073709551616)
        have hshl := shl_u64_one i.toNat (by omega)
        have ht4 : decide ((reading_len - seg.u_end) ≥ (4 : UInt16)) = decide (reading_len.toNat - seg.u_end.toNat ≥ 4) := by
          simp only [ge_iff_le, UInt16.le_iff_toNat_le, htail_to]; rfl
        have ht8 : decide ((reading_len - seg.u_end) ≥ (8 : UInt16)) = decide (reading_len.toNat - seg.u_end.toNat ≥ 8) := by
          simp only [ge_iff_le, UInt16.le_iff_toNat_le, htail_to]; rfl
        by_cases hcond : reading_len.toNat - seg.u_end.toNat ≥ 4 ∧ (um &&& bit) ≠ 0 ∧ ((cm &&& bit) ≠ 0 ∨ mo = true ∨ ((wm &&& bit) = 0 ∧ reading_len.toNat - seg.u_end.toNat ≥ 8))
        · have hcond_b : ((decide ((reading_len - seg.u_end) ≥ (4 : UInt16)) && decide ((um &&& bit) ≠ 0)) &&
              ((decide ((cm &&& bit) ≠ 0) || mo) || (decide ((wm &&& bit) = 0) && decide ((reading_len - seg.u_end) ≥ (8 : UInt16))))) = true := by
            rw [ht4, ht8]
            obtain ⟨c1, c2, c3⟩ := hcond
            rcases c3 with c3 | c3 | ⟨c3, c4⟩ <;> simp [*]
          have hbody : settle__loop0_body segs seg_count reading_len um cm wm mo settled i =
              .ok (0, none, seg.u_end, i + 1) := by
            unfold settle__loop0_body; dsimp only
            rw [aget_ok_val segs i.toNat hib, ebind_ok, hseg_eq]
            simp only [hle_s, decide_false, Bool.false_eq_true, ↓reduceIte, hbrk_b,
              u16_sub_ok hend_le, hshl, bind, Except.bind, pure, Except.pure]
            have hcb : ((decide (4 ≤ reading_len - seg.u_end) && decide ((um &&& bit) ≠ 0)) &&
                ((decide ((cm &&& bit) ≠ 0) || mo) || (decide ((wm &&& bit) = 0) && decide (8 ≤ reading_len - seg.u_end)))) = true := hcond_b
            simp only [show UInt64.ofNat (2 ^ i.toNat % 18446744073709551616) = bit from rfl, hcb, ↓reduceIte, u32_add_ok h_iadd]
          have hdec : settle__loop0_m segs seg_count reading_len um cm wm mo seg.u_end (i + 1) <
                      settle__loop0_m segs seg_count reading_len um cm wm mo settled i := by
            unfold settle__loop0_m settle__loop0_measure; simp only [pure, Except.pure]; rw [h_i1]; omega
          have hstep : settle__loop0 segs seg_count reading_len um cm wm mo settled i =
              settle__loop0 segs seg_count reading_len um cm wm mo seg.u_end (i + 1) := by
            rw [settle__loop0]
            simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              settle__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
              hstrict, hdec, ↓reduceDIte]
            rfl
          obtain ⟨res, i', hok, hspec⟩ := ih seg.u_end (i + 1) (by omega) (by omega)
          refine ⟨res, i', by rw [hstep, hok], ?_⟩
          rw [specSettleFrom]
          simp [hilt, hib, hseg_eq, hle_s, hbrk,
            show UInt64.ofNat (2 ^ i.toNat % 18446744073709551616) = bit from rfl, hcond]
          rw [← h_i1]
          exact hspec
        · have hcond_b : ((decide ((reading_len - seg.u_end) ≥ (4 : UInt16)) && decide ((um &&& bit) ≠ 0)) &&
              ((decide ((cm &&& bit) ≠ 0) || mo) || (decide ((wm &&& bit) = 0) && decide ((reading_len - seg.u_end) ≥ (8 : UInt16))))) = false := by
            rw [ht4, ht8]
            by_cases c1 : reading_len.toNat - seg.u_end.toNat ≥ 4
            · by_cases c2 : (um &&& bit) ≠ 0
              · have hc3 : ¬ ((cm &&& bit) ≠ 0 ∨ mo = true ∨ ((wm &&& bit) = 0 ∧ reading_len.toNat - seg.u_end.toNat ≥ 8)) :=
                  fun h => hcond ⟨c1, c2, h⟩
                have d1 : ¬ ((cm &&& bit) ≠ 0) := fun h => hc3 (Or.inl h)
                have d2 : mo = false := by
                  cases hm : mo with
                  | false => rfl
                  | true => exact absurd (Or.inr (Or.inl hm)) hc3
                have d3 : ¬ ((wm &&& bit) = 0 ∧ reading_len.toNat - seg.u_end.toNat ≥ 8) :=
                  fun h => hc3 (Or.inr (Or.inr h))
                by_cases hd : (wm &&& bit) = 0
                · have ht : ¬ (reading_len.toNat - seg.u_end.toNat ≥ 8) := fun h => d3 ⟨hd, h⟩
                  simp [c1, c2, d1, d2, hd, ht]
                · simp [c1, c2, d1, d2, hd]
              · simp [c1, c2]
            · simp [c1]
          have hbody : settle__loop0_body segs seg_count reading_len um cm wm mo settled i =
              .ok (1, none, settled, i) := by
            unfold settle__loop0_body; dsimp only
            rw [aget_ok_val segs i.toNat hib, ebind_ok, hseg_eq]
            simp only [hle_s, decide_false, Bool.false_eq_true, ↓reduceIte, hbrk_b,
              u16_sub_ok hend_le, hshl, bind, Except.bind, pure, Except.pure]
            have hcb : ((decide (4 ≤ reading_len - seg.u_end) && decide ((um &&& bit) ≠ 0)) &&
                ((decide ((cm &&& bit) ≠ 0) || mo) || (decide ((wm &&& bit) = 0) && decide (8 ≤ reading_len - seg.u_end)))) = false := hcond_b
            simp only [show UInt64.ofNat (2 ^ i.toNat % 18446744073709551616) = bit from rfl, hcb, Bool.false_eq_true, ↓reduceIte]
          have hres : settle__loop0 segs seg_count reading_len um cm wm mo settled i = .ok (none, settled, i) := by
            rw [settle__loop0]
            simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              settle__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
            rfl
          refine ⟨settled, i, hres, ?_⟩
          rw [specSettleFrom]
          simp only [hilt, hib, and_self, ↓reduceDIte, hseg_eq, hle_s, ↓reduceIte, hbrk,
            show UInt64.ofNat (2 ^ i.toNat % 18446744073709551616) = bit from rfl, hcond]

theorem settle_monotone (segs : Array Segment) (seg_count : UInt32) (reading_len prev_settled : UInt16)
    (unchanged_mask model_covered_mask wait_for_model_mask : UInt64) (model_off : Bool)
    (hsz : segs.size ≤ MAX_SEGMENTS.toNat) :
    ∃ res : UInt16,
      settle segs seg_count reading_len prev_settled unchanged_mask model_covered_mask wait_for_model_mask model_off = .ok res ∧
      prev_settled.toNat ≤ res.toNat ∧
      (reading_len.toNat ≤ CAP_KEEP_TAIL.toNat → res = prev_settled) ∧
      (reading_len.toNat > CAP_KEEP_TAIL.toNat ∧ seg_count.toNat ≤ segs.size ∧ seg_count.toNat ≤ MAX_SEGMENTS.toNat →
        res = specSettleFrom segs seg_count.toNat reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off 0 prev_settled) ∧
      (reading_len.toNat ≤ CAP_KEEP_TAIL.toNat ∨ seg_count.toNat > segs.size ∨ seg_count.toNat > MAX_SEGMENTS.toNat →
        res = prev_settled) := by
  have hmax : MAX_SEGMENTS.toNat = 64 := rfl
  have hcap : CAP_KEEP_TAIL.toNat = 24 := rfl
  have hlen_ok := u32_len_ok (n := segs.size) (by omega)
  have hcsr := can_settle_reading_spec reading_len
  by_cases hshort : reading_len.toNat ≤ CAP_KEEP_TAIL.toNat
  · have hnotgt : ¬ (reading_len.toNat > CAP_KEEP_TAIL.toNat) := by omega
    refine ⟨prev_settled, ?_, Nat.le_refl _, fun _ => rfl, fun h => by omega, fun _ => rfl⟩
    unfold settle
    simp [hcsr, hnotgt, bind, Except.bind, pure, Except.pure]
  · have hgt_cap : reading_len.toNat > CAP_KEEP_TAIL.toNat := by omega
    by_cases hguard : seg_count.toNat > segs.size ∨ seg_count.toNat > MAX_SEGMENTS.toNat
    · refine ⟨prev_settled, ?_, Nat.le_refl _, fun h => by omega, fun h => by omega, fun _ => rfl⟩
      unfold settle
      cases hguard with
      | inl h =>
        have hgt : seg_count > UInt32.ofNat segs.size :=
          UInt32.lt_iff_toNat_lt.mpr (by rw [u32_ofNat_toNat (by omega)]; exact h)
        simp [hcsr, hgt_cap, hlen_ok, hgt, bind, Except.bind, pure, Except.pure]
      | inr h =>
        have hgt : seg_count > 64 := UInt32.lt_iff_toNat_lt.mpr (by exact h)
        simp [hcsr, hgt_cap, hlen_ok, hgt, bind, Except.bind, pure, Except.pure]
    · have hle1 : seg_count.toNat ≤ segs.size := by omega
      have hle2 : seg_count.toNat ≤ MAX_SEGMENTS.toNat := by omega
      have hngt1 : ¬ (UInt32.ofNat segs.size < seg_count) := fun h => by
        have := UInt32.lt_iff_toNat_lt.mp h; rw [u32_ofNat_toNat (by omega)] at this; omega
      have hngt2 : ¬ ((64 : UInt32) < seg_count) := fun h => by
        have := UInt32.lt_iff_toNat_lt.mp h; have : (64 : UInt32).toNat = 64 := rfl; omega
      obtain ⟨res, i', hloop, hspec⟩ :=
        settle_loop_spec segs seg_count reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off
          hle1 hle2 seg_count.toNat prev_settled 0 (by simp) (by simp)
      refine ⟨res, ?_, ?_, fun h => by omega, fun _ => hspec, fun h => by omega⟩
      · unfold settle
        simp [hcsr, hgt_cap, hlen_ok, hngt1, hngt2, hloop, bind, Except.bind, pure, Except.pure]
      · rw [hspec]
        exact specSettleFrom_mono segs seg_count.toNat reading_len unchanged_mask model_covered_mask wait_for_model_mask model_off
          seg_count.toNat 0 prev_settled (by simp)

theorem settle_ok (segs : Array Segment) (seg_count : UInt32) (reading_len prev_settled : UInt16)
    (unchanged_mask model_covered_mask wait_for_model_mask : UInt64) (model_off : Bool)
    (hsz : segs.size ≤ MAX_SEGMENTS.toNat) :
    settle_no_fault segs seg_count reading_len prev_settled unchanged_mask model_covered_mask wait_for_model_mask model_off := by
  obtain ⟨r, hr, _⟩ := settle_monotone segs seg_count reading_len prev_settled unchanged_mask model_covered_mask wait_for_model_mask model_off hsz
  unfold settle_no_fault; rw [hr]; rfl

theorem settle_ok_witness :
    ∃ (segs : Array Segment) (_ : UInt32) (_ _ : UInt16) (_ _ _ : UInt64) (_ : Bool),
      ∃ (_ : segs.size ≤ MAX_SEGMENTS.toNat),
        True :=
  ⟨#[], 0, 0, 0, 0, 0, 0, false, by decide, trivial⟩

-- ============================================================================
-- 4. commit_boundary
-- ============================================================================

private theorem specBestSettled_props (segs : Array Segment) (seg_count : Nat) (settled cutoff : UInt16)
    (hle : seg_count ≤ segs.size) :
    ∀ (rem i : Nat) (best : UInt16), seg_count - i = rem →
      (best ≠ 0 → ∃ (j : Nat) (_ : j < seg_count) (_ : j < segs.size), segs[j].u_end = best ∧ best ≤ settled ∧ best ≤ cutoff) →
      let r := specBestSettled segs seg_count settled cutoff i best
      best.toNat ≤ r.toNat ∧
      (r ≠ 0 → ∃ (j : Nat) (_ : j < seg_count) (_ : j < segs.size), segs[j].u_end = r ∧ r ≤ settled ∧ r ≤ cutoff) := by
  intro rem
  induction rem with
  | zero =>
    intro i best hrem hinv
    rw [specBestSettled]
    have hnot : ¬ (i < seg_count ∧ i < segs.size) := by omega
    simp only [hnot, ↓reduceDIte]
    exact ⟨Nat.le_refl _, hinv⟩
  | succ rem ih =>
    intro i best hrem hinv
    rw [specBestSettled]
    have hi : i < seg_count ∧ i < segs.size := ⟨by omega, by omega⟩
    simp only [hi, and_self, ↓reduceDIte]
    by_cases hc : segs[i].u_end ≤ settled ∧ segs[i].u_end ≤ cutoff ∧ segs[i].u_end > best
    · have hinv' : segs[i].u_end ≠ 0 → ∃ (j : Nat) (_ : j < seg_count) (_ : j < segs.size),
          segs[j].u_end = segs[i].u_end ∧ segs[i].u_end ≤ settled ∧ segs[i].u_end ≤ cutoff := by
        intro _; exact ⟨i, hi.1, hi.2, rfl, hc.1, hc.2.1⟩
      have hrec := ih (i + 1) segs[i].u_end (by omega) hinv'
      simp only [hc.1, hc.2.1, hc.2.2, and_self, ↓reduceIte]
      have hlt : best.toNat < segs[i].u_end.toNat := UInt16.lt_iff_toNat_lt.mp hc.2.2
      exact ⟨Nat.le_trans (Nat.le_of_lt hlt) hrec.1, hrec.2⟩
    · simp only [hc, ↓reduceIte]
      exact ih (i + 1) best (by omega) hinv

private theorem commit_loop_done (segs : Array Segment) (seg_count : UInt32) (settled cutoff best : UInt16) (i : UInt32)
    (h : ¬ (i < seg_count)) :
    commit_boundary__loop0 segs seg_count settled cutoff best i = .ok (none, best, i) := by
  rw [commit_boundary__loop0]
  simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem commit_loop_spec (segs : Array Segment) (seg_count : UInt32) (settled cutoff : UInt16)
    (hsc_le : seg_count.toNat ≤ segs.size)
    (hmax : segs.size ≤ MAX_SEGMENTS.toNat) :
    ∀ (rem : Nat) (best : UInt16) (i : UInt32),
      seg_count.toNat - i.toNat = rem → i.toNat ≤ seg_count.toNat →
      ∃ (res : UInt16) (i' : UInt32),
        commit_boundary__loop0 segs seg_count settled cutoff best i = .ok (none, res, i') ∧
        res = specBestSettled segs seg_count.toNat settled cutoff i.toNat best := by
  intro rem
  induction rem with
  | zero =>
    intro best i hrem hle
    have hge : ¬ (i < seg_count) := by intro h; have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨best, i, commit_loop_done segs seg_count settled cutoff best i hge, ?_⟩
    rw [specBestSettled]
    have hnot : ¬ (i.toNat < seg_count.toNat ∧ i.toNat < segs.size) := by omega
    simp [hnot]
  | succ rem ih =>
    intro best i hrem hle
    have hilt : i.toNat < seg_count.toNat := by omega
    have hi : i < seg_count := UInt32.lt_iff_toNat_lt.mpr hilt
    have hib : i.toNat < segs.size := by omega
    have hmaxs : MAX_SEGMENTS.toNat = 64 := rfl
    have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
    have hnonneg : ¬ ((seg_count.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((seg_count.toNat : Int) - ((i + 1).toNat : Int) < (seg_count.toNat : Int) - (i.toNat : Int)) := by
      rw [h_i1]; omega
    let e := segs[i.toNat].u_end
    let best' := if e ≤ settled ∧ e ≤ cutoff ∧ e > best then e else best
    have hbody : commit_boundary__loop0_body segs seg_count settled cutoff best i =
        .ok (0, none, best', i + 1) := by
      unfold commit_boundary__loop0_body; dsimp only
      rw [aget_ok_val segs i.toNat hib, ebind_ok]
      by_cases hc : e ≤ settled ∧ e ≤ cutoff ∧ e > best
      · simp [show segs[i.toNat].u_end = e from rfl, hc.1, hc.2.1, hc.2.2, best',
          u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
      · have hcf : ((decide (e ≤ settled) && decide (e ≤ cutoff)) && decide (e > best)) = false := by
          by_cases c1 : e ≤ settled
          · by_cases c2 : e ≤ cutoff
            · have c3 : ¬ (e > best) := fun h => hc ⟨c1, c2, h⟩
              simp [c1, c2, c3]
            · simp [c1, c2]
          · simp [c1]
        simp [show segs[i.toNat].u_end = e from rfl, hcf, hc, best',
          u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
    have hdec : commit_boundary__loop0_m segs seg_count settled cutoff best' (i + 1) <
                commit_boundary__loop0_m segs seg_count settled cutoff best i := by
      unfold commit_boundary__loop0_m commit_boundary__loop0_measure; simp only [pure, Except.pure]; rw [h_i1]; omega
    have hstep : commit_boundary__loop0 segs seg_count settled cutoff best i =
        commit_boundary__loop0 segs seg_count settled cutoff best' (i + 1) := by
      rw [commit_boundary__loop0]
      simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        commit_boundary__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
        hstrict, hdec, ↓reduceDIte]
    obtain ⟨res, i', hok, hspec⟩ := ih best' (i + 1) (by omega) (by omega)
    refine ⟨res, i', by rw [hstep, hok], ?_⟩
    rw [specBestSettled]
    simp only [hilt, hib, and_self, ↓reduceDIte]
    rw [← h_i1]; exact hspec

theorem commit_boundary_settled (segs : Array Segment) (seg_count : UInt32) (reading_len settled : UInt16)
    (hsz : segs.size ≤ MAX_SEGMENTS.toNat) :
    ∃ res : UInt16,
      commit_boundary segs seg_count reading_len settled = .ok res ∧
      res = specCommitBoundary segs seg_count reading_len settled ∧
      (res ≠ 0 → ∃ (j : Nat) (_ : j < seg_count.toNat) (_ : j < segs.size), segs[j].u_end = res) ∧
      (reading_len.toNat ≤ 40 → res = 0) ∧
      (reading_len.toNat < 48 → res ≠ 0 → res.toNat ≤ settled.toNat ∧ res.toNat ≤ reading_len.toNat - 24) := by
  have hmax : MAX_SEGMENTS.toNat = 64 := rfl
  have hlen_ok := u32_len_ok (n := segs.size) (by omega)
  by_cases hguard : seg_count.toNat = 0 ∨ seg_count.toNat > segs.size ∨ reading_len.toNat ≤ 40
  · refine ⟨0, ?_, ?_, fun h => absurd rfl h, fun _ => rfl, fun _ h => absurd rfl h⟩
    · unfold commit_boundary
      rcases hguard with h0 | hgt | hle
      · have hs0 : seg_count = 0 := u32_eq h0
        simp [hs0, bind, Except.bind, pure, Except.pure]
      · by_cases hs0 : seg_count = 0
        · simp [hs0, bind, Except.bind, pure, Except.pure]
        · have hgt_u : seg_count > UInt32.ofNat segs.size :=
            UInt32.lt_iff_toNat_lt.mpr (by rw [u32_ofNat_toNat (by omega)]; exact hgt)
          simp [hs0, hlen_ok, hgt_u, bind, Except.bind, pure, Except.pure]
      · have hle_u : reading_len ≤ 40 := UInt16.le_iff_toNat_le.mpr hle
        by_cases hs0 : seg_count = 0
        · simp [hs0, hle_u, bind, Except.bind, pure, Except.pure]
        · simp [hs0, hlen_ok, hle_u, bind, Except.bind, pure, Except.pure]
    · unfold specCommitBoundary; simp [hguard]
  · have hsc_pos : seg_count.toNat > 0 := by omega
    have hsc_le : seg_count.toNat ≤ segs.size := by omega
    have hrl_gt40 : reading_len.toNat > 40 := by omega
    have hs0 : ¬ (seg_count = 0) := fun h => by have := congrArg UInt32.toNat h; simp at this; omega
    have hngt : ¬ (UInt32.ofNat segs.size < seg_count) := fun h => by
      have := UInt32.lt_iff_toNat_lt.mp h; rw [u32_ofNat_toNat (by omega)] at this; omega
    have hnle40 : ¬ (reading_len ≤ 40) := fun h => by
      have := UInt16.le_iff_toNat_le.mp h; have : (40 : UInt16).toNat = 40 := rfl; omega
    have h24_le : (24 : UInt16).toNat ≤ reading_len.toNat := by have : (24 : UInt16).toNat = 24 := rfl; omega
    have hcut_eq : reading_len - 24 = UInt16.ofNat (reading_len.toNat - 24) := by
      apply UInt16.toNat_inj.mp
      rw [u16_sub_toNat h24_le, u16_ofNat_toNat (by have := UInt16.toNat_lt reading_len; omega)]
      rfl
    obtain ⟨best, i', hloop, hbest_eq_raw⟩ :=
      commit_loop_spec segs seg_count settled (reading_len - 24) hsc_le hsz seg_count.toNat 0 0 (by simp) (by simp)
    have hbest_eq : best = specBestSettled segs seg_count.toNat settled (reading_len - 24) 0 0 := hbest_eq_raw
    have hbp := specBestSettled_props segs seg_count.toNat settled (reading_len - 24) hsc_le seg_count.toNat 0 0
      (by simp) (fun h => absurd rfl h)
    have h0b : 0 < segs.size := by omega
    by_cases hbest_pos : (0 : UInt16) < best
    · have hbest_nz : best ≠ 0 := by
        intro h; rw [h] at hbest_pos; exact absurd hbest_pos (by decide)
      have hfrom := hbp.2 (by rw [← hbest_eq]; exact hbest_nz)
      rw [← hbest_eq] at hfrom
      obtain ⟨j, hj, hj', hjeq, hjs, hjc⟩ := hfrom
      refine ⟨best, ?_, ?_, fun _ => ⟨j, hj, hj', hjeq⟩, fun h => by omega, ?_⟩
      · unfold commit_boundary
        simp [hs0, hlen_ok, hngt, hnle40, u16_sub_ok h24_le, hloop, hbest_pos,
          bind, Except.bind, pure, Except.pure]
      · unfold specCommitBoundary
        simp only [hguard, ↓reduceDIte, ← hcut_eq, ← hbest_eq, hbest_pos, ↓reduceIte]
      · intro _ _
        have h1 := UInt16.le_iff_toNat_le.mp hjs
        have h2 := UInt16.le_iff_toNat_le.mp hjc
        rw [u16_sub_toNat h24_le] at h2
        have : (24 : UInt16).toNat = 24 := rfl
        exact ⟨h1, by omega⟩
    · have hag0 : raven_aget segs (0 : Int) = .ok segs[0] := aget_ok_val segs 0 h0b
      by_cases hhard : reading_len.toNat ≥ 48 ∧ segs[0].u_end ≤ reading_len
      · have hge48 : (48 : UInt16) ≤ reading_len := UInt16.le_iff_toNat_le.mpr hhard.1
        refine ⟨segs[0].u_end, ?_, ?_, fun _ => ⟨0, hsc_pos, h0b, rfl⟩, fun h => by omega, fun h _ => by omega⟩
        · unfold commit_boundary
          have h0n : (0 : UInt32).toNat = 0 := rfl
          simp [hs0, hlen_ok, hngt, hnle40, u16_sub_ok h24_le, hloop, hbest_pos,
            hge48, h0n, hag0, hhard.2, bind, Except.bind, pure, Except.pure]
        · unfold specCommitBoundary
          simp only [hguard, ↓reduceDIte, ← hcut_eq, ← hbest_eq, hbest_pos, ↓reduceIte, hhard.1, hhard.2, and_self]
      · refine ⟨0, ?_, ?_, fun h => absurd rfl h, fun _ => rfl, fun _ h => absurd rfl h⟩
        · unfold commit_boundary
          have h0n : (0 : UInt32).toNat = 0 := rfl
          by_cases h48 : (48 : UInt16) ≤ reading_len
          · have hnot : ¬ (segs[0].u_end ≤ reading_len) := fun h => hhard ⟨UInt16.le_iff_toNat_le.mp h48, h⟩
            simp [hs0, hlen_ok, hngt, hnle40, u16_sub_ok h24_le, hloop, hbest_pos,
              h48, h0n, hag0, hnot, bind, Except.bind, pure, Except.pure]
          · simp [hs0, hlen_ok, hngt, hnle40, u16_sub_ok h24_le, hloop, hbest_pos,
              h48, bind, Except.bind, pure, Except.pure]
        · unfold specCommitBoundary
          simp only [hguard, ↓reduceDIte, ← hcut_eq, ← hbest_eq, hbest_pos, ↓reduceIte, hhard]

theorem commit_boundary_ok (segs : Array Segment) (seg_count : UInt32) (reading_len settled : UInt16)
    (hsz : segs.size ≤ MAX_SEGMENTS.toNat) :
    commit_boundary_no_fault segs seg_count reading_len settled := by
  obtain ⟨r, hr, _⟩ := commit_boundary_settled segs seg_count reading_len settled hsz
  unfold commit_boundary_no_fault; rw [hr]; rfl

theorem commit_boundary_ok_witness :
    ∃ (segs : Array Segment) (_ : UInt32) (_ _ : UInt16),
      ∃ (_ : segs.size ≤ MAX_SEGMENTS.toNat),
        True :=
  ⟨#[], 0, 0, 0, by decide, trivial⟩

-- ============================================================================
-- 5. resize
-- ============================================================================

theorem resize_bounds (segs : Array Segment) (seg_count seg_idx : UInt32) (delta : Int16) (reading_len : UInt16)
    (hsz : segs.size ≤ MAX_SEGMENTS.toNat) :
    ∃ r : Resize_Result,
      resize segs seg_count seg_idx delta reading_len = .ok r ∧
      (r.ok = true ↔
        seg_count.toNat ≤ segs.size ∧ seg_idx.toNat < seg_count.toNat ∧
        ∃ (hb : seg_idx.toNat < segs.size),
          (segs[seg_idx.toNat].start.toNat : Int) < (segs[seg_idx.toNat].u_end.toNat : Int) + delta.toInt ∧
          (segs[seg_idx.toNat].u_end.toNat : Int) + delta.toInt ≤ (reading_len.toNat : Int)) ∧
      (r.ok = true →
        ∃ (hb : seg_idx.toNat < segs.size),
          r.start = segs[seg_idx.toNat].start ∧
          r.start.toNat < r.new_end.toNat ∧
          r.new_end.toNat ≤ reading_len.toNat ∧
          (r.new_end.toNat : Int) = (segs[seg_idx.toNat].u_end.toNat : Int) + delta.toInt) := by
  have hmax : MAX_SEGMENTS.toNat = 64 := rfl
  have hlen_ok := u32_len_ok (n := segs.size) (by omega)
  by_cases hguard : seg_count.toNat > segs.size ∨ seg_idx.toNat ≥ seg_count.toNat
  · refine ⟨{ start := 0, new_end := 0, ok := false }, ?_, ?_, fun h => by cases h⟩
    · unfold resize
      cases hguard with
      | inl h =>
        have hgt : seg_count > UInt32.ofNat segs.size :=
          UInt32.lt_iff_toNat_lt.mpr (by rw [u32_ofNat_toNat (by omega)]; exact h)
        simp [hlen_ok, hgt, bind, Except.bind, pure, Except.pure]
      | inr h =>
        have hge : seg_idx ≥ seg_count := UInt32.le_iff_toNat_le.mpr h
        simp [hlen_ok, hge, bind, Except.bind, pure, Except.pure]
    · constructor
      · intro h; cases h
      · intro h; omega
  · have hsc_le : seg_count.toNat ≤ segs.size := by omega
    have hsi_lt : seg_idx.toNat < seg_count.toNat := by omega
    have hib : seg_idx.toNat < segs.size := by omega
    have hngt : ¬ (UInt32.ofNat segs.size < seg_count) := fun h => by
      have := UInt32.lt_iff_toNat_lt.mp h; rw [u32_ofNat_toNat (by omega)] at this; omega
    have hnge : ¬ (seg_count ≤ seg_idx) := fun h => by
      have := UInt32.le_iff_toNat_le.mp h; omega
    let seg := segs[seg_idx.toNat]
    have hseg_eq : segs[seg_idx.toNat] = seg := rfl
    have he_lt := UInt16.toNat_lt seg.u_end
    have hs_lt := UInt16.toNat_lt seg.start
    have hr_lt := UInt16.toNat_lt reading_len
    have hd_lo : (-32768 : Int) ≤ delta.toInt := delta.le_toInt
    have hd_hi : delta.toInt ≤ 32767 := delta.toInt_le
    have he_i32 : (raven_ofint_i32 (seg.u_end.toNat : Int)).toInt = (seg.u_end.toNat : Int) :=
      i32_ofInt_toInt (by omega) (by omega)
    have hd_i32 : (raven_ofint_i32 delta.toInt).toInt = delta.toInt :=
      i32_ofInt_toInt (by omega) (by omega)
    have hs_i32 : (raven_ofint_i32 (seg.start.toNat : Int)).toInt = (seg.start.toNat : Int) :=
      i32_ofInt_toInt (by omega) (by omega)
    have hr_i32 : (raven_ofint_i32 (reading_len.toNat : Int)).toInt = (reading_len.toNat : Int) :=
      i32_ofInt_toInt (by omega) (by omega)
    have hadd := i32_add_ok
      (a := raven_ofint_i32 (seg.u_end.toNat : Int))
      (b := raven_ofint_i32 delta.toInt)
      (by rw [he_i32, hd_i32]; omega)
      (by rw [he_i32, hd_i32]; omega)
    let target := raven_ofint_i32 (seg.u_end.toNat : Int) + raven_ofint_i32 delta.toInt
    have ht_int : target.toInt = (seg.u_end.toNat : Int) + delta.toInt := by
      rw [hadd.2, he_i32, hd_i32]
    by_cases hok_range : (seg.start.toNat : Int) < (seg.u_end.toNat : Int) + delta.toInt ∧
        (seg.u_end.toNat : Int) + delta.toInt ≤ (reading_len.toNat : Int)
    · have h1 : ¬ (target ≤ raven_ofint_i32 (seg.start.toNat : Int)) := fun h => by
        have := Int32.le_iff_toInt_le.mp h; rw [ht_int, hs_i32] at this; omega
      have h2 : ¬ (raven_ofint_i32 (reading_len.toNat : Int) < target) := fun h => by
        have := Int32.lt_iff_toInt_lt.mp h; rw [ht_int, hr_i32] at this; omega
      have hnew_to : (raven_ofint_u16 target.toInt).toNat = target.toInt.toNat := by
        unfold raven_ofint_u16
        have hmod : target.toInt % (65536 : Int) = target.toInt :=
          Int.emod_eq_of_lt (by omega) (by omega)
        rw [hmod, u16_ofNat_toNat (by omega)]
      refine ⟨{ start := seg.start, new_end := raven_ofint_u16 target.toInt, ok := true }, ?_, ?_, ?_⟩
      · unfold resize
        simp [hlen_ok, hngt, hnge, aget_ok_val segs seg_idx.toNat hib, hseg_eq, hadd.1,
          show raven_ofint_i32 (seg.u_end.toNat : Int) + raven_ofint_i32 delta.toInt = target from rfl,
          h1, h2, bind, Except.bind, pure, Except.pure]
      · constructor
        · intro _; exact ⟨hsc_le, hsi_lt, hib, hok_range.1, hok_range.2⟩
        · intro _; rfl
      · intro _
        refine ⟨hib, rfl, ?_, ?_, ?_⟩
        · dsimp only; rw [hnew_to]; omega
        · dsimp only; rw [hnew_to]; omega
        · dsimp only; rw [hnew_to, Int.ofNat_toNat, Int.max_eq_left (by omega)]; exact ht_int
    · have hor : target ≤ raven_ofint_i32 (seg.start.toNat : Int) ∨ raven_ofint_i32 (reading_len.toNat : Int) < target := by
        by_cases h1 : (seg.u_end.toNat : Int) + delta.toInt ≤ (seg.start.toNat : Int)
        · exact Or.inl (Int32.le_iff_toInt_le.mpr (by rw [ht_int, hs_i32]; exact h1))
        · exact Or.inr (Int32.lt_iff_toInt_lt.mpr (by rw [ht_int, hr_i32]; omega))
      refine ⟨{ start := seg.start, new_end := seg.u_end, ok := false }, ?_, ?_, fun h => by cases h⟩
      · unfold resize
        cases hor with
        | inl h =>
          simp [hlen_ok, hngt, hnge, aget_ok_val segs seg_idx.toNat hib, hseg_eq, hadd.1,
            show raven_ofint_i32 (seg.u_end.toNat : Int) + raven_ofint_i32 delta.toInt = target from rfl,
            h, bind, Except.bind, pure, Except.pure]
        | inr h =>
          simp [hlen_ok, hngt, hnge, aget_ok_val segs seg_idx.toNat hib, hseg_eq, hadd.1,
            show raven_ofint_i32 (seg.u_end.toNat : Int) + raven_ofint_i32 delta.toInt = target from rfl,
            h, bind, Except.bind, pure, Except.pure]
      · constructor
        · intro h; cases h
        · intro ⟨_, _, _, hc1, hc2⟩; exact absurd ⟨hc1, hc2⟩ hok_range

theorem resize_ok (segs : Array Segment) (seg_count seg_idx : UInt32) (delta : Int16) (reading_len : UInt16)
    (hsz : segs.size ≤ MAX_SEGMENTS.toNat) :
    resize_no_fault segs seg_count seg_idx delta reading_len := by
  obtain ⟨r, hr, _⟩ := resize_bounds segs seg_count seg_idx delta reading_len hsz
  unfold resize_no_fault; rw [hr]; rfl

theorem resize_ok_witness :
    ∃ (segs : Array Segment) (_ _ : UInt32) (_ : Int16) (_ : UInt16),
      ∃ (_ : segs.size ≤ MAX_SEGMENTS.toNat),
        True :=
  ⟨#[], 0, 0, 0, 0, by decide, trivial⟩

-- ============================================================================
-- 6. Long-reading chunk boundary classification & selection
-- ============================================================================

/-- Independent predicate for protected ASCII codepoints (0x21..=0x7E: digits, Latin, ASCII symbols). -/
def specProtectedCodepoint (r : UInt32) : Bool :=
  decide (33 ≤ r.toNat ∧ r.toNat ≤ 126)

/-- Independent predicate for sentence-ending punctuation. -/
def specSentenceEndCodepoint (r : UInt32) : Bool :=
  decide (r.toNat = 0x3002 ∨ r.toNat = 0xFF61 ∨ r.toNat = 0xFF01 ∨ r.toNat = 0xFF1F ∨
          r.toNat = 0x21 ∨ r.toNat = 0x3F ∨ r.toNat = 0x0A ∨ r.toNat = 0x0D)

/-- Independent predicate for closing quotes/brackets attached to sentence ends. -/
def specClosingQuoteCodepoint (r : UInt32) : Bool :=
  decide (r.toNat = 0x300D ∨ r.toNat = 0x300F ∨ r.toNat = 0xFF09 ∨ r.toNat = 0x3011 ∨
          r.toNat = 0x3009 ∨ r.toNat = 0x300B ∨ r.toNat = 0x3015 ∨ r.toNat = 0xFF5D ∨
          r.toNat = 0x201D ∨ r.toNat = 0x2019)

/-- Independent predicate for clause-level punctuation and spaces. -/
def specClausePunctCodepoint (r : UInt32) : Bool :=
  decide (r.toNat = 0x3001 ∨ r.toNat = 0xFF64 ∨ r.toNat = 0xFF0C ∨ r.toNat = 0xFF1B ∨
          r.toNat = 0xFF1A ∨ r.toNat = 0x3000 ∨ r.toNat = 0x20 ∨ r.toNat = 0x2C ∨ r.toNat = 0x3B)

/-- Independent predicate: splitting `runes` at `cut` is in-bounds and does not split a protected run. -/
def specSafeCut (runes : Array UInt32) (cut : Nat) : Prop :=
  ∃ (h1 : 0 < cut) (h2 : cut < runes.size),
    ¬ (specProtectedCodepoint (runes[cut - 1]'(by omega)) = true ∧
       specProtectedCodepoint (runes[cut]'h2) = true)

private def specSafeCutBool (runes : Array UInt32) (cut : Nat) : Bool :=
  if h : 0 < cut ∧ cut < runes.size then
    !(specProtectedCodepoint (runes[cut - 1]'(by omega)) && specProtectedCodepoint (runes[cut]'(h.2)))
  else
    false

private theorem specSafeCutBool_iff (runes : Array UInt32) (cut : Nat) :
    specSafeCutBool runes cut = true ↔ specSafeCut runes cut := by
  unfold specSafeCutBool specSafeCut
  split
  · next h =>
    constructor
    · intro hb
      refine ⟨h.1, h.2, ?_⟩
      intro ⟨hp1, hp2⟩; simp [hp1, hp2] at hb
    · intro ⟨_, _, hnp⟩
      cases h1 : specProtectedCodepoint (runes[cut - 1]'(by omega)) <;>
      cases h2 : specProtectedCodepoint (runes[cut]'h.2) <;> simp_all
  · next h =>
    constructor
    · intro hb; cases hb
    · intro ⟨h1, h2, _⟩; exact absurd ⟨h1, h2⟩ h

theorem is_protected_codepoint_spec (r : UInt32) :
    is_protected_codepoint r = .ok (specProtectedCodepoint r) := by
  unfold is_protected_codepoint specProtectedCodepoint
  simp only [pure, Except.pure, Except.ok.injEq]
  have h1 : (decide (r ≥ (33 : UInt32))) = decide (33 ≤ r.toNat) := by
    apply Bool.eq_iff_iff.mpr
    simp only [decide_eq_true_eq, ge_iff_le, UInt32.le_iff_toNat_le]
    rfl
  have h2 : (decide (r ≤ (126 : UInt32))) = decide (r.toNat ≤ 126) := by
    apply Bool.eq_iff_iff.mpr
    simp only [decide_eq_true_eq, UInt32.le_iff_toNat_le]
    rfl
  rw [h1, h2]
  apply Bool.eq_iff_iff.mpr
  simp [Bool.and_eq_true]

theorem is_protected_codepoint_ok (r : UInt32) :
    is_protected_codepoint_no_fault r := by
  unfold is_protected_codepoint_no_fault
  rw [is_protected_codepoint_spec]
  rfl

private theorem u32_eq_const_iff (r : UInt32) (k : Nat) (hk : k < 4294967296) :
    (r = UInt32.ofNat k) ↔ r.toNat = k := by
  constructor
  · intro h; subst h; exact u32_ofNat_toNat hk
  · intro h; exact u32_eq (by rw [h, u32_ofNat_toNat hk])

theorem is_sentence_end_codepoint_spec (r : UInt32) :
    is_sentence_end_codepoint r = .ok (specSentenceEndCodepoint r) := by
  unfold is_sentence_end_codepoint specSentenceEndCodepoint
  simp only [pure, Except.pure, Except.ok.injEq]
  apply Bool.eq_iff_iff.mpr
  simp only [Bool.or_eq_true, decide_eq_true_eq]
  have h1 : (r = (12290 : UInt32)) ↔ r.toNat = 0x3002 := u32_eq_const_iff r 0x3002 (by decide)
  have h2 : (r = (65377 : UInt32)) ↔ r.toNat = 0xFF61 := u32_eq_const_iff r 0xFF61 (by decide)
  have h3 : (r = (65281 : UInt32)) ↔ r.toNat = 0xFF01 := u32_eq_const_iff r 0xFF01 (by decide)
  have h4 : (r = (65311 : UInt32)) ↔ r.toNat = 0xFF1F := u32_eq_const_iff r 0xFF1F (by decide)
  have h5 : (r = (33 : UInt32)) ↔ r.toNat = 0x21 := u32_eq_const_iff r 0x21 (by decide)
  have h6 : (r = (63 : UInt32)) ↔ r.toNat = 0x3F := u32_eq_const_iff r 0x3F (by decide)
  have h7 : (r = (10 : UInt32)) ↔ r.toNat = 0x0A := u32_eq_const_iff r 0x0A (by decide)
  have h8 : (r = (13 : UInt32)) ↔ r.toNat = 0x0D := u32_eq_const_iff r 0x0D (by decide)
  rw [h1, h2, h3, h4, h5, h6, h7, h8]
  simp [or_assoc]

theorem is_sentence_end_codepoint_ok (r : UInt32) :
    is_sentence_end_codepoint_no_fault r := by
  unfold is_sentence_end_codepoint_no_fault
  rw [is_sentence_end_codepoint_spec]
  rfl

theorem is_closing_quote_codepoint_spec (r : UInt32) :
    is_closing_quote_codepoint r = .ok (specClosingQuoteCodepoint r) := by
  unfold is_closing_quote_codepoint specClosingQuoteCodepoint
  simp only [pure, Except.pure, Except.ok.injEq]
  apply Bool.eq_iff_iff.mpr
  simp only [Bool.or_eq_true, decide_eq_true_eq]
  have h1 : (r = (12301 : UInt32)) ↔ r.toNat = 0x300D := u32_eq_const_iff r 0x300D (by decide)
  have h2 : (r = (12303 : UInt32)) ↔ r.toNat = 0x300F := u32_eq_const_iff r 0x300F (by decide)
  have h3 : (r = (65289 : UInt32)) ↔ r.toNat = 0xFF09 := u32_eq_const_iff r 0xFF09 (by decide)
  have h4 : (r = (12305 : UInt32)) ↔ r.toNat = 0x3011 := u32_eq_const_iff r 0x3011 (by decide)
  have h5 : (r = (12297 : UInt32)) ↔ r.toNat = 0x3009 := u32_eq_const_iff r 0x3009 (by decide)
  have h6 : (r = (12299 : UInt32)) ↔ r.toNat = 0x300B := u32_eq_const_iff r 0x300B (by decide)
  have h7 : (r = (12309 : UInt32)) ↔ r.toNat = 0x3015 := u32_eq_const_iff r 0x3015 (by decide)
  have h8 : (r = (65373 : UInt32)) ↔ r.toNat = 0xFF5D := u32_eq_const_iff r 0xFF5D (by decide)
  have h9 : (r = (8221 : UInt32)) ↔ r.toNat = 0x201D := u32_eq_const_iff r 0x201D (by decide)
  have h10 : (r = (8217 : UInt32)) ↔ r.toNat = 0x2019 := u32_eq_const_iff r 0x2019 (by decide)
  rw [h1, h2, h3, h4, h5, h6, h7, h8, h9, h10]
  simp [or_assoc]

theorem is_closing_quote_codepoint_ok (r : UInt32) :
    is_closing_quote_codepoint_no_fault r := by
  unfold is_closing_quote_codepoint_no_fault
  rw [is_closing_quote_codepoint_spec]
  rfl

theorem is_clause_punct_codepoint_spec (r : UInt32) :
    is_clause_punct_codepoint r = .ok (specClausePunctCodepoint r) := by
  unfold is_clause_punct_codepoint specClausePunctCodepoint
  simp only [pure, Except.pure, Except.ok.injEq]
  apply Bool.eq_iff_iff.mpr
  simp only [Bool.or_eq_true, decide_eq_true_eq]
  have h1 : (r = (12289 : UInt32)) ↔ r.toNat = 0x3001 := u32_eq_const_iff r 0x3001 (by decide)
  have h2 : (r = (65380 : UInt32)) ↔ r.toNat = 0xFF64 := u32_eq_const_iff r 0xFF64 (by decide)
  have h3 : (r = (65292 : UInt32)) ↔ r.toNat = 0xFF0C := u32_eq_const_iff r 0xFF0C (by decide)
  have h4 : (r = (65307 : UInt32)) ↔ r.toNat = 0xFF1B := u32_eq_const_iff r 0xFF1B (by decide)
  have h5 : (r = (65306 : UInt32)) ↔ r.toNat = 0xFF1A := u32_eq_const_iff r 0xFF1A (by decide)
  have h6 : (r = (12288 : UInt32)) ↔ r.toNat = 0x3000 := u32_eq_const_iff r 0x3000 (by decide)
  have h7 : (r = (32 : UInt32)) ↔ r.toNat = 0x20 := u32_eq_const_iff r 0x20 (by decide)
  have h8 : (r = (44 : UInt32)) ↔ r.toNat = 0x2C := u32_eq_const_iff r 0x2C (by decide)
  have h9 : (r = (59 : UInt32)) ↔ r.toNat = 0x3B := u32_eq_const_iff r 0x3B (by decide)
  rw [h1, h2, h3, h4, h5, h6, h7, h8, h9]
  simp [or_assoc]

theorem is_clause_punct_codepoint_ok (r : UInt32) :
    is_clause_punct_codepoint_no_fault r := by
  unfold is_clause_punct_codepoint_no_fault
  rw [is_clause_punct_codepoint_spec]
  rfl

theorem is_safe_chunk_cut_spec (runes : Array UInt32) (cut : UInt32)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat) :
    is_safe_chunk_cut runes cut = .ok (specSafeCutBool runes cut.toNat) := by
  have hml : MAX_LONG_RUNES.toNat = 1048576 := rfl
  let n : UInt32 := UInt32.ofNat runes.size
  have hn_ok : raven_len_u32 runes.size = .ok n := u32_len_ok (n := runes.size) (by omega)
  have hn_to : n.toNat = runes.size := u32_ofNat_toNat (by omega)
  by_cases hbound : 0 < cut.toNat ∧ cut.toNat < runes.size
  · have hnz : ¬ (cut = 0) := by
      intro h; have := congrArg UInt32.toNat h
      have : (0 : UInt32).toNat = 0 := rfl; omega
    have hlt : ¬ (cut ≥ n) := by
      intro h; have := UInt32.le_iff_toNat_le.mp h; omega
    have h1_le : (1 : UInt32).toNat ≤ cut.toNat := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have hsub_ok := u32_sub_ok h1_le
    have hsub_to : (cut - 1).toNat = cut.toNat - 1 := by rw [u32_sub_toNat h1_le]; rfl
    have hg1 : raven_aget runes ((cut - 1).toNat : Int) = .ok (runes[cut.toNat - 1]'(by omega)) := by
      rw [hsub_to]; exact aget_ok_val runes (cut.toNat - 1) (by omega)
    have hg2 : raven_aget runes (cut.toNat : Int) = .ok (runes[cut.toNat]'(hbound.2)) :=
      aget_ok_val runes cut.toNat hbound.2
    unfold is_safe_chunk_cut specSafeCutBool
    simp only [bind, Except.bind, hn_ok, hnz, hlt, decide_false, Bool.or_self, Bool.false_eq_true,
      ↓reduceIte, hsub_ok, pure, Except.pure, hg1, is_protected_codepoint_spec, hbound, and_self, ↓reduceDIte]
    cases h_p1 : specProtectedCodepoint (runes[cut.toNat - 1]'(by omega))
    · simp
    · simp only [↓reduceIte, hg2, Bool.true_and]
  · have hcond : (decide (cut = (0 : UInt32)) || decide (cut ≥ n)) = true := by
      rw [Bool.or_eq_true]
      by_cases hc0 : cut.toNat = 0
      · left; exact decide_eq_true (u32_eq (by rw [hc0]; rfl))
      · right; exact decide_eq_true (UInt32.le_iff_toNat_le.mpr (by omega))
    unfold is_safe_chunk_cut specSafeCutBool
    simp only [bind, Except.bind, hn_ok, hcond, ↓reduceIte, pure, Except.pure, hbound, ↓reduceDIte]

theorem is_safe_chunk_cut_ok (runes : Array UInt32) (cut : UInt32)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat) :
    is_safe_chunk_cut_no_fault runes cut := by
  unfold is_safe_chunk_cut_no_fault
  rw [is_safe_chunk_cut_spec runes cut hsz]
  rfl

theorem is_safe_chunk_cut_ok_witness :
    ∃ (runes : Array UInt32) (_ : UInt32), ∃ (_ : runes.size ≤ MAX_LONG_RUNES.toNat), True :=
  ⟨#[], 0, by decide, trivial⟩

-- Independent recursive specifications for find_punctuation_cut

/-- Advance `c` past immediate closing quotes/brackets while `< max_end`. -/
def specSkipClosingQuotes (runes : Array UInt32) (max_end c : Nat) : Nat :=
  if h : c < max_end ∧ c < runes.size then
    if specClosingQuoteCodepoint (runes[c]'(h.2)) = true then
      specSkipClosingQuotes runes max_end (c + 1)
    else
      c
  else
    c
termination_by max_end - c

private theorem specSkipClosingQuotes_bounds (runes : Array UInt32) (max_end c : Nat)
    (hle : c ≤ max_end) :
    c ≤ specSkipClosingQuotes runes max_end c ∧ specSkipClosingQuotes runes max_end c ≤ max_end := by
  unfold specSkipClosingQuotes
  split
  · next h =>
    split
    · have ih := specSkipClosingQuotes_bounds runes max_end (c + 1) (by omega)
      omega
    · omega
  · omega
termination_by max_end - c

/-- Priority-1 search for latest safe sentence-end (with closing quotes) inside `(pos, pos + rem]`. -/
def specFindSentenceCut (runes : Array UInt32) (pos max_end rem : Nat) : Option Nat :=
  match rem with
  | 0 => none
  | rem' + 1 =>
    let i := pos + rem'
    if h : i < runes.size then
      if specSentenceEndCodepoint (runes[i]'h) = true then
        let c := specSkipClosingQuotes runes max_end (i + 1)
        if specSafeCutBool runes c = true then some c
        else specFindSentenceCut runes pos max_end rem'
      else
        specFindSentenceCut runes pos max_end rem'
    else
      specFindSentenceCut runes pos max_end rem'

/-- Priority-2 search for latest safe clause punctuation inside `(pos, pos + rem]`. -/
def specFindClauseCut (runes : Array UInt32) (pos rem : Nat) : Option Nat :=
  match rem with
  | 0 => none
  | rem' + 1 =>
    let i := pos + rem'
    if h : i < runes.size then
      if specClausePunctCodepoint (runes[i]'h) = true then
        let c := i + 1
        if specSafeCutBool runes c = true then some c
        else specFindClauseCut runes pos rem'
      else
        specFindClauseCut runes pos rem'
    else
      specFindClauseCut runes pos rem'

/-- Independent specification of `find_punctuation_cut`. -/
def specFindPunctuationCut (runes : Array UInt32) (pos max_len : Nat) : Option Nat :=
  if max_len = 0 ∨ pos ≥ runes.size ∨ runes.size - pos ≤ max_len then
    none
  else
    let max_end := pos + max_len
    match specFindSentenceCut runes pos max_end max_len with
    | some c => some c
    | none => specFindClauseCut runes pos max_len

private theorem specFindSentenceCut_props (runes : Array UInt32) (pos max_end rem c : Nat)
    (hrem : pos + rem ≤ max_end)
    (hres : specFindSentenceCut runes pos max_end rem = some c) :
    pos < c ∧ c ≤ max_end ∧ specSafeCut runes c := by
  induction rem with
  | zero => simp [specFindSentenceCut] at hres
  | succ rem' ih =>
    unfold specFindSentenceCut at hres
    dsimp only at hres
    split at hres
    · split at hres
      · split at hres
        · next _ _ hsafe =>
          injection hres with hc
          subst hc
          have hb := specSkipClosingQuotes_bounds runes max_end (pos + rem' + 1) (by omega)
          exact ⟨by omega, hb.2, (specSafeCutBool_iff runes _).mp hsafe⟩
        · exact ih (by omega) hres
      · exact ih (by omega) hres
    · exact ih (by omega) hres

private theorem specFindClauseCut_props (runes : Array UInt32) (pos rem c : Nat)
    (hres : specFindClauseCut runes pos rem = some c) :
    pos < c ∧ c ≤ pos + rem ∧ specSafeCut runes c := by
  induction rem with
  | zero => simp [specFindClauseCut] at hres
  | succ rem' ih =>
    unfold specFindClauseCut at hres
    dsimp only at hres
    split at hres
    · split at hres
      · split at hres
        · next _ _ hsafe =>
          injection hres with hc
          subst hc
          exact ⟨by omega, by omega, (specSafeCutBool_iff runes _).mp hsafe⟩
        · have h := ih hres; exact ⟨h.1, by omega, h.2.2⟩
      · have h := ih hres; exact ⟨h.1, by omega, h.2.2⟩
    · have h := ih hres; exact ⟨h.1, by omega, h.2.2⟩

private theorem punct_loop1_spec (runes : Array UInt32) (max_end : UInt32)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat) (hme : max_end.toNat ≤ runes.size) :
    ∀ (rem : Nat) (c : UInt32), max_end.toNat - c.toNat = rem → c.toNat ≤ max_end.toNat →
      ∃ c' : UInt32,
        find_punctuation_cut__loop1 runes max_end c = .ok (none, c') ∧
        c'.toNat = specSkipClosingQuotes runes max_end.toNat c.toNat := by
  intro rem
  induction rem with
  | zero =>
    intro c hrem hle
    have hge : ¬ (c < max_end) := by intro hlt; have := UInt32.lt_iff_toNat_lt.mp hlt; omega
    have hspec : specSkipClosingQuotes runes max_end.toNat c.toNat = c.toNat := by
      unfold specSkipClosingQuotes; split <;> omega
    refine ⟨c, ?_, by rw [hspec]⟩
    rw [find_punctuation_cut__loop1]
    simp [hge, bind, Except.bind, pure, Except.pure]
  | succ rem ih =>
    intro c hrem hle
    have hclt : c.toNat < max_end.toNat := by omega
    have hc : c < max_end := UInt32.lt_iff_toNat_lt.mpr hclt
    have hcb : c.toNat < runes.size := by omega
    have hml : MAX_LONG_RUNES.toNat = 1048576 := rfl
    have hg : raven_aget runes (c.toNat : Int) = .ok (runes[c.toNat]'hcb) := aget_ok_val runes c.toNat hcb
    cases hq : specClosingQuoteCodepoint (runes[c.toNat]'hcb) with
    | false =>
      have hspec : specSkipClosingQuotes runes max_end.toNat c.toNat = c.toNat := by
        conv => lhs; unfold specSkipClosingQuotes
        simp [hclt, hcb, hq]
      refine ⟨c, ?_, by rw [hspec]⟩
      rw [find_punctuation_cut__loop1]
      simp [hc, hg, is_closing_quote_codepoint_spec, hq, bind, Except.bind, pure, Except.pure]
    | true =>
      have h_cadd : c.toNat + (1 : UInt32).toNat < 4294967296 := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      have h_c1 : (c + 1).toNat = c.toNat + 1 := by rw [u32_add_toNat h_cadd]; rfl
      have hbody : find_punctuation_cut__loop1_body runes max_end c = .ok (0, none, c + 1) := by
        unfold find_punctuation_cut__loop1_body; dsimp only
        rw [u32_add_ok h_cadd]; rfl
      have hnonneg : ¬ ((max_end.toNat : Int) - (c.toNat : Int) < 0) := by omega
      have hstrict : ((max_end.toNat : Int) - ((c + 1).toNat : Int) < (max_end.toNat : Int) - (c.toNat : Int)) := by
        rw [h_c1]; omega
      have hdec : find_punctuation_cut__loop1_m runes max_end (c + 1) <
                  find_punctuation_cut__loop1_m runes max_end c := by
        unfold find_punctuation_cut__loop1_m find_punctuation_cut__loop1_measure
        simp only [pure, Except.pure]; rw [h_c1]; omega
      have hstep : find_punctuation_cut__loop1 runes max_end c =
          find_punctuation_cut__loop1 runes max_end (c + 1) := by
        rw [find_punctuation_cut__loop1]
        simp only [hc, decide_true, ↓reduceIte, bind, Except.bind, hg, is_closing_quote_codepoint_spec,
          hq, Bool.not_true, Bool.false_eq_true, find_punctuation_cut__loop1_measure,
          pure, Except.pure, hnonneg, hbody, hstrict, hdec, ↓reduceDIte]
      obtain ⟨c', hok, hceq⟩ := ih (c + 1) (by omega) (by omega)
      have hspec : specSkipClosingQuotes runes max_end.toNat c.toNat =
          specSkipClosingQuotes runes max_end.toNat (c.toNat + 1) := by
        conv => lhs; unfold specSkipClosingQuotes
        simp [hclt, hcb, hq]
      exact ⟨c', by rw [hstep, hok], by rw [hceq, h_c1, hspec]⟩

private theorem punct_loop0_spec (runes : Array UInt32) (pos max_end : UInt32)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat) (hme : max_end.toNat ≤ runes.size) :
    ∀ (rem_n : Nat) (rem1 : UInt32), rem1.toNat = rem_n → pos.toNat + rem_n ≤ max_end.toNat →
      ∃ (r : Option Chunk_Cut) (rem' : UInt32),
        find_punctuation_cut__loop0 runes pos max_end rem1 = .ok (r, rem') ∧
        ((r = none ∧ specFindSentenceCut runes pos.toNat max_end.toNat rem_n = none) ∨
         (∃ c : UInt32, r = some { cut := c, found := true } ∧
           specFindSentenceCut runes pos.toNat max_end.toNat rem_n = some c.toNat)) := by
  intro rem_n
  induction rem_n with
  | zero =>
    intro rem1 hr hle
    have hng : ¬ (rem1 > 0) := by
      intro h; have := UInt32.lt_iff_toNat_lt.mp h
      have : (0 : UInt32).toNat = 0 := rfl; omega
    refine ⟨none, rem1, ?_, Or.inl ⟨rfl, rfl⟩⟩
    rw [find_punctuation_cut__loop0]; simp [hng, pure, Except.pure]
  | succ rem' ih =>
    intro rem1 hr hle
    have hml : MAX_LONG_RUNES.toNat = 1048576 := rfl
    have hgt : rem1 > 0 := UInt32.lt_iff_toNat_lt.mpr (by
      have : (0 : UInt32).toNat = 0 := rfl; omega)
    have h_add : pos.toNat + rem1.toNat < 4294967296 := by omega
    have h_add_to : (pos + rem1).toNat = pos.toNat + rem1.toNat := u32_add_toNat h_add
    have h1_le_pr : (1 : UInt32).toNat ≤ (pos + rem1).toNat := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    let i : UInt32 := (pos + rem1) - 1
    have hi_to : i.toNat = pos.toNat + rem' := by
      have hsub : i.toNat = (pos + rem1).toNat - (1 : UInt32).toNat := u32_sub_toNat h1_le_pr
      have h1 : (1 : UInt32).toNat = 1 := rfl
      omega
    have hib : i.toNat < runes.size := by omega
    have hg : raven_aget runes (i.toNat : Int) = .ok (runes[pos.toNat + rem']'(by omega)) := by
      rw [hi_to]; exact aget_ok_val runes (pos.toNat + rem') (by omega)
    have h1_le_r : (1 : UInt32).toNat ≤ rem1.toNat := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have hrem1_sub : (rem1 - 1).toNat = rem' := by
      have := u32_sub_toNat h1_le_r
      have h1 : (1 : UInt32).toNat = 1 := rfl; omega
    have hnonneg : ¬ ((rem1.toNat : Int) < 0) := by omega
    have hstrict : (((rem1 - 1).toNat : Int) < (rem1.toNat : Int)) := by rw [hrem1_sub]; omega
    have hdec : find_punctuation_cut__loop0_m runes pos max_end (rem1 - 1) <
                find_punctuation_cut__loop0_m runes pos max_end rem1 := by
      unfold find_punctuation_cut__loop0_m find_punctuation_cut__loop0_measure
      simp only [pure, Except.pure]; rw [hrem1_sub]; omega
    cases hse : specSentenceEndCodepoint (runes[pos.toNat + rem']'(by omega)) with
    | false =>
      have hbody : find_punctuation_cut__loop0_body runes pos max_end rem1 = .ok (0, none, rem1 - 1) := by
        unfold find_punctuation_cut__loop0_body; dsimp only
        rw [u32_add_ok h_add, ebind_ok, u32_sub_ok h1_le_pr, ebind_ok]
        have hi_def : pos + rem1 - 1 = i := rfl
        rw [hi_def, hg, ebind_ok, is_sentence_end_codepoint_spec, ebind_ok]
        simp [hse, u32_sub_ok h1_le_r, bind, Except.bind, pure, Except.pure]
      have hstep : find_punctuation_cut__loop0 runes pos max_end rem1 =
          find_punctuation_cut__loop0 runes pos max_end (rem1 - 1) := by
        rw [find_punctuation_cut__loop0]
        simp only [hgt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          find_punctuation_cut__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg,
          hbody, hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨r, rem_out, hok, hpost⟩ := ih (rem1 - 1) hrem1_sub (by omega)
      have hspec_eq : specFindSentenceCut runes pos.toNat max_end.toNat (rem' + 1) =
          specFindSentenceCut runes pos.toNat max_end.toNat rem' := by
        conv => lhs; unfold specFindSentenceCut
        simp [show pos.toNat + rem' < runes.size by omega, hse]
      exact ⟨r, rem_out, by rw [hstep, hok], by rw [hspec_eq]; exact hpost⟩
    | true =>
      have hi1_add : i.toNat + (1 : UInt32).toNat < 4294967296 := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      have hi1_to : (i + 1).toNat = pos.toNat + rem' + 1 := by
        rw [u32_add_toNat hi1_add, hi_to]; rfl
      obtain ⟨c', hc_loop, hc_eq⟩ :=
        punct_loop1_spec runes max_end hsz hme (max_end.toNat - (i + 1).toNat) (i + 1) rfl (by omega)
      have hc_spec : c'.toNat = specSkipClosingQuotes runes max_end.toNat (pos.toNat + rem' + 1) := by
        rw [hc_eq, hi1_to]
      cases hsafe : specSafeCutBool runes c'.toNat with
      | true =>
        have hbody : find_punctuation_cut__loop0_body runes pos max_end rem1 =
            .ok (2, some { cut := c', found := true }, rem1) := by
          unfold find_punctuation_cut__loop0_body; dsimp only
          rw [u32_add_ok h_add, ebind_ok, u32_sub_ok h1_le_pr, ebind_ok]
          have hi_def : pos + rem1 - 1 = i := rfl
          rw [hi_def, hg, ebind_ok, is_sentence_end_codepoint_spec, ebind_ok]
          simp only [hse, ↓reduceIte]
          rw [u32_add_ok hi1_add, ebind_ok, hc_loop, ebind_ok]
          rw [is_safe_chunk_cut_spec runes c' hsz, ebind_ok]
          simp [hsafe, pure, Except.pure]
        have hstep : find_punctuation_cut__loop0 runes pos max_end rem1 =
            .ok (some { cut := c', found := true }, rem1) := by
          rw [find_punctuation_cut__loop0]
          simp only [hgt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            find_punctuation_cut__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        refine ⟨some { cut := c', found := true }, rem1, hstep, Or.inr ⟨c', rfl, ?_⟩⟩
        unfold specFindSentenceCut
        have hlt_r : pos.toNat + rem' < runes.size := by omega
        simp only [hlt_r, ↓reduceDIte, hse, ↓reduceIte]
        rw [← hc_spec]; simp [hsafe]
      | false =>
        have hbody : find_punctuation_cut__loop0_body runes pos max_end rem1 =
            .ok (0, none, rem1 - 1) := by
          unfold find_punctuation_cut__loop0_body; dsimp only
          rw [u32_add_ok h_add, ebind_ok, u32_sub_ok h1_le_pr, ebind_ok]
          have hi_def : pos + rem1 - 1 = i := rfl
          rw [hi_def, hg, ebind_ok, is_sentence_end_codepoint_spec, ebind_ok]
          simp only [hse, ↓reduceIte]
          rw [u32_add_ok hi1_add, ebind_ok, hc_loop, ebind_ok]
          rw [is_safe_chunk_cut_spec runes c' hsz, ebind_ok]
          simp [hsafe, u32_sub_ok h1_le_r, bind, Except.bind, pure, Except.pure]
        have hstep : find_punctuation_cut__loop0 runes pos max_end rem1 =
            find_punctuation_cut__loop0 runes pos max_end (rem1 - 1) := by
          rw [find_punctuation_cut__loop0]
          simp only [hgt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            find_punctuation_cut__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg,
            hbody, hstrict, hdec, ↓reduceDIte]
          rfl
        obtain ⟨r, rem_out, hok, hpost⟩ := ih (rem1 - 1) hrem1_sub (by omega)
        have hspec_eq : specFindSentenceCut runes pos.toNat max_end.toNat (rem' + 1) =
            specFindSentenceCut runes pos.toNat max_end.toNat rem' := by
          conv => lhs; unfold specFindSentenceCut
          have hlt_r : pos.toNat + rem' < runes.size := by omega
          simp only [hlt_r, ↓reduceDIte, hse, ↓reduceIte]
          rw [← hc_spec]; simp [hsafe]
        exact ⟨r, rem_out, by rw [hstep, hok], by rw [hspec_eq]; exact hpost⟩

private theorem punct_loop2_spec (runes : Array UInt32) (pos : UInt32)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat) :
    ∀ (rem_n : Nat) (rem2 : UInt32), rem2.toNat = rem_n → pos.toNat + rem_n ≤ runes.size →
      ∃ (r : Option Chunk_Cut) (rem' : UInt32),
        find_punctuation_cut__loop2 runes pos rem2 = .ok (r, rem') ∧
        ((r = none ∧ specFindClauseCut runes pos.toNat rem_n = none) ∨
         (∃ c : UInt32, r = some { cut := c, found := true } ∧
           specFindClauseCut runes pos.toNat rem_n = some c.toNat)) := by
  intro rem_n
  induction rem_n with
  | zero =>
    intro rem2 hr hle
    have hng : ¬ (rem2 > 0) := by
      intro h; have := UInt32.lt_iff_toNat_lt.mp h
      have : (0 : UInt32).toNat = 0 := rfl; omega
    refine ⟨none, rem2, ?_, Or.inl ⟨rfl, rfl⟩⟩
    rw [find_punctuation_cut__loop2]; simp [hng, pure, Except.pure]
  | succ rem' ih =>
    intro rem2 hr hle
    have hml : MAX_LONG_RUNES.toNat = 1048576 := rfl
    have hgt : rem2 > 0 := UInt32.lt_iff_toNat_lt.mpr (by
      have : (0 : UInt32).toNat = 0 := rfl; omega)
    have h_add : pos.toNat + rem2.toNat < 4294967296 := by omega
    have h_add_to : (pos + rem2).toNat = pos.toNat + rem2.toNat := u32_add_toNat h_add
    have h1_le_pr : (1 : UInt32).toNat ≤ (pos + rem2).toNat := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    let i : UInt32 := (pos + rem2) - 1
    have hi_to : i.toNat = pos.toNat + rem' := by
      have hsub : i.toNat = (pos + rem2).toNat - (1 : UInt32).toNat := u32_sub_toNat h1_le_pr
      have h1 : (1 : UInt32).toNat = 1 := rfl; omega
    have hg : raven_aget runes (i.toNat : Int) = .ok (runes[pos.toNat + rem']'(by omega)) := by
      rw [hi_to]; exact aget_ok_val runes (pos.toNat + rem') (by omega)
    have h1_le_r : (1 : UInt32).toNat ≤ rem2.toNat := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have hrem2_sub : (rem2 - 1).toNat = rem' := by
      have := u32_sub_toNat h1_le_r
      have h1 : (1 : UInt32).toNat = 1 := rfl; omega
    have hnonneg : ¬ ((rem2.toNat : Int) < 0) := by omega
    have hstrict : (((rem2 - 1).toNat : Int) < (rem2.toNat : Int)) := by rw [hrem2_sub]; omega
    have hdec : find_punctuation_cut__loop2_m runes pos (rem2 - 1) <
                find_punctuation_cut__loop2_m runes pos rem2 := by
      unfold find_punctuation_cut__loop2_m find_punctuation_cut__loop2_measure
      simp only [pure, Except.pure]; rw [hrem2_sub]; omega
    cases hcp : specClausePunctCodepoint (runes[pos.toNat + rem']'(by omega)) with
    | false =>
      have hbody : find_punctuation_cut__loop2_body runes pos rem2 = .ok (0, none, rem2 - 1) := by
        unfold find_punctuation_cut__loop2_body; dsimp only
        rw [u32_add_ok h_add, ebind_ok, u32_sub_ok h1_le_pr, ebind_ok]
        have hi_def : pos + rem2 - 1 = i := rfl
        rw [hi_def, hg, ebind_ok, is_clause_punct_codepoint_spec, ebind_ok]
        simp [hcp, u32_sub_ok h1_le_r, bind, Except.bind, pure, Except.pure]
      have hstep : find_punctuation_cut__loop2 runes pos rem2 =
          find_punctuation_cut__loop2 runes pos (rem2 - 1) := by
        rw [find_punctuation_cut__loop2]
        simp only [hgt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          find_punctuation_cut__loop2_measure, pure, Except.pure, bind, Except.bind, hnonneg,
          hbody, hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨r, rem_out, hok, hpost⟩ := ih (rem2 - 1) hrem2_sub (by omega)
      have hspec_eq : specFindClauseCut runes pos.toNat (rem' + 1) =
          specFindClauseCut runes pos.toNat rem' := by
        conv => lhs; unfold specFindClauseCut
        simp [show pos.toNat + rem' < runes.size by omega, hcp]
      exact ⟨r, rem_out, by rw [hstep, hok], by rw [hspec_eq]; exact hpost⟩
    | true =>
      have hi1_add : i.toNat + (1 : UInt32).toNat < 4294967296 := by
        have : (1 : UInt32).toNat = 1 := rfl; omega
      have hi1_to : (i + 1).toNat = pos.toNat + rem' + 1 := by
        rw [u32_add_toNat hi1_add, hi_to]; rfl
      cases hsafe : specSafeCutBool runes (i + 1).toNat with
      | true =>
        have hbody : find_punctuation_cut__loop2_body runes pos rem2 =
            .ok (2, some { cut := i + 1, found := true }, rem2) := by
          unfold find_punctuation_cut__loop2_body; dsimp only
          rw [u32_add_ok h_add, ebind_ok, u32_sub_ok h1_le_pr, ebind_ok]
          have hi_def : pos + rem2 - 1 = i := rfl
          rw [hi_def, hg, ebind_ok, is_clause_punct_codepoint_spec, ebind_ok]
          simp only [hcp, ↓reduceIte]
          rw [u32_add_ok hi1_add, ebind_ok, is_safe_chunk_cut_spec runes (i + 1) hsz, ebind_ok, hsafe]
          rfl
        have hstep : find_punctuation_cut__loop2 runes pos rem2 =
            .ok (some { cut := i + 1, found := true }, rem2) := by
          rw [find_punctuation_cut__loop2]
          simp only [hgt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            find_punctuation_cut__loop2_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        refine ⟨some { cut := i + 1, found := true }, rem2, hstep, Or.inr ⟨i + 1, rfl, ?_⟩⟩
        unfold specFindClauseCut
        have hlt_r : pos.toNat + rem' < runes.size := by omega
        simp only [hlt_r, ↓reduceDIte, hcp, ↓reduceIte]
        rw [← hi1_to, hsafe]; rfl
      | false =>
        have hbody : find_punctuation_cut__loop2_body runes pos rem2 =
            .ok (0, none, rem2 - 1) := by
          unfold find_punctuation_cut__loop2_body; dsimp only
          rw [u32_add_ok h_add, ebind_ok, u32_sub_ok h1_le_pr, ebind_ok]
          have hi_def : pos + rem2 - 1 = i := rfl
          rw [hi_def, hg, ebind_ok, is_clause_punct_codepoint_spec, ebind_ok]
          simp only [hcp, ↓reduceIte]
          rw [u32_add_ok hi1_add, ebind_ok, is_safe_chunk_cut_spec runes (i + 1) hsz, ebind_ok, hsafe]
          simp [u32_sub_ok h1_le_r, bind, Except.bind, pure, Except.pure]
        have hstep : find_punctuation_cut__loop2 runes pos rem2 =
            find_punctuation_cut__loop2 runes pos (rem2 - 1) := by
          rw [find_punctuation_cut__loop2]
          simp only [hgt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            find_punctuation_cut__loop2_measure, pure, Except.pure, bind, Except.bind, hnonneg,
            hbody, hstrict, hdec, ↓reduceDIte]
          rfl
        obtain ⟨r, rem_out, hok, hpost⟩ := ih (rem2 - 1) hrem2_sub (by omega)
        have hspec_eq : specFindClauseCut runes pos.toNat (rem' + 1) =
            specFindClauseCut runes pos.toNat rem' := by
          conv => lhs; unfold specFindClauseCut
          have hlt_r : pos.toNat + rem' < runes.size := by omega
          simp only [hlt_r, ↓reduceDIte, hcp, ↓reduceIte]
          rw [← hi1_to, hsafe]; rfl
        exact ⟨r, rem_out, by rw [hstep, hok], by rw [hspec_eq]; exact hpost⟩

theorem find_punctuation_cut_spec (runes : Array UInt32) (pos max_len : UInt32)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat) :
    ∃ cc : Chunk_Cut,
      find_punctuation_cut runes pos max_len = .ok cc ∧
      ((cc = { cut := 0, found := false } ∧ specFindPunctuationCut runes pos.toNat max_len.toNat = none) ∨
       (cc.found = true ∧ specFindPunctuationCut runes pos.toNat max_len.toNat = some cc.cut.toNat ∧
         pos.toNat < cc.cut.toNat ∧ cc.cut.toNat ≤ pos.toNat + max_len.toNat ∧ specSafeCut runes cc.cut.toNat)) := by
  have hml : MAX_LONG_RUNES.toNat = 1048576 := rfl
  let n : UInt32 := UInt32.ofNat runes.size
  have hn_ok : raven_len_u32 runes.size = .ok n := u32_len_ok (n := runes.size) (by omega)
  have hn_to : n.toNat = runes.size := u32_ofNat_toNat (by omega)
  by_cases hguard : max_len.toNat = 0 ∨ pos.toNat ≥ runes.size ∨ runes.size - pos.toNat ≤ max_len.toNat
  · have hspec : specFindPunctuationCut runes pos.toNat max_len.toNat = none := by
      unfold specFindPunctuationCut; simp only [hguard, ↓reduceIte]
    refine ⟨{ cut := 0, found := false }, ?_, Or.inl ⟨rfl, hspec⟩⟩
    unfold find_punctuation_cut
    by_cases hg1 : max_len.toNat = 0 ∨ pos.toNat ≥ runes.size
    · have hb1 : (decide (max_len = (0 : UInt32)) || decide (pos ≥ n)) = true := by
        rw [Bool.or_eq_true]
        rcases hg1 with hm0 | hpge
        · left; exact decide_eq_true (u32_eq (by rw [hm0]; rfl))
        · right; exact decide_eq_true (UInt32.le_iff_toNat_le.mpr (by omega))
      simp [bind, Except.bind, hn_ok, hb1, pure, Except.pure]
    · have hm_nz : ¬ (max_len = 0) := by
        intro h; have := congrArg UInt32.toNat h; have : (0 : UInt32).toNat = 0 := rfl; omega
      have hp_lt : ¬ (pos ≥ n) := by
        intro h; have := UInt32.le_iff_toNat_le.mp h; omega
      have hp_le : pos.toNat ≤ n.toNat := by omega
      have hsub_ok := u32_sub_ok hp_le
      have hsub_le : n - pos ≤ max_len := UInt32.le_iff_toNat_le.mpr (by rw [u32_sub_toNat hp_le]; omega)
      simp [bind, Except.bind, hn_ok, hm_nz, hp_lt, hsub_ok, hsub_le, pure, Except.pure]
  · have hm_nz : ¬ (max_len = 0) := by
      intro h; have := congrArg UInt32.toNat h; have : (0 : UInt32).toNat = 0 := rfl; omega
    have hp_lt : ¬ (pos ≥ n) := by
      intro h; have := UInt32.le_iff_toNat_le.mp h; omega
    have hp_le : pos.toNat ≤ n.toNat := by omega
    have hsub_ok := u32_sub_ok hp_le
    have hsub_nle : ¬ (n - pos ≤ max_len) := by
      intro h; have := UInt32.le_iff_toNat_le.mp h; rw [u32_sub_toNat hp_le] at this; omega
    have hme_add : pos.toNat + max_len.toNat < 4294967296 := by omega
    let max_end : UInt32 := pos + max_len
    have hme_to : max_end.toNat = pos.toNat + max_len.toNat := u32_add_toNat hme_add
    have hme_le : max_end.toNat ≤ runes.size := by omega
    obtain ⟨r1, rem1', hloop1, hpost1⟩ :=
      punct_loop0_spec runes pos max_end hsz hme_le max_len.toNat max_len rfl (by omega)
    rcases hpost1 with ⟨hr1, hs1⟩ | ⟨c1, hr1, hs1⟩
    · subst hr1
      obtain ⟨r2, rem2', hloop2, hpost2⟩ :=
        punct_loop2_spec runes pos hsz max_len.toNat max_len rfl (by omega)
      rcases hpost2 with ⟨hr2, hs2⟩ | ⟨c2, hr2, hs2⟩
      · subst hr2
        refine ⟨{ cut := 0, found := false }, ?_, Or.inl ⟨rfl, ?_⟩⟩
        · unfold find_punctuation_cut
          simp only [bind, Except.bind, hn_ok, hm_nz, hp_lt, decide_false, Bool.or_self,
            Bool.false_eq_true, ↓reduceIte, hsub_ok, pure, Except.pure, hsub_nle,
            u32_add_ok hme_add, show pos + max_len = max_end from rfl, hloop1, hloop2]
        · unfold specFindPunctuationCut; simp only [hguard, ↓reduceIte, ← hme_to, hs1, hs2]
      · subst hr2
        have hpr := specFindClauseCut_props runes pos.toNat max_len.toNat c2.toNat hs2
        refine ⟨{ cut := c2, found := true }, ?_, Or.inr ⟨rfl, ?_, hpr.1, hpr.2.1, hpr.2.2⟩⟩
        · unfold find_punctuation_cut
          simp only [bind, Except.bind, hn_ok, hm_nz, hp_lt, decide_false, Bool.or_self,
            Bool.false_eq_true, ↓reduceIte, hsub_ok, pure, Except.pure, hsub_nle,
            u32_add_ok hme_add, show pos + max_len = max_end from rfl, hloop1, hloop2]
        · unfold specFindPunctuationCut; simp only [hguard, ↓reduceIte, ← hme_to, hs1, hs2]
    · subst hr1
      have hpr := specFindSentenceCut_props runes pos.toNat max_end.toNat max_len.toNat c1.toNat (by omega) hs1
      refine ⟨{ cut := c1, found := true }, ?_, Or.inr ⟨rfl, ?_, hpr.1, by dsimp only; have := hpr.2.1; omega, hpr.2.2⟩⟩
      · unfold find_punctuation_cut
        simp only [bind, Except.bind, hn_ok, hm_nz, hp_lt, decide_false, Bool.or_self,
          Bool.false_eq_true, ↓reduceIte, hsub_ok, pure, Except.pure, hsub_nle,
          u32_add_ok hme_add, show pos + max_len = max_end from rfl, hloop1]
      · unfold specFindPunctuationCut; simp only [hguard, ↓reduceIte, ← hme_to, hs1]

theorem find_punctuation_cut_ok (runes : Array UInt32) (pos max_len : UInt32)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat) :
    find_punctuation_cut_no_fault runes pos max_len := by
  obtain ⟨cc, hcc, _⟩ := find_punctuation_cut_spec runes pos max_len hsz
  unfold find_punctuation_cut_no_fault; rw [hcc]; rfl

theorem find_punctuation_cut_ok_witness :
    ∃ (runes : Array UInt32) (_ _ : UInt32), ∃ (_ : runes.size ≤ MAX_LONG_RUNES.toNat), True :=
  ⟨#[], 0, 0, by decide, trivial⟩

-- Independent recursive specifications for choose_segment_cut

/-- Latest safe segment end `e` in `seg_ends[j..)` with `0 < e ≤ upper`. -/
def specBestSegEndLe (runes : Array UInt32) (pos upper : Nat) (seg_ends : Array UInt16)
    (j best : Nat) : Nat :=
  if h : j < seg_ends.size then
    let ei := (seg_ends[j]'h).toNat
    let best' := if ei > best ∧ ei ≤ upper ∧ specSafeCutBool runes (pos + ei) = true then ei else best
    specBestSegEndLe runes pos upper seg_ends (j + 1) best'
  else
    best
termination_by seg_ends.size - j

/-- Latest safe segment end `e` in `seg_ends[j..)` with `0 < e < upper`. -/
def specBestSegEndLt (runes : Array UInt32) (pos upper : Nat) (seg_ends : Array UInt16)
    (j best : Nat) : Nat :=
  if h : j < seg_ends.size then
    let ei := (seg_ends[j]'h).toNat
    let best' := if ei > best ∧ ei < upper ∧ specSafeCutBool runes (pos + ei) = true then ei else best
    specBestSegEndLt runes pos upper seg_ends (j + 1) best'
  else
    best
termination_by seg_ends.size - j

/-- Latest safe cut inside `(pos, pos + rem]`. -/
def specFindAnySafeCut (runes : Array UInt32) (pos rem : Nat) : Option Nat :=
  match rem with
  | 0 => none
  | rem' + 1 =>
    let c := pos + (rem' + 1)
    if specSafeCutBool runes c = true then some c
    else specFindAnySafeCut runes pos rem'

/-- Independent specification of `choose_segment_cut`. -/
def specChooseSegmentCut (runes : Array UInt32) (pos max_len : Nat) (seg_ends : Array UInt16)
    (lookahead : Nat) : Nat :=
  if max_len = 0 ∨ pos ≥ runes.size then
    pos
  else if runes.size - pos ≤ max_len then
    runes.size
  else
    let safe_limit := if max_len > lookahead then max_len - lookahead else 1
    let b1 := specBestSegEndLe runes pos safe_limit seg_ends 0 0
    if b1 > 0 then
      pos + b1
    else
      let b2 := specBestSegEndLt runes pos max_len seg_ends 0 0
      if b2 > 0 then
        pos + b2
      else
        match specFindAnySafeCut runes pos max_len with
        | some c => c
        | none => pos + max_len

private theorem specBestSegEndLe_props (runes : Array UInt32) (pos upper : Nat) (seg_ends : Array UInt16)
    (j best : Nat) (hbest : best = 0 ∨ (0 < best ∧ best ≤ upper ∧ specSafeCut runes (pos + best))) :
    let b := specBestSegEndLe runes pos upper seg_ends j best
    b = 0 ∨ (0 < b ∧ b ≤ upper ∧ specSafeCut runes (pos + b)) := by
  unfold specBestSegEndLe
  split
  · next h =>
    apply specBestSegEndLe_props
    split
    · next hc => exact Or.inr ⟨by omega, hc.2.1, (specSafeCutBool_iff runes _).mp hc.2.2⟩
    · exact hbest
  · exact hbest
termination_by seg_ends.size - j

private theorem specBestSegEndLt_props (runes : Array UInt32) (pos upper : Nat) (seg_ends : Array UInt16)
    (j best : Nat) (hbest : best = 0 ∨ (0 < best ∧ best < upper ∧ specSafeCut runes (pos + best))) :
    let b := specBestSegEndLt runes pos upper seg_ends j best
    b = 0 ∨ (0 < b ∧ b < upper ∧ specSafeCut runes (pos + b)) := by
  unfold specBestSegEndLt
  split
  · next h =>
    apply specBestSegEndLt_props
    split
    · next hc => exact Or.inr ⟨by omega, hc.2.1, (specSafeCutBool_iff runes _).mp hc.2.2⟩
    · exact hbest
  · exact hbest
termination_by seg_ends.size - j

private theorem specFindAnySafeCut_some (runes : Array UInt32) (pos rem c : Nat)
    (hres : specFindAnySafeCut runes pos rem = some c) :
    pos < c ∧ c ≤ pos + rem ∧ specSafeCut runes c := by
  induction rem with
  | zero => simp [specFindAnySafeCut] at hres
  | succ rem' ih =>
    unfold specFindAnySafeCut at hres
    dsimp only at hres
    split at hres
    · next hs =>
      injection hres with hc; subst hc
      exact ⟨by omega, by omega, (specSafeCutBool_iff runes _).mp hs⟩
    · have h := ih hres; exact ⟨h.1, by omega, h.2.2⟩

private theorem specFindAnySafeCut_none (runes : Array UInt32) (pos rem : Nat)
    (hres : specFindAnySafeCut runes pos rem = none) :
    ∀ c : Nat, pos < c → c ≤ pos + rem → ¬ specSafeCut runes c := by
  induction rem with
  | zero => intro c h1 h2; omega
  | succ rem' ih =>
    unfold specFindAnySafeCut at hres
    dsimp only at hres
    split at hres
    · cases hres
    · next hns =>
      intro c h1 h2 hs
      by_cases hceq : c = pos + (rem' + 1)
      · subst hceq
        exact hns ((specSafeCutBool_iff runes _).mpr hs)
      · exact ih hres c h1 (by omega) hs

private theorem choose_loop0_spec (runes : Array UInt32) (pos safe_limit n_segs : UInt32)
    (seg_ends : Array UInt16)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat)
    (hssz : seg_ends.size ≤ MAX_SEGMENTS.toNat)
    (hns : n_segs.toNat = seg_ends.size)
    (hpos : pos.toNat ≤ runes.size) :
    ∀ (rem : Nat) (best1 j1 : UInt32), n_segs.toNat - j1.toNat = rem → j1.toNat ≤ n_segs.toNat →
      ∃ (b' j' : UInt32),
        choose_segment_cut__loop0 runes pos seg_ends safe_limit n_segs best1 j1 = .ok (none, b', j') ∧
        b'.toNat = specBestSegEndLe runes pos.toNat safe_limit.toNat seg_ends j1.toNat best1.toNat := by
  intro rem
  induction rem with
  | zero =>
    intro best1 j1 hrem hle
    have hge : ¬ (j1 < n_segs) := by intro h; have := UInt32.lt_iff_toNat_lt.mp h; omega
    have hsp : specBestSegEndLe runes pos.toNat safe_limit.toNat seg_ends j1.toNat best1.toNat = best1.toNat := by
      unfold specBestSegEndLe; split <;> omega
    refine ⟨best1, j1, ?_, by rw [hsp]⟩
    rw [choose_segment_cut__loop0]; simp [hge, pure, Except.pure]
  | succ rem ih =>
    intro best1 j1 hrem hle
    have hml : MAX_LONG_RUNES.toNat = 1048576 := rfl
    have hms : MAX_SEGMENTS.toNat = 64 := rfl
    have hjlt : j1.toNat < n_segs.toNat := by omega
    have hj : j1 < n_segs := UInt32.lt_iff_toNat_lt.mpr hjlt
    have hjb : j1.toNat < seg_ends.size := by omega
    let e16 := seg_ends[j1.toNat]'hjb
    let ei : UInt32 := raven_ofint_u32 (e16.toNat : Int)
    have hei_to : ei.toNat = e16.toNat := by
      have hlt16 := UInt16.toNat_lt e16
      unfold ei raven_ofint_u32
      have hmod : ((e16.toNat : Int) % (4294967296 : Int)) = (e16.toNat : Int) :=
        Int.emod_eq_of_lt (by omega) (by omega)
      rw [hmod, Int.toNat_natCast, u32_ofNat_toNat (by omega)]
    have h_padd : pos.toNat + ei.toNat < 4294967296 := by
      have := UInt16.toNat_lt e16; omega
    have h_padd_to : (pos + ei).toNat = pos.toNat + ei.toNat := u32_add_toNat h_padd
    have h_jadd : j1.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_j1 : (j1 + 1).toNat = j1.toNat + 1 := by rw [u32_add_toNat h_jadd]; rfl
    have hnonneg : ¬ ((n_segs.toNat : Int) - (j1.toNat : Int) < 0) := by omega
    have hstrict : ((n_segs.toNat : Int) - ((j1 + 1).toNat : Int) < (n_segs.toNat : Int) - (j1.toNat : Int)) := by
      rw [h_j1]; omega
    let take : Bool := decide (ei.toNat > best1.toNat ∧ ei.toNat ≤ safe_limit.toNat ∧
      specSafeCutBool runes (pos.toNat + ei.toNat) = true)
    let best_nxt : UInt32 := if take then ei else best1
    have hcond_eq : (if decide (ei > best1) && decide (ei ≤ safe_limit) then
        (do let x5 ← raven_add_u32 pos ei; is_safe_chunk_cut runes x5) else pure false) = .ok take := by
      by_cases hc : ei.toNat > best1.toNat ∧ ei.toNat ≤ safe_limit.toNat
      · have h1 : ei > best1 := UInt32.lt_iff_toNat_lt.mpr hc.1
        have h2 : ei ≤ safe_limit := UInt32.le_iff_toNat_le.mpr hc.2
        simp only [h1, h2, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind,
          u32_add_ok h_padd, is_safe_chunk_cut_spec runes (pos + ei) hsz, h_padd_to, Except.ok.injEq]
        cases hs : specSafeCutBool runes (pos.toNat + ei.toNat) <;> simp [take, hc, hs]
      · have hnot : (decide (ei > best1) && decide (ei ≤ safe_limit)) = false := by
          apply Bool.eq_false_iff.mpr
          intro ht
          have h12 := Bool.and_eq_true_iff.mp ht
          have h1 := UInt32.lt_iff_toNat_lt.mp (of_decide_eq_true h12.1)
          have h2 := UInt32.le_iff_toNat_le.mp (of_decide_eq_true h12.2)
          exact hc ⟨h1, h2⟩
        simp only [hnot, Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq]
        have ht_f : take = false := by
          simp only [take, decide_eq_false_iff_not]; intro ⟨a, b, _⟩; exact hc ⟨a, b⟩
        rw [ht_f]
    have hbody : choose_segment_cut__loop0_body runes pos seg_ends safe_limit n_segs best1 j1 =
        .ok (0, none, best_nxt, j1 + 1) := by
      unfold choose_segment_cut__loop0_body; dsimp only
      rw [aget_ok_val seg_ends j1.toNat hjb, ebind_ok]
      have : seg_ends[j1.toNat] = e16 := rfl
      rw [this]
      simp only [pure, Except.pure, ebind_ok]
      have hei_def : raven_ofint_u32 (e16.toNat : Int) = ei := rfl
      rw [hei_def]
      have hcond_eq' : (if (decide (ei > best1) && decide (ei ≤ safe_limit)) = true then
          (do let x5 ← raven_add_u32 pos ei; is_safe_chunk_cut runes x5) else Except.ok false) = .ok take :=
        hcond_eq
      rw [hcond_eq', ebind_ok]
      cases htk : take <;> simp [best_nxt, htk, u32_add_ok h_jadd, bind, Except.bind]
    have hdec : choose_segment_cut__loop0_m runes pos seg_ends safe_limit n_segs best_nxt (j1 + 1) <
                choose_segment_cut__loop0_m runes pos seg_ends safe_limit n_segs best1 j1 := by
      unfold choose_segment_cut__loop0_m choose_segment_cut__loop0_measure
      simp only [pure, Except.pure]; rw [h_j1]; omega
    have hstep : choose_segment_cut__loop0 runes pos seg_ends safe_limit n_segs best1 j1 =
        choose_segment_cut__loop0 runes pos seg_ends safe_limit n_segs best_nxt (j1 + 1) := by
      rw [choose_segment_cut__loop0]
      simp only [hj, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        choose_segment_cut__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg,
        hbody, hstrict, hdec, ↓reduceDIte]
    obtain ⟨b', j', hok, hbeq⟩ := ih best_nxt (j1 + 1) (by omega) (by omega)
    have hbn_to : best_nxt.toNat =
        if e16.toNat > best1.toNat ∧ e16.toNat ≤ safe_limit.toNat ∧
           specSafeCutBool runes (pos.toNat + e16.toNat) = true then e16.toNat else best1.toNat := by
      by_cases hc : e16.toNat > best1.toNat ∧ e16.toNat ≤ safe_limit.toNat ∧
          specSafeCutBool runes (pos.toNat + e16.toNat) = true
      · have htk : take = true := by simp only [take, decide_eq_true_eq, hei_to]; exact hc
        simp [best_nxt, htk, hei_to, hc]
      · have htk : take = false := by simp only [take, decide_eq_false_iff_not, hei_to]; exact hc
        simp [best_nxt, htk, hc]
    have hsp : specBestSegEndLe runes pos.toNat safe_limit.toNat seg_ends j1.toNat best1.toNat =
        specBestSegEndLe runes pos.toNat safe_limit.toNat seg_ends (j1.toNat + 1) best_nxt.toNat := by
      conv => lhs; unfold specBestSegEndLe
      simp only [hjb, ↓reduceDIte]
      have : (seg_ends[j1.toNat]'hjb) = e16 := rfl
      rw [this, ← hbn_to]
    exact ⟨b', j', by rw [hstep, hok], by rw [hbeq, h_j1, hsp]⟩

private theorem choose_loop1_spec (runes : Array UInt32) (pos max_len n_segs : UInt32)
    (seg_ends : Array UInt16)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat)
    (hssz : seg_ends.size ≤ MAX_SEGMENTS.toNat)
    (hns : n_segs.toNat = seg_ends.size)
    (hpos : pos.toNat ≤ runes.size) :
    ∀ (rem : Nat) (best2 j2 : UInt32), n_segs.toNat - j2.toNat = rem → j2.toNat ≤ n_segs.toNat →
      ∃ (b' j' : UInt32),
        choose_segment_cut__loop1 runes pos max_len seg_ends n_segs best2 j2 = .ok (none, b', j') ∧
        b'.toNat = specBestSegEndLt runes pos.toNat max_len.toNat seg_ends j2.toNat best2.toNat := by
  intro rem
  induction rem with
  | zero =>
    intro best2 j2 hrem hle
    have hge : ¬ (j2 < n_segs) := by intro h; have := UInt32.lt_iff_toNat_lt.mp h; omega
    have hsp : specBestSegEndLt runes pos.toNat max_len.toNat seg_ends j2.toNat best2.toNat = best2.toNat := by
      unfold specBestSegEndLt; split <;> omega
    refine ⟨best2, j2, ?_, by rw [hsp]⟩
    rw [choose_segment_cut__loop1]; simp [hge, pure, Except.pure]
  | succ rem ih =>
    intro best2 j2 hrem hle
    have hml : MAX_LONG_RUNES.toNat = 1048576 := rfl
    have hms : MAX_SEGMENTS.toNat = 64 := rfl
    have hjlt : j2.toNat < n_segs.toNat := by omega
    have hj : j2 < n_segs := UInt32.lt_iff_toNat_lt.mpr hjlt
    have hjb : j2.toNat < seg_ends.size := by omega
    let e16 := seg_ends[j2.toNat]'hjb
    let ei : UInt32 := raven_ofint_u32 (e16.toNat : Int)
    have hei_to : ei.toNat = e16.toNat := by
      have hlt16 := UInt16.toNat_lt e16
      unfold ei raven_ofint_u32
      have hmod : ((e16.toNat : Int) % (4294967296 : Int)) = (e16.toNat : Int) :=
        Int.emod_eq_of_lt (by omega) (by omega)
      rw [hmod, Int.toNat_natCast, u32_ofNat_toNat (by omega)]
    have h_padd : pos.toNat + ei.toNat < 4294967296 := by
      have := UInt16.toNat_lt e16; omega
    have h_padd_to : (pos + ei).toNat = pos.toNat + ei.toNat := u32_add_toNat h_padd
    have h_jadd : j2.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_j1 : (j2 + 1).toNat = j2.toNat + 1 := by rw [u32_add_toNat h_jadd]; rfl
    have hnonneg : ¬ ((n_segs.toNat : Int) - (j2.toNat : Int) < 0) := by omega
    have hstrict : ((n_segs.toNat : Int) - ((j2 + 1).toNat : Int) < (n_segs.toNat : Int) - (j2.toNat : Int)) := by
      rw [h_j1]; omega
    let take : Bool := decide (ei.toNat > best2.toNat ∧ ei.toNat < max_len.toNat ∧
      specSafeCutBool runes (pos.toNat + ei.toNat) = true)
    let best_nxt : UInt32 := if take then ei else best2
    have hcond_eq : (if decide (ei > best2) && decide (ei < max_len) then
        (do let x11 ← raven_add_u32 pos ei; is_safe_chunk_cut runes x11) else pure false) = .ok take := by
      by_cases hc : ei.toNat > best2.toNat ∧ ei.toNat < max_len.toNat
      · have h1 : ei > best2 := UInt32.lt_iff_toNat_lt.mpr hc.1
        have h2 : ei < max_len := UInt32.lt_iff_toNat_lt.mpr hc.2
        simp only [h1, h2, decide_true, Bool.and_self, ↓reduceIte, bind, Except.bind,
          u32_add_ok h_padd, is_safe_chunk_cut_spec runes (pos + ei) hsz, h_padd_to, Except.ok.injEq]
        cases hs : specSafeCutBool runes (pos.toNat + ei.toNat) <;> simp [take, hc, hs]
      · have hnot : (decide (ei > best2) && decide (ei < max_len)) = false := by
          apply Bool.eq_false_iff.mpr
          intro ht
          have h12 := Bool.and_eq_true_iff.mp ht
          have h1 := UInt32.lt_iff_toNat_lt.mp (of_decide_eq_true h12.1)
          have h2 := UInt32.lt_iff_toNat_lt.mp (of_decide_eq_true h12.2)
          exact hc ⟨h1, h2⟩
        simp only [hnot, Bool.false_eq_true, ↓reduceIte, pure, Except.pure, Except.ok.injEq]
        have ht_f : take = false := by
          simp only [take, decide_eq_false_iff_not]; intro ⟨a, b, _⟩; exact hc ⟨a, b⟩
        rw [ht_f]
    have hbody : choose_segment_cut__loop1_body runes pos max_len seg_ends n_segs best2 j2 =
        .ok (0, none, best_nxt, j2 + 1) := by
      unfold choose_segment_cut__loop1_body; dsimp only
      rw [aget_ok_val seg_ends j2.toNat hjb, ebind_ok]
      have : seg_ends[j2.toNat] = e16 := rfl
      rw [this]
      simp only [pure, Except.pure, ebind_ok]
      have hei_def : raven_ofint_u32 (e16.toNat : Int) = ei := rfl
      rw [hei_def]
      have hcond_eq' : (if (decide (ei > best2) && decide (ei < max_len)) = true then
          (do let x11 ← raven_add_u32 pos ei; is_safe_chunk_cut runes x11) else Except.ok false) = .ok take :=
        hcond_eq
      rw [hcond_eq', ebind_ok]
      cases htk : take <;> simp [best_nxt, htk, u32_add_ok h_jadd, bind, Except.bind]
    have hdec : choose_segment_cut__loop1_m runes pos max_len seg_ends n_segs best_nxt (j2 + 1) <
                choose_segment_cut__loop1_m runes pos max_len seg_ends n_segs best2 j2 := by
      unfold choose_segment_cut__loop1_m choose_segment_cut__loop1_measure
      simp only [pure, Except.pure]; rw [h_j1]; omega
    have hstep : choose_segment_cut__loop1 runes pos max_len seg_ends n_segs best2 j2 =
        choose_segment_cut__loop1 runes pos max_len seg_ends n_segs best_nxt (j2 + 1) := by
      rw [choose_segment_cut__loop1]
      simp only [hj, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        choose_segment_cut__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg,
        hbody, hstrict, hdec, ↓reduceDIte]
    obtain ⟨b', j', hok, hbeq⟩ := ih best_nxt (j2 + 1) (by omega) (by omega)
    have hbn_to : best_nxt.toNat =
        if e16.toNat > best2.toNat ∧ e16.toNat < max_len.toNat ∧
           specSafeCutBool runes (pos.toNat + e16.toNat) = true then e16.toNat else best2.toNat := by
      by_cases hc : e16.toNat > best2.toNat ∧ e16.toNat < max_len.toNat ∧
          specSafeCutBool runes (pos.toNat + e16.toNat) = true
      · have htk : take = true := by simp only [take, decide_eq_true_eq, hei_to]; exact hc
        simp [best_nxt, htk, hei_to, hc]
      · have htk : take = false := by simp only [take, decide_eq_false_iff_not, hei_to]; exact hc
        simp [best_nxt, htk, hc]
    have hsp : specBestSegEndLt runes pos.toNat max_len.toNat seg_ends j2.toNat best2.toNat =
        specBestSegEndLt runes pos.toNat max_len.toNat seg_ends (j2.toNat + 1) best_nxt.toNat := by
      conv => lhs; unfold specBestSegEndLt
      simp only [hjb, ↓reduceDIte]
      have : (seg_ends[j2.toNat]'hjb) = e16 := rfl
      rw [this, ← hbn_to]
    exact ⟨b', j', by rw [hstep, hok], by rw [hbeq, h_j1, hsp]⟩

private theorem choose_loop2_spec (runes : Array UInt32) (pos : UInt32)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat) :
    ∀ (rem_n : Nat) (rem : UInt32), rem.toNat = rem_n → pos.toNat + rem_n ≤ runes.size →
      ∃ (r : Option UInt32) (rem' : UInt32),
        choose_segment_cut__loop2 runes pos rem = .ok (r, rem') ∧
        ((r = none ∧ specFindAnySafeCut runes pos.toNat rem_n = none) ∨
         (∃ c : UInt32, r = some c ∧ specFindAnySafeCut runes pos.toNat rem_n = some c.toNat)) := by
  intro rem_n
  induction rem_n with
  | zero =>
    intro rem hr hle
    have hng : ¬ (rem > 0) := by
      intro h; have := UInt32.lt_iff_toNat_lt.mp h
      have : (0 : UInt32).toNat = 0 := rfl; omega
    refine ⟨none, rem, ?_, Or.inl ⟨rfl, rfl⟩⟩
    rw [choose_segment_cut__loop2]; simp [hng, pure, Except.pure]
  | succ rem' ih =>
    intro rem hr hle
    have hml : MAX_LONG_RUNES.toNat = 1048576 := rfl
    have hgt : rem > 0 := UInt32.lt_iff_toNat_lt.mpr (by
      have : (0 : UInt32).toNat = 0 := rfl; omega)
    have h_add : pos.toNat + rem.toNat < 4294967296 := by omega
    have h_add_to : (pos + rem).toNat = pos.toNat + rem.toNat := u32_add_toNat h_add
    have h1_le_r : (1 : UInt32).toNat ≤ rem.toNat := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have hrem_sub : (rem - 1).toNat = rem' := by
      have := u32_sub_toNat h1_le_r
      have h1 : (1 : UInt32).toNat = 1 := rfl; omega
    have hnonneg : ¬ ((rem.toNat : Int) < 0) := by omega
    have hstrict : (((rem - 1).toNat : Int) < (rem.toNat : Int)) := by rw [hrem_sub]; omega
    have hdec : choose_segment_cut__loop2_m runes pos (rem - 1) <
                choose_segment_cut__loop2_m runes pos rem := by
      unfold choose_segment_cut__loop2_m choose_segment_cut__loop2_measure
      simp only [pure, Except.pure]; rw [hrem_sub]; omega
    have hc_eq : pos.toNat + (rem' + 1) = (pos + rem).toNat := by omega
    cases hsafe : specSafeCutBool runes (pos + rem).toNat with
    | true =>
      have hbody : choose_segment_cut__loop2_body runes pos rem = .ok (2, some (pos + rem), rem) := by
        unfold choose_segment_cut__loop2_body; dsimp only
        rw [u32_add_ok h_add, ebind_ok, is_safe_chunk_cut_spec runes (pos + rem) hsz, ebind_ok, hsafe]
        rfl
      have hstep : choose_segment_cut__loop2 runes pos rem = .ok (some (pos + rem), rem) := by
        rw [choose_segment_cut__loop2]
        simp only [hgt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          choose_segment_cut__loop2_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
        rfl
      refine ⟨some (pos + rem), rem, hstep, Or.inr ⟨pos + rem, rfl, ?_⟩⟩
      unfold specFindAnySafeCut
      dsimp only
      rw [hc_eq, hsafe]; rfl
    | false =>
      have hbody : choose_segment_cut__loop2_body runes pos rem = .ok (0, none, rem - 1) := by
        unfold choose_segment_cut__loop2_body; dsimp only
        rw [u32_add_ok h_add, ebind_ok, is_safe_chunk_cut_spec runes (pos + rem) hsz, ebind_ok, hsafe]
        simp [u32_sub_ok h1_le_r, bind, Except.bind, pure, Except.pure]
      have hstep : choose_segment_cut__loop2 runes pos rem =
          choose_segment_cut__loop2 runes pos (rem - 1) := by
        rw [choose_segment_cut__loop2]
        simp only [hgt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          choose_segment_cut__loop2_measure, pure, Except.pure, bind, Except.bind, hnonneg,
          hbody, hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨r, rem_out, hok, hpost⟩ := ih (rem - 1) hrem_sub (by omega)
      have hspec_eq : specFindAnySafeCut runes pos.toNat (rem' + 1) =
          specFindAnySafeCut runes pos.toNat rem' := by
        conv => lhs; unfold specFindAnySafeCut
        dsimp only
        rw [hc_eq, hsafe]; rfl
      exact ⟨r, rem_out, by rw [hstep, hok], by rw [hspec_eq]; exact hpost⟩

theorem choose_segment_cut_spec (runes : Array UInt32) (pos max_len : UInt32)
    (seg_ends : Array UInt16) (lookahead : UInt32)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat)
    (hssz : seg_ends.size ≤ MAX_SEGMENTS.toNat) :
    ∃ cut : UInt32,
      choose_segment_cut runes pos max_len seg_ends lookahead = .ok cut ∧
      cut.toNat = specChooseSegmentCut runes pos.toNat max_len.toNat seg_ends lookahead.toNat := by
  have hml : MAX_LONG_RUNES.toNat = 1048576 := rfl
  have hms : MAX_SEGMENTS.toNat = 64 := rfl
  let n : UInt32 := UInt32.ofNat runes.size
  have hn_ok : raven_len_u32 runes.size = .ok n := u32_len_ok (n := runes.size) (by omega)
  have hn_to : n.toNat = runes.size := u32_ofNat_toNat (by omega)
  by_cases hg1 : max_len.toNat = 0 ∨ pos.toNat ≥ runes.size
  · have hb1 : (decide (max_len = (0 : UInt32)) || decide (pos ≥ n)) = true := by
      rw [Bool.or_eq_true]
      rcases hg1 with hm0 | hpge
      · left; exact decide_eq_true (u32_eq (by rw [hm0]; rfl))
      · right; exact decide_eq_true (UInt32.le_iff_toNat_le.mpr (by omega))
    refine ⟨pos, ?_, ?_⟩
    · unfold choose_segment_cut; simp [bind, Except.bind, hn_ok, hb1, pure, Except.pure]
    · unfold specChooseSegmentCut; simp only [hg1, ↓reduceIte]
  · have hm_nz : ¬ (max_len = 0) := by
      intro h; have := congrArg UInt32.toNat h; have : (0 : UInt32).toNat = 0 := rfl; omega
    have hp_lt : ¬ (pos ≥ n) := by
      intro h; have := UInt32.le_iff_toNat_le.mp h; omega
    have hp_le : pos.toNat ≤ n.toNat := by omega
    have hsub_ok := u32_sub_ok hp_le
    by_cases hfit : runes.size - pos.toNat ≤ max_len.toNat
    · have hsub_le : n - pos ≤ max_len := UInt32.le_iff_toNat_le.mpr (by rw [u32_sub_toNat hp_le]; omega)
      refine ⟨n, ?_, ?_⟩
      · unfold choose_segment_cut
        simp [bind, Except.bind, hn_ok, hm_nz, hp_lt, hsub_ok, hsub_le, pure, Except.pure]
      · unfold specChooseSegmentCut; simp [hg1, hfit, hn_to]
    · have hsub_nle : ¬ (n - pos ≤ max_len) := by
        intro h; have := UInt32.le_iff_toNat_le.mp h; rw [u32_sub_toNat hp_le] at this; omega
      have hme_add : pos.toNat + max_len.toNat < 4294967296 := by omega
      let max_end : UInt32 := pos + max_len
      have hme_to : max_end.toNat = pos.toNat + max_len.toNat := u32_add_toNat hme_add
      let safe_limit : UInt32 := if max_len > lookahead then max_len - lookahead else 1
      have hsl_to : safe_limit.toNat =
          if max_len.toNat > lookahead.toNat then max_len.toNat - lookahead.toNat else 1 := by
        by_cases hgt : max_len > lookahead
        · have hgt_n : max_len.toNat > lookahead.toNat := UInt32.lt_iff_toNat_lt.mp hgt
          simp only [safe_limit, hgt, ↓reduceIte, hgt_n]
          exact u32_sub_toNat (by omega)
        · have hng_n : ¬ (max_len.toNat > lookahead.toNat) := by
            intro h; exact hgt (UInt32.lt_iff_toNat_lt.mpr h)
          simp [safe_limit, hgt, hng_n]
      have hsl_le_ml : safe_limit.toNat ≤ max_len.toNat := by
        rw [hsl_to]; by_cases hgt : max_len.toNat > lookahead.toNat <;> simp [hgt] <;> omega
      let n_segs : UInt32 := UInt32.ofNat seg_ends.size
      have hns_ok : raven_len_u32 seg_ends.size = .ok n_segs := u32_len_ok (n := seg_ends.size) (by omega)
      have hns_to : n_segs.toNat = seg_ends.size := u32_ofNat_toNat (by omega)
      have hprefix : choose_segment_cut runes pos max_len seg_ends lookahead =
          (choose_segment_cut__loop0 runes pos seg_ends safe_limit n_segs 0 0 >>= fun t8 =>
            if decide (t8.2.1 > (0 : UInt32)) then
              raven_add_u32 pos t8.2.1
            else
              choose_segment_cut__loop1 runes pos max_len seg_ends n_segs 0 0 >>= fun t14 =>
                if decide (t14.2.1 > (0 : UInt32)) then
                  raven_add_u32 pos t14.2.1
                else
                  choose_segment_cut__loop2 runes pos max_len >>= fun t18 =>
                    match t18.1 with
                    | some raven_r => .ok raven_r
                    | none => .ok max_end) := by
        unfold choose_segment_cut
        by_cases hgt : max_len > lookahead
        · have hlk_le : lookahead.toNat ≤ max_len.toNat := by
            have := UInt32.lt_iff_toNat_lt.mp hgt; omega
          have hsl_eq : max_len - lookahead = safe_limit := by simp [safe_limit, hgt]
          simp only [bind, Except.bind, hn_ok, hm_nz, hp_lt, decide_false, Bool.or_self,
            Bool.false_eq_true, ↓reduceIte, hsub_ok, pure, Except.pure, hsub_nle,
            u32_add_ok hme_add, show pos + max_len = max_end from rfl, hgt, decide_true,
            u32_sub_ok hlk_le, hsl_eq, hns_ok]
          cases choose_segment_cut__loop0 runes pos seg_ends safe_limit n_segs 0 0 with
          | error e => rfl
          | ok v1 =>
            dsimp only
            split
            · rfl
            · cases choose_segment_cut__loop1 runes pos max_len seg_ends n_segs 0 0 with
              | error e => rfl
              | ok v2 =>
                dsimp only
                split
                · rfl
                · cases choose_segment_cut__loop2 runes pos max_len with
                  | error e => rfl
                  | ok v3 => dsimp only; cases v3.1 <;> rfl
        · have hsl_eq : (1 : UInt32) = safe_limit := by simp [safe_limit, hgt]
          simp only [bind, Except.bind, hn_ok, hm_nz, hp_lt, decide_false, Bool.or_self,
            Bool.false_eq_true, ↓reduceIte, hsub_ok, pure, Except.pure, hsub_nle,
            u32_add_ok hme_add, show pos + max_len = max_end from rfl, hgt,
            hsl_eq, hns_ok]
          cases choose_segment_cut__loop0 runes pos seg_ends safe_limit n_segs 0 0 with
          | error e => rfl
          | ok v1 =>
            dsimp only
            split
            · rfl
            · cases choose_segment_cut__loop1 runes pos max_len seg_ends n_segs 0 0 with
              | error e => rfl
              | ok v2 =>
                dsimp only
                split
                · rfl
                · cases choose_segment_cut__loop2 runes pos max_len with
                  | error e => rfl
                  | ok v3 => dsimp only; cases v3.1 <;> rfl
      obtain ⟨b1, j1', hloop0, hb1_eq⟩ :=
        choose_loop0_spec runes pos safe_limit n_segs seg_ends hsz hssz hns_to (by omega)
          seg_ends.size 0 0 (by simp [hns_to]) (by simp)
      have hb1_eq' : b1.toNat = specBestSegEndLe runes pos.toNat safe_limit.toNat seg_ends 0 0 := hb1_eq
      have hb1_props := specBestSegEndLe_props runes pos.toNat safe_limit.toNat seg_ends 0 0 (Or.inl rfl)
      by_cases hb1_pos : b1.toNat > 0
      · have hb1_gt : b1 > 0 := UInt32.lt_iff_toNat_lt.mpr (by
          have : (0 : UInt32).toNat = 0 := rfl; omega)
        have hb1_le : b1.toNat ≤ safe_limit.toNat := by
          rcases hb1_props with h0 | ⟨_, hle, _⟩
          · rw [← hb1_eq'] at h0; omega
          · rw [← hb1_eq'] at hle; exact hle
        have h_pb1 : pos.toNat + b1.toNat < 4294967296 := by omega
        refine ⟨pos + b1, ?_, ?_⟩
        · rw [hprefix]; simp [bind, Except.bind, hloop0, hb1_gt, u32_add_ok h_pb1]
        · unfold specChooseSegmentCut
          simp only [hg1, hfit, ↓reduceIte]
          simp only [← hsl_to, ← hb1_eq', hb1_pos, ↓reduceIte]
          exact u32_add_toNat h_pb1
      · have hb1_ng : ¬ (b1 > 0) := by
          intro h; have := UInt32.lt_iff_toNat_lt.mp h; have : (0 : UInt32).toNat = 0 := rfl; omega
        obtain ⟨b2, j2', hloop1, hb2_eq⟩ :=
          choose_loop1_spec runes pos max_len n_segs seg_ends hsz hssz hns_to (by omega)
            seg_ends.size 0 0 (by simp [hns_to]) (by simp)
        have hb2_eq' : b2.toNat = specBestSegEndLt runes pos.toNat max_len.toNat seg_ends 0 0 := hb2_eq
        have hb2_props := specBestSegEndLt_props runes pos.toNat max_len.toNat seg_ends 0 0 (Or.inl rfl)
        by_cases hb2_pos : b2.toNat > 0
        · have hb2_gt : b2 > 0 := UInt32.lt_iff_toNat_lt.mpr (by
            have : (0 : UInt32).toNat = 0 := rfl; omega)
          have hb2_lt : b2.toNat < max_len.toNat := by
            rcases hb2_props with h0 | ⟨_, hlt, _⟩
            · rw [← hb2_eq'] at h0; omega
            · rw [← hb2_eq'] at hlt; exact hlt
          have h_pb2 : pos.toNat + b2.toNat < 4294967296 := by omega
          refine ⟨pos + b2, ?_, ?_⟩
          · rw [hprefix]; simp [bind, Except.bind, hloop0, hb1_ng, hloop1, hb2_gt, u32_add_ok h_pb2]
          · unfold specChooseSegmentCut
            simp only [hg1, hfit, ↓reduceIte]
            simp only [← hsl_to, ← hb1_eq', hb1_pos, ← hb2_eq', hb2_pos, ↓reduceIte]
            exact u32_add_toNat h_pb2
        · have hb2_ng : ¬ (b2 > 0) := by
            intro h; have := UInt32.lt_iff_toNat_lt.mp h; have : (0 : UInt32).toNat = 0 := rfl; omega
          obtain ⟨r3, rem3', hloop2, hpost2⟩ :=
            choose_loop2_spec runes pos hsz max_len.toNat max_len rfl (by omega)
          rcases hpost2 with ⟨hr3, hs3⟩ | ⟨c3, hr3, hs3⟩
          · subst hr3
            refine ⟨max_end, ?_, ?_⟩
            · rw [hprefix]
              simp [bind, Except.bind, hloop0, hb1_ng, hloop1, hb2_ng, hloop2]
            · unfold specChooseSegmentCut
              simp only [hg1, hfit, ↓reduceIte]
              simp only [← hsl_to, ← hb1_eq', hb1_pos, ← hb2_eq', hb2_pos, hs3, ↓reduceIte]
              exact hme_to
          · subst hr3
            refine ⟨c3, ?_, ?_⟩
            · rw [hprefix]
              simp [bind, Except.bind, hloop0, hb1_ng, hloop1, hb2_ng, hloop2]
            · unfold specChooseSegmentCut
              simp only [hg1, hfit, ↓reduceIte]
              simp only [← hsl_to, ← hb1_eq', hb1_pos, ← hb2_eq', hb2_pos, hs3, ↓reduceIte]

/-- High-level progress, limit, and protected-span safety theorem for `choose_segment_cut`. -/
theorem choose_segment_cut_progress_safe (runes : Array UInt32) (pos max_len : UInt32)
    (seg_ends : Array UInt16) (lookahead : UInt32) (cut : UInt32)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat)
    (hssz : seg_ends.size ≤ MAX_SEGMENTS.toNat)
    (hpos : pos.toNat < runes.size)
    (hml : max_len.toNat > 0)
    (hres : choose_segment_cut runes pos max_len seg_ends lookahead = .ok cut) :
    pos.toNat < cut.toNat ∧
    cut.toNat ≤ runes.size ∧
    cut.toNat ≤ pos.toNat + max_len.toNat ∧
    (runes.size - pos.toNat > max_len.toNat →
      (∃ c : Nat, pos.toNat < c ∧ c ≤ pos.toNat + max_len.toNat ∧ specSafeCut runes c) →
      specSafeCut runes cut.toNat) := by
  obtain ⟨cut', hok, hspec⟩ := choose_segment_cut_spec runes pos max_len seg_ends lookahead hsz hssz
  rw [hres] at hok; injection hok with heq; subst heq
  rw [hspec]
  unfold specChooseSegmentCut
  have hng1 : ¬ (max_len.toNat = 0 ∨ pos.toNat ≥ runes.size) := by omega
  simp only [hng1, ↓reduceIte]
  by_cases hfit : runes.size - pos.toNat ≤ max_len.toNat
  · simp only [hfit, ↓reduceIte]
    refine ⟨by omega, Nat.le_refl _, by omega, fun hgt _ => by omega⟩
  · simp only [hfit, ↓reduceIte]
    have hsl_le : (if max_len.toNat > lookahead.toNat then max_len.toNat - lookahead.toNat else 1) ≤ max_len.toNat := by
      by_cases hgt : max_len.toNat > lookahead.toNat <;> simp [hgt] <;> omega
    have hb1p := specBestSegEndLe_props runes pos.toNat
      (if max_len.toNat > lookahead.toNat then max_len.toNat - lookahead.toNat else 1) seg_ends 0 0 (Or.inl rfl)
    by_cases hb1 : specBestSegEndLe runes pos.toNat
        (if max_len.toNat > lookahead.toNat then max_len.toNat - lookahead.toNat else 1) seg_ends 0 0 > 0
    · simp only [hb1, ↓reduceIte]
      rcases hb1p with h0 | ⟨hpos1, hle1, hsafe1⟩
      · omega
      · exact ⟨by omega, by omega, by omega, fun _ _ => hsafe1⟩
    · simp only [hb1, ↓reduceIte]
      have hb2p := specBestSegEndLt_props runes pos.toNat max_len.toNat seg_ends 0 0 (Or.inl rfl)
      by_cases hb2 : specBestSegEndLt runes pos.toNat max_len.toNat seg_ends 0 0 > 0
      · simp only [hb2, ↓reduceIte]
        rcases hb2p with h0 | ⟨hpos2, hlt2, hsafe2⟩
        · omega
        · exact ⟨by omega, by omega, by omega, fun _ _ => hsafe2⟩
      · simp only [hb2, ↓reduceIte]
        cases h3 : specFindAnySafeCut runes pos.toNat max_len.toNat with
        | some c =>
          dsimp only
          have hp3 := specFindAnySafeCut_some runes pos.toNat max_len.toNat c h3
          exact ⟨hp3.1, by omega, hp3.2.1, fun _ _ => hp3.2.2⟩
        | none =>
          dsimp only
          have hn3 := specFindAnySafeCut_none runes pos.toNat max_len.toNat h3
          refine ⟨by omega, by omega, Nat.le_refl _, ?_⟩
          intro _ ⟨c, hc1, hc2, hcs⟩
          exact absurd hcs (hn3 c hc1 hc2)

theorem choose_segment_cut_ok (runes : Array UInt32) (pos max_len : UInt32)
    (seg_ends : Array UInt16) (lookahead : UInt32)
    (hsz : runes.size ≤ MAX_LONG_RUNES.toNat)
    (hssz : seg_ends.size ≤ MAX_SEGMENTS.toNat) :
    choose_segment_cut_no_fault runes pos max_len seg_ends lookahead := by
  obtain ⟨cut, hcut, _⟩ := choose_segment_cut_spec runes pos max_len seg_ends lookahead hsz hssz
  unfold choose_segment_cut_no_fault; rw [hcut]; rfl

theorem choose_segment_cut_ok_witness :
    ∃ (runes : Array UInt32) (_ _ : UInt32) (seg_ends : Array UInt16) (_ : UInt32),
      ∃ (_ : runes.size ≤ MAX_LONG_RUNES.toNat),
      ∃ (_ : seg_ends.size ≤ MAX_SEGMENTS.toNat),
        True :=
  ⟨#[], 0, 0, #[], 0, by decide, by decide, trivial⟩

end Segs

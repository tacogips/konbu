import proofs.extracted.Lattice

namespace Lattice

-- ============================================================================
-- Independent specifications
-- ============================================================================

/-- Bounded, bucketed lattice preconditions established by `konbu-dict verify` and `engine` (design 4.2, 5.4). -/
def BoundedLattice (nodes : Array Node) (end_offsets : Array UInt32) (reading_len : UInt16)
    (bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16) (pos_count : UInt32) : Prop :=
  nodes.size ≤ MAX_NODES.toNat ∧
  reading_len.toNat ≤ MAX_READING.toNat ∧
  pos_count.toNat ≤ MAX_POS_COUNT.toNat ∧
  bos_rid.toNat < pos_count.toNat ∧
  eos_lid.toNat < pos_count.toNat ∧
  conns.size = pos_count.toNat * pos_count.toNat ∧
  penalties.size = pos_count.toNat * 2 ∧
  end_offsets.size = reading_len.toNat + 2 ∧
  (∀ (i : Nat) (hi : i < conns.size), (0 : Int) ≤ conns[i].toInt ∧ conns[i].toInt ≤ MAX_CONN_COST.toInt) ∧
  (∀ (i : Nat) (hi : i < penalties.size), penalties[i].toNat ≤ MAX_PENALTY.toNat) ∧
  (∀ (p : Nat) (hp : p < end_offsets.size), end_offsets[p].toNat ≤ nodes.size) ∧
  (∀ (p : Nat) (hp : p + 1 < end_offsets.size), end_offsets[p].toNat ≤ end_offsets[p + 1].toNat) ∧
  (∀ (u : Nat) (hu : u < nodes.size),
    let nd := nodes[u]
    nd.start.toNat < nd.u_end.toNat ∧
    nd.u_end.toNat ≤ reading_len.toNat ∧
    nd.lid.toNat < pos_count.toNat ∧
    nd.rid.toNat < pos_count.toNat ∧
    nd.wcost.toNat ≤ MAX_WORD_COST.toNat ∧
    (∀ (hb1 : nd.u_end.toNat < end_offsets.size) (hb2 : nd.u_end.toNat + 1 < end_offsets.size),
      end_offsets[nd.u_end.toNat].toNat ≤ u ∧ u < end_offsets[nd.u_end.toNat + 1].toNat))

/-- Independent tiling predicate: `path` covers `[0, reading_len)` with valid nodes in order without gaps or overlaps. -/
def Tiles (nodes : Array Node) (path : Array UInt32) (reading_len : UInt16) : Prop :=
  if reading_len = 0 then
    path.size = 0
  else
    path.size > 0 ∧
    (∀ (i : Nat) (hi : i < path.size),
      ∃ (hn : path[i].toNat < nodes.size),
        nodes[path[i].toNat].start.toNat < nodes[path[i].toNat].u_end.toNat ∧
        nodes[path[i].toNat].u_end.toNat ≤ reading_len.toNat) ∧
    (∀ (h0 : 0 < path.size) (hn0 : path[0].toNat < nodes.size),
      nodes[path[0].toNat].start = 0) ∧
    (∀ (hl : path.size - 1 < path.size) (hnl : path[path.size - 1].toNat < nodes.size),
      nodes[path[path.size - 1].toNat].u_end = reading_len) ∧
    (∀ (i : Nat) (h1 : i < path.size) (h2 : i + 1 < path.size)
       (hn1 : path[i].toNat < nodes.size) (hn2 : path[i + 1].toNat < nodes.size),
      nodes[path[i].toNat].u_end = nodes[path[i + 1].toNat].start)

/-- Exact mathematical edge cost between `rid` and `lid` from dense connection matrix. -/
def specConn (conns : Array Int16) (pos_count : Nat) (rid lid : UInt16) : Int :=
  if h : rid.toNat * pos_count + lid.toNat < conns.size then
    (conns[rid.toNat * pos_count + lid.toNat]'h).toInt
  else 0

/-- Exact mathematical prefix penalty for `lid`. -/
def specPrefPen (penalties : Array UInt16) (lid : UInt16) : Int :=
  if h : lid.toNat * 2 < penalties.size then
    ((penalties[lid.toNat * 2]'h).toNat : Int)
  else 0

/-- Exact mathematical suffix penalty for `rid`. -/
def specSuffPen (penalties : Array UInt16) (rid : UInt16) : Int :=
  if h : rid.toNat * 2 + 1 < penalties.size then
    ((penalties[rid.toNat * 2 + 1]'h).toNat : Int)
  else 0

/-- Exact mathematical sum of internal edges and word costs from index `i` to end of `path`. -/
def specPathCostRest (nodes : Array Node) (path : Array UInt32) (conns : Array Int16)
    (pos_count : Nat) (prev_rid : UInt16) (i : Nat) : Int :=
  if h : i < path.size then
    let nid := path[i].toNat
    if hn : nid < nodes.size then
      let nd := nodes[nid]'hn
      specConn conns pos_count prev_rid nd.lid + (nd.wcost.toNat : Int) +
        specPathCostRest nodes path conns pos_count nd.rid (i + 1)
    else 0
  else 0
termination_by path.size - i

/-- Exact mathematical total path cost: BOS edge + prefix penalty + words + edges + suffix penalty + EOS edge. -/
def specPathCost (nodes : Array Node) (path : Array UInt32) (bos_rid eos_lid : UInt16)
    (conns : Array Int16) (penalties : Array UInt16) (pos_count : Nat) : Int :=
  if h0 : 0 < path.size then
    let nid0 := path[0].toNat
    if hn0 : nid0 < nodes.size then
      let first := nodes[nid0]'hn0
      let lastNid := path[path.size - 1].toNat
      let lastRid := if hnl : lastNid < nodes.size then (nodes[lastNid]'hnl).rid else first.rid
      specConn conns pos_count bos_rid first.lid + specPrefPen penalties first.lid + (first.wcost.toNat : Int) +
        specPathCostRest nodes path conns pos_count first.rid 1 +
        specSuffPen penalties lastRid + specConn conns pos_count lastRid eos_lid
    else 0
  else 0

/-- Dual feasibility certificate conditions over `fwd_cost` and `best_cost`. -/
def FeasibleSpec (nodes : Array Node) (end_offsets : Array UInt32) (reading_len : UInt16)
    (bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (best_cost : Int32) : Prop :=
  if reading_len = 0 then
    best_cost.toInt ≤ 0
  else
    (∀ (pos : Nat), 1 ≤ pos → pos ≤ reading_len.toNat →
      ∀ (hp1 : pos < end_offsets.size) (hp2 : pos + 1 < end_offsets.size),
      ∀ (r : Nat), end_offsets[pos].toNat ≤ r → r < end_offsets[pos + 1].toNat →
      ∀ (hr : r < nodes.size) (hrc : r < fwd_cost.size),
        let rn := nodes[r]
        if rn.start = 0 then
          fwd_cost[r].toInt ≤ specConn conns pos_count.toNat bos_rid rn.lid + specPrefPen penalties rn.lid + (rn.wcost.toNat : Int)
        else
          ∀ (hs1 : rn.start.toNat < end_offsets.size) (hs2 : rn.start.toNat + 1 < end_offsets.size),
          ∀ (l : Nat), end_offsets[rn.start.toNat].toNat ≤ l → l < end_offsets[rn.start.toNat + 1].toNat →
          ∀ (hl : l < nodes.size) (hlc : l < fwd_cost.size),
            fwd_cost[l].toInt < INF_COST.toInt →
            fwd_cost[r].toInt ≤ fwd_cost[l].toInt + specConn conns pos_count.toNat nodes[l].rid rn.lid + (rn.wcost.toNat : Int)) ∧
    (∀ (he1 : reading_len.toNat < end_offsets.size) (he2 : reading_len.toNat + 1 < end_offsets.size),
      ∀ (u : Nat), end_offsets[reading_len.toNat].toNat ≤ u → u < end_offsets[reading_len.toNat + 1].toNat →
      ∀ (hu : u < nodes.size) (huc : u < fwd_cost.size),
        fwd_cost[u].toInt < INF_COST.toInt →
        best_cost.toInt ≤ fwd_cost[u].toInt + specSuffPen penalties nodes[u].rid + specConn conns pos_count.toNat nodes[u].rid eos_lid)

/-- Valid `fwd_cost` range: every entry is in `[0, INF_COST]`. -/
def FwdCostBounded (fwd_cost : Array Int32) (n : Nat) : Prop :=
  fwd_cost.size = n ∧
  ∀ (i : Nat) (hi : i < fwd_cost.size), (0 : Int) ≤ fwd_cost[i].toInt ∧ fwd_cost[i].toInt ≤ INF_COST.toInt

/-- Binary min-heap ordering on `heap[0..sz)`. -/
def HeapOrd (heap : Array Heap_Entry) (sz : Nat) : Prop :=
  sz ≤ heap.size ∧
  ∀ (c : Nat), c < sz → c > 0 →
    ∀ (hp : (c - 1) / 2 < heap.size) (hcb : c < heap.size),
      (heap[(c - 1) / 2]'hp).f_cost.toInt ≤ (heap[c]'hcb).f_cost.toInt

/-- Exact multiplicity of `x` in `heap[0..sz)`. -/
def countIn (heap : Array Heap_Entry) (sz : Nat) (x : Heap_Entry) : Nat :=
  match sz with
  | 0 => 0
  | n + 1 =>
    countIn heap n x + (if h : n < heap.size then (if heap[n]'h = x then 1 else 0) else 0)

-- ============================================================================
-- Helper lemmas
-- ============================================================================

private theorem getElem_congr {α : Type} (a : Array α) {i j : Nat} (h : i = j)
    (hi : i < a.size) (hj : j < a.size) : a[i]'hi = a[j]'hj := by
  subst h; rfl

private theorem u32_eq {a b : UInt32} (h : a.toNat = b.toNat) : a = b :=
  UInt32.toNat_inj.mp h

private theorem ebind_ok {ε α β : Type} (a : α) (f : α → Except ε β) :
    (Except.ok a >>= f) = f a := rfl

private theorem pbind_ok {ε α β : Type} (a : α) (f : α → Except ε β) :
    ((pure a : Except ε α) >>= f) = f a := rfl

private theorem array_set_get {α : Type} (a : Array α) (idx : Nat) (x : α) (hi : idx < a.size)
    (k : Nat) (hk : k < (a.set idx x hi).size) :
    (a.set idx x hi)[k]'hk = if k = idx then x else a[k]'(by rw [Array.size_set] at hk; exact hk) := by
  by_cases h : k = idx
  · subst h; simp
  · simp [h, Array.getElem_set_ne hi (by rw [Array.size_set] at hk; exact hk) (Ne.symm h)]

private theorem u32_len_ok {n : Nat} (h : n ≤ 4294967295) :
    raven_len_u32 n = .ok (UInt32.ofNat n) := by
  unfold raven_len_u32; simp [h]

private theorem u32_add_ok {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    raven_add_u32 a b = .ok (a + b) := by
  unfold raven_add_u32; simp [h]

private theorem u32_sub_ok {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    raven_sub_u32 a b = .ok (a - b) := by
  unfold raven_sub_u32; simp [h]

private theorem u32_mul_ok {a b : UInt32} (h : a.toNat * b.toNat < 4294967296) :
    raven_mul_u32 a b = .ok (a * b) := by
  unfold raven_mul_u32; simp [h]

private theorem u16_add_ok {a b : UInt16} (h : a.toNat + b.toNat < 65536) :
    raven_add_u16 a b = .ok (a + b) := by
  unfold raven_add_u16; simp [h]

private theorem u32_ofNat_toNat {n : Nat} (h : n < 4294967296) :
    (UInt32.ofNat n).toNat = n := by
  simp [UInt32.toNat_ofNat', h]

private theorem u32_add_toNat {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    (a + b).toNat = a.toNat + b.toNat := by
  rw [UInt32.toNat_add]; exact Nat.mod_eq_of_lt h

private theorem u32_sub_toNat {a b : UInt32} (h : b.toNat ≤ a.toNat) :
    (a - b).toNat = a.toNat - b.toNat :=
  UInt32.toNat_sub_of_le a b (UInt32.le_iff_toNat_le.mpr h)

private theorem u32_mul_toNat {a b : UInt32} (h : a.toNat * b.toNat < 4294967296) :
    (a * b).toNat = a.toNat * b.toNat := by
  rw [UInt32.toNat_mul]; exact Nat.mod_eq_of_lt h

private theorem u16_add_toNat {a b : UInt16} (h : a.toNat + b.toNat < 65536) :
    (a + b).toNat = a.toNat + b.toNat := by
  rw [UInt16.toNat_add]; exact Nat.mod_eq_of_lt h

private theorem ofint_u32_nat (n : Nat) (h : n < 4294967296) :
    raven_ofint_u32 (n : Int) = UInt32.ofNat n := by
  unfold raven_ofint_u32
  have h1 : ((n : Int) % (4294967296 : Int)) = (n : Int) := Int.emod_eq_of_lt (by omega) (by omega)
  rw [h1, Int.toNat_natCast]

private theorem wrapx_u32_nat (n : Nat) (h : n < 4294967296) :
    raven_wrapx_u32 (n : Int) = (n : Int) := by
  unfold raven_wrapx_u32
  exact Int.emod_eq_of_lt (by omega) (by omega)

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

private theorem conn_idx_lt (rid lid : UInt16) (pos_count : UInt32)
    (hr : rid.toNat < pos_count.toNat) (hl : lid.toNat < pos_count.toNat)
    (hp : pos_count.toNat ≤ MAX_POS_COUNT.toNat) :
    rid.toNat * pos_count.toNat + lid.toNat < pos_count.toNat * pos_count.toNat ∧
    rid.toNat * pos_count.toNat + lid.toNat < 4294967296 := by
  have hmp : MAX_POS_COUNT.toNat = 2672 := rfl
  have h1 : (rid.toNat + 1) * pos_count.toNat ≤ pos_count.toNat * pos_count.toNat :=
    Nat.mul_le_mul_right pos_count.toNat hr
  have h2 : rid.toNat * pos_count.toNat + pos_count.toNat = (rid.toNat + 1) * pos_count.toNat := by
    rw [Nat.succ_mul]
  have h3 : pos_count.toNat * pos_count.toNat ≤ 2672 * 2672 :=
    Nat.mul_le_mul hp hp
  omega

private theorem conn_i32_ok (conns : Array Int16) (pos_count : UInt32) (rid lid : UInt16)
    (hsz : conns.size = pos_count.toNat * pos_count.toNat)
    (hr : rid.toNat < pos_count.toNat) (hl : lid.toNat < pos_count.toNat)
    (hp : pos_count.toNat ≤ MAX_POS_COUNT.toNat) :
    ∃ (c : Int16),
      (do
        let x6 ← (do
          let x5 ← (do
            let x4 ← (do
              let x3 ← raven_mul_u32 (raven_ofint_u32 (rid.toNat : Int)) pos_count
              raven_add_u32 x3 (raven_ofint_u32 (lid.toNat : Int)))
            pure (x4.toNat : Int))
          raven_aget conns x5)
        pure (raven_ofint_i32 x6.toInt)) = .ok (raven_ofint_i32 c.toInt) ∧
      c.toInt = specConn conns pos_count.toNat rid lid := by
  have hmp : MAX_POS_COUNT.toNat = 2672 := rfl
  have hidx := conn_idx_lt rid lid pos_count hr hl hp
  have hrc : rid.toNat < 4294967296 := by omega
  have hlc : lid.toNat < 4294967296 := by omega
  have hrmul : (UInt32.ofNat rid.toNat).toNat * pos_count.toNat < 4294967296 := by
    rw [u32_ofNat_toNat hrc]; omega
  have hmto : (UInt32.ofNat rid.toNat * pos_count).toNat = rid.toNat * pos_count.toNat := by
    rw [u32_mul_toNat hrmul, u32_ofNat_toNat hrc]
  have hadd : (UInt32.ofNat rid.toNat * pos_count).toNat + (UInt32.ofNat lid.toNat).toNat < 4294967296 := by
    rw [hmto, u32_ofNat_toNat hlc]; omega
  have hato : (UInt32.ofNat rid.toNat * pos_count + UInt32.ofNat lid.toNat).toNat =
      rid.toNat * pos_count.toNat + lid.toNat := by
    rw [u32_add_toNat hadd, hmto, u32_ofNat_toNat hlc]
  have hb : rid.toNat * pos_count.toNat + lid.toNat < conns.size := by omega
  refine ⟨conns[rid.toNat * pos_count.toNat + lid.toNat], ?_, ?_⟩
  · rw [ofint_u32_nat rid.toNat hrc, ofint_u32_nat lid.toNat hlc,
      u32_mul_ok hrmul, ebind_ok, u32_add_ok hadd, ebind_ok, pbind_ok, hato,
      aget_ok_val conns (rid.toNat * pos_count.toNat + lid.toNat) hb, ebind_ok]
    rfl
  · unfold specConn; simp [hb]

private theorem pref_pen_i32_ok (penalties : Array UInt16) (pos_count : UInt32) (lid : UInt16)
    (hsz : penalties.size = pos_count.toNat * 2)
    (hl : lid.toNat < pos_count.toNat) (hp : pos_count.toNat ≤ MAX_POS_COUNT.toNat) :
    ∃ (p : UInt16),
      (do
        let x9 ← (do
          let x8 ← (do
            let x7 ← raven_mul_u32 (raven_ofint_u32 (lid.toNat : Int)) (2 : UInt32)
            pure (x7.toNat : Int))
          raven_aget penalties x8)
        pure (raven_ofint_i32 (x9.toNat : Int))) = .ok (raven_ofint_i32 (p.toNat : Int)) ∧
      (p.toNat : Int) = specPrefPen penalties lid := by
  have hmp : MAX_POS_COUNT.toNat = 2672 := rfl
  have hlc : lid.toNat < 4294967296 := by omega
  have h2 : (2 : UInt32).toNat = 2 := rfl
  have hmul : (UInt32.ofNat lid.toNat).toNat * (2 : UInt32).toNat < 4294967296 := by
    rw [u32_ofNat_toNat hlc, h2]; omega
  have hmto : (UInt32.ofNat lid.toNat * (2 : UInt32)).toNat = lid.toNat * 2 := by
    rw [u32_mul_toNat hmul, u32_ofNat_toNat hlc, h2]
  have hb : lid.toNat * 2 < penalties.size := by omega
  refine ⟨penalties[lid.toNat * 2], ?_, ?_⟩
  · rw [ofint_u32_nat lid.toNat hlc, u32_mul_ok hmul, ebind_ok, pbind_ok, hmto,
      aget_ok_val penalties (lid.toNat * 2) hb, ebind_ok]
    rfl
  · unfold specPrefPen; simp [hb]

private theorem suff_pen_i32_ok (penalties : Array UInt16) (pos_count : UInt32) (rid : UInt16)
    (hsz : penalties.size = pos_count.toNat * 2)
    (hr : rid.toNat < pos_count.toNat) (hp : pos_count.toNat ≤ MAX_POS_COUNT.toNat) :
    ∃ (p : UInt16),
      (do
        let x27 ← (do
          let x26 ← (do
            let x25 ← (do
              let x24 ← raven_mul_u32 (raven_ofint_u32 (rid.toNat : Int)) (2 : UInt32)
              raven_add_u32 x24 (1 : UInt32))
            pure (x25.toNat : Int))
          raven_aget penalties x26)
        pure (raven_ofint_i32 (x27.toNat : Int))) = .ok (raven_ofint_i32 (p.toNat : Int)) ∧
      (p.toNat : Int) = specSuffPen penalties rid := by
  have hmp : MAX_POS_COUNT.toNat = 2672 := rfl
  have hrc : rid.toNat < 4294967296 := by omega
  have h2 : (2 : UInt32).toNat = 2 := rfl
  have h1 : (1 : UInt32).toNat = 1 := rfl
  have hmul : (UInt32.ofNat rid.toNat).toNat * (2 : UInt32).toNat < 4294967296 := by
    rw [u32_ofNat_toNat hrc, h2]; omega
  have hmto : (UInt32.ofNat rid.toNat * (2 : UInt32)).toNat = rid.toNat * 2 := by
    rw [u32_mul_toNat hmul, u32_ofNat_toNat hrc, h2]
  have hadd : (UInt32.ofNat rid.toNat * (2 : UInt32)).toNat + (1 : UInt32).toNat < 4294967296 := by
    rw [hmto, h1]; omega
  have hato : (UInt32.ofNat rid.toNat * (2 : UInt32) + (1 : UInt32)).toNat = rid.toNat * 2 + 1 := by
    rw [u32_add_toNat hadd, hmto, h1]
  have hb : rid.toNat * 2 + 1 < penalties.size := by omega
  refine ⟨penalties[rid.toNat * 2 + 1], ?_, ?_⟩
  · rw [ofint_u32_nat rid.toNat hrc, u32_mul_ok hmul, ebind_ok, u32_add_ok hadd, ebind_ok, pbind_ok, hato,
      aget_ok_val penalties (rid.toNat * 2 + 1) hb, ebind_ok]
    rfl
  · unfold specSuffPen; simp [hb]

-- ============================================================================
-- 1. add_node
-- ============================================================================

theorem add_node_spec (nodes : Array Node) (count : UInt32) (node : Node) (is_fallback : Bool)
    (hcap : nodes.size ≤ MAX_NODES.toNat) :
    ∃ (res : Add_Result) (nodes' : Array Node),
      add_node nodes count node is_fallback = .ok (res, nodes') ∧
      nodes'.size = nodes.size ∧
      let lim := min (if is_fallback then MAX_NODES.toNat else MAX_REGULAR_NODES.toNat) nodes.size
      (count.toNat < lim →
        res.added = true ∧ res.count.toNat = count.toNat + 1 ∧
        (∀ (hb : count.toNat < nodes'.size), nodes'[count.toNat] = node) ∧
        (∀ (j : Nat) (hj : j < nodes.size) (hj' : j < nodes'.size), j ≠ count.toNat → nodes'[j] = nodes[j])) ∧
      (count.toNat ≥ lim →
        res.added = false ∧ res.count = count ∧ nodes' = nodes) := by
  have hmax : MAX_NODES.toNat = 4096 := rfl
  have hreg : MAX_REGULAR_NODES.toNat = 4032 := rfl
  have hlen_ok := u32_len_ok (n := nodes.size) (by omega)
  let cap : UInt32 := UInt32.ofNat nodes.size
  have hcap_to : cap.toNat = nodes.size := u32_ofNat_toNat (by omega)
  let base_lim : UInt32 := if is_fallback then (4096 : UInt32) else (4032 : UInt32)
  let eff_lim : UInt32 := if decide (base_lim > cap) then cap else base_lim
  have heff_to : eff_lim.toNat = min (if is_fallback then MAX_NODES.toNat else MAX_REGULAR_NODES.toNat) nodes.size := by
    have h1 : (4032 : UInt32).toNat = 4032 := rfl
    have h2 : (4096 : UInt32).toNat = 4096 := rfl
    unfold eff_lim base_lim
    cases is_fallback
    · by_cases h : (4032 : UInt32) > cap
      · simp only [Bool.false_eq_true, ↓reduceIte, h, decide_true]; have := UInt32.lt_iff_toNat_lt.mp h; omega
      · simp only [Bool.false_eq_true, ↓reduceIte, h, decide_false]
        have : ¬ (cap.toNat < (4032 : UInt32).toNat) := fun hc => h (UInt32.lt_iff_toNat_lt.mpr hc); omega
    · by_cases h : (4096 : UInt32) > cap
      · simp only [↓reduceIte, h, decide_true]; have := UInt32.lt_iff_toNat_lt.mp h; omega
      · simp only [↓reduceIte, h, decide_false, Bool.false_eq_true]
        have : ¬ (cap.toNat < (4096 : UInt32).toNat) := fun hc => h (UInt32.lt_iff_toNat_lt.mpr hc); omega
  have hadd_eval : add_node nodes count node is_fallback =
      (if decide (count ≥ eff_lim) then pure ({ count := count, added := false }, nodes)
       else do
         let _ ← raven_aget nodes (count.toNat : Int)
         let nodes ← raven_aset nodes (count.toNat : Int) node
         let t4 ← (do let x3 ← raven_add_u32 count (1 : UInt32); pure ({ count := x3, added := true } : Add_Result))
         pure (t4, nodes)) := by
    unfold add_node
    cases is_fallback
    · dsimp only
      simp only [Bool.false_eq_true, ↓reduceIte]
      rw [hlen_ok, ebind_ok, show UInt32.ofNat nodes.size = cap from rfl]
      by_cases h : (4032 : UInt32) > cap
      · have heff : eff_lim = cap := by unfold eff_lim base_lim; simp [h]
        rw [heff]; simp only [h, decide_true, ↓reduceIte]
      · have heff : eff_lim = 4032 := by unfold eff_lim base_lim; simp [h]
        rw [heff]; simp only [h, decide_false, Bool.false_eq_true, ↓reduceIte]
    · dsimp only
      simp only [↓reduceIte]
      rw [hlen_ok, ebind_ok, show UInt32.ofNat nodes.size = cap from rfl]
      by_cases h : (4096 : UInt32) > cap
      · have heff : eff_lim = cap := by unfold eff_lim base_lim; simp [h]
        rw [heff]; simp only [h, decide_true, ↓reduceIte]
      · have heff : eff_lim = 4096 := by unfold eff_lim base_lim; simp [h]
        rw [heff]; simp only [h, decide_false, Bool.false_eq_true, ↓reduceIte]
  by_cases hlt : count.toNat < eff_lim.toNat
  · have hcb : count.toNat < nodes.size := by omega
    have h_cadd : count.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_c1 : (count + 1).toNat = count.toNat + 1 := by rw [u32_add_toNat h_cadd]; rfl
    have hnge : ¬ (count ≥ eff_lim) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
    let nodes1 := nodes.set count.toNat node hcb
    refine ⟨{ count := count + 1, added := true }, nodes1, ?_, Array.size_set hcb, ?_, fun h => by omega⟩
    · rw [hadd_eval]
      simp only [hnge, decide_false, Bool.false_eq_true, ↓reduceIte]
      rw [aget_ok_val nodes count.toNat hcb, ebind_ok, aset_ok_val nodes count.toNat node hcb, ebind_ok,
        u32_add_ok h_cadd, ebind_ok, pbind_ok]
      rfl
    · intro _
      refine ⟨rfl, h_c1, fun _ => Array.getElem_set_self hcb, ?_⟩
      intro j hj hj' hne
      exact Array.getElem_set_ne hcb hj (Ne.symm hne)
  · have hge : count ≥ eff_lim := UInt32.le_iff_toNat_le.mpr (by omega)
    refine ⟨{ count := count, added := false }, nodes, ?_, rfl, fun h => by omega, fun _ => ⟨rfl, rfl, rfl⟩⟩
    rw [hadd_eval]
    simp only [hge, decide_true, ↓reduceIte, pure, Except.pure]

theorem add_node_ok (nodes : Array Node) (count : UInt32) (node : Node) (is_fallback : Bool)
    (hcap : nodes.size ≤ MAX_NODES.toNat) :
    add_node_no_fault nodes count node is_fallback := by
  obtain ⟨r, n', hr, _⟩ := add_node_spec nodes count node is_fallback hcap
  unfold add_node_no_fault; rw [hr]; rfl

theorem add_node_ok_witness :
    ∃ (nodes : Array Node) (_ : UInt32) (_ : Node) (_ : Bool),
      ∃ (_ : nodes.size ≤ MAX_NODES.toNat),
        True :=
  ⟨#[], 0, default, false, by decide, trivial⟩

-- ============================================================================
-- 2. relax
-- ============================================================================

theorem relax_least (cur_cost : Int32) (cur_prev : UInt32) (cand_cost : Int32) (cand_prev : UInt32) :
    ∃ r : Relax_Result,
      relax cur_cost cur_prev cand_cost cand_prev = .ok r ∧
      r.cost.toInt = min cur_cost.toInt cand_cost.toInt ∧
      (r.improved = true ↔ cand_cost.toInt < cur_cost.toInt) ∧
      r.prev = (if cand_cost < cur_cost then cand_prev else cur_prev) := by
  by_cases h : cand_cost < cur_cost
  · have hint : cand_cost.toInt < cur_cost.toInt := Int32.lt_iff_toInt_lt.mp h
    refine ⟨{ cost := cand_cost, prev := cand_prev, improved := true }, ?_, ?_, ?_, ?_⟩
    · unfold relax; simp [h, pure, Except.pure]
    · simp; omega
    · simp [hint]
    · simp [h]
  · have hint : ¬ (cand_cost.toInt < cur_cost.toInt) := fun hc => h (Int32.lt_iff_toInt_lt.mpr hc)
    refine ⟨{ cost := cur_cost, prev := cur_prev, improved := false }, ?_, ?_, ?_, ?_⟩
    · unfold relax; simp [h, pure, Except.pure]
    · simp; omega
    · simp [hint]
    · simp [h]

theorem relax_ok (cur_cost : Int32) (cur_prev : UInt32) (cand_cost : Int32) (cand_prev : UInt32) :
    relax_no_fault cur_cost cur_prev cand_cost cand_prev := by
  obtain ⟨r, hr, _⟩ := relax_least cur_cost cur_prev cand_cost cand_prev
  unfold relax_no_fault; rw [hr]; rfl

-- ============================================================================
-- 3. path_ok
-- ============================================================================

private theorem path_ok_loop_done (nodes : Array Node) (path : Array UInt32) (reading_len : UInt16)
    (ncount plen : UInt32) (pos : UInt16) (i : UInt32) (h : ¬ (i < plen)) :
    path_ok__loop0 nodes path reading_len ncount plen pos i = .ok (none, pos, i) := by
  rw [path_ok__loop0]
  simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem path_ok_loop_spec (nodes : Array Node) (path : Array UInt32) (reading_len : UInt16)
    (ncount plen : UInt32)
    (hnc : ncount.toNat = nodes.size)
    (hpl : plen.toNat = path.size) :
    ∀ (rem : Nat) (pos : UInt16) (i : UInt32),
      plen.toNat - i.toNat = rem → i.toNat ≤ plen.toNat →
      ∃ (ropt : Option Bool) (pos' : UInt16) (i' : UInt32),
        path_ok__loop0 nodes path reading_len ncount plen pos i = .ok (ropt, pos', i') ∧
        (ropt = none ∨ ropt = some false) ∧
        (ropt = none ↔
          (∀ (t : Nat), i.toNat ≤ t → (ht : t < path.size) →
            ∃ (hn : path[t].toNat < nodes.size),
              nodes[path[t].toNat].start.toNat < nodes[path[t].toNat].u_end.toNat ∧
              nodes[path[t].toNat].u_end.toNat ≤ reading_len.toNat) ∧
          (∀ (ht : i.toNat < path.size) (hn : path[i.toNat].toNat < nodes.size),
            nodes[path[i.toNat].toNat].start = pos) ∧
          (∀ (t : Nat), i.toNat ≤ t → (h1 : t < path.size) → (h2 : t + 1 < path.size) →
            (hn1 : path[t].toNat < nodes.size) → (hn2 : path[t + 1].toNat < nodes.size) →
            nodes[path[t].toNat].u_end = nodes[path[t + 1].toNat].start)) ∧
        (ropt = none →
          (i.toNat = path.size → pos' = pos) ∧
          (i.toNat < path.size → ∀ (hl : path.size - 1 < path.size) (hnl : path[path.size - 1].toNat < nodes.size),
            pos' = nodes[path[path.size - 1].toNat].u_end)) := by
  intro rem
  induction rem with
  | zero =>
    intro pos i hrem hle
    have hge : ¬ (i < plen) := by intro h; have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨none, pos, i, path_ok_loop_done nodes path reading_len ncount plen pos i hge, Or.inl rfl, ?_, ?_⟩
    · constructor
      · intro _
        refine ⟨fun t ht1 ht2 => by omega, fun ht _ => by omega, fun t ht1 _ h2 _ _ => by omega⟩
      · intro _; rfl
    · intro _; exact ⟨fun _ => rfl, fun h => by omega⟩
  | succ rem ih =>
    intro pos i hrem hle
    have hilt : i.toNat < plen.toNat := by omega
    have hi : i < plen := UInt32.lt_iff_toNat_lt.mpr hilt
    have hib : i.toNat < path.size := by omega
    have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have := UInt32.toNat_lt plen; have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
    have hnonneg : ¬ ((plen.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((plen.toNat : Int) - ((i + 1).toNat : Int) < (plen.toNat : Int) - (i.toNat : Int)) := by
      rw [h_i1]; omega
    let nid := path[i.toNat]
    have hnid_eq : path[i.toNat] = nid := rfl
    by_cases hn_ok : nid.toNat < nodes.size
    · have hnid_n : ¬ (ncount ≤ nid) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
      let nd := nodes[nid.toNat]
      have hnd_eq : nodes[nid.toNat] = nd := rfl
      by_cases hstep_ok : nd.start = pos ∧ nd.start.toNat < nd.u_end.toNat ∧ nd.u_end.toNat ≤ reading_len.toNat
      · have hc1 : ¬ (nd.start ≠ pos) := fun h => h hstep_ok.1
        have hc2 : ¬ (nd.u_end ≤ nd.start) := fun h => by have := UInt16.le_iff_toNat_le.mp h; omega
        have hc3 : ¬ (reading_len < nd.u_end) := fun h => by have := UInt16.lt_iff_toNat_lt.mp h; omega
        have hbody : path_ok__loop0_body nodes path reading_len ncount plen pos i = .ok (0, none, nd.u_end, i + 1) := by
          unfold path_ok__loop0_body; dsimp only
          rw [aget_ok_val path i.toNat hib, ebind_ok, hnid_eq]
          simp only [hnid_n, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [aget_ok_val nodes nid.toNat hn_ok, ebind_ok, hnd_eq]
          simp [hc1, hc2, hc3, u32_add_ok h_iadd, bind, Except.bind, pure, Except.pure]
        have hdec : path_ok__loop0_m nodes path reading_len ncount plen nd.u_end (i + 1) <
                    path_ok__loop0_m nodes path reading_len ncount plen pos i := by
          unfold path_ok__loop0_m path_ok__loop0_measure; simp only [pure, Except.pure]; rw [h_i1]; omega
        have hstep : path_ok__loop0 nodes path reading_len ncount plen pos i =
            path_ok__loop0 nodes path reading_len ncount plen nd.u_end (i + 1) := by
          rw [path_ok__loop0]
          simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            path_ok__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
            hstrict, hdec, ↓reduceDIte]
          rfl
        obtain ⟨ropt, pos', i', hok, hor, hiff, hpos_end⟩ := ih nd.u_end (i + 1) (by omega) (by omega)
        refine ⟨ropt, pos', i', by rw [hstep, hok], hor, ?_, ?_⟩
        · rw [hiff]
          constructor
          · intro ⟨hall, hfirst, hadj⟩
            refine ⟨?_, ?_, ?_⟩
            · intro t ht1 ht2
              by_cases hti : t = i.toNat
              · subst hti; exact ⟨hn_ok, hstep_ok.2.1, hstep_ok.2.2⟩
              · exact hall t (by omega) ht2
            · intro _ _; exact hstep_ok.1
            · intro t ht1 h1 h2 hn1 hn2
              by_cases hti : t = i.toNat
              · subst hti
                have hp_eq : path[(i + 1).toNat]'(by omega) = path[i.toNat + 1]'h2 := getElem_congr path h_i1 (by omega) h2
                have hn2' : (path[(i + 1).toNat]'(by omega)).toNat < nodes.size := by rw [hp_eq]; exact hn2
                have hnext := hfirst (by omega) hn2'
                have hnx : nodes[(path[(i + 1).toNat]'(by omega)).toNat]'hn2' = nodes[(path[i.toNat + 1]'h2).toNat]'hn2 :=
                  getElem_congr nodes (congrArg UInt32.toNat hp_eq) hn2' hn2
                rw [hnx] at hnext
                exact hnext.symm
              · exact hadj t (by omega) h1 h2 hn1 hn2
          · intro ⟨hall, hfirst, hadj⟩
            refine ⟨fun t ht1 ht2 => hall t (by omega) ht2, ?_, fun t ht1 h1 h2 hn1 hn2 => hadj t (by omega) h1 h2 hn1 hn2⟩
            intro ht hn
            have hp_eq : path[i.toNat + 1]'(by omega) = path[(i + 1).toNat]'ht := getElem_congr path h_i1.symm (by omega) ht
            have hn' : (path[i.toNat + 1]'(by omega)).toNat < nodes.size := by rw [hp_eq]; exact hn
            have hprev := hadj i.toNat (Nat.le_refl _) hib (by omega) hn_ok hn'
            have hnx : nodes[(path[i.toNat + 1]'(by omega)).toNat]'hn' = nodes[(path[(i + 1).toNat]'ht).toNat]'hn :=
              getElem_congr nodes (congrArg UInt32.toNat hp_eq) hn' hn
            rw [hnx] at hprev; exact hprev.symm
        · intro hnone
          refine ⟨fun h => by omega, ?_⟩
          intro _ hl hnl
          by_cases hlast : (i + 1).toNat = path.size
          · have hpe := (hpos_end hnone).1 hlast
            have hi_last : path.size - 1 = i.toNat := by omega
            have hp_last : path[path.size - 1]'hl = path[i.toNat]'hib := getElem_congr path hi_last hl hib
            have heq_nd : nodes[(path[path.size - 1]'hl).toNat]'hnl = nd :=
              getElem_congr nodes (congrArg UInt32.toNat hp_last) hnl hn_ok
            rw [hpe, heq_nd]
          · exact (hpos_end hnone).2 (by omega) hl hnl
      · have hbad_b : ((decide (nd.start ≠ pos) || decide (nd.u_end ≤ nd.start)) || decide (nd.u_end > reading_len)) = true := by
          by_cases c1 : nd.start = pos
          · by_cases c2 : nd.start.toNat < nd.u_end.toNat
            · have hnot3 : ¬ (nd.u_end.toNat ≤ reading_len.toNat) := fun h3 => hstep_ok ⟨c1, c2, h3⟩
              have c3 : nd.u_end > reading_len := UInt16.lt_iff_toNat_lt.mpr (by omega)
              simp [c3]
            · have c2' : nd.u_end ≤ nd.start := UInt16.le_iff_toNat_le.mpr (by omega)
              simp [c2']
          · simp [c1]
        have hbody : path_ok__loop0_body nodes path reading_len ncount plen pos i = .ok (2, some false, pos, i) := by
          unfold path_ok__loop0_body; dsimp only
          rw [aget_ok_val path i.toNat hib, ebind_ok, hnid_eq]
          simp only [hnid_n, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [aget_ok_val nodes nid.toNat hn_ok, ebind_ok, hnd_eq]
          simp only [hbad_b, ↓reduceIte, pure, Except.pure]
        have hres : path_ok__loop0 nodes path reading_len ncount plen pos i = .ok (some false, pos, i) := by
          rw [path_ok__loop0]
          simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            path_ok__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        refine ⟨some false, pos, i, hres, Or.inr rfl, ?_, fun h => by cases h⟩
        constructor
        · intro h; cases h
        · intro ⟨hall, hfirst, _⟩
          obtain ⟨_, hb1, hb2⟩ := hall i.toNat (Nat.le_refl _) hib
          have hf := hfirst hib hn_ok
          exact absurd ⟨hf, hb1, hb2⟩ hstep_ok
    · have hnid_ge : ncount ≤ nid := UInt32.le_iff_toNat_le.mpr (by omega)
      have hbody : path_ok__loop0_body nodes path reading_len ncount plen pos i = .ok (2, some false, pos, i) := by
        unfold path_ok__loop0_body; dsimp only
        rw [aget_ok_val path i.toNat hib, ebind_ok, hnid_eq]
        simp [hnid_ge, pure, Except.pure]
      have hres : path_ok__loop0 nodes path reading_len ncount plen pos i = .ok (some false, pos, i) := by
        rw [path_ok__loop0]
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          path_ok__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
        rfl
      refine ⟨some false, pos, i, hres, Or.inr rfl, ?_, fun h => by cases h⟩
      constructor
      · intro h; cases h
      · intro ⟨hall, _, _⟩
        obtain ⟨hn', _, _⟩ := hall i.toNat (Nat.le_refl _) hib
        exact absurd hn' hn_ok

private theorem path_ok_iff (nodes : Array Node) (path : Array UInt32) (reading_len : UInt16)
    (hn : nodes.size ≤ 4294967295) (hp : path.size ≤ 4294967295) :
    ∃ res : Bool,
      path_ok nodes path reading_len = .ok res ∧
      (res = true ↔ Tiles nodes path reading_len) := by
  have hnc_ok := u32_len_ok hn
  have hpl_ok := u32_len_ok hp
  have hnc_to : (UInt32.ofNat nodes.size).toNat = nodes.size := u32_ofNat_toNat (by omega)
  have hpl_to : (UInt32.ofNat path.size).toNat = path.size := u32_ofNat_toNat (by omega)
  by_cases hrl0 : reading_len = 0
  · refine ⟨decide (UInt32.ofNat path.size = 0), ?_, ?_⟩
    · unfold path_ok
      simp [hnc_ok, hpl_ok, hrl0, bind, Except.bind, pure, Except.pure]
    · unfold Tiles; simp only [hrl0, ↓reduceIte, decide_eq_true_eq]
      constructor
      · intro h; have := congrArg UInt32.toNat h; rw [hpl_to] at this; exact this
      · intro h; exact u32_eq (by rw [hpl_to, h]; rfl)
  · by_cases hpl0 : path.size = 0
    · have hp_u0 : UInt32.ofNat path.size = 0 := u32_eq (by rw [hpl_to, hpl0]; rfl)
      refine ⟨false, ?_, ?_⟩
      · unfold path_ok
        simp [hnc_ok, hpl_ok, hrl0, hp_u0, bind, Except.bind, pure, Except.pure]
      · unfold Tiles; simp [hrl0, hpl0]
    · have hp_unz : ¬ (UInt32.ofNat path.size = 0) := by
        intro h; have := congrArg UInt32.toNat h; rw [hpl_to] at this
        have : (0 : UInt32).toNat = 0 := rfl; omega
      obtain ⟨ropt, pos', i', hloop, hor, hiff, hpos_end⟩ :=
        path_ok_loop_spec nodes path reading_len (UInt32.ofNat nodes.size) (UInt32.ofNat path.size)
          hnc_to hpl_to path.size 0 0 (by rw [hpl_to]; simp) (by simp)
      cases hor with
      | inl hr =>
        subst hr
        obtain ⟨hall, hfirst, hadj⟩ := hiff.mp rfl
        have hpe := (hpos_end rfl).2 (by have : (0 : UInt32).toNat = 0 := rfl; omega)
        refine ⟨decide (pos' = reading_len), ?_, ?_⟩
        · unfold path_ok
          simp [hnc_ok, hpl_ok, hrl0, hp_unz, hloop, bind, Except.bind, pure, Except.pure]
        · unfold Tiles; simp only [hrl0, ↓reduceIte, decide_eq_true_eq]
          constructor
          · intro hpeq
            refine ⟨by omega, fun t ht => hall t (Nat.zero_le _) ht,
              fun h0 hn0 => hfirst h0 hn0,
              fun hl hnl => by rw [← hpe hl hnl, hpeq],
              fun t h1 h2 hn1 hn2 => hadj t (Nat.zero_le _) h1 h2 hn1 hn2⟩
          · intro ⟨_, _, _, hlast, _⟩
            obtain ⟨hnl, _, _⟩ := hall (path.size - 1) (Nat.zero_le _) (by omega)
            rw [hpe (by omega) hnl]
            exact hlast (by omega) hnl
      | inr hr =>
        subst hr
        refine ⟨false, ?_, ?_⟩
        · unfold path_ok
          simp [hnc_ok, hpl_ok, hrl0, hp_unz, hloop, bind, Except.bind, pure, Except.pure]
        · unfold Tiles; simp only [hrl0, ↓reduceIte, Bool.false_eq_true, false_iff]
          intro ⟨_, hall, hfirst, _, hadj⟩
          have hnone : some false = none := hiff.mpr ⟨
            fun t _ ht => hall t ht,
            fun h0 hn0 => hfirst h0 hn0,
            fun t _ h1 h2 hn1 hn2 => hadj t h1 h2 hn1 hn2⟩
          cases hnone

theorem path_ok_sound (nodes : Array Node) (path : Array UInt32) (reading_len : UInt16)
    (hn : nodes.size ≤ 4294967295) (hp : path.size ≤ 4294967295)
    (h : path_ok nodes path reading_len = .ok true) :
    Tiles nodes path reading_len := by
  obtain ⟨r, hr, hiff⟩ := path_ok_iff nodes path reading_len hn hp
  rw [h] at hr; injection hr with heq; exact hiff.mp heq.symm

theorem path_ok_complete (nodes : Array Node) (path : Array UInt32) (reading_len : UInt16)
    (hn : nodes.size ≤ 4294967295) (hp : path.size ≤ 4294967295)
    (ht : Tiles nodes path reading_len) :
    path_ok nodes path reading_len = .ok true := by
  obtain ⟨r, hr, hiff⟩ := path_ok_iff nodes path reading_len hn hp
  rw [hr, hiff.mpr ht]

theorem path_ok_ok (nodes : Array Node) (path : Array UInt32) (reading_len : UInt16)
    (hn : nodes.size ≤ 4294967295) (hp : path.size ≤ 4294967295) :
    path_ok_no_fault nodes path reading_len := by
  obtain ⟨r, hr, _⟩ := path_ok_iff nodes path reading_len hn hp
  unfold path_ok_no_fault; rw [hr]; rfl

theorem path_ok_ok_witness :
    ∃ (nodes : Array Node) (path : Array UInt32) (_ : UInt16),
      ∃ (_ : nodes.size ≤ 4294967295),
      ∃ (_ : path.size ≤ 4294967295),
        True :=
  ⟨#[], #[], 0, by decide, by decide, trivial⟩

-- ============================================================================
-- 4. path_cost
-- ============================================================================

private theorem tiles_len_le_reading (nodes : Array Node) (path : Array UInt32) (reading_len : UInt16)
    (ht : Tiles nodes path reading_len) :
    path.size ≤ reading_len.toNat := by
  by_cases h0 : reading_len = 0
  · unfold Tiles at ht; simp [h0] at ht
    rw [ht]; simp
  · unfold Tiles at ht; simp only [h0, ↓reduceIte] at ht
    obtain ⟨hpos, hall, hfirst, _, hadj⟩ := ht
    have hstep : ∀ (i : Nat) (hi : i < path.size)
        (hni : path[i].toNat < nodes.size), i + 1 ≤ nodes[path[i].toNat].u_end.toNat := by
      intro i
      induction i with
      | zero =>
        intro hi hni
        obtain ⟨_, hlt, _⟩ := hall 0 hi
        have hf := congrArg UInt16.toNat (hfirst hi hni)
        have : (0 : UInt16).toNat = 0 := rfl
        omega
      | succ j ih =>
        intro hi hni
        obtain ⟨hnj, _, _⟩ := hall j (by omega)
        have hj_le := ih (by omega) hnj
        have hlink := congrArg UInt16.toNat (hadj j (by omega) hi hnj hni)
        obtain ⟨_, hlt, _⟩ := hall (j + 1) hi
        omega
    obtain ⟨hnl, _, hle⟩ := hall (path.size - 1) (by omega)
    have hlast := hstep (path.size - 1) (by omega) hnl
    omega

private theorem path_cost_loop_done (nodes : Array Node) (path : Array UInt32) (conns : Array Int16)
    (pos_count plen : UInt32) (total : Int32) (prev_rid : UInt16) (i : UInt32) (h : ¬ (i < plen)) :
    path_cost__loop0 nodes path conns pos_count plen total prev_rid i = .ok (none, total, prev_rid, i) := by
  rw [path_cost__loop0]
  simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem path_cost_loop_spec (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16) (pos_count : UInt32)
    (path : Array UInt32) (plen : UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hpl : plen.toNat = path.size)
    (hplen_le : path.size ≤ MAX_READING.toNat)
    (hnodes_ok : ∀ (t : Nat) (ht : t < path.size), path[t].toNat < nodes.size) :
    ∀ (rem : Nat) (total : Int32) (prev_rid : UInt16) (i : UInt32),
      plen.toNat - i.toNat = rem → i.toNat ≤ plen.toNat →
      prev_rid.toNat < pos_count.toNat →
      (0 : Int) ≤ total.toInt →
      total.toInt ≤ ((i.toNat * 2 + 1 : Nat) : Int) * 32767 →
      ∃ (tot' : Int32) (last_rid : UInt16) (i' : UInt32),
        path_cost__loop0 nodes path conns pos_count plen total prev_rid i = .ok (none, tot', last_rid, i') ∧
        tot'.toInt = total.toInt + specPathCostRest nodes path conns pos_count.toNat prev_rid i.toNat ∧
        (0 : Int) ≤ tot'.toInt ∧
        tot'.toInt ≤ ((plen.toNat * 2 + 1 : Nat) : Int) * 32767 ∧
        last_rid.toNat < pos_count.toNat ∧
        (∀ (hi_lt : i.toNat < path.size), last_rid = (nodes[path[path.size - 1].toNat]'(hnodes_ok (path.size - 1) (by omega))).rid) ∧
        (i.toNat = path.size → last_rid = prev_rid) := by
  intro rem
  induction rem with
  | zero =>
    intro total prev_rid i hrem hle hrid hlo hhi
    have heq : i = plen := u32_eq (by omega)
    subst heq
    refine ⟨total, prev_rid, i,
      path_cost_loop_done nodes path conns pos_count i total prev_rid i (UInt32.lt_irrefl i),
      ?_, hlo, hhi, hrid, fun h => by omega, fun _ => rfl⟩
    rw [specPathCostRest]
    have hnot : ¬ (i.toNat < path.size) := by omega
    simp [hnot]
  | succ rem ih =>
    intro total prev_rid i hrem hle hrid hlo hhi
    have hilt : i.toNat < plen.toNat := by omega
    have hi : i < plen := UInt32.lt_iff_toNat_lt.mpr hilt
    have hib : i.toNat < path.size := by omega
    have hnb : path[i.toNat].toNat < nodes.size := hnodes_ok i.toNat hib
    have hmaxr : MAX_READING.toNat = 64 := rfl
    have h_iadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_i1 : (i + 1).toNat = i.toNat + 1 := by rw [u32_add_toNat h_iadd]; rfl
    have hnonneg : ¬ ((plen.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((plen.toNat : Int) - ((i + 1).toNat : Int) < (plen.toNat : Int) - (i.toNat : Int)) := by
      rw [h_i1]; omega
    have ⟨_, _, hpc, _, _, hcsz, _, _, hcbounds, _, _, _, hnd_props⟩ := hb
    let nd := nodes[path[i.toNat].toNat]
    have hnp := hnd_props path[i.toNat].toNat hnb
    have hlid : nd.lid.toNat < pos_count.toNat := hnp.2.2.1
    have hrid' : nd.rid.toNat < pos_count.toNat := hnp.2.2.2.1
    have hwc : nd.wcost.toNat ≤ 32767 := hnp.2.2.2.2.1
    obtain ⟨cval, hclook, hcspec⟩ := conn_i32_ok conns pos_count prev_rid nd.lid hcsz hrid hlid hpc
    have hc_b : (0 : Int) ≤ cval.toInt ∧ cval.toInt ≤ 32767 := by
      have hidx := conn_idx_lt prev_rid nd.lid pos_count hrid hlid hpc
      have hcb := hcbounds (prev_rid.toNat * pos_count.toNat + nd.lid.toNat) (by omega)
      have hmaxc : MAX_CONN_COST.toInt = 32767 := by decide
      have hspec_eq : specConn conns pos_count.toNat prev_rid nd.lid =
          (conns[prev_rid.toNat * pos_count.toNat + nd.lid.toNat]'(by omega)).toInt := by
        unfold specConn; simp [show prev_rid.toNat * pos_count.toNat + nd.lid.toNat < conns.size by omega]
      rw [hcspec, hspec_eq]; omega
    have hci32 : (raven_ofint_i32 cval.toInt).toInt = cval.toInt := i32_ofInt_toInt (by omega) (by omega)
    have hwi32 : (raven_ofint_i32 (nd.wcost.toNat : Int)).toInt = (nd.wcost.toNat : Int) :=
      i32_ofInt_toInt (by omega) (by omega)
    have hadd1 := i32_add_ok (a := raven_ofint_i32 cval.toInt) (b := raven_ofint_i32 (nd.wcost.toNat : Int))
      (by rw [hci32, hwi32]; omega) (by rw [hci32, hwi32]; omega)
    let step_c := raven_ofint_i32 cval.toInt + raven_ofint_i32 (nd.wcost.toNat : Int)
    have hstep_int : step_c.toInt = cval.toInt + (nd.wcost.toNat : Int) := by rw [hadd1.2, hci32, hwi32]
    have hadd2 := i32_add_ok (a := total) (b := step_c) (by rw [hstep_int]; omega) (by rw [hstep_int]; omega)
    let total1 := total + step_c
    have htot1_int : total1.toInt = total.toInt + cval.toInt + (nd.wcost.toNat : Int) := by
      show (total + step_c).toInt = _; rw [hadd2.2, hstep_int]; omega
    have hbody : path_cost__loop0_body nodes path conns pos_count plen total prev_rid i =
        .ok (0, none, total1, nd.rid, i + 1) := by
      unfold path_cost__loop0_body; dsimp only
      rw [aget_ok_val path i.toNat hib, ebind_ok, pbind_ok, aget_ok_val nodes path[i.toNat].toNat hnb, ebind_ok]
      have hnd_eq : nodes[path[i.toNat].toNat] = nd := rfl
      rw [hnd_eq, hclook, ebind_ok, hadd1.1, ebind_ok,
        show raven_ofint_i32 cval.toInt + raven_ofint_i32 (nd.wcost.toNat : Int) = step_c from rfl,
        hadd2.1, ebind_ok, u32_add_ok h_iadd, ebind_ok]
      rfl
    have hdec : path_cost__loop0_m nodes path conns pos_count plen total1 nd.rid (i + 1) <
                path_cost__loop0_m nodes path conns pos_count plen total prev_rid i := by
      unfold path_cost__loop0_m path_cost__loop0_measure; simp only [pure, Except.pure]; rw [h_i1]; omega
    have hstep : path_cost__loop0 nodes path conns pos_count plen total prev_rid i =
        path_cost__loop0 nodes path conns pos_count plen total1 nd.rid (i + 1) := by
      rw [path_cost__loop0]
      simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        path_cost__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
        hstrict, hdec, ↓reduceDIte]
    obtain ⟨tot', last_rid, i', hok, htot_eq, hlo', hhi', hrid_end, hlr_lt, hlr_eq⟩ :=
      ih total1 nd.rid (i + 1) (by omega) (by omega) hrid' (by omega) (by rw [htot1_int, h_i1]; omega)
    refine ⟨tot', last_rid, i', by rw [hstep, hok], ?_, hlo', hhi', hrid_end, ?_, fun h => by omega⟩
    · rw [specPathCostRest]
      simp only [hib, ↓reduceDIte, hnb]
      change tot'.toInt = total.toInt + (specConn conns pos_count.toNat prev_rid nd.lid + (nd.wcost.toNat : Int) +
        specPathCostRest nodes path conns pos_count.toNat nd.rid (i.toNat + 1))
      rw [htot_eq, htot1_int, hcspec, ← h_i1]; omega
    · intro _
      by_cases hlast : (i + 1).toNat = path.size
      · rw [hlr_eq hlast]
        have hi_last : path.size - 1 = i.toNat := by omega
        have hp_last := getElem_congr path hi_last (by omega) hib
        have hn_last := getElem_congr nodes (congrArg UInt32.toNat hp_last) (hnodes_ok (path.size - 1) (by omega)) hnb
        rw [hn_last]
      · exact hlr_lt (by omega)

theorem path_cost_exact (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16) (pos_count : UInt32)
    (path : Array UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (ht : Tiles nodes path reading_len) :
    ∃ r : Int32,
      path_cost nodes path bos_rid eos_lid conns penalties pos_count = .ok r ∧
      r.toInt = specPathCost nodes path bos_rid eos_lid conns penalties pos_count.toNat ∧
      (0 : Int) ≤ r.toInt ∧ r.toInt ≤ MAX_PATH_COST.toInt := by
  have hplen_le_r := tiles_len_le_reading nodes path reading_len ht
  have hmaxr : MAX_READING.toNat = 64 := rfl
  have hmaxp : MAX_PATH_COST.toInt = 6291264 := by decide
  have ⟨_, hrl_le, hpc, hbos, heos, hcsz, hpsz, _, hcbounds, hpbounds, _, _, hnd_props⟩ := hb
  have hplen_le : path.size ≤ MAX_READING.toNat := by omega
  have hlen_ok := u32_len_ok (n := path.size) (by omega)
  have hpl_to : (UInt32.ofNat path.size).toNat = path.size := u32_ofNat_toNat (by omega)
  by_cases h0 : path.size = 0
  · have hp0 : UInt32.ofNat path.size = 0 := u32_eq (by rw [hpl_to, h0]; rfl)
    refine ⟨0, ?_, ?_, by decide, by decide⟩
    · unfold path_cost; simp [hlen_ok, hp0, bind, Except.bind, pure, Except.pure]
    · unfold specPathCost; simp [h0]
  · have hp_nz : ¬ (UInt32.ofNat path.size = 0) := by
      intro h; have := congrArg UInt32.toNat h; rw [hpl_to] at this
      have : (0 : UInt32).toNat = 0 := rfl; omega
    have hrl_nz : reading_len ≠ 0 := by
      intro h; unfold Tiles at ht; simp [h] at ht; subst ht; simp at h0
    have hnodes_ok : ∀ (t : Nat) (ht' : t < path.size), path[t].toNat < nodes.size := by
      intro t ht'
      unfold Tiles at ht; simp only [hrl_nz, ↓reduceIte] at ht
      exact (ht.2.1 t ht').1
    have h0b : 0 < path.size := by omega
    have hn0 : path[0].toNat < nodes.size := hnodes_ok 0 h0b
    have hp0_eq : path[0].toNat < nodes.size := hn0
    let first := nodes[path[0].toNat]
    have hfp := hnd_props path[0].toNat hn0
    have hflid : first.lid.toNat < pos_count.toNat := hfp.2.2.1
    have hfrid : first.rid.toNat < pos_count.toNat := hfp.2.2.2.1
    have hfwc : first.wcost.toNat ≤ 32767 := hfp.2.2.2.2.1
    obtain ⟨bc, hbclook, hbcspec⟩ := conn_i32_ok conns pos_count bos_rid first.lid hcsz hbos hflid hpc
    obtain ⟨pp, hpplook, hppspec⟩ := pref_pen_i32_ok penalties pos_count first.lid hpsz hflid hpc
    have hbc_b : (0 : Int) ≤ bc.toInt ∧ bc.toInt ≤ 32767 := by
      have hidx := conn_idx_lt bos_rid first.lid pos_count hbos hflid hpc
      have hcb := hcbounds (bos_rid.toNat * pos_count.toNat + first.lid.toNat) (by omega)
      have hmaxc : MAX_CONN_COST.toInt = 32767 := by decide
      have hse : specConn conns pos_count.toNat bos_rid first.lid =
          (conns[bos_rid.toNat * pos_count.toNat + first.lid.toNat]'(by omega)).toInt := by
        unfold specConn; simp [show bos_rid.toNat * pos_count.toNat + first.lid.toNat < conns.size by omega]
      rw [hbcspec, hse]; omega
    have hpp_b : pp.toNat ≤ 32767 := by
      have hpb := hpbounds (first.lid.toNat * 2) (by omega)
      have hmaxpe : MAX_PENALTY.toNat = 32767 := rfl
      have hse : specPrefPen penalties first.lid = ((penalties[first.lid.toNat * 2]'(by omega)).toNat : Int) := by
        unfold specPrefPen; simp [show first.lid.toNat * 2 < penalties.size by omega]
      have hpp_eq : (pp.toNat : Int) = ((penalties[first.lid.toNat * 2]'(by omega)).toNat : Int) := by rw [hppspec, hse]
      omega
    have hbc32 : (raven_ofint_i32 bc.toInt).toInt = bc.toInt := i32_ofInt_toInt (by omega) (by omega)
    have hpp32 : (raven_ofint_i32 (pp.toNat : Int)).toInt = (pp.toNat : Int) := i32_ofInt_toInt (by omega) (by omega)
    have hfw32 : (raven_ofint_i32 (first.wcost.toNat : Int)).toInt = (first.wcost.toNat : Int) :=
      i32_ofInt_toInt (by omega) (by omega)
    have ha1 := i32_add_ok (a := raven_ofint_i32 bc.toInt) (b := raven_ofint_i32 (pp.toNat : Int))
      (by rw [hbc32, hpp32]; omega) (by rw [hbc32, hpp32]; omega)
    let t0a := raven_ofint_i32 bc.toInt + raven_ofint_i32 (pp.toNat : Int)
    have ha2 := i32_add_ok (a := t0a) (b := raven_ofint_i32 (first.wcost.toNat : Int))
      (by rw [ha1.2, hbc32, hpp32, hfw32]; omega) (by rw [ha1.2, hbc32, hpp32, hfw32]; omega)
    let tot0 := t0a + raven_ofint_i32 (first.wcost.toNat : Int)
    have htot0_int : tot0.toInt = bc.toInt + (pp.toNat : Int) + (first.wcost.toNat : Int) := by
      rw [ha2.2, ha1.2, hbc32, hpp32, hfw32]
    have h1n : (1 : UInt32).toNat = 1 := rfl
    obtain ⟨tot1, last_rid, i', hloop, htot1_eq, hlo1, hhi1, hlr_lt, hlr_gt, hlr_eq⟩ :=
      path_cost_loop_spec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count
        path (UInt32.ofNat path.size) hb hpl_to hplen_le hnodes_ok (path.size - 1) tot0 first.rid 1
        (by rw [hpl_to, h1n]) (by rw [hpl_to, h1n]; omega) hfrid (by omega) (by rw [h1n]; omega)
    obtain ⟨sp, hsplook, hspspec⟩ := suff_pen_i32_ok penalties pos_count last_rid hpsz hlr_lt hpc
    obtain ⟨ec, heclook, hecspec⟩ := conn_i32_ok conns pos_count last_rid eos_lid hcsz hlr_lt heos hpc
    have hsp_b : sp.toNat ≤ 32767 := by
      have hpb := hpbounds (last_rid.toNat * 2 + 1) (by omega)
      have hmaxpe : MAX_PENALTY.toNat = 32767 := rfl
      have hse : specSuffPen penalties last_rid = ((penalties[last_rid.toNat * 2 + 1]'(by omega)).toNat : Int) := by
        unfold specSuffPen; simp [show last_rid.toNat * 2 + 1 < penalties.size by omega]
      have hsp_eq : (sp.toNat : Int) = ((penalties[last_rid.toNat * 2 + 1]'(by omega)).toNat : Int) := by rw [hspspec, hse]
      omega
    have hec_b : (0 : Int) ≤ ec.toInt ∧ ec.toInt ≤ 32767 := by
      have hidx := conn_idx_lt last_rid eos_lid pos_count hlr_lt heos hpc
      have hcb := hcbounds (last_rid.toNat * pos_count.toNat + eos_lid.toNat) (by omega)
      have hmaxc : MAX_CONN_COST.toInt = 32767 := by decide
      have hse : specConn conns pos_count.toNat last_rid eos_lid =
          (conns[last_rid.toNat * pos_count.toNat + eos_lid.toNat]'(by omega)).toInt := by
        unfold specConn; simp [show last_rid.toNat * pos_count.toNat + eos_lid.toNat < conns.size by omega]
      rw [hecspec, hse]; omega
    have hsp32 : (raven_ofint_i32 (sp.toNat : Int)).toInt = (sp.toNat : Int) := i32_ofInt_toInt (by omega) (by omega)
    have hec32 : (raven_ofint_i32 ec.toInt).toInt = ec.toInt := i32_ofInt_toInt (by omega) (by omega)
    have ha3 := i32_add_ok (a := raven_ofint_i32 (sp.toNat : Int)) (b := raven_ofint_i32 ec.toInt)
      (by rw [hsp32, hec32]; omega) (by rw [hsp32, hec32]; omega)
    let tail_c := raven_ofint_i32 (sp.toNat : Int) + raven_ofint_i32 ec.toInt
    have ha4 := i32_add_ok (a := tot1) (b := tail_c) (by rw [ha3.2, hsp32, hec32]; omega) (by rw [ha3.2, hsp32, hec32]; omega)
    let res := tot1 + tail_c
    have hres_int : res.toInt = tot1.toInt + (sp.toNat : Int) + ec.toInt := by rw [ha4.2, ha3.2, hsp32, hec32]; omega
    have hlast_eq : last_rid = (nodes[path[path.size - 1].toNat]'(hnodes_ok (path.size - 1) (by omega))).rid := by
      by_cases h1sz : path.size = 1
      · have heq := hlr_eq (by rw [h1n, h1sz])
        have hp_last := getElem_congr path (show path.size - 1 = 0 by omega) (by omega) h0b
        have hn_last := getElem_congr nodes (congrArg UInt32.toNat hp_last) (hnodes_ok (path.size - 1) (by omega)) hn0
        rw [heq, hn_last]
      · exact hlr_gt (by rw [h1n]; omega)
    refine ⟨res, ?_, ?_, by rw [hres_int]; omega, by rw [hres_int]; omega⟩
    · unfold path_cost; dsimp only
      rw [hlen_ok, ebind_ok]
      simp only [hp_nz, decide_false, Bool.false_eq_true, ↓reduceIte]
      have h0n : (0 : UInt32).toNat = 0 := rfl
      rw [h0n, aget_ok_val path 0 h0b, ebind_ok, pbind_ok, aget_ok_val nodes path[0].toNat hn0, ebind_ok]
      have hfeq : nodes[path[0].toNat] = first := rfl
      rw [hfeq, hbclook, ebind_ok, hpplook, ebind_ok, ha1.1, ebind_ok,
        show raven_ofint_i32 bc.toInt + raven_ofint_i32 (pp.toNat : Int) = t0a from rfl,
        ha2.1, ebind_ok, show t0a + raven_ofint_i32 (first.wcost.toNat : Int) = tot0 from rfl,
        hloop, ebind_ok, hsplook, ebind_ok, heclook, ebind_ok, ha3.1, ebind_ok,
        show raven_ofint_i32 (sp.toNat : Int) + raven_ofint_i32 ec.toInt = tail_c from rfl,
        ha4.1, ebind_ok]
      rfl
    · unfold specPathCost
      simp only [h0b, ↓reduceDIte, hn0, hnodes_ok (path.size - 1) (by omega)]
      change res.toInt = specConn conns pos_count.toNat bos_rid first.lid + specPrefPen penalties first.lid +
        (first.wcost.toNat : Int) + specPathCostRest nodes path conns pos_count.toNat first.rid 1 +
        specSuffPen penalties (nodes[path[path.size - 1].toNat]'(hnodes_ok (path.size - 1) (by omega))).rid +
        specConn conns pos_count.toNat (nodes[path[path.size - 1].toNat]'(hnodes_ok (path.size - 1) (by omega))).rid eos_lid
      rw [hres_int, htot1_eq, htot0_int, hbcspec, hppspec, hspspec, hecspec, h1n, ← hlast_eq]

theorem path_cost_ok (nodes : Array Node) (path : Array UInt32)
    (bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16) (pos_count : UInt32)
    (hpre : ∃ (end_offsets : Array UInt32) (reading_len : UInt16),
      BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count ∧
      Tiles nodes path reading_len) :
    path_cost_no_fault nodes path bos_rid eos_lid conns penalties pos_count := by
  obtain ⟨eo, rl, hb, ht⟩ := hpre
  obtain ⟨r, hr, _⟩ := path_cost_exact nodes eo rl bos_rid eos_lid conns penalties pos_count path hb ht
  unfold path_cost_no_fault; rw [hr]; rfl

private theorem bounded_empty :
    BoundedLattice #[] #[0, 0] 0 0 0 #[0] #[0, 0] 1 := by
  refine ⟨by decide, by decide, by decide, by decide, by decide, by decide, by decide, by decide,
    fun i hi => by
      have : i = 0 := by have : i < 1 := hi; omega
      subst this; simp [MAX_CONN_COST],
    fun i hi => by
      have : i = 0 ∨ i = 1 := by have : i < 2 := hi; omega
      rcases this with rfl | rfl <;> simp [MAX_PENALTY],
    fun p hp => by
      have : p = 0 ∨ p = 1 := by have : p < 2 := hp; omega
      rcases this with rfl | rfl <;> simp,
    fun p hp => by
      have : p = 0 := by have : p + 1 < 2 := hp; omega
      subst this; simp,
    fun u hu => by have : u < 0 := hu; omega⟩

theorem path_cost_ok_witness :
    ∃ (nodes : Array Node) (path : Array UInt32)
      (bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16) (pos_count : UInt32),
      ∃ (_ : ∃ (end_offsets : Array UInt32) (reading_len : UInt16),
        BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count ∧
        Tiles nodes path reading_len),
        True :=
  ⟨#[], #[], 0, 0, #[0], #[0, 0], 1, ⟨#[0, 0], 0, bounded_empty, by unfold Tiles; simp⟩, trivial⟩

-- ============================================================================
-- 5. feasible (dual optimality certificate)
-- ============================================================================

private theorem feasible_implies_optimal (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (best_cost : Int32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size)
    (hfeas : FeasibleSpec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost)
    (path : Array UInt32) (ht : Tiles nodes path reading_len) :
    best_cost.toInt ≤ specPathCost nodes path bos_rid eos_lid conns penalties pos_count.toNat := by
  by_cases hrl0 : reading_len = 0
  · unfold FeasibleSpec at hfeas; simp [hrl0] at hfeas
    unfold Tiles at ht; simp [hrl0] at ht
    unfold specPathCost; simp [ht]; exact hfeas
  · unfold FeasibleSpec at hfeas; simp only [hrl0, ↓reduceIte] at hfeas
    obtain ⟨hfeas_nodes, hfeas_eos⟩ := hfeas
    unfold Tiles at ht; simp only [hrl0, ↓reduceIte] at ht
    obtain ⟨hpos, hall, hfirst, hlast, hadj⟩ := ht
    obtain ⟨_, hrl_le, hpc, hbos, heos, hcsz, hpsz, heosz, hcbounds, hpbounds, _, _, hnd_props⟩ := hb
    have hplen_le : path.size ≤ reading_len.toNat := by
      have ht' : Tiles nodes path reading_len := by
        unfold Tiles; simp only [hrl0, ↓reduceIte]; exact ⟨hpos, hall, hfirst, hlast, hadj⟩
      exact tiles_len_le_reading nodes path reading_len ht'
    have hmaxr : MAX_READING.toNat = 64 := rfl
    have hinf : INF_COST.toInt = 1000000000 := by decide
    -- Induction on prefix index `k < path.size`:
    -- fwd_cost[path[k]] ≤ cost of prefix path[0..k] (excluding suffix penalty & EOS).
    have hprefix : ∀ (k : Nat) (hk : k < path.size),
        ∃ (hnk : path[k].toNat < nodes.size),
          (fwd_cost[path[k].toNat]'(by rw [hfc.1]; exact hnk)).toInt +
            specPathCostRest nodes path conns pos_count.toNat (nodes[path[k].toNat]'hnk).rid (k + 1) ≤
          specConn conns pos_count.toNat bos_rid (nodes[path[0].toNat]'(hall 0 hpos).1).lid +
            specPrefPen penalties (nodes[path[0].toNat]'(hall 0 hpos).1).lid +
            ((nodes[path[0].toNat]'(hall 0 hpos).1).wcost.toNat : Int) +
            specPathCostRest nodes path conns pos_count.toNat (nodes[path[0].toNat]'(hall 0 hpos).1).rid 1 ∧
          (fwd_cost[path[k].toNat]'(by rw [hfc.1]; exact hnk)).toInt ≤ ((k * 2 + 3 : Nat) : Int) * 32767 := by
      intro k
      induction k with
      | zero =>
        intro hk
        obtain ⟨hn0, hlt0, hle0⟩ := hall 0 hk
        have hnp0 := hnd_props path[0].toNat hn0
        have hst0 := hfirst hk hn0
        have hend0_pos : 1 ≤ nodes[path[0].toNat].u_end.toNat := by omega
        have hbuck := hnp0.2.2.2.2.2 (by omega) (by omega)
        have hf0 := hfeas_nodes nodes[path[0].toNat].u_end.toNat hend0_pos hle0 (by omega) (by omega)
          path[0].toNat hbuck.1 hbuck.2 hn0 (by rw [hfc.1]; exact hn0)
        simp only [hst0, ↓reduceIte] at hf0
        have hbc_b : specConn conns pos_count.toNat bos_rid (nodes[path[0].toNat]'hn0).lid ≤ 32767 := by
          have hidx := conn_idx_lt bos_rid (nodes[path[0].toNat]'hn0).lid pos_count hbos hnp0.2.2.1 hpc
          have hcb := (hcbounds (bos_rid.toNat * pos_count.toNat + (nodes[path[0].toNat]'hn0).lid.toNat) (by omega)).2
          have hmc : MAX_CONN_COST.toInt = 32767 := by decide
          unfold specConn; simp only [show bos_rid.toNat * pos_count.toNat + (nodes[path[0].toNat]'hn0).lid.toNat < conns.size by omega, ↓reduceDIte]
          omega
        have hpp_b : specPrefPen penalties (nodes[path[0].toNat]'hn0).lid ≤ 32767 := by
          have hpb := hpbounds ((nodes[path[0].toNat]'hn0).lid.toNat * 2) (by omega)
          have hmp : MAX_PENALTY.toNat = 32767 := rfl
          unfold specPrefPen; simp only [show (nodes[path[0].toNat]'hn0).lid.toNat * 2 < penalties.size by omega, ↓reduceDIte]
          omega
        have hwc_b : (nodes[path[0].toNat]'hn0).wcost.toNat ≤ 32767 := hnp0.2.2.2.2.1
        have hf0' : (fwd_cost[path[0].toNat]'(by rw [hfc.1]; exact hn0)).toInt ≤
            specConn conns pos_count.toNat bos_rid (nodes[path[0].toNat]'hn0).lid +
            specPrefPen penalties (nodes[path[0].toNat]'hn0).lid +
            ((nodes[path[0].toNat]'hn0).wcost.toNat : Int) := hf0
        exact ⟨hn0, Int.add_le_add_right hf0' _, by omega⟩
      | succ j ih =>
        intro hk
        obtain ⟨hnj, hsumj, hbdj⟩ := ih (by omega)
        obtain ⟨hnk, hltk, hlek⟩ := hall (j + 1) hk
        have hnpk := hnd_props path[j + 1].toNat hnk
        have hnpj := hnd_props path[j].toNat hnj
        have hlink := hadj j (by omega) hk hnj hnk
        have hst_nz : nodes[path[j + 1].toNat].start ≠ 0 := by
          rw [← hlink]
          intro h0z
          obtain ⟨_, hltj, _⟩ := hall j (by omega)
          have : (0 : UInt16).toNat = 0 := rfl
          have := congrArg UInt16.toNat h0z; omega
        have hbuckk := hnpk.2.2.2.2.2 (by omega) (by omega)
        have hbuckj := hnpj.2.2.2.2.2 (by omega) (by omega)
        have hfk := hfeas_nodes nodes[path[j + 1].toNat].u_end.toNat (by omega) hlek (by omega) (by omega)
          path[j + 1].toNat hbuckk.1 hbuckk.2 hnk (by rw [hfc.1]; exact hnk)
        simp only [hst_nz, ↓reduceIte] at hfk
        have hlink_n : (nodes[path[j + 1].toNat]'hnk).start.toNat = (nodes[path[j].toNat]'hnj).u_end.toNat :=
          congrArg UInt16.toNat hlink.symm
        have hjb1 : (end_offsets[(nodes[path[j + 1].toNat]'hnk).start.toNat]'(by omega)).toNat ≤ path[j].toNat := by
          rw [getElem_congr end_offsets hlink_n (by omega) (by omega)]; exact hbuckj.1
        have hjb2 : path[j].toNat < (end_offsets[(nodes[path[j + 1].toNat]'hnk).start.toNat + 1]'(by omega)).toNat := by
          rw [getElem_congr end_offsets (congrArg (· + 1) hlink_n) (by omega) (by omega)]; exact hbuckj.2
        have hfj_inf : (fwd_cost[path[j].toNat]'(by rw [hfc.1]; exact hnj)).toInt < INF_COST.toInt := by omega
        have hstep := hfk (by omega) (by omega) path[j].toNat hjb1 hjb2 hnj (by rw [hfc.1]; exact hnj) hfj_inf
        have hrest_unfold : specPathCostRest nodes path conns pos_count.toNat nodes[path[j].toNat].rid (j + 1) =
            specConn conns pos_count.toNat nodes[path[j].toNat].rid nodes[path[j + 1].toNat].lid +
            (nodes[path[j + 1].toNat].wcost.toNat : Int) +
            specPathCostRest nodes path conns pos_count.toNat nodes[path[j + 1].toNat].rid (j + 1 + 1) := by
          rw [specPathCostRest]; simp [hk, hnk]
        have hcb : specConn conns pos_count.toNat (nodes[path[j].toNat]'hnj).rid (nodes[path[j + 1].toNat]'hnk).lid ≤ 32767 := by
          have hidx := conn_idx_lt (nodes[path[j].toNat]'hnj).rid (nodes[path[j + 1].toNat]'hnk).lid pos_count hnpj.2.2.2.1 hnpk.2.2.1 hpc
          have hc2 := (hcbounds ((nodes[path[j].toNat]'hnj).rid.toNat * pos_count.toNat + (nodes[path[j + 1].toNat]'hnk).lid.toNat) (by omega)).2
          have hmc : MAX_CONN_COST.toInt = 32767 := by decide
          unfold specConn; simp only [show (nodes[path[j].toNat]'hnj).rid.toNat * pos_count.toNat + (nodes[path[j + 1].toNat]'hnk).lid.toNat < conns.size by omega, ↓reduceDIte]
          omega
        have hwc_b : (nodes[path[j + 1].toNat]'hnk).wcost.toNat ≤ 32767 := hnpk.2.2.2.2.1
        have hstep' : (fwd_cost[path[j + 1].toNat]'(by rw [hfc.1]; exact hnk)).toInt ≤
            (fwd_cost[path[j].toNat]'(by rw [hfc.1]; exact hnj)).toInt +
            specConn conns pos_count.toNat (nodes[path[j].toNat]'hnj).rid (nodes[path[j + 1].toNat]'hnk).lid +
            ((nodes[path[j + 1].toNat]'hnk).wcost.toNat : Int) := hstep
        refine ⟨hnk, ?_, by omega⟩
        have hsumj' : (fwd_cost[path[j].toNat]'(by rw [hfc.1]; exact hnj)).toInt +
            (specConn conns pos_count.toNat (nodes[path[j].toNat]'hnj).rid (nodes[path[j + 1].toNat]'hnk).lid +
             ((nodes[path[j + 1].toNat]'hnk).wcost.toNat : Int) +
             specPathCostRest nodes path conns pos_count.toNat (nodes[path[j + 1].toNat]'hnk).rid (j + 1 + 1)) ≤
            specConn conns pos_count.toNat bos_rid (nodes[path[0].toNat]'(hall 0 hpos).1).lid +
            specPrefPen penalties (nodes[path[0].toNat]'(hall 0 hpos).1).lid +
            ((nodes[path[0].toNat]'(hall 0 hpos).1).wcost.toNat : Int) +
            specPathCostRest nodes path conns pos_count.toNat (nodes[path[0].toNat]'(hall 0 hpos).1).rid 1 := by
          rw [← hrest_unfold]; exact hsumj
        omega
    obtain ⟨hnl, hsum_last, hbd_last⟩ := hprefix (path.size - 1) (by omega)
    have hrest_end : specPathCostRest nodes path conns pos_count.toNat (nodes[path[path.size - 1].toNat]'hnl).rid (path.size - 1 + 1) = 0 := by
      rw [specPathCostRest]
      have hnot : ¬ (path.size - 1 + 1 < path.size) := by omega
      simp [hnot]
    rw [hrest_end] at hsum_last
    have hnpl := hnd_props path[path.size - 1].toNat hnl
    have hlast_end := hlast (by omega) hnl
    have hbuckl := hnpl.2.2.2.2.2 (by omega) (by omega)
    have hlast_n : reading_len.toNat = (nodes[path[path.size - 1].toNat]'hnl).u_end.toNat :=
      congrArg UInt16.toNat hlast_end.symm
    have hlb1 : (end_offsets[reading_len.toNat]'(by omega)).toNat ≤ path[path.size - 1].toNat := by
      rw [getElem_congr end_offsets hlast_n (by omega) (by omega)]; exact hbuckl.1
    have hlb2 : path[path.size - 1].toNat < (end_offsets[reading_len.toNat + 1]'(by omega)).toNat := by
      rw [getElem_congr end_offsets (congrArg (· + 1) hlast_n) (by omega) (by omega)]; exact hbuckl.2
    have heos_ineq := hfeas_eos (by omega) (by omega) path[path.size - 1].toNat hlb1 hlb2 hnl
      (by rw [hfc.1]; exact hnl) (by omega)
    unfold specPathCost
    simp only [hpos, ↓reduceDIte, (hall 0 hpos).1, hnl]
    omega

-- Loop proofs for `feasible`
private theorem feasible_loop2_done (nodes : Array Node) (conns : Array Int16) (pos_count : UInt32)
    (fwd_cost : Array Int32) (rn : Node) (rc : Int32) (l_end l : UInt32) (h : ¬ (l < l_end)) :
    feasible__loop2 nodes conns pos_count fwd_cost rn rc l_end l = .ok (none, l) := by
  rw [feasible__loop2]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem feasible_loop2_spec (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (rn : Node) (rc : Int32) (l_end : UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size)
    (hrn_lid : rn.lid.toNat < pos_count.toNat)
    (hrn_wc : rn.wcost.toNat ≤ MAX_WORD_COST.toNat)
    (hlend : l_end.toNat ≤ nodes.size) :
    ∀ (rem : Nat) (l : UInt32), l_end.toNat - l.toNat = rem → l.toNat ≤ l_end.toNat →
      ∃ (ropt : Option Bool) (l' : UInt32),
        feasible__loop2 nodes conns pos_count fwd_cost rn rc l_end l = .ok (ropt, l') ∧
        (ropt = none ∨ ropt = some false) ∧
        (ropt = none ↔
          ∀ (t : Nat), l.toNat ≤ t → t < l_end.toNat → (ht : t < nodes.size) → (htc : t < fwd_cost.size) →
            fwd_cost[t].toInt < INF_COST.toInt →
            rc.toInt ≤ fwd_cost[t].toInt + specConn conns pos_count.toNat nodes[t].rid rn.lid + (rn.wcost.toNat : Int)) := by
  intro rem
  induction rem with
  | zero =>
    intro l hrem hle
    have hge : ¬ (l < l_end) := by intro h; have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨none, l, feasible_loop2_done nodes conns pos_count fwd_cost rn rc l_end l hge, Or.inl rfl, ?_⟩
    exact ⟨fun _ t ht1 ht2 _ _ _ => by omega, fun _ => rfl⟩
  | succ rem ih =>
    intro l hrem hle
    have hlt : l.toNat < l_end.toNat := by omega
    have hl : l < l_end := UInt32.lt_iff_toNat_lt.mpr hlt
    have hlb : l.toNat < nodes.size := by omega
    have hlcb : l.toNat < fwd_cost.size := by rw [hfc.1]; exact hlb
    have ⟨hnsz, _, hpc, _, _, hcsz, _, _, hcbounds, _, _, _, hnd_props⟩ := hb
    have hmax_n : MAX_NODES.toNat = 4096 := rfl
    have h_ladd : l.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_l1 : (l + 1).toNat = l.toNat + 1 := by rw [u32_add_toNat h_ladd]; rfl
    have hnonneg : ¬ ((l_end.toNat : Int) - (l.toNat : Int) < 0) := by omega
    have hstrict : ((l_end.toNat : Int) - ((l + 1).toNat : Int) < (l_end.toNat : Int) - (l.toNat : Int)) := by
      rw [h_l1]; omega
    let lc := fwd_cost[l.toNat]
    have hlc_b : (0 : Int) ≤ lc.toInt ∧ lc.toInt ≤ INF_COST.toInt := hfc.2 l.toNat hlcb
    have hinf_eq : (1000000000 : Int32) = INF_COST := rfl
    have hinf : INF_COST.toInt = 1000000000 := by decide
    have hmaxw : MAX_WORD_COST.toNat = 32767 := rfl
    by_cases hlc_lt : lc < (1000000000 : Int32)
    · have hlc_int : lc.toInt < INF_COST.toInt := by rw [← hinf_eq]; exact Int32.lt_iff_toInt_lt.mp hlc_lt
      let ln := nodes[l.toNat]
      have hlnp := hnd_props l.toNat hlb
      obtain ⟨cval, hclook, hcspec⟩ := conn_i32_ok conns pos_count ln.rid rn.lid hcsz hlnp.2.2.2.1 hrn_lid hpc
      have hc_b : (0 : Int) ≤ cval.toInt ∧ cval.toInt ≤ 32767 := by
        have hidx := conn_idx_lt ln.rid rn.lid pos_count hlnp.2.2.2.1 hrn_lid hpc
        have hcb := hcbounds (ln.rid.toNat * pos_count.toNat + rn.lid.toNat) (by omega)
        have : MAX_CONN_COST.toInt = 32767 := by decide
        have hse : specConn conns pos_count.toNat ln.rid rn.lid =
            (conns[ln.rid.toNat * pos_count.toNat + rn.lid.toNat]'(by omega)).toInt := by
          unfold specConn; simp [show ln.rid.toNat * pos_count.toNat + rn.lid.toNat < conns.size by omega]
        rw [hcspec, hse]; omega
      have hwc : rn.wcost.toNat ≤ 32767 := by omega
      have hc32 : (raven_ofint_i32 cval.toInt).toInt = cval.toInt := i32_ofInt_toInt (by omega) (by omega)
      have hw32 : (raven_ofint_i32 (rn.wcost.toNat : Int)).toInt = (rn.wcost.toNat : Int) :=
        i32_ofInt_toInt (by omega) (by omega)
      have ha1 := i32_add_ok (a := lc) (b := raven_ofint_i32 cval.toInt) (by rw [hc32]; omega) (by rw [hc32]; omega)
      let s1 := lc + raven_ofint_i32 cval.toInt
      have hs1_int : s1.toInt = lc.toInt + cval.toInt := by show (lc + raven_ofint_i32 cval.toInt).toInt = _; rw [ha1.2, hc32]
      have ha2 := i32_add_ok (a := s1) (b := raven_ofint_i32 (rn.wcost.toNat : Int))
        (by rw [hs1_int, hw32]; omega) (by rw [hs1_int, hw32]; omega)
      let rhs := s1 + raven_ofint_i32 (rn.wcost.toNat : Int)
      have hrhs_int : rhs.toInt = lc.toInt + cval.toInt + (rn.wcost.toNat : Int) := by
        show (s1 + raven_ofint_i32 (rn.wcost.toNat : Int)).toInt = _; rw [ha2.2, hs1_int, hw32]
      by_cases hgt : rc > rhs
      · have hgt_int : rhs.toInt < rc.toInt := Int32.lt_iff_toInt_lt.mp hgt
        have hbody : feasible__loop2_body nodes conns pos_count fwd_cost rn rc l_end l = .ok (2, some false, l) := by
          unfold feasible__loop2_body; dsimp only
          rw [aget_ok_val fwd_cost l.toNat hlcb, ebind_ok]
          simp only [show fwd_cost[l.toNat] = lc from rfl, hlc_lt, decide_true, ↓reduceIte]
          rw [aget_ok_val nodes l.toNat hlb, ebind_ok]
          simp only [show nodes[l.toNat] = ln from rfl]
          rw [hclook, ebind_ok, ha1.1, ebind_ok,
            show lc + raven_ofint_i32 cval.toInt = s1 from rfl,
            ha2.1, ebind_ok, show s1 + raven_ofint_i32 (rn.wcost.toNat : Int) = rhs from rfl, pbind_ok]
          simp only [hgt, decide_true, ↓reduceIte, pure, Except.pure]
        have hres : feasible__loop2 nodes conns pos_count fwd_cost rn rc l_end l = .ok (some false, l) := by
          rw [feasible__loop2]
          simp only [hl, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            feasible__loop2_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        refine ⟨some false, l, hres, Or.inr rfl, ?_⟩
        constructor
        · intro h; cases h
        · intro hall
          have hle_i := hall l.toNat (Nat.le_refl _) hlt hlb hlcb hlc_int
          change rc.toInt ≤ lc.toInt + specConn conns pos_count.toNat ln.rid rn.lid + (rn.wcost.toNat : Int) at hle_i
          rw [← hcspec] at hle_i; omega
      · have hle_int : rc.toInt ≤ rhs.toInt := by
          have : ¬ (rhs.toInt < rc.toInt) := fun hc => hgt (Int32.lt_iff_toInt_lt.mpr hc); omega
        have hbody : feasible__loop2_body nodes conns pos_count fwd_cost rn rc l_end l = .ok (0, none, l + 1) := by
          unfold feasible__loop2_body; dsimp only
          rw [aget_ok_val fwd_cost l.toNat hlcb, ebind_ok]
          simp only [show fwd_cost[l.toNat] = lc from rfl, hlc_lt, decide_true, ↓reduceIte]
          rw [aget_ok_val nodes l.toNat hlb, ebind_ok]
          simp only [show nodes[l.toNat] = ln from rfl]
          rw [hclook, ebind_ok, ha1.1, ebind_ok,
            show lc + raven_ofint_i32 cval.toInt = s1 from rfl,
            ha2.1, ebind_ok, show s1 + raven_ofint_i32 (rn.wcost.toNat : Int) = rhs from rfl, pbind_ok]
          simp only [hgt, decide_false, Bool.false_eq_true, ↓reduceIte, u32_add_ok h_ladd, ebind_ok, pure, Except.pure]
        have hdec : feasible__loop2_m nodes conns pos_count fwd_cost rn rc l_end (l + 1) <
                    feasible__loop2_m nodes conns pos_count fwd_cost rn rc l_end l := by
          unfold feasible__loop2_m feasible__loop2_measure; simp only [pure, Except.pure]; rw [h_l1]; omega
        have hstep : feasible__loop2 nodes conns pos_count fwd_cost rn rc l_end l =
            feasible__loop2 nodes conns pos_count fwd_cost rn rc l_end (l + 1) := by
          rw [feasible__loop2]
          simp only [hl, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            feasible__loop2_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
            hstrict, hdec, ↓reduceDIte]
          rfl
        obtain ⟨ropt, l', hok, hor, hiff⟩ := ih (l + 1) (by omega) (by omega)
        refine ⟨ropt, l', by rw [hstep, hok], hor, ?_⟩
        rw [hiff]
        constructor
        · intro hall t ht1 ht2 ht htc hti
          by_cases htl : t = l.toNat
          · subst htl
            change rc.toInt ≤ lc.toInt + specConn conns pos_count.toNat ln.rid rn.lid + (rn.wcost.toNat : Int)
            rw [← hcspec]; omega
          · exact hall t (by omega) ht2 ht htc hti
        · intro hall t ht1 ht2 ht htc hti
          exact hall t (by omega) ht2 ht htc hti
    · have hlc_ge : ¬ (lc.toInt < INF_COST.toInt) := fun hc => hlc_lt (Int32.lt_iff_toInt_lt.mpr (by rw [hinf_eq]; exact hc))
      have hbody : feasible__loop2_body nodes conns pos_count fwd_cost rn rc l_end l = .ok (0, none, l + 1) := by
        unfold feasible__loop2_body; dsimp only
        rw [aget_ok_val fwd_cost l.toNat hlcb, ebind_ok]
        simp only [show fwd_cost[l.toNat] = lc from rfl, hlc_lt, decide_false, Bool.false_eq_true, ↓reduceIte,
          u32_add_ok h_ladd, ebind_ok, pure, Except.pure]
      have hdec : feasible__loop2_m nodes conns pos_count fwd_cost rn rc l_end (l + 1) <
                  feasible__loop2_m nodes conns pos_count fwd_cost rn rc l_end l := by
        unfold feasible__loop2_m feasible__loop2_measure; simp only [pure, Except.pure]; rw [h_l1]; omega
      have hstep : feasible__loop2 nodes conns pos_count fwd_cost rn rc l_end l =
          feasible__loop2 nodes conns pos_count fwd_cost rn rc l_end (l + 1) := by
        rw [feasible__loop2]
        simp only [hl, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          feasible__loop2_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨ropt, l', hok, hor, hiff⟩ := ih (l + 1) (by omega) (by omega)
      refine ⟨ropt, l', by rw [hstep, hok], hor, ?_⟩
      rw [hiff]
      constructor
      · intro hall t ht1 ht2 ht htc hti
        by_cases htl : t = l.toNat
        · subst htl; exact absurd hti hlc_ge
        · exact hall t (by omega) ht2 ht htc hti
      · intro hall t ht1 ht2 ht htc hti
        exact hall t (by omega) ht2 ht htc hti

private theorem feasible_loop1_done (nodes : Array Node) (end_offsets : Array UInt32) (bos_rid : UInt16)
    (conns : Array Int16) (penalties : Array UInt16) (pos_count : UInt32) (fwd_cost : Array Int32)
    (r_end r : UInt32) (h : ¬ (r < r_end)) :
    feasible__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r = .ok (none, r) := by
  rw [feasible__loop1]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem feasible_loop1_spec (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (r_end : UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size)
    (hrend : r_end.toNat ≤ nodes.size) :
    ∀ (rem : Nat) (r : UInt32), r_end.toNat - r.toNat = rem → r.toNat ≤ r_end.toNat →
      ∃ (ropt : Option Bool) (r' : UInt32),
        feasible__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r = .ok (ropt, r') ∧
        (ropt = none ∨ ropt = some false) ∧
        (ropt = none ↔
          ∀ (t : Nat), r.toNat ≤ t → t < r_end.toNat → (ht : t < nodes.size) → (htc : t < fwd_cost.size) →
            let rn := nodes[t]
            if rn.start = 0 then
              fwd_cost[t].toInt ≤ specConn conns pos_count.toNat bos_rid rn.lid + specPrefPen penalties rn.lid + (rn.wcost.toNat : Int)
            else
              ∀ (hs1 : rn.start.toNat < end_offsets.size) (hs2 : rn.start.toNat + 1 < end_offsets.size),
              ∀ (l : Nat), end_offsets[rn.start.toNat].toNat ≤ l → l < end_offsets[rn.start.toNat + 1].toNat →
              ∀ (hl : l < nodes.size) (hlc : l < fwd_cost.size),
                fwd_cost[l].toInt < INF_COST.toInt →
                fwd_cost[t].toInt ≤ fwd_cost[l].toInt + specConn conns pos_count.toNat nodes[l].rid rn.lid + (rn.wcost.toNat : Int)) := by
  intro rem
  induction rem with
  | zero =>
    intro r hrem hle
    have hge : ¬ (r < r_end) := by intro h; have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨none, r, feasible_loop1_done nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r hge, Or.inl rfl, ?_⟩
    exact ⟨fun _ t ht1 ht2 _ _ => by omega, fun _ => rfl⟩
  | succ rem ih =>
    intro r hrem hle
    have hlt : r.toNat < r_end.toNat := by omega
    have hr : r < r_end := UInt32.lt_iff_toNat_lt.mpr hlt
    have hrb : r.toNat < nodes.size := by omega
    have hrcb : r.toNat < fwd_cost.size := by rw [hfc.1]; exact hrb
    have ⟨hnsz, hrl_le, hpc, hbos, _, hcsz, hpsz, heosz, hcbounds, hpbounds, heob, heom, hnd_props⟩ := hb
    have hmax_n : MAX_NODES.toNat = 4096 := rfl
    have hmax_r : MAX_READING.toNat = 64 := rfl
    have h_radd : r.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_r1 : (r + 1).toNat = r.toNat + 1 := by rw [u32_add_toNat h_radd]; rfl
    have hnonneg : ¬ ((r_end.toNat : Int) - (r.toNat : Int) < 0) := by omega
    have hstrict : ((r_end.toNat : Int) - ((r + 1).toNat : Int) < (r_end.toNat : Int) - (r.toNat : Int)) := by
      rw [h_r1]; omega
    let rn := nodes[r.toNat]
    let rc := fwd_cost[r.toNat]
    have hrnp := hnd_props r.toNat hrb
    by_cases hst0 : rn.start = 0
    · obtain ⟨bc, hbclook, hbcspec⟩ := conn_i32_ok conns pos_count bos_rid rn.lid hcsz hbos hrnp.2.2.1 hpc
      obtain ⟨pp, hpplook, hppspec⟩ := pref_pen_i32_ok penalties pos_count rn.lid hpsz hrnp.2.2.1 hpc
      have hbc_b : (0 : Int) ≤ bc.toInt ∧ bc.toInt ≤ 32767 := by
        have hidx := conn_idx_lt bos_rid rn.lid pos_count hbos hrnp.2.2.1 hpc
        have hcb := hcbounds (bos_rid.toNat * pos_count.toNat + rn.lid.toNat) (by omega)
        have : MAX_CONN_COST.toInt = 32767 := by decide
        have hse : specConn conns pos_count.toNat bos_rid rn.lid = (conns[bos_rid.toNat * pos_count.toNat + rn.lid.toNat]'(by omega)).toInt := by
          unfold specConn; simp [show bos_rid.toNat * pos_count.toNat + rn.lid.toNat < conns.size by omega]
        rw [hbcspec, hse]; omega
      have hpp_b : pp.toNat ≤ 32767 := by
        have hrnl : rn.lid.toNat < pos_count.toNat := hrnp.2.2.1
        have hpb := hpbounds (rn.lid.toNat * 2) (by omega)
        have : MAX_PENALTY.toNat = 32767 := rfl
        have hse : specPrefPen penalties rn.lid = ((penalties[rn.lid.toNat * 2]'(by omega)).toNat : Int) := by
          unfold specPrefPen; simp [show rn.lid.toNat * 2 < penalties.size by omega]
        have hpp_eq : (pp.toNat : Int) = ((penalties[rn.lid.toNat * 2]'(by omega)).toNat : Int) := by rw [hppspec, hse]
        omega
      have hwc : rn.wcost.toNat ≤ 32767 := hrnp.2.2.2.2.1
      have hbc32 : (raven_ofint_i32 bc.toInt).toInt = bc.toInt := i32_ofInt_toInt (by omega) (by omega)
      have hpp32 : (raven_ofint_i32 (pp.toNat : Int)).toInt = (pp.toNat : Int) := i32_ofInt_toInt (by omega) (by omega)
      have hwc32 : (raven_ofint_i32 (rn.wcost.toNat : Int)).toInt = (rn.wcost.toNat : Int) :=
        i32_ofInt_toInt (by omega) (by omega)
      have ha1 := i32_add_ok (a := raven_ofint_i32 bc.toInt) (b := raven_ofint_i32 (pp.toNat : Int))
        (by rw [hbc32, hpp32]; omega) (by rw [hbc32, hpp32]; omega)
      let s1 := raven_ofint_i32 bc.toInt + raven_ofint_i32 (pp.toNat : Int)
      have hs1_int : s1.toInt = bc.toInt + (pp.toNat : Int) := by
        show (raven_ofint_i32 bc.toInt + raven_ofint_i32 (pp.toNat : Int)).toInt = _; rw [ha1.2, hbc32, hpp32]
      have ha2 := i32_add_ok (a := s1) (b := raven_ofint_i32 (rn.wcost.toNat : Int))
        (by rw [hs1_int, hwc32]; omega) (by rw [hs1_int, hwc32]; omega)
      let rhs := s1 + raven_ofint_i32 (rn.wcost.toNat : Int)
      have hrhs_int : rhs.toInt = bc.toInt + (pp.toNat : Int) + (rn.wcost.toNat : Int) := by
        show (s1 + raven_ofint_i32 (rn.wcost.toNat : Int)).toInt = _; rw [ha2.2, hs1_int, hwc32]
      by_cases hgt : rc > rhs
      · have hgt_int : rhs.toInt < rc.toInt := Int32.lt_iff_toInt_lt.mp hgt
        have hbody : feasible__loop1_body nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r =
            .ok (2, some false, r) := by
          unfold feasible__loop1_body; dsimp only
          rw [aget_ok_val nodes r.toNat hrb, ebind_ok, aget_ok_val fwd_cost r.toNat hrcb, ebind_ok]
          simp only [show nodes[r.toNat] = rn from rfl, show fwd_cost[r.toNat] = rc from rfl, hst0, decide_true, ↓reduceIte]
          rw [hbclook, ebind_ok, hpplook, ebind_ok, ha1.1, ebind_ok,
            show raven_ofint_i32 bc.toInt + raven_ofint_i32 (pp.toNat : Int) = s1 from rfl,
            ha2.1, ebind_ok, show s1 + raven_ofint_i32 (rn.wcost.toNat : Int) = rhs from rfl, pbind_ok]
          simp only [hgt, decide_true, ↓reduceIte, pure, Except.pure]
        have hres : feasible__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r =
            .ok (some false, r) := by
          rw [feasible__loop1]
          simp only [hr, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            feasible__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        refine ⟨some false, r, hres, Or.inr rfl, ?_⟩
        constructor
        · intro h; cases h
        · intro hall
          have hr_ok := hall r.toNat (Nat.le_refl _) hlt hrb hrcb
          simp only [show nodes[r.toNat] = rn from rfl, hst0, ↓reduceIte] at hr_ok
          change rc.toInt ≤ _ at hr_ok
          rw [← hbcspec, ← hppspec] at hr_ok; omega
      · have hle_int : rc.toInt ≤ rhs.toInt := by
          have : ¬ (rhs.toInt < rc.toInt) := fun hc => hgt (Int32.lt_iff_toInt_lt.mpr hc); omega
        have hbody : feasible__loop1_body nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r =
            .ok (0, none, r + 1) := by
          unfold feasible__loop1_body; dsimp only
          rw [aget_ok_val nodes r.toNat hrb, ebind_ok, aget_ok_val fwd_cost r.toNat hrcb, ebind_ok]
          simp only [show nodes[r.toNat] = rn from rfl, show fwd_cost[r.toNat] = rc from rfl, hst0, decide_true, ↓reduceIte]
          rw [hbclook, ebind_ok, hpplook, ebind_ok, ha1.1, ebind_ok,
            show raven_ofint_i32 bc.toInt + raven_ofint_i32 (pp.toNat : Int) = s1 from rfl,
            ha2.1, ebind_ok, show s1 + raven_ofint_i32 (rn.wcost.toNat : Int) = rhs from rfl, pbind_ok]
          simp only [hgt, decide_false, Bool.false_eq_true, ↓reduceIte, u32_add_ok h_radd, ebind_ok, pure, Except.pure]
        have hdec : feasible__loop1_m nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end (r + 1) <
                    feasible__loop1_m nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r := by
          unfold feasible__loop1_m feasible__loop1_measure; simp only [pure, Except.pure]; rw [h_r1]; omega
        have hstep : feasible__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r =
            feasible__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end (r + 1) := by
          rw [feasible__loop1]
          simp only [hr, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            feasible__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
            hstrict, hdec, ↓reduceDIte]
          rfl
        obtain ⟨ropt, r', hok, hor, hiff⟩ := ih (r + 1) (by omega) (by omega)
        refine ⟨ropt, r', by rw [hstep, hok], hor, ?_⟩
        rw [hiff]
        constructor
        · intro hall t ht1 ht2 ht htc
          by_cases htr : t = r.toNat
          · subst htr; simp only [show nodes[r.toNat] = rn from rfl, hst0, ↓reduceIte]
            change rc.toInt ≤ _
            rw [← hbcspec, ← hppspec]; omega
          · exact hall t (by omega) ht2 ht htc
        · intro hall t ht1 ht2 ht htc; exact hall t (by omega) ht2 ht htc
    · have hrn_lt : rn.start.toNat < rn.u_end.toNat := hrnp.1
      have hrn_le : rn.u_end.toNat ≤ reading_len.toNat := hrnp.2.1
      have hs1 : rn.start.toNat < end_offsets.size := by omega
      have hs2 : rn.start.toNat + 1 < end_offsets.size := by omega
      have hs_add : rn.start.toNat + (1 : UInt16).toNat < 65536 := by have : (1 : UInt16).toNat = 1 := rfl; omega
      have hs_to : (rn.start + 1).toNat = rn.start.toNat + 1 := by rw [u16_add_toNat hs_add]; rfl
      let lbeg := end_offsets[rn.start.toNat]
      let lend := end_offsets[rn.start.toNat + 1]
      have hlb_le : lbeg.toNat ≤ lend.toNat := heom rn.start.toNat hs2
      have hle_ns : lend.toNat ≤ nodes.size := heob (rn.start.toNat + 1) hs2
      obtain ⟨ropt2, l', hloop2, hor2, hiff2⟩ :=
        feasible_loop2_spec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count
          fwd_cost rn rc lend hb hfc hrnp.2.2.1 hrnp.2.2.2.2.1 hle_ns (lend.toNat - lbeg.toNat) lbeg
          rfl hlb_le
      cases hor2 with
      | inl hr2 =>
        subst hr2
        have hbody : feasible__loop1_body nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r =
            .ok (0, none, r + 1) := by
          unfold feasible__loop1_body; dsimp only
          rw [aget_ok_val nodes r.toNat hrb, ebind_ok, aget_ok_val fwd_cost r.toNat hrcb, ebind_ok]
          simp only [show nodes[r.toNat] = rn from rfl, show fwd_cost[r.toNat] = rc from rfl,
            hst0, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [aget_ok_val end_offsets rn.start.toNat hs1, ebind_ok, u16_add_ok hs_add, ebind_ok]
          simp only [pure, Except.pure, hs_to, ebind_ok, aget_ok_val end_offsets (rn.start.toNat + 1) hs2]
          simp only [show end_offsets[rn.start.toNat] = lbeg from rfl, show end_offsets[rn.start.toNat + 1] = lend from rfl,
            hloop2, u32_add_ok h_radd, bind, Except.bind]
        have hdec : feasible__loop1_m nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end (r + 1) <
                    feasible__loop1_m nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r := by
          unfold feasible__loop1_m feasible__loop1_measure; simp only [pure, Except.pure]; rw [h_r1]; omega
        have hstep : feasible__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r =
            feasible__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end (r + 1) := by
          rw [feasible__loop1]
          simp only [hr, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            feasible__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
            hstrict, hdec, ↓reduceDIte]
          rfl
        obtain ⟨ropt, r', hok, hor, hiff⟩ := ih (r + 1) (by omega) (by omega)
        refine ⟨ropt, r', by rw [hstep, hok], hor, ?_⟩
        rw [hiff]
        constructor
        · intro hall t ht1 ht2 ht htc
          by_cases htr : t = r.toNat
          · subst htr; simp only [show nodes[r.toNat] = rn from rfl, hst0, ↓reduceIte]
            intro _ _ l hl1 hl2 hlb' hlcb' hli
            exact (hiff2.mp rfl) l hl1 hl2 hlb' hlcb' hli
          · exact hall t (by omega) ht2 ht htc
        · intro hall t ht1 ht2 ht htc; exact hall t (by omega) ht2 ht htc
      | inr hr2 =>
        subst hr2
        have hbody : feasible__loop1_body nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r =
            .ok (2, some false, r) := by
          unfold feasible__loop1_body; dsimp only
          rw [aget_ok_val nodes r.toNat hrb, ebind_ok, aget_ok_val fwd_cost r.toNat hrcb, ebind_ok]
          simp only [show nodes[r.toNat] = rn from rfl, show fwd_cost[r.toNat] = rc from rfl,
            hst0, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [aget_ok_val end_offsets rn.start.toNat hs1, ebind_ok, u16_add_ok hs_add, ebind_ok]
          simp only [pure, Except.pure, hs_to, ebind_ok, aget_ok_val end_offsets (rn.start.toNat + 1) hs2]
          simp only [show end_offsets[rn.start.toNat] = lbeg from rfl, show end_offsets[rn.start.toNat + 1] = lend from rfl,
            hloop2, bind, Except.bind]
        have hres : feasible__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost r_end r =
            .ok (some false, r) := by
          rw [feasible__loop1]
          simp only [hr, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            feasible__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        refine ⟨some false, r, hres, Or.inr rfl, ?_⟩
        constructor
        · intro h; cases h
        · intro hall
          have hr_ok := hall r.toNat (Nat.le_refl _) hlt hrb hrcb
          simp only [show nodes[r.toNat] = rn from rfl, hst0, ↓reduceIte] at hr_ok
          have hnone : some false = none := hiff2.mpr (fun t ht1 ht2 ht htc hti => hr_ok hs1 hs2 t ht1 ht2 ht htc hti)
          cases hnone

private theorem feasible_loop0_done (nodes : Array Node) (end_offsets : Array UInt32) (reading_len bos_rid : UInt16)
    (conns : Array Int16) (penalties : Array UInt16) (pos_count : UInt32) (fwd_cost : Array Int32)
    (pos : UInt16) (h : ¬ (pos ≤ reading_len)) :
    feasible__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos = .ok (none, pos) := by
  rw [feasible__loop0]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem feasible_loop0_spec (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size) :
    ∀ (rem : Nat) (pos : UInt16),
      reading_len.toNat + 1 - pos.toNat = rem → 1 ≤ pos.toNat → pos.toNat ≤ reading_len.toNat + 1 →
      ∃ (ropt : Option Bool) (pos' : UInt16),
        feasible__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos = .ok (ropt, pos') ∧
        (ropt = none ∨ ropt = some false) ∧
        (ropt = none ↔
          ∀ (p : Nat), pos.toNat ≤ p → p ≤ reading_len.toNat →
            ∀ (hp1 : p < end_offsets.size) (hp2 : p + 1 < end_offsets.size),
            ∀ (r : Nat), end_offsets[p].toNat ≤ r → r < end_offsets[p + 1].toNat →
            ∀ (hr : r < nodes.size) (hrc : r < fwd_cost.size),
              let rn := nodes[r]
              if rn.start = 0 then
                fwd_cost[r].toInt ≤ specConn conns pos_count.toNat bos_rid rn.lid + specPrefPen penalties rn.lid + (rn.wcost.toNat : Int)
              else
                ∀ (hs1 : rn.start.toNat < end_offsets.size) (hs2 : rn.start.toNat + 1 < end_offsets.size),
                ∀ (l : Nat), end_offsets[rn.start.toNat].toNat ≤ l → l < end_offsets[rn.start.toNat + 1].toNat →
                ∀ (hl : l < nodes.size) (hlc : l < fwd_cost.size),
                  fwd_cost[l].toInt < INF_COST.toInt →
                  fwd_cost[r].toInt ≤ fwd_cost[l].toInt + specConn conns pos_count.toNat nodes[l].rid rn.lid + (rn.wcost.toNat : Int)) := by
  intro rem
  induction rem with
  | zero =>
    intro pos hrem hlo hhi
    have hgt : ¬ (pos ≤ reading_len) := fun h => by have := UInt16.le_iff_toNat_le.mp h; omega
    refine ⟨none, pos, feasible_loop0_done nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos hgt, Or.inl rfl, ?_⟩
    exact ⟨fun _ p hp1 hp2 => by omega, fun _ => rfl⟩
  | succ rem ih =>
    intro pos hrem hlo hhi
    have hple : pos.toNat ≤ reading_len.toNat := by omega
    have hp : pos ≤ reading_len := UInt16.le_iff_toNat_le.mpr hple
    have ⟨_, hrl_le, _, _, _, _, _, heosz, _, _, heob, heom, _⟩ := hb
    have hmaxr : MAX_READING.toNat = 64 := rfl
    have hp1 : pos.toNat < end_offsets.size := by omega
    have hp2 : pos.toNat + 1 < end_offsets.size := by omega
    have hp_add : pos.toNat + (1 : UInt16).toNat < 65536 := by have : (1 : UInt16).toNat = 1 := rfl; omega
    have hp_to : (pos + 1).toNat = pos.toNat + 1 := by rw [u16_add_toNat hp_add]; rfl
    let rbeg := end_offsets[pos.toNat]
    let rend := end_offsets[pos.toNat + 1]
    have hrb_le : rbeg.toNat ≤ rend.toNat := heom pos.toNat hp2
    have hre_ns : rend.toNat ≤ nodes.size := heob (pos.toNat + 1) hp2
    have hnonneg : ¬ (((raven_wrapx_u32 (reading_len.toNat : Int)) + 1) - (raven_wrapx_u32 (pos.toNat : Int)) < 0) := by
      rw [wrapx_u32_nat reading_len.toNat (by omega), wrapx_u32_nat pos.toNat (by omega)]; omega
    have hstrict : (((raven_wrapx_u32 (reading_len.toNat : Int)) + 1) - (raven_wrapx_u32 ((pos + 1).toNat : Int)) <
                    ((raven_wrapx_u32 (reading_len.toNat : Int)) + 1) - (raven_wrapx_u32 (pos.toNat : Int))) := by
      rw [wrapx_u32_nat reading_len.toNat (by omega), wrapx_u32_nat (pos + 1).toNat (by omega),
          wrapx_u32_nat pos.toNat (by omega), hp_to]; omega
    obtain ⟨ropt1, r', hloop1, hor1, hiff1⟩ :=
      feasible_loop1_spec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count
        fwd_cost rend hb hfc hre_ns (rend.toNat - rbeg.toNat) rbeg rfl hrb_le
    cases hor1 with
    | inl hr1 =>
      subst hr1
      have hbody : feasible__loop0_body nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos =
          .ok (0, none, pos + 1) := by
        unfold feasible__loop0_body; dsimp only
        rw [aget_ok_val end_offsets pos.toNat hp1, ebind_ok, u16_add_ok hp_add, ebind_ok]
        simp only [pure, Except.pure, hp_to, ebind_ok, aget_ok_val end_offsets (pos.toNat + 1) hp2]
        simp only [show end_offsets[pos.toNat] = rbeg from rfl, show end_offsets[pos.toNat + 1] = rend from rfl,
          hloop1, bind, Except.bind]
      have hdec : feasible__loop0_m nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost (pos + 1) <
                  feasible__loop0_m nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos := by
        unfold feasible__loop0_m feasible__loop0_measure
        dsimp only [pure, Except.pure]
        rw [wrapx_u32_nat reading_len.toNat (by omega), wrapx_u32_nat (pos + 1).toNat (by omega),
            wrapx_u32_nat pos.toNat (by omega), hp_to]
        omega
      have hstep : feasible__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos =
          feasible__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost (pos + 1) := by
        rw [feasible__loop0]
        simp only [hp, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          feasible__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨ropt, pos', hok, hor, hiff⟩ := ih (pos + 1) (by omega) (by omega) (by omega)
      refine ⟨ropt, pos', by rw [hstep, hok], hor, ?_⟩
      rw [hiff]
      constructor
      · intro hall p hp_lo hp_hi hp1' hp2' r hr1' hr2' hr' hrc'
        by_cases hpeq : p = pos.toNat
        · subst hpeq; exact (hiff1.mp rfl) r hr1' hr2' hr' hrc'
        · exact hall p (by omega) hp_hi hp1' hp2' r hr1' hr2' hr' hrc'
      · intro hall p hp_lo hp_hi hp1' hp2' r hr1' hr2' hr' hrc'
        exact hall p (by omega) hp_hi hp1' hp2' r hr1' hr2' hr' hrc'
    | inr hr1 =>
      subst hr1
      have hbody : feasible__loop0_body nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos =
          .ok (2, some false, pos) := by
        unfold feasible__loop0_body; dsimp only
        rw [aget_ok_val end_offsets pos.toNat hp1, ebind_ok, u16_add_ok hp_add, ebind_ok]
        simp only [pure, Except.pure, hp_to, ebind_ok, aget_ok_val end_offsets (pos.toNat + 1) hp2]
        simp only [show end_offsets[pos.toNat] = rbeg from rfl, show end_offsets[pos.toNat + 1] = rend from rfl,
          hloop1, bind, Except.bind]
      have hres : feasible__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost pos =
          .ok (some false, pos) := by
        rw [feasible__loop0]
        simp only [hp, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          feasible__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
        rfl
      refine ⟨some false, pos, hres, Or.inr rfl, ?_⟩
      constructor
      · intro h; cases h
      · intro hall
        have hnone : some false = none :=
          hiff1.mpr (fun r hr1' hr2' hr' hrc' => hall pos.toNat (Nat.le_refl _) hple hp1 hp2 r hr1' hr2' hr' hrc')
        cases hnone

private theorem feasible_loop3_done (nodes : Array Node) (eos_lid : UInt16) (conns : Array Int16)
    (penalties : Array UInt16) (pos_count : UInt32) (fwd_cost : Array Int32) (best_cost : Int32)
    (u_end u : UInt32) (h : ¬ (u < u_end)) :
    feasible__loop3 nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u = .ok (none, u) := by
  rw [feasible__loop3]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem feasible_loop3_spec (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (best_cost : Int32) (u_end : UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size)
    (huend : u_end.toNat ≤ nodes.size) :
    ∀ (rem : Nat) (u : UInt32), u_end.toNat - u.toNat = rem → u.toNat ≤ u_end.toNat →
      ∃ (ropt : Option Bool) (u' : UInt32),
        feasible__loop3 nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u = .ok (ropt, u') ∧
        (ropt = none ∨ ropt = some false) ∧
        (ropt = none ↔
          ∀ (t : Nat), u.toNat ≤ t → t < u_end.toNat → (ht : t < nodes.size) → (htc : t < fwd_cost.size) →
            fwd_cost[t].toInt < INF_COST.toInt →
            best_cost.toInt ≤ fwd_cost[t].toInt + specSuffPen penalties nodes[t].rid + specConn conns pos_count.toNat nodes[t].rid eos_lid) := by
  intro rem
  induction rem with
  | zero =>
    intro u hrem hle
    have hge : ¬ (u < u_end) := by intro h; have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨none, u, feasible_loop3_done nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u hge, Or.inl rfl, ?_⟩
    exact ⟨fun _ t ht1 ht2 _ _ _ => by omega, fun _ => rfl⟩
  | succ rem ih =>
    intro u hrem hle
    have hlt : u.toNat < u_end.toNat := by omega
    have hu : u < u_end := UInt32.lt_iff_toNat_lt.mpr hlt
    have hub : u.toNat < nodes.size := by omega
    have hucb : u.toNat < fwd_cost.size := by rw [hfc.1]; exact hub
    have ⟨hnsz, _, hpc, _, heos, hcsz, hpsz, _, hcbounds, hpbounds, _, _, hnd_props⟩ := hb
    have hmax_n : MAX_NODES.toNat = 4096 := rfl
    have h_uadd : u.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_u1 : (u + 1).toNat = u.toNat + 1 := by rw [u32_add_toNat h_uadd]; rfl
    have hnonneg : ¬ ((u_end.toNat : Int) - (u.toNat : Int) < 0) := by omega
    have hstrict : ((u_end.toNat : Int) - ((u + 1).toNat : Int) < (u_end.toNat : Int) - (u.toNat : Int)) := by
      rw [h_u1]; omega
    let uc := fwd_cost[u.toNat]
    have huc_b : (0 : Int) ≤ uc.toInt ∧ uc.toInt ≤ INF_COST.toInt := hfc.2 u.toNat hucb
    have hinf_eq : (1000000000 : Int32) = INF_COST := rfl
    have hinf : INF_COST.toInt = 1000000000 := by decide
    by_cases huc_lt : uc < (1000000000 : Int32)
    · have huc_int : uc.toInt < INF_COST.toInt := by rw [← hinf_eq]; exact Int32.lt_iff_toInt_lt.mp huc_lt
      let un := nodes[u.toNat]
      have hunp := hnd_props u.toNat hub
      obtain ⟨sp, hsplook, hspspec⟩ := suff_pen_i32_ok penalties pos_count un.rid hpsz hunp.2.2.2.1 hpc
      obtain ⟨ec, heclook, hecspec⟩ := conn_i32_ok conns pos_count un.rid eos_lid hcsz hunp.2.2.2.1 heos hpc
      have hsp_b : sp.toNat ≤ 32767 := by
        have hunr : un.rid.toNat < pos_count.toNat := hunp.2.2.2.1
        have hpb := hpbounds (un.rid.toNat * 2 + 1) (by omega)
        have : MAX_PENALTY.toNat = 32767 := rfl
        have hse : specSuffPen penalties un.rid = ((penalties[un.rid.toNat * 2 + 1]'(by omega)).toNat : Int) := by
          unfold specSuffPen; simp [show un.rid.toNat * 2 + 1 < penalties.size by omega]
        have hsp_eq : (sp.toNat : Int) = ((penalties[un.rid.toNat * 2 + 1]'(by omega)).toNat : Int) := by rw [hspspec, hse]
        omega
      have hec_b : (0 : Int) ≤ ec.toInt ∧ ec.toInt ≤ 32767 := by
        have hidx := conn_idx_lt un.rid eos_lid pos_count hunp.2.2.2.1 heos hpc
        have hcb := hcbounds (un.rid.toNat * pos_count.toNat + eos_lid.toNat) (by omega)
        have : MAX_CONN_COST.toInt = 32767 := by decide
        have hse : specConn conns pos_count.toNat un.rid eos_lid = (conns[un.rid.toNat * pos_count.toNat + eos_lid.toNat]'(by omega)).toInt := by
          unfold specConn; simp [show un.rid.toNat * pos_count.toNat + eos_lid.toNat < conns.size by omega]
        rw [hecspec, hse]; omega
      have hsp32 : (raven_ofint_i32 (sp.toNat : Int)).toInt = (sp.toNat : Int) := i32_ofInt_toInt (by omega) (by omega)
      have hec32 : (raven_ofint_i32 ec.toInt).toInt = ec.toInt := i32_ofInt_toInt (by omega) (by omega)
      have ha1 := i32_add_ok (a := uc) (b := raven_ofint_i32 (sp.toNat : Int)) (by rw [hsp32]; omega) (by rw [hsp32]; omega)
      let s1 := uc + raven_ofint_i32 (sp.toNat : Int)
      have hs1_int : s1.toInt = uc.toInt + (sp.toNat : Int) := by
        show (uc + raven_ofint_i32 (sp.toNat : Int)).toInt = _; rw [ha1.2, hsp32]
      have ha2 := i32_add_ok (a := s1) (b := raven_ofint_i32 ec.toInt)
        (by rw [hs1_int, hec32]; omega) (by rw [hs1_int, hec32]; omega)
      let rhs := s1 + raven_ofint_i32 ec.toInt
      have hrhs_int : rhs.toInt = uc.toInt + (sp.toNat : Int) + ec.toInt := by
        show (s1 + raven_ofint_i32 ec.toInt).toInt = _; rw [ha2.2, hs1_int, hec32]
      by_cases hgt : best_cost > rhs
      · have hgt_int : rhs.toInt < best_cost.toInt := Int32.lt_iff_toInt_lt.mp hgt
        have hbody : feasible__loop3_body nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u =
            .ok (2, some false, u) := by
          unfold feasible__loop3_body; dsimp only
          rw [aget_ok_val fwd_cost u.toNat hucb, ebind_ok]
          simp only [show fwd_cost[u.toNat] = uc from rfl, huc_lt, decide_true, ↓reduceIte]
          rw [aget_ok_val nodes u.toNat hub, ebind_ok]
          simp only [show nodes[u.toNat] = un from rfl]
          rw [hsplook, ebind_ok, heclook, ebind_ok, ha1.1, ebind_ok,
            show uc + raven_ofint_i32 (sp.toNat : Int) = s1 from rfl,
            ha2.1, ebind_ok, show s1 + raven_ofint_i32 ec.toInt = rhs from rfl, pbind_ok]
          simp only [hgt, decide_true, ↓reduceIte, pure, Except.pure]
        have hres : feasible__loop3 nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u =
            .ok (some false, u) := by
          rw [feasible__loop3]
          simp only [hu, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            feasible__loop3_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        refine ⟨some false, u, hres, Or.inr rfl, ?_⟩
        constructor
        · intro h; cases h
        · intro hall
          have hu_ok := hall u.toNat (Nat.le_refl _) hlt hub hucb huc_int
          change best_cost.toInt ≤ uc.toInt + specSuffPen penalties un.rid + specConn conns pos_count.toNat un.rid eos_lid at hu_ok
          rw [← hspspec, ← hecspec] at hu_ok; omega
      · have hle_int : best_cost.toInt ≤ rhs.toInt := by
          have : ¬ (rhs.toInt < best_cost.toInt) := fun hc => hgt (Int32.lt_iff_toInt_lt.mpr hc); omega
        have hbody : feasible__loop3_body nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u =
            .ok (0, none, u + 1) := by
          unfold feasible__loop3_body; dsimp only
          rw [aget_ok_val fwd_cost u.toNat hucb, ebind_ok]
          simp only [show fwd_cost[u.toNat] = uc from rfl, huc_lt, decide_true, ↓reduceIte]
          rw [aget_ok_val nodes u.toNat hub, ebind_ok]
          simp only [show nodes[u.toNat] = un from rfl]
          rw [hsplook, ebind_ok, heclook, ebind_ok, ha1.1, ebind_ok,
            show uc + raven_ofint_i32 (sp.toNat : Int) = s1 from rfl,
            ha2.1, ebind_ok, show s1 + raven_ofint_i32 ec.toInt = rhs from rfl, pbind_ok]
          simp only [hgt, decide_false, Bool.false_eq_true, ↓reduceIte, u32_add_ok h_uadd, ebind_ok, pure, Except.pure]
        have hdec : feasible__loop3_m nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end (u + 1) <
                    feasible__loop3_m nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u := by
          unfold feasible__loop3_m feasible__loop3_measure; simp only [pure, Except.pure]; rw [h_u1]; omega
        have hstep : feasible__loop3 nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u =
            feasible__loop3 nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end (u + 1) := by
          rw [feasible__loop3]
          simp only [hu, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            feasible__loop3_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
            hstrict, hdec, ↓reduceDIte]
          rfl
        obtain ⟨ropt, u', hok, hor, hiff⟩ := ih (u + 1) (by omega) (by omega)
        refine ⟨ropt, u', by rw [hstep, hok], hor, ?_⟩
        rw [hiff]
        constructor
        · intro hall t ht1 ht2 ht htc hti
          by_cases htu : t = u.toNat
          · subst htu
            change best_cost.toInt ≤ uc.toInt + specSuffPen penalties un.rid + specConn conns pos_count.toNat un.rid eos_lid
            rw [← hspspec, ← hecspec]; omega
          · exact hall t (by omega) ht2 ht htc hti
        · intro hall t ht1 ht2 ht htc hti; exact hall t (by omega) ht2 ht htc hti
    · have huc_ge : ¬ (uc.toInt < INF_COST.toInt) := fun hc => huc_lt (Int32.lt_iff_toInt_lt.mpr (by rw [hinf_eq]; exact hc))
      have hbody : feasible__loop3_body nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u =
          .ok (0, none, u + 1) := by
        unfold feasible__loop3_body; dsimp only
        rw [aget_ok_val fwd_cost u.toNat hucb, ebind_ok]
        simp only [show fwd_cost[u.toNat] = uc from rfl, huc_lt, decide_false, Bool.false_eq_true, ↓reduceIte,
          u32_add_ok h_uadd, ebind_ok, pure, Except.pure]
      have hdec : feasible__loop3_m nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end (u + 1) <
                  feasible__loop3_m nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u := by
        unfold feasible__loop3_m feasible__loop3_measure; simp only [pure, Except.pure]; rw [h_u1]; omega
      have hstep : feasible__loop3 nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end u =
          feasible__loop3 nodes eos_lid conns penalties pos_count fwd_cost best_cost u_end (u + 1) := by
        rw [feasible__loop3]
        simp only [hu, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          feasible__loop3_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨ropt, u', hok, hor, hiff⟩ := ih (u + 1) (by omega) (by omega)
      refine ⟨ropt, u', by rw [hstep, hok], hor, ?_⟩
      rw [hiff]
      constructor
      · intro hall t ht1 ht2 ht htc hti
        by_cases htu : t = u.toNat
        · subst htu; exact absurd hti huc_ge
        · exact hall t (by omega) ht2 ht htc hti
      · intro hall t ht1 ht2 ht htc hti; exact hall t (by omega) ht2 ht htc hti

theorem feasible_iff (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (best_cost : Int32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size) :
    ∃ res : Bool,
      feasible nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost = .ok res ∧
      (res = true ↔ FeasibleSpec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost) := by
  by_cases hrl0 : reading_len = 0
  · refine ⟨decide (best_cost ≤ 0), ?_, ?_⟩
    · unfold feasible; simp [hrl0, pure, Except.pure]
    · unfold FeasibleSpec; simp only [hrl0, ↓reduceIte, decide_eq_true_eq]
      exact Int32.le_iff_toInt_le
  · have ⟨_, hrl_le, _, _, _, _, _, heosz, _, _, heob, heom, _⟩ := hb
    have hmaxr : MAX_READING.toNat = 64 := rfl
    have hrl_pos : 1 ≤ reading_len.toNat := by
      have : reading_len.toNat ≠ 0 := fun h => hrl0 (UInt16.toNat_inj.mp h); omega
    have h1n : (1 : UInt16).toNat = 1 := rfl
    obtain ⟨ropt0, pos', hloop0, hor0, hiff0⟩ :=
      feasible_loop0_spec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost
        hb hfc reading_len.toNat 1 (by rw [h1n]; omega) (by rw [h1n]; omega) (by rw [h1n]; omega)
    cases hor0 with
    | inr hr0 =>
      subst hr0
      refine ⟨false, ?_, ?_⟩
      · unfold feasible; simp [hrl0, hloop0, bind, Except.bind, pure, Except.pure]
      · unfold FeasibleSpec; simp only [hrl0, ↓reduceIte, Bool.false_eq_true, false_iff]
        intro ⟨hnodes, _⟩
        have hnone : some false = none := hiff0.mpr (fun p hp1 hp2 => hnodes p (by rw [h1n] at hp1; exact hp1) hp2)
        cases hnone
    | inl hr0 =>
      subst hr0
      have he1 : reading_len.toNat < end_offsets.size := by omega
      have he2 : reading_len.toNat + 1 < end_offsets.size := by omega
      have hr_add : reading_len.toNat + (1 : UInt16).toNat < 65536 := by rw [h1n]; omega
      have hr_to : (reading_len + 1).toNat = reading_len.toNat + 1 := by rw [u16_add_toNat hr_add]; rfl
      let ubeg := end_offsets[reading_len.toNat]
      let uend := end_offsets[reading_len.toNat + 1]
      have hub_le : ubeg.toNat ≤ uend.toNat := heom reading_len.toNat he2
      have hue_ns : uend.toNat ≤ nodes.size := heob (reading_len.toNat + 1) he2
      obtain ⟨ropt3, u', hloop3, hor3, hiff3⟩ :=
        feasible_loop3_spec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count
          fwd_cost best_cost uend hb hfc hue_ns (uend.toNat - ubeg.toNat) ubeg rfl hub_le
      cases hor3 with
      | inl hr3 =>
        subst hr3
        refine ⟨true, ?_, ?_⟩
        · unfold feasible; dsimp only
          simp only [hrl0, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [hloop0, ebind_ok, aget_ok_val end_offsets reading_len.toNat he1, ebind_ok,
            u16_add_ok hr_add, ebind_ok, pbind_ok, hr_to,
            aget_ok_val end_offsets (reading_len.toNat + 1) he2, ebind_ok]
          simp only [show end_offsets[reading_len.toNat] = ubeg from rfl,
            show end_offsets[reading_len.toNat + 1] = uend from rfl, hloop3, ebind_ok]
          rfl
        · unfold FeasibleSpec; simp only [hrl0, ↓reduceIte, true_iff]
          exact ⟨fun p hp1 hp2 => (hiff0.mp rfl) p (by rw [h1n]; exact hp1) hp2,
                 fun _ _ u hu1 hu2 hu huc hui => (hiff3.mp rfl) u hu1 hu2 hu huc hui⟩
      | inr hr3 =>
        subst hr3
        refine ⟨false, ?_, ?_⟩
        · unfold feasible; dsimp only
          simp only [hrl0, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [hloop0, ebind_ok, aget_ok_val end_offsets reading_len.toNat he1, ebind_ok,
            u16_add_ok hr_add, ebind_ok, pbind_ok, hr_to,
            aget_ok_val end_offsets (reading_len.toNat + 1) he2, ebind_ok]
          simp only [show end_offsets[reading_len.toNat] = ubeg from rfl,
            show end_offsets[reading_len.toNat + 1] = uend from rfl, hloop3, ebind_ok]
          rfl
        · unfold FeasibleSpec; simp only [hrl0, ↓reduceIte, Bool.false_eq_true, false_iff]
          intro ⟨_, heos⟩
          have hnone : some false = none := hiff3.mpr (fun u hu1 hu2 hu huc hui => heos he1 he2 u hu1 hu2 hu huc hui)
          cases hnone

/-- Main certificate optimality theorem (design 5.4):
    If `feasible` accepts `fwd_cost` and `best_cost`, then no tiling path is cheaper than `best_cost`
    (and any tiling path achieving `best_cost` is globally optimal). Also `feasible = .ok true ↔ FeasibleSpec`. -/
theorem feasible_optimal (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (best_cost : Int32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size) :
    ∃ res : Bool,
      feasible nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost = .ok res ∧
      (res = true ↔ FeasibleSpec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost) ∧
      (res = true → ∀ (path : Array UInt32), Tiles nodes path reading_len →
        best_cost.toInt ≤ specPathCost nodes path bos_rid eos_lid conns penalties pos_count.toNat) := by
  obtain ⟨res, hok, hiff⟩ := feasible_iff nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost hb hfc
  refine ⟨res, hok, hiff, fun hres path ht =>
    feasible_implies_optimal nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost hb hfc (hiff.mp hres) path ht⟩

theorem feasible_ok (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (best_cost : Int32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size) :
    feasible_no_fault nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost := by
  obtain ⟨r, hr, _⟩ := feasible_iff nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost hb hfc
  unfold feasible_no_fault; rw [hr]; rfl

theorem feasible_ok_witness :
    ∃ (nodes : Array Node) (end_offsets : Array UInt32)
      (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
      (pos_count : UInt32) (fwd_cost : Array Int32) (_ : Int32),
      ∃ (_ : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count),
      ∃ (_ : FwdCostBounded fwd_cost nodes.size),
        True :=
  ⟨#[], #[0, 0], 0, 0, 0, #[0], #[0, 0], 1, #[], 0, bounded_empty, ⟨rfl, fun _ hi => by have : _ < 0 := hi; omega⟩, trivial⟩

-- ============================================================================
-- 6. heap_push and heap_pop (binary min-heap order & multiset preservation)
-- ============================================================================

private theorem countIn_set_out (h : Array Heap_Entry) (idx : Nat) (x : Heap_Entry) (hi : idx < h.size) :
    ∀ (sz : Nat), sz ≤ idx → ∀ (v : Heap_Entry), countIn (h.set idx x hi) sz v = countIn h sz v := by
  intro sz
  induction sz with
  | zero => intro _ _; rfl
  | succ n ih =>
    intro hle v
    unfold countIn
    rw [ih (by omega)]
    by_cases hn : n < h.size
    · have hn' : n < (h.set idx x hi).size := by rw [Array.size_set]; exact hn
      simp only [hn, hn', ↓reduceDIte, array_set_get, show n ≠ idx by omega, ↓reduceIte]
    · have hn' : ¬ (n < (h.set idx x hi).size) := by rw [Array.size_set]; exact hn
      simp only [hn, hn', ↓reduceDIte]

private theorem countIn_set_in (h : Array Heap_Entry) (idx : Nat) (x : Heap_Entry) (hi : idx < h.size) :
    ∀ (sz : Nat), idx < sz → sz ≤ h.size → ∀ (v : Heap_Entry),
      countIn (h.set idx x hi) sz v + (if h[idx] = v then 1 else 0) =
      countIn h sz v + (if x = v then 1 else 0) := by
  intro sz
  induction sz with
  | zero => intro hlt; omega
  | succ n ih =>
    intro hlt hle v
    unfold countIn
    have hn : n < h.size := by omega
    have hn' : n < (h.set idx x hi).size := by rw [Array.size_set]; exact hn
    simp only [hn, hn', ↓reduceDIte, array_set_get]
    by_cases heq : n = idx
    · subst heq
      simp only [↓reduceIte, countIn_set_out h n x hi n (Nat.le_refl _) v]
      omega
    · simp only [heq, ↓reduceIte]
      have hrec := ih (by omega) (by omega) v
      omega

private theorem countIn_swap (h : Array Heap_Entry) (sz a b : Nat)
    (ha : a < sz) (hb : b < sz) (hsz : sz ≤ h.size)
    (ha' : a < h.size) (hb' : b < h.size) (hb1 : b < (h.set a (h[b]'hb') ha').size) :
    ∀ (v : Heap_Entry), countIn ((h.set a (h[b]'hb') ha').set b (h[a]'ha') hb1) sz v = countIn h sz v := by
  intro v
  let h1 := h.set a (h[b]'hb') ha'
  by_cases hab : a = b
  · subst hab
    have h2_eq : h1.set a (h[a]'ha') hb1 = h := by
      apply Array.ext
      · simp [h1]
      · intro i hi1 hi2
        rw [array_set_get]
        by_cases hia : i = a
        · subst hia; simp
        · simp only [hia, ↓reduceIte]; rw [array_set_get]; simp [hia]
    rw [h2_eq]
  · have hget1 : h1[b]'hb1 = h[b]'hb' := by rw [array_set_get]; simp [Ne.symm hab]
    have h1c := countIn_set_in h a (h[b]'hb') ha' sz ha hsz v
    have h2c := countIn_set_in h1 b (h[a]'ha') hb1 sz hb (by simp [h1]; exact hsz) v
    rw [hget1] at h2c
    dsimp only [h1] at h2c
    by_cases hca : h[a]'ha' = v <;> by_cases hcb : h[b]'hb' = v <;> simp_all only [↓reduceIte] <;> omega

private theorem heap_root_le (heap : Array Heap_Entry) (sz : Nat) (ho : HeapOrd heap sz) :
    ∀ (i : Nat) (hi : i < sz), (heap[0]'(by have := ho.1; omega)).f_cost.toInt ≤ (heap[i]'(by have := ho.1; omega)).f_cost.toInt := by
  have hsz := ho.1
  intro i
  induction i using Nat.strongRecOn with
  | ind n ih =>
    intro hn
    by_cases h0 : n = 0
    · subst h0; exact Int.le_refl _
    · have hp_lt : (n - 1) / 2 < n := by omega
      have h1 := ih ((n - 1) / 2) hp_lt (by omega)
      have h2 := ho.2 n hn (by omega) (by omega) (by omega)
      exact Int.le_trans h1 h2

/-- Almost-min-heap for sift-up: heap order holds everywhere except possibly between `idx` and its parent,
    and `idx`'s children (if any) are >= `idx`'s parent. -/
private def SiftUpInv (heap : Array Heap_Entry) (sz idx : Nat) : Prop :=
  sz ≤ heap.size ∧ idx < sz ∧
  (∀ (c : Nat), c < sz → c > 0 → c ≠ idx →
    ∀ (hp : (c - 1) / 2 < heap.size) (hcb : c < heap.size),
      (heap[(c - 1) / 2]'hp).f_cost.toInt ≤ (heap[c]'hcb).f_cost.toInt) ∧
  (idx > 0 → ∀ (c : Nat), c < sz → c > 0 → (c - 1) / 2 = idx →
    ∀ (hp : (idx - 1) / 2 < heap.size) (hcb : c < heap.size),
      (heap[(idx - 1) / 2]'hp).f_cost.toInt ≤ (heap[c]'hcb).f_cost.toInt)

private theorem heap_push_loop_done (heap : Array Heap_Entry) (idx : UInt32) (h : ¬ (idx > 0)) :
    heap_push__loop0 heap idx = .ok (none, heap, idx) := by
  rw [heap_push__loop0]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem heap_push_loop_spec (sz : Nat) (_hsz_max : sz ≤ MAX_HEAP.toNat) :
    ∀ (rem : Nat) (heap : Array Heap_Entry) (idx : UInt32),
      idx.toNat = rem → SiftUpInv heap sz idx.toNat →
      ∃ (heap' : Array Heap_Entry) (idx' : UInt32),
        heap_push__loop0 heap idx = .ok (none, heap', idx') ∧
        heap'.size = heap.size ∧
        HeapOrd heap' sz ∧
        (∀ v, countIn heap' sz v = countIn heap sz v) := by
  intro rem
  induction rem using Nat.strongRecOn with
  | ind m ih =>
    intro heap idx hm hinv
    obtain ⟨hsz_le, hidx_lt, hord_ex, hgrand⟩ := hinv
    by_cases h0 : m = 0
    · have hnot : ¬ (idx > 0) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; have : (0 : UInt32).toNat = 0 := rfl; omega
      refine ⟨heap, idx, heap_push_loop_done heap idx hnot, rfl, ⟨hsz_le, ?_⟩, fun _ => rfl⟩
      intro c hc hcpos hp hcb
      exact hord_ex c hc hcpos (by omega) hp hcb
    · have hidx_pos : (0 : UInt32) < idx := UInt32.lt_iff_toNat_lt.mpr (by have : (0 : UInt32).toNat = 0 := rfl; omega)
      have h1_le : (1 : UInt32).toNat ≤ idx.toNat := by have : (1 : UInt32).toNat = 1 := rfl; omega
      have hsub_to : (idx - 1).toNat = idx.toNat - 1 := by rw [u32_sub_toNat h1_le]; rfl
      let parent : UInt32 := (idx - 1) / (2 : UInt32)
      have hpar_to : parent.toNat = (idx.toNat - 1) / 2 := by
        unfold parent; rw [UInt32.toNat_div, hsub_to]; rfl
      have hpar_lt : parent.toNat < idx.toNat := by omega
      have hpar_b : parent.toNat < heap.size := by omega
      have hidx_b : idx.toNat < heap.size := by omega
      have hnonneg : ¬ ((idx.toNat : Int) < 0) := by omega
      let p_ent := heap[parent.toNat]
      let c_ent := heap[idx.toNat]
      by_cases hle : p_ent.f_cost ≤ c_ent.f_cost
      · have hle_int : p_ent.f_cost.toInt ≤ c_ent.f_cost.toInt := Int32.le_iff_toInt_le.mp hle
        have hbody : heap_push__loop0_body heap idx = .ok (1, none, heap, idx) := by
          unfold heap_push__loop0_body; dsimp only
          rw [u32_sub_ok h1_le, ebind_ok]
          simp only [pure, Except.pure, show (idx - 1) / (2 : UInt32) = parent from rfl, ebind_ok]
          rw [aget_ok_val heap parent.toNat hpar_b, ebind_ok, aget_ok_val heap idx.toNat hidx_b, ebind_ok]
          simp [show heap[parent.toNat] = p_ent from rfl, show heap[idx.toNat] = c_ent from rfl, hle]
        have hres : heap_push__loop0 heap idx = .ok (none, heap, idx) := by
          rw [heap_push__loop0]
          simp only [hidx_pos, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            heap_push__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        refine ⟨heap, idx, hres, rfl, ⟨hsz_le, ?_⟩, fun _ => rfl⟩
        intro c hc hcpos hp hcb
        by_cases hci : c = idx.toNat
        · subst hci
          have h1 := getElem_congr heap hpar_to.symm hp hpar_b
          rw [h1]; exact hle_int
        · exact hord_ex c hc hcpos hci hp hcb
      · have hgt_int : c_ent.f_cost.toInt < p_ent.f_cost.toInt := by
          have : ¬ (p_ent.f_cost.toInt ≤ c_ent.f_cost.toInt) := fun hc => hle (Int32.le_iff_toInt_le.mpr hc); omega
        let h1 := heap.set parent.toNat c_ent hpar_b
        have hidx_b1 : idx.toNat < h1.size := by simp [h1]; exact hidx_b
        let h2 := h1.set idx.toNat p_ent hidx_b1
        have h2_sz : h2.size = heap.size := by simp [h2, h1]
        have hbody : heap_push__loop0_body heap idx = .ok (0, none, h2, parent) := by
          unfold heap_push__loop0_body; dsimp only
          rw [u32_sub_ok h1_le, ebind_ok, pbind_ok,
            show (idx - 1) / (2 : UInt32) = parent from rfl,
            aget_ok_val heap parent.toNat hpar_b, ebind_ok, aget_ok_val heap idx.toNat hidx_b, ebind_ok]
          simp only [show heap[parent.toNat] = p_ent from rfl, show heap[idx.toNat] = c_ent from rfl,
            hle, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [ebind_ok, aset_ok_val heap parent.toNat c_ent hpar_b, ebind_ok]
          change (do
            let _ ← raven_aget h1 (idx.toNat : Int)
            let heap ← raven_aset h1 (idx.toNat : Int) p_ent
            pure (0, none, heap, parent)) = .ok (0, none, h2, parent)
          rw [aget_ok_val h1 idx.toNat hidx_b1, ebind_ok, aset_ok_val h1 idx.toNat p_ent hidx_b1, ebind_ok]
          rfl
        have hstrict : (parent.toNat : Int) < (idx.toNat : Int) := by omega
        have hdec : heap_push__loop0_m h2 parent < heap_push__loop0_m heap idx := by
          unfold heap_push__loop0_m heap_push__loop0_measure; simp only [pure, Except.pure]; omega
        have hstep : heap_push__loop0 heap idx = heap_push__loop0 h2 parent := by
          rw [heap_push__loop0]
          simp only [hidx_pos, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            heap_push__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
            hstrict, hdec, ↓reduceDIte]
          rfl
        have h2_get : ∀ (k : Nat) (hk : k < h2.size),
            h2[k]'hk = if k = idx.toNat then p_ent else if k = parent.toNat then c_ent else heap[k]'(by omega) := by
          intro k hk
          dsimp only [h2]
          rw [array_set_get]
          by_cases hki : k = idx.toNat
          · simp [hki]
          · simp only [hki, ↓reduceIte]
            dsimp only [h1]
            rw [array_set_get]
        have hpar_ne_idx : parent.toNat ≠ idx.toNat := by omega
        have hinv' : SiftUpInv h2 sz parent.toNat := by
          refine ⟨by omega, by omega, ?_, ?_⟩
          · intro c hc hcpos hcp hp hcb
            rw [h2_get ((c - 1) / 2) hp, h2_get c hcb]
            by_cases hci : c = idx.toNat
            · subst hci
              simp only [↓reduceIte, hpar_to.symm, hpar_ne_idx]
              exact Int.le_of_lt hgt_int
            · by_cases hpc : (c - 1) / 2 = idx.toNat
              · simp only [hci, hcp, hpc, ↓reduceIte]
                have hgr := hgrand (by omega) c hc hcpos hpc (by omega) (by omega)
                have hpeq := getElem_congr heap hpar_to.symm (by omega) hpar_b
                rw [hpeq] at hgr; exact hgr
              · by_cases hpp : (c - 1) / 2 = parent.toNat
                · simp only [hci, hcp, hpp, hpar_ne_idx, ↓reduceIte]
                  have hold := hord_ex c hc hcpos hci (by omega) (by omega)
                  have hpeq := getElem_congr heap hpp (by omega) hpar_b
                  rw [hpeq] at hold; exact Int.le_trans (Int.le_of_lt hgt_int) hold
                · simp only [hci, hcp, hpc, hpp, ↓reduceIte]
                  exact hord_ex c hc hcpos hci (by omega) (by omega)
          · intro hppos c hc hcpos hcp hp hcb
            rw [h2_get ((parent.toNat - 1) / 2) hp, h2_get c hcb]
            have hgp_ne_i : (parent.toNat - 1) / 2 ≠ idx.toNat := by omega
            have hgp_ne_p : (parent.toNat - 1) / 2 ≠ parent.toNat := by omega
            have hc_ne_p : c ≠ parent.toNat := by omega
            simp only [hgp_ne_i, hgp_ne_p, hc_ne_p, ↓reduceIte]
            by_cases hci : c = idx.toNat
            · subst hci; simp only [↓reduceIte]
              exact hord_ex parent.toNat (by omega) hppos (by omega) (by omega) hpar_b
            · simp only [hci, ↓reduceIte]
              have h1o := hord_ex parent.toNat (by omega) hppos (by omega) (by omega) hpar_b
              have h2o := hord_ex c hc hcpos hci (by omega) (by omega)
              have hpeq := getElem_congr heap hcp (by omega) hpar_b
              rw [hpeq] at h2o
              exact Int.le_trans h1o h2o
        obtain ⟨heap', idx', hok, hsz', hord', hcnt'⟩ := ih parent.toNat (by omega) h2 parent rfl hinv'
        refine ⟨heap', idx', by rw [hstep, hok], by rw [hsz', h2_sz], hord', ?_⟩
        intro v
        rw [hcnt' v]
        exact countIn_swap heap sz parent.toNat idx.toNat (by omega) (by omega) hsz_le hpar_b hidx_b hidx_b1 v

theorem heap_push_perm (heap : Array Heap_Entry) (size : UInt32) (entry : Heap_Entry)
    (hcap : heap.size ≤ MAX_HEAP.toNat)
    (hord : HeapOrd heap size.toNat) :
    ∃ (new_sz : UInt32) (heap' : Array Heap_Entry),
      heap_push heap size entry = .ok (new_sz, heap') ∧
      heap'.size = heap.size ∧
      (size.toNat < heap.size →
        new_sz.toNat = size.toNat + 1 ∧
        HeapOrd heap' (size.toNat + 1) ∧
        ∀ v, countIn heap' (size.toNat + 1) v = countIn heap size.toNat v + (if entry = v then 1 else 0)) ∧
      (size.toNat ≥ heap.size →
        new_sz = size ∧ heap' = heap) := by
  have hmaxh : MAX_HEAP.toNat = 65536 := rfl
  have hlen_ok := u32_len_ok (n := heap.size) (by omega)
  have hcap_to : (UInt32.ofNat heap.size).toNat = heap.size := u32_ofNat_toNat (by omega)
  by_cases hlt : size.toNat < heap.size
  · have hnge : ¬ (UInt32.ofNat heap.size ≤ size) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
    have h_sadd : size.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_s1 : (size + 1).toNat = size.toNat + 1 := by rw [u32_add_toNat h_sadd]; rfl
    let h1 := heap.set size.toNat entry hlt
    have h1_sz : h1.size = heap.size := Array.size_set hlt
    have hinv : SiftUpInv h1 (size.toNat + 1) size.toNat := by
      refine ⟨by omega, by omega, ?_, ?_⟩
      · intro c hc hcpos hcs hp hcb
        have hc_old : c < size.toNat := by omega
        have hp_old : (c - 1) / 2 < size.toNat := by omega
        dsimp only [h1]
        rw [array_set_get, array_set_get]
        simp only [show (c - 1) / 2 ≠ size.toNat by omega, show c ≠ size.toNat by omega, ↓reduceIte]
        exact hord.2 c hc_old hcpos (by omega) (by omega)
      · intro _ c hc _ hcp _ _; omega
    obtain ⟨heap', idx', hloop, hsz', hord', hcnt'⟩ :=
      heap_push_loop_spec (size.toNat + 1) (by omega) size.toNat h1 size rfl hinv
    refine ⟨size + 1, heap', ?_, by rw [hsz', h1_sz], ?_, fun h => by omega⟩
    · unfold heap_push; dsimp only
      rw [hlen_ok, ebind_ok]
      simp only [hnge, decide_false, Bool.false_eq_true, ↓reduceIte]
      rw [aget_ok_val heap size.toNat hlt, ebind_ok, aset_ok_val heap size.toNat entry hlt, ebind_ok]
      change (do
        let t8 ← heap_push__loop0 h1 size
        let t9 ← raven_add_u32 size (1 : UInt32)
        pure (t9, t8.2.1)) = .ok (size + 1, heap')
      rw [hloop, ebind_ok, u32_add_ok h_sadd, ebind_ok]
      rfl
    · intro _
      refine ⟨h_s1, hord', ?_⟩
      intro v
      rw [hcnt' v]
      conv => lhs; unfold countIn
      have hlt1 : size.toNat < h1.size := by rw [h1_sz]; exact hlt
      simp only [hlt1, ↓reduceDIte]
      rw [countIn_set_out heap size.toNat entry hlt size.toNat (Nat.le_refl _) v]
      dsimp only [h1]; rw [array_set_get]; simp
  · have hge : UInt32.ofNat heap.size ≤ size := UInt32.le_iff_toNat_le.mpr (by omega)
    refine ⟨size, heap, ?_, rfl, fun h => by omega, fun _ => ⟨rfl, rfl⟩⟩
    unfold heap_push; dsimp only
    rw [hlen_ok, ebind_ok]
    simp only [hge, decide_true, ↓reduceIte, pure, Except.pure]

theorem heap_push_ok (heap : Array Heap_Entry) (size : UInt32) (entry : Heap_Entry)
    (hcap : heap.size ≤ MAX_HEAP.toNat) :
    heap_push_no_fault heap size entry := by
  have hmaxh : MAX_HEAP.toNat = 65536 := rfl
  have hlen_ok := u32_len_ok (n := heap.size) (by omega)
  have hcap_to : (UInt32.ofNat heap.size).toNat = heap.size := u32_ofNat_toNat (by omega)
  by_cases hlt : size.toNat < heap.size
  · have hnge : ¬ (UInt32.ofNat heap.size ≤ size) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
    have h_sadd : size.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hloop_ok : ∀ (rem : Nat) (h : Array Heap_Entry) (idx : UInt32),
        idx.toNat = rem → idx.toNat < h.size → h.size ≤ MAX_HEAP.toNat →
        ∃ h' idx', heap_push__loop0 h idx = .ok (none, h', idx') ∧ h'.size = h.size := by
      intro rem
      induction rem using Nat.strongRecOn with
      | ind m ih =>
        intro h idx hm hidx hsz
        by_cases h0 : m = 0
        · have hnot : ¬ (idx > 0) := fun hc => by have := UInt32.lt_iff_toNat_lt.mp hc; have : (0 : UInt32).toNat = 0 := rfl; omega
          exact ⟨h, idx, heap_push_loop_done h idx hnot, rfl⟩
        · have hidx_pos : (0 : UInt32) < idx := UInt32.lt_iff_toNat_lt.mpr (by have : (0 : UInt32).toNat = 0 := rfl; omega)
          have h1_le : (1 : UInt32).toNat ≤ idx.toNat := by have : (1 : UInt32).toNat = 1 := rfl; omega
          have hsub_to : (idx - 1).toNat = idx.toNat - 1 := by rw [u32_sub_toNat h1_le]; rfl
          let parent : UInt32 := (idx - 1) / (2 : UInt32)
          have hpar_to : parent.toNat = (idx.toNat - 1) / 2 := by unfold parent; rw [UInt32.toNat_div, hsub_to]; rfl
          have hpar_b : parent.toNat < h.size := by omega
          have hnonneg : ¬ ((idx.toNat : Int) < 0) := by omega
          by_cases hle : h[parent.toNat].f_cost ≤ h[idx.toNat].f_cost
          · have hbody : heap_push__loop0_body h idx = .ok (1, none, h, idx) := by
              unfold heap_push__loop0_body; dsimp only
              rw [u32_sub_ok h1_le, ebind_ok]
              simp only [pure, Except.pure, show (idx - 1) / (2 : UInt32) = parent from rfl, ebind_ok]
              rw [aget_ok_val h parent.toNat hpar_b, ebind_ok, aget_ok_val h idx.toNat hidx, ebind_ok]
              simp [hle]
            refine ⟨h, idx, ?_, rfl⟩
            rw [heap_push__loop0]
            simp only [hidx_pos, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              heap_push__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
            rfl
          · let h1 := h.set parent.toNat h[idx.toNat] hpar_b
            have hidx1 : idx.toNat < h1.size := by simp [h1]; exact hidx
            let h2 := h1.set idx.toNat h[parent.toNat] hidx1
            have hbody : heap_push__loop0_body h idx = .ok (0, none, h2, parent) := by
              unfold heap_push__loop0_body; dsimp only
              rw [u32_sub_ok h1_le, ebind_ok, pbind_ok,
                show (idx - 1) / (2 : UInt32) = parent from rfl,
                aget_ok_val h parent.toNat hpar_b, ebind_ok, aget_ok_val h idx.toNat hidx, ebind_ok]
              simp only [hle, decide_false, Bool.false_eq_true, ↓reduceIte]
              rw [ebind_ok, aset_ok_val h parent.toNat h[idx.toNat] hpar_b, ebind_ok]
              change (do
                let _ ← raven_aget h1 (idx.toNat : Int)
                let heap ← raven_aset h1 (idx.toNat : Int) h[parent.toNat]
                pure (0, none, heap, parent)) = .ok (0, none, h2, parent)
              rw [aget_ok_val h1 idx.toNat hidx1, ebind_ok, aset_ok_val h1 idx.toNat h[parent.toNat] hidx1, ebind_ok]
              rfl
            have hstrict : (parent.toNat : Int) < (idx.toNat : Int) := by omega
            have hdec : heap_push__loop0_m h2 parent < heap_push__loop0_m h idx := by
              unfold heap_push__loop0_m heap_push__loop0_measure; simp only [pure, Except.pure]; omega
            have hstep : heap_push__loop0 h idx = heap_push__loop0 h2 parent := by
              rw [heap_push__loop0]
              simp only [hidx_pos, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
                heap_push__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
                hstrict, hdec, ↓reduceDIte]
              rfl
            obtain ⟨h', idx', hok, hsz'⟩ := ih parent.toNat (by omega) h2 parent rfl (by simp [h2, h1]; exact hpar_b) (by simp [h2, h1]; exact hsz)
            exact ⟨h', idx', by rw [hstep, hok], by simp [hsz', h2, h1]⟩
    obtain ⟨h', idx', hloop, _⟩ := hloop_ok size.toNat (heap.set size.toNat entry hlt) size rfl (by simp; exact hlt) (by simp; exact hcap)
    unfold heap_push_no_fault heap_push; dsimp only
    rw [hlen_ok, ebind_ok]
    simp only [hnge, decide_false, Bool.false_eq_true, ↓reduceIte]
    rw [aget_ok_val heap size.toNat hlt, ebind_ok, aset_ok_val heap size.toNat entry hlt, ebind_ok,
      hloop, ebind_ok, u32_add_ok h_sadd, ebind_ok]
    rfl
  · have hge : UInt32.ofNat heap.size ≤ size := UInt32.le_iff_toNat_le.mpr (by omega)
    unfold heap_push_no_fault heap_push; dsimp only
    rw [hlen_ok, ebind_ok]
    simp only [hge, decide_true, ↓reduceIte, pure, Except.pure]
    rfl

theorem heap_push_ok_witness :
    ∃ (heap : Array Heap_Entry) (_ : UInt32) (_ : Heap_Entry),
      ∃ (_ : heap.size ≤ MAX_HEAP.toNat),
        True :=
  ⟨#[], 0, default, by decide, trivial⟩

-- ============================================================================
-- 7. heap_pop
-- ============================================================================

/-- Almost-min-heap for sift-down: heap order holds everywhere except possibly between `idx` and its children,
    and if `idx > 0`, `idx`'s children are >= `idx`'s parent. -/
private def SiftDownInv (heap : Array Heap_Entry) (sz idx : Nat) : Prop :=
  sz ≤ heap.size ∧ idx < sz ∧
  (∀ (c : Nat), c < sz → c > 0 → (c - 1) / 2 ≠ idx →
    ∀ (hp : (c - 1) / 2 < heap.size) (hcb : c < heap.size),
      (heap[(c - 1) / 2]'hp).f_cost.toInt ≤ (heap[c]'hcb).f_cost.toInt) ∧
  (idx > 0 → ∀ (c : Nat), c < sz → c > 0 → (c - 1) / 2 = idx →
    ∀ (hp : (idx - 1) / 2 < heap.size) (hcb : c < heap.size),
      (heap[(idx - 1) / 2]'hp).f_cost.toInt ≤ (heap[c]'hcb).f_cost.toInt)

private theorem heap_pop_loop_done (heap : Array Heap_Entry) (new_size idx : UInt32) (h : ¬ (idx < new_size)) :
    heap_pop__loop0 heap new_size idx = .ok (none, heap, idx) := by
  rw [heap_pop__loop0]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem heap_pop_loop_spec (new_size : UInt32) (hsz_max : new_size.toNat ≤ MAX_HEAP.toNat) :
    ∀ (rem : Nat) (heap : Array Heap_Entry) (idx : UInt32),
      new_size.toNat - idx.toNat = rem → SiftDownInv heap new_size.toNat idx.toNat →
      ∃ (heap' : Array Heap_Entry) (idx' : UInt32),
        heap_pop__loop0 heap new_size idx = .ok (none, heap', idx') ∧
        heap'.size = heap.size ∧
        HeapOrd heap' new_size.toNat ∧
        (∀ v, countIn heap' new_size.toNat v = countIn heap new_size.toNat v) := by
  intro rem
  induction rem using Nat.strongRecOn with
  | ind m ih =>
    intro heap idx hm hinv
    obtain ⟨hsz_le, hidx_lt, hord_ex, hgrand⟩ := hinv
    have hhi : idx < new_size := UInt32.lt_iff_toNat_lt.mpr hidx_lt
    have hmaxh : MAX_HEAP.toNat = 65536 := rfl
    have h2 : (2 : UInt32).toNat = 2 := rfl
    have h1 : (1 : UInt32).toNat = 1 := rfl
    have hmul : idx.toNat * (2 : UInt32).toNat < 4294967296 := by rw [h2]; omega
    have hmto : (idx * 2).toNat = idx.toNat * 2 := by rw [u32_mul_toNat hmul, h2]
    have hadd1 : (idx * 2).toNat + (1 : UInt32).toNat < 4294967296 := by rw [hmto, h1]; omega
    let left : UInt32 := idx * 2 + 1
    have hleft_to : left.toNat = idx.toNat * 2 + 1 := by unfold left; rw [u32_add_toNat hadd1, hmto, h1]
    have hnonneg : ¬ ((new_size.toNat : Int) - (idx.toNat : Int) < 0) := by omega
    by_cases hleaf : new_size.toNat ≤ left.toNat
    · have hge : new_size ≤ left := UInt32.le_iff_toNat_le.mpr hleaf
      have hbody : heap_pop__loop0_body heap new_size idx = .ok (1, none, heap, idx) := by
        unfold heap_pop__loop0_body; dsimp only
        rw [u32_mul_ok hmul, ebind_ok, u32_add_ok hadd1, ebind_ok]
        simp [show idx * 2 + 1 = left from rfl, hge, pure, Except.pure]
      have hres : heap_pop__loop0 heap new_size idx = .ok (none, heap, idx) := by
        rw [heap_pop__loop0]
        simp only [hhi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          heap_pop__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
        rfl
      refine ⟨heap, idx, hres, rfl, ⟨hsz_le, ?_⟩, fun _ => rfl⟩
      intro c hc hcpos hp hcb
      have hne : (c - 1) / 2 ≠ idx.toNat := by omega
      exact hord_ex c hc hcpos hne hp hcb
    · have hleft_lt : left.toNat < new_size.toNat := by omega
      have hleft_nge : ¬ (new_size ≤ left) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
      have hleft_b : left.toNat < heap.size := by omega
      have hidx_b : idx.toNat < heap.size := by omega
      have hadd2 : left.toNat + (1 : UInt32).toNat < 4294967296 := by omega
      let right : UInt32 := left + 1
      have hright_to : right.toNat = left.toNat + 1 := by unfold right; rw [u32_add_toNat hadd2, h1]
      let has_right := right.toNat < new_size.toNat
      let pick_right : Bool :=
        if hr : right.toNat < new_size.toNat then
          decide ((heap[right.toNat]'(by omega)).f_cost < heap[left.toNat].f_cost)
        else false
      let smallest : UInt32 := if pick_right then right else left
      have hsm_lt : smallest.toNat < new_size.toNat := by
        unfold smallest
        by_cases hpr : pick_right = true
        · simp only [hpr, ↓reduceIte]
          by_cases hr : right.toNat < new_size.toNat
          · exact hr
          · simp [pick_right, hr] at hpr
        · simp only [hpr]; exact hleft_lt
      have hsm_gt : idx.toNat < smallest.toNat := by
        unfold smallest; cases pick_right <;> simp <;> omega
      have hsm_b : smallest.toNat < heap.size := by omega
      have hsm_le_left : (heap[smallest.toNat]'hsm_b).f_cost.toInt ≤ (heap[left.toNat]'hleft_b).f_cost.toInt := by
        by_cases hpr : pick_right = true
        · have hsm_eq : smallest.toNat = right.toNat := by unfold smallest; simp [hpr]
          rw [getElem_congr heap hsm_eq hsm_b (by omega)]
          by_cases hr : right.toNat < new_size.toNat
          · simp only [pick_right, hr, ↓reduceDIte, decide_eq_true_eq] at hpr
            exact Int.le_of_lt (Int32.lt_iff_toInt_lt.mp hpr)
          · simp [pick_right, hr] at hpr
        · have hsm_eq : smallest.toNat = left.toNat := by unfold smallest; simp [hpr]
          rw [getElem_congr heap hsm_eq hsm_b hleft_b]; exact Int.le_refl _
      have hsm_le_right : ∀ (hr : right.toNat < new_size.toNat),
          (heap[smallest.toNat]'hsm_b).f_cost.toInt ≤ (heap[right.toNat]'(by omega)).f_cost.toInt := by
        intro hr
        by_cases hpr : pick_right = true
        · have hsm_eq : smallest.toNat = right.toNat := by unfold smallest; simp [hpr]
          rw [getElem_congr heap hsm_eq hsm_b (by omega)]; exact Int.le_refl _
        · have hsm_eq : smallest.toNat = left.toNat := by unfold smallest; simp [hpr]
          rw [getElem_congr heap hsm_eq hsm_b hleft_b]
          simp only [pick_right, hr, ↓reduceDIte, decide_eq_true_eq] at hpr
          have : ¬ ((heap[right.toNat]'(by omega)).f_cost.toInt < heap[left.toNat].f_cost.toInt) :=
            fun hc => hpr (Int32.lt_iff_toInt_lt.mpr hc)
          omega
      have ht9_eq : (if decide (right < new_size) then
          (do let x7 ← (do let x5 ← raven_aget heap (right.toNat : Int); pure x5.f_cost)
              let x8 ← (do let x6 ← raven_aget heap (left.toNat : Int); pure x6.f_cost)
              pure (decide (x7 < x8)))
        else pure false) = .ok pick_right := by
        by_cases hr : right.toNat < new_size.toNat
        · have hru : right < new_size := UInt32.lt_iff_toNat_lt.mpr hr
          simp only [hru, decide_true, ↓reduceIte]
          rw [aget_ok_val heap right.toNat (by omega), ebind_ok, pbind_ok,
            aget_ok_val heap left.toNat hleft_b, ebind_ok, pbind_ok]
          simp only [pick_right, hr, ↓reduceDIte, pure, Except.pure]
        · have hru : ¬ (right < new_size) := fun h => hr (UInt32.lt_iff_toNat_lt.mp h)
          simp only [hru, decide_false, Bool.false_eq_true, ↓reduceIte, pick_right, hr, ↓reduceDIte, pure, Except.pure]
      by_cases hdone : heap[idx.toNat].f_cost ≤ heap[smallest.toNat].f_cost
      · have hdone_int : heap[idx.toNat].f_cost.toInt ≤ heap[smallest.toNat].f_cost.toInt :=
          Int32.le_iff_toInt_le.mp hdone
        have hbody : heap_pop__loop0_body heap new_size idx = .ok (1, none, heap, idx) := by
          unfold heap_pop__loop0_body; dsimp only
          rw [u32_mul_ok hmul, ebind_ok, u32_add_ok hadd1, ebind_ok]
          simp only [show idx * 2 + 1 = left from rfl, hleft_nge, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [u32_add_ok hadd2, ebind_ok]
          simp only [show left + 1 = right from rfl]
          rw [ht9_eq, ebind_ok]
          by_cases hpr : pick_right = true
          · have hsm_eq : smallest = right := by unfold smallest; simp [hpr]
            simp only [hpr, ↓reduceIte, ← hsm_eq]
            rw [aget_ok_val heap idx.toNat hidx_b, ebind_ok, pbind_ok, aget_ok_val heap smallest.toNat hsm_b, ebind_ok, pbind_ok, pbind_ok]
            simp only [hdone, decide_true, ↓reduceIte, pure, Except.pure]
          · have hsm_eq : smallest = left := by unfold smallest; simp [hpr]
            simp only [hpr, Bool.false_eq_true, ↓reduceIte, ← hsm_eq]
            rw [aget_ok_val heap idx.toNat hidx_b, ebind_ok, pbind_ok, aget_ok_val heap smallest.toNat hsm_b, ebind_ok, pbind_ok, pbind_ok]
            simp only [hdone, decide_true, ↓reduceIte, pure, Except.pure]
        have hres : heap_pop__loop0 heap new_size idx = .ok (none, heap, idx) := by
          rw [heap_pop__loop0]
          simp only [hhi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            heap_pop__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        refine ⟨heap, idx, hres, rfl, ⟨hsz_le, ?_⟩, fun _ => rfl⟩
        intro c hc hcpos hp hcb
        by_cases hci : (c - 1) / 2 = idx.toNat
        · have hpeq := getElem_congr heap hci hp hidx_b
          rw [hpeq]
          have hcl : c = left.toNat ∨ c = right.toNat := by omega
          rcases hcl with rfl | rfl
          · exact Int.le_trans hdone_int hsm_le_left
          · exact Int.le_trans hdone_int (hsm_le_right hc)
        · exact hord_ex c hc hcpos hci hp hcb
      · have hgt_int : heap[smallest.toNat].f_cost.toInt < heap[idx.toNat].f_cost.toInt := by
          have : ¬ (heap[idx.toNat].f_cost.toInt ≤ heap[smallest.toNat].f_cost.toInt) :=
            fun hc => hdone (Int32.le_iff_toInt_le.mpr hc)
          omega
        let h1 := heap.set idx.toNat heap[smallest.toNat] hidx_b
        have hsm_b1 : smallest.toNat < h1.size := by simp [h1]; exact hsm_b
        let h2 := h1.set smallest.toNat heap[idx.toNat] hsm_b1
        have h2_sz : h2.size = heap.size := by simp [h2, h1]
        have hbody : heap_pop__loop0_body heap new_size idx = .ok (0, none, h2, smallest) := by
          unfold heap_pop__loop0_body; dsimp only
          rw [u32_mul_ok hmul, ebind_ok, u32_add_ok hadd1, ebind_ok]
          simp only [show idx * 2 + 1 = left from rfl, hleft_nge, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [u32_add_ok hadd2, ebind_ok]
          simp only [show left + 1 = right from rfl]
          rw [ht9_eq, ebind_ok]
          by_cases hpr : pick_right = true
          · have hsm_eq : smallest = right := by unfold smallest; simp [hpr]
            simp only [hpr, ↓reduceIte, ← hsm_eq]
            rw [aget_ok_val heap idx.toNat hidx_b, ebind_ok, pbind_ok, aget_ok_val heap smallest.toNat hsm_b, ebind_ok, pbind_ok, pbind_ok]
            simp only [hdone, decide_false, Bool.false_eq_true, ↓reduceIte]
            rw [ebind_ok, ebind_ok, ebind_ok, aset_ok_val heap idx.toNat heap[smallest.toNat] hidx_b, ebind_ok]
            change (do
              let _ ← raven_aget h1 (smallest.toNat : Int)
              let heap ← raven_aset h1 (smallest.toNat : Int) heap[idx.toNat]
              pure (0, none, heap, smallest)) = .ok (0, none, h2, smallest)
            rw [aget_ok_val h1 smallest.toNat hsm_b1, ebind_ok, aset_ok_val h1 smallest.toNat heap[idx.toNat] hsm_b1, ebind_ok]
            rfl
          · have hsm_eq : smallest = left := by unfold smallest; simp [hpr]
            simp only [hpr, Bool.false_eq_true, ↓reduceIte, ← hsm_eq]
            rw [aget_ok_val heap idx.toNat hidx_b, ebind_ok, pbind_ok, aget_ok_val heap smallest.toNat hsm_b, ebind_ok, pbind_ok, pbind_ok]
            simp only [hdone, decide_false, Bool.false_eq_true, ↓reduceIte]
            rw [ebind_ok, ebind_ok, ebind_ok, aset_ok_val heap idx.toNat heap[smallest.toNat] hidx_b, ebind_ok]
            change (do
              let _ ← raven_aget h1 (smallest.toNat : Int)
              let heap ← raven_aset h1 (smallest.toNat : Int) heap[idx.toNat]
              pure (0, none, heap, smallest)) = .ok (0, none, h2, smallest)
            rw [aget_ok_val h1 smallest.toNat hsm_b1, ebind_ok, aset_ok_val h1 smallest.toNat heap[idx.toNat] hsm_b1, ebind_ok]
            rfl
        have hstrict : ((new_size.toNat : Int) - (smallest.toNat : Int) < (new_size.toNat : Int) - (idx.toNat : Int)) := by omega
        have hdec : heap_pop__loop0_m h2 new_size smallest < heap_pop__loop0_m heap new_size idx := by
          unfold heap_pop__loop0_m heap_pop__loop0_measure; simp only [pure, Except.pure]; omega
        have hstep : heap_pop__loop0 heap new_size idx = heap_pop__loop0 h2 new_size smallest := by
          rw [heap_pop__loop0]
          simp only [hhi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            heap_pop__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
            hstrict, hdec, ↓reduceDIte]
          rfl
        have h2_get : ∀ (k : Nat) (hk : k < h2.size),
            h2[k]'hk = if k = smallest.toNat then heap[idx.toNat] else if k = idx.toNat then heap[smallest.toNat] else heap[k]'(by omega) := by
          intro k hk
          dsimp only [h2]
          rw [array_set_get]
          by_cases hks : k = smallest.toNat
          · simp [hks]
          · simp only [hks, ↓reduceIte]
            dsimp only [h1]
            rw [array_set_get]
        have hsm_par : (smallest.toNat - 1) / 2 = idx.toNat := by
          unfold smallest; cases pick_right <;> simp <;> omega
        have hidx_ne_sm : idx.toNat ≠ smallest.toNat := by omega
        have hinv' : SiftDownInv h2 new_size.toNat smallest.toNat := by
          refine ⟨by omega, hsm_lt, ?_, ?_⟩
          · intro c hc hcpos hcs hp hcb
            rw [h2_get ((c - 1) / 2) hp, h2_get c hcb]
            by_cases hc_is_sm : c = smallest.toNat
            · subst hc_is_sm
              simp only [hsm_par, hidx_ne_sm, ↓reduceIte]
              exact Int.le_of_lt hgt_int
            · by_cases hc_is_idx : c = idx.toNat
              · subst hc_is_idx
                have hne1 : (idx.toNat - 1) / 2 ≠ smallest.toNat := by omega
                have hne2 : (idx.toNat - 1) / 2 ≠ idx.toNat := by omega
                simp only [hne1, hne2, hidx_ne_sm, ↓reduceIte]
                exact hgrand hcpos smallest.toNat hsm_lt (by omega) hsm_par (by omega) hsm_b
              · by_cases hp_is_idx : (c - 1) / 2 = idx.toNat
                · simp only [hp_is_idx, hc_is_sm, hc_is_idx, hidx_ne_sm, ↓reduceIte]
                  have hcl : c = left.toNat ∨ c = right.toNat := by omega
                  rcases hcl with rfl | rfl
                  · exact hsm_le_left
                  · exact hsm_le_right hc
                · simp only [hcs, hp_is_idx, hc_is_sm, hc_is_idx, ↓reduceIte]
                  exact hord_ex c hc hcpos hp_is_idx (by omega) (by omega)
          · intro _ c hc hcpos hcp hp hcb
            rw [h2_get ((smallest.toNat - 1) / 2) hp, h2_get c hcb]
            have hc_ne_s : c ≠ smallest.toNat := by omega
            have hc_ne_i : c ≠ idx.toNat := by omega
            simp only [hsm_par, hidx_ne_sm, hc_ne_s, hc_ne_i, ↓reduceIte]
            have hold := hord_ex c hc hcpos (by omega) (by omega) (by omega)
            have hpeq := getElem_congr heap hcp (by omega) hsm_b
            rw [hpeq] at hold; exact hold
        obtain ⟨heap', idx', hok, hsz', hord', hcnt'⟩ := ih (new_size.toNat - smallest.toNat) (by omega) h2 smallest rfl hinv'
        refine ⟨heap', idx', by rw [hstep, hok], by rw [hsz', h2_sz], hord', ?_⟩
        intro v
        rw [hcnt' v]
        exact countIn_swap heap new_size.toNat idx.toNat smallest.toNat hidx_lt hsm_lt hsz_le hidx_b hsm_b hsm_b1 v

theorem heap_pop_min (heap : Array Heap_Entry) (size : UInt32)
    (hcap : heap.size ≤ MAX_HEAP.toNat)
    (hord : HeapOrd heap size.toNat) :
    ∃ (res : Heap_Pop_Result) (heap' : Array Heap_Entry),
      heap_pop heap size = .ok (res, heap') ∧
      heap'.size = heap.size ∧
      (size.toNat > 0 ∧ size.toNat ≤ heap.size →
        res.ok = true ∧ res.size.toNat = size.toNat - 1 ∧
        HeapOrd heap' (size.toNat - 1) ∧
        (∀ (i : Nat) (hi : i < size.toNat), res.entry.f_cost.toInt ≤ (heap[i]'(by have := hord.1; omega)).f_cost.toInt) ∧
        (∀ v, countIn heap size.toNat v = countIn heap' (size.toNat - 1) v + (if res.entry = v then 1 else 0))) ∧
      (size.toNat = 0 ∨ size.toNat > heap.size →
        res.ok = false ∧ res.size = size ∧ heap' = heap) := by
  have hmaxh : MAX_HEAP.toNat = 65536 := rfl
  have hlen_ok := u32_len_ok (n := heap.size) (by omega)
  have hcap_to : (UInt32.ofNat heap.size).toNat = heap.size := u32_ofNat_toNat (by omega)
  by_cases hvalid : size.toNat > 0 ∧ size.toNat ≤ heap.size
  · obtain ⟨hpos, hle⟩ := hvalid
    have hs_nz : ¬ (size = 0) := fun h => by have := congrArg UInt32.toNat h; have : (0 : UInt32).toNat = 0 := rfl; omega
    have hs_ngt : ¬ (UInt32.ofNat heap.size < size) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    have h1_le : (1 : UInt32).toNat ≤ size.toNat := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hns_to : (size - 1).toNat = size.toNat - 1 := by rw [u32_sub_toNat h1_le]; rfl
    have h0b : 0 < heap.size := by omega
    have h0n : (0 : UInt32).toNat = 0 := rfl
    let top := heap[0]
    by_cases h1sz : size.toNat = 1
    · have hns0 : size - 1 = 0 := u32_eq (by rw [hns_to, h1sz]; rfl)
      refine ⟨{ entry := top, size := 0, ok := true }, heap, ?_, rfl, ?_, fun h => by omega⟩
      · unfold heap_pop; dsimp only
        rw [hlen_ok, ebind_ok]
        simp only [hs_nz, hs_ngt, decide_false, Bool.or_self, Bool.false_eq_true, ↓reduceIte]
        rw [h0n, aget_ok_val heap 0 h0b, ebind_ok, u32_sub_ok h1_le, ebind_ok]
        simp only [hns0, decide_true, ↓reduceIte, pure, Except.pure, top]
      · intro _
        refine ⟨rfl, by simp [h1sz], ⟨by omega, fun c hc hcpos _ _ => by omega⟩, ?_, ?_⟩
        · intro i hi; exact heap_root_le heap size.toNat hord i hi
        · intro v; rw [h1sz]; simp [countIn, h0b, top]
    · have hns_pos : (size - 1).toNat > 0 := by omega
      have hns_nz : ¬ (size - 1 = 0) := fun h => by have := congrArg UInt32.toNat h; have : (0 : UInt32).toNat = 0 := rfl; omega
      have hns_b : (size - 1).toNat < heap.size := by omega
      let h1 := heap.set 0 heap[(size - 1).toNat] h0b
      have h1_sz : h1.size = heap.size := Array.size_set h0b
      have hinv : SiftDownInv h1 (size - 1).toNat 0 := by
        refine ⟨by omega, hns_pos, ?_, fun h => by omega⟩
        intro c hc hcpos hne0 hp hcb
        have hp_pos : (c - 1) / 2 ≠ 0 := hne0
        have hc_ne0 : c ≠ 0 := by omega
        dsimp only [h1]
        rw [array_set_get, array_set_get]
        simp only [hp_pos, hc_ne0, ↓reduceIte]
        exact hord.2 c (by omega) hcpos (by omega) (by omega)
      obtain ⟨heap', idx', hloop, hsz', hord', hcnt'⟩ :=
        heap_pop_loop_spec (size - 1) (by omega) (size - 1).toNat h1 0 (by simp) hinv
      refine ⟨{ entry := top, size := size - 1, ok := true }, heap', ?_, by rw [hsz', h1_sz], ?_, fun h => by omega⟩
      · unfold heap_pop; dsimp only
        rw [hlen_ok, ebind_ok]
        simp only [hs_nz, hs_ngt, decide_false, Bool.or_self, Bool.false_eq_true, ↓reduceIte]
        rw [h0n, aget_ok_val heap 0 h0b, ebind_ok, u32_sub_ok h1_le, ebind_ok]
        simp only [hns_nz, decide_false, Bool.false_eq_true, ↓reduceIte]
        rw [ebind_ok, aget_ok_val heap (size - 1).toNat hns_b, ebind_ok,
          aset_ok_val heap 0 heap[(size - 1).toNat] h0b, ebind_ok]
        change (do
          let t20 ← heap_pop__loop0 h1 (size - 1) (0 : UInt32)
          pure (({ entry := top, size := size - 1, ok := true } : Heap_Pop_Result), t20.2.1)) =
          .ok (({ entry := top, size := size - 1, ok := true } : Heap_Pop_Result), heap')
        rw [hloop, ebind_ok]; rfl
      · intro _
        refine ⟨rfl, hns_to, by rw [← hns_to]; exact hord', ?_, ?_⟩
        · intro i hi; exact heap_root_le heap size.toNat hord i hi
        · intro v
          have hcnt_eq := hcnt' v
          rw [hns_to] at hcnt_eq
          rw [hcnt_eq]
          have hstep_sz : size.toNat = (size.toNat - 1) + 1 := by omega
          have hcnt_step : countIn heap size.toNat v =
              countIn heap (size.toNat - 1) v + (if heap[size.toNat - 1]'(by omega) = v then 1 else 0) := by
            conv => lhs; rw [hstep_sz]; unfold countIn
            simp [show size.toNat - 1 < heap.size by omega]
          rw [hcnt_step]
          have hset := countIn_set_in heap 0 heap[(size - 1).toNat] h0b (size.toNat - 1) (by omega) (by omega) v
          have hlast_eq : heap[(size - 1).toNat]'hns_b = heap[size.toNat - 1]'(by omega) :=
            getElem_congr heap hns_to hns_b (by omega)
          rw [hlast_eq] at hset
          dsimp only [h1]
          rw [hlast_eq]
          by_cases h1v : heap[0]'h0b = v <;> by_cases h2v : heap[size.toNat - 1]'(by omega) = v <;>
            simp only [h1v, h2v, top, ↓reduceIte] at hset ⊢ <;> omega
  · refine ⟨{ entry := default, size := size, ok := false }, heap, ?_, rfl, fun h => absurd h hvalid, fun _ => ⟨rfl, rfl, rfl⟩⟩
    unfold heap_pop; dsimp only
    rw [hlen_ok, ebind_ok]
    rcases (show size.toNat = 0 ∨ size.toNat > heap.size by omega) with h0 | hgt
    · have hs0 : size = 0 := u32_eq h0
      simp only [hs0, decide_true, Bool.true_or, ↓reduceIte, pure, Except.pure]; rfl
    · have hs_gt : UInt32.ofNat heap.size < size := UInt32.lt_iff_toNat_lt.mpr (by omega)
      simp only [hs_gt, decide_true, Bool.or_true, ↓reduceIte, pure, Except.pure]; rfl

theorem heap_pop_ok (heap : Array Heap_Entry) (size : UInt32)
    (hcap : heap.size ≤ MAX_HEAP.toNat) :
    heap_pop_no_fault heap size := by
  have hmaxh : MAX_HEAP.toNat = 65536 := rfl
  have hlen_ok := u32_len_ok (n := heap.size) (by omega)
  have hcap_to : (UInt32.ofNat heap.size).toNat = heap.size := u32_ofNat_toNat (by omega)
  by_cases hvalid : size.toNat > 0 ∧ size.toNat ≤ heap.size
  · obtain ⟨hpos, hle⟩ := hvalid
    have hs_nz : ¬ (size = 0) := fun h => by have := congrArg UInt32.toNat h; have : (0 : UInt32).toNat = 0 := rfl; omega
    have hs_ngt : ¬ (UInt32.ofNat heap.size < size) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    have h1_le : (1 : UInt32).toNat ≤ size.toNat := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have hns_to : (size - 1).toNat = size.toNat - 1 := by rw [u32_sub_toNat h1_le]; rfl
    have h0b : 0 < heap.size := by omega
    have h0n : (0 : UInt32).toNat = 0 := rfl
    by_cases h1sz : size.toNat = 1
    · have hns0 : size - 1 = 0 := u32_eq (by rw [hns_to, h1sz]; rfl)
      unfold heap_pop_no_fault heap_pop; dsimp only
      rw [hlen_ok, ebind_ok]
      simp only [hs_nz, hs_ngt, decide_false, Bool.or_self, Bool.false_eq_true, ↓reduceIte]
      rw [h0n, aget_ok_val heap 0 h0b, ebind_ok, u32_sub_ok h1_le, ebind_ok]
      simp only [hns0, decide_true, ↓reduceIte, pure, Except.pure]
      rfl
    · have hns_nz : ¬ (size - 1 = 0) := fun h => by have := congrArg UInt32.toNat h; have : (0 : UInt32).toNat = 0 := rfl; omega
      have hns_b : (size - 1).toNat < heap.size := by omega
      have hloop_ok : ∀ (rem : Nat) (h : Array Heap_Entry) (idx : UInt32),
          (size - 1).toNat - idx.toNat = rem → idx.toNat < (size - 1).toNat →
          (size - 1).toNat ≤ h.size → h.size ≤ MAX_HEAP.toNat →
          ∃ h' idx', heap_pop__loop0 h (size - 1) idx = .ok (none, h', idx') := by
        intro rem
        induction rem using Nat.strongRecOn with
        | ind m ih =>
          intro h idx hm hidx hle_h hcap_h
          have hhi : idx < size - 1 := UInt32.lt_iff_toNat_lt.mpr hidx
          have h2 : (2 : UInt32).toNat = 2 := rfl
          have h1 : (1 : UInt32).toNat = 1 := rfl
          have hmul : idx.toNat * (2 : UInt32).toNat < 4294967296 := by rw [h2]; omega
          have hmto : (idx * 2).toNat = idx.toNat * 2 := by rw [u32_mul_toNat hmul, h2]
          have hadd1 : (idx * 2).toNat + (1 : UInt32).toNat < 4294967296 := by rw [hmto, h1]; omega
          let left : UInt32 := idx * 2 + 1
          have hleft_to : left.toNat = idx.toNat * 2 + 1 := by unfold left; rw [u32_add_toNat hadd1, hmto, h1]
          have hnonneg : ¬ (((size - 1).toNat : Int) - (idx.toNat : Int) < 0) := by omega
          by_cases hleaf : (size - 1).toNat ≤ left.toNat
          · have hge : size - 1 ≤ left := UInt32.le_iff_toNat_le.mpr hleaf
            have hbody : heap_pop__loop0_body h (size - 1) idx = .ok (1, none, h, idx) := by
              unfold heap_pop__loop0_body; dsimp only
              rw [u32_mul_ok hmul, ebind_ok, u32_add_ok hadd1, ebind_ok]
              simp [show idx * 2 + 1 = left from rfl, hge, pure, Except.pure]
            refine ⟨h, idx, ?_⟩
            rw [heap_pop__loop0]
            simp only [hhi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              heap_pop__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
            rfl
          · have hleft_lt : left.toNat < (size - 1).toNat := by omega
            have hleft_nge : ¬ (size - 1 ≤ left) := fun hc => by have := UInt32.le_iff_toNat_le.mp hc; omega
            have hleft_b : left.toNat < h.size := by omega
            have hidx_b : idx.toNat < h.size := by omega
            have hadd2 : left.toNat + (1 : UInt32).toNat < 4294967296 := by omega
            let right : UInt32 := left + 1
            have hright_to : right.toNat = left.toNat + 1 := by unfold right; rw [u32_add_toNat hadd2, h1]
            let pick_right : Bool :=
              if hr : right.toNat < (size - 1).toNat then
                decide ((h[right.toNat]'(by omega)).f_cost < h[left.toNat].f_cost)
              else false
            let smallest : UInt32 := if pick_right then right else left
            have hsm_lt : smallest.toNat < (size - 1).toNat := by
              unfold smallest
              by_cases hpr : pick_right = true
              · simp only [hpr, ↓reduceIte]
                by_cases hr : right.toNat < (size - 1).toNat
                · exact hr
                · simp [pick_right, hr] at hpr
              · simp only [hpr]; exact hleft_lt
            have hsm_b : smallest.toNat < h.size := by omega
            have hsm_gt : idx.toNat < smallest.toNat := by unfold smallest; cases pick_right <;> simp <;> omega
            have ht9 : (if decide (right < size - 1) then
                (do let x7 ← (do let x5 ← raven_aget h (right.toNat : Int); pure x5.f_cost)
                    let x8 ← (do let x6 ← raven_aget h (left.toNat : Int); pure x6.f_cost)
                    pure (decide (x7 < x8)))
              else pure false) = .ok pick_right := by
              by_cases hr : right.toNat < (size - 1).toNat
              · have hru : right < size - 1 := UInt32.lt_iff_toNat_lt.mpr hr
                simp only [hru, decide_true, ↓reduceIte]
                rw [aget_ok_val h right.toNat (by omega), ebind_ok, pbind_ok,
                  aget_ok_val h left.toNat hleft_b, ebind_ok, pbind_ok]
                simp only [pick_right, hr, ↓reduceDIte, pure, Except.pure]
              · have hru : ¬ (right < size - 1) := fun hc => hr (UInt32.lt_iff_toNat_lt.mp hc)
                simp only [hru, decide_false, Bool.false_eq_true, ↓reduceIte, pick_right, hr, ↓reduceDIte, pure, Except.pure]
            by_cases hdone : h[idx.toNat].f_cost ≤ h[smallest.toNat].f_cost
            · have hbody : heap_pop__loop0_body h (size - 1) idx = .ok (1, none, h, idx) := by
                unfold heap_pop__loop0_body; dsimp only
                rw [u32_mul_ok hmul, ebind_ok, u32_add_ok hadd1, ebind_ok]
                simp only [show idx * 2 + 1 = left from rfl, hleft_nge, decide_false, Bool.false_eq_true, ↓reduceIte]
                rw [u32_add_ok hadd2, ebind_ok]
                simp only [show left + 1 = right from rfl]
                rw [ht9, ebind_ok]
                by_cases hpr : pick_right = true
                · have hsm_eq : smallest = right := by unfold smallest; simp [hpr]
                  simp only [hpr, ↓reduceIte, ← hsm_eq]
                  rw [aget_ok_val h idx.toNat hidx_b, ebind_ok, pbind_ok, aget_ok_val h smallest.toNat hsm_b, ebind_ok, pbind_ok, pbind_ok]
                  simp only [hdone, decide_true, ↓reduceIte, pure, Except.pure]
                · have hsm_eq : smallest = left := by unfold smallest; simp [hpr]
                  simp only [hpr, Bool.false_eq_true, ↓reduceIte, ← hsm_eq]
                  rw [aget_ok_val h idx.toNat hidx_b, ebind_ok, pbind_ok, aget_ok_val h smallest.toNat hsm_b, ebind_ok, pbind_ok, pbind_ok]
                  simp only [hdone, decide_true, ↓reduceIte, pure, Except.pure]
              refine ⟨h, idx, ?_⟩
              rw [heap_pop__loop0]
              simp only [hhi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
                heap_pop__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
              rfl
            · let h1 := h.set idx.toNat h[smallest.toNat] hidx_b
              have hsm_b1 : smallest.toNat < h1.size := by simp [h1]; exact hsm_b
              let h2 := h1.set smallest.toNat h[idx.toNat] hsm_b1
              have hbody : heap_pop__loop0_body h (size - 1) idx = .ok (0, none, h2, smallest) := by
                unfold heap_pop__loop0_body; dsimp only
                rw [u32_mul_ok hmul, ebind_ok, u32_add_ok hadd1, ebind_ok]
                simp only [show idx * 2 + 1 = left from rfl, hleft_nge, decide_false, Bool.false_eq_true, ↓reduceIte]
                rw [u32_add_ok hadd2, ebind_ok]
                simp only [show left + 1 = right from rfl]
                rw [ht9, ebind_ok]
                by_cases hpr : pick_right = true
                · have hsm_eq : smallest = right := by unfold smallest; simp [hpr]
                  simp only [hpr, ↓reduceIte, ← hsm_eq]
                  rw [aget_ok_val h idx.toNat hidx_b, ebind_ok, pbind_ok, aget_ok_val h smallest.toNat hsm_b, ebind_ok, pbind_ok, pbind_ok]
                  simp only [hdone, decide_false, Bool.false_eq_true, ↓reduceIte]
                  rw [ebind_ok, ebind_ok, ebind_ok, aset_ok_val h idx.toNat h[smallest.toNat] hidx_b, ebind_ok]
                  change (do
                    let _ ← raven_aget h1 (smallest.toNat : Int)
                    let heap ← raven_aset h1 (smallest.toNat : Int) h[idx.toNat]
                    pure (0, none, heap, smallest)) = .ok (0, none, h2, smallest)
                  rw [aget_ok_val h1 smallest.toNat hsm_b1, ebind_ok, aset_ok_val h1 smallest.toNat h[idx.toNat] hsm_b1, ebind_ok]
                  rfl
                · have hsm_eq : smallest = left := by unfold smallest; simp [hpr]
                  simp only [hpr, Bool.false_eq_true, ↓reduceIte, ← hsm_eq]
                  rw [aget_ok_val h idx.toNat hidx_b, ebind_ok, pbind_ok, aget_ok_val h smallest.toNat hsm_b, ebind_ok, pbind_ok, pbind_ok]
                  simp only [hdone, decide_false, Bool.false_eq_true, ↓reduceIte]
                  rw [ebind_ok, ebind_ok, ebind_ok, aset_ok_val h idx.toNat h[smallest.toNat] hidx_b, ebind_ok]
                  change (do
                    let _ ← raven_aget h1 (smallest.toNat : Int)
                    let heap ← raven_aset h1 (smallest.toNat : Int) h[idx.toNat]
                    pure (0, none, heap, smallest)) = .ok (0, none, h2, smallest)
                  rw [aget_ok_val h1 smallest.toNat hsm_b1, ebind_ok, aset_ok_val h1 smallest.toNat h[idx.toNat] hsm_b1, ebind_ok]
                  rfl
              have hstrict : (((size - 1).toNat : Int) - (smallest.toNat : Int) < ((size - 1).toNat : Int) - (idx.toNat : Int)) := by omega
              have hdec : heap_pop__loop0_m h2 (size - 1) smallest < heap_pop__loop0_m h (size - 1) idx := by
                unfold heap_pop__loop0_m heap_pop__loop0_measure; simp only [pure, Except.pure]; omega
              have hstep : heap_pop__loop0 h (size - 1) idx = heap_pop__loop0 h2 (size - 1) smallest := by
                rw [heap_pop__loop0]
                simp only [hhi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
                  heap_pop__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
                  hstrict, hdec, ↓reduceDIte]
                rfl
              obtain ⟨h', idx', hok⟩ := ih ((size - 1).toNat - smallest.toNat) (by omega) h2 smallest rfl hsm_lt
                (by simp [h2, h1]; exact hle_h) (by simp [h2, h1]; exact hcap_h)
              exact ⟨h', idx', by rw [hstep, hok]⟩
      obtain ⟨h', idx', hloop⟩ := hloop_ok (size - 1).toNat (heap.set 0 heap[(size - 1).toNat] h0b) 0
        (by simp) (by omega) (by simp; omega) (by simp; exact hcap)
      unfold heap_pop_no_fault heap_pop; dsimp only
      rw [hlen_ok, ebind_ok]
      simp only [hs_nz, hs_ngt, decide_false, Bool.or_self, Bool.false_eq_true, ↓reduceIte]
      rw [h0n, aget_ok_val heap 0 h0b, ebind_ok, u32_sub_ok h1_le, ebind_ok]
      simp only [hns_nz, decide_false, Bool.false_eq_true, ↓reduceIte]
      rw [ebind_ok, aget_ok_val heap (size - 1).toNat hns_b, ebind_ok,
        aset_ok_val heap 0 heap[(size - 1).toNat] h0b, ebind_ok, hloop, ebind_ok]
      rfl
  · unfold heap_pop_no_fault heap_pop; dsimp only
    rw [hlen_ok, ebind_ok]
    rcases (show size.toNat = 0 ∨ size.toNat > heap.size by omega) with h0 | hgt
    · have hs0 : size = 0 := u32_eq h0
      simp only [hs0, decide_true, Bool.true_or, ↓reduceIte, pure, Except.pure]; rfl
    · have hs_gt : UInt32.ofNat heap.size < size := UInt32.lt_iff_toNat_lt.mpr (by omega)
      simp only [hs_gt, decide_true, Bool.or_true, ↓reduceIte, pure, Except.pure]; rfl

theorem heap_pop_ok_witness :
    ∃ (heap : Array Heap_Entry) (_ : UInt32),
      ∃ (_ : heap.size ≤ MAX_HEAP.toNat),
        True :=
  ⟨#[], 0, by decide, trivial⟩

-- ============================================================================
-- 8. forward (Viterbi DP produces a feasible dual certificate & optimal bound)
-- ============================================================================

private theorem forward_loop2_done (nodes : Array Node) (conns : Array Int16) (pos_count : UInt32)
    (fwd_cost : Array Int32) (rn : Node) (best_c : Int32) (best_p l_end l : UInt32) (h : ¬ (l < l_end)) :
    forward__loop2 nodes conns pos_count fwd_cost rn best_c best_p l_end l = .ok (none, best_c, best_p, l) := by
  rw [forward__loop2]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem forward_loop2_spec (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (rn : Node) (l_end : UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size)
    (hrn_lid : rn.lid.toNat < pos_count.toNat)
    (hrn_wc : rn.wcost.toNat ≤ MAX_WORD_COST.toNat)
    (hlend : l_end.toNat ≤ nodes.size) :
    ∀ (rem : Nat) (best_c : Int32) (best_p l : UInt32),
      l_end.toNat - l.toNat = rem → l.toNat ≤ l_end.toNat →
      (0 : Int) ≤ best_c.toInt → best_c.toInt ≤ INF_COST.toInt →
      ∃ (bc' : Int32) (bp' l' : UInt32),
        forward__loop2 nodes conns pos_count fwd_cost rn best_c best_p l_end l = .ok (none, bc', bp', l') ∧
        (0 : Int) ≤ bc'.toInt ∧ bc'.toInt ≤ best_c.toInt ∧
        ∀ (t : Nat), l.toNat ≤ t → t < l_end.toNat → (ht : t < nodes.size) → (htc : t < fwd_cost.size) →
          fwd_cost[t].toInt < INF_COST.toInt →
          bc'.toInt ≤ fwd_cost[t].toInt + specConn conns pos_count.toNat nodes[t].rid rn.lid + (rn.wcost.toNat : Int) := by
  intro rem
  induction rem with
  | zero =>
    intro best_c best_p l hrem hle hblo hbhi
    have hge : ¬ (l < l_end) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨best_c, best_p, l, forward_loop2_done nodes conns pos_count fwd_cost rn best_c best_p l_end l hge,
      hblo, Int.le_refl _, fun t ht1 ht2 _ _ _ => by omega⟩
  | succ rem ih =>
    intro best_c best_p l hrem hle hblo hbhi
    have hlt : l.toNat < l_end.toNat := by omega
    have hl : l < l_end := UInt32.lt_iff_toNat_lt.mpr hlt
    have hlb : l.toNat < nodes.size := by omega
    have hlcb : l.toNat < fwd_cost.size := by rw [hfc.1]; exact hlb
    have ⟨hnsz, _, hpc, _, _, hcsz, _, _, hcbounds, _, _, _, hnd_props⟩ := hb
    have hmax_n : MAX_NODES.toNat = 4096 := rfl
    have hmax_w : MAX_WORD_COST.toNat = 32767 := rfl
    have h_ladd : l.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_l1 : (l + 1).toNat = l.toNat + 1 := by rw [u32_add_toNat h_ladd]; rfl
    have hnonneg : ¬ ((l_end.toNat : Int) - (l.toNat : Int) < 0) := by omega
    have hstrict : ((l_end.toNat : Int) - ((l + 1).toNat : Int) < (l_end.toNat : Int) - (l.toNat : Int)) := by
      rw [h_l1]; omega
    let lc := fwd_cost[l.toNat]
    have hlc_b : (0 : Int) ≤ lc.toInt ∧ lc.toInt ≤ INF_COST.toInt := hfc.2 l.toNat hlcb
    have hinf_eq : (1000000000 : Int32) = INF_COST := rfl
    have hinf : INF_COST.toInt = 1000000000 := by decide
    by_cases hlc_lt : lc < (1000000000 : Int32)
    · have hlc_int : lc.toInt < INF_COST.toInt := by rw [← hinf_eq]; exact Int32.lt_iff_toInt_lt.mp hlc_lt
      let ln := nodes[l.toNat]
      have hlnp := hnd_props l.toNat hlb
      obtain ⟨cval, hclook, hcspec⟩ := conn_i32_ok conns pos_count ln.rid rn.lid hcsz hlnp.2.2.2.1 hrn_lid hpc
      have hc_b : (0 : Int) ≤ cval.toInt ∧ cval.toInt ≤ 32767 := by
        have hidx := conn_idx_lt ln.rid rn.lid pos_count hlnp.2.2.2.1 hrn_lid hpc
        have hcb := hcbounds (ln.rid.toNat * pos_count.toNat + rn.lid.toNat) (by omega)
        have : MAX_CONN_COST.toInt = 32767 := by decide
        have hse : specConn conns pos_count.toNat ln.rid rn.lid =
            (conns[ln.rid.toNat * pos_count.toNat + rn.lid.toNat]'(by omega)).toInt := by
          unfold specConn; simp [show ln.rid.toNat * pos_count.toNat + rn.lid.toNat < conns.size by omega]
        rw [hcspec, hse]; omega
      have hwc : rn.wcost.toNat ≤ 32767 := by omega
      have hc32 : (raven_ofint_i32 cval.toInt).toInt = cval.toInt := i32_ofInt_toInt (by omega) (by omega)
      have hw32 : (raven_ofint_i32 (rn.wcost.toNat : Int)).toInt = (rn.wcost.toNat : Int) :=
        i32_ofInt_toInt (by omega) (by omega)
      have ha1 := i32_add_ok (a := lc) (b := raven_ofint_i32 cval.toInt) (by rw [hc32]; omega) (by rw [hc32]; omega)
      let s1 := lc + raven_ofint_i32 cval.toInt
      have hs1_int : s1.toInt = lc.toInt + cval.toInt := by show (lc + raven_ofint_i32 cval.toInt).toInt = _; rw [ha1.2, hc32]
      have ha2 := i32_add_ok (a := s1) (b := raven_ofint_i32 (rn.wcost.toNat : Int))
        (by rw [hs1_int, hw32]; omega) (by rw [hs1_int, hw32]; omega)
      let cand := s1 + raven_ofint_i32 (rn.wcost.toNat : Int)
      have hcand_int : cand.toInt = lc.toInt + cval.toInt + (rn.wcost.toNat : Int) := by
        show (s1 + raven_ofint_i32 (rn.wcost.toNat : Int)).toInt = _; rw [ha2.2, hs1_int, hw32]
      obtain ⟨rr, hrel, hrel_min, _, _⟩ := relax_least best_c best_p cand l
      have hbody : forward__loop2_body nodes conns pos_count fwd_cost rn best_c best_p l_end l =
          .ok (0, none, rr.cost, rr.prev, l + 1) := by
        unfold forward__loop2_body; dsimp only
        rw [aget_ok_val fwd_cost l.toNat hlcb, ebind_ok]
        simp only [show fwd_cost[l.toNat] = lc from rfl, hlc_lt, decide_true, ↓reduceIte]
        rw [aget_ok_val nodes l.toNat hlb, ebind_ok]
        simp only [show nodes[l.toNat] = ln from rfl]
        rw [hclook, ebind_ok, ha1.1, ebind_ok,
          show lc + raven_ofint_i32 cval.toInt = s1 from rfl,
          ha2.1, ebind_ok, show s1 + raven_ofint_i32 (rn.wcost.toNat : Int) = cand from rfl,
          hrel, ebind_ok, u32_add_ok h_ladd, ebind_ok]
        rfl
      have hdec : forward__loop2_m nodes conns pos_count fwd_cost rn rr.cost rr.prev l_end (l + 1) <
                  forward__loop2_m nodes conns pos_count fwd_cost rn best_c best_p l_end l := by
        unfold forward__loop2_m forward__loop2_measure; simp only [pure, Except.pure]; rw [h_l1]; omega
      have hstep : forward__loop2 nodes conns pos_count fwd_cost rn best_c best_p l_end l =
          forward__loop2 nodes conns pos_count fwd_cost rn rr.cost rr.prev l_end (l + 1) := by
        rw [forward__loop2]
        simp only [hl, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          forward__loop2_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      obtain ⟨bc', bp', l', hok, hlo', hle', hall⟩ :=
        ih rr.cost rr.prev (l + 1) (by omega) (by omega) (by omega) (by omega)
      refine ⟨bc', bp', l', by rw [hstep, hok], hlo', by omega, ?_⟩
      intro t ht1 ht2 ht htc hti
      by_cases htl : t = l.toNat
      · subst htl
        change bc'.toInt ≤ lc.toInt + specConn conns pos_count.toNat ln.rid rn.lid + (rn.wcost.toNat : Int)
        rw [← hcspec]; omega
      · exact hall t (by omega) ht2 ht htc hti
    · have hlc_ge : ¬ (lc.toInt < INF_COST.toInt) := fun hc => hlc_lt (Int32.lt_iff_toInt_lt.mpr (by rw [hinf_eq]; exact hc))
      have hbody : forward__loop2_body nodes conns pos_count fwd_cost rn best_c best_p l_end l =
          .ok (0, none, best_c, best_p, l + 1) := by
        unfold forward__loop2_body; dsimp only
        rw [aget_ok_val fwd_cost l.toNat hlcb, ebind_ok]
        simp only [show fwd_cost[l.toNat] = lc from rfl, hlc_lt, decide_false, Bool.false_eq_true, ↓reduceIte,
          u32_add_ok h_ladd, ebind_ok, pure, Except.pure]
      have hdec : forward__loop2_m nodes conns pos_count fwd_cost rn best_c best_p l_end (l + 1) <
                  forward__loop2_m nodes conns pos_count fwd_cost rn best_c best_p l_end l := by
        unfold forward__loop2_m forward__loop2_measure; simp only [pure, Except.pure]; rw [h_l1]; omega
      have hstep : forward__loop2 nodes conns pos_count fwd_cost rn best_c best_p l_end l =
          forward__loop2 nodes conns pos_count fwd_cost rn best_c best_p l_end (l + 1) := by
        rw [forward__loop2]
        simp only [hl, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          forward__loop2_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      obtain ⟨bc', bp', l', hok, hlo', hle', hall⟩ :=
        ih best_c best_p (l + 1) (by omega) (by omega) hblo hbhi
      refine ⟨bc', bp', l', by rw [hstep, hok], hlo', hle', ?_⟩
      intro t ht1 ht2 ht htc hti
      by_cases htl : t = l.toNat
      · subst htl; exact absurd hti hlc_ge
      · exact hall t (by omega) ht2 ht htc hti

private theorem forward_loop1_done (nodes : Array Node) (end_offsets : Array UInt32) (bos_rid : UInt16)
    (conns : Array Int16) (penalties : Array UInt16) (pos_count : UInt32)
    (fwd_cost : Array Int32) (fwd_prev : Array UInt32) (r_end r : UInt32) (h : ¬ (r < r_end)) :
    forward__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r =
      .ok (none, fwd_cost, fwd_prev, r) := by
  rw [forward__loop1]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem end_offsets_mono (end_offsets : Array UInt32)
    (hm : ∀ (p : Nat) (hp : p + 1 < end_offsets.size), end_offsets[p].toNat ≤ end_offsets[p + 1].toNat) :
    ∀ (a b : Nat), a ≤ b → (ha : a < end_offsets.size) → (hb : b < end_offsets.size) →
      end_offsets[a].toNat ≤ end_offsets[b].toNat := by
  intro a b hle
  induction b with
  | zero =>
    intro ha hb
    rw [getElem_congr end_offsets (show a = 0 by omega) ha hb]
    exact Nat.le_refl _
  | succ k ih =>
    intro ha hb
    by_cases hak : a = k + 1
    · subst hak; exact Nat.le_refl _
    · exact Nat.le_trans (ih (by omega) ha (by omega)) (hm k hb)

private theorem forward_loop1_spec (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (pos : Nat) (r_end : UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (_hpos_lo : 1 ≤ pos) (_hpos_hi : pos ≤ reading_len.toNat)
    (hp1 : pos < end_offsets.size) (hp2 : pos + 1 < end_offsets.size)
    (hrend_eq : r_end = end_offsets[pos + 1]) :
    ∀ (rem : Nat) (fwd_cost : Array Int32) (fwd_prev : Array UInt32) (r : UInt32),
      r_end.toNat - r.toNat = rem →
      (end_offsets[pos]'hp1).toNat ≤ r.toNat → r.toNat ≤ r_end.toNat →
      FwdCostBounded fwd_cost nodes.size → fwd_prev.size = nodes.size →
      ∃ (fc' : Array Int32) (fp' : Array UInt32) (r' : UInt32),
        forward__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r =
          .ok (none, fc', fp', r') ∧
        FwdCostBounded fc' nodes.size ∧
        fp'.size = nodes.size ∧
        (∀ (i : Nat) (hi1 : i < fwd_cost.size) (hi2 : i < fc'.size),
          (i < r.toNat ∨ r_end.toNat ≤ i) → fc'[i]'hi2 = fwd_cost[i]'hi1) ∧
        (∀ (t : Nat), r.toNat ≤ t → t < r_end.toNat → (ht : t < nodes.size) → (htc : t < fc'.size) →
          let rn := nodes[t]
          if rn.start = 0 then
            (fc'[t]'htc).toInt ≤ specConn conns pos_count.toNat bos_rid rn.lid + specPrefPen penalties rn.lid + (rn.wcost.toNat : Int)
          else
            ∀ (hs1 : rn.start.toNat < end_offsets.size) (hs2 : rn.start.toNat + 1 < end_offsets.size),
            ∀ (l : Nat), end_offsets[rn.start.toNat].toNat ≤ l → l < end_offsets[rn.start.toNat + 1].toNat →
            ∀ (hl : l < nodes.size) (hlc : l < fc'.size),
              (fc'[l]'hlc).toInt < INF_COST.toInt →
              (fc'[t]'htc).toInt ≤ (fc'[l]'hlc).toInt + specConn conns pos_count.toNat nodes[l].rid rn.lid + (rn.wcost.toNat : Int)) := by
  intro rem
  induction rem with
  | zero =>
    intro fwd_cost fwd_prev r hrem hge_beg hle_end hfc hfp
    have hge : ¬ (r < r_end) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨fwd_cost, fwd_prev, r,
      forward_loop1_done nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r hge,
      hfc, hfp, fun _ _ _ _ => rfl, fun t ht1 ht2 _ _ => by omega⟩
  | succ rem ih =>
    intro fwd_cost fwd_prev r hrem hge_beg hle_end hfc hfp
    have ⟨hnsz, hrl_le, hpc, hbos, _, hcsz, hpsz, heosz, hcbounds, hpbounds, heob, heom, hnd_props⟩ := hb
    have hrend_le : r_end.toNat ≤ nodes.size := by rw [hrend_eq]; exact heob (pos + 1) hp2
    have hlt : r.toNat < r_end.toNat := by omega
    have hr : r < r_end := UInt32.lt_iff_toNat_lt.mpr hlt
    have hrb : r.toNat < nodes.size := by omega
    have hrcb : r.toNat < fwd_cost.size := by rw [hfc.1]; exact hrb
    have hrpb : r.toNat < fwd_prev.size := by rw [hfp]; exact hrb
    have hmax_n : MAX_NODES.toNat = 4096 := rfl
    have hmax_r : MAX_READING.toNat = 64 := rfl
    have h_radd : r.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_r1 : (r + 1).toNat = r.toNat + 1 := by rw [u32_add_toNat h_radd]; rfl
    have hnonneg : ¬ ((r_end.toNat : Int) - (r.toNat : Int) < 0) := by omega
    have hstrict : ((r_end.toNat : Int) - ((r + 1).toNat : Int) < (r_end.toNat : Int) - (r.toNat : Int)) := by
      rw [h_r1]; omega
    let rn := nodes[r.toNat]
    have hrnp := hnd_props r.toNat hrb
    have hrn_lt : rn.start.toNat < rn.u_end.toNat := hrnp.1
    have hrn_le : rn.u_end.toNat ≤ reading_len.toNat := hrnp.2.1
    have hrn_end_eq : rn.u_end.toNat = pos := by
      have hbk : end_offsets[rn.u_end.toNat].toNat ≤ r.toNat ∧ r.toNat < end_offsets[rn.u_end.toNat + 1].toNat :=
        hrnp.2.2.2.2.2 (by omega) (by omega)
      exact Classical.byContradiction fun hne => by
        rcases (show rn.u_end.toNat + 1 ≤ pos ∨ pos + 1 ≤ rn.u_end.toNat by omega) with hle1 | hle2
        · have hm1 := end_offsets_mono end_offsets heom (rn.u_end.toNat + 1) pos hle1 (by omega) hp1
          omega
        · have hm2 := end_offsets_mono end_offsets heom (pos + 1) rn.u_end.toNat hle2 hp2 (by omega)
          rw [hrend_eq] at hlt; omega
    have hinf_eq : (1000000000 : Int32) = INF_COST := rfl
    have hinf : INF_COST.toInt = 1000000000 := by decide
    -- Compute (best_c, best_p) for node `r` across the two branches.
    have hcomp : ∃ (bc : Int32) (bp : UInt32),
        forward__loop1_body nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r =
          .ok (0, none, fwd_cost.set r.toNat bc hrcb, fwd_prev.set r.toNat bp hrpb, r + 1) ∧
        (0 : Int) ≤ bc.toInt ∧ bc.toInt ≤ INF_COST.toInt ∧
        (if rn.start = 0 then
          bc.toInt ≤ specConn conns pos_count.toNat bos_rid rn.lid + specPrefPen penalties rn.lid + (rn.wcost.toNat : Int)
        else
          ∀ (hs1 : rn.start.toNat < end_offsets.size) (hs2 : rn.start.toNat + 1 < end_offsets.size),
          ∀ (l : Nat), end_offsets[rn.start.toNat].toNat ≤ l → l < end_offsets[rn.start.toNat + 1].toNat →
          ∀ (hl : l < nodes.size) (hlc : l < fwd_cost.size),
            (fwd_cost[l]'hlc).toInt < INF_COST.toInt →
            bc.toInt ≤ (fwd_cost[l]'hlc).toInt + specConn conns pos_count.toNat nodes[l].rid rn.lid + (rn.wcost.toNat : Int)) := by
      by_cases hst0 : rn.start = 0
      · obtain ⟨bc_c, hbclook, hbcspec⟩ := conn_i32_ok conns pos_count bos_rid rn.lid hcsz hbos hrnp.2.2.1 hpc
        obtain ⟨pp, hpplook, hppspec⟩ := pref_pen_i32_ok penalties pos_count rn.lid hpsz hrnp.2.2.1 hpc
        have hbc_b : (0 : Int) ≤ bc_c.toInt ∧ bc_c.toInt ≤ 32767 := by
          have hidx := conn_idx_lt bos_rid rn.lid pos_count hbos hrnp.2.2.1 hpc
          have hcb := hcbounds (bos_rid.toNat * pos_count.toNat + rn.lid.toNat) (by omega)
          have : MAX_CONN_COST.toInt = 32767 := by decide
          have hse : specConn conns pos_count.toNat bos_rid rn.lid = (conns[bos_rid.toNat * pos_count.toNat + rn.lid.toNat]'(by omega)).toInt := by
            unfold specConn; simp [show bos_rid.toNat * pos_count.toNat + rn.lid.toNat < conns.size by omega]
          rw [hbcspec, hse]; omega
        have hpp_b : pp.toNat ≤ 32767 := by
          have hrnl : rn.lid.toNat < pos_count.toNat := hrnp.2.2.1
          have hpb := hpbounds (rn.lid.toNat * 2) (by omega)
          have : MAX_PENALTY.toNat = 32767 := rfl
          have hse : specPrefPen penalties rn.lid = ((penalties[rn.lid.toNat * 2]'(by omega)).toNat : Int) := by
            unfold specPrefPen; simp [show rn.lid.toNat * 2 < penalties.size by omega]
          have hpp_eq : (pp.toNat : Int) = ((penalties[rn.lid.toNat * 2]'(by omega)).toNat : Int) := by rw [hppspec, hse]
          omega
        have hwc : rn.wcost.toNat ≤ 32767 := hrnp.2.2.2.2.1
        have hbc32 : (raven_ofint_i32 bc_c.toInt).toInt = bc_c.toInt := i32_ofInt_toInt (by omega) (by omega)
        have hpp32 : (raven_ofint_i32 (pp.toNat : Int)).toInt = (pp.toNat : Int) := i32_ofInt_toInt (by omega) (by omega)
        have hwc32 : (raven_ofint_i32 (rn.wcost.toNat : Int)).toInt = (rn.wcost.toNat : Int) :=
          i32_ofInt_toInt (by omega) (by omega)
        have ha1 := i32_add_ok (a := raven_ofint_i32 bc_c.toInt) (b := raven_ofint_i32 (pp.toNat : Int))
          (by rw [hbc32, hpp32]; omega) (by rw [hbc32, hpp32]; omega)
        let s1 := raven_ofint_i32 bc_c.toInt + raven_ofint_i32 (pp.toNat : Int)
        have hs1_int : s1.toInt = bc_c.toInt + (pp.toNat : Int) := by
          show (raven_ofint_i32 bc_c.toInt + raven_ofint_i32 (pp.toNat : Int)).toInt = _; rw [ha1.2, hbc32, hpp32]
        have ha2 := i32_add_ok (a := s1) (b := raven_ofint_i32 (rn.wcost.toNat : Int))
          (by rw [hs1_int, hwc32]; omega) (by rw [hs1_int, hwc32]; omega)
        let cand := s1 + raven_ofint_i32 (rn.wcost.toNat : Int)
        have hcand_int : cand.toInt = bc_c.toInt + (pp.toNat : Int) + (rn.wcost.toNat : Int) := by
          show (s1 + raven_ofint_i32 (rn.wcost.toNat : Int)).toInt = _; rw [ha2.2, hs1_int, hwc32]
        obtain ⟨rr, hrel, hrel_min, _, _⟩ := relax_least (1000000000 : Int32) (4294967295 : UInt32) cand (4294967295 : UInt32)
        refine ⟨rr.cost, rr.prev, ?_, by rw [hrel_min, hinf_eq]; omega, by rw [hrel_min, hinf_eq]; omega, ?_⟩
        · unfold forward__loop1_body; dsimp only
          rw [aget_ok_val nodes r.toNat hrb, ebind_ok]
          simp only [show nodes[r.toNat] = rn from rfl, hst0, decide_true, ↓reduceIte]
          rw [hbclook, ebind_ok, hpplook, ebind_ok, ha1.1, ebind_ok,
            show raven_ofint_i32 bc_c.toInt + raven_ofint_i32 (pp.toNat : Int) = s1 from rfl,
            ha2.1, ebind_ok, show s1 + raven_ofint_i32 (rn.wcost.toNat : Int) = cand from rfl,
            hrel, ebind_ok, aget_ok_val fwd_cost r.toNat hrcb, ebind_ok,
            aset_ok_val fwd_cost r.toNat rr.cost hrcb, ebind_ok,
            aget_ok_val fwd_prev r.toNat hrpb, ebind_ok,
            aset_ok_val fwd_prev r.toNat rr.prev hrpb, ebind_ok,
            u32_add_ok h_radd, ebind_ok]
          rfl
        · simp only [hst0, ↓reduceIte]
          rw [hrel_min, hcand_int, hbcspec, hppspec, hinf_eq]; omega
      · have hs1 : rn.start.toNat < end_offsets.size := by omega
        have hs2 : rn.start.toNat + 1 < end_offsets.size := by omega
        have hs_add : rn.start.toNat + (1 : UInt16).toNat < 65536 := by have : (1 : UInt16).toNat = 1 := rfl; omega
        have hs_to : (rn.start + 1).toNat = rn.start.toNat + 1 := by rw [u16_add_toNat hs_add]; rfl
        let lbeg := end_offsets[rn.start.toNat]
        let lend := end_offsets[rn.start.toNat + 1]
        have hlb_le : lbeg.toNat ≤ lend.toNat := heom rn.start.toNat hs2
        have hle_ns : lend.toNat ≤ nodes.size := heob (rn.start.toNat + 1) hs2
        obtain ⟨bc', bp', l', hloop2, hlo', hle', hall2⟩ :=
          forward_loop2_spec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count
            fwd_cost rn lend hb hfc hrnp.2.2.1 hrnp.2.2.2.2.1 hle_ns (lend.toNat - lbeg.toNat)
            (1000000000 : Int32) (4294967295 : UInt32) lbeg rfl hlb_le
            (by rw [hinf_eq]; omega) (by rw [hinf_eq]; exact Int.le_refl _)
        refine ⟨bc', bp', ?_, hlo', by rw [← hinf_eq]; exact hle', ?_⟩
        · unfold forward__loop1_body; dsimp only
          rw [aget_ok_val nodes r.toNat hrb, ebind_ok]
          simp only [show nodes[r.toNat] = rn from rfl, hst0, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [aget_ok_val end_offsets rn.start.toNat hs1, ebind_ok, u16_add_ok hs_add, ebind_ok, pbind_ok,
            hs_to, aget_ok_val end_offsets (rn.start.toNat + 1) hs2, ebind_ok]
          simp only [show end_offsets[rn.start.toNat] = lbeg from rfl,
            show end_offsets[rn.start.toNat + 1] = lend from rfl]
          rw [hloop2, ebind_ok, aget_ok_val fwd_cost r.toNat hrcb, ebind_ok,
            aset_ok_val fwd_cost r.toNat bc' hrcb, ebind_ok,
            aget_ok_val fwd_prev r.toNat hrpb, ebind_ok,
            aset_ok_val fwd_prev r.toNat bp' hrpb, ebind_ok,
            u32_add_ok h_radd, ebind_ok]
          rfl
        · simp only [hst0, ↓reduceIte]
          intro _ _ l hl1 hl2 hl hlc hli
          exact hall2 l hl1 hl2 hl hlc hli
    obtain ⟨bc, bp, hbody, hbc_lo, hbc_hi, hbc_spec⟩ := hcomp
    let fc1 := fwd_cost.set r.toNat bc hrcb
    let fp1 := fwd_prev.set r.toNat bp hrpb
    have hfc1_sz : fc1.size = nodes.size := by simp [fc1, hfc.1]
    have hfp1_sz : fp1.size = nodes.size := by simp [fp1, hfp]
    have hfc1_bd : FwdCostBounded fc1 nodes.size := by
      refine ⟨hfc1_sz, fun i hi => ?_⟩
      dsimp only [fc1]; rw [array_set_get]
      by_cases hir : i = r.toNat
      · simp only [hir, ↓reduceIte]; exact ⟨hbc_lo, hbc_hi⟩
      · simp only [hir, ↓reduceIte]; exact hfc.2 i (by rw [hfc.1]; rw [hfc1_sz] at hi; exact hi)
    have hdec : forward__loop1_m nodes end_offsets bos_rid conns penalties pos_count fc1 fp1 r_end (r + 1) <
                forward__loop1_m nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r := by
      unfold forward__loop1_m forward__loop1_measure; simp only [pure, Except.pure]; rw [h_r1]; omega
    have hstep : forward__loop1 nodes end_offsets bos_rid conns penalties pos_count fwd_cost fwd_prev r_end r =
        forward__loop1 nodes end_offsets bos_rid conns penalties pos_count fc1 fp1 r_end (r + 1) := by
      rw [forward__loop1]
      dsimp only [fc1, fp1] at hdec ⊢
      simp only [hr, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        forward__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
        hstrict, hdec, ↓reduceDIte]
    obtain ⟨fc', fp', r', hok, hfc'_bd, hfp'_sz, hpres, hall_rest⟩ :=
      ih fc1 fp1 (r + 1) (by omega) (by omega) (by omega) hfc1_bd hfp1_sz
    refine ⟨fc', fp', r', by rw [hstep, hok], hfc'_bd, hfp'_sz, ?_, ?_⟩
    · intro i hi1 hi2 hor
      have h1 := hpres i (by rw [hfc1_sz, ← hfc.1]; exact hi1) hi2 (by omega)
      rw [h1]
      dsimp only [fc1]; rw [array_set_get]
      simp only [show i ≠ r.toNat by omega, ↓reduceIte]
    · intro t ht1 ht2 ht htc
      by_cases htr : t = r.toNat
      · subst htr
        have hr_eq : fc'[r.toNat]'htc = bc := by
          have hp_r := hpres r.toNat (by rw [hfc1_sz]; exact hrb) htc (Or.inl (by omega))
          rw [hp_r]; dsimp only [fc1]; rw [array_set_get]; simp
        rw [hr_eq]
        by_cases hst0 : rn.start = 0
        · simp only [show nodes[r.toNat] = rn from rfl, hst0, ↓reduceIte] at hbc_spec ⊢
          exact hbc_spec
        · simp only [show nodes[r.toNat] = rn from rfl, hst0, ↓reduceIte] at hbc_spec ⊢
          intro hs1 hs2 l hl1 hl2 hl hlc hli
          have hl_lt_r : l < r.toNat := by
            have hm := end_offsets_mono end_offsets heom (rn.start.toNat + 1) pos (by omega) hs2 hp1
            omega
          have hl_eq : fc'[l]'hlc = fwd_cost[l]'(by rw [hfc.1]; exact hl) := by
            have hp_l := hpres l (by rw [hfc1_sz]; exact hl) hlc (Or.inl (by omega))
            rw [hp_l]; dsimp only [fc1]; rw [array_set_get]; simp [show l ≠ r.toNat by omega]
          rw [hl_eq] at hli ⊢
          exact hbc_spec hs1 hs2 l hl1 hl2 hl (by rw [hfc.1]; exact hl) hli
      · exact hall_rest t (by omega) ht2 ht htc

private theorem forward_loop0_done (nodes : Array Node) (end_offsets : Array UInt32) (reading_len bos_rid : UInt16)
    (conns : Array Int16) (penalties : Array UInt16) (pos_count : UInt32)
    (fwd_cost : Array Int32) (fwd_prev : Array UInt32) (pos : UInt16) (h : ¬ (pos ≤ reading_len)) :
    forward__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos =
      .ok (none, fwd_cost, fwd_prev, pos) := by
  rw [forward__loop0]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem forward_loop0_spec (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count) :
    ∀ (rem : Nat) (fwd_cost : Array Int32) (fwd_prev : Array UInt32) (pos : UInt16),
      (reading_len.toNat + 1) - pos.toNat = rem → 1 ≤ pos.toNat →
      FwdCostBounded fwd_cost nodes.size → fwd_prev.size = nodes.size →
      ∃ (fc' : Array Int32) (fp' : Array UInt32) (pos' : UInt16),
        forward__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos =
          .ok (none, fc', fp', pos') ∧
        FwdCostBounded fc' nodes.size ∧
        fp'.size = nodes.size ∧
        (∀ (i : Nat) (hi1 : i < fwd_cost.size) (hi2 : i < fc'.size),
          (∀ (hp : pos.toNat < end_offsets.size), i < (end_offsets[pos.toNat]'hp).toNat) →
          fc'[i]'hi2 = fwd_cost[i]'hi1) ∧
        (∀ (p : Nat), pos.toNat ≤ p → p ≤ reading_len.toNat →
          ∀ (hp1 : p < end_offsets.size) (hp2 : p + 1 < end_offsets.size),
          ∀ (r : Nat), end_offsets[p].toNat ≤ r → r < end_offsets[p + 1].toNat →
          ∀ (hr : r < nodes.size) (hrc : r < fc'.size),
            let rn := nodes[r]
            if rn.start = 0 then
              (fc'[r]'hrc).toInt ≤ specConn conns pos_count.toNat bos_rid rn.lid + specPrefPen penalties rn.lid + (rn.wcost.toNat : Int)
            else
              ∀ (hs1 : rn.start.toNat < end_offsets.size) (hs2 : rn.start.toNat + 1 < end_offsets.size),
              ∀ (l : Nat), end_offsets[rn.start.toNat].toNat ≤ l → l < end_offsets[rn.start.toNat + 1].toNat →
              ∀ (hl : l < nodes.size) (hlc : l < fc'.size),
                (fc'[l]'hlc).toInt < INF_COST.toInt →
                (fc'[r]'hrc).toInt ≤ (fc'[l]'hlc).toInt + specConn conns pos_count.toNat nodes[l].rid rn.lid + (rn.wcost.toNat : Int)) := by
  intro rem
  induction rem with
  | zero =>
    intro fwd_cost fwd_prev pos hrem hlo hfc hfp
    have hgt : ¬ (pos ≤ reading_len) := fun h => by have := UInt16.le_iff_toNat_le.mp h; omega
    refine ⟨fwd_cost, fwd_prev, pos,
      forward_loop0_done nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos hgt,
      hfc, hfp, fun _ _ _ _ => rfl, fun p hp1 hp2 => by omega⟩
  | succ rem ih =>
    intro fwd_cost fwd_prev pos hrem hlo hfc hfp
    have hple : pos.toNat ≤ reading_len.toNat := by omega
    have hp : pos ≤ reading_len := UInt16.le_iff_toNat_le.mpr hple
    have ⟨_, hrl_le, _, _, _, _, _, heosz, _, _, heob, heom, _⟩ := hb
    have hmaxr : MAX_READING.toNat = 64 := rfl
    have hp1 : pos.toNat < end_offsets.size := by omega
    have hp2 : pos.toNat + 1 < end_offsets.size := by omega
    have hp_add : pos.toNat + (1 : UInt16).toNat < 65536 := by have : (1 : UInt16).toNat = 1 := rfl; omega
    have hp_to : (pos + 1).toNat = pos.toNat + 1 := by rw [u16_add_toNat hp_add]; rfl
    let rbeg := end_offsets[pos.toNat]
    let rend := end_offsets[pos.toNat + 1]
    have hrb_le : rbeg.toNat ≤ rend.toNat := heom pos.toNat hp2
    have hnonneg : ¬ (((raven_wrapx_u32 (reading_len.toNat : Int)) + 1) - (raven_wrapx_u32 (pos.toNat : Int)) < 0) := by
      rw [wrapx_u32_nat reading_len.toNat (by omega), wrapx_u32_nat pos.toNat (by omega)]; omega
    have hstrict : (((raven_wrapx_u32 (reading_len.toNat : Int)) + 1) - (raven_wrapx_u32 ((pos + 1).toNat : Int)) <
                    ((raven_wrapx_u32 (reading_len.toNat : Int)) + 1) - (raven_wrapx_u32 (pos.toNat : Int))) := by
      rw [wrapx_u32_nat reading_len.toNat (by omega), wrapx_u32_nat (pos + 1).toNat (by omega),
          wrapx_u32_nat pos.toNat (by omega), hp_to]; omega
    obtain ⟨fc1, fp1, r', hloop1, hfc1_bd, hfp1_sz, hpres1, hcol⟩ :=
      forward_loop1_spec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count
        pos.toNat rend hb hlo hple hp1 hp2 rfl (rend.toNat - rbeg.toNat) fwd_cost fwd_prev rbeg
        rfl (Nat.le_refl _) hrb_le hfc hfp
    have hbody : forward__loop0_body nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos =
        .ok (0, none, fc1, fp1, pos + 1) := by
      unfold forward__loop0_body; dsimp only
      rw [aget_ok_val end_offsets pos.toNat hp1, ebind_ok, u16_add_ok hp_add, ebind_ok, pbind_ok,
        hp_to, aget_ok_val end_offsets (pos.toNat + 1) hp2, ebind_ok]
      simp only [show end_offsets[pos.toNat] = rbeg from rfl, show end_offsets[pos.toNat + 1] = rend from rfl]
      rw [hloop1, ebind_ok, ebind_ok]
      rfl
    have hdec : forward__loop0_m nodes end_offsets reading_len bos_rid conns penalties pos_count fc1 fp1 (pos + 1) <
                forward__loop0_m nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos := by
      unfold forward__loop0_m forward__loop0_measure
      dsimp only [pure, Except.pure]
      rw [wrapx_u32_nat reading_len.toNat (by omega), wrapx_u32_nat (pos + 1).toNat (by omega),
          wrapx_u32_nat pos.toNat (by omega), hp_to]
      omega
    have hstep : forward__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fwd_cost fwd_prev pos =
        forward__loop0 nodes end_offsets reading_len bos_rid conns penalties pos_count fc1 fp1 (pos + 1) := by
      rw [forward__loop0]
      simp only [hp, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        forward__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
        hstrict, hdec, ↓reduceDIte]
    obtain ⟨fc', fp', pos', hok, hfc'_bd, hfp'_sz, hpres2, hall_rest⟩ :=
      ih fc1 fp1 (pos + 1) (by rw [hp_to]; omega) (by rw [hp_to]; omega) hfc1_bd hfp1_sz
    refine ⟨fc', fp', pos', by rw [hstep, hok], hfc'_bd, hfp'_sz, ?_, ?_⟩
    · intro i hi1 hi2 hilt
      have hilt_p : i < rbeg.toNat := hilt hp1
      have h2 := hpres2 i (by rw [hfc1_bd.1, ← hfc.1]; exact hi1) hi2 (fun hp' => by
        rw [getElem_congr end_offsets hp_to hp' hp2]
        show i < rend.toNat; omega)
      rw [h2, hpres1 i hi1 (by rw [hfc1_bd.1, ← hfc.1]; exact hi1) (Or.inl hilt_p)]
    · intro p hp_lo hp_hi hp1' hp2' r hr1' hr2' hr' hrc'
      by_cases hpeq : p = pos.toNat
      · subst hpeq
        have hr_eq : fc'[r]'hrc' = fc1[r]'(by rw [hfc1_bd.1]; exact hr') :=
          hpres2 r (by rw [hfc1_bd.1]; exact hr') hrc' (fun hp' => by
            rw [getElem_congr end_offsets hp_to hp' hp2]; exact hr2')
        rw [hr_eq]
        have hcol_r := hcol r hr1' hr2' hr' (by rw [hfc1_bd.1]; exact hr')
        by_cases hst0 : (nodes[r]'hr').start = 0
        · simp only [hst0, ↓reduceIte] at hcol_r ⊢; exact hcol_r
        · simp only [hst0, ↓reduceIte] at hcol_r ⊢
          intro hs1 hs2 l hl1 hl2 hl hlc hli
          have hl_lt_rend : l < rend.toNat := by
            have hrn_lt := (hb.2.2.2.2.2.2.2.2.2.2.2.2 r hr').1
            have hrn_le := (hb.2.2.2.2.2.2.2.2.2.2.2.2 r hr').2.1
            have hrn_end : (nodes[r]'hr').u_end.toNat = pos.toNat := by
              have hbk := (hb.2.2.2.2.2.2.2.2.2.2.2.2 r hr').2.2.2.2.2 (by omega) (by omega)
              exact Classical.byContradiction fun hne => by
                rcases (show (nodes[r]'hr').u_end.toNat + 1 ≤ pos.toNat ∨ pos.toNat + 1 ≤ (nodes[r]'hr').u_end.toNat by omega) with hle1 | hle2
                · have := end_offsets_mono end_offsets heom ((nodes[r]'hr').u_end.toNat + 1) pos.toNat hle1 (by omega) hp1; omega
                · have := end_offsets_mono end_offsets heom (pos.toNat + 1) (nodes[r]'hr').u_end.toNat hle2 hp2 (by omega); omega
            have hm := end_offsets_mono end_offsets heom ((nodes[r]'hr').start.toNat + 1) (pos.toNat + 1) (by omega) hs2 hp2
            show l < (end_offsets[pos.toNat + 1]'hp2).toNat; omega
          have hl_eq : fc'[l]'hlc = fc1[l]'(by rw [hfc1_bd.1]; exact hl) :=
            hpres2 l (by rw [hfc1_bd.1]; exact hl) hlc (fun hp' => by
              rw [getElem_congr end_offsets hp_to hp' hp2]; exact hl_lt_rend)
          rw [hl_eq] at hli ⊢
          exact hcol_r hs1 hs2 l hl1 hl2 hl (by rw [hfc1_bd.1]; exact hl) hli
      · exact hall_rest p (by rw [hp_to]; omega) hp_hi hp1' hp2' r hr1' hr2' hr' hrc'

private theorem forward_loop3_done (nodes : Array Node) (eos_lid : UInt16) (conns : Array Int16)
    (penalties : Array UInt16) (pos_count : UInt32) (fwd_cost : Array Int32)
    (eos_cost : Int32) (eos_last u_end u : UInt32) (h : ¬ (u < u_end)) :
    forward__loop3 nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u =
      .ok (none, eos_cost, eos_last, u) := by
  rw [forward__loop3]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem forward_loop3_spec (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (u_end : UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size)
    (huend : u_end.toNat ≤ nodes.size) :
    ∀ (rem : Nat) (eos_cost : Int32) (eos_last u : UInt32),
      u_end.toNat - u.toNat = rem → u.toNat ≤ u_end.toNat →
      (0 : Int) ≤ eos_cost.toInt → eos_cost.toInt ≤ INF_COST.toInt →
      ∃ (ec' : Int32) (el' u' : UInt32),
        forward__loop3 nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u =
          .ok (none, ec', el', u') ∧
        (0 : Int) ≤ ec'.toInt ∧ ec'.toInt ≤ eos_cost.toInt ∧
        ∀ (t : Nat), u.toNat ≤ t → t < u_end.toNat → (ht : t < nodes.size) → (htc : t < fwd_cost.size) →
          fwd_cost[t].toInt < INF_COST.toInt →
          ec'.toInt ≤ fwd_cost[t].toInt + specSuffPen penalties nodes[t].rid + specConn conns pos_count.toNat nodes[t].rid eos_lid := by
  intro rem
  induction rem with
  | zero =>
    intro eos_cost eos_last u hrem hle helo hehi
    have hge : ¬ (u < u_end) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨eos_cost, eos_last, u,
      forward_loop3_done nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u hge,
      helo, Int.le_refl _, fun t ht1 ht2 _ _ _ => by omega⟩
  | succ rem ih =>
    intro eos_cost eos_last u hrem hle helo hehi
    have hlt : u.toNat < u_end.toNat := by omega
    have hu : u < u_end := UInt32.lt_iff_toNat_lt.mpr hlt
    have hub : u.toNat < nodes.size := by omega
    have hucb : u.toNat < fwd_cost.size := by rw [hfc.1]; exact hub
    have ⟨hnsz, _, hpc, _, heos, hcsz, hpsz, _, hcbounds, hpbounds, _, _, hnd_props⟩ := hb
    have hmax_n : MAX_NODES.toNat = 4096 := rfl
    have h_uadd : u.toNat + (1 : UInt32).toNat < 4294967296 := by have : (1 : UInt32).toNat = 1 := rfl; omega
    have h_u1 : (u + 1).toNat = u.toNat + 1 := by rw [u32_add_toNat h_uadd]; rfl
    have hnonneg : ¬ ((u_end.toNat : Int) - (u.toNat : Int) < 0) := by omega
    have hstrict : ((u_end.toNat : Int) - ((u + 1).toNat : Int) < (u_end.toNat : Int) - (u.toNat : Int)) := by
      rw [h_u1]; omega
    let uc := fwd_cost[u.toNat]
    have huc_b : (0 : Int) ≤ uc.toInt ∧ uc.toInt ≤ INF_COST.toInt := hfc.2 u.toNat hucb
    have hinf_eq : (1000000000 : Int32) = INF_COST := rfl
    have hinf : INF_COST.toInt = 1000000000 := by decide
    by_cases huc_lt : uc < (1000000000 : Int32)
    · have huc_int : uc.toInt < INF_COST.toInt := by rw [← hinf_eq]; exact Int32.lt_iff_toInt_lt.mp huc_lt
      let un := nodes[u.toNat]
      have hunp := hnd_props u.toNat hub
      obtain ⟨sp, hsplook, hspspec⟩ := suff_pen_i32_ok penalties pos_count un.rid hpsz hunp.2.2.2.1 hpc
      obtain ⟨ec, heclook, hecspec⟩ := conn_i32_ok conns pos_count un.rid eos_lid hcsz hunp.2.2.2.1 heos hpc
      have hsp_b : sp.toNat ≤ 32767 := by
        have hunr : un.rid.toNat < pos_count.toNat := hunp.2.2.2.1
        have hpb := hpbounds (un.rid.toNat * 2 + 1) (by omega)
        have : MAX_PENALTY.toNat = 32767 := rfl
        have hse : specSuffPen penalties un.rid = ((penalties[un.rid.toNat * 2 + 1]'(by omega)).toNat : Int) := by
          unfold specSuffPen; simp [show un.rid.toNat * 2 + 1 < penalties.size by omega]
        have hsp_eq : (sp.toNat : Int) = ((penalties[un.rid.toNat * 2 + 1]'(by omega)).toNat : Int) := by rw [hspspec, hse]
        omega
      have hec_b : (0 : Int) ≤ ec.toInt ∧ ec.toInt ≤ 32767 := by
        have hidx := conn_idx_lt un.rid eos_lid pos_count hunp.2.2.2.1 heos hpc
        have hcb := hcbounds (un.rid.toNat * pos_count.toNat + eos_lid.toNat) (by omega)
        have : MAX_CONN_COST.toInt = 32767 := by decide
        have hse : specConn conns pos_count.toNat un.rid eos_lid = (conns[un.rid.toNat * pos_count.toNat + eos_lid.toNat]'(by omega)).toInt := by
          unfold specConn; simp [show un.rid.toNat * pos_count.toNat + eos_lid.toNat < conns.size by omega]
        rw [hecspec, hse]; omega
      have hsp32 : (raven_ofint_i32 (sp.toNat : Int)).toInt = (sp.toNat : Int) := i32_ofInt_toInt (by omega) (by omega)
      have hec32 : (raven_ofint_i32 ec.toInt).toInt = ec.toInt := i32_ofInt_toInt (by omega) (by omega)
      have ha1 := i32_add_ok (a := uc) (b := raven_ofint_i32 (sp.toNat : Int)) (by rw [hsp32]; omega) (by rw [hsp32]; omega)
      let s1 := uc + raven_ofint_i32 (sp.toNat : Int)
      have hs1_int : s1.toInt = uc.toInt + (sp.toNat : Int) := by
        show (uc + raven_ofint_i32 (sp.toNat : Int)).toInt = _; rw [ha1.2, hsp32]
      have ha2 := i32_add_ok (a := s1) (b := raven_ofint_i32 ec.toInt)
        (by rw [hs1_int, hec32]; omega) (by rw [hs1_int, hec32]; omega)
      let cand := s1 + raven_ofint_i32 ec.toInt
      have hcand_int : cand.toInt = uc.toInt + (sp.toNat : Int) + ec.toInt := by
        show (s1 + raven_ofint_i32 ec.toInt).toInt = _; rw [ha2.2, hs1_int, hec32]
      obtain ⟨rr, hrel, hrel_min, _, _⟩ := relax_least eos_cost eos_last cand u
      have hbody : forward__loop3_body nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u =
          .ok (0, none, rr.cost, rr.prev, u + 1) := by
        unfold forward__loop3_body; dsimp only
        rw [aget_ok_val fwd_cost u.toNat hucb, ebind_ok]
        simp only [show fwd_cost[u.toNat] = uc from rfl, huc_lt, decide_true, ↓reduceIte]
        rw [aget_ok_val nodes u.toNat hub, ebind_ok]
        simp only [show nodes[u.toNat] = un from rfl]
        rw [hsplook, ebind_ok, heclook, ebind_ok, ha1.1, ebind_ok,
          show uc + raven_ofint_i32 (sp.toNat : Int) = s1 from rfl,
          ha2.1, ebind_ok, show s1 + raven_ofint_i32 ec.toInt = cand from rfl,
          hrel, ebind_ok, u32_add_ok h_uadd, ebind_ok]
        rfl
      have hdec : forward__loop3_m nodes eos_lid conns penalties pos_count fwd_cost rr.cost rr.prev u_end (u + 1) <
                  forward__loop3_m nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u := by
        unfold forward__loop3_m forward__loop3_measure; simp only [pure, Except.pure]; rw [h_u1]; omega
      have hstep : forward__loop3 nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u =
          forward__loop3 nodes eos_lid conns penalties pos_count fwd_cost rr.cost rr.prev u_end (u + 1) := by
        rw [forward__loop3]
        simp only [hu, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          forward__loop3_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      obtain ⟨ec', el', u', hok, hlo', hle', hall⟩ :=
        ih rr.cost rr.prev (u + 1) (by omega) (by omega) (by omega) (by omega)
      refine ⟨ec', el', u', by rw [hstep, hok], hlo', by omega, ?_⟩
      intro t ht1 ht2 ht htc hti
      by_cases htu : t = u.toNat
      · subst htu
        change ec'.toInt ≤ uc.toInt + specSuffPen penalties un.rid + specConn conns pos_count.toNat un.rid eos_lid
        rw [← hspspec, ← hecspec]; omega
      · exact hall t (by omega) ht2 ht htc hti
    · have huc_ge : ¬ (uc.toInt < INF_COST.toInt) := fun hc => huc_lt (Int32.lt_iff_toInt_lt.mpr (by rw [hinf_eq]; exact hc))
      have hbody : forward__loop3_body nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u =
          .ok (0, none, eos_cost, eos_last, u + 1) := by
        unfold forward__loop3_body; dsimp only
        rw [aget_ok_val fwd_cost u.toNat hucb, ebind_ok]
        simp only [show fwd_cost[u.toNat] = uc from rfl, huc_lt, decide_false, Bool.false_eq_true, ↓reduceIte,
          u32_add_ok h_uadd, ebind_ok, pure, Except.pure]
      have hdec : forward__loop3_m nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end (u + 1) <
                  forward__loop3_m nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u := by
        unfold forward__loop3_m forward__loop3_measure; simp only [pure, Except.pure]; rw [h_u1]; omega
      have hstep : forward__loop3 nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end u =
          forward__loop3 nodes eos_lid conns penalties pos_count fwd_cost eos_cost eos_last u_end (u + 1) := by
        rw [forward__loop3]
        simp only [hu, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          forward__loop3_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      obtain ⟨ec', el', u', hok, hlo', hle', hall⟩ :=
        ih eos_cost eos_last (u + 1) (by omega) (by omega) helo hehi
      refine ⟨ec', el', u', by rw [hstep, hok], hlo', hle', ?_⟩
      intro t ht1 ht2 ht htc hti
      by_cases htu : t = u.toNat
      · subst htu; exact absurd hti huc_ge
      · exact hall t (by omega) ht2 ht htc hti

/-- Main soundness theorem for `forward` (design 5.4):
    A full forward pass (`start_pos ≤ 1`) produces bounded `fwd_cost` satisfying `FeasibleSpec`,
    so `feasible` accepts it and `res.best_cost` lower-bounds every tiling path. -/
theorem forward_feasible (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len start_pos bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (fwd_prev : Array UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size)
    (hfp : fwd_prev.size = nodes.size) :
    ∃ (res : Forward_Result) (fc' : Array Int32) (fp' : Array UInt32),
      forward nodes end_offsets reading_len start_pos bos_rid eos_lid conns penalties pos_count fwd_cost fwd_prev =
        .ok (res, fc', fp') ∧
      FwdCostBounded fc' nodes.size ∧
      fp'.size = nodes.size ∧
      (start_pos.toNat ≤ 1 →
        FeasibleSpec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fc' res.best_cost ∧
        ∀ (path : Array UInt32), Tiles nodes path reading_len →
          res.best_cost.toInt ≤ specPathCost nodes path bos_rid eos_lid conns penalties pos_count.toNat) := by
  by_cases hrl0 : reading_len = 0
  · refine ⟨{ best_cost := 0, best_last := 4294967295, reachable := true }, fwd_cost, fwd_prev, ?_, hfc, hfp, ?_⟩
    · unfold forward; simp [hrl0, pure, Except.pure]
    · intro _
      have hfs : FeasibleSpec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost 0 := by
        unfold FeasibleSpec; simp [hrl0]
      exact ⟨hfs, fun path ht => feasible_implies_optimal nodes end_offsets reading_len bos_rid eos_lid
        conns penalties pos_count fwd_cost 0 hb hfc hfs path ht⟩
  · have ⟨_, hrl_le, _, _, _, _, _, heosz, _, _, heob, heom, _⟩ := hb
    have hmaxr : MAX_READING.toNat = 64 := rfl
    have h1n : (1 : UInt16).toNat = 1 := rfl
    let pos0 : UInt16 := if decide (start_pos < 1) then 1 else start_pos
    have hpos0_lo : 1 ≤ pos0.toNat := by
      unfold pos0
      by_cases hlt : start_pos < 1
      · simp only [hlt, decide_true, ↓reduceIte]; exact Nat.le_refl 1
      · simp only [hlt, decide_false, Bool.false_eq_true, ↓reduceIte]
        have : ¬ (start_pos.toNat < (1 : UInt16).toNat) := fun hc => hlt (UInt16.lt_iff_toNat_lt.mpr hc); omega
    obtain ⟨fc', fp', pos', hloop0, hfc'_bd, hfp'_sz, _, hcol_all⟩ :=
      forward_loop0_spec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count hb
        ((reading_len.toNat + 1) - pos0.toNat) fwd_cost fwd_prev pos0 rfl hpos0_lo hfc hfp
    have he1 : reading_len.toNat < end_offsets.size := by omega
    have he2 : reading_len.toNat + 1 < end_offsets.size := by omega
    have hr_add : reading_len.toNat + (1 : UInt16).toNat < 65536 := by rw [h1n]; omega
    have hr_to : (reading_len + 1).toNat = reading_len.toNat + 1 := by rw [u16_add_toNat hr_add]; rfl
    let ubeg := end_offsets[reading_len.toNat]
    let uend := end_offsets[reading_len.toNat + 1]
    have hub_le : ubeg.toNat ≤ uend.toNat := heom reading_len.toNat he2
    have hue_ns : uend.toNat ≤ nodes.size := heob (reading_len.toNat + 1) he2
    have hinf_eq : (1000000000 : Int32) = INF_COST := rfl
    have hinf : INF_COST.toInt = 1000000000 := by decide
    obtain ⟨ec', el', u', hloop3, _, _, heos_all⟩ :=
      forward_loop3_spec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fc' uend
        hb hfc'_bd hue_ns (uend.toNat - ubeg.toNat) (1000000000 : Int32) (4294967295 : UInt32) ubeg
        rfl hub_le (by rw [hinf_eq]; omega) (by rw [hinf_eq]; exact Int.le_refl _)
    refine ⟨{ best_cost := ec', best_last := el', reachable := decide (el' ≠ 4294967295) }, fc', fp', ?_, hfc'_bd, hfp'_sz, ?_⟩
    · unfold forward; dsimp only
      simp only [hrl0, decide_false, Bool.false_eq_true, ↓reduceIte]
      by_cases hlt : start_pos < 1
      · have hp0 : pos0 = 1 := by unfold pos0; simp [hlt]
        have hloop0' := hloop0; rw [hp0] at hloop0'
        simp only [hlt, decide_true, ↓reduceIte]
        rw [hloop0', ebind_ok, aget_ok_val end_offsets reading_len.toNat he1, ebind_ok,
          u16_add_ok hr_add, ebind_ok, pbind_ok, hr_to,
          aget_ok_val end_offsets (reading_len.toNat + 1) he2, ebind_ok]
        simp only [show end_offsets[reading_len.toNat] = ubeg from rfl,
          show end_offsets[reading_len.toNat + 1] = uend from rfl]
        rw [hloop3, ebind_ok]; rfl
      · have hp0 : pos0 = start_pos := by unfold pos0; simp [hlt]
        have hloop0' := hloop0; rw [hp0] at hloop0'
        simp only [hlt, decide_false, Bool.false_eq_true, ↓reduceIte]
        rw [hloop0', ebind_ok, aget_ok_val end_offsets reading_len.toNat he1, ebind_ok,
          u16_add_ok hr_add, ebind_ok, pbind_ok, hr_to,
          aget_ok_val end_offsets (reading_len.toNat + 1) he2, ebind_ok]
        simp only [show end_offsets[reading_len.toNat] = ubeg from rfl,
          show end_offsets[reading_len.toNat + 1] = uend from rfl]
        rw [hloop3, ebind_ok]; rfl
    · intro hsp_le
      have hp0_1 : pos0.toNat = 1 := by
        unfold pos0
        by_cases hlt : start_pos < 1
        · simp [hlt]
        · simp only [hlt, decide_false, Bool.false_eq_true, ↓reduceIte]
          have : ¬ (start_pos.toNat < (1 : UInt16).toNat) := fun hc => hlt (UInt16.lt_iff_toNat_lt.mpr hc); omega
      have hfs : FeasibleSpec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fc' ec' := by
        unfold FeasibleSpec; simp only [hrl0, ↓reduceIte]
        exact ⟨fun p hp1 hp2 => hcol_all p (by omega) hp2, fun _ _ u hu1 hu2 hu huc hui => heos_all u hu1 hu2 hu huc hui⟩
      exact ⟨hfs, fun path ht => feasible_implies_optimal nodes end_offsets reading_len bos_rid eos_lid
        conns penalties pos_count fc' ec' hb hfc'_bd hfs path ht⟩

theorem forward_ok (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len start_pos bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (fwd_prev : Array UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size)
    (hfp : fwd_prev.size = nodes.size) :
    forward_no_fault nodes end_offsets reading_len start_pos bos_rid eos_lid conns penalties pos_count fwd_cost fwd_prev := by
  obtain ⟨r, fc', fp', hok, _⟩ :=
    forward_feasible nodes end_offsets reading_len start_pos bos_rid eos_lid conns penalties pos_count fwd_cost fwd_prev hb hfc hfp
  unfold forward_no_fault; rw [hok]; rfl

theorem forward_ok_witness :
    ∃ (nodes : Array Node) (end_offsets : Array UInt32)
      (reading_len : UInt16) (_ : UInt16) (bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
      (pos_count : UInt32) (fwd_cost : Array Int32) (fwd_prev : Array UInt32),
      ∃ (_ : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count),
      ∃ (_ : FwdCostBounded fwd_cost nodes.size),
      ∃ (_ : fwd_prev.size = nodes.size),
        True :=
  ⟨#[], #[0, 0], 0, 1, 0, 0, #[0], #[0, 0], 1, #[], #[],
    bounded_empty, ⟨rfl, fun _ hi => by have : _ < 0 := hi; omega⟩, rfl, trivial⟩

-- ============================================================================
-- 9. next_best (backward A* non-decreasing cost, prefix filter & dedup)
-- ============================================================================

/-- Valid surface byte pool indexed by `surf_offsets[0..n]`. -/
def SurfTableValid (n : Nat) (surf_offsets : Array UInt32) (surf_bytes : Array UInt8) : Prop :=
  surf_offsets.size = n + 1 ∧
  surf_bytes.size ≤ MAX_SURF_BYTES.toNat ∧
  ∀ (i : Nat) (hi : i < surf_offsets.size), surf_offsets[i].toNat ≤ surf_bytes.size

/-- Valid table of previously emitted surfaces `seen_bytes[seen_offsets[s]..seen_offsets[s+1])`. -/
def SeenTableValid (seen_offsets : Array UInt32) (seen_bytes : Array UInt8) (seen_count : UInt32) : Prop :=
  seen_count.toNat ≤ MAX_SEEN.toNat ∧
  seen_count.toNat + 1 ≤ seen_offsets.size ∧
  seen_bytes.size ≤ MAX_SURF_BYTES.toNat ∧
  ∀ (i : Nat), i ≤ seen_count.toNat → ∀ (hi : i < seen_offsets.size), seen_offsets[i].toNat ≤ seen_bytes.size

/-- Bytewise equality between `out_surf[0..slen)` and `seen_bytes[ob..oe)`. -/
def SurfaceEq (out_surf : Array UInt8) (slen : Nat) (seen_bytes : Array UInt8) (ob oe : Nat) : Prop :=
  ob ≤ oe ∧ oe - ob = slen ∧
  ∀ (j : Nat), j < slen → ∀ (h1 : j < out_surf.size) (h2 : ob + j < seen_bytes.size),
    out_surf[j]'h1 = seen_bytes[ob + j]'h2

/-- Valid A* heap entry whose `f_cost = fwd_cost[node_id] + g_cost ≥ min_f`. -/
def EntryInv (nodes : Array Node) (fwd_cost : Array Int32) (e : Heap_Entry) (min_f : Int) : Prop :=
  ∃ (_hn : e.node_id.toNat < nodes.size) (hfc : e.node_id.toNat < fwd_cost.size),
    1 ≤ e.depth.toNat ∧ e.depth.toNat ≤ MAX_READING.toNat ∧
    (0 : Int) ≤ e.g_cost.toInt ∧ e.g_cost.toInt ≤ ((e.depth.toNat * 2 : Nat) : Int) * 32767 ∧
    (fwd_cost[e.node_id.toNat]'hfc).toInt < INF_COST.toInt ∧
    e.f_cost.toInt = (fwd_cost[e.node_id.toNat]'hfc).toInt + e.g_cost.toInt ∧
    min_f ≤ e.f_cost.toInt

/-- Full backward A* invariant over `heap[0..hsz)` and `states[0..sc)`. -/
def AstarInv (nodes : Array Node) (fwd_cost : Array Int32)
    (heap : Array Heap_Entry) (hsz : UInt32) (states : Array Astar_State) (sc : UInt32) (min_f : Int) : Prop :=
  heap.size ≤ MAX_HEAP.toNat ∧
  states.size ≤ MAX_STATES.toNat ∧
  hsz.toNat ≤ heap.size ∧
  sc.toNat ≤ states.size ∧
  HeapOrd heap hsz.toNat ∧
  (∀ (i : Nat), i < hsz.toNat → ∀ (hi : i < heap.size), EntryInv nodes fwd_cost (heap[i]'hi) min_f) ∧
  (∀ (s : Nat), s < sc.toNat → ∀ (hs : s < states.size), (states[s]'hs).node_id.toNat < nodes.size)

private theorem countIn_pos_of_lt (h : Array Heap_Entry) (sz i : Nat) (hi : i < sz) (hb : i < h.size) :
    countIn h sz (h[i]'hb) > 0 := by
  induction sz with
  | zero => omega
  | succ n ih =>
    unfold countIn
    by_cases heq : i = n
    · subst heq; simp [hb]
    · have := ih (by omega); omega

private theorem exists_of_countIn_pos (h : Array Heap_Entry) (sz : Nat) (x : Heap_Entry)
    (hpos : countIn h sz x > 0) :
    ∃ (i : Nat), i < sz ∧ ∃ (hi : i < h.size), h[i]'hi = x := by
  induction sz with
  | zero => unfold countIn at hpos; omega
  | succ n ih =>
    unfold countIn at hpos
    by_cases hn : n < h.size
    · simp only [hn, ↓reduceDIte] at hpos
      by_cases hx : h[n]'hn = x
      · exact ⟨n, by omega, hn, hx⟩
      · simp only [hx, ↓reduceIte] at hpos
        obtain ⟨i, hilt, hi, hget⟩ := ih (by omega)
        exact ⟨i, by omega, hi, hget⟩
    · simp only [hn, ↓reduceDIte] at hpos
      obtain ⟨i, hilt, hi, hget⟩ := ih (by omega)
      exact ⟨i, by omega, hi, hget⟩

private theorem next_best_loop2_done (surf_bytes out_surf : Array UInt8) (slen se k : UInt32) (h : ¬ (k < se)) :
    next_best__loop2 surf_bytes out_surf slen se k = .ok (none, out_surf, slen, k) := by
  rw [next_best__loop2]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem next_best_loop2_spec (surf_bytes : Array UInt8) (se : UInt32)
    (hse_le : se.toNat ≤ surf_bytes.size) (hsb_max : surf_bytes.size ≤ MAX_SURF_BYTES.toNat) :
    ∀ (rem : Nat) (out_surf : Array UInt8) (slen k : UInt32),
      se.toNat - k.toNat = rem → k.toNat ≤ se.toNat →
      out_surf.size ≤ MAX_SURF_BYTES.toNat →
      slen.toNat + (se.toNat - k.toNat) ≤ out_surf.size →
      ∃ (os' : Array UInt8) (slen' k' : UInt32),
        next_best__loop2 surf_bytes out_surf slen se k = .ok (none, os', slen', k') ∧
        os'.size = out_surf.size ∧
        slen'.toNat = slen.toNat + (se.toNat - k.toNat) := by
  intro rem
  induction rem with
  | zero =>
    intro out_surf slen k hrem hkle hos_max hfit
    have hge : ¬ (k < se) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    exact ⟨out_surf, slen, k, next_best_loop2_done surf_bytes out_surf slen se k hge, rfl, by omega⟩
  | succ rem ih =>
    intro out_surf slen k hrem hkle hos_max hfit
    have hmaxs : MAX_SURF_BYTES.toNat = 1048576 := rfl
    have hklt : k.toNat < se.toNat := by omega
    have hk : k < se := UInt32.lt_iff_toNat_lt.mpr hklt
    have hkb : k.toNat < surf_bytes.size := by omega
    have hslb : slen.toNat < out_surf.size := by omega
    have h1n : (1 : UInt32).toNat = 1 := rfl
    have h_sadd : slen.toNat + (1 : UInt32).toNat < 4294967296 := by rw [h1n]; omega
    have h_kadd : k.toNat + (1 : UInt32).toNat < 4294967296 := by rw [h1n]; omega
    have h_s1 : (slen + 1).toNat = slen.toNat + 1 := by rw [u32_add_toNat h_sadd, h1n]
    have h_k1 : (k + 1).toNat = k.toNat + 1 := by rw [u32_add_toNat h_kadd, h1n]
    have hnonneg : ¬ ((se.toNat : Int) - (k.toNat : Int) < 0) := by omega
    have hstrict : ((se.toNat : Int) - ((k + 1).toNat : Int) < (se.toNat : Int) - (k.toNat : Int)) := by rw [h_k1]; omega
    let os1 := out_surf.set slen.toNat surf_bytes[k.toNat] hslb
    have hos1_sz : os1.size = out_surf.size := Array.size_set hslb
    have hbody : next_best__loop2_body surf_bytes out_surf slen se k = .ok (0, none, os1, slen + 1, k + 1) := by
      unfold next_best__loop2_body; dsimp only
      rw [aget_ok_val out_surf slen.toNat hslb, ebind_ok, aget_ok_val surf_bytes k.toNat hkb, ebind_ok,
        aset_ok_val out_surf slen.toNat surf_bytes[k.toNat] hslb, ebind_ok,
        u32_add_ok h_sadd, ebind_ok, u32_add_ok h_kadd, ebind_ok]
      rfl
    have hdec : next_best__loop2_m surf_bytes os1 (slen + 1) se (k + 1) <
                next_best__loop2_m surf_bytes out_surf slen se k := by
      unfold next_best__loop2_m next_best__loop2_measure; simp only [pure, Except.pure]; rw [h_k1]; omega
    have hstep : next_best__loop2 surf_bytes out_surf slen se k =
        next_best__loop2 surf_bytes os1 (slen + 1) se (k + 1) := by
      rw [next_best__loop2]
      simp only [hk, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        next_best__loop2_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
        hstrict, hdec, ↓reduceDIte]
    obtain ⟨os', slen', k', hok, hsz', hsl'⟩ := ih os1 (slen + 1) (k + 1) (by omega) (by omega) (by omega) (by omega)
    exact ⟨os', slen', k', by rw [hstep, hok], by omega, by omega⟩

private theorem next_best_loop1_done (surf_offsets : Array UInt32) (surf_bytes : Array UInt8)
    (states : Array Astar_State) (out_path : Array UInt32) (out_surf : Array UInt8)
    (sc max_out_path max_out_surf plen slen walk_node walk_parent steps_left : UInt32) (fit : Bool)
    (h : ¬ (steps_left > 0)) :
    next_best__loop1 surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
      plen slen walk_node walk_parent steps_left fit =
      .ok (none, out_path, out_surf, plen, slen, walk_node, walk_parent, steps_left, fit) := by
  rw [next_best__loop1]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem next_best_loop1_spec (n : Nat) (surf_offsets : Array UInt32) (surf_bytes : Array UInt8)
    (states : Array Astar_State) (sc max_out_path max_out_surf : UInt32)
    (hn_max : n ≤ MAX_NODES.toNat)
    (hsurf : SurfTableValid n surf_offsets surf_bytes)
    (hsc_le : sc.toNat ≤ states.size)
    (hstates_ok : ∀ (s : Nat), s < sc.toNat → ∀ (hs : s < states.size), (states[s]'hs).node_id.toNat < n) :
    ∀ (rem : Nat) (out_path : Array UInt32) (out_surf : Array UInt8)
      (plen slen walk_node walk_parent steps_left : UInt32) (fit : Bool),
      steps_left.toNat = rem →
      steps_left.toNat ≤ MAX_READING.toNat →
      max_out_path.toNat = out_path.size →
      max_out_surf.toNat = out_surf.size →
      out_surf.size ≤ MAX_SURF_BYTES.toNat →
      plen.toNat ≤ out_path.size →
      slen.toNat ≤ out_surf.size →
      (steps_left.toNat > 0 → walk_node.toNat < n) →
      ∃ (op' : Array UInt32) (os' : Array UInt8) (plen' slen' wn' wp' sl_rem' : UInt32) (fit' : Bool),
        next_best__loop1 surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
          plen slen walk_node walk_parent steps_left fit =
          .ok (none, op', os', plen', slen', wn', wp', sl_rem', fit') ∧
        op'.size = out_path.size ∧
        os'.size = out_surf.size ∧
        plen'.toNat ≤ out_path.size ∧
        slen'.toNat ≤ out_surf.size := by
  intro rem
  induction rem with
  | zero =>
    intro out_path out_surf plen slen wn wp steps_left fit hrem _ _ _ _ hpl hsl _
    have hnot : ¬ (steps_left > 0) := fun h => by
      have := UInt32.lt_iff_toNat_lt.mp h; have : (0 : UInt32).toNat = 0 := rfl; omega
    exact ⟨out_path, out_surf, plen, slen, wn, wp, steps_left, fit,
      next_best_loop1_done surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
        plen slen wn wp steps_left fit hnot, rfl, rfl, hpl, hsl⟩
  | succ rem ih =>
    intro out_path out_surf plen slen wn wp steps_left fit hrem hst_max hmp hms hos_max hpl hsl hwn_lt
    have h0n : (0 : UInt32).toNat = 0 := rfl
    have h1n : (1 : UInt32).toNat = 1 := rfl
    have hmaxn : MAX_NODES.toNat = 4096 := rfl
    have hmaxs : MAX_SURF_BYTES.toNat = 1048576 := rfl
    have hst_pos : steps_left > 0 := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hnonneg : ¬ ((steps_left.toNat : Int) < 0) := by omega
    by_cases hplen_full : max_out_path.toNat ≤ plen.toNat
    · have hge : plen ≥ max_out_path := UInt32.le_iff_toNat_le.mpr hplen_full
      have hbody : next_best__loop1_body surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
          plen slen wn wp steps_left fit = .ok (1, none, out_path, out_surf, plen, slen, wn, wp, steps_left, false) := by
        unfold next_best__loop1_body; dsimp only; simp only [hge, decide_true, ↓reduceIte, pure, Except.pure]
      refine ⟨out_path, out_surf, plen, slen, wn, wp, steps_left, false, ?_, rfl, rfl, hpl, hsl⟩
      rw [next_best__loop1]
      simp only [hst_pos, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
        next_best__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
      rfl
    · have hplen_lt : plen.toNat < out_path.size := by omega
      have hplen_nge : ¬ (plen ≥ max_out_path) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
      have h_padd : plen.toNat + (1 : UInt32).toNat < 4294967296 := by
        have := UInt32.toNat_lt max_out_path; omega
      have h_p1 : (plen + 1).toNat = plen.toNat + 1 := by rw [u32_add_toNat h_padd, h1n]
      have hwn : wn.toNat < n := hwn_lt (by omega)
      have h_wadd : wn.toNat + (1 : UInt32).toNat < 4294967296 := by omega
      have h_w1 : (wn + 1).toNat = wn.toNat + 1 := by rw [u32_add_toNat h_wadd, h1n]
      have hso1 : wn.toNat < surf_offsets.size := by have := hsurf.1; omega
      have hso2 : wn.toNat + 1 < surf_offsets.size := by have := hsurf.1; omega
      let op1 := out_path.set plen.toNat wn hplen_lt
      have hop1_sz : op1.size = out_path.size := Array.size_set hplen_lt
      let sb := surf_offsets[wn.toNat]
      let se := surf_offsets[wn.toNat + 1]
      have hsb_le : sb.toNat ≤ surf_bytes.size := hsurf.2.2 wn.toNat hso1
      have hse_le : se.toNat ≤ surf_bytes.size := hsurf.2.2 (wn.toNat + 1) hso2
      by_cases hbad_surf : se.toNat < sb.toNat ∨ se.toNat - sb.toNat > max_out_surf.toNat - slen.toNat
      · have ht11 : (if decide (se < sb) then pure true else (do
            let x9 ← raven_sub_u32 se sb
            let x10 ← raven_sub_u32 max_out_surf slen
            pure (decide (x9 > x10)))) = .ok true := by
          by_cases hlt_s : se.toNat < sb.toNat
          · have hu : se < sb := UInt32.lt_iff_toNat_lt.mpr hlt_s
            simp only [hu, decide_true, ↓reduceIte, pure, Except.pure]
          · have hu : ¬ (se < sb) := fun h => hlt_s (UInt32.lt_iff_toNat_lt.mp h)
            have hle_s : sb.toNat ≤ se.toNat := by omega
            have hle_m : slen.toNat ≤ max_out_surf.toNat := by omega
            have hgt : (se - sb) > (max_out_surf - slen) := UInt32.lt_iff_toNat_lt.mpr (by
              rw [u32_sub_toNat hle_s, u32_sub_toNat hle_m]; omega)
            simp only [hu, decide_false, Bool.false_eq_true, ↓reduceIte]
            rw [u32_sub_ok hle_s, ebind_ok, u32_sub_ok hle_m, ebind_ok]
            simp only [hgt, decide_true, pure, Except.pure]
        have hbody : next_best__loop1_body surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
            plen slen wn wp steps_left fit = .ok (1, none, op1, out_surf, plen + 1, slen, wn, wp, steps_left, false) := by
          unfold next_best__loop1_body; dsimp only
          simp only [hplen_nge, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [aget_ok_val out_path plen.toNat hplen_lt, ebind_ok, aset_ok_val out_path plen.toNat wn hplen_lt, ebind_ok,
            u32_add_ok h_padd, ebind_ok, aget_ok_val surf_offsets wn.toNat hso1, ebind_ok,
            u32_add_ok h_wadd, ebind_ok, pbind_ok, h_w1, aget_ok_val surf_offsets (wn.toNat + 1) hso2, ebind_ok]
          simp only [show surf_offsets[wn.toNat] = sb from rfl, show surf_offsets[wn.toNat + 1] = se from rfl]
          rw [ht11, ebind_ok]
          simp only [↓reduceIte, pure, Except.pure, op1]
        refine ⟨op1, out_surf, plen + 1, slen, wn, wp, steps_left, false, ?_, hop1_sz, rfl, by omega, hsl⟩
        rw [next_best__loop1]
        simp only [hst_pos, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          next_best__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
        rfl
      · have hle_s : sb.toNat ≤ se.toNat := by omega
        have hle_m : slen.toNat ≤ max_out_surf.toNat := by omega
        have hfit_s : slen.toNat + (se.toNat - sb.toNat) ≤ out_surf.size := by omega
        have ht11 : (if decide (se < sb) then pure true else (do
            let x9 ← raven_sub_u32 se sb
            let x10 ← raven_sub_u32 max_out_surf slen
            pure (decide (x9 > x10)))) = .ok false := by
          have hu : ¬ (se < sb) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
          have hngt : ¬ ((se - sb) > (max_out_surf - slen)) := fun h => by
            have := UInt32.lt_iff_toNat_lt.mp h
            rw [u32_sub_toNat hle_s, u32_sub_toNat hle_m] at this; omega
          simp only [hu, decide_false, Bool.false_eq_true, ↓reduceIte]
          rw [u32_sub_ok hle_s, ebind_ok, u32_sub_ok hle_m, ebind_ok]
          simp only [hngt, decide_false, pure, Except.pure]
        obtain ⟨os1, slen1, k', hloop2, hos1_sz, hslen1_eq⟩ :=
          next_best_loop2_spec surf_bytes se hse_le hsurf.2.1 (se.toNat - sb.toNat) out_surf slen sb rfl hle_s hos_max hfit_s
        have h_stsub : (1 : UInt32).toNat ≤ steps_left.toNat := by omega
        have h_st1 : (steps_left - 1).toNat = steps_left.toNat - 1 := by rw [u32_sub_toNat h_stsub, h1n]
        have hstrict : ((steps_left - 1).toNat : Int) < (steps_left.toNat : Int) := by omega
        by_cases hrem0 : rem = 0
        · have hnot_more : ¬ (steps_left - 1 > 0) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
          have hbody : next_best__loop1_body surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
              plen slen wn wp steps_left fit = .ok (0, none, op1, os1, plen + 1, slen1, wn, wp, steps_left - 1, fit) := by
            unfold next_best__loop1_body; dsimp only
            simp only [hplen_nge, decide_false, Bool.false_eq_true, ↓reduceIte]
            rw [aget_ok_val out_path plen.toNat hplen_lt, ebind_ok, aset_ok_val out_path plen.toNat wn hplen_lt, ebind_ok,
              u32_add_ok h_padd, ebind_ok, aget_ok_val surf_offsets wn.toNat hso1, ebind_ok,
              u32_add_ok h_wadd, ebind_ok, pbind_ok, h_w1, aget_ok_val surf_offsets (wn.toNat + 1) hso2, ebind_ok]
            simp only [show surf_offsets[wn.toNat] = sb from rfl, show surf_offsets[wn.toNat + 1] = se from rfl]
            rw [ht11, ebind_ok]
            simp only [Bool.false_eq_true, ↓reduceIte]
            rw [hloop2, ebind_ok, u32_sub_ok h_stsub, ebind_ok]
            simp only [hnot_more, decide_false, Bool.false_eq_true, ↓reduceIte, pure, Except.pure, op1]
          have hdec : next_best__loop1_m surf_offsets surf_bytes states op1 os1 sc max_out_path max_out_surf
              (plen + 1) slen1 wn wp (steps_left - 1) fit <
              next_best__loop1_m surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
              plen slen wn wp steps_left fit := by
            unfold next_best__loop1_m next_best__loop1_measure; simp only [pure, Except.pure]; omega
          have hstep : next_best__loop1 surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
              plen slen wn wp steps_left fit =
              next_best__loop1 surf_offsets surf_bytes states op1 os1 sc max_out_path max_out_surf
                (plen + 1) slen1 wn wp (steps_left - 1) fit := by
            rw [next_best__loop1]
            simp only [hst_pos, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              next_best__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
              hstrict, hdec, ↓reduceDIte]
            rfl
          obtain ⟨op', os', plen', slen', wn', wp', slr', fit', hok, hop', hos', hpl', hsl'⟩ :=
            ih op1 os1 (plen + 1) slen1 wn wp (steps_left - 1) fit (by omega) (by omega)
              (by omega) (by omega) (by omega) (by omega) (by omega) (fun h => by omega)
          exact ⟨op', os', plen', slen', wn', wp', slr', fit', by rw [hstep, hok], by omega, by omega, by omega, by omega⟩
        · have hmore : steps_left - 1 > 0 := UInt32.lt_iff_toNat_lt.mpr (by omega)
          by_cases hwp_bad : sc.toNat ≤ wp.toNat
          · have hge_sc : wp ≥ sc := UInt32.le_iff_toNat_le.mpr hwp_bad
            have hbody : next_best__loop1_body surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
                plen slen wn wp steps_left fit = .ok (1, none, op1, os1, plen + 1, slen1, wn, wp, steps_left - 1, false) := by
              unfold next_best__loop1_body; dsimp only
              simp only [hplen_nge, decide_false, Bool.false_eq_true, ↓reduceIte]
              rw [aget_ok_val out_path plen.toNat hplen_lt, ebind_ok, aset_ok_val out_path plen.toNat wn hplen_lt, ebind_ok,
                u32_add_ok h_padd, ebind_ok, aget_ok_val surf_offsets wn.toNat hso1, ebind_ok,
                u32_add_ok h_wadd, ebind_ok, pbind_ok, h_w1, aget_ok_val surf_offsets (wn.toNat + 1) hso2, ebind_ok]
              simp only [show surf_offsets[wn.toNat] = sb from rfl, show surf_offsets[wn.toNat + 1] = se from rfl]
              rw [ht11, ebind_ok]
              simp only [Bool.false_eq_true, ↓reduceIte]
              rw [hloop2, ebind_ok, u32_sub_ok h_stsub, ebind_ok]
              simp only [hmore, hge_sc, decide_true, ↓reduceIte, pure, Except.pure, op1]
            refine ⟨op1, os1, plen + 1, slen1, wn, wp, steps_left - 1, false, ?_, hop1_sz, hos1_sz, by omega, by omega⟩
            rw [next_best__loop1]
            simp only [hst_pos, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              next_best__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
            rfl
          · have hwp_lt : wp.toNat < sc.toNat := by omega
            have hwp_b : wp.toNat < states.size := by omega
            have hnge_sc : ¬ (wp ≥ sc) := fun h => by have := UInt32.le_iff_toNat_le.mp h; omega
            let st := states[wp.toNat]
            have hst_nd : st.node_id.toNat < n := hstates_ok wp.toNat hwp_lt hwp_b
            have hbody : next_best__loop1_body surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
                plen slen wn wp steps_left fit = .ok (0, none, op1, os1, plen + 1, slen1, st.node_id, st.parent, steps_left - 1, fit) := by
              unfold next_best__loop1_body; dsimp only
              simp only [hplen_nge, decide_false, Bool.false_eq_true, ↓reduceIte]
              rw [aget_ok_val out_path plen.toNat hplen_lt, ebind_ok, aset_ok_val out_path plen.toNat wn hplen_lt, ebind_ok,
                u32_add_ok h_padd, ebind_ok, aget_ok_val surf_offsets wn.toNat hso1, ebind_ok,
                u32_add_ok h_wadd, ebind_ok, pbind_ok, h_w1, aget_ok_val surf_offsets (wn.toNat + 1) hso2, ebind_ok]
              simp only [show surf_offsets[wn.toNat] = sb from rfl, show surf_offsets[wn.toNat + 1] = se from rfl]
              rw [ht11, ebind_ok]
              simp only [Bool.false_eq_true, ↓reduceIte]
              rw [hloop2, ebind_ok, u32_sub_ok h_stsub, ebind_ok]
              simp only [hmore, decide_true, ↓reduceIte, hnge_sc, decide_false, Bool.false_eq_true]
              rw [aget_ok_val states wp.toNat hwp_b, ebind_ok]
              rfl
            have hdec : next_best__loop1_m surf_offsets surf_bytes states op1 os1 sc max_out_path max_out_surf
                (plen + 1) slen1 st.node_id st.parent (steps_left - 1) fit <
                next_best__loop1_m surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
                plen slen wn wp steps_left fit := by
              unfold next_best__loop1_m next_best__loop1_measure; simp only [pure, Except.pure]; omega
            have hstep : next_best__loop1 surf_offsets surf_bytes states out_path out_surf sc max_out_path max_out_surf
                plen slen wn wp steps_left fit =
                next_best__loop1 surf_offsets surf_bytes states op1 os1 sc max_out_path max_out_surf
                  (plen + 1) slen1 st.node_id st.parent (steps_left - 1) fit := by
              rw [next_best__loop1]
              simp only [hst_pos, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
                next_best__loop1_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
                hstrict, hdec, ↓reduceDIte]
              rfl
            obtain ⟨op', os', plen', slen', wn', wp', slr', fit', hok, hop', hos', hpl', hsl'⟩ :=
              ih op1 os1 (plen + 1) slen1 st.node_id st.parent (steps_left - 1) fit (by omega) (by omega)
                (by omega) (by omega) (by omega) (by omega) (by omega) (fun _ => hst_nd)
            exact ⟨op', os', plen', slen', wn', wp', slr', fit', by rw [hstep, hok], by omega, by omega, by omega, by omega⟩

private theorem next_best_loop3_done (filter_prefix out_surf : Array UInt8) (pref_len : UInt32)
    (pref_ok : Bool) (bi : UInt32) (h : ¬ (bi < pref_len)) :
    next_best__loop3 filter_prefix out_surf pref_len pref_ok bi = .ok (none, pref_ok, bi) := by
  rw [next_best__loop3]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem next_best_loop3_spec (filter_prefix out_surf : Array UInt8) (pref_len : UInt32)
    (hpl_eq : pref_len.toNat = filter_prefix.size)
    (hpl_max : filter_prefix.size ≤ MAX_CAND_BYTES.toNat)
    (hpl_os : pref_len.toNat ≤ out_surf.size) :
    ∀ (rem : Nat) (bi : UInt32), pref_len.toNat - bi.toNat = rem → bi.toNat ≤ pref_len.toNat →
      ∃ (ok' : Bool) (bi' : UInt32),
        next_best__loop3 filter_prefix out_surf pref_len true bi = .ok (none, ok', bi') ∧
        (ok' = true ↔ ∀ (j : Nat), bi.toNat ≤ j → (h1 : j < filter_prefix.size) → (h2 : j < out_surf.size) →
          out_surf[j]'h2 = filter_prefix[j]'h1) := by
  intro rem
  induction rem with
  | zero =>
    intro bi hrem hle
    have hge : ¬ (bi < pref_len) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨true, bi, next_best_loop3_done filter_prefix out_surf pref_len true bi hge, ?_⟩
    exact ⟨fun _ j hj1 hj2 _ => by omega, fun _ => rfl⟩
  | succ rem ih =>
    intro bi hrem hle
    have hmaxc : MAX_CAND_BYTES.toNat = 1024 := rfl
    have h1n : (1 : UInt32).toNat = 1 := rfl
    have hlt : bi.toNat < pref_len.toNat := by omega
    have hbi : bi < pref_len := UInt32.lt_iff_toNat_lt.mpr hlt
    have h1 : bi.toNat < filter_prefix.size := by omega
    have h2 : bi.toNat < out_surf.size := by omega
    have h_badd : bi.toNat + (1 : UInt32).toNat < 4294967296 := by rw [h1n]; omega
    have h_b1 : (bi + 1).toNat = bi.toNat + 1 := by rw [u32_add_toNat h_badd, h1n]
    have hnonneg : ¬ ((pref_len.toNat : Int) - (bi.toNat : Int) < 0) := by omega
    have hstrict : ((pref_len.toNat : Int) - ((bi + 1).toNat : Int) < (pref_len.toNat : Int) - (bi.toNat : Int)) := by
      rw [h_b1]; omega
    by_cases hne : out_surf[bi.toNat]'h2 ≠ filter_prefix[bi.toNat]'h1
    · have hbody : next_best__loop3_body filter_prefix out_surf pref_len true bi = .ok (1, none, false, bi) := by
        unfold next_best__loop3_body; dsimp only
        rw [aget_ok_val out_surf bi.toNat h2, ebind_ok, aget_ok_val filter_prefix bi.toNat h1, ebind_ok, pbind_ok]
        simp only [decide_eq_true hne, ↓reduceIte, pure, Except.pure]
      refine ⟨false, bi, ?_, ?_⟩
      · rw [next_best__loop3]
        simp only [hbi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          next_best__loop3_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
        rfl
      · constructor
        · intro h; cases h
        · intro hall; exact absurd (hall bi.toNat (Nat.le_refl _) h1 h2) hne
    · have heq : out_surf[bi.toNat]'h2 = filter_prefix[bi.toNat]'h1 := Classical.byContradiction hne
      have hbody : next_best__loop3_body filter_prefix out_surf pref_len true bi = .ok (0, none, true, bi + 1) := by
        unfold next_best__loop3_body; dsimp only
        rw [aget_ok_val out_surf bi.toNat h2, ebind_ok, aget_ok_val filter_prefix bi.toNat h1, ebind_ok, pbind_ok]
        have hdf : decide (out_surf[bi.toNat]'h2 ≠ filter_prefix[bi.toNat]'h1) = false := by simp [heq]
        simp only [hdf, Bool.false_eq_true, ↓reduceIte, u32_add_ok h_badd, ebind_ok, pure, Except.pure]
      have hdec : next_best__loop3_m filter_prefix out_surf pref_len true (bi + 1) <
                  next_best__loop3_m filter_prefix out_surf pref_len true bi := by
        unfold next_best__loop3_m next_best__loop3_measure; simp only [pure, Except.pure]; rw [h_b1]; omega
      have hstep : next_best__loop3 filter_prefix out_surf pref_len true bi =
          next_best__loop3 filter_prefix out_surf pref_len true (bi + 1) := by
        rw [next_best__loop3]
        simp only [hbi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          next_best__loop3_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨ok', bi', hok, hiff⟩ := ih (bi + 1) (by omega) (by omega)
      refine ⟨ok', bi', by rw [hstep, hok], ?_⟩
      rw [hiff]
      constructor
      · intro hall j hj1 h1' h2'
        by_cases hjb : j = bi.toNat
        · subst hjb; exact heq
        · exact hall j (by omega) h1' h2'
      · intro hall j hj1 h1' h2'; exact hall j (by omega) h1' h2'

private theorem next_best_loop5_done (seen_bytes out_surf : Array UInt8) (slen ob : UInt32)
    (same : Bool) (bi : UInt32) (h : ¬ (bi < slen)) :
    next_best__loop5 seen_bytes out_surf slen ob same bi = .ok (none, same, bi) := by
  rw [next_best__loop5]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem next_best_loop5_spec (seen_bytes out_surf : Array UInt8) (slen ob : UInt32)
    (hsl_os : slen.toNat ≤ out_surf.size)
    (hob_sb : ob.toNat + slen.toNat ≤ seen_bytes.size)
    (hsb_max : seen_bytes.size ≤ MAX_SURF_BYTES.toNat) :
    ∀ (rem : Nat) (bi : UInt32), slen.toNat - bi.toNat = rem → bi.toNat ≤ slen.toNat →
      ∃ (same' : Bool) (bi' : UInt32),
        next_best__loop5 seen_bytes out_surf slen ob true bi = .ok (none, same', bi') ∧
        (same' = true ↔ ∀ (j : Nat), bi.toNat ≤ j → j < slen.toNat →
          ∀ (h1 : j < out_surf.size) (h2 : ob.toNat + j < seen_bytes.size),
            out_surf[j]'h1 = seen_bytes[ob.toNat + j]'h2) := by
  intro rem
  induction rem with
  | zero =>
    intro bi hrem hle
    have hge : ¬ (bi < slen) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨true, bi, next_best_loop5_done seen_bytes out_surf slen ob true bi hge, ?_⟩
    exact ⟨fun _ j hj1 hj2 _ _ => by omega, fun _ => rfl⟩
  | succ rem ih =>
    intro bi hrem hle
    have hmaxs : MAX_SURF_BYTES.toNat = 1048576 := rfl
    have h1n : (1 : UInt32).toNat = 1 := rfl
    have hlt : bi.toNat < slen.toNat := by omega
    have hbi : bi < slen := UInt32.lt_iff_toNat_lt.mpr hlt
    have h1 : bi.toNat < out_surf.size := by omega
    have h2 : ob.toNat + bi.toNat < seen_bytes.size := by omega
    have h_oadd : ob.toNat + bi.toNat < 4294967296 := by omega
    have h_oto : (ob + bi).toNat = ob.toNat + bi.toNat := u32_add_toNat h_oadd
    have h_badd : bi.toNat + (1 : UInt32).toNat < 4294967296 := by rw [h1n]; omega
    have h_b1 : (bi + 1).toNat = bi.toNat + 1 := by rw [u32_add_toNat h_badd, h1n]
    have hnonneg : ¬ ((slen.toNat : Int) - (bi.toNat : Int) < 0) := by omega
    have hstrict : ((slen.toNat : Int) - ((bi + 1).toNat : Int) < (slen.toNat : Int) - (bi.toNat : Int)) := by
      rw [h_b1]; omega
    by_cases hne : out_surf[bi.toNat]'h1 ≠ seen_bytes[ob.toNat + bi.toNat]'h2
    · have hbody : next_best__loop5_body seen_bytes out_surf slen ob true bi = .ok (1, none, false, bi) := by
        unfold next_best__loop5_body; dsimp only
        rw [aget_ok_val out_surf bi.toNat h1, ebind_ok, u32_add_ok h_oadd, ebind_ok, pbind_ok,
          h_oto, aget_ok_val seen_bytes (ob.toNat + bi.toNat) h2, ebind_ok, pbind_ok]
        simp only [decide_eq_true hne, ↓reduceIte, pure, Except.pure]
      refine ⟨false, bi, ?_, ?_⟩
      · rw [next_best__loop5]
        simp only [hbi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          next_best__loop5_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
        rfl
      · constructor
        · intro h; cases h
        · intro hall; exact absurd (hall bi.toNat (Nat.le_refl _) hlt h1 h2) hne
    · have heq : out_surf[bi.toNat]'h1 = seen_bytes[ob.toNat + bi.toNat]'h2 := Classical.byContradiction hne
      have hbody : next_best__loop5_body seen_bytes out_surf slen ob true bi = .ok (0, none, true, bi + 1) := by
        unfold next_best__loop5_body; dsimp only
        rw [aget_ok_val out_surf bi.toNat h1, ebind_ok, u32_add_ok h_oadd, ebind_ok, pbind_ok,
          h_oto, aget_ok_val seen_bytes (ob.toNat + bi.toNat) h2, ebind_ok, pbind_ok]
        have hdf : decide (out_surf[bi.toNat]'h1 ≠ seen_bytes[ob.toNat + bi.toNat]'h2) = false := by simp [heq]
        simp only [hdf, Bool.false_eq_true, ↓reduceIte, u32_add_ok h_badd, ebind_ok, pure, Except.pure]
      have hdec : next_best__loop5_m seen_bytes out_surf slen ob true (bi + 1) <
                  next_best__loop5_m seen_bytes out_surf slen ob true bi := by
        unfold next_best__loop5_m next_best__loop5_measure; simp only [pure, Except.pure]; rw [h_b1]; omega
      have hstep : next_best__loop5 seen_bytes out_surf slen ob true bi =
          next_best__loop5 seen_bytes out_surf slen ob true (bi + 1) := by
        rw [next_best__loop5]
        simp only [hbi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          next_best__loop5_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨same', bi', hok, hiff⟩ := ih (bi + 1) (by omega) (by omega)
      refine ⟨same', bi', by rw [hstep, hok], ?_⟩
      rw [hiff]
      constructor
      · intro hall j hj1 hj2 h1' h2'
        by_cases hjb : j = bi.toNat
        · subst hjb; exact heq
        · exact hall j (by omega) hj2 h1' h2'
      · intro hall j hj1 hj2 h1' h2'; exact hall j (by omega) hj2 h1' h2'

private theorem next_best_loop4_done (seen_offsets : Array UInt32) (seen_bytes : Array UInt8)
    (seen_count : UInt32) (out_surf : Array UInt8) (slen : UInt32) (dup : Bool) (si : UInt32)
    (h : ¬ (si < seen_count)) :
    next_best__loop4 seen_offsets seen_bytes seen_count out_surf slen dup si = .ok (none, dup, si) := by
  rw [next_best__loop4]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem next_best_loop4_spec (seen_offsets : Array UInt32) (seen_bytes : Array UInt8)
    (seen_count : UInt32) (out_surf : Array UInt8) (slen : UInt32)
    (hseen : SeenTableValid seen_offsets seen_bytes seen_count)
    (hsl_os : slen.toNat ≤ out_surf.size) :
    ∀ (rem : Nat) (si : UInt32), seen_count.toNat - si.toNat = rem → si.toNat ≤ seen_count.toNat →
      ∃ (dup' : Bool) (si' : UInt32),
        next_best__loop4 seen_offsets seen_bytes seen_count out_surf slen false si = .ok (none, dup', si') ∧
        (dup' = false ↔ ∀ (s : Nat), si.toNat ≤ s → s < seen_count.toNat →
          ∀ (hs1 : s < seen_offsets.size) (hs2 : s + 1 < seen_offsets.size),
            ¬ SurfaceEq out_surf slen.toNat seen_bytes (seen_offsets[s]'hs1).toNat (seen_offsets[s + 1]'hs2).toNat) := by
  intro rem
  induction rem with
  | zero =>
    intro si hrem hle
    have hge : ¬ (si < seen_count) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    refine ⟨false, si, next_best_loop4_done seen_offsets seen_bytes seen_count out_surf slen false si hge, ?_⟩
    exact ⟨fun _ s hs1 hs2 _ _ => by omega, fun _ => rfl⟩
  | succ rem ih =>
    intro si hrem hle
    have hmaxseen : MAX_SEEN.toNat = 64 := rfl
    have h1n : (1 : UInt32).toNat = 1 := rfl
    have hlt : si.toNat < seen_count.toNat := by omega
    have hsi : si < seen_count := UInt32.lt_iff_toNat_lt.mpr hlt
    have ⟨hseen_max, hseen_off, hseen_sb, hseen_bd⟩ := hseen
    have h_sadd : si.toNat + (1 : UInt32).toNat < 4294967296 := by rw [h1n]; omega
    have h_s1 : (si + 1).toNat = si.toNat + 1 := by rw [u32_add_toNat h_sadd, h1n]
    have hs1 : si.toNat < seen_offsets.size := by omega
    have hs2 : si.toNat + 1 < seen_offsets.size := by omega
    let ob := seen_offsets[si.toNat]
    let oe := seen_offsets[si.toNat + 1]
    have hob_le : ob.toNat ≤ seen_bytes.size := hseen_bd si.toNat (by omega) hs1
    have hoe_le : oe.toNat ≤ seen_bytes.size := hseen_bd (si.toNat + 1) (by omega) hs2
    have hnonneg : ¬ ((seen_count.toNat : Int) - (si.toNat : Int) < 0) := by omega
    have hstrict : ((seen_count.toNat : Int) - ((si + 1).toNat : Int) < (seen_count.toNat : Int) - (si.toNat : Int)) := by
      rw [h_s1]; omega
    by_cases hlen_match : ob.toNat ≤ oe.toNat ∧ oe.toNat - ob.toNat = slen.toNat
    · have hge_o : oe ≥ ob := UInt32.le_iff_toNat_le.mpr hlen_match.1
      have hsub_eq : oe - ob = slen := u32_eq (by rw [u32_sub_toNat hlen_match.1]; exact hlen_match.2)
      have ht28 : (if decide (oe ≥ ob) then (do let x27 ← raven_sub_u32 oe ob; pure (decide (x27 = slen))) else pure false) = .ok true := by
        simp only [hge_o, decide_true, ↓reduceIte]
        rw [u32_sub_ok hlen_match.1, ebind_ok]; simp only [hsub_eq, decide_true, pure, Except.pure]
      obtain ⟨same', bi', hloop5, hiff5⟩ :=
        next_best_loop5_spec seen_bytes out_surf slen ob hsl_os (by omega) hseen_sb slen.toNat 0 (by simp) (by simp)
      cases hsm : same'
      · have hbody : next_best__loop4_body seen_offsets seen_bytes seen_count out_surf slen false si =
            .ok (0, none, false, si + 1) := by
          unfold next_best__loop4_body; dsimp only
          rw [aget_ok_val seen_offsets si.toNat hs1, ebind_ok, u32_add_ok h_sadd, ebind_ok, pbind_ok,
            h_s1, aget_ok_val seen_offsets (si.toNat + 1) hs2, ebind_ok]
          simp only [show seen_offsets[si.toNat] = ob from rfl, show seen_offsets[si.toNat + 1] = oe from rfl]
          rw [ht28, ebind_ok]
          simp only [↓reduceIte]
          rw [hsm] at hloop5
          rw [hloop5, ebind_ok]
          simp only [Bool.false_eq_true, ↓reduceIte, ebind_ok, pure, Except.pure]
        have hdec : next_best__loop4_m seen_offsets seen_bytes seen_count out_surf slen false (si + 1) <
                    next_best__loop4_m seen_offsets seen_bytes seen_count out_surf slen false si := by
          unfold next_best__loop4_m next_best__loop4_measure; simp only [pure, Except.pure]; rw [h_s1]; omega
        have hstep : next_best__loop4 seen_offsets seen_bytes seen_count out_surf slen false si =
            next_best__loop4 seen_offsets seen_bytes seen_count out_surf slen false (si + 1) := by
          rw [next_best__loop4]
          simp only [hsi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            next_best__loop4_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
            hstrict, hdec, ↓reduceDIte]
          rfl
        obtain ⟨dup', si', hok, hiff⟩ := ih (si + 1) (by omega) (by omega)
        refine ⟨dup', si', by rw [hstep, hok], ?_⟩
        rw [hiff]
        constructor
        · intro hall s hlo hhi hs1' hs2'
          by_cases hse_i : s = si.toNat
          · subst hse_i
            intro hseq
            have htrue : same' = true := hiff5.mpr (fun j _ hj h1 h2 => hseq.2.2 j hj h1 h2)
            rw [hsm] at htrue; cases htrue
          · exact hall s (by omega) hhi hs1' hs2'
        · intro hall s hlo hhi hs1' hs2'; exact hall s (by omega) hhi hs1' hs2'
      · have hbody : next_best__loop4_body seen_offsets seen_bytes seen_count out_surf slen false si =
            .ok (1, none, true, si) := by
          unfold next_best__loop4_body; dsimp only
          rw [aget_ok_val seen_offsets si.toNat hs1, ebind_ok, u32_add_ok h_sadd, ebind_ok, pbind_ok,
            h_s1, aget_ok_val seen_offsets (si.toNat + 1) hs2, ebind_ok]
          simp only [show seen_offsets[si.toNat] = ob from rfl, show seen_offsets[si.toNat + 1] = oe from rfl]
          rw [ht28, ebind_ok]
          simp only [↓reduceIte]
          rw [hsm] at hloop5
          rw [hloop5, ebind_ok]
          simp only [↓reduceIte, pure, Except.pure]
        refine ⟨true, si, ?_, ?_⟩
        · rw [next_best__loop4]
          simp only [hsi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
            next_best__loop4_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
          rfl
        · constructor
          · intro h; cases h
          · intro hall
            have hseq : SurfaceEq out_surf slen.toNat seen_bytes ob.toNat oe.toNat :=
              ⟨hlen_match.1, hlen_match.2, fun j hj h1 h2 => (hiff5.mp hsm) j (Nat.zero_le _) hj h1 h2⟩
            exact absurd hseq (hall si.toNat (Nat.le_refl _) hlt hs1 hs2)
    · have ht28 : (if decide (oe ≥ ob) then (do let x27 ← raven_sub_u32 oe ob; pure (decide (x27 = slen))) else pure false) = .ok false := by
        by_cases hle_o : ob.toNat ≤ oe.toNat
        · have hge_o : oe ≥ ob := UInt32.le_iff_toNat_le.mpr hle_o
          have hne_o : ¬ (oe - ob = slen) := fun h => by
            have := congrArg UInt32.toNat h; rw [u32_sub_toNat hle_o] at this; exact hlen_match ⟨hle_o, this⟩
          simp only [hge_o, decide_true, ↓reduceIte]
          rw [u32_sub_ok hle_o, ebind_ok]; simp only [hne_o, decide_false, pure, Except.pure]
        · have hnge_o : ¬ (oe ≥ ob) := fun h => hle_o (UInt32.le_iff_toNat_le.mp h)
          simp only [hnge_o, decide_false, Bool.false_eq_true, ↓reduceIte, pure, Except.pure]
      have hbody : next_best__loop4_body seen_offsets seen_bytes seen_count out_surf slen false si =
          .ok (0, none, false, si + 1) := by
        unfold next_best__loop4_body; dsimp only
        rw [aget_ok_val seen_offsets si.toNat hs1, ebind_ok, u32_add_ok h_sadd, ebind_ok, pbind_ok,
          h_s1, aget_ok_val seen_offsets (si.toNat + 1) hs2, ebind_ok]
        simp only [show seen_offsets[si.toNat] = ob from rfl, show seen_offsets[si.toNat + 1] = oe from rfl]
        rw [ht28, ebind_ok]
        simp only [Bool.false_eq_true, ↓reduceIte, ebind_ok, pure, Except.pure]
      have hdec : next_best__loop4_m seen_offsets seen_bytes seen_count out_surf slen false (si + 1) <
                  next_best__loop4_m seen_offsets seen_bytes seen_count out_surf slen false si := by
        unfold next_best__loop4_m next_best__loop4_measure; simp only [pure, Except.pure]; rw [h_s1]; omega
      have hstep : next_best__loop4 seen_offsets seen_bytes seen_count out_surf slen false si =
          next_best__loop4 seen_offsets seen_bytes seen_count out_surf slen false (si + 1) := by
        rw [next_best__loop4]
        simp only [hsi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          next_best__loop4_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
        rfl
      obtain ⟨dup', si', hok, hiff⟩ := ih (si + 1) (by omega) (by omega)
      refine ⟨dup', si', by rw [hstep, hok], ?_⟩
      rw [hiff]
      constructor
      · intro hall s hlo hhi hs1' hs2'
        by_cases hse_i : s = si.toNat
        · subst hse_i; intro hseq; exact hlen_match ⟨hseq.1, hseq.2.1⟩
        · exact hall s (by omega) hhi hs1' hs2'
      · intro hall s hlo hhi hs1' hs2'; exact hall s (by omega) hhi hs1' hs2'

private theorem next_best_loop6_done (nodes : Array Node) (conns : Array Int16) (pos_count : UInt32)
    (fwd_cost : Array Int32) (heap : Array Heap_Entry) (hsz max_heap : UInt32)
    (cur : Heap_Entry) (u : Node) (my_state l_end l : UInt32) (h : ¬ (l < l_end)) :
    next_best__loop6 nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l =
      .ok (none, heap, hsz, l) := by
  rw [next_best__loop6]; simp only [h, decide_false, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem next_best_loop6_spec (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (best_cost : Int32)
    (max_heap : UInt32) (cur : Heap_Entry) (u : Node) (my_state l_end : UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size)
    (hfeas : FeasibleSpec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost)
    (hcur_id : cur.node_id.toNat < nodes.size)
    (hu_eq : u = nodes[cur.node_id.toNat]'hcur_id)
    (hu_nz : u.start ≠ 0)
    (hcur_dep_lo : 1 ≤ cur.depth.toNat) (hcur_dep_hi : cur.depth.toNat < MAX_READING.toNat)
    (hcur_glo : (0 : Int) ≤ cur.g_cost.toInt)
    (hcur_ghi : cur.g_cost.toInt ≤ ((cur.depth.toNat * 2 : Nat) : Int) * 32767)
    (hcur_f : cur.f_cost.toInt = (fwd_cost[cur.node_id.toNat]'(by rw [hfc.1]; exact hcur_id)).toInt + cur.g_cost.toInt)
    (hs1 : u.start.toNat < end_offsets.size) (hs2 : u.start.toNat + 1 < end_offsets.size)
    (hlend_eq : l_end = end_offsets[u.start.toNat + 1]'hs2) :
    ∀ (rem : Nat) (heap : Array Heap_Entry) (hsz l : UInt32),
      l_end.toNat - l.toNat = rem →
      (end_offsets[u.start.toNat]'hs1).toNat ≤ l.toNat → l.toNat ≤ l_end.toNat →
      heap.size ≤ MAX_HEAP.toNat → max_heap.toNat = heap.size →
      hsz.toNat ≤ heap.size → HeapOrd heap hsz.toNat →
      (∀ (i : Nat), i < hsz.toNat → ∀ (hi : i < heap.size), EntryInv nodes fwd_cost (heap[i]'hi) cur.f_cost.toInt) →
      ∃ (heap' : Array Heap_Entry) (hsz' l' : UInt32),
        next_best__loop6 nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l =
          .ok (none, heap', hsz', l') ∧
        heap'.size = heap.size ∧
        hsz'.toNat ≤ heap'.size ∧
        HeapOrd heap' hsz'.toNat ∧
        (∀ (i : Nat), i < hsz'.toNat → ∀ (hi : i < heap'.size), EntryInv nodes fwd_cost (heap'[i]'hi) cur.f_cost.toInt) := by
  intro rem
  induction rem with
  | zero =>
    intro heap hsz l hrem _ _ _ _ hhsz hord hent
    have hge : ¬ (l < l_end) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
    exact ⟨heap, hsz, l,
      next_best_loop6_done nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l hge,
      rfl, hhsz, hord, hent⟩
  | succ rem ih =>
    intro heap hsz l hrem hl_ge hl_le hcap hmh hhsz hord hent
    have ⟨hnsz, hrl_le, hpc, _, _, hcsz, _, heosz, hcbounds, _, heob, _, hnd_props⟩ := hb
    have hlend_ns : l_end.toNat ≤ nodes.size := by rw [hlend_eq]; exact heob (u.start.toNat + 1) hs2
    have hlt : l.toNat < l_end.toNat := by omega
    have hl : l < l_end := UInt32.lt_iff_toNat_lt.mpr hlt
    have hlb : l.toNat < nodes.size := by omega
    have hlcb : l.toNat < fwd_cost.size := by rw [hfc.1]; exact hlb
    have hmaxn : MAX_NODES.toNat = 4096 := rfl
    have hmaxr : MAX_READING.toNat = 64 := rfl
    have hmaxw : MAX_WORD_COST.toNat = 32767 := rfl
    have h1n : (1 : UInt32).toNat = 1 := rfl
    have h1n16 : (1 : UInt16).toNat = 1 := rfl
    have h_ladd : l.toNat + (1 : UInt32).toNat < 4294967296 := by rw [h1n]; omega
    have h_l1 : (l + 1).toNat = l.toNat + 1 := by rw [u32_add_toNat h_ladd, h1n]
    have hnonneg : ¬ ((l_end.toNat : Int) - (l.toNat : Int) < 0) := by omega
    have hstrict : ((l_end.toNat : Int) - ((l + 1).toNat : Int) < (l_end.toNat : Int) - (l.toNat : Int)) := by
      rw [h_l1]; omega
    let lc := fwd_cost[l.toNat]
    have hlc_b : (0 : Int) ≤ lc.toInt ∧ lc.toInt ≤ INF_COST.toInt := hfc.2 l.toNat hlcb
    have hinf_eq : (1000000000 : Int32) = INF_COST := rfl
    have hinf : INF_COST.toInt = 1000000000 := by decide
    by_cases hcond : lc < (1000000000 : Int32) ∧ hsz < max_heap
    · obtain ⟨hlc_lt, hhsz_lt⟩ := hcond
      have hlc_int : lc.toInt < INF_COST.toInt := by rw [← hinf_eq]; exact Int32.lt_iff_toInt_lt.mp hlc_lt
      have hhsz_nat : hsz.toNat < heap.size := by have := UInt32.lt_iff_toNat_lt.mp hhsz_lt; omega
      let ln := nodes[l.toNat]
      have hlnp := hnd_props l.toNat hlb
      have hup := hnd_props cur.node_id.toNat hcur_id
      have hu_lid : u.lid.toNat < pos_count.toNat := by rw [hu_eq]; exact hup.2.2.1
      have hu_wc : u.wcost.toNat ≤ 32767 := by rw [hu_eq]; have := hup.2.2.2.2.1; omega
      obtain ⟨cval, hclook, hcspec⟩ := conn_i32_ok conns pos_count ln.rid u.lid hcsz hlnp.2.2.2.1 hu_lid hpc
      have hc_b : (0 : Int) ≤ cval.toInt ∧ cval.toInt ≤ 32767 := by
        have hidx := conn_idx_lt ln.rid u.lid pos_count hlnp.2.2.2.1 hu_lid hpc
        have hcb := hcbounds (ln.rid.toNat * pos_count.toNat + u.lid.toNat) (by omega)
        have : MAX_CONN_COST.toInt = 32767 := by decide
        have hse : specConn conns pos_count.toNat ln.rid u.lid =
            (conns[ln.rid.toNat * pos_count.toNat + u.lid.toNat]'(by omega)).toInt := by
          unfold specConn; simp [show ln.rid.toNat * pos_count.toNat + u.lid.toNat < conns.size by omega]
        rw [hcspec, hse]; omega
      have hc32 : (raven_ofint_i32 cval.toInt).toInt = cval.toInt := i32_ofInt_toInt (by omega) (by omega)
      have hw32 : (raven_ofint_i32 (u.wcost.toNat : Int)).toInt = (u.wcost.toNat : Int) :=
        i32_ofInt_toInt (by omega) (by omega)
      have ha1 := i32_add_ok (a := cur.g_cost) (b := raven_ofint_i32 (u.wcost.toNat : Int))
        (by rw [hw32]; omega) (by rw [hw32]; omega)
      let g1 := cur.g_cost + raven_ofint_i32 (u.wcost.toNat : Int)
      have hg1_int : g1.toInt = cur.g_cost.toInt + (u.wcost.toNat : Int) := by
        show (cur.g_cost + raven_ofint_i32 (u.wcost.toNat : Int)).toInt = _; rw [ha1.2, hw32]
      have ha2 := i32_add_ok (a := g1) (b := raven_ofint_i32 cval.toInt)
        (by rw [hg1_int, hc32]; omega) (by rw [hg1_int, hc32]; omega)
      let new_g := g1 + raven_ofint_i32 cval.toInt
      have hng_int : new_g.toInt = cur.g_cost.toInt + (u.wcost.toNat : Int) + cval.toInt := by
        show (g1 + raven_ofint_i32 cval.toInt).toInt = _; rw [ha2.2, hg1_int, hc32]
      have ha3 := i32_add_ok (a := lc) (b := new_g) (by rw [hng_int]; omega) (by rw [hng_int]; omega)
      let new_f := lc + new_g
      have hnf_int : new_f.toInt = lc.toInt + new_g.toInt := by show (lc + new_g).toInt = _; rw [ha3.2]
      have h_dadd : cur.depth.toNat + (1 : UInt16).toNat < 65536 := by rw [h1n16]; omega
      have h_d1 : (cur.depth + 1).toNat = cur.depth.toNat + 1 := by rw [u16_add_toNat h_dadd, h1n16]
      -- Consistency of heuristic from FeasibleSpec: cur.f_cost ≤ new_f!
      have hconsistent : cur.f_cost.toInt ≤ new_f.toInt := by
        have hrl_nz : reading_len ≠ 0 := by
          intro h0; have : reading_len.toNat = 0 := by rw [h0]; rfl
          have := hup.1; have := hup.2.1; omega
        unfold FeasibleSpec at hfeas; simp only [hrl_nz, ↓reduceIte] at hfeas
        have hu_end_lo : 1 ≤ (nodes[cur.node_id.toNat]'hcur_id).u_end.toNat := by have := hup.1; omega
        have hu_end_hi : (nodes[cur.node_id.toNat]'hcur_id).u_end.toNat ≤ reading_len.toNat := hup.2.1
        have hbk := hup.2.2.2.2.2 (by omega) (by omega)
        have hfn := hfeas.1 (nodes[cur.node_id.toNat]'hcur_id).u_end.toNat hu_end_lo hu_end_hi (by omega) (by omega)
          cur.node_id.toNat hbk.1 hbk.2 hcur_id (by rw [hfc.1]; exact hcur_id)
        have hst_nz' : (nodes[cur.node_id.toNat]'hcur_id).start ≠ 0 := by rw [← hu_eq]; exact hu_nz
        simp only [hst_nz', ↓reduceIte] at hfn
        have hst_nat : (nodes[cur.node_id.toNat]'hcur_id).start.toNat = u.start.toNat := by rw [← hu_eq]
        have hs1' : (nodes[cur.node_id.toNat]'hcur_id).start.toNat < end_offsets.size := by omega
        have hs2' : (nodes[cur.node_id.toNat]'hcur_id).start.toNat + 1 < end_offsets.size := by omega
        have hstep := hfn hs1' hs2' l.toNat
          (by rw [getElem_congr end_offsets hst_nat hs1' hs1]; exact hl_ge)
          (by rw [getElem_congr end_offsets (by omega) hs2' hs2, ← hlend_eq]; exact hlt) hlb hlcb hlc_int
        change (fwd_cost[cur.node_id.toNat]'(by rw [hfc.1]; exact hcur_id)).toInt ≤
          lc.toInt + specConn conns pos_count.toNat ln.rid (nodes[cur.node_id.toNat]'hcur_id).lid +
          ((nodes[cur.node_id.toNat]'hcur_id).wcost.toNat : Int) at hstep
        rw [← hu_eq, ← hcspec] at hstep
        omega
      let new_ent : Heap_Entry := {
        f_cost := new_f, g_cost := new_g, node_id := l, parent := my_state, depth := cur.depth + 1
      }
      have hnew_inv : EntryInv nodes fwd_cost new_ent cur.f_cost.toInt :=
        ⟨hlb, hlcb, by simp [new_ent, h_d1], by simp [new_ent, h_d1]; omega,
         by simp [new_ent]; omega, by simp [new_ent, h_d1]; omega, hlc_int,
         by simp [new_ent, hnf_int, lc], hconsistent⟩
      obtain ⟨hsz1, heap1, hpush, hheap1_sz, hpush_lt, _⟩ := heap_push_perm heap hsz new_ent hcap hord
      obtain ⟨hhsz1_eq, hord1, hcnt1⟩ := hpush_lt hhsz_nat
      have hent1 : ∀ (i : Nat), i < hsz1.toNat → ∀ (hi : i < heap1.size),
          EntryInv nodes fwd_cost (heap1[i]'hi) cur.f_cost.toInt := by
        intro i hilt hi
        have hpos : countIn heap1 (hsz.toNat + 1) (heap1[i]'hi) > 0 :=
          countIn_pos_of_lt heap1 (hsz.toNat + 1) i (by omega) hi
        rw [hcnt1 (heap1[i]'hi)] at hpos
        by_cases heq : new_ent = heap1[i]'hi
        · rw [← heq]; exact hnew_inv
        · simp only [heq, ↓reduceIte] at hpos
          obtain ⟨j, hjlt, hj, hjeq⟩ := exists_of_countIn_pos heap hsz.toNat (heap1[i]'hi) (by omega)
          rw [← hjeq]; exact hent j hjlt hj
      have hbody : next_best__loop6_body nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l =
          .ok (0, none, heap1, hsz1, l + 1) := by
        unfold next_best__loop6_body; dsimp only
        rw [aget_ok_val fwd_cost l.toNat hlcb, ebind_ok]
        simp only [show fwd_cost[l.toNat] = lc from rfl, hlc_lt, hhsz_lt, decide_true, Bool.and_self, ↓reduceIte]
        rw [aget_ok_val nodes l.toNat hlb, ebind_ok]
        simp only [show nodes[l.toNat] = ln from rfl]
        rw [hclook, ebind_ok, ha1.1, ebind_ok,
          show cur.g_cost + raven_ofint_i32 (u.wcost.toNat : Int) = g1 from rfl,
          ha2.1, ebind_ok, show g1 + raven_ofint_i32 cval.toInt = new_g from rfl,
          ha3.1, ebind_ok, show lc + new_g = new_f from rfl,
          u16_add_ok h_dadd, ebind_ok]
        change (do
          let t58 ← heap_push heap hsz new_ent
          let t59 ← raven_add_u32 l (1 : UInt32)
          pure (0, none, t58.2, t58.1, t59)) = .ok (0, none, heap1, hsz1, l + 1)
        rw [hpush, ebind_ok, u32_add_ok h_ladd, ebind_ok]; rfl
      have hdec : next_best__loop6_m nodes conns pos_count fwd_cost heap1 hsz1 max_heap cur u my_state l_end (l + 1) <
                  next_best__loop6_m nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l := by
        unfold next_best__loop6_m next_best__loop6_measure; simp only [pure, Except.pure]; rw [h_l1]; omega
      have hstep : next_best__loop6 nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l =
          next_best__loop6 nodes conns pos_count fwd_cost heap1 hsz1 max_heap cur u my_state l_end (l + 1) := by
        rw [next_best__loop6]
        simp only [hl, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          next_best__loop6_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      obtain ⟨heap', hsz', l', hok, hsz_eq, hhsz', hord', hent'⟩ :=
        ih heap1 hsz1 (l + 1) (by omega) (by omega) (by omega) (by omega) (by omega) (by omega)
          (by rw [hhsz1_eq]; exact hord1) hent1
      exact ⟨heap', hsz', l', by rw [hstep, hok], by omega, hhsz', hord', hent'⟩
    · have hcond_f : (decide (lc < (1000000000 : Int32)) && decide (hsz < max_heap)) = false := by
        by_cases h1 : lc < (1000000000 : Int32)
        · have h2 : ¬ (hsz < max_heap) := fun hc => hcond ⟨h1, hc⟩
          simp [h1, h2]
        · simp [h1]
      have hbody : next_best__loop6_body nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l =
          .ok (0, none, heap, hsz, l + 1) := by
        unfold next_best__loop6_body; dsimp only
        rw [aget_ok_val fwd_cost l.toNat hlcb, ebind_ok]
        simp only [show fwd_cost[l.toNat] = lc from rfl, hcond_f, Bool.false_eq_true, ↓reduceIte,
          u32_add_ok h_ladd, ebind_ok, pure, Except.pure]
      have hdec : next_best__loop6_m nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end (l + 1) <
                  next_best__loop6_m nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l := by
        unfold next_best__loop6_m next_best__loop6_measure; simp only [pure, Except.pure]; rw [h_l1]; omega
      have hstep : next_best__loop6 nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end l =
          next_best__loop6 nodes conns pos_count fwd_cost heap hsz max_heap cur u my_state l_end (l + 1) := by
        rw [next_best__loop6]
        simp only [hl, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          next_best__loop6_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
          hstrict, hdec, ↓reduceDIte]
      obtain ⟨heap', hsz', l', hok, hsz_eq, hhsz', hord', hent'⟩ :=
        ih heap hsz (l + 1) (by omega) (by omega) (by omega) hcap hmh hhsz hord hent
      exact ⟨heap', hsz', l', by rw [hstep, hok], hsz_eq, hhsz', hord', hent'⟩

private theorem next_best_loop0_done (nodes : Array Node) (end_offsets : Array UInt32) (conns : Array Int16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (surf_offsets : Array UInt32) (surf_bytes filter_prefix : Array UInt8)
    (seen_offsets : Array UInt32) (seen_bytes : Array UInt8) (seen_count : UInt32)
    (heap : Array Heap_Entry) (states : Array Astar_State) (max_pops : UInt32)
    (out_path : Array UInt32) (out_surf : Array UInt8)
    (hsz sc max_heap max_states max_out_path max_out_surf pref_len pops : UInt32)
    (h : ¬ ((decide (pops < max_pops) && decide (hsz > 0)) = true)) :
    next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix
      seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
      hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
      .ok (none, heap, states, out_path, out_surf, hsz, sc, pops) := by
  rw [next_best__loop0]
  have hf : (decide (pops < max_pops) && decide (hsz > (0 : UInt32))) = false := by
    cases hb : (decide (pops < max_pops) && decide (hsz > (0 : UInt32)))
    · rfl
    · exact absurd hb h
  simp only [hf, Bool.not_false, ↓reduceIte, pure, Except.pure]

private theorem next_best_loop0_spec (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (best_cost : Int32)
    (surf_offsets : Array UInt32) (surf_bytes filter_prefix : Array UInt8)
    (seen_offsets : Array UInt32) (seen_bytes : Array UInt8) (seen_count : UInt32)
    (max_pops max_heap max_states max_out_path max_out_surf pref_len : UInt32)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size)
    (hfeas : FeasibleSpec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost)
    (hsurf : SurfTableValid nodes.size surf_offsets surf_bytes)
    (hseen : SeenTableValid seen_offsets seen_bytes seen_count)
    (hpref_eq : pref_len.toNat = filter_prefix.size)
    (hpref_max : filter_prefix.size ≤ MAX_CAND_BYTES.toNat)
    (hmp_max : max_pops.toNat ≤ MAX_POPS.toNat) :
    ∀ (rem : Nat) (heap : Array Heap_Entry) (states : Array Astar_State)
      (out_path : Array UInt32) (out_surf : Array UInt8) (hsz sc pops : UInt32) (min_f : Int),
      max_pops.toNat - pops.toNat = rem → pops.toNat ≤ max_pops.toNat →
      max_heap.toNat = heap.size → max_states.toNat = states.size →
      max_out_path.toNat = out_path.size → max_out_surf.toNat = out_surf.size →
      out_surf.size ≤ MAX_SURF_BYTES.toNat →
      AstarInv nodes fwd_cost heap hsz states sc min_f →
      ∃ (ropt : Option (Next_Best_Result × Array Heap_Entry × Array Astar_State × Array UInt32 × Array UInt8))
        (heap' : Array Heap_Entry) (states' : Array Astar_State) (op' : Array UInt32) (os' : Array UInt8)
        (hsz' sc' pops' : UInt32),
        next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix
          seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
          hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
          .ok (ropt, heap', states', op', os', hsz', sc', pops') ∧
        (ropt = none → AstarInv nodes fwd_cost heap' hsz' states' sc' min_f) ∧
        (∀ r h1 s1 op1 os1, ropt = some (r, h1, s1, op1, os1) →
          r.found = true ∧
          min_f ≤ r.total_cost.toInt ∧
          AstarInv nodes fwd_cost h1 r.heap_size s1 r.state_count r.total_cost.toInt ∧
          filter_prefix.size ≤ r.surf_len.toNat ∧
          r.surf_len.toNat ≤ os1.size ∧
          (∀ (j : Nat) (h1' : j < filter_prefix.size) (h2' : j < os1.size), os1[j]'h2' = filter_prefix[j]'h1') ∧
          (∀ (s : Nat), s < seen_count.toNat → ∀ (hs1 : s < seen_offsets.size) (hs2 : s + 1 < seen_offsets.size),
            ¬ SurfaceEq os1 r.surf_len.toNat seen_bytes (seen_offsets[s]'hs1).toNat (seen_offsets[s + 1]'hs2).toNat)) := by
  intro rem
  induction rem with
  | zero =>
    intro heap states out_path out_surf hsz sc pops min_f hrem hple _ _ _ _ _ hinv
    have hnot : ¬ ((decide (pops < max_pops) && decide (hsz > 0)) = true) := by
      have : ¬ (pops < max_pops) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
      simp [this]
    refine ⟨none, heap, states, out_path, out_surf, hsz, sc, pops,
      next_best_loop0_done nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix
        seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
        hsz sc max_heap max_states max_out_path max_out_surf pref_len pops hnot,
      fun _ => hinv, fun _ _ _ _ _ h => by cases h⟩
  | succ rem ih =>
    intro heap states out_path out_surf hsz sc pops min_f hrem hple hmh hms hmop hmos hos_max hinv
    obtain ⟨hhcap, hscap, hhsz_le, hsc_le, hord, hent, hst_ok⟩ := hinv
    have h0n : (0 : UInt32).toNat = 0 := rfl
    have h1n : (1 : UInt32).toNat = 1 := rfl
    have hmaxp : MAX_POPS.toNat = 5000 := rfl
    have hmaxn : MAX_NODES.toNat = 4096 := rfl
    have hmaxr : MAX_READING.toNat = 64 := rfl
    have hmaxst : MAX_STATES.toNat = 8192 := rfl
    by_cases hhsz0 : hsz.toNat = 0
    · have hnot : ¬ ((decide (pops < max_pops) && decide (hsz > 0)) = true) := by
        have : ¬ (hsz > 0) := fun h => by have := UInt32.lt_iff_toNat_lt.mp h; omega
        simp [this]
      refine ⟨none, heap, states, out_path, out_surf, hsz, sc, pops,
        next_best_loop0_done nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix
          seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
          hsz sc max_heap max_states max_out_path max_out_surf pref_len pops hnot,
        fun _ => ⟨hhcap, hscap, hhsz_le, hsc_le, hord, hent, hst_ok⟩, fun _ _ _ _ _ h => by cases h⟩
    · have hplt : pops < max_pops := UInt32.lt_iff_toNat_lt.mpr (by omega)
      have hhpos : hsz > 0 := UInt32.lt_iff_toNat_lt.mpr (by omega)
      have h_padd : pops.toNat + (1 : UInt32).toNat < 4294967296 := by rw [h1n]; omega
      have h_p1 : (pops + 1).toNat = pops.toNat + 1 := by rw [u32_add_toNat h_padd, h1n]
      have hnonneg : ¬ ((max_pops.toNat : Int) - (pops.toNat : Int) < 0) := by omega
      have hstrict : ((max_pops.toNat : Int) - ((pops + 1).toNat : Int) < (max_pops.toNat : Int) - (pops.toNat : Int)) := by
        rw [h_p1]; omega
      obtain ⟨pr, heap1, hpop, hheap1_sz, hpop_v, _⟩ := heap_pop_min heap hsz hhcap hord
      obtain ⟨hpr_ok, hpr_sz, hord1, hpr_min, hpr_cnt⟩ := hpop_v ⟨by omega, hhsz_le⟩
      let cur := pr.entry
      have hcur_in : ∃ (j : Nat), j < hsz.toNat ∧ ∃ (hj : j < heap.size), heap[j]'hj = cur := by
        have hcpos : countIn heap hsz.toNat cur > 0 := by rw [hpr_cnt cur]; simp [cur]
        exact exists_of_countIn_pos heap hsz.toNat cur hcpos
      obtain ⟨jc, hjc_lt, hjc_b, hjc_eq⟩ := hcur_in
      have hcur_inv : EntryInv nodes fwd_cost cur min_f := by rw [← hjc_eq]; exact hent jc hjc_lt hjc_b
      obtain ⟨hcur_nd, hcur_fc, hcur_dlo, hcur_dhi, hcur_glo, hcur_ghi, hcur_inf, hcur_f, hcur_minf⟩ := hcur_inv
      have hent1 : ∀ (i : Nat), i < pr.size.toNat → ∀ (hi : i < heap1.size),
          EntryInv nodes fwd_cost (heap1[i]'hi) cur.f_cost.toInt := by
        intro i hilt hi
        have hc1 : countIn heap1 (hsz.toNat - 1) (heap1[i]'hi) > 0 :=
          countIn_pos_of_lt heap1 (hsz.toNat - 1) i (by omega) hi
        have hc0 : countIn heap hsz.toNat (heap1[i]'hi) > 0 := by rw [hpr_cnt (heap1[i]'hi)]; omega
        obtain ⟨j, hjlt, hj, hjeq⟩ := exists_of_countIn_pos heap hsz.toNat (heap1[i]'hi) hc0
        have hej := hent j hjlt hj
        have hle := hpr_min j hjlt
        rw [hjeq] at hej hle
        obtain ⟨a1, a2, a3, a4, a5, a6, a7, a8, _⟩ := hej
        exact ⟨a1, a2, a3, a4, a5, a6, a7, a8, hle⟩
      let u := nodes[cur.node_id.toNat]
      by_cases hust0 : u.start = 0
      · have hcd_to : (raven_ofint_u32 (cur.depth.toNat : Int)).toNat = cur.depth.toNat := by
          rw [ofint_u32_nat cur.depth.toNat (by omega), u32_ofNat_toNat (by omega)]
        obtain ⟨op1, os1, plen1, slen1, wn1, wp1, slr1, fit1, hloop1, hop1_sz, hos1_sz, hpl1_le, hsl1_le⟩ :=
          next_best_loop1_spec nodes.size surf_offsets surf_bytes states sc max_out_path max_out_surf
            hb.1 hsurf hsc_le hst_ok cur.depth.toNat out_path out_surf 0 0 cur.node_id cur.parent
            (raven_ofint_u32 (cur.depth.toNat : Int)) true hcd_to (by rw [hcd_to]; exact hcur_dhi)
            hmop hmos hos_max (by simp) (by simp) (fun _ => hcur_nd)
        -- Step through fit1, prefix filter, and dedup check.
        have hpost_inv : AstarInv nodes fwd_cost heap1 pr.size states sc cur.f_cost.toInt :=
          ⟨by omega, hscap, by omega, hsc_le, by rw [hpr_sz]; exact hord1, hent1, hst_ok⟩
        have hpost_inv_min : AstarInv nodes fwd_cost heap1 pr.size states sc min_f := by
          refine ⟨by omega, hscap, by omega, hsc_le, by rw [hpr_sz]; exact hord1, ?_, hst_ok⟩
          intro i hi1 hi2
          obtain ⟨a1, a2, a3, a4, a5, a6, a7, a8, a9⟩ := hent1 i hi1 hi2
          exact ⟨a1, a2, a3, a4, a5, a6, a7, a8, Int.le_trans hcur_minf a9⟩
        by_cases hfit_t : fit1 = true
        · by_cases hlen_ok : pref_len.toNat ≤ slen1.toNat
          · have hge_p : slen1 ≥ pref_len := UInt32.le_iff_toNat_le.mpr hlen_ok
            obtain ⟨pok1, bi1, hloop3, hiff3⟩ :=
              next_best_loop3_spec filter_prefix os1 pref_len hpref_eq hpref_max (by omega) pref_len.toNat 0 (by simp) (by simp)
            by_cases hpok_t : pok1 = true
            · obtain ⟨dup1, si1, hloop4, hiff4⟩ :=
                next_best_loop4_spec seen_offsets seen_bytes seen_count os1 slen1 hseen (by omega)
                  seen_count.toNat 0 (by simp) (by simp)
              by_cases hdup_f : dup1 = false
              · -- Found a matching, non-duplicate result!
                let ret_r : Next_Best_Result := {
                  heap_size := pr.size, state_count := sc, pops := pops + 1,
                  path_len := plen1, surf_len := slen1, total_cost := cur.f_cost, found := true
                }
                have hbody : next_best__loop0_body nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                    filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
                    hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
                    .ok (2, some (ret_r, heap1, states, op1, os1), heap1, states, op1, os1, pr.size, sc, pops + 1) := by
                  unfold next_best__loop0_body; dsimp only
                  rw [hpop, ebind_ok]
                  simp only [hpr_ok, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
                  rw [u32_add_ok h_padd, ebind_ok, aget_ok_val nodes cur.node_id.toNat hcur_nd, ebind_ok]
                  simp only [show nodes[cur.node_id.toNat] = u from rfl, hust0, decide_true, ↓reduceIte]
                  rw [hloop1, ebind_ok]
                  simp only [hfit_t, ↓reduceIte, hge_p, decide_true]
                  rw [hloop3, ebind_ok]
                  simp only [hpok_t, ↓reduceIte]
                  rw [hloop4, ebind_ok]
                  simp only [hdup_f, Bool.not_false, ↓reduceIte, pure, Except.pure, ret_r, cur]
                refine ⟨some (ret_r, heap1, states, op1, os1), heap1, states, op1, os1, pr.size, sc, pops + 1, ?_,
                  (fun h => by cases h), ?_⟩
                · rw [next_best__loop0]
                  simp only [hplt, hhpos, decide_true, Bool.and_self, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
                    next_best__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody]
                  rfl
                · intro r h1 s1 op_r os_r heq
                  injection heq with htu; injection htu with hr ht1; injection ht1 with hh1 ht2
                  injection ht2 with hs1' ht3; injection ht3 with _ hos1'
                  subst hr hh1 hs1' hos1'
                  refine ⟨rfl, hcur_minf, hpost_inv, by dsimp only [ret_r]; omega, by dsimp only [ret_r]; omega,
                    fun j h1' h2' => (hiff3.mp hpok_t) j (Nat.zero_le _) h1' h2',
                    fun s hs hs1 hs2 => (hiff4.mp hdup_f) s (Nat.zero_le _) hs hs1 hs2⟩
              · -- Duplicate: continue loop0!
                have hdup_t : dup1 = true := by cases dup1 <;> simp_all
                have hbody : next_best__loop0_body nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                    filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
                    hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
                    .ok (0, none, heap1, states, op1, os1, pr.size, sc, pops + 1) := by
                  unfold next_best__loop0_body; dsimp only
                  rw [hpop, ebind_ok]
                  simp only [hpr_ok, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
                  rw [u32_add_ok h_padd, ebind_ok, aget_ok_val nodes cur.node_id.toNat hcur_nd, ebind_ok]
                  simp only [show nodes[cur.node_id.toNat] = u from rfl, hust0, decide_true, ↓reduceIte]
                  rw [hloop1, ebind_ok]
                  simp only [hfit_t, ↓reduceIte, hge_p, decide_true]
                  rw [hloop3, ebind_ok]
                  simp only [hpok_t, ↓reduceIte]
                  rw [hloop4, ebind_ok]
                  simp only [hdup_t, Bool.not_true, Bool.false_eq_true, ↓reduceIte, pure, Except.pure]
                have hdec : next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                    filter_prefix seen_offsets seen_bytes seen_count heap1 states max_pops op1 os1
                    pr.size sc max_heap max_states max_out_path max_out_surf pref_len (pops + 1) <
                    next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                    filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
                    hsz sc max_heap max_states max_out_path max_out_surf pref_len pops := by
                  unfold next_best__loop0_m next_best__loop0_measure; simp only [pure, Except.pure]; rw [h_p1]; omega
                have hstep : next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                    filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
                    hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
                    next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                    filter_prefix seen_offsets seen_bytes seen_count heap1 states max_pops op1 os1
                    pr.size sc max_heap max_states max_out_path max_out_surf pref_len (pops + 1) := by
                  rw [next_best__loop0]
                  simp only [hplt, hhpos, decide_true, Bool.and_self, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
                    next_best__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
                    hstrict, hdec, ↓reduceDIte]
                  rfl
                obtain ⟨ropt, heap', states', op', os', hsz', sc', pops', hok, hnone, hsome⟩ :=
                  ih heap1 states op1 os1 pr.size sc (pops + 1) min_f (by omega) (by omega)
                    (by omega) hms (by omega) (by omega) (by omega) hpost_inv_min
                exact ⟨ropt, heap', states', op', os', hsz', sc', pops', by rw [hstep, hok], hnone, hsome⟩
            · -- Prefix mismatch: continue loop0!
              have hpok_f : pok1 = false := by cases pok1 <;> simp_all
              have hbody : next_best__loop0_body nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                  filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
                  hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
                  .ok (0, none, heap1, states, op1, os1, pr.size, sc, pops + 1) := by
                unfold next_best__loop0_body; dsimp only
                rw [hpop, ebind_ok]
                simp only [hpr_ok, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
                rw [u32_add_ok h_padd, ebind_ok, aget_ok_val nodes cur.node_id.toNat hcur_nd, ebind_ok]
                simp only [show nodes[cur.node_id.toNat] = u from rfl, hust0, decide_true, ↓reduceIte]
                rw [hloop1, ebind_ok]
                simp only [hfit_t, ↓reduceIte, hge_p, decide_true]
                rw [hloop3, ebind_ok]
                simp only [hpok_f, Bool.false_eq_true, ↓reduceIte, pure, Except.pure]
              have hdec : next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                  filter_prefix seen_offsets seen_bytes seen_count heap1 states max_pops op1 os1
                  pr.size sc max_heap max_states max_out_path max_out_surf pref_len (pops + 1) <
                  next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                  filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
                  hsz sc max_heap max_states max_out_path max_out_surf pref_len pops := by
                unfold next_best__loop0_m next_best__loop0_measure; simp only [pure, Except.pure]; rw [h_p1]; omega
              have hstep : next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                  filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
                  hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
                  next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                  filter_prefix seen_offsets seen_bytes seen_count heap1 states max_pops op1 os1
                  pr.size sc max_heap max_states max_out_path max_out_surf pref_len (pops + 1) := by
                rw [next_best__loop0]
                simp only [hplt, hhpos, decide_true, Bool.and_self, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
                  next_best__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
                  hstrict, hdec, ↓reduceDIte]
                rfl
              obtain ⟨ropt, heap', states', op', os', hsz', sc', pops', hok, hnone, hsome⟩ :=
                ih heap1 states op1 os1 pr.size sc (pops + 1) min_f (by omega) (by omega)
                  (by omega) hms (by omega) (by omega) (by omega) hpost_inv_min
              exact ⟨ropt, heap', states', op', os', hsz', sc', pops', by rw [hstep, hok], hnone, hsome⟩
          · -- slen1 < pref_len: continue loop0!
            have hnge_p : ¬ (slen1 ≥ pref_len) := fun h => hlen_ok (UInt32.le_iff_toNat_le.mp h)
            have hbody : next_best__loop0_body nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
                hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
                .ok (0, none, heap1, states, op1, os1, pr.size, sc, pops + 1) := by
              unfold next_best__loop0_body; dsimp only
              rw [hpop, ebind_ok]
              simp only [hpr_ok, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
              rw [u32_add_ok h_padd, ebind_ok, aget_ok_val nodes cur.node_id.toNat hcur_nd, ebind_ok]
              simp only [show nodes[cur.node_id.toNat] = u from rfl, hust0, decide_true, ↓reduceIte]
              rw [hloop1, ebind_ok]
              simp only [hfit_t, ↓reduceIte, hnge_p, decide_false, Bool.false_eq_true, pure, Except.pure]
            have hdec : next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                filter_prefix seen_offsets seen_bytes seen_count heap1 states max_pops op1 os1
                pr.size sc max_heap max_states max_out_path max_out_surf pref_len (pops + 1) <
                next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
                hsz sc max_heap max_states max_out_path max_out_surf pref_len pops := by
              unfold next_best__loop0_m next_best__loop0_measure; simp only [pure, Except.pure]; rw [h_p1]; omega
            have hstep : next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
                hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
                next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
                filter_prefix seen_offsets seen_bytes seen_count heap1 states max_pops op1 os1
                pr.size sc max_heap max_states max_out_path max_out_surf pref_len (pops + 1) := by
              rw [next_best__loop0]
              simp only [hplt, hhpos, decide_true, Bool.and_self, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
                next_best__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
                hstrict, hdec, ↓reduceDIte]
              rfl
            obtain ⟨ropt, heap', states', op', os', hsz', sc', pops', hok, hnone, hsome⟩ :=
              ih heap1 states op1 os1 pr.size sc (pops + 1) min_f (by omega) (by omega)
                (by omega) hms (by omega) (by omega) (by omega) hpost_inv_min
            exact ⟨ropt, heap', states', op', os', hsz', sc', pops', by rw [hstep, hok], hnone, hsome⟩
        · -- fit1 = false: continue loop0!
          have hfit_f : fit1 = false := by cases fit1 <;> simp_all
          have hbody : next_best__loop0_body nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
              hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
              .ok (0, none, heap1, states, op1, os1, pr.size, sc, pops + 1) := by
            unfold next_best__loop0_body; dsimp only
            rw [hpop, ebind_ok]
            simp only [hpr_ok, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
            rw [u32_add_ok h_padd, ebind_ok, aget_ok_val nodes cur.node_id.toNat hcur_nd, ebind_ok]
            simp only [show nodes[cur.node_id.toNat] = u from rfl, hust0, decide_true, ↓reduceIte]
            rw [hloop1, ebind_ok]
            simp only [hfit_f, Bool.false_eq_true, ↓reduceIte, pure, Except.pure]
          have hdec : next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap1 states max_pops op1 os1
              pr.size sc max_heap max_states max_out_path max_out_surf pref_len (pops + 1) <
              next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
              hsz sc max_heap max_states max_out_path max_out_surf pref_len pops := by
            unfold next_best__loop0_m next_best__loop0_measure; simp only [pure, Except.pure]; rw [h_p1]; omega
          have hstep : next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
              hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
              next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap1 states max_pops op1 os1
              pr.size sc max_heap max_states max_out_path max_out_surf pref_len (pops + 1) := by
            rw [next_best__loop0]
            simp only [hplt, hhpos, decide_true, Bool.and_self, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              next_best__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
              hstrict, hdec, ↓reduceDIte]
            rfl
          obtain ⟨ropt, heap', states', op', os', hsz', sc', pops', hok, hnone, hsome⟩ :=
            ih heap1 states op1 os1 pr.size sc (pops + 1) min_f (by omega) (by omega)
              (by omega) hms (by omega) (by omega) (by omega) hpost_inv_min
          exact ⟨ropt, heap', states', op', os', hsz', sc', pops', by rw [hstep, hok], hnone, hsome⟩
      · -- u.start ≠ 0: expand backward if cur.depth < 64 && sc < max_states!
        by_cases hexp : cur.depth < (64 : UInt16) ∧ sc < max_states
        · obtain ⟨hdep_lt, hsc_lt⟩ := hexp
          have hdep_nat : cur.depth.toNat < MAX_READING.toNat := by
            have := UInt16.lt_iff_toNat_lt.mp hdep_lt
            have : (64 : UInt16).toNat = 64 := rfl; omega
          have hsc_nat : sc.toNat < states.size := by have := UInt32.lt_iff_toNat_lt.mp hsc_lt; omega
          have h_scadd : sc.toNat + (1 : UInt32).toNat < 4294967296 := by rw [h1n]; omega
          have h_sc1 : (sc + 1).toNat = sc.toNat + 1 := by rw [u32_add_toNat h_scadd, h1n]
          let st_new : Astar_State := { node_id := cur.node_id, parent := cur.parent, depth := cur.depth }
          let states1 := states.set sc.toNat st_new hsc_nat
          have hst1_sz : states1.size = states.size := Array.size_set hsc_nat
          have hst1_ok : ∀ (s : Nat), s < (sc + 1).toNat → ∀ (hs : s < states1.size), (states1[s]'hs).node_id.toNat < nodes.size := by
            intro s hslt hs
            dsimp only [states1]; rw [array_set_get]
            by_cases hse : s = sc.toNat
            · simp only [hse, ↓reduceIte, st_new]; exact hcur_nd
            · simp only [hse, ↓reduceIte]; exact hst_ok s (by omega) (by omega)
          have hup := hb.2.2.2.2.2.2.2.2.2.2.2.2 cur.node_id.toNat hcur_nd
          have hu_lt : u.start.toNat < u.u_end.toNat := hup.1
          have hu_le : u.u_end.toNat ≤ reading_len.toNat := hup.2.1
          have hrl_le : reading_len.toNat ≤ MAX_READING.toNat := hb.2.1
          have heosz : end_offsets.size = reading_len.toNat + 2 := hb.2.2.2.2.2.2.2.1
          have hs1 : u.start.toNat < end_offsets.size := by omega
          have hs2 : u.start.toNat + 1 < end_offsets.size := by omega
          have h1n16 : (1 : UInt16).toNat = 1 := rfl
          have hs_add : u.start.toNat + (1 : UInt16).toNat < 65536 := by rw [h1n16]; omega
          have hs_to : (u.start + 1).toNat = u.start.toNat + 1 := by rw [u16_add_toNat hs_add, h1n16]
          let lbeg := end_offsets[u.start.toNat]
          let lend := end_offsets[u.start.toNat + 1]
          have hlb_le : lbeg.toNat ≤ lend.toNat := hb.2.2.2.2.2.2.2.2.2.2.2.1 u.start.toNat hs2
          obtain ⟨heap2, hsz2, l', hloop6, hheap2_sz, hhsz2_le, hord2, hent2⟩ :=
            next_best_loop6_spec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count
              fwd_cost best_cost max_heap cur u sc lend hb hfc hfeas hcur_nd rfl hust0 hcur_dlo hdep_nat
              hcur_glo hcur_ghi hcur_f hs1 hs2 rfl (lend.toNat - lbeg.toNat) heap1 pr.size lbeg
              rfl (Nat.le_refl _) hlb_le (by omega) (by omega) (by omega) (by rw [hpr_sz]; exact hord1) hent1
          have hinv2 : AstarInv nodes fwd_cost heap2 hsz2 states1 (sc + 1) min_f := by
            refine ⟨by omega, by omega, hhsz2_le, by omega, hord2, ?_, hst1_ok⟩
            intro i hi1 hi2
            obtain ⟨a1, a2, a3, a4, a5, a6, a7, a8, a9⟩ := hent2 i hi1 hi2
            exact ⟨a1, a2, a3, a4, a5, a6, a7, a8, Int.le_trans hcur_minf a9⟩
          have hbody : next_best__loop0_body nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
              hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
              .ok (0, none, heap2, states1, out_path, out_surf, hsz2, sc + 1, pops + 1) := by
            unfold next_best__loop0_body; dsimp only
            rw [hpop, ebind_ok]
            simp only [hpr_ok, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
            rw [u32_add_ok h_padd, ebind_ok, aget_ok_val nodes cur.node_id.toNat hcur_nd, ebind_ok]
            have hdep_lt' : pr.entry.depth < (64 : UInt16) := hdep_lt
            simp only [show nodes[cur.node_id.toNat] = u from rfl, hust0, decide_false, Bool.false_eq_true, ↓reduceIte,
              hdep_lt', hsc_lt, decide_true, Bool.and_self]
            rw [aget_ok_val states sc.toNat hsc_nat, ebind_ok, aset_ok_val states sc.toNat st_new hsc_nat, ebind_ok,
              u32_add_ok h_scadd, ebind_ok, aget_ok_val end_offsets u.start.toNat hs1, ebind_ok,
              u16_add_ok hs_add, ebind_ok, pbind_ok, hs_to, aget_ok_val end_offsets (u.start.toNat + 1) hs2, ebind_ok]
            simp only [show end_offsets[u.start.toNat] = lbeg from rfl, show end_offsets[u.start.toNat + 1] = lend from rfl]
            rw [hloop6, ebind_ok]; rfl
          have hdec : next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap2 states1 max_pops out_path out_surf
              hsz2 (sc + 1) max_heap max_states max_out_path max_out_surf pref_len (pops + 1) <
              next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
              hsz sc max_heap max_states max_out_path max_out_surf pref_len pops := by
            unfold next_best__loop0_m next_best__loop0_measure; simp only [pure, Except.pure]; rw [h_p1]; omega
          have hstep : next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
              hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
              next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap2 states1 max_pops out_path out_surf
              hsz2 (sc + 1) max_heap max_states max_out_path max_out_surf pref_len (pops + 1) := by
            rw [next_best__loop0]
            simp only [hplt, hhpos, decide_true, Bool.and_self, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              next_best__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
              hstrict, hdec, ↓reduceDIte]
            rfl
          obtain ⟨ropt, heap', states', op', os', hsz', sc', pops', hok, hnone, hsome⟩ :=
            ih heap2 states1 out_path out_surf hsz2 (sc + 1) (pops + 1) min_f (by omega) (by omega)
              (by omega) (by omega) hmop hmos hos_max hinv2
          exact ⟨ropt, heap', states', op', os', hsz', sc', pops', by rw [hstep, hok], hnone, hsome⟩
        · have hexp_f : (decide (cur.depth < (64 : UInt16)) && decide (sc < max_states)) = false := by
            by_cases h1 : cur.depth < (64 : UInt16)
            · have h2 : ¬ (sc < max_states) := fun hc => hexp ⟨h1, hc⟩
              simp [h1, h2]
            · simp [h1]
          have hinv1 : AstarInv nodes fwd_cost heap1 pr.size states sc min_f := by
            refine ⟨by omega, hscap, by omega, hsc_le, by rw [hpr_sz]; exact hord1, ?_, hst_ok⟩
            intro i hi1 hi2
            obtain ⟨a1, a2, a3, a4, a5, a6, a7, a8, a9⟩ := hent1 i hi1 hi2
            exact ⟨a1, a2, a3, a4, a5, a6, a7, a8, Int.le_trans hcur_minf a9⟩
          have hbody : next_best__loop0_body nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
              hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
              .ok (0, none, heap1, states, out_path, out_surf, pr.size, sc, pops + 1) := by
            unfold next_best__loop0_body; dsimp only
            rw [hpop, ebind_ok]
            simp only [hpr_ok, Bool.not_true, Bool.false_eq_true, ↓reduceIte]
            rw [u32_add_ok h_padd, ebind_ok, aget_ok_val nodes cur.node_id.toNat hcur_nd, ebind_ok]
            have hexp_f' : (decide (pr.entry.depth < (64 : UInt16)) && decide (sc < max_states)) = false := hexp_f
            simp only [show nodes[cur.node_id.toNat] = u from rfl, hust0, decide_false, Bool.false_eq_true, ↓reduceIte,
              hexp_f', pure, Except.pure]
          have hdec : next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap1 states max_pops out_path out_surf
              pr.size sc max_heap max_states max_out_path max_out_surf pref_len (pops + 1) <
              next_best__loop0_m nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
              hsz sc max_heap max_states max_out_path max_out_surf pref_len pops := by
            unfold next_best__loop0_m next_best__loop0_measure; simp only [pure, Except.pure]; rw [h_p1]; omega
          have hstep : next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap states max_pops out_path out_surf
              hsz sc max_heap max_states max_out_path max_out_surf pref_len pops =
              next_best__loop0 nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes
              filter_prefix seen_offsets seen_bytes seen_count heap1 states max_pops out_path out_surf
              pr.size sc max_heap max_states max_out_path max_out_surf pref_len (pops + 1) := by
            rw [next_best__loop0]
            simp only [hplt, hhpos, decide_true, Bool.and_self, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
              next_best__loop0_measure, pure, Except.pure, bind, Except.bind, hnonneg, hbody,
              hstrict, hdec, ↓reduceDIte]
            rfl
          obtain ⟨ropt, heap', states', op', os', hsz', sc', pops', hok, hnone, hsome⟩ :=
            ih heap1 states out_path out_surf pr.size sc (pops + 1) min_f (by omega) (by omega)
              (by omega) hms hmop hmos hos_max hinv1
          exact ⟨ropt, heap', states', op', os', hsz', sc', pops', by rw [hstep, hok], hnone, hsome⟩

/-- Main soundness theorem for `next_best` (design 5.4):
    Returns paths in non-decreasing cost (preserving `AstarInv` with lower bound `res.total_cost`),
    matches `filter_prefix`, and rejects all duplicate surfaces in `seen_offsets`/`seen_bytes`. -/
theorem next_best_sound (nodes : Array Node) (end_offsets : Array UInt32)
    (reading_len bos_rid eos_lid : UInt16) (conns : Array Int16) (penalties : Array UInt16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (best_cost : Int32)
    (surf_offsets : Array UInt32) (surf_bytes filter_prefix : Array UInt8)
    (seen_offsets : Array UInt32) (seen_bytes : Array UInt8) (seen_count : UInt32)
    (heap : Array Heap_Entry) (heap_size : UInt32) (states : Array Astar_State) (state_count max_pops : UInt32)
    (out_path : Array UInt32) (out_surf : Array UInt8) (min_f : Int)
    (hb : BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count)
    (hfc : FwdCostBounded fwd_cost nodes.size)
    (hfeas : FeasibleSpec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost)
    (hsurf : SurfTableValid nodes.size surf_offsets surf_bytes)
    (hseen : SeenTableValid seen_offsets seen_bytes seen_count)
    (hpref_max : filter_prefix.size ≤ MAX_CAND_BYTES.toNat)
    (hmp_max : max_pops.toNat ≤ MAX_POPS.toNat)
    (hop_max : out_path.size ≤ 4294967295)
    (hos_max : out_surf.size ≤ MAX_SURF_BYTES.toNat)
    (hinv : AstarInv nodes fwd_cost heap heap_size states state_count min_f) :
    ∃ (res : Next_Best_Result) (heap' : Array Heap_Entry) (states' : Array Astar_State)
      (op' : Array UInt32) (os' : Array UInt8),
      next_best nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix
        seen_offsets seen_bytes seen_count heap heap_size states state_count max_pops out_path out_surf =
        .ok (res, heap', states', op', os') ∧
      (res.found = true →
        min_f ≤ res.total_cost.toInt ∧
        AstarInv nodes fwd_cost heap' res.heap_size states' res.state_count res.total_cost.toInt ∧
        filter_prefix.size ≤ res.surf_len.toNat ∧
        res.surf_len.toNat ≤ os'.size ∧
        (∀ (j : Nat) (h1' : j < filter_prefix.size) (h2' : j < os'.size), os'[j]'h2' = filter_prefix[j]'h1') ∧
        (∀ (s : Nat), s < seen_count.toNat → ∀ (hs1 : s < seen_offsets.size) (hs2 : s + 1 < seen_offsets.size),
          ¬ SurfaceEq os' res.surf_len.toNat seen_bytes (seen_offsets[s]'hs1).toNat (seen_offsets[s + 1]'hs2).toNat)) ∧
      (res.found = false →
        AstarInv nodes fwd_cost heap' res.heap_size states' res.state_count min_f) := by
  have hmaxh : MAX_HEAP.toNat = 65536 := rfl
  have hmaxst : MAX_STATES.toNat = 8192 := rfl
  have hmaxs : MAX_SURF_BYTES.toNat = 1048576 := rfl
  have hmaxc : MAX_CAND_BYTES.toNat = 1024 := rfl
  have h1 := u32_len_ok (n := heap.size) (by have := hinv.1; omega)
  have h2 := u32_len_ok (n := states.size) (by have := hinv.2.1; omega)
  have h3 := u32_len_ok hop_max
  have h4 := u32_len_ok (n := out_surf.size) (by omega)
  have h5 := u32_len_ok (n := filter_prefix.size) (by omega)
  have h1_to : (UInt32.ofNat heap.size).toNat = heap.size := u32_ofNat_toNat (by have := hinv.1; omega)
  have h2_to : (UInt32.ofNat states.size).toNat = states.size := u32_ofNat_toNat (by have := hinv.2.1; omega)
  have h3_to : (UInt32.ofNat out_path.size).toNat = out_path.size := u32_ofNat_toNat (by omega)
  have h4_to : (UInt32.ofNat out_surf.size).toNat = out_surf.size := u32_ofNat_toNat (by omega)
  have h5_to : (UInt32.ofNat filter_prefix.size).toNat = filter_prefix.size := u32_ofNat_toNat (by omega)
  obtain ⟨ropt, heap', states', op', os', hsz', sc', pops', hloop, hnone, hsome⟩ :=
    next_best_loop0_spec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count
      fwd_cost best_cost surf_offsets surf_bytes filter_prefix seen_offsets seen_bytes seen_count
      max_pops (UInt32.ofNat heap.size) (UInt32.ofNat states.size) (UInt32.ofNat out_path.size)
      (UInt32.ofNat out_surf.size) (UInt32.ofNat filter_prefix.size)
      hb hfc hfeas hsurf hseen h5_to hpref_max hmp_max max_pops.toNat heap states out_path out_surf
      heap_size state_count 0 min_f (by simp) (by simp) h1_to h2_to h3_to h4_to hos_max hinv
  cases ropt with
  | none =>
    refine ⟨{ heap_size := hsz', state_count := sc', pops := pops', path_len := 0, surf_len := 0, total_cost := 1000000000, found := false },
      heap', states', op', os', ?_, (fun h => by cases h), fun _ => hnone rfl⟩
    unfold next_best; dsimp only
    rw [h1, ebind_ok, h2, ebind_ok, h3, ebind_ok, h4, ebind_ok, h5, ebind_ok, hloop, ebind_ok]
    rfl
  | some tup =>
    rcases tup with ⟨r, h1', s1', op1', os1'⟩
    obtain ⟨hf, hmin, hinv', hp_le, hs_le, hpref_m, hdedup⟩ := hsome r h1' s1' op1' os1' rfl
    refine ⟨r, h1', s1', op1', os1', ?_, fun _ => ⟨hmin, hinv', hp_le, hs_le, hpref_m, hdedup⟩, fun h => by rw [hf] at h; cases h⟩
    unfold next_best; dsimp only
    rw [h1, ebind_ok, h2, ebind_ok, h3, ebind_ok, h4, ebind_ok, h5, ebind_ok, hloop, ebind_ok]
    rfl

theorem next_best_ok (nodes : Array Node) (end_offsets : Array UInt32) (conns : Array Int16)
    (pos_count : UInt32) (fwd_cost : Array Int32) (surf_offsets : Array UInt32)
    (surf_bytes filter_prefix : Array UInt8) (seen_offsets : Array UInt32) (seen_bytes : Array UInt8)
    (seen_count : UInt32) (heap : Array Heap_Entry) (heap_size : UInt32) (states : Array Astar_State)
    (state_count max_pops : UInt32) (out_path : Array UInt32) (out_surf : Array UInt8)
    (hpre : ∃ (reading_len bos_rid eos_lid : UInt16) (penalties : Array UInt16) (best_cost : Int32) (min_f : Int),
      BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count ∧
      FwdCostBounded fwd_cost nodes.size ∧
      FeasibleSpec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost ∧
      SurfTableValid nodes.size surf_offsets surf_bytes ∧
      SeenTableValid seen_offsets seen_bytes seen_count ∧
      filter_prefix.size ≤ MAX_CAND_BYTES.toNat ∧
      max_pops.toNat ≤ MAX_POPS.toNat ∧
      out_path.size ≤ 4294967295 ∧
      out_surf.size ≤ MAX_SURF_BYTES.toNat ∧
      AstarInv nodes fwd_cost heap heap_size states state_count min_f) :
    next_best_no_fault nodes end_offsets conns pos_count fwd_cost surf_offsets surf_bytes filter_prefix
      seen_offsets seen_bytes seen_count heap heap_size states state_count max_pops out_path out_surf := by
  obtain ⟨rl, br, el, pen, bc, mf, hb, hfc, hfeas, hsurf, hseen, hpmax, hmpmax, hopmax, hosmax, hinv⟩ := hpre
  obtain ⟨r, h', s', op', os', hok, _⟩ :=
    next_best_sound nodes end_offsets rl br el conns pen pos_count fwd_cost bc surf_offsets surf_bytes
      filter_prefix seen_offsets seen_bytes seen_count heap heap_size states state_count max_pops
      out_path out_surf mf hb hfc hfeas hsurf hseen hpmax hmpmax hopmax hosmax hinv
  unfold next_best_no_fault; rw [hok]; rfl

theorem next_best_ok_witness :
    ∃ (nodes : Array Node) (end_offsets : Array UInt32) (conns : Array Int16)
      (pos_count : UInt32) (fwd_cost : Array Int32) (surf_offsets : Array UInt32)
      (surf_bytes filter_prefix : Array UInt8) (seen_offsets : Array UInt32) (seen_bytes : Array UInt8)
      (seen_count : UInt32) (heap : Array Heap_Entry) (heap_size : UInt32) (states : Array Astar_State)
      (state_count max_pops : UInt32) (out_path : Array UInt32) (out_surf : Array UInt8),
      ∃ (_ : ∃ (reading_len bos_rid eos_lid : UInt16) (penalties : Array UInt16) (best_cost : Int32) (min_f : Int),
        BoundedLattice nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count ∧
        FwdCostBounded fwd_cost nodes.size ∧
        FeasibleSpec nodes end_offsets reading_len bos_rid eos_lid conns penalties pos_count fwd_cost best_cost ∧
        SurfTableValid nodes.size surf_offsets surf_bytes ∧
        SeenTableValid seen_offsets seen_bytes seen_count ∧
        filter_prefix.size ≤ MAX_CAND_BYTES.toNat ∧
        max_pops.toNat ≤ MAX_POPS.toNat ∧
        out_path.size ≤ 4294967295 ∧
        out_surf.size ≤ MAX_SURF_BYTES.toNat ∧
        AstarInv nodes fwd_cost heap heap_size states state_count min_f),
        True := by
  refine ⟨#[], #[0, 0], #[0], 1, #[], #[0], #[], #[], #[0], #[], 0, #[], 0, #[], 0, 0, #[], #[],
    ⟨0, 0, 0, #[0, 0], 0, 0, bounded_empty, ⟨rfl, fun _ hi => by have : _ < 0 := hi; omega⟩,
     by unfold FeasibleSpec; simp,
     ⟨rfl, by decide, fun i hi => by
       have : i = 0 := by simp at hi; omega
       subst this; simp⟩,
     ⟨by decide, by decide, by decide, fun i _ hi => by
       have : i = 0 := by simp at hi; omega
       subst this; simp⟩,
     by decide, by decide, by decide, by decide,
     ⟨by decide, by decide, by decide, by decide,
      ⟨by decide, fun c hc _ _ _ => by simp at hc⟩,
      fun i hi _ => by simp at hi, fun s hs _ => by simp at hs⟩⟩, trivial⟩

end Lattice

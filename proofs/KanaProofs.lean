import proofs.extracted.Kana

namespace Kana

-- ============================================================================
-- Independent preconditions and specifications
-- ============================================================================

/-- Valid pending state: at most MAX_PENDING (4) pending bytes. -/
def ValidState (s : State) : Prop :=
  s.pending_len.toNat ≤ MAX_PENDING.toNat

/-- Valid romaji rule: input length in 1..4 and carry length in 0..4. -/
def ValidRule (r : Rule) : Prop :=
  1 ≤ r.in_len.toNat ∧ r.in_len.toNat ≤ MAX_PENDING.toNat ∧ r.carry_len.toNat ≤ MAX_PENDING.toNat

/-- Valid rule table: at most MAX_RULES entries, each valid. -/
def ValidRules (rules : Array Rule) : Prop :=
  rules.size ≤ MAX_RULES.toNat ∧ ∀ i (hi : i < rules.size), ValidRule rules[i]

/-- Active pending bytes of a state as a list of length `min s.pending_len 4`. -/
def stateBytes (s : State) : List UInt8 :=
  s.pending.toList.take s.pending_len.toNat

/-- Active bytes of a 5-byte lookup buffer. -/
def bufBytes (buf : Vector UInt8 5) (buf_len : Nat) : List UInt8 :=
  buf.toList.take buf_len

/-- Whether `a` and `b` agree on the first `k` elements. -/
def prefixEq4 (a : Vector UInt8 4) (b : Vector UInt8 5) (k : Nat) : Bool :=
  (if k ≥ 1 then a[0] == b[0] else true) &&
  (if k ≥ 2 then a[1] == b[1] else true) &&
  (if k ≥ 3 then a[2] == b[2] else true) &&
  (if k ≥ 4 then a[3] == b[3] else true)

/-- Independent fold specification of `u_match` over a prefix of `rules`. -/
def specMatchStep (buf : Vector UInt8 5) (buf_len : UInt8) (r : Rule) (idx : UInt32)
    (acc : Match_Result) : Match_Result :=
  if r.in_len > 0 && r.in_len ≤ 4 then
    let cmp := min r.in_len.toNat buf_len.toNat
    if prefixEq4 r.input buf cmp then
      if r.in_len ≤ buf_len then
        if r.in_len > acc.matched then
          { rule := idx, matched := r.in_len, has_longer := acc.has_longer }
        else
          acc
      else
        { acc with has_longer := true }
    else
      acc
  else
    acc

def specMatchFrom (buf : Vector UInt8 5) (buf_len : UInt8) (rules : Array Rule) :
    Nat → Match_Result → Match_Result
  | 0, acc => acc
  | n + 1, acc =>
    if h : rules.size - (n + 1) < rules.size then
      specMatchFrom buf buf_len rules n
        (specMatchStep buf buf_len rules[rules.size - (n + 1)] (UInt32.ofNat (rules.size - (n + 1))) acc)
    else
      acc

def specMatch (buf : Vector UInt8 5) (buf_len : UInt8) (rules : Array Rule) : Match_Result :=
  if buf_len == 0 then
    { rule := NO_RULE, matched := 0, has_longer := false }
  else
    specMatchFrom buf buf_len rules rules.size { rule := NO_RULE, matched := 0, has_longer := false }

def emptyPending : Vector UInt8 4 := #v[0, 0, 0, 0]
def emptyRaw : Vector UInt8 8 := #v[0, 0, 0, 0, 0, 0, 0, 0]
def noneEmit : Emit := { kind := .None, rule := 0, raw := emptyRaw, raw_len := 0 }

def vec4From5 (v : Vector UInt8 5) : Vector UInt8 4 :=
  #v[v[0], v[1], v[2], v[3]]

def padStateTo5 (s : State) (b : UInt8) : Vector UInt8 5 :=
  let v0 : Vector UInt8 5 := #v[0, 0, 0, 0, 0]
  let v1 := if s.pending_len ≥ 1 then v0.set 0 s.pending[0] (by decide) else v0
  let v2 := if s.pending_len ≥ 2 then v1.set 1 s.pending[1] (by decide) else v1
  let v3 := if s.pending_len ≥ 3 then v2.set 2 s.pending[2] (by decide) else v2
  let v4 := if s.pending_len ≥ 4 then v3.set 3 s.pending[3] (by decide) else v3
  if h : s.pending_len.toNat < 5 then v4.set s.pending_len.toNat b h else v4

def padStateTo5Only (s : State) : Vector UInt8 5 :=
  let v0 : Vector UInt8 5 := #v[0, 0, 0, 0, 0]
  let v1 := if s.pending_len ≥ 1 then v0.set 0 s.pending[0] (by decide) else v0
  let v2 := if s.pending_len ≥ 2 then v1.set 1 s.pending[1] (by decide) else v1
  let v3 := if s.pending_len ≥ 3 then v2.set 2 s.pending[2] (by decide) else v2
  if s.pending_len ≥ 4 then v3.set 3 s.pending[3] (by decide) else v3

def pad4To8 (v : Vector UInt8 4) (len : UInt8) : Vector UInt8 8 :=
  let r0 : Vector UInt8 8 := emptyRaw
  let r1 := if len ≥ 1 then r0.set 0 v[0] (by decide) else r0
  let r2 := if len ≥ 2 then r1.set 1 v[1] (by decide) else r1
  let r3 := if len ≥ 3 then r2.set 2 v[2] (by decide) else r2
  if len ≥ 4 then r3.set 3 v[3] (by decide) else r3

def isDoubleConsonant (c : UInt8) : Bool :=
  c ≥ BYTE_B && c ≤ BYTE_Z && c != BYTE_E && c != BYTE_I && c != BYTE_O && c != BYTE_U && c != BYTE_N

def isNTrigger (c : UInt8) : Bool :=
  c != BYTE_A && c != BYTE_I && c != BYTE_U && c != BYTE_E && c != BYTE_O && c != BYTE_Y

def specStepSingle (b : UInt8) (rules : Array Rule) : Single_Result :=
  let m := specMatch #v[b, 0, 0, 0, 0] 1 rules
  if m.has_longer then
    { next := { pending := #v[b, 0, 0, 0], pending_len := 1 }, emit := noneEmit }
  else if m.matched == 1 then
    if h : m.rule.toNat < rules.size then
      let r := rules[m.rule.toNat]
      { next := { pending := r.carry, pending_len := r.carry_len },
        emit := { kind := .Rule, rule := m.rule, raw := emptyRaw, raw_len := 0 } }
    else
      { next := { pending := emptyPending, pending_len := 0 }, emit := noneEmit }
  else
    { next := { pending := emptyPending, pending_len := 0 },
      emit := { kind := .Raw, rule := 0, raw := #v[b, 0, 0, 0, 0, 0, 0, 0], raw_len := 1 } }

def specAppendTail (buf : Vector UInt8 5) (start : Nat) (rem : Nat)
    (raw : Vector UInt8 8) (out_len : Nat) : Nat → Vector UInt8 8 × Nat
  | 0 => (raw, out_len)
  | k + 1 =>
    if h1 : out_len < 8 then
      if h2 : start + (rem - (k + 1)) < 5 then
        specAppendTail buf start rem (raw.set out_len buf[start + (rem - (k + 1))] h1) (out_len + 1) k
      else (raw, out_len)
    else (raw, out_len)

def specCarryPrefix (r : Rule) : Vector UInt8 8 × UInt8 :=
  let p1 :=
    if r.carry_len ≥ 1 then (emptyRaw.set 0 r.carry[0] (by decide), (1 : UInt8))
    else (emptyRaw, (0 : UInt8))
  let p2 :=
    if r.carry_len ≥ 2 then
      if h : p1.2.toNat < 8 then (p1.1.set p1.2.toNat r.carry[1] h, p1.2 + 1) else p1
    else p1
  let p3 :=
    if r.carry_len ≥ 3 then
      if h : p2.2.toNat < 8 then (p2.1.set p2.2.toNat r.carry[2] h, p2.2 + 1) else p2
    else p2
  if r.carry_len ≥ 4 then
    if h : p3.2.toNat < 8 then (p3.1.set p3.2.toNat r.carry[3] h, p3.2 + 1) else p3
  else p3

def padRawTo5 (raw : Vector UInt8 8) (out_len : UInt8) (b : UInt8) : Vector UInt8 5 :=
  let v0 : Vector UInt8 5 := #v[raw[0], raw[1], raw[2], raw[3], 0]
  if h : out_len.toNat < 5 then v0.set out_len.toNat b h else v0

def specStepTail (first : Emit) (raw : Vector UInt8 8) (out_len : UInt8) (b : UInt8)
    (rules : Array Rule) : Step_Result :=
  if out_len ≤ 4 then
    let tbuf := padRawTo5 raw out_len b
    let tlen := out_len + 1
    let tm := specMatch tbuf tlen rules
    if tm.has_longer && tlen ≤ 4 then
      { next := { pending := vec4From5 tbuf, pending_len := tlen },
        first := first, second := noneEmit, third := noneEmit }
    else if tm.matched == tlen then
      if h : tm.rule.toNat < rules.size then
        let r2 := rules[tm.rule.toNat]
        { next := { pending := r2.carry, pending_len := r2.carry_len },
          first := first,
          second := { kind := .Rule, rule := tm.rule, raw := emptyRaw, raw_len := 0 },
          third := noneEmit }
      else
        { next := { pending := emptyPending, pending_len := 0 },
          first := first, second := noneEmit, third := noneEmit }
    else
      let sr := specStepSingle b rules
      { next := sr.next, first := first,
        second := { kind := .Raw, rule := 0, raw := raw, raw_len := out_len },
        third := sr.emit }
  else
    let sr := specStepSingle b rules
    { next := sr.next, first := first,
      second := { kind := .Raw, rule := 0, raw := raw, raw_len := out_len },
      third := sr.emit }

def specStep (s : State) (b : UInt8) (rules : Array Rule) : Step_Result :=
  let buf := padStateTo5 s b
  let buf_len := s.pending_len + 1
  let m := specMatch buf buf_len rules
  if m.has_longer && buf_len ≤ 4 then
    { next := { pending := vec4From5 buf, pending_len := buf_len },
      first := noneEmit, second := noneEmit, third := noneEmit }
  else if m.matched > 0 then
    if h : m.rule.toNat < rules.size then
      let r := rules[m.rule.toNat]
      let first : Emit := { kind := .Rule, rule := m.rule, raw := emptyRaw, raw_len := 0 }
      if m.matched == buf_len then
        { next := { pending := r.carry, pending_len := r.carry_len },
          first := first, second := noneEmit, third := noneEmit }
      else
        let rem_prefix := buf_len - m.matched - 1
        if r.carry_len == 0 && rem_prefix == 0 then
          let sr := specStepSingle b rules
          { next := sr.next, first := first, second := sr.emit, third := noneEmit }
        else
          let cp := specCarryPrefix r
          let ap := specAppendTail buf m.matched.toNat rem_prefix.toNat cp.1 cp.2.toNat rem_prefix.toNat
          specStepTail first ap.1 (UInt8.ofNat ap.2) b rules
    else
      { next := { pending := emptyPending, pending_len := 0 },
        first := noneEmit, second := noneEmit, third := noneEmit }
  else if buf_len == 2 && buf[0] == BYTE_N && buf[1] == BYTE_N then
    { next := { pending := emptyPending, pending_len := 0 },
      first := { kind := .Syllabic_N, rule := 0, raw := emptyRaw, raw_len := 0 },
      second := noneEmit, third := noneEmit }
  else if buf_len == 2 && buf[0] == buf[1] && isDoubleConsonant buf[0] then
    { next := { pending := #v[buf[1], 0, 0, 0], pending_len := 1 },
      first := { kind := .Small_Tsu, rule := 0, raw := emptyRaw, raw_len := 0 },
      second := noneEmit, third := noneEmit }
  else if buf_len == 2 && buf[0] == BYTE_N && isNTrigger buf[1] then
    let sr := specStepSingle buf[1] rules
    { next := sr.next,
      first := { kind := .Syllabic_N, rule := 0, raw := emptyRaw, raw_len := 0 },
      second := sr.emit, third := noneEmit }
  else if s.pending_len == 0 then
    { next := { pending := emptyPending, pending_len := 0 },
      first := { kind := .Raw, rule := 0, raw := #v[b, 0, 0, 0, 0, 0, 0, 0], raw_len := 1 },
      second := noneEmit, third := noneEmit }
  else
    let sr := specStepSingle b rules
    { next := sr.next,
      first := { kind := .Raw, rule := 0, raw := pad4To8 s.pending s.pending_len, raw_len := s.pending_len },
      second := sr.emit, third := noneEmit }

def specFlush (s : State) (rules : Array Rule) : Step_Result :=
  if s.pending_len == 0 then
    { next := { pending := emptyPending, pending_len := 0 },
      first := noneEmit, second := noneEmit, third := noneEmit }
  else
    let buf := padStateTo5Only s
    let m := specMatch buf s.pending_len rules
    if m.matched == s.pending_len && m.matched > 0 then
      if h : m.rule.toNat < rules.size then
        let r := rules[m.rule.toNat]
        let second : Emit :=
          if r.carry_len == 1 && r.carry[0] == BYTE_N then
            { kind := .Syllabic_N, rule := 0, raw := emptyRaw, raw_len := 0 }
          else if r.carry_len > 0 then
            { kind := .Raw, rule := 0, raw := pad4To8 r.carry r.carry_len, raw_len := r.carry_len }
          else
            noneEmit
        { next := { pending := emptyPending, pending_len := 0 },
          first := { kind := .Rule, rule := m.rule, raw := emptyRaw, raw_len := 0 },
          second := second, third := noneEmit }
      else
        { next := { pending := emptyPending, pending_len := 0 },
          first := noneEmit, second := noneEmit, third := noneEmit }
    else if s.pending_len == 1 && s.pending[0] == BYTE_N then
      { next := { pending := emptyPending, pending_len := 0 },
        first := { kind := .Syllabic_N, rule := 0, raw := emptyRaw, raw_len := 0 },
        second := noneEmit, third := noneEmit }
    else
      { next := { pending := emptyPending, pending_len := 0 },
        first := { kind := .Raw, rule := 0, raw := pad4To8 s.pending s.pending_len, raw_len := s.pending_len },
        second := noneEmit, third := noneEmit }

def specErase (s : State) : Erase_Result :=
  if s.pending_len == 0 then
    { next := s, erased := false }
  else
    let nl := s.pending_len - 1
    if h : nl.toNat < 4 then
      { next := { pending := s.pending.set nl.toNat 0 h, pending_len := nl }, erased := true }
    else
      { next := s, erased := false }

-- ============================================================================
-- Low-level helper lemmas
-- ============================================================================

private theorem u8_eq {a b : UInt8} (h : a.toNat = b.toNat) : a = b :=
  UInt8.toNat_inj.mp h

private theorem u32_eq {a b : UInt32} (h : a.toNat = b.toNat) : a = b :=
  UInt32.toNat_inj.mp h

private theorem u8_add_ok {a b : UInt8} (h : a.toNat + b.toNat < 256) :
    raven_add_u8 a b = .ok (a + b) := by
  unfold raven_add_u8; simp [h]

private theorem u8_sub_ok {a b : UInt8} (h : b.toNat ≤ a.toNat) :
    raven_sub_u8 a b = .ok (a - b) := by
  unfold raven_sub_u8; simp [h]

private theorem u32_add_ok {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    raven_add_u32 a b = .ok (a + b) := by
  unfold raven_add_u32; simp [h]

private theorem u32_len_ok {n : Nat} (h : n ≤ 4294967295) :
    raven_len_u32 n = .ok (UInt32.ofNat n) := by
  unfold raven_len_u32; simp [h]

private theorem aget_ok_val {α : Type} (v : Array α) (i : Nat) (h : i < v.size) :
    raven_aget v (i : Int) = .ok v[i] := by
  unfold raven_aget
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (v.size : Int) := by omega
  simp [hc]

private theorem vget_ok_val {α : Type} {n : Nat} (v : Vector α n) (i : Nat) (h : i < n) :
    raven_vget v (i : Int) = .ok v[i] := by
  unfold raven_vget
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (n : Int) := by omega
  simp [hc]

private theorem vset_ok_val {α : Type} {n : Nat} (v : Vector α n) (i : Nat) (x : α) (h : i < n) :
    raven_vset v (i : Int) x = .ok (v.set i x h) := by
  unfold raven_vset
  have hc : 0 ≤ (i : Int) ∧ (i : Int) < (n : Int) := by omega
  simp [hc]

private theorem vget4_0 (v : Vector UInt8 4) : raven_vget v (0 : Int) = .ok v[0] := vget_ok_val v 0 (by decide)
private theorem vget4_1 (v : Vector UInt8 4) : raven_vget v (1 : Int) = .ok v[1] := vget_ok_val v 1 (by decide)
private theorem vget4_2 (v : Vector UInt8 4) : raven_vget v (2 : Int) = .ok v[2] := vget_ok_val v 2 (by decide)
private theorem vget4_3 (v : Vector UInt8 4) : raven_vget v (3 : Int) = .ok v[3] := vget_ok_val v 3 (by decide)

private theorem vget5_0 (v : Vector UInt8 5) : raven_vget v (0 : Int) = .ok v[0] := vget_ok_val v 0 (by decide)
private theorem vget5_1 (v : Vector UInt8 5) : raven_vget v (1 : Int) = .ok v[1] := vget_ok_val v 1 (by decide)
private theorem vget5_2 (v : Vector UInt8 5) : raven_vget v (2 : Int) = .ok v[2] := vget_ok_val v 2 (by decide)
private theorem vget5_3 (v : Vector UInt8 5) : raven_vget v (3 : Int) = .ok v[3] := vget_ok_val v 3 (by decide)

private theorem vget8_0 (v : Vector UInt8 8) : raven_vget v (0 : Int) = .ok v[0] := vget_ok_val v 0 (by decide)
private theorem vget8_1 (v : Vector UInt8 8) : raven_vget v (1 : Int) = .ok v[1] := vget_ok_val v 1 (by decide)
private theorem vget8_2 (v : Vector UInt8 8) : raven_vget v (2 : Int) = .ok v[2] := vget_ok_val v 2 (by decide)
private theorem vget8_3 (v : Vector UInt8 8) : raven_vget v (3 : Int) = .ok v[3] := vget_ok_val v 3 (by decide)

private theorem vset4_0 (v : Vector UInt8 4) (x : UInt8) : raven_vset v (0 : Int) x = .ok (v.set 0 x (by decide)) := vset_ok_val v 0 x (by decide)
private theorem vset4_1 (v : Vector UInt8 4) (x : UInt8) : raven_vset v (1 : Int) x = .ok (v.set 1 x (by decide)) := vset_ok_val v 1 x (by decide)
private theorem vset4_2 (v : Vector UInt8 4) (x : UInt8) : raven_vset v (2 : Int) x = .ok (v.set 2 x (by decide)) := vset_ok_val v 2 x (by decide)
private theorem vset4_3 (v : Vector UInt8 4) (x : UInt8) : raven_vset v (3 : Int) x = .ok (v.set 3 x (by decide)) := vset_ok_val v 3 x (by decide)

private theorem vset5_0 (v : Vector UInt8 5) (x : UInt8) : raven_vset v (0 : Int) x = .ok (v.set 0 x (by decide)) := vset_ok_val v 0 x (by decide)
private theorem vset5_1 (v : Vector UInt8 5) (x : UInt8) : raven_vset v (1 : Int) x = .ok (v.set 1 x (by decide)) := vset_ok_val v 1 x (by decide)
private theorem vset5_2 (v : Vector UInt8 5) (x : UInt8) : raven_vset v (2 : Int) x = .ok (v.set 2 x (by decide)) := vset_ok_val v 2 x (by decide)
private theorem vset5_3 (v : Vector UInt8 5) (x : UInt8) : raven_vset v (3 : Int) x = .ok (v.set 3 x (by decide)) := vset_ok_val v 3 x (by decide)

private theorem vset8_0 (v : Vector UInt8 8) (x : UInt8) : raven_vset v (0 : Int) x = .ok (v.set 0 x (by decide)) := vset_ok_val v 0 x (by decide)
private theorem vset8_1 (v : Vector UInt8 8) (x : UInt8) : raven_vset v (1 : Int) x = .ok (v.set 1 x (by decide)) := vset_ok_val v 1 x (by decide)
private theorem vset8_2 (v : Vector UInt8 8) (x : UInt8) : raven_vset v (2 : Int) x = .ok (v.set 2 x (by decide)) := vset_ok_val v 2 x (by decide)
private theorem vset8_3 (v : Vector UInt8 8) (x : UInt8) : raven_vset v (3 : Int) x = .ok (v.set 3 x (by decide)) := vset_ok_val v 3 x (by decide)

private theorem u32_ofNat_toNat {n : Nat} (h : n < 4294967296) :
    (UInt32.ofNat n).toNat = n := by
  simp [UInt32.toNat_ofNat', h]

private theorem u8_ofNat_toNat {n : Nat} (h : n < 256) :
    (UInt8.ofNat n).toNat = n := by
  simp [UInt8.toNat_ofNat', h]

private theorem u32_add_toNat {a b : UInt32} (h : a.toNat + b.toNat < 4294967296) :
    (a + b).toNat = a.toNat + b.toNat := by
  rw [UInt32.toNat_add]; exact Nat.mod_eq_of_lt h

private theorem u8_add_toNat {a b : UInt8} (h : a.toNat + b.toNat < 256) :
    (a + b).toNat = a.toNat + b.toNat := by
  rw [UInt8.toNat_add]; exact Nat.mod_eq_of_lt h

private theorem u8_sub_toNat {a b : UInt8} (h : b.toNat ≤ a.toNat) :
    (a - b).toNat = a.toNat - b.toNat := by
  exact UInt8.toNat_sub_of_le a b (by rw [UInt8.le_iff_toNat_le]; exact h)

private theorem u32_0_int : (((0 : UInt32).toNat : Int)) = (0 : Int) := by decide
private theorem u32_1_int : (((1 : UInt32).toNat : Int)) = (1 : Int) := by decide
private theorem u32_2_int : (((2 : UInt32).toNat : Int)) = (2 : Int) := by decide
private theorem u32_3_int : (((3 : UInt32).toNat : Int)) = (3 : Int) := by decide

private theorem u8_0_int : (((0 : UInt8).toNat : Int)) = (0 : Int) := by decide
private theorem u8_1_int : (((1 : UInt8).toNat : Int)) = (1 : Int) := by decide
private theorem u8_2_int : (((2 : UInt8).toNat : Int)) = (2 : Int) := by decide
private theorem u8_3_int : (((3 : UInt8).toNat : Int)) = (3 : Int) := by decide

private theorem u8_le4_cases (x : UInt8) (hx : x.toNat ≤ 4) :
    x = 0 ∨ x = 1 ∨ x = 2 ∨ x = 3 ∨ x = 4 := by
  have : x.toNat = 0 ∨ x.toNat = 1 ∨ x.toNat = 2 ∨ x.toNat = 3 ∨ x.toNat = 4 := by omega
  rcases this with h | h | h | h | h
  · left; exact u8_eq h
  · right; left; exact u8_eq h
  · right; right; left; exact u8_eq h
  · right; right; right; left; exact u8_eq h
  · right; right; right; right; exact u8_eq h

private theorem specMatchFrom_succ (buf : Vector UInt8 5) (buf_len : UInt8) (rules : Array Rule)
    (n : Nat) (acc : Match_Result) (h : rules.size - (n + 1) < rules.size) :
    specMatchFrom buf buf_len rules (n + 1) acc =
      specMatchFrom buf buf_len rules n
        (specMatchStep buf buf_len rules[rules.size - (n + 1)] (UInt32.ofNat (rules.size - (n + 1))) acc) := by
  simp [specMatchFrom, h]

private theorem specAppendTail_succ (buf : Vector UInt8 5) (start rem : Nat)
    (raw : Vector UInt8 8) (out_len k : Nat)
    (h1 : out_len < 8) (h2 : start + (rem - (k + 1)) < 5) :
    specAppendTail buf start rem raw out_len (k + 1) =
      specAppendTail buf start rem (raw.set out_len buf[start + (rem - (k + 1))] h1) (out_len + 1) k := by
  simp [specAppendTail, h1, h2]

-- ============================================================================
-- Properties of specMatch
-- ============================================================================

private theorem specMatchStep_inv (buf : Vector UInt8 5) (buf_len : UInt8) (r : Rule)
    (idx : UInt32) (rules : Array Rule) (acc : Match_Result)
    (hidx : idx.toNat < rules.size)
    (hacc_len : acc.matched.toNat ≤ buf_len.toNat ∧ acc.matched.toNat ≤ 4)
    (hacc_rule : acc.matched > 0 → acc.rule.toNat < rules.size) :
    let res := specMatchStep buf buf_len r idx acc
    (res.matched.toNat ≤ buf_len.toNat ∧ res.matched.toNat ≤ 4) ∧
    (res.matched > 0 → res.rule.toNat < rules.size) := by
  unfold specMatchStep
  dsimp only
  split
  · rename_i hvalid
    simp only [Bool.and_eq_true, decide_eq_true_eq] at hvalid
    split
    · split
      · rename_i hle
        split
        · refine ⟨⟨UInt8.le_iff_toNat_le.mp hle, UInt8.le_iff_toNat_le.mp hvalid.2⟩, fun _ => hidx⟩
        · exact ⟨hacc_len, hacc_rule⟩
      · exact ⟨hacc_len, hacc_rule⟩
    · exact ⟨hacc_len, hacc_rule⟩
  · exact ⟨hacc_len, hacc_rule⟩

private theorem specMatchFrom_inv (buf : Vector UInt8 5) (buf_len : UInt8) (rules : Array Rule)
    (hsize : rules.size ≤ MAX_RULES.toNat) :
    ∀ (rem : Nat) (acc : Match_Result),
      rem ≤ rules.size →
      (acc.matched.toNat ≤ buf_len.toNat ∧ acc.matched.toNat ≤ 4) →
      (acc.matched > 0 → acc.rule.toNat < rules.size) →
      let res := specMatchFrom buf buf_len rules rem acc
      (res.matched.toNat ≤ buf_len.toNat ∧ res.matched.toNat ≤ 4) ∧
      (res.matched > 0 → res.rule.toNat < rules.size) := by
  intro rem
  induction rem with
  | zero =>
    intro acc _ hlen hrule
    simpa [specMatchFrom] using And.intro hlen hrule
  | succ rem ih =>
    intro acc hrem hlen hrule
    have hmax : MAX_RULES.toNat = 4096 := by decide
    have hidx_lt : rules.size - (rem + 1) < rules.size := by omega
    have hidx_nat : (UInt32.ofNat (rules.size - (rem + 1))).toNat < rules.size := by
      rw [u32_ofNat_toNat (by omega)]; exact hidx_lt
    have hstep := specMatchStep_inv buf buf_len rules[rules.size - (rem + 1)]
      (UInt32.ofNat (rules.size - (rem + 1))) rules acc hidx_nat hlen hrule
    rw [specMatchFrom_succ buf buf_len rules rem acc hidx_lt]
    exact ih _ (by omega) hstep.1 hstep.2

private theorem specMatch_bounds (buf : Vector UInt8 5) (buf_len : UInt8) (rules : Array Rule)
    (hsize : rules.size ≤ MAX_RULES.toNat) :
    let m := specMatch buf buf_len rules
    m.matched.toNat ≤ buf_len.toNat ∧ m.matched.toNat ≤ 4 ∧ (m.matched > 0 → m.rule.toNat < rules.size) := by
  unfold specMatch
  split
  · refine ⟨by dsimp only; exact Nat.zero_le _, by decide, fun h0 => absurd h0 (by decide)⟩
  · have h := specMatchFrom_inv buf buf_len rules hsize rules.size
      { rule := NO_RULE, matched := 0, has_longer := false } (Nat.le_refl _)
      ⟨by dsimp only; exact Nat.zero_le _, by decide⟩ (fun h0 => absurd h0 (by decide))
    exact ⟨h.1.1, h.1.2, h.2⟩

-- ============================================================================
-- match (extracted as u_match)
-- ============================================================================

private theorem bool_step_false (p : Bool) (c : Bool) :
    (if c then false else p) = (p && !c) := by
  cases p <;> cases c <;> rfl

private theorem prefixEq_chain (a : Vector UInt8 4) (b : Vector UInt8 5) (cmp_len : UInt8) :
    (let eq : Bool := true
     let eq := if (if decide (cmp_len ≥ 1) then decide (a[0] ≠ b[0]) else false) then false else eq
     let eq := if (if decide (cmp_len ≥ 2) then decide (a[1] ≠ b[1]) else false) then false else eq
     let eq := if (if decide (cmp_len ≥ 3) then decide (a[2] ≠ b[2]) else false) then false else eq
     if (if decide (cmp_len ≥ 4) then decide (a[3] ≠ b[3]) else false) then false else eq) =
    prefixEq4 a b cmp_len.toNat := by
  dsimp only
  rw [bool_step_false, bool_step_false, bool_step_false, bool_step_false]
  unfold prefixEq4
  have step_eq : ∀ (k : Nat) (x y : UInt8) (m : UInt8),
      k = m.toNat →
      (!(if decide (cmp_len ≥ m) then decide (x ≠ y) else false)) =
      (if cmp_len.toNat ≥ k then x == y else true) := by
    intro k x y m hkm
    subst hkm
    have hge : decide (cmp_len ≥ m) = decide (cmp_len.toNat ≥ m.toNat) := by
      simp [UInt8.le_iff_toNat_le]
    rw [hge]
    by_cases h1 : cmp_len.toNat ≥ m.toNat
    · by_cases h2 : x = y <;> simp [h1, h2]
    · simp [h1]
  rw [step_eq 1 a[0] b[0] 1 rfl, step_eq 2 a[1] b[1] 2 rfl,
      step_eq 3 a[2] b[2] 3 rfl, step_eq 4 a[3] b[3] 4 rfl]
  simp [Bool.true_and]

private theorem ite_ok_bool (p : Prop) [Decidable p] (b : Bool) :
    (if p then (Except.ok b : Except RavenFault Bool) else Except.ok false) =
      Except.ok (if p then b else false) := by
  split <;> rfl

private theorem u_match_body_spec (buf : Vector UInt8 5) (buf_len : UInt8) (rules : Array Rule)
    (n : UInt32) (hsize : rules.size ≤ MAX_RULES.toNat) (_hn : n.toNat = rules.size)
    (best_rule : UInt32) (best_len : UInt8) (has_longer : Bool) (i : UInt32)
    (hi : i.toNat < rules.size) :
    let next := specMatchStep buf buf_len rules[i.toNat] i
      { rule := best_rule, matched := best_len, has_longer := has_longer }
    u_match__loop0_body buf buf_len rules n best_rule best_len has_longer i =
      .ok (0, none, next.rule, next.matched, next.has_longer, i + 1) := by
  have hmax : MAX_RULES.toNat = 4096 := by decide
  have hadd : i.toNat + (1 : UInt32).toNat < 4294967296 := by
    have : (1 : UInt32).toNat = 1 := by decide
    omega
  unfold u_match__loop0_body
  simp only [aget_ok_val rules i.toNat hi, u32_0_int, u32_1_int, u32_2_int, u32_3_int,
    vget4_0, vget4_1, vget4_2, vget4_3, vget5_0, vget5_1, vget5_2, vget5_3,
    u32_add_ok hadd, bind, Except.bind, pure, Except.pure, ite_ok_bool]
  unfold specMatchStep
  dsimp only
  generalize rules[i.toNat] = r
  by_cases hvalid : (decide (r.in_len > (0 : UInt8)) && decide (r.in_len ≤ (4 : UInt8))) = true
  · simp only [hvalid, ↓reduceIte]
    by_cases hblt : buf_len < r.in_len
    · have hcmp_eq : buf_len.toNat = min r.in_len.toNat buf_len.toNat := by
        have := UInt8.lt_iff_toNat_lt.mp hblt; omega
      have hchain := prefixEq_chain r.input buf buf_len
      rw [hcmp_eq] at hchain
      simp only [hblt, decide_true, ↓reduceIte]
      have hnotle : ¬ r.in_len ≤ buf_len := by
        have := UInt8.lt_iff_toNat_lt.mp hblt
        intro hc; have := UInt8.le_iff_toNat_le.mp hc; omega
      generalize hc1 : (if decide (buf_len ≥ 1) = true then decide (r.input[0] ≠ buf[0]) else false) = c1
      generalize hc2 : (if decide (buf_len ≥ 2) = true then decide (r.input[1] ≠ buf[1]) else false) = c2
      generalize hc3 : (if decide (buf_len ≥ 3) = true then decide (r.input[2] ≠ buf[2]) else false) = c3
      generalize hc4 : (if decide (buf_len ≥ 4) = true then decide (r.input[3] ≠ buf[3]) else false) = c4
      dsimp only at hchain
      rw [hc1, hc2, hc3, hc4] at hchain
      rw [← hchain]
      cases c1 <;> cases c2 <;> cases c3 <;> cases c4 <;> simp [hnotle]
    · have hcmp_eq : r.in_len.toNat = min r.in_len.toNat buf_len.toNat := by
        have : ¬ buf_len.toNat < r.in_len.toNat := fun h => hblt (UInt8.lt_iff_toNat_lt.mpr h)
        omega
      have hchain := prefixEq_chain r.input buf r.in_len
      rw [hcmp_eq] at hchain
      simp only [hblt, decide_false, Bool.false_eq_true, ↓reduceIte]
      have hle : r.in_len ≤ buf_len := by
        have : ¬ buf_len.toNat < r.in_len.toNat := fun h => hblt (UInt8.lt_iff_toNat_lt.mpr h)
        exact UInt8.le_iff_toNat_le.mpr (by omega)
      generalize hc1 : (if decide (r.in_len ≥ 1) = true then decide (r.input[0] ≠ buf[0]) else false) = c1
      generalize hc2 : (if decide (r.in_len ≥ 2) = true then decide (r.input[1] ≠ buf[1]) else false) = c2
      generalize hc3 : (if decide (r.in_len ≥ 3) = true then decide (r.input[2] ≠ buf[2]) else false) = c3
      generalize hc4 : (if decide (r.in_len ≥ 4) = true then decide (r.input[3] ≠ buf[3]) else false) = c4
      dsimp only at hchain
      rw [hc1, hc2, hc3, hc4] at hchain
      rw [← hchain]
      by_cases hgt : r.in_len > best_len <;>
      cases c1 <;> cases c2 <;> cases c3 <;> cases c4 <;> simp [hle, hgt]
  · simp [hvalid]

private theorem u_match_loop_spec (buf : Vector UInt8 5) (buf_len : UInt8) (rules : Array Rule)
    (n : UInt32) (hsize : rules.size ≤ MAX_RULES.toNat) (hn : n.toNat = rules.size) :
    ∀ (rem : Nat) (best_rule : UInt32) (best_len : UInt8) (has_longer : Bool) (i : UInt32),
      n.toNat - i.toNat = rem →
      i.toNat ≤ n.toNat →
      let res := specMatchFrom buf buf_len rules rem
        { rule := best_rule, matched := best_len, has_longer := has_longer }
      u_match__loop0 buf buf_len rules n best_rule best_len has_longer i =
        .ok (none, res.rule, res.matched, res.has_longer, n) := by
  intro rem
  induction rem with
  | zero =>
    intro best_rule best_len has_longer i hrem hi
    have heq : i = n := u32_eq (by omega)
    subst heq
    rw [u_match__loop0]
    have hnot : ¬ i < i := UInt32.lt_irrefl i
    simp [hnot, specMatchFrom, pure, Except.pure]
  | succ rem ih =>
    intro best_rule best_len has_longer i hrem hi
    have hmax : MAX_RULES.toNat = 4096 := by decide
    have hilt : i < n := by rw [UInt32.lt_iff_toNat_lt]; omega
    have hisize : i.toNat < rules.size := by omega
    have hidx_eq : rules.size - (rem + 1) = i.toNat := by omega
    have hadd_i : i.toNat + (1 : UInt32).toNat < 4294967296 := by
      have : (1 : UInt32).toNat = 1 := by decide
      omega
    have hi1 : (i + 1).toNat = i.toNat + 1 := by
      rw [u32_add_toNat hadd_i]; rfl
    have hbody := u_match_body_spec buf buf_len rules n hsize hn best_rule best_len has_longer i hisize
    dsimp only at hbody
    have hdec : u_match__loop0_m buf buf_len rules n
        (specMatchStep buf buf_len rules[i.toNat] i { rule := best_rule, matched := best_len, has_longer := has_longer }).rule
        (specMatchStep buf buf_len rules[i.toNat] i { rule := best_rule, matched := best_len, has_longer := has_longer }).matched
        (specMatchStep buf buf_len rules[i.toNat] i { rule := best_rule, matched := best_len, has_longer := has_longer }).has_longer
        (i + 1) <
        u_match__loop0_m buf buf_len rules n best_rule best_len has_longer i := by
      unfold u_match__loop0_m u_match__loop0_measure
      simp only [pure, Except.pure]
      rw [hi1]; omega
    rw [u_match__loop0]
    simp only [hilt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
      u_match__loop0_measure, pure, Except.pure, bind, Except.bind]
    have hnonneg : ¬ ((n.toNat : Int) - (i.toNat : Int) < 0) := by omega
    have hstrict : ((n.toNat : Int) - ((i + 1).toNat : Int) < (n.toNat : Int) - (i.toNat : Int)) := by
      rw [hi1]; omega
    simp only [hnonneg, ↓reduceIte, hbody, hstrict, decide_true, Bool.not_true,
      Bool.false_eq_true, hdec, ↓reduceDIte]
    have hrec := ih
      (specMatchStep buf buf_len rules[i.toNat] i { rule := best_rule, matched := best_len, has_longer := has_longer }).rule
      (specMatchStep buf buf_len rules[i.toNat] i { rule := best_rule, matched := best_len, has_longer := has_longer }).matched
      (specMatchStep buf buf_len rules[i.toNat] i { rule := best_rule, matched := best_len, has_longer := has_longer }).has_longer
      (i + 1) (by rw [hi1]; omega) (by rw [hi1]; omega)
    have hu32_i : UInt32.ofNat (rules.size - (rem + 1)) = i := by
      apply u32_eq; rw [u32_ofNat_toNat (by omega), hidx_eq]
    have hlt : rules.size - (rem + 1) < rules.size := by omega
    have hspec_eq : specMatchFrom buf buf_len rules (rem + 1)
        { rule := best_rule, matched := best_len, has_longer := has_longer } =
        specMatchFrom buf buf_len rules rem
          (specMatchStep buf buf_len rules[i.toNat] i { rule := best_rule, matched := best_len, has_longer := has_longer }) := by
      rw [specMatchFrom_succ buf buf_len rules rem _ hlt, hu32_i]
      have hre : rules[rules.size - (rem + 1)] = rules[i.toNat] := by congr 1
      rw [hre]
    rw [hspec_eq]
    exact hrec

theorem match_spec (buf : Vector UInt8 5) (buf_len : UInt8) (rules : Array Rule)
    (hrules : ValidRules rules) :
    u_match buf buf_len rules = .ok (specMatch buf buf_len rules) := by
  have hmax : MAX_RULES.toNat = 4096 := by decide
  have hsize := hrules.1
  unfold u_match specMatch
  by_cases h0 : buf_len = 0
  · simp [h0, NO_RULE, pure, Except.pure]
  · have hlen : raven_len_u32 rules.size = .ok (UInt32.ofNat rules.size) := u32_len_ok (by omega)
    have hn : (UInt32.ofNat rules.size).toNat = rules.size := u32_ofNat_toNat (by omega)
    have hloop := u_match_loop_spec buf buf_len rules (UInt32.ofNat rules.size) hsize hn
      rules.size NO_RULE 0 false 0 (by simp [hn]) (by simp)
    have h0b : (buf_len == 0) = false := by simp [h0]
    simp only [h0, h0b, decide_false, Bool.false_eq_true, ↓reduceIte, hlen, NO_RULE,
      bind, Except.bind, pure, Except.pure]
    dsimp only at hloop
    simp only [NO_RULE] at hloop
    rw [hloop]

theorem match_ok (buf : Vector UInt8 5) (buf_len : UInt8) (rules : Array Rule)
    (hrules : ValidRules rules) :
    u_match_no_fault buf buf_len rules := by
  unfold u_match_no_fault
  rw [match_spec buf buf_len rules hrules]
  rfl

theorem match_ok_witness :
    ∃ (_buf : Vector UInt8 5) (_buf_len : UInt8) (rules : Array Rule) (_ : ValidRules rules), True :=
  ⟨#v[0, 0, 0, 0, 0], 0, #[], ⟨by decide, fun _ hi => by cases hi⟩, trivial⟩

-- ============================================================================
-- step_single
-- ============================================================================

theorem step_single_spec (b : UInt8) (rules : Array Rule) (hrules : ValidRules rules) :
    step_single b rules = .ok (specStepSingle b rules) := by
  unfold step_single specStepSingle
  dsimp only
  rw [match_spec #v[b, 0, 0, 0, 0] 1 rules hrules]
  simp only [bind, Except.bind, pure, Except.pure]
  have hmb := specMatch_bounds #v[b, 0, 0, 0, 0] 1 rules hrules.1
  generalize specMatch #v[b, 0, 0, 0, 0] 1 rules = m at hmb ⊢
  by_cases hl : m.has_longer = true
  · simp [hl, noneEmit, emptyRaw]
  · simp only [hl, Bool.false_eq_true, ↓reduceIte]
    by_cases hm1 : m.matched = 1
    · have hmpos : m.matched > 0 := by rw [hm1]; decide
      have hidx : m.rule.toNat < rules.size := hmb.2.2 hmpos
      simp [hm1, hidx, aget_ok_val rules m.rule.toNat hidx, emptyRaw]
    · simp [hm1, emptyPending]

theorem step_single_ok (b : UInt8) (rules : Array Rule) (hrules : ValidRules rules) :
    step_single_no_fault b rules := by
  unfold step_single_no_fault
  rw [step_single_spec b rules hrules]
  rfl

theorem step_single_ok_witness :
    ∃ (_b : UInt8) (rules : Array Rule) (_ : ValidRules rules), True :=
  ⟨0, #[], ⟨by decide, fun _ hi => by cases hi⟩, trivial⟩

private theorem specStepSingle_valid (b : UInt8) (rules : Array Rule) (hrules : ValidRules rules) :
    ValidState (specStepSingle b rules).next := by
  unfold specStepSingle ValidState
  dsimp only
  have hmaxp : MAX_PENDING.toNat = 4 := by decide
  split
  · simp [hmaxp]
  · split
    · split
      · rename_i hidx
        exact (hrules.2 _ hidx).2.2
      · simp [hmaxp]
    · simp [hmaxp]

-- ============================================================================
-- step
-- ============================================================================

private theorem step_loop_spec (buf : Vector UInt8 5) (m : Match_Result) (rem_len : UInt8)
    (hm_rem : m.matched.toNat + rem_len.toNat ≤ 5) :
    ∀ (k : Nat) (raw : Vector UInt8 8) (out_len j : UInt8),
      rem_len.toNat - j.toNat = k →
      j.toNat ≤ rem_len.toNat →
      out_len.toNat + k ≤ 8 →
      let res := specAppendTail buf m.matched.toNat rem_len.toNat raw out_len.toNat k
      step__loop0 buf m rem_len raw out_len j =
        .ok (none, res.1, UInt8.ofNat res.2, rem_len) := by
  intro k
  induction k with
  | zero =>
    intro raw out_len j hk hj hout
    have heq : j = rem_len := u8_eq (by omega)
    subst heq
    rw [step__loop0]
    have hnot : ¬ j < j := UInt8.lt_irrefl j
    simp only [hnot, decide_false, Bool.not_false, ↓reduceIte, specAppendTail, pure, Except.pure]
    have hu : out_len = UInt8.ofNat out_len.toNat := by
      apply u8_eq; rw [u8_ofNat_toNat (by omega)]
    rw [← hu]
  | succ k ih =>
    intro raw out_len j hk hj hout
    have hjlt : j < rem_len := by rw [UInt8.lt_iff_toNat_lt]; omega
    have hout_lt : out_len.toNat < 8 := by omega
    have hadd_mj : m.matched.toNat + j.toNat < 256 := by omega
    have hmj_lt : (m.matched + j).toNat < 5 := by rw [u8_add_toNat hadd_mj]; omega
    have hadd_o : out_len.toNat + (1 : UInt8).toNat < 256 := by
      have : (1 : UInt8).toNat = 1 := by decide
      omega
    have hadd_j : j.toNat + (1 : UInt8).toNat < 256 := by
      have : (1 : UInt8).toNat = 1 := by decide
      omega
    have ho1 : (out_len + 1).toNat = out_len.toNat + 1 := by rw [u8_add_toNat hadd_o]; rfl
    have hj1 : (j + 1).toNat = j.toNat + 1 := by rw [u8_add_toNat hadd_j]; rfl
    have hmj_eq : (m.matched + j).toNat = m.matched.toNat + j.toNat := u8_add_toNat hadd_mj
    have hbuf_get : buf[(m.matched + j).toNat]'hmj_lt = buf[m.matched.toNat + j.toNat]'(by omega) := by
      congr 1
    have hbody : step__loop0_body buf m rem_len raw out_len j =
        .ok (0, none, raw.set out_len.toNat (buf[m.matched.toNat + j.toNat]'(by omega)) hout_lt, out_len + 1, j + 1) := by
      unfold step__loop0_body
      simp only [vget_ok_val raw out_len.toNat hout_lt, u8_add_ok hadd_mj,
        vget_ok_val buf (m.matched + j).toNat hmj_lt, hbuf_get,
        vset_ok_val raw out_len.toNat _ hout_lt,
        u8_add_ok hadd_o, u8_add_ok hadd_j, bind, Except.bind, pure, Except.pure]
    have hdec : step__loop0_m buf m rem_len (raw.set out_len.toNat (buf[m.matched.toNat + j.toNat]'(by omega)) hout_lt) (out_len + 1) (j + 1) <
        step__loop0_m buf m rem_len raw out_len j := by
      unfold step__loop0_m step__loop0_measure
      simp only [pure, Except.pure]
      rw [hj1]; omega
    rw [step__loop0]
    simp only [hjlt, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
      step__loop0_measure, pure, Except.pure, bind, Except.bind]
    have hnonneg : ¬ ((rem_len.toNat : Int) - (j.toNat : Int) < 0) := by omega
    have hstrict : ((rem_len.toNat : Int) - ((j + 1).toNat : Int) < (rem_len.toNat : Int) - (j.toNat : Int)) := by
      rw [hj1]; omega
    simp only [hnonneg, ↓reduceIte, hbody, hstrict, decide_true, Bool.not_true,
      Bool.false_eq_true, hdec, ↓reduceDIte]
    have hrec := ih (raw.set out_len.toNat (buf[m.matched.toNat + j.toNat]'(by omega)) hout_lt) (out_len + 1) (j + 1)
      (by rw [hj1]; omega) (by rw [hj1]; omega) (by rw [ho1]; omega)
    have hmj_lt' : m.matched.toNat + (rem_len.toNat - (k + 1)) < 5 := by omega
    have hspec : specAppendTail buf m.matched.toNat rem_len.toNat raw out_len.toNat (k + 1) =
        specAppendTail buf m.matched.toNat rem_len.toNat
          (raw.set out_len.toNat (buf[m.matched.toNat + j.toNat]'(by omega)) hout_lt) (out_len + 1).toNat k := by
      rw [specAppendTail_succ buf m.matched.toNat rem_len.toNat raw out_len.toNat k hout_lt hmj_lt', ho1]
      have hbe : buf[m.matched.toNat + (rem_len.toNat - (k + 1))]'hmj_lt' = buf[m.matched.toNat + j.toNat]'(by omega) := by
        congr 1; omega
      rw [hbe]
    rw [hspec]
    exact hrec

private theorem padStateTo5_cont (s : State) (b : UInt8) (hs : ValidState s)
    (cont : Vector UInt8 5 → Except RavenFault Step_Result) :
    (do
      let mut buf : Vector UInt8 5 := #v[0, 0, 0, 0, 0]
      if decide (s.pending_len ≥ 1) then
        let t1 := ((0 : UInt32).toNat : Int)
        let _ ← raven_vget buf t1
        let t3 ← raven_vget s.pending ((0 : UInt32).toNat : Int)
        buf := (← raven_vset buf t1 t3)
      if decide (s.pending_len ≥ 2) then
        let t4 := ((1 : UInt32).toNat : Int)
        let _ ← raven_vget buf t4
        let t6 ← raven_vget s.pending ((1 : UInt32).toNat : Int)
        buf := (← raven_vset buf t4 t6)
      if decide (s.pending_len ≥ 3) then
        let t7 := ((2 : UInt32).toNat : Int)
        let _ ← raven_vget buf t7
        let t9 ← raven_vget s.pending ((2 : UInt32).toNat : Int)
        buf := (← raven_vset buf t7 t9)
      if decide (s.pending_len ≥ 4) then
        let t10 := ((3 : UInt32).toNat : Int)
        let _ ← raven_vget buf t10
        let t12 ← raven_vget s.pending ((3 : UInt32).toNat : Int)
        buf := (← raven_vset buf t10 t12)
      let t13 := (s.pending_len.toNat : Int)
      let _ ← raven_vget buf t13
      buf := (← raven_vset buf t13 b)
      cont buf) = cont (padStateTo5 s b) := by
  have hmaxp : MAX_PENDING.toNat = 4 := by decide
  have hsl : s.pending_len.toNat < 5 := by unfold ValidState at hs; omega
  unfold padStateTo5
  by_cases h1 : s.pending_len ≥ 1 <;>
  by_cases h2 : s.pending_len ≥ 2 <;>
  by_cases h3 : s.pending_len ≥ 3 <;>
  by_cases h4 : s.pending_len ≥ 4 <;>
  simp [h1, h2, h3, h4, hsl,
    vget4_0, vget4_1, vget4_2, vget4_3, vget5_0, vget5_1, vget5_2, vget5_3,
    vset5_0, vset5_1, vset5_2, vset5_3,
    vget_ok_val _ s.pending_len.toNat hsl, vset_ok_val _ s.pending_len.toNat b hsl,
    bind, Except.bind]

private theorem padStateTo5Only_cont (s : State)
    (cont : Vector UInt8 5 → Except RavenFault Step_Result) :
    (do
      let mut buf : Vector UInt8 5 := #v[0, 0, 0, 0, 0]
      if decide (s.pending_len ≥ 1) then
        let t1 := ((0 : UInt32).toNat : Int)
        let _ ← raven_vget buf t1
        let t3 ← raven_vget s.pending ((0 : UInt32).toNat : Int)
        buf := (← raven_vset buf t1 t3)
      if decide (s.pending_len ≥ 2) then
        let t4 := ((1 : UInt32).toNat : Int)
        let _ ← raven_vget buf t4
        let t6 ← raven_vget s.pending ((1 : UInt32).toNat : Int)
        buf := (← raven_vset buf t4 t6)
      if decide (s.pending_len ≥ 3) then
        let t7 := ((2 : UInt32).toNat : Int)
        let _ ← raven_vget buf t7
        let t9 ← raven_vget s.pending ((2 : UInt32).toNat : Int)
        buf := (← raven_vset buf t7 t9)
      if decide (s.pending_len ≥ 4) then
        let t10 := ((3 : UInt32).toNat : Int)
        let _ ← raven_vget buf t10
        let t12 ← raven_vget s.pending ((3 : UInt32).toNat : Int)
        buf := (← raven_vset buf t10 t12)
      cont buf) = cont (padStateTo5Only s) := by
  unfold padStateTo5Only
  by_cases h1 : s.pending_len ≥ 1 <;>
  by_cases h2 : s.pending_len ≥ 2 <;>
  by_cases h3 : s.pending_len ≥ 3 <;>
  by_cases h4 : s.pending_len ≥ 4 <;>
  simp [h1, h2, h3, h4,
    vget4_0, vget4_1, vget4_2, vget4_3, vget5_0, vget5_1, vget5_2, vget5_3,
    vset5_0, vset5_1, vset5_2, vset5_3, bind, Except.bind]

private theorem specCarryPrefix_snd (r : Rule) (h : r.carry_len.toNat ≤ 4) :
    (specCarryPrefix r).2 = r.carry_len := by
  rcases u8_le4_cases r.carry_len h with hcl | hcl | hcl | hcl | hcl <;>
  simp [hcl, specCarryPrefix]

private theorem carryPrefix_cont (r : Rule) (h : r.carry_len.toNat ≤ 4)
    (cont : Vector UInt8 8 → UInt8 → Except RavenFault Step_Result) :
    (do
      let mut raw : (Vector UInt8 8) := #v[0, 0, 0, 0, 0, 0, 0, 0]
      let mut out_len : UInt8 := 0
      if (decide (r.carry_len ≥ 1)) then
        let t28 := (out_len.toNat : Int)
        let _ ← raven_vget raw t28
        let t30 ← (raven_vget r.carry ((0 : UInt32).toNat : Int))
        raw := (← raven_vset raw t28 t30)
        let t31 ← (raven_add_u8 out_len 1)
        out_len := t31
      if (decide (r.carry_len ≥ 2)) then
        let t32 := (out_len.toNat : Int)
        let _ ← raven_vget raw t32
        let t34 ← (raven_vget r.carry ((1 : UInt32).toNat : Int))
        raw := (← raven_vset raw t32 t34)
        let t35 ← (raven_add_u8 out_len 1)
        out_len := t35
      if (decide (r.carry_len ≥ 3)) then
        let t36 := (out_len.toNat : Int)
        let _ ← raven_vget raw t36
        let t38 ← (raven_vget r.carry ((2 : UInt32).toNat : Int))
        raw := (← raven_vset raw t36 t38)
        let t39 ← (raven_add_u8 out_len 1)
        out_len := t39
      if (decide (r.carry_len ≥ 4)) then
        let t40 := (out_len.toNat : Int)
        let _ ← raven_vget raw t40
        let t42 ← (raven_vget r.carry ((3 : UInt32).toNat : Int))
        raw := (← raven_vset raw t40 t42)
        let t43 ← (raven_add_u8 out_len 1)
        out_len := t43
      cont raw out_len) = cont (specCarryPrefix r).1 (specCarryPrefix r).2 := by
  rcases u8_le4_cases r.carry_len h with hcl | hcl | hcl | hcl | hcl <;>
  simp [hcl, specCarryPrefix, emptyRaw, vget4_0, vget4_1, vget4_2, vget4_3,
    vget8_0, vget8_1, vget8_2, vget8_3, vset8_0, vset8_1, vset8_2, vset8_3,
    u8_add_ok, bind, Except.bind]

private theorem step_tail_spec (first : Emit) (raw : Vector UInt8 8) (out_len : UInt8) (b : UInt8)
    (rules : Array Rule) (hrules : ValidRules rules) :
    (do
      if (decide (out_len ≤ (4 : UInt8))) then
        let mut tbuf : (Vector UInt8 5) := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 5))
        let t52 := ((0 : UInt32).toNat : Int)
        let _ ← raven_vget tbuf t52
        let t54 ← (raven_vget raw ((0 : UInt32).toNat : Int))
        tbuf := (← raven_vset tbuf t52 t54)
        let t55 := ((1 : UInt32).toNat : Int)
        let _ ← raven_vget tbuf t55
        let t57 ← (raven_vget raw ((1 : UInt32).toNat : Int))
        tbuf := (← raven_vset tbuf t55 t57)
        let t58 := ((2 : UInt32).toNat : Int)
        let _ ← raven_vget tbuf t58
        let t60 ← (raven_vget raw ((2 : UInt32).toNat : Int))
        tbuf := (← raven_vset tbuf t58 t60)
        let t61 := ((3 : UInt32).toNat : Int)
        let _ ← raven_vget tbuf t61
        let t63 ← (raven_vget raw ((3 : UInt32).toNat : Int))
        tbuf := (← raven_vset tbuf t61 t63)
        let t64 := (out_len.toNat : Int)
        let _ ← raven_vget tbuf t64
        tbuf := (← raven_vset tbuf t64 b)
        let tlen : UInt8 ← (raven_add_u8 out_len (1 : UInt8))
        let tm : Match_Result ← (_root_.Kana.u_match tbuf tlen rules)
        if (tm.has_longer && (decide (tlen ≤ (4 : UInt8)))) then
          let mut next_17 : State := ({ pending := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := tlen } : State)
          let t66 := ((0 : UInt32).toNat : Int)
          let _ ← raven_vget next_17.pending t66
          let t68 ← (raven_vget tbuf ((0 : UInt32).toNat : Int))
          next_17 := { next_17 with pending := (← raven_vset next_17.pending t66 t68) }
          let t69 := ((1 : UInt32).toNat : Int)
          let _ ← raven_vget next_17.pending t69
          let t71 ← (raven_vget tbuf ((1 : UInt32).toNat : Int))
          next_17 := { next_17 with pending := (← raven_vset next_17.pending t69 t71) }
          let t72 := ((2 : UInt32).toNat : Int)
          let _ ← raven_vget next_17.pending t72
          let t74 ← (raven_vget tbuf ((2 : UInt32).toNat : Int))
          next_17 := { next_17 with pending := (← raven_vset next_17.pending t72 t74) }
          let t75 := ((3 : UInt32).toNat : Int)
          let _ ← raven_vget next_17.pending t75
          let t77 ← (raven_vget tbuf ((3 : UInt32).toNat : Int))
          next_17 := { next_17 with pending := (← raven_vset next_17.pending t75 t77) }
          return ({ next := next_17, first := first, second := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
        if (decide (tm.matched = tlen)) then
          let u_r2 : Rule ← (raven_aget rules (tm.rule.toNat : Int))
          return ({ next := ({ pending := u_r2.carry, pending_len := u_r2.carry_len } : State), first := first, second := ({ kind := Emit_Kind.Rule, rule := tm.rule, raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
      let sr_19 : Single_Result ← (_root_.Kana.step_single b rules)
      return ({ next := sr_19.next, first := first, second := ({ kind := Emit_Kind.Raw, rule := (0 : UInt32), raw := raw, raw_len := out_len } : Emit), third := sr_19.emit } : Step_Result)) =
      .ok (specStepTail first raw out_len b rules) := by
  unfold specStepTail
  by_cases hole : out_len ≤ 4
  · have hol_nat : out_len.toNat ≤ 4 := UInt8.le_iff_toNat_le.mp hole
    have hol_lt5 : out_len.toNat < 5 := by omega
    have h1n : (1 : UInt8).toNat = 1 := by decide
    have hadd1 : out_len.toNat + (1 : UInt8).toNat < 256 := by omega
    have htlen_nat : (out_len + 1).toNat = out_len.toNat + 1 := by rw [u8_add_toNat hadd1, h1n]
    have htbuf_eq :
        (((((#v[(0 : UInt8), 0, 0, 0, 0] : Vector UInt8 5).set 0 raw[0] (by decide)).set 1 raw[1] (by decide)).set
            2 raw[2] (by decide)).set 3 raw[3] (by decide)).set out_len.toNat b hol_lt5 =
        padRawTo5 raw out_len b := by
      unfold padRawTo5
      simp only [hol_lt5, ↓reduceDIte]
      rfl
    simp only [hole, decide_true, ↓reduceIte, u32_0_int, u32_1_int, u32_2_int, u32_3_int,
      vget5_0, vget5_1, vget5_2, vget5_3, vget8_0, vget8_1, vget8_2, vget8_3,
      vset5_0, vset5_1, vset5_2, vset5_3,
      vget_ok_val _ out_len.toNat hol_lt5, vset_ok_val _ out_len.toNat b hol_lt5,
      htbuf_eq, u8_add_ok hadd1, match_spec (padRawTo5 raw out_len b) (out_len + 1) rules hrules,
      bind, Except.bind]
    have hmb := specMatch_bounds (padRawTo5 raw out_len b) (out_len + 1) rules hrules.1
    generalize padRawTo5 raw out_len b = tbuf at hmb ⊢
    generalize specMatch tbuf (out_len + 1) rules = tm at hmb ⊢
    by_cases htl : (tm.has_longer && decide (out_len + 1 ≤ 4)) = true
    · simp [htl, vget4_0, vget4_1, vget4_2, vget4_3,
        vset4_0, vset4_1, vset4_2, vset4_3, pure, Except.pure, noneEmit, emptyRaw, vec4From5]
    · simp only [htl, Bool.false_eq_true, ↓reduceIte]
      by_cases hteq : tm.matched = out_len + 1
      · have hmpos : tm.matched > 0 := by
          have h0n : (0 : UInt8).toNat = 0 := by decide
          change (0 : UInt8) < tm.matched
          rw [UInt8.lt_iff_toNat_lt, hteq, htlen_nat, h0n]; omega
        have hidx : tm.rule.toNat < rules.size := hmb.2.2 hmpos
        simp [hteq, hidx, aget_ok_val rules tm.rule.toNat hidx, noneEmit, emptyRaw, pure, Except.pure]
      · simp [hteq, step_single_spec b rules hrules, pure, Except.pure]
  · simp [hole, step_single_spec b rules hrules, bind, Except.bind, pure, Except.pure]

private theorem step_prefix_rest_spec (buf : Vector UInt8 5) (m : Match_Result) (r : Rule)
    (rem_prefix : UInt8) (first : Emit) (b : UInt8) (rules : Array Rule)
    (hcp_len : r.carry_len.toNat ≤ 4)
    (hremp_le3 : rem_prefix.toNat ≤ 3)
    (hm_rem : m.matched.toNat + rem_prefix.toNat ≤ 5)
    (hrules : ValidRules rules) :
    (do
      let mut raw : (Vector UInt8 8) := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8))
      let mut out_len : UInt8 := (0 : UInt8)
      if (decide (r.carry_len ≥ (1 : UInt8))) then
        let t28 := (out_len.toNat : Int)
        let _ ← raven_vget raw t28
        let t30 ← (raven_vget r.carry ((0 : UInt32).toNat : Int))
        raw := (← raven_vset raw t28 t30)
        let t31 ← (raven_add_u8 out_len (1 : UInt8))
        out_len := t31
      if (decide (r.carry_len ≥ (2 : UInt8))) then
        let t32 := (out_len.toNat : Int)
        let _ ← raven_vget raw t32
        let t34 ← (raven_vget r.carry ((1 : UInt32).toNat : Int))
        raw := (← raven_vset raw t32 t34)
        let t35 ← (raven_add_u8 out_len (1 : UInt8))
        out_len := t35
      if (decide (r.carry_len ≥ (3 : UInt8))) then
        let t36 := (out_len.toNat : Int)
        let _ ← raven_vget raw t36
        let t38 ← (raven_vget r.carry ((2 : UInt32).toNat : Int))
        raw := (← raven_vset raw t36 t38)
        let t39 ← (raven_add_u8 out_len (1 : UInt8))
        out_len := t39
      if (decide (r.carry_len ≥ (4 : UInt8))) then
        let t40 := (out_len.toNat : Int)
        let _ ← raven_vget raw t40
        let t42 ← (raven_vget r.carry ((3 : UInt32).toNat : Int))
        raw := (← raven_vset raw t40 t42)
        let t43 ← (raven_add_u8 out_len (1 : UInt8))
        out_len := t43
      let mut j : UInt8 := (0 : UInt8)
      let t51 ← step__loop0 buf m rem_prefix raw out_len j
      raw := t51.2.1
      out_len := t51.2.2.1
      j := t51.2.2.2
      if (decide (out_len ≤ (4 : UInt8))) then
        let mut tbuf : (Vector UInt8 5) := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 5))
        let t52 := ((0 : UInt32).toNat : Int)
        let _ ← raven_vget tbuf t52
        let t54 ← (raven_vget raw ((0 : UInt32).toNat : Int))
        tbuf := (← raven_vset tbuf t52 t54)
        let t55 := ((1 : UInt32).toNat : Int)
        let _ ← raven_vget tbuf t55
        let t57 ← (raven_vget raw ((1 : UInt32).toNat : Int))
        tbuf := (← raven_vset tbuf t55 t57)
        let t58 := ((2 : UInt32).toNat : Int)
        let _ ← raven_vget tbuf t58
        let t60 ← (raven_vget raw ((2 : UInt32).toNat : Int))
        tbuf := (← raven_vset tbuf t58 t60)
        let t61 := ((3 : UInt32).toNat : Int)
        let _ ← raven_vget tbuf t61
        let t63 ← (raven_vget raw ((3 : UInt32).toNat : Int))
        tbuf := (← raven_vset tbuf t61 t63)
        let t64 := (out_len.toNat : Int)
        let _ ← raven_vget tbuf t64
        tbuf := (← raven_vset tbuf t64 b)
        let mut tlen : UInt8 ← (raven_add_u8 out_len (1 : UInt8))
        let mut tm : Match_Result ← (_root_.Kana.u_match tbuf tlen rules)
        if (tm.has_longer && (decide (tlen ≤ (4 : UInt8)))) then
          let mut next_17 : State := ({ pending := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 4)), pending_len := tlen } : State)
          let t66 := ((0 : UInt32).toNat : Int)
          let _ ← raven_vget next_17.pending t66
          let t68 ← (raven_vget tbuf ((0 : UInt32).toNat : Int))
          next_17 := { next_17 with pending := (← raven_vset next_17.pending t66 t68) }
          let t69 := ((1 : UInt32).toNat : Int)
          let _ ← raven_vget next_17.pending t69
          let t71 ← (raven_vget tbuf ((1 : UInt32).toNat : Int))
          next_17 := { next_17 with pending := (← raven_vset next_17.pending t69 t71) }
          let t72 := ((2 : UInt32).toNat : Int)
          let _ ← raven_vget next_17.pending t72
          let t74 ← (raven_vget tbuf ((2 : UInt32).toNat : Int))
          next_17 := { next_17 with pending := (← raven_vset next_17.pending t72 t74) }
          let t75 := ((3 : UInt32).toNat : Int)
          let _ ← raven_vget next_17.pending t75
          let t77 ← (raven_vget tbuf ((3 : UInt32).toNat : Int))
          next_17 := { next_17 with pending := (← raven_vset next_17.pending t75 t77) }
          return ({ next := next_17, first := first, second := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
        if (decide (tm.matched = tlen)) then
          let mut u_r2 : Rule ← (raven_aget rules (tm.rule.toNat : Int))
          return ({ next := ({ pending := u_r2.carry, pending_len := u_r2.carry_len } : State), first := first, second := ({ kind := Emit_Kind.Rule, rule := tm.rule, raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit), third := ({ kind := Emit_Kind.None, rule := (0 : UInt32), raw := (#v[(0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8), (0 : UInt8)] : (Vector UInt8 8)), raw_len := (0 : UInt8) } : Emit) } : Step_Result)
      let mut sr_19 : Single_Result ← (_root_.Kana.step_single b rules)
      return ({ next := sr_19.next, first := first, second := ({ kind := Emit_Kind.Raw, rule := (0 : UInt32), raw := raw, raw_len := out_len } : Emit), third := sr_19.emit } : Step_Result)) =
      .ok (let cp := specCarryPrefix r
           let ap := specAppendTail buf m.matched.toNat rem_prefix.toNat cp.1 cp.2.toNat rem_prefix.toNat
           specStepTail first ap.1 (UInt8.ofNat ap.2) b rules) := by
  rw [carryPrefix_cont r hcp_len]
  have hcp2 : (specCarryPrefix r).2 = r.carry_len := specCarryPrefix_snd r hcp_len
  have hloop := step_loop_spec buf m rem_prefix hm_rem rem_prefix.toNat
    (specCarryPrefix r).1 (specCarryPrefix r).2 0 (by simp) (by simp) (by rw [hcp2]; omega)
  dsimp only at hloop ⊢
  rw [hloop]
  exact step_tail_spec first _ _ b rules hrules

private theorem specStepTail_valid (first : Emit) (raw : Vector UInt8 8) (out_len : UInt8) (b : UInt8)
    (rules : Array Rule) (hrules : ValidRules rules) :
    ValidState (specStepTail first raw out_len b rules).next := by
  have hmaxp : MAX_PENDING.toNat = 4 := by decide
  unfold specStepTail
  split
  · dsimp only
    split
    · rename_i hlong
      simp only [Bool.and_eq_true, decide_eq_true_eq] at hlong
      unfold ValidState
      have hle4 : (out_len + 1).toNat ≤ 4 := UInt8.le_iff_toNat_le.mp hlong.2
      dsimp only; omega
    · split
      · split
        · rename_i hidx
          exact (hrules.2 _ hidx).2.2
        · unfold ValidState; simp [hmaxp]
      · exact specStepSingle_valid b rules hrules
  · exact specStepSingle_valid b rules hrules

private theorem specStepTail_first (first : Emit) (raw : Vector UInt8 8) (out_len : UInt8) (b : UInt8)
    (rules : Array Rule) :
    (specStepTail first raw out_len b rules).first = first := by
  unfold specStepTail
  split
  · dsimp only
    split
    · rfl
    · split
      · split <;> rfl
      · rfl
  · rfl

theorem step_spec (s : State) (b : UInt8) (rules : Array Rule)
    (hs : ValidState s) (hrules : ValidRules rules) :
    step s b rules = .ok (specStep s b rules) := by
  have hmaxp : MAX_PENDING.toNat = 4 := by decide
  have h1n : (1 : UInt8).toNat = 1 := by decide
  have hsl : s.pending_len.toNat ≤ 4 := by unfold ValidState at hs; omega
  have hadd1 : s.pending_len.toNat + (1 : UInt8).toNat < 256 := by omega
  have hblen : (s.pending_len + 1).toNat = s.pending_len.toNat + 1 := by
    rw [u8_add_toNat hadd1, h1n]
  unfold step specStep
  rw [padStateTo5_cont s b hs]
  dsimp only
  simp only [u8_add_ok hadd1, match_spec (padStateTo5 s b) (s.pending_len + 1) rules hrules,
    bind, Except.bind]
  have hmb := specMatch_bounds (padStateTo5 s b) (s.pending_len + 1) rules hrules.1
  generalize padStateTo5 s b = buf at hmb ⊢
  generalize specMatch buf (s.pending_len + 1) rules = m at hmb ⊢
  by_cases hlong : (m.has_longer && decide (s.pending_len + 1 ≤ 4)) = true
  · simp [hlong, vget4_0, vget4_1, vget4_2, vget4_3, vget5_0, vget5_1, vget5_2, vget5_3,
      vset4_0, vset4_1, vset4_2, vset4_3, pure, Except.pure, noneEmit, emptyRaw, vec4From5]
  · simp only [hlong, Bool.false_eq_true, ↓reduceIte]
    by_cases hmat : m.matched > 0
    · have hidx : m.rule.toNat < rules.size := hmb.2.2 hmat
      have hrvalid := hrules.2 m.rule.toNat hidx
      simp only [hmat, decide_true, ↓reduceIte, hidx, ↓reduceDIte,
        aget_ok_val rules m.rule.toNat hidx]
      generalize rules[m.rule.toNat] = r at hrvalid ⊢
      by_cases heq : m.matched = s.pending_len + 1
      · simp [heq, noneEmit, emptyRaw, pure, Except.pure]
      · have hsub1 : m.matched.toNat ≤ (s.pending_len + 1).toNat := hmb.1
        have hlt_nat : m.matched.toNat < (s.pending_len + 1).toNat := by
          have : m.matched.toNat ≠ (s.pending_len + 1).toNat := fun h => heq (u8_eq h)
          omega
        have hrem_nat : ((s.pending_len + 1) - m.matched).toNat =
            (s.pending_len + 1).toNat - m.matched.toNat := u8_sub_toNat hsub1
        have hsub2 : (1 : UInt8).toNat ≤ ((s.pending_len + 1) - m.matched).toNat := by omega
        have hremp_nat : ((s.pending_len + 1) - m.matched - 1).toNat =
            (s.pending_len + 1).toNat - m.matched.toNat - 1 := by
          rw [u8_sub_toNat hsub2, hrem_nat, h1n]
        simp only [heq, beq_iff_eq, decide_false, Bool.false_eq_true, ↓reduceIte,
          u8_sub_ok hsub1, u8_sub_ok hsub2]
        by_cases hc0r0 : (decide (r.carry_len = 0) && decide ((s.pending_len + 1) - m.matched - 1 = 0)) = true
        · have hc0r0' : ((r.carry_len == 0) && ((s.pending_len + 1) - m.matched - 1 == 0)) = true := by
            simpa [beq_iff_eq] using hc0r0
          simp only [hc0r0, hc0r0', ↓reduceIte, step_single_spec b rules hrules,
            pure, Except.pure, noneEmit, emptyRaw]
        · have hc0r0' : ((r.carry_len == 0) && ((s.pending_len + 1) - m.matched - 1 == 0)) = false := by
            cases h : ((r.carry_len == 0) && ((s.pending_len + 1) - m.matched - 1 == 0))
            · rfl
            · exfalso; apply hc0r0; simpa [beq_iff_eq] using h
          simp only [hc0r0, hc0r0', Bool.false_eq_true, ↓reduceIte]
          have hcp_len : r.carry_len.toNat ≤ 4 := by have := hrvalid.2.2; omega
          have hremp_le3 : ((s.pending_len + 1) - m.matched - 1).toNat ≤ 3 := by
            have hmpos : m.matched.toNat ≥ 1 := by
              have := UInt8.lt_iff_toNat_lt.mp hmat; omega
            omega
          exact step_prefix_rest_spec buf m r ((s.pending_len + 1) - m.matched - 1)
            { kind := .Rule, rule := m.rule, raw := emptyRaw, raw_len := 0 } b rules
            hcp_len hremp_le3 (by omega) hrules
    · simp only [hmat, decide_false, Bool.false_eq_true, ↓reduceIte]
      by_cases hlen2 : s.pending_len + 1 = 2
      · simp only [hlen2, decide_true, beq_self_eq_true, Bool.true_and, ↓reduceIte,
          u32_0_int, u32_1_int, vget5_0, vget5_1]
        by_cases hnn : buf[0] = BYTE_N ∧ buf[1] = BYTE_N
        · simp [hnn.1, hnn.2, BYTE_N, emptyPending, emptyRaw, noneEmit, pure, Except.pure]
        · have hnn_c : (decide (buf[0] = 110) && decide (buf[1] = 110)) = false := by
            by_cases h0 : buf[0] = 110
            · have h1 : buf[1] ≠ 110 := fun hc => hnn ⟨h0, hc⟩
              simp [h0, h1]
            · simp [h0]
          have hnn_b : ((buf[0] == BYTE_N) && (buf[1] == BYTE_N)) = false := by
            simpa [BYTE_N, beq_iff_eq] using hnn_c
          simp only [hnn_c, hnn_b, Bool.false_eq_true, ↓reduceIte]
          by_cases hdc : buf[0] = buf[1] ∧ isDoubleConsonant buf[0] = true
          · have hdc_b : ((buf[0] == buf[1]) && isDoubleConsonant buf[0]) = true := by
              rw [beq_iff_eq.mpr hdc.1, Bool.true_and, hdc.2]
            unfold isDoubleConsonant BYTE_B BYTE_Z BYTE_E BYTE_I BYTE_O BYTE_U BYTE_N at hdc
            have hdc_c : (((((((decide (buf[0] = buf[1]) && decide (buf[0] ≥ 98)) && decide (buf[0] ≤ 122)) &&
                decide (buf[0] ≠ 101)) && decide (buf[0] ≠ 105)) && decide (buf[0] ≠ 111)) &&
                decide (buf[0] ≠ 117)) && decide (buf[0] ≠ 110)) = true := by
              rw [decide_eq_true hdc.1, Bool.true_and]
              simpa [bne_iff_ne] using hdc.2
            simp only [hdc_c, hdc_b, ↓reduceIte, emptyRaw, noneEmit, pure, Except.pure]
          · have hdc_c : (((((((decide (buf[0] = buf[1]) && decide (buf[0] ≥ 98)) && decide (buf[0] ≤ 122)) &&
                decide (buf[0] ≠ 101)) && decide (buf[0] ≠ 105)) && decide (buf[0] ≠ 111)) &&
                decide (buf[0] ≠ 117)) && decide (buf[0] ≠ 110)) = false := by
              unfold isDoubleConsonant BYTE_B BYTE_Z BYTE_E BYTE_I BYTE_O BYTE_U BYTE_N at hdc
              by_cases he : buf[0] = buf[1]
              · rw [decide_eq_true he, Bool.true_and]
                cases h : (((((((decide (buf[0] ≥ 98) && decide (buf[0] ≤ 122)) &&
                    decide (buf[0] ≠ 101)) && decide (buf[0] ≠ 105)) && decide (buf[0] ≠ 111)) &&
                    decide (buf[0] ≠ 117)) && decide (buf[0] ≠ 110)))
                · rfl
                · exfalso; apply hdc; exact ⟨he, by simpa [bne_iff_ne] using h⟩
              · simp [he]
            have hdc_b : ((buf[0] == buf[1]) && isDoubleConsonant buf[0]) = false := by
              by_cases he : buf[0] = buf[1]
              · have hnd : isDoubleConsonant buf[0] = false := by
                  cases h : isDoubleConsonant buf[0]
                  · rfl
                  · exfalso; exact hdc ⟨he, h⟩
                rw [beq_iff_eq.mpr he, Bool.true_and, hnd]
              · simp [he]
            simp only [hdc_c, hdc_b, Bool.false_eq_true, ↓reduceIte]
            by_cases hnt : buf[0] = BYTE_N ∧ isNTrigger buf[1] = true
            · unfold isNTrigger BYTE_A BYTE_I BYTE_U BYTE_E BYTE_O BYTE_Y at hnt
              have hnt_c : (((((((decide (buf[0] = 110) && decide (buf[1] ≠ 97)) && decide (buf[1] ≠ 105)) &&
                  decide (buf[1] ≠ 117)) && decide (buf[1] ≠ 101)) && decide (buf[1] ≠ 111)) &&
                  decide (buf[1] ≠ 121))) = true := by
                simp only [hnt.1, BYTE_N, decide_true, Bool.true_and]
                simpa [bne_iff_ne] using hnt.2
              have hnt_b : ((buf[0] == BYTE_N) && isNTrigger buf[1]) = true := by
                unfold isNTrigger BYTE_A BYTE_I BYTE_U BYTE_E BYTE_O BYTE_Y
                simp [hnt.1, hnt.2]
              simp only [hnt_c, hnt_b, ↓reduceIte, step_single_spec buf[1] rules hrules,
                pure, Except.pure, noneEmit, emptyRaw]
            · have hnt_c : (((((((decide (buf[0] = 110) && decide (buf[1] ≠ 97)) && decide (buf[1] ≠ 105)) &&
                  decide (buf[1] ≠ 117)) && decide (buf[1] ≠ 101)) && decide (buf[1] ≠ 111)) &&
                  decide (buf[1] ≠ 121))) = false := by
                unfold isNTrigger BYTE_A BYTE_I BYTE_U BYTE_E BYTE_O BYTE_Y at hnt
                by_cases h0 : buf[0] = 110
                · simp only [h0, decide_true, Bool.true_and]
                  cases h : (((((decide (buf[1] ≠ 97) && decide (buf[1] ≠ 105)) &&
                      decide (buf[1] ≠ 117)) && decide (buf[1] ≠ 101)) && decide (buf[1] ≠ 111)) &&
                      decide (buf[1] ≠ 121))
                  · rfl
                  · exfalso; apply hnt; exact ⟨h0, by simpa [bne_iff_ne] using h⟩
                · simp [h0]
              have hnt_b : ((buf[0] == BYTE_N) && isNTrigger buf[1]) = false := by
                by_cases h0 : buf[0] = BYTE_N
                · have hnn2 : isNTrigger buf[1] = false := by
                    cases h : isNTrigger buf[1]
                    · rfl
                    · exfalso; exact hnt ⟨h0, h⟩
                  simp [h0, hnn2]
                · simp [h0]
              simp only [hnt_c, hnt_b, Bool.false_eq_true, ↓reduceIte]
              have hsp1 : s.pending_len = 1 := by
                have h2n : (s.pending_len + 1).toNat = 2 := by rw [hlen2]; rfl
                exact u8_eq (by omega)
              rw [hsp1]
              simp [pad4To8, emptyRaw, noneEmit, vget4_0, vget8_0, vset8_0,
                step_single_spec b rules hrules, pure, Except.pure]
      · have hlen2b : ((s.pending_len + 1) == 2) = false := by simp [hlen2]
        simp only [hlen2, hlen2b, decide_false, Bool.false_eq_true, Bool.false_and, ↓reduceIte]
        by_cases hsp0 : s.pending_len = 0
        · simp [hsp0, emptyPending, noneEmit, emptyRaw, pure, Except.pure]
        · rcases u8_le4_cases s.pending_len hsl with hpl | hpl | hpl | hpl | hpl
          · exact absurd hpl hsp0
          · rw [hpl]; simp [pad4To8, emptyRaw, noneEmit, vget4_0, vget8_0, vset8_0,
              step_single_spec b rules hrules, pure, Except.pure]
          · rw [hpl]; simp [pad4To8, emptyRaw, noneEmit, vget4_0, vget4_1, vget8_0, vget8_1,
              vset8_0, vset8_1, step_single_spec b rules hrules, pure, Except.pure]
          · rw [hpl]; simp [pad4To8, emptyRaw, noneEmit, vget4_0, vget4_1, vget4_2,
              vget8_0, vget8_1, vget8_2, vset8_0, vset8_1, vset8_2,
              step_single_spec b rules hrules, pure, Except.pure]
          · rw [hpl]; simp [pad4To8, emptyRaw, noneEmit, vget4_0, vget4_1, vget4_2, vget4_3,
              vget8_0, vget8_1, vget8_2, vget8_3, vset8_0, vset8_1, vset8_2, vset8_3,
              step_single_spec b rules hrules, pure, Except.pure]

private theorem padStateTo5_bytes (s : State) (b : UInt8) (hs : ValidState s) :
    bufBytes (padStateTo5 s b) (s.pending_len.toNat + 1) = stateBytes s ++ [b] := by
  have hmaxp : MAX_PENDING.toNat = 4 := by decide
  have hsl : s.pending_len.toNat ≤ 4 := by unfold ValidState at hs; omega
  have hcases := u8_le4_cases s.pending_len hsl
  rcases s with ⟨⟨⟨arr⟩, hsz⟩, plen⟩
  cases arr with
  | nil => simp at hsz
  | cons a0 r0 =>
    cases r0 with
    | nil => simp at hsz
    | cons a1 r1 =>
      cases r1 with
      | nil => simp at hsz
      | cons a2 r2 =>
        cases r2 with
        | nil => simp at hsz
        | cons a3 r3 =>
          cases r3 with
          | cons _ _ => simp at hsz
          | nil =>
            dsimp only at hcases
            rcases hcases with rfl | rfl | rfl | rfl | rfl <;> rfl

private theorem vec4From5_take (v : Vector UInt8 5) (k : Nat) (hk : k ≤ 4) :
    (vec4From5 v).toList.take k = v.toList.take k := by
  rcases v with ⟨⟨arr⟩, hsz⟩
  cases arr with
  | nil => simp at hsz
  | cons a0 r0 =>
    cases r0 with
    | nil => simp at hsz
    | cons a1 r1 =>
      cases r1 with
      | nil => simp at hsz
      | cons a2 r2 =>
        cases r2 with
        | nil => simp at hsz
        | cons a3 r3 =>
          cases r3 with
          | nil => simp at hsz
          | cons a4 r4 =>
            cases r4 with
            | cons _ _ => simp at hsz
            | nil =>
              have : k = 0 ∨ k = 1 ∨ k = 2 ∨ k = 3 ∨ k = 4 := by omega
              rcases this with rfl | rfl | rfl | rfl | rfl <;> rfl

/-- Design 5.4 `Kana.step_progress`:
    Every step succeeds on a valid state and rule table, keeps at most 4 pending bytes,
    and either emits a kana/raw output or retains every byte of `pending ++ [b]` verbatim. -/
theorem step_progress (s : State) (b : UInt8) (rules : Array Rule)
    (hs : ValidState s) (hrules : ValidRules rules) :
    ∃ res, step s b rules = .ok res ∧
      ValidState res.next ∧
      (res.first.kind ≠ .None ∨
        (res.second.kind = .None ∧
          res.third.kind = .None ∧
          res.next.pending_len.toNat = s.pending_len.toNat + 1 ∧
          stateBytes res.next = stateBytes s ++ [b])) := by
  refine ⟨specStep s b rules, step_spec s b rules hs hrules, ?_, ?_⟩
  · have hmaxp : MAX_PENDING.toNat = 4 := by decide
    unfold specStep
    dsimp only
    split
    · rename_i hlong
      simp only [Bool.and_eq_true, decide_eq_true_eq] at hlong
      unfold ValidState
      have hle4 : (s.pending_len + 1).toNat ≤ 4 := UInt8.le_iff_toNat_le.mp hlong.2
      dsimp only; omega
    · split
      · split
        · split
          · rename_i hidx _
            exact (hrules.2 _ hidx).2.2
          · split
            · exact specStepSingle_valid b rules hrules
            · exact specStepTail_valid _ _ _ b rules hrules
        · unfold ValidState; simp [hmaxp]
      · split
        · unfold ValidState; simp [hmaxp]
        · split
          · unfold ValidState; simp [hmaxp]
          · split
            · exact specStepSingle_valid _ rules hrules
            · split
              · unfold ValidState; simp [hmaxp]
              · exact specStepSingle_valid _ rules hrules
  · have hmaxp : MAX_PENDING.toNat = 4 := by decide
    have hsl : s.pending_len.toNat ≤ 4 := by unfold ValidState at hs; omega
    have hadd1 : s.pending_len.toNat + (1 : UInt8).toNat < 256 := by
      have : (1 : UInt8).toNat = 1 := by decide
      omega
    have hblen : (s.pending_len + 1).toNat = s.pending_len.toNat + 1 := by
      rw [u8_add_toNat hadd1]; rfl
    unfold specStep
    dsimp only
    split
    · rename_i hlong
      simp only [Bool.and_eq_true, decide_eq_true_eq] at hlong
      right
      refine ⟨rfl, rfl, hblen, ?_⟩
      unfold stateBytes
      dsimp only
      have hle4 : (s.pending_len + 1).toNat ≤ 4 := UInt8.le_iff_toNat_le.mp hlong.2
      rw [vec4From5_take _ _ hle4, hblen]
      exact padStateTo5_bytes s b hs
    · split
      · rename_i hmat
        have hmb := specMatch_bounds (padStateTo5 s b) (s.pending_len + 1) rules hrules.1
        have hidx : (specMatch (padStateTo5 s b) (s.pending_len + 1) rules).rule.toNat < rules.size :=
          hmb.2.2 hmat
        simp only [hidx, ↓reduceDIte]
        split
        · left; intro h; cases h
        · split
          · left; intro h; cases h
          · left; rw [specStepTail_first]; intro h; cases h
      · split
        · left; intro h; cases h
        · split
          · left; intro h; cases h
          · split
            · left; intro h; cases h
            · split <;> (left; intro h; cases h)

theorem step_ok (s : State) (b : UInt8) (rules : Array Rule)
    (hs : ValidState s) (hrules : ValidRules rules) :
    step_no_fault s b rules := by
  unfold step_no_fault
  rw [step_spec s b rules hs hrules]
  rfl

theorem step_ok_witness :
    ∃ (s : State) (_b : UInt8) (rules : Array Rule) (_ : ValidState s) (_ : ValidRules rules), True :=
  ⟨{ pending := emptyPending, pending_len := 0 }, 0, #[],
    by unfold ValidState; decide, ⟨by decide, fun _ hi => by cases hi⟩, trivial⟩

-- ============================================================================
-- flush
-- ============================================================================

theorem flush_spec (s : State) (rules : Array Rule)
    (hs : ValidState s) (hrules : ValidRules rules) :
    flush s rules = .ok (specFlush s rules) := by
  have hmaxp : MAX_PENDING.toNat = 4 := by decide
  have hsl : s.pending_len.toNat ≤ 4 := by unfold ValidState at hs; omega
  unfold flush specFlush
  by_cases h0 : s.pending_len = 0
  · simp [h0, emptyPending, noneEmit, emptyRaw, pure, Except.pure]
  · have h0b : (s.pending_len == 0) = false := by simp [h0]
    simp only [h0, h0b, decide_false, Bool.false_eq_true, ↓reduceIte]
    rw [padStateTo5Only_cont s]
    simp only [match_spec (padStateTo5Only s) s.pending_len rules hrules, bind, Except.bind]
    have hmb := specMatch_bounds (padStateTo5Only s) s.pending_len rules hrules.1
    generalize padStateTo5Only s = buf at hmb ⊢
    generalize specMatch buf s.pending_len rules = m at hmb ⊢
    by_cases hfull : m.matched = s.pending_len ∧ m.matched > 0
    · have hidx : m.rule.toNat < rules.size := hmb.2.2 hfull.2
      have hrvalid := hrules.2 m.rule.toNat hidx
      have hfull_c : (decide (m.matched = s.pending_len) && decide (m.matched > 0)) = true := by
        rw [decide_eq_true hfull.1, decide_eq_true hfull.2]; rfl
      have hfull_b : ((m.matched == s.pending_len) && decide (m.matched > 0)) = true := by
        simpa [beq_iff_eq] using hfull_c
      simp only [hfull_c, hfull_b, ↓reduceIte, hidx, ↓reduceDIte,
        aget_ok_val rules m.rule.toNat hidx]
      generalize rules[m.rule.toNat] = r at hrvalid ⊢
      have hcp_len : r.carry_len.toNat ≤ 4 := by have := hrvalid.2.2; omega
      by_cases hcn : r.carry_len = 1 ∧ r.carry[0] = BYTE_N
      · simp [hcn.1, hcn.2, BYTE_N, vget4_0, emptyPending, emptyRaw, noneEmit, pure, Except.pure]
      · have hcn_b : ((r.carry_len == 1) && (r.carry[0] == BYTE_N)) = false := by
          by_cases h1 : r.carry_len = 1
          · have hne : r.carry[0] ≠ BYTE_N := fun hc => hcn ⟨h1, hc⟩
            simp [h1, hne]
          · simp [h1]
        simp only [hcn_b, Bool.false_eq_true, ↓reduceIte]
        rcases u8_le4_cases r.carry_len hcp_len with hcl | hcl | hcl | hcl | hcl
        · rw [hcl]; simp [emptyPending, emptyRaw, noneEmit, pure, Except.pure]
        · have hne : r.carry[0] ≠ 110 := fun hc => hcn ⟨hcl, hc⟩
          rw [hcl]; simp [pad4To8, emptyPending, emptyRaw, noneEmit, vget4_0, vget8_0, vset8_0, hne, pure, Except.pure]
        · rw [hcl]; simp [pad4To8, emptyPending, emptyRaw, noneEmit,
            vget4_0, vget4_1, vget8_0, vget8_1, vset8_0, vset8_1, pure, Except.pure]
        · rw [hcl]; simp [pad4To8, emptyPending, emptyRaw, noneEmit,
            vget4_0, vget4_1, vget4_2, vget8_0, vget8_1, vget8_2, vset8_0, vset8_1, vset8_2, pure, Except.pure]
        · rw [hcl]; simp [pad4To8, emptyPending, emptyRaw, noneEmit,
            vget4_0, vget4_1, vget4_2, vget4_3, vget8_0, vget8_1, vget8_2, vget8_3,
            vset8_0, vset8_1, vset8_2, vset8_3, pure, Except.pure]
    · have hfull_c : (decide (m.matched = s.pending_len) && decide (m.matched > 0)) = false := by
        by_cases he : m.matched = s.pending_len
        · have hng : ¬ m.matched > 0 := fun h => hfull ⟨he, h⟩
          simp [hng]
        · simp [he]
      have hfull_b : ((m.matched == s.pending_len) && decide (m.matched > 0)) = false := by
        simpa [beq_iff_eq] using hfull_c
      simp only [hfull_c, hfull_b, Bool.false_eq_true, ↓reduceIte]
      by_cases hsn : s.pending_len = 1 ∧ s.pending[0] = BYTE_N
      · simp [hsn.1, hsn.2, BYTE_N, vget4_0, emptyPending, emptyRaw, noneEmit, pure, Except.pure]
      · have hsn_b : ((s.pending_len == 1) && (s.pending[0] == BYTE_N)) = false := by
          by_cases h1 : s.pending_len = 1
          · have hne : s.pending[0] ≠ BYTE_N := fun hc => hsn ⟨h1, hc⟩
            simp [h1, hne]
          · simp [h1]
        simp only [hsn_b, Bool.false_eq_true, ↓reduceIte]
        rcases u8_le4_cases s.pending_len hsl with hpl | hpl | hpl | hpl | hpl
        · exact absurd hpl h0
        · have hne : s.pending[0] ≠ 110 := fun hc => hsn ⟨hpl, hc⟩
          rw [hpl]; simp [pad4To8, emptyPending, emptyRaw, noneEmit, vget4_0, vget8_0, vset8_0, hne, pure, Except.pure]
        · rw [hpl]; simp [pad4To8, emptyPending, emptyRaw, noneEmit,
            vget4_0, vget4_1, vget8_0, vget8_1, vset8_0, vset8_1, pure, Except.pure]
        · rw [hpl]; simp [pad4To8, emptyPending, emptyRaw, noneEmit,
            vget4_0, vget4_1, vget4_2, vget8_0, vget8_1, vget8_2, vset8_0, vset8_1, vset8_2, pure, Except.pure]
        · rw [hpl]; simp [pad4To8, emptyPending, emptyRaw, noneEmit,
            vget4_0, vget4_1, vget4_2, vget4_3, vget8_0, vget8_1, vget8_2, vget8_3,
            vset8_0, vset8_1, vset8_2, vset8_3, pure, Except.pure]

/-- Design 5.4 `Kana.flush_empty`:
    After `flush`, nothing remains pending (`pending_len = 0`), and any non-empty
    pending buffer produces an emission (`first.kind ≠ .None`). -/
theorem flush_empty (s : State) (rules : Array Rule)
    (hs : ValidState s) (hrules : ValidRules rules) :
    ∃ res, flush s rules = .ok res ∧
      res.next.pending_len = 0 ∧
      (s.pending_len > 0 → res.first.kind ≠ .None) := by
  refine ⟨specFlush s rules, flush_spec s rules hs hrules, ?_, ?_⟩
  · unfold specFlush
    dsimp only
    split
    · rfl
    · split
      · split <;> rfl
      · split <;> rfl
  · intro hpos
    unfold specFlush
    have hne : (s.pending_len == 0) = false := by
      have : s.pending_len ≠ 0 := fun h => by rw [h] at hpos; exact absurd hpos (by decide)
      simp [this]
    simp only [hne, Bool.false_eq_true, ↓reduceIte]
    split
    · rename_i hfull
      simp only [Bool.and_eq_true, beq_iff_eq, decide_eq_true_eq] at hfull
      have hmb := specMatch_bounds (padStateTo5Only s) s.pending_len rules hrules.1
      have hidx := hmb.2.2 hfull.2
      simp only [hidx, ↓reduceDIte]
      intro h; cases h
    · split <;> (intro h; cases h)

theorem flush_ok (s : State) (rules : Array Rule)
    (hs : ValidState s) (hrules : ValidRules rules) :
    flush_no_fault s rules := by
  unfold flush_no_fault
  rw [flush_spec s rules hs hrules]
  rfl

theorem flush_ok_witness :
    ∃ (s : State) (rules : Array Rule) (_ : ValidState s) (_ : ValidRules rules), True :=
  ⟨{ pending := emptyPending, pending_len := 0 }, #[],
    by unfold ValidState; decide, ⟨by decide, fun _ hi => by cases hi⟩, trivial⟩

-- ============================================================================
-- erase
-- ============================================================================

theorem erase_spec (s : State) (hs : ValidState s) :
    erase s = .ok (specErase s) := by
  have hmaxp : MAX_PENDING.toNat = 4 := by decide
  have hsl : s.pending_len.toNat ≤ 4 := by unfold ValidState at hs; omega
  unfold erase specErase
  by_cases h0 : s.pending_len = 0
  · simp [h0, pure, Except.pure]
  · have h0b : (s.pending_len == 0) = false := by simp [h0]
    have hge1 : (1 : UInt8).toNat ≤ s.pending_len.toNat := by
      have : s.pending_len.toNat ≠ 0 := fun hc => h0 (u8_eq hc)
      have : (1 : UInt8).toNat = 1 := by decide
      omega
    have hsub_nat : (s.pending_len - 1).toNat = s.pending_len.toNat - 1 := u8_sub_toNat hge1
    have hlt4 : (s.pending_len - 1).toNat < 4 := by omega
    simp only [h0, h0b, decide_false, Bool.false_eq_true, ↓reduceIte,
      u8_sub_ok hge1, hlt4, ↓reduceDIte,
      vget_ok_val s.pending (s.pending_len - 1).toNat hlt4,
      vset_ok_val s.pending (s.pending_len - 1).toNat 0 hlt4,
      bind, Except.bind, pure, Except.pure]

theorem erase_ok (s : State) (hs : ValidState s) :
    erase_no_fault s := by
  unfold erase_no_fault
  rw [erase_spec s hs]
  rfl

theorem erase_ok_witness :
    ∃ (s : State) (_ : ValidState s), True :=
  ⟨{ pending := emptyPending, pending_len := 0 }, by unfold ValidState; decide, trivial⟩

-- ============================================================================
-- JIS Kana keyboard lookup (`jis_kana_lookup`, `jis_number_key`)
-- ============================================================================

/-- Independent JIS X 6002 / macOS Kana unshifted keycode table (0x00..=0x5F). -/
def specJisUnshifted (kc : Nat) : UInt32 :=
  match kc with
  | 0x00 => 0x3061 -- A -> ち
  | 0x01 => 0x3068 -- S -> と
  | 0x02 => 0x3057 -- D -> し
  | 0x03 => 0x306F -- F -> は
  | 0x04 => 0x304F -- H -> く
  | 0x05 => 0x304D -- G -> き
  | 0x06 => 0x3064 -- Z -> つ
  | 0x07 => 0x3055 -- X -> さ
  | 0x08 => 0x305D -- C -> そ
  | 0x09 => 0x3072 -- V -> ひ
  | 0x0B => 0x3053 -- B -> こ
  | 0x0C => 0x305F -- Q -> た
  | 0x0D => 0x3066 -- W -> て
  | 0x0E => 0x3044 -- E -> い
  | 0x0F => 0x3059 -- R -> す
  | 0x10 => 0x3093 -- Y -> ん
  | 0x11 => 0x304B -- T -> か
  | 0x12 => 0x306C -- 1 -> ぬ
  | 0x13 => 0x3075 -- 2 -> ふ
  | 0x14 => 0x3042 -- 3 -> あ
  | 0x15 => 0x3046 -- 4 -> う
  | 0x16 => 0x304A -- 6 -> お
  | 0x17 => 0x3048 -- 5 -> え
  | 0x18 => 0x3078 -- Equal -> へ
  | 0x19 => 0x3088 -- 9 -> よ
  | 0x1A => 0x3084 -- 7 -> や
  | 0x1B => 0x307B -- Minus -> ほ
  | 0x1C => 0x3086 -- 8 -> ゆ
  | 0x1D => 0x308F -- 0 -> わ
  | 0x1E => 0x309C -- RightBracket -> ゜
  | 0x1F => 0x3089 -- O -> ら
  | 0x20 => 0x306A -- U -> な
  | 0x21 => 0x309B -- LeftBracket -> ゛
  | 0x22 => 0x306B -- I -> に
  | 0x23 => 0x305B -- P -> せ
  | 0x25 => 0x308A -- L -> り
  | 0x26 => 0x307E -- J -> ま
  | 0x27 => 0x3051 -- Quote -> け
  | 0x28 => 0x306E -- K -> の
  | 0x29 => 0x308C -- Semicolon -> れ
  | 0x2A => 0x3080 -- Backslash -> む
  | 0x2B => 0x306D -- Comma -> ね
  | 0x2C => 0x3081 -- Slash -> め
  | 0x2D => 0x307F -- N -> み
  | 0x2E => 0x3082 -- M -> も
  | 0x2F => 0x308B -- Period -> る
  | 0x32 => 0x308D -- Grave -> ろ (ANSI fallback)
  | 0x5D => 0x30FC -- JIS_Yen -> ー
  | 0x5E => 0x308D -- JIS_Underscore -> ろ
  | 0x5F => 0x3001 -- JIS_KeypadComma -> 、
  | _ => 0

/-- Independent JIS X 6002 / macOS Kana shifted overrides (falling back to unshifted). -/
def specJisShifted (kc : Nat) : UInt32 :=
  match kc with
  | 0x06 => 0x3063 -- Shift+Z -> っ
  | 0x09 => 0x3090 -- Shift+V -> ゐ
  | 0x0E => 0x3043 -- Shift+E -> ぃ
  | 0x14 => 0x3041 -- Shift+3 -> ぁ
  | 0x15 => 0x3045 -- Shift+4 -> ぅ
  | 0x16 => 0x3049 -- Shift+6 -> ぉ
  | 0x17 => 0x3047 -- Shift+5 -> ぇ
  | 0x18 => 0x3091 -- Shift+Equal -> ゑ
  | 0x19 => 0x3087 -- Shift+9 -> ょ
  | 0x1A => 0x3083 -- Shift+7 -> ゃ
  | 0x1B => 0x30FC -- Shift+Minus -> ー (ANSI fallback)
  | 0x1C => 0x3085 -- Shift+8 -> ゅ
  | 0x1D => 0x3092 -- Shift+0 -> を
  | 0x1E => 0x300C -- Shift+RightBracket -> 「
  | 0x27 => 0x30F6 -- Shift+Quote -> ヶ
  | 0x2A => 0x300D -- Shift+Backslash -> 」
  | 0x2B => 0x3001 -- Shift+Comma -> 、
  | 0x2C => 0x30FB -- Shift+Slash -> ・
  | 0x2F => 0x3002 -- Shift+Period -> 。
  | _ => specJisUnshifted kc

def specJisKanaLookup (key_code : UInt16) (shifted : Bool) : UInt32 :=
  if key_code.toNat < JIS_KEY_TABLE_LEN.toNat then
    if shifted then specJisShifted key_code.toNat else specJisUnshifted key_code.toNat
  else
    0

private theorem jis_sh_vec_eq (k : Fin 96) :
    (#v[(12385 : UInt32), (12392 : UInt32), (12375 : UInt32), (12399 : UInt32), (12367 : UInt32), (12365 : UInt32), (12387 : UInt32), (12373 : UInt32), (12381 : UInt32), (12432 : UInt32), (0 : UInt32), (12371 : UInt32), (12383 : UInt32), (12390 : UInt32), (12355 : UInt32), (12377 : UInt32), (12435 : UInt32), (12363 : UInt32), (12396 : UInt32), (12405 : UInt32), (12353 : UInt32), (12357 : UInt32), (12361 : UInt32), (12359 : UInt32), (12433 : UInt32), (12423 : UInt32), (12419 : UInt32), (12540 : UInt32), (12421 : UInt32), (12434 : UInt32), (12300 : UInt32), (12425 : UInt32), (12394 : UInt32), (12443 : UInt32), (12395 : UInt32), (12379 : UInt32), (0 : UInt32), (12426 : UInt32), (12414 : UInt32), (12534 : UInt32), (12398 : UInt32), (12428 : UInt32), (12301 : UInt32), (12289 : UInt32), (12539 : UInt32), (12415 : UInt32), (12418 : UInt32), (12290 : UInt32), (0 : UInt32), (0 : UInt32), (12429 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (12540 : UInt32), (12429 : UInt32), (12289 : UInt32)] : Vector UInt32 96)[k.val] =
      specJisShifted k.val := by
  revert k
  decide

private theorem jis_unsh_vec_eq (k : Fin 96) :
    (#v[(12385 : UInt32), (12392 : UInt32), (12375 : UInt32), (12399 : UInt32), (12367 : UInt32), (12365 : UInt32), (12388 : UInt32), (12373 : UInt32), (12381 : UInt32), (12402 : UInt32), (0 : UInt32), (12371 : UInt32), (12383 : UInt32), (12390 : UInt32), (12356 : UInt32), (12377 : UInt32), (12435 : UInt32), (12363 : UInt32), (12396 : UInt32), (12405 : UInt32), (12354 : UInt32), (12358 : UInt32), (12362 : UInt32), (12360 : UInt32), (12408 : UInt32), (12424 : UInt32), (12420 : UInt32), (12411 : UInt32), (12422 : UInt32), (12431 : UInt32), (12444 : UInt32), (12425 : UInt32), (12394 : UInt32), (12443 : UInt32), (12395 : UInt32), (12379 : UInt32), (0 : UInt32), (12426 : UInt32), (12414 : UInt32), (12369 : UInt32), (12398 : UInt32), (12428 : UInt32), (12416 : UInt32), (12397 : UInt32), (12417 : UInt32), (12415 : UInt32), (12418 : UInt32), (12427 : UInt32), (0 : UInt32), (0 : UInt32), (12429 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (0 : UInt32), (12540 : UInt32), (12429 : UInt32), (12289 : UInt32)] : Vector UInt32 96)[k.val] =
      specJisUnshifted k.val := by
  revert k
  decide

theorem jis_kana_lookup_spec (key_code : UInt16) (shifted : Bool) :
    jis_kana_lookup key_code shifted = .ok (specJisKanaLookup key_code shifted) := by
  have hlen : JIS_KEY_TABLE_LEN.toNat = 96 := by decide
  by_cases hlt : key_code.toNat < 96
  · have hnotge : ¬ (key_code ≥ (96 : UInt16)) := by
      intro hge
      have h96 : (96 : UInt16).toNat = 96 := by decide
      have := UInt16.le_iff_toNat_le.mp hge
      omega
    unfold jis_kana_lookup specJisKanaLookup
    rw [hlen]
    cases shifted
    · simp only [hlt, hnotge, decide_false, Bool.false_eq_true, ↓reduceIte,
        vget_ok_val _ key_code.toNat hlt]
      exact congrArg Except.ok (jis_unsh_vec_eq ⟨key_code.toNat, hlt⟩)
    · simp only [hlt, hnotge, decide_false, Bool.false_eq_true, ↓reduceIte,
        vget_ok_val _ key_code.toNat hlt]
      exact congrArg Except.ok (jis_sh_vec_eq ⟨key_code.toNat, hlt⟩)
  · have hge : key_code ≥ (96 : UInt16) := UInt16.le_iff_toNat_le.mpr (by
      have : (96 : UInt16).toNat = 96 := by decide
      omega)
    unfold jis_kana_lookup specJisKanaLookup
    rw [hlen]
    simp [hlt, hge, pure, Except.pure]

theorem jis_kana_lookup_ok (key_code : UInt16) (shifted : Bool) :
    jis_kana_lookup_no_fault key_code shifted := by
  unfold jis_kana_lookup_no_fault
  rw [jis_kana_lookup_spec]
  rfl

/-- All kana and marks needed for ordinary Japanese:
    46 gojuon, 9 small kana, prolonged mark ー, voicing marks ゛゜, and 、。「」・. -/
def ordinaryJapaneseKana : List UInt32 := [
  -- あいうえお
  0x3042, 0x3044, 0x3046, 0x3048, 0x304A,
  -- かきくけこ
  0x304B, 0x304D, 0x304F, 0x3051, 0x3053,
  -- さしすせそ
  0x3055, 0x3057, 0x3059, 0x305B, 0x305D,
  -- たちつてと
  0x305F, 0x3061, 0x3064, 0x3066, 0x3068,
  -- なにぬねの
  0x306A, 0x306B, 0x306C, 0x306D, 0x306E,
  -- はひふへほ
  0x306F, 0x3072, 0x3075, 0x3078, 0x307B,
  -- まみむめも
  0x307E, 0x307F, 0x3080, 0x3081, 0x3082,
  -- やゆよ
  0x3084, 0x3086, 0x3088,
  -- らりるれろ
  0x3089, 0x308A, 0x308B, 0x308C, 0x308D,
  -- わをん
  0x308F, 0x3092, 0x3093,
  -- small kana: ぁぃぅぇぉ ゃゅょ っ
  0x3041, 0x3043, 0x3045, 0x3047, 0x3049,
  0x3083, 0x3085, 0x3087, 0x3063,
  -- prolonged mark, voicing marks, punctuation/brackets/middle dot: ー ゛ ゜ 、 。 「 」 ・
  0x30FC, 0x309B, 0x309C, 0x3001, 0x3002, 0x300C, 0x300D, 0x30FB
]

private def allTableKeys : List (UInt16 × Bool) :=
  (List.range 96).flatMap fun i => [(UInt16.ofNat i, false), (UInt16.ofNat i, true)]

private def allAnsiTableKeys : List (UInt16 × Bool) :=
  allTableKeys.filter fun p => p.1 ≠ 0x5D && p.1 ≠ 0x5E && p.1 ≠ 0x5F

private theorem ordinary_in_keys_bool :
    ordinaryJapaneseKana.all (fun c =>
      allTableKeys.any (fun p => specJisKanaLookup p.1 p.2 == c)) = true := by
  decide

private theorem ordinary_in_ansi_keys_bool :
    ordinaryJapaneseKana.all (fun c =>
      allAnsiTableKeys.any (fun p => specJisKanaLookup p.1 p.2 == c)) = true := by
  decide

private theorem allTableKeys_lt (p : UInt16 × Bool) (hp : p ∈ allTableKeys) :
    p.1.toNat < JIS_KEY_TABLE_LEN.toNat := by
  unfold allTableKeys at hp
  simp only [List.mem_flatMap, List.mem_range, List.mem_cons, List.not_mem_nil, or_false] at hp
  rcases hp with ⟨i, hi, rfl | rfl⟩ <;>
  · dsimp only
    have hlen : JIS_KEY_TABLE_LEN.toNat = 96 := by decide
    have hmod : (UInt16.ofNat i).toNat = i := by
      simp [UInt16.toNat_ofNat', Nat.mod_eq_of_lt (by omega : i < 65536)]
    omega

/-- Every kana and mark needed for ordinary Japanese can be typed through `jis_kana_lookup`. -/
theorem jis_kana_ordinary_japanese_typeable :
    ∀ c ∈ ordinaryJapaneseKana,
      ∃ (kc : UInt16) (sh : Bool),
        kc.toNat < JIS_KEY_TABLE_LEN.toNat ∧ jis_kana_lookup kc sh = .ok c := by
  intro c hc
  have hall := List.all_eq_true.mp ordinary_in_keys_bool c hc
  obtain ⟨⟨kc, sh⟩, hmem, heq⟩ := List.any_eq_true.mp hall
  have heq' : specJisKanaLookup kc sh = c := by simpa [beq_iff_eq] using heq
  refine ⟨kc, sh, allTableKeys_lt (kc, sh) hmem, ?_⟩
  rw [jis_kana_lookup_spec, heq']

/-- Every kana and mark needed for ordinary Japanese can also be typed on an ANSI keyboard
    without the JIS-only key codes 0x5D (¥), 0x5E (_), or 0x5F (JIS keypad comma). -/
theorem jis_kana_ansi_typeable :
    ∀ c ∈ ordinaryJapaneseKana,
      ∃ (kc : UInt16) (sh : Bool),
        kc.toNat < JIS_KEY_TABLE_LEN.toNat ∧
        kc ≠ 0x5D ∧ kc ≠ 0x5E ∧ kc ≠ 0x5F ∧
        jis_kana_lookup kc sh = .ok c := by
  intro c hc
  have hall := List.all_eq_true.mp ordinary_in_ansi_keys_bool c hc
  obtain ⟨⟨kc, sh⟩, hmem, heq⟩ := List.any_eq_true.mp hall
  have hfilt := List.mem_filter.mp hmem
  have hneq := hfilt.2
  simp only [Bool.and_eq_true, decide_eq_true_eq] at hneq
  have heq' : specJisKanaLookup kc sh = c := by simpa [beq_iff_eq] using heq
  refine ⟨kc, sh, allTableKeys_lt (kc, sh) hfilt.1, hneq.1.1, hneq.1.2, hneq.2, ?_⟩
  rw [jis_kana_lookup_spec, heq']

/-- Independent specification for macOS number-row virtual key codes 1..9. -/
def specJisNumberKey (key_code : UInt16) : UInt8 :=
  if key_code == 0x12 then 1
  else if key_code == 0x13 then 2
  else if key_code == 0x14 then 3
  else if key_code == 0x15 then 4
  else if key_code == 0x17 then 5
  else if key_code == 0x16 then 6
  else if key_code == 0x1A then 7
  else if key_code == 0x1C then 8
  else if key_code == 0x19 then 9
  else 0

theorem jis_number_key_spec (key_code : UInt16) :
    jis_number_key key_code = .ok (specJisNumberKey key_code) := by
  unfold jis_number_key specJisNumberKey
  by_cases h1 : key_code = 18
  · subst h1; rfl
  by_cases h2 : key_code = 19
  · subst h2; rfl
  by_cases h3 : key_code = 20
  · subst h3; rfl
  by_cases h4 : key_code = 21
  · subst h4; rfl
  by_cases h5 : key_code = 23
  · subst h5; rfl
  by_cases h6 : key_code = 22
  · subst h6; rfl
  by_cases h7 : key_code = 26
  · subst h7; rfl
  by_cases h8 : key_code = 28
  · subst h8; rfl
  by_cases h9 : key_code = 25
  · subst h9; rfl
  simp [h1, h2, h3, h4, h5, h6, h7, h8, h9, pure, Except.pure]

theorem jis_number_key_ok (key_code : UInt16) :
    jis_number_key_no_fault key_code := by
  unfold jis_number_key_no_fault
  rw [jis_number_key_spec]
  rfl

-- ============================================================================
-- Kana voicing (`apply_voicing`)
-- ============================================================================

/-- Exact list of (base, voiced) pairs for dakuten (゛), independent of offset arithmetic. -/
def dakutenPairs : List (UInt32 × UInt32) := [
  (0x3046, 0x3094), -- う -> ゔ
  (0x304B, 0x304C), (0x304D, 0x304E), (0x304F, 0x3050), (0x3051, 0x3052), (0x3053, 0x3054),
  (0x3055, 0x3056), (0x3057, 0x3058), (0x3059, 0x305A), (0x305B, 0x305C), (0x305D, 0x305E),
  (0x305F, 0x3060), (0x3061, 0x3062), (0x3064, 0x3065), (0x3066, 0x3067), (0x3068, 0x3069),
  (0x306F, 0x3070), (0x3072, 0x3073), (0x3075, 0x3076), (0x3078, 0x3079), (0x307B, 0x307C)
]

/-- Exact list of (base, half-voiced) pairs for handakuten (゜), independent of offset arithmetic. -/
def handakutenPairs : List (UInt32 × UInt32) := [
  (0x306F, 0x3071), (0x3072, 0x3074), (0x3075, 0x3077), (0x3078, 0x307A), (0x307B, 0x307D)
]

/-- Exact list of hiragana codepoints that have a precomposed dakuten (゛) form. -/
def dakutenBases : List UInt32 := dakutenPairs.map Prod.fst

/-- Exact list of hiragana codepoints that have a precomposed handakuten (゜) form. -/
def handakutenBases : List UInt32 := handakutenPairs.map Prod.fst

def lookupVoicingPair : List (UInt32 × UInt32) → UInt32 → UInt32
  | [], base => base
  | (k, v) :: rest, base => if base == k then v else lookupVoicingPair rest base

/-- Independent explicit mapping table for `apply_voicing` (no offset arithmetic). -/
def specApplyVoicing (base mark : UInt32) : UInt32 :=
  if mark == KANA_DAKUTEN then
    lookupVoicingPair dakutenPairs base
  else if mark == KANA_HANDAKUTEN then
    lookupVoicingPair handakutenPairs base
  else
    base

/-- UTF-8 byte length of a Unicode scalar codepoint. -/
def utf8EncodedLen (cp : UInt32) : Nat :=
  if cp.toNat ≤ 0x7F then 1
  else if cp.toNat ≤ 0x7FF then 2
  else if cp.toNat ≤ 0xFFFF then 3
  else 4

/-- UTF-16 code-unit length of a Unicode scalar codepoint. -/
def utf16EncodedLen (cp : UInt32) : Nat :=
  if cp.toNat ≤ 0xFFFF then 1 else 2

private theorem apply_voicing_dakuten_spec (base : UInt32) :
    apply_voicing base KANA_DAKUTEN = .ok (specApplyVoicing base KANA_DAKUTEN) := by
  unfold apply_voicing specApplyVoicing KANA_DAKUTEN dakutenPairs
  by_cases h0 : base = 0x3046
  · subst h0; rfl
  by_cases h1 : base = 0x304B
  · subst h1; rfl
  by_cases h2 : base = 0x304D
  · subst h2; rfl
  by_cases h3 : base = 0x304F
  · subst h3; rfl
  by_cases h4 : base = 0x3051
  · subst h4; rfl
  by_cases h5 : base = 0x3053
  · subst h5; rfl
  by_cases h6 : base = 0x3055
  · subst h6; rfl
  by_cases h7 : base = 0x3057
  · subst h7; rfl
  by_cases h8 : base = 0x3059
  · subst h8; rfl
  by_cases h9 : base = 0x305B
  · subst h9; rfl
  by_cases h10 : base = 0x305D
  · subst h10; rfl
  by_cases h11 : base = 0x305F
  · subst h11; rfl
  by_cases h12 : base = 0x3061
  · subst h12; rfl
  by_cases h13 : base = 0x3064
  · subst h13; rfl
  by_cases h14 : base = 0x3066
  · subst h14; rfl
  by_cases h15 : base = 0x3068
  · subst h15; rfl
  by_cases h16 : base = 0x306F
  · subst h16; rfl
  by_cases h17 : base = 0x3072
  · subst h17; rfl
  by_cases h18 : base = 0x3075
  · subst h18; rfl
  by_cases h19 : base = 0x3078
  · subst h19; rfl
  by_cases h20 : base = 0x307B
  · subst h20; rfl
  simp [lookupVoicingPair, h0, h1, h2, h3, h4, h5, h6, h7, h8, h9, h10, h11, h12, h13, h14, h15,
    h16, h17, h18, h19, h20, pure, Except.pure]

private theorem apply_voicing_handakuten_spec (base : UInt32) :
    apply_voicing base KANA_HANDAKUTEN = .ok (specApplyVoicing base KANA_HANDAKUTEN) := by
  unfold apply_voicing specApplyVoicing KANA_DAKUTEN KANA_HANDAKUTEN handakutenPairs
  by_cases h16 : base = 0x306F
  · subst h16; rfl
  by_cases h17 : base = 0x3072
  · subst h17; rfl
  by_cases h18 : base = 0x3075
  · subst h18; rfl
  by_cases h19 : base = 0x3078
  · subst h19; rfl
  by_cases h20 : base = 0x307B
  · subst h20; rfl
  have hne : ((12444 : UInt32) = (12443 : UInt32)) = False := by decide
  have hne_b : ((12444 : UInt32) == (12443 : UInt32)) = false := by decide
  simp [lookupVoicingPair, h16, h17, h18, h19, h20, hne, hne_b, pure, Except.pure]

theorem apply_voicing_spec (base mark : UInt32) :
    apply_voicing base mark = .ok (specApplyVoicing base mark) := by
  by_cases hd : mark = KANA_DAKUTEN
  · subst hd; exact apply_voicing_dakuten_spec base
  · by_cases hh : mark = KANA_HANDAKUTEN
    · subst hh; exact apply_voicing_handakuten_spec base
    · unfold KANA_DAKUTEN at hd
      unfold KANA_HANDAKUTEN at hh
      unfold apply_voicing specApplyVoicing KANA_DAKUTEN KANA_HANDAKUTEN
      have hdb : (mark == (12443 : UInt32)) = false := by simp [hd]
      have hhb : (mark == (12444 : UInt32)) = false := by simp [hh]
      simp [hd, hh, hdb, hhb, pure, Except.pure]

theorem apply_voicing_ok (base mark : UInt32) :
    apply_voicing_no_fault base mark := by
  unfold apply_voicing_no_fault
  rw [apply_voicing_spec]
  rfl

private theorem lookupVoicingPair_len (ps : List (UInt32 × UInt32)) (base : UInt32)
    (hlen : ps.all (fun p =>
      utf8EncodedLen p.2 == utf8EncodedLen p.1 && utf16EncodedLen p.2 == utf16EncodedLen p.1) = true) :
    utf8EncodedLen (lookupVoicingPair ps base) = utf8EncodedLen base ∧
    utf16EncodedLen (lookupVoicingPair ps base) = utf16EncodedLen base := by
  induction ps with
  | nil => exact ⟨rfl, rfl⟩
  | cons p rest ih =>
    simp only [List.all_cons, Bool.and_eq_true, beq_iff_eq] at hlen
    unfold lookupVoicingPair
    by_cases heq : base = p.1
    · subst heq
      simp only [beq_self_eq_true, ↓reduceIte]
      exact hlen.1
    · have hneq : (base == p.1) = false := by simp [heq]
      simp only [hneq, Bool.false_eq_true, ↓reduceIte]
      exact ih hlen.2

private theorem lookupVoicingPair_ne_iff (ps : List (UInt32 × UInt32)) (base : UInt32)
    (hne : ps.all (fun p => p.2 != p.1) = true) :
    lookupVoicingPair ps base ≠ base ↔ base ∈ ps.map Prod.fst := by
  induction ps with
  | nil => simp [lookupVoicingPair]
  | cons p rest ih =>
    simp only [List.all_cons, Bool.and_eq_true, bne_iff_ne] at hne
    unfold lookupVoicingPair
    by_cases heq : base = p.1
    · subst heq
      simp only [beq_self_eq_true, ↓reduceIte, List.map_cons, List.mem_cons, true_or, iff_true]
      exact hne.1
    · have hneq : (base == p.1) = false := by simp [heq]
      simp only [hneq, Bool.false_eq_true, ↓reduceIte, List.map_cons, List.mem_cons, heq, false_or]
      exact ih hne.2

/-- Applying ゛ or ゜ always preserves both UTF-8 byte length and UTF-16 code-unit length. -/
theorem apply_voicing_len_preserved (base mark out : UInt32)
    (h : apply_voicing base mark = .ok out) :
    utf8EncodedLen out = utf8EncodedLen base ∧ utf16EncodedLen out = utf16EncodedLen base := by
  rw [apply_voicing_spec] at h
  injection h with hout
  subst hout
  unfold specApplyVoicing
  by_cases hd : mark = KANA_DAKUTEN
  · subst hd
    simp only [beq_self_eq_true, ↓reduceIte]
    exact lookupVoicingPair_len dakutenPairs base (by decide)
  · by_cases hh : mark = KANA_HANDAKUTEN
    · subst hh
      have hdb : (KANA_HANDAKUTEN == KANA_DAKUTEN) = false := by decide
      simp only [hdb, Bool.false_eq_true, ↓reduceIte, beq_self_eq_true]
      exact lookupVoicingPair_len handakutenPairs base (by decide)
    · have hdb : (mark == KANA_DAKUTEN) = false := by simp [hd]
      have hhb : (mark == KANA_HANDAKUTEN) = false := by simp [hh]
      simp [hdb, hhb]

/-- Exact characterization of `apply_voicing`: a codepoint changes iff it is a dakuten base
    with ゛ or a handakuten base with ゜; every other `(base, mark)` pair is left unchanged. -/
theorem apply_voicing_exact_domain (base mark out : UInt32)
    (h : apply_voicing base mark = .ok out) :
    (out ≠ base ↔
      (mark = KANA_DAKUTEN ∧ base ∈ dakutenBases) ∨
      (mark = KANA_HANDAKUTEN ∧ base ∈ handakutenBases)) := by
  rw [apply_voicing_spec] at h
  injection h with hout
  subst hout
  unfold specApplyVoicing dakutenBases handakutenBases
  by_cases hd : mark = KANA_DAKUTEN
  · subst hd
    have hne : KANA_DAKUTEN ≠ KANA_HANDAKUTEN := by decide
    simp only [beq_self_eq_true, ↓reduceIte, hne, false_and, or_false, true_and]
    exact lookupVoicingPair_ne_iff dakutenPairs base (by decide)
  · by_cases hh : mark = KANA_HANDAKUTEN
    · subst hh
      have hdb : (KANA_HANDAKUTEN == KANA_DAKUTEN) = false := by decide
      simp only [hdb, Bool.false_eq_true, ↓reduceIte, beq_self_eq_true, hd, false_and, false_or, true_and]
      exact lookupVoicingPair_ne_iff handakutenPairs base (by decide)
    · have hdb : (mark == KANA_DAKUTEN) = false := by simp [hd]
      have hhb : (mark == KANA_HANDAKUTEN) = false := by simp [hh]
      simp [hd, hh, hdb, hhb]

/-- All 21 voiced and 5 half-voiced hiragana can be typed by JIS key lookup followed by `apply_voicing`. -/
def voicedAndHalfVoicedKana : List UInt32 := [
  0x3094,                                 -- ゔ
  0x304C, 0x304E, 0x3050, 0x3052, 0x3054, -- がぎぐげご
  0x3056, 0x3058, 0x305A, 0x305C, 0x305E, -- ざじずぜぞ
  0x3060, 0x3062, 0x3065, 0x3067, 0x3069, -- だぢづでど
  0x3070, 0x3073, 0x3076, 0x3079, 0x307C, -- ばびぶべぼ
  0x3071, 0x3074, 0x3077, 0x307A, 0x307D  -- ぱぴぷぺぽ
]

private theorem voiced_typeable_bool :
    voicedAndHalfVoicedKana.all (fun c =>
      allAnsiTableKeys.any (fun p1 =>
        let base := specJisKanaLookup p1.1 p1.2
        specApplyVoicing base (specJisKanaLookup 0x21 false) == c ||
        specApplyVoicing base (specJisKanaLookup 0x1E false) == c)) = true := by
  decide

theorem jis_kana_voiced_typeable :
    ∀ c ∈ voicedAndHalfVoicedKana,
      ∃ (kc1 : UInt16) (sh1 : Bool) (kc2 : UInt16) (sh2 : Bool) (base mark : UInt32),
        kc1.toNat < JIS_KEY_TABLE_LEN.toNat ∧
        kc2.toNat < JIS_KEY_TABLE_LEN.toNat ∧
        jis_kana_lookup kc1 sh1 = .ok base ∧
        jis_kana_lookup kc2 sh2 = .ok mark ∧
        apply_voicing base mark = .ok c := by
  intro c hc
  have hall := List.all_eq_true.mp voiced_typeable_bool c hc
  obtain ⟨⟨kc1, sh1⟩, hmem, hpair⟩ := List.any_eq_true.mp hall
  have hfilt := List.mem_filter.mp hmem
  have hlt1 := allTableKeys_lt (kc1, sh1) hfilt.1
  simp only [Bool.or_eq_true, beq_iff_eq] at hpair
  rcases hpair with hd | hh
  · refine ⟨kc1, sh1, 0x21, false, specJisKanaLookup kc1 sh1, specJisKanaLookup 0x21 false,
      hlt1, by decide, jis_kana_lookup_spec kc1 sh1, jis_kana_lookup_spec 0x21 false, ?_⟩
    rw [apply_voicing_spec, hd]
  · refine ⟨kc1, sh1, 0x1E, false, specJisKanaLookup kc1 sh1, specJisKanaLookup 0x1E false,
      hlt1, by decide, jis_kana_lookup_spec kc1 sh1, jis_kana_lookup_spec 0x1E false, ?_⟩
    rw [apply_voicing_spec, hh]

end Kana

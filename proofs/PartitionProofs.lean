import proofs.extracted.Partition

namespace Partition

/-- An accepted part starts at the end of the previous part, contains a key,
    and stays inside the typed key log. Its size is measured in keys. -/
theorem part_fits_spec (cursor start stop limit : UInt16) :
    part_fits cursor start stop limit = .ok true ↔
      start = cursor ∧ start.toNat < stop.toNat ∧ stop.toNat ≤ limit.toNat := by
  simp [part_fits, pure, Except.pure, UInt16.lt_iff_toNat_lt, UInt16.le_iff_toNat_le, and_assoc]

/-- A sequence of accepted parts covers exactly the half-open interval from
    its first cursor to its last. A voicing key has a key index like any other. -/
inductive Parts (limit : UInt16) : UInt16 → UInt16 → List (UInt16 × UInt16) → Prop
  | empty (cursor) : Parts limit cursor cursor []
  | cons {cursor start stop last tail}
      (fits : part_fits cursor start stop limit = .ok true)
      (rest : Parts limit stop last tail) :
      Parts limit cursor last ((start, stop) :: tail)

theorem partition_covers {limit cursor last : UInt16} {parts : List (UInt16 × UInt16)}
    (h : Parts limit cursor last parts) (key : Nat) :
    (parts.filter (fun p => p.1.toNat ≤ key && key < p.2.toNat)).length =
      (if cursor.toNat ≤ key ∧ key < last.toNat then 1 else 0) := by
  induction h with
  | empty cursor => simp
  | @cons cursor start stop last tail fits rest ih =>
    obtain ⟨rfl, hlt, _⟩ := (part_fits_spec _ _ _ _).mp fits
    have hle : stop.toNat ≤ last.toNat := by
      clear ih fits hlt
      induction rest with
      | empty => exact Nat.le_refl _
      | cons fits _ ih =>
        obtain ⟨rfl, hlt, _⟩ := (part_fits_spec _ _ _ _).mp fits
        omega
    simp only [List.filter_cons, Bool.and_eq_true, decide_eq_true_eq]
    by_cases h₁ : key < stop.toNat <;> by_cases h₂ : key < start.toNat <;>
      by_cases h₃ : key < last.toNat <;>
      simp [ih, h₁, h₂, h₃, show stop.toNat ≤ key ↔ ¬ key < stop.toNat by omega,
        show start.toNat ≤ key ↔ ¬ key < start.toNat by omega] <;> omega

/-- The specification for the native walk over explicit Japanese, mark and
    typed parts. The returned acceptance must witness `Parts limit 0 limit`
    for the entire input array, in its original order. -/
def Complete (limit : UInt16) (parts : Array Part) : Prop :=
  Parts limit 0 limit (parts.toList.map fun p => (p.start, p.stop))

private theorem complete_loop (parts : Array Part) (limit : UInt16) (count : UInt32)
    (hcount : count.toNat = parts.size) :
    ∀ (remaining : Nat) (i : UInt32) (cursor : UInt16),
      count.toNat - i.toNat = remaining →
      ∃ (answer : Option Bool) (last : UInt16) (next : UInt32),
        complete__loop0 parts limit cursor i count = .ok (answer, last, next) ∧
        (answer = some false ∧ (∀ finish, ¬ Parts limit cursor finish
          ((parts.toList.drop i.toNat).map fun p => (p.start, p.stop))) ∨
          answer = none ∧ Parts limit cursor last
            ((parts.toList.drop i.toNat).map fun p => (p.start, p.stop))) := by
  intro remaining
  induction remaining with
  | zero =>
    intro i cursor hremaining
    have hd : ¬ i < count := by
      rw [UInt32.lt_iff_toNat_lt]
      omega
    refine ⟨none, cursor, i, ?_, Or.inr ⟨rfl, ?_⟩⟩
    · rw [complete__loop0]
      simp [hd, pure, Except.pure]
    · rw [List.drop_eq_nil_of_le (by simpa using (show parts.size ≤ i.toNat by omega))]
      exact Parts.empty _
  | succ remaining ih =>
    intro i cursor hremaining
    have hi : i < count := UInt32.lt_iff_toNat_lt.mpr (by omega)
    have hb : i.toNat < parts.size := by omega
    have hnext : (i + 1).toNat = i.toNat + 1 := by
      rw [UInt32.toNat_add]
      have := UInt32.toNat_lt count
      simp only [UInt32.toNat_ofNat]
      exact Nat.mod_eq_of_lt (by omega)
    let part := parts[i.toNat]
    let fits := part.start = cursor ∧ part.start.toNat < part.stop.toNat ∧ part.stop.toNat ≤ limit.toNat
    have hget : raven_aget parts (i.toNat : Int) = .ok part := by
      simp [raven_aget, hb, part]
    have hm : ¬ ((count.toNat : Int) - (i.toNat : Int) < 0) := by omega
    by_cases h : fits
    · have hbdy : complete__loop0_body parts limit cursor i count = .ok (0, none, part.stop, i) := by
        simp [complete__loop0_body, hget, (part_fits_spec ..).mpr h,
          pure, Except.pure, bind, Except.bind]
      have hdec : complete__loop0_m parts limit part.stop (i + 1) count <
          complete__loop0_m parts limit cursor i count := by
        simp only [complete__loop0_m, complete__loop0_measure, pure, Except.pure, hnext]
        omega
      have hstep : complete__loop0 parts limit cursor i count =
          complete__loop0 parts limit part.stop (i + 1) count := by
        rw [complete__loop0]
        have hstrict : (count.toNat : Int) - ((i + 1).toNat : Int) <
            (count.toNat : Int) - (i.toNat : Int) := by omega
        simp only [hi, decide_true, Bool.not_true, Bool.false_eq_true, ↓reduceIte,
          complete__loop0_measure, hm, hbdy, pure, Except.pure, bind, Except.bind,
          ↓reduceDIte, hdec, hstrict]
        rfl
      obtain ⟨a, last, next, hloop, ha⟩ := ih (i + 1) part.stop (by omega)
      refine ⟨a, last, next, hstep.trans hloop, ?_⟩
      rcases ha with ⟨hfalse, hrest⟩ | ⟨hnone, hrest⟩
      · refine Or.inl ⟨hfalse, ?_⟩
        intro finish hparts
        rw [List.drop_eq_getElem_cons (by simpa using hb), List.map_cons, ← hnext] at hparts
        cases hparts with
        | cons _ tail => exact hrest finish tail
      · refine Or.inr ⟨hnone, ?_⟩
        rw [List.drop_eq_getElem_cons (by simpa using hb), List.map_cons, ← hnext]
        exact Parts.cons ((part_fits_spec ..).mpr h) hrest
    · have hfit : part_fits cursor part.start part.stop limit = .ok false := by
        unfold part_fits
        congr 1
        apply Bool.eq_false_of_ne_true
        intro hf
        exact h ((part_fits_spec ..).mp (congrArg Except.ok hf))
      have hbdy : complete__loop0_body parts limit cursor i count = .ok (2, some false, cursor, i) := by
        simp [complete__loop0_body, hget, hfit, pure, Except.pure, bind, Except.bind]
      refine ⟨some false, cursor, i, ?_, Or.inl ⟨rfl, ?_⟩⟩
      · rw [complete__loop0]
        simp [hi, complete__loop0_measure, hm, hbdy, pure, Except.pure, bind, Except.bind]
      · intro finish hparts
        rw [List.drop_eq_getElem_cons (by simpa using hb), List.map_cons] at hparts
        cases hparts with
        | cons hf _ => exact h ((part_fits_spec ..).mp hf)

theorem complete_spec (parts : Array Part) (limit : UInt16)
    (accepted : complete parts limit = .ok true) : Complete limit parts := by
  unfold complete at accepted
  cases hlen : raven_len_u64 parts.size with
  | error fault => simp [hlen, bind, Except.bind] at accepted
  | ok large =>
    simp only [hlen, bind, Except.bind, pure, Except.pure] at accepted
    split at accepted
    · simp at accepted
    · cases hcount : raven_len_u32 parts.size with
      | error fault => simp [hcount] at accepted
      | ok count =>
        have hn : count.toNat = parts.size := by
          unfold raven_len_u32 at hcount
          split at hcount
          · rename_i h
            cases hcount
            simp [Nat.mod_eq_of_lt (show parts.size < 2^32 by omega)]
          · simp at hcount
        obtain ⟨a, last, next, hloop, hparts⟩ := complete_loop parts limit count hn count.toNat 0 0 (by simp)
        rcases hparts with ⟨rfl, _⟩ | ⟨rfl, hparts⟩
        · simp [hcount, hloop] at accepted
        · simp [hcount, hloop] at accepted
          simpa [Complete, accepted] using hparts

theorem complete_iff (parts : Array Part) (limit : UInt16) :
    complete parts limit = .ok true ↔ Complete limit parts := by
  refine ⟨complete_spec parts limit, ?_⟩
  intro hparts
  have length_bound {start finish} {ps : List (UInt16 × UInt16)}
      (h : Parts limit start finish ps) : ps.length + start.toNat ≤ finish.toNat := by
    induction h with
    | empty => simp
    | cons fits _ ih =>
      obtain ⟨rfl, hlt, _⟩ := (part_fits_spec ..).mp fits
      simp only [List.length_cons]
      omega
  have hsize : parts.size ≤ limit.toNat := by
    simpa using length_bound hparts
  have hl := UInt16.toNat_lt limit
  have h64 : raven_len_u64 parts.size = .ok (UInt64.ofNat parts.size) := by
    simp [raven_len_u64, show parts.size ≤ 18446744073709551615 by omega]
  have hcompare : ¬ UInt64.ofNat parts.size > raven_ofint_u64 (limit.toNat : Int) := by
    rw [GT.gt, UInt64.lt_iff_toNat_lt]
    simp [raven_ofint_u64, Nat.mod_eq_of_lt (show parts.size < 2^64 by omega),
      Int.emod_eq_of_lt (by omega : 0 ≤ (limit.toNat : Int))
        (by omega : (limit.toNat : Int) < 18446744073709551616), Nat.not_lt.mpr hsize]
  have h32 : raven_len_u32 parts.size = .ok (UInt32.ofNat parts.size) := by
    simp [raven_len_u32, show parts.size ≤ 4294967295 by omega]
  have hn : (UInt32.ofNat parts.size).toNat = parts.size := by
    simp [Nat.mod_eq_of_lt (show parts.size < 2^32 by omega)]
  have end_unique {start left right} {ps : List (UInt16 × UInt16)}
      (hleft : Parts limit start left ps) (hright : Parts limit start right ps) : left = right := by
    induction hleft with
    | empty => cases hright; rfl
    | cons _ _ ih => cases hright with | cons _ tail => exact ih tail
  obtain ⟨a, last, _, hloop, hparts'⟩ :=
    complete_loop parts limit _ hn (UInt32.ofNat parts.size).toNat 0 0 (by simp)
  rcases hparts' with ⟨_, hrejected⟩ | ⟨rfl, haccepted⟩
  · exact False.elim (hrejected limit (by simpa [Complete] using hparts))
  · have heq : last = limit := end_unique (by simpa using haccepted) hparts
    simp [complete, h64, hcompare, h32, hloop, heq, bind, Except.bind, pure, Except.pure]

theorem complete_covers (parts : Array Part) (limit : UInt16)
    (accepted : complete parts limit = .ok true) (key : Nat) :
    ((parts.toList.map fun p => (p.start, p.stop)).filter
      (fun p => p.1.toNat ≤ key && key < p.2.toNat)).length = (if key < limit.toNat then 1 else 0) := by
  simpa using partition_covers (complete_spec parts limit accepted) key

theorem part_fits_ok (cursor start stop limit : UInt16) :
    part_fits_no_fault cursor start stop limit := rfl

theorem complete_ok (parts : Array Part) (limit : UInt16)
    (size_ok : parts.size < 2^64) : complete_no_fault parts limit := by
  have h64 : raven_len_u64 parts.size = .ok (UInt64.ofNat parts.size) := by
    simp [raven_len_u64, show parts.size ≤ 18446744073709551615 by omega]
  have hl : limit.toNat < 65536 := UInt16.toNat_lt limit
  have hcompare : UInt64.ofNat parts.size > raven_ofint_u64 (limit.toNat : Int) ↔
      limit.toNat < parts.size := by
    rw [GT.gt, UInt64.lt_iff_toNat_lt]
    simp [raven_ofint_u64, Nat.mod_eq_of_lt size_ok,
      Int.emod_eq_of_lt (by omega : 0 ≤ (limit.toNat : Int))
        (by omega : (limit.toNat : Int) < 18446744073709551616)]
  by_cases hsmall : limit.toNat < parts.size
  · simp [complete_no_fault, complete, h64, hcompare, hsmall, Except.toBool,
      bind, Except.bind, pure, Except.pure]
  · have hlt : parts.size < 2^32 := by omega
    have h32 : raven_len_u32 parts.size = .ok (UInt32.ofNat parts.size) := by
      simp [raven_len_u32, show parts.size ≤ 4294967295 by omega]
    have hn : (UInt32.ofNat parts.size).toNat = parts.size := by
      simp [Nat.mod_eq_of_lt hlt]
    obtain ⟨a, last, next, hloop, _⟩ :=
      complete_loop parts limit _ hn (UInt32.ofNat parts.size).toNat 0 0 (by simp)
    cases a <;> simp [complete_no_fault, complete, h64, hcompare, hsmall, h32,
      hloop, Except.toBool, bind, Except.bind, pure, Except.pure]

theorem complete_ok_witness :
    ∃ (parts : Array Part) (_ : UInt16) (_ : parts.size < 2^64), True :=
  ⟨#[], 0, by decide, trivial⟩

end Partition

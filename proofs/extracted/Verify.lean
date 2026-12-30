-- raven-ir extract-lean (raven-ir/1 lean)
-- GENERATED from Odin source. Do not edit; regenerate with `raven-ir extract-lean`.
-- source: core/verify
-- source-file: chars.odin sha256=374aa2b373cfabe52c442241d11b5cd92528cfb7aeface38445d3403b2c2a5aa
-- source-file: numeral_tables.odin sha256=bee555aef5322f36eae883a4ad0a824f4216aa8be3c704d6d08785bda1a95ef9
-- source-file: verify.odin sha256=8f87b6981f3c698a0e120297c7c79485e7cce7d44893264ec54deae515ea0756
-- overflow-default: wrap
-- fragment: advanced
-- check-invariants: false
-- body-sha256: a30dfa7ddf18d0d97db20245559c448f986cef755ea6940f29dfda901388eee6
set_option linter.unusedVariables false
namespace Verify

inductive RavenFault where
  | Div_By_Zero
  | Div_Overflow
  | Shift_Range
  | Overflow
  | Index_OOB
  | Slice_OOB
  | Len_Overflow
  | Measure_Negative
  | Measure_Not_Decreasing
  | Bound_Exceeded
  | Invariant_Violation
  deriving Repr, DecidableEq, Inhabited

def raven_ofint_u8 (i : Int) : UInt8 := UInt8.ofNat (i % 256).toNat
def raven_ofint_u32 (i : Int) : UInt32 := UInt32.ofNat (i % 4294967296).toNat
def raven_add_u32 (a b : UInt32) : Except RavenFault UInt32 := if a.toNat + b.toNat < 4294967296 then .ok (a + b) else .error .Overflow
def raven_sub_u32 (a b : UInt32) : Except RavenFault UInt32 := if b.toNat ≤ a.toNat then .ok (a - b) else .error .Overflow
def raven_mul_u32 (a b : UInt32) : Except RavenFault UInt32 := if a.toNat * b.toNat < 4294967296 then .ok (a * b) else .error .Overflow
def raven_len_u32 (n : Nat) : Except RavenFault UInt32 := if n ≤ 4294967295 then .ok (UInt32.ofNat n) else .error .Len_Overflow
def raven_ofint_u64 (i : Int) : UInt64 := UInt64.ofNat (i % 18446744073709551616).toNat
def raven_add_u64 (a b : UInt64) : Except RavenFault UInt64 := if a.toNat + b.toNat < 18446744073709551616 then .ok (a + b) else .error .Overflow
def raven_mul_u64 (a b : UInt64) : Except RavenFault UInt64 := if a.toNat * b.toNat < 18446744073709551616 then .ok (a * b) else .error .Overflow
def raven_shl_raw_u64 (a : UInt64) (n : Int) : UInt64 := raven_ofint_u64 ((a.toNat : Int) * 2 ^ n.toNat)
def raven_shr_raw_u64 (a : UInt64) (n : Int) : UInt64 := raven_ofint_u64 ((a.toNat : Int) / 2 ^ n.toNat)
def raven_shl_u64 (a : UInt64) (n : Int) : Except RavenFault UInt64 := if 0 ≤ n ∧ n < 64 then .ok (raven_shl_raw_u64 a n) else .error .Shift_Range
def raven_shr_u64 (a : UInt64) (n : Int) : Except RavenFault UInt64 := if 0 ≤ n ∧ n < 64 then .ok (raven_shr_raw_u64 a n) else .error .Shift_Range
def raven_vget {α : Type} {n : Nat} (v : Vector α n) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (n : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB
def raven_vset {α : Type} {n : Nat} (v : Vector α n) (i : Int) (x : α) : Except RavenFault (Vector α n) :=
  if h : 0 ≤ i ∧ i < (n : Int) then .ok (v.set i.toNat x (by omega)) else .error .Index_OOB
def raven_aget {α : Type} (v : Array α) (i : Int) : Except RavenFault α :=
  if h : 0 ≤ i ∧ i < (v.size : Int) then .ok (v[i.toNat]'(by omega)) else .error .Index_OOB

-- chars.odin:29:1
structure Mask where
  lo : UInt64
  hi : Bool
  deriving Repr, DecidableEq, Inhabited

-- chars.odin:37:1
structure Dict_Entry where
  surf_start : UInt16
  surf_end : UInt16
  read_off : UInt32
  read_len : UInt16
  flags : UInt8
  deriving Repr, DecidableEq, Inhabited

-- chars.odin:46:1
structure Parsed_Num where
  end_pos : UInt32
  val : UInt64
  n_digits : UInt32
  has_val : Bool
  ok : Bool
  deriving Repr, DecidableEq, Inhabited

def MAX_READING_RUNES : UInt32 := (64 : UInt32)
def MAX_SURFACE_RUNES : UInt32 := (128 : UInt32)
def MAX_KANJI_NUMERAL_RUNES : UInt32 := (32 : UInt32)
def MAX_DICT_READINGS : UInt32 := (65536 : UInt32)
def MAX_DICT_ENTRIES : UInt32 := (4096 : UInt32)
def DICT_FLAG_RENDAKU : UInt8 := (1 : UInt8)
def DICT_FLAG_SOKUON : UInt8 := (2 : UInt8)
def INVALID_DIGIT : UInt8 := (255 : UInt8)
def MAX_NUMERAL_VAL : UInt64 := (9999999999999999 : UInt64)
def ENC_KI : UInt8 := (13 : UInt8)
def ENC_KU : UInt8 := (15 : UInt8)
def ENC_CHI : UInt8 := (33 : UInt8)
def ENC_XTSU : UInt8 := (35 : UInt8)
def ENC_TSU : UInt8 := (36 : UInt8)
def LIT_ZERO : UInt64 := (19740 : UInt64)
def LIT_REI : UInt64 := (1100 : UInt64)
def LIT_MARU : UInt64 := (19262 : UInt64)
def LIT_ICHI : UInt64 := (8452 : UInt64)
def LIT_IXTSU : UInt64 := (8964 : UInt64)
def LIT_HITO : UInt64 := (10290 : UInt64)
def LIT_HI : UInt64 := (50 : UInt64)
def LIT_NI : UInt64 := (43 : UInt64)
def LIT_FUTA : UInt64 := (7989 : UInt64)
def LIT_SAN : UInt64 := (21269 : UInt64)
def LIT_MI : UInt64 := (63 : UInt64)
def LIT_MIXTSU : UInt64 := (9023 : UInt64)
def LIT_YON : UInt64 := (21320 : UInt64)
def LIT_SHI : UInt64 := (23 : UInt64)
def LIT_YO : UInt64 := (72 : UInt64)
def LIT_YOXTSU : UInt64 := (9032 : UInt64)
def LIT_GO : UInt64 := (20 : UInt64)
def LIT_ITSU : UInt64 := (9220 : UInt64)
def LIT_ROKU : UInt64 := (3917 : UInt64)
def LIT_ROXTSU : UInt64 := (9037 : UInt64)
def LIT_MU : UInt64 := (64 : UInt64)
def LIT_MUXTSU : UInt64 := (9024 : UInt64)
def LIT_NANA : UInt64 := (10794 : UInt64)
def LIT_SHICHI : UInt64 := (8471 : UInt64)
def LIT_HACHI : UInt64 := (8495 : UInt64)
def LIT_HAXTSU : UInt64 := (9007 : UInt64)
def LIT_YA : UInt64 := (68 : UInt64)
def LIT_YAXTSU : UInt64 := (9028 : UInt64)
def LIT_KYUU : UInt64 := (410893 : UInt64)
def LIT_KU : UInt64 := (15 : UInt64)
def LIT_KOKONO : UInt64 := (3019539 : UInt64)
def LIT_SEN : UInt64 := (21275 : UInt64)
def LIT_ISSEN : UInt64 := (1394287364 : UInt64)
def LIT_SANZEN : UInt64 := (1394365205 : UInt64)
def LIT_HASSEN : UInt64 := (1394287407 : UInt64)
def LIT_HYAKU : UInt64 := (1000242 : UInt64)
def LIT_IPPYAKU : UInt64 := (65551999748 : UInt64)
def LIT_SANBYAKU : UInt64 := (65551946517 : UInt64)
def LIT_ROPPYAKU : UInt64 := (65551999821 : UInt64)
def LIT_HAPPYAKU : UInt64 := (65551999791 : UInt64)
def LIT_HYAXTSU : UInt64 := (2310962 : UInt64)
def LIT_SANBYAXTSU : UInt64 := (151451292437 : UInt64)
def LIT_ROPPYAXTSU : UInt64 := (151451345741 : UInt64)
def LIT_HAPPYAXTSU : UInt64 := (151451345711 : UInt64)
def LIT_JUU : UInt64 := (410904 : UInt64)
def LIT_JUXTSU : UInt64 := (2311448 : UInt64)
def LIT_JIXTSU : UInt64 := (8984 : UInt64)
def LIT_TOO : UInt64 := (2600 : UInt64)
def LIT_MAN : UInt64 := (21310 : UInt64)
def LIT_OKU : UInt64 := (3850 : UInt64)
def LIT_CHOU : UInt64 := (411425 : UInt64)
def LIT_TSUITACHI : UInt64 := (555680804 : UInt64)
def LIT_ICHINICHI : UInt64 := (556474628 : UInt64)
def LIT_IPPI : UInt64 := (3416836 : UInt64)
def LIT_FUTSUKA : UInt64 := (730165 : UInt64)
def LIT_MIKKA : UInt64 := (729919 : UInt64)
def LIT_YOKKA : UInt64 := (729928 : UInt64)
def LIT_ITSUKA : UInt64 := (730116 : UInt64)
def LIT_MUIKA : UInt64 := (721984 : UInt64)
def LIT_NANOKA : UInt64 := (732714 : UInt64)
def LIT_NANUKA : UInt64 := (732202 : UInt64)
def LIT_YOUKA : UInt64 := (722504 : UInt64)
def LIT_KOKONOKA : UInt64 := (187568915 : UInt64)
def LIT_TOOKA : UInt64 := (723496 : UInt64)
def LIT_JUUYOKKA : UInt64 := (12246160131352 : UInt64)
def LIT_HATSUKA : UInt64 := (730159 : UInt64)
def LIT_NIJUUYOKKA : UInt64 := (3135016993626155 : UInt64)
def LIT_HITORI : UInt64 := (4859954 : UInt64)
def LIT_FUTARI : UInt64 := (4857653 : UInt64)
def LIT_HATACHI : UInt64 := (2170671 : UInt64)
def LIT_PAASENTO : UInt64 := (173192992561 : UInt64)
def LIT_DO : UInt64 := (41 : UInt64)
def LIT_TEN : UInt64 := (21286 : UInt64)
def LIT_NAKAGURO : UInt64 := (1292897066 : UInt64)
def LIT_POINTO : UInt64 := (676529213 : UInt64)
def LIT_BUNNO : UInt64 := (3035958 : UInt64)
def LIT_SURASSHU : UInt64 := (296740931865 : UInt64)

-- chars.odin:56:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def is_valid_surface_codepoint (r : UInt32) : Except RavenFault Bool := do
  if (decide (r < (32 : UInt32))) then
    return false
  if ((decide (r ≥ (127 : UInt32))) && (decide (r ≤ (159 : UInt32)))) then
    return false
  if ((decide (r ≥ (57344 : UInt32))) && (decide (r ≤ (63743 : UInt32)))) then
    return false
  return true
-- proof obligation: a call of is_valid_surface_codepoint does not fault
def is_valid_surface_codepoint_no_fault (r : UInt32) : Prop := (_root_.Verify.is_valid_surface_codepoint r).toBool = true

-- chars.odin:73:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site chars.odin:77:55: No_Overflow (u32)
-- fault site chars.odin:80:55: No_Overflow (u32)
def runes_kana_equivalent (r_read : UInt32) (r_surf : UInt32) : Except RavenFault Bool := do
  if (decide (r_read = r_surf)) then
    return true
  let t2 ← (if ((decide (r_read ≥ (12353 : UInt32))) && (decide (r_read ≤ (12438 : UInt32)))) then (do let x1 ← (raven_add_u32 r_read (96 : UInt32)); pure (decide (r_surf = x1))) else pure false)
  if t2 then
    return true
  let t4 ← (if ((decide (r_read ≥ (12449 : UInt32))) && (decide (r_read ≤ (12534 : UInt32)))) then (do let x3 ← (raven_sub_u32 r_read (96 : UInt32)); pure (decide (r_surf = x3))) else pure false)
  if t4 then
    return true
  if (((decide (r_read = (32 : UInt32))) && (decide (r_surf = (12288 : UInt32)))) || ((decide (r_read = (12288 : UInt32))) && (decide (r_surf = (32 : UInt32))))) then
    return true
  return false
-- proof obligation: a call of runes_kana_equivalent does not fault
def runes_kana_equivalent_no_fault (r_read : UInt32) (r_surf : UInt32) : Prop := (_root_.Verify.runes_kana_equivalent r_read r_surf).toBool = true

-- chars.odin:92:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site chars.odin:95:7: No_Overflow (u32)
-- fault site chars.odin:98:13: No_Overflow (u32)
-- fault site chars.odin:98:13: No_Overflow (u32)
def hira_enc_codepoint (r : UInt32) : Except RavenFault UInt8 := do
  let mut h : UInt32 := r
  if ((decide (h ≥ (12449 : UInt32))) && (decide (h ≤ (12534 : UInt32)))) then
    let t1 ← (raven_sub_u32 h (96 : UInt32))
    h := t1
  if ((decide (h ≥ (12353 : UInt32))) && (decide (h ≤ (12438 : UInt32)))) then
    let t4 ← (do let x3 ← (do let x2 ← (raven_sub_u32 h (12353 : UInt32)); (raven_add_u32 x2 (1 : UInt32))); pure (raven_ofint_u8 (x3.toNat : Int)))
    return t4
  if (decide (h = (12540 : UInt32))) then
    return (87 : UInt8)
  return (0 : UInt8)
-- proof obligation: a call of hira_enc_codepoint does not fault
def hira_enc_codepoint_no_fault (r : UInt32) : Prop := (_root_.Verify.hira_enc_codepoint r).toBool = true

-- chars.odin:109:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site chars.odin:112:7: No_Overflow (u32)
def is_voiceless_obstruent (r : UInt32) : Except RavenFault Bool := do
  let mut h : UInt32 := r
  if ((decide (h ≥ (12449 : UInt32))) && (decide (h ≤ (12534 : UInt32)))) then
    let t1 ← (raven_sub_u32 h (96 : UInt32))
    h := t1
  if (((((decide (h = (12363 : UInt32))) || (decide (h = (12365 : UInt32)))) || (decide (h = (12367 : UInt32)))) || (decide (h = (12369 : UInt32)))) || (decide (h = (12371 : UInt32)))) then
    return true
  if (((((decide (h = (12373 : UInt32))) || (decide (h = (12375 : UInt32)))) || (decide (h = (12377 : UInt32)))) || (decide (h = (12379 : UInt32)))) || (decide (h = (12381 : UInt32)))) then
    return true
  if (((((decide (h = (12383 : UInt32))) || (decide (h = (12385 : UInt32)))) || (decide (h = (12388 : UInt32)))) || (decide (h = (12390 : UInt32)))) || (decide (h = (12392 : UInt32)))) then
    return true
  if (((((decide (h = (12401 : UInt32))) || (decide (h = (12404 : UInt32)))) || (decide (h = (12407 : UInt32)))) || (decide (h = (12410 : UInt32)))) || (decide (h = (12413 : UInt32)))) then
    return true
  return false
-- proof obligation: a call of is_voiceless_obstruent does not fault
def is_voiceless_obstruent_no_fault (r : UInt32) : Prop := (_root_.Verify.is_voiceless_obstruent r).toBool = true

-- chars.odin:136:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site chars.odin:139:7: No_Overflow (u32)
-- fault site chars.odin:143:10: No_Overflow (u32)
-- fault site chars.odin:147:10: No_Overflow (u32)
-- fault site chars.odin:151:10: No_Overflow (u32)
-- fault site chars.odin:155:10: No_Overflow (u32)
-- fault site chars.odin:159:10: No_Overflow (u32)
-- fault site chars.odin:163:10: No_Overflow (u32)
def rendaku_unvoice (r : UInt32) : Except RavenFault UInt32 := do
  let mut h : UInt32 := r
  if ((decide (h ≥ (12449 : UInt32))) && (decide (h ≤ (12534 : UInt32)))) then
    let t1 ← (raven_sub_u32 h (96 : UInt32))
    h := t1
  if (((((decide (h = (12364 : UInt32))) || (decide (h = (12366 : UInt32)))) || (decide (h = (12368 : UInt32)))) || (decide (h = (12370 : UInt32)))) || (decide (h = (12372 : UInt32)))) then
    let t2 ← (raven_sub_u32 h (1 : UInt32))
    return t2
  if (((((decide (h = (12374 : UInt32))) || (decide (h = (12376 : UInt32)))) || (decide (h = (12378 : UInt32)))) || (decide (h = (12380 : UInt32)))) || (decide (h = (12382 : UInt32)))) then
    let t3 ← (raven_sub_u32 h (1 : UInt32))
    return t3
  if ((decide (h = (12384 : UInt32))) || (decide (h = (12386 : UInt32)))) then
    let t4 ← (raven_sub_u32 h (1 : UInt32))
    return t4
  if (((decide (h = (12389 : UInt32))) || (decide (h = (12391 : UInt32)))) || (decide (h = (12393 : UInt32)))) then
    let t5 ← (raven_sub_u32 h (1 : UInt32))
    return t5
  if (((((decide (h = (12400 : UInt32))) || (decide (h = (12403 : UInt32)))) || (decide (h = (12406 : UInt32)))) || (decide (h = (12409 : UInt32)))) || (decide (h = (12412 : UInt32)))) then
    let t6 ← (raven_sub_u32 h (1 : UInt32))
    return t6
  if (((((decide (h = (12401 : UInt32))) || (decide (h = (12404 : UInt32)))) || (decide (h = (12407 : UInt32)))) || (decide (h = (12410 : UInt32)))) || (decide (h = (12413 : UInt32)))) then
    let t7 ← (raven_sub_u32 h (2 : UInt32))
    return t7
  return (0 : UInt32)
-- proof obligation: a call of rendaku_unvoice does not fault
def rendaku_unvoice_no_fault (r : UInt32) : Prop := (_root_.Verify.rendaku_unvoice r).toBool = true

-- chars.odin:172:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site chars.odin:175:14: No_Overflow (u32)
-- fault site chars.odin:178:14: No_Overflow (u32)
def digit_value (r : UInt32) (is_kanji : Bool) : Except RavenFault UInt8 := do
  if (!is_kanji) then
    if ((decide (r ≥ (48 : UInt32))) && (decide (r ≤ (57 : UInt32)))) then
      let t2 ← (do let x1 ← (raven_sub_u32 r (48 : UInt32)); pure (raven_ofint_u8 (x1.toNat : Int)))
      return t2
    if ((decide (r ≥ (65296 : UInt32))) && (decide (r ≤ (65305 : UInt32)))) then
      let t4 ← (do let x3 ← (raven_sub_u32 r (65296 : UInt32)); pure (raven_ofint_u8 (x3.toNat : Int)))
      return t4
    return (255 : UInt8)
  if ((decide (r = (12295 : UInt32))) || (decide (r = (38646 : UInt32)))) then
    return (0 : UInt8)
  if (decide (r = (19968 : UInt32))) then
    return (1 : UInt8)
  if (decide (r = (20108 : UInt32))) then
    return (2 : UInt8)
  if (decide (r = (19977 : UInt32))) then
    return (3 : UInt8)
  if (decide (r = (22235 : UInt32))) then
    return (4 : UInt8)
  if (decide (r = (20116 : UInt32))) then
    return (5 : UInt8)
  if (decide (r = (20845 : UInt32))) then
    return (6 : UInt8)
  if (decide (r = (19971 : UInt32))) then
    return (7 : UInt8)
  if (decide (r = (20843 : UInt32))) then
    return (8 : UInt8)
  if (decide (r = (20061 : UInt32))) then
    return (9 : UInt8)
  return (255 : UInt8)
-- proof obligation: a call of digit_value does not fault
def digit_value_no_fault (r : UInt32) (is_kanji : Bool) : Prop := (_root_.Verify.digit_value r is_kanji).toBool = true

def advance_lit__loop0_measure (mask : Mask) (reading : (Array UInt32)) (lit_packed : UInt64) (lit_len : UInt32) (need_voiceless : Bool) (out : Mask) (m : UInt32) (limit : UInt32) (i : UInt32) : Except RavenFault Int := pure (((limit.toNat : Int) + (1 : Int)) - (i.toNat : Int))
def advance_lit__loop0_m (mask : Mask) (reading : (Array UInt32)) (lit_packed : UInt64) (lit_len : UInt32) (need_voiceless : Bool) (out : Mask) (m : UInt32) (limit : UInt32) (i : UInt32) : Nat := match advance_lit__loop0_measure mask reading lit_packed lit_len need_voiceless out m limit i with | .ok v => v.toNat | .error _ => 0

def advance_lit__loop1_measure (reading : (Array UInt32)) (lit_packed : UInt64) (lit_len : UInt32) (i : UInt32) (ok : Bool) (k : UInt32) : Except RavenFault Int := pure ((lit_len.toNat : Int) - (k.toNat : Int))
def advance_lit__loop1_m (reading : (Array UInt32)) (lit_packed : UInt64) (lit_len : UInt32) (i : UInt32) (ok : Bool) (k : UInt32) : Nat := match advance_lit__loop1_measure reading lit_packed lit_len i ok k with | .ok v => v.toNat | .error _ => 0

def advance_lit__loop1_body (reading : (Array UInt32)) (lit_packed : UInt64) (lit_len : UInt32) (i : UInt32) (ok : Bool) (k : UInt32) : Except RavenFault (Nat × (Option Mask) × Bool × UInt32) := do
  let mut ok := ok
  let mut k := k
  let mut want : UInt8 ← (do let x6 ← (do let x5 ← (do let x4 ← (raven_mul_u32 k (8 : UInt32)); (raven_shr_u64 lit_packed (x4.toNat : Int))); pure (x5 &&& (255 : UInt64))); pure (raven_ofint_u8 (x6.toNat : Int)))
  let mut got : UInt8 ← (do let x9 ← (do let x8 ← (do let x7 ← (raven_add_u32 i k); pure (x7.toNat : Int)); (raven_aget reading x8)); (_root_.Verify.hira_enc_codepoint x9))
  if (decide (got ≠ want)) then
    ok := false
    return (1, none, ok, k)
  let t10 ← (raven_add_u32 k (1 : UInt32))
  k := t10
  return (0, none, ok, k)

def advance_lit__loop1 (reading : (Array UInt32)) (lit_packed : UInt64) (lit_len : UInt32) (i : UInt32) (ok : Bool) (k : UInt32) : Except RavenFault ((Option Mask) × Bool × UInt32) :=
  let raven_mc : Nat := advance_lit__loop1_m reading lit_packed lit_len i ok k
  do
    let mut ok := ok
    let mut k := k
    if !(decide (k < lit_len)) then
      return (none, ok, k)
    let raven_mcur ← advance_lit__loop1_measure reading lit_packed lit_len i ok k
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← advance_lit__loop1_body reading lit_packed lit_len i ok k
    ok := raven_tb.2.2.1
    k := raven_tb.2.2.2
    if raven_tb.1 == 1 then
      return (none, ok, k)
    let raven_mr := advance_lit__loop1_measure reading lit_packed lit_len i ok k
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : advance_lit__loop1_m reading lit_packed lit_len i ok k < raven_mc then
      advance_lit__loop1 reading lit_packed lit_len i ok k
    else
      if (decide (k < lit_len)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, ok, k)
termination_by advance_lit__loop1_m reading lit_packed lit_len i ok k
decreasing_by all_goals exact h

def advance_lit__loop0_body (mask : Mask) (reading : (Array UInt32)) (lit_packed : UInt64) (lit_len : UInt32) (need_voiceless : Bool) (out : Mask) (m : UInt32) (limit : UInt32) (i : UInt32) : Except RavenFault (Nat × (Option Mask) × Mask × UInt32) := do
  let mut out := out
  let mut i := i
  let t3 ← (do let x2 ← (do let x1 ← (raven_shl_u64 (1 : UInt64) (i.toNat : Int)); pure (mask.lo &&& x1)); pure (decide (x2 ≠ (0 : UInt64))))
  if t3 then
    let mut ok : Bool := true
    let mut k : UInt32 := (0 : UInt32)
    let t11 ← advance_lit__loop1 reading lit_packed lit_len i ok k
    ok := t11.2.1
    k := t11.2.2
    if ok then
      let mut end_i : UInt32 ← (raven_add_u32 i lit_len)
      let t13 ← (if (!need_voiceless) then pure true else (if (decide (end_i < m)) then (do let x12 ← (raven_aget reading (end_i.toNat : Int)); (_root_.Verify.is_voiceless_obstruent x12)) else pure false))
      if t13 then
        if (decide (end_i < (64 : UInt32))) then
          let t15 ← (do let x14 ← (raven_shl_u64 (1 : UInt64) (end_i.toNat : Int)); pure (out.lo ||| x14))
          out := { out with lo := t15 }
        else
          if (decide (end_i = (64 : UInt32))) then
            out := { out with hi := true }
  let t16 ← (raven_add_u32 i (1 : UInt32))
  i := t16
  return (0, none, out, i)

def advance_lit__loop0 (mask : Mask) (reading : (Array UInt32)) (lit_packed : UInt64) (lit_len : UInt32) (need_voiceless : Bool) (out : Mask) (m : UInt32) (limit : UInt32) (i : UInt32) : Except RavenFault ((Option Mask) × Mask × UInt32) :=
  let raven_mc : Nat := advance_lit__loop0_m mask reading lit_packed lit_len need_voiceless out m limit i
  do
    let mut out := out
    let mut i := i
    if !(decide (i ≤ limit)) then
      return (none, out, i)
    let raven_mcur ← advance_lit__loop0_measure mask reading lit_packed lit_len need_voiceless out m limit i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← advance_lit__loop0_body mask reading lit_packed lit_len need_voiceless out m limit i
    out := raven_tb.2.2.1
    i := raven_tb.2.2.2
    let raven_mr := advance_lit__loop0_measure mask reading lit_packed lit_len need_voiceless out m limit i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : advance_lit__loop0_m mask reading lit_packed lit_len need_voiceless out m limit i < raven_mc then
      advance_lit__loop0 mask reading lit_packed lit_len need_voiceless out m limit i
    else
      if (decide (i ≤ limit)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, out, i)
termination_by advance_lit__loop0_m mask reading lit_packed lit_len need_voiceless out m limit i
decreasing_by all_goals exact h

-- verify.odin:10:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site verify.odin:21:7: Len_In_Range (u32)
-- fault site verify.odin:25:11: No_Overflow (u32)
-- fault site verify.odin:28:18: No_Overflow (u32)
-- fault site verify.odin:28:18: No_Overflow (u32)
-- fault site verify.odin:29:18: Shift_In_Range (u64)
-- fault site verify.odin:33:20: No_Overflow (u32)
-- fault site verify.odin:34:17: Shift_In_Range (u64)
-- fault site verify.odin:34:32: No_Overflow (u32)
-- fault site verify.odin:35:31: Index_In_Bounds (u32)
-- fault site verify.odin:35:39: No_Overflow (u32)
-- fault site verify.odin:40:5: No_Overflow (u32)
-- fault site verify.odin:43:14: No_Overflow (u32)
-- fault site verify.odin:44:64: Index_In_Bounds (u32)
-- fault site verify.odin:46:26: Shift_In_Range (u64)
-- fault site verify.odin:53:3: No_Overflow (u32)
def advance_lit (mask : Mask) (reading : (Array UInt32)) (lit_packed : UInt64) (lit_len : UInt32) (need_voiceless : Bool) : Except RavenFault Mask := do
  let mut out : Mask := ({ lo := (0 : UInt64), hi := false } : Mask)
  if (((decide (mask.lo = (0 : UInt64))) || (decide (lit_len = (0 : UInt32)))) || (decide (lit_len > (7 : UInt32)))) then
    return out
  let mut m : UInt32 ← (raven_len_u32 reading.size)
  if ((decide (m > (64 : UInt32))) || (decide (lit_len > m))) then
    return out
  let mut limit : UInt32 ← (raven_sub_u32 m lit_len)
  let mut i : UInt32 := (0 : UInt32)
  let t17 ← advance_lit__loop0 mask reading lit_packed lit_len need_voiceless out m limit i
  out := t17.2.1
  i := t17.2.2
  return out
-- proof obligation: a call of advance_lit does not fault
def advance_lit_no_fault (mask : Mask) (reading : (Array UInt32)) (lit_packed : UInt64) (lit_len : UInt32) (need_voiceless : Bool) : Prop := (_root_.Verify.advance_lit mask reading lit_packed lit_len need_voiceless).toBool = true

-- numeral_tables.odin:86:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def match_single_digit (mask : Mask) (d : UInt8) (reading : (Array UInt32)) (allow_native : Bool) : Except RavenFault Mask := do
  let mut out : Mask := ({ lo := (0 : UInt64), hi := false } : Mask)
  if (decide (mask.lo = (0 : UInt64))) then
    return out
  if (decide (d = (0 : UInt8))) then
    let mut a : Mask ← (_root_.Verify.advance_lit mask reading (19740 : UInt64) (2 : UInt32) false)
    let mut b : Mask ← (_root_.Verify.advance_lit mask reading (1100 : UInt64) (2 : UInt32) false)
    let mut c : Mask ← (_root_.Verify.advance_lit mask reading (19262 : UInt64) (2 : UInt32) false)
    out := { out with lo := ((a.lo ||| b.lo) ||| c.lo) }
    out := { out with hi := ((a.hi || b.hi) || c.hi) }
    return out
  if (decide (d = (1 : UInt8))) then
    let mut a_8 : Mask ← (_root_.Verify.advance_lit mask reading (8452 : UInt64) (2 : UInt32) false)
    let mut b_9 : Mask ← (_root_.Verify.advance_lit mask reading (8964 : UInt64) (2 : UInt32) true)
    out := { out with lo := (a_8.lo ||| b_9.lo) }
    out := { out with hi := (a_8.hi || b_9.hi) }
    if allow_native then
      let mut c_10 : Mask ← (_root_.Verify.advance_lit mask reading (10290 : UInt64) (2 : UInt32) false)
      let mut e : Mask ← (_root_.Verify.advance_lit mask reading (50 : UInt64) (1 : UInt32) false)
      out := { out with lo := ((out.lo ||| c_10.lo) ||| e.lo) }
      out := { out with hi := ((out.hi || c_10.hi) || e.hi) }
    return out
  if (decide (d = (2 : UInt8))) then
    let mut a_12 : Mask ← (_root_.Verify.advance_lit mask reading (43 : UInt64) (1 : UInt32) false)
    out := a_12
    if allow_native then
      let mut b_13 : Mask ← (_root_.Verify.advance_lit mask reading (7989 : UInt64) (2 : UInt32) false)
      out := { out with lo := (out.lo ||| b_13.lo) }
      out := { out with hi := (out.hi || b_13.hi) }
    return out
  if (decide (d = (3 : UInt8))) then
    let mut a_14 : Mask ← (_root_.Verify.advance_lit mask reading (21269 : UInt64) (2 : UInt32) false)
    out := a_14
    if allow_native then
      let mut b_15 : Mask ← (_root_.Verify.advance_lit mask reading (63 : UInt64) (1 : UInt32) false)
      let mut c_16 : Mask ← (_root_.Verify.advance_lit mask reading (9023 : UInt64) (2 : UInt32) true)
      out := { out with lo := ((out.lo ||| b_15.lo) ||| c_16.lo) }
      out := { out with hi := ((out.hi || b_15.hi) || c_16.hi) }
    return out
  if (decide (d = (4 : UInt8))) then
    let mut a_17 : Mask ← (_root_.Verify.advance_lit mask reading (21320 : UInt64) (2 : UInt32) false)
    let mut b_18 : Mask ← (_root_.Verify.advance_lit mask reading (23 : UInt64) (1 : UInt32) false)
    let mut c_19 : Mask ← (_root_.Verify.advance_lit mask reading (72 : UInt64) (1 : UInt32) false)
    out := { out with lo := ((a_17.lo ||| b_18.lo) ||| c_19.lo) }
    out := { out with hi := ((a_17.hi || b_18.hi) || c_19.hi) }
    if allow_native then
      let mut e_20 : Mask ← (_root_.Verify.advance_lit mask reading (9032 : UInt64) (2 : UInt32) true)
      out := { out with lo := (out.lo ||| e_20.lo) }
      out := { out with hi := (out.hi || e_20.hi) }
    return out
  if (decide (d = (5 : UInt8))) then
    let mut a_21 : Mask ← (_root_.Verify.advance_lit mask reading (20 : UInt64) (1 : UInt32) false)
    out := a_21
    if allow_native then
      let mut b_22 : Mask ← (_root_.Verify.advance_lit mask reading (9220 : UInt64) (2 : UInt32) false)
      out := { out with lo := (out.lo ||| b_22.lo) }
      out := { out with hi := (out.hi || b_22.hi) }
    return out
  if (decide (d = (6 : UInt8))) then
    let mut a_23 : Mask ← (_root_.Verify.advance_lit mask reading (3917 : UInt64) (2 : UInt32) false)
    let mut b_24 : Mask ← (_root_.Verify.advance_lit mask reading (9037 : UInt64) (2 : UInt32) true)
    out := { out with lo := (a_23.lo ||| b_24.lo) }
    out := { out with hi := (a_23.hi || b_24.hi) }
    if allow_native then
      let mut c_25 : Mask ← (_root_.Verify.advance_lit mask reading (64 : UInt64) (1 : UInt32) false)
      let mut e_26 : Mask ← (_root_.Verify.advance_lit mask reading (9024 : UInt64) (2 : UInt32) true)
      out := { out with lo := ((out.lo ||| c_25.lo) ||| e_26.lo) }
      out := { out with hi := ((out.hi || c_25.hi) || e_26.hi) }
    return out
  if (decide (d = (7 : UInt8))) then
    let mut a_27 : Mask ← (_root_.Verify.advance_lit mask reading (10794 : UInt64) (2 : UInt32) false)
    let mut b_28 : Mask ← (_root_.Verify.advance_lit mask reading (8471 : UInt64) (2 : UInt32) false)
    out := { out with lo := (a_27.lo ||| b_28.lo) }
    out := { out with hi := (a_27.hi || b_28.hi) }
    return out
  if (decide (d = (8 : UInt8))) then
    let mut a_29 : Mask ← (_root_.Verify.advance_lit mask reading (8495 : UInt64) (2 : UInt32) false)
    let mut b_30 : Mask ← (_root_.Verify.advance_lit mask reading (9007 : UInt64) (2 : UInt32) true)
    out := { out with lo := (a_29.lo ||| b_30.lo) }
    out := { out with hi := (a_29.hi || b_30.hi) }
    if allow_native then
      let mut c_31 : Mask ← (_root_.Verify.advance_lit mask reading (68 : UInt64) (1 : UInt32) false)
      let mut e_32 : Mask ← (_root_.Verify.advance_lit mask reading (9028 : UInt64) (2 : UInt32) true)
      out := { out with lo := ((out.lo ||| c_31.lo) ||| e_32.lo) }
      out := { out with hi := ((out.hi || c_31.hi) || e_32.hi) }
    return out
  if (decide (d = (9 : UInt8))) then
    let mut a_33 : Mask ← (_root_.Verify.advance_lit mask reading (410893 : UInt64) (3 : UInt32) false)
    let mut b_34 : Mask ← (_root_.Verify.advance_lit mask reading (15 : UInt64) (1 : UInt32) false)
    out := { out with lo := (a_33.lo ||| b_34.lo) }
    out := { out with hi := (a_33.hi || b_34.hi) }
    if allow_native then
      let mut c_35 : Mask ← (_root_.Verify.advance_lit mask reading (3019539 : UInt64) (3 : UInt32) false)
      out := { out with lo := (out.lo ||| c_35.lo) }
      out := { out with hi := (out.hi || c_35.hi) }
    return out
  return out
-- proof obligation: a call of match_single_digit does not fault
def match_single_digit_no_fault (mask : Mask) (d : UInt8) (reading : (Array UInt32)) (allow_native : Bool) : Prop := (_root_.Verify.match_single_digit mask d reading allow_native).toBool = true

-- numeral_tables.odin:207:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def match_place_digit (mask : Mask) (d : UInt8) (reading : (Array UInt32)) : Except RavenFault Mask := do
  if (decide (mask.lo = (0 : UInt64))) then
    return ({ lo := (0 : UInt64), hi := false } : Mask)
  if (decide (d = (2 : UInt8))) then
    let t1 ← (_root_.Verify.advance_lit mask reading (43 : UInt64) (1 : UInt32) false)
    return t1
  if (decide (d = (3 : UInt8))) then
    let t2 ← (_root_.Verify.advance_lit mask reading (21269 : UInt64) (2 : UInt32) false)
    return t2
  if (decide (d = (4 : UInt8))) then
    let t3 ← (_root_.Verify.advance_lit mask reading (21320 : UInt64) (2 : UInt32) false)
    return t3
  if (decide (d = (5 : UInt8))) then
    let t4 ← (_root_.Verify.advance_lit mask reading (20 : UInt64) (1 : UInt32) false)
    return t4
  if (decide (d = (6 : UInt8))) then
    let t5 ← (_root_.Verify.advance_lit mask reading (3917 : UInt64) (2 : UInt32) false)
    return t5
  if (decide (d = (7 : UInt8))) then
    let t6 ← (_root_.Verify.advance_lit mask reading (10794 : UInt64) (2 : UInt32) false)
    return t6
  if (decide (d = (8 : UInt8))) then
    let t7 ← (_root_.Verify.advance_lit mask reading (8495 : UInt64) (2 : UInt32) false)
    return t7
  if (decide (d = (9 : UInt8))) then
    let t8 ← (_root_.Verify.advance_lit mask reading (410893 : UInt64) (3 : UInt32) false)
    return t8
  return ({ lo := (0 : UInt64), hi := false } : Mask)
-- proof obligation: a call of match_place_digit does not fault
def match_place_digit_no_fault (mask : Mask) (d : UInt8) (reading : (Array UInt32)) : Prop := (_root_.Verify.match_place_digit mask d reading).toBool = true

-- numeral_tables.odin:225:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site numeral_tables.odin:231:8: Div_Nonzero (u64)
-- fault site numeral_tables.odin:231:9: Div_Nonzero (u64)
-- fault site numeral_tables.odin:232:8: Div_Nonzero (u64)
-- fault site numeral_tables.odin:232:9: Div_Nonzero (u64)
-- fault site numeral_tables.odin:233:8: Div_Nonzero (u64)
-- fault site numeral_tables.odin:233:9: Div_Nonzero (u64)
-- fault site numeral_tables.odin:234:8: Div_Nonzero (u64)
def match_group_9999 (mask : Mask) (n : UInt64) (is_final : Bool) (reading : (Array UInt32)) : Except RavenFault Mask := do
  let mut empty : Mask := ({ lo := (0 : UInt64), hi := false } : Mask)
  if (((decide (mask.lo = (0 : UInt64))) || (decide (n = (0 : UInt64)))) || (decide (n > (9999 : UInt64)))) then
    return empty
  let mut cur : Mask := mask
  let mut th : UInt64 := ((n / (1000 : UInt64)) % (10 : UInt64))
  let mut hu : UInt64 := ((n / (100 : UInt64)) % (10 : UInt64))
  let mut te : UInt64 := ((n / (10 : UInt64)) % (10 : UInt64))
  let mut on : UInt64 := (n % (10 : UInt64))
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
  return cur
-- proof obligation: a call of match_group_9999 does not fault
def match_group_9999_no_fault (mask : Mask) (n : UInt64) (is_final : Bool) (reading : (Array UInt32)) : Prop := (_root_.Verify.match_group_9999 mask n is_final reading).toBool = true

-- numeral_tables.odin:349:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
def match_special_counter (mask : Mask) (val : UInt64) (next_r : UInt32) (reading : (Array UInt32)) : Except RavenFault Mask := do
  let mut empty : Mask := ({ lo := (0 : UInt64), hi := false } : Mask)
  if (decide (mask.lo = (0 : UInt64))) then
    return empty
  if (decide (next_r = (26085 : UInt32))) then
    if (decide (val = (1 : UInt64))) then
      let mut a : Mask ← (_root_.Verify.advance_lit mask reading (555680804 : UInt64) (4 : UInt32) false)
      let mut b : Mask ← (_root_.Verify.advance_lit mask reading (556474628 : UInt64) (4 : UInt32) false)
      let mut c : Mask ← (_root_.Verify.advance_lit mask reading (3416836 : UInt64) (3 : UInt32) false)
      return ({ lo := ((a.lo ||| b.lo) ||| c.lo), hi := ((a.hi || b.hi) || c.hi) } : Mask)
    if (decide (val = (2 : UInt64))) then
      let t1 ← (_root_.Verify.advance_lit mask reading (730165 : UInt64) (3 : UInt32) false)
      return t1
    if (decide (val = (3 : UInt64))) then
      let t2 ← (_root_.Verify.advance_lit mask reading (729919 : UInt64) (3 : UInt32) false)
      return t2
    if (decide (val = (4 : UInt64))) then
      let t3 ← (_root_.Verify.advance_lit mask reading (729928 : UInt64) (3 : UInt32) false)
      return t3
    if (decide (val = (5 : UInt64))) then
      let t4 ← (_root_.Verify.advance_lit mask reading (730116 : UInt64) (3 : UInt32) false)
      return t4
    if (decide (val = (6 : UInt64))) then
      let t5 ← (_root_.Verify.advance_lit mask reading (721984 : UInt64) (3 : UInt32) false)
      return t5
    if (decide (val = (7 : UInt64))) then
      let mut a_8 : Mask ← (_root_.Verify.advance_lit mask reading (732714 : UInt64) (3 : UInt32) false)
      let mut b_9 : Mask ← (_root_.Verify.advance_lit mask reading (732202 : UInt64) (3 : UInt32) false)
      return ({ lo := (a_8.lo ||| b_9.lo), hi := (a_8.hi || b_9.hi) } : Mask)
    if (decide (val = (8 : UInt64))) then
      let t6 ← (_root_.Verify.advance_lit mask reading (722504 : UInt64) (3 : UInt32) false)
      return t6
    if (decide (val = (9 : UInt64))) then
      let t7 ← (_root_.Verify.advance_lit mask reading (187568915 : UInt64) (4 : UInt32) false)
      return t7
    if (decide (val = (10 : UInt64))) then
      let t8 ← (_root_.Verify.advance_lit mask reading (723496 : UInt64) (3 : UInt32) false)
      return t8
    if (decide (val = (14 : UInt64))) then
      let t9 ← (_root_.Verify.advance_lit mask reading (12246160131352 : UInt64) (6 : UInt32) false)
      return t9
    if (decide (val = (20 : UInt64))) then
      let t10 ← (_root_.Verify.advance_lit mask reading (730159 : UInt64) (3 : UInt32) false)
      return t10
    if (decide (val = (24 : UInt64))) then
      let t11 ← (_root_.Verify.advance_lit mask reading (3135016993626155 : UInt64) (7 : UInt32) false)
      return t11
    return empty
  if (decide (next_r = (20154 : UInt32))) then
    if (decide (val = (1 : UInt64))) then
      let t12 ← (_root_.Verify.advance_lit mask reading (4859954 : UInt64) (3 : UInt32) false)
      return t12
    if (decide (val = (2 : UInt64))) then
      let t13 ← (_root_.Verify.advance_lit mask reading (4857653 : UInt64) (3 : UInt32) false)
      return t13
    return empty
  if ((decide (next_r = (27507 : UInt32))) || (decide (next_r = (25165 : UInt32)))) then
    if (decide (val = (20 : UInt64))) then
      let t14 ← (_root_.Verify.advance_lit mask reading (2170671 : UInt64) (3 : UInt32) false)
      return t14
    return empty
  return empty
-- proof obligation: a call of match_special_counter does not fault
def match_special_counter_no_fault (mask : Mask) (val : UInt64) (next_r : UInt32) (reading : (Array UInt32)) : Prop := (_root_.Verify.match_special_counter mask val next_r reading).toBool = true

def match_japanese_integer__loop0_measure (surface : (Array UInt32)) (dig_start : UInt32) (dig_len : UInt32) (is_kanji : Bool) (reading : (Array UInt32)) (leading_zero : Bool) (cur_d : Mask) (k : UInt32) : Except RavenFault Int := pure ((dig_len.toNat : Int) - (k.toNat : Int))
def match_japanese_integer__loop0_m (surface : (Array UInt32)) (dig_start : UInt32) (dig_len : UInt32) (is_kanji : Bool) (reading : (Array UInt32)) (leading_zero : Bool) (cur_d : Mask) (k : UInt32) : Nat := match match_japanese_integer__loop0_measure surface dig_start dig_len is_kanji reading leading_zero cur_d k with | .ok v => v.toNat | .error _ => 0

def match_japanese_integer__loop0_body (surface : (Array UInt32)) (dig_start : UInt32) (dig_len : UInt32) (is_kanji : Bool) (reading : (Array UInt32)) (leading_zero : Bool) (cur_d : Mask) (k : UInt32) : Except RavenFault (Nat × (Option Mask) × Bool × Mask × UInt32) := do
  let mut leading_zero := leading_zero
  let mut cur_d := cur_d
  let mut k := k
  let mut dv : UInt8 ← (do let x5 ← (do let x4 ← (do let x3 ← (raven_add_u32 dig_start k); pure (x3.toNat : Int)); (raven_aget surface x4)); (_root_.Verify.digit_value x5 is_kanji))
  if (decide (dv = (255 : UInt8))) then
    cur_d := ({ lo := (0 : UInt64), hi := false } : Mask)
    return (1, none, leading_zero, cur_d, k)
  if (((decide (k = (0 : UInt32))) && (decide (dig_len > (1 : UInt32)))) && (decide (dv = (0 : UInt8)))) then
    leading_zero := true
  let t6 ← (_root_.Verify.match_single_digit cur_d dv reading false)
  cur_d := t6
  if ((decide (cur_d.lo = (0 : UInt64))) && (!cur_d.hi)) then
    return (1, none, leading_zero, cur_d, k)
  let t7 ← (raven_add_u32 k (1 : UInt32))
  k := t7
  return (0, none, leading_zero, cur_d, k)

def match_japanese_integer__loop0 (surface : (Array UInt32)) (dig_start : UInt32) (dig_len : UInt32) (is_kanji : Bool) (reading : (Array UInt32)) (leading_zero : Bool) (cur_d : Mask) (k : UInt32) : Except RavenFault ((Option Mask) × Bool × Mask × UInt32) :=
  let raven_mc : Nat := match_japanese_integer__loop0_m surface dig_start dig_len is_kanji reading leading_zero cur_d k
  do
    let mut leading_zero := leading_zero
    let mut cur_d := cur_d
    let mut k := k
    if !(decide (k < dig_len)) then
      return (none, leading_zero, cur_d, k)
    let raven_mcur ← match_japanese_integer__loop0_measure surface dig_start dig_len is_kanji reading leading_zero cur_d k
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← match_japanese_integer__loop0_body surface dig_start dig_len is_kanji reading leading_zero cur_d k
    leading_zero := raven_tb.2.2.1
    cur_d := raven_tb.2.2.2.1
    k := raven_tb.2.2.2.2
    if raven_tb.1 == 1 then
      return (none, leading_zero, cur_d, k)
    let raven_mr := match_japanese_integer__loop0_measure surface dig_start dig_len is_kanji reading leading_zero cur_d k
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : match_japanese_integer__loop0_m surface dig_start dig_len is_kanji reading leading_zero cur_d k < raven_mc then
      match_japanese_integer__loop0 surface dig_start dig_len is_kanji reading leading_zero cur_d k
    else
      if (decide (k < dig_len)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, leading_zero, cur_d, k)
termination_by match_japanese_integer__loop0_m surface dig_start dig_len is_kanji reading leading_zero cur_d k
decreasing_by all_goals exact h

-- verify.odin:63:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site verify.odin:77:12: Len_In_Range (u32)
-- fault site verify.odin:79:54: No_Overflow (u32)
-- fault site verify.odin:83:19: No_Overflow (u32)
-- fault site verify.odin:84:22: Index_In_Bounds (u32)
-- fault site verify.odin:84:30: No_Overflow (u32)
-- fault site verify.odin:96:4: No_Overflow (u32)
-- fault site verify.odin:112:9: Div_Nonzero (u64)
-- fault site verify.odin:113:9: Div_Nonzero (u64)
-- fault site verify.odin:113:10: Div_Nonzero (u64)
-- fault site verify.odin:114:9: Div_Nonzero (u64)
-- fault site verify.odin:114:10: Div_Nonzero (u64)
-- fault site verify.odin:115:9: Div_Nonzero (u64)
def match_japanese_integer (mask : Mask) (val : UInt64) (has_val : Bool) (surface : (Array UInt32)) (dig_start : UInt32) (dig_len : UInt32) (is_kanji : Bool) (reading : (Array UInt32)) : Except RavenFault Mask := do
  let mut out : Mask := ({ lo := (0 : UInt64), hi := false } : Mask)
  if (decide (mask.lo = (0 : UInt64))) then
    return out
  let mut n_surf : UInt32 ← (raven_len_u32 surface.size)
  let mut leading_zero : Bool := false
  let t2 ← (if ((decide (dig_len > (0 : UInt32))) && (decide (dig_start ≤ n_surf))) then (do let x1 ← (raven_sub_u32 n_surf dig_start); pure (decide (dig_len ≤ x1))) else pure false)
  if t2 then
    let mut cur_d : Mask := mask
    let mut k : UInt32 := (0 : UInt32)
    let t8 ← match_japanese_integer__loop0 surface dig_start dig_len is_kanji reading leading_zero cur_d k
    leading_zero := t8.2.1
    cur_d := t8.2.2.1
    k := t8.2.2.2
    out := ({ lo := (out.lo ||| cur_d.lo), hi := (out.hi || cur_d.hi) } : Mask)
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
-- proof obligation: a call of match_japanese_integer does not fault
def match_japanese_integer_no_fault (mask : Mask) (val : UInt64) (has_val : Bool) (surface : (Array UInt32)) (dig_start : UInt32) (dig_len : UInt32) (is_kanji : Bool) (reading : (Array UInt32)) : Prop := (_root_.Verify.match_japanese_integer mask val has_val surface dig_start dig_len is_kanji reading).toBool = true

def parse_arabic_int__loop0_measure (surface : (Array UInt32)) (fail : Parsed_Num) (n : UInt32) (cur : UInt32) (nd : UInt32) (first_digit : UInt8) (v : UInt64) (overflow : Bool) : Except RavenFault Int := pure ((n.toNat : Int) - (cur.toNat : Int))
def parse_arabic_int__loop0_m (surface : (Array UInt32)) (fail : Parsed_Num) (n : UInt32) (cur : UInt32) (nd : UInt32) (first_digit : UInt8) (v : UInt64) (overflow : Bool) : Nat := match parse_arabic_int__loop0_measure surface fail n cur nd first_digit v overflow with | .ok v => v.toNat | .error _ => 0

def parse_arabic_int__loop0_body (surface : (Array UInt32)) (fail : Parsed_Num) (n : UInt32) (cur : UInt32) (nd : UInt32) (first_digit : UInt8) (v : UInt64) (overflow : Bool) : Except RavenFault (Nat × (Option Parsed_Num) × UInt32 × UInt32 × UInt8 × UInt64 × Bool) := do
  let mut cur := cur
  let mut nd := nd
  let mut first_digit := first_digit
  let mut v := v
  let mut overflow := overflow
  let mut d : UInt8 ← (do let x1 ← (raven_aget surface (cur.toNat : Int)); (_root_.Verify.digit_value x1 false))
  if (decide (d = (255 : UInt8))) then
    return (1, none, cur, nd, first_digit, v, overflow)
  if (decide (nd ≥ (64 : UInt32))) then
    return (2, (some fail), cur, nd, first_digit, v, overflow)
  if (decide (nd = (0 : UInt32))) then
    first_digit := d
  let t2 ← (raven_add_u32 nd (1 : UInt32))
  nd := t2
  if (decide (nd ≤ (16 : UInt32))) then
    let t4 ← (do let x3 ← (raven_mul_u64 v (10 : UInt64)); (raven_add_u64 x3 (raven_ofint_u64 (d.toNat : Int))))
    v := t4
  else
    overflow := true
  let t5 ← (raven_add_u32 cur (1 : UInt32))
  cur := t5
  return (0, none, cur, nd, first_digit, v, overflow)

def parse_arabic_int__loop0 (surface : (Array UInt32)) (fail : Parsed_Num) (n : UInt32) (cur : UInt32) (nd : UInt32) (first_digit : UInt8) (v : UInt64) (overflow : Bool) : Except RavenFault ((Option Parsed_Num) × UInt32 × UInt32 × UInt8 × UInt64 × Bool) :=
  let raven_mc : Nat := parse_arabic_int__loop0_m surface fail n cur nd first_digit v overflow
  do
    let mut cur := cur
    let mut nd := nd
    let mut first_digit := first_digit
    let mut v := v
    let mut overflow := overflow
    if !(decide (cur < n)) then
      return (none, cur, nd, first_digit, v, overflow)
    let raven_mcur ← parse_arabic_int__loop0_measure surface fail n cur nd first_digit v overflow
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← parse_arabic_int__loop0_body surface fail n cur nd first_digit v overflow
    cur := raven_tb.2.2.1
    nd := raven_tb.2.2.2.1
    first_digit := raven_tb.2.2.2.2.1
    v := raven_tb.2.2.2.2.2.1
    overflow := raven_tb.2.2.2.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, cur, nd, first_digit, v, overflow)
    if raven_tb.1 == 1 then
      return (none, cur, nd, first_digit, v, overflow)
    let raven_mr := parse_arabic_int__loop0_measure surface fail n cur nd first_digit v overflow
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : parse_arabic_int__loop0_m surface fail n cur nd first_digit v overflow < raven_mc then
      parse_arabic_int__loop0 surface fail n cur nd first_digit v overflow
    else
      if (decide (cur < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, cur, nd, first_digit, v, overflow)
termination_by parse_arabic_int__loop0_m surface fail n cur nd first_digit v overflow
decreasing_by all_goals exact h

def parse_arabic_int__loop1_measure (surface : (Array UInt32)) (n : UInt32) (valid_groups : Bool) (scan : UInt32) (total_nd : UInt32) (total_v : UInt64) (total_overflow : Bool) : Except RavenFault Int := pure ((n.toNat : Int) - (scan.toNat : Int))
def parse_arabic_int__loop1_m (surface : (Array UInt32)) (n : UInt32) (valid_groups : Bool) (scan : UInt32) (total_nd : UInt32) (total_v : UInt64) (total_overflow : Bool) : Nat := match parse_arabic_int__loop1_measure surface n valid_groups scan total_nd total_v total_overflow with | .ok v => v.toNat | .error _ => 0

def parse_arabic_int__loop2_measure (surface : (Array UInt32)) (n : UInt32) (valid_groups : Bool) (scan : UInt32) (total_nd : UInt32) (total_v : UInt64) (total_overflow : Bool) (grp_len : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (scan.toNat : Int))
def parse_arabic_int__loop2_m (surface : (Array UInt32)) (n : UInt32) (valid_groups : Bool) (scan : UInt32) (total_nd : UInt32) (total_v : UInt64) (total_overflow : Bool) (grp_len : UInt32) : Nat := match parse_arabic_int__loop2_measure surface n valid_groups scan total_nd total_v total_overflow grp_len with | .ok v => v.toNat | .error _ => 0

def parse_arabic_int__loop2_body (surface : (Array UInt32)) (n : UInt32) (valid_groups : Bool) (scan : UInt32) (total_nd : UInt32) (total_v : UInt64) (total_overflow : Bool) (grp_len : UInt32) : Except RavenFault (Nat × (Option Parsed_Num) × Bool × UInt32 × UInt32 × UInt64 × Bool × UInt32) := do
  let mut valid_groups := valid_groups
  let mut scan := scan
  let mut total_nd := total_nd
  let mut total_v := total_v
  let mut total_overflow := total_overflow
  let mut grp_len := grp_len
  let mut d_17 : UInt8 ← (do let x24 ← (raven_aget surface (scan.toNat : Int)); (_root_.Verify.digit_value x24 false))
  if (decide (d_17 = (255 : UInt8))) then
    return (1, none, valid_groups, scan, total_nd, total_v, total_overflow, grp_len)
  if (decide (total_nd ≥ (64 : UInt32))) then
    valid_groups := false
  let t25 ← (raven_add_u32 total_nd (1 : UInt32))
  total_nd := t25
  let t26 ← (raven_add_u32 grp_len (1 : UInt32))
  grp_len := t26
  if (decide (total_nd ≤ (16 : UInt32))) then
    let t28 ← (do let x27 ← (raven_mul_u64 total_v (10 : UInt64)); (raven_add_u64 x27 (raven_ofint_u64 (d_17.toNat : Int))))
    total_v := t28
  else
    total_overflow := true
  let t29 ← (raven_add_u32 scan (1 : UInt32))
  scan := t29
  return (0, none, valid_groups, scan, total_nd, total_v, total_overflow, grp_len)

def parse_arabic_int__loop2 (surface : (Array UInt32)) (n : UInt32) (valid_groups : Bool) (scan : UInt32) (total_nd : UInt32) (total_v : UInt64) (total_overflow : Bool) (grp_len : UInt32) : Except RavenFault ((Option Parsed_Num) × Bool × UInt32 × UInt32 × UInt64 × Bool × UInt32) :=
  let raven_mc : Nat := parse_arabic_int__loop2_m surface n valid_groups scan total_nd total_v total_overflow grp_len
  do
    let mut valid_groups := valid_groups
    let mut scan := scan
    let mut total_nd := total_nd
    let mut total_v := total_v
    let mut total_overflow := total_overflow
    let mut grp_len := grp_len
    if !(decide (scan < n)) then
      return (none, valid_groups, scan, total_nd, total_v, total_overflow, grp_len)
    let raven_mcur ← parse_arabic_int__loop2_measure surface n valid_groups scan total_nd total_v total_overflow grp_len
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← parse_arabic_int__loop2_body surface n valid_groups scan total_nd total_v total_overflow grp_len
    valid_groups := raven_tb.2.2.1
    scan := raven_tb.2.2.2.1
    total_nd := raven_tb.2.2.2.2.1
    total_v := raven_tb.2.2.2.2.2.1
    total_overflow := raven_tb.2.2.2.2.2.2.1
    grp_len := raven_tb.2.2.2.2.2.2.2
    if raven_tb.1 == 1 then
      return (none, valid_groups, scan, total_nd, total_v, total_overflow, grp_len)
    let raven_mr := parse_arabic_int__loop2_measure surface n valid_groups scan total_nd total_v total_overflow grp_len
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : parse_arabic_int__loop2_m surface n valid_groups scan total_nd total_v total_overflow grp_len < raven_mc then
      parse_arabic_int__loop2 surface n valid_groups scan total_nd total_v total_overflow grp_len
    else
      if (decide (scan < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, valid_groups, scan, total_nd, total_v, total_overflow, grp_len)
termination_by parse_arabic_int__loop2_m surface n valid_groups scan total_nd total_v total_overflow grp_len
decreasing_by all_goals exact h

def parse_arabic_int__loop1_body (surface : (Array UInt32)) (n : UInt32) (valid_groups : Bool) (scan : UInt32) (total_nd : UInt32) (total_v : UInt64) (total_overflow : Bool) : Except RavenFault (Nat × (Option Parsed_Num) × Bool × UInt32 × UInt32 × UInt64 × Bool) := do
  let mut valid_groups := valid_groups
  let mut scan := scan
  let mut total_nd := total_nd
  let mut total_v := total_v
  let mut total_overflow := total_overflow
  let t22 ← (do let x21 ← (do let x20 ← (do let x19 ← (do let x18 ← (raven_add_u32 scan (1 : UInt32)); pure (x18.toNat : Int)); (raven_aget surface x19)); (_root_.Verify.digit_value x20 false)); pure (decide (x21 = (255 : UInt8))))
  if t22 then
    return (1, none, valid_groups, scan, total_nd, total_v, total_overflow)
  let t23 ← (raven_add_u32 scan (1 : UInt32))
  scan := t23
  let mut grp_len : UInt32 := (0 : UInt32)
  let t30 ← parse_arabic_int__loop2 surface n valid_groups scan total_nd total_v total_overflow grp_len
  valid_groups := t30.2.1
  scan := t30.2.2.1
  total_nd := t30.2.2.2.1
  total_v := t30.2.2.2.2.1
  total_overflow := t30.2.2.2.2.2.1
  grp_len := t30.2.2.2.2.2.2
  if (decide (grp_len ≠ (3 : UInt32))) then
    valid_groups := false
  return (0, none, valid_groups, scan, total_nd, total_v, total_overflow)

def parse_arabic_int__loop1 (surface : (Array UInt32)) (n : UInt32) (valid_groups : Bool) (scan : UInt32) (total_nd : UInt32) (total_v : UInt64) (total_overflow : Bool) : Except RavenFault ((Option Parsed_Num) × Bool × UInt32 × UInt32 × UInt64 × Bool) :=
  let raven_mc : Nat := parse_arabic_int__loop1_m surface n valid_groups scan total_nd total_v total_overflow
  do
    let mut valid_groups := valid_groups
    let mut scan := scan
    let mut total_nd := total_nd
    let mut total_v := total_v
    let mut total_overflow := total_overflow
    let t36 ← (do let x35 ← (do let x31 ← (raven_add_u32 scan (1 : UInt32)); pure (decide (x31 < n))); (if x35 then (do let x34 ← (do let x32 ← (raven_aget surface (scan.toNat : Int)); pure (decide (x32 = (44 : UInt32)))); (if x34 then pure true else (do let x33 ← (raven_aget surface (scan.toNat : Int)); pure (decide (x33 = (65292 : UInt32)))))) else pure false))
    if !t36 then
      return (none, valid_groups, scan, total_nd, total_v, total_overflow)
    let raven_mcur ← parse_arabic_int__loop1_measure surface n valid_groups scan total_nd total_v total_overflow
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← parse_arabic_int__loop1_body surface n valid_groups scan total_nd total_v total_overflow
    valid_groups := raven_tb.2.2.1
    scan := raven_tb.2.2.2.1
    total_nd := raven_tb.2.2.2.2.1
    total_v := raven_tb.2.2.2.2.2.1
    total_overflow := raven_tb.2.2.2.2.2.2
    if raven_tb.1 == 1 then
      return (none, valid_groups, scan, total_nd, total_v, total_overflow)
    let raven_mr := parse_arabic_int__loop1_measure surface n valid_groups scan total_nd total_v total_overflow
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : parse_arabic_int__loop1_m surface n valid_groups scan total_nd total_v total_overflow < raven_mc then
      parse_arabic_int__loop1 surface n valid_groups scan total_nd total_v total_overflow
    else
      let t42 ← (do let x41 ← (do let x37 ← (raven_add_u32 scan (1 : UInt32)); pure (decide (x37 < n))); (if x41 then (do let x40 ← (do let x38 ← (raven_aget surface (scan.toNat : Int)); pure (decide (x38 = (44 : UInt32)))); (if x40 then pure true else (do let x39 ← (raven_aget surface (scan.toNat : Int)); pure (decide (x39 = (65292 : UInt32)))))) else pure false))
      if t42 then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, valid_groups, scan, total_nd, total_v, total_overflow)
termination_by parse_arabic_int__loop1_m surface n valid_groups scan total_nd total_v total_overflow
decreasing_by all_goals exact h

-- verify.odin:141:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site verify.odin:143:7: Len_In_Range (u32)
-- fault site verify.odin:153:18: No_Overflow (u32)
-- fault site verify.odin:154:20: Index_In_Bounds (u32)
-- fault site verify.odin:164:3: No_Overflow (u32)
-- fault site verify.odin:166:8: No_Overflow (u64)
-- fault site verify.odin:166:8: No_Overflow (u64)
-- fault site verify.odin:170:3: No_Overflow (u32)
-- fault site verify.odin:176:21: No_Overflow (u32)
-- fault site verify.odin:176:37: Index_In_Bounds (u32)
-- fault site verify.odin:176:61: Index_In_Bounds (u32)
-- fault site verify.odin:177:18: Index_In_Bounds (u32)
-- fault site verify.odin:177:26: No_Overflow (u32)
-- fault site verify.odin:183:8: No_Overflow (u32)
-- fault site verify.odin:183:25: Index_In_Bounds (u32)
-- fault site verify.odin:183:50: Index_In_Bounds (u32)
-- fault site verify.odin:184:20: No_Overflow (u32)
-- fault site verify.odin:185:20: Index_In_Bounds (u32)
-- fault site verify.odin:185:28: No_Overflow (u32)
-- fault site verify.odin:188:5: No_Overflow (u32)
-- fault site verify.odin:191:21: No_Overflow (u32)
-- fault site verify.odin:192:23: Index_In_Bounds (u32)
-- fault site verify.odin:199:6: No_Overflow (u32)
-- fault site verify.odin:200:6: No_Overflow (u32)
-- fault site verify.odin:202:17: No_Overflow (u64)
-- fault site verify.odin:202:17: No_Overflow (u64)
-- fault site verify.odin:206:6: No_Overflow (u32)
def parse_arabic_int (surface : (Array UInt32)) (start : UInt32) (allow_commas : Bool) : Except RavenFault Parsed_Num := do
  let mut fail : Parsed_Num := ({ end_pos := start, val := (0 : UInt64), n_digits := (0 : UInt32), has_val := false, ok := false } : Parsed_Num)
  let mut n : UInt32 ← (raven_len_u32 surface.size)
  if (decide (start ≥ n)) then
    return fail
  let mut cur : UInt32 := start
  let mut nd : UInt32 := (0 : UInt32)
  let mut first_digit : UInt8 := (0 : UInt8)
  let mut v : UInt64 := (0 : UInt64)
  let mut overflow : Bool := false
  let t6 ← parse_arabic_int__loop0 surface fail n cur nd first_digit v overflow
  cur := t6.2.1
  nd := t6.2.2.1
  first_digit := t6.2.2.2.1
  v := t6.2.2.2.2.1
  overflow := t6.2.2.2.2.2
  if let some raven_r := t6.1 then
    return raven_r
  if (decide (nd = (0 : UInt32))) then
    return fail
  let t12 ← (do let x11 ← (if allow_commas then (do let x7 ← (raven_add_u32 cur (1 : UInt32)); pure (decide (x7 < n))) else pure false); (if x11 then (do let x10 ← (do let x8 ← (raven_aget surface (cur.toNat : Int)); pure (decide (x8 = (44 : UInt32)))); (if x10 then pure true else (do let x9 ← (raven_aget surface (cur.toNat : Int)); pure (decide (x9 = (65292 : UInt32)))))) else pure false))
  if t12 then
    let t17 ← (do let x16 ← (do let x15 ← (do let x14 ← (do let x13 ← (raven_add_u32 cur (1 : UInt32)); pure (x13.toNat : Int)); (raven_aget surface x14)); (_root_.Verify.digit_value x15 false)); pure (decide (x16 ≠ (255 : UInt8))))
    if t17 then
      let mut valid_groups : Bool := (((decide (nd ≥ (1 : UInt32))) && (decide (nd ≤ (3 : UInt32)))) && (decide (first_digit ≠ (0 : UInt8))))
      let mut scan : UInt32 := cur
      let mut total_nd : UInt32 := nd
      let mut total_v : UInt64 := v
      let mut total_overflow : Bool := overflow
      let t43 ← parse_arabic_int__loop1 surface n valid_groups scan total_nd total_v total_overflow
      valid_groups := t43.2.1
      scan := t43.2.2.1
      total_nd := t43.2.2.2.1
      total_v := t43.2.2.2.2.1
      total_overflow := t43.2.2.2.2.2
      if (valid_groups && (!total_overflow)) then
        return ({ end_pos := scan, val := total_v, n_digits := (0 : UInt32), has_val := true, ok := true } : Parsed_Num)
  let mut has_leading_zero : Bool := ((decide (nd > (1 : UInt32))) && (decide (first_digit = (0 : UInt8))))
  return ({ end_pos := cur, val := v, n_digits := nd, has_val := ((!has_leading_zero) && (!overflow)), ok := true } : Parsed_Num)
-- proof obligation: a call of parse_arabic_int does not fault
def parse_arabic_int_no_fault (surface : (Array UInt32)) (start : UInt32) (allow_commas : Bool) : Prop := (_root_.Verify.parse_arabic_int surface start allow_commas).toBool = true

def parse_kanji_numeral__loop0_measure (surface : (Array UInt32)) (start : UInt32) (kl : UInt32) (all_digits : Bool) (first_d : UInt8) (k0 : UInt32) : Except RavenFault Int := pure ((kl.toNat : Int) - (k0.toNat : Int))
def parse_kanji_numeral__loop0_m (surface : (Array UInt32)) (start : UInt32) (kl : UInt32) (all_digits : Bool) (first_d : UInt8) (k0 : UInt32) : Nat := match parse_kanji_numeral__loop0_measure surface start kl all_digits first_d k0 with | .ok v => v.toNat | .error _ => 0

def parse_kanji_numeral__loop0_body (surface : (Array UInt32)) (start : UInt32) (kl : UInt32) (all_digits : Bool) (first_d : UInt8) (k0 : UInt32) : Except RavenFault (Nat × (Option Parsed_Num) × Bool × UInt8 × UInt32) := do
  let mut all_digits := all_digits
  let mut first_d := first_d
  let mut k0 := k0
  let mut d : UInt8 ← (do let x5 ← (do let x4 ← (do let x3 ← (raven_add_u32 start k0); pure (x3.toNat : Int)); (raven_aget surface x4)); (_root_.Verify.digit_value x5 true))
  if (decide (d = (255 : UInt8))) then
    all_digits := false
    return (1, none, all_digits, first_d, k0)
  if (decide (k0 = (0 : UInt32))) then
    first_d := d
  let t6 ← (raven_add_u32 k0 (1 : UInt32))
  k0 := t6
  return (0, none, all_digits, first_d, k0)

def parse_kanji_numeral__loop0 (surface : (Array UInt32)) (start : UInt32) (kl : UInt32) (all_digits : Bool) (first_d : UInt8) (k0 : UInt32) : Except RavenFault ((Option Parsed_Num) × Bool × UInt8 × UInt32) :=
  let raven_mc : Nat := parse_kanji_numeral__loop0_m surface start kl all_digits first_d k0
  do
    let mut all_digits := all_digits
    let mut first_d := first_d
    let mut k0 := k0
    if !(decide (k0 < kl)) then
      return (none, all_digits, first_d, k0)
    let raven_mcur ← parse_kanji_numeral__loop0_measure surface start kl all_digits first_d k0
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← parse_kanji_numeral__loop0_body surface start kl all_digits first_d k0
    all_digits := raven_tb.2.2.1
    first_d := raven_tb.2.2.2.1
    k0 := raven_tb.2.2.2.2
    if raven_tb.1 == 1 then
      return (none, all_digits, first_d, k0)
    let raven_mr := parse_kanji_numeral__loop0_measure surface start kl all_digits first_d k0
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : parse_kanji_numeral__loop0_m surface start kl all_digits first_d k0 < raven_mc then
      parse_kanji_numeral__loop0 surface start kl all_digits first_d k0
    else
      if (decide (k0 < kl)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, all_digits, first_d, k0)
termination_by parse_kanji_numeral__loop0_m surface start kl all_digits first_d k0
decreasing_by all_goals exact h

def parse_kanji_numeral__loop1_measure (surface : (Array UInt32)) (start : UInt32) (kl : UInt32) (fail : Parsed_Num) (total : UInt64) (u_section : UInt64) (cur_digit : UInt64) (has_digit : Bool) (last_big_rank : UInt32) (last_small_rank : UInt32) (k : UInt32) : Except RavenFault Int := pure ((kl.toNat : Int) - (k.toNat : Int))
def parse_kanji_numeral__loop1_m (surface : (Array UInt32)) (start : UInt32) (kl : UInt32) (fail : Parsed_Num) (total : UInt64) (u_section : UInt64) (cur_digit : UInt64) (has_digit : Bool) (last_big_rank : UInt32) (last_small_rank : UInt32) (k : UInt32) : Nat := match parse_kanji_numeral__loop1_measure surface start kl fail total u_section cur_digit has_digit last_big_rank last_small_rank k with | .ok v => v.toNat | .error _ => 0

def parse_kanji_numeral__loop1_body (surface : (Array UInt32)) (start : UInt32) (kl : UInt32) (fail : Parsed_Num) (total : UInt64) (u_section : UInt64) (cur_digit : UInt64) (has_digit : Bool) (last_big_rank : UInt32) (last_small_rank : UInt32) (k : UInt32) : Except RavenFault (Nat × (Option Parsed_Num) × UInt64 × UInt64 × UInt64 × Bool × UInt32 × UInt32 × UInt32) := do
  let mut total := total
  let mut u_section := u_section
  let mut cur_digit := cur_digit
  let mut has_digit := has_digit
  let mut last_big_rank := last_big_rank
  let mut last_small_rank := last_small_rank
  let mut k := k
  let mut r : UInt32 ← (do let x13 ← (do let x12 ← (raven_add_u32 start k); pure (x12.toNat : Int)); (raven_aget surface x13))
  let mut d_17 : UInt8 ← (_root_.Verify.digit_value r true)
  if (decide (d_17 ≠ (255 : UInt8))) then
    if ((decide (d_17 = (0 : UInt8))) || has_digit) then
      return (2, (some fail), total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
    cur_digit := (raven_ofint_u64 (d_17.toNat : Int))
    has_digit := true
    let t14 ← (raven_add_u32 k (1 : UInt32))
    k := t14
    return (0, none, total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
  if (decide (r = (21313 : UInt32))) then
    if ((decide (last_small_rank ≤ (1 : UInt32))) || (has_digit && (decide (cur_digit = (1 : UInt64))))) then
      return (2, (some fail), total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
    let mut mult : UInt64 := (1 : UInt64)
    if has_digit then
      mult := cur_digit
    let t16 ← (do let x15 ← (raven_mul_u64 mult (10 : UInt64)); (raven_add_u64 u_section x15))
    u_section := t16
    cur_digit := (0 : UInt64)
    has_digit := false
    last_small_rank := (1 : UInt32)
  else
    if (decide (r = (30334 : UInt32))) then
      if (decide (last_small_rank ≤ (2 : UInt32))) then
        return (2, (some fail), total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
      let mut mult_19 : UInt64 := (1 : UInt64)
      if has_digit then
        mult_19 := cur_digit
      let t18 ← (do let x17 ← (raven_mul_u64 mult_19 (100 : UInt64)); (raven_add_u64 u_section x17))
      u_section := t18
      cur_digit := (0 : UInt64)
      has_digit := false
      last_small_rank := (2 : UInt32)
    else
      if (decide (r = (21315 : UInt32))) then
        if (decide (last_small_rank ≤ (3 : UInt32))) then
          return (2, (some fail), total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
        let mut mult_20 : UInt64 := (1 : UInt64)
        if has_digit then
          mult_20 := cur_digit
        let t20 ← (do let x19 ← (raven_mul_u64 mult_20 (1000 : UInt64)); (raven_add_u64 u_section x19))
        u_section := t20
        cur_digit := (0 : UInt64)
        has_digit := false
        last_small_rank := (3 : UInt32)
      else
        if (decide (r = (19975 : UInt32))) then
          if (decide (last_big_rank ≤ (1 : UInt32))) then
            return (2, (some fail), total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
          if has_digit then
            let t21 ← (raven_add_u64 u_section cur_digit)
            u_section := t21
          if (decide (u_section = (0 : UInt64))) then
            return (2, (some fail), total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
          let t23 ← (do let x22 ← (raven_mul_u64 u_section (10000 : UInt64)); (raven_add_u64 total x22))
          total := t23
          u_section := (0 : UInt64)
          cur_digit := (0 : UInt64)
          has_digit := false
          last_big_rank := (1 : UInt32)
          last_small_rank := (4 : UInt32)
        else
          if (decide (r = (20740 : UInt32))) then
            if (decide (last_big_rank ≤ (2 : UInt32))) then
              return (2, (some fail), total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
            if has_digit then
              let t24 ← (raven_add_u64 u_section cur_digit)
              u_section := t24
            if (decide (u_section = (0 : UInt64))) then
              return (2, (some fail), total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
            let t26 ← (do let x25 ← (raven_mul_u64 u_section (100000000 : UInt64)); (raven_add_u64 total x25))
            total := t26
            u_section := (0 : UInt64)
            cur_digit := (0 : UInt64)
            has_digit := false
            last_big_rank := (2 : UInt32)
            last_small_rank := (4 : UInt32)
          else
            if (decide (r = (20806 : UInt32))) then
              if (decide (last_big_rank ≤ (3 : UInt32))) then
                return (2, (some fail), total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
              if has_digit then
                let t27 ← (raven_add_u64 u_section cur_digit)
                u_section := t27
              if (decide (u_section = (0 : UInt64))) then
                return (2, (some fail), total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
              let t29 ← (do let x28 ← (raven_mul_u64 u_section (1000000000000 : UInt64)); (raven_add_u64 total x28))
              total := t29
              u_section := (0 : UInt64)
              cur_digit := (0 : UInt64)
              has_digit := false
              last_big_rank := (3 : UInt32)
              last_small_rank := (4 : UInt32)
            else
              return (2, (some fail), total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
  let t30 ← (raven_add_u32 k (1 : UInt32))
  k := t30
  return (0, none, total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)

def parse_kanji_numeral__loop1 (surface : (Array UInt32)) (start : UInt32) (kl : UInt32) (fail : Parsed_Num) (total : UInt64) (u_section : UInt64) (cur_digit : UInt64) (has_digit : Bool) (last_big_rank : UInt32) (last_small_rank : UInt32) (k : UInt32) : Except RavenFault ((Option Parsed_Num) × UInt64 × UInt64 × UInt64 × Bool × UInt32 × UInt32 × UInt32) :=
  let raven_mc : Nat := parse_kanji_numeral__loop1_m surface start kl fail total u_section cur_digit has_digit last_big_rank last_small_rank k
  do
    let mut total := total
    let mut u_section := u_section
    let mut cur_digit := cur_digit
    let mut has_digit := has_digit
    let mut last_big_rank := last_big_rank
    let mut last_small_rank := last_small_rank
    let mut k := k
    if !(decide (k < kl)) then
      return (none, total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
    let raven_mcur ← parse_kanji_numeral__loop1_measure surface start kl fail total u_section cur_digit has_digit last_big_rank last_small_rank k
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← parse_kanji_numeral__loop1_body surface start kl fail total u_section cur_digit has_digit last_big_rank last_small_rank k
    total := raven_tb.2.2.1
    u_section := raven_tb.2.2.2.1
    cur_digit := raven_tb.2.2.2.2.1
    has_digit := raven_tb.2.2.2.2.2.1
    last_big_rank := raven_tb.2.2.2.2.2.2.1
    last_small_rank := raven_tb.2.2.2.2.2.2.2.1
    k := raven_tb.2.2.2.2.2.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
    let raven_mr := parse_kanji_numeral__loop1_measure surface start kl fail total u_section cur_digit has_digit last_big_rank last_small_rank k
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : parse_kanji_numeral__loop1_m surface start kl fail total u_section cur_digit has_digit last_big_rank last_small_rank k < raven_mc then
      parse_kanji_numeral__loop1 surface start kl fail total u_section cur_digit has_digit last_big_rank last_small_rank k
    else
      if (decide (k < kl)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, total, u_section, cur_digit, has_digit, last_big_rank, last_small_rank, k)
termination_by parse_kanji_numeral__loop1_m surface start kl fail total u_section cur_digit has_digit last_big_rank last_small_rank k
decreasing_by all_goals exact h

-- verify.odin:242:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site verify.odin:244:7: Len_In_Range (u32)
-- fault site verify.odin:245:66: No_Overflow (u32)
-- fault site verify.odin:253:18: No_Overflow (u32)
-- fault site verify.odin:254:20: Index_In_Bounds (u32)
-- fault site verify.odin:254:28: No_Overflow (u32)
-- fault site verify.odin:262:3: No_Overflow (u32)
-- fault site verify.odin:267:16: No_Overflow (u32)
-- fault site verify.odin:275:15: No_Overflow (u32)
-- fault site verify.odin:291:18: No_Overflow (u32)
-- fault site verify.odin:292:8: Index_In_Bounds (u32)
-- fault site verify.odin:292:16: No_Overflow (u32)
-- fault site verify.odin:300:4: No_Overflow (u32)
-- fault site verify.odin:311:4: No_Overflow (u64)
-- fault site verify.odin:311:15: No_Overflow (u64)
-- fault site verify.odin:323:4: No_Overflow (u64)
-- fault site verify.odin:323:15: No_Overflow (u64)
-- fault site verify.odin:335:4: No_Overflow (u64)
-- fault site verify.odin:335:15: No_Overflow (u64)
-- fault site verify.odin:344:5: No_Overflow (u64)
-- fault site verify.odin:349:4: No_Overflow (u64)
-- fault site verify.odin:349:13: No_Overflow (u64)
-- fault site verify.odin:360:5: No_Overflow (u64)
-- fault site verify.odin:365:4: No_Overflow (u64)
-- fault site verify.odin:365:13: No_Overflow (u64)
-- fault site verify.odin:376:5: No_Overflow (u64)
-- fault site verify.odin:381:4: No_Overflow (u64)
-- fault site verify.odin:381:13: No_Overflow (u64)
-- fault site verify.odin:390:3: No_Overflow (u32)
-- fault site verify.odin:393:3: No_Overflow (u64)
-- fault site verify.odin:395:2: No_Overflow (u64)
-- fault site verify.odin:400:14: No_Overflow (u32)
def parse_kanji_numeral (surface : (Array UInt32)) (start : UInt32) (kl : UInt32) : Except RavenFault Parsed_Num := do
  let mut fail : Parsed_Num := ({ end_pos := start, val := (0 : UInt64), n_digits := (0 : UInt32), has_val := false, ok := false } : Parsed_Num)
  let mut n : UInt32 ← (raven_len_u32 surface.size)
  let t2 ← (if (((decide (kl = (0 : UInt32))) || (decide (kl > (32 : UInt32)))) || (decide (start > n))) then pure true else (do let x1 ← (raven_sub_u32 n start); pure (decide (kl > x1))))
  if t2 then
    return fail
  let mut all_digits : Bool := true
  let mut first_d : UInt8 := (0 : UInt8)
  let mut k0 : UInt32 := (0 : UInt32)
  let t7 ← parse_kanji_numeral__loop0 surface start kl all_digits first_d k0
  all_digits := t7.2.1
  first_d := t7.2.2.1
  k0 := t7.2.2.2
  if all_digits then
    if (decide (kl = (1 : UInt32))) then
      let t9 ← (do let x8 ← (raven_add_u32 start (1 : UInt32)); pure ({ end_pos := x8, val := (raven_ofint_u64 (first_d.toNat : Int)), n_digits := (1 : UInt32), has_val := true, ok := true } : Parsed_Num))
      return t9
    let t11 ← (do let x10 ← (raven_add_u32 start kl); pure ({ end_pos := x10, val := (0 : UInt64), n_digits := kl, has_val := false, ok := true } : Parsed_Num))
    return t11
  let mut total : UInt64 := (0 : UInt64)
  let mut u_section : UInt64 := (0 : UInt64)
  let mut cur_digit : UInt64 := (0 : UInt64)
  let mut has_digit : Bool := false
  let mut last_big_rank : UInt32 := (4 : UInt32)
  let mut last_small_rank : UInt32 := (4 : UInt32)
  let mut k : UInt32 := (0 : UInt32)
  let t31 ← parse_kanji_numeral__loop1 surface start kl fail total u_section cur_digit has_digit last_big_rank last_small_rank k
  total := t31.2.1
  u_section := t31.2.2.1
  cur_digit := t31.2.2.2.1
  has_digit := t31.2.2.2.2.1
  last_big_rank := t31.2.2.2.2.2.1
  last_small_rank := t31.2.2.2.2.2.2.1
  k := t31.2.2.2.2.2.2.2
  if let some raven_r := t31.1 then
    return raven_r
  if has_digit then
    let t32 ← (raven_add_u64 u_section cur_digit)
    u_section := t32
  let t33 ← (raven_add_u64 total u_section)
  total := t33
  if (decide (total = (0 : UInt64))) then
    return fail
  let t35 ← (do let x34 ← (raven_add_u32 start kl); pure ({ end_pos := x34, val := total, n_digits := (0 : UInt32), has_val := true, ok := true } : Parsed_Num))
  return t35
-- proof obligation: a call of parse_kanji_numeral does not fault
def parse_kanji_numeral_no_fault (surface : (Array UInt32)) (start : UInt32) (kl : UInt32) : Prop := (_root_.Verify.parse_kanji_numeral surface start kl).toBool = true

def verify_protected_spans__loop0_measure (reading : (Array UInt32)) (surface : (Array UInt32)) (m : UInt32) (n : UInt32) (surf_pos : UInt32) (i : UInt32) : Except RavenFault Int := pure ((m.toNat : Int) - (i.toNat : Int))
def verify_protected_spans__loop0_m (reading : (Array UInt32)) (surface : (Array UInt32)) (m : UInt32) (n : UInt32) (surf_pos : UInt32) (i : UInt32) : Nat := match verify_protected_spans__loop0_measure reading surface m n surf_pos i with | .ok v => v.toNat | .error _ => 0

def verify_protected_spans__loop1_measure (reading : (Array UInt32)) (m : UInt32) (i : UInt32) : Except RavenFault Int := pure ((m.toNat : Int) - (i.toNat : Int))
def verify_protected_spans__loop1_m (reading : (Array UInt32)) (m : UInt32) (i : UInt32) : Nat := match verify_protected_spans__loop1_measure reading m i with | .ok v => v.toNat | .error _ => 0

def verify_protected_spans__loop1_body (reading : (Array UInt32)) (m : UInt32) (i : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32) := do
  let mut i := i
  let mut u_r2 : UInt32 ← (raven_aget reading (i.toNat : Int))
  if ((decide (u_r2 < (33 : UInt32))) || (decide (u_r2 > (126 : UInt32)))) then
    return (1, none, i)
  let t3 ← (raven_add_u32 i (1 : UInt32))
  i := t3
  return (0, none, i)

def verify_protected_spans__loop1 (reading : (Array UInt32)) (m : UInt32) (i : UInt32) : Except RavenFault ((Option Bool) × UInt32) :=
  let raven_mc : Nat := verify_protected_spans__loop1_m reading m i
  do
    let mut i := i
    if !(decide (i < m)) then
      return (none, i)
    let raven_mcur ← verify_protected_spans__loop1_measure reading m i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_protected_spans__loop1_body reading m i
    i := raven_tb.2.2
    if raven_tb.1 == 1 then
      return (none, i)
    let raven_mr := verify_protected_spans__loop1_measure reading m i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_protected_spans__loop1_m reading m i < raven_mc then
      verify_protected_spans__loop1 reading m i
    else
      if (decide (i < m)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, i)
termination_by verify_protected_spans__loop1_m reading m i
decreasing_by all_goals exact h

def verify_protected_spans__loop2_measure (reading : (Array UInt32)) (surface : (Array UInt32)) (run_len : UInt32) (k0 : UInt32) : Except RavenFault Int := pure ((run_len.toNat : Int) - (k0.toNat : Int))
def verify_protected_spans__loop2_m (reading : (Array UInt32)) (surface : (Array UInt32)) (run_len : UInt32) (k0 : UInt32) : Nat := match verify_protected_spans__loop2_measure reading surface run_len k0 with | .ok v => v.toNat | .error _ => 0

def verify_protected_spans__loop2_body (reading : (Array UInt32)) (surface : (Array UInt32)) (run_len : UInt32) (k0 : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32) := do
  let mut k0 := k0
  let t7 ← (do let x5 ← (raven_aget surface (k0.toNat : Int)); let x6 ← (raven_aget reading (k0.toNat : Int)); pure (decide (x5 ≠ x6)))
  if t7 then
    return (2, (some false), k0)
  let t8 ← (raven_add_u32 k0 (1 : UInt32))
  k0 := t8
  return (0, none, k0)

def verify_protected_spans__loop2 (reading : (Array UInt32)) (surface : (Array UInt32)) (run_len : UInt32) (k0 : UInt32) : Except RavenFault ((Option Bool) × UInt32) :=
  let raven_mc : Nat := verify_protected_spans__loop2_m reading surface run_len k0
  do
    let mut k0 := k0
    if !(decide (k0 < run_len)) then
      return (none, k0)
    let raven_mcur ← verify_protected_spans__loop2_measure reading surface run_len k0
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_protected_spans__loop2_body reading surface run_len k0
    k0 := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, k0)
    let raven_mr := verify_protected_spans__loop2_measure reading surface run_len k0
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_protected_spans__loop2_m reading surface run_len k0 < raven_mc then
      verify_protected_spans__loop2 reading surface run_len k0
    else
      if (decide (k0 < run_len)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, k0)
termination_by verify_protected_spans__loop2_m reading surface run_len k0
decreasing_by all_goals exact h

def verify_protected_spans__loop3_measure (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (max_p : UInt32) (found : Bool) (found_at : UInt32) (p : UInt32) : Except RavenFault Int := pure (((max_p.toNat : Int) + (1 : Int)) - (p.toNat : Int))
def verify_protected_spans__loop3_m (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (max_p : UInt32) (found : Bool) (found_at : UInt32) (p : UInt32) : Nat := match verify_protected_spans__loop3_measure reading surface run_start run_len max_p found found_at p with | .ok v => v.toNat | .error _ => 0

def verify_protected_spans__loop4_measure (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (p : UInt32) (eq : Bool) (k1 : UInt32) : Except RavenFault Int := pure ((run_len.toNat : Int) - (k1.toNat : Int))
def verify_protected_spans__loop4_m (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (p : UInt32) (eq : Bool) (k1 : UInt32) : Nat := match verify_protected_spans__loop4_measure reading surface run_start run_len p eq k1 with | .ok v => v.toNat | .error _ => 0

def verify_protected_spans__loop4_body (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (p : UInt32) (eq : Bool) (k1 : UInt32) : Except RavenFault (Nat × (Option Bool) × Bool × UInt32) := do
  let mut eq := eq
  let mut k1 := k1
  let t18 ← (do let x16 ← (do let x13 ← (do let x12 ← (raven_add_u32 p k1); pure (x12.toNat : Int)); (raven_aget surface x13)); let x17 ← (do let x15 ← (do let x14 ← (raven_add_u32 run_start k1); pure (x14.toNat : Int)); (raven_aget reading x15)); pure (decide (x16 ≠ x17)))
  if t18 then
    eq := false
    return (1, none, eq, k1)
  let t19 ← (raven_add_u32 k1 (1 : UInt32))
  k1 := t19
  return (0, none, eq, k1)

def verify_protected_spans__loop4 (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (p : UInt32) (eq : Bool) (k1 : UInt32) : Except RavenFault ((Option Bool) × Bool × UInt32) :=
  let raven_mc : Nat := verify_protected_spans__loop4_m reading surface run_start run_len p eq k1
  do
    let mut eq := eq
    let mut k1 := k1
    if !(decide (k1 < run_len)) then
      return (none, eq, k1)
    let raven_mcur ← verify_protected_spans__loop4_measure reading surface run_start run_len p eq k1
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_protected_spans__loop4_body reading surface run_start run_len p eq k1
    eq := raven_tb.2.2.1
    k1 := raven_tb.2.2.2
    if raven_tb.1 == 1 then
      return (none, eq, k1)
    let raven_mr := verify_protected_spans__loop4_measure reading surface run_start run_len p eq k1
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_protected_spans__loop4_m reading surface run_start run_len p eq k1 < raven_mc then
      verify_protected_spans__loop4 reading surface run_start run_len p eq k1
    else
      if (decide (k1 < run_len)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, eq, k1)
termination_by verify_protected_spans__loop4_m reading surface run_start run_len p eq k1
decreasing_by all_goals exact h

def verify_protected_spans__loop3_body (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (max_p : UInt32) (found : Bool) (found_at : UInt32) (p : UInt32) : Except RavenFault (Nat × (Option Bool) × Bool × UInt32 × UInt32) := do
  let mut found := found
  let mut found_at := found_at
  let mut p := p
  let mut eq : Bool := true
  let mut k1 : UInt32 := (0 : UInt32)
  let t20 ← verify_protected_spans__loop4 reading surface run_start run_len p eq k1
  eq := t20.2.1
  k1 := t20.2.2
  if eq then
    found := true
    found_at := p
    return (1, none, found, found_at, p)
  let t21 ← (raven_add_u32 p (1 : UInt32))
  p := t21
  return (0, none, found, found_at, p)

def verify_protected_spans__loop3 (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (max_p : UInt32) (found : Bool) (found_at : UInt32) (p : UInt32) : Except RavenFault ((Option Bool) × Bool × UInt32 × UInt32) :=
  let raven_mc : Nat := verify_protected_spans__loop3_m reading surface run_start run_len max_p found found_at p
  do
    let mut found := found
    let mut found_at := found_at
    let mut p := p
    if !(decide (p ≤ max_p)) then
      return (none, found, found_at, p)
    let raven_mcur ← verify_protected_spans__loop3_measure reading surface run_start run_len max_p found found_at p
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_protected_spans__loop3_body reading surface run_start run_len max_p found found_at p
    found := raven_tb.2.2.1
    found_at := raven_tb.2.2.2.1
    p := raven_tb.2.2.2.2
    if raven_tb.1 == 1 then
      return (none, found, found_at, p)
    let raven_mr := verify_protected_spans__loop3_measure reading surface run_start run_len max_p found found_at p
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_protected_spans__loop3_m reading surface run_start run_len max_p found found_at p < raven_mc then
      verify_protected_spans__loop3 reading surface run_start run_len max_p found found_at p
    else
      if (decide (p ≤ max_p)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, found, found_at, p)
termination_by verify_protected_spans__loop3_m reading surface run_start run_len max_p found found_at p
decreasing_by all_goals exact h

def verify_protected_spans__loop5_measure (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (tail_start : UInt32) (k2 : UInt32) : Except RavenFault Int := pure ((run_len.toNat : Int) - (k2.toNat : Int))
def verify_protected_spans__loop5_m (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (tail_start : UInt32) (k2 : UInt32) : Nat := match verify_protected_spans__loop5_measure reading surface run_start run_len tail_start k2 with | .ok v => v.toNat | .error _ => 0

def verify_protected_spans__loop5_body (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (tail_start : UInt32) (k2 : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32) := do
  let mut k2 := k2
  let t30 ← (do let x28 ← (do let x25 ← (do let x24 ← (raven_add_u32 tail_start k2); pure (x24.toNat : Int)); (raven_aget surface x25)); let x29 ← (do let x27 ← (do let x26 ← (raven_add_u32 run_start k2); pure (x26.toNat : Int)); (raven_aget reading x27)); pure (decide (x28 ≠ x29)))
  if t30 then
    return (2, (some false), k2)
  let t31 ← (raven_add_u32 k2 (1 : UInt32))
  k2 := t31
  return (0, none, k2)

def verify_protected_spans__loop5 (reading : (Array UInt32)) (surface : (Array UInt32)) (run_start : UInt32) (run_len : UInt32) (tail_start : UInt32) (k2 : UInt32) : Except RavenFault ((Option Bool) × UInt32) :=
  let raven_mc : Nat := verify_protected_spans__loop5_m reading surface run_start run_len tail_start k2
  do
    let mut k2 := k2
    if !(decide (k2 < run_len)) then
      return (none, k2)
    let raven_mcur ← verify_protected_spans__loop5_measure reading surface run_start run_len tail_start k2
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_protected_spans__loop5_body reading surface run_start run_len tail_start k2
    k2 := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, k2)
    let raven_mr := verify_protected_spans__loop5_measure reading surface run_start run_len tail_start k2
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_protected_spans__loop5_m reading surface run_start run_len tail_start k2 < raven_mc then
      verify_protected_spans__loop5 reading surface run_start run_len tail_start k2
    else
      if (decide (k2 < run_len)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, k2)
termination_by verify_protected_spans__loop5_m reading surface run_start run_len tail_start k2
decreasing_by all_goals exact h

def verify_protected_spans__loop0_body (reading : (Array UInt32)) (surface : (Array UInt32)) (m : UInt32) (n : UInt32) (surf_pos : UInt32) (i : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32 × UInt32) := do
  let mut surf_pos := surf_pos
  let mut i := i
  let mut r : UInt32 ← (raven_aget reading (i.toNat : Int))
  if ((decide (r < (33 : UInt32))) || (decide (r > (126 : UInt32)))) then
    let t1 ← (raven_add_u32 i (1 : UInt32))
    i := t1
    return (0, none, surf_pos, i)
  let mut run_start : UInt32 := i
  let t2 ← (raven_add_u32 i (1 : UInt32))
  i := t2
  let t4 ← verify_protected_spans__loop1 reading m i
  i := t4.2
  let mut run_len : UInt32 ← (raven_sub_u32 i run_start)
  if (decide (run_start = (0 : UInt32))) then
    if (decide (run_len > n)) then
      return (2, (some false), surf_pos, i)
    let mut k0 : UInt32 := (0 : UInt32)
    let t9 ← verify_protected_spans__loop2 reading surface run_len k0
    k0 := t9.2
    if let some raven_r := t9.1 then
      return (2, (some raven_r), surf_pos, i)
    surf_pos := run_len
  else
    let t11 ← (if (decide (run_len > n)) then pure true else (do let x10 ← (raven_sub_u32 n run_len); pure (decide (surf_pos > x10))))
    if t11 then
      return (2, (some false), surf_pos, i)
    let mut max_p : UInt32 ← (raven_sub_u32 n run_len)
    let mut found : Bool := false
    let mut found_at : UInt32 := (0 : UInt32)
    let mut p : UInt32 := surf_pos
    let t22 ← verify_protected_spans__loop3 reading surface run_start run_len max_p found found_at p
    found := t22.2.1
    found_at := t22.2.2.1
    p := t22.2.2.2
    if (!found) then
      return (2, (some false), surf_pos, i)
    let t23 ← (raven_add_u32 found_at run_len)
    surf_pos := t23
  if ((decide (i = m)) && (decide (surf_pos ≠ n))) then
    if (decide (run_len > n)) then
      return (2, (some false), surf_pos, i)
    let mut tail_start : UInt32 ← (raven_sub_u32 n run_len)
    let mut k2 : UInt32 := (0 : UInt32)
    let t32 ← verify_protected_spans__loop5 reading surface run_start run_len tail_start k2
    k2 := t32.2
    if let some raven_r := t32.1 then
      return (2, (some raven_r), surf_pos, i)
  return (0, none, surf_pos, i)

def verify_protected_spans__loop0 (reading : (Array UInt32)) (surface : (Array UInt32)) (m : UInt32) (n : UInt32) (surf_pos : UInt32) (i : UInt32) : Except RavenFault ((Option Bool) × UInt32 × UInt32) :=
  let raven_mc : Nat := verify_protected_spans__loop0_m reading surface m n surf_pos i
  do
    let mut surf_pos := surf_pos
    let mut i := i
    if !(decide (i < m)) then
      return (none, surf_pos, i)
    let raven_mcur ← verify_protected_spans__loop0_measure reading surface m n surf_pos i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_protected_spans__loop0_body reading surface m n surf_pos i
    surf_pos := raven_tb.2.2.1
    i := raven_tb.2.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, surf_pos, i)
    let raven_mr := verify_protected_spans__loop0_measure reading surface m n surf_pos i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_protected_spans__loop0_m reading surface m n surf_pos i < raven_mc then
      verify_protected_spans__loop0 reading surface m n surf_pos i
    else
      if (decide (i < m)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, surf_pos, i)
termination_by verify_protected_spans__loop0_m reading surface m n surf_pos i
decreasing_by all_goals exact h

-- verify.odin:414:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site verify.odin:415:7: Len_In_Range (u32)
-- fault site verify.odin:416:7: Len_In_Range (u32)
-- fault site verify.odin:420:18: No_Overflow (u32)
-- fault site verify.odin:421:8: Index_In_Bounds (u32)
-- fault site verify.odin:423:4: No_Overflow (u32)
-- fault site verify.odin:427:3: No_Overflow (u32)
-- fault site verify.odin:429:19: No_Overflow (u32)
-- fault site verify.odin:430:10: Index_In_Bounds (u32)
-- fault site verify.odin:434:4: No_Overflow (u32)
-- fault site verify.odin:436:14: No_Overflow (u32)
-- fault site verify.odin:443:20: No_Overflow (u32)
-- fault site verify.odin:444:8: Index_In_Bounds (u32)
-- fault site verify.odin:444:23: Index_In_Bounds (u32)
-- fault site verify.odin:447:5: No_Overflow (u32)
-- fault site verify.odin:451:33: No_Overflow (u32)
-- fault site verify.odin:454:13: No_Overflow (u32)
-- fault site verify.odin:459:20: No_Overflow (u32)
-- fault site verify.odin:459:20: No_Overflow (u32)
-- fault site verify.odin:463:21: No_Overflow (u32)
-- fault site verify.odin:464:9: Index_In_Bounds (u32)
-- fault site verify.odin:464:17: No_Overflow (u32)
-- fault site verify.odin:464:28: Index_In_Bounds (u32)
-- fault site verify.odin:464:36: No_Overflow (u32)
-- fault site verify.odin:468:6: No_Overflow (u32)
-- fault site verify.odin:475:5: No_Overflow (u32)
-- fault site verify.odin:480:15: No_Overflow (u32)
-- fault site verify.odin:486:18: No_Overflow (u32)
-- fault site verify.odin:489:20: No_Overflow (u32)
-- fault site verify.odin:490:8: Index_In_Bounds (u32)
-- fault site verify.odin:490:16: No_Overflow (u32)
-- fault site verify.odin:490:36: Index_In_Bounds (u32)
-- fault site verify.odin:490:44: No_Overflow (u32)
-- fault site verify.odin:493:5: No_Overflow (u32)
def verify_protected_spans (reading : (Array UInt32)) (surface : (Array UInt32)) : Except RavenFault Bool := do
  let mut m : UInt32 ← (raven_len_u32 reading.size)
  let mut n : UInt32 ← (raven_len_u32 surface.size)
  let mut surf_pos : UInt32 := (0 : UInt32)
  let mut i : UInt32 := (0 : UInt32)
  let t33 ← verify_protected_spans__loop0 reading surface m n surf_pos i
  surf_pos := t33.2.1
  i := t33.2.2
  if let some raven_r := t33.1 then
    return raven_r
  return true
-- proof obligation: a call of verify_protected_spans does not fault
def verify_protected_spans_no_fault (reading : (Array UInt32)) (surface : (Array UInt32)) : Prop := (_root_.Verify.verify_protected_spans reading surface).toBool = true

def match_dict_entry__loop0_measure (mask : Mask) (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (entry : Dict_Entry) (out : Mask) (m : UInt32) (rlen : UInt32) (allow_rendaku : Bool) (allow_sokuon : Bool) (limit : UInt32) (i : UInt32) : Except RavenFault Int := pure (((limit.toNat : Int) + (1 : Int)) - (i.toNat : Int))
def match_dict_entry__loop0_m (mask : Mask) (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (entry : Dict_Entry) (out : Mask) (m : UInt32) (rlen : UInt32) (allow_rendaku : Bool) (allow_sokuon : Bool) (limit : UInt32) (i : UInt32) : Nat := match match_dict_entry__loop0_measure mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i with | .ok v => v.toNat | .error _ => 0

def match_dict_entry__loop1_measure (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (entry : Dict_Entry) (m : UInt32) (rlen : UInt32) (allow_rendaku : Bool) (allow_sokuon : Bool) (i : UInt32) (ok : Bool) (k : UInt32) : Except RavenFault Int := pure ((rlen.toNat : Int) - (k.toNat : Int))
def match_dict_entry__loop1_m (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (entry : Dict_Entry) (m : UInt32) (rlen : UInt32) (allow_rendaku : Bool) (allow_sokuon : Bool) (i : UInt32) (ok : Bool) (k : UInt32) : Nat := match match_dict_entry__loop1_measure reading dict_readings entry m rlen allow_rendaku allow_sokuon i ok k with | .ok v => v.toNat | .error _ => 0

def match_dict_entry__loop1_body (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (entry : Dict_Entry) (m : UInt32) (rlen : UInt32) (allow_rendaku : Bool) (allow_sokuon : Bool) (i : UInt32) (ok : Bool) (k : UInt32) : Except RavenFault (Nat × (Option Mask) × Bool × UInt32) := do
  let mut ok := ok
  let mut k := k
  let mut cur : UInt32 ← (raven_add_u32 i k)
  let mut rr : UInt32 ← (raven_aget reading (cur.toNat : Int))
  let mut dr : UInt32 ← (do let x7 ← (do let x6 ← (raven_add_u32 entry.read_off k); pure (x6.toNat : Int)); (raven_aget dict_readings x7))
  let mut rr_norm : UInt32 := rr
  if ((decide (rr_norm ≥ (12449 : UInt32))) && (decide (rr_norm ≤ (12534 : UInt32)))) then
    let t8 ← (raven_sub_u32 rr_norm (96 : UInt32))
    rr_norm := t8
  if (decide (rr_norm ≠ dr)) then
    let mut ok_alt : Bool := false
    if (((((decide (k = (0 : UInt32))) && allow_rendaku) && (decide (cur > (0 : UInt32)))) && (decide (dr ≥ (12353 : UInt32)))) && (decide (dr ≤ (12438 : UInt32)))) then
      let t10 ← (do let x9 ← (_root_.Verify.rendaku_unvoice rr); pure (decide (x9 = dr)))
      if t10 then
        ok_alt := true
    let t14 ← (do let x13 ← (do let x12 ← (if (!ok_alt) then (do let x11 ← (raven_add_u32 k (1 : UInt32)); pure (decide (x11 = rlen))) else pure false); pure (x12 && (decide (k > (0 : UInt32))))); pure (x13 && allow_sokuon))
    if t14 then
      let mut d_enc : UInt8 ← (_root_.Verify.hira_enc_codepoint dr)
      if ((((decide (d_enc = (15 : UInt8))) || (decide (d_enc = (13 : UInt8)))) || (decide (d_enc = (36 : UInt8)))) || (decide (d_enc = (33 : UInt8)))) then
        let t22 ← (do let x21 ← (do let x17 ← (do let x15 ← (_root_.Verify.hira_enc_codepoint rr); pure (decide (x15 = (35 : UInt8)))); (if x17 then (do let x16 ← (raven_add_u32 cur (1 : UInt32)); pure (decide (x16 < m))) else pure false)); (if x21 then (do let x20 ← (do let x19 ← (do let x18 ← (raven_add_u32 cur (1 : UInt32)); pure (x18.toNat : Int)); (raven_aget reading x19)); (_root_.Verify.is_voiceless_obstruent x20)) else pure false))
        if t22 then
          ok_alt := true
    if (!ok_alt) then
      ok := false
      return (1, none, ok, k)
  let t23 ← (raven_add_u32 k (1 : UInt32))
  k := t23
  return (0, none, ok, k)

def match_dict_entry__loop1 (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (entry : Dict_Entry) (m : UInt32) (rlen : UInt32) (allow_rendaku : Bool) (allow_sokuon : Bool) (i : UInt32) (ok : Bool) (k : UInt32) : Except RavenFault ((Option Mask) × Bool × UInt32) :=
  let raven_mc : Nat := match_dict_entry__loop1_m reading dict_readings entry m rlen allow_rendaku allow_sokuon i ok k
  do
    let mut ok := ok
    let mut k := k
    if !(decide (k < rlen)) then
      return (none, ok, k)
    let raven_mcur ← match_dict_entry__loop1_measure reading dict_readings entry m rlen allow_rendaku allow_sokuon i ok k
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← match_dict_entry__loop1_body reading dict_readings entry m rlen allow_rendaku allow_sokuon i ok k
    ok := raven_tb.2.2.1
    k := raven_tb.2.2.2
    if raven_tb.1 == 1 then
      return (none, ok, k)
    let raven_mr := match_dict_entry__loop1_measure reading dict_readings entry m rlen allow_rendaku allow_sokuon i ok k
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : match_dict_entry__loop1_m reading dict_readings entry m rlen allow_rendaku allow_sokuon i ok k < raven_mc then
      match_dict_entry__loop1 reading dict_readings entry m rlen allow_rendaku allow_sokuon i ok k
    else
      if (decide (k < rlen)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, ok, k)
termination_by match_dict_entry__loop1_m reading dict_readings entry m rlen allow_rendaku allow_sokuon i ok k
decreasing_by all_goals exact h

def match_dict_entry__loop0_body (mask : Mask) (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (entry : Dict_Entry) (out : Mask) (m : UInt32) (rlen : UInt32) (allow_rendaku : Bool) (allow_sokuon : Bool) (limit : UInt32) (i : UInt32) : Except RavenFault (Nat × (Option Mask) × Mask × UInt32) := do
  let mut out := out
  let mut i := i
  let t5 ← (do let x4 ← (do let x3 ← (raven_shl_u64 (1 : UInt64) (i.toNat : Int)); pure (mask.lo &&& x3)); pure (decide (x4 ≠ (0 : UInt64))))
  if t5 then
    let mut ok : Bool := true
    let mut k : UInt32 := (0 : UInt32)
    let t24 ← match_dict_entry__loop1 reading dict_readings entry m rlen allow_rendaku allow_sokuon i ok k
    ok := t24.2.1
    k := t24.2.2
    if ok then
      let mut end_i : UInt32 ← (raven_add_u32 i rlen)
      if (decide (end_i < (64 : UInt32))) then
        let t26 ← (do let x25 ← (raven_shl_u64 (1 : UInt64) (end_i.toNat : Int)); pure (out.lo ||| x25))
        out := { out with lo := t26 }
      else
        if (decide (end_i = (64 : UInt32))) then
          out := { out with hi := true }
  let t27 ← (raven_add_u32 i (1 : UInt32))
  i := t27
  return (0, none, out, i)

def match_dict_entry__loop0 (mask : Mask) (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (entry : Dict_Entry) (out : Mask) (m : UInt32) (rlen : UInt32) (allow_rendaku : Bool) (allow_sokuon : Bool) (limit : UInt32) (i : UInt32) : Except RavenFault ((Option Mask) × Mask × UInt32) :=
  let raven_mc : Nat := match_dict_entry__loop0_m mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i
  do
    let mut out := out
    let mut i := i
    if !(decide (i ≤ limit)) then
      return (none, out, i)
    let raven_mcur ← match_dict_entry__loop0_measure mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← match_dict_entry__loop0_body mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i
    out := raven_tb.2.2.1
    i := raven_tb.2.2.2
    let raven_mr := match_dict_entry__loop0_measure mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : match_dict_entry__loop0_m mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i < raven_mc then
      match_dict_entry__loop0 mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i
    else
      if (decide (i ≤ limit)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, out, i)
termination_by match_dict_entry__loop0_m mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i
decreasing_by all_goals exact h

-- verify.odin:506:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site verify.odin:516:7: Len_In_Range (u32)
-- fault site verify.odin:517:13: Len_In_Range (u32)
-- fault site verify.odin:522:40: No_Overflow (u32)
-- fault site verify.odin:527:11: No_Overflow (u32)
-- fault site verify.odin:530:18: No_Overflow (u32)
-- fault site verify.odin:530:18: No_Overflow (u32)
-- fault site verify.odin:531:18: Shift_In_Range (u64)
-- fault site verify.odin:535:20: No_Overflow (u32)
-- fault site verify.odin:536:12: No_Overflow (u32)
-- fault site verify.odin:537:11: Index_In_Bounds (u32)
-- fault site verify.odin:538:11: Index_In_Bounds (u32)
-- fault site verify.odin:538:25: No_Overflow (u32)
-- fault site verify.odin:541:16: No_Overflow (u32)
-- fault site verify.odin:550:20: No_Overflow (u32)
-- fault site verify.odin:553:49: No_Overflow (u32)
-- fault site verify.odin:553:87: Index_In_Bounds (u32)
-- fault site verify.odin:553:95: No_Overflow (u32)
-- fault site verify.odin:563:5: No_Overflow (u32)
-- fault site verify.odin:566:14: No_Overflow (u32)
-- fault site verify.odin:568:25: Shift_In_Range (u64)
-- fault site verify.odin:574:3: No_Overflow (u32)
def match_dict_entry (mask : Mask) (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (entry : Dict_Entry) : Except RavenFault Mask := do
  let mut out : Mask := ({ lo := (0 : UInt64), hi := false } : Mask)
  if (decide (mask.lo = (0 : UInt64))) then
    return out
  let mut m : UInt32 ← (raven_len_u32 reading.size)
  let mut d_total : UInt32 ← (raven_len_u32 dict_readings.size)
  let mut rlen : UInt32 := (raven_ofint_u32 (entry.read_len.toNat : Int))
  if (((decide (m > (64 : UInt32))) || (decide (rlen = (0 : UInt32)))) || (decide (rlen > m))) then
    return out
  let t2 ← (if (decide (entry.read_off > d_total)) then pure true else (do let x1 ← (raven_sub_u32 d_total entry.read_off); pure (decide (rlen > x1))))
  if t2 then
    return out
  let mut allow_rendaku : Bool := (decide ((entry.flags &&& (1 : UInt8)) ≠ (0 : UInt8)))
  let mut allow_sokuon : Bool := (decide ((entry.flags &&& (2 : UInt8)) ≠ (0 : UInt8)))
  let mut limit : UInt32 ← (raven_sub_u32 m rlen)
  let mut i : UInt32 := (0 : UInt32)
  let t28 ← match_dict_entry__loop0 mask reading dict_readings entry out m rlen allow_rendaku allow_sokuon limit i
  out := t28.2.1
  i := t28.2.2
  return out
-- proof obligation: a call of match_dict_entry does not fault
def match_dict_entry_no_fault (mask : Mask) (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (entry : Dict_Entry) : Prop := (_root_.Verify.match_dict_entry mask reading dict_readings entry).toBool = true

def verify_reading__loop0_measure (surface : (Array UInt32)) (n : UInt32) (jc : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (jc.toNat : Int))
def verify_reading__loop0_m (surface : (Array UInt32)) (n : UInt32) (jc : UInt32) : Nat := match verify_reading__loop0_measure surface n jc with | .ok v => v.toNat | .error _ => 0

def verify_reading__loop0_body (surface : (Array UInt32)) (n : UInt32) (jc : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32) := do
  let mut jc := jc
  let t5 ← (do let x4 ← (do let x3 ← (raven_aget surface (jc.toNat : Int)); (_root_.Verify.is_valid_surface_codepoint x3)); pure (!x4))
  if t5 then
    return (2, (some false), jc)
  let t6 ← (raven_add_u32 jc (1 : UInt32))
  jc := t6
  return (0, none, jc)

def verify_reading__loop0 (surface : (Array UInt32)) (n : UInt32) (jc : UInt32) : Except RavenFault ((Option Bool) × UInt32) :=
  let raven_mc : Nat := verify_reading__loop0_m surface n jc
  do
    let mut jc := jc
    if !(decide (jc < n)) then
      return (none, jc)
    let raven_mcur ← verify_reading__loop0_measure surface n jc
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_reading__loop0_body surface n jc
    jc := raven_tb.2.2
    if raven_tb.1 == 2 then
      return (raven_tb.2.1, jc)
    let raven_mr := verify_reading__loop0_measure surface n jc
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_reading__loop0_m surface n jc < raven_mc then
      verify_reading__loop0 surface n jc
    else
      if (decide (jc < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, jc)
termination_by verify_reading__loop0_m surface n jc
decreasing_by all_goals exact h

def verify_reading__loop1_measure (reading : (Array UInt32)) (surface : (Array UInt32)) (dict_readings : (Array UInt32)) (dict_entries : (Array Dict_Entry)) (m : UInt32) (n : UInt32) (n_entries : UInt32) (dp : (Vector Mask 129)) (j : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (j.toNat : Int))
def verify_reading__loop1_m (reading : (Array UInt32)) (surface : (Array UInt32)) (dict_readings : (Array UInt32)) (dict_entries : (Array Dict_Entry)) (m : UInt32) (n : UInt32) (n_entries : UInt32) (dp : (Vector Mask 129)) (j : UInt32) : Nat := match verify_reading__loop1_measure reading surface dict_readings dict_entries m n n_entries dp j with | .ok v => v.toNat | .error _ => 0

def verify_reading__loop2_measure (reading : (Array UInt32)) (m : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (sj : UInt32) (i1 : UInt32) : Except RavenFault Int := pure ((m.toNat : Int) - (i1.toNat : Int))
def verify_reading__loop2_m (reading : (Array UInt32)) (m : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (sj : UInt32) (i1 : UInt32) : Nat := match verify_reading__loop2_measure reading m dp j mask sj i1 with | .ok v => v.toNat | .error _ => 0

def verify_reading__loop2_body (reading : (Array UInt32)) (m : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (sj : UInt32) (i1 : UInt32) : Except RavenFault (Nat × (Option Bool) × (Vector Mask 129) × UInt32) := do
  let mut dp := dp
  let mut i1 := i1
  let t13 ← (do let x12 ← (do let x11 ← (raven_shl_u64 (1 : UInt64) (i1.toNat : Int)); pure (mask.lo &&& x11)); pure (decide (x12 ≠ (0 : UInt64))))
  if t13 then
    let t15 ← (do let x14 ← (raven_aget reading (i1.toNat : Int)); (_root_.Verify.runes_kana_equivalent x14 sj))
    if t15 then
      let mut nxt : UInt32 ← (raven_add_u32 i1 (1 : UInt32))
      if (decide (nxt < (64 : UInt32))) then
        let t17 ← (do let x16 ← (raven_add_u32 j (1 : UInt32)); pure (x16.toNat : Int))
        let t18 ← raven_vget dp t17
        let t24 ← (do let x22 ← (do let x21 ← (do let x20 ← (do let x19 ← (raven_add_u32 j (1 : UInt32)); pure (x19.toNat : Int)); (raven_vget dp x20)); pure x21.lo); let x23 ← (raven_shl_u64 (1 : UInt64) (nxt.toNat : Int)); pure (x22 ||| x23))
        dp := (← raven_vset dp t17 { (← raven_vget dp t17) with lo := t24 })
      else
        if (decide (nxt = (64 : UInt32))) then
          let t26 ← (do let x25 ← (raven_add_u32 j (1 : UInt32)); pure (x25.toNat : Int))
          let t27 ← raven_vget dp t26
          dp := (← raven_vset dp t26 { (← raven_vget dp t26) with hi := true })
  let t28 ← (raven_add_u32 i1 (1 : UInt32))
  i1 := t28
  return (0, none, dp, i1)

def verify_reading__loop2 (reading : (Array UInt32)) (m : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (sj : UInt32) (i1 : UInt32) : Except RavenFault ((Option Bool) × (Vector Mask 129) × UInt32) :=
  let raven_mc : Nat := verify_reading__loop2_m reading m dp j mask sj i1
  do
    let mut dp := dp
    let mut i1 := i1
    if !(decide (i1 < m)) then
      return (none, dp, i1)
    let raven_mcur ← verify_reading__loop2_measure reading m dp j mask sj i1
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_reading__loop2_body reading m dp j mask sj i1
    dp := raven_tb.2.2.1
    i1 := raven_tb.2.2.2
    let raven_mr := verify_reading__loop2_measure reading m dp j mask sj i1
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_reading__loop2_m reading m dp j mask sj i1 < raven_mc then
      verify_reading__loop2 reading m dp j mask sj i1
    else
      if (decide (i1 < m)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, dp, i1)
termination_by verify_reading__loop2_m reading m dp j mask sj i1
decreasing_by all_goals exact h

def verify_reading__loop3_measure (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (dict_entries : (Array Dict_Entry)) (n : UInt32) (n_entries : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (ei : UInt32) : Except RavenFault Int := pure ((n_entries.toNat : Int) - (ei.toNat : Int))
def verify_reading__loop3_m (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (dict_entries : (Array Dict_Entry)) (n : UInt32) (n_entries : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (ei : UInt32) : Nat := match verify_reading__loop3_measure reading dict_readings dict_entries n n_entries dp j mask ei with | .ok v => v.toNat | .error _ => 0

def verify_reading__loop3_body (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (dict_entries : (Array Dict_Entry)) (n : UInt32) (n_entries : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (ei : UInt32) : Except RavenFault (Nat × (Option Bool) × (Vector Mask 129) × UInt32) := do
  let mut dp := dp
  let mut ei := ei
  let mut ent : Dict_Entry ← (raven_aget dict_entries (ei.toNat : Int))
  if (((decide ((raven_ofint_u32 (ent.surf_start.toNat : Int)) = j)) && (decide ((raven_ofint_u32 (ent.surf_end.toNat : Int)) > j))) && (decide ((raven_ofint_u32 (ent.surf_end.toNat : Int)) ≤ n))) then
    let mut md : Mask ← (_root_.Verify.match_dict_entry mask reading dict_readings ent)
    let mut se : UInt32 := (raven_ofint_u32 (ent.surf_end.toNat : Int))
    let t30 := (se.toNat : Int)
    let t31 ← raven_vget dp t30
    let t34 ← (do let x33 ← (do let x32 ← (raven_vget dp (se.toNat : Int)); pure x32.lo); pure (x33 ||| md.lo))
    dp := (← raven_vset dp t30 { (← raven_vget dp t30) with lo := t34 })
    let t35 := (se.toNat : Int)
    let t36 ← raven_vget dp t35
    let t39 ← (do let x38 ← (do let x37 ← (raven_vget dp (se.toNat : Int)); pure x37.hi); pure (x38 || md.hi))
    dp := (← raven_vset dp t35 { (← raven_vget dp t35) with hi := t39 })
  let t40 ← (raven_add_u32 ei (1 : UInt32))
  ei := t40
  return (0, none, dp, ei)

def verify_reading__loop3 (reading : (Array UInt32)) (dict_readings : (Array UInt32)) (dict_entries : (Array Dict_Entry)) (n : UInt32) (n_entries : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (ei : UInt32) : Except RavenFault ((Option Bool) × (Vector Mask 129) × UInt32) :=
  let raven_mc : Nat := verify_reading__loop3_m reading dict_readings dict_entries n n_entries dp j mask ei
  do
    let mut dp := dp
    let mut ei := ei
    if !(decide (ei < n_entries)) then
      return (none, dp, ei)
    let raven_mcur ← verify_reading__loop3_measure reading dict_readings dict_entries n n_entries dp j mask ei
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_reading__loop3_body reading dict_readings dict_entries n n_entries dp j mask ei
    dp := raven_tb.2.2.1
    ei := raven_tb.2.2.2
    let raven_mr := verify_reading__loop3_measure reading dict_readings dict_entries n n_entries dp j mask ei
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_reading__loop3_m reading dict_readings dict_entries n n_entries dp j mask ei < raven_mc then
      verify_reading__loop3 reading dict_readings dict_entries n n_entries dp j mask ei
    else
      if (decide (ei < n_entries)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, dp, ei)
termination_by verify_reading__loop3_m reading dict_readings dict_entries n n_entries dp j mask ei
decreasing_by all_goals exact h

def verify_reading__loop4_measure (reading : (Array UInt32)) (m : UInt32) (mask : Mask) (non_prot : Mask) (ip : UInt32) : Except RavenFault Int := pure ((m.toNat : Int) - (ip.toNat : Int))
def verify_reading__loop4_m (reading : (Array UInt32)) (m : UInt32) (mask : Mask) (non_prot : Mask) (ip : UInt32) : Nat := match verify_reading__loop4_measure reading m mask non_prot ip with | .ok v => v.toNat | .error _ => 0

def verify_reading__loop4_body (reading : (Array UInt32)) (m : UInt32) (mask : Mask) (non_prot : Mask) (ip : UInt32) : Except RavenFault (Nat × (Option Bool) × Mask × UInt32) := do
  let mut non_prot := non_prot
  let mut ip := ip
  let t102 ← (do let x101 ← (do let x100 ← (raven_shl_u64 (1 : UInt64) (ip.toNat : Int)); pure (mask.lo &&& x100)); pure (decide (x101 ≠ (0 : UInt64))))
  if t102 then
    let mut rp : UInt32 ← (raven_aget reading (ip.toNat : Int))
    if ((decide (rp < (33 : UInt32))) || (decide (rp > (126 : UInt32)))) then
      let t104 ← (do let x103 ← (raven_shl_u64 (1 : UInt64) (ip.toNat : Int)); pure (non_prot.lo ||| x103))
      non_prot := { non_prot with lo := t104 }
  let t105 ← (raven_add_u32 ip (1 : UInt32))
  ip := t105
  return (0, none, non_prot, ip)

def verify_reading__loop4 (reading : (Array UInt32)) (m : UInt32) (mask : Mask) (non_prot : Mask) (ip : UInt32) : Except RavenFault ((Option Bool) × Mask × UInt32) :=
  let raven_mc : Nat := verify_reading__loop4_m reading m mask non_prot ip
  do
    let mut non_prot := non_prot
    let mut ip := ip
    if !(decide (ip < m)) then
      return (none, non_prot, ip)
    let raven_mcur ← verify_reading__loop4_measure reading m mask non_prot ip
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_reading__loop4_body reading m mask non_prot ip
    non_prot := raven_tb.2.2.1
    ip := raven_tb.2.2.2
    let raven_mr := verify_reading__loop4_measure reading m mask non_prot ip
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_reading__loop4_m reading m mask non_prot ip < raven_mc then
      verify_reading__loop4 reading m mask non_prot ip
    else
      if (decide (ip < m)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, non_prot, ip)
termination_by verify_reading__loop4_m reading m mask non_prot ip
decreasing_by all_goals exact h

def verify_reading__loop5_measure (surface : (Array UInt32)) (n : UInt32) (j : UInt32) (k_end : UInt32) : Except RavenFault Int := pure ((n.toNat : Int) - (k_end.toNat : Int))
def verify_reading__loop5_m (surface : (Array UInt32)) (n : UInt32) (j : UInt32) (k_end : UInt32) : Nat := match verify_reading__loop5_measure surface n j k_end with | .ok v => v.toNat | .error _ => 0

def verify_reading__loop5_body (surface : (Array UInt32)) (n : UInt32) (j : UInt32) (k_end : UInt32) : Except RavenFault (Nat × (Option Bool) × UInt32) := do
  let mut k_end := k_end
  let mut rk : UInt32 ← (raven_aget surface (k_end.toNat : Int))
  let t203 ← (do let x202 ← (do let x201 ← (do let x200 ← (do let x199 ← (do let x198 ← (do let x197 ← (do let x196 ← (_root_.Verify.digit_value rk true); pure (decide (x196 = (255 : UInt8)))); pure (x197 && (decide (rk ≠ (21313 : UInt32))))); pure (x198 && (decide (rk ≠ (30334 : UInt32))))); pure (x199 && (decide (rk ≠ (21315 : UInt32))))); pure (x200 && (decide (rk ≠ (19975 : UInt32))))); pure (x201 && (decide (rk ≠ (20740 : UInt32))))); pure (x202 && (decide (rk ≠ (20806 : UInt32)))))
  if t203 then
    return (1, none, k_end)
  let t204 ← (raven_add_u32 k_end (1 : UInt32))
  k_end := t204
  return (0, none, k_end)

def verify_reading__loop5 (surface : (Array UInt32)) (n : UInt32) (j : UInt32) (k_end : UInt32) : Except RavenFault ((Option Bool) × UInt32) :=
  let raven_mc : Nat := verify_reading__loop5_m surface n j k_end
  do
    let mut k_end := k_end
    let t206 ← (if (decide (k_end < n)) then (do let x205 ← (raven_sub_u32 k_end j); pure (decide (x205 < (32 : UInt32)))) else pure false)
    if !t206 then
      return (none, k_end)
    let raven_mcur ← verify_reading__loop5_measure surface n j k_end
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_reading__loop5_body surface n j k_end
    k_end := raven_tb.2.2
    if raven_tb.1 == 1 then
      return (none, k_end)
    let raven_mr := verify_reading__loop5_measure surface n j k_end
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_reading__loop5_m surface n j k_end < raven_mc then
      verify_reading__loop5 surface n j k_end
    else
      let t208 ← (if (decide (k_end < n)) then (do let x207 ← (raven_sub_u32 k_end j); pure (decide (x207 < (32 : UInt32)))) else pure false)
      if t208 then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, k_end)
termination_by verify_reading__loop5_m surface n j k_end
decreasing_by all_goals exact h

def verify_reading__loop6_measure (reading : (Array UInt32)) (surface : (Array UInt32)) (n : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (max_kl : UInt32) (kl : UInt32) : Except RavenFault Int := pure (((max_kl.toNat : Int) + (1 : Int)) - (kl.toNat : Int))
def verify_reading__loop6_m (reading : (Array UInt32)) (surface : (Array UInt32)) (n : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (max_kl : UInt32) (kl : UInt32) : Nat := match verify_reading__loop6_measure reading surface n dp j mask max_kl kl with | .ok v => v.toNat | .error _ => 0

def verify_reading__loop6_body (reading : (Array UInt32)) (surface : (Array UInt32)) (n : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (max_kl : UInt32) (kl : UInt32) : Except RavenFault (Nat × (Option Bool) × (Vector Mask 129) × UInt32) := do
  let mut dp := dp
  let mut kl := kl
  let mut pk : Parsed_Num ← (_root_.Verify.parse_kanji_numeral surface j kl)
  if pk.ok then
    if (decide (kl ≥ (2 : UInt32))) then
      let mut u_mk : Mask ← (_root_.Verify.match_japanese_integer mask pk.val pk.has_val surface j pk.n_digits true reading)
      let t211 ← (do let x210 ← (raven_add_u32 j kl); pure (x210.toNat : Int))
      let t212 ← raven_vget dp t211
      let t217 ← (do let x216 ← (do let x215 ← (do let x214 ← (do let x213 ← (raven_add_u32 j kl); pure (x213.toNat : Int)); (raven_vget dp x214)); pure x215.lo); pure (x216 ||| u_mk.lo))
      dp := (← raven_vset dp t211 { (← raven_vget dp t211) with lo := t217 })
      let t219 ← (do let x218 ← (raven_add_u32 j kl); pure (x218.toNat : Int))
      let t220 ← raven_vget dp t219
      let t225 ← (do let x224 ← (do let x223 ← (do let x222 ← (do let x221 ← (raven_add_u32 j kl); pure (x221.toNat : Int)); (raven_vget dp x222)); pure x223.hi); pure (x224 || u_mk.hi))
      dp := (← raven_vset dp t219 { (← raven_vget dp t219) with hi := t225 })
    let t227 ← (if pk.has_val then (do let x226 ← (raven_add_u32 j kl); pure (decide (x226 < n))) else pure false)
    if t227 then
      let mut mc_48 : Mask ← (do let x230 ← (do let x229 ← (do let x228 ← (raven_add_u32 j kl); pure (x228.toNat : Int)); (raven_aget surface x229)); (_root_.Verify.match_special_counter mask pk.val x230 reading))
      let t233 ← (do let x232 ← (do let x231 ← (raven_add_u32 j kl); (raven_add_u32 x231 (1 : UInt32))); pure (x232.toNat : Int))
      let t234 ← raven_vget dp t233
      let t240 ← (do let x239 ← (do let x238 ← (do let x237 ← (do let x236 ← (do let x235 ← (raven_add_u32 j kl); (raven_add_u32 x235 (1 : UInt32))); pure (x236.toNat : Int)); (raven_vget dp x237)); pure x238.lo); pure (x239 ||| mc_48.lo))
      dp := (← raven_vset dp t233 { (← raven_vget dp t233) with lo := t240 })
      let t243 ← (do let x242 ← (do let x241 ← (raven_add_u32 j kl); (raven_add_u32 x241 (1 : UInt32))); pure (x242.toNat : Int))
      let t244 ← raven_vget dp t243
      let t250 ← (do let x249 ← (do let x248 ← (do let x247 ← (do let x246 ← (do let x245 ← (raven_add_u32 j kl); (raven_add_u32 x245 (1 : UInt32))); pure (x246.toNat : Int)); (raven_vget dp x247)); pure x248.hi); pure (x249 || mc_48.hi))
      dp := (← raven_vset dp t243 { (← raven_vget dp t243) with hi := t250 })
  let t251 ← (raven_add_u32 kl (1 : UInt32))
  kl := t251
  return (0, none, dp, kl)

def verify_reading__loop6 (reading : (Array UInt32)) (surface : (Array UInt32)) (n : UInt32) (dp : (Vector Mask 129)) (j : UInt32) (mask : Mask) (max_kl : UInt32) (kl : UInt32) : Except RavenFault ((Option Bool) × (Vector Mask 129) × UInt32) :=
  let raven_mc : Nat := verify_reading__loop6_m reading surface n dp j mask max_kl kl
  do
    let mut dp := dp
    let mut kl := kl
    if !(decide (kl ≤ max_kl)) then
      return (none, dp, kl)
    let raven_mcur ← verify_reading__loop6_measure reading surface n dp j mask max_kl kl
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_reading__loop6_body reading surface n dp j mask max_kl kl
    dp := raven_tb.2.2.1
    kl := raven_tb.2.2.2
    let raven_mr := verify_reading__loop6_measure reading surface n dp j mask max_kl kl
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_reading__loop6_m reading surface n dp j mask max_kl kl < raven_mc then
      verify_reading__loop6 reading surface n dp j mask max_kl kl
    else
      if (decide (kl ≤ max_kl)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, dp, kl)
termination_by verify_reading__loop6_m reading surface n dp j mask max_kl kl
decreasing_by all_goals exact h

def verify_reading__loop1_body (reading : (Array UInt32)) (surface : (Array UInt32)) (dict_readings : (Array UInt32)) (dict_entries : (Array Dict_Entry)) (m : UInt32) (n : UInt32) (n_entries : UInt32) (dp : (Vector Mask 129)) (j : UInt32) : Except RavenFault (Nat × (Option Bool) × (Vector Mask 129) × UInt32) := do
  let mut dp := dp
  let mut j := j
  let mut mask : Mask ← (raven_vget dp (j.toNat : Int))
  if (decide (mask.lo = (0 : UInt64))) then
    let t10 ← (raven_add_u32 j (1 : UInt32))
    j := t10
    return (0, none, dp, j)
  let mut sj : UInt32 ← (raven_aget surface (j.toNat : Int))
  let mut i1 : UInt32 := (0 : UInt32)
  let t29 ← verify_reading__loop2 reading m dp j mask sj i1
  dp := t29.2.1
  i1 := t29.2.2
  let mut ei : UInt32 := (0 : UInt32)
  let t41 ← verify_reading__loop3 reading dict_readings dict_entries n n_entries dp j mask ei
  dp := t41.2.1
  ei := t41.2.2
  if ((decide (sj = (37 : UInt32))) || (decide (sj = (65285 : UInt32)))) then
    let mut mp : Mask ← (_root_.Verify.advance_lit mask reading (173192992561 : UInt64) (5 : UInt32) false)
    let t43 ← (do let x42 ← (raven_add_u32 j (1 : UInt32)); pure (x42.toNat : Int))
    let t44 ← raven_vget dp t43
    let t49 ← (do let x48 ← (do let x47 ← (do let x46 ← (do let x45 ← (raven_add_u32 j (1 : UInt32)); pure (x45.toNat : Int)); (raven_vget dp x46)); pure x47.lo); pure (x48 ||| mp.lo))
    dp := (← raven_vset dp t43 { (← raven_vget dp t43) with lo := t49 })
    let t51 ← (do let x50 ← (raven_add_u32 j (1 : UInt32)); pure (x50.toNat : Int))
    let t52 ← raven_vget dp t51
    let t57 ← (do let x56 ← (do let x55 ← (do let x54 ← (do let x53 ← (raven_add_u32 j (1 : UInt32)); pure (x53.toNat : Int)); (raven_vget dp x54)); pure x55.hi); pure (x56 || mp.hi))
    dp := (← raven_vset dp t51 { (← raven_vget dp t51) with hi := t57 })
  else
    if ((decide (sj = (8451 : UInt32))) || (decide (sj = (176 : UInt32)))) then
      let mut md_19 : Mask ← (_root_.Verify.advance_lit mask reading (41 : UInt64) (1 : UInt32) false)
      let t59 ← (do let x58 ← (raven_add_u32 j (1 : UInt32)); pure (x58.toNat : Int))
      let t60 ← raven_vget dp t59
      let t65 ← (do let x64 ← (do let x63 ← (do let x62 ← (do let x61 ← (raven_add_u32 j (1 : UInt32)); pure (x61.toNat : Int)); (raven_vget dp x62)); pure x63.lo); pure (x64 ||| md_19.lo))
      dp := (← raven_vset dp t59 { (← raven_vget dp t59) with lo := t65 })
      let t67 ← (do let x66 ← (raven_add_u32 j (1 : UInt32)); pure (x66.toNat : Int))
      let t68 ← raven_vget dp t67
      let t73 ← (do let x72 ← (do let x71 ← (do let x70 ← (do let x69 ← (raven_add_u32 j (1 : UInt32)); pure (x69.toNat : Int)); (raven_vget dp x70)); pure x71.hi); pure (x72 || md_19.hi))
      dp := (← raven_vset dp t67 { (← raven_vget dp t67) with hi := t73 })
    else
      if (decide (sj = (12539 : UInt32))) then
        let mut mt : Mask ← (_root_.Verify.advance_lit mask reading (21286 : UInt64) (2 : UInt32) false)
        let mut mn : Mask ← (_root_.Verify.advance_lit mask reading (1292897066 : UInt64) (4 : UInt32) false)
        let t75 ← (do let x74 ← (raven_add_u32 j (1 : UInt32)); pure (x74.toNat : Int))
        let t76 ← raven_vget dp t75
        let t82 ← (do let x81 ← (do let x80 ← (do let x79 ← (do let x78 ← (do let x77 ← (raven_add_u32 j (1 : UInt32)); pure (x77.toNat : Int)); (raven_vget dp x78)); pure x79.lo); pure (x80 ||| mt.lo)); pure (x81 ||| mn.lo))
        dp := (← raven_vset dp t75 { (← raven_vget dp t75) with lo := t82 })
        let t84 ← (do let x83 ← (raven_add_u32 j (1 : UInt32)); pure (x83.toNat : Int))
        let t85 ← raven_vget dp t84
        let t91 ← (do let x90 ← (do let x89 ← (do let x88 ← (do let x87 ← (do let x86 ← (raven_add_u32 j (1 : UInt32)); pure (x86.toNat : Int)); (raven_vget dp x87)); pure x88.hi); pure (x89 || mt.hi)); pure (x90 || mn.hi))
        dp := (← raven_vset dp t84 { (← raven_vget dp t84) with hi := t91 })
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
        let t108 ← raven_vget dp t107
        let t111 ← (do let x110 ← (do let x109 ← (raven_vget dp (p1.end_pos.toNat : Int)); pure x109.lo); pure (x110 ||| m_int.lo))
        dp := (← raven_vset dp t107 { (← raven_vget dp t107) with lo := t111 })
        let t112 := (p1.end_pos.toNat : Int)
        let t113 ← raven_vget dp t112
        let t116 ← (do let x115 ← (do let x114 ← (raven_vget dp (p1.end_pos.toNat : Int)); pure x114.hi); pure (x115 || m_int.hi))
        dp := (← raven_vset dp t112 { (← raven_vget dp t112) with hi := t116 })
        if (p1.has_val && (decide (p1.end_pos < n))) then
          let mut mc : Mask ← (do let x117 ← (raven_aget surface (p1.end_pos.toNat : Int)); (_root_.Verify.match_special_counter non_prot p1.val x117 reading))
          let t119 ← (do let x118 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x118.toNat : Int))
          let t120 ← raven_vget dp t119
          let t125 ← (do let x124 ← (do let x123 ← (do let x122 ← (do let x121 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x121.toNat : Int)); (raven_vget dp x122)); pure x123.lo); pure (x124 ||| mc.lo))
          dp := (← raven_vset dp t119 { (← raven_vget dp t119) with lo := t125 })
          let t127 ← (do let x126 ← (raven_add_u32 p1.end_pos (1 : UInt32)); pure (x126.toNat : Int))
          let t128 ← raven_vget dp t127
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
              let t147 ← raven_vget dp t146
              let t150 ← (do let x149 ← (do let x148 ← (raven_vget dp (p2.end_pos.toNat : Int)); pure x148.lo); pure (x149 ||| m_frac.lo))
              dp := (← raven_vset dp t146 { (← raven_vget dp t146) with lo := t150 })
              let t151 := (p2.end_pos.toNat : Int)
              let t152 ← raven_vget dp t151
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
                let t168 ← raven_vget dp t167
                let t171 ← (do let x170 ← (do let x169 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x169.lo); pure (x170 ||| m_num.lo))
                dp := (← raven_vset dp t167 { (← raven_vget dp t167) with lo := t171 })
                let t172 := (p2_36.end_pos.toNat : Int)
                let t173 ← raven_vget dp t172
                let t176 ← (do let x175 ← (do let x174 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x174.hi); pure (x175 || m_num.hi))
                dp := (← raven_vset dp t172 { (← raven_vget dp t172) with hi := t176 })
              if (decide (m_int.lo ≠ (0 : UInt64))) then
                let mut m_sl : Mask ← (_root_.Verify.advance_lit m_int reading (296740931865 : UInt64) (5 : UInt32) false)
                let mut m_rhs : Mask ← (do let x177 ← (raven_add_u32 p1.end_pos (1 : UInt32)); (_root_.Verify.match_japanese_integer m_sl p2_36.val p2_36.has_val surface x177 p2_36.n_digits false reading))
                let t178 := (p2_36.end_pos.toNat : Int)
                let t179 ← raven_vget dp t178
                let t182 ← (do let x181 ← (do let x180 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x180.lo); pure (x181 ||| m_rhs.lo))
                dp := (← raven_vset dp t178 { (← raven_vget dp t178) with lo := t182 })
                let t183 := (p2_36.end_pos.toNat : Int)
                let t184 ← raven_vget dp t183
                let t187 ← (do let x186 ← (do let x185 ← (raven_vget dp (p2_36.end_pos.toNat : Int)); pure x185.hi); pure (x186 || m_rhs.hi))
                dp := (← raven_vset dp t183 { (← raven_vget dp t183) with hi := t187 })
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

def verify_reading__loop1 (reading : (Array UInt32)) (surface : (Array UInt32)) (dict_readings : (Array UInt32)) (dict_entries : (Array Dict_Entry)) (m : UInt32) (n : UInt32) (n_entries : UInt32) (dp : (Vector Mask 129)) (j : UInt32) : Except RavenFault ((Option Bool) × (Vector Mask 129) × UInt32) :=
  let raven_mc : Nat := verify_reading__loop1_m reading surface dict_readings dict_entries m n n_entries dp j
  do
    let mut dp := dp
    let mut j := j
    if !(decide (j < n)) then
      return (none, dp, j)
    let raven_mcur ← verify_reading__loop1_measure reading surface dict_readings dict_entries m n n_entries dp j
    if raven_mcur < 0 then
      throw RavenFault.Measure_Negative
    let raven_tb ← verify_reading__loop1_body reading surface dict_readings dict_entries m n n_entries dp j
    dp := raven_tb.2.2.1
    j := raven_tb.2.2.2
    let raven_mr := verify_reading__loop1_measure reading surface dict_readings dict_entries m n n_entries dp j
    let raven_okdec := match raven_mr with | .ok mn => decide (mn < raven_mcur) | .error _ => true
    if !raven_okdec then
      throw RavenFault.Measure_Not_Decreasing
    if h : verify_reading__loop1_m reading surface dict_readings dict_entries m n n_entries dp j < raven_mc then
      verify_reading__loop1 reading surface dict_readings dict_entries m n n_entries dp j
    else
      if (decide (j < n)) then
        match raven_mr with
        | .error e => throw e
        | .ok _ => throw RavenFault.Measure_Negative
      else
        return (none, dp, j)
termination_by verify_reading__loop1_m reading surface dict_readings dict_entries m n n_entries dp j
decreasing_by all_goals exact h

-- verify.odin:585:1
-- overflow mode: checked (arithmetic that leaves the type range faults with Overflow)
-- fault site verify.odin:591:7: Len_In_Range (u32)
-- fault site verify.odin:592:7: Len_In_Range (u32)
-- fault site verify.odin:601:18: No_Overflow (u32)
-- fault site verify.odin:602:34: Index_In_Bounds (u32)
-- fault site verify.odin:605:3: No_Overflow (u32)
-- fault site verify.odin:608:15: Len_In_Range (u32)
-- fault site verify.odin:614:18: No_Overflow (u32)
-- fault site verify.odin:615:11: Index_In_Bounds (Mask)
-- fault site verify.odin:617:4: No_Overflow (u32)
-- fault site verify.odin:620:9: Index_In_Bounds (u32)
-- fault site verify.odin:625:19: No_Overflow (u32)
-- fault site verify.odin:626:19: Shift_In_Range (u64)
-- fault site verify.odin:627:30: Index_In_Bounds (u32)
-- fault site verify.odin:628:13: No_Overflow (u32)
-- fault site verify.odin:630:10: No_Overflow (u32)
-- fault site verify.odin:630:22: Index_In_Bounds (Mask)
-- fault site verify.odin:630:25: No_Overflow (u32)
-- fault site verify.odin:630:38: Shift_In_Range (u64)
-- fault site verify.odin:632:10: No_Overflow (u32)
-- fault site verify.odin:636:4: No_Overflow (u32)
-- fault site verify.odin:642:19: No_Overflow (u32)
-- fault site verify.odin:643:11: Index_In_Bounds (Dict_Entry)
-- fault site verify.odin:647:17: Index_In_Bounds (Mask)
-- fault site verify.odin:648:17: Index_In_Bounds (Mask)
-- fault site verify.odin:650:4: No_Overflow (u32)
-- fault site verify.odin:656:7: No_Overflow (u32)
-- fault site verify.odin:656:19: Index_In_Bounds (Mask)
-- fault site verify.odin:656:22: No_Overflow (u32)
-- fault site verify.odin:657:7: No_Overflow (u32)
-- fault site verify.odin:657:19: Index_In_Bounds (Mask)
-- fault site verify.odin:657:22: No_Overflow (u32)
-- fault site verify.odin:660:7: No_Overflow (u32)
-- fault site verify.odin:660:19: Index_In_Bounds (Mask)
-- fault site verify.odin:660:22: No_Overflow (u32)
-- fault site verify.odin:661:7: No_Overflow (u32)
-- fault site verify.odin:661:19: Index_In_Bounds (Mask)
-- fault site verify.odin:661:22: No_Overflow (u32)
-- fault site verify.odin:665:7: No_Overflow (u32)
-- fault site verify.odin:665:19: Index_In_Bounds (Mask)
-- fault site verify.odin:665:22: No_Overflow (u32)
-- fault site verify.odin:666:7: No_Overflow (u32)
-- fault site verify.odin:666:19: Index_In_Bounds (Mask)
-- fault site verify.odin:666:22: No_Overflow (u32)
-- fault site verify.odin:672:27: Index_In_Bounds (u32)
-- fault site verify.odin:672:35: No_Overflow (u32)
-- fault site verify.odin:679:20: No_Overflow (u32)
-- fault site verify.odin:680:20: Shift_In_Range (u64)
-- fault site verify.odin:681:12: Index_In_Bounds (u32)
-- fault site verify.odin:683:36: Shift_In_Range (u64)
-- fault site verify.odin:686:5: No_Overflow (u32)
-- fault site verify.odin:692:26: Index_In_Bounds (Mask)
-- fault site verify.odin:693:26: Index_In_Bounds (Mask)
-- fault site verify.odin:697:53: Index_In_Bounds (u32)
-- fault site verify.odin:698:10: No_Overflow (u32)
-- fault site verify.odin:698:31: Index_In_Bounds (Mask)
-- fault site verify.odin:698:34: No_Overflow (u32)
-- fault site verify.odin:699:10: No_Overflow (u32)
-- fault site verify.odin:699:31: Index_In_Bounds (Mask)
-- fault site verify.odin:699:34: No_Overflow (u32)
-- fault site verify.odin:703:40: No_Overflow (u32)
-- fault site verify.odin:704:14: Index_In_Bounds (u32)
-- fault site verify.odin:705:73: Index_In_Bounds (u32)
-- fault site verify.odin:705:81: No_Overflow (u32)
-- fault site verify.odin:706:40: No_Overflow (u32)
-- fault site verify.odin:707:52: No_Overflow (u32)
-- fault site verify.odin:711:68: No_Overflow (u32)
-- fault site verify.odin:712:29: Index_In_Bounds (Mask)
-- fault site verify.odin:713:29: Index_In_Bounds (Mask)
-- fault site verify.odin:720:9: No_Overflow (u32)
-- fault site verify.odin:721:14: Index_In_Bounds (u32)
-- fault site verify.odin:722:56: Index_In_Bounds (u32)
-- fault site verify.odin:722:64: No_Overflow (u32)
-- fault site verify.odin:723:40: No_Overflow (u32)
-- fault site verify.odin:724:33: No_Overflow (u32)
-- fault site verify.odin:729:30: Index_In_Bounds (Mask)
-- fault site verify.odin:730:30: Index_In_Bounds (Mask)
-- fault site verify.odin:734:77: No_Overflow (u32)
-- fault site verify.odin:735:30: Index_In_Bounds (Mask)
-- fault site verify.odin:736:30: Index_In_Bounds (Mask)
-- fault site verify.odin:748:21: No_Overflow (u32)
-- fault site verify.odin:749:20: No_Overflow (u32)
-- fault site verify.odin:750:11: Index_In_Bounds (u32)
-- fault site verify.odin:754:5: No_Overflow (u32)
-- fault site verify.odin:756:14: No_Overflow (u32)
-- fault site verify.odin:759:20: No_Overflow (u32)
-- fault site verify.odin:759:20: No_Overflow (u32)
-- fault site verify.odin:764:10: No_Overflow (u32)
-- fault site verify.odin:764:23: Index_In_Bounds (Mask)
-- fault site verify.odin:764:26: No_Overflow (u32)
-- fault site verify.odin:765:10: No_Overflow (u32)
-- fault site verify.odin:765:23: Index_In_Bounds (Mask)
-- fault site verify.odin:765:26: No_Overflow (u32)
-- fault site verify.odin:767:23: No_Overflow (u32)
-- fault site verify.odin:768:49: Index_In_Bounds (u32)
-- fault site verify.odin:768:57: No_Overflow (u32)
-- fault site verify.odin:769:10: No_Overflow (u32)
-- fault site verify.odin:769:10: No_Overflow (u32)
-- fault site verify.odin:769:27: Index_In_Bounds (Mask)
-- fault site verify.odin:769:30: No_Overflow (u32)
-- fault site verify.odin:769:30: No_Overflow (u32)
-- fault site verify.odin:770:10: No_Overflow (u32)
-- fault site verify.odin:770:10: No_Overflow (u32)
-- fault site verify.odin:770:27: Index_In_Bounds (Mask)
-- fault site verify.odin:770:30: No_Overflow (u32)
-- fault site verify.odin:770:30: No_Overflow (u32)
-- fault site verify.odin:773:5: No_Overflow (u32)
-- fault site verify.odin:777:3: No_Overflow (u32)
-- fault site verify.odin:781:11: Index_In_Bounds (Mask)
-- fault site verify.odin:781:23: Shift_In_Range (u64)
-- fault site verify.odin:783:9: Index_In_Bounds (Mask)
-- fault site verify.odin:610:2: Index_In_Bounds (u32)
-- fault site verify.odin:630:7: Index_In_Bounds (u32)
-- fault site verify.odin:632:7: Index_In_Bounds (u32)
-- fault site verify.odin:647:5: Index_In_Bounds (u32)
-- fault site verify.odin:648:5: Index_In_Bounds (u32)
-- fault site verify.odin:656:4: Index_In_Bounds (u32)
-- fault site verify.odin:657:4: Index_In_Bounds (u32)
-- fault site verify.odin:660:4: Index_In_Bounds (u32)
-- fault site verify.odin:661:4: Index_In_Bounds (u32)
-- fault site verify.odin:665:4: Index_In_Bounds (u32)
-- fault site verify.odin:666:4: Index_In_Bounds (u32)
-- fault site verify.odin:692:6: Index_In_Bounds (u32)
-- fault site verify.odin:693:6: Index_In_Bounds (u32)
-- fault site verify.odin:698:7: Index_In_Bounds (u32)
-- fault site verify.odin:699:7: Index_In_Bounds (u32)
-- fault site verify.odin:712:9: Index_In_Bounds (u32)
-- fault site verify.odin:713:9: Index_In_Bounds (u32)
-- fault site verify.odin:729:10: Index_In_Bounds (u32)
-- fault site verify.odin:730:10: Index_In_Bounds (u32)
-- fault site verify.odin:735:10: Index_In_Bounds (u32)
-- fault site verify.odin:736:10: Index_In_Bounds (u32)
-- fault site verify.odin:764:7: Index_In_Bounds (u32)
-- fault site verify.odin:765:7: Index_In_Bounds (u32)
-- fault site verify.odin:769:7: Index_In_Bounds (u32)
-- fault site verify.odin:770:7: Index_In_Bounds (u32)
def verify_reading (reading : (Array UInt32)) (surface : (Array UInt32)) (dict_readings : (Array UInt32)) (dict_entries : (Array Dict_Entry)) : Except RavenFault Bool := do
  let mut m : UInt32 ← (raven_len_u32 reading.size)
  let mut n : UInt32 ← (raven_len_u32 surface.size)
  if ((((decide (m = (0 : UInt32))) || (decide (m > (64 : UInt32)))) || (decide (n = (0 : UInt32)))) || (decide (n > (128 : UInt32)))) then
    return false
  let t2 ← (do let x1 ← (_root_.Verify.verify_protected_spans reading surface); pure (!x1))
  if t2 then
    return false
  let mut jc : UInt32 := (0 : UInt32)
  let t7 ← verify_reading__loop0 surface n jc
  jc := t7.2
  if let some raven_r := t7.1 then
    return raven_r
  let mut n_entries : UInt32 ← (raven_len_u32 dict_entries.size)
  let mut dp : (Vector Mask 129) := (#v[({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask), ({ lo := (0 : UInt64), hi := false } : Mask)] : (Vector Mask 129))
  let t8 := ((0 : UInt32).toNat : Int)
  let t9 ← raven_vget dp t8
  dp := (← raven_vset dp t8 ({ lo := (1 : UInt64), hi := false } : Mask))
  let mut j : UInt32 := (0 : UInt32)
  let t254 ← verify_reading__loop1 reading surface dict_readings dict_entries m n n_entries dp j
  dp := t254.2.1
  j := t254.2.2
  if (decide (m < (64 : UInt32))) then
    let t259 ← (do let x258 ← (do let x256 ← (do let x255 ← (raven_vget dp (n.toNat : Int)); pure x255.lo); let x257 ← (raven_shl_u64 (1 : UInt64) (m.toNat : Int)); pure (x256 &&& x257)); pure (decide (x258 ≠ (0 : UInt64))))
    return t259
  let t261 ← (do let x260 ← (raven_vget dp (n.toNat : Int)); pure x260.hi)
  return t261
-- proof obligation: a call of verify_reading does not fault
def verify_reading_no_fault (reading : (Array UInt32)) (surface : (Array UInt32)) (dict_readings : (Array UInt32)) (dict_entries : (Array Dict_Entry)) : Prop := (_root_.Verify.verify_reading reading surface dict_readings dict_entries).toBool = true

end Verify

package engine

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import "konbu:core/compose"
import "konbu:core/kana"

// ---- Half-width first normalization & evaluation width comparison ----------------------

// True iff `r` is a full-width form of a printable ASCII character (U+FF01..U+FF5E, ￥ U+FFE5).
// Real Japanese marks (、 。 「 」 『 』 ・ ー 〜 and small kana) are NOT full-width ASCII forms.
is_fullwidth_ascii_rune :: proc "contextless" (r: rune) -> bool {
	return (r >= 0xFF01 && r <= 0xFF5E) || r == 0xFFE5
}

// Convert a full-width ASCII form (U+FF01..U+FF5E, ￥ U+FFE5) to its half-width ASCII rune.
fullwidth_to_halfwidth_ascii_rune :: proc "contextless" (r: rune) -> rune {
	if r >= 0xFF01 && r <= 0xFF5E {
		return r - 0xFEE0
	}
	if r == 0xFFE5 {
		return '\\'
	}
	return r
}

// True iff `s` contains any full-width ASCII form (U+FF01..U+FF5E or ￥ U+FFE5).
contains_fullwidth_ascii :: proc(s: string) -> bool {
	for r in s {
		if is_fullwidth_ascii_rune(r) {
			return true
		}
	}
	return false
}

// True iff `surface` contains a full-width ASCII form that was NOT explicitly produced by
// the user's punctuation setting (`，` U+FF0C or `．` U+FF0E already present in `reading`).
contains_disallowed_fullwidth_ascii :: proc(reading: string, surface: string) -> bool {
	for r in surface {
		if !is_fullwidth_ascii_rune(r) {
			continue
		}
		if (r == 0xFF0C || r == 0xFF0E) && strings.contains_rune(reading, r) {
			continue
		}
		return true
	}
	return false
}

// Normalize every disallowed full-width ASCII rune in `s` into `buf` without heap allocations.
// Preserves `，` (U+FF0C) and `．` (U+FF0E) only when `preserve_punct_reading` already contains them.
normalize_ascii_width_into :: proc(
	s: string,
	buf: []u8,
	preserve_punct_reading := "",
) -> (out: string, changed: bool, ok: bool) {
	pos := 0
	for r in s {
		nr := r
		if is_fullwidth_ascii_rune(r) {
			keep := (r == 0xFF0C || r == 0xFF0E) && len(preserve_punct_reading) > 0 &&
				strings.contains_rune(preserve_punct_reading, r)
			if !keep {
				nr = fullwidth_to_halfwidth_ascii_rune(r)
				changed = true
			}
		}
		enc, w := utf8.encode_rune(nr)
		if w <= 0 || pos + w > len(buf) {
			return "", false, false
		}
		copy(buf[pos:pos + w], enc[:w])
		pos += w
	}
	return string(buf[:pos]), changed, true
}

// Allocate a half-width-normalized copy of `s` (U+FF01..U+FF5E -> 0x21..0x7E, ￥ -> \).
normalize_ascii_width :: proc(s: string, allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	if len(s) == 0 {
		return "", .None
	}
	total := 0
	for r in s {
		nr := fullwidth_to_halfwidth_ascii_rune(r)
		w := utf8.rune_size(nr)
		if w <= 0 { w = 3 }
		if w > max(int) - total {
			return "", .Out_Of_Memory
		}
		total += w
	}
	buf, err := make([]u8, total, allocator)
	if err != .None {
		return "", err
	}
	pos := 0
	for r in s {
		nr := fullwidth_to_halfwidth_ascii_rune(r)
		enc, w := utf8.encode_rune(nr)
		copy(buf[pos:pos + w], enc[:w])
		pos += w
	}
	return string(buf), .None
}

// Single normalising comparison function for evaluation files: treats full-width ASCII
// forms (U+FF01..U+FF5E, ￥ U+FFE5) and their half-width ASCII forms as equal, while
// keeping real Japanese marks (、 。 「 」 『 』 ・ ー 〜), kana, and kanji strictly distinct.
eval_surfaces_width_equal :: proc(a, b: string) -> bool {
	ia, ib := 0, 0
	for ia < len(a) && ib < len(b) {
		ra, wa := utf8.decode_rune_in_string(a[ia:])
		rb, wb := utf8.decode_rune_in_string(b[ib:])
		if wa <= 0 || wb <= 0 {
			return false
		}
		if fullwidth_to_halfwidth_ascii_rune(ra) != fullwidth_to_halfwidth_ascii_rune(rb) {
			return false
		}
		ia += wa
		ib += wb
	}
	return ia == len(a) && ib == len(b)
}

// Reorder `cands` in place so no full-width ASCII candidate ever stands before its
// half-width form, except when `pinned_surface` matches a user-chosen full-width form.
enforce_halfwidth_before_fullwidth :: proc(cands: []Seg_Candidate, pinned_surface := "", preserve_punct_reading := "") {
	n := len(cands)
	if n < 2 {
		return
	}
	norm_buf: [512]u8
	i := 0
	for i < n {
		surf := cands[i].surface
		if len(surf) == 0 || (len(pinned_surface) > 0 && surf == pinned_surface) {
			i += 1
			continue
		}
		if !contains_disallowed_fullwidth_ascii(preserve_punct_reading, surf) {
			i += 1
			continue
		}
		hw, changed, ok := normalize_ascii_width_into(surf, norm_buf[:], preserve_punct_reading)
		if !ok || !changed {
			i += 1
			continue
		}
		// Find matching half-width candidate later in the slice with the same replacement scope.
		hw_idx := -1
		for j := i + 1; j < n; j += 1 {
			if cands[j].whole_comp == cands[i].whole_comp && cands[j].surface == hw {
				hw_idx = j
				break
			}
		}
		if hw_idx > i {
			item := cands[hw_idx]
			for k := hw_idx; k > i; k -= 1 {
				cands[k] = cands[k - 1]
			}
			cands[i] = item
			// Advance past the placed half-width item and re-check the shifted full-width item.
			i += 1
			continue
		}
		i += 1
	}
}

// Ensure every disallowed full-width ASCII candidate in `cands` has its half-width form
// preceding it: promotes an existing half-width form if present later, or inserts a newly
// cloned half-width candidate immediately before the full-width one (without duplicates).
ensure_halfwidth_before_fullwidth_dynamic :: proc(
	cands: ^[dynamic]Seg_Candidate,
	preserve_punct_reading: string,
	allocator: runtime.Allocator,
) -> Error {
	if cands == nil || len(cands^) == 0 {
		return .None
	}
	norm_buf: [512]u8
	i := 0
	for i < len(cands^) {
		surf := cands^[i].surface
		if len(surf) == 0 || !contains_disallowed_fullwidth_ascii(preserve_punct_reading, surf) {
			i += 1
			continue
		}
		hw, changed, ok := normalize_ascii_width_into(surf, norm_buf[:], preserve_punct_reading)
		if !ok || !changed {
			i += 1
			continue
		}
		existing := -1
		for j in 0 ..< len(cands^) {
			if cands^[j].whole_comp == cands^[i].whole_comp && cands^[j].surface == hw {
				existing = j
				break
			}
		}
		if existing >= 0 && existing < i {
			i += 1
			continue
		}
		if existing > i {
			item := cands^[existing]
			for k := existing; k > i; k -= 1 {
				cands^[k] = cands^[k - 1]
			}
			cands^[i] = item
			i += 2
			continue
		}
		hw_clone, cerr := strings.clone(hw, allocator)
		if cerr != .None {
			return .Out_Of_Memory
		}
		fw_item := cands^[i]
		hw_kind := Seg_Candidate_Kind.Halfwidth_Ascii if fw_item.kind == .Fullwidth_Ascii else fw_item.kind
		hw_item := Seg_Candidate{
			surface         = hw_clone,
			kind            = hw_kind,
			first_lid       = fw_item.first_lid,
			last_rid        = fw_item.last_rid,
			has_proper_noun = fw_item.has_proper_noun,
			whole_comp      = fw_item.whole_comp,
		}
		if _, ierr := inject_at(cands, i, hw_item); ierr != .None {
			delete(hw_clone, allocator)
			return .Out_Of_Memory
		}
		i += 2
	}
	return .None
}

// ---- Single bidirectional symbol & bracket equivalence table ---------------------------

Symbol_Equiv_Entry :: struct {
	ascii: u8,
	forms: []string,
}

@(private = "file")
SYM_FORMS_BANG     := [?]string{"！"}
@(private = "file")
SYM_FORMS_DQUOTE   := [?]string{"「", "」", "『", "』", "＂", "“", "”", "〝", "〟"}
@(private = "file")
SYM_FORMS_HASH     := [?]string{"＃"}
@(private = "file")
SYM_FORMS_DOLLAR   := [?]string{"＄"}
@(private = "file")
SYM_FORMS_PERCENT  := [?]string{"％"}
@(private = "file")
SYM_FORMS_AMP      := [?]string{"＆"}
@(private = "file")
SYM_FORMS_SQUOTE   := [?]string{"「", "」", "＇", "‘", "’"}
@(private = "file")
SYM_FORMS_LPAREN   := [?]string{"（"}
@(private = "file")
SYM_FORMS_RPAREN   := [?]string{"）"}
@(private = "file")
SYM_FORMS_STAR     := [?]string{"＊", "×", "※"}
@(private = "file")
SYM_FORMS_PLUS     := [?]string{"＋"}
@(private = "file")
SYM_FORMS_COMMA    := [?]string{"、", "，"}
@(private = "file")
SYM_FORMS_MINUS    := [?]string{"ー", "－", "〜"}
@(private = "file")
SYM_FORMS_DOT      := [?]string{"。", "．", "…"}
@(private = "file")
SYM_FORMS_SLASH    := [?]string{"・", "／"}
@(private = "file")
SYM_FORMS_COLON    := [?]string{"："}
@(private = "file")
SYM_FORMS_SEMI     := [?]string{"；"}
@(private = "file")
SYM_FORMS_LT       := [?]string{"＜", "〈", "《"}
@(private = "file")
SYM_FORMS_EQ       := [?]string{"＝"}
@(private = "file")
SYM_FORMS_GT       := [?]string{"＞", "〉", "》"}
@(private = "file")
SYM_FORMS_QUEST    := [?]string{"？"}
@(private = "file")
SYM_FORMS_AT       := [?]string{"＠"}
@(private = "file")
SYM_FORMS_LBRACK   := [?]string{"［", "「", "『", "【", "〔"}
@(private = "file")
SYM_FORMS_BSLASH   := [?]string{"￥", "＼"}
@(private = "file")
SYM_FORMS_RBRACK   := [?]string{"］", "」", "』", "】", "〕"}
@(private = "file")
SYM_FORMS_CARET    := [?]string{"＾"}
@(private = "file")
SYM_FORMS_UNDER    := [?]string{"＿"}
@(private = "file")
SYM_FORMS_GRAVE    := [?]string{"｀"}
@(private = "file")
SYM_FORMS_LBRACE   := [?]string{"｛"}
@(private = "file")
SYM_FORMS_PIPE     := [?]string{"｜"}
@(private = "file")
SYM_FORMS_RBRACE   := [?]string{"｝"}
@(private = "file")
SYM_FORMS_TILDE    := [?]string{"〜", "～"}

// Complete 32-symbol table used in both directions (ASCII -> Japanese/full-width and
// Japanese/full-width -> ASCII counterparts).
SYMBOL_EQUIV_TABLE := [32]Symbol_Equiv_Entry{
	{'!',  SYM_FORMS_BANG[:]},
	{'"',  SYM_FORMS_DQUOTE[:]},
	{'#',  SYM_FORMS_HASH[:]},
	{'$',  SYM_FORMS_DOLLAR[:]},
	{'%',  SYM_FORMS_PERCENT[:]},
	{'&',  SYM_FORMS_AMP[:]},
	{'\'', SYM_FORMS_SQUOTE[:]},
	{'(',  SYM_FORMS_LPAREN[:]},
	{')',  SYM_FORMS_RPAREN[:]},
	{'*',  SYM_FORMS_STAR[:]},
	{'+',  SYM_FORMS_PLUS[:]},
	{',',  SYM_FORMS_COMMA[:]},
	{'-',  SYM_FORMS_MINUS[:]},
	{'.',  SYM_FORMS_DOT[:]},
	{'/',  SYM_FORMS_SLASH[:]},
	{':',  SYM_FORMS_COLON[:]},
	{';',  SYM_FORMS_SEMI[:]},
	{'<',  SYM_FORMS_LT[:]},
	{'=',  SYM_FORMS_EQ[:]},
	{'>',  SYM_FORMS_GT[:]},
	{'?',  SYM_FORMS_QUEST[:]},
	{'@',  SYM_FORMS_AT[:]},
	{'[',  SYM_FORMS_LBRACK[:]},
	{'\\', SYM_FORMS_BSLASH[:]},
	{']',  SYM_FORMS_RBRACK[:]},
	{'^',  SYM_FORMS_CARET[:]},
	{'_',  SYM_FORMS_UNDER[:]},
	{'`',  SYM_FORMS_GRAVE[:]},
	{'{',  SYM_FORMS_LBRACE[:]},
	{'|',  SYM_FORMS_PIPE[:]},
	{'}',  SYM_FORMS_RBRACE[:]},
	{'~',  SYM_FORMS_TILDE[:]},
}

@(private = "file")
FULLWIDTH_DIGITS := [10]string{"０", "１", "２", "３", "４", "５", "６", "７", "８", "９"}

@(private = "file")
ASCII_BYTE_STRS := [95]string{
	" ", "!", "\"", "#", "$", "%", "&", "'", "(", ")", "*", "+", ",", "-", ".", "/",
	"0", "1", "2", "3", "4", "5", "6", "7", "8", "9", ":", ";", "<", "=", ">", "?",
	"@", "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M", "N", "O",
	"P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z", "[", "\\", "]", "^", "_",
	"`", "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o",
	"p", "q", "r", "s", "t", "u", "v", "w", "x", "y", "z", "{", "|", "}", "~",
}

ascii_byte_string :: proc "contextless" (c: u8) -> string {
	if c < 0x20 || c > 0x7E {
		return ""
	}
	return ASCII_BYTE_STRS[c - 0x20]
}

is_ascii_symbol_or_digit :: proc "contextless" (c: u8) -> bool {
	if c < 0x21 || c > 0x7E {
		return false
	}
	if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') {
		return false
	}
	return true
}

is_printable_ascii :: proc "contextless" (c: u8) -> bool {
	return c >= 0x21 && c <= 0x7E
}

symbol_equiv_forms :: proc(c: u8) -> []string {
	for ent in SYMBOL_EQUIV_TABLE {
		if ent.ascii == c {
			return ent.forms
		}
	}
	return nil
}

// Compute unclosed `「` depth on the current line (after the last `\n` or `\r`).
kagi_depth_on_line :: proc(text: string) -> u8 {
	start := 0
	for i := len(text) - 1; i >= 0; i -= 1 {
		if text[i] == '\n' || text[i] == '\r' {
			start = i + 1
			break
		}
	}
	return kagi_depth_advance(0, text[start:])
}

kagi_depth_advance :: proc(initial: u8, text: string) -> u8 {
	d := initial
	for r in text {
		if r == '「' {
			if d < 255 { d += 1 }
		} else if r == '」' {
			if d > 0 { d -= 1 }
		}
	}
	return d
}

// True iff an opening `「` before the focused segment on the same line is not yet closed.
session_kagi_open_at_focus :: proc(s: ^Session) -> bool {
	if s == nil {
		return false
	}
	d := s.left_kagi_depth
	limit := min(max(s.focused_seg, 0), len(s.display_segs))
	for i in 0 ..< limit {
		d = kagi_depth_advance(d, s.display_segs[i].surface)
	}
	return d > 0
}

// Update the session's cached left-context unclosed `「` depth (zero text stored).
session_set_left_kagi_depth :: proc(s: ^Session, depth: u8) {
	if s != nil {
		s.left_kagi_depth = depth
	}
}

@(private = "file")
append_sym_str_unique :: proc(dst: []string, count: ^int, item: string) {
	if len(item) == 0 || count^ >= len(dst) {
		return
	}
	for i in 0 ..< count^ {
		if dst[i] == item {
			return
		}
	}
	dst[count^] = item
	count^ += 1
}

@(private = "file")
append_ascii_forward_forms :: proc(dst: []string, count: ^int, c: u8, kagi_open: bool) {
	if c >= '0' && c <= '9' {
		append_sym_str_unique(dst, count, FULLWIDTH_DIGITS[c - '0'])
		return
	}
	forms := symbol_equiv_forms(c)
	if len(forms) == 0 {
		return
	}
	if (c == '"' || c == '\'') && kagi_open && len(forms) >= 2 && forms[0] == "「" && forms[1] == "」" {
		append_sym_str_unique(dst, count, "」")
		append_sym_str_unique(dst, count, "「")
		for f in forms[2:] {
			append_sym_str_unique(dst, count, f)
		}
		return
	}
	for f in forms {
		append_sym_str_unique(dst, count, f)
	}
}

// Collect single-symbol/digit counterparts in both directions from `SYMBOL_EQUIV_TABLE`.
// `displayed` is the currently shown surface (stays at index 0); `typed_ascii` (if symbol/digit)
// is placed immediately after `displayed` (second place, or first when `displayed == typed_ascii`),
// followed by its full-width & related forms and any reverse-direction counterparts of `displayed`.
collect_single_symbol_counterparts :: proc(
	displayed: string,
	typed_ascii: u8,
	kagi_open: bool,
	dst: []string,
) -> int {
	n := 0
	// 1. Forward from the typed key (symbol or digit).
	if is_ascii_symbol_or_digit(typed_ascii) {
		ts := ascii_byte_string(typed_ascii)
		if ts != displayed {
			append_sym_str_unique(dst, &n, ts)
		}
		append_ascii_forward_forms(dst, &n, typed_ascii, kagi_open)
	} else if len(displayed) == 1 && is_ascii_symbol_or_digit(displayed[0]) {
		append_ascii_forward_forms(dst, &n, displayed[0], kagi_open)
	}

	// 2. Reverse direction from `displayed`: find every table entry containing `displayed`,
	//    emitting its half-width ASCII counterpart first, then its other forms.
	if len(displayed) > 0 {
		for ent in SYMBOL_EQUIV_TABLE {
			matched := false
			for f in ent.forms {
				if f == displayed {
					matched = true
					break
				}
			}
			if !matched {
				continue
			}
			as := ascii_byte_string(ent.ascii)
			if as != displayed {
				append_sym_str_unique(dst, &n, as)
			}
			append_ascii_forward_forms(dst, &n, ent.ascii, kagi_open)
		}
		// Full-width digit reverse lookup (`０`..`９` -> `0`..`9`).
		for d in 0 ..< 10 {
			if displayed == FULLWIDTH_DIGITS[d] {
				append_sym_str_unique(dst, &n, ascii_byte_string(u8('0' + d)))
			}
		}
	}

	// Remove any copy of `displayed` that may have been added by another table entry.
	out_n := 0
	for i in 0 ..< n {
		if dst[i] == displayed {
			continue
		}
		dst[out_n] = dst[i]
		out_n += 1
	}
	return out_n
}

// ---- Enclosing marks around Japanese (one pair table) ----------------------------------

Pair_Kind :: enum u8 {
	Paren,   // ( )
	Bracket, // [ ]
	Brace,   // { }
	Angle,   // < >
	DQuote,  // " "
	SQuote,  // ' '
	BQuote,  // ` `
}

Pair_Form :: struct {
	open:  string,
	close: string,
}

Pair_Spec :: struct {
	kind:        Pair_Kind,
	open_ascii:  u8,
	close_ascii: u8,
	forms:       []Pair_Form,
}

@(private = "file")
PAIR_FORMS_PAREN := [?]Pair_Form{
	{"(", ")"},
	{"（", "）"},
	{"「", "」"},
	{"『", "』"},
	{"【", "】"},
}

@(private = "file")
PAIR_FORMS_BRACKET := [?]Pair_Form{
	{"[", "]"},
	{"「", "」"},
	{"『", "』"},
	{"【", "】"},
	{"〔", "〕"},
	{"［", "］"},
}

@(private = "file")
PAIR_FORMS_BRACE := [?]Pair_Form{
	{"{", "}"},
	{"｛", "｝"},
}

@(private = "file")
PAIR_FORMS_ANGLE := [?]Pair_Form{
	{"<", ">"},
	{"〈", "〉"},
	{"《", "》"},
	{"＜", "＞"},
}

@(private = "file")
PAIR_FORMS_DQUOTE := [?]Pair_Form{
	{"\"", "\""},
	{"「", "」"},
	{"『", "』"},
	{"“", "”"},
}

@(private = "file")
PAIR_FORMS_SQUOTE := [?]Pair_Form{
	{"'", "'"},
	{"「", "」"},
	{"‘", "’"},
	{"＇", "＇"},
}

@(private = "file")
PAIR_FORMS_BQUOTE := [?]Pair_Form{
	{"`", "`"},
	{"｀", "｀"},
}

PAIR_TABLE := [7]Pair_Spec{
	{.Paren,   '(',  ')',  PAIR_FORMS_PAREN[:]},
	{.Bracket, '[',  ']',  PAIR_FORMS_BRACKET[:]},
	{.Brace,   '{',  '}',  PAIR_FORMS_BRACE[:]},
	{.Angle,   '<',  '>',  PAIR_FORMS_ANGLE[:]},
	{.DQuote,  '"',  '"',  PAIR_FORMS_DQUOTE[:]},
	{.SQuote,  '\'', '\'', PAIR_FORMS_SQUOTE[:]},
	{.BQuote,  '`',  '`',  PAIR_FORMS_BQUOTE[:]},
}

pair_forms_for_kind :: proc(kind: Pair_Kind) -> []Pair_Form {
	return PAIR_TABLE[int(kind)].forms
}

// Inverse of `core/kana.apply_voicing` for unvoicing a voiced kana when a voicing key
// (`゛` / `゜`) is reinterpreted as its ASCII bracket (`[` / `]`).
unvoice_hiragana :: proc(r: rune, mark: rune) -> (base: rune, ok: bool) {
	if mark == rune(kana.KANA_DAKUTEN) {
		if r == 0x3094 { // ゔ -> う
			return 0x3046, true
		}
		b := u32(r) - 1
		if kana.apply_voicing(b, kana.KANA_DAKUTEN) == u32(r) {
			return rune(b), true
		}
		return r, false
	}
	if mark == rune(kana.KANA_HANDAKUTEN) {
		if r >= 0x3071 {
			b := u32(r) - 2
			if kana.apply_voicing(b, kana.KANA_HANDAKUTEN) == u32(r) {
				return rune(b), true
			}
		}
		return r, false
	}
	return r, false
}

// True iff `r` is a small kana (`ぁぃぅぇぉゃゅょ`) that never begins a Japanese word alone.
is_word_initial_unlikely_small_kana :: proc "contextless" (r: rune) -> bool {
	return r == 'ぁ' || r == 'ぃ' || r == 'ぅ' || r == 'ぇ' || r == 'ぉ' ||
		r == 'ゃ' || r == 'ゅ' || r == 'ょ'
}

// General orthographic rule: no valid Japanese reading of a whole composition begins with
// a word-initial small kana (`ぁ..ぉ`, `ゃゅょ`, `っ`, `ゎ`), a standalone voicing mark
// (`゛`, `゜`), sentence punctuation (`、`, `。`), or a literal ASCII symbol.
no_jp_reading_begins_with :: proc "contextless" (r: rune) -> bool {
	if is_word_initial_unlikely_small_kana(r) || r == 'っ' || r == 'ゎ' {
		return true
	}
	if r == '゛' || r == '゜' || r == '、' || r == '。' {
		return true
	}
	if r >= 0x21 && r <= 0x7E && is_ascii_symbol_or_digit(u8(r)) {
		return true
	}
	return false
}

// True iff the current composition is a matched empty enclosing pair (open + close with
// nothing between) whose keys leave no valid Japanese reading of the whole composition
// (e.g., `ょを` -> `()`, `゛゜` -> `[]`, `゛「` -> `{}`, `、。` -> `<>`, `""`, and in Kana
// mode empty quote pairs like `けけ` -> `''` / `ろろ` -> `` `` `` when no whole-reading
// Japanese word exists in the dictionary). Driven by the general rule above, never a word list.
session_auto_empty_pair :: proc(s: ^Session, buf: []u8) -> (surface: string, ok: bool) {
	if s == nil || s.comp.mode == .Empty || s.comp.secure || s.comp.escaped ||
	   s.comp.pending_insert > 0 || s.kana_state.pending_len > 0 ||
	   s.english.suppress_auto || s.comp.reading != 2 || s.settled_end > 0 || len(s.constraints) > 0 {
		return "", false
	}
	plan, pok := analyze_enclosing_pairs(s)
	if !pok || plan.matched_pairs != 1 || plan.mark_count != 2 || plan.tail_start != 0 {
		return "", false
	}
	m0 := plan.marks[0]
	m1 := plan.marks[1]
	if m0.is_voicing || m1.is_voicing || m0.rune_pos != 0 || m1.rune_pos != 1 {
		return "", false
	}
	rd := active_reading(s)
	if len(rd) == 0 {
		return "", false
	}
	r0, w0 := utf8.decode_rune_in_string(rd)
	if w0 <= 0 {
		return "", false
	}
	no_jp := no_jp_reading_begins_with(r0)
	if !no_jp && s.kana_mode && is_complete_kana(rd) && s.eng != nil && dict_loaded(s.eng.dict) {
		no_jp = !dict_has_word(s.eng, rd)
	}
	if !no_jp {
		return "", false
	}
	forms := pair_forms_for_kind(plan.primary_kind)
	if len(forms) == 0 {
		return "", false
	}
	f0 := forms[0]
	total := len(f0.open) + len(f0.close)
	if total == 0 || total > len(buf) {
		return "", false
	}
	copy(buf[:len(f0.open)], transmute([]u8)f0.open)
	copy(buf[len(f0.open):total], transmute([]u8)f0.close)
	return string(buf[:total]), true
}

MAX_PAIR_MARKS :: 16

Pair_Mark_Role :: enum u8 {
	Open,
	Close,
}

Pair_Mark :: struct {
	key_idx:    int,
	kind:       Pair_Kind,
	role:       Pair_Mark_Role,
	rune_pos:   u16,   // reading rune index: [rune_pos, rune_pos+1)
	is_voicing: bool,  // true iff this key voiced reading[rune_pos]
	voicing_r:  rune,  // '゛' or '゜' when is_voicing
	ascii:      u8,
}

Pair_Plan :: struct {
	marks:         [MAX_PAIR_MARKS]Pair_Mark,
	mark_count:    int,
	matched_pairs: int,       // > 0 when at least one complete open..close pair matched
	primary_kind:  Pair_Kind, // kind of the outermost / first pair (drives variant list)
	tail_start:    u16,       // unsettled tail start (== s.settled_end)
	unmatched:     bool,      // true when only an opening or only a closing mark is present
}

@(private = "file")
classify_pair_char :: proc "contextless" (c: u8) -> (kind: Pair_Kind, is_open: bool, is_close: bool, ok: bool) {
	switch c {
	case '(':  return .Paren, true, false, true
	case ')':  return .Paren, false, true, true
	case '[':  return .Bracket, true, false, true
	case ']':  return .Bracket, false, true, true
	case '{':  return .Brace, true, false, true
	case '}':  return .Brace, false, true, true
	case '<':  return .Angle, true, false, true
	case '>':  return .Angle, false, true, true
	case '"':  return .DQuote, true, true, true
	case '\'': return .SQuote, true, true, true
	case '`':  return .BQuote, true, true, true
	}
	return .Paren, false, false, false
}

// Detect matched enclosing mark pairs (including several and nested pairs, text before and
// after, voicing-key brackets, settled prefixes, and post-trim tails) or a single unmatched
// opening/closing mark in the unsettled tail `[s.settled_end, s.comp.reading)` from `s.typed`.
analyze_enclosing_pairs :: proc(s: ^Session) -> (plan: Pair_Plan, ok: bool) {
	if s == nil || s.typed.overflowed ||
	   s.typed.count < 2 || s.comp.reading < 2 || s.kana_state.pending_len > 0 {
		return {}, false
	}
	tail_start := s.settled_end
	if tail_start >= s.comp.reading || s.comp.reading - tail_start < 2 {
		return {}, false
	}
	// Do not re-analyze when a user constraint already covers any part of the unsettled tail.
	for c in s.constraints {
		if c.end > tail_start {
			return {}, false
		}
	}

	Stack_Item :: struct {
		mark:         Pair_Mark,
		natural_kana: bool, // true for voicing `[` on a kana or yoon `(` (`ょ`) after き/し/ち/に/ひ/み/り/ぎ/じ/び/ぴ
	}
	is_yoon_base :: proc "contextless" (r: rune) -> bool {
		return r == 'き' || r == 'し' || r == 'ち' || r == 'に' || r == 'ひ' ||
			r == 'み' || r == 'り' || r == 'ぎ' || r == 'じ' || r == 'び' || r == 'ぴ'
	}
	mark_is_natural_kana :: proc(s: ^Session, m: Pair_Mark, tail_start: u16) -> bool {
		if m.is_voicing {
			return true
		}
		if m.ascii == '(' && m.rune_pos > tail_start && int(m.rune_pos) <= int(s.comp.reading) {
			prev_start := s.rune_offs[m.rune_pos - 1]
			prev_end := s.rune_offs[m.rune_pos]
			if prev_end > prev_start && int(prev_end) <= s.reading_bytes {
				pr, _ := utf8.decode_rune_in_string(string(s.reading_buf[prev_start:prev_end]))
				if is_yoon_base(pr) {
					return true
				}
			}
		}
		return false
	}
	romaji_mark_rune_matches :: proc "contextless" (r: rune, latin: u8) -> bool {
		if r == rune(latin) {
			return true
		}
		if latin == '[' && r == '「' {
			return true
		}
		if latin == ']' && r == '」' {
			return true
		}
		return false
	}
	stack: [MAX_PAIR_MARKS]Stack_Item
	sp := 0

	// Helper to convert typed key entry i into a Pair_Mark if its `latin` is a pair char
	// inside the unsettled tail `[tail_start, s.comp.reading)`.
	make_mark :: proc(s: ^Session, i: int, kind: Pair_Kind, role: Pair_Mark_Role, tail_start: u16) -> (Pair_Mark, bool) {
		e := s.typed.entries[i]
		if e.is_voicing {
			if e.prev_reading == 0 || e.prev_reading > u8(s.comp.reading) {
				return {}, false
			}
			rpos := u16(e.prev_reading - 1)
			if rpos < tail_start {
				return {}, false
			}
			return Pair_Mark{
				key_idx    = i,
				kind       = kind,
				role       = role,
				rune_pos   = rpos,
				is_voicing = true,
				voicing_r  = e.voicing_r,
				ascii      = e.latin,
			}, true
		}
		// Non-voicing mark: in Romaji mode, typing a pair mark after pending 'n' (`ん`) or
		// a trailing consonant flushes the pending rune AND appends the mark in one keystroke
		// (`e.reading == e.prev_reading + 2`), placing the mark at `rune_pos = e.reading - 1`.
		if e.pending != 0 || e.reading <= e.prev_reading || e.reading > u8(s.comp.reading) {
			return {}, false
		}
		if e.jis_kana && e.reading != e.prev_reading + 1 {
			return {}, false
		}
		rpos := u16(e.reading - 1)
		if rpos < tail_start {
			return {}, false
		}
		if !e.jis_kana {
			b0 := int(s.rune_offs[rpos])
			b1 := int(s.rune_offs[rpos + 1])
			if b0 < 0 || b1 <= b0 || b1 > s.reading_bytes {
				return {}, false
			}
			mr, _ := utf8.decode_rune_in_string(string(s.reading_buf[b0:b1]))
			if !romaji_mark_rune_matches(mr, e.latin) {
				return {}, false
			}
		}
		return Pair_Mark{
			key_idx    = i,
			kind       = kind,
			role       = role,
			rune_pos   = rpos,
			is_voicing = false,
			ascii      = e.latin,
		}, true
	}

	for i in 0 ..< s.typed.count {
		e := s.typed.entries[i]
		kind, is_open, is_close, is_pair := classify_pair_char(e.latin)
		if !is_pair {
			continue
		}
		if is_open && is_close {
			// Symmetric quotes: match innermost open of same kind if present, else push.
			found_sp := -1
			for k := sp - 1; k >= 0; k -= 1 {
				if stack[k].mark.kind == kind {
					found_sp = k
					break
				}
			}
			if found_sp >= 0 {
				close_m, cm_ok := make_mark(s, i, kind, .Close, tail_start)
				if cm_ok && plan.mark_count + 2 <= MAX_PAIR_MARKS {
					open_m := stack[found_sp].mark
					if close_m.key_idx > open_m.key_idx {
						if plan.matched_pairs == 0 {
							plan.primary_kind = kind
						}
						plan.marks[plan.mark_count] = open_m
						plan.marks[plan.mark_count + 1] = close_m
						plan.mark_count += 2
						plan.matched_pairs += 1
						for k := found_sp; k + 1 < sp; k += 1 {
							stack[k] = stack[k + 1]
						}
						sp -= 1
					}
				}
			} else if sp < len(stack) {
				if open_m, om_ok := make_mark(s, i, kind, .Open, tail_start); om_ok {
					stack[sp] = Stack_Item{mark = open_m}
					sp += 1
				}
			}
			continue
		}
		if is_open {
			if sp < len(stack) {
				if open_m, om_ok := make_mark(s, i, kind, .Open, tail_start); om_ok {
					stack[sp] = Stack_Item{mark = open_m, natural_kana = mark_is_natural_kana(s, open_m, tail_start)}
					sp += 1
				}
			}
		} else if is_close {
			found_sp := -1
			// Prefer a non-voicing / non-yoon opening mark so e.g. `じ` (`[`) inside `[重要]`
			// or `りょう` (`(`) inside `(了解)` never shadows the real outer opening mark.
			for k := sp - 1; k >= 0; k -= 1 {
				if stack[k].mark.kind == kind && !stack[k].natural_kana {
					found_sp = k
					break
				}
			}
			if found_sp < 0 {
				for k := sp - 1; k >= 0; k -= 1 {
					if stack[k].mark.kind == kind {
						found_sp = k
						break
					}
				}
			}
			if found_sp >= 0 {
				close_m, cm_ok := make_mark(s, i, kind, .Close, tail_start)
				if cm_ok && plan.mark_count + 2 <= MAX_PAIR_MARKS {
					open_m := stack[found_sp].mark
					if close_m.key_idx > open_m.key_idx {
						if plan.matched_pairs == 0 {
							plan.primary_kind = kind
						}
						plan.marks[plan.mark_count] = open_m
						plan.marks[plan.mark_count + 1] = close_m
						plan.mark_count += 2
						plan.matched_pairs += 1
						for k := found_sp; k + 1 < sp; k += 1 {
							stack[k] = stack[k + 1]
						}
						sp -= 1
					}
				}
			}
		}
	}

	if plan.matched_pairs > 0 {
		// Sort marks by ascending (rune_pos, key_idx).
		for i := 1; i < plan.mark_count; i += 1 {
			cur := plan.marks[i]
			j := i - 1
			for j >= 0 && (plan.marks[j].rune_pos > cur.rune_pos ||
			   (plan.marks[j].rune_pos == cur.rune_pos && plan.marks[j].key_idx > cur.key_idx)) {
				plan.marks[j + 1] = plan.marks[j]
				j -= 1
			}
			plan.marks[j + 1] = cur
		}
		// Reject degenerate collisions where two marks occupy the exact same rune_pos.
		for i := 1; i < plan.mark_count; i += 1 {
			if plan.marks[i].rune_pos == plan.marks[i - 1].rune_pos {
				return {}, false
			}
		}
		// Primary kind is the kind of the first (outermost/leftmost) mark.
		plan.primary_kind = plan.marks[0].kind
		plan.tail_start = tail_start
		return plan, true
	}

	// No matched pair: check for single unmatched opening key at tail start (`(今`) or
	// single unmatched closing key at end (`今)`), offered after Japanese.
	for i in 0 ..< s.typed.count {
		e := s.typed.entries[i]
		if e.reading <= u8(tail_start) {
			continue
		}
		if first_k, is_open, _, is_p := classify_pair_char(e.latin); is_p && is_open {
			if om, om_ok := make_mark(s, i, first_k, .Open, tail_start); om_ok && !om.is_voicing && om.rune_pos == tail_start && s.comp.reading - tail_start >= 2 {
				plan.marks[0] = om
				plan.mark_count = 1
				plan.primary_kind = first_k
				plan.tail_start = tail_start
				plan.unmatched = true
				return plan, true
			}
		}
		break
	}
	last_i := s.typed.count - 1
	if last_k, _, is_close, is_p := classify_pair_char(s.typed.entries[last_i].latin); is_p && is_close {
		if cm, cm_ok := make_mark(s, last_i, last_k, .Close, tail_start); cm_ok && cm.rune_pos == s.comp.reading - 1 && s.comp.reading - tail_start >= 2 {
			plan.marks[0] = cm
			plan.mark_count = 1
			plan.primary_kind = last_k
			plan.tail_start = tail_start
			plan.unmatched = true
			return plan, true
		}
	}

	return {}, false
}

// Built paired conversion candidate with full per-segment layout so choosing it makes each
// mark a fixed segment of its own while keeping the Japanese words between selectable.
Built_Pair :: struct {
	surface: string,
	segs:    [dynamic]Session_Segment,
}

free_built_pair :: proc(bp: ^Built_Pair, allocator: runtime.Allocator) {
	if bp == nil {
		return
	}
	if len(bp.surface) > 0 {
		delete(bp.surface, allocator)
	}
	clear_session_segs(&bp.segs, allocator)
	delete(bp.segs)
	bp^ = {}
}

@(private = "file")
pair_mark_surface :: proc(m: Pair_Mark, primary_kind: Pair_Kind, form_idx: int) -> string {
	forms := pair_forms_for_kind(m.kind)
	if len(forms) == 0 {
		return ascii_byte_string(m.ascii)
	}
	use_idx := 0
	if m.kind == primary_kind && form_idx >= 0 && form_idx < len(forms) {
		use_idx = form_idx
	}
	f := forms[use_idx]
	return f.open if m.role == .Open else f.close
}

// Build the full surface and per-segment breakdown for `plan` with variant `form_idx` (0 = ASCII pair).
// Each Japanese span between marks is converted independently as if typed alone; settled prefix
// segments `[0, plan.tail_start)` are preserved verbatim. When a voicing key (`[`/`]`) acts as
// an enclosing mark, its voiced kana is unvoiced back onto the preceding Japanese chunk so the
// whole preceding word converts intact before the mark.
build_paired_conversion :: proc(
	s: ^Session,
	plan: ^Pair_Plan,
	form_idx: int,
	allocator := context.allocator,
) -> (Built_Pair, Error) {
	if s == nil || plan == nil || plan.mark_count <= 0 || s.comp.reading == 0 {
		return {}, .None
	}
	rd := active_reading(s)
	segs_out, serr := make([dynamic]Session_Segment, 0, len(s.display_segs) + plan.mark_count * 2 + 2, allocator)
	if serr != .None {
		return {}, .Out_Of_Memory
	}
	sb, berr := strings.builder_make(0, len(rd) + plan.mark_count * 4 + 32, allocator)
	if berr != .None {
		delete(segs_out)
		return {}, .Out_Of_Memory
	}
	ok := false
	defer if !ok {
		clear_session_segs(&segs_out, allocator)
		delete(segs_out)
		strings.builder_destroy(&sb)
	}

	// Preserve any settled prefix `[0, plan.tail_start)` verbatim.
	if plan.tail_start > 0 {
		cov: u16 = 0
		for sg in s.display_segs {
			if sg.end <= plan.tail_start {
				if sg.start != cov {
					return {}, .None
				}
				cl, clerr := clone_session_seg(sg, allocator)
				if clerr != .None {
					return {}, .Out_Of_Memory
				}
				if _, aerr := append(&segs_out, cl); aerr != .None {
					free_session_seg(&cl, allocator)
					return {}, .Out_Of_Memory
				}
				strings.write_string(&sb, cl.surface)
				cov = sg.end
			} else {
				break
			}
		}
		if cov != plan.tail_start {
			return {}, .None
		}
	}

	append_jp_chunk :: proc(
		s: ^Session,
		rd: string,
		chunk_start: u16,
		chunk_end: u16,
		segs_out: ^[dynamic]Session_Segment,
		sb: ^strings.Builder,
		allocator: runtime.Allocator,
		unvoice_last_mark: rune = 0,
		append_mark_str := "",
	) -> Error {
		if chunk_start >= chunk_end {
			return .None
		}
		b0 := int(s.rune_offs[chunk_start])
		b1 := int(s.rune_offs[chunk_end])
		chunk_rd := rd[b0:b1]

		unvoiced_buf: [int(compose.MAX_READING) * 4 + 8]u8
		conv_rd := chunk_rd
		if unvoice_last_mark != 0 {
			last_b0 := int(s.rune_offs[chunk_end - 1])
			r_voiced, _ := utf8.decode_rune_in_string(rd[last_b0:b1])
			base_r, uok := unvoice_hiragana(r_voiced, unvoice_last_mark)
			if !uok {
				return .Bad_Constraint
			}
			enc, ew := utf8.encode_rune(base_r)
			pref_len := last_b0 - b0
			if pref_len + ew > len(unvoiced_buf) {
				return .Reading_Too_Long
			}
			if pref_len > 0 {
				copy(unvoiced_buf[:pref_len], transmute([]u8)rd[b0:last_b0])
			}
			copy(unvoiced_buf[pref_len:pref_len + ew], enc[:ew])
			conv_rd = string(unvoiced_buf[:pref_len + ew])
		}

		if s.eng != nil && dict_loaded(s.eng.dict) {
			cres, cerr := convert(s.eng, conv_rd, nil, 0, 1, false, allocator)
			if cerr == .None {
				defer free_convert_result(&cres, allocator)
				if len(cres.candidates) > 0 && len(cres.candidates[0].segs) > 0 {
					c_segs := cres.candidates[0].segs
					for csg, idx in c_segs {
						sg_start := chunk_start + csg.start
						sg_end := chunk_start + csg.end
						rb0 := int(s.rune_offs[sg_start])
						rb1 := int(s.rune_offs[sg_end])
						rc, rerr := strings.clone(rd[rb0:rb1], allocator)
						if rerr != .None { return .Out_Of_Memory }
						is_last := (idx + 1 == len(c_segs)) && len(append_mark_str) > 0
						sc: string
						if is_last {
							combined, comb_err := strings.concatenate({csg.surface, append_mark_str}, allocator)
							if comb_err != .None {
								delete(rc, allocator)
								return .Out_Of_Memory
							}
							sc = combined
						} else {
							sc_cl, scerr := strings.clone(csg.surface, allocator)
							if scerr != .None {
								delete(rc, allocator)
								return .Out_Of_Memory
							}
							sc = sc_cl
						}
						if _, aerr := append(segs_out, Session_Segment{
							start           = sg_start,
							end             = sg_end,
							reading         = rc,
							surface         = sc,
							first_lid       = csg.first_lid,
							last_rid        = csg.last_rid,
							has_proper_noun = csg.has_proper_noun,
							fixed           = is_last,
						}); aerr != .None {
							delete(rc, allocator)
							delete(sc, allocator)
							return .Out_Of_Memory
						}
						strings.write_string(sb, sc)
					}
					return .None
				}
			} else if cerr == .Out_Of_Memory {
				return .Out_Of_Memory
			}
		}

		rc, rerr := strings.clone(chunk_rd, allocator)
		if rerr != .None { return .Out_Of_Memory }
		sc: string
		if len(append_mark_str) > 0 {
			combined, comb_err := strings.concatenate({conv_rd, append_mark_str}, allocator)
			if comb_err != .None {
				delete(rc, allocator)
				return .Out_Of_Memory
			}
			sc = combined
		} else {
			sc_cl, scerr := strings.clone(conv_rd, allocator)
			if scerr != .None {
				delete(rc, allocator)
				return .Out_Of_Memory
			}
			sc = sc_cl
		}
		if _, aerr := append(segs_out, Session_Segment{
			start   = chunk_start,
			end     = chunk_end,
			reading = rc,
			surface = sc,
			fixed   = len(append_mark_str) > 0,
		}); aerr != .None {
			delete(rc, allocator)
			delete(sc, allocator)
			return .Out_Of_Memory
		}
		strings.write_string(sb, sc)
		return .None
	}

	cur: u16 = plan.tail_start
	for mi in 0 ..< plan.mark_count {
		m := plan.marks[mi]
		mark_str := pair_mark_surface(m, plan.primary_kind, form_idx)
		if m.is_voicing {
			// Voicing key modified `reading[m.rune_pos]` (e.g. `こうもく` + `[` -> `こうもぐ`):
			// unvoice `reading[m.rune_pos]` back onto the preceding Japanese chunk `[cur, m.rune_pos + 1)`
			// so the full preceding word converts intact (`項目`) before appending `mark_str` (`[`),
			// while keeping LT1 reading spans exact.
			if err := append_jp_chunk(s, rd, cur, m.rune_pos + 1, &segs_out, &sb, allocator, m.voicing_r, mark_str); err != .None {
				if err == .Out_Of_Memory {
					return {}, .Out_Of_Memory
				}
				return {}, .None
			}
			cur = m.rune_pos + 1
			continue
		}

		if m.rune_pos > cur {
			if err := append_jp_chunk(s, rd, cur, m.rune_pos, &segs_out, &sb, allocator); err != .None {
				return {}, err
			}
		}
		mb0 := int(s.rune_offs[m.rune_pos])
		mb1 := int(s.rune_offs[m.rune_pos + 1])
		mark_rd := rd[mb0:mb1]

		surf_str, scerr := strings.clone(mark_str, allocator)
		if scerr != .None { return {}, .Out_Of_Memory }
		rc, rerr := strings.clone(mark_rd, allocator)
		if rerr != .None {
			delete(surf_str, allocator)
			return {}, .Out_Of_Memory
		}
		p := translit_pos_id(s.eng, surf_str, .Symbol) if s.eng != nil else u16(0)
		if _, aerr := append(&segs_out, Session_Segment{
			start     = m.rune_pos,
			end       = m.rune_pos + 1,
			reading   = rc,
			surface   = surf_str,
			first_lid = p,
			last_rid  = p,
			fixed     = true,
		}); aerr != .None {
			delete(rc, allocator)
			delete(surf_str, allocator)
			return {}, .Out_Of_Memory
		}
		strings.write_string(&sb, surf_str)
		cur = m.rune_pos + 1
	}

	if cur < s.comp.reading {
		if err := append_jp_chunk(s, rd, cur, s.comp.reading, &segs_out, &sb, allocator); err != .None {
			return {}, err
		}
	}

	full_surf, ferr := strings.clone(strings.to_string(sb), allocator)
	if ferr != .None {
		return {}, .Out_Of_Memory
	}
	strings.builder_destroy(&sb)
	ok = true
	return Built_Pair{
		surface = full_surf,
		segs    = segs_out,
	}, .None
}

// Apply a paired candidate (`pair_form_idx >= 0`) to `s`: makes each opening and closing
// mark a fixed segment of its own while leaving the Japanese words between them selectable
// and preserving any settled prefix `[0, plan.tail_start)`.
@(private = "package")
apply_paired_choice :: proc(s: ^Session, form_idx: int) -> Error {
	if s == nil || s.comp.reading == 0 {
		return .None
	}
	plan, pok := analyze_enclosing_pairs(s)
	if !pok {
		return .None
	}
	bp, berr := build_paired_conversion(s, &plan, form_idx, s.allocator)
	if berr != .None {
		return berr
	}
	published := false
	defer if !published {
		free_built_pair(&bp, s.allocator)
	}
	if len(bp.segs) == 0 || !display_segs_valid(s, bp.segs[:]) {
		return .None
	}

	pend_n := int(min(s.kana_state.pending_len, kana.MAX_PENDING))
	if rerr := reserve(&s.out_marked.buf, len(bp.surface) + pend_n); rerr != .None {
		return .Out_Of_Memory
	}

	// Build constraints: preserve existing settled-prefix constraints (`c.end <= plan.tail_start`),
	// plus add fixed constraints for each mark segment in the unsettled tail.
	next_cs, cerr := make([dynamic]Constraint, 0, len(s.constraints) + plan.mark_count, s.allocator)
	if cerr != .None {
		return .Out_Of_Memory
	}
	defer if !published {
		clear_constraints(&next_cs, s.allocator)
		delete(next_cs)
	}
	for c in s.constraints {
		if c.end > plan.tail_start {
			continue
		}
		vc, verr := strings.clone(c.value, s.allocator)
		if verr != .None {
			return .Out_Of_Memory
		}
		if _, aerr := append(&next_cs, Constraint{
			start           = c.start,
			end             = c.end,
			value           = vc,
			lid             = c.lid,
			rid             = c.rid,
			has_proper_noun = c.has_proper_noun,
		}); aerr != .None {
			delete(vc, s.allocator)
			return .Out_Of_Memory
		}
	}
	for sg in bp.segs {
		if !sg.fixed || sg.start < plan.tail_start {
			continue
		}
		vc, verr := strings.clone(sg.surface, s.allocator)
		if verr != .None {
			return .Out_Of_Memory
		}
		if _, aerr := append(&next_cs, Constraint{
			start           = sg.start,
			end             = sg.end,
			value           = vc,
			lid             = sg.first_lid,
			rid             = sg.last_rid,
			has_proper_noun = sg.has_proper_noun,
		}); aerr != .None {
			delete(vc, s.allocator)
			return .Out_Of_Memory
		}
	}

	// Point of no return (zero allocations).
	clear_constraints(&s.constraints, s.allocator)
	delete(s.constraints)
	s.constraints = next_cs
	clear_session_segs(&s.display_segs, s.allocator)
	delete(s.display_segs)
	s.display_segs = bp.segs
	bp.segs = nil
	if len(bp.surface) > 0 {
		delete(bp.surface, s.allocator)
		bp.surface = ""
	}
	if plan.tail_start == 0 {
		clear_session_segs(&s.settled_segs, s.allocator)
		s.settled_end = 0
	}
	s.focused_seg = 0
	s.whole_comp_preview = false
	published = true
	return .None
}

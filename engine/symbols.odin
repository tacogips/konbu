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
// half-width form, except when `pinned_surface` matches a user-chosen full-width form
// or when `open_brackets` has an open full-width bracket whose fitting closing mark must
// come first (TASK.md D.2).
enforce_halfwidth_before_fullwidth :: proc(
	cands: []Seg_Candidate,
	pinned_surface := "",
	preserve_punct_reading := "",
	open_brackets: Bracket_Stack = {},
) {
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
		if open_brackets.len > 0 && bracket_stack_closes_surface(open_brackets, surf) {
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

// ---- Shared bracket table & bounded open-bracket stack (TASK.md Section D) -------------

// Every openable bracket kind tracked on the current line (D.1), with the 12 Japanese
// bracket kinds in exact canonical D.7 order: （ 「 『 【 〔 ［ ｛ 〈 《 ＜ “ ‘.
Bracket_Kind :: enum u8 {
	Half_Paren,      // ( )
	Half_Bracket,    // [ ]
	Half_Brace,      // { }
	Half_Angle,      // < >
	Full_Paren,      // （ ）
	Kagi,            // 「 」
	Double_Kagi,     // 『 』
	Sumi,            // 【 】
	Tortoise,        // 〔 〕
	Full_Bracket,    // ［ ］
	Full_Brace,      // ｛ ｝
	Angle_Ja,        // 〈 〉
	Double_Angle,    // 《 》
	Full_Angle,      // ＜ ＞
	Curly_DQuote,    // “ ”
	Curly_SQuote,    // ‘ ’
	Double_Prime,    // 〝 〟
	Straight_DQuote, // " " (symmetric)
	Straight_SQuote, // ' ' (symmetric)
}

Bracket_Entry :: struct {
	kind:       Bracket_Kind,
	open_r:     rune,
	close_r:    rune,
	open:       string,
	close:      string,
	pair:       string,
	half_open:  string, // half-width ASCII counterpart for full-width ASCII kinds, else ""
	half_close: string,
	half_pair:  string,
	symmetric:  bool,
	jp_kind:    bool, // true for the 12 Japanese kinds in D.7 canonical order
}

BRACKET_TABLE := [Bracket_Kind]Bracket_Entry{
	.Half_Paren      = {.Half_Paren,      '(',  ')',  "(",  ")",  "()",  "",  "",  "",   false, false},
	.Half_Bracket    = {.Half_Bracket,    '[',  ']',  "[",  "]",  "[]",  "",  "",  "",   false, false},
	.Half_Brace      = {.Half_Brace,      '{',  '}',  "{",  "}",  "{}",  "",  "",  "",   false, false},
	.Half_Angle      = {.Half_Angle,      '<',  '>',  "<",  ">",  "<>",  "",  "",  "",   false, false},
	.Full_Paren      = {.Full_Paren,      '（', '）', "（", "）", "（）", "(", ")", "()", false, true},
	.Kagi            = {.Kagi,            '「', '」', "「", "」", "「」", "",  "",  "",   false, true},
	.Double_Kagi     = {.Double_Kagi,     '『', '』', "『", "』", "『』", "",  "",  "",   false, true},
	.Sumi            = {.Sumi,            '【', '】', "【", "】", "【】", "",  "",  "",   false, true},
	.Tortoise        = {.Tortoise,        '〔', '〕', "〔", "〕", "〔〕", "",  "",  "",   false, true},
	.Full_Bracket    = {.Full_Bracket,    '［', '］', "［", "］", "［］", "[", "]", "[]", false, true},
	.Full_Brace      = {.Full_Brace,      '｛', '｝', "｛", "｝", "｛｝", "{", "}", "{}", false, true},
	.Angle_Ja        = {.Angle_Ja,        '〈', '〉', "〈", "〉", "〈〉", "",  "",  "",   false, true},
	.Double_Angle    = {.Double_Angle,    '《', '》', "《", "》", "《》", "",  "",  "",   false, true},
	.Full_Angle      = {.Full_Angle,      '＜', '＞', "＜", "＞", "＜＞", "<", ">", "<>", false, true},
	.Curly_DQuote    = {.Curly_DQuote,    '“',  '”',  "“",  "”",  "“”",  "",  "",  "",   false, true},
	.Curly_SQuote    = {.Curly_SQuote,    '‘',  '’',  "‘",  "’",  "‘’",  "",  "",  "",   false, true},
	.Double_Prime    = {.Double_Prime,    '〝', '〟', "〝", "〟", "〝〟", "",  "",  "",   false, false},
	.Straight_DQuote = {.Straight_DQuote, '"',  '"',  "\"", "\"", "\"\"", "", "",  "",   true,  false},
	.Straight_SQuote = {.Straight_SQuote, '\'', '\'', "'",  "'",  "''",  "",  "",  "",   true,  false},
}

MAX_OPEN_BRACKETS :: 32

// Fixed-size stack of open bracket kinds on the current line (zero text stored).
Bracket_Stack :: struct {
	items: [MAX_OPEN_BRACKETS]Bracket_Kind,
	len:   u8,
}

@(private = "file")
is_ascii_letter_rune :: proc "contextless" (r: rune) -> bool {
	return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z')
}

@(private = "file")
bracket_stack_push :: proc "contextless" (st: ^Bracket_Stack, kind: Bracket_Kind) {
	if int(st.len) >= MAX_OPEN_BRACKETS {
		for i in 0 ..< MAX_OPEN_BRACKETS - 1 {
			st.items[i] = st.items[i + 1]
		}
		st.items[MAX_OPEN_BRACKETS - 1] = kind
		return
	}
	st.items[st.len] = kind
	st.len += 1
}

@(private = "file")
bracket_stack_toggle_symmetric :: proc "contextless" (st: ^Bracket_Stack, kind: Bracket_Kind) {
	for i := int(st.len) - 1; i >= 0; i -= 1 {
		if st.items[i] == kind {
			for k := i; k + 1 < int(st.len); k += 1 {
				st.items[k] = st.items[k + 1]
			}
			st.len -= 1
			return
		}
	}
	bracket_stack_push(st, kind)
}

bracket_stack_top :: proc "contextless" (st: Bracket_Stack) -> (kind: Bracket_Kind, ok: bool) {
	if st.len == 0 {
		return .Half_Paren, false
	}
	return st.items[st.len - 1], true
}

bracket_closing_str :: proc "contextless" (kind: Bracket_Kind) -> string {
	return BRACKET_TABLE[kind].close
}

bracket_opening_str :: proc "contextless" (kind: Bracket_Kind) -> string {
	return BRACKET_TABLE[kind].open
}

// True iff `surf` is the closing form of any bracket currently open in `st`.
bracket_stack_closes_surface :: proc(st: Bracket_Stack, surf: string) -> bool {
	if st.len == 0 || len(surf) == 0 {
		return false
	}
	for i := int(st.len) - 1; i >= 0; i -= 1 {
		if BRACKET_TABLE[st.items[i]].close == surf {
			return true
		}
	}
	return false
}

// Advance open-bracket stack `initial` over `text` on the current line (bounded work).
// Newlines reset the stack; an apostrophe between ASCII letters is ignored; closing marks
// that do not match the innermost open bracket close nothing (TASK.md D.1).
bracket_stack_advance :: proc(initial: Bracket_Stack, text: string) -> Bracket_Stack {
	st := initial
	pos := 0
	prev_r: rune = 0
	for pos < len(text) {
		r, w := utf8.decode_rune_in_string(text[pos:])
		if w <= 0 {
			break
		}
		next_pos := pos + w
		if r == '\n' || r == '\r' {
			st = {}
			prev_r = r
			pos = next_pos
			continue
		}
		if r == '\'' {
			next_r: rune = 0
			if next_pos < len(text) {
				nr, nw := utf8.decode_rune_in_string(text[next_pos:])
				if nw > 0 {
					next_r = nr
				}
			}
			if is_ascii_letter_rune(prev_r) && is_ascii_letter_rune(next_r) {
				prev_r = r
				pos = next_pos
				continue
			}
			bracket_stack_toggle_symmetric(&st, .Straight_SQuote)
			prev_r = r
			pos = next_pos
			continue
		}
		if r == '"' {
			bracket_stack_toggle_symmetric(&st, .Straight_DQuote)
			prev_r = r
			pos = next_pos
			continue
		}
		for ent in BRACKET_TABLE {
			if ent.symmetric {
				continue
			}
			if r == ent.open_r {
				bracket_stack_push(&st, ent.kind)
				break
			}
			if r == ent.close_r {
				if st.len > 0 && st.items[st.len - 1] == ent.kind {
					st.len -= 1
				}
				break
			}
		}
		prev_r = r
		pos = next_pos
	}
	return st
}

// Compute the stack of unclosed bracket kinds on the current line (after the last `\n` or `\r`).
bracket_stack_on_line :: proc(text: string) -> Bracket_Stack {
	start := 0
	for i := len(text) - 1; i >= 0; i -= 1 {
		if text[i] == '\n' || text[i] == '\r' {
			start = i + 1
			break
		}
	}
	line := text[start:]
	// Bound work strictly even on adversarial inputs (context is already bounded <= 256 chars).
	if len(line) > 4096 {
		cut := len(line) - 4096
		for cut < len(line) && (line[cut] & 0xC0) == 0x80 {
			cut += 1
		}
		line = line[cut:]
	}
	return bracket_stack_advance({}, line)
}

// Open bracket stack before display segment `seg_idx` on the current line.
session_open_brackets_at_seg :: proc(s: ^Session, seg_idx: int) -> Bracket_Stack {
	if s == nil {
		return {}
	}
	st := s.left_brackets
	limit := min(max(seg_idx, 0), len(s.display_segs))
	for i in 0 ..< limit {
		st = bracket_stack_advance(st, s.display_segs[i].surface)
	}
	return st
}

// Open bracket stack before the currently focused segment on the current line.
session_open_brackets_at_focus :: proc(s: ^Session) -> Bracket_Stack {
	if s == nil {
		return {}
	}
	return session_open_brackets_at_seg(s, s.focused_seg)
}

// Open bracket stack at the end of the current composition (for incoming keystrokes).
session_open_brackets_at_end :: proc(s: ^Session) -> Bracket_Stack {
	if s == nil {
		return {}
	}
	return session_open_brackets_at_seg(s, len(s.display_segs))
}

// Update the session's cached left-context open-bracket stack (zero text stored).
session_set_left_brackets :: proc(s: ^Session, stack: Bracket_Stack) {
	if s != nil {
		s.left_brackets = stack
	}
}

// True iff `key` can only be a closing/quote bracket mark (no kana/voicing ambiguity),
// so its fitting closing form is shown immediately without conversion (TASK.md D.3).
unambiguous_closing_bracket_key :: proc "contextless" (key: Key, kana_mode: bool) -> bool {
	if key.kind != .Char {
		return false
	}
	if !kana_mode && !key.jis_kana {
		switch key.r {
		case ')', ']', '}', '>', '"', '\'':
			return true
		}
		for ent in BRACKET_TABLE {
			if !ent.symmetric && key.r == ent.close_r {
				return true
			}
		}
		return false
	}
	// Kana mode: only unambiguous closing/quote marks (`」`, `"`, and direct closing brackets).
	// `を`, `゜`, `。`, `け`, and `「` stay as today until Space.
	if key.r == '」' || key.r == '"' {
		return true
	}
	for ent in BRACKET_TABLE {
		if !ent.symmetric && key.r == ent.close_r {
			return true
		}
	}
	return false
}

// Replace the trailing emitted rune in `buf[:cur_len]` with the innermost open bracket's
// closing form when `key` is an unambiguous closing bracket key and a bracket is open (D.3).
apply_fitting_closing_bracket_to_emit :: proc(
	open_stack: Bracket_Stack,
	key: Key,
	kana_mode: bool,
	buf: []u8,
	cur_len: int,
) -> int {
	if cur_len <= 0 || open_stack.len == 0 || !unambiguous_closing_bracket_key(key, kana_mode) {
		return cur_len
	}
	top, ok := bracket_stack_top(open_stack)
	if !ok {
		return cur_len
	}
	close_s := BRACKET_TABLE[top].close
	if len(close_s) == 0 {
		return cur_len
	}
	// Locate start of the last UTF-8 rune in `buf[:cur_len]`.
	last_start := cur_len - 1
	for last_start > 0 && (buf[last_start] & 0xC0) == 0x80 {
		last_start -= 1
	}
	new_len := last_start + len(close_s)
	if new_len > len(buf) {
		return cur_len
	}
	copy(buf[last_start:new_len], transmute([]u8)close_s)
	return new_len
}

// Preserve full-width ASCII fitting closing brackets (`）`, `］`, `｝`, `＞`) in converted
// segments when they close the matching open bracket immediately before them (TASK.md D.2/D.3).
@(private = "package")
preserve_fitting_closing_brackets_in_segs :: proc(s: ^Session, segs: []Session_Segment) {
	if s == nil || len(segs) == 0 {
		return
	}
	st := s.left_brackets
	for &sg in segs {
		if !sg.fixed && sg.end == sg.start + 1 && len(sg.reading) > 0 {
			if top, ok := bracket_stack_top(st); ok {
				close_s := BRACKET_TABLE[top].close
				if sg.reading == close_s && sg.surface != close_s {
					if cl, cerr := strings.clone(close_s, s.allocator); cerr == .None {
						if sg.surface != "" do delete(sg.surface, s.allocator)
						sg.surface = cl
					}
				}
			}
		}
		st = bracket_stack_advance(st, sg.surface)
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
append_ascii_forward_forms :: proc(dst: []string, count: ^int, c: u8, kagi_innermost: bool) {
	if c >= '0' && c <= '9' {
		append_sym_str_unique(dst, count, FULLWIDTH_DIGITS[c - '0'])
		return
	}
	forms := symbol_equiv_forms(c)
	if len(forms) == 0 {
		return
	}
	// D.4: inside `「`, `"` and `'` and `[` offer `『` before `「`.
	if kagi_innermost {
		if c == '"' {
			append_sym_str_unique(dst, count, "」")
			append_sym_str_unique(dst, count, "『")
			append_sym_str_unique(dst, count, "「")
			for f in forms {
				append_sym_str_unique(dst, count, f)
			}
			return
		}
		if c == '\'' {
			append_sym_str_unique(dst, count, "」")
			append_sym_str_unique(dst, count, "『")
			append_sym_str_unique(dst, count, "「")
			for f in forms {
				append_sym_str_unique(dst, count, f)
			}
			return
		}
		if c == '[' {
			append_sym_str_unique(dst, count, "［")
			append_sym_str_unique(dst, count, "『")
			append_sym_str_unique(dst, count, "「")
			for f in forms {
				append_sym_str_unique(dst, count, f)
			}
			return
		}
	}
	for f in forms {
		append_sym_str_unique(dst, count, f)
	}
}

Single_Bracket_Role :: enum u8 {
	None,
	Open,
	Close,
	Quote,
}

@(private = "file")
classify_single_bracket :: proc(
	reading: string,
	displayed: string,
	typed_ascii: u8,
	kana_mode: bool,
) -> (role: Single_Bracket_Role, unambiguous_mark: bool, kana_lone_close: bool) {
	if kana_mode {
		if reading == "「" {
			return .Open, true, false
		}
		if reading == "」" {
			return .Close, true, true
		}
		if reading == "を" || typed_ascii == ')' {
			return .Close, false, true
		}
		if reading == "゜" || typed_ascii == ']' {
			return .Close, false, true
		}
		if reading == "。" || typed_ascii == '>' {
			return .Close, false, true
		}
		if reading == "け" && typed_ascii == '\'' {
			return .Quote, false, true
		}
		if reading == "ょ" && typed_ascii == '(' {
			return .Open, false, false
		}
		if reading == "゛" && (typed_ascii == '[' || typed_ascii == '{') {
			return .Open, false, false
		}
		if (reading == "、" || reading == "，" || reading == ",") && typed_ascii == '<' {
			return .Open, false, false
		}
	}
	for ent in BRACKET_TABLE {
		if ent.symmetric {
			if reading == ent.open || displayed == ent.open {
				return .Quote, true, true
			}
		} else {
			if reading == ent.open || displayed == ent.open {
				return .Open, true, false
			}
			if reading == ent.close || displayed == ent.close {
				return .Close, true, true
			}
		}
	}
	switch typed_ascii {
	case '(', '[', '{', '<':
		return .Open, !kana_mode, false
	case ')', ']', '}', '>':
		return .Close, !kana_mode, true
	case '"':
		return .Quote, true, true
	case '\'':
		return .Quote, !kana_mode, true
	}
	return .None, false, false
}

@(private = "file")
append_all_jp_brackets :: proc(dst: []string, count: ^int, role: Single_Bracket_Role, kagi_innermost: bool) {
	if role == .None {
		return
	}
	if kagi_innermost && (role == .Open || role == .Quote) {
		append_sym_str_unique(dst, count, "『")
	}
	for ent in BRACKET_TABLE {
		if !ent.jp_kind {
			continue
		}
		switch role {
		case .Open:
			append_sym_str_unique(dst, count, ent.open)
		case .Close:
			append_sym_str_unique(dst, count, ent.close)
		case .Quote:
			append_sym_str_unique(dst, count, ent.open)
			append_sym_str_unique(dst, count, ent.close)
		case .None:
		}
	}
}

// Collect single-symbol/digit counterparts in both directions from `SYMBOL_EQUIV_TABLE`
// and `BRACKET_TABLE` (TASK.md D.2, D.4, D.7, D.8).
// `dst[:lead_count]` must be placed BEFORE `displayed` (index 0..); `dst[lead_count:count]`
// are placed immediately after `displayed`, with no duplicates.
collect_single_symbol_counterparts :: proc(
	displayed: string,
	reading: string,
	typed_ascii: u8,
	kana_mode: bool,
	is_lone_comp: bool,
	open_stack: Bracket_Stack,
	dst: []string,
) -> (count: int, lead_count: int) {
	n := 0
	role, unambiguous_mark, kana_lone_close := classify_single_bracket(reading, displayed, typed_ascii, kana_mode)
	top_kind, has_open := bracket_stack_top(open_stack)
	kagi_innermost := has_open && top_kind == .Kagi

	// 0. Leading items placed before `displayed` (or right at index 1 when `displayed` already matches).
	lead_n := 0
	if has_open && (role == .Close || role == .Quote) {
		lead_before_disp := false
		if unambiguous_mark {
			lead_before_disp = (displayed != BRACKET_TABLE[top_kind].close)
		} else if is_lone_comp && kana_lone_close {
			// D.8: Kana lone closing-mark key with open bracket puts fitting mark FIRST (before を/゜/。/け).
			lead_before_disp = true
		}
		if lead_before_disp {
			for i := int(open_stack.len) - 1; i >= 0; i -= 1 {
				cs := BRACKET_TABLE[open_stack.items[i]].close
				if cs != displayed {
					append_sym_str_unique(dst, &n, cs)
				}
			}
			lead_n = n
		} else {
			// `displayed` stays at index 0 (either already the innermost closing mark, or non-lone Kana);
			// emit open-stack closing marks immediately after `displayed` (innermost -> outermost).
			for i := int(open_stack.len) - 1; i >= 0; i -= 1 {
				cs := BRACKET_TABLE[open_stack.items[i]].close
				if cs != displayed {
					append_sym_str_unique(dst, &n, cs)
				}
			}
		}
	} else if kagi_innermost && role == .Open && displayed == "「" &&
	          (typed_ascii == '[' || reading == "「" || displayed == "「") {
		// D.4: inside `「`, opening `[` / `「` offers `『` before `「`.
		append_sym_str_unique(dst, &n, "『")
		lead_n = n
	}

	// 1. Forward from the typed key (symbol or digit).
	if is_ascii_symbol_or_digit(typed_ascii) {
		ts := ascii_byte_string(typed_ascii)
		if ts != displayed {
			append_sym_str_unique(dst, &n, ts)
		}
		append_ascii_forward_forms(dst, &n, typed_ascii, kagi_innermost)
	} else if len(displayed) == 1 && is_ascii_symbol_or_digit(displayed[0]) {
		append_ascii_forward_forms(dst, &n, displayed[0], kagi_innermost)
	}

	// 2. Reverse direction from `displayed`: find every table entry containing `displayed`,
	//    emitting its half-width ASCII counterpart first, then its other forms.
	//    For closing marks whose `displayed` was already replaced by the fitting closing mark
	//    (e.g. `)` -> `）` or `』`), skip unrelated reverse entries when `typed_ascii` already
	//    drove the forward forms, except when `displayed` is a direct Japanese mark (`「`, `」`, etc.).
	if len(displayed) > 0 {
		skip_rev_for_replaced := has_open && (role == .Close || role == .Quote) &&
			typed_ascii != 0 && ascii_byte_string(typed_ascii) != displayed &&
			!(kana_mode && reading == "「")
		if !skip_rev_for_replaced {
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
				append_ascii_forward_forms(dst, &n, ent.ascii, kagi_innermost)
			}
		}
		// Full-width digit reverse lookup (`０`..`９` -> `0`..`9`).
		for d in 0 ..< 10 {
			if displayed == FULLWIDTH_DIGITS[d] {
				append_sym_str_unique(dst, &n, ascii_byte_string(u8('0' + d)))
			}
		}
	}

	// 3. D.7: Every bracket key (including direct Japanese brackets) offers every Japanese kind
	//    in canonical order: （ 「 『 【 〔 ［ ｛ 〈 《 ＜ “ ‘ (closing / both sides accordingly).
	if role != .None {
		// If `displayed` is a direct full-width ASCII bracket without typed_ascii (e.g. `（`),
		// ensure its half-width counterpart precedes remaining kinds.
		for ent in BRACKET_TABLE {
			if !ent.jp_kind || len(ent.half_open) == 0 {
				continue
			}
			if displayed == ent.open {
				append_sym_str_unique(dst, &n, ent.half_open)
				break
			}
			if displayed == ent.close {
				append_sym_str_unique(dst, &n, ent.half_close)
				break
			}
		}
		append_all_jp_brackets(dst, &n, role, kagi_innermost)
	}

	// Remove any copy of `displayed` that may have been added by another table entry,
	// preserving `lead_n`.
	out_n := 0
	out_lead := 0
	for i in 0 ..< n {
		if dst[i] == displayed {
			continue
		}
		dst[out_n] = dst[i]
		if i < lead_n {
			out_lead += 1
		}
		out_n += 1
	}
	return out_n, out_lead
}

// Shared table lookup for the three bracket readings `かっこ`, `かぎかっこ`, `とじかっこ`
// (TASK.md D.8). `dst[:lead_count]` goes FIRST (index 0, before dictionary words) when a bracket
// is open; `dst[lead_count:count]` is appended after dictionary words without duplicates.
collect_bracket_reading_candidates :: proc(
	reading: string,
	open_stack: Bracket_Stack,
	dst: []string,
) -> (count: int, lead_count: int, matched: bool) {
	is_kakko := reading == "かっこ"
	is_kagi := reading == "かぎかっこ"
	is_toji := reading == "とじかっこ"
	if !is_kakko && !is_kagi && !is_toji {
		return 0, 0, false
	}
	n := 0
	lead_n := 0
	if open_stack.len > 0 {
		for i := int(open_stack.len) - 1; i >= 0; i -= 1 {
			append_sym_str_unique(dst, &n, BRACKET_TABLE[open_stack.items[i]].close)
		}
		lead_n = n
	}

	if is_kakko {
		// Empty pairs of all kinds (half-width before full-width ASCII + all 12 Japanese kinds).
		for ent in BRACKET_TABLE {
			if !ent.jp_kind do continue
			if len(ent.half_pair) > 0 {
				append_sym_str_unique(dst, &n, ent.half_pair)
			}
			append_sym_str_unique(dst, &n, ent.pair)
		}
		// Opening marks of all kinds.
		for ent in BRACKET_TABLE {
			if !ent.jp_kind do continue
			if len(ent.half_open) > 0 {
				append_sym_str_unique(dst, &n, ent.half_open)
			}
			append_sym_str_unique(dst, &n, ent.open)
		}
		// Closing marks of all kinds.
		for ent in BRACKET_TABLE {
			if !ent.jp_kind do continue
			if len(ent.half_close) > 0 {
				append_sym_str_unique(dst, &n, ent.half_close)
			}
			append_sym_str_unique(dst, &n, ent.close)
		}
	} else if is_kagi {
		// Start with corner brackets `「`, `」`, `『`, `』`, then all remaining kinds from the table.
		append_sym_str_unique(dst, &n, BRACKET_TABLE[.Kagi].open)
		append_sym_str_unique(dst, &n, BRACKET_TABLE[.Kagi].close)
		append_sym_str_unique(dst, &n, BRACKET_TABLE[.Double_Kagi].open)
		append_sym_str_unique(dst, &n, BRACKET_TABLE[.Double_Kagi].close)
		for ent in BRACKET_TABLE {
			if !ent.jp_kind do continue
			if len(ent.half_open) > 0 {
				append_sym_str_unique(dst, &n, ent.half_open)
			}
			append_sym_str_unique(dst, &n, ent.open)
			if len(ent.half_close) > 0 {
				append_sym_str_unique(dst, &n, ent.half_close)
			}
			append_sym_str_unique(dst, &n, ent.close)
		}
	} else {
		// `とじかっこ`: all closing marks from the same table (half-width before full-width ASCII).
		for ent in BRACKET_TABLE {
			if !ent.jp_kind do continue
			if len(ent.half_close) > 0 {
				append_sym_str_unique(dst, &n, ent.half_close)
			}
			append_sym_str_unique(dst, &n, ent.close)
		}
	}
	return n, lead_n, true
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

// Each bracket pair offers: half-width pair, own full-width form, usual relatives in present
// order, then all remaining 12 Japanese kinds in canonical D.7 order:
// （ 「 『 【 〔 ［ ｛ 〈 《 ＜ “ ‘ — both sides together, no duplicates.
@(private = "file")
PAIR_FORMS_PAREN := [?]Pair_Form{
	{"(", ")"},
	{"（", "）"},
	{"「", "」"},
	{"『", "』"},
	{"【", "】"},
	{"〔", "〕"},
	{"［", "］"},
	{"｛", "｝"},
	{"〈", "〉"},
	{"《", "》"},
	{"＜", "＞"},
	{"“", "”"},
	{"‘", "’"},
}

@(private = "file")
PAIR_FORMS_BRACKET := [?]Pair_Form{
	{"[", "]"},
	{"［", "］"},
	{"「", "」"},
	{"『", "』"},
	{"【", "】"},
	{"〔", "〕"},
	{"（", "）"},
	{"｛", "｝"},
	{"〈", "〉"},
	{"《", "》"},
	{"＜", "＞"},
	{"“", "”"},
	{"‘", "’"},
}

@(private = "file")
PAIR_FORMS_BRACE := [?]Pair_Form{
	{"{", "}"},
	{"｛", "｝"},
	{"（", "）"},
	{"「", "」"},
	{"『", "』"},
	{"【", "】"},
	{"〔", "〕"},
	{"［", "］"},
	{"〈", "〉"},
	{"《", "》"},
	{"＜", "＞"},
	{"“", "”"},
	{"‘", "’"},
}

@(private = "file")
PAIR_FORMS_ANGLE := [?]Pair_Form{
	{"<", ">"},
	{"＜", "＞"},
	{"〈", "〉"},
	{"《", "》"},
	{"（", "）"},
	{"「", "」"},
	{"『", "』"},
	{"【", "】"},
	{"〔", "〕"},
	{"［", "］"},
	{"｛", "｝"},
	{"“", "”"},
	{"‘", "’"},
}

@(private = "file")
PAIR_FORMS_DQUOTE := [?]Pair_Form{
	{"\"", "\""},
	{"＂", "＂"},
	{"「", "」"},
	{"『", "』"},
	{"“", "”"},
	{"〝", "〟"},
	{"（", "）"},
	{"【", "】"},
	{"〔", "〕"},
	{"［", "］"},
	{"｛", "｝"},
	{"〈", "〉"},
	{"《", "》"},
	{"＜", "＞"},
	{"‘", "’"},
}

@(private = "file")
PAIR_FORMS_SQUOTE := [?]Pair_Form{
	{"'", "'"},
	{"＇", "＇"},
	{"「", "」"},
	{"‘", "’"},
	{"（", "）"},
	{"『", "』"},
	{"【", "】"},
	{"〔", "〕"},
	{"［", "］"},
	{"｛", "｝"},
	{"〈", "〉"},
	{"《", "》"},
	{"＜", "＞"},
	{"“", "”"},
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

@(private = "package")
is_yoon_base :: proc "contextless" (r: rune) -> bool {
	return r == 'き' || r == 'し' || r == 'ち' || r == 'に' || r == 'ひ' ||
		r == 'み' || r == 'り' || r == 'ぎ' || r == 'じ' || r == 'び' || r == 'ぴ'
}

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
	// Override for a literal translated mark or a typed span in a mixed reading.
	literal:    string,
	rune_end:   u16,
	typed:      bool,
}

Pair_Plan :: struct {
	marks:         [MAX_PAIR_MARKS]Pair_Mark,
	mark_count:    int,
	matched_pairs: int,       // > 0 when at least one complete open..close pair matched
	primary_kind:  Pair_Kind, // kind of the outermost / first pair (drives variant list)
	tail_start:    u16,       // unsettled tail start (== s.settled_end)
	unmatched:     bool,      // true when only an opening or only a closing mark is present
	keep_display:  bool,      // inherit complete model-ranked Japanese segments
	reuse_fused_body: bool,   // use a verified body from a segment fused to the opener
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
	classify_jp_pair_rune :: proc "contextless" (r: rune) -> (kind: Pair_Kind, is_open: bool, is_close: bool, ok: bool) {
		switch r {
		case '（': return .Paren, true, false, true
		case '）': return .Paren, false, true, true
		case '「', '『', '【', '〔', '［': return .Bracket, true, false, true
		case '」', '』', '】', '〕', '］': return .Bracket, false, true, true
		case '｛': return .Brace, true, false, true
		case '｝': return .Brace, false, true, true
		case '〈', '《', '＜': return .Angle, true, false, true
		case '〉', '》', '＞': return .Angle, false, true, true
		case '“', '〝': return .DQuote, true, false, true
		case '”', '〟': return .DQuote, false, true, true
		case '‘': return .SQuote, true, false, true
		case '’': return .SQuote, false, true, true
		}
		return .Paren, false, false, false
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
		if latin == 0 {
			_, _, _, ok := classify_jp_pair_rune(r)
			return ok
		}
		// Allow any closing bracket emitted by the D.3 fitting-closing rule.
		if latin == ')' || latin == ']' || latin == '}' || latin == '>' || latin == '"' || latin == '\'' {
			for ent in BRACKET_TABLE {
				if r == ent.close_r {
					return true
				}
			}
		}
		return false
	}
	stack: [MAX_PAIR_MARKS]Stack_Item
	sp := 0

	// Helper to convert typed key entry i into a Pair_Mark if its `latin` or direct Japanese
	// bracket rune is a pair mark inside the unsettled tail `[tail_start, s.comp.reading)`.
	make_mark :: proc(s: ^Session, i: int, kind: Pair_Kind, role: Pair_Mark_Role, tail_start: u16, direct_jp := false) -> (Pair_Mark, bool) {
		e := s.typed.entries[i]
		if e.is_voicing {
			if direct_jp || e.prev_reading == 0 || e.prev_reading > u8(s.comp.reading) {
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
		if !e.jis_kana && !direct_jp {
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

	reading_rune_at_entry :: proc(s: ^Session, e: Typed_Key, tail_start: u16) -> (r: rune, ok: bool) {
		if e.is_voicing || e.pending != 0 || e.reading <= e.prev_reading || e.reading > u8(s.comp.reading) {
			return 0, false
		}
		rpos := u16(e.reading - 1)
		if rpos < tail_start {
			return 0, false
		}
		b0 := int(s.rune_offs[rpos])
		b1 := int(s.rune_offs[rpos + 1])
		if b0 < 0 || b1 <= b0 || b1 > s.reading_bytes {
			return 0, false
		}
		rr, rw := utf8.decode_rune_in_string(string(s.reading_buf[b0:b1]))
		if rw <= 0 {
			return 0, false
		}
		return rr, true
	}

	for i in 0 ..< s.typed.count {
		e := s.typed.entries[i]
		kind, is_open, is_close, is_pair := classify_pair_char(e.latin)
		direct_jp := false
		// Direct Japanese brackets (e.g. Kana `「`/`」` or direct `（`/`）`): use the reading
		// rune when `e.latin` does not match an open ASCII brace (`゛なまえ「` still matches `{}`).
		if rr, rok := reading_rune_at_entry(s, e, tail_start); rok {
			if jk, jo, jc, jok := classify_jp_pair_rune(rr); jok {
				has_open_latin_match := false
				if is_pair && is_close && !is_open {
					for k := sp - 1; k >= 0; k -= 1 {
						if stack[k].mark.kind == kind {
							has_open_latin_match = true
							break
						}
					}
				}
				if !is_pair || (!has_open_latin_match && is_close && jo) {
					kind, is_open, is_close, is_pair = jk, jo, jc, true
					direct_jp = true
				}
			}
		}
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
				close_m, cm_ok := make_mark(s, i, kind, .Close, tail_start, direct_jp)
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
				if open_m, om_ok := make_mark(s, i, kind, .Open, tail_start, direct_jp); om_ok {
					stack[sp] = Stack_Item{mark = open_m}
					sp += 1
				}
			}
			continue
		}
		if is_open {
			if sp < len(stack) {
				if open_m, om_ok := make_mark(s, i, kind, .Open, tail_start, direct_jp); om_ok {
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
				close_m, cm_ok := make_mark(s, i, kind, .Close, tail_start, direct_jp)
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
	has_fused_body: bool,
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
				if strings.write_string(&sb, cl.surface) != len(cl.surface) do return {}, .Out_Of_Memory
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
						if strings.write_string(sb, sc) != len(sc) do return .Out_Of_Memory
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
		if strings.write_string(sb, sc) != len(sc) do return .Out_Of_Memory
		return .None
	}

	append_japanese :: proc(
		s: ^Session, rd: string, start, end: u16,
		segs: ^[dynamic]Session_Segment, sb: ^strings.Builder,
		allocator: runtime.Allocator, plan: ^Pair_Plan,
		keep_japanese, after_literal_open: bool, has_fused_body: ^bool,
	) -> Error {
		cursor := start
		if plan.keep_display {
			for shown in s.display_segs {
				sg := shown
				// A generated segment can join an opener's kana to its body.
				// A verified body can compete with the ordinary conversion.
				if after_literal_open && keep_japanese && sg.model_covered && !sg.fixed &&
				   !sg.is_typed_ascii && cursor == start && sg.start + 1 == start &&
				   sg.end <= end && s.eng != nil {
					sr, sw := utf8.decode_rune_in_string(sg.surface)
					rr, rw := utf8.decode_rune_in_string(sg.reading)
					if sw > 0 && rw > 0 && map_to_hiragana(sr) == map_to_hiragana(rr) &&
					   !is_complete_kana(sg.surface[sw:]) &&
					   verify_reading(s.eng.dict, sg.reading[rw:], sg.surface[sw:]) {
						has_fused_body^ = true
						if !plan.reuse_fused_body do continue
						sg.start, sg.reading, sg.surface = start, sg.reading[rw:], sg.surface[sw:]
						sg.first_lid, sg.unchanged_count = 0, 0
					}
				}
				if sg.start < cursor || sg.end > end || sg.end <= sg.start do continue
				if !sg.is_typed_ascii && !keep_japanese do continue
				if err := append_jp_chunk(s, rd, cursor, sg.start, segs, sb, allocator); err != .None do return err
				cl, cerr := clone_session_seg(sg, allocator)
				if cerr != .None do return .Out_Of_Memory
				if _, aerr := append(segs, cl); aerr != .None {
					free_session_seg(&cl, allocator)
					return .Out_Of_Memory
				}
				if strings.write_string(sb, cl.surface) != len(cl.surface) do return .Out_Of_Memory
				cursor = sg.end
			}
		}
		return append_jp_chunk(s, rd, cursor, end, segs, sb, allocator)
	}

	cur: u16 = plan.tail_start
	after_literal_open := false
	has_fused_body := false
	for mi in 0 ..< plan.mark_count {
		m := plan.marks[mi]
		mark_str := m.literal
		if len(mark_str) == 0 {
			mark_str = pair_mark_surface(m, plan.primary_kind, form_idx)
		}
		if m.is_voicing {
			if m.literal != "" && m.rune_pos < cur do return {}, .None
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
			after_literal_open = false
			continue
		}

		if m.rune_pos > cur {
			// An ASCII pair uses the original paired conversion for its Japanese body.
			// Direct Japanese marks can reuse the Japanese already shown inside them.
			keep_japanese := !(m.role == .Close && len(m.literal) == 1 && mi > 0 && !plan.marks[mi - 1].typed)
			if err := append_japanese(s, rd, cur, m.rune_pos, &segs_out, &sb, allocator, plan, keep_japanese, after_literal_open, &has_fused_body); err != .None {
				return {}, err
			}
		}
		mark_end := m.rune_pos + 1 if m.rune_end == 0 else m.rune_end
		mb0 := int(s.rune_offs[m.rune_pos])
		mb1 := int(s.rune_offs[mark_end])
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
			end       = mark_end,
			reading   = rc,
			surface   = surf_str,
			first_lid = p,
			last_rid  = p,
			fixed     = true,
			search_mark = !m.typed && len(m.literal) == 1 && mark_end == m.rune_pos + 1 && mark_str != mark_rd,
			is_typed_ascii = m.typed,
		}); aerr != .None {
			delete(rc, allocator)
			delete(surf_str, allocator)
			return {}, .Out_Of_Memory
		}
		if strings.write_string(&sb, surf_str) != len(surf_str) do return {}, .Out_Of_Memory
		cur = mark_end
		after_literal_open = m.role == .Open && !m.typed && mark_end == m.rune_pos + 1 &&
		                     utf8.rune_count_in_string(m.literal) == 1
	}

	if cur < s.comp.reading {
		if err := append_japanese(s, rd, cur, s.comp.reading, &segs_out, &sb, allocator, plan, true, after_literal_open, &has_fused_body); err != .None {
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
		has_fused_body = has_fused_body,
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

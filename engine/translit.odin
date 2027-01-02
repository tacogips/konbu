package engine

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"

Char_Class :: enum u8 {
	Other,
	Hiragana,
	Katakana,
	Digit,
	Latin,
	Ascii_Symbol,
}

rune_class :: proc(r: rune) -> Char_Class {
	if r >= '0' && r <= '9' {
		return .Digit
	}
	if (r >= 'A' && r <= 'Z') || (r >= 'a' && r <= 'z') {
		return .Latin
	}
	if r >= 0x21 && r <= 0x7E {
		return .Ascii_Symbol
	}
	if (r >= 0x3041 && r <= 0x3096) || r == 0x30FC {
		return .Hiragana
	}
	if r >= 0x30A1 && r <= 0x30F6 {
		return .Katakana
	}
	return .Other
}

// Protected spans: ASCII digits, ASCII Latin letters, and ASCII symbols.
// Conversion must preserve protected spans verbatim.
is_protected_rune :: proc(r: rune) -> bool {
	c := rune_class(r)
	return c == .Digit || c == .Latin || c == .Ascii_Symbol
}

@(private = "file")
map_to_fullwidth_katakana :: proc(r: rune) -> rune {
	if r >= 0x3041 && r <= 0x3096 {
		return r + 0x60
	}
	return r
}

@(private = "package")
map_to_hiragana :: proc(r: rune) -> rune {
	if r >= 0x30A1 && r <= 0x30F6 {
		return r - 0x60
	}
	return r
}

@(private = "file")
map_to_fullwidth_ascii :: proc(r: rune) -> rune {
	if r >= 0x21 && r <= 0x7E {
		return r + 0xFEE0
	}
	if r == ' ' {
		return 0x3000
	}
	return r
}

@(private = "file")
map_to_halfwidth_ascii :: proc(r: rune) -> rune {
	if r >= 0xFF01 && r <= 0xFF5E {
		return r - 0xFEE0
	}
	if r == 0xFFE5 {
		return '\\'
	}
	if r == 0x3000 {
		return ' '
	}
	return r
}

// Allocate an exact-size UTF-8 string produced by mapping every rune of `s` with `mapper`.
// Returns an owned string whose allocation size equals its byte length.
@(private = "file")
map_runes_exact :: proc(
	s: string,
	mapper: proc(r: rune) -> rune,
	allocator: runtime.Allocator,
) -> (string, runtime.Allocator_Error) {
	if len(s) == 0 {
		return "", .None
	}
	total_bytes := 0
	for r in s {
		w := utf8.rune_size(mapper(r))
		if w <= 0 {
			w = 3 // utf8.RUNE_ERROR width
		}
		if w > max(int) - total_bytes {
			return "", .Out_Of_Memory
		}
		total_bytes += w
	}
	if total_bytes == 0 {
		return "", .None
	}
	buf, err := make([]u8, total_bytes, allocator)
	if err != .None {
		return "", err
	}
	pos := 0
	for r in s {
		enc, w := utf8.encode_rune(mapper(r))
		copy(buf[pos:pos + w], enc[:w])
		pos += w
	}
	return string(buf), .None
}

// Convert hiragana (U+3041..U+3096) to full-width katakana (U+30A1..U+30F6).
// Returns an owned string allocated at its exact byte length.
to_fullwidth_katakana :: proc(s: string, allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	return map_runes_exact(s, map_to_fullwidth_katakana, allocator)
}

// Convert full-width katakana (U+30A1..U+30F6) to hiragana (U+3041..U+3096).
// Returns an owned string allocated at its exact byte length.
to_hiragana :: proc(s: string, allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	return map_runes_exact(s, map_to_hiragana, allocator)
}

// Convert ASCII printable chars (0x21..0x7E) to full-width equivalents (U+FF01..U+FF5E).
// Returns an owned string allocated at its exact byte length.
to_fullwidth_ascii :: proc(s: string, allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	return map_runes_exact(s, map_to_fullwidth_ascii, allocator)
}

// Convert full-width ASCII (U+FF01..U+FF5E, U+3000) to half-width ASCII.
// Returns an owned string allocated at its exact byte length.
to_halfwidth_ascii :: proc(s: string, allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	return map_runes_exact(s, map_to_halfwidth_ascii, allocator)
}

@(private = "file")
HALF_KATA_TABLE :: [86]string{
	"ｧ", "ｱ", "ｨ", "ｲ", "ｩ", "ｳ", "ｪ", "ｴ", "ｫ", "ｵ",
	"ｶ", "ｶﾞ", "ｷ", "ｷﾞ", "ｸ", "ｸﾞ", "ｹ", "ｹﾞ", "ｺ", "ｺﾞ",
	"ｻ", "ｻﾞ", "ｼ", "ｼﾞ", "ｽ", "ｽﾞ", "ｾ", "ｾﾞ", "ｿ", "ｿﾞ",
	"ﾀ", "ﾀﾞ", "ﾁ", "ﾁﾞ", "ｯ", "ﾂ", "ﾂﾞ", "ﾃ", "ﾃﾞ", "ﾄ", "ﾄﾞ",
	"ﾅ", "ﾆ", "ﾇ", "ﾈ", "ﾉ",
	"ﾊ", "ﾊﾞ", "ﾊﾟ", "ﾋ", "ﾋﾞ", "ﾋﾟ", "ﾌ", "ﾌﾞ", "ﾌﾟ", "ﾍ", "ﾍﾞ", "ﾍﾟ", "ﾎ", "ﾎﾞ", "ﾎﾟ",
	"ﾏ", "ﾐ", "ﾑ", "ﾒ", "ﾓ",
	"ｬ", "ﾔ", "ｭ", "ﾕ", "ｮ", "ﾖ",
	"ﾗ", "ﾘ", "ﾙ", "ﾚ", "ﾛ",
	"ﾜ", "ﾜ", "ｲ", "ｴ", "ｦ", "ﾝ", "ｳﾞ", "ｶ", "ｹ",
}

@(private = "file")
halfwidth_katakana_piece :: proc(r: rune) -> (string, bool) {
	table := HALF_KATA_TABLE
	idx := -1
	if r >= 0x3041 && r <= 0x3096 {
		idx = int(r - 0x3041)
	} else if r >= 0x30A1 && r <= 0x30F6 {
		idx = int(r - 0x30A1)
	}
	if idx >= 0 && idx < len(table) {
		return table[idx], true
	}
	switch r {
	case 0x30FC:
		return "ｰ", true
	case 0x3002:
		return "｡", true
	case 0x3001:
		return "､", true
	case 0x300C:
		return "｢", true
	case 0x300D:
		return "｣", true
	case 0x30FB:
		return "･", true
	}
	return "", false
}

// Convert hiragana / full-width katakana to half-width katakana.
// Returns an owned string allocated at its exact byte length.
to_halfwidth_katakana :: proc(s: string, allocator := context.allocator) -> (string, runtime.Allocator_Error) {
	if len(s) == 0 {
		return "", .None
	}
	total_bytes := 0
	for r in s {
		w := 0
		if piece, ok := halfwidth_katakana_piece(r); ok {
			w = len(piece)
		} else {
			w = utf8.rune_size(r)
			if w <= 0 {
				w = 3
			}
		}
		if w > max(int) - total_bytes {
			return "", .Out_Of_Memory
		}
		total_bytes += w
	}
	if total_bytes == 0 {
		return "", .None
	}
	buf, err := make([]u8, total_bytes, allocator)
	if err != .None {
		return "", err
	}
	pos := 0
	for r in s {
		if piece, ok := halfwidth_katakana_piece(r); ok {
			copy(buf[pos:pos + len(piece)], transmute([]u8)piece)
			pos += len(piece)
		} else {
			enc, w := utf8.encode_rune(r)
			copy(buf[pos:pos + w], enc[:w])
			pos += w
		}
	}
	return string(buf), .None
}

@(private = "file")
KANJI_DIGITS :: [10]string{"〇", "一", "二", "三", "四", "五", "六", "七", "八", "九"}

// Positional kanji digits for an all-digit string (e.g. "2026" -> "二〇二六").
// Returns ok=false if `s` is empty or contains non-digit characters.
// When ok=true, returns an owned string allocated at its exact byte length.
digits_to_kanji_positional :: proc(s: string, allocator := context.allocator) -> (string, bool, runtime.Allocator_Error) {
	if len(s) == 0 {
		return "", false, .None
	}
	table := KANJI_DIGITS
	total_bytes := 0
	for r in s {
		d := -1
		if r >= '0' && r <= '9' {
			d = int(r - '0')
		} else if r >= 0xFF10 && r <= 0xFF19 {
			d = int(r - 0xFF10)
		} else {
			return "", false, .None
		}
		w := len(table[d])
		if w > max(int) - total_bytes {
			return "", false, .Out_Of_Memory
		}
		total_bytes += w
	}
	buf, err := make([]u8, total_bytes, allocator)
	if err != .None {
		return "", false, err
	}
	pos := 0
	for r in s {
		d := int(r - '0') if (r >= '0' && r <= '9') else int(r - 0xFF10)
		piece := table[d]
		copy(buf[pos:pos + len(piece)], transmute([]u8)piece)
		pos += len(piece)
	}
	return string(buf), true, .None
}

// Traditional kanji numeral for an all-digit string up to 16 digits (e.g. "123" -> "百二十三").
// When ok=true, returns an owned string allocated at its exact byte length.
digits_to_kanji_numeral :: proc(s: string, allocator := context.allocator) -> (string, bool, runtime.Allocator_Error) {
	if len(s) == 0 {
		return "", false, .None
	}
	digits: [16]u8
	nd := 0
	for r in s {
		if nd >= len(digits) {
			return "", false, .None
		}
		if r >= '0' && r <= '9' {
			digits[nd] = u8(r - '0')
		} else if r >= 0xFF10 && r <= 0xFF19 {
			digits[nd] = u8(r - 0xFF10)
		} else {
			return "", false, .None
		}
		nd += 1
	}
	// Strip leading zeros.
	start := 0
	for start < nd && digits[start] == 0 {
		start += 1
	}
	if start == nd {
		res, err := strings.clone("零", allocator)
		if err != .None {
			return "", false, err
		}
		return res, true, .None
	}

	// Up to 16 digits produce at most 32 kanji runes (96 UTF-8 bytes); build in a stack buffer
	// and clone the exact length once so no intermediate heap growth or wrong-size free occurs.
	tmp: [128]u8
	pos := 0
	append_piece :: proc(dst: []u8, p: ^int, piece: string) -> bool {
		if len(piece) > len(dst) - p^ {
			return false
		}
		copy(dst[p^:p^ + len(piece)], transmute([]u8)piece)
		p^ += len(piece)
		return true
	}

	kdig := KANJI_DIGITS
	small_units := [4]string{"", "十", "百", "千"}
	big_units := [4]string{"", "万", "億", "兆"}

	rem := nd - start
	groups := (rem + 3) / 4
	for g := groups - 1; g >= 0; g -= 1 {
		hi := rem - g * 4
		lo := hi - 4
		if lo < 0 {
			lo = 0
		}
		group_nonzero := false
		for pos_i := lo; pos_i < hi; pos_i += 1 {
			d := digits[start + pos_i]
			if d == 0 {
				continue
			}
			group_nonzero = true
			unit_idx := hi - 1 - pos_i
			if !(d == 1 && unit_idx > 0) {
				if !append_piece(tmp[:], &pos, kdig[d]) {
					return "", false, .Out_Of_Memory
				}
			}
			if unit_idx > 0 {
				if !append_piece(tmp[:], &pos, small_units[unit_idx]) {
					return "", false, .Out_Of_Memory
				}
			}
		}
		if group_nonzero && g > 0 {
			if !append_piece(tmp[:], &pos, big_units[g]) {
				return "", false, .Out_Of_Memory
			}
		}
	}
	res, err := strings.clone(string(tmp[:pos]), allocator)
	if err != .None {
		return "", false, err
	}
	return res, true, .None
}

// Count UTF-8 runes and record their byte offsets in `out_offs[0..n]`.
// Returns rune count `n` and `ok=false` if invalid UTF-8 or `n > max_runes`.
split_runes :: proc(s: string, out_offs: []u32, max_runes: int) -> (int, bool) {
	n := 0
	out_offs[0] = 0
	for i := 0; i < len(s); {
		if n >= max_runes {
			return n, false
		}
		r, w := utf8.decode_rune_in_string(s[i:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return n, false
		}
		i += w
		n += 1
		out_offs[n] = u32(i)
	}
	return n, true
}

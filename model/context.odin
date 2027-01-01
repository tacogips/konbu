package model

import "core:unicode"

// Single canonical definition of context-range defaults and bounds shared across
// the input method, worker, prompt builder, and range correction check (design 8.3, 10.4).
DEFAULT_CONTEXT_RANGE   :: 80
LEGACY_CONTEXT_RANGE_40 :: 40
MIN_CONTEXT_RANGE       :: 1
MAX_CONTEXT_RANGE       :: 200
// Fixed upper bound per side when reading or sanitizing "line" mode so client reads
// and prompt assembly stay O(1) even on documents that are one very long line.
LINE_MAX_CONTEXT_RUNES  :: 256
// Token room reserved for a growing reading + candidates during a composition so the
// kept context prefix stays stable across keystrokes and KV-cache prefix reuse holds.
COMPOSITION_RESERVE_TOKENS :: u16(112)

IDEOGRAPHIC_SPACE :: rune(0x3000)

Context_Range_Kind :: enum u8 {
	Default, // zero value -> behaves identically to Chars(DEFAULT_CONTEXT_RANGE = 80)
	Chars,   // explicit character count per side in [MIN_CONTEXT_RANGE, MAX_CONTEXT_RANGE]
	Line,    // whole line on both sides to '\n'/'\r', capped at LINE_MAX_CONTEXT_RUNES
}

Context_Range :: struct {
	kind:  Context_Range_Kind,
	chars: u16,
}

default_context_range :: proc "contextless" () -> Context_Range {
	return Context_Range{kind = .Chars, chars = DEFAULT_CONTEXT_RANGE}
}

context_range_chars :: proc "contextless" (n: int) -> (Context_Range, bool) {
	if n < MIN_CONTEXT_RANGE || n > MAX_CONTEXT_RANGE {
		return default_context_range(), false
	}
	return Context_Range{kind = .Chars, chars = u16(n)}, true
}

context_range_line :: proc "contextless" () -> Context_Range {
	return Context_Range{kind = .Line}
}

context_range_valid :: proc "contextless" (cr: Context_Range) -> bool {
	switch cr.kind {
	case .Default, .Line:
		return true
	case .Chars:
		return cr.chars >= MIN_CONTEXT_RANGE && cr.chars <= MAX_CONTEXT_RANGE
	}
	return false
}

resolve_context_range :: proc "contextless" (cr: Context_Range) -> Context_Range {
	switch cr.kind {
	case .Default:
		return default_context_range()
	case .Chars:
		if cr.chars >= MIN_CONTEXT_RANGE && cr.chars <= MAX_CONTEXT_RANGE {
			return cr
		}
		return default_context_range()
	case .Line:
		return context_range_line()
	}
	return default_context_range()
}

context_range_is_line :: proc "contextless" (cr: Context_Range) -> bool {
	return cr.kind == .Line
}

context_range_is_legacy_40 :: proc "contextless" (cr: Context_Range) -> bool {
	r := resolve_context_range(cr)
	return r.kind == .Chars && r.chars == LEGACY_CONTEXT_RANGE_40
}

context_range_limit :: proc "contextless" (cr: Context_Range) -> int {
	r := resolve_context_range(cr)
	if r.kind == .Line {
		return LINE_MAX_CONTEXT_RUNES
	}
	return int(r.chars)
}

// Parse a CLI/config context range string: "line" or a whole decimal integer in 1..=200.
parse_context_range :: proc "contextless" (s: string) -> (Context_Range, bool) {
	if s == "line" {
		return context_range_line(), true
	}
	if len(s) == 0 || len(s) > 3 {
		return default_context_range(), false
	}
	if s[0] == '0' {
		return default_context_range(), false
	}
	val := 0
	for i := 0; i < len(s); i += 1 {
		b := s[i]
		if b < '0' || b > '9' {
			return default_context_range(), false
		}
		val = val * 10 + int(b - '0')
	}
	return context_range_chars(val)
}

// True for Unicode Private Use Area code points (BMP, Plane 15, Plane 16).
is_context_pua :: proc(r: rune) -> bool {
	return (r >= 0xE000 && r <= 0xF8FF) ||
		(r >= 0xF0000 && r <= 0xFFFFD) ||
		(r >= 0x100000 && r <= 0x10FFFD)
}

// True for Japanese/ASCII sentence-ending punctuation used to bound right context in numeric mode.
is_context_sentence_end :: proc(r: rune) -> bool {
	return r == '。' || r == '｡' || r == '？' || r == '！' || r == '?' || r == '!'
}

// True for line/paragraph break characters that end surrounding context lines.
is_context_line_break :: proc "contextless" (r: rune) -> bool {
	return r == '\n' || r == '\r' || r == 0x2028 || r == 0x2029
}

// sanitize_left extracts up to `context_range_limit(cr)` runes from the end of the active
// paragraph/line (after the last '\n', '\r', U+2028, or U+2029), drops private-use characters,
// and maps ASCII space to U+3000.
sanitize_left :: proc(left: string, out_runes: []rune, cr: Context_Range = {}) -> int {
	max_keep := min(context_range_limit(cr), LINE_MAX_CONTEXT_RUNES)
	if max_keep <= 0 || len(out_runes) == 0 {
		return 0
	}

	ring: [LINE_MAX_CONTEXT_RUNES]rune
	total := 0
	for r in left {
		if is_context_line_break(r) {
			total = 0
			continue
		}
		if is_context_pua(r) {
			continue
		}
		cr_r := IDEOGRAPHIC_SPACE if r == ' ' else r
		ring[total % max_keep] = cr_r
		total += 1
	}
	count := min(total, min(max_keep, len(out_runes)))
	first := total - count
	for i in 0 ..< count {
		out_runes[i] = ring[(first + i) % max_keep]
	}
	return count
}

// sanitize_right extracts up to `context_range_limit(cr)` runes from the start of `right`.
// In numeric mode (1..=200), stops at the first line break OR sentence-ending punctuation (included).
// In "line" mode, reaches to the line break across sentence punctuation.
// Drops private-use characters and maps ASCII space to U+3000.
sanitize_right :: proc(right: string, out_runes: []rune, cr: Context_Range = {}) -> int {
	limit := min(context_range_limit(cr), len(out_runes))
	stop_sentence := !context_range_is_line(cr)
	n := 0
	for r in right {
		if is_context_line_break(r) {
			break
		}
		if is_context_pua(r) {
			continue
		}
		if n >= limit {
			break
		}
		out_runes[n] = IDEOGRAPHIC_SPACE if r == ' ' else r
		n += 1
		if stop_sentence && is_context_sentence_end(r) {
			break
		}
	}
	return n
}

// True iff the active right-context slice retained by `sanitize_right` contains at
// least one Unicode letter or number (excluding newlines, PUA markers, and punctuation-only text).
has_lexical_right_context :: proc(right: string, cr: Context_Range = {}) -> bool {
	buf: [LINE_MAX_CONTEXT_RUNES]rune
	n := sanitize_right(right, buf[:], cr)
	for r in buf[:n] {
		if unicode.is_letter(r) || unicode.is_number(r) {
			return true
		}
	}
	return false
}

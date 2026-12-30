package model

import "core:unicode"

// Maximum number of sanitized context runes retained on each side of the cursor.
MAX_CONTEXT_RUNES :: 40
IDEOGRAPHIC_SPACE :: rune(0x3000)

// True for Unicode Private Use Area code points (BMP, Plane 15, Plane 16).
is_context_pua :: proc(r: rune) -> bool {
	return (r >= 0xE000 && r <= 0xF8FF) ||
		(r >= 0xF0000 && r <= 0xFFFFD) ||
		(r >= 0x100000 && r <= 0x10FFFD)
}

// True for Japanese/ASCII sentence-ending punctuation used to bound right context.
is_context_sentence_end :: proc(r: rune) -> bool {
	return r == '。' || r == '｡' || r == '？' || r == '！' || r == '?' || r == '!'
}

// sanitize_left extracts up to MAX_CONTEXT_RUNES runes from the end of the active paragraph
// (after the last '\n' or '\r'), drops private-use characters, and maps ASCII space to U+3000.
sanitize_left :: proc(left: string, out_runes: []rune) -> int {
	start := 0
	for i := len(left) - 1; i >= 0; i -= 1 {
		if left[i] == '\n' || left[i] == '\r' {
			start = i + 1
			break
		}
	}
	para := left[start:]

	ring: [MAX_CONTEXT_RUNES]rune
	total := 0
	for r in para {
		if r == '\n' || r == '\r' || is_context_pua(r) {
			continue
		}
		cr := IDEOGRAPHIC_SPACE if r == ' ' else r
		ring[total % MAX_CONTEXT_RUNES] = cr
		total += 1
	}
	count := min(total, min(MAX_CONTEXT_RUNES, len(out_runes)))
	first := total - count
	for i in 0 ..< count {
		out_runes[i] = ring[(first + i) % MAX_CONTEXT_RUNES]
	}
	return count
}

// sanitize_right extracts up to MAX_CONTEXT_RUNES runes from the start of right up to the end
// of the sentence or first '\n'/'\r', drops private-use characters, and maps ASCII space to U+3000.
sanitize_right :: proc(right: string, out_runes: []rune) -> int {
	limit := min(MAX_CONTEXT_RUNES, len(out_runes))
	n := 0
	for r in right {
		if r == '\n' || r == '\r' {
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
		if is_context_sentence_end(r) {
			break
		}
	}
	return n
}

// True iff the active right-context slice retained by `sanitize_right` contains at
// least one Unicode letter or number (excluding newlines, PUA markers, and punctuation-only text).
has_lexical_right_context :: proc(right: string) -> bool {
	buf: [MAX_CONTEXT_RUNES]rune
	n := sanitize_right(right, buf[:])
	for r in buf[:n] {
		if unicode.is_letter(r) || unicode.is_number(r) {
			return true
		}
	}
	return false
}

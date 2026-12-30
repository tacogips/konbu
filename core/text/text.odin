package text

import "raven:spec"

// Maximum supported text size in bytes (1 MiB, design 5.4).
MAX_TEXT_BYTES :: u32(1048576)

// Half-open range [start, start + len).
Range :: struct {
	start: u32,
	len:   u32,
}

// Outcome of shifting a range past a text replacement.
Shift_Result :: struct {
	range:   Range,
	shifted: bool,
	overlap: bool,
}

// UTF-16 code units contributed by a UTF-8 byte:
// 1 for ASCII and 2/3-byte BMP lead bytes, 2 for 4-byte lead bytes, 0 for continuation bytes.
@(private)
@(raven_checked)
lead_units :: proc(b: u8) -> u32 {
	if b < 0x80 {
		return 1
	}
	if b < 0xC0 {
		return 0
	}
	if b < 0xF0 {
		return 1
	}
	return 2
}

// Total UTF-16 code units in `text`.
@(raven_checked)
unit_count :: proc(text: []u8) -> u32 {
	n := u32(len(text))
	units: u32 = 0
	i: u32 = 0
	for i < n {
		spec.decreases(n - i)
		units += lead_units(text[i])
		i += 1
	}
	return units
}

// UTF-16 code-unit offset corresponding to UTF-8 byte offset `byte_off` (clamped to len(text)).
@(raven_checked)
utf16_of_byte :: proc(text: []u8, byte_off: u32) -> u32 {
	n := u32(len(text))
	limit := n
	if byte_off < n {
		limit = byte_off
	}
	units: u32 = 0
	i: u32 = 0
	for i < limit {
		spec.decreases(limit - i)
		units += lead_units(text[i])
		i += 1
	}
	return units
}

// UTF-8 byte offset at or immediately after `u16_off` UTF-16 code units, snapped to a character boundary.
@(raven_checked)
byte_of_utf16 :: proc(text: []u8, u16_off: u32) -> u32 {
	n := u32(len(text))
	units: u32 = 0
	i: u32 = 0
	for i < n {
		spec.decreases(n - i)
		u := lead_units(text[i])
		if u > 0 && units >= u16_off {
			return i
		}
		units += u
		i += 1
	}
	return n
}

// True iff `r` lies within `text` and both endpoints fall on UTF-8 character boundaries.
@(raven_checked)
range_ok :: proc(text: []u8, r: Range) -> bool {
	n := u32(len(text))
	if r.start > n {
		return false
	}
	if r.len > n - r.start {
		return false
	}
	if r.start < n && lead_units(text[r.start]) == 0 {
		return false
	}
	end := r.start + r.len
	if end < n && lead_units(text[end]) == 0 {
		return false
	}
	return true
}

// Shift range `r` after replacing `edit` with `new_len` units.
// Ranges before `edit` stay unchanged; ranges at or after `edit` shift by the length delta;
// overlapping ranges are reported with `overlap = true`.
@(raven_checked)
shift_range :: proc(r: Range, edit: Range, new_len: u32) -> Shift_Result {
	r_end := r.start + r.len
	edit_end := edit.start + edit.len
	if r_end <= edit.start {
		return Shift_Result{range = r, shifted = false, overlap = false}
	}
	if r.start >= edit_end {
		gap := r.start - edit_end
		new_start := edit.start + new_len + gap
		return Shift_Result{
			range   = Range{start = new_start, len = r.len},
			shifted = true,
			overlap = false,
		}
	}
	return Shift_Result{range = r, shifted = false, overlap = true}
}

// Byte length (1 or 3) of a sentence-ending punctuation mark at `pos`, or 0 if none.
// Recognises `。` (U+3002), `！` (U+FF01), `？` (U+FF1F), `｡` (U+FF61), `!`, `?`, and `\n`.
@(raven_checked)
sentence_end :: proc(text: []u8, pos: u32) -> u32 {
	n := u32(len(text))
	if pos >= n {
		return 0
	}
	b0 := text[pos]
	if b0 == 0x21 || b0 == 0x3F || b0 == 0x0A {
		return 1
	}
	if n - pos >= 3 {
		b1 := text[pos + 1]
		b2 := text[pos + 2]
		if b0 == 0xE3 && b1 == 0x80 && b2 == 0x82 {
			return 3
		}
		if b0 == 0xEF && b1 == 0xBC && (b2 == 0x81 || b2 == 0x9F) {
			return 3
		}
		if b0 == 0xEF && b1 == 0xBD && b2 == 0xA1 {
			return 3
		}
	}
	return 0
}

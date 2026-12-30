package dictfile

import "base:runtime"
import "core:unicode/utf8"

// Compact one-byte-per-kana key encoding (design 4.2):
//   U+3041..U+3096 (ぁ..ゖ) -> 1..86
//   U+30FC (ー)              -> 87
//   any other codepoint      -> 255 followed by its UTF-8 bytes (1..4 bytes)
// Zero (0x00) is never produced.
encode_key :: proc(reading: string, buf: []u8) -> (n: int, ok: bool) {
	pos := 0
	for i := 0; i < len(reading); {
		r, w := utf8.decode_rune_in_string(reading[i:])
		if w <= 0 {
			return 0, false
		}
		if r >= 0x3041 && r <= 0x3096 {
			if pos + 1 > len(buf) {
				return 0, false
			}
			buf[pos] = u8(r - 0x3041 + 1)
			pos += 1
		} else if r == 0x30FC {
			if pos + 1 > len(buf) {
				return 0, false
			}
			buf[pos] = 87
			pos += 1
		} else {
			if pos + 1 + w > len(buf) {
				return 0, false
			}
			buf[pos] = 255
			pos += 1
			for k in 0 ..< w {
				buf[pos] = reading[i + k]
				pos += 1
			}
		}
		i += w
	}
	return pos, true
}

// Compute the exact encoded byte length of `reading`.
encoded_key_len :: proc(reading: string) -> int {
	total := 0
	for i := 0; i < len(reading); {
		r, w := utf8.decode_rune_in_string(reading[i:])
		if w <= 0 {
			return total
		}
		if (r >= 0x3041 && r <= 0x3096) || r == 0x30FC {
			total += 1
		} else {
			total += 1 + w
		}
		i += w
	}
	return total
}

// Compute the decoded UTF-8 byte length of compact-encoded key bytes without allocating,
// validating every codepoint and rejecting invalid UTF-8 escapes.
decoded_key_len :: proc(encoded: []u8) -> (n: int, ok: bool) {
	total := 0
	for i := 0; i < len(encoded); {
		b := encoded[i]
		if (b >= 1 && b <= 86) || b == 87 {
			total += 3 // U+3041..U+3096 and U+30FC are all 3-byte UTF-8
			i += 1
		} else if b == 255 {
			if i + 1 >= len(encoded) {
				return 0, false
			}
			r, w := utf8.decode_rune(encoded[i + 1:])
			if w <= 0 || i + 1 + w > len(encoded) || (r == utf8.RUNE_ERROR && w == 1) {
				return 0, false
			}
			total += w
			i += 1 + w
		} else {
			return 0, false
		}
	}
	return total, true
}

// Allocate and return the encoded key bytes. Caller owns the returned slice.
encode_key_alloc :: proc(reading: string, allocator := context.allocator) -> ([]u8, runtime.Allocator_Error) {
	needed := encoded_key_len(reading)
	buf, err := make([]u8, needed, allocator)
	if err != .None {
		return nil, err
	}
	n, ok := encode_key(reading, buf)
	if !ok || n != needed {
		delete(buf, allocator)
		return nil, .Invalid_Argument
	}
	return buf, .None
}

// Decode compact key bytes back into UTF-8. Caller owns the returned string.
decode_key :: proc(encoded: []u8, allocator := context.allocator) -> (string, bool) {
	dec_len, lok := decoded_key_len(encoded)
	if !lok || dec_len > MAX_COMPACT_STR_BYTES {
		return "", false
	}
	res, err := make([]u8, dec_len, allocator)
	if err != .None {
		return "", false
	}
	pos := 0
	for i := 0; i < len(encoded); {
		b := encoded[i]
		if b >= 1 && b <= 86 {
			r := rune(0x3041 + u32(b) - 1)
			enc, w := utf8.encode_rune(r)
			copy(res[pos:pos + w], enc[:w])
			pos += w
			i += 1
		} else if b == 87 {
			enc, w := utf8.encode_rune(0x30FC)
			copy(res[pos:pos + w], enc[:w])
			pos += w
			i += 1
		} else if b == 255 {
			_, w := utf8.decode_rune(encoded[i + 1:])
			copy(res[pos:pos + w], encoded[i + 1:i + 1 + w])
			pos += w
			i += 1 + w
		} else {
			delete(res, allocator)
			return "", false
		}
	}
	return string(res), true
}

// Compact bijective value encoding for konbu.dict v3:
//   U+3041..U+3096 (hiragana, 86) -> 1 byte: 0..85
//   U+30A1..U+30F6 (katakana, 86) -> 1 byte: 86..171
//   U+30FC         (ー, 1)        -> 1 byte: 172
//   U+4E00..U+9FFF (CJK, 20992)   -> 2 bytes: [173 + ((r-0x4E00) >> 8), (r-0x4E00) & 0xFF]
//   any other codepoint           -> 255 followed by its UTF-8 bytes (1..4 bytes)
encode_value :: proc(value: string, buf: []u8) -> (n: int, ok: bool) {
	pos := 0
	for i := 0; i < len(value); {
		r, w := utf8.decode_rune_in_string(value[i:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return 0, false
		}
		if r >= 0x3041 && r <= 0x3096 {
			if pos + 1 > len(buf) do return 0, false
			buf[pos] = u8(r - 0x3041)
			pos += 1
		} else if r >= 0x30A1 && r <= 0x30F6 {
			if pos + 1 > len(buf) do return 0, false
			buf[pos] = u8(86 + (r - 0x30A1))
			pos += 1
		} else if r == 0x30FC {
			if pos + 1 > len(buf) do return 0, false
			buf[pos] = 172
			pos += 1
		} else if r >= 0x4E00 && r <= 0x9FFF {
			if pos + 2 > len(buf) do return 0, false
			d := u32(r - 0x4E00)
			buf[pos] = u8(173 + (d >> 8))
			buf[pos + 1] = u8(d & 0xFF)
			pos += 2
		} else {
			if pos + 1 + w > len(buf) do return 0, false
			buf[pos] = 255
			pos += 1
			for k in 0 ..< w {
				buf[pos] = value[i + k]
				pos += 1
			}
		}
		i += w
	}
	return pos, true
}

// Compute the exact compact-encoded byte length of `value`.
encoded_value_len :: proc(value: string) -> int {
	total := 0
	for i := 0; i < len(value); {
		r, w := utf8.decode_rune_in_string(value[i:])
		if w <= 0 do return total
		if (r >= 0x3041 && r <= 0x3096) || (r >= 0x30A1 && r <= 0x30F6) || r == 0x30FC {
			total += 1
		} else if r >= 0x4E00 && r <= 0x9FFF {
			total += 2
		} else {
			total += 1 + w
		}
		i += w
	}
	return total
}

// Allocate and return compact-encoded value bytes. Caller owns the returned slice.
encode_value_alloc :: proc(value: string, allocator := context.allocator) -> ([]u8, runtime.Allocator_Error) {
	needed := encoded_value_len(value)
	buf, err := make([]u8, needed, allocator)
	if err != .None {
		return nil, err
	}
	n, ok := encode_value(value, buf)
	if !ok || n != needed {
		delete(buf, allocator)
		return nil, .Invalid_Argument
	}
	return buf, .None
}

// Zero-allocation decode of compact value bytes into UTF-8 `buf`.
// Enforces decoded length <= min(len(buf), MAX_COMPACT_STR_BYTES) and valid UTF-8.
decode_value :: proc(encoded: []u8, buf: []u8) -> (n: int, ok: bool) {
	limit := min(len(buf), MAX_COMPACT_STR_BYTES)
	pos := 0
	for i := 0; i < len(encoded); {
		b := encoded[i]
		if b <= 85 {
			r := rune(0x3041 + u32(b))
			enc, w := utf8.encode_rune(r)
			if pos + w > limit do return 0, false
			copy(buf[pos:pos + w], enc[:w])
			pos += w
			i += 1
		} else if b <= 171 {
			r := rune(0x30A1 + u32(b - 86))
			enc, w := utf8.encode_rune(r)
			if pos + w > limit do return 0, false
			copy(buf[pos:pos + w], enc[:w])
			pos += w
			i += 1
		} else if b == 172 {
			enc, w := utf8.encode_rune(0x30FC)
			if pos + w > limit do return 0, false
			copy(buf[pos:pos + w], enc[:w])
			pos += w
			i += 1
		} else if b <= 254 {
			if i + 1 >= len(encoded) do return 0, false
			d := (u32(b - 173) << 8) | u32(encoded[i + 1])
			r := rune(0x4E00 + d)
			enc, w := utf8.encode_rune(r)
			if pos + w > limit do return 0, false
			copy(buf[pos:pos + w], enc[:w])
			pos += w
			i += 2
		} else {
			if i + 1 >= len(encoded) do return 0, false
			r, w := utf8.decode_rune(encoded[i + 1:])
			if w <= 0 || i + 1 + w > len(encoded) || (r == utf8.RUNE_ERROR && w == 1) do return 0, false
			if pos + w > limit do return 0, false
			copy(buf[pos:pos + w], encoded[i + 1:i + 1 + w])
			pos += w
			i += 1 + w
		}
	}
	return pos, true
}

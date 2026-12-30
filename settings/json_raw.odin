package settings

// Lossless RFC 8259 JSON scanner and string encoder for top-level settings objects.
// Unknown member values are preserved as exact raw JSON lexemes so integers outside i64
// range, arbitrary-precision decimals, and nested structures round-trip byte-for-byte.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:unicode/utf16"
import "core:unicode/utf8"

@(private)
MAX_JSON_DEPTH :: 128

@(private)
Raw_Member :: struct {
	key:       string, // owned decoded UTF-8 key
	raw_value: string, // borrowed slice into the source JSON buffer
}

@(private = "file")
is_json_ws :: proc "contextless" (b: u8) -> bool {
	return b == ' ' || b == '\t' || b == '\n' || b == '\r'
}

@(private = "file")
skip_ws :: proc "contextless" (data: []u8, pos: int) -> int {
	p := pos
	for p < len(data) && is_json_ws(data[p]) {
		p += 1
	}
	return p
}

@(private = "file")
hex_val :: proc "contextless" (b: u8) -> (u16, bool) {
	switch b {
	case '0' ..= '9':
		return u16(b - '0'), true
	case 'a' ..= 'f':
		return u16(b - 'a' + 10), true
	case 'A' ..= 'F':
		return u16(b - 'A' + 10), true
	}
	return 0, false
}

@(private = "file")
parse_hex4 :: proc "contextless" (data: []u8, pos: int) -> (u16, bool) {
	if pos + 4 > len(data) {
		return 0, false
	}
	h0, ok0 := hex_val(data[pos])
	h1, ok1 := hex_val(data[pos + 1])
	h2, ok2 := hex_val(data[pos + 2])
	h3, ok3 := hex_val(data[pos + 3])
	if !ok0 || !ok1 || !ok2 || !ok3 {
		return 0, false
	}
	return (h0 << 12) | (h1 << 8) | (h2 << 4) | h3, true
}

@(private = "file")
scan_json_string :: proc(data: []u8, pos: int) -> (end: int, ok: bool) {
	if pos >= len(data) || data[pos] != '"' {
		return pos, false
	}
	p := pos + 1
	for p < len(data) {
		b := data[p]
		if b == '"' {
			return p + 1, true
		}
		if b < 0x20 {
			return p, false
		}
		if b == '\\' {
			p += 1
			if p >= len(data) {
				return p, false
			}
			switch data[p] {
			case '"', '\\', '/', 'b', 'f', 'n', 'r', 't':
				p += 1
			case 'u':
				if _, hok := parse_hex4(data, p + 1); !hok {
					return p, false
				}
				p += 5
			case:
				return p, false
			}
			continue
		}
		if b < 0x80 {
			p += 1
		} else {
			r, w := utf8.decode_rune(data[p:])
			if r == utf8.RUNE_ERROR && w == 1 {
				return p, false
			}
			p += w
		}
	}
	return p, false
}

@(private = "file")
decode_json_string :: proc(tok: []u8, allocator: runtime.Allocator) -> (string, bool) {
	if len(tok) < 2 || tok[0] != '"' || tok[len(tok) - 1] != '"' {
		return "", false
	}
	inner := tok[1 : len(tok) - 1]
	sb, berr := strings.builder_make(0, len(inner), allocator)
	if berr != nil {
		return "", false
	}
	defer strings.builder_destroy(&sb)

	p := 0
	for p < len(inner) {
		b := inner[p]
		if b != '\\' {
			if _, werr := strings.write_byte(&sb, b); werr != nil {
				return "", false
			}
			p += 1
			continue
		}
		p += 1
		if p >= len(inner) {
			return "", false
		}
		switch inner[p] {
		case '"':  _, _ = strings.write_byte(&sb, '"');  p += 1
		case '\\': _, _ = strings.write_byte(&sb, '\\'); p += 1
		case '/':  _, _ = strings.write_byte(&sb, '/');  p += 1
		case 'b':  _, _ = strings.write_byte(&sb, 0x08); p += 1
		case 'f':  _, _ = strings.write_byte(&sb, 0x0C); p += 1
		case 'n':  _, _ = strings.write_byte(&sb, '\n'); p += 1
		case 'r':  _, _ = strings.write_byte(&sb, '\r'); p += 1
		case 't':  _, _ = strings.write_byte(&sb, '\t'); p += 1
		case 'u':
			u1, ok1 := parse_hex4(inner, p + 1)
			if !ok1 {
				return "", false
			}
			p += 5
			r := rune(u1)
			if u1 >= 0xD800 && u1 <= 0xDBFF {
				if p + 6 <= len(inner) && inner[p] == '\\' && inner[p + 1] == 'u' {
					if u2, ok2 := parse_hex4(inner, p + 2); ok2 && u2 >= 0xDC00 && u2 <= 0xDFFF {
						r = utf16.decode_surrogate_pair(rune(u1), rune(u2))
						p += 6
					} else {
						r = utf8.RUNE_ERROR
					}
				} else {
					r = utf8.RUNE_ERROR
				}
			} else if u1 >= 0xDC00 && u1 <= 0xDFFF {
				r = utf8.RUNE_ERROR
			}
			if _, werr := strings.write_rune(&sb, r); werr != nil {
				return "", false
			}
		case:
			return "", false
		}
	}

	out, cerr := strings.clone(strings.to_string(sb), allocator)
	if cerr != nil {
		return "", false
	}
	return out, true
}

@(private = "file")
scan_json_number :: proc(data: []u8, pos: int) -> (end: int, ok: bool) {
	p := pos
	if p < len(data) && data[p] == '-' {
		p += 1
	}
	if p >= len(data) {
		return p, false
	}
	if data[p] == '0' {
		p += 1
	} else if data[p] >= '1' && data[p] <= '9' {
		for p < len(data) && data[p] >= '0' && data[p] <= '9' {
			p += 1
		}
	} else {
		return p, false
	}
	if p < len(data) && data[p] == '.' {
		p += 1
		if p >= len(data) || data[p] < '0' || data[p] > '9' {
			return p, false
		}
		for p < len(data) && data[p] >= '0' && data[p] <= '9' {
			p += 1
		}
	}
	if p < len(data) && (data[p] == 'e' || data[p] == 'E') {
		p += 1
		if p < len(data) && (data[p] == '+' || data[p] == '-') {
			p += 1
		}
		if p >= len(data) || data[p] < '0' || data[p] > '9' {
			return p, false
		}
		for p < len(data) && data[p] >= '0' && data[p] <= '9' {
			p += 1
		}
	}
	return p, true
}

@(private = "file")
scan_json_value :: proc(data: []u8, pos: int, depth: int) -> (end: int, ok: bool) {
	if depth > MAX_JSON_DEPTH {
		return pos, false
	}
	p := skip_ws(data, pos)
	if p >= len(data) {
		return p, false
	}
	switch data[p] {
	case '"':
		return scan_json_string(data, p)
	case '-', '0' ..= '9':
		return scan_json_number(data, p)
	case 't':
		if p + 4 <= len(data) && string(data[p : p + 4]) == "true" {
			return p + 4, true
		}
		return p, false
	case 'f':
		if p + 5 <= len(data) && string(data[p : p + 5]) == "false" {
			return p + 5, true
		}
		return p, false
	case 'n':
		if p + 4 <= len(data) && string(data[p : p + 4]) == "null" {
			return p + 4, true
		}
		return p, false
	case '[':
		p = skip_ws(data, p + 1)
		if p >= len(data) {
			return p, false
		}
		if data[p] == ']' {
			return p + 1, true
		}
		for {
			ve, vok := scan_json_value(data, p, depth + 1)
			if !vok {
				return ve, false
			}
			p = skip_ws(data, ve)
			if p >= len(data) {
				return p, false
			}
			if data[p] == ']' {
				return p + 1, true
			}
			if data[p] != ',' {
				return p, false
			}
			p += 1
		}
	case '{':
		p = skip_ws(data, p + 1)
		if p >= len(data) {
			return p, false
		}
		if data[p] == '}' {
			return p + 1, true
		}
		for {
			p = skip_ws(data, p)
			ke, kok := scan_json_string(data, p)
			if !kok {
				return ke, false
			}
			p = skip_ws(data, ke)
			if p >= len(data) || data[p] != ':' {
				return p, false
			}
			ve, vok := scan_json_value(data, p + 1, depth + 1)
			if !vok {
				return ve, false
			}
			p = skip_ws(data, ve)
			if p >= len(data) {
				return p, false
			}
			if data[p] == '}' {
				return p + 1, true
			}
			if data[p] != ',' {
				return p, false
			}
			p += 1
		}
	}
	return p, false
}

@(private)
destroy_raw_members :: proc(members: ^[dynamic]Raw_Member, allocator: runtime.Allocator) {
	for m in members {
		delete(m.key, allocator)
	}
	delete(members^)
}

// parse_top_level_object parses a strict RFC 8259 top-level JSON object and records
// every member's decoded key and exact raw value bytes (last-wins for duplicate keys).
@(private)
parse_top_level_object :: proc(data: []u8, allocator: runtime.Allocator) -> ([dynamic]Raw_Member, bool) {
	members := make([dynamic]Raw_Member, 0, 8, allocator)
	ok_all := false
	defer if !ok_all {
		destroy_raw_members(&members, allocator)
	}

	p := skip_ws(data, 0)
	if p >= len(data) || data[p] != '{' {
		return nil, false
	}
	p = skip_ws(data, p + 1)
	if p >= len(data) {
		return nil, false
	}
	if data[p] != '}' {
		for {
			p = skip_ws(data, p)
			k_start := p
			k_end, kok := scan_json_string(data, k_start)
			if !kok {
				return nil, false
			}
			key_str, dok := decode_json_string(data[k_start:k_end], allocator)
			if !dok {
				return nil, false
			}

			p = skip_ws(data, k_end)
			if p >= len(data) || data[p] != ':' {
				delete(key_str, allocator)
				return nil, false
			}
			v_start := skip_ws(data, p + 1)
			v_end, vok := scan_json_value(data, v_start, 1)
			if !vok {
				delete(key_str, allocator)
				return nil, false
			}
			raw_val := string(data[v_start:v_end])

			replaced := false
			for i in 0 ..< len(members) {
				if members[i].key == key_str {
					delete(key_str, allocator)
					members[i].raw_value = raw_val
					replaced = true
					break
				}
			}
			if !replaced {
				if _, aerr := append(&members, Raw_Member{key = key_str, raw_value = raw_val}); aerr != nil {
					delete(key_str, allocator)
					return nil, false
				}
			}

			p = skip_ws(data, v_end)
			if p >= len(data) {
				return nil, false
			}
			if data[p] == '}' {
				break
			}
			if data[p] != ',' {
				return nil, false
			}
			p += 1
		}
	}

	p = skip_ws(data, p + 1)
	if p != len(data) {
		return nil, false
	}
	ok_all = true
	return members, true
}

@(private)
parse_bool_raw :: proc "contextless" (raw: string) -> (bool, bool) {
	if raw == "true" {
		return true, true
	}
	if raw == "false" {
		return false, true
	}
	return false, false
}

@(private)
parse_string_raw :: proc(raw: string, allocator: runtime.Allocator) -> (string, bool) {
	bytes := transmute([]u8)raw
	if len(bytes) < 2 || bytes[0] != '"' || bytes[len(bytes) - 1] != '"' {
		return "", false
	}
	return decode_json_string(bytes, allocator)
}

@(private)
write_json_string :: proc(sb: ^strings.Builder, s: string) -> bool {
	if _, err := strings.write_byte(sb, '"'); err != nil {
		return false
	}
	for i := 0; i < len(s); i += 1 {
		b := s[i]
		switch b {
		case '"':
			if _, err := strings.write_string(sb, `\"`); err != nil { return false }
		case '\\':
			if _, err := strings.write_string(sb, `\\`); err != nil { return false }
		case '\b':
			if _, err := strings.write_string(sb, `\b`); err != nil { return false }
		case '\f':
			if _, err := strings.write_string(sb, `\f`); err != nil { return false }
		case '\n':
			if _, err := strings.write_string(sb, `\n`); err != nil { return false }
		case '\r':
			if _, err := strings.write_string(sb, `\r`); err != nil { return false }
		case '\t':
			if _, err := strings.write_string(sb, `\t`); err != nil { return false }
		case:
			if b < 0x20 {
				fmt.sbprintf(sb, "\\u%04x", b)
			} else {
				if _, err := strings.write_byte(sb, b); err != nil { return false }
			}
		}
	}
	if _, err := strings.write_byte(sb, '"'); err != nil {
		return false
	}
	return true
}

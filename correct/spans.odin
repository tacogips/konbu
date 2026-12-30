package correct

import "base:runtime"
import "core:unicode/utf8"
import "konbu:core/text"
import "konbu:model"

Part_Span :: struct {
	byte_start:  u32,
	byte_end:    u32,
	utf16_start: u32,
	utf16_len:   u32,
}

Work_Counters :: struct {
	utf16_bytes_visited: u64,
	left_ctx_runes_read: u64,
}

@(private)
is_whitespace_or_newline :: proc(r: rune) -> bool {
	return r == ' ' || r == '\t' || r == '\n' || r == '\r' || r == 0x3000
}

// Validate UTF-8 and split `selected` into sentence parts using `core/text.sentence_end` (design 10.1).
// Returns rune count and parts with both UTF-8 byte offsets and cumulative UTF-16 code-unit offsets (LT16).
split_sentences :: proc(
	selected: string,
	allocator := context.allocator,
	work: ^Work_Counters = nil,
) -> (parts: [dynamic]Part_Span, rune_count: int, err: Error) {
	raw := transmute([]u8)selected
	if len(raw) > int(text.MAX_TEXT_BYTES) {
		return nil, 0, .Text_Too_Long
	}

	// Validate UTF-8 and count runes up front (also enforcing MAX_SELECTION_RUNES).
	total_runes := 0
	for i := 0; i < len(selected); {
		r, w := utf8.decode_rune_in_string(selected[i:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return nil, 0, .Invalid_Utf8
		}
		total_runes += 1
		if total_runes > MAX_SELECTION_RUNES {
			return nil, total_runes, .Text_Too_Long
		}
		i += w
	}

	out := make([dynamic]Part_Span, 0, 8, allocator)
	published := false
	defer if !published {
		delete(out)
	}

	if len(selected) == 0 {
		published = true
		return out, 0, .None
	}

	append_part :: proc(
		out: ^[dynamic]Part_Span,
		raw: []u8,
		selected: string,
		b_start: u32,
		b_end: u32,
		u16_byte_cursor: ^u32,
		u16_accum: ^u32,
		work: ^Work_Counters,
	) -> Error {
		// Trim leading/trailing ASCII/ideographic whitespace and newlines from the part span.
		s := b_start
		e := b_end
		for s < e {
			r, w := utf8.decode_rune_in_string(selected[s:e])
			if w <= 0 || !is_whitespace_or_newline(r) {
				break
			}
			s += u32(w)
		}
		for e > s {
			r, w := utf8.decode_last_rune_in_string(selected[s:e])
			if w <= 0 || !is_whitespace_or_newline(r) {
				break
			}
			e -= u32(w)
		}
		if s >= e {
			return .None
		}
		// Advance cumulative UTF-16 offset over disjoint spans using core/text.utf16_of_byte (LT16).
		if s > u16_byte_cursor^ {
			gap := s - u16_byte_cursor^
			if work != nil {
				work.utf16_bytes_visited += u64(gap)
			}
			u16_accum^ += text.utf16_of_byte(raw[u16_byte_cursor^:s], gap)
			u16_byte_cursor^ = s
		}
		u16_s := u16_accum^
		span_len := e - s
		if work != nil {
			work.utf16_bytes_visited += u64(span_len)
		}
		u16_len := text.utf16_of_byte(raw[s:e], span_len)
		u16_accum^ += u16_len
		u16_byte_cursor^ = e
		_, aerr := append(out, Part_Span{
			byte_start  = s,
			byte_end    = e,
			utf16_start = u16_s,
			utf16_len   = u16_len,
		})
		if aerr != nil {
			return .Out_Of_Memory
		}
		return .None
	}

	u16_byte_cursor: u32 = 0
	u16_accum: u32 = 0
	part_start: u32 = 0
	pos: u32 = 0
	n := u32(len(raw))
	for pos < n {
		se := text.sentence_end(raw, pos)
		if se > 0 {
			is_nl := (se == 1 && raw[pos] == '\n')
			part_end := pos if is_nl else (pos + se)
			if perr := append_part(&out, raw, selected, part_start, part_end, &u16_byte_cursor, &u16_accum, work); perr != .None {
				return nil, 0, perr
			}
			pos += se
			part_start = pos
			continue
		}
		_, w := utf8.decode_rune_in_string(selected[pos:])
		if w <= 0 {
			return nil, 0, .Invalid_Utf8
		}
		pos += u32(w)
	}
	if part_start < n {
		if perr := append_part(&out, raw, selected, part_start, n, &u16_byte_cursor, &u16_accum, work); perr != .None {
			return nil, 0, perr
		}
	}

	published = true
	return out, total_runes, .None
}

@(private)
build_trimmed_left_context :: proc(
	left_ctx: string,
	sel_prefix: string,
	allocator: runtime.Allocator,
	work: ^Work_Counters = nil,
	context_range: model.Context_Range = {},
) -> (string, runtime.Allocator_Error) {
	// Decode backwards up to `limit` runes or the nearest line/paragraph boundary (\n/\r)
	// so work per part is O(1) rather than scanning from byte 0 (LT16).
	limit := min(model.context_range_limit(context_range), model.LINE_MAX_CONTEXT_RUNES)
	rev: [model.LINE_MAX_CONTEXT_RUNES]rune
	count := 0
	hit_para := false

	scan_back :: proc(s: string, rev: ^[model.LINE_MAX_CONTEXT_RUNES]rune, limit: int, count: ^int, hit_para: ^bool, work: ^Work_Counters) {
		end := len(s)
		for end > 0 && count^ < limit && !hit_para^ {
			r, w := utf8.decode_last_rune_in_string(s[:end])
			if w <= 0 {
				break
			}
			end -= w
			if work != nil {
				work.left_ctx_runes_read += 1
			}
			if r == '\n' || r == '\r' {
				hit_para^ = true
				break
			}
			rev[count^] = r
			count^ += 1
		}
	}

	scan_back(sel_prefix, &rev, limit, &count, &hit_para, work)
	if !hit_para && count < limit {
		scan_back(left_ctx, &rev, limit, &count, &hit_para, work)
	}

	if count == 0 {
		return "", .None
	}
	buf := make([dynamic]u8, 0, count * 3, allocator)
	defer delete(buf)
	for i := count - 1; i >= 0; i -= 1 {
		enc, w := utf8.encode_rune(rev[i])
		_, err := append(&buf, ..enc[:w])
		if err != nil {
			return "", err
		}
	}
	out, aerr := make([]u8, len(buf), allocator)
	if aerr != .None {
		return "", aerr
	}
	copy(out, buf[:])
	return string(out), .None
}

@(private)
build_trimmed_right_context :: proc(
	sel_suffix: string,
	right_ctx: string,
	allocator: runtime.Allocator,
	context_range: model.Context_Range = {},
) -> (string, runtime.Allocator_Error) {
	// Keep up to `limit` runes from the start, stopping at newline and (in numeric mode)
	// at sentence end. In "line" mode, crosses sentence boundaries until '\n'/'\r'.
	limit := min(model.context_range_limit(context_range), model.LINE_MAX_CONTEXT_RUNES)
	stop_sentence := !model.context_range_is_line(context_range)
	buf := make([dynamic]u8, 0, min(limit, 64) * 3, allocator)
	defer delete(buf)
	count := 0
	stopped := false
	feed :: proc(s: string, buf: ^[dynamic]u8, limit: int, stop_sentence: bool, count: ^int, stopped: ^bool) -> runtime.Allocator_Error {
		if stopped^ || count^ >= limit {
			return .None
		}
		raw := transmute([]u8)s
		n := len(raw)
		i := 0
		for i < n && count^ < limit {
			r, w := utf8.decode_rune_in_string(s[i:])
			if w <= 0 {
				break
			}
			if r == '\n' || r == '\r' {
				stopped^ = true
				break
			}
			_, err := append(buf, ..raw[i : i + w])
			if err != nil {
				return err
			}
			count^ += 1
			if stop_sentence {
				se := text.sentence_end(raw, u32(i)) if n <= int(text.MAX_TEXT_BYTES) else u32(0)
				if se > 0 {
					stopped^ = true
					break
				}
			}
			i += w
		}
		return .None
	}
	if err := feed(sel_suffix, &buf, limit, stop_sentence, &count, &stopped); err != .None {
		return "", err
	}
	if err := feed(right_ctx, &buf, limit, stop_sentence, &count, &stopped); err != .None {
		return "", err
	}
	if len(buf) == 0 {
		return "", .None
	}
	out, aerr := make([]u8, len(buf), allocator)
	if aerr != .None {
		return "", aerr
	}
	copy(out, buf[:])
	return string(out), .None
}

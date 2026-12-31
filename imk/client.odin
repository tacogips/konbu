package imk

import "base:runtime"

// 64-bit macOS NSNotFound (NSIntegerMax). Checked at compile time in client_call.m.
NOT_FOUND :: u64(0x7FFF_FFFF_FFFF_FFFF)

// Carbon HIToolbox kTSMDocumentSupportDocumentAccessPropertyTag ('dapy').
TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS :: u32(0x64617079)

// UTF-16 range matching macOS NSRange layout (location, length in UTF-16 code units).
UTF16_Range :: struct {
	location: u64,
	length:   u64,
}

NOT_FOUND_RANGE :: UTF16_Range{
	location = NOT_FOUND,
	length   = NOT_FOUND,
}

// Screen rectangle in Cocoa global coordinates (bottom-left origin, points).
Rect :: struct {
	x: f64,
	y: f64,
	w: f64,
	h: f64,
}

// Raw UTF-16 response from stringFromRange:actualRange:.
// `units` is owned by the allocator passed to `string_from_range`.
String_Result :: struct {
	units:  []u16,
	actual: UTF16_Range,
}

// Procedure table abstracting IMKTextInput calls so real clients and Fake_Client share all rules.
// Every procedure returns `ok = false` if the underlying call raised an exception or failed.
Client :: struct {
	data:              rawptr,
	supports_property: proc(data: rawptr, prop: u32) -> (supported: bool, ok: bool),
	bundle_identifier: proc(data: rawptr, allocator: runtime.Allocator) -> (id: string, ok: bool),
	selected_range:    proc(data: rawptr) -> (r: UTF16_Range, ok: bool),
	marked_range:      proc(data: rawptr) -> (r: UTF16_Range, ok: bool),
	length:            proc(data: rawptr) -> (len_u16: u64, ok: bool),
	string_from_range: proc(data: rawptr, req: UTF16_Range, allocator: runtime.Allocator) -> (res: String_Result, ok: bool),
	insert_text:       proc(data: rawptr, text: string, replacement: UTF16_Range) -> (ok: bool),
	set_marked_text:   proc(data: rawptr, text: string, selection: UTF16_Range, replacement: UTF16_Range) -> (ok: bool),
	set_marked_text_ghost: proc(
		data: rawptr,
		text: string,
		selection: UTF16_Range,
		replacement: UTF16_Range,
		ghost_start_u16: u64,
		ghost_len_u16: u64,
	) -> (ok: bool),
	select_input_mode: proc(data: rawptr, mode_id: string) -> (ok: bool),
	window_level:      proc(data: rawptr) -> (level: i32, ok: bool),
	first_rect:        proc(data: rawptr, req: UTF16_Range) -> (rect: Rect, actual: UTF16_Range, ok: bool),
	first_rect_inline: proc(data: rawptr, req: UTF16_Range, marked_offset: i64) -> (rect: Rect, actual: UTF16_Range, ok: bool),
	marked_loc_offset: i64,
	marked_offset_ctx: rawptr,
	get_marked_offset: proc(ctx: rawptr) -> i64,
	abort_ctx:         rawptr,
	should_abort:      proc(ctx: rawptr) -> bool,
}

// Active InputMethodKit markedRange location offset (raw_mr.location - real_mr.location).
client_marked_offset :: proc(c: ^Client) -> i64 {
	if c == nil {
		return 0
	}
	if c.get_marked_offset != nil {
		return c.get_marked_offset(c.marked_offset_ctx)
	}
	return c.marked_loc_offset
}

// Adjust a raw IMK markedRange into true document coordinates using `offset` (raw - real).
adjust_marked_range :: proc(raw: UTF16_Range, offset: i64) -> (r: UTF16_Range, ok: bool) {
	if !range_valid(raw) || raw.length == 0 || offset == 0 {
		return raw, true
	}
	if offset > 0 {
		off := u64(offset)
		if raw.location < off {
			return NOT_FOUND_RANGE, false
		}
		adj := UTF16_Range{location = raw.location - off, length = raw.length}
		return adj, range_valid(adj)
	}
	off := u64(-(offset + 1)) + 1
	if raw.location > (NOT_FOUND - 1) - off {
		return NOT_FOUND_RANGE, false
	}
	adj := UTF16_Range{location = raw.location + off, length = raw.length}
	return adj, range_valid(adj)
}

// Query Client.marked_range and apply any active InputMethodKit markedRange offset.
client_marked_range :: proc(c: ^Client) -> (r: UTF16_Range, ok: bool) {
	if client_aborted(c) || c.marked_range == nil {
		return NOT_FOUND_RANGE, false
	}
	raw, rok := c.marked_range(c.data)
	if client_aborted(c) || !rok {
		return NOT_FOUND_RANGE, false
	}
	return adjust_marked_range(raw, client_marked_offset(c))
}

// Query Client.first_rect, forwarding any active markedRange offset for inline anchor lookup.
client_first_rect :: proc(c: ^Client, req: UTF16_Range) -> (rect: Rect, actual: UTF16_Range, ok: bool) {
	if client_aborted(c) {
		return {}, NOT_FOUND_RANGE, false
	}
	if c.first_rect_inline != nil {
		return c.first_rect_inline(c.data, req, client_marked_offset(c))
	}
	if c.first_rect == nil {
		return {}, NOT_FOUND_RANGE, false
	}
	return c.first_rect(c.data, req)
}

// True iff the client is nil or its owning session was closed during an in-flight callback (LL2).
client_aborted :: proc(c: ^Client) -> bool {
	return c == nil || (c.should_abort != nil && c.should_abort(c.abort_ctx))
}

// True iff both fields are valid (not NOT_FOUND) and location + length does not overflow.
range_valid :: proc(r: UTF16_Range) -> bool {
	if r.location >= NOT_FOUND || r.length >= NOT_FOUND {
		return false
	}
	return r.length <= (NOT_FOUND - 1) - r.location
}

// Free the UTF-16 buffer owned by a String_Result; safe on zero or already destroyed values.
destroy_string_result :: proc(r: ^String_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	if r.units != nil {
		delete(r.units, allocator)
		r.units = nil
	}
	r.actual = NOT_FOUND_RANGE
}

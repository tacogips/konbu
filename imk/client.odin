package imk

import "base:runtime"

// 64-bit macOS NSNotFound (NSIntegerMax). Checked at compile time in client_call.m.
NOT_FOUND :: u64(0x7FFF_FFFF_FFFF_FFFF)

// Carbon HIToolbox kTSMDocumentSupportDocumentAccessPropertyTag ('dapy').
TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS :: u32(0x64617079)

// Maximum Unicode scalar values (characters) returned per side for context (design 10.4).
CONTEXT_MAX_CHARS :: 40

// Initial UTF-16 code-unit window requested on each side of the cursor for context (design 10.4).
CONTEXT_UTF16_UNITS :: u32(CONTEXT_MAX_CHARS)

// Maximum UTF-16 code units requested per side when supplementary characters are present (2 * 40).
CONTEXT_MAX_UTF16_UNITS :: u32(CONTEXT_MAX_CHARS * 2)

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
	string_from_range: proc(data: rawptr, req: UTF16_Range, allocator: runtime.Allocator) -> (res: String_Result, ok: bool),
	insert_text:       proc(data: rawptr, text: string, replacement: UTF16_Range) -> (ok: bool),
	set_marked_text:   proc(data: rawptr, text: string, selection: UTF16_Range, replacement: UTF16_Range) -> (ok: bool),
	window_level:      proc(data: rawptr) -> (level: i32, ok: bool),
	first_rect:        proc(data: rawptr, req: UTF16_Range) -> (rect: Rect, actual: UTF16_Range, ok: bool),
	abort_ctx:         rawptr,
	should_abort:      proc(ctx: rawptr) -> bool,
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

#+build darwin
package imk

import "base:runtime"
import "core:c"
import "core:strings"

foreign import foundation_lib "system:Foundation.framework"

@(private = "file", default_calling_convention = "c")
foreign foundation_lib {
	NSDefaultRunLoopMode: rawptr
}

@(private = "file", default_calling_convention = "c")
foreign {
	konbu_client_supports_property :: proc(client: rawptr, prop: u32, out_supported: ^bool) -> bool ---
	konbu_client_bundle_identifier :: proc(client: rawptr, out_utf8: ^[^]u8, out_len: ^c.size_t) -> bool ---
	konbu_client_selected_range :: proc(client: rawptr, out_loc: ^u64, out_len: ^u64) -> bool ---
	konbu_client_marked_range :: proc(client: rawptr, out_loc: ^u64, out_len: ^u64) -> bool ---
	konbu_client_length :: proc(client: rawptr, out_len: ^u64) -> bool ---
	konbu_client_string_from_range :: proc(
		client: rawptr,
		loc: u64,
		len: u64,
		out_actual_loc: ^u64,
		out_actual_len: ^u64,
		out_units: ^[^]u16,
		out_unit_len: ^c.size_t,
	) -> bool ---
	konbu_client_insert_text :: proc(
		client: rawptr,
		utf8: [^]u8,
		utf8_len: c.size_t,
		rep_loc: u64,
		rep_len: u64,
	) -> bool ---
	konbu_client_set_marked_text :: proc(
		client: rawptr,
		utf8: [^]u8,
		utf8_len: c.size_t,
		sel_loc: u64,
		sel_len: u64,
		rep_loc: u64,
		rep_len: u64,
	) -> bool ---
	konbu_client_select_input_mode :: proc(
		client: rawptr,
		utf8: [^]u8,
		utf8_len: c.size_t,
	) -> bool ---
	konbu_current_input_source_id :: proc(
		out_utf8: [^]u8,
		cap: c.size_t,
		out_len: ^c.size_t,
	) -> bool ---
	konbu_client_window_level :: proc(client: rawptr, out_level: ^i32) -> bool ---
	konbu_client_first_rect :: proc(
		client: rawptr,
		loc: u64,
		len: u64,
		marked_offset: i64,
		has_known_marked: bool,
		known_marked_loc: u64,
		known_marked_len: u64,
		out_actual_loc: ^u64,
		out_actual_len: ^u64,
		out_x: ^f64,
		out_y: ^f64,
		out_w: ^f64,
		out_h: ^f64,
	) -> bool ---
	konbu_client_first_rect_char :: proc(
		client: rawptr,
		loc: u64,
		len: u64,
		out_actual_loc: ^u64,
		out_actual_len: ^u64,
		out_x: ^f64,
		out_y: ^f64,
		out_w: ^f64,
		out_h: ^f64,
	) -> bool ---
	konbu_client_free :: proc(ptr: rawptr) ---
	konbu_sdk_input_mode_property_tag :: proc() -> c.long ---
}

// Return the macOS Carbon SDK kTextServiceInputModePropertyTag value directly from TextServices.h.
sdk_input_mode_property_tag :: proc() -> c.long {
	return konbu_sdk_input_mode_property_tag()
}

// Wrap a live Objective-C IMKTextInput object behind the Client procedure table.
// `client_obj` is borrowed for the lifetime of the returned table (never retained or stored globally).
objc_client :: proc(client_obj: rawptr) -> Client {
	// Anchor Foundation.framework linkage for client_call.m.
	_ = NSDefaultRunLoopMode
	return Client{
		data              = client_obj,
		supports_property = objc_supports_property,
		bundle_identifier = objc_bundle_identifier,
		selected_range    = objc_selected_range,
		marked_range      = objc_marked_range,
		length            = objc_length,
		string_from_range = objc_string_from_range,
		insert_text       = objc_insert_text,
		set_marked_text   = objc_set_marked_text,
		select_input_mode = objc_select_input_mode,
		window_level      = objc_window_level,
		first_rect        = objc_first_rect,
		first_rect_inline = objc_first_rect_inline,
		first_rect_char   = objc_first_rect_char,
	}
}

@(private = "file")
objc_supports_property :: proc(data: rawptr, prop: u32) -> (supported: bool, ok: bool) {
	if data == nil {
		return false, false
	}
	s := false
	if !konbu_client_supports_property(data, prop, &s) {
		return false, false
	}
	return s, true
}

@(private = "file")
objc_bundle_identifier :: proc(data: rawptr, allocator: runtime.Allocator) -> (id: string, ok: bool) {
	if data == nil {
		return "", false
	}
	raw: [^]u8 = nil
	n: c.size_t = 0
	if !konbu_client_bundle_identifier(data, &raw, &n) {
		return "", false
	}
	defer if raw != nil {
		konbu_client_free(raw)
	}
	if raw == nil || n == 0 {
		return "", true
	}
	cloned, err := strings.clone_from_bytes(raw[:int(n)], allocator)
	if err != .None {
		return "", false
	}
	return cloned, true
}

@(private = "file")
objc_selected_range :: proc(data: rawptr) -> (r: UTF16_Range, ok: bool) {
	if data == nil {
		return NOT_FOUND_RANGE, false
	}
	loc: u64 = NOT_FOUND
	length: u64 = NOT_FOUND
	if !konbu_client_selected_range(data, &loc, &length) {
		return NOT_FOUND_RANGE, false
	}
	return UTF16_Range{location = loc, length = length}, true
}

@(private = "file")
objc_marked_range :: proc(data: rawptr) -> (r: UTF16_Range, ok: bool) {
	if data == nil {
		return NOT_FOUND_RANGE, false
	}
	loc: u64 = NOT_FOUND
	length: u64 = NOT_FOUND
	if !konbu_client_marked_range(data, &loc, &length) {
		return NOT_FOUND_RANGE, false
	}
	return UTF16_Range{location = loc, length = length}, true
}

@(private = "file")
objc_length :: proc(data: rawptr) -> (len_u16: u64, ok: bool) {
	if data == nil {
		return NOT_FOUND, false
	}
	n: u64 = NOT_FOUND
	if !konbu_client_length(data, &n) {
		return NOT_FOUND, false
	}
	return n, true
}

@(private = "file")
objc_string_from_range :: proc(
	data: rawptr,
	req: UTF16_Range,
	allocator: runtime.Allocator,
) -> (res: String_Result, ok: bool) {
	if data == nil {
		return String_Result{actual = NOT_FOUND_RANGE}, false
	}
	act_loc: u64 = NOT_FOUND
	act_len: u64 = NOT_FOUND
	raw: [^]u16 = nil
	n: c.size_t = 0
	if !konbu_client_string_from_range(data, req.location, req.length, &act_loc, &act_len, &raw, &n) {
		return String_Result{actual = NOT_FOUND_RANGE}, false
	}
	defer if raw != nil {
		konbu_client_free(raw)
	}
	units: []u16
	if raw != nil && n > 0 {
		alloc_err: runtime.Allocator_Error
		units, alloc_err = make([]u16, int(n), allocator)
		if alloc_err != .None {
			return String_Result{actual = NOT_FOUND_RANGE}, false
		}
		copy(units, raw[:int(n)])
	}
	return String_Result{
		units  = units,
		actual = UTF16_Range{location = act_loc, length = act_len},
	}, true
}

@(private = "file")
objc_insert_text :: proc(data: rawptr, s: string, replacement: UTF16_Range) -> (ok: bool) {
	if data == nil {
		return false
	}
	return konbu_client_insert_text(data, raw_data(s), c.size_t(len(s)), replacement.location, replacement.length)
}

@(private = "file")
objc_set_marked_text :: proc(
	data: rawptr,
	s: string,
	selection: UTF16_Range,
	replacement: UTF16_Range,
) -> (ok: bool) {
	if data == nil {
		return false
	}
	return konbu_client_set_marked_text(
		data,
		raw_data(s),
		c.size_t(len(s)),
		selection.location,
		selection.length,
		replacement.location,
		replacement.length,
	)
}

@(private = "file")
objc_select_input_mode :: proc(data: rawptr, mode_id: string) -> (ok: bool) {
	if data == nil || len(mode_id) == 0 {
		return false
	}
	return konbu_client_select_input_mode(data, raw_data(mode_id), c.size_t(len(mode_id)))
}

@(private = "package")
darwin_current_input_source_id :: proc(buf: []u8) -> (id: string, ok: bool) {
	if len(buf) == 0 {
		return "", false
	}
	n: c.size_t = 0
	if !konbu_current_input_source_id(raw_data(buf), c.size_t(len(buf)), &n) {
		return "", false
	}
	if n == 0 || int(n) > len(buf) {
		return "", false
	}
	return string(buf[:int(n)]), true
}

@(private = "file")
objc_window_level :: proc(data: rawptr) -> (level: i32, ok: bool) {
	if data == nil {
		return 0, false
	}
	lvl: i32 = 0
	if !konbu_client_window_level(data, &lvl) {
		return 0, false
	}
	return lvl, true
}

@(private = "file")
objc_first_rect_inline :: proc(
	data: rawptr,
	req: UTF16_Range,
	marked_offset: i64,
	has_known_marked: bool,
	known_marked: UTF16_Range,
) -> (rect: Rect, actual: UTF16_Range, ok: bool) {
	if data == nil {
		return {}, NOT_FOUND_RANGE, false
	}
	act_loc: u64 = NOT_FOUND
	act_len: u64 = NOT_FOUND
	x, y, w, h: f64
	if !konbu_client_first_rect(
		data,
		req.location,
		req.length,
		marked_offset,
		has_known_marked,
		known_marked.location,
		known_marked.length,
		&act_loc,
		&act_len,
		&x,
		&y,
		&w,
		&h,
	) {
		return {}, NOT_FOUND_RANGE, false
	}
	return Rect{x = x, y = y, w = w, h = h}, UTF16_Range{location = act_loc, length = act_len}, true
}

@(private = "file")
objc_first_rect :: proc(data: rawptr, req: UTF16_Range) -> (rect: Rect, actual: UTF16_Range, ok: bool) {
	return objc_first_rect_inline(data, req, 0, false, NOT_FOUND_RANGE)
}

@(private = "file")
objc_first_rect_char :: proc(data: rawptr, req: UTF16_Range) -> (rect: Rect, actual: UTF16_Range, ok: bool) {
	if data == nil {
		return {}, NOT_FOUND_RANGE, false
	}
	act_loc: u64 = NOT_FOUND
	act_len: u64 = NOT_FOUND
	x, y, w, h: f64
	if !konbu_client_first_rect_char(
		data,
		req.location,
		req.length,
		&act_loc,
		&act_len,
		&x,
		&y,
		&w,
		&h,
	) {
		return {}, NOT_FOUND_RANGE, false
	}
	return Rect{x = x, y = y, w = w, h = h}, UTF16_Range{location = act_loc, length = act_len}, true
}

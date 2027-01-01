package imk

import "base:runtime"
import "core:strings"
import "core:unicode/utf16"
import "core:unicode/utf8"
import "konbu:core/text"

// How Fake_Client reacts when a UTF-16 range endpoint falls in the middle of a surrogate pair.
Surrogate_Mode :: enum u8 {
	Expand,      // expand actualRange by 1 UTF-16 unit to include the whole pair (Cocoa-like)
	Shrink,      // shrink actualRange by 1 UTF-16 unit to drop the split pair
	Broken_Half, // return raw UTF-16 slice containing the unpaired half surrogate
}

// Which Fake_Client operation triggers an optional `mutate_before_call` hook.
Fake_Op :: enum u8 {
	None,
	String_From_Range,
	Insert_Text,
	Set_Marked_Text,
}

// Which Client method is currently executing on a Fake_Client (used by `on_client_call`
// to simulate macOS InputMethodKit pumping the run loop and delivering re-entrant events).
Fake_Call_Kind :: enum u8 {
	Supports_Property,
	Bundle_Identifier,
	Selected_Range,
	Marked_Range,
	Length,
	String_From_Range,
	Insert_Text,
	Set_Marked_Text,
	Select_Input_Mode,
	Window_Level,
	First_Rect,
}

Fake_Client_Config :: struct {
	bundle_id:                  string,
	no_document_access:                bool,        // supportsProperty returns false and selectedRange returns NOT_FOUND
	selected_range_not_found:          bool,        // supportsProperty returns true but selectedRange returns NOT_FOUND
	fixed_selected_range_while_marked: bool,        // while composing (has_marked), selectedRange returns `fixed_selected_range`
	fixed_selected_range:              UTF16_Range, // range returned by selectedRange when `fixed_selected_range_while_marked` is set
	ignore_replacement_range:          bool,        // insertText and setMarkedText ignore replacementRange and use cursor/marked
	shorter_range_limit:        u32,  // if > 0, cap stringFromRange to at most this many UTF-16 units
	shorter_keep_tail:          bool, // when capping left-side reads, keep the suffix closest to the cursor
	throw_past_end:             bool, // stringFromRange returns false (exception) when req extends past doc end
	throw_on_string_from_range: bool, // stringFromRange always returns false (unreadable text)
	throw_on_insert:            bool, // insertText fails before mutating on every call
	throw_on_insert_count:      int,  // if > 0, insertText fails before mutating and decrements this count
	throw_after_insert:         bool, // insertText mutates document first, then returns false (post-mutation exception)
	throw_after_insert_count:   int,  // if > 0, insertText mutates first, decrements count, then returns false
	throw_on_set_marked:        bool,
	throw_on_select_input_mode: bool,
	on_select_input_mode:       proc(fc: ^Fake_Client, mode_id: string),
	throw_on_bundle_id:         bool,
	throw_on_marked_range:      bool,
	marked_range_always_empty:  bool, // markedRange always returns NOT_FOUND_RANGE even while marked text exists
	marked_range_always_zero:   bool, // markedRange always returns {0, 0} even while marked text exists
	marked_range_wrong_len:     bool, // markedRange returns a wrong non-zero length (1 when actual != 1, else 2)
	throw_on_length:            bool,
	throw_on_first_rect:        bool,
	on_first_rect:              proc(fc: ^Fake_Client, req: UTF16_Range) -> (rect: Rect, actual: UTF16_Range, ok: bool),
	imk_range_mode:             bool, // simulate macOS InputMethodKit markedRange/selectedRange reporting after replacing setMarkedText
	unwritten_actual_range:     bool, // leave actualRange as NOT_FOUND_RANGE
	unwritten_left_only:        bool, // leave actualRange unwritten only when req ends at or before selection start
	unwritten_right_only:       bool, // leave actualRange unwritten only when req starts at or after selection end
	surrogate_mode:             Surrogate_Mode,
	mutate_before_call:         proc(fc: ^Fake_Client),
	mutate_on_op:               Fake_Op,
	mutate_at_call:             int,  // 1-indexed call number for `mutate_on_op`
	on_client_call:             proc(fc: ^Fake_Client, kind: Fake_Call_Kind, user: rawptr),
	on_client_call_user:        rawptr,
}

// In-memory UTF-8 text buffer implementing Client for deterministic scenario tests (design 12).
// All UTF-8 <-> UTF-16 offset conversions go exclusively through core/text.
Fake_Client :: struct {
	allocator:            runtime.Allocator,
	buf:                  [dynamic]u8,
	sel_start_u16:        u32,
	sel_len_u16:          u32,
	has_marked:           bool,
	marked_start_u16:     u32,
	marked_len_u16:       u32,
	imk_marked_offset:    i64,  // raw markedRange.location - marked_start_u16 in imk_range_mode
	window_level:         i32,
	first_rect:           Rect,
	last_first_rect_req:  UTF16_Range,
	config:               Fake_Client_Config,

	supports_prop_calls:     int,
	bundle_id_calls:         int,
	selected_range_calls:    int,
	marked_range_calls:      int,
	length_calls:            int,
	string_from_calls:       int,
	insert_text_calls:       int,
	set_marked_calls:        int,
	select_input_mode_calls: int,
	window_level_calls:      int,
	first_rect_calls:        int,
	in_client_call_hook:     bool,
	last_selected_mode_buf:  [128]u8,
	last_selected_mode_len:  int,
}

// Initialize a Fake_Client with `initial_text` and cursor at the end of the text.
fake_client_init :: proc(
	fc: ^Fake_Client,
	initial_text: string,
	config := Fake_Client_Config{},
	allocator := context.allocator,
) -> bool {
	if fc == nil || len(initial_text) > int(text.MAX_TEXT_BYTES) {
		return false
	}
	fc^ = Fake_Client{
		allocator = allocator,
		config    = config,
	}
	buf, err := make([dynamic]u8, 0, len(initial_text), allocator)
	if err != .None {
		return false
	}
	if len(initial_text) > 0 {
		n, append_err := append(&buf, ..transmute([]u8)initial_text)
		if append_err != .None || n != len(initial_text) {
			delete(buf)
			return false
		}
	}
	fc.buf = buf
	fc.sel_start_u16 = text.unit_count(fc.buf[:])
	fc.sel_len_u16 = 0
	return true
}

// Release all memory owned by Fake_Client; safe on zero or already destroyed values.
fake_client_destroy :: proc(fc: ^Fake_Client) {
	if fc == nil {
		return
	}
	delete(fc.buf)
	fc.buf = nil
	fc.has_marked = false
	fc.marked_start_u16 = 0
	fc.marked_len_u16 = 0
	fc.imk_marked_offset = 0
	fc.sel_start_u16 = 0
	fc.sel_len_u16 = 0
	fc.last_first_rect_req = NOT_FOUND_RANGE
}

// Return a Client procedure table backed by `fc`. `fc` must outlive the returned table.
fake_client_table :: proc(fc: ^Fake_Client) -> Client {
	return Client{
		data              = fc,
		supports_property = fake_supports_property,
		bundle_identifier = fake_bundle_identifier,
		selected_range    = fake_selected_range,
		marked_range      = fake_marked_range,
		length            = fake_length,
		string_from_range = fake_string_from_range,
		insert_text       = fake_insert_text,
		set_marked_text   = fake_set_marked_text,
		select_input_mode = fake_select_input_mode,
		window_level      = fake_window_level,
		first_rect        = fake_first_rect,
	}
}

// Borrowed view of the current UTF-8 document text. Valid until the next mutation or destroy.
fake_client_text :: proc(fc: ^Fake_Client) -> string {
	if fc == nil || len(fc.buf) == 0 {
		return ""
	}
	return string(fc.buf[:])
}

// Place a collapsed cursor at UTF-8 byte offset `byte_off` (converted through core/text).
fake_client_set_cursor_byte :: proc(fc: ^Fake_Client, byte_off: u32) {
	if fc == nil {
		return
	}
	fc.sel_start_u16 = text.utf16_of_byte(fc.buf[:], byte_off)
	fc.sel_len_u16 = 0
}

// Set selection from UTF-8 byte span [start_byte, start_byte + len_byte) via core/text.
fake_client_set_selection_bytes :: proc(fc: ^Fake_Client, start_byte: u32, len_byte: u32) {
	if fc == nil {
		return
	}
	u0 := text.utf16_of_byte(fc.buf[:], start_byte)
	end_byte := start_byte + len_byte
	if end_byte < start_byte {
		end_byte = u32(len(fc.buf))
	}
	u1 := text.utf16_of_byte(fc.buf[:], end_byte)
	fc.sel_start_u16 = u0
	fc.sel_len_u16 = u1 >= u0 ? u1 - u0 : 0
}

// Place a collapsed cursor at UTF-16 offset `u16_off` (clamped to document length).
fake_client_set_cursor_u16 :: proc(fc: ^Fake_Client, u16_off: u32) {
	if fc == nil {
		return
	}
	doc_u16 := text.unit_count(fc.buf[:])
	fc.sel_start_u16 = min(u16_off, doc_u16)
	fc.sel_len_u16 = 0
}

// Set selection from UTF-16 span [start_u16, start_u16 + len_u16) (clamped to document length).
fake_client_set_selection_u16 :: proc(fc: ^Fake_Client, start_u16: u32, len_u16: u32) {
	if fc == nil {
		return
	}
	doc_u16 := text.unit_count(fc.buf[:])
	s := min(start_u16, doc_u16)
	l := min(len_u16, doc_u16 - s)
	fc.sel_start_u16 = s
	fc.sel_len_u16 = l
}

// Simulate a real NSTextView receiving a passed-on key that inserts `text_utf8` (e.g. "\t" or
// multi-scalar text): if marked text is active, the inserted text replaces the entire marked
// range; otherwise it replaces the current selection.
fake_client_apply_passed_key :: proc(fc: ^Fake_Client, text_utf8: string) -> bool {
	if fc == nil {
		return false
	}
	if len(text_utf8) == 0 {
		return true
	}
	new_u16, len_ok := utf16_len_of_utf8(text_utf8)
	if !len_ok {
		return false
	}
	target_start, target_end := fake_resolve_edit_range(fc, NOT_FOUND_RANGE)
	b0 := text.byte_of_utf16(fc.buf[:], target_start)
	b1 := text.byte_of_utf16(fc.buf[:], target_end)
	if !fake_splice_bytes(fc, int(b0), int(b1), text_utf8) {
		return false
	}
	fc.has_marked = false
	fc.marked_start_u16 = 0
	fc.marked_len_u16 = 0
	fc.imk_marked_offset = 0
	fc.sel_start_u16 = target_start + new_u16
	fc.sel_len_u16 = 0
	return true
}

// Simulate clicking outside the marked range in a real NSTextView (h14.log/h15.log case 4):
// the client keeps whatever was in its marked text as plain document text, clears the marked
// range, moves the cursor to `u16_off`, and then invokes `commitComposition:` via `on_commit`.
fake_client_click_outside :: proc(
	fc: ^Fake_Client,
	u16_off: u32,
	on_commit: proc(ctx: rawptr) = nil,
	ctx: rawptr = nil,
) {
	if fc == nil {
		return
	}
	doc_u16 := text.unit_count(fc.buf[:])
	fc.has_marked = false
	fc.marked_start_u16 = 0
	fc.marked_len_u16 = 0
	fc.imk_marked_offset = 0
	fc.sel_start_u16 = min(u16_off, doc_u16)
	fc.sel_len_u16 = 0
	if on_commit != nil {
		on_commit(ctx)
	}
}

// Simulate clicking inside an active marked range in a real NSTextView (h14.log case 5):
// keeps the marked range intact and moves the collapsed selection inside it.
fake_client_click_inside :: proc(fc: ^Fake_Client, u16_off: u32) {
	if fc == nil || !fc.has_marked {
		return
	}
	lo := fc.marked_start_u16
	hi := fc.marked_start_u16 + fc.marked_len_u16
	fc.sel_start_u16 = clamp(u16_off, lo, hi)
	fc.sel_len_u16 = 0
}

// Simulate an external app mutation replacing UTF-8 byte span [start_byte, start_byte + len_byte)
// with `replacement`. Shifts cursor if it was at or after the edit.
fake_client_replace_external_bytes :: proc(
	fc: ^Fake_Client,
	start_byte: u32,
	len_byte: u32,
	replacement: string,
) -> bool {
	if fc == nil {
		return false
	}
	if !text.range_ok(fc.buf[:], text.Range{start = start_byte, len = len_byte}) {
		return false
	}
	edit_u0 := text.utf16_of_byte(fc.buf[:], start_byte)
	edit_u1 := text.utf16_of_byte(fc.buf[:], start_byte + len_byte)
	edit_u16 := text.Range{start = edit_u0, len = edit_u1 - edit_u0}
	new_u16, ok := utf16_len_of_utf8(replacement)
	if !ok {
		return false
	}
	if !fake_splice_bytes(fc, int(start_byte), int(start_byte + len_byte), replacement) {
		return false
	}
	shifted := text.shift_range(
		text.Range{start = fc.sel_start_u16, len = fc.sel_len_u16},
		edit_u16,
		new_u16,
	)
	if shifted.overlap {
		fc.sel_start_u16 = edit_u0 + new_u16
		fc.sel_len_u16 = 0
	} else {
		fc.sel_start_u16 = shifted.range.start
		fc.sel_len_u16 = shifted.range.len
	}
	return true
}

// Total number of IMKTextInput calls received by `fc`.
fake_client_total_calls :: proc(fc: ^Fake_Client) -> int {
	if fc == nil {
		return 0
	}
	return fc.supports_prop_calls +
		fc.bundle_id_calls +
		fc.selected_range_calls +
		fc.marked_range_calls +
		fc.length_calls +
		fc.string_from_calls +
		fc.insert_text_calls +
		fc.set_marked_calls +
		fc.select_input_mode_calls +
		fc.window_level_calls +
		fc.first_rect_calls
}

// Reset all per-method call counters on `fc`.
fake_client_reset_call_counts :: proc(fc: ^Fake_Client) {
	if fc == nil {
		return
	}
	fc.supports_prop_calls = 0
	fc.bundle_id_calls = 0
	fc.selected_range_calls = 0
	fc.marked_range_calls = 0
	fc.length_calls = 0
	fc.string_from_calls = 0
	fc.insert_text_calls = 0
	fc.set_marked_calls = 0
	fc.select_input_mode_calls = 0
	fc.window_level_calls = 0
	fc.first_rect_calls = 0
}

@(private = "file")
fake_fire_client_call_hook :: proc(fc: ^Fake_Client, kind: Fake_Call_Kind) {
	if fc == nil || fc.config.on_client_call == nil || fc.in_client_call_hook {
		return
	}
	fc.in_client_call_hook = true
	defer fc.in_client_call_hook = false
	fc.config.on_client_call(fc, kind, fc.config.on_client_call_user)
}

@(private = "file")
fake_maybe_mutate :: proc(fc: ^Fake_Client, op: Fake_Op, call_num: int) {
	if fc.config.mutate_before_call != nil &&
		fc.config.mutate_on_op == op &&
		fc.config.mutate_at_call == call_num {
		fc.config.mutate_before_call(fc)
	}
}

@(private = "file")
fake_supports_property :: proc(data: rawptr, prop: u32) -> (supported: bool, ok: bool) {
	fc := (^Fake_Client)(data)
	if fc == nil {
		return false, false
	}
	fc.supports_prop_calls += 1
	fake_fire_client_call_hook(fc, .Supports_Property)
	if prop == TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS {
		return !fc.config.no_document_access, true
	}
	return false, true
}

@(private = "file")
fake_bundle_identifier :: proc(data: rawptr, allocator: runtime.Allocator) -> (id: string, ok: bool) {
	fc := (^Fake_Client)(data)
	if fc == nil {
		return "", false
	}
	fc.bundle_id_calls += 1
	fake_fire_client_call_hook(fc, .Bundle_Identifier)
	if fc.config.throw_on_bundle_id {
		return "", false
	}
	if len(fc.config.bundle_id) == 0 {
		return "", true
	}
	cloned, err := strings.clone(fc.config.bundle_id, allocator)
	if err != .None {
		return "", false
	}
	return cloned, true
}

@(private = "file")
fake_selected_range :: proc(data: rawptr) -> (r: UTF16_Range, ok: bool) {
	fc := (^Fake_Client)(data)
	if fc == nil {
		return NOT_FOUND_RANGE, false
	}
	fc.selected_range_calls += 1
	fake_fire_client_call_hook(fc, .Selected_Range)
	if fc.config.no_document_access || fc.config.selected_range_not_found {
		return NOT_FOUND_RANGE, true
	}
	if fc.has_marked && fc.config.fixed_selected_range_while_marked {
		return fc.config.fixed_selected_range, true
	}
	return UTF16_Range{location = u64(fc.sel_start_u16), length = u64(fc.sel_len_u16)}, true
}

@(private = "file")
fake_marked_range :: proc(data: rawptr) -> (r: UTF16_Range, ok: bool) {
	fc := (^Fake_Client)(data)
	if fc == nil {
		return NOT_FOUND_RANGE, false
	}
	fc.marked_range_calls += 1
	fake_fire_client_call_hook(fc, .Marked_Range)
	if fc.config.throw_on_marked_range {
		return NOT_FOUND_RANGE, false
	}
	if fc.config.marked_range_always_empty {
		return NOT_FOUND_RANGE, true
	}
	if fc.config.marked_range_always_zero {
		return UTF16_Range{location = 0, length = 0}, true
	}
	if !fc.has_marked {
		return NOT_FOUND_RANGE, true
	}
	loc := i64(fc.marked_start_u16)
	if fc.config.imk_range_mode {
		loc += fc.imk_marked_offset
	}
	if loc < 0 {
		return NOT_FOUND_RANGE, true
	}
	mlen := u64(fc.marked_len_u16)
	if fc.config.marked_range_wrong_len {
		mlen = 1 if mlen != 1 else 2
	}
	return UTF16_Range{location = u64(loc), length = mlen}, true
}

@(private = "file")
fake_length :: proc(data: rawptr) -> (len_u16: u64, ok: bool) {
	fc := (^Fake_Client)(data)
	if fc == nil {
		return NOT_FOUND, false
	}
	fc.length_calls += 1
	fake_fire_client_call_hook(fc, .Length)
	if fc.config.throw_on_length {
		return NOT_FOUND, false
	}
	if fc.config.no_document_access {
		return NOT_FOUND, true
	}
	return u64(text.unit_count(fc.buf[:])), true
}

@(private = "file")
fake_string_from_range :: proc(
	data: rawptr,
	req: UTF16_Range,
	allocator: runtime.Allocator,
) -> (res: String_Result, ok: bool) {
	fc := (^Fake_Client)(data)
	if fc == nil {
		return String_Result{actual = NOT_FOUND_RANGE}, false
	}
	fc.string_from_calls += 1
	fake_maybe_mutate(fc, .String_From_Range, fc.string_from_calls)
	fake_fire_client_call_hook(fc, .String_From_Range)

	if fc.config.throw_on_string_from_range || !range_valid(req) {
		return String_Result{actual = NOT_FOUND_RANGE}, false
	}

	doc_u16 := u64(text.unit_count(fc.buf[:]))
	req_end := req.location + req.length

	if req.location > doc_u16 || req_end > doc_u16 {
		if fc.config.throw_past_end {
			return String_Result{actual = NOT_FOUND_RANGE}, false
		}
	}

	start := min(req.location, doc_u16)
	end := min(req_end, doc_u16)

	if fc.config.shorter_range_limit > 0 && end > start {
		limit := u64(fc.config.shorter_range_limit)
		if end - start > limit {
			if fc.config.shorter_keep_tail && end == u64(fc.sel_start_u16) {
				start = end - limit
			} else {
				end = start + limit
			}
		}
	}

	// Detect surrogate splits using core/text.byte_of_utf16 + core/text.utf16_of_byte.
	// When `u` lands in the middle of a 2-unit surrogate pair, byte_of_utf16 snaps forward
	// to the next character boundary, so utf16_of_byte returns u + 1.
	start_split := false
	if start < doc_u16 {
		bs := text.byte_of_utf16(fc.buf[:], u32(start))
		us := u64(text.utf16_of_byte(fc.buf[:], bs))
		if us != start {
			start_split = true
		}
	}
	end_split := false
	if end < doc_u16 {
		be := text.byte_of_utf16(fc.buf[:], u32(end))
		ue := u64(text.utf16_of_byte(fc.buf[:], be))
		if ue != end {
			end_split = true
		}
	}

	switch fc.config.surrogate_mode {
	case .Expand:
		if start_split && start > 0 {
			start -= 1
		}
		if end_split && end < doc_u16 {
			end += 1
		}
	case .Shrink:
		if start_split && start < doc_u16 {
			start += 1
		}
		if end_split && end > 0 {
			end -= 1
		}
	case .Broken_Half:
		// Keep start/end as-is so the returned UTF-16 slice includes the broken half surrogate.
	}

	if start > end {
		start = end
	}

	// Determine a valid character-aligned covering span around [start, end) via core/text.
	cover_start := start
	if cover_start < doc_u16 {
		bs := text.byte_of_utf16(fc.buf[:], u32(cover_start))
		if u64(text.utf16_of_byte(fc.buf[:], bs)) != cover_start && cover_start > 0 {
			cover_start -= 1
		}
	}
	cover_end := end
	if cover_end < doc_u16 {
		be := text.byte_of_utf16(fc.buf[:], u32(cover_end))
		if u64(text.utf16_of_byte(fc.buf[:], be)) != cover_end && cover_end < doc_u16 {
			cover_end += 1
		}
	}

	b0 := text.byte_of_utf16(fc.buf[:], u32(cover_start))
	b1 := text.byte_of_utf16(fc.buf[:], u32(cover_end))
	cover_utf16, enc_ok := encode_utf8_to_utf16(string(fc.buf[b0:b1]), allocator)
	if !enc_ok {
		return String_Result{actual = NOT_FOUND_RANGE}, false
	}
	defer delete(cover_utf16, allocator)

	sub_lo := int(start - cover_start)
	sub_hi := int(end - cover_start)
	if sub_lo < 0 || sub_hi > len(cover_utf16) || sub_lo > sub_hi {
		return String_Result{actual = NOT_FOUND_RANGE}, false
	}

	out_len := sub_hi - sub_lo
	out_units: []u16
	if out_len > 0 {
		alloc_err: runtime.Allocator_Error
		out_units, alloc_err = make([]u16, out_len, allocator)
		if alloc_err != .None {
			return String_Result{actual = NOT_FOUND_RANGE}, false
		}
		copy(out_units, cover_utf16[sub_lo:sub_hi])
	}

	actual := UTF16_Range{location = start, length = end - start}
	sel_end := u64(fc.sel_start_u16) + u64(fc.sel_len_u16)
	if fc.config.unwritten_actual_range ||
		(fc.config.unwritten_left_only && req_end <= u64(fc.sel_start_u16)) ||
		(fc.config.unwritten_right_only && req.location >= sel_end) {
		actual = NOT_FOUND_RANGE
	}

	return String_Result{units = out_units, actual = actual}, true
}

@(private = "file")
fake_insert_text :: proc(data: rawptr, s: string, replacement: UTF16_Range) -> (ok: bool) {
	fc := (^Fake_Client)(data)
	if fc == nil {
		return false
	}
	fc.insert_text_calls += 1
	fake_maybe_mutate(fc, .Insert_Text, fc.insert_text_calls)

	if fc.config.throw_on_insert {
		return false
	}
	if fc.config.throw_on_insert_count > 0 {
		fc.config.throw_on_insert_count -= 1
		return false
	}
	new_u16, len_ok := utf16_len_of_utf8(s)
	if !len_ok {
		return false
	}

	target_start, target_end := fake_resolve_edit_range(fc, replacement)
	b0 := text.byte_of_utf16(fc.buf[:], target_start)
	b1 := text.byte_of_utf16(fc.buf[:], target_end)
	if !fake_splice_bytes(fc, int(b0), int(b1), s) {
		return false
	}

	fc.has_marked = false
	fc.marked_start_u16 = 0
	fc.marked_len_u16 = 0
	fc.imk_marked_offset = 0
	fc.sel_start_u16 = target_start + new_u16
	fc.sel_len_u16 = 0
	fake_fire_client_call_hook(fc, .Insert_Text)
	if fc.config.throw_after_insert {
		return false
	}
	if fc.config.throw_after_insert_count > 0 {
		fc.config.throw_after_insert_count -= 1
		return false
	}
	return true
}

// Set marked text in the fake client. Like real NSTextView, attributes on marked text are
// ignored: only the plain UTF-8 bytes and UTF-16 marked/selection ranges exist in the buffer.
@(private = "file")
fake_set_marked_text :: proc(
	data: rawptr,
	s: string,
	selection: UTF16_Range,
	replacement: UTF16_Range,
) -> (ok: bool) {
	fc := (^Fake_Client)(data)
	if fc == nil {
		return false
	}
	fc.set_marked_calls += 1
	fake_maybe_mutate(fc, .Set_Marked_Text, fc.set_marked_calls)

	if fc.config.throw_on_set_marked {
		return false
	}
	new_u16, len_ok := utf16_len_of_utf8(s)
	if !len_ok {
		return false
	}

	pre_cursor_u16 := fc.sel_start_u16 + fc.sel_len_u16
	had_marked_before := fc.has_marked
	use_rep := !fc.config.ignore_replacement_range &&
		!fc.config.no_document_access &&
		range_valid(replacement)

	target_start, target_end := fake_resolve_edit_range(fc, replacement)
	b0 := text.byte_of_utf16(fc.buf[:], target_start)
	b1 := text.byte_of_utf16(fc.buf[:], target_end)
	if !fake_splice_bytes(fc, int(b0), int(b1), s) {
		return false
	}

	if new_u16 == 0 {
		fc.has_marked = false
		fc.marked_start_u16 = 0
		fc.marked_len_u16 = 0
		fc.imk_marked_offset = 0
		fc.sel_start_u16 = target_start
		fc.sel_len_u16 = 0
	} else {
		fc.has_marked = true
		fc.marked_start_u16 = target_start
		fc.marked_len_u16 = new_u16
		if fc.config.imk_range_mode {
			// Real macOS InputMethodKit keeps the pre-call cursor as the reported markedRange
			// origin only when setMarkedText uses a replacementRange, and retains that offset for
			// every subsequent markedRange of the composition until insertText or an empty mark.
			if use_rep {
				fc.imk_marked_offset = i64(pre_cursor_u16) - i64(target_start)
			} else if !had_marked_before {
				fc.imk_marked_offset = 0
			}
			// NSTextView reports selectedRange == real marked range on replacing setMarkedText.
			if use_rep {
				fc.sel_start_u16 = target_start
				fc.sel_len_u16 = new_u16
			} else {
				sel_loc := min(selection.location, u64(new_u16))
				sel_len := min(selection.length, u64(new_u16) - sel_loc)
				fc.sel_start_u16 = target_start + u32(sel_loc)
				fc.sel_len_u16 = u32(sel_len)
			}
		} else {
			fc.imk_marked_offset = 0
			sel_loc := min(selection.location, u64(new_u16))
			sel_len := min(selection.length, u64(new_u16) - sel_loc)
			fc.sel_start_u16 = target_start + u32(sel_loc)
			fc.sel_len_u16 = u32(sel_len)
		}
	}
	fake_fire_client_call_hook(fc, .Set_Marked_Text)
	return true
}

// Borrowed view of the last mode ID passed to Client.select_input_mode on `fc`.
fake_client_last_selected_mode :: proc(fc: ^Fake_Client) -> string {
	if fc == nil || fc.last_selected_mode_len <= 0 || fc.last_selected_mode_len > len(fc.last_selected_mode_buf) {
		return ""
	}
	return string(fc.last_selected_mode_buf[:fc.last_selected_mode_len])
}

@(private = "file")
fake_select_input_mode :: proc(data: rawptr, mode_id: string) -> (ok: bool) {
	fc := (^Fake_Client)(data)
	if fc == nil || len(mode_id) == 0 {
		return false
	}
	fc.select_input_mode_calls += 1
	fake_fire_client_call_hook(fc, .Select_Input_Mode)
	if fc.config.throw_on_select_input_mode {
		return false
	}
	n := min(len(mode_id), len(fc.last_selected_mode_buf))
	copy(fc.last_selected_mode_buf[:n], transmute([]u8)mode_id[:n])
	fc.last_selected_mode_len = n
	if fc.config.on_select_input_mode != nil {
		fc.config.on_select_input_mode(fc, mode_id)
	}
	return true
}

@(private = "file")
fake_window_level :: proc(data: rawptr) -> (level: i32, ok: bool) {
	fc := (^Fake_Client)(data)
	if fc == nil {
		return 0, false
	}
	fc.window_level_calls += 1
	fake_fire_client_call_hook(fc, .Window_Level)
	return fc.window_level, true
}

@(private = "file")
fake_first_rect :: proc(data: rawptr, req: UTF16_Range) -> (rect: Rect, actual: UTF16_Range, ok: bool) {
	fc := (^Fake_Client)(data)
	if fc == nil || !range_valid(req) || fc.config.throw_on_first_rect {
		return {}, NOT_FOUND_RANGE, false
	}
	fc.first_rect_calls += 1
	fake_fire_client_call_hook(fc, .First_Rect)
	fc.last_first_rect_req = req
	if fc.config.on_first_rect != nil {
		return fc.config.on_first_rect(fc, req)
	}
	return fc.first_rect, req, true
}

@(private = "file")
fake_resolve_edit_range :: proc(fc: ^Fake_Client, replacement: UTF16_Range) -> (u32, u32) {
	doc_u16 := text.unit_count(fc.buf[:])
	use_rep := !fc.config.ignore_replacement_range &&
		!fc.config.no_document_access &&
		range_valid(replacement)
	if use_rep {
		s := u32(min(replacement.location, u64(doc_u16)))
		e := u32(min(replacement.location + replacement.length, u64(doc_u16)))
		return s, e
	}
	if fc.has_marked {
		s := min(fc.marked_start_u16, doc_u16)
		e := min(fc.marked_start_u16 + fc.marked_len_u16, doc_u16)
		return s, e
	}
	s := min(fc.sel_start_u16, doc_u16)
	e := min(fc.sel_start_u16 + fc.sel_len_u16, doc_u16)
	return s, e
}

@(private = "file")
fake_splice_bytes :: proc(fc: ^Fake_Client, b0: int, b1: int, replacement: string) -> bool {
	if b0 < 0 || b1 < b0 || b1 > len(fc.buf) {
		return false
	}
	new_len := len(fc.buf) - (b1 - b0) + len(replacement)
	if new_len > int(text.MAX_TEXT_BYTES) {
		return false
	}
	next, err := make([dynamic]u8, 0, new_len, fc.allocator)
	if err != .None {
		return false
	}
	if b0 > 0 {
		n, aerr := append(&next, ..fc.buf[:b0])
		if aerr != .None || n != b0 {
			delete(next)
			return false
		}
	}
	if len(replacement) > 0 {
		n, aerr := append(&next, ..transmute([]u8)replacement)
		if aerr != .None || n != len(replacement) {
			delete(next)
			return false
		}
	}
	if b1 < len(fc.buf) {
		tail := fc.buf[b1:]
		n, aerr := append(&next, ..tail)
		if aerr != .None || n != len(tail) {
			delete(next)
			return false
		}
	}
	delete(fc.buf)
	fc.buf = next
	return true
}

@(private = "file")
encode_utf8_to_utf16 :: proc(s: string, allocator: runtime.Allocator) -> ([]u16, bool) {
	total_u16, ok := utf16_len_of_utf8(s)
	if !ok {
		return nil, false
	}
	if total_u16 == 0 {
		return nil, true
	}
	out, err := make([]u16, int(total_u16), allocator)
	if err != .None {
		return nil, false
	}
	idx := 0
	pos := 0
	for pos < len(s) {
		r, width := utf8.decode_rune_in_string(s[pos:])
		if width <= 0 {
			delete(out, allocator)
			return nil, false
		}
		pos += width
		if r <= 0xFFFF {
			if idx >= len(out) {
				delete(out, allocator)
				return nil, false
			}
			out[idx] = u16(r)
			idx += 1
		} else {
			hi, lo := utf16.encode_surrogate_pair(r)
			if idx + 1 >= len(out) {
				delete(out, allocator)
				return nil, false
			}
			out[idx] = u16(hi)
			out[idx + 1] = u16(lo)
			idx += 2
		}
	}
	if idx != len(out) {
		delete(out, allocator)
		return nil, false
	}
	return out, true
}

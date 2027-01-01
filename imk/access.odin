package imk

import "base:runtime"
import "core:strings"
import "core:unicode/utf16"
import "core:unicode/utf8"
import "konbu:core/text"
import "konbu:model"

// Context strings read around the cursor (design 10.4). Both strings are owned by the caller's allocator.
Context_Result :: struct {
	left:          string,
	right:         string,
	supported:     bool,
	left_read_ok:  bool, // true iff left-side stringFromRange succeeded (even if trimmed to "" at a line break)
	right_read_ok: bool, // true iff right-side stringFromRange succeeded (even if trimmed to "" at a line break)
	from_own_left: bool, // true iff synthesized from Konbu's own_left fallback (document offset unknown)
	left_end:      u64,  // UTF-16 offset before selection/cursor
	right_start:   u64,  // UTF-16 offset after selection/cursor
}

Exact_Status :: enum u8 {
	Ok,
	Invalid_Range,
	Read_Failed,
	Range_Mismatch,
	Invalid_UTF16,
	Text_Mismatch,
}

Replace_Status :: enum u8 {
	Ok,
	No_Document_Access,
	Invalid_Range,
	Pre_Read_Failed,
	Pre_Text_Mismatch,
	Insert_Failed,
	Post_Read_Failed,
	Post_Text_Mismatch,
}

Replace_Result :: struct {
	status:    Replace_Status,
	new_range: UTF16_Range,
}

Undo_Status :: enum u8 {
	Ok,
	No_Document_Access,
	Selection_Not_Empty,
	Marked_Text_Active,
	Invalid_Input,
	Pre_Read_Failed,
	Pre_Text_Mismatch,
	Set_Marked_Failed,
	Ignored_Replacement_Range,
	Post_Read_Failed,
}

Undo_Result :: struct {
	status:            Undo_Status,
	marked_range:      UTF16_Range,
	target_range:      UTF16_Range,
	expected_marked:   UTF16_Range,
	marked_loc_offset: i64, // raw_mr.location - real_mr.location when proven replaced
	len_before:        u64,
	has_len_before:    bool,
	indeterminate:     bool,
}

Undo_Reconcile_Status :: enum u8 {
	Confirmed_Restored, // client confirms mark at expected_marked (and content when readable)
	Confirmed_Closed,   // client confirms no active mark or cleaned/restored original commit
	Still_Unknown,      // client state remains indeterminate; do not overwrite with a new mark
}

Mark_Outcome :: enum u8 {
	Applied, // client accepted the mark update/clear (or post-check proved desired state)
	Refused, // client refused the update/clear and markedRange confirmed unchanged state
	Unknown, // outcome could not be confirmed (markedRange unavailable or session aborted)
}

Insert_Status :: enum u8 {
	Confirmed, // insert_text returned true, or post-exception check proved exact text is in the document
	Failed,    // insert_text returned false and guarded client state proved the document was not mutated
	Unknown,   // insert_text returned false and document state could not be determined; never retry blindly
}

@(private = "file")
Context_Side :: enum u8 {
	Left,
	Right,
}

// True for Microsoft Word, Excel and PowerPoint, where selectedRange must never be called (design 10.4).
is_excluded_bundle_id :: proc(bundle_id: string) -> bool {
	if len(bundle_id) == 0 {
		return false
	}
	return strings.equal_fold(bundle_id, "com.microsoft.Word") ||
		strings.equal_fold(bundle_id, "com.microsoft.Excel") ||
		strings.equal_fold(bundle_id, "com.microsoft.Powerpoint")
}

// The ONLY procedure in this package that calls Client.selected_range (design 10.4).
// Enforces the Word/Excel/PowerPoint exclusion before selectedRange is ever invoked.
// Reuses per-callback cached `doc_access` and `sel_range` when `c.cache` is attached.
document_selection :: proc(c: ^Client, allocator := context.temp_allocator) -> (sel: UTF16_Range, supported: bool) {
	if client_aborted(c) || c.bundle_identifier == nil || c.supports_property == nil || c.selected_range == nil {
		return NOT_FOUND_RANGE, false
	}
	if c.cache != nil && c.cache.has_sel {
		return c.cache.sel_range, c.cache.sel_ok
	}
	if c.cache == nil || !c.cache.doc_access_checked {
		bid, bid_ok := c.bundle_identifier(c.data, allocator)
		defer if len(bid) > 0 {
			delete(bid, allocator)
		}
		if client_aborted(c) || !bid_ok || is_excluded_bundle_id(bid) {
			if c.cache != nil && !client_aborted(c) && bid_ok {
				c.cache.doc_access_checked = true
				c.cache.doc_access_ok = false
			}
			return NOT_FOUND_RANGE, false
		}
		prop_supported, prop_ok := c.supports_property(c.data, TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS)
		if client_aborted(c) || !prop_ok || !prop_supported {
			if c.cache != nil && !client_aborted(c) && prop_ok {
				c.cache.doc_access_checked = true
				c.cache.doc_access_ok = false
			}
			return NOT_FOUND_RANGE, false
		}
		if c.cache != nil {
			c.cache.doc_access_checked = true
			c.cache.doc_access_ok = true
		}
	} else if !c.cache.doc_access_ok {
		return NOT_FOUND_RANGE, false
	}
	r, sel_ok := c.selected_range(c.data)
	if client_aborted(c) || !sel_ok || !range_valid(r) {
		if c.cache != nil {
			c.cache.has_sel = false
		}
		return NOT_FOUND_RANGE, false
	}
	if c.cache != nil {
		c.cache.has_sel = true
		c.cache.sel_range = r
		c.cache.sel_ok = true
	}
	return r, true
}

// True iff the client supports document access and is not excluded.
supports_document_access :: proc(c: ^Client, allocator := context.temp_allocator) -> bool {
	_, ok := document_selection(c, allocator)
	return ok
}

// Free owned strings in Context_Result; safe on zero or already destroyed values.
destroy_context_result :: proc(r: ^Context_Result, allocator := context.allocator) {
	if r == nil {
		return
	}
	if len(r.left) > 0 {
		delete(r.left, allocator)
	}
	if len(r.right) > 0 {
		delete(r.right, allocator)
	}
	r.left = ""
	r.right = ""
	r.supported = false
	r.left_read_ok = false
	r.right_read_ok = false
	r.left_end = 0
	r.right_start = 0
}

// UTF-16 code-unit length of a UTF-8 string computed exclusively through core/text.
utf16_len_of_utf8 :: proc(s: string) -> (u32, bool) {
	if len(s) > int(text.MAX_TEXT_BYTES) {
		return 0, false
	}
	return text.unit_count(transmute([]u8)s), true
}

// Shift UTF-16 range `r` past replacing `edit` with `new_text`, using core/text.shift_range.
// Returns `ok = false` if ranges overlap, are invalid, or exceed core/text's proved domain
// (2 * MAX_TEXT_BYTES UTF-16 code units, matching Text.shift_range_ok).
shift_utf16_range :: proc(r: UTF16_Range, edit: UTF16_Range, new_text: string) -> (shifted: UTF16_Range, ok: bool) {
	if !range_valid(r) || !range_valid(edit) {
		return NOT_FOUND_RANGE, false
	}
	new_u16, len_ok := utf16_len_of_utf8(new_text)
	if !len_ok {
		return NOT_FOUND_RANGE, false
	}
	max_u16 := 2 * u64(text.MAX_TEXT_BYTES)
	r_end := r.location + r.length
	edit_end := edit.location + edit.length
	if r_end > max_u16 || edit_end > max_u16 || u64(new_u16) > max_u16 {
		return NOT_FOUND_RANGE, false
	}
	res := text.shift_range(
		text.Range{start = u32(r.location), len = u32(r.length)},
		text.Range{start = u32(edit.location), len = u32(edit.length)},
		new_u16,
	)
	if res.overlap {
		return NOT_FOUND_RANGE, false
	}
	return UTF16_Range{location = u64(res.range.start), length = u64(res.range.len)}, true
}

// Read surrounding context before `left_end` and after `right_start` using the context rule (design 10.4)
// bounded by `context_range` (1..=200 chars or "line" capped at model.LINE_MAX_CONTEXT_RUNES).
// Caller must already have verified document access and that no marked text is active.
@(private = "package")
read_context_around :: proc(
	c: ^Client,
	left_end: u64,
	right_start: u64,
	allocator := context.allocator,
	context_range: model.Context_Range = {},
) -> Context_Result {
	if client_aborted(c) {
		return Context_Result{supported = false}
	}
	left_str := ""
	left_ok := false
	if left_end > 0 {
		left_str, left_ok = read_context_side_chars(c, left_end, .Left, context_range, allocator)
	}
	if client_aborted(c) {
		if len(left_str) > 0 {
			delete(left_str, allocator)
		}
		return Context_Result{supported = false}
	}

	right_str := ""
	right_ok := false
	if right_start < NOT_FOUND - 1 {
		right_str, right_ok = read_context_side_chars(c, right_start, .Right, context_range, allocator)
	}
	if client_aborted(c) {
		if len(left_str) > 0 {
			delete(left_str, allocator)
		}
		if len(right_str) > 0 {
			delete(right_str, allocator)
		}
		return Context_Result{supported = false}
	}

	return Context_Result{
		left          = left_str,
		right         = right_str,
		supported     = true,
		left_read_ok  = left_ok,
		right_read_ok = right_ok,
		left_end      = left_end,
		right_start   = right_start,
	}
}

// Read surrounding context before and after the cursor/selection using the context rule (design 10.4).
// Never reads while marked text exists or when markedRange fails (design 12 & 14). An error or exception
// on one side leaves that side empty while still reading the other side. Returned strings are owned by `allocator`.
read_context :: proc(
	c: ^Client,
	allocator := context.allocator,
	context_range: model.Context_Range = {},
) -> Context_Result {
	sel, supported := document_selection(c, allocator)
	if client_aborted(c) || !supported || c.string_from_range == nil || c.marked_range == nil {
		return Context_Result{supported = false}
	}
	mr, mr_ok := client_marked_range(c)
	if client_aborted(c) || !mr_ok || (range_valid(mr) && mr.length > 0) {
		return Context_Result{supported = false}
	}

	left_end := sel.location
	right_start := sel.location + sel.length
	return read_context_around(c, left_end, right_start, allocator, context_range)
}

// Read a range strictly under the exact rule of design 10.4:
// actualRange must equal `target`, unit length must equal target.length, and UTF-16 must be well-formed.
// On .Ok, `got` is owned by `allocator`.
read_range_exact :: proc(c: ^Client, target: UTF16_Range, allocator := context.allocator) -> (got: string, status: Exact_Status) {
	if client_aborted(c) || c.string_from_range == nil {
		return "", .Read_Failed
	}
	if !range_valid(target) {
		return "", .Invalid_Range
	}
	client_cache_invalidate_ranges(c)
	res, ok := c.string_from_range(c.data, target, allocator)
	defer destroy_string_result(&res, allocator)
	if client_aborted(c) || !ok {
		return "", .Read_Failed
	}
	if !range_valid(res.actual) || res.actual != target {
		return "", .Range_Mismatch
	}
	if u64(len(res.units)) != res.actual.length {
		return "", .Range_Mismatch
	}
	decoded, dec_ok := decode_utf16_strict(res.units, allocator)
	if !dec_ok {
		return "", .Invalid_UTF16
	}
	u16_len, len_ok := utf16_len_of_utf8(decoded)
	if !len_ok || u64(u16_len) != res.actual.length {
		if len(decoded) > 0 {
			delete(decoded, allocator)
		}
		return "", .Range_Mismatch
	}
	return decoded, .Ok
}

// Verify that `target` contains `expected` under the exact rule of design 10.4.
verify_exact :: proc(c: ^Client, target: UTF16_Range, expected: string, allocator := context.allocator) -> Exact_Status {
	if client_aborted(c) {
		return .Read_Failed
	}
	exp_u16, exp_ok := utf16_len_of_utf8(expected)
	if !exp_ok || !range_valid(target) || target.length != u64(exp_u16) {
		return .Invalid_Range
	}
	got, st := read_range_exact(c, target, allocator)
	defer if len(got) > 0 {
		delete(got, allocator)
	}
	if st != .Ok {
		return st
	}
	if got != expected {
		return .Text_Mismatch
	}
	return .Ok
}

@(private = "file")
REPLACE_GUARD_UNITS :: u64(16)

@(private = "file")
Right_Guard :: struct {
	req_len:      u64,
	at_eof:       bool,
	throw_eof:    bool,
	throw_eof_at: u64,
	expected_len: u64,
	units:        []u16,
}

@(private = "file")
destroy_right_guard :: proc(g: ^Right_Guard, allocator: runtime.Allocator) {
	if g == nil {
		return
	}
	if g.units != nil {
		delete(g.units, allocator)
		g.units = nil
	}
	g^ = Right_Guard{}
}

@(private = "file")
units_equal :: proc(a, b: []u16) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private = "file")
capture_right_guard :: proc(
	c: ^Client,
	start: u64,
	max_units: u64,
	allocator: runtime.Allocator,
) -> (guard: Right_Guard, ok: bool) {
	if client_aborted(c) || c.string_from_range == nil {
		return Right_Guard{}, false
	}
	if start >= NOT_FOUND - 1 || max_units == 0 {
		return Right_Guard{at_eof = true}, true
	}
	want := min(max_units, (NOT_FOUND - 1) - start)
	client_cache_invalidate_ranges(c)
	res, rok := c.string_from_range(c.data, UTF16_Range{location = start, length = want}, allocator)
	if client_aborted(c) {
		destroy_string_result(&res, allocator)
		return Right_Guard{}, false
	}
	if rok {
		if !range_valid(res.actual) || u64(len(res.units)) != res.actual.length {
			destroy_string_result(&res, allocator)
			return Right_Guard{}, false
		}
		if res.actual.length == 0 {
			destroy_string_result(&res, allocator)
			return Right_Guard{req_len = want, at_eof = true}, true
		}
		if res.actual.location != start {
			destroy_string_result(&res, allocator)
			return Right_Guard{}, false
		}
		u := res.units
		res.units = nil
		return Right_Guard{
			req_len      = want,
			expected_len = res.actual.length,
			units        = u,
		}, true
	}
	destroy_string_result(&res, allocator)

	// Client threw on {start, want} (e.g. throw_past_end near EOF): binary search longest readable prefix.
	best_units: []u16 = nil
	best_len: u64 = 0
	fail_at := want
	lo: u64 = 0
	hi := want
	for lo + 1 < hi {
		if client_aborted(c) {
			if best_units != nil {
				delete(best_units, allocator)
			}
			return Right_Guard{}, false
		}
		mid := lo + (hi - lo) / 2
		client_cache_invalidate_ranges(c)
		r2, ok2 := c.string_from_range(c.data, UTF16_Range{location = start, length = mid}, allocator)
		if client_aborted(c) {
			destroy_string_result(&r2, allocator)
			if best_units != nil {
				delete(best_units, allocator)
			}
			return Right_Guard{}, false
		}
		if ok2 && range_valid(r2.actual) && u64(len(r2.units)) == r2.actual.length {
			if r2.actual.length > 0 && r2.actual.location != start {
				destroy_string_result(&r2, allocator)
				if best_units != nil {
					delete(best_units, allocator)
				}
				return Right_Guard{}, false
			}
			if r2.actual.length >= best_len {
				if best_units != nil {
					delete(best_units, allocator)
				}
				best_units = r2.units
				best_len = r2.actual.length
				r2.units = nil
			}
			destroy_string_result(&r2, allocator)
			lo = mid
		} else {
			destroy_string_result(&r2, allocator)
			fail_at = mid
			hi = mid
		}
	}
	if best_len == 0 {
		if best_units != nil {
			delete(best_units, allocator)
		}
		return Right_Guard{req_len = 1, at_eof = true, throw_eof = true}, true
	}
	return Right_Guard{
		req_len      = best_len,
		expected_len = best_len,
		throw_eof_at = fail_at,
		units        = best_units,
	}, true
}

@(private = "file")
verify_right_guard :: proc(
	c: ^Client,
	new_start: u64,
	g: Right_Guard,
	allocator: runtime.Allocator,
) -> Replace_Status {
	if client_aborted(c) || c.string_from_range == nil {
		return .Post_Read_Failed
	}
	if g.at_eof {
		if g.req_len == 0 || new_start >= NOT_FOUND - 1 {
			return .Ok
		}
		req_l := min(g.req_len, (NOT_FOUND - 1) - new_start)
		client_cache_invalidate_ranges(c)
		res, ok := c.string_from_range(c.data, UTF16_Range{location = new_start, length = req_l}, allocator)
		defer destroy_string_result(&res, allocator)
		if client_aborted(c) {
			return .Post_Read_Failed
		}
		if !ok {
			return .Ok if g.throw_eof else .Post_Read_Failed
		}
		if !range_valid(res.actual) || u64(len(res.units)) != res.actual.length {
			return .Post_Read_Failed
		}
		if res.actual.length != 0 {
			return .Post_Text_Mismatch
		}
		return .Ok
	}

	if g.throw_eof_at > 0 {
		if new_start > (NOT_FOUND - 1) - g.expected_len {
			return .Post_Read_Failed
		}
		client_cache_invalidate_ranges(c)
		res, ok := c.string_from_range(c.data, UTF16_Range{location = new_start, length = g.expected_len}, allocator)
		defer destroy_string_result(&res, allocator)
		if client_aborted(c) || !ok || !range_valid(res.actual) || u64(len(res.units)) != res.actual.length {
			return .Post_Read_Failed
		}
		if res.actual.location != new_start || res.actual.length != g.expected_len || !units_equal(res.units, g.units) {
			return .Post_Text_Mismatch
		}
		if new_start <= (NOT_FOUND - 1) - g.throw_eof_at {
			if client_aborted(c) {
				return .Post_Read_Failed
			}
			client_cache_invalidate_ranges(c)
			r2, ok2 := c.string_from_range(c.data, UTF16_Range{location = new_start, length = g.throw_eof_at}, allocator)
			defer destroy_string_result(&r2, allocator)
			if client_aborted(c) {
				return .Post_Read_Failed
			}
			if ok2 && range_valid(r2.actual) && r2.actual.length > g.expected_len {
				return .Post_Text_Mismatch
			}
		}
		return .Ok
	}

	if new_start >= NOT_FOUND - 1 {
		return .Post_Text_Mismatch
	}
	req_l := min(g.req_len, (NOT_FOUND - 1) - new_start)
	client_cache_invalidate_ranges(c)
	res, ok := c.string_from_range(c.data, UTF16_Range{location = new_start, length = req_l}, allocator)
	defer destroy_string_result(&res, allocator)
	if client_aborted(c) || !ok || !range_valid(res.actual) || u64(len(res.units)) != res.actual.length {
		return .Post_Read_Failed
	}
	if res.actual.location != new_start || res.actual.length != g.expected_len || !units_equal(res.units, g.units) {
		return .Post_Text_Mismatch
	}
	return .Ok
}

// Replace `target` (which must hold `expected`) with `new_text` under the exact guard of design 10.4.
// Refuses without writing when document access is unsupported, pre-read fails, or text changed.
// After writing, confirms both the replacement and bounded unchanged text/boundaries around `target`
// (and any disjoint selection) adjusted for the UTF-16 length difference (LP5).
replace_exact :: proc(
	c: ^Client,
	target: UTF16_Range,
	expected: string,
	new_text: string,
	allocator := context.allocator,
) -> Replace_Result {
	if client_aborted(c) || c.insert_text == nil || c.string_from_range == nil {
		return Replace_Result{status = .No_Document_Access, new_range = NOT_FOUND_RANGE}
	}
	sel, supported := document_selection(c, allocator)
	if client_aborted(c) || !supported {
		return Replace_Result{status = .No_Document_Access, new_range = NOT_FOUND_RANGE}
	}
	exp_u16, exp_ok := utf16_len_of_utf8(expected)
	new_u16, new_ok := utf16_len_of_utf8(new_text)
	if !exp_ok || !new_ok || exp_u16 == 0 || new_u16 == 0 || !range_valid(target) || target.length != u64(exp_u16) {
		return Replace_Result{status = .Invalid_Range, new_range = NOT_FOUND_RANGE}
	}
	after := UTF16_Range{location = target.location, length = u64(new_u16)}
	if !range_valid(after) {
		return Replace_Result{status = .Invalid_Range, new_range = NOT_FOUND_RANGE}
	}

	pre := verify_exact(c, target, expected, allocator)
	if client_aborted(c) {
		return Replace_Result{status = .Pre_Read_Failed, new_range = NOT_FOUND_RANGE}
	}
	switch pre {
	case .Ok:
	case .Invalid_Range:
		return Replace_Result{status = .Invalid_Range, new_range = NOT_FOUND_RANGE}
	case .Text_Mismatch:
		return Replace_Result{status = .Pre_Text_Mismatch, new_range = NOT_FOUND_RANGE}
	case .Read_Failed, .Range_Mismatch, .Invalid_UTF16:
		return Replace_Result{status = .Pre_Read_Failed, new_range = NOT_FOUND_RANGE}
	}

	t0 := target.location
	t1 := target.location + target.length
	t1_new := after.location + after.length

	// Snapshot bounded left neighbor ending at t0.
	has_left_guard := false
	left_req: UTF16_Range
	left_actual: UTF16_Range
	left_units: []u16 = nil
	defer if left_units != nil {
		delete(left_units, allocator)
	}
	if t0 > 0 {
		if client_aborted(c) {
			return Replace_Result{status = .Pre_Read_Failed, new_range = NOT_FOUND_RANGE}
		}
		want_left := min(t0, REPLACE_GUARD_UNITS)
		left_req = UTF16_Range{location = t0 - want_left, length = want_left}
		client_cache_invalidate_ranges(c)
		lres, lok := c.string_from_range(c.data, left_req, allocator)
		if client_aborted(c) || !lok || !range_valid(lres.actual) || u64(len(lres.units)) != lres.actual.length ||
			lres.actual.length == 0 || lres.actual.location + lres.actual.length != t0 {
			destroy_string_result(&lres, allocator)
			return Replace_Result{status = .Pre_Read_Failed, new_range = NOT_FOUND_RANGE}
		}
		has_left_guard = true
		left_actual = lres.actual
		left_units = lres.units
		lres.units = nil
	}

	// Snapshot bounded right neighbor starting at t1 (including EOF confirmation).
	if client_aborted(c) {
		return Replace_Result{status = .Pre_Read_Failed, new_range = NOT_FOUND_RANGE}
	}
	right_guard, rg_ok := capture_right_guard(c, t1, REPLACE_GUARD_UNITS, allocator)
	defer destroy_right_guard(&right_guard, allocator)
	if client_aborted(c) || !rg_ok {
		return Replace_Result{status = .Pre_Read_Failed, new_range = NOT_FOUND_RANGE}
	}

	// Snapshot bounded guard at a disjoint pre-existing selection (never reading across target).
	has_sel_guard := false
	sel_shifted_loc: u64 = 0
	sel_guard: Right_Guard
	defer destroy_right_guard(&sel_guard, allocator)
	sel_end := sel.location + sel.length
	sel_disjoint := sel_end <= t0 || sel.location >= t1
	if sel_disjoint {
		// Skip redundant read if sel is already covered by left_guard or right_guard.
		covered_by_left := has_left_guard && sel_end <= t0 && sel.location >= left_actual.location
		covered_by_right := sel.length == 0 && sel.location >= t1 &&
			((right_guard.at_eof && sel.location == t1) ||
			(!right_guard.at_eof && sel.location <= t1 + right_guard.expected_len && right_guard.expected_len < right_guard.req_len))
		if !covered_by_left && !covered_by_right && (sel.length > 0 || (sel.location != t0 && sel.location != t1)) {
			sel_shifted_loc = (t1_new + (sel.location - t1)) if sel.location >= t1 else sel.location
			want_sel := min(sel.length, REPLACE_GUARD_UNITS) if sel.length > 0 else REPLACE_GUARD_UNITS
			if sel_end <= t0 {
				// Clamp strictly before t0 so the pre-selection snapshot never overlaps target.
				want_sel = min(want_sel, t0 - sel.location)
			}
			if want_sel > 0 {
				if client_aborted(c) {
					return Replace_Result{status = .Pre_Read_Failed, new_range = NOT_FOUND_RANGE}
				}
				sg, sg_ok := capture_right_guard(c, sel.location, want_sel, allocator)
				if client_aborted(c) || !sg_ok {
					destroy_right_guard(&sg, allocator)
					return Replace_Result{status = .Pre_Read_Failed, new_range = NOT_FOUND_RANGE}
				}
				sel_guard = sg
				has_sel_guard = true
			}
		}
	}

	if client_aborted(c) {
		return Replace_Result{status = .Insert_Failed, new_range = NOT_FOUND_RANGE}
	}
	client_cache_invalidate_ranges(c)
	if !c.insert_text(c.data, new_text, target) {
		return Replace_Result{status = .Insert_Failed, new_range = NOT_FOUND_RANGE}
	}
	if client_aborted(c) {
		return Replace_Result{status = .Post_Read_Failed, new_range = NOT_FOUND_RANGE}
	}

	post := verify_exact(c, after, new_text, allocator)
	if client_aborted(c) {
		return Replace_Result{status = .Post_Read_Failed, new_range = NOT_FOUND_RANGE}
	}
	switch post {
	case .Ok:
	case .Text_Mismatch:
		return Replace_Result{status = .Post_Text_Mismatch, new_range = NOT_FOUND_RANGE}
	case .Invalid_Range, .Read_Failed, .Range_Mismatch, .Invalid_UTF16:
		return Replace_Result{status = .Post_Read_Failed, new_range = NOT_FOUND_RANGE}
	}

	if has_left_guard {
		if client_aborted(c) {
			return Replace_Result{status = .Post_Read_Failed, new_range = NOT_FOUND_RANGE}
		}
		client_cache_invalidate_ranges(c)
		lpost, lok := c.string_from_range(c.data, left_req, allocator)
		defer destroy_string_result(&lpost, allocator)
		if client_aborted(c) || !lok || !range_valid(lpost.actual) || u64(len(lpost.units)) != lpost.actual.length {
			return Replace_Result{status = .Post_Read_Failed, new_range = NOT_FOUND_RANGE}
		}
		if lpost.actual != left_actual || !units_equal(lpost.units, left_units) {
			return Replace_Result{status = .Post_Text_Mismatch, new_range = NOT_FOUND_RANGE}
		}
	}

	if rst := verify_right_guard(c, t1_new, right_guard, allocator); rst != .Ok {
		return Replace_Result{status = rst, new_range = NOT_FOUND_RANGE}
	}

	if has_sel_guard {
		if sst := verify_right_guard(c, sel_shifted_loc, sel_guard, allocator); sst != .Ok {
			return Replace_Result{status = sst, new_range = NOT_FOUND_RANGE}
		}
	}

	// Verify post-write selection does not show the signature of an ignored replacementRange
	// (cursor moved to sel.location + new_u16 when sel.location != target.location).
	if client_aborted(c) {
		return Replace_Result{status = .Post_Read_Failed, new_range = NOT_FOUND_RANGE}
	}
	post_sel, post_sel_ok := document_selection(c, allocator)
	if client_aborted(c) || !post_sel_ok {
		return Replace_Result{status = .Post_Read_Failed, new_range = NOT_FOUND_RANGE}
	}
	if sel.location != target.location &&
		post_sel.length == 0 &&
		sel.location <= (NOT_FOUND - 1) - u64(new_u16) &&
		post_sel.location == sel.location + u64(new_u16) {
		return Replace_Result{status = .Post_Text_Mismatch, new_range = NOT_FOUND_RANGE}
	}

	return Replace_Result{status = .Ok, new_range = after}
}

@(private = "file")
client_doc_length :: proc(c: ^Client) -> (len_u16: u64, ok: bool) {
	if client_aborted(c) || c.length == nil {
		return NOT_FOUND, false
	}
	n, lok := c.length(c.data)
	if client_aborted(c) || !lok || n >= NOT_FOUND {
		return NOT_FOUND, false
	}
	return n, true
}

@(private = "file")
sel_matches_marked :: proc(sel: UTF16_Range, has_sel: bool, r: UTF16_Range) -> bool {
	if !has_sel || !range_valid(r) {
		return false
	}
	if sel == r {
		return true
	}
	r_end := r.location + r.length
	return sel.length == 0 && sel.location == r_end
}

// Undo the last commit (design 7.3 & 10.4): requires document access, collapsed selection, no active
// marked text, and exact match of `committed_text` immediately before the cursor. When `expected_range`
// is valid (LP4), also requires the committed span to match `expected_range` exactly so moving the cursor
// to an earlier identical surface never reopens it. Sets marked text over that range and decides the
// outcome from the document (target text, selection, and document length before & after) so shifted
// InputMethodKit markedRange locations succeed and record their offset (U4); if the outcome cannot be
// proven (LP1), marks `indeterminate = true` without clearing committed text and preserves `target_range`,
// `expected_marked`, `len_before`, and optional `out_ctx` for reconciliation before the next edit.
undo_commit :: proc(
	c: ^Client,
	committed_text: string,
	restored_marked_text: string,
	allocator := context.allocator,
	out_ctx: ^Context_Result = nil,
	expected_range: UTF16_Range = NOT_FOUND_RANGE,
	context_range: model.Context_Range = {},
) -> Undo_Result {
	if out_ctx != nil {
		out_ctx^ = Context_Result{}
	}
	if client_aborted(c) || c.set_marked_text == nil || c.marked_range == nil || c.string_from_range == nil {
		return Undo_Result{status = .No_Document_Access, marked_range = NOT_FOUND_RANGE, target_range = NOT_FOUND_RANGE, expected_marked = NOT_FOUND_RANGE, len_before = NOT_FOUND}
	}
	sel, supported := document_selection(c, allocator)
	if client_aborted(c) || !supported {
		return Undo_Result{status = .No_Document_Access, marked_range = NOT_FOUND_RANGE, target_range = NOT_FOUND_RANGE, expected_marked = NOT_FOUND_RANGE, len_before = NOT_FOUND}
	}
	if sel.length != 0 {
		return Undo_Result{status = .Selection_Not_Empty, marked_range = NOT_FOUND_RANGE, target_range = NOT_FOUND_RANGE, expected_marked = NOT_FOUND_RANGE, len_before = NOT_FOUND}
	}
	existing_mr, existing_ok := client_marked_range(c)
	if client_aborted(c) || !existing_ok {
		return Undo_Result{status = .Pre_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = NOT_FOUND_RANGE, expected_marked = NOT_FOUND_RANGE, len_before = NOT_FOUND}
	}
	if range_valid(existing_mr) && existing_mr.length > 0 {
		return Undo_Result{status = .Marked_Text_Active, marked_range = NOT_FOUND_RANGE, target_range = NOT_FOUND_RANGE, expected_marked = NOT_FOUND_RANGE, len_before = NOT_FOUND}
	}

	committed_u16, c_ok := utf16_len_of_utf8(committed_text)
	marked_u16, m_ok := utf16_len_of_utf8(restored_marked_text)
	if !c_ok || !m_ok || committed_u16 == 0 || marked_u16 == 0 {
		return Undo_Result{status = .Invalid_Input, marked_range = NOT_FOUND_RANGE, target_range = NOT_FOUND_RANGE, expected_marked = NOT_FOUND_RANGE, len_before = NOT_FOUND}
	}
	if sel.location < u64(committed_u16) {
		return Undo_Result{status = .Pre_Text_Mismatch, marked_range = NOT_FOUND_RANGE, target_range = NOT_FOUND_RANGE, expected_marked = NOT_FOUND_RANGE, len_before = NOT_FOUND}
	}

	target := UTF16_Range{
		location = sel.location - u64(committed_u16),
		length   = u64(committed_u16),
	}
	if range_valid(expected_range) && target != expected_range {
		return Undo_Result{status = .Pre_Text_Mismatch, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = NOT_FOUND_RANGE, len_before = NOT_FOUND}
	}
	expected_marked := UTF16_Range{
		location = target.location,
		length   = u64(marked_u16),
	}
	if !range_valid(expected_marked) {
		return Undo_Result{status = .Invalid_Input, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = NOT_FOUND_RANGE, len_before = NOT_FOUND}
	}

	pre := verify_exact(c, target, committed_text, allocator)
	if client_aborted(c) {
		return Undo_Result{status = .Pre_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = NOT_FOUND}
	}
	switch pre {
	case .Ok:
	case .Text_Mismatch:
		return Undo_Result{status = .Pre_Text_Mismatch, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = NOT_FOUND}
	case .Invalid_Range, .Read_Failed, .Range_Mismatch, .Invalid_UTF16:
		return Undo_Result{status = .Pre_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = NOT_FOUND}
	}

	len_before, has_len_before := client_doc_length(c)
	if client_aborted(c) {
		return Undo_Result{status = .Pre_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = NOT_FOUND}
	}
	if has_len_before && len_before < sel.location {
		len_before = NOT_FOUND
		has_len_before = false
	}

	// Read surrounding context around `target` BEFORE set_marked_text so no document read happens while marked (LP10).
	captured_ctx: Context_Result
	has_captured_ctx := false
	defer if has_captured_ctx {
		destroy_context_result(&captured_ctx, allocator)
	}
	if out_ctx != nil {
		captured_ctx = read_context_around(c, target.location, target.location + target.length, allocator, context_range)
		if client_aborted(c) {
			destroy_context_result(&captured_ctx, allocator)
			return Undo_Result{status = .Pre_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = len_before, has_len_before = has_len_before}
		}
		has_captured_ctx = true
	}

	if client_aborted(c) {
		return Undo_Result{status = .Set_Marked_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = len_before, has_len_before = has_len_before}
	}
	sel_in_marked := UTF16_Range{location = u64(marked_u16), length = 0}
	client_cache_invalidate_ranges(c)
	if !c.set_marked_text(c.data, restored_marked_text, sel_in_marked, target) {
		if client_aborted(c) {
			return Undo_Result{status = .Set_Marked_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = len_before, has_len_before = has_len_before}
		}
		mr_fail, mr_fail_ok := c.marked_range(c.data)
		indet := !mr_fail_ok || (range_valid(mr_fail) && mr_fail.length > 0)
		if indet && out_ctx != nil && has_captured_ctx {
			out_ctx^ = captured_ctx
			has_captured_ctx = false
		}
		return Undo_Result{
			status          = .Set_Marked_Failed,
			marked_range    = NOT_FOUND_RANGE,
			target_range    = target,
			expected_marked = expected_marked,
			len_before      = len_before,
			has_len_before  = has_len_before,
			indeterminate   = indet,
		}
	}
	if client_aborted(c) {
		return Undo_Result{status = .Post_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = len_before, has_len_before = has_len_before}
	}

	// Read raw markedRange (before offset adjustment) to measure any IMK location shift.
	mr, mr_ok := c.marked_range(c.data)
	if client_aborted(c) {
		return Undo_Result{status = .Post_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = len_before, has_len_before = has_len_before}
	}

	len_after, has_len_after := client_doc_length(c)
	if client_aborted(c) {
		return Undo_Result{status = .Post_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = len_before, has_len_before = has_len_before}
	}
	has_len_pair := has_len_before && has_len_after
	len_matches_replaced := false
	if has_len_pair && len_before >= target.length && (len_before - target.length) <= (NOT_FOUND - 1) - expected_marked.length {
		len_matches_replaced = (len_after == (len_before - target.length) + expected_marked.length)
	}
	len_matches_ignored := false
	if has_len_pair && len_before <= (NOT_FOUND - 1) - expected_marked.length {
		len_matches_ignored = (len_after == len_before + expected_marked.length)
	}

	if mr_ok && range_valid(mr) && mr == expected_marked && (!has_len_pair || len_matches_replaced) {
		if out_ctx != nil && has_captured_ctx {
			out_ctx^ = captured_ctx
			has_captured_ctx = false
		}
		return Undo_Result{
			status            = .Ok,
			marked_range      = expected_marked,
			target_range      = target,
			expected_marked   = expected_marked,
			marked_loc_offset = 0,
			len_before        = len_before,
			has_len_before    = has_len_before,
		}
	}

	prefix_related := strings.has_prefix(restored_marked_text, committed_text) ||
		strings.has_prefix(committed_text, restored_marked_text)

	if mr_ok && range_valid(mr) {
		if mr.location != target.location {
			// Decide by the document (text at target, selection, and document length before & after),
			// not by the reported markedRange location alone (U4).
			sel_after, has_sel_after := document_selection(c, allocator)
			if client_aborted(c) {
				return Undo_Result{status = .Post_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = len_before, has_len_before = has_len_before}
			}
			sel_replaced := sel_matches_marked(sel_after, has_sel_after, expected_marked)
			target_restored := verify_exact(c, expected_marked, restored_marked_text, allocator) == .Ok
			if client_aborted(c) {
				return Undo_Result{status = .Post_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = len_before, has_len_before = has_len_before}
			}

			// 1. Document proves replacement at expected_marked despite shifted markedRange.
			if mr.length == expected_marked.length && target_restored && sel_replaced && len_matches_replaced {
				offset := i64(mr.location) - i64(expected_marked.location)
				if out_ctx != nil && has_captured_ctx {
					out_ctx^ = captured_ctx
					has_captured_ctx = false
				}
				return Undo_Result{
					status            = .Ok,
					marked_range      = expected_marked,
					target_range      = target,
					expected_marked   = expected_marked,
					marked_loc_offset = offset,
					len_before        = len_before,
					has_len_before    = has_len_before,
				}
			}

			// 2. Document proves replacementRange was ignored (or a disjoint stray mark was placed at mr):
			//    only clear when mr is disjoint from target, holds restored_marked_text, selection
			//    confirms mr (not expected_marked), and document length does not match a replacement.
			mr_disjoint := (mr.location + mr.length <= target.location) ||
				(mr.location >= target.location + target.length)
			sel_at_mr := sel_matches_marked(sel_after, has_sel_after, mr)
			mr_has_restored := mr.length == expected_marked.length &&
				verify_exact(c, mr, restored_marked_text, allocator) == .Ok
			if client_aborted(c) {
				return Undo_Result{status = .Post_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = len_before, has_len_before = has_len_before}
			}

			cursor_loc := target.location + target.length
			ignored_at_cursor := mr.location == cursor_loc &&
				mr_has_restored &&
				sel_at_mr &&
				!sel_replaced &&
				len_matches_ignored &&
				verify_exact(c, target, committed_text, allocator) == .Ok
			if client_aborted(c) {
				return Undo_Result{status = .Post_Read_Failed, marked_range = NOT_FOUND_RANGE, target_range = target, expected_marked = expected_marked, len_before = len_before, has_len_before = has_len_before}
			}

			stray_disjoint := mr_disjoint &&
				mr_has_restored &&
				sel_at_mr &&
				!sel_replaced &&
				(!has_len_pair || !len_matches_replaced)

			if ignored_at_cursor || stray_disjoint {
				client_cache_invalidate_ranges(c)
				cleared := !client_aborted(c) && c.set_marked_text(c.data, "", UTF16_Range{location = 0, length = 0}, NOT_FOUND_RANGE)
				if !cleared && out_ctx != nil && has_captured_ctx {
					out_ctx^ = captured_ctx
					has_captured_ctx = false
				}
				return Undo_Result{
					status          = .Ignored_Replacement_Range,
					marked_range    = NOT_FOUND_RANGE,
					target_range    = target,
					expected_marked = expected_marked,
					len_before      = len_before,
					has_len_before  = has_len_before,
					indeterminate   = !cleared,
				}
			}

			// 3. Document cannot prove either outcome: never clear committed text; stay indeterminate.
			if out_ctx != nil && has_captured_ctx {
				out_ctx^ = captured_ctx
				has_captured_ctx = false
			}
			return Undo_Result{
				status          = .Post_Read_Failed,
				marked_range    = NOT_FOUND_RANGE,
				target_range    = target,
				expected_marked = expected_marked,
				len_before      = len_before,
				has_len_before  = has_len_before,
				indeterminate   = true,
			}
		}
		// mr.location == target.location with mismatched length: committed_text was overwritten.
		// Never wipe the marked text to ""; restore committed_text over the active marked range.
		// When committed_text and restored_marked_text are prefixes of each other, neither clear
		// nor overwrite on mr.length == 0 since prefix overlap makes untouched vs overwritten ambiguous.
		recovered := false
		if mr.length > 0 && c.insert_text != nil {
			client_cache_invalidate_ranges(c)
			recovered = !client_aborted(c) && c.insert_text(c.data, committed_text, NOT_FOUND_RANGE)
		} else if !prefix_related &&
			c.insert_text != nil &&
			verify_exact(c, target, committed_text, allocator) != .Ok &&
			verify_exact(c, expected_marked, restored_marked_text, allocator) == .Ok {
			client_cache_invalidate_ranges(c)
			recovered = !client_aborted(c) && c.insert_text(c.data, committed_text, expected_marked)
		}
		if !recovered && out_ctx != nil && has_captured_ctx {
			out_ctx^ = captured_ctx
			has_captured_ctx = false
		}
		return Undo_Result{
			status          = .Ignored_Replacement_Range,
			marked_range    = NOT_FOUND_RANGE,
			target_range    = target,
			expected_marked = expected_marked,
			len_before      = len_before,
			has_len_before  = has_len_before,
			indeterminate   = !recovered,
		}
	}

	// Post-call marked_range failed (!mr_ok) or returned an invalid range (!range_valid(mr)).
	// Only clear marked text if committed_text is confirmed untouched at target; otherwise
	// restore committed_text if restored_marked_text replaced it, never wiping committed text.
	// When committed_text and restored_marked_text are prefixes of each other, neither clear nor overwrite.
	recovered := false
	if !prefix_related &&
		verify_exact(c, target, committed_text, allocator) == .Ok &&
		verify_exact(c, expected_marked, restored_marked_text, allocator) != .Ok {
		client_cache_invalidate_ranges(c)
		recovered = !client_aborted(c) && c.set_marked_text(c.data, "", UTF16_Range{location = 0, length = 0}, NOT_FOUND_RANGE)
	} else if !prefix_related &&
		c.insert_text != nil &&
		verify_exact(c, target, committed_text, allocator) != .Ok &&
		verify_exact(c, expected_marked, restored_marked_text, allocator) == .Ok {
		client_cache_invalidate_ranges(c)
		recovered = !client_aborted(c) && c.insert_text(c.data, committed_text, expected_marked)
	}
	if !recovered && out_ctx != nil && has_captured_ctx {
		out_ctx^ = captured_ctx
		has_captured_ctx = false
	}
	return Undo_Result{
		status          = .Post_Read_Failed,
		marked_range    = NOT_FOUND_RANGE,
		target_range    = target,
		expected_marked = expected_marked,
		len_before      = len_before,
		has_len_before  = has_len_before,
		indeterminate   = !recovered,
	}
}

// Reconcile an earlier indeterminate undo before another edit, Return, or focus loss (LP1, U4).
// Confirms whether the client actually holds the restored mark (including shifted IMK markedRange
// proven by target text, selection, and document length), confirms the original commit is intact
// with no mark, or leaves the state unresolved so committed text is never cleared or overwritten.
reconcile_indeterminate_undo :: proc(
	c: ^Client,
	committed_text: string,
	restored_marked_text: string,
	target_range: UTF16_Range,
	expected_marked: UTF16_Range,
	allocator := context.allocator,
	len_before: u64 = NOT_FOUND,
	out_offset: ^i64 = nil,
) -> (status: Undo_Reconcile_Status, mr_verified: bool) {
	if out_offset != nil {
		out_offset^ = 0
	}
	if client_aborted(c) {
		return .Still_Unknown, false
	}
	if c.marked_range != nil {
		mr, mr_ok := c.marked_range(c.data)
		if client_aborted(c) {
			return .Still_Unknown, false
		}
		if mr_ok {
			if !range_valid(mr) || mr.length == 0 {
				return .Confirmed_Closed, false
			}
			if mr == expected_marked {
				v := verify_exact(c, expected_marked, restored_marked_text, allocator)
				if client_aborted(c) {
					return .Still_Unknown, false
				}
				if v == .Ok {
					return .Confirmed_Restored, true
				}
				if v == .Text_Mismatch {
					if c.insert_text != nil && !client_aborted(c) {
						client_cache_invalidate_ranges(c)
						if c.insert_text(c.data, committed_text, NOT_FOUND_RANGE) {
							return .Confirmed_Closed, false
						}
					}
					return .Still_Unknown, false
				}
				// markedRange exactly matches expected_marked even though stringFromRange could not read it.
				return .Confirmed_Restored, true
			}
			if mr.location != target_range.location {
				sel_after, has_sel_after := document_selection(c, allocator)
				if client_aborted(c) {
					return .Still_Unknown, false
				}
				len_after, has_len_after := client_doc_length(c)
				if client_aborted(c) {
					return .Still_Unknown, false
				}
				has_len_pair := len_before < NOT_FOUND && has_len_after && range_valid(target_range) && range_valid(expected_marked)
				len_matches_replaced := false
				if has_len_pair && len_before >= target_range.length && (len_before - target_range.length) <= (NOT_FOUND - 1) - expected_marked.length {
					len_matches_replaced = (len_after == (len_before - target_range.length) + expected_marked.length)
				}
				sel_replaced := sel_matches_marked(sel_after, has_sel_after, expected_marked)
				if mr.length == expected_marked.length &&
					sel_replaced &&
					len_matches_replaced &&
					verify_exact(c, expected_marked, restored_marked_text, allocator) == .Ok {
					if out_offset != nil {
						out_offset^ = i64(mr.location) - i64(expected_marked.location)
					}
					return .Confirmed_Restored, true
				}
				if client_aborted(c) {
					return .Still_Unknown, false
				}
				mr_disjoint := range_valid(target_range) &&
					((mr.location + mr.length <= target_range.location) ||
					(mr.location >= target_range.location + target_range.length))
				sel_at_mr := sel_matches_marked(sel_after, has_sel_after, mr)
				if mr_disjoint &&
					mr.length == expected_marked.length &&
					sel_at_mr &&
					!sel_replaced &&
					(!has_len_pair || !len_matches_replaced) &&
					verify_exact(c, mr, restored_marked_text, allocator) == .Ok {
					if c.set_marked_text != nil && !client_aborted(c) {
						client_cache_invalidate_ranges(c)
						if c.set_marked_text(c.data, "", UTF16_Range{location = 0, length = 0}, NOT_FOUND_RANGE) {
							return .Confirmed_Closed, false
						}
					}
				}
				return .Still_Unknown, false
			}
			if c.insert_text != nil && !client_aborted(c) {
				client_cache_invalidate_ranges(c)
				if c.insert_text(c.data, committed_text, NOT_FOUND_RANGE) {
					return .Confirmed_Closed, false
				}
			}
			return .Still_Unknown, false
		}
	}

	// markedRange still unavailable: preserve prohibition against blind prefix recovery.
	prefix_related := strings.has_prefix(restored_marked_text, committed_text) ||
		strings.has_prefix(committed_text, restored_marked_text)
	if !prefix_related && !client_aborted(c) {
		if verify_exact(c, target_range, committed_text, allocator) == .Ok &&
			!client_aborted(c) &&
			verify_exact(c, expected_marked, restored_marked_text, allocator) != .Ok {
			return .Confirmed_Closed, false
		}
		if !client_aborted(c) &&
			verify_exact(c, expected_marked, restored_marked_text, allocator) == .Ok &&
			!client_aborted(c) &&
			verify_exact(c, target_range, committed_text, allocator) != .Ok {
			return .Confirmed_Restored, false
		}
	}
	return .Still_Unknown, false
}

// Set non-empty marked text and classify whether the client accepted, refused, or left it unknown (LP2).
// `direct_ok` is true iff `c.set_marked_text` itself returned true (proving the client accepted
// the new text and selection rather than merely retaining a prior mark after throwing).
set_marked_text_checked_ex :: proc(
	c: ^Client,
	text_utf8: string,
	selection: UTF16_Range,
	replacement: UTF16_Range,
) -> (outcome: Mark_Outcome, direct_ok: bool) {
	if client_aborted(c) || c.set_marked_text == nil {
		return .Unknown, false
	}
	client_cache_invalidate_ranges(c)
	if c.set_marked_text(c.data, text_utf8, selection, replacement) {
		return .Applied, true
	}
	if client_aborted(c) || c.marked_range == nil {
		return .Unknown, false
	}
	mr, mr_ok := client_marked_range(c)
	if client_aborted(c) || !mr_ok {
		return .Unknown, false
	}
	if range_valid(mr) && mr.length > 0 {
		return .Applied, false
	}
	return .Refused, false
}

// Set non-empty marked text and classify whether the client accepted, refused, or left it unknown (LP2).
set_marked_text_checked :: proc(
	c: ^Client,
	text_utf8: string,
	selection: UTF16_Range,
	replacement: UTF16_Range,
) -> Mark_Outcome {
	outcome, _ := set_marked_text_checked_ex(c, text_utf8, selection, replacement)
	return outcome
}

// Clear active marked text safely without deleting an existing selection when no mark is active (LP2).
clear_marked_text_checked :: proc(c: ^Client, mark_known_active: bool) -> Mark_Outcome {
	if client_aborted(c) || c.set_marked_text == nil {
		return .Unknown
	}
	if !mark_known_active {
		if c.marked_range == nil {
			return .Unknown
		}
		mr, mr_ok := client_marked_range(c)
		if client_aborted(c) || !mr_ok {
			return .Unknown
		}
		if !range_valid(mr) || mr.length == 0 {
			return .Applied
		}
	}
	client_cache_invalidate_ranges(c)
	if c.set_marked_text(c.data, "", UTF16_Range{location = 0, length = 0}, NOT_FOUND_RANGE) {
		return .Applied
	}
	if client_aborted(c) || c.marked_range == nil {
		return .Unknown
	}
	mr2, mr2_ok := client_marked_range(c)
	if client_aborted(c) || !mr2_ok {
		return .Unknown
	}
	if !range_valid(mr2) || mr2.length == 0 {
		return .Applied
	}
	return .Refused
}

// Insert committed text with an explicit Confirmed / Failed / Unknown outcome (design 10.4, 14).
// Uses only guarded client calls (respecting Word/Excel/PowerPoint exclusion via document_selection).
// Distinguishes a pre-mutation failure (.Failed) from a post-mutation exception (.Confirmed) and
// returns .Unknown whenever document state cannot be proven, so callers never retry blindly.
// When `out_range` is non-nil, stores the confirmed UTF-16 span of the inserted text on `.Confirmed`
// if document access confirmed the exact post-insertion cursor endpoint (LP4).
insert_text_checked :: proc(
	c: ^Client,
	text_utf8: string,
	allocator := context.allocator,
	out_range: ^UTF16_Range = nil,
) -> Insert_Status {
	if out_range != nil {
		out_range^ = NOT_FOUND_RANGE
	}
	if client_aborted(c) || c.insert_text == nil {
		return .Failed
	}
	if len(text_utf8) == 0 {
		return .Confirmed
	}
	text_u16, len_ok := utf16_len_of_utf8(text_utf8)
	if !len_ok || text_u16 == 0 {
		return .Failed
	}

	mr_before := NOT_FOUND_RANGE
	mr_before_ok := false
	if c.marked_range != nil {
		mr_before, mr_before_ok = client_marked_range(c)
	}
	if client_aborted(c) {
		return .Unknown
	}
	pre_marked := mr_before_ok && range_valid(mr_before) && mr_before.length > 0

	sel_before, doc_before := document_selection(c, allocator)
	if client_aborted(c) {
		return .Unknown
	}
	have_start := false
	expected_start: u64 = 0
	if pre_marked {
		have_start = true
		expected_start = mr_before.location
	} else if doc_before {
		have_start = true
		expected_start = sel_before.location
	}

	client_cache_invalidate_ranges(c)
	if c.insert_text(c.data, text_utf8, NOT_FOUND_RANGE) {
		if out_range != nil && !client_aborted(c) && doc_before && have_start &&
			expected_start <= (NOT_FOUND - 1) - u64(text_u16) {
			sel_after, doc_after := document_selection(c, allocator)
			if !client_aborted(c) && doc_after && sel_after.length == 0 &&
				sel_after.location == expected_start + u64(text_u16) {
				out_range^ = UTF16_Range{location = expected_start, length = u64(text_u16)}
			}
		}
		return .Confirmed
	}
	if client_aborted(c) {
		return .Unknown
	}

	// insert_text returned false (raised an exception or failed). Inspect guarded post-call state.
	mr_after := NOT_FOUND_RANGE
	mr_after_ok := false
	if c.marked_range != nil {
		mr_after, mr_after_ok = client_marked_range(c)
	}
	if client_aborted(c) {
		return .Unknown
	}
	post_marked := mr_after_ok && range_valid(mr_after) && mr_after.length > 0
	sel_after, doc_after := document_selection(c, allocator)
	if client_aborted(c) {
		return .Unknown
	}

	// 1. Definitive pre-mutation failure: marked text remained intact at the exact same range.
	if pre_marked && post_marked && mr_after == mr_before {
		if !doc_before || !doc_after || sel_after == sel_before {
			return .Failed
		}
	}
	// 2. Definitive pre-mutation failure with no marked text: selection/cursor did not move at all
	//    (inserting non-empty text always advances a collapsed cursor or collapses a non-empty selection).
	if !pre_marked && mr_before_ok && mr_after_ok && !post_marked && doc_before && doc_after && sel_after == sel_before {
		return .Failed
	}

	// 3. Definitive post-mutation success: marked text is gone, cursor is collapsed immediately after
	//    expected_start + text_u16, and exact read-back matches text_utf8.
	if have_start && mr_after_ok && !post_marked && doc_after && sel_after.length == 0 {
		if expected_start <= (NOT_FOUND - 1) - u64(text_u16) && sel_after.location == expected_start + u64(text_u16) {
			inserted_range := UTF16_Range{location = expected_start, length = u64(text_u16)}
			if !client_aborted(c) && verify_exact(c, inserted_range, text_utf8, allocator) == .Ok {
				if out_range != nil {
					out_range^ = inserted_range
				}
				return .Confirmed
			}
		}
	}

	return .Unknown
}

// Verify whether UTF-16 offset `boundary` genuinely splits a surrogate pair [boundary-1, boundary+1).
@(private = "file")
has_straddling_surrogate_pair :: proc(c: ^Client, boundary: u64, allocator: runtime.Allocator) -> bool {
	if client_aborted(c) || boundary == 0 || boundary >= NOT_FOUND - 1 {
		return false
	}
	probe := UTF16_Range{location = boundary - 1, length = 2}
	client_cache_invalidate_ranges(c)
	res, ok := c.string_from_range(c.data, probe, allocator)
	defer destroy_string_result(&res, allocator)
	if client_aborted(c) || !ok || !range_valid(res.actual) || res.actual != probe || len(res.units) != 2 {
		return false
	}
	return is_high_surrogate(res.units[0]) && is_low_surrogate(res.units[1])
}

// Trim a valid UTF-8 context string from the far end so it has at most `max_chars` Unicode scalars.
@(private = "file")
trim_context_chars :: proc(s: string, side: Context_Side, max_chars: int, allocator: runtime.Allocator) -> string {
	if len(s) == 0 || max_chars <= 0 {
		return s
	}
	n_runes := utf8.rune_count_in_string(s)
	if n_runes <= max_chars {
		return s
	}
	trimmed_slice: string
	switch side {
	case .Left:
		// Keep the last `max_chars` scalars (closest to the cursor).
		skip := n_runes - max_chars
		off := 0
		for _ in 0 ..< skip {
			_, w := utf8.decode_rune_in_string(s[off:])
			if w <= 0 {
				break
			}
			off += w
		}
		trimmed_slice = s[off:]
	case .Right:
		// Keep the first `max_chars` scalars (closest to the cursor).
		off := 0
		for _ in 0 ..< max_chars {
			_, w := utf8.decode_rune_in_string(s[off:])
			if w <= 0 {
				break
			}
			off += w
		}
		trimmed_slice = s[:off]
	}
	cloned, err := strings.clone(trimmed_slice, allocator)
	delete(s, allocator)
	if err != .None {
		return ""
	}
	return cloned
}

@(private = "file")
has_line_break :: proc(s: string) -> bool {
	for r in s {
		if model.is_context_line_break(r) {
			return true
		}
	}
	return false
}

// Trim a valid UTF-8 context string at the nearest line break ('\n', '\r', U+2028, or U+2029) away from the cursor.
@(private = "file")
trim_context_to_line :: proc(s: string, side: Context_Side, allocator: runtime.Allocator) -> string {
	if len(s) == 0 {
		return s
	}
	sub := s
	switch side {
	case .Left:
		start := 0
		pos := len(s)
		for pos > 0 {
			r, w := utf8.decode_last_rune_in_string(s[:pos])
			if w <= 0 {
				break
			}
			if model.is_context_line_break(r) {
				start = pos
				break
			}
			pos -= w
		}
		if start == 0 {
			return s
		}
		sub = s[start:]
	case .Right:
		end := len(s)
		pos := 0
		for pos < len(s) {
			r, w := utf8.decode_rune_in_string(s[pos:])
			if w <= 0 {
				break
			}
			if model.is_context_line_break(r) {
				end = pos
				break
			}
			pos += w
		}
		if end == len(s) {
			return s
		}
		sub = s[:end]
	}
	if len(sub) == 0 {
		delete(s, allocator)
		return ""
	}
	cloned, err := strings.clone(sub, allocator)
	delete(s, allocator)
	if err != .None {
		return ""
	}
	return cloned
}

@(private = "file")
read_context_side_chars :: proc(
	c: ^Client,
	cursor: u64,
	side: Context_Side,
	cr: model.Context_Range,
	allocator: runtime.Allocator,
) -> (string, bool) {
	if client_aborted(c) {
		return "", false
	}
	avail := cursor if side == .Left else (NOT_FOUND - 1) - cursor
	if avail == 0 {
		return "", false
	}
	max_chars := model.context_range_limit(cr)
	is_line := model.context_range_is_line(cr)
	want1 := min(avail, u64(max_chars))
	req1 := UTF16_Range{location = cursor - want1, length = want1} if side == .Left else UTF16_Range{location = cursor, length = want1}
	s1, chars1, pairs1, ok1 := read_context_side_once(c, req1, side, allocator)
	if client_aborted(c) {
		if len(s1) > 0 {
			delete(s1, allocator)
		}
		return "", false
	}
	if !ok1 || len(s1) == 0 {
		return "", false
	}

	// When supplementary characters (2 UTF-16 units each) reduced the character count below max_chars
	// (without already hitting a line break) and more document units exist on this side, perform one
	// wider bounded read (up to 2 * max_chars UTF-16 units) so up to max_chars Unicode characters are
	// recovered (LP11). If the wider read fails (e.g. throw_past_end), retain the validated first pass.
	if pairs1 > 0 && chars1 < max_chars && (!is_line || !has_line_break(s1)) && avail > want1 && !client_aborted(c) {
		want2 := min(avail, u64(max_chars * 2))
		req2 := UTF16_Range{location = cursor - want2, length = want2} if side == .Left else UTF16_Range{location = cursor, length = want2}
		s2, _, _, ok2 := read_context_side_once(c, req2, side, allocator)
		if client_aborted(c) {
			if len(s2) > 0 {
				delete(s2, allocator)
			}
			delete(s1, allocator)
			return "", false
		}
		if ok2 && len(s2) > 0 {
			delete(s1, allocator)
			s1 = s2
		}
	}

	if is_line {
		s1 = trim_context_to_line(s1, side, allocator)
	}
	return trim_context_chars(s1, side, max_chars, allocator), true
}

@(private = "file")
read_context_side_once :: proc(
	c: ^Client,
	req: UTF16_Range,
	side: Context_Side,
	allocator: runtime.Allocator,
) -> (decoded: string, char_count: int, surrogate_pairs: int, ok: bool) {
	if client_aborted(c) {
		return "", 0, 0, false
	}
	client_cache_invalidate_ranges(c)
	res, rok := c.string_from_range(c.data, req, allocator)
	defer destroy_string_result(&res, allocator)
	if client_aborted(c) || !rok {
		return "", 0, 0, false
	}
	if !range_valid(res.actual) {
		return "", 0, 0, false
	}
	if u64(len(res.units)) != res.actual.length {
		return "", 0, 0, false
	}
	if res.actual.length == 0 {
		return "", 0, 0, false
	}

	req_start := req.location
	req_end := req.location + req.length
	actual_start := res.actual.location
	actual_end := res.actual.location + res.actual.length

	switch side {
	case .Left:
		// Must overlap the left side and start no earlier than req_start - 1 (far-end surrogate expansion).
		min_start := req_start > 0 ? req_start - 1 : 0
		if actual_start >= req_end || actual_start < min_start {
			return "", 0, 0, false
		}
		// Require exact cursor adjacency unless +/-1 is demonstrated to be a split surrogate pair (LP11).
		if actual_end == req_end {
			// exact adjacency
		} else if actual_end == req_end + 1 {
			n := len(res.units)
			if n < 2 || !is_high_surrogate(res.units[n - 2]) || !is_low_surrogate(res.units[n - 1]) {
				return "", 0, 0, false
			}
		} else if actual_end + 1 == req_end {
			if !has_straddling_surrogate_pair(c, req_end, allocator) {
				return "", 0, 0, false
			}
		} else {
			return "", 0, 0, false
		}
	case .Right:
		// Must overlap the right side and end no later than req_end + 1 (far-end surrogate expansion).
		max_end := req_end < NOT_FOUND - 1 ? req_end + 1 : NOT_FOUND - 1
		if actual_end <= req_start || actual_end > max_end {
			return "", 0, 0, false
		}
		// Require exact cursor adjacency unless +/-1 is demonstrated to be a split surrogate pair (LP11).
		if actual_start == req_start {
			// exact adjacency
		} else if actual_start + 1 == req_start {
			if len(res.units) < 2 || !is_high_surrogate(res.units[0]) || !is_low_surrogate(res.units[1]) {
				return "", 0, 0, false
			}
		} else if actual_start == req_start + 1 {
			if !has_straddling_surrogate_pair(c, req_start, allocator) {
				return "", 0, 0, false
			}
		} else {
			return "", 0, 0, false
		}
	}

	// Cut off a broken half surrogate pair at either end (design 10.4).
	units := res.units
	if has_broken_leading_surrogate(units) {
		units = units[1:]
	}
	if has_broken_trailing_surrogate(units) {
		units = units[:len(units) - 1]
	}
	if len(units) == 0 {
		return "", 0, 0, false
	}

	str, dec_ok := decode_utf16_strict(units, allocator)
	if !dec_ok {
		return "", 0, 0, false
	}
	u16_len, len_ok := utf16_len_of_utf8(str)
	if !len_ok || u64(u16_len) != u64(len(units)) {
		if len(str) > 0 {
			delete(str, allocator)
		}
		return "", 0, 0, false
	}
	chars := utf8.rune_count_in_string(str)
	pairs := len(units) - chars
	if pairs < 0 {
		pairs = 0
	}
	return str, chars, pairs, true
}

@(private = "file")
is_high_surrogate :: proc(u: u16) -> bool {
	return u >= 0xD800 && u <= 0xDBFF
}

@(private = "file")
is_low_surrogate :: proc(u: u16) -> bool {
	return u >= 0xDC00 && u <= 0xDFFF
}

@(private = "file")
has_broken_leading_surrogate :: proc(units: []u16) -> bool {
	if len(units) == 0 {
		return false
	}
	first := units[0]
	if is_low_surrogate(first) {
		return true
	}
	if is_high_surrogate(first) {
		return len(units) == 1 || !is_low_surrogate(units[1])
	}
	return false
}

@(private = "file")
has_broken_trailing_surrogate :: proc(units: []u16) -> bool {
	if len(units) == 0 {
		return false
	}
	last := units[len(units) - 1]
	if is_high_surrogate(last) {
		return true
	}
	if is_low_surrogate(last) {
		return len(units) == 1 || !is_high_surrogate(units[len(units) - 2])
	}
	return false
}

// Decode well-formed UTF-16 code units into an owned UTF-8 string.
// Returns `ok = false` on any lone surrogate, size over MAX_TEXT_BYTES, or allocation failure.
@(private)
decode_utf16_strict :: proc(units: []u16, allocator: runtime.Allocator) -> (str: string, ok: bool) {
	if len(units) == 0 {
		return "", true
	}

	// Pass 1: validate every surrogate pair and compute exact UTF-8 byte length.
	byte_len := 0
	i := 0
	for i < len(units) {
		u := units[i]
		if is_high_surrogate(u) {
			if i + 1 >= len(units) || !is_low_surrogate(units[i + 1]) {
				return "", false
			}
			byte_len += 4
			i += 2
		} else if is_low_surrogate(u) {
			return "", false
		} else {
			if u < 0x80 {
				byte_len += 1
			} else if u < 0x800 {
				byte_len += 2
			} else {
				byte_len += 3
			}
			i += 1
		}
		if byte_len > int(text.MAX_TEXT_BYTES) {
			return "", false
		}
	}

	// Pass 2: encode directly into an exact-size owned buffer.
	buf, alloc_err := make([]u8, byte_len, allocator)
	if alloc_err != .None {
		return "", false
	}

	out_len := 0
	i = 0
	for i < len(units) {
		u := units[i]
		r: rune
		if is_high_surrogate(u) {
			r = utf16.decode_surrogate_pair(rune(u), rune(units[i + 1]))
			i += 2
		} else {
			r = rune(u)
			i += 1
		}
		enc, n := utf8.encode_rune(r)
		if n <= 0 || out_len + n > len(buf) {
			delete(buf, allocator)
			return "", false
		}
		copy(buf[out_len:out_len + n], enc[:n])
		out_len += n
	}
	if out_len != byte_len {
		delete(buf, allocator)
		return "", false
	}
	return string(buf), true
}

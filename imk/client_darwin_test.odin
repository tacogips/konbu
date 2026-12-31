#+test
#+build darwin
package imk

import "base:intrinsics"
import "base:runtime"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"

foreign import objc_test_lib "system:objc"

@(private = "file", default_calling_convention = "c")
foreign objc_test_lib {
	class_addMethod :: proc(cls: NS.Class, name: NS.SEL, imp: rawptr, types: cstring) -> bool ---
}

@(private = "file")
Id :: ^NS.Object

@(private = "file")
Mock_State :: struct {
	throw_all:        bool,
	supports_prop:    bool,
	bundle_id:        string,
	sel_range:        NS.Range,
	marked_range:     NS.Range,
	doc_length:       NS.Integer,
	str_units:        []u16,
	str_actual:       NS.Range,
	write_actual:     bool,
	window_level:     i32,
	first_rect:       NS.Rect,
	first_actual:     NS.Range,
	attr_rect:        NS.Rect,
	attr_throw:       bool,
	last_attr_index:  NS.UInteger,
	attr_calls:       int,
	last_first_req:   NS.Range,
	first_rect_calls: int,
	selected_calls:    int,
	marked_calls:      int,
	length_calls:      int,
	insert_calls:      int,
	set_marked_calls:  int,
	select_mode_calls: int,
	last_mode_buf:     [128]u8,
	last_mode_len:     int,
	last_rep_range:    NS.Range,
	last_sel_range:    NS.Range,
}

@(private = "file")
g_mock: Mock_State
@(private = "file")
g_mock_cls: NS.Class

@(private = "file")
nsstring_from_utf8 :: proc(s: string) -> rawptr {
	cls := Id(ObjC.objc_lookUpClass("NSString"))
	obj := intrinsics.objc_send(Id, cls, "alloc")
	// NSUTF8StringEncoding = 4
	obj = intrinsics.objc_send(
		Id,
		obj,
		"initWithBytes:length:encoding:",
		raw_data(s),
		NS.UInteger(len(s)),
		NS.UInteger(4),
	)
	return rawptr(intrinsics.objc_send(Id, obj, "autorelease"))
}

@(private = "file")
nsstring_from_utf16 :: proc(units: []u16) -> rawptr {
	cls := Id(ObjC.objc_lookUpClass("NSString"))
	obj := intrinsics.objc_send(Id, cls, "alloc")
	obj = intrinsics.objc_send(
		Id,
		obj,
		"initWithCharacters:length:",
		raw_data(units),
		NS.UInteger(len(units)),
	)
	return rawptr(intrinsics.objc_send(Id, obj, "autorelease"))
}

@(private = "file")
raise_nsexception :: proc() {
	exc_cls := Id(ObjC.objc_lookUpClass("NSException"))
	name := Id(nsstring_from_utf8("NSRangeException"))
	reason := Id(nsstring_from_utf8("synthetic client failure"))
	exc := intrinsics.objc_send(Id, exc_cls, "exceptionWithName:reason:userInfo:", name, reason, Id(nil))
	intrinsics.objc_send(nil, exc, "raise")
}

@(private = "file")
imp_supports_property :: proc "c" (self: rawptr, _cmd: NS.SEL, prop: u32) -> bool {
	context = runtime.default_context()
	if g_mock.throw_all {
		raise_nsexception()
	}
	return prop == TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS && g_mock.supports_prop
}

@(private = "file")
imp_bundle_identifier :: proc "c" (self: rawptr, _cmd: NS.SEL) -> rawptr {
	context = runtime.default_context()
	if g_mock.throw_all {
		raise_nsexception()
	}
	if len(g_mock.bundle_id) == 0 {
		return nil
	}
	return nsstring_from_utf8(g_mock.bundle_id)
}

@(private = "file")
imp_selected_range :: proc "c" (self: rawptr, _cmd: NS.SEL) -> NS.Range {
	context = runtime.default_context()
	g_mock.selected_calls += 1
	if g_mock.throw_all {
		raise_nsexception()
	}
	return g_mock.sel_range
}

@(private = "file")
imp_marked_range :: proc "c" (self: rawptr, _cmd: NS.SEL) -> NS.Range {
	context = runtime.default_context()
	g_mock.marked_calls += 1
	if g_mock.throw_all {
		raise_nsexception()
	}
	return g_mock.marked_range
}

@(private = "file")
imp_length :: proc "c" (self: rawptr, _cmd: NS.SEL) -> NS.Integer {
	context = runtime.default_context()
	g_mock.length_calls += 1
	if g_mock.throw_all {
		raise_nsexception()
	}
	return g_mock.doc_length
}

@(private = "file")
imp_attributes_for_char_index :: proc "c" (
	self: rawptr,
	_cmd: NS.SEL,
	idx: NS.UInteger,
	line_rect: ^NS.Rect,
) -> rawptr {
	context = runtime.default_context()
	g_mock.attr_calls += 1
	g_mock.last_attr_index = idx
	if g_mock.throw_all || g_mock.attr_throw {
		raise_nsexception()
	}
	if line_rect != nil {
		line_rect^ = g_mock.attr_rect
	}
	return nil
}

@(private = "file")
imp_string_from_range :: proc "c" (
	self: rawptr,
	_cmd: NS.SEL,
	req: NS.Range,
	actual: ^NS.Range,
) -> rawptr {
	context = runtime.default_context()
	if g_mock.throw_all {
		raise_nsexception()
	}
	if g_mock.write_actual && actual != nil {
		actual^ = g_mock.str_actual
	}
	return nsstring_from_utf16(g_mock.str_units)
}

@(private = "file")
imp_insert_text :: proc "c" (self: rawptr, _cmd: NS.SEL, str: rawptr, rep: NS.Range) {
	context = runtime.default_context()
	g_mock.insert_calls += 1
	g_mock.last_rep_range = rep
	if g_mock.throw_all {
		raise_nsexception()
	}
}

@(private = "file")
imp_set_marked_text :: proc "c" (
	self: rawptr,
	_cmd: NS.SEL,
	str: rawptr,
	sel: NS.Range,
	rep: NS.Range,
) {
	context = runtime.default_context()
	g_mock.set_marked_calls += 1
	g_mock.last_sel_range = sel
	g_mock.last_rep_range = rep
	if g_mock.throw_all {
		raise_nsexception()
	}
}

@(private = "file")
imp_select_input_mode :: proc "c" (self: rawptr, _cmd: NS.SEL, mode_obj: rawptr) {
	context = runtime.default_context()
	g_mock.select_mode_calls += 1
	if g_mock.throw_all {
		raise_nsexception()
	}
	if mode_obj != nil {
		if s, ok := copy_nsstring_utf8(mode_obj, g_mock.last_mode_buf[:]); ok {
			g_mock.last_mode_len = len(s)
		}
	}
}

@(private = "file")
imp_window_level :: proc "c" (self: rawptr, _cmd: NS.SEL) -> i32 {
	context = runtime.default_context()
	if g_mock.throw_all {
		raise_nsexception()
	}
	return g_mock.window_level
}

@(private = "file")
imp_first_rect :: proc "c" (
	self: rawptr,
	_cmd: NS.SEL,
	req: NS.Range,
	actual: ^NS.Range,
) -> NS.Rect {
	context = runtime.default_context()
	g_mock.first_rect_calls += 1
	g_mock.last_first_req = req
	if g_mock.throw_all {
		raise_nsexception()
	}
	if actual != nil {
		actual^ = g_mock.first_actual
	}
	return g_mock.first_rect
}

@(private = "file")
ensure_mock_class :: proc() -> NS.Class {
	if g_mock_cls != nil {
		return g_mock_cls
	}
	existing := ObjC.objc_lookUpClass("KonbuMockIMKClient")
	if existing != nil {
		g_mock_cls = existing
		return g_mock_cls
	}
	super_cls := ObjC.objc_lookUpClass("NSObject")
	cls := ObjC.objc_allocateClassPair(super_cls, "KonbuMockIMKClient", 0)
	_ = class_addMethod(cls, ObjC.sel_registerName("supportsProperty:"), rawptr(imp_supports_property), "B@:I")
	_ = class_addMethod(cls, ObjC.sel_registerName("bundleIdentifier"), rawptr(imp_bundle_identifier), "@@:")
	_ = class_addMethod(cls, ObjC.sel_registerName("selectedRange"), rawptr(imp_selected_range), "{_NSRange=QQ}@:")
	_ = class_addMethod(cls, ObjC.sel_registerName("markedRange"), rawptr(imp_marked_range), "{_NSRange=QQ}@:")
	_ = class_addMethod(cls, ObjC.sel_registerName("length"), rawptr(imp_length), "q@:")
	_ = class_addMethod(
		cls,
		ObjC.sel_registerName("attributesForCharacterIndex:lineHeightRectangle:"),
		rawptr(imp_attributes_for_char_index),
		"@@:Q^{CGRect={CGPoint=dd}{CGSize=dd}}",
	)
	_ = class_addMethod(
		cls,
		ObjC.sel_registerName("stringFromRange:actualRange:"),
		rawptr(imp_string_from_range),
		"@@:{_NSRange=QQ}^{_NSRange=QQ}",
	)
	_ = class_addMethod(
		cls,
		ObjC.sel_registerName("insertText:replacementRange:"),
		rawptr(imp_insert_text),
		"v@:@{_NSRange=QQ}",
	)
	_ = class_addMethod(
		cls,
		ObjC.sel_registerName("setMarkedText:selectionRange:replacementRange:"),
		rawptr(imp_set_marked_text),
		"v@:@{_NSRange=QQ}{_NSRange=QQ}",
	)
	_ = class_addMethod(cls, ObjC.sel_registerName("selectInputMode:"), rawptr(imp_select_input_mode), "v@:@")
	_ = class_addMethod(cls, ObjC.sel_registerName("windowLevel"), rawptr(imp_window_level), "i@:")
	_ = class_addMethod(
		cls,
		ObjC.sel_registerName("firstRectForCharacterRange:actualRange:"),
		rawptr(imp_first_rect),
		"{CGRect={CGPoint=dd}{CGSize=dd}}@:{_NSRange=QQ}^{_NSRange=QQ}",
	)
	ObjC.objc_registerClassPair(cls)
	g_mock_cls = cls
	return cls
}

@(private = "file")
new_mock_client :: proc() -> rawptr {
	cls := ensure_mock_class()
	return rawptr(intrinsics.objc_send(Id, Id(cls), "new"))
}

@(private = "file")
release_objc :: proc(obj: rawptr) {
	if obj == nil {
		return
	}
	intrinsics.objc_send(nil, Id(obj), "release")
}

@(test)
test_client_call_catches_exceptions_all_methods :: proc(t: ^testing.T) {
	obj := new_mock_client()
	defer release_objc(obj)
	defer g_mock = {}

	g_mock = Mock_State{throw_all = true}
	c := objc_client(obj)

	_, ok1 := c.supports_property(c.data, TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS)
	testing.expect(t, !ok1)

	bid, ok2 := c.bundle_identifier(c.data, context.allocator)
	testing.expect(t, !ok2)
	testing.expect_value(t, bid, "")

	_, ok3 := c.selected_range(c.data)
	testing.expect(t, !ok3)

	_, ok4 := c.marked_range(c.data)
	testing.expect(t, !ok4)

	_, ok4b := c.length(c.data)
	testing.expect(t, !ok4b)

	sr, ok5 := c.string_from_range(c.data, UTF16_Range{0, 5}, context.allocator)
	testing.expect(t, !ok5)
	testing.expect_value(t, sr.actual, NOT_FOUND_RANGE)
	destroy_string_result(&sr)

	ok6 := c.insert_text(c.data, "今日", UTF16_Range{0, 2})
	testing.expect(t, !ok6)

	ok7 := c.set_marked_text(c.data, "きょう", UTF16_Range{3, 0}, UTF16_Range{0, 2})
	testing.expect(t, !ok7)

	_, ok8 := c.window_level(c.data)
	testing.expect(t, !ok8)

	_, _, ok9 := c.first_rect(c.data, UTF16_Range{0, 1})
	testing.expect(t, !ok9)

	// High-level rules stay safe when ObjC client throws.
	ctx := read_context(&c)
	testing.expect(t, !ctx.supported)
	destroy_context_result(&ctx)

	rep := replace_exact(&c, UTF16_Range{0, 2}, "今日", "昨日")
	testing.expect_value(t, rep.status, Replace_Status.No_Document_Access)

	undo := undo_commit(&c, "今日", "きょう")
	testing.expect_value(t, undo.status, Undo_Status.No_Document_Access)

	// Nil client object also fails cleanly without crashing.
	nil_c := objc_client(nil)
	_, nok := nil_c.selected_range(nil_c.data)
	testing.expect(t, !nok)
}

@(test)
test_client_call_roundtrip_nsstring_surrogates_and_exclusions :: proc(t: ^testing.T) {
	obj := new_mock_client()
	defer release_objc(obj)
	defer g_mock = {}

	c := objc_client(obj)

	// 1. Roundtrip normal UTF-16 including BMP + emoji ("あ😀い" -> 0x3042, 0xD83D, 0xDE00, 0x3044).
	units := [4]u16{0x3042, 0xD83D, 0xDE00, 0x3044}
	g_mock = Mock_State{
		throw_all     = false,
		supports_prop = true,
		bundle_id     = "com.apple.TextEdit",
		sel_range     = NS.Range{location = 4, length = 0},
		marked_range  = NS.Range{location = NS.UInteger(NOT_FOUND), length = NS.UInteger(NOT_FOUND)},
		str_units     = units[:],
		str_actual    = NS.Range{location = 0, length = 4},
		write_actual  = true,
		window_level  = 25,
		first_rect    = NS.Rect{origin = NS.Point{x = 12.5, y = 34.0}, size = NS.Size{width = 1.0, height = 18.0}},
		first_actual  = NS.Range{location = 4, length = 1},
	}

	got, st := read_range_exact(&c, UTF16_Range{0, 4})
	testing.expect_value(t, st, Exact_Status.Ok)
	testing.expect_value(t, got, "あ😀い")
	delete(got)

	lvl, lvl_ok := c.window_level(c.data)
	testing.expect(t, lvl_ok)
	testing.expect_value(t, lvl, i32(25))

	rect, act, rect_ok := c.first_rect(c.data, UTF16_Range{4, 1})
	testing.expect(t, rect_ok)
	testing.expect_value(t, rect, Rect{x = 12.5, y = 16.0, w = 1.0, h = 18.0})
	testing.expect_value(t, act, UTF16_Range{4, 1})

	testing.expect(t, c.insert_text(c.data, "漢", UTF16_Range{0, 1}))
	testing.expect_value(t, g_mock.insert_calls, 1)
	testing.expect_value(t, u64(g_mock.last_rep_range.location), u64(0))
	testing.expect_value(t, u64(g_mock.last_rep_range.length), u64(1))

	// 2. Unwritten actualRange stays NOT_FOUND_RANGE (preset by client_call.m).
	g_mock.write_actual = false
	sr, sr_ok := c.string_from_range(c.data, UTF16_Range{0, 4}, context.allocator)
	testing.expect(t, sr_ok)
	testing.expect_value(t, sr.actual, NOT_FOUND_RANGE)
	destroy_string_result(&sr)

	// 3. Broken half surrogate pair in real NSString: stripped in context mode, rejected in exact mode.
	broken_left := [3]u16{0xDE00, 0x3042, 0x3044} // lone low surrogate + "あい"
	g_mock.str_units = broken_left[:]
	g_mock.str_actual = NS.Range{location = 1, length = 3}
	g_mock.write_actual = true
	g_mock.sel_range = NS.Range{location = 4, length = 0}

	_, ex_st := read_range_exact(&c, UTF16_Range{1, 3})
	testing.expect_value(t, ex_st, Exact_Status.Invalid_UTF16)

	ctx := read_context(&c)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, "あい")
	// Right side returns str_actual {1, 3} which does not start near 4 -> rejected to "".
	testing.expect_value(t, ctx.right, "")
	destroy_context_result(&ctx)

	// 4. Word, Excel and PowerPoint bundle IDs never call selectedRange on real ObjC object.
	for bid in ([3]string{"com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint"}) {
		g_mock.bundle_id = bid
		g_mock.selected_calls = 0
		testing.expect(t, !supports_document_access(&c))
		ctx_off := read_context(&c)
		testing.expect(t, !ctx_off.supported)
		destroy_context_result(&ctx_off)
		testing.expect_value(t, g_mock.selected_calls, 0)
	}
}

@(test)
test_client_call_length_and_first_rect_shifted_marked_range :: proc(t: ^testing.T) {
	obj := new_mock_client()
	defer release_objc(obj)
	defer g_mock = {}

	c := objc_client(obj)

	// 1. konbu_client_length normal, negative, and NSNotFound.
	g_mock = Mock_State{doc_length = 8}
	n, lok := c.length(c.data)
	testing.expect(t, lok)
	testing.expect_value(t, n, u64(8))

	g_mock.doc_length = -1
	n2, lok2 := c.length(c.data)
	testing.expect(t, lok2)
	testing.expect_value(t, n2, NOT_FOUND)

	g_mock.doc_length = NS.Integer(NOT_FOUND)
	n3, lok3 := c.length(c.data)
	testing.expect(t, lok3)
	testing.expect_value(t, n3, NOT_FOUND)

	// 2. U4: After undo of {5,2} -> "きかい" {5,3}, IMK reports raw markedRange {7,3} (offset +2).
	//    konbu_client_first_rect adjusts raw markedRange by marked_offset = +2 so
	//    attributesForCharacterIndex: receives the true inline segment index (0 for {5,3}, 2 for {7,1}).
	g_mock = Mock_State{
		marked_range = NS.Range{location = 7, length = 3},
		attr_rect    = NS.Rect{origin = NS.Point{x = 120.0, y = 340.0}, size = NS.Size{width = 1.0, height = 18.0}},
		first_rect   = NS.Rect{origin = NS.Point{x = 999.0, y = 999.0}, size = NS.Size{width = 2.0, height = 16.0}},
		first_actual = NS.Range{location = 5, length = 3},
	}
	c.marked_loc_offset = 2

	// Segment 0 at true document {5, 3} -> inline index 0.
	r0, act0, ok0 := client_first_rect(&c, UTF16_Range{location = 5, length = 3})
	testing.expect(t, ok0)
	testing.expect_value(t, g_mock.attr_calls, 1)
	testing.expect_value(t, u64(g_mock.last_attr_index), u64(0))
	testing.expect_value(t, g_mock.first_rect_calls, 0)
	testing.expect_value(t, r0, Rect{x = 120.0, y = 340.0, w = 1.0, h = 18.0})
	testing.expect_value(t, act0, UTF16_Range{location = 5, length = 0})

	// Segment 1 at true document {7, 1} -> inline index 2 (NOT 0!).
	r1, act1, ok1 := client_first_rect(&c, UTF16_Range{location = 7, length = 1})
	testing.expect(t, ok1)
	testing.expect_value(t, g_mock.attr_calls, 2)
	testing.expect_value(t, u64(g_mock.last_attr_index), u64(2))
	testing.expect_value(t, g_mock.first_rect_calls, 0)
	testing.expect_value(t, r1, Rect{x = 120.0, y = 340.0, w = 1.0, h = 18.0})
	testing.expect_value(t, act1, UTF16_Range{location = 7, length = 0})

	// 3. When attributesForCharacterIndex: throws, fallback calls firstRectForCharacterRange:
	//    with the true document range {5, 3} (NOT shifted {7, 3}).
	g_mock.attr_throw = true
	rf, actf, okf := client_first_rect(&c, UTF16_Range{location = 5, length = 3})
	testing.expect(t, okf)
	testing.expect_value(t, g_mock.first_rect_calls, 1)
	testing.expect_value(t, u64(g_mock.last_first_req.location), u64(5))
	testing.expect_value(t, u64(g_mock.last_first_req.length), u64(3))
	// The bottom edge is one height below the origin that InputMethodKit delivers.
	testing.expect_value(t, rf, Rect{x = 999.0, y = 983.0, w = 2.0, h = 16.0})
	testing.expect_value(t, actf, UTF16_Range{location = 5, length = 3})

	// 4. Document selection anchor (len == 0) bypasses attributesForCharacterIndex: and uses absolute range.
	g_mock.attr_throw = false
	g_mock.attr_calls = 0
	g_mock.first_rect_calls = 0
	_, _, oks := client_first_rect(&c, UTF16_Range{location = 5, length = 0})
	testing.expect(t, oks)
	testing.expect_value(t, g_mock.attr_calls, 0)
	testing.expect_value(t, g_mock.first_rect_calls, 1)
	testing.expect_value(t, u64(g_mock.last_first_req.location), u64(5))

	// 5. With a per-callback Client_Callback_Cache holding marked_range, client_first_rect
	//    forwards the cached range to konbu_client_first_rect and makes ZERO extra ObjC markedRange calls!
	cache := Client_Callback_Cache{}
	c.cache = &cache
	g_mock.marked_calls = 0
	g_mock.attr_calls = 0
	mr_cached, mr_cached_ok := client_marked_range(&c)
	testing.expect(t, mr_cached_ok)
	testing.expect_value(t, mr_cached, UTF16_Range{location = 5, length = 3})
	testing.expect_value(t, g_mock.marked_calls, 1)
	rc, actc, okc := client_first_rect(&c, UTF16_Range{location = 7, length = 1})
	testing.expect(t, okc)
	testing.expect_value(t, g_mock.marked_calls, 1) // ZERO extra markedRange calls in client_call.m!
	testing.expect_value(t, g_mock.attr_calls, 1)
	testing.expect_value(t, u64(g_mock.last_attr_index), u64(2))
	testing.expect_value(t, rc, Rect{x = 120.0, y = 340.0, w = 1.0, h = 18.0})
	testing.expect_value(t, actc, UTF16_Range{location = 7, length = 0})
	c.cache = nil
}

@(test)
test_client_call_select_input_mode_and_unimplemented :: proc(t: ^testing.T) {
	obj := new_mock_client()
	defer release_objc(obj)
	defer g_mock = {}

	c := objc_client(obj)

	// 1. Delivers each Konbu mode identifier cleanly over ObjC selectInputMode:.
	for mode_id in ([3]string{INPUT_MODE_JAPANESE, INPUT_MODE_KANA, INPUT_MODE_ROMAN}) {
		g_mock = Mock_State{}
		testing.expect(t, c.select_input_mode(c.data, mode_id))
		testing.expect_value(t, g_mock.select_mode_calls, 1)
		testing.expect_value(t, string(g_mock.last_mode_buf[:g_mock.last_mode_len]), mode_id)
	}

	// 2. Empty mode string or nil client returns false without calling ObjC.
	g_mock = Mock_State{}
	testing.expect(t, !c.select_input_mode(c.data, ""))
	testing.expect(t, !c.select_input_mode(nil, INPUT_MODE_KANA))
	testing.expect_value(t, g_mock.select_mode_calls, 0)

	// 3. Throwing client is caught cleanly and returns false.
	g_mock = Mock_State{throw_all = true}
	testing.expect(t, !c.select_input_mode(c.data, INPUT_MODE_KANA))
	testing.expect_value(t, g_mock.select_mode_calls, 1)

	// 4. Client object that does not answer selectInputMode: returns false without crashing.
	ns_obj_cls := ObjC.objc_lookUpClass("NSObject")
	plain := intrinsics.objc_send(Id, Id(ns_obj_cls), "alloc")
	plain = intrinsics.objc_send(Id, plain, "init")
	defer release_objc(rawptr(plain))
	c_plain := objc_client(rawptr(plain))
	testing.expect(t, !c_plain.select_input_mode(c_plain.data, INPUT_MODE_KANA))
}

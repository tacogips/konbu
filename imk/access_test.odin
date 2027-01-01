#+test
package imk

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/text"
import "konbu:model"

@(private = "file")
make_repeated :: proc(unit: string, count: int) -> string {
	b := strings.builder_make()
	for _ in 0 ..< count {
		strings.write_string(&b, unit)
	}
	return strings.to_string(b)
}

@(test)
test_context_normal_and_boundaries :: proc(t: ^testing.T) {
	// Empty document.
	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	ctx := read_context(&c)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, "")
	testing.expect_value(t, ctx.right, "")
	destroy_context_result(&ctx)

	// Document with Japanese, ASCII and 4-byte emoji.
	fake_client_destroy(&fc)
	doc := "今日は😀良い天気です。"
	testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	c = fake_client_table(&fc)

	// Place cursor right after "今日は😀" (byte offset: 9 + 4 = 13).
	fake_client_set_cursor_byte(&fc, 13)
	ctx = read_context(&c)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, "今日は😀")
	testing.expect_value(t, ctx.right, "良い天気です。")
	destroy_context_result(&ctx)

	// Non-empty selection over "良い" (bytes 13..19): left before selection, right after selection.
	fake_client_set_selection_bytes(&fc, 13, 6)
	ctx = read_context(&c)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, "今日は😀")
	testing.expect_value(t, ctx.right, "天気です。")
	destroy_context_result(&ctx)

	// While marked text exists, surrounding text must NOT be read (design 12).
	testing.expect(t, c.set_marked_text(c.data, "仮", UTF16_Range{1, 0}, NOT_FOUND_RANGE))
	ctx = read_context(&c)
	testing.expect(t, !ctx.supported)
	testing.expect_value(t, ctx.left, "")
	testing.expect_value(t, ctx.right, "")
	destroy_context_result(&ctx)
}

@(test)
test_no_document_access :: proc(t: ^testing.T) {
	configs := [2]Fake_Client_Config{
		{bundle_id = "com.example.NoAccess", no_document_access = true},
		{bundle_id = "com.example.NotFoundSel", selected_range_not_found = true},
	}

	for cfg in configs {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日は晴れ", cfg))
		c := fake_client_table(&fc)

		testing.expect(t, !supports_document_access(&c))

		ctx := read_context(&c)
		testing.expect(t, !ctx.supported)
		testing.expect_value(t, ctx.left, "")
		testing.expect_value(t, ctx.right, "")
		destroy_context_result(&ctx)

		rep := replace_exact(&c, UTF16_Range{0, 2}, "今日", "昨日")
		testing.expect_value(t, rep.status, Replace_Status.No_Document_Access)
		testing.expect_value(t, fc.insert_text_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), "今日は晴れ")

		undo := undo_commit(&c, "晴れ", "はれ")
		testing.expect_value(t, undo.status, Undo_Status.No_Document_Access)
		testing.expect_value(t, fc.set_marked_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), "今日は晴れ")

		fake_client_destroy(&fc)
	}
}

@(test)
test_excluded_office_bundle_ids :: proc(t: ^testing.T) {
	excluded := [4]string{
		"com.microsoft.Word",
		"com.microsoft.Excel",
		"com.microsoft.Powerpoint",
		"com.microsoft.PowerPoint",
	}

	for bid in excluded {
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日は晴れ", Fake_Client_Config{bundle_id = bid}))
		c := fake_client_table(&fc)

		testing.expect(t, !supports_document_access(&c))
		ctx := read_context(&c)
		testing.expect(t, !ctx.supported)
		destroy_context_result(&ctx)

		rep := replace_exact(&c, UTF16_Range{0, 2}, "今日", "昨日")
		testing.expect_value(t, rep.status, Replace_Status.No_Document_Access)

		undo := undo_commit(&c, "晴れ", "はれ")
		testing.expect_value(t, undo.status, Undo_Status.No_Document_Access)

		// Critical acceptance requirement: selectedRange is NEVER called under Word, Excel or PowerPoint.
		testing.expect_value(t, fc.selected_range_calls, 0)
		testing.expect_value(t, fc.insert_text_calls, 0)
		testing.expect_value(t, fc.set_marked_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), "今日は晴れ")

		fake_client_destroy(&fc)
	}

	// Failing bundleIdentifier also fails closed without calling selectedRange.
	fc_err: Fake_Client
	testing.expect(t, fake_client_init(&fc_err, "今日は晴れ", Fake_Client_Config{throw_on_bundle_id = true}))
	defer fake_client_destroy(&fc_err)
	c_err := fake_client_table(&fc_err)
	testing.expect(t, !supports_document_access(&c_err))
	testing.expect_value(t, fc_err.selected_range_calls, 0)

	// Non-excluded client calls selectedRange and works normally.
	fc_ok: Fake_Client
	testing.expect(t, fake_client_init(&fc_ok, "今日は晴れ", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc_ok)
	c_ok := fake_client_table(&fc_ok)
	testing.expect(t, supports_document_access(&c_ok))
	testing.expect(t, fc_ok.selected_range_calls > 0)
}

@(test)
test_ignored_replacement_range :: proc(t: ^testing.T) {
	// 1. Undo with a client that claims document access but ignores replacementRange on setMarkedText:
	//    undo_commit detects the wrong markedRange location and removes the marked text immediately.
	//    No text is lost or duplicated.
	fc: Fake_Client
	testing.expect(
		t,
		fake_client_init(
			&fc,
			"今日は良い天気",
			Fake_Client_Config{
				bundle_id                = "com.example.IgnoresRange",
				ignore_replacement_range = true,
			},
		),
	)
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	undo := undo_commit(&c, "天気", "てんき")
	testing.expect_value(t, undo.status, Undo_Status.Ignored_Replacement_Range)
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "今日は良い天気")

	// 2. Exact replacement with a client that lies about document access and ignores replacementRange:
	//    post-read immediately detects .Post_Text_Mismatch so the run stops without repairing or continuing.
	rep := replace_exact(&c, UTF16_Range{0, 2}, "今日", "昨日")
	testing.expect_value(t, rep.status, Replace_Status.Post_Text_Mismatch)
}

@(test)
test_shorter_returned_range :: proc(t: ^testing.T) {
	// 1. Shorter range keeping cursor-adjacent text: accepted for context, rejected for exact rules.
	fc: Fake_Client
	testing.expect(
		t,
		fake_client_init(
			&fc,
			"あいうえおかきくけこさしすせそ",
			Fake_Client_Config{
				bundle_id           = "com.apple.TextEdit",
				shorter_range_limit = 4,
				shorter_keep_tail   = true,
			},
		),
	)
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	fake_client_set_cursor_u16(&fc, 8) // after "あいうえおかきく"
	ctx := read_context(&c)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, "おかきく")
	testing.expect_value(t, ctx.right, "けこさし")
	destroy_context_result(&ctx)

	// Exact replacement for 5 units fails pre-read when client returns only 4 units; no text touched.
	rep := replace_exact(&c, UTF16_Range{0, 5}, "あいうえお", "アイウエオ")
	testing.expect_value(t, rep.status, Replace_Status.Pre_Read_Failed)
	testing.expect_value(t, fc.insert_text_calls, 0)
	testing.expect_value(t, fake_client_text(&fc), "あいうえおかきくけこさしすせそ")

	// Undo for 5 units before cursor fails pre-read when client returns only 4 units; no text touched.
	undo := undo_commit(&c, "えおかきく", "えおかきく")
	testing.expect_value(t, undo.status, Undo_Status.Pre_Read_Failed)
	testing.expect_value(t, fc.set_marked_calls, 0)
	testing.expect_value(t, fake_client_text(&fc), "あいうえおかきくけこさしすせそ")

	// 2. Shorter left range that does NOT end at cursor: left side rejected, right side still used.
	fc.config.shorter_keep_tail = false
	ctx = read_context(&c)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, "")
	testing.expect_value(t, ctx.right, "けこさし")
	destroy_context_result(&ctx)
}

@(test)
test_range_past_end_clamped_and_exception :: proc(t: ^testing.T) {
	prefix := make_repeated("あ", 90)
	defer delete(prefix)
	doc := strings.concatenate({prefix, "末尾五文字"})
	defer delete(doc)

	// 1. Clamped past-end: right context gets the 5 remaining units, left gets default 80.
	fc_clamp: Fake_Client
	testing.expect(
		t,
		fake_client_init(
			&fc_clamp,
			doc,
			Fake_Client_Config{bundle_id = "com.apple.TextEdit", throw_past_end = false},
		),
	)
	defer fake_client_destroy(&fc_clamp)
	c_clamp := fake_client_table(&fc_clamp)

	fake_client_set_cursor_u16(&fc_clamp, 90)
	ctx := read_context(&c_clamp)
	expected_left := make_repeated("あ", model.DEFAULT_CONTEXT_RANGE)
	defer delete(expected_left)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, expected_left)
	testing.expect_value(t, ctx.right, "末尾五文字")
	destroy_context_result(&ctx)

	// Exact replacement asking past end is rejected when clamped (actual != requested); doc unchanged.
	rep := replace_exact(&c_clamp, UTF16_Range{90, 8}, "末尾五文字XYZ", "変更")
	testing.expect_value(t, rep.status, Replace_Status.Pre_Read_Failed)
	testing.expect_value(t, fc_clamp.insert_text_calls, 0)
	testing.expect_value(t, fake_client_text(&fc_clamp), doc)

	// 2. Exception past-end: right side becomes empty, left side still returned, later calls still work.
	fc_throw: Fake_Client
	testing.expect(
		t,
		fake_client_init(
			&fc_throw,
			doc,
			Fake_Client_Config{bundle_id = "com.apple.TextEdit", throw_past_end = true},
		),
	)
	defer fake_client_destroy(&fc_throw)
	c_throw := fake_client_table(&fc_throw)

	fake_client_set_cursor_u16(&fc_throw, 90)
	ctx = read_context(&c_throw)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, expected_left)
	testing.expect_value(t, ctx.right, "")
	destroy_context_result(&ctx)

	// Move cursor back so right request [10, 90) fits inside doc (95 units): both sides work!
	fake_client_set_cursor_u16(&fc_throw, 10)
	ctx = read_context(&c_throw)
	ten_a := make_repeated("あ", 10)
	defer delete(ten_a)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, ten_a)
	testing.expect_value(t, ctx.right, expected_left)
	destroy_context_result(&ctx)

	// Exact replacement past end raises -> rejected cleanly, doc unchanged.
	rep = replace_exact(&c_throw, UTF16_Range{90, 8}, "末尾五文字XYZ", "変更")
	testing.expect_value(t, rep.status, Replace_Status.Pre_Read_Failed)
	testing.expect_value(t, fc_throw.insert_text_calls, 0)
	testing.expect_value(t, fake_client_text(&fc_throw), doc)
}

@(test)
test_unwritten_actual_range :: proc(t: ^testing.T) {
	// Both sides unwritten.
	fc: Fake_Client
	testing.expect(
		t,
		fake_client_init(
			&fc,
			"あいうえおかきくけこ",
			Fake_Client_Config{
				bundle_id              = "com.apple.TextEdit",
				unwritten_actual_range = true,
			},
		),
	)
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	fake_client_set_cursor_u16(&fc, 5)
	ctx := read_context(&c)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, "")
	testing.expect_value(t, ctx.right, "")
	destroy_context_result(&ctx)

	rep := replace_exact(&c, UTF16_Range{0, 2}, "あい", "愛")
	testing.expect_value(t, rep.status, Replace_Status.Pre_Read_Failed)
	testing.expect_value(t, fc.insert_text_calls, 0)
	testing.expect_value(t, fake_client_text(&fc), "あいうえおかきくけこ")

	undo := undo_commit(&c, "うえお", "うえお")
	testing.expect_value(t, undo.status, Undo_Status.Pre_Read_Failed)
	testing.expect_value(t, fc.set_marked_calls, 0)
	testing.expect_value(t, fake_client_text(&fc), "あいうえおかきくけこ")

	// Left side unwritten only -> right side still returned.
	fc.config.unwritten_actual_range = false
	fc.config.unwritten_left_only = true
	ctx = read_context(&c)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, "")
	testing.expect_value(t, ctx.right, "かきくけこ")
	destroy_context_result(&ctx)

	// Right side unwritten only -> left side still returned.
	fc.config.unwritten_left_only = false
	fc.config.unwritten_right_only = true
	ctx = read_context(&c)
	testing.expect(t, ctx.supported)
	testing.expect_value(t, ctx.left, "あいうえお")
	testing.expect_value(t, ctx.right, "")
	destroy_context_result(&ctx)
}

@(test)
test_surrogate_pair_at_both_context_limits :: proc(t: ^testing.T) {
	// Layout (default context range = 80):
	//   [0, 1):    "あ"
	//   [1, 3):    "😀" (2 UTF-16 units)  <-- left limit cursor-80 = 2 splits 😀!
	//   [3, 82):   79 x "い"
	//   cursor = 82
	//   [82, 161): 79 x "う"
	//   [161, 163): "🎉" (2 UTF-16 units) <-- right limit cursor+80 = 162 splits 🎉!
	//   [163, 164): "え"
	lim := model.DEFAULT_CONTEXT_RANGE
	left_body := make_repeated("い", lim - 1)
	defer delete(left_body)
	right_body := make_repeated("う", lim - 1)
	defer delete(right_body)
	doc := strings.concatenate({"あ😀", left_body, right_body, "🎉え"})
	defer delete(doc)

	cursor_byte := u32(len("あ😀") + len(left_body))
	cursor_u16 := text.utf16_of_byte(transmute([]u8)doc, cursor_byte)
	testing.expect_value(t, cursor_u16, u32(lim + 2))

	// Mode 1: Expand (client expands actualRange by 1 unit on each side to include full emoji).
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				doc,
				Fake_Client_Config{bundle_id = "com.apple.TextEdit", surrogate_mode = .Expand},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		fake_client_set_cursor_byte(&fc, cursor_byte)

		ctx := read_context(&c)
		want_left := strings.concatenate({"😀", left_body})
		defer delete(want_left)
		want_right := strings.concatenate({right_body, "🎉"})
		defer delete(want_right)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, want_left)
		testing.expect_value(t, ctx.right, want_right)
		destroy_context_result(&ctx)
	}

	// Mode 2: Shrink (client shrinks actualRange by 1 unit on each side to skip split emoji).
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				doc,
				Fake_Client_Config{bundle_id = "com.apple.TextEdit", surrogate_mode = .Shrink},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		fake_client_set_cursor_byte(&fc, cursor_byte)

		ctx := read_context(&c)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, left_body)
		testing.expect_value(t, ctx.right, right_body)
		destroy_context_result(&ctx)
	}

	// Mode 3: Broken_Half (client slices raw UTF-16, returning lone low surrogate at start of left
	//         and lone high surrogate at end of right; read_context cuts off both broken half pairs).
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				doc,
				Fake_Client_Config{bundle_id = "com.apple.TextEdit", surrogate_mode = .Broken_Half},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		fake_client_set_cursor_byte(&fc, cursor_byte)

		// Verify Fake_Client genuinely emits broken half surrogates at those ranges.
		raw_left, lok := c.string_from_range(c.data, UTF16_Range{2, u64(lim)}, context.allocator)
		testing.expect(t, lok)
		testing.expect_value(t, len(raw_left.units), lim)
		testing.expect(t, raw_left.units[0] >= 0xDC00 && raw_left.units[0] <= 0xDFFF)
		destroy_string_result(&raw_left)

		raw_right, rok := c.string_from_range(c.data, UTF16_Range{u64(lim + 2), u64(lim)}, context.allocator)
		testing.expect(t, rok)
		testing.expect_value(t, len(raw_right.units), lim)
		testing.expect(t, raw_right.units[lim - 1] >= 0xD800 && raw_right.units[lim - 1] <= 0xDBFF)
		destroy_string_result(&raw_right)

		// Exact read must REJECT a broken half surrogate.
		_, ex_st := read_range_exact(&c, UTF16_Range{2, u64(lim)})
		testing.expect_value(t, ex_st, Exact_Status.Invalid_UTF16)

		// Context read trims both broken half surrogates and yields valid UTF-8.
		ctx := read_context(&c)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, left_body)
		testing.expect_value(t, ctx.right, right_body)
		destroy_context_result(&ctx)
	}
}

@(private = "file")
mutate_replace_start :: proc(fc: ^Fake_Client) {
	_ = fake_client_replace_external_bytes(fc, 0, u32(len("今日")), "明日")
}

@(test)
test_text_changed_between_calls :: proc(t: ^testing.T) {
	// 1. Text changes externally BEFORE replace_exact -> Pre_Text_Mismatch, nothing written.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日は良い天気", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		testing.expect(t, fake_client_replace_external_bytes(&fc, 0, u32(len("今日")), "明日"))
		rep := replace_exact(&c, UTF16_Range{0, 2}, "今日", "昨日")
		testing.expect_value(t, rep.status, Replace_Status.Pre_Text_Mismatch)
		testing.expect_value(t, fc.insert_text_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), "明日は良い天気")
	}

	// 2. Text changes externally BEFORE undo_commit -> Pre_Text_Mismatch, nothing written.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日は天気", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		off := u32(len("今日は"))
		testing.expect(t, fake_client_replace_external_bytes(&fc, off, u32(len("天気")), "雨"))
		undo := undo_commit(&c, "天気", "てんき")
		testing.expect_value(t, undo.status, Undo_Status.Pre_Text_Mismatch)
		testing.expect_value(t, fc.set_marked_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), "今日は雨")
	}

	// 3. Text changes externally RIGHT BETWEEN insert_text and post-read -> Post_Text_Mismatch.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"今日は良い天気",
				Fake_Client_Config{
					bundle_id          = "com.apple.TextEdit",
					mutate_before_call = mutate_replace_start,
					mutate_on_op       = .String_From_Range,
					mutate_at_call     = 3, // call 1 = target pre-read, call 2 = right guard, call 3 = first post-read
				},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		rep := replace_exact(&c, UTF16_Range{0, 2}, "今日", "昨日")
		testing.expect_value(t, fc.insert_text_calls, 1)
		testing.expect_value(t, rep.status, Replace_Status.Post_Text_Mismatch)
		testing.expect_value(t, fake_client_text(&fc), "明日は良い天気")
	}

	// 4. Text changes externally RIGHT BEFORE set_marked_text during undo_commit (app clears text),
	//    so markedRange differs -> undo_commit removes its marked text and leaves no duplication.
	{
		clear_doc :: proc(fc: ^Fake_Client) {
			_ = fake_client_replace_external_bytes(fc, 0, u32(len(fc.buf)), "")
		}
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"今日は天気",
				Fake_Client_Config{
					bundle_id          = "com.apple.TextEdit",
					mutate_before_call = clear_doc,
					mutate_on_op       = .Set_Marked_Text,
					mutate_at_call     = 1,
				},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		undo := undo_commit(&c, "天気", "てんき")
		testing.expect_value(t, undo.status, Undo_Status.Ignored_Replacement_Range)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "")
	}
}

@(test)
test_context_rule_defensive_rejections :: proc(t: ^testing.T) {
	// Custom low-level client returning edge-case actualRange / UTF-16 combinations.
	Stub :: struct {
		sel:         UTF16_Range,
		left_units:  []u16,
		left_act:    UTF16_Range,
		right_units: []u16,
		right_act:   UTF16_Range,
	}
	stub_supports :: proc(data: rawptr, prop: u32) -> (bool, bool) {
		return prop == TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS, true
	}
	stub_bid :: proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool) {
		return "", true
	}
	stub_sel :: proc(data: rawptr) -> (UTF16_Range, bool) {
		return (^Stub)(data).sel, true
	}
	stub_marked :: proc(data: rawptr) -> (UTF16_Range, bool) {
		return NOT_FOUND_RANGE, true
	}
	stub_str :: proc(data: rawptr, req: UTF16_Range, allocator: runtime.Allocator) -> (String_Result, bool) {
		s := (^Stub)(data)
		src: []u16
		act: UTF16_Range
		if req.location < s.sel.location {
			src = s.left_units
			act = s.left_act
		} else {
			src = s.right_units
			act = s.right_act
		}
		buf: []u16
		if len(src) > 0 {
			err: runtime.Allocator_Error
			buf, err = make([]u16, len(src), allocator)
			if err != .None {
				return String_Result{actual = NOT_FOUND_RANGE}, false
			}
			copy(buf, src)
		}
		return String_Result{units = buf, actual = act}, true
	}

	make_client :: proc(s: ^Stub) -> Client {
		return Client{
			data              = s,
			supports_property = stub_supports,
			bundle_identifier = stub_bid,
			selected_range    = stub_sel,
			marked_range      = stub_marked,
			string_from_range = stub_str,
		}
	}

	// 1. Range entirely on the wrong side of cursor (actual_start == cursor for Left,
	//    actual_end == cursor for Right) must be rejected.
	{
		one := [1]u16{0x3042}
		s := Stub{
			sel         = UTF16_Range{10, 0},
			left_units  = one[:],
			left_act    = UTF16_Range{10, 1}, // starts at cursor, ends at cursor+1 -> wrong side!
			right_units = one[:],
			right_act   = UTF16_Range{9, 1},  // starts at cursor-1, ends at cursor -> wrong side!
		}
		c := make_client(&s)
		ctx := read_context(&c)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, "")
		testing.expect_value(t, ctx.right, "")
		destroy_context_result(&ctx)
	}

	// 2. Single lone surrogate -> trimmed to empty; interior lone surrogate -> rejected to empty.
	{
		lone := [1]u16{0xD83D}
		interior := [3]u16{0x3042, 0xD83D, 0x3044}
		s := Stub{
			sel         = UTF16_Range{10, 0},
			left_units  = lone[:],
			left_act    = UTF16_Range{9, 1},
			right_units = interior[:],
			right_act   = UTF16_Range{10, 3},
		}
		c := make_client(&s)
		ctx := read_context(&c)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, "")
		testing.expect_value(t, ctx.right, "")
		destroy_context_result(&ctx)
	}

	// 3. String length mismatch vs actualRange -> rejected in both context and exact mode.
	{
		two := [2]u16{0x3042, 0x3044}
		s := Stub{
			sel         = UTF16_Range{10, 0},
			left_units  = two[:],
			left_act    = UTF16_Range{7, 3},  // claims length 3, returned 2 units
			right_units = two[:],
			right_act   = UTF16_Range{10, 2}, // valid right side
		}
		c := make_client(&s)
		ctx := read_context(&c)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, "")
		testing.expect_value(t, ctx.right, "あい")
		destroy_context_result(&ctx)

		_, st := read_range_exact(&c, UTF16_Range{7, 3})
		testing.expect_value(t, st, Exact_Status.Range_Mismatch)
	}

	// 4. Cursor-side +/-1 surrogate tolerance accepted when overlapping the requested side.
	{
		pair_plus := [3]u16{0xD83D, 0xDE00, 0x3042} // "😀あ"
		left_pair := [3]u16{0x3044, 0xD83D, 0xDE00} // "い😀"
		s := Stub{
			sel         = UTF16_Range{10, 0},
			left_units  = left_pair[:],
			left_act    = UTF16_Range{8, 3}, // ends at 11 = cursor+1, starts at 8 < 10
			right_units = pair_plus[:],
			right_act   = UTF16_Range{9, 3}, // starts at 9 = cursor-1, ends at 12 > 10
		}
		c := make_client(&s)
		ctx := read_context(&c)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, "い😀")
		testing.expect_value(t, ctx.right, "😀あ")
		destroy_context_result(&ctx)
	}
}

@(test)
test_exact_replacement_undo_and_shift_with_emoji :: proc(t: ^testing.T) {
	// Document: "橋😀で橋を渡る"
	// UTF-16 offsets via core/text:
	//   "橋" [0, 1), "😀" [1, 3), "で" [3, 4), "橋" [4, 5), "を渡る" [5, 8)
	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "橋😀で橋を渡る", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
	defer fake_client_destroy(&fc)
	c := fake_client_table(&fc)

	r1 := UTF16_Range{location = 0, length = 1} // first "橋" -> "箸🍱" (3 UTF-16 units)
	r2 := UTF16_Range{location = 4, length = 1} // second "橋" -> "端" (1 UTF-16 unit)

	res1 := replace_exact(&c, r1, "橋", "箸🍱")
	testing.expect_value(t, res1.status, Replace_Status.Ok)
	testing.expect_value(t, res1.new_range, UTF16_Range{0, 3})
	testing.expect_value(t, fake_client_text(&fc), "箸🍱😀で橋を渡る")

	// Shift r2 via core/text.shift_range: moved from 4 to 6 (+2 UTF-16 units).
	r2_shifted, ok := shift_utf16_range(r2, r1, "箸🍱")
	testing.expect(t, ok)
	testing.expect_value(t, r2_shifted, UTF16_Range{6, 1})

	res2 := replace_exact(&c, r2_shifted, "橋", "端")
	testing.expect_value(t, res2.status, Replace_Status.Ok)
	testing.expect_value(t, fake_client_text(&fc), "箸🍱😀で端を渡る")

	// Normal undo at end of document with emoji.
	fake_client_set_cursor_u16(&fc, text.unit_count(fc.buf[:]))
	testing.expect(t, c.insert_text(c.data, "桜🌸", NOT_FOUND_RANGE))
	testing.expect_value(t, fake_client_text(&fc), "箸🍱😀で端を渡る桜🌸")

	undo := undo_commit(&c, "桜🌸", "さくら")
	testing.expect_value(t, undo.status, Undo_Status.Ok)
	testing.expect(t, fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸🍱😀で端を渡るさくら")

	// Undo refused while marked text is active.
	undo2 := undo_commit(&c, "さくら", "さくら")
	testing.expect_value(t, undo2.status, Undo_Status.Marked_Text_Active)

	// Re-commit restores final text without loss or duplication.
	testing.expect(t, c.insert_text(c.data, "桜🌸", NOT_FOUND_RANGE))
	testing.expect(t, !fc.has_marked)
	testing.expect_value(t, fake_client_text(&fc), "箸🍱😀で端を渡る桜🌸")

	// Undo refused when selection is non-empty.
	fake_client_set_selection_u16(&fc, 0, 2)
	undo3 := undo_commit(&c, "桜🌸", "さくら")
	testing.expect_value(t, undo3.status, Undo_Status.Selection_Not_Empty)
}

@(test)
test_marked_range_failures_and_same_location_mismatch :: proc(t: ^testing.T) {
	// 1. throw_on_marked_range = true fails closed in read_context and undo_commit with zero text loss.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"今日は天気",
				Fake_Client_Config{
					bundle_id             = "com.apple.TextEdit",
					throw_on_marked_range = true,
				},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctx := read_context(&c)
		testing.expect(t, !ctx.supported)
		testing.expect_value(t, ctx.left, "")
		testing.expect_value(t, ctx.right, "")
		testing.expect_value(t, fc.string_from_calls, 0)
		destroy_context_result(&ctx)

		undo := undo_commit(&c, "天気", "てんき")
		testing.expect_value(t, undo.status, Undo_Status.Pre_Read_Failed)
		testing.expect_value(t, fc.set_marked_calls, 0)
		testing.expect_value(t, fc.insert_text_calls, 0)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "今日は天気")
	}

	// Wrapper around Fake_Client that overrides the post-set_marked_text marked_range (and optionally string_from_range).
	Post_Override :: struct {
		base:                 Client,
		fc:                   ^Fake_Client,
		fail_marked_on_call:  int,
		override_marked_call: int,
		override_marked_val:  UTF16_Range,
		fail_string_after:    int,
	}
	wrap_supports :: proc(data: rawptr, prop: u32) -> (bool, bool) {
		w := (^Post_Override)(data)
		return w.base.supports_property(w.base.data, prop)
	}
	wrap_bid :: proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool) {
		w := (^Post_Override)(data)
		return w.base.bundle_identifier(w.base.data, allocator)
	}
	wrap_sel :: proc(data: rawptr) -> (UTF16_Range, bool) {
		w := (^Post_Override)(data)
		return w.base.selected_range(w.base.data)
	}
	wrap_marked :: proc(data: rawptr) -> (UTF16_Range, bool) {
		w := (^Post_Override)(data)
		next_call := w.fc.marked_range_calls + 1
		if w.fail_marked_on_call > 0 && next_call == w.fail_marked_on_call {
			w.fc.marked_range_calls += 1
			return NOT_FOUND_RANGE, false
		}
		if w.override_marked_call > 0 && next_call == w.override_marked_call {
			w.fc.marked_range_calls += 1
			return w.override_marked_val, true
		}
		return w.base.marked_range(w.base.data)
	}
	wrap_string :: proc(data: rawptr, req: UTF16_Range, allocator: runtime.Allocator) -> (String_Result, bool) {
		w := (^Post_Override)(data)
		if w.fail_string_after > 0 && w.fc.string_from_calls >= w.fail_string_after {
			w.fc.string_from_calls += 1
			return String_Result{actual = NOT_FOUND_RANGE}, false
		}
		return w.base.string_from_range(w.base.data, req, allocator)
	}
	wrap_insert :: proc(data: rawptr, s: string, replacement: UTF16_Range) -> bool {
		w := (^Post_Override)(data)
		return w.base.insert_text(w.base.data, s, replacement)
	}
	wrap_set_marked :: proc(data: rawptr, s: string, sel: UTF16_Range, rep: UTF16_Range) -> bool {
		w := (^Post_Override)(data)
		return w.base.set_marked_text(w.base.data, s, sel, rep)
	}
	make_wrapped :: proc(w: ^Post_Override) -> Client {
		return Client{
			data              = w,
			supports_property = wrap_supports,
			bundle_identifier = wrap_bid,
			selected_range    = wrap_sel,
			marked_range      = wrap_marked,
			string_from_range = wrap_string,
			insert_text       = wrap_insert,
			set_marked_text   = wrap_set_marked,
		}
	}

	// 2. Post-set_marked_text marked_range throws after replacementRange was honored:
	//    committed_text is restored cleanly (zero text loss, zero duplication).
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日は天気", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := Post_Override{base = fake_client_table(&fc), fc = &fc, fail_marked_on_call = 2}
		c := make_wrapped(&w)

		undo := undo_commit(&c, "天気", "てんき")
		testing.expect_value(t, undo.status, Undo_Status.Post_Read_Failed)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "今日は天気")
	}

	// 3. Post-set_marked_text marked_range AND subsequent string_from_range both throw:
	//    does NOT wipe the marked text to "" (no "今日は" data loss).
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日は天気", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := Post_Override{
			base                = fake_client_table(&fc),
			fc                  = &fc,
			fail_marked_on_call = 2,
			fail_string_after   = 1,
		}
		c := make_wrapped(&w)

		undo := undo_commit(&c, "天気", "てんき")
		testing.expect_value(t, undo.status, Undo_Status.Post_Read_Failed)
		testing.expect_value(t, fake_client_text(&fc), "今日はてんき")
	}

	// 4. Post-set_marked_text marked_range throws after client IGNORED replacementRange:
	//    committed_text is confirmed untouched at target, so duplicate marked text is cleared.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"今日は天気",
				Fake_Client_Config{bundle_id = "com.apple.TextEdit", ignore_replacement_range = true},
			),
		)
		defer fake_client_destroy(&fc)
		w := Post_Override{base = fake_client_table(&fc), fc = &fc, fail_marked_on_call = 2}
		c := make_wrapped(&w)

		undo := undo_commit(&c, "天気", "てんき")
		testing.expect_value(t, undo.status, Undo_Status.Post_Read_Failed)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "今日は天気")
	}

	// 5. Post-set_marked_text marked_range returns NOT_FOUND_RANGE after replacementRange was honored:
	//    committed_text is restored cleanly with zero text loss.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日は天気", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := Post_Override{
			base                 = fake_client_table(&fc),
			fc                   = &fc,
			override_marked_call = 2,
			override_marked_val  = NOT_FOUND_RANGE,
		}
		c := make_wrapped(&w)

		undo := undo_commit(&c, "天気", "てんき")
		testing.expect_value(t, undo.status, Undo_Status.Post_Read_Failed)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "今日は天気")
	}

	// 6. Post-set_marked_text marked_range reports same location (target.location == 3) with mismatched length (2 != 3):
	//    committed_text is restored over the active marked range with zero text loss.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日は天気", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := Post_Override{
			base                 = fake_client_table(&fc),
			fc                   = &fc,
			override_marked_call = 2,
			override_marked_val  = UTF16_Range{location = 3, length = 2},
		}
		c := make_wrapped(&w)

		undo := undo_commit(&c, "天気", "てんき")
		testing.expect_value(t, undo.status, Undo_Status.Ignored_Replacement_Range)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "今日は天気")
	}

	// 7. Post-set_marked_text marked_range reports same location with length 0:
	//    committed_text is restored cleanly without wiping or duplicating.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日は天気", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := Post_Override{
			base                 = fake_client_table(&fc),
			fc                   = &fc,
			override_marked_call = 2,
			override_marked_val  = UTF16_Range{location = 3, length = 0},
		}
		c := make_wrapped(&w)

		undo := undo_commit(&c, "天気", "てんき")
		testing.expect_value(t, undo.status, Undo_Status.Ignored_Replacement_Range)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "今日は天気")
	}

	// 8. committed_text == restored_marked_text when post-call marked_range throws:
	//    never wipes the text to "".
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日はてんき", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := Post_Override{base = fake_client_table(&fc), fc = &fc, fail_marked_on_call = 2}
		c := make_wrapped(&w)

		undo := undo_commit(&c, "てんき", "てんき")
		testing.expect_value(t, undo.status, Undo_Status.Post_Read_Failed)
		testing.expect_value(t, fake_client_text(&fc), "今日はてんき")
	}

	// 9. S05a L1 direction 1: committed_text is a strict prefix of restored_marked_text ("おつ" vs "おつかれ").
	//    When post-call marked_range fails or returns NOT_FOUND after replacementRange was honored,
	//    undo_commit neither clears marked text nor overwrites it.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日はおつ", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := Post_Override{base = fake_client_table(&fc), fc = &fc, fail_marked_on_call = 2}
		c := make_wrapped(&w)

		undo := undo_commit(&c, "おつ", "おつかれ")
		testing.expect_value(t, undo.status, Undo_Status.Post_Read_Failed)
		testing.expect_value(t, fc.set_marked_calls, 1)
		testing.expect_value(t, fc.insert_text_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), "今日はおつかれ")
	}
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "今日はおつ", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		w := Post_Override{
			base                 = fake_client_table(&fc),
			fc                   = &fc,
			override_marked_call = 2,
			override_marked_val  = NOT_FOUND_RANGE,
		}
		c := make_wrapped(&w)

		undo := undo_commit(&c, "おつ", "おつかれ")
		testing.expect_value(t, undo.status, Undo_Status.Post_Read_Failed)
		testing.expect_value(t, fc.set_marked_calls, 1)
		testing.expect_value(t, fc.insert_text_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), "今日はおつかれ")
	}

	// 10. S05a L1 direction 2: restored_marked_text is a strict prefix of committed_text ("おつかれ" vs "おつ").
	//     When client leaves committed_text untouched and reports mr = {target.location, 0} or fails post-read,
	//     undo_commit neither clears nor overwrites committed_text.
	{
		Noop_Marked :: struct {
			base:        Client,
			fc:          ^Fake_Client,
			mr_val:      UTF16_Range,
			fail_marked: bool,
		}
		nm_supports :: proc(data: rawptr, prop: u32) -> (bool, bool) {
			w := (^Noop_Marked)(data)
			return w.base.supports_property(w.base.data, prop)
		}
		nm_bid :: proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool) {
			w := (^Noop_Marked)(data)
			return w.base.bundle_identifier(w.base.data, allocator)
		}
		nm_sel :: proc(data: rawptr) -> (UTF16_Range, bool) {
			w := (^Noop_Marked)(data)
			return w.base.selected_range(w.base.data)
		}
		nm_marked :: proc(data: rawptr) -> (UTF16_Range, bool) {
			w := (^Noop_Marked)(data)
			next_call := w.fc.marked_range_calls + 1
			if next_call == 2 {
				w.fc.marked_range_calls += 1
				if w.fail_marked {
					return NOT_FOUND_RANGE, false
				}
				return w.mr_val, true
			}
			return w.base.marked_range(w.base.data)
		}
		nm_string :: proc(data: rawptr, req: UTF16_Range, allocator: runtime.Allocator) -> (String_Result, bool) {
			w := (^Noop_Marked)(data)
			return w.base.string_from_range(w.base.data, req, allocator)
		}
		nm_insert :: proc(data: rawptr, s: string, rep: UTF16_Range) -> bool {
			w := (^Noop_Marked)(data)
			return w.base.insert_text(w.base.data, s, rep)
		}
		nm_set_marked :: proc(data: rawptr, s: string, sel: UTF16_Range, rep: UTF16_Range) -> bool {
			w := (^Noop_Marked)(data)
			w.fc.set_marked_calls += 1
			// Simulate a client that ignores setMarkedText and leaves committed_text untouched.
			return true
		}

		// Subcase 10a: mr = {target.location, 0} -> must not overwrite "おつ" prefix of "おつかれ" with "おつかれ".
		fc1: Fake_Client
		testing.expect(t, fake_client_init(&fc1, "今日はおつかれ", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc1)
		w1 := Noop_Marked{
			base   = fake_client_table(&fc1),
			fc     = &fc1,
			mr_val = UTF16_Range{location = 3, length = 0},
		}
		c1 := Client{
			data              = &w1,
			supports_property = nm_supports,
			bundle_identifier = nm_bid,
			selected_range    = nm_sel,
			marked_range      = nm_marked,
			string_from_range = nm_string,
			insert_text       = nm_insert,
			set_marked_text   = nm_set_marked,
		}
		undo1 := undo_commit(&c1, "おつかれ", "おつ")
		testing.expect_value(t, undo1.status, Undo_Status.Ignored_Replacement_Range)
		testing.expect_value(t, fc1.set_marked_calls, 1)
		testing.expect_value(t, fc1.insert_text_calls, 0)
		testing.expect_value(t, fake_client_text(&fc1), "今日はおつかれ")

		// Subcase 10b: post-call marked_range fails -> must neither clear nor overwrite.
		fc2: Fake_Client
		testing.expect(t, fake_client_init(&fc2, "今日はおつかれ", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc2)
		w2 := Noop_Marked{
			base        = fake_client_table(&fc2),
			fc          = &fc2,
			fail_marked = true,
		}
		c2 := Client{
			data              = &w2,
			supports_property = nm_supports,
			bundle_identifier = nm_bid,
			selected_range    = nm_sel,
			marked_range      = nm_marked,
			string_from_range = nm_string,
			insert_text       = nm_insert,
			set_marked_text   = nm_set_marked,
		}
		undo2 := undo_commit(&c2, "おつかれ", "おつ")
		testing.expect_value(t, undo2.status, Undo_Status.Post_Read_Failed)
		testing.expect_value(t, fc2.set_marked_calls, 1)
		testing.expect_value(t, fc2.insert_text_calls, 0)
		testing.expect_value(t, fake_client_text(&fc2), "今日はおつかれ")
	}
}

@(test)
test_shift_utf16_range_domain_and_replace_exact_empty :: proc(t: ^testing.T) {
	// 1. shift_utf16_range rejects u32-wrapping and out-of-domain inputs (Text.shift_range_ok precondition).
	{
		// Exact counterexample that would wrap u32 in core/text.shift_range without domain bound.
		shifted, ok := shift_utf16_range(
			UTF16_Range{location = u64(max(u32)) - 1, length = 1},
			UTF16_Range{location = 0, length = 0},
			"ab",
		)
		testing.expect(t, !ok)
		testing.expect_value(t, shifted, NOT_FOUND_RANGE)

		// Just past 2 * MAX_TEXT_BYTES on r_end.
		max_u16 := 2 * u64(text.MAX_TEXT_BYTES)
		_, ok_r := shift_utf16_range(
			UTF16_Range{location = max_u16, length = 1},
			UTF16_Range{location = 0, length = 0},
			"a",
		)
		testing.expect(t, !ok_r)

		// Just past 2 * MAX_TEXT_BYTES on edit_end.
		_, ok_e := shift_utf16_range(
			UTF16_Range{location = 0, length = 1},
			UTF16_Range{location = max_u16, length = 1},
			"a",
		)
		testing.expect(t, !ok_e)

		// Valid boundary at r_end == 2 * MAX_TEXT_BYTES succeeds without wrapping.
		at_bound, ok_b := shift_utf16_range(
			UTF16_Range{location = max_u16 - 1, length = 1},
			UTF16_Range{location = 0, length = 0},
			"ab",
		)
		testing.expect(t, ok_b)
		testing.expect_value(t, at_bound, UTF16_Range{location = max_u16 + 1, length = 1})

		// Overlapping ranges rejected.
		_, ok_ov := shift_utf16_range(
			UTF16_Range{location = 2, length = 3},
			UTF16_Range{location = 4, length = 2},
			"xy",
		)
		testing.expect(t, !ok_ov)
	}

	// 2. replace_exact rejects empty expected or empty new_text with .Invalid_Range without mutating client.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"今日は晴れ",
				Fake_Client_Config{bundle_id = "com.apple.TextEdit", ignore_replacement_range = true},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		rep_empty_new := replace_exact(&c, UTF16_Range{0, 2}, "今日", "")
		testing.expect_value(t, rep_empty_new.status, Replace_Status.Invalid_Range)
		testing.expect_value(t, fc.insert_text_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), "今日は晴れ")

		rep_empty_exp := replace_exact(&c, UTF16_Range{0, 0}, "", "昨日")
		testing.expect_value(t, rep_empty_exp.status, Replace_Status.Invalid_Range)
		testing.expect_value(t, fc.insert_text_calls, 0)
		testing.expect_value(t, fake_client_text(&fc), "今日は晴れ")
	}
}

@(test)
test_insert_text_checked_outcomes_and_office_exclusion :: proc(t: ^testing.T) {
	// 1. Normal insertion -> Confirmed.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "", Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, c.set_marked_text(c.data, "あ", UTF16_Range{1, 0}, NOT_FOUND_RANGE))

		testing.expect_value(t, insert_text_checked(&c, "あ"), Insert_Status.Confirmed)
		testing.expect_value(t, fake_client_text(&fc), "あ")
		testing.expect(t, !fc.has_marked)
	}

	// 2. Pre-mutation exception with active marked text -> Failed (both with and without document access).
	for no_doc in ([2]bool{false, true}) {
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"",
				Fake_Client_Config{
					bundle_id          = "com.apple.TextEdit",
					no_document_access = no_doc,
					throw_on_insert    = true,
				},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, c.set_marked_text(c.data, "あ", UTF16_Range{1, 0}, NOT_FOUND_RANGE))

		testing.expect_value(t, insert_text_checked(&c, "あ"), Insert_Status.Failed)
		testing.expect(t, fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "あ")
	}

	// 3. Post-mutation exception with document access -> Confirmed (exact read-back proves text inserted).
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"前",
				Fake_Client_Config{bundle_id = "com.apple.TextEdit", throw_after_insert = true},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, c.set_marked_text(c.data, "あ", UTF16_Range{1, 0}, NOT_FOUND_RANGE))

		testing.expect_value(t, insert_text_checked(&c, "あ"), Insert_Status.Confirmed)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "前あ")
	}

	// 4. Post-mutation exception WITHOUT document access -> Unknown (cannot prove document text, never retry).
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"前",
				Fake_Client_Config{
					bundle_id          = "com.apple.TextEdit",
					no_document_access = true,
					throw_after_insert = true,
				},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, c.set_marked_text(c.data, "あ", UTF16_Range{1, 0}, NOT_FOUND_RANGE))

		testing.expect_value(t, insert_text_checked(&c, "あ"), Insert_Status.Unknown)
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fake_client_text(&fc), "前あ")
	}

	// 5. Indeterminate failure (no document access + markedRange throws) -> Unknown.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"",
				Fake_Client_Config{
					bundle_id             = "com.apple.TextEdit",
					no_document_access    = true,
					throw_on_marked_range = true,
					throw_on_insert       = true,
				},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, c.set_marked_text(c.data, "あ", UTF16_Range{1, 0}, NOT_FOUND_RANGE))

		testing.expect_value(t, insert_text_checked(&c, "あ"), Insert_Status.Unknown)
	}

	// 6. Microsoft Word/Excel/PowerPoint exclusion: selectedRange is NEVER called during insert_text_checked.
	for bid in ([3]string{"com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint"}) {
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(&fc, "", Fake_Client_Config{bundle_id = bid, throw_on_insert_count = 1}),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		testing.expect(t, c.set_marked_text(c.data, "あ", UTF16_Range{1, 0}, NOT_FOUND_RANGE))

		testing.expect_value(t, insert_text_checked(&c, "あ"), Insert_Status.Failed)
		testing.expect_value(t, fc.selected_range_calls, 0)

		fc.config.throw_after_insert_count = 1
		testing.expect_value(t, insert_text_checked(&c, "あ"), Insert_Status.Unknown)
		testing.expect_value(t, fc.selected_range_calls, 0)
	}
}

@(test)
test_lp5_replace_exact_ignored_range_guards :: proc(t: ^testing.T) {
	// LP5 Case 1: Shorter prefix replacement with cursor at end and ignore_replacement_range=true.
	// Doc "取扱いです", replace {0,3} "取扱い" -> "取扱". Client appends "取扱" at cursor 5 -> "取扱いです取扱".
	// Must NOT return .Ok, and a caller stops without applying a second replacement.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"取扱いです",
				Fake_Client_Config{bundle_id = "com.example.IgnoresRange", ignore_replacement_range = true},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		rep1 := replace_exact(&c, UTF16_Range{0, 3}, "取扱い", "取扱")
		testing.expect(t, rep1.status != .Ok)
		// Caller stops on failure; no second replacement is issued.
		if rep1.status == .Ok {
			_ = replace_exact(&c, UTF16_Range{2, 2}, "です", "ます")
		}
		testing.expect_value(t, fc.insert_text_calls, 1)
	}

	// LP5 Case 2: Shorter prefix replacement with entire document selected ({0,5}) and ignore_replacement_range=true.
	// Client replaces entire selection with "取扱" (deleting "です"). Must NOT return .Ok.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"取扱いです",
				Fake_Client_Config{bundle_id = "com.example.IgnoresRange", ignore_replacement_range = true},
			),
		)
		defer fake_client_destroy(&fc)
		fake_client_set_selection_u16(&fc, 0, 5)
		c := fake_client_table(&fc)

		rep := replace_exact(&c, UTF16_Range{0, 3}, "取扱い", "取扱")
		testing.expect(t, rep.status != .Ok)
	}

	// LP5 Case 3: Shorter prefix replacement at EOF ("です取扱い", target {2,3}, cursor at 5).
	// Client appends "取扱" at EOF -> "です取扱い取扱". Must NOT return .Ok.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"です取扱い",
				Fake_Client_Config{bundle_id = "com.example.IgnoresRange", ignore_replacement_range = true},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		rep := replace_exact(&c, UTF16_Range{2, 3}, "取扱い", "取扱")
		testing.expect(t, rep.status != .Ok)
	}

	// LP5 Case 4: Identical neighboring text ("あああ", target {0,2} "ああ" -> "あ", cursor at 3).
	// Client appends "あ" -> "ああああ". Must NOT return .Ok.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"あああ",
				Fake_Client_Config{bundle_id = "com.example.IgnoresRange", ignore_replacement_range = true},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		rep := replace_exact(&c, UTF16_Range{0, 2}, "ああ", "あ")
		testing.expect(t, rep.status != .Ok)
	}

	// LP5 Case 5: Supplementary characters (emoji) around target with ignore_replacement_range=true vs cooperating.
	{
		fc_bad: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc_bad,
				"😀取扱いです🎉",
				Fake_Client_Config{bundle_id = "com.example.IgnoresRange", ignore_replacement_range = true},
			),
		)
		defer fake_client_destroy(&fc_bad)
		c_bad := fake_client_table(&fc_bad)
		rep_bad := replace_exact(&c_bad, UTF16_Range{2, 3}, "取扱い", "取扱")
		testing.expect(t, rep_bad.status != .Ok)

		fc_ok: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc_ok,
				"😀取扱いです🎉",
				Fake_Client_Config{bundle_id = "com.apple.TextEdit"},
			),
		)
		defer fake_client_destroy(&fc_ok)
		c_ok := fake_client_table(&fc_ok)
		rep_ok := replace_exact(&c_ok, UTF16_Range{2, 3}, "取扱い", "取扱")
		testing.expect_value(t, rep_ok.status, Replace_Status.Ok)
		testing.expect_value(t, rep_ok.new_range, UTF16_Range{2, 2})
		testing.expect_value(t, fake_client_text(&fc_ok), "😀取扱です🎉")
	}

	// LP5 Case 6: Longer prefix replacement ("取扱いです", {0,2} "取扱" -> "取扱い") with ignored range.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"取扱いです",
				Fake_Client_Config{bundle_id = "com.example.IgnoresRange", ignore_replacement_range = true},
			),
		)
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)
		rep := replace_exact(&c, UTF16_Range{0, 2}, "取扱", "取扱い")
		testing.expect(t, rep.status != .Ok)
	}

	// LP5 Case 7: Selection strictly larger than target on both sides ("a取扱いです", target {1,3}, sel {0,6}).
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"a取扱いです",
				Fake_Client_Config{bundle_id = "com.example.IgnoresRange", ignore_replacement_range = true},
			),
		)
		defer fake_client_destroy(&fc)
		fake_client_set_selection_u16(&fc, 0, 6)
		c := fake_client_table(&fc)
		rep := replace_exact(&c, UTF16_Range{1, 3}, "取扱い", "取扱")
		testing.expect(t, rep.status != .Ok)
	}

	// LP5 Case 8: 50 identical characters with cursor in middle / at EOF / non-empty selection and ignored range.
	{
		fifty := make_repeated("あ", 50)
		defer delete(fifty)

		// Cursor at middle (25).
		fc_mid: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc_mid,
				fifty,
				Fake_Client_Config{bundle_id = "com.example.IgnoresRange", ignore_replacement_range = true},
			),
		)
		defer fake_client_destroy(&fc_mid)
		fake_client_set_cursor_u16(&fc_mid, 25)
		c_mid := fake_client_table(&fc_mid)
		testing.expect(t, replace_exact(&c_mid, UTF16_Range{0, 2}, "ああ", "あ").status != .Ok)

		// Cursor at EOF (50).
		fc_eof: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc_eof,
				fifty,
				Fake_Client_Config{bundle_id = "com.example.IgnoresRange", ignore_replacement_range = true},
			),
		)
		defer fake_client_destroy(&fc_eof)
		c_eof := fake_client_table(&fc_eof)
		testing.expect(t, replace_exact(&c_eof, UTF16_Range{0, 2}, "ああ", "あ").status != .Ok)

		// Cooperating client with throw_past_end=true near EOF succeeds cleanly.
		fc_throw_ok: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc_throw_ok,
				"取扱いです",
				Fake_Client_Config{bundle_id = "com.apple.TextEdit", throw_past_end = true},
			),
		)
		defer fake_client_destroy(&fc_throw_ok)
		c_throw_ok := fake_client_table(&fc_throw_ok)
		res_tok := replace_exact(&c_throw_ok, UTF16_Range{0, 3}, "取扱い", "取扱")
		testing.expect_value(t, res_tok.status, Replace_Status.Ok)
		testing.expect_value(t, fake_client_text(&fc_throw_ok), "取扱です")

		// Ignored range + throw_past_end=true still fails!
		fc_throw_bad: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc_throw_bad,
				"取扱いです",
				Fake_Client_Config{
					bundle_id                = "com.example.IgnoresRange",
					throw_past_end           = true,
					ignore_replacement_range = true,
				},
			),
		)
		defer fake_client_destroy(&fc_throw_bad)
		c_throw_bad := fake_client_table(&fc_throw_bad)
		testing.expect(t, replace_exact(&c_throw_bad, UTF16_Range{0, 3}, "取扱い", "取扱").status != .Ok)
	}
}

@(test)
test_lp11_context_adjacency_and_default_chars :: proc(t: ^testing.T) {
	// LP11 Case 1: Left one-character gap without surrogate pair ("甲乙丙|丁戊", limit=2, keep_tail=false).
	// Client returns "甲乙" [0,2) while cursor is at 3; "丙" at [2,3) is BMP, not a split surrogate -> reject left.
	{
		fc: Fake_Client
		testing.expect(
			t,
			fake_client_init(
				&fc,
				"甲乙丙丁戊",
				Fake_Client_Config{
					bundle_id           = "com.apple.TextEdit",
					shorter_range_limit = 2,
					shorter_keep_tail   = false,
				},
			),
		)
		defer fake_client_destroy(&fc)
		fake_client_set_cursor_u16(&fc, 3)
		c := fake_client_table(&fc)

		ctx := read_context(&c)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, "")
		testing.expect_value(t, ctx.right, "丁戊")
		destroy_context_result(&ctx)
	}

	// LP11 Case 2: Mirrored right-side one-character gap without surrogate pair ("甲乙|丙丁戊").
	// Stub returns actual={3,2} ("丁戊") when cursor is at 2; [1,3) is "乙丙" (BMP) -> reject right.
	{
		Right_Gap_Stub :: struct {
			sel: UTF16_Range,
		}
		rg_supports :: proc(data: rawptr, prop: u32) -> (bool, bool) {
			return prop == TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS, true
		}
		rg_bid :: proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool) {
			return "", true
		}
		rg_sel :: proc(data: rawptr) -> (UTF16_Range, bool) {
			return (^Right_Gap_Stub)(data).sel, true
		}
		rg_marked :: proc(data: rawptr) -> (UTF16_Range, bool) {
			return NOT_FOUND_RANGE, true
		}
		rg_str :: proc(data: rawptr, req: UTF16_Range, allocator: runtime.Allocator) -> (String_Result, bool) {
			// Full doc: "甲乙丙丁戊" -> 0x7532, 0x4E59, 0x4E19, 0x4E01, 0x620A
			doc := [5]u16{0x7532, 0x4E59, 0x4E19, 0x4E01, 0x620A}
			if req.location == 1 && req.length == 2 {
				buf, _ := make([]u16, 2, allocator)
				copy(buf, doc[1:3])
				return String_Result{units = buf, actual = UTF16_Range{1, 2}}, true
			}
			if req.location < 2 {
				buf, _ := make([]u16, 2, allocator)
				copy(buf, doc[0:2])
				return String_Result{units = buf, actual = UTF16_Range{0, 2}}, true
			}
			// Right request at location 2 returns {3, 2} ("丁戊"), skipping "丙" at 2!
			buf, _ := make([]u16, 2, allocator)
			copy(buf, doc[3:5])
			return String_Result{units = buf, actual = UTF16_Range{3, 2}}, true
		}
		st := Right_Gap_Stub{sel = UTF16_Range{2, 0}}
		c := Client{
			data              = &st,
			supports_property = rg_supports,
			bundle_identifier = rg_bid,
			selected_range    = rg_sel,
			marked_range      = rg_marked,
			string_from_range = rg_str,
		}
		ctx := read_context(&c)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, "甲乙")
		testing.expect_value(t, ctx.right, "")
		destroy_context_result(&ctx)
	}

	// LP11 Case 3: "文脈" + 20 emoji before cursor (22 chars, 42 UTF-16 units) -> full 22 chars returned.
	{
		twenty_emoji := make_repeated("😀", 20)
		defer delete(twenty_emoji)
		doc_left := strings.concatenate({"文脈", twenty_emoji})
		defer delete(doc_left)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc_left, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ctx := read_context(&c)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, doc_left)
		testing.expect_value(t, ctx.right, "")
		destroy_context_result(&ctx)
	}

	// LP11 Case 4: 20 emoji + "文脈" after cursor (22 chars, 42 UTF-16 units) -> full 22 chars returned.
	{
		twenty_emoji := make_repeated("😀", 20)
		defer delete(twenty_emoji)
		doc_right := strings.concatenate({twenty_emoji, "文脈"})
		defer delete(doc_right)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc_right, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fake_client_set_cursor_u16(&fc, 0)
		c := fake_client_table(&fc)

		ctx := read_context(&c)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, "")
		testing.expect_value(t, ctx.right, doc_right)
		destroy_context_result(&ctx)
	}

	// LP11 Case 5: default (80) supplementary characters (160 UTF-16 units) on each side, with extra text beyond 80 chars,
	// and explicit 40 supplementary characters (80 UTF-16 units) preserved when context_range=40.
	{
		def_left := make_repeated("😀", model.DEFAULT_CONTEXT_RANGE)
		defer delete(def_left)
		def_right := make_repeated("🎉", model.DEFAULT_CONTEXT_RANGE)
		defer delete(def_right)
		doc := strings.concatenate({"頭", def_left, def_right, "尾"})
		defer delete(doc)

		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		fake_client_set_cursor_byte(&fc, u32(len("頭") + len(def_left)))
		c := fake_client_table(&fc)

		ctx := read_context(&c)
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, def_left)
		testing.expect_value(t, ctx.right, def_right)
		destroy_context_result(&ctx)

		cr40, _ := model.context_range_chars(40)
		ctx40 := read_context(&c, context.allocator, cr40)
		forty_left := make_repeated("😀", 40)
		defer delete(forty_left)
		forty_right := make_repeated("🎉", 40)
		defer delete(forty_right)
		testing.expect(t, ctx40.supported)
		testing.expect_value(t, ctx40.left, forty_left)
		testing.expect_value(t, ctx40.right, forty_right)
		destroy_context_result(&ctx40)
	}

	// LP11 Case 6: Genuine cursor-inside-surrogate shrink IS accepted, while non-surrogate +/-1 expansion IS refused.
	{
		Surr_Stub :: struct {
			sel:        UTF16_Range,
			mode_valid: bool,
		}
		ss_supports :: proc(data: rawptr, prop: u32) -> (bool, bool) {
			return prop == TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS, true
		}
		ss_bid :: proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool) {
			return "", true
		}
		ss_sel :: proc(data: rawptr) -> (UTF16_Range, bool) {
			return (^Surr_Stub)(data).sel, true
		}
		ss_marked :: proc(data: rawptr) -> (UTF16_Range, bool) {
			return NOT_FOUND_RANGE, true
		}
		ss_str :: proc(data: rawptr, req: UTF16_Range, allocator: runtime.Allocator) -> (String_Result, bool) {
			s := (^Surr_Stub)(data)
			if s.mode_valid {
				// Doc: "甲" [0,1), "😀" [1,3), "乙" [3,4). Cursor at 2 (splits 😀).
				if req.location == 1 && req.length == 2 {
					buf, _ := make([]u16, 2, allocator)
					buf[0] = 0xD83D
					buf[1] = 0xDE00
					return String_Result{units = buf, actual = UTF16_Range{1, 2}}, true
				}
				if req.location < 2 {
					// Shrunk left: {0, 1} = "甲"
					buf, _ := make([]u16, 1, allocator)
					buf[0] = 0x7532
					return String_Result{units = buf, actual = UTF16_Range{0, 1}}, true
				}
				// Shrunk right: {3, 1} = "乙"
				buf, _ := make([]u16, 1, allocator)
				buf[0] = 0x4E59
				return String_Result{units = buf, actual = UTF16_Range{3, 1}}, true
			}
			// Invalid +/-1 expansion with BMP chars (not a surrogate pair!): must be rejected on both sides.
			buf, _ := make([]u16, 2, allocator)
			buf[0] = 0x3042
			buf[1] = 0x3044
			if req.location < 5 {
				return String_Result{units = buf, actual = UTF16_Range{4, 2}}, true // ends at 6 = cursor+1, BMP!
			}
			return String_Result{units = buf, actual = UTF16_Range{4, 2}}, true // starts at 4 = cursor-1, BMP!
		}

		s_ok := Surr_Stub{sel = UTF16_Range{2, 0}, mode_valid = true}
		c_ok := Client{
			data              = &s_ok,
			supports_property = ss_supports,
			bundle_identifier = ss_bid,
			selected_range    = ss_sel,
			marked_range      = ss_marked,
			string_from_range = ss_str,
		}
		ctx_ok := read_context(&c_ok)
		testing.expect(t, ctx_ok.supported)
		testing.expect_value(t, ctx_ok.left, "甲")
		testing.expect_value(t, ctx_ok.right, "乙")
		destroy_context_result(&ctx_ok)

		s_bad := Surr_Stub{sel = UTF16_Range{5, 0}, mode_valid = false}
		c_bad := Client{
			data              = &s_bad,
			supports_property = ss_supports,
			bundle_identifier = ss_bid,
			selected_range    = ss_sel,
			marked_range      = ss_marked,
			string_from_range = ss_str,
		}
		ctx_bad := read_context(&c_bad)
		testing.expect(t, ctx_bad.supported)
		testing.expect_value(t, ctx_bad.left, "")
		testing.expect_value(t, ctx_bad.right, "")
		destroy_context_result(&ctx_bad)
	}
}

@(test)
test_s08c_bounded_context_range_line_long_doc_and_rules :: proc(t: ^testing.T) {
	// 1. Numeric ranges (1, 20, 40, 80, 200) and "line" mode stop at line breaks on both sides
	//    while "line" crosses sentence-ending punctuation on the right.
	{
		doc := "前の行です。\n現在の行の左半分。さらに左側の文字"
		right_part := "。同じ行の二文目。同じ行の三文目\n次の行です。"
		full := strings.concatenate({doc, right_part})
		defer delete(full)

		fc: Fake_Client
		fake_client_init(&fc, full)
		defer fake_client_destroy(&fc)
		cursor_u16, _ := utf16_len_of_utf8(doc)
		fc.sel_start_u16 = cursor_u16
		fc.sel_len_u16 = 0
		c := fake_client_table(&fc)

		cr_line := model.context_range_line()
		ctx_line := read_context(&c, context.allocator, cr_line)
		defer destroy_context_result(&ctx_line)
		testing.expect(t, ctx_line.supported)
		testing.expect_value(t, ctx_line.left, "現在の行の左半分。さらに左側の文字")
		testing.expect_value(t, ctx_line.right, "。同じ行の二文目。同じ行の三文目")

		cr5, _ := model.context_range_chars(5)
		ctx5 := read_context(&c, context.allocator, cr5)
		defer destroy_context_result(&ctx5)
		testing.expect(t, ctx5.supported)
		testing.expect_value(t, ctx5.left, "左側の文字")
		testing.expect_value(t, ctx5.right, "。同じ行の")
	}

	// 2. Very long single-line document (50,000 chars left + 50,000 chars right):
	//    bounded to LINE_MAX_CONTEXT_RUNES (256) per side, 2 stringFromRange calls total (1/side),
	//    never calls length, completes well within a key budget (< 5 ms).
	{
		half := make_repeated("あ", 50_000)
		defer delete(half)
		huge := strings.concatenate({half, half})
		defer delete(huge)

		fc: Fake_Client
		fake_client_init(&fc, huge)
		defer fake_client_destroy(&fc)
		fc.sel_start_u16 = 50_000
		fc.sel_len_u16 = 0
		c := fake_client_table(&fc)

		calls_before := fc.string_from_calls
		t0 := time.tick_now()
		ctx_huge := read_context(&c, context.allocator, model.context_range_line())
		elapsed := time.tick_since(t0)
		defer destroy_context_result(&ctx_huge)

		testing.expect(t, ctx_huge.supported)
		testing.expect_value(t, utf8.rune_count_in_string(ctx_huge.left), model.LINE_MAX_CONTEXT_RUNES)
		testing.expect_value(t, utf8.rune_count_in_string(ctx_huge.right), model.LINE_MAX_CONTEXT_RUNES)
		testing.expect_value(t, fc.string_from_calls - calls_before, 2)
		testing.expect(t, time.duration_milliseconds(elapsed) < 100.0, "bounded line read must be fast on 100k-char line")

		// Measure 200 repeated bounded "line" reads against an O(1) UTF-16 backing store of
		// 100,000 chars (modeling NSString substringWithRange without Fake_Client's O(N) UTF-8 scan).
		O1_Doc :: struct {
			units:      []u16,
			cursor:     u64,
			str_calls:  int,
			max_req_u16: u64,
		}
		o1_units := make([]u16, 100_000)
		defer delete(o1_units)
		for idx in 0 ..< len(o1_units) {
			o1_units[idx] = 0x3042 // 'あ'
		}
		o1 := O1_Doc{units = o1_units, cursor = 50_000}
		o1_client := Client{
			data = &o1,
			supports_property = proc(data: rawptr, prop: u32) -> (bool, bool) {
				_ = data
				return prop == TSM_DOCUMENT_SUPPORT_DOCUMENT_ACCESS, true
			},
			bundle_identifier = proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool) {
				_ = data
				s, err := strings.clone("com.apple.TextEdit", allocator)
				return s, err == .None
			},
			selected_range = proc(data: rawptr) -> (UTF16_Range, bool) {
				d := (^O1_Doc)(data)
				return UTF16_Range{location = d.cursor, length = 0}, true
			},
			marked_range = proc(data: rawptr) -> (UTF16_Range, bool) {
				_ = data
				return NOT_FOUND_RANGE, true
			},
			string_from_range = proc(data: rawptr, req: UTF16_Range, allocator: runtime.Allocator) -> (String_Result, bool) {
				d := (^O1_Doc)(data)
				d.str_calls += 1
				if req.length > d.max_req_u16 {
					d.max_req_u16 = req.length
				}
				doc_len := u64(len(d.units))
				s := min(req.location, doc_len)
				e := min(req.location + req.length, doc_len)
				n := int(e - s)
				buf, err := make([]u16, n, allocator)
				if err != .None {
					return String_Result{actual = NOT_FOUND_RANGE}, false
				}
				copy(buf, d.units[s:e])
				return String_Result{units = buf, actual = UTF16_Range{location = s, length = u64(n)}}, true
			},
		}

		N_ITERS :: 200
		lat_ns: [N_ITERS]i64
		for it in 0 ..< N_ITERS {
			tb := time.tick_now()
			tmp := read_context(&o1_client, context.allocator, model.context_range_line())
			lat_ns[it] = time.duration_nanoseconds(time.tick_since(tb))
			testing.expect_value(t, utf8.rune_count_in_string(tmp.left), model.LINE_MAX_CONTEXT_RUNES)
			testing.expect_value(t, utf8.rune_count_in_string(tmp.right), model.LINE_MAX_CONTEXT_RUNES)
			destroy_context_result(&tmp)
		}
		testing.expect_value(t, o1.str_calls, N_ITERS * 2)
		testing.expect_value(t, o1.max_req_u16, u64(model.LINE_MAX_CONTEXT_RUNES))
		for a in 1 ..< N_ITERS {
			key := lat_ns[a]
			b := a - 1
			for b >= 0 && lat_ns[b] > key {
				lat_ns[b + 1] = lat_ns[b]
				b -= 1
			}
			lat_ns[b + 1] = key
		}
		p50_us := f64(lat_ns[N_ITERS / 2]) / 1e3
		p95_us := f64(lat_ns[(N_ITERS * 95) / 100]) / 1e3
		testing.expect(t, p95_us < 5_000.0, "100k-char single-line bounded read p95 must stay well under 5 ms")
		fmt.printf("s08c_line_read_100k: p50=%.2f us p95=%.2f us calls_per_read=2 max_req_u16=%d\n", p50_us, p95_us, o1.max_req_u16)
	}

	// 3. Excluded Office apps (Word/Excel/PowerPoint) and unsupported clients hold for EVERY range value.
	ranges := [?]model.Context_Range{
		{kind = .Chars, chars = 20},
		model.default_context_range(),
		{kind = .Chars, chars = 200},
		model.context_range_line(),
	}
	for bid in ([3]string{"com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint"}) {
		for cr in ranges {
			fc: Fake_Client
			fake_client_init(&fc, "長い一行のテキストです", Fake_Client_Config{bundle_id = bid})
			defer fake_client_destroy(&fc)
			fc.sel_start_u16 = 5
			fc.sel_len_u16 = 0
			c := fake_client_table(&fc)

			ctx := read_context(&c, context.allocator, cr)
			defer destroy_context_result(&ctx)
			testing.expect(t, !ctx.supported, "excluded app must report unsupported")
			testing.expect_value(t, fc.selected_range_calls, 0)
			testing.expect_value(t, fc.string_from_calls, 0)
		}
	}
	for cr in ranges {
		fc: Fake_Client
		fake_client_init(&fc, "長い一行のテキストです", Fake_Client_Config{no_document_access = true})
		defer fake_client_destroy(&fc)
		fc.sel_start_u16 = 5
		fc.sel_len_u16 = 0
		c := fake_client_table(&fc)
		ctx := read_context(&c, context.allocator, cr)
		defer destroy_context_result(&ctx)
		testing.expect(t, !ctx.supported)
		testing.expect_value(t, fc.string_from_calls, 0)
	}
}

@(test)
test_u4_undo_imk_range_mode_document_proof_and_offset :: proc(t: ^testing.T) {
	// 1. Measured macOS 27 NSTextView fact:
	//    committed "機会" at {5,2}, cursor at 7 -> setMarkedText("きかい", {3,0}, {5,2})
	//    Client's real text & mark are {5,3}, selectedRange {5,3}, length 8, stringFromRange({5,3})="きかい",
	//    while IMK's markedRange returns {7,3} (offset +2).
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "abcde機会", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			imk_range_mode = true,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		// read_context must never call length (design 10.4).
		ctx_pre := read_context(&c)
		testing.expect(t, ctx_pre.supported)
		testing.expect_value(t, fc.length_calls, 0)
		destroy_context_result(&ctx_pre)

		undo_ctx: Context_Result
		ur := undo_commit(&c, "機会", "きかい", context.allocator, &undo_ctx, UTF16_Range{5, 2})
		defer destroy_context_result(&undo_ctx)

		testing.expect_value(t, ur.status, Undo_Status.Ok)
		testing.expect(t, !ur.indeterminate)
		testing.expect_value(t, ur.marked_range, UTF16_Range{5, 3})
		testing.expect_value(t, ur.marked_loc_offset, i64(2))
		testing.expect_value(t, fake_client_text(&fc), "abcdeきかい")
		testing.expect(t, fc.has_marked)
		testing.expect_value(t, fc.marked_start_u16, u32(5))
		testing.expect_value(t, fc.marked_len_u16, u32(3))
		testing.expect_value(t, undo_ctx.left, "abcde")
		testing.expect_value(t, undo_ctx.right, "")

		// Raw markedRange still reports {7,3}, while adjusted client_marked_range reports {5,3}.
		raw_mr, raw_ok := c.marked_range(c.data)
		testing.expect(t, raw_ok)
		testing.expect_value(t, raw_mr, UTF16_Range{7, 3})
		c.marked_loc_offset = ur.marked_loc_offset
		adj_mr, adj_ok := client_marked_range(&c)
		testing.expect(t, adj_ok)
		testing.expect_value(t, adj_mr, UTF16_Range{5, 3})

		// Subsequent setMarkedText keeps the +2 offset in IMK mode.
		testing.expect(t, c.set_marked_text(c.data, "機械", UTF16_Range{2, 0}, NOT_FOUND_RANGE))
		raw_mr2, _ := c.marked_range(c.data)
		testing.expect_value(t, raw_mr2, UTF16_Range{7, 2})
		adj_mr2, _ := client_marked_range(&c)
		testing.expect_value(t, adj_mr2, UTF16_Range{5, 2})

		// insert_text_checked uses corrected markedRange to confirm commit range {5,2} and ends the offset.
		commit_r := NOT_FOUND_RANGE
		ist := insert_text_checked(&c, "機械", context.allocator, &commit_r)
		testing.expect_value(t, ist, Insert_Status.Confirmed)
		testing.expect_value(t, commit_r, UTF16_Range{5, 2})
		testing.expect_value(t, fake_client_text(&fc), "abcde機械")
		testing.expect(t, !fc.has_marked)
		testing.expect_value(t, fc.imk_marked_offset, i64(0))
	}

	// 2. Equal texts and prefix texts (both directions) in IMK mode:
	//    (a) honored replacementRange succeeds with exact offset;
	//    (b) ignored replacementRange clears the stray mark and keeps exact original document.
	Case_Pair :: struct {
		prefix:    string,
		committed: string,
		restored:  string,
		suffix:    string,
	}
	cases := [?]Case_Pair{
		{"abcde", "きかい", "きかい", ""},         // equal texts
		{"前", "おつ", "おつかれ", "後"},            // committed is prefix of restored
		{"前", "かめら", "かめ", "後"},              // restored is prefix of committed
		{"", "機会", "きかい", "末尾"},              // at start of document
		{"😀前", "桜🌸", "さくら", "🎉後"},           // non-BMP before, inside, and after
	}
	for cp in cases {
		// (a) Honored in IMK mode.
		{
			doc := strings.concatenate({cp.prefix, cp.committed, cp.suffix})
			defer delete(doc)
			want := strings.concatenate({cp.prefix, cp.restored, cp.suffix})
			defer delete(want)

			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{
				bundle_id      = "com.apple.TextEdit",
				imk_range_mode = true,
			}))
			defer fake_client_destroy(&fc)
			pre_u16, _ := utf16_len_of_utf8(cp.prefix)
			com_u16, _ := utf16_len_of_utf8(cp.committed)
			res_u16, _ := utf16_len_of_utf8(cp.restored)
			fake_client_set_cursor_u16(&fc, pre_u16 + com_u16)
			c := fake_client_table(&fc)

			ur := undo_commit(&c, cp.committed, cp.restored, context.allocator, nil, UTF16_Range{u64(pre_u16), u64(com_u16)})
			testing.expect_value(t, ur.status, Undo_Status.Ok)
			testing.expect(t, !ur.indeterminate)
			testing.expect_value(t, ur.marked_range, UTF16_Range{u64(pre_u16), u64(res_u16)})
			testing.expect_value(t, ur.marked_loc_offset, i64(com_u16))
			testing.expect_value(t, fake_client_text(&fc), want)
			testing.expect(t, fc.has_marked)
		}
		// (b) Ignored replacementRange in both old and IMK modes: original document preserved, no mark left.
		for imk_mode in ([2]bool{false, true}) {
			doc := strings.concatenate({cp.prefix, cp.committed, cp.suffix})
			defer delete(doc)

			fc: Fake_Client
			testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{
				bundle_id                = "com.apple.TextEdit",
				imk_range_mode           = imk_mode,
				ignore_replacement_range = true,
			}))
			defer fake_client_destroy(&fc)
			pre_u16, _ := utf16_len_of_utf8(cp.prefix)
			com_u16, _ := utf16_len_of_utf8(cp.committed)
			fake_client_set_cursor_u16(&fc, pre_u16 + com_u16)
			c := fake_client_table(&fc)

			ur := undo_commit(&c, cp.committed, cp.restored, context.allocator, nil, UTF16_Range{u64(pre_u16), u64(com_u16)})
			testing.expect_value(t, ur.status, Undo_Status.Ignored_Replacement_Range)
			testing.expect(t, !ur.indeterminate)
			testing.expect_value(t, fake_client_text(&fc), doc)
			testing.expect(t, !fc.has_marked)
		}
	}

	// 3. Indeterminate when document cannot prove either outcome (e.g. length throws after shifted markedRange):
	//    committed text is NEVER cleared; once length recovers, reconcile_indeterminate_undo confirms
	//    restoration and returns the exact markedRange offset (+2).
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "abcde機会", Fake_Client_Config{
			bundle_id       = "com.apple.TextEdit",
			imk_range_mode  = true,
			throw_on_length = true,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ur := undo_commit(&c, "機会", "きかい", context.allocator, nil, UTF16_Range{5, 2})
		testing.expect_value(t, ur.status, Undo_Status.Post_Read_Failed)
		testing.expect(t, ur.indeterminate)
		testing.expect_value(t, fc.set_marked_calls, 1) // never cleared!
		testing.expect_value(t, fake_client_text(&fc), "abcdeきかい")
		testing.expect(t, fc.has_marked)

		// While length is still unavailable, reconciliation stays Still_Unknown and never wipes text.
		rec_off: i64 = 0
		r1, mv1 := reconcile_indeterminate_undo(&c, "機会", "きかい", ur.target_range, ur.expected_marked, context.allocator, NOT_FOUND, &rec_off)
		testing.expect_value(t, r1, Undo_Reconcile_Status.Still_Unknown)
		testing.expect(t, !mv1)
		testing.expect_value(t, fake_client_text(&fc), "abcdeきかい")

		// Once length recovers (with len_before = 7), reconciliation proves restoration and returns offset +2.
		fc.config.throw_on_length = false
		r2, mv2 := reconcile_indeterminate_undo(&c, "機会", "きかい", ur.target_range, ur.expected_marked, context.allocator, 7, &rec_off)
		testing.expect_value(t, r2, Undo_Reconcile_Status.Confirmed_Restored)
		testing.expect(t, mv2)
		testing.expect_value(t, rec_off, i64(2))
	}

	// 4. Post-mutation insert_text exception with active marked_loc_offset still confirms exact commit range.
	{
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, "abcde機会", Fake_Client_Config{
			bundle_id      = "com.apple.TextEdit",
			imk_range_mode = true,
		}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		ur := undo_commit(&c, "機会", "きかい", context.allocator, nil, UTF16_Range{5, 2})
		testing.expect_value(t, ur.status, Undo_Status.Ok)
		c.marked_loc_offset = ur.marked_loc_offset

		// Pre-mutation insert failure returns .Failed.
		fc.config.throw_on_insert_count = 1
		commit_r := NOT_FOUND_RANGE
		testing.expect_value(t, insert_text_checked(&c, "機会", context.allocator, &commit_r), Insert_Status.Failed)
		testing.expect_value(t, commit_r, NOT_FOUND_RANGE)
		testing.expect_value(t, fake_client_text(&fc), "abcdeきかい")

		// Post-mutation insert exception returns .Confirmed with exact {5, 2}.
		fc.config.throw_after_insert_count = 1
		testing.expect_value(t, insert_text_checked(&c, "機会", context.allocator, &commit_r), Insert_Status.Confirmed)
		testing.expect_value(t, commit_r, UTF16_Range{5, 2})
		testing.expect_value(t, fake_client_text(&fc), "abcde機会")
	}
}

@(test)
test_u5_fake_client_imk_mode_normal_composition_over_selection :: proc(t: ^testing.T) {
	// U4 low 2: in imk_range_mode, starting a normal composition (no replacementRange)
	// over a non-empty selection must not set a spurious imk_marked_offset.
	fc: Fake_Client
	testing.expect(t, fake_client_init(&fc, "abcdef", Fake_Client_Config{
		bundle_id      = "com.apple.TextEdit",
		imk_range_mode = true,
	}))
	defer fake_client_destroy(&fc)
	fake_client_set_selection_u16(&fc, 2, 2) // select "cd" (pre_cursor_u16 = 4, target_start = 2)
	c := fake_client_table(&fc)

	testing.expect(t, c.set_marked_text(c.data, "あ", UTF16_Range{1, 0}, NOT_FOUND_RANGE))
	testing.expect_value(t, fc.imk_marked_offset, i64(0))
	testing.expect_value(t, fake_client_text(&fc), "abあef")
	mr1, mr1_ok := c.marked_range(c.data)
	testing.expect(t, mr1_ok)
	testing.expect_value(t, mr1, UTF16_Range{2, 1})
	sel1, sel1_ok := c.selected_range(c.data)
	testing.expect(t, sel1_ok)
	testing.expect_value(t, sel1, UTF16_Range{3, 0})

	// Subsequent normal update keeps offset 0.
	testing.expect(t, c.set_marked_text(c.data, "あい", UTF16_Range{2, 0}, NOT_FOUND_RANGE))
	testing.expect_value(t, fc.imk_marked_offset, i64(0))
	mr2, mr2_ok := c.marked_range(c.data)
	testing.expect(t, mr2_ok)
	testing.expect_value(t, mr2, UTF16_Range{2, 2})
	testing.expect_value(t, fake_client_text(&fc), "abあいef")

	// Insert clears marked text cleanly, then starting over a selection at 0 also gives offset 0.
	testing.expect(t, c.insert_text(c.data, "愛", NOT_FOUND_RANGE))
	testing.expect_value(t, fake_client_text(&fc), "ab愛ef")
	fake_client_set_selection_u16(&fc, 0, 2) // select "ab"
	testing.expect(t, c.set_marked_text(c.data, "か", UTF16_Range{1, 0}, NOT_FOUND_RANGE))
	testing.expect_value(t, fc.imk_marked_offset, i64(0))
	mr3, mr3_ok := c.marked_range(c.data)
	testing.expect(t, mr3_ok)
	testing.expect_value(t, mr3, UTF16_Range{0, 1})
	testing.expect_value(t, fake_client_text(&fc), "か愛ef")

	// Giving a valid replacementRange still sets the InputMethodKit shift offset.
	testing.expect(t, c.insert_text(c.data, "化", NOT_FOUND_RANGE))
	testing.expect_value(t, fake_client_text(&fc), "化愛ef")
	fake_client_set_cursor_u16(&fc, 2) // right after "化愛"
	testing.expect(t, c.set_marked_text(c.data, "あい", UTF16_Range{2, 0}, UTF16_Range{1, 1}))
	testing.expect_value(t, fc.imk_marked_offset, i64(1))
	mr4, mr4_ok := c.marked_range(c.data)
	testing.expect(t, mr4_ok)
	testing.expect_value(t, mr4, UTF16_Range{2, 2})
}

@(test)
test_context_trims_unicode_line_and_paragraph_separators :: proc(t: ^testing.T) {
	for sep in ([2]string{"\u2028", "\u2029"}) {
		doc := strings.concatenate({"前の行", sep, "今の行", sep, "次の行"})
		defer delete(doc)
		fc: Fake_Client
		testing.expect(t, fake_client_init(&fc, doc, Fake_Client_Config{bundle_id = "com.apple.TextEdit"}))
		defer fake_client_destroy(&fc)
		c := fake_client_table(&fc)

		// Cursor right after the first separator in "line" mode: left context must be empty, right context stops before second separator.
		cursor_b := u32(len("前の行") + len(sep))
		fake_client_set_cursor_byte(&fc, cursor_b)
		ctx := read_context(&c, context_range = model.context_range_line())
		testing.expect(t, ctx.supported)
		testing.expect_value(t, ctx.left, "")
		testing.expect_value(t, ctx.right, "今の行")
		destroy_context_result(&ctx)
	}
}

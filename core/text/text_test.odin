#+test
package text

import "core:testing"

@(test)
test_utf16_ascii_and_japanese :: proc(t: ^testing.T) {
	s := transmute([]u8)string("あa😀漢")
	// あ: 3 bytes, 1 u16; a: 1 byte, 1 u16; 😀: 4 bytes, 2 u16; 漢: 3 bytes, 1 u16
	// Total: 11 bytes, 5 u16 units.
	testing.expect_value(t, unit_count(s), u32(5))
	testing.expect_value(t, utf16_of_byte(s, 0), u32(0))
	testing.expect_value(t, utf16_of_byte(s, 3), u32(1))
	testing.expect_value(t, utf16_of_byte(s, 4), u32(2))
	testing.expect_value(t, utf16_of_byte(s, 8), u32(4))
	testing.expect_value(t, utf16_of_byte(s, 11), u32(5))

	testing.expect_value(t, byte_of_utf16(s, 0), u32(0))
	testing.expect_value(t, byte_of_utf16(s, 1), u32(3))
	testing.expect_value(t, byte_of_utf16(s, 2), u32(4))
	testing.expect_value(t, byte_of_utf16(s, 3), u32(8)) // mid-surrogate snaps forward
	testing.expect_value(t, byte_of_utf16(s, 4), u32(8))
	testing.expect_value(t, byte_of_utf16(s, 5), u32(11))
	testing.expect_value(t, byte_of_utf16(s, 99), u32(11))
}

@(test)
test_range_ok :: proc(t: ^testing.T) {
	s := transmute([]u8)string("あ😀")
	testing.expect(t, range_ok(s, Range{0, 0}))
	testing.expect(t, range_ok(s, Range{0, 3}))
	testing.expect(t, range_ok(s, Range{3, 4}))
	testing.expect(t, range_ok(s, Range{0, 7}))
	testing.expect(t, range_ok(s, Range{7, 0}))
	testing.expect(t, !range_ok(s, Range{1, 2}))
	testing.expect(t, !range_ok(s, Range{0, 2}))
	testing.expect(t, !range_ok(s, Range{3, 2}))
	testing.expect(t, !range_ok(s, Range{8, 0}))
	testing.expect(t, !range_ok(s, Range{3, 5}))
}

@(test)
test_shift_range :: proc(t: ^testing.T) {
	edit := Range{start = 10, len = 5}

	before := shift_range(Range{start = 2, len = 8}, edit, 2)
	testing.expect_value(t, before, Shift_Result{range = Range{2, 8}, shifted = false, overlap = false})

	after_shrink := shift_range(Range{start = 15, len = 4}, edit, 2)
	testing.expect_value(t, after_shrink, Shift_Result{range = Range{12, 4}, shifted = true, overlap = false})

	after_grow := shift_range(Range{start = 17, len = 3}, edit, 9)
	testing.expect_value(t, after_grow, Shift_Result{range = Range{21, 3}, shifted = true, overlap = false})

	overlap := shift_range(Range{start = 12, len = 4}, edit, 2)
	testing.expect_value(t, overlap.overlap, true)
}

@(test)
test_sentence_end :: proc(t: ^testing.T) {
	s := transmute([]u8)string("あ。い！う？え｡a!b?c\n")
	testing.expect_value(t, sentence_end(s, 0), u32(0))   // あ
	testing.expect_value(t, sentence_end(s, 3), u32(3))   // 。
	testing.expect_value(t, sentence_end(s, 9), u32(3))   // ！
	testing.expect_value(t, sentence_end(s, 15), u32(3))  // ？
	testing.expect_value(t, sentence_end(s, 21), u32(3))  // ｡
	testing.expect_value(t, sentence_end(s, 25), u32(1))  // !
	testing.expect_value(t, sentence_end(s, 27), u32(1))  // ?
	testing.expect_value(t, sentence_end(s, 29), u32(1))  // \n
	testing.expect_value(t, sentence_end(s, 30), u32(0))  // past end
}

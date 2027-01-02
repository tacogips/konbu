#+test
package segs

import "core:testing"

@(test)
test_split_path_partition :: proc(t: ^testing.T) {
	starts := [4]u16{0, 2, 3, 5}
	ends := [4]u16{2, 3, 5, 7}
	breaks := [4]bool{false, false, true, false}
	out: [4]Segment

	n := split_path(starts[:], ends[:], breaks[:], out[:])
	testing.expect_value(t, n, u32(2))
	testing.expect_value(t, out[0], Segment{start = 0, end = 3, node_start = 0, node_end = 2})
	testing.expect_value(t, out[1], Segment{start = 3, end = 7, node_start = 2, node_end = 4})
}

@(test)
test_keep_surface :: proc(t: ^testing.T) {
	prev := [2]Segment{
		{start = 0, end = 3, node_start = 0, node_end = 1},
		{start = 3, end = 6, node_start = 1, node_end = 2},
	}
	cur := [3]Segment{
		{start = 0, end = 3, node_start = 0, node_end = 1},
		{start = 3, end = 6, node_start = 1, node_end = 2},
		{start = 6, end = 8, node_start = 2, node_end = 3},
	}
	r0 := keep_surface(cur[:], 3, prev[:], 2, 0)
	testing.expect(t, r0.keep)
	testing.expect_value(t, r0.prev_idx, u32(0))

	r1 := keep_surface(cur[:], 3, prev[:], 2, 1)
	testing.expect(t, r1.keep)
	testing.expect_value(t, r1.prev_idx, u32(1))

	// Last segment is never kept.
	r2 := keep_surface(cur[:], 3, prev[:], 2, 2)
	testing.expect(t, !r2.keep)
}

@(test)
test_can_settle_reading_and_limit :: proc(t: ^testing.T) {
	testing.expect(t, !can_settle_reading(0))
	testing.expect(t, !can_settle_reading(23))
	testing.expect(t, !can_settle_reading(24))
	testing.expect(t, can_settle_reading(25))
	testing.expect(t, can_settle_reading(64))

	short_segs := [3]Segment{
		{start = 0, end = 6, node_start = 0, node_end = 1},
		{start = 6, end = 14, node_start = 1, node_end = 2},
		{start = 14, end = 24, node_start = 2, node_end = 3},
	}
	// At or below 24 kana, settle never advances prev_settled even with large tail and unchanged+covered bits.
	testing.expect_value(t, settle(short_segs[:], 3, 24, 0, 0b0111, 0b0111, 0, true), u16(0))
	testing.expect_value(t, settle(short_segs[:], 3, 24, 6, 0b0111, 0b0111, 0, true), u16(6))

	// At 25 kana (above 24), normal settling rules apply.
	long_segs := [3]Segment{
		{start = 0, end = 6, node_start = 0, node_end = 1},
		{start = 6, end = 14, node_start = 1, node_end = 2},
		{start = 14, end = 25, node_start = 2, node_end = 3},
	}
	testing.expect_value(t, settle(long_segs[:], 3, 25, 0, 0b0011, 0b0001, 0, false), u16(14))
	testing.expect_value(t, settle(long_segs[:], 3, 25, 0, 0b0011, 0b0001, 0b0010, false), long_segs[0].end)
	testing.expect_value(t, settle(long_segs[:], 3, 25, 0, 0b0011, 0b0011, 0b0010, false), u16(14))
	testing.expect_value(t, settle(long_segs[:], 3, 25, 0, 0b0011, 0b0001, 0b0010, true), u16(14))
}

@(test)
test_settle_and_commit_boundary :: proc(t: ^testing.T) {
	segs_arr := [4]Segment{
		{start = 0, end = 10, node_start = 0, node_end = 1},
		{start = 10, end = 18, node_start = 1, node_end = 2},
		{start = 18, end = 30, node_start = 2, node_end = 3},
		{start = 30, end = 42, node_start = 3, node_end = 4},
	}

	// Only seg 0 has unchanged+covered (bit 0); seg 1 has unchanged (bit 1) and tail = 24 >= 8 -> settles too.
	s := settle(segs_arr[:], 4, 42, 0, 0b0011, 0b0001, 0, false)
	testing.expect_value(t, s, u16(18))

	// Settled boundary never moves back.
	s2 := settle(segs_arr[:], 4, 42, 18, 0, 0, 0, false)
	testing.expect_value(t, s2, u16(18))

	// Above 40 kana: cutoff = 42 - 24 = 18, settled = 18 -> commits 18.
	cb := commit_boundary(segs_arr[:], 4, 42, 18)
	testing.expect_value(t, cb, u16(18))

	// At 48 kana with settled = 0: commits first segment (10).
	segs_arr[3].end = 48
	cb_hard := commit_boundary(segs_arr[:], 4, 48, 0)
	testing.expect_value(t, cb_hard, u16(10))

	// At or below 40 kana: commits 0.
	testing.expect_value(t, commit_boundary(segs_arr[:], 4, 40, 18), u16(0))
}

@(test)
test_resize :: proc(t: ^testing.T) {
	segs_arr := [2]Segment{
		{start = 0, end = 3, node_start = 0, node_end = 1},
		{start = 3, end = 6, node_start = 1, node_end = 2},
	}
	r1 := resize(segs_arr[:], 2, 0, 1, 6)
	testing.expect(t, r1.ok)
	testing.expect_value(t, r1.start, u16(0))
	testing.expect_value(t, r1.new_end, u16(4))

	r2 := resize(segs_arr[:], 2, 0, -2, 6)
	testing.expect(t, r2.ok)
	testing.expect_value(t, r2.new_end, u16(1))

	// Shrinking to 0 length fails.
	r3 := resize(segs_arr[:], 2, 0, -3, 6)
	testing.expect(t, !r3.ok)

	// Growing past reading_len fails.
	r4 := resize(segs_arr[:], 2, 1, 1, 6)
	testing.expect(t, !r4.ok)
}

@(private = "file")
to_codepoints_test :: proc(s: string, allocator := context.allocator) -> []u32 {
	arr := make([dynamic]u32, 0, len(s), allocator)
	for r in s {
		append(&arr, u32(r))
	}
	return arr[:]
}

@(test)
test_chunk_boundary_selection :: proc(t: ^testing.T) {
	// 1. Sentence-end preferred over later clause punctuation, closing quote stays attached.
	{
		rs := to_codepoints_test("あいうえお。」かきくけこ、さしすせそ")
		defer delete(rs)
		cc := find_punctuation_cut(rs, 0, 14)
		testing.expect(t, cc.found)
		testing.expect_value(t, cc.cut, u32(7))
	}

	// 2. Clause punctuation used when no sentence-end fits inside window.
	{
		rs := to_codepoints_test("あいうえお、かきくけこ、さしすせそ")
		defer delete(rs)
		cc := find_punctuation_cut(rs, 0, 14)
		testing.expect(t, cc.found)
		testing.expect_value(t, cc.cut, u32(12))
	}

	// 3. Protected ASCII runs are never split at ',' / '!' / '?'.
	{
		rs := to_codepoints_test("あいう12,800foo!bar?bazえおかきくけ")
		defer delete(rs)
		cc := find_punctuation_cut(rs, 0, 20)
		testing.expect(t, !cc.found)
	}

	// 4. ASCII '!' followed by non-protected rune is a valid sentence-end cut.
	{
		rs := to_codepoints_test("あいうHello!えおかきくけこさしすせ")
		defer delete(rs)
		cc := find_punctuation_cut(rs, 0, 14)
		testing.expect(t, cc.found)
		testing.expect_value(t, cc.cut, u32(9))
	}

	// 5. choose_segment_cut respects lookahead and avoids cutting inside a protected run.
	{
		rs := to_codepoints_test("あいうえおかきくけこ1234567890さしす")
		defer delete(rs)
		seg_ends := [?]u16{4, 10, 15, 16}
		cut := choose_segment_cut(rs, 0, 16, seg_ends[:], 4)
		testing.expect_value(t, cut, u32(10))
	}

	// 6. choose_segment_cut on a contiguous >max_len protected run falls back to pos + max_len.
	{
		rs := to_codepoints_test("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
		defer delete(rs)
		cut := choose_segment_cut(rs, 0, 16, nil, 4)
		testing.expect_value(t, cut, u32(16))
	}
}

#+test
package dict

import "core:testing"

@(test)
test_pack_unpack_roundtrip :: proc(t: ^testing.T) {
	cases := [?]Token{
		{lid = 0, rid = 0, cost = 0, value_idx = 0},
		{lid = 2671, rid = 2671, cost = 32767, value_idx = 981229},
		{lid = 4095, rid = 4095, cost = 65535, value_idx = 16777215},
		{lid = 1851, rid = 1920, cost = 7132, value_idx = 42},
	}
	for c in cases {
		raw := pack_token(c)
		got := unpack_token(raw)
		testing.expect_value(t, got, c)
	}
}

@(test)
test_key_hash_and_equal :: proc(t: ^testing.T) {
	empty := []u8{}
	testing.expect_value(t, key_hash(empty), FNV_OFFSET_BASIS)
	testing.expect(t, key_hash(transmute([]u8)string("a")) != key_hash(transmute([]u8)string("b")))

	pool := transmute([]u8)string("abcdef")
	testing.expect(t, key_equal(pool, 0, 3, transmute([]u8)string("abc")))
	testing.expect(t, key_equal(pool, 3, 6, transmute([]u8)string("def")))
	testing.expect(t, key_equal(pool, 2, 2, empty))
	testing.expect(t, !key_equal(pool, 0, 3, transmute([]u8)string("abd")))
	testing.expect(t, !key_equal(pool, 0, 2, transmute([]u8)string("abc")))
	testing.expect(t, !key_equal(pool, 4, 2, empty))
}

@(test)
test_find_key_and_value :: proc(t: ^testing.T) {
	pool := transmute([]u8)string("foo" + "bar" + "baz")
	offsets := [?]u32{0, 3, 6, 9}
	slots := [8]u32{}
	// Insert keys 0, 1, 2 with linear probing.
	for i in u32(0) ..< 3 {
		k := pool[offsets[i]:offsets[i + 1]]
		pos := key_hash(k) & 7
		for slots[pos] != 0 {
			pos = (pos + 1) & 7
		}
		slots[pos] = i + 1
	}

	r0 := find_key(slots[:], offsets[:], pool, transmute([]u8)string("foo"))
	testing.expect(t, r0.found && r0.idx == 0)
	r1 := find_key(slots[:], offsets[:], pool, transmute([]u8)string("bar"))
	testing.expect(t, r1.found && r1.idx == 1)
	r2 := find_value(slots[:], offsets[:], pool, transmute([]u8)string("baz"))
	testing.expect(t, r2.found && r2.idx == 2)
	miss := find_key(slots[:], offsets[:], pool, transmute([]u8)string("qux"))
	testing.expect(t, !miss.found)
	miss2 := find_value(slots[:], offsets[:], pool, transmute([]u8)string("qux"))
	testing.expect(t, !miss2.found)
}

@(test)
test_token_span_and_edge_cost :: proc(t: ^testing.T) {
	kt := [?]u32{0, 2, 2, 5}
	testing.expect_value(t, token_span(kt[:], 0), Span{start = 0, count = 2})
	testing.expect_value(t, token_span(kt[:], 1), Span{start = 2, count = 0})
	testing.expect_value(t, token_span(kt[:], 2), Span{start = 2, count = 3})
	testing.expect_value(t, token_span(kt[:], 3), Span{start = 0, count = 0})

	conns := [?]i16{10, 20, 30, 40}
	testing.expect_value(t, edge_cost(conns[:], 2, 0, 0), i16(10))
	testing.expect_value(t, edge_cost(conns[:], 2, 0, 1), i16(20))
	testing.expect_value(t, edge_cost(conns[:], 2, 1, 0), i16(30))
	testing.expect_value(t, edge_cost(conns[:], 2, 1, 1), i16(40))
}

@(test)
test_v3_pack_unpack_primitives :: proc(t: ^testing.T) {
	// pos_pair roundtrip
	pair_cases := [?]Pos_Pair{
		{lid = 0, rid = 0, cost_hi = 0},
		{lid = 1851, rid = 2671, cost_hi = 1},
		{lid = 4095, rid = 4095, cost_hi = 255},
	}
	for p in pair_cases {
		raw := pack_pos_pair(p.lid, p.rid, p.cost_hi)
		got := unpack_pos_pair(raw)
		testing.expect_value(t, got, p)
	}

	// compact_token roundtrip including high cost (>= 16384) and high pair_id (>= 4096)
	pairs := make([]u32, 5000)
	defer delete(pairs)
	pairs[0] = pack_pos_pair(12, 34, 0)
	pairs[4097] = pack_pos_pair(2671, 1920, 1) // cost_hi = 1 -> +16384
	tok0 := Token{lid = 12, rid = 34, cost = 7132, value_idx = 42}
	ct0 := pack_compact_token(tok0.value_idx, 0, tok0.cost & 0x3FFF)
	r0 := unpack_compact_token(ct0.w0, ct0.w1, pairs)
	testing.expect(t, r0.ok)
	testing.expect_value(t, r0.tok, tok0)

	tok1 := Token{lid = 2671, rid = 1920, cost = 32767, value_idx = 1048575}
	ct1 := pack_compact_token(tok1.value_idx, 4097, tok1.cost & 0x3FFF)
	r1 := unpack_compact_token(ct1.w0, ct1.w1, pairs)
	testing.expect(t, r1.ok)
	testing.expect_value(t, r1.tok, tok1)

	// OOB pair_id rejected
	ct_oob := pack_compact_token(1, 5000, 10)
	r_oob := unpack_compact_token(ct_oob.w0, ct_oob.w1, pairs)
	testing.expect(t, !r_oob.ok)

	// u24 reverse index roundtrip
	rev_cases := [?]Rev_Entry{
		{tok_idx = 0, is_last = false},
		{tok_idx = 0, is_last = true},
		{tok_idx = 0x7FFFFF, is_last = false},
		{tok_idx = 0x7FFFFF, is_last = true},
		{tok_idx = 123456, is_last = true},
	}
	for rc in rev_cases {
		raw := pack_u24_rev(rc.tok_idx, rc.is_last)
		got := unpack_u24_rev(raw)
		testing.expect_value(t, got, rc)
	}
}

@(test)
test_v3_bytes_cmp_and_block_search :: proc(t: ^testing.T) {
	pool := transmute([]u8)string("ab" + "abc" + "abd")
	testing.expect_value(t, bytes_cmp(pool, 0, 2, transmute([]u8)string("ab")), i32(0))
	testing.expect_value(t, bytes_cmp(pool, 0, 2, transmute([]u8)string("abc")), i32(-1))
	testing.expect_value(t, bytes_cmp(pool, 2, 5, transmute([]u8)string("ab")), i32(1))
	testing.expect_value(t, bytes_cmp(pool, 2, 5, transmute([]u8)string("abd")), i32(-1))
	testing.expect_value(t, bytes_cmp(pool, 5, 8, transmute([]u8)string("abc")), i32(1))
	testing.expect_value(t, bytes_cmp(pool, 5, 2, transmute([]u8)string("a")), i32(-1))

	// Build 3 blocks with short leaders ("ab", "def", "xyz") and a long leader (260 bytes)
	blocks := make([dynamic]u8)
	defer delete(blocks)
	dir := make([dynamic]Block_Entry)
	defer delete(dir)

	append(&dir, Block_Entry{byte_off = u32(len(blocks)), aux_base = 0})
	append(&blocks, u8(2), 'a', 'b')
	append(&dir, Block_Entry{byte_off = u32(len(blocks)), aux_base = 10})
	append(&blocks, u8(3), 'd', 'e', 'f')
	append(&dir, Block_Entry{byte_off = u32(len(blocks)), aux_base = 25})
	// Long leader: 255 escape + u16le(260) + 260 'm' bytes
	append(&blocks, u8(255), u8(260 & 0xFF), u8(260 >> 8))
	for _ in 0 ..< 260 do append(&blocks, 'm')
	append(&dir, Block_Entry{byte_off = u32(len(blocks)), aux_base = 40})

	// read_leader_span on short and escaped leaders
	ls0 := read_leader_span(blocks[:], dir[0].byte_off, dir[1].byte_off)
	testing.expect(t, ls0.ok && string(blocks[ls0.off:ls0.end]) == "ab")
	ls2 := read_leader_span(blocks[:], dir[2].byte_off, dir[3].byte_off)
	testing.expect(t, ls2.ok && ls2.end - ls2.off == 260)
	// Truncated leader rejected
	bad_ls := read_leader_span(blocks[:], dir[2].byte_off, dir[2].byte_off + 2)
	testing.expect(t, !bad_ls.ok)

	// find_compact_block
	r_before := find_compact_block(blocks[:], dir[:], transmute([]u8)string("aa"))
	testing.expect(t, !r_before.found)
	r_b0 := find_compact_block(blocks[:], dir[:], transmute([]u8)string("ab"))
	testing.expect(t, r_b0.found && r_b0.idx == 0)
	r_b0_mid := find_compact_block(blocks[:], dir[:], transmute([]u8)string("ccc"))
	testing.expect(t, r_b0_mid.found && r_b0_mid.idx == 0)
	r_b1 := find_compact_block(blocks[:], dir[:], transmute([]u8)string("def"))
	testing.expect(t, r_b1.found && r_b1.idx == 1)
	r_b2 := find_compact_block(blocks[:], dir[:], transmute([]u8)string("zzz"))
	testing.expect(t, r_b2.found && r_b2.idx == 2)

	// find_token_block
	tb0 := find_token_block(dir[:], 0)
	testing.expect(t, tb0.found && tb0.idx == 0)
	tb9 := find_token_block(dir[:], 9)
	testing.expect(t, tb9.found && tb9.idx == 0)
	tb10 := find_token_block(dir[:], 10)
	testing.expect(t, tb10.found && tb10.idx == 1)
	tb39 := find_token_block(dir[:], 39)
	testing.expect(t, tb39.found && tb39.idx == 2)
	tb_oob := find_token_block(dir[:], 40)
	testing.expect(t, !tb_oob.found)
}

@(test)
test_v3_popcount64_and_edge_cost_compact :: proc(t: ^testing.T) {
	testing.expect_value(t, popcount64(0), u32(0))
	testing.expect_value(t, popcount64(1), u32(1))
	testing.expect_value(t, popcount64(0xFFFFFFFFFFFFFFFF), u32(64))
	testing.expect_value(t, popcount64(0x5555555555555555), u32(32))
	testing.expect_value(t, popcount64(0x8000000000000001), u32(2))
	testing.expect_value(t, popcount64(0x0123456789ABCDEF), u32(32))

	// Build a 2-row, 320-col (wpr=5, cpr=2) compact connection matrix crossing chunk boundary (word 4)
	pos_count :: u32(320)
	wpr :: u32(5)
	cpr :: u32(2)
	mask := make([]u64, pos_count * wpr)
	defer delete(mask)
	row_bases := make([]u32, pos_count + 1)
	defer delete(row_bases)
	row_modes := make([]i16, pos_count)
	defer delete(row_modes)
	chunk_ranks := make([]u16, pos_count * cpr)
	defer delete(chunk_ranks)
	exc_vals := make([dynamic]i16)
	defer delete(exc_vals)

	for r in u32(0) ..< pos_count {
		row_modes[r] = i16(100 + r)
		row_bases[r] = u32(len(exc_vals))
		row_ones: u32 = 0
		for c in u32(0) ..< pos_count {
			if (c % 37) == (r % 37) {
				mask[r * wpr + (c >> 6)] |= (u64(1) << (c & 63))
				append(&exc_vals, i16((r * 7 + c * 13) % 30000))
			}
		}
		for wi in u32(0) ..< wpr {
			if (wi & 3) == 0 {
				chunk_ranks[r * cpr + (wi >> 2)] = u16(row_ones)
			}
			row_ones += popcount64(mask[r * wpr + wi])
		}
	}
	row_bases[pos_count] = u32(len(exc_vals))

	for r in u16(0) ..< 10 {
		for c in u16(0) ..< u16(pos_count) {
			got := edge_cost_compact(mask, row_bases, row_modes, chunk_ranks, exc_vals[:], wpr, cpr, r, c)
			want := i16((u32(r) * 7 + u32(c) * 13) % 30000) if (u32(c) % 37) == (u32(r) % 37) else i16(100 + u32(r))
			testing.expect_value(t, got, want)
		}
	}
}

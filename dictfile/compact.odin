package dictfile

import "core:mem"
import "konbu:core/dict"

COMPACT_BLOCK_SIZE    :: dict.COMPACT_BLOCK_SIZE
MAX_POS_PAIRS         :: dict.MAX_POS_PAIRS
MAX_COMPACT_VALUES    :: dict.MAX_COMPACT_VALUES
MAX_COMPACT_TOKENS    :: dict.MAX_COMPACT_TOKENS
MAX_COMPACT_STR_BYTES :: 512

// Directory entry for one front-coded block of up to COMPACT_BLOCK_SIZE entries.
// Matches core/dict.Block_Entry directly on little-endian macOS so mapped
// directories pass straight into verified core/dict binary searches.
Compact_Block_Entry :: dict.Block_Entry

#assert(size_of(Compact_Block_Entry) == 8)
#assert(align_of(Compact_Block_Entry) == 4)
#assert(ODIN_ENDIAN == .Little)

// Pack (lid, rid, cost_hi) into one 32-bit entry of `token_pos_pairs`.
pack_pos_pair :: proc(lid: u16, rid: u16, cost_hi: u16) -> u32 {
	return dict.pack_pos_pair(lid, rid, cost_hi)
}

unpack_pos_pair :: proc(raw: u32) -> (lid: u16, rid: u16, cost_hi: u16) {
	p := dict.unpack_pos_pair(raw)
	return p.lid, p.rid, p.cost_hi
}

// Pack a 48-bit (6-byte) compact token via verified core/dict.pack_compact_token.
pack_compact_token :: proc(value_idx: u32, pair_id: u32, cost_lo: u16) -> [6]u8 {
	ct := dict.pack_compact_token(value_idx, pair_id, cost_lo)
	return [6]u8{
		u8(ct.w0 & 0xFF),
		u8((ct.w0 >> 8) & 0xFF),
		u8((ct.w0 >> 16) & 0xFF),
		u8((ct.w0 >> 24) & 0xFF),
		u8(ct.w1 & 0xFF),
		u8((ct.w1 >> 8) & 0xFF),
	}
}

unpack_compact_token :: proc(raw6: []u8, pairs: []u32) -> (dict.Token, bool) {
	if len(raw6) < 6 {
		return {}, false
	}
	w0 := u32(raw6[0]) | (u32(raw6[1]) << 8) | (u32(raw6[2]) << 16) | (u32(raw6[3]) << 24)
	w1 := u16(raw6[4]) | (u16(raw6[5]) << 8)
	res := dict.unpack_compact_token(w0, w1, pairs)
	return res.tok, res.ok
}

pack_u24_rev :: proc(tok_idx: u32, is_last: bool) -> [3]u8 {
	v := dict.pack_u24_rev(tok_idx, is_last)
	return [3]u8{
		u8(v & 0xFF),
		u8((v >> 8) & 0xFF),
		u8((v >> 16) & 0xFF),
	}
}

unpack_u24_rev :: proc(raw3: []u8) -> (tok_idx: u32, is_last: bool) {
	if len(raw3) < 3 {
		return 0, false
	}
	v := u32(raw3[0]) | (u32(raw3[1]) << 8) | (u32(raw3[2]) << 16)
	r := dict.unpack_u24_rev(v)
	return r.tok_idx, r.is_last
}

// Read the uncompressed leader string at the start of a front-coded block
// via verified core/dict.read_leader_span.
@(private)
read_block_leader :: proc(blocks: []u8, start_off: int, end_off: int) -> (leader: []u8, next_pos: int, ok: bool) {
	if start_off < 0 || end_off < 0 || start_off >= end_off || end_off > len(blocks) {
		return nil, 0, false
	}
	ls := dict.read_leader_span(blocks, u32(start_off), u32(end_off))
	if !ls.ok {
		return nil, 0, false
	}
	return blocks[ls.off:ls.end], int(ls.end), true
}

// Decode one entry inside a front-coded block, updating `cur_buf[:new_len]`.
@(private)
decode_block_entry :: proc(
	blocks: []u8,
	pos_in: int,
	end_off: int,
	is_leader: bool,
	has_tok_count: bool,
	cur_buf: []u8,
	cur_len: int,
) -> (new_len: int, tok_count: u32, next_pos: int, ok: bool) {
	pos := pos_in
	if pos < 0 || pos >= end_off || end_off > len(blocks) {
		return 0, 0, 0, false
	}
	if is_leader {
		leader, after, lok := read_block_leader(blocks, pos, end_off)
		if !lok || len(leader) > len(cur_buf) {
			return 0, 0, 0, false
		}
		copy(cur_buf[:len(leader)], leader)
		new_len = len(leader)
		pos = after
	} else {
		hdr := blocks[pos]
		pos += 1
		lcp := 0
		suf := 0
		hi := hdr >> 4
		if hi < 15 {
			lcp = int(hi)
			suf = int(hdr & 0x0F)
		} else if hdr == 0xF0 {
			if pos + 2 > end_off do return 0, 0, 0, false
			lcp = int(blocks[pos])
			suf = int(blocks[pos + 1])
			pos += 2
		} else if hdr == 0xFF {
			if pos + 4 > end_off do return 0, 0, 0, false
			l16, s16: u16le
			mem.copy(&l16, &blocks[pos], 2)
			mem.copy(&s16, &blocks[pos + 2], 2)
			lcp = int(l16)
			suf = int(s16)
			pos += 4
		} else {
			return 0, 0, 0, false
		}
		if lcp > cur_len || pos + suf > end_off || lcp + suf > len(cur_buf) {
			return 0, 0, 0, false
		}
		if suf > 0 {
			copy(cur_buf[lcp:lcp + suf], blocks[pos:pos + suf])
		}
		new_len = lcp + suf
		pos += suf
	}

	if has_tok_count {
		if pos >= end_off do return 0, 0, 0, false
		tc_b := blocks[pos]
		pos += 1
		if tc_b < 255 {
			tok_count = u32(tc_b)
		} else {
			if pos + 2 > end_off do return 0, 0, 0, false
			tc16: u16le
			mem.copy(&tc16, &blocks[pos], 2)
			pos += 2
			if u16(tc16) < 0xFFFF {
				tok_count = u32(tc16)
			} else {
				if pos + 4 > end_off do return 0, 0, 0, false
				tc32: u32le
				mem.copy(&tc32, &blocks[pos], 4)
				pos += 4
				tok_count = u32(tc32)
			}
		}
	}
	return new_len, tok_count, pos, true
}

// Binary search over uncompressed block leaders (via verified core/dict.find_compact_block)
// followed by front-coded scan of one block (using verified core/dict.bytes_cmp).
@(private)
find_in_compact_blocks :: proc(
	blocks: []u8,
	dir: []Compact_Block_Entry,
	total_count: u32,
	has_tok_count: bool,
	query: []u8,
) -> (idx: u32, tok_start: u32, tok_count: u32, found: bool) {
	if total_count == 0 || len(dir) < 2 || u64(len(query)) > u64(dict.MAX_POOL_BYTES) {
		return 0, 0, 0, false
	}
	blk_res := dict.find_compact_block(blocks, dir, query)
	if !blk_res.found {
		return 0, 0, 0, false
	}
	blk := blk_res.idx
	if int(blk) + 1 >= len(dir) {
		return 0, 0, 0, false
	}
	bs := int(dir[blk].byte_off)
	be := int(dir[blk + 1].byte_off)
	start_idx := blk * COMPACT_BLOCK_SIZE
	if start_idx >= total_count {
		return 0, 0, 0, false
	}
	blk_len := min(COMPACT_BLOCK_SIZE, total_count - start_idx)
	tok_cur := dir[blk].aux_base
	tok_end := dir[blk + 1].aux_base
	if has_tok_count && tok_end < tok_cur {
		return 0, 0, 0, false
	}

	cur_buf: [MAX_COMPACT_STR_BYTES]u8
	cur_len := 0
	pos := bs
	for j in u32(0) ..< blk_len {
		nl, tc, np, ok := decode_block_entry(blocks, pos, be, j == 0, has_tok_count, cur_buf[:], cur_len)
		if !ok {
			return 0, 0, 0, false
		}
		if has_tok_count && tc > tok_end - tok_cur {
			return 0, 0, 0, false
		}
		cur_len = nl
		pos = np
		cmp := dict.bytes_cmp(cur_buf[:], 0, u32(cur_len), query)
		if cmp == 0 {
			return start_idx + j, tok_cur, tc, true
		}
		if cmp > 0 {
			return 0, 0, 0, false
		}
		tok_cur += tc
	}
	return 0, 0, 0, false
}

// Decode entry `idx` from front-coded blocks into `out_buf`.
@(private)
read_from_compact_blocks :: proc(
	blocks: []u8,
	dir: []Compact_Block_Entry,
	total_count: u32,
	has_tok_count: bool,
	idx: u32,
	out_buf: []u8,
) -> (n: int, tok_start: u32, tok_count: u32, ok: bool) {
	if idx >= total_count || len(dir) < 2 {
		return 0, 0, 0, false
	}
	blk := idx / COMPACT_BLOCK_SIZE
	if int(blk) + 1 >= len(dir) {
		return 0, 0, 0, false
	}
	sub := idx % COMPACT_BLOCK_SIZE
	bs := int(dir[blk].byte_off)
	be := int(dir[blk + 1].byte_off)
	tok_cur := dir[blk].aux_base
	tok_end := dir[blk + 1].aux_base
	if has_tok_count && tok_end < tok_cur {
		return 0, 0, 0, false
	}

	cur_buf: [MAX_COMPACT_STR_BYTES]u8
	cur_len := 0
	pos := bs
	for j in u32(0) ..= sub {
		nl, tc, np, dok := decode_block_entry(blocks, pos, be, j == 0, has_tok_count, cur_buf[:], cur_len)
		if !dok {
			return 0, 0, 0, false
		}
		if has_tok_count && tc > tok_end - tok_cur {
			return 0, 0, 0, false
		}
		cur_len = nl
		pos = np
		if j == sub {
			if cur_len > len(out_buf) || cur_len > MAX_COMPACT_STR_BYTES {
				return 0, 0, 0, false
			}
			copy(out_buf[:cur_len], cur_buf[:cur_len])
			return cur_len, tok_cur, tc, true
		}
		tok_cur += tc
	}
	return 0, 0, 0, false
}

// --- Unified flat (in-memory mock) + v3 compact View Accessors ---

// O(1) connection matrix lookup supporting both flat (mock) and v3 compact views,
// delegating directly to verified core/dict.edge_cost / core/dict.edge_cost_compact.
edge_cost :: proc(v: View, rid: u16, lid: u16) -> i16 {
	if u32(rid) >= v.pos_count || u32(lid) >= v.pos_count {
		return 0
	}
	if !v.compact_conns {
		return dict.edge_cost(v.connections, v.pos_count, rid, lid)
	}
	cc := v.conn_compact
	return dict.edge_cost_compact(
		cc.mask,
		cc.row_bases,
		cc.row_modes,
		cc.chunk_ranks,
		cc.exc_vals,
		u32(cc.words_per_row),
		u32(cc.chunks_per_row),
		rid,
		lid,
	)
}

// Structural usability check supporting in-memory flat mock Views and v3 compact Views.
view_is_valid :: proc(v: View) -> bool {
	if v.pos_count == 0 || v.pos_count > dict.MAX_POS_COUNT {
		return false
	}
	pos_sq := u64(v.pos_count) * u64(v.pos_count)
	if !v.compact_conns {
		if u64(len(v.connections)) != pos_sq {
			return false
		}
	} else {
		cc := v.conn_compact
		expected_wpr := (v.pos_count + 63) / 64
		expected_cpr := (expected_wpr + 3) / 4
		if u32(cc.words_per_row) != expected_wpr || u32(cc.chunks_per_row) != expected_cpr {
			return false
		}
		if u64(len(cc.mask)) != u64(v.pos_count) * u64(expected_wpr) ||
		   len(cc.row_bases) != int(v.pos_count) + 1 ||
		   len(cc.row_modes) != int(v.pos_count) ||
		   u64(len(cc.chunk_ranks)) != u64(v.pos_count) * u64(expected_cpr) {
			return false
		}
		if cc.row_bases[0] != 0 || u64(cc.row_bases[v.pos_count]) != u64(len(cc.exc_vals)) {
			return false
		}
	}
	if v.compact_seg {
		sc := v.seg_compact
		expected_rbytes := (v.pos_count + 7) / 8
		if sc.unique_rows == 0 || u32(sc.unique_rows) > v.pos_count || u32(sc.row_bytes) != expected_rbytes {
			return false
		}
		if len(sc.row_map) != int(v.pos_count) || u64(len(sc.unique_bits)) != u64(sc.unique_rows) * u64(expected_rbytes) {
			return false
		}
	}
	if u64(len(v.penalties)) != u64(v.pos_count) * 2 {
		return false
	}
	if !v.compact {
		if !is_power_of_two(u32(len(v.key_slots))) || u32(len(v.key_slots)) > dict.MAX_SLOTS {
			return false
		}
		if !is_power_of_two(u32(len(v.value_slots))) || u32(len(v.value_slots)) > dict.MAX_SLOTS {
			return false
		}
		if u32(len(v.key_bytes)) > dict.MAX_POOL_BYTES || u32(len(v.value_bytes)) > dict.MAX_POOL_BYTES {
			return false
		}
		if len(v.key_offsets) < 1 || len(v.value_offsets) < 1 || len(v.key_tokens) != len(v.key_offsets) {
			return false
		}
		if len(v.key_tokens) > int(dict.MAX_ENTRIES) + 1 || len(v.value_offsets) > int(dict.MAX_ENTRIES) + 1 {
			return false
		}
		if len(v.value_tok_offsets) != len(v.value_offsets) || len(v.value_tok_indices) != len(v.tokens) {
			return false
		}
		return true
	}

	if v.key_count_v2 > dict.MAX_ENTRIES || v.val_count_v2 > MAX_COMPACT_VALUES || v.tok_count_v2 > dict.MAX_ENTRIES {
		return false
	}
	if u64(len(v.key_blocks)) > u64(dict.MAX_POOL_BYTES) || u64(len(v.val_blocks)) > u64(dict.MAX_POOL_BYTES) {
		return false
	}
	n_kblk := (v.key_count_v2 + COMPACT_BLOCK_SIZE - 1) / COMPACT_BLOCK_SIZE
	n_vblk := (v.val_count_v2 + COMPACT_BLOCK_SIZE - 1) / COMPACT_BLOCK_SIZE
	if len(v.key_block_dir) != int(n_kblk) + 1 || len(v.val_block_dir) != int(n_vblk) + 1 {
		return false
	}
	if u64(len(v.tokens_compact)) != u64(v.tok_count_v2) * 6 {
		return false
	}
	if u64(len(v.val_tok_u24)) != u64(v.tok_count_v2) * 3 {
		return false
	}
	if len(v.token_pos_pairs) > int(MAX_POS_PAIRS) || (v.tok_count_v2 > 0 && len(v.token_pos_pairs) == 0) {
		return false
	}
	return true
}

key_count :: proc(v: View) -> u32 {
	if v.compact {
		return v.key_count_v2
	}
	if len(v.key_offsets) < 1 do return 0
	return u32(len(v.key_offsets) - 1)
}

value_count :: proc(v: View) -> u32 {
	if v.compact {
		return v.val_count_v2
	}
	if len(v.value_offsets) < 1 do return 0
	return u32(len(v.value_offsets) - 1)
}

token_count :: proc(v: View) -> u32 {
	if v.compact {
		return v.tok_count_v2
	}
	return u32(len(v.tokens))
}

token_at :: proc(v: View, tok_idx: u32) -> (dict.Token, bool) {
	if !v.compact {
		if int(tok_idx) >= len(v.tokens) {
			return {}, false
		}
		return dict.unpack_token(v.tokens[tok_idx]), true
	}
	if tok_idx >= v.tok_count_v2 {
		return {}, false
	}
	off := int(tok_idx) * 6
	if off + 6 > len(v.tokens_compact) {
		return {}, false
	}
	return unpack_compact_token(v.tokens_compact[off:off + 6], v.token_pos_pairs)
}

find_key_span :: proc(v: View, enc_key: []u8) -> (key_idx: u32, span: dict.Span, found: bool) {
	if !v.compact {
		lk := dict.find_key(v.key_slots, v.key_offsets, v.key_bytes, enc_key)
		if !lk.found {
			return 0, dict.Span{}, false
		}
		return lk.idx, dict.token_span(v.key_tokens, lk.idx), true
	}
	ki, ts, tc, ok := find_in_compact_blocks(v.key_blocks, v.key_block_dir, v.key_count_v2, true, enc_key)
	if !ok || ts > v.tok_count_v2 || tc > v.tok_count_v2 - ts {
		return 0, dict.Span{}, false
	}
	return ki, dict.Span{start = ts, count = tc}, true
}

token_span_of :: proc(v: View, key_idx: u32) -> dict.Span {
	if !v.compact {
		return dict.token_span(v.key_tokens, key_idx)
	}
	if key_idx >= v.key_count_v2 || len(v.key_block_dir) < 2 {
		return dict.Span{}
	}
	blk := key_idx / COMPACT_BLOCK_SIZE
	if int(blk) + 1 >= len(v.key_block_dir) {
		return dict.Span{}
	}
	sub := key_idx % COMPACT_BLOCK_SIZE
	bs := int(v.key_block_dir[blk].byte_off)
	be := int(v.key_block_dir[blk + 1].byte_off)
	tok_cur := v.key_block_dir[blk].aux_base
	tok_end := v.key_block_dir[blk + 1].aux_base
	if tok_end < tok_cur || tok_end > v.tok_count_v2 {
		return dict.Span{}
	}
	cur_buf: [MAX_COMPACT_STR_BYTES]u8
	cur_len := 0
	pos := bs
	for j in u32(0) ..= sub {
		nl, tc, np, dok := decode_block_entry(v.key_blocks, pos, be, j == 0, true, cur_buf[:], cur_len)
		if !dok || tc > tok_end - tok_cur {
			return dict.Span{}
		}
		cur_len = nl
		pos = np
		if j == sub {
			return dict.Span{start = tok_cur, count = tc}
		}
		tok_cur += tc
	}
	return dict.Span{}
}

// Read encoded key bytes for `key_idx`, checking decoded UTF-8 length <= MAX_COMPACT_STR_BYTES.
// For flat mock views, returns a borrowed slice into `v.key_bytes`; for v3 views, decodes into `buf`.
read_key_bytes :: proc(v: View, key_idx: u32, buf: []u8) -> ([]u8, bool) {
	if !v.compact {
		kb, ok := key_bytes_of(v, key_idx)
		if !ok do return nil, false
		dlen, dok := decoded_key_len(kb)
		if !dok || dlen > MAX_COMPACT_STR_BYTES do return nil, false
		return kb, true
	}
	n, _, _, ok := read_from_compact_blocks(v.key_blocks, v.key_block_dir, v.key_count_v2, true, key_idx, buf)
	if !ok {
		return nil, false
	}
	dlen, dok := decoded_key_len(buf[:n])
	if !dok || dlen > MAX_COMPACT_STR_BYTES {
		return nil, false
	}
	return buf[:n], true
}

// Read UTF-8 value string for `val_idx`, checking decoded UTF-8 length <= MAX_COMPACT_STR_BYTES.
// For flat mock views, returns a borrowed string into `v.value_bytes`; for v3 views, decodes into `buf`.
read_value :: proc(v: View, val_idx: u32, buf: []u8) -> (string, bool) {
	if !v.compact {
		s, ok := value_string(v, val_idx)
		if !ok || len(s) > MAX_COMPACT_STR_BYTES do return "", false
		return s, true
	}
	enc_buf: [MAX_COMPACT_STR_BYTES]u8
	en, _, _, ok := read_from_compact_blocks(v.val_blocks, v.val_block_dir, v.val_count_v2, false, val_idx, enc_buf[:])
	if !ok {
		return "", false
	}
	dn, dok := decode_value(enc_buf[:en], buf)
	if !dok || dn > MAX_COMPACT_STR_BYTES {
		return "", false
	}
	return string(buf[:dn]), true
}

// Look up a UTF-8 surface string in the value table (both flat mock and v3 compact).
find_value :: proc(v: View, utf8_val: []u8) -> (val_idx: u32, found: bool) {
	if !v.compact {
		lk := dict.find_value(v.value_slots, v.value_offsets, v.value_bytes, utf8_val)
		return lk.idx, lk.found
	}
	if len(utf8_val) > MAX_COMPACT_STR_BYTES {
		return 0, false
	}
	enc_buf: [MAX_COMPACT_STR_BYTES]u8
	en, eok := encode_value(string(utf8_val), enc_buf[:])
	if !eok {
		return 0, false
	}
	vi, _, _, ok := find_in_compact_blocks(v.val_blocks, v.val_block_dir, v.val_count_v2, false, enc_buf[:en])
	return vi, ok
}

// Zero-allocation iterator over token indices referencing `val_idx`.
Value_Tok_Iter :: struct {
	compact:  bool,
	done:     bool,
	// flat mock fields:
	indices:  []u32,
	pos:      u32,
	end:      u32,
	// v3 compact fields:
	u24_data: []u8,
	v2_pos:   u32,
	v2_limit: u32,
}

value_tok_iter :: proc(v: View, val_idx: u32) -> Value_Tok_Iter {
	if !v.compact {
		if int(val_idx) + 1 >= len(v.value_tok_offsets) {
			return Value_Tok_Iter{done = true}
		}
		s := v.value_tok_offsets[val_idx]
		e := v.value_tok_offsets[val_idx + 1]
		if e < s || int(e) > len(v.value_tok_indices) {
			return Value_Tok_Iter{done = true}
		}
		return Value_Tok_Iter{
			compact = false,
			done    = s >= e,
			indices = v.value_tok_indices,
			pos     = s,
			end     = e,
		}
	}

	if val_idx >= v.val_count_v2 || len(v.val_block_dir) < 2 {
		return Value_Tok_Iter{compact = true, done = true}
	}
	blk := val_idx / COMPACT_BLOCK_SIZE
	if int(blk) + 1 >= len(v.val_block_dir) {
		return Value_Tok_Iter{compact = true, done = true}
	}
	sub := val_idx % COMPACT_BLOCK_SIZE
	p := v.val_block_dir[blk].aux_base
	lim := v.val_block_dir[blk + 1].aux_base
	if lim < p || u64(lim) * 3 > u64(len(v.val_tok_u24)) {
		return Value_Tok_Iter{compact = true, done = true}
	}
	// Advance past `sub` preceding value lists in this block.
	skipped: u32 = 0
	for skipped < sub {
		if p >= lim {
			return Value_Tok_Iter{compact = true, done = true}
		}
		off := int(p) * 3
		_, is_last := unpack_u24_rev(v.val_tok_u24[off:off + 3])
		p += 1
		if is_last {
			skipped += 1
		}
	}
	return Value_Tok_Iter{
		compact  = true,
		done     = p >= lim,
		u24_data = v.val_tok_u24,
		v2_pos   = p,
		v2_limit = lim,
	}
}

value_tok_next :: proc(it: ^Value_Tok_Iter) -> (tok_idx: u32, ok: bool) {
	if it == nil || it.done {
		return 0, false
	}
	if !it.compact {
		if it.pos >= it.end {
			it.done = true
			return 0, false
		}
		ti := it.indices[it.pos]
		it.pos += 1
		if it.pos >= it.end {
			it.done = true
		}
		return ti, true
	}
	if it.v2_pos >= it.v2_limit {
		it.done = true
		return 0, false
	}
	off := int(it.v2_pos) * 3
	if off + 3 > len(it.u24_data) {
		it.done = true
		return 0, false
	}
	ti, is_last := unpack_u24_rev(it.u24_data[off:off + 3])
	it.v2_pos += 1
	if is_last || it.v2_pos >= it.v2_limit {
		it.done = true
	}
	return ti, true
}

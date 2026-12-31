package dictfile

import "core:bytes"
import "core:unicode/utf8"
import "konbu:core/dict"

// Zero-allocation decode of compact-encoded key bytes into UTF-8 `buf`.
// Enforces decoded length <= min(len(buf), MAX_COMPACT_STR_BYTES) and valid UTF-8.
decode_key_into :: proc(encoded: []u8, buf: []u8) -> (n: int, ok: bool) {
	limit := min(len(buf), MAX_COMPACT_STR_BYTES)
	pos := 0
	for i := 0; i < len(encoded); {
		b := encoded[i]
		if b >= 1 && b <= 86 {
			r := rune(0x3041 + u32(b) - 1)
			enc, w := utf8.encode_rune(r)
			if pos + w > limit do return 0, false
			copy(buf[pos:pos + w], enc[:w])
			pos += w
			i += 1
		} else if b == 87 {
			enc, w := utf8.encode_rune(0x30FC)
			if pos + w > limit do return 0, false
			copy(buf[pos:pos + w], enc[:w])
			pos += w
			i += 1
		} else if b == 255 {
			if i + 1 >= len(encoded) do return 0, false
			r, w := utf8.decode_rune(encoded[i + 1:])
			if w <= 0 || i + 1 + w > len(encoded) || (r == utf8.RUNE_ERROR && w == 1) do return 0, false
			if pos + w > limit do return 0, false
			copy(buf[pos:pos + w], encoded[i + 1:i + 1 + w])
			pos += w
			i += 1 + w
		} else {
			return 0, false
		}
	}
	return pos, true
}

// Zero-allocation iterator over dictionary keys whose encoded bytes start with `prefix`.
// When `prefix` is empty, iterates every key in the dictionary in stored order.
// For v3 compact views, seeks to the prefix range in O(log(blocks)) via `core/dict.find_compact_block`
// and stops as soon as the lexicographical prefix range ends.
Key_Prefix_Iter :: struct {
	v:          View,
	prefix_buf: [MAX_COMPACT_STR_BYTES]u8,
	prefix_len: int,
	done:       bool,

	// Compact v3 iteration cursor:
	blk:        u32,
	sub:        u32,
	blk_len:    u32,
	pos:        int,
	blk_end:    int,
	tok_cur:    u32,
	tok_end:    u32,
	cur_buf:    [MAX_COMPACT_STR_BYTES]u8,
	cur_len:    int,

	// Flat mock iteration cursor:
	flat_idx:   u32,
	flat_total: u32,
}

@(private = "file")
prefix_iter_load_block :: proc(it: ^Key_Prefix_Iter, blk: u32) -> bool {
	if len(it.v.key_block_dir) < 2 {
		return false
	}
	n_blk := u32(len(it.v.key_block_dir) - 1)
	if blk >= n_blk {
		return false
	}
	start_idx := blk * COMPACT_BLOCK_SIZE
	if start_idx >= it.v.key_count_v2 {
		return false
	}
	bs := int(it.v.key_block_dir[blk].byte_off)
	be := int(it.v.key_block_dir[blk + 1].byte_off)
	ts := it.v.key_block_dir[blk].aux_base
	te := it.v.key_block_dir[blk + 1].aux_base
	if bs < 0 || be < bs || be > len(it.v.key_blocks) || te < ts || te > it.v.tok_count_v2 {
		return false
	}
	it.blk = blk
	it.sub = 0
	it.blk_len = min(COMPACT_BLOCK_SIZE, it.v.key_count_v2 - start_idx)
	it.pos = bs
	it.blk_end = be
	it.tok_cur = ts
	it.tok_end = te
	it.cur_len = 0
	return true
}

key_prefix_iter :: proc(v: View, enc_prefix: []u8) -> Key_Prefix_Iter {
	it := Key_Prefix_Iter{v = v}
	if len(enc_prefix) > len(it.prefix_buf) {
		it.done = true
		return it
	}
	if len(enc_prefix) > 0 {
		copy(it.prefix_buf[:len(enc_prefix)], enc_prefix)
		it.prefix_len = len(enc_prefix)
	}
	if !v.compact {
		it.flat_total = key_count(v)
		it.done = it.flat_total == 0
		return it
	}
	if v.key_count_v2 == 0 || len(v.key_block_dir) < 2 {
		it.done = true
		return it
	}
	start_blk: u32 = 0
	if it.prefix_len > 0 {
		blk_res := dict.find_compact_block(v.key_blocks, v.key_block_dir, it.prefix_buf[:it.prefix_len])
		if blk_res.found {
			start_blk = blk_res.idx
		}
	}
	if !prefix_iter_load_block(&it, start_blk) {
		it.done = true
	}
	return it
}

// Advance the iterator to the next matching key.
// The returned `enc_key` slice borrows memory from `it.cur_buf` (or `v.key_bytes` for flat views)
// and remains valid only until the next `key_prefix_next` call.
key_prefix_next :: proc(it: ^Key_Prefix_Iter) -> (key_idx: u32, enc_key: []u8, span: dict.Span, ok: bool) {
	if it == nil || it.done {
		return 0, nil, dict.Span{}, false
	}
	prefix := it.prefix_buf[:it.prefix_len]

	if !it.v.compact {
		for it.flat_idx < it.flat_total {
			idx := it.flat_idx
			it.flat_idx += 1
			kb, kok := key_bytes_of(it.v, idx)
			if !kok {
				continue
			}
			if it.prefix_len == 0 || bytes.has_prefix(kb, prefix) {
				sp := dict.token_span(it.v.key_tokens, idx)
				return idx, kb, sp, true
			}
		}
		it.done = true
		return 0, nil, dict.Span{}, false
	}

	for {
		if it.sub >= it.blk_len {
			if !prefix_iter_load_block(it, it.blk + 1) {
				it.done = true
				return 0, nil, dict.Span{}, false
			}
		}
		nl, tc, np, dok := decode_block_entry(
			it.v.key_blocks, it.pos, it.blk_end, it.sub == 0, true, it.cur_buf[:], it.cur_len,
		)
		if !dok || tc > it.tok_end - it.tok_cur {
			it.done = true
			return 0, nil, dict.Span{}, false
		}
		cur_idx := it.blk * COMPACT_BLOCK_SIZE + it.sub
		tok_start := it.tok_cur
		it.cur_len = nl
		it.pos = np
		it.tok_cur += tc
		it.sub += 1

		cur := it.cur_buf[:it.cur_len]
		if it.prefix_len == 0 {
			return cur_idx, cur, dict.Span{start = tok_start, count = tc}, true
		}
		if len(cur) >= it.prefix_len && bytes.equal(cur[:it.prefix_len], prefix) {
			return cur_idx, cur, dict.Span{start = tok_start, count = tc}, true
		}
		// Since compact keys are strictly sorted, once `cur > prefix` without matching `prefix`,
		// no later key in the dictionary can start with `prefix`.
		cmp := dict.bytes_cmp(it.cur_buf[:], 0, u32(it.cur_len), prefix)
		if cmp > 0 {
			it.done = true
			return 0, nil, dict.Span{}, false
		}
	}
}

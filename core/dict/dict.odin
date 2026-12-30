package dict

import "raven:spec"

// Bounds established by `konbu-dict verify` and `dictfile.open` (design 4.2, 5.4).
MAX_POS_COUNT      :: u32(2672)
MAX_COST           :: u16(32767)
MAX_POOL_BYTES     :: u32(67108864) // 64 MiB
MAX_SLOTS          :: u32(4194304)  // 2^22 slots (key table 2^20, value table 2^21)
MAX_ENTRIES        :: u32(4194304)  // keys, values, and tokens
COMPACT_BLOCK_SIZE :: u32(32)
MAX_POS_PAIRS      :: u32(16384)
MAX_COMPACT_VALUES :: u32(1048576)  // 2^20
MAX_COMPACT_TOKENS :: u32(8388608)  // 2^23

FNV_OFFSET_BASIS :: u32(2166136261)
FNV_PRIME        :: u64(16777619)

// Decoded dictionary token (design 4.2).
// Bit layout in u64: lid[11:0], rid[23:12], cost[39:24], value_idx[63:40].
Token :: struct {
	lid:       u16,
	rid:       u16,
	cost:      u16,
	value_idx: u32,
}

// Contiguous token range [start, start + count) for one key.
Span :: struct {
	start: u32,
	count: u32,
}

// Result of a table or block lookup.
Lookup_Result :: struct {
	idx:   u32,
	found: bool,
}

// Directory entry for one front-coded block of up to COMPACT_BLOCK_SIZE entries.
// For keys, `aux_base` is the starting token index of entry `block * 32`.
// For values, `aux_base` is the starting reverse-index entry in `val_tok_u24` of value `block * 32`.
Block_Entry :: struct {
	byte_off: u32,
	aux_base: u32,
}

// Decoded (lid, rid, cost_hi) triple from `token_pos_pairs`.
Pos_Pair :: struct {
	lid:     u16,
	rid:     u16,
	cost_hi: u16,
}

// 48-bit compact token split into its 32-bit and 16-bit little-endian words.
Compact_Token :: struct {
	w0: u32,
	w1: u16,
}

// Result of unpacking a 48-bit compact token with `token_pos_pairs`.
Compact_Token_Result :: struct {
	tok: Token,
	ok:  bool,
}

// Decoded 24-bit reverse-index entry (bit 23 marks the last token of a value).
Rev_Entry :: struct {
	tok_idx: u32,
	is_last: bool,
}

// Byte range [off, end) of an uncompressed front-coded block leader.
Leader_Span :: struct {
	off: u32,
	end: u32,
	ok:  bool,
}

// 32-bit FNV-1a hash over raw bytes.
// Uses u64 multiplication (<= 0xFFFFFFFF * 16777619 < 2^56) so checked arithmetic never overflows.
@(raven_checked)
key_hash :: proc(key: []u8) -> u32 {
	n := u32(len(key))
	acc := FNV_OFFSET_BASIS
	i: u32 = 0
	for i < n {
		spec.decreases(n - i)
		x := acc ~ u32(key[i])
		prod := u64(x) * FNV_PRIME
		acc = u32(prod & 0xFFFFFFFF)
		i += 1
	}
	return acc
}

// True iff pool[off:end] has the same length and bytes as `query`.
@(raven_checked)
key_equal :: proc(pool: []u8, off: u32, end: u32, query: []u8) -> bool {
	qlen := u32(len(query))
	if end < off {
		return false
	}
	if end - off != qlen {
		return false
	}
	i: u32 = 0
	for i < qlen {
		spec.decreases(qlen - i)
		if pool[off + i] != query[i] {
			return false
		}
		i += 1
	}
	return true
}

// Look up an encoded key in the open-addressing key slot table (linear probing).
// `slots` must have power-of-two length; non-zero slot values store `key_index + 1`.
@(raven_checked)
find_key :: proc(slots: []u32, offsets: []u32, pool: []u8, query: []u8) -> Lookup_Result {
	cap := u32(len(slots))
	if cap == 0 {
		return Lookup_Result{idx = 0, found = false}
	}
	mask := cap - 1
	hash := key_hash(query)
	pos := hash & mask
	probes: u32 = 0
	for probes < cap {
		spec.decreases(cap - probes)
		slot := slots[pos]
		if slot == 0 {
			return Lookup_Result{idx = 0, found = false}
		}
		idx := slot - 1
		if key_equal(pool, offsets[idx], offsets[idx + 1], query) {
			return Lookup_Result{idx = idx, found = true}
		}
		pos = (pos + 1) & mask
		probes += 1
	}
	return Lookup_Result{idx = 0, found = false}
}

// Look up a UTF-8 surface value in the open-addressing value slot table (linear probing).
// `slots` must have power-of-two length; non-zero slot values store `value_index + 1`.
@(raven_checked)
find_value :: proc(slots: []u32, offsets: []u32, pool: []u8, query: []u8) -> Lookup_Result {
	cap := u32(len(slots))
	if cap == 0 {
		return Lookup_Result{idx = 0, found = false}
	}
	mask := cap - 1
	hash := key_hash(query)
	pos := hash & mask
	probes: u32 = 0
	for probes < cap {
		spec.decreases(cap - probes)
		slot := slots[pos]
		if slot == 0 {
			return Lookup_Result{idx = 0, found = false}
		}
		idx := slot - 1
		if key_equal(pool, offsets[idx], offsets[idx + 1], query) {
			return Lookup_Result{idx = idx, found = true}
		}
		pos = (pos + 1) & mask
		probes += 1
	}
	return Lookup_Result{idx = 0, found = false}
}

// Token slice range for `key_idx` from the sentinel-terminated `key_tokens` offset table.
@(raven_checked)
token_span :: proc(key_tokens: []u32, key_idx: u32) -> Span {
	n := u32(len(key_tokens))
	if n < 2 {
		return Span{start = 0, count = 0}
	}
	if key_idx >= n - 1 {
		return Span{start = 0, count = 0}
	}
	start := key_tokens[key_idx]
	end := key_tokens[key_idx + 1]
	if end < start {
		return Span{start = 0, count = 0}
	}
	return Span{start = start, count = end - start}
}

// Pack a Token into its 64-bit on-disk representation.
@(raven_checked)
pack_token :: proc(t: Token) -> u64 {
	a := u64(t.lid) & 0xFFF
	b := (u64(t.rid) & 0xFFF) << 12
	c := (u64(t.cost) & 0xFFFF) << 24
	d := (u64(t.value_idx) & 0xFFFFFF) << 40
	return a | b | c | d
}

// Unpack a 64-bit on-disk token into its fields.
@(raven_checked)
unpack_token :: proc(raw: u64) -> Token {
	return Token{
		lid       = u16(raw & 0xFFF),
		rid       = u16((raw >> 12) & 0xFFF),
		cost      = u16((raw >> 24) & 0xFFFF),
		value_idx = u32((raw >> 40) & 0xFFFFFF),
	}
}

// Dense connection matrix cost for transition (rid -> lid) with `pos_count` POS IDs.
@(raven_checked)
edge_cost :: proc(conns: []i16, pos_count: u32, rid: u16, lid: u16) -> i16 {
	idx := u32(rid) * pos_count + u32(lid)
	return conns[idx]
}

// Pack (lid, rid, cost_hi) into one 32-bit entry of `token_pos_pairs`.
@(raven_checked)
pack_pos_pair :: proc(lid: u16, rid: u16, cost_hi: u16) -> u32 {
	a := u32(lid) & 0xFFF
	b := (u32(rid) & 0xFFF) << 12
	c := (u32(cost_hi) & 0xFF) << 24
	return a | b | c
}

// Unpack one 32-bit `token_pos_pairs` entry into (lid, rid, cost_hi).
@(raven_checked)
unpack_pos_pair :: proc(raw: u32) -> Pos_Pair {
	return Pos_Pair{
		lid     = u16(raw & 0xFFF),
		rid     = u16((raw >> 12) & 0xFFF),
		cost_hi = u16((raw >> 24) & 0xFF),
	}
}

// Pack a 48-bit (6-byte) compact token into (w0, w1):
//   w0: value_idx[19:0] | (pair_id[11:0] << 20)
//   w1: pair_id[13:12]  | (cost_lo[13:0] << 2)
@(raven_checked)
pack_compact_token :: proc(value_idx: u32, pair_id: u32, cost_lo: u16) -> Compact_Token {
	w0 := (value_idx & 0xFFFFF) | ((pair_id & 0xFFF) << 20)
	w1 := u16((pair_id >> 12) & 0x3) | ((cost_lo & 0x3FFF) << 2)
	return Compact_Token{w0 = w0, w1 = w1}
}

// Unpack a 48-bit compact token (w0, w1) using `pairs`.
@(raven_checked)
unpack_compact_token :: proc(w0: u32, w1: u16, pairs: []u32) -> Compact_Token_Result {
	val_idx := w0 & 0xFFFFF
	pair_id := ((w0 >> 20) & 0xFFF) | ((u32(w1) & 0x3) << 12)
	cost_lo := (w1 >> 2) & 0x3FFF
	plen := u32(len(pairs))
	if pair_id >= plen {
		return Compact_Token_Result{tok = Token{}, ok = false}
	}
	pp := unpack_pos_pair(pairs[pair_id])
	cost := (pp.cost_hi << 14) | cost_lo
	return Compact_Token_Result{
		tok = Token{
			lid       = pp.lid,
			rid       = pp.rid,
			cost      = cost,
			value_idx = val_idx,
		},
		ok = true,
	}
}

// Pack a 24-bit reverse-index entry (tok_idx[22:0] | is_last[23]).
@(raven_checked)
pack_u24_rev :: proc(tok_idx: u32, is_last: bool) -> u32 {
	v := tok_idx & 0x7FFFFF
	if is_last {
		v = v | 0x800000
	}
	return v
}

// Unpack a 24-bit reverse-index entry into (tok_idx, is_last).
@(raven_checked)
unpack_u24_rev :: proc(raw: u32) -> Rev_Entry {
	return Rev_Entry{
		tok_idx = raw & 0x7FFFFF,
		is_last = (raw & 0x800000) != 0,
	}
}

// Lexicographic comparison of `pool[off:end]` against `query`.
// Returns -1 if pool[off:end] < query (or end < off), 0 if equal, 1 if >.
@(raven_checked)
bytes_cmp :: proc(pool: []u8, off: u32, end: u32, query: []u8) -> i32 {
	if end < off {
		return -1
	}
	plen := end - off
	qlen := u32(len(query))
	n := plen
	if qlen < n {
		n = qlen
	}
	i: u32 = 0
	for i < n {
		spec.decreases(n - i)
		a := pool[off + i]
		b := query[i]
		if a < b {
			return -1
		}
		if a > b {
			return 1
		}
		i += 1
	}
	if plen < qlen {
		return -1
	}
	if plen > qlen {
		return 1
	}
	return 0
}

// Decode the length-prefixed uncompressed leader byte range at `blocks[start_off:end_off]`.
@(raven_checked)
read_leader_span :: proc(blocks: []u8, start_off: u32, end_off: u32) -> Leader_Span {
	blen := u32(len(blocks))
	if start_off >= end_off || end_off > blen {
		return Leader_Span{off = 0, end = 0, ok = false}
	}
	b0 := blocks[start_off]
	pos := start_off + 1
	slen: u32 = 0
	if b0 < 255 {
		slen = u32(b0)
	} else {
		if end_off - pos < 2 {
			return Leader_Span{off = 0, end = 0, ok = false}
		}
		lo := u32(blocks[pos])
		hi := u32(blocks[pos + 1])
		slen = lo | (hi << 8)
		pos += 2
	}
	if slen > end_off - pos {
		return Leader_Span{off = 0, end = 0, ok = false}
	}
	return Leader_Span{off = pos, end = pos + slen, ok = true}
}

// Binary search over uncompressed block leaders in `dir` (`len(dir) = n_blocks + 1`).
// Returns the unique block index `blk` with `leader(blk) <= query < leader(blk + 1)`.
@(raven_checked)
find_compact_block :: proc(blocks: []u8, dir: []Block_Entry, query: []u8) -> Lookup_Result {
	dlen := u32(len(dir))
	if dlen < 2 {
		return Lookup_Result{idx = 0, found = false}
	}
	n_blocks := dlen - 1
	lo: u32 = 0
	hi: u32 = n_blocks
	for lo < hi {
		spec.decreases(hi - lo)
		mid := lo + (hi - lo) / 2
		bs := dir[mid].byte_off
		be := dir[mid + 1].byte_off
		ldr := read_leader_span(blocks, bs, be)
		if !ldr.ok {
			return Lookup_Result{idx = 0, found = false}
		}
		if bytes_cmp(blocks, ldr.off, ldr.end, query) <= 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo == 0 {
		return Lookup_Result{idx = 0, found = false}
	}
	return Lookup_Result{idx = lo - 1, found = true}
}

// Binary search over `dir[0..n_blocks].aux_base` for the block containing `tok_idx`.
@(raven_checked)
find_token_block :: proc(dir: []Block_Entry, tok_idx: u32) -> Lookup_Result {
	dlen := u32(len(dir))
	if dlen < 2 {
		return Lookup_Result{idx = 0, found = false}
	}
	n_blocks := dlen - 1
	if tok_idx < dir[0].aux_base || tok_idx >= dir[n_blocks].aux_base {
		return Lookup_Result{idx = 0, found = false}
	}
	lo: u32 = 0
	hi: u32 = n_blocks
	for lo < hi {
		spec.decreases(hi - lo)
		mid := lo + (hi - lo) / 2
		if dir[mid + 1].aux_base <= tok_idx {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return Lookup_Result{idx = lo, found = true}
}

// Exact 64-bit population count (SWAR, overflow-free in checked arithmetic).
@(raven_checked)
popcount64 :: proc(x: u64) -> u32 {
	v := (x & 0x5555555555555555) + ((x >> 1) & 0x5555555555555555)
	v = (v & 0x3333333333333333) + ((v >> 2) & 0x3333333333333333)
	v = (v + (v >> 4)) & 0x0F0F0F0F0F0F0F0F
	v = v + (v >> 8)
	v = v + (v >> 16)
	v = v + (v >> 32)
	return u32(v & 0x7F)
}

// Compact v3 connection matrix lookup for transition (rid -> lid).
// Row-mode + 64-bit exception bitmask + per-256-col chunk rank + exception table.
@(raven_checked)
edge_cost_compact :: proc(
	mask: []u64,
	row_bases: []u32,
	row_modes: []i16,
	chunk_ranks: []u16,
	exc_vals: []i16,
	wpr: u32,
	cpr: u32,
	rid: u16,
	lid: u16,
) -> i16 {
	word_idx := u32(lid) >> 6
	bit_idx := u32(lid) & 63
	row_w := u32(rid) * wpr
	w := mask[row_w + word_idx]
	if ((w >> bit_idx) & 1) == 0 {
		return row_modes[rid]
	}
	chunk := word_idx >> 2
	rank := u32(chunk_ranks[u32(rid) * cpr + chunk])
	w_start := chunk << 2
	wi := w_start
	for wi < word_idx {
		spec.decreases(word_idx - wi)
		rank += popcount64(mask[row_w + wi])
		wi += 1
	}
	below_mask := (u64(1) << bit_idx) - 1
	rank += popcount64(w & below_mask)
	idx := row_bases[rid] + rank
	return exc_vals[idx]
}

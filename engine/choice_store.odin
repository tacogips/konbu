package engine

import "base:runtime"
import "core:crypto"
import "core:encoding/endian"
import "core:unicode/utf8"
import "konbu:core/choice"

// Own-choice privacy-preserving fingerprint store (design-docs/own-choices.md §3, §4, §5, §6).
//
// In-memory layout uses parallel arrays (`[2048]u64` + `[2048]u32` = 24,576 B + 8 B header = 24,584 B)
// so 1 record + 32-entry queue (1,536 B) + 64 sessions of 3*8*48 B notes (73,728 B) stays at
// 99,848 B (<= 99,864 B), and with a waiting exchange record (+24,584 B) stays at 124,432 B (< 128 KiB).

CHOICE_FILE_MAGIC      :: [4]u8{'K', 'O', 'C', '1'}
CHOICE_FILE_VERSION    :: u16(1)
CHOICE_HEADER_BYTES    :: 24
CHOICE_ENTRY_BYTES     :: 12
CHOICE_MAX_FILE_BYTES  :: CHOICE_HEADER_BYTES + int(choice.MAX_ENTRIES) * CHOICE_ENTRY_BYTES // 24,600 B
CHOICE_KEY_BYTES       :: 16

CHOICE_MAX_RIVALS      :: 4
CHOICE_SESSION_NOTES   :: 8
CHOICE_QUEUE_CAP       :: 32

// Fixed-size 48-byte note/update record (zero text stored; fingerprints only).
Choice_Note :: struct {
	chosen:      u64,
	rivals:      [CHOICE_MAX_RIVALS]u64,
	start:       u16,
	end:         u16,
	rival_count: u8,
	_pad:        [3]u8,
}

#assert(size_of(Choice_Note) == 48)

// Fixed-size 8-note buffer (384 bytes; 3 per Session = 1,152 bytes).
Choice_Note_Buf :: struct {
	items: [CHOICE_SESSION_NOTES]Choice_Note,
	count: u8,
}

// Per-session own-choice note & commit-batch state (no text stored).
Session_Choice_State :: struct {
	notes:              Choice_Note_Buf,
	pending_batch:      Choice_Note_Buf,
	held_batch:         Choice_Note_Buf,
	last_commit_queued: bool, // true if last session_commit_done(.Confirmed) moved a non-empty batch to held or queue
}

// Sorted parallel-array fingerprint table (24,584 bytes <= 24,600 bytes).
Choice_Record :: struct {
	fps:   [choice.MAX_ENTRIES]u64,
	metas: [choice.MAX_ENTRIES]u32,
	count: u32,
	clock: u32,
}

#assert(size_of(Choice_Record) <= CHOICE_MAX_FILE_BYTES)

// Pending state replacement prepared outside open compositions (design-docs/own-choices.md §6).
Choice_Exchange :: struct {
	off:         bool,
	key:         [CHOICE_KEY_BYTES]u8,
	key_on_disk: bool,
	record:      Choice_Record,
}

// Main-thread-only own-choice store shared across sessions in a Session_Table
// (or bound to one headless Session). Never touched by worker threads.
Choice_Store :: struct {
	allocator:       runtime.Allocator,
	record:          Choice_Record,
	key:             [CHOICE_KEY_BYTES]u8,
	has_key:         bool,
	key_on_disk:     bool,
	enabled:         bool,
	dirty:           bool,
	queue:           [CHOICE_QUEUE_CAP]Choice_Note,
	queue_head:      u8,
	queue_len:       u8,

	// Optional waiting exchange (allocated only while waiting for `all_empty`).
	waiting:         ^Choice_Exchange,

	// Callbacks set by the host (Session_Table or headless Session).
	all_empty_ctx:   rawptr,
	all_empty_fn:    proc(ctx: rawptr) -> bool,
	on_exchange_ctx: rawptr,
	on_exchange_fn:  proc(ctx: rawptr, enabled: bool),
}

// ---------------------------------------------------------------------------
// SipHash-2-4 (Aumasson & Bernstein 2012)
// ---------------------------------------------------------------------------

@(private = "file")
rotl64 :: proc "contextless" (x: u64, b: uint) -> u64 {
	return (x << b) | (x >> (64 - b))
}

@(private = "file")
sipround :: proc "contextless" (v0, v1, v2, v3: ^u64) {
	v0^ += v1^
	v1^ = rotl64(v1^, 13)
	v1^ ~= v0^
	v0^ = rotl64(v0^, 32)
	v2^ += v3^
	v3^ = rotl64(v3^, 16)
	v3^ ~= v2^
	v0^ += v3^
	v3^ = rotl64(v3^, 21)
	v3^ ~= v0^
	v2^ += v1^
	v1^ = rotl64(v1^, 17)
	v1^ ~= v2^
	v2^ = rotl64(v2^, 32)
}

// Compute SipHash-2-4 with 16-byte little-endian key over `data`.
siphash_2_4 :: proc "contextless" (key: [CHOICE_KEY_BYTES]u8, data: []u8) -> u64 {
	k := key
	k0 := endian.unchecked_get_u64le(k[0:8])
	k1 := endian.unchecked_get_u64le(k[8:16])

	v0 := u64(0x736f6d6570736575) ~ k0
	v1 := u64(0x646f72616e646f6d) ~ k1
	v2 := u64(0x6c7967656e657261) ~ k0
	v3 := u64(0x7465646279746573) ~ k1

	n := len(data)
	blocks := n / 8
	for i in 0 ..< blocks {
		off := i * 8
		m := endian.unchecked_get_u64le(data[off : off + 8])
		v3 ~= m
		sipround(&v0, &v1, &v2, &v3)
		sipround(&v0, &v1, &v2, &v3)
		v0 ~= m
	}

	b := u64(n & 0xff) << 56
	rem := n & 7
	tail_off := blocks * 8
	switch rem {
	case 7:
		b |= u64(data[tail_off + 6]) << 48
		fallthrough
	case 6:
		b |= u64(data[tail_off + 5]) << 40
		fallthrough
	case 5:
		b |= u64(data[tail_off + 4]) << 32
		fallthrough
	case 4:
		b |= u64(data[tail_off + 3]) << 24
		fallthrough
	case 3:
		b |= u64(data[tail_off + 2]) << 16
		fallthrough
	case 2:
		b |= u64(data[tail_off + 1]) << 8
		fallthrough
	case 1:
		b |= u64(data[tail_off + 0])
	}

	v3 ~= b
	sipround(&v0, &v1, &v2, &v3)
	sipround(&v0, &v1, &v2, &v3)
	v0 ~= b

	v2 ~= 0xff
	sipround(&v0, &v1, &v2, &v3)
	sipround(&v0, &v1, &v2, &v3)
	sipround(&v0, &v1, &v2, &v3)
	sipround(&v0, &v1, &v2, &v3)

	return v0 ~ v1 ~ v2 ~ v3
}

// ---------------------------------------------------------------------------
// Key reduction & fingerprinting (design-docs/own-choices.md §3)
// ---------------------------------------------------------------------------

@(private = "package")
choice_is_hira :: proc "contextless" (c: rune) -> bool {
	return (c >= 0x3041 && c <= 0x3096) || c == 'ー'
}

@(private = "package")
choice_is_kana :: proc "contextless" (c: rune) -> bool {
	// design-docs/own-choices.md §1: U+3041–U+3096 and U+30A1–U+30FE (so ー is kana, 々 is not).
	return (c >= 0x3041 && c <= 0x3096) || (c >= 0x30A1 && c <= 0x30FE)
}

@(private = "package")
choice_has_ascii_or_fullwidth :: proc "contextless" (s: string) -> bool {
	pos := 0
	for pos < len(s) {
		r, w := utf8.decode_rune_in_string(s[pos:])
		if w <= 0 {
			return true
		}
		if r < 128 || (r >= 0xFF01 && r <= 0xFF5E) {
			return true
		}
		pos += w
	}
	return false
}

@(private = "file")
CHOICE_PARTICLES := [11]string{"から", "まで", "を", "は", "が", "に", "で", "と", "も", "の", "へ"}

@(private = "file")
is_single_particle_lead :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 'を', 'は', 'が', 'に', 'で', 'と', 'も', 'の', 'へ':
		return true
	}
	return false
}

@(private = "file")
is_particle_chain :: proc "contextless" (tail: string) -> bool {
	if len(tail) == 0 {
		return false
	}
	rem := tail
	for len(rem) > 0 {
		matched := false
		for p in CHOICE_PARTICLES {
			if len(rem) >= len(p) && rem[:len(p)] == p {
				rem = rem[len(p):]
				matched = true
				break
			}
		}
		if !matched {
			return false
		}
	}
	return true
}

@(private = "file")
rune_len_str :: proc "contextless" (s: string) -> int {
	n := 0
	pos := 0
	for pos < len(s) {
		_, w := utf8.decode_rune_in_string(s[pos:])
		if w <= 0 {
			break
		}
		n += 1
		pos += w
	}
	return n
}

// Pure key reduction of (reading, surface) (design-docs/own-choices.md §3).
// Returned strings are slices into `reading` and `surface` (zero allocation, valid UTF-8).
choice_reduce :: proc "contextless" (reading: string, surface: string) -> (r_out: string, s_out: string) {
	if len(reading) == 0 || len(surface) == 0 {
		return reading, surface
	}
	// Check if surface is all hiragana (U+3041..U+3096 or ー).
	all_hira := true
	pos := 0
	for pos < len(surface) {
		c, w := utf8.decode_rune_in_string(surface[pos:])
		if w <= 0 || !choice_is_hira(c) {
			all_hira = false
			break
		}
		pos += w
	}

	r := reading
	s := surface
	if all_hira {
		if r != s {
			return r, s
		}
		// Rule 1: strip trailing particles repeatedly while >= 2 kana remain.
		s_runes := rune_len_str(s)
		for {
			stripped := false
			for p in CHOICE_PARTICLES {
				p_runes := rune_len_str(p)
				if len(s) >= len(p) && s[len(s) - len(p):] == p && s_runes - p_runes >= 2 {
					s = s[:len(s) - len(p)]
					r = r[:len(r) - len(p)]
					s_runes -= p_runes
					stripped = true
					break
				}
			}
			if !stripped {
				break
			}
		}
		return r, s
	}

	// Rule 2: find longest common hiragana tail leaving >= 1 rune in both r and s.
	r_pos := len(r)
	s_pos := len(s)
	r_total := rune_len_str(r)
	s_total := rune_len_str(s)
	cut_runes := 0
	for r_total - cut_runes > 1 && s_total - cut_runes > 1 && r_pos > 0 && s_pos > 0 {
		rc, rw := utf8.decode_last_rune_in_string(r[:r_pos])
		sc, sw := utf8.decode_last_rune_in_string(s[:s_pos])
		if rw <= 0 || sw <= 0 || rc != sc || !choice_is_hira(sc) {
			break
		}
		r_pos -= rw
		s_pos -= sw
		cut_runes += 1
	}
	if cut_runes > 0 {
		tail := s[s_pos:]
		first_tail, _ := utf8.decode_rune_in_string(tail)
		if !(is_single_particle_lead(first_tail) && !is_particle_chain(tail)) {
			r = r[:r_pos]
			s = s[:s_pos]
		}
	}

	// Rule 2 prefix: cut shared leading お or ご if more than 1 rune remains in both.
	if rune_len_str(r) > 1 && rune_len_str(s) > 1 {
		rf, rfw := utf8.decode_rune_in_string(r)
		sf, sfw := utf8.decode_rune_in_string(s)
		if rfw > 0 && sfw > 0 && rf == sf && (rf == 'お' || rf == 'ご') {
			r = r[rfw:]
			s = s[sfw:]
		}
	}

	return r, s
}

// Compute 64-bit keyed fingerprint of reduced (reading, surface):
// SipHash-2-4(seed, u16_le(len(r)) || r || s).
choice_fingerprint :: proc "contextless" (key: [CHOICE_KEY_BYTES]u8, reading: string, surface: string) -> u64 {
	r, s := choice_reduce(reading, surface)
	// Stack buffer handles any realistic segment (up to 64 runes * 4 bytes each).
	buf: [1024]u8
	rlen := len(r)
	slen := len(s)
	if rlen > 0xFFFF {
		rlen = 0xFFFF
	}
	if 2 + rlen + slen <= len(buf) {
		endian.unchecked_put_u16le(buf[0:2], u16(rlen))
		copy(buf[2 : 2 + rlen], r[:rlen])
		copy(buf[2 + rlen : 2 + rlen + slen], s[:slen])
		return siphash_2_4(key, buf[:2 + rlen + slen])
	}
	// Truncate cleanly only for pathological inputs > 1 KiB (never reachable in 64-rune compositions).
	max_r := min(rlen, 510)
	max_s := min(slen, len(buf) - 2 - max_r)
	endian.unchecked_put_u16le(buf[0:2], u16(max_r))
	copy(buf[2 : 2 + max_r], r[:max_r])
	copy(buf[2 + max_r : 2 + max_r + max_s], s[:max_s])
	return siphash_2_4(key, buf[:2 + max_r + max_s])
}

// ---------------------------------------------------------------------------
// Record operations (binary search, lookup, update, eviction, serialization)
// ---------------------------------------------------------------------------

// Binary search for `fp` in `rec`. Returns (idx, found); when not found, `idx` is the insertion index.
choice_record_find :: proc "contextless" (rec: ^Choice_Record, fp: u64) -> (idx: int, found: bool) {
	if rec == nil || rec.count == 0 {
		return 0, false
	}
	lo := 0
	hi := int(rec.count)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		v := rec.fps[mid]
		if v == fp {
			return mid, true
		}
		if v < fp {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo, false
}

// Lookup weight of `fp` in `rec` (0 if absent, 1..16 if present).
choice_record_weight :: proc(rec: ^Choice_Record, fp: u64) -> u32 {
	if rec == nil || rec.count == 0 {
		return 0
	}
	idx, found := choice_record_find(rec, fp)
	if !found {
		return 0
	}
	return choice.unpack_weight(rec.metas[idx])
}

@(private = "file")
choice_record_remove_at :: proc "contextless" (rec: ^Choice_Record, idx: int) {
	n := int(rec.count)
	if idx < 0 || idx >= n {
		return
	}
	for i := idx; i + 1 < n; i += 1 {
		rec.fps[i] = rec.fps[i + 1]
		rec.metas[i] = rec.metas[i + 1]
	}
	rec.count -= 1
	rec.fps[rec.count] = 0
	rec.metas[rec.count] = 0
}

@(private = "file")
choice_record_insert_sorted :: proc(rec: ^Choice_Record, fp: u64, meta: u32) {
	idx, found := choice_record_find(rec, fp)
	if found {
		rec.metas[idx] = meta
		return
	}
	if rec.count >= choice.MAX_ENTRIES {
		ev := int(choice.evict_pick(rec.fps[:rec.count], rec.metas[:rec.count], rec.count, rec.clock))
		choice_record_remove_at(rec, ev)
		idx, _ = choice_record_find(rec, fp)
	}
	n := int(rec.count)
	for i := n; i > idx; i -= 1 {
		rec.fps[i] = rec.fps[i - 1]
		rec.metas[i] = rec.metas[i - 1]
	}
	rec.fps[idx] = fp
	rec.metas[idx] = meta
	rec.count = choice.next_count(rec.count, false)
}

// Apply one hand-pick update to `rec` (design-docs/own-choices.md §4):
// - advance clock (capped at MAX_CLOCK)
// - chosen: w = min(16, w + 4), stamp = clock >> 4
// - each distinct rival != chosen: w = w / 2; removed if 0
choice_record_apply :: proc(rec: ^Choice_Record, upd: Choice_Note) {
	if rec == nil {
		return
	}
	rec.clock = choice.advance_clock(rec.clock)
	st := choice.clock_stamp(rec.clock)

	// Decay rivals first (so eviction if needed happens only if still full when inserting chosen).
	rc := min(int(upd.rival_count), CHOICE_MAX_RIVALS)
	for i in 0 ..< rc {
		rfp := upd.rivals[i]
		if rfp == upd.chosen {
			continue
		}
		// Skip duplicate rival fingerprints in the same note.
		dup := false
		for prev in 0 ..< i {
			if upd.rivals[prev] == rfp {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		ridx, rfound := choice_record_find(rec, rfp)
		if !rfound {
			continue
		}
		old_m := rec.metas[ridx]
		nw := choice.decay_weight(choice.unpack_weight(old_m))
		if nw == 0 {
			choice_record_remove_at(rec, ridx)
		} else {
			rec.metas[ridx] = choice.pack_meta(nw, choice.unpack_stamp(old_m))
		}
	}

	// Boost chosen word.
	cidx, cfound := choice_record_find(rec, upd.chosen)
	if cfound {
		nw := choice.boost_weight(choice.unpack_weight(rec.metas[cidx]))
		rec.metas[cidx] = choice.pack_meta(nw, st)
	} else {
		nw := choice.boost_weight(0)
		choice_record_insert_sorted(rec, upd.chosen, choice.pack_meta(nw, st))
	}
}

// Serialize `rec` into `buf` (must be at least CHOICE_MAX_FILE_BYTES). Returns written byte length.
choice_record_encode :: proc "contextless" (rec: ^Choice_Record, key: [CHOICE_KEY_BYTES]u8, buf: []u8) -> (int, bool) {
	if rec == nil || rec.count > choice.MAX_ENTRIES || rec.clock > choice.MAX_CLOCK {
		return 0, false
	}
	n := int(rec.count)
	total := CHOICE_HEADER_BYTES + n * CHOICE_ENTRY_BYTES
	if len(buf) < total {
		return 0, false
	}

	// Header bytes 0..15.
	buf[0] = CHOICE_FILE_MAGIC[0]
	buf[1] = CHOICE_FILE_MAGIC[1]
	buf[2] = CHOICE_FILE_MAGIC[2]
	buf[3] = CHOICE_FILE_MAGIC[3]
	endian.unchecked_put_u16le(buf[4:6], CHOICE_FILE_VERSION)
	endian.unchecked_put_u16le(buf[6:8], u16(n))
	endian.unchecked_put_u32le(buf[8:12], rec.clock)
	endian.unchecked_put_u32le(buf[12:16], 0)

	// Entries starting at offset 24.
	off := CHOICE_HEADER_BYTES
	for i in 0 ..< n {
		endian.unchecked_put_u64le(buf[off : off + 8], rec.fps[i])
		endian.unchecked_put_u32le(buf[off + 8 : off + 12], rec.metas[i])
		off += CHOICE_ENTRY_BYTES
	}

	// Tag over bytes 0..15 and all entries (bytes 24..total).
	// Compute in-place using a contiguous stack buffer (<= 24,592 B) so SipHash runs once.
	mac_buf: [CHOICE_MAX_FILE_BYTES - 8]u8
	copy(mac_buf[0:16], buf[0:16])
	if n > 0 {
		copy(mac_buf[16 : 16 + n * CHOICE_ENTRY_BYTES], buf[CHOICE_HEADER_BYTES:total])
	}
	tag := siphash_2_4(key, mac_buf[:16 + n * CHOICE_ENTRY_BYTES])
	endian.unchecked_put_u64le(buf[16:24], tag)
	return total, true
}

// Decode and strictly validate `data` into `out` using `key` (design-docs/own-choices.md §5).
// Accepts only exact size, magic, version, zero field, ascending order, weight 1..16,
// clock <= MAX_CLOCK, stamp <= clock >> 4, and valid SipHash-2-4 tag.
choice_record_decode :: proc(data: []u8, key: [CHOICE_KEY_BYTES]u8, out: ^Choice_Record) -> bool {
	if out == nil {
		return false
	}
	out^ = {}
	if len(data) < CHOICE_HEADER_BYTES || len(data) > CHOICE_MAX_FILE_BYTES {
		return false
	}
	if data[0] != CHOICE_FILE_MAGIC[0] || data[1] != CHOICE_FILE_MAGIC[1] ||
	   data[2] != CHOICE_FILE_MAGIC[2] || data[3] != CHOICE_FILE_MAGIC[3] {
		return false
	}
	ver := endian.unchecked_get_u16le(data[4:6])
	if ver != CHOICE_FILE_VERSION {
		return false
	}
	cnt := endian.unchecked_get_u16le(data[6:8])
	if u32(cnt) > choice.MAX_ENTRIES {
		return false
	}
	expected_len := CHOICE_HEADER_BYTES + int(cnt) * CHOICE_ENTRY_BYTES
	if len(data) != expected_len {
		return false
	}
	clk := endian.unchecked_get_u32le(data[8:12])
	if clk > choice.MAX_CLOCK {
		return false
	}
	zero_field := endian.unchecked_get_u32le(data[12:16])
	if zero_field != 0 {
		return false
	}
	file_tag := endian.unchecked_get_u64le(data[16:24])

	// Verify SipHash-2-4 tag over header[0..16] || entries.
	mac_buf: [CHOICE_MAX_FILE_BYTES - 8]u8
	copy(mac_buf[0:16], data[0:16])
	entries_len := int(cnt) * CHOICE_ENTRY_BYTES
	if entries_len > 0 {
		copy(mac_buf[16 : 16 + entries_len], data[CHOICE_HEADER_BYTES:expected_len])
	}
	want_tag := siphash_2_4(key, mac_buf[:16 + entries_len])
	if want_tag != file_tag {
		return false
	}

	max_st := choice.clock_stamp(clk)
	off := CHOICE_HEADER_BYTES
	prev_fp: u64 = 0
	for i in 0 ..< int(cnt) {
		fp := endian.unchecked_get_u64le(data[off : off + 8])
		meta := endian.unchecked_get_u32le(data[off + 8 : off + 12])
		off += CHOICE_ENTRY_BYTES
		if i > 0 && fp <= prev_fp {
			out^ = {}
			return false
		}
		w := choice.unpack_weight(meta)
		st := choice.unpack_stamp(meta)
		if w < 1 || w > choice.MAX_WEIGHT || st > max_st {
			out^ = {}
			return false
		}
		out.fps[i] = fp
		out.metas[i] = meta
		prev_fp = fp
	}
	out.count = u32(cnt)
	out.clock = clk
	return true
}

// ---------------------------------------------------------------------------
// Choice_Store lifecycle, queue, exchange, settle (design-docs/own-choices.md §6)
// ---------------------------------------------------------------------------

// Generate 16 cryptographically random bytes for a new installation key.
choice_generate_key :: proc(out: ^[CHOICE_KEY_BYTES]u8) {
	crypto.rand_bytes(out[:])
}

// Initialize a Choice_Store in memory with a fresh random key (disabled until enabled or loaded).
choice_store_init :: proc(st: ^Choice_Store, allocator := context.allocator, enabled := false) {
	if st == nil {
		return
	}
	st^ = Choice_Store{
		allocator = allocator,
		enabled   = enabled,
	}
	if enabled {
		choice_generate_key(&st.key)
		st.has_key = true
	}
}

// Destroy any waiting exchange allocation and scrub in-memory state.
choice_store_destroy :: proc(st: ^Choice_Store) {
	if st == nil {
		return
	}
	if st.waiting != nil {
		free(st.waiting, st.allocator)
		st.waiting = nil
	}
	st^ = {}
}

// Convenience: lookup weight of (reading, surface) in `st`. Returns 0 when disabled or absent.
choice_store_weight :: proc(st: ^Choice_Store, reading: string, surface: string) -> u32 {
	if st == nil || !st.enabled || !st.has_key || st.record.count == 0 {
		return 0
	}
	fp := choice_fingerprint(st.key, reading, surface)
	return choice_record_weight(&st.record, fp)
}

// True iff the store has a waiting exchange, non-empty queue, or dirty record.
choice_store_waits :: proc "contextless" (st: ^Choice_Store) -> bool {
	if st == nil {
		return false
	}
	return st.dirty || st.queue_len > 0 || st.waiting != nil
}

// Enqueue one update into the bounded 32-entry ring buffer. Drops the oldest entry when full.
choice_store_enqueue :: proc "contextless" (st: ^Choice_Store, upd: Choice_Note) {
	if st == nil || !st.enabled || !st.has_key {
		return
	}
	if st.queue_len >= CHOICE_QUEUE_CAP {
		// Drop oldest.
		st.queue_head = (st.queue_head + 1) % CHOICE_QUEUE_CAP
		st.queue_len -= 1
	}
	tail := (u32(st.queue_head) + u32(st.queue_len)) % CHOICE_QUEUE_CAP
	st.queue[tail] = upd
	st.queue_len += 1
}

// Enqueue a batch of notes into the store queue.
choice_store_enqueue_batch :: proc "contextless" (st: ^Choice_Store, batch: ^Choice_Note_Buf) -> bool {
	if st == nil || batch == nil || batch.count == 0 {
		return false
	}
	n := min(int(batch.count), CHOICE_SESSION_NOTES)
	if !st.enabled || !st.has_key {
		batch.count = 0
		return false
	}
	for i in 0 ..< n {
		choice_store_enqueue(st, batch.items[i])
	}
	batch.count = 0
	return true
}

@(private = "file")
store_all_empty :: proc(st: ^Choice_Store) -> bool {
	if st == nil {
		return false
	}
	if st.all_empty_fn != nil {
		return st.all_empty_fn(st.all_empty_ctx)
	}
	return true
}

@(private = "file")
apply_waiting_exchange :: proc(st: ^Choice_Store) -> bool {
	if st == nil || st.waiting == nil {
		return false
	}
	ex := st.waiting
	st.waiting = nil
	defer free(ex, st.allocator)

	st.queue_head = 0
	st.queue_len = 0
	st.dirty = false
	if ex.off {
		st.enabled = false
		st.has_key = false
		st.key_on_disk = false
		st.key = {}
		st.record = {}
	} else {
		st.enabled = true
		st.has_key = true
		st.key = ex.key
		st.key_on_disk = ex.key_on_disk
		st.record = ex.record
	}
	if st.on_exchange_fn != nil {
		st.on_exchange_fn(st.on_exchange_ctx, st.enabled)
	}
	return true
}

// Stage a new state exchange (load, adopt foreign key, delete, or disable).
// Applied immediately if `all_empty()`, otherwise held until the next settle (design-docs/own-choices.md §6).
// A newer exchange replaces any waiting one.
choice_store_stage_exchange :: proc(
	st: ^Choice_Store,
	off: bool,
	key: [CHOICE_KEY_BYTES]u8,
	key_on_disk: bool,
	record: ^Choice_Record,
) -> (applied_now: bool, ok: bool) {
	if st == nil {
		return false, false
	}
	ex, aerr := new(Choice_Exchange, st.allocator)
	if aerr != .None {
		return false, false
	}
	ex.off = off
	ex.key = key
	ex.key_on_disk = key_on_disk
	if !off && record != nil {
		ex.record = record^
	}
	if st.waiting != nil {
		free(st.waiting, st.allocator)
	}
	st.waiting = ex
	if store_all_empty(st) {
		_ = apply_waiting_exchange(st)
		return true, true
	}
	return false, true
}

// Cancel a waiting off-exchange without disturbing the active enabled store or its unsaved record.
choice_store_cancel_waiting_off :: proc(st: ^Choice_Store) -> bool {
	if st == nil || st.waiting == nil || !st.waiting.off {
		return false
	}
	free(st.waiting, st.allocator)
	st.waiting = nil
	return true
}

// Settle in memory: only when `all_empty()` holds, first apply any waiting exchange,
// then drain the queue into `st.record`. Never touches files.
// Returns true iff `all_empty()` held and settle ran.
choice_store_settle :: proc(st: ^Choice_Store) -> bool {
	if st == nil || !store_all_empty(st) {
		return false
	}
	_ = apply_waiting_exchange(st)
	if !st.enabled || !st.has_key {
		st.queue_head = 0
		st.queue_len = 0
		return true
	}
	for st.queue_len > 0 {
		upd := st.queue[st.queue_head]
		st.queue_head = (st.queue_head + 1) % CHOICE_QUEUE_CAP
		st.queue_len -= 1
		choice_record_apply(&st.record, upd)
		st.dirty = true
	}
	return true
}

// Force-drain the queue at shutdown (`session_table_destroy`, design-docs/own-choices.md §6 item 4).
// If an exchange is waiting, discards everything and returns false (nothing saved).
choice_store_settle_for_destroy :: proc(st: ^Choice_Store) -> bool {
	if st == nil {
		return false
	}
	if st.waiting != nil {
		free(st.waiting, st.allocator)
		st.waiting = nil
		st.queue_head = 0
		st.queue_len = 0
		st.dirty = false
		return false
	}
	if !st.enabled || !st.has_key {
		st.queue_head = 0
		st.queue_len = 0
		st.dirty = false
		return false
	}
	for st.queue_len > 0 {
		upd := st.queue[st.queue_head]
		st.queue_head = (st.queue_head + 1) % CHOICE_QUEUE_CAP
		st.queue_len -= 1
		choice_record_apply(&st.record, upd)
		st.dirty = true
	}
	return true
}

// Directly record a (reading, surface) hand choice with optional rival surfaces into `st.record`.
// Intended for headless evaluation and unit tests (bypasses queue; updates record directly).
choice_store_record_direct :: proc(st: ^Choice_Store, reading: string, surface: string, rivals: []string = nil) {
	if st == nil || !st.enabled || !st.has_key {
		return
	}
	upd := Choice_Note{
		chosen = choice_fingerprint(st.key, reading, surface),
	}
	rc: u8 = 0
	for rv in rivals {
		if int(rc) >= CHOICE_MAX_RIVALS {
			break
		}
		rfp := choice_fingerprint(st.key, reading, rv)
		if rfp == upd.chosen {
			continue
		}
		upd.rivals[rc] = rfp
		rc += 1
	}
	upd.rival_count = rc
	choice_record_apply(&st.record, upd)
	st.dirty = true
}

// ---------------------------------------------------------------------------
// Note-buffer helpers for Session (design-docs/own-choices.md §7)
// ---------------------------------------------------------------------------

// Add or update a note for span [start, end).
// If a note for [start, end) already exists, replaces `chosen` while keeping `rivals[0]`
// (the original proposal); if the new `chosen` equals that first rival, removes the note.
// A 9th note drops the oldest.
choice_note_buf_upsert :: proc "contextless" (buf: ^Choice_Note_Buf, note: Choice_Note) {
	if buf == nil {
		return
	}
	n := min(int(buf.count), CHOICE_SESSION_NOTES)
	for i in 0 ..< n {
		if buf.items[i].start == note.start && buf.items[i].end == note.end {
			orig_rival: u64 = 0
			has_orig := buf.items[i].rival_count > 0
			if has_orig {
				orig_rival = buf.items[i].rivals[0]
			}
			if has_orig && note.chosen == orig_rival {
				// Picked original proposal again -> remove note.
				for j := i; j + 1 < n; j += 1 {
					buf.items[j] = buf.items[j + 1]
				}
				buf.count -= 1
				buf.items[buf.count] = {}
				return
			}
			updated := note
			if has_orig {
				// Keep original proposal as rivals[0], deduplicating subsequent rivals.
				new_rivals: [CHOICE_MAX_RIVALS]u64
				new_rivals[0] = orig_rival
				rc: u8 = 1
				for ri in 0 ..< min(int(note.rival_count), CHOICE_MAX_RIVALS) {
					if int(rc) >= CHOICE_MAX_RIVALS {
						break
					}
					rfp := note.rivals[ri]
					if rfp == orig_rival || rfp == note.chosen {
						continue
					}
					dup := false
					for prev in 0 ..< int(rc) {
						if new_rivals[prev] == rfp {
							dup = true
							break
						}
					}
					if !dup {
						new_rivals[rc] = rfp
						rc += 1
					}
				}
				updated.rivals = new_rivals
				updated.rival_count = rc
			}
			buf.items[i] = updated
			return
		}
	}
	if n >= CHOICE_SESSION_NOTES {
		for j in 0 ..< CHOICE_SESSION_NOTES - 1 {
			buf.items[j] = buf.items[j + 1]
		}
		buf.items[CHOICE_SESSION_NOTES - 1] = note
		buf.count = CHOICE_SESSION_NOTES
		return
	}
	buf.items[n] = note
	buf.count = u8(n + 1)
}

// Drop any notes whose span overlaps or exceeds [pos, end_pos) (e.g. Backspace, resize, retype).
choice_note_buf_drop_overlapping :: proc "contextless" (buf: ^Choice_Note_Buf, start: u16, end: u16) {
	if buf == nil || buf.count == 0 {
		return
	}
	n := min(int(buf.count), CHOICE_SESSION_NOTES)
	out := 0
	for i in 0 ..< n {
		it := buf.items[i]
		// Overlaps iff it.start < end && start < it.end (or zero-width edit at or before it.end).
		overlaps := (it.start < end && start < it.end)
		if !overlaps {
			if out != i {
				buf.items[out] = it
			}
			out += 1
		}
	}
	for i in out ..< n {
		buf.items[i] = {}
	}
	buf.count = u8(out)
}

// Drop any notes with end > new_reading_len (after Backspace / truncation).
choice_note_buf_truncate :: proc "contextless" (buf: ^Choice_Note_Buf, new_len: u16) {
	if buf == nil || buf.count == 0 {
		return
	}
	n := min(int(buf.count), CHOICE_SESSION_NOTES)
	out := 0
	for i in 0 ..< n {
		if buf.items[i].end <= new_len {
			if out != i {
				buf.items[out] = buf.items[i]
			}
			out += 1
		}
	}
	for i in out ..< n {
		buf.items[i] = {}
	}
	buf.count = u8(out)
}

// Shift notes left by `cut` after a prefix commit; drops notes with start < cut.
choice_note_buf_shift :: proc "contextless" (buf: ^Choice_Note_Buf, cut: u16) {
	if buf == nil || buf.count == 0 || cut == 0 {
		return
	}
	n := min(int(buf.count), CHOICE_SESSION_NOTES)
	out := 0
	for i in 0 ..< n {
		it := buf.items[i]
		if it.start >= cut && it.end >= cut {
			it.start -= cut
			it.end -= cut
			buf.items[out] = it
			out += 1
		}
	}
	for i in out ..< n {
		buf.items[i] = {}
	}
	buf.count = u8(out)
}

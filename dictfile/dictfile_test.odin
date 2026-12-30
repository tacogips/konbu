#+test
package dictfile

import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:testing"
import "konbu:core/dict"

@(test)
test_encode_decode_key_roundtrip :: proc(t: ^testing.T) {
	cases := [?]string{
		"",
		"あ",
		"ぁんゖ",
		"こーひー",
		"きょうはいいてんき",
		"abc123",
		"ＡＢＣ漢字カタカナ",
		"あい-xyzー",
	}
	for s in cases {
		enc, err := encode_key_alloc(s)
		testing.expect_value(t, err, mem.Allocator_Error.None)
		defer delete(enc)

		// Zero byte must never appear in encoded keys.
		for b in enc {
			testing.expect(t, b != 0)
		}

		// Fixed buffer encoding must match allocating version.
		buf: [128]u8
		n, ok := encode_key(s, buf[:])
		testing.expect(t, ok)
		testing.expect_value(t, n, len(enc))

		dec, dok := decode_key(enc)
		testing.expect(t, dok)
		defer delete(dec)
		testing.expect_value(t, dec, s)
	}

	// Decoded key exceeding MAX_COMPACT_STR_BYTES (171 hiragana = 513 UTF-8 bytes) must be rejected on decode.
	over_enc := make([]u8, 171)
	defer delete(over_enc)
	for i in 0 ..< len(over_enc) {
		over_enc[i] = 2 // あ
	}
	_, over_ok := decode_key(over_enc)
	testing.expect(t, !over_ok, "decode_key must reject decoded length > MAX_COMPACT_STR_BYTES")

	// Invalid UTF-8 in escape byte must be rejected.
	bad_esc := [?]u8{255, 0xFF}
	_, bad_ok := decode_key(bad_esc[:])
	testing.expect(t, !bad_ok, "decode_key must reject invalid UTF-8 escape")
}

@(test)
test_encode_decode_value_roundtrip :: proc(t: ^testing.T) {
	cases := [?]string{
		"",
		"あいうえお",
		"カタカナ・コーヒー",
		"漢字変換テスト東京都",
		"ASCII123!@#",
		"一龥", // U+4E00, U+9FA5
		"☆★😀",
	}
	for s in cases {
		enc, err := encode_value_alloc(s)
		testing.expect_value(t, err, mem.Allocator_Error.None)
		defer delete(enc)

		out: [MAX_COMPACT_STR_BYTES]u8
		dn, dok := decode_value(enc, out[:])
		testing.expect(t, dok)
		testing.expect_value(t, string(out[:dn]), s)
	}

	// Decoded value > MAX_COMPACT_STR_BYTES (171 hiragana = 513 UTF-8 bytes) rejected even into larger buffer.
	over_enc := make([]u8, 171)
	defer delete(over_enc)
	for i in 0 ..< len(over_enc) {
		over_enc[i] = 1 // あ
	}
	big_buf: [1024]u8
	_, over_ok := decode_value(over_enc, big_buf[:])
	testing.expect(t, !over_ok, "decode_value must reject decoded length > MAX_COMPACT_STR_BYTES")

	// Invalid UTF-8 escape rejected.
	bad_esc := [?]u8{255, 0xFE}
	_, bad_ok := decode_value(bad_esc[:], big_buf[:])
	testing.expect(t, !bad_ok, "decode_value must reject invalid UTF-8 escape")
}

// Build a valid minimal v3 file in memory with configurable `pos_count` (default 4).
@(private = "file")
build_minimal_v3_bytes :: proc(pos_count: u32 = 4) -> ([]u64, Header) {
	// 2 keys ("あ", "い"), 2 values ("亜", "意"), 2 tokens across 2 blocks (for testing dir monotonicity),
	// wait: B=32 so 1 block has 2 entries; to test multi-block dir we can add 33 entries when needed.
	// Here build 33 keys ("あ" + 0..32) and 33 values so n_kblk = 2 and n_vblk = 2!
	key_blocks := make([dynamic]u8)
	defer delete(key_blocks)
	key_dir := make([dynamic]Compact_Block_Entry)
	defer delete(key_dir)

	val_blocks := make([dynamic]u8)
	defer delete(val_blocks)
	val_dir := make([dynamic]Compact_Block_Entry)
	defer delete(val_dir)

	n_entries :: u32(33)
	// Block 0: 32 entries (keys: [1, 1], [1, 2], ..., [1, 32]), Block 1: 1 entry ([2, 1]).
	append(&key_dir, Compact_Block_Entry{byte_off = 0, aux_base = 0})
	// leader of block 0: len=2, bytes=[1, 1], tok_count=1
	append(&key_blocks, u8(2), u8(1), u8(1), u8(1))
	for i in u8(2) ..= 32 {
		// lcp=1, suf=1 -> hdr = (1<<4)|1 = 0x11, suffix=[i], tok_count=1
		append(&key_blocks, u8(0x11), i, u8(1))
	}
	append(&key_dir, Compact_Block_Entry{byte_off = u32(len(key_blocks)), aux_base = 32})
	// leader of block 1: len=2, bytes=[2, 1], tok_count=1
	append(&key_blocks, u8(2), u8(2), u8(1), u8(1))
	append(&key_dir, Compact_Block_Entry{byte_off = u32(len(key_blocks)), aux_base = n_entries})

	// Values: same 33 2-byte encoded hiragana strings, no tok_count.
	append(&val_dir, Compact_Block_Entry{byte_off = 0, aux_base = 0})
	append(&val_blocks, u8(2), u8(0), u8(0))
	for i in u8(1) ..< 32 {
		append(&val_blocks, u8(0x11), i)
	}
	append(&val_dir, Compact_Block_Entry{byte_off = u32(len(val_blocks)), aux_base = 32})
	append(&val_blocks, u8(2), u8(1), u8(0))
	append(&val_dir, Compact_Block_Entry{byte_off = u32(len(val_blocks)), aux_base = n_entries})

	pos_pairs := [1]u32{pack_pos_pair(1, 1, 0)}
	tokens_compact := make([]u8, int(n_entries) * 6)
	defer delete(tokens_compact)
	val_tok_u24 := make([]u8, int(n_entries) * 3)
	defer delete(val_tok_u24)
	for i in u32(0) ..< n_entries {
		r6 := pack_compact_token(i, 0, u16(100 + i))
		copy(tokens_compact[int(i) * 6:int(i) * 6 + 6], r6[:])
		r3 := pack_u24_rev(i, true)
		copy(val_tok_u24[int(i) * 3:int(i) * 3 + 3], r3[:])
	}

	// Compact connections: all mode = 50 except (r, r) = 10 + r
	wpr := (pos_count + 63) / 64
	cpr := (wpr + 3) / 4
	mask := make([]u64, int(pos_count * wpr))
	defer delete(mask)
	row_bases := make([]u32, int(pos_count) + 1)
	defer delete(row_bases)
	row_modes := make([]i16, int(pos_count))
	defer delete(row_modes)
	chunk_ranks := make([]u16, int(pos_count * cpr))
	defer delete(chunk_ranks)
	exc_vals := make([]i16, int(pos_count))
	defer delete(exc_vals)
	for r in u32(0) ..< pos_count {
		row_modes[r] = 50
		row_bases[r] = r
		mask[r * wpr + (r >> 6)] |= (u64(1) << (r & 63))
		exc_vals[r] = i16(10 + (r % 100))
		row_ones: u32 = 0
		for wi in u32(0) ..< wpr {
			if (wi & 3) == 0 {
				chunk_ranks[r * cpr + (wi >> 2)] = u16(row_ones)
			}
			row_ones += dict.popcount64(mask[r * wpr + wi])
		}
	}
	row_bases[pos_count] = pos_count

	conn_hdr := Conn_Compact_Header{
		words_per_row  = u16le(wpr),
		chunks_per_row = u16le(cpr),
		exc_count      = u32le(pos_count),
		reserved       = 0,
	}
	conn_raw := make([]u8, size_of(Conn_Compact_Header) + len(mask) * 8 + len(row_bases) * 4 + len(row_modes) * 2 + len(chunk_ranks) * 2 + len(exc_vals) * 2)
	defer delete(conn_raw)
	{
		p := 0
		mem.copy(&conn_raw[p], &conn_hdr, size_of(Conn_Compact_Header)); p += size_of(Conn_Compact_Header)
		copy(conn_raw[p:], slice.to_bytes(mask)); p += len(mask) * 8
		copy(conn_raw[p:], slice.to_bytes(row_bases)); p += len(row_bases) * 4
		copy(conn_raw[p:], slice.to_bytes(row_modes)); p += len(row_modes) * 2
		copy(conn_raw[p:], slice.to_bytes(chunk_ranks)); p += len(chunk_ranks) * 2
		copy(conn_raw[p:], slice.to_bytes(exc_vals))
	}

	// Compact segmenter: 1 unique row of all 1-bits
	rbytes := (pos_count + 7) / 8
	seg_hdr := Seg_Compact_Header{unique_rows = 1, row_bytes = u16le(rbytes), reserved = 0}
	seg_raw := make([]u8, size_of(Seg_Compact_Header) + int(pos_count) * 2 + int(rbytes))
	defer delete(seg_raw)
	mem.copy(&seg_raw[0], &seg_hdr, size_of(Seg_Compact_Header))
	for i in size_of(Seg_Compact_Header) + int(pos_count) * 2 ..< len(seg_raw) {
		seg_raw[i] = 0xFF
	}

	penalties := make([]u16, int(pos_count) * 2)
	defer delete(penalties)
	pos_classes := make([]u64, int(pos_count))
	defer delete(pos_classes)
	pos_rules_raw := make([]u8, size_of(Pos_Rules_Header))
	defer delete(pos_rules_raw)
	extras_raw := make([]u8, size_of(Extras_Header) + 12) // key_offsets[1], key_items[1], item_offsets[1]
	defer delete(extras_raw)
	romaji_raw := make([]u8, size_of(Romaji_Header))
	defer delete(romaji_raw)

	Blob :: struct {
		bytes: []u8,
		count: u32,
	}
	blobs := [V2_SECTION_COUNT]Blob{
		int(Section_Kind_V2.Key_Blocks)      = {key_blocks[:], n_entries},
		int(Section_Kind_V2.Key_Block_Dir)   = {slice.to_bytes(key_dir[:]), u32(len(key_dir))},
		int(Section_Kind_V2.Token_Pos_Pairs) = {slice.to_bytes(pos_pairs[:]), u32(len(pos_pairs))},
		int(Section_Kind_V2.Tokens_Compact)  = {tokens_compact, n_entries},
		int(Section_Kind_V2.Val_Blocks)      = {val_blocks[:], n_entries},
		int(Section_Kind_V2.Val_Block_Dir)   = {slice.to_bytes(val_dir[:]), u32(len(val_dir))},
		int(Section_Kind_V2.Val_Tok_U24)     = {val_tok_u24, n_entries},
		int(Section_Kind_V2.Connections)     = {conn_raw, pos_count},
		int(Section_Kind_V2.Segmenter_Bits)  = {seg_raw, 1},
		int(Section_Kind_V2.Penalties)       = {slice.to_bytes(penalties), u32(len(penalties))},
		int(Section_Kind_V2.Pos_Classes)     = {slice.to_bytes(pos_classes), u32(len(pos_classes))},
		int(Section_Kind_V2.Pos_Rules)       = {pos_rules_raw, u32(len(pos_rules_raw))},
		int(Section_Kind_V2.Symbols)         = {extras_raw, u32(len(extras_raw))},
		int(Section_Kind_V2.Single_Kanji)    = {extras_raw, u32(len(extras_raw))},
		int(Section_Kind_V2.Romaji_Rules)    = {romaji_raw, u32(len(romaji_raw))},
	}

	hdr := Header{
		magic         = MAGIC,
		version       = u32le(VERSION_V3),
		flags         = 0,
		pos_count     = u32le(pos_count),
		section_count = u32le(V2_SECTION_COUNT),
	}
	cur_off := PAGE_SIZE
	for i in 0 ..< V2_SECTION_COUNT {
		cur_off = align_up(cur_off, PAGE_SIZE)
		blen := u64(len(blobs[i].bytes))
		hdr.sections[i] = Section_Entry{
			offset   = u64le(cur_off),
			length   = u64le(blen),
			count    = u32le(blobs[i].count),
			reserved = 0,
		}
		cur_off = align_up(cur_off + max(blen, 1), PAGE_SIZE)
	}
	hdr.file_size = u64le(cur_off)

	out_u64 := make([]u64, int(cur_off) / 8)
	out := slice.to_bytes(out_u64)
	mem.copy(raw_data(out), &hdr, size_of(Header))
	for i in 0 ..< V2_SECTION_COUNT {
		off := int(hdr.sections[i].offset)
		copy(out[off:off + len(blobs[i].bytes)], blobs[i].bytes)
	}
	return out_u64, hdr
}

@(test)
test_parse_view_rejects_corrupt_and_old_version_files :: proc(t: ^testing.T) {
	// Empty / truncated v3 header
	{
		_, _, err := parse_view([]u8{})
		testing.expect_value(t, err, Error.Truncated)
	}
	{
		small := [16]u8{'K', 'N', 'B', 'D', 'I', 'C', 'T', '1', 3, 0, 0, 0, 0, 0, 0, 0}
		_, _, err := parse_view(small[:])
		testing.expect_value(t, err, Error.Truncated)
	}
	// Old versions (v1 and v2) must return .Old_Version with a clear rebuild message.
	for old_ver in ([?]u32{VERSION_V1, VERSION_V2}) {
		buf := make([]u8, int(PAGE_SIZE))
		defer delete(buf)
		magic := MAGIC
		copy(buf[:8], magic[:])
		v := u32le(old_ver)
		mem.copy(&buf[8], &v, 4)
		_, _, err := parse_view(buf)
		testing.expect_value(t, err, Error.Old_Version)
		msg := error_message(err)
		testing.expect(t, strings.contains(msg, "rebuild") || strings.contains(msg, "dict:build"))
	}
	// Wrong magic (foreign file)
	{
		buf := make([]u8, int(PAGE_SIZE))
		defer delete(buf)
		copy(buf[:8], "BADMAGIC")
		_, _, err := parse_view(buf)
		testing.expect_value(t, err, Error.Bad_Magic)
	}
	// Unknown future version
	{
		buf := make([]u8, int(PAGE_SIZE))
		defer delete(buf)
		magic := MAGIC
		copy(buf[:8], magic[:])
		ver := u32le(99)
		mem.copy(&buf[8], &ver, 4)
		_, _, err := parse_view(buf)
		testing.expect_value(t, err, Error.Bad_Version)
	}
	// File size mismatch (truncated)
	{
		buf := make([]u8, int(PAGE_SIZE))
		defer delete(buf)
		hdr := Header{
			magic         = MAGIC,
			version       = u32le(VERSION),
			flags         = 0,
			pos_count     = 4,
			section_count = V2_SECTION_COUNT,
			file_size     = u64le(PAGE_SIZE * 2),
		}
		mem.copy(raw_data(buf), &hdr, size_of(Header))
		_, _, err := parse_view(buf)
		testing.expect_value(t, err, Error.Truncated)
	}
	// Non-page-aligned section offset
	{
		buf := make([]u8, int(PAGE_SIZE * 2))
		defer delete(buf)
		hdr := Header{
			magic         = MAGIC,
			version       = u32le(VERSION),
			flags         = 0,
			pos_count     = 4,
			section_count = V2_SECTION_COUNT,
			file_size     = u64le(len(buf)),
		}
		hdr.sections[0] = Section_Entry{offset = u64le(PAGE_SIZE + 8), length = 0, count = 0}
		mem.copy(raw_data(buf), &hdr, size_of(Header))
		_, _, err := parse_view(buf)
		testing.expect_value(t, err, Error.Bad_Alignment)
	}
}

@(test)
test_v3_open_rejects_every_corrupt_section_offset_and_length :: proc(t: ^testing.T) {
	// Use pos_count = 320 so compact connections span 2 chunks (5 words, 2 chunks per row).
	base_u64, hdr := build_minimal_v3_bytes(320)
	defer delete(base_u64)
	base := slice.to_bytes(base_u64)

	// Baseline must parse cleanly and evaluate connections & lookups accurately.
	{
		v, _, err := parse_view(base)
		testing.expect_value(t, err, Error.None)
		if err != .None do return
		testing.expect(t, v.compact && v.compact_conns && v.compact_seg)
		for r in u16(0) ..< 320 {
			testing.expect_value(t, edge_cost(v, r, r), i16(10 + (r % 100)))
			other := u16((u32(r) + 1) % 320)
			testing.expect_value(t, edge_cost(v, r, other), i16(50))
		}
	}

	clone_base :: proc(src: []u64) -> ([]u64, []u8) {
		c := make([]u64, len(src))
		copy(c, src)
		return c, slice.to_bytes(c)
	}

	// 1. Truncated file (cut 1 byte off end)
	{
		_, _, err := parse_view(base[:len(base) - 1])
		testing.expect_value(t, err, Error.Truncated)
	}
	// 2. Non-zero unused section entry [15]
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		h := hdr; h.sections[V2_SECTION_COUNT].count = 1
		mem.copy(raw_data(b), &h, size_of(Header))
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Header)
	}
	// 3. Overlapping section offsets
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		h := hdr; h.sections[1].offset = h.sections[0].offset
		mem.copy(raw_data(b), &h, size_of(Header))
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Alignment)
	}
	// 4. Key_Block_Dir intermediate byte_off non-monotonic (dir[1].byte_off = dir[2].byte_off)
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		off := int(hdr.sections[int(Section_Kind_V2.Key_Block_Dir)].offset)
		dir := slice.reinterpret([]Compact_Block_Entry, b[off:off + int(hdr.sections[int(Section_Kind_V2.Key_Block_Dir)].length)])
		dir[1].byte_off = dir[2].byte_off
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Bounds)
	}
	// 5. Key_Block_Dir intermediate aux_base decreasing
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		off := int(hdr.sections[int(Section_Kind_V2.Key_Block_Dir)].offset)
		dir := slice.reinterpret([]Compact_Block_Entry, b[off:off + int(hdr.sections[int(Section_Kind_V2.Key_Block_Dir)].length)])
		dir[1].aux_base = 34 // > dir[2].aux_base == 33
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Bounds)
	}
	// 6. Corrupt block leader length overflowing block end in Key_Blocks
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		off := int(hdr.sections[int(Section_Kind_V2.Key_Blocks)].offset)
		b[off] = 250 // exceeds block 0 byte length
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Section)
	}
	// 7. Val_Block_Dir intermediate byte_off out of bounds
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		off := int(hdr.sections[int(Section_Kind_V2.Val_Block_Dir)].offset)
		dir := slice.reinterpret([]Compact_Block_Entry, b[off:off + int(hdr.sections[int(Section_Kind_V2.Val_Block_Dir)].length)])
		dir[1].byte_off = 999999
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Bounds)
	}
	// 8. Tokens_Compact length mismatch
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		h := hdr; h.sections[int(Section_Kind_V2.Tokens_Compact)].length -= 1
		mem.copy(raw_data(b), &h, size_of(Header))
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Section)
	}
	// 9. Val_Tok_U24 count mismatch
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		h := hdr; h.sections[int(Section_Kind_V2.Val_Tok_U24)].count -= 1
		mem.copy(raw_data(b), &h, size_of(Header))
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Section)
	}
	// 10. Connections compact: bad words_per_row
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		off := int(hdr.sections[int(Section_Kind_V2.Connections)].offset)
		b[off] = 99
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Section)
	}
	// 11. Connections compact: corrupt intermediate row_bases
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		off := int(hdr.sections[int(Section_Kind_V2.Connections)].offset)
		wpr := (320 + 63) / 64
		rb_off := off + size_of(Conn_Compact_Header) + 320 * wpr * 8
		rb := slice.reinterpret([]u32, b[rb_off:rb_off + 321 * 4])
		rb[10] += 1
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Bounds)
	}
	// 12. Connections compact: corrupt chunk_ranks (chunk 1 of row 260)
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		off := int(hdr.sections[int(Section_Kind_V2.Connections)].offset)
		wpr := (320 + 63) / 64
		cpr := (wpr + 3) / 4
		cr_off := off + size_of(Conn_Compact_Header) + 320 * wpr * 8 + 321 * 4 + 320 * 2
		cr := slice.reinterpret([]u16, b[cr_off:cr_off + 320 * cpr * 2])
		cr[260 * cpr + 1] += 1
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Bounds)
	}
	// 13. Segmenter compact: row_map[r] >= unique_rows
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		off := int(hdr.sections[int(Section_Kind_V2.Segmenter_Bits)].offset)
		rm_off := off + size_of(Seg_Compact_Header)
		rm := slice.reinterpret([]u16, b[rm_off:rm_off + 320 * 2])
		rm[5] = 1 // unique_rows == 1
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Bounds)
	}
	// 14. Segmenter compact: bad row_bytes
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		off := int(hdr.sections[int(Section_Kind_V2.Segmenter_Bits)].offset)
		b[off + 2] = 1 // expected 40
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Section)
	}
	// 15. M2: Key_Blocks swapped (decreasing) block leaders rejected at open
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		koff := int(hdr.sections[int(Section_Kind_V2.Key_Blocks)].offset)
		doff := int(hdr.sections[int(Section_Kind_V2.Key_Block_Dir)].offset)
		dir := slice.reinterpret([]Compact_Block_Entry, b[doff:doff + int(hdr.sections[int(Section_Kind_V2.Key_Block_Dir)].length)])
		// Block 0 leader is [len=2, 1, 1], Block 1 leader is [len=2, 2, 1]; swap first byte of each leader.
		b[koff + int(dir[0].byte_off) + 1] = 2
		b[koff + int(dir[1].byte_off) + 1] = 1
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Section)
	}
	// 16. M2: Key_Blocks duplicate block leaders rejected at open
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		koff := int(hdr.sections[int(Section_Kind_V2.Key_Blocks)].offset)
		doff := int(hdr.sections[int(Section_Kind_V2.Key_Block_Dir)].offset)
		dir := slice.reinterpret([]Compact_Block_Entry, b[doff:doff + int(hdr.sections[int(Section_Kind_V2.Key_Block_Dir)].length)])
		// Make block 1 leader [1, 1] equal to block 0 leader [1, 1].
		b[koff + int(dir[1].byte_off) + 1] = 1
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Section)
	}
	// 17. M2: Val_Blocks swapped (decreasing) block leaders rejected at open
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		voff := int(hdr.sections[int(Section_Kind_V2.Val_Blocks)].offset)
		doff := int(hdr.sections[int(Section_Kind_V2.Val_Block_Dir)].offset)
		dir := slice.reinterpret([]Compact_Block_Entry, b[doff:doff + int(hdr.sections[int(Section_Kind_V2.Val_Block_Dir)].length)])
		// Block 0 leader is [len=2, 0, 0], Block 1 leader is [len=2, 1, 0]; swap first byte.
		b[voff + int(dir[0].byte_off) + 1] = 1
		b[voff + int(dir[1].byte_off) + 1] = 0
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Section)
	}
	// 18. M2: Val_Blocks duplicate block leaders rejected at open
	{
		bu, b := clone_base(base_u64); defer delete(bu)
		voff := int(hdr.sections[int(Section_Kind_V2.Val_Blocks)].offset)
		doff := int(hdr.sections[int(Section_Kind_V2.Val_Block_Dir)].offset)
		dir := slice.reinterpret([]Compact_Block_Entry, b[doff:doff + int(hdr.sections[int(Section_Kind_V2.Val_Block_Dir)].length)])
		b[voff + int(dir[1].byte_off) + 1] = 0
		_, _, err := parse_view(b)
		testing.expect_value(t, err, Error.Bad_Section)
	}
	// 19. L2: Non-multiple-of-64 pos_count (300; rem=44) trailing mask bits rejected at open
	{
		p300_u64, hdr300 := build_minimal_v3_bytes(300)
		defer delete(p300_u64)
		p300 := slice.to_bytes(p300_u64)
		v300, _, err300 := parse_view(p300)
		testing.expect_value(t, err300, Error.None)
		if err300 == .None {
			testing.expect_value(t, edge_cost(v300, 299, 299), i16(10 + (299 % 100)))
			testing.expect_value(t, edge_cost(v300, 299, 0), i16(50))
		}
		wpr := (300 + 63) / 64 // 5 words per row; valid bits in last word are 0..43
		off := int(hdr300.sections[int(Section_Kind_V2.Connections)].offset) + size_of(Conn_Compact_Header)
		// Flip bit 44 (first trailing bit) in last mask word of row 0.
		{
			bu, b := clone_base(p300_u64); defer delete(bu)
			mask := slice.reinterpret([]u64, b[off:off + 300 * wpr * 8])
			mask[0 * wpr + (wpr - 1)] |= u64(1) << 44
			_, _, err := parse_view(b)
			testing.expect_value(t, err, Error.Bad_Section)
		}
		// Flip bit 63 (top trailing bit) in last mask word of row 299.
		{
			bu, b := clone_base(p300_u64); defer delete(bu)
			mask := slice.reinterpret([]u64, b[off:off + 300 * wpr * 8])
			mask[299 * wpr + (wpr - 1)] |= u64(1) << 63
			_, _, err := parse_view(b)
			testing.expect_value(t, err, Error.Bad_Section)
		}
	}
}

// M1 regression: damaged Key_Blocks stream with corrupt tok_count exceeding
// dir[blk+1].aux_base - tok_cur (including 0xFFFFFFFE / 0xFFFFFFFF) must be
// rejected cleanly without u32 wraparound or unbounded Span.
@(test)
test_compact_blocks_reject_corrupt_tok_count :: proc(t: ^testing.T) {
	bad_counts := [?]u32{33, 0x7FFFFFFF, 0xFFFFFFFE, 0xFFFFFFFF}
	for bad_tc in bad_counts {
		base_u64, hdr := build_minimal_v3_bytes(4)
		defer delete(base_u64)
		b := slice.to_bytes(base_u64)

		// Rebuild Key_Blocks in place (fits well inside its 16 KB page) with entry 0
		// carrying a 32-bit tok_count encoded as 0xFF 0xFF 0xFF <u32le(bad_tc)>.
		kb := make([dynamic]u8)
		defer delete(kb)
		// Block 0 leader: [1, 1] + 7-byte corrupt tok_count
		append(&kb, u8(2), u8(1), u8(1), u8(0xFF), u8(0xFF), u8(0xFF))
		tc32 := u32le(bad_tc)
		tc_bytes: [4]u8
		mem.copy(&tc_bytes[0], &tc32, 4)
		append(&kb, ..tc_bytes[:])
		for i in u8(2) ..= 32 {
			append(&kb, u8(0x11), i, u8(1))
		}
		blk1_off := u32(len(kb))
		// Block 1 leader: [2, 1] + valid tok_count=1
		append(&kb, u8(2), u8(2), u8(1), u8(1))
		kb_end := u32(len(kb))

		koff := int(hdr.sections[int(Section_Kind_V2.Key_Blocks)].offset)
		testing.expect(t, len(kb) <= int(PAGE_SIZE))
		copy(b[koff:koff + len(kb)], kb[:])
		h := hdr
		h.sections[int(Section_Kind_V2.Key_Blocks)].length = u64le(kb_end)
		mem.copy(raw_data(b), &h, size_of(Header))

		doff := int(hdr.sections[int(Section_Kind_V2.Key_Block_Dir)].offset)
		dir := slice.reinterpret([]Compact_Block_Entry, b[doff:doff + int(hdr.sections[int(Section_Kind_V2.Key_Block_Dir)].length)])
		dir[1].byte_off = blk1_off
		dir[2].byte_off = kb_end

		// parse_view accepts the file (block directory & leaders are valid).
		v, _, err := parse_view(b)
		testing.expect_value(t, err, Error.None)
		if err != .None do continue

		// Entry 0 ([1, 1]) and entry 1 ([1, 2]) in damaged block 0 must be rejected cleanly.
		q0 := [2]u8{1, 1}
		_, sp0, f0 := find_key_span(v, q0[:])
		testing.expect(t, !f0, "find_key_span must reject corrupt tok_count on entry 0")
		testing.expect_value(t, sp0, dict.Span{})

		q1 := [2]u8{1, 2}
		_, sp1, f1 := find_key_span(v, q1[:])
		testing.expect(t, !f1, "find_key_span must reject entry after corrupt tok_count")
		testing.expect_value(t, sp1, dict.Span{})

		testing.expect_value(t, token_span_of(v, 0), dict.Span{})
		testing.expect_value(t, token_span_of(v, 1), dict.Span{})

		kbuf: [64]u8
		_, rk0 := read_key_bytes(v, 0, kbuf[:])
		testing.expect(t, !rk0, "read_key_bytes must reject corrupt tok_count")
		_, rk1 := read_key_bytes(v, 1, kbuf[:])
		testing.expect(t, !rk1, "read_key_bytes must reject entry after corrupt tok_count")

		_, kot0 := key_of_token(v, 0)
		testing.expect(t, !kot0, "key_of_token(0) must reject corrupt tok_count")
		_, kot1 := key_of_token(v, 1)
		testing.expect(t, !kot1, "key_of_token(1) must reject corrupt tok_count")

		// Unaffected block 1 (key 32 = [2, 1], tok 32) continues to resolve cleanly.
		q32 := [2]u8{2, 1}
		ki32, sp32, f32 := find_key_span(v, q32[:])
		testing.expect(t, f32)
		testing.expect_value(t, ki32, u32(32))
		testing.expect_value(t, sp32, dict.Span{start = 32, count = 1})
		ko32, ok32 := key_of_token(v, 32)
		testing.expect(t, ok32)
		testing.expect_value(t, ko32, u32(32))
	}
}

@(test)
test_read_rejects_overlong_decoded_word :: proc(t: ^testing.T) {
	// Construct a compact View with 1 key (171 encoded hiragana bytes -> 513 decoded UTF-8 bytes)
	// and 1 value (171 encoded hiragana bytes -> 513 decoded UTF-8 bytes).
	// Both encoded lengths (171) are <= MAX_COMPACT_STR_BYTES (512), but decoded lengths (513) exceed 512.
	kblk := make([]u8, 1 + 171 + 1)
	defer delete(kblk)
	kblk[0] = 171
	for i in 1 ..= 171 do kblk[i] = 2 // あ
	kblk[172] = 1 // tok_count = 1
	kdir := [2]Compact_Block_Entry{{0, 0}, {u32(len(kblk)), 1}}

	vblk := make([]u8, 1 + 171)
	defer delete(vblk)
	vblk[0] = 171
	for i in 1 ..= 171 do vblk[i] = 1 // あ
	vdir := [2]Compact_Block_Entry{{0, 0}, {u32(len(vblk)), 1}}

	v := View{
		compact       = true,
		key_count_v2  = 1,
		val_count_v2  = 1,
		tok_count_v2  = 1,
		key_blocks    = kblk,
		key_block_dir = kdir[:],
		val_blocks    = vblk,
		val_block_dir = vdir[:],
	}

	buf: [1024]u8
	_, kok := read_key_bytes(v, 0, buf[:])
	testing.expect(t, !kok, "read_key_bytes must reject decoded key length > MAX_COMPACT_STR_BYTES")
	_, vok := read_value(v, 0, buf[:])
	testing.expect(t, !vok, "read_value must reject decoded value length > MAX_COMPACT_STR_BYTES")
}

@(test)
test_open_rejects_missing_and_corrupt_on_disk :: proc(t: ^testing.T) {
	// Missing file
	{
		f, err := open("/nonexistent/konbu/missing.dict")
		testing.expect_value(t, err, Error.Open_Failed)
		close(&f) // idempotent on failed open
	}
	// Embedded NUL byte in path
	{
		f, err := open("bad\x00path")
		testing.expect_value(t, err, Error.Bad_Path)
		close(&f)
	}
	// Write corrupt files to temp dir and open via mmap
	tmp, derr := os.make_directory_temp("", "konbu-dictfile-test-", context.allocator)
	testing.expect(t, derr == nil)
	if derr != nil do return
	defer os.remove_all(tmp)
	defer delete(tmp)

	// Truncated v3 file
	{
		p, jerr := filepath.join({tmp, "trunc.dict"}, context.allocator)
		testing.expect(t, jerr == nil)
		defer delete(p)
		werr := os.write_entire_file(p, []u8{'K', 'N', 'B', 'D', 'I', 'C', 'T', '1', 3, 0, 0, 0})
		testing.expect(t, werr == nil)
		f, err := open(p)
		testing.expect_value(t, err, Error.Truncated)
		close(&f)
	}
	// Old v1 file on disk
	{
		p, jerr := filepath.join({tmp, "oldv1.dict"}, context.allocator)
		testing.expect(t, jerr == nil)
		defer delete(p)
		buf := make([]u8, int(PAGE_SIZE))
		defer delete(buf)
		magic := MAGIC
		copy(buf[:8], magic[:])
		v := u32le(VERSION_V1)
		mem.copy(&buf[8], &v, 4)
		werr := os.write_entire_file(p, buf)
		testing.expect(t, werr == nil)
		f, err := open(p)
		testing.expect_value(t, err, Error.Old_Version)
		close(&f)
	}
	// Old v2 file on disk
	{
		p, jerr := filepath.join({tmp, "oldv2.dict"}, context.allocator)
		testing.expect(t, jerr == nil)
		defer delete(p)
		buf := make([]u8, int(PAGE_SIZE))
		defer delete(buf)
		magic := MAGIC
		copy(buf[:8], magic[:])
		v := u32le(VERSION_V2)
		mem.copy(&buf[8], &v, 4)
		werr := os.write_entire_file(p, buf)
		testing.expect(t, werr == nil)
		f, err := open(p)
		testing.expect_value(t, err, Error.Old_Version)
		close(&f)
	}
	// Bad magic file
	{
		p, jerr := filepath.join({tmp, "badmagic.dict"}, context.allocator)
		testing.expect(t, jerr == nil)
		defer delete(p)
		buf := make([]u8, int(PAGE_SIZE))
		defer delete(buf)
		copy(buf[:8], "NOTADICT")
		werr := os.write_entire_file(p, buf)
		testing.expect(t, werr == nil)
		f, err := open(p)
		testing.expect_value(t, err, Error.Bad_Magic)
		close(&f)
	}
	// Unknown future version file
	{
		p, jerr := filepath.join({tmp, "badver.dict"}, context.allocator)
		testing.expect(t, jerr == nil)
		defer delete(p)
		buf := make([]u8, int(PAGE_SIZE))
		defer delete(buf)
		magic := MAGIC
		copy(buf[:8], magic[:])
		v := u32le(99)
		mem.copy(&buf[8], &v, 4)
		werr := os.write_entire_file(p, buf)
		testing.expect(t, werr == nil)
		f, err := open(p)
		testing.expect_value(t, err, Error.Bad_Version)
		close(&f)
	}
}

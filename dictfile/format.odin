package dictfile

import "core:bytes"
import "core:mem"
import "core:slice"
import "konbu:core/dict"

MAGIC :: [8]u8{'K', 'N', 'B', 'D', 'I', 'C', 'T', '1'}
VERSION_V1 :: u32(1)
VERSION_V2 :: u32(2)
VERSION_V3 :: u32(3)
VERSION :: VERSION_V3
PAGE_SIZE :: u64(16384)
SECTION_COUNT :: 18
V2_SECTION_COUNT :: 15

// Proof and engine bounds enforced by konbu-dict build and verify (design 4.2, 5.1, 5.4).
// MAX_PENALTY matches core/lattice.MAX_PENALTY (BoundedLattice precondition).
// MAX_ROMAJI_OUT_BYTES bounds a single romaji rule's UTF-8 output so the worst-case
// combined kana.step emission (Rule + Raw(<=8) + Rule) always fits in MAX_KANA_EMIT_BYTES.
MAX_PENALTY            :: dict.MAX_COST // u16(32767)
MAX_ROMAJI_RULES       :: 4096
MAX_ROMAJI_IN_BYTES    :: 4
MAX_ROMAJI_CARRY_BYTES :: 4
MAX_ROMAJI_OUT_BYTES   :: 12
MAX_KANA_EMIT_BYTES    :: 2 * MAX_ROMAJI_OUT_BYTES + 8 // 32

Section_Kind :: enum u32 {
	Key_Bytes         = 0,
	Key_Offsets       = 1,
	Key_Slots         = 2,
	Key_Tokens        = 3,
	Tokens            = 4,
	Value_Bytes       = 5,
	Value_Offsets     = 6,
	Value_Slots       = 7,
	Value_Tok_Offsets = 8,
	Value_Tok_Indices = 9,
	Connections       = 10,
	Segmenter_Bits    = 11,
	Penalties         = 12,
	Pos_Classes       = 13,
	Pos_Rules         = 14,
	Symbols           = 15,
	Single_Kanji      = 16,
	Romaji_Rules      = 17,
}

Section_Kind_V2 :: enum u32 {
	Key_Blocks      = 0,
	Key_Block_Dir   = 1,
	Token_Pos_Pairs = 2,
	Tokens_Compact  = 3,
	Val_Blocks      = 4,
	Val_Block_Dir   = 5,
	Val_Tok_U24     = 6,
	Connections     = 7,
	Segmenter_Bits  = 8,
	Penalties       = 9,
	Pos_Classes     = 10,
	Pos_Rules       = 11,
	Symbols         = 12,
	Single_Kanji    = 13,
	Romaji_Rules    = 14,
}

Section_Entry :: struct #packed {
	offset:   u64le,
	length:   u64le,
	count:    u32le,
	reserved: u32le,
}

Header :: struct #packed {
	magic:         [8]u8,
	version:       u32le,
	flags:         u32le,
	pos_count:     u32le,
	section_count: u32le,
	source_sha256: [32]u8,
	file_size:     u64le,
	sections:      [SECTION_COUNT]Section_Entry,
}

#assert(size_of(Section_Entry) == 24)
#assert(size_of(Header) == 64 + SECTION_COUNT * 24)
#assert(size_of(Header) <= int(PAGE_SIZE))

// Sub-header for Extras sections (Symbols and Single_Kanji).
// Section payload layout:
//   Extras_Header
//   key_offsets:  [key_count + 1]u32le
//   key_items:    [key_count + 1]u32le
//   item_offsets: [item_count + 1]u32le
//   key_bytes:    [key_bytes_len]u8
//   item_bytes:   [item_bytes_len]u8
Extras_Header :: struct #packed {
	key_count:      u32le,
	item_count:     u32le,
	key_bytes_len:  u32le,
	item_bytes_len: u32le,
}

#assert(size_of(Extras_Header) == 16)

// Sub-header for Romaji_Rules section.
// Section payload layout:
//   Romaji_Header
//   entries:   [rule_count]Romaji_Entry
//   str_bytes: [str_bytes_len]u8
Romaji_Header :: struct #packed {
	rule_count:    u32le,
	str_bytes_len: u32le,
}

Romaji_Entry :: struct #packed {
	in_off:    u32le,
	out_off:   u32le,
	carry_off: u32le,
	in_len:    u8,
	out_len:   u8,
	carry_len: u8,
	pad:       u8,
}

#assert(size_of(Romaji_Header) == 8)
#assert(size_of(Romaji_Entry) == 16)

// Sub-header for Pos_Rules section.
// Section payload layout:
//   Pos_Rules_Header
//   entries:    [rule_count]Pos_Rule_Entry
//   name_bytes: [name_bytes_len]u8
Pos_Rules_Header :: struct #packed {
	rule_count:     u32le,
	name_bytes_len: u32le,
}

Pos_Rule_Entry :: struct #packed {
	name_off: u32le,
	name_len: u16le,
	first_id: u16le,
}

#assert(size_of(Pos_Rules_Header) == 8)
#assert(size_of(Pos_Rule_Entry) == 8)

// Sub-header for v3 compact Connections section.
// Section payload layout (page-aligned, naturally aligned):
//   Conn_Compact_Header (16 bytes)
//   mask:        [pos_count * words_per_row]u64
//   row_bases:   [pos_count + 1]u32
//   row_modes:   [pos_count]i16
//   chunk_ranks: [pos_count * chunks_per_row]u16
//   exc_vals:    [exc_count]i16
Conn_Compact_Header :: struct #packed {
	words_per_row:  u16le,
	chunks_per_row: u16le,
	exc_count:      u32le,
	reserved:       u64le,
}

#assert(size_of(Conn_Compact_Header) == 16)

// Sub-header for v3 compact Segmenter_Bits section.
// Section payload layout:
//   Seg_Compact_Header (8 bytes)
//   row_map:     [pos_count]u16
//   unique_bits: [unique_rows * row_bytes]u8
Seg_Compact_Header :: struct #packed {
	unique_rows: u16le,
	row_bytes:   u16le,
	reserved:    u32le,
}

#assert(size_of(Seg_Compact_Header) == 8)

Conn_Compact_View :: struct {
	words_per_row:  u16,
	chunks_per_row: u16,
	mask:           []u64,
	row_bases:      []u32,
	row_modes:      []i16,
	chunk_ranks:    []u16,
	exc_vals:       []i16,
}

Seg_Compact_View :: struct {
	unique_rows: u16,
	row_bytes:   u16,
	row_map:     []u16,
	unique_bits: []u8,
}

Extras_View :: struct {
	key_offsets:  []u32,
	key_items:    []u32,
	item_offsets: []u32,
	key_bytes:    []u8,
	item_bytes:   []u8,
}

Romaji_View :: struct {
	entries:   []Romaji_Entry,
	str_bytes: []u8,
}

Pos_Rules_View :: struct {
	entries:    []Pos_Rule_Entry,
	name_bytes: []u8,
}

// Borrowed read-only view into a mapped konbu.dict file.
// All slices are valid only until `close` is called on the owning `File`.
View :: struct {
	pos_count:         u32,
	source_sha256:     [32]u8,
	compact:           bool,
	// Flat slices (used by in-memory mock tests when !compact):
	key_bytes:         []u8,
	key_offsets:       []u32,
	key_slots:         []u32,
	key_tokens:        []u32,
	tokens:            []u64,
	value_bytes:       []u8,
	value_offsets:     []u32,
	value_slots:       []u32,
	value_tok_offsets: []u32,
	value_tok_indices: []u32,
	// v3 compact key/token/value slices (populated when compact):
	key_count_v2:      u32,
	val_count_v2:      u32,
	tok_count_v2:      u32,
	key_blocks:        []u8,
	key_block_dir:     []Compact_Block_Entry,
	token_pos_pairs:   []u32,
	tokens_compact:    []u8,
	val_blocks:        []u8,
	val_block_dir:     []Compact_Block_Entry,
	val_tok_u24:       []u8,
	// v3 compact connection & segmenter tables:
	compact_conns:     bool,
	conn_compact:      Conn_Compact_View,
	compact_seg:       bool,
	seg_compact:       Seg_Compact_View,
	// Shared metadata (and flat connections/segmenter for in-memory mock tests):
	connections:       []i16,
	segmenter_bits:    []u8,
	penalties:         []u16,
	pos_classes:       []u64,
	pos_rules:         Pos_Rules_View,
	symbols:           Extras_View,
	single_kanji:      Extras_View,
	romaji:            Romaji_View,
}

Error :: enum u8 {
	None,
	Bad_Path,
	Open_Failed,
	Stat_Failed,
	Map_Failed,
	Bad_Magic,
	Old_Version,
	Bad_Version,
	Bad_Header,
	Truncated,
	Bad_Alignment,
	Bad_Section,
	Bad_Bounds,
}

error_message :: proc(err: Error) -> string {
	switch err {
	case .None:
		return "ok"
	case .Bad_Path:
		return "invalid dictionary path"
	case .Open_Failed:
		return "cannot open dictionary file"
	case .Stat_Failed:
		return "cannot stat dictionary file"
	case .Map_Failed:
		return "cannot mmap dictionary file"
	case .Bad_Magic:
		return "not a konbu.dict file (bad magic)"
	case .Old_Version:
		return "dictionary file uses an older format (v1/v2); rebuild konbu.dict with `mise run dict:build` or `konbu-dict build`"
	case .Bad_Version:
		return "unsupported dictionary format version"
	case .Bad_Header:
		return "corrupt dictionary header"
	case .Truncated:
		return "dictionary file is truncated or size mismatches header"
	case .Bad_Alignment:
		return "dictionary section alignment is invalid"
	case .Bad_Section:
		return "corrupt dictionary section layout or metadata"
	case .Bad_Bounds:
		return "dictionary section exceeds format bounds"
	}
	return "unknown dictionary error"
}

align_up :: proc(n: u64, align: u64) -> u64 {
	if align <= 1 {
		return n
	}
	rem := n % align
	if rem == 0 {
		return n
	}
	return n + (align - rem)
}

is_power_of_two :: proc(n: u32) -> bool {
	return n > 0 && (n & (n - 1)) == 0
}

// Parse and validate header, section bounds, block directories, and compact tables.
// Rejects old-format (v1/v2) files with `.Old_Version`, unknown versions with `.Bad_Version`,
// and every invalid offset, length, directory entry, chunk rank, or row map entry at open time.
parse_view :: proc(data: []u8) -> (View, Header, Error) {
	v := View{}
	hdr := Header{}
	if u64(len(data)) < PAGE_SIZE {
		// Distinguish magic/version errors when enough bytes exist for them.
		magic := MAGIC
		if len(data) >= 8 && !bytes.equal(data[:8], magic[:]) {
			return v, hdr, .Bad_Magic
		}
		if len(data) >= 12 {
			ver: u32le
			mem.copy(&ver, &data[8], 4)
			if u32(ver) == VERSION_V1 || u32(ver) == VERSION_V2 {
				return v, hdr, .Old_Version
			}
			if u32(ver) != VERSION_V3 {
				return v, hdr, .Bad_Version
			}
		}
		return v, hdr, .Truncated
	}

	mem.copy(&hdr, raw_data(data), size_of(Header))
	if hdr.magic != MAGIC {
		return v, hdr, .Bad_Magic
	}
	ver := u32(hdr.version)
	if ver == VERSION_V1 || ver == VERSION_V2 {
		return v, hdr, .Old_Version
	}
	if ver != VERSION_V3 {
		return v, hdr, .Bad_Version
	}
	if u32(hdr.flags) != 0 {
		return v, hdr, .Bad_Header
	}
	if u32(hdr.section_count) != V2_SECTION_COUNT {
		return v, hdr, .Bad_Header
	}
	pos_count := u32(hdr.pos_count)
	if pos_count == 0 || pos_count > dict.MAX_POS_COUNT {
		return v, hdr, .Bad_Header
	}
	file_len := u64(len(data))
	if u64(hdr.file_size) != file_len {
		return v, hdr, .Truncated
	}

	// Validate section placement, alignment, bounds, and non-overlap.
	prev_end := PAGE_SIZE
	for i in 0 ..< V2_SECTION_COUNT {
		sec := hdr.sections[i]
		if sec.reserved != 0 {
			return v, hdr, .Bad_Header
		}
		off := u64(sec.offset)
		length := u64(sec.length)
		if off < prev_end || off % PAGE_SIZE != 0 {
			return v, hdr, .Bad_Alignment
		}
		if off > file_len || length > file_len - off {
			return v, hdr, .Truncated
		}
		prev_end = off + length
	}
	for i in V2_SECTION_COUNT ..< SECTION_COUNT {
		sec := hdr.sections[i]
		if sec.offset != 0 || sec.length != 0 || sec.count != 0 || sec.reserved != 0 {
			return v, hdr, .Bad_Header
		}
	}

	v.pos_count = pos_count
	v.source_sha256 = hdr.source_sha256
	v.compact = true

	err: Error
	k_sec := hdr.sections[int(Section_Kind_V2.Key_Blocks)]
	v.key_count_v2 = u32(k_sec.count)
	if v.key_count_v2 > dict.MAX_ENTRIES do return View{}, hdr, .Bad_Bounds
	v.key_blocks, err = section_bytes_idx(data, hdr, int(Section_Kind_V2.Key_Blocks))
	if err != .None do return View{}, hdr, err
	if u64(len(v.key_blocks)) > u64(dict.MAX_POOL_BYTES) do return View{}, hdr, .Bad_Bounds

	v.key_block_dir, err = section_slice_idx(data, hdr, int(Section_Kind_V2.Key_Block_Dir), Compact_Block_Entry)
	if err != .None do return View{}, hdr, err
	n_kblk := (v.key_count_v2 + COMPACT_BLOCK_SIZE - 1) / COMPACT_BLOCK_SIZE
	if len(v.key_block_dir) != int(n_kblk) + 1 do return View{}, hdr, .Bad_Section

	v.token_pos_pairs, err = section_slice_idx(data, hdr, int(Section_Kind_V2.Token_Pos_Pairs), u32)
	if err != .None do return View{}, hdr, err
	if len(v.token_pos_pairs) > int(MAX_POS_PAIRS) do return View{}, hdr, .Bad_Bounds

	t_sec := hdr.sections[int(Section_Kind_V2.Tokens_Compact)]
	v.tok_count_v2 = u32(t_sec.count)
	if v.tok_count_v2 > dict.MAX_ENTRIES || v.tok_count_v2 >= MAX_COMPACT_TOKENS do return View{}, hdr, .Bad_Bounds
	if v.tok_count_v2 > 0 && len(v.token_pos_pairs) == 0 do return View{}, hdr, .Bad_Section
	v.tokens_compact, err = section_bytes_idx(data, hdr, int(Section_Kind_V2.Tokens_Compact))
	if err != .None do return View{}, hdr, err
	if u64(len(v.tokens_compact)) != u64(v.tok_count_v2) * 6 do return View{}, hdr, .Bad_Section

	v_sec := hdr.sections[int(Section_Kind_V2.Val_Blocks)]
	v.val_count_v2 = u32(v_sec.count)
	if v.val_count_v2 > MAX_COMPACT_VALUES do return View{}, hdr, .Bad_Bounds
	v.val_blocks, err = section_bytes_idx(data, hdr, int(Section_Kind_V2.Val_Blocks))
	if err != .None do return View{}, hdr, err
	if u64(len(v.val_blocks)) > u64(dict.MAX_POOL_BYTES) do return View{}, hdr, .Bad_Bounds

	v.val_block_dir, err = section_slice_idx(data, hdr, int(Section_Kind_V2.Val_Block_Dir), Compact_Block_Entry)
	if err != .None do return View{}, hdr, err
	n_vblk := (v.val_count_v2 + COMPACT_BLOCK_SIZE - 1) / COMPACT_BLOCK_SIZE
	if len(v.val_block_dir) != int(n_vblk) + 1 do return View{}, hdr, .Bad_Section

	r_sec := hdr.sections[int(Section_Kind_V2.Val_Tok_U24)]
	if u32(r_sec.count) != v.tok_count_v2 do return View{}, hdr, .Bad_Section
	v.val_tok_u24, err = section_bytes_idx(data, hdr, int(Section_Kind_V2.Val_Tok_U24))
	if err != .None do return View{}, hdr, err
	if u64(len(v.val_tok_u24)) != u64(v.tok_count_v2) * 3 do return View{}, hdr, .Bad_Section

	// Validate every block directory entry and leader span (establishes VerifiedBlockDir & VerifiedTokenDir).
	if err = validate_block_dir(v.key_blocks, v.key_block_dir, v.key_count_v2, v.tok_count_v2); err != .None {
		return View{}, hdr, err
	}
	if err = validate_block_dir(v.val_blocks, v.val_block_dir, v.val_count_v2, v.tok_count_v2); err != .None {
		return View{}, hdr, err
	}

	// Validate v3 compact Connections (establishes VerifiedCompactConns).
	conn_raw, cerr := section_bytes_idx(data, hdr, int(Section_Kind_V2.Connections))
	if cerr != .None do return View{}, hdr, cerr
	v.conn_compact, err = parse_conn_compact(conn_raw, pos_count)
	if err != .None do return View{}, hdr, err
	if u32(hdr.sections[int(Section_Kind_V2.Connections)].count) != u32(len(v.conn_compact.exc_vals)) {
		return View{}, hdr, .Bad_Section
	}
	v.compact_conns = true

	// Validate v3 compact Segmenter_Bits.
	seg_raw, serr := section_bytes_idx(data, hdr, int(Section_Kind_V2.Segmenter_Bits))
	if serr != .None do return View{}, hdr, serr
	v.seg_compact, err = parse_seg_compact(seg_raw, pos_count)
	if err != .None do return View{}, hdr, err
	if u32(hdr.sections[int(Section_Kind_V2.Segmenter_Bits)].count) != u32(v.seg_compact.unique_rows) {
		return View{}, hdr, .Bad_Section
	}
	v.compact_seg = true

	v.penalties, err = section_slice_idx(data, hdr, int(Section_Kind_V2.Penalties), u16)
	if err != .None do return View{}, hdr, err
	if u64(len(v.penalties)) != u64(pos_count) * 2 do return View{}, hdr, .Bad_Section

	v.pos_classes, err = section_slice_idx(data, hdr, int(Section_Kind_V2.Pos_Classes), u64)
	if err != .None do return View{}, hdr, err
	if u32(len(v.pos_classes)) != pos_count do return View{}, hdr, .Bad_Section

	pos_rules_raw, pr_err := section_bytes_idx(data, hdr, int(Section_Kind_V2.Pos_Rules))
	if pr_err != .None do return View{}, hdr, pr_err
	v.pos_rules, err = parse_pos_rules(pos_rules_raw)
	if err != .None do return View{}, hdr, err

	sym_raw, sym_err := section_bytes_idx(data, hdr, int(Section_Kind_V2.Symbols))
	if sym_err != .None do return View{}, hdr, sym_err
	v.symbols, err = parse_extras(sym_raw)
	if err != .None do return View{}, hdr, err

	sk_raw, sk_err := section_bytes_idx(data, hdr, int(Section_Kind_V2.Single_Kanji))
	if sk_err != .None do return View{}, hdr, sk_err
	v.single_kanji, err = parse_extras(sk_raw)
	if err != .None do return View{}, hdr, err

	rom_raw, rom_err := section_bytes_idx(data, hdr, int(Section_Kind_V2.Romaji_Rules))
	if rom_err != .None do return View{}, hdr, rom_err
	v.romaji, err = parse_romaji(rom_raw)
	if err != .None do return View{}, hdr, err

	return v, hdr, .None
}

// Validate every offset, aux_base, leader span, and strict leader monotonicity
// in a front-coded block directory (establishes VerifiedBlockDir, hmono, and VerifiedTokenDir).
@(private = "file")
validate_block_dir :: proc(blocks: []u8, dir: []Compact_Block_Entry, entry_count: u32, tok_total: u32) -> Error {
	if len(dir) < 1 {
		return .Bad_Section
	}
	n_blk := len(dir) - 1
	if dir[0].byte_off != 0 || dir[0].aux_base != 0 ||
	   u64(dir[n_blk].byte_off) != u64(len(blocks)) ||
	   dir[n_blk].aux_base != tok_total {
		return .Bad_Section
	}
	if entry_count == 0 {
		if n_blk != 0 || len(blocks) != 0 {
			return .Bad_Section
		}
		return .None
	}
	prev_off: u32 = 0
	prev_end: u32 = 0
	for b in 0 ..< n_blk {
		bs := dir[b].byte_off
		be := dir[b + 1].byte_off
		as := dir[b].aux_base
		ae := dir[b + 1].aux_base
		if bs >= be || u64(be) > u64(len(blocks)) {
			return .Bad_Bounds
		}
		if as > ae || ae > tok_total {
			return .Bad_Bounds
		}
		ls := dict.read_leader_span(blocks, bs, be)
		if !ls.ok || int(ls.end - ls.off) > MAX_COMPACT_STR_BYTES {
			return .Bad_Section
		}
		if b > 0 && dict.bytes_cmp(blocks, prev_off, prev_end, blocks[ls.off:ls.end]) >= 0 {
			return .Bad_Section
		}
		prev_off = ls.off
		prev_end = ls.end
	}
	return .None
}

@(private = "file")
section_bytes_idx :: proc(data: []u8, hdr: Header, sec_idx: int) -> ([]u8, Error) {
	sec := hdr.sections[sec_idx]
	off := u64(sec.offset)
	length := u64(sec.length)
	if off > u64(len(data)) || length > u64(len(data)) - off {
		return nil, .Truncated
	}
	return data[int(off):int(off + length)], .None
}

@(private = "file")
section_slice_idx :: proc(data: []u8, hdr: Header, sec_idx: int, $T: typeid) -> ([]T, Error) {
	sec := hdr.sections[sec_idx]
	count := u64(sec.count)
	elem_sz := u64(size_of(T))
	if elem_sz > 0 && count > max(u64) / elem_sz {
		return nil, .Bad_Bounds
	}
	expected_len := count * elem_sz
	if u64(sec.length) != expected_len {
		return nil, .Bad_Section
	}
	raw, err := section_bytes_idx(data, hdr, sec_idx)
	if err != .None {
		return nil, err
	}
	if len(raw) == 0 {
		return nil, .None
	}
	if uintptr(raw_data(raw)) % align_of(T) != 0 {
		return nil, .Bad_Alignment
	}
	return slice.reinterpret([]T, raw), .None
}

@(private = "file")
parse_pos_rules :: proc(raw: []u8) -> (Pos_Rules_View, Error) {
	out := Pos_Rules_View{}
	if len(raw) < size_of(Pos_Rules_Header) {
		return out, .Bad_Section
	}
	hdr: Pos_Rules_Header
	mem.copy(&hdr, raw_data(raw), size_of(Pos_Rules_Header))
	rc := u64(hdr.rule_count)
	nb := u64(hdr.name_bytes_len)
	if rc > 64 || nb > u64(dict.MAX_POOL_BYTES) {
		return out, .Bad_Bounds
	}
	entries_bytes := rc * u64(size_of(Pos_Rule_Entry))
	total := u64(size_of(Pos_Rules_Header)) + entries_bytes + nb
	if total != u64(len(raw)) {
		return out, .Bad_Section
	}
	pos := size_of(Pos_Rules_Header)
	if rc > 0 {
		out.entries = slice.reinterpret([]Pos_Rule_Entry, raw[pos:pos + int(entries_bytes)])
	}
	pos += int(entries_bytes)
	out.name_bytes = raw[pos:pos + int(nb)]
	return out, .None
}

@(private = "file")
parse_extras :: proc(raw: []u8) -> (Extras_View, Error) {
	out := Extras_View{}
	if len(raw) < size_of(Extras_Header) {
		return out, .Bad_Section
	}
	hdr: Extras_Header
	mem.copy(&hdr, raw_data(raw), size_of(Extras_Header))
	kc := u64(hdr.key_count)
	ic := u64(hdr.item_count)
	kb := u64(hdr.key_bytes_len)
	ib := u64(hdr.item_bytes_len)
	if kc > u64(dict.MAX_ENTRIES) || ic > u64(dict.MAX_ENTRIES) || kb > u64(dict.MAX_POOL_BYTES) || ib > u64(dict.MAX_POOL_BYTES) {
		return out, .Bad_Bounds
	}
	ko_bytes := (kc + 1) * 4
	ki_bytes := (kc + 1) * 4
	io_bytes := (ic + 1) * 4
	total := u64(size_of(Extras_Header)) + ko_bytes + ki_bytes + io_bytes + kb + ib
	if total != u64(len(raw)) {
		return out, .Bad_Section
	}
	pos := size_of(Extras_Header)
	out.key_offsets = slice.reinterpret([]u32, raw[pos:pos + int(ko_bytes)])
	pos += int(ko_bytes)
	out.key_items = slice.reinterpret([]u32, raw[pos:pos + int(ki_bytes)])
	pos += int(ki_bytes)
	out.item_offsets = slice.reinterpret([]u32, raw[pos:pos + int(io_bytes)])
	pos += int(io_bytes)
	out.key_bytes = raw[pos:pos + int(kb)]
	pos += int(kb)
	out.item_bytes = raw[pos:pos + int(ib)]
	return out, .None
}

@(private = "file")
parse_romaji :: proc(raw: []u8) -> (Romaji_View, Error) {
	out := Romaji_View{}
	if len(raw) < size_of(Romaji_Header) {
		return out, .Bad_Section
	}
	hdr: Romaji_Header
	mem.copy(&hdr, raw_data(raw), size_of(Romaji_Header))
	rc := u64(hdr.rule_count)
	sb := u64(hdr.str_bytes_len)
	if rc > u64(dict.MAX_ENTRIES) || sb > u64(dict.MAX_POOL_BYTES) {
		return out, .Bad_Bounds
	}
	entries_bytes := rc * u64(size_of(Romaji_Entry))
	total := u64(size_of(Romaji_Header)) + entries_bytes + sb
	if total != u64(len(raw)) {
		return out, .Bad_Section
	}
	pos := size_of(Romaji_Header)
	if rc > 0 {
		out.entries = slice.reinterpret([]Romaji_Entry, raw[pos:pos + int(entries_bytes)])
	}
	pos += int(entries_bytes)
	out.str_bytes = raw[pos:pos + int(sb)]
	return out, .None
}

// Parse and exhaustively validate v3 compact Connections payload (establishes VerifiedCompactConns).
parse_conn_compact :: proc(raw: []u8, pos_count: u32) -> (Conn_Compact_View, Error) {
	out := Conn_Compact_View{}
	if pos_count == 0 || pos_count > dict.MAX_POS_COUNT {
		return out, .Bad_Bounds
	}
	if len(raw) < size_of(Conn_Compact_Header) {
		return out, .Bad_Section
	}
	if uintptr(raw_data(raw)) % align_of(u64) != 0 {
		return out, .Bad_Alignment
	}
	hdr: Conn_Compact_Header
	mem.copy(&hdr, raw_data(raw), size_of(Conn_Compact_Header))
	if hdr.reserved != 0 {
		return out, .Bad_Section
	}
	expected_wpr := (pos_count + 63) / 64
	expected_cpr := (expected_wpr + 3) / 4
	if u32(hdr.words_per_row) != expected_wpr || u32(hdr.chunks_per_row) != expected_cpr {
		return out, .Bad_Section
	}
	pos_sq := u64(pos_count) * u64(pos_count)
	exc_count := u64(hdr.exc_count)
	if exc_count > pos_sq {
		return out, .Bad_Bounds
	}

	mask_bytes := u64(pos_count) * u64(expected_wpr) * 8
	bases_bytes := (u64(pos_count) + 1) * 4
	modes_bytes := u64(pos_count) * 2
	ranks_bytes := u64(pos_count) * u64(expected_cpr) * 2
	vals_bytes := exc_count * 2
	total := u64(size_of(Conn_Compact_Header)) + mask_bytes + bases_bytes + modes_bytes + ranks_bytes + vals_bytes
	if total != u64(len(raw)) {
		return out, .Bad_Section
	}

	pos := size_of(Conn_Compact_Header)
	out.words_per_row = u16(expected_wpr)
	out.chunks_per_row = u16(expected_cpr)
	out.mask = slice.reinterpret([]u64, raw[pos:pos + int(mask_bytes)])
	pos += int(mask_bytes)
	out.row_bases = slice.reinterpret([]u32, raw[pos:pos + int(bases_bytes)])
	pos += int(bases_bytes)
	out.row_modes = slice.reinterpret([]i16, raw[pos:pos + int(modes_bytes)])
	pos += int(modes_bytes)
	out.chunk_ranks = slice.reinterpret([]u16, raw[pos:pos + int(ranks_bytes)])
	pos += int(ranks_bytes)
	if exc_count > 0 {
		out.exc_vals = slice.reinterpret([]i16, raw[pos:pos + int(vals_bytes)])
	}
	if out.row_bases[0] != 0 || u64(out.row_bases[pos_count]) != exc_count {
		return Conn_Compact_View{}, .Bad_Section
	}

	// Verify every row's row_bases, chunk_ranks, and trailing mask bits against mask popcount.
	rem := pos_count & 63
	valid_last_mask := (u64(1) << rem) - 1 if rem != 0 else ~u64(0)
	running: u64 = 0
	for r in u32(0) ..< pos_count {
		if u64(out.row_bases[r]) != running {
			return Conn_Compact_View{}, .Bad_Bounds
		}
		row_ones: u32 = 0
		row_w := r * expected_wpr
		row_c := r * expected_cpr
		for wi in u32(0) ..< expected_wpr {
			if (wi & 3) == 0 {
				ch := wi >> 2
				if u32(out.chunk_ranks[row_c + ch]) != row_ones {
					return Conn_Compact_View{}, .Bad_Bounds
				}
			}
			w := out.mask[row_w + wi]
			if wi + 1 == expected_wpr && (w & ~valid_last_mask) != 0 {
				return Conn_Compact_View{}, .Bad_Section
			}
			row_ones += dict.popcount64(w)
		}
		running += u64(row_ones)
		if running > exc_count {
			return Conn_Compact_View{}, .Bad_Bounds
		}
	}
	if running != exc_count || u64(out.row_bases[pos_count]) != running {
		return Conn_Compact_View{}, .Bad_Bounds
	}
	return out, .None
}

// Parse and validate v3 compact Segmenter_Bits payload.
parse_seg_compact :: proc(raw: []u8, pos_count: u32) -> (Seg_Compact_View, Error) {
	out := Seg_Compact_View{}
	if pos_count == 0 || pos_count > dict.MAX_POS_COUNT {
		return out, .Bad_Bounds
	}
	if len(raw) < size_of(Seg_Compact_Header) {
		return out, .Bad_Section
	}
	if uintptr(raw_data(raw)) % align_of(u16) != 0 {
		return out, .Bad_Alignment
	}
	hdr: Seg_Compact_Header
	mem.copy(&hdr, raw_data(raw), size_of(Seg_Compact_Header))
	if hdr.reserved != 0 {
		return out, .Bad_Section
	}
	urows := u32(hdr.unique_rows)
	rbytes := u32(hdr.row_bytes)
	expected_rbytes := (pos_count + 7) / 8
	if urows == 0 || urows > pos_count || rbytes != expected_rbytes {
		return out, .Bad_Section
	}
	map_bytes := u64(pos_count) * 2
	bits_bytes := u64(urows) * u64(rbytes)
	total := u64(size_of(Seg_Compact_Header)) + map_bytes + bits_bytes
	if total != u64(len(raw)) {
		return out, .Bad_Section
	}
	pos := size_of(Seg_Compact_Header)
	out.unique_rows = u16(urows)
	out.row_bytes = u16(rbytes)
	out.row_map = slice.reinterpret([]u16, raw[pos:pos + int(map_bytes)])
	pos += int(map_bytes)
	out.unique_bits = raw[pos:pos + int(bits_bytes)]
	for r in u32(0) ..< pos_count {
		if u32(out.row_map[r]) >= urows {
			return Seg_Compact_View{}, .Bad_Bounds
		}
	}
	return out, .None
}

// Segmenter lookup: true iff a segment boundary is placed between `rid` and `lid`.
is_segment_boundary :: proc(v: View, rid: u16, lid: u16) -> bool {
	if u32(rid) >= v.pos_count || u32(lid) >= v.pos_count {
		return true
	}
	if v.compact_seg {
		ur := u32(v.seg_compact.row_map[rid])
		if ur >= u32(v.seg_compact.unique_rows) {
			return true
		}
		byte_idx := ur * u32(v.seg_compact.row_bytes) + (u32(lid) >> 3)
		return (v.seg_compact.unique_bits[byte_idx] & (u8(1) << (lid & 7))) != 0
	}
	bit_idx := u32(rid) * v.pos_count + u32(lid)
	return (v.segmenter_bits[bit_idx >> 3] & (u8(1) << (bit_idx & 7))) != 0
}

prefix_penalty :: proc(v: View, pos_id: u16) -> u16 {
	if u32(pos_id) >= v.pos_count {
		return 0
	}
	return v.penalties[u32(pos_id) * 2]
}

suffix_penalty :: proc(v: View, pos_id: u16) -> u16 {
	if u32(pos_id) >= v.pos_count {
		return 0
	}
	return v.penalties[u32(pos_id) * 2 + 1]
}

// Borrowed UTF-8 string of value `val_idx` (flat mock views).
value_string :: proc(v: View, val_idx: u32) -> (string, bool) {
	if int(val_idx) + 1 >= len(v.value_offsets) {
		return "", false
	}
	s := v.value_offsets[val_idx]
	e := v.value_offsets[val_idx + 1]
	if e < s || int(e) > len(v.value_bytes) {
		return "", false
	}
	return string(v.value_bytes[s:e]), true
}

// Borrowed encoded key bytes for `key_idx` (flat mock views).
key_bytes_of :: proc(v: View, key_idx: u32) -> ([]u8, bool) {
	if int(key_idx) + 1 >= len(v.key_offsets) {
		return nil, false
	}
	s := v.key_offsets[key_idx]
	e := v.key_offsets[key_idx + 1]
	if e < s || int(e) > len(v.key_bytes) {
		return nil, false
	}
	return v.key_bytes[s:e], true
}

// Find the key index owning `tok_idx` (both flat mock and v3 compact via verified core/dict.find_token_block).
key_of_token :: proc(v: View, tok_idx: u32) -> (u32, bool) {
	if !v.compact {
		if len(v.key_tokens) < 2 || int(tok_idx) >= len(v.tokens) {
			return 0, false
		}
		kc := u32(len(v.key_tokens) - 1)
		lo: u32 = 0
		hi: u32 = kc
		for lo < hi {
			mid := lo + (hi - lo) / 2
			if v.key_tokens[mid + 1] <= tok_idx {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		if lo >= kc {
			return 0, false
		}
		if tok_idx < v.key_tokens[lo] || tok_idx >= v.key_tokens[lo + 1] {
			return 0, false
		}
		return lo, true
	}

	if tok_idx >= v.tok_count_v2 || len(v.key_block_dir) < 2 {
		return 0, false
	}
	tb := dict.find_token_block(v.key_block_dir, tok_idx)
	if !tb.found || int(tb.idx) + 1 >= len(v.key_block_dir) {
		return 0, false
	}
	blk := tb.idx
	bs := int(v.key_block_dir[blk].byte_off)
	be := int(v.key_block_dir[blk + 1].byte_off)
	tok_cur := v.key_block_dir[blk].aux_base
	tok_end := v.key_block_dir[blk + 1].aux_base
	if tok_end < tok_cur || tok_end > v.tok_count_v2 {
		return 0, false
	}
	start_idx := blk * COMPACT_BLOCK_SIZE
	if start_idx >= v.key_count_v2 {
		return 0, false
	}
	blk_len := min(COMPACT_BLOCK_SIZE, v.key_count_v2 - start_idx)
	cur_buf: [MAX_COMPACT_STR_BYTES]u8
	cur_len := 0
	pos := bs
	for j in u32(0) ..< blk_len {
		nl, tc, np, dok := decode_block_entry(v.key_blocks, pos, be, j == 0, true, cur_buf[:], cur_len)
		if !dok || tc > tok_end - tok_cur {
			return 0, false
		}
		cur_len = nl
		pos = np
		if tok_idx >= tok_cur && tok_idx - tok_cur < tc {
			return start_idx + j, true
		}
		tok_cur += tc
	}
	return 0, false
}

// Binary search in a sorted Extras_View (Symbols or Single_Kanji) by encoded key.
lookup_extras :: proc(ev: Extras_View, encoded_key: []u8) -> (start: u32, count: u32, found: bool) {
	if len(ev.key_offsets) < 2 {
		return 0, 0, false
	}
	n := u32(len(ev.key_offsets) - 1)
	lo: u32 = 0
	hi: u32 = n
	for lo < hi {
		mid := lo + (hi - lo) / 2
		ks := ev.key_offsets[mid]
		ke := ev.key_offsets[mid + 1]
		if ke < ks || int(ke) > len(ev.key_bytes) {
			return 0, 0, false
		}
		cmp := bytes.compare(ev.key_bytes[ks:ke], encoded_key)
		if cmp < 0 {
			lo = mid + 1
		} else if cmp > 0 {
			hi = mid
		} else {
			is := ev.key_items[mid]
			ie := ev.key_items[mid + 1]
			if ie < is {
				return 0, 0, false
			}
			return is, ie - is, true
		}
	}
	return 0, 0, false
}

// Borrowed UTF-8 string for an item in an Extras_View.
extra_item :: proc(ev: Extras_View, item_idx: u32) -> (string, bool) {
	if int(item_idx) + 1 >= len(ev.item_offsets) {
		return "", false
	}
	s := ev.item_offsets[item_idx]
	e := ev.item_offsets[item_idx + 1]
	if e < s || int(e) > len(ev.item_bytes) {
		return "", false
	}
	return string(ev.item_bytes[s:e]), true
}

romaji_rule :: proc(rv: Romaji_View, idx: int) -> (input: string, output: string, carry: string, ok: bool) {
	if idx < 0 || idx >= len(rv.entries) {
		return "", "", "", false
	}
	e := rv.entries[idx]
	in_s := int(e.in_off)
	in_e := in_s + int(e.in_len)
	out_s := int(e.out_off)
	out_e := out_s + int(e.out_len)
	car_s := int(e.carry_off)
	car_e := car_s + int(e.carry_len)
	if in_e > len(rv.str_bytes) || out_e > len(rv.str_bytes) || car_e > len(rv.str_bytes) {
		return "", "", "", false
	}
	return string(rv.str_bytes[in_s:in_e]), string(rv.str_bytes[out_s:out_e]), string(rv.str_bytes[car_s:car_e]), true
}

pos_rule_name :: proc(pv: Pos_Rules_View, idx: int) -> (string, bool) {
	if idx < 0 || idx >= len(pv.entries) {
		return "", false
	}
	e := pv.entries[idx]
	s := int(e.name_off)
	end := s + int(e.name_len)
	if end > len(pv.name_bytes) {
		return "", false
	}
	return string(pv.name_bytes[s:end]), true
}

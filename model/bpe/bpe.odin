package bpe

import "core:encoding/json"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"

MAGIC :: [8]u8{'K', 'N', 'B', 'B', 'P', 'E', '0', '1'}
VERSION :: u32(1)
NO_TOKEN :: u32(0xFFFFFFFF)

Merge_Entry :: struct #packed {
	left:   u32,
	right:  u32,
	merged: u32,
	rank:   u32, // NO_TOKEN = empty slot
}

Header :: struct #packed {
	magic:           [8]u8,
	version:         u32,
	vocab_size:      u32,
	num_merges:      u32,
	unk_id:          u32,
	pad_id:          u32,
	bos_id:          u32,
	eos_id:          u32,
	merge_cap:       u32, // power of 2
	token_bytes_len: u32,
	byte_to_token:   [256]u32,
}

// Table borrows memory from a mapped konbu.weights section (zero allocations).
Table :: struct {
	hdr:           ^Header,
	merges:        []Merge_Entry,
	token_offsets: []u32,
	token_bytes:   []u8,
}

@(private = "file")
hash_pair :: proc(left, right: u32) -> u32 {
	h := left * 0x9E3779B1 ~ (right * 0x85EBCA77)
	h ~= h >> 16
	h *= 0x7FEB352D
	h ~= h >> 15
	return h
}

open_from_bytes :: proc(data: []u8) -> (Table, bool) {
	if len(data) < size_of(Header) {
		return Table{}, false
	}
	hdr := (^Header)(raw_data(data))
	if hdr.magic != MAGIC || hdr.version != VERSION {
		return Table{}, false
	}
	if hdr.vocab_size == 0 || hdr.vocab_size == NO_TOKEN || hdr.merge_cap == 0 || (hdr.merge_cap & (hdr.merge_cap - 1)) != 0 {
		return Table{}, false
	}
	if (hdr.unk_id != NO_TOKEN && hdr.unk_id >= hdr.vocab_size) || hdr.pad_id >= hdr.vocab_size ||
	   hdr.bos_id >= hdr.vocab_size || hdr.eos_id >= hdr.vocab_size {
		return Table{}, false
	}
	for b in 0 ..< 256 {
		tid := hdr.byte_to_token[b]
		if tid != NO_TOKEN && tid >= hdr.vocab_size {
			return Table{}, false
		}
	}

	merges_off := u64(size_of(Header))
	merges_bytes := u64(hdr.merge_cap) * u64(size_of(Merge_Entry))
	offsets_off := merges_off + merges_bytes
	offsets_count := u64(hdr.vocab_size) + 1
	offsets_bytes := offsets_count * u64(size_of(u32))
	bytes_off := offsets_off + offsets_bytes
	total_bytes := bytes_off + u64(hdr.token_bytes_len)
	if total_bytes > u64(len(data)) {
		return Table{}, false
	}
	if u64(hdr.merge_cap) > u64(max(int)) || offsets_count > u64(max(int)) {
		return Table{}, false
	}

	merges := mem.slice_ptr((^Merge_Entry)(raw_data(data[merges_off:])), int(hdr.merge_cap))
	for e in merges {
		if e.rank != NO_TOKEN {
			if e.left >= hdr.vocab_size || e.right >= hdr.vocab_size || e.merged >= hdr.vocab_size {
				return Table{}, false
			}
		}
	}
	offsets := mem.slice_ptr((^u32)(raw_data(data[offsets_off:])), int(offsets_count))
	tbytes := data[bytes_off : bytes_off + u64(hdr.token_bytes_len)]

	// Validate offsets are monotonic and within token_bytes.
	if offsets[0] != 0 || offsets[hdr.vocab_size] != hdr.token_bytes_len {
		return Table{}, false
	}
	for i in 0 ..< int(hdr.vocab_size) {
		if offsets[i] > offsets[i + 1] {
			return Table{}, false
		}
	}

	return Table{
		hdr           = hdr,
		merges        = merges,
		token_offsets = offsets,
		token_bytes   = tbytes,
	}, true
}

@(private = "file")
lookup_merge :: proc(t: ^Table, left, right: u32) -> (merged: u32, rank: u32, found: bool) {
	mask := t.hdr.merge_cap - 1
	idx := hash_pair(left, right) & mask
	for _ in 0 ..< int(t.hdr.merge_cap) {
		e := t.merges[idx]
		if e.rank == NO_TOKEN {
			return 0, NO_TOKEN, false
		}
		if e.left == left && e.right == right {
			return e.merged, e.rank, true
		}
		idx = (idx + 1) & mask
	}
	return 0, NO_TOKEN, false
}

// encode_char applies byte-level BPE inside a single UTF-8 character's bytes (1..4 bytes).
@(private = "file")
encode_char :: proc(t: ^Table, chunk: []u8, out: ^[4]u32) -> int {
	n := len(chunk)
	if n == 0 || n > 4 {
		return 0
	}
	ids: [4]u32
	for i in 0 ..< n {
		ids[i] = t.hdr.byte_to_token[chunk[i]]
	}
	for n > 1 {
		best_pos := -1
		best_rank := NO_TOKEN
		best_merged := u32(0)
		for i in 0 ..< n - 1 {
			if ids[i] == NO_TOKEN || ids[i + 1] == NO_TOKEN {
				continue
			}
			merged, rank, found := lookup_merge(t, ids[i], ids[i + 1])
			if found && rank < best_rank {
				best_rank = rank
				best_pos = i
				best_merged = merged
			}
		}
		if best_pos < 0 {
			break
		}
		ids[best_pos] = best_merged
		for i := best_pos + 1; i < n - 1; i += 1 {
			ids[i] = ids[i + 1]
		}
		n -= 1
	}
	out_n := 0
	for i in 0 ..< n {
		if ids[i] == NO_TOKEN {
			if t.hdr.unk_id != NO_TOKEN {
				out[out_n] = t.hdr.unk_id
				out_n += 1
			}
		} else {
			out[out_n] = ids[i]
			out_n += 1
		}
	}
	return out_n
}

// encode encodes UTF-8 text into token IDs in out (no heap allocations).
// Returns (count, true) on success, or (0, false) if out is too small.
encode :: proc(t: ^Table, text: string, out: []u32) -> (int, bool) {
	return encode_with_offsets(t, text, out, nil)
}

// encode_with_offsets encodes UTF-8 text and optionally records each token's starting
// byte offset in text into out_byte_offs (when non-nil).
encode_with_offsets :: proc(t: ^Table, text: string, out_ids: []u32, out_byte_offs: []i32) -> (int, bool) {
	raw := transmute([]u8)text
	pos := 0
	n_out := 0
	for pos < len(raw) {
		_, char_len := utf8.decode_rune(raw[pos:])
		if char_len <= 0 || pos + char_len > len(raw) {
			char_len = 1
		}
		if char_len > 4 {
			char_len = 1
		}
		tok_buf: [4]u32
		k := encode_char(t, raw[pos : pos + char_len], &tok_buf)
		if n_out + k > len(out_ids) {
			return 0, false
		}
		if out_byte_offs != nil && n_out + k > len(out_byte_offs) {
			return 0, false
		}
		for i in 0 ..< k {
			out_ids[n_out + i] = tok_buf[i]
			if out_byte_offs != nil {
				out_byte_offs[n_out + i] = i32(pos)
			}
		}
		n_out += k
		pos += char_len
	}
	return n_out, true
}

// token_piece returns the borrowed raw bytes for token id (empty for invalid/special).
token_piece :: proc(t: ^Table, id: u32) -> []u8 {
	if id >= t.hdr.vocab_size {
		return nil
	}
	s := t.token_offsets[id]
	e := t.token_offsets[id + 1]
	return t.token_bytes[s:e]
}

// gpt2_unicode_to_byte maps a GPT-2 byte-level BPE Unicode codepoint back to its byte value.
gpt2_unicode_to_byte :: proc(r: rune) -> (u8, bool) {
	if (r >= '!' && r <= '~') || (r >= 0x00A1 && r <= 0x00AC) || (r >= 0x00AE && r <= 0x00FF) {
		return u8(r), true
	}
	if r < 256 || r >= 324 {
		return 0, false
	}
	target := int(r) - 256
	n := 0
	for b in 0 ..< 256 {
		if (b >= '!' && b <= '~') || (b >= 0xA1 && b <= 0xAC) || (b >= 0xAE && b <= 0xFF) {
			continue
		}
		if n == target {
			return u8(b), true
		}
		n += 1
	}
	return 0, false
}

// gpt2_byte_to_unicode maps a byte 0..255 to its GPT-2 byte-level BPE Unicode codepoint.
gpt2_byte_to_unicode :: proc(b: u8) -> rune {
	if (b >= '!' && b <= '~') || (b >= 0xA1 && b <= 0xAC) || (b >= 0xAE && b <= 0xFF) {
		return rune(b)
	}
	n := 0
	for x in 0 ..< int(b) {
		if (x >= '!' && x <= '~') || (x >= 0xA1 && x <= 0xAC) || (x >= 0xAE && x <= 0xFF) {
			continue
		}
		n += 1
	}
	return rune(256 + n)
}

@(private = "file")
decode_gpt2_token :: proc(tok: string, buf: []u8) -> (int, bool) {
	n := 0
	for r in tok {
		b, ok := gpt2_unicode_to_byte(r)
		if !ok || n >= len(buf) {
			return 0, false
		}
		buf[n] = b
		n += 1
	}
	return n, true
}

// compile_to_bytes builds the binary compiled BPE table section.
// Caller owns the returned slice.
compile_to_bytes :: proc(
	vocab_pieces: [][]u8,
	special_ids: [4]u32, // unk, pad, bos, eos
	merges_left: []u32,
	merges_right: []u32,
	merges_out: []u32,
	allocator := context.allocator,
) -> ([]u8, bool) {
	vocab_size := len(vocab_pieces)
	num_merges := len(merges_left)
	if vocab_size == 0 || len(merges_right) != num_merges || len(merges_out) != num_merges {
		return nil, false
	}

	// Power-of-2 capacity with load factor <= 0.5.
	merge_cap: u32 = 16
	for int(merge_cap) < num_merges * 2 + 1 {
		merge_cap *= 2
	}

	token_bytes_len := u32(0)
	for piece in vocab_pieces {
		token_bytes_len += u32(len(piece))
	}

	merges_off := size_of(Header)
	merges_bytes := int(merge_cap) * size_of(Merge_Entry)
	offsets_off := merges_off + merges_bytes
	offsets_bytes := (vocab_size + 1) * size_of(u32)
	bytes_off := offsets_off + offsets_bytes
	total_bytes := bytes_off + int(token_bytes_len)

	out, alloc_err := make([]u8, total_bytes, allocator)
	if alloc_err != nil {
		return nil, false
	}
	published := false
	defer if !published {
		delete(out, allocator)
	}

	hdr := (^Header)(raw_data(out))
	hdr.magic = MAGIC
	hdr.version = VERSION
	hdr.vocab_size = u32(vocab_size)
	hdr.num_merges = u32(num_merges)
	hdr.unk_id = special_ids[0]
	hdr.pad_id = special_ids[1]
	hdr.bos_id = special_ids[2]
	hdr.eos_id = special_ids[3]
	hdr.merge_cap = merge_cap
	hdr.token_bytes_len = token_bytes_len
	for i in 0 ..< 256 {
		hdr.byte_to_token[i] = NO_TOKEN
	}

	merges := mem.slice_ptr((^Merge_Entry)(raw_data(out[merges_off:])), int(merge_cap))
	for i in 0 ..< int(merge_cap) {
		merges[i].rank = NO_TOKEN
	}

	mask := merge_cap - 1
	for r in 0 ..< num_merges {
		l := merges_left[r]
		ri := merges_right[r]
		m := merges_out[r]
		if l >= u32(vocab_size) || ri >= u32(vocab_size) || m >= u32(vocab_size) {
			return nil, false
		}
		idx := hash_pair(l, ri) & mask
		placed := false
		for _ in 0 ..< int(merge_cap) {
			if merges[idx].rank == NO_TOKEN {
				merges[idx] = Merge_Entry{left = l, right = ri, merged = m, rank = u32(r)}
				placed = true
				break
			}
			if merges[idx].left == l && merges[idx].right == ri {
				// Keep first (highest priority) merge if duplicated.
				placed = true
				break
			}
			idx = (idx + 1) & mask
		}
		if !placed {
			return nil, false
		}
	}

	offsets := mem.slice_ptr((^u32)(raw_data(out[offsets_off:])), vocab_size + 1)
	tbytes := out[bytes_off:]
	cursor := u32(0)
	for id in 0 ..< vocab_size {
		offsets[id] = cursor
		piece := vocab_pieces[id]
		is_special := u32(id) == special_ids[0] || u32(id) == special_ids[1] ||
			u32(id) == special_ids[2] || u32(id) == special_ids[3]
		if !is_special && len(piece) == 1 {
			hdr.byte_to_token[piece[0]] = u32(id)
		}
		if len(piece) > 0 {
			copy(tbytes[cursor : cursor + u32(len(piece))], piece)
			cursor += u32(len(piece))
		}
	}
	offsets[vocab_size] = cursor

	published = true
	return out, true
}

// parse_gpt2_files parses HuggingFace vocab.json + merges.txt and compiles them into
// the binary BPE section format. Validates expected special token IDs.
parse_gpt2_files :: proc(
	vocab_json: []u8,
	merges_txt: []u8,
	expected_vocab_size: int,
	allocator := context.allocator,
) -> ([]u8, bool) {
	val, jerr := json.parse(vocab_json, .JSON, true, allocator)
	if jerr != .None {
		return nil, false
	}
	defer json.destroy_value(val, allocator)

	obj, is_obj := val.(json.Object)
	if !is_obj || len(obj) != expected_vocab_size {
		return nil, false
	}

	// Verify expected special tokens.
	special_names := [4]string{"[UNK]", "[PAD]", "<s>", "</s>"}
	special_ids := [4]u32{0, 1, 2, 3}
	for sname, idx in special_names {
		sv, ok := obj[sname]
		if !ok {
			return nil, false
		}
		id_val, is_i64 := sv.(json.Integer)
		if !is_i64 || u32(id_val) != special_ids[idx] {
			return nil, false
		}
	}

	pieces, p_err := make([][]u8, expected_vocab_size, allocator)
	if p_err != nil {
		return nil, false
	}
	defer {
		for p in pieces {
			if p != nil {
				delete(p, allocator)
			}
		}
		delete(pieces, allocator)
	}

	seen, s_err := make([]bool, expected_vocab_size, allocator)
	if s_err != nil {
		return nil, false
	}
	defer delete(seen, allocator)

	// Map GPT-2 token string -> token id for merge lookup.
	str_to_id := make(map[string]u32, expected_vocab_size, allocator)
	defer delete(str_to_id)

	dec_buf: [64]u8
	for tok_str, v in obj {
		id_i64, is_int := v.(json.Integer)
		if !is_int || id_i64 < 0 || int(id_i64) >= expected_vocab_size {
			return nil, false
		}
		id := u32(id_i64)
		if seen[id] {
			return nil, false
		}
		seen[id] = true
		str_to_id[tok_str] = id

		if id < 4 {
			pieces[id] = nil
			continue
		}
		n, dec_ok := decode_gpt2_token(tok_str, dec_buf[:])
		if !dec_ok || n == 0 {
			return nil, false
		}
		buf, b_err := make([]u8, n, allocator)
		if b_err != nil {
			return nil, false
		}
		copy(buf, dec_buf[:n])
		pieces[id] = buf
	}

	for id in 0 ..< expected_vocab_size {
		if !seen[id] {
			return nil, false
		}
	}

	merges_left := make([dynamic]u32, 0, expected_vocab_size, allocator)
	merges_right := make([dynamic]u32, 0, expected_vocab_size, allocator)
	merges_out := make([dynamic]u32, 0, expected_vocab_size, allocator)
	defer {
		delete(merges_left)
		delete(merges_right)
		delete(merges_out)
	}

	merges_str := string(merges_txt)
	joined_builder := strings.builder_make(0, 32, allocator)
	defer strings.builder_destroy(&joined_builder)

	for line_raw in strings.split_lines_iterator(&merges_str) {
		line := strings.trim_space(line_raw)
		if len(line) == 0 || strings.has_prefix(line, "#") {
			continue
		}
		sp := strings.index_byte(line, ' ')
		if sp <= 0 || sp + 1 >= len(line) {
			return nil, false
		}
		a := line[:sp]
		b := line[sp + 1:]
		lid, ok_l := str_to_id[a]
		rid, ok_r := str_to_id[b]
		if !ok_l || !ok_r {
			return nil, false
		}
		strings.builder_reset(&joined_builder)
		strings.write_string(&joined_builder, a)
		strings.write_string(&joined_builder, b)
		mid, ok_m := str_to_id[strings.to_string(joined_builder)]
		if !ok_m {
			return nil, false
		}
		append(&merges_left, lid)
		append(&merges_right, rid)
		append(&merges_out, mid)
	}

	return compile_to_bytes(pieces, special_ids, merges_left[:], merges_right[:], merges_out[:], allocator)
}

// parse_tokenizer_json parses a HuggingFace tokenizer.json (ByteLevel BPE, such as
// nagamochi-v1-stage2) and compiles it into the same binary BPE table section as
// parse_gpt2_files. Validates expected special token IDs in both model.vocab and
// added_tokens.
parse_tokenizer_json :: proc(
	tokenizer_json: []u8,
	expected_vocab_size: int,
	allocator := context.allocator,
) -> ([]u8, bool) {
	val, jerr := json.parse(tokenizer_json, .JSON, true, allocator)
	if jerr != .None {
		return nil, false
	}
	defer json.destroy_value(val, allocator)

	root, is_root := val.(json.Object)
	if !is_root {
		return nil, false
	}
	model_v, has_model := root["model"]
	model_obj, is_model := model_v.(json.Object)
	if !has_model || !is_model {
		return nil, false
	}
	if mtype_v, has_type := model_obj["type"]; has_type {
		mtype, is_str := mtype_v.(json.String)
		if !is_str || mtype != "BPE" {
			return nil, false
		}
	}

	vocab_v, has_vocab := model_obj["vocab"]
	obj, is_obj := vocab_v.(json.Object)
	if !has_vocab || !is_obj || len(obj) != expected_vocab_size {
		return nil, false
	}

	merges_v, has_merges := model_obj["merges"]
	merges_arr, is_marr := merges_v.(json.Array)
	if !has_merges || !is_marr {
		return nil, false
	}

	// Verify expected special tokens in model.vocab.
	special_names := [4]string{"[UNK]", "[PAD]", "<s>", "</s>"}
	special_ids := [4]u32{0, 1, 2, 3}
	for sname, idx in special_names {
		sv, ok := obj[sname]
		if !ok {
			return nil, false
		}
		id_val, is_i64 := sv.(json.Integer)
		if !is_i64 || u32(id_val) != special_ids[idx] {
			return nil, false
		}
	}

	// Also verify added_tokens agrees with special token IDs when present.
	if added_v, has_added := root["added_tokens"]; has_added {
		if added_arr, is_aarr := added_v.(json.Array); is_aarr {
			for item in added_arr {
				aobj, is_aobj := item.(json.Object)
				if !is_aobj {
					continue
				}
				content, ok_c := aobj["content"].(json.String)
				aid, ok_id := aobj["id"].(json.Integer)
				if !ok_c || !ok_id {
					return nil, false
				}
				for sname, idx in special_names {
					if content == sname && (aid < 0 || u32(aid) != special_ids[idx]) {
						return nil, false
					}
				}
			}
		}
	}

	pieces, p_err := make([][]u8, expected_vocab_size, allocator)
	if p_err != nil {
		return nil, false
	}
	defer {
		for p in pieces {
			if p != nil {
				delete(p, allocator)
			}
		}
		delete(pieces, allocator)
	}

	seen, s_err := make([]bool, expected_vocab_size, allocator)
	if s_err != nil {
		return nil, false
	}
	defer delete(seen, allocator)

	str_to_id := make(map[string]u32, expected_vocab_size, allocator)
	defer delete(str_to_id)

	dec_buf: [64]u8
	for tok_str, v in obj {
		id_i64, is_int := v.(json.Integer)
		if !is_int || id_i64 < 0 || int(id_i64) >= expected_vocab_size {
			return nil, false
		}
		id := u32(id_i64)
		if seen[id] {
			return nil, false
		}
		seen[id] = true
		str_to_id[tok_str] = id

		if id < 4 {
			pieces[id] = nil
			continue
		}
		n, dec_ok := decode_gpt2_token(tok_str, dec_buf[:])
		if !dec_ok || n == 0 {
			return nil, false
		}
		buf, b_err := make([]u8, n, allocator)
		if b_err != nil {
			return nil, false
		}
		copy(buf, dec_buf[:n])
		pieces[id] = buf
	}

	for id in 0 ..< expected_vocab_size {
		if !seen[id] {
			return nil, false
		}
	}

	merges_left := make([dynamic]u32, 0, len(merges_arr), allocator)
	merges_right := make([dynamic]u32, 0, len(merges_arr), allocator)
	merges_out := make([dynamic]u32, 0, len(merges_arr), allocator)
	defer {
		delete(merges_left)
		delete(merges_right)
		delete(merges_out)
	}

	joined_builder := strings.builder_make(0, 32, allocator)
	defer strings.builder_destroy(&joined_builder)

	for m_item in merges_arr {
		a, b: string
		if pair_arr, is_pair := m_item.(json.Array); is_pair {
			if len(pair_arr) != 2 {
				return nil, false
			}
			sa, ok_a := pair_arr[0].(json.String)
			sb, ok_b := pair_arr[1].(json.String)
			if !ok_a || !ok_b {
				return nil, false
			}
			a = sa
			b = sb
		} else if pair_str, is_pstr := m_item.(json.String); is_pstr {
			sp := strings.index_byte(pair_str, ' ')
			if sp <= 0 || sp + 1 >= len(pair_str) {
				return nil, false
			}
			a = pair_str[:sp]
			b = pair_str[sp + 1:]
		} else {
			return nil, false
		}

		lid, ok_l := str_to_id[a]
		rid, ok_r := str_to_id[b]
		if !ok_l || !ok_r {
			return nil, false
		}
		strings.builder_reset(&joined_builder)
		strings.write_string(&joined_builder, a)
		strings.write_string(&joined_builder, b)
		mid, ok_m := str_to_id[strings.to_string(joined_builder)]
		if !ok_m {
			return nil, false
		}
		append(&merges_left, lid)
		append(&merges_right, rid)
		append(&merges_out, mid)
	}

	// Respect model.unk_token: null/absent drops unknown bytes (matching HF tokenizers);
	// a string maps unknown bytes to that token's ID.
	compile_special_ids := special_ids
	if unk_v, has_unk := model_obj["unk_token"]; has_unk {
		if unk_str, is_ustr := unk_v.(json.String); is_ustr {
			uid, ok_u := str_to_id[unk_str]
			if !ok_u {
				return nil, false
			}
			compile_special_ids[0] = uid
		} else {
			compile_special_ids[0] = NO_TOKEN
		}
	}

	return compile_to_bytes(pieces, compile_special_ids, merges_left[:], merges_right[:], merges_out[:], allocator)
}

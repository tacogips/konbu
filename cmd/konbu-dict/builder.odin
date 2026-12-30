package konbu_dict

import "core:bytes"
import "core:crypto/sha2"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "konbu:core/dict"
import "konbu:dictfile"

Raw_Entry :: struct {
	key_off: u32,
	key_len: u32,
	val_off: u32,
	val_len: u32,
	lid:     u16,
	rid:     u16,
	cost:    u16,
}

Rule_Seg :: struct {
	l_all: bool,
	r_all: bool,
	l_pat: Pattern,
	r_pat: Pattern,
	val:   bool,
}

Rule_Boundary :: struct {
	pat:  Pattern,
	cost: u16,
}

Rule_Pos :: struct {
	name: string,
	pat:  Pattern,
}

Build_Stats :: struct {
	pos_count:      u32,
	key_count:      u32,
	value_count:    u32,
	token_count:    u32,
	symbol_keys:    u32,
	symbol_items:   u32,
	kanji_keys:     u32,
	kanji_items:    u32,
	romaji_rules:   u32,
	file_size:      u64,
	source_sha256:  [32]u8,
}

resolve_data_root :: proc(src_dir: string) -> (string, bool) {
	candidates := [3]string{
		filepath.join({src_dir, "src", "data"}, context.allocator) or_else "",
		filepath.join({src_dir, "data"}, context.allocator) or_else "",
		strings.clone(src_dir, context.allocator) or_else "",
	}
	found_idx := -1
	for i in 0 ..< len(candidates) {
		if len(candidates[i]) == 0 do continue
		probe, err := filepath.join({candidates[i], "dictionary_oss", "id.def"}, context.allocator)
		if err != nil do continue
		exists := os.is_file(probe)
		delete(probe)
		if exists {
			found_idx = i
			break
		}
	}
	res := ""
	for i in 0 ..< len(candidates) {
		if i == found_idx {
			res = candidates[i]
		} else if len(candidates[i]) > 0 {
			delete(candidates[i])
		}
	}
	return res, found_idx >= 0
}

@(private = "file")
read_file_and_hash :: proc(path: string, h: ^sha2.Context_256) -> ([]u8, bool) {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		return nil, false
	}
	if h != nil {
		sha2.update(h, data)
		sep := [1]u8{0}
		sha2.update(h, sep[:])
	}
	return data, true
}

@(private = "file")
trim_cr :: proc(s: string) -> string {
	if len(s) > 0 && s[len(s) - 1] == '\r' {
		return s[:len(s) - 1]
	}
	return s
}

split_ws :: proc(line: string, out: []string) -> int {
	n := 0
	i := 0
	for i < len(line) && n < len(out) {
		for i < len(line) && (line[i] == ' ' || line[i] == '\t' || line[i] == '\r') {
			i += 1
		}
		if i >= len(line) do break
		start := i
		for i < len(line) && line[i] != ' ' && line[i] != '\t' && line[i] != '\r' {
			i += 1
		}
		out[n] = line[start:i]
		n += 1
	}
	return n
}

parse_id_def :: proc(text: string) -> ([]string, bool) {
	features := make([dynamic]string)
	ok := false
	defer if !ok {
		delete(features)
	}
	expected_id := 0
	rem := text
	for line in strings.split_lines_iterator(&rem) {
		l := strings.trim_space(line)
		if len(l) == 0 || l[0] == '#' {
			continue
		}
		fields: [4]string
		nf := split_ws(l, fields[:])
		if nf < 2 {
			return nil, false
		}
		id, iok := strconv.parse_int(fields[0], 10)
		if !iok || id != expected_id || id >= int(dict.MAX_POS_COUNT) {
			return nil, false
		}
		_, aerr := append(&features, fields[1])
		if aerr != nil do return nil, false
		expected_id += 1
	}
	if len(features) == 0 {
		return nil, false
	}
	res := make([]string, len(features))
	copy(res, features[:])
	delete(features)
	ok = true
	return res, true
}

parse_connections :: proc(text: string, pos_count: u32) -> ([]i16, bool) {
	expected := int(pos_count) * int(pos_count)
	conns := make([]i16, expected)
	ok := false
	defer if !ok {
		delete(conns)
	}
	rem := text
	first_line := true
	idx := 0
	for line in strings.split_lines_iterator(&rem) {
		l := strings.trim_space(line)
		if len(l) == 0 {
			continue
		}
		val, vok := strconv.parse_int(l, 10)
		if !vok {
			return nil, false
		}
		if first_line {
			first_line = false
			if val != int(pos_count) {
				return nil, false
			}
			continue
		}
		if idx >= expected {
			return nil, false
		}
		if val < 0 || val > int(dict.MAX_COST) {
			return nil, false
		}
		conns[idx] = i16(val)
		idx += 1
	}
	if first_line || idx != expected {
		return nil, false
	}
	ok = true
	return conns, true
}

compile_connections_compact :: proc(connections: []i16, pos_count: u32) -> ([]u8, u32, bool) {
	if pos_count == 0 || pos_count > dict.MAX_POS_COUNT {
		return nil, 0, false
	}
	pc := int(pos_count)
	if len(connections) != pc * pc {
		return nil, 0, false
	}
	wpr := (pos_count + 63) / 64
	cpr := (wpr + 3) / 4

	mask := make([]u64, pc * int(wpr))
	defer delete(mask)
	row_bases := make([]u32, pc + 1)
	defer delete(row_bases)
	row_modes := make([]i16, pc)
	defer delete(row_modes)
	chunk_ranks := make([]u16, pc * int(cpr))
	defer delete(chunk_ranks)
	exc_vals := make([dynamic]i16, 0, pc * 64)
	defer delete(exc_vals)
	row_tmp := make([]i16, pc)
	defer delete(row_tmp)

	for r in 0 ..< pc {
		row := connections[r * pc:(r + 1) * pc]
		copy(row_tmp, row)
		slice.sort(row_tmp)

		best_val := row_tmp[0]
		best_cnt := 1
		cur_val := row_tmp[0]
		cur_cnt := 1
		for i in 1 ..< pc {
			if row_tmp[i] == cur_val {
				cur_cnt += 1
			} else {
				if cur_cnt > best_cnt {
					best_cnt = cur_cnt
					best_val = cur_val
				}
				cur_val = row_tmp[i]
				cur_cnt = 1
			}
		}
		if cur_cnt > best_cnt {
			best_val = cur_val
		}
		row_modes[r] = best_val
		row_bases[r] = u32(len(exc_vals))

		row_w := r * int(wpr)
		for c in 0 ..< pc {
			v := row[c]
			if v != best_val {
				mask[row_w + (c >> 6)] |= (u64(1) << u32(c & 63))
				if _, aerr := append(&exc_vals, v); aerr != nil {
					return nil, 0, false
				}
			}
		}

		row_ones: u32 = 0
		for wi in u32(0) ..< wpr {
			if (wi & 3) == 0 {
				chunk_ranks[r * int(cpr) + int(wi >> 2)] = u16(row_ones)
			}
			row_ones += dict.popcount64(mask[row_w + int(wi)])
		}
	}
	exc_count := u32(len(exc_vals))
	row_bases[pc] = exc_count

	hdr := dictfile.Conn_Compact_Header{
		words_per_row  = u16le(wpr),
		chunks_per_row = u16le(cpr),
		exc_count      = u32le(exc_count),
		reserved       = 0,
	}
	mask_bytes := len(mask) * size_of(u64)
	bases_bytes := len(row_bases) * size_of(u32)
	modes_bytes := len(row_modes) * size_of(i16)
	ranks_bytes := len(chunk_ranks) * size_of(u16)
	vals_bytes := len(exc_vals) * size_of(i16)
	total := size_of(dictfile.Conn_Compact_Header) + mask_bytes + bases_bytes + modes_bytes + ranks_bytes + vals_bytes
	buf := make([]u8, total)
	pos := 0
	mem.copy(&buf[pos], &hdr, size_of(dictfile.Conn_Compact_Header))
	pos += size_of(dictfile.Conn_Compact_Header)
	if mask_bytes > 0 {
		copy(buf[pos:pos + mask_bytes], slice.to_bytes(mask))
		pos += mask_bytes
	}
	if bases_bytes > 0 {
		copy(buf[pos:pos + bases_bytes], slice.to_bytes(row_bases))
		pos += bases_bytes
	}
	if modes_bytes > 0 {
		copy(buf[pos:pos + modes_bytes], slice.to_bytes(row_modes))
		pos += modes_bytes
	}
	if ranks_bytes > 0 {
		copy(buf[pos:pos + ranks_bytes], slice.to_bytes(chunk_ranks))
		pos += ranks_bytes
	}
	if vals_bytes > 0 {
		copy(buf[pos:pos + vals_bytes], slice.to_bytes(exc_vals[:]))
		pos += vals_bytes
	}
	return buf, exc_count, true
}

compile_segmenter_compact :: proc(segmenter_bits: []u8, pos_count: u32) -> ([]u8, u32, bool) {
	if pos_count == 0 || pos_count > dict.MAX_POS_COUNT {
		return nil, 0, false
	}
	pc := int(pos_count)
	rbytes := int((pos_count + 7) / 8)
	row_map := make([]u16, pc)
	defer delete(row_map)
	unique_rows := make([dynamic][]u8, 0, 64)
	defer {
		for ur in unique_rows {
			delete(ur)
		}
		delete(unique_rows)
	}
	row_set := make(map[string]u16)
	defer delete(row_set)
	cur_row := make([]u8, rbytes)
	defer delete(cur_row)

	for r in 0 ..< pc {
		mem.zero_slice(cur_row)
		for c in 0 ..< pc {
			bit_idx := r * pc + c
			if (segmenter_bits[bit_idx >> 3] & (u8(1) << u32(bit_idx & 7))) != 0 {
				cur_row[c >> 3] |= (u8(1) << u32(c & 7))
			}
		}
		if existing, has := row_set[string(cur_row)]; has {
			row_map[r] = existing
		} else {
			uid := u16(len(unique_rows))
			owned := make([]u8, rbytes)
			copy(owned, cur_row)
			if _, aerr := append(&unique_rows, owned); aerr != nil {
				delete(owned)
				return nil, 0, false
			}
			row_set[string(owned)] = uid
			row_map[r] = uid
		}
	}

	urows := u32(len(unique_rows))
	hdr := dictfile.Seg_Compact_Header{
		unique_rows = u16le(urows),
		row_bytes   = u16le(rbytes),
		reserved    = 0,
	}
	map_bytes := pc * size_of(u16)
	bits_bytes := int(urows) * rbytes
	total := size_of(dictfile.Seg_Compact_Header) + map_bytes + bits_bytes
	buf := make([]u8, total)
	pos := 0
	mem.copy(&buf[pos], &hdr, size_of(dictfile.Seg_Compact_Header))
	pos += size_of(dictfile.Seg_Compact_Header)
	if map_bytes > 0 {
		copy(buf[pos:pos + map_bytes], slice.to_bytes(row_map))
		pos += map_bytes
	}
	for ur in unique_rows {
		copy(buf[pos:pos + rbytes], ur)
		pos += rbytes
	}
	return buf, urows, true
}

compile_segmenter :: proc(text: string, features: []string) -> ([]u8, bool) {
	pos_count := len(features)
	rules := make([dynamic]Rule_Seg)
	defer {
		for &r in rules {
			if !r.l_all do pattern_destroy(&r.l_pat)
			if !r.r_all do pattern_destroy(&r.r_pat)
		}
		delete(rules)
	}

	rem := text
	for line in strings.split_lines_iterator(&rem) {
		l := strings.trim_space(line)
		if len(l) == 0 || l[0] == '#' {
			continue
		}
		fields: [4]string
		nf := split_ws(l, fields[:])
		if nf != 3 {
			return nil, false
		}
		rule := Rule_Seg{}
		if fields[0] == "*" {
			rule.l_all = true
		} else {
			lp, lok := pattern_compile(fields[0], false)
			if !lok do return nil, false
			rule.l_pat = lp
		}
		if fields[1] == "*" {
			rule.r_all = true
		} else {
			rp, rok := pattern_compile(fields[1], false)
			if !rok {
				if !rule.l_all do pattern_destroy(&rule.l_pat)
				return nil, false
			}
			rule.r_pat = rp
		}
		if fields[2] == "true" || fields[2] == "TRUE" {
			rule.val = true
		} else if fields[2] == "false" || fields[2] == "FALSE" {
			rule.val = false
		} else {
			if !rule.l_all do pattern_destroy(&rule.l_pat)
			if !rule.r_all do pattern_destroy(&rule.r_pat)
			return nil, false
		}
		_, aerr := append(&rules, rule)
		if aerr != nil {
			if !rule.l_all do pattern_destroy(&rule.l_pat)
			if !rule.r_all do pattern_destroy(&rule.r_pat)
			return nil, false
		}
	}

	// Precompute per-rule left/right match masks.
	n_rules := len(rules)
	words := (pos_count + 63) / 64
	row_bits := make([]u64, pos_count * words)
	defer delete(row_bits)

	// Default is true (1) for every pair.
	for i in 0 ..< len(row_bits) {
		row_bits[i] = ~u64(0)
	}

	l_matches := make([]bool, pos_count)
	defer delete(l_matches)
	r_mask := make([]u64, words)
	defer delete(r_mask)

	// Apply rules in reverse order so earlier rules overwrite later rules (first match wins).
	for ri := n_rules - 1; ri >= 0; ri -= 1 {
		r := &rules[ri]
		for w in 0 ..< words {
			r_mask[w] = 0
		}
		any_r := false
		for lid in 0 ..< pos_count {
			matched := r.r_all || pattern_match(&r.r_pat, features[lid])
			if matched {
				r_mask[lid >> 6] |= (u64(1) << u64(lid & 63))
				any_r = true
			}
		}
		if !any_r do continue

		for rid in 0 ..< pos_count {
			l_matches[rid] = r.l_all || pattern_match(&r.l_pat, features[rid])
		}

		for rid in 0 ..< pos_count {
			if !l_matches[rid] do continue
			row_off := rid * words
			if r.val {
				for w in 0 ..< words {
					row_bits[row_off + w] |= r_mask[w]
				}
			} else {
				for w in 0 ..< words {
					row_bits[row_off + w] &= ~r_mask[w]
				}
			}
		}
	}

	// BOS/EOS rule: rid == 0 || lid == 0 => true.
	for w in 0 ..< words {
		row_bits[w] = ~u64(0)
	}
	for rid in 0 ..< pos_count {
		row_bits[rid * words] |= 1
	}

	// Pack into contiguous bitset indexed by rid * pos_count + lid.
	total_bits := pos_count * pos_count
	out := make([]u8, (total_bits + 7) / 8)
	for rid in 0 ..< pos_count {
		row_off := rid * words
		base := rid * pos_count
		for lid in 0 ..< pos_count {
			if (row_bits[row_off + (lid >> 6)] & (u64(1) << u64(lid & 63))) != 0 {
				bit_idx := base + lid
				out[bit_idx >> 3] |= (u8(1) << u8(bit_idx & 7))
			}
		}
	}
	return out, true
}

compile_boundary :: proc(text: string, features: []string) -> ([]u16, bool) {
	prefix_rules := make([dynamic]Rule_Boundary)
	suffix_rules := make([dynamic]Rule_Boundary)
	defer {
		for &r in prefix_rules do pattern_destroy(&r.pat)
		for &r in suffix_rules do pattern_destroy(&r.pat)
		delete(prefix_rules)
		delete(suffix_rules)
	}

	rem := text
	for line in strings.split_lines_iterator(&rem) {
		l := strings.trim_space(line)
		if len(l) == 0 || l[0] == '#' {
			continue
		}
		fields: [4]string
		nf := split_ws(l, fields[:])
		if nf != 3 {
			return nil, false
		}
		cost_i, cok := strconv.parse_int(fields[2], 10)
		if !cok || cost_i < 0 || cost_i > int(dictfile.MAX_PENALTY) {
			return nil, false
		}
		req_boundary := !strings.has_suffix(fields[1], ",")
		pat, pok := pattern_compile(fields[1], req_boundary)
		if !pok do return nil, false

		if fields[0] == "PREFIX" {
			_, aerr := append(&prefix_rules, Rule_Boundary{pat = pat, cost = u16(cost_i)})
			if aerr != nil {
				pattern_destroy(&pat)
				return nil, false
			}
		} else if fields[0] == "SUFFIX" {
			_, aerr := append(&suffix_rules, Rule_Boundary{pat = pat, cost = u16(cost_i)})
			if aerr != nil {
				pattern_destroy(&pat)
				return nil, false
			}
		} else {
			pattern_destroy(&pat)
			return nil, false
		}
	}

	pos_count := len(features)
	out := make([]u16, pos_count * 2)
	for id in 0 ..< pos_count {
		feat := features[id]
		for &r in prefix_rules {
			if pattern_match(&r.pat, feat) {
				out[id * 2] = r.cost
				break
			}
		}
		for &r in suffix_rules {
			if pattern_match(&r.pat, feat) {
				out[id * 2 + 1] = r.cost
				break
			}
		}
	}
	return out, true
}

compile_pos_matcher :: proc(text: string, features: []string) -> ([]u64, []u8, bool) {
	rules := make([dynamic]Rule_Pos)
	defer {
		for &r in rules do pattern_destroy(&r.pat)
		delete(rules)
	}

	rem := text
	for line in strings.split_lines_iterator(&rem) {
		l := strings.trim_space(line)
		if len(l) == 0 || l[0] == '#' {
			continue
		}
		fields: [4]string
		nf := split_ws(l, fields[:])
		if nf != 2 {
			return nil, nil, false
		}
		if len(rules) >= 64 {
			return nil, nil, false
		}
		pat, pok := pattern_compile(fields[1], false)
		if !pok do return nil, nil, false
		_, aerr := append(&rules, Rule_Pos{name = fields[0], pat = pat})
		if aerr != nil {
			pattern_destroy(&pat)
			return nil, nil, false
		}
	}

	pos_count := len(features)
	classes := make([]u64, pos_count)
	ok := false
	defer if !ok {
		delete(classes)
	}

	entries := make([]dictfile.Pos_Rule_Entry, len(rules))
	defer delete(entries)
	name_buf := make([dynamic]u8)
	defer delete(name_buf)

	for ri in 0 ..< len(rules) {
		r := &rules[ri]
		first_id := u16(0)
		found_first := false
		bit := u64(1) << u64(ri)
		for id in 0 ..< pos_count {
			if pattern_match(&r.pat, features[id]) {
				classes[id] |= bit
				if !found_first {
					first_id = u16(id)
					found_first = true
				}
			}
		}
		off := u32(len(name_buf))
		_, aerr := append(&name_buf, ..transmute([]u8)r.name)
		if aerr != nil do return nil, nil, false
		entries[ri] = dictfile.Pos_Rule_Entry{
			name_off = u32le(off),
			name_len = u16le(len(r.name)),
			first_id = u16le(first_id),
		}
	}

	total_len := size_of(dictfile.Pos_Rules_Header) + len(entries) * size_of(dictfile.Pos_Rule_Entry) + len(name_buf)
	raw := make([]u8, total_len)
	hdr := dictfile.Pos_Rules_Header{
		rule_count     = u32le(len(entries)),
		name_bytes_len = u32le(len(name_buf)),
	}
	mem.copy(raw_data(raw), &hdr, size_of(dictfile.Pos_Rules_Header))
	pos := size_of(dictfile.Pos_Rules_Header)
	if len(entries) > 0 {
		eb := slice.to_bytes(entries)
		copy(raw[pos:pos + len(eb)], eb)
		pos += len(eb)
	}
	if len(name_buf) > 0 {
		copy(raw[pos:pos + len(name_buf)], name_buf[:])
	}
	ok = true
	return classes, raw, true
}

@(private = "file")
Extras_Group :: struct {
	enc_key: []u8,
	items:   [dynamic]string,
}

@(private = "file")
serialize_extras :: proc(groups: []Extras_Group) -> ([]u8, u32, u32, bool) {
	// Sort groups lexicographically by encoded key bytes.
	slice.sort_by(groups, proc(a, b: Extras_Group) -> bool {
		return bytes.compare(a.enc_key, b.enc_key) < 0
	})

	kc := len(groups)
	key_offsets := make([]u32le, kc + 1)
	defer delete(key_offsets)
	key_items := make([]u32le, kc + 1)
	defer delete(key_items)

	total_items := 0
	total_key_bytes := 0
	total_item_bytes := 0
	for g in groups {
		total_key_bytes += len(g.enc_key)
		total_items += len(g.items)
		for it in g.items {
			total_item_bytes += len(it)
		}
	}

	item_offsets := make([]u32le, total_items + 1)
	defer delete(item_offsets)
	key_bytes := make([]u8, total_key_bytes)
	defer delete(key_bytes)
	item_bytes := make([]u8, total_item_bytes)
	defer delete(item_bytes)

	kb_pos := 0
	ib_pos := 0
	it_pos := 0
	for g, gi in groups {
		key_offsets[gi] = u32le(kb_pos)
		copy(key_bytes[kb_pos:kb_pos + len(g.enc_key)], g.enc_key)
		kb_pos += len(g.enc_key)

		key_items[gi] = u32le(it_pos)
		for it in g.items {
			item_offsets[it_pos] = u32le(ib_pos)
			copy(item_bytes[ib_pos:ib_pos + len(it)], transmute([]u8)it)
			ib_pos += len(it)
			it_pos += 1
		}
	}
	key_offsets[kc] = u32le(kb_pos)
	key_items[kc] = u32le(it_pos)
	item_offsets[total_items] = u32le(ib_pos)

	hdr := dictfile.Extras_Header{
		key_count      = u32le(kc),
		item_count     = u32le(total_items),
		key_bytes_len  = u32le(total_key_bytes),
		item_bytes_len = u32le(total_item_bytes),
	}
	total_len := size_of(dictfile.Extras_Header) +
		len(key_offsets) * 4 +
		len(key_items) * 4 +
		len(item_offsets) * 4 +
		total_key_bytes +
		total_item_bytes
	raw := make([]u8, total_len)
	pos := 0
	mem.copy(&raw[pos], &hdr, size_of(dictfile.Extras_Header))
	pos += size_of(dictfile.Extras_Header)

	ko_b := slice.to_bytes(key_offsets)
	copy(raw[pos:pos + len(ko_b)], ko_b)
	pos += len(ko_b)

	ki_b := slice.to_bytes(key_items)
	copy(raw[pos:pos + len(ki_b)], ki_b)
	pos += len(ki_b)

	io_b := slice.to_bytes(item_offsets)
	copy(raw[pos:pos + len(io_b)], io_b)
	pos += len(io_b)

	copy(raw[pos:pos + len(key_bytes)], key_bytes)
	pos += len(key_bytes)

	copy(raw[pos:pos + len(item_bytes)], item_bytes)
	return raw, u32(kc), u32(total_items), true
}

compile_symbols :: proc(text: string) -> ([]u8, u32, u32, bool) {
	groups := make([dynamic]Extras_Group)
	key_map := make(map[string]int)
	defer {
		delete(key_map)
		for &g in groups {
			delete(g.enc_key)
			delete(g.items)
		}
		delete(groups)
	}

	rem := text
	first := true
	for raw_line in strings.split_lines_iterator(&rem) {
		line := trim_cr(raw_line)
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		if first {
			first = false
			if strings.has_prefix(line, "POS\t") {
				continue
			}
		}
		// Split by tab: col0=POS, col1=CHAR, col2=Reading (space separated)
		c0 := strings.index_byte(line, '\t')
		if c0 < 0 do continue
		rest1 := line[c0 + 1:]
		c1 := strings.index_byte(rest1, '\t')
		if c1 < 0 do continue
		sym_char := rest1[:c1]
		rest2 := rest1[c1 + 1:]
		c2 := strings.index_byte(rest2, '\t')
		readings_col := rest2 if c2 < 0 else rest2[:c2]
		if len(sym_char) == 0 || len(readings_col) == 0 {
			continue
		}

		// Split readings by spaces
		ri := 0
		for ri < len(readings_col) {
			for ri < len(readings_col) && readings_col[ri] == ' ' {
				ri += 1
			}
			if ri >= len(readings_col) do break
			rs := ri
			for ri < len(readings_col) && readings_col[ri] != ' ' {
				ri += 1
			}
			reading := readings_col[rs:ri]
			enc, eerr := dictfile.encode_key_alloc(reading)
			if eerr != .None do return nil, 0, 0, false

			idx, exists := key_map[string(enc)]
			if !exists {
				idx = len(groups)
				_, aerr := append(&groups, Extras_Group{
					enc_key = enc,
					items   = make([dynamic]string),
				})
				if aerr != nil {
					delete(enc)
					return nil, 0, 0, false
				}
				key_map[string(groups[idx].enc_key)] = idx
			} else {
				delete(enc)
			}

			// Deduplicate item within this reading preserving order.
			dup := false
			for existing in groups[idx].items {
				if existing == sym_char {
					dup = true
					break
				}
			}
			if !dup {
				_, aerr := append(&groups[idx].items, sym_char)
				if aerr != nil do return nil, 0, 0, false
			}
		}
	}

	return serialize_extras(groups[:])
}

compile_single_kanji :: proc(text: string) -> ([]u8, u32, u32, bool) {
	groups := make([dynamic]Extras_Group)
	key_map := make(map[string]int)
	defer {
		delete(key_map)
		for &g in groups {
			delete(g.enc_key)
			delete(g.items)
		}
		delete(groups)
	}

	rem := text
	for raw_line in strings.split_lines_iterator(&rem) {
		line := trim_cr(raw_line)
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		tab := strings.index_byte(line, '\t')
		if tab <= 0 || tab + 1 >= len(line) {
			continue
		}
		reading := line[:tab]
		kanjis := line[tab + 1:]
		enc, eerr := dictfile.encode_key_alloc(reading)
		if eerr != .None do return nil, 0, 0, false

		idx, exists := key_map[string(enc)]
		if !exists {
			idx = len(groups)
			_, aerr := append(&groups, Extras_Group{
				enc_key = enc,
				items   = make([dynamic]string),
			})
			if aerr != nil {
				delete(enc)
				return nil, 0, 0, false
			}
			key_map[string(groups[idx].enc_key)] = idx
		} else {
			delete(enc)
		}

		// Each UTF-8 rune in `kanjis` is one single-kanji item.
		for ki := 0; ki < len(kanjis); {
			_, w := utf8.decode_rune_in_string(kanjis[ki:])
			if w <= 0 do break
			ch := kanjis[ki:ki + w]
			ki += w
			dup := false
			for existing in groups[idx].items {
				if existing == ch {
					dup = true
					break
				}
			}
			if !dup {
				_, aerr := append(&groups[idx].items, ch)
				if aerr != nil do return nil, 0, 0, false
			}
		}
	}

	return serialize_extras(groups[:])
}

compile_romaji :: proc(text: string) -> ([]u8, u32, bool) {
	entries := make([dynamic]dictfile.Romaji_Entry)
	defer delete(entries)
	str_buf := make([dynamic]u8)
	defer delete(str_buf)

	rem := text
	for raw_line in strings.split_lines_iterator(&rem) {
		line := trim_cr(raw_line)
		if len(line) == 0 || line[0] == '#' {
			continue
		}
		c0 := strings.index_byte(line, '\t')
		if c0 <= 0 do continue
		inp := line[:c0]
		rest1 := line[c0 + 1:]
		out_str := ""
		carry_str := ""
		c1 := strings.index_byte(rest1, '\t')
		if c1 < 0 {
			out_str = rest1
		} else {
			out_str = rest1[:c1]
			rest2 := rest1[c1 + 1:]
			c2 := strings.index_byte(rest2, '\t')
			carry_str = rest2 if c2 < 0 else rest2[:c2]
		}
		if len(entries) >= dictfile.MAX_ROMAJI_RULES {
			return nil, 0, false
		}
		if len(inp) == 0 || len(inp) > dictfile.MAX_ROMAJI_IN_BYTES ||
		   len(out_str) > dictfile.MAX_ROMAJI_OUT_BYTES ||
		   len(carry_str) > dictfile.MAX_ROMAJI_CARRY_BYTES ||
		   !utf8.valid_string(out_str) {
			return nil, 0, false
		}

		in_off := u32(len(str_buf))
		_, err1 := append(&str_buf, ..transmute([]u8)inp)
		if err1 != nil do return nil, 0, false

		out_off := u32(len(str_buf))
		_, err2 := append(&str_buf, ..transmute([]u8)out_str)
		if err2 != nil do return nil, 0, false

		carry_off := u32(len(str_buf))
		_, err3 := append(&str_buf, ..transmute([]u8)carry_str)
		if err3 != nil do return nil, 0, false

		_, err4 := append(&entries, dictfile.Romaji_Entry{
			in_off    = u32le(in_off),
			out_off   = u32le(out_off),
			carry_off = u32le(carry_off),
			in_len    = u8(len(inp)),
			out_len   = u8(len(out_str)),
			carry_len = u8(len(carry_str)),
			pad       = 0,
		})
		if err4 != nil do return nil, 0, false
	}

	total_len := size_of(dictfile.Romaji_Header) + len(entries) * size_of(dictfile.Romaji_Entry) + len(str_buf)
	raw := make([]u8, total_len)
	hdr := dictfile.Romaji_Header{
		rule_count    = u32le(len(entries)),
		str_bytes_len = u32le(len(str_buf)),
	}
	mem.copy(raw_data(raw), &hdr, size_of(dictfile.Romaji_Header))
	pos := size_of(dictfile.Romaji_Header)
	if len(entries) > 0 {
		eb := slice.to_bytes(entries[:])
		copy(raw[pos:pos + len(eb)], eb)
		pos += len(eb)
	}
	if len(str_buf) > 0 {
		copy(raw[pos:pos + len(str_buf)], str_buf[:])
	}
	return raw, u32(len(entries)), true
}

@(private = "file")
Key_Tok :: struct {
	tok:      dict.Token,
	val_utf8: string,
}

@(private = "file")
Key_Rec :: struct {
	enc:   []u8,
	toks:  [dynamic]Key_Tok,
}

@(private = "file")
Val_Rec :: struct {
	utf8: string,
	enc:  []u8,
}

@(private = "file")
append_compact_entry :: proc(out: ^[dynamic]u8, prev: []u8, cur: []u8, is_leader: bool) -> bool {
	if is_leader {
		if len(cur) < 255 {
			if _, err := append(out, u8(len(cur))); err != nil do return false
		} else {
			if len(cur) > 0xFFFF do return false
			s16 := u16le(len(cur))
			raw: [2]u8
			mem.copy(&raw[0], &s16, 2)
			if _, err := append(out, u8(255), raw[0], raw[1]); err != nil do return false
		}
		if len(cur) > 0 {
			if _, err := append(out, ..cur); err != nil do return false
		}
		return true
	}

	m := min(len(prev), len(cur))
	lcp := 0
	for lcp < m && prev[lcp] == cur[lcp] {
		lcp += 1
	}
	suf := len(cur) - lcp
	if lcp < 15 && suf < 16 {
		hdr := u8((lcp << 4) | suf)
		if _, err := append(out, hdr); err != nil do return false
	} else if lcp <= 255 && suf <= 255 {
		if _, err := append(out, u8(0xF0), u8(lcp), u8(suf)); err != nil do return false
	} else {
		if lcp > 0xFFFF || suf > 0xFFFF do return false
		l16 := u16le(lcp)
		s16 := u16le(suf)
		raw: [4]u8
		mem.copy(&raw[0], &l16, 2)
		mem.copy(&raw[2], &s16, 2)
		if _, err := append(out, u8(0xFF), raw[0], raw[1], raw[2], raw[3]); err != nil do return false
	}
	if suf > 0 {
		if _, err := append(out, ..cur[lcp:]); err != nil do return false
	}
	return true
}

@(private = "file")
append_tok_count :: proc(out: ^[dynamic]u8, tc: u32) -> bool {
	if tc < 255 {
		if _, err := append(out, u8(tc)); err != nil do return false
		return true
	}
	if tc < 0xFFFF {
		tc16 := u16le(tc)
		raw: [2]u8
		mem.copy(&raw[0], &tc16, 2)
		if _, err := append(out, u8(255), raw[0], raw[1]); err != nil do return false
		return true
	}
	tc32 := u32le(tc)
	raw: [4]u8
	mem.copy(&raw[0], &tc32, 4)
	if _, err := append(out, u8(255), u8(0xFF), u8(0xFF), raw[0], raw[1], raw[2], raw[3]); err != nil do return false
	return true
}

build_dictionary :: proc(src_dir: string, out_path: string) -> (Build_Stats, bool) {
	stats := Build_Stats{}
	data_root, root_ok := resolve_data_root(src_dir)
	if !root_ok {
		fmt.eprintf("konbu-dict: cannot locate dictionary_oss/id.def under %s\n", src_dir)
		return stats, false
	}
	defer delete(data_root)

	sha_ctx: sha2.Context_256
	sha2.init_256(&sha_ctx)

	// 1. id.def
	id_path, jerr := filepath.join({data_root, "dictionary_oss", "id.def"}, context.allocator)
	if jerr != nil do return stats, false
	defer delete(id_path)
	id_bytes, id_ok := read_file_and_hash(id_path, &sha_ctx)
	if !id_ok {
		fmt.eprintf("konbu-dict: failed to read %s\n", id_path)
		return stats, false
	}
	defer delete(id_bytes)
	features, feat_ok := parse_id_def(string(id_bytes))
	if !feat_ok {
		fmt.eprintf("konbu-dict: invalid id.def\n")
		return stats, false
	}
	defer delete(features)
	pos_count := u32(len(features))

	// 2. Read dictionary00.txt .. dictionary09.txt (all existing parts in order).
	dict_files := make([dynamic][]u8)
	defer {
		for buf in dict_files do delete(buf)
		delete(dict_files)
	}
	for part in 0 ..< 10 {
		fname := fmt.aprintf("dictionary%02d.txt", part)
		defer delete(fname)
		fpath, ferr := filepath.join({data_root, "dictionary_oss", fname}, context.allocator)
		if ferr != nil do return stats, false
		defer delete(fpath)
		if !os.is_file(fpath) {
			if part == 0 {
				fmt.eprintf("konbu-dict: missing %s\n", fpath)
				return stats, false
			}
			continue
		}
		buf, rok := read_file_and_hash(fpath, &sha_ctx)
		if !rok {
			fmt.eprintf("konbu-dict: failed to read %s\n", fpath)
			return stats, false
		}
		_, aerr := append(&dict_files, buf)
		if aerr != nil {
			delete(buf)
			return stats, false
		}
	}

	// 3. Parse all entries, collect distinct values first so we can sort values deterministically.
	Parsed_Entry :: struct {
		key:   string, // borrowed from dict_files
		val:   string, // borrowed from dict_files
		lid:   u16,
		rid:   u16,
		cost:  u16,
	}
	entries := make([dynamic]Parsed_Entry, 0, 1024)
	defer delete(entries)

	val_set := make(map[string]u32)
	defer delete(val_set)
	val_list := make([dynamic]string, 0, 1024)
	defer delete(val_list)

	for buf in dict_files {
		rem := string(buf)
		for raw_line in strings.split_lines_iterator(&rem) {
			line := trim_cr(raw_line)
			if len(line) == 0 || line[0] == '#' {
				continue
			}
			c0 := strings.index_byte(line, '\t')
			if c0 <= 0 do return stats, false
			key_s := line[:c0]
			r1 := line[c0 + 1:]
			c1 := strings.index_byte(r1, '\t')
			if c1 <= 0 do return stats, false
			lid_s := r1[:c1]
			r2 := r1[c1 + 1:]
			c2 := strings.index_byte(r2, '\t')
			if c2 <= 0 do return stats, false
			rid_s := r2[:c2]
			r3 := r2[c2 + 1:]
			c3 := strings.index_byte(r3, '\t')
			if c3 <= 0 do return stats, false
			cost_s := r3[:c3]
			r4 := r3[c3 + 1:]
			c4 := strings.index_byte(r4, '\t')
			val_s := r4 if c4 < 0 else r4[:c4]

			lid_i, lok := strconv.parse_int(lid_s, 10)
			rid_i, rok := strconv.parse_int(rid_s, 10)
			cost_i, cok := strconv.parse_int(cost_s, 10)
			if !lok || !rok || !cok {
				fmt.eprintf("konbu-dict: invalid numeric field in dictionary line: %s\n", line)
				return stats, false
			}
			if lid_i < 0 || lid_i >= int(pos_count) || rid_i < 0 || rid_i >= int(pos_count) {
				fmt.eprintf("konbu-dict: POS id out of range (%d, %d) >= %d\n", lid_i, rid_i, pos_count)
				return stats, false
			}
			if cost_i < 0 || cost_i > int(dict.MAX_COST) {
				fmt.eprintf("konbu-dict: word cost out of range (%d)\n", cost_i)
				return stats, false
			}

			if _, has := val_set[val_s]; !has {
				val_set[val_s] = 0
				_, aerr := append(&val_list, val_s)
				if aerr != nil do return stats, false
			}
			_, aerr := append(&entries, Parsed_Entry{
				key  = key_s,
				val  = val_s,
				lid  = u16(lid_i),
				rid  = u16(rid_i),
				cost = u16(cost_i),
			})
			if aerr != nil do return stats, false
		}
	}

	// Encode distinct values into compact form and sort strictly by encoded bytes.
	val_recs := make([]Val_Rec, len(val_list))
	defer {
		for &vr in val_recs {
			if vr.enc != nil do delete(vr.enc)
		}
		delete(val_recs)
	}
	for s, vi in val_list {
		if len(s) > dictfile.MAX_COMPACT_STR_BYTES {
			fmt.eprintf("konbu-dict: decoded value too long (%d bytes > %d)\n", len(s), dictfile.MAX_COMPACT_STR_BYTES)
			return stats, false
		}
		if !utf8.valid_string(s) {
			fmt.eprintf("konbu-dict: invalid UTF-8 value\n")
			return stats, false
		}
		enc, eerr := dictfile.encode_value_alloc(s)
		if eerr != .None {
			fmt.eprintf("konbu-dict: failed to encode value %q\n", s)
			return stats, false
		}
		if len(enc) > dictfile.MAX_COMPACT_STR_BYTES {
			delete(enc)
			fmt.eprintf("konbu-dict: encoded value too long (%d bytes > %d)\n", len(enc), dictfile.MAX_COMPACT_STR_BYTES)
			return stats, false
		}
		val_recs[vi] = Val_Rec{utf8 = s, enc = enc}
	}
	slice.sort_by(val_recs, proc(a, b: Val_Rec) -> bool {
		return bytes.compare(a.enc, b.enc) < 0
	})
	value_count := u32(len(val_recs))
	if value_count > dictfile.MAX_COMPACT_VALUES {
		fmt.eprintf("konbu-dict: too many values (%d > %d)\n", value_count, dictfile.MAX_COMPACT_VALUES)
		return stats, false
	}
	for vr, vi in val_recs {
		val_set[vr.utf8] = u32(vi)
	}

	// Group tokens by encoded key.
	key_recs := make([dynamic]Key_Rec, 0, 1024)
	defer {
		for &kr in key_recs {
			delete(kr.enc)
			delete(kr.toks)
		}
		delete(key_recs)
	}
	key_map := make(map[string]int)
	defer delete(key_map)

	enc_scratch: [dictfile.MAX_COMPACT_STR_BYTES]u8
	for e in entries {
		if len(e.key) > dictfile.MAX_COMPACT_STR_BYTES {
			fmt.eprintf("konbu-dict: decoded key too long (%d bytes > %d)\n", len(e.key), dictfile.MAX_COMPACT_STR_BYTES)
			return stats, false
		}
		if !utf8.valid_string(e.key) {
			fmt.eprintf("konbu-dict: invalid UTF-8 key\n")
			return stats, false
		}
		vidx := val_set[e.val]
		tok := dict.Token{
			lid       = e.lid,
			rid       = e.rid,
			cost      = e.cost,
			value_idx = vidx,
		}

		enc_slice: []u8
		heap_enc: []u8
		n, eok := dictfile.encode_key(e.key, enc_scratch[:])
		if eok {
			enc_slice = enc_scratch[:n]
		} else {
			var_err: mem.Allocator_Error
			heap_enc, var_err = dictfile.encode_key_alloc(e.key)
			if var_err != .None do return stats, false
			enc_slice = heap_enc
		}
		if len(enc_slice) > dictfile.MAX_COMPACT_STR_BYTES {
			if heap_enc != nil do delete(heap_enc)
			fmt.eprintf("konbu-dict: encoded key too long (%d bytes > %d)\n", len(enc_slice), dictfile.MAX_COMPACT_STR_BYTES)
			return stats, false
		}

		kidx, exists := key_map[string(enc_slice)]
		if !exists {
			owned_enc: []u8
			if heap_enc != nil {
				owned_enc = heap_enc
				heap_enc = nil
			} else {
				owned_enc = make([]u8, len(enc_slice))
				copy(owned_enc, enc_slice)
			}
			kidx = len(key_recs)
			_, aerr := append(&key_recs, Key_Rec{
				enc  = owned_enc,
				toks = make([dynamic]Key_Tok, 0, 2),
			})
			if aerr != nil {
				delete(owned_enc)
				return stats, false
			}
			key_map[string(key_recs[kidx].enc)] = kidx
		}
		if heap_enc != nil {
			delete(heap_enc)
		}
		_, aerr := append(&key_recs[kidx].toks, Key_Tok{tok = tok, val_utf8 = e.val})
		if aerr != nil do return stats, false
	}

	// Sort distinct keys lexicographically by encoded key bytes.
	slice.sort_by(key_recs[:], proc(a, b: Key_Rec) -> bool {
		return bytes.compare(a.enc, b.enc) < 0
	})

	key_count := u32(len(key_recs))
	token_count := u32(len(entries))
	if key_count > dict.MAX_ENTRIES || token_count > dict.MAX_ENTRIES || token_count >= dictfile.MAX_COMPACT_TOKENS {
		fmt.eprintf("konbu-dict: key/token count exceeds limits\n")
		return stats, false
	}

	// Sort tokens per key in exact v1 order: (cost ASC, val_utf8 ASC, lid ASC, rid ASC),
	// and collect distinct (lid, rid, cost >> 14) entries deterministically.
	pair_set := make(map[u32]u32)
	defer delete(pair_set)
	pos_pairs := make([dynamic]u32, 0, 16384)
	defer delete(pos_pairs)

	for &kr in key_recs {
		slice.sort_by(kr.toks[:], proc(a, b: Key_Tok) -> bool {
			if a.tok.cost != b.tok.cost do return a.tok.cost < b.tok.cost
			vcmp := bytes.compare(transmute([]u8)a.val_utf8, transmute([]u8)b.val_utf8)
			if vcmp != 0 do return vcmp < 0
			if a.tok.lid != b.tok.lid do return a.tok.lid < b.tok.lid
			return a.tok.rid < b.tok.rid
		})
		for kt in kr.toks {
			p := dictfile.pack_pos_pair(kt.tok.lid, kt.tok.rid, kt.tok.cost >> 14)
			if _, has := pair_set[p]; !has {
				pair_set[p] = 0
				if _, aerr := append(&pos_pairs, p); aerr != nil do return stats, false
			}
		}
	}
	slice.sort(pos_pairs[:])
	if u32(len(pos_pairs)) > dictfile.MAX_POS_PAIRS {
		fmt.eprintf("konbu-dict: too many unique (lid,rid,cost_hi) pairs (%d > %d)\n", len(pos_pairs), dictfile.MAX_POS_PAIRS)
		return stats, false
	}
	for p, pi in pos_pairs {
		pair_set[p] = u32(pi)
	}

	// Build front-coded Key_Blocks + Key_Block_Dir and 6-byte Tokens_Compact.
	n_kblk := (key_count + dictfile.COMPACT_BLOCK_SIZE - 1) / dictfile.COMPACT_BLOCK_SIZE
	key_block_dir := make([]dictfile.Compact_Block_Entry, int(n_kblk) + 1)
	defer delete(key_block_dir)
	key_blocks := make([dynamic]u8, 0, int(key_count) * 5)
	defer delete(key_blocks)
	tokens_compact := make([]u8, int(token_count) * 6)
	defer delete(tokens_compact)

	// Track per-value token counts for reverse index.
	val_tok_counts := make([]u32, value_count)
	defer delete(val_tok_counts)

	{
		tok_pos: u32 = 0
		for b in u32(0) ..< n_kblk {
			key_block_dir[b] = dictfile.Compact_Block_Entry{
				byte_off = u32(len(key_blocks)),
				aux_base = tok_pos,
			}
			s_idx := b * dictfile.COMPACT_BLOCK_SIZE
			e_idx := min(key_count, s_idx + dictfile.COMPACT_BLOCK_SIZE)
			prev_enc: []u8 = nil
			for ki in s_idx ..< e_idx {
				kr := &key_recs[ki]
				if !append_compact_entry(&key_blocks, prev_enc, kr.enc, ki == s_idx) {
					return stats, false
				}
				if !append_tok_count(&key_blocks, u32(len(kr.toks))) {
					return stats, false
				}
				prev_enc = kr.enc
				for kt in kr.toks {
					p := dictfile.pack_pos_pair(kt.tok.lid, kt.tok.rid, kt.tok.cost >> 14)
					pid := pair_set[p]
					raw6 := dictfile.pack_compact_token(kt.tok.value_idx, pid, kt.tok.cost & 0x3FFF)
					off := int(tok_pos) * 6
					copy(tokens_compact[off:off + 6], raw6[:])
					val_tok_counts[kt.tok.value_idx] += 1
					tok_pos += 1
				}
			}
		}
		key_block_dir[n_kblk] = dictfile.Compact_Block_Entry{
			byte_off = u32(len(key_blocks)),
			aux_base = tok_pos,
		}
	}
	if u32(len(key_blocks)) > dict.MAX_POOL_BYTES {
		fmt.eprintf("konbu-dict: key_blocks too large (%d)\n", len(key_blocks))
		return stats, false
	}

	// Build reverse index: value_idx -> ascending list of token indices, packed into Val_Tok_U24.
	value_tok_offsets := make([]u32, int(value_count) + 1)
	defer delete(value_tok_offsets)
	val_tok_u24 := make([]u8, int(token_count) * 3)
	defer delete(val_tok_u24)
	{
		cursors := make([]u32, value_count)
		defer delete(cursors)
		acc: u32 = 0
		for vi in u32(0) ..< value_count {
			if val_tok_counts[vi] == 0 {
				fmt.eprintf("konbu-dict: value %d has 0 referencing tokens\n", vi)
				return stats, false
			}
			value_tok_offsets[vi] = acc
			cursors[vi] = acc
			acc += val_tok_counts[vi]
		}
		value_tok_offsets[value_count] = acc

		tok_pos: u32 = 0
		for &kr in key_recs {
			for kt in kr.toks {
				vi := kt.tok.value_idx
				dst := cursors[vi]
				cursors[vi] = dst + 1
				is_last := (dst + 1 == value_tok_offsets[vi + 1])
				raw3 := dictfile.pack_u24_rev(tok_pos, is_last)
				off := int(dst) * 3
				val_tok_u24[off] = raw3[0]
				val_tok_u24[off + 1] = raw3[1]
				val_tok_u24[off + 2] = raw3[2]
				tok_pos += 1
			}
		}
	}

	// Build front-coded Val_Blocks + Val_Block_Dir.
	n_vblk := (value_count + dictfile.COMPACT_BLOCK_SIZE - 1) / dictfile.COMPACT_BLOCK_SIZE
	val_block_dir := make([]dictfile.Compact_Block_Entry, int(n_vblk) + 1)
	defer delete(val_block_dir)
	val_blocks := make([dynamic]u8, 0, int(value_count) * 4)
	defer delete(val_blocks)
	{
		for b in u32(0) ..< n_vblk {
			s_idx := b * dictfile.COMPACT_BLOCK_SIZE
			e_idx := min(value_count, s_idx + dictfile.COMPACT_BLOCK_SIZE)
			val_block_dir[b] = dictfile.Compact_Block_Entry{
				byte_off = u32(len(val_blocks)),
				aux_base = value_tok_offsets[s_idx],
			}
			prev_enc: []u8 = nil
			for vi in s_idx ..< e_idx {
				cur := val_recs[vi].enc
				if !append_compact_entry(&val_blocks, prev_enc, cur, vi == s_idx) {
					return stats, false
				}
				prev_enc = cur
			}
		}
		val_block_dir[n_vblk] = dictfile.Compact_Block_Entry{
			byte_off = u32(len(val_blocks)),
			aux_base = token_count,
		}
	}
	if u32(len(val_blocks)) > dict.MAX_POOL_BYTES {
		fmt.eprintf("konbu-dict: val_blocks too large (%d)\n", len(val_blocks))
		return stats, false
	}

	// 4. Connection matrix
	conn_path, cerr := filepath.join({data_root, "dictionary_oss", "connection_single_column.txt"}, context.allocator)
	if cerr != nil do return stats, false
	defer delete(conn_path)
	conn_bytes, conn_rok := read_file_and_hash(conn_path, &sha_ctx)
	if !conn_rok {
		fmt.eprintf("konbu-dict: failed to read %s\n", conn_path)
		return stats, false
	}
	defer delete(conn_bytes)
	connections, conn_ok := parse_connections(string(conn_bytes), pos_count)
	if !conn_ok {
		fmt.eprintf("konbu-dict: invalid connection_single_column.txt\n")
		return stats, false
	}
	defer delete(connections)
	conn_compact_raw, conn_exc_count, conn_cok := compile_connections_compact(connections, pos_count)
	if !conn_cok {
		fmt.eprintf("konbu-dict: failed to compress connections\n")
		return stats, false
	}
	defer delete(conn_compact_raw)

	// 5. Segmenter bits
	seg_path, serr := filepath.join({data_root, "rules", "segmenter.def"}, context.allocator)
	if serr != nil do return stats, false
	defer delete(seg_path)
	seg_bytes, seg_rok := read_file_and_hash(seg_path, &sha_ctx)
	if !seg_rok {
		fmt.eprintf("konbu-dict: failed to read %s\n", seg_path)
		return stats, false
	}
	defer delete(seg_bytes)
	segmenter_bits, seg_ok := compile_segmenter(string(seg_bytes), features)
	if !seg_ok {
		fmt.eprintf("konbu-dict: invalid segmenter.def\n")
		return stats, false
	}
	defer delete(segmenter_bits)
	seg_compact_raw, seg_urows, seg_cok := compile_segmenter_compact(segmenter_bits, pos_count)
	if !seg_cok {
		fmt.eprintf("konbu-dict: failed to compress segmenter bits\n")
		return stats, false
	}
	defer delete(seg_compact_raw)

	// 6. Boundary penalties
	bnd_path, berr := filepath.join({data_root, "rules", "boundary.def"}, context.allocator)
	if berr != nil do return stats, false
	defer delete(bnd_path)
	bnd_bytes, bnd_rok := read_file_and_hash(bnd_path, &sha_ctx)
	if !bnd_rok {
		fmt.eprintf("konbu-dict: failed to read %s\n", bnd_path)
		return stats, false
	}
	defer delete(bnd_bytes)
	penalties, bnd_ok := compile_boundary(string(bnd_bytes), features)
	if !bnd_ok {
		fmt.eprintf("konbu-dict: invalid boundary.def\n")
		return stats, false
	}
	defer delete(penalties)

	// 7. POS matcher classes & rules
	pos_path, perr := filepath.join({data_root, "rules", "pos_matcher_rule.def"}, context.allocator)
	if perr != nil do return stats, false
	defer delete(pos_path)
	pos_bytes, pos_rok := read_file_and_hash(pos_path, &sha_ctx)
	if !pos_rok {
		fmt.eprintf("konbu-dict: failed to read %s\n", pos_path)
		return stats, false
	}
	defer delete(pos_bytes)
	pos_classes, pos_rules_raw, pos_ok := compile_pos_matcher(string(pos_bytes), features)
	if !pos_ok {
		fmt.eprintf("konbu-dict: invalid pos_matcher_rule.def\n")
		return stats, false
	}
	defer delete(pos_classes)
	defer delete(pos_rules_raw)

	// 8. Symbols
	sym_path, syerr := filepath.join({data_root, "symbol", "symbol.tsv"}, context.allocator)
	if syerr != nil do return stats, false
	defer delete(sym_path)
	sym_bytes, sym_rok := read_file_and_hash(sym_path, &sha_ctx)
	if !sym_rok {
		fmt.eprintf("konbu-dict: failed to read %s\n", sym_path)
		return stats, false
	}
	defer delete(sym_bytes)
	symbols_raw, sym_kc, sym_ic, sym_ok := compile_symbols(string(sym_bytes))
	if !sym_ok {
		fmt.eprintf("konbu-dict: invalid symbol.tsv\n")
		return stats, false
	}
	defer delete(symbols_raw)

	// 9. Single kanji
	sk_path, skerr := filepath.join({data_root, "single_kanji", "single_kanji.tsv"}, context.allocator)
	if skerr != nil do return stats, false
	defer delete(sk_path)
	sk_bytes, sk_rok := read_file_and_hash(sk_path, &sha_ctx)
	if !sk_rok {
		fmt.eprintf("konbu-dict: failed to read %s\n", sk_path)
		return stats, false
	}
	defer delete(sk_bytes)
	kanji_raw, sk_kc, sk_ic, sk_ok := compile_single_kanji(string(sk_bytes))
	if !sk_ok {
		fmt.eprintf("konbu-dict: invalid single_kanji.tsv\n")
		return stats, false
	}
	defer delete(kanji_raw)

	// 10. Romaji rules
	rom_path, rerr := filepath.join({data_root, "preedit", "romanji-hiragana.tsv"}, context.allocator)
	if rerr != nil do return stats, false
	defer delete(rom_path)
	rom_bytes, rom_rok := read_file_and_hash(rom_path, &sha_ctx)
	if !rom_rok {
		fmt.eprintf("konbu-dict: failed to read %s\n", rom_path)
		return stats, false
	}
	defer delete(rom_bytes)
	romaji_raw, rom_rc, rom_ok := compile_romaji(string(rom_bytes))
	if !rom_ok {
		fmt.eprintf("konbu-dict: invalid romanji-hiragana.tsv\n")
		return stats, false
	}
	defer delete(romaji_raw)

	source_sha: [32]u8
	sha2.final(&sha_ctx, source_sha[:])

	// Assemble v3 section descriptors & lay out on 16 KB pages.
	Section_Blob :: struct {
		bytes: []u8,
		count: u32,
	}
	blobs := [dictfile.V2_SECTION_COUNT]Section_Blob{
		int(dictfile.Section_Kind_V2.Key_Blocks)      = {key_blocks[:], key_count},
		int(dictfile.Section_Kind_V2.Key_Block_Dir)   = {slice.to_bytes(key_block_dir), u32(len(key_block_dir))},
		int(dictfile.Section_Kind_V2.Token_Pos_Pairs) = {slice.to_bytes(pos_pairs[:]), u32(len(pos_pairs))},
		int(dictfile.Section_Kind_V2.Tokens_Compact)  = {tokens_compact, token_count},
		int(dictfile.Section_Kind_V2.Val_Blocks)      = {val_blocks[:], value_count},
		int(dictfile.Section_Kind_V2.Val_Block_Dir)   = {slice.to_bytes(val_block_dir), u32(len(val_block_dir))},
		int(dictfile.Section_Kind_V2.Val_Tok_U24)     = {val_tok_u24, token_count},
		int(dictfile.Section_Kind_V2.Connections)     = {conn_compact_raw, conn_exc_count},
		int(dictfile.Section_Kind_V2.Segmenter_Bits)  = {seg_compact_raw, seg_urows},
		int(dictfile.Section_Kind_V2.Penalties)       = {slice.to_bytes(penalties), u32(len(penalties))},
		int(dictfile.Section_Kind_V2.Pos_Classes)     = {slice.to_bytes(pos_classes), u32(len(pos_classes))},
		int(dictfile.Section_Kind_V2.Pos_Rules)       = {pos_rules_raw, u32(len(pos_rules_raw))},
		int(dictfile.Section_Kind_V2.Symbols)         = {symbols_raw, u32(len(symbols_raw))},
		int(dictfile.Section_Kind_V2.Single_Kanji)    = {kanji_raw, u32(len(kanji_raw))},
		int(dictfile.Section_Kind_V2.Romaji_Rules)    = {romaji_raw, u32(len(romaji_raw))},
	}

	hdr := dictfile.Header{
		magic         = dictfile.MAGIC,
		version       = u32le(dictfile.VERSION_V3),
		flags         = 0,
		pos_count     = u32le(pos_count),
		section_count = u32le(dictfile.V2_SECTION_COUNT),
		source_sha256 = source_sha,
	}

	cur_off := dictfile.PAGE_SIZE
	for i in 0 ..< dictfile.V2_SECTION_COUNT {
		cur_off = dictfile.align_up(cur_off, dictfile.PAGE_SIZE)
		blen := u64(len(blobs[i].bytes))
		hdr.sections[i] = dictfile.Section_Entry{
			offset   = u64le(cur_off),
			length   = u64le(blen),
			count    = u32le(blobs[i].count),
			reserved = 0,
		}
		// Advance by at least one page if empty so offsets remain strictly ascending and page-aligned.
		if blen == 0 {
			cur_off += dictfile.PAGE_SIZE
		} else {
			cur_off = dictfile.align_up(cur_off + blen, dictfile.PAGE_SIZE)
		}
	}
	hdr.file_size = u64le(cur_off)

	// Ensure parent directory exists.
	out_dir := filepath.dir(out_path)
	if len(out_dir) > 0 && out_dir != "." {
		_ = os.make_directory_all(out_dir)
	}

	// Write atomically via temporary file + rename.
	tmp_path := fmt.aprintf("%s.tmp.%d", out_path, os.get_pid())
	defer delete(tmp_path)

	f, oerr := os.open(tmp_path, {.Write, .Create, .Trunc}, os.Permissions_Default_File)
	if oerr != nil {
		fmt.eprintf("konbu-dict: cannot create %s: %v\n", tmp_path, oerr)
		return stats, false
	}
	wrote_ok := false
	defer {
		if !wrote_ok {
			_ = os.remove(tmp_path)
		}
	}

	zero_page := make([]u8, int(dictfile.PAGE_SIZE))
	defer delete(zero_page)

	// Write header page.
	hdr_page := make([]u8, int(dictfile.PAGE_SIZE))
	defer delete(hdr_page)
	mem.copy(raw_data(hdr_page), &hdr, size_of(dictfile.Header))
	if !write_all(f, hdr_page) {
		os.close(f)
		return stats, false
	}

	written := dictfile.PAGE_SIZE
	for i in 0 ..< dictfile.V2_SECTION_COUNT {
		sec_off := u64(hdr.sections[i].offset)
		if sec_off > written {
			pad := sec_off - written
			for pad > 0 {
				chunk := min(pad, dictfile.PAGE_SIZE)
				if !write_all(f, zero_page[:int(chunk)]) {
					os.close(f)
					return stats, false
				}
				pad -= chunk
				written += chunk
			}
		}
		if len(blobs[i].bytes) > 0 {
			if !write_all(f, blobs[i].bytes) {
				os.close(f)
				return stats, false
			}
			written += u64(len(blobs[i].bytes))
		}
	}
	if cur_off > written {
		pad := cur_off - written
		for pad > 0 {
			chunk := min(pad, dictfile.PAGE_SIZE)
			if !write_all(f, zero_page[:int(chunk)]) {
				os.close(f)
				return stats, false
			}
			pad -= chunk
			written += chunk
		}
	}

	if cerr2 := os.close(f); cerr2 != nil {
		return stats, false
	}
	if rerr2 := os.rename(tmp_path, out_path); rerr2 != nil {
		fmt.eprintf("konbu-dict: rename failed: %v\n", rerr2)
		return stats, false
	}
	wrote_ok = true

	stats = Build_Stats{
		pos_count     = pos_count,
		key_count     = key_count,
		value_count   = value_count,
		token_count   = token_count,
		symbol_keys   = sym_kc,
		symbol_items  = sym_ic,
		kanji_keys    = sk_kc,
		kanji_items   = sk_ic,
		romaji_rules  = rom_rc,
		file_size     = cur_off,
		source_sha256 = source_sha,
	}
	return stats, true
}

@(private = "file")
write_all :: proc(f: ^os.File, data: []u8) -> bool {
	rem := data
	for len(rem) > 0 {
		n, err := os.write(f, rem)
		if err != nil || n <= 0 {
			return false
		}
		rem = rem[n:]
	}
	return true
}

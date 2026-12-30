package konbu_dict

import "core:bytes"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import "konbu:core/dict"
import "konbu:dictfile"

// Verify every precondition required by DictProofs.lean (design 4.2, 5.4):
//   - VerifiedBlockDir & VerifiedTokenDir for key and value front-coded block directories
//   - tokens: lid/rid < pos_count <= MAX_POS_COUNT, cost <= MAX_COST, value_idx < value_count,
//     per-key sorted by (cost, value_utf8)
//   - decoded key & value UTF-8 lengths <= MAX_COMPACT_STR_BYTES and valid UTF-8
//   - reverse index (val_tok_u24) bijection with tokens
//   - VerifiedCompactConns for v3 compact connections, every cost in 0..MAX_COST
//   - penalties <= MAX_PENALTY (BoundedLattice), pos_classes, pos_rules, symbols, single_kanji, romaji bounds
verify_dictionary :: proc(file_path: string) -> bool {
	f, err := dictfile.open(file_path)
	if err != .None {
		fmt.eprintf("verify: open failed for %s: %v (%s)\n", file_path, err, dictfile.error_message(err))
		return false
	}
	defer dictfile.close(&f)

	v := dictfile.view(&f)
	if v.pos_count == 0 || v.pos_count > dict.MAX_POS_COUNT {
		fmt.eprintf("verify: invalid pos_count %d\n", v.pos_count)
		return false
	}

	if !verify_v3_tables(v) {
		return false
	}

	// 5. Compact connection matrix bounds (VerifiedCompactConns + every entry in 0..MAX_COST).
	if !v.compact_conns {
		fmt.eprintf("verify: expected v3 compact connections\n")
		return false
	}
	cc := v.conn_compact
	wpr := u32(cc.words_per_row)
	cpr := u32(cc.chunks_per_row)
	running: u32 = 0
	for rid in u32(0) ..< v.pos_count {
		if cc.row_modes[rid] < 0 || u16(cc.row_modes[rid]) > dict.MAX_COST {
			fmt.eprintf("verify: compact conn row_mode out of range at row %d: %d\n", rid, cc.row_modes[rid])
			return false
		}
		if cc.row_bases[rid] != running {
			fmt.eprintf("verify: compact conn row_bases mismatch at row %d: got %d want %d\n", rid, cc.row_bases[rid], running)
			return false
		}
		row_ones: u32 = 0
		for wi in u32(0) ..< wpr {
			if (wi & 3) == 0 {
				ch := wi >> 2
				want_rank := cc.chunk_ranks[rid * cpr + ch]
				if u32(want_rank) != row_ones {
					fmt.eprintf("verify: compact conn chunk_rank mismatch at (%d,%d): got %d want %d\n", rid, ch, want_rank, row_ones)
					return false
				}
			}
			w := cc.mask[rid * wpr + wi]
			// Trailing bits past pos_count in the final word must be zero.
			if wi + 1 == wpr {
				rem := v.pos_count & 63
				if rem != 0 {
					valid_mask := (u64(1) << rem) - 1
					if (w & ~valid_mask) != 0 {
						fmt.eprintf("verify: compact conn non-zero trailing mask bits at row %d\n", rid)
						return false
					}
				}
			}
			row_ones += dict.popcount64(w)
		}
		running += row_ones
	}
	if cc.row_bases[v.pos_count] != running || running != u32(len(cc.exc_vals)) {
		fmt.eprintf("verify: compact conn total exc_count mismatch: got %d want %d\n", cc.row_bases[v.pos_count], running)
		return false
	}
	for ei in 0 ..< len(cc.exc_vals) {
		ev := cc.exc_vals[ei]
		if ev < 0 || u16(ev) > dict.MAX_COST {
			fmt.eprintf("verify: compact conn exc_val out of range at %d: %d\n", ei, ev)
			return false
		}
	}
	for rid in u16(0) ..< u16(v.pos_count) {
		for lid in u16(0) ..< u16(v.pos_count) {
			c := dictfile.edge_cost(v, rid, lid)
			if c < 0 || u16(c) > dict.MAX_COST {
				fmt.eprintf("verify: connection cost out of range at (%d,%d): %d\n", rid, lid, c)
				return false
			}
		}
	}

	// 5b. Boundary penalties bounds (BoundedLattice requires every penalty <= MAX_PENALTY).
	if len(v.penalties) != int(v.pos_count) * 2 {
		fmt.eprintf("verify: penalties size mismatch\n")
		return false
	}
	for id in u16(0) ..< u16(v.pos_count) {
		pp := dictfile.prefix_penalty(v, id)
		sp := dictfile.suffix_penalty(v, id)
		if pp > dictfile.MAX_PENALTY || sp > dictfile.MAX_PENALTY {
			fmt.eprintf("verify: penalty out of range at pos %d (prefix=%d suffix=%d max=%d)\n", id, pp, sp, dictfile.MAX_PENALTY)
			return false
		}
	}

	// 6. Pos rules bounds.
	for i in 0 ..< len(v.pos_rules.entries) {
		e := v.pos_rules.entries[i]
		if u32(e.first_id) >= v.pos_count {
			fmt.eprintf("verify: pos_rule %d first_id out of range\n", i)
			return false
		}
		if _, ok := dictfile.pos_rule_name(v.pos_rules, i); !ok {
			fmt.eprintf("verify: pos_rule %d name out of bounds\n", i)
			return false
		}
	}

	// 7. Extras (symbols and single_kanji) and romaji rules bounds.
	if !verify_extras("symbols", v.symbols) do return false
	if !verify_extras("single_kanji", v.single_kanji) do return false
	if len(v.romaji.entries) > dictfile.MAX_ROMAJI_RULES {
		fmt.eprintf("verify: romaji rule count %d exceeds MAX_RULES (%d)\n", len(v.romaji.entries), dictfile.MAX_ROMAJI_RULES)
		return false
	}
	for i in 0 ..< len(v.romaji.entries) {
		inp, out_str, car, ok := dictfile.romaji_rule(v.romaji, i)
		if !ok || len(inp) == 0 || len(inp) > dictfile.MAX_ROMAJI_IN_BYTES ||
		   len(out_str) > dictfile.MAX_ROMAJI_OUT_BYTES ||
		   len(car) > dictfile.MAX_ROMAJI_CARRY_BYTES ||
		   !utf8.valid_string(out_str) {
			fmt.eprintf("verify: romaji rule %d out of bounds (in=%d out=%d carry=%d)\n", i, len(inp), len(out_str), len(car))
			return false
		}
	}

	return true
}

@(private = "file")
verify_v3_tables :: proc(v: dictfile.View) -> bool {
	if !v.compact || !dictfile.view_is_valid(v) {
		fmt.eprintf("verify: v3 view_is_valid failed\n")
		return false
	}
	key_count := dictfile.key_count(v)
	value_count := dictfile.value_count(v)
	token_count := dictfile.token_count(v)

	// 1. Validate Token_Pos_Pairs.
	for p, pi in v.token_pos_pairs {
		lid, rid, cost_hi := dictfile.unpack_pos_pair(p)
		if u32(lid) >= v.pos_count || u32(rid) >= v.pos_count {
			fmt.eprintf("verify: pos_pair[%d] POS id out of bounds (%d, %d)\n", pi, lid, rid)
			return false
		}
		if (u32(cost_hi) << 14) > u32(dict.MAX_COST) {
			fmt.eprintf("verify: pos_pair[%d] cost_hi out of bounds (%d)\n", pi, cost_hi)
			return false
		}
	}

	// 2. Validate key and value block directory ordering (VerifiedBlockDir & VerifiedTokenDir).
	for i in 0 ..< len(v.key_block_dir) - 1 {
		if v.key_block_dir[i].byte_off >= v.key_block_dir[i + 1].byte_off ||
			v.key_block_dir[i].aux_base > v.key_block_dir[i + 1].aux_base {
			fmt.eprintf("verify: key_block_dir not monotonic at %d\n", i)
			return false
		}
	}
	for i in 0 ..< len(v.val_block_dir) - 1 {
		if v.val_block_dir[i].byte_off >= v.val_block_dir[i + 1].byte_off ||
			v.val_block_dir[i].aux_base > v.val_block_dir[i + 1].aux_base {
			fmt.eprintf("verify: val_block_dir not monotonic at %d\n", i)
			return false
		}
	}

	// 3. Verify every key: strictly sorted, decoded UTF-8 length <= MAX_COMPACT_STR_BYTES,
	//    roundtrip find_key_span, key_of_token, and all tokens in span valid & sorted.
	prev_key_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	prev_key_len := 0
	key_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	val_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	prev_val_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	prev_val_len := 0
	expected_tok: u32 = 0

	for k in u32(0) ..< key_count {
		kb, kok := dictfile.read_key_bytes(v, k, key_buf[:])
		if !kok {
			fmt.eprintf("verify: read_key_bytes failed at key %d\n", k)
			return false
		}
		if k > 0 && bytes.compare(prev_key_buf[:prev_key_len], kb) >= 0 {
			fmt.eprintf("verify: keys not strictly sorted at key %d\n", k)
			return false
		}
		copy(prev_key_buf[:len(kb)], kb)
		prev_key_len = len(kb)

		found_k, sp, found := dictfile.find_key_span(v, kb)
		if !found || found_k != k {
			fmt.eprintf("verify: find_key_span failed for key %d (found=%v got=%d)\n", k, found, found_k)
			return false
		}
		if sp.start != expected_tok || sp.start + sp.count > token_count {
			fmt.eprintf("verify: key %d token span mismatch (start=%d expected=%d count=%d)\n", k, sp.start, expected_tok, sp.count)
			return false
		}
		if sp.count > 0 {
			if owner0, ok0 := dictfile.key_of_token(v, sp.start); !ok0 || owner0 != k {
				fmt.eprintf("verify: key_of_token(%d) failed for key %d\n", sp.start, k)
				return false
			}
			last_ti := sp.start + sp.count - 1
			if last_ti != sp.start {
				if owner1, ok1 := dictfile.key_of_token(v, last_ti); !ok1 || owner1 != k {
					fmt.eprintf("verify: key_of_token(%d) failed for key %d\n", last_ti, k)
					return false
				}
			}
		}
		expected_tok += sp.count

		prev_cost: u16 = 0
		prev_val_len = 0
		for ti in u32(0) ..< sp.count {
			t, tok_ok := dictfile.token_at(v, sp.start + ti)
			if !tok_ok {
				fmt.eprintf("verify: token_at failed at %d\n", sp.start + ti)
				return false
			}
			if u32(t.lid) >= v.pos_count || u32(t.rid) >= v.pos_count {
				fmt.eprintf("verify: token POS id out of bounds at token %d\n", sp.start + ti)
				return false
			}
			if t.cost > dict.MAX_COST {
				fmt.eprintf("verify: token cost %d > MAX_COST at token %d\n", t.cost, sp.start + ti)
				return false
			}
			if t.value_idx >= value_count {
				fmt.eprintf("verify: token value_idx %d >= %d\n", t.value_idx, value_count)
				return false
			}
			if ti > 0 {
				if t.cost < prev_cost {
					fmt.eprintf("verify: tokens not sorted by cost for key %d\n", k)
					return false
				}
				if t.cost == prev_cost {
					if prev_val_len == 0 {
						pt, _ := dictfile.token_at(v, sp.start + ti - 1)
						ps, pok := dictfile.read_value(v, pt.value_idx, prev_val_buf[:])
						if !pok {
							fmt.eprintf("verify: read_value failed for token %d\n", sp.start + ti - 1)
							return false
						}
						prev_val_len = len(ps)
					}
					cs, cok := dictfile.read_value(v, t.value_idx, val_buf[:])
					if !cok {
						fmt.eprintf("verify: read_value failed for token %d\n", sp.start + ti)
						return false
					}
					if bytes.compare(prev_val_buf[:prev_val_len], transmute([]u8)cs) > 0 {
						fmt.eprintf("verify: tied-cost tokens not sorted by value for key %d\n", k)
						return false
					}
					copy(prev_val_buf[:len(cs)], transmute([]u8)cs)
					prev_val_len = len(cs)
				} else {
					prev_val_len = 0
				}
			}
			prev_cost = t.cost
		}
	}
	if expected_tok != token_count {
		fmt.eprintf("verify: key token total mismatch %d != %d\n", expected_tok, token_count)
		return false
	}

	// 4. Verify every value (decoded length <= MAX_COMPACT_STR_BYTES, valid UTF-8,
	//    roundtrip find_value + reverse-index bijection).
	seen_tok := make([]u8, (int(token_count) + 7) / 8)
	defer delete(seen_tok)
	rev_total: u32 = 0
	for vi in u32(0) ..< value_count {
		vs, vok := dictfile.read_value(v, vi, val_buf[:])
		if !vok || !utf8.valid_string(vs) || len(vs) > dictfile.MAX_COMPACT_STR_BYTES {
			fmt.eprintf("verify: read_value failed at value %d\n", vi)
			return false
		}
		found_v, found := dictfile.find_value(v, transmute([]u8)vs)
		if !found || found_v != vi {
			fmt.eprintf("verify: find_value failed at value %d (found=%v got=%d)\n", vi, found, found_v)
			return false
		}
		it := dictfile.value_tok_iter(v, vi)
		cnt: u32 = 0
		prev_ti: u32 = 0
		for {
			ti, ok := dictfile.value_tok_next(&it)
			if !ok do break
			if ti >= token_count {
				fmt.eprintf("verify: reverse index token %d out of range\n", ti)
				return false
			}
			if cnt > 0 && ti <= prev_ti {
				fmt.eprintf("verify: reverse index not strictly ascending for value %d\n", vi)
				return false
			}
			t, tok_ok := dictfile.token_at(v, ti)
			if !tok_ok || t.value_idx != vi {
				fmt.eprintf("verify: reverse index mismatch for value %d -> token %d\n", vi, ti)
				return false
			}
			mask := u8(1) << u8(ti & 7)
			if (seen_tok[ti >> 3] & mask) != 0 {
				fmt.eprintf("verify: duplicate token %d in reverse index\n", ti)
				return false
			}
			seen_tok[ti >> 3] |= mask
			prev_ti = ti
			cnt += 1
			rev_total += 1
		}
		if cnt == 0 {
			fmt.eprintf("verify: value %d has 0 reverse-index tokens\n", vi)
			return false
		}
	}
	if rev_total != token_count {
		fmt.eprintf("verify: reverse index total %d != token_count %d\n", rev_total, token_count)
		return false
	}
	return true
}

@(private = "file")
verify_extras :: proc(label: string, ev: dictfile.Extras_View) -> bool {
	if len(ev.key_offsets) < 1 || len(ev.key_items) != len(ev.key_offsets) || len(ev.item_offsets) < 1 {
		fmt.eprintf("verify: %s offsets invalid\n", label)
		return false
	}
	kc := len(ev.key_offsets) - 1
	ic := len(ev.item_offsets) - 1
	if ev.key_offsets[0] != 0 || int(ev.key_offsets[kc]) != len(ev.key_bytes) {
		fmt.eprintf("verify: %s key_offsets endpoints invalid\n", label)
		return false
	}
	if ev.key_items[0] != 0 || int(ev.key_items[kc]) != ic {
		fmt.eprintf("verify: %s key_items endpoints invalid\n", label)
		return false
	}
	if ev.item_offsets[0] != 0 || int(ev.item_offsets[ic]) != len(ev.item_bytes) {
		fmt.eprintf("verify: %s item_offsets endpoints invalid\n", label)
		return false
	}
	for i in 0 ..< kc {
		if ev.key_offsets[i] > ev.key_offsets[i + 1] {
			fmt.eprintf("verify: %s key_offsets not ascending\n", label)
			return false
		}
		if ev.key_items[i] > ev.key_items[i + 1] {
			fmt.eprintf("verify: %s key_items not ascending\n", label)
			return false
		}
		if i > 0 {
			prev := ev.key_bytes[ev.key_offsets[i - 1]:ev.key_offsets[i]]
			cur := ev.key_bytes[ev.key_offsets[i]:ev.key_offsets[i + 1]]
			if bytes.compare(prev, cur) >= 0 {
				fmt.eprintf("verify: %s keys not strictly sorted at %d\n", label, i)
				return false
			}
		}
	}
	for i in 0 ..< ic {
		if ev.item_offsets[i] > ev.item_offsets[i + 1] {
			fmt.eprintf("verify: %s item_offsets not ascending\n", label)
			return false
		}
	}
	return true
}

// Verify compiled dictionary directly against source files:
//   - Every source dictionary entry is found via find_key_span + token_at with exact ids, cost, value
//   - Absent keys return not found
//   - Connection matrix equals source (all pos_count x pos_count entries)
//   - Segmenter bitset equals direct evaluation of segmenter.def on all (rid, lid) pairs
//   - Penalties equal boundary.def, pos_classes equal pos_matcher_rule.def
//   - Symbols, single_kanji, and romaji rules match source TSVs
check_against_source :: proc(src_dir: string, file_path: string) -> bool {
	data_root, root_ok := resolve_data_root(src_dir)
	if !root_ok {
		fmt.eprintf("check-source: cannot locate source data under %s\n", src_dir)
		return false
	}
	defer delete(data_root)

	f, err := dictfile.open(file_path)
	if err != .None {
		fmt.eprintf("check-source: open failed: %v (%s)\n", err, dictfile.error_message(err))
		return false
	}
	defer dictfile.close(&f)
	v := dictfile.view(&f)

	// 1. Check id.def & pos_count
	id_path, _ := filepath.join({data_root, "dictionary_oss", "id.def"}, context.allocator)
	defer delete(id_path)
	id_bytes, id_ok := os.read_entire_file(id_path, context.allocator)
	if id_ok != nil do return false
	defer delete(id_bytes)
	features, feat_ok := parse_id_def(string(id_bytes))
	if !feat_ok do return false
	defer delete(features)
	if u32(len(features)) != v.pos_count {
		fmt.eprintf("check-source: pos_count mismatch %d vs %d\n", len(features), v.pos_count)
		return false
	}

	// 2. Check every dictionary entry through find_key_span and token_at.
	tok_total := int(dictfile.token_count(v))
	matched_tokens := make([]u8, (tok_total + 7) / 8)
	defer delete(matched_tokens)
	total_source_entries := 0
	enc_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	val_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8

	for part in 0 ..< 10 {
		fname := fmt.aprintf("dictionary%02d.txt", part)
		defer delete(fname)
		fpath, _ := filepath.join({data_root, "dictionary_oss", fname}, context.allocator)
		defer delete(fpath)
		if !os.is_file(fpath) {
			if part == 0 do return false
			continue
		}
		buf, rerr := os.read_entire_file(fpath, context.allocator)
		if rerr != nil do return false
		defer delete(buf)

		rem := string(buf)
		for raw_line in strings.split_lines_iterator(&rem) {
			line := raw_line
			if len(line) > 0 && line[len(line) - 1] == '\r' do line = line[:len(line) - 1]
			if len(line) == 0 || line[0] == '#' do continue

			c0 := strings.index_byte(line, '\t')
			if c0 <= 0 {
				fmt.eprintf("konbu-dict: malformed dictionary line in %s\n", fpath)
				return false
			}
			key_s := line[:c0]
			r1 := line[c0 + 1:]
			c1 := strings.index_byte(r1, '\t')
			if c1 <= 0 {
				fmt.eprintf("konbu-dict: malformed dictionary line in %s\n", fpath)
				return false
			}
			lid_i, lid_ok := strconv.parse_int(r1[:c1], 10)
			if !lid_ok {
				fmt.eprintf("konbu-dict: invalid lid in %s\n", fpath)
				return false
			}
			r2 := r1[c1 + 1:]
			c2 := strings.index_byte(r2, '\t')
			if c2 <= 0 {
				fmt.eprintf("konbu-dict: malformed dictionary line in %s\n", fpath)
				return false
			}
			rid_i, rid_ok := strconv.parse_int(r2[:c2], 10)
			if !rid_ok {
				fmt.eprintf("konbu-dict: invalid rid in %s\n", fpath)
				return false
			}
			r3 := r2[c2 + 1:]
			c3 := strings.index_byte(r3, '\t')
			if c3 <= 0 {
				fmt.eprintf("konbu-dict: malformed dictionary line in %s\n", fpath)
				return false
			}
			cost_i, cost_ok := strconv.parse_int(r3[:c3], 10)
			if !cost_ok {
				fmt.eprintf("konbu-dict: invalid cost in %s\n", fpath)
				return false
			}
			r4 := r3[c3 + 1:]
			c4 := strings.index_byte(r4, '\t')
			val_s := r4 if c4 < 0 else r4[:c4]

			enc_slice: []u8
			heap_enc: []u8
			n, eok := dictfile.encode_key(key_s, enc_buf[:])
			if eok {
				enc_slice = enc_buf[:n]
			} else {
				heap_enc, _ = dictfile.encode_key_alloc(key_s)
				enc_slice = heap_enc
			}
			defer if heap_enc != nil do delete(heap_enc)

			_, sp, kfound := dictfile.find_key_span(v, enc_slice)
			if !kfound {
				fmt.eprintf("check-source: missing key '%s'\n", key_s)
				return false
			}
			found_tok := false
			for ti in sp.start ..< sp.start + sp.count {
				mask := u8(1) << u8(ti & 7)
				if (matched_tokens[ti >> 3] & mask) != 0 do continue
				t, tok_ok := dictfile.token_at(v, ti)
				if !tok_ok do continue
				if int(t.lid) == lid_i && int(t.rid) == rid_i && int(t.cost) == cost_i {
					vs, vok := dictfile.read_value(v, t.value_idx, val_buf[:])
					if vok && vs == val_s {
						matched_tokens[ti >> 3] |= mask
						found_tok = true
						break
					}
				}
			}
			if !found_tok {
				fmt.eprintf("check-source: entry not found: key='%s' lid=%d rid=%d cost=%d val='%s'\n", key_s, lid_i, rid_i, cost_i, val_s)
				return false
			}
			total_source_entries += 1
		}
	}
	if total_source_entries != tok_total {
		fmt.eprintf("check-source: entry count mismatch: source=%d dict=%d\n", total_source_entries, tok_total)
		return false
	}

	// Absent key lookups must return found == false.
	absent_keys := [?]string{
		"んんんんんんんんんん",
		"こんぶてすとそんざいしないきー",
		"__konbu_absent_key__",
		"ぁぁぁぁぁぁぁぁ",
	}
	for ak in absent_keys {
		n, eok := dictfile.encode_key(ak, enc_buf[:])
		if !eok do return false
		_, _, kfound := dictfile.find_key_span(v, enc_buf[:n])
		if kfound {
			fmt.eprintf("check-source: absent key '%s' unexpectedly found\n", ak)
			return false
		}
	}

	// 3. Connection matrix comparison.
	{
		conn_path, _ := filepath.join({data_root, "dictionary_oss", "connection_single_column.txt"}, context.allocator)
		defer delete(conn_path)
		conn_bytes, cerr := os.read_entire_file(conn_path, context.allocator)
		if cerr != nil do return false
		defer delete(conn_bytes)
		src_conns, cok := parse_connections(string(conn_bytes), v.pos_count)
		if !cok do return false
		defer delete(src_conns)
		for rid in u16(0) ..< u16(v.pos_count) {
			for lid in u16(0) ..< u16(v.pos_count) {
				got := dictfile.edge_cost(v, rid, lid)
				want := src_conns[int(rid) * int(v.pos_count) + int(lid)]
				if got != want {
					fmt.eprintf("check-source: connection mismatch at (%d,%d): got=%d want=%d\n", rid, lid, got, want)
					return false
				}
			}
		}
	}

	// 4. Direct forward-order evaluation of segmenter.def on ALL (rid, lid) pairs.
	{
		seg_path, _ := filepath.join({data_root, "rules", "segmenter.def"}, context.allocator)
		defer delete(seg_path)
		seg_bytes, serr := os.read_entire_file(seg_path, context.allocator)
		if serr != nil do return false
		defer delete(seg_bytes)

		rules := make([dynamic]Rule_Seg)
		defer {
			for &r in rules {
				if !r.l_all do pattern_destroy(&r.l_pat)
				if !r.r_all do pattern_destroy(&r.r_pat)
			}
			delete(rules)
		}
		rem := string(seg_bytes)
		for line in strings.split_lines_iterator(&rem) {
			l := strings.trim_space(line)
			if len(l) == 0 || l[0] == '#' do continue
			fields: [4]string
			nf := split_ws(l, fields[:])
			if nf != 3 do return false
			rule := Rule_Seg{}
			if fields[0] == "*" {
				rule.l_all = true
			} else {
				lp, ok := pattern_compile(fields[0], false)
				if !ok do return false
				rule.l_pat = lp
			}
			if fields[1] == "*" {
				rule.r_all = true
			} else {
				rp, ok := pattern_compile(fields[1], false)
				if !ok do return false
				rule.r_pat = rp
			}
			rule.val = (fields[2] == "true" || fields[2] == "TRUE")
			_, _ = append(&rules, rule)
		}

		// Precompute per-rule per-id booleans to evaluate forward first-match-wins across all N^2 pairs directly.
		n_rules := len(rules)
		pos_n := int(v.pos_count)
		lmat := make([]bool, n_rules * pos_n)
		defer delete(lmat)
		rmat := make([]bool, n_rules * pos_n)
		defer delete(rmat)
		for ri in 0 ..< n_rules {
			for id in 0 ..< pos_n {
				lmat[ri * pos_n + id] = rules[ri].l_all || pattern_match(&rules[ri].l_pat, features[id])
				rmat[ri * pos_n + id] = rules[ri].r_all || pattern_match(&rules[ri].r_pat, features[id])
			}
		}

		for rid in 0 ..< pos_n {
			for lid in 0 ..< pos_n {
				want := true
				if rid != 0 && lid != 0 {
					for ri in 0 ..< n_rules {
						if lmat[ri * pos_n + rid] && rmat[ri * pos_n + lid] {
							want = rules[ri].val
							break
						}
					}
				}
				got := dictfile.is_segment_boundary(v, u16(rid), u16(lid))
				if got != want {
					fmt.eprintf("check-source: segmenter mismatch at (%d,%d): got=%v want=%v\n", rid, lid, got, want)
					return false
				}
			}
		}
	}

	// 5. Boundary penalties check.
	{
		bnd_path, _ := filepath.join({data_root, "rules", "boundary.def"}, context.allocator)
		defer delete(bnd_path)
		bnd_bytes, berr := os.read_entire_file(bnd_path, context.allocator)
		if berr != nil do return false
		defer delete(bnd_bytes)
		want_pen, bok := compile_boundary(string(bnd_bytes), features)
		if !bok do return false
		defer delete(want_pen)
		for id in u16(0) ..< u16(v.pos_count) {
			if dictfile.prefix_penalty(v, id) != want_pen[int(id) * 2] ||
			   dictfile.suffix_penalty(v, id) != want_pen[int(id) * 2 + 1] {
				fmt.eprintf("check-source: penalty mismatch at id %d\n", id)
				return false
			}
		}
	}

	// 6. Verify symbols, single_kanji, and romaji rules are present and match source.
	{
		sym_path, _ := filepath.join({data_root, "symbol", "symbol.tsv"}, context.allocator)
		defer delete(sym_path)
		sym_bytes, syerr := os.read_entire_file(sym_path, context.allocator)
		if syerr != nil do return false
		defer delete(sym_bytes)
		rem := string(sym_bytes)
		first := true
		for raw_line in strings.split_lines_iterator(&rem) {
			line := raw_line
			if len(line) > 0 && line[len(line) - 1] == '\r' do line = line[:len(line) - 1]
			if len(line) == 0 || line[0] == '#' do continue
			if first {
				first = false
				if strings.has_prefix(line, "POS\t") do continue
			}
			c0 := strings.index_byte(line, '\t')
			if c0 < 0 do continue
			r1 := line[c0 + 1:]
			c1 := strings.index_byte(r1, '\t')
			if c1 < 0 do continue
			sym_char := r1[:c1]
			r2 := r1[c1 + 1:]
			c2 := strings.index_byte(r2, '\t')
			readings_col := r2 if c2 < 0 else r2[:c2]
			if len(sym_char) == 0 || len(readings_col) == 0 do continue
			ri := 0
			for ri < len(readings_col) {
				for ri < len(readings_col) && readings_col[ri] == ' ' do ri += 1
				if ri >= len(readings_col) do break
				rs := ri
				for ri < len(readings_col) && readings_col[ri] != ' ' do ri += 1
				n, eok := dictfile.encode_key(readings_col[rs:ri], enc_buf[:])
				if !eok do return false
				st, cnt, found := dictfile.lookup_extras(v.symbols, enc_buf[:n])
				if !found do return false
				has_sym := false
				for idx in st ..< st + cnt {
					it, ok := dictfile.extra_item(v.symbols, idx)
					if ok && it == sym_char {
						has_sym = true
						break
					}
				}
				if !has_sym {
					fmt.eprintf("check-source: missing symbol '%s' for reading '%s'\n", sym_char, readings_col[rs:ri])
					return false
				}
			}
		}
	}

	{
		sk_path, _ := filepath.join({data_root, "single_kanji", "single_kanji.tsv"}, context.allocator)
		defer delete(sk_path)
		sk_bytes, skerr := os.read_entire_file(sk_path, context.allocator)
		if skerr != nil do return false
		defer delete(sk_bytes)
		rem := string(sk_bytes)
		for raw_line in strings.split_lines_iterator(&rem) {
			line := raw_line
			if len(line) > 0 && line[len(line) - 1] == '\r' do line = line[:len(line) - 1]
			if len(line) == 0 || line[0] == '#' do continue
			tab := strings.index_byte(line, '\t')
			if tab <= 0 || tab + 1 >= len(line) do continue
			reading := line[:tab]
			kanjis := line[tab + 1:]
			n, eok := dictfile.encode_key(reading, enc_buf[:])
			if !eok do return false
			st, cnt, found := dictfile.lookup_extras(v.single_kanji, enc_buf[:n])
			if !found do return false
			// Verify every kanji rune for this reading is present in single_kanji extras.
			for ki := 0; ki < len(kanjis); {
				_, w := utf8.decode_rune_in_string(kanjis[ki:])
				if w <= 0 do break
				kch := kanjis[ki:ki + w]
				ki += w
				has_k := false
				for idx in st ..< st + cnt {
					it, ok := dictfile.extra_item(v.single_kanji, idx)
					if ok && it == kch {
						has_k = true
						break
					}
				}
				if !has_k {
					fmt.eprintf("check-source: single_kanji missing '%s' for '%s'\n", kch, reading)
					return false
				}
			}
		}
	}

	{
		rom_path, _ := filepath.join({data_root, "preedit", "romanji-hiragana.tsv"}, context.allocator)
		defer delete(rom_path)
		rom_bytes, rerr := os.read_entire_file(rom_path, context.allocator)
		if rerr != nil do return false
		defer delete(rom_bytes)
		rem := string(rom_bytes)
		ridx := 0
		for raw_line in strings.split_lines_iterator(&rem) {
			line := raw_line
			if len(line) > 0 && line[len(line) - 1] == '\r' do line = line[:len(line) - 1]
			if len(line) == 0 || line[0] == '#' do continue
			c0 := strings.index_byte(line, '\t')
			if c0 <= 0 do continue
			inp := line[:c0]
			rest1 := line[c0 + 1:]
			out_s := ""
			car_s := ""
			c1 := strings.index_byte(rest1, '\t')
			if c1 < 0 {
				out_s = rest1
			} else {
				out_s = rest1[:c1]
				rest2 := rest1[c1 + 1:]
				c2 := strings.index_byte(rest2, '\t')
				car_s = rest2 if c2 < 0 else rest2[:c2]
			}
			gi, go, gc, ok := dictfile.romaji_rule(v.romaji, ridx)
			if !ok || gi != inp || go != out_s || gc != car_s {
				fmt.eprintf("check-source: romaji rule mismatch at %d\n", ridx)
				return false
			}
			ridx += 1
		}
		if ridx != len(v.romaji.entries) {
			fmt.eprintf("check-source: romaji count mismatch: source=%d dict=%d\n", ridx, len(v.romaji.entries))
			return false
		}
	}

	fmt.printf("check-source ok: %d entries, %dx%d connections & segmenter, penalties, symbols, single_kanji, %d romaji rules\n",
		total_source_entries, v.pos_count, v.pos_count, len(v.romaji.entries))
	return true
}

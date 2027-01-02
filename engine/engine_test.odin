#+test
package engine

import "base:runtime"
import "core:bytes"
import "core:slice"
import "core:strings"
import "core:testing"
import "konbu:core/dict"
import "konbu:core/lattice"
import "konbu:dictfile"

@(private = "package")
Mock_Entry :: struct {
	key:   string,
	value: string,
	lid:   u16,
	rid:   u16,
	cost:  u16,
}

@(private = "package")
Mock_Extra :: struct {
	key:   string,
	items: []string,
}

@(private = "package")
Mock_Dict :: struct {
	view:              dictfile.View,
	key_bytes:         [dynamic]u8,
	key_offsets:       [dynamic]u32,
	key_slots:         []u32,
	key_tokens:        [dynamic]u32,
	tokens:            [dynamic]u64,
	value_bytes:       [dynamic]u8,
	value_offsets:     [dynamic]u32,
	value_slots:       []u32,
	value_tok_offsets: []u32,
	value_tok_indices: []u32,
	connections:       []i16,
	segmenter_bits:    []u8,
	penalties:         []u16,
	pos_classes:       []u64,
	pos_rule_entries:  [dynamic]dictfile.Pos_Rule_Entry,
	pos_rule_names:    [dynamic]u8,
	sym_key_offsets:   [dynamic]u32,
	sym_key_items:     [dynamic]u32,
	sym_item_offsets:  [dynamic]u32,
	sym_key_bytes:     [dynamic]u8,
	sym_item_bytes:    [dynamic]u8,
	sk_key_offsets:    [dynamic]u32,
	sk_key_items:      [dynamic]u32,
	sk_item_offsets:   [dynamic]u32,
	sk_key_bytes:      [dynamic]u8,
	sk_item_bytes:     [dynamic]u8,
}

@(private = "package")
mock_dict_destroy :: proc(m: ^Mock_Dict) {
	delete(m.key_bytes)
	delete(m.key_offsets)
	delete(m.key_slots)
	delete(m.key_tokens)
	delete(m.tokens)
	delete(m.value_bytes)
	delete(m.value_offsets)
	delete(m.value_slots)
	delete(m.value_tok_offsets)
	delete(m.value_tok_indices)
	delete(m.connections)
	delete(m.segmenter_bits)
	delete(m.penalties)
	delete(m.pos_classes)
	delete(m.pos_rule_entries)
	delete(m.pos_rule_names)
	delete(m.sym_key_offsets)
	delete(m.sym_key_items)
	delete(m.sym_item_offsets)
	delete(m.sym_key_bytes)
	delete(m.sym_item_bytes)
	delete(m.sk_key_offsets)
	delete(m.sk_key_items)
	delete(m.sk_item_offsets)
	delete(m.sk_key_bytes)
	delete(m.sk_item_bytes)
}

@(private = "file")
build_extras :: proc(
	extras: []Mock_Extra,
	ko: ^[dynamic]u32,
	ki: ^[dynamic]u32,
	io: ^[dynamic]u32,
	kb: ^[dynamic]u8,
	ib: ^[dynamic]u8,
) -> dictfile.Extras_View {
	Encoded_Extra :: struct {
		enc:   []u8,
		items: []string,
	}
	list := make([dynamic]Encoded_Extra, 0, len(extras))
	defer {
		for item in list {
			delete(item.enc)
		}
		delete(list)
	}
	for ex in extras {
		enc, _ := dictfile.encode_key_alloc(ex.key)
		append(&list, Encoded_Extra{enc = enc, items = ex.items})
	}
	slice.sort_by(list[:], proc(a, b: Encoded_Extra) -> bool {
		return bytes.compare(a.enc, b.enc) < 0
	})
	append(ko, 0)
	append(ki, 0)
	append(io, 0)
	for ex in list {
		append(kb, ..ex.enc)
		append(ko, u32(len(kb^)))
		for it in ex.items {
			append(ib, ..transmute([]u8)it)
			append(io, u32(len(ib^)))
		}
		append(ki, u32(len(io^) - 1))
	}
	return dictfile.Extras_View{
		key_offsets  = ko[:],
		key_items    = ki[:],
		item_offsets = io[:],
		key_bytes    = kb[:],
		item_bytes   = ib[:],
	}
}

@(private = "package")
build_mock_dict :: proc(
	pos_count: u32,
	entries: []Mock_Entry,
	symbols: []Mock_Extra = nil,
	single_kanji: []Mock_Extra = nil,
	with_counter_rules := false,
) -> Mock_Dict {
	m := Mock_Dict{}
	// POS IDs: 0=BOS/EOS, 1=Unknown, 2=Number, 3=GeneralNoun, 4=FirstName, 5=Particle, 6=SuggestOnly
	append(&m.key_offsets, 0)
	append(&m.key_tokens, 0)
	append(&m.value_offsets, 0)

	// Group entries by unique key and value.
	key_map := make(map[string]u32)
	defer delete(key_map)
	val_map := make(map[string]u32)
	defer delete(val_map)

	Key_Bucket :: struct {
		key:  string,
		toks: [dynamic]dict.Token,
	}
	buckets := make([dynamic]Key_Bucket)
	defer {
		for &b in buckets {
			delete(b.toks)
		}
		delete(buckets)
	}

	for ent in entries {
		vidx, vok := val_map[ent.value]
		if !vok {
			vidx = u32(len(m.value_offsets) - 1)
			append(&m.value_bytes, ..transmute([]u8)ent.value)
			append(&m.value_offsets, u32(len(m.value_bytes)))
			val_map[ent.value] = vidx
		}
		kidx, kok := key_map[ent.key]
		if !kok {
			kidx = u32(len(buckets))
			key_map[ent.key] = kidx
			append(&buckets, Key_Bucket{key = ent.key})
		}
		append(&buckets[kidx].toks, dict.Token{
			lid       = ent.lid,
			rid       = ent.rid,
			cost      = ent.cost,
			value_idx = vidx,
		})
	}

	// Sort tokens within each key by cost ASC, value_idx ASC.
	for &b in buckets {
		slice.sort_by(b.toks[:], proc(a, b: dict.Token) -> bool {
			if a.cost != b.cost do return a.cost < b.cost
			return a.value_idx < b.value_idx
		})
		enc, _ := dictfile.encode_key_alloc(b.key)
		append(&m.key_bytes, ..enc)
		delete(enc)
		append(&m.key_offsets, u32(len(m.key_bytes)))
		for t in b.toks {
			append(&m.tokens, dict.pack_token(t))
		}
		append(&m.key_tokens, u32(len(m.tokens)))
	}

	// Open-addressing hash tables (power-of-two capacity).
	kcap: u32 = 16
	for kcap < u32(len(buckets)) * 4 {
		kcap *= 2
	}
	m.key_slots = make([]u32, int(kcap))
	for ki in 0 ..< u32(len(buckets)) {
		ks := m.key_bytes[m.key_offsets[ki]:m.key_offsets[ki + 1]]
		pos := dict.key_hash(ks) & (kcap - 1)
		for m.key_slots[pos] != 0 {
			pos = (pos + 1) & (kcap - 1)
		}
		m.key_slots[pos] = ki + 1
	}

	nvals := u32(len(m.value_offsets) - 1)
	vcap: u32 = 16
	for vcap < nvals * 4 {
		vcap *= 2
	}
	m.value_slots = make([]u32, int(vcap))
	for vi in 0 ..< nvals {
		vs := m.value_bytes[m.value_offsets[vi]:m.value_offsets[vi + 1]]
		pos := dict.key_hash(vs) & (vcap - 1)
		for m.value_slots[pos] != 0 {
			pos = (pos + 1) & (vcap - 1)
		}
		m.value_slots[pos] = vi + 1
	}
	m.value_tok_offsets = make([]u32, int(nvals) + 1)
	m.value_tok_indices = make([]u32, len(m.tokens))
	{
		counts := make([]u32, int(nvals))
		defer delete(counts)
		for raw_tok in m.tokens {
			tok := dict.unpack_token(raw_tok)
			if tok.value_idx < nvals {
				counts[tok.value_idx] += 1
			}
		}
		acc: u32 = 0
		for vi in 0 ..< int(nvals) {
			m.value_tok_offsets[vi] = acc
			acc += counts[vi]
		}
		m.value_tok_offsets[nvals] = acc
		cursors := make([]u32, int(nvals))
		defer delete(cursors)
		copy(cursors, m.value_tok_offsets[:nvals])
		for raw_tok, ti in m.tokens {
			tok := dict.unpack_token(raw_tok)
			if tok.value_idx < nvals {
				pos := cursors[tok.value_idx]
				m.value_tok_indices[pos] = u32(ti)
				cursors[tok.value_idx] = pos + 1
			}
		}
	}

	pos_sq := int(pos_count * pos_count)
	m.connections = make([]i16, pos_sq)
	for i in 0 ..< pos_sq {
		m.connections[i] = 200
	}
	// Make noun -> particle cheap (50), particle -> noun moderate (100), BOS -> noun cheap (100).
	if pos_count >= 6 {
		m.connections[0 * int(pos_count) + 3] = 100
		m.connections[3 * int(pos_count) + 5] = 50
		m.connections[5 * int(pos_count) + 3] = 100
		m.connections[3 * int(pos_count) + 0] = 80
		m.connections[5 * int(pos_count) + 0] = 120
	}

	m.segmenter_bits = make([]u8, (pos_sq + 7) / 8)
	// Place segment boundaries between everything EXCEPT (Noun=3 -> Particle=5).
	for r in 0 ..< int(pos_count) {
		for l in 0 ..< int(pos_count) {
			if r == 3 && l == 5 {
				continue
			}
			bit_idx := u32(r) * pos_count + u32(l)
			m.segmenter_bits[bit_idx >> 3] |= (u8(1) << (bit_idx & 7))
		}
	}

	m.penalties = make([]u16, int(pos_count) * 2)
	m.pos_classes = make([]u64, int(pos_count))

	add_rule :: proc(m: ^Mock_Dict, name: string, first_id: u16, pos_id: int) {
		ri := len(m.pos_rule_entries)
		off := u32(len(m.pos_rule_names))
		append(&m.pos_rule_names, ..transmute([]u8)name)
		append(&m.pos_rule_entries, dictfile.Pos_Rule_Entry{
			name_off = u32le(off),
			name_len = u16le(len(name)),
			first_id = u16le(first_id),
		})
		if pos_id >= 0 && pos_id < len(m.pos_classes) {
			m.pos_classes[pos_id] |= (u64(1) << u64(ri))
		}
	}
	add_rule(&m, "Unknown", 1, 1)
	add_rule(&m, "Number", 2, 2)
	add_rule(&m, "GeneralNoun", 3, 3)
	add_rule(&m, "FirstName", 4, 4)
	add_rule(&m, "SuggestOnlyWord", 6, 6)
	if with_counter_rules {
		add_rule(&m, "KanjiNumber", 7, 7)
		add_rule(&m, "CounterSuffixWord", 8, 8)
	}

	sym_view := build_extras(symbols, &m.sym_key_offsets, &m.sym_key_items, &m.sym_item_offsets, &m.sym_key_bytes, &m.sym_item_bytes)
	sk_view := build_extras(single_kanji, &m.sk_key_offsets, &m.sk_key_items, &m.sk_item_offsets, &m.sk_key_bytes, &m.sk_item_bytes)

	m.view = dictfile.View{
		pos_count         = pos_count,
		key_bytes         = m.key_bytes[:],
		key_offsets       = m.key_offsets[:],
		key_slots         = m.key_slots,
		key_tokens        = m.key_tokens[:],
		tokens            = m.tokens[:],
		value_bytes       = m.value_bytes[:],
		value_offsets     = m.value_offsets[:],
		value_slots       = m.value_slots,
		value_tok_offsets = m.value_tok_offsets,
		value_tok_indices = m.value_tok_indices,
		connections       = m.connections,
		segmenter_bits    = m.segmenter_bits,
		penalties         = m.penalties,
		pos_classes       = m.pos_classes,
		pos_rules         = dictfile.Pos_Rules_View{
			entries    = m.pos_rule_entries[:],
			name_bytes = m.pos_rule_names[:],
		},
		symbols           = sym_view,
		single_kanji      = sk_view,
	}
	return m
}

// Exhaustive DFS enumeration of all tiling paths for differential testing against A* 16-best.
@(private = "file")
Enum_Cand :: struct {
	surface: string,
	cost:    i32,
}

@(private = "file")
dfs_enumerate :: proc(
	nodes: []lattice.Node,
	surf_offsets: []u32,
	surf_bytes: []u8,
	reading_len: u16,
	bos_rid: u16,
	eos_lid: u16,
	conns: []i16,
	penalties: []u16,
	pos_count: u32,
	cur_pos: u16,
	path: ^[dynamic]u32,
	best_by_surf: ^map[string]i32,
) {
	if cur_pos == reading_len {
		c := lattice.path_cost(nodes, path^[:], bos_rid, eos_lid, conns, penalties, pos_count)
		sb: strings.Builder
		strings.builder_init(&sb)
		for nid in path^ {
			strings.write_bytes(&sb, surf_bytes[surf_offsets[nid]:surf_offsets[nid + 1]])
		}
		s := strings.to_string(sb)
		if prev, exists := best_by_surf^[s]; exists {
			if c < prev {
				best_by_surf^[s] = c
			}
			delete(s)
		} else {
			best_by_surf^[s] = c
		}
		return
	}
	for nid in 0 ..< u32(len(nodes)) {
		nd := nodes[nid]
		if nd.start == cur_pos {
			append(path, nid)
			dfs_enumerate(nodes, surf_offsets, surf_bytes, reading_len, bos_rid, eos_lid, conns, penalties, pos_count, nd.end, path, best_by_surf)
			pop(path)
		}
	}
}

@(test)
test_differential_12_node_enumeration :: proc(t: ^testing.T) {
	// Test 20 generated lattices of up to 12 nodes with varying spans, POS IDs, costs, and duplicate surfaces.
	rng: u64 = 0x123456789ABCDEF1
	next_u32 :: proc(state: ^u64) -> u32 {
		x := state^
		x ~= x << 13
		x ~= x >> 7
		x ~= x << 17
		state^ = x
		return u32(x & 0xFFFFFFFF)
	}

	pos_count: u32 = 4
	conns: [16]i16
	penalties: [8]u16
	surf_pool := [?]string{"A", "B", "C", "AB", "BC", "X", "Y", "XY"}

	for trial in 0 ..< 20 {
		reading_len := u16(3 + (trial % 4)) // 3..6
		for i in 0 ..< 16 {
			conns[i] = i16(next_u32(&rng) % 500)
		}
		for i in 0 ..< 8 {
			penalties[i] = u16(next_u32(&rng) % 200)
		}

		// Build nodes grouped strictly by `end` in 1..reading_len, total <= 12 nodes.
		nodes: [12]lattice.Node
		end_offsets: [8]u32
		surf_offsets: [13]u32
		surf_bytes: [256]u8
		ncount: u32 = 0
		slen: u32 = 0
		end_offsets[0] = 0
		end_offsets[1] = 0

		for end_col := u16(1); end_col <= reading_len; end_col += 1 {
			end_offsets[end_col] = ncount
			// Always add a 1-char node [end_col-1, end_col) so the lattice is guaranteed reachable.
			if ncount < 12 {
				s_str := surf_pool[next_u32(&rng) % u32(len(surf_pool))]
				nodes[ncount] = lattice.Node{
					start = end_col - 1,
					end   = end_col,
					lid   = u16(1 + (next_u32(&rng) % 3)),
					rid   = u16(1 + (next_u32(&rng) % 3)),
					wcost = u16(next_u32(&rng) % 1000),
				}
				surf_offsets[ncount] = slen
				copy(surf_bytes[slen:], transmute([]u8)s_str)
				slen += u32(len(s_str))
				ncount += 1
			}
			// Add 1 or 2 extra random edges ending at `end_col` while total nodes <= 12.
			extra := int(1 + (next_u32(&rng) % 2))
			for _ in 0 ..< extra {
				if ncount >= 12 - u32(reading_len - end_col) {
					break
				}
				st := u16(next_u32(&rng) % u32(end_col))
				s_str := surf_pool[next_u32(&rng) % u32(len(surf_pool))]
				nodes[ncount] = lattice.Node{
					start = st,
					end   = end_col,
					lid   = u16(1 + (next_u32(&rng) % 3)),
					rid   = u16(1 + (next_u32(&rng) % 3)),
					wcost = u16(next_u32(&rng) % 1000),
				}
				surf_offsets[ncount] = slen
				copy(surf_bytes[slen:], transmute([]u8)s_str)
				slen += u32(len(s_str))
				ncount += 1
			}
			end_offsets[end_col + 1] = ncount
		}
		surf_offsets[ncount] = slen

		fwd_cost: [12]i32
		fwd_prev: [12]u32
		fr := lattice.forward(
			nodes[:ncount],
			end_offsets[:int(reading_len) + 2],
			reading_len,
			1,
			0,
			0,
			conns[:],
			penalties[:],
			pos_count,
			fwd_cost[:ncount],
			fwd_prev[:ncount],
		)
		testing.expect(t, fr.reachable)
		testing.expect(t, lattice.feasible(
			nodes[:ncount],
			end_offsets[:int(reading_len) + 2],
			reading_len,
			0,
			0,
			conns[:],
			penalties[:],
			pos_count,
			fwd_cost[:ncount],
			fr.best_cost,
		))

		// Full enumeration oracle.
		dfs_path := make([dynamic]u32)
		defer delete(dfs_path)
		best_by_surf := make(map[string]i32)
		defer {
			for k in best_by_surf {
				delete(k)
			}
			delete(best_by_surf)
		}
		dfs_enumerate(
			nodes[:ncount],
			surf_offsets[:ncount + 1],
			surf_bytes[:slen],
			reading_len,
			0,
			0,
			conns[:],
			penalties[:],
			pos_count,
			0,
			&dfs_path,
			&best_by_surf,
		)
		oracle := make([dynamic]Enum_Cand, 0, len(best_by_surf))
		defer delete(oracle)
		for k, v in best_by_surf {
			append(&oracle, Enum_Cand{surface = k, cost = v})
		}
		slice.sort_by(oracle[:], proc(a, b: Enum_Cand) -> bool {
			if a.cost != b.cost do return a.cost < b.cost
			return a.surface < b.surface
		})
		expected_n := min(len(oracle), 16)

		// Run backward A* via `lattice.next_best`.
		heap := make([]lattice.Heap_Entry, 1024)
		defer delete(heap)
		states := make([]lattice.Astar_State, 1024)
		defer delete(states)
		hsz: u32 = 0
		for u := end_offsets[reading_len]; u < end_offsets[reading_len + 1]; u += 1 {
			if fwd_cost[u] < lattice.INF_COST {
				un := nodes[u]
				g := i32(penalties[u32(un.rid) * 2 + 1]) + i32(conns[u32(un.rid) * pos_count])
				hsz = lattice.heap_push(heap, hsz, lattice.Heap_Entry{
					f_cost  = fwd_cost[u] + g,
					g_cost  = g,
					node_id = u,
					parent  = lattice.INVALID_NODE,
					depth   = 1,
				})
			}
		}

		seen_offsets: [65]u32
		seen_bytes: [2048]u8
		seen_count: u32 = 0
		seen_len: u32 = 0
		out_path: [64]u32
		out_surf: [256]u8
		sc: u32 = 0

		got := make([dynamic]Enum_Cand, 0, 16)
		defer {
			for g in got {
				delete(g.surface)
			}
			delete(got)
		}
		for len(got) < 16 && hsz > 0 {
			nb := lattice.next_best(
				nodes[:ncount],
				end_offsets[:int(reading_len) + 2],
				conns[:],
				pos_count,
				fwd_cost[:ncount],
				surf_offsets[:ncount + 1],
				surf_bytes[:slen],
				nil,
				seen_offsets[:seen_count + 1],
				seen_bytes[:seen_len],
				seen_count,
				heap,
				hsz,
				states,
				sc,
				lattice.MAX_POPS,
				out_path[:],
				out_surf[:],
			)
			hsz = nb.heap_size
			sc = nb.state_count
			if !nb.found do break
			testing.expect(t, lattice.path_ok(nodes[:ncount], out_path[:nb.path_len], reading_len))
			exact_cost := lattice.path_cost(nodes[:ncount], out_path[:nb.path_len], 0, 0, conns[:], penalties[:], pos_count)
			testing.expect_value(t, nb.total_cost, exact_cost)
			s_bytes := out_surf[:nb.surf_len]
			seen_offsets[seen_count] = seen_len
			copy(seen_bytes[seen_len:], s_bytes)
			seen_len += nb.surf_len
			seen_offsets[seen_count + 1] = seen_len
			seen_count += 1
			s_clone, _ := strings.clone(string(s_bytes))
			append(&got, Enum_Cand{surface = s_clone, cost = nb.total_cost})
		}

		testing.expect_value(t, len(got), expected_n)
		for i in 0 ..< min(len(got), expected_n) {
			testing.expect_value(t, got[i].cost, oracle[i].cost)
			oracle_cost, ok := best_by_surf[got[i].surface]
			testing.expect(t, ok)
			testing.expect_value(t, got[i].cost, oracle_cost)
		}
	}
}

@(test)
test_incremental_append_equals_full_rebuild :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "きょう", value = "今日", lid = 3, rid = 3, cost = 1000},
		{key = "きょう", value = "京", lid = 3, rid = 3, cost = 2200},
		{key = "きょうは", value = "共和", lid = 3, rid = 3, cost = 3500},
		{key = "は", value = "は", lid = 5, rid = 5, cost = 500},
		{key = "は", value = "葉", lid = 3, rid = 3, cost = 2000},
		{key = "いい", value = "良い", lid = 3, rid = 3, cost = 1200},
		{key = "いい", value = "いい", lid = 3, rid = 3, cost = 1100},
		{key = "てんき", value = "天気", lid = 3, rid = 3, cost = 900},
		{key = "てんき", value = "転機", lid = 3, rid = 3, cost = 2500},
		{key = "ねん", value = "年", lid = 3, rid = 3, cost = 800},
		{key = "2026", value = "二〇二六", lid = 2, rid = 2, cost = 100}, // must be rejected by protected span check!
		{key = "へんかん", value = "変換", lid = 3, rid = 3, cost = 900},
		{key = "すぎ", value = "杉", lid = 6, rid = 6, cost = 100}, // SuggestOnlyWord: must be skipped
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	e_inc, err1 := init(md.view)
	testing.expect_value(t, err1, runtime.Allocator_Error.None)
	defer destroy(&e_inc)

	e_full, err2 := init(md.view)
	testing.expect_value(t, err2, runtime.Allocator_Error.None)
	defer destroy(&e_full)

	readings := [?]string{
		"きょうはいいてんき",
		"2026ねん",
		"UTF-8へんかん",
		"カタカナへんかん",
		"コーヒーへんかん",
		"らーめん",
	}

	for reading in readings {
		reset(&e_inc)
		offs: [lattice.MAX_READING + 1]u32
		n_runes, rok := split_runes(reading, offs[:], int(lattice.MAX_READING))
		testing.expect(t, rok)

		for p in 1 ..= n_runes {
			prefix := reading[:offs[p]]
			r_inc, cerr1 := convert(&e_inc, prefix, nil, 0, MAX_CANDIDATES, true)
			testing.expect_value(t, cerr1, Error.None)
			defer free_convert_result(&r_inc)

			reset(&e_full)
			r_full, cerr2 := convert(&e_full, prefix, nil, 0, MAX_CANDIDATES, true)
			testing.expect_value(t, cerr2, Error.None)
			defer free_convert_result(&r_full)

			if p > 1 {
				testing.expect(t, r_inc.used_incremental)
			}
			testing.expect(t, r_inc.feasible_ok)
			testing.expect(t, r_full.feasible_ok)
			testing.expect_value(t, r_inc.path_ok_failures, u32(0))
			testing.expect_value(t, len(r_inc.candidates), len(r_full.candidates))
			testing.expect(t, len(r_inc.candidates) >= 1)

			for ci in 0 ..< min(len(r_inc.candidates), len(r_full.candidates)) {
				testing.expect_value(t, r_inc.candidates[ci].surface, r_full.candidates[ci].surface)
				testing.expect_value(t, r_inc.candidates[ci].cost, r_full.candidates[ci].cost)
				testing.expect(t, segments_match_reading(prefix, r_inc.candidates[ci].segs))
				testing.expect(t, verify_protected_spans(prefix, r_inc.candidates[ci].surface))
			}
		}
	}
}

@(test)
test_full_capacity_4096_fallback :: proc(t: ^testing.T) {
	// Fill regular capacity (4,032 nodes) on column 1, then ensure columns 2..64 still get fallback nodes
	// from the 64 reserved slots and produce a valid path accepted by `feasible` and `path_ok`.
	reading_len := lattice.MAX_READING // 64
	nodes := make([]lattice.Node, int(lattice.MAX_NODES))
	defer delete(nodes)
	end_offsets := make([]u32, int(reading_len) + 2)
	defer delete(end_offsets)
	surf_offsets := make([]u32, int(lattice.MAX_NODES) + 1)
	defer delete(surf_offsets)
	surf_bytes := make([]u8, int(lattice.MAX_NODES) * 4)
	defer delete(surf_bytes)

	ncount: u32 = 0
	slen: u32 = 0
	end_offsets[0] = 0
	end_offsets[1] = 0

	// Column 1: saturate all 4,032 regular slots.
	for i in 0 ..< lattice.MAX_REGULAR_NODES + 100 {
		ar := lattice.add_node(nodes, ncount, lattice.Node{
			start = 0,
			end   = 1,
			lid   = 1,
			rid   = 1,
			wcost = u16(100 + (i % 500)),
		}, false)
		if !ar.added {
			break
		}
		surf_offsets[ncount] = slen
		surf_bytes[slen] = 'a'
		slen += 1
		ncount = ar.count
	}
	testing.expect_value(t, ncount, lattice.MAX_REGULAR_NODES)
	end_offsets[2] = ncount

	// Columns 2..64: regular `add_node` MUST fail, fallback `add_node` MUST succeed (63 fallback nodes -> total 4,095 <= 4,096).
	for col := u16(2); col <= reading_len; col += 1 {
		end_offsets[col] = ncount
		reg_try := lattice.add_node(nodes, ncount, lattice.Node{start = col - 1, end = col, lid = 1, rid = 1, wcost = 10}, false)
		testing.expect(t, !reg_try.added)

		fb_try := lattice.add_node(nodes, ncount, lattice.Node{
			start = col - 1,
			end   = col,
			lid   = 1,
			rid   = 1,
			wcost = lattice.MAX_WORD_COST,
			flags = lattice.NODE_FLAG_FALLBACK,
		}, true)
		testing.expect(t, fb_try.added)
		surf_offsets[ncount] = slen
		surf_bytes[slen] = 'b'
		slen += 1
		ncount = fb_try.count
		end_offsets[col + 1] = ncount
	}
	surf_offsets[ncount] = slen
	testing.expect(t, ncount <= lattice.MAX_NODES)

	pos_count: u32 = 2
	conns := [4]i16{0, 10, 10, 10}
	penalties := [4]u16{0, 0, 0, 0}
	fwd_cost := make([]i32, int(ncount))
	defer delete(fwd_cost)
	fwd_prev := make([]u32, int(ncount))
	defer delete(fwd_prev)

	fr := lattice.forward(nodes[:ncount], end_offsets, reading_len, 1, 0, 0, conns[:], penalties[:], pos_count, fwd_cost, fwd_prev)
	testing.expect(t, fr.reachable)
	testing.expect(t, lattice.feasible(nodes[:ncount], end_offsets, reading_len, 0, 0, conns[:], penalties[:], pos_count, fwd_cost, fr.best_cost))

	// Reconstruct the optimal path via `fwd_prev` and verify `path_ok`.
	rev_path: [64]u32
	rlen: u32 = 0
	cur := fr.best_last
	for cur != lattice.INVALID_NODE && rlen < 64 {
		rev_path[rlen] = cur
		rlen += 1
		cur = fwd_prev[cur]
	}
	path: [64]u32
	for i in 0 ..< rlen {
		path[i] = rev_path[rlen - 1 - i]
	}
	testing.expect(t, lattice.path_ok(nodes[:ncount], path[:rlen], reading_len))
}

@(test)
test_segment_candidates_complete :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "あ", value = "亜", lid = 3, rid = 3, cost = 1000},
		{key = "あ", value = "阿", lid = 3, rid = 3, cost = 1200},
		{key = "まる", value = "丸", lid = 3, rid = 3, cost = 900},
	}
	symbols := [?]Mock_Extra{
		{key = "まる", items = {"○", "●", "◎"}},
	}
	single_kanji := [?]Mock_Extra{
		{key = "あ", items = {"亜", "娃", "阿", "哀"}},
	}
	md := build_mock_dict(7, entries[:], symbols[:], single_kanji[:])
	defer mock_dict_destroy(&md)

	e, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)

	has_surf :: proc(cands: []Seg_Candidate, target: string) -> bool {
		for c in cands {
			if c.surface == target do return true
		}
		return false
	}

	// 1. Hiragana segment with homophones + symbols + katakana transliterations.
	{
		cands, cerr := segment_candidates(&e, "まる")
		testing.expect_value(t, cerr, Error.None)
		defer free_seg_candidates(cands)
		testing.expect(t, has_surf(cands, "丸"))   // homophone
		testing.expect(t, has_surf(cands, "まる")) // hiragana
		testing.expect(t, has_surf(cands, "マル")) // full-width katakana
		testing.expect(t, has_surf(cands, "ﾏﾙ"))   // half-width katakana
		testing.expect(t, has_surf(cands, "○"))    // symbol
		testing.expect(t, has_surf(cands, "●"))    // symbol
	}

	// 2. Single kanji extras.
	{
		cands, cerr := segment_candidates(&e, "あ")
		testing.expect_value(t, cerr, Error.None)
		defer free_seg_candidates(cands)
		testing.expect(t, has_surf(cands, "亜"))
		testing.expect(t, has_surf(cands, "娃"))
		testing.expect(t, has_surf(cands, "哀"))
	}

	// 3. Digit segment: half-width, full-width, positional kanji, traditional numeral.
	{
		cands, cerr := segment_candidates(&e, "123")
		testing.expect_value(t, cerr, Error.None)
		defer free_seg_candidates(cands)
		testing.expect(t, has_surf(cands, "123"))
		testing.expect(t, has_surf(cands, "１２３"))
		testing.expect(t, has_surf(cands, "一二三"))
		testing.expect(t, has_surf(cands, "百二十三"))
	}

	// 4. ASCII Latin segment: half-width and full-width.
	{
		cands, cerr := segment_candidates(&e, "Abc")
		testing.expect_value(t, cerr, Error.None)
		defer free_seg_candidates(cands)
		testing.expect(t, has_surf(cands, "Abc"))
		testing.expect(t, has_surf(cands, "Ａｂｃ"))
	}
}

@(test)
test_constraints_resize_and_fixed :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "きょう", value = "今日", lid = 3, rid = 3, cost = 900},
		{key = "きょう", value = "京", lid = 3, rid = 3, cost = 1800},
		{key = "きょうと", value = "京都", lid = 4, rid = 4, cost = 500}, // FirstName/ProperNoun!
		{key = "と", value = "と", lid = 5, rid = 5, cost = 400},
		{key = "いく", value = "行く", lid = 3, rid = 3, cost = 800},
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	e, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)

	// Unconstrained: "きょうと" (cost 500) + "いく" -> "京都行く" (has_proper_noun = true).
	{
		res, cerr := convert(&e, "きょうといく", nil, 0, MAX_CANDIDATES, true)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect(t, res.feasible_ok)
		testing.expect(t, len(res.candidates) >= 1)
		testing.expect_value(t, res.candidates[0].surface, "京都行く")
		testing.expect(t, res.candidates[0].has_proper_noun)
	}

	// Resize constraint: force boundary at [0, 3) ("きょう"), preventing "きょうと" from spanning across 3.
	{
		c := [1]Constraint{{start = 0, end = 3, value = ""}}
		res, cerr := convert(&e, "きょうといく", c[:], 0, MAX_CANDIDATES, true)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect(t, res.feasible_ok)
		testing.expect(t, len(res.candidates) >= 1)
		testing.expect_value(t, res.candidates[0].surface, "今日と行く")
		testing.expect_value(t, res.candidates[0].segs[0].start, u16(0))
		testing.expect_value(t, res.candidates[0].segs[0].end, u16(3))
	}

	// Fixed-value constraint: fix [0, 3) to "京" (or arbitrary custom text).
	{
		c := [1]Constraint{{start = 0, end = 3, value = "京"}}
		res, cerr := convert(&e, "きょうといく", c[:], 0, MAX_CANDIDATES, true)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect(t, res.feasible_ok)
		testing.expect(t, len(res.candidates) >= 1)
		for cand in res.candidates {
			testing.expect(t, strings.has_prefix(cand.surface, "京"))
			testing.expect_value(t, cand.segs[0].surface, "京")
		}
	}

	// Second-round prefix filter (`convert_with_prefix`).
	{
		reset(&e)
		res, cerr := convert(&e, "きょうといく", nil, 0, 1, false)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect_value(t, len(res.candidates), 1)
		testing.expect_value(t, res.candidates[0].surface, "京都行く")

		extra_res, eerr := convert_with_prefix(&e, "今日", 4, SECOND_ROUND_MAX_POPS)
		testing.expect_value(t, eerr, Error.None)
		defer free_prefix_result(&extra_res)
		testing.expect_value(t, extra_res.path_ok_failures, u32(0))
		testing.expect(t, len(extra_res.candidates) >= 1)
		testing.expect(t, strings.has_prefix(extra_res.candidates[0].surface, "今日"))
	}
}

@(test)
test_transliteration_helpers :: proc(t: ^testing.T) {
	k, err1 := to_fullwidth_katakana("きょうー")
	testing.expect_value(t, err1, runtime.Allocator_Error.None)
	defer delete(k)
	testing.expect_value(t, k, "キョウー")

	h, err2 := to_hiragana("カタカナ")
	testing.expect_value(t, err2, runtime.Allocator_Error.None)
	defer delete(h)
	testing.expect_value(t, h, "かたかな")

	hk, err3 := to_halfwidth_katakana("がぎぐげごぱぴぷぺぽ")
	testing.expect_value(t, err3, runtime.Allocator_Error.None)
	defer delete(hk)
	testing.expect_value(t, hk, "ｶﾞｷﾞｸﾞｹﾞｺﾞﾊﾟﾋﾟﾌﾟﾍﾟﾎﾟ")

	kp, ok1, err4 := digits_to_kanji_positional("2026")
	testing.expect_value(t, err4, runtime.Allocator_Error.None)
	testing.expect(t, ok1)
	defer delete(kp)
	testing.expect_value(t, kp, "二〇二六")

	kn, ok2, err5 := digits_to_kanji_numeral("1024")
	testing.expect_value(t, err5, runtime.Allocator_Error.None)
	testing.expect(t, ok2)
	defer delete(kn)
	testing.expect_value(t, kn, "千二十四")

	testing.expect(t, verify_protected_spans("2026ねん", "2026年"))
	testing.expect(t, !verify_protected_spans("2026ねん", "２０２６年"))
	testing.expect(t, verify_protected_spans("UTF-8へんかん", "UTF-8変換"))
	testing.expect(t, !verify_protected_spans("UTF-8へんかん", "UTF8変換"))
}

@(test)
test_resize_grow_across_segmenter_boundary :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "きょう", value = "今日", lid = 3, rid = 3, cost = 1000},
		{key = "は", value = "は", lid = 5, rid = 5, cost = 500},
		{key = "いい", value = "いい", lid = 3, rid = 3, cost = 1100},
		{key = "てんき", value = "天気", lid = 3, rid = 3, cost = 900},
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	e, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)

	// Unconstrained: segmenter splits after particle "は" (5 -> 3) and after "いい" (3 -> 3):
	// [0, 4) "今日は" | [4, 6) "いい" | [6, 9) "天気".
	{
		res, cerr := convert(&e, "きょうはいいてんき", nil, 0, MAX_CANDIDATES, true)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect(t, res.feasible_ok)
		testing.expect_value(t, len(res.candidates[0].segs), 3)
		testing.expect_value(t, res.candidates[0].segs[0].start, u16(0))
		testing.expect_value(t, res.candidates[0].segs[0].end, u16(4))
		testing.expect_value(t, res.candidates[0].segs[1].start, u16(4))
		testing.expect_value(t, res.candidates[0].segs[1].end, u16(6))
		testing.expect_value(t, res.candidates[0].segs[2].start, u16(6))
		testing.expect_value(t, res.candidates[0].segs[2].end, u16(9))
	}

	// Grow [0, 4) -> [0, 6) across the internal (5 -> 3) segmenter boundary at rune 4.
	{
		c := [1]Constraint{{start = 0, end = 6, value = ""}}
		res, cerr := convert(&e, "きょうはいいてんき", c[:], 0, MAX_CANDIDATES, true)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect(t, res.feasible_ok)
		testing.expect(t, len(res.candidates) >= 1)
		top := res.candidates[0]
		testing.expect_value(t, len(top.segs), 2)
		testing.expect_value(t, top.segs[0].start, u16(0))
		testing.expect_value(t, top.segs[0].end, u16(6))
		testing.expect_value(t, top.segs[0].surface, "今日はいい")
		testing.expect_value(t, top.segs[1].start, u16(6))
		testing.expect_value(t, top.segs[1].end, u16(9))
		testing.expect_value(t, top.segs[1].surface, "天気")
		testing.expect(t, segments_match_reading("きょうはいいてんき", top.segs))
	}

	// Grow non-zero-start constraint [3, 9) across internal boundaries at runes 4 and 6.
	{
		c := [1]Constraint{{start = 3, end = 9, value = ""}}
		res, cerr := convert(&e, "きょうはいいてんき", c[:], 0, MAX_CANDIDATES, true)
		testing.expect_value(t, cerr, Error.None)
		defer free_convert_result(&res)
		testing.expect(t, res.feasible_ok)
		top := res.candidates[0]
		testing.expect_value(t, len(top.segs), 2)
		testing.expect_value(t, top.segs[0].start, u16(0))
		testing.expect_value(t, top.segs[0].end, u16(3))
		testing.expect_value(t, top.segs[1].start, u16(3))
		testing.expect_value(t, top.segs[1].end, u16(9))
		testing.expect(t, segments_match_reading("きょうはいいてんき", top.segs))
	}
}

@(test)
test_rerank_name_margin_only_when_name_replaced :: proc(t: ^testing.T) {
	// Candidate 0: "京都行く" = [0,4) "京都"(proper noun) + [4,6) "行く"
	// Candidate 1: "京都逝く" = [0,4) "京都"(proper noun unchanged) + [4,6) "逝く" (other segment changed)
	// Candidate 2: "今日と行く" = [0,3) "今日" + [3,4) "と" + [4,6) "行く" (proper noun replaced)
	segs0 := [2]Segment_Output{
		{start = 0, end = 4, reading = "きょうと", surface = "京都", has_proper_noun = true},
		{start = 4, end = 6, reading = "いく", surface = "行く", has_proper_noun = false},
	}
	segs1 := [2]Segment_Output{
		{start = 0, end = 4, reading = "きょうと", surface = "京都", has_proper_noun = true},
		{start = 4, end = 6, reading = "いく", surface = "逝く", has_proper_noun = false},
	}
	segs2 := [3]Segment_Output{
		{start = 0, end = 3, reading = "きょう", surface = "今日", has_proper_noun = false},
		{start = 3, end = 4, reading = "と", surface = "と", has_proper_noun = false},
		{start = 4, end = 6, reading = "いく", surface = "行く", has_proper_noun = false},
	}

	// Same dict cost (1000). Model prefers alt by 500 lp500 units (mix gain = +5000 < name_margin 15000).
	// Because Candidate 1 keeps "京都" unchanged, name_margin MUST NOT apply and Candidate 1 wins.
	{
		cands := [2]Candidate_Output{
			{surface = "京都行く", cost = 1000, segs = segs0[:], has_proper_noun = true},
			{surface = "京都逝く", cost = 1000, segs = segs1[:], has_proper_noun = true},
		}
		lp500s := [2]i32{-2000, -1500}
		choice := rerank_candidates(cands[:], lp500s[:], "きょうといく")
		testing.expect(t, choice.found)
		testing.expect_value(t, choice.idx, u32(1))
	}

	// Candidate 2 replaces "京都" with "今日と". With the same +5000 mix gain (< 15000 name_margin),
	// name_margin MUST apply and Candidate 0 wins.
	{
		cands := [2]Candidate_Output{
			{surface = "京都行く", cost = 1000, segs = segs0[:], has_proper_noun = true},
			{surface = "今日と行く", cost = 1000, segs = segs2[:], has_proper_noun = false},
		}
		lp500s := [2]i32{-2000, -1500}
		choice := rerank_candidates(cands[:], lp500s[:], "きょうといく")
		testing.expect(t, choice.found)
		testing.expect_value(t, choice.idx, u32(0))
	}

	// With +20000 mix gain (> 15000 name_margin), Candidate 2 overcomes name_margin and wins.
	{
		cands := [2]Candidate_Output{
			{surface = "京都行く", cost = 1000, segs = segs0[:], has_proper_noun = true},
			{surface = "今日と行く", cost = 1000, segs = segs2[:], has_proper_noun = false},
		}
		lp500s := [2]i32{-3000, -1000}
		choice := rerank_candidates(cands[:], lp500s[:], "きょうといく")
		testing.expect(t, choice.found)
		testing.expect_value(t, choice.idx, u32(1))
	}
}

@(test)
test_katakana_prolonged_mark_run :: proc(t: ^testing.T) {
	entries := [?]Mock_Entry{
		{key = "へんかん", value = "変換", lid = 3, rid = 3, cost = 900},
	}
	md := build_mock_dict(7, entries[:])
	defer mock_dict_destroy(&md)

	e, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)

	// "コーヒー" is not in the mock dictionary, so it must form a single katakana run node [0, 4)
	// rather than 4 per-character fallbacks.
	res, cerr := convert(&e, "コーヒーへんかん", nil, 0, MAX_CANDIDATES, true)
	testing.expect_value(t, cerr, Error.None)
	defer free_convert_result(&res)
	testing.expect(t, res.feasible_ok)
	testing.expect(t, len(res.candidates) >= 1)
	top := res.candidates[0]
	testing.expect_value(t, top.surface, "コーヒー変換")
	testing.expect_value(t, top.path_len, u32(2))
	testing.expect_value(t, top.segs[0].start, u16(0))
	testing.expect_value(t, top.segs[0].end, u16(4))
	testing.expect_value(t, top.segs[0].surface, "コーヒー")
}

@(test)
test_surface_pool_reserves_fallback_bytes :: proc(t: ^testing.T) {
	md := build_mock_dict(7, nil)
	defer mock_dict_destroy(&md)

	e, err := init(md.view)
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)

	// Exhaust regular surface pool up to len(surf_bytes) - FALLBACK_SURF_RESERVE.
	e.surf_len = u32(len(e.surf_bytes) - FALLBACK_SURF_RESERVE)
	e.surf_offsets[0] = e.surf_len

	// Regular node MUST be rejected so reserved fallback bytes stay intact.
	reg_ok := push_lattice_node(&e, lattice.Node{start = 0, end = 1, lid = 1, rid = 1, wcost = 100}, "あ", false)
	testing.expect(t, !reg_ok)

	// All 64 fallback nodes (up to 4 bytes each = 256 bytes) MUST fit in the reserved tail.
	for col := u16(1); col <= lattice.MAX_READING; col += 1 {
		fb_ok := push_lattice_node(&e, lattice.Node{
			start = col - 1,
			end   = col,
			lid   = 1,
			rid   = 1,
			wcost = lattice.MAX_WORD_COST,
			flags = lattice.NODE_FLAG_FALLBACK,
		}, "𠀋", true) // 4-byte UTF-8 rune
		testing.expect(t, fb_ok)
	}
	testing.expect_value(t, e.surf_len, u32(len(e.surf_bytes)))
}

@(test)
test_unloaded_dict_returns_reading_fallback_without_lattice_fault :: proc(t: ^testing.T) {
	e, err := init(dictfile.View{})
	testing.expect_value(t, err, runtime.Allocator_Error.None)
	defer destroy(&e)

	testing.expect(t, !dict_loaded(e.dict))
	testing.expect(t, check_feasible(&e))

	// convert must return reading fallback cleanly without calling lattice.forward.
	res, cerr := convert(&e, "きょうはいい", nil, 0, MAX_CANDIDATES, true)
	testing.expect_value(t, cerr, Error.None)
	defer free_convert_result(&res)
	testing.expect(t, res.reading_fallback)
	testing.expect(t, res.feasible_ok)
	testing.expect_value(t, res.path_ok_failures, u32(0))
	testing.expect_value(t, len(res.candidates), 1)
	testing.expect_value(t, res.candidates[0].surface, "きょうはいい")
	testing.expect_value(t, len(res.candidates[0].segs), 1)
	testing.expect_value(t, res.candidates[0].segs[0].surface, "きょうはいい")
	testing.expect_value(t, res.candidates[0].segs[0].reading, "きょうはいい")

	// convert_with_prefix must return empty cleanly when dictionary is unloaded.
	extra_res, xerr := convert_with_prefix(&e, "今", 8)
	testing.expect_value(t, xerr, Error.None)
	testing.expect_value(t, len(extra_res.candidates), 0)
	testing.expect_value(t, extra_res.path_ok_failures, u32(0))

	// segment_candidates must return reading fallback as the sole kana candidate.
	sc, serr := segment_candidates(&e, "きょう")
	testing.expect_value(t, serr, Error.None)
	defer free_seg_candidates(sc)
	testing.expect_value(t, len(sc), 1)
	testing.expect_value(t, sc[0].surface, "きょう")
	testing.expect_value(t, sc[0].kind, Seg_Candidate_Kind.Hiragana)
}

// Helper: compress a dense `pos_count x pos_count` connection table into a v3 `Conn_Compact_View`.
@(private = "file")
build_compact_conns_for_test :: proc(
	conns: []i16,
	pos_count: u32,
) -> (
	cc: dictfile.Conn_Compact_View,
	mask: []u64,
	row_bases: []u32,
	row_modes: []i16,
	chunk_ranks: []u16,
	exc_vals: [dynamic]i16,
) {
	wpr := (pos_count + 63) / 64
	cpr := (wpr + 3) / 4
	mask = make([]u64, int(pos_count * wpr))
	row_bases = make([]u32, int(pos_count) + 1)
	row_modes = make([]i16, int(pos_count))
	chunk_ranks = make([]u16, int(pos_count * cpr))
	exc_vals = make([dynamic]i16)

	for r in u32(0) ..< pos_count {
		// Pick first column value as row mode (exactness holds for any mode choice).
		mode := conns[r * pos_count]
		row_modes[r] = mode
		row_bases[r] = u32(len(exc_vals))
		for c in u32(0) ..< pos_count {
			val := conns[r * pos_count + c]
			if val != mode {
				mask[r * wpr + (c >> 6)] |= (u64(1) << (c & 63))
				append(&exc_vals, val)
			}
		}
		row_ones: u32 = 0
		for wi in u32(0) ..< wpr {
			if (wi & 3) == 0 {
				chunk_ranks[r * cpr + (wi >> 2)] = u16(row_ones)
			}
			row_ones += dict.popcount64(mask[r * wpr + wi])
		}
	}
	row_bases[pos_count] = u32(len(exc_vals))
	cc = dictfile.Conn_Compact_View{
		words_per_row  = u16(wpr),
		chunks_per_row = u16(cpr),
		mask           = mask,
		row_bases      = row_bases,
		row_modes      = row_modes,
		chunk_ranks    = chunk_ranks,
		exc_vals       = exc_vals[:],
	}
	return
}

@(test)
test_compact_connections_local_pos_remap_parity :: proc(t: ^testing.T) {
	pos_count :: u32(200)
	entries := [?]Mock_Entry{
		{"あ", "亜", 10, 12, 400},
		{"あ", "阿", 14, 15, 420},
		{"い", "意", 20, 22, 350},
		{"い", "胃", 24, 25, 390},
		{"う", "宇", 140, 145, 300},
		{"あい", "愛", 30, 35, 250},
		{"あい", "藍", 150, 155, 290},
		{"あいう", "愛宇", 170, 175, 500},
	}
	md := build_mock_dict(pos_count, entries[:])
	defer mock_dict_destroy(&md)

	for r in u32(0) ..< pos_count {
		for c in u32(0) ..< pos_count {
			md.connections[r * pos_count + c] = i16(200 + (r % 5) * 10)
		}
	}
	md.connections[0 * pos_count + 30] = 50
	md.connections[35 * pos_count + 140] = 40
	md.connections[145 * pos_count + 0] = 60
	md.connections[12 * pos_count + 20] = 30
	md.connections[22 * pos_count + 140] = 25
	md.connections[180 * pos_count + 150] = 10 // non-zero bos_rid=180 prefers "藍" (lid=150)
	md.connections[155 * pos_count + 0] = 15

	cc, mask, row_bases, row_modes, chunk_ranks, exc_vals := build_compact_conns_for_test(md.connections, pos_count)
	defer {
		delete(mask); delete(row_bases); delete(row_modes); delete(chunk_ranks); delete(exc_vals)
	}

	v_flat := md.view
	v_comp := v_flat
	v_comp.connections = nil
	v_comp.compact_conns = true
	v_comp.conn_compact = cc

	ef, err1 := init(v_flat)
	testing.expect_value(t, err1, runtime.Allocator_Error.None)
	defer destroy(&ef)
	ec, err2 := init(v_comp)
	testing.expect_value(t, err2, runtime.Allocator_Error.None)
	defer destroy(&ec)

	// Incremental sequence + non-zero bos_rid + convert_with_prefix parity + top-1 certificate.
	cases := [?]struct {
		reading: string,
		bos:     u16,
	}{
		{"あ", 0},
		{"あい", 0},
		{"あいう", 0},
		{"あい", 180},
		{"あいう", 180},
	}
	for tc in cases {
		rf, e1 := convert(&ef, tc.reading, nil, tc.bos, 8, true)
		rc, e2 := convert(&ec, tc.reading, nil, tc.bos, 8, true)
		defer free_convert_result(&rf)
		defer free_convert_result(&rc)
		testing.expect_value(t, e1, Error.None)
		testing.expect_value(t, e2, Error.None)
		testing.expect(t, rf.feasible_ok && rc.feasible_ok)
		testing.expect(t, rf.optimal_certified && rc.optimal_certified)
		testing.expect_value(t, rc.used_incremental, rf.used_incremental)
		testing.expect_value(t, len(rc.candidates), len(rf.candidates))
		for i in 0 ..< min(len(rf.candidates), len(rc.candidates)) {
			testing.expect_value(t, rc.candidates[i].surface, rf.candidates[i].surface)
			testing.expect_value(t, rc.candidates[i].cost, rf.candidates[i].cost)
			testing.expect_value(t, len(rc.candidates[i].segs), len(rf.candidates[i].segs))
			for si in 0 ..< min(len(rf.candidates[i].segs), len(rc.candidates[i].segs)) {
				testing.expect_value(t, rc.candidates[i].segs[si].first_lid, rf.candidates[i].segs[si].first_lid)
				testing.expect_value(t, rc.candidates[i].segs[si].last_rid, rf.candidates[i].segs[si].last_rid)
			}
		}

		// Round-2 convert_with_prefix parity
		pf, pe1 := convert_with_prefix(&ef, "藍", 8)
		pc, pe2 := convert_with_prefix(&ec, "藍", 8)
		defer {
			for &c in pf.candidates do free_candidate_output(&c)
			delete(pf.candidates)
			for &c in pc.candidates do free_candidate_output(&c)
			delete(pc.candidates)
		}
		testing.expect_value(t, pe1, Error.None)
		testing.expect_value(t, pe2, Error.None)
		testing.expect_value(t, len(pc.candidates), len(pf.candidates))
		for i in 0 ..< min(len(pf.candidates), len(pc.candidates)) {
			testing.expect_value(t, pc.candidates[i].surface, pf.candidates[i].surface)
			testing.expect_value(t, pc.candidates[i].cost, pf.candidates[i].cost)
		}
	}
}

@(private = "file")
Fail_On_N_Alloc :: struct {
	backing:  runtime.Allocator,
	fail_all: bool,
}

@(private = "file")
fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	fa := (^Fail_On_N_Alloc)(allocator_data)
	if fa.fail_all && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
		return nil, .Out_Of_Memory
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, location)
}

@(test)
test_local_conns_grows_past_initial_stride_and_handles_oom :: proc(t: ^testing.T) {
	// pos_count = 320 so local_conns must grow from INITIAL_LOCAL_POS_STRIDE (128)
	// to 192 and 256 when > 128 and > 192 distinct POS IDs enter the active lattice.
	pos_count :: u32(320)
	kana := [?]string{
		"あ", "い", "う", "え", "お",
		"か", "き", "く", "け", "こ",
		"さ", "し", "す", "せ", "そ",
		"た", "ち", "つ", "て", "と",
		"な", "に", "ぬ", "ね", "の",
		"は", "ひ", "ふ", "へ", "ほ",
		"ま", "み", "む", "め", "も",
		"や", "ゆ", "よ", "ら", "り",
	}
	entries := make([dynamic]Mock_Entry)
	defer delete(entries)
	surf_pool := make([dynamic]string)
	defer {
		for s in surf_pool do delete(s)
		delete(surf_pool)
	}

	// Each of the 40 kana gets 3 tokens with distinct (lid, rid) pairs spanning POS IDs 1..240!
	// First 20 kana use POS IDs 1..120 (< 128); kana 20..39 use POS IDs 121..240 (crosses 128 and 192).
	for ki in 0 ..< len(kana) {
		for j in 0 ..< 3 {
			lid := u16(1 + ki * 6 + j * 2)
			rid := u16(1 + ki * 6 + j * 2 + 1)
			s := strings.concatenate({kana[ki], "漢"})
			if j == 1 {
				delete(s)
				s = strings.concatenate({kana[ki], "字"})
			} else if j == 2 {
				delete(s)
				s = strings.concatenate({kana[ki], "語"})
			}
			append(&surf_pool, s)
			append(&entries, Mock_Entry{
				key   = kana[ki],
				value = s,
				lid   = lid,
				rid   = rid,
				cost  = u16(300 + j * 40 + (ki % 7) * 5),
			})
		}
	}

	md := build_mock_dict(pos_count, entries[:])
	defer mock_dict_destroy(&md)
	// Populate non-uniform connection costs across all 320x320 entries so wrong remapping changes costs.
	for r in u32(0) ..< pos_count {
		for c in u32(0) ..< pos_count {
			base := i16(400)
			if ((r * 13 + c * 7) % 19) == 0 {
				base = i16(100 + ((r + c) % 97) * 3)
			}
			md.connections[r * pos_count + c] = base
		}
	}

	cc, mask, row_bases, row_modes, chunk_ranks, exc_vals := build_compact_conns_for_test(md.connections, pos_count)
	defer {
		delete(mask); delete(row_bases); delete(row_modes); delete(chunk_ranks); delete(exc_vals)
	}

	v_flat := md.view
	v_comp := v_flat
	v_comp.connections = nil
	v_comp.compact_conns = true
	v_comp.conn_compact = cc

	ef, err1 := init(v_flat)
	testing.expect_value(t, err1, runtime.Allocator_Error.None)
	defer destroy(&ef)

	fa := Fail_On_N_Alloc{backing = context.allocator, fail_all = false}
	fa_alloc := runtime.Allocator{procedure = fail_alloc_proc, data = &fa}
	ec, err2 := init(v_comp, fa_alloc)
	testing.expect_value(t, err2, runtime.Allocator_Error.None)
	defer destroy(&ec)
	testing.expect_value(t, ec.local_conns_stride, INITIAL_LOCAL_POS_STRIDE)

	// Build 18-kana prefix (< 128 active POS), then 28-kana (> 128), then 38-kana (> 192).
	r18 := strings.concatenate(kana[:18])
	defer delete(r18)
	r28 := strings.concatenate(kana[:28])
	defer delete(r28)
	r38 := strings.concatenate(kana[:38])
	defer delete(r38)

	// (a) Start below INITIAL_LOCAL_POS_STRIDE (128).
	{
		rf, e1 := convert(&ef, r18, nil, 0, 4, true)
		rc, e2 := convert(&ec, r18, nil, 0, 4, true)
		defer free_convert_result(&rf)
		defer free_convert_result(&rc)
		testing.expect_value(t, e1, Error.None)
		testing.expect_value(t, e2, Error.None)
		testing.expect(t, ec.local_pos_count < INITIAL_LOCAL_POS_STRIDE)
		testing.expect_value(t, ec.local_conns_stride, INITIAL_LOCAL_POS_STRIDE)
		testing.expect(t, rc.feasible_ok && rc.optimal_certified)
		testing.expect_value(t, rc.candidates[0].surface, rf.candidates[0].surface)
		testing.expect_value(t, rc.candidates[0].cost, rf.candidates[0].cost)
	}

	// (b) OOM during incremental growth past 128 must fail cleanly without corrupting stride/len invariant.
	{
		fa.fail_all = true
		rc_oom, oom_err := convert(&ec, r28, nil, 0, 4, true, context.allocator)
		fa.fail_all = false
		free_convert_result(&rc_oom)
		testing.expect_value(t, oom_err, Error.Out_Of_Memory)
		testing.expect(t, u64(ec.local_conns_stride) * u64(ec.local_conns_stride) <= u64(len(ec.local_conns)),
			"local_conns_stride must never exceed allocated local_conns capacity after OOM")
	}

	// (c) Incremental append crossing 128 -> 192 and then 192 -> 256!
	{
		reset(&ef)
		reset(&ec)
		rf0, _ := convert(&ef, r18, nil, 0, 4, true)
		rc0, _ := convert(&ec, r18, nil, 0, 4, true)
		free_convert_result(&rf0)
		free_convert_result(&rc0)

		rf1, e1 := convert(&ef, r28, nil, 0, 4, true)
		rc1, e2 := convert(&ec, r28, nil, 0, 4, true)
		defer free_convert_result(&rf1)
		defer free_convert_result(&rc1)
		testing.expect_value(t, e1, Error.None)
		testing.expect_value(t, e2, Error.None)
		testing.expect(t, rc1.used_incremental, "r18 -> r28 must use incremental append")
		testing.expect(t, ec.local_pos_count > INITIAL_LOCAL_POS_STRIDE)
		testing.expect(t, ec.local_conns_stride >= 192)
		testing.expect(t, rc1.feasible_ok && rc1.optimal_certified)
		testing.expect_value(t, rc1.candidates[0].surface, rf1.candidates[0].surface)
		testing.expect_value(t, rc1.candidates[0].cost, rf1.candidates[0].cost)

		rf2, e3 := convert(&ef, r38, nil, 0, 4, true)
		rc2, e4 := convert(&ec, r38, nil, 0, 4, true)
		defer free_convert_result(&rf2)
		defer free_convert_result(&rc2)
		testing.expect_value(t, e3, Error.None)
		testing.expect_value(t, e4, Error.None)
		testing.expect(t, rc2.used_incremental, "r28 -> r38 must use incremental append")
		testing.expect(t, ec.local_pos_count > 192)
		testing.expect(t, ec.local_conns_stride >= 256)
		testing.expect(t, rc2.feasible_ok && rc2.optimal_certified)
		testing.expect_value(t, len(rc2.candidates), len(rf2.candidates))
		for i in 0 ..< min(len(rf2.candidates), len(rc2.candidates)) {
			testing.expect_value(t, rc2.candidates[i].surface, rf2.candidates[i].surface)
			testing.expect_value(t, rc2.candidates[i].cost, rf2.candidates[i].cost)
		}
	}

	// (d) Shrink back to tiny non-prefix reading (stride resets to 128) then full-build regrow directly to >= 256.
	{
		rf_s, _ := convert(&ef, "い", nil, 0, 4, true)
		rc_s, _ := convert(&ec, "い", nil, 0, 4, true)
		defer free_convert_result(&rf_s)
		defer free_convert_result(&rc_s)
		testing.expect_value(t, ec.local_conns_stride, INITIAL_LOCAL_POS_STRIDE)
		testing.expect(t, rc_s.feasible_ok && rc_s.optimal_certified)

		rf_big, e1 := convert(&ef, r38, nil, 0, 4, true)
		rc_big, e2 := convert(&ec, r38, nil, 0, 4, true)
		defer free_convert_result(&rf_big)
		defer free_convert_result(&rc_big)
		testing.expect_value(t, e1, Error.None)
		testing.expect_value(t, e2, Error.None)
		testing.expect(t, !rc_big.used_incremental)
		testing.expect(t, ec.local_pos_count > 192)
		testing.expect(t, ec.local_conns_stride >= 256)
		testing.expect(t, rc_big.feasible_ok && rc_big.optimal_certified)
		testing.expect_value(t, rc_big.candidates[0].surface, rf_big.candidates[0].surface)
		testing.expect_value(t, rc_big.candidates[0].cost, rf_big.candidates[0].cost)
	}
}

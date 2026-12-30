#+test
package lattice

import "core:testing"

@(test)
test_add_node_reserves_fallback_slots :: proc(t: ^testing.T) {
	nodes := make([]Node, MAX_NODES)
	defer delete(nodes)

	n := Node{start = 0, end = 1, lid = 0, rid = 0, wcost = 100}
	r_ok := add_node(nodes, MAX_REGULAR_NODES - 1, n, false)
	testing.expect(t, r_ok.added)
	testing.expect_value(t, r_ok.count, MAX_REGULAR_NODES)

	// Regular node rejected once reserved fallback zone is reached.
	r_rej := add_node(nodes, MAX_REGULAR_NODES, n, false)
	testing.expect(t, !r_rej.added)
	testing.expect_value(t, r_rej.count, MAX_REGULAR_NODES)

	// Fallback node accepted into reserved zone.
	r_fb := add_node(nodes, MAX_REGULAR_NODES, n, true)
	testing.expect(t, r_fb.added)
	testing.expect_value(t, r_fb.count, MAX_REGULAR_NODES + 1)

	// Full lattice rejects even fallback nodes.
	r_full := add_node(nodes, MAX_NODES, n, true)
	testing.expect(t, !r_full.added)
}

@(test)
test_heap_push_pop_sorted :: proc(t: ^testing.T) {
	heap: [16]Heap_Entry
	sz: u32 = 0
	vals := [7]i32{42, 10, 35, 5, 10, 99, 1}
	for v, i in vals {
		sz = heap_push(heap[:], sz, Heap_Entry{f_cost = v, node_id = u32(i)})
	}
	testing.expect_value(t, sz, u32(7))

	prev: i32 = -1
	for _ in 0 ..< 7 {
		res := heap_pop(heap[:], sz)
		testing.expect(t, res.ok)
		testing.expect(t, res.entry.f_cost >= prev)
		prev = res.entry.f_cost
		sz = res.size
	}
	testing.expect_value(t, sz, u32(0))
	empty := heap_pop(heap[:], sz)
	testing.expect(t, !empty.ok)
}

@(test)
test_forward_feasible_path_cost_and_next_best :: proc(t: ^testing.T) {
	// 2-char reading:
	// Node 0: [0,1) lid=1 rid=1 wcost=100 ("A")
	// Node 1: [0,1) lid=1 rid=1 wcost=200 ("B")
	// Node 2: [1,2) lid=1 rid=1 wcost=150 ("C")
	// Node 3: [0,2) lid=1 rid=1 wcost=400 ("AC")  -- duplicate surface with 0+2!
	// Node 4: [0,2) lid=1 rid=1 wcost=350 ("D")
	nodes := [5]Node{
		{start = 0, end = 1, lid = 1, rid = 1, wcost = 100},
		{start = 0, end = 1, lid = 1, rid = 1, wcost = 200},
		{start = 1, end = 2, lid = 1, rid = 1, wcost = 150},
		{start = 0, end = 2, lid = 1, rid = 1, wcost = 400},
		{start = 0, end = 2, lid = 1, rid = 1, wcost = 350},
	}
	// Grouped by end: end=0 -> [0,0), end=1 -> [0,2), end=2 -> [2,5)
	end_offsets := [4]u32{0, 0, 2, 5}
	// 2 POS IDs: 0 (BOS/EOS), 1 (word)
	// conns[rid*2 + lid]: (0->1)=10, (1->1)=20, (1->0)=30
	conns := [4]i16{0, 10, 30, 20}
	// penalties[2*id] = prefix, penalties[2*id+1] = suffix
	penalties := [4]u16{0, 0, 5, 7}

	fwd_cost: [5]i32
	fwd_prev: [5]u32
	fr := forward(nodes[:], end_offsets[:], 2, 1, 0, 0, conns[:], penalties[:], 2, fwd_cost[:], fwd_prev[:])
	testing.expect(t, fr.reachable)
	// Best path: 0 -> 2: (0->1)=10 + pref=5 + 100 + (1->1)=20 + 150 + suff=7 + (1->0)=30 = 322
	testing.expect_value(t, fr.best_cost, i32(322))
	testing.expect(t, feasible(nodes[:], end_offsets[:], 2, 0, 0, conns[:], penalties[:], 2, fwd_cost[:], fr.best_cost))

	p0 := [2]u32{0, 2}
	testing.expect(t, path_ok(nodes[:], p0[:], 2))
	testing.expect_value(t, path_cost(nodes[:], p0[:], 0, 0, conns[:], penalties[:], 2), i32(322))

	// Surface bytes for the 5 nodes: "A", "B", "C", "AC", "D"
	surf_bytes := transmute([]u8)string("ABCACD")
	surf_offsets := [6]u32{0, 1, 2, 3, 5, 6}

	// Seed backward A* heap with nodes ending at 2.
	heap: [64]Heap_Entry
	states: [64]Astar_State
	hsz: u32 = 0
	for u in end_offsets[2] ..< end_offsets[3] {
		un := nodes[u]
		g := i32(penalties[u32(un.rid) * 2 + 1]) + i32(conns[u32(un.rid) * 2 + 0])
		hsz = heap_push(heap[:], hsz, Heap_Entry{
			f_cost  = fwd_cost[u] + g,
			g_cost  = g,
			node_id = u,
			parent  = INVALID_NODE,
			depth   = 1,
		})
	}

	seen_bytes: [64]u8
	seen_offsets: [8]u32
	seen_count: u32 = 0
	seen_len: u32 = 0
	out_path: [8]u32
	out_surf: [32]u8
	sc: u32 = 0

	// 1st best: "AC" (cost 322)
	r1 := next_best(nodes[:], end_offsets[:], conns[:], 2, fwd_cost[:], surf_offsets[:], surf_bytes, nil,
		seen_offsets[:], seen_bytes[:], seen_count, heap[:], hsz, states[:], sc, 100, out_path[:], out_surf[:])
	testing.expect(t, r1.found)
	testing.expect_value(t, r1.total_cost, i32(322))
	testing.expect_value(t, string(out_surf[:r1.surf_len]), "AC")
	hsz = r1.heap_size; sc = r1.state_count
	copy(seen_bytes[seen_len:], out_surf[:r1.surf_len])
	seen_len += r1.surf_len
	seen_count += 1
	seen_offsets[seen_count] = seen_len

	// 2nd best: "D" (cost 10+5+350+7+30 = 402)
	r2 := next_best(nodes[:], end_offsets[:], conns[:], 2, fwd_cost[:], surf_offsets[:], surf_bytes, nil,
		seen_offsets[:], seen_bytes[:], seen_count, heap[:], hsz, states[:], sc, 100, out_path[:], out_surf[:])
	testing.expect(t, r2.found)
	testing.expect_value(t, r2.total_cost, i32(402))
	testing.expect_value(t, string(out_surf[:r2.surf_len]), "D")
	hsz = r2.heap_size; sc = r2.state_count
	copy(seen_bytes[seen_len:], out_surf[:r2.surf_len])
	seen_len += r2.surf_len
	seen_count += 1
	seen_offsets[seen_count] = seen_len

	// 3rd best: "BC" (cost 10+5+200+20+150+7+30 = 422); node 3 ("AC" cost 452) is deduped!
	r3 := next_best(nodes[:], end_offsets[:], conns[:], 2, fwd_cost[:], surf_offsets[:], surf_bytes, nil,
		seen_offsets[:], seen_bytes[:], seen_count, heap[:], hsz, states[:], sc, 100, out_path[:], out_surf[:])
	testing.expect(t, r3.found)
	testing.expect_value(t, r3.total_cost, i32(422))
	testing.expect_value(t, string(out_surf[:r3.surf_len]), "BC")
	hsz = r3.heap_size; sc = r3.state_count
	copy(seen_bytes[seen_len:], out_surf[:r3.surf_len])
	seen_len += r3.surf_len
	seen_count += 1
	seen_offsets[seen_count] = seen_len

	// 4th: none left (duplicate "AC" at cost 452 is skipped!)
	r4 := next_best(nodes[:], end_offsets[:], conns[:], 2, fwd_cost[:], surf_offsets[:], surf_bytes, nil,
		seen_offsets[:], seen_bytes[:], seen_count, heap[:], hsz, states[:], sc, 100, out_path[:], out_surf[:])
	testing.expect(t, !r4.found)
}

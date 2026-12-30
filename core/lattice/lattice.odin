package lattice

import "raven:spec"

// Lattice limits and cost bounds (design 4.2, 5.2, 5.3, 5.4).
MAX_READING       :: u16(64)
MAX_NODES         :: u32(4096)
RESERVED_FALLBACK :: u32(64)
MAX_REGULAR_NODES :: u32(4032) // MAX_NODES - RESERVED_FALLBACK
MAX_POS_COUNT     :: u32(2672)
MAX_WORD_COST     :: u16(32767)
MAX_CONN_COST     :: i16(32767)
MAX_PENALTY       :: u16(32767)
MAX_PATH_COST     :: i32(64 * 3 * 32767) // 6,291,264
INF_COST          :: i32(1000000000)     // 10^9
INVALID_NODE      :: u32(0xFFFFFFFF)
MAX_HEAP          :: u32(65536)
MAX_STATES        :: u32(8192)
MAX_POPS          :: u32(5000)
MAX_SURF_BYTES    :: u32(1048576)
MAX_CAND_BYTES    :: u32(1024)
MAX_SEEN          :: u32(64)

NODE_FLAG_FALLBACK    :: u8(1)
NODE_FLAG_PROTECTED   :: u8(2)
NODE_FLAG_PROPER_NOUN :: u8(4)
NODE_FLAG_FIXED       :: u8(8)

// One lattice node covering reading characters [start, end).
Node :: struct {
	start:    u16,
	end:      u16,
	lid:      u16,
	rid:      u16,
	wcost:    u16,
	value_id: u32,
	flags:    u8,
}

Add_Result :: struct {
	count: u32,
	added: bool,
}

Relax_Result :: struct {
	cost:     i32,
	prev:     u32,
	improved: bool,
}

Forward_Result :: struct {
	best_cost: i32,
	best_last: u32,
	reachable: bool,
}

// Min-heap entry for backward A* search, ordered by `f_cost`.
Heap_Entry :: struct {
	f_cost:  i32,
	g_cost:  i32,
	node_id: u32,
	parent:  u32,
	depth:   u16,
}

Heap_Pop_Result :: struct {
	entry: Heap_Entry,
	size:  u32,
	ok:    bool,
}

// Popped backward A* state for path reconstruction without allocation.
Astar_State :: struct {
	node_id: u32,
	parent:  u32,
	depth:   u16,
}

// Result of one `next_best` backward A* search call.
Next_Best_Result :: struct {
	heap_size:   u32,
	state_count: u32,
	pops:        u32,
	path_len:    u32,
	surf_len:    u32,
	total_cost:  i32,
	found:       bool,
}

// Append a node to `nodes`, reserving `RESERVED_FALLBACK` slots for fallback nodes (design 5.2).
@(raven_checked)
add_node :: proc(nodes: []Node, count: u32, node: Node, is_fallback: bool) -> Add_Result {
	limit := MAX_REGULAR_NODES
	if is_fallback {
		limit = MAX_NODES
	}
	cap := u32(len(nodes))
	if limit > cap {
		limit = cap
	}
	if count >= limit {
		return Add_Result{count = count, added = false}
	}
	nodes[count] = node
	return Add_Result{count = count + 1, added = true}
}

// Relax a candidate edge cost against the current best cost.
@(raven_checked)
relax :: proc(cur_cost: i32, cur_prev: u32, cand_cost: i32, cand_prev: u32) -> Relax_Result {
	if cand_cost < cur_cost {
		return Relax_Result{cost = cand_cost, prev = cand_prev, improved = true}
	}
	return Relax_Result{cost = cur_cost, prev = cur_prev, improved = false}
}

// Forward Viterbi DP over nodes grouped by `end` position in `end_offsets[pos]..end_offsets[pos+1]`.
// `start_pos` is 1 for a full build, or `old_len + 1` for incremental append at the end.
@(raven_checked)
forward :: proc(
	nodes: []Node,
	end_offsets: []u32,
	reading_len: u16,
	start_pos: u16,
	bos_rid: u16,
	eos_lid: u16,
	conns: []i16,
	penalties: []u16,
	pos_count: u32,
	fwd_cost: []i32,
	fwd_prev: []u32,
) -> Forward_Result {
	if reading_len == 0 {
		return Forward_Result{best_cost = 0, best_last = INVALID_NODE, reachable = true}
	}
	pos := start_pos
	if pos < 1 {
		pos = 1
	}
	for pos <= reading_len {
		spec.decreases(u32(reading_len) + 1 - u32(pos))
		r_beg := end_offsets[pos]
		r_end := end_offsets[pos + 1]
		r := r_beg
		for r < r_end {
			spec.decreases(r_end - r)
			rn := nodes[r]
			best_c := INF_COST
			best_p := INVALID_NODE
			if rn.start == 0 {
				conn_c := i32(conns[u32(bos_rid) * pos_count + u32(rn.lid)])
				pref_c := i32(penalties[u32(rn.lid) * 2])
				cand_c := conn_c + pref_c + i32(rn.wcost)
				rr := relax(best_c, best_p, cand_c, INVALID_NODE)
				best_c = rr.cost
				best_p = rr.prev
			} else {
				l_beg := end_offsets[rn.start]
				l_end := end_offsets[rn.start + 1]
				l := l_beg
				for l < l_end {
					spec.decreases(l_end - l)
					lc := fwd_cost[l]
					if lc < INF_COST {
						ln := nodes[l]
						conn_c := i32(conns[u32(ln.rid) * pos_count + u32(rn.lid)])
						cand_c := lc + conn_c + i32(rn.wcost)
						rr := relax(best_c, best_p, cand_c, l)
						best_c = rr.cost
						best_p = rr.prev
					}
					l += 1
				}
			}
			fwd_cost[r] = best_c
			fwd_prev[r] = best_p
			r += 1
		}
		pos += 1
	}

	eos_cost := INF_COST
	eos_last := INVALID_NODE
	u_beg := end_offsets[reading_len]
	u_end := end_offsets[reading_len + 1]
	u := u_beg
	for u < u_end {
		spec.decreases(u_end - u)
		uc := fwd_cost[u]
		if uc < INF_COST {
			un := nodes[u]
			suff_c := i32(penalties[u32(un.rid) * 2 + 1])
			conn_c := i32(conns[u32(un.rid) * pos_count + u32(eos_lid)])
			cand_c := uc + suff_c + conn_c
			rr := relax(eos_cost, eos_last, cand_c, u)
			eos_cost = rr.cost
			eos_last = rr.prev
		}
		u += 1
	}
	return Forward_Result{
		best_cost = eos_cost,
		best_last = eos_last,
		reachable = eos_last != INVALID_NODE,
	}
}

// Certificate checker: true iff `fwd_cost` and `best_cost` satisfy all dual optimality inequalities
// over the lattice edges and BOS/EOS boundaries (design 5.4).
@(raven_checked)
feasible :: proc(
	nodes: []Node,
	end_offsets: []u32,
	reading_len: u16,
	bos_rid: u16,
	eos_lid: u16,
	conns: []i16,
	penalties: []u16,
	pos_count: u32,
	fwd_cost: []i32,
	best_cost: i32,
) -> bool {
	if reading_len == 0 {
		return best_cost <= 0
	}
	pos: u16 = 1
	for pos <= reading_len {
		spec.decreases(u32(reading_len) + 1 - u32(pos))
		r_beg := end_offsets[pos]
		r_end := end_offsets[pos + 1]
		r := r_beg
		for r < r_end {
			spec.decreases(r_end - r)
			rn := nodes[r]
			rc := fwd_cost[r]
			if rn.start == 0 {
				conn_c := i32(conns[u32(bos_rid) * pos_count + u32(rn.lid)])
				pref_c := i32(penalties[u32(rn.lid) * 2])
				if rc > conn_c + pref_c + i32(rn.wcost) {
					return false
				}
			} else {
				l_beg := end_offsets[rn.start]
				l_end := end_offsets[rn.start + 1]
				l := l_beg
				for l < l_end {
					spec.decreases(l_end - l)
					lc := fwd_cost[l]
					if lc < INF_COST {
						ln := nodes[l]
						conn_c := i32(conns[u32(ln.rid) * pos_count + u32(rn.lid)])
						if rc > lc + conn_c + i32(rn.wcost) {
							return false
						}
					}
					l += 1
				}
			}
			r += 1
		}
		pos += 1
	}

	u_beg := end_offsets[reading_len]
	u_end := end_offsets[reading_len + 1]
	u := u_beg
	for u < u_end {
		spec.decreases(u_end - u)
		uc := fwd_cost[u]
		if uc < INF_COST {
			un := nodes[u]
			suff_c := i32(penalties[u32(un.rid) * 2 + 1])
			conn_c := i32(conns[u32(un.rid) * pos_count + u32(eos_lid)])
			if best_cost > uc + suff_c + conn_c {
				return false
			}
		}
		u += 1
	}
	return true
}

// True iff `path` indexes valid nodes in `nodes` that tile `[0, reading_len)` in order without gaps or overlaps.
// Precondition: only slice lengths fit in u32 (design 5.4).
@(raven_checked)
path_ok :: proc(nodes: []Node, path: []u32, reading_len: u16) -> bool {
	ncount := u32(len(nodes))
	plen := u32(len(path))
	if reading_len == 0 {
		return plen == 0
	}
	if plen == 0 {
		return false
	}
	pos: u16 = 0
	i: u32 = 0
	for i < plen {
		spec.decreases(plen - i)
		nid := path[i]
		if nid >= ncount {
			return false
		}
		nd := nodes[nid]
		if nd.start != pos || nd.end <= nd.start || nd.end > reading_len {
			return false
		}
		pos = nd.end
		i += 1
	}
	return pos == reading_len
}

// Exact total cost of a tiling path: BOS edge + prefix penalty + word costs + internal edges + suffix penalty + EOS edge.
@(raven_checked)
path_cost :: proc(
	nodes: []Node,
	path: []u32,
	bos_rid: u16,
	eos_lid: u16,
	conns: []i16,
	penalties: []u16,
	pos_count: u32,
) -> i32 {
	plen := u32(len(path))
	if plen == 0 {
		return 0
	}
	first := nodes[path[0]]
	total := i32(conns[u32(bos_rid) * pos_count + u32(first.lid)]) + i32(penalties[u32(first.lid) * 2]) + i32(first.wcost)
	prev_rid := first.rid
	i: u32 = 1
	for i < plen {
		spec.decreases(plen - i)
		nd := nodes[path[i]]
		total += i32(conns[u32(prev_rid) * pos_count + u32(nd.lid)]) + i32(nd.wcost)
		prev_rid = nd.rid
		i += 1
	}
	total += i32(penalties[u32(prev_rid) * 2 + 1]) + i32(conns[u32(prev_rid) * pos_count + u32(eos_lid)])
	return total
}

// Push `entry` into the binary min-heap `heap[0..size)`, restoring heap order by `f_cost`.
@(raven_checked)
heap_push :: proc(heap: []Heap_Entry, size: u32, entry: Heap_Entry) -> u32 {
	cap := u32(len(heap))
	if size >= cap {
		return size
	}
	idx := size
	heap[idx] = entry
	for idx > 0 {
		spec.decreases(idx)
		parent := (idx - 1) / 2
		p_ent := heap[parent]
		c_ent := heap[idx]
		if p_ent.f_cost <= c_ent.f_cost {
			break
		}
		heap[parent] = c_ent
		heap[idx] = p_ent
		idx = parent
	}
	return size + 1
}

// Pop the minimum-`f_cost` entry from the binary min-heap `heap[0..size)`.
@(raven_checked)
heap_pop :: proc(heap: []Heap_Entry, size: u32) -> Heap_Pop_Result {
	cap := u32(len(heap))
	if size == 0 || size > cap {
		return Heap_Pop_Result{entry = Heap_Entry{}, size = size, ok = false}
	}
	top := heap[0]
	new_size := size - 1
	if new_size == 0 {
		return Heap_Pop_Result{entry = top, size = 0, ok = true}
	}
	heap[0] = heap[new_size]
	idx: u32 = 0
	for idx < new_size {
		spec.decreases(new_size - idx)
		left := idx * 2 + 1
		if left >= new_size {
			break
		}
		smallest := left
		right := left + 1
		if right < new_size && heap[right].f_cost < heap[left].f_cost {
			smallest = right
		}
		if heap[idx].f_cost <= heap[smallest].f_cost {
			break
		}
		tmp := heap[idx]
		heap[idx] = heap[smallest]
		heap[smallest] = tmp
		idx = smallest
	}
	return Heap_Pop_Result{entry = top, size = new_size, ok = true}
}

// Pop from the backward A* heap until a complete path reaches BOS whose surface starts with
// `filter_prefix` and differs from all `seen_count` surfaces in `seen_bytes`/`seen_offsets`.
@(raven_checked)
next_best :: proc(
	nodes: []Node,
	end_offsets: []u32,
	conns: []i16,
	pos_count: u32,
	fwd_cost: []i32,
	surf_offsets: []u32,
	surf_bytes: []u8,
	filter_prefix: []u8,
	seen_offsets: []u32,
	seen_bytes: []u8,
	seen_count: u32,
	heap: []Heap_Entry,
	heap_size: u32,
	states: []Astar_State,
	state_count: u32,
	max_pops: u32,
	out_path: []u32,
	out_surf: []u8,
) -> Next_Best_Result {
	hsz := heap_size
	sc := state_count
	max_heap := u32(len(heap))
	max_states := u32(len(states))
	max_out_path := u32(len(out_path))
	max_out_surf := u32(len(out_surf))
	pref_len := u32(len(filter_prefix))
	pops: u32 = 0

	for pops < max_pops && hsz > 0 {
		spec.decreases(max_pops - pops)
		pr := heap_pop(heap, hsz)
		if !pr.ok {
			break
		}
		hsz = pr.size
		pops += 1
		cur := pr.entry
		u := nodes[cur.node_id]

		if u.start == 0 {
			// Reconstruct forward path [u_0, u_1, ..., u_m] and concatenate its UTF-8 surface.
			plen: u32 = 0
			slen: u32 = 0
			walk_node := cur.node_id
			walk_parent := cur.parent
			steps_left := u32(cur.depth)
			fit := true
			for steps_left > 0 {
				spec.decreases(steps_left)
				if plen >= max_out_path {
					fit = false
					break
				}
				out_path[plen] = walk_node
				plen += 1
				sb := surf_offsets[walk_node]
				se := surf_offsets[walk_node + 1]
				if se < sb || se - sb > max_out_surf - slen {
					fit = false
					break
				}
				k := sb
				for k < se {
					spec.decreases(se - k)
					out_surf[slen] = surf_bytes[k]
					slen += 1
					k += 1
				}
				steps_left -= 1
				if steps_left > 0 {
					if walk_parent >= sc {
						fit = false
						break
					}
					st := states[walk_parent]
					walk_node = st.node_id
					walk_parent = st.parent
				}
			}

			if fit {
				// 1. Check surface prefix filter.
				pref_ok := slen >= pref_len
				if pref_ok {
					bi: u32 = 0
					for bi < pref_len {
						spec.decreases(pref_len - bi)
						if out_surf[bi] != filter_prefix[bi] {
							pref_ok = false
							break
						}
						bi += 1
					}
				}

				// 2. Check distinctness from all previously returned surfaces.
				if pref_ok {
					dup := false
					si: u32 = 0
					for si < seen_count {
						spec.decreases(seen_count - si)
						ob := seen_offsets[si]
						oe := seen_offsets[si + 1]
						if oe >= ob && oe - ob == slen {
							same := true
							bi: u32 = 0
							for bi < slen {
								spec.decreases(slen - bi)
								if out_surf[bi] != seen_bytes[ob + bi] {
									same = false
									break
								}
								bi += 1
							}
							if same {
								dup = true
								break
							}
						}
						si += 1
					}
					if !dup {
						return Next_Best_Result{
							heap_size   = hsz,
							state_count = sc,
							pops        = pops,
							path_len    = plen,
							surf_len    = slen,
							total_cost  = cur.f_cost,
							found       = true,
						}
					}
				}
			}
		} else if cur.depth < MAX_READING && sc < max_states {
			// Record current state and expand backward to all predecessors ending at `u.start`.
			my_state := sc
			states[sc] = Astar_State{
				node_id = cur.node_id,
				parent  = cur.parent,
				depth   = cur.depth,
			}
			sc += 1
			l_beg := end_offsets[u.start]
			l_end := end_offsets[u.start + 1]
			l := l_beg
			for l < l_end {
				spec.decreases(l_end - l)
				lc := fwd_cost[l]
				if lc < INF_COST && hsz < max_heap {
					ln := nodes[l]
					edge_c := i32(conns[u32(ln.rid) * pos_count + u32(u.lid)])
					new_g := cur.g_cost + i32(u.wcost) + edge_c
					new_f := lc + new_g
					hsz = heap_push(heap, hsz, Heap_Entry{
						f_cost  = new_f,
						g_cost  = new_g,
						node_id = l,
						parent  = my_state,
						depth   = cur.depth + 1,
					})
				}
				l += 1
			}
		}
	}

	return Next_Best_Result{
		heap_size   = hsz,
		state_count = sc,
		pops        = pops,
		path_len    = 0,
		surf_len    = 0,
		total_cost  = INF_COST,
		found       = false,
	}
}

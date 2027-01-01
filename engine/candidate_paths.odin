// Enumerates lattice paths and constructs owned conversion candidates and their segment views.
// It also checks path feasibility and the returned top candidate certificate.
package engine

import "base:runtime"
import "core:strings"
import "konbu:core/lattice"
import "konbu:core/segs"
import "konbu:dictfile"

// `surface` borrows a slice of its owning `Candidate_Output.surface`; `reading` is owned.
Segment_Output :: struct {
	start:           u16,
	end:             u16,
	reading:         string,
	surface:         string,
	first_lid:       u16,
	last_rid:        u16,
	has_proper_noun: bool,
}

// `surface` owns the complete converted text; each `segs[i].surface` slices into `surface`.
// `path[:path_len]` retains the lattice node indices of this candidate's own path.
Candidate_Output :: struct {
	surface:         string,
	cost:            i32,
	path:            [lattice.MAX_READING]u32,
	path_len:        u32,
	segs:            []Segment_Output,
	has_proper_noun: bool,
}

Top1_Cert_Status :: enum u8 {
	Certified,
	Reading_Fallback,
	No_Lattice,
	Empty_Candidates,
	Not_Feasible,
	Invalid_Path,
	Surface_Mismatch,
	Cost_Mismatch,
	Not_Optimal,
}

@(private = "package")
Candidate_Collection :: struct {
	candidates:       []Candidate_Output,
	path_ok_failures: u32,
	path_ok_failed:   bool,
}

// Shared backward A* candidate collection loop used by both round 1 (`convert`) and
// round 2 (`convert_with_prefix`). Callers apply their own failure policies using
// `path_ok_failed` and `len(candidates)`.
@(private = "package")
collect_candidates :: proc(
	e: ^Engine,
	reading: string,
	rune_count: u16,
	constraints: []Constraint,
	filter_prefix: []u8,
	max_cands: u32,
	max_pops: u32,
	discard_on_path_fail: bool,
	allocator: runtime.Allocator,
) -> (Candidate_Collection, Error) {
	res := Candidate_Collection{}
	if max_cands == 0 || max_pops == 0 || e.last_heap_size == 0 {
		return res, .None
	}

	n := e.node_count
	use_stack := max_cands <= lattice.MAX_SEEN
	stack_buf: [lattice.MAX_SEEN]Candidate_Output
	dyn_buf: [dynamic]Candidate_Output
	count := 0
	if !use_stack {
		d, derr := make([dynamic]Candidate_Output, 0, int(max_cands), allocator)
		if derr != .None {
			return Candidate_Collection{}, .Out_Of_Memory
		}
		dyn_buf = d
	}

	ok := false
	defer if !ok {
		if use_stack {
			for i in 0 ..< count {
				free_candidate_output(&stack_buf[i], allocator)
			}
		} else {
			for &c in dyn_buf {
				free_candidate_output(&c, allocator)
			}
			delete(dyn_buf)
		}
	}

	conns, _, pos_cnt, _ := active_lattice_tables(e)
	pops_left := max_pops
	for u32(count) < max_cands && pops_left > 0 && e.last_heap_size > 0 {
		nb := lattice.next_best(
			e.nodes[:n],
			e.end_offsets[:int(rune_count) + 2],
			conns,
			pos_cnt,
			e.fwd_cost[:n],
			e.surf_offsets[:n + 1],
			e.surf_bytes[:e.surf_len],
			filter_prefix,
			e.seen_offsets[:e.last_seen_count + 1],
			e.seen_bytes[:e.last_seen_len],
			e.last_seen_count,
			e.heap,
			e.last_heap_size,
			e.states,
			e.last_state_count,
			pops_left,
			e.out_path[:],
			e.out_surf[:],
		)
		e.last_heap_size = nb.heap_size
		e.last_state_count = nb.state_count
		if nb.pops >= pops_left {
			pops_left = 0
		} else {
			pops_left -= nb.pops
		}
		if !nb.found {
			break
		}
		path_slice := e.out_path[:nb.path_len]
		if !lattice.path_ok(e.nodes[:n], path_slice, rune_count) {
			res.path_ok_failures += 1
			res.path_ok_failed = true
			if discard_on_path_fail {
				return res, .None
			}
			break
		}
		surf_slice := e.out_surf[:nb.surf_len]
		record_seen_surface(e, surf_slice)
		cand, cerr := build_candidate_from_path(e, reading, path_slice, surf_slice, nb.total_cost, constraints, allocator)
		if cerr != .None {
			return Candidate_Collection{}, .Out_Of_Memory
		}
		if use_stack {
			stack_buf[count] = cand
			count += 1
		} else {
			if _, aerr := append(&dyn_buf, cand); aerr != .None {
				free_candidate_output(&cand, allocator)
				return Candidate_Collection{}, .Out_Of_Memory
			}
			count += 1
		}
	}

	if count == 0 {
		if !use_stack {
			delete(dyn_buf)
		}
		ok = true
		return res, .None
	}

	out_slice, serr := make([]Candidate_Output, count, allocator)
	if serr != .None {
		return Candidate_Collection{}, .Out_Of_Memory
	}
	if use_stack {
		copy(out_slice, stack_buf[:count])
	} else {
		copy(out_slice, dyn_buf[:count])
		delete(dyn_buf)
	}
	res.candidates = out_slice
	ok = true
	return res, .None
}

// Run the verified certificate checker `lattice.feasible` on the current lattice and DP state.
check_feasible :: proc(e: ^Engine) -> bool {
	if !e.has_lattice || !dict_loaded(e.dict) {
		return true
	}
	conns, pens, pos_cnt, bos_local := active_lattice_tables(e)
	n := e.node_count
	rl := e.prev_rune_count
	return lattice.feasible(
		e.nodes[:n],
		e.end_offsets[:int(rl) + 2],
		rl,
		bos_local,
		0,
		conns,
		pens,
		pos_cnt,
		e.fwd_cost[:n],
		e.last_best_cost,
	)
}

// Independently certify that `res.candidates[0]` attains the proven forward lower bound
// (design 5.4, LE5): checks non-fallback, dual feasibility (`lattice.feasible`), path tiling
// (`lattice.path_ok`), exact surface reconstruction from `cand.path`, exact path cost via
// `lattice.path_cost`, agreement with `cand.cost`, and equality with `e.last_best_cost`.
verify_top1_certificate :: proc(e: ^Engine, res: Convert_Result) -> Top1_Cert_Status {
	if res.reading_fallback {
		return .Reading_Fallback
	}
	if e == nil || !dict_loaded(e.dict) || !e.has_lattice || !e.last_reachable {
		return .No_Lattice
	}
	if len(res.candidates) == 0 {
		return .Empty_Candidates
	}
	if !res.feasible_ok || !check_feasible(e) {
		return .Not_Feasible
	}

	top := res.candidates[0]
	if top.path_len == 0 || top.path_len > u32(lattice.MAX_READING) {
		return .Invalid_Path
	}
	path := top.path[:top.path_len]
	n := e.node_count
	if !lattice.path_ok(e.nodes[:n], path, e.prev_rune_count) {
		return .Invalid_Path
	}

	// Reconstruct the surface directly from `top.path` and require exact equality with `top.surface`.
	surf_pos := 0
	for nid in path {
		if nid >= n {
			return .Invalid_Path
		}
		sb := e.surf_offsets[nid]
		se := e.surf_offsets[nid + 1]
		if se < sb || se > e.surf_len {
			return .Surface_Mismatch
		}
		nb := e.surf_bytes[sb:se]
		if surf_pos + len(nb) > len(top.surface) {
			return .Surface_Mismatch
		}
		if top.surface[surf_pos:surf_pos + len(nb)] != string(nb) {
			return .Surface_Mismatch
		}
		surf_pos += len(nb)
	}
	if surf_pos != len(top.surface) {
		return .Surface_Mismatch
	}

	// Independently compute the path's exact cost via verified `lattice.path_cost`.
	conns, pens, pos_cnt, bos_local := active_lattice_tables(e)
	exact_cost := lattice.path_cost(
		e.nodes[:n],
		path,
		bos_local,
		0,
		conns,
		pens,
		pos_cnt,
	)
	if top.cost != exact_cost {
		return .Cost_Mismatch
	}
	if exact_cost != e.last_best_cost {
		return .Not_Optimal
	}
	return .Certified
}

// Free a `Candidate_Output` and its owned allocations.
// `c.surface` owns the full converted text; each `c.segs[i].surface` borrows a slice of it.
free_candidate_output :: proc(c: ^Candidate_Output, allocator := context.allocator) {
	if c.surface != "" do delete(c.surface, allocator)
	for &seg in c.segs {
		if seg.reading != "" do delete(seg.reading, allocator)
	}
	if c.segs != nil do delete(c.segs, allocator)
	c^ = Candidate_Output{}
}

free_convert_result :: proc(res: ^Convert_Result, allocator := context.allocator) {
	for &c in res.candidates {
		free_candidate_output(&c, allocator)
	}
	if res.candidates != nil do delete(res.candidates, allocator)
	res^ = Convert_Result{}
}

free_prefix_result :: proc(res: ^Prefix_Result, allocator := context.allocator) {
	for &c in res.candidates {
		free_candidate_output(&c, allocator)
	}
	if res.candidates != nil do delete(res.candidates, allocator)
	res^ = Prefix_Result{}
}

@(private = "package")
seed_astar_heap :: proc(e: ^Engine, reading_len: u16, eos_lid: u16) {
	conns, pens, pos_cnt, _ := active_lattice_tables(e)
	e.last_heap_size = 0
	e.last_state_count = 0
	e.last_seen_count = 0
	e.last_seen_len = 0
	e.seen_offsets[0] = 0

	if reading_len == 0 {
		return
	}
	u_beg := e.end_offsets[reading_len]
	u_end := e.end_offsets[reading_len + 1]
	for u := u_beg; u < u_end; u += 1 {
		uc := e.fwd_cost[u]
		if uc < lattice.INF_COST {
			un := e.nodes[u]
			suff_c := i32(pens[u32(un.rid) * 2 + 1])
			conn_c := i32(conns[u32(un.rid) * pos_cnt + u32(eos_lid)])
			g := suff_c + conn_c
			f := uc + g
			e.last_heap_size = lattice.heap_push(e.heap, e.last_heap_size, lattice.Heap_Entry{
				f_cost  = f,
				g_cost  = g,
				node_id = u,
				parent  = lattice.INVALID_NODE,
				depth   = 1,
			})
		}
	}
}

@(private = "file")
record_seen_surface :: proc(e: ^Engine, surf: []u8) {
	if e.last_seen_count >= lattice.MAX_SEEN {
		return
	}
	if int(e.last_seen_len) + len(surf) > len(e.seen_bytes) {
		return
	}
	idx := e.last_seen_count
	e.seen_offsets[idx] = e.last_seen_len
	copy(e.seen_bytes[e.last_seen_len:], surf)
	e.last_seen_len += u32(len(surf))
	e.seen_offsets[idx + 1] = e.last_seen_len
	e.last_seen_count += 1
}

// Slice the segment surface for path nodes `[node_start, node_end)` directly out of
// `full_surface`, using node surface byte lengths from `surf_offsets`.
// Valid because `lattice.next_best` concatenates path node surfaces in order and
// `segs.split_path` partitions `0..len(path)` contiguously (`Segs.split_partition`).
@(private = "package")
segment_surface_span :: proc(
	full_surface: string,
	path: []u32,
	surf_offsets: []u32,
	node_start: u16,
	node_end: u16,
	surf_pos: int,
) -> (seg_surface: string, next_pos: int, ok: bool) {
	if surf_pos < 0 || surf_pos > len(full_surface) {
		return "", surf_pos, false
	}
	ns := int(node_start)
	ne := int(node_end)
	if ns > ne || ne > len(path) {
		return "", surf_pos, false
	}
	rem := len(full_surface) - surf_pos
	seg_bytes := 0
	for ni in ns ..< ne {
		nid := path[ni]
		if int(nid) + 1 >= len(surf_offsets) {
			return "", surf_pos, false
		}
		sb := surf_offsets[nid]
		se := surf_offsets[nid + 1]
		if se < sb {
			return "", surf_pos, false
		}
		nlen := int(se - sb)
		if nlen > rem - seg_bytes {
			return "", surf_pos, false
		}
		seg_bytes += nlen
	}
	end_pos := surf_pos + seg_bytes
	return full_surface[surf_pos:end_pos], end_pos, true
}

@(private = "file")
build_candidate_from_path :: proc(
	e: ^Engine,
	reading: string,
	path: []u32,
	surf: []u8,
	total_cost: i32,
	constraints: []Constraint,
	allocator: runtime.Allocator,
) -> (Candidate_Output, runtime.Allocator_Error) {
	out := Candidate_Output{
		cost     = total_cost,
		path_len = u32(len(path)),
	}
	if len(path) <= len(out.path) {
		copy(out.path[:len(path)], path)
	}
	ok := false
	defer if !ok {
		free_candidate_output(&out, allocator)
	}

	surf_clone, serr := strings.clone(string(surf), allocator)
	if serr != .None {
		return Candidate_Output{}, serr
	}
	out.surface = surf_clone

	k := len(path)
	if k == 0 {
		ok = true
		return out, .None
	}

	node_starts: [lattice.MAX_READING]u16
	node_ends: [lattice.MAX_READING]u16
	break_before: [lattice.MAX_READING]bool
	raw_segs: [lattice.MAX_READING]segs.Segment

	for i in 0 ..< k {
		nd := e.nodes[path[i]]
		node_starts[i] = nd.start
		node_ends[i] = nd.end
		if (nd.flags & lattice.NODE_FLAG_PROPER_NOUN) != 0 {
			out.has_proper_noun = true
		}
		if i > 0 {
			prev_nd := e.nodes[path[i - 1]]
			brk := dictfile.is_segment_boundary(e.dict, real_pos_of(e, prev_nd.rid), real_pos_of(e, nd.lid))
			for c in constraints {
				if nd.start == c.start || nd.start == c.end {
					brk = true
					break
				} else if nd.start > c.start && nd.start < c.end {
					brk = false
					break
				}
			}
			break_before[i] = brk
		}
	}

	seg_count := segs.split_path(node_starts[:k], node_ends[:k], break_before[:k], raw_segs[:k])
	seg_outs, aerr := make([]Segment_Output, int(seg_count), allocator)
	if aerr != .None {
		return Candidate_Output{}, aerr
	}
	out.segs = seg_outs

	surf_pos := 0
	for si in 0 ..< int(seg_count) {
		sg := raw_segs[si]
		r_slice := reading[e.rune_offs[sg.start]:e.rune_offs[sg.end]]
		r_clone, rerr := strings.clone(r_slice, allocator)
		if rerr != .None {
			return Candidate_Output{}, rerr
		}
		out.segs[si].start = sg.start
		out.segs[si].end = sg.end
		out.segs[si].reading = r_clone

		for ni := int(sg.node_start); ni < int(sg.node_end); ni += 1 {
			nid := path[ni]
			nd := e.nodes[nid]
			if ni == int(sg.node_start) {
				out.segs[si].first_lid = real_pos_of(e, nd.lid)
			}
			if (nd.flags & lattice.NODE_FLAG_PROPER_NOUN) != 0 {
				out.segs[si].has_proper_noun = true
			}
			out.segs[si].last_rid = real_pos_of(e, nd.rid)
		}
		seg_surf, next_pos, span_ok := segment_surface_span(
			out.surface,
			path,
			e.surf_offsets[:e.node_count + 1],
			sg.node_start,
			sg.node_end,
			surf_pos,
		)
		if span_ok {
			out.segs[si].surface = seg_surf
			surf_pos = next_pos
		}
	}

	ok = true
	return out, .None
}

@(private = "package")
make_reading_fallback :: proc(reading: string, rune_count: u16, allocator: runtime.Allocator) -> ([]Candidate_Output, runtime.Allocator_Error) {
	cands, err := make([]Candidate_Output, 1, allocator)
	if err != .None {
		return nil, err
	}
	ok := false
	defer if !ok {
		free_candidate_output(&cands[0], allocator)
		delete(cands, allocator)
	}

	surf_clone, serr := strings.clone(reading, allocator)
	if serr != .None {
		return nil, serr
	}
	cands[0].surface = surf_clone
	cands[0].cost = lattice.INF_COST
	cands[0].path_len = 0

	seg_outs, aerr := make([]Segment_Output, 1, allocator)
	if aerr != .None {
		return nil, aerr
	}
	cands[0].segs = seg_outs
	r_clone, rerr := strings.clone(reading, allocator)
	if rerr != .None {
		return nil, rerr
	}
	cands[0].segs[0] = Segment_Output{
		start   = 0,
		end     = rune_count,
		reading = r_clone,
		surface = cands[0].surface,
	}

	ok = true
	return cands, .None
}

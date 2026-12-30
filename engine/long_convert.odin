package engine

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "konbu:core/lattice"
import "konbu:core/rank"
import "konbu:core/segs"
import "konbu:model"

// Result of whole-reading conversion and model ranking across arbitrary reading lengths.
// Candidates are distinct, best first, and preserve every reading and protected span.
Convert_And_Rank_Result :: struct {
	candidates:       []Candidate_Output,
	used_chunked:     bool,
	chunk_count:      int,
	used_model:       bool,
	path_ok_failures: u32,
}

free_convert_and_rank_result :: proc(res: ^Convert_And_Rank_Result, allocator := context.allocator) {
	if res == nil {
		return
	}
	for &c in res.candidates {
		free_candidate_output(&c, allocator)
	}
	if res.candidates != nil {
		delete(res.candidates, allocator)
	}
	res^ = Convert_And_Rank_Result{}
}

@(private = "file")
scan_all_runes_u32 :: proc(s: string, allocator: runtime.Allocator) -> (runes: [dynamic]u32, offs: [dynamic]u32, err: Error) {
	est := len(s) / 2 + 1
	r_arr, rerr := make([dynamic]u32, 0, est, allocator)
	if rerr != .None {
		return nil, nil, .Out_Of_Memory
	}
	o_arr, oerr := make([dynamic]u32, 0, est + 1, allocator)
	if oerr != .None {
		delete(r_arr)
		return nil, nil, .Out_Of_Memory
	}
	ok := false
	defer if !ok {
		delete(r_arr)
		delete(o_arr)
	}

	if _, aerr := append(&o_arr, u32(0)); aerr != .None {
		return nil, nil, .Out_Of_Memory
	}
	for i := 0; i < len(s); {
		if u32(len(r_arr)) >= segs.MAX_LONG_RUNES {
			return nil, nil, .Reading_Too_Long
		}
		r, w := utf8.decode_rune_in_string(s[i:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return nil, nil, .Invalid_Utf8
		}
		if _, aerr := append(&r_arr, u32(r)); aerr != .None {
			return nil, nil, .Out_Of_Memory
		}
		i += w
		if _, aerr := append(&o_arr, u32(i)); aerr != .None {
			return nil, nil, .Out_Of_Memory
		}
	}
	ok = true
	return r_arr, o_arr, .None
}

@(private)
Chunk_State :: struct {
	rune_start:   int,
	conv:         Convert_Result,
	chosen:       Candidate_Output,
	has_chosen:   bool,
	used_model:   bool,
	chosen_score: i64,
	r1_scores:    [model.MAX_CANDIDATES]i64,
	r1_admis:     [model.MAX_CANDIDATES]bool,
	r1_count:     int,
	beam_cands:   [model.MAX_BEAMS]Candidate_Output,
	beam_scores:  [model.MAX_BEAMS]i64,
	beam_admis:   [model.MAX_BEAMS]bool,
	beam_count:   int,
}

@(private)
Cached_Chunk :: struct {
	window_reading: string, // exact MAX_READING window starting at pos that determined the cut
	next_protected: bool,   // core/segs.is_protected_codepoint(runes[pos + MAX_READING])
	reading:        string, // exact chunk reading [pos ..< end]
	rune_len:       int,
	bos_rid:        u16,
	next_bos_rid:   u16,
	state:          Chunk_State,
}

@(private)
Settled_Chunk_Cache :: struct {
	valid:         bool,
	left:          string,
	adapter_name:  string,
	handle:        rawptr,
	limit:         u32,
	params:        Rank_Params,
	check_feas:    bool,
	live:          bool,
	context_range: model.Context_Range,
	chunks:        [dynamic]Cached_Chunk,
}

@(private)
free_chunk_state :: proc(cs: ^Chunk_State, allocator: runtime.Allocator) {
	free_convert_result(&cs.conv, allocator)
	if cs.has_chosen {
		free_candidate_output(&cs.chosen, allocator)
		cs.has_chosen = false
	}
	for bi in 0 ..< cs.beam_count {
		free_candidate_output(&cs.beam_cands[bi], allocator)
	}
	cs.beam_count = 0
}

@(private = "file")
free_cached_chunk :: proc(cc: ^Cached_Chunk, allocator: runtime.Allocator) {
	if cc.window_reading != "" do delete(cc.window_reading, allocator)
	if cc.reading != "" do delete(cc.reading, allocator)
	free_chunk_state(&cc.state, allocator)
	cc^ = Cached_Chunk{}
}

@(private)
clear_settled_chunk_cache :: proc(e: ^Engine) {
	if e == nil {
		return
	}
	sc := &e.settled_cache
	if sc.left != "" {
		delete(sc.left, e.allocator)
		sc.left = ""
	}
	if sc.adapter_name != "" {
		delete(sc.adapter_name, e.allocator)
		sc.adapter_name = ""
	}
	for &cc in sc.chunks {
		free_cached_chunk(&cc, e.allocator)
	}
	delete(sc.chunks)
	sc^ = Settled_Chunk_Cache{}
}

@(private = "file")
clone_chunk_state :: proc(src: ^Chunk_State, allocator: runtime.Allocator) -> (Chunk_State, runtime.Allocator_Error) {
	out := Chunk_State{
		rune_start   = src.rune_start,
		conv         = Convert_Result{
			path_ok_failures  = src.conv.path_ok_failures,
			feasible_ok       = src.conv.feasible_ok,
			optimal_certified = src.conv.optimal_certified,
			used_incremental  = src.conv.used_incremental,
			reading_fallback  = src.conv.reading_fallback,
		},
		used_model   = src.used_model,
		chosen_score = src.chosen_score,
		r1_scores    = src.r1_scores,
		r1_admis     = src.r1_admis,
		r1_count     = src.r1_count,
		beam_scores  = src.beam_scores,
		beam_admis   = src.beam_admis,
	}
	ok := false
	defer if !ok {
		free_chunk_state(&out, allocator)
	}

	if len(src.conv.candidates) > 0 {
		cands, aerr := make([]Candidate_Output, len(src.conv.candidates), allocator)
		if aerr != .None {
			return Chunk_State{}, aerr
		}
		out.conv.candidates = cands
		for i in 0 ..< len(src.conv.candidates) {
			cl, cerr := clone_candidate_output(src.conv.candidates[i], allocator)
			if cerr != .None {
				return Chunk_State{}, cerr
			}
			out.conv.candidates[i] = cl
		}
	}
	if src.has_chosen {
		ch, cerr := clone_candidate_output(src.chosen, allocator)
		if cerr != .None {
			return Chunk_State{}, cerr
		}
		out.chosen = ch
		out.has_chosen = true
	}
	for bi in 0 ..< src.beam_count {
		bc, cerr := clone_candidate_output(src.beam_cands[bi], allocator)
		if cerr != .None {
			return Chunk_State{}, cerr
		}
		out.beam_cands[bi] = bc
		out.beam_count = bi + 1
	}

	ok = true
	return out, .None
}

@(private = "file")
Chunk_Alt :: struct {
	chunk_idx: int,
	cand_idx:  int,
	from_beam: bool,
	gap:       i64,
}

@(private = "file")
clamp_u16_sum :: proc(base: int, off: u16) -> u16 {
	sum := base + int(off)
	if sum < 0 {
		return 0
	}
	if sum > int(max(u16)) {
		return max(u16)
	}
	return u16(sum)
}

@(private = "file")
assemble_chunked_candidate :: proc(
	chunks: []Chunk_State,
	sub_chunk: int,
	sub_cand_idx: int,
	sub_from_beam: bool,
	allocator: runtime.Allocator,
) -> (Candidate_Output, runtime.Allocator_Error) {
	out := Candidate_Output{}
	ok := false
	defer if !ok {
		free_candidate_output(&out, allocator)
	}

	total_surf_bytes := 0
	total_segs := 0
	cost_sum: i64 = 0
	for ci in 0 ..< len(chunks) {
		cand := &chunks[ci].chosen
		if ci == sub_chunk {
			if sub_from_beam {
				cand = &chunks[ci].beam_cands[sub_cand_idx]
			} else {
				cand = &chunks[ci].conv.candidates[sub_cand_idx]
			}
		}
		total_surf_bytes += len(cand.surface)
		total_segs += len(cand.segs)
		cost_sum += i64(cand.cost)
		out.path_len += cand.path_len
		if cand.has_proper_noun {
			out.has_proper_noun = true
		}
	}
	if cost_sum > i64(lattice.INF_COST) {
		cost_sum = i64(lattice.INF_COST)
	} else if cost_sum < -i64(lattice.INF_COST) {
		cost_sum = -i64(lattice.INF_COST)
	}
	out.cost = i32(cost_sum)

	sb: strings.Builder
	if _, berr := strings.builder_init_len_cap(&sb, 0, total_surf_bytes, allocator); berr != .None {
		return Candidate_Output{}, berr
	}
	sb_owned := true
	defer if sb_owned {
		strings.builder_destroy(&sb)
	}

	seg_outs: []Segment_Output
	if total_segs > 0 {
		serr: runtime.Allocator_Error
		seg_outs, serr = make([]Segment_Output, total_segs, allocator)
		if serr != .None {
			return Candidate_Output{}, serr
		}
		out.segs = seg_outs
	}

	// Build concatenated surface first so each Segment_Output.surface slices cleanly into out.surface
	// (matching free_candidate_output ownership semantics: out.surface owns bytes, seg.surface borrows).
	for ci in 0 ..< len(chunks) {
		cand := &chunks[ci].chosen
		if ci == sub_chunk {
			if sub_from_beam {
				cand = &chunks[ci].beam_cands[sub_cand_idx]
			} else {
				cand = &chunks[ci].conv.candidates[sub_cand_idx]
			}
		}
		strings.write_string(&sb, cand.surface)
	}
	surf_str := strings.to_string(sb)
	out.surface = surf_str
	sb_owned = false

	si := 0
	surf_byte_pos := 0
	for ci in 0 ..< len(chunks) {
		cand := &chunks[ci].chosen
		if ci == sub_chunk {
			if sub_from_beam {
				cand = &chunks[ci].beam_cands[sub_cand_idx]
			} else {
				cand = &chunks[ci].conv.candidates[sub_cand_idx]
			}
		}
		chunk_surf_end := surf_byte_pos + len(cand.surface)
		seg_byte_pos := surf_byte_pos
		base_rune := chunks[ci].rune_start
		for sg in cand.segs {
			rc, rerr := strings.clone(sg.reading, allocator)
			if rerr != .None {
				return Candidate_Output{}, rerr
			}
			seg_surf := ""
			if len(sg.surface) > 0 && seg_byte_pos + len(sg.surface) <= chunk_surf_end {
				seg_surf = surf_str[seg_byte_pos : seg_byte_pos + len(sg.surface)]
				seg_byte_pos += len(sg.surface)
			}
			out.segs[si] = Segment_Output{
				start           = clamp_u16_sum(base_rune, sg.start),
				end             = clamp_u16_sum(base_rune, sg.end),
				reading         = rc,
				surface         = seg_surf,
				first_lid       = sg.first_lid,
				last_rid        = sg.last_rid,
				has_proper_noun = sg.has_proper_noun,
			}
			si += 1
		}
		surf_byte_pos = chunk_surf_end
	}

	ok = true
	return out, .None
}

@(private = "file")
convert_and_rank_single :: proc(
	eng: ^Engine,
	adapter: model.Adapter,
	handle: model.Handle,
	left: string,
	right: string,
	reading: string,
	max_cands: u32,
	params: Rank_Params,
	deadline_ms: u16,
	check_feas: bool,
	allocator: runtime.Allocator,
	live: bool,
	context_range: model.Context_Range,
) -> (Convert_And_Rank_Result, Error) {
	if eng.settled_cache.valid {
		clear_settled_chunk_cache(eng)
	}
	limit := min(max_cands, MAX_CANDIDATES)
	if limit == 0 {
		limit = 1
	}

	conv_res, cerr := convert(eng, reading, nil, 0, limit, check_feas, allocator)
	if cerr != .None {
		return Convert_And_Rank_Result{}, cerr
	}
	defer free_convert_result(&conv_res, allocator)
	if len(conv_res.candidates) == 0 {
		return Convert_And_Rank_Result{path_ok_failures = conv_res.path_ok_failures}, .None
	}

	tr, rerr := rank_two_round(eng, adapter, handle, left, right, reading, conv_res.candidates, nil, params, deadline_ms, allocator, live, context_range)
	if rerr != .None {
		return Convert_And_Rank_Result{}, rerr
	}
	defer free_two_round_result(&tr, allocator)

	out := Convert_And_Rank_Result{
		used_chunked     = false,
		chunk_count      = 1,
		used_model       = tr.used_model,
		path_ok_failures = conv_res.path_ok_failures + tr.round2_path_ok_failures,
	}
	if !tr.has_chosen {
		out.candidates = conv_res.candidates
		conv_res.candidates = nil
		return out, .None
	}

	first := tr.chosen.surface
	extra_beam_idxs: [model.MAX_BEAMS]int
	extra_beam_n := 0
	for bi in 0 ..< tr.beam_count {
		if !tr.beam_admissible[bi] {
			continue
		}
		bsurf := tr.beam_cands[bi].surface
		if bsurf == first {
			continue
		}
		extra_beam_idxs[extra_beam_n] = bi
		extra_beam_n += 1
	}

	beam_slots := 0
	if int(limit) >= 6 && extra_beam_n > 0 {
		beam_slots = min(extra_beam_n, int(limit) - 1)
	}
	lat_slots := int(limit) - 1 - beam_slots
	lat_avail := 0
	for c in conv_res.candidates {
		if c.surface != first {
			lat_avail += 1
		}
	}
	lat_take := min(lat_avail, lat_slots)
	rem_slots := int(limit) - 1 - lat_take
	beam_take := min(extra_beam_n, rem_slots)
	if 1 + lat_take + beam_take < int(limit) {
		lat_take = min(lat_avail, int(limit) - 1 - beam_take)
	}

	count := 1 + lat_take + beam_take
	cands, aerr := make([]Candidate_Output, count, allocator)
	if aerr != .None {
		return Convert_And_Rank_Result{}, .Out_Of_Memory
	}
	cands[0] = tr.chosen
	tr.has_chosen = false
	idx := 1
	lat_added := 0
	for &c in conv_res.candidates {
		if lat_added >= lat_take {
			break
		}
		if c.surface != first {
			cands[idx] = c
			c = Candidate_Output{}
			idx += 1
			lat_added += 1
		}
	}
	for k in 0 ..< beam_take {
		bi := extra_beam_idxs[k]
		cands[idx] = tr.beam_cands[bi]
		tr.beam_cands[bi] = Candidate_Output{}
		idx += 1
	}
	out.candidates = cands
	return out, .None
}

@(private = "file")
convert_and_rank_chunked :: proc(
	eng: ^Engine,
	adapter: model.Adapter,
	handle: model.Handle,
	left: string,
	right: string,
	reading: string,
	max_cands: u32,
	params: Rank_Params,
	deadline_ms: u16,
	check_feas: bool,
	allocator: runtime.Allocator,
	live: bool,
	context_range: model.Context_Range,
) -> (Convert_And_Rank_Result, Error) {
	runes, offs, serr := scan_all_runes_u32(reading, allocator)
	if serr != .None {
		return Convert_And_Rank_Result{}, serr
	}
	defer delete(runes)
	defer delete(offs)

	n_runes := len(runes)
	if n_runes == 0 {
		return Convert_And_Rank_Result{}, .None
	}

	// Single shared wall-clock budget across ALL chunks of this conversion.
	shared_deadline := time.tick_add(time.tick_now(), time.Duration(deadline_ms) * time.Millisecond) if deadline_ms > 0 else time.Tick{}

	est_chunks := (n_runes / int(lattice.MAX_READING)) + 2
	chunks, cerr_alloc := make([dynamic]Chunk_State, 0, est_chunks, allocator)
	if cerr_alloc != .None {
		return Convert_And_Rank_Result{}, .Out_Of_Memory
	}
	defer {
		for &cs in chunks {
			free_chunk_state(&cs, allocator)
		}
		delete(chunks)
	}

	Chunk_Meta :: struct {
		window_reading: string,
		next_protected: bool,
		reading:        string,
		rune_len:       int,
		bos_rid:        u16,
		next_bos_rid:   u16,
	}
	metas, merr_alloc := make([dynamic]Chunk_Meta, 0, est_chunks, allocator)
	if merr_alloc != .None {
		return Convert_And_Rank_Result{}, .Out_Of_Memory
	}
	defer delete(metas)

	left_ctx: strings.Builder
	if _, lerr := strings.builder_init_len_cap(&left_ctx, 0, len(left) + len(reading), allocator); lerr != .None {
		return Convert_And_Rank_Result{}, .Out_Of_Memory
	}
	defer strings.builder_destroy(&left_ctx)
	strings.write_string(&left_ctx, left)

	reset_lattice(eng)
	if !live {
		clear_settled_chunk_cache(eng)
	}

	limit := min(max_cands, MAX_CANDIDATES)
	if limit == 0 {
		limit = 1
	}

	header_matches := live && eng.settled_cache.valid &&
		eng.settled_cache.left == left &&
		eng.settled_cache.adapter_name == adapter.name &&
		eng.settled_cache.handle == rawptr(handle) &&
		eng.settled_cache.limit == limit &&
		eng.settled_cache.params == params &&
		eng.settled_cache.check_feas == check_feas &&
		eng.settled_cache.live == live &&
		eng.settled_cache.context_range == context_range
	cache_active := header_matches
	reused_prefix := 0

	any_model := false
	total_path_ok_fails: u32 = 0
	pos := 0
	bos_rid := u16(0)
	max_len := int(lattice.MAX_READING)

	for pos < n_runes {
		ci := len(chunks)
		has_window := n_runes - pos > max_len
		win_reading := reading[offs[pos]:offs[pos + max_len]] if has_window else ""
		next_protected := segs.is_protected_codepoint(runes[pos + max_len]) if has_window else false

		// Reuse settled non-final chunk when live prefix window, lookahead protection, and POS match.
		if cache_active && ci < len(eng.settled_cache.chunks) {
			cc := &eng.settled_cache.chunks[ci]
			if has_window &&
			   bos_rid == cc.bos_rid &&
			   win_reading == cc.window_reading &&
			   next_protected == cc.next_protected &&
			   pos + cc.rune_len < n_runes &&
			   reading[offs[pos]:offs[pos + cc.rune_len]] == cc.reading {
				cloned_cs, clerr := clone_chunk_state(&cc.state, allocator)
				if clerr != .None {
					return Convert_And_Rank_Result{}, .Out_Of_Memory
				}
				cloned_cs.rune_start = pos
				if _, aerr := append(&chunks, cloned_cs); aerr != .None {
					free_chunk_state(&cloned_cs, allocator)
					return Convert_And_Rank_Result{}, .Out_Of_Memory
				}
				if _, aerr := append(&metas, Chunk_Meta{
					window_reading = win_reading,
					next_protected = next_protected,
					reading        = reading[offs[pos]:offs[pos + cc.rune_len]],
					rune_len       = cc.rune_len,
					bos_rid        = bos_rid,
					next_bos_rid   = cc.next_bos_rid,
				}); aerr != .None {
					return Convert_And_Rank_Result{}, .Out_Of_Memory
				}
				if cloned_cs.used_model {
					any_model = true
				}
				total_path_ok_fails += cloned_cs.conv.path_ok_failures
				strings.write_string(&left_ctx, chunks[len(chunks) - 1].chosen.surface)
				bos_rid = cc.next_bos_rid
				pos += cc.rune_len
				reused_prefix += 1
				continue
			}
			cache_active = false
		}

		// Split long text exclusively through the Lean-proved `core/segs` procedures.
		end := n_runes
		if n_runes - pos > max_len {
			pc := segs.find_punctuation_cut(runes[:], u32(pos), u32(max_len))
			if pc.found {
				end = int(pc.cut)
			} else {
				win_res, werr := convert(eng, win_reading, nil, bos_rid, 1, false, allocator)
				if werr != .None {
					return Convert_And_Rank_Result{}, werr
				}
				total_path_ok_fails += win_res.path_ok_failures
				seg_ends: [lattice.MAX_READING]u16
				n_segs := 0
				if len(win_res.candidates) > 0 {
					for sg in win_res.candidates[0].segs {
						if n_segs < len(seg_ends) {
							seg_ends[n_segs] = sg.end
							n_segs += 1
						}
					}
				}
				free_convert_result(&win_res, allocator)
				end = int(segs.choose_segment_cut(runes[:], u32(pos), u32(max_len), seg_ends[:n_segs], segs.UNPUNCTUATED_LOOKAHEAD))
			}
		}

		chunk_reading := reading[offs[pos]:offs[end]]
		chunk_left := strings.to_string(left_ctx)
		chunk_right := right if end == n_runes else ""

		conv_res, cerr := convert(eng, chunk_reading, nil, bos_rid, limit, check_feas, allocator)
		if cerr != .None {
			return Convert_And_Rank_Result{}, cerr
		}
		total_path_ok_fails += conv_res.path_ok_failures
		if len(conv_res.candidates) == 0 {
			free_convert_result(&conv_res, allocator)
			return Convert_And_Rank_Result{path_ok_failures = total_path_ok_fails}, .None
		}

		tr := Two_Round_Result{}
		budget_left := shared_deadline._nsec == 0 || !deadline_expired(shared_deadline)
		if budget_left && handle != nil && adapter.score != nil {
			r_tr, rerr := rank_two_round_with_deadline(
				eng,
				adapter,
				handle,
				chunk_left,
				chunk_right,
				chunk_reading,
				conv_res.candidates,
				nil,
				params,
				shared_deadline,
				allocator,
				live,
				context_range,
			)
			if rerr != .None {
				free_convert_result(&conv_res, allocator)
				return Convert_And_Rank_Result{}, rerr
			}
			tr = r_tr
			total_path_ok_fails += tr.round2_path_ok_failures
		}

		cs := Chunk_State{
			rune_start   = pos,
			conv         = conv_res,
			used_model   = tr.used_model,
			chosen_score = tr.chosen_score,
			r1_scores    = tr.round1_scores,
			r1_admis     = tr.round1_admissible,
			r1_count     = tr.round1_count,
			beam_scores  = tr.beam_scores,
			beam_admis   = tr.beam_admissible,
			beam_count   = tr.beam_count,
		}
		for bi in 0 ..< tr.beam_count {
			cs.beam_cands[bi] = tr.beam_cands[bi]
			tr.beam_cands[bi] = Candidate_Output{}
		}
		tr.beam_count = 0
		if tr.used_model {
			any_model = true
		}
		if tr.has_chosen {
			cs.chosen = tr.chosen
			cs.has_chosen = true
			tr.has_chosen = false
		} else {
			cloned, clerr := clone_candidate_output(conv_res.candidates[0], allocator)
			if clerr != .None {
				free_two_round_result(&tr, allocator)
				free_chunk_state(&cs, allocator)
				return Convert_And_Rank_Result{}, .Out_Of_Memory
			}
			cs.chosen = cloned
			cs.has_chosen = true
		}
		free_two_round_result(&tr, allocator)

		if _, aerr := append(&chunks, cs); aerr != .None {
			free_chunk_state(&cs, allocator)
			return Convert_And_Rank_Result{}, .Out_Of_Memory
		}

		last_cs := &chunks[len(chunks) - 1]
		strings.write_string(&left_ctx, last_cs.chosen.surface)

		next_bos_rid := u16(0)
		if runes[end - 1] == '\n' || runes[end - 1] == '\r' {
			next_bos_rid = 0
		} else if len(last_cs.chosen.segs) > 0 {
			next_bos_rid = last_cs.chosen.segs[len(last_cs.chosen.segs) - 1].last_rid
		}
		if _, aerr := append(&metas, Chunk_Meta{
			window_reading = win_reading,
			next_protected = next_protected,
			reading        = chunk_reading,
			rune_len       = end - pos,
			bos_rid        = bos_rid,
			next_bos_rid   = next_bos_rid,
		}); aerr != .None {
			return Convert_And_Rank_Result{}, .Out_Of_Memory
		}
		bos_rid = next_bos_rid
		pos = end
	}

	// Update settled non-final chunk cache for subsequent incremental `live` keystrokes.
	if live {
		expect_model := (handle != nil && adapter.score != nil)
		settled_n := 0
		for ci in 0 ..< max(0, len(chunks) - 1) {
			if len(metas[ci].window_reading) == 0 {
				break
			}
			if expect_model && !chunks[ci].used_model {
				break
			}
			settled_n = ci + 1
		}
		if settled_n == 0 {
			clear_settled_chunk_cache(eng)
		} else {
			keep := min(reused_prefix, settled_n)
			if header_matches && keep > 0 {
				for i in keep ..< len(eng.settled_cache.chunks) {
					free_cached_chunk(&eng.settled_cache.chunks[i], eng.allocator)
				}
				resize(&eng.settled_cache.chunks, keep)
			} else {
				clear_settled_chunk_cache(eng)
				l_cl, lerr := strings.clone(left, eng.allocator)
				a_cl, aerr := strings.clone(adapter.name, eng.allocator)
				if lerr != .None || aerr != .None {
					if lerr == .None do delete(l_cl, eng.allocator)
					if aerr == .None do delete(a_cl, eng.allocator)
					clear_settled_chunk_cache(eng)
					keep = settled_n
				} else {
					eng.settled_cache.valid = true
					eng.settled_cache.left = l_cl
					eng.settled_cache.adapter_name = a_cl
					eng.settled_cache.handle = rawptr(handle)
					eng.settled_cache.limit = limit
					eng.settled_cache.params = params
					eng.settled_cache.check_feas = check_feas
					eng.settled_cache.live = live
					eng.settled_cache.context_range = context_range
					eng.settled_cache.chunks = make([dynamic]Cached_Chunk, 0, settled_n, eng.allocator)
					keep = 0
				}
			}
			if eng.settled_cache.valid {
				for ci in keep ..< settled_n {
					w_cl, werr := strings.clone(metas[ci].window_reading, eng.allocator)
					if werr != .None {
						clear_settled_chunk_cache(eng)
						break
					}
					r_cl, rerr := strings.clone(metas[ci].reading, eng.allocator)
					if rerr != .None {
						delete(w_cl, eng.allocator)
						clear_settled_chunk_cache(eng)
						break
					}
					st_cl, sterr := clone_chunk_state(&chunks[ci], eng.allocator)
					if sterr != .None {
						delete(w_cl, eng.allocator)
						delete(r_cl, eng.allocator)
						clear_settled_chunk_cache(eng)
						break
					}
					cc := Cached_Chunk{
						window_reading = w_cl,
						next_protected = metas[ci].next_protected,
						reading        = r_cl,
						rune_len       = metas[ci].rune_len,
						bos_rid        = metas[ci].bos_rid,
						next_bos_rid   = metas[ci].next_bos_rid,
						state          = st_cl,
					}
					if _, perr := append(&eng.settled_cache.chunks, cc); perr != .None {
						free_cached_chunk(&cc, eng.allocator)
						clear_settled_chunk_cache(eng)
						break
					}
				}
			}
		}
	}

	// Build up to `limit` distinct whole-reading candidates: best overall first,
	// then single-chunk admissible substitutions ordered by smallest effective score gap.
	out_dyn, oerr := make([dynamic]Candidate_Output, 0, int(limit), allocator)
	if oerr != .None {
		return Convert_And_Rank_Result{}, .Out_Of_Memory
	}
	ok := false
	defer if !ok {
		for &c in out_dyn {
			free_candidate_output(&c, allocator)
		}
		delete(out_dyn)
	}

	best_cand, berr := assemble_chunked_candidate(chunks[:], -1, -1, false, allocator)
	if berr != .None {
		return Convert_And_Rank_Result{}, .Out_Of_Memory
	}
	if _, aerr := append(&out_dyn, best_cand); aerr != .None {
		free_candidate_output(&best_cand, allocator)
		return Convert_And_Rank_Result{}, .Out_Of_Memory
	}

	if limit > 1 {
		alts, alt_err := make([dynamic]Chunk_Alt, 0, len(chunks) * 4, allocator)
		if alt_err != .None {
			return Convert_And_Rank_Result{}, .Out_Of_Memory
		}
		defer delete(alts)

		// Scale dictionary-only chunk cost deltas to the mixed score scale when mixing with model-scored chunks.
		dict_scale := max(i64(1), i64(params.dict_weight if params.dict_weight > 0 else rank.DEFAULT_DICT_WEIGHT))

		for ci in 0 ..< len(chunks) {
			cs := &chunks[ci]
			for ai in 0 ..< len(cs.conv.candidates) {
				alt_cand := &cs.conv.candidates[ai]
				if alt_cand.surface == cs.chosen.surface {
					continue
				}
				gap: i64 = 0
				if cs.used_model && ai < cs.r1_count {
					if !cs.r1_admis[ai] {
						continue
					}
					gap = cs.chosen_score - cs.r1_scores[ai]
				} else {
					raw_gap := i64(alt_cand.cost) - i64(cs.chosen.cost)
					gap = raw_gap * dict_scale if any_model else raw_gap
				}
				if gap < 0 {
					gap = 0
				}
				if _, aerr := append(&alts, Chunk_Alt{chunk_idx = ci, cand_idx = ai, from_beam = false, gap = gap}); aerr != .None {
					return Convert_And_Rank_Result{}, .Out_Of_Memory
				}
			}
			for bi in 0 ..< cs.beam_count {
				if !cs.beam_admis[bi] {
					continue
				}
				alt_cand := &cs.beam_cands[bi]
				if alt_cand.surface == cs.chosen.surface {
					continue
				}
				gap := max(i64(0), cs.chosen_score - cs.beam_scores[bi])
				if _, aerr := append(&alts, Chunk_Alt{chunk_idx = ci, cand_idx = bi, from_beam = true, gap = gap}); aerr != .None {
					return Convert_And_Rank_Result{}, .Out_Of_Memory
				}
			}
		}

		slice.sort_by(alts[:], proc(a, b: Chunk_Alt) -> bool {
			if a.gap != b.gap do return a.gap < b.gap
			if a.chunk_idx != b.chunk_idx do return a.chunk_idx < b.chunk_idx
			if a.from_beam != b.from_beam do return !a.from_beam
			return a.cand_idx < b.cand_idx
		})

		for alt in alts {
			if u32(len(out_dyn)) >= limit {
				break
			}
			cand, aerr := assemble_chunked_candidate(chunks[:], alt.chunk_idx, alt.cand_idx, alt.from_beam, allocator)
			if aerr != .None {
				return Convert_And_Rank_Result{}, .Out_Of_Memory
			}
			dup := false
			for existing in out_dyn {
				if existing.surface == cand.surface {
					dup = true
					break
				}
			}
			if dup {
				free_candidate_output(&cand, allocator)
				continue
			}
			if _, perr := append(&out_dyn, cand); perr != .None {
				free_candidate_output(&cand, allocator)
				return Convert_And_Rank_Result{}, .Out_Of_Memory
			}
		}
	}

	out_slice, serr_out := make([]Candidate_Output, len(out_dyn), allocator)
	if serr_out != .None {
		return Convert_And_Rank_Result{}, .Out_Of_Memory
	}
	copy(out_slice, out_dyn[:])
	delete(out_dyn)
	ok = true
	return Convert_And_Rank_Result{
		candidates       = out_slice,
		used_chunked     = true,
		chunk_count      = len(chunks),
		used_model       = any_model,
		path_ok_failures = total_path_ok_fails,
	}, .None
}

// Convert and rank a reading of arbitrary length using the dictionary lattice and model adapter.
// Readings of at most `lattice.MAX_READING` (64) runes execute the exact single-lattice fast path;
// longer readings are partitioned via `core/segs` at sentence, clause, or bunsetsu boundaries into
// `<= 64`-rune chunks with converted left context, POS continuity, and one shared time budget.
convert_and_rank :: proc(
	eng: ^Engine,
	adapter: model.Adapter,
	handle: model.Handle,
	left: string,
	right: string,
	reading: string,
	max_cands: u32 = MAX_CANDIDATES,
	params := Rank_Params{
		lm_weight           = rank.DEFAULT_LM_WEIGHT,
		dict_weight         = rank.DEFAULT_DICT_WEIGHT,
		context_dict_weight = rank.DEFAULT_CONTEXT_DICT_WEIGHT,
		use_context_weight  = true,
		name_margin         = rank.DEFAULT_NAME_MARGIN,
		beam_dict_penalty   = rank.DEFAULT_BEAM_DICT_PENALTY,
	},
	deadline_ms: u16 = 0,
	check_feas: bool = false,
	allocator := context.allocator,
	live: bool = false,
	context_range: model.Context_Range = {},
) -> (Convert_And_Rank_Result, Error) {
	if len(reading) == 0 {
		reset(eng)
		return Convert_And_Rank_Result{}, .None
	}

	offs: [lattice.MAX_READING + 1]u32
	n_runes, fits := split_runes(reading, offs[:], int(lattice.MAX_READING))
	if fits {
		return convert_and_rank_single(
			eng,
			adapter,
			handle,
			left,
			right,
			reading,
			max_cands,
			params,
			deadline_ms,
			check_feas,
			allocator,
			live,
			context_range,
		)
	}
	if n_runes < int(lattice.MAX_READING) {
		return Convert_And_Rank_Result{}, .Invalid_Utf8
	}
	return convert_and_rank_chunked(
		eng,
		adapter,
		handle,
		left,
		right,
		reading,
		max_cands,
		params,
		deadline_ms,
		check_feas,
		allocator,
		live,
		context_range,
	)
}

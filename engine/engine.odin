// Owns the conversion engine, its scratch storage, and the entry points for full and
// prefix-constrained conversion.
package engine

import "base:runtime"
import "konbu:core/lattice"
import "konbu:core/rank"
import "konbu:core/segs"
import "konbu:dictfile"

Error :: enum u8 {
	None,
	Invalid_Utf8,
	Reading_Too_Long,
	Bad_Constraint,
	Bad_Romaji,
	Out_Of_Memory,
}

// Segment constraint from resizing or fixing a candidate surface (design 5.2, 7.3).
// When `value` is empty, [start, end) acts as a forced segment boundary without fixing the surface.
// When `value` is non-empty, [start, end) is fixed to emit that exact surface.
Constraint :: struct {
	start:           u16,
	end:             u16,
	value:           string,
	lid:             u16,
	rid:             u16,
	has_proper_noun: bool,
}

Convert_Result :: struct {
	candidates:        []Candidate_Output,
	path_ok_failures:  u32,
	feasible_ok:       bool,
	optimal_certified: bool,
	used_incremental:  bool,
	reading_fallback:  bool,
}

Prefix_Result :: struct {
	candidates:       []Candidate_Output,
	path_ok_failures: u32,
	path_ok_failed:   bool,
}

Engine :: struct {
	dict:               dictfile.View,
	allocator:          runtime.Allocator,

	// Cached POS rule IDs and bitmasks from `dict.pos_rules`.
	unknown_pos:        u16,
	number_pos:         u16,
	kanji_number_pos:   u16,
	numeral_mask:       u64,
	counter_mask:       u64,
	proper_noun_mask:   u64,
	suggest_only_mask:  u64,
	isolated_word_mask: u64,

	// Reusable lattice, DP, and A* buffers (zero per-key heap allocations for core search).
	nodes:              []lattice.Node,
	end_offsets:        [lattice.MAX_READING + 2]u32,
	fwd_cost:           []i32,
	fwd_prev:           []u32,
	surf_offsets:       []u32,
	surf_bytes:         []u8,
	heap:               []lattice.Heap_Entry,
	states:             []lattice.Astar_State,
	seen_offsets:       [lattice.MAX_SEEN + 1]u32,
	seen_bytes:         []u8,
	out_path:           [lattice.MAX_READING]u32,
	out_surf:           [lattice.MAX_CAND_BYTES]u8,

	// Per-reading working state.
	runes:              [lattice.MAX_READING]rune,
	rune_offs:          [lattice.MAX_READING + 1]u32,
	enc_key_buf:        [lattice.MAX_READING * 5]u8,
	enc_char_offs:      [lattice.MAX_READING + 1]u32,
	prot_prefix:        [lattice.MAX_READING + 1]u16,

	// Incremental-append cache & last A* search state (for design 5.2 and 5.3 second round).
	prev_reading_buf:   [lattice.MAX_READING * 4]u8,
	prev_reading_len:   u16,
	prev_rune_count:    u16,
	node_count:         u32,
	surf_len:           u32,
	prev_bos_rid:       u16,
	prev_constrained:   bool,
	has_lattice:        bool,
	last_best_cost:     i32,
	last_reachable:     bool,
	last_heap_size:        u32,
	last_state_count:      u32,
	last_seen_count:       u32,
	last_seen_len:         u32,
	last_constraints:           [segs.MAX_SEGMENTS]Constraint,
	last_constraint_val_hashes: [segs.MAX_SEGMENTS]u64,
	last_constraint_count:      u32,
	lattice_epoch:              u64,

	// Active-lattice local POS remap for v3 compact connections (keeps core/lattice untouched).
	pos_to_local:               [lattice.MAX_POS_COUNT]u16,
	local_to_pos:               [lattice.MAX_POS_COUNT]u16,
	local_penalties:            [lattice.MAX_POS_COUNT * 2]u16,
	local_conns:                []i16,
	local_conns_stride:         u32,
	local_pos_count:            u32,
	local_bos_rid:              u16,

	// Settled non-final chunk cache for live > 64-rune typing (`engine/long_convert.odin`).
	settled_cache:              Settled_Chunk_Cache,
}

MAX_CANDIDATES        :: rank.MAX_CANDIDATES // 16

MAX_KEY_RUNES         :: u16(33)

MAX_TOKENS_PER_KEY    :: u32(64)

DEFAULT_MAX_POPS      :: u32(2000)

SECOND_ROUND_MAX_POPS :: u32(5000)

DEFAULT_HEAP_CAP      :: u32(32768)

DEFAULT_SURF_CAP         :: u32(262144)

FALLBACK_SURF_RESERVE    :: int(lattice.MAX_READING) * 4

// Initialize a conversion engine over a borrowed `dictfile.View`.
// The caller must keep `v` alive until `destroy` is called.
init :: proc(v: dictfile.View, allocator := context.allocator) -> (Engine, runtime.Allocator_Error) {
	e := Engine{
		dict      = v,
		allocator = allocator,
	}
	ok := false
	defer if !ok {
		destroy(&e)
	}

	err: runtime.Allocator_Error
	e.nodes, err = make([]lattice.Node, int(lattice.MAX_NODES), allocator)
	if err != .None do return Engine{}, err
	e.fwd_cost, err = make([]i32, int(lattice.MAX_NODES), allocator)
	if err != .None do return Engine{}, err
	e.fwd_prev, err = make([]u32, int(lattice.MAX_NODES), allocator)
	if err != .None do return Engine{}, err
	e.surf_offsets, err = make([]u32, int(lattice.MAX_NODES) + 1, allocator)
	if err != .None do return Engine{}, err
	e.surf_bytes, err = make([]u8, int(DEFAULT_SURF_CAP), allocator)
	if err != .None do return Engine{}, err
	e.heap, err = make([]lattice.Heap_Entry, int(DEFAULT_HEAP_CAP), allocator)
	if err != .None do return Engine{}, err
	e.states, err = make([]lattice.Astar_State, int(lattice.MAX_STATES), allocator)
	if err != .None do return Engine{}, err
	e.seen_bytes, err = make([]u8, 16384, allocator)
	if err != .None do return Engine{}, err
	for i in 0 ..< len(e.pos_to_local) {
		e.pos_to_local[i] = INVALID_LOCAL_POS
	}
	if v.compact_conns {
		init_stride := min(v.pos_count, INITIAL_LOCAL_POS_STRIDE)
		if init_stride > 0 {
			e.local_conns, err = make([]i16, int(init_stride * init_stride), allocator)
			if err != .None do return Engine{}, err
			e.local_conns_stride = init_stride
		}
	}

	// Cache POS rule IDs and bitmasks.
	has_unknown := false
	has_number := false
	for i in 0 ..< len(v.pos_rules.entries) {
		name, name_ok := dictfile.pos_rule_name(v.pos_rules, i)
		if !name_ok {
			continue
		}
		first_id := u16(v.pos_rules.entries[i].first_id)
		bit := u64(1) << u64(i)
		switch name {
		case "Unknown":
			if u32(first_id) < v.pos_count {
				e.unknown_pos = first_id
				has_unknown = true
			}
		case "Number":
			e.numeral_mask |= bit
			if u32(first_id) < v.pos_count {
				e.number_pos = first_id
				has_number = true
			}
		case "KanjiNumber":
			e.numeral_mask |= bit
			if u32(first_id) < v.pos_count {
				e.kanji_number_pos = first_id
			}
		case "CounterSuffixWord":
			e.counter_mask |= bit
		case "FirstName", "LastName", "UniqueNoun":
			e.proper_noun_mask |= bit
		case "SuggestOnlyWord":
			e.suggest_only_mask |= bit
		case "IsolatedWord":
			e.isolated_word_mask |= bit
		}
	}
	if !has_unknown && v.pos_count > 1 {
		e.unknown_pos = 1
	}
	if !has_number {
		e.number_pos = e.unknown_pos
	}

	ok = true
	return e, .None
}

destroy :: proc(e: ^Engine) {
	if e == nil {
		return
	}
	if e.nodes != nil do delete(e.nodes, e.allocator)
	if e.fwd_cost != nil do delete(e.fwd_cost, e.allocator)
	if e.fwd_prev != nil do delete(e.fwd_prev, e.allocator)
	if e.surf_offsets != nil do delete(e.surf_offsets, e.allocator)
	if e.surf_bytes != nil do delete(e.surf_bytes, e.allocator)
	if e.heap != nil do delete(e.heap, e.allocator)
	if e.states != nil do delete(e.states, e.allocator)
	if e.seen_bytes != nil do delete(e.seen_bytes, e.allocator)
	if e.local_conns != nil do delete(e.local_conns, e.allocator)
	clear_settled_chunk_cache(e)
	e^ = Engine{}
}

reset :: proc(e: ^Engine) {
	reset_lattice(e)
	clear_settled_chunk_cache(e)
}

// Convert `reading` into up to `max_cands` (<= 16) distinct whole-sentence candidates ordered
// by Mozc Viterbi/A* cost. Supports incremental append at the end when `constraints` is empty
// and `reading` extends the previous unconstrained reading with the same `bos_rid`.
convert :: proc(
	e: ^Engine,
	reading: string,
	constraints: []Constraint = nil,
	bos_rid: u16 = 0,
	max_cands: u32 = MAX_CANDIDATES,
	check_feas: bool = false,
	allocator := context.allocator,
) -> (Convert_Result, Error) {
	res := Convert_Result{feasible_ok = true}
	if len(reading) == 0 {
		reset(e)
		return res, .None
	}
	rune_count, perr := prepare_reading(e, reading)
	if perr != .None {
		return res, perr
	}
	if cerr := validate_constraints(constraints, rune_count); cerr != .None {
		return res, cerr
	}
	if !dict_loaded(e.dict) {
		reset(e)
		fb, fberr := make_reading_fallback(reading, rune_count, allocator)
		if fberr != .None {
			return res, .Out_Of_Memory
		}
		res.candidates = fb
		res.reading_fallback = true
		return res, .None
	}
	bos := bos_rid
	if u32(bos) >= e.dict.pos_count {
		bos = 0
	}

	// Check if we can incrementally append columns to the cached lattice (design 5.2).
	can_inc := e.has_lattice &&
		!e.prev_constrained &&
		len(constraints) == 0 &&
		bos == e.prev_bos_rid &&
		rune_count >= e.prev_rune_count &&
		len(reading) >= int(e.prev_reading_len) &&
		reading[:e.prev_reading_len] == string(e.prev_reading_buf[:e.prev_reading_len])

	start_pos: u16 = 1
	old_local_pos: u32 = 0
	e.lattice_epoch += 1
	if can_inc {
		res.used_incremental = true
		old_local_pos = e.local_pos_count
		start_pos = e.prev_rune_count + 1
		for col := start_pos; col <= rune_count; col += 1 {
			add_column_nodes(e, reading, col, nil)
		}
	} else {
		reset_local_pos(e)
		// Real POS 0 (BOS/EOS) always maps to local POS 0 so eos_lid == 0 matches real POS 0.
		_ = intern_local_pos(e, 0)
		e.local_bos_rid = intern_local_pos(e, bos)
		e.node_count = 0
		e.surf_len = 0
		e.end_offsets[0] = 0
		e.end_offsets[1] = 0
		for col := u16(1); col <= rune_count; col += 1 {
			add_column_nodes(e, reading, col, constraints)
		}
		start_pos = 1
	}

	if !sync_local_conns(e, old_local_pos, !can_inc) {
		reset(e)
		return res, .Out_Of_Memory
	}

	// Update incremental cache metadata.
	copy(e.prev_reading_buf[:len(reading)], transmute([]u8)reading)
	e.prev_reading_len = u16(len(reading))
	e.prev_rune_count = rune_count
	e.prev_bos_rid = bos
	e.prev_constrained = len(constraints) > 0
	e.last_constraint_count = 0
	for c in constraints {
		if e.last_constraint_count >= segs.MAX_SEGMENTS {
			break
		}
		e.last_constraints[e.last_constraint_count] = Constraint{
			start           = c.start,
			end             = c.end,
			lid             = c.lid,
			rid             = c.rid,
			has_proper_noun = c.has_proper_noun,
		}
		e.last_constraint_val_hashes[e.last_constraint_count] = hash_constraint_value(c.value)
		e.last_constraint_count += 1
	}
	e.has_lattice = true

	// Run forward Viterbi DP (incremental when `start_pos > 1`).
	n := e.node_count
	conns, pens, pos_cnt, bos_local := active_lattice_tables(e)
	fwd_res := lattice.forward(
		e.nodes[:n],
		e.end_offsets[:int(rune_count) + 2],
		rune_count,
		start_pos,
		bos_local,
		0,
		conns,
		pens,
		pos_cnt,
		e.fwd_cost[:n],
		e.fwd_prev[:n],
	)
	e.last_best_cost = fwd_res.best_cost
	e.last_reachable = fwd_res.reachable

	if check_feas {
		res.feasible_ok = check_feasible(e)
	}

	limit := min(max_cands, MAX_CANDIDATES)
	if limit == 0 || !fwd_res.reachable {
		fb, fberr := make_reading_fallback(reading, rune_count, allocator)
		if fberr != .None {
			return res, .Out_Of_Memory
		}
		res.candidates = fb
		res.reading_fallback = true
		return res, .None
	}

	// Backward A* search for up to `limit` distinct surfaces within DEFAULT_MAX_POPS pops.
	seed_astar_heap(e, rune_count, 0)
	col, cerr := collect_candidates(
		e,
		reading,
		rune_count,
		constraints,
		nil,
		limit,
		DEFAULT_MAX_POPS,
		true,
		allocator,
	)
	if cerr != .None {
		return res, cerr
	}
	res.path_ok_failures += col.path_ok_failures
	if col.path_ok_failed || len(col.candidates) == 0 {
		// Design 5.3: if path_ok is false (or no path is produced), fall back to the reading itself.
		fb, fberr := make_reading_fallback(reading, rune_count, allocator)
		if fberr != .None {
			return res, .Out_Of_Memory
		}
		res.candidates = fb
		res.reading_fallback = true
		return res, .None
	}

	res.candidates = col.candidates
	if check_feas {
		res.optimal_certified = (verify_top1_certificate(e, res) == .Certified)
	}
	return res, .None
}

// Continue backward A* search on the current lattice with a surface prefix filter (design 5.3 round 2).
// Replays explicit `constraints` or, when omitted, the active constraint boundaries from the last `convert` call.
// Propagates continuation `path_ok_failures` alongside any collected candidates (LE6).
convert_with_prefix :: proc(
	e: ^Engine,
	filter_prefix: string,
	extra_max_cands: u32 = 8,
	max_pops: u32 = SECOND_ROUND_MAX_POPS,
	constraints: []Constraint = nil,
	allocator := context.allocator,
) -> (Prefix_Result, Error) {
	if !dict_loaded(e.dict) || !e.has_lattice || !e.last_reachable || e.last_heap_size == 0 || extra_max_cands == 0 {
		return Prefix_Result{}, .None
	}
	active_constraints := constraints
	if len(active_constraints) == 0 && e.last_constraint_count > 0 {
		active_constraints = e.last_constraints[:e.last_constraint_count]
	}
	reading := string(e.prev_reading_buf[:e.prev_reading_len])
	rune_count := e.prev_rune_count
	pref_bytes := transmute([]u8)filter_prefix
	if u32(len(pref_bytes)) > lattice.MAX_CAND_BYTES {
		return Prefix_Result{}, .None
	}

	pops_budget := min(max_pops, lattice.MAX_POPS)
	col, cerr := collect_candidates(
		e,
		reading,
		rune_count,
		active_constraints,
		pref_bytes,
		extra_max_cands,
		pops_budget,
		false,
		allocator,
	)
	if cerr != .None {
		return Prefix_Result{}, cerr
	}
	return Prefix_Result{
		candidates       = col.candidates,
		path_ok_failures = col.path_ok_failures,
		path_ok_failed   = col.path_ok_failed,
	}, .None
}

// True iff `v` carries a loaded dictionary whose dimensions satisfy `Lattice.BoundedLattice`
// (non-zero `pos_count <= MAX_POS_COUNT` and valid flat or v3 compact connection and penalty tables).
dict_loaded :: proc(v: dictfile.View) -> bool {
	if v.pos_count == 0 || v.pos_count > lattice.MAX_POS_COUNT {
		return false
	}
	pc := int(v.pos_count)
	if !v.compact_conns {
		if len(v.connections) != pc * pc {
			return false
		}
	} else {
		if !dictfile.view_is_valid(v) {
			return false
		}
	}
	if len(v.penalties) != pc * 2 {
		return false
	}
	return true
}

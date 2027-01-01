package engine

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import "konbu:core/dict"
import "konbu:core/lattice"
import "konbu:core/rank"
import "konbu:core/segs"
import "konbu:core/verify"
import "konbu:dictfile"

MAX_CANDIDATES        :: rank.MAX_CANDIDATES // 16
MAX_KEY_RUNES         :: u16(33)
MAX_TOKENS_PER_KEY    :: u32(64)
DEFAULT_MAX_POPS      :: u32(2000)
SECOND_ROUND_MAX_POPS :: u32(5000)
DEFAULT_HEAP_CAP      :: u32(32768)
DEFAULT_SURF_CAP         :: u32(262144)
FALLBACK_SURF_RESERVE    :: int(lattice.MAX_READING) * 4
INVALID_LOCAL_POS        :: u16(0xFFFF)
INITIAL_LOCAL_POS_STRIDE :: u32(128)

#assert(dictfile.MAX_PENALTY == lattice.MAX_PENALTY)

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

Seg_Candidate_Kind :: enum u8 {
	Homophone,
	Hiragana,
	Fullwidth_Katakana,
	Halfwidth_Katakana,
	Fullwidth_Ascii,
	Halfwidth_Ascii,
	Kanji_Digits,
	Kanji_Numeral,
	Symbol,
	Single_Kanji,
	User_Dict,
}

Typed_Slot :: enum u8 {
	None,
	First_Whole,  // whole-composition typed letters at index 0 (Kana mode unless Japanese nearly certain)
	First_Seg,    // single-segment typed letters at index 0 (Kana mode unless Japanese nearly certain)
	Second_Whole, // whole-composition typed letters at index 1
	Second_Seg,   // segment's own typed letters at index 1 (or 2 after whole-comp slot)
	Page1_Last,   // Romaji unmatched typed letters at last place on page 1
}

Seg_Candidate :: struct {
	surface:         string,
	kind:            Seg_Candidate_Kind,
	first_lid:       u16,
	last_rid:        u16,
	has_proper_noun: bool,
	cost:            i32,
	has_cost:        bool,
	whole_comp:      bool,
	typed_slot:      Typed_Slot,
	pair_form:       u8, // 0 = non-pair; k >= 1 = enclosing-mark candidate with form_idx = int(k - 1)
	span_start:      u16, // span_end > span_start: replaces reading [span_start, span_end)
	span_end:        u16,
	span_split:      u16, // span_start < span_split < span_end: [start, split) typed + [split, end) jp
}

Engine :: struct {
	dict:               dictfile.View,
	allocator:          runtime.Allocator,

	// Cached POS rule IDs and bitmasks from `dict.pos_rules`.
	unknown_pos:        u16,
	number_pos:         u16,
	kanji_number_pos:   u16,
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
			if u32(first_id) < v.pos_count {
				e.number_pos = first_id
				has_number = true
			}
		case "KanjiNumber":
			if u32(first_id) < v.pos_count {
				e.kanji_number_pos = first_id
			}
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

@(private = "package")
reset_local_pos :: proc(e: ^Engine) {
	for i in u32(0) ..< e.local_pos_count {
		e.pos_to_local[e.local_to_pos[i]] = INVALID_LOCAL_POS
	}
	e.local_pos_count = 0
	e.local_bos_rid = 0
}

@(private = "package")
intern_local_pos :: proc(e: ^Engine, real_pos: u16) -> u16 {
	if !e.dict.compact_conns {
		return real_pos
	}
	rp := real_pos
	if u32(rp) >= e.dict.pos_count {
		rp = 0
	}
	loc := e.pos_to_local[rp]
	if loc != INVALID_LOCAL_POS {
		return loc
	}
	loc = u16(e.local_pos_count)
	e.pos_to_local[rp] = loc
	e.local_to_pos[loc] = rp
	e.local_penalties[u32(loc) * 2] = e.dict.penalties[u32(rp) * 2]
	e.local_penalties[u32(loc) * 2 + 1] = e.dict.penalties[u32(rp) * 2 + 1]
	e.local_pos_count += 1
	return loc
}

@(private = "package")
real_pos_of :: proc(e: ^Engine, pos_id: u16) -> u16 {
	if !e.dict.compact_conns {
		return pos_id
	}
	if u32(pos_id) < e.local_pos_count {
		return e.local_to_pos[pos_id]
	}
	return 0
}

@(private = "file")
fill_local_conns_block :: proc(
	v: dictfile.View,
	local_to_pos: []u16,
	dst: []i16,
	stride: u32,
	r0, r1, c0, c1: u32,
) {
	cc := v.conn_compact
	wpr := u32(cc.words_per_row)
	cpr := u32(cc.chunks_per_row)
	for lr := r0; lr < r1; lr += 1 {
		r := local_to_pos[lr]
		dst_off := lr * stride
		for lc := c0; lc < c1; lc += 1 {
			c := local_to_pos[lc]
			dst[dst_off + lc] = dict.edge_cost_compact(
				cc.mask,
				cc.row_bases,
				cc.row_modes,
				cc.chunk_ranks,
				cc.exc_vals,
				wpr,
				cpr,
				r,
				c,
			)
		}
	}
}

@(private = "package")
sync_local_conns :: proc(e: ^Engine, old_count: u32, full_rebuild: bool) -> bool {
	if !e.dict.compact_conns {
		return true
	}
	new_count := e.local_pos_count
	if new_count == 0 {
		return true
	}
	want_stride := min(e.dict.pos_count, ((max(new_count, INITIAL_LOCAL_POS_STRIDE) + 63) / 64) * 64)
	target_stride := e.local_conns_stride
	rebuild := full_rebuild
	if rebuild || new_count > target_stride {
		target_stride = want_stride
		rebuild = true
	}
	needed := int(target_stride * target_stride)
	if len(e.local_conns) < needed {
		new_buf, err := make([]i16, needed, e.allocator)
		if err != .None {
			return false
		}
		if e.local_conns != nil {
			delete(e.local_conns, e.allocator)
		}
		e.local_conns = new_buf
		rebuild = true
	}
	e.local_conns_stride = target_stride
	if rebuild {
		fill_local_conns_block(e.dict, e.local_to_pos[:], e.local_conns, target_stride, 0, new_count, 0, new_count)
	} else if new_count > old_count {
		fill_local_conns_block(e.dict, e.local_to_pos[:], e.local_conns, target_stride, old_count, new_count, 0, new_count)
		fill_local_conns_block(e.dict, e.local_to_pos[:], e.local_conns, target_stride, 0, old_count, old_count, new_count)
	}
	return true
}

@(private = "package")
active_lattice_tables :: proc(e: ^Engine) -> (conns: []i16, penalties: []u16, pos_count: u32, bos_rid: u16) {
	if !e.dict.compact_conns {
		return e.dict.connections, e.dict.penalties, e.dict.pos_count, e.prev_bos_rid
	}
	s := e.local_conns_stride
	return e.local_conns[:s * s], e.local_penalties[:s * 2], s, e.local_bos_rid
}

reset_lattice :: proc(e: ^Engine) {
	reset_local_pos(e)
	e.lattice_epoch += 1
	e.has_lattice = false
	e.prev_reading_len = 0
	e.prev_rune_count = 0
	e.node_count = 0
	e.surf_len = 0
	e.prev_constrained = false
	e.last_heap_size = 0
	e.last_state_count = 0
	e.last_seen_count = 0
	e.last_seen_len = 0
	e.last_constraint_count = 0
}

reset :: proc(e: ^Engine) {
	reset_lattice(e)
	clear_settled_chunk_cache(e)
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

free_seg_candidates :: proc(cands: []Seg_Candidate, allocator := context.allocator) {
	for &c in cands {
		if c.surface != "" do delete(c.surface, allocator)
	}
	if cands != nil do delete(cands, allocator)
}

// Verify that every maximal contiguous run of protected runes (ASCII digits, Latin, ASCII symbols)
// in `reading` appears verbatim, in order, in `surface`, delegating directly to the Lean-proved
// `core/verify.verify_protected_spans`.
verify_protected_spans :: proc(reading: string, surface: string) -> bool {
	if len(reading) == 0 {
		return true
	}
	r_stack: [256]u32
	s_stack: [256]u32
	r_dyn: [dynamic]u32
	s_dyn: [dynamic]u32
	defer delete(r_dyn)
	defer delete(s_dyn)

	r_slice: []u32
	r_cnt := 0
	use_r_dyn := false
	for i := 0; i < len(reading); {
		r, w := utf8.decode_rune_in_string(reading[i:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return false
		}
		if !use_r_dyn && r_cnt < len(r_stack) {
			r_stack[r_cnt] = u32(r)
			r_cnt += 1
		} else {
			if !use_r_dyn {
				if _, err := append(&r_dyn, ..r_stack[:r_cnt]); err != .None do return false
				use_r_dyn = true
			}
			if _, err := append(&r_dyn, u32(r)); err != .None do return false
		}
		i += w
	}
	r_slice = r_dyn[:] if use_r_dyn else r_stack[:r_cnt]

	s_slice: []u32
	s_cnt := 0
	use_s_dyn := false
	for i := 0; i < len(surface); {
		r, w := utf8.decode_rune_in_string(surface[i:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return false
		}
		if !use_s_dyn && s_cnt < len(s_stack) {
			s_stack[s_cnt] = u32(r)
			s_cnt += 1
		} else {
			if !use_s_dyn {
				if _, err := append(&s_dyn, ..s_stack[:s_cnt]); err != .None do return false
				use_s_dyn = true
			}
			if _, err := append(&s_dyn, u32(r)); err != .None do return false
		}
		i += w
	}
	s_slice = s_dyn[:] if use_s_dyn else s_stack[:s_cnt]

	return verify.verify_protected_spans(r_slice, s_slice)
}

@(private = "file")
node_surface_preserves_protected :: proc(reading_slice: string, val_str: string, all_protected: bool) -> bool {
	if all_protected {
		return val_str == reading_slice
	}
	return verify_protected_spans(reading_slice, val_str)
}

@(private = "package")
prepare_reading :: proc(e: ^Engine, reading: string) -> (u16, Error) {
	n_runes, ok := split_runes(reading, e.rune_offs[:], int(lattice.MAX_READING))
	if !ok {
		if len(reading) > 0 && n_runes >= int(lattice.MAX_READING) {
			return 0, .Reading_Too_Long
		}
		return 0, .Invalid_Utf8
	}
	enc_pos: u32 = 0
	prot_count: u16 = 0
	e.enc_char_offs[0] = 0
	e.prot_prefix[0] = 0
	for i in 0 ..< n_runes {
		b0 := e.rune_offs[i]
		b1 := e.rune_offs[i + 1]
		r, w := utf8.decode_rune_in_string(reading[b0:b1])
		e.runes[i] = r
		if is_protected_rune(r) {
			prot_count += 1
		}
		e.prot_prefix[i + 1] = prot_count
		if r >= 0x3041 && r <= 0x3096 {
			e.enc_key_buf[enc_pos] = u8(r - 0x3041 + 1)
			enc_pos += 1
		} else if r == 0x30FC {
			e.enc_key_buf[enc_pos] = 87
			enc_pos += 1
		} else {
			e.enc_key_buf[enc_pos] = 255
			enc_pos += 1
			for k in 0 ..< w {
				e.enc_key_buf[enc_pos] = reading[int(b0) + k]
				enc_pos += 1
			}
		}
		e.enc_char_offs[i + 1] = enc_pos
	}
	return u16(n_runes), .None
}

@(private = "package")
validate_constraints :: proc(constraints: []Constraint, reading_len: u16) -> Error {
	for i in 0 ..< len(constraints) {
		c := constraints[i]
		if c.start >= c.end || c.end > reading_len {
			return .Bad_Constraint
		}
		for j in i + 1 ..< len(constraints) {
			o := constraints[j]
			if c.start < o.end && o.start < c.end {
				return .Bad_Constraint
			}
		}
	}
	return .None
}

@(private = "package")
span_allowed_by_constraints :: proc(s: u16, end: u16, constraints: []Constraint) -> (allowed: bool, fixed_val: string, is_fixed: bool) {
	for c in constraints {
		// Crossing either constraint boundary is forbidden.
		if (s < c.start && c.start < end) || (s < c.end && c.end < end) {
			return false, "", false
		}
		// Inside a fixed-value constraint: only exact [c.start, c.end) is allowed.
		if c.value != "" && s >= c.start && end <= c.end {
			if s == c.start && end == c.end {
				return true, c.value, true
			}
			return false, "", false
		}
	}
	return true, "", false
}

@(private = "package")
push_lattice_node :: proc(e: ^Engine, node: lattice.Node, surface: string, is_fallback: bool) -> bool {
	surf_limit := len(e.surf_bytes)
	if !is_fallback {
		surf_limit = max(0, surf_limit - FALLBACK_SURF_RESERVE)
	}
	if int(e.surf_len) + len(surface) > surf_limit {
		return false
	}
	nd := node
	nd.lid = intern_local_pos(e, nd.lid)
	nd.rid = intern_local_pos(e, nd.rid)
	res := lattice.add_node(e.nodes, e.node_count, nd, is_fallback)
	if !res.added {
		return false
	}
	idx := e.node_count
	e.surf_offsets[idx] = e.surf_len
	copy(e.surf_bytes[e.surf_len:], transmute([]u8)surface)
	e.surf_len += u32(len(surface))
	e.surf_offsets[idx + 1] = e.surf_len
	e.node_count = res.count
	return true
}

@(private = "package")
add_column_nodes :: proc(e: ^Engine, reading: string, end: u16, constraints: []Constraint) {
	v := e.dict
	e.end_offsets[end] = e.node_count

	// If a fixed-value constraint ends at `end`, emit only that fixed span (plus any non-overlapping spans ending at `end`?
	// No — any span ending at `end` overlaps `[c.start, end)` so ONLY `start == c.start` is permitted!).
	for c in constraints {
		if c.end == end && c.value != "" {
			// Look up real POS/cost from dictionary if `c.value` is present for this reading span.
			best_lid := c.lid if (c.lid != 0 && u32(c.lid) < v.pos_count) else e.unknown_pos
			best_rid := c.rid if (c.rid != 0 && u32(c.rid) < v.pos_count) else e.unknown_pos
			best_cost := u16(1000)
			best_val_id := u32(0)
			best_flags := lattice.NODE_FLAG_FIXED
			if c.has_proper_noun {
				best_flags |= lattice.NODE_FLAG_PROPER_NOUN
			}
			if (c.lid == 0 || c.rid == 0) && end - c.start <= MAX_KEY_RUNES {
				enc := e.enc_key_buf[e.enc_char_offs[c.start]:e.enc_char_offs[end]]
				_, sp, found := dictfile.find_key_span(v, enc)
				tok_total := dictfile.token_count(v)
				if found && sp.start <= tok_total && sp.count <= tok_total - sp.start {
					val_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
					for ti := sp.start; ti < sp.start + sp.count; ti += 1 {
						tok, tok_ok := dictfile.token_at(v, ti)
						if !tok_ok {
							if ti >= tok_total do break
							continue
						}
						if u32(tok.lid) >= v.pos_count || u32(tok.rid) >= v.pos_count {
							continue
						}
						val_str, val_ok := dictfile.read_value(v, tok.value_idx, val_buf[:])
						if val_ok && val_str == c.value {
							best_lid = tok.lid
							best_rid = tok.rid
							best_cost = min(tok.cost, lattice.MAX_WORD_COST)
							best_val_id = tok.value_idx
							if int(tok.lid) < len(v.pos_classes) && (v.pos_classes[tok.lid] & e.proper_noun_mask) != 0 {
								best_flags |= lattice.NODE_FLAG_PROPER_NOUN
							}
							break
						}
					}
				}
			}
			if int(best_lid) < len(v.pos_classes) && (v.pos_classes[best_lid] & e.proper_noun_mask) != 0 {
				best_flags |= lattice.NODE_FLAG_PROPER_NOUN
			}
			_ = push_lattice_node(e, lattice.Node{
				start    = c.start,
				end      = end,
				lid      = best_lid,
				rid      = best_rid,
				wcost    = best_cost,
				value_id = best_val_id,
				flags    = best_flags,
			}, c.value, true)
			e.end_offsets[end + 1] = e.node_count
			return
		}
	}

	// 1. Dictionary lookups for spans [start, end) of length 1..MAX_KEY_RUNES.
	min_start := u16(0)
	if end > MAX_KEY_RUNES {
		min_start = end - MAX_KEY_RUNES
	}
	for s := min_start; s < end; s += 1 {
		if len(constraints) > 0 {
			allowed, _, _ := span_allowed_by_constraints(s, end, constraints)
			if !allowed {
				continue
			}
		}
		enc := e.enc_key_buf[e.enc_char_offs[s]:e.enc_char_offs[end]]
		_, sp, found := dictfile.find_key_span(v, enc)
		tok_total := dictfile.token_count(v)
		if !found || sp.start > tok_total || sp.count > tok_total - sp.start {
			continue
		}
		prot_cnt := e.prot_prefix[end] - e.prot_prefix[s]
		has_prot := prot_cnt > 0
		all_prot := prot_cnt == (end - s)
		reading_slice := reading[e.rune_offs[s]:e.rune_offs[end]]

		val_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
		added_for_key: u32 = 0
		for ti := sp.start; ti < sp.start + sp.count && added_for_key < MAX_TOKENS_PER_KEY; ti += 1 {
			tok, tok_ok := dictfile.token_at(v, ti)
			if !tok_ok {
				if ti >= tok_total do break
				continue
			}
			if u32(tok.lid) >= v.pos_count || u32(tok.rid) >= v.pos_count {
				continue
			}
			if int(tok.lid) < len(v.pos_classes) {
				pos_cls := v.pos_classes[tok.lid]
				if (pos_cls & (e.suggest_only_mask | e.isolated_word_mask)) != 0 {
					continue
				}
			}
			val_str, val_ok := dictfile.read_value(v, tok.value_idx, val_buf[:])
			if !val_ok || len(val_str) == 0 {
				continue
			}
			// Half-width first: never emit a full-width ASCII dictionary form in unconstrained conversion
			// (full-width forms remain available in segment_candidates after half-width).
			norm_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
			if contains_disallowed_fullwidth_ascii(reading_slice, val_str) {
				if n_str, _, n_ok := normalize_ascii_width_into(val_str, norm_buf[:], reading_slice); n_ok && len(n_str) > 0 {
					val_str = n_str
				}
			}
			if has_prot && !node_surface_preserves_protected(reading_slice, val_str, all_prot) {
				continue
			}
			flags: u8 = 0
			if has_prot {
				flags |= lattice.NODE_FLAG_PROTECTED
			}
			if int(tok.lid) < len(v.pos_classes) && (v.pos_classes[tok.lid] & e.proper_noun_mask) != 0 {
				flags |= lattice.NODE_FLAG_PROPER_NOUN
			}
			wcost := tok.cost
			if wcost > lattice.MAX_WORD_COST {
				wcost = lattice.MAX_WORD_COST
			}
			if !push_lattice_node(e, lattice.Node{
				start    = s,
				end      = end,
				lid      = tok.lid,
				rid      = tok.rid,
				wcost    = wcost,
				value_id = tok.value_idx,
				flags    = flags,
			}, val_str, false) {
				break
			}
			added_for_key += 1
		}
	}

	// 2. Prefix-consistent run node for digits, Latin, ASCII symbols, and katakana runs.
	last_r := e.runes[end - 1]
	cls := rune_class(last_r)
	run_start := end - 1
	for run_start > 0 && rune_class(e.runes[run_start - 1]) == cls {
		run_start -= 1
	}
	if cls == .Digit || cls == .Latin || cls == .Ascii_Symbol {
		if run_start < end - 1 {
			allowed := true
			if len(constraints) > 0 {
				allowed, _, _ = span_allowed_by_constraints(run_start, end, constraints)
			}
			if allowed {
				pos_id := e.number_pos if cls == .Digit else e.unknown_pos
				wcost := u16(3000) if cls == .Digit else u16(4000)
				run_str := reading[e.rune_offs[run_start]:e.rune_offs[end]]
				_ = push_lattice_node(e, lattice.Node{
					start = run_start,
					end   = end,
					lid   = pos_id,
					rid   = pos_id,
					wcost = wcost,
					flags = lattice.NODE_FLAG_PROTECTED,
				}, run_str, false)
			}
		}
	} else if cls == .Katakana || last_r == 0x30FC {
		kata_start := end - 1
		for kata_start > 0 {
			pr := e.runes[kata_start - 1]
			if rune_class(pr) != .Katakana && pr != 0x30FC {
				break
			}
			kata_start -= 1
		}
		for kata_start < end && e.runes[kata_start] == 0x30FC {
			kata_start += 1
		}
		if end - kata_start >= 2 {
			allowed := true
			if len(constraints) > 0 {
				allowed, _, _ = span_allowed_by_constraints(kata_start, end, constraints)
			}
			if allowed {
				run_str := reading[e.rune_offs[kata_start]:e.rune_offs[end]]
				_ = push_lattice_node(e, lattice.Node{
					start = kata_start,
					end   = end,
					lid   = e.unknown_pos,
					rid   = e.unknown_pos,
					wcost = 16383,
				}, run_str, false)
			}
		}
	}

	// 3. Guaranteed 1-char fallback node using reserved fallback capacity (design 5.2).
	fb_allowed := true
	if len(constraints) > 0 {
		fb_allowed, _, _ = span_allowed_by_constraints(end - 1, end, constraints)
	}
	if fb_allowed {
		fb_str := reading[e.rune_offs[end - 1]:e.rune_offs[end]]
		fb_norm_buf: [8]u8
		if contains_disallowed_fullwidth_ascii(fb_str, fb_str) {
			if n_str, _, n_ok := normalize_ascii_width_into(fb_str, fb_norm_buf[:], fb_str); n_ok && len(n_str) > 0 {
				fb_str = n_str
			}
		}
		fb_pos := e.number_pos if cls == .Digit else e.unknown_pos
		fb_cost := u16(3000) if cls == .Digit else (u16(4000) if is_protected_rune(last_r) else lattice.MAX_WORD_COST)
		fb_flags := lattice.NODE_FLAG_FALLBACK | (lattice.NODE_FLAG_PROTECTED if is_protected_rune(last_r) else u8(0))
		_ = push_lattice_node(e, lattice.Node{
			start = end - 1,
			end   = end,
			lid   = fb_pos,
			rid   = fb_pos,
			wcost = fb_cost,
			flags = fb_flags,
		}, fb_str, true)
	}

	e.end_offsets[end + 1] = e.node_count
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

@(private = "file")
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

@(private = "package")
Collect_Result :: struct {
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
) -> (Collect_Result, Error) {
	res := Collect_Result{}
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
			return Collect_Result{}, .Out_Of_Memory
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
			return Collect_Result{}, .Out_Of_Memory
		}
		if use_stack {
			stack_buf[count] = cand
			count += 1
		} else {
			if _, aerr := append(&dyn_buf, cand); aerr != .None {
				free_candidate_output(&cand, allocator)
				return Collect_Result{}, .Out_Of_Memory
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
		return Collect_Result{}, .Out_Of_Memory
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

@(private = "file")
hash_constraint_value :: proc(v: string) -> u64 {
	h: u64 = 14695981039346656037
	for i := 0; i < len(v); i += 1 {
		h ~= u64(v[i])
		h *= 1099511628211
	}
	return h
}

// True iff `e`'s currently cached lattice and A* heap match `(reading, bos_rid, constraints)`.
lattice_matches :: proc(
	e: ^Engine,
	reading: string,
	bos_rid: u16,
	constraints: []Constraint,
) -> bool {
	if e == nil || !e.has_lattice || !e.last_reachable || e.last_heap_size == 0 {
		return false
	}
	if int(e.prev_reading_len) != len(reading) || string(e.prev_reading_buf[:e.prev_reading_len]) != reading {
		return false
	}
	expected_bos := bos_rid
	if u32(expected_bos) >= e.dict.pos_count {
		expected_bos = 0
	}
	if e.prev_bos_rid != expected_bos {
		return false
	}
	if len(constraints) > int(segs.MAX_SEGMENTS) || u32(len(constraints)) != e.last_constraint_count {
		return false
	}
	for c, i in constraints {
		lc := e.last_constraints[i]
		if c.start != lc.start ||
		   c.end != lc.end ||
		   c.lid != lc.lid ||
		   c.rid != lc.rid ||
		   c.has_proper_noun != lc.has_proper_noun ||
		   hash_constraint_value(c.value) != e.last_constraint_val_hashes[i] {
			return false
		}
	}
	return true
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

@(private = "package")
is_all_digits_surface :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for r in s {
		if !((r >= '0' && r <= '9') || (r >= 0xFF10 && r <= 0xFF19)) {
			return false
		}
	}
	return true
}

@(private = "package")
translit_pos_id :: proc(e: ^Engine, surface: string, kind: Seg_Candidate_Kind) -> u16 {
	if !dict_loaded(e.dict) {
		return 0
	}
	switch kind {
	case .Kanji_Digits, .Kanji_Numeral:
		if e.kanji_number_pos != 0 && u32(e.kanji_number_pos) < e.dict.pos_count {
			return e.kanji_number_pos
		}
		return e.number_pos
	case .Fullwidth_Ascii, .Halfwidth_Ascii:
		if is_all_digits_surface(surface) {
			return e.number_pos
		}
		return e.unknown_pos
	case .Homophone, .Hiragana, .Fullwidth_Katakana, .Halfwidth_Katakana, .Symbol, .Single_Kanji, .User_Dict:
		return e.unknown_pos
	}
	return e.unknown_pos
}

@(private = "file")
append_unique_seg_cand :: proc(
	list: ^[dynamic]Seg_Candidate,
	surface: string,
	kind: Seg_Candidate_Kind,
	take_ownership: bool,
	allocator: runtime.Allocator,
	first_lid: u16 = 0,
	last_rid: u16 = 0,
	has_proper_noun: bool = false,
) -> runtime.Allocator_Error {
	if len(surface) == 0 {
		if take_ownership && surface != "" {
			delete(surface, allocator)
		}
		return .None
	}
	for existing in list^ {
		if existing.surface == surface {
			if take_ownership {
				delete(surface, allocator)
			}
			return .None
		}
	}
	s := surface
	if !take_ownership {
		cloned, cerr := strings.clone(surface, allocator)
		if cerr != .None {
			return cerr
		}
		s = cloned
	}
	if _, aerr := append(list, Seg_Candidate{
		surface         = s,
		kind            = kind,
		first_lid       = first_lid,
		last_rid        = last_rid,
		has_proper_noun = has_proper_noun,
	}); aerr != .None {
		delete(s, allocator)
		return aerr
	}
	return .None
}

// Build the candidate list for a single focused segment reading:
// homophones, transliterations (hiragana, full/half-width katakana, full/half-width ASCII/digits,
// kanji digits & numerals), symbols, and single kanji (design 5.5, S03 #6).
segment_candidates :: proc(
	e: ^Engine,
	seg_reading: string,
	allocator := context.allocator,
	word_order := false,
) -> ([]Seg_Candidate, Error) {
	if len(seg_reading) == 0 {
		return nil, .None
	}
	if !dict_loaded(e.dict) {
		fb, serr := make([]Seg_Candidate, 1, allocator)
		if serr != .None {
			return nil, .Out_Of_Memory
		}
		sc, cerr := strings.clone(seg_reading, allocator)
		if cerr != .None {
			delete(fb, allocator)
			return nil, .Out_Of_Memory
		}
		fb[0] = Seg_Candidate{surface = sc, kind = .Hiragana}
		return fb, .None
	}
	out, oerr := make([dynamic]Seg_Candidate, 0, 32, allocator)
	if oerr != .None {
		return nil, .Out_Of_Memory
	}
	ok := false
	defer if !ok {
		for &c in out {
			if c.surface != "" do delete(c.surface, allocator)
		}
		delete(out)
	}

	v := e.dict
	enc_buf: [lattice.MAX_READING * 5]u8
	enc_len, enc_ok := dictfile.encode_key(seg_reading, enc_buf[:])

	// 1. Direct dictionary homophones (sorted cheapest-first in konbu.dict).
	if enc_ok {
		enc := enc_buf[:enc_len]
		_, sp, found := dictfile.find_key_span(v, enc)
		tok_total := dictfile.token_count(v)
		if found && sp.start <= tok_total && sp.count <= tok_total - sp.start {
			val_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
			added: u32 = 0
			for ti := sp.start; ti < sp.start + sp.count && added < MAX_TOKENS_PER_KEY; ti += 1 {
				tok, tok_ok := dictfile.token_at(v, ti)
				if !tok_ok {
					if ti >= tok_total do break
					continue
				}
				if u32(tok.lid) >= v.pos_count || u32(tok.rid) >= v.pos_count {
					continue
				}
				if int(tok.lid) < len(v.pos_classes) && (v.pos_classes[tok.lid] & e.suggest_only_mask) != 0 {
					continue
				}
				val_str, val_ok := dictfile.read_value(v, tok.value_idx, val_buf[:])
				if !val_ok || len(val_str) == 0 {
					continue
				}
				is_pn := int(tok.lid) < len(v.pos_classes) && (v.pos_classes[tok.lid] & e.proper_noun_mask) != 0
				if err := append_unique_seg_cand(&out, val_str, .Homophone, false, allocator, tok.lid, tok.rid, is_pn); err != .None {
					return nil, .Out_Of_Memory
				}
				added += 1
			}
		}
	}

	// 2. Multi-morpheme conversions for the segment reading (when direct lookup had few/no entries).
	if conv_res, cerr := convert(e, seg_reading, nil, 0, 8, false, allocator); cerr == .None {
		defer free_convert_result(&conv_res, allocator)
		for c in conv_res.candidates {
			flid := c.segs[0].first_lid if len(c.segs) > 0 else e.unknown_pos
			lrid := c.segs[len(c.segs) - 1].last_rid if len(c.segs) > 0 else e.unknown_pos
			existing_idx := -1
			for item, ii in out {
				if item.surface == c.surface {
					existing_idx = ii
					break
				}
			}
			if existing_idx >= 0 {
				if !out[existing_idx].has_cost || c.cost < out[existing_idx].cost {
					out[existing_idx].cost = c.cost
					out[existing_idx].has_cost = true
				}
			} else {
				if err := append_unique_seg_cand(&out, c.surface, .Homophone, false, allocator, flid, lrid, c.has_proper_noun); err != .None {
					return nil, .Out_Of_Memory
				}
				if len(out) > 0 && out[len(out) - 1].surface == c.surface {
					out[len(out) - 1].cost = c.cost
					out[len(out) - 1].has_cost = true
				}
			}
		}
		// In a word column, prefer complete dictionary words by path cost
		// over inflected fragments sorted only by their token cost.
		if word_order {
			for i := len(conv_res.candidates)-1; i >= 0; i -= 1 {
				cand := conv_res.candidates[i]
				if cand.path_len != 1 do continue
				for item,j in out {
					if item.surface == cand.surface {
						promote_word(out[:], j)
						break
					}
				}
			}
		}
	} else if cerr == .Out_Of_Memory {
		return nil, .Out_Of_Memory
	}

	// 3. Transliterations: hiragana, full-width katakana, half-width katakana,
	//    full-width ASCII, half-width ASCII, kanji digits & traditional numerals.
	if hira, err := to_hiragana(seg_reading, allocator); err == .None {
		p := translit_pos_id(e, hira, .Hiragana)
		if aerr := append_unique_seg_cand(&out, hira, .Hiragana, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	} else {
		return nil, .Out_Of_Memory
	}
	if kata, err := to_fullwidth_katakana(seg_reading, allocator); err == .None {
		p := translit_pos_id(e, kata, .Fullwidth_Katakana)
		if aerr := append_unique_seg_cand(&out, kata, .Fullwidth_Katakana, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	} else {
		return nil, .Out_Of_Memory
	}
	if hkata, err := to_halfwidth_katakana(seg_reading, allocator); err == .None {
		p := translit_pos_id(e, hkata, .Halfwidth_Katakana)
		if aerr := append_unique_seg_cand(&out, hkata, .Halfwidth_Katakana, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	} else {
		return nil, .Out_Of_Memory
	}
	if hw, err := to_halfwidth_ascii(seg_reading, allocator); err == .None {
		p := translit_pos_id(e, hw, .Halfwidth_Ascii)
		if aerr := append_unique_seg_cand(&out, hw, .Halfwidth_Ascii, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	} else {
		return nil, .Out_Of_Memory
	}
	if fw, err := to_fullwidth_ascii(seg_reading, allocator); err == .None {
		p := translit_pos_id(e, fw, .Fullwidth_Ascii)
		if aerr := append_unique_seg_cand(&out, fw, .Fullwidth_Ascii, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	} else {
		return nil, .Out_Of_Memory
	}
	if kpos, is_dig, err := digits_to_kanji_positional(seg_reading, allocator); err != .None {
		return nil, .Out_Of_Memory
	} else if is_dig {
		p := translit_pos_id(e, kpos, .Kanji_Digits)
		if aerr := append_unique_seg_cand(&out, kpos, .Kanji_Digits, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	}
	if knum, is_dig2, err := digits_to_kanji_numeral(seg_reading, allocator); err != .None {
		return nil, .Out_Of_Memory
	} else if is_dig2 {
		p := translit_pos_id(e, knum, .Kanji_Numeral)
		if aerr := append_unique_seg_cand(&out, knum, .Kanji_Numeral, true, allocator, p, p, false); aerr != .None {
			return nil, .Out_Of_Memory
		}
	}

	// 4. Symbols and single kanji extras from konbu.dict (design 5.5).
	if enc_ok {
		enc := enc_buf[:enc_len]
		if start, cnt, found := dictfile.lookup_extras(v.symbols, enc); found {
			for idx := start; idx < start + cnt; idx += 1 {
				item, iok := dictfile.extra_item(v.symbols, idx)
				if !iok do continue
				p := translit_pos_id(e, item, .Symbol)
				if aerr := append_unique_seg_cand(&out, item, .Symbol, false, allocator, p, p, false); aerr != .None {
					return nil, .Out_Of_Memory
				}
			}
		}
		if start, cnt, found := dictfile.lookup_extras(v.single_kanji, enc); found {
			for idx := start; idx < start + cnt; idx += 1 {
				item, iok := dictfile.extra_item(v.single_kanji, idx)
				if !iok do continue
				p := translit_pos_id(e, item, .Single_Kanji)
				if aerr := append_unique_seg_cand(&out, item, .Single_Kanji, false, allocator, p, p, false); aerr != .None {
					return nil, .Out_Of_Memory
				}
			}
		}
	}

	if len(out) == 0 {
		delete(out)
		ok = true
		return nil, .None
	}
	if herr := ensure_halfwidth_before_fullwidth_dynamic(&out, seg_reading, allocator); herr != .None {
		return nil, herr
	}
	out_slice, serr := make([]Seg_Candidate, len(out), allocator)
	if serr != .None {
		return nil, .Out_Of_Memory
	}
	copy(out_slice, out[:])
	delete(out)
	ok = true
	return out_slice, .None
}

// Build an effective baseline from `reading` and fixed constraints, splitting unfixed protected
// runs at fixed boundaries, and check every remaining protected run and fixed surface with the
// verified `core/rank.admissible` procedure (design 6, LT10).
@(private = "package")
candidate_is_admissible :: proc(reading: string, cand_surface: string, constraints: []Constraint, cand_segs: []Segment_Output) -> bool {
	if len(cand_surface) > int(rank.MAX_TEXT_BYTES) {
		return false
	}

	// Collect and sort fixed constraints (c.value != "") by ascending start.
	fixed_cs: [rank.MAX_SPANS]Constraint
	n_fixed := 0
	for c in constraints {
		if c.value == "" do continue
		if c.start >= c.end || n_fixed >= int(rank.MAX_SPANS) {
			return false
		}
		pos := n_fixed
		for pos > 0 && fixed_cs[pos - 1].start > c.start {
			fixed_cs[pos] = fixed_cs[pos - 1]
			pos -= 1
		}
		fixed_cs[pos] = c
		n_fixed += 1
	}
	for k in 1 ..< n_fixed {
		if fixed_cs[k - 1].end > fixed_cs[k].start {
			return false
		}
	}

	// When cand_segs is provided, verify contiguous surface coverage and locate every fixed constraint's
	// exact byte offset inside cand_surface so forged segments cannot spoof admissibility.
	seg_byte_starts: [segs.MAX_SEGMENTS]int
	seg_byte_ends: [segs.MAX_SEGMENTS]int
	has_segs := len(cand_segs) > 0
	if has_segs {
		if len(cand_segs) > int(segs.MAX_SEGMENTS) {
			return false
		}
		off := 0
		for sg, si in cand_segs {
			if off + len(sg.surface) > len(cand_surface) {
				return false
			}
			if cand_surface[off:off + len(sg.surface)] != sg.surface {
				return false
			}
			seg_byte_starts[si] = off
			off += len(sg.surface)
			seg_byte_ends[si] = off
		}
		if off != len(cand_surface) {
			return false
		}
	}

	fc_cand_off: [rank.MAX_SPANS]int
	if has_segs {
		for fi in 0 ..< n_fixed {
			fc := fixed_cs[fi]
			matched := false
			for sg, si in cand_segs {
				if sg.start == fc.start && sg.end == fc.end && sg.surface == fc.value {
					fc_cand_off[fi] = seg_byte_starts[si]
					matched = true
					break
				}
			}
			if !matched {
				return false
			}
		}
	}

	base_buf: [2048]u8
	base_len := 0
	base_spans: [rank.MAX_SPANS]rank.Span
	cand_spans: [rank.MAX_SPANS]rank.Span
	n_spans := 0

	surf_pos := 0
	fi := 0
	r_idx: u16 = 0
	i := 0
	for i < len(reading) {
		if fi < n_fixed && r_idx == fixed_cs[fi].start {
			fc := fixed_cs[fi]
			for r_idx < fc.end {
				if i >= len(reading) {
					return false
				}
				_, w := utf8.decode_rune_in_string(reading[i:])
				if w <= 0 {
					return false
				}
				i += w
				r_idx += 1
			}
			vlen := len(fc.value)
			if base_len + vlen > len(base_buf) || n_spans >= int(rank.MAX_SPANS) {
				return false
			}
			b_start := base_len
			copy(base_buf[base_len:base_len + vlen], transmute([]u8)fc.value)
			base_len += vlen

			c_start := 0
			if has_segs {
				c_start = fc_cand_off[fi]
				if c_start < surf_pos || c_start + vlen > len(cand_surface) {
					return false
				}
			} else {
				idx := strings.index(cand_surface[surf_pos:], fc.value)
				if idx < 0 {
					return false
				}
				c_start = surf_pos + idx
			}
			base_spans[n_spans] = rank.Span{start = u32(b_start), len = u32(vlen)}
			cand_spans[n_spans] = rank.Span{start = u32(c_start), len = u32(vlen)}
			n_spans += 1
			surf_pos = c_start + vlen
			fi += 1
			continue
		}

		r, w := utf8.decode_rune_in_string(reading[i:])
		if w <= 0 {
			return false
		}
		if !is_protected_rune(r) {
			if base_len + w > len(base_buf) {
				return false
			}
			copy(base_buf[base_len:base_len + w], transmute([]u8)reading[i:i + w])
			base_len += w
			i += w
			r_idx += 1
			continue
		}

		// Maximal contiguous unfixed protected run, split at any fixed constraint boundary.
		run_b_start := i
		run_r_start := r_idx
		i += w
		r_idx += 1
		for i < len(reading) {
			if fi < n_fixed && r_idx >= fixed_cs[fi].start {
				break
			}
			r2, w2 := utf8.decode_rune_in_string(reading[i:])
			if w2 <= 0 || !is_protected_rune(r2) {
				break
			}
			i += w2
			r_idx += 1
		}
		run := reading[run_b_start:i]
		rlen := len(run)
		if base_len + rlen > len(base_buf) || n_spans >= int(rank.MAX_SPANS) {
			return false
		}
		b_start := base_len
		copy(base_buf[base_len:base_len + rlen], transmute([]u8)run)
		base_len += rlen

		search_lo := surf_pos
		search_hi := len(cand_surface)
		if has_segs {
			seg_lo := -1
			seg_hi := -1
			for sg, si in cand_segs {
				if sg.end > run_r_start && sg.start < r_idx {
					if seg_lo < 0 {
						seg_lo = seg_byte_starts[si]
					}
					seg_hi = seg_byte_ends[si]
				}
			}
			if seg_lo < 0 || seg_hi < seg_lo {
				return false
			}
			search_lo = max(surf_pos, seg_lo)
			search_hi = min(len(cand_surface), seg_hi)
		} else if fi < n_fixed {
			// Still keep in order before later matches via surf_pos.
		}
		if search_lo > search_hi {
			return false
		}
		idx := strings.index(cand_surface[search_lo:search_hi], run)
		if idx < 0 {
			return false
		}
		c_start := search_lo + idx
		if run_r_start == 0 && c_start != 0 {
			return false
		}
		if i == len(reading) && !strings.has_suffix(cand_surface, run) {
			return false
		}
		base_spans[n_spans] = rank.Span{start = u32(b_start), len = u32(rlen)}
		cand_spans[n_spans] = rank.Span{start = u32(c_start), len = u32(rlen)}
		n_spans += 1
		surf_pos = c_start + rlen
	}

	if fi != n_fixed {
		return false
	}

	return rank.admissible(base_buf[:base_len], transmute([]u8)cand_surface, base_spans[:n_spans], cand_spans[:n_spans])
}

@(private = "package")
candidate_replaces_proper_noun :: proc(best: Candidate_Output, cand: Candidate_Output) -> bool {
	if !best.has_proper_noun {
		return false
	}
	if len(best.segs) == 0 {
		return cand.surface != best.surface
	}
	for sg0 in best.segs {
		if !sg0.has_proper_noun {
			continue
		}
		kept := false
		for sg1 in cand.segs {
			if sg1.start == sg0.start && sg1.end == sg0.end && sg1.surface == sg0.surface {
				kept = true
				break
			}
		}
		if !kept {
			return true
		}
	}
	return false
}

// Score and rerank round-1 candidates using the verified `core/rank` mixer and selector,
// optionally recording each candidate's effective score and admissibility (design 6).
@(private = "package")
score_candidates_round1 :: proc(
	cands: []Candidate_Output,
	lp500s: []i32,
	reading: string,
	constraints: []Constraint,
	lm_weight: i32,
	dict_weight: i32,
	name_margin: i64,
	out_scores: []i64,
	out_admissible: []bool,
) -> (int, rank.Choice) {
	n := min(len(cands), len(lp500s))
	n = min(n, int(rank.MAX_CANDIDATES))
	if len(out_scores) > 0 {
		n = min(n, len(out_scores))
	}
	if len(out_admissible) > 0 {
		n = min(n, len(out_admissible))
	}
	if n == 0 {
		return 0, rank.Choice{}
	}
	clamped_lm := clamp(lm_weight, -rank.MAX_WEIGHT, rank.MAX_WEIGHT)
	clamped_dict := clamp(dict_weight, -rank.MAX_WEIGHT, rank.MAX_WEIGHT)
	clamped_margin := clamp(name_margin, -rank.MAX_MARGIN, rank.MAX_MARGIN)
	items: [rank.MAX_CANDIDATES]rank.Candidate
	for i in 0 ..< n {
		admis := candidate_is_admissible(reading, cands[i].surface, constraints, cands[i].segs)
		replaces_name := i > 0 && candidate_replaces_proper_noun(cands[0], cands[i])
		items[i] = rank.Candidate{
			lp500         = lp500s[i],
			dict_cost     = cands[i].cost,
			admissible    = admis,
			replaces_name = replaces_name,
		}
		if len(out_scores) > 0 {
			s := rank.mix(lp500s[i], cands[i].cost, clamped_lm, clamped_dict)
			if replaces_name {
				s -= clamped_margin
			}
			out_scores[i] = s
		}
		if len(out_admissible) > 0 {
			out_admissible[i] = admis
		}
	}
	return n, rank.choose(items[:n], clamped_lm, clamped_dict, clamped_margin)
}

// Rerank candidates using the verified `core/rank` mixer and selector (design 6).
rerank_candidates :: proc(
	cands: []Candidate_Output,
	lp500s: []i32,
	reading: string,
	constraints: []Constraint = nil,
	lm_weight := rank.DEFAULT_LM_WEIGHT,
	dict_weight := rank.DEFAULT_DICT_WEIGHT,
	name_margin := rank.DEFAULT_NAME_MARGIN,
) -> rank.Choice {
	_, ch := score_candidates_round1(
		cands,
		lp500s,
		reading,
		constraints,
		lm_weight,
		dict_weight,
		name_margin,
		nil,
		nil,
	)
	return ch
}

// Score and rerank an extra candidate batch against `base` (dictionary best from round 1),
// optionally recording each candidate's effective score and admissibility.
@(private = "package")
score_extra_candidates :: proc(
	cands: []Candidate_Output,
	lp500s: []i32,
	reading: string,
	base: ^Candidate_Output,
	constraints: []Constraint,
	lm_weight: i32,
	dict_weight: i32,
	name_margin: i64,
	out_scores: []i64,
	out_admissible: []bool,
) -> (int, rank.Choice) {
	n := min(len(cands), len(lp500s))
	n = min(n, int(rank.MAX_CANDIDATES))
	if len(out_scores) > 0 {
		n = min(n, len(out_scores))
	}
	if len(out_admissible) > 0 {
		n = min(n, len(out_admissible))
	}
	if n == 0 {
		return 0, rank.Choice{}
	}
	clamped_lm := clamp(lm_weight, -rank.MAX_WEIGHT, rank.MAX_WEIGHT)
	clamped_dict := clamp(dict_weight, -rank.MAX_WEIGHT, rank.MAX_WEIGHT)
	clamped_margin := clamp(name_margin, -rank.MAX_MARGIN, rank.MAX_MARGIN)
	items: [rank.MAX_CANDIDATES]rank.Candidate
	for i in 0 ..< n {
		admis := candidate_is_admissible(reading, cands[i].surface, constraints, cands[i].segs)
		replaces_name := base != nil && candidate_replaces_proper_noun(base^, cands[i])
		items[i] = rank.Candidate{
			lp500         = lp500s[i],
			dict_cost     = cands[i].cost,
			admissible    = admis,
			replaces_name = replaces_name,
		}
		if len(out_scores) > 0 {
			s := rank.mix(lp500s[i], cands[i].cost, clamped_lm, clamped_dict)
			if replaces_name {
				s -= clamped_margin
			}
			out_scores[i] = s
		}
		if len(out_admissible) > 0 {
			out_admissible[i] = admis
		}
	}
	return n, rank.choose(items[:n], clamped_lm, clamped_dict, clamped_margin)
}

// Rerank a round-2 candidate batch against `base` (dictionary best from round 1) for proper-noun margin checking (design 5.3, 6).
rerank_extra_candidates :: proc(
	cands: []Candidate_Output,
	lp500s: []i32,
	reading: string,
	base: ^Candidate_Output,
	constraints: []Constraint = nil,
	lm_weight := rank.DEFAULT_LM_WEIGHT,
	dict_weight := rank.DEFAULT_DICT_WEIGHT,
	name_margin := rank.DEFAULT_NAME_MARGIN,
) -> rank.Choice {
	_, ch := score_extra_candidates(
		cands,
		lp500s,
		reading,
		base,
		constraints,
		lm_weight,
		dict_weight,
		name_margin,
		nil,
		nil,
	)
	return ch
}

// Helper to verify that segment readings concatenate back to `reading` identically.
segments_match_reading :: proc(reading: string, seg_list: []Segment_Output) -> bool {
	pos := 0
	for sg in seg_list {
		if pos + len(sg.reading) > len(reading) {
			return false
		}
		if reading[pos:pos + len(sg.reading)] != sg.reading {
			return false
		}
		pos += len(sg.reading)
	}
	return pos == len(reading)
}

// Resize helper delegating to the verified `core/segs.resize`.
resize_segment :: proc(seg_list: []Segment_Output, seg_idx: u32, delta: i16, reading_len: u16) -> segs.Resize_Result {
	if len(seg_list) > int(segs.MAX_SEGMENTS) {
		return segs.Resize_Result{}
	}
	buf: [segs.MAX_SEGMENTS]segs.Segment
	for i in 0 ..< len(seg_list) {
		buf[i] = segs.Segment{start = seg_list[i].start, end = seg_list[i].end}
	}
	return segs.resize(buf[:len(seg_list)], u32(len(seg_list)), seg_idx, delta, reading_len)
}

package correct

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "konbu:core/dict"
import "konbu:core/text"
import "konbu:dictfile"
import "konbu:model"

MAX_SELECTION_RUNES          :: 2000
MAX_SURFACE_RUNES            :: 32
MAX_RECOVERY_TOKENS_PER_SPAN :: 64
MAX_ALTS_PER_SEG             :: 4
RECOVERY_FALLBACK_COST       :: u16(32767)
RECOVERY_INF_COST            :: i32(0x3FFFFFFF)

Recovered_Segment :: struct {
	// Offsets within the sentence part.
	byte_start:      u32,
	byte_end:        u32,
	// Offsets within the whole selection.
	sel_byte_start:  u32,
	sel_byte_end:    u32,
	utf16_start:     u32,
	utf16_len:       u32,
	// `surface` borrows from `selected`; `reading` is owned by the analysis.
	surface:         string,
	reading:         string,
	enc_key:         []u8, // reserved (nil); key bytes are read via dictfile.read_key_bytes
	key_idx:         u32,
	has_key:         bool,
	lid:             u16,
	rid:             u16,
	wcost:           u16,
	local_dict_cost: i32,
	protected:       bool,
	is_proper_noun:  bool,
}

Alternative :: struct {
	seg_idx:         u32,
	surface:         string, // owned by Sentence_Analysis
	lid:             u16,
	rid:             u16,
	wcost:           u16,
	local_dict_cost: i32,
	dict_cost_delta: i32,
	scored:          bool,
	orig_lp500:      i32,
	alt_lp500:       i32,
	gain:            i64,
	lp500_delta:     i32,
}

Sentence_Analysis :: struct {
	allocator:       runtime.Allocator,
	part_idx:        u16,
	sentence:        string, // borrowed slice into selected
	left_ctx:        string, // owned trimmed context
	right_ctx:       string, // owned trimmed context
	reading:         string, // owned full recovered sentence reading
	reading_runes:   int,
	sentence_runes:  int,
	protected_runes: u32,
	has_convertible: bool,
	segs:            [dynamic]Recovered_Segment,
	alts:            [dynamic]Alternative,
}

@(private)
Pos_Meta :: struct {
	unknown_pos:        u16,
	number_pos:         u16,
	proper_noun_mask:   u64,
	suggest_only_mask:  u64,
	isolated_word_mask: u64,
}

@(private)
extract_pos_meta :: proc(v: dictfile.View) -> Pos_Meta {
	meta := Pos_Meta{}
	has_unknown := false
	has_number := false
	for i in 0 ..< len(v.pos_rules.entries) {
		name, ok := dictfile.pos_rule_name(v.pos_rules, i)
		if !ok {
			continue
		}
		first_id := u16(v.pos_rules.entries[i].first_id)
		bit := u64(1) << u64(i)
		switch name {
		case "Unknown":
			if u32(first_id) < v.pos_count {
				meta.unknown_pos = first_id
				has_unknown = true
			}
		case "Number":
			if u32(first_id) < v.pos_count {
				meta.number_pos = first_id
				has_number = true
			}
		case "FirstName", "LastName", "UniqueNoun":
			meta.proper_noun_mask |= bit
		case "SuggestOnlyWord":
			meta.suggest_only_mask |= bit
		case "IsolatedWord":
			meta.isolated_word_mask |= bit
		}
	}
	if !has_unknown && v.pos_count > 1 {
		meta.unknown_pos = 1
	}
	if !has_number {
		meta.number_pos = meta.unknown_pos
	}
	return meta
}

@(private)
dict_view_usable :: proc(v: dictfile.View) -> bool {
	return dictfile.view_is_valid(v)
}

@(private)
is_ascii_protected :: proc(r: rune) -> bool {
	return r < 0x80
}

@(private)
is_non_convertible_rune :: proc(r: rune) -> bool {
	if r < 0x80 || r > 0xFFFF {
		return true
	}
	// Whitespace and CJK/fullwidth punctuation & brackets.
	if r == 0x3000 || (r >= 0x3001 && r <= 0x303F) {
		return true
	}
	if r == 0x2015 || r == 0x2026 || r == 0x2500 || r == 0x30FB || r == 0x301C {
		return true
	}
	if (r >= 0xFF01 && r <= 0xFF20) || (r >= 0xFF3B && r <= 0xFF40) || (r >= 0xFF5B && r <= 0xFF65) {
		return true
	}
	return false
}

@(private)
is_hiragana_rune :: proc(r: rune) -> bool {
	return (r >= 0x3041 && r <= 0x3096) || r == 0x30FC
}

@(private)
surface_is_pure_hiragana :: proc(s: string) -> bool {
	if len(s) == 0 {
		return false
	}
	for r in s {
		if !is_hiragana_rune(r) {
			return false
		}
	}
	return true
}

@(private)
surface_has_non_convertible :: proc(s: string) -> bool {
	if len(s) == 0 {
		return true
	}
	for r in s {
		if is_non_convertible_rune(r) {
			return true
		}
	}
	return false
}

@(private = "file")
Recovery_Node :: struct {
	start:     u32, // rune index
	end:       u32, // rune index
	lid:       u16,
	rid:       u16,
	wcost:     u16,
	key_idx:   u32,
	has_key:   bool,
	protected: bool,
	is_name:   bool,
}

sentence_analysis_destroy :: proc(a: ^Sentence_Analysis) {
	if a == nil {
		return
	}
	alloc := a.allocator
	if a.left_ctx != "" do delete(a.left_ctx, alloc)
	if a.right_ctx != "" do delete(a.right_ctx, alloc)
	if a.reading != "" do delete(a.reading, alloc)
	for &sg in a.segs {
		if sg.reading != "" do delete(sg.reading, alloc)
	}
	for &alt in a.alts {
		if alt.surface != "" do delete(alt.surface, alloc)
	}
	delete(a.segs)
	delete(a.alts)
	a^ = Sentence_Analysis{}
}

// Perform reading recovery (design 10.1) and alternative collection (design 10.2) for one sentence.
analyse_sentence :: proc(
	v: dictfile.View,
	selected: string,
	part: Part_Span,
	part_idx: u16,
	left_ctx: string,
	right_ctx: string,
	thresholds: Thresholds,
	allocator := context.allocator,
	work: ^Work_Counters = nil,
	context_range: model.Context_Range = {},
) -> (Sentence_Analysis, Error) {
	if !dict_view_usable(v) {
		return Sentence_Analysis{}, .Bad_Dict
	}
	sel_raw := transmute([]u8)selected
	if len(sel_raw) > int(text.MAX_TEXT_BYTES) || part.byte_end > u32(len(sel_raw)) || part.byte_start > part.byte_end {
		return Sentence_Analysis{}, .Invalid_Range
	}

	sentence := selected[part.byte_start:part.byte_end]
	a := Sentence_Analysis{
		allocator = allocator,
		part_idx  = part_idx,
		sentence  = sentence,
	}
	published := false
	defer if !published {
		sentence_analysis_destroy(&a)
	}

	// Trim sentence-local left and right context according to `context_range`.
	lctx, lerr := build_trimmed_left_context(left_ctx, selected[:part.byte_start], allocator, work, context_range)
	if lerr != .None do return Sentence_Analysis{}, .Out_Of_Memory
	a.left_ctx = lctx

	rctx, rerr := build_trimmed_right_context(selected[part.byte_end:], right_ctx, allocator, context_range)
	if rerr != .None do return Sentence_Analysis{}, .Out_Of_Memory
	a.right_ctx = rctx

	// Index runes of the sentence.
	rune_offs := make([dynamic]u32, 0, len(sentence) / 2 + 2, allocator)
	defer delete(rune_offs)
	runes := make([dynamic]rune, 0, len(sentence) / 2 + 1, allocator)
	defer delete(runes)

	if _, oerr := append(&rune_offs, 0); oerr != nil {
		return Sentence_Analysis{}, .Out_Of_Memory
	}
	for i := 0; i < len(sentence); {
		r, w := utf8.decode_rune_in_string(sentence[i:])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return Sentence_Analysis{}, .Invalid_Utf8
		}
		if _, rerr2 := append(&runes, r); rerr2 != nil {
			return Sentence_Analysis{}, .Out_Of_Memory
		}
		i += w
		if _, oerr2 := append(&rune_offs, u32(i)); oerr2 != nil {
			return Sentence_Analysis{}, .Out_Of_Memory
		}
	}
	n_runes := len(runes)
	a.sentence_runes = n_runes
	if n_runes == 0 {
		published = true
		return a, .None
	}

	meta := extract_pos_meta(v)

	// Build surface Viterbi lattice grouped by ending rune position `1..n_runes`.
	nodes := make([dynamic]Recovery_Node, 0, n_runes * 8, allocator)
	defer delete(nodes)
	end_offsets, eo_err := make([]u32, n_runes + 2, allocator)
	if eo_err != .None do return Sentence_Analysis{}, .Out_Of_Memory
	defer delete(end_offsets, allocator)

	// Scratch per-span token deduplication table by (lid, rid).
	Span_Cand :: struct {
		lid:     u16,
		rid:     u16,
		wcost:   u16,
		key_idx: u32,
		is_name: bool,
	}
	span_cands := make([dynamic]Span_Cand, 0, MAX_RECOVERY_TOKENS_PER_SPAN, allocator)
	defer delete(span_cands)

	for end in 1 ..= n_runes {
		end_offsets[end] = u32(len(nodes))
		min_s := 0
		if end > MAX_SURFACE_RUNES {
			min_s = end - MAX_SURFACE_RUNES
		}
		for s := min_s; s < end; s += 1 {
			surf := sentence[rune_offs[s]:rune_offs[end]]
			surf_bytes := transmute([]u8)surf
			if u32(len(surf_bytes)) > dict.MAX_POOL_BYTES {
				continue
			}
			val_idx, vfound := dictfile.find_value(v, surf_bytes)
			if !vfound {
				continue
			}

			clear(&span_cands)
			it := dictfile.value_tok_iter(v, val_idx)
			for {
				tok_idx, has_tok := dictfile.value_tok_next(&it)
				if !has_tok do break
				tok, tok_ok := dictfile.token_at(v, tok_idx)
				if !tok_ok {
					continue
				}
				if u32(tok.lid) >= v.pos_count || u32(tok.rid) >= v.pos_count {
					continue
				}
				if int(tok.lid) < len(v.pos_classes) {
					cls := v.pos_classes[tok.lid]
					if (cls & (meta.suggest_only_mask | meta.isolated_word_mask)) != 0 {
						continue
					}
				}
				k_idx, kok := dictfile.key_of_token(v, tok_idx)
				if !kok {
					continue
				}
				is_name := int(tok.lid) < len(v.pos_classes) && (v.pos_classes[tok.lid] & meta.proper_noun_mask) != 0
				wcost := min(tok.cost, dict.MAX_COST)

				// Deduplicate by (lid, rid), keeping lowest word cost.
				dup := -1
				for ci in 0 ..< len(span_cands) {
					if span_cands[ci].lid == tok.lid && span_cands[ci].rid == tok.rid {
						dup = ci
						break
					}
				}
				if dup >= 0 {
					if wcost < span_cands[dup].wcost {
						span_cands[dup].wcost = wcost
						span_cands[dup].key_idx = k_idx
						span_cands[dup].is_name = is_name
					}
				} else {
					if _, serr := append(&span_cands, Span_Cand{
						lid     = tok.lid,
						rid     = tok.rid,
						wcost   = wcost,
						key_idx = k_idx,
						is_name = is_name,
					}); serr != nil {
						return Sentence_Analysis{}, .Out_Of_Memory
					}
				}
			}

			if len(span_cands) > MAX_RECOVERY_TOKENS_PER_SPAN {
				slice.sort_by(span_cands[:], proc(x, y: Span_Cand) -> bool {
					return x.wcost < y.wcost
				})
				resize(&span_cands, MAX_RECOVERY_TOKENS_PER_SPAN)
			}

			non_conv := surface_has_non_convertible(surf)
			for sc in span_cands {
				if _, nerr := append(&nodes, Recovery_Node{
					start     = u32(s),
					end       = u32(end),
					lid       = sc.lid,
					rid       = sc.rid,
					wcost     = sc.wcost,
					key_idx   = sc.key_idx,
					has_key   = true,
					protected = non_conv,
					is_name   = sc.is_name,
				}); nerr != nil {
					return Sentence_Analysis{}, .Out_Of_Memory
				}
			}
		}

		// Always add a 1-rune protected fallback node so any unknown char / emoji has a path.
		r := runes[end - 1]
		fb_pos := meta.number_pos if (r >= '0' && r <= '9') else meta.unknown_pos
		fb_cost := u16(3000) if (r >= '0' && r <= '9') else (u16(4000) if is_ascii_protected(r) else RECOVERY_FALLBACK_COST)
		if _, nerr := append(&nodes, Recovery_Node{
			start     = u32(end - 1),
			end       = u32(end),
			lid       = fb_pos,
			rid       = fb_pos,
			wcost     = fb_cost,
			has_key   = false,
			protected = true,
		}); nerr != nil {
			return Sentence_Analysis{}, .Out_Of_Memory
		}
		end_offsets[end + 1] = u32(len(nodes))
	}

	// Forward Viterbi DP over the surface lattice.
	n_nodes := len(nodes)
	fwd_cost, fc_err := make([]i32, n_nodes, allocator)
	if fc_err != .None do return Sentence_Analysis{}, .Out_Of_Memory
	defer delete(fwd_cost, allocator)
	fwd_prev, fp_err := make([]i32, n_nodes, allocator)
	if fp_err != .None do return Sentence_Analysis{}, .Out_Of_Memory
	defer delete(fwd_prev, allocator)

	for pos in 1 ..= n_runes {
		r_beg := end_offsets[pos]
		r_end := end_offsets[pos + 1]
		for r := r_beg; r < r_end; r += 1 {
			rn := nodes[r]
			best_c := RECOVERY_INF_COST
			best_p := i32(-1)
			if rn.start == 0 {
				conn_c := i32(dictfile.edge_cost(v, 0, rn.lid))
				pref_c := i32(dictfile.prefix_penalty(v, rn.lid))
				best_c = conn_c + pref_c + i32(rn.wcost)
			} else {
				l_beg := end_offsets[rn.start]
				l_end := end_offsets[rn.start + 1]
				for l := l_beg; l < l_end; l += 1 {
					lc := fwd_cost[l]
					if lc >= RECOVERY_INF_COST {
						continue
					}
					ln := nodes[l]
					conn_c := i32(dictfile.edge_cost(v, ln.rid, rn.lid))
					cand_c := lc + conn_c + i32(rn.wcost)
					if cand_c < best_c {
						best_c = cand_c
						best_p = i32(l)
					}
				}
			}
			fwd_cost[r] = best_c
			fwd_prev[r] = best_p
		}
	}

	// Find best final node with EOS connection + suffix penalty.
	best_final := i32(-1)
	best_total := RECOVERY_INF_COST
	for u := end_offsets[n_runes]; u < end_offsets[n_runes + 1]; u += 1 {
		uc := fwd_cost[u]
		if uc >= RECOVERY_INF_COST {
			continue
		}
		un := nodes[u]
		conn_c := i32(dictfile.edge_cost(v, un.rid, 0))
		suff_c := i32(dictfile.suffix_penalty(v, un.rid))
		tot := uc + conn_c + suff_c
		if tot < best_total {
			best_total = tot
			best_final = i32(u)
		}
	}
	if best_final < 0 {
		return Sentence_Analysis{}, .Internal
	}

	// Backtrack winning path.
	path := make([dynamic]u32, 0, n_runes, allocator)
	defer delete(path)
	cur := best_final
	for cur >= 0 {
		if _, perr := append(&path, u32(cur)); perr != nil {
			return Sentence_Analysis{}, .Out_Of_Memory
		}
		cur = fwd_prev[cur]
	}
	slice.reverse(path[:])

	// Materialize segments (merging contiguous no-entry fallback runs as protected runs per design 10.1).
	segs_arr := make([dynamic]Recovered_Segment, 0, len(path), allocator)
	a.segs = segs_arr
	reading_buf := make([dynamic]u8, 0, len(sentence) * 2, allocator)
	defer delete(reading_buf)

	// Cumulative UTF-16 offset starting from `part.utf16_start` so each segment visits
	// only its own bytes via core/text.utf16_of_byte (LT16).
	seg_u16_cursor := part.utf16_start

	for pi := 0; pi < len(path); {
		nd := nodes[path[pi]]
		if !nd.has_key {
			// Merge consecutive no-entry fallback nodes into one protected run.
			run_start := nd.start
			run_end := nd.end
			first_lid := nd.lid
			last_rid := nd.rid
			wcost := nd.wcost
			pi += 1
			for pi < len(path) && !nodes[path[pi]].has_key {
				run_end = nodes[path[pi]].end
				last_rid = nodes[path[pi]].rid
				pi += 1
			}
			b0 := rune_offs[run_start]
			b1 := rune_offs[run_end]
			sel_b0 := part.byte_start + b0
			sel_b1 := part.byte_start + b1
			surf := sentence[b0:b1]
			if work != nil {
				work.utf16_bytes_visited += u64(len(surf))
			}
			u16_s := seg_u16_cursor
			u16_len := text.utf16_of_byte(transmute([]u8)surf, u32(len(surf)))
			seg_u16_cursor += u16_len
			rd_copy, clerr := strings.clone(surf, allocator)
			if clerr != .None do return Sentence_Analysis{}, .Out_Of_Memory
			if _, aerr := append(&a.segs, Recovered_Segment{
				byte_start     = b0,
				byte_end       = b1,
				sel_byte_start = sel_b0,
				sel_byte_end   = sel_b1,
				utf16_start    = u16_s,
				utf16_len      = u16_len,
				surface        = surf,
				reading        = rd_copy,
				has_key        = false,
				lid            = first_lid,
				rid            = last_rid,
				wcost          = wcost,
				protected      = true,
			}); aerr != nil {
				delete(rd_copy, allocator)
				return Sentence_Analysis{}, .Out_Of_Memory
			}
			a.protected_runes += (run_end - run_start)
			if _, rerr3 := append(&reading_buf, ..transmute([]u8)surf); rerr3 != nil {
				return Sentence_Analysis{}, .Out_Of_Memory
			}
			continue
		}

		b0 := rune_offs[nd.start]
		b1 := rune_offs[nd.end]
		sel_b0 := part.byte_start + b0
		sel_b1 := part.byte_start + b1
		surf := sentence[b0:b1]
		if work != nil {
			work.utf16_bytes_visited += u64(len(surf))
		}
		u16_s := seg_u16_cursor
		u16_len := text.utf16_of_byte(transmute([]u8)surf, u32(len(surf)))
		seg_u16_cursor += u16_len
		key_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
		enc_key, ek_ok := dictfile.read_key_bytes(v, nd.key_idx, key_buf[:])
		if !ek_ok {
			return Sentence_Analysis{}, .Bad_Dict
		}
		dec_reading, dec_ok := dictfile.decode_key(enc_key, allocator)
		if !dec_ok {
			return Sentence_Analysis{}, .Out_Of_Memory
		}
		prot := nd.protected
		if !prot && !thresholds.check_pure_hiragana && surface_is_pure_hiragana(surf) {
			prot = true
		}
		if prot {
			a.protected_runes += (nd.end - nd.start)
		} else {
			a.has_convertible = true
		}
		if _, aerr := append(&a.segs, Recovered_Segment{
			byte_start     = b0,
			byte_end       = b1,
			sel_byte_start = sel_b0,
			sel_byte_end   = sel_b1,
			utf16_start    = u16_s,
			utf16_len      = u16_len,
			surface        = surf,
			reading        = dec_reading,
			enc_key        = nil,
			key_idx        = nd.key_idx,
			has_key        = true,
			lid            = nd.lid,
			rid            = nd.rid,
			wcost          = nd.wcost,
			protected      = prot,
			is_proper_noun = nd.is_name,
		}); aerr != nil {
			delete(dec_reading, allocator)
			return Sentence_Analysis{}, .Out_Of_Memory
		}
		if _, rerr4 := append(&reading_buf, ..transmute([]u8)dec_reading); rerr4 != nil {
			return Sentence_Analysis{}, .Out_Of_Memory
		}
		pi += 1
	}

	// Copy owned full recovered sentence reading.
	rd_slice, rd_err := make([]u8, len(reading_buf), allocator)
	if rd_err != .None do return Sentence_Analysis{}, .Out_Of_Memory
	copy(rd_slice, reading_buf[:])
	a.reading = string(rd_slice)
	a.reading_runes = utf8.rune_count_in_string(a.reading)

	// Compute fixed-neighbor local dictionary cost for each segment and gather same-reading alternatives (design 10.2).
	a.alts = make([dynamic]Alternative, 0, len(a.segs) * 2, allocator)
	seg_alts := make([dynamic]Alternative, 0, 16, allocator)
	defer {
		for &sa in seg_alts {
			if sa.surface != "" do delete(sa.surface, allocator)
		}
		delete(seg_alts)
	}

	val_buf: [dictfile.MAX_COMPACT_STR_BYTES]u8
	tok_total := dictfile.token_count(v)
	n_segs := len(a.segs)
	for si in 0 ..< n_segs {
		sg := &a.segs[si]
		left_rid := u16(0) if si == 0 else a.segs[si - 1].rid
		right_lid := u16(0) if si + 1 == n_segs else a.segs[si + 1].lid
		pref_pen := i32(dictfile.prefix_penalty(v, sg.lid)) if si == 0 else i32(0)
		suff_pen := i32(dictfile.suffix_penalty(v, sg.rid)) if si + 1 == n_segs else i32(0)
		sg.local_dict_cost = i32(dictfile.edge_cost(v, left_rid, sg.lid)) +
			i32(sg.wcost) +
			i32(dictfile.edge_cost(v, sg.rid, right_lid)) +
			pref_pen + suff_pen

		if sg.protected || !sg.has_key {
			continue
		}

		sp := dictfile.token_span_of(v, sg.key_idx)
		if sp.count == 0 || sp.start > tok_total || sp.count > tok_total - sp.start {
			continue
		}

		for &sa in seg_alts {
			if sa.surface != "" do delete(sa.surface, allocator)
		}
		clear(&seg_alts)
		for ti := sp.start; ti < sp.start + sp.count; ti += 1 {
			tok, tok_ok := dictfile.token_at(v, ti)
			if !tok_ok || u32(tok.lid) >= v.pos_count || u32(tok.rid) >= v.pos_count {
				continue
			}
			if int(tok.lid) < len(v.pos_classes) {
				cls := v.pos_classes[tok.lid]
				if (cls & (meta.suggest_only_mask | meta.isolated_word_mask)) != 0 {
					continue
				}
			}
			val_str, val_ok := dictfile.read_value(v, tok.value_idx, val_buf[:])
			if !val_ok || len(val_str) == 0 || val_str == sg.surface {
				continue
			}
			if surface_has_non_convertible(val_str) {
				continue
			}
			alt_wcost := min(tok.cost, dict.MAX_COST)
			alt_pref := i32(dictfile.prefix_penalty(v, tok.lid)) if si == 0 else i32(0)
			alt_suff := i32(dictfile.suffix_penalty(v, tok.rid)) if si + 1 == n_segs else i32(0)
			alt_local := i32(dictfile.edge_cost(v, left_rid, tok.lid)) +
				i32(alt_wcost) +
				i32(dictfile.edge_cost(v, tok.rid, right_lid)) +
				alt_pref + alt_suff
			delta := alt_local - sg.local_dict_cost
			if delta > thresholds.alt_cost_limit {
				continue
			}

			// Deduplicate by surface, keeping lowest local dictionary cost.
			dup := -1
			for ai in 0 ..< len(seg_alts) {
				if seg_alts[ai].surface == val_str {
					dup = ai
					break
				}
			}
			if dup >= 0 {
				if alt_local < seg_alts[dup].local_dict_cost {
					seg_alts[dup].lid = tok.lid
					seg_alts[dup].rid = tok.rid
					seg_alts[dup].wcost = alt_wcost
					seg_alts[dup].local_dict_cost = alt_local
					seg_alts[dup].dict_cost_delta = delta
				}
			} else {
				surf_owned, serr := strings.clone(val_str, allocator)
				if serr != .None {
					return Sentence_Analysis{}, .Out_Of_Memory
				}
				if _, aerr := append(&seg_alts, Alternative{
					seg_idx         = u32(si),
					surface         = surf_owned,
					lid             = tok.lid,
					rid             = tok.rid,
					wcost           = alt_wcost,
					local_dict_cost = alt_local,
					dict_cost_delta = delta,
				}); aerr != nil {
					delete(surf_owned, allocator)
					return Sentence_Analysis{}, .Out_Of_Memory
				}
			}
		}

		// Keep the best MAX_ALTS_PER_SEG (4) alternatives by ascending dictionary cost.
		slice.sort_by(seg_alts[:], proc(x, y: Alternative) -> bool {
			if x.local_dict_cost != y.local_dict_cost {
				return x.local_dict_cost < y.local_dict_cost
			}
			return x.surface < y.surface
		})
		keep := min(len(seg_alts), MAX_ALTS_PER_SEG)
		for k in 0 ..< keep {
			if _, aerr := append(&a.alts, seg_alts[k]); aerr != nil {
				return Sentence_Analysis{}, .Out_Of_Memory
			}
			seg_alts[k].surface = ""
		}
		for k in keep ..< len(seg_alts) {
			if seg_alts[k].surface != "" {
				delete(seg_alts[k].surface, allocator)
				seg_alts[k].surface = ""
			}
		}
	}

	published = true
	return a, .None
}

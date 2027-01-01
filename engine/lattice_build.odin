// Builds the reading lattice from dictionary tokens, constraints, and fallbacks. It maintains
// the compact connection tables for the active parts of speech.
package engine

import "core:unicode/utf8"
import "konbu:core/dict"
import "konbu:core/lattice"
import "konbu:core/segs"
import "konbu:dictfile"

INVALID_LOCAL_POS        :: u16(0xFFFF)

INITIAL_LOCAL_POS_STRIDE :: u32(128)

#assert(dictfile.MAX_PENALTY == lattice.MAX_PENALTY)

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
active_lattice_tables :: proc(e: ^Engine) -> (conns: []i16, penalties: []u16, pos_count: u32, bos_rid: u16) {
	if !e.dict.compact_conns {
		return e.dict.connections, e.dict.penalties, e.dict.pos_count, e.prev_bos_rid
	}
	s := e.local_conns_stride
	return e.local_conns[:s * s], e.local_penalties[:s * 2], s, e.local_bos_rid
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

@(private = "file")
node_surface_preserves_protected :: proc(reading_slice: string, val_str: string, all_protected: bool) -> bool {
	if all_protected {
		return val_str == reading_slice
	}
	return verify_protected_spans(reading_slice, val_str)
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

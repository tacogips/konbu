package gpt2

import "base:runtime"
import "core:math"
import "core:strings"
import "core:unicode/utf8"

import "konbu:model"
import "konbu:model/bpe"

MAX_BEAM_TOKENS     :: 112
BEAM_TOPK_MAX       :: 10
SPEC_MAX_BATCH_ROWS :: 32
SPEC_MAX_LOOKAHEAD  :: 32

// Compact per-row top-K + log-sum-exp summary produced on GPU or CPU for beam expansion.
// Layout matches Metal `BeamTopKRow` exactly (96 bytes).
Beam_TopK_Row :: struct {
	lse:       f32,
	count:     u32,
	has_error: u32,
	_pad:      u32,
	ids:       [BEAM_TOPK_MAX]u32,
	logits:    [BEAM_TOPK_MAX]f32,
}

#assert(size_of(Beam_TopK_Row) == 96)

// Level-major speculative draft batch anchored on the active beams at level 0.
Spec_Draft_Batch :: struct {
	root_base:   int,
	batch_len:   int,
	num_levels:  int,
	level_start: [SPEC_MAX_LOOKAHEAD]int,
	level_count: [SPEC_MAX_LOOKAHEAD]int,
}

Beam_Hyp :: struct {
	score:  f32,
	node:   i32, // trie_nodes index of the last generated token (-1 before step 0)
	length: int,
	tokens: [MAX_BEAM_TOKENS]u32,
}

Beam_Search_State :: struct {
	num_beams:      int,
	max_new_tokens: int,
	active:         [model.MAX_BEAMS]Beam_Hyp,
	active_count:   int,
	finished:       [model.MAX_BEAMS]Beam_Hyp,
	finished_count: int,
}

default_beam_max_new_tokens :: proc(reading: string, req_max: int) -> int {
	m := req_max
	if m <= 0 {
		r_runes := utf8.rune_count_in_string(reading)
		m = max(r_runes * 2 + 8, 16)
	}
	return clamp(m, 2, MAX_BEAM_TOKENS)
}

beam_is_forbidden_token :: proc(tok: ^bpe.Table, tid: u32) -> bool {
	return tid == tok.hdr.unk_id || tid == tok.hdr.pad_id || tid == tok.hdr.bos_id
}

beam_top_k_for_width :: proc(num_beams: int) -> int {
	K := clamp(num_beams, 1, model.MAX_BEAMS)
	return min(2 * K, BEAM_TOPK_MAX)
}

// Compute exact `lse` (over all V tokens) and top-`top_k` non-forbidden tokens (deterministic
// lower-tid tie-breaking) from a full logit row. Rejects NaN/Inf on lse or any non-forbidden token.
compute_beam_topk_row :: proc(tok: ^bpe.Table, row: []f32, top_k: int) -> (Beam_TopK_Row, bool) {
	out := Beam_TopK_Row{}
	if tok == nil || len(row) == 0 || top_k <= 0 {
		out.has_error = 1
		return out, false
	}
	tk := min(top_k, BEAM_TOPK_MAX)
	_, lse := logits_summary(row)
	if math.is_nan(lse) || math.is_inf(lse, 0) {
		out.has_error = 1
		return out, false
	}
	out.lse = lse
	top_n := 0
	for tid_i in 0 ..< len(row) {
		tid := u32(tid_i)
		if beam_is_forbidden_token(tok, tid) {
			continue
		}
		v := row[tid_i]
		if math.is_nan(v) || math.is_inf(v, 0) {
			out.has_error = 1
			return out, false
		}
		if top_n == tk && v <= out.logits[top_n - 1] {
			continue
		}
		pos := top_n
		if pos >= tk {
			pos = tk - 1
		} else {
			top_n += 1
		}
		for pos > 0 && v > out.logits[pos - 1] {
			out.ids[pos] = out.ids[pos - 1]
			out.logits[pos] = out.logits[pos - 1]
			pos -= 1
		}
		out.ids[pos] = tid
		out.logits[pos] = v
	}
	out.count = u32(top_n)
	return out, true
}

@(private = "file")
beam_tokens_equal :: proc(a: ^Beam_Hyp, b: ^Beam_Hyp) -> bool {
	if a.length != b.length {
		return false
	}
	for i in 0 ..< a.length {
		if a.tokens[i] != b.tokens[i] {
			return false
		}
	}
	return true
}

@(private = "file")
insert_beam_hyp :: proc(list: []Beam_Hyp, count: ^int, cap: int, cand: ^Beam_Hyp, dedup: bool) {
	n := count^
	if dedup {
		for i in 0 ..< n {
			if beam_tokens_equal(&list[i], cand) {
				if cand.score > list[i].score {
					list[i] = cand^
					// Re-bubble upward if score improved.
					for j := i; j > 0 && list[j].score > list[j - 1].score; j -= 1 {
						list[j], list[j - 1] = list[j - 1], list[j]
					}
				}
				return
			}
		}
	}
	if n >= cap && cand.score <= list[n - 1].score {
		return
	}
	pos := n
	if pos >= cap {
		pos = cap - 1
	} else {
		count^ = n + 1
	}
	for pos > 0 && cand.score > list[pos - 1].score {
		list[pos] = list[pos - 1]
		pos -= 1
	}
	list[pos] = cand^
}

// Pure beam step consuming precomputed top-K + LSE summaries for `row_indices`.
// Updates `state.finished` and writes surviving next hypotheses into `next_active[:next_count]`
// with each hypothesis retaining its parent's trie node ID in `node` (not yet appended to `trie_nodes`).
beam_expand_candidates_from_topk :: proc(
	state: ^Beam_Search_State,
	tok: ^bpe.Table,
	topk_rows: []Beam_TopK_Row,
	row_indices: []int,
	next_active: ^[model.MAX_BEAMS]Beam_Hyp,
) -> (next_count: int, done: bool, ok: bool) {
	if state == nil || tok == nil || len(row_indices) == 0 || next_active == nil {
		return 0, false, false
	}
	K := clamp(state.num_beams, 1, model.MAX_BEAMS)
	eos_id := tok.hdr.eos_id
	is_step0 := (state.active_count == 0)
	if is_step0 && len(row_indices) != 1 {
		return 0, false, false
	}
	if !is_step0 && len(row_indices) != state.active_count {
		return 0, false, false
	}

	next_count = 0
	for r in 0 ..< len(row_indices) {
		ri := row_indices[r]
		if ri < 0 || ri >= len(topk_rows) {
			return 0, false, false
		}
		tk := &topk_rows[ri]
		if tk.has_error != 0 || math.is_nan(tk.lse) || math.is_inf(tk.lse, 0) || int(tk.count) > BEAM_TOPK_MAX {
			return 0, false, false
		}

		parent := Beam_Hyp{node = -1}
		if !is_step0 {
			parent = state.active[r]
		}

		for ti in 0 ..< int(tk.count) {
			tid := tk.ids[ti]
			if beam_is_forbidden_token(tok, tid) {
				continue
			}
			v := tk.logits[ti]
			if math.is_nan(v) || math.is_inf(v, 0) {
				return 0, false, false
			}
			lp := min(f32(0), v - tk.lse)
			if math.is_nan(lp) || math.is_inf(lp, 0) {
				return 0, false, false
			}
			cand_score := parent.score + lp
			if tid == eos_id {
				if parent.length > 0 {
					fin := parent
					fin.score = cand_score
					insert_beam_hyp(state.finished[:], &state.finished_count, K, &fin, true)
				}
			} else if parent.length + 1 < state.max_new_tokens {
				nxt := parent
				nxt.score = cand_score
				nxt.tokens[nxt.length] = tid
				nxt.length += 1
				insert_beam_hyp(next_active[:], &next_count, K, &nxt, true)
			}
		}
	}

	// Exact admissibility early stop: all future token log-probs are <= 0, so once we have K
	// finished hypotheses and the best active hypothesis cannot beat the worst finished one, stop.
	if state.finished_count >= K && (next_count == 0 || next_active[0].score <= state.finished[state.finished_count - 1].score) {
		return 0, true, true
	}
	return next_count, next_count == 0, true
}

// Advance beam search by one step given `num_rows` logit rows of width `V`.
// On step 0 (`state.active_count == 0`), `num_rows` must be 1 (the final prompt logits).
// On step t >= 1, `num_rows` must equal `state.active_count`.
// Appends newly selected active beam nodes to `trie_nodes` and returns their `[new_base, new_base + new_count)`.
// Returns `new_count == 0, ok == true` when beam search has finished (including exact admissibility early stop).
beam_expand_step :: proc(
	state: ^Beam_Search_State,
	tok: ^bpe.Table,
	logits_rows: []f32,
	num_rows: int,
	V: int,
	trie_nodes: ^[dynamic]Trie_Node,
) -> (new_base: int, new_count: int, ok: bool) {
	if state == nil || tok == nil || num_rows <= 0 || num_rows > model.MAX_BEAMS || V <= 0 || len(logits_rows) < num_rows * V {
		return 0, 0, false
	}
	top_k := beam_top_k_for_width(state.num_beams)
	topk_rows: [model.MAX_BEAMS]Beam_TopK_Row
	row_idxs: [model.MAX_BEAMS]int
	for r in 0 ..< num_rows {
		tk, tk_ok := compute_beam_topk_row(tok, logits_rows[r * V : (r + 1) * V], top_k)
		if !tk_ok {
			return 0, 0, false
		}
		topk_rows[r] = tk
		row_idxs[r] = r
	}

	next_active: [model.MAX_BEAMS]Beam_Hyp
	nc, done, eok := beam_expand_candidates_from_topk(state, tok, topk_rows[:num_rows], row_idxs[:num_rows], &next_active)
	if !eok {
		return 0, 0, false
	}
	if done || nc == 0 {
		state.active_count = 0
		return len(trie_nodes^), 0, true
	}

	base := len(trie_nodes^)
	if rerr := reserve(trie_nodes, base + nc); rerr != nil {
		return 0, 0, false
	}
	for k in 0 ..< nc {
		hyp := &next_active[k]
		tid := hyp.tokens[hyp.length - 1]
		node_idx := base + k
		if _, aerr := append(trie_nodes, Trie_Node{
			token_id = tid,
			parent   = hyp.node,
			depth    = u16(hyp.length - 1),
		}); aerr != nil {
			return 0, 0, false
		}
		hyp.node = i32(node_idx)
		state.active[k] = hyp^
	}
	state.active_count = nc
	return base, nc, true
}

// Pure anchor search locating `tok_id` in `draft_ids` near `expected_pos` (bounded window),
// picking the closest index (preferring `>= expected_pos` on exact distance tie).
find_draft_anchor :: proc(draft_ids: []u32, tok_id: u32, expected_pos: int) -> int {
	n := len(draft_ids)
	if n == 0 {
		return -1
	}
	lo := max(0, expected_pos - 6)
	hi := min(n, expected_pos + 16)
	best := -1
	best_dist := max(int)
	for j in lo ..< hi {
		if draft_ids[j] != tok_id {
			continue
		}
		d := abs(j - expected_pos)
		if best < 0 || d < best_dist || (d == best_dist && j >= expected_pos && best < expected_pos) {
			best = j
			best_dist = d
		}
	}
	return best
}

// Pure lookahead depth selector keeping speculative batches <= SPEC_MAX_BATCH_ROWS (32).
// `max_extra` bounds drafted continuation levels beyond level 0 (0 disables speculation).
speculative_lookahead_depth :: proc(num_beams: int, active_count: int, has_draft: bool, max_extra := SPEC_MAX_LOOKAHEAD) -> int {
	if !has_draft || active_count <= 0 || max_extra <= 0 {
		return 1
	}
	if num_beams <= 1 {
		return min(SPEC_MAX_LOOKAHEAD, 1 + max_extra)
	}
	cap_l := clamp(SPEC_MAX_BATCH_ROWS / active_count, 2, 8)
	return min(cap_l, 1 + max_extra)
}

// Pure adaptive lookahead update for multi-beam speculation: backs off to 0 when beams
// actively fork at level 0, probes lightly on the next step, and ramps up on shared suffixes.
next_spec_max_extra :: proc(num_beams: int, prev_extra: int, num_levels: int, advanced: int) -> int {
	if num_beams <= 1 {
		return SPEC_MAX_LOOKAHEAD
	}
	if num_levels <= 1 {
		// Previously unanchored or backed off: probe lightly with 1 extra level (B <= 10).
		return 1 if prev_extra == 0 else min(prev_extra, 2)
	}
	if advanced >= num_levels {
		return min(7, max(prev_extra * 2, 2))
	}
	if advanced >= 2 {
		return clamp(advanced, 2, 7)
	}
	// Forked at depth 0: back off to L=1 (B=active_count) for the next step.
	return 0
}

// Append level-major speculative continuation nodes for `state.active[0 ..< state.active_count]`
// whose level-0 uncommitted roots already occupy `trie_nodes[root_base ..< root_base + active_count]`.
// For multi-beam (`A > 1`), requires every active beam to have a draft anchor before drafting
// depth >= 1 because any unanchored beam would prevent level-1 verification from succeeding.
build_speculative_draft_batch :: proc(
	state: ^Beam_Search_State,
	tok: ^bpe.Table,
	draft_ids: []u32,
	root_base: int,
	trie_nodes: ^[dynamic]Trie_Node,
	max_extra := SPEC_MAX_LOOKAHEAD,
) -> (Spec_Draft_Batch, bool) {
	batch := Spec_Draft_Batch{root_base = root_base}
	if state == nil || tok == nil || state.active_count <= 0 || state.active_count > model.MAX_BEAMS {
		return batch, false
	}
	A := state.active_count
	if root_base < 0 || root_base + A != len(trie_nodes^) {
		return batch, false
	}
	batch.level_start[0] = 0
	batch.level_count[0] = A
	batch.batch_len = A
	batch.num_levels = 1

	L := speculative_lookahead_depth(state.num_beams, A, len(draft_ids) > 0, max_extra)
	if L <= 1 {
		return batch, true
	}

	eos_id := tok.hdr.eos_id
	anchors: [model.MAX_BEAMS]int
	cur_nid: [model.MAX_BEAMS]i32
	cur_len: [model.MAX_BEAMS]int
	all_anchored := true
	for b in 0 ..< A {
		hyp := &state.active[b]
		if hyp.length <= 0 || hyp.length + 1 >= state.max_new_tokens {
			all_anchored = false
			break
		}
		anc := find_draft_anchor(draft_ids, hyp.tokens[hyp.length - 1], hyp.length - 1)
		if anc < 0 || anc + 1 >= len(draft_ids) {
			all_anchored = false
			break
		}
		next_tid := draft_ids[anc + 1]
		if next_tid == eos_id || beam_is_forbidden_token(tok, next_tid) {
			all_anchored = false
			break
		}
		anchors[b] = anc
		cur_nid[b] = i32(root_base + b)
		cur_len[b] = hyp.length
	}
	if !all_anchored {
		return batch, true
	}

	if rerr := reserve(trie_nodes, root_base + SPEC_MAX_BATCH_ROWS); rerr != nil {
		return batch, false
	}
	for d in 1 ..< L {
		// Require all A beams to draft level d cleanly (for A > 1) so no partial unusable level is built.
		if batch.batch_len + A > SPEC_MAX_BATCH_ROWS {
			break
		}
		can_level := true
		for b in 0 ..< A {
			anc := anchors[b]
			if anc < 0 || anc + d >= len(draft_ids) || cur_len[b] + 1 >= state.max_new_tokens {
				can_level = false
				break
			}
			tid := draft_ids[anc + d]
			if tid == eos_id || beam_is_forbidden_token(tok, tid) {
				can_level = false
				break
			}
		}
		if !can_level {
			break
		}
		batch.level_start[d] = batch.batch_len
		for b in 0 ..< A {
			tid := draft_ids[anchors[b] + d]
			new_nid := root_base + batch.batch_len
			if _, aerr := append(trie_nodes, Trie_Node{
				token_id = tid,
				parent   = cur_nid[b],
				depth    = u16(cur_len[b]),
			}); aerr != nil {
				return batch, false
			}
			cur_nid[b] = i32(new_nid)
			cur_len[b] += 1
			batch.batch_len += 1
		}
		batch.level_count[d] = A
		batch.num_levels = d + 1
	}
	return batch, true
}

// Verify a level-major speculative draft batch against exact `beam_expand_candidates_from_topk`.
// Advances through every drafted level where all surviving active beams match pre-evaluated
// level `d + 1` nodes, truncates unused speculative tail nodes on the first miss or finish,
// and appends the next step's uncommitted active roots to `trie_nodes`.
// Produces bit-for-bit identical hypotheses and scores to non-speculative `beam_expand_step`.
verify_speculative_beam_levels :: proc(
	state: ^Beam_Search_State,
	tok: ^bpe.Table,
	batch: ^Spec_Draft_Batch,
	topk_rows: []Beam_TopK_Row,
	trie_nodes: ^[dynamic]Trie_Node,
) -> (next_root_base: int, next_count: int, committed_level: int, steps_advanced: int, ok: bool) {
	if state == nil || tok == nil || batch == nil || batch.num_levels <= 0 || len(topk_rows) < batch.batch_len {
		return 0, 0, 0, 0, false
	}
	cur_rows: [model.MAX_BEAMS]int
	cur_n := batch.level_count[0]
	for b in 0 ..< cur_n {
		cur_rows[b] = b
	}

	for d in 0 ..< batch.num_levels {
		next_active: [model.MAX_BEAMS]Beam_Hyp
		nc, done, eok := beam_expand_candidates_from_topk(state, tok, topk_rows, cur_rows[:cur_n], &next_active)
		if !eok {
			return 0, 0, d, d, false
		}
		committed_level = d
		steps_advanced = d + 1
		committed_end := batch.root_base + batch.level_start[d] + batch.level_count[d]

		if done || nc == 0 {
			state.active_count = 0
			resize(trie_nodes, committed_end)
			return committed_end, 0, committed_level, steps_advanced, true
		}

		all_matched := (d + 1 < batch.num_levels)
		matched_rows: [model.MAX_BEAMS]int
		if all_matched {
			l_start := batch.level_start[d + 1]
			l_end := l_start + batch.level_count[d + 1]
			for k in 0 ..< nc {
				want_parent := next_active[k].node
				want_tok := next_active[k].tokens[next_active[k].length - 1]
				found := -1
				for row in l_start ..< l_end {
					tn := &trie_nodes[batch.root_base + row]
					if tn.parent == want_parent && tn.token_id == want_tok {
						found = row
						break
					}
				}
				if found < 0 {
					all_matched = false
					break
				}
				matched_rows[k] = found
			}
		}

		if all_matched {
			for k in 0 ..< nc {
				next_active[k].node = i32(batch.root_base + matched_rows[k])
				state.active[k] = next_active[k]
				cur_rows[k] = matched_rows[k]
			}
			state.active_count = nc
			cur_n = nc
			continue
		}

		// First mismatch or reached final drafted level: reclaim unused speculative tail
		// and append the exact uncommitted roots for the next decode batch.
		resize(trie_nodes, committed_end)
		new_base := len(trie_nodes^)
		if rerr := reserve(trie_nodes, new_base + nc); rerr != nil {
			return 0, 0, committed_level, steps_advanced, false
		}
		for k in 0 ..< nc {
			hyp := &next_active[k]
			tid := hyp.tokens[hyp.length - 1]
			node_idx := new_base + k
			if _, aerr := append(trie_nodes, Trie_Node{
				token_id = tid,
				parent   = hyp.node,
				depth    = u16(hyp.length - 1),
			}); aerr != nil {
				return 0, 0, committed_level, steps_advanced, false
			}
			hyp.node = i32(node_idx)
			state.active[k] = hyp^
		}
		state.active_count = nc
		return new_base, nc, committed_level, steps_advanced, true
	}

	return len(trie_nodes^), 0, batch.num_levels - 1, batch.num_levels, true
}

// Decode a completed beam token sequence into validated UTF-8 in `out_buf`.
// Rejects empty output, invalid UTF-8, control characters, and PUA codepoints.
// Maps ideographic space U+3000 back to ASCII space when `reading` does not contain U+3000.
decode_beam_surface :: proc(tok: ^bpe.Table, tokens: []u32, reading: string, out_buf: []u8) -> (string, bool) {
	if tok == nil || len(tokens) == 0 {
		return "", false
	}
	raw_buf: [1024]u8
	raw_len := 0
	for tid in tokens {
		piece := bpe.token_piece(tok, tid)
		if raw_len + len(piece) > len(raw_buf) {
			return "", false
		}
		if len(piece) > 0 {
			copy(raw_buf[raw_len : raw_len + len(piece)], piece)
			raw_len += len(piece)
		}
	}
	if raw_len == 0 {
		return "", false
	}

	keep_ideographic := strings.contains_rune(reading, model.IDEOGRAPHIC_SPACE)
	out_len := 0
	for pos := 0; pos < raw_len; {
		r, w := utf8.decode_rune(raw_buf[pos:raw_len])
		if w <= 0 || (r == utf8.RUNE_ERROR && w == 1) {
			return "", false
		}
		if r < 0x20 || (r >= 0x7F && r <= 0x9F) || model.is_context_pua(r) {
			return "", false
		}
		if r == model.IDEOGRAPHIC_SPACE && !keep_ideographic {
			if out_len + 1 > len(out_buf) {
				return "", false
			}
			out_buf[out_len] = ' '
			out_len += 1
		} else {
			if out_len + w > len(out_buf) {
				return "", false
			}
			copy(out_buf[out_len : out_len + w], raw_buf[pos : pos + w])
			out_len += w
		}
		pos += w
	}
	if out_len == 0 {
		return "", false
	}
	return string(out_buf[:out_len]), true
}

// Decode finished beam hypotheses into distinct caller-owned `Generated_Candidate`s (best first).
finalize_beam_results :: proc(
	state: ^Beam_Search_State,
	tok: ^bpe.Table,
	reading: string,
	out: []model.Generated_Candidate,
	allocator: runtime.Allocator,
) -> (int, bool) {
	if state == nil || tok == nil || len(out) == 0 {
		return 0, true
	}
	count := 0
	ok := false
	defer if !ok {
		model.free_generated_candidates(out[:count], allocator)
	}

	surf_buf: [1024]u8
	for i in 0 ..< state.finished_count {
		if count >= len(out) {
			break
		}
		hyp := &state.finished[i]
		surf, dec_ok := decode_beam_surface(tok, hyp.tokens[:hyp.length], reading, surf_buf[:])
		if !dec_ok || len(surf) == 0 {
			continue
		}
		dup := false
		for j in 0 ..< count {
			if out[j].surface == surf {
				dup = true
				break
			}
		}
		if dup {
			continue
		}
		cloned, cerr := strings.clone(surf, allocator)
		if cerr != .None {
			return 0, false
		}
		// Check whether `encode_candidate(tok, surf)` reproduces the exact generated token sequence;
		// only then is `hyp.score` guaranteed to equal a fresh KKC `score_trie_pass` on `surf`.
		re_ids: [256]u32
		re_offs: [256]i32
		canon := false
		if rn, rok := encode_candidate(tok, surf, re_ids[:], re_offs[:]); rok && rn == hyp.length {
			canon = true
			for ti in 0 ..< rn {
				if re_ids[ti] != hyp.tokens[ti] {
					canon = false
					break
				}
			}
		}
		out[count] = model.Generated_Candidate{
			surface             = cloned,
			log_prob            = hyp.score,
			exact_canonical_kkc = canon,
		}
		count += 1
	}

	ok = true
	return count, true
}

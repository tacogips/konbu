package gpt2

import "base:runtime"
import "core:math"
import "core:strings"
import "core:unicode/utf8"

import "konbu:model"
import "konbu:model/bpe"

MAX_BEAM_TOKENS :: 112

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
	if state == nil || tok == nil || num_rows <= 0 || V <= 0 || len(logits_rows) < num_rows * V {
		return 0, 0, false
	}
	K := clamp(state.num_beams, 1, model.MAX_BEAMS)
	eos_id := tok.hdr.eos_id
	is_step0 := (state.active_count == 0)
	if is_step0 && num_rows != 1 {
		return 0, 0, false
	}
	if !is_step0 && num_rows != state.active_count {
		return 0, 0, false
	}

	next_active: [model.MAX_BEAMS]Beam_Hyp
	next_count := 0

	top_k := min(2 * K, 10)
	Top_Tok :: struct {
		tid:   u32,
		logit: f32,
	}

	for r in 0 ..< num_rows {
		row := logits_rows[r * V : (r + 1) * V]
		_, lse := logits_summary(row)
		if math.is_nan(lse) || math.is_inf(lse, 0) {
			return 0, 0, false
		}

		top: [10]Top_Tok
		top_n := 0
		for tid_i in 0 ..< V {
			tid := u32(tid_i)
			if beam_is_forbidden_token(tok, tid) {
				continue
			}
			v := row[tid_i]
			if math.is_nan(v) || math.is_inf(v, 0) {
				return 0, 0, false
			}
			if top_n == top_k && v <= top[top_n - 1].logit {
				continue
			}
			pos := top_n
			if pos >= top_k {
				pos = top_k - 1
			} else {
				top_n += 1
			}
			for pos > 0 && v > top[pos - 1].logit {
				top[pos] = top[pos - 1]
				pos -= 1
			}
			top[pos] = Top_Tok{tid = tid, logit = v}
		}

		parent := Beam_Hyp{node = -1}
		if !is_step0 {
			parent = state.active[r]
		}

		for ti in 0 ..< top_n {
			tid := top[ti].tid
			lp := min(f32(0), top[ti].logit - lse)
			if math.is_nan(lp) || math.is_inf(lp, 0) {
				return 0, 0, false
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
		state.active_count = 0
		return len(trie_nodes^), 0, true
	}

	base := len(trie_nodes^)
	if rerr := reserve(trie_nodes, base + next_count); rerr != nil {
		return 0, 0, false
	}
	for k in 0 ..< next_count {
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
	state.active_count = next_count
	return base, next_count, true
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
		out[count] = model.Generated_Candidate{
			surface  = cloned,
			log_prob = hyp.score,
		}
		count += 1
	}

	ok = true
	return count, true
}

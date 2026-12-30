package rwkv

import "core:math"
import "core:unicode/utf8"

import "konbu:model"
import "konbu:model/bpe"

TAG_INPUT :: "\uEE00"
TAG_OUTPUT :: "\uEE01"
TAG_LEFT :: "\uEE02"
TAG_RIGHT :: "\uEE07"
IDEOGRAPHIC_SPACE :: model.IDEOGRAPHIC_SPACE

MAX_CONTEXT_RUNES :: model.MAX_CONTEXT_RUNES

@(private = "file")
append_rune_utf8 :: proc(buf: []u8, n: ^int, r: rune) -> bool {
	encoded, sz := utf8.encode_rune(r)
	if n^ + sz > len(buf) {
		return false
	}
	for i in 0 ..< sz {
		buf[n^ + i] = encoded[i]
	}
	n^ += sz
	return true
}

sanitize_left :: proc(left: string, out_runes: []rune) -> int {
	return model.sanitize_left(left, out_runes)
}

sanitize_right :: proc(right: string, out_runes: []rune) -> int {
	return model.sanitize_right(right, out_runes)
}

sanitize_reading :: proc(reading: string, out_buf: []u8) -> (int, bool) {
	n := 0
	for r in reading {
		if r == '\n' || r == '\r' || model.is_context_pua(r) {
			continue
		}
		cr := r
		if cr >= 0x3041 && cr <= 0x3096 {
			cr += 0x60
		} else if cr == ' ' {
			cr = IDEOGRAPHIC_SPACE
		}
		if !append_rune_utf8(out_buf, &n, cr) {
			return 0, false
		}
	}
	return n, true
}

encode_candidate :: proc(
	tok: ^bpe.Table,
	cand: string,
	out_ids: []u32,
	out_offs: []i32,
) -> (int, bool) {
	raw := transmute([]u8)cand
	pos := 0
	n_out := 0
	for pos < len(raw) {
		r, rlen := utf8.decode_rune(raw[pos:])
		if rlen <= 0 || pos + rlen > len(raw) {
			rlen = 1
		}
		if r == '\n' || r == '\r' {
			pos += rlen
			continue
		}
		sub_buf: [4]u8
		sub_slice: []u8
		if r == ' ' {
			enc, sz := utf8.encode_rune(IDEOGRAPHIC_SPACE)
			sub_buf = enc
			sub_slice = sub_buf[:sz]
		} else {
			sub_slice = raw[pos : pos + rlen]
		}
		tok_ids: [4]u32
		k, ok := bpe.encode(tok, string(sub_slice), tok_ids[:])
		if !ok || n_out + k > len(out_ids) || n_out + k > len(out_offs) {
			return 0, false
		}
		for i in 0 ..< k {
			out_ids[n_out + i] = tok_ids[i]
			out_offs[n_out + i] = i32(pos)
		}
		n_out += k
		pos += rlen
	}
	return n_out, true
}

@(private = "file")
encode_runes_with_tag :: proc(tok: ^bpe.Table, tag: string, runes: []rune, out: []u32) -> (int, bool) {
	if len(runes) == 0 {
		return 0, true
	}
	n, ok := bpe.encode(tok, tag, out)
	if !ok {
		return 0, false
	}
	rbuf: [4]u8
	for r in runes {
		enc, sz := utf8.encode_rune(r)
		rbuf = enc
		k, rok := bpe.encode(tok, string(rbuf[:sz]), out[n:])
		if !rok {
			return 0, false
		}
		n += k
	}
	return n, true
}

Prompt_Layout :: struct {
	total:           int,
	pre_reading_len: int, // tokens of [EE02 left][EE07 right] before EE00
	pre_output_len:  int, // tokens before EE01 (context + EE00 + reading)
}

// build_prompt_tokens builds the prompt sequence per design 8.3:
// [EE02 left] [EE07 right] EE00 reading_katakana EE01
// Returns token counts and snapshot boundary offsets.
build_prompt_tokens :: proc(
	tok: ^bpe.Table,
	left: string,
	right: string,
	reading: string,
	max_cand_tokens: int,
	max_seq: int,
	out: []u32,
) -> (Prompt_Layout, bool) {
	read_buf: [2048]u8
	read_len, r_ok := sanitize_reading(reading, read_buf[:])
	if !r_ok {
		return Prompt_Layout{}, false
	}

	read_toks: [1024]u32
	n_read := 0
	k1, ok1 := bpe.encode(tok, TAG_INPUT, read_toks[n_read:])
	if !ok1 { return Prompt_Layout{}, false }
	n_read += k1
	k2, ok2 := bpe.encode(tok, string(read_buf[:read_len]), read_toks[n_read:])
	if !ok2 { return Prompt_Layout{}, false }
	n_read += k2
	n_before_out := n_read
	k3, ok3 := bpe.encode(tok, TAG_OUTPUT, read_toks[n_read:])
	if !ok3 { return Prompt_Layout{}, false }
	n_read += k3

	if n_read + max_cand_tokens > max_seq || n_read > len(out) {
		return Prompt_Layout{}, false
	}
	budget := max_seq - n_read - max_cand_tokens

	left_runes_buf: [MAX_CONTEXT_RUNES]rune
	right_runes_buf: [MAX_CONTEXT_RUNES]rune
	n_left_r := sanitize_left(left, left_runes_buf[:])
	n_right_r := sanitize_right(right, right_runes_buf[:])

	left_slice := left_runes_buf[:n_left_r]
	right_slice := right_runes_buf[:n_right_r]

	left_toks: [256]u32
	right_toks: [256]u32
	n_left_t, ok_l := encode_runes_with_tag(tok, TAG_LEFT, left_slice, left_toks[:])
	n_right_t, ok_r := encode_runes_with_tag(tok, TAG_RIGHT, right_slice, right_toks[:])
	if !ok_l || !ok_r {
		return Prompt_Layout{}, false
	}

	for n_left_t + n_right_t > budget && len(left_slice) > 0 {
		left_slice = left_slice[1:]
		n_left_t, ok_l = encode_runes_with_tag(tok, TAG_LEFT, left_slice, left_toks[:])
		if !ok_l { return Prompt_Layout{}, false }
	}
	for n_left_t + n_right_t > budget && len(right_slice) > 0 {
		right_slice = right_slice[:len(right_slice) - 1]
		n_right_t, ok_r = encode_runes_with_tag(tok, TAG_RIGHT, right_slice, right_toks[:])
		if !ok_r { return Prompt_Layout{}, false }
	}

	ctx_len := n_left_t + n_right_t
	total := ctx_len + n_read
	if total > len(out) || total + max_cand_tokens > max_seq {
		return Prompt_Layout{}, false
	}
	pos := 0
	copy(out[pos : pos + n_left_t], left_toks[:n_left_t])
	pos += n_left_t
	copy(out[pos : pos + n_right_t], right_toks[:n_right_t])
	pos += n_right_t
	copy(out[pos : pos + n_read], read_toks[:n_read])
	return Prompt_Layout{
		total           = total,
		pre_reading_len = ctx_len,
		pre_output_len  = ctx_len + n_before_out,
	}, true
}

// request_fits checks whether `r` fits within `max_seq` tokens using the compiled BPE table
// and exact prompt-construction + context-trimming rules of design 8.3 (zero inference/GPU work).
request_fits :: proc(tok: ^bpe.Table, max_seq: int, r: model.Request) -> bool {
	if tok == nil || max_seq <= 0 {
		return false
	}
	cand_lim := min(max_seq, 256)
	cand_ids: [256]u32
	cand_offs: [256]i32
	max_cand_tokens := 0
	for cand in r.candidates {
		n, ok := encode_candidate(tok, cand, cand_ids[:cand_lim], cand_offs[:cand_lim])
		if !ok {
			return false
		}
		if n > max_cand_tokens {
			max_cand_tokens = n
		}
	}
	prompt_buf: [1024]u32
	layout, p_ok := build_prompt_tokens(
		tok, r.left, r.right, r.reading, max_cand_tokens, max_seq, prompt_buf[:],
	)
	return p_ok && layout.total > 0
}

Trie_Node :: struct {
	token_id:    u32,
	parent:      i32, // -1 means parent is last prompt token
	depth:       u16,
	level_slot:  u16, // 0..MAX_CANDIDATES-1 slot within its depth level
	parent_slot: u16, // parent's level_slot (0 if depth == 0)
	argmax_id:   u32,
	lse:         f32,
}

Candidate_Tokens :: struct {
	count:     int,
	ids:       [256]u32,
	byte_offs: [256]i32,
	node_ids:  [256]i32,
}

// build_candidate_trie merges tokenized candidates into a prefix trie and assigns
// compact per-level slots (0..<=MAX_CANDIDATES-1) for ping-pong WKV state storage.
build_candidate_trie :: proc(
	cands: []Candidate_Tokens,
	nodes: ^[dynamic]Trie_Node,
) -> (max_depth: int) {
	clear(nodes)
	level_counts: [256]u16
	for ci in 0 ..< len(cands) {
		c := &cands[ci]
		parent := i32(-1)
		for step in 0 ..< c.count {
			tid := c.ids[step]
			found := i32(-1)
			for ni in 0 ..< len(nodes^) {
				if nodes[ni].parent == parent && nodes[ni].token_id == tid {
					found = i32(ni)
					break
				}
			}
			if found < 0 {
				found = i32(len(nodes^))
				slot := level_counts[step]
				level_counts[step] += 1
				pslot := u16(0)
				if parent >= 0 {
					pslot = nodes[parent].level_slot
				}
				append(nodes, Trie_Node{
					token_id    = tid,
					parent      = parent,
					depth       = u16(step),
					level_slot  = slot,
					parent_slot = pslot,
				})
			}
			c.node_ids[step] = found
			parent = found
		}
		if c.count > max_depth {
			max_depth = c.count
		}
	}
	return max_depth
}

logits_summary :: proc(logits: []f32) -> (argmax_id: u32, lse: f32) {
	if len(logits) == 0 {
		return 0, 0
	}
	max_v := logits[0]
	best := u32(0)
	for i in 1 ..< len(logits) {
		if logits[i] > max_v {
			max_v = logits[i]
			best = u32(i)
		}
	}
	sum_e := f64(0)
	for v in logits {
		sum_e += math.exp(f64(v - max_v))
	}
	return best, max_v + f32(math.ln(sum_e))
}

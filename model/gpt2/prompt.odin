package gpt2

import "core:math"
import "core:unicode/utf8"

import "konbu:model"
import "konbu:model/bpe"

TAG_INPUT :: "\uEE00"
TAG_OUTPUT :: "\uEE01"
TAG_LEFT :: "\uEE02"
IDEOGRAPHIC_SPACE :: model.IDEOGRAPHIC_SPACE
MAX_CONTEXT_RUNES :: model.MAX_CONTEXT_RUNES

// Default Self-LM reranking weight and context window from genmai-90M config.json,
// plus unit-weight causal Bayes right-context likelihood P_LM(right | left, cand).
DEFAULT_SELF_LM_WEIGHT       :: f32(0.5)
DEFAULT_SELF_LM_RIGHT_WEIGHT :: f32(1.0)
SELF_LM_CTX_CHARS            :: model.MAX_CONTEXT_RUNES
MAX_SELF_LM_RIGHT_RUNES      :: 24
MAX_SELF_LM_TRIE_NODES       :: 512

// KKC-margin Self-LM pruning constants (flat 100%-agreement plateau across 6..15 nats on eval/ tune).
// When lexical right context is absent and len(cands) > SELF_LM_PRUNE_MIN_CANDS, only candidates
// within SELF_LM_PRUNE_MARGIN nats of the KKC leader are evaluated by Self-LM.
// When only one candidate survives and is already the exact greedy KKC argmax with P >= 0.85,
// the Self-LM pass adds a constant offset to all candidates and can be skipped cleanly.
SELF_LM_PRUNE_MIN_CANDS :: 4
SELF_LM_PRUNE_MARGIN    :: f32(7.0)
SELF_LM_SKIP_MIN_KKC_LP :: f32(-0.162519) // ln(0.85)

// Active prompt KV capacity (covers 40-rune left + 64-rune reading + tags comfortably).
MAX_ACTIVE_PROMPT :: 256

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

// build_kkc_prompt builds the genmai conversion prompt:
// <s> [EE02 left] EE00 reading_katakana EE01
// Fits within both `max_prompt` (KV cache limit) and `max_seq - max_cand_tokens`.
build_kkc_prompt :: proc(
	tok: ^bpe.Table,
	left: string,
	reading: string,
	max_cand_tokens: int,
	max_prompt: int,
	max_seq: int,
	out: []u32,
) -> (int, bool) {
	read_buf: [2048]u8
	read_len, r_ok := sanitize_reading(reading, read_buf[:])
	if !r_ok {
		return 0, false
	}

	read_toks: [1024]u32
	n_read := 0
	k1, ok1 := bpe.encode(tok, TAG_INPUT, read_toks[n_read:])
	if !ok1 { return 0, false }
	n_read += k1
	k2, ok2 := bpe.encode(tok, string(read_buf[:read_len]), read_toks[n_read:])
	if !ok2 { return 0, false }
	n_read += k2
	k3, ok3 := bpe.encode(tok, TAG_OUTPUT, read_toks[n_read:])
	if !ok3 { return 0, false }
	n_read += k3

	// 1 token for BOS (<s>).
	prompt_cap := min(len(out), min(max_prompt, max_seq - max_cand_tokens))
	if 1 + n_read > prompt_cap {
		return 0, false
	}
	budget := prompt_cap - 1 - n_read

	left_runes_buf: [MAX_CONTEXT_RUNES]rune
	n_left_r := sanitize_left(left, left_runes_buf[:])
	left_slice := left_runes_buf[:n_left_r]

	left_toks: [256]u32
	n_left_t := 0
	if len(left_slice) > 0 {
		ok_l: bool
		n_left_t, ok_l = encode_runes_with_tag(tok, TAG_LEFT, left_slice, left_toks[:])
		if !ok_l {
			return 0, false
		}
		for n_left_t > budget && len(left_slice) > 0 {
			left_slice = left_slice[1:]
			if len(left_slice) == 0 {
				n_left_t = 0
				break
			}
			n_left_t, ok_l = encode_runes_with_tag(tok, TAG_LEFT, left_slice, left_toks[:])
			if !ok_l { return 0, false }
		}
	}

	total := 1 + n_left_t + n_read
	if total > prompt_cap {
		return 0, false
	}
	pos := 0
	out[pos] = tok.hdr.bos_id
	pos += 1
	copy(out[pos : pos + n_left_t], left_toks[:n_left_t])
	pos += n_left_t
	copy(out[pos : pos + n_read], read_toks[:n_read])
	return total, true
}

// request_fits checks whether `r` (including reading, left-context trimming, and every candidate)
// fits within the open GPT-2 engine's prompt and sequence token budget using its compiled BPE
// table, performing no inference, cache mutation, or GPU work.
request_fits :: proc(tok: ^bpe.Table, max_prompt: int, max_seq: int, r: model.Request) -> bool {
	if tok == nil || max_prompt <= 0 || max_seq <= 0 || len(r.candidates) > model.MAX_CANDIDATES {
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
	prompt_buf: [MAX_ACTIVE_PROMPT]u32
	n_kkc, p_ok := build_kkc_prompt(
		tok, r.left, r.reading, max_cand_tokens, min(max_prompt, MAX_ACTIVE_PROMPT), max_seq, prompt_buf[:],
	)
	return p_ok && n_kkc > 0
}

// build_self_lm_prompt builds the genmai Self-LM reranking prompt:
// <s> EE02 {last max(0, SELF_LM_CTX_CHARS - max_cand_runes) runes of sanitized left}
// Candidates are scored immediately after this prompt with NO reading and NO EOS.
build_self_lm_prompt :: proc(
	tok: ^bpe.Table,
	left: string,
	max_cand_runes: int,
	max_cand_tokens: int,
	max_prompt: int,
	max_seq: int,
	out: []u32,
) -> (int, bool) {
	prompt_cap := min(len(out), min(max_prompt, max_seq - max_cand_tokens))
	if prompt_cap < 2 {
		return 0, false
	}

	left_runes_buf: [MAX_CONTEXT_RUNES]rune
	n_left_r := sanitize_left(left, left_runes_buf[:])
	keep := max(0, SELF_LM_CTX_CHARS - max_cand_runes)
	left_slice := left_runes_buf[:n_left_r]
	if len(left_slice) > keep {
		left_slice = left_slice[len(left_slice) - keep:]
	}

	lm_toks: [256]u32
	n_lm, ok_lm := encode_runes_with_tag(tok, TAG_LEFT, left_slice, lm_toks[:])
	if !ok_lm {
		return 0, false
	}
	budget := prompt_cap - 1
	for n_lm > budget && len(left_slice) > 0 {
		left_slice = left_slice[1:]
		n_lm, ok_lm = encode_runes_with_tag(tok, TAG_LEFT, left_slice, lm_toks[:])
		if !ok_lm {
			return 0, false
		}
	}

	total := 1 + n_lm
	if total > prompt_cap {
		return 0, false
	}
	out[0] = tok.hdr.bos_id
	copy(out[1 : 1 + n_lm], lm_toks[:n_lm])
	return total, true
}

Trie_Node :: struct {
	token_id:  u32,
	parent:    i32, // -1 means parent is last prompt token
	depth:     u16,
	argmax_id: u32,
	lse:       f32,
}

Candidate_Tokens :: struct {
	count:     int,
	ids:       [256]u32,
	byte_offs: [256]i32,
	node_ids:  [256]i32,
}

// Encode sanitized right context (up to MAX_SELF_LM_RIGHT_RUNES runes) into BPE tokens,
// recording cumulative token offsets at each rune boundary so truncation never splits a character.
encode_right_context :: proc(
	tok: ^bpe.Table,
	right: string,
	out_ids: []u32,
	out_rune_tok_ends: []int,
) -> (n_toks: int, n_runes: int, ok: bool) {
	right_runes_buf: [MAX_CONTEXT_RUNES]rune
	n_raw := model.sanitize_right(right, right_runes_buf[:])
	n_r := min(n_raw, min(MAX_SELF_LM_RIGHT_RUNES, len(out_rune_tok_ends)))
	n_out := 0
	rbuf: [4]u8
	for ri in 0 ..< n_r {
		enc, sz := utf8.encode_rune(right_runes_buf[ri])
		rbuf = enc
		k, rok := bpe.encode(tok, string(rbuf[:sz]), out_ids[n_out:])
		if !rok {
			return 0, 0, false
		}
		n_out += k
		out_rune_tok_ends[ri] = n_out
	}
	return n_out, n_r, true
}

// Pure uniform right-context token length selector for Self-LM scoring.
// Returns the largest rune-aligned prefix token count that fits within `ids_cap`, `max_seq`,
// and the Self-LM trie node budget so every candidate scores the exact same continuation tokens.
choose_right_token_count :: proc(
	rune_tok_ends: []int,
	max_cand_tokens: int,
	n_lm: int,
	max_seq: int,
	ids_cap: int,
	n_cands: int,
	cand_trie_nodes: int,
) -> int {
	if len(rune_tok_ends) == 0 || n_cands <= 0 || max_cand_tokens <= 0 {
		return 0
	}
	cap_ids := ids_cap - max_cand_tokens
	cap_seq := max_seq - n_lm - max_cand_tokens
	tok_cap := min(cap_ids, cap_seq)
	if tok_cap <= 0 {
		return 0
	}
	// With include_leaf = false in Self-LM, r_tok_len == 1 needs 0 extra trie nodes beyond
	// the full candidate trie, and r_tok_len >= 2 adds at most n_cands * (r_tok_len - 1) nodes.
	trie_tok_cap := 1
	if cand_trie_nodes < MAX_SELF_LM_TRIE_NODES {
		trie_tok_cap = 1 + (MAX_SELF_LM_TRIE_NODES - cand_trie_nodes) / n_cands
	}
	tok_cap = min(tok_cap, trie_tok_cap)
	best := 0
	for e in rune_tok_ends {
		if e <= tok_cap {
			best = e
		} else {
			break
		}
	}
	return best
}

// Append a uniform right-context token slice to every candidate, saving original lengths.
append_right_tokens_to_cands :: proc(
	cands: []Candidate_Tokens,
	right_toks: []u32,
	out_cand_lens: []int,
) {
	rlen := len(right_toks)
	for ci in 0 ..< len(cands) {
		clen := cands[ci].count
		out_cand_lens[ci] = clen
		if rlen > 0 && clen + rlen <= len(cands[ci].ids) {
			copy(cands[ci].ids[clen : clen + rlen], right_toks)
			cands[ci].count = clen + rlen
		}
	}
}

build_candidate_trie :: proc(
	cands: []Candidate_Tokens,
	nodes: ^[dynamic]Trie_Node,
	include_leaf := true,
) -> (max_depth: int, ok: bool) {
	clear(nodes)
	for ci in 0 ..< len(cands) {
		c := &cands[ci]
		parent := i32(-1)
		limit := c.count if include_leaf else max(0, c.count - 1)
		for step in 0 ..< limit {
			tid := c.ids[step]
			found := i32(-1)
			for ni in 0 ..< len(nodes^) {
				if nodes[ni].parent == parent && nodes[ni].token_id == tid {
					found = i32(ni)
					break
				}
			}
			if found < 0 {
				next_id := i32(len(nodes^))
				if _, aerr := append(nodes, Trie_Node{
					token_id = tid,
					parent   = parent,
					depth    = u16(step),
				}); aerr != nil {
					clear(nodes)
					return 0, false
				}
				found = next_id
			}
			c.node_ids[step] = found
			parent = found
		}
		if limit > max_depth {
			max_depth = limit
		}
	}
	return max_depth, true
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

// Pure, permutation-invariant candidate selector for the Self-LM pass.
// Writes indices of surviving candidates into `out_indices` and returns `(kept_count, skip_pass)`.
// Keeps all candidates when `has_lex_right` is true, when `len(scores) <= SELF_LM_PRUNE_MIN_CANDS`,
// or when any KKC log-probability is missing/non-finite/positive.
// Sets `skip_pass = true` ONLY when `allow_skip` is true and pruning reduced the set to a single
// candidate that is already the exact greedy KKC argmax (`diverge_at < 0`) with
// `kkc_log_prob >= SELF_LM_SKIP_MIN_KKC_LP`.
select_self_lm_candidates :: proc(
	scores: []model.Score,
	has_lex_right: bool,
	out_indices: []int,
	margin := SELF_LM_PRUNE_MARGIN,
	allow_skip := false,
) -> (kept_count: int, skip_pass: bool) {
	n := min(len(scores), len(out_indices))
	if n == 0 {
		return 0, true
	}
	if has_lex_right || n <= SELF_LM_PRUNE_MIN_CANDS || math.is_nan(margin) || math.is_inf(margin, 0) || margin < 0 {
		for i in 0 ..< n {
			out_indices[i] = i
		}
		return n, false
	}
	max_kkc := scores[0].kkc_log_prob
	for i in 0 ..< n {
		lp := scores[i].kkc_log_prob
		if !scores[i].has_kkc_log_prob || math.is_nan(lp) || math.is_inf(lp, 0) || lp > 0 {
			for j in 0 ..< n {
				out_indices[j] = j
			}
			return n, false
		}
		if lp > max_kkc {
			max_kkc = lp
		}
	}
	cutoff := max_kkc - margin
	kept := 0
	for i in 0 ..< n {
		if scores[i].kkc_log_prob >= cutoff {
			out_indices[kept] = i
			kept += 1
		}
	}
	if kept == 0 {
		for i in 0 ..< n {
			out_indices[i] = i
		}
		return n, false
	}
	if allow_skip && kept == 1 {
		idx := out_indices[0]
		if scores[idx].diverge_at < 0 && scores[idx].kkc_log_prob >= SELF_LM_SKIP_MIN_KKC_LP {
			return 1, true
		}
	}
	return kept, false
}

// Pure, permutation-invariant combiner adding Self-LM log-probabilities to surviving candidates
// and assigning a safe lower-bound Self-LM penalty (`min_{k in kept} lm_scores[k]`) to pruned
// candidates so every pruned candidate stays finite, <= 0, and strictly below the KKC leader
// by at least the pruning margin.
apply_self_lm_scores :: proc(
	out: []model.Score,
	kept_indices: []int,
	lm_scores: []model.Score,
) -> bool {
	n := len(out)
	n_kept := len(kept_indices)
	if n == 0 || n_kept == 0 || n_kept > len(lm_scores) || n > model.MAX_CANDIDATES {
		return false
	}
	was_kept: [model.MAX_CANDIDATES]bool
	worst_kept_lm := f32(0)
	has_worst := false
	for k in 0 ..< n_kept {
		orig := kept_indices[k]
		if orig < 0 || orig >= n {
			return false
		}
		lp := lm_scores[k].log_prob
		if math.is_nan(lp) || math.is_inf(lp, 0) || lp > 0 {
			return false
		}
		if !has_worst || lp < worst_kept_lm {
			worst_kept_lm = lp
			has_worst = true
		}
		tot := out[orig].kkc_log_prob + lp
		if math.is_nan(tot) || math.is_inf(tot, 0) {
			return false
		}
		out[orig].log_prob = min(f32(0), tot)
		was_kept[orig] = true
	}
	for i in 0 ..< n {
		if was_kept[i] {
			continue
		}
		tot := out[i].kkc_log_prob + worst_kept_lm
		if math.is_nan(tot) || math.is_inf(tot, 0) {
			return false
		}
		out[i].log_prob = min(f32(0), tot)
	}
	return true
}

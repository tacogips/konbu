package gpt2

// Self-LM candidate scoring (up to MAX_PREDICT_CANDIDATES = 24) and greedy causal LM
// continuation for word prediction and sentence-continuation evaluation.

import "base:runtime"
import "core:math"
import "core:strings"
import "core:time"
import "core:unicode/utf8"

import "konbu:model"
import "konbu:model/bpe"

// Control tag token IDs (\uEE00, \uEE01, \uEE02) that must never be emitted as generated text.
Control_Tag_Ids :: struct {
	ids:   [3]u32,
	count: int,
}

resolve_control_tag_ids :: proc(tok: ^bpe.Table) -> Control_Tag_Ids {
	out: Control_Tag_Ids
	if tok == nil {
		return out
	}
	tags := [3]string{TAG_INPUT, TAG_OUTPUT, TAG_LEFT}
	buf: [4]u32
	for tag in tags {
		k, ok := bpe.encode(tok, tag, buf[:])
		if ok && k == 1 {
			out.ids[out.count] = buf[0]
			out.count += 1
		}
	}
	return out
}

is_forbidden_continuation_token :: proc(tok: ^bpe.Table, tags: Control_Tag_Ids, tid: u32) -> bool {
	if beam_is_forbidden_token(tok, tid) {
		return true
	}
	for i in 0 ..< tags.count {
		if tid == tags.ids[i] {
			return true
		}
	}
	piece := bpe.token_piece(tok, tid)
	if len(piece) > 0 {
		r, w := utf8.decode_rune(piece)
		if w > 0 && model.is_context_pua(r) {
			return true
		}
	}
	return false
}

// Pick the highest-probability valid continuation token from a full vocab logit row.
// Excludes unk/pad/bos and genmai KKC control tags (\uEE00/\uEE01/\uEE02) from both
// argmax and log-sum-exp normalization so probabilities reflect continuation over text + EOS.
pick_greedy_continuation_token :: proc(
	tok: ^bpe.Table,
	tags: Control_Tag_Ids,
	logits: []f32,
) -> (tid: u32, log_prob: f32, is_eos: bool, ok: bool) {
	if tok == nil || len(logits) == 0 {
		return 0, 0, false, false
	}
	best_v := f32(0)
	best_id := u32(0)
	found := false
	for i in 0 ..< len(logits) {
		id := u32(i)
		if is_forbidden_continuation_token(tok, tags, id) {
			continue
		}
		v := logits[i]
		if math.is_nan(v) || math.is_inf(v, 0) {
			return 0, 0, false, false
		}
		if !found || v > best_v {
			best_v = v
			best_id = id
			found = true
		}
	}
	if !found {
		return 0, 0, false, false
	}
	sum_e := f64(0)
	for i in 0 ..< len(logits) {
		id := u32(i)
		if is_forbidden_continuation_token(tok, tags, id) {
			continue
		}
		sum_e += math.exp(f64(logits[i] - best_v))
	}
	lse := best_v + f32(math.ln(sum_e))
	if math.is_nan(lse) || math.is_inf(lse, 0) {
		return 0, 0, false, false
	}
	lp := min(f32(0), best_v - lse)
	return best_id, lp, best_id == tok.hdr.eos_id, true
}

// True iff `piece` contains sentence-ending punctuation or a newline.
piece_has_sentence_end :: proc(piece: string) -> bool {
	for r in piece {
		if r == '\n' || r == '\r' || model.is_context_sentence_end(r) {
			return true
		}
	}
	return false
}

// Prepare Self-LM candidate tokens, prompt, and uniform right context for `score_lm`.
// Shared between CPU and Metal implementations so both produce identical inputs.
Prepared_LM_Batch :: struct {
	cands:          [model.MAX_PREDICT_CANDIDATES]Candidate_Tokens,
	cand_lens:      [model.MAX_PREDICT_CANDIDATES]int,
	n_cands:        int,
	lm_prompt:      [MAX_LM_PROMPT]u32,
	n_lm:           int,
	right_tok_len:  int,
}

prepare_lm_batch :: proc(
	tok: ^bpe.Table,
	lm_cache_cap: int,
	max_seq: int,
	r: model.LM_Request,
	out: ^Prepared_LM_Batch,
) -> bool {
	if tok == nil || out == nil || len(r.candidates) == 0 || len(r.candidates) > model.MAX_PREDICT_CANDIDATES {
		return false
	}
	out^ = Prepared_LM_Batch{}
	n_cands := len(r.candidates)
	out.n_cands = n_cands

	max_cand_tokens := 0
	min_cand_tokens := max(int)
	for i in 0 ..< n_cands {
		n, ok := encode_candidate(tok, r.candidates[i], out.cands[i].ids[:], out.cands[i].byte_offs[:])
		if !ok {
			return false
		}
		out.cands[i].count = n
		out.cand_lens[i] = n
		if n > max_cand_tokens {
			max_cand_tokens = n
		}
		if n < min_cand_tokens {
			min_cand_tokens = n
		}
	}

	total_cap := effective_total_tokens(max_seq)
	// Use max_cand_runes = 0 (with caller's context_reserve_tokens) so the kept left prompt
	// stays stable across keystrokes and gets 100% lm_cache prefix reuse.
	n_lm, lm_ok := build_self_lm_prompt(
		tok, r.left, 0, max_cand_tokens, lm_cache_cap, total_cap, out.lm_prompt[:],
		r.right, r.context_range, r.context_reserve_tokens,
	)
	if !lm_ok || n_lm <= 0 {
		return false
	}
	out.n_lm = n_lm

	if len(r.right) > 0 && min_cand_tokens > 0 {
		right_toks: [1024]u32
		right_rune_ends: [model.LINE_MAX_CONTEXT_RUNES]int
		tag_left_ids: [4]u32
		tag_left_len, _ := bpe.encode(tok, TAG_LEFT, tag_left_ids[:])
		eff_reserve := min(int(r.context_reserve_tokens), total_cap / 2)
		lm_ctx_budget := max(0, total_cap - max(1 + tag_left_len + max_cand_tokens, eff_reserve))
		n_rt, n_rr, rt_ok := encode_right_context(
			tok, r.right, right_toks[:], right_rune_ends[:],
			r.context_range, r.left, lm_ctx_budget,
		)
		if rt_ok && n_rt > 0 && n_rr > 0 {
			// Estimate candidate trie node count upper bound (sum of candidate token lengths).
			cand_nodes_est := 0
			for i in 0 ..< n_cands {
				cand_nodes_est += out.cands[i].count
			}
			trie_budget := MAX_SELF_LM_TRIE_NODES_EXTENDED
			r_tok_len := choose_right_token_count(
				right_rune_ends[:n_rr], max_cand_tokens, n_lm, total_cap,
				len(out.cands[0].ids), n_cands, cand_nodes_est,
				trie_budget,
			)
			if r_tok_len > 0 {
				append_right_tokens_to_cands(out.cands[:n_cands], right_toks[:r_tok_len], out.cand_lens[:n_cands])
				out.right_tok_len = r_tok_len
			}
		}
	}
	return true
}

@(private)
score_lm_handle :: proc(h: model.Handle, r: model.LM_Request, cancel: ^u32, out: []model.LM_Score) -> model.Status {
	if h == nil || len(r.candidates) > model.MAX_PREDICT_CANDIDATES || len(out) < len(r.candidates) {
		return .Failed
	}
	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}
	if len(r.candidates) == 0 {
		return .Done
	}

	eng := (^Engine)(h)
	t_lm := time.tick_now() if r.trace != nil else time.Tick{}

	batch: Prepared_LM_Batch
	if !prepare_lm_batch(&eng.w.tok, eng.lm_cache.cap, int(eng.w.config.max_seq), r, &batch) {
		return .Failed
	}

	if _, trie_ok := build_candidate_trie(batch.cands[:batch.n_cands], &eng.trie_nodes, false); !trie_ok {
		return .Failed
	}
	if !build_trie_ancestors(eng) {
		return .Failed
	}

	raw_scores: [model.MAX_PREDICT_CANDIDATES]model.Score
	cand_lps: [model.MAX_PREDICT_CANDIDATES]f32
	right_lps: [model.MAX_PREDICT_CANDIDATES]f32

	st := score_trie_pass(
		eng, &eng.lm_cache, batch.lm_prompt[:batch.n_lm],
		batch.cands[:batch.n_cands], r.candidates, false, false,
		cancel, r.deadline, raw_scores[:batch.n_cands],
		batch.cand_lens[:batch.n_cands], f32(1.0), f32(1.0),
		r.trace, .GPT2_Self_LM, t_lm,
		cand_lps[:batch.n_cands], right_lps[:batch.n_cands],
	)
	if st != .Done {
		return st
	}

	for i in 0 ..< batch.n_cands {
		out[i] = model.LM_Score{
			cand_log_prob  = cand_lps[i],
			right_log_prob = right_lps[i],
			token_count    = u16(batch.cand_lens[i]),
			right_tokens   = u16(batch.right_tok_len),
		}
	}
	return .Done
}

@(private = "file")
ensure_lm_prompt_cached_cpu :: proc(
	eng: ^Engine,
	prompt_tokens: []u32,
	cancel: ^u32,
	deadline: time.Tick,
) -> model.Status {
	cache := &eng.lm_cache
	if len(prompt_tokens) == 0 || len(prompt_tokens) > cache.cap {
		return .Failed
	}
	if st := check_stop(cancel, deadline); st != .Done {
		return st
	}
	cfg := eng.w.config
	C := int(cfg.hidden_size)
	V := int(cfg.vocab_size)

	lcp := 0
	lim := min(cache.len, len(prompt_tokens))
	for lcp < lim && cache.tokens[lcp] == prompt_tokens[lcp] {
		lcp += 1
	}
	if lcp == len(prompt_tokens) && lcp == cache.len && cache.last_logits_valid {
		return .Done
	}

	start_pos := lcp
	if start_pos == len(prompt_tokens) {
		start_pos = len(prompt_tokens) - 1
	}
	B_prompt := len(prompt_tokens) - start_pos
	if !ensure_batch_scratch(eng, B_prompt) {
		return .Failed
	}
	for b in 0 ..< B_prompt {
		eng.batch_tokens[b] = prompt_tokens[start_pos + b]
		eng.batch_pos[b] = u32(start_pos + b)
	}
	cache.len = start_pos
	cache.last_logits_valid = false
	st := run_layers_unified(eng, cache, B_prompt, 0, start_pos, len(prompt_tokens), cancel, deadline)
	if st != .Done {
		return st
	}
	last_h := eng.hidden[(B_prompt - 1) * C : B_prompt * C]
	layer_norm_f16(eng.head_norm[:C], last_h, eng.w.ln_f_w, eng.w.ln_f_b, 1, C, cfg.norm_eps)
	linear_matrix(eng.backend, eng.head_norm[:C], eng.w.wte_mat, cache.last_logits[:V], eng.w_scratch, 1, V, C, eng.x64_scratch)
	_, prompt_lse := logits_summary(cache.last_logits[:V])
	if math.is_nan(prompt_lse) || math.is_inf(prompt_lse, 0) {
		cache.len = 0
		cache.last_logits_valid = false
		return .Failed
	}
	copy(cache.tokens[:len(prompt_tokens)], prompt_tokens)
	cache.len = len(prompt_tokens)
	cache.last_logits_valid = true
	return .Done
}

@(private)
continue_lm_handle :: proc(
	h: model.Handle,
	r: model.Continue_Request,
	cancel: ^u32,
	out: ^model.Continue_Result,
	allocator: runtime.Allocator,
) -> model.Status {
	if h == nil || out == nil {
		return .Failed
	}
	out^ = model.Continue_Result{}
	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}

	eng := (^Engine)(h)
	V := int(eng.w.config.vocab_size)
	total_cap := effective_total_tokens(int(eng.w.config.max_seq))
	max_toks := clamp(r.max_tokens if r.max_tokens > 0 else 8, 1, model.MAX_CONTINUE_TOKENS)

	prompt_buf: [MAX_LM_PROMPT]u32
	n_lm, lm_ok := build_self_lm_prompt(
		&eng.w.tok, r.left, 0, max_toks, eng.lm_cache.cap, total_cap, prompt_buf[:],
		"", r.context_range, 0,
	)
	if !lm_ok || n_lm <= 0 {
		return .Failed
	}
	avail := min(max_toks, min(eng.lm_cache.cap, total_cap) - n_lm)
	if avail <= 0 {
		return .Done
	}

	tags := resolve_control_tag_ids(&eng.w.tok)
	cur_len := n_lm
	text_buf: [512]u8
	text_len := 0

	for step in 0 ..< avail {
		st := ensure_lm_prompt_cached_cpu(eng, prompt_buf[:cur_len], cancel, r.deadline)
		if st != .Done {
			return st
		}
		tid, lp, is_eos, ok := pick_greedy_continuation_token(&eng.w.tok, tags, eng.lm_cache.last_logits[:V])
		if !ok {
			return .Failed
		}
		if is_eos {
			out.stopped_eos = true
			break
		}
		piece := bpe.token_piece(&eng.w.tok, tid)
		if len(piece) > 0 && text_len + len(piece) <= len(text_buf) {
			copy(text_buf[text_len : text_len + len(piece)], piece)
			text_len += len(piece)
		}
		ct := model.Continue_Token{log_prob = lp}
		pn := min(len(piece), len(ct.piece))
		if pn > 0 {
			copy(ct.piece[:pn], piece[:pn])
			ct.len = u8(pn)
		}
		out.tokens[out.token_count] = ct
		out.token_count += 1
		out.total_lp += lp

		if r.stop_at_punct && piece_has_sentence_end(string(piece)) {
			break
		}
		if step + 1 < avail {
			prompt_buf[cur_len] = tid
			cur_len += 1
		}
	}

	if text_len > 0 {
		cloned, cerr := strings.clone(string(text_buf[:text_len]), allocator)
		if cerr != .None {
			return .Failed
		}
		out.text = cloned
	}
	return .Done
}

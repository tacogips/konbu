#+build darwin
package gpt2_metal

// Native Metal Self-LM candidate scoring (up to MAX_PREDICT_CANDIDATES = 24) and greedy
// causal LM continuation sharing `lm_cache`.

import "base:runtime"
import "core:math"
import "core:mem"
import "core:strings"
import "core:sync"
import "core:time"
import NS "core:sys/darwin/Foundation"

import "konbu:model"
import "konbu:model/bpe"
import "konbu:model/gpt2"

@(private)
score_lm_handle :: proc(h: model.Handle, r: model.LM_Request, cancel: ^u32, out: []model.LM_Score) -> model.Status {
	if h == nil || len(r.candidates) > model.MAX_PREDICT_CANDIDATES || len(out) < len(r.candidates) {
		return .Failed
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return gpt2.accelerate_adapter().score_lm(eng.fallback_cpu, r, cancel, out)
	}
	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}
	if len(r.candidates) == 0 {
		eng.last_request_cbs = 0
		return .Done
	}
	poke_keep_awake(eng)
	eng.last_request_cbs = 0
	defer maybe_shrink_scratch(eng)

	t_lm := time.tick_now() if r.trace != nil else time.Tick{}

	batch: gpt2.Prepared_LM_Batch
	if !gpt2.prepare_lm_batch(&eng.w.tok, eng.lm_cache.cap, int(eng.w.config.max_seq), r, &batch) {
		return .Failed
	}

	if _, trie_ok := gpt2.build_candidate_trie(batch.cands[:batch.n_cands], &eng.trie_nodes, false); !trie_ok {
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
ensure_lm_prompt_cached_metal :: proc(
	eng: ^Metal_Engine,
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
	V := int(eng.w.config.vocab_size)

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
	if !ensure_batch_buffers(eng, B_prompt) || eng.batch_tokens_buf == nil || eng.batch_pos_buf == nil {
		return .Failed
	}
	if !ensure_trie_buffers_single_layer(eng, 1) || !ensure_anc_buffers(eng, 1) {
		return .Failed
	}
	b_toks := mem.slice_ptr((^u32)(eng.batch_tokens_buf->contents()), eng.batch_cap)
	b_pos := mem.slice_ptr((^u32)(eng.batch_pos_buf->contents()), eng.batch_cap)
	for b in 0 ..< B_prompt {
		b_toks[b] = prompt_tokens[start_pos + b]
		b_pos[b] = u32(start_pos + b)
	}

	NS.scoped_autoreleasepool()
	cb := eng.queue->commandBufferWithUnretainedReferences()
	if cb == nil { return .Failed }
	enc := cb->computeCommandEncoder()
	if enc == nil { return .Failed }

	encode_gpt2_layers(eng, enc, cache, B_prompt, B_prompt, start_pos, len(prompt_tokens))
	encode_final_head(eng, enc, B_prompt - 1, 1, cache.last_logits_buf)
	enc->endEncoding()

	if st := check_stop(cancel, deadline); st != .Done {
		return st
	}

	cache.len = start_pos
	cache.last_logits_valid = false
	invalidate_lm_logits(eng)
	sync.atomic_add_explicit(&eng.command_buffers_submitted, 1, .Acq_Rel)
	eng.last_request_cbs += 1
	cb->commit()
	cb->waitUntilCompleted()
	if cb->status() != .Completed || consume_gpu_error_injection(eng) {
		cache.len = 0
		cache.last_logits_valid = false
		invalidate_lm_logits(eng)
		return .Failed
	}
	gpu_s := cb->GPUEndTime() - cb->GPUStartTime()
	if gpu_s > 0 {
		sync.atomic_add_explicit(&eng.total_gpu_ns, u64(gpu_s * 1e9), .Acq_Rel)
	}

	cached_logits := mem.slice_ptr((^f32)(cache.last_logits_buf->contents()), V)
	_, prompt_lse := gpt2.logits_summary(cached_logits)
	if math.is_nan(prompt_lse) || math.is_inf(prompt_lse, 0) {
		cache.len = 0
		cache.last_logits_valid = false
		invalidate_lm_logits(eng)
		return .Failed
	}
	copy(cache.tokens[:len(prompt_tokens)], prompt_tokens)
	cache.len = len(prompt_tokens)
	cache.last_logits_valid = true
	set_lm_logits(eng, prompt_tokens)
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
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return gpt2.accelerate_adapter().continue_lm(eng.fallback_cpu, r, cancel, out, allocator)
	}
	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}
	poke_keep_awake(eng)
	eng.last_request_cbs = 0
	defer maybe_shrink_scratch(eng)

	V := int(eng.w.config.vocab_size)
	total_cap := gpt2.effective_total_tokens(int(eng.w.config.max_seq))
	max_toks := clamp(r.max_tokens if r.max_tokens > 0 else 8, 1, model.MAX_CONTINUE_TOKENS)

	prompt_buf: [gpt2.MAX_LM_PROMPT]u32
	n_lm, lm_ok := gpt2.build_self_lm_prompt(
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

	tags := gpt2.resolve_control_tag_ids(&eng.w.tok)
	cur_len := n_lm
	text_buf: [512]u8
	text_len := 0

	for step in 0 ..< avail {
		st := ensure_lm_prompt_cached_metal(eng, prompt_buf[:cur_len], cancel, r.deadline)
		if st != .Done {
			return st
		}
		cached_logits := mem.slice_ptr((^f32)(eng.lm_cache.last_logits_buf->contents()), V)
		tid, lp, is_eos, ok := gpt2.pick_greedy_continuation_token(&eng.w.tok, tags, cached_logits)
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

		if r.stop_at_punct && gpt2.piece_has_sentence_end(string(piece)) {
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

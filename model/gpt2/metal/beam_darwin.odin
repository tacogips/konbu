#+build darwin
package gpt2_metal

// Native Metal 5-beam generation sharing the KKC prompt KV cache.

import "base:runtime"
import "core:math"
import "core:mem"
import "core:sync"
import "core:time"
import NS "core:sys/darwin/Foundation"

import "konbu:model"
import "konbu:model/gpt2"

@(private = "file")
ensure_kkc_prompt_cached :: proc(
	eng: ^Metal_Engine,
	prompt_tokens: []u32,
	cancel: ^u32,
	deadline: time.Tick,
	trace: ^model.Trace = nil,
	t_start := time.Tick{},
	n_beams := u32(0),
) -> model.Status {
	tr_gpu_wait: i64 = 0
	tr_gpu_exec: i64 = 0
	tr_cbs: u32 = 0
	tr_b_prompt: u32 = 0
	defer if trace != nil {
		model.trace_record_pass(
			trace,
			string(eng.w.model_name_buf[:eng.w.model_name_len]),
			.GPT2_Beam_Prompt,
			time.duration_nanoseconds(time.tick_since(t_start)),
			tr_gpu_wait, tr_gpu_exec, tr_cbs,
			tr_b_prompt, 0, n_beams,
		)
	}
	cache := &eng.kkc_cache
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
	tr_b_prompt = u32(B_prompt)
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
	sync.atomic_add_explicit(&eng.command_buffers_submitted, 1, .Acq_Rel)
	eng.last_request_cbs += 1
	cb->commit()
	t_wait := time.tick_now() if trace != nil else time.Tick{}
	cb->waitUntilCompleted()
	if trace != nil {
		tr_gpu_wait += time.duration_nanoseconds(time.tick_since(t_wait))
		tr_cbs += 1
	}
	if cb->status() != .Completed || consume_gpu_error_injection(eng) {
		cache.len = 0
		cache.last_logits_valid = false
		return .Failed
	}
	gpu_s := cb->GPUEndTime() - cb->GPUStartTime()
	if gpu_s > 0 {
		gpu_ns := u64(gpu_s * 1e9)
		sync.atomic_add_explicit(&eng.total_gpu_ns, gpu_ns, .Acq_Rel)
		if trace != nil {
			tr_gpu_exec += i64(gpu_ns)
		}
	}

	cached_logits := mem.slice_ptr((^f32)(cache.last_logits_buf->contents()), V)
	_, prompt_lse := gpt2.logits_summary(cached_logits)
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
generate_handle :: proc(
	h: model.Handle,
	r: model.Generate_Request,
	cancel: ^u32,
	out: []model.Generated_Candidate,
	allocator: runtime.Allocator,
) -> (int, model.Status) {
	if h == nil || len(r.reading) == 0 || len(out) == 0 {
		return 0, .Done
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return gpt2.accelerate_adapter().generate(eng.fallback_cpu, r, cancel, out, allocator)
	}
	if st := check_stop(cancel, r.deadline); st != .Done {
		return 0, st
	}
	poke_keep_awake(eng)
	defer maybe_shrink_scratch(eng)

	cfg := eng.w.config
	V := int(cfg.vocab_size)
	max_seq := int(cfg.max_seq)
	t_prompt := time.tick_now() if r.trace != nil else time.Tick{}

	num_beams := clamp(r.num_beams if r.num_beams > 0 else model.MAX_BEAMS, 1, model.MAX_BEAMS)
	max_new := gpt2.default_beam_max_new_tokens(r.reading, r.max_new_tokens)

	total_cap := gpt2.effective_total_tokens(max_seq)
	kkc_prompt_buf: [gpt2.MAX_ACTIVE_PROMPT]u32
	n_kkc, p_ok := gpt2.build_kkc_prompt(
		&eng.w.tok, r.left, r.reading, max_new, eng.kkc_cache.cap, total_cap, kkc_prompt_buf[:],
		r.right, r.context_range, r.context_reserve_tokens,
	)
	if !p_ok || n_kkc == 0 {
		return 0, .Failed
	}
	avail := total_cap - n_kkc
	if avail < 2 {
		return 0, .Done
	}
	max_new = min(max_new, avail)

	// 1. Ensure KKC prompt KV and final logits are cached (100% hit when called right after score).
	st := ensure_kkc_prompt_cached(eng, kkc_prompt_buf[:n_kkc], cancel, r.deadline, r.trace, t_prompt, u32(num_beams))
	if st != .Done {
		return 0, st
	}

	t_dec := time.tick_now() if r.trace != nil else time.Tick{}
	dec_gpu_wait: i64 = 0
	dec_gpu_exec: i64 = 0
	dec_cbs: u32 = 0
	dec_nodes: u32 = 0
	defer if r.trace != nil {
		model.trace_record_pass(
			r.trace,
			string(eng.w.model_name_buf[:eng.w.model_name_len]),
			.GPT2_Beam_Decode,
			time.duration_nanoseconds(time.tick_since(t_dec)),
			dec_gpu_wait, dec_gpu_exec, dec_cbs,
			0, dec_nodes, u32(num_beams),
		)
	}

	// 2. Tokenize optional speculative draft surface and ensure batch scratch.
	draft_ids_buf: [256]u32
	draft_offs_buf: [256]i32
	draft_n := 0
	if len(r.draft_surface) > 0 {
		if dn, dok := gpt2.encode_candidate(&eng.w.tok, r.draft_surface, draft_ids_buf[:], draft_offs_buf[:]); dok && dn > 0 {
			draft_n = dn
		}
	}
	draft_ids := draft_ids_buf[:draft_n]
	// Release oversized batch buffers before beam trie KV grows so their peaks never overlap.
	if eng.batch_cap > INITIAL_BATCH_CAP {
		if !alloc_batch_buffers_exact(eng, INITIAL_BATCH_CAP) {
			return 0, .Failed
		}
	}
	max_batch := gpt2.SPEC_MAX_BATCH_ROWS if draft_n > 0 else num_beams
	if !ensure_batch_buffers(eng, max_batch) || eng.batch_tokens_buf == nil || eng.batch_pos_buf == nil {
		return 0, .Failed
	}
	clear(&eng.trie_nodes)

	state := gpt2.Beam_Search_State{
		num_beams      = num_beams,
		max_new_tokens = max_new,
	}

	// 3. Step 0: expand from cached prompt logits.
	cached_logits := mem.slice_ptr((^f32)(eng.kkc_cache.last_logits_buf->contents()), V)
	new_base, new_count, step_ok := gpt2.beam_expand_step(
		&state, &eng.w.tok, cached_logits, 1, V, &eng.trie_nodes,
	)
	if !step_ok {
		eng.kkc_cache.len = 0
		eng.kkc_cache.last_logits_valid = false
		return 0, .Failed
	}

	// 4. Speculative level-major decode steps 1 .. max_new - 1 (1 CB per batch, GPU top-K + LSE).
	top_k := gpt2.beam_top_k_for_width(num_beams)
	beam_topk := mem.slice_ptr((^gpt2.Beam_TopK_Row)(eng.beam_topk_buf->contents()), gpt2.SPEC_MAX_BATCH_ROWS)

	anc_cursor := 0
	anc_after_level: [gpt2.SPEC_MAX_LOOKAHEAD]int
	chain: [256]u32
	spec_extra := gpt2.SPEC_MAX_LOOKAHEAD if num_beams <= 1 else 2
	steps_done := 1
	for steps_done < max_new && new_count > 0 {
		if st = check_stop(cancel, r.deadline); st != .Done {
			return 0, st
		}
		batch, bok := gpt2.build_speculative_draft_batch(&state, &eng.w.tok, draft_ids, new_base, &eng.trie_nodes, spec_extra)
		if !bok {
			return 0, .Failed
		}
		if !ensure_batch_buffers(eng, batch.batch_len) || eng.batch_tokens_buf == nil || eng.batch_pos_buf == nil {
			return 0, .Failed
		}
		if !ensure_trie_buffers_preserving(eng, batch.root_base + batch.batch_len, batch.root_base) ||
		   eng.trie_depths_buf == nil || eng.trie_anc_offs_buf == nil ||
		   eng.trie_k_buf == nil || eng.trie_v_buf == nil || eng.trie_kv_scales_buf == nil {
			return 0, .Failed
		}
		step_anc := 0
		for b in 0 ..< batch.batch_len {
			step_anc += int(eng.trie_nodes[batch.root_base + b].depth) + 1
		}
		if !ensure_anc_buffers(eng, anc_cursor + step_anc, anc_cursor) || eng.trie_ancestors_buf == nil {
			return 0, .Failed
		}
		t_depths := mem.slice_ptr((^u32)(eng.trie_depths_buf->contents()), eng.trie_meta_cap)
		t_offs := mem.slice_ptr((^u32)(eng.trie_anc_offs_buf->contents()), eng.trie_meta_cap)
		t_anc := mem.slice_ptr((^u32)(eng.trie_ancestors_buf->contents()), eng.trie_anc_cap)
		b_toks := mem.slice_ptr((^u32)(eng.batch_tokens_buf->contents()), eng.batch_cap)
		b_pos := mem.slice_ptr((^u32)(eng.batch_pos_buf->contents()), eng.batch_cap)
		for d in 0 ..< batch.num_levels {
			l_start := batch.level_start[d]
			l_end := l_start + batch.level_count[d]
			for b in l_start ..< l_end {
				nid := batch.root_base + b
				b_toks[b] = eng.trie_nodes[nid].token_id
				b_pos[b] = u32(n_kkc + int(eng.trie_nodes[nid].depth))
				t_depths[nid] = u32(eng.trie_nodes[nid].depth)
				t_offs[nid] = u32(anc_cursor)
				cur := i32(nid)
				cnt := 0
				for cur >= 0 && cnt < len(chain) {
					chain[cnt] = u32(cur)
					cnt += 1
					cur = eng.trie_nodes[cur].parent
				}
				for k := cnt - 1; k >= 0; k -= 1 {
					t_anc[anc_cursor] = chain[k]
					anc_cursor += 1
				}
			}
			anc_after_level[d] = anc_cursor
		}

		NS.scoped_autoreleasepool()
		cb := eng.queue->commandBufferWithUnretainedReferences()
		if cb == nil { return 0, .Failed }
		enc := cb->computeCommandEncoder()
		if enc == nil { return 0, .Failed }

		encode_gpt2_layers(eng, enc, &eng.kkc_cache, batch.batch_len, 0, n_kkc, n_kkc, batch.root_base)
		encode_final_head(eng, enc, 0, batch.batch_len, eng.level_logits_buf)
		tkp := Beam_TopK_Params{
			B      = u32(batch.batch_len),
			V      = u32(V),
			top_k  = u32(top_k),
			unk_id = eng.w.tok.hdr.unk_id,
			pad_id = eng.w.tok.hdr.pad_id,
			bos_id = eng.w.tok.hdr.bos_id,
		}
		enc->setComputePipelineState(eng.pso_beam_topk)
		enc->setBuffer_offset_atIndex(eng.level_logits_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.beam_topk_buf, 0, 1)
		enc->setBytes_length_atIndex(&tkp, size_of(tkp), 2)
		enc->dispatchThreadgroups({NS.UInteger(batch.batch_len), 1, 1}, {256, 1, 1})
		enc->endEncoding()

		if st = check_stop(cancel, r.deadline); st != .Done {
			return 0, st
		}

		sync.atomic_add_explicit(&eng.command_buffers_submitted, 1, .Acq_Rel)
		eng.last_request_cbs += 1
		cb->commit()
		t_wait := time.tick_now() if r.trace != nil else time.Tick{}
		cb->waitUntilCompleted()
		if r.trace != nil {
			dec_gpu_wait += time.duration_nanoseconds(time.tick_since(t_wait))
			dec_cbs += 1
			dec_nodes += u32(batch.batch_len)
		}
		if cb->status() != .Completed || consume_gpu_error_injection(eng) {
			eng.kkc_cache.len = 0
			eng.kkc_cache.last_logits_valid = false
			return 0, .Failed
		}
		gpu_s := cb->GPUEndTime() - cb->GPUStartTime()
		if gpu_s > 0 {
			gpu_ns := u64(gpu_s * 1e9)
			sync.atomic_add_explicit(&eng.total_gpu_ns, gpu_ns, .Acq_Rel)
			if r.trace != nil {
				dec_gpu_exec += i64(gpu_ns)
			}
		}
		if eng.on_gpu_complete != nil {
			eng.on_gpu_complete(eng.on_gpu_complete_data)
		}
		if st = check_stop(cancel, r.deadline); st != .Done {
			return 0, st
		}

		committed_level: int
		advanced: int
		new_base, new_count, committed_level, advanced, step_ok = gpt2.verify_speculative_beam_levels(
			&state, &eng.w.tok, &batch, beam_topk[:batch.batch_len], &eng.trie_nodes,
		)
		if !step_ok {
			return 0, .Failed
		}
		anc_cursor = anc_after_level[committed_level]
		spec_extra = gpt2.next_spec_max_extra(num_beams, spec_extra, batch.num_levels, advanced)
		steps_done += advanced
	}

	if st = check_stop(cancel, r.deadline); st != .Done {
		return 0, st
	}
	count, fin_ok := gpt2.finalize_beam_results(&state, &eng.w.tok, r.reading, out, allocator)
	if !fin_ok {
		return 0, .Failed
	}
	return count, .Done
}

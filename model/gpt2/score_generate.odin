package gpt2

// Candidate scoring (KKC + Self-LM + causal right-context LM) and 5-beam generation on CPU.

import "base:runtime"
import "core:math"
import "core:time"
import "core:unicode/utf8"

import "konbu:model"
import "konbu:model/bpe"

@(private = "file")
record_divergence :: proc(sc: ^model.Score, tok: ^bpe.Table, argmax_id: u32, expected_id: u32, byte_off: i32) {
	if sc.diverge_at != -1 || argmax_id == expected_id {
		return
	}
	sc.diverge_at = byte_off
	piece := bpe.token_piece(tok, argmax_id)
	n := min(len(piece), len(sc.wanted))
	for i in 0 ..< n {
		sc.wanted[i] = piece[i]
	}
	sc.wanted_len = u8(n)
}

@(private)
score_trie_pass :: proc(
	eng: ^Engine,
	cache: ^Prompt_Cache,
	prompt_tokens: []u32,
	cands: []Candidate_Tokens,
	cand_strs: []string,
	include_eos: bool,
	record_div: bool,
	cancel: ^u32,
	deadline: time.Tick,
	out: []model.Score,
	cand_lens: []int = nil,
	cand_weight := f32(1.0),
	right_weight := f32(1.0),
	trace: ^model.Trace = nil,
	pass_kind := model.Trace_Pass_Kind.Unknown,
	t_start := time.Tick{},
	out_cand_lp: []f32 = nil,
	out_right_lp: []f32 = nil,
) -> model.Status {
	tr_b_prompt: u32 = 0
	tr_n_nodes := u32(len(eng.trie_nodes))
	tr_n_cands := u32(len(cands))
	defer if trace != nil {
		model.trace_record_pass(
			trace,
			string(eng.w.model_name_buf[:eng.w.model_name_len]),
			pass_kind,
			time.duration_nanoseconds(time.tick_since(t_start)),
			0, 0, 0,
			tr_b_prompt, tr_n_nodes, tr_n_cands,
		)
	}
	if len(prompt_tokens) == 0 || len(prompt_tokens) > cache.cap {
		return .Failed
	}
	cfg := eng.w.config
	C := int(cfg.hidden_size)
	V := int(cfg.vocab_size)
	eos_id := eng.w.tok.hdr.eos_id
	n_cands := len(cands)
	n_nodes := len(eng.trie_nodes)

	lcp := 0
	lim := min(cache.len, len(prompt_tokens))
	for lcp < lim && cache.tokens[lcp] == prompt_tokens[lcp] {
		lcp += 1
	}
	exact_prompt := (lcp == len(prompt_tokens) && lcp == cache.len && cache.last_logits_valid)
	start_pos := lcp
	if !exact_prompt && start_pos == len(prompt_tokens) {
		start_pos = len(prompt_tokens) - 1
	}
	B_prompt := 0 if exact_prompt else (len(prompt_tokens) - start_pos)
	tr_b_prompt = u32(B_prompt)
	B_total := B_prompt + n_nodes

	if B_total > 0 && !ensure_batch_scratch(eng, B_total) {
		return .Failed
	}
	if n_nodes > 0 && !ensure_trie_capacity(eng, n_nodes) {
		return .Failed
	}

	for b in 0 ..< B_prompt {
		eng.batch_tokens[b] = prompt_tokens[start_pos + b]
		eng.batch_pos[b] = u32(start_pos + b)
	}
	for ni in 0 ..< n_nodes {
		row := B_prompt + ni
		eng.batch_tokens[row] = eng.trie_nodes[ni].token_id
		eng.batch_pos[row] = u32(len(prompt_tokens) + int(eng.trie_nodes[ni].depth))
	}

	if B_prompt > 0 {
		cache.len = start_pos
		cache.last_logits_valid = false
	}
	if B_total > 0 {
		st := run_layers_unified(eng, cache, B_prompt, n_nodes, start_pos, len(prompt_tokens), cancel, deadline)
		if st != .Done {
			return st
		}

		head_start := (B_prompt - 1) if B_prompt > 0 else 0
		head_b := (1 if B_prompt > 0 else 0) + n_nodes
		layer_norm_f16(
			eng.head_norm[:head_b * C],
			eng.hidden[head_start * C : (head_start + head_b) * C],
			eng.w.ln_f_w, eng.w.ln_f_b, head_b, C, cfg.norm_eps,
		)
		linear_matrix(eng.backend, eng.head_norm[:head_b * C], eng.w.wte_mat, eng.head_logits[:head_b * V], eng.w_scratch, head_b, V, C, eng.x64_scratch)

		if B_prompt > 0 {
			copy(cache.last_logits[:V], eng.head_logits[:V])
			copy(cache.tokens[:len(prompt_tokens)], prompt_tokens)
			cache.len = len(prompt_tokens)
			cache.last_logits_valid = true
		}

		trie_logit_base := 1 if B_prompt > 0 else 0
		for ni in 0 ..< n_nodes {
			row := eng.head_logits[(trie_logit_base + ni) * V : (trie_logit_base + ni + 1) * V]
			eng.trie_nodes[ni].argmax_id, eng.trie_nodes[ni].lse = logits_summary(row)
		}
	}

	prompt_argmax, prompt_lse := logits_summary(cache.last_logits[:V])
	if math.is_nan(prompt_lse) || math.is_inf(prompt_lse, 0) {
		cache.len = 0
		cache.last_logits_valid = false
		return .Failed
	}
	trie_logit_base := 1 if B_prompt > 0 else 0

	for ci in 0 ..< n_cands {
		out[ci] = model.Score{
			log_prob   = 0,
			diverge_at = -1,
		}
		if cands[ci].count == 0 {
			if include_eos {
				d := cache.last_logits[eos_id] - prompt_lse
				if math.is_nan(d) || math.is_inf(d, 0) { return .Failed }
				out[ci].log_prob = min(f32(0), d)
				if record_div {
					record_divergence(&out[ci], &eng.w.tok, prompt_argmax, eos_id, 0)
				}
			}
			continue
		}
		t0 := cands[ci].ids[0]
		d0 := cache.last_logits[t0] - prompt_lse
		if math.is_nan(d0) || math.is_inf(d0, 0) { return .Failed }
		cand_sum := min(f32(0), d0)
		right_sum := f32(0)
		if record_div {
			record_divergence(&out[ci], &eng.w.tok, prompt_argmax, t0, cands[ci].byte_offs[0])
		}

		split_len := cand_lens[ci] if (cand_lens != nil && ci < len(cand_lens)) else cands[ci].count
		steps := cands[ci].count if include_eos else max(0, cands[ci].count - 1)
		for depth in 0 ..< steps {
			nid := int(cands[ci].node_ids[depth])
			node := &eng.trie_nodes[nid]
			row := eng.head_logits[(trie_logit_base + nid) * V : (trie_logit_base + nid + 1) * V]
			if depth + 1 < cands[ci].count {
				next_tid := cands[ci].ids[depth + 1]
				ds := row[next_tid] - node.lse
				if math.is_nan(ds) || math.is_inf(ds, 0) { return .Failed }
				lp_step := min(f32(0), ds)
				if depth + 1 < split_len {
					cand_sum += lp_step
				} else {
					right_sum += lp_step
				}
				if record_div {
					record_divergence(&out[ci], &eng.w.tok, node.argmax_id, next_tid, cands[ci].byte_offs[depth + 1])
				}
			} else if include_eos {
				de := row[eos_id] - node.lse
				if math.is_nan(de) || math.is_inf(de, 0) { return .Failed }
				cand_sum += min(f32(0), de)
				if record_div {
					record_divergence(&out[ci], &eng.w.tok, node.argmax_id, eos_id, i32(len(cand_strs[ci])))
				}
			}
		}
		if out_cand_lp != nil && ci < len(out_cand_lp) {
			out_cand_lp[ci] = cand_sum
		}
		if out_right_lp != nil && ci < len(out_right_lp) {
			out_right_lp[ci] = right_sum
		}
		if cand_lens != nil {
			tot := cand_weight * cand_sum + right_weight * right_sum
			if math.is_nan(tot) || math.is_inf(tot, 0) { return .Failed }
			out[ci].log_prob = min(f32(0), tot)
		} else {
			out[ci].log_prob = cand_sum
		}
	}
	return .Done
}

@(private)
score_handle :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	if h == nil || len(r.candidates) > model.MAX_CANDIDATES || len(out) < len(r.candidates) {
		return .Failed
	}
	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}
	if len(r.candidates) == 0 {
		return .Done
	}

	eng := (^Engine)(h)
	cfg := eng.w.config
	max_seq := int(cfg.max_seq)
	t_kkc := time.tick_now() if r.trace != nil else time.Tick{}

	// 1. Tokenize candidates and build shared prefix trie.
	cands: [model.MAX_CANDIDATES]Candidate_Tokens
	n_cands := len(r.candidates)
	max_cand_tokens := 0
	min_cand_tokens := max(int)
	max_cand_runes := 0
	for i in 0 ..< n_cands {
		n, ok := encode_candidate(&eng.w.tok, r.candidates[i], cands[i].ids[:], cands[i].byte_offs[:])
		if !ok {
			return .Failed
		}
		cands[i].count = n
		if n > max_cand_tokens {
			max_cand_tokens = n
		}
		if n < min_cand_tokens {
			min_cand_tokens = n
		}
		rc := utf8.rune_count_in_string(r.candidates[i])
		if rc > max_cand_runes {
			max_cand_runes = rc
		}
	}

	// 2. Build KKC prompt and check if precomputed KKC log-probabilities from `generate`
	//    match the exact cached KKC prompt tokens (guaranteeing identical prompt & score scale).
	//    When `r.self_lm_only` is set, skip the KKC pass entirely without touching `kkc_cache`.
	total_cap := effective_total_tokens(max_seq)
	cand_trie_nodes := 0
	use_known_kkc := false
	if r.self_lm_only {
		for i in 0 ..< n_cands {
			out[i] = model.Score{
				log_prob         = 0,
				kkc_log_prob     = 0,
				diverge_at       = 0,
				has_kkc_log_prob = true,
			}
		}
		if eng.self_lm_right_weight > 0 && model.has_lexical_right_context(r.right, r.context_range) && min_cand_tokens > 0 {
			if _, trie_ok := build_candidate_trie(cands[:n_cands], &eng.trie_nodes, true); !trie_ok {
				return .Failed
			}
			cand_trie_nodes = len(eng.trie_nodes)
		}
	} else {
		kkc_prompt_buf: [MAX_ACTIVE_PROMPT]u32
		n_kkc, p_ok := build_kkc_prompt(
			&eng.w.tok, r.left, r.reading, max_cand_tokens, eng.kkc_cache.cap, total_cap, kkc_prompt_buf[:],
			r.right, r.context_range, r.context_reserve_tokens,
		)
		if !p_ok || n_kkc == 0 {
			return .Failed
		}

		use_known_kkc = len(r.known_kkc_log_probs) == n_cands && eng.kkc_cache.last_logits_valid && eng.kkc_cache.len == n_kkc
		if use_known_kkc {
			for pi in 0 ..< n_kkc {
				if eng.kkc_cache.tokens[pi] != kkc_prompt_buf[pi] {
					use_known_kkc = false
					break
				}
			}
		}
		if use_known_kkc {
			for i in 0 ..< n_cands {
				lp := r.known_kkc_log_probs[i]
				if math.is_nan(lp) || math.is_inf(lp, 0) || lp > 0 {
					use_known_kkc = false
					break
				}
			}
		}

		if use_known_kkc {
			for i in 0 ..< n_cands {
				lp := r.known_kkc_log_probs[i]
				out[i] = model.Score{
					log_prob         = lp,
					kkc_log_prob     = lp,
					diverge_at       = 0, // unset under known_kkc reuse (not guaranteed exact greedy argmax)
					has_kkc_log_prob = true,
				}
			}
			if eng.self_lm_right_weight > 0 && model.has_lexical_right_context(r.right, r.context_range) && min_cand_tokens > 0 {
				if _, trie_ok := build_candidate_trie(cands[:n_cands], &eng.trie_nodes, true); !trie_ok {
					return .Failed
				}
				cand_trie_nodes = len(eng.trie_nodes)
			}
		} else {
			if _, trie_ok := build_candidate_trie(cands[:n_cands], &eng.trie_nodes, true); !trie_ok {
				return .Failed
			}
			cand_trie_nodes = len(eng.trie_nodes)
			if !build_trie_ancestors(eng) {
				return .Failed
			}

			// 3. Score KKC pass.
			st1 := score_trie_pass(
				eng, &eng.kkc_cache, kkc_prompt_buf[:n_kkc],
				cands[:n_cands], r.candidates, true, true,
				cancel, r.deadline, out[:n_cands],
				trace = r.trace, pass_kind = .GPT2_KKC, t_start = t_kkc,
			)
			if st1 != .Done {
				return st1
			}
			for i in 0 ..< n_cands {
				out[i].kkc_log_prob = out[i].log_prob
				out[i].has_kkc_log_prob = true
			}
		}
	}

	// 4. Optional Self-LM reranking pass:
	// s' = s + self_lm_weight * log P_LM(cand | left) + self_lm_right_weight * log P_LM(right | left, cand).
	has_lex_right := eng.self_lm_right_weight > 0 && model.has_lexical_right_context(r.right, r.context_range) && min_cand_tokens > 0
	if eng.self_lm_weight > 0 || has_lex_right {
		kept_indices: [model.MAX_CANDIDATES]int
		n_kept: int
		skip_lm: bool
		if r.self_lm_only {
			for i in 0 ..< n_cands {
				kept_indices[i] = i
			}
			n_kept = n_cands
			skip_lm = false
		} else {
			n_kept, skip_lm = select_self_lm_candidates(
				out[:n_cands],
				has_lex_right,
				kept_indices[:n_cands],
				allow_skip = r.allow_self_lm_skip && !use_known_kkc,
			)
		}
		if !skip_lm && n_kept > 0 {
			t_lm := time.tick_now() if r.trace != nil else time.Tick{}
			if st := check_stop(cancel, r.deadline); st != .Done {
				return st
			}
			lm_prompt_buf: [MAX_LM_PROMPT]u32
			n_lm, lm_ok := build_self_lm_prompt(
				&eng.w.tok, r.left, max_cand_runes, max_cand_tokens, eng.lm_cache.cap, total_cap, lm_prompt_buf[:],
				r.right, r.context_range, r.context_reserve_tokens,
			)
			if lm_ok && n_lm > 0 {
				r_tok_len := 0
				right_toks: [1024]u32
				if has_lex_right {
					right_rune_ends: [model.LINE_MAX_CONTEXT_RUNES]int
					tag_left_ids: [4]u32
					tag_left_len, _ := bpe.encode(&eng.w.tok, TAG_LEFT, tag_left_ids[:])
					eff_reserve := min(int(r.context_reserve_tokens), total_cap / 2)
					lm_ctx_budget := max(0, total_cap - max(1 + tag_left_len + max_cand_tokens, eff_reserve))
					n_rt, n_rr, rt_ok := encode_right_context(
						&eng.w.tok, r.right, right_toks[:], right_rune_ends[:],
						r.context_range, r.left, lm_ctx_budget,
					)
					if rt_ok && n_rt > 0 {
						r_tok_len = choose_right_token_count(
							right_rune_ends[:n_rr], max_cand_tokens, n_lm, total_cap,
							len(cands[0].ids), n_kept, cand_trie_nodes,
							self_lm_trie_node_budget(r.context_range),
						)
					}
				}
				if eng.self_lm_weight > 0 || r_tok_len > 0 {
					lm_cands: [model.MAX_CANDIDATES]Candidate_Tokens
					lm_strs: [model.MAX_CANDIDATES]string
					for k in 0 ..< n_kept {
						orig := kept_indices[k]
						lm_cands[k] = cands[orig]
						lm_strs[k] = r.candidates[orig]
					}
					cand_lens: [model.MAX_CANDIDATES]int
					append_right_tokens_to_cands(lm_cands[:n_kept], right_toks[:r_tok_len], cand_lens[:n_kept])
					if _, trie_ok := build_candidate_trie(lm_cands[:n_kept], &eng.trie_nodes, false); !trie_ok {
						return .Failed
					}
					if !build_trie_ancestors(eng) {
						return .Failed
					}
					lm_scores: [model.MAX_CANDIDATES]model.Score
					st2 := score_trie_pass(
						eng, &eng.lm_cache, lm_prompt_buf[:n_lm],
						lm_cands[:n_kept], lm_strs[:n_kept], false, false,
						cancel, r.deadline, lm_scores[:n_kept],
						cand_lens[:n_kept], eng.self_lm_weight, eng.self_lm_right_weight,
						r.trace, .GPT2_Self_LM, t_lm,
					)
					if st2 != .Done {
						return st2
					}
					if !apply_self_lm_scores(out[:n_cands], kept_indices[:n_kept], lm_scores[:n_kept]) {
						return .Failed
					}
				}
			}
		}
	}

	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}
	return .Done
}

@(private = "file")
ensure_kkc_prompt_cached :: proc(
	eng: ^Engine,
	prompt_tokens: []u32,
	cancel: ^u32,
	deadline: time.Tick,
	trace: ^model.Trace = nil,
	t_start := time.Tick{},
	n_beams := u32(0),
) -> model.Status {
	tr_b_prompt: u32 = 0
	defer if trace != nil {
		model.trace_record_pass(
			trace,
			string(eng.w.model_name_buf[:eng.w.model_name_len]),
			.GPT2_Beam_Prompt,
			time.duration_nanoseconds(time.tick_since(t_start)),
			0, 0, 0,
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
	tr_b_prompt = u32(B_prompt)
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
	if st := check_stop(cancel, r.deadline); st != .Done {
		return 0, st
	}

	eng := (^Engine)(h)
	cfg := eng.w.config
	C := int(cfg.hidden_size)
	V := int(cfg.vocab_size)
	max_seq := int(cfg.max_seq)
	t_prompt := time.tick_now() if r.trace != nil else time.Tick{}

	num_beams := clamp(r.num_beams if r.num_beams > 0 else model.MAX_BEAMS, 1, model.MAX_BEAMS)
	max_new := default_beam_max_new_tokens(r.reading, r.max_new_tokens)

	total_cap := effective_total_tokens(max_seq)
	kkc_prompt_buf: [MAX_ACTIVE_PROMPT]u32
	n_kkc, p_ok := build_kkc_prompt(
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

	// 1. Ensure KKC prompt KV and final logits are cached.
	st := ensure_kkc_prompt_cached(eng, kkc_prompt_buf[:n_kkc], cancel, r.deadline, r.trace, t_prompt, u32(num_beams))
	if st != .Done {
		return 0, st
	}

	t_dec := time.tick_now() if r.trace != nil else time.Tick{}
	dec_nodes: u32 = 0
	defer if r.trace != nil {
		model.trace_record_pass(
			r.trace,
			string(eng.w.model_name_buf[:eng.w.model_name_len]),
			.GPT2_Beam_Decode,
			time.duration_nanoseconds(time.tick_since(t_dec)),
			0, 0, 0,
			0, dec_nodes, u32(num_beams),
		)
	}

	// 2. Tokenize optional speculative draft surface and pre-reserve trie/batch scratch.
	draft_ids_buf: [256]u32
	draft_offs_buf: [256]i32
	draft_n := 0
	if len(r.draft_surface) > 0 {
		if dn, dok := encode_candidate(&eng.w.tok, r.draft_surface, draft_ids_buf[:], draft_offs_buf[:]); dok && dn > 0 {
			draft_n = dn
		}
	}
	draft_ids := draft_ids_buf[:draft_n]
	max_batch := SPEC_MAX_BATCH_ROWS if draft_n > 0 else num_beams
	needed_trie := num_beams * max_new + max_batch
	if !ensure_trie_capacity(eng, needed_trie) || !ensure_batch_scratch(eng, max_batch) {
		return 0, .Failed
	}
	clear(&eng.trie_nodes)
	clear(&eng.anc_offsets)
	clear(&eng.ancestors)

	state := Beam_Search_State{
		num_beams      = num_beams,
		max_new_tokens = max_new,
	}

	// 3. Step 0: expand from cached prompt logits.
	new_base, new_count, step_ok := beam_expand_step(
		&state, &eng.w.tok, eng.kkc_cache.last_logits[:V], 1, V, &eng.trie_nodes,
	)
	if !step_ok {
		eng.kkc_cache.len = 0
		eng.kkc_cache.last_logits_valid = false
		return 0, .Failed
	}

	// 4. Speculative level-major decode steps 1 .. max_new - 1.
	top_k := beam_top_k_for_width(num_beams)
	topk_buf: [SPEC_MAX_BATCH_ROWS]Beam_TopK_Row
	anc_len_after_level: [SPEC_MAX_LOOKAHEAD]int
	spec_extra := SPEC_MAX_LOOKAHEAD if num_beams <= 1 else 2
	steps_done := 1
	for steps_done < max_new && new_count > 0 {
		if st = check_stop(cancel, r.deadline); st != .Done {
			return 0, st
		}
		batch, bok := build_speculative_draft_batch(&state, &eng.w.tok, draft_ids, new_base, &eng.trie_nodes, spec_extra)
		if !bok {
			return 0, .Failed
		}
		if !ensure_trie_capacity(eng, batch.root_base + batch.batch_len) || !ensure_batch_scratch(eng, batch.batch_len) {
			return 0, .Failed
		}
		if !append_trie_ancestors(eng, batch.root_base) {
			return 0, .Failed
		}
		for d in 0 ..< batch.num_levels {
			last_nid := batch.root_base + batch.level_start[d] + batch.level_count[d] - 1
			anc_len_after_level[d] = eng.anc_offsets[last_nid] + int(eng.trie_nodes[last_nid].depth) + 1
		}
		for b in 0 ..< batch.batch_len {
			nid := batch.root_base + b
			eng.batch_tokens[b] = eng.trie_nodes[nid].token_id
			eng.batch_pos[b] = u32(n_kkc + int(eng.trie_nodes[nid].depth))
		}
		dec_nodes += u32(batch.batch_len)
		st = run_layers_unified(eng, &eng.kkc_cache, 0, batch.batch_len, n_kkc, n_kkc, cancel, r.deadline, batch.root_base)
		if st != .Done {
			return 0, st
		}
		layer_norm_f16(eng.head_norm[:batch.batch_len * C], eng.hidden[:batch.batch_len * C], eng.w.ln_f_w, eng.w.ln_f_b, batch.batch_len, C, cfg.norm_eps)
		linear_matrix(eng.backend, eng.head_norm[:batch.batch_len * C], eng.w.wte_mat, eng.head_logits[:batch.batch_len * V], eng.w_scratch, batch.batch_len, V, C, eng.x64_scratch)

		for b in 0 ..< batch.batch_len {
			tk, tk_ok := compute_beam_topk_row(&eng.w.tok, eng.head_logits[b * V : (b + 1) * V], top_k)
			if !tk_ok {
				return 0, .Failed
			}
			topk_buf[b] = tk
		}

		committed_level: int
		advanced: int
		new_base, new_count, committed_level, advanced, step_ok = verify_speculative_beam_levels(
			&state, &eng.w.tok, &batch, topk_buf[:batch.batch_len], &eng.trie_nodes,
		)
		if !step_ok {
			return 0, .Failed
		}
		committed_nodes := batch.root_base + batch.level_start[committed_level] + batch.level_count[committed_level]
		resize(&eng.anc_offsets, committed_nodes)
		resize(&eng.ancestors, anc_len_after_level[committed_level])
		spec_extra = next_spec_max_extra(num_beams, spec_extra, batch.num_levels, advanced)
		steps_done += advanced
	}

	if st = check_stop(cancel, r.deadline); st != .Done {
		return 0, st
	}
	count, fin_ok := finalize_beam_results(&state, &eng.w.tok, r.reading, out, allocator)
	if !fin_ok {
		return 0, .Failed
	}
	return count, .Done
}

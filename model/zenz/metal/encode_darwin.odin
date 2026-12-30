#+build darwin
package zenz_metal

import "core:math"
import "core:mem"
import "core:sync"
import "core:time"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

import "konbu:model"
import "konbu:model/bpe"
import "konbu:model/zenz"

@(private = "file")
Embed_Params :: struct {
	B, S, H: u32,
}

@(private = "file")
Router_Read_Params :: struct {
	B, S, H: u32,
	eps:     f32,
}

@(private = "file")
Engram_Params :: struct {
	B, H, d0, d1, d2, gw: u32,
	eps:                  f32,
}

@(private = "file")
Rms_Norm_Params :: struct {
	B, H: u32,
	eps:  f32,
}

@(private = "file")
Linear_Params :: struct {
	M, N, K: u32,
}

@(private = "file")
Rope_Store_Params :: struct {
	B, nh, nkv, hd:   u32,
	b_prompt:         u32,
	start_pos:        u32,
	prompt_len:       u32,
	prompt_layer_off: u32,
	trie_layer_off:   u32,
}

@(private = "file")
Attn_Params :: struct {
	B, nh, nkv, hd:   u32,
	b_prompt:         u32,
	start_pos:        u32,
	prompt_len:       u32,
	prompt_layer_off: u32,
	trie_layer_off:   u32,
	scale:            f32,
}

@(private = "file")
Router_Write_Params :: struct {
	B, S, H: u32,
}

@(private = "file")
Moe_Router_Params :: struct {
	B, E, H: u32,
}

@(private = "file")
Moe_Ffn_Params :: struct {
	B, H, I:   u32,
	gate_offs: [8]u32,
	up_offs:   [8]u32,
	down_offs: [8]u32,
}

@(private = "file")
Final_Norm_Params :: struct {
	row_offset: u32,
	B_out:      u32,
	S, H:       u32,
	eps:        f32,
}

@(private = "file")
Summary_Params :: struct {
	B, V:        u32,
	row_base:    u32,
	query_count: u32,
}

@(private = "file")
check_stop :: proc(cancel: ^u32, deadline: time.Tick) -> model.Status {
	if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
		return .Cancelled
	}
	if deadline._nsec != 0 && time.tick_diff(time.tick_now(), deadline) <= 0 {
		return .Deadline
	}
	return .Done
}

@(private = "file")
encode_linear :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	x_buf: ^MTL.Buffer,
	w_off: u64,
	out_buf: ^MTL.Buffer,
	M, N, K: int,
) {
	params := Linear_Params{M = u32(M), N = u32(N), K = u32(K)}
	if M <= 8 {
		enc->setComputePipelineState(eng.pso_linear_narrow)
		enc->setBuffer_offset_atIndex(x_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w_off), 1)
		enc->setBuffer_offset_atIndex(out_buf, 0, 2)
		enc->setBytes_length_atIndex(&params, size_of(params), 3)
		enc->dispatchThreadgroups({NS.UInteger((N + 31) / 32), 1, 1}, {128, 1, 1})
	} else {
		enc->setComputePipelineState(eng.pso_linear_simd)
		enc->setBuffer_offset_atIndex(x_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w_off), 1)
		enc->setBuffer_offset_atIndex(out_buf, 0, 2)
		enc->setBytes_length_atIndex(&params, size_of(params), 3)
		enc->dispatchThreadgroups({NS.UInteger((N + 31) / 32), NS.UInteger((M + 15) / 16), 1}, {128, 1, 1})
	}
}

// encode_transformer_layers encodes all L layers in ONE unified pass over B = b_prompt + n_trie rows.
@(private = "file")
encode_transformer_layers :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	B: int,
	b_prompt: int,
	start_pos: int,
	prompt_len: int,
) {
	cfg := eng.w.config
	H := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	S := int(cfg.num_streams)
	nh := int(cfg.num_heads)
	nkv := int(cfg.num_kv_heads)
	hd := int(cfg.head_dim)
	kv_dim := nkv * hd
	max_seq := int(cfg.max_seq)
	prompt_stride := max_seq * kv_dim
	trie_stride := eng.trie_cap * kv_dim
	scale := 1.0 / math.sqrt(f32(hd))

	// 1. Embed tokens -> residual [B, S*H].
	ep := Embed_Params{B = u32(B), S = u32(S), H = u32(H)}
	enc->setComputePipelineState(eng.pso_embed)
	enc->setBuffer_offset_atIndex(eng.batch_tokens_buf, 0, 0)
	enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.embed_off), 1)
	enc->setBuffer_offset_atIndex(eng.residual_buf, 0, 2)
	enc->setBytes_length_atIndex(&ep, size_of(ep), 3)
	enc->dispatchThreadgroups({NS.UInteger((H + 63) / 64), NS.UInteger(B), 1}, {64, 1, 1})

	// 2. Transformer layers.
	for l in 0 ..< int(cfg.num_layers) {
		lw := &eng.w.layers[l]

		// 2a. Attention stream router read.
		rr := Router_Read_Params{B = u32(B), S = u32(S), H = u32(H), eps = cfg.rms_eps}
		enc->setComputePipelineState(eng.pso_router_read)
		enc->setBuffer_offset_atIndex(eng.residual_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.attn_router_w_off), 1)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.attn_router_b_off), 2)
		enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 3)
		enc->setBuffer_offset_atIndex(eng.write_gates_buf, 0, 4)
		enc->setBytes_length_atIndex(&rr, size_of(rr), 5)
		enc->dispatchThreadgroups({NS.UInteger(B), 1, 1}, {256, 1, 1})

		// 2b. Optional Engram layer.
		if eng.w.engram.enabled && i32(l) == cfg.engram_layer {
			eg := Engram_Params{
				B   = u32(B),
				H   = u32(H),
				d0  = eng.w.engram.dims[0],
				d1  = eng.w.engram.dims[1],
				d2  = eng.w.engram.dims[2],
				gw  = u32(eng.w.engram.gate_width),
				eps = cfg.rms_eps,
			}
			enc->setComputePipelineState(eng.pso_engram)
			enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.batch_engram_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.engram_buf, NS.UInteger(eng.w.engram.table2_off), 2)
			enc->setBuffer_offset_atIndex(eng.engram_buf, NS.UInteger(eng.w.engram.table3_off), 3)
			enc->setBuffer_offset_atIndex(eng.engram_buf, NS.UInteger(eng.w.engram.table4_off), 4)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.engram.value_off), 5)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.engram.query_off), 6)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.engram.key_off), 7)
			enc->setBytes_length_atIndex(&eg, size_of(eg), 8)
			enc->dispatchThreadgroups({NS.UInteger(B), 1, 1}, {256, 1, 1})
		}

		// 2c. Input RMSNorm.
		rn := Rms_Norm_Params{B = u32(B), H = u32(H), eps = cfg.rms_eps}
		enc->setComputePipelineState(eng.pso_rms_norm)
		enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.input_ln_off), 1)
		enc->setBuffer_offset_atIndex(eng.normed_buf, 0, 2)
		enc->setBytes_length_atIndex(&rn, size_of(rn), 3)
		enc->dispatchThreadgroups({NS.UInteger(B), 1, 1}, {256, 1, 1})

		// 2d. Q, K, V projections.
		encode_linear(eng, enc, eng.normed_buf, lw.q_proj_off, eng.attn_q_buf, B, H, H)
		encode_linear(eng, enc, eng.normed_buf, lw.k_proj_off, eng.attn_k_buf, B, kv_dim, H)
		encode_linear(eng, enc, eng.normed_buf, lw.v_proj_off, eng.attn_v_buf, B, kv_dim, H)

		// 2e. RoPE + store K/V into both prompt_k/v and trie_k/v.
		rs := Rope_Store_Params{
			B                = u32(B),
			nh               = u32(nh),
			nkv              = u32(nkv),
			hd               = u32(hd),
			b_prompt         = u32(b_prompt),
			start_pos        = u32(start_pos),
			prompt_len       = u32(prompt_len),
			prompt_layer_off = u32(l * prompt_stride),
			trie_layer_off   = u32(l * trie_stride),
		}
		enc->setComputePipelineState(eng.pso_rope_store)
		enc->setBuffer_offset_atIndex(eng.attn_q_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.attn_k_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.attn_v_buf, 0, 2)
		enc->setBuffer_offset_atIndex(eng.rope_cos_buf, 0, 3)
		enc->setBuffer_offset_atIndex(eng.rope_sin_buf, 0, 4)
		enc->setBuffer_offset_atIndex(eng.prompt_k_buf, 0, 5)
		enc->setBuffer_offset_atIndex(eng.prompt_v_buf, 0, 6)
		enc->setBuffer_offset_atIndex(eng.trie_k_buf, 0, 7)
		enc->setBuffer_offset_atIndex(eng.trie_v_buf, 0, 8)
		enc->setBuffer_offset_atIndex(eng.trie_depths_buf, 0, 9)
		enc->setBytes_length_atIndex(&rs, size_of(rs), 10)
		enc->dispatchThreadgroups({NS.UInteger(B), 1, 1}, {256, 1, 1})

		// 2f. Unified causal + tree GQA attention.
		ap := Attn_Params{
			B                = u32(B),
			nh               = u32(nh),
			nkv              = u32(nkv),
			hd               = u32(hd),
			b_prompt         = u32(b_prompt),
			start_pos        = u32(start_pos),
			prompt_len       = u32(prompt_len),
			prompt_layer_off = u32(l * prompt_stride),
			trie_layer_off   = u32(l * trie_stride),
			scale            = scale,
		}
		enc->setComputePipelineState(eng.pso_attn_gqa)
		enc->setBuffer_offset_atIndex(eng.attn_q_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.prompt_k_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.prompt_v_buf, 0, 2)
		enc->setBuffer_offset_atIndex(eng.trie_k_buf, 0, 3)
		enc->setBuffer_offset_atIndex(eng.trie_v_buf, 0, 4)
		enc->setBuffer_offset_atIndex(eng.trie_ancestors_buf, 0, 5)
		enc->setBuffer_offset_atIndex(eng.trie_anc_offs_buf, 0, 6)
		enc->setBuffer_offset_atIndex(eng.trie_depths_buf, 0, 7)
		enc->setBuffer_offset_atIndex(eng.attn_out_buf, 0, 8)
		enc->setBytes_length_atIndex(&ap, size_of(ap), 9)
		enc->dispatchThreadgroups({NS.UInteger(nh), NS.UInteger(B), 1}, {32, 1, 1})

		// 2g. O projection + stream router write.
		encode_linear(eng, enc, eng.attn_out_buf, lw.o_proj_off, eng.branch_buf, B, H, H)

		rw := Router_Write_Params{B = u32(B), S = u32(S), H = u32(H)}
		enc->setComputePipelineState(eng.pso_router_write)
		enc->setBuffer_offset_atIndex(eng.residual_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.branch_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.write_gates_buf, 0, 2)
		enc->setBytes_length_atIndex(&rw, size_of(rw), 3)
		enc->dispatchThreadgroups({NS.UInteger((H + 63) / 64), NS.UInteger(B), 1}, {64, 1, 1})

		// 2h. FFN stream router read.
		enc->setComputePipelineState(eng.pso_router_read)
		enc->setBuffer_offset_atIndex(eng.residual_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.ffn_router_w_off), 1)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.ffn_router_b_off), 2)
		enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 3)
		enc->setBuffer_offset_atIndex(eng.write_gates_buf, 0, 4)
		enc->setBytes_length_atIndex(&rr, size_of(rr), 5)
		enc->dispatchThreadgroups({NS.UInteger(B), 1, 1}, {256, 1, 1})

		// 2i. Post-attention RMSNorm.
		enc->setComputePipelineState(eng.pso_rms_norm)
		enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.post_attn_ln_off), 1)
		enc->setBuffer_offset_atIndex(eng.normed_buf, 0, 2)
		enc->setBytes_length_atIndex(&rn, size_of(rn), 3)
		enc->dispatchThreadgroups({NS.UInteger(B), 1, 1}, {256, 1, 1})

		// 2j. Dense or MoE FFN.
		if lw.is_moe {
			mr := Moe_Router_Params{B = u32(B), E = cfg.num_experts, H = u32(H)}
			enc->setComputePipelineState(eng.pso_moe_router)
			enc->setBuffer_offset_atIndex(eng.normed_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.moe_router_off), 1)
			enc->setBuffer_offset_atIndex(eng.moe_routes_buf, 0, 2)
			enc->setBytes_length_atIndex(&mr, size_of(mr), 3)
			enc->dispatchThreadgroups({NS.UInteger(B), 1, 1}, {256, 1, 1})

			mf := Moe_Ffn_Params{B = u32(B), H = u32(H), I = u32(I)}
			for e in 0 ..< int(cfg.num_experts) {
				mf.gate_offs[e] = u32(lw.experts[e].gate_off / 2)
				mf.up_offs[e] = u32(lw.experts[e].up_off / 2)
				mf.down_offs[e] = u32(lw.experts[e].down_off / 2)
			}
			enc->setComputePipelineState(eng.pso_moe_gate_up)
			enc->setBuffer_offset_atIndex(eng.normed_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.moe_routes_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.ffn_gate_buf, 0, 3)
			enc->setBytes_length_atIndex(&mf, size_of(mf), 4)
			enc->dispatchThreadgroups({NS.UInteger((I + 3) / 4), NS.UInteger(B), 1}, {32, 4, 1})

			enc->setComputePipelineState(eng.pso_moe_down)
			enc->setBuffer_offset_atIndex(eng.ffn_gate_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.moe_routes_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.branch_buf, 0, 3)
			enc->setBytes_length_atIndex(&mf, size_of(mf), 4)
			enc->dispatchThreadgroups({NS.UInteger((H + 3) / 4), NS.UInteger(B), 1}, {32, 4, 1})
		} else {
			encode_linear(eng, enc, eng.normed_buf, lw.gate_proj_off, eng.ffn_gate_buf, B, I, H)
			encode_linear(eng, enc, eng.normed_buf, lw.up_proj_off, eng.ffn_up_buf, B, I, H)
			tot := u32(B * I)
			enc->setComputePipelineState(eng.pso_swiglu)
			enc->setBuffer_offset_atIndex(eng.ffn_gate_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.ffn_up_buf, 0, 1)
			enc->setBytes_length_atIndex(&tot, size_of(tot), 2)
			enc->dispatchThreadgroups({NS.UInteger((int(tot) + 255) / 256), 1, 1}, {256, 1, 1})
			encode_linear(eng, enc, eng.ffn_gate_buf, lw.down_proj_off, eng.branch_buf, B, H, I)
		}

		// 2k. FFN stream router write.
		enc->setComputePipelineState(eng.pso_router_write)
		enc->setBuffer_offset_atIndex(eng.residual_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.branch_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.write_gates_buf, 0, 2)
		enc->setBytes_length_atIndex(&rw, size_of(rw), 3)
		enc->dispatchThreadgroups({NS.UInteger((H + 63) / 64), NS.UInteger(B), 1}, {64, 1, 1})
	}
}

@(private = "file")
encode_final_head :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	row_offset: int,
	B_out: int,
	logits_out_buf: ^MTL.Buffer,
) {
	cfg := eng.w.config
	H := int(cfg.hidden_size)
	S := int(cfg.num_streams)
	V := int(cfg.vocab_size)

	fn := Final_Norm_Params{
		row_offset = u32(row_offset),
		B_out      = u32(B_out),
		S          = u32(S),
		H          = u32(H),
		eps        = cfg.rms_eps,
	}
	enc->setComputePipelineState(eng.pso_final_norm)
	enc->setBuffer_offset_atIndex(eng.residual_buf, 0, 0)
	enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.norm_off), 1)
	enc->setBuffer_offset_atIndex(eng.head_norm_buf, 0, 2)
	enc->setBytes_length_atIndex(&fn, size_of(fn), 3)
	enc->dispatchThreadgroups({NS.UInteger(B_out), 1, 1}, {256, 1, 1})

	encode_linear(eng, enc, eng.head_norm_buf, eng.w.embed_off, logits_out_buf, B_out, V, H)
}

@(private = "file")
prepare_prompt_inputs :: proc(eng: ^Metal_Engine, tokens: []u32, start_pos: int) {
	cfg := eng.w.config
	B := len(tokens) - start_pos
	p_toks := mem.slice_ptr((^u32)(eng.batch_tokens_buf->contents()), eng.batch_cap)
	for b in 0 ..< B {
		p_toks[b] = tokens[start_pos + b]
	}
	if eng.w.engram.enabled {
		masks := [3]u32{cfg.engram_sizes[0] - 1, cfg.engram_sizes[1] - 1, cfg.engram_sizes[2] - 1}
		p_eng := mem.slice_ptr((^u32)(eng.batch_engram_buf->contents()), eng.batch_cap * 3)
		for b in 0 ..< B {
			pos := start_pos + b
			hist: [7]u32
			for lag in 0 ..< 7 {
				if pos - lag >= 0 {
					hist[lag] = tokens[pos - lag]
				} else {
					hist[lag] = cfg.vocab_size
				}
			}
			sl := zenz.compute_engram_slots(hist, masks)
			p_eng[b * 3 + 0] = sl[0]
			p_eng[b * 3 + 1] = sl[1]
			p_eng[b * 3 + 2] = sl[2]
		}
	}
}

// forward_raw_tokens evaluates a raw token sequence (optionally reusing the prompt KV cache)
// in at most 1 command buffer and copies the final token's logits to out_logits[:vocab_size].
forward_raw_tokens :: proc(h: model.Handle, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	if h == nil {
		return false
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return zenz.forward_raw_tokens((^zenz.Engine)(eng.fallback_cpu), tokens, reuse_cache, out_logits)
	}
	cfg := eng.w.config
	if len(tokens) == 0 || len(tokens) > int(cfg.max_seq) {
		return false
	}
	V := int(cfg.vocab_size)
	if len(out_logits) < V {
		return false
	}
	for t in tokens {
		if t >= cfg.vocab_size {
			return false
		}
	}

	lcp := 0
	if reuse_cache {
		lim := min(eng.cached_prompt_len, len(tokens))
		for lcp < lim && eng.cached_prompt_tokens[lcp] == tokens[lcp] {
			lcp += 1
		}
	}

	cached_logits := mem.slice_ptr((^f32)(eng.cached_last_logits_buf->contents()), V)
	if reuse_cache && lcp == len(tokens) && lcp == eng.cached_prompt_len {
		eng.last_request_cbs = 0
		copy(out_logits[:V], cached_logits)
		return true
	}

	start_pos := lcp
	if start_pos == len(tokens) {
		start_pos = len(tokens) - 1
	}
	B := len(tokens) - start_pos
	if !ensure_batch_buffers(eng, B) {
		return false
	}
	prepare_prompt_inputs(eng, tokens, start_pos)

	NS.scoped_autoreleasepool()
	cb := eng.queue->commandBufferWithUnretainedReferences()
	if cb == nil {
		return false
	}
	enc := cb->computeCommandEncoder()
	if enc == nil {
		return false
	}
	encode_transformer_layers(eng, enc, B, B, start_pos, len(tokens))
	encode_final_head(eng, enc, B - 1, 1, eng.cached_last_logits_buf)
	enc->endEncoding()

	sync.atomic_add_explicit(&eng.command_buffers_submitted, 1, .Acq_Rel)
	eng.last_request_cbs = 1
	cb->commit()
	cb->waitUntilCompleted()
	if cb->status() != .Completed {
		eng.cached_prompt_len = 0
		return false
	}
	gpu_s := cb->GPUEndTime() - cb->GPUStartTime()
	if gpu_s > 0 {
		sync.atomic_add_explicit(&eng.total_gpu_ns, u64(gpu_s * 1e9), .Acq_Rel)
	}

	copy(eng.cached_prompt_tokens[:len(tokens)], tokens)
	eng.cached_prompt_len = len(tokens)
	copy(out_logits[:V], cached_logits)
	return true
}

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

// score_handle scores up to MAX_CANDIDATES candidates in ONE single 8-layer forward pass
// inside 1 Metal command buffer (unified prompt prefill + flat tree attention over the
@(private)
fits_handle :: proc(h: model.Handle, r: model.Request) -> bool {
	if h == nil {
		return false
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return zenz.accelerate_adapter().fits(eng.fallback_cpu, r)
	}
	return zenz.request_fits(&eng.w.tok, int(eng.w.config.max_seq), r)
}

// entire candidate trie), reusing cached prompt KV state between keys.
@(private)
score_handle :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	if h == nil || len(r.candidates) > model.MAX_CANDIDATES || len(out) < len(r.candidates) {
		return .Failed
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return zenz.accelerate_adapter().score(eng.fallback_cpu, r, cancel, out)
	}
	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}
	if len(r.candidates) == 0 {
		eng.last_request_cbs = 0
		return .Done
	}

	poke_keep_awake(eng)

	cfg := eng.w.config
	max_seq := int(cfg.max_seq)
	V := int(cfg.vocab_size)
	eos_id := eng.w.tok.hdr.eos_id

	// 1. Tokenize all candidates.
	cands: [model.MAX_CANDIDATES]zenz.Candidate_Tokens
	n_cands := len(r.candidates)
	max_cand_tokens := 0
	for i in 0 ..< n_cands {
		n, ok := zenz.encode_candidate(&eng.w.tok, r.candidates[i], cands[i].ids[:], cands[i].byte_offs[:])
		if !ok {
			return .Failed
		}
		cands[i].count = n
		if n > max_cand_tokens {
			max_cand_tokens = n
		}
	}

	// 2. Build prompt tokens within the token budget.
	prompt_buf: [1024]u32
	n_prompt, p_ok := zenz.build_prompt_tokens(
		&eng.w.tok, r.left, r.right, r.reading, max_cand_tokens, max_seq, prompt_buf[:],
	)
	if !p_ok || n_prompt == 0 {
		return .Failed
	}
	prompt_tokens := prompt_buf[:n_prompt]

	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}

	// 3. Determine prompt prefix reuse.
	lcp := 0
	lim := min(eng.cached_prompt_len, n_prompt)
	for lcp < lim && eng.cached_prompt_tokens[lcp] == prompt_tokens[lcp] {
		lcp += 1
	}
	need_prompt := !(lcp == n_prompt && lcp == eng.cached_prompt_len)
	start_pos := lcp
	if need_prompt && start_pos == n_prompt {
		start_pos = n_prompt - 1
	}
	B_prompt := (n_prompt - start_pos) if need_prompt else 0

	// 4. Build candidate token trie and prepare unified flat batch B = B_prompt + n_nodes.
	_ = zenz.build_candidate_trie(cands[:n_cands], &eng.trie_nodes)
	n_nodes := len(eng.trie_nodes)
	B_total := B_prompt + n_nodes

	if B_total > 0 && !ensure_batch_buffers(eng, B_total) {
		return .Failed
	}
	if n_nodes > 0 && !ensure_trie_buffers(eng, n_nodes) {
		return .Failed
	}

	total_anc := 0
	total_queries := 0
	for ni in 0 ..< n_nodes {
		total_anc += int(eng.trie_nodes[ni].depth) + 1
	}
	for ci in 0 ..< n_cands {
		total_queries += cands[ci].count
	}
	if total_anc > 0 && !ensure_ancestors_buffer(eng, total_anc) {
		return .Failed
	}
	if total_queries > 0 && !ensure_gather_buffers(eng, total_queries) {
		return .Failed
	}

	if need_prompt {
		prepare_prompt_inputs(eng, prompt_tokens, start_pos)
	}

	// Populate flat trie tokens, depths, ancestor chains, engram slots, and gather queries.
	b_toks := mem.slice_ptr((^u32)(eng.batch_tokens_buf->contents()), eng.batch_cap)
	b_eng := mem.slice_ptr((^u32)(eng.batch_engram_buf->contents()), eng.batch_cap * 3)
	t_depths := mem.slice_ptr((^u32)(eng.trie_depths_buf->contents()), max(1, eng.trie_cap))
	t_aoffs := mem.slice_ptr((^u32)(eng.trie_anc_offs_buf->contents()), max(1, eng.trie_cap))
	t_anc := mem.slice_ptr((^u32)(eng.trie_ancestors_buf->contents()), max(1, eng.trie_anc_cap))
	g_queries := mem.slice_ptr((^Gather_Query)(eng.gather_queries_buf->contents()), max(1, eng.gather_queries_cap))

	masks := [3]u32{cfg.engram_sizes[0] - 1, cfg.engram_sizes[1] - 1, cfg.engram_sizes[2] - 1}
	anc_cursor := 0
	for ni in 0 ..< n_nodes {
		row := B_prompt + ni
		depth := int(eng.trie_nodes[ni].depth)
		anc_len := depth + 1
		b_toks[row] = eng.trie_nodes[ni].token_id
		t_depths[ni] = u32(depth)
		t_aoffs[ni] = u32(anc_cursor)

		cur := i32(ni)
		for j := depth; j >= 0; j -= 1 {
			t_anc[anc_cursor + j] = u32(cur)
			cur = eng.trie_nodes[cur].parent
		}
		if eng.w.engram.enabled {
			hist: [7]u32
			for lag in 0 ..< 7 {
				if lag <= depth {
					anc_nid := t_anc[anc_cursor + (depth - lag)]
					hist[lag] = eng.trie_nodes[anc_nid].token_id
				} else {
					p_idx := n_prompt - (lag - depth)
					if p_idx >= 0 {
						hist[lag] = prompt_tokens[p_idx]
					} else {
						hist[lag] = cfg.vocab_size
					}
				}
			}
			sl := zenz.compute_engram_slots(hist, masks)
			b_eng[row * 3 + 0] = sl[0]
			b_eng[row * 3 + 1] = sl[1]
			b_eng[row * 3 + 2] = sl[2]
		}
		anc_cursor += anc_len
	}

	cand_q_base: [model.MAX_CANDIDATES]int
	query_cursor := 0
	for ci in 0 ..< n_cands {
		cand_q_base[ci] = query_cursor
		for depth in 0 ..< cands[ci].count {
			nid := u32(cands[ci].node_ids[depth])
			next_tid := cands[ci].ids[depth + 1] if (depth + 1 < cands[ci].count) else eos_id
			g_queries[query_cursor] = Gather_Query{
				row_b    = nid,
				token_id = next_tid,
				out_idx  = u32(query_cursor),
			}
			query_cursor += 1
		}
	}

	// 5. Encode ONE single 8-layer forward pass + ONE head GEMM inside 1 command buffer!
	if B_total > 0 {
		if st := check_stop(cancel, r.deadline); st != .Done {
			eng.last_request_cbs = 0
			return st
		}
		NS.scoped_autoreleasepool()
		cb := eng.queue->commandBufferWithUnretainedReferences()
		if cb == nil {
			return .Failed
		}
		enc := cb->computeCommandEncoder()
		if enc == nil {
			return .Failed
		}

		encode_transformer_layers(eng, enc, B_total, B_prompt, start_pos, n_prompt)

		// Head runs on row B_prompt-1 (if need_prompt) plus all n_nodes trie rows in ONE batch!
		head_row_off := (B_prompt - 1) if need_prompt else 0
		head_b_out := (1 if need_prompt else 0) + n_nodes
		head_out_buf := eng.cached_last_logits_buf if (need_prompt && n_nodes == 0) else eng.level_logits_buf
		encode_final_head(eng, enc, head_row_off, head_b_out, head_out_buf)

		if n_nodes > 0 {
			sm := Summary_Params{
				B           = u32(n_nodes),
				V           = u32(V),
				row_base    = 1 if need_prompt else 0,
				query_count = u32(query_cursor),
			}
			enc->setComputePipelineState(eng.pso_logits_summary)
			enc->setBuffer_offset_atIndex(eng.level_logits_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.trie_summaries_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.gather_queries_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.gather_out_buf, 0, 3)
			enc->setBytes_length_atIndex(&sm, size_of(sm), 4)
			enc->dispatchThreadgroups({NS.UInteger(n_nodes), 1, 1}, {256, 1, 1})
		}

		enc->endEncoding()
		if st := check_stop(cancel, r.deadline); st != .Done {
			eng.last_request_cbs = 0
			return st
		}

		sync.atomic_add_explicit(&eng.command_buffers_submitted, 1, .Acq_Rel)
		eng.last_request_cbs = 1
		cb->commit()
		cb->waitUntilCompleted()
		if cb->status() != .Completed {
			eng.cached_prompt_len = 0
			return .Failed
		}
		gpu_s := cb->GPUEndTime() - cb->GPUStartTime()
		if gpu_s > 0 {
			sync.atomic_add_explicit(&eng.total_gpu_ns, u64(gpu_s * 1e9), .Acq_Rel)
		}

		if need_prompt {
			if n_nodes > 0 {
				dst_c := mem.slice_ptr((^f32)(eng.cached_last_logits_buf->contents()), V)
				src_c := mem.slice_ptr((^f32)(eng.level_logits_buf->contents()), V)
				copy(dst_c, src_c)
			}
			copy(eng.cached_prompt_tokens[:n_prompt], prompt_tokens)
			eng.cached_prompt_len = n_prompt
		}
		if eng.on_gpu_complete != nil {
			eng.on_gpu_complete(eng.on_gpu_complete_data)
		}
		if st := check_stop(cancel, r.deadline); st != .Done {
			return st
		}
	} else {
		eng.last_request_cbs = 0
	}

	// 6. Assemble candidate scores and divergence offsets from shared output buffers.
	cached_logits := mem.slice_ptr((^f32)(eng.cached_last_logits_buf->contents()), V)
	prompt_argmax, prompt_lse := zenz.logits_summary(cached_logits)
	summaries := mem.slice_ptr((^Logit_Summary)(eng.trie_summaries_buf->contents()), max(1, eng.trie_cap))
	g_out := mem.slice_ptr((^f32)(eng.gather_out_buf->contents()), max(1, eng.gather_queries_cap))

	for ci in 0 ..< n_cands {
		out[ci] = model.Score{
			log_prob   = 0,
			diverge_at = -1,
		}
		if cands[ci].count == 0 {
			out[ci].log_prob = min(f32(0), cached_logits[eos_id] - prompt_lse)
			record_divergence(&out[ci], &eng.w.tok, prompt_argmax, eos_id, 0)
			continue
		}
		t0 := cands[ci].ids[0]
		out[ci].log_prob = min(f32(0), cached_logits[t0] - prompt_lse)
		record_divergence(&out[ci], &eng.w.tok, prompt_argmax, t0, cands[ci].byte_offs[0])

		for depth in 0 ..< cands[ci].count {
			nid := int(cands[ci].node_ids[depth])
			sm := summaries[nid]
			step_logit := g_out[cand_q_base[ci] + depth]
			out[ci].log_prob += min(f32(0), step_logit - sm.lse)
			if depth + 1 < cands[ci].count {
				next_tid := cands[ci].ids[depth + 1]
				record_divergence(&out[ci], &eng.w.tok, sm.argmax_id, next_tid, cands[ci].byte_offs[depth + 1])
			} else {
				record_divergence(&out[ci], &eng.w.tok, sm.argmax_id, eos_id, i32(len(r.candidates[ci])))
			}
		}
	}

	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}
	return .Done
}

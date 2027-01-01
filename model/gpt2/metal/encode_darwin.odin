#+build darwin
package gpt2_metal

// Metal compute kernel encoders, raw-token parity forward, and KKC + Self-LM scoring.

import "core:math"
import "core:mem"
import "core:sync"
import "core:time"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

import "konbu:model"
import "konbu:model/bpe"
import "konbu:model/gpt2"

@(private = "file")
Embed_Pos_Params :: struct {
	B, C: u32,
}

@(private = "file")
Layer_Norm_Params :: struct {
	row_offset, B, C: u32,
	eps:              f32,
}

@(private = "file")
Linear_Params :: struct {
	M, N, K:  u32,
	epilogue: u32,
}

@(private = "file")
Qkv_Store_Params :: struct {
	B, nh, hd:              u32,
	b_prompt:               u32,
	start_pos:              u32,
	prompt_cap:             u32,
	trie_cap:               u32,
	prompt_layer_off:       u32,
	prompt_scale_layer_off: u32,
	trie_layer_off:         u32,
	trie_scale_layer_off:   u32,
	trie_node_offset:       u32,
}

@(private = "file")
Attn_Params :: struct {
	B, nh, hd:              u32,
	b_prompt:               u32,
	start_pos:              u32,
	prompt_len:             u32,
	prompt_cap:             u32,
	trie_cap:               u32,
	prompt_layer_off:       u32,
	prompt_scale_layer_off: u32,
	trie_layer_off:         u32,
	trie_scale_layer_off:   u32,
	trie_node_offset:       u32,
	scale:                  f32,
}

@(private = "file")
Summary_Params :: struct {
	B, V, row_base, summary_base, query_start, query_count: u32,
}

@(private)
Beam_TopK_Params :: struct {
	B, V, top_k, unk_id, pad_id, bos_id: u32,
}

@(private)
check_stop :: proc(cancel: ^u32, deadline: time.Tick) -> model.Status {
	if cancel != nil && sync.atomic_load_explicit(cancel, .Acquire) != 0 {
		return .Cancelled
	}
	if deadline._nsec != 0 && time.tick_diff(time.tick_now(), deadline) <= 0 {
		return .Deadline
	}
	return .Done
}

@(private)
consume_gpu_error_injection :: proc(eng: ^Metal_Engine) -> bool {
	if eng.inject_gpu_error_once {
		eng.inject_gpu_error_once = false
		return true
	}
	return false
}

@(private = "file")
encode_linear :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	x_buf: ^MTL.Buffer,
	w_off: u64,
	out_buf: ^MTL.Buffer,
	M, N, K: int,
	epilogue := u32(0),
	ep_bias_off := u64(0),
	x_off := u64(0),
	out_off := u64(0),
) {
	params := Linear_Params{M = u32(M), N = u32(N), K = u32(K), epilogue = epilogue}
	if M <= 8 {
		enc->setComputePipelineState(eng.pso_linear_narrow)
		enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w_off), 1)
		enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 3)
		enc->setBytes_length_atIndex(&params, size_of(params), 4)
		enc->dispatchThreadgroups({NS.UInteger((N + 63) / 64), 1, 1}, {128, 1, 1})
	} else if M <= 16 {
		enc->setComputePipelineState(eng.pso_linear_m16)
		enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w_off), 1)
		enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 3)
		enc->setBytes_length_atIndex(&params, size_of(params), 4)
		enc->dispatchThreadgroups({NS.UInteger((N + 63) / 64), NS.UInteger((M + 15) / 16), 1}, {128, 1, 1})
	} else if M <= 32 {
		enc->setComputePipelineState(eng.pso_linear_simd)
		enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w_off), 1)
		enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 3)
		enc->setBytes_length_atIndex(&params, size_of(params), 4)
		enc->dispatchThreadgroups({NS.UInteger((N + 63) / 64), NS.UInteger((M + 31) / 32), 1}, {128, 1, 1})
	} else {
		enc->setComputePipelineState(eng.pso_linear_simd_m64)
		enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w_off), 1)
		enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 3)
		enc->setBytes_length_atIndex(&params, size_of(params), 4)
		enc->dispatchThreadgroups({NS.UInteger((N + 63) / 64), NS.UInteger((M + 63) / 64), 1}, {128, 1, 1})
	}
}

@(private = "file")
encode_linear_matrix :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	x_buf: ^MTL.Buffer,
	w: gpt2.Matrix_Weight,
	out_buf: ^MTL.Buffer,
	M, N, K: int,
	epilogue := u32(0),
	ep_bias_off := u64(0),
	x_off := u64(0),
	out_off := u64(0),
) {
	switch w.dtype {
	case .F16:
		encode_linear(eng, enc, x_buf, w.f16_off, out_buf, M, N, K, epilogue, ep_bias_off, x_off, out_off)
	case .Q8_G64:
		params := Linear_Params{M = u32(M), N = u32(N), K = u32(K), epilogue = epilogue}
		if M <= 8 {
			enc->setComputePipelineState(eng.pso_linear_narrow_q8)
			enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.q8_off), 1)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.scales_off), 2)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.biases_off), 3)
			enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 4)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 5)
			enc->setBytes_length_atIndex(&params, size_of(params), 6)
			enc->dispatchThreadgroups({NS.UInteger((N + 7) / 8), 1, 1}, {128, 1, 1})
		} else if M <= 16 {
			enc->setComputePipelineState(eng.pso_linear_m16_q8)
			enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.q8_off), 1)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.scales_off), 2)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.biases_off), 3)
			enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 4)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 5)
			enc->setBytes_length_atIndex(&params, size_of(params), 6)
			enc->dispatchThreadgroups({NS.UInteger((N + 63) / 64), NS.UInteger((M + 15) / 16), 1}, {128, 1, 1})
		} else if M <= 32 {
			enc->setComputePipelineState(eng.pso_linear_simd_q8)
			enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.q8_off), 1)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.scales_off), 2)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.biases_off), 3)
			enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 4)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 5)
			enc->setBytes_length_atIndex(&params, size_of(params), 6)
			enc->dispatchThreadgroups({NS.UInteger((N + 63) / 64), NS.UInteger((M + 31) / 32), 1}, {128, 1, 1})
		} else {
			enc->setComputePipelineState(eng.pso_linear_simd_m64_q8)
			enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.q8_off), 1)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.scales_off), 2)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.biases_off), 3)
			enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 4)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 5)
			enc->setBytes_length_atIndex(&params, size_of(params), 6)
			enc->dispatchThreadgroups({NS.UInteger((N + 63) / 64), NS.UInteger((M + 63) / 64), 1}, {128, 1, 1})
		}
	case .Q6_G64:
		params := Linear_Params{M = u32(M), N = u32(N), K = u32(K), epilogue = epilogue}
		if M <= 8 {
			enc->setComputePipelineState(eng.pso_linear_narrow_q6)
			enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.q6_off), 1)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.scales_off), 2)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.biases_off), 3)
			enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 4)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 5)
			enc->setBytes_length_atIndex(&params, size_of(params), 6)
			enc->dispatchThreadgroups({NS.UInteger((N + 7) / 8), 1, 1}, {128, 1, 1})
		} else if M <= 16 {
			enc->setComputePipelineState(eng.pso_linear_m16_q6)
			enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.q6_off), 1)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.scales_off), 2)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.biases_off), 3)
			enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 4)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 5)
			enc->setBytes_length_atIndex(&params, size_of(params), 6)
			enc->dispatchThreadgroups({NS.UInteger((N + 63) / 64), NS.UInteger((M + 15) / 16), 1}, {128, 1, 1})
		} else if M <= 32 {
			enc->setComputePipelineState(eng.pso_linear_simd_q6)
			enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.q6_off), 1)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.scales_off), 2)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.biases_off), 3)
			enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 4)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 5)
			enc->setBytes_length_atIndex(&params, size_of(params), 6)
			enc->dispatchThreadgroups({NS.UInteger((N + 63) / 64), NS.UInteger((M + 31) / 32), 1}, {128, 1, 1})
		} else {
			enc->setComputePipelineState(eng.pso_linear_simd_m64_q6)
			enc->setBuffer_offset_atIndex(x_buf, NS.UInteger(x_off), 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.q6_off), 1)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.scales_off), 2)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w.biases_off), 3)
			enc->setBuffer_offset_atIndex(out_buf, NS.UInteger(out_off), 4)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(ep_bias_off), 5)
			enc->setBytes_length_atIndex(&params, size_of(params), 6)
			enc->dispatchThreadgroups({NS.UInteger((N + 63) / 64), NS.UInteger((M + 63) / 64), 1}, {128, 1, 1})
		}
	}
}

@(private = "file")
encode_layer_norm :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	x_buf: ^MTL.Buffer,
	w_off, b_off: u64,
	out_buf: ^MTL.Buffer,
	row_offset, B, C: int,
	eps: f32,
) {
	ln := Layer_Norm_Params{row_offset = u32(row_offset), B = u32(B), C = u32(C), eps = eps}
	enc->setComputePipelineState(eng.pso_layer_norm)
	enc->setBuffer_offset_atIndex(x_buf, 0, 0)
	enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(w_off), 1)
	enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(b_off), 2)
	enc->setBuffer_offset_atIndex(out_buf, 0, 3)
	enc->setBytes_length_atIndex(&ln, size_of(ln), 4)
	enc->dispatchThreadgroups({NS.UInteger(B), 1, 1}, {256, 1, 1})
}

@(private)
encode_gpt2_layers :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	cache: ^Metal_Prompt_Cache,
	B_total: int,
	b_prompt: int,
	start_pos: int,
	prompt_len: int,
	trie_node_offset := 0,
	single_layer_trie := false,
) {
	if B_total == 0 {
		return
	}
	cfg := eng.w.config
	nl := int(cfg.num_layers)
	C := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	nh := int(cfg.num_heads)
	hd := int(cfg.head_dim)
	prompt_stride := cache.cap * C
	trie_stride := eng.trie_kv_cap * C
	prompt_scale_stride := cache.cap * nh
	trie_scale_stride := eng.trie_kv_cap * nh
	eff_trie_cap := (eng.trie_kv_cap * nl) if single_layer_trie else eng.trie_kv_cap
	scale := f32(1.0 / math.sqrt(f64(hd)))

	// 1. Token + positional embedding -> hidden [B_total, C].
	ep := Embed_Pos_Params{B = u32(B_total), C = u32(C)}
	switch eng.w.wte_mat.dtype {
	case .F16:
		enc->setComputePipelineState(eng.pso_embed_pos)
		enc->setBuffer_offset_atIndex(eng.batch_tokens_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.batch_pos_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.f16_off), 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wpe_off), 3)
		enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 4)
		enc->setBytes_length_atIndex(&ep, size_of(ep), 5)
	case .Q8_G64:
		enc->setComputePipelineState(eng.pso_embed_pos_q8)
		enc->setBuffer_offset_atIndex(eng.batch_tokens_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.batch_pos_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.q8_off), 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.scales_off), 3)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.biases_off), 4)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wpe_off), 5)
		enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 6)
		enc->setBytes_length_atIndex(&ep, size_of(ep), 7)
	case .Q6_G64:
		enc->setComputePipelineState(eng.pso_embed_pos_q6)
		enc->setBuffer_offset_atIndex(eng.batch_tokens_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.batch_pos_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.q6_off), 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.scales_off), 3)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.biases_off), 4)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wpe_off), 5)
		enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 6)
		enc->setBytes_length_atIndex(&ep, size_of(ep), 7)
	}
	enc->dispatchThreadgroups({NS.UInteger((C + 63) / 64), NS.UInteger(B_total), 1}, {64, 1, 1})

	// 2. Transformer layers.
	for l in 0 ..< nl {
		lw := &eng.w.layers[l]
		p_off := u32(l * prompt_stride)
		ps_off := u32(l * prompt_scale_stride)
		t_off := u32(0) if single_layer_trie else u32(l * trie_stride)
		ts_off := u32(0) if single_layer_trie else u32(l * trie_scale_stride)

		// 2a. Pre-attention LayerNorm + fused QKV projection (qkv at scratch_buf offset 0).
		encode_layer_norm(eng, enc, eng.hidden_buf, lw.ln1_w_off, lw.ln1_b_off, eng.normed_buf, 0, B_total, C, cfg.norm_eps)
		encode_linear_matrix(eng, enc, eng.normed_buf, lw.c_attn_w, eng.scratch_buf, B_total, 3 * C, C)

		// 2b. Add c_attn bias and store per-head 16-bit U16 K/V + head-major scales into prompt and trie KV caches.
		qp := Qkv_Store_Params{
			B                      = u32(B_total),
			nh                     = u32(nh),
			hd                     = u32(hd),
			b_prompt               = u32(b_prompt),
			start_pos              = u32(start_pos),
			prompt_cap             = u32(cache.cap),
			trie_cap               = u32(eff_trie_cap),
			prompt_layer_off       = p_off,
			prompt_scale_layer_off = ps_off,
			trie_layer_off         = t_off,
			trie_scale_layer_off   = ts_off,
			trie_node_offset       = u32(trie_node_offset),
		}
		enc->setComputePipelineState(eng.pso_store_qkv)
		enc->setBuffer_offset_atIndex(eng.scratch_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.c_attn_b_off), 1)
		enc->setBuffer_offset_atIndex(cache.k_buf, 0, 2)
		enc->setBuffer_offset_atIndex(cache.v_buf, 0, 3)
		enc->setBuffer_offset_atIndex(cache.kv_scales_buf, 0, 4)
		enc->setBuffer_offset_atIndex(eng.trie_k_buf, 0, 5)
		enc->setBuffer_offset_atIndex(eng.trie_v_buf, 0, 6)
		enc->setBuffer_offset_atIndex(eng.trie_kv_scales_buf, 0, 7)
		enc->setBytes_length_atIndex(&qp, size_of(qp), 8)
		enc->dispatchThreadgroups({NS.UInteger(nh), NS.UInteger(B_total), 1}, {32, 1, 1})

		// 2c. Unified causal/tree MHA (reads qkv from scratch_buf, writes disjoint normed_buf).
		ap := Attn_Params{
			B                      = u32(B_total),
			nh                     = u32(nh),
			hd                     = u32(hd),
			b_prompt               = u32(b_prompt),
			start_pos              = u32(start_pos),
			prompt_len             = u32(prompt_len),
			prompt_cap             = u32(cache.cap),
			trie_cap               = u32(eff_trie_cap),
			prompt_layer_off       = p_off,
			prompt_scale_layer_off = ps_off,
			trie_layer_off         = t_off,
			trie_scale_layer_off   = ts_off,
			trie_node_offset       = u32(trie_node_offset),
			scale                  = scale,
		}
		enc->setComputePipelineState(eng.pso_attention)
		enc->setBuffer_offset_atIndex(eng.scratch_buf, 0, 0)
		enc->setBuffer_offset_atIndex(cache.k_buf, 0, 1)
		enc->setBuffer_offset_atIndex(cache.v_buf, 0, 2)
		enc->setBuffer_offset_atIndex(cache.kv_scales_buf, 0, 3)
		enc->setBuffer_offset_atIndex(eng.trie_k_buf, 0, 4)
		enc->setBuffer_offset_atIndex(eng.trie_v_buf, 0, 5)
		enc->setBuffer_offset_atIndex(eng.trie_kv_scales_buf, 0, 6)
		enc->setBuffer_offset_atIndex(eng.trie_ancestors_buf, 0, 7)
		enc->setBuffer_offset_atIndex(eng.trie_anc_offs_buf, 0, 8)
		enc->setBuffer_offset_atIndex(eng.trie_depths_buf, 0, 9)
		enc->setBuffer_offset_atIndex(eng.normed_buf, 0, 10)
		enc->setBytes_length_atIndex(&ap, size_of(ap), 11)
		enc->dispatchThreadgroups({NS.UInteger(nh), NS.UInteger(B_total), 1}, {32, 1, 1})

		// 2d. Fused output projection + bias + residual into hidden_buf.
		encode_linear_matrix(eng, enc, eng.normed_buf, lw.c_proj_w, eng.hidden_buf, B_total, C, C, 1, lw.c_proj_b_off)

		// 2e. Pre-MLP LayerNorm + fused MLP (ffn_inner aliases scratch_buf at offset 0).
		encode_layer_norm(eng, enc, eng.hidden_buf, lw.ln2_w_off, lw.ln2_b_off, eng.normed_buf, 0, B_total, C, cfg.norm_eps)
		encode_linear_matrix(eng, enc, eng.normed_buf, lw.mlp_fc_w, eng.scratch_buf, B_total, I, C, 2, lw.mlp_fc_b_off)
		encode_linear_matrix(eng, enc, eng.scratch_buf, lw.mlp_proj_w, eng.hidden_buf, B_total, C, I, 1, lw.mlp_proj_b_off)
	}
}

@(private)
tokens_equal :: proc(a, b: []u32) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private)
lm_logits_matches :: proc(eng: ^Metal_Engine, prompt: []u32) -> bool {
	return eng.lm_logits_valid && eng.lm_logits_len == len(prompt) &&
		tokens_equal(eng.lm_logits_tokens[:eng.lm_logits_len], prompt)
}

@(private)
set_lm_logits :: proc(eng: ^Metal_Engine, prompt: []u32) {
	if len(prompt) > len(eng.lm_logits_tokens) {
		eng.lm_logits_len = 0
		eng.lm_logits_valid = false
		return
	}
	copy(eng.lm_logits_tokens[:len(prompt)], prompt)
	eng.lm_logits_len = len(prompt)
	eng.lm_logits_valid = true
}

@(private)
invalidate_lm_logits :: proc(eng: ^Metal_Engine) {
	eng.lm_logits_len = 0
	eng.lm_logits_valid = false
}

// Maximum combined batch rows (KKC + Self-LM) and Self-LM trie nodes for fused
// single-weight-read scoring when lexical right context is absent (so wide candidate
// tries without right context still benefit from KKC-margin pruning).
// Keeping FUSED_MAX_B <= SHRINK_BATCH_TRIGGER (192) allows 80-char left prompts with
// shared KKC prefix KV to fuse in one command buffer without steady-state memory growth.
// When lexical right context is present, KKC-margin pruning never drops any candidate,
// so KKC and Self-LM fuse regardless of trie size to avoid a duplicate full weight read.
FUSED_MAX_B         :: 192
FUSED_MAX_SLM_NODES :: 48

// Encode all L transformer layers simultaneously for KKC rows [0 .. B_k) and Self-LM rows
// [B_k .. B_k + B_l), sharing every weight read (c_attn, c_proj, mlp_fc, mlp_proj) across both
// passes while keeping their prompt KV caches and single-layer trie KV slices completely disjoint.
// When `share_kkc_kv` is true, `b_l_prompt == 0` and Self-LM trie rows attend directly to
// `eng.kkc_cache[0 ..< prompt_l_len]` (exact prefix of `kkc_prompt`, zero left-context recompute).
@(private = "file")
encode_gpt2_layers_fused :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	B_k: int,
	b_k_prompt: int,
	start_k: int,
	prompt_k_len: int,
	n_kkc_nodes: int,
	B_l: int,
	b_l_prompt: int,
	start_l: int,
	prompt_l_len: int,
	share_kkc_kv: bool = false,
) {
	B_total := B_k + B_l
	if B_total == 0 {
		return
	}
	cfg := eng.w.config
	nl := int(cfg.num_layers)
	C := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	nh := int(cfg.num_heads)
	hd := int(cfg.head_dim)
	k_prompt_stride := eng.kkc_cache.cap * C
	k_scale_stride := eng.kkc_cache.cap * nh
	l_prompt_stride := eng.lm_cache.cap * C
	l_scale_stride := eng.lm_cache.cap * nh
	eff_trie_cap := eng.trie_kv_cap * nl
	scale := f32(1.0 / math.sqrt(f64(hd)))

	slm_qkv_byte_off := NS.UInteger(B_k * 3 * C * size_of(f32))
	slm_out_byte_off := NS.UInteger(B_k * C * size_of(f32))

	// 1. Token + positional embedding -> hidden [B_total, C].
	ep := Embed_Pos_Params{B = u32(B_total), C = u32(C)}
	switch eng.w.wte_mat.dtype {
	case .F16:
		enc->setComputePipelineState(eng.pso_embed_pos)
		enc->setBuffer_offset_atIndex(eng.batch_tokens_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.batch_pos_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.f16_off), 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wpe_off), 3)
		enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 4)
		enc->setBytes_length_atIndex(&ep, size_of(ep), 5)
	case .Q8_G64:
		enc->setComputePipelineState(eng.pso_embed_pos_q8)
		enc->setBuffer_offset_atIndex(eng.batch_tokens_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.batch_pos_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.q8_off), 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.scales_off), 3)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.biases_off), 4)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wpe_off), 5)
		enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 6)
		enc->setBytes_length_atIndex(&ep, size_of(ep), 7)
	case .Q6_G64:
		enc->setComputePipelineState(eng.pso_embed_pos_q6)
		enc->setBuffer_offset_atIndex(eng.batch_tokens_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.batch_pos_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.q6_off), 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.scales_off), 3)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wte_mat.biases_off), 4)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.wpe_off), 5)
		enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 6)
		enc->setBytes_length_atIndex(&ep, size_of(ep), 7)
	}
	enc->dispatchThreadgroups({NS.UInteger((C + 63) / 64), NS.UInteger(B_total), 1}, {64, 1, 1})

	// 2. Transformer layers: single weight read across both KKC and Self-LM rows.
	for l in 0 ..< nl {
		lw := &eng.w.layers[l]
		kp_off := u32(l * k_prompt_stride)
		kps_off := u32(l * k_scale_stride)
		lp_off := u32(l * l_prompt_stride)
		lps_off := u32(l * l_scale_stride)

		encode_layer_norm(eng, enc, eng.hidden_buf, lw.ln1_w_off, lw.ln1_b_off, eng.normed_buf, 0, B_total, C, cfg.norm_eps)
		encode_linear_matrix(eng, enc, eng.normed_buf, lw.c_attn_w, eng.scratch_buf, B_total, 3 * C, C)

		if B_k > 0 {
			qp_k := Qkv_Store_Params{
				B                      = u32(B_k),
				nh                     = u32(nh),
				hd                     = u32(hd),
				b_prompt               = u32(b_k_prompt),
				start_pos              = u32(start_k),
				prompt_cap             = u32(eng.kkc_cache.cap),
				trie_cap               = u32(eff_trie_cap),
				prompt_layer_off       = kp_off,
				prompt_scale_layer_off = kps_off,
				trie_layer_off         = 0,
				trie_scale_layer_off   = 0,
				trie_node_offset       = 0,
			}
			enc->setComputePipelineState(eng.pso_store_qkv)
			enc->setBuffer_offset_atIndex(eng.scratch_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.c_attn_b_off), 1)
			enc->setBuffer_offset_atIndex(eng.kkc_cache.k_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.kkc_cache.v_buf, 0, 3)
			enc->setBuffer_offset_atIndex(eng.kkc_cache.kv_scales_buf, 0, 4)
			enc->setBuffer_offset_atIndex(eng.trie_k_buf, 0, 5)
			enc->setBuffer_offset_atIndex(eng.trie_v_buf, 0, 6)
			enc->setBuffer_offset_atIndex(eng.trie_kv_scales_buf, 0, 7)
			enc->setBytes_length_atIndex(&qp_k, size_of(qp_k), 8)
			enc->dispatchThreadgroups({NS.UInteger(nh), NS.UInteger(B_k), 1}, {32, 1, 1})
		}

		if B_l > 0 {
			qp_l := Qkv_Store_Params{
				B                      = u32(B_l),
				nh                     = u32(nh),
				hd                     = u32(hd),
				b_prompt               = u32(b_l_prompt),
				start_pos              = u32(start_l),
				prompt_cap             = u32(eng.lm_cache.cap),
				trie_cap               = u32(eff_trie_cap),
				prompt_layer_off       = lp_off,
				prompt_scale_layer_off = lps_off,
				trie_layer_off         = 0,
				trie_scale_layer_off   = 0,
				trie_node_offset       = u32(n_kkc_nodes),
			}
			enc->setComputePipelineState(eng.pso_store_qkv)
			enc->setBuffer_offset_atIndex(eng.scratch_buf, slm_qkv_byte_off, 0)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.c_attn_b_off), 1)
			enc->setBuffer_offset_atIndex(eng.lm_cache.k_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.lm_cache.v_buf, 0, 3)
			enc->setBuffer_offset_atIndex(eng.lm_cache.kv_scales_buf, 0, 4)
			enc->setBuffer_offset_atIndex(eng.trie_k_buf, 0, 5)
			enc->setBuffer_offset_atIndex(eng.trie_v_buf, 0, 6)
			enc->setBuffer_offset_atIndex(eng.trie_kv_scales_buf, 0, 7)
			enc->setBytes_length_atIndex(&qp_l, size_of(qp_l), 8)
			enc->dispatchThreadgroups({NS.UInteger(nh), NS.UInteger(B_l), 1}, {32, 1, 1})
		}

		if B_k > 0 {
			ap_k := Attn_Params{
				B                      = u32(B_k),
				nh                     = u32(nh),
				hd                     = u32(hd),
				b_prompt               = u32(b_k_prompt),
				start_pos              = u32(start_k),
				prompt_len             = u32(prompt_k_len),
				prompt_cap             = u32(eng.kkc_cache.cap),
				trie_cap               = u32(eff_trie_cap),
				prompt_layer_off       = kp_off,
				prompt_scale_layer_off = kps_off,
				trie_layer_off         = 0,
				trie_scale_layer_off   = 0,
				trie_node_offset       = 0,
				scale                  = scale,
			}
			enc->setComputePipelineState(eng.pso_attention)
			enc->setBuffer_offset_atIndex(eng.scratch_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.kkc_cache.k_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.kkc_cache.v_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.kkc_cache.kv_scales_buf, 0, 3)
			enc->setBuffer_offset_atIndex(eng.trie_k_buf, 0, 4)
			enc->setBuffer_offset_atIndex(eng.trie_v_buf, 0, 5)
			enc->setBuffer_offset_atIndex(eng.trie_kv_scales_buf, 0, 6)
			enc->setBuffer_offset_atIndex(eng.trie_ancestors_buf, 0, 7)
			enc->setBuffer_offset_atIndex(eng.trie_anc_offs_buf, 0, 8)
			enc->setBuffer_offset_atIndex(eng.trie_depths_buf, 0, 9)
			enc->setBuffer_offset_atIndex(eng.normed_buf, 0, 10)
			enc->setBytes_length_atIndex(&ap_k, size_of(ap_k), 11)
			enc->dispatchThreadgroups({NS.UInteger(nh), NS.UInteger(B_k), 1}, {32, 1, 1})
		}

		if B_l > 0 {
			lm_kv_cache := &eng.kkc_cache if share_kkc_kv else &eng.lm_cache
			lm_p_off := kp_off if share_kkc_kv else lp_off
			lm_ps_off := kps_off if share_kkc_kv else lps_off
			ap_l := Attn_Params{
				B                      = u32(B_l),
				nh                     = u32(nh),
				hd                     = u32(hd),
				b_prompt               = u32(b_l_prompt),
				start_pos              = u32(start_l),
				prompt_len             = u32(prompt_l_len),
				prompt_cap             = u32(lm_kv_cache.cap),
				trie_cap               = u32(eff_trie_cap),
				prompt_layer_off       = lm_p_off,
				prompt_scale_layer_off = lm_ps_off,
				trie_layer_off         = 0,
				trie_scale_layer_off   = 0,
				trie_node_offset       = u32(n_kkc_nodes),
				scale                  = scale,
			}
			enc->setComputePipelineState(eng.pso_attention)
			enc->setBuffer_offset_atIndex(eng.scratch_buf, slm_qkv_byte_off, 0)
			enc->setBuffer_offset_atIndex(lm_kv_cache.k_buf, 0, 1)
			enc->setBuffer_offset_atIndex(lm_kv_cache.v_buf, 0, 2)
			enc->setBuffer_offset_atIndex(lm_kv_cache.kv_scales_buf, 0, 3)
			enc->setBuffer_offset_atIndex(eng.trie_k_buf, 0, 4)
			enc->setBuffer_offset_atIndex(eng.trie_v_buf, 0, 5)
			enc->setBuffer_offset_atIndex(eng.trie_kv_scales_buf, 0, 6)
			enc->setBuffer_offset_atIndex(eng.trie_ancestors_buf, 0, 7)
			enc->setBuffer_offset_atIndex(eng.trie_anc_offs_buf, 0, 8)
			enc->setBuffer_offset_atIndex(eng.trie_depths_buf, 0, 9)
			enc->setBuffer_offset_atIndex(eng.normed_buf, slm_out_byte_off, 10)
			enc->setBytes_length_atIndex(&ap_l, size_of(ap_l), 11)
			enc->dispatchThreadgroups({NS.UInteger(nh), NS.UInteger(B_l), 1}, {32, 1, 1})
		}

		encode_linear_matrix(eng, enc, eng.normed_buf, lw.c_proj_w, eng.hidden_buf, B_total, C, C, 1, lw.c_proj_b_off)
		encode_layer_norm(eng, enc, eng.hidden_buf, lw.ln2_w_off, lw.ln2_b_off, eng.normed_buf, 0, B_total, C, cfg.norm_eps)
		encode_linear_matrix(eng, enc, eng.normed_buf, lw.mlp_fc_w, eng.scratch_buf, B_total, I, C, 2, lw.mlp_fc_b_off)
		encode_linear_matrix(eng, enc, eng.scratch_buf, lw.mlp_proj_w, eng.hidden_buf, B_total, C, I, 1, lw.mlp_proj_b_off)
	}
}

@(private)
encode_final_head :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	row_offset: int,
	B_out: int,
	out_logits_buf: ^MTL.Buffer,
) {
	cfg := eng.w.config
	C := int(cfg.hidden_size)
	V := int(cfg.vocab_size)
	// Reuse normed_buf (disjoint lifetime from layer norms) for final LayerNorm output.
	encode_layer_norm(eng, enc, eng.hidden_buf, eng.w.ln_f_w_off, eng.w.ln_f_b_off, eng.normed_buf, row_offset, B_out, C, cfg.norm_eps)
	encode_linear_matrix(eng, enc, eng.normed_buf, eng.w.wte_mat, out_logits_buf, B_out, V, C)
}

forward_raw_tokens :: proc(h: model.Handle, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	if h == nil || len(tokens) == 0 {
		return false
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return gpt2.forward_raw_tokens((^gpt2.Engine)(eng.fallback_cpu), tokens, reuse_cache, out_logits)
	}
	cfg := eng.w.config
	V := int(cfg.vocab_size)
	cache := &eng.kkc_cache
	if len(tokens) > cache.cap || len(out_logits) < V {
		return false
	}
	for t in tokens {
		if t >= cfg.vocab_size {
			return false
		}
	}

	lcp := 0
	if reuse_cache {
		lim := min(cache.len, len(tokens))
		for lcp < lim && cache.tokens[lcp] == tokens[lcp] {
			lcp += 1
		}
		if lcp == len(tokens) && lcp == cache.len && cache.last_logits_valid {
			cached_logits := mem.slice_ptr((^f32)(cache.last_logits_buf->contents()), V)
			copy(out_logits[:V], cached_logits)
			return true
		}
	}

	start_pos := lcp
	if start_pos == len(tokens) {
		start_pos = len(tokens) - 1
	}
	B_prompt := len(tokens) - start_pos
	if !ensure_batch_buffers(eng, B_prompt) || eng.batch_tokens_buf == nil || eng.batch_pos_buf == nil {
		return false
	}
	if !ensure_trie_buffers_single_layer(eng, 1) || !ensure_anc_buffers(eng, 1) {
		return false
	}
	b_toks := mem.slice_ptr((^u32)(eng.batch_tokens_buf->contents()), eng.batch_cap)
	b_pos := mem.slice_ptr((^u32)(eng.batch_pos_buf->contents()), eng.batch_cap)
	for b in 0 ..< B_prompt {
		b_toks[b] = tokens[start_pos + b]
		b_pos[b] = u32(start_pos + b)
	}

	NS.scoped_autoreleasepool()
	cb := eng.queue->commandBufferWithUnretainedReferences()
	if cb == nil { return false }
	enc := cb->computeCommandEncoder()
	if enc == nil { return false }

	encode_gpt2_layers(eng, enc, cache, B_prompt, B_prompt, start_pos, len(tokens))
	encode_final_head(eng, enc, B_prompt - 1, 1, cache.last_logits_buf)
	enc->endEncoding()

	cache.len = start_pos
	cache.last_logits_valid = false
	sync.atomic_add_explicit(&eng.command_buffers_submitted, 1, .Acq_Rel)
	cb->commit()
	cb->waitUntilCompleted()
	if cb->status() != .Completed || consume_gpu_error_injection(eng) {
		cache.len = 0
		cache.last_logits_valid = false
		return false
	}
	gpu_s := cb->GPUEndTime() - cb->GPUStartTime()
	if gpu_s > 0 {
		sync.atomic_add_explicit(&eng.total_gpu_ns, u64(gpu_s * 1e9), .Acq_Rel)
	}

	copy(cache.tokens[:len(tokens)], tokens)
	cache.len = len(tokens)
	cache.last_logits_valid = true
	cached_logits := mem.slice_ptr((^f32)(cache.last_logits_buf->contents()), V)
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

@(private)
score_trie_pass :: proc(
	eng: ^Metal_Engine,
	cache: ^Metal_Prompt_Cache,
	prompt_tokens: []u32,
	cands: []gpt2.Candidate_Tokens,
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
	tr_gpu_wait: i64 = 0
	tr_gpu_exec: i64 = 0
	tr_cbs: u32 = 0
	tr_b_prompt: u32 = 0
	tr_n_nodes := u32(len(eng.trie_nodes))
	tr_n_cands := u32(len(cands))
	defer if trace != nil {
		model.trace_record_pass(
			trace,
			string(eng.w.model_name_buf[:eng.w.model_name_len]),
			pass_kind,
			time.duration_nanoseconds(time.tick_since(t_start)),
			tr_gpu_wait, tr_gpu_exec, tr_cbs,
			tr_b_prompt, tr_n_nodes, tr_n_cands,
		)
	}
	if len(prompt_tokens) == 0 || len(prompt_tokens) > cache.cap {
		return .Failed
	}
	if st := check_stop(cancel, deadline); st != .Done {
		return st
	}
	cfg := eng.w.config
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
	kv_cache := cache
	shared_kkc_kv := false
	if cache == &eng.lm_cache && !exact_prompt &&
	   eng.kkc_cache.len >= len(prompt_tokens) &&
	   tokens_equal(eng.kkc_cache.tokens[:len(prompt_tokens)], prompt_tokens) {
		kv_cache = &eng.kkc_cache
		shared_kkc_kv = true
		if lm_logits_matches(eng, prompt_tokens) {
			start_pos = len(prompt_tokens)
			B_prompt = 0
		} else {
			start_pos = len(prompt_tokens) - 1
			B_prompt = 1
		}
	}
	tr_b_prompt = u32(B_prompt)
	B_total := B_prompt + n_nodes

	if B_total > 0 {
		if !ensure_batch_buffers(eng, B_total) || eng.batch_tokens_buf == nil || eng.batch_pos_buf == nil {
			return .Failed
		}
		if !ensure_trie_buffers_single_layer(eng, max(1, n_nodes)) || eng.trie_k_buf == nil || eng.trie_v_buf == nil ||
		   eng.trie_kv_scales_buf == nil || eng.trie_depths_buf == nil || eng.trie_anc_offs_buf == nil || eng.trie_summaries_buf == nil {
			return .Failed
		}
	}

	MAX_HEAD_CHUNKS :: 128
	n_chunks := (n_nodes + HEAD_CHUNK_ROWS - 1) / HEAD_CHUNK_ROWS if n_nodes > 0 else 0
	if n_chunks > MAX_HEAD_CHUNKS {
		return .Failed
	}

	// Count total ancestor entries and gather queries.
	total_anc := 0
	for ni in 0 ..< n_nodes {
		total_anc += int(eng.trie_nodes[ni].depth) + 1
	}
	if B_total > 0 {
		if !ensure_anc_buffers(eng, max(1, total_anc)) || eng.trie_ancestors_buf == nil {
			return .Failed
		}
	}
	total_queries := 0
	for ci in 0 ..< n_cands {
		if include_eos {
			total_queries += cands[ci].count
		} else if cands[ci].count > 1 {
			total_queries += cands[ci].count - 1
		}
	}
	if n_nodes > 0 {
		if !ensure_gather_buffers(eng, max(1, total_queries)) || eng.gather_queries_buf == nil || eng.gather_out_buf == nil {
			return .Failed
		}
	}

	// Fill input metadata buffers.
	if B_total > 0 {
		b_toks := mem.slice_ptr((^u32)(eng.batch_tokens_buf->contents()), eng.batch_cap)
		b_pos := mem.slice_ptr((^u32)(eng.batch_pos_buf->contents()), eng.batch_cap)
		for b in 0 ..< B_prompt {
			b_toks[b] = prompt_tokens[start_pos + b]
			b_pos[b] = u32(start_pos + b)
		}
		for ni in 0 ..< n_nodes {
			row := B_prompt + ni
			b_toks[row] = eng.trie_nodes[ni].token_id
			b_pos[row] = u32(len(prompt_tokens) + int(eng.trie_nodes[ni].depth))
		}
	}

	if n_nodes > 0 {
		t_depths := mem.slice_ptr((^u32)(eng.trie_depths_buf->contents()), eng.trie_meta_cap)
		t_offs := mem.slice_ptr((^u32)(eng.trie_anc_offs_buf->contents()), eng.trie_meta_cap)
		t_anc := mem.slice_ptr((^u32)(eng.trie_ancestors_buf->contents()), eng.trie_anc_cap)
		anc_cursor := 0
		chain: [256]u32
		for ni in 0 ..< n_nodes {
			t_depths[ni] = u32(eng.trie_nodes[ni].depth)
			t_offs[ni] = u32(anc_cursor)
			cur := i32(ni)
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
	}

	if n_cands > model.MAX_PREDICT_CANDIDATES {
		return .Failed
	}
	cand_q_base: [model.MAX_PREDICT_CANDIDATES]int
	chunk_q_starts: [MAX_HEAD_CHUNKS]int
	chunk_q_counts: [MAX_HEAD_CHUNKS]int
	if total_queries > 0 {
		for ci in 0 ..< n_cands {
			steps := cands[ci].count if include_eos else max(0, cands[ci].count - 1)
			for depth in 0 ..< steps {
				nid := int(cands[ci].node_ids[depth])
				chunk_q_counts[nid / HEAD_CHUNK_ROWS] += 1
			}
		}
		chunk_q_cursor: [MAX_HEAD_CHUNKS]int
		run := 0
		for c in 0 ..< n_chunks {
			chunk_q_starts[c] = run
			chunk_q_cursor[c] = run
			run += chunk_q_counts[c]
		}
		g_queries := mem.slice_ptr((^Gather_Query)(eng.gather_queries_buf->contents()), eng.gather_queries_cap)
		q_idx := 0
		for ci in 0 ..< n_cands {
			cand_q_base[ci] = q_idx
			steps := cands[ci].count if include_eos else max(0, cands[ci].count - 1)
			for depth in 0 ..< steps {
				nid := int(cands[ci].node_ids[depth])
				c := nid / HEAD_CHUNK_ROWS
				pos := chunk_q_cursor[c]
				chunk_q_cursor[c] = pos + 1
				next_tid := cands[ci].ids[depth + 1] if (depth + 1 < cands[ci].count) else eos_id
				g_queries[pos] = Gather_Query{
					row_b    = u32(nid - c * HEAD_CHUNK_ROWS),
					token_id = next_tid,
					out_idx  = u32(q_idx),
				}
				q_idx += 1
			}
		}
	}

	// Execute ONE command buffer for all L layers + chunked head + logit summary/gather.
	if B_total > 0 {
		if st := check_stop(cancel, deadline); st != .Done {
			return st
		}

		NS.scoped_autoreleasepool()
		cb := eng.queue->commandBufferWithUnretainedReferences()
		if cb == nil { return .Failed }
		enc := cb->computeCommandEncoder()
		if enc == nil { return .Failed }

		encode_gpt2_layers(eng, enc, kv_cache, B_total, B_prompt, start_pos, len(prompt_tokens), 0, true)

		need_prompt := B_prompt > 0
		fused_prompt := need_prompt && n_nodes > 0 && n_nodes < HEAD_CHUNK_ROWS
		if fused_prompt {
			// Prompt final token + all trie nodes fit together in fixed 64-row level_logits_buf (1 wte read).
			encode_final_head(eng, enc, B_prompt - 1, 1 + n_nodes, eng.level_logits_buf)
			sm := Summary_Params{
				B            = u32(n_nodes),
				V            = u32(V),
				row_base     = 1,
				summary_base = 0,
				query_start  = 0,
				query_count  = u32(total_queries),
			}
			enc->setComputePipelineState(eng.pso_logits_summary)
			enc->setBuffer_offset_atIndex(eng.level_logits_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.trie_summaries_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.gather_queries_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.gather_out_buf, 0, 3)
			enc->setBytes_length_atIndex(&sm, size_of(sm), 4)
			enc->dispatchThreadgroups({NS.UInteger(n_nodes), 1, 1}, {256, 1, 1})
		} else {
			if need_prompt {
				encode_final_head(eng, enc, B_prompt - 1, 1, cache.last_logits_buf)
			}
			for c in 0 ..< n_chunks {
				off := c * HEAD_CHUNK_ROWS
				cnt := min(HEAD_CHUNK_ROWS, n_nodes - off)
				encode_final_head(eng, enc, B_prompt + off, cnt, eng.level_logits_buf)
				sm := Summary_Params{
					B            = u32(cnt),
					V            = u32(V),
					row_base     = 0,
					summary_base = u32(off),
					query_start  = u32(chunk_q_starts[c]),
					query_count  = u32(chunk_q_counts[c]),
				}
				enc->setComputePipelineState(eng.pso_logits_summary)
				enc->setBuffer_offset_atIndex(eng.level_logits_buf, 0, 0)
				enc->setBuffer_offset_atIndex(eng.trie_summaries_buf, 0, 1)
				enc->setBuffer_offset_atIndex(eng.gather_queries_buf, 0, 2)
				enc->setBuffer_offset_atIndex(eng.gather_out_buf, 0, 3)
				enc->setBytes_length_atIndex(&sm, size_of(sm), 4)
				enc->dispatchThreadgroups({NS.UInteger(cnt), 1, 1}, {256, 1, 1})
			}
		}

		enc->endEncoding()
		if st := check_stop(cancel, deadline); st != .Done {
			return st
		}

		if need_prompt {
			if shared_kkc_kv {
				cache.last_logits_valid = false
				invalidate_lm_logits(eng)
			} else {
				cache.len = start_pos
				cache.last_logits_valid = false
				if cache == &eng.lm_cache {
					invalidate_lm_logits(eng)
				}
			}
		}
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
			if cache == &eng.lm_cache {
				invalidate_lm_logits(eng)
			}
			if shared_kkc_kv {
				eng.kkc_cache.len = 0
				eng.kkc_cache.last_logits_valid = false
			}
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

		if need_prompt {
			if fused_prompt {
				dst_c := mem.slice_ptr((^f32)(cache.last_logits_buf->contents()), V)
				src_c := mem.slice_ptr((^f32)(eng.level_logits_buf->contents()), V)
				copy(dst_c, src_c)
			}
			if shared_kkc_kv {
				set_lm_logits(eng, prompt_tokens)
			} else {
				copy(cache.tokens[:len(prompt_tokens)], prompt_tokens)
				cache.len = len(prompt_tokens)
				cache.last_logits_valid = true
				if cache == &eng.lm_cache {
					set_lm_logits(eng, prompt_tokens)
				}
			}
		}
		if eng.on_gpu_complete != nil {
			eng.on_gpu_complete(eng.on_gpu_complete_data)
		}
		if st := check_stop(cancel, deadline); st != .Done {
			return st
		}
	}

	// Assemble candidate log-probabilities and divergence offsets.
	cached_logits := mem.slice_ptr((^f32)(cache.last_logits_buf->contents()), V)
	prompt_argmax, prompt_lse := gpt2.logits_summary(cached_logits)
	if math.is_nan(prompt_lse) || math.is_inf(prompt_lse, 0) {
		cache.len = 0
		cache.last_logits_valid = false
		if cache == &eng.lm_cache {
			invalidate_lm_logits(eng)
		}
		return .Failed
	}
	summaries: []Logit_Summary
	if eng.trie_summaries_buf != nil && eng.trie_meta_cap > 0 {
		summaries = mem.slice_ptr((^Logit_Summary)(eng.trie_summaries_buf->contents()), eng.trie_meta_cap)
	}
	g_out: []f32
	if eng.gather_out_buf != nil && eng.gather_queries_cap > 0 {
		g_out = mem.slice_ptr((^f32)(eng.gather_out_buf->contents()), eng.gather_queries_cap)
	}

	for ci in 0 ..< n_cands {
		out[ci] = model.Score{
			log_prob   = 0,
			diverge_at = -1,
		}
		if cands[ci].count == 0 {
			if include_eos {
				d := cached_logits[eos_id] - prompt_lse
				if math.is_nan(d) || math.is_inf(d, 0) { return .Failed }
				out[ci].log_prob = min(f32(0), d)
				if record_div {
					record_divergence(&out[ci], &eng.w.tok, prompt_argmax, eos_id, 0)
				}
			}
			continue
		}
		t0 := cands[ci].ids[0]
		d0 := cached_logits[t0] - prompt_lse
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
			sm := summaries[nid]
			step_logit := g_out[cand_q_base[ci] + depth]
			ds := step_logit - sm.lse
			if math.is_nan(ds) || math.is_inf(ds, 0) { return .Failed }
			lp_step := min(f32(0), ds)
			if depth + 1 < cands[ci].count {
				if depth + 1 < split_len {
					cand_sum += lp_step
				} else {
					right_sum += lp_step
				}
			} else {
				cand_sum += lp_step
			}
			if record_div {
				if depth + 1 < cands[ci].count {
					next_tid := cands[ci].ids[depth + 1]
					record_divergence(&out[ci], &eng.w.tok, sm.argmax_id, next_tid, cands[ci].byte_offs[depth + 1])
				} else {
					record_divergence(&out[ci], &eng.w.tok, sm.argmax_id, eos_id, i32(len(cand_strs[ci])))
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

// Exact-result fused single-command-buffer KKC + Self-LM scoring pass.
// Runs both prompts and candidate tries through all L transformer layers in ONE weight read
// when B_k + B_l <= FUSED_MAX_B, then applies the exact same KKC pruning/skip and Self-LM
// score assembly as the two-pass path. Returns (status, handled).
@(private = "file")
try_score_fused_kkc_and_lm :: proc(
	eng: ^Metal_Engine,
	r: model.Request,
	kkc_prompt: []u32,
	cands: []gpt2.Candidate_Tokens,
	kkc_nodes: []gpt2.Trie_Node,
	lm_prompt: []u32,
	lm_cands: []gpt2.Candidate_Tokens,
	cand_lens: []int,
	slm_nodes: []gpt2.Trie_Node,
	has_lex_right: bool,
	cancel: ^u32,
	out: []model.Score,
	t_start: time.Tick,
) -> (model.Status, bool) {
	n_cands := len(cands)
	n_kkc := len(kkc_prompt)
	n_lm := len(lm_prompt)
	n_kkc_nodes := len(kkc_nodes)
	n_slm_nodes := len(slm_nodes)
	if n_kkc == 0 || n_kkc > eng.kkc_cache.cap || n_lm == 0 || n_lm > eng.lm_cache.cap {
		return .Done, false
	}

	// Compute prompt cache reuse for both KKC and Self-LM.
	lcp_k := 0
	lim_k := min(eng.kkc_cache.len, n_kkc)
	for lcp_k < lim_k && eng.kkc_cache.tokens[lcp_k] == kkc_prompt[lcp_k] {
		lcp_k += 1
	}
	exact_k := (lcp_k == n_kkc && lcp_k == eng.kkc_cache.len && eng.kkc_cache.last_logits_valid)
	start_k := lcp_k
	if !exact_k && start_k == n_kkc {
		start_k = n_kkc - 1
	}
	B_k_prompt := 0 if exact_k else (n_kkc - start_k)

	lcp_l := 0
	lim_l := min(eng.lm_cache.len, n_lm)
	for lcp_l < lim_l && eng.lm_cache.tokens[lcp_l] == lm_prompt[lcp_l] {
		lcp_l += 1
	}
	exact_l := (lcp_l == n_lm && lcp_l == eng.lm_cache.len && eng.lm_cache.last_logits_valid)
	start_l := lcp_l
	if !exact_l && start_l == n_lm {
		start_l = n_lm - 1
	}
	B_l_prompt := 0 if exact_l else (n_lm - start_l)

	// When `lm_prompt` is an exact prefix of `kkc_prompt`, Self-LM can reuse `kkc_cache`
	// prompt KV directly (`B_l_prompt = 0`), getting initial logits either from cached
	// `lm_logits` or a single-row head projection on KKC's hidden state at `n_lm - 1`.
	share_kkc_kv := false
	need_lm_head_from_kkc := false
	lm_head_row := 0
	if !exact_l && n_lm <= n_kkc && tokens_equal(kkc_prompt[:n_lm], lm_prompt) {
		if lm_logits_matches(eng, lm_prompt) {
			share_kkc_kv = true
			start_l = 0
			B_l_prompt = 0
		} else if B_k_prompt > 0 && n_lm - 1 >= start_k {
			share_kkc_kv = true
			need_lm_head_from_kkc = true
			lm_head_row = (n_lm - 1) - start_k
			start_l = 0
			B_l_prompt = 0
		} else if B_l_prompt > 1 {
			// KKC already has 0..n_lm KV cached from an earlier call, so two-pass Self-LM
			// needs only 1 prompt token instead of recomputing B_l_prompt tokens in lm_cache.
			return .Done, false
		}
	}

	B_k := B_k_prompt + n_kkc_nodes
	B_l := B_l_prompt + n_slm_nodes
	B_total := B_k + B_l
	total_nodes := n_kkc_nodes + n_slm_nodes

	if B_k == 0 || (B_l == 0 && !(share_kkc_kv && need_lm_head_from_kkc)) {
		return .Done, false
	}
	if !has_lex_right && (B_total > FUSED_MAX_B || n_slm_nodes > FUSED_MAX_SLM_NODES) {
		return .Done, false
	}

	if st := check_stop(cancel, r.deadline); st != .Done {
		return st, true
	}

	cfg := eng.w.config
	V := int(cfg.vocab_size)
	eos_id := eng.w.tok.hdr.eos_id

	if !ensure_batch_buffers(eng, B_total) || eng.batch_tokens_buf == nil || eng.batch_pos_buf == nil {
		return .Failed, true
	}
	if !ensure_trie_buffers_single_layer(eng, max(1, total_nodes)) || eng.trie_k_buf == nil || eng.trie_v_buf == nil ||
	   eng.trie_kv_scales_buf == nil || eng.trie_depths_buf == nil || eng.trie_anc_offs_buf == nil || eng.trie_summaries_buf == nil {
		return .Failed, true
	}

	total_anc := 0
	for ni in 0 ..< n_kkc_nodes {
		total_anc += int(kkc_nodes[ni].depth) + 1
	}
	for ni in 0 ..< n_slm_nodes {
		total_anc += int(slm_nodes[ni].depth) + 1
	}
	if !ensure_anc_buffers(eng, max(1, total_anc)) || eng.trie_ancestors_buf == nil {
		return .Failed, true
	}

	kkc_queries := 0
	for ci in 0 ..< n_cands {
		kkc_queries += cands[ci].count
	}
	slm_queries := 0
	for ci in 0 ..< n_cands {
		if lm_cands[ci].count > 1 {
			slm_queries += lm_cands[ci].count - 1
		}
	}
	total_queries := kkc_queries + slm_queries
	if total_nodes > 0 {
		if !ensure_gather_buffers(eng, max(1, total_queries)) || eng.gather_queries_buf == nil || eng.gather_out_buf == nil {
			return .Failed, true
		}
	}

	// Fill combined batch tokens & positions: [0..B_k) = KKC, [B_k..B_total) = Self-LM.
	b_toks := mem.slice_ptr((^u32)(eng.batch_tokens_buf->contents()), eng.batch_cap)
	b_pos := mem.slice_ptr((^u32)(eng.batch_pos_buf->contents()), eng.batch_cap)
	for b in 0 ..< B_k_prompt {
		b_toks[b] = kkc_prompt[start_k + b]
		b_pos[b] = u32(start_k + b)
	}
	for ni in 0 ..< n_kkc_nodes {
		row := B_k_prompt + ni
		b_toks[row] = kkc_nodes[ni].token_id
		b_pos[row] = u32(n_kkc + int(kkc_nodes[ni].depth))
	}
	for b in 0 ..< B_l_prompt {
		row := B_k + b
		b_toks[row] = lm_prompt[start_l + b]
		b_pos[row] = u32(start_l + b)
	}
	for ni in 0 ..< n_slm_nodes {
		row := B_k + B_l_prompt + ni
		b_toks[row] = slm_nodes[ni].token_id
		b_pos[row] = u32(n_lm + int(slm_nodes[ni].depth))
	}

	// Fill combined trie metadata & ancestor chains (SLM node IDs shifted by +n_kkc_nodes).
	if total_nodes > 0 {
		t_depths := mem.slice_ptr((^u32)(eng.trie_depths_buf->contents()), eng.trie_meta_cap)
		t_offs := mem.slice_ptr((^u32)(eng.trie_anc_offs_buf->contents()), eng.trie_meta_cap)
		t_anc := mem.slice_ptr((^u32)(eng.trie_ancestors_buf->contents()), eng.trie_anc_cap)
		anc_cursor := 0
		chain: [256]u32
		for ni in 0 ..< n_kkc_nodes {
			t_depths[ni] = u32(kkc_nodes[ni].depth)
			t_offs[ni] = u32(anc_cursor)
			cur := i32(ni)
			cnt := 0
			for cur >= 0 && cnt < len(chain) {
				chain[cnt] = u32(cur)
				cnt += 1
				cur = kkc_nodes[cur].parent
			}
			for k := cnt - 1; k >= 0; k -= 1 {
				t_anc[anc_cursor] = chain[k]
				anc_cursor += 1
			}
		}
		for ni in 0 ..< n_slm_nodes {
			gni := n_kkc_nodes + ni
			t_depths[gni] = u32(slm_nodes[ni].depth)
			t_offs[gni] = u32(anc_cursor)
			cur := i32(ni)
			cnt := 0
			for cur >= 0 && cnt < len(chain) {
				chain[cnt] = u32(n_kkc_nodes + int(cur))
				cnt += 1
				cur = slm_nodes[cur].parent
			}
			for k := cnt - 1; k >= 0; k -= 1 {
				t_anc[anc_cursor] = chain[k]
				anc_cursor += 1
			}
		}
	}

	// Determine whether one fused head pass fits all needed head rows in HEAD_CHUNK_ROWS (64),
	// or whether KKC's prompt+trie can fuse as the last head pass (avoiding a separate wte read).
	first_head_row := (B_k_prompt - 1) if B_k_prompt > 0 else B_k_prompt
	head_span := B_total - first_head_row
	fused_head := head_span > 0 && head_span <= HEAD_CHUNK_ROWS
	fused_kkc_tail := !fused_head && B_k_prompt > 0 && n_kkc_nodes > 0 && n_kkc_nodes < HEAD_CHUNK_ROWS

	// Build gather queries (KKC queries in [0..kkc_queries), SLM queries in [kkc_queries..total_queries)).
	MAX_FUSED_CHUNKS :: 128
	kkc_n_chunks := (n_kkc_nodes + HEAD_CHUNK_ROWS - 1) / HEAD_CHUNK_ROWS if n_kkc_nodes > 0 else 0
	slm_n_chunks := (n_slm_nodes + HEAD_CHUNK_ROWS - 1) / HEAD_CHUNK_ROWS if n_slm_nodes > 0 else 0
	if kkc_n_chunks > MAX_FUSED_CHUNKS || slm_n_chunks > MAX_FUSED_CHUNKS {
		return .Done, false
	}

	kkc_cand_q_base: [model.MAX_CANDIDATES]int
	slm_cand_q_base: [model.MAX_CANDIDATES]int
	kkc_chunk_q_starts: [MAX_FUSED_CHUNKS]int
	kkc_chunk_q_counts: [MAX_FUSED_CHUNKS]int
	slm_chunk_q_starts: [MAX_FUSED_CHUNKS]int
	slm_chunk_q_counts: [MAX_FUSED_CHUNKS]int

	if total_queries > 0 {
		g_queries := mem.slice_ptr((^Gather_Query)(eng.gather_queries_buf->contents()), eng.gather_queries_cap)
		if fused_head {
			q_idx := 0
			for ci in 0 ..< n_cands {
				kkc_cand_q_base[ci] = q_idx
				for depth in 0 ..< cands[ci].count {
					nid := int(cands[ci].node_ids[depth])
					next_tid := cands[ci].ids[depth + 1] if (depth + 1 < cands[ci].count) else eos_id
					g_queries[q_idx] = Gather_Query{
						row_b    = u32(nid),
						token_id = next_tid,
						out_idx  = u32(q_idx),
					}
					q_idx += 1
				}
			}
			for ci in 0 ..< n_cands {
				slm_cand_q_base[ci] = q_idx
				steps := max(0, lm_cands[ci].count - 1)
				for depth in 0 ..< steps {
					nid := int(lm_cands[ci].node_ids[depth])
					g_queries[q_idx] = Gather_Query{
						row_b    = u32(nid),
						token_id = lm_cands[ci].ids[depth + 1],
						out_idx  = u32(q_idx),
					}
					q_idx += 1
				}
			}
		} else {
			for ci in 0 ..< n_cands {
				for depth in 0 ..< cands[ci].count {
					nid := int(cands[ci].node_ids[depth])
					kkc_chunk_q_counts[nid / HEAD_CHUNK_ROWS] += 1
				}
			}
			kkc_cur: [MAX_FUSED_CHUNKS]int
			run := 0
			for c in 0 ..< kkc_n_chunks {
				kkc_chunk_q_starts[c] = run
				kkc_cur[c] = run
				run += kkc_chunk_q_counts[c]
			}
			q_idx := 0
			for ci in 0 ..< n_cands {
				kkc_cand_q_base[ci] = q_idx
				for depth in 0 ..< cands[ci].count {
					nid := int(cands[ci].node_ids[depth])
					c := nid / HEAD_CHUNK_ROWS
					pos := kkc_cur[c]
					kkc_cur[c] = pos + 1
					next_tid := cands[ci].ids[depth + 1] if (depth + 1 < cands[ci].count) else eos_id
					g_queries[pos] = Gather_Query{
						row_b    = u32(nid - c * HEAD_CHUNK_ROWS),
						token_id = next_tid,
						out_idx  = u32(q_idx),
					}
					q_idx += 1
				}
			}

			for ci in 0 ..< n_cands {
				steps := max(0, lm_cands[ci].count - 1)
				for depth in 0 ..< steps {
					nid := int(lm_cands[ci].node_ids[depth])
					slm_chunk_q_counts[nid / HEAD_CHUNK_ROWS] += 1
				}
			}
			slm_cur: [MAX_FUSED_CHUNKS]int
			for c in 0 ..< slm_n_chunks {
				slm_chunk_q_starts[c] = run
				slm_cur[c] = run
				run += slm_chunk_q_counts[c]
			}
			for ci in 0 ..< n_cands {
				slm_cand_q_base[ci] = q_idx
				steps := max(0, lm_cands[ci].count - 1)
				for depth in 0 ..< steps {
					nid := int(lm_cands[ci].node_ids[depth])
					c := nid / HEAD_CHUNK_ROWS
					pos := slm_cur[c]
					slm_cur[c] = pos + 1
					g_queries[pos] = Gather_Query{
						row_b    = u32(nid - c * HEAD_CHUNK_ROWS),
						token_id = lm_cands[ci].ids[depth + 1],
						out_idx  = u32(q_idx),
					}
					q_idx += 1
				}
			}
		}
	}

	// Execute ONE command buffer for BOTH KKC and Self-LM across all L layers + head + summaries.
	NS.scoped_autoreleasepool()
	cb := eng.queue->commandBufferWithUnretainedReferences()
	if cb == nil { return .Failed, true }
	enc := cb->computeCommandEncoder()
	if enc == nil { return .Failed, true }

	encode_gpt2_layers_fused(eng, enc, B_k, B_k_prompt, start_k, n_kkc, n_kkc_nodes, B_l, B_l_prompt, start_l, n_lm, share_kkc_kv)

	if need_lm_head_from_kkc {
		encode_final_head(eng, enc, lm_head_row, 1, eng.lm_cache.last_logits_buf)
	}

	if fused_head {
		encode_final_head(eng, enc, first_head_row, head_span, eng.level_logits_buf)
		if n_kkc_nodes > 0 {
			sm_k := Summary_Params{
				B            = u32(n_kkc_nodes),
				V            = u32(V),
				row_base     = u32(B_k_prompt - first_head_row),
				summary_base = 0,
				query_start  = 0,
				query_count  = u32(kkc_queries),
			}
			enc->setComputePipelineState(eng.pso_logits_summary)
			enc->setBuffer_offset_atIndex(eng.level_logits_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.trie_summaries_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.gather_queries_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.gather_out_buf, 0, 3)
			enc->setBytes_length_atIndex(&sm_k, size_of(sm_k), 4)
			enc->dispatchThreadgroups({NS.UInteger(n_kkc_nodes), 1, 1}, {256, 1, 1})
		}
		if n_slm_nodes > 0 {
			sm_l := Summary_Params{
				B            = u32(n_slm_nodes),
				V            = u32(V),
				row_base     = u32(B_k + B_l_prompt - first_head_row),
				summary_base = u32(n_kkc_nodes),
				query_start  = u32(kkc_queries),
				query_count  = u32(slm_queries),
			}
			enc->setComputePipelineState(eng.pso_logits_summary)
			enc->setBuffer_offset_atIndex(eng.level_logits_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.trie_summaries_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.gather_queries_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.gather_out_buf, 0, 3)
			enc->setBytes_length_atIndex(&sm_l, size_of(sm_l), 4)
			enc->dispatchThreadgroups({NS.UInteger(n_slm_nodes), 1, 1}, {256, 1, 1})
		}
	} else {
		// Run SLM head first so KKC fused prompt+trie (when fused_kkc_tail) can finish last
		// in level_logits_buf without overwriting KKC prompt logits before waitUntilCompleted.
		if B_l_prompt > 0 {
			encode_final_head(eng, enc, B_k + B_l_prompt - 1, 1, eng.lm_cache.last_logits_buf)
		}
		for c in 0 ..< slm_n_chunks {
			off := c * HEAD_CHUNK_ROWS
			cnt := min(HEAD_CHUNK_ROWS, n_slm_nodes - off)
			encode_final_head(eng, enc, B_k + B_l_prompt + off, cnt, eng.level_logits_buf)
			sm := Summary_Params{
				B            = u32(cnt),
				V            = u32(V),
				row_base     = 0,
				summary_base = u32(n_kkc_nodes + off),
				query_start  = u32(slm_chunk_q_starts[c]),
				query_count  = u32(slm_chunk_q_counts[c]),
			}
			enc->setComputePipelineState(eng.pso_logits_summary)
			enc->setBuffer_offset_atIndex(eng.level_logits_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.trie_summaries_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.gather_queries_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.gather_out_buf, 0, 3)
			enc->setBytes_length_atIndex(&sm, size_of(sm), 4)
			enc->dispatchThreadgroups({NS.UInteger(cnt), 1, 1}, {256, 1, 1})
		}
		if fused_kkc_tail {
			encode_final_head(eng, enc, B_k_prompt - 1, 1 + n_kkc_nodes, eng.level_logits_buf)
			sm := Summary_Params{
				B            = u32(n_kkc_nodes),
				V            = u32(V),
				row_base     = 1,
				summary_base = 0,
				query_start  = u32(kkc_chunk_q_starts[0]),
				query_count  = u32(kkc_chunk_q_counts[0]),
			}
			enc->setComputePipelineState(eng.pso_logits_summary)
			enc->setBuffer_offset_atIndex(eng.level_logits_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.trie_summaries_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.gather_queries_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.gather_out_buf, 0, 3)
			enc->setBytes_length_atIndex(&sm, size_of(sm), 4)
			enc->dispatchThreadgroups({NS.UInteger(n_kkc_nodes), 1, 1}, {256, 1, 1})
		} else {
			if B_k_prompt > 0 {
				encode_final_head(eng, enc, B_k_prompt - 1, 1, eng.kkc_cache.last_logits_buf)
			}
			for c in 0 ..< kkc_n_chunks {
				off := c * HEAD_CHUNK_ROWS
				cnt := min(HEAD_CHUNK_ROWS, n_kkc_nodes - off)
				encode_final_head(eng, enc, B_k_prompt + off, cnt, eng.level_logits_buf)
				sm := Summary_Params{
					B            = u32(cnt),
					V            = u32(V),
					row_base     = 0,
					summary_base = u32(off),
					query_start  = u32(kkc_chunk_q_starts[c]),
					query_count  = u32(kkc_chunk_q_counts[c]),
				}
				enc->setComputePipelineState(eng.pso_logits_summary)
				enc->setBuffer_offset_atIndex(eng.level_logits_buf, 0, 0)
				enc->setBuffer_offset_atIndex(eng.trie_summaries_buf, 0, 1)
				enc->setBuffer_offset_atIndex(eng.gather_queries_buf, 0, 2)
				enc->setBuffer_offset_atIndex(eng.gather_out_buf, 0, 3)
				enc->setBytes_length_atIndex(&sm, size_of(sm), 4)
				enc->dispatchThreadgroups({NS.UInteger(cnt), 1, 1}, {256, 1, 1})
			}
		}
	}

	enc->endEncoding()
	if st := check_stop(cancel, r.deadline); st != .Done {
		return st, true
	}

	if B_k_prompt > 0 {
		eng.kkc_cache.len = start_k
		eng.kkc_cache.last_logits_valid = false
	}
	if B_l_prompt > 0 {
		eng.lm_cache.len = start_l
		eng.lm_cache.last_logits_valid = false
		invalidate_lm_logits(eng)
	} else if need_lm_head_from_kkc {
		eng.lm_cache.last_logits_valid = false
		invalidate_lm_logits(eng)
	}
	sync.atomic_add_explicit(&eng.command_buffers_submitted, 1, .Acq_Rel)
	eng.last_request_cbs += 1
	cb->commit()
	t_wait := time.tick_now() if r.trace != nil else time.Tick{}
	cb->waitUntilCompleted()
	tr_gpu_wait := time.duration_nanoseconds(time.tick_since(t_wait)) if r.trace != nil else i64(0)
	if cb->status() != .Completed || consume_gpu_error_injection(eng) {
		eng.kkc_cache.len = 0
		eng.kkc_cache.last_logits_valid = false
		eng.lm_cache.len = 0
		eng.lm_cache.last_logits_valid = false
		invalidate_lm_logits(eng)
		return .Failed, true
	}
	tr_gpu_exec := i64(0)
	gpu_s := cb->GPUEndTime() - cb->GPUStartTime()
	if gpu_s > 0 {
		gpu_ns := u64(gpu_s * 1e9)
		sync.atomic_add_explicit(&eng.total_gpu_ns, gpu_ns, .Acq_Rel)
		tr_gpu_exec = i64(gpu_ns)
	}

	if B_k_prompt > 0 {
		if fused_head {
			dst_c := mem.slice_ptr((^f32)(eng.kkc_cache.last_logits_buf->contents()), V)
			row_idx := (B_k_prompt - 1) - first_head_row
			src_c := mem.slice_ptr((^f32)(eng.level_logits_buf->contents()), HEAD_CHUNK_ROWS * V)[row_idx * V : (row_idx + 1) * V]
			copy(dst_c, src_c)
		} else if fused_kkc_tail {
			dst_c := mem.slice_ptr((^f32)(eng.kkc_cache.last_logits_buf->contents()), V)
			src_c := mem.slice_ptr((^f32)(eng.level_logits_buf->contents()), V)
			copy(dst_c, src_c)
		}
		copy(eng.kkc_cache.tokens[:n_kkc], kkc_prompt)
		eng.kkc_cache.len = n_kkc
		eng.kkc_cache.last_logits_valid = true
	}
	if B_l_prompt > 0 {
		if fused_head {
			dst_c := mem.slice_ptr((^f32)(eng.lm_cache.last_logits_buf->contents()), V)
			row_idx := (B_k + B_l_prompt - 1) - first_head_row
			src_c := mem.slice_ptr((^f32)(eng.level_logits_buf->contents()), HEAD_CHUNK_ROWS * V)[row_idx * V : (row_idx + 1) * V]
			copy(dst_c, src_c)
		}
		copy(eng.lm_cache.tokens[:n_lm], lm_prompt)
		eng.lm_cache.len = n_lm
		eng.lm_cache.last_logits_valid = true
		set_lm_logits(eng, lm_prompt)
	} else if need_lm_head_from_kkc {
		set_lm_logits(eng, lm_prompt)
	}

	if st := check_stop(cancel, r.deadline); st != .Done {
		return st, true
	}

	summaries: []Logit_Summary
	if eng.trie_summaries_buf != nil && eng.trie_meta_cap > 0 {
		summaries = mem.slice_ptr((^Logit_Summary)(eng.trie_summaries_buf->contents()), eng.trie_meta_cap)
	}
	g_out: []f32
	if eng.gather_out_buf != nil && eng.gather_queries_cap > 0 {
		g_out = mem.slice_ptr((^f32)(eng.gather_out_buf->contents()), eng.gather_queries_cap)
	}

	// Assemble KKC scores.
	kkc_logits := mem.slice_ptr((^f32)(eng.kkc_cache.last_logits_buf->contents()), V)
	kkc_argmax, kkc_lse := gpt2.logits_summary(kkc_logits)
	if math.is_nan(kkc_lse) || math.is_inf(kkc_lse, 0) {
		eng.kkc_cache.len = 0
		eng.kkc_cache.last_logits_valid = false
		return .Failed, true
	}
	for ci in 0 ..< n_cands {
		out[ci] = model.Score{log_prob = 0, diverge_at = -1}
		if cands[ci].count == 0 {
			d := kkc_logits[eos_id] - kkc_lse
			if math.is_nan(d) || math.is_inf(d, 0) { return .Failed, true }
			out[ci].log_prob = min(f32(0), d)
			record_divergence(&out[ci], &eng.w.tok, kkc_argmax, eos_id, 0)
		} else {
			t0 := cands[ci].ids[0]
			d0 := kkc_logits[t0] - kkc_lse
			if math.is_nan(d0) || math.is_inf(d0, 0) { return .Failed, true }
			cand_sum := min(f32(0), d0)
			record_divergence(&out[ci], &eng.w.tok, kkc_argmax, t0, cands[ci].byte_offs[0])
			for depth in 0 ..< cands[ci].count {
				nid := int(cands[ci].node_ids[depth])
				sm := summaries[nid]
				step_logit := g_out[kkc_cand_q_base[ci] + depth]
				ds := step_logit - sm.lse
				if math.is_nan(ds) || math.is_inf(ds, 0) { return .Failed, true }
				cand_sum += min(f32(0), ds)
				if depth + 1 < cands[ci].count {
					record_divergence(&out[ci], &eng.w.tok, sm.argmax_id, cands[ci].ids[depth + 1], cands[ci].byte_offs[depth + 1])
				} else {
					record_divergence(&out[ci], &eng.w.tok, sm.argmax_id, eos_id, i32(len(r.candidates[ci])))
				}
			}
			out[ci].log_prob = cand_sum
		}
		out[ci].kkc_log_prob = out[ci].log_prob
		out[ci].has_kkc_log_prob = true
	}

	if r.trace != nil {
		model.trace_record_pass(
			r.trace,
			string(eng.w.model_name_buf[:eng.w.model_name_len]),
			.GPT2_KKC,
			time.duration_nanoseconds(time.tick_since(t_start)),
			tr_gpu_wait, tr_gpu_exec, 1,
			u32(B_k_prompt), u32(n_kkc_nodes), u32(n_cands),
		)
	}

	// Apply exact same KKC-margin Self-LM pruning / skip decision and combine Self-LM scores.
	kept_indices: [model.MAX_CANDIDATES]int
	n_kept, skip_lm := gpt2.select_self_lm_candidates(
		out[:n_cands],
		has_lex_right,
		kept_indices[:n_cands],
		allow_skip = r.allow_self_lm_skip,
	)
	if !skip_lm && n_kept > 0 {
		lm_logits := mem.slice_ptr((^f32)(eng.lm_cache.last_logits_buf->contents()), V)
		_, lm_lse := gpt2.logits_summary(lm_logits)
		if math.is_nan(lm_lse) || math.is_inf(lm_lse, 0) {
			eng.lm_cache.len = 0
			eng.lm_cache.last_logits_valid = false
			invalidate_lm_logits(eng)
			return .Failed, true
		}
		lm_scores: [model.MAX_CANDIDATES]model.Score
		for k in 0 ..< n_kept {
			orig := kept_indices[k]
			lm_scores[k] = model.Score{log_prob = 0, diverge_at = -1}
			if lm_cands[orig].count == 0 {
				continue
			}
			t0 := lm_cands[orig].ids[0]
			d0 := lm_logits[t0] - lm_lse
			if math.is_nan(d0) || math.is_inf(d0, 0) { return .Failed, true }
			cand_sum := min(f32(0), d0)
			right_sum := f32(0)
			split_len := cand_lens[orig]
			steps := max(0, lm_cands[orig].count - 1)
			for depth in 0 ..< steps {
				nid := int(lm_cands[orig].node_ids[depth])
				sm := summaries[n_kkc_nodes + nid]
				step_logit := g_out[slm_cand_q_base[orig] + depth]
				ds := step_logit - sm.lse
				if math.is_nan(ds) || math.is_inf(ds, 0) { return .Failed, true }
				lp_step := min(f32(0), ds)
				if depth + 1 < split_len {
					cand_sum += lp_step
				} else {
					right_sum += lp_step
				}
			}
			tot := eng.self_lm_weight * cand_sum + eng.self_lm_right_weight * right_sum
			if math.is_nan(tot) || math.is_inf(tot, 0) { return .Failed, true }
			lm_scores[k].log_prob = min(f32(0), tot)
		}
		if r.trace != nil {
			model.trace_record_pass(
				r.trace,
				string(eng.w.model_name_buf[:eng.w.model_name_len]),
				.GPT2_Self_LM,
				0, 0, 0, 0,
				u32(B_l_prompt), u32(n_slm_nodes), u32(n_kept),
			)
		}
		if !gpt2.apply_self_lm_scores(out[:n_cands], kept_indices[:n_kept], lm_scores[:n_kept]) {
			return .Failed, true
		}
	}

	return .Done, true
}

@(private)
score_handle :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	if h == nil || len(r.candidates) > model.MAX_CANDIDATES || len(out) < len(r.candidates) {
		return .Failed
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return gpt2.accelerate_adapter().score(eng.fallback_cpu, r, cancel, out)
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

	cfg := eng.w.config
	max_seq := int(cfg.max_seq)
	t_kkc := time.tick_now() if r.trace != nil else time.Tick{}

	// 1. Tokenize all candidates and build shared prefix trie.
	cands: [model.MAX_CANDIDATES]gpt2.Candidate_Tokens
	n_cands := len(r.candidates)
	max_cand_tokens := 0
	min_cand_tokens := max(int)
	max_cand_runes := 0
	for i in 0 ..< n_cands {
		n, ok := gpt2.encode_candidate(&eng.w.tok, r.candidates[i], cands[i].ids[:], cands[i].byte_offs[:])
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
	total_cap := gpt2.effective_total_tokens(max_seq)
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
			if _, trie_ok := gpt2.build_candidate_trie(cands[:n_cands], &eng.trie_nodes, true); !trie_ok {
				return .Failed
			}
			cand_trie_nodes = len(eng.trie_nodes)
		}
	} else {
		kkc_prompt_buf: [gpt2.MAX_ACTIVE_PROMPT]u32
		n_kkc, p_ok := gpt2.build_kkc_prompt(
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
					diverge_at       = 0, // divergence was not computed; do not claim exact greedy argmax
					has_kkc_log_prob = true,
				}
			}
			if eng.self_lm_right_weight > 0 && model.has_lexical_right_context(r.right, r.context_range) && min_cand_tokens > 0 {
				if _, trie_ok := gpt2.build_candidate_trie(cands[:n_cands], &eng.trie_nodes, true); !trie_ok {
					return .Failed
				}
				cand_trie_nodes = len(eng.trie_nodes)
			}
		} else {
			if _, trie_ok := gpt2.build_candidate_trie(cands[:n_cands], &eng.trie_nodes, true); !trie_ok {
				return .Failed
			}
			cand_trie_nodes = len(eng.trie_nodes)

			// Fast path: fuse KKC + Self-LM into ONE GPU forward pass (one weight read, one CB)
			// when both passes are active, on_gpu_complete hook is unset, and either lexical right
			// context is present (no KKC pruning) or combined batch fits within FUSED_MAX_B.
			has_lex_right_f := eng.self_lm_right_weight > 0 && model.has_lexical_right_context(r.right, r.context_range) && min_cand_tokens > 0
			if eng.on_gpu_complete == nil && n_cands > 1 && (eng.self_lm_weight > 0 || has_lex_right_f) && (has_lex_right_f || cand_trie_nodes <= FUSED_MAX_B) {
				lm_prompt_buf: [gpt2.MAX_LM_PROMPT]u32
				n_lm, lm_ok := gpt2.build_self_lm_prompt(
					&eng.w.tok, r.left, max_cand_runes, max_cand_tokens, eng.lm_cache.cap, total_cap, lm_prompt_buf[:],
					r.right, r.context_range, r.context_reserve_tokens,
				)
				if lm_ok && n_lm > 0 {
					r_tok_len := 0
					right_toks: [1024]u32
					if has_lex_right_f {
						right_rune_ends: [model.LINE_MAX_CONTEXT_RUNES]int
						tag_left_ids: [4]u32
						tag_left_len, _ := bpe.encode(&eng.w.tok, gpt2.TAG_LEFT, tag_left_ids[:])
						eff_reserve := min(int(r.context_reserve_tokens), total_cap / 2)
						lm_ctx_budget := max(0, total_cap - max(1 + tag_left_len + max_cand_tokens, eff_reserve))
						n_rt, n_rr, rt_ok := gpt2.encode_right_context(
							&eng.w.tok, r.right, right_toks[:], right_rune_ends[:],
							r.context_range, r.left, lm_ctx_budget,
						)
						if rt_ok && n_rt > 0 {
							r_tok_len = gpt2.choose_right_token_count(
								right_rune_ends[:n_rr], max_cand_tokens, n_lm, total_cap,
								len(cands[0].ids), n_cands, cand_trie_nodes,
								gpt2.self_lm_trie_node_budget(r.context_range),
							)
						}
					}
					if eng.self_lm_weight > 0 || r_tok_len > 0 {
						if rerr := resize(&eng.kkc_trie_nodes, cand_trie_nodes); rerr == nil {
							copy(eng.kkc_trie_nodes[:cand_trie_nodes], eng.trie_nodes[:cand_trie_nodes])

							lm_cands: [model.MAX_CANDIDATES]gpt2.Candidate_Tokens
							for k in 0 ..< n_cands {
								lm_cands[k] = cands[k]
							}
							cand_lens: [model.MAX_CANDIDATES]int
							gpt2.append_right_tokens_to_cands(lm_cands[:n_cands], right_toks[:r_tok_len], cand_lens[:n_cands])
							if _, slm_trie_ok := gpt2.build_candidate_trie(lm_cands[:n_cands], &eng.trie_nodes, false); slm_trie_ok {
								fused_st, handled := try_score_fused_kkc_and_lm(
									eng, r,
									kkc_prompt_buf[:n_kkc], cands[:n_cands], eng.kkc_trie_nodes[:cand_trie_nodes],
									lm_prompt_buf[:n_lm], lm_cands[:n_cands], cand_lens[:n_cands], eng.trie_nodes[:],
									has_lex_right_f, cancel, out[:n_cands], t_kkc,
								)
								if handled {
									if fused_st != .Done {
										return fused_st
									}
									if st := check_stop(cancel, r.deadline); st != .Done {
										return st
									}
									return .Done
								}
							}
							// Fall back to two-pass path: restore KKC trie into eng.trie_nodes.
							resize(&eng.trie_nodes, cand_trie_nodes)
							copy(eng.trie_nodes[:cand_trie_nodes], eng.kkc_trie_nodes[:cand_trie_nodes])
						}
					}
				}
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
			n_kept, skip_lm = gpt2.select_self_lm_candidates(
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
			lm_prompt_buf: [gpt2.MAX_LM_PROMPT]u32
			n_lm, lm_ok := gpt2.build_self_lm_prompt(
				&eng.w.tok, r.left, max_cand_runes, max_cand_tokens, eng.lm_cache.cap, total_cap, lm_prompt_buf[:],
				r.right, r.context_range, r.context_reserve_tokens,
			)
			if lm_ok && n_lm > 0 {
				r_tok_len := 0
				right_toks: [1024]u32
				if has_lex_right {
					right_rune_ends: [model.LINE_MAX_CONTEXT_RUNES]int
					tag_left_ids: [4]u32
					tag_left_len, _ := bpe.encode(&eng.w.tok, gpt2.TAG_LEFT, tag_left_ids[:])
					eff_reserve := min(int(r.context_reserve_tokens), total_cap / 2)
					lm_ctx_budget := max(0, total_cap - max(1 + tag_left_len + max_cand_tokens, eff_reserve))
					n_rt, n_rr, rt_ok := gpt2.encode_right_context(
						&eng.w.tok, r.right, right_toks[:], right_rune_ends[:],
						r.context_range, r.left, lm_ctx_budget,
					)
					if rt_ok && n_rt > 0 {
						r_tok_len = gpt2.choose_right_token_count(
							right_rune_ends[:n_rr], max_cand_tokens, n_lm, total_cap,
							len(cands[0].ids), n_kept, cand_trie_nodes,
							gpt2.self_lm_trie_node_budget(r.context_range),
						)
					}
				}
				if eng.self_lm_weight > 0 || r_tok_len > 0 {
					lm_cands: [model.MAX_CANDIDATES]gpt2.Candidate_Tokens
					lm_strs: [model.MAX_CANDIDATES]string
					for k in 0 ..< n_kept {
						orig := kept_indices[k]
						lm_cands[k] = cands[orig]
						lm_strs[k] = r.candidates[orig]
					}
					cand_lens: [model.MAX_CANDIDATES]int
					gpt2.append_right_tokens_to_cands(lm_cands[:n_kept], right_toks[:r_tok_len], cand_lens[:n_kept])
					if _, trie_ok := gpt2.build_candidate_trie(lm_cands[:n_kept], &eng.trie_nodes, false); !trie_ok {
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
					if !gpt2.apply_self_lm_scores(out[:n_cands], kept_indices[:n_kept], lm_scores[:n_kept]) {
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

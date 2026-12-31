package gpt2

import "base:runtime"
import "core:math"
import "core:sync"
import "core:time"

import "konbu:model"

RANK_DEADLINE_MS :: u16(200)
MAX_LM_PROMPT :: MAX_ACTIVE_PROMPT

Prompt_Cache :: struct {
	cap:               int,
	tokens:            []u32,
	len:               int,
	last_logits_valid: bool,
	k:                 []u16,    // [num_layers * cap * C] per-head asymmetric U16
	v:                 []u16,    // [num_layers * cap * C] per-head asymmetric U16
	kv_scales:         [][4]f32, // [num_layers * cap * nh] {k_min, k_sc, v_min, v_sc}
	last_logits:       []f32,    // [V]
}

Engine :: struct {
	allocator:            runtime.Allocator,
	backend:              Backend,
	w:                    Mapped_Weights,
	self_lm_weight:       f32,
	self_lm_right_weight: f32,

	// Separate prompt KV caches for KKC and Self-LM passes so neither evicts the other.
	kkc_cache:      Prompt_Cache,
	lm_cache:       Prompt_Cache,

	// Candidate trie KV scratch: [num_layers * trie_cap * C] per-head asymmetric U16.
	trie_cap:       int,
	trie_k:         []u16,
	trie_v:         []u16,
	trie_kv_scales: [][4]f32, // [num_layers * trie_cap * nh] {k_min, k_sc, v_min, v_sc}

	// Reusable widening scratch for Accelerate cblas_sgemm and Plain Q8 f64 tiling.
	w_scratch:      []f32,
	x64_scratch:    []#simd[2]f64,

	// Reusable per-batch activation buffers (sized for batch_cap rows).
	batch_cap:      int,
	hidden:         []f32, // [B, C]
	normed:         []f32, // [B, C]
	qkv:            []f32, // [B, 3*C]
	attn_out:       []f32, // [B, C]
	proj_out:       []f32, // [B, C]
	ffn_inner:      []f32, // [B, I]
	head_norm:      []f32, // [B, C]
	head_logits:    []f32, // [B, V]
	batch_tokens:   []u32, // [B]
	batch_pos:      []u32, // [B]

	// Reusable trie structures.
	trie_nodes:     [dynamic]Trie_Node,
	anc_offsets:    [dynamic]int,
	ancestors:      [dynamic]int,

	// Optional test hook invoked after each transformer layer completes (nil in production).
	on_layer_done:      proc(layer: int, userdata: rawptr),
	on_layer_done_data: rawptr,
}

adapter :: proc() -> model.Adapter {
	if DEFAULT_BACKEND == .Accelerate {
		return accelerate_adapter()
	}
	return plain_adapter()
}

accelerate_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name             = ADAPTER_NAME,
		rank_deadline_ms = RANK_DEADLINE_MS,
		open             = open_accelerate,
		close            = close_handle,
		info             = info_handle,
		score            = score_handle,
		fits             = fits_handle,
		generate         = generate_handle,
		score_lm         = score_lm_handle,
		continue_lm      = continue_lm_handle,
	}
}

plain_adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name             = ADAPTER_NAME,
		rank_deadline_ms = RANK_DEADLINE_MS,
		open             = open_plain,
		close            = close_handle,
		info             = info_handle,
		score            = score_handle,
		fits             = fits_handle,
		generate         = generate_handle,
		score_lm         = score_lm_handle,
		continue_lm      = continue_lm_handle,
	}
}

@(private = "file")
open_accelerate :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	return open_with_backend(dir, .Accelerate, allocator)
}

@(private = "file")
open_plain :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	return open_with_backend(dir, .Plain, allocator)
}

@(private = "file")
alloc_prompt_cache :: proc(c: ^Prompt_Cache, cfg: Model_Config, cap_tokens: int, allocator: runtime.Allocator) -> bool {
	nl := int(cfg.num_layers)
	nh := int(cfg.num_heads)
	C := int(cfg.hidden_size)
	V := int(cfg.vocab_size)
	actual_cap := min(cap_tokens, int(cfg.max_seq))
	err: runtime.Allocator_Error
	c.tokens, err = make([]u32, actual_cap, allocator); if err != nil { return false }
	c.k, err = make([]u16, nl * actual_cap * C, allocator); if err != nil { return false }
	c.v, err = make([]u16, nl * actual_cap * C, allocator); if err != nil { return false }
	c.kv_scales, err = make([][4]f32, nl * actual_cap * nh, allocator); if err != nil { return false }
	c.last_logits, err = make([]f32, V, allocator); if err != nil { return false }
	c.cap = actual_cap
	c.len = 0
	c.last_logits_valid = false
	return true
}

@(private = "file")
free_prompt_cache :: proc(c: ^Prompt_Cache, allocator: runtime.Allocator) {
	if c.tokens != nil { delete(c.tokens, allocator); c.tokens = nil }
	if c.k != nil { delete(c.k, allocator); c.k = nil }
	if c.v != nil { delete(c.v, allocator); c.v = nil }
	if c.kv_scales != nil { delete(c.kv_scales, allocator); c.kv_scales = nil }
	if c.last_logits != nil { delete(c.last_logits, allocator); c.last_logits = nil }
	c.cap = 0
	c.len = 0
	c.last_logits_valid = false
}

@(private)
ensure_trie_capacity :: proc(eng: ^Engine, needed: int) -> bool {
	if needed <= eng.trie_cap {
		return true
	}
	new_cap := max(needed, max(256, eng.trie_cap * 2))
	cfg := eng.w.config
	total := int(cfg.num_layers) * new_cap * int(cfg.hidden_size)
	total_sc := int(cfg.num_layers) * new_cap * int(cfg.num_heads)
	nk, ek := make([]u16, total, eng.allocator)
	if ek != nil { return false }
	nv, ev := make([]u16, total, eng.allocator)
	if ev != nil { delete(nk, eng.allocator); return false }
	nsc, esc := make([][4]f32, total_sc, eng.allocator)
	if esc != nil { delete(nk, eng.allocator); delete(nv, eng.allocator); return false }
	if eng.trie_k != nil { delete(eng.trie_k, eng.allocator) }
	if eng.trie_v != nil { delete(eng.trie_v, eng.allocator) }
	if eng.trie_kv_scales != nil { delete(eng.trie_kv_scales, eng.allocator) }
	eng.trie_k = nk
	eng.trie_v = nv
	eng.trie_kv_scales = nsc
	eng.trie_cap = new_cap
	return true
}

@(private = "file")
free_batch_scratch :: proc(eng: ^Engine) {
	a := eng.allocator
	if eng.hidden != nil { delete(eng.hidden, a); eng.hidden = nil }
	if eng.normed != nil { delete(eng.normed, a); eng.normed = nil }
	if eng.qkv != nil { delete(eng.qkv, a); eng.qkv = nil }
	if eng.attn_out != nil { delete(eng.attn_out, a); eng.attn_out = nil }
	if eng.proj_out != nil { delete(eng.proj_out, a); eng.proj_out = nil }
	if eng.ffn_inner != nil { delete(eng.ffn_inner, a); eng.ffn_inner = nil }
	if eng.head_norm != nil { delete(eng.head_norm, a); eng.head_norm = nil }
	if eng.head_logits != nil { delete(eng.head_logits, a); eng.head_logits = nil }
	if eng.batch_tokens != nil { delete(eng.batch_tokens, a); eng.batch_tokens = nil }
	if eng.batch_pos != nil { delete(eng.batch_pos, a); eng.batch_pos = nil }
	eng.batch_cap = 0
}

@(private)
ensure_batch_scratch :: proc(eng: ^Engine, needed: int) -> bool {
	if needed <= eng.batch_cap {
		return true
	}
	free_batch_scratch(eng)
	a := eng.allocator
	cfg := eng.w.config
	B := max(needed, 256)
	C := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	V := int(cfg.vocab_size)

	err: runtime.Allocator_Error
	eng.hidden, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.normed, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.qkv, err = make([]f32, B * 3 * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.attn_out, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.proj_out, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.ffn_inner, err = make([]f32, B * I, a); if err != nil { free_batch_scratch(eng); return false }
	eng.head_norm, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.head_logits, err = make([]f32, B * V, a); if err != nil { free_batch_scratch(eng); return false }
	eng.batch_tokens, err = make([]u32, B, a); if err != nil { free_batch_scratch(eng); return false }
	eng.batch_pos, err = make([]u32, B, a); if err != nil { free_batch_scratch(eng); return false }
	eng.batch_cap = B
	return true
}

open_with_backend :: proc(dir: string, backend: Backend, allocator := context.allocator) -> (model.Handle, model.Error) {
	w, err := open_weights(dir, allocator)
	if err != .None {
		return nil, err
	}

	eng, aerr := new(Engine, allocator)
	if aerr != nil {
		close_weights(&w)
		return nil, .Memory
	}
	eng.allocator = allocator
	eng.backend = backend
	eng.w = w
	eng.self_lm_weight = DEFAULT_SELF_LM_WEIGHT
	eng.self_lm_right_weight = DEFAULT_SELF_LM_RIGHT_WEIGHT

	published := false
	defer if !published {
		destroy_engine(eng)
	}

	cfg := eng.w.config
	max_k := max(int(cfg.hidden_size), int(cfg.intermediate_size))
	ws, wserr := make([]f32, SGEMM_BLOCK_N * max_k, allocator)
	if wserr != nil {
		return nil, .Memory
	}
	eng.w_scratch = ws
	if backend == .Plain {
		xs, xserr := make([]#simd[2]f64, 8 * (max_k / 2), allocator)
		if xserr != nil {
			return nil, .Memory
		}
		eng.x64_scratch = xs
	}

	if !alloc_prompt_cache(&eng.kkc_cache, cfg, MAX_ACTIVE_PROMPT, allocator) {
		return nil, .Memory
	}
	if !alloc_prompt_cache(&eng.lm_cache, cfg, MAX_LM_PROMPT, allocator) {
		return nil, .Memory
	}
	if !ensure_trie_capacity(eng, 256) || !ensure_batch_scratch(eng, 320) {
		return nil, .Memory
	}

	tn_err: runtime.Allocator_Error
	eng.trie_nodes, tn_err = make([dynamic]Trie_Node, 0, 256, allocator)
	if tn_err != nil {
		return nil, .Memory
	}
	eng.anc_offsets, tn_err = make([dynamic]int, 0, 256, allocator)
	if tn_err != nil {
		return nil, .Memory
	}
	eng.ancestors, tn_err = make([dynamic]int, 0, 1024, allocator)
	if tn_err != nil {
		return nil, .Memory
	}

	published = true
	return model.Handle(eng), .None
}

destroy_engine :: proc(eng: ^Engine) {
	if eng == nil {
		return
	}
	a := eng.allocator
	free_batch_scratch(eng)
	free_prompt_cache(&eng.kkc_cache, a)
	free_prompt_cache(&eng.lm_cache, a)
	if eng.trie_k != nil { delete(eng.trie_k, a); eng.trie_k = nil }
	if eng.trie_v != nil { delete(eng.trie_v, a); eng.trie_v = nil }
	if eng.trie_kv_scales != nil { delete(eng.trie_kv_scales, a); eng.trie_kv_scales = nil }
	if eng.w_scratch != nil { delete(eng.w_scratch, a); eng.w_scratch = nil }
	if eng.x64_scratch != nil { delete(eng.x64_scratch, a); eng.x64_scratch = nil }
	delete(eng.trie_nodes)
	delete(eng.anc_offsets)
	delete(eng.ancestors)
	close_weights(&eng.w)
	free(eng, a)
}

set_self_lm_weight :: proc(h: model.Handle, w: f32) {
	if h == nil { return }
	eng := (^Engine)(h)
	if math.is_nan(w) || math.is_inf(w, 0) || w < 0 {
		eng.self_lm_weight = 0
		return
	}
	eng.self_lm_weight = w
}

set_self_lm_right_weight :: proc(h: model.Handle, w: f32) {
	if h == nil { return }
	eng := (^Engine)(h)
	if math.is_nan(w) || math.is_inf(w, 0) || w < 0 {
		eng.self_lm_right_weight = 0
		return
	}
	eng.self_lm_right_weight = w
}

@(private = "file")
close_handle :: proc(h: model.Handle) {
	destroy_engine((^Engine)(h))
}

@(private = "file")
info_handle :: proc(h: model.Handle) -> model.Info {
	if h == nil {
		return model.Info{}
	}
	eng := (^Engine)(h)
	return model.Info{
		name                   = string(eng.w.model_name_buf[:eng.w.model_name_len]),
		max_tokens             = effective_total_tokens(int(eng.w.config.max_seq)),
		weights_bytes          = eng.w.mapped_bytes,
		backend                = "accelerate" if eng.backend == .Accelerate else "plain",
		rank_deadline_ms       = RANK_DEADLINE_MS,
		supports_right_context = eng.self_lm_right_weight > 0,
	}
}

@(private = "file")
fits_handle :: proc(h: model.Handle, r: model.Request) -> bool {
	if h == nil {
		return false
	}
	eng := (^Engine)(h)
	return request_fits(&eng.w.tok, eng.kkc_cache.cap, int(eng.w.config.max_seq), r)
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
layer_norm_f16 :: proc(dst, src: []f32, w, b: []f16, B, C: int, eps: f32) {
	for row in 0 ..< B {
		xr := src[row * C : (row + 1) * C]
		or := dst[row * C : (row + 1) * C]
		sum := f64(0)
		for i in 0 ..< C {
			sum += f64(xr[i])
		}
		mean := sum / f64(C)
		var_sum := f64(0)
		for i in 0 ..< C {
			d := f64(xr[i]) - mean
			var_sum += d * d
		}
		inv_std := f32(1.0 / math.sqrt(var_sum / f64(C) + f64(eps)))
		mf := f32(mean)
		for i in 0 ..< C {
			or[i] = (xr[i] - mf) * inv_std * f32(w[i]) + f32(b[i])
		}
	}
}

// Quantize one attention head of `hd` f32 values to asymmetric 16-bit u16 + (min, scale).
// Propagates NaN into returned (min, scale) if any element is NaN or +/-Inf.
@(private = "file")
quantize_head_u16 :: proc(src: []f32, dst: []u16) -> (mn: f32, sc: f32) {
	if len(src) == 0 {
		return 0, 0
	}
	lo := src[0]
	hi := src[0]
	for v in src {
		if math.is_nan(v) || math.is_inf(v, 0) {
			for i in 0 ..< len(dst) { dst[i] = 0 }
			return math.nan_f32(), math.nan_f32()
		}
		if v < lo { lo = v }
		if v > hi { hi = v }
	}
	span := hi - lo
	if span <= f32(1e-30) {
		for i in 0 ..< len(dst) { dst[i] = 0 }
		return lo, 0
	}
	inv := f32(65535.0) / span
	for i in 0 ..< len(dst) {
		q := math.round_f32(clamp((src[i] - lo) * inv, f32(0), f32(65535.0)))
		dst[i] = u16(q)
	}
	return lo, span / f32(65535.0)
}

// gelu_pytorch_tanh matches PyTorch nn.functional.gelu(..., approximate="tanh").
@(private = "file")
gelu_tanh_inplace :: proc(x: []f32) {
	SQRT_2_OVER_PI :: f32(0.7978845608028654)
	for i in 0 ..< len(x) {
		v := x[i]
		inner := SQRT_2_OVER_PI * (v + 0.044715 * v * v * v)
		x[i] = 0.5 * v * (1.0 + math.tanh(inner))
	}
}

@(private)
append_trie_ancestors :: proc(eng: ^Engine, start_nid: int) -> bool {
	n := len(eng.trie_nodes)
	if start_nid >= n {
		return true
	}
	chain: [256]int
	for ni in start_nid ..< n {
		if _, err := append(&eng.anc_offsets, len(eng.ancestors)); err != nil {
			return false
		}
		cur := i32(ni)
		cnt := 0
		for cur >= 0 && cnt < len(chain) {
			chain[cnt] = int(cur)
			cnt += 1
			cur = eng.trie_nodes[cur].parent
		}
		for k := cnt - 1; k >= 0; k -= 1 {
			if _, err := append(&eng.ancestors, chain[k]); err != nil {
				return false
			}
		}
	}
	return true
}

@(private)
build_trie_ancestors :: proc(eng: ^Engine) -> bool {
	clear(&eng.anc_offsets)
	clear(&eng.ancestors)
	return append_trie_ancestors(eng, 0)
}

@(private)
run_layers_unified :: proc(
	eng: ^Engine,
	cache: ^Prompt_Cache,
	B_prompt: int,
	n_nodes: int,
	start_pos: int,
	prompt_len: int,
	cancel: ^u32,
	deadline: time.Tick,
	trie_node_offset := 0,
) -> model.Status {
	B_total := B_prompt + n_nodes
	if B_total == 0 {
		return .Done
	}
	cfg := eng.w.config
	C := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	nh := int(cfg.num_heads)
	hd := int(cfg.head_dim)
	nl := int(cfg.num_layers)
	scale := f32(1.0 / math.sqrt(f64(hd)))
	prompt_stride := cache.cap * C
	trie_stride := eng.trie_cap * C
	prompt_scale_stride := cache.cap * nh
	trie_scale_stride := eng.trie_cap * nh

	// 1. Token + positional embedding -> hidden [B_total, C].
	wte_m := eng.w.wte_mat
	for b in 0 ..< B_total {
		tid := int(eng.batch_tokens[b])
		pos := int(eng.batch_pos[b])
		wpe_row := eng.w.wpe[pos * C : (pos + 1) * C]
		dst := eng.hidden[b * C : (b + 1) * C]
		switch wte_m.dtype {
		case .F16:
			wte_row := wte_m.f16_data[tid * C : (tid + 1) * C]
			for c in 0 ..< C {
				dst[c] = f32(wte_row[c]) + f32(wpe_row[c])
			}
		case .Q8_G64:
			n_groups := C / Q8_GROUP_SIZE
			q_row := wte_m.q8_data[tid * C : (tid + 1) * C]
			s_row := wte_m.q8_scales[tid * n_groups : (tid + 1) * n_groups]
			b_row := wte_m.q8_biases[tid * n_groups : (tid + 1) * n_groups]
			for g in 0 ..< n_groups {
				sc := f32(s_row[g])
				bi := f32(b_row[g])
				k0 := g * Q8_GROUP_SIZE
				for j in 0 ..< Q8_GROUP_SIZE {
					dst[k0 + j] = (f32(q_row[k0 + j]) * sc + bi) + f32(wpe_row[k0 + j])
				}
			}
		case .Q6_G64:
			n_groups := C / Q6_GROUP_SIZE
			s_row := wte_m.q8_scales[tid * n_groups : (tid + 1) * n_groups]
			b_row := wte_m.q8_biases[tid * n_groups : (tid + 1) * n_groups]
			for g in 0 ..< n_groups {
				sc := f32(s_row[g])
				bi := f32(b_row[g])
				grp_off := (tid * n_groups + g) * Q6_GROUP_BYTES
				grp := wte_m.q6_data[grp_off : grp_off + Q6_GROUP_BYTES]
				k0 := g * Q6_GROUP_SIZE
				for j in 0 ..< Q6_GROUP_SIZE {
					dst[k0 + j] = (f32(unpack_q6_val(grp, j)) * sc + bi) + f32(wpe_row[k0 + j])
				}
			}
		}
	}

	// 2. Transformer layers.
	for l in 0 ..< nl {
		if st := check_stop(cancel, deadline); st != .Done {
			return st
		}
		lw := &eng.w.layers[l]
		pk := cache.k[l * prompt_stride : (l + 1) * prompt_stride]
		pv := cache.v[l * prompt_stride : (l + 1) * prompt_stride]
		ps := cache.kv_scales[l * prompt_scale_stride : (l + 1) * prompt_scale_stride]
		tk := eng.trie_k[l * trie_stride : (l + 1) * trie_stride]
		tv := eng.trie_v[l * trie_stride : (l + 1) * trie_stride]
		ts := eng.trie_kv_scales[l * trie_scale_stride : (l + 1) * trie_scale_stride]

		// 2a. Pre-attention LayerNorm + fused QKV projection.
		layer_norm_f16(eng.normed[:B_total * C], eng.hidden[:B_total * C], lw.ln1_w, lw.ln1_b, B_total, C, cfg.norm_eps)
		linear_matrix_bias(eng.backend, eng.normed[:B_total * C], lw.c_attn_w, lw.c_attn_b, eng.qkv[:B_total * 3 * C], eng.w_scratch, B_total, 3 * C, C, eng.x64_scratch)

		// 2b. Store K and V into prompt / trie KV caches (per-head 16-bit asymmetric U16 storage, f32 math).
		for b in 0 ..< B_total {
			qkv_row := eng.qkv[b * 3 * C : (b + 1) * 3 * C]
			k_src := qkv_row[C : 2 * C]
			v_src := qkv_row[2 * C : 3 * C]
			if b < B_prompt {
				slot := start_pos + b
				pk_dst := pk[slot * C : (slot + 1) * C]
				pv_dst := pv[slot * C : (slot + 1) * C]
				for h in 0 ..< nh {
					kmn, ksc := quantize_head_u16(k_src[h * hd : (h + 1) * hd], pk_dst[h * hd : (h + 1) * hd])
					vmn, vsc := quantize_head_u16(v_src[h * hd : (h + 1) * hd], pv_dst[h * hd : (h + 1) * hd])
					ps[slot * nh + h] = {kmn, ksc, vmn, vsc}
				}
			} else {
				nid := trie_node_offset + (b - B_prompt)
				tk_dst := tk[nid * C : (nid + 1) * C]
				tv_dst := tv[nid * C : (nid + 1) * C]
				for h in 0 ..< nh {
					kmn, ksc := quantize_head_u16(k_src[h * hd : (h + 1) * hd], tk_dst[h * hd : (h + 1) * hd])
					vmn, vsc := quantize_head_u16(v_src[h * hd : (h + 1) * hd], tv_dst[h * hd : (h + 1) * hd])
					ts[nid * nh + h] = {kmn, ksc, vmn, vsc}
				}
			}
		}

		// 2c. Causal / tree multi-head attention (online softmax).
		for b in 0 ..< B_total {
			q_row := eng.qkv[b * 3 * C : b * 3 * C + C]
			out_row := eng.attn_out[b * C : (b + 1) * C]
			is_prompt := b < B_prompt
			p_end := (start_pos + b + 1) if is_prompt else prompt_len

			anc_slice: []int
			if !is_prompt {
				nid := trie_node_offset + (b - B_prompt)
				anc_len := int(eng.trie_nodes[nid].depth) + 1
				off := eng.anc_offsets[nid]
				anc_slice = eng.ancestors[off : off + anc_len]
			}

			for h in 0 ..< nh {
				qh := q_row[h * hd : (h + 1) * hd]
				oh := out_row[h * hd : (h + 1) * hd]
				q_sum := f32(0)
				for d in 0 ..< hd {
					oh[d] = 0
					q_sum += qh[d]
				}
				m := f32(-1e30)
				denom := f32(0)
				acc_vb := f32(0)

				// Prompt keys [0 ..< p_end].
				for t in 0 ..< p_end {
					kh := pk[t * C + h * hd : t * C + (h + 1) * hd]
					vh := pv[t * C + h * hd : t * C + (h + 1) * hd]
					sv := ps[t * nh + h]
					dot := f32(0)
					for d in 0 ..< hd {
						dot += qh[d] * f32(kh[d])
					}
					sc := (sv[0] * q_sum + dot * sv[1]) * scale
					m_new := max(m, sc)
					alpha := math.exp_f32(m - m_new)
					prob := math.exp_f32(sc - m_new)
					denom = denom * alpha + prob
					acc_vb = acc_vb * alpha + prob * sv[2]
					pv_s := prob * sv[3]
					for d in 0 ..< hd {
						oh[d] = oh[d] * alpha + pv_s * f32(vh[d])
					}
					m = m_new
				}

				// Trie ancestor keys (if trie row).
				for anc_nid in anc_slice {
					kh := tk[anc_nid * C + h * hd : anc_nid * C + (h + 1) * hd]
					vh := tv[anc_nid * C + h * hd : anc_nid * C + (h + 1) * hd]
					sv := ts[anc_nid * nh + h]
					dot := f32(0)
					for d in 0 ..< hd {
						dot += qh[d] * f32(kh[d])
					}
					sc := (sv[0] * q_sum + dot * sv[1]) * scale
					m_new := max(m, sc)
					alpha := math.exp_f32(m - m_new)
					prob := math.exp_f32(sc - m_new)
					denom = denom * alpha + prob
					acc_vb = acc_vb * alpha + prob * sv[2]
					pv_s := prob * sv[3]
					for d in 0 ..< hd {
						oh[d] = oh[d] * alpha + pv_s * f32(vh[d])
					}
					m = m_new
				}

				inv_d := f32(1.0) / denom
				for d in 0 ..< hd {
					oh[d] = (oh[d] + acc_vb) * inv_d
				}
			}
		}

		// 2d. Output projection + residual.
		linear_matrix_bias(eng.backend, eng.attn_out[:B_total * C], lw.c_proj_w, lw.c_proj_b, eng.proj_out[:B_total * C], eng.w_scratch, B_total, C, C, eng.x64_scratch)
		for i in 0 ..< B_total * C {
			eng.hidden[i] += eng.proj_out[i]
		}

		// 2e. Pre-MLP LayerNorm + MLP (c_fc -> GELU tanh -> c_proj) + residual.
		layer_norm_f16(eng.normed[:B_total * C], eng.hidden[:B_total * C], lw.ln2_w, lw.ln2_b, B_total, C, cfg.norm_eps)
		linear_matrix_bias(eng.backend, eng.normed[:B_total * C], lw.mlp_fc_w, lw.mlp_fc_b, eng.ffn_inner[:B_total * I], eng.w_scratch, B_total, I, C, eng.x64_scratch)
		gelu_tanh_inplace(eng.ffn_inner[:B_total * I])
		linear_matrix_bias(eng.backend, eng.ffn_inner[:B_total * I], lw.mlp_proj_w, lw.mlp_proj_b, eng.proj_out[:B_total * C], eng.w_scratch, B_total, C, I, eng.x64_scratch)
		for i in 0 ..< B_total * C {
			eng.hidden[i] += eng.proj_out[i]
		}
		if eng.on_layer_done != nil {
			eng.on_layer_done(l, eng.on_layer_done_data)
		}
	}

	if st := check_stop(cancel, deadline); st != .Done {
		return st
	}
	return .Done
}

// forward_raw_tokens runs a raw token sequence and returns final-token logits (for parity checks).
forward_raw_tokens :: proc(eng: ^Engine, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	if eng == nil || len(tokens) == 0 || len(tokens) > eng.kkc_cache.cap {
		return false
	}
	cfg := eng.w.config
	V := int(cfg.vocab_size)
	C := int(cfg.hidden_size)
	if len(out_logits) < V {
		return false
	}
	for t in tokens {
		if t >= cfg.vocab_size {
			return false
		}
	}

	cache := &eng.kkc_cache
	lcp := 0
	if reuse_cache {
		lim := min(cache.len, len(tokens))
		for lcp < lim && cache.tokens[lcp] == tokens[lcp] {
			lcp += 1
		}
		if lcp == len(tokens) && lcp == cache.len && cache.last_logits_valid {
			copy(out_logits[:V], cache.last_logits[:V])
			return true
		}
	}

	start_pos := lcp
	if start_pos == len(tokens) {
		start_pos = len(tokens) - 1
	}
	B_prompt := len(tokens) - start_pos
	if !ensure_batch_scratch(eng, B_prompt) {
		return false
	}
	for b in 0 ..< B_prompt {
		eng.batch_tokens[b] = tokens[start_pos + b]
		eng.batch_pos[b] = u32(start_pos + b)
	}
	cache.len = start_pos
	cache.last_logits_valid = false
	st := run_layers_unified(eng, cache, B_prompt, 0, start_pos, len(tokens), nil, time.Tick{})
	if st != .Done {
		return false
	}

	last_h := eng.hidden[(B_prompt - 1) * C : B_prompt * C]
	layer_norm_f16(eng.head_norm[:C], last_h, eng.w.ln_f_w, eng.w.ln_f_b, 1, C, cfg.norm_eps)
	linear_matrix(eng.backend, eng.head_norm[:C], eng.w.wte_mat, cache.last_logits[:V], eng.w_scratch, 1, V, C, eng.x64_scratch)
	copy(cache.tokens[:len(tokens)], tokens)
	cache.len = len(tokens)
	cache.last_logits_valid = true
	copy(out_logits[:V], cache.last_logits[:V])
	return true
}

package zenz

import "base:runtime"
import "core:sync"
import "core:time"

import "konbu:model"
import "konbu:model/bpe"

RANK_DEADLINE_MS :: u16(60)

Engine :: struct {
	allocator:            runtime.Allocator,
	backend:              Backend,
	w:                    Mapped_Weights,

	// Precomputed RoPE tables [max_seq, head_dim / 2].
	rope_cos:             []f32,
	rope_sin:             []f32,

	// Prompt KV cache: [num_layers * max_seq * kv_dim] each for K and V.
	prompt_k:             []f32,
	prompt_v:             []f32,
	cached_prompt_tokens: []u32,
	cached_prompt_len:    int,
	cached_last_logits:   []f32, // [vocab_size]

	// Candidate trie KV scratch: [num_layers * trie_cap * kv_dim] each.
	trie_cap:             int,
	trie_k:               []f32,
	trie_v:               []f32,

	// Reusable per-batch scratch buffers (sized for batch_cap rows).
	batch_cap:            int,
	residual:             []f32, // [B, S*H]
	hidden:               []f32, // [B, H]
	normed:               []f32, // [B, H]
	branch:               []f32, // [B, H]
	write_gates:          []f32, // [B, S]
	router_norm:          []f32, // [B, S*H]
	router_gates:         []f32, // [B, 2*S]
	engram_mem:           []f32, // [B, EW]
	engram_val:           []f32, // [B, H]
	engram_q:             []f32, // [B, GW]
	engram_k:             []f32, // [B, GW]
	engram_slots:         [][3]u32,
	attn_q:               []f32, // [B, H]
	attn_k:               []f32, // [B, KV]
	attn_v:               []f32, // [B, KV]
	attn_out:             []f32, // [B, H]
	attn_scores:          []f32, // [max_seq]
	ffn_gate:             []f32, // [B, I]
	ffn_up:               []f32, // [B, I]
	moe_router:           []f32, // [B, E]
	moe_in:               []f32, // [B, H]
	moe_out:              []f32, // [B, H]
	moe_routes:           []u8,  // [B]
	moe_indices:          []int, // [B]
	head_mean:            []f32, // [B, H]
	head_norm:            []f32, // [B, H]
	level_logits:         []f32, // [B, V]

	// Reusable trie working storage.
	trie_nodes:           [dynamic]Trie_Node,
	level_nodes:          [dynamic]int,
	level_tokens:         [dynamic]u32,
	level_ancestors:      [dynamic]int,

	// Optional test hook invoked after each trie level (used to verify cancel within 1 level).
	on_trie_level:        proc(level: int, userdata: rawptr),
	on_trie_level_data:   rawptr,
	last_trie_levels_run: int,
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
ensure_trie_capacity :: proc(eng: ^Engine, needed: int) -> bool {
	if needed <= eng.trie_cap {
		return true
	}
	new_cap := max(needed, max(128, eng.trie_cap * 2))
	cfg := eng.w.config
	kv_dim := int(cfg.num_kv_heads * cfg.head_dim)
	total := int(cfg.num_layers) * new_cap * kv_dim

	new_k, err_k := make([]f32, total, eng.allocator)
	if err_k != nil {
		return false
	}
	new_v, err_v := make([]f32, total, eng.allocator)
	if err_v != nil {
		delete(new_k, eng.allocator)
		return false
	}

	if eng.trie_k != nil {
		// Copy existing per-layer trie slices if we grew mid-request.
		old_stride := eng.trie_cap * kv_dim
		new_stride := new_cap * kv_dim
		for l in 0 ..< int(cfg.num_layers) {
			copy(new_k[l * new_stride : l * new_stride + old_stride], eng.trie_k[l * old_stride : (l + 1) * old_stride])
			copy(new_v[l * new_stride : l * new_stride + old_stride], eng.trie_v[l * old_stride : (l + 1) * old_stride])
		}
		delete(eng.trie_k, eng.allocator)
		delete(eng.trie_v, eng.allocator)
	}
	eng.trie_k = new_k
	eng.trie_v = new_v
	eng.trie_cap = new_cap
	return true
}

@(private = "file")
free_batch_scratch :: proc(eng: ^Engine) {
	a := eng.allocator
	if eng.residual != nil { delete(eng.residual, a); eng.residual = nil }
	if eng.hidden != nil { delete(eng.hidden, a); eng.hidden = nil }
	if eng.normed != nil { delete(eng.normed, a); eng.normed = nil }
	if eng.branch != nil { delete(eng.branch, a); eng.branch = nil }
	if eng.write_gates != nil { delete(eng.write_gates, a); eng.write_gates = nil }
	if eng.router_norm != nil { delete(eng.router_norm, a); eng.router_norm = nil }
	if eng.router_gates != nil { delete(eng.router_gates, a); eng.router_gates = nil }
	if eng.engram_mem != nil { delete(eng.engram_mem, a); eng.engram_mem = nil }
	if eng.engram_val != nil { delete(eng.engram_val, a); eng.engram_val = nil }
	if eng.engram_q != nil { delete(eng.engram_q, a); eng.engram_q = nil }
	if eng.engram_k != nil { delete(eng.engram_k, a); eng.engram_k = nil }
	if eng.engram_slots != nil { delete(eng.engram_slots, a); eng.engram_slots = nil }
	if eng.attn_q != nil { delete(eng.attn_q, a); eng.attn_q = nil }
	if eng.attn_k != nil { delete(eng.attn_k, a); eng.attn_k = nil }
	if eng.attn_v != nil { delete(eng.attn_v, a); eng.attn_v = nil }
	if eng.attn_out != nil { delete(eng.attn_out, a); eng.attn_out = nil }
	if eng.ffn_gate != nil { delete(eng.ffn_gate, a); eng.ffn_gate = nil }
	if eng.ffn_up != nil { delete(eng.ffn_up, a); eng.ffn_up = nil }
	if eng.moe_router != nil { delete(eng.moe_router, a); eng.moe_router = nil }
	if eng.moe_in != nil { delete(eng.moe_in, a); eng.moe_in = nil }
	if eng.moe_out != nil { delete(eng.moe_out, a); eng.moe_out = nil }
	if eng.moe_routes != nil { delete(eng.moe_routes, a); eng.moe_routes = nil }
	if eng.moe_indices != nil { delete(eng.moe_indices, a); eng.moe_indices = nil }
	if eng.head_mean != nil { delete(eng.head_mean, a); eng.head_mean = nil }
	if eng.head_norm != nil { delete(eng.head_norm, a); eng.head_norm = nil }
	if eng.level_logits != nil { delete(eng.level_logits, a); eng.level_logits = nil }
	eng.batch_cap = 0
}

@(private = "file")
alloc_batch_scratch :: proc(eng: ^Engine, batch_cap: int) -> bool {
	if batch_cap <= eng.batch_cap {
		return true
	}
	free_batch_scratch(eng)

	a := eng.allocator
	cfg := eng.w.config
	B := batch_cap
	H := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	S := int(cfg.num_streams)
	KV := int(cfg.num_kv_heads * cfg.head_dim)
	EW := max(1, int(cfg.engram_dims[0] + cfg.engram_dims[1] + cfg.engram_dims[2]))
	GW := max(1, int(cfg.engram_gate_width))
	E := max(1, int(cfg.num_experts))
	V := int(cfg.vocab_size)
	// Level logits need at most MAX_CANDIDATES rows (prompt prefill only computes 1 row).
	logits_rows := max(model.MAX_CANDIDATES, min(B, model.MAX_CANDIDATES))

	err: runtime.Allocator_Error
	eng.residual, err = make([]f32, B * S * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.hidden, err = make([]f32, B * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.normed, err = make([]f32, B * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.branch, err = make([]f32, B * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.write_gates, err = make([]f32, B * S, a); if err != nil { free_batch_scratch(eng); return false }
	eng.router_norm, err = make([]f32, B * S * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.router_gates, err = make([]f32, B * 2 * S, a); if err != nil { free_batch_scratch(eng); return false }
	eng.engram_mem, err = make([]f32, B * EW, a); if err != nil { free_batch_scratch(eng); return false }
	eng.engram_val, err = make([]f32, B * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.engram_q, err = make([]f32, B * GW, a); if err != nil { free_batch_scratch(eng); return false }
	eng.engram_k, err = make([]f32, B * GW, a); if err != nil { free_batch_scratch(eng); return false }
	eng.engram_slots, err = make([][3]u32, B, a); if err != nil { free_batch_scratch(eng); return false }
	eng.attn_q, err = make([]f32, B * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.attn_k, err = make([]f32, B * KV, a); if err != nil { free_batch_scratch(eng); return false }
	eng.attn_v, err = make([]f32, B * KV, a); if err != nil { free_batch_scratch(eng); return false }
	eng.attn_out, err = make([]f32, B * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.ffn_gate, err = make([]f32, B * I, a); if err != nil { free_batch_scratch(eng); return false }
	eng.ffn_up, err = make([]f32, B * I, a); if err != nil { free_batch_scratch(eng); return false }
	eng.moe_router, err = make([]f32, B * E, a); if err != nil { free_batch_scratch(eng); return false }
	eng.moe_in, err = make([]f32, B * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.moe_out, err = make([]f32, B * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.moe_routes, err = make([]u8, B, a); if err != nil { free_batch_scratch(eng); return false }
	eng.moe_indices, err = make([]int, B, a); if err != nil { free_batch_scratch(eng); return false }
	eng.head_mean, err = make([]f32, B * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.head_norm, err = make([]f32, B * H, a); if err != nil { free_batch_scratch(eng); return false }
	eng.level_logits, err = make([]f32, logits_rows * V, a); if err != nil { free_batch_scratch(eng); return false }
	eng.batch_cap = B
	return true
}

open_with_backend :: proc(dir: string, backend: Backend, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	w, werr := open_weights(dir, allocator)
	if werr != .None {
		return nil, werr
	}

	eng, aerr := new(Engine, allocator)
	if aerr != nil {
		close_weights(&w)
		return nil, .Memory
	}
	eng.allocator = allocator
	eng.backend = backend
	eng.w = w

	published := false
	defer if !published {
		destroy_engine(eng)
	}

	cfg := eng.w.config
	max_seq := int(cfg.max_seq)
	half_hd := int(cfg.head_dim) / 2
	kv_dim := int(cfg.num_kv_heads * cfg.head_dim)
	nl := int(cfg.num_layers)
	V := int(cfg.vocab_size)

	err: runtime.Allocator_Error
	eng.rope_cos, err = make([]f32, max_seq * half_hd, allocator); if err != nil { return nil, .Memory }
	eng.rope_sin, err = make([]f32, max_seq * half_hd, allocator); if err != nil { return nil, .Memory }
	build_rope_tables(eng.rope_cos, eng.rope_sin, max_seq, int(cfg.head_dim), cfg.rope_base)

	eng.prompt_k, err = make([]f32, nl * max_seq * kv_dim, allocator); if err != nil { return nil, .Memory }
	eng.prompt_v, err = make([]f32, nl * max_seq * kv_dim, allocator); if err != nil { return nil, .Memory }
	eng.cached_prompt_tokens, err = make([]u32, max_seq, allocator); if err != nil { return nil, .Memory }
	eng.cached_last_logits, err = make([]f32, V, allocator); if err != nil { return nil, .Memory }
	eng.attn_scores, err = make([]f32, max_seq, allocator); if err != nil { return nil, .Memory }

	if !ensure_trie_capacity(eng, 256) {
		return nil, .Memory
	}
	if !alloc_batch_scratch(eng, max(max_seq, model.MAX_CANDIDATES)) {
		return nil, .Memory
	}

	eng.trie_nodes = make([dynamic]Trie_Node, 0, 256, allocator)
	eng.level_nodes = make([dynamic]int, 0, model.MAX_CANDIDATES, allocator)
	eng.level_tokens = make([dynamic]u32, 0, model.MAX_CANDIDATES, allocator)
	eng.level_ancestors = make([dynamic]int, 0, model.MAX_CANDIDATES * 32, allocator)

	published = true
	return model.Handle(eng), .None
}

destroy_engine :: proc(eng: ^Engine) {
	if eng == nil {
		return
	}
	a := eng.allocator
	free_batch_scratch(eng)
	if eng.rope_cos != nil { delete(eng.rope_cos, a) }
	if eng.rope_sin != nil { delete(eng.rope_sin, a) }
	if eng.prompt_k != nil { delete(eng.prompt_k, a) }
	if eng.prompt_v != nil { delete(eng.prompt_v, a) }
	if eng.cached_prompt_tokens != nil { delete(eng.cached_prompt_tokens, a) }
	if eng.cached_last_logits != nil { delete(eng.cached_last_logits, a) }
	if eng.attn_scores != nil { delete(eng.attn_scores, a) }
	if eng.trie_k != nil { delete(eng.trie_k, a) }
	if eng.trie_v != nil { delete(eng.trie_v, a) }
	delete(eng.trie_nodes)
	delete(eng.level_nodes)
	delete(eng.level_tokens)
	delete(eng.level_ancestors)
	close_weights(&eng.w)
	free(eng, a)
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
		name             = string(eng.w.model_name_buf[:eng.w.model_name_len]),
		max_tokens       = int(eng.w.config.max_seq),
		weights_bytes    = eng.w.mapped_bytes,
		backend          = "accelerate" if eng.backend == .Accelerate else "plain",
		rank_deadline_ms = RANK_DEADLINE_MS,
	}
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

// run_prompt_tokens runs tokens[start_pos ..< len(tokens)] through all layers, populating
// prompt_k/v for those positions and computing cached_last_logits for the final token.
@(private = "file")
run_prompt_tokens :: proc(eng: ^Engine, tokens: []u32, start_pos: int) {
	cfg := eng.w.config
	B := len(tokens) - start_pos
	if B <= 0 {
		return
	}
	H := int(cfg.hidden_size)
	S := int(cfg.num_streams)
	V := int(cfg.vocab_size)
	kv_dim := int(cfg.num_kv_heads * cfg.head_dim)
	max_seq := int(cfg.max_seq)
	layer_kv_stride := max_seq * kv_dim

	embed_to_streams(eng.residual, eng.w.embed_tokens, tokens[start_pos:], B, S, H)

	// Precompute engram slots for positions start_pos ..< len(tokens) if enabled.
	if eng.w.engram.enabled {
		masks := [3]u32{cfg.engram_sizes[0] - 1, cfg.engram_sizes[1] - 1, cfg.engram_sizes[2] - 1}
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
			eng.engram_slots[b] = compute_engram_slots(hist, masks)
		}
	}

	for l in 0 ..< int(cfg.num_layers) {
		lw := &eng.w.layers[l]
		pk := eng.prompt_k[l * layer_kv_stride : (l + 1) * layer_kv_stride]
		pv := eng.prompt_v[l * layer_kv_stride : (l + 1) * layer_kv_stride]

		stream_router_read(
			eng.backend, eng.residual, lw.attn_router_w, lw.attn_router_b,
			eng.hidden, eng.write_gates, eng.router_norm, eng.router_gates,
			B, S, H, cfg.rms_eps,
		)
		if eng.w.engram.enabled && i32(l) == cfg.engram_layer {
			apply_engram(
				eng.backend, eng.hidden, &eng.w.engram, eng.engram_slots[:B],
				eng.engram_mem, eng.engram_val, eng.engram_q, eng.engram_k,
				B, H, cfg.rms_eps,
			)
		}
		rms_norm_weighted(eng.normed[:B * H], eng.hidden[:B * H], lw.input_ln, B, H, cfg.rms_eps)
		attention_prompt(
			eng.backend, eng.normed, eng.branch, lw,
			pk, pv, eng.rope_cos, eng.rope_sin,
			eng.attn_q, eng.attn_k, eng.attn_v, eng.attn_out, eng.attn_scores,
			start_pos, B, cfg,
		)
		stream_router_write(eng.residual, eng.branch, eng.write_gates, B, S, H)

		stream_router_read(
			eng.backend, eng.residual, lw.ffn_router_w, lw.ffn_router_b,
			eng.hidden, eng.write_gates, eng.router_norm, eng.router_gates,
			B, S, H, cfg.rms_eps,
		)
		rms_norm_weighted(eng.normed[:B * H], eng.hidden[:B * H], lw.post_attn_ln, B, H, cfg.rms_eps)
		if lw.is_moe {
			moe_ffn(
				eng.backend, eng.normed, eng.branch, lw,
				eng.moe_router, eng.moe_in, eng.moe_out, eng.ffn_gate, eng.ffn_up,
				eng.moe_routes, eng.moe_indices, B, cfg,
			)
		} else {
			dense_ffn(eng.backend, eng.normed, eng.branch, lw, eng.ffn_gate, eng.ffn_up, B, cfg)
		}
		stream_router_write(eng.residual, eng.branch, eng.write_gates, B, S, H)
	}

	// Compute logits ONLY for the final prompt token (row B - 1).
	joined := S * H
	last_res := eng.residual[(B - 1) * joined : B * joined]
	final_norm_and_head(
		eng.backend, last_res, eng.w.norm_weight, eng.w.embed_tokens,
		eng.cached_last_logits[:V], eng.head_mean, eng.head_norm, 1, cfg,
	)
}

// forward_raw_tokens evaluates a raw token sequence (optionally reusing the prompt KV cache
// prefix) and copies the final token's logits into out_logits[0..vocab_size].
// Used by parity verification and unit tests.
forward_raw_tokens :: proc(eng: ^Engine, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	if eng == nil || len(tokens) == 0 || len(tokens) > int(eng.w.config.max_seq) {
		return false
	}
	V := int(eng.w.config.vocab_size)
	if len(out_logits) < V {
		return false
	}
	for t in tokens {
		if t >= eng.w.config.vocab_size {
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

	if reuse_cache && lcp == len(tokens) && lcp == eng.cached_prompt_len {
		copy(out_logits[:V], eng.cached_last_logits[:V])
		return true
	}

	start_pos := lcp
	if start_pos == len(tokens) {
		// Sequence shrank: recompute final token to refresh cached_last_logits.
		start_pos = len(tokens) - 1
	}

	eng.cached_prompt_len = start_pos
	run_prompt_tokens(eng, tokens, start_pos)
	copy(eng.cached_prompt_tokens[:len(tokens)], tokens)
	eng.cached_prompt_len = len(tokens)
	copy(out_logits[:V], eng.cached_last_logits[:V])
	return true
}

// run_trie_level evaluates all trie nodes at a given depth in one batch.
@(private = "file")
run_trie_level :: proc(eng: ^Engine, prompt_tokens: []u32, depth: int) {
	cfg := eng.w.config
	B := len(eng.level_nodes)
	if B == 0 {
		return
	}
	H := int(cfg.hidden_size)
	S := int(cfg.num_streams)
	V := int(cfg.vocab_size)
	kv_dim := int(cfg.num_kv_heads * cfg.head_dim)
	max_seq := int(cfg.max_seq)
	prompt_len := len(prompt_tokens)
	prompt_stride := max_seq * kv_dim
	trie_stride := eng.trie_cap * kv_dim
	anc_len := depth + 1

	embed_to_streams(eng.residual, eng.w.embed_tokens, eng.level_tokens[:B], B, S, H)

	if eng.w.engram.enabled {
		masks := [3]u32{cfg.engram_sizes[0] - 1, cfg.engram_sizes[1] - 1, cfg.engram_sizes[2] - 1}
		for b in 0 ..< B {
			anc_b := eng.level_ancestors[b * anc_len : (b + 1) * anc_len]
			hist: [7]u32
			for lag in 0 ..< 7 {
				if lag <= depth {
					hist[lag] = eng.trie_nodes[anc_b[depth - lag]].token_id
				} else {
					p_idx := prompt_len - (lag - depth)
					if p_idx >= 0 {
						hist[lag] = prompt_tokens[p_idx]
					} else {
						hist[lag] = cfg.vocab_size
					}
				}
			}
			eng.engram_slots[b] = compute_engram_slots(hist, masks)
		}
	}

	for l in 0 ..< int(cfg.num_layers) {
		lw := &eng.w.layers[l]
		pk := eng.prompt_k[l * prompt_stride : (l + 1) * prompt_stride]
		pv := eng.prompt_v[l * prompt_stride : (l + 1) * prompt_stride]
		tk := eng.trie_k[l * trie_stride : (l + 1) * trie_stride]
		tv := eng.trie_v[l * trie_stride : (l + 1) * trie_stride]

		stream_router_read(
			eng.backend, eng.residual, lw.attn_router_w, lw.attn_router_b,
			eng.hidden, eng.write_gates, eng.router_norm, eng.router_gates,
			B, S, H, cfg.rms_eps,
		)
		if eng.w.engram.enabled && i32(l) == cfg.engram_layer {
			apply_engram(
				eng.backend, eng.hidden, &eng.w.engram, eng.engram_slots[:B],
				eng.engram_mem, eng.engram_val, eng.engram_q, eng.engram_k,
				B, H, cfg.rms_eps,
			)
		}
		rms_norm_weighted(eng.normed[:B * H], eng.hidden[:B * H], lw.input_ln, B, H, cfg.rms_eps)
		attention_trie_level(
			eng.backend, eng.normed, eng.branch, lw,
			pk, pv, tk, tv, eng.rope_cos, eng.rope_sin,
			eng.attn_q, eng.attn_k, eng.attn_v, eng.attn_out, eng.attn_scores,
			eng.level_nodes[:B], eng.level_ancestors[:B * anc_len],
			prompt_len, depth, B, cfg,
		)
		stream_router_write(eng.residual, eng.branch, eng.write_gates, B, S, H)

		stream_router_read(
			eng.backend, eng.residual, lw.ffn_router_w, lw.ffn_router_b,
			eng.hidden, eng.write_gates, eng.router_norm, eng.router_gates,
			B, S, H, cfg.rms_eps,
		)
		rms_norm_weighted(eng.normed[:B * H], eng.hidden[:B * H], lw.post_attn_ln, B, H, cfg.rms_eps)
		if lw.is_moe {
			moe_ffn(
				eng.backend, eng.normed, eng.branch, lw,
				eng.moe_router, eng.moe_in, eng.moe_out, eng.ffn_gate, eng.ffn_up,
				eng.moe_routes, eng.moe_indices, B, cfg,
			)
		} else {
			dense_ffn(eng.backend, eng.normed, eng.branch, lw, eng.ffn_gate, eng.ffn_up, B, cfg)
		}
		stream_router_write(eng.residual, eng.branch, eng.write_gates, B, S, H)
	}

	final_norm_and_head(
		eng.backend, eng.residual, eng.w.norm_weight, eng.w.embed_tokens,
		eng.level_logits[:B * V], eng.head_mean, eng.head_norm, B, cfg,
	)

	for b in 0 ..< B {
		nid := eng.level_nodes[b]
		row := eng.level_logits[b * V : (b + 1) * V]
		eng.trie_nodes[nid].argmax_id, eng.trie_nodes[nid].lse = logits_summary(row)
	}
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

@(private = "file")
fits_handle :: proc(h: model.Handle, r: model.Request) -> bool {
	if h == nil {
		return false
	}
	eng := (^Engine)(h)
	return request_fits(&eng.w.tok, int(eng.w.config.max_seq), r)
}

@(private = "file")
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
	eng.last_trie_levels_run = 0
	cfg := eng.w.config
	max_seq := int(cfg.max_seq)
	eos_id := eng.w.tok.hdr.eos_id

	// 1. Tokenize all candidates and find longest candidate.
	cands: [model.MAX_CANDIDATES]Candidate_Tokens
	n_cands := len(r.candidates)
	max_cand_tokens := 0
	for i in 0 ..< n_cands {
		n, ok := encode_candidate(&eng.w.tok, r.candidates[i], cands[i].ids[:], cands[i].byte_offs[:])
		if !ok {
			return .Failed
		}
		cands[i].count = n
		if n > max_cand_tokens {
			max_cand_tokens = n
		}
	}

	// 2. Build prompt tokens within the 256-token budget.
	prompt_buf: [1024]u32
	n_prompt, p_ok := build_prompt_tokens(
		&eng.w.tok, r.left, r.right, r.reading, max_cand_tokens, max_seq, prompt_buf[:],
	)
	if !p_ok || n_prompt == 0 {
		return .Failed
	}
	prompt_tokens := prompt_buf[:n_prompt]

	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}

	// 3. Evaluate prompt (reusing longest common cached prefix).
	lcp := 0
	lim := min(eng.cached_prompt_len, n_prompt)
	for lcp < lim && eng.cached_prompt_tokens[lcp] == prompt_tokens[lcp] {
		lcp += 1
	}

	if !(lcp == n_prompt && lcp == eng.cached_prompt_len) {
		start_pos := lcp
		if start_pos == n_prompt {
			start_pos = n_prompt - 1
		}
		eng.cached_prompt_len = start_pos
		run_prompt_tokens(eng, prompt_tokens, start_pos)
		copy(eng.cached_prompt_tokens[:n_prompt], prompt_tokens)
		eng.cached_prompt_len = n_prompt
	}

	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}

	// 4. Build candidate token trie.
	max_depth := build_candidate_trie(cands[:n_cands], &eng.trie_nodes)
	if !ensure_trie_capacity(eng, len(eng.trie_nodes)) {
		return .Failed
	}

	// 5. Initialize candidate scores from the final prompt logits (predicting token 0 or EOS).
	V := int(cfg.vocab_size)
	prompt_argmax, prompt_lse := logits_summary(eng.cached_last_logits[:V])
	for i in 0 ..< n_cands {
		out[i] = model.Score{
			log_prob   = 0,
			diverge_at = -1,
		}
		if cands[i].count == 0 {
			out[i].log_prob = eng.cached_last_logits[eos_id] - prompt_lse
			record_divergence(&out[i], &eng.w.tok, prompt_argmax, eos_id, 0)
		} else {
			t0 := cands[i].ids[0]
			out[i].log_prob = eng.cached_last_logits[t0] - prompt_lse
			record_divergence(&out[i], &eng.w.tok, prompt_argmax, t0, cands[i].byte_offs[0])
		}
	}

	// 6. Process trie level by level; check cancel & deadline between every level.
	for depth in 0 ..< max_depth {
		if st := check_stop(cancel, r.deadline); st != .Done {
			return st
		}

		clear(&eng.level_nodes)
		clear(&eng.level_tokens)
		clear(&eng.level_ancestors)

		for ni in 0 ..< len(eng.trie_nodes) {
			if int(eng.trie_nodes[ni].depth) == depth {
				append(&eng.level_nodes, ni)
				append(&eng.level_tokens, eng.trie_nodes[ni].token_id)
			}
		}
		B := len(eng.level_nodes)
		if B == 0 {
			continue
		}

		// Build ancestor chain for each node in this level (order: depth 0 .. depth).
		anc_len := depth + 1
		resize(&eng.level_ancestors, B * anc_len)
		for b in 0 ..< B {
			cur := i32(eng.level_nodes[b])
			for j := depth; j >= 0; j -= 1 {
				eng.level_ancestors[b * anc_len + j] = int(cur)
				cur = eng.trie_nodes[cur].parent
			}
		}

		run_trie_level(eng, prompt_tokens, depth)
		eng.last_trie_levels_run += 1

		// Accumulate log-probs & check divergence for every candidate at this depth.
		for i in 0 ..< n_cands {
			if depth >= cands[i].count {
				continue
			}
			nid := int(cands[i].node_ids[depth])
			// Find b index in eng.level_nodes for this nid.
			b_idx := -1
			for b in 0 ..< B {
				if eng.level_nodes[b] == nid {
					b_idx = b
					break
				}
			}
			if b_idx < 0 {
				return .Failed
			}
			row := eng.level_logits[b_idx * V : (b_idx + 1) * V]
			node := &eng.trie_nodes[nid]

			if depth + 1 < cands[i].count {
				next_tid := cands[i].ids[depth + 1]
				out[i].log_prob += row[next_tid] - node.lse
				record_divergence(&out[i], &eng.w.tok, node.argmax_id, next_tid, cands[i].byte_offs[depth + 1])
			} else {
				out[i].log_prob += row[eos_id] - node.lse
				record_divergence(&out[i], &eng.w.tok, node.argmax_id, eos_id, i32(len(r.candidates[i])))
			}
		}

		if eng.on_trie_level != nil {
			eng.on_trie_level(depth, eng.on_trie_level_data)
		}
	}

	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}
	return .Done
}

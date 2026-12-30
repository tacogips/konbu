package rwkv

import "base:runtime"
import "core:slice"
import "core:sync"
import "core:time"

import "konbu:model"
import "konbu:model/bpe"

// Design 8.2: RWKV adapter rank deadline is 200 ms.
RANK_DEADLINE_MS :: u16(200)

NUM_SNAPSHOTS :: 3
SNAP_CONTEXT :: 0 // before reading (after [EE02 left][EE07 right])
SNAP_READING :: 1 // before EE01 (after [EE02 left][EE07 right][EE00 reading])
SNAP_PROMPT :: 2  // at end of prompt

State_Snapshot :: struct {
	valid:     bool,
	token_len: int,
	tokens:    []u32, // [max_seq]
	wkv:       []f32, // [num_layers * H * N * N]
	att_shift: []f32, // [num_layers * C]
	ffn_shift: []f32, // [num_layers * C]
}

Engine :: struct {
	allocator:          runtime.Allocator,
	backend:            Backend,
	w:                  Mapped_Weights,

	// 2.43 MB state snapshots for prefix reuse (design 8.5).
	snaps:              [NUM_SNAPSHOTS]State_Snapshot,
	cached_last_logits: []f32, // [V] corresponding to snaps[SNAP_PROMPT]

	// Reusable per-layer working WKV buffers (reused across all layers):
	// 1 prompt working state + 2 ping-pong banks of MAX_CANDIDATES slots for trie levels.
	work_wkv:           []f32, // [H * N * N]
	trie_wkv_a:         []f32, // [MAX_CANDIDATES * H * N * N]
	trie_wkv_b:         []f32, // [MAX_CANDIDATES * H * N * N]

	// Reusable widening scratch for Accelerate cblas_sgemm (SGEMM_BLOCK_N * max(C, I)).
	w_scratch:          []f32,

	// Reusable per-batch activation buffers (sized for batch_cap rows).
	batch_cap:          int,
	hidden:             []f32, // [B, C]
	normed:             []f32, // [B, C]
	xr, xw, xk:         []f32, // [B, C]
	xv, xa, xg:         []f32, // [B, C]
	r_buf, k_buf:       []f32, // [B, C]
	v_buf, v_first:     []f32, // [B, C]
	w_log, a_buf:       []f32, // [B, C]
	g_buf, v_gate:      []f32, // [B, C]
	kk_buf, y_buf:      []f32, // [B, C]
	branch_out:         []f32, // [B, C]
	lora_tmp:           []f32, // [B, max_lora]
	ffn_inner:          []f32, // [B, I]
	head_norm:          []f32, // [B, C]
	head_logits:        []f32, // [B, V]
	batch_tokens:       []u32, // [B]
	parent_row:         []i32, // [B]

	// Reusable trie structures.
	trie_nodes:         [dynamic]Trie_Node,
	level_order:        [dynamic]int, // trie node indices grouped by depth
	level_starts:       [257]int,

	// Encoded TAG_OUTPUT (EE01) for automatic snapshot detection in forward_raw_tokens.
	tag_output_toks:    [8]u32,
	tag_output_len:     int,

	// Optional test hook invoked after each RWKV layer (used to verify last-layer deadline/cancel).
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
alloc_snapshot :: proc(s: ^State_Snapshot, cfg: Model_Config, allocator: runtime.Allocator) -> bool {
	nl := int(cfg.num_layers)
	C := int(cfg.hidden_size)
	wkv_layer := int(cfg.num_heads * cfg.head_dim * cfg.head_dim)
	err: runtime.Allocator_Error
	s.tokens, err = make([]u32, int(cfg.max_seq), allocator); if err != nil { return false }
	s.wkv, err = make([]f32, nl * wkv_layer, allocator); if err != nil { return false }
	s.att_shift, err = make([]f32, nl * C, allocator); if err != nil { return false }
	s.ffn_shift, err = make([]f32, nl * C, allocator); if err != nil { return false }
	s.valid = false
	s.token_len = 0
	return true
}

@(private = "file")
free_snapshot :: proc(s: ^State_Snapshot, allocator: runtime.Allocator) {
	if s.tokens != nil { delete(s.tokens, allocator); s.tokens = nil }
	if s.wkv != nil { delete(s.wkv, allocator); s.wkv = nil }
	if s.att_shift != nil { delete(s.att_shift, allocator); s.att_shift = nil }
	if s.ffn_shift != nil { delete(s.ffn_shift, allocator); s.ffn_shift = nil }
	s.valid = false
	s.token_len = 0
}

@(private = "file")
free_batch_scratch :: proc(eng: ^Engine) {
	a := eng.allocator
	if eng.hidden != nil { delete(eng.hidden, a); eng.hidden = nil }
	if eng.normed != nil { delete(eng.normed, a); eng.normed = nil }
	if eng.xr != nil { delete(eng.xr, a); eng.xr = nil }
	if eng.xw != nil { delete(eng.xw, a); eng.xw = nil }
	if eng.xk != nil { delete(eng.xk, a); eng.xk = nil }
	if eng.xv != nil { delete(eng.xv, a); eng.xv = nil }
	if eng.xa != nil { delete(eng.xa, a); eng.xa = nil }
	if eng.xg != nil { delete(eng.xg, a); eng.xg = nil }
	if eng.r_buf != nil { delete(eng.r_buf, a); eng.r_buf = nil }
	if eng.k_buf != nil { delete(eng.k_buf, a); eng.k_buf = nil }
	if eng.v_buf != nil { delete(eng.v_buf, a); eng.v_buf = nil }
	if eng.v_first != nil { delete(eng.v_first, a); eng.v_first = nil }
	if eng.w_log != nil { delete(eng.w_log, a); eng.w_log = nil }
	if eng.a_buf != nil { delete(eng.a_buf, a); eng.a_buf = nil }
	if eng.g_buf != nil { delete(eng.g_buf, a); eng.g_buf = nil }
	if eng.v_gate != nil { delete(eng.v_gate, a); eng.v_gate = nil }
	if eng.kk_buf != nil { delete(eng.kk_buf, a); eng.kk_buf = nil }
	if eng.y_buf != nil { delete(eng.y_buf, a); eng.y_buf = nil }
	if eng.branch_out != nil { delete(eng.branch_out, a); eng.branch_out = nil }
	if eng.lora_tmp != nil { delete(eng.lora_tmp, a); eng.lora_tmp = nil }
	if eng.ffn_inner != nil { delete(eng.ffn_inner, a); eng.ffn_inner = nil }
	if eng.head_norm != nil { delete(eng.head_norm, a); eng.head_norm = nil }
	if eng.head_logits != nil { delete(eng.head_logits, a); eng.head_logits = nil }
	if eng.batch_tokens != nil { delete(eng.batch_tokens, a); eng.batch_tokens = nil }
	if eng.parent_row != nil { delete(eng.parent_row, a); eng.parent_row = nil }
	eng.batch_cap = 0
}

@(private = "file")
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
	max_lora := int(max(cfg.decay_lora, max(cfg.a_lora, max(cfg.v_lora, cfg.g_lora))))

	err: runtime.Allocator_Error
	eng.hidden, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.normed, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.xr, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.xw, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.xk, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.xv, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.xa, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.xg, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.r_buf, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.k_buf, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.v_buf, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.v_first, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.w_log, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.a_buf, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.g_buf, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.v_gate, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.kk_buf, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.y_buf, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.branch_out, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.lora_tmp, err = make([]f32, B * max_lora, a); if err != nil { free_batch_scratch(eng); return false }
	eng.ffn_inner, err = make([]f32, B * I, a); if err != nil { free_batch_scratch(eng); return false }
	eng.head_norm, err = make([]f32, B * C, a); if err != nil { free_batch_scratch(eng); return false }
	eng.head_logits, err = make([]f32, B * V, a); if err != nil { free_batch_scratch(eng); return false }
	eng.batch_tokens, err = make([]u32, B, a); if err != nil { free_batch_scratch(eng); return false }
	eng.parent_row, err = make([]i32, B, a); if err != nil { free_batch_scratch(eng); return false }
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
	V := int(cfg.vocab_size)
	C := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	wkv_layer := int(cfg.num_heads * cfg.head_dim * cfg.head_dim)

	for i in 0 ..< NUM_SNAPSHOTS {
		if !alloc_snapshot(&eng.snaps[i], cfg, allocator) {
			return nil, .Memory
		}
	}

	err: runtime.Allocator_Error
	eng.cached_last_logits, err = make([]f32, V, allocator); if err != nil { return nil, .Memory }
	eng.work_wkv, err = make([]f32, wkv_layer, allocator); if err != nil { return nil, .Memory }
	eng.trie_wkv_a, err = make([]f32, model.MAX_CANDIDATES * wkv_layer, allocator); if err != nil { return nil, .Memory }
	eng.trie_wkv_b, err = make([]f32, model.MAX_CANDIDATES * wkv_layer, allocator); if err != nil { return nil, .Memory }
	eng.w_scratch, err = make([]f32, SGEMM_BLOCK_N * max(C, I), allocator); if err != nil { return nil, .Memory }

	if !ensure_batch_scratch(eng, int(cfg.max_seq) + 128) {
		return nil, .Memory
	}

	eng.trie_nodes = make([dynamic]Trie_Node, 0, 256, allocator)
	eng.level_order = make([dynamic]int, 0, 256, allocator)

	if n_tag, ok := bpe.encode(&eng.w.tok, TAG_OUTPUT, eng.tag_output_toks[:]); ok {
		eng.tag_output_len = n_tag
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
	for i in 0 ..< NUM_SNAPSHOTS {
		free_snapshot(&eng.snaps[i], a)
	}
	if eng.cached_last_logits != nil { delete(eng.cached_last_logits, a) }
	if eng.work_wkv != nil { delete(eng.work_wkv, a) }
	if eng.trie_wkv_a != nil { delete(eng.trie_wkv_a, a) }
	if eng.trie_wkv_b != nil { delete(eng.trie_wkv_b, a) }
	if eng.w_scratch != nil { delete(eng.w_scratch, a) }
	delete(eng.trie_nodes)
	delete(eng.level_order)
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
		name                   = string(eng.w.model_name_buf[:eng.w.model_name_len]),
		max_tokens             = int(eng.w.config.max_seq),
		weights_bytes          = eng.w.mapped_bytes,
		backend                = "accelerate" if eng.backend == .Accelerate else "plain",
		rank_deadline_ms       = RANK_DEADLINE_MS,
		supports_right_context = true,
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

@(private = "file")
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

// find_best_snapshot selects either an exact match with SNAP_PROMPT or the longest
// valid strict prefix among the 3 snapshots.
@(private = "file")
find_best_snapshot :: proc(eng: ^Engine, tokens: []u32) -> (base_snap: int, start_pos: int, exact_prompt: bool) {
	sp := &eng.snaps[SNAP_PROMPT]
	if sp.valid && sp.token_len == len(tokens) && tokens_equal(sp.tokens[:sp.token_len], tokens) {
		return SNAP_PROMPT, len(tokens), true
	}
	best_idx := -1
	best_len := 0
	for idx in 0 ..< NUM_SNAPSHOTS {
		s := &eng.snaps[idx]
		if !s.valid || s.token_len <= 0 || s.token_len >= len(tokens) {
			continue
		}
		if s.token_len > best_len && tokens_equal(s.tokens[:s.token_len], tokens[:s.token_len]) {
			best_len = s.token_len
			best_idx = idx
		}
	}
	return best_idx, best_len, false
}

// group_trie_by_depth fills eng.level_order and eng.level_starts for depth = 0..max_depth-1.
@(private = "file")
group_trie_by_depth :: proc(eng: ^Engine, max_depth: int) {
	clear(&eng.level_order)
	for d in 0 ..< max_depth {
		eng.level_starts[d] = len(eng.level_order)
		for ni in 0 ..< len(eng.trie_nodes) {
			if int(eng.trie_nodes[ni].depth) == d {
				append(&eng.level_order, ni)
			}
		}
	}
	eng.level_starts[max_depth] = len(eng.level_order)
}

// run_layers_batch executes all 12 RWKV-7 layers layer-by-layer over B_total = B_prompt + n_nodes rows.
// Saves requested prompt snapshots (save_rows[s] >= 0 is a row index in [0..B_prompt-1]).
// Checks cancel and deadline before every layer.
@(private = "file")
run_layers_batch :: proc(
	eng: ^Engine,
	B_prompt: int,
	n_nodes: int,
	max_depth: int,
	base_snap: int,
	save_rows: [NUM_SNAPSHOTS]int,
	cancel: ^u32,
	deadline: time.Tick,
) -> model.Status {
	B_total := B_prompt + n_nodes
	if B_total == 0 {
		return .Done
	}

	cfg := eng.w.config
	C := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	H := int(cfg.num_heads)
	N := int(cfg.head_dim)
	Rw := int(cfg.decay_lora)
	Ra := int(cfg.a_lora)
	Rv := int(cfg.v_lora)
	Rg := int(cfg.g_lora)
	wkv_layer := H * N * N
	gn_eps := cfg.norm_eps * f32(N)

	// Embed tokens -> hidden [B_total, C].
	embed_tokens_f16(eng.hidden, eng.w.embed_tokens, eng.batch_tokens[:B_total], B_total, C)

	for l in 0 ..< int(cfg.num_layers) {
		if st := check_stop(cancel, deadline); st != .Done {
			return st
		}

		lw := &eng.w.layers[l]
		if l == 0 {
			layer_norm_f16(eng.hidden, eng.hidden, eng.w.ln0_w, eng.w.ln0_b, B_total, C, cfg.norm_eps)
		}

		// 1. Attention LayerNorm + Token Shift.
		layer_norm_f16(eng.normed, eng.hidden, lw.ln1_w, lw.ln1_b, B_total, C, cfg.norm_eps)
		base_att_shift: []f32
		if base_snap >= 0 {
			base_att_shift = eng.snaps[base_snap].att_shift[l * C : (l + 1) * C]
		}
		token_shift_att(
			eng.normed, eng.parent_row[:B_total], base_att_shift, lw,
			eng.xr, eng.xw, eng.xk, eng.xv, eng.xa, eng.xg, B_total, C,
		)
		for s in 0 ..< NUM_SNAPSHOTS {
			sr := save_rows[s]
			if sr >= 0 {
				copy(eng.snaps[s].att_shift[l * C : (l + 1) * C], eng.normed[sr * C : (sr + 1) * C])
			}
		}

		// 2. R, K, V projections across all B_total rows.
		linear_f16(eng.backend, eng.xr, lw.receptance, eng.r_buf, eng.w_scratch, B_total, C, C)
		linear_f16(eng.backend, eng.xk, lw.key, eng.k_buf, eng.w_scratch, B_total, C, C)
		linear_f16(eng.backend, eng.xv, lw.value, eng.v_buf, eng.w_scratch, B_total, C, C)

		// 3. LoRA gates across all B_total rows.
		// w_log = -INV_SQRT_E * sigmoid(tanh(xw @ w1) @ w2 + w0)
		linear_f16(eng.backend, eng.xw, lw.w1, eng.lora_tmp, eng.w_scratch, B_total, Rw, C)
		apply_tanh_inplace(eng.lora_tmp[:B_total * Rw])
		linear_f16_bias(eng.backend, eng.lora_tmp, lw.w2, lw.w0, eng.w_log, eng.w_scratch, B_total, C, Rw)
		apply_w_log_inplace(eng.w_log[:B_total * C])

		// a = sigmoid((xa @ a1) @ a2 + a0)
		linear_f16(eng.backend, eng.xa, lw.a1, eng.lora_tmp, eng.w_scratch, B_total, Ra, C)
		linear_f16_bias(eng.backend, eng.lora_tmp, lw.a2, lw.a0, eng.a_buf, eng.w_scratch, B_total, C, Ra)
		apply_sigmoid_inplace(eng.a_buf[:B_total * C])

		// g = sigmoid(xg @ g1) @ g2
		linear_f16(eng.backend, eng.xg, lw.g1, eng.lora_tmp, eng.w_scratch, B_total, Rg, C)
		apply_sigmoid_inplace(eng.lora_tmp[:B_total * Rg])
		linear_f16(eng.backend, eng.lora_tmp, lw.g2, eng.g_buf, eng.w_scratch, B_total, C, Rg)

		// Value residual: layer 0 produces v_first; layers >= 1 mix toward v_first.
		if l == 0 {
			copy(eng.v_first[:B_total * C], eng.v_buf[:B_total * C])
		} else {
			linear_f16(eng.backend, eng.xv, lw.v1, eng.lora_tmp, eng.w_scratch, B_total, Rv, C)
			linear_f16_bias(eng.backend, eng.lora_tmp, lw.v2, lw.v0, eng.v_gate, eng.w_scratch, B_total, C, Rv)
			apply_sigmoid_inplace(eng.v_gate[:B_total * C])
			for i in 0 ..< B_total * C {
				eng.v_buf[i] = eng.v_buf[i] + (eng.v_first[i] - eng.v_buf[i]) * eng.v_gate[i]
			}
		}

		// 4. kk = normalize(k * k_k) per head, k = k * (1 + (a - 1) * k_a).
		prepare_kk_and_scale_k(eng.k_buf, eng.a_buf, lw.k_k, lw.k_a, eng.kk_buf, B_total, H, N)

		// 5. WKV recurrence: prompt chain, then trie levels via ping-pong banks.
		if base_snap >= 0 {
			copy(eng.work_wkv, eng.snaps[base_snap].wkv[l * wkv_layer : (l + 1) * wkv_layer])
		} else {
			slice.zero(eng.work_wkv)
		}

		for t in 0 ..< B_prompt {
			off := t * C
			wkv_step_one(
				eng.work_wkv,
				eng.r_buf[off : off + C],
				eng.w_log[off : off + C],
				eng.k_buf[off : off + C],
				eng.v_buf[off : off + C],
				eng.kk_buf[off : off + C],
				eng.a_buf[off : off + C],
				eng.y_buf[off : off + C],
				H, N,
			)
			for s in 0 ..< NUM_SNAPSHOTS {
				if save_rows[s] == t {
					copy(eng.snaps[s].wkv[l * wkv_layer : (l + 1) * wkv_layer], eng.work_wkv)
				}
			}
		}

		// Candidate trie WKV: level by level using ping-pong banks trie_wkv_a / trie_wkv_b.
		if n_nodes > 0 {
			prev_bank := eng.trie_wkv_a
			curr_bank := eng.trie_wkv_b
			for d in 0 ..< max_depth {
				s0 := eng.level_starts[d]
				s1 := eng.level_starts[d + 1]
				for k_idx in s0 ..< s1 {
					ni := eng.level_order[k_idx]
					node := eng.trie_nodes[ni]
					row := B_prompt + ni
					off := row * C
					dst_slot := int(node.level_slot)
					dst_wkv := curr_bank[dst_slot * wkv_layer : (dst_slot + 1) * wkv_layer]
					if d == 0 {
						copy(dst_wkv, eng.work_wkv)
					} else {
						pslot := int(node.parent_slot)
						copy(dst_wkv, prev_bank[pslot * wkv_layer : (pslot + 1) * wkv_layer])
					}
					wkv_step_one(
						dst_wkv,
						eng.r_buf[off : off + C],
						eng.w_log[off : off + C],
						eng.k_buf[off : off + C],
						eng.v_buf[off : off + C],
						eng.kk_buf[off : off + C],
						eng.a_buf[off : off + C],
						eng.y_buf[off : off + C],
						H, N,
					)
				}
				prev_bank, curr_bank = curr_bank, prev_bank
			}
		}

		// 6. GroupNorm + bonus + gate + output projection + residual add.
		group_norm_f16(eng.y_buf, eng.y_buf, lw.ln_x_w, lw.ln_x_b, B_total, H, N, gn_eps)
		apply_bonus_and_gate(eng.y_buf, eng.r_buf, eng.k_buf, eng.v_buf, eng.g_buf, lw.r_k, B_total, H, N)
		linear_f16(eng.backend, eng.y_buf, lw.output, eng.branch_out, eng.w_scratch, B_total, C, C)
		add_inplace(eng.hidden[:B_total * C], eng.branch_out[:B_total * C])

		// 7. FFN LayerNorm + Token Shift + squared ReLU channel mix + residual add.
		layer_norm_f16(eng.normed, eng.hidden, lw.ln2_w, lw.ln2_b, B_total, C, cfg.norm_eps)
		base_ffn_shift: []f32
		if base_snap >= 0 {
			base_ffn_shift = eng.snaps[base_snap].ffn_shift[l * C : (l + 1) * C]
		}
		token_shift_ffn(eng.normed, eng.parent_row[:B_total], base_ffn_shift, lw.ffn_x_k, eng.xk, B_total, C)
		for s in 0 ..< NUM_SNAPSHOTS {
			sr := save_rows[s]
			if sr >= 0 {
				copy(eng.snaps[s].ffn_shift[l * C : (l + 1) * C], eng.normed[sr * C : (sr + 1) * C])
			}
		}

		linear_f16(eng.backend, eng.xk, lw.ffn_key, eng.ffn_inner, eng.w_scratch, B_total, I, C)
		apply_sq_relu_inplace(eng.ffn_inner[:B_total * I])
		linear_f16(eng.backend, eng.ffn_inner, lw.ffn_value, eng.branch_out, eng.w_scratch, B_total, C, I)
		add_inplace(eng.hidden[:B_total * C], eng.branch_out[:B_total * C])

		if eng.on_layer_done != nil {
			eng.on_layer_done(l, eng.on_layer_done_data)
		}
	}

	if st := check_stop(cancel, deadline); st != .Done {
		return st
	}
	return .Done
}

// find_output_tag_end locates the end index of TAG_OUTPUT (EE01) in tokens, or 0 if absent.
@(private = "file")
find_output_tag_end :: proc(eng: ^Engine, tokens: []u32) -> int {
	tlen := eng.tag_output_len
	if tlen <= 0 || len(tokens) < tlen {
		return 0
	}
	for i := 0; i <= len(tokens) - tlen; i += 1 {
		if tokens_equal(tokens[i : i + tlen], eng.tag_output_toks[:tlen]) {
			return i + tlen
		}
	}
	return 0
}

// forward_raw_tokens evaluates a raw token sequence (optionally reusing cached snapshots)
// and copies the final token's logits into out_logits[:vocab_size].
forward_raw_tokens :: proc(eng: ^Engine, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	if eng == nil || len(tokens) == 0 || len(tokens) > int(eng.w.config.max_seq) {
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

	base_snap := -1
	start_pos := 0
	exact_prompt := false
	if reuse_cache {
		base_snap, start_pos, exact_prompt = find_best_snapshot(eng, tokens)
	}
	if reuse_cache && exact_prompt {
		copy(out_logits[:V], eng.cached_last_logits[:V])
		return true
	}

	B_prompt := len(tokens) - start_pos
	if !ensure_batch_scratch(eng, B_prompt) {
		return false
	}

	for b in 0 ..< B_prompt {
		eng.batch_tokens[b] = tokens[start_pos + b]
		eng.parent_row[b] = -1 if b == 0 else i32(b - 1)
	}

	save_rows := [NUM_SNAPSHOTS]int{-1, -1, B_prompt - 1}
	tag_end := find_output_tag_end(eng, tokens)
	if tag_end > start_pos && tag_end < len(tokens) {
		// Save snapshot right after EE01 so sibling candidates reuse it.
		if !(eng.snaps[SNAP_CONTEXT].valid && eng.snaps[SNAP_CONTEXT].token_len == tag_end &&
		     tokens_equal(eng.snaps[SNAP_CONTEXT].tokens[:tag_end], tokens[:tag_end])) {
			save_rows[SNAP_CONTEXT] = tag_end - start_pos - 1
		}
	} else if tag_end == len(tokens) {
		if !(eng.snaps[SNAP_CONTEXT].valid && eng.snaps[SNAP_CONTEXT].token_len == tag_end &&
		     tokens_equal(eng.snaps[SNAP_CONTEXT].tokens[:tag_end], tokens[:tag_end])) {
			save_rows[SNAP_CONTEXT] = B_prompt - 1
		}
	}

	for s in 0 ..< NUM_SNAPSHOTS {
		if save_rows[s] >= 0 {
			eng.snaps[s].valid = false
		}
	}

	st := run_layers_batch(eng, B_prompt, 0, 0, base_snap, save_rows, nil, time.Tick{})
	if st != .Done {
		return false
	}

	// Final LayerNorm + Head on final prompt row (B_prompt - 1).
	last_h := eng.hidden[(B_prompt - 1) * C : B_prompt * C]
	layer_norm_f16(eng.head_norm[:C], last_h, eng.w.ln_out_w, eng.w.ln_out_b, 1, C, cfg.norm_eps)
	linear_f16(eng.backend, eng.head_norm[:C], eng.w.head_weight, eng.cached_last_logits[:V], eng.w_scratch, 1, V, C)

	for s in 0 ..< NUM_SNAPSHOTS {
		if save_rows[s] >= 0 {
			sl := start_pos + save_rows[s] + 1
			copy(eng.snaps[s].tokens[:sl], tokens[:sl])
			eng.snaps[s].token_len = sl
			eng.snaps[s].valid = true
		}
	}

	copy(out_logits[:V], eng.cached_last_logits[:V])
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
	cfg := eng.w.config
	max_seq := int(cfg.max_seq)
	C := int(cfg.hidden_size)
	V := int(cfg.vocab_size)
	eos_id := eng.w.tok.hdr.eos_id

	// 1. Tokenize all candidates.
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

	// 2. Build prompt tokens and snapshot boundaries.
	prompt_buf: [1024]u32
	layout, p_ok := build_prompt_tokens(
		&eng.w.tok, r.left, r.right, r.reading, max_cand_tokens, max_seq, prompt_buf[:],
	)
	if !p_ok || layout.total == 0 {
		return .Failed
	}
	prompt_tokens := prompt_buf[:layout.total]

	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}

	// 3. Find longest matching snapshot prefix.
	base_snap, start_pos, exact_prompt := find_best_snapshot(eng, prompt_tokens)
	B_prompt := 0 if exact_prompt else (layout.total - start_pos)

	// 4. Build candidate prefix trie.
	max_depth := build_candidate_trie(cands[:n_cands], &eng.trie_nodes)
	n_nodes := len(eng.trie_nodes)
	group_trie_by_depth(eng, max_depth)

	B_total := B_prompt + n_nodes
	if B_total > 0 && !ensure_batch_scratch(eng, B_total) {
		return .Failed
	}

	// 5. Fill unified batch tokens and parent_row pointers.
	for b in 0 ..< B_prompt {
		eng.batch_tokens[b] = prompt_tokens[start_pos + b]
		eng.parent_row[b] = -1 if b == 0 else i32(b - 1)
	}
	for ni in 0 ..< n_nodes {
		row := B_prompt + ni
		eng.batch_tokens[row] = eng.trie_nodes[ni].token_id
		p := eng.trie_nodes[ni].parent
		if p < 0 {
			eng.parent_row[row] = i32(B_prompt - 1) if B_prompt > 0 else -1
		} else {
			eng.parent_row[row] = i32(B_prompt) + p
		}
	}

	// Determine which snapshots to save during the prompt prefix pass.
	save_rows := [NUM_SNAPSHOTS]int{-1, -1, -1}
	if B_prompt > 0 {
		save_rows[SNAP_PROMPT] = B_prompt - 1
		if layout.pre_reading_len > start_pos && layout.pre_reading_len < layout.total {
			save_rows[SNAP_CONTEXT] = layout.pre_reading_len - start_pos - 1
		}
		if layout.pre_output_len > start_pos && layout.pre_output_len < layout.total {
			save_rows[SNAP_READING] = layout.pre_output_len - start_pos - 1
		}
	}
	for s in 0 ..< NUM_SNAPSHOTS {
		if save_rows[s] >= 0 {
			eng.snaps[s].valid = false
		}
	}

	// 6. Run all 12 layers over prompt + trie in one layer-by-layer pass.
	if B_total > 0 {
		st := run_layers_batch(eng, B_prompt, n_nodes, max_depth, base_snap, save_rows, cancel, r.deadline)
		if st != .Done {
			return st
		}

		// Compute final LayerNorm + Head for row B_prompt-1 (if B_prompt > 0) and all n_nodes trie rows.
		head_start := (B_prompt - 1) if B_prompt > 0 else 0
		head_b := (1 if B_prompt > 0 else 0) + n_nodes
		layer_norm_f16(
			eng.head_norm[:head_b * C],
			eng.hidden[head_start * C : (head_start + head_b) * C],
			eng.w.ln_out_w, eng.w.ln_out_b, head_b, C, cfg.norm_eps,
		)
		linear_f16(eng.backend, eng.head_norm[:head_b * C], eng.w.head_weight, eng.head_logits[:head_b * V], eng.w_scratch, head_b, V, C)

		if B_prompt > 0 {
			copy(eng.cached_last_logits[:V], eng.head_logits[:V])
			for s in 0 ..< NUM_SNAPSHOTS {
				if save_rows[s] >= 0 {
					sl := start_pos + save_rows[s] + 1
					copy(eng.snaps[s].tokens[:sl], prompt_tokens[:sl])
					eng.snaps[s].token_len = sl
					eng.snaps[s].valid = true
				}
			}
		}

		trie_logit_base := 1 if B_prompt > 0 else 0
		for ni in 0 ..< n_nodes {
			row := eng.head_logits[(trie_logit_base + ni) * V : (trie_logit_base + ni + 1) * V]
			eng.trie_nodes[ni].argmax_id, eng.trie_nodes[ni].lse = logits_summary(row)
		}
		if st_post := check_stop(cancel, r.deadline); st_post != .Done {
			return st_post
		}
	}

	// 7. Assemble candidate log-probabilities and divergence offsets.
	prompt_argmax, prompt_lse := logits_summary(eng.cached_last_logits[:V])
	trie_logit_base := 1 if B_prompt > 0 else 0

	for ci in 0 ..< n_cands {
		out[ci] = model.Score{
			log_prob   = 0,
			diverge_at = -1,
		}
		if cands[ci].count == 0 {
			out[ci].log_prob = min(f32(0), eng.cached_last_logits[eos_id] - prompt_lse)
			record_divergence(&out[ci], &eng.w.tok, prompt_argmax, eos_id, 0)
			continue
		}
		t0 := cands[ci].ids[0]
		out[ci].log_prob = min(f32(0), eng.cached_last_logits[t0] - prompt_lse)
		record_divergence(&out[ci], &eng.w.tok, prompt_argmax, t0, cands[ci].byte_offs[0])

		for depth in 0 ..< cands[ci].count {
			nid := int(cands[ci].node_ids[depth])
			node := &eng.trie_nodes[nid]
			row := eng.head_logits[(trie_logit_base + nid) * V : (trie_logit_base + nid + 1) * V]
			if depth + 1 < cands[ci].count {
				next_tid := cands[ci].ids[depth + 1]
				out[ci].log_prob += min(f32(0), row[next_tid] - node.lse)
				record_divergence(&out[ci], &eng.w.tok, node.argmax_id, next_tid, cands[ci].byte_offs[depth + 1])
			} else {
				out[ci].log_prob += min(f32(0), row[eos_id] - node.lse)
				record_divergence(&out[ci], &eng.w.tok, node.argmax_id, eos_id, i32(len(r.candidates[ci])))
			}
		}
	}

	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}
	return .Done
}

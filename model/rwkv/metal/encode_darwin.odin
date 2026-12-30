#+build darwin
package rwkv_metal

import "core:mem"
import "core:sync"
import "core:time"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

import "konbu:model"
import "konbu:model/bpe"
import "konbu:model/rwkv"

@(private = "file")
Embed_Params :: struct {
	B, C: u32,
}

@(private = "file")
Layer_Norm_Params :: struct {
	row_offset, B, C: u32,
	eps:              f32,
}

@(private = "file")
Shift_Params :: struct {
	B, C, has_base, base_layer_off: u32,
}

@(private = "file")
Save_Shift_Params :: struct {
	C, layer_off:                   u32,
	save_row0, save_row1, save_row2: i32,
}

@(private = "file")
Linear_Params :: struct {
	M, N, K: u32,
}

@(private = "file")
Act_Params :: struct {
	total, C, mode: u32,
}

@(private = "file")
V_First_Params :: struct {
	total, C, is_layer0: u32,
}

@(private = "file")
Kk_Params :: struct {
	B, H, N: u32,
}

@(private = "file")
Wkv_Prompt_Params :: struct {
	B_prompt, H, N, has_base, layer_off: u32,
	save_row0, save_row1, save_row2:     i32,
}

@(private = "file")
Wkv_Trie_Params :: struct {
	step_offset, count, H, N, src_base_off, is_depth0, write_dst: u32,
}

@(private = "file")
Gn_Bonus_Gate_Params :: struct {
	B, H, N: u32,
	gn_eps:  f32,
}

@(private = "file")
Summary_Params :: struct {
	B, V, row_base, query_count: u32,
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

@(private = "file")
find_best_snapshot :: proc(eng: ^Metal_Engine, tokens: []u32) -> (base_snap: int, start_pos: int, exact_prompt: bool) {
	sp := &eng.snaps[rwkv.SNAP_PROMPT]
	if sp.valid && sp.token_len == len(tokens) && tokens_equal(sp.tokens[:sp.token_len], tokens) {
		return rwkv.SNAP_PROMPT, len(tokens), true
	}
	best_idx := -1
	best_len := 0
	for idx in 0 ..< rwkv.NUM_SNAPSHOTS {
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

@(private = "file")
find_output_tag_end :: proc(eng: ^Metal_Engine, tokens: []u32) -> int {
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

@(private = "file")
encode_act :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	buf: ^MTL.Buffer,
	bias_off: u64,
	total, C: int,
	mode: u32,
) {
	ap := Act_Params{total = u32(total), C = u32(C), mode = mode}
	enc->setComputePipelineState(eng.pso_elem_act)
	enc->setBuffer_offset_atIndex(buf, 0, 0)
	enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(bias_off), 1)
	enc->setBytes_length_atIndex(&ap, size_of(ap), 2)
	enc->dispatchThreadgroups({NS.UInteger((total + 255) / 256), 1, 1}, {256, 1, 1})
}

@(private = "file")
encode_add :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	dst_buf, src_buf: ^MTL.Buffer,
	total: int,
) {
	t := u32(total)
	enc->setComputePipelineState(eng.pso_add_inplace)
	enc->setBuffer_offset_atIndex(dst_buf, 0, 0)
	enc->setBuffer_offset_atIndex(src_buf, 0, 1)
	enc->setBytes_length_atIndex(&t, size_of(t), 2)
	enc->dispatchThreadgroups({NS.UInteger((total + 255) / 256), 1, 1}, {256, 1, 1})
}

// encode_rwkv_layers encodes all L RWKV-7 layers layer-by-layer inside ONE command encoder
// over B_total = B_prompt + n_nodes rows, reading each weight matrix ONCE per layer.
@(private = "file")
encode_rwkv_layers :: proc(
	eng: ^Metal_Engine,
	enc: ^MTL.ComputeCommandEncoder,
	B_prompt: int,
	n_nodes: int,
	max_depth: int,
	base_snap: int,
	save_rows: [rwkv.NUM_SNAPSHOTS]int,
) {
	B_total := B_prompt + n_nodes
	if B_total == 0 {
		return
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

	// 1. Embed tokens -> hidden [B_total, C].
	ep := Embed_Params{B = u32(B_total), C = u32(C)}
	enc->setComputePipelineState(eng.pso_embed)
	enc->setBuffer_offset_atIndex(eng.batch_tokens_buf, 0, 0)
	enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(eng.w.embed_off), 1)
	enc->setBuffer_offset_atIndex(eng.hidden_buf, 0, 2)
	enc->setBytes_length_atIndex(&ep, size_of(ep), 3)
	enc->dispatchThreadgroups({NS.UInteger((C + 63) / 64), NS.UInteger(B_total), 1}, {64, 1, 1})

	has_base := u32(1) if base_snap >= 0 else u32(0)
	base_idx := base_snap if base_snap >= 0 else 0
	base_wkv_buf := eng.snaps[base_idx].wkv_buf
	base_att_buf := eng.snaps[base_idx].att_buf
	base_ffn_buf := eng.snaps[base_idx].ffn_buf
	any_save := save_rows[0] >= 0 || save_rows[1] >= 0 || save_rows[2] >= 0

	// 2. All RWKV-7 blocks.
	for l in 0 ..< int(cfg.num_layers) {
		lw := &eng.w.layers[l]
		if l == 0 {
			encode_layer_norm(eng, enc, eng.hidden_buf, eng.w.ln0_w_off, eng.w.ln0_b_off, eng.hidden_buf, 0, B_total, C, cfg.norm_eps)
		}

		// 2a. ln1 + attention token shift + optional shift snapshot save.
		encode_layer_norm(eng, enc, eng.hidden_buf, lw.ln1_w_off, lw.ln1_b_off, eng.normed_buf, 0, B_total, C, cfg.norm_eps)

		sp := Shift_Params{B = u32(B_total), C = u32(C), has_base = has_base, base_layer_off = u32(l * C)}
		enc->setComputePipelineState(eng.pso_shift_att)
		enc->setBuffer_offset_atIndex(eng.normed_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.parent_row_buf, 0, 1)
		enc->setBuffer_offset_atIndex(base_att_buf, 0, 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.x_r_off), 3)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.x_w_off), 4)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.x_k_off), 5)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.x_v_off), 6)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.x_a_off), 7)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.x_g_off), 8)
		enc->setBuffer_offset_atIndex(eng.xr_buf, 0, 9)
		enc->setBuffer_offset_atIndex(eng.xw_buf, 0, 10)
		enc->setBuffer_offset_atIndex(eng.xk_buf, 0, 11)
		enc->setBuffer_offset_atIndex(eng.xv_buf, 0, 12)
		enc->setBuffer_offset_atIndex(eng.xa_buf, 0, 13)
		enc->setBuffer_offset_atIndex(eng.xg_buf, 0, 14)
		enc->setBytes_length_atIndex(&sp, size_of(sp), 15)
		enc->dispatchThreadgroups({NS.UInteger((C + 63) / 64), NS.UInteger(B_total), 1}, {64, 1, 1})

		if any_save {
			sv := Save_Shift_Params{
				C         = u32(C),
				layer_off = u32(l * C),
				save_row0 = i32(save_rows[0]),
				save_row1 = i32(save_rows[1]),
				save_row2 = i32(save_rows[2]),
			}
			enc->setComputePipelineState(eng.pso_save_shifts)
			enc->setBuffer_offset_atIndex(eng.normed_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.snaps[0].att_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.snaps[1].att_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.snaps[2].att_buf, 0, 3)
			enc->setBytes_length_atIndex(&sv, size_of(sv), 4)
			enc->dispatchThreadgroups({NS.UInteger((C + 63) / 64), 1, 1}, {64, 1, 1})
		}

		// 2b. R, K, V projections over all B_total rows.
		encode_linear(eng, enc, eng.xr_buf, lw.receptance_off, eng.r_buf, B_total, C, C)
		encode_linear(eng, enc, eng.xk_buf, lw.key_off, eng.k_buf, B_total, C, C)
		encode_linear(eng, enc, eng.xv_buf, lw.value_off, eng.v_buf, B_total, C, C)

		// 2c. LoRA gates: w_log, a, g, and v_first / v_gate.
		encode_linear(eng, enc, eng.xw_buf, lw.w1_off, eng.lora_tmp_buf, B_total, Rw, C)
		encode_act(eng, enc, eng.lora_tmp_buf, 0, B_total * Rw, Rw, 0) // tanh
		encode_linear(eng, enc, eng.lora_tmp_buf, lw.w2_off, eng.w_log_buf, B_total, C, Rw)
		encode_act(eng, enc, eng.w_log_buf, lw.w0_off, B_total * C, C, 3) // bias + w_log

		encode_linear(eng, enc, eng.xa_buf, lw.a1_off, eng.lora_tmp_buf, B_total, Ra, C)
		encode_linear(eng, enc, eng.lora_tmp_buf, lw.a2_off, eng.a_buf, B_total, C, Ra)
		encode_act(eng, enc, eng.a_buf, lw.a0_off, B_total * C, C, 4) // bias + sigmoid

		encode_linear(eng, enc, eng.xg_buf, lw.g1_off, eng.lora_tmp_buf, B_total, Rg, C)
		encode_act(eng, enc, eng.lora_tmp_buf, 0, B_total * Rg, Rg, 1) // sigmoid
		encode_linear(eng, enc, eng.lora_tmp_buf, lw.g2_off, eng.g_buf, B_total, C, Rg)

		if l == 0 {
			vf := V_First_Params{total = u32(B_total * C), C = u32(C), is_layer0 = 1}
			enc->setComputePipelineState(eng.pso_v_first)
			enc->setBuffer_offset_atIndex(eng.v_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.v_first_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.v_gate_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, 0, 3)
			enc->setBytes_length_atIndex(&vf, size_of(vf), 4)
			enc->dispatchThreadgroups({NS.UInteger((B_total * C + 255) / 256), 1, 1}, {256, 1, 1})
		} else {
			encode_linear(eng, enc, eng.xv_buf, lw.v1_off, eng.lora_tmp_buf, B_total, Rv, C)
			encode_linear(eng, enc, eng.lora_tmp_buf, lw.v2_off, eng.v_gate_buf, B_total, C, Rv)
			vf := V_First_Params{total = u32(B_total * C), C = u32(C), is_layer0 = 0}
			enc->setComputePipelineState(eng.pso_v_first)
			enc->setBuffer_offset_atIndex(eng.v_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.v_first_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.v_gate_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.v0_off), 3)
			enc->setBytes_length_atIndex(&vf, size_of(vf), 4)
			enc->dispatchThreadgroups({NS.UInteger((B_total * C + 255) / 256), 1, 1}, {256, 1, 1})
		}

		// 2d. kk normalization and k scaling.
		kkp := Kk_Params{B = u32(B_total), H = u32(H), N = u32(N)}
		enc->setComputePipelineState(eng.pso_kk_scale)
		enc->setBuffer_offset_atIndex(eng.k_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.a_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.k_k_off), 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.k_a_off), 3)
		enc->setBuffer_offset_atIndex(eng.kk_buf, 0, 4)
		enc->setBytes_length_atIndex(&kkp, size_of(kkp), 5)
		enc->dispatchThreadgroups({NS.UInteger(H), NS.UInteger(B_total), 1}, {32, 1, 1})

		// 2e. WKV recurrence: prompt chain, then trie levels via ping-pong banks.
		if B_prompt > 0 {
			wp := Wkv_Prompt_Params{
				B_prompt  = u32(B_prompt),
				H         = u32(H),
				N         = u32(N),
				has_base  = has_base,
				layer_off = u32(l * wkv_layer),
				save_row0 = i32(save_rows[0]),
				save_row1 = i32(save_rows[1]),
				save_row2 = i32(save_rows[2]),
			}
			enc->setComputePipelineState(eng.pso_wkv_prompt)
			enc->setBuffer_offset_atIndex(base_wkv_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.r_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.w_log_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.k_buf, 0, 3)
			enc->setBuffer_offset_atIndex(eng.v_buf, 0, 4)
			enc->setBuffer_offset_atIndex(eng.kk_buf, 0, 5)
			enc->setBuffer_offset_atIndex(eng.a_buf, 0, 6)
			enc->setBuffer_offset_atIndex(eng.y_buf, 0, 7)
			enc->setBuffer_offset_atIndex(eng.snaps[0].wkv_buf, 0, 8)
			enc->setBuffer_offset_atIndex(eng.snaps[1].wkv_buf, 0, 9)
			enc->setBuffer_offset_atIndex(eng.snaps[2].wkv_buf, 0, 10)
			enc->setBytes_length_atIndex(&wp, size_of(wp), 11)
			enc->dispatchThreadgroups({NS.UInteger(H), 1, 1}, {256, 1, 1})
		}

		if n_nodes > 0 {
			prev_bank := eng.trie_wkv_a_buf
			curr_bank := eng.trie_wkv_b_buf
			for d in 0 ..< max_depth {
				s0 := eng.level_starts[d]
				cnt := eng.level_starts[d + 1] - s0
				if cnt <= 0 {
					continue
				}
				src_buf := eng.snaps[rwkv.SNAP_PROMPT].wkv_buf if d == 0 else prev_bank
				wt := Wkv_Trie_Params{
					step_offset  = u32(s0),
					count        = u32(cnt),
					H            = u32(H),
					N            = u32(N),
					src_base_off = u32(l * wkv_layer) if d == 0 else 0,
					is_depth0    = 1 if d == 0 else 0,
					write_dst    = 1 if (d + 1 < max_depth) else 0,
				}
				enc->setComputePipelineState(eng.pso_wkv_trie)
				enc->setBuffer_offset_atIndex(src_buf, 0, 0)
				enc->setBuffer_offset_atIndex(curr_bank, 0, 1)
				enc->setBuffer_offset_atIndex(eng.trie_meta_buf, 0, 2)
				enc->setBuffer_offset_atIndex(eng.r_buf, 0, 3)
				enc->setBuffer_offset_atIndex(eng.w_log_buf, 0, 4)
				enc->setBuffer_offset_atIndex(eng.k_buf, 0, 5)
				enc->setBuffer_offset_atIndex(eng.v_buf, 0, 6)
				enc->setBuffer_offset_atIndex(eng.kk_buf, 0, 7)
				enc->setBuffer_offset_atIndex(eng.a_buf, 0, 8)
				enc->setBuffer_offset_atIndex(eng.y_buf, 0, 9)
				enc->setBytes_length_atIndex(&wt, size_of(wt), 10)
				enc->dispatchThreadgroups({NS.UInteger(H), NS.UInteger(cnt), 1}, {256, 1, 1})
				prev_bank, curr_bank = curr_bank, prev_bank
			}
		}

		// 2f. Fused GroupNorm + bonus + gate, then output projection + residual add.
		gn := Gn_Bonus_Gate_Params{B = u32(B_total), H = u32(H), N = u32(N), gn_eps = gn_eps}
		enc->setComputePipelineState(eng.pso_gn_bonus_gate)
		enc->setBuffer_offset_atIndex(eng.y_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.r_buf, 0, 1)
		enc->setBuffer_offset_atIndex(eng.k_buf, 0, 2)
		enc->setBuffer_offset_atIndex(eng.v_buf, 0, 3)
		enc->setBuffer_offset_atIndex(eng.g_buf, 0, 4)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.ln_x_w_off), 5)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.ln_x_b_off), 6)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.r_k_off), 7)
		enc->setBytes_length_atIndex(&gn, size_of(gn), 8)
		enc->dispatchThreadgroups({NS.UInteger(H), NS.UInteger(B_total), 1}, {32, 1, 1})

		encode_linear(eng, enc, eng.y_buf, lw.output_off, eng.branch_buf, B_total, C, C)
		encode_add(eng, enc, eng.hidden_buf, eng.branch_buf, B_total * C)

		// 2g. FFN: ln2 + token shift + optional shift save + key + sq_relu + value + residual add.
		encode_layer_norm(eng, enc, eng.hidden_buf, lw.ln2_w_off, lw.ln2_b_off, eng.normed_buf, 0, B_total, C, cfg.norm_eps)

		enc->setComputePipelineState(eng.pso_shift_ffn)
		enc->setBuffer_offset_atIndex(eng.normed_buf, 0, 0)
		enc->setBuffer_offset_atIndex(eng.parent_row_buf, 0, 1)
		enc->setBuffer_offset_atIndex(base_ffn_buf, 0, 2)
		enc->setBuffer_offset_atIndex(eng.matrices_buf, NS.UInteger(lw.ffn_x_k_off), 3)
		enc->setBuffer_offset_atIndex(eng.xk_buf, 0, 4)
		enc->setBytes_length_atIndex(&sp, size_of(sp), 5)
		enc->dispatchThreadgroups({NS.UInteger((C + 63) / 64), NS.UInteger(B_total), 1}, {64, 1, 1})

		if any_save {
			sv := Save_Shift_Params{
				C         = u32(C),
				layer_off = u32(l * C),
				save_row0 = i32(save_rows[0]),
				save_row1 = i32(save_rows[1]),
				save_row2 = i32(save_rows[2]),
			}
			enc->setComputePipelineState(eng.pso_save_shifts)
			enc->setBuffer_offset_atIndex(eng.normed_buf, 0, 0)
			enc->setBuffer_offset_atIndex(eng.snaps[0].ffn_buf, 0, 1)
			enc->setBuffer_offset_atIndex(eng.snaps[1].ffn_buf, 0, 2)
			enc->setBuffer_offset_atIndex(eng.snaps[2].ffn_buf, 0, 3)
			enc->setBytes_length_atIndex(&sv, size_of(sv), 4)
			enc->dispatchThreadgroups({NS.UInteger((C + 63) / 64), 1, 1}, {64, 1, 1})
		}

		encode_linear(eng, enc, eng.xk_buf, lw.ffn_key_off, eng.ffn_inner_buf, B_total, I, C)
		encode_act(eng, enc, eng.ffn_inner_buf, 0, B_total * I, I, 2) // sq_relu
		encode_linear(eng, enc, eng.ffn_inner_buf, lw.ffn_value_off, eng.branch_buf, B_total, C, I)
		encode_add(eng, enc, eng.hidden_buf, eng.branch_buf, B_total * C)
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
	C := int(cfg.hidden_size)
	V := int(cfg.vocab_size)
	encode_layer_norm(eng, enc, eng.hidden_buf, eng.w.ln_out_w_off, eng.w.ln_out_b_off, eng.head_norm_buf, row_offset, B_out, C, cfg.norm_eps)
	encode_linear(eng, enc, eng.head_norm_buf, eng.w.head_off, logits_out_buf, B_out, V, C)
}

// forward_raw_tokens evaluates a raw token sequence (optionally reusing snapshots) in at most 1 CB.
forward_raw_tokens :: proc(h: model.Handle, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	if h == nil {
		return false
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return rwkv.forward_raw_tokens((^rwkv.Engine)(eng.fallback_cpu), tokens, reuse_cache, out_logits)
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

	base_snap := -1
	start_pos := 0
	exact_prompt := false
	if reuse_cache {
		base_snap, start_pos, exact_prompt = find_best_snapshot(eng, tokens)
	}

	cached_logits := mem.slice_ptr((^f32)(eng.cached_last_logits_buf->contents()), V)
	if reuse_cache && exact_prompt {
		eng.last_request_cbs = 0
		copy(out_logits[:V], cached_logits)
		return true
	}

	B_prompt := len(tokens) - start_pos
	if !ensure_batch_buffers(eng, B_prompt) {
		return false
	}

	b_toks := mem.slice_ptr((^u32)(eng.batch_tokens_buf->contents()), eng.batch_cap)
	p_rows := mem.slice_ptr((^i32)(eng.parent_row_buf->contents()), eng.batch_cap)
	for b in 0 ..< B_prompt {
		b_toks[b] = tokens[start_pos + b]
		p_rows[b] = -1 if b == 0 else i32(b - 1)
	}

	save_rows := [rwkv.NUM_SNAPSHOTS]int{-1, -1, B_prompt - 1}
	tag_end := find_output_tag_end(eng, tokens)
	if tag_end > start_pos && tag_end < len(tokens) {
		if !(eng.snaps[rwkv.SNAP_CONTEXT].valid && eng.snaps[rwkv.SNAP_CONTEXT].token_len == tag_end &&
		     tokens_equal(eng.snaps[rwkv.SNAP_CONTEXT].tokens[:tag_end], tokens[:tag_end])) {
			save_rows[rwkv.SNAP_CONTEXT] = tag_end - start_pos - 1
		}
	} else if tag_end == len(tokens) {
		if !(eng.snaps[rwkv.SNAP_CONTEXT].valid && eng.snaps[rwkv.SNAP_CONTEXT].token_len == tag_end &&
		     tokens_equal(eng.snaps[rwkv.SNAP_CONTEXT].tokens[:tag_end], tokens[:tag_end])) {
			save_rows[rwkv.SNAP_CONTEXT] = B_prompt - 1
		}
	}

	for s in 0 ..< rwkv.NUM_SNAPSHOTS {
		if save_rows[s] >= 0 {
			eng.snaps[s].valid = false
		}
	}

	NS.scoped_autoreleasepool()
	cb := eng.queue->commandBufferWithUnretainedReferences()
	if cb == nil {
		return false
	}
	enc := cb->computeCommandEncoder()
	if enc == nil {
		return false
	}
	encode_rwkv_layers(eng, enc, B_prompt, 0, 0, base_snap, save_rows)
	encode_final_head(eng, enc, B_prompt - 1, 1, eng.cached_last_logits_buf)
	enc->endEncoding()

	sync.atomic_add_explicit(&eng.command_buffers_submitted, 1, .Acq_Rel)
	eng.last_request_cbs = 1
	cb->commit()
	cb->waitUntilCompleted()
	if cb->status() != .Completed {
		for s in 0 ..< rwkv.NUM_SNAPSHOTS {
			eng.snaps[s].valid = false
		}
		return false
	}
	gpu_s := cb->GPUEndTime() - cb->GPUStartTime()
	if gpu_s > 0 {
		sync.atomic_add_explicit(&eng.total_gpu_ns, u64(gpu_s * 1e9), .Acq_Rel)
	}

	for s in 0 ..< rwkv.NUM_SNAPSHOTS {
		if save_rows[s] >= 0 {
			sl := start_pos + save_rows[s] + 1
			copy(eng.snaps[s].tokens[:sl], tokens[:sl])
			eng.snaps[s].token_len = sl
			eng.snaps[s].valid = true
		}
	}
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

// score_handle scores up to MAX_CANDIDATES candidates in ONE 12-layer forward pass inside
@(private)
fits_handle :: proc(h: model.Handle, r: model.Request) -> bool {
	if h == nil {
		return false
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return rwkv.accelerate_adapter().fits(eng.fallback_cpu, r)
	}
	return rwkv.request_fits(&eng.w.tok, int(eng.w.config.max_seq), r)
}

// 1 Metal command buffer, reusing 2.43 MB state snapshots between keys.
@(private)
score_handle :: proc(h: model.Handle, r: model.Request, cancel: ^u32, out: []model.Score) -> model.Status {
	if h == nil || len(r.candidates) > model.MAX_CANDIDATES || len(out) < len(r.candidates) {
		return .Failed
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return rwkv.accelerate_adapter().score(eng.fallback_cpu, r, cancel, out)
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

	// 1. Tokenize candidates.
	cands: [model.MAX_CANDIDATES]rwkv.Candidate_Tokens
	n_cands := len(r.candidates)
	max_cand_tokens := 0
	for i in 0 ..< n_cands {
		n, ok := rwkv.encode_candidate(&eng.w.tok, r.candidates[i], cands[i].ids[:], cands[i].byte_offs[:])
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
	layout, p_ok := rwkv.build_prompt_tokens(
		&eng.w.tok, r.left, r.right, r.reading, max_cand_tokens, max_seq, prompt_buf[:],
	)
	if !p_ok || layout.total == 0 {
		return .Failed
	}
	prompt_tokens := prompt_buf[:layout.total]

	if st := check_stop(cancel, r.deadline); st != .Done {
		return st
	}

	// 3. Snapshot reuse lookup.
	base_snap, start_pos, exact_prompt := find_best_snapshot(eng, prompt_tokens)
	B_prompt := 0 if exact_prompt else (layout.total - start_pos)

	// 4. Build candidate prefix trie.
	max_depth := rwkv.build_candidate_trie(cands[:n_cands], &eng.trie_nodes)
	n_nodes := len(eng.trie_nodes)
	B_total := B_prompt + n_nodes

	if B_total > 0 && !ensure_batch_buffers(eng, B_total) {
		return .Failed
	}
	if n_nodes > 0 && !ensure_trie_buffers(eng, n_nodes) {
		return .Failed
	}
	total_queries := 0
	for ci in 0 ..< n_cands {
		total_queries += cands[ci].count
	}
	if total_queries > 0 && !ensure_gather_buffers(eng, total_queries) {
		return .Failed
	}

	// 5. Fill shared input metadata buffers.
	b_toks := mem.slice_ptr((^u32)(eng.batch_tokens_buf->contents()), eng.batch_cap)
	p_rows := mem.slice_ptr((^i32)(eng.parent_row_buf->contents()), eng.batch_cap)
	for b in 0 ..< B_prompt {
		b_toks[b] = prompt_tokens[start_pos + b]
		p_rows[b] = -1 if b == 0 else i32(b - 1)
	}
	for ni in 0 ..< n_nodes {
		row := B_prompt + ni
		b_toks[row] = eng.trie_nodes[ni].token_id
		p := eng.trie_nodes[ni].parent
		if p < 0 {
			p_rows[row] = i32(B_prompt - 1) if B_prompt > 0 else -1
		} else {
			p_rows[row] = i32(B_prompt) + p
		}
	}

	if n_nodes > 0 {
		t_meta := mem.slice_ptr((^Trie_Step_Meta)(eng.trie_meta_buf->contents()), eng.trie_cap)
		cursor := 0
		for d in 0 ..< max_depth {
			eng.level_starts[d] = cursor
			for ni in 0 ..< n_nodes {
				if int(eng.trie_nodes[ni].depth) == d {
					node := eng.trie_nodes[ni]
					t_meta[cursor] = Trie_Step_Meta{
						node_row    = u32(B_prompt + ni),
						parent_slot = u32(node.parent_slot),
						dst_slot    = u32(node.level_slot),
					}
					cursor += 1
				}
			}
		}
		eng.level_starts[max_depth] = cursor
	}

	cand_q_base: [model.MAX_CANDIDATES]int
	query_cursor := 0
	if total_queries > 0 {
		g_queries := mem.slice_ptr((^Gather_Query)(eng.gather_queries_buf->contents()), eng.gather_queries_cap)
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
	}

	save_rows := [rwkv.NUM_SNAPSHOTS]int{-1, -1, -1}
	if B_prompt > 0 {
		save_rows[rwkv.SNAP_PROMPT] = B_prompt - 1
		if layout.pre_reading_len > start_pos && layout.pre_reading_len < layout.total {
			save_rows[rwkv.SNAP_CONTEXT] = layout.pre_reading_len - start_pos - 1
		}
		if layout.pre_output_len > start_pos && layout.pre_output_len < layout.total {
			save_rows[rwkv.SNAP_READING] = layout.pre_output_len - start_pos - 1
		}
	}

	// 6. Encode ONE single 12-layer pass + ONE head GEMM inside 1 command buffer.
	if B_total > 0 {
		if st := check_stop(cancel, r.deadline); st != .Done {
			eng.last_request_cbs = 0
			return st
		}
		for s in 0 ..< rwkv.NUM_SNAPSHOTS {
			if save_rows[s] >= 0 {
				eng.snaps[s].valid = false
			}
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

		encode_rwkv_layers(eng, enc, B_prompt, n_nodes, max_depth, base_snap, save_rows)

		need_prompt := B_prompt > 0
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
			for s in 0 ..< rwkv.NUM_SNAPSHOTS {
				eng.snaps[s].valid = false
			}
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
			for s in 0 ..< rwkv.NUM_SNAPSHOTS {
				if save_rows[s] >= 0 {
					sl := start_pos + save_rows[s] + 1
					copy(eng.snaps[s].tokens[:sl], prompt_tokens[:sl])
					eng.snaps[s].token_len = sl
					eng.snaps[s].valid = true
				}
			}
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

	// 7. Assemble candidate log-probabilities and divergence offsets.
	cached_logits := mem.slice_ptr((^f32)(eng.cached_last_logits_buf->contents()), V)
	prompt_argmax, prompt_lse := rwkv.logits_summary(cached_logits)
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

package zenz

import "core:math"

// build_rope_tables fills cos_tbl and sin_tbl of shape [max_seq, head_dim / 2].
build_rope_tables :: proc(cos_tbl: []f32, sin_tbl: []f32, max_seq, head_dim: int, base: f32) {
	half := head_dim / 2
	for j in 0 ..< half {
		omega := math.pow(f64(base), -f64(2 * j) / f64(head_dim))
		for pos in 0 ..< max_seq {
			angle := f64(pos) * omega
			cos_tbl[pos * half + j] = f32(math.cos(angle))
			sin_tbl[pos * half + j] = f32(math.sin(angle))
		}
	}
}

// apply_rope_rows applies half-split RoPE in place to x of shape [B, num_heads, head_dim].
apply_rope_rows :: proc(
	x: []f32,
	cos_tbl: []f32,
	sin_tbl: []f32,
	positions: []int,
	B, num_heads, head_dim: int,
) {
	half := head_dim / 2
	row_stride := num_heads * head_dim
	for b in 0 ..< B {
		pos := positions[b]
		c_row := cos_tbl[pos * half : (pos + 1) * half]
		s_row := sin_tbl[pos * half : (pos + 1) * half]
		base_b := b * row_stride
		for h in 0 ..< num_heads {
			hv := x[base_b + h * head_dim : base_b + (h + 1) * head_dim]
			for j in 0 ..< half {
				x0 := hv[j]
				x1 := hv[j + half]
				c := c_row[j]
				s := s_row[j]
				hv[j] = x0 * c - x1 * s
				hv[j + half] = x1 * c + x0 * s
			}
		}
	}
}

@(private = "file")
dot_f32 :: proc(a, b: []f32, n: int) -> f32 {
	sum: f32 = 0
	for i in 0 ..< n {
		sum += a[i] * b[i]
	}
	return sum
}

// attention_prompt computes causal GQA self-attention for prompt tokens at positions
// start_pos ..< start_pos + B, writing their K/V into prompt_k and prompt_v.
attention_prompt :: proc(
	backend: Backend,
	x_norm: []f32,     // [B, H]
	out: []f32,        // [B, H]
	lw: ^Layer_Weights,
	prompt_k: []f32,   // [max_seq, KV]
	prompt_v: []f32,   // [max_seq, KV]
	cos_tbl: []f32,
	sin_tbl: []f32,
	scratch_q: []f32,  // [B, H]
	scratch_k: []f32,  // [B, KV]
	scratch_v: []f32,  // [B, KV]
	scratch_attn: []f32, // [B, H]
	scratch_scores: []f32, // [max_seq]
	start_pos: int,
	B: int,
	cfg: Model_Config,
) {
	H := int(cfg.hidden_size)
	nh := int(cfg.num_heads)
	nkv := int(cfg.num_kv_heads)
	hd := int(cfg.head_dim)
	kv_dim := nkv * hd
	group := nh / nkv
	scale := 1.0 / math.sqrt(f32(hd))

	linear(backend, scratch_q[:B * H], x_norm[:B * H], lw.q_proj, B, H, H)
	linear(backend, scratch_k[:B * kv_dim], x_norm[:B * H], lw.k_proj, B, kv_dim, H)
	linear(backend, scratch_v[:B * kv_dim], x_norm[:B * H], lw.v_proj, B, kv_dim, H)

	positions: [1024]int
	for b in 0 ..< B {
		positions[b] = start_pos + b
	}
	apply_rope_rows(scratch_q[:B * H], cos_tbl, sin_tbl, positions[:B], B, nh, hd)
	apply_rope_rows(scratch_k[:B * kv_dim], cos_tbl, sin_tbl, positions[:B], B, nkv, hd)

	// Store new K and V into the prompt KV cache.
	copy(prompt_k[start_pos * kv_dim : (start_pos + B) * kv_dim], scratch_k[:B * kv_dim])
	copy(prompt_v[start_pos * kv_dim : (start_pos + B) * kv_dim], scratch_v[:B * kv_dim])

	// Causal GQA attention for each query row b at position pos = start_pos + b.
	for b in 0 ..< B {
		pos := start_pos + b
		kv_len := pos + 1
		q_base := b * H
		a_base := b * H

		for qh in 0 ..< nh {
			kh := qh / group
			q_vec := scratch_q[q_base + qh * hd : q_base + (qh + 1) * hd]

			mx := f32(-1e30)
			for t in 0 ..< kv_len {
				k_off := t * kv_dim + kh * hd
				sc := dot_f32(q_vec, prompt_k[k_off : k_off + hd], hd) * scale
				scratch_scores[t] = sc
				if sc > mx {
					mx = sc
				}
			}

			sum_exp: f32 = 0
			for t in 0 ..< kv_len {
				e := math.exp(scratch_scores[t] - mx)
				scratch_scores[t] = e
				sum_exp += e
			}
			inv_sum := 1.0 / sum_exp

			a_vec := scratch_attn[a_base + qh * hd : a_base + (qh + 1) * hd]
			for d in 0 ..< hd {
				a_vec[d] = 0
			}
			for t in 0 ..< kv_len {
				w := scratch_scores[t] * inv_sum
				v_off := t * kv_dim + kh * hd
				v_vec := prompt_v[v_off : v_off + hd]
				for d in 0 ..< hd {
					a_vec[d] += w * v_vec[d]
				}
			}
		}
	}

	linear(backend, out[:B * H], scratch_attn[:B * H], lw.o_proj, B, H, H)
}

// attention_trie_level computes GQA attention for B nodes at a single trie depth.
// Each row b corresponds to trie node node_indices[b] at position prompt_len + depth.
// ancestors[b * (depth + 1) ..< (b + 1) * (depth + 1)] lists the trie node indices along
// the path from depth 0 to depth (ending with node_indices[b]).
attention_trie_level :: proc(
	backend: Backend,
	x_norm: []f32,         // [B, H]
	out: []f32,            // [B, H]
	lw: ^Layer_Weights,
	prompt_k: []f32,       // [max_seq, KV]
	prompt_v: []f32,       // [max_seq, KV]
	trie_k: []f32,         // [max_trie_nodes, KV]
	trie_v: []f32,         // [max_trie_nodes, KV]
	cos_tbl: []f32,
	sin_tbl: []f32,
	scratch_q: []f32,      // [B, H]
	scratch_k: []f32,      // [B, KV]
	scratch_v: []f32,      // [B, KV]
	scratch_attn: []f32,   // [B, H]
	scratch_scores: []f32, // [max_seq]
	node_indices: []int,   // [B]
	ancestors: []int,      // [B * (depth + 1)]
	prompt_len: int,
	depth: int,
	B: int,
	cfg: Model_Config,
) {
	H := int(cfg.hidden_size)
	nh := int(cfg.num_heads)
	nkv := int(cfg.num_kv_heads)
	hd := int(cfg.head_dim)
	kv_dim := nkv * hd
	group := nh / nkv
	scale := 1.0 / math.sqrt(f32(hd))
	pos := prompt_len + depth
	anc_len := depth + 1
	total_kv := prompt_len + anc_len

	linear(backend, scratch_q[:B * H], x_norm[:B * H], lw.q_proj, B, H, H)
	linear(backend, scratch_k[:B * kv_dim], x_norm[:B * H], lw.k_proj, B, kv_dim, H)
	linear(backend, scratch_v[:B * kv_dim], x_norm[:B * H], lw.v_proj, B, kv_dim, H)

	positions: [64]int
	// Every row in this trie level shares the same sequence position!
	if B <= len(positions) {
		for b in 0 ..< B {
			positions[b] = pos
		}
		apply_rope_rows(scratch_q[:B * H], cos_tbl, sin_tbl, positions[:B], B, nh, hd)
		apply_rope_rows(scratch_k[:B * kv_dim], cos_tbl, sin_tbl, positions[:B], B, nkv, hd)
	} else {
		// Fallback for large B: apply row by row.
		p1 := [1]int{pos}
		for b in 0 ..< B {
			apply_rope_rows(scratch_q[b * H : (b + 1) * H], cos_tbl, sin_tbl, p1[:], 1, nh, hd)
			apply_rope_rows(scratch_k[b * kv_dim : (b + 1) * kv_dim], cos_tbl, sin_tbl, p1[:], 1, nkv, hd)
		}
	}

	// Write each node's K/V into trie_k / trie_v at its trie node index.
	for b in 0 ..< B {
		nid := node_indices[b]
		copy(trie_k[nid * kv_dim : (nid + 1) * kv_dim], scratch_k[b * kv_dim : (b + 1) * kv_dim])
		copy(trie_v[nid * kv_dim : (nid + 1) * kv_dim], scratch_v[b * kv_dim : (b + 1) * kv_dim])
	}

	for b in 0 ..< B {
		q_base := b * H
		a_base := b * H
		anc_b := ancestors[b * anc_len : (b + 1) * anc_len]

		for qh in 0 ..< nh {
			kh := qh / group
			q_vec := scratch_q[q_base + qh * hd : q_base + (qh + 1) * hd]

			mx := f32(-1e30)
			// 1. Prompt prefix keys 0 ..< prompt_len.
			for t in 0 ..< prompt_len {
				k_off := t * kv_dim + kh * hd
				sc := dot_f32(q_vec, prompt_k[k_off : k_off + hd], hd) * scale
				scratch_scores[t] = sc
				if sc > mx {
					mx = sc
				}
			}
			// 2. Trie ancestor chain (including self).
			for j in 0 ..< anc_len {
				nid := anc_b[j]
				k_off := nid * kv_dim + kh * hd
				sc := dot_f32(q_vec, trie_k[k_off : k_off + hd], hd) * scale
				scratch_scores[prompt_len + j] = sc
				if sc > mx {
					mx = sc
				}
			}

			sum_exp: f32 = 0
			for t in 0 ..< total_kv {
				e := math.exp(scratch_scores[t] - mx)
				scratch_scores[t] = e
				sum_exp += e
			}
			inv_sum := 1.0 / sum_exp

			a_vec := scratch_attn[a_base + qh * hd : a_base + (qh + 1) * hd]
			for d in 0 ..< hd {
				a_vec[d] = 0
			}
			for t in 0 ..< prompt_len {
				w := scratch_scores[t] * inv_sum
				v_off := t * kv_dim + kh * hd
				v_vec := prompt_v[v_off : v_off + hd]
				for d in 0 ..< hd {
					a_vec[d] += w * v_vec[d]
				}
			}
			for j in 0 ..< anc_len {
				w := scratch_scores[prompt_len + j] * inv_sum
				nid := anc_b[j]
				v_off := nid * kv_dim + kh * hd
				v_vec := trie_v[v_off : v_off + hd]
				for d in 0 ..< hd {
					a_vec[d] += w * v_vec[d]
				}
			}
		}
	}

	linear(backend, out[:B * H], scratch_attn[:B * H], lw.o_proj, B, H, H)
}

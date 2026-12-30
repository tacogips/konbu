package rwkv

import "core:math"

// exp(-0.5), matching modeling_rwkv7.py (_INV_SQRT_E = 0.6065306597126334).
INV_SQRT_E :: f32(0.6065306597126334)

embed_tokens_f16 :: proc(out: []f32, embed: []f16, tokens: []u32, B, C: int) {
	for b in 0 ..< B {
		tid := int(tokens[b])
		src := embed[tid * C : (tid + 1) * C]
		dst := out[b * C : (b + 1) * C]
		for c in 0 ..< C {
			dst[c] = f32(src[c])
		}
	}
}

// layer_norm_f16 computes PyTorch nn.LayerNorm over [B, C] with f16 weight and bias.
layer_norm_f16 :: proc(out: []f32, x: []f32, weight: []f16, bias: []f16, B, C: int, eps: f32) {
	inv_c := f32(1.0) / f32(C)
	for b in 0 ..< B {
		xr := x[b * C : (b + 1) * C]
		orow := out[b * C : (b + 1) * C]
		mean := f32(0)
		for c in 0 ..< C {
			mean += xr[c]
		}
		mean *= inv_c
		var_sum := f32(0)
		for c in 0 ..< C {
			d := xr[c] - mean
			var_sum += d * d
		}
		inv_std := f32(1.0) / math.sqrt(var_sum * inv_c + eps)
		for c in 0 ..< C {
			orow[c] = (xr[c] - mean) * inv_std * f32(weight[c]) + f32(bias[c])
		}
	}
}

// group_norm_f16 computes PyTorch nn.GroupNorm(H, C, eps = norm_eps * head_dim) over [B, C].
group_norm_f16 :: proc(out: []f32, x: []f32, weight: []f16, bias: []f16, B, H, N: int, eps: f32) {
	C := H * N
	inv_n := f32(1.0) / f32(N)
	for b in 0 ..< B {
		for h in 0 ..< H {
			off := b * C + h * N
			xr := x[off : off + N]
			orow := out[off : off + N]
			w_h := weight[h * N : (h + 1) * N]
			b_h := bias[h * N : (h + 1) * N]
			mean := f32(0)
			for j in 0 ..< N {
				mean += xr[j]
			}
			mean *= inv_n
			var_sum := f32(0)
			for j in 0 ..< N {
				d := xr[j] - mean
				var_sum += d * d
			}
			inv_std := f32(1.0) / math.sqrt(var_sum * inv_n + eps)
			for j in 0 ..< N {
				orow[j] = (xr[j] - mean) * inv_std * f32(w_h[j]) + f32(b_h[j])
			}
		}
	}
}

// token_shift_att computes the 6 token-shifted inputs xr, xw, xk, xv, xa, xg for B rows.
// parent_row[b] >= 0 reads prev = attn_in[parent_row[b]]; parent_row[b] < 0 reads base_shift (or 0 if nil).
token_shift_att :: proc(
	attn_in: []f32,
	parent_row: []i32,
	base_shift: []f32,
	lw: ^Layer_Weights,
	xr, xw, xk, xv, xa, xg: []f32,
	B, C: int,
) {
	for b in 0 ..< B {
		cur := attn_in[b * C : (b + 1) * C]
		p := parent_row[b]
		has_prev := p >= 0 || base_shift != nil
		prev: []f32
		if p >= 0 {
			prev = attn_in[int(p) * C : (int(p) + 1) * C]
		} else if base_shift != nil {
			prev = base_shift[:C]
		}

		dr := xr[b * C : (b + 1) * C]
		dw := xw[b * C : (b + 1) * C]
		dk := xk[b * C : (b + 1) * C]
		dv := xv[b * C : (b + 1) * C]
		da := xa[b * C : (b + 1) * C]
		dg := xg[b * C : (b + 1) * C]

		for c in 0 ..< C {
			xc := cur[c]
			pv := prev[c] if has_prev else f32(0)
			d := pv - xc
			dr[c] = xc + f32(lw.x_r[c]) * d
			dw[c] = xc + f32(lw.x_w[c]) * d
			dk[c] = xc + f32(lw.x_k[c]) * d
			dv[c] = xc + f32(lw.x_v[c]) * d
			da[c] = xc + f32(lw.x_a[c]) * d
			dg[c] = xc + f32(lw.x_g[c]) * d
		}
	}
}

// token_shift_ffn computes FFN xk for B rows using parent_row / base_shift.
token_shift_ffn :: proc(
	ffn_in: []f32,
	parent_row: []i32,
	base_shift: []f32,
	ffn_x_k: []f16,
	xk: []f32,
	B, C: int,
) {
	for b in 0 ..< B {
		cur := ffn_in[b * C : (b + 1) * C]
		p := parent_row[b]
		has_prev := p >= 0 || base_shift != nil
		prev: []f32
		if p >= 0 {
			prev = ffn_in[int(p) * C : (int(p) + 1) * C]
		} else if base_shift != nil {
			prev = base_shift[:C]
		}
		dk := xk[b * C : (b + 1) * C]
		for c in 0 ..< C {
			xc := cur[c]
			pv := prev[c] if has_prev else f32(0)
			dk[c] = xc + f32(ffn_x_k[c]) * (pv - xc)
		}
	}
}

@(private = "file")
sigmoid_f32 :: proc(x: f32) -> f32 {
	return f32(1.0) / (f32(1.0) + math.exp(-x))
}

apply_tanh_inplace :: proc(x: []f32) {
	for i in 0 ..< len(x) {
		x[i] = math.tanh(x[i])
	}
}

apply_sigmoid_inplace :: proc(x: []f32) {
	for i in 0 ..< len(x) {
		x[i] = sigmoid_f32(x[i])
	}
}

apply_w_log_inplace :: proc(x: []f32) {
	for i in 0 ..< len(x) {
		x[i] = -INV_SQRT_E * sigmoid_f32(x[i])
	}
}

apply_sq_relu_inplace :: proc(x: []f32) {
	for i in 0 ..< len(x) {
		v := x[i]
		if v > 0 {
			x[i] = v * v
		} else {
			x[i] = 0
		}
	}
}

// prepare_kk_and_scale_k computes per-head L2-normalized kk = normalize(k * k_k) and
// scales k in-place by (1 + (a - 1) * k_a).
prepare_kk_and_scale_k :: proc(
	k: []f32,
	a: []f32,
	k_k: []f16,
	k_a: []f16,
	kk: []f32,
	B, H, N: int,
) {
	C := H * N
	for b in 0 ..< B {
		for h in 0 ..< H {
			off := b * C + h * N
			k_h := k[off : off + N]
			a_h := a[off : off + N]
			kk_h := kk[off : off + N]
			kk_w := k_k[h * N : (h + 1) * N]
			ka_w := k_a[h * N : (h + 1) * N]

			sq_sum := f32(0)
			for j in 0 ..< N {
				v := k_h[j] * f32(kk_w[j])
				kk_h[j] = v
				sq_sum += v * v
			}
			norm := math.sqrt(sq_sum)
			if norm < f32(1e-12) {
				norm = f32(1e-12)
			}
			inv_norm := f32(1.0) / norm
			for j in 0 ..< N {
				kk_h[j] *= inv_norm
				k_h[j] = k_h[j] * (f32(1.0) + (a_h[j] - f32(1.0)) * f32(ka_w[j]))
			}
		}
	}
}

// wkv_step_one updates WKV state [H, N, N] in place for one row and writes output y[0..H*N].
// Matches modeling_rwkv7.py:rwkv7_recurrent:
//   S_new[i, j] = S[i, j] * exp(w_log[j]) + (sum_m S[i, m] * (-kk[m])) * (kk[j] * a[j]) + v[i] * k[j]
//   y[i]        = sum_j S_new[i, j] * r[j]
wkv_step_one :: proc(
	state: []f32,
	r, w_log, k, v, kk, a: []f32,
	y_out: []f32,
	H, N: int,
) {
	decay: [128]f32
	b_vec: [128]f32
	for h in 0 ..< H {
		h_off := h * N
		s_base := h * N * N
		r_h := r[h_off : h_off + N]
		w_h := w_log[h_off : h_off + N]
		k_h := k[h_off : h_off + N]
		v_h := v[h_off : h_off + N]
		kk_h := kk[h_off : h_off + N]
		a_h := a[h_off : h_off + N]
		y_h := y_out[h_off : h_off + N]

		for j in 0 ..< N {
			decay[j] = math.exp(w_h[j])
			b_vec[j] = kk_h[j] * a_h[j]
		}

		for i in 0 ..< N {
			row := state[s_base + i * N : s_base + (i + 1) * N]
			sa := f32(0)
			for j in 0 ..< N {
				sa -= row[j] * kk_h[j]
			}
			vi := v_h[i]
			out_i := f32(0)
			for j in 0 ..< N {
				nv := row[j] * decay[j] + sa * b_vec[j] + vi * k_h[j]
				row[j] = nv
				out_i += nv * r_h[j]
			}
			y_h[i] = out_i
		}
	}
}

// apply_bonus_and_gate computes y = (y + bonus) * g in-place across B rows,
// where bonus[h, i] = (sum_j r[h, j] * k[h, j] * r_k[h, j]) * v[h, i].
apply_bonus_and_gate :: proc(
	y: []f32,
	r, k, v, g: []f32,
	r_k: []f16,
	B, H, N: int,
) {
	C := H * N
	for b in 0 ..< B {
		for h in 0 ..< H {
			off := b * C + h * N
			r_h := r[off : off + N]
			k_h := k[off : off + N]
			v_h := v[off : off + N]
			g_h := g[off : off + N]
			y_h := y[off : off + N]
			rk_h := r_k[h * N : (h + 1) * N]

			dot_h := f32(0)
			for j in 0 ..< N {
				dot_h += r_h[j] * k_h[j] * f32(rk_h[j])
			}
			for j in 0 ..< N {
				y_h[j] = (y_h[j] + dot_h * v_h[j]) * g_h[j]
			}
		}
	}
}

add_inplace :: proc(dst: []f32, src: []f32) {
	for i in 0 ..< len(dst) {
		dst[i] += src[i]
	}
}

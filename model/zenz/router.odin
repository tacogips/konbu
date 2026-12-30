package zenz

import "core:math"

// rms_norm_no_weight normalises each row of length dim with no learnable scale.
rms_norm_no_weight :: proc(out: []f32, x: []f32, B, dim: int, eps: f32) {
	inv_n := 1.0 / f32(dim)
	for b in 0 ..< B {
		xr := x[b * dim : (b + 1) * dim]
		orow := out[b * dim : (b + 1) * dim]
		sum_sq: f32 = 0
		for v in xr {
			sum_sq += v * v
		}
		scale := 1.0 / math.sqrt(sum_sq * inv_n + eps)
		for i in 0 ..< dim {
			orow[i] = xr[i] * scale
		}
	}
}

// rms_norm_weighted normalises each row of length dim and multiplies by weight[dim].
rms_norm_weighted :: proc(out: []f32, x: []f32, weight: []f32, B, dim: int, eps: f32) {
	inv_n := 1.0 / f32(dim)
	for b in 0 ..< B {
		xr := x[b * dim : (b + 1) * dim]
		orow := out[b * dim : (b + 1) * dim]
		sum_sq: f32 = 0
		for v in xr {
			sum_sq += v * v
		}
		scale := 1.0 / math.sqrt(sum_sq * inv_n + eps)
		for i in 0 ..< dim {
			orow[i] = xr[i] * scale * weight[i]
		}
	}
}

// stream_router_read runs StreamRouter on residual [B, S, H]:
// 1. RMSNorm over flattened [B, S*H] (no weight, eps=1e-6)
// 2. gates = linear(normed, router_w [2S, S*H]) + router_b [2S]
// 3. read_w = softmax(gates[:, :S]), write_g = 2 * sigmoid(gates[:, S:])
// 4. hidden[b, h] = sum_s residual[b, s, h] * read_w[b, s]
stream_router_read :: proc(
	backend: Backend,
	residual: []f32,
	router_w: []f32,
	router_b: []f32,
	hidden_out: []f32,
	write_out: []f32,
	scratch_norm: []f32,
	scratch_gates: []f32,
	B, num_streams, hidden: int,
	eps: f32,
) {
	joined_dim := num_streams * hidden
	two_s := 2 * num_streams

	rms_norm_no_weight(scratch_norm[:B * joined_dim], residual[:B * joined_dim], B, joined_dim, eps)
	linear_bias(backend, scratch_gates[:B * two_s], scratch_norm[:B * joined_dim], router_w, router_b, B, two_s, joined_dim)

	for b in 0 ..< B {
		g := scratch_gates[b * two_s : (b + 1) * two_s]
		// Softmax over first num_streams entries.
		mx := g[0]
		for s in 1 ..< num_streams {
			if g[s] > mx {
				mx = g[s]
			}
		}
		read_w: [8]f32
		sum_exp: f32 = 0
		for s in 0 ..< num_streams {
			e := math.exp(g[s] - mx)
			read_w[s] = e
			sum_exp += e
		}
		inv_sum := 1.0 / sum_exp
		for s in 0 ..< num_streams {
			read_w[s] *= inv_sum
		}

		// Write gates = 2 * sigmoid(gates[S..2S]).
		w_out := write_out[b * num_streams : (b + 1) * num_streams]
		for s in 0 ..< num_streams {
			w_out[s] = 2.0 / (1.0 + math.exp(-g[num_streams + s]))
		}

		// Weighted sum of streams into hidden_out[b, 0..hidden].
		h_out := hidden_out[b * hidden : (b + 1) * hidden]
		res_b := residual[b * joined_dim : (b + 1) * joined_dim]
		w0 := read_w[0]
		for h in 0 ..< hidden {
			h_out[h] = res_b[h] * w0
		}
		for s in 1 ..< num_streams {
			ws := read_w[s]
			s_off := s * hidden
			for h in 0 ..< hidden {
				h_out[h] += res_b[s_off + h] * ws
			}
		}
	}
}

// stream_router_write adds write_g[b, s] * branch[b, h] into residual[b, s, h].
stream_router_write :: proc(
	residual: []f32,
	branch: []f32,
	write_gates: []f32,
	B, num_streams, hidden: int,
) {
	joined_dim := num_streams * hidden
	for b in 0 ..< B {
		res_b := residual[b * joined_dim : (b + 1) * joined_dim]
		br_b := branch[b * hidden : (b + 1) * hidden]
		wg := write_gates[b * num_streams : (b + 1) * num_streams]
		for s in 0 ..< num_streams {
			w := wg[s]
			s_off := s * hidden
			for h in 0 ..< hidden {
				res_b[s_off + h] += w * br_b[h]
			}
		}
	}
}

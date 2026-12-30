package gpt2

import "core:simd"

Backend :: enum u8 {
	Plain,
	Accelerate,
}

SGEMM_BLOCK_N :: 128

// linear_f16 computes out[M, N] = x[M, K] @ w_f16[N, K]^T.
linear_f16 :: proc(
	backend: Backend,
	x: []f32,
	w_f16: []f16,
	out: []f32,
	w_scratch: []f32,
	M, N, K: int,
) {
	if M == 0 || N == 0 || K == 0 {
		return
	}
	if backend == .Accelerate && HAS_ACCELERATE && len(w_scratch) >= K {
		linear_f16_accelerate(x, w_f16, out, w_scratch, M, N, K)
		return
	}
	linear_f16_plain(x, w_f16, out, M, N, K)
}

// linear_f16_bias computes out[M, N] = x[M, K] @ w_f16[N, K]^T + bias_f16[N].
linear_f16_bias :: proc(
	backend: Backend,
	x: []f32,
	w_f16: []f16,
	bias_f16: []f16,
	out: []f32,
	w_scratch: []f32,
	M, N, K: int,
) {
	linear_f16(backend, x, w_f16, out, w_scratch, M, N, K)
	add_bias_f16_inplace(out, bias_f16, M, N)
}

// linear_matrix computes out[M, N] = x[M, K] @ w[N, K]^T
// for F16, Q8_G64, or Q6_G64 affine-quantized weight matrices.
linear_matrix :: proc(
	backend: Backend,
	x: []f32,
	w: Matrix_Weight,
	out: []f32,
	w_scratch: []f32,
	M, N, K: int,
	x64_scratch: []#simd[2]f64 = nil,
) {
	if M == 0 || N == 0 || K == 0 {
		return
	}
	switch w.dtype {
	case .F16:
		linear_f16(backend, x, w.f16_data, out, w_scratch, M, N, K)
	case .Q8_G64:
		if backend == .Accelerate && HAS_ACCELERATE && len(w_scratch) >= K {
			linear_q8_accelerate(x, w.q8_data, w.q8_scales, w.q8_biases, out, w_scratch, M, N, K)
		} else {
			linear_q8_plain(x, w.q8_data, w.q8_scales, w.q8_biases, out, M, N, K, x64_scratch)
		}
	case .Q6_G64:
		if backend == .Accelerate && HAS_ACCELERATE && len(w_scratch) >= K {
			linear_q6_accelerate(x, w.q6_data, w.q8_scales, w.q8_biases, out, w_scratch, M, N, K)
		} else {
			linear_q6_plain(x, w.q6_data, w.q8_scales, w.q8_biases, out, M, N, K, x64_scratch)
		}
	}
}

// linear_matrix_bias computes out[M, N] = x[M, K] @ w[N, K]^T + bias_f16[N]
// for F16, Q8_G64, or Q6_G64 affine-quantized weight matrices.
linear_matrix_bias :: proc(
	backend: Backend,
	x: []f32,
	w: Matrix_Weight,
	bias_f16: []f16,
	out: []f32,
	w_scratch: []f32,
	M, N, K: int,
	x64_scratch: []#simd[2]f64 = nil,
) {
	if M == 0 || N == 0 || K == 0 {
		return
	}
	linear_matrix(backend, x, w, out, w_scratch, M, N, K, x64_scratch)
	add_bias_f16_inplace(out, bias_f16, M, N)
}

@(private = "file")
add_bias_f16_inplace :: proc(out: []f32, bias_f16: []f16, M, N: int) {
	if len(bias_f16) >= N {
		for m in 0 ..< M {
			row := out[m * N : (m + 1) * N]
			for n in 0 ..< N {
				row[n] += f32(bias_f16[n])
			}
		}
	}
}

@(private = "file")
MAX_STACK_Q8_GROUPS :: 64 // covers K <= 4096 (genmai-90M K<=3072, genmai-310M K<=4096)

@(private = "file")
linear_q8_plain :: proc(x: []f32, q8: []u8, scales, biases: []f16, out: []f32, M, N, K: int, x64_scratch: []#simd[2]f64) {
	n_groups := K / Q8_GROUP_SIZE
	half_K := K / 2
	has_x64 := len(x64_scratch) >= 8 * half_K
	m := 0
	// Tile 8 rows of x while streaming q8 100% sequentially across n in 0..<N.
	// Pre-widens x0..x7 into x64_scratch and precomputes per-group x sums ONCE per 8-row tile,
	// eliminating 4,096x redundant f32->f64 conversions while keeping exact f64 FMA accuracy.
	for ; m + 7 < M; m += 8 {
		x0 := x[(m + 0) * K : (m + 1) * K]
		x1 := x[(m + 1) * K : (m + 2) * K]
		x2 := x[(m + 2) * K : (m + 3) * K]
		x3 := x[(m + 3) * K : (m + 4) * K]
		x4 := x[(m + 4) * K : (m + 5) * K]
		x5 := x[(m + 5) * K : (m + 6) * K]
		x6 := x[(m + 6) * K : (m + 7) * K]
		x7 := x[(m + 7) * K : (m + 8) * K]
		o0 := out[(m + 0) * N : (m + 1) * N]
		o1 := out[(m + 1) * N : (m + 2) * N]
		o2 := out[(m + 2) * N : (m + 3) * N]
		o3 := out[(m + 3) * N : (m + 4) * N]
		o4 := out[(m + 4) * N : (m + 5) * N]
		o5 := out[(m + 5) * N : (m + 6) * N]
		o6 := out[(m + 6) * N : (m + 7) * N]
		o7 := out[(m + 7) * N : (m + 8) * N]

		xsum: [8][MAX_STACK_Q8_GROUPS]f64
		use_xsum := n_groups <= MAX_STACK_Q8_GROUPS
		if has_x64 && use_xsum {
			w0 := x64_scratch[0 * half_K : 1 * half_K]
			w1 := x64_scratch[1 * half_K : 2 * half_K]
			w2 := x64_scratch[2 * half_K : 3 * half_K]
			w3 := x64_scratch[3 * half_K : 4 * half_K]
			w4 := x64_scratch[4 * half_K : 5 * half_K]
			w5 := x64_scratch[5 * half_K : 6 * half_K]
			w6 := x64_scratch[6 * half_K : 7 * half_K]
			w7 := x64_scratch[7 * half_K : 8 * half_K]
			for g in 0 ..< n_groups {
				g2 := g * (Q8_GROUP_SIZE / 2)
				s0, s1, s2, s3, s4, s5, s6, s7: f64
				for j2 in 0 ..< Q8_GROUP_SIZE / 2 {
					idx2 := g2 + j2
					k := idx2 * 2
					a0, b0 := f64(x0[k]), f64(x0[k + 1]); w0[idx2] = {a0, b0}; s0 += a0 + b0
					a1, b1 := f64(x1[k]), f64(x1[k + 1]); w1[idx2] = {a1, b1}; s1 += a1 + b1
					a2, b2 := f64(x2[k]), f64(x2[k + 1]); w2[idx2] = {a2, b2}; s2 += a2 + b2
					a3, b3 := f64(x3[k]), f64(x3[k + 1]); w3[idx2] = {a3, b3}; s3 += a3 + b3
					a4, b4 := f64(x4[k]), f64(x4[k + 1]); w4[idx2] = {a4, b4}; s4 += a4 + b4
					a5, b5 := f64(x5[k]), f64(x5[k + 1]); w5[idx2] = {a5, b5}; s5 += a5 + b5
					a6, b6 := f64(x6[k]), f64(x6[k + 1]); w6[idx2] = {a6, b6}; s6 += a6 + b6
					a7, b7 := f64(x7[k]), f64(x7[k + 1]); w7[idx2] = {a7, b7}; s7 += a7 + b7
				}
				xsum[0][g] = s0; xsum[1][g] = s1; xsum[2][g] = s2; xsum[3][g] = s3
				xsum[4][g] = s4; xsum[5][g] = s5; xsum[6][g] = s6; xsum[7][g] = s7
			}
			for n in 0 ..< N {
				q_row := q8[n * K : (n + 1) * K]
				s_row := scales[n * n_groups : (n + 1) * n_groups]
				b_row := biases[n * n_groups : (n + 1) * n_groups]
				acc0, acc1, acc2, acc3: f64
				acc4, acc5, acc6, acc7: f64
				for g in 0 ..< n_groups {
					sc := f64(f32(s_row[g]))
					bi := f64(f32(b_row[g]))
					g2 := g * (Q8_GROUP_SIZE / 2)
					v0, v1, v2, v3: #simd[2]f64
					v4, v5, v6, v7: #simd[2]f64
					for j2 in 0 ..< Q8_GROUP_SIZE / 2 {
						idx2 := g2 + j2
						k := idx2 * 2
						qv := #simd[2]f64{f64(q_row[k]), f64(q_row[k + 1])}
						v0 = simd.fused_mul_add(w0[idx2], qv, v0)
						v1 = simd.fused_mul_add(w1[idx2], qv, v1)
						v2 = simd.fused_mul_add(w2[idx2], qv, v2)
						v3 = simd.fused_mul_add(w3[idx2], qv, v3)
						v4 = simd.fused_mul_add(w4[idx2], qv, v4)
						v5 = simd.fused_mul_add(w5[idx2], qv, v5)
						v6 = simd.fused_mul_add(w6[idx2], qv, v6)
						v7 = simd.fused_mul_add(w7[idx2], qv, v7)
					}
					d0 := transmute([2]f64)v0; d1 := transmute([2]f64)v1
					d2 := transmute([2]f64)v2; d3 := transmute([2]f64)v3
					d4 := transmute([2]f64)v4; d5 := transmute([2]f64)v5
					d6 := transmute([2]f64)v6; d7 := transmute([2]f64)v7
					acc0 += (d0[0] + d0[1]) * sc + xsum[0][g] * bi
					acc1 += (d1[0] + d1[1]) * sc + xsum[1][g] * bi
					acc2 += (d2[0] + d2[1]) * sc + xsum[2][g] * bi
					acc3 += (d3[0] + d3[1]) * sc + xsum[3][g] * bi
					acc4 += (d4[0] + d4[1]) * sc + xsum[4][g] * bi
					acc5 += (d5[0] + d5[1]) * sc + xsum[5][g] * bi
					acc6 += (d6[0] + d6[1]) * sc + xsum[6][g] * bi
					acc7 += (d7[0] + d7[1]) * sc + xsum[7][g] * bi
				}
				o0[n] = f32(acc0); o1[n] = f32(acc1); o2[n] = f32(acc2); o3[n] = f32(acc3)
				o4[n] = f32(acc4); o5[n] = f32(acc5); o6[n] = f32(acc6); o7[n] = f32(acc7)
			}
			continue
		}

		for n in 0 ..< N {
			q_row := q8[n * K : (n + 1) * K]
			s_row := scales[n * n_groups : (n + 1) * n_groups]
			b_row := biases[n * n_groups : (n + 1) * n_groups]
			acc0, acc1, acc2, acc3: f64
			acc4, acc5, acc6, acc7: f64
			for g in 0 ..< n_groups {
				sc := f64(f32(s_row[g]))
				bi := f64(f32(b_row[g]))
				k0 := g * Q8_GROUP_SIZE
				v0, v1, v2, v3: #simd[2]f64
				v4, v5, v6, v7: #simd[2]f64
				s0, s1, s2, s3, s4, s5, s6, s7: f64
				for j := 0; j < Q8_GROUP_SIZE; j += 2 {
					k := k0 + j
					qv := #simd[2]f64{f64(q_row[k + 0]), f64(q_row[k + 1])}
					a0, b0 := f64(x0[k]), f64(x0[k + 1]); s0 += a0 + b0; v0 = simd.fused_mul_add(#simd[2]f64{a0, b0}, qv, v0)
					a1, b1 := f64(x1[k]), f64(x1[k + 1]); s1 += a1 + b1; v1 = simd.fused_mul_add(#simd[2]f64{a1, b1}, qv, v1)
					a2, b2 := f64(x2[k]), f64(x2[k + 1]); s2 += a2 + b2; v2 = simd.fused_mul_add(#simd[2]f64{a2, b2}, qv, v2)
					a3, b3 := f64(x3[k]), f64(x3[k + 1]); s3 += a3 + b3; v3 = simd.fused_mul_add(#simd[2]f64{a3, b3}, qv, v3)
					a4, b4 := f64(x4[k]), f64(x4[k + 1]); s4 += a4 + b4; v4 = simd.fused_mul_add(#simd[2]f64{a4, b4}, qv, v4)
					a5, b5 := f64(x5[k]), f64(x5[k + 1]); s5 += a5 + b5; v5 = simd.fused_mul_add(#simd[2]f64{a5, b5}, qv, v5)
					a6, b6 := f64(x6[k]), f64(x6[k + 1]); s6 += a6 + b6; v6 = simd.fused_mul_add(#simd[2]f64{a6, b6}, qv, v6)
					a7, b7 := f64(x7[k]), f64(x7[k + 1]); s7 += a7 + b7; v7 = simd.fused_mul_add(#simd[2]f64{a7, b7}, qv, v7)
				}
				d0 := transmute([2]f64)v0; d1 := transmute([2]f64)v1
				d2 := transmute([2]f64)v2; d3 := transmute([2]f64)v3
				d4 := transmute([2]f64)v4; d5 := transmute([2]f64)v5
				d6 := transmute([2]f64)v6; d7 := transmute([2]f64)v7
				acc0 += (d0[0] + d0[1]) * sc + s0 * bi
				acc1 += (d1[0] + d1[1]) * sc + s1 * bi
				acc2 += (d2[0] + d2[1]) * sc + s2 * bi
				acc3 += (d3[0] + d3[1]) * sc + s3 * bi
				acc4 += (d4[0] + d4[1]) * sc + s4 * bi
				acc5 += (d5[0] + d5[1]) * sc + s5 * bi
				acc6 += (d6[0] + d6[1]) * sc + s6 * bi
				acc7 += (d7[0] + d7[1]) * sc + s7 * bi
			}
			o0[n] = f32(acc0); o1[n] = f32(acc1); o2[n] = f32(acc2); o3[n] = f32(acc3)
			o4[n] = f32(acc4); o5[n] = f32(acc5); o6[n] = f32(acc6); o7[n] = f32(acc7)
		}
	}
	// Tile 4 rows of x per weight row.
	for ; m + 3 < M; m += 4 {
		x0 := x[(m + 0) * K : (m + 1) * K]
		x1 := x[(m + 1) * K : (m + 2) * K]
		x2 := x[(m + 2) * K : (m + 3) * K]
		x3 := x[(m + 3) * K : (m + 4) * K]
		o0 := out[(m + 0) * N : (m + 1) * N]
		o1 := out[(m + 1) * N : (m + 2) * N]
		o2 := out[(m + 2) * N : (m + 3) * N]
		o3 := out[(m + 3) * N : (m + 4) * N]

		xsum: [4][MAX_STACK_Q8_GROUPS]f64
		use_xsum := n_groups <= MAX_STACK_Q8_GROUPS
		if has_x64 && use_xsum {
			w0 := x64_scratch[0 * half_K : 1 * half_K]
			w1 := x64_scratch[1 * half_K : 2 * half_K]
			w2 := x64_scratch[2 * half_K : 3 * half_K]
			w3 := x64_scratch[3 * half_K : 4 * half_K]
			for g in 0 ..< n_groups {
				g2 := g * (Q8_GROUP_SIZE / 2)
				s0, s1, s2, s3: f64
				for j2 in 0 ..< Q8_GROUP_SIZE / 2 {
					idx2 := g2 + j2
					k := idx2 * 2
					a0, b0 := f64(x0[k]), f64(x0[k + 1]); w0[idx2] = {a0, b0}; s0 += a0 + b0
					a1, b1 := f64(x1[k]), f64(x1[k + 1]); w1[idx2] = {a1, b1}; s1 += a1 + b1
					a2, b2 := f64(x2[k]), f64(x2[k + 1]); w2[idx2] = {a2, b2}; s2 += a2 + b2
					a3, b3 := f64(x3[k]), f64(x3[k + 1]); w3[idx2] = {a3, b3}; s3 += a3 + b3
				}
				xsum[0][g] = s0; xsum[1][g] = s1; xsum[2][g] = s2; xsum[3][g] = s3
			}
			for n in 0 ..< N {
				q_row := q8[n * K : (n + 1) * K]
				s_row := scales[n * n_groups : (n + 1) * n_groups]
				b_row := biases[n * n_groups : (n + 1) * n_groups]
				acc0, acc1, acc2, acc3: f64
				for g in 0 ..< n_groups {
					sc := f64(f32(s_row[g]))
					bi := f64(f32(b_row[g]))
					g2 := g * (Q8_GROUP_SIZE / 2)
					v0, v1, v2, v3: #simd[2]f64
					for j2 in 0 ..< Q8_GROUP_SIZE / 2 {
						idx2 := g2 + j2
						k := idx2 * 2
						qv := #simd[2]f64{f64(q_row[k]), f64(q_row[k + 1])}
						v0 = simd.fused_mul_add(w0[idx2], qv, v0)
						v1 = simd.fused_mul_add(w1[idx2], qv, v1)
						v2 = simd.fused_mul_add(w2[idx2], qv, v2)
						v3 = simd.fused_mul_add(w3[idx2], qv, v3)
					}
					d0 := transmute([2]f64)v0; d1 := transmute([2]f64)v1
					d2 := transmute([2]f64)v2; d3 := transmute([2]f64)v3
					acc0 += (d0[0] + d0[1]) * sc + xsum[0][g] * bi
					acc1 += (d1[0] + d1[1]) * sc + xsum[1][g] * bi
					acc2 += (d2[0] + d2[1]) * sc + xsum[2][g] * bi
					acc3 += (d3[0] + d3[1]) * sc + xsum[3][g] * bi
				}
				o0[n] = f32(acc0); o1[n] = f32(acc1); o2[n] = f32(acc2); o3[n] = f32(acc3)
			}
			continue
		}

		for n in 0 ..< N {
			q_row := q8[n * K : (n + 1) * K]
			s_row := scales[n * n_groups : (n + 1) * n_groups]
			b_row := biases[n * n_groups : (n + 1) * n_groups]
			acc0, acc1, acc2, acc3: f64
			for g in 0 ..< n_groups {
				sc := f64(f32(s_row[g]))
				bi := f64(f32(b_row[g]))
				k0 := g * Q8_GROUP_SIZE
				v0, v1, v2, v3: #simd[2]f64
				s0, s1, s2, s3: f64
				for j := 0; j < Q8_GROUP_SIZE; j += 2 {
					k := k0 + j
					qv := #simd[2]f64{f64(q_row[k + 0]), f64(q_row[k + 1])}
					a0, b0 := f64(x0[k]), f64(x0[k + 1]); s0 += a0 + b0; v0 = simd.fused_mul_add(#simd[2]f64{a0, b0}, qv, v0)
					a1, b1 := f64(x1[k]), f64(x1[k + 1]); s1 += a1 + b1; v1 = simd.fused_mul_add(#simd[2]f64{a1, b1}, qv, v1)
					a2, b2 := f64(x2[k]), f64(x2[k + 1]); s2 += a2 + b2; v2 = simd.fused_mul_add(#simd[2]f64{a2, b2}, qv, v2)
					a3, b3 := f64(x3[k]), f64(x3[k + 1]); s3 += a3 + b3; v3 = simd.fused_mul_add(#simd[2]f64{a3, b3}, qv, v3)
				}
				d0 := transmute([2]f64)v0; d1 := transmute([2]f64)v1
				d2 := transmute([2]f64)v2; d3 := transmute([2]f64)v3
				acc0 += (d0[0] + d0[1]) * sc + s0 * bi
				acc1 += (d1[0] + d1[1]) * sc + s1 * bi
				acc2 += (d2[0] + d2[1]) * sc + s2 * bi
				acc3 += (d3[0] + d3[1]) * sc + s3 * bi
			}
			o0[n] = f32(acc0); o1[n] = f32(acc1); o2[n] = f32(acc2); o3[n] = f32(acc3)
		}
	}
	for ; m < M; m += 1 {
		x_row := x[m * K : (m + 1) * K]
		out_row := out[m * N : (m + 1) * N]
		xsum: [MAX_STACK_Q8_GROUPS]f64
		use_xsum := n_groups <= MAX_STACK_Q8_GROUPS
		if has_x64 && use_xsum {
			w0 := x64_scratch[0 : half_K]
			for g in 0 ..< n_groups {
				g2 := g * (Q8_GROUP_SIZE / 2)
				s0: f64
				for j2 in 0 ..< Q8_GROUP_SIZE / 2 {
					idx2 := g2 + j2
					k := idx2 * 2
					a0, b0 := f64(x_row[k]), f64(x_row[k + 1]); w0[idx2] = {a0, b0}; s0 += a0 + b0
				}
				xsum[g] = s0
			}
			for n in 0 ..< N {
				q_row := q8[n * K : (n + 1) * K]
				s_row := scales[n * n_groups : (n + 1) * n_groups]
				b_row := biases[n * n_groups : (n + 1) * n_groups]
				acc: f64
				for g in 0 ..< n_groups {
					sc := f64(f32(s_row[g]))
					bi := f64(f32(b_row[g]))
					g2 := g * (Q8_GROUP_SIZE / 2)
					vv: #simd[2]f64
					for j2 in 0 ..< Q8_GROUP_SIZE / 2 {
						idx2 := g2 + j2
						k := idx2 * 2
						vv = simd.fused_mul_add(w0[idx2], #simd[2]f64{f64(q_row[k]), f64(q_row[k + 1])}, vv)
					}
					dd := transmute([2]f64)vv
					acc += (dd[0] + dd[1]) * sc + xsum[g] * bi
				}
				out_row[n] = f32(acc)
			}
			continue
		}
		for n in 0 ..< N {
			q_row := q8[n * K : (n + 1) * K]
			s_row := scales[n * n_groups : (n + 1) * n_groups]
			b_row := biases[n * n_groups : (n + 1) * n_groups]
			acc: f64
			for g in 0 ..< n_groups {
				sc := f64(f32(s_row[g]))
				bi := f64(f32(b_row[g]))
				k0 := g * Q8_GROUP_SIZE
				vv: #simd[2]f64
				xs: f64
				for j := 0; j < Q8_GROUP_SIZE; j += 2 {
					k := k0 + j
					a0, b0 := f64(x_row[k]), f64(x_row[k + 1])
					xs += a0 + b0
					vv = simd.fused_mul_add(#simd[2]f64{a0, b0}, #simd[2]f64{f64(q_row[k + 0]), f64(q_row[k + 1])}, vv)
				}
				dd := transmute([2]f64)vv
				acc += (dd[0] + dd[1]) * sc + xs * bi
			}
			out_row[n] = f32(acc)
		}
	}
}

@(private = "file")
linear_q6_plain :: proc(x: []f32, q6: []u8, scales, biases: []f16, out: []f32, M, N, K: int, x64_scratch: []#simd[2]f64) {
	n_groups := K / Q6_GROUP_SIZE
	half_K := K / 2
	has_x64 := len(x64_scratch) >= 4 * half_K
	m := 0
	for ; m + 3 < M; m += 4 {
		x0 := x[(m + 0) * K : (m + 1) * K]
		x1 := x[(m + 1) * K : (m + 2) * K]
		x2 := x[(m + 2) * K : (m + 3) * K]
		x3 := x[(m + 3) * K : (m + 4) * K]
		o0 := out[(m + 0) * N : (m + 1) * N]
		o1 := out[(m + 1) * N : (m + 2) * N]
		o2 := out[(m + 2) * N : (m + 3) * N]
		o3 := out[(m + 3) * N : (m + 4) * N]

		xsum: [4][MAX_STACK_Q8_GROUPS]f64
		if has_x64 && n_groups <= MAX_STACK_Q8_GROUPS {
			w0 := x64_scratch[0 * half_K : 1 * half_K]
			w1 := x64_scratch[1 * half_K : 2 * half_K]
			w2 := x64_scratch[2 * half_K : 3 * half_K]
			w3 := x64_scratch[3 * half_K : 4 * half_K]
			for g in 0 ..< n_groups {
				g2 := g * (Q6_GROUP_SIZE / 2)
				s0, s1, s2, s3: f64
				for j2 in 0 ..< Q6_GROUP_SIZE / 2 {
					idx2 := g2 + j2
					k := idx2 * 2
					a0, b0 := f64(x0[k]), f64(x0[k + 1]); w0[idx2] = {a0, b0}; s0 += a0 + b0
					a1, b1 := f64(x1[k]), f64(x1[k + 1]); w1[idx2] = {a1, b1}; s1 += a1 + b1
					a2, b2 := f64(x2[k]), f64(x2[k + 1]); w2[idx2] = {a2, b2}; s2 += a2 + b2
					a3, b3 := f64(x3[k]), f64(x3[k + 1]); w3[idx2] = {a3, b3}; s3 += a3 + b3
				}
				xsum[0][g] = s0; xsum[1][g] = s1; xsum[2][g] = s2; xsum[3][g] = s3
			}
			for n in 0 ..< N {
				s_row := scales[n * n_groups : (n + 1) * n_groups]
				b_row := biases[n * n_groups : (n + 1) * n_groups]
				acc0, acc1, acc2, acc3: f64
				for g in 0 ..< n_groups {
					sc := f64(f32(s_row[g]))
					bi := f64(f32(b_row[g]))
					grp_off := (n * n_groups + g) * Q6_GROUP_BYTES
					grp := q6[grp_off : grp_off + Q6_GROUP_BYTES]
					g2 := g * (Q6_GROUP_SIZE / 2)
					v0, v1, v2, v3: #simd[2]f64
					for j2 in 0 ..< Q6_GROUP_SIZE / 2 {
						idx2 := g2 + j2
						ql := grp[j2]
						qh := grp[32 + (j2 >> 1)]
						shift := uint((j2 & 1) * 4)
						q0 := (ql & 0xF) | (((qh >> shift) & 0x3) << 4)
						q1 := (ql >> 4) | (((qh >> (shift + 2)) & 0x3) << 4)
						qv := #simd[2]f64{f64(q0), f64(q1)}
						v0 = simd.fused_mul_add(w0[idx2], qv, v0)
						v1 = simd.fused_mul_add(w1[idx2], qv, v1)
						v2 = simd.fused_mul_add(w2[idx2], qv, v2)
						v3 = simd.fused_mul_add(w3[idx2], qv, v3)
					}
					d0 := transmute([2]f64)v0; d1 := transmute([2]f64)v1
					d2 := transmute([2]f64)v2; d3 := transmute([2]f64)v3
					acc0 += (d0[0] + d0[1]) * sc + xsum[0][g] * bi
					acc1 += (d1[0] + d1[1]) * sc + xsum[1][g] * bi
					acc2 += (d2[0] + d2[1]) * sc + xsum[2][g] * bi
					acc3 += (d3[0] + d3[1]) * sc + xsum[3][g] * bi
				}
				o0[n] = f32(acc0); o1[n] = f32(acc1); o2[n] = f32(acc2); o3[n] = f32(acc3)
			}
			continue
		}
		for n in 0 ..< N {
			s_row := scales[n * n_groups : (n + 1) * n_groups]
			b_row := biases[n * n_groups : (n + 1) * n_groups]
			acc0, acc1, acc2, acc3: f64
			for g in 0 ..< n_groups {
				sc := f64(f32(s_row[g]))
				bi := f64(f32(b_row[g]))
				grp_off := (n * n_groups + g) * Q6_GROUP_BYTES
				grp := q6[grp_off : grp_off + Q6_GROUP_BYTES]
				k0 := g * Q6_GROUP_SIZE
				for j in 0 ..< Q6_GROUP_SIZE {
					wf := f64(unpack_q6_val(grp, j)) * sc + bi
					acc0 += f64(x0[k0 + j]) * wf
					acc1 += f64(x1[k0 + j]) * wf
					acc2 += f64(x2[k0 + j]) * wf
					acc3 += f64(x3[k0 + j]) * wf
				}
			}
			o0[n] = f32(acc0); o1[n] = f32(acc1); o2[n] = f32(acc2); o3[n] = f32(acc3)
		}
	}
	for ; m < M; m += 1 {
		x_row := x[m * K : (m + 1) * K]
		out_row := out[m * N : (m + 1) * N]
		for n in 0 ..< N {
			s_row := scales[n * n_groups : (n + 1) * n_groups]
			b_row := biases[n * n_groups : (n + 1) * n_groups]
			acc: f64
			for g in 0 ..< n_groups {
				sc := f64(f32(s_row[g]))
				bi := f64(f32(b_row[g]))
				grp_off := (n * n_groups + g) * Q6_GROUP_BYTES
				grp := q6[grp_off : grp_off + Q6_GROUP_BYTES]
				k0 := g * Q6_GROUP_SIZE
				for j in 0 ..< Q6_GROUP_SIZE {
					acc += f64(x_row[k0 + j]) * (f64(unpack_q6_val(grp, j)) * sc + bi)
				}
			}
			out_row[n] = f32(acc)
		}
	}
}

@(private = "file")
linear_f16_plain :: proc(x: []f32, w_f16: []f16, out: []f32, M, N, K: int) {
	m := 0
	for ; m + 3 < M; m += 4 {
		x0 := x[(m + 0) * K : (m + 1) * K]
		x1 := x[(m + 1) * K : (m + 2) * K]
		x2 := x[(m + 2) * K : (m + 3) * K]
		x3 := x[(m + 3) * K : (m + 4) * K]
		o0 := out[(m + 0) * N : (m + 1) * N]
		o1 := out[(m + 1) * N : (m + 2) * N]
		o2 := out[(m + 2) * N : (m + 3) * N]
		o3 := out[(m + 3) * N : (m + 4) * N]
		for n in 0 ..< N {
			w_row := w_f16[n * K : (n + 1) * K]
			v0, v1, v2, v3: #simd[4]f32
			k := 0
			for ; k + 3 < K; k += 4 {
				wv := #simd[4]f32{f32(w_row[k + 0]), f32(w_row[k + 1]), f32(w_row[k + 2]), f32(w_row[k + 3])}
				v0 += #simd[4]f32{x0[k + 0], x0[k + 1], x0[k + 2], x0[k + 3]} * wv
				v1 += #simd[4]f32{x1[k + 0], x1[k + 1], x1[k + 2], x1[k + 3]} * wv
				v2 += #simd[4]f32{x2[k + 0], x2[k + 1], x2[k + 2], x2[k + 3]} * wv
				v3 += #simd[4]f32{x3[k + 0], x3[k + 1], x3[k + 2], x3[k + 3]} * wv
			}
			a0 := transmute([4]f32)v0
			a1 := transmute([4]f32)v1
			a2 := transmute([4]f32)v2
			a3 := transmute([4]f32)v3
			s0 := (a0[0] + a0[1]) + (a0[2] + a0[3])
			s1 := (a1[0] + a1[1]) + (a1[2] + a1[3])
			s2 := (a2[0] + a2[1]) + (a2[2] + a2[3])
			s3 := (a3[0] + a3[1]) + (a3[2] + a3[3])
			for ; k < K; k += 1 {
				wf := f32(w_row[k])
				s0 += x0[k] * wf
				s1 += x1[k] * wf
				s2 += x2[k] * wf
				s3 += x3[k] * wf
			}
			o0[n] = s0
			o1[n] = s1
			o2[n] = s2
			o3[n] = s3
		}
	}
	for ; m < M; m += 1 {
		x_row := x[m * K : (m + 1) * K]
		out_row := out[m * N : (m + 1) * N]
		for n in 0 ..< N {
			w_row := w_f16[n * K : (n + 1) * K]
			vv: #simd[4]f32
			k := 0
			for ; k + 3 < K; k += 4 {
				wv := #simd[4]f32{f32(w_row[k + 0]), f32(w_row[k + 1]), f32(w_row[k + 2]), f32(w_row[k + 3])}
				vv += #simd[4]f32{x_row[k + 0], x_row[k + 1], x_row[k + 2], x_row[k + 3]} * wv
			}
			aa := transmute([4]f32)vv
			sum := (aa[0] + aa[1]) + (aa[2] + aa[3])
			for ; k < K; k += 1 {
				sum += x_row[k] * f32(w_row[k])
			}
			out_row[n] = sum
		}
	}
}

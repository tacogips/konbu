package zenz

import "core:simd"

Backend :: enum u8 {
	Plain,
	Accelerate,
}

// linear computes out[M, N] = x[M, K] @ w[N, K]^T (all row-major, w mapped directly).
linear :: proc(backend: Backend, out: []f32, x: []f32, w: []f32, M, N, K: int) {
	if M == 0 || N == 0 || K == 0 {
		return
	}
	#partial switch backend {
	case .Accelerate:
		linear_accelerate(out, x, w, M, N, K)
	case .Plain:
		linear_plain(out, x, w, M, N, K)
	}
}

// linear_bias computes out[M, N] = x[M, K] @ w[N, K]^T + bias[N].
linear_bias :: proc(backend: Backend, out: []f32, x: []f32, w: []f32, bias: []f32, M, N, K: int) {
	linear(backend, out, x, w, M, N, K)
	for m in 0 ..< M {
		row := out[m * N : (m + 1) * N]
		for n in 0 ..< N {
			row[n] += bias[n]
		}
	}
}

// linear_plain computes out[M, N] = x[M, K] @ w[N, K]^T using portable 4-wide Odin SIMD.
linear_plain :: proc(out: []f32, x: []f32, w: []f32, M, N, K: int) {
	k4 := K & ~int(3)
	for m in 0 ..< M {
		x_row := x[m * K : (m + 1) * K]
		out_row := out[m * N : (m + 1) * N]
		for n in 0 ..< N {
			w_row := w[n * K : (n + 1) * K]
			acc0 := #simd[4]f32{0, 0, 0, 0}
			acc1 := #simd[4]f32{0, 0, 0, 0}
			k := 0
			for k + 8 <= k4 {
				vx0 := (^[4]f32)(&x_row[k])^
				vw0 := (^[4]f32)(&w_row[k])^
				vx1 := (^[4]f32)(&x_row[k + 4])^
				vw1 := (^[4]f32)(&w_row[k + 4])^
				acc0 = simd.fused_mul_add(transmute(#simd[4]f32)vx0, transmute(#simd[4]f32)vw0, acc0)
				acc1 = simd.fused_mul_add(transmute(#simd[4]f32)vx1, transmute(#simd[4]f32)vw1, acc1)
				k += 8
			}
			for k < k4 {
				vx := (^[4]f32)(&x_row[k])^
				vw := (^[4]f32)(&w_row[k])^
				acc0 = simd.fused_mul_add(transmute(#simd[4]f32)vx, transmute(#simd[4]f32)vw, acc0)
				k += 4
			}
			acc := acc0 + acc1
			arr := transmute([4]f32)acc
			sum := (arr[0] + arr[1]) + (arr[2] + arr[3])
			for k < K {
				sum += x_row[k] * w_row[k]
				k += 1
			}
			out_row[n] = sum
		}
	}
}

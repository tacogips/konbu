package rwkv

Backend :: enum u8 {
	Plain,
	Accelerate,
}

// Block size in output rows when widening f16 weights to f32 for Accelerate sgemm.
SGEMM_BLOCK_N :: 128

// linear_f16 computes out[M, N] = x[M, K] @ w_f16[N, K]^T.
// W_f16 is widened on the fly (never copied persistently in full).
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
linear_f16_plain :: proc(x: []f32, w_f16: []f16, out: []f32, M, N, K: int) {
	for m in 0 ..< M {
		x_row := x[m * K : (m + 1) * K]
		out_row := out[m * N : (m + 1) * N]
		for n in 0 ..< N {
			w_row := w_f16[n * K : (n + 1) * K]
			acc0 := f32(0)
			acc1 := f32(0)
			acc2 := f32(0)
			acc3 := f32(0)
			k := 0
			for ; k + 3 < K; k += 4 {
				acc0 += x_row[k + 0] * f32(w_row[k + 0])
				acc1 += x_row[k + 1] * f32(w_row[k + 1])
				acc2 += x_row[k + 2] * f32(w_row[k + 2])
				acc3 += x_row[k + 3] * f32(w_row[k + 3])
			}
			sum := (acc0 + acc1) + (acc2 + acc3)
			for ; k < K; k += 1 {
				sum += x_row[k] * f32(w_row[k])
			}
			out_row[n] = sum
		}
	}
}

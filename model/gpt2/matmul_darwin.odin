#+build darwin
package gpt2

import "core:c"

HAS_ACCELERATE :: true
DEFAULT_BACKEND :: Backend.Accelerate

// Selected by design 8.6 whole-request benchmark on genmai-90M and genmai-310M
// (design-docs/measurements.md): Metal wins on both workloads; keep-awake does not meet >= 20%.
DEFAULT_ADAPTER_BACKEND :: "metal"
KEEP_AWAKE_DEFAULT :: false

foreign import accelerate "system:Accelerate.framework"

@(private = "file")
CBLAS_ROW_MAJOR :: c.int(101)
@(private = "file")
CBLAS_NO_TRANS :: c.int(111)
@(private = "file")
CBLAS_TRANS :: c.int(112)

@(default_calling_convention = "c")
foreign accelerate {
	cblas_sgemm :: proc(
		order: c.int,
		trans_a: c.int,
		trans_b: c.int,
		m: c.int,
		n: c.int,
		k: c.int,
		alpha: f32,
		a: [^]f32,
		lda: c.int,
		b: [^]f32,
		ldb: c.int,
		beta: f32,
		out: [^]f32,
		ldc: c.int,
	) ---
}

linear_f16_accelerate :: proc(
	x: []f32,
	w_f16: []f16,
	out: []f32,
	w_scratch: []f32,
	M, N, K: int,
) {
	max_rows := min(SGEMM_BLOCK_N, len(w_scratch) / K)
	if max_rows <= 0 {
		return
	}
	for n0 := 0; n0 < N; n0 += max_rows {
		nb := min(max_rows, N - n0)
		src := w_f16[n0 * K : (n0 + nb) * K]
		dst := w_scratch[:nb * K]
		for i in 0 ..< nb * K {
			dst[i] = f32(src[i])
		}
		cblas_sgemm(
			CBLAS_ROW_MAJOR,
			CBLAS_NO_TRANS,
			CBLAS_TRANS,
			c.int(M),
			c.int(nb),
			c.int(K),
			1.0,
			raw_data(x),
			c.int(K),
			raw_data(dst),
			c.int(K),
			0.0,
			&out[n0],
			c.int(N),
		)
	}
}

linear_q8_accelerate :: proc(
	x: []f32,
	q8: []u8,
	scales: []f16,
	biases: []f16,
	out: []f32,
	w_scratch: []f32,
	M, N, K: int,
) {
	max_rows := min(SGEMM_BLOCK_N, len(w_scratch) / K)
	if max_rows <= 0 {
		return
	}
	n_groups := K / Q8_GROUP_SIZE
	for n0 := 0; n0 < N; n0 += max_rows {
		nb := min(max_rows, N - n0)
		dst := w_scratch[:nb * K]
		for r in 0 ..< nb {
			rn := n0 + r
			q_row := q8[rn * K : (rn + 1) * K]
			s_row := scales[rn * n_groups : (rn + 1) * n_groups]
			b_row := biases[rn * n_groups : (rn + 1) * n_groups]
			d_row := dst[r * K : (r + 1) * K]
			for g in 0 ..< n_groups {
				sc := f32(s_row[g])
				bi := f32(b_row[g])
				scv := #simd[4]f32{sc, sc, sc, sc}
				biv := #simd[4]f32{bi, bi, bi, bi}
				k0 := g * Q8_GROUP_SIZE
				for j := 0; j < Q8_GROUP_SIZE; j += 4 {
					k := k0 + j
					qv := #simd[4]f32{
						f32(q_row[k + 0]), f32(q_row[k + 1]),
						f32(q_row[k + 2]), f32(q_row[k + 3]),
					}
					wv := transmute([4]f32)(qv * scv + biv)
					d_row[k + 0] = wv[0]
					d_row[k + 1] = wv[1]
					d_row[k + 2] = wv[2]
					d_row[k + 3] = wv[3]
				}
			}
		}
		cblas_sgemm(
			CBLAS_ROW_MAJOR,
			CBLAS_NO_TRANS,
			CBLAS_TRANS,
			c.int(M),
			c.int(nb),
			c.int(K),
			1.0,
			raw_data(x),
			c.int(K),
			raw_data(dst),
			c.int(K),
			0.0,
			&out[n0],
			c.int(N),
		)
	}
}

linear_q6_accelerate :: proc(
	x: []f32,
	q6: []u8,
	scales: []f16,
	biases: []f16,
	out: []f32,
	w_scratch: []f32,
	M, N, K: int,
) {
	max_rows := min(SGEMM_BLOCK_N, len(w_scratch) / K)
	if max_rows <= 0 {
		return
	}
	n_groups := K / Q6_GROUP_SIZE
	for n0 := 0; n0 < N; n0 += max_rows {
		nb := min(max_rows, N - n0)
		dst := w_scratch[:nb * K]
		for r in 0 ..< nb {
			rn := n0 + r
			s_row := scales[rn * n_groups : (rn + 1) * n_groups]
			b_row := biases[rn * n_groups : (rn + 1) * n_groups]
			d_row := dst[r * K : (r + 1) * K]
			for g in 0 ..< n_groups {
				sc := f32(s_row[g])
				bi := f32(b_row[g])
				grp_off := (rn * n_groups + g) * Q6_GROUP_BYTES
				grp := q6[grp_off : grp_off + Q6_GROUP_BYTES]
				k0 := g * Q6_GROUP_SIZE
				for j in 0 ..< Q6_GROUP_SIZE {
					d_row[k0 + j] = f32(unpack_q6_val(grp, j)) * sc + bi
				}
			}
		}
		cblas_sgemm(
			CBLAS_ROW_MAJOR,
			CBLAS_NO_TRANS,
			CBLAS_TRANS,
			c.int(M),
			c.int(nb),
			c.int(K),
			1.0,
			raw_data(x),
			c.int(K),
			raw_data(dst),
			c.int(K),
			0.0,
			&out[n0],
			c.int(N),
		)
	}
}

#+build darwin
package rwkv

import "core:c"

HAS_ACCELERATE :: true
DEFAULT_BACKEND :: Backend.Accelerate

// Backend choice for nagamochi-v1-stage2 per design 8.6 (updated after model:bench).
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

// linear_f16_accelerate widens blocks of f16 rows into a reusable scratch buffer and
// calls Accelerate cblas_sgemm, avoiding any full-matrix f32 copy (design 4.3).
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

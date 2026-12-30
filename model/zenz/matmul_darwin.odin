#+build darwin
package zenz

foreign import accelerate "system:Accelerate.framework"

@(private = "file")
CBLAS_ORDER :: enum i32 {
	RowMajor = 101,
	ColMajor = 102,
}

@(private = "file")
CBLAS_TRANSPOSE :: enum i32 {
	NoTrans   = 111,
	Trans     = 112,
	ConjTrans = 113,
}

@(default_calling_convention = "c")
foreign accelerate {
	cblas_sgemm :: proc(
		order: CBLAS_ORDER,
		transA: CBLAS_TRANSPOSE,
		transB: CBLAS_TRANSPOSE,
		M: i32,
		N: i32,
		K: i32,
		alpha: f32,
		A: [^]f32,
		lda: i32,
		B: [^]f32,
		ldb: i32,
		beta: f32,
		C: [^]f32,
		ldc: i32,
	) ---
}

// Chosen by design 8.6 whole-request benchmark (see design-docs/measurements.md):
// Metal wins 120ms p95 (with idle starts) by >2.5x over Accelerate; keep-awake does not
// meet the 20% p95 threshold and is disabled. CPU Accelerate stays linked as fallback.
DEFAULT_ADAPTER_BACKEND :: "metal"
KEEP_AWAKE_DEFAULT :: false

@(private)
DEFAULT_BACKEND :: Backend.Accelerate

@(private)
linear_accelerate :: proc(out: []f32, x: []f32, w: []f32, M, N, K: int) {
	cblas_sgemm(
		.RowMajor,
		.NoTrans,
		.Trans,
		i32(M),
		i32(N),
		i32(K),
		1.0,
		raw_data(x),
		i32(K),
		raw_data(w),
		i32(K),
		0.0,
		raw_data(out),
		i32(N),
	)
}

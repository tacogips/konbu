#+build !darwin
package gpt2

HAS_ACCELERATE :: false
DEFAULT_BACKEND :: Backend.Plain

linear_f16_accelerate :: proc(
	x: []f32,
	w_f16: []f16,
	out: []f32,
	w_scratch: []f32,
	M, N, K: int,
) {
	_ = x
	_ = w_f16
	_ = out
	_ = w_scratch
	_ = M
	_ = N
	_ = K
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
	_ = x
	_ = q8
	_ = scales
	_ = biases
	_ = out
	_ = w_scratch
	_ = M
	_ = N
	_ = K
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
	_ = x
	_ = q6
	_ = scales
	_ = biases
	_ = out
	_ = w_scratch
	_ = M
	_ = N
	_ = K
}

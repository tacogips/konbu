#+build !darwin
package rwkv

HAS_ACCELERATE :: false
DEFAULT_BACKEND :: Backend.Plain
DEFAULT_ADAPTER_BACKEND :: "plain"
KEEP_AWAKE_DEFAULT :: false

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

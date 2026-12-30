#+build !darwin
package zenz

DEFAULT_ADAPTER_BACKEND :: "plain"
KEEP_AWAKE_DEFAULT :: false

@(private)
DEFAULT_BACKEND :: Backend.Plain

@(private)
linear_accelerate :: proc(out: []f32, x: []f32, w: []f32, M, N, K: int) {
	linear_plain(out, x, w, M, N, K)
}

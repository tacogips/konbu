#+build !darwin
package zenz_metal

import "base:runtime"

import "konbu:model"
import "konbu:model/zenz"

Open_Options :: struct {
	simulate_missing_device: bool,
	simulate_pipeline_fail:  bool,
	enable_keep_awake:       bool,
}

adapter :: proc() -> model.Adapter {
	return zenz.plain_adapter()
}

open_with_options :: proc(dir: string, opts: Open_Options, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	_ = opts
	return zenz.open_with_backend(dir, .Plain, allocator)
}

forward_raw_tokens :: proc(h: model.Handle, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	return zenz.forward_raw_tokens((^zenz.Engine)(h), tokens, reuse_cache, out_logits)
}

command_buffers_submitted :: proc(h: model.Handle) -> u64 {
	_ = h
	return 0
}

last_request_command_buffers :: proc(h: model.Handle) -> u64 {
	_ = h
	return 0
}

total_gpu_ns :: proc(h: model.Handle) -> u64 {
	_ = h
	return 0
}

weights_are_zero_copy :: proc(h: model.Handle) -> bool {
	_ = h
	return false
}

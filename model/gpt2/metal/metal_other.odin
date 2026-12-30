#+build !darwin
package gpt2_metal

import "base:runtime"

import "konbu:model"
import "konbu:model/gpt2"

Open_Options :: struct {
	simulate_missing_device:    bool,
	simulate_pipeline_fail:     bool,
	enable_keep_awake:          bool,
	self_lm_weight:             f32,
	use_custom_lm_weight:       bool,
	self_lm_right_weight:       f32,
	use_custom_lm_right_weight: bool,
}

adapter :: proc() -> model.Adapter {
	return gpt2.adapter()
}

open_with_options :: proc(dir: string, opts: Open_Options, allocator := context.allocator) -> (model.Handle, model.Error) {
	h, err := gpt2.adapter().open(dir, allocator)
	if err == .None {
		if opts.use_custom_lm_weight {
			gpt2.set_self_lm_weight(h, opts.self_lm_weight)
		}
		if opts.use_custom_lm_right_weight {
			gpt2.set_self_lm_right_weight(h, opts.self_lm_right_weight)
		}
	}
	return h, err
}

set_self_lm_weight :: proc(h: model.Handle, w: f32) {
	gpt2.set_self_lm_weight(h, w)
}

set_self_lm_right_weight :: proc(h: model.Handle, w: f32) {
	gpt2.set_self_lm_right_weight(h, w)
}

forward_raw_tokens :: proc(h: model.Handle, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool {
	return gpt2.forward_raw_tokens((^gpt2.Engine)(h), tokens, reuse_cache, out_logits)
}

weights_are_zero_copy :: proc(h: model.Handle) -> bool {
	_ = h
	return false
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

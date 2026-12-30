package konbu_model

// Adapter registry and checked backend/parity open helpers for `cmd/konbu-model`.
// Every supported model family is bound in one table (`default_adapters`) with
// one implementation file per family (`adapter_zenz.odin`, `adapter_rwkv.odin`).
// Shared CLI commands (`fetch`, `conformance`, `parity-eval`, `tokenize`, `bench`)
// operate strictly through `Adapter_Binding` with zero family branches.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"

import "konbu:model"
import "konbu:model/bpe"
import model_fetch "konbu:model/fetch"

COMMON_PAGE_SIZE :: 16384

Backend_Kind :: enum {
	Metal,
	Metal_Keep_Awake,
	Accelerate,
	Plain,
}

Open_Backend_Options :: struct {
	simulate_missing_device: bool,
	simulate_pipeline_fail:  bool,
}

expected_backend_name :: proc(kind: Backend_Kind) -> string {
	switch kind {
	case .Metal, .Metal_Keep_Awake:
		return "metal"
	case .Accelerate:
		return "accelerate"
	case .Plain:
		return "plain"
	}
	return ""
}

backend_kind_label :: proc(kind: Backend_Kind) -> string {
	switch kind {
	case .Metal:
		return "metal"
	case .Metal_Keep_Awake:
		return "metal+keep_awake"
	case .Accelerate:
		return "accelerate"
	case .Plain:
		return "plain"
	}
	return ""
}

parse_backend_name :: proc(s: string) -> (Backend_Kind, bool) {
	switch s {
	case "metal":
		return .Metal, true
	case "metal+keep_awake":
		return .Metal_Keep_Awake, true
	case "accelerate":
		return .Accelerate, true
	case "plain":
		return .Plain, true
	}
	return .Plain, false
}

Parity_Session :: struct {
	userdata:    rawptr,
	tok:         ^bpe.Table,
	vocab_size:  int,
	backend:     string,
	forward_raw: proc(s: ^Parity_Session, tokens: []u32, reuse_cache: bool, out_logits: []f32) -> bool,
	close:       proc(s: ^Parity_Session),
}

Tokenizer_Session :: struct {
	userdata: rawptr,
	tok:      ^bpe.Table,
	max_seq:  int,
	close:    proc(s: ^Tokenizer_Session),
}

Request_Shape :: struct {
	prompt_tokens: int,
	trie_nodes:    int,
	trie_depth:    int,
}

Adapter_Binding :: struct {
	adapter:                      string,
	convert:                      model_fetch.Convert_Proc,
	slow_plain_cpu:               bool,
	max_score_command_buffers:    u64, // 0 defaults to 1
	open_backend:                 proc(kind: Backend_Kind, model_dir: string, opts: Open_Backend_Options, allocator: runtime.Allocator) -> (ad: model.Adapter, h: model.Handle, err: model.Error),
	open_parity:                  proc(kind: Backend_Kind, model_dir: string, opts: Open_Backend_Options, allocator: runtime.Allocator) -> (sess: Parity_Session, err_msg: string, ok: bool),
	open_tokenizer:               proc(model_dir: string, allocator: runtime.Allocator) -> (sess: Tokenizer_Session, err_msg: string, ok: bool),
	encode_request_shape:         proc(ts: ^Tokenizer_Session, req: model.Request, prompt_out: []u32) -> (shape: Request_Shape, ok: bool),
	weights_zero_copy:            proc(h: model.Handle) -> bool,
	command_buffers_submitted:    proc(h: model.Handle) -> u64,
	last_request_command_buffers: proc(h: model.Handle) -> u64,
	total_gpu_ns:                 proc(h: model.Handle) -> u64,
	extra_conformance:            proc(binding: ^Adapter_Binding, valid_dir: string, iters: int) -> bool,
}

@(private = "file")
g_default_adapters: [3]Adapter_Binding
@(private = "file")
g_default_adapters_once: sync.Once

@(private = "file")
init_default_adapters :: proc() {
	g_default_adapters = [3]Adapter_Binding{
		zenz_binding(),
		rwkv_binding(),
		gpt2_binding(),
	}
}

// default_adapters returns the single CLI registry table of supported model families.
default_adapters :: proc() -> []Adapter_Binding {
	sync.once_do(&g_default_adapters_once, init_default_adapters)
	return g_default_adapters[:]
}

find_adapter :: proc(bindings: []Adapter_Binding, adapter_name: string) -> (^Adapter_Binding, bool) {
	if len(adapter_name) == 0 {
		return nil, false
	}
	for i in 0 ..< len(bindings) {
		if bindings[i].adapter == adapter_name {
			return &bindings[i], true
		}
	}
	return nil, false
}

format_registered_adapters :: proc(bindings: []Adapter_Binding, allocator := context.allocator) -> string {
	b := strings.builder_make(0, 64, allocator)
	defer strings.builder_destroy(&b)
	for entry, idx in bindings {
		if idx > 0 {
			strings.write_string(&b, ", ")
		}
		strings.write_string(&b, entry.adapter)
	}
	return strings.clone(strings.to_string(b), allocator)
}

build_converter_entries :: proc(bindings: []Adapter_Binding, allocator := context.allocator) -> []model_fetch.Converter_Entry {
	count := 0
	for entry in bindings {
		if len(entry.adapter) > 0 && entry.convert != nil {
			count += 1
		}
	}
	out := make([]model_fetch.Converter_Entry, count, allocator)
	idx := 0
	for entry in bindings {
		if len(entry.adapter) > 0 && entry.convert != nil {
			out[idx] = model_fetch.Converter_Entry{
				adapter = entry.adapter,
				convert = entry.convert,
			}
			idx += 1
		}
	}
	return out
}

// open_checked_backend opens a measurement backend and rejects any silent fallback
// where the actual opened backend differs from the requested one (M1).
open_checked_backend :: proc(
	binding: ^Adapter_Binding,
	kind: Backend_Kind,
	model_dir: string,
	opts: Open_Backend_Options = {},
	allocator := context.allocator,
) -> (
	ad: model.Adapter,
	h: model.Handle,
	err_msg: string,
	ok: bool,
) {
	if binding == nil || binding.open_backend == nil {
		return {}, nil, strings.clone("adapter binding has no open_backend", allocator), false
	}
	opened_ad, opened_h, err := binding.open_backend(kind, model_dir, opts, allocator)
	if err != .None || opened_h == nil {
		return {}, nil, fmt.aprintf(
			"open %s backend %s failed: %v",
			binding.adapter, backend_kind_label(kind), err,
			allocator = allocator,
		), false
	}

	want := expected_backend_name(kind)
	actual := opened_ad.info(opened_h).backend
	if actual != want {
		opened_ad.close(opened_h)
		return {}, nil, fmt.aprintf(
			"backend mismatch for adapter %q (%s): requested %q, opened %q (fallback rejected in measurement mode)",
			binding.adapter, backend_kind_label(kind), want, actual,
			allocator = allocator,
		), false
	}
	return opened_ad, opened_h, "", true
}

// open_checked_parity opens a raw-token parity session and rejects any silent fallback
// where the actual opened backend differs from the requested one (M1).
open_checked_parity :: proc(
	binding: ^Adapter_Binding,
	kind: Backend_Kind,
	model_dir: string,
	opts: Open_Backend_Options = {},
	allocator := context.allocator,
) -> (
	sess: Parity_Session,
	err_msg: string,
	ok: bool,
) {
	if binding == nil || binding.open_parity == nil {
		return {}, strings.clone("adapter binding has no open_parity", allocator), false
	}
	s, open_err, open_ok := binding.open_parity(kind, model_dir, opts, allocator)
	if !open_ok {
		return {}, open_err, false
	}
	delete(open_err, allocator)

	want := expected_backend_name(kind)
	if s.backend != want {
		msg := fmt.aprintf(
			"backend mismatch for adapter %q parity (%s): requested %q, opened %q (fallback rejected in parity mode)",
			binding.adapter, backend_kind_label(kind), want, s.backend,
			allocator = allocator,
		)
		if s.close != nil {
			s.close(&s)
		}
		return {}, msg, false
	}
	return s, "", true
}

binding_zero_copy :: proc(binding: ^Adapter_Binding, h: model.Handle) -> bool {
	if binding != nil && binding.weights_zero_copy != nil {
		return binding.weights_zero_copy(h)
	}
	return false
}

binding_command_buffers :: proc(binding: ^Adapter_Binding, h: model.Handle) -> u64 {
	if binding != nil && binding.command_buffers_submitted != nil {
		return binding.command_buffers_submitted(h)
	}
	return 0
}

binding_last_command_buffers :: proc(binding: ^Adapter_Binding, h: model.Handle) -> u64 {
	if binding != nil && binding.last_request_command_buffers != nil {
		return binding.last_request_command_buffers(h)
	}
	return 0
}

binding_gpu_ns :: proc(binding: ^Adapter_Binding, h: model.Handle) -> u64 {
	if binding != nil && binding.total_gpu_ns != nil {
		return binding.total_gpu_ns(h)
	}
	return 0
}

// resolve_target_models expands "all" from `manifest_path` (`models/models.json`)
// or returns a single-element slice containing `target`.
resolve_target_models :: proc(
	target: string,
	manifest_path: string,
	allocator := context.allocator,
) -> (
	names: []string,
	ok: bool,
) {
	if target != "all" {
		out := make([]string, 1, allocator)
		out[0] = strings.clone(target, allocator)
		return out, true
	}
	entries, mok := model_fetch.load_all_models(manifest_path, allocator)
	if !mok || len(entries) == 0 {
		if mok {
			model_fetch.destroy_model_entries(entries, allocator)
		}
		return nil, false
	}
	defer model_fetch.destroy_model_entries(entries, allocator)

	out := make([]string, len(entries), allocator)
	for entry, idx in entries {
		out[idx] = strings.clone(entry.name, allocator)
	}
	return out, true
}

destroy_string_slice :: proc(items: []string, allocator := context.allocator) {
	for s in items {
		delete(s, allocator)
	}
	delete(items, allocator)
}

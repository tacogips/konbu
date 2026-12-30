#+build darwin
package zenz_metal

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:thread"
import "core:time"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

import "konbu:model"
import "konbu:model/zenz"

SHADER_SOURCE :: #load("shaders.metal", string)

// Selected by design 8.6 whole-request benchmark (design-docs/measurements.md):
// Metal wins; keep-awake does not meet the >= 20% p95 improvement rule so it is off.
SELECTED_DEFAULT_BACKEND :: "metal"
KEEP_AWAKE_SHIPPED :: false

Open_Options :: struct {
	simulate_missing_device: bool,
	simulate_pipeline_fail:  bool,
	enable_keep_awake:       bool,
}

@(private)
Logit_Summary :: struct {
	argmax_id: u32,
	lse:       f32,
}

@(private)
Gather_Query :: struct {
	row_b:    u32,
	token_id: u32,
	out_idx:  u32,
}

Metal_Engine :: struct {
	allocator:                 runtime.Allocator,
	using_fallback:            bool,
	fallback_cpu:              model.Handle,
	weights_zero_copy:         bool,
	weights_copy_bytes:        i64,

	w:                         zenz.Mapped_F16_Weights,
	device:                    ^MTL.Device,
	queue:                     ^MTL.CommandQueue,
	library:                   ^MTL.Library,

	// Prebuilt compute pipelines.
	pso_embed:                 ^MTL.ComputePipelineState,
	pso_router_read:           ^MTL.ComputePipelineState,
	pso_engram:                ^MTL.ComputePipelineState,
	pso_rms_norm:              ^MTL.ComputePipelineState,
	pso_linear_narrow:         ^MTL.ComputePipelineState,
	pso_linear_simd:           ^MTL.ComputePipelineState,
	pso_rope_store:            ^MTL.ComputePipelineState,
	pso_attn_gqa:              ^MTL.ComputePipelineState,
	pso_router_write:          ^MTL.ComputePipelineState,
	pso_swiglu:                ^MTL.ComputePipelineState,
	pso_moe_router:            ^MTL.ComputePipelineState,
	pso_moe_gate_up:           ^MTL.ComputePipelineState,
	pso_moe_down:              ^MTL.ComputePipelineState,
	pso_final_norm:            ^MTL.ComputePipelineState,
	pso_logits_summary:        ^MTL.ComputePipelineState,

	// Weight buffers (zero-copy wrapped from mmap when supported).
	engram_buf:                ^MTL.Buffer,
	matrices_buf:              ^MTL.Buffer,

	// Static tables and KV cache buffers.
	rope_cos_buf:              ^MTL.Buffer,
	rope_sin_buf:              ^MTL.Buffer,
	prompt_k_buf:              ^MTL.Buffer,
	prompt_v_buf:              ^MTL.Buffer,
	cached_prompt_tokens:      []u32,
	cached_prompt_len:         int,
	cached_last_logits_buf:    ^MTL.Buffer,

	// Trie KV scratch buffers.
	trie_cap:                  int,
	trie_k_buf:                ^MTL.Buffer,
	trie_v_buf:                ^MTL.Buffer,

	// Reusable activation scratch buffers (sized for batch_cap rows).
	batch_cap:                 int,
	residual_buf:              ^MTL.Buffer,
	hidden_buf:                ^MTL.Buffer,
	normed_buf:                ^MTL.Buffer,
	branch_buf:                ^MTL.Buffer,
	write_gates_buf:           ^MTL.Buffer,
	attn_q_buf:                ^MTL.Buffer,
	attn_k_buf:                ^MTL.Buffer,
	attn_v_buf:                ^MTL.Buffer,
	attn_out_buf:              ^MTL.Buffer,
	ffn_gate_buf:              ^MTL.Buffer,
	ffn_up_buf:                ^MTL.Buffer,
	moe_routes_buf:            ^MTL.Buffer,
	head_norm_buf:             ^MTL.Buffer,
	level_logits_buf:          ^MTL.Buffer,

	// Shared metadata buffers for 1-CB single-pass flat tree-attention execution.
	batch_tokens_buf:          ^MTL.Buffer,
	batch_engram_buf:          ^MTL.Buffer,
	trie_depths_buf:           ^MTL.Buffer,
	trie_anc_offs_buf:         ^MTL.Buffer,
	trie_anc_cap:              int,
	trie_ancestors_buf:        ^MTL.Buffer,
	trie_summaries_buf:        ^MTL.Buffer,
	gather_queries_cap:        int,
	gather_queries_buf:        ^MTL.Buffer,
	gather_out_buf:            ^MTL.Buffer,

	// Reusable CPU-side trie structures.
	trie_nodes:                [dynamic]zenz.Trie_Node,

	// Telemetry (atomic so keep-awake and main threads stay race-free).
	command_buffers_submitted: u64,
	last_request_cbs:          u64,
	total_gpu_ns:              u64,

	// Optional test hook invoked after GPU completion and cache bookkeeping, before status check.
	on_gpu_complete:           proc(userdata: rawptr),
	on_gpu_complete_data:      rawptr,

	// Optional keep-awake thread (empty CB every 20 ms until 300 ms after last key).
	ka_enabled:                bool,
	ka_mutex:                  sync.Mutex,
	ka_cond:                   sync.Cond,
	ka_stop:                   bool,
	ka_active_until_ns:        i64,
	ka_thread:                 ^thread.Thread,
}

adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name             = zenz.ADAPTER_NAME,
		rank_deadline_ms = zenz.RANK_DEADLINE_MS,
		open             = open_default,
		close            = close_handle,
		info             = info_handle,
		score            = score_handle,
		fits             = fits_handle,
	}
}

@(private = "file")
open_default :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	return open_with_options(dir, Open_Options{}, allocator)
}

@(private = "file")
release_buf :: proc(b: ^^MTL.Buffer) {
	if b^ != nil {
		b^->release()
		b^ = nil
	}
}

@(private = "file")
release_pso :: proc(p: ^^MTL.ComputePipelineState) {
	if p^ != nil {
		p^->release()
		p^ = nil
	}
}

@(private = "file")
make_pso :: proc(dev: ^MTL.Device, lib: ^MTL.Library, name: string) -> ^MTL.ComputePipelineState {
	ns_name := NS.String.alloc()->initWithOdinString(name)
	defer ns_name->release()
	fn := lib->newFunctionWithName(ns_name)
	if fn == nil {
		return nil
	}
	defer fn->release()
	err: ^NS.Error
	return dev->newComputePipelineStateWithFunction_error(fn, &err)
}

@(private = "file")
wrap_or_copy_region :: proc(
	dev: ^MTL.Device,
	reg: zenz.Mapped_Region,
) -> (buf: ^MTL.Buffer, zero_copy: bool, copy_bytes: i64) {
	if reg.ptr == nil || reg.len == 0 {
		return nil, true, 0
	}
	b := dev->newBufferWithBytesNoCopy_(reg.ptr, NS.UInteger(reg.len), {}, nil)
	if b != nil {
		return b, true, 0
	}
	// Fallback: allocate shared buffer and copy once.
	b = dev->newBufferWithLength(NS.UInteger(reg.len), {})
	if b == nil {
		return nil, false, 0
	}
	mem.copy(b->contents(), reg.ptr, int(reg.len))
	return b, false, i64(reg.len)
}

@(private = "file")
config_supported_on_metal :: proc(c: zenz.Model_Config) -> bool {
	if c.head_dim > 32 || c.num_experts > 8 || c.num_streams > 8 {
		return false
	}
	ew := c.engram_dims[0] + c.engram_dims[1] + c.engram_dims[2]
	if c.engram_layer >= 0 && (ew > 128 || c.engram_gate_width > 64) {
		return false
	}
	return true
}

@(private)
ensure_batch_buffers :: proc(eng: ^Metal_Engine, needed: int) -> bool {
	if needed <= eng.batch_cap {
		return true
	}
	B := max(needed, max(512, eng.batch_cap * 2))
	cfg := eng.w.config
	H := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	S := int(cfg.num_streams)
	kv_dim := int(cfg.num_kv_heads * cfg.head_dim)
	dev := eng.device

	b_res := dev->newBufferWithLength(NS.UInteger(B * S * H * size_of(f32)), {})
	b_hid := dev->newBufferWithLength(NS.UInteger(B * H * size_of(f32)), {})
	b_nrm := dev->newBufferWithLength(NS.UInteger(B * H * size_of(f32)), {})
	b_brn := dev->newBufferWithLength(NS.UInteger(B * H * size_of(f32)), {})
	b_wg := dev->newBufferWithLength(NS.UInteger(B * S * size_of(f32)), {})
	b_aq := dev->newBufferWithLength(NS.UInteger(B * H * size_of(f32)), {})
	b_ak := dev->newBufferWithLength(NS.UInteger(B * kv_dim * size_of(f32)), {})
	b_av := dev->newBufferWithLength(NS.UInteger(B * kv_dim * size_of(f32)), {})
	b_ao := dev->newBufferWithLength(NS.UInteger(B * H * size_of(f32)), {})
	b_fg := dev->newBufferWithLength(NS.UInteger(B * I * size_of(f32)), {})
	b_fu := dev->newBufferWithLength(NS.UInteger(B * I * size_of(f32)), {})
	b_mr := dev->newBufferWithLength(NS.UInteger(B * size_of(u32)), {})
	b_hn := dev->newBufferWithLength(NS.UInteger(B * H * size_of(f32)), {})
	b_tk := dev->newBufferWithLength(NS.UInteger(B * size_of(u32)), {})
	b_eg := dev->newBufferWithLength(NS.UInteger(B * 3 * size_of(u32)), {})

	if b_res == nil || b_hid == nil || b_nrm == nil || b_brn == nil || b_wg == nil ||
	   b_aq == nil || b_ak == nil || b_av == nil || b_ao == nil || b_fg == nil ||
	   b_fu == nil || b_mr == nil || b_hn == nil || b_tk == nil || b_eg == nil {
		if b_res != nil { b_res->release() }
		if b_hid != nil { b_hid->release() }
		if b_nrm != nil { b_nrm->release() }
		if b_brn != nil { b_brn->release() }
		if b_wg != nil { b_wg->release() }
		if b_aq != nil { b_aq->release() }
		if b_ak != nil { b_ak->release() }
		if b_av != nil { b_av->release() }
		if b_ao != nil { b_ao->release() }
		if b_fg != nil { b_fg->release() }
		if b_fu != nil { b_fu->release() }
		if b_mr != nil { b_mr->release() }
		if b_hn != nil { b_hn->release() }
		if b_tk != nil { b_tk->release() }
		if b_eg != nil { b_eg->release() }
		return false
	}

	release_buf(&eng.residual_buf)
	release_buf(&eng.hidden_buf)
	release_buf(&eng.normed_buf)
	release_buf(&eng.branch_buf)
	release_buf(&eng.write_gates_buf)
	release_buf(&eng.attn_q_buf)
	release_buf(&eng.attn_k_buf)
	release_buf(&eng.attn_v_buf)
	release_buf(&eng.attn_out_buf)
	release_buf(&eng.ffn_gate_buf)
	release_buf(&eng.ffn_up_buf)
	release_buf(&eng.moe_routes_buf)
	release_buf(&eng.head_norm_buf)
	release_buf(&eng.batch_tokens_buf)
	release_buf(&eng.batch_engram_buf)

	eng.residual_buf = b_res
	eng.hidden_buf = b_hid
	eng.normed_buf = b_nrm
	eng.branch_buf = b_brn
	eng.write_gates_buf = b_wg
	eng.attn_q_buf = b_aq
	eng.attn_k_buf = b_ak
	eng.attn_v_buf = b_av
	eng.attn_out_buf = b_ao
	eng.ffn_gate_buf = b_fg
	eng.ffn_up_buf = b_fu
	eng.moe_routes_buf = b_mr
	eng.head_norm_buf = b_hn
	eng.batch_tokens_buf = b_tk
	eng.batch_engram_buf = b_eg
	eng.batch_cap = B
	return true
}

@(private)
ensure_trie_buffers :: proc(eng: ^Metal_Engine, needed: int) -> bool {
	if needed <= eng.trie_cap {
		return true
	}
	new_cap := max(needed, max(256, eng.trie_cap * 2))
	cfg := eng.w.config
	kv_dim := int(cfg.num_kv_heads * cfg.head_dim)
	V := int(cfg.vocab_size)
	kv_bytes := NS.UInteger(int(cfg.num_layers) * new_cap * kv_dim * size_of(f32))

	nk := eng.device->newBufferWithLength(kv_bytes, {})
	if nk == nil { return false }
	nv := eng.device->newBufferWithLength(kv_bytes, {})
	if nv == nil { nk->release(); return false }
	ndep := eng.device->newBufferWithLength(NS.UInteger(new_cap * size_of(u32)), {})
	if ndep == nil { nk->release(); nv->release(); return false }
	naoff := eng.device->newBufferWithLength(NS.UInteger(new_cap * size_of(u32)), {})
	if naoff == nil { nk->release(); nv->release(); ndep->release(); return false }
	nsum := eng.device->newBufferWithLength(NS.UInteger(new_cap * size_of(Logit_Summary)), {})
	if nsum == nil { nk->release(); nv->release(); ndep->release(); naoff->release(); return false }
	nlog := eng.device->newBufferWithLength(NS.UInteger((new_cap + 1) * V * size_of(f32)), {})
	if nlog == nil { nk->release(); nv->release(); ndep->release(); naoff->release(); nsum->release(); return false }

	release_buf(&eng.trie_k_buf)
	release_buf(&eng.trie_v_buf)
	release_buf(&eng.trie_depths_buf)
	release_buf(&eng.trie_anc_offs_buf)
	release_buf(&eng.trie_summaries_buf)
	release_buf(&eng.level_logits_buf)

	eng.trie_k_buf = nk
	eng.trie_v_buf = nv
	eng.trie_depths_buf = ndep
	eng.trie_anc_offs_buf = naoff
	eng.trie_summaries_buf = nsum
	eng.level_logits_buf = nlog
	eng.trie_cap = new_cap
	return true
}

@(private)
ensure_ancestors_buffer :: proc(eng: ^Metal_Engine, needed: int) -> bool {
	if needed <= eng.trie_anc_cap {
		return true
	}
	new_cap := max(needed, max(4096, eng.trie_anc_cap * 2))
	nb := eng.device->newBufferWithLength(NS.UInteger(new_cap * size_of(u32)), {})
	if nb == nil {
		return false
	}
	release_buf(&eng.trie_ancestors_buf)
	eng.trie_ancestors_buf = nb
	eng.trie_anc_cap = new_cap
	return true
}

@(private)
ensure_gather_buffers :: proc(eng: ^Metal_Engine, needed: int) -> bool {
	if needed <= eng.gather_queries_cap {
		return true
	}
	new_cap := max(needed, max(1024, eng.gather_queries_cap * 2))
	nq := eng.device->newBufferWithLength(NS.UInteger(new_cap * size_of(Gather_Query)), {})
	if nq == nil { return false }
	no := eng.device->newBufferWithLength(NS.UInteger(new_cap * size_of(f32)), {})
	if no == nil { nq->release(); return false }
	release_buf(&eng.gather_queries_buf)
	release_buf(&eng.gather_out_buf)
	eng.gather_queries_buf = nq
	eng.gather_out_buf = no
	eng.gather_queries_cap = new_cap
	return true
}

@(private = "file")
keep_awake_worker :: proc(eng: ^Metal_Engine) {
	for {
		sync.mutex_lock(&eng.ka_mutex)
		if eng.ka_stop {
			sync.mutex_unlock(&eng.ka_mutex)
			return
		}
		now := time.tick_now()._nsec
		if eng.ka_active_until_ns <= now {
			sync.cond_wait(&eng.ka_cond, &eng.ka_mutex)
			sync.mutex_unlock(&eng.ka_mutex)
			continue
		}
		sync.mutex_unlock(&eng.ka_mutex)

		// Submit one empty command buffer while user is inside a typing burst.
		{
			NS.scoped_autoreleasepool()
			cb := eng.queue->commandBufferWithUnretainedReferences()
			if cb != nil {
				sync.atomic_add_explicit(&eng.command_buffers_submitted, 1, .Acq_Rel)
				cb->commit()
			}
		}

		sync.mutex_lock(&eng.ka_mutex)
		if !eng.ka_stop {
			_ = sync.cond_wait_with_timeout(&eng.ka_cond, &eng.ka_mutex, 20 * time.Millisecond)
		}
		sync.mutex_unlock(&eng.ka_mutex)
	}
}

@(private)
poke_keep_awake :: proc(eng: ^Metal_Engine) {
	if !eng.ka_enabled {
		return
	}
	until := time.tick_now()._nsec + i64(300 * time.Millisecond)
	sync.mutex_lock(&eng.ka_mutex)
	eng.ka_active_until_ns = until
	sync.cond_signal(&eng.ka_cond)
	sync.mutex_unlock(&eng.ka_mutex)
}

@(private = "file")
open_cpu_fallback :: proc(dir: string, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	cpu_h, cpu_err := zenz.open_with_backend(dir, .Accelerate, allocator)
	if cpu_err != .None {
		return nil, cpu_err
	}
	eng, aerr := new(Metal_Engine, allocator)
	if aerr != nil {
		zenz.accelerate_adapter().close(cpu_h)
		return nil, .Memory
	}
	eng.allocator = allocator
	eng.using_fallback = true
	eng.fallback_cpu = cpu_h
	return model.Handle(eng), .None
}

// open_with_options opens the Metal zenz engine with prebuilt pipelines, pre-allocated
// buffers, and zero-copy mapped f16 weights. Submits NO GPU work.
// Falls back to the CPU Accelerate path if Metal device or pipeline creation fails.
open_with_options :: proc(dir: string, opts: Open_Options, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	NS.scoped_autoreleasepool()

	// Validate and map weights first so missing/truncated/wrong-model files return errors
	// instead of silently falling back or masking file errors.
	w, werr := zenz.open_f16_weights(dir, allocator)
	if werr != .None {
		return nil, werr
	}

	if opts.simulate_missing_device || !config_supported_on_metal(w.config) {
		zenz.close_f16_weights(&w)
		return open_cpu_fallback(dir, allocator)
	}

	dev := MTL.CreateSystemDefaultDevice()
	if dev == nil {
		zenz.close_f16_weights(&w)
		return open_cpu_fallback(dir, allocator)
	}

	eng, aerr := new(Metal_Engine, allocator)
	if aerr != nil {
		dev->release()
		zenz.close_f16_weights(&w)
		return nil, .Memory
	}
	eng.allocator = allocator
	eng.w = w
	eng.device = dev

	published := false
	defer if !published {
		destroy_engine(eng)
	}

	if opts.simulate_pipeline_fail {
		published = true
		destroy_engine(eng)
		return open_cpu_fallback(dir, allocator)
	}

	eng.queue = dev->newCommandQueue()
	if eng.queue == nil {
		published = true
		destroy_engine(eng)
		return open_cpu_fallback(dir, allocator)
	}

	// Compile MSL shader library and all compute pipelines once at open time.
	src_ns := NS.String.alloc()->initWithOdinString(SHADER_SOURCE)
	defer src_ns->release()
	lib_err: ^NS.Error
	eng.library = dev->newLibraryWithSource_options_error(src_ns, nil, &lib_err)
	if eng.library == nil {
		published = true
		destroy_engine(eng)
		return open_cpu_fallback(dir, allocator)
	}

	eng.pso_embed = make_pso(dev, eng.library, "embed_to_streams")
	eng.pso_router_read = make_pso(dev, eng.library, "stream_router_read")
	eng.pso_engram = make_pso(dev, eng.library, "apply_engram")
	eng.pso_rms_norm = make_pso(dev, eng.library, "rms_norm_weighted")
	eng.pso_linear_narrow = make_pso(dev, eng.library, "linear_simdgroup_m8_f16")
	eng.pso_linear_simd = make_pso(dev, eng.library, "linear_simdgroup_f16")
	eng.pso_rope_store = make_pso(dev, eng.library, "rope_and_store_kv")
	eng.pso_attn_gqa = make_pso(dev, eng.library, "attention_gqa")
	eng.pso_router_write = make_pso(dev, eng.library, "stream_router_write")
	eng.pso_swiglu = make_pso(dev, eng.library, "swiglu_in_place")
	eng.pso_moe_router = make_pso(dev, eng.library, "moe_router_argmax")
	eng.pso_moe_gate_up = make_pso(dev, eng.library, "moe_gate_up_swiglu")
	eng.pso_moe_down = make_pso(dev, eng.library, "moe_down")
	eng.pso_final_norm = make_pso(dev, eng.library, "final_mean_and_norm")
	eng.pso_logits_summary = make_pso(dev, eng.library, "logits_summary_and_gather")

	if eng.pso_embed == nil || eng.pso_router_read == nil || eng.pso_engram == nil ||
	   eng.pso_rms_norm == nil || eng.pso_linear_narrow == nil || eng.pso_linear_simd == nil ||
	   eng.pso_rope_store == nil || eng.pso_attn_gqa == nil || eng.pso_router_write == nil ||
	   eng.pso_swiglu == nil || eng.pso_moe_router == nil ||
	   eng.pso_moe_gate_up == nil || eng.pso_moe_down == nil || eng.pso_final_norm == nil ||
	   eng.pso_logits_summary == nil {
		published = true
		destroy_engine(eng)
		return open_cpu_fallback(dir, allocator)
	}

	// Wrap mapped f16 weight sections without copying (falling back to single copy if needed).
	zc_eng, zc_mat: bool
	cp_eng, cp_mat: i64
	eng.engram_buf, zc_eng, cp_eng = wrap_or_copy_region(dev, eng.w.engram_map)
	eng.matrices_buf, zc_mat, cp_mat = wrap_or_copy_region(dev, eng.w.matrices_f16_map)
	if (eng.w.engram_map.len > 0 && eng.engram_buf == nil) || eng.matrices_buf == nil {
		return nil, .Memory
	}
	eng.weights_zero_copy = zc_eng && zc_mat
	eng.weights_copy_bytes = cp_eng + cp_mat

	// Pre-allocate all static, KV cache, activation, and metadata buffers.
	cfg := eng.w.config
	max_seq := int(cfg.max_seq)
	V := int(cfg.vocab_size)
	nl := int(cfg.num_layers)
	kv_dim := int(cfg.num_kv_heads * cfg.head_dim)
	half_hd := int(cfg.head_dim) / 2

	eng.rope_cos_buf = dev->newBufferWithLength(NS.UInteger(max_seq * half_hd * size_of(f32)), {})
	eng.rope_sin_buf = dev->newBufferWithLength(NS.UInteger(max_seq * half_hd * size_of(f32)), {})
	if eng.rope_cos_buf == nil || eng.rope_sin_buf == nil {
		return nil, .Memory
	}
	cos_slice := mem.slice_ptr((^f32)(eng.rope_cos_buf->contents()), max_seq * half_hd)
	sin_slice := mem.slice_ptr((^f32)(eng.rope_sin_buf->contents()), max_seq * half_hd)
	zenz.build_rope_tables(cos_slice, sin_slice, max_seq, int(cfg.head_dim), cfg.rope_base)

	eng.prompt_k_buf = dev->newBufferWithLength(NS.UInteger(nl * max_seq * kv_dim * size_of(f32)), {})
	eng.prompt_v_buf = dev->newBufferWithLength(NS.UInteger(nl * max_seq * kv_dim * size_of(f32)), {})
	eng.cached_last_logits_buf = dev->newBufferWithLength(NS.UInteger(V * size_of(f32)), {})
	if eng.prompt_k_buf == nil || eng.prompt_v_buf == nil || eng.cached_last_logits_buf == nil {
		return nil, .Memory
	}

	if !ensure_batch_buffers(eng, max_seq + 256) || !ensure_trie_buffers(eng, 256) ||
	   !ensure_ancestors_buffer(eng, 4096) || !ensure_gather_buffers(eng, 1024) {
		return nil, .Memory
	}

	cp_err: runtime.Allocator_Error
	eng.cached_prompt_tokens, cp_err = make([]u32, max_seq, allocator)
	if cp_err != nil {
		return nil, .Memory
	}
	eng.trie_nodes = make([dynamic]zenz.Trie_Node, 0, 256, allocator)

	if opts.enable_keep_awake {
		eng.ka_enabled = true
		th := thread.create_and_start_with_poly_data(eng, keep_awake_worker)
		if th == nil {
			eng.ka_enabled = false
			return nil, .Memory
		}
		eng.ka_thread = th
	}

	published = true
	return model.Handle(eng), .None
}

destroy_engine :: proc(eng: ^Metal_Engine) {
	if eng == nil {
		return
	}
	a := eng.allocator
	if eng.using_fallback {
		if eng.fallback_cpu != nil {
			zenz.accelerate_adapter().close(eng.fallback_cpu)
			eng.fallback_cpu = nil
		}
		free(eng, a)
		return
	}

	// Shut down keep-awake thread before releasing Metal objects.
	if eng.ka_thread != nil {
		sync.mutex_lock(&eng.ka_mutex)
		eng.ka_stop = true
		sync.cond_signal(&eng.ka_cond)
		sync.mutex_unlock(&eng.ka_mutex)
		thread.destroy(eng.ka_thread)
		eng.ka_thread = nil
	}

	NS.scoped_autoreleasepool()

	release_buf(&eng.gather_out_buf)
	release_buf(&eng.gather_queries_buf)
	release_buf(&eng.trie_summaries_buf)
	release_buf(&eng.trie_ancestors_buf)
	release_buf(&eng.trie_anc_offs_buf)
	release_buf(&eng.trie_depths_buf)
	release_buf(&eng.trie_v_buf)
	release_buf(&eng.trie_k_buf)
	release_buf(&eng.batch_engram_buf)
	release_buf(&eng.batch_tokens_buf)
	release_buf(&eng.level_logits_buf)
	release_buf(&eng.head_norm_buf)
	release_buf(&eng.moe_routes_buf)
	release_buf(&eng.ffn_up_buf)
	release_buf(&eng.ffn_gate_buf)
	release_buf(&eng.attn_out_buf)
	release_buf(&eng.attn_v_buf)
	release_buf(&eng.attn_k_buf)
	release_buf(&eng.attn_q_buf)
	release_buf(&eng.write_gates_buf)
	release_buf(&eng.branch_buf)
	release_buf(&eng.normed_buf)
	release_buf(&eng.hidden_buf)
	release_buf(&eng.residual_buf)
	release_buf(&eng.cached_last_logits_buf)
	release_buf(&eng.prompt_v_buf)
	release_buf(&eng.prompt_k_buf)
	release_buf(&eng.rope_sin_buf)
	release_buf(&eng.rope_cos_buf)
	release_buf(&eng.matrices_buf)
	release_buf(&eng.engram_buf)

	release_pso(&eng.pso_logits_summary)
	release_pso(&eng.pso_final_norm)
	release_pso(&eng.pso_moe_down)
	release_pso(&eng.pso_moe_gate_up)
	release_pso(&eng.pso_moe_router)
	release_pso(&eng.pso_swiglu)
	release_pso(&eng.pso_router_write)
	release_pso(&eng.pso_attn_gqa)
	release_pso(&eng.pso_rope_store)
	release_pso(&eng.pso_linear_simd)
	release_pso(&eng.pso_linear_narrow)
	release_pso(&eng.pso_rms_norm)
	release_pso(&eng.pso_engram)
	release_pso(&eng.pso_router_read)
	release_pso(&eng.pso_embed)

	if eng.library != nil { eng.library->release(); eng.library = nil }
	if eng.queue != nil { eng.queue->release(); eng.queue = nil }
	if eng.device != nil { eng.device->release(); eng.device = nil }

	if eng.cached_prompt_tokens != nil { delete(eng.cached_prompt_tokens, a) }
	delete(eng.trie_nodes)
	zenz.close_f16_weights(&eng.w)
	free(eng, a)
}

@(private = "file")
close_handle :: proc(h: model.Handle) {
	destroy_engine((^Metal_Engine)(h))
}

@(private = "file")
info_handle :: proc(h: model.Handle) -> model.Info {
	if h == nil {
		return model.Info{}
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return zenz.accelerate_adapter().info(eng.fallback_cpu)
	}
	return model.Info{
		name             = string(eng.w.model_name_buf[:eng.w.model_name_len]),
		max_tokens       = int(eng.w.config.max_seq),
		weights_bytes    = eng.w.mapped_bytes,
		backend          = "metal",
		rank_deadline_ms = zenz.RANK_DEADLINE_MS,
	}
}

command_buffers_submitted :: proc(h: model.Handle) -> u64 {
	if h == nil { return 0 }
	eng := (^Metal_Engine)(h)
	return sync.atomic_load_explicit(&eng.command_buffers_submitted, .Acquire)
}

last_request_command_buffers :: proc(h: model.Handle) -> u64 {
	if h == nil { return 0 }
	eng := (^Metal_Engine)(h)
	return eng.last_request_cbs
}

total_gpu_ns :: proc(h: model.Handle) -> u64 {
	if h == nil { return 0 }
	eng := (^Metal_Engine)(h)
	return sync.atomic_load_explicit(&eng.total_gpu_ns, .Acquire)
}

weights_are_zero_copy :: proc(h: model.Handle) -> bool {
	if h == nil { return false }
	eng := (^Metal_Engine)(h)
	return !eng.using_fallback && eng.weights_zero_copy
}

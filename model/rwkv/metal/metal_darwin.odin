#+build darwin
package rwkv_metal

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:thread"
import "core:time"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

import "konbu:model"
import "konbu:model/bpe"
import "konbu:model/rwkv"

SHADER_SOURCE :: #load("shaders.metal", string)

// Updated after running design 8.6 benchmark on nagamochi-v1-stage2.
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

@(private)
Trie_Step_Meta :: struct {
	node_row:    u32,
	parent_slot: u32,
	dst_slot:    u32,
}

@(private)
Metal_Snapshot :: struct {
	valid:     bool,
	token_len: int,
	tokens:    []u32,
	wkv_buf:   ^MTL.Buffer, // [num_layers * H * N * N] f32
	att_buf:   ^MTL.Buffer, // [num_layers * C] f32
	ffn_buf:   ^MTL.Buffer, // [num_layers * C] f32
}

Metal_Engine :: struct {
	allocator:                 runtime.Allocator,
	using_fallback:            bool,
	fallback_cpu:              model.Handle,
	weights_zero_copy:         bool,
	weights_copy_bytes:        i64,

	w:                         rwkv.Mapped_Weights,
	device:                    ^MTL.Device,
	queue:                     ^MTL.CommandQueue,
	library:                   ^MTL.Library,

	// Prebuilt compute pipelines.
	pso_embed:                 ^MTL.ComputePipelineState,
	pso_layer_norm:            ^MTL.ComputePipelineState,
	pso_shift_att:             ^MTL.ComputePipelineState,
	pso_shift_ffn:             ^MTL.ComputePipelineState,
	pso_save_shifts:           ^MTL.ComputePipelineState,
	pso_linear_narrow:         ^MTL.ComputePipelineState,
	pso_linear_simd:           ^MTL.ComputePipelineState,
	pso_elem_act:              ^MTL.ComputePipelineState,
	pso_v_first:               ^MTL.ComputePipelineState,
	pso_kk_scale:              ^MTL.ComputePipelineState,
	pso_wkv_prompt:            ^MTL.ComputePipelineState,
	pso_wkv_trie:              ^MTL.ComputePipelineState,
	pso_gn_bonus_gate:         ^MTL.ComputePipelineState,
	pso_add_inplace:           ^MTL.ComputePipelineState,
	pso_logits_summary:        ^MTL.ComputePipelineState,

	// Zero-copy mapped f16 weights buffer.
	matrices_buf:              ^MTL.Buffer,

	// 2.43 MB state snapshots (pre-reading, pre-output, end-of-prompt).
	snaps:                     [rwkv.NUM_SNAPSHOTS]Metal_Snapshot,
	cached_last_logits_buf:    ^MTL.Buffer,

	// Per-layer ping-pong trie WKV buffers (2 * MAX_CANDIDATES * H * N * N f32).
	trie_wkv_a_buf:            ^MTL.Buffer,
	trie_wkv_b_buf:            ^MTL.Buffer,

	// Reusable per-batch activation buffers (sized for batch_cap rows).
	batch_cap:                 int,
	hidden_buf:                ^MTL.Buffer,
	normed_buf:                ^MTL.Buffer,
	xr_buf, xw_buf, xk_buf:    ^MTL.Buffer,
	xv_buf, xa_buf, xg_buf:    ^MTL.Buffer,
	r_buf, k_buf, v_buf:       ^MTL.Buffer,
	v_first_buf:               ^MTL.Buffer,
	w_log_buf, a_buf:          ^MTL.Buffer,
	g_buf, v_gate_buf:         ^MTL.Buffer,
	kk_buf, y_buf:             ^MTL.Buffer,
	branch_buf:                ^MTL.Buffer,
	lora_tmp_buf:              ^MTL.Buffer,
	ffn_inner_buf:             ^MTL.Buffer,
	head_norm_buf:             ^MTL.Buffer,
	batch_tokens_buf:          ^MTL.Buffer,
	parent_row_buf:            ^MTL.Buffer,

	// Trie metadata and head logit buffers.
	trie_cap:                  int,
	trie_meta_buf:             ^MTL.Buffer,
	trie_summaries_buf:        ^MTL.Buffer,
	level_logits_buf:          ^MTL.Buffer,
	gather_queries_cap:        int,
	gather_queries_buf:        ^MTL.Buffer,
	gather_out_buf:            ^MTL.Buffer,

	// Reusable CPU-side trie structures.
	trie_nodes:                [dynamic]rwkv.Trie_Node,
	level_starts:              [257]int,
	tag_output_toks:           [8]u32,
	tag_output_len:            int,

	// Telemetry (atomic so keep-awake and main threads stay race-free).
	command_buffers_submitted: u64,
	last_request_cbs:          u64,
	total_gpu_ns:              u64,

	// Optional test hook invoked after GPU completion and snapshot bookkeeping, before status check.
	on_gpu_complete:           proc(userdata: rawptr),
	on_gpu_complete_data:      rawptr,

	// Optional keep-awake thread (benchmark only unless design 8.6 ships it).
	ka_enabled:                bool,
	ka_mutex:                  sync.Mutex,
	ka_cond:                   sync.Cond,
	ka_stop:                   bool,
	ka_active_until_ns:        i64,
	ka_thread:                 ^thread.Thread,
}

adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name             = rwkv.ADAPTER_NAME,
		rank_deadline_ms = rwkv.RANK_DEADLINE_MS,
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
	reg: rwkv.Mapped_Region,
) -> (buf: ^MTL.Buffer, zero_copy: bool, copy_bytes: i64) {
	if reg.ptr == nil || reg.len == 0 {
		return nil, true, 0
	}
	b := dev->newBufferWithBytesNoCopy_(reg.ptr, NS.UInteger(reg.len), {}, nil)
	if b != nil {
		return b, true, 0
	}
	b = dev->newBufferWithLength(NS.UInteger(reg.len), {})
	if b == nil {
		return nil, false, 0
	}
	mem.copy(b->contents(), reg.ptr, int(reg.len))
	return b, false, i64(reg.len)
}

@(private = "file")
config_supported_on_metal :: proc(c: rwkv.Model_Config) -> bool {
	return c.head_dim <= 64
}

@(private)
ensure_batch_buffers :: proc(eng: ^Metal_Engine, needed: int) -> bool {
	if needed <= eng.batch_cap {
		return true
	}
	B := max(needed, max(256, eng.batch_cap * 2))
	cfg := eng.w.config
	C := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	max_lora := int(max(cfg.decay_lora, max(cfg.a_lora, max(cfg.v_lora, cfg.g_lora))))
	dev := eng.device

	b_hid := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_nrm := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_xr := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_xw := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_xk := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_xv := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_xa := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_xg := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_r := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_k := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_v := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_vf := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_wl := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_a := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_g := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_vg := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_kk := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_y := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_br := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_lt := dev->newBufferWithLength(NS.UInteger(B * max_lora * size_of(f32)), {})
	b_fi := dev->newBufferWithLength(NS.UInteger(B * I * size_of(f32)), {})
	b_hn := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_tk := dev->newBufferWithLength(NS.UInteger(B * size_of(u32)), {})
	b_pr := dev->newBufferWithLength(NS.UInteger(B * size_of(i32)), {})

	if b_hid == nil || b_nrm == nil || b_xr == nil || b_xw == nil || b_xk == nil ||
	   b_xv == nil || b_xa == nil || b_xg == nil || b_r == nil || b_k == nil ||
	   b_v == nil || b_vf == nil || b_wl == nil || b_a == nil || b_g == nil ||
	   b_vg == nil || b_kk == nil || b_y == nil || b_br == nil || b_lt == nil ||
	   b_fi == nil || b_hn == nil || b_tk == nil || b_pr == nil {
		if b_hid != nil { b_hid->release() }
		if b_nrm != nil { b_nrm->release() }
		if b_xr != nil { b_xr->release() }
		if b_xw != nil { b_xw->release() }
		if b_xk != nil { b_xk->release() }
		if b_xv != nil { b_xv->release() }
		if b_xa != nil { b_xa->release() }
		if b_xg != nil { b_xg->release() }
		if b_r != nil { b_r->release() }
		if b_k != nil { b_k->release() }
		if b_v != nil { b_v->release() }
		if b_vf != nil { b_vf->release() }
		if b_wl != nil { b_wl->release() }
		if b_a != nil { b_a->release() }
		if b_g != nil { b_g->release() }
		if b_vg != nil { b_vg->release() }
		if b_kk != nil { b_kk->release() }
		if b_y != nil { b_y->release() }
		if b_br != nil { b_br->release() }
		if b_lt != nil { b_lt->release() }
		if b_fi != nil { b_fi->release() }
		if b_hn != nil { b_hn->release() }
		if b_tk != nil { b_tk->release() }
		if b_pr != nil { b_pr->release() }
		return false
	}

	release_buf(&eng.hidden_buf)
	release_buf(&eng.normed_buf)
	release_buf(&eng.xr_buf)
	release_buf(&eng.xw_buf)
	release_buf(&eng.xk_buf)
	release_buf(&eng.xv_buf)
	release_buf(&eng.xa_buf)
	release_buf(&eng.xg_buf)
	release_buf(&eng.r_buf)
	release_buf(&eng.k_buf)
	release_buf(&eng.v_buf)
	release_buf(&eng.v_first_buf)
	release_buf(&eng.w_log_buf)
	release_buf(&eng.a_buf)
	release_buf(&eng.g_buf)
	release_buf(&eng.v_gate_buf)
	release_buf(&eng.kk_buf)
	release_buf(&eng.y_buf)
	release_buf(&eng.branch_buf)
	release_buf(&eng.lora_tmp_buf)
	release_buf(&eng.ffn_inner_buf)
	release_buf(&eng.head_norm_buf)
	release_buf(&eng.batch_tokens_buf)
	release_buf(&eng.parent_row_buf)

	eng.hidden_buf = b_hid
	eng.normed_buf = b_nrm
	eng.xr_buf = b_xr
	eng.xw_buf = b_xw
	eng.xk_buf = b_xk
	eng.xv_buf = b_xv
	eng.xa_buf = b_xa
	eng.xg_buf = b_xg
	eng.r_buf = b_r
	eng.k_buf = b_k
	eng.v_buf = b_v
	eng.v_first_buf = b_vf
	eng.w_log_buf = b_wl
	eng.a_buf = b_a
	eng.g_buf = b_g
	eng.v_gate_buf = b_vg
	eng.kk_buf = b_kk
	eng.y_buf = b_y
	eng.branch_buf = b_br
	eng.lora_tmp_buf = b_lt
	eng.ffn_inner_buf = b_fi
	eng.head_norm_buf = b_hn
	eng.batch_tokens_buf = b_tk
	eng.parent_row_buf = b_pr
	eng.batch_cap = B
	return true
}

@(private)
ensure_trie_buffers :: proc(eng: ^Metal_Engine, needed: int) -> bool {
	if needed <= eng.trie_cap {
		return true
	}
	new_cap := max(needed, max(256, eng.trie_cap * 2))
	V := int(eng.w.config.vocab_size)
	dev := eng.device

	nm := dev->newBufferWithLength(NS.UInteger(new_cap * size_of(Trie_Step_Meta)), {})
	if nm == nil { return false }
	ns := dev->newBufferWithLength(NS.UInteger(new_cap * size_of(Logit_Summary)), {})
	if ns == nil { nm->release(); return false }
	nl := dev->newBufferWithLength(NS.UInteger((new_cap + 1) * V * size_of(f32)), {})
	if nl == nil { nm->release(); ns->release(); return false }

	release_buf(&eng.trie_meta_buf)
	release_buf(&eng.trie_summaries_buf)
	release_buf(&eng.level_logits_buf)
	eng.trie_meta_buf = nm
	eng.trie_summaries_buf = ns
	eng.level_logits_buf = nl
	eng.trie_cap = new_cap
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
	cpu_h, cpu_err := rwkv.open_with_backend(dir, .Accelerate, allocator)
	if cpu_err != .None {
		return nil, cpu_err
	}
	eng, aerr := new(Metal_Engine, allocator)
	if aerr != nil {
		rwkv.accelerate_adapter().close(cpu_h)
		return nil, .Memory
	}
	eng.allocator = allocator
	eng.using_fallback = true
	eng.fallback_cpu = cpu_h
	return model.Handle(eng), .None
}

// open_with_options opens the Metal RWKV-7 engine with prebuilt pipelines, pre-allocated
// buffers, and zero-copy mapped f16 weights. Submits NO GPU work on open.
// Falls back to the CPU Accelerate path if Metal device or pipeline creation fails.
open_with_options :: proc(dir: string, opts: Open_Options, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	NS.scoped_autoreleasepool()

	w, werr := rwkv.open_weights(dir, allocator)
	if werr != .None {
		return nil, werr
	}

	if opts.simulate_missing_device || !config_supported_on_metal(w.config) {
		rwkv.close_weights(&w)
		return open_cpu_fallback(dir, allocator)
	}

	dev := MTL.CreateSystemDefaultDevice()
	if dev == nil {
		rwkv.close_weights(&w)
		return open_cpu_fallback(dir, allocator)
	}

	eng, aerr := new(Metal_Engine, allocator)
	if aerr != nil {
		dev->release()
		rwkv.close_weights(&w)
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

	src_ns := NS.String.alloc()->initWithOdinString(SHADER_SOURCE)
	defer src_ns->release()
	lib_err: ^NS.Error
	eng.library = dev->newLibraryWithSource_options_error(src_ns, nil, &lib_err)
	if eng.library == nil {
		published = true
		destroy_engine(eng)
		return open_cpu_fallback(dir, allocator)
	}

	eng.pso_embed = make_pso(dev, eng.library, "embed_tokens")
	eng.pso_layer_norm = make_pso(dev, eng.library, "layer_norm_f16")
	eng.pso_shift_att = make_pso(dev, eng.library, "token_shift_att")
	eng.pso_shift_ffn = make_pso(dev, eng.library, "token_shift_ffn")
	eng.pso_save_shifts = make_pso(dev, eng.library, "save_shifts")
	eng.pso_linear_narrow = make_pso(dev, eng.library, "linear_simdgroup_m8_f16")
	eng.pso_linear_simd = make_pso(dev, eng.library, "linear_simdgroup_f16")
	eng.pso_elem_act = make_pso(dev, eng.library, "elem_act_f16bias")
	eng.pso_v_first = make_pso(dev, eng.library, "apply_v_first")
	eng.pso_kk_scale = make_pso(dev, eng.library, "prepare_kk_and_scale_k")
	eng.pso_wkv_prompt = make_pso(dev, eng.library, "wkv_prompt_chain")
	eng.pso_wkv_trie = make_pso(dev, eng.library, "wkv_trie_level")
	eng.pso_gn_bonus_gate = make_pso(dev, eng.library, "group_norm_bonus_gate")
	eng.pso_add_inplace = make_pso(dev, eng.library, "add_inplace")
	eng.pso_logits_summary = make_pso(dev, eng.library, "logits_summary_and_gather")

	if eng.pso_embed == nil || eng.pso_layer_norm == nil || eng.pso_shift_att == nil ||
	   eng.pso_shift_ffn == nil || eng.pso_save_shifts == nil || eng.pso_linear_narrow == nil ||
	   eng.pso_linear_simd == nil || eng.pso_elem_act == nil || eng.pso_v_first == nil ||
	   eng.pso_kk_scale == nil || eng.pso_wkv_prompt == nil || eng.pso_wkv_trie == nil ||
	   eng.pso_gn_bonus_gate == nil || eng.pso_add_inplace == nil || eng.pso_logits_summary == nil {
		published = true
		destroy_engine(eng)
		return open_cpu_fallback(dir, allocator)
	}

	eng.matrices_buf, eng.weights_zero_copy, eng.weights_copy_bytes = wrap_or_copy_region(dev, eng.w.matrices_f16_map)
	if eng.matrices_buf == nil {
		return nil, .Memory
	}

	cfg := eng.w.config
	max_seq := int(cfg.max_seq)
	V := int(cfg.vocab_size)
	nl := int(cfg.num_layers)
	C := int(cfg.hidden_size)
	wkv_layer := int(cfg.num_heads * cfg.head_dim * cfg.head_dim)

	for i in 0 ..< rwkv.NUM_SNAPSHOTS {
		toks, terr := make([]u32, max_seq, allocator)
		if terr != nil { return nil, .Memory }
		eng.snaps[i].tokens = toks
		eng.snaps[i].wkv_buf = dev->newBufferWithLength(NS.UInteger(nl * wkv_layer * size_of(f32)), {})
		eng.snaps[i].att_buf = dev->newBufferWithLength(NS.UInteger(nl * C * size_of(f32)), {})
		eng.snaps[i].ffn_buf = dev->newBufferWithLength(NS.UInteger(nl * C * size_of(f32)), {})
		if eng.snaps[i].wkv_buf == nil || eng.snaps[i].att_buf == nil || eng.snaps[i].ffn_buf == nil {
			return nil, .Memory
		}
	}

	eng.cached_last_logits_buf = dev->newBufferWithLength(NS.UInteger(V * size_of(f32)), {})
	eng.trie_wkv_a_buf = dev->newBufferWithLength(NS.UInteger(model.MAX_CANDIDATES * wkv_layer * size_of(f32)), {})
	eng.trie_wkv_b_buf = dev->newBufferWithLength(NS.UInteger(model.MAX_CANDIDATES * wkv_layer * size_of(f32)), {})
	if eng.cached_last_logits_buf == nil || eng.trie_wkv_a_buf == nil || eng.trie_wkv_b_buf == nil {
		return nil, .Memory
	}

	if !ensure_batch_buffers(eng, max_seq + 128) || !ensure_trie_buffers(eng, 256) || !ensure_gather_buffers(eng, 1024) {
		return nil, .Memory
	}

	eng.trie_nodes = make([dynamic]rwkv.Trie_Node, 0, 256, allocator)
	if n_tag, ok := bpe.encode(&eng.w.tok, rwkv.TAG_OUTPUT, eng.tag_output_toks[:]); ok {
		eng.tag_output_len = n_tag
	}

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
			rwkv.accelerate_adapter().close(eng.fallback_cpu)
			eng.fallback_cpu = nil
		}
		free(eng, a)
		return
	}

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
	release_buf(&eng.level_logits_buf)
	release_buf(&eng.trie_summaries_buf)
	release_buf(&eng.trie_meta_buf)
	release_buf(&eng.parent_row_buf)
	release_buf(&eng.batch_tokens_buf)
	release_buf(&eng.head_norm_buf)
	release_buf(&eng.ffn_inner_buf)
	release_buf(&eng.lora_tmp_buf)
	release_buf(&eng.branch_buf)
	release_buf(&eng.y_buf)
	release_buf(&eng.kk_buf)
	release_buf(&eng.v_gate_buf)
	release_buf(&eng.g_buf)
	release_buf(&eng.a_buf)
	release_buf(&eng.w_log_buf)
	release_buf(&eng.v_first_buf)
	release_buf(&eng.v_buf)
	release_buf(&eng.k_buf)
	release_buf(&eng.r_buf)
	release_buf(&eng.xg_buf)
	release_buf(&eng.xa_buf)
	release_buf(&eng.xv_buf)
	release_buf(&eng.xk_buf)
	release_buf(&eng.xw_buf)
	release_buf(&eng.xr_buf)
	release_buf(&eng.normed_buf)
	release_buf(&eng.hidden_buf)
	release_buf(&eng.trie_wkv_b_buf)
	release_buf(&eng.trie_wkv_a_buf)
	release_buf(&eng.cached_last_logits_buf)

	for i in 0 ..< rwkv.NUM_SNAPSHOTS {
		release_buf(&eng.snaps[i].wkv_buf)
		release_buf(&eng.snaps[i].att_buf)
		release_buf(&eng.snaps[i].ffn_buf)
		if eng.snaps[i].tokens != nil {
			delete(eng.snaps[i].tokens, a)
			eng.snaps[i].tokens = nil
		}
	}

	release_buf(&eng.matrices_buf)

	release_pso(&eng.pso_logits_summary)
	release_pso(&eng.pso_add_inplace)
	release_pso(&eng.pso_gn_bonus_gate)
	release_pso(&eng.pso_wkv_trie)
	release_pso(&eng.pso_wkv_prompt)
	release_pso(&eng.pso_kk_scale)
	release_pso(&eng.pso_v_first)
	release_pso(&eng.pso_elem_act)
	release_pso(&eng.pso_linear_simd)
	release_pso(&eng.pso_linear_narrow)
	release_pso(&eng.pso_save_shifts)
	release_pso(&eng.pso_shift_ffn)
	release_pso(&eng.pso_shift_att)
	release_pso(&eng.pso_layer_norm)
	release_pso(&eng.pso_embed)

	if eng.library != nil { eng.library->release(); eng.library = nil }
	if eng.queue != nil { eng.queue->release(); eng.queue = nil }
	if eng.device != nil { eng.device->release(); eng.device = nil }

	delete(eng.trie_nodes)
	rwkv.close_weights(&eng.w)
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
		return rwkv.accelerate_adapter().info(eng.fallback_cpu)
	}
	return model.Info{
		name                   = string(eng.w.model_name_buf[:eng.w.model_name_len]),
		max_tokens             = int(eng.w.config.max_seq),
		weights_bytes          = eng.w.mapped_bytes,
		backend                = "metal",
		rank_deadline_ms       = rwkv.RANK_DEADLINE_MS,
		supports_right_context = true,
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

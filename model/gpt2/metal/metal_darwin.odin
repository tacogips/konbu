#+build darwin
package gpt2_metal

import "base:runtime"
import "core:math"
import "core:mem"
import "core:sync"
import "core:thread"
import "core:time"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

import "konbu:model"
import "konbu:model/gpt2"

SHADER_SOURCE :: #load("shaders.metal", string)

// Selected by design 8.6 whole-request benchmark on genmai-90M and genmai-310M
// (design-docs/measurements.md): Metal wins; keep-awake does not meet >= 20% p95 reduction.
SELECTED_DEFAULT_BACKEND :: "metal"
KEEP_AWAKE_SHIPPED :: false

// Fixed head-logit chunk size: keeps level_logits_buf at 64 * V * 4 bytes (1.54 MB for V=6000)
// regardless of candidate trie size, while matching BM=64 GEMM tiling and staying L2-resident.
HEAD_CHUNK_ROWS :: 64
#assert(gpt2.SPEC_MAX_BATCH_ROWS <= HEAD_CHUNK_ROWS)

// Initial and post-long-text steady-state scratch capacities.
INITIAL_BATCH_CAP     :: 64
INITIAL_TRIE_CAP      :: 64
INITIAL_ANC_CAP       :: 1024
INITIAL_GATHER_CAP    :: 512
SHRINK_BATCH_CAP      :: 128
SHRINK_BATCH_TRIGGER  :: 192
SHRINK_TRIE_CAP       :: 64
SHRINK_TRIE_TRIGGER   :: 64
SHRINK_TRIE_META_CAP  :: 256
SHRINK_TRIE_META_TRIG :: 512
SHRINK_ANC_CAP        :: 8192
SHRINK_ANC_TRIGGER    :: 16384
SHRINK_GATHER_CAP     :: 2048
SHRINK_GATHER_TRIGGER :: 4096

Open_Options :: struct {
	simulate_missing_device:    bool,
	simulate_pipeline_fail:     bool,
	enable_keep_awake:          bool,
	self_lm_weight:             f32,
	use_custom_lm_weight:       bool,
	self_lm_right_weight:       f32,
	use_custom_lm_right_weight: bool,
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
Metal_Prompt_Cache :: struct {
	cap:               int,
	tokens:            []u32,
	len:               int,
	last_logits_valid: bool,
	k_buf:             ^MTL.Buffer, // [num_layers * cap * C] u16 (per-head asymmetric U16)
	v_buf:             ^MTL.Buffer, // [num_layers * cap * C] u16 (per-head asymmetric U16)
	kv_scales_buf:     ^MTL.Buffer, // [num_layers * cap * nh] [4]f32 {k_min, k_sc, v_min, v_sc}
	last_logits_buf:   ^MTL.Buffer, // [V] f32
}

Metal_Engine :: struct {
	allocator:                 runtime.Allocator,
	using_fallback:            bool,
	fallback_cpu:              model.Handle,
	weights_zero_copy:         bool,
	weights_copy_bytes:        i64,
	self_lm_weight:            f32,
	self_lm_right_weight:      f32,

	w:                         gpt2.Mapped_Weights,
	device:                    ^MTL.Device,
	queue:                     ^MTL.CommandQueue,
	library:                   ^MTL.Library,

	// Prebuilt compute pipelines (dtype-gated at open).
	pso_embed_pos:             ^MTL.ComputePipelineState,
	pso_embed_pos_q8:          ^MTL.ComputePipelineState,
	pso_embed_pos_q6:          ^MTL.ComputePipelineState,
	pso_layer_norm:            ^MTL.ComputePipelineState,
	pso_linear_narrow:         ^MTL.ComputePipelineState,
	pso_linear_m16:            ^MTL.ComputePipelineState,
	pso_linear_simd:           ^MTL.ComputePipelineState,
	pso_linear_simd_m64:       ^MTL.ComputePipelineState,
	pso_linear_narrow_q8:      ^MTL.ComputePipelineState,
	pso_linear_m16_q8:         ^MTL.ComputePipelineState,
	pso_linear_simd_q8:        ^MTL.ComputePipelineState,
	pso_linear_simd_m64_q8:    ^MTL.ComputePipelineState,
	pso_linear_narrow_q6:      ^MTL.ComputePipelineState,
	pso_linear_m16_q6:         ^MTL.ComputePipelineState,
	pso_linear_simd_q6:        ^MTL.ComputePipelineState,
	pso_linear_simd_m64_q6:    ^MTL.ComputePipelineState,
	pso_store_qkv:             ^MTL.ComputePipelineState,
	pso_attention:             ^MTL.ComputePipelineState,
	pso_logits_summary:        ^MTL.ComputePipelineState,
	pso_beam_topk:             ^MTL.ComputePipelineState,

	// Zero-copy mapped f16/q8/q6 weights buffer.
	matrices_buf:              ^MTL.Buffer,

	// Separate KKC and Self-LM prompt KV caches.
	kkc_cache:                 Metal_Prompt_Cache,
	lm_cache:                  Metal_Prompt_Cache,
	// Exact token sequence whose final-token logits are currently held in `lm_cache.last_logits_buf`.
	// Tracked separately from `lm_cache.len` so Self-LM can reuse `kkc_cache` KV prefix directly.
	lm_logits_tokens:          []u32,
	lm_logits_len:             int,
	lm_logits_valid:           bool,

	// Candidate trie KV buffers (per-head Q16) and metadata.
	// `trie_kv_cap` is per-layer capacity for multi-layer beam decode; single-layer scoring
	// reuses all `num_layers * trie_kv_cap` slots sequentially across layers.
	trie_kv_cap:               int,
	trie_meta_cap:             int,
	trie_k_buf:                ^MTL.Buffer,
	trie_v_buf:                ^MTL.Buffer,
	trie_kv_scales_buf:        ^MTL.Buffer,
	trie_depths_buf:           ^MTL.Buffer,
	trie_anc_offs_buf:         ^MTL.Buffer,
	trie_summaries_buf:        ^MTL.Buffer,
	level_logits_buf:          ^MTL.Buffer, // fixed [HEAD_CHUNK_ROWS * V] f32
	beam_topk_buf:             ^MTL.Buffer, // fixed [SPEC_MAX_BATCH_ROWS] gpt2.Beam_TopK_Row (~3 KB)

	trie_anc_cap:              int,
	trie_ancestors_buf:        ^MTL.Buffer,

	gather_queries_cap:        int,
	gather_queries_buf:        ^MTL.Buffer,
	gather_out_buf:            ^MTL.Buffer,

	// Reusable per-batch activation buffers (sized for batch_cap rows).
	// normed_buf is reused for pre-attention LayerNorm, attention_mha output (disjoint from ln1/c_attn
	// and ln2), pre-MLP LayerNorm, and final head_norm_buf; scratch_buf aliases qkv (3C) during
	// attention with ffn_inner (I) during MLP.
	batch_cap:                 int,
	hidden_buf:                ^MTL.Buffer,
	normed_buf:                ^MTL.Buffer,
	scratch_buf:               ^MTL.Buffer,
	batch_tokens_buf:          ^MTL.Buffer,
	batch_pos_buf:             ^MTL.Buffer,

	// Reusable CPU-side trie structures.
	trie_nodes:                [dynamic]gpt2.Trie_Node,
	kkc_trie_nodes:            [dynamic]gpt2.Trie_Node,

	// Optional GPU keep-awake worker for benchmarking (design 8.6).
	ka_enabled:                bool,
	ka_mutex:                  sync.Mutex,
	ka_cond:                   sync.Cond,
	ka_stop:                   bool,
	ka_active_until_ns:        i64,
	ka_thread:                 ^thread.Thread,

	// Fault injection and completion hooks for tests (zero cost when nil/false).
	inject_gpu_error_once:     bool,
	inject_alloc_fail_once:    bool,
	on_gpu_complete:           proc(userdata: rawptr),
	on_gpu_complete_data:      rawptr,

	// Telemetry.
	command_buffers_submitted: u64,
	last_request_cbs:          u64,
	total_gpu_ns:              u64,
}

adapter :: proc() -> model.Adapter {
	return model.Adapter{
		name             = gpt2.ADAPTER_NAME,
		rank_deadline_ms = gpt2.RANK_DEADLINE_MS,
		open             = open_default,
		close            = close_handle,
		info             = info_handle,
		score            = score_handle,
		fits             = fits_handle,
		generate         = generate_handle,
		score_lm         = score_lm_handle,
		continue_lm      = continue_lm_handle,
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
wrap_or_copy_region :: proc(dev: ^MTL.Device, r: gpt2.Mapped_Region) -> (buf: ^MTL.Buffer, zero_copy: bool, copy_bytes: i64) {
	if r.ptr == nil || r.len == 0 {
		return nil, false, 0
	}
	page := uint(gpt2.PAGE_SIZE)
	if uintptr(r.ptr) % uintptr(page) == 0 && r.len % page == 0 {
		b := dev->newBufferWithBytesNoCopy_(r.ptr, NS.UInteger(r.len), {}, nil)
		if b != nil {
			return b, true, 0
		}
	}
	b := dev->newBufferWithLength(NS.UInteger(r.len), {})
	if b == nil {
		return nil, false, 0
	}
	mem.copy(b->contents(), r.ptr, int(r.len))
	return b, false, i64(r.len)
}

@(private = "file")
config_supported_on_metal :: proc(cfg: gpt2.Model_Config) -> bool {
	return cfg.head_dim > 0 && cfg.head_dim <= 64
}

@(private = "file")
alloc_prompt_cache :: proc(dev: ^MTL.Device, c: ^Metal_Prompt_Cache, cfg: gpt2.Model_Config, cap_tokens: int, allocator: runtime.Allocator) -> bool {
	nl := int(cfg.num_layers)
	nh := int(cfg.num_heads)
	C := int(cfg.hidden_size)
	V := int(cfg.vocab_size)
	actual_cap := min(cap_tokens, int(cfg.max_seq))
	toks, terr := make([]u32, actual_cap, allocator)
	if terr != nil { return false }
	c.tokens = toks
	c.k_buf = dev->newBufferWithLength(NS.UInteger(nl * actual_cap * C * size_of(u16)), {})
	c.v_buf = dev->newBufferWithLength(NS.UInteger(nl * actual_cap * C * size_of(u16)), {})
	c.kv_scales_buf = dev->newBufferWithLength(NS.UInteger(nl * actual_cap * nh * size_of([4]f32)), {})
	c.last_logits_buf = dev->newBufferWithLength(NS.UInteger(V * size_of(f32)), {})
	if c.k_buf == nil || c.v_buf == nil || c.kv_scales_buf == nil || c.last_logits_buf == nil {
		return false
	}
	c.cap = actual_cap
	c.len = 0
	c.last_logits_valid = false
	return true
}

@(private = "file")
free_prompt_cache :: proc(c: ^Metal_Prompt_Cache, allocator: runtime.Allocator) {
	release_buf(&c.k_buf)
	release_buf(&c.v_buf)
	release_buf(&c.kv_scales_buf)
	release_buf(&c.last_logits_buf)
	if c.tokens != nil {
		delete(c.tokens, allocator)
		c.tokens = nil
	}
	c.cap = 0
	c.len = 0
	c.last_logits_valid = false
}

@(private)
alloc_batch_buffers_exact :: proc(eng: ^Metal_Engine, B: int) -> bool {
	cfg := eng.w.config
	C := int(cfg.hidden_size)
	I := int(cfg.intermediate_size)
	dev := eng.device

	// Release old scratch buffers before allocating new ones so peak memory never doubles.
	release_buf(&eng.hidden_buf)
	release_buf(&eng.normed_buf)
	release_buf(&eng.scratch_buf)
	release_buf(&eng.batch_tokens_buf)
	release_buf(&eng.batch_pos_buf)
	eng.batch_cap = 0

	qkv_bytes := u64(B * 3 * C * size_of(f32))
	ffn_bytes := u64(B * I * size_of(f32))
	scratch_bytes := max(qkv_bytes, ffn_bytes)

	b_hid := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_nrm := dev->newBufferWithLength(NS.UInteger(B * C * size_of(f32)), {})
	b_scr := dev->newBufferWithLength(NS.UInteger(scratch_bytes), {})
	b_tok := dev->newBufferWithLength(NS.UInteger(B * size_of(u32)), {})
	b_pos := dev->newBufferWithLength(NS.UInteger(B * size_of(u32)), {})

	if b_hid == nil || b_nrm == nil || b_scr == nil || b_tok == nil || b_pos == nil {
		if b_hid != nil { b_hid->release() }
		if b_nrm != nil { b_nrm->release() }
		if b_scr != nil { b_scr->release() }
		if b_tok != nil { b_tok->release() }
		if b_pos != nil { b_pos->release() }
		return false
	}

	eng.hidden_buf = b_hid
	eng.normed_buf = b_nrm
	eng.scratch_buf = b_scr
	eng.batch_tokens_buf = b_tok
	eng.batch_pos_buf = b_pos
	eng.batch_cap = B
	return true
}

@(private)
ensure_batch_buffers :: proc(eng: ^Metal_Engine, needed: int) -> bool {
	if eng.inject_alloc_fail_once {
		eng.inject_alloc_fail_once = false
		return false
	}
	if needed <= eng.batch_cap && eng.batch_tokens_buf != nil && eng.batch_pos_buf != nil &&
	   eng.hidden_buf != nil && eng.normed_buf != nil && eng.scratch_buf != nil {
		return true
	}
	B := ((max(needed, INITIAL_BATCH_CAP) + 63) / 64) * 64
	return alloc_batch_buffers_exact(eng, B)
}

@(private = "file")
alloc_trie_meta_buffers_exact :: proc(eng: ^Metal_Engine, new_cap: int, preserve_nodes: int) -> bool {
	dev := eng.device
	old_cap := eng.trie_meta_cap
	old_d := eng.trie_depths_buf
	old_o := eng.trie_anc_offs_buf
	old_s := eng.trie_summaries_buf

	keep := min(preserve_nodes, old_cap)
	if keep <= 0 {
		release_buf(&eng.trie_depths_buf)
		release_buf(&eng.trie_anc_offs_buf)
		release_buf(&eng.trie_summaries_buf)
		eng.trie_meta_cap = 0
		old_d = nil; old_o = nil; old_s = nil
	}

	nd := dev->newBufferWithLength(NS.UInteger(new_cap * size_of(u32)), {})
	no := dev->newBufferWithLength(NS.UInteger(new_cap * size_of(u32)), {})
	ns := dev->newBufferWithLength(NS.UInteger(new_cap * size_of(Logit_Summary)), {})
	if nd == nil || no == nil || ns == nil {
		if nd != nil { nd->release() }
		if no != nil { no->release() }
		if ns != nil { ns->release() }
		return false
	}
	if keep > 0 && old_d != nil && old_o != nil {
		copy(mem.slice_ptr((^u32)(nd->contents()), new_cap)[:keep], mem.slice_ptr((^u32)(old_d->contents()), old_cap)[:keep])
		copy(mem.slice_ptr((^u32)(no->contents()), new_cap)[:keep], mem.slice_ptr((^u32)(old_o->contents()), old_cap)[:keep])
	}
	if old_d != nil { old_d->release() }
	if old_o != nil { old_o->release() }
	if old_s != nil { old_s->release() }

	eng.trie_depths_buf = nd
	eng.trie_anc_offs_buf = no
	eng.trie_summaries_buf = ns
	eng.trie_meta_cap = new_cap
	return true
}

@(private = "file")
alloc_trie_kv_buffers_exact :: proc(eng: ^Metal_Engine, new_cap: int, preserve_nodes: int) -> bool {
	cfg := eng.w.config
	nl := int(cfg.num_layers)
	nh := int(cfg.num_heads)
	C := int(cfg.hidden_size)
	dev := eng.device

	old_cap := eng.trie_kv_cap
	old_k := eng.trie_k_buf
	old_v := eng.trie_v_buf
	old_sc := eng.trie_kv_scales_buf

	keep := min(preserve_nodes, old_cap)
	if keep <= 0 {
		// Release before allocating when nothing needs to be preserved so peak memory never doubles.
		release_buf(&eng.trie_k_buf)
		release_buf(&eng.trie_v_buf)
		release_buf(&eng.trie_kv_scales_buf)
		eng.trie_kv_cap = 0
		old_k = nil; old_v = nil; old_sc = nil
	}

	nk := dev->newBufferWithLength(NS.UInteger(nl * new_cap * C * size_of(u16)), {})
	nv := dev->newBufferWithLength(NS.UInteger(nl * new_cap * C * size_of(u16)), {})
	nsc := dev->newBufferWithLength(NS.UInteger(nl * new_cap * nh * size_of([4]f32)), {})

	if nk == nil || nv == nil || nsc == nil {
		if nk != nil { nk->release() }
		if nv != nil { nv->release() }
		if nsc != nil { nsc->release() }
		return false
	}

	if keep > 0 && old_k != nil && old_v != nil && old_sc != nil {
		src_k := mem.slice_ptr((^u16)(old_k->contents()), nl * old_cap * C)
		dst_k := mem.slice_ptr((^u16)(nk->contents()), nl * new_cap * C)
		src_v := mem.slice_ptr((^u16)(old_v->contents()), nl * old_cap * C)
		dst_v := mem.slice_ptr((^u16)(nv->contents()), nl * new_cap * C)
		src_sc := mem.slice_ptr((^[4]f32)(old_sc->contents()), nl * old_cap * nh)
		dst_sc := mem.slice_ptr((^[4]f32)(nsc->contents()), nl * new_cap * nh)
		row_elems := keep * C
		for l in 0 ..< nl {
			copy(dst_k[l * new_cap * C : l * new_cap * C + row_elems], src_k[l * old_cap * C : l * old_cap * C + row_elems])
			copy(dst_v[l * new_cap * C : l * new_cap * C + row_elems], src_v[l * old_cap * C : l * old_cap * C + row_elems])
			for h in 0 ..< nh {
				dst_off := (l * nh + h) * new_cap
				src_off := (l * nh + h) * old_cap
				copy(dst_sc[dst_off : dst_off + keep], src_sc[src_off : src_off + keep])
			}
		}
	}

	if old_k != nil { old_k->release() }
	if old_v != nil { old_v->release() }
	if old_sc != nil { old_sc->release() }

	eng.trie_k_buf = nk
	eng.trie_v_buf = nv
	eng.trie_kv_scales_buf = nsc
	eng.trie_kv_cap = new_cap
	return true
}

@(private)
ensure_trie_buffers_single_layer :: proc(eng: ^Metal_Engine, needed_nodes: int) -> bool {
	if eng.inject_alloc_fail_once {
		eng.inject_alloc_fail_once = false
		return false
	}
	if needed_nodes > eng.trie_meta_cap || eng.trie_depths_buf == nil || eng.trie_anc_offs_buf == nil || eng.trie_summaries_buf == nil {
		new_meta := ((max(needed_nodes, INITIAL_TRIE_CAP) + 63) / 64) * 64
		if !alloc_trie_meta_buffers_exact(eng, new_meta, 0) {
			return false
		}
	}
	nl := max(1, int(eng.w.config.num_layers))
	need_kv := max(1, (needed_nodes + nl - 1) / nl)
	if need_kv > eng.trie_kv_cap || eng.trie_k_buf == nil || eng.trie_v_buf == nil || eng.trie_kv_scales_buf == nil {
		new_kv := ((max(need_kv, INITIAL_TRIE_CAP) + 63) / 64) * 64
		if !alloc_trie_kv_buffers_exact(eng, new_kv, 0) {
			return false
		}
	}
	return true
}

@(private)
ensure_trie_buffers_preserving :: proc(eng: ^Metal_Engine, needed: int, preserve_nodes: int) -> bool {
	if eng.inject_alloc_fail_once {
		eng.inject_alloc_fail_once = false
		return false
	}
	if needed > eng.trie_meta_cap || eng.trie_depths_buf == nil || eng.trie_anc_offs_buf == nil || eng.trie_summaries_buf == nil {
		new_meta := ((max(needed, INITIAL_TRIE_CAP) + 63) / 64) * 64
		if !alloc_trie_meta_buffers_exact(eng, new_meta, preserve_nodes) {
			return false
		}
	}
	if needed > eng.trie_kv_cap || eng.trie_k_buf == nil || eng.trie_v_buf == nil || eng.trie_kv_scales_buf == nil {
		new_kv := ((max(needed, INITIAL_TRIE_CAP) + 63) / 64) * 64
		if !alloc_trie_kv_buffers_exact(eng, new_kv, preserve_nodes) {
			return false
		}
	}
	return true
}

@(private)
ensure_anc_buffers :: proc(eng: ^Metal_Engine, needed: int, preserve_len := 0) -> bool {
	if needed <= eng.trie_anc_cap && eng.trie_ancestors_buf != nil {
		return true
	}
	new_cap := max(needed, max(INITIAL_ANC_CAP, eng.trie_anc_cap * 2))
	old_a := eng.trie_ancestors_buf
	old_cap := eng.trie_anc_cap
	keep := min(preserve_len, old_cap)
	if keep <= 0 {
		release_buf(&eng.trie_ancestors_buf)
		eng.trie_anc_cap = 0
		old_a = nil
	}
	na := eng.device->newBufferWithLength(NS.UInteger(new_cap * size_of(u32)), {})
	if na == nil { return false }
	if keep > 0 && old_a != nil {
		copy(mem.slice_ptr((^u32)(na->contents()), new_cap)[:keep], mem.slice_ptr((^u32)(old_a->contents()), old_cap)[:keep])
	}
	if old_a != nil { old_a->release() }
	eng.trie_ancestors_buf = na
	eng.trie_anc_cap = new_cap
	return true
}

@(private)
ensure_gather_buffers :: proc(eng: ^Metal_Engine, needed: int) -> bool {
	if needed <= eng.gather_queries_cap && eng.gather_queries_buf != nil && eng.gather_out_buf != nil {
		return true
	}
	new_cap := max(needed, max(INITIAL_GATHER_CAP, eng.gather_queries_cap * 2))
	release_buf(&eng.gather_queries_buf)
	release_buf(&eng.gather_out_buf)
	eng.gather_queries_cap = 0
	nq := eng.device->newBufferWithLength(NS.UInteger(new_cap * size_of(Gather_Query)), {})
	if nq == nil { return false }
	no := eng.device->newBufferWithLength(NS.UInteger(new_cap * size_of(f32)), {})
	if no == nil { nq->release(); return false }
	eng.gather_queries_buf = nq
	eng.gather_out_buf = no
	eng.gather_queries_cap = new_cap
	return true
}

// Release oversized scratch allocations back to steady-state caps after unusually long texts.
// Safe to call only when no Metal command buffer is in flight; preserves prompt KV caches.
@(private)
maybe_shrink_scratch :: proc(eng: ^Metal_Engine) {
	if eng == nil || eng.using_fallback || eng.device == nil {
		return
	}
	if eng.batch_cap > SHRINK_BATCH_TRIGGER {
		_ = alloc_batch_buffers_exact(eng, SHRINK_BATCH_CAP)
	}
	if eng.trie_kv_cap > SHRINK_TRIE_TRIGGER {
		_ = alloc_trie_kv_buffers_exact(eng, SHRINK_TRIE_CAP, 0)
	}
	if eng.trie_meta_cap > SHRINK_TRIE_META_TRIG {
		_ = alloc_trie_meta_buffers_exact(eng, SHRINK_TRIE_META_CAP, 0)
	}
	if eng.trie_anc_cap > SHRINK_ANC_TRIGGER {
		release_buf(&eng.trie_ancestors_buf)
		eng.trie_anc_cap = 0
		_ = ensure_anc_buffers(eng, SHRINK_ANC_CAP)
	}
	if eng.gather_queries_cap > SHRINK_GATHER_TRIGGER {
		release_buf(&eng.gather_queries_buf)
		release_buf(&eng.gather_out_buf)
		eng.gather_queries_cap = 0
		_ = ensure_gather_buffers(eng, SHRINK_GATHER_CAP)
	}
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
open_cpu_fallback :: proc(dir: string, lm_w: f32, lm_rw: f32, allocator: runtime.Allocator) -> (model.Handle, model.Error) {
	cpu_h, cpu_err := gpt2.open_with_backend(dir, .Accelerate, allocator)
	if cpu_err != .None {
		return nil, cpu_err
	}
	gpt2.set_self_lm_weight(cpu_h, lm_w)
	gpt2.set_self_lm_right_weight(cpu_h, lm_rw)
	eng, aerr := new(Metal_Engine, allocator)
	if aerr != nil {
		gpt2.accelerate_adapter().close(cpu_h)
		return nil, .Memory
	}
	eng.allocator = allocator
	eng.using_fallback = true
	eng.fallback_cpu = cpu_h
	eng.self_lm_weight = lm_w
	eng.self_lm_right_weight = lm_rw
	return model.Handle(eng), .None
}

open_with_options :: proc(dir: string, opts: Open_Options, allocator := context.allocator) -> (model.Handle, model.Error) {
	NS.scoped_autoreleasepool()

	lm_w := opts.self_lm_weight if opts.use_custom_lm_weight else gpt2.DEFAULT_SELF_LM_WEIGHT
	if math.is_nan(lm_w) || math.is_inf(lm_w, 0) || lm_w < 0 {
		lm_w = 0
	}
	lm_rw := opts.self_lm_right_weight if opts.use_custom_lm_right_weight else gpt2.DEFAULT_SELF_LM_RIGHT_WEIGHT
	if math.is_nan(lm_rw) || math.is_inf(lm_rw, 0) || lm_rw < 0 {
		lm_rw = 0
	}

	w, werr := gpt2.open_weights(dir, allocator)
	if werr != .None {
		return nil, werr
	}

	if opts.simulate_missing_device || !config_supported_on_metal(w.config) {
		gpt2.close_weights(&w)
		return open_cpu_fallback(dir, lm_w, lm_rw, allocator)
	}

	dev := MTL.CreateSystemDefaultDevice()
	if dev == nil {
		gpt2.close_weights(&w)
		return open_cpu_fallback(dir, lm_w, lm_rw, allocator)
	}

	eng, aerr := new(Metal_Engine, allocator)
	if aerr != nil {
		dev->release()
		gpt2.close_weights(&w)
		return nil, .Memory
	}
	eng.allocator = allocator
	eng.w = w
	eng.device = dev
	eng.self_lm_weight = lm_w
	eng.self_lm_right_weight = lm_rw

	published := false
	defer if !published {
		destroy_engine(eng)
	}

	if opts.simulate_pipeline_fail {
		published = true
		destroy_engine(eng)
		return open_cpu_fallback(dir, lm_w, lm_rw, allocator)
	}

	eng.queue = dev->newCommandQueue()
	if eng.queue == nil {
		published = true
		destroy_engine(eng)
		return open_cpu_fallback(dir, lm_w, lm_rw, allocator)
	}

	src_ns := NS.String.alloc()->initWithOdinString(SHADER_SOURCE)
	defer src_ns->release()
	lib_err: ^NS.Error
	eng.library = dev->newLibraryWithSource_options_error(src_ns, nil, &lib_err)
	if eng.library == nil {
		published = true
		destroy_engine(eng)
		return open_cpu_fallback(dir, lm_w, lm_rw, allocator)
	}

	mark_dtype :: proc(dt: gpt2.Storage_Dtype, nf16, nq8, nq6: ^bool) {
		switch dt {
		case .F16:    nf16^ = true
		case .Q8_G64: nq8^ = true
		case .Q6_G64: nq6^ = true
		}
	}
	need_f16, need_q8, need_q6: bool
	mark_dtype(eng.w.wte_mat.dtype, &need_f16, &need_q8, &need_q6)
	for l in 0 ..< int(eng.w.config.num_layers) {
		lw := &eng.w.layers[l]
		mark_dtype(lw.c_attn_w.dtype, &need_f16, &need_q8, &need_q6)
		mark_dtype(lw.c_proj_w.dtype, &need_f16, &need_q8, &need_q6)
		mark_dtype(lw.mlp_fc_w.dtype, &need_f16, &need_q8, &need_q6)
		mark_dtype(lw.mlp_proj_w.dtype, &need_f16, &need_q8, &need_q6)
	}

	pso_ok := true
	switch eng.w.wte_mat.dtype {
	case .F16:
		eng.pso_embed_pos = make_pso(dev, eng.library, "embed_tokens_pos")
		pso_ok = pso_ok && eng.pso_embed_pos != nil
	case .Q8_G64:
		eng.pso_embed_pos_q8 = make_pso(dev, eng.library, "embed_tokens_pos_q8")
		pso_ok = pso_ok && eng.pso_embed_pos_q8 != nil
	case .Q6_G64:
		eng.pso_embed_pos_q6 = make_pso(dev, eng.library, "embed_tokens_pos_q6")
		pso_ok = pso_ok && eng.pso_embed_pos_q6 != nil
	}

	eng.pso_layer_norm = make_pso(dev, eng.library, "layer_norm_f16")
	eng.pso_store_qkv = make_pso(dev, eng.library, "store_qkv_bias")
	eng.pso_attention = make_pso(dev, eng.library, "attention_mha")
	eng.pso_logits_summary = make_pso(dev, eng.library, "logits_summary_and_gather")
	eng.pso_beam_topk = make_pso(dev, eng.library, "beam_topk_and_lse")
	pso_ok = pso_ok && eng.pso_layer_norm != nil && eng.pso_store_qkv != nil &&
		eng.pso_attention != nil && eng.pso_logits_summary != nil && eng.pso_beam_topk != nil

	if need_f16 {
		eng.pso_linear_narrow = make_pso(dev, eng.library, "linear_simdgroup_m8_f16")
		eng.pso_linear_m16 = make_pso(dev, eng.library, "linear_simdgroup_m16_f16")
		eng.pso_linear_simd = make_pso(dev, eng.library, "linear_simdgroup_f16")
		eng.pso_linear_simd_m64 = make_pso(dev, eng.library, "linear_simdgroup_m64_f16")
		pso_ok = pso_ok && eng.pso_linear_narrow != nil && eng.pso_linear_m16 != nil &&
			eng.pso_linear_simd != nil && eng.pso_linear_simd_m64 != nil
	}
	if need_q8 {
		eng.pso_linear_narrow_q8 = make_pso(dev, eng.library, "linear_simdgroup_m8_q8")
		eng.pso_linear_m16_q8 = make_pso(dev, eng.library, "linear_simdgroup_m16_q8")
		eng.pso_linear_simd_q8 = make_pso(dev, eng.library, "linear_simdgroup_q8")
		eng.pso_linear_simd_m64_q8 = make_pso(dev, eng.library, "linear_simdgroup_m64_q8")
		pso_ok = pso_ok && eng.pso_linear_narrow_q8 != nil && eng.pso_linear_m16_q8 != nil &&
			eng.pso_linear_simd_q8 != nil && eng.pso_linear_simd_m64_q8 != nil
	}
	if need_q6 {
		eng.pso_linear_narrow_q6 = make_pso(dev, eng.library, "linear_simdgroup_m8_q6")
		eng.pso_linear_m16_q6 = make_pso(dev, eng.library, "linear_simdgroup_m16_q6")
		eng.pso_linear_simd_q6 = make_pso(dev, eng.library, "linear_simdgroup_q6")
		eng.pso_linear_simd_m64_q6 = make_pso(dev, eng.library, "linear_simdgroup_m64_q6")
		pso_ok = pso_ok && eng.pso_linear_narrow_q6 != nil && eng.pso_linear_m16_q6 != nil &&
			eng.pso_linear_simd_q6 != nil && eng.pso_linear_simd_m64_q6 != nil
	}

	if !pso_ok {
		published = true
		destroy_engine(eng)
		return open_cpu_fallback(dir, lm_w, lm_rw, allocator)
	}

	eng.matrices_buf, eng.weights_zero_copy, eng.weights_copy_bytes = wrap_or_copy_region(dev, eng.w.matrices_f16_map)
	if eng.matrices_buf == nil {
		return nil, .Memory
	}

	cfg := eng.w.config
	if !alloc_prompt_cache(dev, &eng.kkc_cache, cfg, gpt2.MAX_ACTIVE_PROMPT, allocator) {
		return nil, .Memory
	}
	if !alloc_prompt_cache(dev, &eng.lm_cache, cfg, gpt2.MAX_LM_PROMPT, allocator) {
		return nil, .Memory
	}
	if !ensure_batch_buffers(eng, INITIAL_BATCH_CAP) ||
	   !alloc_trie_meta_buffers_exact(eng, INITIAL_TRIE_CAP, 0) ||
	   !alloc_trie_kv_buffers_exact(eng, INITIAL_TRIE_CAP, 0) ||
	   !ensure_anc_buffers(eng, INITIAL_ANC_CAP) ||
	   !ensure_gather_buffers(eng, INITIAL_GATHER_CAP) {
		return nil, .Memory
	}
	eng.level_logits_buf = dev->newBufferWithLength(NS.UInteger(HEAD_CHUNK_ROWS * int(cfg.vocab_size) * size_of(f32)), {})
	if eng.level_logits_buf == nil {
		return nil, .Memory
	}
	eng.beam_topk_buf = dev->newBufferWithLength(NS.UInteger(gpt2.SPEC_MAX_BATCH_ROWS * size_of(gpt2.Beam_TopK_Row)), {})
	if eng.beam_topk_buf == nil {
		return nil, .Memory
	}

	tn_err: runtime.Allocator_Error
	eng.lm_logits_tokens, tn_err = make([]u32, eng.lm_cache.cap, allocator)
	if tn_err != nil {
		return nil, .Memory
	}
	eng.trie_nodes, tn_err = make([dynamic]gpt2.Trie_Node, 0, 256, allocator)
	if tn_err != nil {
		return nil, .Memory
	}
	eng.kkc_trie_nodes, tn_err = make([dynamic]gpt2.Trie_Node, 0, 256, allocator)
	if tn_err != nil {
		return nil, .Memory
	}

	if opts.enable_keep_awake {
		eng.ka_enabled = true
		th := thread.create_and_start_with_poly_data(eng, keep_awake_worker)
		if th == nil {
			eng.ka_enabled = false
		} else {
			eng.ka_thread = th
		}
	}

	published = true
	return model.Handle(eng), .None
}

set_self_lm_weight :: proc(h: model.Handle, w: f32) {
	if h == nil { return }
	eng := (^Metal_Engine)(h)
	clamped := f32(0) if (math.is_nan(w) || math.is_inf(w, 0) || w < 0) else w
	eng.self_lm_weight = clamped
	if eng.using_fallback && eng.fallback_cpu != nil {
		gpt2.set_self_lm_weight(eng.fallback_cpu, clamped)
	}
}

set_self_lm_right_weight :: proc(h: model.Handle, w: f32) {
	if h == nil { return }
	eng := (^Metal_Engine)(h)
	clamped := f32(0) if (math.is_nan(w) || math.is_inf(w, 0) || w < 0) else w
	eng.self_lm_right_weight = clamped
	if eng.using_fallback && eng.fallback_cpu != nil {
		gpt2.set_self_lm_right_weight(eng.fallback_cpu, clamped)
	}
}

destroy_engine :: proc(eng: ^Metal_Engine) {
	if eng == nil {
		return
	}
	a := eng.allocator
	if eng.ka_thread != nil {
		sync.mutex_lock(&eng.ka_mutex)
		eng.ka_stop = true
		sync.cond_signal(&eng.ka_cond)
		sync.mutex_unlock(&eng.ka_mutex)
		thread.destroy(eng.ka_thread)
		eng.ka_thread = nil
		eng.ka_enabled = false
	}
	if eng.using_fallback {
		if eng.fallback_cpu != nil {
			gpt2.accelerate_adapter().close(eng.fallback_cpu)
			eng.fallback_cpu = nil
		}
		free(eng, a)
		return
	}

	NS.scoped_autoreleasepool()

	release_buf(&eng.gather_out_buf)
	release_buf(&eng.gather_queries_buf)
	release_buf(&eng.trie_ancestors_buf)
	release_buf(&eng.beam_topk_buf)
	release_buf(&eng.level_logits_buf)
	release_buf(&eng.trie_summaries_buf)
	release_buf(&eng.trie_anc_offs_buf)
	release_buf(&eng.trie_depths_buf)
	release_buf(&eng.trie_kv_scales_buf)
	release_buf(&eng.trie_v_buf)
	release_buf(&eng.trie_k_buf)
	release_buf(&eng.batch_pos_buf)
	release_buf(&eng.batch_tokens_buf)
	release_buf(&eng.scratch_buf)
	release_buf(&eng.normed_buf)
	release_buf(&eng.hidden_buf)

	free_prompt_cache(&eng.kkc_cache, a)
	free_prompt_cache(&eng.lm_cache, a)
	release_buf(&eng.matrices_buf)

	release_pso(&eng.pso_beam_topk)
	release_pso(&eng.pso_logits_summary)
	release_pso(&eng.pso_attention)
	release_pso(&eng.pso_store_qkv)
	release_pso(&eng.pso_linear_simd_m64_q6)
	release_pso(&eng.pso_linear_simd_q6)
	release_pso(&eng.pso_linear_m16_q6)
	release_pso(&eng.pso_linear_narrow_q6)
	release_pso(&eng.pso_linear_simd_m64_q8)
	release_pso(&eng.pso_linear_simd_q8)
	release_pso(&eng.pso_linear_m16_q8)
	release_pso(&eng.pso_linear_narrow_q8)
	release_pso(&eng.pso_linear_simd_m64)
	release_pso(&eng.pso_linear_simd)
	release_pso(&eng.pso_linear_m16)
	release_pso(&eng.pso_linear_narrow)
	release_pso(&eng.pso_layer_norm)
	release_pso(&eng.pso_embed_pos_q6)
	release_pso(&eng.pso_embed_pos_q8)
	release_pso(&eng.pso_embed_pos)

	if eng.library != nil { eng.library->release(); eng.library = nil }
	if eng.queue != nil { eng.queue->release(); eng.queue = nil }
	if eng.device != nil { eng.device->release(); eng.device = nil }

	if eng.lm_logits_tokens != nil {
		delete(eng.lm_logits_tokens, a)
		eng.lm_logits_tokens = nil
	}
	eng.lm_logits_len = 0
	eng.lm_logits_valid = false
	delete(eng.kkc_trie_nodes)
	delete(eng.trie_nodes)
	gpt2.close_weights(&eng.w)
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
		return gpt2.accelerate_adapter().info(eng.fallback_cpu)
	}
	return model.Info{
		name                   = string(eng.w.model_name_buf[:eng.w.model_name_len]),
		max_tokens             = gpt2.effective_total_tokens(int(eng.w.config.max_seq)),
		weights_bytes          = eng.w.mapped_bytes,
		backend                = "metal",
		rank_deadline_ms       = gpt2.RANK_DEADLINE_MS,
		supports_right_context = eng.self_lm_right_weight > 0,
	}
}

@(private = "file")
fits_handle :: proc(h: model.Handle, r: model.Request) -> bool {
	if h == nil {
		return false
	}
	eng := (^Metal_Engine)(h)
	if eng.using_fallback {
		return gpt2.accelerate_adapter().fits(eng.fallback_cpu, r)
	}
	return gpt2.request_fits(&eng.w.tok, eng.kkc_cache.cap, int(eng.w.config.max_seq), r)
}

weights_are_zero_copy :: proc(h: model.Handle) -> bool {
	if h == nil { return false }
	eng := (^Metal_Engine)(h)
	return !eng.using_fallback && eng.weights_zero_copy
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

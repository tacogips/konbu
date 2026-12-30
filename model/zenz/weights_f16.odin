package zenz

import "base:runtime"
import "core:mem"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"

import "konbu:model"
import "konbu:model/bpe"

INVALID_OFFSET :: max(u64)

Expert_F16_Offsets :: struct {
	gate_off: u64,
	up_off:   u64,
	down_off: u64,
}

Layer_F16_Offsets :: struct {
	attn_router_w_off: u64,
	attn_router_b_off: u64,
	ffn_router_w_off:  u64,
	ffn_router_b_off:  u64,
	input_ln_off:      u64,
	post_attn_ln_off:  u64,
	q_proj_off:        u64,
	k_proj_off:        u64,
	v_proj_off:        u64,
	o_proj_off:        u64,
	is_moe:            bool,
	gate_proj_off:     u64,
	up_proj_off:       u64,
	down_proj_off:     u64,
	moe_router_off:    u64,
	experts:           [MAX_EXPERTS]Expert_F16_Offsets,
}

Engram_F16_Offsets :: struct {
	enabled:    bool,
	sizes:      [3]u32,
	dims:       [3]u32,
	gate_width: int,
	table2_off: u64, // offset within engram_map
	table3_off: u64, // offset within engram_map
	table4_off: u64, // offset within engram_map
	value_off:  u64, // offset within matrices_f16_map
	query_off:  u64, // offset within matrices_f16_map
	key_off:    u64, // offset within matrices_f16_map
}

// Mapped_F16_Weights maps only the Metal-used sections (engram_f16, matrices_f16, tokenizer)
// with page-aligned lengths suitable for Metal newBufferWithBytesNoCopy.
Mapped_F16_Weights :: struct {
	allocator:        runtime.Allocator,
	config:           Model_Config,
	model_name_buf:   [64]u8,
	model_name_len:   int,
	total_file_bytes: i64,
	mapped_bytes:     i64,

	engram_map:       Mapped_Region,
	matrices_f16_map: Mapped_Region,
	tokenizer_map:    Mapped_Region,

	tok:              bpe.Table,
	embed_off:        u64,
	norm_off:         u64,
	engram:           Engram_F16_Offsets,
	layers:           []Layer_F16_Offsets,
}

@(private = "file")
init_layer_f16_offsets :: proc(is_moe: bool) -> Layer_F16_Offsets {
	lw := Layer_F16_Offsets{
		attn_router_w_off = INVALID_OFFSET,
		attn_router_b_off = INVALID_OFFSET,
		ffn_router_w_off  = INVALID_OFFSET,
		ffn_router_b_off  = INVALID_OFFSET,
		input_ln_off      = INVALID_OFFSET,
		post_attn_ln_off  = INVALID_OFFSET,
		q_proj_off        = INVALID_OFFSET,
		k_proj_off        = INVALID_OFFSET,
		v_proj_off        = INVALID_OFFSET,
		o_proj_off        = INVALID_OFFSET,
		is_moe            = is_moe,
		gate_proj_off     = INVALID_OFFSET,
		up_proj_off       = INVALID_OFFSET,
		down_proj_off     = INVALID_OFFSET,
		moe_router_off    = INVALID_OFFSET,
	}
	for e in 0 ..< MAX_EXPERTS {
		lw.experts[e] = Expert_F16_Offsets{
			gate_off = INVALID_OFFSET,
			up_off   = INVALID_OFFSET,
			down_off = INVALID_OFFSET,
		}
	}
	return lw
}

// open_f16_weights maps engram_f16, matrices_f16, and tokenizer with page-aligned sizes
// for zero-copy Metal wrapping. Returns .Bad_Format if SECTION_MATRICES_F16 is absent.
open_f16_weights :: proc(dir: string, allocator: runtime.Allocator) -> (Mapped_F16_Weights, model.Error) {
	path, perr := filepath.join({dir, "konbu.weights"}, allocator)
	if perr != nil {
		return Mapped_F16_Weights{}, .Memory
	}
	defer delete(path, allocator)

	cpath, cerr := strings.clone_to_cstring(path, allocator)
	if cerr != nil {
		return Mapped_F16_Weights{}, .Memory
	}
	defer delete(cpath, allocator)

	fd := posix.open(cpath, {})
	if fd < 0 {
		return Mapped_F16_Weights{}, .Not_Found
	}
	defer _ = posix.close(fd)

	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || st.st_size < posix.off_t(PAGE_SIZE) {
		return Mapped_F16_Weights{}, .Bad_Format
	}
	file_size := u64(st.st_size)

	hdr_ptr := posix.mmap(nil, uint(PAGE_SIZE), {.READ}, {.PRIVATE}, fd, 0)
	if hdr_ptr == posix.MAP_FAILED || hdr_ptr == nil {
		return Mapped_F16_Weights{}, .Memory
	}
	defer _ = posix.munmap(hdr_ptr, uint(PAGE_SIZE))

	hdr := (^Weights_Header)(hdr_ptr)
	if hdr.magic != WEIGHTS_MAGIC || hdr.version != WEIGHTS_VERSION {
		return Mapped_F16_Weights{}, .Bad_Format
	}
	if cstr_slice(hdr.adapter_name[:]) != ADAPTER_NAME {
		return Mapped_F16_Weights{}, .Wrong_Model
	}
	if !validate_config(hdr.config) || hdr.tensor_count == 0 || hdr.tensor_count > MAX_TENSORS {
		return Mapped_F16_Weights{}, .Bad_Format
	}
	if hdr.sections[SECTION_MATRICES_F16].length == 0 {
		return Mapped_F16_Weights{}, .Bad_Format
	}

	w := Mapped_F16_Weights{
		allocator        = allocator,
		config           = hdr.config,
		model_name_buf   = hdr.model_name,
		total_file_bytes = i64(file_size),
		embed_off        = INVALID_OFFSET,
		norm_off         = INVALID_OFFSET,
		engram = Engram_F16_Offsets{
			table2_off = INVALID_OFFSET,
			table3_off = INVALID_OFFSET,
			table4_off = INVALID_OFFSET,
			value_off  = INVALID_OFFSET,
			query_off  = INVALID_OFFSET,
			key_off    = INVALID_OFFSET,
		},
	}
	w.model_name_len = len(cstr_slice(w.model_name_buf[:]))

	published := false
	defer if !published {
		close_f16_weights(&w)
	}

	ok_map: bool
	w.engram_map, ok_map = mmap_section(fd, hdr.sections[SECTION_ENGRAM_F16], file_size, true)
	if !ok_map {
		return Mapped_F16_Weights{}, .Bad_Format
	}
	w.matrices_f16_map, ok_map = mmap_section(fd, hdr.sections[SECTION_MATRICES_F16], file_size, true)
	if !ok_map || w.matrices_f16_map.ptr == nil {
		return Mapped_F16_Weights{}, .Bad_Format
	}
	w.tokenizer_map, ok_map = mmap_section(fd, hdr.sections[SECTION_TOKENIZER], file_size, false)
	if !ok_map || w.tokenizer_map.ptr == nil {
		return Mapped_F16_Weights{}, .Bad_Format
	}
	w.mapped_bytes = i64(w.engram_map.len + w.matrices_f16_map.len + w.tokenizer_map.len)

	tok_bytes := mem.slice_ptr((^u8)(w.tokenizer_map.ptr), int(w.tokenizer_map.len))
	tok_ok: bool
	w.tok, tok_ok = bpe.open_from_bytes(tok_bytes)
	if !tok_ok || w.tok.hdr.vocab_size != w.config.vocab_size {
		return Mapped_F16_Weights{}, .Bad_Format
	}

	layers, lerr := make([]Layer_F16_Offsets, int(w.config.num_layers), allocator)
	if lerr != nil {
		return Mapped_F16_Weights{}, .Memory
	}
	w.layers = layers
	for i in 0 ..< int(w.config.num_layers) {
		w.layers[i] = init_layer_f16_offsets((w.config.moe_layer_mask & (1 << u32(i))) != 0)
	}

	if w.config.engram_layer >= 0 {
		w.engram.enabled = true
		w.engram.sizes = w.config.engram_sizes
		w.engram.dims = w.config.engram_dims
		w.engram.gate_width = int(w.config.engram_gate_width)
	}

	cfg := w.config
	H := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	S := u64(cfg.num_streams)
	KV := u64(cfg.num_kv_heads * cfg.head_dim)
	EW := u64(cfg.engram_dims[0] + cfg.engram_dims[1] + cfg.engram_dims[2])
	GW := u64(cfg.engram_gate_width)

	for t_idx in 0 ..< int(hdr.tensor_count) {
		td := hdr.tensors[t_idx]
		ok_s: bool
		#partial switch td.kind {
		case .Embed_Tokens:
			if td.numel != u64(cfg.vocab_size) * H || (td.section_mask & SECTION_BIT_MATRICES_F16) == 0 { return Mapped_F16_Weights{}, .Bad_Format }
			w.embed_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
		case .Final_Norm:
			if td.numel != H || (td.section_mask & SECTION_BIT_MATRICES_F16) == 0 { return Mapped_F16_Weights{}, .Bad_Format }
			w.norm_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
		case .Engram_Table2:
			if td.numel != u64(cfg.engram_sizes[0]) * u64(cfg.engram_dims[0]) { return Mapped_F16_Weights{}, .Bad_Format }
			w.engram.table2_off, ok_s = check_f16_offset(w.engram_map, td.f16_offset, td.numel)
		case .Engram_Table3:
			if td.numel != u64(cfg.engram_sizes[1]) * u64(cfg.engram_dims[1]) { return Mapped_F16_Weights{}, .Bad_Format }
			w.engram.table3_off, ok_s = check_f16_offset(w.engram_map, td.f16_offset, td.numel)
		case .Engram_Table4:
			if td.numel != u64(cfg.engram_sizes[2]) * u64(cfg.engram_dims[2]) { return Mapped_F16_Weights{}, .Bad_Format }
			w.engram.table4_off, ok_s = check_f16_offset(w.engram_map, td.f16_offset, td.numel)
		case .Engram_Value:
			if td.numel != H * EW || (td.section_mask & SECTION_BIT_MATRICES_F16) == 0 { return Mapped_F16_Weights{}, .Bad_Format }
			w.engram.value_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
		case .Engram_Query:
			if td.numel != GW * H || (td.section_mask & SECTION_BIT_MATRICES_F16) == 0 { return Mapped_F16_Weights{}, .Bad_Format }
			w.engram.query_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
		case .Engram_Key:
			if td.numel != GW * EW || (td.section_mask & SECTION_BIT_MATRICES_F16) == 0 { return Mapped_F16_Weights{}, .Bad_Format }
			w.engram.key_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
		case:
			if td.layer < 0 || int(td.layer) >= len(w.layers) || (td.section_mask & SECTION_BIT_MATRICES_F16) == 0 {
				return Mapped_F16_Weights{}, .Bad_Format
			}
			lw := &w.layers[td.layer]
			#partial switch td.kind {
			case .Attn_Router_Weight:
				if td.numel != (2 * S) * (S * H) { return Mapped_F16_Weights{}, .Bad_Format }
				lw.attn_router_w_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Attn_Router_Bias:
				if td.numel != 2 * S { return Mapped_F16_Weights{}, .Bad_Format }
				lw.attn_router_b_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Ffn_Router_Weight:
				if td.numel != (2 * S) * (S * H) { return Mapped_F16_Weights{}, .Bad_Format }
				lw.ffn_router_w_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Ffn_Router_Bias:
				if td.numel != 2 * S { return Mapped_F16_Weights{}, .Bad_Format }
				lw.ffn_router_b_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Input_Layernorm:
				if td.numel != H { return Mapped_F16_Weights{}, .Bad_Format }
				lw.input_ln_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Post_Attn_Layernorm:
				if td.numel != H { return Mapped_F16_Weights{}, .Bad_Format }
				lw.post_attn_ln_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Q_Proj:
				if td.numel != H * H { return Mapped_F16_Weights{}, .Bad_Format }
				lw.q_proj_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .K_Proj:
				if td.numel != KV * H { return Mapped_F16_Weights{}, .Bad_Format }
				lw.k_proj_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .V_Proj:
				if td.numel != KV * H { return Mapped_F16_Weights{}, .Bad_Format }
				lw.v_proj_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .O_Proj:
				if td.numel != H * H { return Mapped_F16_Weights{}, .Bad_Format }
				lw.o_proj_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Dense_Gate_Proj:
				if td.numel != I * H { return Mapped_F16_Weights{}, .Bad_Format }
				lw.gate_proj_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Dense_Up_Proj:
				if td.numel != I * H { return Mapped_F16_Weights{}, .Bad_Format }
				lw.up_proj_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Dense_Down_Proj:
				if td.numel != H * I { return Mapped_F16_Weights{}, .Bad_Format }
				lw.down_proj_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Moe_Router_Weight:
				if td.numel != u64(cfg.num_experts) * H { return Mapped_F16_Weights{}, .Bad_Format }
				lw.moe_router_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Expert_Gate_Proj:
				if td.expert < 0 || u32(td.expert) >= cfg.num_experts || td.numel != I * H { return Mapped_F16_Weights{}, .Bad_Format }
				lw.experts[td.expert].gate_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Expert_Up_Proj:
				if td.expert < 0 || u32(td.expert) >= cfg.num_experts || td.numel != I * H { return Mapped_F16_Weights{}, .Bad_Format }
				lw.experts[td.expert].up_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case .Expert_Down_Proj:
				if td.expert < 0 || u32(td.expert) >= cfg.num_experts || td.numel != H * I { return Mapped_F16_Weights{}, .Bad_Format }
				lw.experts[td.expert].down_off, ok_s = check_f16_offset(w.matrices_f16_map, td.f16_offset, td.numel)
			case:
				return Mapped_F16_Weights{}, .Bad_Format
			}
		}
		if !ok_s {
			return Mapped_F16_Weights{}, .Bad_Format
		}
	}

	if w.embed_off == INVALID_OFFSET || w.norm_off == INVALID_OFFSET {
		return Mapped_F16_Weights{}, .Bad_Format
	}
	if w.engram.enabled {
		if w.engram.table2_off == INVALID_OFFSET || w.engram.table3_off == INVALID_OFFSET || w.engram.table4_off == INVALID_OFFSET ||
		   w.engram.value_off == INVALID_OFFSET || w.engram.query_off == INVALID_OFFSET || w.engram.key_off == INVALID_OFFSET {
			return Mapped_F16_Weights{}, .Bad_Format
		}
	}
	for lw in w.layers {
		if lw.attn_router_w_off == INVALID_OFFSET || lw.attn_router_b_off == INVALID_OFFSET ||
		   lw.ffn_router_w_off == INVALID_OFFSET || lw.ffn_router_b_off == INVALID_OFFSET ||
		   lw.input_ln_off == INVALID_OFFSET || lw.post_attn_ln_off == INVALID_OFFSET ||
		   lw.q_proj_off == INVALID_OFFSET || lw.k_proj_off == INVALID_OFFSET ||
		   lw.v_proj_off == INVALID_OFFSET || lw.o_proj_off == INVALID_OFFSET {
			return Mapped_F16_Weights{}, .Bad_Format
		}
		if lw.is_moe {
			if lw.moe_router_off == INVALID_OFFSET {
				return Mapped_F16_Weights{}, .Bad_Format
			}
			for e in 0 ..< int(cfg.num_experts) {
				if lw.experts[e].gate_off == INVALID_OFFSET || lw.experts[e].up_off == INVALID_OFFSET || lw.experts[e].down_off == INVALID_OFFSET {
					return Mapped_F16_Weights{}, .Bad_Format
				}
			}
		} else {
			if lw.gate_proj_off == INVALID_OFFSET || lw.up_proj_off == INVALID_OFFSET || lw.down_proj_off == INVALID_OFFSET {
				return Mapped_F16_Weights{}, .Bad_Format
			}
		}
	}

	published = true
	return w, .None
}

close_f16_weights :: proc(w: ^Mapped_F16_Weights) {
	if w.layers != nil {
		delete(w.layers, w.allocator)
		w.layers = nil
	}
	unmap_region(&w.engram_map)
	unmap_region(&w.matrices_f16_map)
	unmap_region(&w.tokenizer_map)
}

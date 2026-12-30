package zenz

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"

import "konbu:model"
import "konbu:model/bpe"

WEIGHTS_MAGIC :: [8]u8{'K', 'N', 'B', 'W', 'G', 'H', 'T', '1'}
WEIGHTS_VERSION :: u32(1)
ADAPTER_NAME :: "zenz-hc4"
PAGE_SIZE :: u64(16384)
MAX_TENSORS :: 256
MAX_LAYERS :: 16
MAX_EXPERTS :: 8

SECTION_ENGRAM_F16 :: 0
SECTION_MATRICES_F16 :: 1
SECTION_MATRICES_F32 :: 2
SECTION_TOKENIZER :: 3
NUM_SECTIONS :: 4

SECTION_BIT_ENGRAM_F16 :: u8(1 << SECTION_ENGRAM_F16)
SECTION_BIT_MATRICES_F16 :: u8(1 << SECTION_MATRICES_F16)
SECTION_BIT_MATRICES_F32 :: u8(1 << SECTION_MATRICES_F32)

Tensor_Kind :: enum u8 {
	Invalid = 0,
	Embed_Tokens,
	Final_Norm,
	Engram_Table2,
	Engram_Table3,
	Engram_Table4,
	Engram_Value,
	Engram_Query,
	Engram_Key,
	Attn_Router_Weight,
	Attn_Router_Bias,
	Ffn_Router_Weight,
	Ffn_Router_Bias,
	Input_Layernorm,
	Post_Attn_Layernorm,
	Q_Proj,
	K_Proj,
	V_Proj,
	O_Proj,
	Dense_Gate_Proj,
	Dense_Up_Proj,
	Dense_Down_Proj,
	Moe_Router_Weight,
	Expert_Gate_Proj,
	Expert_Up_Proj,
	Expert_Down_Proj,
}

Model_Config :: struct #packed {
	vocab_size:        u32,
	hidden_size:       u32,
	intermediate_size: u32,
	num_layers:        u32,
	num_heads:         u32,
	num_kv_heads:      u32,
	head_dim:          u32,
	num_streams:       u32,
	max_seq:           u32,
	num_experts:       u32,
	moe_layer_mask:    u32, // bit i set if layer i is MoE
	engram_layer:      i32, // layer index with engram (-1 if none)
	engram_sizes:      [3]u32,
	engram_dims:       [3]u32,
	engram_gate_width: u32,
	rms_eps:           f32,
	rope_base:         f32,
}

default_zenz_config :: proc() -> Model_Config {
	return Model_Config{
		vocab_size        = 6000,
		hidden_size       = 256,
		intermediate_size = 512,
		num_layers        = 8,
		num_heads         = 8,
		num_kv_heads      = 2,
		head_dim          = 32,
		num_streams       = 4,
		max_seq           = 256,
		num_experts       = 8,
		moe_layer_mask    = (1 << 3) | (1 << 5) | (1 << 7),
		engram_layer      = 1,
		engram_sizes      = {131072, 524288, 262144},
		engram_dims       = {32, 16, 16},
		engram_gate_width = 32,
		rms_eps           = 1e-6,
		rope_base         = 10000.0,
	}
}

Section_Desc :: struct #packed {
	offset: u64,
	length: u64,
	flags:  u64,
}

Tensor_Desc :: struct #packed {
	layer:        i16, // -1 for global tensors
	kind:         Tensor_Kind,
	expert:       i8, // -1 if not an expert tensor
	section_mask: u8,
	_pad:         [3]u8,
	numel:        u64,
	f32_offset:   u64, // byte offset within SECTION_MATRICES_F32
	f16_offset:   u64, // byte offset within SECTION_ENGRAM_F16 or SECTION_MATRICES_F16
}

Weights_Header :: struct #packed {
	magic:         [8]u8,
	version:       u32,
	tensor_count:  u32,
	adapter_name:  [32]u8,
	model_name:    [64]u8,
	source_sha256: [32]u8,
	config:        Model_Config,
	sections:      [NUM_SECTIONS]Section_Desc,
	tensors:       [MAX_TENSORS]Tensor_Desc,
}

#assert(size_of(Weights_Header) <= int(PAGE_SIZE))

Engram_Weights :: struct {
	enabled:    bool,
	sizes:      [3]u32,
	dims:       [3]u32,
	gate_width: int,
	table2:     []f16,
	table3:     []f16,
	table4:     []f16,
	value:      []f32,
	query:      []f32,
	key:        []f32,
}

Expert_Weights :: struct {
	gate_proj: []f32,
	up_proj:   []f32,
	down_proj: []f32,
}

Layer_Weights :: struct {
	attn_router_w: []f32,
	attn_router_b: []f32,
	ffn_router_w:  []f32,
	ffn_router_b:  []f32,
	input_ln:      []f32,
	post_attn_ln:  []f32,
	q_proj:        []f32,
	k_proj:        []f32,
	v_proj:        []f32,
	o_proj:        []f32,
	is_moe:        bool,
	gate_proj:     []f32,
	up_proj:       []f32,
	down_proj:     []f32,
	moe_router:    []f32,
	experts:       [MAX_EXPERTS]Expert_Weights,
}

Mapped_Region :: struct {
	ptr: rawptr,
	len: uint,
}

Mapped_Weights :: struct {
	allocator:        runtime.Allocator,
	config:           Model_Config,
	model_name_buf:   [64]u8,
	model_name_len:   int,
	total_file_bytes: i64,
	mapped_bytes:     i64,

	// CPU path maps only these 3 sections (zero copy; matrices_f16 is not mapped).
	engram_map:       Mapped_Region,
	matrices_f32_map: Mapped_Region,
	tokenizer_map:    Mapped_Region,

	tok:              bpe.Table,
	embed_tokens:     []f32,
	norm_weight:      []f32,
	engram:           Engram_Weights,
	layers:           []Layer_Weights,
}

@(private)
align_up :: proc(v: u64, align: u64) -> u64 {
	return (v + align - 1) & ~(align - 1)
}

@(private)
cstr_slice :: proc(buf: []u8) -> string {
	n := 0
	for n < len(buf) && buf[n] != 0 {
		n += 1
	}
	return string(buf[:n])
}

@(private)
mmap_section :: proc(fd: posix.FD, sec: Section_Desc, file_size: u64, page_align_len := false) -> (Mapped_Region, bool) {
	if sec.length == 0 {
		return Mapped_Region{}, true
	}
	if sec.offset % PAGE_SIZE != 0 || sec.offset > file_size || sec.length > file_size - sec.offset {
		return Mapped_Region{}, false
	}
	map_len := sec.length
	if page_align_len {
		if sec.length > max(u64) - PAGE_SIZE + 1 {
			return Mapped_Region{}, false
		}
		map_len = align_up(sec.length, PAGE_SIZE)
		if map_len > file_size - sec.offset {
			return Mapped_Region{}, false
		}
	}
	ptr := posix.mmap(nil, uint(map_len), {.READ}, {.PRIVATE}, fd, posix.off_t(sec.offset))
	if ptr == posix.MAP_FAILED || ptr == nil {
		return Mapped_Region{}, false
	}
	return Mapped_Region{ptr = ptr, len = uint(map_len)}, true
}

@(private)
unmap_region :: proc(r: ^Mapped_Region) {
	if r.ptr != nil && r.len > 0 {
		_ = posix.munmap(r.ptr, r.len)
	}
	r.ptr = nil
	r.len = 0
}

@(private)
slice_f32_checked :: proc(r: Mapped_Region, byte_off: u64, numel: u64) -> ([]f32, bool) {
	if r.ptr == nil || byte_off % 4 != 0 {
		return nil, false
	}
	if byte_off > u64(r.len) || numel > (u64(r.len) - byte_off) / 4 {
		return nil, false
	}
	base := uintptr(r.ptr) + uintptr(byte_off)
	return mem.slice_ptr((^f32)(base), int(numel)), true
}

@(private)
slice_f16_checked :: proc(r: Mapped_Region, byte_off: u64, numel: u64) -> ([]f16, bool) {
	if r.ptr == nil || byte_off % 2 != 0 {
		return nil, false
	}
	if byte_off > u64(r.len) || numel > (u64(r.len) - byte_off) / 2 {
		return nil, false
	}
	base := uintptr(r.ptr) + uintptr(byte_off)
	return mem.slice_ptr((^f16)(base), int(numel)), true
}

@(private)
check_f16_offset :: proc(r: Mapped_Region, byte_off: u64, numel: u64) -> (u64, bool) {
	if r.ptr == nil || byte_off % 2 != 0 {
		return 0, false
	}
	if byte_off > u64(r.len) || numel > (u64(r.len) - byte_off) / 2 {
		return 0, false
	}
	return byte_off, true
}

@(private)
validate_config :: proc(c: Model_Config) -> bool {
	if c.vocab_size == 0 || c.hidden_size == 0 || c.intermediate_size == 0 {
		return false
	}
	if c.num_layers == 0 || c.num_layers > MAX_LAYERS {
		return false
	}
	if c.num_heads == 0 || c.num_kv_heads == 0 || c.head_dim == 0 || c.head_dim % 2 != 0 {
		return false
	}
	if c.num_heads % c.num_kv_heads != 0 || c.num_heads * c.head_dim != c.hidden_size {
		return false
	}
	if c.num_streams == 0 || c.num_streams > 8 || c.max_seq == 0 || c.max_seq > 1024 {
		return false
	}
	if c.moe_layer_mask != 0 && (c.num_experts == 0 || c.num_experts > MAX_EXPERTS) {
		return false
	}
	if c.engram_layer >= 0 {
		if u32(c.engram_layer) >= c.num_layers || c.engram_gate_width == 0 {
			return false
		}
		for i in 0 ..< 3 {
			sz := c.engram_sizes[i]
			if sz == 0 || (sz & (sz - 1)) != 0 || c.engram_dims[i] == 0 {
				return false
			}
		}
	}
	return true
}

// open_weights mmaps the CPU-used sections of <dir>/konbu.weights without copying weights.
open_weights :: proc(dir: string, allocator: runtime.Allocator) -> (Mapped_Weights, model.Error) {
	path, perr := filepath.join({dir, "konbu.weights"}, allocator)
	if perr != nil {
		return Mapped_Weights{}, .Memory
	}
	defer delete(path, allocator)

	cpath, cerr := strings.clone_to_cstring(path, allocator)
	if cerr != nil {
		return Mapped_Weights{}, .Memory
	}
	defer delete(cpath, allocator)

	fd := posix.open(cpath, {})
	if fd < 0 {
		return Mapped_Weights{}, .Not_Found
	}
	defer _ = posix.close(fd)

	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || st.st_size < posix.off_t(PAGE_SIZE) {
		return Mapped_Weights{}, .Bad_Format
	}
	file_size := u64(st.st_size)

	// Map only the header page to validate metadata.
	hdr_ptr := posix.mmap(nil, uint(PAGE_SIZE), {.READ}, {.PRIVATE}, fd, 0)
	if hdr_ptr == posix.MAP_FAILED || hdr_ptr == nil {
		return Mapped_Weights{}, .Memory
	}
	defer _ = posix.munmap(hdr_ptr, uint(PAGE_SIZE))

	hdr := (^Weights_Header)(hdr_ptr)
	if hdr.magic != WEIGHTS_MAGIC || hdr.version != WEIGHTS_VERSION {
		return Mapped_Weights{}, .Bad_Format
	}
	if cstr_slice(hdr.adapter_name[:]) != ADAPTER_NAME {
		return Mapped_Weights{}, .Wrong_Model
	}
	if !validate_config(hdr.config) || hdr.tensor_count == 0 || hdr.tensor_count > MAX_TENSORS {
		return Mapped_Weights{}, .Bad_Format
	}

	w := Mapped_Weights{
		allocator        = allocator,
		config           = hdr.config,
		model_name_buf   = hdr.model_name,
		total_file_bytes = i64(file_size),
	}
	w.model_name_len = len(cstr_slice(w.model_name_buf[:]))

	published := false
	defer if !published {
		close_weights(&w)
	}

	ok_map: bool
	w.engram_map, ok_map = mmap_section(fd, hdr.sections[SECTION_ENGRAM_F16], file_size)
	if !ok_map {
		return Mapped_Weights{}, .Bad_Format
	}
	w.matrices_f32_map, ok_map = mmap_section(fd, hdr.sections[SECTION_MATRICES_F32], file_size)
	if !ok_map || w.matrices_f32_map.ptr == nil {
		return Mapped_Weights{}, .Bad_Format
	}
	w.tokenizer_map, ok_map = mmap_section(fd, hdr.sections[SECTION_TOKENIZER], file_size)
	if !ok_map || w.tokenizer_map.ptr == nil {
		return Mapped_Weights{}, .Bad_Format
	}
	w.mapped_bytes = i64(w.engram_map.len + w.matrices_f32_map.len + w.tokenizer_map.len)

	tok_bytes := mem.slice_ptr((^u8)(w.tokenizer_map.ptr), int(w.tokenizer_map.len))
	tok_ok: bool
	w.tok, tok_ok = bpe.open_from_bytes(tok_bytes)
	if !tok_ok || w.tok.hdr.vocab_size != w.config.vocab_size {
		return Mapped_Weights{}, .Bad_Format
	}

	layers, lerr := make([]Layer_Weights, int(w.config.num_layers), allocator)
	if lerr != nil {
		return Mapped_Weights{}, .Memory
	}
	w.layers = layers
	for i in 0 ..< int(w.config.num_layers) {
		w.layers[i].is_moe = (w.config.moe_layer_mask & (1 << u32(i))) != 0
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
			if td.numel != u64(cfg.vocab_size) * H { return Mapped_Weights{}, .Bad_Format }
			w.embed_tokens, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
		case .Final_Norm:
			if td.numel != H { return Mapped_Weights{}, .Bad_Format }
			w.norm_weight, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
		case .Engram_Table2:
			if td.numel != u64(cfg.engram_sizes[0]) * u64(cfg.engram_dims[0]) { return Mapped_Weights{}, .Bad_Format }
			w.engram.table2, ok_s = slice_f16_checked(w.engram_map, td.f16_offset, td.numel)
		case .Engram_Table3:
			if td.numel != u64(cfg.engram_sizes[1]) * u64(cfg.engram_dims[1]) { return Mapped_Weights{}, .Bad_Format }
			w.engram.table3, ok_s = slice_f16_checked(w.engram_map, td.f16_offset, td.numel)
		case .Engram_Table4:
			if td.numel != u64(cfg.engram_sizes[2]) * u64(cfg.engram_dims[2]) { return Mapped_Weights{}, .Bad_Format }
			w.engram.table4, ok_s = slice_f16_checked(w.engram_map, td.f16_offset, td.numel)
		case .Engram_Value:
			if td.numel != H * EW { return Mapped_Weights{}, .Bad_Format }
			w.engram.value, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
		case .Engram_Query:
			if td.numel != GW * H { return Mapped_Weights{}, .Bad_Format }
			w.engram.query, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
		case .Engram_Key:
			if td.numel != GW * EW { return Mapped_Weights{}, .Bad_Format }
			w.engram.key, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
		case:
			if td.layer < 0 || int(td.layer) >= len(w.layers) {
				return Mapped_Weights{}, .Bad_Format
			}
			lw := &w.layers[td.layer]
			#partial switch td.kind {
			case .Attn_Router_Weight:
				if td.numel != (2 * S) * (S * H) { return Mapped_Weights{}, .Bad_Format }
				lw.attn_router_w, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Attn_Router_Bias:
				if td.numel != 2 * S { return Mapped_Weights{}, .Bad_Format }
				lw.attn_router_b, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Ffn_Router_Weight:
				if td.numel != (2 * S) * (S * H) { return Mapped_Weights{}, .Bad_Format }
				lw.ffn_router_w, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Ffn_Router_Bias:
				if td.numel != 2 * S { return Mapped_Weights{}, .Bad_Format }
				lw.ffn_router_b, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Input_Layernorm:
				if td.numel != H { return Mapped_Weights{}, .Bad_Format }
				lw.input_ln, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Post_Attn_Layernorm:
				if td.numel != H { return Mapped_Weights{}, .Bad_Format }
				lw.post_attn_ln, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Q_Proj:
				if td.numel != H * H { return Mapped_Weights{}, .Bad_Format }
				lw.q_proj, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .K_Proj:
				if td.numel != KV * H { return Mapped_Weights{}, .Bad_Format }
				lw.k_proj, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .V_Proj:
				if td.numel != KV * H { return Mapped_Weights{}, .Bad_Format }
				lw.v_proj, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .O_Proj:
				if td.numel != H * H { return Mapped_Weights{}, .Bad_Format }
				lw.o_proj, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Dense_Gate_Proj:
				if td.numel != I * H { return Mapped_Weights{}, .Bad_Format }
				lw.gate_proj, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Dense_Up_Proj:
				if td.numel != I * H { return Mapped_Weights{}, .Bad_Format }
				lw.up_proj, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Dense_Down_Proj:
				if td.numel != H * I { return Mapped_Weights{}, .Bad_Format }
				lw.down_proj, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Moe_Router_Weight:
				if td.numel != u64(cfg.num_experts) * H { return Mapped_Weights{}, .Bad_Format }
				lw.moe_router, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Expert_Gate_Proj:
				if td.expert < 0 || u32(td.expert) >= cfg.num_experts || td.numel != I * H { return Mapped_Weights{}, .Bad_Format }
				lw.experts[td.expert].gate_proj, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Expert_Up_Proj:
				if td.expert < 0 || u32(td.expert) >= cfg.num_experts || td.numel != I * H { return Mapped_Weights{}, .Bad_Format }
				lw.experts[td.expert].up_proj, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case .Expert_Down_Proj:
				if td.expert < 0 || u32(td.expert) >= cfg.num_experts || td.numel != H * I { return Mapped_Weights{}, .Bad_Format }
				lw.experts[td.expert].down_proj, ok_s = slice_f32_checked(w.matrices_f32_map, td.f32_offset, td.numel)
			case:
				return Mapped_Weights{}, .Bad_Format
			}
		}
		if !ok_s {
			return Mapped_Weights{}, .Bad_Format
		}
	}

	// Verify all required tensors were bound.
	if w.embed_tokens == nil || w.norm_weight == nil {
		return Mapped_Weights{}, .Bad_Format
	}
	if w.engram.enabled {
		if w.engram.table2 == nil || w.engram.table3 == nil || w.engram.table4 == nil ||
		   w.engram.value == nil || w.engram.query == nil || w.engram.key == nil {
			return Mapped_Weights{}, .Bad_Format
		}
	}
	for lw in w.layers {
		if lw.attn_router_w == nil || lw.attn_router_b == nil ||
		   lw.ffn_router_w == nil || lw.ffn_router_b == nil ||
		   lw.input_ln == nil || lw.post_attn_ln == nil ||
		   lw.q_proj == nil || lw.k_proj == nil || lw.v_proj == nil || lw.o_proj == nil {
			return Mapped_Weights{}, .Bad_Format
		}
		if lw.is_moe {
			if lw.moe_router == nil {
				return Mapped_Weights{}, .Bad_Format
			}
			for e in 0 ..< int(cfg.num_experts) {
				if lw.experts[e].gate_proj == nil || lw.experts[e].up_proj == nil || lw.experts[e].down_proj == nil {
					return Mapped_Weights{}, .Bad_Format
				}
			}
		} else {
			if lw.gate_proj == nil || lw.up_proj == nil || lw.down_proj == nil {
				return Mapped_Weights{}, .Bad_Format
			}
		}
	}

	published = true
	return w, .None
}

close_weights :: proc(w: ^Mapped_Weights) {
	if w.layers != nil {
		delete(w.layers, w.allocator)
		w.layers = nil
	}
	unmap_region(&w.engram_map)
	unmap_region(&w.matrices_f32_map)
	unmap_region(&w.tokenizer_map)
}

// bf16_to_f32_checked converts a BF16 bit pattern to exact f32, rejecting NaN/Inf.
bf16_to_f32_checked :: proc(bits: u16) -> (f32, bool) {
	if (bits & 0x7F80) == 0x7F80 {
		return 0, false
	}
	return transmute(f32)(u32(bits) << 16), true
}

// f32_to_f16_checked converts f32 to f16, failing if |v| > 65504.0 (or non-finite).
// Reports whether rounding occurred (f32(h) != v).
f32_to_f16_checked :: proc(v: f32) -> (h: f16, rounded: bool, ok: bool) {
	if math.is_nan(v) || math.is_inf(v, 0) || math.abs(v) > 65504.0 {
		return 0, false, false
	}
	h = f16(v)
	return h, f32(h) != v, true
}

Convert_Stats :: struct {
	rounded_engram:   u64,
	rounded_matrices: u64,
	total_tensors:    int,
	file_bytes:       u64,
}

@(private)
Raw_Tensor_Spec :: struct {
	name:      string,
	kind:      Tensor_Kind,
	layer:     i16,
	expert:    i8,
	is_engram: bool,
	numel:     u64,
}

@(private)
build_tensor_specs :: proc(cfg: Model_Config, allocator: runtime.Allocator) -> ([dynamic]Raw_Tensor_Spec, bool) {
	specs := make([dynamic]Raw_Tensor_Spec, 0, 192, allocator)
	H := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	S := u64(cfg.num_streams)
	KV := u64(cfg.num_kv_heads * cfg.head_dim)
	EW := u64(cfg.engram_dims[0] + cfg.engram_dims[1] + cfg.engram_dims[2])
	GW := u64(cfg.engram_gate_width)

	add :: proc(specs: ^[dynamic]Raw_Tensor_Spec, name: string, kind: Tensor_Kind, layer: i16, expert: i8, is_engram: bool, numel: u64) {
		append(specs, Raw_Tensor_Spec{name = name, kind = kind, layer = layer, expert = expert, is_engram = is_engram, numel = numel})
	}

	add(&specs, strings.clone("embed_tokens.weight", allocator), .Embed_Tokens, -1, -1, false, u64(cfg.vocab_size) * H)
	add(&specs, strings.clone("norm.weight", allocator), .Final_Norm, -1, -1, false, H)
	if cfg.engram_layer >= 0 {
		add(&specs, strings.clone("engram.table2", allocator), .Engram_Table2, -1, -1, true, u64(cfg.engram_sizes[0]) * u64(cfg.engram_dims[0]))
		add(&specs, strings.clone("engram.table3", allocator), .Engram_Table3, -1, -1, true, u64(cfg.engram_sizes[1]) * u64(cfg.engram_dims[1]))
		add(&specs, strings.clone("engram.table4", allocator), .Engram_Table4, -1, -1, true, u64(cfg.engram_sizes[2]) * u64(cfg.engram_dims[2]))
		add(&specs, strings.clone("engram.value", allocator), .Engram_Value, -1, -1, false, H * EW)
		add(&specs, strings.clone("engram.query", allocator), .Engram_Query, -1, -1, false, GW * H)
		add(&specs, strings.clone("engram.key", allocator), .Engram_Key, -1, -1, false, GW * EW)
	}
	for l in 0 ..< int(cfg.num_layers) {
		li := i16(l)
		add(&specs, fmt.aprintf("layers.%d.attn.router.weight", l, allocator = allocator), .Attn_Router_Weight, li, -1, false, (2 * S) * (S * H))
		add(&specs, fmt.aprintf("layers.%d.attn.router.bias", l, allocator = allocator), .Attn_Router_Bias, li, -1, false, 2 * S)
		add(&specs, fmt.aprintf("layers.%d.ffn.router.weight", l, allocator = allocator), .Ffn_Router_Weight, li, -1, false, (2 * S) * (S * H))
		add(&specs, fmt.aprintf("layers.%d.ffn.router.bias", l, allocator = allocator), .Ffn_Router_Bias, li, -1, false, 2 * S)
		add(&specs, fmt.aprintf("layers.%d.input_layernorm.weight", l, allocator = allocator), .Input_Layernorm, li, -1, false, H)
		add(&specs, fmt.aprintf("layers.%d.post_attention_layernorm.weight", l, allocator = allocator), .Post_Attn_Layernorm, li, -1, false, H)
		add(&specs, fmt.aprintf("layers.%d.self_attn.q_proj.weight", l, allocator = allocator), .Q_Proj, li, -1, false, H * H)
		add(&specs, fmt.aprintf("layers.%d.self_attn.k_proj.weight", l, allocator = allocator), .K_Proj, li, -1, false, KV * H)
		add(&specs, fmt.aprintf("layers.%d.self_attn.v_proj.weight", l, allocator = allocator), .V_Proj, li, -1, false, KV * H)
		add(&specs, fmt.aprintf("layers.%d.self_attn.o_proj.weight", l, allocator = allocator), .O_Proj, li, -1, false, H * H)
		is_moe := (cfg.moe_layer_mask & (1 << u32(l))) != 0
		if is_moe {
			add(&specs, fmt.aprintf("layers.%d.mlp.router.weight", l, allocator = allocator), .Moe_Router_Weight, li, -1, false, u64(cfg.num_experts) * H)
			for e in 0 ..< int(cfg.num_experts) {
				ei := i8(e)
				add(&specs, fmt.aprintf("layers.%d.mlp.experts.%d.gate_proj.weight", l, e, allocator = allocator), .Expert_Gate_Proj, li, ei, false, I * H)
				add(&specs, fmt.aprintf("layers.%d.mlp.experts.%d.up_proj.weight", l, e, allocator = allocator), .Expert_Up_Proj, li, ei, false, I * H)
				add(&specs, fmt.aprintf("layers.%d.mlp.experts.%d.down_proj.weight", l, e, allocator = allocator), .Expert_Down_Proj, li, ei, false, H * I)
			}
		} else {
			add(&specs, fmt.aprintf("layers.%d.mlp.gate_proj.weight", l, allocator = allocator), .Dense_Gate_Proj, li, -1, false, I * H)
			add(&specs, fmt.aprintf("layers.%d.mlp.up_proj.weight", l, allocator = allocator), .Dense_Up_Proj, li, -1, false, I * H)
			add(&specs, fmt.aprintf("layers.%d.mlp.down_proj.weight", l, allocator = allocator), .Dense_Down_Proj, li, -1, false, H * I)
		}
	}
	return specs, len(specs) <= MAX_TENSORS
}

@(private)
destroy_tensor_specs :: proc(specs: ^[dynamic]Raw_Tensor_Spec, allocator: runtime.Allocator) {
	for s in specs {
		delete(s.name, allocator)
	}
	delete(specs^)
}

@(private = "file")
write_all_fd :: proc(fd: posix.FD, data: []u8) -> bool {
	rem := data
	for len(rem) > 0 {
		n := posix.write(fd, raw_data(rem), uint(len(rem)))
		if n <= 0 {
			return false
		}
		rem = rem[int(n):]
	}
	return true
}

@(private = "file")
write_zero_pad :: proc(fd: posix.FD, pad_bytes: u64) -> bool {
	if pad_bytes == 0 {
		return true
	}
	zeros: [4096]u8
	rem := pad_bytes
	for rem > 0 {
		chunk := min(rem, u64(len(zeros)))
		if !write_all_fd(fd, zeros[:int(chunk)]) {
			return false
		}
		rem -= chunk
	}
	return true
}

// convert_safetensors converts HuggingFace safetensors + compiled tokenizer bytes into
// a page-aligned konbu.weights file (design 4.3).
// Writes to out_path directly (callers should pass a temp path and rename atomically).
convert_safetensors :: proc(
	safetensors_path: string,
	tok_blob: []u8,
	cfg: Model_Config,
	model_name: string,
	source_sha256: [32]u8,
	out_path: string,
	include_f16_matrices := true,
	allocator := context.allocator,
) -> (stats: Convert_Stats, err_msg: string, ok: bool) {
	if !validate_config(cfg) {
		return {}, fmt.aprintf("invalid zenz model config", allocator = allocator), false
	}

	sf_data, rerr := os.read_entire_file_from_path(safetensors_path, allocator)
	if rerr != nil {
		return {}, fmt.aprintf("cannot read safetensors: %v", rerr, allocator = allocator), false
	}
	defer delete(sf_data, allocator)

	if len(sf_data) < 8 {
		return {}, fmt.aprintf("truncated safetensors header length", allocator = allocator), false
	}
	hdr_len := (^u64)(raw_data(sf_data))^
	if hdr_len == 0 || 8 + hdr_len > u64(len(sf_data)) {
		return {}, fmt.aprintf("invalid safetensors header length %d", hdr_len, allocator = allocator), false
	}
	data_base := sf_data[8 + hdr_len:]

	jval, jerr := json.parse(sf_data[8 : 8 + hdr_len], .JSON, true, allocator)
	if jerr != .None {
		return {}, fmt.aprintf("invalid safetensors JSON header: %v", jerr, allocator = allocator), false
	}
	defer json.destroy_value(jval, allocator)

	jobj, is_obj := jval.(json.Object)
	if !is_obj {
		return {}, fmt.aprintf("safetensors header is not JSON object", allocator = allocator), false
	}

	specs, specs_ok := build_tensor_specs(cfg, allocator)
	defer destroy_tensor_specs(&specs, allocator)
	if !specs_ok {
		return {}, fmt.aprintf("too many tensors for header (%d > %d)", len(specs), MAX_TENSORS, allocator = allocator), false
	}

	Sf_Entry :: struct {
		dtype:  string, // "BF16" or "F32"
		start:  u64,
		end:    u64,
	}
	entries := make([]Sf_Entry, len(specs), allocator)
	defer delete(entries, allocator)

	// Locate every required tensor in safetensors and compute section layouts.
	engram_cursor := u64(0)
	f16_cursor := u64(0)
	f32_cursor := u64(0)

	hdr_buf, herr := make([]u8, int(PAGE_SIZE), allocator)
	if herr != nil {
		return {}, fmt.aprintf("out of memory for header", allocator = allocator), false
	}
	defer delete(hdr_buf, allocator)

	hdr := (^Weights_Header)(raw_data(hdr_buf))
	hdr.magic = WEIGHTS_MAGIC
	hdr.version = WEIGHTS_VERSION
	hdr.tensor_count = u32(len(specs))
	copy(hdr.adapter_name[:], ADAPTER_NAME)
	copy(hdr.model_name[:min(len(model_name), 63)], model_name)
	hdr.source_sha256 = source_sha256
	hdr.config = cfg

	for sp, idx in specs {
		tv, found := jobj[sp.name]
		if !found {
			return {}, fmt.aprintf("missing tensor %q in safetensors", sp.name, allocator = allocator), false
		}
		tobj, is_tobj := tv.(json.Object)
		if !is_tobj {
			return {}, fmt.aprintf("malformed tensor entry %q", sp.name, allocator = allocator), false
		}
		dt_val, ok_dt := tobj["dtype"]
		dt_str, is_str := dt_val.(json.String)
		if !ok_dt || !is_str || (dt_str != "BF16" && dt_str != "F32") {
			return {}, fmt.aprintf("unsupported dtype %q for tensor %q", dt_str, sp.name, allocator = allocator), false
		}
		offs_val, ok_offs := tobj["data_offsets"]
		offs_arr, is_arr := offs_val.(json.Array)
		if !ok_offs || !is_arr || len(offs_arr) != 2 {
			return {}, fmt.aprintf("missing data_offsets for tensor %q", sp.name, allocator = allocator), false
		}
		s_int, ok_s := offs_arr[0].(json.Integer)
		e_int, ok_e := offs_arr[1].(json.Integer)
		if !ok_s || !ok_e || s_int < 0 || e_int < s_int || u64(e_int) > u64(len(data_base)) {
			return {}, fmt.aprintf("invalid data_offsets for tensor %q", sp.name, allocator = allocator), false
		}
		elem_bytes := u64(2) if dt_str == "BF16" else u64(4)
		if u64(e_int - s_int) != sp.numel * elem_bytes {
			return {}, fmt.aprintf("size mismatch for tensor %q: got %d bytes, want %d", sp.name, e_int - s_int, sp.numel * elem_bytes, allocator = allocator), false
		}
		entries[idx] = Sf_Entry{dtype = dt_str, start = u64(s_int), end = u64(e_int)}

		td := Tensor_Desc{
			layer  = sp.layer,
			kind   = sp.kind,
			expert = sp.expert,
			numel  = sp.numel,
		}
		if sp.is_engram {
			engram_cursor = align_up(engram_cursor, 64)
			td.section_mask = SECTION_BIT_ENGRAM_F16
			td.f16_offset = engram_cursor
			engram_cursor += sp.numel * 2
		} else {
			f32_cursor = align_up(f32_cursor, 64)
			td.section_mask = SECTION_BIT_MATRICES_F32
			td.f32_offset = f32_cursor
			f32_cursor += sp.numel * 4
			if include_f16_matrices {
				f16_cursor = align_up(f16_cursor, 64)
				td.section_mask |= SECTION_BIT_MATRICES_F16
				td.f16_offset = f16_cursor
				f16_cursor += sp.numel * 2
			}
		}
		hdr.tensors[idx] = td
	}

	// Compute page-aligned offsets for all 4 sections.
	cur_off := PAGE_SIZE
	if engram_cursor > 0 {
		hdr.sections[SECTION_ENGRAM_F16] = Section_Desc{offset = cur_off, length = engram_cursor}
		cur_off = align_up(cur_off + engram_cursor, PAGE_SIZE)
	}
	if include_f16_matrices && f16_cursor > 0 {
		hdr.sections[SECTION_MATRICES_F16] = Section_Desc{offset = cur_off, length = f16_cursor}
		cur_off = align_up(cur_off + f16_cursor, PAGE_SIZE)
	}
	hdr.sections[SECTION_MATRICES_F32] = Section_Desc{offset = cur_off, length = f32_cursor}
	cur_off = align_up(cur_off + f32_cursor, PAGE_SIZE)
	hdr.sections[SECTION_TOKENIZER] = Section_Desc{offset = cur_off, length = u64(len(tok_blob))}
	total_file_size := align_up(cur_off + u64(len(tok_blob)), PAGE_SIZE)

	// Allocate section buffers and convert weights.
	engram_buf: []u8
	if engram_cursor > 0 {
		err: runtime.Allocator_Error
		engram_buf, err = make([]u8, int(engram_cursor), allocator)
		if err != nil {
			return {}, fmt.aprintf("out of memory for engram section", allocator = allocator), false
		}
	}
	defer if engram_buf != nil { delete(engram_buf, allocator) }

	f16_buf: []u8
	if include_f16_matrices && f16_cursor > 0 {
		err: runtime.Allocator_Error
		f16_buf, err = make([]u8, int(f16_cursor), allocator)
		if err != nil {
			return {}, fmt.aprintf("out of memory for f16 matrices section", allocator = allocator), false
		}
	}
	defer if f16_buf != nil { delete(f16_buf, allocator) }

	f32_buf, f32_err := make([]u8, int(f32_cursor), allocator)
	if f32_err != nil {
		return {}, fmt.aprintf("out of memory for f32 matrices section", allocator = allocator), false
	}
	defer delete(f32_buf, allocator)

	for sp, idx in specs {
		ent := entries[idx]
		td := hdr.tensors[idx]
		src := data_base[ent.start:ent.end]
		is_bf16 := ent.dtype == "BF16"

		if sp.is_engram {
			dst_f16 := mem.slice_ptr((^f16)(raw_data(engram_buf[td.f16_offset:])), int(sp.numel))
			for i in 0 ..< int(sp.numel) {
				v: f32
				v_ok: bool
				if is_bf16 {
					bits := (^u16)(&src[i * 2])^
					v, v_ok = bf16_to_f32_checked(bits)
				} else {
					v = (^f32)(&src[i * 4])^
					v_ok = !math.is_nan(v) && !math.is_inf(v, 0)
				}
				if !v_ok {
					return {}, fmt.aprintf("non-finite weight in tensor %q at %d", sp.name, i, allocator = allocator), false
				}
				h, rounded, h_ok := f32_to_f16_checked(v)
				if !h_ok {
					return {}, fmt.aprintf("value %v exceeds f16 range in tensor %q at %d", v, sp.name, i, allocator = allocator), false
				}
				if rounded {
					stats.rounded_engram += 1
				}
				dst_f16[i] = h
			}
		} else {
			dst_f32 := mem.slice_ptr((^f32)(raw_data(f32_buf[td.f32_offset:])), int(sp.numel))
			dst_f16: []f16
			if include_f16_matrices {
				dst_f16 = mem.slice_ptr((^f16)(raw_data(f16_buf[td.f16_offset:])), int(sp.numel))
			}
			for i in 0 ..< int(sp.numel) {
				v: f32
				v_ok: bool
				if is_bf16 {
					bits := (^u16)(&src[i * 2])^
					v, v_ok = bf16_to_f32_checked(bits)
				} else {
					v = (^f32)(&src[i * 4])^
					v_ok = !math.is_nan(v) && !math.is_inf(v, 0)
				}
				if !v_ok {
					return {}, fmt.aprintf("non-finite weight in tensor %q at %d", sp.name, i, allocator = allocator), false
				}
				dst_f32[i] = v
				if include_f16_matrices {
					h, rounded, h_ok := f32_to_f16_checked(v)
					if !h_ok {
						return {}, fmt.aprintf("value %v exceeds f16 range in tensor %q at %d", v, sp.name, i, allocator = allocator), false
					}
					if rounded {
						stats.rounded_matrices += 1
					}
					dst_f16[i] = h
				}
			}
		}
	}

	// Write output file sequentially with page padding.
	cout, cerr := strings.clone_to_cstring(out_path, allocator)
	if cerr != nil {
		return {}, fmt.aprintf("out of memory for path", allocator = allocator), false
	}
	defer delete(cout, allocator)

	fd := posix.open(cout, {.WRONLY, .CREAT, .TRUNC}, {.IRUSR, .IWUSR, .IRGRP, .IROTH})
	if fd < 0 {
		return {}, fmt.aprintf("cannot open output file %q", out_path, allocator = allocator), false
	}
	closed := false
	defer if !closed {
		_ = posix.close(fd)
	}

	if !write_all_fd(fd, hdr_buf) {
		return {}, fmt.aprintf("failed writing header", allocator = allocator), false
	}
	if engram_cursor > 0 {
		if !write_all_fd(fd, engram_buf) || !write_zero_pad(fd, align_up(engram_cursor, PAGE_SIZE) - engram_cursor) {
			return {}, fmt.aprintf("failed writing engram section", allocator = allocator), false
		}
	}
	if include_f16_matrices && f16_cursor > 0 {
		if !write_all_fd(fd, f16_buf) || !write_zero_pad(fd, align_up(f16_cursor, PAGE_SIZE) - f16_cursor) {
			return {}, fmt.aprintf("failed writing f16 matrices section", allocator = allocator), false
		}
	}
	if !write_all_fd(fd, f32_buf) || !write_zero_pad(fd, align_up(f32_cursor, PAGE_SIZE) - f32_cursor) {
		return {}, fmt.aprintf("failed writing f32 matrices section", allocator = allocator), false
	}
	if !write_all_fd(fd, tok_blob) || !write_zero_pad(fd, align_up(u64(len(tok_blob)), PAGE_SIZE) - u64(len(tok_blob))) {
		return {}, fmt.aprintf("failed writing tokenizer section", allocator = allocator), false
	}
	if posix.fsync(fd) != .OK {
		return {}, fmt.aprintf("failed fsync on output file", allocator = allocator), false
	}
	if posix.close(fd) != .OK {
		closed = true
		return {}, fmt.aprintf("failed closing output file", allocator = allocator), false
	}
	closed = true

	stats.total_tensors = len(specs)
	stats.file_bytes = total_file_size
	return stats, "", true
}

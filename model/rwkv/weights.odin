package rwkv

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
ADAPTER_NAME :: "rwkv7"
PAGE_SIZE :: u64(16384)
MAX_TENSORS :: 512
MAX_LAYERS :: 32

SECTION_MATRICES_F16 :: 0
SECTION_TOKENIZER :: 1
NUM_SECTIONS :: 2

Tensor_Kind :: enum u8 {
	Invalid = 0,
	Embed_Tokens,
	Ln_Out_Weight,
	Ln_Out_Bias,
	Head_Weight,
	Ln0_Weight,
	Ln0_Bias,
	Ln1_Weight,
	Ln1_Bias,
	Ln2_Weight,
	Ln2_Bias,
	Att_Xr,
	Att_Xw,
	Att_Xk,
	Att_Xv,
	Att_Xa,
	Att_Xg,
	Att_W0,
	Att_W1,
	Att_W2,
	Att_A0,
	Att_A1,
	Att_A2,
	Att_V0,
	Att_V1,
	Att_V2,
	Att_G1,
	Att_G2,
	Att_Kk,
	Att_Ka,
	Att_Rk,
	Att_Receptance,
	Att_Key,
	Att_Value,
	Att_Output,
	Att_LnX_Weight,
	Att_LnX_Bias,
	Ffn_Xk,
	Ffn_Key,
	Ffn_Value,
}

Model_Config :: struct #packed {
	vocab_size:        u32,
	hidden_size:       u32,
	intermediate_size: u32,
	num_layers:        u32,
	num_heads:         u32,
	head_dim:          u32,
	decay_lora:        u32,
	a_lora:            u32,
	v_lora:            u32,
	g_lora:            u32,
	max_seq:           u32,
	norm_eps:          f32,
}

default_nagamochi_config :: proc() -> Model_Config {
	return Model_Config{
		vocab_size        = 6000,
		hidden_size       = 768,
		intermediate_size = 3072,
		num_layers        = 12,
		num_heads         = 12,
		head_dim          = 64,
		decay_lora        = 64,
		a_lora            = 64,
		v_lora            = 32,
		g_lora            = 128,
		max_seq           = 256,
		norm_eps          = 1e-5,
	}
}

Section_Desc :: struct #packed {
	offset: u64,
	length: u64,
	flags:  u64,
}

Tensor_Desc :: struct #packed {
	layer:      i16, // -1 for global tensors
	kind:       Tensor_Kind,
	_pad:       [5]u8,
	numel:      u64,
	f16_offset: u64, // byte offset within SECTION_MATRICES_F16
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

Layer_Weights :: struct {
	ln1_w, ln1_b:         []f16,
	ln2_w, ln2_b:         []f16,
	x_r, x_w, x_k:        []f16,
	x_v, x_a, x_g:        []f16,
	w0, w1, w2:           []f16, // w1: [Rw, C], w2: [C, Rw] (transposed at convert time)
	a0, a1, a2:           []f16, // a1: [Ra, C], a2: [C, Ra]
	v0, v1, v2:           []f16, // v1: [Rv, C], v2: [C, Rv] (unused on layer 0)
	g1, g2:               []f16, // g1: [Rg, C], g2: [C, Rg]
	k_k, k_a, r_k:        []f16,
	receptance:           []f16, // [C, C]
	key:                  []f16, // [C, C]
	value:                []f16, // [C, C]
	output:               []f16, // [C, C]
	ln_x_w, ln_x_b:       []f16,
	ffn_x_k:              []f16,
	ffn_key:              []f16, // [I, C]
	ffn_value:            []f16, // [C, I]

	// Byte offsets into matrices_f16_map (for Metal zero-copy buffer offsets).
	ln1_w_off, ln1_b_off: u64,
	ln2_w_off, ln2_b_off: u64,
	x_r_off, x_w_off:     u64,
	x_k_off, x_v_off:     u64,
	x_a_off, x_g_off:     u64,
	w0_off, w1_off:       u64,
	w2_off:               u64,
	a0_off, a1_off:       u64,
	a2_off:               u64,
	v0_off, v1_off:       u64,
	v2_off:               u64,
	g1_off, g2_off:       u64,
	k_k_off, k_a_off:     u64,
	r_k_off:              u64,
	receptance_off:       u64,
	key_off:              u64,
	value_off:            u64,
	output_off:           u64,
	ln_x_w_off:           u64,
	ln_x_b_off:           u64,
	ffn_x_k_off:          u64,
	ffn_key_off:          u64,
	ffn_value_off:        u64,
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

	matrices_f16_map: Mapped_Region,
	tokenizer_map:    Mapped_Region,

	tok:              bpe.Table,
	embed_tokens:     []f16,
	ln0_w, ln0_b:     []f16,
	ln_out_w:         []f16,
	ln_out_b:         []f16,
	head_weight:      []f16,
	layers:           []Layer_Weights,

	embed_off:        u64,
	ln0_w_off:        u64,
	ln0_b_off:        u64,
	ln_out_w_off:     u64,
	ln_out_b_off:     u64,
	head_off:         u64,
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
validate_config :: proc(c: Model_Config) -> bool {
	if c.vocab_size == 0 || c.hidden_size == 0 || c.intermediate_size == 0 {
		return false
	}
	if c.num_layers == 0 || c.num_layers > MAX_LAYERS {
		return false
	}
	if c.num_heads == 0 || c.head_dim == 0 || c.num_heads * c.head_dim != c.hidden_size {
		return false
	}
	if c.decay_lora == 0 || c.a_lora == 0 || c.v_lora == 0 || c.g_lora == 0 {
		return false
	}
	if c.max_seq == 0 || c.max_seq > 1024 {
		return false
	}
	return true
}

// open_weights mmaps the page-aligned f16 matrices and tokenizer sections of
// <dir>/konbu.weights without copying. Used by both CPU and Metal backends.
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
	w.matrices_f16_map, ok_map = mmap_section(fd, hdr.sections[SECTION_MATRICES_F16], file_size, page_align_len = true)
	if !ok_map || w.matrices_f16_map.ptr == nil {
		return Mapped_Weights{}, .Bad_Format
	}
	w.tokenizer_map, ok_map = mmap_section(fd, hdr.sections[SECTION_TOKENIZER], file_size)
	if !ok_map || w.tokenizer_map.ptr == nil {
		return Mapped_Weights{}, .Bad_Format
	}
	w.mapped_bytes = i64(w.matrices_f16_map.len + w.tokenizer_map.len)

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

	cfg := w.config
	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	Rw := u64(cfg.decay_lora)
	Ra := u64(cfg.a_lora)
	Rv := u64(cfg.v_lora)
	Rg := u64(cfg.g_lora)

	for t_idx in 0 ..< int(hdr.tensor_count) {
		td := hdr.tensors[t_idx]
		ok_s: bool
		#partial switch td.kind {
		case .Embed_Tokens:
			if td.numel != V * C { return Mapped_Weights{}, .Bad_Format }
			w.embed_tokens, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
			w.embed_off = td.f16_offset
		case .Ln_Out_Weight:
			if td.numel != C { return Mapped_Weights{}, .Bad_Format }
			w.ln_out_w, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
			w.ln_out_w_off = td.f16_offset
		case .Ln_Out_Bias:
			if td.numel != C { return Mapped_Weights{}, .Bad_Format }
			w.ln_out_b, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
			w.ln_out_b_off = td.f16_offset
		case .Head_Weight:
			if td.numel != V * C { return Mapped_Weights{}, .Bad_Format }
			w.head_weight, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
			w.head_off = td.f16_offset
		case .Ln0_Weight:
			if td.numel != C { return Mapped_Weights{}, .Bad_Format }
			w.ln0_w, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
			w.ln0_w_off = td.f16_offset
		case .Ln0_Bias:
			if td.numel != C { return Mapped_Weights{}, .Bad_Format }
			w.ln0_b, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
			w.ln0_b_off = td.f16_offset
		case:
			if td.layer < 0 || int(td.layer) >= len(w.layers) {
				return Mapped_Weights{}, .Bad_Format
			}
			lw := &w.layers[td.layer]
			#partial switch td.kind {
			case .Ln1_Weight:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.ln1_w, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.ln1_w_off = td.f16_offset
			case .Ln1_Bias:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.ln1_b, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.ln1_b_off = td.f16_offset
			case .Ln2_Weight:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.ln2_w, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.ln2_w_off = td.f16_offset
			case .Ln2_Bias:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.ln2_b, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.ln2_b_off = td.f16_offset
			case .Att_Xr:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.x_r, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.x_r_off = td.f16_offset
			case .Att_Xw:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.x_w, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.x_w_off = td.f16_offset
			case .Att_Xk:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.x_k, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.x_k_off = td.f16_offset
			case .Att_Xv:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.x_v, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.x_v_off = td.f16_offset
			case .Att_Xa:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.x_a, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.x_a_off = td.f16_offset
			case .Att_Xg:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.x_g, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.x_g_off = td.f16_offset
			case .Att_W0:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.w0, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.w0_off = td.f16_offset
			case .Att_W1:
				if td.numel != Rw * C { return Mapped_Weights{}, .Bad_Format }
				lw.w1, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.w1_off = td.f16_offset
			case .Att_W2:
				if td.numel != C * Rw { return Mapped_Weights{}, .Bad_Format }
				lw.w2, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.w2_off = td.f16_offset
			case .Att_A0:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.a0, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.a0_off = td.f16_offset
			case .Att_A1:
				if td.numel != Ra * C { return Mapped_Weights{}, .Bad_Format }
				lw.a1, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.a1_off = td.f16_offset
			case .Att_A2:
				if td.numel != C * Ra { return Mapped_Weights{}, .Bad_Format }
				lw.a2, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.a2_off = td.f16_offset
			case .Att_V0:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.v0, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.v0_off = td.f16_offset
			case .Att_V1:
				if td.numel != Rv * C { return Mapped_Weights{}, .Bad_Format }
				lw.v1, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.v1_off = td.f16_offset
			case .Att_V2:
				if td.numel != C * Rv { return Mapped_Weights{}, .Bad_Format }
				lw.v2, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.v2_off = td.f16_offset
			case .Att_G1:
				if td.numel != Rg * C { return Mapped_Weights{}, .Bad_Format }
				lw.g1, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.g1_off = td.f16_offset
			case .Att_G2:
				if td.numel != C * Rg { return Mapped_Weights{}, .Bad_Format }
				lw.g2, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.g2_off = td.f16_offset
			case .Att_Kk:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.k_k, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.k_k_off = td.f16_offset
			case .Att_Ka:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.k_a, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.k_a_off = td.f16_offset
			case .Att_Rk:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.r_k, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.r_k_off = td.f16_offset
			case .Att_Receptance:
				if td.numel != C * C { return Mapped_Weights{}, .Bad_Format }
				lw.receptance, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.receptance_off = td.f16_offset
			case .Att_Key:
				if td.numel != C * C { return Mapped_Weights{}, .Bad_Format }
				lw.key, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.key_off = td.f16_offset
			case .Att_Value:
				if td.numel != C * C { return Mapped_Weights{}, .Bad_Format }
				lw.value, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.value_off = td.f16_offset
			case .Att_Output:
				if td.numel != C * C { return Mapped_Weights{}, .Bad_Format }
				lw.output, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.output_off = td.f16_offset
			case .Att_LnX_Weight:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.ln_x_w, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.ln_x_w_off = td.f16_offset
			case .Att_LnX_Bias:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.ln_x_b, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.ln_x_b_off = td.f16_offset
			case .Ffn_Xk:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.ffn_x_k, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.ffn_x_k_off = td.f16_offset
			case .Ffn_Key:
				if td.numel != I * C { return Mapped_Weights{}, .Bad_Format }
				lw.ffn_key, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.ffn_key_off = td.f16_offset
			case .Ffn_Value:
				if td.numel != C * I { return Mapped_Weights{}, .Bad_Format }
				lw.ffn_value, ok_s = slice_f16_checked(w.matrices_f16_map, td.f16_offset, td.numel)
				lw.ffn_value_off = td.f16_offset
			case:
				return Mapped_Weights{}, .Bad_Format
			}
		}
		if !ok_s {
			return Mapped_Weights{}, .Bad_Format
		}
	}

	// Verify all required tensors were bound.
	if w.embed_tokens == nil || w.ln0_w == nil || w.ln0_b == nil ||
	   w.ln_out_w == nil || w.ln_out_b == nil || w.head_weight == nil {
		return Mapped_Weights{}, .Bad_Format
	}
	for lw, l_idx in w.layers {
		if lw.ln1_w == nil || lw.ln1_b == nil || lw.ln2_w == nil || lw.ln2_b == nil ||
		   lw.x_r == nil || lw.x_w == nil || lw.x_k == nil || lw.x_v == nil || lw.x_a == nil || lw.x_g == nil ||
		   lw.w0 == nil || lw.w1 == nil || lw.w2 == nil ||
		   lw.a0 == nil || lw.a1 == nil || lw.a2 == nil ||
		   lw.g1 == nil || lw.g2 == nil ||
		   lw.k_k == nil || lw.k_a == nil || lw.r_k == nil ||
		   lw.receptance == nil || lw.key == nil || lw.value == nil || lw.output == nil ||
		   lw.ln_x_w == nil || lw.ln_x_b == nil ||
		   lw.ffn_x_k == nil || lw.ffn_key == nil || lw.ffn_value == nil {
			return Mapped_Weights{}, .Bad_Format
		}
		if l_idx > 0 {
			if lw.v0 == nil || lw.v1 == nil || lw.v2 == nil {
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
	unmap_region(&w.matrices_f16_map)
	unmap_region(&w.tokenizer_map)
}

bf16_to_f32_checked :: proc(bits: u16) -> (f32, bool) {
	if (bits & 0x7F80) == 0x7F80 {
		return 0, false
	}
	return transmute(f32)(u32(bits) << 16), true
}

f32_to_f16_checked :: proc(v: f32) -> (h: f16, rounded: bool, ok: bool) {
	if math.is_nan(v) || math.is_inf(v, 0) || math.abs(v) > 65504.0 {
		return 0, false, false
	}
	h = f16(v)
	return h, f32(h) != v, true
}

Convert_Stats :: struct {
	rounded_matrices: u64,
	total_tensors:    int,
	file_bytes:       u64,
}

@(private = "file")
Raw_Tensor_Spec :: struct {
	name:      string,
	kind:      Tensor_Kind,
	layer:     i16,
	numel:     u64,
	transpose: bool,
	src_rows:  u64, // for transpose: [src_rows, src_cols] -> [src_cols, src_rows]
	src_cols:  u64,
}

@(private = "file")
build_tensor_specs :: proc(cfg: Model_Config, allocator: runtime.Allocator) -> ([dynamic]Raw_Tensor_Spec, bool) {
	specs := make([dynamic]Raw_Tensor_Spec, 0, 416, allocator)
	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	Rw := u64(cfg.decay_lora)
	Ra := u64(cfg.a_lora)
	Rv := u64(cfg.v_lora)
	Rg := u64(cfg.g_lora)

	add :: proc(specs: ^[dynamic]Raw_Tensor_Spec, name: string, kind: Tensor_Kind, layer: i16, numel: u64) {
		append(specs, Raw_Tensor_Spec{name = name, kind = kind, layer = layer, numel = numel})
	}
	add_t :: proc(specs: ^[dynamic]Raw_Tensor_Spec, name: string, kind: Tensor_Kind, layer: i16, rows, cols: u64) {
		append(specs, Raw_Tensor_Spec{
			name      = name,
			kind      = kind,
			layer     = layer,
			numel     = rows * cols,
			transpose = true,
			src_rows  = rows,
			src_cols  = cols,
		})
	}

	add(&specs, strings.clone("rwkv7.emb.weight", allocator), .Embed_Tokens, -1, V * C)
	add(&specs, strings.clone("rwkv7.blocks.0.ln0.weight", allocator), .Ln0_Weight, -1, C)
	add(&specs, strings.clone("rwkv7.blocks.0.ln0.bias", allocator), .Ln0_Bias, -1, C)
	add(&specs, strings.clone("rwkv7.ln_out.weight", allocator), .Ln_Out_Weight, -1, C)
	add(&specs, strings.clone("rwkv7.ln_out.bias", allocator), .Ln_Out_Bias, -1, C)
	add(&specs, strings.clone("head.weight", allocator), .Head_Weight, -1, V * C)

	for l in 0 ..< int(cfg.num_layers) {
		li := i16(l)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln1.weight", l, allocator = allocator), .Ln1_Weight, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln1.bias", l, allocator = allocator), .Ln1_Bias, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln2.weight", l, allocator = allocator), .Ln2_Weight, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln2.bias", l, allocator = allocator), .Ln2_Bias, li, C)

		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_r", l, allocator = allocator), .Att_Xr, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_w", l, allocator = allocator), .Att_Xw, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_k", l, allocator = allocator), .Att_Xk, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_v", l, allocator = allocator), .Att_Xv, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_a", l, allocator = allocator), .Att_Xa, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_g", l, allocator = allocator), .Att_Xg, li, C)

		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.w0", l, allocator = allocator), .Att_W0, li, C)
		add_t(&specs, fmt.aprintf("rwkv7.blocks.%d.att.w1", l, allocator = allocator), .Att_W1, li, C, Rw)
		add_t(&specs, fmt.aprintf("rwkv7.blocks.%d.att.w2", l, allocator = allocator), .Att_W2, li, Rw, C)

		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.a0", l, allocator = allocator), .Att_A0, li, C)
		add_t(&specs, fmt.aprintf("rwkv7.blocks.%d.att.a1", l, allocator = allocator), .Att_A1, li, C, Ra)
		add_t(&specs, fmt.aprintf("rwkv7.blocks.%d.att.a2", l, allocator = allocator), .Att_A2, li, Ra, C)

		if l > 0 {
			add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.v0", l, allocator = allocator), .Att_V0, li, C)
			add_t(&specs, fmt.aprintf("rwkv7.blocks.%d.att.v1", l, allocator = allocator), .Att_V1, li, C, Rv)
			add_t(&specs, fmt.aprintf("rwkv7.blocks.%d.att.v2", l, allocator = allocator), .Att_V2, li, Rv, C)
		}

		add_t(&specs, fmt.aprintf("rwkv7.blocks.%d.att.g1", l, allocator = allocator), .Att_G1, li, C, Rg)
		add_t(&specs, fmt.aprintf("rwkv7.blocks.%d.att.g2", l, allocator = allocator), .Att_G2, li, Rg, C)

		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.k_k", l, allocator = allocator), .Att_Kk, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.k_a", l, allocator = allocator), .Att_Ka, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.r_k", l, allocator = allocator), .Att_Rk, li, C)

		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.receptance.weight", l, allocator = allocator), .Att_Receptance, li, C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.key.weight", l, allocator = allocator), .Att_Key, li, C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.value.weight", l, allocator = allocator), .Att_Value, li, C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.output.weight", l, allocator = allocator), .Att_Output, li, C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.ln_x.weight", l, allocator = allocator), .Att_LnX_Weight, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.ln_x.bias", l, allocator = allocator), .Att_LnX_Bias, li, C)

		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ffn.x_k", l, allocator = allocator), .Ffn_Xk, li, C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ffn.key.weight", l, allocator = allocator), .Ffn_Key, li, I * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ffn.value.weight", l, allocator = allocator), .Ffn_Value, li, C * I)
	}
	return specs, len(specs) <= MAX_TENSORS
}

@(private = "file")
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

// convert_safetensors converts HuggingFace RWKV-7 safetensors + compiled BPE table into
// a page-aligned konbu.weights file with f16 matrices and tokenizer sections (design 4.3).
convert_safetensors :: proc(
	safetensors_path: string,
	tok_blob: []u8,
	cfg: Model_Config,
	model_name: string,
	source_sha256: [32]u8,
	out_path: string,
	allocator := context.allocator,
) -> (stats: Convert_Stats, err_msg: string, ok: bool) {
	if !validate_config(cfg) {
		return {}, fmt.aprintf("invalid rwkv7 model config", allocator = allocator), false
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
		dtype: string,
		start: u64,
		end:   u64,
	}
	entries := make([]Sf_Entry, len(specs), allocator)
	defer delete(entries, allocator)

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

	f16_cursor := u64(0)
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

		hdr.tensors[idx] = Tensor_Desc{
			layer      = sp.layer,
			kind       = sp.kind,
			numel      = sp.numel,
			f16_offset = f16_cursor,
		}
		f16_cursor = align_up(f16_cursor + sp.numel * 2, 64)
	}

	cur_off := PAGE_SIZE
	hdr.sections[SECTION_MATRICES_F16] = Section_Desc{offset = cur_off, length = f16_cursor}
	cur_off = align_up(cur_off + f16_cursor, PAGE_SIZE)

	hdr.sections[SECTION_TOKENIZER] = Section_Desc{offset = cur_off, length = u64(len(tok_blob))}
	total_file := align_up(cur_off + u64(len(tok_blob)), PAGE_SIZE)

	cpath, cerr := strings.clone_to_cstring(out_path, allocator)
	if cerr != nil {
		return {}, fmt.aprintf("out of memory for path", allocator = allocator), false
	}
	defer delete(cpath, allocator)

	fd := posix.open(cpath, {.WRONLY, .CREAT, .TRUNC}, {.IRUSR, .IWUSR, .IRGRP, .IROTH})
	if fd < 0 {
		return {}, fmt.aprintf("cannot create %s", out_path, allocator = allocator), false
	}
	ok_write := false
	defer {
		_ = posix.close(fd)
		if !ok_write {
			_ = posix.unlink(cpath)
		}
	}

	if !write_all_fd(fd, hdr_buf) {
		return {}, fmt.aprintf("failed writing header", allocator = allocator), false
	}

	f16_scratch := make([dynamic]f16, 0, 1 << 20, allocator)
	defer delete(f16_scratch)

	rounded_total := u64(0)
	written := u64(0)
	for sp, idx in specs {
		ent := entries[idx]
		raw := data_base[ent.start:ent.end]
		resize(&f16_scratch, int(sp.numel))

		if sp.transpose {
			R := int(sp.src_rows)
			K := int(sp.src_cols)
			for r in 0 ..< R {
				for c in 0 ..< K {
					src_i := r * K + c
					dst_i := c * R + r
					v: f32
					if ent.dtype == "BF16" {
						bits := u16(raw[src_i * 2]) | (u16(raw[src_i * 2 + 1]) << 8)
						v_ok: bool
						v, v_ok = bf16_to_f32_checked(bits)
						if !v_ok {
							return {}, fmt.aprintf("non-finite BF16 in tensor %q", sp.name, allocator = allocator), false
						}
					} else {
						bits := u32(raw[src_i * 4]) | (u32(raw[src_i * 4 + 1]) << 8) |
							(u32(raw[src_i * 4 + 2]) << 16) | (u32(raw[src_i * 4 + 3]) << 24)
						v = transmute(f32)bits
					}
					h, rnd, hok := f32_to_f16_checked(v)
					if !hok {
						return {}, fmt.aprintf("out-of-range f16 value %f in tensor %q", v, sp.name, allocator = allocator), false
					}
					if rnd { rounded_total += 1 }
					f16_scratch[dst_i] = h
				}
			}
		} else {
			for i in 0 ..< int(sp.numel) {
				v: f32
				if ent.dtype == "BF16" {
					bits := u16(raw[i * 2]) | (u16(raw[i * 2 + 1]) << 8)
					v_ok: bool
					v, v_ok = bf16_to_f32_checked(bits)
					if !v_ok {
						return {}, fmt.aprintf("non-finite BF16 in tensor %q", sp.name, allocator = allocator), false
					}
				} else {
					bits := u32(raw[i * 4]) | (u32(raw[i * 4 + 1]) << 8) |
						(u32(raw[i * 4 + 2]) << 16) | (u32(raw[i * 4 + 3]) << 24)
					v = transmute(f32)bits
				}
				h, rnd, hok := f32_to_f16_checked(v)
				if !hok {
					return {}, fmt.aprintf("out-of-range f16 value %f in tensor %q", v, sp.name, allocator = allocator), false
				}
				if rnd { rounded_total += 1 }
				f16_scratch[i] = h
			}
		}

		if !write_all_fd(fd, mem.slice_to_bytes(f16_scratch[:int(sp.numel)])) {
			return {}, fmt.aprintf("failed writing f16 tensor %q", sp.name, allocator = allocator), false
		}
		written += sp.numel * 2
		pad := align_up(written, 64) - written
		if !write_zero_pad(fd, pad) {
			return {}, fmt.aprintf("failed padding f16 tensor %q", sp.name, allocator = allocator), false
		}
		written += pad
	}

	sec_pad := align_up(written, PAGE_SIZE) - written
	if !write_zero_pad(fd, sec_pad) {
		return {}, fmt.aprintf("failed padding matrices_f16 section", allocator = allocator), false
	}

	if !write_all_fd(fd, tok_blob) {
		return {}, fmt.aprintf("failed writing tokenizer section", allocator = allocator), false
	}
	tok_pad := align_up(u64(len(tok_blob)), PAGE_SIZE) - u64(len(tok_blob))
	if !write_zero_pad(fd, tok_pad) {
		return {}, fmt.aprintf("failed padding tokenizer section", allocator = allocator), false
	}

	ok_write = true
	return Convert_Stats{
		rounded_matrices = rounded_total,
		total_tensors    = len(specs),
		file_bytes       = total_file,
	}, "", true
}

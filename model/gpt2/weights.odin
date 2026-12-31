package gpt2

import "base:runtime"
import "core:c"
import "core:mem"
import "core:path/filepath"
import "core:strings"
import "core:sys/posix"

import "konbu:model"
import "konbu:model/bpe"

when ODIN_OS == .Darwin {
	foreign import libc "system:System"
} else {
	foreign import libc "system:c"
}

@(private = "file", default_calling_convention = "c")
foreign libc {
	flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

@(private = "file")
LOCK_SH :: c.int(0x01)
@(private = "file")
LOCK_UN :: c.int(0x08)
@(private = "file")
LOCK_NB :: c.int(0x04)

WEIGHTS_MAGIC :: [8]u8{'K', 'N', 'B', 'W', 'G', 'H', 'T', '1'}
WEIGHTS_VERSION :: u32(1)
ADAPTER_NAME :: "gpt2"
PAGE_SIZE :: u64(16384)
MAX_TENSORS :: 512
MAX_LAYERS :: 32
Q8_GROUP_SIZE :: 64
Q6_GROUP_SIZE :: 64
Q6_GROUP_BYTES :: 48

SECTION_MATRICES_F16 :: 0
SECTION_TOKENIZER :: 1
NUM_SECTIONS :: 2

Storage_Dtype :: enum u8 {
	F16    = 0,
	Q8_G64 = 1,
	Q6_G64 = 2,
}

Quant_Mode :: enum u8 {
	None   = 0,
	Q8_G64 = 1,
	Q6_G64 = 2,
}

Tensor_Kind :: enum u8 {
	Invalid = 0,
	Wte_Weight,
	Wpe_Weight,
	Ln_F_Weight,
	Ln_F_Bias,
	Ln1_Weight,
	Ln1_Bias,
	Attn_C_Attn_Weight, // transposed to [3*C, C]
	Attn_C_Attn_Bias,   // [3*C]
	Attn_C_Proj_Weight, // transposed to [C, C]
	Attn_C_Proj_Bias,   // [C]
	Ln2_Weight,
	Ln2_Bias,
	Mlp_C_Fc_Weight,    // transposed to [I, C]
	Mlp_C_Fc_Bias,      // [I]
	Mlp_C_Proj_Weight,  // transposed to [C, I]
	Mlp_C_Proj_Bias,    // [C]
}

Model_Config :: struct #packed {
	vocab_size:        u32,
	hidden_size:       u32,
	intermediate_size: u32,
	num_layers:        u32,
	num_heads:         u32,
	head_dim:          u32,
	max_seq:           u32,
	norm_eps:          f32,
}

default_genmai_config :: proc() -> Model_Config {
	return Model_Config{
		vocab_size        = 6000,
		hidden_size       = 768,
		intermediate_size = 3072,
		num_layers        = 12,
		num_heads         = 12,
		head_dim          = 64,
		max_seq           = 1024,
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
	dtype:      Storage_Dtype, // 0 = F16, 1 = Q8_G64, 2 = Q6_G64
	_pad:       [4]u8,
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

Matrix_Weight :: struct {
	dtype:      Storage_Dtype,
	rows:       int, // N (out_features)
	cols:       int, // K (in_features)
	// Valid when dtype == .F16:
	f16_data:   []f16,
	f16_off:    u64,
	// Valid when dtype == .Q8_G64 (cols % Q8_GROUP_SIZE == 0):
	q8_data:    []u8,  // [rows * cols]
	// Valid when dtype == .Q6_G64 (cols % Q6_GROUP_SIZE == 0):
	// Each group of 64 weights is 48 bytes: ql[32] (low 4 bits, 2/byte) + qh[16] (high 2 bits, 4/byte).
	q6_data:    []u8,  // [rows * (cols / Q6_GROUP_SIZE) * Q6_GROUP_BYTES]
	// Valid when dtype == .Q8_G64 or .Q6_G64:
	q8_scales:  []f16, // [rows * (cols / 64)]
	q8_biases:  []f16, // [rows * (cols / 64)]
	q8_off:     u64,
	q6_off:     u64,
	scales_off: u64,
	biases_off: u64,
}

Layer_Weights :: struct {
	ln1_w, ln1_b:         []f16,         // [C]
	c_attn_w:             Matrix_Weight, // [3*C, C]
	c_attn_b:             []f16,         // [3*C]
	c_proj_w:             Matrix_Weight, // [C, C]
	c_proj_b:             []f16,         // [C]
	ln2_w, ln2_b:         []f16,         // [C]
	mlp_fc_w:             Matrix_Weight, // [I, C]
	mlp_fc_b:             []f16,         // [I]
	mlp_proj_w:           Matrix_Weight, // [C, I]
	mlp_proj_b:           []f16,         // [C]

	// Byte offsets into matrices_f16_map (for Metal zero-copy buffer offsets).
	ln1_w_off, ln1_b_off: u64,
	c_attn_b_off:         u64,
	c_proj_b_off:         u64,
	ln2_w_off, ln2_b_off: u64,
	mlp_fc_b_off:         u64,
	mlp_proj_b_off:       u64,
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
	lock_fd:          posix.FD,
	has_lock_fd:      bool,

	tok:              bpe.Table,
	wte_mat:          Matrix_Weight, // [V, C] (F16, Q8_G64, or Q6_G64)
	wte:              []f16,         // [V, C] (populated when wte_mat.dtype == .F16)
	wpe:              []f16,         // [max_seq, C]
	ln_f_w:           []f16,         // [C]
	ln_f_b:           []f16,         // [C]
	layers:           []Layer_Weights,

	wte_off:          u64,
	wpe_off:          u64,
	ln_f_w_off:       u64,
	ln_f_b_off:       u64,
}

// Pure pack/unpack helpers for 6-bit group-64 weights (split 4+2 layout: ql[32] + qh[16]).
pack_q6_group :: proc(q_vals: [Q6_GROUP_SIZE]u8, dst: []u8) {
	for i in 0 ..< 32 {
		lo := q_vals[2 * i] & 0xF
		hi := q_vals[2 * i + 1] & 0xF
		dst[i] = lo | (hi << 4)
	}
	for j in 0 ..< 16 {
		h0 := (q_vals[4 * j + 0] >> 4) & 0x3
		h1 := (q_vals[4 * j + 1] >> 4) & 0x3
		h2 := (q_vals[4 * j + 2] >> 4) & 0x3
		h3 := (q_vals[4 * j + 3] >> 4) & 0x3
		dst[32 + j] = h0 | (h1 << 2) | (h2 << 4) | (h3 << 6)
	}
}

unpack_q6_val :: proc(grp: []u8, idx: int) -> u8 {
	lo := (grp[idx >> 1] >> uint((idx & 1) * 4)) & 0xF
	hi := (grp[32 + (idx >> 2)] >> uint((idx & 3) * 2)) & 0x3
	return lo | (hi << 4)
}

@(private)
align_up :: proc(v: u64, align: u64) -> u64 {
	return (v + align - 1) & ~(align - 1)
}

@(private)
mul_u64_checked :: proc(a, b: u64) -> (u64, bool) {
	if a == 0 || b == 0 {
		return 0, true
	}
	if a > max(u64) / b {
		return 0, false
	}
	return a * b, true
}

@(private)
align_up_checked :: proc(v: u64, align: u64) -> (u64, bool) {
	if align == 0 || v > max(u64) - (align - 1) {
		return 0, false
	}
	return align_up(v, align), true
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
slice_matrix_checked :: proc(r: Mapped_Region, td: Tensor_Desc, rows, cols: u64) -> (Matrix_Weight, bool) {
	if rows == 0 || cols == 0 {
		return {}, false
	}
	numel, ok_numel := mul_u64_checked(rows, cols)
	if !ok_numel || td.numel != numel {
		return {}, false
	}
	switch td.dtype {
	case .F16:
		sl, ok := slice_f16_checked(r, td.f16_offset, td.numel)
		if !ok {
			return {}, false
		}
		return Matrix_Weight{
			dtype    = .F16,
			rows     = int(rows),
			cols     = int(cols),
			f16_data = sl,
			f16_off  = td.f16_offset,
		}, true
	case .Q8_G64:
		if r.ptr == nil || td.f16_offset % 64 != 0 || cols % Q8_GROUP_SIZE != 0 {
			return {}, false
		}
		q_bytes := numel
		q_padded, ok_qp := align_up_checked(q_bytes, 64)
		n_groups, ok_ng := mul_u64_checked(rows, cols / Q8_GROUP_SIZE)
		sb_bytes, ok_sb := mul_u64_checked(n_groups, 2)
		sb_padded, ok_sbp := align_up_checked(sb_bytes, 64)
		if !ok_qp || !ok_ng || !ok_sb || !ok_sbp {
			return {}, false
		}
		if td.f16_offset > u64(r.len) {
			return {}, false
		}
		rem := u64(r.len) - td.f16_offset
		if q_padded > rem || sb_padded > rem - q_padded || sb_bytes > rem - q_padded - sb_padded {
			return {}, false
		}
		q8_off := td.f16_offset
		scales_off := q8_off + q_padded
		biases_off := scales_off + sb_padded
		base := uintptr(r.ptr)
		return Matrix_Weight{
			dtype      = .Q8_G64,
			rows       = int(rows),
			cols       = int(cols),
			q8_data    = mem.slice_ptr((^u8)(base + uintptr(q8_off)), int(q_bytes)),
			q8_scales  = mem.slice_ptr((^f16)(base + uintptr(scales_off)), int(n_groups)),
			q8_biases  = mem.slice_ptr((^f16)(base + uintptr(biases_off)), int(n_groups)),
			q8_off     = q8_off,
			scales_off = scales_off,
			biases_off = biases_off,
		}, true
	case .Q6_G64:
		if r.ptr == nil || td.f16_offset % 64 != 0 || cols % Q6_GROUP_SIZE != 0 {
			return {}, false
		}
		n_groups, ok_ng := mul_u64_checked(rows, cols / Q6_GROUP_SIZE)
		q_bytes, ok_qb := mul_u64_checked(n_groups, Q6_GROUP_BYTES)
		q_padded, ok_qp := align_up_checked(q_bytes, 64)
		sb_bytes, ok_sb := mul_u64_checked(n_groups, 2)
		sb_padded, ok_sbp := align_up_checked(sb_bytes, 64)
		if !ok_ng || !ok_qb || !ok_qp || !ok_sb || !ok_sbp {
			return {}, false
		}
		if td.f16_offset > u64(r.len) {
			return {}, false
		}
		rem := u64(r.len) - td.f16_offset
		if q_padded > rem || sb_padded > rem - q_padded || sb_bytes > rem - q_padded - sb_padded {
			return {}, false
		}
		q6_off := td.f16_offset
		scales_off := q6_off + q_padded
		biases_off := scales_off + sb_padded
		base := uintptr(r.ptr)
		return Matrix_Weight{
			dtype      = .Q6_G64,
			rows       = int(rows),
			cols       = int(cols),
			q6_data    = mem.slice_ptr((^u8)(base + uintptr(q6_off)), int(q_bytes)),
			q8_scales  = mem.slice_ptr((^f16)(base + uintptr(scales_off)), int(n_groups)),
			q8_biases  = mem.slice_ptr((^f16)(base + uintptr(biases_off)), int(n_groups)),
			q6_off     = q6_off,
			scales_off = scales_off,
			biases_off = biases_off,
		}, true
	case:
		return {}, false
	}
}

validate_config :: proc(cfg: Model_Config) -> bool {
	if cfg.vocab_size == 0 || cfg.hidden_size == 0 || cfg.intermediate_size == 0 {
		return false
	}
	if cfg.num_layers == 0 || cfg.num_layers > MAX_LAYERS {
		return false
	}
	if cfg.num_heads == 0 || cfg.head_dim == 0 || u64(cfg.num_heads) * u64(cfg.head_dim) != u64(cfg.hidden_size) {
		return false
	}
	if cfg.max_seq == 0 || cfg.max_seq > 4096 {
		return false
	}
	if !(cfg.norm_eps > 0 && cfg.norm_eps < 1) {
		return false
	}
	return true
}

close_weights :: proc(w: ^Mapped_Weights) {
	if w == nil {
		return
	}
	if w.layers != nil {
		delete(w.layers, w.allocator)
		w.layers = nil
	}
	unmap_region(&w.matrices_f16_map)
	unmap_region(&w.tokenizer_map)
	if w.has_lock_fd {
		// Unlock explicitly: a process forked meanwhile may share the open file, and close alone
		// would keep the weights locked until that process ends.
		_ = flock(w.lock_fd, LOCK_UN)
		_ = posix.close(w.lock_fd)
		w.lock_fd = -1
		w.has_lock_fd = false
	}
	w^ = Mapped_Weights{}
}

// open_weights maps konbu.weights from `dir` with zero heap copies of weight matrices.
open_weights :: proc(dir: string, allocator := context.allocator) -> (Mapped_Weights, model.Error) {
	path, jerr := filepath.join({dir, "konbu.weights"}, allocator)
	if jerr != nil {
		return Mapped_Weights{}, .Memory
	}
	defer delete(path, allocator)

	cpath, cerr := strings.clone_to_cstring(path, allocator)
	if cerr != nil {
		return Mapped_Weights{}, .Memory
	}
	defer delete(cpath, allocator)

	fd := posix.open(cpath, {.CLOEXEC})
	if fd < 0 {
		if posix.errno() == .ENOENT {
			return Mapped_Weights{}, .Not_Found
		}
		return Mapped_Weights{}, .Bad_Format
	}
	fd_owned := false
	defer if !fd_owned {
		_ = flock(fd, LOCK_UN)
		_ = posix.close(fd)
	}
	// Best-effort advisory shared lock while weights remain open so cleanup tools
	// detect active readers across processes (and within the same process on BSD/macOS).
	_ = flock(fd, LOCK_SH | LOCK_NB)

	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || posix.S_ISDIR(st.st_mode) || u64(st.st_size) < PAGE_SIZE {
		return Mapped_Weights{}, .Bad_Format
	}
	file_size := u64(st.st_size)

	hdr_buf, herr := make([]u8, int(PAGE_SIZE), allocator)
	if herr != nil {
		return Mapped_Weights{}, .Memory
	}
	defer delete(hdr_buf, allocator)

	total_read := 0
	for total_read < int(PAGE_SIZE) {
		n := posix.read(fd, &hdr_buf[total_read], uint(int(PAGE_SIZE) - total_read))
		if n <= 0 {
			return Mapped_Weights{}, .Bad_Format
		}
		total_read += int(n)
	}

	hdr := (^Weights_Header)(raw_data(hdr_buf))
	if hdr.magic != WEIGHTS_MAGIC || hdr.version != WEIGHTS_VERSION {
		return Mapped_Weights{}, .Bad_Format
	}
	if cstr_slice(hdr.adapter_name[:]) != ADAPTER_NAME {
		return Mapped_Weights{}, .Wrong_Model
	}
	if !validate_config(hdr.config) || hdr.tensor_count == 0 || int(hdr.tensor_count) > MAX_TENSORS {
		return Mapped_Weights{}, .Bad_Format
	}

	sec_f16 := hdr.sections[SECTION_MATRICES_F16]
	sec_tok := hdr.sections[SECTION_TOKENIZER]
	if sec_f16.length == 0 || sec_tok.length == 0 {
		return Mapped_Weights{}, .Bad_Format
	}

	out := Mapped_Weights{
		allocator        = allocator,
		config           = hdr.config,
		total_file_bytes = i64(file_size),
		lock_fd          = fd,
		has_lock_fd      = true,
	}
	fd_owned = true
	nm := cstr_slice(hdr.model_name[:])
	copy(out.model_name_buf[:len(nm)], nm)
	out.model_name_len = len(nm)

	published := false
	defer if !published {
		close_weights(&out)
	}

	ok_map: bool
	out.matrices_f16_map, ok_map = mmap_section(fd, sec_f16, file_size, page_align_len = true)
	if !ok_map {
		return Mapped_Weights{}, .Bad_Format
	}
	out.tokenizer_map, ok_map = mmap_section(fd, sec_tok, file_size)
	if !ok_map {
		return Mapped_Weights{}, .Bad_Format
	}
	out.mapped_bytes = i64(out.matrices_f16_map.len + out.tokenizer_map.len)

	tok_bytes := mem.slice_ptr((^u8)(out.tokenizer_map.ptr), int(sec_tok.length))
	tok_ok: bool
	out.tok, tok_ok = bpe.open_from_bytes(tok_bytes)
	if !tok_ok || out.tok.hdr.vocab_size != hdr.config.vocab_size {
		return Mapped_Weights{}, .Bad_Format
	}

	layers, lerr := make([]Layer_Weights, int(hdr.config.num_layers), allocator)
	if lerr != nil {
		return Mapped_Weights{}, .Memory
	}
	out.layers = layers

	cfg := hdr.config
	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	M := u64(cfg.max_seq)

	for ti in 0 ..< int(hdr.tensor_count) {
		td := hdr.tensors[ti]
		if td.layer < 0 {
			if td.kind == .Wte_Weight {
				mw, ok_mw := slice_matrix_checked(out.matrices_f16_map, td, V, C)
				if !ok_mw {
					return Mapped_Weights{}, .Bad_Format
				}
				out.wte_mat = mw
				if mw.dtype == .F16 {
					out.wte = mw.f16_data
					out.wte_off = mw.f16_off
				}
				continue
			}
			if td.dtype != .F16 {
				return Mapped_Weights{}, .Bad_Format
			}
			sl, ok_sl := slice_f16_checked(out.matrices_f16_map, td.f16_offset, td.numel)
			if !ok_sl {
				return Mapped_Weights{}, .Bad_Format
			}
			switch td.kind {
			case .Wpe_Weight:
				if td.numel != M * C { return Mapped_Weights{}, .Bad_Format }
				out.wpe = sl; out.wpe_off = td.f16_offset
			case .Ln_F_Weight:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				out.ln_f_w = sl; out.ln_f_w_off = td.f16_offset
			case .Ln_F_Bias:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				out.ln_f_b = sl; out.ln_f_b_off = td.f16_offset
			case .Invalid, .Wte_Weight, .Ln1_Weight, .Ln1_Bias, .Attn_C_Attn_Weight, .Attn_C_Attn_Bias,
			     .Attn_C_Proj_Weight, .Attn_C_Proj_Bias, .Ln2_Weight, .Ln2_Bias,
			     .Mlp_C_Fc_Weight, .Mlp_C_Fc_Bias, .Mlp_C_Proj_Weight, .Mlp_C_Proj_Bias:
				return Mapped_Weights{}, .Bad_Format
			}
			continue
		}

		if int(td.layer) >= len(out.layers) {
			return Mapped_Weights{}, .Bad_Format
		}
		lw := &out.layers[int(td.layer)]
		switch td.kind {
		case .Attn_C_Attn_Weight:
			mw, ok_mw := slice_matrix_checked(out.matrices_f16_map, td, 3 * C, C)
			if !ok_mw { return Mapped_Weights{}, .Bad_Format }
			lw.c_attn_w = mw
		case .Attn_C_Proj_Weight:
			mw, ok_mw := slice_matrix_checked(out.matrices_f16_map, td, C, C)
			if !ok_mw { return Mapped_Weights{}, .Bad_Format }
			lw.c_proj_w = mw
		case .Mlp_C_Fc_Weight:
			mw, ok_mw := slice_matrix_checked(out.matrices_f16_map, td, I, C)
			if !ok_mw { return Mapped_Weights{}, .Bad_Format }
			lw.mlp_fc_w = mw
		case .Mlp_C_Proj_Weight:
			mw, ok_mw := slice_matrix_checked(out.matrices_f16_map, td, C, I)
			if !ok_mw { return Mapped_Weights{}, .Bad_Format }
			lw.mlp_proj_w = mw
		case .Ln1_Weight, .Ln1_Bias, .Attn_C_Attn_Bias, .Attn_C_Proj_Bias,
		     .Ln2_Weight, .Ln2_Bias, .Mlp_C_Fc_Bias, .Mlp_C_Proj_Bias:
			if td.dtype != .F16 {
				return Mapped_Weights{}, .Bad_Format
			}
			sl, ok_sl := slice_f16_checked(out.matrices_f16_map, td.f16_offset, td.numel)
			if !ok_sl {
				return Mapped_Weights{}, .Bad_Format
			}
			switch td.kind {
			case .Ln1_Weight:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.ln1_w = sl; lw.ln1_w_off = td.f16_offset
			case .Ln1_Bias:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.ln1_b = sl; lw.ln1_b_off = td.f16_offset
			case .Attn_C_Attn_Bias:
				if td.numel != 3 * C { return Mapped_Weights{}, .Bad_Format }
				lw.c_attn_b = sl; lw.c_attn_b_off = td.f16_offset
			case .Attn_C_Proj_Bias:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.c_proj_b = sl; lw.c_proj_b_off = td.f16_offset
			case .Ln2_Weight:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.ln2_w = sl; lw.ln2_w_off = td.f16_offset
			case .Ln2_Bias:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.ln2_b = sl; lw.ln2_b_off = td.f16_offset
			case .Mlp_C_Fc_Bias:
				if td.numel != I { return Mapped_Weights{}, .Bad_Format }
				lw.mlp_fc_b = sl; lw.mlp_fc_b_off = td.f16_offset
			case .Mlp_C_Proj_Bias:
				if td.numel != C { return Mapped_Weights{}, .Bad_Format }
				lw.mlp_proj_b = sl; lw.mlp_proj_b_off = td.f16_offset
			case .Invalid, .Wte_Weight, .Wpe_Weight, .Ln_F_Weight, .Ln_F_Bias,
			     .Attn_C_Attn_Weight, .Attn_C_Proj_Weight, .Mlp_C_Fc_Weight, .Mlp_C_Proj_Weight:
				return Mapped_Weights{}, .Bad_Format
			}
		case .Invalid, .Wte_Weight, .Wpe_Weight, .Ln_F_Weight, .Ln_F_Bias:
			return Mapped_Weights{}, .Bad_Format
		}
	}

	if out.wte_mat.rows == 0 || out.wpe == nil || out.ln_f_w == nil || out.ln_f_b == nil {
		return Mapped_Weights{}, .Bad_Format
	}
	for l in 0 ..< len(out.layers) {
		lw := &out.layers[l]
		if lw.ln1_w == nil || lw.ln1_b == nil || lw.c_attn_w.rows == 0 || lw.c_attn_b == nil ||
		   lw.c_proj_w.rows == 0 || lw.c_proj_b == nil || lw.ln2_w == nil || lw.ln2_b == nil ||
		   lw.mlp_fc_w.rows == 0 || lw.mlp_fc_b == nil || lw.mlp_proj_w.rows == 0 || lw.mlp_proj_b == nil {
			return Mapped_Weights{}, .Bad_Format
		}
	}

	published = true
	return out, .None
}

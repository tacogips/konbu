package zenz

// Lightweight metadata-only validation of <dir>/konbu.weights.
// Reads only the 16 KB header and the small compiled tokenizer section via pread,
// never mapping or loading the weight matrices or allocating inference buffers.

import "core:path/filepath"
import "core:strings"
import "core:sys/posix"

import "konbu:model"
import "konbu:model/bpe"

@(private = "file")
MAX_INSPECT_TOKENIZER_BYTES :: u64(16 * 1024 * 1024)

@(private = "file")
pread_exact :: proc(fd: posix.FD, buf: []u8, offset: u64) -> bool {
	done := 0
	for done < len(buf) {
		rem := len(buf) - done
		n := posix.pread(fd, raw_data(buf[done:]), uint(rem), posix.off_t(offset + u64(done)))
		if n < 0 {
			if posix.errno() == .EINTR {
				continue
			}
			return false
		}
		if n == 0 {
			return false
		}
		done += int(n)
	}
	return true
}

@(private = "file")
section_bounds_ok :: proc(sec: Section_Desc, file_size: u64, page_align_len := false) -> (eff_len: u64, ok: bool) {
	if sec.length == 0 {
		return 0, true
	}
	if sec.offset % PAGE_SIZE != 0 || sec.offset > file_size || sec.length > file_size - sec.offset {
		return 0, false
	}
	eff_len = sec.length
	if page_align_len {
		if sec.length > max(u64) - PAGE_SIZE + 1 {
			return 0, false
		}
		eff_len = align_up(sec.length, PAGE_SIZE)
		if eff_len > file_size - sec.offset {
			return 0, false
		}
	}
	return eff_len, true
}

@(private = "file")
offset_fits :: proc(sec_len: u64, byte_off: u64, numel: u64, elem_size: u64) -> bool {
	if sec_len == 0 || byte_off % elem_size != 0 {
		return false
	}
	if byte_off > sec_len || numel > (sec_len - byte_off) / elem_size {
		return false
	}
	return true
}

// inspect_weights validates <dir>/konbu.weights metadata (header, magic, version, adapter,
// config, section bounds, tensor layout, and compiled BPE tokenizer) without mapping or
// loading weight matrices. Matches open_weights and (when require_f16) open_f16_weights.
inspect_weights :: proc(dir: string, require_f16 := true, allocator := context.allocator) -> model.Error {
	path, perr := filepath.join({dir, "konbu.weights"}, allocator)
	if perr != nil {
		return .Memory
	}
	defer delete(path, allocator)

	cpath, cerr := strings.clone_to_cstring(path, allocator)
	if cerr != nil {
		return .Memory
	}
	defer delete(cpath, allocator)

	fd := posix.open(cpath, {})
	if fd < 0 {
		if posix.errno() == .ENOENT {
			return .Not_Found
		}
		return .Bad_Format
	}
	defer _ = posix.close(fd)

	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || posix.S_ISDIR(st.st_mode) || st.st_size < posix.off_t(PAGE_SIZE) {
		return .Bad_Format
	}
	file_size := u64(st.st_size)

	hdr_buf, herr := make([]u8, int(PAGE_SIZE), allocator)
	if herr != nil {
		return .Memory
	}
	defer delete(hdr_buf, allocator)
	if !pread_exact(fd, hdr_buf, 0) {
		return .Bad_Format
	}

	hdr := (^Weights_Header)(raw_data(hdr_buf))
	if hdr.magic != WEIGHTS_MAGIC || hdr.version != WEIGHTS_VERSION {
		return .Bad_Format
	}
	if cstr_slice(hdr.adapter_name[:]) != ADAPTER_NAME {
		return .Wrong_Model
	}
	if !validate_config(hdr.config) || hdr.tensor_count == 0 || hdr.tensor_count > MAX_TENSORS {
		return .Bad_Format
	}

	engram_len, ok_eng := section_bounds_ok(hdr.sections[SECTION_ENGRAM_F16], file_size, require_f16)
	if !ok_eng {
		return .Bad_Format
	}
	f32_len, ok_f32 := section_bounds_ok(hdr.sections[SECTION_MATRICES_F32], file_size, false)
	if !ok_f32 || f32_len == 0 {
		return .Bad_Format
	}
	f16_len := u64(0)
	if require_f16 {
		ok_f16: bool
		f16_len, ok_f16 = section_bounds_ok(hdr.sections[SECTION_MATRICES_F16], file_size, true)
		if !ok_f16 || f16_len == 0 {
			return .Bad_Format
		}
	}
	tok_sec := hdr.sections[SECTION_TOKENIZER]
	tok_len, ok_tok_sec := section_bounds_ok(tok_sec, file_size, false)
	if !ok_tok_sec || tok_len == 0 || tok_len > MAX_INSPECT_TOKENIZER_BYTES {
		return .Bad_Format
	}

	Layer_Seen :: struct {
		attn_rw, attn_rb, ffn_rw, ffn_rb: bool,
		in_ln, post_ln:                   bool,
		q, k, v, o:                       bool,
		gate, up, down, moe_r:            bool,
		exp_g:                            [MAX_EXPERTS]bool,
		exp_u:                            [MAX_EXPERTS]bool,
		exp_d:                            [MAX_EXPERTS]bool,
	}
	cfg := hdr.config
	seen_layers, lerr := make([]Layer_Seen, int(cfg.num_layers), allocator)
	if lerr != nil {
		return .Memory
	}
	defer delete(seen_layers, allocator)

	has_embed, has_norm := false, false
	has_t2, has_t3, has_t4, has_ev, has_eq, has_ek := false, false, false, false, false, false

	H := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	S := u64(cfg.num_streams)
	KV := u64(cfg.num_kv_heads * cfg.head_dim)
	EW := u64(cfg.engram_dims[0] + cfg.engram_dims[1] + cfg.engram_dims[2])
	GW := u64(cfg.engram_gate_width)

	check_mat :: proc(td: Tensor_Desc, want_numel: u64, f32_len: u64, f16_len: u64, require_f16: bool) -> bool {
		if td.numel != want_numel {
			return false
		}
		if !offset_fits(f32_len, td.f32_offset, td.numel, 4) {
			return false
		}
		if require_f16 {
			if (td.section_mask & SECTION_BIT_MATRICES_F16) == 0 {
				return false
			}
			if !offset_fits(f16_len, td.f16_offset, td.numel, 2) {
				return false
			}
		}
		return true
	}

	for t_idx in 0 ..< int(hdr.tensor_count) {
		td := hdr.tensors[t_idx]
		#partial switch td.kind {
		case .Embed_Tokens:
			if !check_mat(td, u64(cfg.vocab_size) * H, f32_len, f16_len, require_f16) { return .Bad_Format }
			has_embed = true
		case .Final_Norm:
			if !check_mat(td, H, f32_len, f16_len, require_f16) { return .Bad_Format }
			has_norm = true
		case .Engram_Table2:
			if td.numel != u64(cfg.engram_sizes[0]) * u64(cfg.engram_dims[0]) || !offset_fits(engram_len, td.f16_offset, td.numel, 2) { return .Bad_Format }
			has_t2 = true
		case .Engram_Table3:
			if td.numel != u64(cfg.engram_sizes[1]) * u64(cfg.engram_dims[1]) || !offset_fits(engram_len, td.f16_offset, td.numel, 2) { return .Bad_Format }
			has_t3 = true
		case .Engram_Table4:
			if td.numel != u64(cfg.engram_sizes[2]) * u64(cfg.engram_dims[2]) || !offset_fits(engram_len, td.f16_offset, td.numel, 2) { return .Bad_Format }
			has_t4 = true
		case .Engram_Value:
			if !check_mat(td, H * EW, f32_len, f16_len, require_f16) { return .Bad_Format }
			has_ev = true
		case .Engram_Query:
			if !check_mat(td, GW * H, f32_len, f16_len, require_f16) { return .Bad_Format }
			has_eq = true
		case .Engram_Key:
			if !check_mat(td, GW * EW, f32_len, f16_len, require_f16) { return .Bad_Format }
			has_ek = true
		case:
			if td.layer < 0 || int(td.layer) >= len(seen_layers) {
				return .Bad_Format
			}
			ls := &seen_layers[td.layer]
			#partial switch td.kind {
			case .Attn_Router_Weight:
				if !check_mat(td, (2 * S) * (S * H), f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.attn_rw = true
			case .Attn_Router_Bias:
				if !check_mat(td, 2 * S, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.attn_rb = true
			case .Ffn_Router_Weight:
				if !check_mat(td, (2 * S) * (S * H), f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.ffn_rw = true
			case .Ffn_Router_Bias:
				if !check_mat(td, 2 * S, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.ffn_rb = true
			case .Input_Layernorm:
				if !check_mat(td, H, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.in_ln = true
			case .Post_Attn_Layernorm:
				if !check_mat(td, H, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.post_ln = true
			case .Q_Proj:
				if !check_mat(td, H * H, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.q = true
			case .K_Proj:
				if !check_mat(td, KV * H, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.k = true
			case .V_Proj:
				if !check_mat(td, KV * H, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.v = true
			case .O_Proj:
				if !check_mat(td, H * H, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.o = true
			case .Dense_Gate_Proj:
				if !check_mat(td, I * H, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.gate = true
			case .Dense_Up_Proj:
				if !check_mat(td, I * H, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.up = true
			case .Dense_Down_Proj:
				if !check_mat(td, H * I, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.down = true
			case .Moe_Router_Weight:
				if !check_mat(td, u64(cfg.num_experts) * H, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.moe_r = true
			case .Expert_Gate_Proj:
				if td.expert < 0 || u32(td.expert) >= cfg.num_experts || !check_mat(td, I * H, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.exp_g[td.expert] = true
			case .Expert_Up_Proj:
				if td.expert < 0 || u32(td.expert) >= cfg.num_experts || !check_mat(td, I * H, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.exp_u[td.expert] = true
			case .Expert_Down_Proj:
				if td.expert < 0 || u32(td.expert) >= cfg.num_experts || !check_mat(td, H * I, f32_len, f16_len, require_f16) { return .Bad_Format }
				ls.exp_d[td.expert] = true
			case:
				return .Bad_Format
			}
		}
	}

	if !has_embed || !has_norm {
		return .Bad_Format
	}
	if cfg.engram_layer >= 0 {
		if !has_t2 || !has_t3 || !has_t4 || !has_ev || !has_eq || !has_ek {
			return .Bad_Format
		}
	}
	for ls, l_idx in seen_layers {
		if !ls.attn_rw || !ls.attn_rb || !ls.ffn_rw || !ls.ffn_rb ||
		   !ls.in_ln || !ls.post_ln || !ls.q || !ls.k || !ls.v || !ls.o {
			return .Bad_Format
		}
		is_moe := (cfg.moe_layer_mask & (1 << u32(l_idx))) != 0
		if is_moe {
			if !ls.moe_r {
				return .Bad_Format
			}
			for e in 0 ..< int(cfg.num_experts) {
				if !ls.exp_g[e] || !ls.exp_u[e] || !ls.exp_d[e] {
					return .Bad_Format
				}
			}
		} else {
			if !ls.gate || !ls.up || !ls.down {
				return .Bad_Format
			}
		}
	}

	// Read and validate only the small tokenizer section.
	tok_buf, terr := make([]u8, int(tok_len), allocator)
	if terr != nil {
		return .Memory
	}
	defer delete(tok_buf, allocator)
	if !pread_exact(fd, tok_buf, tok_sec.offset) {
		return .Bad_Format
	}
	tok, tok_ok := bpe.open_from_bytes(tok_buf)
	if !tok_ok || tok.hdr.vocab_size != cfg.vocab_size {
		return .Bad_Format
	}
	return .None
}

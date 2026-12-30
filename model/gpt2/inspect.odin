package gpt2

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
offset_fits_f16 :: proc(sec_len: u64, byte_off: u64, numel: u64) -> bool {
	if sec_len == 0 || byte_off % 2 != 0 {
		return false
	}
	if byte_off > sec_len || numel > (sec_len - byte_off) / 2 {
		return false
	}
	return true
}

@(private)
matrix_fits :: proc(sec_len: u64, td: Tensor_Desc, rows, cols: u64) -> bool {
	if rows == 0 || cols == 0 {
		return false
	}
	numel, ok_numel := mul_u64_checked(rows, cols)
	if !ok_numel || td.numel != numel {
		return false
	}
	switch td.dtype {
	case .F16:
		return offset_fits_f16(sec_len, td.f16_offset, td.numel)
	case .Q8_G64:
		if sec_len == 0 || td.f16_offset % 64 != 0 || cols % Q8_GROUP_SIZE != 0 {
			return false
		}
		q_bytes := numel
		q_padded, ok_qp := align_up_checked(q_bytes, 64)
		n_groups, ok_ng := mul_u64_checked(rows, cols / Q8_GROUP_SIZE)
		sb_bytes, ok_sb := mul_u64_checked(n_groups, 2)
		sb_padded, ok_sbp := align_up_checked(sb_bytes, 64)
		if !ok_qp || !ok_ng || !ok_sb || !ok_sbp {
			return false
		}
		if td.f16_offset > sec_len {
			return false
		}
		rem := sec_len - td.f16_offset
		if q_padded > rem || sb_padded > rem - q_padded || sb_bytes > rem - q_padded - sb_padded {
			return false
		}
		return true
	case .Q6_G64:
		if sec_len == 0 || td.f16_offset % 64 != 0 || cols % Q6_GROUP_SIZE != 0 {
			return false
		}
		n_groups, ok_ng := mul_u64_checked(rows, cols / Q6_GROUP_SIZE)
		q_bytes, ok_qb := mul_u64_checked(n_groups, Q6_GROUP_BYTES)
		q_padded, ok_qp := align_up_checked(q_bytes, 64)
		sb_bytes, ok_sb := mul_u64_checked(n_groups, 2)
		sb_padded, ok_sbp := align_up_checked(sb_bytes, 64)
		if !ok_ng || !ok_qb || !ok_qp || !ok_sb || !ok_sbp {
			return false
		}
		if td.f16_offset > sec_len {
			return false
		}
		rem := sec_len - td.f16_offset
		if q_padded > rem || sb_padded > rem - q_padded || sb_bytes > rem - q_padded - sb_padded {
			return false
		}
		return true
	case:
		return false
	}
}

// inspect_weights validates <dir>/konbu.weights metadata (header, magic, version, adapter,
// config, section bounds, tensor layout for both F16 and Q8_G64, and compiled BPE tokenizer)
// without mapping or loading weight matrices. Matches open_weights.
inspect_weights :: proc(dir: string, allocator := context.allocator) -> model.Error {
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
	if !validate_config(hdr.config) || hdr.tensor_count == 0 || int(hdr.tensor_count) > MAX_TENSORS {
		return .Bad_Format
	}

	f16_len, ok_f16 := section_bounds_ok(hdr.sections[SECTION_MATRICES_F16], file_size, true)
	if !ok_f16 || f16_len == 0 {
		return .Bad_Format
	}
	tok_sec := hdr.sections[SECTION_TOKENIZER]
	tok_len, ok_tok_sec := section_bounds_ok(tok_sec, file_size, false)
	if !ok_tok_sec || tok_len == 0 || tok_len > MAX_INSPECT_TOKENIZER_BYTES {
		return .Bad_Format
	}

	Layer_Seen :: struct {
		ln1_w, ln1_b:         bool,
		c_attn_w, c_attn_b:   bool,
		c_proj_w, c_proj_b:   bool,
		ln2_w, ln2_b:         bool,
		mlp_fc_w, mlp_fc_b:   bool,
		mlp_proj_w, mlp_proj_b: bool,
	}
	cfg := hdr.config
	seen_layers, lerr := make([]Layer_Seen, int(cfg.num_layers), allocator)
	if lerr != nil {
		return .Memory
	}
	defer delete(seen_layers, allocator)

	has_wte, has_wpe, has_lnf_w, has_lnf_b := false, false, false, false

	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	M := u64(cfg.max_seq)

	for ti in 0 ..< int(hdr.tensor_count) {
		td := hdr.tensors[ti]
		if td.layer < 0 {
			if td.kind == .Wte_Weight {
				if !matrix_fits(f16_len, td, V, C) { return .Bad_Format }
				has_wte = true
				continue
			}
			if td.dtype != .F16 {
				return .Bad_Format
			}
			switch td.kind {
			case .Wpe_Weight:
				if td.numel != M * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				has_wpe = true
			case .Ln_F_Weight:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				has_lnf_w = true
			case .Ln_F_Bias:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				has_lnf_b = true
			case .Invalid, .Wte_Weight, .Ln1_Weight, .Ln1_Bias, .Attn_C_Attn_Weight, .Attn_C_Attn_Bias,
			     .Attn_C_Proj_Weight, .Attn_C_Proj_Bias, .Ln2_Weight, .Ln2_Bias,
			     .Mlp_C_Fc_Weight, .Mlp_C_Fc_Bias, .Mlp_C_Proj_Weight, .Mlp_C_Proj_Bias:
				return .Bad_Format
			}
			continue
		}

		if int(td.layer) >= len(seen_layers) {
			return .Bad_Format
		}
		ls := &seen_layers[int(td.layer)]
		switch td.kind {
		case .Attn_C_Attn_Weight:
			if !matrix_fits(f16_len, td, 3 * C, C) { return .Bad_Format }
			ls.c_attn_w = true
		case .Attn_C_Proj_Weight:
			if !matrix_fits(f16_len, td, C, C) { return .Bad_Format }
			ls.c_proj_w = true
		case .Mlp_C_Fc_Weight:
			if !matrix_fits(f16_len, td, I, C) { return .Bad_Format }
			ls.mlp_fc_w = true
		case .Mlp_C_Proj_Weight:
			if !matrix_fits(f16_len, td, C, I) { return .Bad_Format }
			ls.mlp_proj_w = true
		case .Ln1_Weight:
			if td.dtype != .F16 || td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			ls.ln1_w = true
		case .Ln1_Bias:
			if td.dtype != .F16 || td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			ls.ln1_b = true
		case .Attn_C_Attn_Bias:
			if td.dtype != .F16 || td.numel != 3 * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			ls.c_attn_b = true
		case .Attn_C_Proj_Bias:
			if td.dtype != .F16 || td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			ls.c_proj_b = true
		case .Ln2_Weight:
			if td.dtype != .F16 || td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			ls.ln2_w = true
		case .Ln2_Bias:
			if td.dtype != .F16 || td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			ls.ln2_b = true
		case .Mlp_C_Fc_Bias:
			if td.dtype != .F16 || td.numel != I || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			ls.mlp_fc_b = true
		case .Mlp_C_Proj_Bias:
			if td.dtype != .F16 || td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			ls.mlp_proj_b = true
		case .Invalid, .Wte_Weight, .Wpe_Weight, .Ln_F_Weight, .Ln_F_Bias:
			return .Bad_Format
		}
	}

	if !has_wte || !has_wpe || !has_lnf_w || !has_lnf_b {
		return .Bad_Format
	}
	for ls in seen_layers {
		if !ls.ln1_w || !ls.ln1_b || !ls.c_attn_w || !ls.c_attn_b ||
		   !ls.c_proj_w || !ls.c_proj_b || !ls.ln2_w || !ls.ln2_b ||
		   !ls.mlp_fc_w || !ls.mlp_fc_b || !ls.mlp_proj_w || !ls.mlp_proj_b {
			return .Bad_Format
		}
	}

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

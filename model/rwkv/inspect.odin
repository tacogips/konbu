package rwkv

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

// inspect_weights validates <dir>/konbu.weights metadata (header, magic, version, adapter,
// config, section bounds, tensor layout, and compiled BPE tokenizer) without mapping or
// loading weight matrices. Matches open_weights.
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
	if !validate_config(hdr.config) || hdr.tensor_count == 0 || hdr.tensor_count > MAX_TENSORS {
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
		ln1_w, ln1_b, ln2_w, ln2_b:    bool,
		xr, xw, xk, xv, xa, xg:        bool,
		w0, w1, w2, a0, a1, a2:        bool,
		v0, v1, v2, g1, g2:            bool,
		kk, ka, rk:                    bool,
		rec, key, val, out:            bool,
		lnx_w, lnx_b, fxk, fkey, fval: bool,
	}
	cfg := hdr.config
	seen_layers, lerr := make([]Layer_Seen, int(cfg.num_layers), allocator)
	if lerr != nil {
		return .Memory
	}
	defer delete(seen_layers, allocator)

	has_emb, has_ln0_w, has_ln0_b, has_lno_w, has_lno_b, has_head := false, false, false, false, false, false

	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	Rw := u64(cfg.decay_lora)
	Ra := u64(cfg.a_lora)
	Rv := u64(cfg.v_lora)
	Rg := u64(cfg.g_lora)

	for t_idx in 0 ..< int(hdr.tensor_count) {
		td := hdr.tensors[t_idx]
		#partial switch td.kind {
		case .Embed_Tokens:
			if td.numel != V * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			has_emb = true
		case .Ln_Out_Weight:
			if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			has_lno_w = true
		case .Ln_Out_Bias:
			if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			has_lno_b = true
		case .Head_Weight:
			if td.numel != V * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			has_head = true
		case .Ln0_Weight:
			if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			has_ln0_w = true
		case .Ln0_Bias:
			if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
			has_ln0_b = true
		case:
			if td.layer < 0 || int(td.layer) >= len(seen_layers) {
				return .Bad_Format
			}
			ls := &seen_layers[td.layer]
			#partial switch td.kind {
			case .Ln1_Weight:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.ln1_w = true
			case .Ln1_Bias:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.ln1_b = true
			case .Ln2_Weight:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.ln2_w = true
			case .Ln2_Bias:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.ln2_b = true
			case .Att_Xr:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.xr = true
			case .Att_Xw:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.xw = true
			case .Att_Xk:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.xk = true
			case .Att_Xv:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.xv = true
			case .Att_Xa:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.xa = true
			case .Att_Xg:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.xg = true
			case .Att_W0:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.w0 = true
			case .Att_W1:
				if td.numel != Rw * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.w1 = true
			case .Att_W2:
				if td.numel != C * Rw || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.w2 = true
			case .Att_A0:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.a0 = true
			case .Att_A1:
				if td.numel != Ra * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.a1 = true
			case .Att_A2:
				if td.numel != C * Ra || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.a2 = true
			case .Att_V0:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.v0 = true
			case .Att_V1:
				if td.numel != Rv * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.v1 = true
			case .Att_V2:
				if td.numel != C * Rv || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.v2 = true
			case .Att_G1:
				if td.numel != Rg * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.g1 = true
			case .Att_G2:
				if td.numel != C * Rg || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.g2 = true
			case .Att_Kk:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.kk = true
			case .Att_Ka:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.ka = true
			case .Att_Rk:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.rk = true
			case .Att_Receptance:
				if td.numel != C * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.rec = true
			case .Att_Key:
				if td.numel != C * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.key = true
			case .Att_Value:
				if td.numel != C * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.val = true
			case .Att_Output:
				if td.numel != C * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.out = true
			case .Att_LnX_Weight:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.lnx_w = true
			case .Att_LnX_Bias:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.lnx_b = true
			case .Ffn_Xk:
				if td.numel != C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.fxk = true
			case .Ffn_Key:
				if td.numel != I * C || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.fkey = true
			case .Ffn_Value:
				if td.numel != C * I || !offset_fits_f16(f16_len, td.f16_offset, td.numel) { return .Bad_Format }
				ls.fval = true
			case:
				return .Bad_Format
			}
		}
	}

	if !has_emb || !has_ln0_w || !has_ln0_b || !has_lno_w || !has_lno_b || !has_head {
		return .Bad_Format
	}
	for ls, l_idx in seen_layers {
		if !ls.ln1_w || !ls.ln1_b || !ls.ln2_w || !ls.ln2_b ||
		   !ls.xr || !ls.xw || !ls.xk || !ls.xv || !ls.xa || !ls.xg ||
		   !ls.w0 || !ls.w1 || !ls.w2 || !ls.a0 || !ls.a1 || !ls.a2 ||
		   !ls.g1 || !ls.g2 || !ls.kk || !ls.ka || !ls.rk ||
		   !ls.rec || !ls.key || !ls.val || !ls.out ||
		   !ls.lnx_w || !ls.lnx_b || !ls.fxk || !ls.fkey || !ls.fval {
			return .Bad_Format
		}
		if l_idx > 0 && (!ls.v0 || !ls.v1 || !ls.v2) {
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

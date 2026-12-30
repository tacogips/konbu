package gpt2

// Converter from HuggingFace GPT-2 safetensors (or genmai-quantized-out-in 8-bit
// group-64 safetensors) + compiled BPE table into page-aligned konbu.weights.

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"

@(private = "file")
bf16_to_f32_checked :: proc(bits: u16) -> (f32, bool) {
	u := u32(bits) << 16
	v := transmute(f32)u
	if math.is_nan(v) || math.is_inf(v, 0) {
		return 0, false
	}
	return v, true
}

@(private = "file")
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

// parse_config_json parses a HuggingFace GPT-2 config.json into Model_Config.
parse_config_json :: proc(data: []u8, allocator := context.allocator) -> (Model_Config, bool) {
	jval, jerr := json.parse(data, .JSON, true, allocator)
	if jerr != .None {
		return {}, false
	}
	defer json.destroy_value(jval, allocator)
	obj, is_obj := jval.(json.Object)
	if !is_obj {
		return {}, false
	}
	get_u32 :: proc(obj: json.Object, key: string) -> (u32, bool) {
		v, ok := obj[key]
		if !ok { return 0, false }
		#partial switch iv in v {
		case json.Integer:
			if iv <= 0 || iv > i64(max(u32)) { return 0, false }
			return u32(iv), true
		}
		return 0, false
	}

	vocab, ok_v := get_u32(obj, "vocab_size")
	embd, ok_c := get_u32(obj, "n_embd")
	layers, ok_l := get_u32(obj, "n_layer")
	heads, ok_h := get_u32(obj, "n_head")
	if !ok_v || !ok_c || !ok_l || !ok_h || embd % heads != 0 {
		return {}, false
	}
	inner, ok_i := get_u32(obj, "n_inner")
	if !ok_i {
		inner, ok_i = get_u32(obj, "feed_forward_length")
	}
	if !ok_i {
		inner = 4 * embd
	}
	max_seq, ok_m := get_u32(obj, "n_positions")
	if !ok_m {
		max_seq, ok_m = get_u32(obj, "n_ctx")
	}
	if !ok_m {
		max_seq = 1024
	}
	eps := f32(1e-5)
	if ev, ok_e := obj["layer_norm_epsilon"]; ok_e {
		#partial switch fv in ev {
		case json.Float:
			eps = f32(fv)
		}
	}
	cfg := Model_Config{
		vocab_size        = vocab,
		hidden_size       = embd,
		intermediate_size = inner,
		num_layers        = layers,
		num_heads         = heads,
		head_dim          = embd / heads,
		max_seq           = max_seq,
		norm_eps          = eps,
	}
	if !validate_config(cfg) {
		return {}, false
	}
	return cfg, true
}

@(private = "file")
Raw_Tensor_Spec :: struct {
	name:      string,
	kind:      Tensor_Kind,
	dtype:     Storage_Dtype,
	layer:     i16,
	numel:     u64,
	transpose: bool,
	src_rows:  u64, // for transpose: [src_rows, src_cols] -> [src_cols, src_rows]; for Q8_G64: [out_rows, in_cols]
	src_cols:  u64,
}

@(private = "file")
build_tensor_specs :: proc(cfg: Model_Config, is_q8_format: bool, allocator: runtime.Allocator) -> ([dynamic]Raw_Tensor_Spec, bool) {
	specs := make([dynamic]Raw_Tensor_Spec, 0, int(cfg.num_layers) * 12 + 4, allocator)
	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	M := u64(cfg.max_seq)
	pfx := "" if is_q8_format else "transformer."

	add :: proc(specs: ^[dynamic]Raw_Tensor_Spec, name: string, kind: Tensor_Kind, layer: i16, numel: u64) {
		append(specs, Raw_Tensor_Spec{name = name, kind = kind, dtype = .F16, layer = layer, numel = numel})
	}
	add_mat :: proc(specs: ^[dynamic]Raw_Tensor_Spec, name: string, kind: Tensor_Kind, layer: i16, out_rows, in_cols: u64, is_q8: bool) {
		if is_q8 {
			append(specs, Raw_Tensor_Spec{
				name     = name,
				kind     = kind,
				dtype    = .Q8_G64,
				layer    = layer,
				numel    = out_rows * in_cols,
				src_rows = out_rows,
				src_cols = in_cols,
			})
		} else {
			append(specs, Raw_Tensor_Spec{
				name      = name,
				kind      = kind,
				dtype     = .F16,
				layer     = layer,
				numel     = in_cols * out_rows,
				transpose = true,
				src_rows  = in_cols,
				src_cols  = out_rows,
			})
		}
	}

	add(&specs, fmt.aprintf("%swte.weight", pfx, allocator = allocator), .Wte_Weight, -1, V * C)
	add(&specs, fmt.aprintf("%swpe.weight", pfx, allocator = allocator), .Wpe_Weight, -1, M * C)
	add(&specs, fmt.aprintf("%sln_f.weight", pfx, allocator = allocator), .Ln_F_Weight, -1, C)
	add(&specs, fmt.aprintf("%sln_f.bias", pfx, allocator = allocator), .Ln_F_Bias, -1, C)

	for l in 0 ..< int(cfg.num_layers) {
		li := i16(l)
		add(&specs, fmt.aprintf("%sh.%d.ln_1.weight", pfx, l, allocator = allocator), .Ln1_Weight, li, C)
		add(&specs, fmt.aprintf("%sh.%d.ln_1.bias", pfx, l, allocator = allocator), .Ln1_Bias, li, C)
		add_mat(&specs, fmt.aprintf("%sh.%d.attn.c_attn.weight", pfx, l, allocator = allocator), .Attn_C_Attn_Weight, li, 3 * C, C, is_q8_format)
		add(&specs, fmt.aprintf("%sh.%d.attn.c_attn.bias", pfx, l, allocator = allocator), .Attn_C_Attn_Bias, li, 3 * C)
		add_mat(&specs, fmt.aprintf("%sh.%d.attn.c_proj.weight", pfx, l, allocator = allocator), .Attn_C_Proj_Weight, li, C, C, is_q8_format)
		add(&specs, fmt.aprintf("%sh.%d.attn.c_proj.bias", pfx, l, allocator = allocator), .Attn_C_Proj_Bias, li, C)
		add(&specs, fmt.aprintf("%sh.%d.ln_2.weight", pfx, l, allocator = allocator), .Ln2_Weight, li, C)
		add(&specs, fmt.aprintf("%sh.%d.ln_2.bias", pfx, l, allocator = allocator), .Ln2_Bias, li, C)
		add_mat(&specs, fmt.aprintf("%sh.%d.mlp.c_fc.weight", pfx, l, allocator = allocator), .Mlp_C_Fc_Weight, li, I, C, is_q8_format)
		add(&specs, fmt.aprintf("%sh.%d.mlp.c_fc.bias", pfx, l, allocator = allocator), .Mlp_C_Fc_Bias, li, I)
		add_mat(&specs, fmt.aprintf("%sh.%d.mlp.c_proj.weight", pfx, l, allocator = allocator), .Mlp_C_Proj_Weight, li, C, I, is_q8_format)
		add(&specs, fmt.aprintf("%sh.%d.mlp.c_proj.bias", pfx, l, allocator = allocator), .Mlp_C_Proj_Bias, li, C)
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

// convert_safetensors converts HuggingFace GPT-2 safetensors (or genmai-quantized-out-in
// 8-bit safetensors) + compiled BPE table into a page-aligned konbu.weights file.
// `quant_mode` (or legacy `quantize_q8 = true`) controls layer linear matrix quantization
// (`.F16`, `.Q8_G64`, or `.Q6_G64`); `quantize_wte_q8` quantizes `wte.weight` to `Q8_G64`.
convert_safetensors :: proc(
	safetensors_path: string,
	tok_blob: []u8,
	cfg: Model_Config,
	model_name: string,
	source_sha256: [32]u8,
	out_path: string,
	allocator := context.allocator,
	quantize_q8 := false,
	quant_mode := Quant_Mode.None,
	quantize_wte_q8 := false,
) -> (stats: Convert_Stats, err_msg: string, ok: bool) {
	if !validate_config(cfg) {
		return {}, fmt.aprintf("invalid gpt2 model config", allocator = allocator), false
	}
	eff_qmode := quant_mode
	if eff_qmode == .None && quantize_q8 {
		eff_qmode = .Q8_G64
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
	if hdr_len == 0 || hdr_len > u64(len(sf_data)) - 8 {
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

	// Auto-detect genmai-quantized-out-in 8-bit group-64 format from __metadata__.
	is_q8_format := false
	if mv, has_meta := jobj["__metadata__"]; has_meta {
		if mobj, is_mobj := mv.(json.Object); is_mobj {
			if fv, has_fmt := mobj["format"]; has_fmt {
				if fs, is_fs := fv.(json.String); is_fs && fs == "genmai-quantized-out-in" {
					b_str := ""
					g_str := ""
					if bv, ok_b := mobj["bits"]; ok_b {
						if bs, ok_bs := bv.(json.String); ok_bs { b_str = bs }
					}
					if gv, ok_g := mobj["group_size"]; ok_g {
						if gs, ok_gs := gv.(json.String); ok_gs { g_str = gs }
					}
					if b_str != "8" || g_str != "64" {
						return {}, fmt.aprintf("unsupported quantized metadata bits=%q group_size=%q", b_str, g_str, allocator = allocator), false
					}
					is_q8_format = true
				}
			}
		}
	}

	specs, specs_ok := build_tensor_specs(cfg, is_q8_format, allocator)
	defer destroy_tensor_specs(&specs, allocator)
	if !specs_ok {
		return {}, fmt.aprintf("too many tensors for header (%d > %d)", len(specs), MAX_TENSORS, allocator = allocator), false
	}

	Sf_Entry :: struct {
		dtype:        string,
		start:        u64,
		end:          u64,
		scales_dtype: string,
		scales_start: u64,
		scales_end:   u64,
		biases_dtype: string,
		biases_start: u64,
		biases_end:   u64,
	}
	entries := make([]Sf_Entry, len(specs), allocator)
	defer delete(entries, allocator)

	lookup_sf :: proc(jobj: json.Object, data_len: u64, name: string, expect_bytes: u64, allow_u32: bool) -> (dtype: string, start, end: u64, ok: bool) {
		tv, found := jobj[name]
		if !found { return "", 0, 0, false }
		tobj, is_tobj := tv.(json.Object)
		if !is_tobj { return "", 0, 0, false }
		dt_val, ok_dt := tobj["dtype"]
		dt_str, is_str := dt_val.(json.String)
		if !ok_dt || !is_str { return "", 0, 0, false }
		if allow_u32 {
			if dt_str != "U32" { return "", 0, 0, false }
		} else {
			if dt_str != "BF16" && dt_str != "F32" && dt_str != "F16" { return "", 0, 0, false }
		}
		offs_val, ok_offs := tobj["data_offsets"]
		offs_arr, is_arr := offs_val.(json.Array)
		if !ok_offs || !is_arr || len(offs_arr) != 2 { return "", 0, 0, false }
		s_int, ok_s := offs_arr[0].(json.Integer)
		e_int, ok_e := offs_arr[1].(json.Integer)
		if !ok_s || !ok_e || s_int < 0 || e_int < s_int || u64(e_int) > data_len { return "", 0, 0, false }
		got_bytes := u64(e_int - s_int)
		want_bytes := expect_bytes
		if !allow_u32 {
			elem_bytes := u64(4) if dt_str == "F32" else u64(2)
			want_bytes = expect_bytes * elem_bytes
		}
		if got_bytes != want_bytes { return "", 0, 0, false }
		return dt_str, u64(s_int), u64(e_int), true
	}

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
		if sp.dtype == .Q8_G64 {
			if sp.src_cols % Q8_GROUP_SIZE != 0 {
				return {}, fmt.aprintf("Q8_G64 cols %d not divisible by %d for %q", sp.src_cols, Q8_GROUP_SIZE, sp.name, allocator = allocator), false
			}
			dt, s, e, ok_w := lookup_sf(jobj, u64(len(data_base)), sp.name, sp.numel, true)
			if !ok_w {
				return {}, fmt.aprintf("missing or invalid Q8 tensor %q", sp.name, allocator = allocator), false
			}
			n_groups := sp.src_rows * (sp.src_cols / Q8_GROUP_SIZE)
			sc_name := fmt.aprintf("%s.scales", sp.name, allocator = allocator)
			defer delete(sc_name, allocator)
			bi_name := fmt.aprintf("%s.biases", sp.name, allocator = allocator)
			defer delete(bi_name, allocator)
			sdt, ss, se, ok_sc := lookup_sf(jobj, u64(len(data_base)), sc_name, n_groups, false)
			bdt, bs, be, ok_bi := lookup_sf(jobj, u64(len(data_base)), bi_name, n_groups, false)
			if !ok_sc || !ok_bi {
				return {}, fmt.aprintf("missing or invalid Q8 scales/biases for %q", sp.name, allocator = allocator), false
			}
			entries[idx] = Sf_Entry{
				dtype = dt, start = s, end = e,
				scales_dtype = sdt, scales_start = ss, scales_end = se,
				biases_dtype = bdt, biases_start = bs, biases_end = be,
			}
			if eff_qmode == .Q6_G64 {
				hdr.tensors[idx] = Tensor_Desc{
					layer      = sp.layer,
					kind       = sp.kind,
					dtype      = .Q6_G64,
					numel      = sp.numel,
					f16_offset = f16_cursor,
				}
				q_padded := align_up(n_groups * Q6_GROUP_BYTES, 64)
				sb_padded := align_up(n_groups * 2, 64)
				f16_cursor += q_padded + sb_padded + sb_padded
			} else {
				hdr.tensors[idx] = Tensor_Desc{
					layer      = sp.layer,
					kind       = sp.kind,
					dtype      = .Q8_G64,
					numel      = sp.numel,
					f16_offset = f16_cursor,
				}
				q_padded := align_up(sp.numel, 64)
				sb_padded := align_up(n_groups * 2, 64)
				f16_cursor += q_padded + sb_padded + sb_padded
			}
		} else {
			dt, s, e, ok_w := lookup_sf(jobj, u64(len(data_base)), sp.name, sp.numel, false)
			if !ok_w {
				return {}, fmt.aprintf("missing or invalid F16/F32/BF16 tensor %q", sp.name, allocator = allocator), false
			}
			entries[idx] = Sf_Entry{dtype = dt, start = s, end = e}
			if quantize_wte_q8 && sp.kind == .Wte_Weight {
				if u64(cfg.hidden_size) % Q8_GROUP_SIZE != 0 {
					return {}, fmt.aprintf("quantize_wte_q8 hidden_size %d not divisible by %d", cfg.hidden_size, Q8_GROUP_SIZE, allocator = allocator), false
				}
				n_groups := u64(cfg.vocab_size) * (u64(cfg.hidden_size) / Q8_GROUP_SIZE)
				hdr.tensors[idx] = Tensor_Desc{
					layer      = sp.layer,
					kind       = sp.kind,
					dtype      = .Q8_G64,
					numel      = sp.numel,
					f16_offset = f16_cursor,
				}
				q_padded := align_up(sp.numel, 64)
				sb_padded := align_up(n_groups * 2, 64)
				f16_cursor += q_padded + sb_padded + sb_padded
			} else if eff_qmode == .Q6_G64 && sp.transpose {
				if sp.src_rows % Q6_GROUP_SIZE != 0 {
					return {}, fmt.aprintf("quantize_q6 in_cols %d not divisible by %d for %q", sp.src_rows, Q6_GROUP_SIZE, sp.name, allocator = allocator), false
				}
				n_groups := sp.src_cols * (sp.src_rows / Q6_GROUP_SIZE)
				hdr.tensors[idx] = Tensor_Desc{
					layer      = sp.layer,
					kind       = sp.kind,
					dtype      = .Q6_G64,
					numel      = sp.numel,
					f16_offset = f16_cursor,
				}
				q_padded := align_up(n_groups * Q6_GROUP_BYTES, 64)
				sb_padded := align_up(n_groups * 2, 64)
				f16_cursor += q_padded + sb_padded + sb_padded
			} else if eff_qmode == .Q8_G64 && sp.transpose {
				if sp.src_rows % Q8_GROUP_SIZE != 0 {
					return {}, fmt.aprintf("quantize_q8 in_cols %d not divisible by %d for %q", sp.src_rows, Q8_GROUP_SIZE, sp.name, allocator = allocator), false
				}
				n_groups := sp.src_cols * (sp.src_rows / Q8_GROUP_SIZE)
				hdr.tensors[idx] = Tensor_Desc{
					layer      = sp.layer,
					kind       = sp.kind,
					dtype      = .Q8_G64,
					numel      = sp.numel,
					f16_offset = f16_cursor,
				}
				q_padded := align_up(sp.numel, 64)
				sb_padded := align_up(n_groups * 2, 64)
				f16_cursor += q_padded + sb_padded + sb_padded
			} else {
				hdr.tensors[idx] = Tensor_Desc{
					layer      = sp.layer,
					kind       = sp.kind,
					dtype      = .F16,
					numel      = sp.numel,
					f16_offset = f16_cursor,
				}
				f16_cursor = align_up(f16_cursor + sp.numel * 2, 64)
			}
		}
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
	q8_scratch := make([dynamic]u8, 0, 1 << 20, allocator)
	defer delete(q8_scratch)
	sc_scratch := make([dynamic]f16, 0, 1 << 16, allocator)
	defer delete(sc_scratch)
	bi_scratch := make([dynamic]f16, 0, 1 << 16, allocator)
	defer delete(bi_scratch)

	read_val :: proc(raw: []u8, dtype: string, idx: int) -> (f32, bool) {
		if dtype == "BF16" {
			bits := u16(raw[idx * 2]) | (u16(raw[idx * 2 + 1]) << 8)
			return bf16_to_f32_checked(bits)
		} else if dtype == "F16" {
			bits := u16(raw[idx * 2]) | (u16(raw[idx * 2 + 1]) << 8)
			h := transmute(f16)bits
			v := f32(h)
			if math.is_nan(v) || math.is_inf(v, 0) {
				return 0, false
			}
			return v, true
		}
		bits := u32(raw[idx * 4]) | (u32(raw[idx * 4 + 1]) << 8) |
			(u32(raw[idx * 4 + 2]) << 16) | (u32(raw[idx * 4 + 3]) << 24)
		v := transmute(f32)bits
		if math.is_nan(v) || math.is_inf(v, 0) {
			return 0, false
		}
		return v, true
	}

	rounded_total := u64(0)
	written := u64(0)
	for sp, idx in specs {
		ent := entries[idx]
		if sp.dtype == .Q8_G64 {
			q_raw := data_base[ent.start:ent.end]
			n_groups := sp.src_rows * (sp.src_cols / Q8_GROUP_SIZE)
			sc_raw := data_base[ent.scales_start:ent.scales_end]
			bi_raw := data_base[ent.biases_start:ent.biases_end]

			if eff_qmode == .Q6_G64 {
				// Re-quantize pre-quantized 8-bit group-64 tensor [N, K] to Q6_G64.
				N := int(sp.src_rows)
				K := int(sp.src_cols)
				n_groups_row := K / Q6_GROUP_SIZE
				q_total_bytes := int(n_groups) * Q6_GROUP_BYTES
				resize(&q8_scratch, q_total_bytes)
				resize(&sc_scratch, int(n_groups))
				resize(&bi_scratch, int(n_groups))
				grp_vals: [Q6_GROUP_SIZE]f32
				q_vals: [Q6_GROUP_SIZE]u8
				for n in 0 ..< N {
					for g in 0 ..< n_groups_row {
						gi := n * n_groups_row + g
						s_in, s_ok := read_val(sc_raw, ent.scales_dtype, gi)
						b_in, b_ok := read_val(bi_raw, ent.biases_dtype, gi)
						if !s_ok || !b_ok {
							return {}, fmt.aprintf("non-finite scale/bias in %q", sp.name, allocator = allocator), false
						}
						k0 := g * Q6_GROUP_SIZE
						w_min := f32(0)
						w_max := f32(0)
						for j in 0 ..< Q6_GROUP_SIZE {
							v := f32(q_raw[n * K + k0 + j]) * s_in + b_in
							grp_vals[j] = v
							if j == 0 || v < w_min { w_min = v }
							if j == 0 || v > w_max { w_max = v }
						}
						sc_f32 := (w_max - w_min) / 63.0
						sc_h, _, sc_ok := f32_to_f16_checked(sc_f32)
						bi_h, _, bi_ok := f32_to_f16_checked(w_min)
						if !sc_ok || !bi_ok {
							return {}, fmt.aprintf("out-of-range q6 scale/bias in %q", sp.name, allocator = allocator), false
						}
						sc_eff := f32(sc_h)
						bi_eff := f32(bi_h)
						sc_scratch[gi] = sc_h
						bi_scratch[gi] = bi_h
						for j in 0 ..< Q6_GROUP_SIZE {
							q := 0
							if sc_eff > 0 {
								q = int(math.round(f64((grp_vals[j] - bi_eff) / sc_eff)))
								q = clamp(q, 0, 63)
							}
							q_vals[j] = u8(q)
							if f32(q) * sc_eff + bi_eff != grp_vals[j] {
								rounded_total += 1
							}
						}
						pack_q6_group(q_vals, q8_scratch[gi * Q6_GROUP_BYTES : (gi + 1) * Q6_GROUP_BYTES])
					}
				}
				if !write_all_fd(fd, q8_scratch[:q_total_bytes]) {
					return {}, fmt.aprintf("failed writing quantized q6 tensor %q", sp.name, allocator = allocator), false
				}
				written += u64(q_total_bytes)
				q_pad := align_up(written, 64) - written
				if !write_zero_pad(fd, q_pad) {
					return {}, fmt.aprintf("failed padding quantized q6 tensor %q", sp.name, allocator = allocator), false
				}
				written += q_pad

				if !write_all_fd(fd, mem.slice_to_bytes(sc_scratch[:int(n_groups)])) {
					return {}, fmt.aprintf("failed writing quantized q6 scales %q", sp.name, allocator = allocator), false
				}
				written += n_groups * 2
				sc_pad := align_up(written, 64) - written
				if !write_zero_pad(fd, sc_pad) {
					return {}, fmt.aprintf("failed padding quantized q6 scales %q", sp.name, allocator = allocator), false
				}
				written += sc_pad

				if !write_all_fd(fd, mem.slice_to_bytes(bi_scratch[:int(n_groups)])) {
					return {}, fmt.aprintf("failed writing quantized q6 biases %q", sp.name, allocator = allocator), false
				}
				written += n_groups * 2
				bi_pad := align_up(written, 64) - written
				if !write_zero_pad(fd, bi_pad) {
					return {}, fmt.aprintf("failed padding quantized q6 biases %q", sp.name, allocator = allocator), false
				}
				written += bi_pad
				continue
			}

			if !write_all_fd(fd, q_raw) {
				return {}, fmt.aprintf("failed writing q8 tensor %q", sp.name, allocator = allocator), false
			}
			written += sp.numel
			q_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, q_pad) {
				return {}, fmt.aprintf("failed padding q8 tensor %q", sp.name, allocator = allocator), false
			}
			written += q_pad

			resize(&f16_scratch, int(n_groups))
			for i in 0 ..< int(n_groups) {
				v, v_ok := read_val(sc_raw, ent.scales_dtype, i)
				if !v_ok {
					return {}, fmt.aprintf("non-finite scale in %q", sp.name, allocator = allocator), false
				}
				h, rnd, hok := f32_to_f16_checked(v)
				if !hok {
					return {}, fmt.aprintf("out-of-range f16 scale %f in %q", v, sp.name, allocator = allocator), false
				}
				if rnd { rounded_total += 1 }
				f16_scratch[i] = h
			}
			if !write_all_fd(fd, mem.slice_to_bytes(f16_scratch[:int(n_groups)])) {
				return {}, fmt.aprintf("failed writing q8 scales %q", sp.name, allocator = allocator), false
			}
			written += n_groups * 2
			sc_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, sc_pad) {
				return {}, fmt.aprintf("failed padding q8 scales %q", sp.name, allocator = allocator), false
			}
			written += sc_pad

			for i in 0 ..< int(n_groups) {
				v, v_ok := read_val(bi_raw, ent.biases_dtype, i)
				if !v_ok {
					return {}, fmt.aprintf("non-finite bias in %q", sp.name, allocator = allocator), false
				}
				h, rnd, hok := f32_to_f16_checked(v)
				if !hok {
					return {}, fmt.aprintf("out-of-range f16 bias %f in %q", v, sp.name, allocator = allocator), false
				}
				if rnd { rounded_total += 1 }
				f16_scratch[i] = h
			}
			if !write_all_fd(fd, mem.slice_to_bytes(f16_scratch[:int(n_groups)])) {
				return {}, fmt.aprintf("failed writing q8 biases %q", sp.name, allocator = allocator), false
			}
			written += n_groups * 2
			bi_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, bi_pad) {
				return {}, fmt.aprintf("failed padding q8 biases %q", sp.name, allocator = allocator), false
			}
			written += bi_pad
			continue
		}

		raw := data_base[ent.start:ent.end]
		if quantize_wte_q8 && sp.kind == .Wte_Weight {
			// Affine-quantize Wte_Weight [V, C] along C into Q8_G64 (groups of 64).
			N := int(cfg.vocab_size)
			K := int(cfg.hidden_size)
			n_groups_row := K / Q8_GROUP_SIZE
			n_groups := N * n_groups_row
			resize(&q8_scratch, N * K)
			resize(&sc_scratch, n_groups)
			resize(&bi_scratch, n_groups)
			grp_vals: [Q8_GROUP_SIZE]f32
			for n in 0 ..< N {
				for g in 0 ..< n_groups_row {
					k0 := g * Q8_GROUP_SIZE
					w_min := f32(0)
					w_max := f32(0)
					for j in 0 ..< Q8_GROUP_SIZE {
						v, v_ok := read_val(raw, ent.dtype, n * K + k0 + j)
						if !v_ok {
							return {}, fmt.aprintf("non-finite value in tensor %q", sp.name, allocator = allocator), false
						}
						grp_vals[j] = v
						if j == 0 || v < w_min { w_min = v }
						if j == 0 || v > w_max { w_max = v }
					}
					sc_f32 := (w_max - w_min) / 255.0
					sc_h, _, sc_ok := f32_to_f16_checked(sc_f32)
					bi_h, _, bi_ok := f32_to_f16_checked(w_min)
					if !sc_ok || !bi_ok {
						return {}, fmt.aprintf("out-of-range q8 wte scale/bias in %q", sp.name, allocator = allocator), false
					}
					sc_eff := f32(sc_h)
					bi_eff := f32(bi_h)
					sc_scratch[n * n_groups_row + g] = sc_h
					bi_scratch[n * n_groups_row + g] = bi_h
					for j in 0 ..< Q8_GROUP_SIZE {
						q := 0
						if sc_eff > 0 {
							q = int(math.round(f64((grp_vals[j] - bi_eff) / sc_eff)))
							q = clamp(q, 0, 255)
						}
						q8_scratch[n * K + k0 + j] = u8(q)
						if f32(q) * sc_eff + bi_eff != grp_vals[j] {
							rounded_total += 1
						}
					}
				}
			}
			if !write_all_fd(fd, q8_scratch[:N * K]) {
				return {}, fmt.aprintf("failed writing quantized q8 wte %q", sp.name, allocator = allocator), false
			}
			written += u64(N * K)
			q_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, q_pad) {
				return {}, fmt.aprintf("failed padding quantized q8 wte %q", sp.name, allocator = allocator), false
			}
			written += q_pad

			if !write_all_fd(fd, mem.slice_to_bytes(sc_scratch[:n_groups])) {
				return {}, fmt.aprintf("failed writing quantized wte scales %q", sp.name, allocator = allocator), false
			}
			written += u64(n_groups * 2)
			sc_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, sc_pad) {
				return {}, fmt.aprintf("failed padding quantized wte scales %q", sp.name, allocator = allocator), false
			}
			written += sc_pad

			if !write_all_fd(fd, mem.slice_to_bytes(bi_scratch[:n_groups])) {
				return {}, fmt.aprintf("failed writing quantized wte biases %q", sp.name, allocator = allocator), false
			}
			written += u64(n_groups * 2)
			bi_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, bi_pad) {
				return {}, fmt.aprintf("failed padding quantized wte biases %q", sp.name, allocator = allocator), false
			}
			written += bi_pad
			continue
		}

		if eff_qmode == .Q6_G64 && sp.transpose {
			// Transpose [in_cols=src_rows, out_rows=src_cols] -> [N=src_cols, K=src_rows] and
			// affine-quantize each group of 64 elements to split 4+2-bit Q6_G64 + f16 scale + f16 bias.
			K := int(sp.src_rows)
			N := int(sp.src_cols)
			n_groups_row := K / Q6_GROUP_SIZE
			n_groups := N * n_groups_row
			q_total_bytes := n_groups * Q6_GROUP_BYTES
			resize(&q8_scratch, q_total_bytes)
			resize(&sc_scratch, n_groups)
			resize(&bi_scratch, n_groups)
			grp_vals: [Q6_GROUP_SIZE]f32
			q_vals: [Q6_GROUP_SIZE]u8
			for n in 0 ..< N {
				for g in 0 ..< n_groups_row {
					k0 := g * Q6_GROUP_SIZE
					w_min := f32(0)
					w_max := f32(0)
					for j in 0 ..< Q6_GROUP_SIZE {
						v, v_ok := read_val(raw, ent.dtype, (k0 + j) * N + n)
						if !v_ok {
							return {}, fmt.aprintf("non-finite value in tensor %q", sp.name, allocator = allocator), false
						}
						grp_vals[j] = v
						if j == 0 || v < w_min { w_min = v }
						if j == 0 || v > w_max { w_max = v }
					}
					sc_f32 := (w_max - w_min) / 63.0
					sc_h, _, sc_ok := f32_to_f16_checked(sc_f32)
					bi_h, _, bi_ok := f32_to_f16_checked(w_min)
					if !sc_ok || !bi_ok {
						return {}, fmt.aprintf("out-of-range q6 scale/bias in %q", sp.name, allocator = allocator), false
					}
					sc_eff := f32(sc_h)
					bi_eff := f32(bi_h)
					gi := n * n_groups_row + g
					sc_scratch[gi] = sc_h
					bi_scratch[gi] = bi_h
					for j in 0 ..< Q6_GROUP_SIZE {
						q := 0
						if sc_eff > 0 {
							q = int(math.round(f64((grp_vals[j] - bi_eff) / sc_eff)))
							q = clamp(q, 0, 63)
						}
						q_vals[j] = u8(q)
						if f32(q) * sc_eff + bi_eff != grp_vals[j] {
							rounded_total += 1
						}
					}
					pack_q6_group(q_vals, q8_scratch[gi * Q6_GROUP_BYTES : (gi + 1) * Q6_GROUP_BYTES])
				}
			}
			if !write_all_fd(fd, q8_scratch[:q_total_bytes]) {
				return {}, fmt.aprintf("failed writing quantized q6 tensor %q", sp.name, allocator = allocator), false
			}
			written += u64(q_total_bytes)
			q_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, q_pad) {
				return {}, fmt.aprintf("failed padding quantized q6 tensor %q", sp.name, allocator = allocator), false
			}
			written += q_pad

			if !write_all_fd(fd, mem.slice_to_bytes(sc_scratch[:n_groups])) {
				return {}, fmt.aprintf("failed writing quantized q6 scales %q", sp.name, allocator = allocator), false
			}
			written += u64(n_groups * 2)
			sc_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, sc_pad) {
				return {}, fmt.aprintf("failed padding quantized q6 scales %q", sp.name, allocator = allocator), false
			}
			written += sc_pad

			if !write_all_fd(fd, mem.slice_to_bytes(bi_scratch[:n_groups])) {
				return {}, fmt.aprintf("failed writing quantized q6 biases %q", sp.name, allocator = allocator), false
			}
			written += u64(n_groups * 2)
			bi_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, bi_pad) {
				return {}, fmt.aprintf("failed padding quantized q6 biases %q", sp.name, allocator = allocator), false
			}
			written += bi_pad
			continue
		}

		if eff_qmode == .Q8_G64 && sp.transpose {
			// Transpose [in_cols=src_rows, out_rows=src_cols] -> [N=src_cols, K=src_rows] and
			// affine-quantize each group of 64 elements to u8 + f16 scale + f16 bias.
			K := int(sp.src_rows)
			N := int(sp.src_cols)
			n_groups_row := K / Q8_GROUP_SIZE
			n_groups := N * n_groups_row
			resize(&q8_scratch, N * K)
			resize(&sc_scratch, n_groups)
			resize(&bi_scratch, n_groups)
			grp_vals: [Q8_GROUP_SIZE]f32
			for n in 0 ..< N {
				for g in 0 ..< n_groups_row {
					k0 := g * Q8_GROUP_SIZE
					w_min := f32(0)
					w_max := f32(0)
					for j in 0 ..< Q8_GROUP_SIZE {
						v, v_ok := read_val(raw, ent.dtype, (k0 + j) * N + n)
						if !v_ok {
							return {}, fmt.aprintf("non-finite value in tensor %q", sp.name, allocator = allocator), false
						}
						grp_vals[j] = v
						if j == 0 || v < w_min { w_min = v }
						if j == 0 || v > w_max { w_max = v }
					}
					sc_f32 := (w_max - w_min) / 255.0
					sc_h, _, sc_ok := f32_to_f16_checked(sc_f32)
					bi_h, _, bi_ok := f32_to_f16_checked(w_min)
					if !sc_ok || !bi_ok {
						return {}, fmt.aprintf("out-of-range q8 scale/bias in %q", sp.name, allocator = allocator), false
					}
					sc_eff := f32(sc_h)
					bi_eff := f32(bi_h)
					sc_scratch[n * n_groups_row + g] = sc_h
					bi_scratch[n * n_groups_row + g] = bi_h
					for j in 0 ..< Q8_GROUP_SIZE {
						q := 0
						if sc_eff > 0 {
							q = int(math.round(f64((grp_vals[j] - bi_eff) / sc_eff)))
							q = clamp(q, 0, 255)
						}
						q8_scratch[n * K + k0 + j] = u8(q)
						if f32(q) * sc_eff + bi_eff != grp_vals[j] {
							rounded_total += 1
						}
					}
				}
			}
			if !write_all_fd(fd, q8_scratch[:N * K]) {
				return {}, fmt.aprintf("failed writing quantized q8 tensor %q", sp.name, allocator = allocator), false
			}
			written += u64(N * K)
			q_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, q_pad) {
				return {}, fmt.aprintf("failed padding quantized q8 tensor %q", sp.name, allocator = allocator), false
			}
			written += q_pad

			if !write_all_fd(fd, mem.slice_to_bytes(sc_scratch[:n_groups])) {
				return {}, fmt.aprintf("failed writing quantized scales %q", sp.name, allocator = allocator), false
			}
			written += u64(n_groups * 2)
			sc_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, sc_pad) {
				return {}, fmt.aprintf("failed padding quantized scales %q", sp.name, allocator = allocator), false
			}
			written += sc_pad

			if !write_all_fd(fd, mem.slice_to_bytes(bi_scratch[:n_groups])) {
				return {}, fmt.aprintf("failed writing quantized biases %q", sp.name, allocator = allocator), false
			}
			written += u64(n_groups * 2)
			bi_pad := align_up(written, 64) - written
			if !write_zero_pad(fd, bi_pad) {
				return {}, fmt.aprintf("failed padding quantized biases %q", sp.name, allocator = allocator), false
			}
			written += bi_pad
			continue
		}

		resize(&f16_scratch, int(sp.numel))

		if sp.transpose {
			R := int(sp.src_rows)
			K := int(sp.src_cols)
			for r in 0 ..< R {
				for c in 0 ..< K {
					src_i := r * K + c
					dst_i := c * R + r
					v, v_ok := read_val(raw, ent.dtype, src_i)
					if !v_ok {
						return {}, fmt.aprintf("non-finite value in tensor %q", sp.name, allocator = allocator), false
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
				v, v_ok := read_val(raw, ent.dtype, i)
				if !v_ok {
					return {}, fmt.aprintf("non-finite value in tensor %q", sp.name, allocator = allocator), false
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

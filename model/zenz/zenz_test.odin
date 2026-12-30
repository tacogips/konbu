#+test
package zenz

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import "konbu:model"
import "konbu:model/bpe"

@(private = "file")
tiny_config :: proc() -> Model_Config {
	return Model_Config{
		vocab_size        = 260,
		hidden_size       = 32,
		intermediate_size = 64,
		num_layers        = 4,
		num_heads         = 4,
		num_kv_heads      = 2,
		head_dim          = 8,
		num_streams       = 4,
		max_seq           = 256,
		num_experts       = 4,
		moe_layer_mask    = (1 << 1) | (1 << 3),
		engram_layer      = 1,
		engram_sizes      = {16, 16, 16},
		engram_dims       = {8, 4, 4},
		engram_gate_width = 8,
		rms_eps           = 1e-6,
		rope_base         = 10000.0,
	}
}

@(private = "file")
build_tiny_bpe :: proc(allocator := context.allocator) -> ([]u8, bool) {
	// 0..3: special tokens ([UNK], [PAD], <s>, </s>)
	// 4..259: all 256 single-byte tokens (id = 4 + b)
	pieces := make([][]u8, 260, allocator)
	defer {
		for p in pieces {
			if p != nil { delete(p, allocator) }
		}
		delete(pieces, allocator)
	}
	for b in 0 ..< 256 {
		buf := make([]u8, 1, allocator)
		buf[0] = u8(b)
		pieces[4 + b] = buf
	}
	return bpe.compile_to_bytes(pieces, {0, 1, 2, 3}, nil, nil, nil, allocator)
}

@(private = "file")
f32_to_bf16 :: proc(v: f32) -> u16 {
	bits := transmute(u32)v
	return u16(bits >> 16)
}

@(private = "file")
write_tiny_safetensors :: proc(path: string, cfg: Model_Config, allocator := context.allocator) -> bool {
	specs, ok := build_tensor_specs(cfg, allocator)
	defer destroy_tensor_specs(&specs, allocator)
	if !ok {
		return false
	}

	// Compute deterministic BF16 values for every tensor.
	total_elems := u64(0)
	for sp in specs {
		total_elems += sp.numel
	}
	data := make([]u16, int(total_elems), allocator)
	defer delete(data, allocator)

	hdr_b := strings.builder_make(0, 8192, allocator)
	defer strings.builder_destroy(&hdr_b)
	strings.write_byte(&hdr_b, '{')

	elem_cursor := u64(0)
	rng := u32(0x12345678)
	for sp, idx in specs {
		if idx > 0 {
			strings.write_byte(&hdr_b, ',')
		}
		start_b := elem_cursor * 2
		end_b := (elem_cursor + sp.numel) * 2
		fmt.sbprintf(&hdr_b, `"%s":{{"dtype":"BF16","shape":[%d],"data_offsets":[%d,%d]}}`, sp.name, sp.numel, start_b, end_b)

		is_ln := sp.kind == .Final_Norm || sp.kind == .Input_Layernorm || sp.kind == .Post_Attn_Layernorm
		for i in 0 ..< int(sp.numel) {
			rng = rng * 1664525 + 1013904223
			val: f32
			if is_ln {
				val = 1.0 + (f32(int(rng >> 24) - 128) / 1024.0)
			} else {
				val = f32(int(rng >> 24) - 128) / 512.0
			}
			data[int(elem_cursor) + i] = f32_to_bf16(val)
		}
		elem_cursor += sp.numel
	}
	strings.write_byte(&hdr_b, '}')

	hdr_str := strings.to_string(hdr_b)
	hdr_len := u64(len(hdr_str))
	out_bytes := make([]u8, 8 + int(hdr_len) + len(data) * 2, allocator)
	defer delete(out_bytes, allocator)

	(^u64)(raw_data(out_bytes))^ = hdr_len
	copy(out_bytes[8 : 8 + int(hdr_len)], transmute([]u8)hdr_str)
	copy(out_bytes[8 + int(hdr_len):], mem.slice_to_bytes(data))
	return os.write_entire_file(path, out_bytes) == nil
}

@(private = "file")
create_tiny_fixture_dirs :: proc(
	t: ^testing.T,
) -> (tmp_dir, valid_dir, missing_dir, trunc_dir, wrong_dir: string) {
	tmp_err: os.Error
	tmp_dir, tmp_err = os.make_directory_temp("", "konbu-zenz-*", context.allocator)
	testing.expect(t, tmp_err == nil, "make temp dir")

	valid_dir, _ = filepath.join({tmp_dir, "valid"}, context.allocator)
	missing_dir, _ = filepath.join({tmp_dir, "missing"}, context.allocator)
	trunc_dir, _ = filepath.join({tmp_dir, "trunc"}, context.allocator)
	wrong_dir, _ = filepath.join({tmp_dir, "wrong"}, context.allocator)
	testing.expect(t, os.make_directory(valid_dir) == nil, "mkdir valid")
	testing.expect(t, os.make_directory(trunc_dir) == nil, "mkdir trunc")
	testing.expect(t, os.make_directory(wrong_dir) == nil, "mkdir wrong")

	cfg := tiny_config()
	sf_path, _ := filepath.join({tmp_dir, "tiny.safetensors"}, context.allocator)
	defer delete(sf_path)
	testing.expect(t, write_tiny_safetensors(sf_path, cfg), "write tiny safetensors")

	tok_blob, tok_ok := build_tiny_bpe()
	testing.expect(t, tok_ok, "build tiny bpe")
	defer delete(tok_blob)

	valid_w, _ := filepath.join({valid_dir, "konbu.weights"}, context.allocator)
	defer delete(valid_w)
	sha: [32]u8
	stats, emsg, conv_ok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-zenz", sha, valid_w, true)
	defer delete(emsg)
	testing.expect(t, conv_ok, emsg)
	testing.expect(t, stats.total_tensors > 0 && stats.file_bytes >= PAGE_SIZE, "valid stats")

	// Truncated file.
	trunc_w, _ := filepath.join({trunc_dir, "konbu.weights"}, context.allocator)
	defer delete(trunc_w)
	full_data, rerr := os.read_entire_file_from_path(valid_w, context.allocator)
	testing.expect(t, rerr == nil, "read valid weights")
	defer delete(full_data)
	testing.expect(t, os.write_entire_file(trunc_w, full_data[:int(PAGE_SIZE) + 128]) == nil, "write trunc")

	// Wrong model (different adapter name in header).
	wrong_w, _ := filepath.join({wrong_dir, "konbu.weights"}, context.allocator)
	defer delete(wrong_w)
	wrong_data := make([]u8, len(full_data))
	defer delete(wrong_data)
	copy(wrong_data, full_data)
	wh := (^Weights_Header)(raw_data(wrong_data))
	wh.adapter_name = {}
	copy(wh.adapter_name[:], "rwkv-7")
	testing.expect(t, os.write_entire_file(wrong_w, wrong_data) == nil, "write wrong")

	return
}

@(test)
test_bf16_and_f16_conversions :: proc(t: ^testing.T) {
	v, ok := bf16_to_f32_checked(f32_to_bf16(1.5))
	testing.expect(t, ok && v == 1.5, "bf16 exact 1.5")

	_, ok = bf16_to_f32_checked(0x7F80) // +Inf
	testing.expect(t, !ok, "bf16 Inf rejected")

	_, ok = bf16_to_f32_checked(0x7FC0) // NaN
	testing.expect(t, !ok, "bf16 NaN rejected")

	h, rounded, h_ok := f32_to_f16_checked(1.5)
	testing.expect(t, h_ok && !rounded && f32(h) == 1.5, "f16 exact normal")

	// Small BF16 value 2^-20 is subnormal in f16 (2^-24 granularity) -> exact or tiny value 2^-30 rounds to 0!
	h2, rounded2, h2_ok := f32_to_f16_checked(transmute(f32)(u32(0x3080) << 16)) // 2^-30
	testing.expect(t, h2_ok && rounded2 && f32(h2) == 0.0, "tiny value rounded to 0")

	_, _, ov_ok := f32_to_f16_checked(70000.0)
	testing.expect(t, !ov_ok, "overflow above 65504 rejected")
}

@(test)
test_engram_hash :: proc(t: ^testing.T) {
	masks := [3]u32{131071, 524287, 262143}
	// Verify deterministic hash and marker skip behavior.
	h_plain := [7]u32{10, 20, 30, 40, 50, 60, 70}
	s_plain := compute_engram_slots(h_plain, masks)

	// Inserting marker [203, 120, 172] at lag 0 must skip it and hash [40, 50, 60, 70] == [10, 20, 30, 40] when shifted!
	h_marked := [7]u32{203, 120, 172, 10, 20, 30, 40}
	s_marked := compute_engram_slots(h_marked, masks)
	testing.expect_value(t, s_marked, s_plain)
}

@(test)
test_prompt_sanitization :: proc(t: ^testing.T) {
	left_runes: [MAX_CONTEXT_RUNES]rune
	n := sanitize_left("前の段落\n今の 段落\uEE00です", left_runes[:])
	// "今の\u3000段落です" = 7 runes
	testing.expect_value(t, n, 7)
	testing.expect_value(t, left_runes[0], rune('今'))
	testing.expect_value(t, left_runes[2], IDEOGRAPHIC_SPACE)
	testing.expect_value(t, left_runes[6], rune('す'))

	right_runes: [MAX_CONTEXT_RUNES]rune
	nr := sanitize_right("次 の文。さらに続く", right_runes[:])
	// "次\u3000の文。" = 5 runes
	testing.expect_value(t, nr, 5)
	testing.expect_value(t, right_runes[1], IDEOGRAPHIC_SPACE)
	testing.expect_value(t, right_runes[4], rune('。'))

	// Halfwidth ideographic full stop (U+FF61) must also end the right context sentence.
	nr_hw := sanitize_right("次 の文｡さらに続く", right_runes[:])
	testing.expect_value(t, nr_hw, 5)
	testing.expect_value(t, right_runes[1], IDEOGRAPHIC_SPACE)
	testing.expect_value(t, right_runes[4], rune('｡'))

	rbuf: [64]u8
	rn, rok := sanitize_reading("きょうと で\nはたらく", rbuf[:])
	testing.expect(t, rok, "sanitize_reading ok")
	testing.expect_value(t, string(rbuf[:rn]), "キョウト\u3000デハタラク")
}

@(test)
test_zenz_tiny_conformance_and_backend_parity :: proc(t: ^testing.T) {
	tmp_dir, valid_dir, missing_dir, trunc_dir, wrong_dir := create_tiny_fixture_dirs(t)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
		delete(valid_dir)
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
	}

	cfg := model.Conformance_Config{
		valid_dir     = valid_dir,
		missing_dir   = missing_dir,
		truncated_dir = trunc_dir,
		wrong_dir     = wrong_dir,
	}

	// Run conformance suite on BOTH Plain and Accelerate adapters.
	ok_plain, msg_plain := model.run_conformance(plain_adapter(), cfg)
	defer delete(msg_plain)
	testing.expect(t, ok_plain, msg_plain)

	ok_accel, msg_accel := model.run_conformance(accelerate_adapter(), cfg)
	defer delete(msg_accel)
	testing.expect(t, ok_accel, msg_accel)

	// Compare Plain vs Accelerate scores and raw logits directly.
	hp, ep := plain_adapter().open(valid_dir, context.allocator)
	ha, ea := accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, ep == .None && ea == .None, "open both backends")
	defer plain_adapter().close(hp)
	defer accelerate_adapter().close(ha)

	cands := []string{"京都で働く", "今日とで働く", "きょうと", ""}
	dl := time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)}
	req := model.Request{
		left       = "来月から",
		right      = "予定です。",
		reading    = "きょうとではたらく",
		candidates = cands,
		deadline   = dl,
	}
	cancel: u32 = 0
	out_p: [4]model.Score
	out_a: [4]model.Score
	testing.expect(t, plain_adapter().score(hp, req, &cancel, out_p[:]) == .Done, "score plain")
	testing.expect(t, accelerate_adapter().score(ha, req, &cancel, out_a[:]) == .Done, "score accel")

	for i in 0 ..< len(cands) {
		diff := math.abs(out_p[i].log_prob - out_a[i].log_prob)
		testing.expect(t, diff < 1e-4, "plain vs accelerate log_prob parity")
		testing.expect_value(t, out_p[i].diverge_at, out_a[i].diverge_at)
	}

	// Verify trie log_prob matches sequential step-by-step forward_raw_tokens!
	eng := (^Engine)(hp)
	V := int(eng.w.config.vocab_size)
	logits := make([]f32, V)
	defer delete(logits)

	cand_ids: [256]u32
	cand_offs: [256]i32
	n_c, cok := encode_candidate(&eng.w.tok, cands[0], cand_ids[:], cand_offs[:])
	testing.expect(t, cok, "encode cand 0")
	max_c := n_c
	for c in cands[1:] {
		k, ok := encode_candidate(&eng.w.tok, c, cand_ids[:], cand_offs[:])
		testing.expect(t, ok, "encode cand")
		if k > max_c { max_c = k }
	}
	n_c, _ = encode_candidate(&eng.w.tok, cands[0], cand_ids[:], cand_offs[:])

	prompt_ids: [256]u32
	n_p, pok := build_prompt_tokens(&eng.w.tok, req.left, req.right, req.reading, max_c, int(eng.w.config.max_seq), prompt_ids[:])
	testing.expect(t, pok, "build prompt")

	seq: [512]u32
	copy(seq[:n_p], prompt_ids[:n_p])
	ref_lp: f32 = 0
	for step in 0 ..< n_c {
		testing.expect(t, forward_raw_tokens(eng, seq[:n_p + step], false, logits), "forward raw step")
		_, lse := logits_summary(logits)
		ref_lp += logits[cand_ids[step]] - lse
		seq[n_p + step] = cand_ids[step]
	}
	testing.expect(t, forward_raw_tokens(eng, seq[:n_p + n_c], false, logits), "forward raw eos")
	_, lse := logits_summary(logits)
	ref_lp += logits[eng.w.tok.hdr.eos_id] - lse

	testing.expect(t, math.abs(ref_lp - out_p[0].log_prob) < 1e-4, "trie log_prob matches sequential forward_raw_tokens")
}

@(test)
test_cancel_within_one_trie_level :: proc(t: ^testing.T) {
	tmp_dir, valid_dir, missing_dir, trunc_dir, wrong_dir := create_tiny_fixture_dirs(t)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
		delete(valid_dir)
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
	}

	h, err := accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, err == .None, "open tiny")
	defer accelerate_adapter().close(h)

	eng := (^Engine)(h)
	cancel: u32 = 0
	hook :: proc(level: int, userdata: rawptr) {
		if level == 0 {
			c := (^u32)(userdata)
			sync.atomic_store_explicit(c, 1, .Release)
		}
	}
	eng.on_trie_level = hook
	eng.on_trie_level_data = &cancel

	req := model.Request{
		left       = "テスト",
		right      = "",
		reading    = "ながいこうほ",
		candidates = []string{"長い候補文字列テスト"},
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)},
	}
	out: [1]model.Score
	st := accelerate_adapter().score(h, req, &cancel, out[:])
	testing.expect_value(t, st, model.Status.Cancelled)
	testing.expect_value(t, eng.last_trie_levels_run, 1)

	// Clear hook & cancel; handle must still be usable.
	eng.on_trie_level = nil
	sync.atomic_store_explicit(&cancel, 0, .Release)
	st2 := accelerate_adapter().score(h, req, &cancel, out[:])
	testing.expect_value(t, st2, model.Status.Done)
}

@(test)
test_lm3_cpu_last_level_deadline_and_cancel :: proc(t: ^testing.T) {
	tmp_dir, valid_dir, missing_dir, trunc_dir, wrong_dir := create_tiny_fixture_dirs(t)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
		delete(valid_dir)
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
	}

	h, err := accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, err == .None, "open tiny")
	defer accelerate_adapter().close(h)

	h_fresh, err_f := accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, err_f == .None, "open fresh tiny")
	defer accelerate_adapter().close(h_fresh)

	eng := (^Engine)(h)
	// Single-token candidate has max_depth == 1, so level 0 is the LAST trie level.
	cands := []string{"a"}
	cancel: u32 = 0

	// 1. Deadline expires during the last trie level -> must return .Deadline (not .Done).
	Sleep_Hook_State :: struct {
		sleep_ms: int,
	}
	sleep_hook :: proc(level: int, userdata: rawptr) {
		_ = level
		s := (^Sleep_Hook_State)(userdata)
		time.sleep(time.Duration(s.sleep_ms) * time.Millisecond)
	}
	sh := Sleep_Hook_State{sleep_ms = 40}
	eng.on_trie_level = sleep_hook
	eng.on_trie_level_data = &sh

	req_dl := model.Request{
		left       = "テスト",
		right      = "",
		reading    = "あ",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 20 * time.Millisecond),
	}
	out_dl: [1]model.Score
	st_dl := accelerate_adapter().score(h, req_dl, &cancel, out_dl[:])
	testing.expect_value(t, st_dl, model.Status.Deadline)

	// 2. Cancellation set during the last trie level -> must return .Cancelled (not .Done).
	cancel_hook :: proc(level: int, userdata: rawptr) {
		_ = level
		c := (^u32)(userdata)
		sync.atomic_store_explicit(c, 1, .Release)
	}
	eng.on_trie_level = cancel_hook
	eng.on_trie_level_data = &cancel
	req_can := model.Request{
		left       = "テスト",
		right      = "",
		reading    = "あ",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
	}
	out_can: [1]model.Score
	st_can := accelerate_adapter().score(h, req_can, &cancel, out_can[:])
	testing.expect_value(t, st_can, model.Status.Cancelled)

	// 3. Handle remains usable and agrees with a fresh handle.
	eng.on_trie_level = nil
	eng.on_trie_level_data = nil
	sync.atomic_store_explicit(&cancel, 0, .Release)
	req_ok := model.Request{
		left       = "テスト",
		right      = "",
		reading    = "あ",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
	}
	out_reused, out_fresh: [1]model.Score
	testing.expect_value(t, accelerate_adapter().score(h, req_ok, &cancel, out_reused[:]), model.Status.Done)
	testing.expect_value(t, accelerate_adapter().score(h_fresh, req_ok, &cancel, out_fresh[:]), model.Status.Done)
	testing.expect(t, math.abs(out_reused[0].log_prob - out_fresh[0].log_prob) < 1e-4, "reused matches fresh after late/cancelled last level")
}

@(test)
test_max_seq_below_16_scores_16_candidates :: proc(t: ^testing.T) {
	tmp_dir, tmp_err := os.make_directory_temp("", "konbu-zenz-short-*", context.allocator)
	testing.expect(t, tmp_err == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	cfg := tiny_config()
	cfg.max_seq = 12 // strictly below model.MAX_CANDIDATES (16)

	sf_path, _ := filepath.join({tmp_dir, "tiny.safetensors"}, context.allocator)
	defer delete(sf_path)
	testing.expect(t, write_tiny_safetensors(sf_path, cfg), "write tiny safetensors")

	tok_blob, tok_ok := build_tiny_bpe()
	testing.expect(t, tok_ok, "build tiny bpe")
	defer delete(tok_blob)

	weights_path, _ := filepath.join({tmp_dir, "konbu.weights"}, context.allocator)
	defer delete(weights_path)
	sha: [32]u8
	_, emsg, conv_ok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-short", sha, weights_path, true)
	defer delete(emsg)
	testing.expect(t, conv_ok, emsg)

	// 16 distinct 1-token candidates so level 0 of the trie has batch size B = 16 > max_seq (12).
	cands := [model.MAX_CANDIDATES]string{
		"a", "b", "c", "d", "e", "f", "g", "h",
		"i", "j", "k", "l", "m", "n", "o", "p",
	}
	req := model.Request{
		left       = "",
		right      = "",
		reading    = "a",
		candidates = cands[:],
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)},
	}
	cancel: u32 = 0

	for adapter in ([2]model.Adapter{plain_adapter(), accelerate_adapter()}) {
		h, err := adapter.open(tmp_dir, context.allocator)
		testing.expect_value(t, err, model.Error.None)
		if err != .None {
			continue
		}
		defer adapter.close(h)

		out: [model.MAX_CANDIDATES]model.Score
		st := adapter.score(h, req, &cancel, out[:])
		testing.expect_value(t, st, model.Status.Done)
		for i in 0 ..< model.MAX_CANDIDATES {
			testing.expect(t, !math.is_nan(out[i].log_prob) && !math.is_inf(out[i].log_prob, 0), "finite log_prob")
			testing.expect(t, out[i].log_prob <= 0.0, "non-positive log_prob")
		}
	}
}

@(test)
test_weights_reject_overflow_offsets_and_lengths :: proc(t: ^testing.T) {
	tmp_dir, valid_dir, missing_dir, trunc_dir, wrong_dir := create_tiny_fixture_dirs(t)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
		delete(valid_dir)
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
	}

	valid_w, _ := filepath.join({valid_dir, "konbu.weights"}, context.allocator)
	defer delete(valid_w)
	base_data, rerr := os.read_entire_file_from_path(valid_w, context.allocator)
	testing.expect(t, rerr == nil, "read valid weights")
	defer delete(base_data)

	bad_dir, _ := filepath.join({tmp_dir, "bad"}, context.allocator)
	defer delete(bad_dir)
	testing.expect(t, os.make_directory(bad_dir) == nil, "mkdir bad")
	bad_w, _ := filepath.join({bad_dir, "konbu.weights"}, context.allocator)
	defer delete(bad_w)

	mut := make([]u8, len(base_data))
	defer delete(mut)

	check_both_reject :: proc(t: ^testing.T, bad_dir: string, bad_w: string, data: []u8, label: string) {
		testing.expect(t, os.write_entire_file(bad_w, data) == nil, label)
		w32, e32 := open_weights(bad_dir, context.allocator)
		if e32 == .None {
			close_weights(&w32)
		}
		testing.expect(t, e32 == .Bad_Format, label)

		w16, e16 := open_f16_weights(bad_dir, context.allocator)
		if e16 == .None {
			close_f16_weights(&w16)
		}
		testing.expect(t, e16 == .Bad_Format, label)
	}

	// 1. Near-max(u64) page-aligned section offset on engram_f16 (used by both open_weights and open_f16_weights).
	copy(mut, base_data)
	hdr := (^Weights_Header)(raw_data(mut))
	hdr.sections[SECTION_ENGRAM_F16].offset = max(u64) - PAGE_SIZE + 1
	hdr.sections[SECTION_ENGRAM_F16].length = PAGE_SIZE
	check_both_reject(t, bad_dir, bad_w, mut, "engram section offset near max(u64)")

	// 2. Near-max(u64) section length that would wrap align_up(..., PAGE_SIZE) to 0 in open_f16_weights.
	copy(mut, base_data)
	hdr = (^Weights_Header)(raw_data(mut))
	hdr.sections[SECTION_ENGRAM_F16].length = max(u64) - PAGE_SIZE + 2
	check_both_reject(t, bad_dir, bad_w, mut, "engram section length wrapping align_up")

	// 3. Near-max(u64) section offset/length on matrices_f32 (open_weights) and matrices_f16 (open_f16_weights).
	copy(mut, base_data)
	hdr = (^Weights_Header)(raw_data(mut))
	hdr.sections[SECTION_MATRICES_F32].offset = max(u64) - PAGE_SIZE + 1
	hdr.sections[SECTION_MATRICES_F32].length = PAGE_SIZE
	hdr.sections[SECTION_MATRICES_F16].offset = max(u64) - PAGE_SIZE + 1
	hdr.sections[SECTION_MATRICES_F16].length = max(u64) - PAGE_SIZE + 2
	check_both_reject(t, bad_dir, bad_w, mut, "matrices section offset/length overflow")

	// 4. Near-max(u64) tensor f32_offset and f16_offset on tensor 0 (Embed_Tokens).
	copy(mut, base_data)
	hdr = (^Weights_Header)(raw_data(mut))
	hdr.tensors[0].f32_offset = max(u64) - 3 // aligned to 4, wraps byte_off + byte_len
	hdr.tensors[0].f16_offset = max(u64) - 1 // aligned to 2, wraps byte_off + byte_len
	check_both_reject(t, bad_dir, bad_w, mut, "tensor offset near max(u64)")

	// 5. Direct helper checks for huge numel that would wrap numel * elem_bytes in u64.
	dummy: [64]u8
	reg := Mapped_Region{ptr = raw_data(dummy[:]), len = len(dummy)}
	_, ok_f32_mul := slice_f32_checked(reg, 0, (u64(1) << 62) + 1)
	testing.expect(t, !ok_f32_mul, "slice_f32_checked rejects u64 mul wrap")
	_, ok_f32_off := slice_f32_checked(reg, max(u64) - 3, 4)
	testing.expect(t, !ok_f32_off, "slice_f32_checked rejects near-max offset")

	_, ok_f16_mul := slice_f16_checked(reg, 0, (u64(1) << 63) + 1)
	testing.expect(t, !ok_f16_mul, "slice_f16_checked rejects u64 mul wrap")
	_, ok_f16_off := slice_f16_checked(reg, max(u64) - 1, 4)
	testing.expect(t, !ok_f16_off, "slice_f16_checked rejects near-max offset")

	_, ok_chk_mul := check_f16_offset(reg, 0, (u64(1) << 63) + 1)
	testing.expect(t, !ok_chk_mul, "check_f16_offset rejects u64 mul wrap")
	_, ok_chk_off := check_f16_offset(reg, max(u64) - 1, 4)
	testing.expect(t, !ok_chk_off, "check_f16_offset rejects near-max offset")
}

@(test)
test_fits_exact_255_256_257_boundaries :: proc(t: ^testing.T) {
	// With byte-level tiny BPE (1 token per UTF-8 byte):
	//   TAG_INPUT (\uEE00) = 3 bytes = 3 tokens
	//   reading "a"        = 1 byte  = 1 token
	//   TAG_OUTPUT (\uEE01)= 3 bytes = 3 tokens
	//   mandatory prompt   = 7 tokens.
	//   Candidate of 248 'x' -> 7 + 248 = 255 tokens (fits & scores Done)
	//   Candidate of 249 'x' -> 7 + 249 = 256 tokens (fits & scores Done, trimming left/right context to 0)
	//   Candidate of 250 'x' -> 7 + 250 = 257 tokens (!fits & scores Failed)
	cfg := tiny_config()
	cfg.max_seq = 256
	dir, derr := os.make_directory_temp("", "konbu-zenz-fits-*", context.allocator)
	testing.expect(t, derr == nil, "make temp dir")
	defer {
		_ = os.remove_all(dir)
		delete(dir)
	}
	src_st, _ := filepath.join({dir, "model.safetensors"}, context.temp_allocator)
	out_w, _ := filepath.join({dir, "konbu.weights"}, context.temp_allocator)
	testing.expect(t, write_tiny_safetensors(src_st, cfg), "write safetensors")
	tok_bytes, tok_ok := build_tiny_bpe()
	defer delete(tok_bytes)
	testing.expect(t, tok_ok, "build tiny bpe")
	sha: [32]u8
	_, emsg, conv_ok := convert_safetensors(src_st, tok_bytes, cfg, "tiny-zenz", sha, out_w, true)
	defer delete(emsg)
	testing.expect(t, conv_ok, emsg)

	adp := accelerate_adapter()
	h, err := adp.open(dir, context.allocator)
	testing.expect_value(t, err, model.Error.None)
	defer adp.close(h)

	c248 := strings.repeat("x", 248)
	defer delete(c248)
	c249 := strings.repeat("x", 249)
	defer delete(c249)
	c250 := strings.repeat("x", 250)
	defer delete(c250)

	cancel: u32 = 0
	out: [2]model.Score
	fut := time.tick_add(time.tick_now(), 30 * time.Second)

	req255 := model.Request{left = "left context", right = "right context", reading = "a", candidates = []string{"a", c248}, deadline = fut}
	req256 := model.Request{left = "left context", right = "right context", reading = "a", candidates = []string{"a", c249}, deadline = fut}
	req257 := model.Request{left = "left context", right = "right context", reading = "a", candidates = []string{"a", c250}, deadline = fut}

	testing.expect(t, adp.fits(h, req255), "255 tokens must fit")
	testing.expect_value(t, adp.score(h, req255, &cancel, out[:]), model.Status.Done)

	testing.expect(t, adp.fits(h, req256), "256 tokens must fit (with context trimmed)")
	testing.expect_value(t, adp.score(h, req256, &cancel, out[:]), model.Status.Done)

	testing.expect(t, !adp.fits(h, req257), "257 tokens must not fit")
	testing.expect_value(t, adp.score(h, req257, &cancel, out[:]), model.Status.Failed)
}

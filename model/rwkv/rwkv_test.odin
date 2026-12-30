#+test
package rwkv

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
tiny_rwkv_config :: proc() -> Model_Config {
	return Model_Config{
		vocab_size        = 260,
		hidden_size       = 32,
		intermediate_size = 64,
		num_layers        = 2,
		num_heads         = 2,
		head_dim          = 16,
		decay_lora        = 8,
		a_lora            = 8,
		v_lora            = 8,
		g_lora            = 8,
		max_seq           = 128,
		norm_eps          = 1e-5,
	}
}

@(private = "file")
make_byte_vocab_blob :: proc(allocator := context.allocator) -> ([]u8, bool) {
	pieces := make([][]u8, 260, allocator)
	defer delete(pieces, allocator)
	byte_backing: [256][1]u8
	for b in 0 ..< 256 {
		byte_backing[b][0] = u8(b)
		pieces[4 + b] = byte_backing[b][:]
	}
	return bpe.compile_to_bytes(pieces, {0, 1, 2, 3}, nil, nil, nil, allocator)
}

@(private = "file")
f32_to_bf16_bits :: proc(v: f32) -> u16 {
	u := transmute(u32)v
	return u16(u >> 16)
}

@(private = "file")
write_synthetic_safetensors :: proc(path: string, cfg: Model_Config, allocator := context.allocator) -> bool {
	C := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	V := u64(cfg.vocab_size)
	Rw := u64(cfg.decay_lora)
	Ra := u64(cfg.a_lora)
	Rv := u64(cfg.v_lora)
	Rg := u64(cfg.g_lora)

	Spec :: struct {
		name:  string,
		numel: u64,
		fill:  int, // 0=small-det, 1=ones, 2=zeros
	}
	specs := make([dynamic]Spec, 0, 128, allocator)
	defer {
		for s in specs { delete(s.name, allocator) }
		delete(specs)
	}
	add :: proc(specs: ^[dynamic]Spec, name: string, numel: u64, fill := 0) {
		append(specs, Spec{name = name, numel = numel, fill = fill})
	}

	add(&specs, strings.clone("rwkv7.emb.weight", allocator), V * C)
	add(&specs, strings.clone("rwkv7.blocks.0.ln0.weight", allocator), C, 1)
	add(&specs, strings.clone("rwkv7.blocks.0.ln0.bias", allocator), C, 2)
	add(&specs, strings.clone("rwkv7.ln_out.weight", allocator), C, 1)
	add(&specs, strings.clone("rwkv7.ln_out.bias", allocator), C, 2)
	add(&specs, strings.clone("head.weight", allocator), V * C)

	for l in 0 ..< int(cfg.num_layers) {
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln1.weight", l, allocator = allocator), C, 1)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln1.bias", l, allocator = allocator), C, 2)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln2.weight", l, allocator = allocator), C, 1)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ln2.bias", l, allocator = allocator), C, 2)

		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_r", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_w", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_k", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_v", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_a", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.x_g", l, allocator = allocator), C)

		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.w0", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.w1", l, allocator = allocator), C * Rw)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.w2", l, allocator = allocator), Rw * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.a0", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.a1", l, allocator = allocator), C * Ra)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.a2", l, allocator = allocator), Ra * C)
		if l > 0 {
			add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.v0", l, allocator = allocator), C)
			add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.v1", l, allocator = allocator), C * Rv)
			add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.v2", l, allocator = allocator), Rv * C)
		}
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.g1", l, allocator = allocator), C * Rg)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.g2", l, allocator = allocator), Rg * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.k_k", l, allocator = allocator), C, 1)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.k_a", l, allocator = allocator), C, 1)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.r_k", l, allocator = allocator), C)

		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.receptance.weight", l, allocator = allocator), C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.key.weight", l, allocator = allocator), C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.value.weight", l, allocator = allocator), C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.output.weight", l, allocator = allocator), C * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.ln_x.weight", l, allocator = allocator), C, 1)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.att.ln_x.bias", l, allocator = allocator), C, 2)

		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ffn.x_k", l, allocator = allocator), C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ffn.key.weight", l, allocator = allocator), I * C)
		add(&specs, fmt.aprintf("rwkv7.blocks.%d.ffn.value.weight", l, allocator = allocator), C * I)
	}

	total := u64(0)
	for s in specs { total += s.numel }
	data := make([]u16, int(total), allocator)
	defer delete(data, allocator)

	state := u32(0x12345678)
	cur := 0
	for s in specs {
		for _ in 0 ..< int(s.numel) {
			if s.fill == 1 {
				data[cur] = f32_to_bf16_bits(1.0)
			} else if s.fill == 2 {
				data[cur] = f32_to_bf16_bits(0.0)
			} else {
				state = state * 1664525 + 1013904223
				v := (f32(state >> 16) / 65536.0 - 0.5) * 0.25
				data[cur] = f32_to_bf16_bits(v)
			}
			cur += 1
		}
	}

	hb := strings.builder_make(0, 4096, allocator)
	defer strings.builder_destroy(&hb)
	strings.write_byte(&hb, '{')
	off := u64(0)
	for s, idx in specs {
		if idx > 0 { strings.write_byte(&hb, ',') }
		fmt.sbprintf(&hb, `"%s":{{"dtype":"BF16","shape":[%d],"data_offsets":[%d,%d]}}`, s.name, s.numel, off * 2, (off + s.numel) * 2)
		off += s.numel
	}
	strings.write_byte(&hb, '}')
	hstr := strings.to_string(hb)
	hlen := u64(len(hstr))

	out := make([]u8, 8 + int(hlen) + len(data) * 2, allocator)
	defer delete(out, allocator)
	(^u64)(raw_data(out))^ = hlen
	copy(out[8 : 8 + int(hlen)], transmute([]u8)hstr)
	copy(out[8 + int(hlen):], mem.slice_to_bytes(data))
	return os.write_entire_file(path, out) == nil
}

@(test)
test_rwkv_conformance_plain_and_accelerate :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-rwkv-test-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	valid_dir, _ := filepath.join({tmp_dir, "valid"}, context.allocator)
	missing_dir, _ := filepath.join({tmp_dir, "missing"}, context.allocator)
	trunc_dir, _ := filepath.join({tmp_dir, "trunc"}, context.allocator)
	wrong_dir, _ := filepath.join({tmp_dir, "wrong"}, context.allocator)
	defer {
		delete(valid_dir)
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
	}
	testing.expect(t, os.make_directory(valid_dir) == nil, "mkdir valid")
	testing.expect(t, os.make_directory(trunc_dir) == nil, "mkdir trunc")
	testing.expect(t, os.make_directory(wrong_dir) == nil, "mkdir wrong")

	cfg := tiny_rwkv_config()
	sf_path, _ := filepath.join({tmp_dir, "tiny.safetensors"}, context.allocator)
	defer delete(sf_path)
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write synthetic safetensors")

	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "make byte vocab")
	defer delete(tok_blob)

	valid_w, _ := filepath.join({valid_dir, "konbu.weights"}, context.allocator)
	defer delete(valid_w)
	sha: [32]u8
	stats, cmsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny-rwkv7", sha, valid_w)
	defer delete(cmsg)
	testing.expect(t, cok, cmsg)
	testing.expect(t, stats.total_tensors > 0, "converted tensors")

	raw_w, rerr := os.read_entire_file_from_path(valid_w, context.allocator)
	testing.expect(t, rerr == nil, "read valid weights")
	defer delete(raw_w)

	trunc_w, _ := filepath.join({trunc_dir, "konbu.weights"}, context.allocator)
	wrong_w, _ := filepath.join({wrong_dir, "konbu.weights"}, context.allocator)
	defer {
		delete(trunc_w)
		delete(wrong_w)
	}
	testing.expect(t, os.write_entire_file(trunc_w, raw_w[:int(PAGE_SIZE) + 64]) == nil, "write trunc")

	wrong_buf := make([]u8, len(raw_w))
	defer delete(wrong_buf)
	copy(wrong_buf, raw_w)
	wh := (^Weights_Header)(raw_data(wrong_buf))
	wh.adapter_name = {}
	copy(wh.adapter_name[:], "zenz-hc4")
	testing.expect(t, os.write_entire_file(wrong_w, wrong_buf) == nil, "write wrong model")

	ccfg := model.Conformance_Config{
		valid_dir     = valid_dir,
		missing_dir   = missing_dir,
		truncated_dir = trunc_dir,
		wrong_dir     = wrong_dir,
	}

	ok_p, msg_p := model.run_conformance(plain_adapter(), ccfg)
	defer delete(msg_p)
	testing.expect(t, ok_p, msg_p)

	ok_a, msg_a := model.run_conformance(accelerate_adapter(), ccfg)
	defer delete(msg_a)
	testing.expect(t, ok_a, msg_a)

	// Compare Plain vs Accelerate scores and fresh vs reused raw logits.
	hp, ep := plain_adapter().open(valid_dir, context.allocator)
	ha, ea := accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, ep == .None && ea == .None, "open both")
	defer plain_adapter().close(hp)
	defer accelerate_adapter().close(ha)

	testing.expect_value(t, plain_adapter().info(hp).rank_deadline_ms, RANK_DEADLINE_MS)

	cands := []string{"京都で働く", "今日とで働く", "きょうとではたらく"}
	cancel: u32 = 0
	req := model.Request{
		left       = "来月から",
		right      = "予定です。",
		reading    = "きょうとではたらく",
		candidates = cands,
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)},
	}
	out_p, out_a: [3]model.Score
	testing.expect_value(t, plain_adapter().score(hp, req, &cancel, out_p[:]), model.Status.Done)
	testing.expect_value(t, accelerate_adapter().score(ha, req, &cancel, out_a[:]), model.Status.Done)
	for i in 0 ..< len(cands) {
		diff := math.abs(out_p[i].log_prob - out_a[i].log_prob)
		testing.expect(t, diff < 1e-4, "plain vs accelerate agree")
	}

	// Verify snapshot reuse across prompt extension and backspace shrink.
	eng_a := (^Engine)(ha)
	toks1 := []u32{10, 20, 30, 40}
	toks2 := []u32{10, 20, 30, 40, 50, 60}
	l_fresh := make([]f32, int(cfg.vocab_size))
	l_reuse := make([]f32, int(cfg.vocab_size))
	defer { delete(l_fresh); delete(l_reuse) }

	testing.expect(t, forward_raw_tokens(eng_a, toks1, true, l_reuse), "reuse 1")
	testing.expect(t, forward_raw_tokens(eng_a, toks2, true, l_reuse), "reuse 2")
	testing.expect(t, forward_raw_tokens(eng_a, toks2, false, l_fresh), "fresh 2")
	max_d := f32(0)
	for i in 0 ..< int(cfg.vocab_size) {
		d := math.abs(l_fresh[i] - l_reuse[i])
		if d > max_d { max_d = d }
	}
	testing.expect(t, max_d < 1e-4, "reuse matches fresh logits")
}

@(test)
test_open_weights_rejects_overflowing_headers :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-rwkv-ovf-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	cfg := tiny_rwkv_config()
	sf_path, _ := filepath.join({tmp_dir, "tiny.safetensors"}, context.allocator)
	w_path, _ := filepath.join({tmp_dir, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_path) }
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write sf")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "vocab")
	defer delete(tok_blob)
	sha: [32]u8
	_, cmsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny", sha, w_path)
	defer delete(cmsg)
	testing.expect(t, cok, cmsg)

	raw, rerr := os.read_entire_file_from_path(w_path, context.allocator)
	testing.expect(t, rerr == nil, "read weights")
	defer delete(raw)

	bad_dir, _ := filepath.join({tmp_dir, "bad"}, context.allocator)
	defer delete(bad_dir)
	testing.expect(t, os.make_directory(bad_dir) == nil, "mkdir bad")
	bad_w, _ := filepath.join({bad_dir, "konbu.weights"}, context.allocator)
	defer delete(bad_w)

	// Case 1: section length near max(u64) wraps align_up if unchecked.
	mut := make([]u8, len(raw))
	defer delete(mut)
	copy(mut, raw)
	wh := (^Weights_Header)(raw_data(mut))
	wh.sections[SECTION_MATRICES_F16].length = max(u64) - 8
	testing.expect(t, os.write_entire_file(bad_w, mut) == nil, "write bad1")
	_, err1 := open_weights(bad_dir, context.allocator)
	testing.expect(t, err1 == .Bad_Format, "near-max section length rejected")

	// Case 2: tensor f16_offset near max(u64).
	copy(mut, raw)
	wh = (^Weights_Header)(raw_data(mut))
	wh.tensors[0].f16_offset = max(u64) - 2
	testing.expect(t, os.write_entire_file(bad_w, mut) == nil, "write bad2")
	_, err2 := open_weights(bad_dir, context.allocator)
	testing.expect(t, err2 == .Bad_Format, "overflow tensor offset rejected")
}

@(test)
test_prompt_sanitization_halfwidth_stop :: proc(t: ^testing.T) {
	runes: [MAX_CONTEXT_RUNES]rune
	n := sanitize_right("前の文｡後ろの文", runes[:])
	// Must stop at halfwidth ideographic full stop U+FF61 ('｡').
	testing.expect_value(t, n, 4)
	testing.expect_value(t, runes[3], rune('｡'))
}

@(test)
test_fits_exact_255_256_257_boundaries :: proc(t: ^testing.T) {
	cfg := tiny_rwkv_config()
	cfg.max_seq = 256
	tmp_dir, derr := os.make_directory_temp("", "konbu-rwkv-fits-*", context.allocator)
	testing.expect(t, derr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}
	sf_path, _ := filepath.join({tmp_dir, "model.safetensors"}, context.temp_allocator)
	w_path, _ := filepath.join({tmp_dir, "konbu.weights"}, context.temp_allocator)
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write sf")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "vocab")
	defer delete(tok_blob)
	sha: [32]u8
	_, cmsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny", sha, w_path)
	defer delete(cmsg)
	testing.expect(t, cok, cmsg)

	adp := accelerate_adapter()
	h, err := adp.open(tmp_dir, context.allocator)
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

@(test)
test_lm3_cpu_last_layer_deadline_and_cancel :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-rwkv-lm3-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
	}

	cfg := tiny_rwkv_config()
	sf_path, _ := filepath.join({tmp_dir, "tiny.safetensors"}, context.allocator)
	w_path, _ := filepath.join({tmp_dir, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_path) }
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write sf")
	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "vocab")
	defer delete(tok_blob)
	sha: [32]u8
	_, cmsg, cok := convert_safetensors(sf_path, tok_blob, cfg, "tiny", sha, w_path)
	defer delete(cmsg)
	testing.expect(t, cok, cmsg)

	adp := accelerate_adapter()
	h, err := adp.open(tmp_dir, context.allocator)
	testing.expect_value(t, err, model.Error.None)
	defer adp.close(h)
	hf, err_f := adp.open(tmp_dir, context.allocator)
	testing.expect_value(t, err_f, model.Error.None)
	defer adp.close(hf)

	eng := (^Engine)(h)
	last_layer := int(cfg.num_layers) - 1
	cands := []string{"京都", "今日と"}
	cancel: u32 = 0

	// 1. Deadline expires during the last RWKV layer -> must return .Deadline.
	Layer_Sleep :: struct {
		target_layer: int,
		ms:           int,
	}
	sleep_layer :: proc(layer: int, userdata: rawptr) {
		ctx := (^Layer_Sleep)(userdata)
		if layer == ctx.target_layer {
			time.sleep(time.Duration(ctx.ms) * time.Millisecond)
		}
	}
	ls := Layer_Sleep{target_layer = last_layer, ms = 40}
	eng.on_layer_done = sleep_layer
	eng.on_layer_done_data = &ls

	req_dl := model.Request{
		left       = "来月から",
		right      = "",
		reading    = "きょうと",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 20 * time.Millisecond),
	}
	out_dl: [2]model.Score
	testing.expect_value(t, adp.score(h, req_dl, &cancel, out_dl[:]), model.Status.Deadline)

	// 2. Cancellation asserted during the last RWKV layer -> must return .Cancelled.
	Layer_Cancel :: struct {
		target_layer: int,
		cancel:       ^u32,
	}
	cancel_layer :: proc(layer: int, userdata: rawptr) {
		ctx := (^Layer_Cancel)(userdata)
		if layer == ctx.target_layer {
			sync.atomic_store_explicit(ctx.cancel, 1, .Release)
		}
	}
	lc := Layer_Cancel{target_layer = last_layer, cancel = &cancel}
	eng.on_layer_done = cancel_layer
	eng.on_layer_done_data = &lc

	req_can := model.Request{
		left       = "来月から",
		right      = "予定です。",
		reading    = "きょうと",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
	}
	out_can: [2]model.Score
	testing.expect_value(t, adp.score(h, req_can, &cancel, out_can[:]), model.Status.Cancelled)

	// 3. Handle remains usable and agrees with a fresh handle.
	eng.on_layer_done = nil
	eng.on_layer_done_data = nil
	sync.atomic_store_explicit(&cancel, 0, .Release)

	req_ok := model.Request{
		left       = "来月から",
		right      = "予定です。",
		reading    = "きょうと",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
	}
	out_reused, out_fresh: [2]model.Score
	testing.expect_value(t, adp.score(h, req_ok, &cancel, out_reused[:]), model.Status.Done)
	testing.expect_value(t, adp.score(hf, req_ok, &cancel, out_fresh[:]), model.Status.Done)
	for i in 0 ..< 2 {
		testing.expect(t, math.abs(out_reused[i].log_prob - out_fresh[i].log_prob) < 1e-4, "rwkv cpu reused matches fresh")
	}
}

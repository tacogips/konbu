#+test
package rwkv_metal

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
import "konbu:model/rwkv"

@(private = "file")
tiny_rwkv_config :: proc() -> rwkv.Model_Config {
	return rwkv.Model_Config{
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
write_synthetic_safetensors :: proc(path: string, cfg: rwkv.Model_Config, allocator := context.allocator) -> bool {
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
		fill:  int,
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

	state := u32(0x13579BDF)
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
test_rwkv_metal_conformance_parity_and_fallback :: proc(t: ^testing.T) {
	tmp_dir, terr := os.make_directory_temp("", "konbu-rwkv-metal-*", context.allocator)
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
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write sf")

	tok_blob, tok_ok := make_byte_vocab_blob()
	testing.expect(t, tok_ok, "vocab")
	defer delete(tok_blob)

	valid_w, _ := filepath.join({valid_dir, "konbu.weights"}, context.allocator)
	defer delete(valid_w)
	sha: [32]u8
	_, cmsg, cok := rwkv.convert_safetensors(sf_path, tok_blob, cfg, "tiny-rwkv7", sha, valid_w)
	defer delete(cmsg)
	testing.expect(t, cok, cmsg)

	raw_w, rerr := os.read_entire_file_from_path(valid_w, context.allocator)
	testing.expect(t, rerr == nil, "read weights")
	defer delete(raw_w)

	trunc_w, _ := filepath.join({trunc_dir, "konbu.weights"}, context.allocator)
	wrong_w, _ := filepath.join({wrong_dir, "konbu.weights"}, context.allocator)
	defer { delete(trunc_w); delete(wrong_w) }
	testing.expect(t, os.write_entire_file(trunc_w, raw_w[:int(rwkv.PAGE_SIZE) + 64]) == nil, "write trunc")

	wrong_buf := make([]u8, len(raw_w))
	defer delete(wrong_buf)
	copy(wrong_buf, raw_w)
	wh := (^rwkv.Weights_Header)(raw_data(wrong_buf))
	wh.adapter_name = {}
	copy(wh.adapter_name[:], "zenz-hc4")
	testing.expect(t, os.write_entire_file(wrong_w, wrong_buf) == nil, "write wrong")

	ccfg := model.Conformance_Config{
		valid_dir     = valid_dir,
		missing_dir   = missing_dir,
		truncated_dir = trunc_dir,
		wrong_dir     = wrong_dir,
	}

	// 1. Full conformance suite on Metal.
	ok_m, msg_m := model.run_conformance(adapter(), ccfg)
	defer delete(msg_m)
	testing.expect(t, ok_m, msg_m)

	// 2. Zero GPU work on open, 1 CB per request, zero GPU work after burst, and CPU parity.
	hm, em := adapter().open(valid_dir, context.allocator)
	testing.expect(t, em == .None, "open metal")
	defer adapter().close(hm)

	hc, ec := rwkv.accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, ec == .None, "open cpu")
	defer rwkv.accelerate_adapter().close(hc)

	when ODIN_OS == .Darwin {
		testing.expect_value(t, command_buffers_submitted(hm), u64(0))
		testing.expect(t, adapter().info(hm).backend == "metal", "metal backend active")
		testing.expect(t, weights_are_zero_copy(hm), "zero-copy mmap on macOS")
	}

	cands := []string{"京都で働く", "今日とで働く", "教徒で働く", "きょうとではたらく"}
	cancel: u32 = 0
	req := model.Request{
		left       = "来月から",
		right      = "予定です。",
		reading    = "きょうとではたらく",
		candidates = cands,
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)},
	}
	out_m, out_c: [4]model.Score
	testing.expect_value(t, adapter().score(hm, req, &cancel, out_m[:]), model.Status.Done)
	testing.expect_value(t, rwkv.accelerate_adapter().score(hc, req, &cancel, out_c[:]), model.Status.Done)

	when ODIN_OS == .Darwin {
		testing.expect_value(t, last_request_command_buffers(hm), u64(1))
		cbs_after := command_buffers_submitted(hm)
		time.sleep(60 * time.Millisecond)
		testing.expect_value(t, command_buffers_submitted(hm), cbs_after)
	}

	for i in 0 ..< len(cands) {
		diff := math.abs(out_m[i].log_prob - out_c[i].log_prob)
		testing.expect(t, diff < 1e-4, "metal vs cpu score agree")
	}

	// Raw logits parity between Metal and CPU (fresh and reused).
	toks := []u32{10, 20, 30, 40, 50}
	lm := make([]f32, int(cfg.vocab_size))
	lc := make([]f32, int(cfg.vocab_size))
	defer { delete(lm); delete(lc) }
	testing.expect(t, forward_raw_tokens(hm, toks, false, lm), "metal raw forward")
	testing.expect(t, rwkv.forward_raw_tokens((^rwkv.Engine)(hc), toks, false, lc), "cpu raw forward")
	max_d := f32(0)
	for i in 0 ..< int(cfg.vocab_size) {
		d := math.abs(lm[i] - lc[i])
		if d > max_d { max_d = d }
	}
	testing.expect(t, max_d < 1e-4, "metal vs cpu raw logits agree")

	// 3. Fallback when device missing or pipeline creation fails.
	hf1, ef1 := open_with_options(valid_dir, Open_Options{simulate_missing_device = true}, context.allocator)
	testing.expect(t, ef1 == .None, "fallback missing device opens")
	defer adapter().close(hf1)
	testing.expect(t, adapter().info(hf1).backend != "metal", "fallback uses cpu")
	testing.expect_value(t, adapter().score(hf1, req, &cancel, out_m[:]), model.Status.Done)

	hf2, ef2 := open_with_options(valid_dir, Open_Options{simulate_pipeline_fail = true}, context.allocator)
	testing.expect(t, ef2 == .None, "fallback pipeline fail opens")
	defer adapter().close(hf2)
	testing.expect(t, adapter().info(hf2).backend != "metal", "fallback pipeline uses cpu")
	testing.expect_value(t, adapter().score(hf2, req, &cancel, out_m[:]), model.Status.Done)
}

@(test)
test_lm3_metal_post_gpu_deadline_and_cancel :: proc(t: ^testing.T) {
	when ODIN_OS != .Darwin {
		return
	}
	tmp_dir, terr := os.make_directory_temp("", "konbu-rwkv-metal-lm3-*", context.allocator)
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
	_, cmsg, cok := rwkv.convert_safetensors(sf_path, tok_blob, cfg, "tiny-rwkv7", sha, w_path)
	defer delete(cmsg)
	testing.expect(t, cok, cmsg)

	hm, em := adapter().open(tmp_dir, context.allocator)
	testing.expect_value(t, em, model.Error.None)
	defer adapter().close(hm)
	hf, ef := adapter().open(tmp_dir, context.allocator)
	testing.expect_value(t, ef, model.Error.None)
	defer adapter().close(hf)

	eng := (^Metal_Engine)(hm)
	testing.expect(t, !eng.using_fallback, "metal active")

	cands := []string{"京都", "今日と"}
	cancel: u32 = 0

	// 1. Deadline expires during GPU work -> must return .Deadline (not .Done).
	Sleep_Ctx :: struct {
		ms: int,
	}
	sleep_cb :: proc(userdata: rawptr) {
		ctx := (^Sleep_Ctx)(userdata)
		time.sleep(time.Duration(ctx.ms) * time.Millisecond)
	}
	sctx := Sleep_Ctx{ms = 40}
	eng.on_gpu_complete = sleep_cb
	eng.on_gpu_complete_data = &sctx

	req_dl := model.Request{
		left       = "来月から",
		right      = "",
		reading    = "きょうと",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 20 * time.Millisecond),
	}
	out_dl: [2]model.Score
	testing.expect_value(t, adapter().score(hm, req_dl, &cancel, out_dl[:]), model.Status.Deadline)

	// 2. Cancellation asserted during GPU work -> must return .Cancelled (not .Done).
	cancel_cb :: proc(userdata: rawptr) {
		c := (^u32)(userdata)
		sync.atomic_store_explicit(c, 1, .Release)
	}
	eng.on_gpu_complete = cancel_cb
	eng.on_gpu_complete_data = &cancel

	req_can := model.Request{
		left       = "来月から",
		right      = "予定です。",
		reading    = "きょうと",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
	}
	out_can: [2]model.Score
	testing.expect_value(t, adapter().score(hm, req_can, &cancel, out_can[:]), model.Status.Cancelled)

	// 3. Handle remains usable and agrees with a fresh handle.
	eng.on_gpu_complete = nil
	eng.on_gpu_complete_data = nil
	sync.atomic_store_explicit(&cancel, 0, .Release)

	req_ok := model.Request{
		left       = "来月から",
		right      = "予定です。",
		reading    = "きょうと",
		candidates = cands,
		deadline   = time.tick_add(time.tick_now(), 10 * time.Second),
	}
	out_reused, out_fresh: [2]model.Score
	testing.expect_value(t, adapter().score(hm, req_ok, &cancel, out_reused[:]), model.Status.Done)
	testing.expect_value(t, adapter().score(hf, req_ok, &cancel, out_fresh[:]), model.Status.Done)
	for i in 0 ..< 2 {
		testing.expect(t, math.abs(out_reused[i].log_prob - out_fresh[i].log_prob) < 1e-4, "rwkv metal reused matches fresh")
	}
}

@(test)
test_ll8_oob_token_ids_refused_by_all_rwkv_backends :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-rwkv-ll8-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	cfg := tiny_rwkv_config()
	sf_path, _ := filepath.join({tmp, "model.safetensors"}, context.allocator)
	w_path, _ := filepath.join({tmp, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_path) }
	testing.expect(t, write_synthetic_safetensors(sf_path, cfg), "write tiny rwkv safetensors")

	pieces := make([][]u8, int(cfg.vocab_size))
	defer {
		for p in pieces { if p != nil { delete(p) } }
		delete(pieces)
	}
	for b in 0 ..< 255 {
		buf := make([]u8, 1)
		buf[0] = u8(b)
		pieces[4 + b] = buf
	}
	merged_p := make([]u8, 2)
	merged_p[0] = 'a'
	merged_p[1] = 'b'
	pieces[259] = merged_p
	ml := []u32{4 + u32('a')}
	mr := []u32{4 + u32('b')}
	mo := []u32{259}

	tok_blob, tok_ok := bpe.compile_to_bytes(pieces, {0, 1, 2, 3}, ml, mr, mo)
	testing.expect(t, tok_ok, "compile bpe with merge")
	defer delete(tok_blob)

	sha: [32]u8
	_, cmsg, cok := rwkv.convert_safetensors(sf_path, tok_blob, cfg, "tiny-rwkv-ll8", sha, w_path)
	defer delete(cmsg)
	testing.expect(t, cok, "convert rwkv weights")

	testing.expect_value(t, rwkv.inspect_weights(tmp), model.Error.None)
	for ad in ([3]model.Adapter{rwkv.plain_adapter(), rwkv.accelerate_adapter(), adapter()}) {
		h, err := ad.open(tmp, context.allocator)
		testing.expect_value(t, err, model.Error.None)
		if err == .None { ad.close(h) }
	}

	orig, rerr := os.read_entire_file_from_path(w_path, context.allocator)
	testing.expect(t, rerr == nil, "read rwkv weights")
	defer delete(orig)

	hdr := (^rwkv.Weights_Header)(raw_data(orig))
	tok_off := int(hdr.sections[rwkv.SECTION_TOKENIZER].offset)
	thdr_orig := (^bpe.Header)(&orig[tok_off])
	merges_base := tok_off + size_of(bpe.Header)
	slot := -1
	for i in 0 ..< int(thdr_orig.merge_cap) {
		e := (^bpe.Merge_Entry)(&orig[merges_base + i * size_of(bpe.Merge_Entry)])
		if e.rank != bpe.NO_TOKEN {
			slot = i
			break
		}
	}
	testing.expect(t, slot >= 0, "found merge slot")
	if slot < 0 { return }

	check_refused :: proc(t: ^testing.T, dir: string, label: string) {
		testing.expect_value(t, rwkv.inspect_weights(dir), model.Error.Bad_Format)
		for ad in ([3]model.Adapter{rwkv.plain_adapter(), rwkv.accelerate_adapter(), adapter()}) {
			h, err := ad.open(dir, context.allocator)
			testing.expect_value(t, err, model.Error.Bad_Format)
			if err == .None {
				ad.close(h)
				testing.expect(t, false, label)
			}
		}
	}

	patched := make([]u8, len(orig))
	defer delete(patched)

	copy(patched, orig)
	(^bpe.Header)(&patched[tok_off]).byte_to_token['a'] = 5_000_000
	testing.expect(t, os.write_entire_file(w_path, patched) == nil, "write byte_to_token oob")
	check_refused(t, tmp, "rwkv byte_to_token oob")

	copy(patched, orig)
	(^bpe.Merge_Entry)(&patched[merges_base + slot * size_of(bpe.Merge_Entry)]).left = cfg.vocab_size
	testing.expect(t, os.write_entire_file(w_path, patched) == nil, "write merge.left oob")
	check_refused(t, tmp, "rwkv merge.left oob")

	copy(patched, orig)
	(^bpe.Merge_Entry)(&patched[merges_base + slot * size_of(bpe.Merge_Entry)]).right = cfg.vocab_size + 1
	testing.expect(t, os.write_entire_file(w_path, patched) == nil, "write merge.right oob")
	check_refused(t, tmp, "rwkv merge.right oob")

	copy(patched, orig)
	(^bpe.Merge_Entry)(&patched[merges_base + slot * size_of(bpe.Merge_Entry)]).merged = 5_000_000
	testing.expect(t, os.write_entire_file(w_path, patched) == nil, "write merge.merged oob")
	check_refused(t, tmp, "rwkv merge.merged oob")
}

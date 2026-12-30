#+test
package zenz_metal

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
import "konbu:model/zenz"

@(private = "file")
tiny_config :: proc() -> zenz.Model_Config {
	return zenz.Model_Config{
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
write_tiny_safetensors :: proc(path: string, cfg: zenz.Model_Config, allocator := context.allocator) -> bool {
	H := u64(cfg.hidden_size)
	I := u64(cfg.intermediate_size)
	S := u64(cfg.num_streams)
	KV := u64(cfg.num_kv_heads * cfg.head_dim)
	EW := u64(cfg.engram_dims[0] + cfg.engram_dims[1] + cfg.engram_dims[2])
	GW := u64(cfg.engram_gate_width)

	Spec :: struct { name: string, numel: u64, is_ln: bool }
	specs := make([dynamic]Spec, 0, 128, allocator)
	defer {
		for s in specs { delete(s.name, allocator) }
		delete(specs)
	}
	add :: proc(specs: ^[dynamic]Spec, name: string, numel: u64, is_ln := false) {
		append(specs, Spec{name = name, numel = numel, is_ln = is_ln})
	}
	add(&specs, strings.clone("embed_tokens.weight", allocator), u64(cfg.vocab_size) * H)
	add(&specs, strings.clone("norm.weight", allocator), H, true)
	add(&specs, strings.clone("engram.table2", allocator), u64(cfg.engram_sizes[0]) * u64(cfg.engram_dims[0]))
	add(&specs, strings.clone("engram.table3", allocator), u64(cfg.engram_sizes[1]) * u64(cfg.engram_dims[1]))
	add(&specs, strings.clone("engram.table4", allocator), u64(cfg.engram_sizes[2]) * u64(cfg.engram_dims[2]))
	add(&specs, strings.clone("engram.value", allocator), H * EW)
	add(&specs, strings.clone("engram.query", allocator), GW * H)
	add(&specs, strings.clone("engram.key", allocator), GW * EW)
	for l in 0 ..< int(cfg.num_layers) {
		add(&specs, fmt.aprintf("layers.%d.attn.router.weight", l, allocator = allocator), (2 * S) * (S * H))
		add(&specs, fmt.aprintf("layers.%d.attn.router.bias", l, allocator = allocator), 2 * S)
		add(&specs, fmt.aprintf("layers.%d.ffn.router.weight", l, allocator = allocator), (2 * S) * (S * H))
		add(&specs, fmt.aprintf("layers.%d.ffn.router.bias", l, allocator = allocator), 2 * S)
		add(&specs, fmt.aprintf("layers.%d.input_layernorm.weight", l, allocator = allocator), H, true)
		add(&specs, fmt.aprintf("layers.%d.post_attention_layernorm.weight", l, allocator = allocator), H, true)
		add(&specs, fmt.aprintf("layers.%d.self_attn.q_proj.weight", l, allocator = allocator), H * H)
		add(&specs, fmt.aprintf("layers.%d.self_attn.k_proj.weight", l, allocator = allocator), KV * H)
		add(&specs, fmt.aprintf("layers.%d.self_attn.v_proj.weight", l, allocator = allocator), KV * H)
		add(&specs, fmt.aprintf("layers.%d.self_attn.o_proj.weight", l, allocator = allocator), H * H)
		if (cfg.moe_layer_mask & (1 << u32(l))) != 0 {
			add(&specs, fmt.aprintf("layers.%d.mlp.router.weight", l, allocator = allocator), u64(cfg.num_experts) * H)
			for e in 0 ..< int(cfg.num_experts) {
				add(&specs, fmt.aprintf("layers.%d.mlp.experts.%d.gate_proj.weight", l, e, allocator = allocator), I * H)
				add(&specs, fmt.aprintf("layers.%d.mlp.experts.%d.up_proj.weight", l, e, allocator = allocator), I * H)
				add(&specs, fmt.aprintf("layers.%d.mlp.experts.%d.down_proj.weight", l, e, allocator = allocator), H * I)
			}
		} else {
			add(&specs, fmt.aprintf("layers.%d.mlp.gate_proj.weight", l, allocator = allocator), I * H)
			add(&specs, fmt.aprintf("layers.%d.mlp.up_proj.weight", l, allocator = allocator), I * H)
			add(&specs, fmt.aprintf("layers.%d.mlp.down_proj.weight", l, allocator = allocator), H * I)
		}
	}

	total := u64(0)
	for s in specs { total += s.numel }
	data := make([]u16, int(total), allocator)
	defer delete(data, allocator)

	hdr_b := strings.builder_make(0, 8192, allocator)
	defer strings.builder_destroy(&hdr_b)
	strings.write_byte(&hdr_b, '{')

	cur := u64(0)
	rng := u32(0x12345678)
	for sp, idx in specs {
		if idx > 0 { strings.write_byte(&hdr_b, ',') }
		fmt.sbprintf(&hdr_b, `"%s":{{"dtype":"BF16","shape":[%d],"data_offsets":[%d,%d]}}`, sp.name, sp.numel, cur * 2, (cur + sp.numel) * 2)
		for i in 0 ..< int(sp.numel) {
			rng = rng * 1664525 + 1013904223
			val := (1.0 + f32(int(rng >> 24) - 128) / 1024.0) if sp.is_ln else (f32(int(rng >> 24) - 128) / 512.0)
			data[int(cur) + i] = f32_to_bf16(val)
		}
		cur += sp.numel
	}
	strings.write_byte(&hdr_b, '}')

	hstr := strings.to_string(hdr_b)
	hlen := u64(len(hstr))
	out := make([]u8, 8 + int(hlen) + len(data) * 2, allocator)
	defer delete(out, allocator)
	(^u64)(raw_data(out))^ = hlen
	copy(out[8 : 8 + int(hlen)], transmute([]u8)hstr)
	copy(out[8 + int(hlen):], mem.slice_to_bytes(data))
	return os.write_entire_file(path, out) == nil
}

@(private = "file")
create_fixture_dirs :: proc(
	t: ^testing.T,
) -> (tmp_dir, valid_dir, missing_dir, trunc_dir, wrong_dir: string) {
	tmp_err: os.Error
	tmp_dir, tmp_err = os.make_directory_temp("", "konbu-zenz-metal-*", context.allocator)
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
	_, emsg, conv_ok := zenz.convert_safetensors(sf_path, tok_blob, cfg, "tiny-zenz", sha, valid_w, true)
	defer delete(emsg)
	testing.expect(t, conv_ok, emsg)

	full_data, rerr := os.read_entire_file_from_path(valid_w, context.allocator)
	testing.expect(t, rerr == nil, "read valid weights")
	defer delete(full_data)

	trunc_w, _ := filepath.join({trunc_dir, "konbu.weights"}, context.allocator)
	defer delete(trunc_w)
	testing.expect(t, os.write_entire_file(trunc_w, full_data[:int(zenz.PAGE_SIZE) + 128]) == nil, "write trunc")

	wrong_w, _ := filepath.join({wrong_dir, "konbu.weights"}, context.allocator)
	defer delete(wrong_w)
	wrong_data := make([]u8, len(full_data))
	defer delete(wrong_data)
	copy(wrong_data, full_data)
	wh := (^zenz.Weights_Header)(raw_data(wrong_data))
	wh.adapter_name = {}
	copy(wh.adapter_name[:], "rwkv-7")
	testing.expect(t, os.write_entire_file(wrong_w, wrong_data) == nil, "write wrong")
	return
}

@(test)
test_metal_conformance_and_cpu_parity :: proc(t: ^testing.T) {
	tmp_dir, valid_dir, missing_dir, trunc_dir, wrong_dir := create_fixture_dirs(t)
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

	ok_m, msg_m := model.run_conformance(adapter(), cfg)
	defer delete(msg_m)
	testing.expect(t, ok_m, msg_m)

	// Compare Metal vs CPU Plain on both narrow (B<=4) and simdgroup (B>=5, 16 candidates) paths!
	hm, em := adapter().open(valid_dir, context.allocator)
	hp, ep := zenz.plain_adapter().open(valid_dir, context.allocator)
	testing.expect(t, em == .None && ep == .None, "open metal and plain")
	defer adapter().close(hm)
	defer zenz.plain_adapter().close(hp)

	when ODIN_OS == .Darwin {
		testing.expect(t, weights_are_zero_copy(hm), "Metal weights wrapped zero-copy from mmap")
		testing.expect_value(t, command_buffers_submitted(hm), u64(0))
		testing.expect_value(t, adapter().info(hm).backend, "metal")
	}

	// Test raw logits parity on short (B=3, narrow path) and longer (B=20, simdgroup path) sequences.
	toks_short := []u32{10, 20, 30}
	toks_long := []u32{10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120, 130, 140, 150, 160, 170, 180, 190, 200}
	lm := make([]f32, 260)
	lp := make([]f32, 260)
	defer delete(lm)
	defer delete(lp)

	testing.expect(t, forward_raw_tokens(hm, toks_short, false, lm), "metal raw short")
	testing.expect(t, zenz.forward_raw_tokens((^zenz.Engine)(hp), toks_short, false, lp), "plain raw short")
	max_d_short := f32(0)
	for i in 0 ..< 260 {
		d := math.abs(lm[i] - lp[i])
		if d > max_d_short { max_d_short = d }
	}
	testing.expect(t, max_d_short < 5e-3, fmt.tprintf("short raw logit max diff %.6e >= 5e-3", max_d_short))

	testing.expect(t, forward_raw_tokens(hm, toks_long, false, lm), "metal raw long (simdgroup)")
	testing.expect(t, zenz.forward_raw_tokens((^zenz.Engine)(hp), toks_long, false, lp), "plain raw long")
	max_d_long := f32(0)
	for i in 0 ..< 260 {
		d := math.abs(lm[i] - lp[i])
		if d > max_d_long { max_d_long = d }
	}
	testing.expect(t, max_d_long < 5e-3, fmt.tprintf("long raw logit max diff %.6e >= 5e-3", max_d_long))

	// Test 16-candidate scoring (exercises both prompt prefill and multi-level simdgroup trie in 1 CB).
	cands_16 := [model.MAX_CANDIDATES]string{
		"橋を渡る", "端を渡る", "箸を渡る", "はしを渡る",
		"橋をわたる", "端をわたる", "箸をわたる", "はしをわたる",
		"橋を渡", "端を渡", "箸を渡", "はしを渡",
		"橋渡る", "端渡る", "箸渡る", "ハシヲワタル",
	}
	req := model.Request{
		left       = "川の近くまで歩いて",
		right      = "前に確認した。",
		reading    = "はしをわたる",
		candidates = cands_16[:],
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(15 * time.Second)},
	}
	cancel: u32 = 0
	out_m: [model.MAX_CANDIDATES]model.Score
	out_p: [model.MAX_CANDIDATES]model.Score
	testing.expect(t, adapter().score(hm, req, &cancel, out_m[:]) == .Done, "score metal 16")
	testing.expect(t, zenz.plain_adapter().score(hp, req, &cancel, out_p[:]) == .Done, "score plain 16")

	when ODIN_OS == .Darwin {
		testing.expect_value(t, last_request_command_buffers(hm), u64(1))
	}

	for i in 0 ..< model.MAX_CANDIDATES {
		d := math.abs(out_m[i].log_prob - out_p[i].log_prob)
		testing.expect(t, d < 2e-2, fmt.tprintf("cand %d log_prob diff %.6e >= 2e-2", i, d))
	}
}

@(test)
test_metal_no_gpu_on_open_and_quiet_after_burst :: proc(t: ^testing.T) {
	when ODIN_OS != .Darwin {
		return
	}
	tmp_dir, valid_dir, missing_dir, trunc_dir, wrong_dir := create_fixture_dirs(t)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
		delete(valid_dir)
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
	}

	// Open with keep-awake enabled: MUST submit 0 command buffers while idle after open.
	h, err := open_with_options(valid_dir, Open_Options{enable_keep_awake = true}, context.allocator)
	testing.expect(t, err == .None, "open with keep-awake")
	defer adapter().close(h)

	testing.expect_value(t, command_buffers_submitted(h), u64(0))
	time.sleep(80 * time.Millisecond)
	testing.expect_value(t, command_buffers_submitted(h), u64(0))

	// Score one request (starts typing burst).
	req := model.Request{
		left       = "",
		right      = "",
		reading    = "あ",
		candidates = []string{"あ", "亜"},
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)},
	}
	cancel: u32 = 0
	out: [2]model.Score
	testing.expect(t, adapter().score(h, req, &cancel, out[:]) == .Done, "score in burst")
	cbs_after_score := command_buffers_submitted(h)
	testing.expect(t, cbs_after_score >= 1, "at least 1 CB submitted for score")

	// Wait past the 300 ms burst tail so keep-awake stops.
	time.sleep(420 * time.Millisecond)
	cbs_after_burst := command_buffers_submitted(h)
	testing.expect(t, cbs_after_burst > cbs_after_score, "keep-awake submitted CBs during burst tail")

	// Confirm ZERO GPU work after the burst ends!
	time.sleep(150 * time.Millisecond)
	cbs_quiet := command_buffers_submitted(h)
	testing.expect_value(t, cbs_quiet, cbs_after_burst)
}

@(test)
test_metal_fallback_on_missing_device_and_pipeline_failure :: proc(t: ^testing.T) {
	tmp_dir, valid_dir, missing_dir, trunc_dir, wrong_dir := create_fixture_dirs(t)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
		delete(valid_dir)
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
	}

	// 1. Missing device falls back to CPU path and scores cleanly.
	h_dev, err_dev := open_with_options(valid_dir, Open_Options{simulate_missing_device = true}, context.allocator)
	testing.expect(t, err_dev == .None && h_dev != nil, "missing device falls back to CPU")
	defer adapter().close(h_dev)
	info_dev := adapter().info(h_dev)
	testing.expect(t, info_dev.backend == "accelerate" || info_dev.backend == "plain", "fallback backend is CPU")

	// 2. Failed pipeline falls back to CPU path and scores cleanly.
	h_pso, err_pso := open_with_options(valid_dir, Open_Options{simulate_pipeline_fail = true}, context.allocator)
	testing.expect(t, err_pso == .None && h_pso != nil, "failed pipeline falls back to CPU")
	defer adapter().close(h_pso)
	info_pso := adapter().info(h_pso)
	testing.expect(t, info_pso.backend == "accelerate" || info_pso.backend == "plain", "fallback backend is CPU")

	// Compare both fallbacks against direct Accelerate adapter.
	ha, ea := zenz.accelerate_adapter().open(valid_dir, context.allocator)
	testing.expect(t, ea == .None, "open direct accelerate")
	defer zenz.accelerate_adapter().close(ha)

	req := model.Request{
		left       = "来月から",
		right      = "",
		reading    = "きょうと",
		candidates = []string{"京都", "今日と"},
		deadline   = time.Tick{_nsec = time.tick_now()._nsec + i64(10 * time.Second)},
	}
	cancel: u32 = 0
	o_dev, o_pso, o_acc: [2]model.Score
	testing.expect(t, adapter().score(h_dev, req, &cancel, o_dev[:]) == .Done, "score missing-device fallback")
	testing.expect(t, adapter().score(h_pso, req, &cancel, o_pso[:]) == .Done, "score failed-pipeline fallback")
	testing.expect(t, zenz.accelerate_adapter().score(ha, req, &cancel, o_acc[:]) == .Done, "score direct accelerate")

	for i in 0 ..< 2 {
		testing.expect(t, math.abs(o_dev[i].log_prob - o_acc[i].log_prob) < 1e-5, "missing-device fallback matches CPU")
		testing.expect(t, math.abs(o_pso[i].log_prob - o_acc[i].log_prob) < 1e-5, "failed-pipeline fallback matches CPU")
	}
}

@(test)
test_lm3_metal_post_gpu_deadline_and_cancel :: proc(t: ^testing.T) {
	when ODIN_OS != .Darwin {
		return
	}
	tmp_dir, valid_dir, missing_dir, trunc_dir, wrong_dir := create_fixture_dirs(t)
	defer {
		_ = os.remove_all(tmp_dir)
		delete(tmp_dir)
		delete(valid_dir)
		delete(missing_dir)
		delete(trunc_dir)
		delete(wrong_dir)
	}

	hm, em := adapter().open(valid_dir, context.allocator)
	testing.expect_value(t, em, model.Error.None)
	defer adapter().close(hm)

	hf, ef := adapter().open(valid_dir, context.allocator)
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

	// 3. Handle remains usable and agrees with a fresh handle after both events.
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
		testing.expect(t, math.abs(out_reused[i].log_prob - out_fresh[i].log_prob) < 1e-4, "metal reused matches fresh")
	}
}

@(test)
test_ll8_oob_token_ids_refused_by_all_zenz_backends :: proc(t: ^testing.T) {
	tmp, terr := os.make_directory_temp("", "konbu-zenz-ll8-*", context.allocator)
	testing.expect(t, terr == nil, "make temp dir")
	defer {
		_ = os.remove_all(tmp)
		delete(tmp)
	}

	cfg := tiny_config()
	sf_path, _ := filepath.join({tmp, "model.safetensors"}, context.allocator)
	w_path, _ := filepath.join({tmp, "konbu.weights"}, context.allocator)
	defer { delete(sf_path); delete(w_path) }
	testing.expect(t, write_tiny_safetensors(sf_path, cfg), "write tiny safetensors")

	// Build BPE with at least one merge so we can test byte_to_token, left, right, merged corruption.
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
	_, cmsg, cok := zenz.convert_safetensors(sf_path, tok_blob, cfg, "tiny-zenz-ll8", sha, w_path, true)
	defer delete(cmsg)
	testing.expect(t, cok, "convert zenz weights")

	// Baseline intact weights open cleanly on all 3 backends and inspect_weights.
	testing.expect_value(t, zenz.inspect_weights(tmp, true), model.Error.None)
	for ad in ([3]model.Adapter{zenz.plain_adapter(), zenz.accelerate_adapter(), adapter()}) {
		h, err := ad.open(tmp, context.allocator)
		testing.expect_value(t, err, model.Error.None)
		if err == .None { ad.close(h) }
	}

	orig, rerr := os.read_entire_file_from_path(w_path, context.allocator)
	testing.expect(t, rerr == nil, "read weights")
	defer delete(orig)

	hdr := (^zenz.Weights_Header)(raw_data(orig))
	tok_off := int(hdr.sections[zenz.SECTION_TOKENIZER].offset)

	// Find populated merge slot index.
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
		testing.expect_value(t, zenz.inspect_weights(dir, true), model.Error.Bad_Format)
		for ad in ([3]model.Adapter{zenz.plain_adapter(), zenz.accelerate_adapter(), adapter()}) {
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

	// 1. byte_to_token out of range
	copy(patched, orig)
	(^bpe.Header)(&patched[tok_off]).byte_to_token['a'] = 5_000_000
	testing.expect(t, os.write_entire_file(w_path, patched) == nil, "write byte_to_token oob")
	check_refused(t, tmp, "zenz byte_to_token oob")

	// 2. merge.left out of range
	copy(patched, orig)
	(^bpe.Merge_Entry)(&patched[merges_base + slot * size_of(bpe.Merge_Entry)]).left = cfg.vocab_size
	testing.expect(t, os.write_entire_file(w_path, patched) == nil, "write merge.left oob")
	check_refused(t, tmp, "zenz merge.left oob")

	// 3. merge.right out of range
	copy(patched, orig)
	(^bpe.Merge_Entry)(&patched[merges_base + slot * size_of(bpe.Merge_Entry)]).right = cfg.vocab_size + 1
	testing.expect(t, os.write_entire_file(w_path, patched) == nil, "write merge.right oob")
	check_refused(t, tmp, "zenz merge.right oob")

	// 4. merge.merged out of range
	copy(patched, orig)
	(^bpe.Merge_Entry)(&patched[merges_base + slot * size_of(bpe.Merge_Entry)]).merged = 5_000_000
	testing.expect(t, os.write_entire_file(w_path, patched) == nil, "write merge.merged oob")
	check_refused(t, tmp, "zenz merge.merged oob")
}
